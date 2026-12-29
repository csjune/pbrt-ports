#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Regenerate LibmTests.cs expected digests using gmpy2 (MPFR).

Only the tests' expected constants depend on this tool. The C# build and
test run require neither Python nor a native math library.
"""

import hashlib
import struct

import gmpy2


def uniforms():
    """Match RNG(1234).Uniform<double>() in Util/Rng.cs."""
    mask = (1 << 64) - 1
    seed = 1234
    seed = ((seed ^ (seed >> 31)) * 0x7FB5D329728EA185) & mask
    seed = ((seed ^ (seed >> 27)) * 0x81DADEF4BC2DD44D) & mask
    seed ^= seed >> 33
    increment = 2 * 1234 + 1
    state = 0

    def draw():
        nonlocal state
        old = state
        state = (old * 0x5851F42D4C957F2D + increment) & mask
        x = (((old >> 18) ^ old) >> 27) & 0xFFFFFFFF
        rot = old >> 59
        return ((x >> rot) | (x << (32 - rot))) & 0xFFFFFFFF

    draw()
    state = (state + seed) & mask
    draw()
    for _ in range(200_000):
        yield min(1 - 2.0**-53, ((draw() << 32) | draw()) * 2.0**-64)


def main():
    # Round each result directly in its target format. In particular the
    # binary32 paths narrow the argument *before* calling erf or log1p.
    digests = {key: hashlib.sha256() for key in ("ErfDouble", "Log1pDouble", "ErfFloat", "Log1pFloat")}
    with gmpy2.ieee(64):
        single = gmpy2.ieee(32)
        for i, u in enumerate(uniforms()):
            x = gmpy2.mpfr(10) ** (-12 + 14 * u)
            if i % 2:
                x = -x
            y = -1 + 1 / -x if x < -1 else x
            digests["ErfDouble"].update(struct.pack("<d", gmpy2.erf(x)))
            digests["Log1pDouble"].update(struct.pack("<d", gmpy2.log1p(y)))
            with single:
                digests["ErfFloat"].update(struct.pack("<f", gmpy2.erf(gmpy2.mpfr(x))))
                digests["Log1pFloat"].update(struct.pack("<f", gmpy2.log1p(gmpy2.mpfr(y))))
    for name, digest in digests.items():
        print(name, digest.hexdigest().upper())


if __name__ == "__main__":
    main()
