#!/usr/bin/env python3
"""Compare saved CPU image manifests without rerendering either build."""

import argparse
import json
from pathlib import Path
import re

from production import CASES
from run import SUITES, digest


def inventory(suite, bits):
    if suite == 'production':
        return {(case.name, case.seed): case.size for case in CASES}
    return {(case.name, seed): case.size for case in SUITES[suite](bits == 64)
            for seed in case.seeds}


def validate(data, suite=None):
    bits = data['precision']
    if type(bits) is not int or bits not in (32, 64):
        raise ValueError('Expected precision 32 or 64')
    rows = data['images']
    if not isinstance(rows, list) or not rows:
        raise ValueError('No image rows')
    images = {}
    for row in rows:
        if not isinstance(row, list) or len(row) != 5:
            raise ValueError('Invalid image row')
        name, seed, width, height, rgb = row
        if (not isinstance(name, str) or not name or type(seed) is not int
                or type(width) is not int or type(height) is not int or min(width, height) <= 0
                or not isinstance(rgb, str) or not re.fullmatch('[0-9a-f]{64}', rgb)):
            raise ValueError(f'Invalid image record for {name!r}')
        if (name, seed) in images:
            raise ValueError(f'Duplicate {name} seed={seed}')
        images[name, seed] = width, height, rgb
    if (type(data['frames']) is not int or data['frames'] != len(images)
            or type(data['cases']) is not int or data['cases'] != len({k[0] for k in images})):
        raise ValueError('Case or frame count does not match image rows')
    if digest(rows) != data['rgb_sha256']:
        raise ValueError('Stale RGB digest')
    if suite and {k: v[:2] for k, v in images.items()} != inventory(suite, bits):
        raise ValueError(f'Expected the complete FP{bits} {suite} workload')
    diagnostics = data.get('diagnostics', {})
    if 'diagnostics' in data:
        if (not isinstance(diagnostics, dict)
                or diagnostics.get('pfm_precision') is not True
                or diagnostics.get('spectral_sppm_rejected') is not True
                or not all(diagnostics.get(k) for k in ('exr', 'functions', 'roundtrip', 'conversions'))):
            raise ValueError('Incomplete diagnostics')
    # Reject non-finite diagnostics and retain the distinction between bool and int.
    return bits, images, json.dumps(diagnostics, sort_keys=True, allow_nan=False)


def compare(reference, candidate):
    bits, expected, checks = reference
    actual_bits, actual, actual_checks = candidate
    if bits != actual_bits:
        raise ValueError(f'FP{bits} reference, FP{actual_bits} candidate')
    for name, seed in sorted(expected.keys() | actual.keys()):
        key = name, seed
        if expected.get(key) != actual.get(key):
            raise ValueError(f'{name} seed={seed}: expected {expected.get(key)}, got {actual.get(key)}')
    if checks != actual_checks:
        left, right = json.loads(checks), json.loads(actual_checks)
        changed = [k for k in sorted(left.keys() | right.keys())
                   if k not in left or k not in right or json.dumps(left[k]) != json.dumps(right[k])]
        raise ValueError('Diagnostics differ: ' + ', '.join(changed))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', type=Path)
    parser.add_argument('candidates', type=Path, nargs='+')
    parser.add_argument('--suite', choices=(*SUITES, 'production'),
                        help='also check the complete case, seed and size inventory')
    args = parser.parse_args()
    seen = []
    for path in [args.reference, *args.candidates]:
        try:
            if any(path.samefile(previous) for previous in seen):
                raise ValueError('Provide distinct manifest files')
            data = json.loads(path.read_text(encoding='utf-8'))
            record = validate(data, args.suite)
            if not seen:
                reference = record
            else:
                compare(reference, record)
                print(f'{path}: FP{record[0]} {len(record[1])} matching frames'
                      + (' and diagnostics' if 'diagnostics' in data else ''))
            seen.append(path)
        except (KeyError, TypeError, ValueError, OSError) as exc:
            parser.error(f'{path}: {exc}')


if __name__ == '__main__':
    main()
