// FunctionIntegrator reports nonnegative means and squared errors below 10.
// Generate the shortest decimal in the IEEE rounding interval. Exact integer
// arithmetic keeps the FP64 last digit and the v4 switch to e notation at 1e-7.
use abi.calls as ffi
use std.native as mem

// The denominator is at most 2^1076, including the two margin bits.
// Each value stores a length and up to 36 little-endian base-2^32 limbs.
const WORDS: usize = 148

fn small(number: usize, value: i64) {
    mem.store_u32(number + 4, value as u32)
    mem.store_u32(number + 8, (value >> 32) as u32)
    mem.store_i32(number, if (value >> 32) == 0 { 1 } else { 2 })
}

fn times_ten(number: usize) {
    let n = mem.load_i32(number)
    var carry: i64 = 0
    var i: i32 = 1
    while i <= n {
        let word = number + i as usize * 4
        let product = mem.load_u32(word) as i64 * 10 + carry
        mem.store_u32(word, product as u32)
        carry = product >> 32
        i = i + 1
    }
    if carry != 0 {
        mem.store_u32(number + i as usize * 4, carry as u32)
        mem.store_i32(number, i)
    }
}

fn compare(a: usize, b: usize) -> i32 {
    var i = mem.load_i32(a)
    let n = mem.load_i32(b)
    if i != n {
        return i - n
    }
    while i > 0 {
        let x = mem.load_u32(a + i as usize * 4)
        let y = mem.load_u32(b + i as usize * 4)
        if x != y {
            return if x > y { 1 } else { -1 }
        }
        i = i - 1
    }
    return 0
}

// Compute a - b with a >= b. The destination may alias a.
fn subtract(a: usize, b: usize, dest: usize) {
    let n = mem.load_i32(a)
    let m = mem.load_i32(b)
    var size: i32 = 1
    var borrow: i64 = 0
    var i: i32 = 1
    while i <= n {
        let offset: usize = i as usize * 4
        let y: i64 = if i <= m { mem.load_u32(b + offset) as i64 } else { 0 }
        let diff = mem.load_u32(a + offset) as i64 - y - borrow
        let word = diff as u32
        borrow = (diff < 0) as i64
        mem.store_u32(dest + offset, word)
        if word != 0 as u32 {
            size = i
        }
        i = i + 1
    }
    mem.store_i32(dest, size)
}

fn digits(buf: usize, data: usize, count: i32, power: i32) -> bool {
    if power < -6 {
        if ffi.lml_buf_push_u8(buf, mem.load_u8(data)) == 0 {
            return false
        }
        if count > 1 {
            if ffi.lml_buf_push_u8(buf, 46) == 0 || ffi.lml_buf_push_bytes(buf, data + 1, count - 1) == 0 {
                return false
            }
        }
        if ffi.lml_buf_push_u8(buf, 101) == 0 {
            return false
        }
        ffi.lml_fmt_i64(buf, power as i64)
        return true
    }
    if power < 0 {
        if ffi.lml_buf_push_cstr(buf, mem.literal("0.")) == 0 {
            return false
        }
        var pos: i32 = -1
        while pos > power {
            if ffi.lml_buf_push_u8(buf, 48) == 0 {
                return false
            }
            pos = pos - 1
        }
        return ffi.lml_buf_push_bytes(buf, data, count) != 0
    }
    if ffi.lml_buf_push_u8(buf, mem.load_u8(data)) == 0 {
        return false
    }
    if count == 1 {
        return true
    }
    if ffi.lml_buf_push_u8(buf, 46) == 0 {
        return false
    }
    return ffi.lml_buf_push_bytes(buf, data + 1, count - 1) != 0
}

fn shortest(buf: usize, bits: i64, fraction_bits: i64, bias: i32) -> bool {
    let hidden = 1 as i64 << fraction_bits
    let fraction = bits & (hidden - 1)
    let exponent = (bits >> fraction_bits) as i32
    let mantissa = if exponent == 0 { fraction } else { fraction + hidden }
    let e: i32 = if exponent == 0 { 1 } else { exponent }
    let shift: i32 = bias + fraction_bits as i32 + 2 - e
    let even: bool = (mantissa & 1) == 0
    let rem = mem.stack(WORDS, 4)
    let den = mem.stack(WORDS, 4)
    let low = mem.stack(WORDS, 4)
    let high = mem.stack(WORDS, 4)
    let rest = mem.stack(WORDS, 4)
    let text = mem.stack(20, 1)
    small(rem, mantissa * 4)
    small(low, if fraction == 0 && exponent > 1 { 1 } else { 2 })
    small(high, 2)
    mem.fill(den, 0, WORDS)
    let n: i32 = (shift >> 5) + 1
    mem.store_i32(den, n)
    mem.store_u32(den + n as usize * 4, 1 as u32 << (shift & 31) as u32)

    var power: i32 = 0
    var count: i32 = 0
    loop {
        if count != 0 || compare(rem, den) < 0 {
            times_ten(rem)
            times_ten(low)
            times_ten(high)
            if count == 0 {
                power = power - 1
                continue
            }
        }
        var digit: i32 = 0
        while compare(rem, den) >= 0 {
            subtract(rem, den, rem)
            digit = digit + 1
        }
        subtract(den, rem, rest)
        let lower = compare(rem, low)
        let upper = compare(rest, high)
        let down: bool = lower < 0 || (lower == 0 && even)
        let up: bool = upper < 0 || (upper == 0 && even)
        mem.store_u8(text + count as usize, (48 + digit) as u8)
        count = count + 1
        if down || up {
            let side = compare(rem, rest)
            if up && (!down || side > 0 || (side == 0 && (digit & 1) != 0)) {
                while count > 0 {
                    let last = text + (count - 1) as usize
                    let ch = mem.load_u8(last)
                    if ch != 57 {
                        mem.store_u8(last, ch + 1)
                        break
                    }
                    count = count - 1
                }
                if count == 0 {
                    power = power + 1
                    mem.store_u8(text, 49)
                    count = 1
                }
            }
            return digits(buf, text, count, power)
        }
    }
    return false
}

pub fn append(buf: usize, value: f32) -> bool {
    if !(value >= 0.0 as f32 && value < 10.0 as f32) {
        return false
    }
    if value == 0.0 as f32 {
        return ffi.lml_buf_push_u8(buf, 48) != 0
    }
    return shortest(buf, mem.f32_bits(value) as i64, 23, 127)
}

pub fn append_average(buf: usize, value: f64) -> bool {
    if !(value >= 0.0 && value < 10.0) {
        return false
    }
    if value == 0.0 {
        return ffi.lml_buf_push_u8(buf, 48) != 0
    }
    return shortest(buf, mem.f64_bits(value) as i64, 52, 1023)
}
