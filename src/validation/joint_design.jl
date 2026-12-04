# Validation layer: joint design.

function _joint_droop_policy(case,c)
    1<=c.control_id<=length(case.controls) || throw(ArgumentError("unknown droop control"))
    any(a->a.control_id==c.control_id && any(g->g.id==a.generator_id && g.available,case.generators),case.attachments) || throw(ArgumentError("selected droop must have an available attached generator"))
    reference=DroopSettings(case.controls[c.control_id])
    names=keys(c.bounds)
    ranges=NamedTuple{names}(Tuple(_droop_parameter_bounds(getfield(c.bounds,k),getfield(reference,k),string(k);positive=k in (:slope,:v_ref)) for k in names))
    ranges.v_ref[1]-ranges.deadband_low[2]>0 || throw(ArgumentError("bounds permit a nonpositive lower deadband edge"))
    # A fixed zero-width deadband is a supported physical curve. Keep rejecting
    # variable widths that can collapse to zero during design optimization.
    fixed_zero = ranges.deadband_low==(0.,0.) && ranges.deadband_high==(0.,0.)
    fixed_zero || ranges.deadband_low[1]+ranges.deadband_high[1]>0 ||
        throw(ArgumentError("variable bounds permit zero total deadband"))
    initial=isnothing(c.initial) ? reference : c.initial
    all(getfield(ranges,k)[1]<=getfield(initial,k)<=getfield(ranges,k)[2] for k in names) || throw(ArgumentError("droop initial settings must lie in bounds"))
    (ranges=ranges,initial=initial)
end

function validate_joint_design(case::Case,result::JointDesignResult;setting_tolerance=1e-6,kwargs...)
    isfinite(setting_tolerance) && setting_tolerance>=0 || throw(ArgumentError("invalid setting tolerance"))
    length(unique(c.control_id for c in result.droop_controls))==length(result.droop_controls) || throw(ArgumentError("duplicate droop controls"))
    droop_policy=Set(keys(result.droops))==Set(c.control_id for c in result.droop_controls)
    for c in result.droop_controls
        p=_joint_droop_policy(case,c);s=get(result.droops,c.control_id,nothing)
        droop_policy &= !isnothing(s) && all(getfield(p.ranges,k)[1]-setting_tolerance<=getfield(s,k)<=getfield(p.ranges,k)[2]+setting_tolerance for k in keys(p.ranges))
    end
    # Reuse independent equipment policy checks; evaluate physics only after all families are reconstructed.
    empty_opf=ACOPFResult{Float64}(nothing,result.opf.objective,result.opf.termination_status,result.opf.primal_status,result.opf.smooth_epsilon,result.opf.smooth_reactive_relative_epsilon,result.opf.smooth_reactive_epsilon)
    tap=validate_tap_design(case,TapOPFResult(empty_opf,result.taps,result.tap_controls);tap_tolerance=setting_tolerance)
    shunt=validate_shunt_design(case,ShuntOPFResult(empty_opf,result.susceptances,result.shunt_controls);setting_tolerance)
    policy=droop_policy && tap.policy_valid && shunt.policy_valid
    physical=nothing
    reconstructable=all(isfinite(x) && x>0 for x in values(result.taps)) && all(isfinite(x) && x/only(_simple_bank(case,id).step_susceptances)>=0 for (id,x) in result.susceptances)
    if policy && reconstructable && !isnothing(result.opf.state)
        physical=validate_equilibrium(with_joint_settings(case,result),result.opf;
            reactive_assignments=result.reactive_assignments,kwargs...)
    end
    solver=result.opf.termination_status in (:LOCALLY_SOLVED,:ALMOST_LOCALLY_SOLVED,:OPTIMAL)
    (valid=solver && policy && !isnothing(physical) && physical.valid,solver_valid=solver,
        policy_valid=policy,droop_policy_valid=droop_policy,tap_policy_valid=tap.policy_valid,
        shunt_policy_valid=shunt.policy_valid,physical=physical,continuous_relaxation=true)
end

"""Independently audit each controlled generator against its exact physical droop curve.

For a complementarity result this is an extraction check, not a second solve:
it compares returned ``qg`` values with direct evaluation of the exact PWL curve
after applying any optimized tap, shunt, and droop settings.
"""
function exact_droop_audit(case::Case,result::JointDesignResult;droop_tolerance=1e-5)
    isfinite(droop_tolerance) && droop_tolerance>=0 || throw(ArgumentError("invalid droop tolerance"))
    state=result.opf.state
    isnothing(state) && return Dict{String,Any}(
        "tolerance_pu"=>Float64(droop_tolerance),"max_residual_pu"=>nothing,
        "max_ratio_to_tolerance"=>nothing,"worst"=>nothing,"controllers"=>Any[])
    physical=with_joint_settings(case,result)
    bus_indices=_bus_indices(physical.network)
    generator_indices=Dict(g.id=>i for (i,g) in enumerate(physical.generators))
    rows=Dict{String,Any}[]
    for attachment in _reactive_droop_entries(physical,result.reactive_assignments)
        generator_index=generator_indices[attachment.generator_id]
        physical.generators[generator_index].available || continue
        bus_index=bus_indices[attachment.location.bus_id]
        control=attachment.control
        lo,hi=reactive_limits(physical.generators[generator_index],state.pg[generator_index])
        expected=clamp(evaluate(droop_curve(control),state.vm[bus_index]),
            max(lo,control.capability.q_min),min(hi,control.capability.q_max))
        signed=state.qg[generator_index]-expected
        residual=abs(signed)
        ratio=droop_tolerance==0 ? (residual==0 ? 0.0 : Inf) : residual/droop_tolerance
        push!(rows,Dict{String,Any}(
            "generator_id"=>attachment.generator_id,"control_id"=>attachment.control_id,
            "regulated_bus_id"=>attachment.location.bus_id,"voltage_pu"=>state.vm[bus_index],
            "reactive_power_pu"=>state.qg[generator_index],"exact_reactive_power_pu"=>expected,
            "signed_residual_pu"=>signed,"residual_pu"=>residual,
            "ratio_to_tolerance"=>ratio,"within_tolerance"=>residual<=droop_tolerance))
    end
    sort!(rows;by=row->-row["residual_pu"])
    worst=isempty(rows) ? nothing : first(rows)
    Dict{String,Any}(
        "tolerance_pu"=>Float64(droop_tolerance),
        "max_residual_pu"=>isnothing(worst) ? 0.0 : worst["residual_pu"],
        "max_ratio_to_tolerance"=>isnothing(worst) ? 0.0 : worst["ratio_to_tolerance"],
        "worst"=>worst,"controllers"=>rows)
end
