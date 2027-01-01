#!/usr/bin/env python3
"""Exercise the collector, merge and hit maps with tiny deterministic renders."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from report import report

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from check_sppm import SCENE, decode_pfm


def frame(binary, folder, mode, profile=None):
    folder.mkdir()
    text = SCENE.format(iterations=2, photons=427, radius=1)
    if mode != 'sppm':
        text = '\n'.join('Integrator "path" "integer maxdepth" 6' if line.startswith('Integrator ')
                         else line for line in text.splitlines()) + '\n'
    (folder / 'scene.pbrt').write_text(text)
    flags = ['--wavefront'] if mode == 'wave' else []
    env = os.environ.copy()
    env.pop('PBRT_COVERAGE', None)
    if profile:
        env['PBRT_COVERAGE'] = str(profile)
    subprocess.run([binary, *flags, '--nthreads', '1', '--seed', '0',
                    '--outfile', 'out.pfm', 'scene.pbrt'], cwd=folder, env=env, check=True,
                   stdout=subprocess.DEVNULL, timeout=60)
    return decode_pfm((folder / 'out.pfm').read_bytes(), 24, 16)


def check(build, reference, root):
    binary = build / 'pbrt'
    port = json.loads((build / 'build.json').read_text())['port']
    modes = ['sppm', 'path', 'wave']
    paths = [root / (mode + '.raw') for mode in modes]
    expected = {}
    for mode, profile in zip(modes, paths):
        expected[mode] = frame(binary, root / mode, mode, profile)
        if reference and expected[mode] != frame(reference, root / (mode + '-ref'), mode):
            raise ValueError(f'{mode} pixels differ from the reference')

    combined = root / 'combined.raw'

    def same_profile(mode):
        if frame(binary, root / (mode + '-shared'), mode, combined) != expected[mode]:
            raise ValueError(f'{mode} pixels changed while accumulating')

    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(same_profile, modes))
    single = report(build, paths[:1])
    gaps = dict(uncovered_functions=[], partial_branches=[])
    union = report(build, paths, gaps)
    shared = report(build, [combined])
    functions = union['totals']['functions']
    if functions['count'] - functions['covered'] != len(gaps['uncovered_functions']):
        raise ValueError('Missed functions inconsistent with summary')
    if not gaps['partial_branches'] or not union['totals']['branches']['covered']:
        raise ValueError('No branch data')
    for data in (union, shared):
        if data['totals']['functions']['covered'] <= single['totals']['functions']['covered']:
            raise ValueError('Additional renders did not cover additional functions')
    # Scheduling and startup may visit different runtime blocks. Compare the
    # renderer paths that must match for these fixed one-thread invocations.
    targets = {'c': ['integrators/sppm.c', 'integrators/path.c', 'integrators/wavefront.c'],
               'cpp': ['cpu/integrators.cpp', 'wavefront/integrator.cpp'],
               'zig': ['integrators/sppm.zig', 'integrators/path.zig', 'integrators/wavefront.zig']}
    for target in targets[port]:
        reports = [next(f['summary'] for f in r['files'] if f['filename'].endswith(target))
                   for r in (union, shared)]
        if reports[0] != reports[1] or not reports[0]['branches']['covered']:
            raise ValueError(f'{target} missing or inconsistent after file merge')
    if port == 'zig':
        mapping = json.loads((build / 'map.json').read_text())
        slot = next(b['slot'] for f in mapping['functions'] for b in f['blocks'] if b.get('arms'))
        damaged = bytearray(combined.read_bytes())
        damaged[32 + slot:34 + slot] = bytes([0, 1])
        invalid = root / 'inconsistent.raw'
        invalid.write_bytes(damaged)
        try:
            report(build, [invalid])
        except ValueError as exc:
            if 'Branch hit without its block' not in str(exc):
                raise
        else:
            raise ValueError('Branch hit accepted without its block')
    # A same-size unrelated file must be rejected before executing the CLI.
    bad = root / 'wrong.raw'
    bad.write_bytes(bytes(combined.stat().st_size))
    proc = subprocess.run([binary, '--help'], env={**os.environ, 'PBRT_COVERAGE': str(bad)},
                          capture_output=True, timeout=10)
    if proc.returncode != 125 or b'PBRT_COVERAGE' not in proc.stderr or any(bad.read_bytes()):
        raise ValueError('Mismatched profile was not rejected intact')
    print(f'{port} FP{union["bits"]} coverage OK (SPPM, path, wavefront, merge, shared file, mismatch)')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path)
    parser.add_argument('--reference', type=Path, help='Matching uninstrumented pbrt for exact RGB checks')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        check(args.build.resolve(), args.reference.resolve() if args.reference else None, Path(temp))


if __name__ == '__main__':
    main()
