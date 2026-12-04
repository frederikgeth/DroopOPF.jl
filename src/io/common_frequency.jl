# Io layer: common frequency.

_json_data(x::GeneratorFrequencyResponse)=Dict(string(k)=>_json_data(getfield(x,k)) for k in fieldnames(GeneratorFrequencyResponse))
function materialize_operating_point(case::Case,r::CommonFrequencyResult)
    report=validate_common_frequency(case,r)
    report.valid || throw(ArgumentError("common-frequency result failed replay"))
    context=Dict("origin"=>"CommonFrequencyResult","frequency_hz"=>r.frequency_hz,
        "frequency_bounds"=>collect(r.frequency_bounds),"frequency_sensitive"=>report.frequency_sensitive,
        "branch_angle_bounds"=>Dict(string(k)=>collect(v) for (k,v) in r.branch_angle_bounds),
        "inverters"=>model_data(r.plants),"frequency_responses"=>model_data(r.responses),
        "dynamic_qualification"=>"not_assessed")
    _materialized_point(case,r.opf.state,nothing,context)
end
