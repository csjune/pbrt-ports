#!/usr/bin/env python3
"""Compare generated CPU RGB-to-spectrum data, independently of runtime lookup."""
import argparse
from array import array
import math
from pathlib import Path
import re
import struct
import sys


def load(path: Path):
    """Read rgb2spec_opt output (.cpp from v4/v4o, little-endian binary otherwise)."""
    values = array('f')
    if path.suffix == '.cpp':
        with path.open(encoding='ascii') as stream:
            size = re.fullmatch(r'extern const int \w+_Res = (\d+);', next(
                (line.strip() for line in stream if '_Res =' in line), ''))
            if not size:
                raise ValueError(f'{path}: missing resolution')
            n = int(size[1])
            for line in stream:
                line = line.partition("//")[0]
                if line.startswith('extern const float'):
                    line = line.partition('=')[2]
                values.extend(map(float, line.translate(_DELIMITERS).split()))
    else:
        with path.open('rb') as stream:
            head = stream.read(4)
            if len(head) != 4:
                raise ValueError(f'{path}: missing resolution')
            n, = struct.unpack('<I', head)
            values.frombytes(stream.read())
            if sys.byteorder != 'little':
                values.byteswap()
    if n < 2 or len(values) != n + 9 * n**3 or not all(map(math.isfinite, values)):
        raise ValueError(f'{path}: invalid table dimensions or nonfinite data')
    if any(b <= a for a, b in zip(values[:n], values[1:n])):
        raise ValueError(f'{path}: non-increasing scale')
    return n, values


_DELIMITERS = str.maketrans('{},;', '    ')


def compare(reference, table):
    n, a = reference
    m, b = table
    if m != n:
        raise ValueError(f'resolutions differ: {n} and {m}')
    per_z = [0] * n
    for i in range(n, len(a)):
        if a[i] != b[i]:
            per_z[(i - n) // (3 * n * n) % n] += 1
    return sum(x != y for x, y in zip(a[:n], b[:n])), per_z


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', type=Path)
    parser.add_argument('tables', nargs='+', type=Path)
    args = parser.parse_args()
    reference = load(args.reference)
    failed = False
    for path in args.tables:
        nodes, counts = compare(reference, load(path))
        print(f'{path}: scale={nodes}, coefficients={sum(counts)}, per z={counts}')
        failed |= bool(nodes or any(counts))
    return int(failed)


if __name__ == '__main__':
    sys.exit(main())
