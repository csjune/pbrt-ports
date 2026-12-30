#!/usr/bin/env python3
"""Check reverse camera paths against forward transport and a matching reference build."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import math
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from check_film_cli import check_camera_errors
from check_render_parity import difference
from check_sppm import render


# A symmetric biconvex singlet and a 16 mm stop. Distances are in millimeters.
LENS = '''50 5 1.5 20
-50 2 1 20
0 45 0 16
'''
CAMERAS = {
    'perspective': '"perspective" "float fov" 53.130102',
    'orthographic': '"orthographic"',
    'finite': '"orthographic" "float lensradius" 0.08 "float focaldistance" 3',
    'equalarea': '"spherical" "string mapping" "equalarea"',
    'equirectangular': '"spherical" "string mapping" "equirectangular"',
    'realistic': '"realistic" "string lensfile" "lens.dat" "float aperturediameter" 16 "float focusdistance" 2',
}
MLT = '"integer chains" 64 "integer bootstrapsamples" 65536 "integer mutationsperpixel" 256'


def endpoints():
    def quad(left, right, half=1, z=1, y=0):
        return (f'Shape "trianglemesh" "point3 P" [{left} {y-half} {z}  {right} {y-half} {z}  '
                f'{right} {y+half} {z}  {left} {y+half} {z}] "integer indices" [0 2 1 0 3 2]')

    ortho = CAMERAS['orthographic']
    # Four columns see a blocker, a null interface, open sky and either
    # sky or a visible emitter. No reflected light can contribute at depth 0.
    sky = ('LightSource "infinite" "rgb L" [1 1 1]\n' + quad(-1, -.5) +
           '\nAttributeBegin\nMaterial "interface"\n' + quad(-.5, 0) + '\nAttributeEnd\n')
    area = 'AreaLightSource "diffuse" "bool twosided" true '
    white = area + '"rgb L" [1 1 1]\n'
    receiver = 'Material "diffuse" "rgb reflectance" [0.5 0.5 0.5]\n' + quad(-1, 1, z=2) + '\n'
    # Constant zero alpha hides the emitter but leaves its illumination intact.
    invisible = white + quad(-1, 1, z=1.75) + ' "float alpha" 0'
    # A nearly transparent, coplanar emitter usually rejects SampleLe. That
    # must not suppress the independent s=1 connection to the point light.
    gated = ('LightSource "point" "rgb I" [1 1 1]\n' + receiver + white +
             quad(3, 5, z=2, y=4) + ' "float alpha" 0.0001')
    return {
        'sky': (ortho, sky, 0),
        'mixed': (ortho, sky + area + '"rgb L" [2 2 2]\n' + quad(.5, 1), 0),
        'shift': ('"perspective" "float fov" 90 "float screenwindow" [0 2 -1 1]',
                  white + quad(0, 2), 0),
        'aperture': ('"perspective" "float fov" 30 "float lensradius" 1 "float focaldistance" 1',
                     white + quad(-.27, .27, .27), 0),
        'hidden': (ortho, invisible, 0),
        'reflected': (ortho, receiver + invisible, 1),
        'rejected': (ortho, gated, 1),
    }


ENDPOINTS = endpoints()


def scene(model, target, mode, crop):
    if model == 'endpoint':
        camera, objects, depth = ENDPOINTS[target]
        mlt = '"integer chains" 64 "integer bootstrapsamples" 65536 "integer mutationsperpixel" 2048'
        return 4, f'''Film "rgb" "bool savefp16" false "integer xresolution" 4 "integer yresolution" 4
PixelFilter "box"
Camera {camera}
Sampler "sobol" "integer pixelsamples" 2048
Integrator "{mode}" "integer maxdepth" {depth} {mlt if mode == 'mlt' else ''}
WorldBegin
{objects}
'''
    spherical = model in ('equalarea', 'equirectangular')
    # In spherical coordinates this places the whole patch at high latitude,
    # off both axes. The two projections occupy different columns of the film.
    look = 'LookAt 0 0 0  0 -1 0  0 0 1' if spherical else ''
    z = 0.75 if spherical else 2
    size = 8 if crop else 16
    bounds = '"integer pixelbounds" [8 16 0 8]' if crop else ''
    pixel_filter = 'PixelFilter "box"'
    depth, mlt = 1, MLT
    if target == 'gaussian':
        # The default Gaussian extends 10 x 10 pixels to a 12 x 12 sample
        # domain. MLT draws over that domain, BDPT and lightpath per pixel.
        size, bounds, pixel_filter = 10, '"integer pixelbounds" [6 16 0 10]', ''
    elif target in ('fractional', 'subpixel'):
        # One pixel entirely inside the emissive triangle. Sample areas
        # 1.875 and 0.375 must both integrate the same constant radiance.
        size, bounds, depth = 1, '"integer pixelbounds" [10 11 5 6]', 0
        rx, ry = (0.625, 0.75) if target == 'fractional' else (0.25, 0.375)
        pixel_filter += f' "float xradius" {rx} "float yradius" {ry}'
        mlt = '"integer chains" 1 "integer bootstrapsamples" 32 "integer mutationsperpixel" 1'

    # A point light on the camera side of a single diffuse patch leaves just
    # two contributing BDPT strategies, (s,t) = (1,2) and (2,1).
    objects = f'''LightSource "point" "point3 from" [0.375 0.1875 {z - .25}] "rgb I" [1 1 1]
Material "diffuse" "rgb reflectance" [0.5 0.5 0.5]
Shape "trianglemesh" "point3 P" [0.0625 0.0625 {z}  0.5625 0.0625 {z}
                                0.5625 0.4375 {z}  0.0625 0.4375 {z}]
    "integer indices" [0 2 1 0 3 2]'''
    if target in ('triangle', 'fractional', 'subpixel'):
        # Using the solid-angle density of SampleLi for points sampled by
        # SampleLe shifts energy toward the far edge of this tilted triangle.
        objects = '''AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "trianglemesh" "point3 P" [0.0625 0.0625 0.5  0.9375 0.0625 2  0.0625 0.8125 2]
    "integer indices" [0 2 1]'''
    return size, f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 16 {bounds}
{pixel_filter}
{look}
Camera {CAMERAS[model]}
Sampler "sobol" "integer pixelsamples" 256
Integrator "{mode}" "integer maxdepth" {depth} {mlt if mode == 'mlt' else ''}
WorldBegin
{objects}
'''


def signal(model, frame, crop):
    if model == 'endpoint':
        return [sum(rgb) for rgb in struct.iter_unpack('<3f', frame)]
    # PFM rows run from bottom to top. All contributions lie in the upper
    # right quadrant. A box filter keeps dark pixels exactly black.
    lo = 12 if model == 'equirectangular' else 8
    hi = 12 if model == 'equalarea' else 16
    values = []
    for i, rgb in enumerate(struct.iter_unpack('<3f', frame)):
        if not crop and (i // 16 < 8 or not lo <= i % 16 < hi) and any(rgb):
            raise ValueError(f'Unexpected light at ({i % 16}, {15 - i // 16})')
        if crop or (i // 16 >= 8 and i % 16 >= 8):
            values.append(sum(rgb))
    return values


def compare(forward, actual, mode):
    # Test both the total flux and its distribution. Moving splats to a
    # different pixel can preserve the total. MLT samples are correlated.
    ref, total = math.fsum(forward), math.fsum(actual)
    if len(forward) != len(actual):
        raise ValueError('Different crop sizes')
    if not (ref > 0 and total > 0):
        raise ValueError('Expected a lit target')
    energy = abs(total / ref - 1)
    spatial = math.fsum(abs(a / ref - b / total) for a, b in zip(forward, actual, strict=True))
    # With the fixed samples, FP32 and FP64 give maxima of 2.8% and 13.7%
    # for MLT, 0.4% and 3.9% otherwise. Losing light paths when the initial
    # camera ray is vignetted costs about 8.6% of the singlet's signal.
    energy_limit, spatial_limit = (0.05, 0.20) if mode == 'mlt' else (0.02, 0.08)
    if len(forward) == 1:
        energy_limit = 1e-5  # Uniform emitter, no sampling variance.
    if energy > energy_limit or spatial > spatial_limit:
        raise ValueError(f'Energy error {energy:.2%}, normalized image L1 error {spatial:.2%}')


def check_projection(controls):
    # At z=2 the perspective and parallel cameras both cover [-1,1]^2.
    # The finite lens projects the patch onto the z=3 focus plane. For
    # spherical cameras integrate the point-light irradiance over the patch
    # against d(omega)/(4 pi) or d(omega)/(2 pi^2 sin(theta)), respectively.
    # These use 512 x 512 midpoint quadrature. For the singlet, integrating
    # two million independent patch / front surface point pairs through the
    # lens gives 0.2861 +/- 0.0002 (one standard error).
    ref = math.fsum(controls['perspective', 'patch'])
    ratios = {'orthographic': 1, 'finite': (3 / 2) ** 2,
              'equalarea': 0.37290168, 'equirectangular': 0.54838283, 'realistic': 0.2861}
    for model, expected in ratios.items():
        actual = math.fsum(controls[model, 'patch']) / ref
        if abs(actual / expected - 1) > 0.01:
            raise ValueError(f'{model} projected energy ratio {actual}, expected {expected}')


def cases():
    for model in CAMERAS:
        # The reflected and directly visible lights exercise separate splats.
        yield model, 'patch', 'path', False
        yield model, 'patch', 'lightpath', False
        if model != 'perspective':
            yield model, 'patch', 'bdpt', False
            yield model, 'patch', 'mlt', False
        if model in ('perspective', 'orthographic'):
            yield model, 'patch', 'lightpath', True
            yield model, 'triangle', 'path', False
            yield model, 'triangle', 'lightpath', False
            yield model, 'triangle', 'lightpath', True
    for mode in ('path', 'lightpath', 'bdpt', 'mlt'):
        yield 'orthographic', 'gaussian', mode, True
    for target in ('fractional', 'subpixel'):
        for mode in ('path', 'mlt'):
            yield 'orthographic', target, mode, True
    for target in ENDPOINTS:
        modes = ('path', 'bdpt', 'mlt') if target == 'rejected' else ('path', 'lightpath')
        for mode in modes:
            yield 'endpoint', target, mode, False


def check_mlt_budget(exe, root):
    # The direct one-pixel emitter is valid at depth zero. Invalid budgets
    # must stop at the Integrator directive before opening the output file.
    src, dst = root / 'scene.pbrt', root / 'out.pfm'
    _, valid = scene('orthographic', 'fractional', 'mlt', True)
    line = next(i for i, text in enumerate(valid.splitlines(), 1)
                if text.startswith('Integrator '))
    for name, good in (('chains', 1), ('bootstrapsamples', 32),
                       ('mutationsperpixel', 1), ('maxdepth', 0)):
        for value in ((-1,) if name == 'maxdepth' else (0, -1)):
            source = valid.replace(f'"integer {name}" {good}', f'"integer {name}" {value}')
            src.write_text(source, encoding='ascii')
            dst.write_bytes(b'unchanged')
            result = subprocess.run([exe, '--nthreads', '1', '--outfile', dst, src],
                                    cwd=root, capture_output=True, timeout=30)
            if (result.returncode <= 0 or dst.read_bytes() != b'unchanged' or
                    f'scene.pbrt:{line}:'.encode() not in result.stderr or
                    f'MLT {name} must be'.encode() not in result.stderr):
                raise ValueError(f'{exe} MLT {name}={value}: expected a scene error without '
                                 f'writing the image, got {result.returncode}, {result.stderr[:256]!r}')


def run(exe):
    frames, controls = {}, {}
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / 'lens.dat').write_text(LENS, encoding='ascii')
        for model, target, mode, crop in cases():
            name = f'{model}/{target}/{mode}' + ('/crop' if crop else '')
            size, text = scene(model, target, mode, crop)
            (root / 'scene.pbrt').write_text(text, encoding='ascii')
            try:
                data = render(exe, root, 1, size, size, seed=7,
                              allow_black=target == 'hidden',
                              timeout=180 if model == 'realistic' else 60,
                              flags=('--quiet', '--disable-wavelength-jitter'))
                image = signal(model, data, crop)
                if target == 'hidden':
                    if any(data):
                        raise ValueError('An invisible area light is directly visible')
                elif mode == 'path':
                    if target in ('sky', 'mixed', 'shift', 'aperture'):
                        white = image[2]
                        row = [white] * 4
                        if target in ('sky', 'mixed'):
                            row = [0, white, white, 2 * white if target == 'mixed' else white]
                        compare(row * 4, image, mode)
                    controls[model, target] = image
                else:
                    compare(controls[model, target], image, mode)
                frames[name] = data, size
            except (ValueError, subprocess.SubprocessError) as err:
                raise ValueError(f'{exe} {name}: {err}') from err
        check_mlt_budget(exe, root)
    check_projection(controls)
    return frames


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('--reference', type=Path)
    parser.add_argument('--check-camera-errors', action='store_true',
                        help='Check parser failures only when no --reference is given')
    args = parser.parse_args()
    if args.check_camera_errors:
        with TemporaryDirectory() as tmp:
            check_camera_errors(args.renderer.resolve(), Path(tmp))
        print('PASS: camera shutter, lens and animated transform errors')
        if not args.reference:
            return
    if not args.reference:
        parser.error('--reference is required for frame comparisons')
    if args.reference.samefile(args.renderer):
        parser.error('the reference must be a separate executable')
    # One thread per renderer keeps splat ordering deterministic.
    with ThreadPoolExecutor(max_workers=2) as pool:
        ref, actual = pool.map(run, (args.reference.resolve(), args.renderer.resolve()))
    for name, (expected, size) in ref.items():
        diff = difference(expected, actual[name][0], size, size)
        if diff:
            raise ValueError(f'{name}: {diff}')
    print(f'PASS: {len(ref)} camera frames (exact RGB), forward transport, crops and MLT budgets')


if __name__ == '__main__':
    main()
