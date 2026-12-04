# Validation layer: common frequency.

function _frequency_contract(case,plants,responses,bounds,angle_bounds;require_responder::Bool=true)
    validate_case(case)
    _check_connected(case)
    length(bounds)==2 && all(isfinite,bounds) && 0<bounds[1]<bounds[2] ||
        throw(ArgumentError("frequency bounds must be finite, positive and strictly ordered"))
    _check_inverter_inputs(case,plants,case.base_frequency)
    ids=vcat([p.generator_id for p in plants],[r.generator_id for r in responses])
    length(ids)==length(unique(ids)) && Set(ids)==Set(g.id for g in case.generators) ||
        throw(ArgumentError("each generator must have exactly one inverter or frequency-response law"))
    gens=Dict(g.id=>g for g in case.generators)
    effective=Dict(g.id=>_active_response_bounds(case,i) for (i,g) in enumerate(case.generators))
    all(r->!gens[r.generator_id].available || effective[r.generator_id][1]<=effective[r.generator_id][2],responses) ||
        throw(ArgumentError("empty effective active-response bounds"))
    responsive=any(p->p.frequency_response && _inverter_context(case,p).online &&
        _inverter_context(case,p).pmax>_inverter_context(case,p).pmin,plants) ||
        any(r->r.gain_pu_per_hz>0 && gens[r.generator_id].available &&
            effective[r.generator_id][2]>effective[r.generator_id][1],responses)
    (!require_responder || responsive) || throw(ArgumentError("at least one available frequency-responsive active range is required"))
    for (id,limits) in angle_bounds
        any(b->b.id==id,case.network.branches) && length(limits)==2 &&
            all(isfinite,limits) && limits[1]<=limits[2] || throw(ArgumentError("invalid branch angle bounds"))
    end
    nothing
end

"""Replay AC physics, frequency bounds, all active laws and inverter capability.

`frequency_sensitive` diagnoses nonzero local response at fixed solved voltage.
False means the reported frequency may lie on a saturated flat response interval;
true is not a proof of uniqueness of the coupled nonlinear AC equilibrium.
"""
function validate_common_frequency(case::Case,r::CommonFrequencyResult;tolerance::Real=1e-6)
    isfinite(tolerance) && tolerance>=0 || throw(ArgumentError("invalid frequency replay tolerance"))
    _frequency_contract(case,r.plants,r.responses,r.frequency_bounds,r.branch_angle_bounds)
    converged=r.opf.termination_status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL)
    f=r.frequency_hz;state=r.opf.state
    if isnothing(state) || !isfinite(f) || f<=0
        return (;valid=false,converged,ac=nothing,inverters=nothing,response_residuals=Float64[],
            frequency_sensitive=false,frequency_valid=false,angles_valid=false)
    end
    frequency_valid=r.frequency_bounds[1]-tolerance<=f<=r.frequency_bounds[2]+tolerance
    ac=validate_equilibrium(case,r.opf)
    inv=validate_static_inverters(case,state,r.plants;frequency_hz=f,tolerance)
    residuals=Float64[];sensitivity=0.0;h=min(1e-5,f/2)
    for law in r.responses
        gi=findfirst(g->g.id==law.generator_id,case.generators);g=case.generators[gi]
        push!(residuals,state.pg[gi]-_frequency_power(case,law,f))
        sensitivity+=abs(_frequency_power(case,law,f-h)-_frequency_power(case,law,f+h))/(2h)
    end
    for plant in r.plants
        inv.valid || break # Invalid voltage/controller states are already rejected; do not evaluate a sensitivity there.
        c=_inverter_context(case,plant)
        response(ff)=inverter_response(case,plant,state.vm[c.terminal];regulated_voltage=state.vm[c.regulated],frequency_hz=ff).p
        sensitivity+=abs(response(f-h)-response(f+h))/(2h)
    end
    bm=Dict(b.id=>i for (i,b) in enumerate(case.network.buses))
    angles_valid=all(!b.available || !haskey(r.branch_angle_bounds,b.id) ||
        r.branch_angle_bounds[b.id][1]-tolerance<=state.va[bm[b.from_bus]]-state.va[bm[b.to_bus]]<=r.branch_angle_bounds[b.id][2]+tolerance
        for b in case.network.branches)
    (;valid=converged && ac.valid && inv.valid && frequency_valid && angles_valid && all(x->isfinite(x)&&abs(x)<=tolerance,residuals),
        converged,ac,inverters=inv,response_residuals=residuals,frequency_sensitive=sensitivity>1e-8,frequency_valid,angles_valid)
end
