# Algorithms layer: initialization.

"""Copy/rebase a primal seed and optionally initialize frequency by bounded bisection.

The scalar balance holds guessed voltage and estimated losses fixed. Projection
changes seed injections only, never case data, controller references or limits.
The returned state still needs a native AC solve and independent validation.
"""
function prepare_initialization(case::Case,plants,responses;state=nothing,
    frequency_bounds=(case.base_frequency-2,case.base_frequency+2),
    solve_frequency::Bool=true,loss_estimate::Real=0.,provenance::Symbol=:supplied)
    validate_case(case)
    all(isfinite,frequency_bounds) && length(frequency_bounds)==2 &&
        0<frequency_bounds[1]<frequency_bounds[2] || throw(ArgumentError("invalid seed frequency bounds"))
    isfinite(loss_estimate) || throw(ArgumentError("nonfinite loss estimate"))
    if isnothing(state)
        state=ACState([clamp(1.,b.v_min,b.v_max) for b in case.network.buses],
            zeros(length(case.network.buses)),[g.initial_p for g in case.generators],
            [g.initial_q for g in case.generators])
        provenance=:flat
    end
    length(state.vm)==length(state.va)==length(case.network.buses) &&
        length(state.pg)==length(state.qg)==length(case.generators) || throw(ArgumentError("seed dimensions differ"))
    all(isfinite,vcat(state.vm,state.va,state.pg,state.qg)) && all(>(0),state.vm) ||
        throw(ArgumentError("seed must be finite with positive voltage"))
    solve_frequency && _frequency_contract(case,plants,responses,frequency_bounds,Dict())
    _check_inverter_inputs(case,plants,case.base_frequency)
    vm=Float64.(state.vm);va=Float64.(state.va);pg=Float64.(state.pg);qg=Float64.(state.qg)
    ref=findall(b->b.reference,case.network.buses)
    length(ref)==1 || throw(ArgumentError("one numerical reference required"))
    va .-= va[only(ref)]
    contexts=[_inverter_context(case,p) for p in plants]
    law_contexts=solve_frequency ? [(r,findfirst(g->g.id==r.generator_id,case.generators)) for r in responses] : []
    law_bounds=[_active_response_bounds(case,i) for (_,i) in law_contexts]
    function injections(f)
        p=copy(pg);q=copy(qg)
        for (plant,c) in zip(plants,contexts)
            r=_inverter_response(c,plant,vm[c.terminal],vm[c.regulated],f)
            p[c.gi]=r.p;q[c.gi]=r.q
        end
        if solve_frequency
            for ((law,i),(lo,hi)) in zip(law_contexts,law_bounds)
                p[i]=case.generators[i].available ? clamp(law.p_ref+law.gain_pu_per_hz*(law.f_ref_hz-f),lo,hi) : 0.
            end
        end
        for (i,g) in enumerate(case.generators)
            if !g.available;p[i]=0.;q[i]=0.;end
        end
        p,q
    end
    target=sum(l.p for l in case.loads;init=0.)+loss_estimate
    residual(f)=sum(first(injections(f)))-target
    lo,hi=Float64.(frequency_bounds);a=residual(lo);b=residual(hi)
    bracketed=solve_frequency && a>=0>=b
    f=case.base_frequency
    if bracketed
        # Prefer nominal on a flat interval, including exact saturation balance.
        if abs(residual(clamp(f,lo,hi)))>1e-10
            for _ in 1:70
                mid=(lo+hi)/2
                residual(mid)>0 ? (lo=mid) : (hi=mid)
            end
            f=(lo+hi)/2
        else
            f=clamp(f,lo,hi)
        end
    elseif solve_frequency
        candidates=(lo,clamp(f,lo,hi),hi)
        f=candidates[argmin(abs.(residual.(candidates)))]
    end
    p,q=injections(f)
    InitializationSeed(ACState(vm,va,p,q),f,provenance,residual(f),bracketed)
end

"""Preventive active-reference design with fixed reactive curves, gains and equipment.

`:reserve` maximizes a common symmetric fraction of each available responder's
active range, respecting base-Q apparent/current capability and frequency bounds.
`:security` minimizes normalized preventive redispatch with supplied branch
scenarios coupled by the same active references. Each scenario retains either
solved primary response or prescribed-frequency semantics. No corrective free-P
redispatch is introduced in solved-frequency scenarios. Reserves describe local
base-point capability, not guaranteed network delivery or dynamic performance.
With `reserve_fraction_target`, hold the stated fraction and minimize redispatch
instead of claiming maximum reserve. This supports explicitly bounded fallback
preparations; a failed maximum-reserve solve is never promoted to an optimum.
All powers use the case system base except inverter reference variables (plant base).
"""
function design_preventive_dispatch(case::Case,plants::AbstractVector{StaticInverter},
    responses::AbstractVector{GeneratorFrequencyResponse};initial_state,
    objective::Symbol=:reserve,contingencies=Contingency[],
    reserve_fraction_target::Union{Nothing,Real}=nothing,
    frequency_choice::Symbol=:solved,frequency_bounds=(case.base_frequency-2,case.base_frequency+2),
    branch_angle_bounds=Dict{Int,Tuple{Float64,Float64}}(),
    scenario_initial_states=Dict(),optimizer_factory=Ipopt.Optimizer,
    optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    prepared=_build_preventive_dispatch_problem(case,plants,responses;initial_state,objective,contingencies,reserve_fraction_target,frequency_choice,frequency_bounds,branch_angle_bounds,scenario_initial_states,optimizer_factory,optimizer_attributes,silent)
    (;m,eta,refs,base,case,plants,responses,states,fs,cases,responder_indices,ranges,objective,frequency_choice,frequency_bounds,branch_angle_bounds)=prepared
    optimize!(m)
    status=Symbol(string(termination_status(m)));primal=Symbol(string(primal_status(m)))
    if !has_values(m)
        return (;valid=false,status,plants=collect(plants),responses=collect(responses),results=Any[],cases,
            reserve_fraction=NaN,reserves=Dict(),objective,frequency_choice,frequency_bounds,branch_angle_bounds)
    end
    designed=[StaticInverter(;merge((; (k=>getfield(p,k) for k in fieldnames(StaticInverter))...),
        (;p_ref=value(refs[p.generator_id])))...) for p in plants]
    laws=[GeneratorFrequencyResponse(generator_id=r.generator_id,
        p_ref=value(base.pg[findfirst(g->g.id==r.generator_id,case.generators)]),
        gain_pu_per_hz=r.gain_pu_per_hz,f_ref_hz=r.f_ref_hz) for r in responses]
    results=Any[]
    for (j,v) in enumerate(states)
        s=ACState(value.(v.vm),value.(v.va),value.(v.pg),value.(v.qg))
        opf=ACOPFResult{Float64}(s,objective_value(m),status,primal,1e-4,1e-4,nothing)
        f=fs[j] isa Real ? Float64(fs[j]) : value(fs[j])
        r=frequency_choice==:solved ? CommonFrequencyResult(opf,designed,laws,f,
            (Float64(frequency_bounds[1]),Float64(frequency_bounds[2])),Dict(branch_angle_bounds)) :
            StaticInverterOPFResult(opf,designed,f)
        push!(results,r)
    end
    reserves=Dict(case.generators[i].id=>value(eta)*ranges[i] for i in responder_indices)
    candidate=(;valid=false,status,plants=designed,responses=laws,results,cases,
        reserve_fraction=value(eta),reserves,objective,frequency_choice,frequency_bounds,branch_angle_bounds)
    merge(candidate,(;valid=validate_preventive_dispatch(candidate).valid))
end
