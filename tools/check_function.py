#!/usr/bin/env python3
"""Test the diagnostic function integrator without a second renderer."""

import argparse
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import zlib

from check_sppm import command


# v4, 4 by 4 pixels, default seed. Use different sampler/function pairings
# than check_path_parity.py so both seed layouts and both skip modes run.
CASES = {
    'step': ('"independent" "integer pixelsamples" 4', (1, 2, 3, 4),
             (1, .5, .33333334, .34375),
             (1, .5, .33333333333333326, .34375)),
    'disk': ('"halton" "integer pixelsamples" 12 "string randomization" "owen"', (1, 6),
             (.59516364, .03904296),
             (.5951636838530971, .039042962329742165)),
    'rotatedcheckerboard': ('"paddedsobol" "integer pixelsamples" 6 "string randomization" "owen"',
                            (1, 2, 4),
                            (.99982834, .56237984, .32805848),
                            (.9998283621947216, .5623798555987558, .32805849351778965)),
    'checkerboard': ('"pmj02bn" "integer pixelsamples" 5', (1, 2, 3, 4, 5),
                     (1, .5, .44444445, .34375, .34),
                     (1, .5, .44444444444444436, .34375, .34)),
    'diagonal': ('"stratified" "integer xsamples" 3 "integer ysamples" 3', (1, 4, 9),
                 (1, .15625, .030864192),
                 (1, .078125, .03703703703703706)),
    'gaussian': ('"independent" "integer pixelsamples" 4', (1, 2, 3, 4),
                 (.33141053, .17070718, .13354398, .086895056),
                 (.3134704129686613, .18786258056658373, .10658249842783442, .0908249704673228)),
}

FILM = 'Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "string filename" "film.exr"\n'


def step_preview(contents):
    """Read the tiny 8-bit grayscale preview without requiring Pillow."""
    if not contents.startswith(b'\x89PNG\r\n\x1a\n'):
        raise ValueError('not a PNG')
    compressed = bytearray()
    pos = 8
    while pos < len(contents):
        n, tag = struct.unpack_from('>I4s', contents, pos)
        chunk = contents[pos + 8:pos + 8 + n]
        pos += n + 12
        if tag == b'IHDR' and struct.unpack('>IIBBBBB', chunk) != (4, 4, 8, 0, 0, 0, 0):
            raise ValueError('expected a 4 by 4 single-channel preview')
        if tag == b'IDAT':
            compressed.extend(chunk)
    raw = zlib.decompress(compressed)
    if len(raw) != 20:
        raise ValueError('unexpected PNG data length')
    pixels = bytearray(16)
    for y in range(4):
        method = raw[5 * y]
        for x in range(4):
            i = y * 4 + x
            a = pixels[i - 1] if x else 0
            b = pixels[i - 4] if y else 0
            c = pixels[i - 5] if x and y else 0
            paeth = min((a, b, c), key=lambda v: abs(a + b - c - v))
            prediction = (0, a, b, (a + b) // 2, paeth)[method]
            pixels[i] = (raw[5 * y + 1 + x] + prediction) & 255
    return pixels


def suite(exe, double):
    class Function(unittest.TestCase):
        def invoke(self, root, body, *flags):
            src = root / 'scene.pbrt'
            src.write_text(FILM + body + 'WorldBegin\n', encoding='ascii')
            return subprocess.run([*command(exe), '--quiet', '--nthreads', '4', *flags, src],
                                  cwd=root, capture_output=True, text=True, timeout=60)

        def test_reports(self):
            for name, (sampler, counts, single, wide) in CASES.items():
                with self.subTest(function=name), tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    body = f'Sampler {sampler}\n'
                    flags = ['--outfile', 'override.txt']
                    target = 'override.txt'
                    if name == 'step':
                        # Final directive wins. Its explicit filename beats the CLI.
                        body += ('Integrator "function" "string function" "unknown"\n'
                                 'Integrator "function" "string filename" "scene.txt" '
                                 '"string imagefilename" "step.png" "bool skipbad" false\n')
                        target = 'scene.txt'
                    else:
                        body += f'Integrator "function" "string function" "{name}"\n'
                        if name == 'disk':
                            flags = []
                            target = 'disk-mse.txt'
                    proc = self.invoke(root, body, *flags)
                    self.assertEqual(proc.returncode, 0, proc.stderr)
                    self.assertFalse((root / 'film.exr').exists())
                    self.assertEqual([p.name for p in root.glob('*.txt')], [target])
                    if name == 'step':
                        self.assertEqual(step_preview((root / 'step.png').read_bytes()),
                                         bytes([255, 255, 0, 0]) * 4)
                    lines = (root / target).read_text(encoding='ascii').splitlines()
                    rows = [(int(i), float(v)) for i, v in map(str.split, lines)]
                    self.assertEqual(tuple(i for i, _ in rows), counts)
                    for (_, value), expected in zip(rows, wide if double else single):
                        if name == 'gaussian':
                            # The reference fixtures predate the shared exp/erf kernels.
                            self.assertTrue(math.isclose(value, expected, rel_tol=0,
                                                         abs_tol=5e-15 if double else 2e-7),
                                            (value, expected))
                        else:
                            self.assertEqual(value, expected)

        def test_skipbad_false(self):
            for sampler in ('halton', 'paddedsobol', 'stratified'):
                with self.subTest(sampler=sampler), tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    samples = ('"integer xsamples" 2 "integer ysamples" 3' if sampler == 'stratified'
                               else '"integer pixelsamples" 6')
                    body = (f'Sampler "{sampler}" {samples}\n'
                            'Integrator "function" "bool skipbad" false\n')
                    proc = self.invoke(root, body)
                    self.assertEqual(proc.returncode, 0, proc.stderr)
                    text = (root / 'step-mse.txt').read_text(encoding='ascii')
                    rows = [(int(i), float(v)) for i, v in map(str.split, text.splitlines())]
                    self.assertEqual([i for i, _ in rows], list(range(1, 7)))
                    self.assertEqual(rows[0][1], 1)
                    self.assertTrue(all(0 <= v <= 1 for _, v in rows))

        def test_input_errors(self):
            for body, message in (
                    ('  Integrator "function" "string function" "bad-name"\n', 'bad-name'),
                    ('  Integrator "function"\nSampler "sobol"\n', 'paddedsobol')):
                with self.subTest(message=message), tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    proc = self.invoke(root, body, '--outfile', 'report.txt')
                    self.assertNotEqual(proc.returncode, 0)
                    self.assertIn('scene.pbrt:2:3', proc.stderr)
                    self.assertIn(message, proc.stderr)
                    self.assertFalse((root / 'report.txt').exists())

    return unittest.defaultTestLoader.loadTestsFromTestCase(Function)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('--double', action='store_true', help='check a double precision renderer')
    args = parser.parse_args()
    result = unittest.TextTestRunner(verbosity=2).run(suite(args.renderer.resolve(), args.double))
    raise SystemExit(not result.wasSuccessful())
