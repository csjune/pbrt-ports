#!/usr/bin/env python3
"""BDPT and MLT regressions: portal density, endpoints and per-state splats."""

import argparse
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


SCENE = '''LookAt {eye} 0 1 0
Camera "perspective" "float fov" 50
Sampler "independent" "integer pixelsamples" {spp}
Integrator "bdpt" "integer maxdepth" {depth}
Film "rgb" "bool savefp16" false "integer xresolution" 20 "integer yresolution" 16
WorldBegin
LightSource "infinite" "string filename" "white.pfm" "point3 portal" [{portal}]
{geometry}
'''
FLOOR = SCENE.format(eye='0 1 2  0 -0.5 0', spp=512, depth=1,
                     portal='-0.5 0 -3  0.5 0 -3  0.5 1 -3  -0.5 1 -3',
                     geometry='''Material "diffuse" "rgb reflectance" [0.7 0.7 0.7]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
    "point3 P" [-2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2]''')


def camera_only(z):
    # Keep the scene bounds nonempty with a sphere outside the field of view.
    return SCENE.format(eye='0 0 0  0 0 -1', spp=4, depth=0,
                        portal=f'-1 -1 {z}  1 -1 {z}  1 1 {z}  -1 1 {z}',
                        geometry='Translate 0 5 0\nShape "sphere" "float radius" 0.25')


def render(exe, root, scene, seed=0):
    src, dst = root / 'portal.pbrt', root / 'result.pfm'
    src.write_text(scene, encoding='ascii')
    dst.unlink(missing_ok=True)
    subprocess.run([exe, '--nthreads', '1', '--seed', str(seed), '--outfile', dst, src],
                   cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=60)
    magic, size, scale, data = dst.read_bytes().split(b'\n', 3)
    if magic != b'PF' or size.split() != [b'20', b'16'] or float(scale) != -1:
        raise ValueError(f'Unexpected PFM header: {magic!r}, {size!r}, {scale!r}')
    rgb = struct.unpack('<960f', data)
    if not all(map(math.isfinite, rgb)):
        raise ValueError(f'Non-finite portal rendering at seed {seed}')
    return rgb


def check_aperture(exe, root):
    # Look straight down at an opaque floor. Light above the floor can
    # reach its top. A lower window cannot illuminate that face, and a
    # receiver on the far side of the opening cannot receive its emission.
    template = SCENE.replace('LookAt {eye} 0 1 0', 'LookAt {eye} 0 0 1')
    floor = FLOOR[FLOOR.index('Material'):]
    for name, bottom, z in [('below', -2, -3), ('before', -2, 3), ('above', 1, -3)]:
        top = bottom + 1
        portal = (f'-0.5 {bottom} {z}  0.5 {bottom} {z}  '
                  f'0.5 {top} {z}  -0.5 {top} {z}')
        scene = template.format(eye='0 1 0 0 0 0', spp=256, depth=1, portal=portal, geometry=floor)
        for integrator in ('path', 'bdpt', 'lightpath'):
            text = scene.replace('Integrator "bdpt"', f'Integrator "{integrator}"')
            rgb = render(exe, root, text)
            if name == 'above':
                if math.fsum(rgb) <= 0:
                    raise AssertionError(f'{integrator}: no light through the upper portal')
            elif any(rgb):
                raise AssertionError(f'{integrator}: portal leak ({name}), peak {max(map(abs, rgb))}')


def check_mlt(exe, root, fp64=False, *, legacy_mlt=False):
    # Both integrators use the BDPT subpath generators. Compare the first
    # four PFM rows, not just the total: an extra selector changes the light
    # stream even when the mean of the whole framebuffer barely moves.
    scene = FLOOR.replace('"bdpt"', '"mlt" "integer bootstrapsamples" 10000 '
                          '"integer chains" 50 "integer mutationsperpixel" 128')
    scene = scene.replace('"pixelsamples" 512', '"pixelsamples" 128')
    # v4 CPU, the same seeds, 128 mutations per pixel. Repeated current
    # states must be clamped individually, not combined into one splat.
    if legacy_mlt:
        # Older ports still scale t=1 connections by the pixel window.
        values = ((0.0738090607, 0.0340558106, 0.0001566150, 0.0000787067)
                  if fp64 else
                  (0.0788041747, 0.0417509327, 0.00016634386, 0.00009418474))
    else:
        # v4 CPU with the full-map emission proposal, aperture support and
        # Gaussian filter border. Check both unclamped and clamped splats.
        values = ((0.0061781308539175395, 0.002929434325718224,
                   1.2599856365535873e-05, 6.282269356816528e-06)
                  if fp64 else
                  (0.00661002940459758, 0.003394917894911487,
                   1.3539095973950335e-05, 7.323392548563845e-06))
    cases = [('', *values[:2]), ('"float maxcomponentvalue" 0.2', *values[2:])]
    for setting, total, band in cases:
        test = scene.replace('Film "rgb"', f'Film "rgb" {setting}')
        samples = [render(exe, root, test, seed) for seed in range(4)]
        for count, expected in [(960, total), (4 * 20 * 3, band)]:
            actual = math.fsum(math.fsum(row[:count]) for row in samples) / (4 * count)
            if not math.isclose(actual, expected, rel_tol=0.04):
                raise AssertionError(f'Portal MLT {setting} ({count} values): {actual} vs {expected}')
    mode = 'FP64' if fp64 else 'FP32'
    print(f'PASS: portal MLT ({mode}) streams and clamped per-state splats: {exe}')


def check(exe, root, fp64=False, *, legacy_mlt=False):
    (root / 'white.pfm').write_bytes(b'PF\n32 32\n-1.0\n' + struct.pack('<f', 1) * (32 * 32 * 3))
    check_aperture(exe, root)
    # Average four seeds to limit the effect of noisy individual splats.
    means = [math.fsum(render(exe, root, FLOOR, seed)) / 960 for seed in range(4)]
    mean = math.fsum(means) / len(means)
    # v4 CPU, independent 512 spp, emission gated at the aperture.
    reference = 0.006187410096104757 if fp64 else 0.006198140037470956
    if not math.isclose(mean, reference, rel_tol=0.04):
        raise AssertionError(f'Portal MIS: mean {mean} vs {reference}, seeds {means}')
    # Vertex::Le uses ray(1). Every escaped endpoint is beyond the near
    # portal, but the far portal must still let the environment through.
    if any(render(exe, root, camera_only(-0.5))):
        raise AssertionError('The escaped endpoint is behind the portal')
    if math.fsum(render(exe, root, camera_only(-2))) <= 0:
        raise AssertionError('The far portal should be visible')
    mode = 'FP64' if fp64 else 'FP32'
    print(f'PASS: portal BDPT ({mode}) mean RGB {mean:.8f} and escaped endpoints: {exe}')
    check_mlt(exe, root, fp64=fp64, legacy_mlt=legacy_mlt)


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--fp64', action='store_true', help='Use v4 FP64 (PBRT_FLOAT_AS_DOUBLE) reference baselines')
    ap.add_argument('--legacy-mlt', action='store_true',
                    help='Use the previous portal baseline for ports without the sample-area correction')
    ap.add_argument('renderers', nargs='+', metavar='RENDERER')
    args = ap.parse_args()
    for name in args.renderers:
        with tempfile.TemporaryDirectory() as tmp:
            check(Path(name).resolve(), Path(tmp), fp64=args.fp64, legacy_mlt=args.legacy_mlt)
