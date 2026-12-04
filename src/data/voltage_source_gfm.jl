# Data layer: voltage source gfm.
"""Balanced voltage-source GFM settings, with terminal P/Q feedback.

P/Q, impedance, current and apparent ratings use `base_mva` and the terminal
network voltage base. `z_physical` is an additional series connection NOT already
in the network; `z_virtual` is a fixed controller impedance, never a physical loss.
`e_bounds` constrain the virtual source; `u_bounds` constrain converter voltage
before the physical connection. Both are pu. No limiter dynamics are implied.
"""
struct VoltageSourceGFM
    generator_id::Int
    terminal_bus::Int
    base_mva::Float64
    z_physical::ComplexF64
    z_virtual::ComplexF64
    p_ref::Float64
    q_ref::Float64
    f_ref_hz::Float64
    p_droop_hz::Float64
    e_ref::Float64
    q_droop::Float64
    e_bounds::Tuple{Float64,Float64}
    u_bounds::Tuple{Float64,Float64}
    i_max::Float64
    s_max::Float64
    p_available::Float64
    function VoltageSourceGFM(;generator_id::Integer,terminal_bus::Integer,base_mva::Real,
        z_physical::Number,z_virtual::Number,p_ref::Real,q_ref::Real,f_ref_hz::Real,
        p_droop_hz::Real,e_ref::Real,q_droop::Real,e_bounds,u_bounds,
        i_max::Real,s_max::Real,p_available::Real)
        generator_id>0 && terminal_bus>0 || throw(ArgumentError("positive identities required"))
        all(x->isfinite(x)&&x>0,(base_mva,f_ref_hz,p_droop_hz,e_ref,q_droop,i_max,s_max)) ||
            throw(ArgumentError("bases, slopes and ratings must be positive and finite"))
        all(isfinite,(p_ref,q_ref,p_available)) && p_available>=0 || throw(ArgumentError("invalid power declarations"))
        for z in (z_physical,z_virtual)
            isfinite(z) && real(z)>=0 && imag(z)>=0 || throw(ArgumentError("passive resistive/inductive impedances required"))
        end
        abs(z_physical+z_virtual)>0 || throw(ArgumentError("nonzero total impedance required"))
        for b in (e_bounds,u_bounds)
            length(b)==2 && all(isfinite,b) && 0<b[1]<b[2] || throw(ArgumentError("invalid voltage bounds"))
        end
        e_bounds[1]<=e_ref<=e_bounds[2] || throw(ArgumentError("reference outside internal voltage bounds"))
        new(generator_id,terminal_bus,base_mva,z_physical,z_virtual,p_ref,q_ref,f_ref_hz,
            p_droop_hz,e_ref,q_droop,Tuple(Float64.(e_bounds)),Tuple(Float64.(u_bounds)),i_max,s_max,p_available)
    end
end

"""Finite-gain threshold virtual impedance for a voltage-source GFM.

The onset is `onset_fraction * plant.i_max`. The dimensionless multiplier is
`min(max_multiplier, max(0, (abs(I)/onset)^2 - 1))`; added virtual impedance is
`impedance_gain * multiplier` on the plant base. Settings are fixed, not optimized.
Finite impedance does not guarantee the hard current ceiling: the original ceiling
is enforced separately. This is an algebraic controller, not dynamic ride-through.
"""
struct ThresholdVirtualImpedance
    onset_fraction::Float64
    impedance_gain::ComplexF64
    max_multiplier::Float64
    function ThresholdVirtualImpedance(;onset_fraction::Real,impedance_gain::Number,max_multiplier::Real)
        isfinite(onset_fraction) && 0<onset_fraction<1 || throw(ArgumentError("onset fraction must lie strictly between zero and one"))
        isfinite(impedance_gain) && real(impedance_gain)>=0 && imag(impedance_gain)>=0 && abs(impedance_gain)>0 ||
            throw(ArgumentError("positive passive impedance gain required"))
        isfinite(max_multiplier) && max_multiplier>0 || throw(ArgumentError("positive finite multiplier ceiling required"))
        new(onset_fraction,impedance_gain,max_multiplier)
    end
end

"""Network equilibrium, internal phasors and the exact frozen controller contract."""
struct VoltageSourceResult
    opf::ACOPFResult{Float64}
    plants::Vector{VoltageSourceGFM}
    inverters::Vector{StaticInverter}
    responses::Vector{GeneratorFrequencyResponse}
    internal_voltage::Vector{ComplexF64}
    frequency_hz::Float64
    frequency_bounds::Tuple{Float64,Float64}
    solved_frequency::Bool
    limiters::Dict{Int,ThresholdVirtualImpedance}
    limiter_multiplier::Vector{Float64}
    branch_angle_bounds::Dict{Int,Tuple{Float64,Float64}}
end

# Preserve construction of existing unsaturated results.
VoltageSourceResult(opf,plants,inverters,responses,ev,f,bounds,solved)=
    VoltageSourceResult(opf,plants,inverters,responses,ev,f,bounds,solved,
        Dict{Int,ThresholdVirtualImpedance}(),zeros(length(plants)),Dict{Int,Tuple{Float64,Float64}}())
VoltageSourceResult(opf,plants,inverters,responses,ev,f,bounds,solved,limiters,multipliers)=
    VoltageSourceResult(opf,plants,inverters,responses,ev,f,bounds,solved,limiters,multipliers,Dict{Int,Tuple{Float64,Float64}}())
