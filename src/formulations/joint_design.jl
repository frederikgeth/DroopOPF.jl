# Formulations layer: joint design.
function _build_joint_design_problem(case::Case;tap_controls=TapControl[],shunt_controls=ShuntControl[],
    droop_controls=DroopControl[],initial_state=nothing,smooth_epsilon=1e-5,
    smooth_reactive_epsilon::Union{Nothing,Real}=nothing,control_normalization=:none,
    droop_q_bounds=:explicit,droop_q_formulation=:explicit,
    encoding=:smooth, optimizer_factory=Ipopt.Optimizer,silent=true,
    optimizer_attributes=Dict(),reactive_assignments=nothing,_measurement_hook=nothing,
    _solve_sequence=nothing)
    encoding in (:smooth, :complementarity) || throw(ArgumentError("encoding must be :smooth or :complementarity"))
    control_normalization in (:none,:bounds) || throw(ArgumentError("control_normalization must be :none or :bounds"))
    droop_q_bounds in (:explicit,:implied) || throw(ArgumentError("droop_q_bounds must be :explicit or :implied"))
    droop_q_formulation in (:explicit,:reduced) || throw(ArgumentError("droop_q_formulation must be :explicit or :reduced"))
    droop_q_formulation==:reduced && droop_q_bounds!=:explicit &&
        throw(ArgumentError("reduced droop Q has no separate Q bound; use droop_q_bounds=:explicit"))
    normalize_controls=control_normalization==:bounds
    validate_case(case);_check_tap_controls(case,tap_controls);_check_shunt_controls(case,shunt_controls)
    isnothing(reactive_assignments) || validate_reactive_assignments(case, reactive_assignments)
    _check_mixed_design(case,reactive_assignments,droop_controls)
    encoding==:complementarity && !isnothing(reactive_assignments) && !isempty(droop_controls) &&
        throw(ArgumentError("mixed free droop design currently uses smooth encoding"))
    length(unique(c.control_id for c in droop_controls))==length(droop_controls) || throw(ArgumentError("duplicate droop controls"))
    isfinite(smooth_epsilon) && smooth_epsilon>0 || throw(ArgumentError("invalid smoothing"))
    if encoding == :complementarity
        droop_q_bounds == :explicit || throw(ArgumentError(
            "droop_q_bounds is a smooth-formulation option; use :explicit with exact joint design"))
        droop_q_formulation == :explicit || throw(ArgumentError(
            "droop_q_formulation is a smooth-formulation option; use :explicit with exact joint design"))
        optimizer_factory === Ipopt.Optimizer || throw(ArgumentError(
            "encoding=:complementarity uses CCOpt; omit optimizer_factory"))
    end
    model = encoding == :complementarity ? Model(CCOpt.Optimizer) : Model(optimizer_factory)
    encoding == :complementarity && MathOptComplements.Bridges.add_all_bridges(model)
    parameters=Dict{Int,NamedTuple}()
    for c in droop_controls
        p=_joint_droop_policy(case,c); names=keys(p.ranges)
        parameters[c.control_id]=NamedTuple{names}(Tuple(_droop_design_variable(model,"design_$(c.control_id)_$k",getfield(p.ranges,k),getfield(p.initial,k);normalize=normalize_controls) for k in names))
    end
    _,v = if encoding == :smooth
        _build_acopf_model(case;voltage_epsilon=smooth_epsilon,reactive_relative_epsilon=smooth_epsilon,
            reactive_epsilon=smooth_reactive_epsilon,silent,optimizer_factory,initial_state,shared_model=model,
            tap_controls,shunt_controls,droop_parameter_variables=parameters,normalize_controls,
            droop_q_bounds,droop_q_formulation,reactive_assignments)
    else
        _build_complementarity_opf_model(case;silent,initial_state,shared_model=model,
            tap_controls,shunt_controls,normalize_controls,
            droop_parameter_variables=parameters,reactive_assignments)
    end
    for (k,x) in optimizer_attributes
        set_optimizer_attribute(model,k,x)
    end
    isnothing(_measurement_hook) || _measurement_hook(:built,model)
    (;model,variables=v,parameters)
end
