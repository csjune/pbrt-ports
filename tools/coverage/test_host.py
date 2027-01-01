"""Sanity checks for the common workload and the hosted collectors."""

from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import host
from run import SUITES, digest, exercise
from render_cases import Case


class WorkloadTest(unittest.TestCase):
    def test_manifest(self):
        a = ['a', 42, 1, 1, 'abc']
        b = ['b', 13, 1, 1, 'def']
        self.assertEqual(digest([a, b]), digest([b, a]))
        for changed in (['A', *a[1:]], ['a', 43, *a[2:]], ['a', 42, 1, 2, 'abc'],
                        [*a[:4], 'different']):
            self.assertNotEqual(digest([a, b]), digest([changed, b]))

    def test_signed_zero(self):
        with patch('run.render', side_effect=[b'\0' * 12, b'\0' * 3 + b'\x80' + b'\0' * 8]):
            with self.assertRaisesRegex(RuntimeError, r'zero seed=7: 1/1 pixels differ'):
                exercise(Case('zero', '', (7,), size=(1, 1)), 'port', 'v4', 5)

    def test_suites(self):
        for fp64 in (False, True):
            names = {key: [c.name for c in generate(fp64)] for key, generate in SUITES.items()}
            self.assertEqual(names['all'], names['baseline'] + names['additional'] + names['transport'])
            self.assertEqual(len(names['all']), len(set(names['all'])))

    def test_contrast_is_checked_but_not_in_manifest(self):
        case = Case('image/png/example', 'a', size=(1, 1), control='b', contrast='c')
        rgb = b'\0' * 12
        with patch('run.render', side_effect=[rgb, rgb, b'\1' * 12]):
            self.assertEqual(len(exercise(case, 'port', None, 5)), 1)
        with patch('run.render', return_value=rgb):
            with self.assertRaisesRegex(RuntimeError, 'Negative control'):
                exercise(case, 'port', None, 5)

    def test_preview_checks_both_sources(self):
        case = Case('preview/example', 'a', size=(1, 1), flags=('--wavefront',), replay=True)
        rgb = b'\0' * 12
        for index, label in enumerate(('saved', 'preview')):
            replay = [rgb, rgb]
            replay[index] = b'\1' * 12
            with patch('run.render', return_value=rgb), patch('run.preview_replay', return_value=replay):
                with self.assertRaisesRegex(RuntimeError, label + ': 1/1'):
                    exercise(case, 'port', None, 5)

    def test_coverlet(self):
        source = str(host.ROOT / 'cs/src/Pbrt/Geometry.cs')
        methods = {'A': {'Lines': {'1': 3, '2': 0}, 'Branches': [{'Hits': 0}, {'Hits': 2}]},
                   'B': {'Lines': {'2': 0}, 'Branches': []},
                   'C': {'Lines': {}, 'Branches': []}}
        assemblies = {'Pbrt.dll': {source: {'Example': methods}}, 'Pbrt.Cmd.dll': {}}
        report = host.coverlet_summary(assemblies)
        self.assertEqual(report['files'][0]['filename'], 'cs/src/Pbrt/Geometry.cs')
        self.assertEqual(report['totals']['lines'], host.coverage(3, 1))
        self.assertEqual(report['totals']['functions'], host.coverage(2, 1))
        self.assertEqual(report['totals']['branches'], host.coverage(2, 1))
        del assemblies['Pbrt.Cmd.dll']
        with self.assertRaises(ValueError):
            host.coverlet_summary(assemblies)


class CoverletTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.renderer = self.root / 'Pbrt.Cmd'
        self.build = []
        for name in ('Pbrt.dll', 'Pbrt.Cmd.dll'):
            data = name.encode()
            (self.root / name).write_bytes(data)
            self.build.append(sha256(data).hexdigest())

    def stage(self, name, lines=(1, 0), branches=(0, 1), line=5, offset=6):
        folder = self.root / name
        folder.mkdir()
        docs = {'Pbrt.dll': {}, 'Pbrt.Cmd.dll': {}}
        for i, file in enumerate(('A.cs', 'B.cs')):
            source = str(host.ROOT / 'cs/src/Pbrt' / file)
            branch = dict(Line=line, Offset=offset, EndOffset=10, Path=0, Ordinal=0, Hits=branches[i])
            body = dict(Lines={str(line): lines[i]}, Branches=[branch])
            docs['Pbrt.dll'][source] = {'T': {'.cctor': body}}
        report = host.coverlet_summary(docs)
        # Historical coverage.json files added up the per-file method counts.
        report['totals']['functions'] = host.coverage(2, sum(n > 0 for n in lines))
        report.update(port='cs', bits=32, build=self.build)
        (folder / 'coverage.json').write_text(json.dumps(report))
        (folder / 'coverlet.json').write_text(json.dumps(docs))
        return folder

    def test_method_identity(self):
        for lines in [(1, 0), (0, 1), (1, 1), (0, 0)]:
            folder = self.stage(str(lines), lines)
            docs = json.loads((folder / 'coverlet.json').read_text())
            sample = next(iter(docs['Pbrt.dll'].values()))
            docs['Pbrt.Cmd.dll'][str(host.ROOT / 'cs/src/Pbrt.Cmd/Program.cs')] = {
                'T': sample['T'], 'U': sample['T']}
            report = host.coverlet_summary(docs, {})
            self.assertEqual(report['totals']['functions'], host.coverage(3, any(lines) + lines[0] * 2))
            self.assertEqual([r['summary']['functions']['count'] for r in report['files']], [1, 1, 2])
            self.assertEqual(report['totals']['lines']['count'], 4)
            self.assertEqual(report['totals']['branches']['count'], 4)

    def test_recount_preserves_raw_data_and_file_counts(self):
        from compare import compare_files

        paths = [self.stage('base', (0, 0)), self.stage('extra', (1, 1), (1, 1))]
        original = {p: p.read_bytes() for folder in paths for p in folder.iterdir()}
        args = ['host.py', 'recount-cs', *map(str, paths)]
        with patch.object(sys, 'argv', args), redirect_stdout(io.StringIO()) as stdout:
            host.main()
        before, after = json.loads(stdout.getvalue())
        self.assertEqual(before['totals']['functions'], host.coverage(1, 0))
        self.assertEqual(after['totals']['functions'], host.coverage(1, 1))
        self.assertEqual(after['totals']['lines'], host.coverage(2, 2))
        self.assertEqual(after['totals']['branches'], host.coverage(2, 2))
        table = compare_files(*(folder / 'coverage.json' for folder in paths))
        self.assertIn('| functions | 0/1 | 1/1 | 1 | 0 |', table)
        self.assertIn('| branches | 1/2 | 2/2 | 1 | 0 |', table)
        self.assertEqual(original, {p: p.read_bytes() for folder in paths for p in folder.iterdir()})

    def test_recount_checks_identity_and_previous_hits(self):
        base = self.stage('base')
        changes = [dict(line=8), dict(offset=7), dict(lines=(0, 1)), dict(branches=(1, 0))]
        for i, kwargs in enumerate(changes):
            with self.subTest(kwargs=kwargs), self.assertRaisesRegex(ValueError, 'changed|lost'):
                host.recount_cs([base, self.stage(str(i), **kwargs)])
        self.build[0] = 'different'
        with self.assertRaisesRegex(ValueError, 'same C# build'):
            host.recount_cs([base, self.stage('other')])
        docs = json.loads((base / 'coverlet.json').read_text())
        docs['Pbrt.dll'].popitem()
        (base / 'coverlet.json').write_text(json.dumps(docs))
        with self.assertRaisesRegex(ValueError, 'file summaries'):
            host.recount_cs([base])

    def test_distinct_source_locations_are_required_for_repeated_edges(self):
        docs = json.loads((self.stage('base') / 'coverlet.json').read_text())
        method = next(iter(docs['Pbrt.dll'].values()))['T']['.cctor']
        branches = method['Branches']
        branches.append(dict(branches[0], Line=7))
        self.assertEqual(host.coverlet_summary(docs, {})['totals']['branches']['count'], 3)
        branches.append(branches[0])
        with self.assertRaisesRegex(ValueError, 'Duplicate Coverlet branch'):
            host.coverlet_summary(docs, {})

    def test_merge_legacy_summary(self):
        out = self.root / 'new'
        base, extra = self.stage('base'), self.stage('merged', (1, 1), (1, 1))
        args = SimpleNamespace(port='cs', bits=32, renderer=self.renderer, out=out, merge=base)

        def collect(argv, check):
            self.assertEqual(argv[argv.index('--merge-with') + 1], base / 'coverlet.json')
            (out / 'coverlet.json').write_bytes((extra / 'coverlet.json').read_bytes())
            (out / 'manifest.json').write_text(json.dumps(dict(frames=1, rgb_sha256='abc')))

        with patch.object(host.subprocess, 'run', side_effect=collect), redirect_stdout(io.StringIO()):
            host.run(args, [])
        report = json.loads((out / 'coverage.json').read_text())
        self.assertEqual(report['totals']['functions'], host.coverage(1, 1))
        self.assertEqual(report['files'], json.loads((extra / 'coverage.json').read_text())['files'])


if __name__ == '__main__':
    unittest.main()
