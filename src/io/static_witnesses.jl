# Io layer: static witnesses.

_json_data(l::StaticReactiveLaw)=Dict("generator_id"=>l.generator_id,"mode"=>string(l.mode),"measured_bus"=>l.measured_bus,"parameters"=>_json_data(l.parameters),"current_limit"=>l.current_limit)
