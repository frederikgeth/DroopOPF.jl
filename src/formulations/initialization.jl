# Formulations layer: initialization.

function _initialization_angles!(m,c,v,angles)
    bm=Dict(b.id=>i for (i,b) in enumerate(c.network.buses))
    for b in c.network.branches
        b.available && haskey(angles,b.id) || continue
        lo,hi=angles[b.id]
        @constraint(m,lo<=v.va[bm[b.from_bus]]-v.va[bm[b.to_bus]]<=hi)
    end
end
function _build_preventive_dispatch_problem(case::Case,plants::AbstractVector{StaticInverter},
    responses::AbstractVector{GeneratorFrequencyResponse};initial_state,
    objective::Symbol=:reserve,contingencies=Contingency[],
    reserve_fraction_target::Union{Nothing,Real}=nothing,
    frequency_choice::Symbol=:solved,frequency_bounds=(case.base_frequency-2,case.base_frequency+2),
    branch_angle_bounds=Dict{Int,Tuple{Float64,Float64}}(),
    scenario_initial_states=Dict(),optimizer_factory=Ipopt.Optimizer,
    optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    objective in (:reserve,:security) || throw(ArgumentError("unknown preventive objective"))
    isnothing(reserve_fraction_target) || (isfinite(reserve_fraction_target) && 0<=reserve_fraction_target<=.5) ||
        throw(ArgumentError("reserve fraction target must lie in [0, 0.5]"))
    frequency_bounds[1]<=case.base_frequency<=frequency_bounds[2] ||
        throw(ArgumentError("preventive frequency bounds must contain nominal frequency"))
    frequency_choice in (:solved,:prescribed) || throw(ArgumentError("unknown frequency choice"))
    _frequency_contract(case,plants,responses,frequency_bounds,branch_angle_bounds;require_responder=frequency_choice==:solved || objective==:reserve)
    all(p->p.f_ref_hz==case.base_frequency,plants) && all(r->r.f_ref_hz==case.base_frequency,responses) ||
        throw(ArgumentError("preventive anchoring requires nominal frequency references"))
    all(co->isempty(co.generator_ids) && !isempty(co.branch_ids),contingencies) ||
        throw(ArgumentError("this design slice supports branch contingencies only"))
    m=Model(optimizer_factory);silent && set_silent(m)
    for (k,val) in optimizer_attributes;set_optimizer_attribute(m,k,val);end
    base_m,base=_build_acopf_model(case;voltage_epsilon=1e-4,reactive_relative_epsilon=1e-4,
        reactive_epsilon=nothing,silent,shared_model=m,set_objective=false,initial_state,scenario_prefix="base_")
    refs=Dict{Int,VariableRef}()
    for p in plants
        c=_inverter_context(case,p)
        ref=@variable(m,lower_bound=c.pmin,upper_bound=c.pmax,start=initial_state.pg[c.gi]/c.ratio)
        c.online || fix(ref,0.;force=true)
        refs[p.generator_id]=ref
    end
    add_static_inverter_constraints!(m,case,base,plants;active_reference_variables=refs,preventive_dispatch=true)
    _initialization_angles!(m,case,base,branch_angle_bounds)
    eta=@variable(m,lower_bound=0.,upper_bound=.5,start=0.)
    responder_indices=Int[];ranges=Dict{Int,Float64}();gains=Dict{Int,Float64}()
    for (i,g) in enumerate(case.generators)
        g.available || continue
        pi=findfirst(p->p.generator_id==g.id,plants)
        lo,hi=_active_response_bounds(case,i);gain=0.;radius=g.s_rated;imax=nothing
        bus=findfirst(b->b.id==g.bus_id,case.network.buses)
        if !isnothing(pi)
            p=plants[pi];c=_inverter_context(case,p)
            c.online || continue
            lo=max(lo,c.pmin*c.ratio);hi=min(hi,c.pmax*c.ratio)
            radius=c.s*c.ratio;imax=p.i_max*c.ratio
            gain=p.frequency_response ? c.ratio/p.p_droop_hz : 0.
        else
            law=only(r for r in responses if r.generator_id==g.id)
            gain=law.gain_pu_per_hz
        end
        gain>0 && hi>lo || continue
        push!(responder_indices,i);ranges[i]=hi-lo;gains[i]=gain
        width=hi-lo;p=base.pg[i];q=base.qg[i];v=base.vm[bus]
        @constraint(m,p+eta*width<=hi)
        @constraint(m,p-eta*width>=lo)
        @constraint(m,eta*width<=gain*min(case.base_frequency-frequency_bounds[1],frequency_bounds[2]-case.base_frequency))
        if !isnothing(radius)
            # Normalize squared constraints to avoid tiny-unit absolute residual amplification.
            @constraint(m,((p+eta*width)/radius)^2+(q/radius)^2<=1)
            @constraint(m,((p-eta*width)/radius)^2+(q/radius)^2<=1)
        end
        if !isnothing(imax)
            @constraint(m,((p+eta*width)/imax)^2+(q/imax)^2<=v^2)
            @constraint(m,((p-eta*width)/imax)^2+(q/imax)^2<=v^2)
        end
    end
    isempty(responder_indices) && !isnothing(reserve_fraction_target) && reserve_fraction_target>0 &&
        throw(ArgumentError("a positive reserve target requires an available active responder"))
    isempty(responder_indices) && fix(eta,0.;force=true)
    # Numerical scenario seeds use the initial values of the shared reference
    # decisions. These temporary declarations do not change the final constraints.
    seed_plants=[StaticInverter(;merge((; (k=>getfield(p,k) for k in fieldnames(StaticInverter))...),
        (;p_ref=initial_state.pg[_inverter_context(case,p).gi]/_inverter_context(case,p).ratio))...) for p in plants]
    seed_laws=[GeneratorFrequencyResponse(generator_id=r.generator_id,
        p_ref=initial_state.pg[findfirst(g->g.id==r.generator_id,case.generators)],
        gain_pu_per_hz=r.gain_pu_per_hz,f_ref_hz=r.f_ref_hz) for r in responses]
    states=[base];cases=[case];fs=Any[case.base_frequency]
    for (j,co) in enumerate(contingencies)
        sc=scenario_case(case,co);_check_connected(sc)
        seed=get(scenario_initial_states,j,initial_state)
        seed_frequency=case.base_frequency
        if frequency_choice==:solved
            guess=prepare_initialization(sc,seed_plants,seed_laws;state=seed,frequency_bounds,
                loss_estimate=sum(seed.pg)-sum(l.p for l in sc.loads;init=0.),provenance=:security_scenario)
            seed=guess.state;seed_frequency=guess.frequency_hz
        end
        _,v=_build_acopf_model(sc;voltage_epsilon=1e-4,reactive_relative_epsilon=1e-4,
            reactive_epsilon=nothing,silent,shared_model=m,set_objective=false,
            initial_state=seed,scenario_prefix="scenario_$(j)_")
        f=frequency_choice==:solved ? @variable(m,lower_bound=frequency_bounds[1],upper_bound=frequency_bounds[2],start=seed_frequency) : case.base_frequency
        # Ownership is scenario-local, while all references are shared.
        m.ext[:static_inverter_generator_ids]=Set{Int}()
        add_static_inverter_constraints!(m,sc,v,plants;frequency_hz=f,active_reference_variables=refs)
        if frequency_choice==:solved
            for law in responses
                i=findfirst(g->g.id==law.generator_id,sc.generators);g=sc.generators[i]
                g.available || continue
                lo,hi=_active_response_bounds(sc,i);p=v.pg[i];pref=base.pg[i];k=law.gain_pu_per_hz;f0=case.base_frequency
                @NLconstraint(m,p==min(hi,max(lo,pref+k*(f0-f))))
            end
        end
        _initialization_angles!(m,sc,v,branch_angle_bounds)
        push!(states,v);push!(cases,sc);push!(fs,f)
    end
    if objective==:reserve && isnothing(reserve_fraction_target)
        @objective(m,Max,eta)
    else
        fix(eta,isnothing(reserve_fraction_target) ? 0. : reserve_fraction_target;force=true)
        @objective(m,Min,sum(((base.pg[i]-initial_state.pg[i])/max(g.p_max-g.p_min,1e-3))^2
            for (i,g) in enumerate(case.generators) if g.available))
    end
    (;m,eta,refs,base,case,plants,responses,states,fs,cases,responder_indices,ranges,objective,frequency_choice,frequency_bounds,branch_angle_bounds)
end
