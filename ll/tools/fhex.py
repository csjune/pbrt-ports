#!/usr/bin/env python3
"""Print LLVM IR exact hex literals for float (f32) and double (f64) constants."""
import math
import struct
import sys


def f32_hex(x: float) -> str:
    return 'f0x' + struct.pack('>f', x).hex().upper()


def f64_hex(x: float) -> str:
    return 'f0x' + struct.pack('>d', x).hex().upper()


def widen_f32(bits: int) -> str:
    """Encode a binary32 bit pattern as binary64 without quieting signaling NaNs."""
    if bits & 0x7F800000 == 0x7F800000:
        sign = (bits >> 31) << 63
        payload = (bits & 0x7FFFFF) << 29
        return f'f0x{sign | 0x7FF0000000000000 | payload:016X}'
    value, = struct.unpack('>f', bits.to_bytes(4, 'big'))
    return f64_hex(value)


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "f64"
    for arg in sys.argv[2:]:
        val = eval(arg, {"__builtins__": {}}, vars(math))
        out = f32_hex(val) if mode == "f32" else f64_hex(val)
        print(f"{arg} -> {out}")
