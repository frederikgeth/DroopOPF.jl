# Formulations layer: static inverters.

"""Add declared inverter laws to existing AC-model voltage and injection variables.

Variables must be in case bus/generator order and on the case system base.
Rejects duplicate control ownership. `active_reference_variables` optionally maps generator IDs to model-owned, finite-bounded
active references on each inverter plant base, for explicit preventive design.
`preventive_dispatch=true` links those references to base active output at the
reference frequency, retaining priority-dependent reactive projection and both
capability circles without duplicating the base active projection equality.
This adds constraints, not a solver or an
automatic SCOPF participation policy. Voltage magnitudes must have positive bounds or fixed positive values.
`frequency_hz` may be a positive real input or a model-owned variable with finite
positive bounds; the latter requires a complete external frequency/balance contract.
"""
function add_static_inverter_constraints!(model::JuMP.Model,case::Case,variables,plants;
    frequency_hz::Union{Real,JuMP.VariableRef}=case.base_frequency,
    active_reference_variables::AbstractDict=Dict(),
    preventive_dispatch::Bool=false)
    preventive_dispatch && (!(frequency_hz isa Real) || any(p->p.f_ref_hz!=frequency_hz,plants)) &&
        throw(ArgumentError("preventive dispatch must be anchored at each plant reference frequency"))
    if frequency_hz isa JuMP.VariableRef
        owner_model(frequency_hz)===model || throw(ArgumentError("frequency belongs to another model"))
        (is_fixed(frequency_hz) ? isfinite(fix_value(frequency_hz)) && fix_value(frequency_hz)>0 :
            has_lower_bound(frequency_hz) && has_upper_bound(frequency_hz) &&
            0<lower_bound(frequency_hz)<=upper_bound(frequency_hz)<Inf) ||
            throw(ArgumentError("frequency requires finite positive bounds or a fixed positive value"))
        _check_inverter_inputs(case,plants,case.base_frequency)
    else
        _check_inverter_inputs(case,plants,frequency_hz)
    end
    length(variables.vm)==length(case.network.buses) &&
        length(variables.pg)==length(case.generators) && length(variables.qg)==length(case.generators) ||
        throw(ArgumentError("inverter model variable dimensions differ"))
    for (id,ref) in active_reference_variables
        any(p->p.generator_id==id,plants) || throw(ArgumentError("unknown active-reference generator"))
        ref isa JuMP.VariableRef && owner_model(ref)===model ||
            throw(ArgumentError("active reference must be a variable owned by this model"))
        (is_fixed(ref) ? isfinite(fix_value(ref)) :
            has_lower_bound(ref) && has_upper_bound(ref) &&
            isfinite(lower_bound(ref)) && isfinite(upper_bound(ref))) ||
            throw(ArgumentError("active reference requires finite bounds"))
    end
    get!(model.ext,:static_inverter_generator_ids,Set{Int}())
    any(p->p.generator_id in model.ext[:static_inverter_generator_ids],plants) &&
        throw(ArgumentError("inverter constraints already installed"))
    for plant in plants
        c=_inverter_context(case,plant)
        plant.generator_id in model.ext[:static_inverter_generator_ids] &&
            throw(ArgumentError("inverter constraints already installed"))
        v=variables.vm[c.terminal];vr=variables.vm[c.regulated]
        pg=variables.pg[c.gi];qg=variables.qg[c.gi];ratio=c.ratio
        all(x->x isa JuMP.VariableRef && owner_model(x)===model,(v,vr,pg,qg)) ||
            throw(ArgumentError("inverter requires explicit injection/voltage variables owned by this model"))
        all(x->is_fixed(x) ? fix_value(x)>0 : has_lower_bound(x) && lower_bound(x)>0,(v,vr)) ||
            throw(ArgumentError("positive voltage bounds or fixed positive voltages required"))
        if !c.online
            fix(pg,0.0;force=true)
            fix(qg,0.0;force=true)
        else
            s=c.s;imax=plant.i_max
            radius=@NLexpression(model,min(s,v*imax))
            if preventive_dispatch
                haskey(active_reference_variables,plant.generator_id) || throw(ArgumentError("preventive dispatch requires explicit active-reference ownership"))
                # Link the reference once, retaining capability without a duplicate projection equality.
                ref=active_reference_variables[plant.generator_id]
                @constraint(model,pg==ratio*ref)
                @constraint(model,pg>=ratio*c.pmin)
                @constraint(model,pg<=ratio*c.pmax)
                if plant.priority==:active
                    # Q projection below already enforces the remaining circle.
                    @constraint(model,(pg/(ratio*s))^2<=1)
                    @constraint(model,(pg/(ratio*imax))^2<=v^2)
                else
                    @constraint(model,(pg/(ratio*s))^2+(qg/(ratio*s))^2<=1)
                    @constraint(model,(pg/(ratio*imax))^2+(qg/(ratio*imax))^2<=v^2)
                end
            end
            pref=get(active_reference_variables,plant.generator_id,plant.p_ref);fref=plant.f_ref_hz;mp=plant.p_droop_hz
            pstar=plant.frequency_response ? @NLexpression(model,pref+(fref-frequency_hz)/mp) : pref
            qref=plant.q_ref;vref=plant.v_ref;db=plant.voltage_deadband;nq=plant.q_droop
            qstar=plant.q_control==:fixed_q ? qref :
                @NLexpression(model,qref+(max(vref-db-vr,0)-max(vr-vref-db,0))/nq)
            pmin=c.pmin;pmax=c.pmax;qmin=c.qmin;qmax=c.qmax
            if plant.priority==:active
                p=preventive_dispatch ? @NLexpression(model,pg/ratio) : @NLexpression(model,min(min(pmax,radius),max(max(pmin,-radius),pstar)))
                # The floor is solely an intermediate-iterate derivative guard.
                # Exact replay uses zero and independently checks both circles.
                h=@NLexpression(model,sqrt(max(radius^2-p^2,1e-24)))
                q=@NLexpression(model,min(min(qmax,h),max(max(qmin,-h),qstar)))
            else
                q=@NLexpression(model,min(min(qmax,radius),max(max(qmin,-radius),qstar)))
                h=@NLexpression(model,sqrt(max(radius^2-q^2,1e-24)))
                p=@NLexpression(model,min(min(pmax,h),max(max(pmin,-h),pstar)))
            end
            preventive_dispatch || @NLconstraint(model,pg==ratio*p)
            @NLconstraint(model,qg==ratio*q)
        end
        push!(model.ext[:static_inverter_generator_ids],plant.generator_id)
    end
    nothing
end
function _build_inverter_problem(case::Case,plants::AbstractVector{StaticInverter};
    frequency_hz::Real=case.base_frequency,initial_state=nothing,
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    validate_case(case)
    _check_inverter_inputs(case,plants,frequency_hz)
    model,variables=_build_acopf_model(case;voltage_epsilon=1e-4,
        reactive_relative_epsilon=1e-4,reactive_epsilon=nothing,silent,
        optimizer_factory,initial_state)
    add_static_inverter_constraints!(model,case,variables,plants;frequency_hz)
    for (key,val) in optimizer_attributes
        set_optimizer_attribute(model,key,val)
    end
    (;model,variables,plants,frequency_hz)
end
