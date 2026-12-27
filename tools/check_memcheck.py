#!/usr/bin/env python3
"""Run small CPU renderer controls under Linux Memcheck; compare decoded PFM pixels."""
import argparse
import math
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

from check_path_parity import controls


BASE = '''Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 8
LookAt 0 0 -5 0 0 0 0 1 0
Camera "perspective" "float fov" 32
Sampler "halton" "integer pixelsamples" 2
Integrator "path" "integer maxdepth" 3
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
Material "diffuse"
'''


def triangles(n, dz):
    return BASE + ''.join(
        f'Shape "trianglemesh" "point3 P" [-2 -2 {z} 2 -2 {z} 0 2 {z}] "integer indices" [0 1 2]\n'
        for z in (i * dz for i in range(n)))


def cases():
    scenes = controls()
    for name, count, spacing in [('single', 1, 0), ('multiple', 12, .25), ('tree', 544, .003)]:
        yield name, triangles(count, spacing), []
    for name, key in [('subsurface', 'tabvolpatha'), ('medium', 'homogeneous'), ('wavefront', 'glasspath')]:
        text = re.sub(r'("integer [xy]resolution" )\d+', r'\g<1>8', scenes[key])
        text = re.sub(r'("integer pixelsamples" )\d+', r'\g<1>2', text)
        yield name, text, ['--wavefront'] if name == 'wavefront' else []


def check(args, name, scene, flags):
    with tempfile.TemporaryDirectory() as tmp:
        # Relative filenames exercise cwd resolution and include tracking.
        Path(tmp, 'input.pbrt').write_text(scene)
        out = Path(tmp, 'rgb.pfm')
        command = ['--quiet', '--seed', '0', '--nthreads', '1', *flags,
                   '--outfile', out.name, 'input.pbrt']

        def render(exe, prefix=()):
            out.unlink(missing_ok=True)
            try:
                subprocess.run([*prefix, exe, *command], cwd=tmp, check=True, timeout=args.timeout)
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                log = Path(tmp, 'memcheck.log')
                if log.exists():
                    print(log.read_text(errors='replace'), file=sys.stderr)
                raise
            magic, size, scale, rgb = out.read_bytes().split(b'\n', 3)
            if magic.strip() != b'PF' or size.split() != [b'8', b'8'] or float(scale) != -1:
                raise ValueError(f'{name}: expected little-endian 8x8 RGB PFM')
            if not all(map(math.isfinite, struct.unpack('<192f', rgb))):
                raise ValueError(f'{name}: nonfinite RGB')
            return rgb

        native = render(args.exe)
        checked = render(args.exe, [args.valgrind, '--tool=memcheck', '--error-exitcode=86',
                                    '--track-origins=yes', '--leak-check=no',
                                    '--max-stackframe=8388608', '--log-file=memcheck.log'])
        log = Path(tmp, 'memcheck.log').read_text(errors='replace')
        if 'ERROR SUMMARY: 0 errors' not in log or native != checked:
            raise RuntimeError(f'{name}: incomplete check or Memcheck changed RGB')
        result = 'PASS'
        if args.regular:
            regular = render(args.regular)
            before = struct.iter_unpack('<I', native)
            after = struct.iter_unpack('<I', regular)
            count = sum(a != b for a, b in zip(before, after))
            result += f'; {count} channels differ bitwise vs regular build'
        print(f'{name}: {result}', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('exe', type=Path)
    parser.add_argument('--regular', type=Path, help='also report ISA/build differences')
    parser.add_argument('--valgrind', default='valgrind')
    parser.add_argument('--timeout', default=180, type=int)
    args = parser.parse_args()
    args.exe = args.exe.resolve(strict=True)
    if args.regular:
        args.regular = args.regular.resolve(strict=True)
    for case in cases():
        check(args, *case)


if __name__ == '__main__':
    main()
