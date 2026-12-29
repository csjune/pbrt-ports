#!/usr/bin/env python3
"""Strict, opt-in CPU image comparisons for unresolved path differences.

This is a first-divergence alarm, not a statistical test of energy bias.
No expected-failure list: every excess over the diagnostic tolerance fails.
Use --scenes only with a local copy of the optional pbrt-v4-scenes assets.
"""

import argparse
import math
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import unittest

from check_sppm import SCENE as PHOTON_ROOM, render
from parity_cases import audit_cases, room


# SPPM grid configs (docs/V4_PARITY_TESTS.md): width, height, passes, photons/pass, initial radius.
GRIDS = [(24, 16, 64, 1536, 1), (8, 6, 16, 2048, 1), (8, 5, 16, 2048, .04),
         (6, 4, 16, 1024, 2), (4, 3, 16, 1024, 2), (3, 3, 16, 1024, 1),
         (3, 2, 16, 1024, 1), (2, 2, 16, 1024, 1)]
MIX = '''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
LookAt 0 0 -3  0 0 0  0 1 0
Camera "perspective" "float fov" 36
Sampler "sobol" "integer pixelsamples" 8
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "infinite" "rgb L" [0.9 0.9 0.9]
MakeNamedMaterial "a" "string type" "diffuse" "rgb reflectance" [0.1 0.1 0.1]
MakeNamedMaterial "b" "string type" "diffuse" "rgb reflectance" [0.9 0.9 0.9]
Material "mix" "string materials" ["a" "b"] "float amount" 0.375
Shape "trianglemesh" "point3 P" [-4 -4 0  4 -4 0  4 4 0  -4 4 0] "integer indices" [0 2 1 0 3 2]
'''


def controls():
    scenes, _ = audit_cases()
    # The convergence experiment varies both global and sampler seed.
    texts = {name: scenes[name].text.replace(' "integer seed" 11', '') for name in
             ('glasspath', 'glassvolpath', 'cc', 'cd', 'ccmd', 'cdmd', 'paddedsobolnone',
              'tabvolpatha', 'tabvolpathb', 'bdpt', 'bdptreg', 'mlt', 'mltreg')}
    texts['ag'] = room('Material "conductor" "spectrum eta" "metal-Ag-eta" '
                       '"spectrum k" "metal-Ag-k" "float roughness" 0.24')
    for name in ('cc', 'glasspath'):
        front = texts[name].replace('0 1.6 -5  0 0.95 0.5', '0.5 0.8 -5  0.5 0.8 0.3')
        texts[name + '_front'] = front
        texts[name + '_direct'] = front.replace('"integer maxdepth" 6', '"integer maxdepth" 1')
    texts['cc_flat'] = texts['cc_front'].replace('"sphere" "float radius" 0.8',
        '"trianglemesh" "point3 P" [-1 -1 0 -1 1 0 1 1 0 1 -1 0] "integer indices" [0 1 2 0 2 3]')
    for name, kind in [('grid', 'uniformgrid'), ('homogeneous', 'homogeneous')]:
        extra = (' "integer nx" 2 "integer ny" 2 "integer nz" 2 "float density" [1 0.2 0.5 0.3 0.2 0.7 1.0 0.9]'
                 ' "point3 p0" [-5 -1 -6] "point3 p1" [5 5 3]' if name == 'grid' else '')
        interface = 'MediumInterface "fog" "fog"\n'
        fog = (f'MakeNamedMedium "fog" "string type" "{kind}" "rgb sigma_s" [0.10 0.15 0.2] '
               '"rgb sigma_a" [0.15 0.10 0.05]' + extra + '\n' + interface)
        text = scenes['volpath'].text.replace('Camera ', fog + 'Camera ')
        texts[name] = text.replace('WorldBegin\n', 'WorldBegin\n' + interface)
    # A second segment can enter a different majorant cell if the grid ray's
    # origin + t * direction is rounded as a single operation. Keep the room,
    # surfaces and all lights identical to the depth-six control.
    texts['grid_two'] = texts['grid'].replace('"integer maxdepth" 6', '"integer maxdepth" 2')
    # Remove the area light and isolate the first medium vertex. A one-ULP
    # change in its location can completely change the shadow-ray RNG.
    fog = texts['homogeneous'].replace('"integer maxdepth" 6', '"integer maxdepth" 1')
    point = 'LightSource "point" "point3 from" [-0.5 4 0] "rgb I" [22 21 20]\n'
    first = fog.split('LightSource', 1)[0] + point
    texts['fog_point'] = first
    texts['fog_neutral'] = first.replace('0.10 0.15 0.2', '0.15 0.15 0.15').replace(
        '0.15 0.10 0.05', '0.10 0.10 0.10')
    # The first ray starts at zero in camera-world space. Only later events
    # exercise the rounding of origin + t * direction before shadow hashing.
    for name in ('fog_point', 'fog_neutral'):
        texts[name + '_two'] = texts[name].replace('"integer maxdepth" 1', '"integer maxdepth" 2')
    # With no scattering we need a surface receiver to get a non-black image.
    receiver = first + 'Material "diffuse"' + fog.split('Material "diffuse"', 1)[1]
    # Separate multiple scattering, surface bounces, and finite-emitter
    # visibility. None of these controls changes the material coefficients.
    texts['fog_point_six'] = first.replace('"integer maxdepth" 1', '"integer maxdepth" 6')
    texts['fog_surface'] = receiver.replace('"integer maxdepth" 1', '"integer maxdepth" 2')
    texts['fog_area'] = fog.replace('LightSource "infinite" "rgb L" [0.14 0.18 0.24]', '')
    # One triangle removes discrete light selection. Both controls exclude
    # receivers so only the first medium-to-emitter segment is tested.
    pair = texts['fog_area'].split('Material "diffuse"', 1)[0]
    texts['fog_tri_pair'] = pair
    texts['fog_tri_single'] = pair.replace('  -2 4 1]', ']').replace('[0 1 2  0 2 3]', '[0 1 2]')
    grid = texts['grid'].replace('"integer maxdepth" 6', '"integer maxdepth" 1')
    texts['grid_point'] = grid.split('LightSource', 1)[0] + point
    texts['fog_absorption'] = receiver.replace('0.10 0.15 0.2', '0 0 0')
    texts['fog_clear'] = texts['fog_absorption'].replace('0.15 0.10 0.05', '0 0 0')
    # A patch emitter is a separate branch from per-triangle emitters.
    texts['patch'] = room().replace('"trianglemesh" "point3 P" [-2 4', '"bilinearmesh" "point3 P" [-2 4').replace(
        '"integer indices" [0 1 2  0 2 3]', '"integer indices" [0 1 3 2]')
    # Separate sampling the emitter from sampling *at* an emissive hit.
    # The latter must use the BSDF-side origin, not the rounded hit point.
    flat_room = texts['patch'].split('AttributeBegin\n    Material', 1)[0].replace(
        'LightSource "infinite" "rgb L" [0.14 0.18 0.24]', '')
    for depth in (1, 2):
        texts[f'patch_depth{depth}'] = flat_room.replace('"integer maxdepth" 6', f'"integer maxdepth" {depth}')
    texts['patch_volume'] = texts['patch_depth2'].replace('Integrator "path"', 'Integrator "volpath"')
    texts['patch_warped'] = texts['patch'].replace('1 4 1  -2 4 1', '1 4.9 1  -2 4 1')
    return texts


def flat_receivers(inputs):
    # Isolate triangle shear before the shadow-ray hash. Neither the curved
    # receiver nor a second bounce should participate in this comparison.
    point = inputs['fog_surface'].replace('"integer maxdepth" 2', '"integer maxdepth" 1')
    return {'fog_flat_point': point.rsplit('AttributeBegin', 1)[0],
            'fog_flat_area': inputs['fog_area'].rsplit('AttributeBegin', 1)[0]}


def grid_room(w, h, passes, count, radius):
    scene = PHOTON_ROOM.format(iterations=passes, photons=count, radius=radius)
    return scene.replace('xresolution" 24', f'xresolution" {w}').replace('yresolution" 16', f'yresolution" {h}')


def average(frames):
    return tuple(math.fsum(group) / len(frames) for group in zip(*frames, strict=True))


def asset_scene(root, source, w, h, spp):
    # Keep relative Includes, textures and geometry valid without writing to
    # the user's scene directory. Only the temporary root file is edited.
    if source.stem == 'pavilion-night':
        # geometry.pbrt references ../landscape/textures, even when the
        # referenced object does not end up in a visible camera path.
        landscape = (source.parent.parent / 'landscape').resolve(strict=True)
        (root.parent / 'landscape').symlink_to(landscape, target_is_directory=True)
    for child in source.parent.iterdir():
        if child.name not in ('scene.pbrt', 'out.pfm'):
            (root / child.name).symlink_to(child.resolve())
    text = source.read_text(encoding='utf-8')
    for key, value in [('xresolution', w), ('yresolution', h)]:
        text, n = re.subn(f'"integer {key}"' + r'\s*(?:\[\s*\d+\s*\]|\d+)', f'"integer {key}" {value}', text)
        if n != 1:
            raise ValueError(f'expected one {key} in {source}')
    text = text.replace('Film "rgb"', 'Film "rgb" "bool savefp16" false')
    if source.stem == 'bunny-cloud':
        text = text.replace('"integer maxdepth" 50', '"integer maxdepth" 8')
    if '"integer pixelsamples"' in text:
        return re.sub(r'"integer pixelsamples"\s*(?:\[\s*\d+\s*\]|\d+)', f'"integer pixelsamples" {spp}', text)
    return text.replace('Sampler "halton"', f'Sampler "halton" "integer pixelsamples" {spp}')


# The diagnostic "function" integrator emits an error curve instead of an
# image. The sample counts reported with skipbad=true depend on the sampler.
FUNCTIONS = {
    'step': ('"stratified" "integer xsamples" 4 "integer ysamples" 4', (1, 4, 9, 16)),
    'diagonal': ('"halton" "integer pixelsamples" 36 "string randomization" "owen"', (1, 6, 36)),
    'disk': ('"paddedsobol" "integer pixelsamples" 32 "string randomization" "permutedigits"',
             (1, 2, 4, 8, 16, 32)),
    'checkerboard': ('"paddedsobol" "integer pixelsamples" 32 "string randomization" "fastowen"',
                     (1, 2, 4, 8, 16, 32)),
    'rotatedcheckerboard': ('"pmj02bn" "integer pixelsamples" 16', tuple(range(1, 17))),
    'gaussian': ('"independent" "integer pixelsamples" 16', tuple(range(1, 17))),
}


def parse_mse(name, text):
    rows = [(int(i), float(e)) for i, e in map(str.split, text.splitlines())]
    if tuple(i for i, _ in rows) != FUNCTIONS[name][1]:
        raise ValueError(f'{name}: wrong sample counts')
    values = tuple(e for _, e in rows)
    if not all(math.isfinite(v) and v >= 0 for v in values) or not any(values):
        raise ValueError(f'{name}: invalid mean squared error')
    # The step is 2 on half the domain, 0 elsewhere. A single sample is
    # always one unit off. Even square grids have equal counts on each side.
    if name == 'step' and (values[0], values[1], values[3]) != (1, 0, 0):
        raise ValueError('step: incorrect stratified estimate')
    return values


def function_errors(exe, name, seed, threads):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        scene = root / 'scene.pbrt'
        scene.write_text(f'''Film "rgb" "integer xresolution" 19 "integer yresolution" 11
Sampler {FUNCTIONS[name][0]}
Integrator "function" "string function" "{name}"
WorldBegin
''', encoding='ascii')
        cmd = ['dotnet', exe] if exe.suffix.lower() == '.dll' else [exe]
        subprocess.run([*cmd, '--quiet', '--nthreads', str(threads), '--seed', str(seed),
                        '--outfile', 'mse.txt', scene], cwd=root, check=True,
                       stdout=subprocess.DEVNULL, timeout=60)
        return parse_mse(name, (root / 'mse.txt').read_text(encoding='ascii'))


def suite(args):
    tests = unittest.TestSuite()
    inputs = controls()
    inputs.update(flat_receivers(inputs))

    class Paths(unittest.TestCase):
        def compare_function(self, name):
            for seed in range(args.seeds):
                with self.subTest(function=name, seed=seed):
                    expected = function_errors(args.reference, name, seed, 1)
                    self.assertEqual(expected, function_errors(args.renderer, name, seed, 1))
                    for exe in (args.reference, args.renderer):
                        self.assertEqual(expected, function_errors(exe, name, seed, 4), str(exe))

        def compare(self, name, text, w, h, source=None, repeat=False):
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                if source:
                    root = root / source.parent.name
                    root.mkdir()
                    text = asset_scene(root, source, w, h, 128)
                (root / 'scene.pbrt').write_text(text, encoding='utf-8')

                def pixels(binary, seed):
                    # render validates the dimensions, PFM encoding and finite RGB values.
                    return render(binary, root, args.threads, w, h, seed=seed, timeout=300 if source else 60)

                def frame(binary, seed):
                    return struct.unpack(f'<{w*h*3}f', pixels(binary, seed))

                if getattr(args, 'exact', False):
                    # Averages can hide a swapped sample stream. Compare the decoded
                    # FP32 payload per seed, including the sign of zero, not metadata.
                    first = args.renderer if repeat else args.reference
                    for seed in range(args.seeds):
                        a = pixels(first, seed)
                        b = pixels(args.renderer, seed)
                        if a != b:
                            changed = sum(a[i:i+12] != b[i:i+12] for i in range(0, len(a), 12))
                            self.fail(f'{name}: seed {seed}: {changed}/{w*h} pixels differ in RGB bits')
                    return
                if repeat:
                    # Replay is independent of the comparison with v4.
                    a = frame(args.renderer, 0)
                    b = frame(args.renderer, 0)
                    self.assertEqual(sum(x != y for x, y in zip(a, b)), 0, name)
                    return
                ref = average([frame(args.reference, i) for i in range(args.seeds)])
                out = average([frame(args.renderer, i) for i in range(args.seeds)])
                self.assertTrue(all(map(math.isfinite, out)), f'{name}: non-finite output')
                mae = math.fsum(abs(x - y) for x, y in zip(out, ref)) / len(ref)
                delta = 100 * (math.fsum(out) / math.fsum(ref) - 1)
                print(f'{name}: MAE {mae:.9g} mean RGB {delta:+.6f}%', flush=True)
                max_rel_mean = getattr(args, 'max_rel_mean', None)
                if max_rel_mean is not None:
                    self.assertLessEqual(abs(delta), max_rel_mean,
                                         f'{name}: mean RGB energy delta {delta:+.4f}% exceeds ±{max_rel_mean}%')
                else:
                    self.assertLessEqual(mae, 1e-5, f'{name}: path parity, not an energy-bias test')

    def add(name, text, w=24, h=16, source=None, repeat=False):
        if args.case and name not in args.case:
            return
        method = 'test_' + name
        setattr(Paths, method, lambda self: self.compare(name, text, w, h, source, repeat))
        tests.addTest(Paths(method))

    for name, text in inputs.items():
        add(name, text.replace('"integer pixelsamples" 8', f'"integer pixelsamples" {args.spp}'))
    for grid in GRIDS:
        w, h = grid[:2]
        add(f'sppm_{w}x{h}', grid_room(*grid), w, h)
    if getattr(args, 'compare_mix', False) or 'mix' in args.case:
        add('mix', MIX)
    for name in FUNCTIONS:
        case = f'function_{name}'
        if case in args.case or (not args.case and getattr(args, 'compare_functions', False)):
            method = 'test_' + case
            setattr(Paths, method, lambda self, name=name: self.compare_function(name))
            tests.addTest(Paths(method))
    add('mix_repeat', MIX, repeat=True)
    add('bdpt_repeat', inputs['bdpt'], repeat=True)
    if args.scenes:
        night = args.scenes / 'barcelona-pavilion/pavilion-night.pbrt'
        add('night', None, 160, 85, night)
        add('night_repeat', None, 160, 85, night, repeat=True)
        add('nanovdb', None, 24, 16, args.scenes / 'bunny-cloud/bunny-cloud.pbrt')
    missing = set(args.case) - {test.id().rsplit('.test_', 1)[1] for test in tests}
    if missing:
        raise ValueError(f'unknown cases or missing --scenes: {sorted(missing)}')
    return tests


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('reference', type=Path)
    parser.add_argument('--case', action='append', default=[])
    parser.add_argument('--spp', type=int, default=32, help='small surfaces only; not SPPM, MLT or external scenes')
    parser.add_argument('--seeds', type=int, default=1)
    parser.add_argument('--threads', type=int, default=1)
    parser.add_argument('--compare-mix', action='store_true',
                        help='Compare mixed materials directly for references with stable name keys')
    parser.add_argument('--compare-functions', action='store_true',
                        help='Check all six function integrator error curves at one and four threads')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--exact', action='store_true',
                      help='Require identical FP32 PFM RGB bits for each seed, without averaging')
    mode.add_argument('--max-rel-mean', type=float, default=None,
                      help='Check mean RGB energy bias within +/-PCT%% instead of strict 1e-5 per-pixel MAE')
    parser.add_argument('--scenes', type=Path)
    args = parser.parse_args()
    args.renderer = args.renderer.resolve(strict=True)
    args.reference = args.reference.resolve(strict=True)
    if args.renderer.samefile(args.reference) or min(args.seeds, args.spp, args.threads) < 1:
        parser.error('supply distinct executables and positive sample, seed and thread counts')
    if args.max_rel_mean is not None and args.max_rel_mean <= 0:
        parser.error('--max-rel-mean must be positive')
    raise SystemExit(not unittest.TextTestRunner(verbosity=2).run(suite(args)).wasSuccessful())
