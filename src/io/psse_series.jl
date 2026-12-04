# Io layer: psse series.

"""Load one folder of RAW snapshots in explicit `files` order, or lexical basename
order. Supply durations in that same order (no timestamps inferred from names).
Loads, saved voltages/angles, generator P/Q hints and generator on/off status may vary.
Identity order, topology, branch availability, ratings, capabilities, taps and shunts
must agree exactly. Generator commitment is supplied, not optimized.
No ramps or equipment movement capabilities are inferred from RAW.
Saved-state reports and errors are confidential. This function performs no writes
or network calls. Set `require_valid=true` to gate on saved-solution replay.
`zone=4` extracts RAW BUS ZONE 4 with fixed saved-terminal boundary P/Q and
largest-Pmax physical generator angle reference. `initial_states` follows the
built model; `imports` and `saved_reports` retain the confidential full network.
`build_reports` retains per-period reference, scope and boundary assumptions.
Optional `generator_csv` classifies generators and produces confidential exploratory
IBR Q(V) fits (`ibr_fits`); `ibr_fit_options` configures diagnostic fitting thresholds.
Synchronous generators/condensers receive explicit AVR assignments from RAW VS/IREG
under the user-requested technology policy; inferred IBR curves are not installed.
"""
function load_psse_series(folder::AbstractString; files=nothing, duration_hours=nothing,
    ramp_limits=Dict(), angle_limits=Dict(), encoding=:utf8, require_valid=false,
    validation_options=(;), unrated_limit=nothing,zone::Union{Nothing,Integer}=nothing,
    generator_csv=nothing,ibr_fit_options=(;))
    paths=_psse_series_paths(folder,files)
    imports=PSSEImport[];reports=Any[]
    for p in paths
        r=import_psse_case(parse_psse_raw(p;encoding);id="local_period",unrated_limit)
        if isnothing(zone) && !isempty(imports)
            isequal(r.source_ids,imports[1].source_ids) || throw(ArgumentError(
                "period source identities/order changed; reconcile locally before importing"))
        end
        report=validate_psse_saved_solution(r;validation_options...)
        require_valid && !report["valid"] && throw(ArgumentError("saved period replay failed"))
        push!(imports,r);push!(reports,report)
    end
    durations=isnothing(duration_hours) ? ones(length(imports)) : duration_hours
    built=isnothing(zone) ? [(;case=r.case,initial_state=r.initial_state,
        report=Dict{String,Any}("scope"=>"full imported network; supplied reference"),source_ids=r.source_ids) for r in imports] :
        [extract_psse_zone(r;zone) for r in imports]
    all(isequal(b.source_ids,built[1].source_ids) for b in built) || throw(ArgumentError("period zone source identities changed"))
    study=MultiPeriodStudy([b.case for b in built];duration_hours=durations,ramp_limits,angle_limits)
    technologies=Dict{Int,Dict{String,Any}}[];fits=Dict{String,Any}[]
    assignments=[ReactiveControlAssignment[] for _ in built]
    if !isnothing(generator_csv)
        metadata=read_psse_generator_csv(generator_csv)
        fullmapping,unmatched=_psse_technology_map(imports,metadata)
        technologies=[Dict(g.id=>fullmapping[t][g.id] for g in b.case.generators) for (t,b) in enumerate(built)]
        fits=_psse_ibr_fits(imports,built,fullmapping;ibr_fit_options...)
        assignments,avr_policies=_psse_avr_assignments(imports,built,fullmapping)
        for (t,b) in enumerate(built)
            b.report["generator_technologies"]=_json_data(technologies[t])
            b.report["unmatched_csv_rows"]=[Dict(string(k)=>getfield(m,k) for k in keys(m)) for m in unmatched]
            b.report["ibr_fit_summary"]=[Dict("generator_id"=>f["generator_id"],"status"=>f["status"]) for f in fits]
            t==1 && (b.report["ibr_fit_details"]=fits)
            b.report["avr_policy"]=avr_policies[t]
            b.report["technology_control_policy"]="synchronous generator/condenser AVR as requested; IBR fits remain exploratory; source capabilities unchanged"
        end
    elseif !isempty(ibr_fit_options)
        throw(ArgumentError("IBR fitting options require generator_csv"))
    end
    PSSETimeSeries(study,imports,reports,_psse_series_changes([r.raw for r in imports]),
        [b.initial_state for b in built],[b.report for b in built],technologies,fits,assignments)
end

"""Inspect RAW day snapshots without requiring unchanged topology or commitment.
On/off, additions/removals, limits, taps, shunts, control metadata and opaque data
changes remain inspectable. Operating-point changes are recorded separately.
Comparisons are exact parsed-field comparisons, not engineering significance
thresholds; comments/formatting are retained in raws but are not change events.
All output and exception details are confidential and must remain on the work machine.
"""
function inspect_psse_series(folder::AbstractString;files=nothing,encoding=:utf8)
    paths=_psse_series_paths(folder,files)
    raws=[parse_psse_raw(p;encoding) for p in paths]
    PSSESeriesInspection(raws,_psse_series_changes(raws))
end

function _psse_series_paths(folder,files)
    root=realpath(folder)
    names=isnothing(files) ? sort(filter(n->endswith(lowercase(n),".raw"),readdir(root))) : collect(files)
    isempty(names) && throw(ArgumentError("no RAW periods supplied"))
    all(n->n isa AbstractString && basename(n)==n && endswith(lowercase(n),".raw"),names) ||
        throw(ArgumentError("files must be RAW basenames within the input folder"))
    length(unique(names))==length(names) || throw(ArgumentError("duplicate periods"))
    paths=[joinpath(root,n) for n in names]
    all(p->isfile(p) && !islink(p) && dirname(realpath(p))==root,paths) ||
        throw(ArgumentError("periods must be regular local files, without symlinks"))
    paths
end
