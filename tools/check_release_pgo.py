#!/usr/bin/env python3
"""CI smoke test for an automatically trained native Release renderer."""

import argparse
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile


def check(build, trainer, baseline):
    renderer = build / 'pbrt'
    summary = sp.check_output(['llvm-profdata', 'show', build / 'pgo/train.profdata'], text=True)
    if 'Instrumentation level: IR' not in summary or not re.search(r'Maximum function count: [1-9]', summary):
        raise ValueError('expected non-empty IR training counts')
    for binary, training in [(trainer, True), (renderer, False)]:
        sections = sp.check_output(['llvm-readobj', '--sections', binary], text=True)
        if ('__llvm_prf_cnts' in sections) != training:
            raise ValueError(f'unexpected instrumentation: {binary}')
        if not training and 'Name: .rela.text' in sections:
            raise ValueError(f'unexpected BOLT input: {binary}')

    # Compare a held-out fixture against a plain link (C/LL) or the strict
    # instrumented build (v4o). The final renderer must never write counts.
    scene = Path(__file__).resolve().parents[1] / 'll/tests/data/compact-meshes.pbrt'
    with tempfile.TemporaryDirectory() as tmp:
        reference = Path(tmp) / 'reference.pfm'
        output = Path(tmp) / 'release.pfm'
        counts = Path(tmp) / 'counts.profraw'
        args = ['--nthreads', '1', '--seed', '31', '--quiet', '--outfile']
        env = dict(os.environ, LLVM_PROFILE_FILE=str(counts))
        sp.run([baseline, *args, reference, scene], env=env, check=True, timeout=60)
        if baseline == trainer and not counts.stat().st_size:
            raise ValueError('empty training counts')
        counts.unlink(missing_ok=True)
        sp.run([renderer, *args, output, scene], env=env, check=True, timeout=60)
        if counts.exists() or output.read_bytes() != reference.read_bytes():
            raise ValueError('profile leak or different held-out PFM pixels')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path)
    parser.add_argument('trainer', type=Path)
    parser.add_argument('--baseline', type=Path, help='plain renderer, defaults to the trainer')
    args = parser.parse_args()
    check(args.build, args.trainer, args.baseline or args.trainer)
