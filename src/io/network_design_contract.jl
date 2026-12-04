# Io layer: network design contract.
function network_contract_document(c::NetworkDesignContract)
    Dict("schema"=>"DroopOPF.NetworkDesignContract.v1","data"=>c.data,
      "reference"=>c.source,"controls"=>c.controls,"regulation"=>c.regulation,"equipment"=>c.equipment,
      "policy"=>Dict("active_response"=>"limit_aware_effective_range",
      "reserve"=>"minimum_symmetric_participating_generator_Q_box_fraction",
      "smoothing"=>"factored_sqrt_epsilon_1e-8","physical_replay_tolerance"=>1e-6,
      "reserve_tolerance"=>1e-8))
end
# Canonical sorted serialization avoids dictionary iteration order in content IDs.
_network_canonical(x::AbstractDict)="{"*join([JSON.json(string(k))*":"*_network_canonical(x[k]) for k in sort!(collect(keys(x));by=string)],",")*"}"
_network_canonical(x::AbstractVector)="["*join(_network_canonical.(x),",")*"]"
_network_canonical(x)=JSON.json(x)
network_contract_digest(c::NetworkDesignContract)=bytes2hex(SHA.sha256(_network_canonical(network_contract_document(c))))
function write_network_contract(path,c::NetworkDesignContract)
    ispath(path)&&throw(ArgumentError("contract destination exists"))
    open(io->JSON.print(io,network_contract_document(c)),path,"w")
end
function read_network_contract(path)
    d=JSON.parsefile(path)
    get(d,"schema",nothing)=="DroopOPF.NetworkDesignContract.v1"||throw(ArgumentError("unknown contract schema"))
    c=NetworkDesignContract(d["data"],d["controls"],d["regulation"],d["equipment"];reference=d["reference"])
    d["policy"]==network_contract_document(c)["policy"]||throw(ArgumentError("changed network control policy"))
    c
end
function write_network_design(path,result)
    ispath(path)&&throw(ArgumentError("result destination exists"))
    result["schema"] in ("DroopOPF.NetworkDesignResult.v1","DroopOPF.NetworkSeriesResult.v1")||throw(ArgumentError("unknown result schema"))
    open(io->JSON.print(io,result),path,"w")
end
function read_network_design(path,contract;require_valid=true)
    result=JSON.parsefile(path)
    if require_valid
        contract isa NetworkDesignContract ? replay_network_design(contract,result) : replay_network_series(contract,result)
    end
    result
end
