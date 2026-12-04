# Io layer: static inverters.

_json_data(x::StaticInverter)=Dict(string(k)=>_json_data(getfield(x,k)) for k in fieldnames(StaticInverter))

function materialize_operating_point(case::Case,result::StaticInverterOPFResult)
    validate_inverter_opf(case,result).valid || throw(ArgumentError("inverter result failed replay"))
    context=Dict("origin"=>"StaticInverterOPFResult","frequency_hz"=>result.frequency_hz,
        "inverters"=>model_data(result.plants),"dynamic_qualification"=>"not_assessed")
    _materialized_point(case,result.opf.state,nothing,context)
end
