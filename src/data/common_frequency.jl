# Data layer: common frequency.
"""Declared primary active response on the case system MVA base.

`P(f) = clamp(p_ref + gain_pu_per_hz*(f_ref_hz-f), Pmin, Pmax)`.
Zero gain holds the clipped reference. Bounds intersect source P limits, apparent
rating and native attached-control active limits. The coupled apparent circle is
also enforced by the AC model; source equipment limits are never widened.
This is a settled response law, with no inertia, delay, deadband or load damping.
"""
struct GeneratorFrequencyResponse
    generator_id::Int
    p_ref::Float64
    gain_pu_per_hz::Float64
    f_ref_hz::Float64
    function GeneratorFrequencyResponse(;generator_id::Integer,p_ref::Real,
        gain_pu_per_hz::Real,f_ref_hz::Real)
        generator_id>0 && all(isfinite,(p_ref,gain_pu_per_hz,f_ref_hz)) &&
            gain_pu_per_hz>=0 && f_ref_hz>0 || throw(ArgumentError("invalid frequency response declaration"))
        new(Int(generator_id),Float64(p_ref),Float64(gain_pu_per_hz),Float64(f_ref_hz))
    end
end

"""A conditional AC equilibrium with common frequency and a complete active-response contract."""
struct CommonFrequencyResult
    opf::ACOPFResult{Float64}
    plants::Vector{StaticInverter}
    responses::Vector{GeneratorFrequencyResponse}
    frequency_hz::Float64
    frequency_bounds::Tuple{Float64,Float64}
    branch_angle_bounds::Dict{Int,Tuple{Float64,Float64}}
end
