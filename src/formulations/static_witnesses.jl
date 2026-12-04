# Formulations layer: static witnesses.

function _static_law_constraints!(model,c,vars,laws,settings)
    byid,bus=_static_law_context(c,laws)
    for (i,g) in enumerate(c.generators)
        !g.available && continue
        l=byid[g.id];p=l.parameters;pg=vars.pg[i];qg=vars.qg[i];v=vars.vm[bus[g.bus_id]];mv=vars.vm[bus[l.measured_bus]]
        lo=g.q_min;hi=g.q_max
        for radius in (g.s_rated,isnothing(l.current_limit) ? nothing : @NLexpression(model,l.current_limit*v))
            isnothing(radius) && continue
            @NLconstraint(model,pg^2+qg^2<=radius^2)
            # Numerical derivative guard only; exact circles above retain limits.
            cap=@NLexpression(model,sqrt(max(radius^2-pg^2,1e-20)))
            lo=@NLexpression(model,max(lo,-cap));hi=@NLexpression(model,min(hi,cap))
        end
        setting=get(settings,g.id,nothing)
        gain=isnothing(setting) ? get(p,:gain,0.) : get(setting,:gain,get(p,:gain,0.))
        ref=isnothing(setting) ? get(p,:v_ref,1.) : setting.v_ref
        if l.mode==:fixed_q
            @constraint(model,qg==p.q_ref);continue
        elseif l.mode==:fixed_pf
            desired=@NLexpression(model,p.q_over_p*pg)
        elseif l.mode in (:avr,:smooth_avr)
            projection=l.mode==:smooth_avr ? p.projection_gain : 1.
            desired=@NLexpression(model,qg+projection*(ref-mv))
        elseif l.mode==:smooth_droop
            if p.deadband==0
                desired=@NLexpression(model,p.q_ref+gain*(ref-mv))
            else
                op=gensym(:static_voltage_softplus);JuMP.register(model,op,1,z->_smooth_positive(z,p.voltage_epsilon);autodiff=true)
                action=JuMP.add_nonlinear_expression(model,Expr(:call,:-,Expr(:call,op,Expr(:call,:-,Expr(:call,:-,ref,p.deadband),mv)),Expr(:call,op,Expr(:call,:-,Expr(:call,:-,mv,ref),p.deadband))))
                desired=@NLexpression(model,p.q_ref+gain*action)
            end
        elseif l.mode==:piecewise
            xs=p.voltages;ys=p.reactive
            x=p.extrapolation==:clamp ? @NLexpression(model,min(xs[end],max(xs[1],mv))) : mv
            slopes=diff(ys)./diff(xs);desired=@NLexpression(model,ys[1]+slopes[1]*(x-xs[1]))
            for k in 2:length(slopes)
                dm=slopes[k]-slopes[k-1];knot=xs[k]
                desired=@NLexpression(model,desired+dm*max(x-knot,0.))
            end
        else
            action=@NLexpression(model,max(mv-ref-p.deadband,0.)-max(ref-mv-p.deadband,0.))
            desired=l.mode==:svc ? @NLexpression(model,min(p.b_max,max(p.b_min,p.b_ref-gain*action))*v^2) : @NLexpression(model,p.q_ref-gain*action)
        end
        if l.mode in (:smooth_droop,:smooth_avr)
            op=gensym(:static_reactive_softplus);JuMP.register(model,op,1,z->_smooth_positive(z,p.reactive_epsilon);autodiff=true)
            clip=Expr(:call,:+,lo,Expr(:call,:-,Expr(:call,op,Expr(:call,:-,desired,lo)),Expr(:call,op,Expr(:call,:-,desired,hi))))
            JuMP.add_nonlinear_constraint(model,Expr(:call,Symbol("=="),qg,clip))
        else
            @NLconstraint(model,qg==min(hi,max(lo,desired)))
        end
    end
end
function _build_static_witness_problem(witnesses;design_bounds=Dict(),initial_parameters=Dict(),
    initial_states=fill(nothing,length(witnesses)),initial_signals=zeros(length(witnesses)),
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict(),objective=:loss,dispatch_reference=nothing,silent=true,
    tap_controls=TapControl[],shunt_controls=ShuntControl[],
    generation_costs=Dict(),cost_scale=1e4,objective_limits=Dict())
    ws=StaticWitness[witnesses...];_static_witness_contract(ws,design_bounds)
    _static_equipment_contract(ws,tap_controls,shunt_controls)
    objective in (:loss,:feasibility,:dispatch,:cost,:q_reserve,:security_margin,:voltage_deviation) || throw(ArgumentError("unknown objective"))
    _static_cost_contract(ws,generation_costs)
    (objective!=:cost && !haskey(objective_limits,:cost)) || !isempty(generation_costs) || throw(ArgumentError("explicit costs required"))
    isfinite(cost_scale)&&cost_scale>0 || throw(ArgumentError("positive cost scale required"))
    all(k in (:loss,:cost,:q_reserve,:security_margin,:voltage_deviation) && isfinite(v) for (k,v) in objective_limits) || throw(ArgumentError("invalid objective limit"))
    all(!(k in (:q_reserve,:security_margin)) || 0<=v<=.5 for (k,v) in objective_limits) || throw(ArgumentError("reserve fraction outside0–0.5"))
    length(initial_states)==length(initial_signals)==length(ws) || throw(ArgumentError("one start per witness"))
    all(isfinite,initial_signals) || throw(ArgumentError("nonfinite signal starts"))
    model=Model(optimizer_factory);silent&&set_silent(model)
    for (k,v) in optimizer_attributes;set_optimizer_attribute(model,k,v);end
    settings=Dict{Int,NamedTuple}()
    for (id,b) in design_bounds
        l=only(l for l in ws[1].laws if l.generator_id==id);init=get(initial_parameters,id,haskey(b,:gain) ? (;gain=l.parameters.gain,v_ref=l.parameters.v_ref) : (;v_ref=l.parameters.v_ref))
        Set(keys(init))==Set(keys(b)) && all(b[k][1]<=init[k]<=b[k][2] for k in keys(b)) || throw(ArgumentError("design start outside bounds"))
        gain=haskey(b,:gain) ? @variable(model,lower_bound=b.gain[1],upper_bound=b.gain[2],start=init.gain,base_name="gain_$id") : nothing
        ref=@variable(model,lower_bound=b.v_ref[1],upper_bound=b.v_ref[2],start=init.v_ref,base_name="reference_$id")
        settings[id]=isnothing(gain) ? (;v_ref=ref) : (;gain,v_ref=ref)
    end
    need_security=objective==:security_margin || haskey(objective_limits,:security_margin)
    need_q=need_security || objective==:q_reserve || haskey(objective_limits,:q_reserve)
    # A prescribed floor has no objective incentive to increase. Substitute it
    # exactly rather than adding global auxiliary columns/slack degeneracy to
    # every scenario. Primary reserve maximization retains variable headroom.
    qfloor=max(get(objective_limits,:q_reserve,0.),get(objective_limits,:security_margin,0.))
    sfloor=get(objective_limits,:security_margin,0.)
    qr=need_q ? (objective in (:q_reserve,:security_margin) ? @variable(model,lower_bound=0.,upper_bound=.5,start=qfloor,base_name="q_headroom") : qfloor) : nothing
    sm=need_security ? (objective==:security_margin ? @variable(model,lower_bound=0.,upper_bound=.5,start=sfloor,base_name="network_headroom") : sfloor) : nothing
    need_security && !(qr isa Number && sm isa Number) && @constraint(model,sm<=qr)
    variables=[];signals=Any[];shared_taps=Dict{Int,Any}();shared_shunts=Dict{Int,Any}()
    for (i,w) in enumerate(ws)
        c=_static_probe_case(w);free=[ReactiveControlAssignment(g.id,FreeQ()) for g in c.generators]
        active_taps=[t for t in tap_controls if only(b for b in c.network.branches if b.id==t.branch_id).available]
        _,vars=_build_acopf_model(c;voltage_epsilon=1e-9,reactive_relative_epsilon=1e-9,reactive_epsilon=nothing,
            silent,shared_model=model,scenario_prefix="w$(i)_",set_objective=false,initial_state=initial_states[i],
            reactive_assignments=free,sparse_balance=true,
            tap_controls=isempty(tap_controls)&&!need_security ? nothing : active_taps,
            shunt_controls=isempty(shunt_controls) ? nothing : shunt_controls,
            thermal_margin=need_security ? sm : 0.)
        for (localvars,shared) in ((vars.taps,shared_taps),(vars.shunts,shared_shunts))
            for (id,x) in localvars
                if haskey(shared,id)
                    @constraint(model,x==shared[id])
                else
                    shared[id]=x
                end
            end
        end
        push!(variables,vars);_static_law_constraints!(model,c,vars,w.laws,settings)
        bus=Dict(b.id=>j for (j,b) in enumerate(c.network.buses))
        if need_q
            for (j,g) in enumerate(c.generators)
                (!g.available || g.q_max==g.q_min) && continue
                width=g.q_max-g.q_min;qg=vars.qg[j];pg=vars.pg[j];v=vars.vm[bus[g.bus_id]];law=only(l for l in w.laws if l.generator_id==g.id)
                @constraint(model,qg>=g.q_min+qr*width);@constraint(model,qg<=g.q_max-qr*width)
                for direction in (-1.,1.)
                    isnothing(g.s_rated) || @NLconstraint(model,pg^2+(qg+direction*qr*width)^2<=g.s_rated^2)
                    isnothing(law.current_limit) || @NLconstraint(model,pg^2+(qg+direction*qr*width)^2<=(law.current_limit*v)^2)
                end
            end
        end
        if need_security
            all(b.thermal_limit>0 for b in c.network.branches if b.available) || throw(ArgumentError("security margin requires positive ratings"))
            for (j,b) in enumerate(c.network.buses)
                width=b.v_max-b.v_min;width>0||throw(ArgumentError("security margin requires voltage band"))
                @constraint(model,vars.vm[j]>=b.v_min+sm*width);@constraint(model,vars.vm[j]<=b.v_max-sm*width)
            end
        end
        for b in c.network.branches
            !b.available && continue
            if haskey(w.angle_limits,b.id)
                lo,hi=w.angle_limits[b.id];@constraint(model,lo<=vars.va[bus[b.from_bus]]-vars.va[bus[b.to_bus]]<=hi)
            end
        end
        if w.anchor==0
            push!(signals,0.)
        else
            delta=@variable(model,start=initial_signals[i],base_name="signal_$i");push!(signals,delta);base=variables[w.anchor]
            for (j,g) in enumerate(c.generators)
                !g.available && continue
                lo=max(g.p_min,isnothing(g.s_rated) ? -Inf : -g.s_rated);hi=min(g.p_max,isnothing(g.s_rated) ? Inf : g.s_rated)
                weight=get(w.participation,g.id,0.);pg=vars.pg[j];bp=base.pg[j]
                if weight==0 || hi==lo
                    @constraint(model,pg==bp)
                else
                    @NLconstraint(model,pg==min(hi,max(lo,bp+weight*delta)))
                end
            end
        end
    end
    loss_expr=@expression(model,sum(w.weight*w.case.base_power*(sum(variables[i].pg)-sum(l.p for l in w.case.loads)) for (i,w) in enumerate(ws)))
    vd_expr=@expression(model,sum(sum(((v-1.)/.1)^2 for v in vars.vm)/length(vars.vm) for vars in variables)/length(ws))
    cost_terms=Any[]
    # Cost metadata is also used for reporting. Unused epigraph variables have
    # no objective incentive to become tight and introduce flat directions.
    if objective == :cost || haskey(objective_limits, :cost)
        for (i,w) in enumerate(ws)
            w.weight>0 || continue
            for (j,g) in enumerate(w.case.generators)
                g.available || continue
                z=@variable(model,start=0.,base_name="cost_$(i)_$(g.id)")
                for (m,b) in generation_costs[g.id];@constraint(model,z>=(m*variables[i].pg[j]+b)/cost_scale);end
                push!(cost_terms,w.weight*z*cost_scale)
            end
        end
    end
    cost_expr=@expression(model,sum(cost_terms;init=0.))
    for (key,bound) in objective_limits
        if key==:q_reserve;qr isa Number || @constraint(model,qr>=bound)
        elseif key==:security_margin;sm isa Number || @constraint(model,sm>=bound)
        elseif key==:loss;@constraint(model,loss_expr<=bound)
        elseif key==:cost;@constraint(model,cost_expr/cost_scale<=bound/cost_scale)
        else;@constraint(model,vd_expr<=bound)
        end
    end
    if objective==:loss
        @objective(model,Min,loss_expr)
    elseif objective==:cost
        @objective(model,Min,cost_expr/cost_scale)
    elseif objective==:q_reserve
        @objective(model,Min,-qr)
    elseif objective==:security_margin
        @objective(model,Min,-sm)
    elseif objective==:voltage_deviation
        @objective(model,Min,vd_expr)
    elseif objective==:dispatch
        isnothing(dispatch_reference) && throw(ArgumentError("dispatch objective requires explicit references"))
        length(dispatch_reference)==length(ws) || throw(ArgumentError("one dispatch reference per witness"))
        all(length(dispatch_reference[i])==length(w.case.generators) && all(isfinite,dispatch_reference[i]) for (i,w) in enumerate(ws)) || throw(ArgumentError("invalid dispatch references"))
        scales=[[(max(g.p_max-g.p_min,1.)) for g in w.case.generators] for w in ws]
        @objective(model,Min,sum(w.weight*sum(((variables[i].pg[j]-dispatch_reference[i][j])/scales[i][j])^2 for j in eachindex(w.case.generators)) for (i,w) in enumerate(ws)))

    else
        @objective(model,Min,0.)
    end
    (;model,variables,signals,settings,shared_taps,shared_shunts)
end
