#!/usr/bin/env python3
"""Film EXR metadata and SPPM output checks shared across ports."""

from pathlib import Path
import math
import struct
import subprocess
import sys
import tempfile


SCENE = '''Film "{kind}" "integer xresolution" 16 "integer yresolution" 12
LookAt 0 0 -4 0 0 0 0 1 0
Camera "perspective" "float fov" 38
Sampler "sobol" "integer pixelsamples" 2
Integrator "{integrator}" "integer maxdepth" 3
WorldBegin
LightSource "infinite" "rgb L" [0.5 0.6 0.7]
Material "diffuse" "rgb reflectance" [0.3 0.5 0.8]
Shape "sphere" "float radius" 1
'''


def attributes(image):
    data = image.read_bytes()
    assert struct.unpack_from('<II', data) == (20000630, 2)
    attrs = {}
    offset = 8
    while data[offset]:
        end = data.index(0, offset)
        name = data[offset:end]
        size_at = data.index(0, end + 1) + 1
        size, = struct.unpack_from('<I', data, size_at)
        offset = size_at + 4 + size
        attrs[name] = data[size_at+4:offset]
    return attrs


def check(renderer, tmp):
    scene = tmp / 'in.pbrt'
    expected = b''.join(c + b'\0' + struct.pack('<i4xii', 2, 1, 1)
                        for c in (b'B', b'G', b'R')) + b'\0'
    for kind in ('rgb', 'gbuffer', 'spectral'):
        out = tmp / (kind + '.exr')
        scene.write_text(SCENE.format(kind=kind, integrator='sppm'))
        result = subprocess.run([renderer, '--nthreads', '1', '--outfile', out, scene],
                                capture_output=True, timeout=30)
        if kind == 'spectral':
            assert result.returncode == 1 and not out.exists(), result
            assert b'SPPM does not support spectral film' in result.stderr, result
        else:
            assert result.returncode == 0, result
            assert attributes(out)[b'channels'] == expected, kind

    # Preserve absolute crop coordinates and use the actual illuminant white,
    # not the rounded D65 values commonly used by generic EXR encoders.
    scene.write_text('ColorSpace "rec2020"\n' + SCENE.format(
        kind='rgb', integrator='path').replace('Film "rgb"', 'Film "rgb" "integer pixelbounds" [2 11 1 7]'))
    out = tmp / 'crop.exr'
    subprocess.run([renderer, '--nthreads', '1', '--outfile', out, scene],
                   capture_output=True, timeout=30, check=True)
    attrs = attributes(out)
    assert struct.unpack('<4i', attrs[b'dataWindow']) == (2, 1, 10, 6)
    assert struct.unpack('<4i', attrs[b'displayWindow']) == (0, 0, 15, 11)
    xy = struct.unpack('<8f', attrs[b'chromaticities'])
    ref = (0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.31273, 0.32902)
    assert all(abs(x-y) < 6e-6 for x, y in zip(xy, ref)), xy
    seconds, = struct.unpack('<f', attrs[b'renderTimeSeconds'])
    assert math.isfinite(seconds) and seconds >= 0
    assert struct.unpack('<i', attrs[b'samplesPerPixel']) == (2,)


if __name__ == '__main__':
    if not sys.argv[1:]:
        sys.exit('usage: check_film_cli.py RENDERER [...]')
    for exe in sys.argv[1:]:
        with tempfile.TemporaryDirectory() as root:
            check(Path(exe).resolve(), Path(root))
        print('PASS: SPPM output and RGB EXR metadata:', exe)
