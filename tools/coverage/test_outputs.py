"""Exercise the non-PFM coverage checks with synthetic data only."""

import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import zlib

import outputs
from check_film_cli import check_bdpt_films


def exr(kind='rgb', bits=32, *, compressed=True, scale=1, missing='', empty='', crop=None):
    """Encode a single ZIP block with channel ramps or a cropped RGB scanline."""
    def attr(key, type_name, data):
        return key + b'\0' + type_name + b'\0' + struct.pack('<I', len(data)) + data

    names = [c for c in outputs.CHANNELS[kind] if c != missing]
    entry = struct.pack('<iiii', 1 if bits == 16 else 2, 0, 1, 1)
    channels = b''.join(name.encode() + b'\0' + entry for name in names) + b'\0'
    window = (0, 0, 15, 7) if crop is None else (1, 2, 4, 2)
    display = window if crop is None else (0, 0, 5, 5)
    header = (struct.pack('<II', 20000630, 2) + attr(b'channels', b'chlist', channels)
              + attr(b'compression', b'compression', b'\x03')
              + attr(b'dataWindow', b'box2i', struct.pack('<4i', *window))
              + attr(b'displayWindow', b'box2i', struct.pack('<4i', *display)))
    if crop is not None and bits == 32:
        header += attr(b'chromaticities', b'chromaticities', struct.pack(
            '<8f', .708, .292, .170, .797, .131, .046, .31273, .32902))
    if kind == 'spectral':
        header += (attr(b'spectralLayoutVersion', b'string', b'1.0')
                   + attr(b'emissiveUnits', b'string', b'W.m^-2.sr^-1'))
    header += b'\0'
    fmt = '<e' if bits == 16 else '<f'
    if crop is None:
        raw = b''.join(struct.pack(fmt, 0 if name == empty else (i + 1 + y + x / 100) * scale)
                       for y in range(8) for i, name in enumerate(names) for x in range(16))
    else:
        raw = b''.join(struct.pack(fmt, v) for v in crop)
    payload = raw
    if compressed:
        planes = raw[::2] + raw[1::2]
        payload = zlib.compress(planes[:1] + bytes((b - a + 128) & 255 for a, b in zip(planes, planes[1:])))
    return header + struct.pack('<Qii', len(header) + 8, window[1], len(payload)) + payload


def report(name, fp64):
    _, counts, single, wide = outputs.CASES[name]
    return ''.join(f'{n} {mse}\n' for n, mse in zip(counts, wide if fp64 else single, strict=True))


class OutputTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.file = Path(tmp.name) / 'test.exr'

    def test_decode_zip_and_raw_channels(self):
        for kind, count in [('rgb', 3), ('gbuffer', 25), ('spectral', 7)]:
            for bits in (16, 32):
                with self.subTest(kind=kind, bits=bits):
                    self.file.write_bytes(exr(kind, bits))
                    raw, rgb = outputs.read_exr(self.file, kind, bits)
                    self.assertEqual(len(raw), 16 * 8 * count * bits // 8)
                    self.file.write_bytes(exr(kind, bits, compressed=False))
                    self.assertEqual(outputs.read_exr(self.file, kind, bits), (raw, rgb))
                    if kind == 'rgb':
                        self.assertEqual(struct.unpack_from('<3f', rgb), (10, 9, 8))
                        self.assertEqual(struct.unpack_from('<3f', rgb, -16 * 12), (3, 2, 1))

    def test_reject_bad_film_output(self):
        for kind, data, message in (
                ('rgb', exr(bits=16), 'channels'),
                ('gbuffer', exr('gbuffer', missing='Ns.Z'), 'channels'),
                ('gbuffer', exr('gbuffer', empty='P.Z'), 'empty'),
                ('spectral', exr('spectral', empty='S0.520,000nm'), 'empty'),
                ('spectral', exr('spectral').replace(b'1.0', b'0.9'), 'spectralLayoutVersion'),
                ('rgb', exr(scale=float('nan')), 'non-finite'),
                ('rgb', exr()[:-1], 'chunk')):
            with self.subTest(message=message, kind=kind):
                self.file.write_bytes(data)
                with self.assertRaisesRegex(ValueError, message):
                    outputs.read_exr(self.file, kind, 32)

    def test_bdpt_crop_and_strategy_reconstruction(self):
        def render(argv, *, cwd, timeout, capture_output):
            scene = argv[-1].read_text()
            if '"integer maxdepth" 0' in scene:
                edge = '"bool visualizestrategies" true' in scene
                row = [4, 4, 2, 0] if edge else [4] * 4
                argv[-2].write_bytes(exr(bits=16, crop=row * 3, compressed=False))
                if fault == 'miss' and edge:
                    row[2] = 4
                (cwd / 'bdpt_d00_s00_t02.exr').write_bytes(exr(bits=16, crop=row * 3))
            else:
                argv[-2].write_bytes(exr(crop=[3] * 12))
                direct = 3 if fault == 'empty' else 1
                splats = [3 - direct] * 12
                if fault == 'sum':
                    splats[-1] += .01
                if fault == 'nan':
                    splats[0] = float('nan')
                (cwd / 'bdpt_d01_s01_t02.exr').write_bytes(exr(crop=[direct] * 12))
                image = exr(crop=splats)
                if fault == 'space':
                    image = image.replace(struct.pack('<f', .708), struct.pack('<f', .64), 1)
                (cwd / 'bdpt_d01_s02_t01.exr').write_bytes(image)
            return subprocess.CompletedProcess(argv, 0)

        with patch('check_film_cli.subprocess.run', side_effect=render):
            fault = None
            check_bdpt_films('pbrt', self.file.parent)
            for fault, error in [('miss', 'single strategy'), ('sum', 'channel value'),
                                 ('empty', 'camera splats'), ('nan', 'non-finite'),
                                 ('space', 'color spaces differ')]:
                with self.subTest(fault=fault), TemporaryDirectory() as tmp:
                    with self.assertRaisesRegex(ValueError, error):
                        check_bdpt_films('pbrt', Path(tmp))

    def test_mse_counts_values_and_precision(self):
        for fp64 in (False, True):
            for name in outputs.CASES:
                self.file.write_text(report(name, fp64))
                rows = outputs.mse_curve(self.file, name, fp64)
                self.assertEqual([r[0] for r in rows], list(outputs.CASES[name][1]))
                with self.assertRaises(ValueError):
                    outputs.mse_curve(self.file, name, not fp64)
            for bad in ('0 1', '1 inf', '1 nan', '1 -1', '1 1.000001', '1 1 1', ''):
                self.file.write_text(report('step', fp64).replace('1 1\n', bad + '\n'))
                with self.assertRaises(ValueError):
                    outputs.mse_curve(self.file, 'step', fp64)

    def fake_renderer(self, argv, *, cwd, timeout, capture_output):
        self.assertEqual(argv[0], 'dotnet')
        self.assertEqual(timeout, 17)
        self.assertTrue(capture_output)
        out, src = argv[-2:]
        self.assertEqual(out.parent, cwd)
        self.assertFalse(out.exists())
        body = src.read_text()
        if out.suffix == '.txt':
            self.assertIn(f'Integrator "function" "string function" "{out.stem}"', body)
            out.write_text(report(out.stem, self.fp64))
        else:
            self.assertIn('"integer yresolution" 8', body)
            kind = body.split('"')[1]
            bits = 16 if '"bool savefp16" true' in body else 32
            if kind == 'spectral':
                self.assertIn('"integer nbuckets" 4', body)
            if '"imagemap"' in body:
                source = cwd / body.split('"string filename" "')[1].split('"')[0]
                self.assertTrue(source.is_file())
                self.assertIn('--disable-texture-filtering', argv)
                if source.suffix == '.pfm':
                    self.assertTrue(source.read_bytes().startswith(b'PF\n16 8\n-1\n'))
            out.write_bytes(exr(kind, bits, scale=2 if out.name == 'white.exr' else 1))
        return subprocess.CompletedProcess(argv, 0, b'', b'')

    def test_diagnostics_manifest(self):
        for self.fp64 in (False, True):
            with patch.object(outputs.subprocess, 'run', side_effect=self.fake_renderer) as mocked:
                data = outputs.diagnostics('renderer.dll', self.fp64, 17)
                self.assertEqual(mocked.call_count, 17)
                self.assertEqual(json.loads(json.dumps(data, allow_nan=False)), data)
                self.assertEqual(len(data['exr']), 6)
                self.assertEqual(len(data['functions']), 6)
                self.assertEqual([r['bits'] for r in data['roundtrip']], [16, 32])

    def test_reject_half_values_in_float_channels(self):
        self.fp64 = False

        def rounded(argv, **kwargs):
            result = self.fake_renderer(argv, **kwargs)
            if argv[-2].name == 'rgb-32.exr':
                # All coordinates are multiples of 1/100. This FP32 file
                # differs from the HALF image but only contains integers.
                argv[-2].write_bytes(exr(scale=100))
            return result

        with patch.object(outputs.subprocess, 'run', side_effect=rounded):
            with self.assertRaisesRegex(ValueError, 'only half precision'):
                outputs.diagnostics('renderer.dll', False, 17)

    def test_roundtrip_rejects_wrong_texels_and_ignored_texture(self):
        self.fp64 = False
        for target, message in [('expected-16.exr', 'Equivalent scene'), ('white.exr', 'Negative control')]:
            def corrupt(argv, **kwargs):
                result = self.fake_renderer(argv, **kwargs)
                out = argv[-2]
                if out.name == target:
                    out.write_bytes(exr(scale=1 if target == 'white.exr' else 2))
                return result

            with patch.object(outputs.subprocess, 'run', side_effect=corrupt):
                with self.assertRaisesRegex(ValueError, message):
                    outputs.diagnostics('renderer.dll', False, 17)

    def test_process_error_or_missing_file(self):
        for code in (0, 1):
            result = subprocess.CompletedProcess([], code, b'', b'failure')
            with patch.object(outputs.subprocess, 'run', return_value=result):
                with self.assertRaisesRegex(ValueError, 'rgb-16.exr.*failure'):
                    outputs.diagnostics('renderer', False, 17)


if __name__ == '__main__':
    unittest.main()
