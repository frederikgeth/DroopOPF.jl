"""Check declared source ownership and keep foundational data/models solver-free.

This is a source-layout guard, not a Julia call-graph or full module-isolation proof.
"""
from pathlib import Path
import argparse
import json
import re

SCHEMA = "DroopOPF.SourceLayers.v1"
FORBIDDEN = r"JuMP|Ipopt|MadNLP|CCOpt|MathOptComplements|PowerModels|PowerIO|JSON|TOML"
SOLVES = r"optimize!|solve_opf|solve_scopf|optimize_joint_design|optimize_staged_joint_design|solve_network_design"


def code_text(text):
    text = re.sub(r'""".*?"""', '', text, flags=re.S)
    return re.sub(r'#.*', '', text)


def check(root):
    root = Path(root)
    errors = []
    try:
        manifest = json.loads((root / 'tools/source_layers.json').read_text())
    except (OSError, ValueError):
        return ['Missing or invalid tools/source_layers.json']
    if manifest.get('schema') != SCHEMA:
        return ['Unsupported source layer schema']
    layers = manifest.get('layers', {})
    if not isinstance(layers, dict) or not layers:
        return ['Source layers must be a nonempty mapping']
    actual = {p.relative_to(root).as_posix() for folder in ('src', 'ext')
              for p in (root / folder).rglob('*.jl') if p.is_file()}
    owners = {}
    for layer, names in layers.items():
        if not isinstance(names, list):
            errors.append('Layer files must be a list: ' + layer)
            continue
        for name in names:
            if not isinstance(name, str) or name not in actual:
                errors.append('Missing or invalid layer source: ' + str(name))
                continue
            if name in owners:
                errors.append('Duplicate source ownership: ' + name)
            owners[name] = layer
    errors += ['Unassigned source: ' + name for name in sorted(actual - owners.keys())]
    pure = manifest.get('solver_free_layers', [])
    if not isinstance(pure, list) or any(layer not in layers for layer in pure):
        errors.append('Unknown solver-free layer')
        pure = []
    for name, layer in owners.items():
        source = code_text((root / name).read_text())
        if layer in pure:
            imports = re.findall(r'\b(?:using|import)\s+([^\n;]+)', source)
            if any(re.search(r'\b(?:' + FORBIDDEN + r')\b', statement) for statement in imports):
                errors.append('Solver/I-O dependency in foundational layer: ' + name)
            if re.search(r'@(?:variable|constraint|objective|NLconstraint|NLobjective)\b|\b(?:' + SOLVES + r')\s*\(', source):
                errors.append('Optimization construction/solve in foundational layer: ' + name)
        physical = Path(name).parts[1] if name.startswith('src/') and len(Path(name).parts) > 2 else None
        if name.startswith('ext/network_design/'):
            physical = layer
        if physical in ('formulations', 'validation', 'io', 'reporting') and re.search(r'\boptimize!\s*\(', source):
            errors.append('Solver invocation outside algorithm layer: ' + name)
        if physical in ('algorithms', 'validation', 'io', 'reporting') and re.search(r'@(?:variable|constraint|objective|NLconstraint|NLobjective)\b', source):
            errors.append('Model construction outside formulation layer: ' + name)
        for include in re.findall(r'\binclude\("([^"\n]+\.jl)"\)', source):
            target = (root / name).parent / include
            try:
                relative = target.resolve().relative_to(root.resolve()).as_posix()
            except ValueError:
                errors.append('Source include outside package: ' + name)
                continue
            if relative not in owners:
                errors.append('Unowned source include: ' + name + ' -> ' + relative)
            elif layer in pure and owners[relative] not in pure:
                errors.append('Foundational include depends on higher layer: ' + name)
    for family in manifest.get('separated_families', []):
        name = 'src/' + family + '.jl'
        if owners.get(name) != 'entrypoints':
            errors.append('Separated family needs an entrypoint: ' + family)
            continue
        source = code_text((root / name).read_text())
        source = re.sub(r'^export[^\n]*(?:\n[ \t]+[A-Za-z_][^\n]*)*', '', source, flags=re.M)
        source = re.sub(r'^\s*include\("[^"\n]+\.jl"\)\s*$', '', source, flags=re.M)
        if source.strip():
            errors.append('Compatibility entrypoint contains implementation: ' + name)
    for name, reason in manifest.get('mixed_files', {}).items():
        if name not in owners or not isinstance(reason, str) or not reason.strip():
            errors.append('Invalid mixed-file record: ' + name)
        elif owners[name] in pure:
            errors.append('Mixed file cannot be a solver-free foundation: ' + name)
    return errors


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--list', action='store_true', help='Print the source navigation map')
    args = parser.parse_args()
    errors = check(args.root)
    if errors:
        raise SystemExit('\n'.join(errors))
    manifest = json.loads((args.root / 'tools/source_layers.json').read_text())
    if args.list:
        for layer, names in manifest['layers'].items():
            print(layer + ':\n  ' + '\n  '.join(names))
    print('Source ownership, include targets and solver-free foundations passed')
