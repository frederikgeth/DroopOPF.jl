# Algorithms layer: psse series.

function _psse_inspection_records(raw,section)
    records=get(raw.sections,section,PSSERecord[])
    keyspec= section==:bus ? [:I] : section in (:load,:generator,:fixed_shunt,:switched_shunt) ?
        [:I,:ID] : section==:branch ? [:I,:J,:CKT] : section==:transformer ? [:I,:J,:K,:CKT] : Symbol[]
    result=Dict{String,Dict{Symbol,Any}}();order=String[]
    for (i,r) in enumerate(records)
        identity=isempty(keyspec) ? "record $i" : repr(Tuple(get(r.fields,k,nothing) for k in keyspec))
        haskey(result,identity) && throw(ArgumentError("duplicate source identity during local inspection"))
        fields=copy(r.fields)
        isempty(keyspec) && (fields[:opaque_rows]=r.rows)
        result[identity]=fields;push!(order,identity)
    end
    result,order
end

function _psse_series_changes(raws)
    changes=NamedTuple[]
    operating=Dict(:bus=>Set([:VM,:VA]), :generator=>Set([:PG,:QG]),
        :load=>Set([:PL,:QL,:IP,:IQ,:YP,:YQ,:DGENP,:DGENQ]))
    function add(t,section,identity,field,before,after;category=:major)
        push!(changes,(;from_period=t-1,to_period=t,section,identity,field,before,after,category))
    end
    for t in 2:length(raws)
        a,b=raws[t-1],raws[t]
        for (field,x,y) in ((:header,a.header,b.header),(:titles,a.titles,b.titles))
            isequal(x,y) || add(t,:case,"case",field,x,y;category=:metadata)
        end
        for section in sort!(collect(union(keys(a.sections),keys(b.sections)));by=string)
            left,lo=_psse_inspection_records(a,section);right,ro=_psse_inspection_records(b,section)
            if Set(lo)==Set(ro) && lo!=ro
                add(t,section,"section",:record_order,lo,ro)
            end
            for id in sort!(collect(union(keys(left),keys(right))))
                if !haskey(left,id) || !haskey(right,id)
                    add(t,section,id,:record,get(left,id,nothing),get(right,id,nothing))
                    continue
                end
                x,y=left[id],right[id]
                for field in sort!(collect(union(keys(x),keys(y)));by=string)
                    before=get(x,field,nothing);after=get(y,field,nothing)
                    isequal(before,after) && continue
                    category=field in get(operating,section,Set{Symbol}()) ? :operating_point : :major
                    add(t,section,id,field,before,after;category)
                end
            end
        end
    end
    changes
end

"""Inspect an already imported series at any time, without rereading files."""
inspect_psse_series(series::PSSETimeSeries)=begin
    raws=[r.raw for r in series.imports]
    PSSESeriesInspection(raws,_psse_series_changes(raws))
end
