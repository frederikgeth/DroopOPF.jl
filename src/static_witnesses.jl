# Compatibility entrypoint; implementations live in explicit source layers.
# Static reactive laws and coupled operating/probe witnesses. No dynamic model.
export StaticReactiveLaw, StaticWitness, static_reactive_output,
       validate_static_reactive, optimize_static_witnesses, validate_static_witnesses, static_witness_metrics
include("data/static_witnesses.jl")
include("models/static_witnesses.jl")
include("validation/static_witnesses.jl")
include("formulations/static_witnesses.jl")
include("algorithms/static_witnesses.jl")
include("io/static_witnesses.jl")
include("reporting/static_witnesses.jl")
