#!/usr/bin/env python3
"""Check I/O and generated data from the LLVM and Minst companion tools."""

import argparse
import math
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

from check_rgb_tables import load


def density_grid():
    """A NanoVDB v32 float fog grid with one constant root tile."""
    data = bytearray(1032)
    name_hash = 0
    for byte in b'density':
        name_hash = 67 * name_hash + byte
    # One uncompressed grid, file metadata and name occupy the first 200 bytes.
    struct.pack_into('<8sIHHQQQ', data, 0, b'NanoVDB0', 32 << 21, 1, 0, 832, 832, name_hash)
    struct.pack_into('<I', data, 152, 8)
    struct.pack_into('<8s8s', data, 192, b'density', b'NanoVDB0')
    struct.pack_into('<IQ', data, 228, 1, 832)
    for offset in (532, 548, 564):
        struct.pack_into('<f', data, offset, 1)
    struct.pack_into('<II', data, 832, 2, 1)  # Fog volume, float values.
    struct.pack_into('<Q', data, 896, 64)    # Root offset from the tree.
    struct.pack_into('<Q', data, 928, 8)     # Active voxels.
    struct.pack_into('<4If', data, 948, 1, 1, 1, 1, 0.25)  # Upper bound, tile count, background.
    struct.pack_into('<If', data, 1016, 1, 0.625)         # Active tile, density.
    return data


def companions(binary, work):
    def run(name, *args, reject=False, payload=b'', diagnostic=None):
        proc = subprocess.run([binary(name), *args], cwd=work, capture_output=True,
                              timeout=120, input=payload)
        if proc.returncode != (1 if reject else 0):
            raise AssertionError(f'{name} {args} returned {proc.returncode}\n'
                                 f'{proc.stdout[:500]}\n{proc.stderr[:500]}')
        if diagnostic is not None:
            assert diagnostic in proc.stderr, (name, args, proc.stderr[:500])
        return proc.stdout.decode('utf-8')

    (work / 'tile.nvdb').write_bytes(density_grid())
    volume = run('nanovdb2pbrt', '--grid', 'density', 'tile.nvdb')
    assert re.findall(r'"integer n([xyz])"\s+(\d+)', volume) == [('x', '3'), ('y', '3'), ('z', '3')]
    values = re.search(r'"float density"\s*\[([^\]]+)\]', volume)
    assert values and list(map(float, values[1].split())) == [0.625] * 27
    run('nanovdb2pbrt', '--grid', 'absent', 'tile.nvdb', reject=True)

    (work / 'tri.ply').write_bytes(b'''ply
format ascii 1.0
element vertex 3
property float x
property float y
property float z
element face 1
property list uchar int vertex_indices
end_header
0 0 0
1 0 0
0 1 0
3 0 1 2
''')
    assert 'Triangle: 0 1 2' in run('plytool', 'cat', 'tri.ply')
    run('plytool', 'info', 'missing.ply', reject=True)

    strand = struct.pack('<4s4I5f88s12f', b'HAIR', 1, 4, 2, 3, .1, 0, 1, .5, 0, b'',
                         *(v for i in range(4) for v in (i, 0, 0)))
    (work / 'strand.hair').write_bytes(strand)
    message = b'Converted 3 strands.'
    run('cyhair2pbrt', 'strand.hair', 'curves.pbrt', diagnostic=message)
    curves = (work / 'curves.pbrt').read_text(encoding='ascii')
    assert curves.count('Shape "curve"') == 3
    assert not re.search(r'\b(nan|inf)\b', curves, re.IGNORECASE)
    assert run('cyhair2pbrt', 'strand.hair', '-', diagnostic=message).endswith(curves)
    (work / 'short.hair').write_bytes(strand[:4])
    run('cyhair2pbrt', 'short.hair', 'bad.pbrt', reject=True)

    run('rgb2spec_opt', '16', 'table.bin', 'sRGB')
    size, _ = load(work / 'table.bin')
    assert size == 16
    run('rgb2spec_opt', '0', 'bad.bin', reject=True)

    run('pspec', 'pmj02bn', '--npoints', '8', '--nsets', '2', '--resolution', '16',
        '--outbase', 'power')
    rows = (work / 'power.txt').read_text(encoding='ascii').splitlines()
    assert len(rows) == 7
    for i, row in enumerate(rows, 1):
        index, power = row.split()
        assert int(index) == i and 0 <= float(power) < math.inf
    run('imgtool', 'convert', '--outfile', 'pixel.pfm', 'power.exr')
    mode, shape, scale, blob = (work / 'pixel.pfm').read_bytes().split(b'\n', 3)
    assert mode == b'Pf' and shape == b'17 17' and float(scale) < 0
    pixels = struct.unpack('<289f', blob)
    assert all(math.isfinite(v) for v in pixels) and math.isclose(pixels[144], 8, abs_tol=1e-5)
    run('imgtool', 'info', 'missing.exr', reject=True)

    # Dyadic coordinates have the same representation in both input modes.
    points = [(i / 8, (3 * i % 8) / 8) for i in range(8)]
    second = [(x, y / 2) for x, y in points]

    def encode(mode, samples):
        if mode == 'dat':
            return ''.join(f'{x} {y}\r\n' for x, y in samples).encode('ascii')
        return b''.join(struct.pack('<ff', x, y) for x, y in samples)

    for mode in ('dat', 'binary'):
        args = ['stdin.' + mode, '--npoints', '8', '--resolution', '16']
        # Exercise the buffered reader across a set boundary, including
        # valid EOF after one set and truncation partway through the next.
        first = encode(mode, points)
        prefix = first + (b'#\r\n' if mode == 'dat' else b'')
        both = prefix + encode(mode, second)
        run('pspec', *args, '--nsets', '1', '--outbase', mode, payload=first)
        run('pspec', *args, '--nsets', '2', '--outbase', mode + '2', payload=both)
        for partial in (encode(mode, points[:4]), prefix + encode(mode, second[:4])):
            run('pspec', *args, '--nsets', '2', '--outbase', 'short', payload=partial,
                reject=True, diagnostic=b'Partial point set')
    for ext in ('txt', 'exr'):
        first = (work / f'dat.{ext}').read_bytes()
        both = (work / f'dat2.{ext}').read_bytes()
        assert first and both and first != both
        assert (work / f'binary.{ext}').read_bytes() == first
        assert (work / f'binary2.{ext}').read_bytes() == both

    # The output stream can exist and still refuse writes.
    if os.name == 'posix' and Path('/dev/full').is_char_device():
        for name, args, message in (
            ('nanovdb2pbrt', ['--grid', 'density', 'tile.nvdb'], b'write output failed'),
            ('cyhair2pbrt', ['strand.hair', '-'], b'Failed writing output'),
        ):
            with open('/dev/full', 'wb') as full:
                proc = subprocess.run([binary(name), *args], cwd=work, stdout=full,
                                      stderr=subprocess.PIPE, timeout=120)
            assert proc.returncode == 1 and message in proc.stderr, (name, proc.stderr[:500])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apps', type=Path, help='LLVM app directories, each with a build subdirectory')
    args = parser.parse_args()
    if not __debug__:
        parser.error('These checks require Python assertions')
    suffix = '.exe' if os.name == 'nt' else ''

    def binary(name):
        return (args.apps / name / 'build' / (name + suffix)).resolve(strict=True)

    with tempfile.TemporaryDirectory(prefix='llvm-cli-') as temp:
        companions(binary, Path(temp))
    print('All six LLVM companion CLI checks passed')


if __name__ == '__main__':
    main()
