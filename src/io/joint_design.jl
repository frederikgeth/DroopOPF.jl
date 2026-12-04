# Io layer: joint design.

function write_joint_design(path,r::JointDesignResult)
    fields(cs,T)=[Dict(string(k)=>_json_data(getfield(c,k)) for k in fieldnames(T)) for c in cs]
    d=Dict("schema_version"=>2,"kind"=>"DroopOPF.JointDesignResult","continuous_relaxation"=>true,
        "encoding"=>String(r.encoding),"complementarity_residual_max"=>r.complementarity_residual_max,
        "opf"=>_json_data(r.opf),"taps"=>_json_data(r.taps),"susceptances"=>_json_data(r.susceptances),"droops"=>_json_data(r.droops),
        "tap_controls"=>fields(r.tap_controls,TapControl),"shunt_controls"=>fields(r.shunt_controls,ShuntControl),"droop_controls"=>fields(r.droop_controls,DroopControl),"reactive_assignments"=>_json_data(r.reactive_assignments))
    write(path,JSON.json(d;pretty=true)*"\n");path
end
function read_joint_design(path)
    d=JSON.parsefile(path)
    d["schema_version"] in (1,2) && d["kind"]=="DroopOPF.JointDesignResult" && d["continuous_relaxation"]===true || throw(ArgumentError("unsupported joint result"))
    o=d["opf"];s=o["state"]
    state=isnothing(s) ? nothing : ACState(Float64.(s["vm"]),Float64.(s["va"]),Float64.(s["pg"]),Float64.(s["qg"]))
    opf=ACOPFResult{Float64}(state,isnothing(o["objective"]) ? NaN : o["objective"],Symbol(o["termination_status"]),Symbol(o["primal_status"]),o["smooth_epsilon"],o["smooth_reactive_relative_epsilon"],o["smooth_reactive_epsilon"])
    taps=TapControl[TapControl(c["branch_id"];lower=c["lower"],upper=c["upper"],initial=c["initial"],nominal=c["nominal"]) for c in d["tap_controls"]]
    shunts=ShuntControl[ShuntControl(c["bank_id"];lower=c["lower"],upper=c["upper"],initial=c["initial"],nominal=c["nominal"]) for c in d["shunt_controls"]]
    droops=DroopControl[DroopControl(c["control_id"];slope_bounds=c["bounds"]["slope"],v_ref_bounds=c["bounds"]["v_ref"],deadband_low_bounds=c["bounds"]["deadband_low"],deadband_high_bounds=c["bounds"]["deadband_high"],initial=isnothing(c["initial"]) ? nothing : _droop_settings_from_data(c["initial"])) for c in d["droop_controls"]]
    JointDesignResult(opf,Dict{Int,Float64}(parse(Int,k)=>v for (k,v) in d["taps"]),Dict{Int,Float64}(parse(Int,k)=>v for (k,v) in d["susceptances"]),Dict{Int,DroopSettings{Float64}}(parse(Int,k)=>_droop_settings_from_data(v) for (k,v) in d["droops"]),taps,shunts,droops,
        Symbol(get(d,"encoding","smooth")),get(d,"complementarity_residual_max",nothing),
        _reactive_assignments_from_data(get(d,"reactive_assignments",nothing)))
end
