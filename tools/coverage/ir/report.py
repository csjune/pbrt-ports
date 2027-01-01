#!/usr/bin/env python3
"""Union selected hit directories for a single build and emit JSON coverage."""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path


def merge(data, directories):
    hits = bytearray(data['size'])
    for directory in directories:
        profile = directory / (data['key'] + '.hits')
        raw = profile.read_bytes()
        if len(raw) != len(hits) or not any(raw) or max(raw) > 1:
            raise ValueError(f'invalid or empty hit map: {profile}')
        # A hit in another run must not legitimize an orphaned block or edge.
        for fn in data['functions']:
            blocks = fn['blocks']
            entered = raw[blocks[0][0]]
            for index, line, _, _, arms in blocks:
                if raw[index] and not entered:
                    raise ValueError(f"{profile}: hit in an unentered function: {fn['name']}")
                if arms and not raw[index] and any(raw[index + 1:index + 1 + len(arms)]):
                    raise ValueError(f"{profile}: outcome hit in an unentered block: {fn['name']}:{line}")
        for i, value in enumerate(raw):
            hits[i] |= value
    return hits


def stats(metrics):
    result = {}
    for key in ('functions', 'blocks', 'branches', 'full_decisions', 'ir_instructions_in_blocks'):
        count = metrics[key]
        covered = metrics[key + '_covered']
        result[key] = dict(covered=covered, count=count,
                           percent=round(100 * covered / count, 4) if count else None)
    return result


def summarize(data, hits, details=False):
    metrics = defaultdict(Counter)
    gaps = []
    for fn in data['functions']:
        blocks = fn['blocks']
        entered = hits[blocks[0][0]]
        file = metrics[fn['file']]
        file['functions'] += 1
        file['functions_covered'] += entered
        missed, partial = [], []
        for index, line, instructions, terminator, arms in blocks:
            visited = hits[index]
            file['blocks'] += 1
            file['blocks_covered'] += visited
            file['ir_instructions_in_blocks'] += instructions
            file['ir_instructions_in_blocks_covered'] += visited * instructions
            if not visited:
                missed.append(line)
            if arms:
                outcomes = hits[index + 1:index + 1 + len(arms)]
                file['branches'] += len(arms)
                file['branches_covered'] += sum(outcomes)
                file['full_decisions'] += 1
                file['full_decisions_covered'] += all(outcomes)
                if not all(outcomes):
                    partial.append(dict(ir_line=terminator, missing=[
                        arm for arm, hit in zip(arms, outcomes) if not hit]))
        if details and (missed or partial):
            gaps.append(dict(filename=fn['file'], declaration=fn['declaration'], name=fn['name'],
                             entered=bool(entered), ir_file=fn['ir'], missed_ir_blocks=missed,
                             incomplete_decisions=partial))
    total = Counter()
    files = []
    for filename, metrics_for_file in sorted(metrics.items()):
        total.update(metrics_for_file)
        files.append(dict(filename=filename, summary=stats(metrics_for_file)))
    result = dict(port=data['port'], bits=data['precision'], profile=data['key'],
                  totals=stats(total), files=files)
    if details:
        result['gaps'] = gaps
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path, help='directory passed to build.py --out')
    parser.add_argument('directories', type=Path, nargs='+', help='IR_COVERAGE_DIR values')
    parser.add_argument('--details', action='store_true', help='include per-function gaps')
    parser.add_argument('-o', '--output', type=Path)
    args = parser.parse_args()
    data = json.loads((args.build / 'map.json').read_text())
    hits = merge(data, args.directories)
    text = json.dumps(summarize(data, hits, args.details), indent=2)
    if args.output:
        args.output.write_text(text + '\n')
    else:
        print(text)


if __name__ == '__main__':
    main()
