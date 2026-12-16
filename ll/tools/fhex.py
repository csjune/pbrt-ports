#!/usr/bin/env python3
"""Print LLVM IR exact hex literals for float (f32) and double (f64) constants."""
import math
import struct
import sys


def f32_hex(x: float) -> str:
    b = struct.pack(">f", x)
    f = struct.unpack(">f", b)[0]
    d = struct.unpack(">Q", struct.pack(">d", f))[0]
    assert (d & ((1 << 29) - 1)) == 0
    return f"0x{d:016X}"


def f64_hex(x: float) -> str:
    d = struct.unpack(">Q", struct.pack(">d", x))[0]
    return f"0x{d:016X}"


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "f64"
    for arg in sys.argv[2:]:
        val = eval(arg, {"__builtins__": {}}, vars(math))
        out = f32_hex(val) if mode == "f32" else f64_hex(val)
        print(f"{arg} -> {out}")
