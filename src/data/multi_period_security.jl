# Data layer: multi period security.
"""Multi-period AC security result. Contingency states are settled responses;
there is no transient trajectory or inter-period ramp on outage states.
"""
struct MultiPeriodSecurityResult
    periods::Vector{SCOPFResult}
    droops::Dict{Int,DroopSettings{Float64}}
    droop_controls::Vector{DroopControl}
    relief::Vector{Dict{Symbol,NamedTuple}}
    objective_mwh::Float64
    termination_status::Symbol
    primal_status::Symbol
    duration_hours::Vector{Float64}
    ramp_limits::Dict{Int,Tuple{Float64,Float64}}
    angle_limits::Dict{Int,Tuple{Float64,Float64}}
    response::Symbol
    emergency::Bool
    avr_targets::Vector{Dict{Int,Float64}}
    avr_bounds::Dict{Int,Tuple{Float64,Float64}}
    avr_movement_per_hour::Float64
    stages::Vector{NamedTuple}
end
