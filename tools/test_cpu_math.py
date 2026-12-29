# SPDX-License-Identifier: Apache-2.0
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check_cpu_math as cpu_math


class CPUMath(unittest.TestCase):
    def test_mirror(self):
        with tempfile.TemporaryDirectory() as tmp:
            ref, copy = (Path(tmp, part) for part in ('v4', 'cpu'))
            copy.mkdir()
            with self.assertRaisesRegex(ValueError, 'submodule'):
                cpu_math.check_mirror(ref, copy)
            ref.mkdir()
            (ref / 'scalar.h').write_bytes(b'original')
            (copy / 'scalar.h').write_bytes(b'original')
            cpu_math.check_mirror(ref, copy)
            (copy / 'scalar.h').write_bytes(b'stale')
            with self.assertRaisesRegex(ValueError, 'scalar.h'):
                cpu_math.check_mirror(ref, copy)
            (copy / 'scalar.h').write_bytes(b'original')
            (copy / 'stale.inc').touch()
            with self.assertRaisesRegex(ValueError, 'stale.inc'):
                cpu_math.check_mirror(ref, copy)

    @patch.object(cpu_math.subprocess, 'check_output')
    def test_generated_table(self, output):
        output.return_value = b'coefficients\n'
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            for name in cpu_math.GENERATORS:
                (folder / name).write_bytes(output.return_value)
            cpu_math.check_tables(folder)
            (folder / 'trig_tables.inc').write_bytes(b'old\n')
            with self.assertRaisesRegex(ValueError, 'trig_tables.inc'):
                cpu_math.check_tables(folder)

    @patch.object(cpu_math.subprocess, 'check_output')
    def test_renderer_imports(self, output):
        output.return_value = ' U powf@GLIBC_2.27\n U round@GLIBC_2.2.5\n U fmemopen\n'
        cpu_math.check_imports('renderer')
        for name in ('sin', 'sincosf', 'atan2f', 'exp2', 'expm1f', 'log1p', 'coshf',
                     'erfc', 'fmaf', 'pow', 'roundf', 'atanh'):
            with self.subTest(name=name):
                output.return_value = f' U {name}@GLIBC_2.39\n'
                with self.assertRaisesRegex(ValueError, name):
                    cpu_math.check_imports('renderer')
        output.return_value = ''
        with self.assertRaisesRegex(ValueError, 'no dynamic imports'):
            cpu_math.check_imports('renderer')
