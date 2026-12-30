// SPDX-License-Identifier: Apache-2.0
// exp, exp2 and expm1. A 128-way reduction leaves a remainder below ln(2)/256.
use common.arithmetic as dd
use common.tables as t
use std.native as mem

// Round once at the subnormal spacing. The residual chooses the side
// when the high component represents exactly half an integer.
pub fn scale(input: dd.DD, exponent: i32) -> dd.DD {
    var a = input
    var e = exponent
    if e <= -1022 || e >= 1024 {
        let n = (mem.f64_bits(a.hi) >> 52) as i32 - 1023
        let factor = dd.power_of_two(-n)
        a = dd.pair(a.hi * factor, a.lo * factor)
        e = e + n
        if e > 1023 {
            return dd.of(dd.inf())
        }
        if e < -1075 {
            return dd.of(0.0)
        }
        if e < -1022 {
            let v = a.hi * dd.power_of_two(1074 + e)
            var q = dd.nearest(v)
            if v - q == 0.5 && a.lo > 0.0 {
                q = q + 1.0
            }
            if v - q == -0.5 && a.lo < 0.0 {
                q = q - 1.0
            }
            return dd.of(mem.f64_from_bits(q as u64))
        }
    }
    let f = dd.power_of_two(e)
    return dd.pair(a.hi * f, a.lo * f)
}

// Rounding the small addend to odd preserves the effect of its low term
// even when adding it to x produces a binary64 midpoint.
pub fn add_small(x: f64, delta: dd.DD) -> dd.DD {
    let h = x + dd.odd(delta)
    return dd.pair(h, (x - h + delta.hi) + delta.lo)
}

fn small(r: dd.DD) -> dd.DD {
    let x = r.hi
    var p = dd.fma(x, 1.0 / 3628800.0, 1.0 / 362880.0)
    p = dd.fma(x, p, 1.0 / 40320.0)
    p = dd.fma(x, p, 1.0 / 5040.0)
    var a = dd.of(p)
    var i: i32 = 3
    while i >= 0 {
        a = dd.add(t.exp_series(i), dd.scale(a, x))
        i = i - 1
    }
    a = dd.add(dd.of(0.5), dd.scale(a, x))
    let v = dd.mul(dd.prod(x, x), a)
    let lo = dd.fma(1.0 + (x + v.hi), r.lo, v.lo)
    return add_small(x, dd.sum(v.hi, lo))
}

pub type Reduction {
    pub r: dd.DD
    pub i: i32
    pub e: i32
}

pub fn reduce(x: dd.DD, base2: bool) -> Reduction {
    let k = dd.nearest(x.hi * (if base2 { 128.0 } else { t.log_inv_ln2().hi * 128.0 }))
    let ln2 = t.log_ln2()
    let i = k as i32 & 127
    let e = (k as i32 - i) / 128
    if base2 {
        return Reduction { r: dd.mul(dd.pair(x.hi - k / 128.0, x.lo), ln2), i, e }
    }
    let h = dd.fma(-k, ln2.hi / 128.0, x.hi)
    let l = dd.fma(-k, ln2.lo / 128.0, x.lo)
    return Reduction { r: dd.sum(h, l), i, e }
}

// Apply the optional scale before rounding, so sinh and cosh can
// evaluate exp(abs(x))/2 up to their actual overflow threshold.
pub fn precise(x: dd.DD, exponent: i32, base2: bool, minus_one: bool) -> dd.DD {
    if x.hi != x.hi {
        return dd.of(x.hi)
    }
    if x.hi > (if base2 { 1028.0 } else { 714.0 }) {
        return dd.of(dd.inf())
    }
    if x.hi < (if base2 { -1080.0 } else { -750.0 }) {
        return dd.of(if minus_one { -1.0 } else { 0.0 })
    }
    let z = reduce(x, base2)
    let tail = small(z.r)
    if minus_one && z.i == 0 && z.e == 0 {
        return tail
    }
    let a = t.exp_anchor(z.i)
    let v = if z.i == 0 { add_small(1.0, tail) } else { dd.add(a, dd.mul(a, tail)) }
    let y = scale(v, exponent + z.e)
    if minus_one && y.hi < dd.inf() {
        return dd.add(y, dd.of(-1.0))
    }
    return y
}

pub fn compensated(z: Reduction, minus_one: bool) -> dd.DD {
    let r = z.r.hi
    var p = dd.fma(r, 1.0 / 5040.0, 1.0 / 720.0)
    p = dd.fma(r, p, 1.0 / 120.0)
    p = dd.fma(r, p, 1.0 / 24.0)
    p = dd.fma(r, p, 1.0 / 6.0)
    p = dd.fma(r, p, 0.5)
    let w0 = r * r * p
    let w = dd.fma(1.0 + (r + w0), z.r.lo, w0)
    if minus_one && z.i == 0 && z.e == 0 {
        return dd.fast_sum(r, w)
    }
    let a = t.exp_anchor(z.i)
    let b = dd.prod(a.hi, r)
    let c = dd.fast_sum(a.hi, b.hi)
    let l = dd.fma(a.lo, r, (a.lo + b.lo) + c.lo)
    let u = dd.fast_sum(c.hi, dd.fma(a.hi, w, l))
    let factor = dd.power_of_two(z.e)
    if minus_one {
        let v = dd.sum(u.hi * factor, -1.0)
        return dd.fast_sum(v.hi, v.lo + u.lo * factor)
    }
    return dd.pair(u.hi * factor, u.lo * factor)
}

pub fn binary64(x: f64, base2: bool, minus_one: bool) -> f64 {
    if dd.abs(x) < dd.power_of_two(-54) {
        return if minus_one { x } else { 1.0 }
    }
    if minus_one && x < -38.0 {
        return -1.0
    }
    if dd.abs(x) <= (if base2 { 1024.0 } else { 710.0 }) {
        let z = reduce(dd.of(x), base2)
        if z.e > -1022 && z.e < 1024 {
            let v = compensated(z, minus_one)
            let guard = if minus_one && dd.abs(x) < 0.25 { 0.03125 } else { 0.0009765625 }
            if !dd.near_midpoint(v, guard) {
                return v.hi
            }
        }
    }
    return precise(dd.of(x), 0, base2, minus_one).hi
}

// Translate subnormals to the first normal binade before testing their
// binary32 rounding boundary. Both have spacing 2^-149.
pub fn near_midpoint32(v: f64) -> bool {
    let a = dd.abs(v)
    let normal = dd.power_of_two(-126)
    return dd.near_float_midpoint(if a < normal { a + normal } else { a }, 16384)
}

pub fn short(x: f64, base2: bool, minus_one: bool) -> f64 {
    if x > 160.0 {
        return dd.inf()
    }
    if x < -160.0 {
        return if minus_one { -1.0 } else { 0.0 }
    }
    let k = dd.nearest(x * (if base2 { 128.0 } else { t.log_inv_ln2().hi * 128.0 }))
    let ln2 = t.log_ln2()
    let r = if base2 { (x - k / 128.0) * ln2.hi } else { dd.fma(-k, ln2.hi / 128.0, x) - k * (ln2.lo / 128.0) }
    var p = dd.fma(r, 1.0 / 120.0, 1.0 / 24.0)
    p = dd.fma(r, p, 1.0 / 6.0)
    p = dd.fma(r, p, 0.5)
    let tail = dd.fma(r * r, p, r)
    let i = k as i32 & 127
    let e = (k as i32 - i) / 128
    let a = dd.power_of_two(e) * t.exp_anchor(i).hi
    return dd.fma(a, tail, if minus_one { a - 1.0 } else { a })
}

pub fn binary32(x: f32, base2: bool, minus_one: bool) -> f32 {
    if x != x {
        return x
    }
    if dd.abs(x as f64) < dd.power_of_two(-25) {
        return if minus_one { x } else { 1.0 as f32 }
    }
    let y = short(x as f64, base2, minus_one)
    if near_midpoint32(y) {
        return dd.narrow(precise(dd.of(x as f64), 0, base2, minus_one))
    }
    return y as f32
}
