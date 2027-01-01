"""Check grid translation controls and spectral SPPM diagnostics without rendering."""

import gzip
from pathlib import Path
import re
import struct
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from conversions import convert, grid
from check_film_cli import check_spectral_sppm


class ConversionTests(unittest.TestCase):
    def test_grid(self):
        text = grid()
        points = re.search(r'"point3 P" \[([^]]+)]', text)[1]
        self.assertEqual(len(points.split()), 121 * 3)
        indices = list(map(int, re.search(r'"integer indices" \[([^]]+)]', text)[1].split()))
        self.assertEqual(len(indices), 600)
        self.assertEqual(set(indices), set(range(121)))

    def test_roundtrips(self):
        pixels = b''.join(struct.pack('<3f', *([float(6 <= x < 26 and 2 <= y < 22)] * 3))
                          for y in range(24) for x in range(32))
        seen = []
        count = 200
        format_text = True

        def translate(cmd, cwd, **kwargs):
            option = cmd[-2]
            text = cmd[-1].read_text()
            if option == '--format' and format_text:
                text = text.replace('Film    ', 'Film ')
            if option == '--upgrade':
                self.assertIn('"matte" "rgb Kd"', text)
                text = grid()
            if option == '--toply':
                self.assertNotIn('PLY_PREFIX', kwargs['env'])
                (cwd / 'mesh_00001.ply').write_bytes(f'ply\nelement face {count}\nend_header\n'.encode())
                text = 'Shape "plymesh" "string filename" "mesh_00001.ply"'
            seen.append(option)
            return subprocess.CompletedProcess(cmd, 0, text.encode(), b'')

        def render(_, root, *args, **kwargs):
            if 'Include ' in (root / 'scene.pbrt').read_text():
                self.assertEqual(gzip.decompress((root / 'grid.pbrt.gz').read_bytes()),
                                 grid().split('WorldBegin\n')[1].encode())
                seen.append('gzip')
            return pixels

        with patch('conversions.subprocess.run', side_effect=translate):
            with patch('conversions.render', side_effect=render):
                self.assertEqual(convert('pbrt', 2)['hits'], 400)
                self.assertEqual(seen, ['gzip', '--format', '--upgrade', '--toply'])
                count = 100
                with self.assertRaisesRegex(ValueError, '200 faces'):
                    convert('pbrt', 2)
                format_text = False
                with self.assertRaisesRegex(ValueError, 'unchanged'):
                    convert('pbrt', 2)
            with patch('conversions.render', side_effect=[pixels, bytes(len(pixels))]):
                with self.assertRaisesRegex(ValueError, 'gzip: 400/768 pixels differ'):
                    convert('pbrt', 2)

    def test_spectral_rejection(self):
        message = b'spectral.pbrt:5:0: Error: SPPM does not support spectral film.'
        for failure in ('ok', 'abort', 'missing-location', 'file'):
            seen = []

            def reject(cmd, **kwargs):
                seen.append('LightSource' in cmd[-1].read_text())
                code, stderr = 1, message
                if len(seen) == 2:
                    if failure == 'abort':
                        code = -6
                    elif failure == 'missing-location':
                        stderr = message.partition(b'Error: ')[2]
                    elif failure == 'file':
                        cmd[-2].touch()
                return subprocess.CompletedProcess(cmd, code, b'', stderr)

            with TemporaryDirectory() as root, patch('check_film_cli.subprocess.run', side_effect=reject):
                if failure == 'ok':
                    check_spectral_sppm('pbrt', Path(root), True)
                else:
                    with self.assertRaisesRegex(ValueError, 'dark spectral SPPM'):
                        check_spectral_sppm('pbrt', Path(root), True)
            self.assertEqual(seen, [True, False])


if __name__ == '__main__':
    unittest.main()
