#!/usr/bin/env python3
"""Cross-platform Zero-CRT C23 builder & verifier for pbrt-c (5 targets).

Supports: linux-x64, linux-arm64, windows-x64, windows-arm64, macos-arm64.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent

SYS_SRCS = ['src/sys/math.c', 'src/sys/thread.c', 'src/sys/io_fmt.c', 'src/sys/display.c']
MEM_SRC = 'src/sys/mem.c'
DATA_SRCS = ['src/data/primes_data.c', 'src/data/spectrum_data.c', 'src/data/embedded_luts.c']
CODEC_SRCS = [
    'src/codec/deflate.c', 'src/codec/img_png.c', 'src/codec/img_pfm.c',
    'src/codec/img_exr.c', 'src/codec/img_ptex.c', 'src/codec/ply.c', 'src/codec/nanovdb.c',
]
CORE_SRCS = [
    'src/core/sampling.c', 'src/core/spectrum.c', 'src/core/bxdf.c',
    'src/core/bssrdf.c', 'src/core/texture.c', 'src/core/film_camera.c',
]
GEO_SRCS = ['src/geo/shapes.c', 'src/geo/bvh.c', 'src/geo/media.c', 'src/geo/lights.c']
SCENE_SRCS = ['src/scene/lexer.c', 'src/scene/parser.c', 'src/scene/material.c', 'src/scene/scene.c']
INT_SRCS = [
    'src/integrators/path.c', 'src/integrators/bdpt.c',
    'src/integrators/sppm.c', 'src/integrators/wavefront.c', 'src/integrators/function.c',
]

APPS = {
    'pbrt': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + INT_SRCS + ['src/apps/pbrt_main.c'],
    'rgb2spec_opt': SYS_SRCS + ['src/apps/rgb2spec_opt_main.c'],
    'imgtool': SYS_SRCS + DATA_SRCS + CODEC_SRCS + ['src/core/spectrum.c', 'src/apps/imgtool_main.c'],
    'plytool': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + ['src/apps/plytool_main.c'],
    'pspec': SYS_SRCS + DATA_SRCS + CODEC_SRCS + ['src/core/sampling.c', 'src/apps/pspec_main.c'],
    'nanovdb2pbrt': SYS_SRCS + CODEC_SRCS + ['src/apps/nanovdb2pbrt_main.c'],
    'cyhair2pbrt': SYS_SRCS + ['src/apps/cyhair2pbrt_main.c'],
}

TESTS = {
    'c_test': SYS_SRCS + ['tests/test_main.c'],
    'test_codec_img': SYS_SRCS + CODEC_SRCS + ['tests/test_codec_img.c'],
    'test_codec_geo': SYS_SRCS + CODEC_SRCS + ['tests/test_codec_geo.c'],
    'test_core_optics': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + ['tests/test_core_optics.c'],
    'test_tex_film': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + ['tests/test_tex_film.c'],
    'test_geo_bvh': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + ['tests/test_geo_bvh.c'],
    'test_media_lights': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + ['tests/test_media_lights.c'],
    'test_parser': SYS_SRCS + CODEC_SRCS + ['src/scene/lexer.c', 'src/scene/parser.c', 'tests/test_parser.c'],
    'test_material': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + ['src/scene/material.c', 'tests/test_material.c'],
    'test_scene': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + ['tests/test_scene.c'],
    'test_cli': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + INT_SRCS + ['tests/test_cli.c'],
    'test_imgtool': SYS_SRCS + DATA_SRCS + CODEC_SRCS + ['src/core/spectrum.c', 'tests/test_imgtool.c'],
    'test_path': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + ['src/integrators/path.c', 'tests/test_path.c'],
    'test_bdpt': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + ['src/integrators/bdpt.c', 'tests/test_bdpt.c'],
    'test_sppm': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + ['src/integrators/sppm.c', 'tests/test_sppm.c'],
    'test_function': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + ['src/integrators/function.c', 'tests/test_function.c'],
    'test_wavefront': SYS_SRCS + DATA_SRCS + CODEC_SRCS + CORE_SRCS + GEO_SRCS + SCENE_SRCS + ['src/integrators/path.c', 'src/integrators/wavefront.c', 'tests/test_wavefront.c'],
}

TARGETS = {
    'linux-x64': {
        'os': 'linux', 'arch': 'x64', 'triple': 'x86_64-unknown-linux-gnu',
        'arch_flags': ['-march=x86-64-v3'], 'asm': 'src/sys/start_x86_64.S',
        'os_src': None, 'exe_ext': '', 'lto': True, 'mem_lto': True,
    },
    'linux-arm64': {
        'os': 'linux', 'arch': 'arm64', 'triple': 'aarch64-unknown-linux-gnu',
        'arch_flags': ['-march=armv8-a+simd', '-mno-outline-atomics'], 'asm': 'src/sys/start_aarch64.S',
        'os_src': None, 'exe_ext': '', 'lto': True, 'mem_lto': True,
    },
    'windows-x64': {
        'os': 'windows', 'arch': 'x64', 'triple': 'x86_64-pc-windows-msvc',
        'arch_flags': ['-march=x86-64-v3'], 'asm': 'src/sys/chkstk_win_x64.S',
        'os_src': 'src/sys/os_win.c', 'exe_ext': '.exe', 'machine': 'X64',
        'lto': True, 'mem_lto': False,
    },
    'windows-arm64': {
        'os': 'windows', 'arch': 'arm64', 'triple': 'aarch64-pc-windows-msvc',
        'arch_flags': ['-march=armv8-a+simd', '-mno-outline-atomics'], 'asm': 'src/sys/chkstk_win_arm64.S',
        'os_src': 'src/sys/os_win.c', 'exe_ext': '.exe', 'machine': 'ARM64',
        'lto': True, 'mem_lto': False,
    },
    'macos-arm64': {
        'os': 'macos', 'arch': 'arm64', 'triple': 'arm64-apple-macos11',
        'arch_flags': ['-march=armv8-a+simd', '-mno-outline-atomics'], 'asm': None,
        'os_src': 'src/sys/os_macos.c', 'exe_ext': '', 'lto': True, 'mem_lto': False,
    },
}


def detect_host_target() -> str:
    sys_name = platform.system().lower()
    mach = platform.machine().lower()
    is_arm = mach in ('arm64', 'aarch64')
    if sys_name == 'windows':
        return 'windows-arm64' if is_arm else 'windows-x64'
    if sys_name == 'darwin':
        return 'macos-arm64'
    return 'linux-arm64' if is_arm else 'linux-x64'


def find_tool(name: str, llvm_bin: str | None) -> str:
    if llvm_bin:
        for cand in (name, f'{name}.exe'):
            p = Path(llvm_bin) / cand
            if p.is_file():
                return str(p)
    found = shutil.which(name)
    if found:
        return found
    home_llvm = Path.home() / '.local' / 'llvm-23' / 'bin'
    for cand in (name, f'{name}.exe'):
        p = home_llvm / cand
        if p.is_file():
            return str(p)
    raise FileNotFoundError(f'Required tool not found: {name}')


def find_win_sdk_um(arch: str) -> Path:
    base = Path(r'C:\Program Files (x86)\Windows Kits\10\Lib')
    if not base.is_dir():
        raise FileNotFoundError(f'Windows SDK Lib directory not found: {base}')
    for ver_dir in sorted(base.iterdir(), key=lambda p: p.name, reverse=True):
        um = ver_dir / 'um' / arch
        if (um / 'kernel32.lib').is_file():
            return um
    raise FileNotFoundError(f'Windows SDK um\\{arch}\\kernel32.lib not found under {base}')


def run_cmd(cmd: list[str], cwd: Path = ROOT) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(cmd, cwd=cwd, text=True, capture_output=True)
    if proc.returncode != 0:
        sys.stderr.write(f'FAILED ({proc.returncode}): {" ".join(cmd)}\n')
        if proc.stdout:
            sys.stderr.write(proc.stdout)
        if proc.stderr:
            sys.stderr.write(proc.stderr)
        raise RuntimeError(f'Command failed: {cmd[0]}')
    return proc


def check_zero_crt(target_cfg: dict, exe_path: Path, name: str, readobj: str | None) -> None:
    os_name = target_cfg['os']
    if os_name == 'linux':
        assert readobj is not None
        out = run_cmd([readobj, '--needed-libs', str(exe_path)]).stdout
        m = re.search(r'NeededLibraries\s*\[(.*?)\]', out, re.S)
        if not m or m.group(1).strip():
            raise RuntimeError(f'Zero-CRT FAIL (linux) on {exe_path}:\n{out}')
    elif os_name == 'windows':
        assert readobj is not None
        out = run_cmd([readobj, '--coff-imports', str(exe_path)]).stdout
        blocks = re.findall(r'^\s*(?:Delay)?Import\s*\{\s*$', out, re.M)
        dlls = [d.strip().lower() for d in re.findall(r'^\s*Name:\s*(.+)$', out, re.M)]
        if len(blocks) != len(dlls) or 'kernel32.dll' not in dlls:
            raise RuntimeError(f'Zero-CRT FAIL (windows malformed imports) on {exe_path}:\n{out}')
        allow_ws2 = name in ('pbrt', 'c_test')
        allowed = {'kernel32.dll', 'ws2_32.dll'} if allow_ws2 else {'kernel32.dll'}
        for dll in dlls:
            if dll not in allowed:
                raise RuntimeError(f'Zero-CRT FAIL (windows unexpected DLL {dll}) on {exe_path}:\n{out}')
    elif os_name == 'macos':
        out = run_cmd(['otool', '-L', str(exe_path)]).stdout
        libs = [
            line.strip().split(' (compatibility version', 1)[0]
            for line in out.splitlines()[1:] if line.strip()
        ]
        if libs != ['/usr/lib/libSystem.B.dylib']:
            raise RuntimeError(f'Zero-CRT FAIL (macos) on {exe_path}: {libs}')
    print(f'Zero-CRT OK: {exe_path} ({exe_path.stat().st_size} bytes)')


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--target', choices=sorted(TARGETS), default=detect_host_target())
    ap.add_argument('--float-as-double', action='store_true')
    ap.add_argument('--mode', choices=('apps', 'tests', 'all'), default='all')
    ap.add_argument('--test', action='store_true')
    ap.add_argument('--check-zero-crt', action='store_true')
    ap.add_argument('--compile-only', action='store_true')
    ap.add_argument('--llvm-bin', default=None)
    ap.add_argument('--out-dir', default=None)
    ap.add_argument('--jobs', type=int, default=max(1, os.cpu_count() or 4))
    ap.add_argument('--no-lto', action='store_true')
    args = ap.parse_args()

    cfg = TARGETS[args.target]
    clang = find_tool('clang', args.llvm_bin)
    readobj = None
    if not args.compile_only and cfg['os'] in ('linux', 'windows'):
        readobj = find_tool('llvm-readobj', args.llvm_bin)
    lld_link = find_tool('lld-link', args.llvm_bin) if (not args.compile_only and cfg['os'] == 'windows') else None
    llvm_link = find_tool('llvm-link', args.llvm_bin) if (not args.compile_only and cfg['os'] == 'macos') else None
    sdkroot = None
    if not args.compile_only and cfg['os'] == 'macos':
        sdkroot = run_cmd(['xcrun', '--show-sdk-path']).stdout.strip()
    win_sdk = None
    if not args.compile_only and cfg['os'] == 'windows':
        win_sdk = find_win_sdk_um(cfg['arch'])

    default_out = ROOT / ('build-double' if args.float_as_double else 'build')
    if args.target != detect_host_target():
        default_out = default_out / args.target
    out_dir = Path(args.out_dir).resolve() if args.out_dir else default_out
    obj_dir = out_dir / 'obj'
    obj_dir.mkdir(parents=True, exist_ok=True)

    use_lto = cfg['lto'] and not args.no_lto
    lto_flags = ['-flto=full'] if use_lto else []
    fp64_flags = ['-DPBRT_FLOAT_AS_DOUBLE'] if args.float_as_double else []

    cflags_base = [
        '-std=c23', '-O3', '-target', cfg['triple'], *cfg['arch_flags'], *fp64_flags,
        '-ffreestanding', '-nostdlib', '-nodefaultlibs',
        '-fno-math-errno', '-fno-trapping-math', '-ffp-contract=off',
        '-fno-stack-protector', '-fno-asynchronous-unwind-tables', '-fno-unwind-tables',
        '-ffunction-sections', '-fdata-sections',
        '-Wall', '-Wextra', '-Werror=implicit-function-declaration', '-Wno-unused-function',
        '-Isrc',
    ]
    if cfg['os'] == 'linux':
        cflags_base.append('-fno-plt')

    selected: dict[str, list[str]] = {}
    if args.mode in ('apps', 'all'):
        selected.update(APPS)
    if args.mode in ('tests', 'all'):
        selected.update(TESTS)

    all_c_srcs: list[str] = [MEM_SRC]
    if cfg['os_src']:
        all_c_srcs.append(cfg['os_src'])
    seen = set(all_c_srcs)
    for src_list in selected.values():
        for s in src_list:
            if s not in seen:
                seen.add(s)
                all_c_srcs.append(s)

    def obj_path(src: str) -> Path:
        return obj_dir / Path(src).with_suffix('.o')

    asm_obj: Path | None = None
    if cfg['asm']:
        asm_obj = obj_path(cfg['asm'])
        asm_obj.parent.mkdir(parents=True, exist_ok=True)
        run_cmd([clang, '-target', cfg['triple'], '-c', cfg['asm'], '-o', str(asm_obj)])

    def compile_one(src: str) -> None:
        out = obj_path(src)
        out.parent.mkdir(parents=True, exist_ok=True)
        flags = list(cflags_base)
        if src == MEM_SRC:
            flags.append('-fno-builtin')
            if cfg['mem_lto']:
                flags.extend(lto_flags)
        else:
            flags.extend(lto_flags)
        run_cmd([clang, *flags, '-c', src, '-o', str(out)])

    print(f'Compiling {len(all_c_srcs)} units for {args.target} (fp64={args.float_as_double}, lto={use_lto})...')
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        list(pool.map(compile_one, all_c_srcs))

    if args.compile_only:
        print(f'Compile-only OK: {args.target} ({len(all_c_srcs)} C + {1 if asm_obj else 0} asm)')
        return 0

    mem_obj = obj_path(MEM_SRC)
    os_obj = obj_path(cfg['os_src']) if cfg['os_src'] else None

    for name, src_list in selected.items():
        exe = out_dir / f'{name}{cfg["exe_ext"]}'
        objs = [obj_path(s) for s in src_list]
        if os_obj:
            objs.insert(0, os_obj)
        if cfg['os'] == 'linux':
            link_objs = ([asm_obj] if asm_obj else []) + [mem_obj] + objs
            ld = [clang, '-target', cfg['triple'], '-fuse-ld=lld', '-nostdlib', '-nodefaultlibs', *lto_flags]
            if use_lto:
                ld.append('-Wl,--lto-O3,--icf=safe')
            ld.extend(['-Wl,-e,_start,--gc-sections,--build-id=none', *[str(o) for o in link_objs], '-o', str(exe)])
            run_cmd(ld)
        elif cfg['os'] == 'windows':
            assert lld_link is not None and win_sdk is not None
            link_objs = ([asm_obj] if asm_obj else []) + [mem_obj] + objs
            ld = [
                lld_link, '/NOLOGO', f'/MACHINE:{cfg["machine"]}', '/NODEFAULTLIB',
                '/SUBSYSTEM:CONSOLE', '/ENTRY:mainCRTStartup',
                '/OPT:REF', '/OPT:ICF', '/STACK:8388608',
                f'/OUT:{exe}', f'/LIBPATH:{win_sdk}',
                *[str(o) for o in link_objs],
                'kernel32.lib', 'ws2_32.lib',
            ]
            run_cmd(ld)
        elif cfg['os'] == 'macos':
            assert sdkroot is not None
            if not args.no_lto:
                assert llvm_link is not None
                bc = out_dir / f'.{name}.bc'
                merged_o = out_dir / f'.{name}.merged.o'
                run_cmd([llvm_link, *[str(o) for o in objs], '-o', str(bc)])
                run_cmd([clang, '-target', cfg['triple'], *cfg['arch_flags'], '-O3', '-fno-stack-protector', '-c', str(bc), '-o', str(merged_o)])
                run_cmd([
                    clang, '-target', cfg['triple'], '-isysroot', sdkroot,
                    '-nostdlib', '-Wl,-dead_strip', '-Wl,-e,_main',
                    str(merged_o), str(mem_obj), '-lSystem', '-o', str(exe),
                ])
                bc.unlink(missing_ok=True)
                merged_o.unlink(missing_ok=True)
            else:
                run_cmd([
                    clang, '-target', cfg['triple'], '-isysroot', sdkroot,
                    '-nostdlib', '-Wl,-dead_strip', '-Wl,-e,_main',
                    *[str(o) for o in objs], str(mem_obj), '-lSystem', '-o', str(exe),
                ])

        if args.check_zero_crt:
            check_zero_crt(cfg, exe, name, readobj)

    if args.test:
        for name in TESTS:
            if name not in selected:
                continue
            exe = out_dir / f'{name}{cfg["exe_ext"]}'
            print(f'=== Running {name} ===')
            proc = subprocess.run([str(exe)], cwd=ROOT)
            if proc.returncode != 0:
                sys.stderr.write(f'TEST FAILED: {name} (rc={proc.returncode})\n')
                return proc.returncode

    print(f'DONE: {args.target} ({len(selected)} binaries built)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
