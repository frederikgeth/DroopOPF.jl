from pathlib import Path
import json
import tempfile
import unittest
from check_layers import check, SCHEMA


class SourceLayerTests(unittest.TestCase):
    def fixture(self, root):
        root = Path(root)
        (root / 'src').mkdir()
        (root / 'tools').mkdir()
        (root / 'src/types.jl').write_text('struct Item\n value::Float64\nend\n')
        self.manifest = {'schema': SCHEMA, 'layers': {'data': ['src/types.jl'], 'algorithms': []},
                         'solver_free_layers': ['data'], 'mixed_files': {}}
        self.save(root)
        return root

    def save(self, root):
        (root / 'tools/source_layers.json').write_text(json.dumps(self.manifest))

    def test_valid(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(check(self.fixture(d)), [])

    def test_unassigned_source(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/new.jl').write_text('nothing')
            self.assertTrue(any('Unassigned' in e for e in check(r)))

    def test_duplicate_owner(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); self.manifest['layers']['algorithms'] = ['src/types.jl']; self.save(r)
            self.assertTrue(any('Duplicate' in e for e in check(r)))

    def test_missing_file(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/types.jl').unlink()
            self.assertTrue(any('Missing' in e for e in check(r)))

    def test_solver_import(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/types.jl').write_text('using JuMP\n')
            self.assertTrue(any('dependency' in e for e in check(r)))

    def test_solver_in_combined_import(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/types.jl').write_text('using LinearAlgebra, JuMP\n')
            self.assertTrue(any('dependency' in e for e in check(r)))

    def test_solver_call(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/types.jl').write_text('solve_opf(case)\n')
            self.assertTrue(any('solve' in e for e in check(r)))

    def test_foundational_include(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/solve.jl').write_text('nothing')
            self.manifest['layers']['algorithms'] = ['src/solve.jl']; self.save(r)
            (r / 'src/types.jl').write_text('include("solve.jl")')
            self.assertTrue(any('higher layer' in e for e in check(r)))

    def test_external_include(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/types.jl').write_text('include("../../private.jl")')
            self.assertTrue(any('outside package' in e for e in check(r)))

    def test_mixed_foundation(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); self.manifest['mixed_files']['src/types.jl'] = 'mixed'; self.save(r)
            self.assertTrue(any('Mixed file' in e for e in check(r)))

    def test_formulation_cannot_invoke_solver(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/formulations').mkdir()
            (r / 'src/formulations/problem.jl').write_text('optimize!(model)')
            self.manifest['layers']['formulations'] = ['src/formulations/problem.jl']; self.save(r)
            self.assertTrue(any('Solver invocation' in e for e in check(r)))

    def test_algorithm_cannot_build_constraints(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); (r / 'src/algorithms').mkdir()
            (r / 'src/algorithms/workflow.jl').write_text('@constraint(model, x >= 0)')
            self.manifest['layers']['algorithms'] = ['src/algorithms/workflow.jl']; self.save(r)
            self.assertTrue(any('Model construction' in e for e in check(r)))

    def test_compatibility_entrypoint_is_include_only(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.fixture(d); f = r / 'src/family.jl'; f.write_text('include("types.jl")\n')
            self.manifest['layers']['entrypoints'] = ['src/family.jl']
            self.manifest['separated_families'] = ['family']; self.save(r)
            self.assertEqual(check(r), [])
            f.write_text(f.read_text() + 'function solve_hidden()\n nothing\nend\n')
            self.assertTrue(any('contains implementation' in e for e in check(r)))

    def test_real_layout(self):
        self.assertEqual(check(Path(__file__).resolve().parents[1]), [])


if __name__ == '__main__':
    unittest.main()
