#!/usr/bin/env python3
"""Build isolated Linux x64 LL/Minst controls and pre-optimization IR coverage."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys

from instrument import instrument, runtime


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
DESCRIPTOR = 198


def run(cwd, *cmd):
    subprocess.run(cmd, cwd=cwd, check=True)


def stage(port, out):
    """Only the disposable copy contains counters or new build products."""
    src = ROOT / port
    dst = out / 'stage' / port
    dst.mkdir(parents=True)
    for name in ('lml.json', 'lml.lock'):
        shutil.copyfile(src / name, dst / name)
    for name in ('tools', 'src', *(('lib', 'tests') if port == 'll' else ('tables',))):
        shutil.copytree(src / name, dst / name, ignore=shutil.ignore_patterns('__pycache__'))
    for name in ('data', 'v4'):
        (dst.parent / name).symlink_to(ROOT / name, target_is_directory=True)
    return dst


def modules(manifest, visited):
    """Follow only the production target's in-tree lml package manifests."""
    if manifest in visited:
        return
    visited.add(manifest)
    data = json.loads(manifest.read_text())
    parts = [data] + [data['targets'][t] for t in ('linux', 'linux-x86_64')
                      if t in data.get('targets', {})]
    for part in parts:
        for src in part.get('sources', []):
            yield manifest.parent / src
        for dep in part.get('dependencies', {}).values():
            if dep.startswith('path:'):
                yield from modules((manifest.parent / dep[5:] / 'lml-pkg.json').resolve(), visited)


def minst_sources(src, variant):
    """Resolve emitted symbols to declarations. The compiler emits no line table."""
    locations = {}
    # pbrt_test appends module-local checks to the original modules. The
    # emitted names share the module prefix, but the lines belong to the
    # check files. Keep production locations unchanged across both trees.
    for directory in (variant, 'common', 'module_checks'):
        base = src / 'src' / directory
        for file in base.rglob('*.ms'):
            module = '.'.join(file.relative_to(base).with_suffix('').parts)
            if directory == 'common':
                module = 'common.' + module
            for i, line in enumerate(file.read_text().splitlines(), 1):
                if match := re.match(r'^(?:pub\s+)?fn\s+(\w+)\s*\(', line):
                    symbol = f'minst_mod_{module}.{match[1]}'
                    if module == 'pbrt' and match[1] == 'main':
                        symbol = 'minst_fn_main'
                    if symbol in locations:
                        raise ValueError(f'duplicate Minst symbol: {symbol}')
                    locations[symbol] = (file.relative_to(src.parent).as_posix(), i)
    return locations


def prepare(args, src, lml):
    fp64 = args.precision == 64
    build = src / ('build-double' if fp64 else 'build')
    target = ['--cpu', 'x86-64-v3', '-j', str(args.jobs)]
    if args.port == 'll':
        run(src, sys.executable, '-B', 'tools/gen_tables.py')
        project = build / 'project' if fp64 else src
        if fp64:
            run(src, sys.executable, '-B', 'tools/gen_fp64.py', project)
        target += ['--lto', 'full']
        run(project, lml, 'lint')
        run(project, lml, 'build', *target, '-o', 'build/pbrt')
        startup = ('lib/os/os_linux.ll', 'pbrt_linux_start')
        locations = None
    else:
        run(src, sys.executable, '-B', 'tools/build.py', *(['--double'] if fp64 else []),
            '--lml', lml, *target, '--opt', 'O3', 'pbrt')
        project = build / 'project'
        target += ['--target', 'linux-x86_64', '--opt', 'O3']
        startup = ('runtime/entry_linux_x64.ll', '__minst_linux_start')
        locations = minst_sources(src, 'double' if fp64 else 'single')
    shutil.copy2(project / 'build/pbrt', args.out / 'control')
    return project, target, startup, locations


def layout(source, include):
    # Use LLVM's own traversal as an independent guard against omitted functions,
    # unrecognized block structure or a mistaken multiline instruction count.
    output = subprocess.run(['opt', '-passes=print<func-properties>', '-disable-output', source],
                            check=True, stderr=subprocess.PIPE, text=True).stderr
    pattern = (r"function '([^']+)':\nBasicBlockCount:\s+(\d+)\n"
               r".*?TotalInstructionCount:\s+(\d+)\n")
    return {name: (int(blocks), int(instructions))
            for name, blocks, instructions in re.findall(pattern, output, re.S) if include(name)}


def measure(project, startup, locations, metadata):
    startup_path = project / startup[0]
    sources = sorted(set(modules(project / 'lml.json', set())))
    if startup_path not in sources:
        raise ValueError(f'startup not in target: {startup_path}')
    digest = hashlib.sha256((project / 'lml.lock').read_bytes())
    count = 0

    def include(symbol):
        return locations is None or symbol.startswith(('minst_mod_', 'minst_fn_'))

    for source in sources:
        name = source.relative_to(project).as_posix()
        digest.update(source.read_bytes())
        functions = []
        expected = layout(source, include)
        count = instrument(source, functions, count, include=include,
                           startup=startup[1] if source == startup_path else None)
        observed = {fn['name']: (len(fn['blocks']), sum(b[2] for b in fn['blocks'])) for fn in functions}
        if observed != expected:
            raise ValueError(f'IR map disagrees with LLVM function properties for {source}')
        for fn in functions:
            fn['ir'] = name
            if locations is not None:
                fn['file'], fn['declaration'] = locations[fn['name']]
            else:
                fn['file'], fn['declaration'] = 'll/' + name, fn['line']
        metadata['functions'].extend(functions)
    with startup_path.open('a') as ir:
        if locations is not None:
            ir.write('\ndeclare i64 @lml_linux_syscall6_by_id(i32, i64, i64, i64, i64, i64, i64)\n')
        ir.write(runtime(count, DESCRIPTOR))
    for path in sources:
        run(project, 'opt', '-passes=verify', '-disable-output', path)
    metadata.update(size=count, ir_sha256=digest.hexdigest())
    key = hashlib.sha256(json.dumps(metadata, sort_keys=True).encode()).hexdigest()
    metadata['key'] = f"{metadata['port']}{metadata['precision']}-{key}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', choices=('ll', 'minst'), required=True)
    parser.add_argument('--precision', type=int, choices=(32, 64), required=True)
    parser.add_argument('--out', type=Path, required=True, help='fresh build directory')
    parser.add_argument('-j', '--jobs', type=int, default=4)
    args = parser.parse_args()
    if platform.system() != 'Linux' or platform.machine() != 'x86_64':
        parser.error('requires Linux x86_64')
    args.out = args.out.resolve()
    if args.out.exists() and any(args.out.iterdir()):
        parser.error('--out must be absent or empty')
    lml = shutil.which(os.environ.get('LML') or 'lml')
    if not lml:
        parser.error('set LML or put lml on PATH')
    if any((ROOT / args.port / part) in args.out.parents for part in ('tools', 'src', 'lib', 'tests', 'tables')):
        parser.error('do not put --out inside a source directory')
    src = stage(args.port, args.out)
    project, target, startup, locations = prepare(args, src, lml)
    data = dict(port=args.port, precision=args.precision, functions=[])
    measure(project, startup, locations, data)
    run(project, lml, 'lint', *(['src/app.ll'] if args.port == 'minst' else []))
    run(project, lml, 'build', *target, '--rebuild', '-o', 'build/instrumented')
    shutil.copy2(project / 'build/instrumented', args.out / 'instrumented')
    (args.out / 'map.json').write_text(json.dumps(data, separators=(',', ':')) + '\n')
    (args.out / 'profile').write_text(f"{data['key']} {data['size']} {DESCRIPTOR}\n")
    shutil.copyfile(HERE / 'collect.py', args.out / 'pbrt')
    (args.out / 'pbrt').chmod(0o755)
    print(f"{args.out}/pbrt: {len(data['functions'])} functions, {data['size']} counters")


if __name__ == '__main__':
    main()
