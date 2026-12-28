// Convert integer sample arrays and exact bit patterns into little-endian
// bytes. The compiler embeds the result, so no files are read during rendering.
use std.env
use std.fs
use std.str

fn digit(b: u8) -> u64 {
    if b >= 48 && b <= 57 {
        return (b - 48) as u64
    }
    if b >= 65 && b <= 70 {
        return (b - 55) as u64
    }
    if b >= 97 && b <= 102 {
        return (b - 87) as u64
    }
    return 16
}

fn unpack(text: str, name: str) -> Result<[u8], str> {
    // VdC rows have implicit trailing zeroes up to SobolMatrixSize.
    let rows = name == "VdCSobolMatrices" || name == "VdCSobolMatricesInv"
    let bits = name == "PackedBits"
    let width: usize = if rows { 8 } else { if name == "BlueNoiseTextures" { 2 } else { 4 } }
    let end = len(text)
    var i = str.index_of(text, name) ?? end
    while i < end && (str.byte_at(text, i) ?? 0) != 123 {
        i = i + 1
    }
    if i == end {
        return err("missing array")
    }
    i = i + 1
    var out: [u8] = []
    var depth: usize = 1
    var row_start: usize = 0
    while i < end {
        let c = str.byte_at(text, i) ?? 0
        i = i + 1
        if c == 47 && (str.byte_at(text, i) ?? 0) == 47 {
            while i < end && (str.byte_at(text, i) ?? 0) != 10 {
                i = i + 1
            }
            continue
        }
        if c == 123 {
            depth = depth + 1
            row_start = len(out)
            continue
        }
        if c == 125 {
            depth = depth - 1
            if depth == 0 {
                return ok(out)
            }
            if rows {
                let limit = row_start + 52 * width
                if len(out) > limit {
                    return err("too many entries in Sobol row")
                }
                while len(out) < limit {
                    out.push(0)
                }
            }
            continue
        }
        if c == 44 || c == 32 || c == 9 || c == 13 || c == 10 {
            continue
        }
        let hex = c == 48 && (str.byte_at(text, i) ?? 0) == 120
        let base: u64 = if hex { 16 } else { 10 }
        if hex {
            i = i + 1
        } else {
            i = i - 1
        }
        let start = i
        var value: u64 = 0
        while i < end {
            let d = digit(str.byte_at(text, i) ?? 0)
            if d >= base {
                break
            }
            if value > (18446744073709551615 - d) / base {
                return err("integer overflow")
            }
            value = value * base + d
            i = i + 1
        }
        if i == start {
            return err("expected an unsigned integer")
        }
        let digits = i - start
        if bits && (!hex || digits % 2 != 0 || digits > 16) {
            return err("expected an even number of hex digits")
        }
        let bytes = if bits { digits / 2 } else { width }
        // Sobol's u64 values have an explicit ULL suffix.
        while i < end {
            let suffix = str.byte_at(text, i) ?? 0
            if suffix != 85 && suffix != 76 {
                break
            }
            i = i + 1
        }
        for j in 0..bytes {
            out.push(value as u8)
            value = value >> 8
        }
        if value != 0 {
            return err("integer does not fit the table element")
        }
    }
    return err("unterminated array")
}

fn convert(source: str, name: str, output: str) -> Result<(), str> {
    let text = fs.read_text(source)?
    let bytes = unpack(text, name)?
    return fs.write_bytes(output, bytes)
}

fn main() {
    let args = env.args()
    if len(args) != 4 {
        eprint("usage: tables INPUT ARRAY OUTPUT")
        env.exit(2)
        return
    }
    match convert(args[1], args[2], args[3]) {
        ok(_) => {}
        err(message) => {
            eprint("{args[1]} ({args[2]}): {message}")
            env.exit(1)
        }
    }
}

test "sampling words preserve width and little-endian order" -> Result<(), str> {
    let noise = unpack("BlueNoiseTextures = \{ 65535, 1, 0 \}", "BlueNoiseTextures")?
    assert len(noise) == 6
    assert noise[0] == 255 && noise[1] == 255
    assert noise[2] == 1 && noise[3] == 0
    let bits = unpack("PackedBits \{0x00, 0x0001, 0x7f800000, 0x8000000000000000\}", "PackedBits")?
    assert len(bits) == 15
    assert bits[0] == 0 && bits[1] == 1 && bits[2] == 0
    assert bits[5] == 128 && bits[6] == 127 && bits[14] == 128
    return ok(())
}

test "Sobol matrices zero-pad every row" -> Result<(), str> {
    let rows = unpack("VdCSobolMatrices = \{\{0x2ULL\}, // row 1\n \{0x102ULL\}\}", "VdCSobolMatrices")?
    assert len(rows) == 2 * 52 * 8
    assert rows[0] == 2 && rows[415] == 0
    assert rows[416] == 2 && rows[417] == 1 && rows[831] == 0
    return ok(())
}

test "malformed words cannot silently truncate" {
    for text in ["missing", "PackedBits \{0xff", "PackedBits \{0xf\}", "PackedBits \{0x10000000000000000\}"] {
        match unpack(text, "PackedBits") {
            ok(_) => assert false
            err(_) => {}
        }
    }
    match unpack("BlueNoiseTextures = \{65536\}", "BlueNoiseTextures") {
        ok(_) => assert false
        err(_) => {}
    }
}
