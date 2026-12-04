# Models layer: static witnesses.

function _static_law_context(case,laws)
    ids=[g.id for g in case.generators]
    Set(x.generator_id for x in laws)==Set(ids) && length(laws)==length(ids) || throw(ArgumentError("one law per generator required"))
    buses=Dict(b.id=>i for (i,b) in enumerate(case.network.buses))
    for law in laws
        haskey(buses,law.measured_bus) || throw(ArgumentError("unknown measurement bus"))
        g=only(g for g in case.generators if g.id==law.generator_id)
        law.mode==:svc && !(g.p_min==g.p_max==g.initial_p==0) && throw(ArgumentError("ideal SVC has zero active capability"))
    end
    Dict(l.generator_id=>l for l in laws),buses
end

function _static_bounds(g,law,p,v)
    low=g.q_min;high=g.q_max
    for r in (g.s_rated,isnothing(law.current_limit) ? nothing : law.current_limit*v)
        isnothing(r) && continue
        cap=sqrt(max(r*r-p*p,0.));low=max(low,-cap);high=min(high,cap)
    end
    low,high
end

"""Exact requested/clipped Q. AVR uses Q as the projection's fixed-point input."""
function static_reactive_output(g,law::StaticReactiveLaw,p,q,terminal_v,measured_v;settings=nothing)
    !g.available && return 0.
    par=law.parameters;lo,hi=_static_bounds(g,law,p,terminal_v)
    gain=isnothing(settings) || !haskey(settings,:gain) ? get(par,:gain,0.) : settings.gain
    ref=isnothing(settings) || !haskey(settings,:v_ref) ? get(par,:v_ref,1.) : settings.v_ref
    if law.mode==:fixed_q
        return par.q_ref # fixed Q is not silently released at a capability boundary
    elseif law.mode==:fixed_pf
        desired=par.q_over_p*p
    elseif law.mode==:piecewise
        x=par.extrapolation==:clamp ? clamp(measured_v,first(par.voltages),last(par.voltages)) : measured_v
        j=clamp(searchsortedlast(par.voltages,x),1,length(par.voltages)-1)
        desired=par.reactive[j]+(par.reactive[j+1]-par.reactive[j])/(par.voltages[j+1]-par.voltages[j])*(x-par.voltages[j])
    elseif law.mode in (:avr,:smooth_avr)
        desired=q+(law.mode==:smooth_avr ? par.projection_gain : 1.)*(ref-measured_v)
    elseif law.mode==:smooth_droop
        action=par.deadband==0 ? ref-measured_v : _smooth_positive(ref-par.deadband-measured_v,par.voltage_epsilon)-_smooth_positive(measured_v-ref-par.deadband,par.voltage_epsilon)
        desired=par.q_ref+gain*action
    else
        e=measured_v-ref;action=max(e-par.deadband,0)-max(-e-par.deadband,0)
        desired=law.mode==:svc ? clamp(par.b_ref-gain*action,par.b_min,par.b_max)*terminal_v^2 : par.q_ref-gain*action
    end
    law.mode in (:smooth_droop,:smooth_avr) && return lo+_smooth_positive(desired-lo,par.reactive_epsilon)-_smooth_positive(desired-hi,par.reactive_epsilon)
    clamp(desired,lo,hi)
end

function _static_probe_case(w)
    isnothing(w.test_bus) && return w.case
    c=w.case;id=maximum((l.id for l in c.loads);init=0)+1
    Case(c.id*"/conditional-Q";base_power=c.base_power,base_frequency=c.base_frequency,network=c.network,
        loads=[c.loads;Load(id,w.test_bus;p=0.,q=-w.test_q)],generators=c.generators,controls=c.controls,attachments=c.attachments)
end
