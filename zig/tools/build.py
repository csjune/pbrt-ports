#!/usr/bin/env python3
"""Cross-platform Zero-CRT Zig 0.17.1 builder & verifier for pbrt-zig (5 targets).

Supports: linux-x64, linux-arm64, windows-x64, windows-arm64, macos-arm64.
Generates missing LUT binaries (`zig/data/*.bin`) automatically when needed.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import platform
import re
import shutil
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent

APP_NAMES = [
    'pbrt',
    'imgtool',
    'plytool',
    'pspec',
    'nanovdb2pbrt',
    'rgb2spec_opt',
    'cyhair2pbrt',
]

TARGETS = {
    'linux-x64': {
        'os': 'linux', 'arch': 'x64', 'zig_target': 'x86_64-linux',
        'zig_cpu': 'x86_64_v3', 'exe_ext': '',
    },
    'linux-arm64': {
        'os': 'linux', 'arch': 'arm64', 'zig_target': 'aarch64-linux',
        'zig_cpu': 'baseline', 'exe_ext': '',
    },
    'windows-x64': {
        'os': 'windows', 'arch': 'x64', 'zig_target': 'x86_64-windows',
        'zig_cpu': 'x86_64_v3', 'exe_ext': '.exe',
    },
    'windows-arm64': {
        'os': 'windows', 'arch': 'arm64', 'zig_target': 'aarch64-windows',
        'zig_cpu': 'baseline', 'exe_ext': '.exe',
    },
    'macos-arm64': {
        'os': 'macos', 'arch': 'arm64', 'zig_target': 'aarch64-macos',
        'zig_cpu': 'apple_m1', 'exe_ext': '',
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


def find_zig(zig_arg: str | None) -> str:
    if zig_arg:
        return zig_arg
    for base in (
        Path.home() / '.local' / 'zig-0.17.1',
        Path.home() / '.local' / 'zig',
    ):
        for exe in ('zig', 'zig.exe'):
            cand = base / exe
            if cand.is_file():
                return str(cand)
    found = shutil.which('zig')
    if found:
        return found
    raise RuntimeError('zig compiler not found (set --zig or install Zig 0.17.1 in PATH)')


def find_tool(name: str, llvm_bin: str | None) -> str | None:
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
    return None


def run_cmd(cmd: list[str], cwd: Path = ROOT, capture: bool = False) -> subprocess.CompletedProcess:
    proc = subprocess.run(cmd, cwd=cwd, text=True, capture_output=capture)
    if proc.returncode != 0:
        if capture:
            sys.stderr.write(proc.stdout)
            sys.stderr.write(proc.stderr)
        raise RuntimeError(f'Command failed ({proc.returncode}): {" ".join(cmd)}')
    return proc


def ensure_lut_bins() -> None:
    required = [
        ROOT / 'data' / 'sobol_m32.bin',
        ROOT / 'data' / 'sobol_vdc.bin',
        ROOT / 'data' / 'sobol_vdc_inv.bin',
        ROOT / 'data' / 'pmj02.bin',
        ROOT / 'data' / 'bluenoise.bin',
    ]
    if all(p.is_file() for p in required):
        return
    print('Generating missing LUT binary tables via zig/tools/gen_tables.py...')
    run_cmd([sys.executable, str(ROOT / 'tools' / 'gen_tables.py')], cwd=ROOT.parent)


def _check_elf_zero_crt_py(exe_path: Path) -> None:
    data = exe_path.read_bytes()
    if len(data) < 64 or data[:4] != b'\x7fELF' or data[4] != 2 or data[5] != 1:
        raise RuntimeError(f'Zero-CRT FAIL (linux invalid ELF64 LE): {exe_path}')
    e_phoff = struct.unpack_from('<Q', data, 32)[0]
    e_phentsize, e_phnum = struct.unpack_from('<HH', data, 54)
    for i in range(e_phnum):
        p_type = struct.unpack_from('<I', data, e_phoff + i * e_phentsize)[0]
        if p_type in (2, 3):  # PT_DYNAMIC (2) or PT_INTERP (3)
            raise RuntimeError(f'Zero-CRT FAIL (linux PT_DYNAMIC/PT_INTERP={p_type}): {exe_path}')


def _pe_import_dlls_py(exe_path: Path) -> list[str]:
    data = exe_path.read_bytes()
    if len(data) < 64 or data[:2] != b'MZ':
        raise RuntimeError(f'Zero-CRT FAIL (windows invalid MZ): {exe_path}')
    pe_off = struct.unpack_from('<I', data, 0x3C)[0]
    if data[pe_off:pe_off + 4] != b'PE\x00\x00':
        raise RuntimeError(f'Zero-CRT FAIL (windows invalid PE): {exe_path}')
    n_sec = struct.unpack_from('<H', data, pe_off + 6)[0]
    opt_sz = struct.unpack_from('<H', data, pe_off + 20)[0]
    opt_off = pe_off + 24
    magic = struct.unpack_from('<H', data, opt_off)[0]
    if magic != 0x20B:  # PE32+
        raise RuntimeError(f'Zero-CRT FAIL (windows expected PE32+): {exe_path}')
    imp_rva, imp_sz = struct.unpack_from('<II', data, opt_off + 112 + 8)  # DataDirectory[1]
    if imp_rva == 0 or imp_sz == 0:
        return []
    sec_off = opt_off + opt_sz
    sections = []
    for i in range(n_sec):
        s_off = sec_off + i * 40
        vsize, vaddr, raw_sz, raw_ptr = struct.unpack_from('<IIII', data, s_off + 8)
        sections.append((vaddr, max(vsize, raw_sz), raw_ptr))

    def rva_to_off(rva: int) -> int:
        for vaddr, span, raw_ptr in sections:
            if vaddr <= rva < vaddr + span:
                return raw_ptr + (rva - vaddr)
        raise RuntimeError(f'Zero-CRT FAIL (windows unmapped RVA {rva:#x}): {exe_path}')

    dlls: list[str] = []
    off = rva_to_off(imp_rva)
    while off + 20 <= len(data):
        orig_first, _, _, name_rva, first_thunk = struct.unpack_from('<IIIII', data, off)
        if orig_first == 0 and name_rva == 0 and first_thunk == 0:
            break
        n_off = rva_to_off(name_rva)
        end = data.index(0, n_off)
        dlls.append(data[n_off:end].decode('ascii').lower())
        off += 20
    return dlls


def check_zero_crt(cfg: dict, exe_path: Path, name: str, readobj: str | None, objdump: str | None) -> None:
    os_name = cfg['os']
    if os_name == 'linux':
        if readobj:
            out = run_cmd([readobj, '--needed-libs', str(exe_path)], capture=True).stdout
            m = re.search(r'NeededLibraries\s*\[(.*?)\]', out, re.S)
            if not m or m.group(1).strip():
                raise RuntimeError(f'Zero-CRT FAIL (linux) on {exe_path}:\n{out}')
        else:
            _check_elf_zero_crt_py(exe_path)
    elif os_name == 'windows':
        if readobj:
            out = run_cmd([readobj, '--coff-imports', str(exe_path)], capture=True).stdout
            blocks = re.findall(r'^\s*(?:Delay)?Import\s*\{\s*$', out, re.M)
            dlls = [d.strip().lower() for d in re.findall(r'^\s*Name:\s*(.+)$', out, re.M)]
            if len(blocks) != len(dlls) or not dlls:
                raise RuntimeError(f'Zero-CRT FAIL (windows malformed imports) on {exe_path}:\n{out}')
        else:
            dlls = _pe_import_dlls_py(exe_path)
            if not dlls:
                raise RuntimeError(f'Zero-CRT FAIL (windows no imports found) on {exe_path}')
        allowed = {'kernel32.dll', 'ntdll.dll', 'ws2_32.dll'}
        for dll in dlls:
            if dll not in allowed:
                raise RuntimeError(f'Zero-CRT FAIL (windows unexpected DLL {dll}) on {exe_path}: {dlls}')
    elif os_name == 'macos':
        if platform.system().lower() == 'darwin' and shutil.which('otool'):
            out = run_cmd(['otool', '-L', str(exe_path)], capture=True).stdout
            libs = [
                line.strip().split(' (compatibility version', 1)[0]
                for line in out.splitlines()[1:] if line.strip()
            ]
        elif objdump:
            out = run_cmd([objdump, '--macho', '--dylibs-used', str(exe_path)], capture=True).stdout
            libs = [
                line.strip().split(' (compatibility version', 1)[0]
                for line in out.splitlines()[1:] if line.strip()
            ]
        else:
            raise RuntimeError('otool or llvm-objdump required for macOS Zero-CRT check')
        if libs != ['/usr/lib/libSystem.B.dylib']:
            raise RuntimeError(f'Zero-CRT FAIL (macos) on {exe_path}: {libs}')
    print(f'Zero-CRT OK: {exe_path} ({exe_path.stat().st_size:,} bytes)')


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--target', choices=sorted(TARGETS), default=detect_host_target())
    ap.add_argument('--float-as-double', action='store_true')
    ap.add_argument('--native', action='store_true', help='Use -Dcpu=native on host target')
    ap.add_argument('--debug', action='store_true', help='Build Debug instead of ReleaseFast')
    ap.add_argument('--test', action='store_true', help='Run unit test suite')
    ap.add_argument('--check-zero-crt', action='store_true')
    ap.add_argument('--zig', default=None)
    ap.add_argument('--llvm-bin', default=None)
    ap.add_argument('--out-dir', default=None)
    args = ap.parse_args()

    ensure_lut_bins()

    host_target = detect_host_target()
    is_cross = args.target != host_target
    cfg = TARGETS[args.target]
    zig = find_zig(args.zig)
    readobj = find_tool('llvm-readobj', args.llvm_bin)
    objdump = find_tool('llvm-objdump', args.llvm_bin)

    default_out = ROOT / ('build-double' if args.float_as_double else 'build')
    if is_cross:
        default_out = default_out / args.target
    out_dir = Path(args.out_dir).resolve() if args.out_dir else default_out
    out_dir.mkdir(parents=True, exist_ok=True)

    stage_dir = out_dir / '.stage'
    cmd = [zig, 'build', '--prefix', str(stage_dir)]
    if not args.debug:
        cmd.append('-Drelease')
    if args.float_as_double:
        cmd.append('-Dfloat_as_double=true')
    if is_cross or not args.native:
        cmd.extend([f'-Dtarget={cfg["zig_target"]}', f'-Dcpu={cfg["zig_cpu"]}'])
    else:
        cmd.append('-Dcpu=native')

    print(f'Building pbrt-zig for {args.target} (fp64={args.float_as_double}, debug={args.debug})...')
    run_cmd(cmd, cwd=ROOT)

    bin_dir = stage_dir / 'bin'
    for name in APP_NAMES:
        src = bin_dir / f'{name}{cfg["exe_ext"]}'
        dst = out_dir / f'{name}{cfg["exe_ext"]}'
        if not src.is_file():
            raise RuntimeError(f'Missing built binary: {src}')
        shutil.copy2(src, dst)
        if args.check_zero_crt:
            check_zero_crt(cfg, dst, name, readobj, objdump)

    if args.test:
        if is_cross:
            raise RuntimeError(f'Cannot execute --test for cross target {args.target}')
        tcmd = [zig, 'build', 'test']
        if args.float_as_double:
            tcmd.append('-Dfloat_as_double=true')
        if not args.debug:
            tcmd.append('-Drelease')
        print(f'Running pbrt-zig unit tests (fp64={args.float_as_double}, debug={args.debug})...')
        run_cmd(tcmd, cwd=ROOT)

    print(f'DONE: {args.target} ({len(APP_NAMES)} binaries -> {out_dir})')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
