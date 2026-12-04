# Runnable examples

Start with `julia --project=. examples/release_smoke.jl`. It uses a synthetic
network and writes no files.

| Task | Entry point |
|---|---|
| Compare solver formulations | `m1_solver_comparison.jl` |
| Inspect static inverter capability | `static_inverter.jl` |
| Fixed-frequency Q–V scope | `fixed_frequency_qv.jl` |
| Check a saved RAW state | `check_psse_file.jl` |
| Inspect a RAW snapshot series | `check_psse_series.jl` |
| Droop design with contingency assessment | `droop_security_workflow.jl` |
| Small network and equipment fixtures | `m2_case.jl`, `m5_transformer_case.jl`, `m6_shunt_case.jl`, `m7_2_case.jl` |

The explicit public example inventory is `tools/release/public_examples.txt`.
Some additional local qualification drivers may be present in a development
checkout; their presence does not authorize publishing associated study data.
Historical campaign drivers and old documents are retained in a verified private
archive outside the checkout. Restore their recorded paths and matched inputs
before rerunning an old campaign.

Keep private network files, output states and plots outside both repositories.
