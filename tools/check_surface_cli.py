#!/usr/bin/env python3
"""Check CPU surface path sampling and null-boundary semantics against v4."""

import argparse
from pathlib import Path
import struct
import sys
import tempfile

from check_sppm import render
from check_transport_cli import SCENE


BOUNDARY = '''LookAt 0 0.5 3  0 -0.5 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "sobol" "integer pixelsamples" 64
Integrator "{kind}" "integer maxdepth" {depth}
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "bool savefp16" false
WorldBegin
AttributeBegin
  AreaLightSource "diffuse" "rgb L" [10 10 10]
  Material "diffuse" "rgb reflectance" [0 0 0]
  Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
        "point3 P" [-1.5 2 -1.5  1.5 2 -1.5  1.5 2 1.5  -1.5 2 1.5]
AttributeEnd
AttributeBegin
  Material "interface"
  Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
        "point3 P" [-3 1 -3  3 1 -3  3 1 3  -3 1 3]
AttributeEnd
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
Shape "trianglemesh" "integer indices" [0 2 1 0 3 2]
      "point3 P" [-3 -0.5 -3  3 -0.5 -3  3 -0.5 3  -3 -0.5 3]
'''


# The point light cannot be reached by a BSDF continuation. In v4 its
# contribution through this interface depends on the visibility estimator.
POINT = '''LookAt 0 0 3  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "independent" "integer pixelsamples" 32
Integrator "{kind}" {options}
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "bool savefp16" false
WorldBegin
LightSource "point" "point3 from" [0 0 1.8] "rgb I" [6 6 6]
AttributeBegin
  Material "interface"
  Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
        "point3 P" [-3 -3 0.8  3 -3 0.8  3 3 0.8  -3 3 0.8]
AttributeEnd
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
      "point3 P" [-4 -4 -0.5  4 -4 -0.5  4 4 -0.5  -4 4 -0.5]
'''


def check_point(exe, root, fp64=False):
    # These are CPU v4 results, not an assumption of equal visibility for
    # all integrators. Removing the blocker must make the light visible.
    refs = ([('path', 0), ('simplepath', 0), ('lightpath', 0), ('sppm', 0),
             ('ambientocclusion', 0.1542101), ('volpath', 0.2092495),
             ('bdpt', 0.2094435)]
            if fp64 else
            [('path', 0), ('simplepath', 0), ('lightpath', 0), ('sppm', 0),
             ('ambientocclusion', 0.1583657), ('volpath', 0.2092075),
             ('bdpt', 0.2094829)])
    for kind, green in refs:
        options = '' if kind == 'ambientocclusion' else '"integer maxdepth" 4'
        if kind == 'sppm':
            options += ' "integer photonsperiteration" 4096'
        scene = POINT.format(kind=kind, options=options)
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        values = struct.unpack('<192f', render(exe, root, 1, 8, 8, allow_black=green == 0))
        if green == 0:
            assert not any(values), (kind, 'unexpected point light', max(values))
            clear = scene.split('AttributeBegin')[0] + scene.split('AttributeEnd')[1]
            (root / 'scene.pbrt').write_text(clear, encoding='ascii')
            render(exe, root, 1, 8, 8)
        else:
            mean = sum(values[1::3]) / 64
            assert abs(mean - green) < 0.001, (kind, mean, green)


def check_boundary(exe, root, fp64=False):
    # v4's surface shadow rays stop at an interface. A continuation that
    # crosses it can see Le without MIS. Only SimplePath charges a depth.
    refs = ([('path', 1, 1.2791226), ('simplepath', 1, 0),
             ('simplepath', 2, 1.2791226), ('volpath', 1, 1.2653924)]
            if fp64 else
            [('path', 1, 1.2791367), ('simplepath', 1, 0),
             ('simplepath', 2, 1.2791367), ('volpath', 1, 1.2653282)])
    for kind, depth, expected in refs:
        (root / 'scene.pbrt').write_text(BOUNDARY.format(kind=kind, depth=depth), encoding='ascii')
        raw = render(exe, root, 1, 8, 8, allow_black=expected == 0)
        values = struct.unpack('<192f', raw)
        if expected == 0:
            assert not any(values), (kind, depth, 'unexpected emission')
        else:
            green = sum(values[1::3]) / 64
            assert abs(green - expected) < 0.001, (kind, depth, green, expected)


def check_refracted_texture(exe, root, fp64=False):
    # Normal derivatives on both faces of the ellipsoid change the EWA
    # footprint. A constant backing plane cannot detect missing derivatives.
    scene = '''Film "rgb" "bool savefp16" false "integer xresolution" 32 "integer yresolution" 24
LookAt 0 0 -4 0 0 0 0 1 0
Camera "perspective" "float fov" 29
Sampler "sobol" "integer pixelsamples" 16
Integrator "{kind}" "integer maxdepth" 6
WorldBegin
LightSource "infinite" "rgb L" [0.6 0.65 0.7]
Texture "board" "spectrum" "imagemap" "string filename" "board.pfm"
Material "diffuse" "texture reflectance" "board"
Shape "trianglemesh" "point3 P" [-5 -5 2  -5 5 2  5 5 2  5 -5 2]
    "point2 uv" [0 0  0 2  2 2  2 0] "integer indices" [0 1 2  0 2 3]
Material "dielectric" "float eta" 1.5
Scale 1.25 0.8 1.125
Shape "sphere" "float radius" 0.84
'''
    colors = [struct.pack('<3f', v, v, v) for v in (0.87, 0.12)]
    pixels = b''.join(colors[(x // 3 + y // 5) % 2] for y in range(128) for x in range(128))
    (root / 'board.pfm').write_bytes(b'PF\n128 128\n-1.0\n' + pixels)
    # Compare the central 10x8 patch to CPU v4. VolPath, unlike Path,
    # draws a roulette dimension unconditionally even near unit throughput.
    refs = ([('bdpt', 0.4035639, 0.1508494), ('volpath', 0.4033568, 0.1563393)]
            if fp64 else
            [('bdpt', 0.4035640, 0.1508490), ('volpath', 0.4033571, 0.1563394)])
    for kind, expected_mean, expected_std in refs:
        (root / 'scene.pbrt').write_text(scene.format(kind=kind), encoding='ascii')
        values = struct.unpack('<2304f', render(exe, root, 1, 32, 24))
        center = [sum(values[i:i + 3]) / 3 for y in range(8, 16)
                  for i in range((32 * y + 11) * 3, (32 * y + 21) * 3, 3)]
        mean = sum(center) / len(center)
        std = (sum((v - mean)**2 for v in center) / len(center))**0.5
        assert abs(mean - expected_mean) < 0.0005, (kind, mean, expected_mean)
        assert abs(std - expected_std) < 0.0005, (kind, std, expected_std)


def check_simplepath(exe, root, fp64=False):
    # Fixed Sobol stream. The non-axis-aligned sphere tests folding about
    # the geometric normal, not rotating a local sample into a shading frame.
    diffuse = '"diffuse" "rgb reflectance" [.42 .42 .42]'
    both = '"diffusetransmission" "rgb reflectance" [.4 .4 .4] "rgb transmittance" [.5 .5 .5]'
    transmit = '"diffusetransmission" "rgb reflectance" [0 0 0] "rgb transmittance" [.8 .8 .8]'
    refs = ([
        (True, True, diffuse, 0.38839687), (False, True, diffuse, 0.39433941),
        (False, False, diffuse, 0.38145295), (False, False, both, 0.43011906),
        (False, False, transmit, 0.41150051),
    ] if fp64 else [
        (True, True, diffuse, 0.38839708), (False, True, diffuse, 0.39433974),
        (False, False, diffuse, 0.38145310), (False, False, both, 0.43011935),
        (False, False, transmit, 0.41150062),
    ])
    for bsdf, lights, material, expected in refs:
        options = f'"bool samplebsdf" {str(bsdf).lower()} "bool samplelights" {str(lights).lower()}'
        scene = SCENE.format(sampler='"sobol" "integer pixelsamples" 8', integrator='simplepath',
                             options=options, material='Material ' + material)
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        mean = sum(struct.unpack('<1152f', render(exe, root, 1))) / 1152
        assert abs(mean - expected) < 0.0002, (bsdf, lights, material, mean, expected)


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--fp64', action='store_true', help='Use v4 FP64 (PBRT_FLOAT_AS_DOUBLE) reference baselines')
    ap.add_argument('renderers', nargs='+', metavar='RENDERER')
    args = ap.parse_args()
    mode = 'FP64' if args.fp64 else 'FP32'
    for renderer in args.renderers:
        with tempfile.TemporaryDirectory() as directory:
            exe, root = Path(renderer).resolve(), Path(directory)
            check_refracted_texture(exe, root, fp64=args.fp64)
            check_point(exe, root, fp64=args.fp64)
            check_boundary(exe, root, fp64=args.fp64)
            check_simplepath(exe, root, fp64=args.fp64)
        print(f'{renderer}: surface transport ({mode}) OK')
