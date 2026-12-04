# Data layer: initialization.
"""Numerical seed, never a security witness. Residual is system-base active power."""
struct InitializationSeed
    state::ACState{Float64}
    frequency_hz::Float64
    provenance::Symbol
    balance_residual::Float64
    bracketed::Bool
end
