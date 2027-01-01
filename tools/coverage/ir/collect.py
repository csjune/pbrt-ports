#!/usr/bin/env python3
"""Launch the staged Zero-CRT executable with a per-build, shared hit bitmap."""

import fcntl
import os
from pathlib import Path
import sys


def main():
    root = Path(__file__).resolve().parent
    if not os.environ.get('IR_COVERAGE_DIR'):
        raise SystemExit('Set IR_COVERAGE_DIR to the directory for this workload')
    directory = Path(os.environ['IR_COVERAGE_DIR'])
    directory.mkdir(parents=True, exist_ok=True)
    key, size, descriptor = (root / 'profile').read_text().split()
    fd = os.open(directory / (key + '.hits'), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    # Parallel first launches can share a file. Never truncate another worker's
    # hits, and reject an incomplete bitmap instead of silently resizing it.
    fcntl.flock(fd, fcntl.LOCK_EX)
    length = os.fstat(fd).st_size
    if not length:
        os.ftruncate(fd, int(size))
    elif length != int(size):
        raise SystemExit(f'invalid coverage profile size: {length}, expected {size}')
    fcntl.flock(fd, fcntl.LOCK_UN)
    os.dup2(fd, int(descriptor), inheritable=True)
    os.set_inheritable(int(descriptor), True)
    os.execv(root / 'instrumented', sys.argv)


if __name__ == '__main__':
    main()
