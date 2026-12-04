# Data layer: static witnesses.

"""Explicit system-base static reactive law with optional terminal current limit.

Current limits restrict the feasible P/Q state; they never change active response.
Supported modes: droop, AVR with Q-limit release, fixed Q/PF, piecewise Q(V),
SVC (bounded B(V) times terminal V²), and STATCOM (Q(V) with current capability).
This is not a technology classifier, current-priority projection or dynamic model.
"""
struct StaticReactiveLaw
    generator_id::Int
    mode::Symbol
    measured_bus::Int
    parameters::NamedTuple
    current_limit::Union{Nothing,Float64}
    function StaticReactiveLaw(id::Integer,mode::Symbol,bus::Integer;
        current_limit=nothing,kwargs...)
        id>0 && bus>0 || throw(ArgumentError("positive identities required"))
        mode in (:droop,:avr,:fixed_q,:fixed_pf,:piecewise,:svc,:statcom,:smooth_droop,:smooth_avr) || throw(ArgumentError("unsupported reactive law"))
        required= mode==:smooth_droop ? (:q_ref,:gain,:v_ref,:deadband,:voltage_epsilon,:reactive_epsilon) :
            mode==:smooth_avr ? (:v_ref,:projection_gain,:reactive_epsilon) : mode in (:droop,:statcom) ? (:q_ref,:gain,:v_ref,:deadband) :
            mode==:avr ? (:v_ref,) : mode==:fixed_q ? (:q_ref,) :
            mode==:fixed_pf ? (:q_over_p,) : mode==:piecewise ? (:voltages,:reactive,:extrapolation) :
            (:b_ref,:b_min,:b_max,:gain,:v_ref,:deadband)
        Set(keys(kwargs))==Set(required) || throw(ArgumentError("exact explicit law parameters required"))
        p=(;kwargs...)
        for v in values(p)
            v isa Number && !isfinite(v) && throw(ArgumentError("nonfinite law parameter"))
        end
        if mode in (:droop,:statcom,:svc,:smooth_droop)
            p.gain>0 && p.v_ref>0 && p.deadband>=0 || throw(ArgumentError("invalid droop parameters"))
        elseif mode in (:avr,:smooth_avr)
            p.v_ref>0 || throw(ArgumentError("positive AVR target required"))
        elseif mode==:piecewise
            length(p.voltages)==length(p.reactive)>=2 && all(isfinite,p.voltages) && all(isfinite,p.reactive) &&
                all(diff(p.voltages).>0) && p.extrapolation in (:clamp,:linear) || throw(ArgumentError("invalid knots/extrapolation"))
        end
        mode in (:smooth_droop,:smooth_avr) && !(p.reactive_epsilon>0) && throw(ArgumentError("positive explicit reactive smoothing width required"))
        mode==:smooth_droop && !(p.voltage_epsilon>0) && throw(ArgumentError("positive voltage smoothing width required"))
        mode==:smooth_avr && !(p.projection_gain>0) && throw(ArgumentError("positive AVR projection gain required"))
        mode==:svc && !(p.b_min<=p.b_ref<=p.b_max) && throw(ArgumentError("invalid SVC bounds"))
        isnothing(current_limit) || (isfinite(current_limit)&&current_limit>0) || throw(ArgumentError("invalid current limit"))
        mode==:statcom && isnothing(current_limit) && throw(ArgumentError("STATCOM requires current capability"))
        new(Int(id),mode,Int(bus),p,isnothing(current_limit) ? nothing : Float64(current_limit))
    end
end

"""One state in a shared static design. anchor=0 permits preventive scheduling.

A positive anchor references an earlier ordinary preventive state and enforces
limit-aware automatic active response to its actual PG. Only explicit probe
states may have nonzero test_q; test Q is a fixed conditional experiment, never
operating supply. Controls/equipment/load data of a recourse state must match its
anchor except device outages. Independent capability contexts may be separate
base witnesses and share the selected controller parameters.
"""
struct StaticWitness
    case::Case
    laws::Vector{StaticReactiveLaw}
    anchor::Int
    test_bus::Union{Nothing,Int}
    test_q::Float64
    participation::Dict{Int,Float64}
    weight::Float64
    angle_limits::Dict{Int,Tuple{Float64,Float64}}
    function StaticWitness(c::Case,laws;anchor::Integer=0,test_bus=nothing,test_q::Real=0.,
        participation=nothing,weight::Real=0.,angle_limits=Dict())
        validate_case(c);_check_connected(c);_static_law_context(c,laws)
        anchor>=0 && isfinite(test_q) && isfinite(weight) && weight>=0 || throw(ArgumentError("invalid witness parameters"))
        isempty(c.attachments) || throw(ArgumentError("static laws require sole reactive ownership"))
        test_q!=0 && (anchor==0 || isnothing(test_bus)) && throw(ArgumentError("virtual Q requires anchored explicit probe"))
        isnothing(test_bus) || any(b.id==test_bus for b in c.network.buses) || throw(ArgumentError("unknown test bus"))
        weight>0 && (anchor!=0 || !isnothing(test_bus)) && throw(ArgumentError("objective weights only on ordinary bases"))
        weights=isnothing(participation) ? default_participation(c) : Dict{Int,Float64}(participation)
        all(isfinite(w)&&w>=0 for w in values(weights)) && all(id in [g.id for g in c.generators] for id in keys(weights)) || throw(ArgumentError("invalid participation"))
        angles=Dict{Int,Tuple{Float64,Float64}}(angle_limits)
        all(any(b.id==id for b in c.network.branches)&&isfinite(lo)&&isfinite(hi)&&lo<=hi for (id,(lo,hi)) in angles) || throw(ArgumentError("invalid angle limits"))
        new(c,StaticReactiveLaw[laws...],Int(anchor),isnothing(test_bus) ? nothing : Int(test_bus),Float64(test_q),weights,Float64(weight),angles)
    end
end
