#!/usr/bin/env python3
"""Exercise one renderer once per primary case/seed, recording decoded RGB."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory, mkdtemp

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_render_parity import (FEATURE_CONTROLS, check_feature_response,
                                 check_mask, difference, preview_replay, select)
from check_sppm import render
from render_cases import additional_cases, baseline_cases, cases, transport_cases, write_maps

SUITES = {'all': cases, 'baseline': baseline_cases, 'additional': additional_cases,
          'transport': transport_cases}


def command_file(path):
    # Both the .NET apphost and "dotnet Pbrt.Cmd.dll" run the adjacent DLL.
    if path.name.lower() in ('pbrt.cmd', 'pbrt.cmd.exe'):
        dll = path.with_name('Pbrt.Cmd.dll')
        if dll.is_file():
            return dll
    return path


def same_renderer(renderer, reference):
    return renderer.samefile(reference) or command_file(renderer).samefile(command_file(reference))


def file_digest(path):
    hasher = sha256()
    with path.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            hasher.update(chunk)
    return hasher.hexdigest()


def image_builds(renderer, reference, manifest):
    """Identify what runs, including separate payloads, without storing local paths."""
    builds = {}
    destination = manifest.resolve()
    for role, exe in (('renderer', renderer), ('reference', reference)):
        if exe is None:
            continue
        files = {'entry': exe}
        command = command_file(exe)
        if command != exe:
            files['command'] = command
        if command.name.lower() == 'pbrt.cmd.dll':
            library = command.with_name('Pbrt.dll')
            if library.is_file():
                files['library'] = library
        elif exe.name == 'pbrt' and exe.with_name('profile').is_file():
            # LL and Minst use a launcher that sets the profile directory.
            binary = exe.with_name('instrumented')
            if binary.is_file():
                files['instrumented'] = binary
        if any(destination == path.resolve() for path in files.values()):
            raise ValueError('the manifest must be distinct from all renderer files')
        builds[role] = {key: file_digest(path) for key, path in files.items()}
    return builds


def write_manifest(path, renderer, reference, builds, data):
    if image_builds(renderer, reference, path) != builds:
        raise ValueError('A renderer changed during the image run')
    # Atomic replacement leaves the previous result intact after a failed run.
    with TemporaryDirectory(dir=path.parent) as temp:
        output = Path(temp) / 'manifest.json'
        output.write_text(json.dumps(dict(data, builds=builds), indent=2) + '\n', encoding='utf-8')
        output.replace(path)


def check_precision(exe, fp64):
    """Reject a mislabeled workload when the build supplies precision metadata."""
    expected = 64 if fp64 else 32
    if exe.name.lower() in ('pbrt.cmd', 'pbrt.cmd.exe', 'pbrt.cmd.dll'):
        # Roslyn records compiler options as NUL-delimited key/value pairs in
        # portable PDBs. Both projects use the same Directory.Build.props.
        for name in ('Pbrt.pdb', 'Pbrt.Cmd.pdb'):
            symbols = exe.with_name(name)
            if symbols.is_file():
                options = re.findall(rb'\0define\0([^\0]+)\0', symbols.read_bytes())
                if len(options) == 1:
                    bits = 64 if b'PBRT_FLOAT_AS_DOUBLE' in options[0].split(b',') else 32
                    if bits != expected:
                        raise ValueError(f'{symbols} was built for FP{bits}, requested FP{expected}')
        return
    if exe.name not in ('pbrt', 'control'):
        return
    build = exe.with_name('build.json')
    profile = exe.with_name('profile')
    cmake = exe.with_name('CMakeCache.txt')
    bits = None
    if profile.is_file() and exe.with_name('instrumented').is_file():
        # The IR collector's control and launcher live next to one profile key.
        key = profile.read_text().partition(' ')[0]
        match = re.fullmatch(r'(?:ll|minst)(32|64)-[0-9a-f]{64}', key)
        if not match:
            raise ValueError(f'Invalid coverage profile key in {profile}')
        bits = int(match[1])
    elif exe.name == 'pbrt' and build.is_file():
        data = json.loads(build.read_text())
        if (isinstance(data, dict) and data.get('port') in ('c', 'cpp', 'zig')
                and 'build_id' in data):
            hashes = data.get('build')
            if (not isinstance(hashes, list) or not hashes
                    or file_digest(exe) != hashes[0]):
                raise ValueError(f'Executable does not match {build}')
            bits = data.get('bits')
            if bits not in (32, 64):
                raise ValueError(f'Invalid precision in {build}')
    elif exe.name == 'pbrt' and cmake.is_file():
        match = re.search(r'^PBRT_FLOAT_AS_DOUBLE:BOOL=(ON|OFF|1|0|TRUE|FALSE)$',
                          cmake.read_text(), re.MULTILINE | re.IGNORECASE)
        if match:
            bits = 64 if match[1].upper() in ('ON', '1', 'TRUE') else 32
    if bits is not None and bits != expected:
        raise ValueError(f'{exe} was built for FP{bits}, requested FP{expected}')


def reference_env(root):
    # Never change the parent environment shared by concurrent candidate runs.
    profiles = {'LLVM_PROFILE_FILE': '%m.profraw', 'PBRT_COVERAGE': 'profile.raw',
                'IR_COVERAGE_DIR': '.'}
    active = [key for key in profiles if os.environ.get(key)]
    if not active:
        return None
    directory = Path(mkdtemp(prefix='reference-', dir=root)).resolve()
    return {**os.environ, **{key: str(directory / profiles[key]) for key in active}}


def exercise(case, renderer, reference, timeout):
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        write_maps(root)
        for name, data in case.files:
            (root / name).write_bytes(data if isinstance(data, bytes) else data.encode('utf-8'))
        rows = []
        for seed in case.seeds:
            def frame(exe, threads=1, scene=case.text, flags=case.flags, env=None):
                (root / 'scene.pbrt').write_text(scene, encoding='utf-8')
                return render(exe, root, threads, *case.size, seed=seed, flags=('--quiet', *flags),
                              timeout=timeout, env=env)

            try:
                image = frame(renderer)
                if case.mask:
                    check_mask(image, case.mask)
                if reference:
                    error = difference(frame(reference, env=reference_env(root)), image, *case.size)
                    if error:
                        raise ValueError(error)
                if case.name.startswith(FEATURE_CONTROLS) and case.control and case.contrast:
                    check_feature_response(case, image, frame(renderer, scene=case.control),
                                           frame(renderer, scene=case.contrast))
                if case.name.startswith('preview/') and '--wavefront' in case.flags and case.replay:
                    saved, preview = preview_replay(frame, renderer, case, timeout)
                    for label, pixels in (('saved', saved), ('preview', preview)):
                        error = difference(image, pixels, *case.size)
                        if error:
                            raise ValueError(f'{label}: {error}')
            except Exception as exc:
                raise RuntimeError(f'{case.name} seed={seed}: {exc}') from exc
            rows.append([case.name, seed, *case.size, sha256(image).hexdigest()])
        return rows


def digest(rows):
    # Include dimensions, names and seeds, so a different selection cannot pass.
    return sha256(json.dumps(sorted(rows), separators=(',', ':')).encode()).hexdigest()


def diagnostics(renderer, fp64, timeout):
    from check_film_cli import check_pfm_precision, check_spectral_sppm
    from conversions import convert
    from outputs import diagnostics as output_checks

    if not __debug__:
        raise ValueError('Diagnostics require Python assertions')
    with TemporaryDirectory() as tmp:
        check_pfm_precision(renderer, Path(tmp), timeout)
        check_spectral_sppm(renderer, Path(tmp), timeout=timeout)
    return dict(pfm_precision=True, spectral_sppm_rejected=True, conversions=convert(renderer, timeout),
                **output_checks(renderer, fp64, timeout))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', type=Path)
    parser.add_argument('--reference', type=Path, help='also check each frame against this build')
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--fp64', action='store_true')
    parser.add_argument('--suite', choices=SUITES, default='all')
    parser.add_argument('--diagnostics', action='store_true',
                        help='also check film precision, EXR, MSE curves and scene conversions')
    parser.add_argument('--case', action='append', default=[], help='repeatable case name or glob')
    parser.add_argument('--jobs', type=int, default=1)
    parser.add_argument('--timeout', type=int, default=600, help='seconds per render')
    args = parser.parse_args()
    if args.jobs < 1 or args.timeout < 1:
        parser.error('jobs and timeout must be positive')
    renderer = args.renderer.resolve(strict=True)
    reference = args.reference and args.reference.resolve(strict=True)
    if reference and same_renderer(renderer, reference):
        parser.error('reference and candidate must be distinct')
    try:
        builds = image_builds(renderer, reference, args.manifest)
        check_precision(renderer, args.fp64)
        if reference:
            check_precision(reference, args.fp64)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    selected = select(SUITES[args.suite](args.fp64), args.case)
    if len({case.name for case in selected}) != len(selected):
        parser.error('duplicate case names')

    def run(case):
        try:
            return exercise(case, renderer, reference, args.timeout)
        except RuntimeError as error:
            return str(error)

    rows, errors = [], []
    with ThreadPoolExecutor(args.jobs) as pool:
        for index, frames in enumerate(pool.map(run, selected), 1):
            if isinstance(frames, str):
                errors.append(frames)
                print(frames, file=sys.stderr, flush=True)
                continue
            rows.extend(frames)
            if index % 100 == 0:
                print(f'{index}/{len(selected)} cases, {len(rows)} frames', flush=True)
    if errors:
        raise SystemExit(f'{len(errors)} of {len(selected)} cases failed')
    summary = dict(precision=64 if args.fp64 else 32, cases=len(selected),
                   frames=len(rows), rgb_sha256=digest(rows))
    manifest = dict(summary, images=sorted(rows))
    if args.diagnostics:
        manifest['diagnostics'] = diagnostics(renderer, args.fp64, args.timeout)
    write_manifest(args.manifest, renderer, reference, builds, manifest)
    print(json.dumps(summary), flush=True)


if __name__ == '__main__':
    main()
