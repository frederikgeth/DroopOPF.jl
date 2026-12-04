# Validation layer: static inverters.

function _check_inverter_inputs(case,plants,frequency_hz)
    isfinite(frequency_hz) && frequency_hz>0 || throw(ArgumentError("frequency must be positive and finite"))
    ids=[p.generator_id for p in plants]
    length(unique(ids))==length(ids) || throw(ArgumentError("duplicate inverter generator"))
    for p in plants
        _inverter_context(case,p)
        any(a->a.generator_id==p.generator_id,case.attachments) &&
            throw(ArgumentError("inverter cannot also carry an existing droop attachment"))
    end
    nothing
end

"""Replay inverter command equations, equipment bounds and current/apparent limits.

Returns per-plant rows in supplied order. No state is solved, repaired or clamped.
Power margins/residuals use system pu; current margins use plant pu.
"""
function validate_static_inverters(case::Case,state::ACState,plants;
    frequency_hz::Real=case.base_frequency,tolerance::Real=1e-6)
    isfinite(tolerance) && tolerance>=0 || throw(ArgumentError("invalid inverter tolerance"))
    _check_inverter_inputs(case,plants,frequency_hz)
    length(state.vm)==length(case.network.buses) && length(state.pg)==length(case.generators) &&
        length(state.qg)==length(case.generators) || throw(ArgumentError("inverter replay state dimensions differ"))
    rows=NamedTuple[]
    for plant in plants
        c=_inverter_context(case,plant)
        v=state.vm[c.terminal];vr=state.vm[c.regulated];p=state.pg[c.gi];q=state.qg[c.gi]
        if !all(isfinite,(v,vr,p,q)) || v<=0 || vr<=0
            push!(rows,(;generator_id=plant.generator_id,valid=false,reason=:nonfinite_or_nonpositive_state,
                p_residual=Inf,q_residual=Inf,current_margin=-Inf,apparent_margin=-Inf))
            continue
        end
        target=inverter_response(case,plant,v;regulated_voltage=vr,frequency_hz)
        cp=p/c.ratio;cq=q/c.ratio
        current_margin=plant.i_max-hypot(cp,cq)/v
        apparent_margin=c.ratio*c.s-hypot(p,q)
        box_ok=c.g.p_min-tolerance<=p<=c.g.p_max+tolerance &&
            c.g.q_min-tolerance<=q<=c.g.q_max+tolerance && p<=c.ratio*plant.p_available+tolerance
        valid=abs(p-target.p)<=tolerance && abs(q-target.q)<=tolerance &&
            current_margin>=-tolerance && apparent_margin>=-tolerance && box_ok
        push!(rows,(;generator_id=plant.generator_id,valid,reason=valid ? :passed : :inverter_equilibrium,
            p_residual=p-target.p,q_residual=q-target.q,current_margin,apparent_margin))
    end
    (;valid=all(r->r.valid,rows),rows,tolerance=Float64(tolerance),frequency_hz=Float64(frequency_hz))
end

"""Require native OPF convergence, independent AC replay and inverter-law replay."""
function validate_inverter_opf(case::Case,result::StaticInverterOPFResult; tolerance::Real=1e-6)
    isfinite(tolerance) && tolerance>=0 || throw(ArgumentError("invalid inverter tolerance"))
    converged=result.opf.termination_status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL)
    if isnothing(result.opf.state)
        return (;valid=false,converged,ac=nothing,inverters=nothing)
    end
    ac=validate_equilibrium(case,result.opf)
    inverters=validate_static_inverters(case,result.opf.state,result.plants;
        frequency_hz=result.frequency_hz,tolerance)
    (;valid=converged && ac.valid && inverters.valid,converged,ac,inverters)
end
