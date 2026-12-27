#!/usr/bin/env python3
"""LLVM 23 ELF/COFF smoke tests for the two freestanding C memory runtimes."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SYMBOLS = ('memcpy', 'memmove', 'memset', 'memcmp', 'bcmp')
ALLOWED = {('memmove', 'memcpy'), ('bcmp', 'memcmp')}
# No references to the library symbols: only the backend needs them. This is
# a link probe, not an executable with an OS startup ABI.
PROBE = '''
void probe(void *dst, void *src, __SIZE_TYPE__ n) {
    __builtin_memcpy(dst, src, n);
    __builtin_memmove((char *)dst + 1, dst, n);
    __builtin_memset(src, 42, n);
}
'''


def check_edges(code):
    """Inspect direct calls, relocations and tail calls. Ignore intra-function loops."""
    seen = set()
    caller = None
    for line in code.splitlines():
        label = re.match(r'^[0-9a-f]+ <(\w+)>:', line)
        if label:
            caller = label[1]
            seen.add(caller)
        if caller not in SYMBOLS:
            continue
        target = re.search(r'\b(?:R_|IMAGE_REL_)\w+\s+(\w+)', line)
        if not target:
            target = re.search(r':\s+(?:addr32\s+)?(?:callq?|jmpq?|bl|b)\s+.*<(\w+)>$', line)
        if target and target[1] in SYMBOLS and (caller, target[1]) not in ALLOWED:
            raise ValueError(f'Unexpected memory edge {caller} -> {target[1]}: {line}')
    if set(SYMBOLS) - seen:
        raise ValueError(f'Missing primitives: {set(SYMBOLS) - seen}')


def check_detector():
    labels = ''.join(f'0 <{name}>:\n' for name in SYMBOLS)
    check_edges(labels + '0 <memmove>:\n 0: b 0x0 <memcpy>\n0 <bcmp>:\n 0: jmp 0x0 <memcmp>')
    for edge in ('0 <memcpy>:\n 1: addr32 callq 0x0 <memcpy>',
                 '0 <memset>:\n 4: R_AARCH64_JUMP26 memset',
                 '0 <memmove>:\n 0: IMAGE_REL_AMD64_REL32 memmove',
                 '0 <memmove>:\n 1: b 0x0 <memcpy>\n0 <memcpy>:\n 2: bl 0x0 <memmove>'):
        try:
            check_edges(labels + edge)
        except ValueError:
            continue
        raise RuntimeError(f'Missed invalid edge: {edge}')


def check(port, target, work):
    def run(*args):
        return subprocess.check_output(args, cwd=work, text=True, timeout=90)

    flags = ['clang', '-target', target, '-ffreestanding', '-fno-builtin', '-std=c23']
    if target.startswith('x86_64'):
        flags.append('-march=x86-64-v3')
    src = ROOT / port / 'src/sys/mem.c'
    for level in ('-O2', '-O3'):
        run(*flags, level, '-c', src, '-o', 'mem.o')
        check_edges(run('llvm-objdump', '-dr', '--no-show-raw-insn', 'mem.o'))
    # Exclude unrelated mmap/OS services. Preserve the optimized function bodies
    # and attach fresh LTO summaries for each mode after extraction.
    run(*flags, '-O3', '-emit-llvm', '-c', src, '-o', 'mem.bc')
    run('llvm-extract', *(f'--func={s}' for s in SYMBOLS), 'mem.bc', '-o', 'leaves.bc')
    windows = 'windows' in target
    if windows:
        link = ['lld', '-flavor', 'link', '/nodefaultlib', '/entry:probe', '/subsystem:console',
                '/out:probe.exe', '/map:probe.map', 'probe.o']
    else:
        link = ['ld.lld', '-static', '-e', 'probe', '--gc-sections', '-Map=probe.map',
                '-o', 'probe.exe', 'probe.o']
    for mode in ('full', 'thin'):
        for source, obj in [('probe.c', 'probe.o'), ('leaves.bc', 'runtime.o')]:
            run('clang', '-target', target, '-ffreestanding', '-O3', f'-flto={mode}',
                '-c', source, '-o', obj)
        if re.search(r'\bmem(?:cpy|move|set)\b', run('llvm-nm', '-u', 'probe.o')):
            raise RuntimeError('Probe already references memory functions before lowering')
        missing = subprocess.run(link, cwd=work, capture_output=True, text=True, timeout=90)
        if not missing.returncode or not all(re.search(rf'\b{name}\b', missing.stderr)
                                             for name in SYMBOLS[:3]):
            raise RuntimeError('Expected all three missing symbols: ' + missing.stderr)
        run('llvm-ar', 'rcs', 'runtime.a', 'runtime.o')
        for runtime in ('runtime.o', 'runtime.a'):
            run(*link, runtime)
            table = (work / 'probe.map').read_text()
            if not all(re.search(rf'\s{name}\s', table) for name in SYMBOLS[:3]):
                raise RuntimeError(f'Missing runtime definitions in {runtime} link')
            if windows:
                if 'Import {' in run('llvm-readobj', '--coff-imports', 'probe.exe'):
                    raise RuntimeError('Unexpected PE import')
            elif not re.search(r'NeededLibraries \[\s*\]',
                               run('llvm-readobj', '--needed-libs', 'probe.exe')):
                raise RuntimeError('Unexpected ELF dependency')
        print(f'PASS {port} {target} {mode}: implicit calls, direct and archive links')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('port', choices=('c', 'cpp'))
    args = parser.parse_args()
    check_detector()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / 'probe.c').write_text(PROBE)
        for arch in ('x86_64', 'aarch64'):
            for abi in ('unknown-linux-gnu', 'pc-windows-msvc'):
                check(args.port, f'{arch}-{abi}', work)


if __name__ == '__main__':
    main()
