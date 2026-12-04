# Algorithms layer: static inverters.

"""Solve a fixed-equipment AC OPF with explicit static inverter commands.

Other generators retain the existing AC OPF semantics. No plant reference,
frequency or current rating is optimized. All native network limits remain.
Use `validate_inverter_opf` to check native convergence, AC physics and inverter
laws together; ordinary AC validation alone cannot certify these added laws.
"""
function solve_inverter_opf(case::Case,plants::AbstractVector{StaticInverter};
    frequency_hz::Real=case.base_frequency,initial_state=nothing,
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    prepared=_build_inverter_problem(case,plants;frequency_hz,initial_state,optimizer_factory,optimizer_attributes,silent)
    (;model,variables,plants,frequency_hz)=prepared
    optimize!(model)
    state=has_values(model) ? ACState(value.(variables.vm),value.(variables.va),
        value.(variables.pg),value.(variables.qg)) : nothing
    opf=ACOPFResult{Float64}(state,has_values(model) ? objective_value(model) : NaN,
        Symbol(string(termination_status(model))),Symbol(string(primal_status(model))),1e-4,1e-4,nothing)
    StaticInverterOPFResult(opf,collect(plants),Float64(frequency_hz))
end
