# Validation layer: initialization.

"""Replay every coupled state plus declared symmetric base-point reserve endpoints."""
function validate_preventive_dispatch(r;tolerance=1e-6)
    isfinite(tolerance) && tolerance>=0 || throw(ArgumentError("invalid preventive replay tolerance"))
    isempty(r.results) && return (;valid=false,states_valid=false,reserves_valid=false)
    states_valid=length(r.cases)==length(r.results) && all(zip(r.cases,r.results)) do (c,x)
        x.plants==r.plants || return false
        if x isa CommonFrequencyResult
            x.responses==r.responses && x.frequency_bounds==r.frequency_bounds && x.branch_angle_bounds==r.branch_angle_bounds || return false
        end
        check=x isa CommonFrequencyResult ? validate_common_frequency(c,x) : validate_inverter_opf(c,x)
        bm=Dict(b.id=>i for (i,b) in enumerate(c.network.buses));s=x.opf.state
        check.valid && all(!b.available || !haskey(r.branch_angle_bounds,b.id) ||
            r.branch_angle_bounds[b.id][1]-tolerance<=s.va[bm[b.from_bus]]-s.va[bm[b.to_bus]]<=r.branch_angle_bounds[b.id][2]+tolerance for b in c.network.branches)
    end
    c=first(r.cases);s=first(r.results).opf.state
    expected=Dict{Int,Float64}()
    for (i,g) in enumerate(c.generators)
        g.available || continue
        lo,hi=_active_response_bounds(c,i)
        pi=findfirst(p->p.generator_id==g.id,r.plants)
        if !isnothing(pi)
            p=r.plants[pi];ctx=_inverter_context(c,p);ctx.online || continue
            lo=max(lo,ctx.pmin*ctx.ratio);hi=min(hi,ctx.pmax*ctx.ratio)
            gain=p.frequency_response ? ctx.ratio/p.p_droop_hz : 0.
        else
            gain=only(law.gain_pu_per_hz for law in r.responses if law.generator_id==g.id)
        end
        gain>0 && hi>lo && (expected[g.id]=r.reserve_fraction*(hi-lo))
    end
    reserve_metadata=isfinite(r.reserve_fraction) && -tolerance<=r.reserve_fraction<=.5+tolerance &&
        Set(keys(expected))==Set(keys(r.reserves)) &&
        all(abs(r.reserves[id]-amount)<=tolerance for (id,amount) in expected)
    reserves_valid=reserve_metadata && all(r.reserves) do (id,reserve)
        i=findfirst(g->g.id==id,c.generators);g=c.generators[i];lo,hi=_active_response_bounds(c,i)
        pi=findfirst(p->p.generator_id==id,r.plants);radius=g.s_rated;current=Inf;gain=0.
        if !isnothing(pi)
            p=r.plants[pi];ctx=_inverter_context(c,p);lo=max(lo,ctx.pmin*ctx.ratio);hi=min(hi,ctx.pmax*ctx.ratio)
            radius=ctx.s*ctx.ratio;current=s.vm[ctx.terminal]*p.i_max*ctx.ratio
            gain=p.frequency_response ? ctx.ratio/p.p_droop_hz : 0.
        else
            gain=only(law.gain_pu_per_hz for law in r.responses if law.generator_id==id)
        end
        isfinite(reserve) && reserve>=-tolerance && gain>0 &&
        reserve<=gain*min(c.base_frequency-r.frequency_bounds[1],r.frequency_bounds[2]-c.base_frequency)+tolerance &&
        all((-1.,1.)) do sign
            p=s.pg[i]+sign*reserve
            lo-tolerance<=p<=hi+tolerance && (isnothing(radius) || hypot(p,s.qg[i])<=radius+tolerance) &&
                hypot(p,s.qg[i])<=current+tolerance
        end
    end
    (;valid=states_valid&&reserves_valid,states_valid,reserves_valid)
end
