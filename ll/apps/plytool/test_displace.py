"""Exercise the PLY read → triangulate → refine → write path in the actual CLI."""

import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest


_DEFAULT_EXE = 'plytool.exe' if os.name == 'nt' else 'plytool'
TOOL = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 and not sys.argv[1].startswith('-') else Path(__file__).resolve().parent / 'build' / _DEFAULT_EXE
VERTICES = [(0, 0, 0, .25, .25), (1, 0, 0, .75, .25), (1, 1, 0, .75, .75), (0, 1, 0, .25, .75)]
TRI = (3, 0, 1, 2, 17)
QUAD = (4, 0, 1, 2, 3, 42)


def fixture(fmt, faces, *, uv=True):
    vertices = VERTICES if uv else [v[:3] for v in VERTICES]
    uv_properties = 'property float u\nproperty float v\n' if uv else ''
    header = f'''ply
format {fmt} 1.0
element vertex 4
property float x
property float y
property float z
{uv_properties}element face {len(faces)}
property list uchar int vertex_indices
property int face_indices
end_header
'''.encode()
    if fmt == 'ascii':
        return header + b''.join((' '.join(map(str, row)) + '\n').encode()
                                 for row in (*vertices, *faces))
    order = '<' if fmt == 'binary_little_endian' else '>'
    return (header + b''.join(struct.pack(order + 'f' * len(v), *v) for v in vertices)
            + b''.join(struct.pack(order + 'B' + 'i' * (f[0] + 1), *f) for f in faces))


class FaceIDs(unittest.TestCase):
    def test_face_ids(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / 'flat.pfm').write_bytes(b'Pf\n1 1\n-1\n' + struct.pack('<f', 0))
            for fmt in ('ascii', 'binary_little_endian', 'binary_big_endian'):
                for faces in [(QUAD, TRI), (TRI, QUAD), (QUAD,), (TRI,)]:
                    with self.subTest(fmt=fmt, faces=faces):
                        (work / 'in.ply').write_bytes(fixture(fmt, faces))
                        subprocess.run([TOOL, 'displace', '--image', 'flat.pfm',
                                        '--edge-length', '1.1', '--outfile', 'out.ply',
                                        'in.ply'], cwd=work, check=True)
                        hdr, data = (work / 'out.ply').read_bytes().split(b'end_header\n', 1)
                        self.assertIn(b'property int face_indices', hdr)
                        nv = int(hdr.split(b'element vertex ')[1].splitlines()[0])
                        triangles = list(struct.iter_unpack('<B4i', data[nv * 8 * 4:]))
                        # Each triangle's diagonal bisects once, including both quad halves.
                        self.assertEqual([t[-1] for t in triangles],
                                         [17] * (2 * faces.count(TRI)) + [42] * (4 * faces.count(QUAD)))

    def test_displaced_midpoint(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            # Bottom row first in PFM. Sample pixel centers at u,v = .25 or .75.
            (work / 'map.pfm').write_bytes(b'Pf\n2 2\n-1\n' + struct.pack('<4f', .125, .375, .625, .875))
            (work / 'in.ply').write_bytes(fixture('ascii', [QUAD]))
            subprocess.run([TOOL, 'displace', '--image', 'map.pfm', '--scale', '2',
                            '--edge-length', '1.1', '--outfile', 'out.ply', 'in.ply'], cwd=work, check=True)
            hdr, data = (work / 'out.ply').read_bytes().split(b'end_header\n', 1)
            self.assertIn(b'element vertex 5\n', hdr)
            vertices = list(struct.iter_unpack('<8f', data[:5 * 32]))
            self.assertEqual([v[2] for v in vertices], [.25, .75, 1.75, 1.25, 1.0])
            self.assertEqual(vertices[-1][6:], (.5, .5))
            for v in vertices:
                for value, expected in zip(v[3:6], (-1 / 3, -2 / 3, 2 / 3)):
                    self.assertAlmostEqual(value, expected)

    def test_missing_uv(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / 'flat.pfm').write_bytes(b'Pf\n1 1\n-1\n' + struct.pack('<f', 0))
            (work / 'in.ply').write_bytes(fixture('ascii', [QUAD], uv=False))
            result = subprocess.run([TOOL, 'displace', '--image', 'flat.pfm',
                                     '--outfile', 'out.ply', 'in.ply'], cwd=work, capture_output=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn(b'Vertex uvs are currently required', result.stderr)
            self.assertFalse((work / 'out.ply').exists())


if __name__ == '__main__':
    unittest.main()
