#!/usr/bin/env python3
"""Report the union of profiles from a single instrumented renderer."""

from __future__ import annotations

import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile


def metric(covered, count):
    return dict(covered=covered, count=count, percent=100 * covered / count if count else 0.0)


def clang_report(build, profiles, manifest, gaps):
    # Include the portable CPU math headers shared with v4o. Exclude vendored
    # implementation headers even when a project translation unit includes them.
    port = manifest['port']
    source = 'c/src' if port == 'c' else 'cpp/src/(pbrt|codec|sys)'
    pattern = f'^/pbrt-ports/({source}|data/math/cpu)/'
    with tempfile.TemporaryDirectory() as folder:
        merged = Path(folder) / 'profile.profdata'
        for profile in profiles:
            ids = subprocess.check_output(
                ['llvm-profdata', 'show', '--binary-ids', profile], text=True)
            if ids.split('Binary IDs:')[-1].split() != [manifest['build_id']]:
                raise ValueError(f'Profile from a different build: {profile}')
        subprocess.run(['llvm-profdata', 'merge', '-sparse', *profiles, '-o', merged], check=True)
        flags = ['--summary-only'] if gaps is None else ['--skip-expansions']
        data = json.loads(subprocess.check_output(
            ['llvm-cov', 'export', build / 'pbrt', f'--instr-profile={merged}',
             f'--include-filename-regex={pattern}', *flags]))['data'][0]
    files = []
    for entry in data['files']:
        path = entry['filename'].removeprefix('/pbrt-ports/')
        files.append(dict(filename=path, summary=entry['summary']))
        if gaps is not None:
            # Aggregate template instantiations at the same source location.
            arms = defaultdict(set)
            for start, col, end, end_col, yes, no, *_ in entry['branches']:
                seen = arms[(start, col, end, end_col)]
                if yes:
                    seen.add('true')
                if no:
                    seen.add('false')
            for (line, col, _, _), seen in arms.items():
                if len(seen) == 1:
                    gaps['partial_branches'].append(dict(filename=path, line=line, column=col,
                                                         missed=sorted({'true', 'false'} - seen)))
    if gaps is not None:
        paths = {entry['filename'] for entry in data['files']}
        functions = {}
        for function in data['functions']:
            path = function['filenames'][0]
            if path not in paths:
                continue
            row, col = function['regions'][0][:2]
            key = (path, row, col)
            if key not in functions or function['count']:
                functions[key] = function
        for (path, row, col), function in sorted(functions.items()):
            if not function['count']:
                gaps['uncovered_functions'].append(dict(filename=path.removeprefix('/pbrt-ports/'),
                                                        line=row, column=col, name=function['name']))
    return dict(totals=data['totals'], files=files)


def zig_report(build, profiles, manifest, gaps):
    mapping = json.loads((build / 'map.json').read_text())
    identity = bytes.fromhex(manifest['build_id'])
    hits = bytearray(mapping['slots'])
    for path in profiles:
        raw = path.read_bytes()
        if not raw.startswith(identity) or len(raw) != len(hits) + len(identity):
            raise ValueError(f'Profile from a different build: {path}')
        raw = raw[len(identity):]
        if not any(raw) or max(raw) > 1:
            raise ValueError(f'Invalid or empty hit map: {path}')
        # Validate each run before the union can mask an orphaned block or edge.
        for function in mapping['functions']:
            entered = raw[function['blocks'][0]['slot']]
            for block in function['blocks']:
                index = block['slot']
                arms = block.get('arms')
                if raw[index] and not entered:
                    raise ValueError(f'Block hit without function entry: {path}, slot {index}')
                if arms and not raw[index] and any(raw[index + 1:index + 1 + len(arms)]):
                    raise ValueError(f'Branch hit without its block: {path}, slot {index}')
        for i, value in enumerate(raw):
            hits[i] |= value
    by_file = defaultdict(list)
    for function in mapping['functions']:
        by_file[function['file']].append(function)
    files = []
    for path, functions in sorted(by_file.items()):
        lines, covered = set(), set()
        fn_hit = block_count = block_hit = branch_count = branch_hit = 0
        for function in functions:
            entered = hits[function['blocks'][0]['slot']]
            fn_hit += entered
            if not entered and gaps is not None:
                gaps['uncovered_functions'].append(dict(filename=path, line=function['start'],
                                                        name=function['name']))
            for block in function['blocks']:
                index = block['slot']
                block_count += 1
                block_hit += hits[index]
                lines.update(block['lines'])
                if hits[index]:
                    covered.update(block['lines'])
                arms = block.get('arms', [])
                branch_count += len(arms)
                seen = hits[index + 1:index + 1 + len(arms)]
                branch_hit += sum(seen)
                if gaps is not None and any(seen) and not all(seen):
                    gaps['partial_branches'].append(dict(filename=path, name=function['name'],
                                                         line=block['line'], slot=index,
                                                         missed=[a for a, h in zip(arms, seen) if not h]))
        summary = dict(functions=metric(fn_hit, len(functions)), blocks=metric(block_hit, block_count),
                       branches=metric(branch_hit, branch_count), debug_lines=metric(len(covered), len(lines)))
        files.append(dict(filename=path, summary=summary))
    totals = {}
    for key in ('functions', 'blocks', 'branches', 'debug_lines'):
        rows = [f['summary'][key] for f in files]
        totals[key] = metric(sum(r['covered'] for r in rows), sum(r['count'] for r in rows))
    return dict(totals=totals, files=files)


def report(build, profiles, gaps=None):
    manifest = json.loads((build / 'build.json').read_text())
    files = ['pbrt', 'map.json'] if manifest['port'] == 'zig' else ['pbrt']
    if [sha256((build / f).read_bytes()).hexdigest() for f in files] != manifest['build']:
        raise ValueError('Instrumented executable or map has changed')
    reader = zig_report if manifest['port'] == 'zig' else clang_report
    data = reader(build, profiles, manifest, gaps)
    if not data['files'] or not data['totals']['functions']['covered']:
        raise ValueError('Coverage has no function hits')
    return {**manifest, **data}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path)
    parser.add_argument('profiles', type=Path, nargs='+')
    parser.add_argument('--output', '-o', type=Path, help='Summary JSON (default stdout)')
    parser.add_argument('--gaps', type=Path, help='Write missed functions and partial branches as JSON')
    args = parser.parse_args()
    gaps = dict(uncovered_functions=[], partial_branches=[]) if args.gaps else None
    result = report(args.build, args.profiles, gaps)
    if args.gaps:
        args.gaps.write_text(json.dumps(gaps, indent=2) + '\n')
    if args.output:
        args.output.write_text(json.dumps(result, indent=2) + '\n')
        print(json.dumps(result['totals']))
    else:
        print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
