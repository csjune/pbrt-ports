// SPDX-License-Identifier: Apache-2.0
// Exact conversion of decimal scene tokens and decimal/hex CLI slices.
// A NaN bit pattern marks failed conversions, including CLI range errors.
use std.native as mem

pub const INVALID: u64 = 0xffffffffffffffff

extern fn leading_zeros(x: u64, nonzero: bool) -> u64 = "llvm.ctlz.i64"

// Each positive integer has a length followed by little-endian u32 limbs.
// All binary64 boundaries have at most 769 significant decimal digits.
// Keeping 800 digits plus a sticky bit bounds the denominator by 10^1123,
// which fits, even doubled, in 128 limbs.
fn word(a: usize, i: i32) -> usize {
    return a + 4 + i as usize * 4
}

fn mul_add(a: usize, factor: u32, digit: u32) {
    let n = mem.load_i32(a)
    var carry = digit as u64
    var i: i32 = 0
    while i < n {
        let dst = word(a, i)
        let v = mem.load_u32(dst) as u64 * factor as u64 + carry
        mem.store_u32(dst, v as u32)
        carry = v >> 32
        i = i + 1
    }
    if carry != 0 {
        mem.store_u32(word(a, n), carry as u32)
        mem.store_i32(a, n + 1)
    }
}

fn at_least(a: usize, b: usize) -> bool {
    var i = mem.load_i32(a)
    let n = mem.load_i32(b)
    if i != n {
        return i > n
    }
    while i > 0 {
        i = i - 1
        let x = mem.load_u32(word(a, i))
        let y = mem.load_u32(word(b, i))
        if x != y {
            return x > y
        }
    }
    return true
}

fn subtract(a: usize, b: usize) {
    var n = mem.load_i32(a)
    let m = mem.load_i32(b)
    var borrow: u64 = 0
    var i: i32 = 0
    while i < n {
        let dst = word(a, i)
        let sub = if i < m { mem.load_u32(word(b, i)) as u64 } else { 0 }
        let v = mem.load_u32(dst) as u64 - sub - borrow
        mem.store_u32(dst, v as u32)
        borrow = v >> 63
        i = i + 1
    }
    while n > 0 && mem.load_u32(word(a, n - 1)) == 0 {
        n = n - 1
    }
    mem.store_i32(a, n)
}

fn range_limit(overflow: bool, single: bool, cli: bool) -> u64 {
    if cli {
        return INVALID
    }
    if !overflow {
        return 0
    }
    return if single { 0x7f800000 } else { 0x7ff0000000000000 }
}

fn pack(input: u64, exponent: i64, sticky: bool, single: bool, cli: bool) -> u64 {
    let fraction: u64 = if single { 23 } else { 52 }
    let bias: i64 = if single { 127 } else { 1023 }
    let min_bit = 1 - bias - fraction as i64
    let left = leading_zeros(input, true)
    let sig = input << left
    let scale = exponent - left as i64
    let leading = scale + 63
    if leading < min_bit - 1 || leading > bias {
        return range_limit(leading > bias, single, cli)
    }
    var shift = 63 - fraction
    if min_bit - scale > shift as i64 {
        shift = (min_bit - scale) as u64
    }
    let half = (1 as u64) << (shift - 1)
    var kept: u64 = if shift == 64 { 0 } else { sig >> shift }
    let tail = sticky || (sig & (half - 1)) != 0
    if (sig & half) != 0 && (tail || (kept & 1) != 0) {
        kept = kept + 1
    }
    // Full-precision rounding reaches the first normal only within a
    // quarter subnormal step. Reject other inexact tiny values on the CLI.
    if cli && leading < 1 - bias && (tail || (sig & half) != 0) {
        if kept != ((1 as u64) << fraction) || (sig & (half >> 1)) == 0 {
            return INVALID
        }
    }
    let field: u64 = if leading < 1 - bias { 0 } else { (leading + bias - 1) as u64 }
    let bits = (field << fraction) + kept
    if cli && bits >= ((2 * bias + 1) as u64 << fraction) {
        return INVALID
    }
    return bits
}

// Long division supplies one significand plus the direction of any
// remaining tail. This path needs no input-sized allocation.
fn decimal(first: usize, digits: i32, e: i64, sticky: bool, single: bool, cli: bool) -> u64 {
    let order = e + digits as i64
    if order < -323 || order > 309 {
        return range_limit(order > 309, single, cli)
    }
    let a = mem.stack(516, 4)
    let b = mem.stack(516, 4)
    mem.store_i32(a, 0)
    mem.store_i32(b, 1)
    mem.store_u32(word(b, 0), 1)
    var remaining = digits
    var p = first
    while remaining > 0 {
        let c = mem.load_u8(p)
        p = p + 1
        if c != 46 {
            mul_add(a, 10, c as u32 - 48)
            remaining = remaining - 1
        }
    }
    let scaled = if e < 0 { b } else { a }
    var k = if e < 0 { -e } else { e }
    while k >= 9 {
        mul_add(scaled, 1000000000, 0)
        k = k - 9
    }
    while k > 0 {
        mul_add(scaled, 10, 0)
        k = k - 1
    }
    var scale: i64 = 0
    while at_least(a, b) {
        let step: u32 = if mem.load_i32(b) + 1 < mem.load_i32(a) { 31 } else { 1 }
        mul_add(b, (1 as u32) << step, 0)
        scale = scale + step as i64
    }
    while mem.load_i32(a) + 1 < mem.load_i32(b) {
        mul_add(a, 0x80000000, 0)
        scale = scale - 31
    }
    var sig: u64 = 0
    while sig < 0x8000000000000000 && mem.load_i32(a) != 0 {
        mul_add(a, 2, 0)
        scale = scale - 1
        sig = sig << 1
        if at_least(a, b) {
            subtract(a, b)
            sig = sig | 1
        }
    }
    return pack(sig, scale, sticky || mem.load_i32(a) != 0, single, cli)
}

fn digit(c: u8) -> bool {
    return c >= 48 && c <= 57
}

pub fn number_bits(s: usize, len: usize, single: bool, cli: bool) -> u64 {
    if s == 0 || len == 0 {
        return INVALID
    }
    var p = s
    let end = s + len
    if cli {
        while p < end {
            let c = mem.load_u8(p)
            if c != 32 && (c < 9 || c > 13) {
                break
            }
            p = p + 1
        }
    }
    if p == end {
        return INVALID
    }
    let sign = mem.load_u8(p)
    if sign == 45 || sign == 43 {
        p = p + 1
    }
    let hex = cli && end - p >= 2 && mem.load_u8(p) == 48 && (mem.load_u8(p + 1) | 32) == 120
    if hex {
        p = p + 2
    }
    let step: i64 = if hex { 4 } else { 1 }
    var first: usize = 0
    var any = false
    var point = false
    var sticky = false
    var digits: i32 = 0
    var e: i64 = 0
    var sig: u64 = 0
    while p < end {
        let c = mem.load_u8(p)
        if c == 46 && !point {
            point = true
            p = p + 1
            continue
        }
        var d: u64 = 0
        if digit(c) {
            d = c as u64 - 48
        } else {
            let lower = c | 32
            if !hex || lower < 97 || lower > 102 {
                break
            }
            d = lower as u64 - 87
        }
        any = true
        if point {
            e = e - step
        }
        if first == 0 && d != 0 {
            first = p
        }
        p = p + 1
        if first == 0 {
            continue
        }
        if hex && sig < 0x1000000000000000 {
            sig = (sig << 4) | d
        } else if !hex && digits < 800 {
            digits = digits + 1
        } else {
            e = e + step
            sticky = sticky || d != 0
        }
    }
    if !any {
        return INVALID
    }
    let marker: u8 = if hex { 112 } else { 101 }
    if p < end && (mem.load_u8(p) | 32) == marker {
        p = p + 1
        let negative = p < end && mem.load_u8(p) == 45
        if p < end && (negative || mem.load_u8(p) == 43) {
            p = p + 1
        }
        if p == end || !digit(mem.load_u8(p)) {
            return INVALID
        }
        var exp: i64 = 0
        while p < end && digit(mem.load_u8(p)) {
            if exp < 0x80000000000000 {
                exp = exp * 10 + (mem.load_u8(p) as i64 - 48)
            }
            p = p + 1
        }
        e = e + (if negative { -exp } else { exp })
    }
    if p != end {
        return INVALID
    }
    var bits: u64 = 0
    if first != 0 {
        bits = if hex { pack(sig, e, sticky, single, cli) } else { decimal(first, digits, e, sticky, single, cli) }
    }
    if sign == 45 {
        bits = bits | (if single { 0x80000000 as u64 } else { 0x8000000000000000 as u64 })
    }
    return bits
}

pub fn store(s: usize, len: usize, single: bool, cli: bool, out: usize) -> bool {
    let bits = number_bits(s, len, single, cli)
    if bits == INVALID {
        return false
    }
    if single {
        mem.store_u32(out, bits as u32)
    } else {
        mem.store_u64(out, bits)
    }
    return true
}
