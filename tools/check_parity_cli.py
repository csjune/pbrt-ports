#!/usr/bin/env python3
"""Replay the historical CPU audit. Optionally compare decoded pixels to v4 or v4o.

Default: all 87 controls and the remaining standalone inputs. --strict adds
separate tests for exact changed-pixel counts and per-image numerical equality. These
are intentionally red on unresolved differences; never use the port as its
own oracle. All internal scenes are asset-free. External assets are opt-in.
"""
import argparse
import functools
import math
from pathlib import Path
import struct
import tempfile
import unittest

from check_sppm import render
from parity_cases import audit_cases


def changed(a, b):
    """Compare numbers, not EXR metadata, and count a pixel only once."""
    if len(a) != len(b) or not a or len(a) % 3:
        raise ValueError('incompatible RGB frames')
    return sum(a[i:i+3] != b[i:i+3] for i in range(0, len(a), 3))


def make_suite(exe, root, *, reference=None, strict=False):
    scenes, contrasts = audit_cases()
    suite = unittest.TestSuite()

    @functools.cache
    def frame(binary, name):
        scene, seed = scenes[name]
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        raw = render(binary, root, 1, seed=seed, allow_black=name in ('phicut', 'phiwide'))
        return struct.unpack('<1152f', raw)

    class Replay(unittest.TestCase):
        def contrast(self, a, b, change):
            n = changed(frame(exe, a), frame(exe, b))
            self.assertEqual(n > 0, change, f'{a}/{b}: {n} pixels changed')
            if reference:
                nref = changed(frame(reference, a), frame(reference, b))
                self.assertEqual(nref > 0, change, f'reference {a}/{b}: {nref} pixels changed')
                if strict:
                    self.assertEqual(n, nref, f'{a}/{b}: changed-pixel count')

        def image(self, name):
            rgb = frame(exe, name)
            if name in ('phiwide', 'phicut'):
                self.assertFalse(any(rgb), name)
            else:
                self.assertGreater(math.fsum(rgb), 0, name)

        def pixels(self, name):
            self.assertEqual(changed(frame(exe, name), frame(reference, name)), 0, name)

        def test_cut_surface(self):
            # Two equal *bright* cut images would satisfy the pair alone.
            self.image('phicut')
            self.image('phiwide')

    def case(name, method, *args):
        setattr(Replay, name, lambda self: method(self, *args))
        suite.addTest(Replay(name))

    covered = set()
    for (a, b), change in contrasts.items():
        case(f'test_{a}_vs_{b}', Replay.contrast, a, b, change)
        covered.update((a, b))
    for name in sorted(scenes.keys() - covered):
        case(f'test_{name}', Replay.image, name)
    if strict:
        for name in sorted(scenes):
            case(f'test_pixels_{name}', Replay.pixels, name)
    suite.addTest(Replay('test_cut_surface'))
    return suite


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('--reference', type=Path)
    parser.add_argument('--strict', action='store_true')
    parser.add_argument('-v', '--verbose', action='store_true')
    args = parser.parse_args()
    if args.strict and not args.reference:
        parser.error('--strict requires --reference')
    if args.reference and args.reference.samefile(args.renderer):
        parser.error('the reference must be a separate executable')
    with tempfile.TemporaryDirectory() as tmp:
        tests = make_suite(args.renderer.resolve(), Path(tmp), strict=args.strict,
                           reference=args.reference.resolve() if args.reference else None)
        result = unittest.TextTestRunner(verbosity=2 if args.verbose else 1).run(tests)
    raise SystemExit(not result.wasSuccessful())
