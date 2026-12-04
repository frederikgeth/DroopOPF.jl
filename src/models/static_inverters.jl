# Models layer: static inverters.


"""Construct the main fixed-frequency terminal Q–V study model.

`q_cap_fraction=0.395` caps both Q directions as a fraction of the effective
apparent rating, intersecting supplied asymmetric limits and both capability
circles. It does not reserve reactive headroom. BESS uses either inverter mode;
charging requires a negative source P bound, and energy accounting is external.
No physical frequency-response gain is inferred. Legacy `StaticInverter`
construction retains its previous frequency-aware behavior and uncapped Q box.
"""
function qv_inverter(; q_cap_fraction::Real=0.395, frequency_hz::Real=50.0, kwargs...)
    forbidden=(:frequency_response,:f_ref_hz,:p_droop_hz,:q_control)
    any(k->haskey(kwargs,k),forbidden) &&
        throw(ArgumentError("qv_inverter owns fixed-frequency and Volt/VAR settings"))
    StaticInverter(;kwargs...,q_control=:volt_var,frequency_response=false,
        f_ref_hz=frequency_hz,p_droop_hz=1.0,q_cap_fraction)
end

function _inverter_context(case, plant)
    isnothing(case.network) && throw(ArgumentError("inverter requires an AC network"))
    isfinite(case.base_power) && case.base_power>0 || throw(ArgumentError("invalid system MVA base"))
    gi=findfirst(g->g.id==plant.generator_id,case.generators)
    isnothing(gi) && throw(ArgumentError("unknown inverter generator identity"))
    g=case.generators[gi]
    g.bus_id==plant.terminal_bus || throw(ArgumentError("inverter terminal must equal generator bus"))
    busmap=Dict(b.id=>i for (i,b) in enumerate(case.network.buses))
    all(haskey(busmap,b) for b in (plant.terminal_bus,plant.poi_bus,plant.regulated_bus)) ||
        throw(ArgumentError("unknown terminal, POI or regulated bus"))
    components=_network_components(case.network,Set{Int}())
    any(component->all(b in component for b in (plant.terminal_bus,plant.poi_bus,plant.regulated_bus)),components) ||
        throw(ArgumentError("terminal, POI and regulated bus must share an energized network component"))
    # The sequential projection is valid for boxes containing zero. Positive
    # minimum output / mandatory nonzero Q need an explicit commitment model.
    g.p_min<=0<=g.p_max && g.q_min<=0<=g.q_max ||
        throw(ArgumentError("inverter equipment P/Q boxes must contain zero"))
    ratio=plant.base_mva/case.base_power
    s=isnothing(g.s_rated) ? plant.s_max : min(plant.s_max,g.s_rated/ratio)
    (;g,gi,terminal=busmap[plant.terminal_bus],regulated=busmap[plant.regulated_bus],ratio,
        pmin=g.p_min/ratio,pmax=min(g.p_max/ratio,plant.p_available),
        qmin=plant.reactive_available ? max(g.q_min/ratio,-plant.q_cap_fraction*s) : 0.0,
        qmax=plant.reactive_available ? min(g.q_max/ratio,plant.q_cap_fraction*s) : 0.0,s,
        online=g.available && plant.available)
end

"""Evaluate exact static inverter commands and capability on the case system base.

`terminal_voltage` and `regulated_voltage` are positive voltage magnitudes in pu;
`frequency_hz` is a supplied steady-state frequency, not a solved dynamic state.
"""
function inverter_response(case::Case,plant::StaticInverter,terminal_voltage::Real;
    regulated_voltage::Real=terminal_voltage,frequency_hz::Real=case.base_frequency)
    all(x->isfinite(x)&&x>0,(terminal_voltage,regulated_voltage,frequency_hz)) ||
        throw(ArgumentError("voltage and frequency must be positive and finite"))
    _inverter_response(_inverter_context(case,plant),plant,terminal_voltage,regulated_voltage,frequency_hz)
end

# Shared arithmetic for validated callers that cache topology/context while seeding frequency.
function _inverter_response(c,plant,terminal_voltage,regulated_voltage,frequency_hz)
    pstar=plant.p_ref+(plant.frequency_response ? (plant.f_ref_hz-frequency_hz)/plant.p_droop_hz : 0.0)
    qstar=plant.q_control==:fixed_q ? plant.q_ref : plant.q_ref+
        (max(plant.v_ref-plant.voltage_deadband-regulated_voltage,0)-
         max(regulated_voltage-plant.v_ref-plant.voltage_deadband,0))/plant.q_droop
    radius=min(c.s,terminal_voltage*plant.i_max)
    if !c.online
        p=q=0.0
    elseif plant.priority==:active
        p=clamp(pstar,max(c.pmin,-radius),min(c.pmax,radius))
        h=sqrt(max(radius^2-p^2,0.0))
        q=clamp(qstar,max(c.qmin,-h),min(c.qmax,h))
    else
        q=clamp(qstar,max(c.qmin,-radius),min(c.qmax,radius))
        h=sqrt(max(radius^2-q^2,0.0))
        p=clamp(pstar,max(c.pmin,-h),min(c.pmax,h))
    end
    # q-current denotes the injection component; in I=conj(S/V), Im(I)=-iq.
    (;p=c.ratio*p,q=c.ratio*q,p_plant=p,q_plant=q,
        p_request=pstar,q_request=qstar,radius_plant=radius,
        current_plant=hypot(p,q)/terminal_voltage,
        current_base_ka=plant.base_mva/(sqrt(3)*plant.terminal_base_kv),
        p_limited=abs(p-pstar)>1e-10,q_limited=abs(q-qstar)>1e-10,
        online=c.online,reactive_available=plant.reactive_available)
end
