# Solver configuration, diagnostics, invocation and accepted-result assembly.
function solve_lane(x,controls,seed;phase="feasibility",floor=0.,seconds=300.,seed_settings=Dict(),seed_signals=Dict(),seed_avr_settings=Dict(),seed_avr_sharing=Dict(),diagnostics=false,diagnostic_sink=nothing,hessian="limited-memory",max_iterations=STUDY_ITERATION_LIMIT,objective_policy="loss",start_push=nothing,strict_numerics=false)
    prepared=_build_network_design_lane(x,controls,seed;phase,floor,seconds,seed_settings,seed_signals,seed_avr_settings,seed_avr_sharing,diagnostics,diagnostic_sink,hessian,max_iterations,objective_policy,start_push,strict_numerics)
    (;pm,data,equipment,equipment_settings,equipment_starts,avr_sharing,avr_sharing_start,probe_builders,control_coordinates,loss_scale,settings,signals,avr_settings,push_options)=prepared
    isempty(setdiff(keys(seed_avr_sharing),keys(avr_sharing)))||error("AVR-sharing seed contains unknown groups")
    set_optimizer(pm.model,Ipopt.Optimizer)
    if diagnostics
        unset_silent(pm.model)
        set_optimizer_attribute(pm.model,"print_level",5)
        set_optimizer_attribute(pm.model,"check_derivatives_for_naninf","yes")
        println("PRIVATE solver phase: ",phase,"; variables: ",num_variables(pm.model),
            "; constraints including bounds: ",num_constraints(pm.model;count_variable_in_set_constraints=true))
        flush(stdout)
    else
        set_silent(pm.model)
    end
    if phase=="design"||strict_numerics
        set_optimizer_attribute(pm.model,"hessian_approximation",hessian)
        # Do not let Ipopt's numerical bound relaxation consume the certified reserve floor.
        set_optimizer_attribute(pm.model,"bound_relax_factor",0.)
        set_optimizer_attribute(pm.model,"constr_viol_tol",1e-10)
        strict_numerics&&set_optimizer_attribute(pm.model,"acceptable_iter",0)
        if start_push!==nothing
            for option in push_options;set_optimizer_attribute(pm.model,option,Float64(start_push));end
        end
    end
    phase=="feasibility"&&set_optimizer_attribute(pm.model,"mu_strategy","adaptive")
    set_optimizer_attribute(pm.model,"tol",1e-8);set_optimizer_attribute(pm.model,"max_iter",max_iterations)
    set_optimizer_attribute(pm.model,"max_cpu_time",Float64(seconds))
    start_rows=initial_constraint_rows(pm.model)
    requested_start=[something(start_value(v),is_fixed(v) ? fix_value(v) : 0.) for v in all_variables(pm.model)]
    initial_residuals=Dict{String,Any}("requested_start"=>initial_constraint_residuals(start_rows,all_variables(pm.model),requested_start,"supplied start before Ipopt bound adjustments"),"actual_first_iterate"=>nothing)
    equation_report=nothing
    trace=Any[]
    function convergence_callback(mode,iteration,objective,inf_pr,inf_du,mu,step,regularization,alpha_du,alpha_pr,trials)
        push!(trace,safe_diagnostic(Dict("iteration"=>Int(iteration),"restoration"=>mode!=0,
            "objective"=>objective,"inf_pr"=>inf_pr,"inf_du"=>inf_du,"barrier"=>mu,
            "step_norm"=>step,"regularization"=>regularization,"alpha_pr"=>alpha_pr,
            "alpha_du"=>alpha_du,"line_search_trials"=>Int(trials))))
        if initial_residuals["actual_first_iterate"]===nothing
            initial_residuals["actual_first_iterate"]=actual_initial_constraint_residuals(pm.model,start_rows,requested_start)
            initial_residuals["actual_first_iterate"]["iteration"]=Int(iteration)
            initial_residuals["actual_first_iterate"]["restoration"]=mode!=0
            equation_report===nothing||diagnostic_sink===nothing||diagnostic_sink(equation_report)
        end
        true
    end
    JuMP.MOI.set(pm.model,Ipopt.CallbackFunction(),convergence_callback)
    equation_report=diagnostics ? install_equation_diagnostics!(pm.model;phase,sink=diagnostic_sink,probe_builders) : nothing
    if equation_report!==nothing
        equation_report["initial_constraint_residuals"]=initial_residuals
        diagnostic_sink===nothing||diagnostic_sink(equation_report)
    end
    try
        optimize!(pm.model)
    finally
        if diagnostics
            Base.Libc.flush_cstdio();flush(stdout);flush(stderr)
        end
    end
    if diagnostics
        println("Solver phase ",phase,": termination=",termination_status(pm.model),
            "; primal=",primal_status(pm.model),"; raw_status=",raw_status(pm.model))
        flush(stdout)
    end
    result=Dict{String,Any}("phase"=>phase,"accepted"=>false,"termination"=>string(termination_status(pm.model)),"primal"=>string(primal_status(pm.model)),"floor"=>floor,"raw_status"=>raw_status(pm.model),"hessian_approximation"=>(phase=="design"||strict_numerics) ? hessian : "exact",
        "initial_constraint_residuals"=>initial_residuals,"avr_sharing_start"=>avr_sharing_start,
        "unseeded_avr_sharing"=>sort!(collect(setdiff(keys(avr_sharing),keys(seed_avr_sharing)))),
        "initialization_pushes"=>Dict(option=>(start_push===nothing ? "optimizer_default" : Float64(start_push)) for option in push_options),
        "solver_numerics"=>Dict("tol"=>1e-8,"constr_viol_tol"=>(phase=="design"||strict_numerics) ? 1e-10 : "optimizer_default","bound_relax_factor"=>(phase=="design"||strict_numerics) ? 0. : "optimizer_default"),
        "barrier_strategy"=>phase=="feasibility" ? "adaptive" : "optimizer_default",
        "solver_budget"=>Dict("max_iterations"=>max_iterations,"max_cpu_seconds"=>seconds),
        "convergence_trace"=>trace,"final_iteration"=>isempty(trace) ? nothing : last(trace),
        "convergence_summary"=>convergence_summary(trace),
        "objective_policy"=>phase=="feasibility" ? "feasibility" : phase=="initialization" ? "reserve" : objective_policy,"loss_objective_scale"=>loss_scale,"control_coordinates"=>control_coordinates,
        "slope_policy"=>phase in ("feasibility","initialization","design") ? "optimized" : "fixed_initialization")
    result["strict_numerics"]=strict_numerics
    strict_numerics&&(result["solver_numerics"]["acceptable_iter"]=0)
    if equation_report!==nothing
        result["equation_diagnostics"]=equation_report
        diagnostic_sink===nothing||diagnostic_sink(equation_report)
    end
    if has_values(pm.model)
        returned=initial_constraint_residuals(start_rows,all_variables(pm.model),value.(all_variables(pm.model)),"returned model point")
        result["final_constraint_residuals"]=returned
        result["strict_model_constraints_passed"]=returned["max_violation"] isa Real&&returned["max_violation"]<=1e-10&&returned["unsupported_count"]==0&&returned["nonfinite_or_evaluation_error_count"]==0
        out=deepcopy(x.data)
        for i in P.ids(pm,:bus),field in (:vm,:va);out["bus"][string(i)][string(field)]=value(P.var(pm,field,i));end
        for i in P.ids(pm,:gen),field in (:pg,:qg);out["gen"][string(i)][string(field)]=value(P.var(pm,field,i));end
        for (id,c) in equipment["selected"]
            v=equipment_settings[id]
            out[c["table"]][c["key"]][c["field"]]=v isa Real ? v : value(v)
        end
        result["equipment_policy"]=equipment["policy"]
        result["equipment_start"]=equipment_starts
        result["equipment_settings"]=Dict(id=>out[c["table"]][c["key"]][c["field"]] for (id,c) in equipment["selected"])
        result["data"]=out
        getvalue(v)=v isa Real ? Float64(v) : value(v)
        result["settings"]=Dict(k=>Dict("slope"=>getvalue(s.slope),"vref"=>getvalue(s.vref)) for (k,s) in settings)
        result["avr_sharing"]=Dict(k=>value(v) for (k,v) in avr_sharing)
        result["avr_settings"]=Dict(k=>getvalue(v) for (k,v) in avr_settings)
        result["signals"]=Dict(k=>value(v) for (k,v) in signals)
        result["replay"]=replay(x,controls,result;phase,floor)
        for (k,flow) in result["replay"]["flows"];merge!(out["branch"][k],flow);end
        result["accepted"]=result["termination"] in ("LOCALLY_SOLVED","OPTIMAL")&&result["primal"]=="FEASIBLE_POINT"&&result["replay"]["passed"]&&(!strict_numerics||result["strict_model_constraints_passed"])
        result["loss_mw"]=data["baseMVA"]*(sum(g["pg"] for g in values(out["gen"]) if livegen(g))-sum(l["pd"] for l in values(data["load"]) if get(l,"status",1)!=0))
    end
    result
end
