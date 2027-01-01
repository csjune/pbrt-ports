#!/usr/bin/env python3
"""Fetch or verify the pinned files required by selected scenes and variants."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPException
from pathlib import Path
from shutil import copyfileobj
from tempfile import TemporaryDirectory
from time import sleep
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import urlopen

import production


def fetch(scenes, patterns, jobs=8, timeout=120, *, inputs=(), offline=False):
    if inputs:
        if patterns or set(inputs) - production.SOURCES.keys():
            raise ValueError('Use either case patterns or named inputs from the pinned list')
        selected = sorted(set(inputs))
    else:
        selected = sorted({case.scene for case in production.select(production.CASES, patterns)})
    scenes = scenes.resolve()
    seen, missing = set(), []

    def cache_path(relative):
        target = scenes / relative
        if target.resolve() != target:
            raise ValueError(f'{relative}: symlink in scene cache')
        return target

    if offline:
        def check(paths):
            absent = [p for p in sorted(paths - seen) if not cache_path(p).is_file()]
            if absent:
                raise ValueError(f'{len(absent)} missing files, first: {absent[0].as_posix()}')
            seen.update(paths)

        for scene in selected:
            production.load(scenes, scene, prepare=check)
        return len(seen), 0

    scenes.mkdir(parents=True, exist_ok=True)
    # Stage on the same filesystem so publication can never overwrite a file.
    with TemporaryDirectory(dir=scenes) as temp, ThreadPoolExecutor(jobs) as pool:
        stage = Path(temp)

        def download(relative):
            url = (f'https://raw.githubusercontent.com/mmp/pbrt-v4-scenes/'
                   f'{production.REVISION}/{quote(relative.as_posix())}')
            with (stage / relative).open('xb') as dst:
                for attempt in range(3):
                    try:
                        with urlopen(url, timeout=timeout) as src:
                            copyfileobj(src, dst, 1 << 20)
                        return
                    except (URLError, HTTPException, TimeoutError, ConnectionError) as exc:
                        if attempt == 2 or (isinstance(exc, HTTPError) and exc.code < 500 and exc.code != 429):
                            raise
                        dst.seek(0)
                        dst.truncate()
                        sleep(2 ** attempt)

        def prepare(paths):
            batch = []
            for relative in sorted(paths - seen):
                cached = cache_path(relative)
                target = stage / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                if cached.is_file():
                    target.hardlink_to(cached)
                elif cached.exists():
                    raise ValueError(f'{relative}: expected a regular file')
                else:
                    batch.append(relative)
            list(pool.map(download, batch))
            seen.update(paths)
            missing.extend(batch)

        for scene in selected:
            production.load(stage, scene, prepare=prepare)

        # All selected roots and asset sets passed the renderer's SHA-256 checks.
        for relative in missing:
            target = cache_path(relative)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.hardlink_to(stage / relative)

    return len(seen), len(missing)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scenes', type=Path, required=True, help='local scene cache directory')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--case', action='append', default=[], help='repeatable case name or glob')
    group.add_argument('--input', action='append', default=[], choices=sorted(production.SOURCES),
                       help='original scene to check, repeatable instead of --case')
    parser.add_argument('--offline', action='store_true', help='read only, fail on missing files')
    parser.add_argument('--jobs', type=int, default=8, help='parallel downloads')
    parser.add_argument('--timeout', type=int, default=120, help='socket timeout in seconds')
    args = parser.parse_args()
    if args.jobs < 1 or args.timeout < 1:
        parser.error('jobs and timeout must be positive')
    try:
        count, fetched = fetch(args.scenes, args.case, args.jobs, args.timeout,
                               inputs=args.input, offline=args.offline)
    except (OSError, ValueError, HTTPException) as exc:
        parser.error(str(exc))
    print(f'Verified {count} files, downloaded {fetched}, reused {count - fetched}')


if __name__ == '__main__':
    main()
