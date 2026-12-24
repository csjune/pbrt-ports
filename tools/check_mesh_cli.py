#!/usr/bin/env python3
"""Check one built renderer's mesh compaction policy and decoded RGB in CI."""

import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


SCENE = Path(__file__).resolve().parents[1] / 'll/tests/data/compact-meshes.pbrt'
ON, OFF = '--compact-meshes', '--no-compact-meshes'


def check(command):
    # PFM contains float RGB without variable EXR metadata such as render time.
    with tempfile.TemporaryDirectory() as tmp:
        reference = None
        for i, (flags, expected) in enumerate([
            ([], 'on'), ([OFF], 'off'), ([ON], 'on'), ([ON, OFF], 'off'), ([OFF, ON], 'on'),
        ]):
            image = Path(tmp) / f'{i}.pfm'
            result = subprocess.run([*command, '--nthreads', '1', '--stats', '--seed', '31',
                                     *flags, '--outfile', image, SCENE], stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, encoding='utf-8',
                                    errors='replace', timeout=60)
            if result.returncode or f'Mesh compaction option: {expected}' not in result.stdout:
                raise AssertionError(f'{flags}: expected {expected}\n{result.stdout}')
            magic, size, scale, rgb = image.read_bytes().split(b'\n', 3)
            if magic != b'PF' or size != b'48 48' or float(scale) != -1 or len(rgb) != 48 * 48 * 12:
                raise AssertionError(f'{flags}: invalid RGB PFM')
            if not all(math.isfinite(v) for v, in struct.iter_unpack('<f', rgb)):
                raise AssertionError(f'{flags}: non-finite RGB')
            if reference is None:
                reference = rgb
            elif rgb != reference:
                raise AssertionError(f'{flags}: RGB changed from the default render')


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit('usage: check_mesh_cli.py <renderer command...>')
    check(sys.argv[1:])
