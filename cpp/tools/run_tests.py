#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Run cpp tests and replay each deferred death check in a fresh process."""

from pathlib import Path
import re
import subprocess
import sys


def run(exe, args):
    exe = exe.resolve(strict=True)
    suite = subprocess.run([exe, *args], cwd=exe.parent, stdout=subprocess.PIPE)
    checks = []
    for line in suite.stdout.splitlines(keepends=True):
        if line.startswith(b'[ DEFERRED ] '):
            row = line.removeprefix(b'[ DEFERRED ] ').rstrip(b'\r\n')
            checks.append(row.split(b'\t', 2))
        else:
            sys.stdout.buffer.write(line)
    if suite.returncode:
        return suite.returncode

    # The four StringPrintf checks are excluded by PBRT_IS_WINDOWS.
    if not args and len(checks) < (3 if sys.platform == 'win32' else 7):
        raise SystemExit('Missing expected death checks in pbrt_test')
    for name, index, pattern in checks:
        case = name + b' #' + index
        child = subprocess.run(
            [exe, '--nthreads', '1', '--test-filter', name.decode(),
             '--gtest_cpp_death_case=' + index.decode()],
            cwd=exe.parent, capture_output=True, timeout=30)
        _, reached, diagnostic = child.stderr.partition(b'[ DEATH ] ' + case + b'\n')
        # Zero-CRT abort() exits with 134 on all supported platforms.
        if child.returncode != 134 or not reached or not re.search(pattern, diagnostic):
            sys.stderr.buffer.write(child.stderr)
            raise SystemExit(f'{case.decode()} expected abort with {pattern!r}, '
                             f'got status {child.returncode}')
    if checks:
        print(f'PASS {len(checks)} death checks')
    return 0


if __name__ == '__main__':
    raise SystemExit(run(Path(sys.argv[1]), sys.argv[2:]))
