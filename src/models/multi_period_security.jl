# Models layer: multi period security.

function _security_emergency_case(c)
    net=c.network
    buses=[Bus(b.id;v_min=b.v_min-.05,v_max=b.v_max+.05,reference=b.reference) for b in net.buses]
    branches=[Branch(b.id,b.from_bus,b.to_bus;resistance=b.resistance,reactance=b.reactance,
        charging=b.charging,thermal_limit=1.1b.thermal_limit,available=b.available,
        tap_ratio=b.tap_ratio,phase_shift=b.phase_shift,kind=b.kind) for b in net.branches]
    Case(c.id;base_power=c.base_power,base_frequency=c.base_frequency,
        network=ACNetwork(buses,branches;shunts=net.shunts,banks=net.banks),
        loads=c.loads,generators=c.generators,controls=c.controls,attachments=c.attachments)
end
function _security_relief_case(c,dr,shed)
    loads=[Load(l.id,l.bus_id;p=l.p-dr[i]-shed[i],
        q=l.q-(l.p>0 ? (dr[i]+shed[i])*l.q/l.p : 0.)) for (i,l) in enumerate(c.loads)]
    Case(c.id;base_power=c.base_power,base_frequency=c.base_frequency,network=c.network,
        loads,generators=c.generators,controls=c.controls,attachments=c.attachments)
end
function _security_assignments(case,assignments,settings,targets)
    a=_settings_assignments(case,assignments,settings)
    isnothing(a) && return nothing
    ReactiveControlAssignment[x.mode isa AVR && haskey(targets,x.generator_id) ?
        ReactiveControlAssignment(x.generator_id,AVR(targets[x.generator_id]),x.location) : x for x in a]
end
