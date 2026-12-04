# Reporting layer: static witnesses.

"""Recompute objective metrics on materialized physical states. Cost units are
explicit input PWL units; Q reserve is distance to each effective Q limit divided
by that generator's declared Q-box width. Security margin additionally includes
voltage-band and both-terminal rating fractions. Neither is deliverable Q reserve.
"""
function static_witness_metrics(witnesses,result;generation_costs=Dict())
    ws=StaticWitness[witnesses...];length(ws)==length(result.states) || throw(ArgumentError("state count"))
    _static_cost_contract(ws,generation_costs)
    loss=0.;cost=0.;vd=0.;qr=.5;network=.5
    for (i,w) in enumerate(ws)
        c=_static_probe_case(w);isempty(result.taps)||(c=with_tap_settings(c,result.taps));isempty(result.susceptances)||(c=with_shunt_settings(c,result.susceptances));st=result.states[i]
        loss+=w.weight*c.base_power*(sum(st.pg)-sum(l.p for l in c.loads))
        if !isempty(generation_costs)
            cost+=w.weight*sum(maximum(m*st.pg[j]+b for (m,b) in generation_costs[g.id]) for (j,g) in enumerate(c.generators) if g.available)
        end
        vd+=sum(((v-1.)/.1)^2 for v in st.vm)/(length(ws)*length(st.vm))
        idx=Dict(b.id=>j for (j,b) in enumerate(c.network.buses))
        for (j,g) in enumerate(c.generators)
            (!g.available || g.q_max==g.q_min) && continue
            lo=g.q_min;hi=g.q_max;width=hi-lo;l=only(l for l in w.laws if l.generator_id==g.id)
            for rating in (g.s_rated,isnothing(l.current_limit) ? nothing : l.current_limit*st.vm[idx[g.bus_id]])
                isnothing(rating)&&continue
                cap=sqrt(max(0.,rating^2-st.pg[j]^2));lo=max(lo,-cap);hi=min(hi,cap)
            end
            qr=min(qr,(st.qg[j]-lo)/width,(hi-st.qg[j])/width)
        end
        for (j,b) in enumerate(c.network.buses)
            width=b.v_max-b.v_min
            network=min(network,width>0 ? min(st.vm[j]-b.v_min,b.v_max-st.vm[j])/width : 0.)
        end
        flows=branch_flows(c.network,st)
        for (j,b) in enumerate(c.network.branches)
            b.available || continue
            network=min(network,b.thermal_limit>0 ? 1-max(abs(flows.from[j]),abs(flows.to[j]))/b.thermal_limit : 0.)
        end
    end
    (;loss,cost=isempty(generation_costs) ? nothing : cost,q_reserve=qr,security_margin=min(qr,network),voltage_deviation=vd)
end
