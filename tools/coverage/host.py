#!/usr/bin/env python3
"""Collect Clang source profiles or Coverlet data for a dedicated CPU build."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def coverage(count, covered):
    return dict(count=count, covered=covered, percent=100 * covered / count if count else 0)


def coverlet_summary(documents, points=None):
    if set(documents) != {'Pbrt.Cmd.dll', 'Pbrt.dll'}:
        raise ValueError(f'Expected the renderer and CLI assemblies, found {list(documents)}')
    files, methods_hit = [], {}
    for module, sources in documents.items():
        for source, types in sources.items():
            # Coverlet counts sequence-point lines within each method. Different
            # methods on the same source line can therefore contribute separately.
            lines, branches, functions = [], [], []
            for type_name, methods in types.items():
                for signature, body in methods.items():
                    method = module, type_name, signature
                    for number, n in body['Lines'].items():
                        lines.append(n > 0)
                        if points is not None:
                            points[source, method, number] = n > 0
                    for b in body['Branches']:
                        branches.append(b['Hits'] > 0)
                        if points is not None:
                            # Lambdas can share IL offsets under a single constructor.
                            edge = (source, method, b['Line'], b['Offset'], b['EndOffset'],
                                    b['Path'], b['Ordinal'])
                            if edge in points:
                                raise ValueError(f'Duplicate Coverlet branch: {edge}')
                            points[edge] = b['Hits'] > 0
                    if body['Lines']:
                        hit = any(n > 0 for n in body['Lines'].values())
                        functions.append(hit)
                        # A partial type can initialize fields in several files.
                        methods_hit[method] = methods_hit.get(method, False) or hit
            summary = {k: coverage(len(v), sum(v)) for k, v in
                       [('lines', lines), ('branches', branches), ('functions', functions)]}
            filename = Path(source).relative_to(ROOT).as_posix()
            files.append(dict(filename=filename, summary=summary))
    totals = {'functions': coverage(len(methods_hit), sum(methods_hit.values()))}
    for key in ('lines', 'branches'):
        values = [f['summary'][key] for f in files]
        totals[key] = coverage(sum(v['count'] for v in values), sum(v['covered'] for v in values))
    return dict(totals=totals, files=files)


def read_coverlet(directory, previous=None, saved=None):
    def files(data):
        return sorted(data['files'], key=lambda entry: entry['filename'])

    points = {}
    report = coverlet_summary(json.loads((directory / 'coverlet.json').read_text()), points)
    if saved is not None and files(saved) != files(report):
        raise ValueError(f'Coverlet file summaries disagree with coverage.json in {directory}')
    if previous is not None:
        if points.keys() != previous.keys():
            raise ValueError('Coverlet sequence points or branches changed between stages')
        if any(hit and not points[key] for key, hit in previous.items()):
            raise ValueError('Coverlet merge lost previously covered lines or branches')
    return report, points


def recount_cs(directories):
    """Recount an existing cumulative series without changing the original reports."""
    previous = build = None
    results = []
    for directory in directories:
        saved = json.loads((directory / 'coverage.json').read_text())
        identity = saved['bits'], saved['build']
        if saved['port'] != 'cs' or (build is not None and identity != build):
            raise ValueError('Expected stages of the same C# build and precision')
        build = identity
        report, previous = read_coverlet(directory, previous, saved)
        results.append(dict(stage=directory.name, port='cs', bits=saved['bits'],
                            build=saved['build'], totals=report['totals']))
    return results


def clang_summary(port, exe, out, previous):
    profiles = list(out.glob('*.profraw'))
    if not profiles:
        raise ValueError('The renderer produced no raw profile')
    if previous:
        profiles.append(previous / 'merged.profdata')
    merged = out / 'merged.profdata'
    subprocess.run(['llvm-profdata', 'merge', '-sparse', '-o', merged, *profiles], check=True)
    sources = [ROOT / port / 'src/pbrt']
    if port == 'v4o':
        sources.append(ROOT / 'data/math/cpu')
    report = json.loads(subprocess.check_output([
        'llvm-cov', 'export', exe, '-instr-profile', merged, '-summary-only',
        '-sources', *sources]))['data'][0]
    for file in report['files']:
        file['filename'] = Path(file['filename']).relative_to(ROOT).as_posix()
    return report


def run(args, cmd):
    out, exe, previous = args.out, args.renderer, args.merge
    previous_points = None
    inputs = [exe] if args.port != 'cs' else [exe.with_name(f'Pbrt{x}.dll') for x in ('', '.Cmd')]
    identity = [sha256(file.read_bytes()).hexdigest() for file in inputs]
    if previous:
        old = json.loads((previous / 'coverage.json').read_text())
        if (old['port'], old['bits'], old['build']) != (args.port, args.bits, identity):
            raise ValueError('Can only merge results for the same renderer build and precision')
        if args.port == 'cs':
            # Recompute older summaries that counted methods once per file.
            old, previous_points = read_coverlet(previous, saved=old)
    out.mkdir(parents=True, exist_ok=False)
    if args.port == 'cs':
        profile = out / 'coverlet.json'
        merge = ['--merge-with', previous / 'coverlet.json'] if previous else []
        subprocess.run(['coverlet', exe.with_name('Pbrt.Cmd.dll'), '--include-test-assembly',
                        '--include', '[Pbrt]*', '--include', '[Pbrt.Cmd]*', '--single-hit',
                        '--format', 'json', '--output', profile, *merge,
                        '--target', sys.executable, '--targetargs', subprocess.list2cmdline(cmd)],
                       check=True)
        report, _ = read_coverlet(out, previous_points)
        if identity != [sha256(file.read_bytes()).hexdigest() for file in inputs]:
            raise ValueError('Coverlet did not restore the input assemblies')
    else:
        # %m enables locked on-line merging by the Clang profiling runtime.
        env = dict(os.environ, LLVM_PROFILE_FILE=str(out / '%m.profraw'))
        subprocess.run([sys.executable, *cmd], env=env, check=True)
        report = clang_summary(args.port, exe, out, previous)
    manifest = json.loads((out / 'manifest.json').read_text())
    for key in ('lines', 'functions', 'branches'):
        value = report['totals'][key]
        if not 0 < value['covered'] <= value['count']:
            raise ValueError(f'Empty or invalid {key} profile')
        if previous and (value['count'] != old['totals'][key]['count'] or
                         value['covered'] < old['totals'][key]['covered']):
            raise ValueError(f'Inconsistent merged {key} profile')
    report.update(port=args.port, bits=args.bits, build=identity)
    (out / 'coverage.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(dict(port=args.port, bits=args.bits, frames=manifest['frames'],
                          rgb_sha256=manifest['rgb_sha256'], totals=report['totals'])))


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     epilog='Recount C# profiles: %(prog)s recount-cs DIR [DIR ...]')
    if sys.argv[1:2] == ['recount-cs']:
        parser.add_argument('command', choices=['recount-cs'])
        parser.add_argument('stages', type=Path, nargs='+',
                            help='cumulative C# profiles in measurement order')
        print(json.dumps(recount_cs(parser.parse_args().stages), indent=2))
        return
    parser.add_argument('port', choices=('v4', 'v4o', 'cs'))
    parser.add_argument('bits', type=int, choices=(32, 64))
    parser.add_argument('renderer', type=Path)
    parser.add_argument('out', type=Path, help='new results directory')
    parser.add_argument('--merge', type=Path, help='previous results for this build')
    parser.add_argument('--reference', type=Path)
    parser.add_argument('--suite', choices=('baseline', 'additional', 'transport', 'all', 'production'),
                        default='all')
    parser.add_argument('--scenes', type=Path, help='verified asset root for the production suite')
    parser.add_argument('--diagnostics', action='store_true')
    parser.add_argument('--case', action='append', default=[])
    parser.add_argument('--jobs', type=int, default=1)
    parser.add_argument('--timeout', type=int, default=600)
    args = parser.parse_args()
    args.renderer = args.renderer.resolve(strict=True)
    args.out = args.out.resolve()
    production = args.suite == 'production'
    if production != bool(args.scenes) or (production and args.diagnostics):
        parser.error('use --scenes only and always with --suite production, without --diagnostics')
    cmd = [HERE / ('production.py' if production else 'run.py'), args.renderer,
           '--manifest', args.out / 'manifest.json', '--jobs', str(args.jobs),
           '--timeout', str(args.timeout)]
    if production:
        cmd.extend(['--scenes', args.scenes.resolve(strict=True)])
    else:
        cmd.extend(['--suite', args.suite])
        if args.diagnostics:
            cmd.append('--diagnostics')
    if args.bits == 64:
        cmd.append('--fp64')
    if args.reference:
        cmd.extend(['--reference', args.reference.resolve(strict=True)])
    for name in args.case:
        cmd.extend(['--case', name])
    run(args, cmd)


if __name__ == '__main__':
    main()
