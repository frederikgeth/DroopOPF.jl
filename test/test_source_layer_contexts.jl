using Test, JuMP
isdefined(@__MODULE__, :m72_case) || include(joinpath(@__DIR__, "../examples/m7_2_case.jl"))

@testset "Construction is separate from solver orchestration" begin
    c = m72_case()
    events = Symbol[]
    prepared = DroopOPF._build_joint_design_problem(c;
        _measurement_hook=(phase, model)->push!(events, phase))
    @test events == [:built]
    @test termination_status(prepared.model) == JuMP.MOI.OPTIMIZE_NOT_CALLED
    @test num_variables(prepared.model) > 0

    inverter = DroopOPF._build_inverter_problem(c, StaticInverter[])
    @test termination_status(inverter.model) == JuMP.MOI.OPTIMIZE_NOT_CALLED
    responses = [GeneratorFrequencyResponse(generator_id=g.id, p_ref=g.initial_p,
        gain_pu_per_hz=1., f_ref_hz=c.base_frequency) for g in c.generators]
    frequency = DroopOPF._build_common_frequency_problem(c, StaticInverter[], responses;
        frequency_bounds=(c.base_frequency-1., c.base_frequency+1.))
    @test termination_status(frequency.model) == JuMP.MOI.OPTIMIZE_NOT_CALLED

    empty!(events)
    result = optimize_joint_design(c;
        _measurement_hook=(phase, model)->push!(events, phase))
    @test events == [:built, :solved, :extracted]
    @test validate_joint_design(c, result).valid
end
