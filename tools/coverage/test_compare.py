"""Tests for same-build coverage changes across the CPU collectors."""

from copy import deepcopy
import unittest

from compare import compare


def report(port, covered):
    key = 'blocks' if port in ('ll', 'minst', 'zig') else 'lines'

    def counts(n, hit):
        return {k: {'count': n, 'covered': hit} for k in (key, 'branches', 'functions')}

    data = dict(port=port, bits=32, totals=counts(30, sum(covered)),
                files=[dict(filename=f'{name}.src', summary=counts(10, hits))
                       for name, hits in zip('abc', covered)])
    if port in ('ll', 'minst'):
        data['profile'] = 'test-profile'
    else:
        data['build'] = ['test-binary']
    return data


class CompareTest(unittest.TestCase):
    def test_line_and_block_reports(self):
        for port in ('v4', 'v4o', 'cpp', 'cs', 'c', 'zig', 'll', 'minst'):
            with self.subTest(port=port):
                after = report(port, [2, 10, 5])
                after['files'].reverse()
                text = compare(report(port, [1, 2, 3]), after, limit=1)
                unit = 'blocks' if port in ('ll', 'minst', 'zig') else 'lines'
                for k in (unit, 'branches', 'functions'):
                    self.assertIn(f'| {k} | 6/30 | 17/30 | 11 | 13 |', text)
                self.assertIn('| `b.src` | 8 | 10/10 |', text)
                self.assertIn('| `a.src` | 8 | 2/10 |', text)
                self.assertNotIn('c.src', text)

    def test_partial_type_methods_are_counted_once_per_assembly(self):
        data = report('cs', [1, 1, 1])
        data['totals']['functions'] = dict(count=29, covered=2)
        text = compare(data, deepcopy(data), limit=0)
        self.assertIn('| functions | 2/29 | 2/29 | 0 | 27 |', text)
        self.assertNotIn('src', text)

    def test_incompatible_or_incomplete_measurements(self):
        for port, update in [('cpp', dict(build_id='different')), ('v4', dict(bits=64)),
                             ('cs', dict(build=['other'])), ('minst', dict(profile='')),
                             ('ll', dict(profile='new')), ('zig', dict(port='c'))]:
            with self.subTest(port=port, update=update):
                data = report(port, [1, 1, 0])
                with self.assertRaises(ValueError):
                    compare(data, {**data, **update})

    def test_detects_file_regression_even_if_total_rises(self):
        data = report('ll', [2, 0, 3])
        with self.assertRaisesRegex(ValueError, 'a.src'):
            compare(data, report('ll', [1, 8, 6]))
        for attr in ('count', 'covered'):
            other = report('ll', [3, 8, 6])
            other['totals']['branches'][attr] += 1
            with self.assertRaisesRegex(ValueError, 'branches'):
                compare(data, other)
        other = deepcopy(data)
        other['files'][1]['filename'] = 'new.src'
        with self.assertRaisesRegex(ValueError, 'Source files'):
            compare(data, other)


if __name__ == '__main__':
    unittest.main()
