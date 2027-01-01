#!/usr/bin/env python3
"""Compare two cumulative coverage reports from the same CPU renderer build."""

import argparse
from collections import Counter
import json
from pathlib import Path

from host import read_coverlet


def identity(report):
    port, bits = report['port'], report['bits']
    key = 'profile' if port in ('ll', 'minst') else 'build'
    if not report.get(key):
        raise ValueError(f'Missing {key} for {port} FP{bits}')
    return port, bits, report[key], report.get('build_id')


def change(before, after, metric, scope):
    a, b = before[metric], after[metric]
    old, new, total = a['covered'], b['covered'], a['count']
    if (not all(type(n) is int for n in (old, new, total, b['count'])) or
            total != b['count'] or not 0 <= old <= new <= total):
        raise ValueError(f'Inconsistent {metric} coverage in {scope}')
    return old, new, total


def files(report):
    # A linked C# source can appear in more than one assembly.
    counts = {}
    for entry in report['files']:
        name = entry['filename']
        counters = counts.setdefault(name, {})
        for key, metric in entry['summary'].items():
            if key in ('functions', 'lines', 'blocks', 'branches'):
                row = counters.setdefault(key, Counter())
                row['count'] += metric['count']
                row['covered'] += metric['covered']
    if not counts:
        raise ValueError('Missing file summaries')
    return counts


def compare(before, after, limit=8):
    if identity(before) != identity(after):
        raise ValueError('Expected the same renderer, precision and build')
    port, bits = before['port'], before['bits']
    unit = 'blocks' if port in ('ll', 'minst', 'zig') else 'lines'
    metrics = (unit, 'branches', 'functions')
    left, right = files(before), files(after)
    if left.keys() != right.keys():
        raise ValueError('Source files changed between measurements')
    rows = {name: {k: change(left[name], right[name], k, name) for k in metrics}
            for name in left}
    out = [f'## {port} FP{bits}', '',
           '| Metric | Baseline | Combined | Newly covered | Uncovered |',
           '|---|---:|---:|---:|---:|']
    for k in metrics:
        old, new, total = change(before['totals'], after['totals'], k, port)
        # The C# headline method count is deduplicated across partial types.
        if (port, k) != ('cs', 'functions'):
            sums = tuple(map(sum, zip(*(r[k] for r in rows.values()))))
            if sums != (old, new, total):
                raise ValueError(f'File summaries do not match {k} totals')
        out.append(f'| {k} | {old:,}/{total:,} | {new:,}/{total:,} | {new-old:,} | {total-new:,} |')
    for title, index in [('Newly covered', 0), ('Uncovered', 1)]:
        def delta(name):
            old, new, total = rows[name][unit]
            return (new - old, total - new)[index]

        selected = sorted((name for name in rows if delta(name)), key=lambda n: (-delta(n), n))
        if not selected or not limit:
            continue
        out += ['', f'### {title} {unit}', '',
                f'| File | {title} {unit} | Combined {unit} | Combined branches |',
                '|---|---:|---:|---:|']
        for name in selected[:limit]:
            _, covered, count = rows[name][unit]
            _, branches, outcomes = rows[name]['branches']
            out.append(f'| `{name}` | {delta(name):,} | {covered:,}/{count:,} | {branches:,}/{outcomes:,} |')
    return '\n'.join(out)


def compare_files(baseline, combined, limit=8):
    before, after = (json.loads(p.read_text()) for p in (baseline, combined))
    if before['port'] == after['port'] == 'cs':
        # Older reports counted initializers of partial types once per file.
        # Reuse the collector's validation of individual hits and merged totals.
        previous = None
        for path, data in ((baseline, before), (combined, after)):
            metrics, previous = read_coverlet(path.parent, previous, data)
            data.update(metrics)
    return compare(before, after, limit)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('combined', type=Path)
    parser.add_argument('--limit', type=int, default=8, help='files per list, 0 for totals only')
    args = parser.parse_args()
    if args.limit < 0:
        parser.error('limit must be nonnegative')
    try:
        print(compare_files(args.baseline, args.combined, args.limit))
    except (KeyError, ValueError, OSError) as e:
        parser.error(str(e))


if __name__ == '__main__':
    main()
