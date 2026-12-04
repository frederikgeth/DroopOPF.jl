# Formulations layer: multi period security.
function _build_multi_period_security_problem(studies;duration_hours=ones(length(studies)),
    ramp_limits=Dict(),angle_limits=Dict(),droop_controls=DroopControl[],
    initial_states=fill(Dict(),length(studies)),response=:limit_aware,
    initial_avr_targets=fill(Dict(),length(studies)),initial_relief=fill(Dict(),length(studies)),
    initial_balancing_power=fill(Dict(),length(studies)),
    s2_emergency=false,supplied_avr_schedule=false,smooth_epsilon=1e-6,optimizer_factory=Ipopt.Optimizer,
    optimizer_attributes=Dict(),silent=true,avr_bounds=Dict(),avr_movement_per_hour=.01,
    fixed_base_states=nothing,fixed_base_taps=nothing,fixed_base_shunts=nothing,
    initial_equipment=fill((;taps=Dict(),shunts=Dict()),length(studies)),objective_upper_bound=nothing,objective_policy=:loss,reserve_generator_outages=Int[],reserve_margin_pu=0.)
    ss=Study[studies...];n=length(ss)
    n>0 || throw(ArgumentError("at least one study required"))
    temporal=MultiPeriodStudy([s.case for s in ss];duration_hours,ramp_limits,angle_limits)
    response in (:limit_aware,:s2_proportional) || throw(ArgumentError("unknown response"))
    length(initial_equipment)==n || throw(ArgumentError("one equipment start per period"))
    length(initial_states)==n || throw(ArgumentError("one start dictionary per period"))
    length(initial_avr_targets)==n && length(initial_relief)==n && length(initial_balancing_power)==n ||
        throw(ArgumentError("one warm-start dictionary per period"))
    !s2_emergency && any(!isempty(d) for d in initial_relief) && throw(ArgumentError("relief starts require emergency relief variables"))
    for t in 1:n
        events=Set(c.id for c in ss[t].contingencies)
        all(id->id in events,keys(initial_relief[t])) && all(id->id in events,keys(initial_balancing_power[t])) ||
            throw(ArgumentError("unknown relief or balancing-power start scenario"))
        all(isfinite,values(initial_balancing_power[t])) || throw(ArgumentError("nonfinite balancing-power start"))
        for r in values(initial_relief[t])
            hasproperty(r,:dr) && hasproperty(r,:shed) && length(r.dr)==length(r.shed)==length(ss[t].case.loads) ||
                throw(ArgumentError("relief starts need one DR and shedding value per original load"))
            all(isfinite,r.dr) && all(isfinite,r.shed) || throw(ArgumentError("nonfinite relief start"))
        end
    end
    for (t,equipment) in enumerate(initial_equipment)
        if hasproperty(equipment,:scenarios)
            allowed=Set([:base;[c.id for c in ss[t].contingencies]])
            all(id->id in allowed,keys(equipment.scenarios)) || throw(ArgumentError("unknown equipment-start scenario"))
        end
    end
    all(s->s.mode==:preventive,ss) || throw(ArgumentError("preventive active response required"))
    # Frozen evaluation or explicitly supplied schedules may vary AVR targets.
    # Only the declared AVR target may differ; all other mode/location data match.
    reference_assignments=ss[1].reactive_assignments
    reference_targets=isnothing(reference_assignments) ? Dict() :
        Dict(a.generator_id=>a.mode.voltage_setpoint for a in reference_assignments if a.mode isa AVR)
    all(s->_json_data(s.reactive_assignments)==_json_data(reference_assignments) ||
        ((!isnothing(fixed_base_states) || supplied_avr_schedule) &&
         _json_data(_security_assignments(s.case,s.reactive_assignments,Dict(),reference_targets))==_json_data(reference_assignments)),ss) ||
        throw(ArgumentError("periods require common input assignments except frozen AVR targets"))
    all(s->_json_data(s.tap_controls)==_json_data(ss[1].tap_controls) &&
        _json_data(s.shunt_controls)==_json_data(ss[1].shunt_controls) &&
        _json_data(s.control_policy)==_json_data(ss[1].control_policy) &&
        s.redispatch_limits==ss[1].redispatch_limits,ss) && _period_participation_agrees(ss) ||
        throw(ArgumentError("periods require common equipment/response policy"))
    length(unique(c.control_id for c in droop_controls))==length(droop_controls) || throw(ArgumentError("duplicate droop IDs"))
    _check_mixed_design(ss[1].case,ss[1].reactive_assignments,droop_controls)
    isfinite(smooth_epsilon)&&smooth_epsilon>0 || throw(ArgumentError("invalid smoothing"))
    isfinite(avr_movement_per_hour)&&avr_movement_per_hour>=0 || throw(ArgumentError("invalid AVR movement"))
    objective_policy in (:loss,:reserve,:reserve_loss,:feasibility) || throw(ArgumentError("unknown objective policy"))
    fixed=!isnothing(fixed_base_states)
    fixed && (!isempty(droop_controls)||!isempty(avr_bounds)) && throw(ArgumentError("fixed-base evaluation requires frozen controls"))
    fixed && (length(fixed_base_states)!=n || isnothing(fixed_base_taps) || isnothing(fixed_base_shunts)) &&
        throw(ArgumentError("fixed bases require states, taps and shunts for every period"))
    reserve_ids=Int[reserve_generator_outages...]
    length(unique(reserve_ids))==length(reserve_ids) || throw(ArgumentError("duplicate reserve outage IDs"))
    fixed && !isempty(reserve_ids) && throw(ArgumentError("reserve targets belong to preventive optimization"))
    isfinite(reserve_margin_pu) && reserve_margin_pu>=0 || throw(ArgumentError("invalid reserve margin"))
    model=Model(optimizer_factory);silent && set_silent(model)
    pars=Dict{Int,NamedTuple}()
    for c in droop_controls
        p=_joint_droop_policy(ss[1].case,c)
        pars[c.control_id]=NamedTuple{keys(p.ranges)}(Tuple(_droop_design_variable(model,
            "shared_$(c.control_id)_$k",getfield(p.ranges,k),getfield(p.initial,k);normalize=true) for k in keys(p.ranges)))
    end
    targets=[Dict{Int,Any}() for _ in ss];bounds=Dict{Int,Tuple{Float64,Float64}}()
    assignments=ss[1].reactive_assignments
    for (id,b) in avr_bounds
        !isnothing(assignments) || throw(ArgumentError("AVR scheduling requires explicit assignments"))
        a=only(x for x in assignments if x.generator_id==id)
        a.mode isa AVR || throw(ArgumentError("scheduled generator must have AVR"))
        only(g for g in ss[1].case.generators if g.id==id).available ||
            throw(ArgumentError("cannot schedule an offline AVR"))
        bus=only(x for x in ss[1].case.network.buses if x.id==a.location.bus_id)
        length(b)==2 && all(isfinite,b) && bus.v_min<=b[1]<=b[2]<=bus.v_max || throw(ArgumentError("invalid AVR bounds"))
        bounds[id]=(Float64(b[1]),Float64(b[2]))
    end
    for d in initial_avr_targets
        all(id->haskey(bounds,id),keys(d)) && all(isfinite,values(d)) || throw(ArgumentError("invalid AVR target start"))
    end
    # One physical target per regulated location. Sharing the same scalar also
    # avoids tiny solver-equality differences becoming contradictory setpoints.
    if !isnothing(assignments)
        for group in _active_avr_groups(ss[1].case,assignments)
            selected=[a.generator_id for a in group if haskey(bounds,a.generator_id)]
            isempty(selected) && continue
            lo=maximum(bounds[id][1] for id in selected);hi=minimum(bounds[id][2] for id in selected)
            reference=Float64(first(group).mode.voltage_setpoint)
            lo<=hi || throw(ArgumentError("common-location AVR target bounds do not intersect"))
            if length(selected)<length(group)
                lo<=reference<=hi || throw(ArgumentError("an unscheduled AVR fixes the common target outside the selected bounds"))
                lo=hi=reference
            end
            previous=nothing
            for t in 1:n
                supplied=[initial_avr_targets[t][id] for id in selected if haskey(initial_avr_targets[t],id)]
                isempty(supplied) || maximum(supplied)-minimum(supplied)<=1e-10 ||
                    throw(ArgumentError("common-location AVR starting targets disagree"))
                target_start=isempty(supplied) ? reference : first(supplied)
                target=lo==hi ? lo : @variable(model,lower_bound=lo,upper_bound=hi,
                    start=clamp(target_start,lo,hi),base_name="avr_$(first(selected))_$t")
                for id in selected;targets[t][id]=target;end
                if t>1 && target isa VariableRef
                    cap=avr_movement_per_hour*duration_hours[t-1]
                    @constraint(model,-cap<=target-previous<=cap)
                end
                previous=target
            end
        end
    end
    blocks=[Dict{Symbol,Any}() for _ in ss];rels=[Dict{Symbol,Any}() for _ in ss]
    deltas=[Dict{Symbol,Any}() for _ in ss]
    all_dr=Any[];all_shed=Any[]
    for (t,s) in enumerate(ss)
        events=[:base;[c.id for c in s.contingencies]]
        cases=[s.case;[scenario_case(s.case,c) for c in s.contingencies]]
        for (k,(id,raw)) in enumerate(zip(events,cases))
            if fixed && id==:base
                blocks[t][id]=fixed_base_states[t];continue
            end
            c=s2_emergency && k>1 ? _security_emergency_case(raw) : raw
            prefix="p$(t)_$(k)_";relief=nothing
            if s2_emergency && k>1
                dr=Any[];shed=Any[];rp=Any[0. for _ in c.network.buses];rq=copy(rp);idx=_bus_indices(c.network)
                relief_start=get(initial_relief[t],id,nothing)
                for (i,l) in enumerate(c.loads)
                    d0=isnothing(relief_start) ? 0. : clamp(relief_start.dr[i],0.,.01max(l.p,0.))
                    h0=isnothing(relief_start) ? 0. : clamp(relief_start.shed[i],0.,.1max(l.p,0.))
                    d=@variable(model,lower_bound=0,upper_bound=.01max(l.p,0.),start=d0,base_name=prefix*"dr_$i")
                    h=@variable(model,lower_bound=0,upper_bound=.1max(l.p,0.),start=h0,base_name=prefix*"shed_$i")
                    @constraint(model,d+h<=.1max(l.p,0.))
                    push!(dr,d);push!(shed,h)
                end
                @constraint(model,sum(shed)<=10/c.base_power)
                append!(all_dr,dr);append!(all_shed,shed)
                relief=(;p=[dr[i]+shed[i] for i in eachindex(dr)],
                    q=[l.p>0 ? (dr[i]+shed[i])*l.q/l.p : 0. for (i,l) in enumerate(c.loads)])
                rels[t][id]=(;dr,shed)
            end
            equipment_start=hasproperty(initial_equipment[t],:scenarios) ?
                get(initial_equipment[t].scenarios,id,initial_equipment[t]) : initial_equipment[t]
            tc=[TapControl(x.branch_id;lower=x.lower,upper=x.upper,
                initial=get(equipment_start.taps,x.branch_id,isnothing(x.initial) ? only(b for b in c.network.branches if b.id==x.branch_id).tap_ratio : x.initial),
                nominal=x.nominal) for x in _scenario_tap_controls(s,c)]
            sc=[ShuntControl(x.bank_id;lower=x.lower,upper=x.upper,
                initial=get(equipment_start.shunts,x.bank_id,x.initial),nominal=x.nominal) for x in s.shunt_controls]
            _,v=_build_acopf_model(c;voltage_epsilon=smooth_epsilon,
                reactive_relative_epsilon=smooth_epsilon,reactive_epsilon=nothing,
                silent,shared_model=model,scenario_prefix=prefix,set_objective=false,
                initial_state=get(initial_states[t],id,get(initial_states[t],:base,nothing)),
                droop_parameter_variables=pars,reactive_assignments=s.reactive_assignments,
                tap_controls=isempty(s.tap_controls) ? nothing : tc,
                shunt_controls=isempty(s.shunt_controls) ? nothing : sc,
                normalize_controls=true,sparse_balance=true,load_relief=relief,avr_target_variables=targets[t])
            idx=_bus_indices(c.network)
            for b in c.network.branches
                b.available && haskey(angle_limits,b.id) || continue
                lo,hi=angle_limits[b.id];@constraint(model,lo<=v.va[idx[b.from_bus]]-v.va[idx[b.to_bus]]<=hi)
            end
            blocks[t][id]=v
            if k>1
                base=blocks[t][:base]
                if response==:s2_proportional
                    alpha=_participation(s,c)
                    base_pg=base isa ACState ? base.pg : start_value.(base.pg)
                    delta_start=sum(start_value(v.pg[i])-base_pg[i] for (i,g) in enumerate(c.generators) if g.available;init=0.)
                    delta=@variable(model,start=delta_start,base_name=prefix*"s2_delta")
                    for (i,g) in enumerate(c.generators)
                        g.available || continue
                        @constraint(model,v.pg[i]==base.pg[i]+alpha[i]*delta)
                        if haskey(s.redispatch_limits,g.id)
                            r=s.redispatch_limits[g.id];@constraint(model,-r<=v.pg[i]-base.pg[i]<=r)
                        end
                    end
                    deltas[t][id]=delta
                else
                    deltas[t][id]=_add_response_constraints!(model,s,c,base,v,prefix,:smooth)
                end
                if haskey(initial_balancing_power[t],id)
                    signal=deltas[t][id]
                    signal isa VariableRef || throw(ArgumentError("balancing start requires a response variable"))
                    set_start_value(signal,initial_balancing_power[t][id])
                end
                _couple_equipment!(model,s.control_policy,
                    fixed ? fixed_base_taps[t] : base.taps,fixed ? fixed_base_shunts[t] : base.shunts,v)
            end
        end
    end
    for t in 2:n,(i,g) in enumerate(ss[1].case.generators)
        haskey(ramp_limits,g.id) || continue
        up,down=ramp_limits[g.id];dt=duration_hours[t-1]
        if !fixed
            @constraint(model,-down*dt<=blocks[t][:base].pg[i]-blocks[t-1][:base].pg[i]<=up*dt)
        end
    end
    # Optional explicit full-replacement active reserve targets. These do not
    # replace AC contingency constraints or certify reactive/thermal feasibility.
    for (t,s) in enumerate(ss),gid in reserve_ids
        i=findfirst(g->g.id==gid,s.case.generators)
        !isnothing(i) && s.case.generators[i].available && s.case.generators[i].p_min>=0 ||
            throw(ArgumentError("reserve outage must name an online nonnegative generator"))
        sc=scenario_case(s.case,Contingency(Symbol("reserve_",gid);generator_ids=[gid]))
        alpha=_participation(s,sc)
        sum(alpha)>0 || throw(ArgumentError("reserve outage has no surviving participants"))
        for (j,g) in enumerate(sc.generators)
            g.available && alpha[j]>0 || continue
            lo,hi=_active_response_bounds(sc,j,s.reactive_assignments)
            movement=alpha[j]*(blocks[t][:base].pg[i]+reserve_margin_pu)
            @constraint(model,blocks[t][:base].pg[j]+movement<=hi)
            if haskey(s.redispatch_limits,g.id)
                @constraint(model,movement<=s.redispatch_limits[g.id])
            end
        end
    end
    loss=sum(duration_hours[t]*s.case.base_power*(sum(blocks[t][:base].pg)-sum(l.p for l in s.case.loads)) for (t,s) in enumerate(ss))
    if !isnothing(objective_upper_bound)
        isfinite(objective_upper_bound) || throw(ArgumentError("finite objective upper bound required"))
        @constraint(model,loss<=objective_upper_bound)
    end
    reserve=nothing
    if !fixed && objective_policy in (:reserve,:reserve_loss)
        reserve=@variable(model,lower_bound=0.,upper_bound=1.,base_name="minimum_upward_headroom_fraction")
        participants=0
        for (t,s) in enumerate(ss),(i,g) in enumerate(s.case.generators)
            lo,hi=_active_response_bounds(s.case,i,s.reactive_assignments)
            g.available && get(s.participation,g.id,0.)>0 && hi>lo || continue
            @constraint(model,blocks[t][:base].pg[i]+(hi-lo)*reserve<=hi)
            participants+=1
        end
        participants>0 || throw(ArgumentError("reserve objective requires participating active range"))
    end
    for (k,v) in optimizer_attributes;set_optimizer_attribute(model,k,v);end
    stages=NamedTuple[]
    objectives=(fixed || objective_policy==:feasibility) ? [(:feasibility,0.0)] : isempty(all_shed) ? [(:loss,loss)] : [(:shedding,sum(all_shed)),(:dr,sum(all_dr)),(:loss,loss)]
    if !isnothing(reserve)
        insert!(objectives,length(objectives),(:reserve,-reserve))
        objective_policy==:reserve && pop!(objectives)
    end
    (;model,ss,pars,targets,blocks,deltas,loss,rels,fixed,fixed_base_taps,fixed_base_shunts,temporal,response,s2_emergency,bounds,avr_movement_per_hour,stages,objectives,all_shed,all_dr)
end

_set_security_objective!(model,obj)=@objective(model,Min,obj)
_security_levelset!(model,obj,optimum)=@constraint(model,obj<=optimum+1e-8)
