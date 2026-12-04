# Algorithms layer: network design contract.
"""Numerical budgets for the prepared-network workflow; no physical limits are changed."""
const NETWORK_DESIGN_DEFAULTS = (hessian="limited-memory", max_iterations=3000, max_seconds=1200.0,
    initialization_max_iterations=3000, initialization_max_seconds=1200.0)
function solve_network_series end
function solve_network_design end
