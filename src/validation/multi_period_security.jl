# Validation layer: multi period security.

# Availability may vary by period. A common declared response policy means each
# generator has the same weight whenever it is online; offline keys are absent
# because Study rejects response policies for unavailable equipment.
function _period_participation_agrees(studies)
    weights=Dict{Int,Float64}()
    for s in studies, g in s.case.generators
        g.available || continue
        w=get(s.participation,g.id,0.)
        haskey(weights,g.id) && weights[g.id]!=w && return false
        weights[g.id]=w
    end
    true
end

"""Replay original AC physics, exact mixed controls, circles, response, relief,
equipment bounds/timing, preventive ramps, angles and objective without solving.
"""
function validate_multi_period_security(studies,result::MultiPeriodSecurityResult;tolerance=1e-6)
    ss=Study[studies...];n=length(ss)
    n==length(result.periods)==length(result.relief)==length(result.duration_hours)==length(result.avr_targets) ||
        return (;valid=false,reason=:period_count)
    rows=NamedTuple[];policy=true;ramp_violation=0.;objective=0.;movement=0.
    controls=result.droop_controls
    policy &= result.response in (:limit_aware,:s2_proportional) &&
        all(d->isfinite(d)&&d>0,result.duration_hours)
    policy &= length(unique(c.control_id for c in controls))==length(controls) &&
        Set(keys(result.droops))==Set(c.control_id for c in controls)
    for c in controls
        p=_joint_droop_policy(ss[1].case,c);s=get(result.droops,c.control_id,nothing)
        policy &= !isnothing(s) && all(getfield(p.ranges,k)[1]-tolerance<=getfield(s,k)<=getfield(p.ranges,k)[2]+tolerance for k in keys(p.ranges))
    end
    for (t,s) in enumerate(ss)
        r=result.periods[t];base=r.states[:base]
        isnothing(base) && return (;valid=false,reason=:missing_base)
        expected=_security_assignments(s.case,s.reactive_assignments,result.droops,result.avr_targets[t])
        policy &= _json_data(expected)==_json_data(r.reactive_assignments)
        ids=Set([:base;[c.id for c in s.contingencies]])
        policy &= Set(keys(r.states))==ids && Set(keys(r.tap_settings))==ids && Set(keys(r.shunt_settings))==ids
        policy &= Set(keys(result.relief[t]))==(result.emergency ? setdiff(ids,Set([:base])) : Set{Symbol}())
        policy &= Set(keys(result.avr_targets[t]))==Set(keys(result.avr_bounds))
        for (id,b) in result.avr_bounds
            v=result.avr_targets[t][id];policy &= b[1]-tolerance<=v<=b[2]+tolerance
            t>1 && (movement=max(movement,abs(v-result.avr_targets[t-1][id])-result.avr_movement_per_hour*result.duration_hours[t-1]))
        end
        for id in ids
            state=get(r.states,id,nothing)
            isnothing(state) && return (;valid=false,reason=:missing_state)
            raw=id==:base ? s.case : scenario_case(s.case,only(c for c in s.contingencies if c.id==id))
            c=result.emergency && id!=:base ? _security_emergency_case(raw) : raw
            for (did,setting) in result.droops
                c=with_droop_settings(Study(c),did,setting).case
            end
            relief_valid=true;dr_mw=0.;shed_mw=0.
            if result.emergency && id!=:base
                rel=result.relief[t][id]
                length(rel.dr)==length(c.loads)==length(rel.shed) || return (;valid=false,reason=:relief_dimensions)
                for (i,l) in enumerate(c.loads)
                    d,h=rel.dr[i],rel.shed[i]
                    relief_valid &= -tolerance<=d<=.01max(l.p,0.)+tolerance &&
                        h>=-tolerance && d+h<=.1max(l.p,0.)+tolerance
                end
                dr_mw=sum(rel.dr)*c.base_power;shed_mw=sum(rel.shed)*c.base_power
                relief_valid &= shed_mw<=10+tolerance*c.base_power
                c=_security_relief_case(c,rel.dr,rel.shed)
            end
            taps=r.tap_settings[id];shunts=r.shunt_settings[id]
            expected_taps=Set(x.branch_id for x in _scenario_tap_controls(s,c))
            equipment_valid=Set(keys(taps))==expected_taps && Set(keys(shunts))==Set(x.bank_id for x in s.shunt_controls)
            for x in _scenario_tap_controls(s,c)
                v=get(taps,x.branch_id,NaN);equipment_valid &= x.lower-tolerance<=v<=x.upper+tolerance
            end
            for x in s.shunt_controls
                p=_shunt_policy(c,x);v=get(shunts,x.bank_id,NaN)
                equipment_valid &= p.lower-tolerance<=v<=p.upper+tolerance
            end
            if id!=:base
                for (family,timing,limits,settings) in ((:tap_settings,s.control_policy.taps,s.control_policy.tap_movement_limits,taps),
                    (:shunt_settings,s.control_policy.shunts,s.control_policy.shunt_movement_limits,shunts))
                    b=getproperty(r,family)[:base]
                    for did in intersect(Set(keys(b)),Set(keys(settings)))
                        cap=timing==:preventive ? 0. : isnothing(limits) ? Inf : get(limits,did,0.)
                        equipment_valid &= abs(settings[did]-b[did])<=cap+tolerance
                    end
                end
            end
            c=with_shunt_settings(with_tap_settings(c,taps),shunts)
            physical=validate_equilibrium(c,state;reactive_assignments=expected)
            idx=_bus_indices(c.network);angle_violation=0.;circle_margin=Inf
            reference=only(i for (i,b) in enumerate(c.network.buses) if b.reference)
            angle_violation=max(angle_violation,abs(state.va[reference]))
            for b in c.network.branches
                b.available && haskey(result.angle_limits,b.id) || continue
                lo,hi=result.angle_limits[b.id];a=state.va[idx[b.from_bus]]-state.va[idx[b.to_bus]]
                angle_violation=max(angle_violation,lo-a,a-hi)
            end
            for (i,g) in enumerate(c.generators)
                g.available && !isnothing(g.s_rated) || continue
                circle_margin=min(circle_margin,g.s_rated-hypot(state.pg[i],state.qg[i]))
            end
            response_violation=0.
            if id!=:base
                alpha=_participation(s,c);delta=get(r.balancing_power,id,NaN)
                for (i,g) in enumerate(c.generators)
                    g.available || continue
                    request=base.pg[i]+alpha[i]*delta
                    if result.response==:limit_aware
                        lo,hi=_response_bounds(s,c,i,base.pg[i]);request=clamp(request,lo,hi)
                    end
                    response_violation=max(response_violation,abs(state.pg[i]-request))
                    if haskey(s.redispatch_limits,g.id)
                        response_violation=max(response_violation,abs(state.pg[i]-base.pg[i])-s.redispatch_limits[g.id])
                    end
                end
            end
            push!(rows,(;period=t,scenario=id,valid=physical.valid&&equipment_valid&&relief_valid&&
                response_violation<=tolerance&&angle_violation<=tolerance,physical,equipment_valid,relief_valid,
                response_violation,angle_violation,circle_margin_pu=circle_margin,dr_mw,shed_mw))
        end
        objective+=result.duration_hours[t]*s.case.base_power*(sum(base.pg)-sum(l.p for l in s.case.loads))
        if t>1
            for (i,g) in enumerate(s.case.generators)
                haskey(result.ramp_limits,g.id) || continue
                up,down=result.ramp_limits[g.id];dt=result.duration_hours[t-1]
                d=base.pg[i]-result.periods[t-1].states[:base].pg[i]
                ramp_violation=max(ramp_violation,d-up*dt,-d-down*dt)
            end
        end
    end
    for stage in result.stages
        if stage.name==:reserve
            delivered=maximum((result.periods[t].states[:base].pg[i]-hi)/(hi-lo)
                for (t,s) in enumerate(ss) for (i,g) in enumerate(s.case.generators)
                for (lo,hi) in (_active_response_bounds(s.case,i,s.reactive_assignments),)
                if g.available && get(s.participation,g.id,0.)>0 && hi>lo)
            policy &= delivered<=stage.objective+1e-8+tolerance
        end
        key=stage.name==:shedding ? :shed : stage.name==:dr ? :dr : nothing
        isnothing(key) && continue
        delivered=sum(sum(getproperty(rel,key)) for period in result.relief for rel in values(period);init=0.)
        policy &= delivered<=stage.objective+1e-8+tolerance
    end
    solver=result.termination_status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL) &&
        all(p->p.termination_status==result.termination_status&&p.primal_status==result.primal_status,result.periods) &&
        all(s->s.status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL),result.stages)
    error=abs(objective-result.objective_mwh)
    (;valid=solver&&policy&&all(r->r.valid,rows)&&ramp_violation<=tolerance&&movement<=tolerance&&error<=tolerance,
        solver_valid=solver,policy_valid=policy,rows,ramp_violation,avr_movement_violation=movement,
        objective_recomputed_mwh=objective,objective_error_mwh=error)
end
