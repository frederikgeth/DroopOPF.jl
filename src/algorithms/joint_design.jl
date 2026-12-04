# Algorithms layer: joint design.

"""Optimize joint base-case controls; `control_normalization=:bounds` optionally uses
unit-interval affine coordinates for free settings. `droop_q_bounds=:implied`
omits generator-Q bounds already implied in exact arithmetic by the smoothed
droop saturation and nested control capability. `droop_q_formulation=:reduced`
substitutes that response into balance and objective expressions, eliminating
the controlled-generator Q variable and droop equality. These options preserve
the physical equations, objective and returned settings; their defaults preserve
the original formulation. `smooth_reactive_epsilon` optionally fixes the absolute
reactive smoothing width across controllers; `nothing` retains capability-scaled
relative smoothing. It has no effect on the exact complementarity encoding.
"""
function optimize_joint_design(case::Case;tap_controls=TapControl[],shunt_controls=ShuntControl[],
    droop_controls=DroopControl[],initial_state=nothing,smooth_epsilon=1e-5,
    smooth_reactive_epsilon::Union{Nothing,Real}=nothing,control_normalization=:none,
    droop_q_bounds=:explicit,droop_q_formulation=:explicit,
    encoding=:smooth, optimizer_factory=Ipopt.Optimizer,silent=true,
    optimizer_attributes=Dict(),reactive_assignments=nothing,_measurement_hook=nothing,
    _solve_sequence=nothing)
    prepared=_build_joint_design_problem(case;tap_controls,shunt_controls,droop_controls,initial_state,smooth_epsilon,smooth_reactive_epsilon,control_normalization,droop_q_bounds,droop_q_formulation,encoding,optimizer_factory,silent,optimizer_attributes,reactive_assignments,_measurement_hook,_solve_sequence)
    model=prepared.model;v=prepared.variables;parameters=prepared.parameters
    function extract_result()
        present=has_values(model)
        state=present ? ACState(value.(v.vm),value.(v.va),value.(v.pg),value.(v.qg)) : nothing
        epsilon = encoding == :smooth ? Float64(smooth_epsilon) : nothing
        opf=ACOPFResult{Float64}(state,present ? objective_value(model) : NaN,Symbol(string(termination_status(model))),Symbol(string(primal_status(model))),epsilon,epsilon,encoding == :smooth && !isnothing(smooth_reactive_epsilon) ? Float64(smooth_reactive_epsilon) : nothing)
        taps=present ? Dict(b.id=>Float64(haskey(v.taps,b.id) ? value(v.taps[b.id]) : b.tap_ratio) for b in case.network.branches) : Dict{Int,Float64}()
        shunts=present ? Dict{Int,Float64}(id=>value(x) for (id,x) in v.shunts) : Dict{Int,Float64}()
        droops=Dict{Int,DroopSettings{Float64}}()
        if present
            for (id,p) in parameters
                droops[id]=DroopSettings((_droop_design_value(getfield(p,k)) for k in keys(p))...)
            end
        end
        residual = present && encoding == :complementarity ? _complementarity_residual(v) : nothing
        assignments=_settings_assignments(case,reactive_assignments,droops)
        result=JointDesignResult(opf,taps,shunts,droops,collect(tap_controls),collect(shunt_controls),collect(droop_controls),encoding,residual,assignments)
        result
    end
    if isnothing(_solve_sequence)
        optimize!(model)
    else
        _solve_sequence(model,v,extract_result)
    end
    isnothing(_measurement_hook) || _measurement_hook(:solved,model)
    result=extract_result()
    isnothing(_measurement_hook) || _measurement_hook(:extracted,model)
    result
end
optimize_joint_design(::Study;kwargs...)=throw(ArgumentError("joint equipment SCOPF belongs to M9; supply a base Case"))
