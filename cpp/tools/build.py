#!/usr/bin/env python3
"""Cross-platform Zero-CRT C++20 builder & verifier for pbrt-cpp (5 targets).

Supports: linux-x64, linux-arm64, windows-x64, windows-arm64, macos-arm64.
All 7 CLIs + test_zstd + pbrt_test, FP32 and FP64 (-DPBRT_FLOAT_AS_DOUBLE).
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

SYS_C_SRCS = [
    'src/sys/math.c',
    'src/sys/io_fmt.c',
    'src/sys/thread.c',
    'src/sys/tls.c',
    'src/sys/display.c',
    'src/sys/libc_compat.c',
]
MEM_SRC = 'src/sys/mem.c'
SYS_CXX_SRCS = [
    'src/sys/cxx_abi.cpp',
    'src/sys/iostream_globals.cpp',
]

CODEC_C_SRCS = [
    'src/codec/deflate.c',
    'src/codec/img_exr.c',
    'src/codec/img_ptex.c',
]

EXT_C11_SRCS = [
    'src/ext/utf8proc/utf8proc.c',
]
SKY_C_SRC = 'src/ext/skymodel/ArHosekSkyModel.c'
FLIP_CXX_SRC = 'src/ext/flip/flip.cpp'

EXT_CXX_SRCS = [
    'src/ext/double-conversion/double-conversion/bignum-dtoa.cc',
    'src/ext/double-conversion/double-conversion/bignum.cc',
    'src/ext/double-conversion/double-conversion/cached-powers.cc',
    'src/ext/double-conversion/double-conversion/double-to-string.cc',
    'src/ext/double-conversion/double-conversion/fast-dtoa.cc',
    'src/ext/double-conversion/double-conversion/fixed-dtoa.cc',
    'src/ext/double-conversion/double-conversion/string-to-double.cc',
    'src/ext/double-conversion/double-conversion/strtod.cc',
    'src/ext/lodepng/lodepng.cpp',
    'src/ext/rply/rply.cpp',
]

PBRT_LIB_SRCS = [
    'src/pbrt/bsdf.cpp',
    'src/pbrt/bssrdf.cpp',
    'src/pbrt/bxdfs.cpp',
    'src/pbrt/cameras.cpp',
    'src/pbrt/film.cpp',
    'src/pbrt/filters.cpp',
    'src/pbrt/interaction.cpp',
    'src/pbrt/lights.cpp',
    'src/pbrt/lightsamplers.cpp',
    'src/pbrt/materials.cpp',
    'src/pbrt/media.cpp',
    'src/pbrt/options.cpp',
    'src/pbrt/paramdict.cpp',
    'src/pbrt/parser.cpp',
    'src/pbrt/pbrt.cpp',
    'src/pbrt/ray.cpp',
    'src/pbrt/samplers.cpp',
    'src/pbrt/scene.cpp',
    'src/pbrt/shapes.cpp',
    'src/pbrt/textures.cpp',
    'src/pbrt/cpu/aggregates.cpp',
    'src/pbrt/cpu/integrators.cpp',
    'src/pbrt/cpu/primitive.cpp',
    'src/pbrt/cpu/render.cpp',
    'src/pbrt/wavefront/cpu_tiled.cpp',
    'src/pbrt/wavefront/aggregate.cpp',
    'src/pbrt/wavefront/camera.cpp',
    'src/pbrt/wavefront/film.cpp',
    'src/pbrt/wavefront/integrator.cpp',
    'src/pbrt/wavefront/media.cpp',
    'src/pbrt/wavefront/samples.cpp',
    'src/pbrt/wavefront/surfscatter.cpp',
    'src/pbrt/wavefront/subsurface.cpp',
    'src/pbrt/wavefront/wavefront.cpp',
    'src/pbrt/util/args.cpp',
    'src/pbrt/util/bluenoise.cpp',
    'src/pbrt/util/buffercache.cpp',
    'src/pbrt/util/check.cpp',
    'src/pbrt/util/color.cpp',
    'src/pbrt/util/colorspace.cpp',
    'src/pbrt/util/display.cpp',
    'src/pbrt/util/error.cpp',
    'src/pbrt/util/file.cpp',
    'src/pbrt/util/float.cpp',
    'src/pbrt/util/image.cpp',
    'src/pbrt/util/log.cpp',
    'src/pbrt/util/loopsubdiv.cpp',
    'src/pbrt/util/lowdiscrepancy.cpp',
    'src/pbrt/util/math.cpp',
    'src/pbrt/util/memory.cpp',
    'src/pbrt/util/mesh.cpp',
    'src/pbrt/util/mipmap.cpp',
    'src/pbrt/util/noise.cpp',
    'src/pbrt/util/parallel.cpp',
    'src/pbrt/util/pmj02tables.cpp',
    'src/pbrt/util/primes.cpp',
    'src/pbrt/util/print.cpp',
    'src/pbrt/util/progressreporter.cpp',
    'src/pbrt/util/pstd.cpp',
    'src/pbrt/util/rng.cpp',
    'src/pbrt/util/sampling.cpp',
    'src/pbrt/util/scattering.cpp',
    'src/pbrt/util/sobolmatrices.cpp',
    'src/pbrt/util/spectrum.cpp',
    'src/pbrt/util/stats.cpp',
    'src/pbrt/util/stbimage.cpp',
    'src/pbrt/util/string.cpp',
    'src/pbrt/util/transform.cpp',
    'src/pbrt/util/vecmath.cpp',
]

PBRT_TEST_SRCS = [
    'src/pbrt/cmd/cyhair2pbrt_test.cpp',
    'src/pbrt/cmd/imgtool_test.cpp',
    'src/pbrt/cmd/pspec_test.cpp',
    'src/pbrt/cmd/pbrt_test.cpp',
    'src/pbrt/bsdfs_test.cpp',
    'src/pbrt/cameras_test.cpp',
    'src/pbrt/film_test.cpp',
    'src/pbrt/filters_test.cpp',
    'src/pbrt/lights_test.cpp',
    'src/pbrt/lightsamplers_test.cpp',
    'src/pbrt/media_test.cpp',
    'src/pbrt/parser_test.cpp',
    'src/pbrt/samplers_test.cpp',
    'src/pbrt/scene_test.cpp',
    'src/pbrt/shapes_test.cpp',
    'src/pbrt/surface_test.cpp',
    'src/pbrt/textures_test.cpp',
    'src/pbrt/cpu/aggregates_test.cpp',
    'src/pbrt/cpu/integrators_test.cpp',
    'src/pbrt/wavefront/workitems_test.cpp',
    'src/pbrt/util/angles_test.cpp',
    'src/pbrt/util/args_test.cpp',
    'src/pbrt/util/buffercache_test.cpp',
    'src/pbrt/util/color_test.cpp',
    'src/pbrt/util/containers_test.cpp',
    'src/pbrt/util/file_test.cpp',
    'src/pbrt/util/float_test.cpp',
    'src/pbrt/util/hash_test.cpp',
    'src/pbrt/util/image_test.cpp',
    'src/pbrt/util/math_test.cpp',
    'src/pbrt/util/parallel_test.cpp',
    'src/pbrt/util/print_test.cpp',
    'src/pbrt/util/pstd_test.cpp',
    'src/pbrt/util/rng_test.cpp',
    'src/pbrt/util/sampling_test.cpp',
    'src/pbrt/util/spectrum_test.cpp',
    'src/pbrt/util/splines_test.cpp',
    'src/pbrt/util/string_test.cpp',
    'src/pbrt/util/taggedptr_test.cpp',
    'src/pbrt/util/transform_test.cpp',
    'src/pbrt/util/vecmath_test.cpp',
]

RGB2SPEC_FULL = 'src/pbrt/util/rgb2spec_tables.cpp'
RGB2SPEC_STUB = 'src/pbrt/util/rgb2spec_tables_stub.cpp'

APPS = {
    'pbrt':         {'extra': ['src/pbrt/cmd/pbrt.cpp', RGB2SPEC_FULL], 'use_pbrt_lib': True},
    'imgtool':      {'extra': ['src/pbrt/cmd/imgtool.cpp', FLIP_CXX_SRC, SKY_C_SRC, RGB2SPEC_STUB], 'use_pbrt_lib': True},
    'plytool':      {'extra': ['src/pbrt/cmd/plytool.cpp', RGB2SPEC_STUB], 'use_pbrt_lib': True},
    'pspec':        {'extra': ['src/pbrt/cmd/pspec.cpp', RGB2SPEC_STUB], 'use_pbrt_lib': True},
    'nanovdb2pbrt': {'extra': ['src/pbrt/cmd/nanovdb2pbrt.cpp', RGB2SPEC_STUB], 'use_pbrt_lib': True},
    'cyhair2pbrt':  {'extra': ['src/pbrt/cmd/cyhair2pbrt.cpp', RGB2SPEC_STUB], 'use_pbrt_lib': True},
    'rgb2spec_opt': {'extra': ['src/pbrt/cmd/rgb2spec_opt.cpp'], 'use_pbrt_lib': False},
}

TESTS = {
    'test_zstd': {'extra': ['tests/test_zstd.cpp'], 'use_pbrt_lib': False},
    'pbrt_test': {'extra': PBRT_TEST_SRCS + [FLIP_CXX_SRC, SKY_C_SRC, RGB2SPEC_FULL], 'use_pbrt_lib': True},
}

TARGETS = {
    'linux-x64': {
        'os': 'linux', 'arch': 'x64', 'triple': 'x86_64-unknown-linux-gnu',
        'arch_flags': ['-march=x86-64-v3'], 'asm': 'src/sys/start_x86_64.S',
        'os_src': None, 'exe_ext': '', 'os_def': ['-DPBRT_IS_LINUX'], 'entry': '_start',
    },
    'linux-arm64': {
        'os': 'linux', 'arch': 'arm64', 'triple': 'aarch64-unknown-linux-gnu',
        'arch_flags': ['-march=armv8-a+simd', '-mno-outline-atomics'], 'asm': 'src/sys/start_aarch64.S',
        'os_src': None, 'exe_ext': '', 'os_def': ['-DPBRT_IS_LINUX'], 'entry': '_start',
    },
    'windows-x64': {
        'os': 'windows', 'arch': 'x64', 'triple': 'x86_64-pc-windows-msvc',
        'arch_flags': ['-march=x86-64-v3'], 'asm': 'src/sys/chkstk_win_x64.S',
        'os_src': 'src/sys/os_win.c', 'exe_ext': '.exe', 'machine': 'X64',
        'os_def': ['-DPBRT_IS_WINDOWS', '-DNOMINMAX'], 'entry': 'mainCRTStartup',
    },
    'windows-arm64': {
        'os': 'windows', 'arch': 'arm64', 'triple': 'aarch64-pc-windows-msvc',
        'arch_flags': ['-march=armv8-a+simd', '-mno-outline-atomics'], 'asm': 'src/sys/chkstk_win_arm64.S',
        'os_src': 'src/sys/os_win.c', 'exe_ext': '.exe', 'machine': 'ARM64',
        'os_def': ['-DPBRT_IS_WINDOWS', '-DNOMINMAX'], 'entry': 'mainCRTStartup',
    },
    'macos-arm64': {
        'os': 'macos', 'arch': 'arm64', 'triple': 'arm64-apple-macos11',
        'arch_flags': ['-march=armv8-a+simd', '-mno-outline-atomics'], 'asm': None,
        'os_src': 'src/sys/os_macos.c', 'exe_ext': '', 'os_def': ['-DPBRT_IS_OSX'], 'entry': '_cpp_mac_entry',
    },
}

INCLUDE_FLAGS = [
    '-isystem', 'src/zstd',
    '-Isrc',
    '-Isrc/pbrt/generated',
    '-Isrc/ext',
    '-Isrc/ext/double-conversion',
    '-Isrc/ext/filesystem',
    '-Isrc/ext/openvdb/nanovdb',
    '-Isrc/ext/stb',
    '-Isrc/ext/qoi',
    '-Isrc/ext/lodepng',
    '-Isrc/ext/rply',
    '-Isrc/ext/utf8proc',
    '-Isrc/ext/flip',
    '-Isrc/ext/skymodel',
]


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
    home_llvm = Path.home() / '.local' / 'llvm-23' / 'bin'
    for cand in (name, f'{name}.exe'):
        p = home_llvm / cand
        if p.is_file():
            return str(p)
    found = shutil.which(name)
    if found:
        return found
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
        sys.stderr.write(f'FAILED ({proc.returncode}): {" ".join(cmd[:12])} ...\n')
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
        out = run_cmd([readobj, '--needed-libs', '--program-headers', str(exe_path)]).stdout
        m = re.search(r'NeededLibraries\s*\[(.*?)\]', out, re.S)
        if not m or m.group(1).strip():
            raise RuntimeError(f'Zero-CRT FAIL (linux needed-libs) on {exe_path}:\n{out}')
        if 'PT_INTERP' in out or 'PT_DYNAMIC' in out:
            raise RuntimeError(f'Zero-CRT FAIL (linux PT_INTERP/PT_DYNAMIC) on {exe_path}:\n{out}')
    elif os_name == 'windows':
        assert readobj is not None
        out = run_cmd([readobj, '--coff-imports', str(exe_path)]).stdout
        blocks = re.findall(r'^\s*(?:Delay)?Import\s*\{\s*$', out, re.M)
        dlls = [d.strip().lower() for d in re.findall(r'^\s*Name:\s*(.+)$', out, re.M)]
        if len(blocks) != len(dlls) or 'kernel32.dll' not in dlls:
            raise RuntimeError(f'Zero-CRT FAIL (windows malformed imports) on {exe_path}:\n{out}')
        allow_ws2 = name in ('pbrt', 'pbrt-base', 'imgtool', 'plytool', 'pspec', 'pbrt_test', 'test_zstd')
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
    ap.add_argument('--only', action='append', default=[], help='Build only named target(s)')
    ap.add_argument('--lto', choices=('thin', 'full', 'none'), default='full')
    ap.add_argument('--pbrt-output-name', default='pbrt')
    ap.add_argument('--unwind', action='store_true', help='Linux x64 perf build in OUT/unwind')
    ap.add_argument('--native', action='store_true')
    ap.add_argument('--conservative-fp', action='store_true')
    ap.add_argument('--test', action='store_true')
    ap.add_argument('--check-zero-crt', action='store_true')
    ap.add_argument('--compile-only', action='store_true')
    ap.add_argument('--llvm-bin', default=None)
    ap.add_argument('--out-dir', default=None)
    ap.add_argument('--jobs', type=int, default=max(1, os.cpu_count() or 4))
    args = ap.parse_args()

    cfg = TARGETS[args.target]
    clang = find_tool('clang', args.llvm_bin)
    clangxx = find_tool('clang++', args.llvm_bin)
    llvm_ar = find_tool('llvm-ar', args.llvm_bin)
    readobj = None
    if not args.compile_only and cfg['os'] in ('linux', 'windows'):
        readobj = find_tool('llvm-readobj', args.llvm_bin)
    lld_link = find_tool('lld-link', args.llvm_bin) if (not args.compile_only and cfg['os'] == 'windows') else None
    llvm_link = find_tool('llvm-link', args.llvm_bin) if (not args.compile_only and cfg['os'] == 'macos' and args.lto != 'none') else None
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
    if args.unwind:
        if args.target != 'linux-x64' or args.compile_only:
            ap.error('--unwind requires a linked Linux x64 build')
        out_dir /= 'unwind'
    obj_dir = out_dir / 'obj'
    obj_dir.mkdir(parents=True, exist_ok=True)

    selected: dict[str, dict] = {}
    if args.mode in ('apps', 'all'):
        selected.update(APPS)
    if args.mode in ('tests', 'all'):
        selected.update(TESTS)
    if args.only:
        only_set = set(args.only)
        selected = {k: v for k, v in selected.items() if k in only_set}
        if not selected:
            raise ValueError(f'No matching targets for --only={args.only}')

    need_pbrt_lib = any(spec['use_pbrt_lib'] for spec in selected.values())

    if args.native:
        arch_flags = ['-mcpu=native', '-mno-outline-atomics'] if 'arm64' in args.target else ['-march=native']
    else:
        arch_flags = list(cfg['arch_flags'])
    lto_flags = [] if args.lto == 'none' else [f'-flto={args.lto}']
    defs = [
        '-DCPP_ZERO_CRT',
        '-DNDEBUG',
        '-DPBRT_NOINLINE=__attribute__((noinline))',
        '-DPBRT_RESTRICT=__restrict__',
        '-DPBRT_HAVE_POSIX_MEMALIGN',
        '-DUTF8PROC_STATIC',
        '-DNANOVDB_USE_ZIP',
        *cfg['os_def'],
    ]
    if args.float_as_double:
        defs.append('-DPBRT_FLOAT_AS_DOUBLE')
    if args.conservative_fp:
        defs.append('-DPBRT_CONSERVATIVE_FP')

    # Even a freestanding declaration of exp et al. is a Clang builtin by
    # default. Constant folding can then use the build host's libm instead
    # of the target kernels. Keep the exact hardware sqrt and FMA builtins.
    portable_math = (
        'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'atan2',
        'sinh', 'cosh', 'tanh', 'asinh', 'acosh', 'atanh',
        'exp', 'exp2', 'expm1', 'log', 'log2', 'log10', 'log1p',
        'pow', 'cbrt', 'erf', 'erfc', 'hypot', 'fmod', 'frexp', 'ldexp',
        'round', 'lround', 'llround',
    )
    common_flags = [
        *(f'-fno-builtin-{name}{suffix}' for name in portable_math for suffix in ('', 'f')),
        '-O3', '-target', cfg['triple'], *arch_flags, *defs,
        '-nostdlibinc', '-nostdlib', '-nodefaultlibs',
        '-fno-math-errno', '-fno-trapping-math', '-ffp-contract=off',
        '-fno-stack-protector',
        *(['-fasynchronous-unwind-tables'] if args.unwind else
          ['-fno-asynchronous-unwind-tables', '-fno-unwind-tables']),
        '-ffunction-sections', '-fdata-sections',
        '-fvisibility=hidden', '-fomit-frame-pointer',
        *INCLUDE_FLAGS,
    ]
    if cfg['os'] == 'linux':
        common_flags.extend(['-fno-plt', '-fno-semantic-interposition'])

    c23_flags = [clang, '-std=c23', '-ffreestanding', *common_flags, '-Wno-unused-function']
    c11_flags = [clang, '-std=c11', '-ffreestanding', *common_flags, '-Wno-unused-function']
    cxx_flags = [
        clangxx, '-std=c++20', *common_flags,
        '-fno-exceptions', '-fno-rtti',
        '-fvisibility-inlines-hidden',
        '-Wno-deprecated-this-capture', '-Wno-unused-variable',
        '-Wno-unused-parameter', '-Wno-unused-function',
        '-Wno-sign-compare', '-Wno-missing-field-initializers',
        '-Wno-null-conversion', '-Wno-deprecated-declarations',
        '-Wno-inconsistent-missing-override',
    ]

    rt_srcs = [MEM_SRC] + SYS_C_SRCS + SYS_CXX_SRCS
    if cfg['os_src']:
        rt_srcs.append(cfg['os_src'])

    lib_srcs: list[str] = []
    if need_pbrt_lib:
        lib_srcs = CODEC_C_SRCS + EXT_C11_SRCS + EXT_CXX_SRCS + PBRT_LIB_SRCS

    all_srcs: list[str] = []
    seen = set()
    for s in rt_srcs + lib_srcs:
        if s not in seen:
            seen.add(s)
            all_srcs.append(s)
    for spec in selected.values():
        for s in spec['extra']:
            if s not in seen:
                seen.add(s)
                all_srcs.append(s)

    def obj_path(src: str) -> Path:
        return obj_dir / Path(src).with_suffix('.o')

    asm_obj: Path | None = None
    if cfg['asm']:
        asm_obj = obj_path(cfg['asm'])
        asm_obj.parent.mkdir(parents=True, exist_ok=True)
        run_cmd([clang, '-target', cfg['triple'], '-c', cfg['asm'], '-o', str(asm_obj)])

    def compile_one(src: str) -> tuple[str, str | None]:
        out = obj_path(src)
        out.parent.mkdir(parents=True, exist_ok=True)
        if src == MEM_SRC:
            cmd = list(c23_flags) + ['-fno-builtin']
            if cfg['os'] == 'linux':
                cmd.extend(lto_flags)
        elif cfg['os_src'] and src == cfg['os_src']:
            cmd = list(c23_flags)
        elif src in EXT_C11_SRCS or src == SKY_C_SRC:
            cmd = list(c11_flags) + lto_flags
        elif src.endswith('.c'):
            cmd = list(c23_flags) + lto_flags
        else:
            cmd = list(cxx_flags) + lto_flags
        # Keep color.cpp fast to compile with #embed (already binary).
        cmd.extend(['-c', src, '-o', str(out)])
        proc = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True)
        if proc.returncode != 0:
            return src, (proc.stderr or proc.stdout or f'exit {proc.returncode}')
        return src, None

    print(f'Compiling {len(all_srcs)} units for {args.target} (fp64={args.float_as_double}, lto={args.lto}, jobs={args.jobs})...')
    failures: list[tuple[str, str]] = []
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        for src, err in pool.map(compile_one, all_srcs):
            if err is not None:
                failures.append((src, err))

    if failures:
        sys.stderr.write(f'\n{len(failures)} compilation failure(s):\n')
        for src, err in failures[:12]:
            sys.stderr.write(f'--- {src} ---\n{err[:2500]}\n')
        if len(failures) > 12:
            sys.stderr.write(f'... and {len(failures) - 12} more.\n')
        return 1

    if args.compile_only:
        print(f'Compile-only OK: {args.target} ({len(all_srcs)} units + {1 if asm_obj else 0} asm)')
        return 0

    rt_objs = ([asm_obj] if asm_obj else []) + [obj_path(s) for s in rt_srcs]
    pbrt_archive: Path | None = None
    if need_pbrt_lib:
        pbrt_archive = out_dir / 'libpbrt.a'
        pbrt_archive.unlink(missing_ok=True)
        lib_objs = [str(obj_path(s)) for s in lib_srcs]
        # Chunk llvm-ar invocations in case command line is long.
        for i in range(0, len(lib_objs), 64):
            run_cmd([llvm_ar, 'rcs', str(pbrt_archive), *lib_objs[i:i + 64]])

    for name, spec in selected.items():
        out_name = args.pbrt_output_name if name == 'pbrt' else name
        exe = out_dir / f'{out_name}{cfg["exe_ext"]}'
        objs = [str(obj_path(s)) for s in spec['extra']]
        if spec['use_pbrt_lib']:
            assert pbrt_archive is not None
            objs.append(str(pbrt_archive))
        objs.extend(str(o) for o in rt_objs)

        if name == 'pbrt':
            (obj_dir / '.lto').write_text((lto_flags[0] if lto_flags else '') + '\n')
            (obj_dir / '.arch').write_text(' '.join(arch_flags) + '\n')
            pbrt_inputs = ([str(asm_obj.resolve())] if asm_obj else [])
            pbrt_inputs.extend(str(obj_path(s).resolve()) for s in spec['extra'])
            pbrt_inputs.extend(str(obj_path(s).resolve()) for s in lib_srcs)
            pbrt_inputs.extend(str(obj_path(s).resolve()) for s in rt_srcs)
            (out_dir / 'pbrt.objects').write_text('\n'.join(pbrt_inputs) + '\n')

        if cfg['os'] == 'linux':
            ld = [
                clangxx, '-target', cfg['triple'], '-static', '-fuse-ld=lld',
                '-nostdlib', '-nodefaultlibs', *lto_flags,
            ]
            if args.lto != 'none':
                ld.append('-Wl,--lto-O3,--icf=safe')
            ld.extend([f'-Wl,-e,{cfg["entry"]},--gc-sections,--build-id=none'])
            if args.unwind:
                ld.append('-Wl,-z,separate-code')
            ld.extend(objs)
            ld.extend(['-o', str(exe)])
            run_cmd(ld)
        elif cfg['os'] == 'windows':
            assert lld_link is not None and win_sdk is not None
            ld = [
                lld_link, '/NOLOGO', f'/MACHINE:{cfg["machine"]}', '/NODEFAULTLIB',
                '/SUBSYSTEM:CONSOLE', f'/ENTRY:{cfg["entry"]}',
                '/INCLUDE:_tls_used',
                '/OPT:REF', '/OPT:ICF', '/STACK:8388608',
            ]
            if args.lto != 'none':
                ld.append('/OPT:LLDLTO=3')
            ld.extend([
                f'/OUT:{exe}', f'/LIBPATH:{win_sdk}',
                *objs,
                'kernel32.lib', 'ws2_32.lib',
            ])
            run_cmd(ld)
        elif cfg['os'] == 'macos':
            assert sdkroot is not None
            if args.lto != 'none':
                assert llvm_link is not None
                bc_objs = [str(obj_path(s)) for s in spec['extra']]
                if spec['use_pbrt_lib']:
                    bc_objs.extend(str(obj_path(s)) for s in lib_srcs)
                bc_objs.extend(str(obj_path(s)) for s in rt_srcs if s not in (MEM_SRC, cfg['os_src']))
                bc = out_dir / f'.{name}.bc'
                merged_o = out_dir / f'.{name}.merged.o'
                native_objs = [str(obj_path(MEM_SRC)), str(obj_path(cfg['os_src']))]
                run_cmd([llvm_link, *bc_objs, '-o', str(bc)])
                run_cmd([
                    clang, '-target', cfg['triple'], *arch_flags, '-O3',
                    '-ffp-contract=off', '-fno-math-errno', '-fno-trapping-math',
                    '-fno-stack-protector', '-fno-asynchronous-unwind-tables', '-fno-unwind-tables',
                    '-ffunction-sections', '-fdata-sections',
                    '-c', str(bc), '-o', str(merged_o),
                ])
                run_cmd([
                    clangxx, '-target', cfg['triple'], '-isysroot', sdkroot,
                    '-nostdlib', '-Wl,-dead_strip', f'-Wl,-e,{cfg["entry"]}',
                    str(merged_o), *native_objs, '-lSystem', '-o', str(exe),
                ])
                bc.unlink(missing_ok=True)
                merged_o.unlink(missing_ok=True)
            else:
                ld = [
                    clangxx, '-target', cfg['triple'], '-isysroot', sdkroot,
                    '-nostdlib', '-Wl,-dead_strip', f'-Wl,-e,{cfg["entry"]}',
                    *objs, '-lSystem', '-o', str(exe),
                ]
                run_cmd(ld)

        if args.check_zero_crt:
            check_zero_crt(cfg, exe, name, readobj)

    # The test runner works in the binary directory, which can be outside
    # the source tree. Keep the shared fixtures next to the test executable.
    if 'pbrt_test' in selected:
        data_dir = out_dir / 'testdata'
        data_dir.mkdir(exist_ok=True)
        for filename in ('triangle-filter.ptx', 'quad-filter.ptx', 'rgb-filter.ptx',
                         'comp_piz.exr', 'comp_dwaa_v1.exr', 'comp_dwaa_v2.exr'):
            shutil.copyfile(ROOT.parent / 'll/tests/data' / filename, data_dir / filename)
        for filename in ('piz16.exr', 'dwaa-rgba.exr', 'dwaa-tiled-layers.exr',
                         'dwab-y.exr', 'multipart.exr', 'b44-plinear.exr'):
            shutil.copyfile(ROOT.parent / 'cs/tests/Pbrt.Tests/Data' / filename, data_dir / filename)

    if args.test:
        for name in TESTS:
            if name not in selected:
                continue
            exe = out_dir / f'{name}{cfg["exe_ext"]}'
            print(f'=== Running {name} ===')
            cmd = [str(exe)]
            if name == 'pbrt_test':
                cmd = [sys.executable, str(ROOT / 'tools/run_tests.py'), *cmd]
            proc = subprocess.run(cmd, cwd=out_dir)
            if proc.returncode != 0:
                sys.stderr.write(f'TEST FAILED: {name} (rc={proc.returncode})\n')
                return proc.returncode

    print(f'DONE: {args.target} ({len(selected)} binaries built)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
