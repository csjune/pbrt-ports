"""Sanity checks for the common workload and the hosted collectors."""

import unittest
from unittest.mock import patch

import host
from run import digest, exercise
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


if __name__ == '__main__':
    unittest.main()
