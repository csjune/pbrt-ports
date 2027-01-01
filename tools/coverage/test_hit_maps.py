"""Check profile integrity before cumulative bitmap reporting."""

import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from ir.report import merge, summarize
from native.report import zig_report


class HitMapTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        arms = ['yes', 'no']
        self.ir = dict(size=4, key='test', port='ll', precision=32, functions=[
            dict(name='f', file='f.ll', blocks=[[0, 1, 2, 2, arms], [3, 3, 1, 3, []]])])
        zig = dict(slots=4, functions=[dict(file='f.zig', name='f', blocks=[
            dict(slot=0, lines=[1, 2], arms=arms), dict(slot=3, lines=[3])])])
        (self.root / 'map.json').write_text(json.dumps(zig))

    def report(self, port, *maps):
        paths = []
        for i, hits in enumerate(maps):
            path = self.root / f'{port}-{i}'
            if port == 'zig':
                path.write_bytes(b'id' + bytes(hits))
            else:
                path.mkdir(exist_ok=True)
                (path / 'test.hits').write_bytes(bytes(hits))
            paths.append(path)
        if port == 'zig':
            return zig_report(self.root, paths, {'build_id': b'id'.hex()}, None)['totals']
        return summarize(self.ir, merge(self.ir, paths))['totals']

    def test_shared_paths_count_once(self):
        for port in ('zig', 'ir'):
            with self.subTest(port=port):
                totals = self.report(port, [1, 1, 0, 1], [1, 0, 1, 0])
                for key, n in [('functions', 1), ('blocks', 2), ('branches', 2)]:
                    self.assertEqual((totals[key]['covered'], totals[key]['count']), (n, n))

    def test_valid_profile_does_not_mask_invalid_hits(self):
        valid = [1, 1, 0, 1]
        for port in ('zig', 'ir'):
            for bad in ([0, 0, 1, 0], [0, 0, 0, 1], [0, 0, 0, 0], [1, 2, 0, 1]):
                for maps in ((valid, bad), (bad, valid)):
                    with self.subTest(port=port, maps=maps), self.assertRaises(ValueError):
                        self.report(port, *maps)


if __name__ == '__main__':
    unittest.main()
