#!/usr/bin/env python3
"""Plan the 19-scene CPU comparison. Only --execute can start a measurement."""

import argparse
from dataclasses import dataclass
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import statistics
import struct
import subprocess as sp
import time

if __package__:
    from . import bench_cooling as cooling, bench_guard as guard
else:
    import bench_cooling as cooling
    import bench_guard as guard


PORTS = ('v4', 'cs', 'v4o', 'c', 'll')
SCENES = {
    'pavilion-day': ('barcelona-pavilion/pavilion-day.pbrt', 32),
    'pavilion-night': ('barcelona-pavilion/pavilion-night.pbrt', 16),
    'bistro': ('bistro/bistro_vespa.pbrt', 8),
    'bmw-m6': ('bmw-m6/bmw-m6.pbrt', 64),
    'bunny-cloud': ('bunny-cloud/bunny-cloud.pbrt', 16),
    'bunny-fur': ('bunny-fur/bunny-fur.pbrt', 8),
    'disney-cloud': ('disney-cloud/disney-cloud.pbrt', 8),
    'explosion': ('explosion/explosion.pbrt', 32),
    'ganesha': ('ganesha/ganesha.pbrt', 64),
    'hair': ('hair/hair-blonde-50-bounces.pbrt', 2),
    'head': ('head/head.pbrt', 128),
    'kroken': ('kroken/camera-1.pbrt', 4),
    'landscape': ('landscape/view-0.pbrt', 2),
    'sanmiguel': ('sanmiguel/sanmiguel-courtyard-second.pbrt', 16),
    'sportscar': ('sportscar/sportscar-sky.pbrt', 32),
    'sssdragon': ('sssdragon/dragon_10.pbrt', 16),
    'transparent-machines': ('transparent-machines/frame675.pbrt', 16),
    'villa': ('villa/villa-daylight.pbrt', 32),
    'zero-day': ('zero-day/frame25.pbrt', 16),
}


def render_time(path):
    """Read the original floating-point metadata, not rounded imgtool output."""
    with path.open('rb') as src:
        if src.read(4) != b'\x76\x2f\x31\x01':
            raise ValueError(f'not an EXR: {path}')
        src.read(4)  # version

        def string():
            value = bytearray()
            while len(value) <= 255:
                c = src.read(1)
                if c == b'\0':
                    return bytes(value)
                if not c:
                    break
                value.extend(c)
            raise ValueError(f'invalid EXR header: {path}')

        while True:
            name = string()
            if not name:
                break
            kind = string()
            size, = struct.unpack('<I', src.read(4))
            if name == b'renderTimeSeconds' and kind == b'float' and size == 4:
                value, = struct.unpack('<f', src.read(4))
                if math.isfinite(value) and value > 0:
                    return value
                break
            src.seek(size, 1)
    raise ValueError(f'no valid renderTimeSeconds: {path}')


def check_rgb(imgtool, path):
    info = sp.check_output([imgtool, 'info', path], text=True)
    channels = re.findall(r'^\s*([RGB]):[^\n]*\((\d+) infinite, (\d+) not-a-number\)',
                          info, re.MULTILINE)
    if sorted(channels) != [(c, '0', '0') for c in 'BGR']:
        raise ValueError(f'missing or non-finite RGB in {path}: {channels}')


def accuracy(imgtool, reference, path):
    result = {}
    for metric in ('MAE', 'FLIP'):
        proc = sp.run([imgtool, 'diff', '--reference', reference, '--metric', metric,
                       '--channels', 'R,G,B', path], text=True, capture_output=True)
        out = re.sub(r'\x1b\[[0-9;]*m', '', proc.stdout).strip()
        # Upstream exits 1 on differences *and* on errors. No output and
        # success means zero metric; a zero FLIP does not imply zero mean delta.
        if proc.returncode == 0 and not out:
            result[metric] = 0.0
            continue
        match = re.search(r'avg = .*?\(([-+.\deE]+)% delta\), ' + metric +
                          r' = ([-+.\deE]+)$', out)
        if proc.returncode != 1 or not match:
            raise ValueError(f'imgtool {metric} failed: {out} {proc.stderr}')
        result['avg_delta'], result[metric] = map(float, match.groups())
    result.setdefault('avg_delta', 0.0)
    if not all(math.isfinite(v) for v in result.values()):
        raise ValueError(f'non-finite metric: {path}')
    return result


def summarize(rows):
    stats = {'peak_rss_kib': max(r['peak_rss_kib'] for r in rows)}
    for key in ('wall_s', 'render_s'):
        values = [r[key] for r in rows]
        sd = statistics.stdev(values)
        stats[key] = dict(samples=values, median=statistics.median(values), stdev=sd,
                          cv=sd / statistics.mean(values))
    return stats


def order(round_index):
    offset = round_index % len(PORTS)
    return PORTS[offset:] + PORTS[:offset]


def commands(args):
    binaries = {port: [str(getattr(args, port).resolve())] for port in PORTS}
    if args.cs.suffix == '.dll':
        binaries['cs'].insert(0, shutil.which('dotnet') or 'dotnet')
    for port, command in binaries.items():
        command.extend(['--quiet', '--nthreads', str(len(args.cpus)), '--seed', '0'])
        if port != 'v4':
            command.append('--compact-meshes' if args.compact_meshes else '--no-compact-meshes')
    return binaries


def attempt(probe, record, name, command, scene, spp, out, *, deadline=None, check_cooling=None):
    image = out / 'pending.exr'
    cmd = [*command, '--spp', str(spp), '--outfile', image, scene.name]
    for retry in range(3):
        guard.check_deadline(deadline)
        image.unlink(missing_ok=True)
        log = out / f'{name}-{retry}.log'
        if check_cooling:
            check_cooling()
            guard.check_deadline(deadline)
        sample = guard.measure(probe, cmd, scene.parent, log)
        if check_cooling:
            check_cooling()
        sample['render_s'] = render_time(image)
        record(dict(name=name, retry=retry, spp=spp, **sample))
        if not sample['reasons']:
            return sample
        print(f"Discarding {name}: {sample['reasons']}", flush=True)
        if retry < 2:
            guard.wait_idle(probe, record, deadline=deadline)
    raise RuntimeError(f'repeated interference: {name}')


def save_json(path, data):
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(data, indent=2, allow_nan=False) + '\n')
    temp.replace(path)


def digest(path):
    with path.open('rb') as src:
        return hashlib.file_digest(src, 'sha256').hexdigest()


@dataclass
class Round:
    index: int
    target: int
    remaining: list[str]
    summary: dict | None = None  # only when all rounds are ready for validation


def next_round(sid, saved, target):
    """Reconstruct the next boundary from accepted samples, including CV extensions."""
    rows = {port: [] for port in PORTS}
    for index in range(max(7, target)):
        missing = [p for p in order(index) if f'{sid}-{p}-{index}' not in saved]
        if missing:
            return Round(index, target, missing)
        for port in PORTS:
            rows[port].append(saved[f'{sid}-{port}-{index}'])
        if index + 1 == target:
            summary = {port: summarize(samples) for port, samples in rows.items()}
            if target >= 7 or all(v[k]['cv'] <= 0.03 for v in summary.values()
                                  for k in ('wall_s', 'render_s')):
                return Round(index, target, [], summary)
            target = 7  # extend *all* ports, never cherry-pick the low times


def step_plan(out, runs):
    """Preview only. Execution still verifies the manifest and saved EXRs."""
    done = json.loads((out / 'results.json').read_text())['scenes'] if out else {}
    for sid in SCENES:
        if sid not in done:
            journal = out / 'accepted' / f'{sid}.json' if out else None
            saved = json.loads(journal.read_text()) if journal and journal.exists() else {}
            work = next_round(sid, saved, runs)
            return dict(scene=sid, round=work.index + 1, target=work.target,
                        remaining=work.remaining, warmups=len(PORTS) if work.remaining else 0)
    return None


def scene_run(args, probe, record, sid, binaries, *, deadline=None, check_cooling=None):
    rel, spp = SCENES[sid]
    scene = args.scenes / rel
    out = args.out
    images = {port: out / f'{sid}-{port}.exr' for port in PORTS}
    archive = out / 'accepted'
    archive.mkdir(exist_ok=True)
    journal = archive / f'{sid}.json'
    saved = json.loads(journal.read_text()) if journal.exists() else {}
    # Only the atomic journal update commits an attempt. An interruption between
    # the EXR rename and that update leaves an uncommitted file to overwrite.
    for name, row in saved.items():
        if digest(archive / f'{name}.exr') != row['sha256']:
            raise ValueError(f'changed checkpoint image: {name}')
    work = next_round(sid, saved, args.runs)
    if work.remaining:
        guard.check_deadline(deadline)
        if check_cooling:
            check_cooling()
        print(f'{sid}: {len(saved)} saved; waiting for 60 idle seconds', flush=True)
        guard.wait_idle(probe, record, deadline=deadline)
        for engine in PORTS:
            attempt(probe, record, f'{sid}-{engine}-warm', binaries[engine], scene, 1, out,
                    deadline=deadline, check_cooling=check_cooling)
    while work.remaining:
        for port in work.remaining:
            name = f'{sid}-{port}-{work.index}'
            sample = attempt(probe, record, name, binaries[port], scene, spp, out,
                             deadline=deadline, check_cooling=check_cooling)
            image = (out / 'pending.exr').replace(archive / f'{name}.exr')
            saved[name] = {k: sample[k] for k in ('wall_s', 'render_s', 'peak_rss_kib')}
            saved[name].update(sha256=digest(image), at=time.time())
            save_json(journal, saved)
            print(f'{sid}: {len(saved)}/{len(PORTS) * work.target} accepted ({name})', flush=True)
        work = next_round(sid, saved, args.runs)
        if deadline is not None and work.remaining:
            print(f'{sid}: paused before round {work.index + 1}/{work.target}', flush=True)
            return None
    guard.check_deadline(deadline)
    for port, path in images.items():
        shutil.copyfile(archive / f'{sid}-{port}-{work.index}.exr', path)
        check_rgb(args.imgtool, path)
        if port != 'v4':
            work.summary[port]['accuracy'] = accuracy(args.imgtool, images['v4'], path)
    return work.summary


def manifest(args, binaries):
    files = [getattr(args, port) for port in PORTS] + [args.imgtool]
    if args.cs.suffix == '.dll':
        files.extend(sorted(args.cs.parent.glob('*.dll')))
        files.extend([args.cs.with_suffix('.runtimeconfig.json'), args.cs.with_suffix('.deps.json')])
        files.append(Path(binaries['cs'][0]))
    files.extend(args.scenes / rel for rel, spp in SCENES.values())
    digests = {}
    for path in dict.fromkeys(files):
        digests[str(path.resolve())] = digest(path)
    root = Path(__file__).resolve().parents[1]
    revision = sp.check_output(['git', '-C', root, 'rev-parse', 'HEAD'], text=True).strip()
    scenes_rev = None
    if (args.scenes / '.git').exists():
        scenes_rev = sp.check_output(['git', '-C', args.scenes, 'rev-parse', 'HEAD'], text=True).strip()
    return dict(revision=revision, scenes_revision=scenes_rev, cpus=sorted(args.cpus),
                runs=args.runs, commands=binaries, sha256=digests,
                spp={key: spp for key, (_, spp) in SCENES.items()})


def execute(args, binaries):
    deadline = time.monotonic() + 60 * args.step if args.step else None
    info = manifest(args, binaries)
    settings = cooling.configuration()
    if settings:
        info['cooling'] = cooling.manifest(settings)
    probe = guard.Probe(args.cpus)
    probe.sample()  # fail before any profile change if telemetry is unavailable
    results = args.out / 'results.json'
    if args.resume:
        data = json.loads(results.read_text())
        if info != data['manifest']:
            raise ValueError('different revision, inputs, commands, CPU list, cooling or repetitions')
    else:
        args.out.mkdir(parents=True, exist_ok=False)
        data = dict(manifest=info, scenes={})
    if all(sid in data['scenes'] for sid in SCENES):
        return

    save_json(results, data)
    with ((args.out / 'samples.jsonl').open('a') as log, guard.performance(args.cpus) as old,
          cooling.benchmark(settings) as check_cooling):
        def record(sample):
            print(json.dumps(dict(at=time.time(), **sample), allow_nan=False), file=log, flush=True)

        record(dict(previous_profile=old, profile='performance', step_minutes=args.step))
        for sid in SCENES:
            if sid in data['scenes']:
                continue
            try:
                summary = scene_run(args, probe, record, sid, binaries, deadline=deadline,
                                    check_cooling=check_cooling)
            except guard.StepExpired:
                print(f'{sid}: step time budget reached; checkpoint retained', flush=True)
                record(dict(scene=sid, step_expired=True))
                return
            if summary is None:  # round boundary, not a validated scene
                return
            data['scenes'][sid] = summary
            save_json(results, data)
            print(f"{sid}: validated {len(data['scenes'])}/{len(SCENES)} scenes", flush=True)
            if args.step:
                return


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scenes', type=Path, required=True, help='pbrt-v4-scenes root')
    for port in PORTS:
        parser.add_argument('--' + port, type=Path, required=True, help='renderer executable (or C# DLL)')
    parser.add_argument('--imgtool', type=Path, help='upstream imgtool (default: next to --v4)')
    parser.add_argument('--out', type=Path, required=True, help='new results directory')
    parser.add_argument('--cpus', help='comma-separated subset of available P-core CPU IDs (default: all P-cores)')
    parser.add_argument('--runs', type=int, default=5)
    parser.add_argument('--compact-meshes', action=argparse.BooleanOptionalAction, default=True,
                        help='compact eligible CPU meshes in all ports except upstream v4 (default: on)')
    parser.add_argument('--resume', action='store_true', help='continue after the last accepted render')
    parser.add_argument('--step', nargs='?', type=int, const=10, metavar='MINUTES',
                        help='finish at most the current round; soft time budget (default 10 minutes)')
    parser.add_argument('--execute', action='store_true', help='change power mode and configured cooling, then render')
    args = parser.parse_args(argv)
    if args.step is not None and args.step < 2:
        parser.error('a step needs at least two minutes including the 60-second idle check')
    try:
        available = guard.p_core_cpus()
    except ValueError as exc:
        parser.error(str(exc))
    try:
        cpus = sorted(available) if args.cpus is None else list(map(int, args.cpus.split(',')))
    except ValueError:
        parser.error('expected comma-separated CPU numbers')
    args.cpus = set(cpus)
    if args.runs < 5 or len(args.cpus) != len(cpus):
        parser.error('require at least five runs and distinct CPU IDs')
    if not args.cpus <= available:
        parser.error(f'only available P-core CPUs are allowed: {sorted(available)}')
    args.out = args.out.resolve()
    args.imgtool = args.imgtool or args.v4.with_name('imgtool')
    binaries = commands(args)
    if not args.execute:
        plan = dict(execute=False, cpus=cpus, commands=binaries, scenes=SCENES,
                    min_runs=len(PORTS) * len(SCENES) * args.runs)
        settings = cooling.configuration()
        if settings:
            plan['cooling'] = cooling.manifest(settings)
        if args.step:
            plan.update(step_minutes=args.step,
                        next_step=step_plan(args.out if args.resume else None, args.runs))
        else:
            plan['warmups'] = len(PORTS) * len(SCENES)
        print(json.dumps(plan, indent=2))
        return

    def stop(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    with socket.socket(socket.AF_UNIX) as lock:
        lock.bind(cooling.BENCHMARK_LOCK)
        execute(args, binaries)


if __name__ == '__main__':
    main()
