# Models layer: common frequency.

function _frequency_power(case,r,f)
    gi=findfirst(g->g.id==r.generator_id,case.generators);g=case.generators[gi]
    lo,hi=_active_response_bounds(case,gi)
    g.available ? clamp(r.p_ref+r.gain_pu_per_hz*(r.f_ref_hz-f),lo,hi) : 0.0
end
