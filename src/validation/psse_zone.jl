# Validation layer: psse zone.

function _psse_require_avr_policy(series)
    all(get(get(r,"avr_policy",Dict("qualified"=>true)),"qualified",false) for r in series.build_reports) ||
        throw(ArgumentError("unresolved synchronous AVR/condenser policy; inspect confidential build reports"))
end

function _psse_check_required_avrs(series,studies)
    _psse_require_avr_policy(series)
    for (t,s) in enumerate(studies)
        supplied=isnothing(s.reactive_assignments) ? ReactiveControlAssignment[] : s.reactive_assignments
        for required in series.reactive_assignments[t]
            any(_json_data(x)==_json_data(required) for x in supplied) ||
                throw(ArgumentError("study dropped or changed required synchronous AVR; use psse_series_studies"))
        end
        metadata_map=isempty(series.generator_technologies) ? Dict{Int,Dict{String,Any}}() : series.generator_technologies[t]
        for (id,metadata) in metadata_map
            metadata["technology"]=="synchronous_condenser" || continue
            get(s.participation,id,0.)==0 || throw(ArgumentError("synchronous condenser cannot participate in automatic active response"))
        end
    end
end
