# Validation layer: static witnesses.

function validate_static_reactive(case::Case,state::ACState,laws;settings=Dict(),tolerance=1e-8)
    isfinite(tolerance)&&tolerance>=0 || throw(ArgumentError("invalid tolerance"))
    byid,bus=_static_law_context(case,laws);rows=[]
    length(state.pg)==length(case.generators) && length(state.vm)==length(case.network.buses) || throw(ArgumentError("state dimensions"))
    for (i,g) in enumerate(case.generators)
        l=byid[g.id];p=state.pg[i];q=state.qg[i];v=state.vm[bus[g.bus_id]];mv=state.vm[bus[l.measured_bus]]
        lo,hi=_static_bounds(g,l,p,v)
        target=static_reactive_output(g,l,p,q,v,mv;settings=get(settings,g.id,nothing))
        radius_ok=!g.available || ((isnothing(g.s_rated)||hypot(p,q)<=g.s_rated+tolerance) &&
            (isnothing(l.current_limit)||hypot(p,q)<=l.current_limit*v+tolerance))
        valid=abs(q-target)<=tolerance && radius_ok && (!g.available || lo-tolerance<=q<=hi+tolerance)
        push!(rows,(;generator_id=g.id,valid,residual=abs(q-target),capability_valid=radius_ok))
    end
    (;valid=all(x.valid for x in rows),rows)
end

function _static_witness_contract(ws,bounds)
    isempty(ws) && throw(ArgumentError("witnesses required"))
    for (i,w) in enumerate(ws)
        w.anchor<i || throw(ArgumentError("anchor must precede state"))
        if w.anchor>0
            a=ws[w.anchor];a.anchor==0 && isnothing(a.test_bus) || throw(ArgumentError("anchor must be an ordinary preventive state"))
            c=w.case;b=a.case
            # Exact physical and policy match; availability may only be removed.
            _json_data(c.loads)==_json_data(b.loads) && _json_data(c.network.buses)==_json_data(b.network.buses) &&
                _json_data(c.network.shunts)==_json_data(b.network.shunts) && _json_data(c.network.banks)==_json_data(b.network.banks) &&
                c.base_power==b.base_power && c.base_frequency==b.base_frequency || throw(ArgumentError("recourse changed physical data"))
            _json_data(w.laws)==_json_data(a.laws) && w.participation==a.participation && w.angle_limits==a.angle_limits || throw(ArgumentError("recourse changed controls/response"))
            length(c.generators)==length(b.generators) && length(c.network.branches)==length(b.network.branches) || throw(ArgumentError("recourse identities"))
            for (g,h) in zip(c.generators,b.generators)
                (g.id,g.bus_id,g.p_min,g.p_max,g.q_min,g.q_max,g.s_rated)==(h.id,h.bus_id,h.p_min,h.p_max,h.q_min,h.q_max,h.s_rated) && (!g.available||h.available) || throw(ArgumentError("recourse changed generator"))
            end
            for (g,h) in zip(c.network.branches,b.network.branches)
                all(getfield(g,k)==getfield(h,k) for k in fieldnames(typeof(g)) if k!=:available) && (!g.available||h.available) || throw(ArgumentError("recourse changed branch"))
            end
        end
    end
    for (id,b) in bounds
        Set(keys(b)) in (Set((:gain,:v_ref)),Set((:v_ref,))) || throw(ArgumentError("explicit gain/reference or AVR reference bounds required"))
        all(length(x)==2&&all(isfinite,x)&&0<x[1]<=x[2] for x in values(b)) || throw(ArgumentError("invalid design bounds"))
        for w in ws
            law=only(l for l in w.laws if l.generator_id==id)
            if law.mode in (:avr,:smooth_avr)
                Set(keys(b))==Set((:v_ref,)) || throw(ArgumentError("AVR design changes only the target"))
            else
                law.mode in (:droop,:statcom,:smooth_droop) && Set(keys(b))==Set((:gain,:v_ref)) || throw(ArgumentError("shared droop design requires gain/reference bounds"))
            end
        end
    end
    nothing
end
# Common preventive equipment: a single physical setting across all witnesses.
# Outaged selected branches have no electrical tap variable in that witness.
function _static_equipment_contract(ws,taps,shunts)
    first=ws[1].case
    _check_tap_controls(first,taps);_check_shunt_controls(first,shunts)
    for w in ws
        for t in taps
            b=only(b for b in first.network.branches if b.id==t.branch_id)
            c=only(b for b in w.case.network.branches if b.id==t.branch_id)
            all(getfield(b,k)==getfield(c,k) for k in fieldnames(typeof(b)) if k!=:available) || throw(ArgumentError("shared tap physical data differ"))
        end
        for sh in shunts
            _json_data(_simple_bank(first,sh.bank_id))==_json_data(_simple_bank(w.case,sh.bank_id)) || throw(ArgumentError("shared bank data differ"))
        end
    end
end

function _static_cost_contract(ws,costs)
    isempty(costs) && return
    ids=Set(g.id for w in ws for g in w.case.generators)
    all(id in ids for id in keys(costs)) || throw(ArgumentError("unknown cost generator"))
    all(haskey(costs,g.id) for w in ws for g in w.case.generators if g.available) || throw(ArgumentError("missing online generator cost"))
    for lines in values(costs)
        !isempty(lines) && all(length(x)==2 && all(isfinite,x) for x in lines) && issorted(first.(lines)) || throw(ArgumentError("finite convex PWL segments required, in pu-P coordinates"))
    end
end

function validate_static_witnesses(witnesses,result;design_bounds=Dict(),tolerance=1e-8,
    tap_controls=TapControl[],shunt_controls=ShuntControl[],generation_costs=Dict(),objective_limits=Dict())
    ws=StaticWitness[witnesses...];_static_witness_contract(ws,design_bounds)
    length(result.states)==length(ws)==length(result.signals) || return (;valid=false,reason=:state_count)
    Set(keys(result.parameters))==Set(keys(design_bounds)) || return (;valid=false,reason=:design_ids)
    policy=all(Set(keys(value))==Set(keys(design_bounds[id])) && all(design_bounds[id][k][1]-tolerance<=value[k]<=design_bounds[id][k][2]+tolerance for k in keys(design_bounds[id])) for (id,value) in result.parameters)
    _static_equipment_contract(ws,tap_controls,shunt_controls)
    taps=get(result,:taps,Dict());shunts=get(result,:susceptances,Dict())
    Set(keys(taps))==Set(t.branch_id for t in tap_controls) && Set(keys(shunts))==Set(s.bank_id for s in shunt_controls) || return (;valid=false,reason=:equipment_ids)
    equipment=all(isfinite(taps[t.branch_id]) && t.lower-tolerance<=taps[t.branch_id]<=t.upper+tolerance for t in tap_controls) &&
        all(begin p=_shunt_policy(ws[1].case,s);isfinite(shunts[s.bank_id]) && p.lower-tolerance<=shunts[s.bank_id]<=p.upper+tolerance end for s in shunt_controls)
    equipment || return (;valid=false,reason=:equipment_bounds)
    rows=[]
    for (i,w) in enumerate(ws)
        c=_static_probe_case(w)
        isempty(taps) || (c=with_tap_settings(c,taps))
        isempty(shunts) || (c=with_shunt_settings(c,shunts))
        st=result.states[i];free=[ReactiveControlAssignment(g.id,FreeQ()) for g in c.generators]
        physical=validate_equilibrium(c,st;reactive_assignments=free,power_tolerance=tolerance,limit_tolerance=tolerance)
        law=validate_static_reactive(c,st,w.laws;settings=result.parameters,tolerance)
        bus=Dict(b.id=>j for (j,b) in enumerate(c.network.buses))
        angles=all(!b.available || !haskey(w.angle_limits,b.id) || w.angle_limits[b.id][1]-tolerance<=st.va[bus[b.from_bus]]-st.va[bus[b.to_bus]]<=w.angle_limits[b.id][2]+tolerance for b in c.network.branches)
        response=0.
        if w.anchor>0
            base=result.states[w.anchor]
            response=maximum(abs(st.pg[j]-(g.available ? clamp(base.pg[j]+get(w.participation,g.id,0.)*result.signals[i],max(g.p_min,isnothing(g.s_rated) ? -Inf : -g.s_rated),min(g.p_max,isnothing(g.s_rated) ? Inf : g.s_rated)) : 0.)) for (j,g) in enumerate(c.generators))
        end
        ref=only(j for (j,b) in enumerate(c.network.buses) if b.reference)
        valid=physical.valid&&law.valid&&angles&&response<=tolerance&&abs(st.va[ref])<=tolerance
        push!(rows,(;valid,physical,law,response,conditional=!isnothing(w.test_bus)))
    end
    if !isempty(objective_limits)
        metrics=static_witness_metrics(ws,result;generation_costs)
        policy &= all(k in (:q_reserve,:security_margin) ? metrics[k]>=v-tolerance : metrics[k]<=v+tolerance*max(1.,abs(v)) for (k,v) in objective_limits)
    end
    solver=result.termination_status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL)
    (;valid=solver&&policy&&all(x.valid for x in rows),solver_valid=solver,policy_valid=policy,rows)
end
