"""Checks for the asset-free audit and the optional external scene adapter."""

from argparse import Namespace
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from check_parity_cli import changed
from check_path_parity import asset_scene, controls, flat_receivers, parse_mse, suite
from check_rgb_tables import compare, load
from check_sppm import check_deposits
from parity_cases import audit_cases


def fitted_table_executable(port):
    root = Path(__file__).resolve().parent.parent
    directory = root / port
    if port == 'll':
        directory /= 'apps/rgb2spec_opt'
    name = 'rgb2spec_opt.exe' if os.name == 'nt' else 'rgb2spec_opt'
    key = f'PBRT_{port.upper()}_RGB2SPEC_OPT'
    return key, Path(os.environ.get(key, directory / 'build' / name))


def fitted_table_digest(path, resolution):
    """Hash the decoded table in the shared little-endian binary format."""
    n, values = load(path)
    if n != resolution:
        raise ValueError(f'{path}: expected resolution {resolution}, got {n}')
    if sys.byteorder != 'little':
        values.byteswap()
    return hashlib.sha256(struct.pack('<I', n) + values.tobytes()).hexdigest()


class ParityTests(unittest.TestCase):
    def test_inputs(self):
        scenes, pairs = audit_cases()
        self.assertEqual((157, 87), (len(scenes), len(pairs)))
        self.assertEqual(len(set(scenes.values())), 156)
        for a, b in pairs:
            self.assertNotEqual(scenes[a], scenes[b])
        cases = controls()
        self.assertEqual(len(cases), len(set(cases.values())))
        self.assertIn('Shape "bilinearmesh"', cases['patch'])
        self.assertIn('"integer maxdepth" 1', cases['glasspath_direct'])
        self.assertNotIn('"integer seed"', cases['cc'])

    def test_fog_controls(self):
        cases = controls()
        for name, depth in [('fog_point', 1), ('fog_point_two', 2), ('fog_point_six', 6), ('grid_point', 1)]:
            scene = cases[name]
            self.assertIn(f'"integer maxdepth" {depth}', scene)
            self.assertIn('LightSource "point"', scene)
            self.assertNotIn('Shape ', scene)
            self.assertNotIn('AreaLightSource', scene)
            self.assertIn('"uniformgrid"' if name == 'grid_point' else '"homogeneous"', scene)
        self.assertIn('Shape ', cases['fog_surface'])
        self.assertNotIn('AreaLightSource', cases['fog_surface'])
        self.assertIn('AreaLightSource', cases['fog_area'])
        self.assertNotIn('LightSource "infinite"', cases['fog_area'])

    def test_grid_reentry(self):
        cases = controls()
        self.assertIn('"uniformgrid"', cases['grid_two'])
        self.assertEqual(cases['grid_two'].count('"integer maxdepth" 2'), 1)
        self.assertEqual(cases['grid_two'].replace('"integer maxdepth" 2', '"integer maxdepth" 6'),
                         cases['grid'])

    def test_flat_receivers(self):
        cases = flat_receivers(controls())
        for name, lights in [('fog_flat_point', 0), ('fog_flat_area', 1)]:
            text = cases[name]
            self.assertIn('"integer maxdepth" 1', text)
            self.assertIn('Material "diffuse"', text)
            self.assertNotIn('"sphere"', text)
            self.assertEqual(text.count('Shape "trianglemesh"'), 1 + lights)
            self.assertEqual(text.count('AreaLightSource'), lights)
            self.assertEqual(text.count('LightSource "point"'), 1 - lights)
            self.assertEqual(text.count('AttributeBegin'), text.count('AttributeEnd'))

    def test_fog_triangle_controls(self):
        cases = controls()
        for name, indices in [('fog_tri_single', '0 1 2'), ('fog_tri_pair', '0 1 2  0 2 3')]:
            scene = cases[name]
            self.assertIn('"integer maxdepth" 1', scene)
            self.assertEqual(scene.count('Shape '), 1)
            self.assertIn('AreaLightSource "diffuse"', scene)
            self.assertIn(f'"integer indices" [{indices}]', scene)
            self.assertEqual('  -2 4 1]' in scene, name == 'fog_tri_pair')
            self.assertNotIn('LightSource "infinite"', scene)

    def test_changed_pixels(self):
        self.assertEqual(changed([0.] * 6, [-0., 0., 0., 1., 2., 3.]), 1)
        for a, b in [([], []), ([0], [1]), ([0] * 3, [0] * 6)]:
            with self.assertRaises(ValueError):
                changed(a, b)

    def test_sppm_deposits(self):
        def pixel(v):
            return struct.pack('<3f', v, v, v)

        frame = b''.join(pixel(i) for i in range(24 * 16))
        center = pixel(7 * 24 + 12)
        with tempfile.TemporaryDirectory() as tmp, patch('check_sppm.render') as run:
            root = Path(tmp)
            run.side_effect = [center, pixel(0), pixel(1), pixel(2)]
            check_deposits(Path('port'), root, frame)
            run.side_effect = [pixel(0)]
            with self.assertRaisesRegex(ValueError, 'cropping'):
                check_deposits(Path('port'), root, frame)
            # Deduplicating across an entire path would lose the second bounce.
            run.side_effect = [center, pixel(0), pixel(1), pixel(1)]
            with self.assertRaisesRegex(ValueError, 'mirror bounces'):
                check_deposits(Path('port'), root, frame)

    def test_generated_rgb_tables(self):
        with tempfile.TemporaryDirectory() as base:
            cpp = Path(base) / 'ref.cpp'
            binary = Path(base) / 'test.bin'
            cpp.write_text('namespace pbrt {\nextern const int sRGBToSpectrumTable_Res = 2;\n'
                           'extern const float sRGBToSpectrumTable_Scale[2] = {0, 1, };\n'
                           'extern const float sRGBToSpectrumTable_Data[3][2][2][2][3] = {\n'
                           + '{0, 0, 0}, ' * 24 + '};\n} // namespace pbrt\n')
            ref = load(cpp)
            binary.write_bytes(struct.pack('<I74f', 2, 0, 1, *([0] * 72)))
            self.assertEqual(compare(ref, load(binary)), (0, [0, 0]))
            binary.write_bytes(struct.pack('<I74f', 2, 0, .9, *([0] * 71), .1))
            self.assertEqual(compare(ref, load(binary)), (1, [0, 1]))
            for data in (b'', binary.read_bytes()[:-4],
                         binary.read_bytes()[:-4] + struct.pack('<f', float('nan'))):
                binary.write_bytes(data)
                with self.assertRaises(ValueError):
                    load(binary)

    def test_table_cli_does_not_hide_an_earlier_mismatch(self):
        with tempfile.TemporaryDirectory() as base:
            ref = Path(base) / 'ref.bin'
            other = Path(base) / 'other.bin'
            last = Path(base) / 'last.bin'
            ref.write_bytes(struct.pack('<I74f', 2, 0, 1, *([0] * 72)))
            last.write_bytes(ref.read_bytes())
            other.write_bytes(ref.read_bytes()[:-4] + struct.pack('<f', .1))
            cmd = [sys.executable, Path(__file__).with_name('check_rgb_tables.py'), ref]
            self.assertEqual(subprocess.run(cmd + [last], capture_output=True).returncode, 0)
            result = subprocess.run(cmd + [other, last], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn('coefficients=1', result.stdout)
            self.assertIn('coefficients=0', result.stdout)

    def test_function_sample_counts_and_analytic_step(self):
        curve = '1 1\n4 0\n9 0.04\n16 0\n'
        self.assertEqual(parse_mse('step', curve), (1, 0, .04, 0))
        for bad in ('', curve + '16 0\n', curve.replace('9 ', '8 '), curve.replace('4 0', '4 1'),
                    curve.replace('16 0', '16 nan'), curve.replace('0.04', '-0.01'),
                    curve.replace('0.04', 'inf'), curve.replace('1 1', '1 1 1')):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse_mse('step', bad)
        with self.assertRaises(ValueError):
            parse_mse('diagonal', '1 0\n6 0\n36 0\n')

    def test_function_checks_both_replays_for_each_seed(self):
        args = Namespace(renderer=Path('port'), reference=Path('v4'), seeds=2, spp=32,
                         scenes=None, case=['function_step'])
        for index in (1, 2, 3):
            frames = [(1, 0, .04, 0)] * 8
            frames[4 + index] = (1, 0, .05, 0)
            result = unittest.TestResult()
            with patch('check_path_parity.function_errors', side_effect=frames) as run:
                suite(args).run(result)
            self.assertEqual(result.errors, [])
            self.assertEqual(len(result.failures), 1)
            self.assertIn('seed=1', result.failures[0][0].id())
            self.assertEqual([c.args for c in run.call_args_list[:4]],
                             [(exe, 'step', 0, threads) for threads in (1, 4)
                              for exe in (args.reference, args.renderer)])

    def test_reference_mismatch_and_repeatability_are_independent(self):
        args = Namespace(renderer=Path('port'), reference=Path('v4'), threads=1, seeds=1,
                         spp=32, scenes=None, case=['glasspath', 'bdpt_repeat'])
        baseline = struct.pack('<1152f', *([1.] * 1152))
        one_channel = struct.pack('<f', 1.25) + baseline[4:]
        for frames, expected in [([baseline, one_channel, one_channel, one_channel], 'test_glasspath'),
                                 ([baseline, baseline, baseline, one_channel], 'test_bdpt_repeat')]:
            result = unittest.TestResult()
            with patch('check_path_parity.render', side_effect=frames) as render:
                with patch('builtins.print'):
                    suite(args).run(result)
            self.assertEqual(result.errors, [])
            self.assertEqual([t.id().split('.')[-1] for t, _ in result.failures], [expected])
            self.assertEqual([c.args[0] for c in render.call_args_list],
                             [args.reference, args.renderer, args.renderer, args.renderer])

    def test_energy_mode_checks_mean_bias_and_repeatability(self):
        args = Namespace(renderer=Path('port'), reference=Path('v4'), threads=1, seeds=1,
                         spp=32, scenes=None, case=['glasspath', 'bdpt_repeat'], max_rel_mean=2.0)
        ref = struct.pack('<1152f', *([1.0] * 1152))
        ok_noisy = struct.pack('<1152f', *([1.01 if i % 2 == 0 else 0.99 for i in range(1152)]))
        biased = struct.pack('<1152f', *([1.05] * 1152))
        for frames, expected in [
            ([ref, ok_noisy, ref, ref], []),
            ([ref, biased, ref, ref], ['test_glasspath']),
            ([ref, ok_noisy, ref, biased], ['test_bdpt_repeat']),
        ]:
            result = unittest.TestResult()
            with patch('check_path_parity.render', side_effect=frames):
                with patch('builtins.print'):
                    suite(args).run(result)
            self.assertEqual(result.errors, [])
            self.assertEqual([t.id().split('.')[-1] for t, _ in result.failures], expected)

    def test_reference_bits_per_seed(self):
        args = Namespace(renderer=Path('port'), reference=Path('v4'), threads=1, seeds=2,
                         spp=32, scenes=None, case=['fog_point'])
        baseline = struct.pack('<1152f', *([1.] * 1152))
        tiny = struct.pack('<f', 1 + 2**-23) + baseline[4:]

        def check(port, exact):
            args.exact = exact
            result = unittest.TestResult()

            def frame(binary, *_, seed, **kw):
                return ([baseline, tiny] if binary == args.reference else port)[seed]

            with patch('check_path_parity.render', side_effect=frame), patch('builtins.print'):
                suite(args).run(result)
            self.assertEqual(result.errors, [])
            return [message for _, message in result.failures]

        self.assertEqual(check([baseline, tiny], True), [])
        # A one-ULP change passes the regular MAE check. Swapping the
        # seeds even makes the two averages identical, but neither is exact.
        self.assertEqual(check([baseline, baseline], False), [])
        self.assertEqual(check([tiny, baseline], False), [])
        for port, first in [([baseline, baseline], 1), ([tiny, baseline], 0)]:
            failures = check(port, True)
            self.assertEqual(len(failures), 1)
            self.assertIn(f'fog_point: seed {first}', failures[0])
            self.assertIn('1/384', failures[0])

    def test_reference_bits_include_signed_zero_and_repeat(self):
        args = Namespace(renderer=Path('port'), reference=Path('v4'), threads=1, seeds=1,
                         spp=32, scenes=None, case=['fog_point', 'bdpt_repeat'], exact=True)
        tail = struct.pack('<f', 1.) * 1151
        pair = [struct.pack('<f', zero) + tail for zero in (0., -0.)]
        result = unittest.TestResult()
        with patch('check_path_parity.render', side_effect=pair * 2) as render, patch('builtins.print'):
            suite(args).run(result)
        self.assertEqual(result.errors, [])
        self.assertEqual(len(result.failures), 2)
        self.assertEqual([c.args[0] for c in render.call_args_list],
                         [args.reference, args.renderer, args.renderer, args.renderer])

    def test_asset_layout(self):
        with tempfile.TemporaryDirectory() as base:
            scenes = Path(base) / 'scenes'
            source = scenes / 'barcelona-pavilion/pavilion-night.pbrt'
            source.parent.mkdir(parents=True)
            asset = scenes / 'landscape/textures/map'
            asset.parent.mkdir(parents=True)
            asset.write_bytes(b'pixels')
            original = ('Film "rgb" "integer xresolution" [ 1600 ] "integer yresolution" 850\n'
                        'Sampler "halton" "integer pixelsamples" [ 512 ]\n')
            source.write_text(original)
            root = Path(base) / 'temp' / source.parent.name
            root.mkdir(parents=True)
            text = asset_scene(root, source, 160, 85, 128)
            self.assertEqual((root / '../landscape/textures/map').read_bytes(), b'pixels')
            self.assertEqual(source.read_text(), original)
            self.assertIn('"integer xresolution" 160 ', text)
            self.assertIn('"integer pixelsamples" 128', text)
            self.assertFalse((root / 'scene.pbrt').exists())
            asset.rename(scenes / 'old-map')
            (scenes / 'landscape').rename(scenes / 'missing')
            with self.assertRaises(FileNotFoundError):
                asset_scene(root, source, 160, 85, 128)

    def test_require_all_rgb_fitters(self):
        # A runnable C/LL pair must not mask a missing renderer in the full CI job.
        with tempfile.TemporaryDirectory() as tmp:
            paths = {f'PBRT_{name}_RGB2SPEC_OPT': str(Path(tmp) / name)
                     for name in ('V4', 'V4O', 'CS', 'C', 'LL', 'CPP', 'ZIG')}
            for name in ('C', 'LL'):
                (Path(tmp) / name).touch()
            with patch.dict(os.environ, paths, PBRT_REQUIRE_RGB2SPEC_PARITY='all'), \
                    patch('subprocess.run', side_effect=RuntimeError('partial suite was run')):
                with self.assertRaisesRegex(AssertionError, 'missing.*zig'):
                    self.test_rgb2spec_opt_res16_parity()

    def test_rgb2spec_opt_res16_parity(self):
        root = Path(__file__).resolve().parent.parent
        paths = {
            'v4': Path(os.environ['PBRT_V4_RGB2SPEC_OPT']) if 'PBRT_V4_RGB2SPEC_OPT' in os.environ
                  else root / 'v4/build/rgb2spec_opt',
            'v4o': Path(os.environ['PBRT_V4O_RGB2SPEC_OPT']) if 'PBRT_V4O_RGB2SPEC_OPT' in os.environ
                   else root / 'v4o/build/rgb2spec_opt',
            'cpp': Path(os.environ.get('PBRT_CPP_RGB2SPEC_OPT', root / 'cpp/build/rgb2spec_opt')),
            'zig': Path(os.environ.get('PBRT_ZIG_RGB2SPEC_OPT', root / 'zig/build/rgb2spec_opt')),
            'cs': Path(os.environ['PBRT_CS_RGB2SPEC_OPT']) if 'PBRT_CS_RGB2SPEC_OPT' in os.environ
                  else root / 'cs/src/Pbrt.Rgb2SpecOpt/bin/Release/net11.0/Pbrt.Rgb2SpecOpt',
            'c': Path(os.environ['PBRT_C_RGB2SPEC_OPT']) if 'PBRT_C_RGB2SPEC_OPT' in os.environ
                 else root / 'c/build/rgb2spec_opt',
            'll': Path(os.environ['PBRT_LL_RGB2SPEC_OPT']) if 'PBRT_LL_RGB2SPEC_OPT' in os.environ
                  else root / 'll/apps/rgb2spec_opt/build/rgb2spec_opt',
        }
        if os.environ.get('PBRT_REQUIRE_RGB2SPEC_PARITY') == 'all':
            missing = [name for name, path in paths.items() if not path.is_file()]
            self.assertFalse(missing, 'missing rgb2spec_opt binaries: ' + ', '.join(missing))
        # Cross the host/Zero-CRT boundary: agreement within a family alone
        # cannot detect a shared rounding error in the CIE Lab transform.
        available = [name for name, path in paths.items() if path.is_file()]
        pairs = [(a, b) for i, a in enumerate(available) for b in available[i+1:]]
        if not pairs:
            if os.environ.get('PBRT_REQUIRE_RGB2SPEC_PARITY') == '1':
                missing = [f'{k}={v}' for k, v in paths.items() if not v.exists()]
                self.fail('rgb2spec_opt parity required but no runnable pair found: ' + ', '.join(missing))
            self.skipTest('rgb2spec_opt binaries not present')
        needed = sorted({name for pair in pairs for name in pair})
        with tempfile.TemporaryDirectory() as base:
            outs = {}
            for name in needed:
                ext = 'cpp' if name in ('v4', 'v4o', 'cpp') else 'bin'
                out = Path(base) / f'{name}.{ext}'
                subprocess.run([str(paths[name]), '16', str(out), 'sRGB'], check=True, capture_output=True)
                outs[name] = load(out)
            for a, b in pairs:
                with self.subTest(reference=a, candidate=b):
                    self.assertEqual(compare(outs[a], outs[b]), (0, [0] * 16))

    def test_cpu_fitter_rounding(self):
        # Two fitters calling the same host cbrt can agree on the wrong table.
        # Pin the 16³ sRGB fit independently of both programs and C++ formatting.
        expected = '9f399d45e13f19e9b81c4ac3efc1f13ad8eee3f433590e0d17c99d8caa61c0a1'
        found = False
        for port in ('v4', 'v4o', 'c', 'zig', 'll', 'minst'):
            key, exe = fitted_table_executable(port)
            if key not in os.environ and not exe.is_file():
                continue
            found = True
            with self.subTest(port=port), tempfile.TemporaryDirectory() as base:
                self.assertTrue(exe.is_file(), f'missing {exe}')
                out = Path(base) / ('srgb.cpp' if port in ('v4', 'v4o') else 'srgb.bin')
                subprocess.run([str(exe), '16', str(out), 'sRGB'], check=True, timeout=120)
                self.assertEqual(fitted_table_digest(out, 16), expected)
        if not found:
            self.skipTest('no local CPU rgb2spec_opt')

    def test_full_rgb_fitters(self):
        # A fresh fit must match every coefficient, including the sign of zero.
        # Opt in because fitting four 64³ tables is a long-running CPU test.
        ports = os.environ.get('PBRT_FULL_RGB_FITTERS')
        if not ports:
            self.skipTest('set PBRT_FULL_RGB_FITTERS=c,zig to verify complete fits')
        root = Path(__file__).resolve().parent.parent
        for port in ports.split(','):
            self.assertIn(port, ('c', 'zig', 'll', 'minst'))
            _, exe = fitted_table_executable(port)
            self.assertTrue(exe.is_file(), f'missing {exe}')
            for gamut in ('sRGB', 'DCI_P3', 'REC2020', 'ACES2065_1'):
                with self.subTest(port=port, gamut=gamut), tempfile.TemporaryDirectory() as base:
                    name = f'rgbspectrum_{gamut.lower()}.bin'
                    out = Path(base) / name
                    subprocess.run([str(exe), '64', str(out), gamut], check=True, timeout=600)
                    reference = root / 'data/rgbspectrum' / name
                    self.assertEqual(fitted_table_digest(out, 64),
                                     hashlib.sha256(reference.read_bytes()).hexdigest())

    def test_tables_against_cpu_reference(self):
        # SHA256SUMS alone only checks that payload and manifest were updated
        # together. Check the pinned reference build itself when available.
        root = Path(__file__).resolve().parent.parent
        ref = Path(os.environ.get('PBRT_V4_TABLE_DIR', root / 'v4/build'))
        if not (ref / 'rgbspectrum_srgb.cpp').exists() and 'PBRT_V4_TABLE_DIR' not in os.environ:
            self.skipTest('no local v4 RGB tables; set PBRT_V4_TABLE_DIR to require them')
        for name in ('srgb', 'dci_p3', 'rec2020', 'aces'):
            with self.subTest(space=name):
                target = 'aces2065_1' if name == 'aces' else name
                path = root / 'data/rgbspectrum' / f'rgbspectrum_{target}.bin'
                self.assertEqual(fitted_table_digest(ref / f'rgbspectrum_{name}.cpp', 64),
                                 hashlib.sha256(path.read_bytes()).hexdigest())

    def test_committed_rgbspectrum_tables(self):
        root = Path(__file__).resolve().parent.parent
        table_dir = root / 'data/rgbspectrum'
        sums_path = table_dir / 'SHA256SUMS'
        self.assertTrue(sums_path.is_file(), f'missing {sums_path}')
        expected = {}
        for line in sums_path.read_text(encoding='ascii').splitlines():
            digest, name = line.split()
            expected[name] = digest
        required = {
            'rgbspectrum_srgb.bin',
            'rgbspectrum_dci_p3.bin',
            'rgbspectrum_rec2020.bin',
            'rgbspectrum_aces2065_1.bin',
        }
        self.assertEqual(set(expected), required)
        for name in sorted(required):
            path = table_dir / name
            h = hashlib.sha256()
            with path.open('rb') as stream:
                for chunk in iter(lambda: stream.read(1 << 20), b''):
                    h.update(chunk)
            self.assertEqual(h.hexdigest(), expected[name], f'checksum mismatch: {name}')
            res, values = load(path)
            self.assertEqual(res, 64, name)
            self.assertEqual(len(values), 64 + 9 * 64**3, name)

        conv = root / 'tools/bin_to_rgbspectrum_cpp.py'
        with tempfile.TemporaryDirectory() as base:
            bin_path = Path(base) / 'tiny.bin'
            cpp_path = Path(base) / 'tiny.cpp'
            raw = struct.pack('<I74f', 2, 0.0, 1.0, *([float(i) * 0.125 - 1.5 for i in range(72)]))
            bin_path.write_bytes(raw)
            subprocess.run([sys.executable, str(conv), str(bin_path), str(cpp_path), 'sRGB'], check=True)
            self.assertEqual(compare(load(bin_path), load(cpp_path)), (0, [0, 0]))
