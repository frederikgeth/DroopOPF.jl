# Data layer: static inverters.
"""Explicit aggregate inverter settings for a static positive-sequence study.

P/Q references and available active power are on `base_mva`; current is on
`base_mva/(sqrt(3)*terminal_base_kv)`. Voltage is on the network terminal base.
`:gfl` supports fixed Q or Volt/VAR. `:gfm` requires local Q/V; P/f response
is controlled by `frequency_response`. Use `qv_inverter` for the main study.
This equilibrium model does not establish dynamic voltage-forming performance.
"""
struct StaticInverter
    generator_id::Int
    terminal_bus::Int
    poi_bus::Int
    regulated_bus::Int
    mode::Symbol
    priority::Symbol
    q_control::Symbol
    base_mva::Float64
    terminal_base_kv::Float64
    i_max::Float64
    s_max::Float64
    p_available::Float64
    p_ref::Float64
    q_ref::Float64
    v_ref::Float64
    q_droop::Float64
    voltage_deadband::Float64
    f_ref_hz::Float64
    p_droop_hz::Float64
    available::Bool
    reactive_available::Bool
    frequency_response::Bool
    q_cap_fraction::Float64
    function StaticInverter(; generator_id::Integer, terminal_bus::Integer,
        poi_bus::Integer=terminal_bus, regulated_bus::Integer=terminal_bus,
        mode::Symbol, priority::Symbol, q_control::Symbol,
        base_mva::Real, terminal_base_kv::Real, i_max::Real, s_max::Real,
        p_available::Real, p_ref::Real, q_ref::Real,
        v_ref::Real, q_droop::Real, voltage_deadband::Real=0.0,
        f_ref_hz::Real, p_droop_hz::Real,
        available::Bool=true, reactive_available::Bool,
        frequency_response::Bool=(mode==:gfm), q_cap_fraction::Real=1.0)
        all(>(0),(generator_id,terminal_bus,poi_bus,regulated_bus)) ||
            throw(ArgumentError("plant generator and bus identities must be positive"))
        mode in (:gfl,:gfm) || throw(ArgumentError("mode must be :gfl or :gfm"))
        priority in (:active,:reactive) || throw(ArgumentError("priority must be :active or :reactive"))
        q_control in (:fixed_q,:volt_var) || throw(ArgumentError("unsupported inverter Q control"))
        mode==:gfm && (q_control!=:volt_var || regulated_bus!=terminal_bus) &&
            throw(ArgumentError("static GFM requires local terminal Q/V droop"))
        isfinite(q_cap_fraction) && 0<=q_cap_fraction<=1 ||
            throw(ArgumentError("q_cap_fraction must be finite and in [0,1]"))
        frequency_response && mode!=:gfm &&
            throw(ArgumentError("frequency response requires GFM mode"))
        positive=(base_mva,terminal_base_kv,i_max,s_max,v_ref,q_droop,f_ref_hz,p_droop_hz)
        all(x->isfinite(x)&&x>0,positive) || throw(ArgumentError("bases, ratings and droop slopes must be finite and positive"))
        all(isfinite,(p_available,p_ref,q_ref,voltage_deadband)) || throw(ArgumentError("commands must be finite"))
        p_available>=0 && voltage_deadband>=0 || throw(ArgumentError("availability and deadband must be nonnegative"))
        new(Int(generator_id),Int(terminal_bus),Int(poi_bus),Int(regulated_bus),mode,priority,q_control,
            Float64(base_mva),Float64(terminal_base_kv),Float64(i_max),Float64(s_max),
            Float64(p_available),Float64(p_ref),Float64(q_ref),Float64(v_ref),Float64(q_droop),
            Float64(voltage_deadband),Float64(f_ref_hz),Float64(p_droop_hz),available,reactive_available,frequency_response,Float64(q_cap_fraction))
    end
end

"""Static-inverter OPF output retaining the controller settings and frequency."""
struct StaticInverterOPFResult
    opf::ACOPFResult{Float64}
    plants::Vector{StaticInverter}
    frequency_hz::Float64
end
