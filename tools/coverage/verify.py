#!/usr/bin/env python3
"""Compare saved CPU image manifests without rerendering either build."""

import argparse
import json
from pathlib import Path
import re

from production import CASES
from run import SUITES, digest
from outputs import CHANNELS, check_mse_curve
from check_function import CASES as FUNCTIONS


def inventory(suite, bits):
    if suite == 'production':
        return {(case.name, case.seed): case.size for case in CASES}
    return {(case.name, seed): case.size for case in SUITES[suite](bits == 64)
            for seed in case.seeds}


def is_digest(value):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{64}', value)


def check_diagnostics(data, bits):
    # Two equally truncated files must not pass simply because they agree.
    if (not isinstance(data, dict) or data.get('pfm_precision') is not True
            or data.get('spectral_sppm_rejected') is not True
            or not isinstance(data.get('conversions'), dict)
            or not isinstance(data.get('functions'), dict)
            or set(data['functions']) != FUNCTIONS.keys()):
        raise ValueError('Incomplete diagnostics')
    grid = data['conversions']
    if (grid.get('triangles') != 200 or grid.get('hits') != 400
            or not is_digest(grid.get('rgb_sha256'))):
        raise ValueError('Invalid conversion results')
    for name, rows in data['functions'].items():
        check_mse_curve(rows, name, bits == 64)
    for key, films in [('exr', CHANNELS), ('roundtrip', [None])]:
        expected = {(film, width) for film in films for width in (16, 32)}
        rows = data.get(key)
        if not isinstance(rows, list):
            raise ValueError(f'Missing {key} results')
        for row in rows:
            if not isinstance(row, dict) or not is_digest(row.get('sha256')):
                raise ValueError(f'Invalid {key} hash')
            film, width = row.get('film'), row.get('bits')
            if (film, width) not in expected:
                raise ValueError(f'Unexpected or duplicate {key} record')
            expected.remove((film, width))
            if key == 'exr' and row.get('channels') != CHANNELS[film]:
                raise ValueError(f'Wrong channels for {film}')
        if expected:
            raise ValueError(f'Incomplete {key} results')


def validate(data, suite=None):
    bits = data['precision']
    if type(bits) is not int or bits not in (32, 64):
        raise ValueError('Expected precision 32 or 64')
    if 'builds' in data:
        builds = data['builds']
        if (not isinstance(builds, dict) or 'renderer' not in builds
                or builds.keys() - {'renderer', 'reference'}):
            raise ValueError('Missing or unknown build identifiers')
        for files in builds.values():
            if (not isinstance(files, dict) or 'entry' not in files
                    or files.keys() - {'entry', 'command', 'library', 'instrumented'}
                    or not all(map(is_digest, files.values()))):
                raise ValueError('Invalid build hashes')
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
                or not is_digest(rgb)):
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
        check_diagnostics(diagnostics, bits)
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
