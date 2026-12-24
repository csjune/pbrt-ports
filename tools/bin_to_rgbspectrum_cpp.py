#!/usr/bin/env python3
"""Convert a little-endian RGB-to-spectrum .bin table into pbrt C++ source."""

import argparse
from array import array
import math
import os
from pathlib import Path
import struct
import sys
import tempfile


GAMUT_PREFIXES = {
    "srgb": "sRGB",
    "dci_p3": "DCI_P3",
    "rec2020": "REC2020",
    "aces2065_1": "ACES2065_1",
}


def load_bin(path: Path):
    with path.open("rb") as stream:
        head = stream.read(4)
        if len(head) != 4:
            raise ValueError(f"{path}: missing resolution header")
        (res,) = struct.unpack("<I", head)
        raw = stream.read()
    expected = res + 9 * res * res * res
    if res < 2 or len(raw) != expected * 4:
        raise ValueError(
            f"{path}: invalid table dimensions (res={res}, bytes={len(raw)}, expected={expected * 4})"
        )
    values = array("f")
    values.frombytes(raw)
    if sys.byteorder != "little":
        values.byteswap()
    if not all(math.isfinite(v) for v in values):
        raise ValueError(f"{path}: contains non-finite value")
    if any(b <= a for a, b in zip(values[:res], values[1:res])):
        raise ValueError(f"{path}: scale array is not strictly increasing")
    return res, values


def fmt_f32(v: float) -> str:
    if v == 0.0:
        return "0"
    target = struct.pack("<f", v)
    s = f"{v:.9g}"
    if struct.pack("<f", float(s)) == target:
        return s
    s_repr = repr(v)
    if struct.pack("<f", float(s_repr)) == target:
        return s_repr
    return v.hex()


def convert(in_path: Path, out_path: Path, gamut: str) -> None:
    prefix = GAMUT_PREFIXES.get(gamut.lower())
    if prefix is None:
        raise ValueError(
            f"unknown gamut {gamut!r}; expected one of: {', '.join(GAMUT_PREFIXES.values())}"
        )
    res, values = load_bin(in_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{out_path.name}.", dir=out_path.parent)
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="ascii", newline="\n") as out:
            out.write("namespace pbrt {\n")
            out.write(f"extern const int {prefix}ToSpectrumTable_Res = {res};\n")
            out.write(f"extern const float {prefix}ToSpectrumTable_Scale[{res}] = {{\n")
            scale_str = ", ".join(fmt_f32(values[i]) for i in range(res))
            out.write(f"{scale_str}, }};\n")
            out.write(
                f"extern const float {prefix}ToSpectrumTable_Data[3][{res}][{res}][{res}][3] = {{\n"
            )
            idx = res
            for _l in range(3):
                out.write("{ ")
                for _k in range(res):
                    out.write("{ ")
                    for _j in range(res):
                        row = []
                        for _i in range(res):
                            c0 = fmt_f32(values[idx])
                            c1 = fmt_f32(values[idx + 1])
                            c2 = fmt_f32(values[idx + 2])
                            idx += 3
                            row.append(f"{{ {c0}, {c1}, {c2}, }}")
                        out.write("{ " + ", ".join(row) + ", },\n")
                    out.write("},\n")
                out.write("},\n")
            out.write("};\n")
            out.write("} // namespace pbrt\n")
        os.replace(tmp_path, out_path)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="Input little-endian .bin table")
    parser.add_argument("output", type=Path, help="Output C++ source file")
    parser.add_argument("gamut", help="Gamut name (sRGB, DCI_P3, REC2020, ACES2065_1)")
    args = parser.parse_args()
    convert(args.input, args.output, args.gamut)
    return 0


if __name__ == "__main__":
    sys.exit(main())
