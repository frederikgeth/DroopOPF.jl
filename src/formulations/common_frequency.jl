# Formulations layer: common frequency.
function _build_common_frequency_problem(case::Case,plants::AbstractVector{StaticInverter},
    responses::AbstractVector{GeneratorFrequencyResponse};frequency_bounds,
    branch_angle_bounds=Dict{Int,Tuple{Float64,Float64}}(),initial_state=nothing,
    initial_frequency_hz::Real=case.base_frequency,objective_policy::Symbol=:dispatch,
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    objective_policy in (:dispatch,:feasibility) || throw(ArgumentError("unknown common-frequency objective policy"))
    _frequency_contract(case,plants,responses,frequency_bounds,branch_angle_bounds)
    isfinite(initial_frequency_hz) && initial_frequency_hz>0 || throw(ArgumentError("initial frequency must be positive and finite"))
    bounds=(Float64(frequency_bounds[1]),Float64(frequency_bounds[2]))
    angles=Dict(Int(k)=>(Float64(v[1]),Float64(v[2])) for (k,v) in branch_angle_bounds)
    model,v=_build_acopf_model(case;voltage_epsilon=1e-4,reactive_relative_epsilon=1e-4,
        reactive_epsilon=nothing,silent,optimizer_factory,initial_state)
    f=@variable(model,lower_bound=bounds[1],upper_bound=bounds[2],
        start=clamp(initial_frequency_hz,bounds...),base_name="common_frequency_hz")
    add_static_inverter_constraints!(model,case,v,plants;frequency_hz=f)
    for r in responses
        gi=findfirst(g->g.id==r.generator_id,case.generators);g=case.generators[gi]
        g.available || continue # Native builder fixes unavailable generation to zero.
        pg=v.pg[gi];pref=r.p_ref;k=r.gain_pu_per_hz;fref=r.f_ref_hz;lo,hi=_active_response_bounds(case,gi)
        if k==0 || lo==hi
            fix(pg,clamp(pref,lo,hi);force=true)
        else
            @NLconstraint(model,pg==min(hi,max(lo,pref+k*(fref-f))))
        end
    end
    bm=Dict(b.id=>i for (i,b) in enumerate(case.network.buses))
    for b in case.network.branches
        b.available && haskey(angles,b.id) || continue
        lo,hi=angles[b.id];vf=v.va[bm[b.from_bus]];vt=v.va[bm[b.to_bus]]
        @constraint(model,lo<=vf-vt<=hi)
    end
    objective_policy==:feasibility && @objective(model,Min,0.)
    for (key,val) in optimizer_attributes;set_optimizer_attribute(model,key,val);end
    (;model,v,plants,responses,f,bounds,angles)
end
