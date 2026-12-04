# Data layer: joint design.
"""Independent bounds for the existing droop design droop family; omitted fields stay fixed."""
struct DroopControl
    control_id::Int
    bounds::NamedTuple
    initial::Union{Nothing,DroopSettings{Float64}}
    function DroopControl(id::Integer;slope_bounds=nothing,v_ref_bounds=nothing,
        deadband_low_bounds=nothing,deadband_high_bounds=nothing,initial=nothing)
        id>0 || throw(ArgumentError("control ID must be positive"))
        bounds=(slope=slope_bounds,v_ref=v_ref_bounds,deadband_low=deadband_low_bounds,deadband_high=deadband_high_bounds)
        normalized=map(x->isnothing(x) ? nothing : Tuple(Float64.(x)),bounds)
        start=isnothing(initial) ? nothing : DroopSettings{Float64}(Float64(initial.slope),Float64(initial.v_ref),Float64(initial.deadband_low),Float64(initial.deadband_high))
        new(Int(id),normalized,start)
    end
end

struct JointDesignResult
    opf::ACOPFResult{Float64}
    taps::Dict{Int,Float64}
    susceptances::Dict{Int,Float64}
    droops::Dict{Int,DroopSettings{Float64}}
    tap_controls::Vector{TapControl}
    shunt_controls::Vector{ShuntControl}
    droop_controls::Vector{DroopControl}
    encoding::Symbol
    complementarity_residual_max::Union{Nothing,Float64}
    reactive_assignments::Union{Nothing,Vector{ReactiveControlAssignment}}
end

JointDesignResult(opf, taps, susceptances, droops, tap_controls, shunt_controls,
    droop_controls) = JointDesignResult(opf, taps, susceptances, droops,
    tap_controls, shunt_controls, droop_controls, :smooth, nothing, nothing)
