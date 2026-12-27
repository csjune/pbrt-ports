#!/usr/bin/env python3
"""Linux x64 perf/libdw smoke test. Not a timing or training run."""
import argparse
import bisect
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess as sp
import tempfile


def coverage(start, size, ranges):
    """Percentage covered by the union of clipped, half-open FDE ranges."""
    end = start
    total = 0
    for a, b in sorted(ranges):
        total += max(0, min(b, start + size) - max(a, end))
        end = max(end, b)
    return 100 * total / size


def output(*args):
    result = sp.run(args, text=True, capture_output=True, check=True, timeout=60)
    if re.search(r'lost [1-9]\d* (chunks|events|samples)', result.stderr, re.I):
        raise ValueError(result.stderr)
    return result.stdout


def metadata(exe):
    sections = output('readelf', '-SW', exe)
    match = re.search(r'\]\s+\.text\s+PROGBITS\s+(\w+)\s+(\w+)\s+(\w+)', sections)
    if not match:
        raise ValueError(f'No .text in {exe}')
    start, offset, size = (int(x, 16) for x in match.groups())
    with exe.open('rb') as f:
        f.seek(offset)
        digest = hashlib.sha256(f.read(size)).hexdigest()
    ranges = re.findall(r'FDE .*? pc=([0-9a-f]+)\.\.([0-9a-f]+)', output('readelf', '-wf', exe))
    percent = coverage(start, size, [(int(a, 16), int(b, 16)) for a, b in ranges])
    return dict(text_bytes=size, text_sha256=digest, symtab='.symtab ' in sections,
                cfi_percent=round(percent, 2))


def records(leaves, stacks):
    # perf script -G still reports IPs where libdw prints no frames.
    blocks = re.split(r'(?m)^ *([0-9]+(?:/[0-9]+)? +[0-9]+\.[0-9]+): *', stacks)[1:]
    for leaf, stamp, block in zip(leaves.splitlines(), blocks[::2], blocks[1::2], strict=True):
        if not leaf.strip().startswith(stamp + ':'):
            raise ValueError('mismatched perf TID or timestamp')
        frames = block.strip().splitlines()
        ip = leaf.split(':', 1)[1].split()[0]
        # A zero sampled IP cannot be attributed, even if a stack was captured.
        if int(ip, 16) == 0:
            continue
        if frames and frames[0].split()[0] != ip:
            raise ValueError('mismatched perf instruction address')
        yield leaf, frames[1:]


def analyze(leaves, stacks, exe):
    def symbols():
        for leaf, parents in records(leaves, stacks):
            if leaf.endswith(f'({exe})'):
                frames = [leaf.split(':', 1)[1], *parents]
                yield [f.split(maxsplit=1)[1].rsplit(' (', 1)[0] for f in frames]
    return summarize(symbols())


def analyze_jit(leaves, stacks, mapping, pid):
    # Linux perf may leave /memfd:doublemapper unresolved. Match only JIT
    # addresses in the PBRT assembly from the same process, not CLR stubs.
    ranges = []
    for row in mapping.splitlines():
        address, size, symbol = row.split(maxsplit=2)
        method = re.search(r'\[Pbrt\] (Pbrt\.[^(]+::[^ (]+)', symbol)
        if method:
            start = int(address, 16)
            ranges.append((start, start + int(size, 16), method[1]))
    ranges.sort()
    if any(b[0] < a[1] for a, b in zip(ranges, ranges[1:])):
        raise ValueError('overlapping JIT ranges; cannot determine lifetime')

    def lookup(text):
        ip = int(text, 16)
        index = bisect.bisect_right(ranges, ip, key=lambda r: r[0]) - 1
        if index >= 0 and ip < ranges[index][1]:
            return ranges[index][2]
        return '[unknown]'

    def symbols():
        for leaf, parents in records(leaves, stacks):
            if not leaf.strip().startswith(f'{pid}/'):
                raise ValueError('JIT map and recording PID mismatch')
            name = lookup(leaf.split(':', 1)[1])
            if name != '[unknown]':
                yield [name, *map(lookup, parents)]
    return summarize(symbols())


def summarize(chains):
    depths = []
    valid = 0
    example = []
    for names in chains:
        depths.append(len(names))
        if len(names) > 1 and all('[unknown]' not in f for f in names[:2]):
            valid += 1
            if len(names) > len(example):
                example = names
    if not depths:
        raise ValueError('no samples in the renderer')
    return dict(samples=len(depths), valid=valid, median=statistics.median(depths),
                example=[f[:120] for f in example[:5]])


def script(data, fields):
    args = ['perf', 'script', '-i', data, '-F', fields, '--no-inline', '--ns']
    return output(*args, '-G'), output(*args)


def collect(exe, work, size):
    data = work / 'perf.data'
    scene = Path(__file__).with_name('unwind.pbrt').resolve()
    sp.run(['perf', 'record', '--no-buildid-cache', '-F', '499', '-m', '2M', '-e', 'cpu_core/cycles/u',
            '--user-callchains', '--call-graph', f'dwarf,{size}', '-o', data, '--', exe,
            '--quiet', '--nthreads', '6', '--outfile', work / 'image.exr', scene],
           cwd=work, check=True, timeout=60)
    return analyze(*script(data, 'time,tid,ip,sym,dso'), exe)


def main():
    from bench_guard import benchmark_cpus
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path, help='native renderer, or perf.data with --jit-map')
    parser.add_argument('--jit-map', type=Path, help='offline .NET perf-PID.map for this recording')
    parser.add_argument('--stack', type=int, choices=[4096, 16384, 32768], default=32768)
    args = parser.parse_args()
    os.environ['DEBUGINFOD_URLS'] = ''
    exe = args.renderer.resolve(strict=True)
    if args.jit_map:
        match = re.fullmatch(r'perf-(\d+)\.map', args.jit_map.name)
        if not match:
            parser.error('expected perf-PID.map')
        stats = analyze_jit(*script(exe, 'pid,tid,time,ip'), args.jit_map.read_text(), int(match[1]))
        print(json.dumps(stats, indent=2))
        if not stats['valid']:
            raise SystemExit('no managed PBRT callers')
        return
    os.sched_setaffinity(0, benchmark_cpus())
    info = metadata(exe)
    with tempfile.TemporaryDirectory() as tmp:
        stats = collect(exe, Path(tmp), args.stack)
    print(json.dumps({**info, **stats}, indent=2))
    if not info['symtab'] or info['cfi_percent'] < 95 or stats['samples'] < 30 or \
            stats['valid'] < .90 * stats['samples'] or stats['median'] < 3:
        raise SystemExit('insufficient CFI, named callers, depth or sample count')


if __name__ == '__main__':
    main()
