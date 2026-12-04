# Algorithms layer: common frequency.

"""Solve common frequency jointly with AC balance and saturated resource response.

Every generator (including offline units) requires exactly one declared active law.
Loads remain constant power; conventional reactive injections remain OPF decisions.
One connected network only. `frequency_bounds` are explicit study assumptions in Hz;
optional `branch_angle_bounds` map branch IDs to (minimum, maximum) radians.
Fixed equipment and native voltage, thermal, P/Q and apparent limits are retained.
`objective_policy=:dispatch` retains the native dispatch-distance objective;
`:feasibility` uses a zero objective with identical physical/controller constraints.
This computes a conditional equilibrium, not nadir, RoCoF or dynamic stability.
"""
function solve_common_frequency(case::Case,plants::AbstractVector{StaticInverter},
    responses::AbstractVector{GeneratorFrequencyResponse};frequency_bounds,
    branch_angle_bounds=Dict{Int,Tuple{Float64,Float64}}(),initial_state=nothing,
    initial_frequency_hz::Real=case.base_frequency,objective_policy::Symbol=:dispatch,
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    prepared=_build_common_frequency_problem(case,plants,responses;frequency_bounds,branch_angle_bounds,initial_state,initial_frequency_hz,objective_policy,optimizer_factory,optimizer_attributes,silent)
    (;model,v,plants,responses,f,bounds,angles)=prepared
    optimize!(model)
    state=has_values(model) ? ACState(value.(v.vm),value.(v.va),value.(v.pg),value.(v.qg)) : nothing
    opf=ACOPFResult{Float64}(state,has_values(model) ? objective_value(model) : NaN,
        Symbol(string(termination_status(model))),Symbol(string(primal_status(model))),1e-4,1e-4,nothing)
    CommonFrequencyResult(opf,collect(plants),collect(responses),has_values(model) ? value(f) : NaN,bounds,angles)
end
