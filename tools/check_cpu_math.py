#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check the v4 CPU math mirror, generated coefficients and Linux renderers."""

import argparse
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
MIRROR = ROOT / 'data/math/cpu'
REFERENCE = ROOT / 'v4/src/pbrt/util/portable'
GENERATORS = {
    'erf_atanh_coeffs.inc': 'gen_erf_atanh.py',
    'hyperbolic_tables.inc': 'gen_hyperbolic.py',
    'inverse_tables.inc': 'gen_inverse.py',
    'logexp_tables.h': 'gen_logexp.py',
    'trig_tables.inc': 'gen_trig.py',
}
# GLFW uses powf for display gamma and round for window geometry. Neither
# operation is part of image formation. The double pow and float round
# variants are still checked on the linked renderer.
HOST_MATH = re.compile(
    r'(?:a?(?:cos|sin|tan)h?|atan2|cbrt|erfc?|exp(?:2|m1)?|fma|fmod|frexp|'
    r'ldexp|log(?:2|10|1p)?|lround|pow|round|sincos)f?'
)


def check_mirror(reference, mirror):
    if not reference.is_dir():
        raise ValueError(f'{reference} missing, initialize the pinned v4 submodule')
    expected = {p.name for p in reference.iterdir() if p.is_file()}
    actual = {p.name for p in mirror.iterdir() if p.is_file()}
    errors = sorted(expected ^ actual)
    for name in sorted(expected & actual):
        if (reference / name).read_bytes() != (mirror / name).read_bytes():
            errors.append(name)
    if not expected or errors:
        raise ValueError(f'v4 CPU math mirror differs: {", ".join(errors)}')


def check_tables(mirror):
    for name, script in GENERATORS.items():
        generator = ROOT / 'tools/cpu_math' / script
        table = subprocess.check_output([sys.executable, generator])
        if table != (mirror / name).read_bytes():
            raise ValueError(f'{name} differs from {generator.relative_to(ROOT)}')


def check_imports(binary):
    output = subprocess.check_output(['nm', '-Du', binary], text=True)
    imports = {line.split()[-1].split('@')[0] for line in output.splitlines() if line.strip()}
    if not imports:
        raise ValueError(f'{binary} has no dynamic imports to inspect')
    found = sorted(name for name in imports - {'powf', 'round'} if HOST_MATH.fullmatch(name))
    if found:
        raise ValueError(f'{binary} imports host math: {", ".join(found)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--binary', type=Path, action='append', default=[],
                        help='inspect a dynamically linked Linux renderer (repeatable)')
    args = parser.parse_args()
    try:
        check_mirror(REFERENCE, MIRROR)
        check_tables(MIRROR)
        for binary in args.binary:
            check_imports(binary)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
    print(f'PASS CPU math mirror, {len(GENERATORS)} tables and {len(args.binary)} renderers')


if __name__ == '__main__':
    main()
