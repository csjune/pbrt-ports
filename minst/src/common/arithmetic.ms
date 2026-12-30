// SPDX-License-Identifier: Apache-2.0
// The CPU kernels retain a second binary64 component when the shorter
// approximation may straddle a rounding boundary. Only explicit FMA fuses.
use std.native as mem

pub extern fn fma(x: f64, y: f64, z: f64) -> f64 = "llvm.fma.f64"

pub extern fn abs(x: f64) -> f64 = "llvm.fabs.f64"

pub extern fn sqrt(x: f64) -> f64 = "llvm.sqrt.f64"

pub extern fn copy_sign(x: f64, sign: f64) -> f64 = "llvm.copysign.f64"

pub fn inf() -> f64 {
    return mem.f64_from_bits(0x7ff0000000000000)
}

pub fn nan() -> f64 {
    return mem.f64_from_bits(0x7ff8000000000000)
}

pub fn power_of_two(e: i32) -> f64 {
    return mem.f64_from_bits((e + 1023) as u64 << 52)
}

pub fn nearest(x: f64) -> f64 {
    let bias = copy_sign(4503599627370496.0, x)
    return (x + bias) - bias
}

pub fn ldexp(input: f64, exponent: i32) -> f64 {
    var x = input
    var e = exponent
    if e > 1023 {
        x = x * power_of_two(1023)
        e = e - 1023
        if e > 1023 {
            x = x * power_of_two(1023)
            e = e - 1023
            if e > 1023 {
                e = 1023
            }
        }
    }
    if e < -1022 {
        // Keep the intermediate normal until the final rounding.
        x = x * power_of_two(-969)
        e = e + 969
        if e < -1022 {
            x = x * power_of_two(-969)
            e = e + 969
            if e < -1022 {
                e = -1022
            }
        }
    }
    return x * power_of_two(e)
}

pub type DD {
    pub hi: f64
    pub lo: f64
}

pub fn pair(hi: f64, lo: f64) -> DD {
    return DD { hi, lo }
}

pub fn of(x: f64) -> DD {
    return pair(x, 0.0)
}

pub fn neg(a: DD) -> DD {
    return pair(-a.hi, -a.lo)
}

// Error-free sum. fast_sum requires abs(a) >= abs(b).
pub fn sum(a: f64, b: f64) -> DD {
    let s = a + b
    let v = s - a
    return pair(s, (a - (s - v)) + (b - v))
}

pub fn fast_sum(a: f64, b: f64) -> DD {
    let s = a + b
    return pair(s, b - (s - a))
}

pub fn prod(a: f64, b: f64) -> DD {
    let p = a * b
    return pair(p, fma(a, b, -p))
}

pub fn add(a: DD, b: DD) -> DD {
    let h = sum(a.hi, b.hi)
    let l = sum(a.lo, b.lo)
    let t = fast_sum(h.hi, h.lo + l.hi)
    return fast_sum(t.hi, t.lo + l.lo)
}

pub fn mul(a: DD, b: DD) -> DD {
    let p = prod(a.hi, b.hi)
    return fast_sum(p.hi, p.lo + (a.hi * b.lo + a.lo * b.hi))
}

pub fn scale(a: DD, b: f64) -> DD {
    let p = prod(a.hi, b)
    return fast_sum(p.hi, fma(a.lo, b, p.lo))
}

pub fn div(a: DD, b: DD) -> DD {
    let q = a.hi / b.hi
    let r = fma(-q, b.hi, a.hi) + fma(-q, b.lo, a.lo)
    return fast_sum(q, r / b.hi)
}

pub fn near_midpoint(v: DD, guard: f64) -> bool {
    // At a power of two, the spacings on each side need not agree.
    let a = abs(v.hi)
    let u = mem.f64_bits(a)
    let gap = if (v.lo > 0.0) == (v.hi > 0.0) { mem.f64_from_bits(u + 1) - a } else { a - mem.f64_from_bits(u - 1) }
    return abs(v.lo) >= (0.5 - guard) * gap
}

pub fn near_float_midpoint(x: f64, margin: u64) -> bool {
    let low = mem.f64_bits(x) & 0x1fffffff
    return low >= 0x10000000 - margin && low <= 0x10000000 + margin
}

pub fn odd(a: DD) -> f64 {
    var bits = mem.f64_bits(a.hi)
    if a.lo != 0.0 && (bits & 1) == 0 {
        bits = if (a.hi > 0.0) == (a.lo > 0.0) { bits + 1 } else { bits - 1 }
    }
    return mem.f64_from_bits(bits)
}

pub fn narrow(a: DD) -> f32 {
    // Preserve the side of an exact binary32 midpoint before casting.
    if a.hi == 0.0 || !(abs(a.hi) < inf()) {
        return a.hi as f32
    }
    return odd(a) as f32
}

// Normalized positive mantissa in [1,2), with unbiased exponent.
pub type Parts {
    pub m: f64
    pub e: i32
}

pub fn parts(x: f64) -> Parts {
    var u = mem.f64_bits(x)
    var e = (u >> 52) as i32 - 1023
    if e == -1023 {
        u = mem.f64_bits(x * power_of_two(54))
        e = (u >> 52) as i32 - 1077
    }
    let m = mem.f64_from_bits((u & 0xfffffffffffff) | 0x3ff0000000000000)
    return Parts { m, e }
}

// Binary long division avoids overflow of x/y even for widely spaced values.
pub fn fmod(x: f64, y: f64) -> f64 {
    if !(abs(x) < inf()) || y != y || y == 0.0 {
        return nan()
    }
    if abs(x) < abs(y) {
        return x
    }
    let a = parts(abs(x))
    let b = parts(abs(y))
    var r = a.m
    var e = a.e
    while e > b.e {
        if r >= b.m {
            r = r - b.m
        }
        if r == 0.0 {
            break
        }
        r = r + r
        e = e - 1
    }
    return copy_sign(ldexp(if r >= b.m { r - b.m } else { r }, b.e), x)
}
