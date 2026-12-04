# Reporting layer: joint design.

function joint_design_metrics(case::Case,result::JointDesignResult)
    s=result.opf.state;isnothing(s) && throw(ArgumentError("metrics require a state"))
    physical=with_joint_settings(case,result);f=branch_flows(physical.network,s)
    active=sum((s.pg[i]-g.initial_p)^2 for (i,g) in enumerate(case.generators))
    reactive=1e-3*sum((s.qg[i]-g.initial_q)^2 for (i,g) in enumerate(case.generators))
    (active_dispatch_component=active,reactive_dispatch_component=reactive,design_penalty=0.,
        objective_recomputed=active+reactive,branch_active_loss=real(sum(f.from)+sum(f.to)),
        shunt_active_consumption=real(sum(shunt_powers(physical.network,s))+sum(bank_powers(physical.network,s))),
        taps=tap_design_metrics(case,TapOPFResult(result.opf,result.taps,result.tap_controls)).settings,
        shunts=shunt_design_metrics(case,ShuntOPFResult(result.opf,result.susceptances,result.shunt_controls)).settings,
        droops=[(control_id=id,supplied=DroopSettings(case.controls[id]),solved=x) for (id,x) in sort(collect(result.droops);by=first)])
end
