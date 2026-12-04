# Source layers and repository layout

DroopOPF separates data representation, physical equations, optimization
formulations and algorithms by responsibility. Ten previously mixed API families
now have physical implementation files under `src/data/`, `src/models/`,
`src/formulations/`, `src/algorithms/`, `src/validation/`, `src/io/` and
`src/reporting/`. Their original top-level files are include/export-only
compatibility entrypoints. Public names, argument defaults and serialized type
layouts remain unchanged. These files still share the Julia package namespace;
the directories are responsibility boundaries, not separate packages.

The prepared-network extension separately loads diagnostics, model construction,
solver orchestration, stage sequencing and physical replay. The checked inventory
in `tools/source_layers.json` covers both the extracted files and older source
files with their existing logical ownership.

![Source-layer flowchart from I/O and preparation through data, physical models, formulation construction, algorithms, independent validation and reporting.](assets/teaching/source_layer_workflow.svg)

```text
src/
  data/          Records, constructors and result types
  models/        Physical laws and deterministic control responses
  formulations/  Problem construction without optimizer invocation
  algorithms/    Solves, stage sequencing and complete primal handoff
  validation/    Independent replay and acceptance checks
  io/            Contract/result serialization and reconstruction
  reporting/     Metrics and presentation
  *.jl           Package entrypoint, compatibility loaders and older modules
ext/network_design/
  formulations.jl  Prepared-network problem construction
  solver.jl        Solver configuration, execution and result assembly
  workflow.jl      Four-stage sequencing and reserve-floor handoff
  starts.jl        Complete primal restoration
  physics.jl       Independent physical/control replay
  diagnostics.jl   Residual and derivative diagnostics
```

## Where to put a change

| Layer | Responsibility | Representative source |
|---|---|---|
| Data | Network, case, equipment and scenario records | `network.jl`, `domain.jl`, `contingencies.jl` |
| Models | Curves, control laws, AC physics and deterministic allocation | `curves.jl`, `controls.jl`, `physics.jl` |
| I/O | Parse/convert cases, preserve identities and provenance, serialize contracts/results | `psse.jl`, `case_io.jl`, `case_export.jl`, `network_design_contract.jl` |
| Formulations | Translate physical contracts into solver variables, constraints and objectives | `jump.jl`, `formulations/joint_design.jl`, `ext/network_design/formulations.jl` |
| Algorithms | Initialization, staged objectives, retries, continuation and scenario assessment | `staged_joint_design.jl`, `algorithms/initialization.jl`, `ext/network_design/workflow.jl` |
| Validation | Independently replay physical/control constraints and inspect results | `validation.jl`, `psse_validation.jl`, `ext/network_design/physics.jl` |
| Reporting | Format results, tables and plots without accepting or repairing states | `plotting.jl`, `scopf_evaluation_plotting.jl` |
| Entrypoints | Assemble the package and optional backend extensions | `DroopOPF.jl`, `ext/DroopOPFPowerModelsExt.jl` |

Data and model foundations must remain free of solver/I-O package imports,
optimization macros and direct solver calls. The layer checker enforces those
explicit restrictions, checks literal include targets and requires one owner
for every Julia file under `src/` and `ext/`. It is not a complete Julia call-graph
analysis. Adding a source file requires updating the inventory.

```sh
python3 tools/check_layers.py --list
python3 -m unittest discover -s tools -p test_layers.py
```

An ordinary change flows from source I/O into an explicit data/control contract,
then a formulation and algorithm produce a candidate, independent validation
checks it, and reporting presents it. A report or preparatory guess does not
substitute for physical acceptance. Consumer-specific CSV reconciliation and
study assumptions belong in DroopDesign, not in generic network records.

## Compatibility and implementation identity

Original include paths remain available as thin entrypoints. Problem builders
construct variables, constraints and objectives without invoking an optimizer.
Algorithms configure and invoke solves, transfer starts, and assemble results;
validation independently replays them. The layer checker rejects solver calls in
extracted formulations, model-building macros in extracted algorithms/validation/
I-O/reporting, and implementation bodies in compatibility entrypoints.

The separated families are static inverters, common frequency, voltage-source
GFM, static witnesses, network-design contracts, RAW series/subsystems, joint
design, multi-period security and initialization. The native four-stage sequence
and the prepared-network feasibility/reserve/design-feasibility/loss sequence
retain their existing objectives, bounds, smoothing, primal transfers and gates.

Moving code changes source fingerprints. Local consumers must deliberately repin
the reviewed source and their portable bundle together. A development content
pin does not identify a published commit. Prepared-network implementation digests
cover the extracted contract files as well as the extension kernel.

Historical checkpoints are not rewritten or silently rebound to a new source
identity. Their exact old core source remains in a verified private archive for
historical replay. Native serialized checkpoints can be read and independently
replayed through the unchanged public interfaces. A code-bound prepared-network
receipt still requires its recorded implementation/backend identity.

## Working tree and private history

| Location | Contents |
|---|---|
| `src/`, `ext/` | Production library and optional integrations |
| `test/` | Regression tests and documented fixture provenance |
| `examples/` | Supported runnable examples, fixtures and a small set of retained local qualification drivers |
| `docs/src/`, `docs/src/assets/teaching/` | Maintained documentation and teaching assets |
| `tools/` | Source-boundary, documentation and release maintenance checks |
| `artifacts/` | Ignored local evidence and retained accepted checkpoints |
| `release/` | Ignored local receipts, backups and maintenance history |
| Private archive outside the checkout | Historical campaign payloads, retired drivers, study documents and generated figures |

Private input networks and their derived results belong outside Git/cloud
checkouts. Ignore rules are defense in depth, not a confidentiality classifier.
The supported public example inventory is `tools/release/public_examples.txt`;
local qualification drivers are not automatically publication material.

Archived historical scripts may require their original paths and matching saved
campaign payloads. Restore the recorded source and data together before rerunning
an old study. Do not use archived evidence to imply that current defaults or
physical contracts have been requalified.
