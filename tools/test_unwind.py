"""Regression tests for opt-in Linux x86-64 diagnostics (no perf permissions needed)."""
from pathlib import Path
import subprocess as sp
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Build(unittest.TestCase):
    def test_c_isolation(self):
        def plan(*extra):
            return sp.run(['make', '-Bn', 'apps', 'TARGET=linux-x64', 'BUILD=build',
                           'PGO=0', *extra], cwd=ROOT / 'c', text=True, capture_output=True)
        release = plan()
        self.assertEqual(release.returncode, 0)
        self.assertIn('-fno-asynchronous-unwind-tables', release.stdout)
        self.assertNotIn('build/unwind/', release.stdout)
        diag = plan('UNWIND=1')
        self.assertEqual(diag.returncode, 0)
        for word in ('-fasynchronous-unwind-tables', '-Wl,-z,separate-code', 'build/unwind/pbrt'):
            self.assertIn(word, diag.stdout)
        self.assertNotIn('-fno-unwind-tables', diag.stdout)
        self.assertNotEqual(plan('UNWIND=1', 'PGO=1').returncode, 0)


class Records(unittest.TestCase):
    def test_missing_unwinds_count_against_rate(self):
        from tools.check_unwind import analyze
        raw = '  10 1.000:  aa f (/pbrt)\n  11 2.000:  bb g (/pbrt)\n  12 3.000:  cc h (/lib)\n'
        stacks = ('  10 1.000:\n  aa f (/pbrt)\n  ab parent (/pbrt)\n\n'
                  '  11 2.000:\n\n  12 3.000:\n  cc h (/lib)\n')
        result = analyze(raw, stacks, Path('/pbrt'))
        self.assertEqual((result['valid'], result['samples']), (1, 2))
        for malformed in (stacks.replace('aa f', 'bb f'), stacks.replace('10 1.', '11 1.'), ''):
            with self.assertRaises(ValueError):
                analyze(raw, malformed, Path('/pbrt'))

    def test_cfi_does_not_double_count_overlaps(self):
        from tools.check_unwind import coverage
        self.assertEqual(coverage(10, 20, [(15, 18), (0, 16), (15, 16), (24, 45)]), 70)

    def test_offline_jit_map(self):
        from tools.check_unwind import analyze_jit
        mapping = ('0x100 10 instance void [Pbrt] Pbrt.Sphere::Hit()\n'
                   '0x200 10 void [Pbrt] Pbrt.Integrator::Li()\n')
        leaves = ' 12/14 1.0: 100\n 12/14 2.0: 10f\n 12/15 3.0: 110\n'
        chains = ' 12/14 1.0:\n 100\n 202\n 12/14 2.0:\n\n 12/15 3.0:\n 110\n'
        leaves += ' 12/15 4.0: 0\n'
        chains += ' 12/15 4.0:\n 100\n 202\n'
        result = analyze_jit(leaves, chains, mapping, 12)
        self.assertEqual((result['valid'], result['samples']), (1, 2))
        self.assertEqual(result['example'], ['Pbrt.Sphere::Hit', 'Pbrt.Integrator::Li'])
        with self.assertRaises(ValueError):
            analyze_jit(leaves, chains, mapping * 2, 12)
        with self.assertRaises(ValueError):
            analyze_jit(leaves, chains, mapping, 13)
