# Algorithms layer: voltage source gfm.

"""Solve a voltage-source equilibrium with fixed settings and optional impedance limiting.

Omit `frequency_bounds` for prescribed `frequency_hz`; provide a positive interval
for solved common frequency and declare every other generator through `inverters`
or `responses`. Prescribed-frequency unassigned generators retain native OPF
freedom. All source bounds are terminal injection bounds. Additional physical
connection losses are reported, but a DC-side energy/rating model is not inferred.
Without `limiters`, hard current/voltage inequalities define the unsaturated envelope.
`limiters` maps source generator IDs to fixed `ThresholdVirtualImpedance` settings.
The law determines added impedance; original current/voltage/power bounds remain.
Optional `branch_angle_bounds` map branch IDs to unchanged angle intervals in radians.
No hard-clipping fallback, reference adaptation or dynamics are inferred.
"""
function solve_voltage_source_opf(case::Case,plants::AbstractVector{VoltageSourceGFM};
    inverters=StaticInverter[],responses=GeneratorFrequencyResponse[],
    limiters=Dict{Int,ThresholdVirtualImpedance}(),
    branch_angle_bounds=Dict{Int,Tuple{Float64,Float64}}(),
    frequency_hz::Real=case.base_frequency,frequency_bounds=nothing,initial_state=nothing,
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    prepared=_build_voltage_source_problem(case,plants;inverters,responses,limiters,branch_angle_bounds,frequency_hz,frequency_bounds,initial_state,optimizer_factory,optimizer_attributes,silent)
    (;model,v,plants,inverters,responses,internal,f,bounds,solved,limiters,multipliers,angles)=prepared
    optimize!(model)
    ok=has_values(model)
    state=ok ? ACState(value.(v.vm),value.(v.va),value.(v.pg),value.(v.qg)) : nothing
    opf=ACOPFResult{Float64}(state,ok ? objective_value(model) : NaN,
        Symbol(string(termination_status(model))),Symbol(string(primal_status(model))),1e-4,1e-4,nothing)
    ev=ok ? [complex(value(a),value(b)) for (a,b) in internal] : fill(complex(NaN,NaN),length(plants))
    VoltageSourceResult(opf,collect(plants),collect(inverters),collect(responses),ev,
        ok ? (solved ? value(f) : f) : NaN,Tuple(Float64.(bounds)),solved,
        Dict{Int,ThresholdVirtualImpedance}(limiters),
        ok ? [a isa VariableRef ? value(a) : a for a in multipliers] : fill(NaN,length(plants)),angles)
end
