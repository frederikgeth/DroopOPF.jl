# Io layer: multi period security.

# DroopControl serialization is provided by droop_security.jl.
_json_data(r::MultiPeriodSecurityResult)=Dict(string(k)=>_json_data(getfield(r,k)) for k in fieldnames(typeof(r)))
function write_multi_period_security(path,r::MultiPeriodSecurityResult)
    write(path,JSON.json(Dict("schema_version"=>1,"kind"=>"DroopOPF.MultiPeriodSecurityResult",
        "data"=>_json_data(r));pretty=true)*"\n");path
end
function read_multi_period_security(path)
    d=JSON.parsefile(path)
    d["schema_version"]==1 && d["kind"]=="DroopOPF.MultiPeriodSecurityResult" || throw(ArgumentError("unsupported security result"))
    r=d["data"]
    controls=[DroopControl(c["control_id"];slope_bounds=c["bounds"]["slope"],v_ref_bounds=c["bounds"]["v_ref"],
        deadband_low_bounds=c["bounds"]["deadband_low"],deadband_high_bounds=c["bounds"]["deadband_high"],
        initial=isnothing(c["initial"]) ? nothing : _droop_settings_from_data(c["initial"])) for c in r["droop_controls"]]
    floats(v)=[isnothing(x) ? NaN : Float64(x) for x in v]
    dictpair(d)=Dict{Int,Tuple{Float64,Float64}}(parse(Int,k)=>Tuple(Float64.(v)) for (k,v) in d)
    MultiPeriodSecurityResult([_scopf_result_from_data(x) for x in r["periods"]],
        Dict(parse(Int,k)=>_droop_settings_from_data(v) for (k,v) in r["droops"]),controls,
        [Dict{Symbol,NamedTuple}(Symbol(k)=>(;dr=floats(v["dr"]),shed=floats(v["shed"])) for (k,v) in x) for x in r["relief"]],
        isnothing(r["objective_mwh"]) ? NaN : Float64(r["objective_mwh"]),Symbol(r["termination_status"]),Symbol(r["primal_status"]),
        Float64.(r["duration_hours"]),dictpair(r["ramp_limits"]),dictpair(r["angle_limits"]),Symbol(r["response"]),r["emergency"],
        [Dict(parse(Int,k)=>Float64(v) for (k,v) in x) for x in r["avr_targets"]],dictpair(r["avr_bounds"]),
        Float64(r["avr_movement_per_hour"]),NamedTuple[(;name=Symbol(x["name"]),status=Symbol(x["status"]),
            objective=isnothing(x["objective"]) ? NaN : Float64(x["objective"])) for x in r["stages"]])
end
