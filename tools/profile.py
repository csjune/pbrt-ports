#!/usr/bin/env python3
"""Relink the C/LL renderer for LLVM 23 IR profiling and/or BOLT (Linux x86-64)."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def ll_inputs(build):
    # The pinned LML CLI records the *ordered* renderer inputs here. Do not
    # glob the object cache: it can contain tests, stale packages and other CPUs.
    stamp = (build / 'pbrt.link.stamp').read_bytes()
    header, _, body = stamp.partition(b'bcs:\n')
    bcs, _, libs = body.partition(b'libs:\n')
    # v2: binary digest + marker, compiler digest, linker, target, arch,
    # OS/opt/ThinLTO/ELF/Windows/noCRT and CPU, sample profile, entry, ...
    fields = header[16:].split(b'\0')
    lines = fields[4].split(b'\n') if len(fields) > 4 else []
    cpu = lines[6].decode() if len(lines) == 7 else ''
    if (not header[16:].startswith(b'lml-link-v2\n') or
            fields[3] != b'x86_64' or
            lines[:6] != [b'1', b'4', b'0', b'0', b'0', b'0'] or
            cpu not in ('native', 'x86-64-v3') or
            fields[5:7] != [b'', b'_start'] or
            len(libs) != 16 or not bcs):
        raise SystemExit('Expected a Linux x86-64 (native or x86-64-v3) LML v2 Full LTO build without libraries')
    return [Path(bc.decode()) for bc in bcs.split(b'\0') if bc], cpu


def verify(exe, entry, training, relocs):
    deps = sp.check_output(['llvm-readobj', '--needed-libs', exe], text=True)
    if not re.search(r'NeededLibraries\s*\[\s*\]', deps):
        raise SystemExit(deps)
    symbols = set(sp.check_output(['llvm-nm', '--defined-only', '--just-symbol-name', exe],
                                  text=True).splitlines())
    markers = {f'__wrap_{entry}', '__llvm_profile_write_buffer', '__start___llvm_prf_cnts'}
    if training and not markers <= symbols:
        raise SystemExit('Missing profile writer or counters')
    if not training and markers & symbols:
        raise SystemExit('Training instrumentation found in a non-training binary')
    if relocs:
        sections = sp.check_output(['llvm-readobj', '--sections', exe], text=True)
        if not re.search(r'Name: \.rela\.text(?:\s|\.)', sections):
            raise SystemExit('Missing text relocations for llvm-bolt')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('port', choices=['c', 'll', 'v4z'])
    parser.add_argument('--build', type=Path, help='input directory (default: PORT/build)')
    parser.add_argument('--output', type=Path, help='override output path for isolated release builds')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--generate', action='store_true', help='write raw profiles to fd 9')
    mode.add_argument('--use', type=Path, metavar='PROFILE', help='merged IR profile')
    parser.add_argument('--relocs', action='store_true',
                        help='emit a static BOLT input, optionally with --use')
    args = parser.parse_args()
    if not (args.generate or args.use or args.relocs):
        parser.error('specify --generate, --use PROFILE, or --relocs')
    if args.generate and args.relocs:
        parser.error('BOLT requires a non-training binary; use --relocs with --use instead')
    if args.use and (not args.use.is_file() or not args.use.stat().st_size):
        parser.error('--use requires a non-empty profile file')
    src = ROOT / args.port
    build = args.build.resolve() if args.build else src / 'build'
    ll = args.port == 'll'
    v4z = args.port == 'v4z'
    thin = False
    if ll:
        inputs, cpu = ll_inputs(build)
        entry = 'pbrt_entry'
        linker = ['ld.lld', f'-plugin-opt=mcpu={cpu}', '-static', '-z', 'noseparate-code',
                  '--gc-sections', '--icf=safe', '--lto-O3', '--build-id=none', '-e', '_start']
    elif v4z:
        inputs = [Path(p) for p in (build / 'pbrt.objects').read_text().splitlines() if p]
        entry = 'main'
        lto = (build / 'obj/.lto').read_text().strip()
        if lto not in ('-flto=full', '-flto=thin'):
            raise SystemExit('v4z profiling requires Full LTO or ThinLTO objects')
        thin = lto == '-flto=thin'
        arch_file = build / 'obj/.arch'
        arch = arch_file.read_text().split() if arch_file.is_file() else []
        linker = ['clang++', '-static', '-nostdlib', '-nodefaultlibs', '-fuse-ld=lld', lto, *arch,
                  '-Wl,-e,_start,--gc-sections,--icf=safe,--lto-O3,--build-id=none']
        if thin:
            linker.append('-Wl,-mllvm,-import-instr-limit=800')
    else:
        inputs = [Path(p) for p in (build / 'pbrt.objects').read_text().splitlines()]
        entry = 'c_main'
        lto = (build / 'obj/.lto').read_text().strip()
        if lto not in ('-flto=full', '-flto=thin'):
            raise SystemExit('C profiling requires Full LTO or ThinLTO objects')
        thin = lto == '-flto=thin'
        linker = ['clang', '-nostdlib', '-fuse-ld=lld', lto,
                  '-Wl,-e,_start,--gc-sections,--icf=safe,--lto-O3,--build-id=none']
        if thin:
            linker.append('-Wl,-mllvm,-import-instr-limit=800')
        # Match the Clang PIE driver for normal builds. Static BOLT instrumentation
        # uses a periodic dump instead of the CRT's missing DT_FINI hook.
        if args.relocs:
            linker.append('-static')
    ld = '' if ll else '-Wl,'
    name = 'pbrt-gen' if args.generate else 'pbrt-pgo' if args.use else 'pbrt'
    if args.relocs:
        name += '-relocs'
        linker.append(ld + '--emit-relocs')
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        work = Path(tmp)
        if not (args.generate or args.use):
            linker.extend(inputs)
        else:
            opts = ['opt', '-disable-vp']  # compiler-rt buffer API only, no value profiler
            if thin:
                opts += ['-module-summary', '-module-hash']  # preserve ThinLTO
            if args.generate:
                opts += ['-passes=pgo-instr-gen,instrprof', '-instrprof-atomic-counter-update-all']
            else:
                opts += ['-passes=pgo-instr-use', f'-pgo-test-profile-file={args.use.resolve()}']
            def run_opt(item):
                i, obj = item
                if not ll and obj.name in ('start_x86_64.o', 'start_aarch64.o'):  # assembly
                    return obj
                out = work / f'{i}.o'
                sp.run([*opts, obj, '-o', out], check=True)
                return out

            with ThreadPoolExecutor(max_workers=max(1, os.cpu_count() or 4)) as pool:
                linker.extend(pool.map(run_opt, enumerate(inputs)))
            if args.generate:
                writer = work / 'writer.o'
                wdefs = ['-DPBRT_LL'] if ll else (['-DPBRT_V4Z'] if v4z else [])
                sp.run(['clang', '-ffreestanding', '-fno-stack-protector', '-O2',
                        *wdefs, '-c', ROOT / 'tools/profile_writer.c',
                        '-o', writer], check=True)
                rt = sp.check_output(['clang', '--print-runtime-dir'], text=True).strip()
                linker += [ld + f'--wrap={entry}', writer, Path(rt) / 'libclang_rt.profile.a']
        exe = work / name
        sp.run([*linker, '-o', exe], cwd=src, check=True)
        verify(exe, entry, args.generate, args.relocs)
        print(exe.replace(args.output or build / name))


if __name__ == '__main__':
    main()
