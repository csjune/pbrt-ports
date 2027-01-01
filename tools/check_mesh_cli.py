#!/usr/bin/env python3
"""Check mesh compaction, bilinear sampling maps and decoded RGB in CI."""

import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

from check_sppm import decode_pfm


SCENE = Path(__file__).resolve().parents[1] / 'll/tests/data/compact-meshes.pbrt'
ON, OFF = '--compact-meshes', '--no-compact-meshes'


def check_patch_images(command, root):
    scene = root / 'patch.pbrt'
    image = root / 'patch.pfm'
    base = '''Film "rgb" "integer xresolution" 2 "integer yresolution" 2
Camera "perspective"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "bilinearmesh" "point3 P" [-5 -5 2  5 -5 2  -5 5 2  5 5 2]
    "integer indices" [0 1 2 3]
'''
    (root / 'broken.pfm').write_bytes(b'invalid PFM\n')

    def run(params):
        image.unlink(missing_ok=True)
        scene.write_text(base + params + '\n', encoding='ascii')
        return subprocess.run([*command, '--nthreads', '1', '--outfile', image, scene],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              encoding='utf-8', errors='replace', timeout=30)

    for name in ('missing.pfm', 'broken.pfm'):
        result = run(f'    "string emissionfilename" "{name}"')
        if result.returncode <= 0 or image.exists() or name not in result.stdout:
            raise AssertionError(f'{name}: expected a file error and no image, '
                                 f'got exit {result.returncode}\n{result.stdout[-512:]}')

    # Explicit UVs disable the distribution. The missing file must never be opened.
    uv = '    "point2 uv" [0 0  1 0  0 1  1 1]'
    reference = None
    for params in (uv, uv + ' "string emissionfilename" "missing.pfm"'):
        result = run(params)
        if result.returncode or not image.is_file():
            raise AssertionError(f'{params}: expected a successful render\n{result.stdout[-512:]}')
        frame = decode_pfm(image.read_bytes(), 2, 2)
        if reference is not None and frame != reference:
            raise AssertionError('An unused distribution changed the UV-mapped patch')
        reference = frame


def check(command):
    # PFM contains float RGB without variable EXR metadata such as render time.
    with tempfile.TemporaryDirectory() as tmp:
        check_patch_images(command, Path(tmp))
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
