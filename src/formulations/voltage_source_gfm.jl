# Formulations layer: voltage source gfm.
function _build_voltage_source_problem(case::Case,plants::AbstractVector{VoltageSourceGFM};
    inverters=StaticInverter[],responses=GeneratorFrequencyResponse[],
    limiters=Dict{Int,ThresholdVirtualImpedance}(),
    branch_angle_bounds=Dict{Int,Tuple{Float64,Float64}}(),
    frequency_hz::Real=case.base_frequency,frequency_bounds=nothing,initial_state=nothing,
    optimizer_factory=Ipopt.Optimizer,optimizer_attributes=Dict{String,Any}(),silent::Bool=true)
    solved=!isnothing(frequency_bounds)
    isfinite(frequency_hz) && frequency_hz>0 || throw(ArgumentError("invalid frequency"))
    bounds=solved ? frequency_bounds : (frequency_hz,frequency_hz)
    length(bounds)==2 && all(isfinite,bounds) && 0<bounds[1]<=bounds[2] &&
        (!solved || bounds[1]<bounds[2]) || throw(ArgumentError("invalid frequency bounds"))
    _voltage_source_contract(case,plants,inverters,responses,solved)
    _check_voltage_source_limiters(plants,limiters)
    angles=_voltage_source_angles(case,branch_angle_bounds)
    model,v=_build_acopf_model(case;voltage_epsilon=1e-4,reactive_relative_epsilon=1e-4,
        reactive_epsilon=nothing,silent,optimizer_factory,initial_state)
    f=solved ? @variable(model,lower_bound=bounds[1],upper_bound=bounds[2],start=clamp(frequency_hz,bounds...),base_name="source_frequency") : Float64(frequency_hz)
    add_static_inverter_constraints!(model,case,v,inverters;frequency_hz=f)
    internal=Tuple{VariableRef,VariableRef}[]
    multipliers=Union{Float64,VariableRef}[]
    for p in plants
        c=_voltage_source_context(case,p);g=c.g;ratio=c.ratio
        vm=v.vm[c.bi];va=v.va[c.bi];pg=v.pg[c.gi];qg=v.qg[c.gi]
        # Cartesian internal voltage avoids an additional angular gauge.
        vv=complex(start_value(vm)*cos(start_value(va)),start_value(vm)*sin(start_value(va)))
        ss=complex(start_value(pg),start_value(qg))/ratio
        limiter=get(limiters,p.generator_id,nothing)
        current_seed=conj(ss/vv)
        multiplier_seed=isnothing(limiter) ? 0. : _limiter_law(p,limiter,abs2(current_seed))
        extra_seed=isnothing(limiter) ? 0im : multiplier_seed*limiter.impedance_gain
        seed=vv+(p.z_physical+p.z_virtual+extra_seed)*current_seed
        er=@variable(model,start=real(seed));ei=@variable(model,start=imag(seed))
        push!(internal,(er,ei))
        if !g.available
            fix(er,0.;force=true);fix(ei,0.;force=true);push!(multipliers,0.);continue
        end
        rr=real(p.z_physical+p.z_virtual);xx=imag(p.z_physical+p.z_virtual)
        rv=real(p.z_virtual);xv=imag(p.z_virtual)
        if isnothing(limiter)
            den=rr^2+xx^2
            ir=@NLexpression(model,(rr*(er-vm*cos(va))+xx*(ei-vm*sin(va)))/den)
            ii=@NLexpression(model,(rr*(ei-vm*sin(va))-xx*(er-vm*cos(va)))/den)
            push!(multipliers,0.)
        else
            lam=@variable(model,lower_bound=0.,upper_bound=limiter.max_multiplier,start=multiplier_seed)
            push!(multipliers,lam)
            ir=@variable(model,start=real(current_seed))
            ii=@variable(model,start=imag(current_seed))
            rg=real(limiter.impedance_gain);xg=imag(limiter.impedance_gain)
            onset2=(limiter.onset_fraction*p.i_max)^2;cap=limiter.max_multiplier
            @NLconstraint(model,er-vm*cos(va)==(rr+rg*lam)*ir-(xx+xg*lam)*ii)
            @NLconstraint(model,ei-vm*sin(va)==(rr+rg*lam)*ii+(xx+xg*lam)*ir)
            @NLconstraint(model,lam==min(cap,max(0.,(ir^2+ii^2)/onset2-1)))
            rv=@expression(model,rv+rg*lam)
            xv=@expression(model,xv+xg*lam)
        end
        @NLconstraint(model,pg==ratio*vm*(cos(va)*ir+sin(va)*ii))
        @NLconstraint(model,qg==ratio*vm*(sin(va)*ir-cos(va)*ii))
        @constraint(model,f==p.f_ref_hz-p.p_droop_hz*(pg/ratio-p.p_ref))
        ec=@expression(model,p.e_ref-p.q_droop*(qg/ratio-p.q_ref))
        @constraint(model,p.e_bounds[1]<=ec<=p.e_bounds[2])
        @constraint(model,er^2+ei^2==ec^2)
        @NLconstraint(model,ir^2+ii^2<=p.i_max^2)
        @constraint(model,pg^2+qg^2<=(ratio*p.s_max)^2)
        @constraint(model,pg<=ratio*p.p_available)
        ur=@NLexpression(model,er-rv*ir+xv*ii)
        ui=@NLexpression(model,ei-rv*ii-xv*ir)
        @NLconstraint(model,p.u_bounds[1]^2<=ur^2+ui^2<=p.u_bounds[2]^2)
    end
    for r in responses
        gi=findfirst(g->g.id==r.generator_id,case.generators)
        case.generators[gi].available || continue
        lo,hi=_active_response_bounds(case,gi)
        lo<=hi || throw(ArgumentError("empty response bounds"))
        pg=v.pg[gi];pr=r.p_ref;k=r.gain_pu_per_hz;fr=r.f_ref_hz
        @NLconstraint(model,pg==min(hi,max(lo,pr+k*(fr-f))))
    end
    _initialization_angles!(model,case,v,angles)
    @objective(model,Min,0.)
    for (k,val) in optimizer_attributes;set_optimizer_attribute(model,k,val);end
    (;model,v,plants,inverters,responses,internal,f,bounds,solved,limiters,multipliers,angles)
end
