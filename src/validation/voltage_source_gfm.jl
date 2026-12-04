# Validation layer: voltage source gfm.

function _voltage_source_angles(case,angles)
    for (id,bounds) in angles
        any(b->b.id==id,case.network.branches) && length(bounds)==2 &&
            all(isfinite,bounds) && bounds[1]<=bounds[2] || throw(ArgumentError("invalid branch angle bounds"))
    end
    Dict(Int(k)=>(Float64(v[1]),Float64(v[2])) for (k,v) in angles)
end

function _check_voltage_source_limiters(plants,limiters)
    all(id->any(p->p.generator_id==id,plants),keys(limiters)) ||
        throw(ArgumentError("limiter must belong to a declared voltage source"))
    all(l->l isa ThresholdVirtualImpedance,values(limiters)) || throw(ArgumentError("unsupported limiter"))
end

function _voltage_source_contract(case,plants,inverters,responses,solved)
    validate_case(case); _check_connected(case)
    isempty(plants) && throw(ArgumentError("at least one voltage source required"))
    _check_inverter_inputs(case,inverters,case.base_frequency)
    ids=vcat([p.generator_id for p in plants],[p.generator_id for p in inverters],[r.generator_id for r in responses])
    length(ids)==length(unique(ids)) || throw(ArgumentError("duplicate generator control"))
    all(id->any(g->g.id==id,case.generators),ids) || throw(ArgumentError("unknown generator"))
    solved && Set(ids)!=Set(g.id for g in case.generators) && throw(ArgumentError("solved frequency requires one active law per generator"))
    for p in plants; _voltage_source_context(case,p); end
    # An online source with a nonzero permitted active range is required.
    if solved
        responsive=any(plants) do p
            c=_voltage_source_context(case,p)
            c.g.available && min(c.g.p_max,c.ratio*p.p_available)>c.g.p_min
        end
        responsive |= any(p->p.frequency_response && _inverter_context(case,p).online &&
            _inverter_context(case,p).pmax>_inverter_context(case,p).pmin,inverters)
        responsive |= any(responses) do r
            gi=findfirst(g->g.id==r.generator_id,case.generators)
            lo,hi=_active_response_bounds(case,gi)
            case.generators[gi].available && r.gain_pu_per_hz>0 && hi>lo
        end
        responsive || throw(ArgumentError("no available active-frequency responder"))
    end
end

"""Independent phasor/controller replay plus native AC validation. No state repair."""
function validate_voltage_source_opf(case::Case,r::VoltageSourceResult;tolerance::Real=1e-6)
    isfinite(tolerance) && tolerance>0 || throw(ArgumentError("invalid tolerance"))
    _voltage_source_contract(case,r.plants,r.inverters,r.responses,r.solved_frequency)
    _check_voltage_source_limiters(r.plants,r.limiters)
    _voltage_source_angles(case,r.branch_angle_bounds)
    converged=r.opf.termination_status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL)
    st=r.opf.state;f=r.frequency_hz;b=r.frequency_bounds
    frequency_valid=all(isfinite,b) && 0<b[1]<=b[2] && (r.solved_frequency ? b[1]<b[2] : b[1]==b[2]) && isfinite(f) && b[1]-tolerance<=f<=b[2]+tolerance
    if isnothing(st) || length(r.internal_voltage)!=length(r.plants) || length(r.limiter_multiplier)!=length(r.plants) || !frequency_valid
        return (;valid=false,converged,frequency_valid,ac=nothing,plants=NamedTuple[])
    end
    ac=validate_equilibrium(case,r.opf)
    inv=validate_static_inverters(case,st,r.inverters;frequency_hz=f,tolerance)
    rows=NamedTuple[]
    for (p,e,lm) in zip(r.plants,r.internal_voltage,r.limiter_multiplier)
        c=_voltage_source_context(case,p);g=c.g;ratio=c.ratio
        if !g.available
            residual=max(abs(e),abs(st.pg[c.gi]),abs(st.qg[c.gi]),abs(lm))
            push!(rows,(;generator_id=p.generator_id,valid=isfinite(residual)&&residual<=tolerance,residual,current=0.,physical_loss_mw=0.,limiter_mode=:offline,limiter_multiplier=lm))
            continue
        end
        if !isfinite(e) || !isfinite(st.vm[c.bi]) || !isfinite(st.va[c.bi]) || st.vm[c.bi]<=0
            push!(rows,(;generator_id=p.generator_id,valid=false,residual=Inf,current=NaN,physical_loss_mw=NaN,limiter_mode=:invalid,limiter_multiplier=lm));continue
        end
        vv=st.vm[c.bi]*cis(st.va[c.bi]);limiter=get(r.limiters,p.generator_id,nothing)
        a=voltage_source_response(p,vv,e;limiter)
        limiter_mode=isnothing(limiter) ? :disabled :
            (a.limiter_multiplier<=tolerance ? :inactive :
             a.limiter_multiplier>=limiter.max_multiplier-tolerance ? :ceiling : :active)
        residual=maximum(abs.((st.pg[c.gi]-ratio*a.p,st.qg[c.gi]-ratio*a.q,
            f-p.f_ref_hz+p.p_droop_hz*(a.p-p.p_ref),abs(e)-p.e_ref+p.q_droop*(a.q-p.q_ref),lm-a.limiter_multiplier)))
        envelope=abs(a.current)<=p.i_max+tolerance && hypot(a.p,a.q)<=p.s_max+tolerance &&
            a.p<=p.p_available+tolerance && p.e_bounds[1]-tolerance<=abs(e)<=p.e_bounds[2]+tolerance &&
            p.u_bounds[1]-tolerance<=abs(a.converter_voltage)<=p.u_bounds[2]+tolerance
        push!(rows,(;generator_id=p.generator_id,valid=isfinite(residual)&&residual<=tolerance&&envelope,
            residual,current=abs(a.current),physical_loss_mw=p.base_mva*a.physical_loss,limiter_mode,limiter_multiplier=lm))
    end
    bm=Dict(b.id=>i for (i,b) in enumerate(case.network.buses))
    angles_valid=all(!b.available || !haskey(r.branch_angle_bounds,b.id) ||
        r.branch_angle_bounds[b.id][1]-tolerance<=st.va[bm[b.from_bus]]-st.va[bm[b.to_bus]]<=r.branch_angle_bounds[b.id][2]+tolerance
        for b in case.network.branches)
    response_valid=all(abs(st.pg[findfirst(g->g.id==law.generator_id,case.generators)]-_frequency_power(case,law,f))<=tolerance for law in r.responses)
    (;valid=converged&&ac.valid&&inv.valid&&frequency_valid&&response_valid&&angles_valid&&all(x->x.valid,rows),
        converged,frequency_valid,angles_valid,ac,plants=rows)
end
