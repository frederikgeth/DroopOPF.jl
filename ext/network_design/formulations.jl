# Prepared-network model construction; does not select an optimizer or solve.
function reserve_bounds!(model,qg,qmin,qmax,rho,phase,floor)
    phase=="initialization"||(phase=="design"&&floor>0)||return JuMP.ConstraintRef[]
    [@constraint(model,qg>=qmin+rho*(qmax-qmin)),
     @constraint(model,qg<=qmax-rho*(qmax-qmin))]
end
function design_control_variable(m,lo,hi,start,label)
    start=clamp(start,lo,hi)
    lo==hi&&return lo
    @variable(m,lower_bound=lo,upper_bound=hi,start=start,base_name=label)
end
function _build_network_design_lane(x,controls,seed;phase="feasibility",floor=0.,seconds=300.,seed_settings=Dict(),seed_signals=Dict(),seed_avr_settings=Dict(),seed_avr_sharing=Dict(),diagnostics=false,diagnostic_sink=nothing,hessian="limited-memory",max_iterations=STUDY_ITERATION_LIMIT,objective_policy="loss",start_push=nothing,strict_numerics=false)
    phase in ("feasibility","initialization","design")||error("Unknown design phase")
    objective_policy in ("loss","zero")||error("Unknown design objective")
    strict_numerics&&!(phase in ("initialization","design"))&&error("Strict transition settings require initialization or design")
    start_push===nothing||((phase=="design"||(phase=="initialization"&&strict_numerics))&&start_push isa Real&&!(start_push isa Bool)&&isfinite(start_push)&&0<start_push<=.5)||error("Invalid design initialization push")
    push_options=("bound_push","bound_frac","slack_bound_push","slack_bound_frac")
    hessian in ("exact","limited-memory")||error("Unknown Hessian mode")
    max_iterations isa Integer&&!(max_iterations isa Bool)&&max_iterations>0||error("Invalid iteration budget")
    isfinite(seconds)&&seconds>0||error("Invalid time budget")
    data=deepcopy(x.data)
    for (k,b) in data["bus"]
        b["vm_start"]=seed["bus"][k]["vm"];b["va_start"]=seed["bus"][k]["va"]
    end
    for (k,g) in data["gen"]
        g["pg_start"]=seed["gen"][k]["pg"];g["qg_start"]=seed["gen"][k]["qg"]
    end
    equipment=equipment_plan(x);equipment_settings=Dict{String,Any}();equipment_starts=Dict{String,Any}()
    avr_sharing=Dict{String,Any}();avr_sharing_start=Dict{String,Any}()
    function sharing_variable(m,label)
        start=get(seed_avr_sharing,label,0.)
        start isa Real&&!(start isa Bool)&&isfinite(start)||error("Invalid AVR-sharing start")
        avr_sharing_start[label]=start
        avr_sharing[label]=@variable(m,base_name=label,start=start)
    end
    probe_builders=Dict{String,Any}()
    control_coordinates=Any[]
    loss_scale=1.
    settings=Dict{String,Any}();signals=Dict{String,Any}();avr_settings=Dict{String,Any}()
    build=function(pm)
        m=pm.model
        P.variable_bus_voltage(pm);P.variable_gen_power(pm)
        for (id,c) in equipment["selected"]
            start=seed[c["table"]][c["key"]][c["field"]]
            equipment_starts[id]=start
            equipment_settings[id]=phase in ("feasibility","initialization","design") ?
                @variable(m,lower_bound=c["lower"],upper_bound=c["upper"],start=clamp(start,c["lower"],c["upper"]),base_name="equipment_"*replace(id,":"=>"_")) : c["initial"]
        end
        for i in P.ids(pm,:branch)
            if haskey(equipment_settings,"branch:"*string(i))
                equipment_branch!(pm,i,equipment_settings["branch:"*string(i)])
            else
                P.expression_branch_power_ohms_yt_from(pm,i);P.expression_branch_power_ohms_yt_to(pm,i)
            end
            P.constraint_thermal_limit_from(pm,i);P.constraint_thermal_limit_to(pm,i)
            P.constraint_voltage_angle_difference(pm,i)
        end
        P.constraint_model_voltage(pm)
        for i in P.ids(pm,:bus)
            if any(s->haskey(equipment_settings,"shunt:"*string(s)),P.ref(pm,:bus_shunts,i))
                equipment_balance!(pm,i,equipment_settings)
            else
                P.constraint_power_balance(pm,i)
            end
        end
        plan=regulation_plan(x,controls)
        for (j,group) in enumerate(groups(x.data))
            ref=only(i for i in group if x.source["bus"][string(i)]["bus_type"]==3)
            fix(P.var(pm,:va,ref),x.data["bus"][string(ref)]["va"];force=true)
            signal=@variable(m,base_name="island_response_$j",start=get(seed_signals,string(j),0.));signals[string(j)]=signal
            w=response_weights(x.data,group;free_ids=plan["free_dispatch"]);sum(values(w))==0&&fix(signal,0.;force=true)
            for (k,weight) in w
                g=x.data["gen"][k];pg=P.var(pm,:pg,parse(Int,k))
                if weight==0
                    g["pmin"]-1e-8<=g["pg"]<=g["pmax"]+1e-8||error("Fixed source PG is outside its selected-model capability")
                    fix(pg,g["pg"];force=true)
                else
                    set_name(@constraint(m,pg==clip(g["pg"]+weight*signal,g["pmin"],g["pmax"])),"active_response_island_$(j)_gen_$(k)")
                end
            end
        end
        plan=regulation_plan(x,controls)
        for (target,t) in plan["avr_targets"]
            lo,hi=t["vref_bounds"]
            avr_settings[target]=t["optimizable"]&&phase in ("feasibility","initialization","design")&&lo<hi ?
                design_control_variable(m,lo,hi,get(seed_avr_settings,target,t["vs"]),"avr_vref_$target") : t["vs"]
        end
        for (target,group) in plan["shared_droop_groups"]
            k=first(group["ids"]);c=group
            s=design_control_variable(m,c["slope_bounds"]...,get(get(seed_settings,k,Dict()),"slope",c["slope_initial"]),"shared_slope_$target")
            vr=haskey(avr_settings,target) ? avr_settings[target] : c["fixed_vref"]!==nothing ? c["fixed_vref"] : design_control_variable(m,c["vref_bounds"]...,get(get(seed_settings,k,Dict()),"vref",c["vref_initial"]),"shared_vref_$target")
            for id in group["ids"]
                g=data["gen"][id];control=controls[id]
                settings[id]=(;slope=s,vref=vr)
                vm=P.var(pm,:vm,parse(Int,target));qg=P.var(pm,:qg,parse(Int,id))
                set_name(@constraint(m,qg==clip(control["qref"]+(vr-vm)/s,g["qmin"],g["qmax"])),"ibr_droop_gen_$(id)_regulated_bus_$(target)")
            end
        end
        for (bus,plant) in plan["avr_plants"]
            ids=plant["ids"]
            isempty(ids)&&continue
            lo=[data["gen"][k]["qmin"] for k in ids];hi=[data["gen"][k]["qmax"] for k in ids]
            q=[P.var(pm,:qg,parse(Int,k)) for k in ids];p=[P.var(pm,:pg,parse(Int,k)) for k in ids]
            sum(lo)==sum(hi)&&continue # fixed-Q equipment does not impose voltage regulation
            if length(ids)>1
                lambda=sharing_variable(m,"avr_share_$bus")
                ptotal=@expression(m,sum(abs(pi) for pi in p))
                mbases=[get(data["gen"][k],"mbase",0.) for k in ids]
                weights=[@expression(m,ifelse(ptotal>1e-12,abs(p[n]),sum(mbases)>0 ? mbases[n] : 1.)) for n in eachindex(ids)]
                # Zero-weight machines join only after positive-weight capability
                # is exhausted, exactly as Stage 1 bounded_share specifies.
                upper_breaks=[@expression(m,ifelse(weights[n]>0,hi[n]/ifelse(weights[n]>0,weights[n],1.),-1e20)) for n in eachindex(ids)]
                lower_breaks=[@expression(m,ifelse(weights[n]>0,lo[n]/ifelse(weights[n]>0,weights[n],1.),1e20)) for n in eachindex(ids)]
                upper_break=reduce((a,b)->@expression(m,max(a,b)),upper_breaks)
                lower_break=reduce((a,b)->@expression(m,min(a,b)),lower_breaks)
                fallback=@expression(m,max(lambda-upper_break,0.)+min(lambda-lower_break,0.))
                for n in eachindex(ids)
                    lo[n]==hi[n]&&continue
                    target=@expression(m,ifelse(weights[n]>0,weights[n]*lambda,fallback))
                    set_name(@constraint(m,q[n]==clip(target,lo[n],hi[n])),"avr_machine_share_bus_$(bus)_gen_$(ids[n])")
                end
            end
        end
        for (target,t) in plan["avr_targets"]
            plants=[plan["avr_plants"][key] for key in t["plants"]]
            q=[sum(P.var(pm,:qg,parse(Int,k)) for k in plant["ids"]) for plant in plants]
            lo=[sum(data["gen"][k]["qmin"] for k in plant["ids"]) for plant in plants]
            hi=[sum(data["gen"][k]["qmax"] for k in plant["ids"]) for plant in plants]
            sum(lo)==sum(hi)&&continue
            # Plant totals may mix VariableRef and AffExpr; avoid summing an abstract scalar vector.
            total=foldl(+,q;init=0.);vm=P.var(pm,:vm,parse(Int,target));vs=avr_settings[target]
            set_name(@constraint(m,total==clip(total+vs-vm,sum(lo),sum(hi))),"avr_voltage_regulated_bus_$(target)")
            if diagnostics
                # Bind each target's expressions/constants separately for later trial evaluation.
                let total=total,vs=vs,vm=vm,lower=sum(lo),upper=sum(hi)
                    probe_builders["avr_voltage_regulated_bus_$(target)"]=columns->trial->begin
                        at(v)=v isa Real ? v : value(w->trial[columns[w]],v)
                        avr_clip_probe(at(total),at(vs),at(vm),lower,upper)
                    end
                end
            end
            if length(plants)>1
                lambda=sharing_variable(m,"remote_avr_share_$target")
                for n in eachindex(plants)
                    lo[n]==hi[n]&&continue
                    set_name(@constraint(m,q[n]==clip(plants[n]["weight"]*lambda,lo[n],hi[n])),"avr_remote_share_target_$(target)_plant_$(n)")
                end
            end
        end
        for k in plan["fixed_q"]
            fix(P.var(pm,:qg,parse(Int,k)),data["gen"][k]["qg"];force=true)
        end
        linked=Set{Tuple{Any,Any}}()
        for ids in get(plan,"cross_snapshot_droop",Any[])
            leader=settings[first(ids)]
            for k in ids[2:end]
                for field in (:slope,:vref)
                    a=getproperty(settings[k],field);b=getproperty(leader,field)
                    if a isa Real && b isa Real
                        abs(a-b)<=1e-10||error("Conflicting shared snapshot settings")
                    elseif a!=b && !((a,b) in linked || (b,a) in linked)
                        @constraint(m,a==b);push!(linked,(a,b))
                    end
                end
            end
        end
        rho=phase=="initialization" ? @variable(m,lower_bound=0.,upper_bound=.5,start=0.,base_name="reactive_reserve") : floor
        isempty(plan["reserve_participants"])&&phase=="initialization"&&fix(rho,0.;force=true)
        if phase in ("initialization","design")
            for (i,g) in P.ref(pm,:gen)
                string(i) in plan["reserve_participants"]||continue
                width=g["qmax"]-g["qmin"];width>0||continue;qg=P.var(pm,:qg,i)
                reserve_bounds!(m,qg,g["qmin"],g["qmax"],rho,phase,floor)
            end
        end
        if phase=="feasibility";@objective(m,Min,0.)
        elseif phase=="initialization";@objective(m,Max,rho)
        elseif objective_policy=="zero";@objective(m,Min,0.)
        else;@objective(m,Min,loss_scale*data["baseMVA"]*(sum(get(data["gen"][string(i)],"snapshot_weight",1.)*P.var(pm,:pg,i) for i in P.ids(pm,:gen))-sum(get(l,"snapshot_weight",1.)*l["pd"] for l in values(data["load"]) if get(l,"status",1)!=0)));end
    end
    pm=P.instantiate_model(data,P.ACPPowerModel,build)
    (;pm,data,equipment,equipment_settings,equipment_starts,avr_sharing,avr_sharing_start,probe_builders,control_coordinates,loss_scale,settings,signals,avr_settings,push_options)
end
