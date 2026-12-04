# Backend diagnostic evaluator and residual inspection.
# Capture actual nonfinite NLP callback evaluations, including rejected trial points.
# Detailed expressions and operating points are confidential local artifacts only.
const DiagnosticMOI=JuMP.MOI
mutable struct EquationDiagnosticEvaluator <: DiagnosticMOI.AbstractNLPEvaluator
    inner::DiagnosticMOI.AbstractNLPEvaluator
    equations::Vector{Any}
    variables::Vector{String}
    report::Dict{String,Any}
    sink::Any
    probes::Dict{String,Any}
end
DiagnosticMOI.features_available(e::EquationDiagnosticEvaluator)=DiagnosticMOI.features_available(e.inner)
DiagnosticMOI.initialize(e::EquationDiagnosticEvaluator,f)=DiagnosticMOI.initialize(e.inner,f)
DiagnosticMOI.jacobian_structure(e::EquationDiagnosticEvaluator)=DiagnosticMOI.jacobian_structure(e.inner)
DiagnosticMOI.hessian_lagrangian_structure(e::EquationDiagnosticEvaluator)=DiagnosticMOI.hessian_lagrangian_structure(e.inner)
diagnostic_number(v)=isfinite(v) ? v : string(v)
# Diagnostic arithmetic only; the optimization equations are not changed.
function avr_clip_probe(total,vs,vm,lo,hi)
    z=total+vs-vm
    function side(t)
        squared=t*t;radicand=squared+1e-16;root=sqrt(radicand)
        Dict("argument"=>t,"squared_argument"=>squared,"radicand"=>radicand,
            "sqrt"=>root,"softplus"=>(t+root)/2,
            "direct_derivative"=>(1+t/root)/2,
            "overflow_resistant_derivative"=>(1+t/hypot(t,1e-8))/2)
    end
    lower=side(z-lo);upper=side(z-hi)
    direct=lo==hi ? 0. : lower["direct_derivative"]-upper["direct_derivative"]
    stable=lo==hi ? 0. : lower["overflow_resistant_derivative"]-upper["overflow_resistant_derivative"]
    clipped=lo==hi ? lo : lo+lower["softplus"]-upper["softplus"]
    Dict("operands"=>Dict("Qtotal"=>total,"Vtarget"=>vs,"Vregulated"=>vm,"Qmin_total"=>lo,"Qmax_total"=>hi),
        "operands_finite"=>all(isfinite,(total,vs,vm,lo,hi)),"ordered_limits"=>lo<=hi,
        "clip_input"=>z,"lower_softplus"=>lower,"upper_softplus"=>upper,
        "clip_output"=>clipped,"equation_residual"=>total-clipped,
        "analytic_partials"=>Dict("Qtotal"=>1-direct,"Vtarget"=>-direct,"Vregulated"=>direct),
        "overflow_resistant_partials"=>Dict("Qtotal"=>1-stable,"Vtarget"=>-stable,"Vregulated"=>stable),
        "note"=>"Analytic partials of Qtotal-clip(Qtotal+Vtarget-Vregulated); hypot comparison is diagnostic only, not a model replacement")
end
safe_diagnostic(v::Real)=diagnostic_number(v)
safe_diagnostic(v::AbstractDict)=Dict(string(k)=>safe_diagnostic(x) for (k,x) in v)
safe_diagnostic(v::AbstractVector)=safe_diagnostic.(v)
safe_diagnostic(v)=v
function record_nonfinite!(e,kind,values,x;exception=nothing)
    bad=findall(v->!isfinite(v),values)
    isempty(bad)&&exception===nothing&&return
    e.report["failure_count"]+=1
    length(e.report["events"])>=3&&return # bound storage, retain earliest failing points
    structure=kind=="jacobian" ? DiagnosticMOI.jacobian_structure(e) : kind=="hessian" ? DiagnosticMOI.hessian_lagrangian_structure(e) : nothing
    entries=Any[]
    for i in Iterators.take(bad,100)
        row,col=structure===nothing ? (i,0) : structure[i]
        entry=Dict{String,Any}("entry_index"=>i,"value"=>diagnostic_number(values[i]))
        if kind in ("constraints","jacobian")
            entry["equation"]=e.equations[row];entry["nonlinear_row_1based"]=row
        end
        if kind=="jacobian"
            entry["variable"]=e.variables[col];entry["variable_column_1based"]=col;entry["variable_value"]=diagnostic_number(x[col])
        elseif kind=="hessian"
            entry["variables"]=[e.variables[row],e.variables[col]]
        end
        push!(entries,entry)
    end
    probes=Any[]
    if kind in ("constraints","jacobian")
        affected=unique(kind=="jacobian" ? [structure[i][1] for i in bad] : bad)
        for row in Iterators.take(affected,100)
            label=e.equations[row]["name"]
            haskey(e.probes,label)||continue
            detail=try
                e.probes[label](x)
            catch err
                Dict("probe_error"=>sprint(showerror,err))
            end
            detail["equation_name"]=label
            if kind=="jacobian"
                detail["automatic_jacobian_entries"]=[Dict("variable"=>e.variables[c],"column_1based"=>c,"derivative"=>values[i]) for (i,(r,c)) in enumerate(structure) if r==row]
            end
            push!(probes,safe_diagnostic(detail))
        end
    end
    push!(e.report["events"],Dict("avr_clip_probes"=>probes,"callback"=>kind,"exception"=>exception,"nonfinite_entry_count"=>length(bad),
        "entries"=>entries,"entries_truncated"=>length(bad)>100,
        "trial_point"=>[Dict("column_1based"=>i,"variable"=>e.variables[i],"value"=>diagnostic_number(x[i])) for i in eachindex(x)]))
    e.sink===nothing||e.sink(e.report) # write before Ipopt may discard this trial point
end
for (method,kind) in ((:eval_constraint,"constraints"),(:eval_constraint_jacobian,"jacobian"),(:eval_hessian_lagrangian,"hessian"))
    @eval function DiagnosticMOI.$method(e::EquationDiagnosticEvaluator,out,x,args...)
        try
            DiagnosticMOI.$method(e.inner,out,x,args...)
        catch err
            record_nonfinite!(e,$kind,Float64[],x;exception=sprint(showerror,err));rethrow()
        end
        record_nonfinite!(e,$kind,out,x)
        return
    end
end
DiagnosticMOI.eval_objective(e::EquationDiagnosticEvaluator,x)=DiagnosticMOI.eval_objective(e.inner,x)
DiagnosticMOI.eval_objective_gradient(e::EquationDiagnosticEvaluator,g,x)=DiagnosticMOI.eval_objective_gradient(e.inner,g,x)
function install_equation_diagnostics!(m;phase="test",sink=nothing,probe_builders=Dict())
    backend=JuMP.backend(m);nl=DiagnosticMOI.Nonlinear.Model();rows=Any[];refs=Any[]
    for (F,S) in list_of_constraint_types(m)
        F<:JuMP.GenericNonlinearExpr||continue
        for c in all_constraints(m,F,S)
            obj=constraint_object(c)
            DiagnosticMOI.Nonlinear.add_constraint(nl,JuMP.moi_function(obj.func),obj.set)
            push!(rows,Dict("name"=>isempty(name(c)) ? "nonlinear_equation_$(length(rows)+1)" : name(c),
                "expression"=>string(obj.func),"set"=>string(obj.set),"equality"=>obj.set isa DiagnosticMOI.EqualTo))
            push!(refs,c)
        end
    end
    vars=all_variables(m)
    inner=DiagnosticMOI.Nonlinear.Evaluator(nl,DiagnosticMOI.Nonlinear.SparseReverseMode(),index.(vars))
    report=Dict{String,Any}("schema"=>"DroopDesign.EquationDiagnostics.v1","phase"=>phase,
        "privacy"=>"PRIVATE: equations, identities and trial points stay on the work machine; not approved for export",
        "scope"=>"actual nonlinear constraint/Jacobian/Hessian callbacks; nonlinear row indices are local to this report, not global Ipopt rows",
        "failure_count"=>0,"events"=>Any[],"equation_count"=>length(rows),"variable_count"=>length(vars))
    columns=Dict(v=>i for (i,v) in enumerate(vars))
    probes=Dict{String,Any}(label=>builder(columns) for (label,builder) in probe_builders)
    evaluator=EquationDiagnosticEvaluator(inner,rows,string.(vars),report,sink,probes)
    block=DiagnosticMOI.NLPBlockData(inner)
    for c in refs;delete(m,c);end
    DiagnosticMOI.set(backend,DiagnosticMOI.NLPBlock(),DiagnosticMOI.NLPBlockData(block.constraint_bounds,evaluator,false))
    sink===nothing||sink(report)
    report
end

# Local sparse diagnostics only: no scaling or constraint changes.
function convergence_summary(trace)
    jumps=Any[]
    for i in 2:length(trace)
        before=trace[i-1];after=trace[i]
        a=before["inf_du"];b=after["inf_du"]
        a isa Real&&b isa Real||continue
        ratio=b/max(abs(a),1e-12)
        ratio>=100&&push!(jumps,Dict("ratio"=>ratio,"before"=>before,"after"=>after))
    end
    sort!(jumps;by=r->r["ratio"],rev=true)
    Dict("dual_jumps_100x_count"=>length(jumps),"largest_dual_jumps"=>first(jumps,min(10,length(jumps))),
        "restoration_iterations"=>count(r->r["restoration"],trace),
        "tiny_primal_steps"=>count(r->r["iteration"]>0&&r["alpha_pr"] isa Real&&r["alpha_pr"]<1e-6,trace),
        "regularized_iterations"=>count(r->r["regularization"] isa Real&&r["regularization"]>0,trace),
        "note"=>"Thresholds describe solver behavior only; they do not diagnose infeasibility or causation")
end
# Optimize directly on the saved PowerModels dictionary. Only control equations
# and design variables are added; there is no RAW/Case representation round trip.
softplus(x)=(x+sqrt(x^2+1e-16))/2
# Keep the offset square factored. An affine square otherwise becomes a quadratic
# polynomial: near saturation its O(1) terms cancel and erase the 1e-16 smoothing.
# An explicit nonlinear power node preserves the same function and its derivatives.
softplus(x::JuMP.AbstractJuMPScalar)=(x+sqrt(JuMP.GenericNonlinearExpr(:^,x,2)+1e-16))/2
clip(x,lo,hi)=lo==hi ? lo : lo+softplus(x-lo)-softplus(x-hi)
