#!/usr/bin/env python3
"""Build one isolated, freestanding Linux x86-64 renderer with coverage."""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
ENTRY = 'pbrt_coverage_start'


def command(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def collector(work, inputs, slots=None):
    """Bind a profile to the exact object layout used by this invocation."""
    digest = hashlib.sha256()
    source = HERE / 'collector.c'
    for path in [source, *inputs]:
        digest.update(hashlib.sha256(Path(path).read_bytes()).digest())
    identity = digest.hexdigest()
    (work / 'build-id').write_text(identity)
    obj = work / 'collector.o'
    args = [] if slots is None else [f'-DZIG_BLOCKS={slots}']
    command('clang', '-std=c23', '-O2', '-ffreestanding', '-fno-stack-protector',
            '-DBUILD_ID=' + ','.join(map(str, digest.digest())), *args, '-c', source, '-o', obj)
    return obj, identity


def load_builder(port):
    spec = importlib.util.spec_from_file_location(port + '_build', ROOT / port / 'tools/build.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def build_clang(port, bits, work, jobs):
    """Use the port's own compiler arguments, target, sources and ABI checks."""
    module = load_builder(port)
    module.APPS = {'pbrt': module.APPS['pbrt']}
    runtime = Path(subprocess.check_output(
        ['clang', '-print-file-name=libclang_rt.profile.a'], text=True).strip())
    if not runtime.is_file():
        raise RuntimeError('Clang profiling runtime missing')
    # Scope the adapter to this imported copy. C and C++ builders invoke
    # subprocess.run directly or via their own run_cmd helper.
    class Driver:
        def __getattr__(self, name):
            return getattr(subprocess, name)

        def run(self, args, **kwargs):
            if '-c' in args:
                source = args[args.index('-c') + 1]
                if source.endswith(('.c', '.cpp', '.cc')) and not source.startswith(
                        ('src/ext/', 'src/zstd/', 'src/sys/mem.c')):
                    args = [*args, '-fprofile-instr-generate', '-fcoverage-mapping',
                            '-fprofile-update=atomic', '-mllvm', '-runtime-counter-relocation',
                            '-fcoverage-compilation-dir=/pbrt-ports/' + port]
            elif '-fuse-ld=lld' in args:
                inputs = [p for p in args if p.endswith(('.o', '.a'))]
                obj, identity = collector(work, [*inputs, runtime])
                args = [*args, '-static', str(obj), str(runtime),
                        f'-Wl,-e,{ENTRY},--build-id=0x{identity}']
            return subprocess.run(args, **kwargs)

    module.subprocess = Driver()
    sys.argv = [module.__file__, '--target', 'linux-x64', '--mode', 'apps',
                '--jobs', str(jobs), '--out-dir', str(work), '--check-zero-crt']
    sys.argv.extend(['--no-lto'] if port == 'c' else ['--lto', 'none'])
    if bits == 64:
        sys.argv.append('--float-as-double')
    if module.main():
        raise RuntimeError('Port build failed')


def build_zig(bits, work):
    from zig_ir import instrument
    if subprocess.check_output(['zig', 'version'], text=True).strip() != '0.17.1':
        raise RuntimeError('Coverage IR reader requires Zig 0.17.1')
    root = ROOT / 'zig'
    # Mirror the Linux x64 ReleaseFast module options from zig/build.zig.
    # Preserve source locations until instrumentation and strip at link time.
    options = work / 'options.zig'
    options.write_text('pub const float_as_double: bool = ' + str(bits == 64).lower() + ';\n')
    imports = re.findall(r'pbrt_mod.addAnonymousImport\("([^"]+)", .\{\s+'
                         r'.root_source_file = b.path\("([^"]+)"\)', (root / 'build.zig').read_text())
    deps = [token for name, _ in imports for token in ['--dep', name]]
    target = ['-O', 'ReleaseFast', '-target', 'x86_64-linux', '-mcpu', 'x86_64_v3']
    flags = [*target, '-fno-strip', '-fno-unwind-tables', '-fno-stack-protector',
             '-fno-stack-check', '-fomit-frame-pointer', '-fno-error-tracing']
    zig = ['zig', 'build-exe', '-fllvm', '--cache-dir', work / 'cache']
    bc, source = work / 'pre.bc', work / 'pre.ll'
    ir, mapping, obj = work / 'instrumented.ll', work / 'map.json', work / 'renderer.o'
    command(*zig, '--name', 'pbrt', '-fno-emit-bin', f'--verbose-llvm-bc={bc}',
            *flags, '--dep', 'pbrt', '-Mroot=src/apps/pbrt_main.zig',
            *flags, '--dep', 'build_options', *deps, '-Mpbrt=src/root.zig',
            f'-Mbuild_options={options}', *(f'-M{name}={path}' for name, path in imports), cwd=root)
    command('llvm-dis', bc, '-o', source)
    bc.unlink()
    slots = instrument(source, ir, root, mapping)
    source.unlink()
    command('clang', '-O3', '-march=x86-64-v3', '-ffp-contract=off', '-fno-stack-protector',
            '-c', ir, '-o', obj)
    ir.unlink()
    runtime, _ = collector(work, [obj, mapping], slots)
    exe = work / 'pbrt'
    command(*zig, *target, '-fstrip', '-fcompiler-rt', f'-fentry={ENTRY}',
            f'-femit-bin={exe}', obj, runtime)
    module = load_builder('zig')
    module.check_zero_crt(module.TARGETS['linux-x64'], exe, 'pbrt', 'llvm-readobj', None)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('port', choices=['c', 'cpp', 'zig'])
    parser.add_argument('bits', type=int, choices=[32, 64])
    parser.add_argument('out', type=Path)
    parser.add_argument('--jobs', type=int, default=4)
    args = parser.parse_args()
    if platform.system() != 'Linux' or platform.machine() != 'x86_64':
        parser.error('requires Linux x86-64')
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    sys.dont_write_bytecode = True
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error('use a new or empty output directory')
    with tempfile.TemporaryDirectory(dir=out) as folder:
        work = Path(folder)
        if args.port == 'zig':
            build_zig(args.bits, work)
            shutil.move(work / 'map.json', out / 'map.json')
        else:
            build_clang(args.port, args.bits, work, args.jobs)
        identity = (work / 'build-id').read_text()
        shutil.move(work / 'pbrt', out / 'pbrt')
        files = ['pbrt', 'map.json'] if args.port == 'zig' else ['pbrt']
        digests = [hashlib.sha256((out / f).read_bytes()).hexdigest() for f in files]
        manifest = dict(port=args.port, bits=args.bits, build_id=identity, build=digests)
        (out / 'build.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(f'{args.port} FP{args.bits} coverage binary: {out / "pbrt"}')


if __name__ == '__main__':
    main()
