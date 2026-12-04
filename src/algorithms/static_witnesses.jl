# Algorithms layer: static witnesses.

function optimize_static_witnesses(witnesses;design_bounds=Dict(),initial_parameters=Dict(),
    initial_states=fill(nothing,length(witnesses)),initial_signals=zeros(length(witnesses)),
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict(),objective=:loss,dispatch_reference=nothing,silent=true,
    tap_controls=TapControl[],shunt_controls=ShuntControl[],
    generation_costs=Dict(),cost_scale=1e4,objective_limits=Dict())
    prepared=_build_static_witness_problem(witnesses;design_bounds,initial_parameters,initial_states,initial_signals,optimizer_factory,optimizer_attributes,objective,dispatch_reference,silent,tap_controls,shunt_controls,generation_costs,cost_scale,objective_limits)
    (;model,variables,signals,settings,shared_taps,shared_shunts)=prepared
    started=time();optimize!(model);seconds=time()-started
    has_values(model) || return (;termination_status=Symbol(string(termination_status(model))),states=ACState[],signals=Float64[],parameters=Dict(),taps=Dict(),susceptances=Dict(),objective=nothing,seconds)
    states=[ACState(value.(v.vm),value.(v.va),value.(v.pg),value.(v.qg)) for v in variables]
    parameters=Dict(id=>NamedTuple{keys(s)}(Tuple(value(v) for v in values(s))) for (id,s) in settings)
    (;termination_status=Symbol(string(termination_status(model))),states,signals=[x isa Real ? Float64(x) : value(x) for x in signals],parameters,taps=Dict(id=>value(x) for (id,x) in shared_taps),susceptances=Dict(id=>value(x) for (id,x) in shared_shunts),objective=objective_value(model),seconds)
end
