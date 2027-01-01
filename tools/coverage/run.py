#!/usr/bin/env python3
"""Exercise one renderer once per primary case/seed, recording decoded RGB."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_render_parity import SHUTTER_CASES, check_mask, difference, select
from check_sppm import render
from render_cases import cases, write_maps


def exercise(case, renderer, reference, timeout):
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        write_maps(root)
        for name, data in case.files:
            (root / name).write_bytes(data if isinstance(data, bytes) else data.encode('utf-8'))
        (root / 'scene.pbrt').write_text(case.text, encoding='utf-8')

        def frame(exe, seed):
            return render(exe, root, 1, *case.size, seed=seed, flags=('--quiet', *case.flags),
                          allow_black=case.name.startswith(SHUTTER_CASES), timeout=timeout)

        rows = []
        for seed in case.seeds:
            try:
                image = frame(renderer, seed)
                if case.mask:
                    check_mask(image, case.mask)
                if reference:
                    error = difference(frame(reference, seed), image, *case.size)
                    if error:
                        raise ValueError(error)
            except Exception as exc:
                raise RuntimeError(f'{case.name} seed={seed}: {exc}') from exc
            rows.append([case.name, seed, *case.size, sha256(image).hexdigest()])
        return rows


def digest(rows):
    # Include dimensions, names and seeds, so a different selection cannot pass.
    return sha256(json.dumps(sorted(rows), separators=(',', ':')).encode()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('--reference', type=Path, help='also check each frame against this build')
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--fp64', action='store_true')
    parser.add_argument('--case', action='append', default=[], help='repeatable case name or glob')
    parser.add_argument('--jobs', type=int, default=1)
    parser.add_argument('--timeout', type=int, default=120, help='seconds per render')
    args = parser.parse_args()
    if args.jobs < 1 or args.timeout < 1:
        parser.error('jobs and timeout must be positive')
    renderer = args.renderer.resolve(strict=True)
    reference = args.reference and args.reference.resolve(strict=True)
    if reference and reference.samefile(renderer):
        parser.error('reference and candidate must be distinct')
    selected = select(cases(args.fp64), args.case)
    if len({case.name for case in selected}) != len(selected):
        parser.error('duplicate case names')

    def run(case):
        return exercise(case, renderer, reference, args.timeout)

    rows = []
    with ThreadPoolExecutor(args.jobs) as pool:
        for index, frames in enumerate(pool.map(run, selected), 1):
            rows.extend(frames)
            if index % 100 == 0:
                print(f'{index}/{len(selected)} cases, {len(rows)} frames', flush=True)
    summary = dict(precision=64 if args.fp64 else 32, cases=len(selected),
                   frames=len(rows), rgb_sha256=digest(rows))
    args.manifest.write_text(json.dumps(dict(summary, images=sorted(rows)), indent=2) + '\n',
                             encoding='utf-8')
    print(json.dumps(summary), flush=True)


if __name__ == '__main__':
    main()
