# Data layer: network design contract.

"""Prepared, provenance-free numerical contract for the validated PowerModels
dictionary. CSV/RAW reconciliation and capability preparation belong to callers.
The reference dictionary supplies island angle anchors; no Case conversion occurs.
"""
struct NetworkDesignContract
    data::Dict{String,Any}
    source::Dict{String,Any}
    controls::Dict{String,Any}
    regulation::Dict{String,Any}
    equipment::Dict{String,Any}
end
_network_plain(x::AbstractDict)=Dict{String,Any}(string(k)=>_network_plain(v) for (k,v) in x)
_network_plain(x::Union{AbstractVector,Tuple,Set})=Any[_network_plain(v) for v in x]
_network_plain(x::Set)=Any[_network_plain(v) for v in sort!(collect(x);by=string)]
_network_plain(x)=x
function NetworkDesignContract(data,controls,regulation,equipment;reference=data)
    d=_network_plain(data);s=_network_plain(reference);c=_network_plain(controls)
    r=_network_plain(regulation);e=_network_plain(equipment)
    get(d,"per_unit",false)===true||throw(ArgumentError("per-unit network required"))
    d["baseMVA"] isa Real&&isfinite(d["baseMVA"])&&d["baseMVA"]>0||throw(ArgumentError("invalid system base"))
    for table in ("bus","gen","branch","load","shunt")
        haskey(d,table)||throw(ArgumentError("missing network table: $table"))
    end
    Set(keys(s["bus"]))==Set(keys(d["bus"]))||throw(ArgumentError("reference bus identities differ"))
    Set(keys(c))⊆Set(keys(d["gen"]))||throw(ArgumentError("unknown controlled generator"))
    for name in ("free_dispatch","shared_droop_groups","avr_targets","avr_plants","fixed_q","reserve_participants")
        haskey(r,name)||throw(ArgumentError("incomplete regulation contract: $name"))
    end
    haskey(e,"selected")&&haskey(e,"policy")||throw(ArgumentError("incomplete equipment contract"))
    NetworkDesignContract(d,s,c,r,e)
end
