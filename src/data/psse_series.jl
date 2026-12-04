# Data layer: psse series.
"""Local-only RAW operating points. `imports` retains confidential source text,
identities and saved states; never serialize this object into a shareable report.
`study` has period loads and generator start hints, not fixed generation schedules.
"""
struct PSSETimeSeries
    study::MultiPeriodStudy
    imports::Vector{PSSEImport}
    saved_reports::Vector{Any}
    changes::Vector{NamedTuple}
    initial_states::Vector{ACState{Float64}}
    build_reports::Vector{Dict{String,Any}}
    generator_technologies::Vector{Dict{Int,Dict{String,Any}}}
    ibr_fits::Vector{Dict{String,Any}}
    reactive_assignments::Vector{Vector{ReactiveControlAssignment}}
end

"""Confidential, persistent-in-memory comparison of RAW snapshots, including
snapshots that cannot form a fixed-equipment MultiPeriodStudy. No solver is run.
Changes compare consecutive periods. `raws` preserves all source material.
"""
struct PSSESeriesInspection
    raws::Vector{PSSERawData}
    changes::Vector{NamedTuple}
end
