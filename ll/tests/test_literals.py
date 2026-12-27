"""LLVM 23 raw literals: preserve bits and the generator's promotion policy."""
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
import fhex
import gen_fp64


class LiteralTests(unittest.TestCase):
    def test_native_width(self):
        self.assertEqual(fhex.f32_hex(0.1), 'f0x3DCCCCCD')
        self.assertEqual(fhex.f64_hex(0.1), 'f0x3FB999999999999A')
        self.assertEqual(fhex.f32_hex(-0.0), 'f0x80000000')
        self.assertEqual(fhex.f64_hex(2.0 ** -1074), 'f0x0000000000000001')

    def test_promotion(self):
        line = '  %x = fadd float %v, f0x3DCCCCCD'
        # Library constants get their authored double value; test inputs keep
        # the exact binary32 value even when the two differ by many double ULPs.
        self.assertEqual(gen_fp64.rewrite_line(line, upgrade_bare_hex=True),
                         '  %x = fadd double %v, f0x3FB999999999999A')
        self.assertEqual(gen_fp64.rewrite_line(line, upgrade_bare_hex=False),
                         '  %x = fadd double %v, f0x3FB99999A0000000')

    def test_special_bits(self):
        for f32, f64 in [('80000000', '8000000000000000'), ('00000001', '36A0000000000000'),
                         ('7F800000', '7FF0000000000000'), ('7F800001', '7FF0000020000000'),
                         ('FFC00001', 'FFF8000020000000')]:
            self.assertEqual(gen_fp64.rewrite_line('  ret float f0x' + f32),
                             '  ret double f0x' + f64)

    def test_literal_like_names(self):
        for line in ('%f0x3FEFFFFFE0000000 = add i32 1, 2',
                     '@"f0xDEADBEEF" = global i32 0',
                     'f0xDEADBEEF:',
                     '  br label %f0xDEADBEEF'):
            self.assertEqual(gen_fp64.rewrite_line(line, upgrade_bare_hex=True), line)

    def test_no_legacy_literals(self):
        root = Path(__file__).resolve().parents[1]
        for folder in ('src', 'lib', 'tests', 'apps'):
            for path in (root / folder).rglob('*.ll'):
                if 'build' in path.parts or 'build-double' in path.parts:
                    continue
                code = re.sub(r'"[^"\n]*"|;[^\n]*', '', path.read_text())
                self.assertNotRegex(code, r'(?<![\w.$%@-])0x[0-9a-fA-F]{16}(?![\w.$:-])', str(path))

    def test_exclusions(self):
        line = '  %f0xDEADBEEF = fadd double %x, f0x3FF0000000000000 ; f0x00000001'
        self.assertEqual(gen_fp64.rewrite_line(line), line)
        data = '@msg = constant [11 x i8] c"f0x00000001"'
        self.assertEqual(gen_fp64.rewrite_line(data), data)


if __name__ == '__main__':
    unittest.main()
