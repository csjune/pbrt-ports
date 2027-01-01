"""Check that saved image results can be compared independently of a build."""

from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
import io
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from outputs import CASES, CHANNELS
from run import digest
from verify import compare, inventory, main, validate


def manifest(rows, bits=32):
    return dict(precision=bits, cases=len({row[0] for row in rows}), frames=len(rows),
                rgb_sha256=digest(rows), images=rows)


def diagnostics():
    results = {name: [[count, mse] for count, mse in zip(counts, fp32, strict=True)]
               for name, (_, counts, fp32, _) in CASES.items()}
    films = [dict(film=kind, channels=channels, bits=b, sha256='2' * 64)
             for kind, channels in CHANNELS.items() for b in (16, 32)]
    return dict(pfm_precision=True, spectral_sppm_rejected=True, functions=results,
                conversions=dict(triangles=200, hits=400, rgb_sha256='0' * 64),
                exr=films, roundtrip=[dict(bits=b, sha256='1' * 64) for b in (16, 32)])


class VerifyTest(unittest.TestCase):
    def setUp(self):
        self.rows = [['a', 0, 4, 2, 'f' * 64], ['a', 1, 4, 2, '1' * 64]]
        self.ref = validate(manifest(self.rows))

    def test_order_does_not_matter_but_precision_does(self):
        compare(self.ref, validate(manifest(self.rows[::-1])))
        with self.assertRaisesRegex(ValueError, 'FP32.*FP64'):
            compare(self.ref, validate(manifest(self.rows, 64)))

    def test_build_identifiers_are_validated_but_independent_of_pixels(self):
        for label in ('a', 'b'):
            data = dict(manifest(self.rows), builds={'renderer': {'entry': label * 64}})
            compare(self.ref, validate(data))
        for bad in (None, {}, {'reference': {'entry': 'b' * 64}},
                    {'renderer': 'bad'}, {'renderer': {'entry': 'stale'}},
                    {'renderer': {'entry': 'a' * 64, 'library': 'bad'}}):
            with self.subTest(builds=bad), self.assertRaisesRegex(ValueError, 'build'):
                validate(dict(manifest(self.rows), builds=bad))

    def test_bad_counts_duplicates_and_stale_digest(self):
        for key, value in [('frames', 1), ('cases', 2), ('cases', True),
                           ('precision', 16), ('rgb_sha256', '0' * 64), ('images', [])]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                validate(dict(manifest(self.rows), **{key: value}))
        with self.assertRaisesRegex(ValueError, 'Duplicate a seed=0'):
            validate(manifest([self.rows[0], self.rows[0]]))
        for i, value in enumerate(['', False, -1, 0, 'A' * 64]):
            row = self.rows[0].copy()
            row[i] = value
            with self.subTest(i=i), self.assertRaises(ValueError):
                validate(manifest([row]))

    def test_report_which_frame_changed(self):
        for i, value in enumerate(['b', 5, 1, 3, '2' * 64]):
            changed = deepcopy(self.rows)
            changed[1][i] = value
            with self.subTest(i=i), self.assertRaisesRegex(ValueError, 'a seed=1'):
                compare(self.ref, validate(manifest(changed)))
        with self.assertRaisesRegex(ValueError, 'a seed=1'):
            compare(self.ref, validate(manifest(self.rows[:1])))

    def test_diagnostics_are_separate_from_image_digests(self):
        data = manifest(self.rows)
        data['diagnostics'] = diagnostics()
        old = validate(data)
        with self.assertRaisesRegex(ValueError, 'Diagnostics differ'):
            compare(old, self.ref)
        data['diagnostics']['exr'][0]['sha256'] = 'b' * 64
        with self.assertRaisesRegex(ValueError, 'Diagnostics differ: exr'):
            compare(old, validate(data))
        data['diagnostics']['functions']['gaussian'][0][1] = float('nan')
        with self.assertRaises(ValueError):
            validate(data)
        del data['diagnostics']['functions']
        with self.assertRaisesRegex(ValueError, 'Incomplete diagnostics'):
            validate(data)

    def test_partial_diagnostics_cannot_agree_by_omission(self):
        for damage in (lambda d: d['roundtrip'].pop(),
                       lambda d: d['exr'].__setitem__(0, d['exr'][1]),
                       lambda d: d['functions'].pop('gaussian'),
                       lambda d: d['functions']['gaussian'].pop(),
                       lambda d: d['conversions'].update(triangles=199),
                       lambda d: d['roundtrip'][0].update(sha256='short'),
                       lambda d: d['exr'][0].update(channels=['R'])):
            data = dict(manifest(self.rows), diagnostics=diagnostics())
            damage(data['diagnostics'])
            with self.subTest(line=damage.__code__.co_firstlineno), self.assertRaises(ValueError):
                validate(data)

    def test_full_inventory_and_distinct_files(self):
        for suite in ('additional', 'production', 'transport'):
            entries = inventory(suite, 64)
            rows = [[name, seed, *size, 'a' * 64] for (name, seed), size in entries.items()]
            validate(manifest(rows, 64), suite)
            with self.assertRaisesRegex(ValueError, 'complete FP64'):
                validate(manifest(rows[1:], 64), suite)
        with TemporaryDirectory() as tmp:
            paths = [Path(tmp) / f'{i}.json' for i in range(3)]
            for path in paths:
                path.write_text(json.dumps(manifest(self.rows)))
            with (patch.object(sys, 'argv', ['verify', *map(str, paths)]),
                  redirect_stdout(io.StringIO()) as messages):
                main()
            self.assertEqual(messages.getvalue().count('2 matching frames'), 2)
            paths[2].unlink()
            paths[2].hardlink_to(paths[0])
            with (patch.object(sys, 'argv', ['verify', str(paths[0]), str(paths[2])]),
                  redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit)):
                main()
            self.assertIn('distinct manifest files', errors.getvalue())


if __name__ == '__main__':
    unittest.main()
