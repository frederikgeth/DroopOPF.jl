# Algorithms layer: multi period security.

"""Optimize shared droop across ordered periods and listed contingencies.

`response=:s2_proportional` preserves supplied weights without saturation;
`:limit_aware` uses the production response model. `s2_emergency=true` explicitly
selects legacy comparison's ±0.05 pu voltage extension, 1.1 thermal ratings, 1% per-load DR,
10 MW shedding per outage, 10% combined relief, proportional reactive relief.
Base cases always use original bounds/full load. Objectives are sequential:
minimum total shedding, minimum total DR, then duration-weighted base loss. `objective_policy=:reserve_loss` inserts
maximization of the minimum participating-generator upward-headroom fraction
before loss; `:reserve` stops after the reserve stage. This is a dispatch preference, not an outage-security certificate.
Equipment follows each Study policy; ramps link preventive dispatch only.
Optional `avr_bounds` schedules preventive targets with movement in pu/hour;
otherwise all supplied targets remain fixed. Optional `reserve_generator_outages`
requires surviving participation to have upward room for each named generator's
entire base output plus `reserve_margin_pu`, before any load relief. This explicit
reserve target does not account for changed losses or replace exact outage AC.
Retain this extra policy externally with the input studies for independent audit.
`objective_policy=:feasibility` seeks a constrained witness without resource or
loss optimization. Each initial-equipment entry may carry a `scenarios` dictionary of per-scenario
`taps`/`shunts` starting values, falling back to its period entry. These starts
do not change equipment bounds, timing, movement budgets or shared constraints.
`initial_avr_targets`, `initial_relief` and `initial_balancing_power` retain the
remaining primal variables across retries; each supplies one dictionary per period.
Unknown scenario/target IDs, nonfinite values and inconsistent shared targets are
rejected. AVR and individual relief starts are clipped to variable bounds.
`supplied_avr_schedule=true` permits period-specific supplied AVR setpoints with
common mode/location assignments. These are fixed input targets across outages,
not optimized scheduling; no movement budget is inferred. Default false preserves
the original common-target contract. No manufacturer timing is inferred.
"""
function optimize_multi_period_security(studies;duration_hours=ones(length(studies)),
    ramp_limits=Dict(),angle_limits=Dict(),droop_controls=DroopControl[],
    initial_states=fill(Dict(),length(studies)),response=:limit_aware,
    initial_avr_targets=fill(Dict(),length(studies)),initial_relief=fill(Dict(),length(studies)),
    initial_balancing_power=fill(Dict(),length(studies)),
    s2_emergency=false,supplied_avr_schedule=false,smooth_epsilon=1e-6,optimizer_factory=Ipopt.Optimizer,
    optimizer_attributes=Dict(),silent=true,avr_bounds=Dict(),avr_movement_per_hour=.01,
    fixed_base_states=nothing,fixed_base_taps=nothing,fixed_base_shunts=nothing,
    initial_equipment=fill((;taps=Dict(),shunts=Dict()),length(studies)),objective_upper_bound=nothing,objective_policy=:loss,reserve_generator_outages=Int[],reserve_margin_pu=0.)
    prepared=_build_multi_period_security_problem(studies;duration_hours,ramp_limits,angle_limits,droop_controls,initial_states,response,initial_avr_targets,initial_relief,initial_balancing_power,s2_emergency,supplied_avr_schedule,smooth_epsilon,optimizer_factory,optimizer_attributes,silent,avr_bounds,avr_movement_per_hour,fixed_base_states,fixed_base_taps,fixed_base_shunts,initial_equipment,objective_upper_bound,objective_policy,reserve_generator_outages,reserve_margin_pu)
    (;model,ss,pars,targets,blocks,deltas,loss,rels,fixed,fixed_base_taps,fixed_base_shunts,temporal,response,s2_emergency,bounds,avr_movement_per_hour,stages,objectives,all_shed,all_dr)=prepared
    for (stage_index,(name,obj)) in enumerate(objectives)
        _set_security_objective!(model,obj);optimize!(model)
        status=Symbol(string(termination_status(model)))
        push!(stages,(;name,status,objective=has_values(model) ? value(obj) : NaN))
        status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL) || break
        stage_index==length(objectives) && break
        optimum=value(obj);variables=all_variables(model);values=value.(variables)
        # A zero nonnegative relief optimum is globally bounded below by zero.
        # Fix that face explicitly instead of a near-zero sum inequality, which
        # otherwise gives nearly dependent active rows during subsequent stages.
        zero_resources=name==:shedding ? all_shed : name==:dr ? all_dr : Any[]
        if !isempty(zero_resources) && optimum<=1e-8
            for v in zero_resources;fix(v,0.;force=true);end
        else
            _security_levelset!(model,obj,optimum)
        end
        for (v,x) in zip(variables,values)
            isfinite(x) && set_start_value(v,x)
        end
    end
    present=has_values(model);status=Symbol(string(termination_status(model)));primal=Symbol(string(primal_status(model)))
    settings=Dict{Int,DroopSettings{Float64}}()
    present && foreach(p->(settings[p.first]=DroopSettings((_droop_design_value(getfield(p.second,k)) for k in keys(p.second))...)),pars)
    targets_out=[present ? Dict{Int,Float64}(id=>value(v) for (id,v) in d) : Dict{Int,Float64}() for d in targets]
    results=SCOPFResult[];reliefout=Vector{Dict{Symbol,NamedTuple}}()
    for (t,s) in enumerate(ss)
        states=Dict{Symbol,Union{Nothing,ACState{Float64}}}();taps=Dict{Symbol,Dict{Int,Float64}}();shunts=Dict{Symbol,Dict{Int,Float64}}()
        for (id,v) in blocks[t]
            states[id]=present ? ACState(Float64.(value.(v.vm)),Float64.(value.(v.va)),Float64.(value.(v.pg)),Float64.(value.(v.qg))) : nothing
            taps[id]=!present ? Dict() : fixed && id==:base ? fixed_base_taps[t] : Dict(k=>Float64(value(x)) for (k,x) in v.taps)
            shunts[id]=!present ? Dict() : fixed && id==:base ? fixed_base_shunts[t] : Dict(k=>Float64(value(x)) for (k,x) in v.shunts)
        end
        a=_security_assignments(s.case,s.reactive_assignments,settings,targets_out[t])
        push!(results,SCOPFResult(states,Dict{Symbol,Float64}(id=>Float64(value(v)) for (id,v) in deltas[t] if present),
            present ? value(loss) : NaN,status,primal,:preventive,:smooth,Float64(smooth_epsilon),Float64(smooth_epsilon),nothing,
            solver_name(model),a,taps,shunts,s.tap_controls,s.shunt_controls,s.control_policy))
        push!(reliefout,Dict{Symbol,NamedTuple}(id=>(;dr=present ? Float64.(value.(r.dr)) : fill(NaN,length(r.dr)),
            shed=present ? Float64.(value.(r.shed)) : fill(NaN,length(r.shed))) for (id,r) in rels[t]))
    end
    MultiPeriodSecurityResult(results,settings,collect(droop_controls),reliefout,present ? value(loss) : NaN,
        status,primal,temporal.duration_hours,temporal.ramp_limits,temporal.angle_limits,response,s2_emergency,
        targets_out,bounds,Float64(avr_movement_per_hour),stages)
end
