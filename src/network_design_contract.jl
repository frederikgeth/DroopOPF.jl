# Compatibility entrypoint; implementations live in explicit source layers.
export NETWORK_DESIGN_DEFAULTS

export NetworkDesignContract, solve_network_design, replay_network_design,
    write_network_contract, read_network_contract, network_contract_digest
export solve_network_series, replay_network_series

export write_network_design, read_network_design
include("data/network_design_contract.jl")
include("validation/network_design_contract.jl")
include("algorithms/network_design_contract.jl")
include("io/network_design_contract.jl")
