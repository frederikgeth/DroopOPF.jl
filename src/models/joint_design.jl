# Models layer: joint design.

function _joint_droop_case(case,result)
    c=case
    for (id,settings) in result.droops
        c=with_droop_settings(Study(c),id,settings).case
    end
    c
end
"""Reconstruct all physical settings for independent joint-design replay."""
function with_joint_settings(case::Case,result::JointDesignResult)
    with_shunt_settings(with_tap_settings(_joint_droop_case(case,result),result.taps),result.susceptances)
end
