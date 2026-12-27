#!/usr/bin/env python3
"""ASan test for the actual freestanding strlen with no trailing padding."""
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DRIVER = r'''
#include <stdlib.h>
extern size_t port_strlen(const char *);
int main(void) {
    for (size_t offset = 0; offset < 16; ++offset) {
        for (size_t n = 0; n <= 64; ++n) {
            char *s = malloc(offset + n + 1);
            if (!s) return 2;
            for (size_t i = 0; i < n; ++i) s[offset + i] = 'x';
            s[offset + n] = 0;
            if (port_strlen(s + offset) != n) return 1;
            free(s);
        }
    }
}
'''


def check(port):
    with tempfile.TemporaryDirectory() as tmp:
        def run(*args):
            subprocess.run(args, cwd=tmp, check=True, timeout=60)

        # Keep libc and ASan's own interceptors out of the function under test.
        Path(tmp, 'driver.c').write_text(DRIVER)
        run('clang', '-std=c23', '-O1', '-ffreestanding', '-fno-builtin',
            '-Dstrlen=port_strlen', '-fsanitize=address', '-emit-llvm', '-c',
            ROOT / port / 'src/sys/mem.c', '-o', 'mem.bc')
        run('llvm-extract', '--func=port_strlen', 'mem.bc', '-o', 'strlen.bc')
        run('clang', '-c', 'strlen.bc', '-o', 'strlen.o')
        run('clang', '-fsanitize=address', 'driver.c', 'strlen.o', '-o', 'check')
        run('./check')
        print(f'PASS {port}: 1040 exact-length strings')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('port', choices=('c', 'cpp'))
    check(parser.parse_args().port)
