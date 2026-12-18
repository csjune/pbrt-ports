"""Exercise the PLY read → triangulate → refine → write path in the actual CLI."""

from pathlib import Path
import struct
import subprocess
import tempfile
import unittest


TOOL = Path(__file__).resolve().parent / 'build' / 'plytool'
VERTICES = [(0, 0, 0, 0, 0), (1, 0, 0, 1, 0), (1, 1, 0, 1, 1), (0, 1, 0, 0, 1)]
TRI = (3, 0, 1, 2, 17)
QUAD = (4, 0, 1, 2, 3, 42)


def fixture(fmt, faces):
    header = f'''ply
format {fmt} 1.0
element vertex 4
property float x
property float y
property float z
property float u
property float v
element face {len(faces)}
property list uchar int vertex_indices
property int face_indices
end_header
'''.encode()
    if fmt == 'ascii':
        return header + b''.join((' '.join(map(str, row)) + '\n').encode()
                                 for row in (*VERTICES, *faces))
    order = '<' if fmt == 'binary_little_endian' else '>'
    return (header + b''.join(struct.pack(order + '5f', *v) for v in VERTICES)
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


if __name__ == '__main__':
    unittest.main()
