# Models layer: voltage source gfm.

_limiter_law(p,l,current_squared)=min(l.max_multiplier,max(0.,current_squared/(l.onset_fraction*p.i_max)^2-1))

# Passive impedances make |I(lambda)| nonincreasing. The scalar residual
# lambda - law(|I(lambda)|²) is strictly increasing, so bisection is unambiguous.
function _limiter_multiplier(p,l,voltage,internal_voltage)
    lo=0.;hi=l.max_multiplier;delta=internal_voltage-voltage
    for _ in 1:80
        mid=(lo+hi)/2
        i=delta/(p.z_physical+p.z_virtual+mid*l.impedance_gain)
        if mid<_limiter_law(p,l,abs2(i));lo=mid;else;hi=mid;end
    end
    (lo+hi)/2
end

function _voltage_source_context(case,p)
    gi=findfirst(g->g.id==p.generator_id,case.generators)
    isnothing(gi) && throw(ArgumentError("unknown voltage-source generator"))
    g=case.generators[gi]
    g.bus_id==p.terminal_bus || throw(ArgumentError("terminal differs from generator bus"))
    bi=findfirst(b->b.id==p.terminal_bus,case.network.buses)
    isnothing(bi) && throw(ArgumentError("unknown terminal bus"))
    any(a->a.generator_id==p.generator_id,case.attachments) && throw(ArgumentError("duplicate reactive controller"))
    (;gi,bi,g,ratio=p.base_mva/case.base_power)
end

"""Independent complex-phasor evaluation; no clipping or state repair.

`voltage` and `internal_voltage` are complex pu phasors. Physical connection
loss is returned on the plant base. The virtual impedance consumes no energy.
"""
function voltage_source_response(p::VoltageSourceGFM,voltage::Number,internal_voltage::Number;
    limiter::Union{Nothing,ThresholdVirtualImpedance}=nothing)
    all(isfinite,(voltage,internal_voltage)) || throw(ArgumentError("nonfinite voltage"))
    multiplier=isnothing(limiter) ? 0. : _limiter_multiplier(p,limiter,voltage,internal_voltage)
    zv=p.z_virtual+(isnothing(limiter) ? 0im : multiplier*limiter.impedance_gain)
    i=(internal_voltage-voltage)/(p.z_physical+zv)
    u=internal_voltage-zv*i
    s=voltage*conj(i)
    (;current=i,p=real(s),q=imag(s),converter_voltage=u,
        physical_loss=real(p.z_physical)*abs2(i),converter_power=u*conj(i),
        limiter_multiplier=multiplier,effective_virtual_impedance=zv,
        current_within_limit=abs(i)<=p.i_max)
end
