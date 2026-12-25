#!/usr/bin/env python3
"""Collect fresh, build-local IR counts from a renderer, never from user renders."""

import argparse
import hashlib
import os
from pathlib import Path
import subprocess as sp
import tempfile


def train(port, renderer, scenes, profile, profdata, header=None):
    renderer = renderer.resolve()
    profile.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=profile.parent) as tmp:
        work = Path(tmp).resolve()
        inputs = []
        for i, scene in enumerate(scenes):
            raw = work / f'{i}.profraw'
            image = work / f'{i}.pfm'
            cmd = [renderer, '--quiet', '--nthreads', '1', '--seed', '0', '--spp', '4',
                   '--compact-meshes', '--outfile', image, scene.resolve()]
            if port in ('c', 'll', 'v4z'):
                # The freestanding profile writer needs an inherited descriptor,
                # not a CRT filename. Pass every argument literally, even spaces.
                cmd = ['/bin/sh', '-c', 'exec "$@" 9>"$LLVM_PROFILE_FILE"', 'train', *cmd]
            sp.run(cmd, cwd=work, env=dict(os.environ, LLVM_PROFILE_FILE=str(raw)), check=True)
            if not raw.stat().st_size or not image.stat().st_size:
                raise RuntimeError(f'empty training output for {scene}')
            inputs.append(raw)
        merged = work / 'merged.profdata'
        sp.run([profdata, 'merge', *inputs, '-o', merged], check=True)
        if not merged.stat().st_size:
            raise RuntimeError('empty merged profile')
        merged.replace(profile)
        if header:
            # Clang does not put -fprofile-use in a C++ depfile. Invalidate all
            # consumers of the previous ProfileSummary, even at the same path.
            stamp = work / 'profile.h'
            digest = hashlib.sha256(profile.read_bytes()).hexdigest()
            stamp.write_text(f'// LLVM PGO profile SHA256: {digest}\n')
            stamp.replace(header)
    print(f'PGO: trained {port} on {len(inputs)} scenes -> {profile}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('port', choices=('c', 'll', 'v4o', 'v4z'))
    parser.add_argument('renderer', type=Path)
    parser.add_argument('profile', type=Path)
    parser.add_argument('scenes', type=Path, nargs='+')
    parser.add_argument('--profdata', default='llvm-profdata')
    parser.add_argument('--header', type=Path)
    args = parser.parse_args()
    train(args.port, args.renderer, args.scenes, args.profile, args.profdata, args.header)
