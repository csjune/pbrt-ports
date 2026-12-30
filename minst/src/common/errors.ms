// SPDX-License-Identifier: Apache-2.0
// Error functions and inverse hyperbolic tangent use convergent series.
// Their shorter evaluations repeat with two components near a midpoint.
use common.arithmetic as dd
use common.exponential as ex
use common.logarithm as lg
use common.tables as table
use std.native as mem

// Nonnegative indices select individual rows of the scaled erfc series.
const ERF: i32 = -1
const EXP: i32 = -2
const ATANH: i32 = -3

fn coeff(series: i32, i: i32) -> dd.DD {
    if series == ERF {
        return table.erf_coeff(i)
    }
    if series == EXP {
        return table.erf_exp_coeff(i)
    }
    if series == ATANH {
        return table.erf_atanh_coeff(i)
    }
    return table.erf_tail_coeff(series, i)
}

fn plain(x: f64, series: i32, first: i32, last: i32) -> f64 {
    var p = coeff(series, last).hi
    var i = last - 1
    while i >= first {
        p = p * x + coeff(series, i).hi
        i = i - 1
    }
    return p
}

fn polynomial(x: dd.DD, series: i32, degree: i32, cutoff: i32) -> dd.DD {
    var p = dd.of(plain(x.hi, series, cutoff, degree))
    var i = cutoff - 1
    while i >= 0 {
        let c = coeff(series, i)
        let m = dd.prod(x.hi, p.hi)
        let residue = (m.lo + p.lo * x.hi) + (p.hi * x.lo + c.lo)
        let sum = dd.fast_sum(c.hi, m.hi)
        p = dd.pair(sum.hi, sum.lo + residue)
        i = i - 1
    }
    return dd.fast_sum(p.hi, p.lo)
}

// A subnormal must round from both components before the exponent is
// changed. Otherwise a tie in the upper component can round twice.
fn rescale(a: dd.DD, power: i32) -> dd.DD {
    let bits = mem.f64_bits(a.hi)
    let exponent = (bits >> 52) as i32 + power
    let fraction = bits & 0xfffffffffffff
    if exponent > 0 {
        let lo = if exponent >= 870 { dd.ldexp(a.lo, power) } else { 0.0 }
        return dd.pair(mem.f64_from_bits((exponent as u64 << 52) | fraction), lo)
    }
    let shift = 1 - exponent
    if shift > 53 {
        return dd.of(0.0)
    }
    let significand = fraction | 0x10000000000000
    let half = (1 as u64) << (shift - 1) as u64
    let remainder = significand & (2 * half - 1)
    var result = significand >> shift as u64
    if remainder > half || (remainder == half && (a.lo > 0.0 || (a.lo == 0.0 && (result & 1) != 0))) {
        result = result + 1
    }
    return dd.of(mem.f64_from_bits(result))
}

fn tail_center(i: i32) -> f64 {
    return mem.f64_from_bits(((1023 + (i >> 1)) as u64 << 52) | ((1 + 2 * (i & 1)) as u64 << 50))
}

// On [1,28), expand exp(x*x) erfc(x) near the center of half a binade.
// Restore exp(-x*x) using its reduced argument and one final rescaling.
fn tail(x: f64, quick: bool) -> dd.DD {
    let i = (mem.f64_bits(x) >> 51) as i32 - 2046
    let reduced = dd.of(x - tail_center(i))
    let scaled = polynomial(reduced, i, if quick { 31 } else { 48 }, if quick { 9 } else { 25 })
    let square = dd.prod(x, x)
    let k = (square.hi / table.erf_ln2().hi + 0.5) as i32
    let r = dd.add(dd.scale(table.erf_ln2(), k as f64), dd.neg(square))
    let e = polynomial(r, EXP, if quick { 17 } else { 24 }, if quick { 7 } else { 14 })
    return rescale(dd.mul(scaled, e), -k)
}

fn from_tail(x: f64, complement: bool, t: dd.DD) -> dd.DD {
    if complement {
        return if x < 0.0 { dd.add(dd.of(2.0), dd.neg(t)) } else { t }
    }
    let y = dd.add(dd.of(1.0), dd.neg(t))
    return if x < 0.0 { dd.neg(y) } else { y }
}

fn core(x: f64, complement: bool, quick: bool) -> dd.DD {
    let a = dd.abs(x)
    if x != x {
        return dd.of(x + x)
    }
    if a == 0.0 {
        return dd.of(if complement { 1.0 } else { x })
    }
    if a < 1.0 {
        var y = dd.of(0.0)
        if a < dd.power_of_two(-60) {
            y = rescale(dd.scale(table.erf_coeff(0), a * dd.power_of_two(128)), -128)
        } else {
            let degree = if quick { 10 } else { if a <= 0.25 { 15 } else { if a <= 0.5 { 21 } else { 30 } } }
            let cutoff = if quick { 4 } else { if a <= 0.25 { 9 } else { if a <= 0.5 { 12 } else { 18 } } }
            y = dd.scale(polynomial(dd.prod(a, a), ERF, degree, cutoff), a)
        }
        if x < 0.0 {
            y = dd.neg(y)
        }
        return if complement { dd.add(dd.of(1.0), dd.neg(y)) } else { y }
    }
    if a >= 6.0 && (!complement || x < 0.0) {
        return dd.of(if complement { 2.0 } else { dd.copy_sign(1.0, x) })
    }
    if a >= 28.0 {
        return dd.of(0.0)
    }
    return from_tail(x, complement, tail(a, quick && a < 10.0))
}

// Expand erfc in intervals of width 1/16, using compensation only for
// the five lowest terms that affect the rounding of either result.
fn window(x: f64, complement: bool) -> dd.DD {
    let a = dd.abs(x)
    let i = (a * 16.0) as i32
    let d = a - (i as f64 + 0.5) * 0.0625
    let d2 = d * d
    var even = table.erf_high(i - 2, 10)
    var odd = table.erf_high(i - 2, 11)
    var j: i32 = 8
    while j >= 0 {
        even = even * d2 + table.erf_high(i - 2, j)
        odd = odd * d2 + table.erf_high(i - 2, j + 1)
        j = j - 2
    }
    var poly = dd.of(even + d * odd)
    j = 4
    while j >= 0 {
        let t = dd.prod(poly.hi, d)
        let c = table.erf_low(i - 2, j)
        let rem = (poly.lo * d + t.lo) + c.lo
        let sum = dd.sum(c.hi, t.hi)
        poly = dd.pair(sum.hi, sum.lo + rem)
        j = j - 1
    }
    return from_tail(x, complement, dd.fast_sum(poly.hi, poly.lo))
}

fn doubtful(y: dd.DD) -> bool {
    return y.lo != 0.0 && dd.near_midpoint(y, 0.001)
}

fn rounded(x: f64, complement: bool) -> f64 {
    let a = dd.abs(x)
    let y = if a >= 0.125 && a < 3.0 { window(x, complement) } else { core(x, complement, true) }
    return if doubtful(y) { core(x, complement, false).hi } else { y.hi }
}

pub fn erf(x: f64) -> f64 {
    return rounded(x, false)
}

pub fn erfc(x: f64) -> f64 {
    return rounded(x, true)
}

fn single(x: f64, complement: bool) -> f32 {
    let a = dd.abs(x)
    var y = 0.0
    if a < 1.0 {
        y = x * plain(a * a, ERF, 0, 16)
        if complement {
            y = 1.0 - y
        }
    } else if a < 11.0 {
        if a >= 4.0 && (!complement || x < 0.0) {
            return (if complement { 2.0 } else { dd.copy_sign(1.0, x) }) as f32
        }
        let i = (mem.f64_bits(a) >> 51) as i32 - 2046
        let k = (a * a / table.erf_ln2().hi + 0.5) as i32
        let rem = k as f64 * table.erf_ln2().hi - a * a
        let scaled = plain(a - tail_center(i), i, 0, 20)
        let t = scaled * plain(rem, EXP, 0, 12) * dd.power_of_two(-k)
        if complement {
            y = if x < 0.0 { 2.0 - t } else { t }
        } else {
            y = dd.copy_sign(1.0 - t, x)
        }
    } else {
        return dd.narrow(core(x, complement, false))
    }
    let residual = y * dd.power_of_two(-41)
    let lo = (y - residual) as f32
    let hi = (y + residual) as f32
    return if lo == hi { lo } else { dd.narrow(core(x, complement, false)) }
}

pub fn erff(x: f32) -> f32 {
    return if x == 0.0 as f32 { x } else { single(x as f64, false) }
}

pub fn erfcf(x: f32) -> f32 {
    return single(x as f64, true)
}

// Select the integer nearest log2((1+a)/(1-a)) by comparing its
// significand with sqrt(2). This bounds the reduced series argument.
fn log_index(a: f64) -> i32 {
    let ratio = mem.f64_bits((1.0 + a) / (1.0 - a))
    let k = (ratio >> 52) as i32 - 1023
    return k + ((ratio & 0xfffffffffffff) >= 0x6a09e667f3bcd) as i32
}

fn inverse_tanh(x: f64, quick: bool) -> dd.DD {
    let a = dd.abs(x)
    if x != x {
        return dd.of(x + x)
    }
    if a > 1.0 {
        return dd.of(dd.nan())
    }
    if a == 1.0 {
        return dd.of(dd.copy_sign(dd.inf(), x))
    }
    if a < dd.power_of_two(-27) {
        return dd.of(x)
    }
    var s = dd.of(a)
    var k: i32 = 0
    if a > 0.17 {
        k = log_index(a)
        let p = dd.sum(1.0, a)
        let q = dd.scale(dd.sum(1.0, -a), dd.power_of_two(k))
        s = dd.div(dd.add(p, dd.neg(q)), dd.add(p, q))
    }
    let poly = polynomial(dd.mul(s, s), ATANH, if quick { 13 } else { 20 }, if quick { 3 } else { 10 })
    let y = dd.add(dd.mul(s, poly), dd.scale(table.erf_ln2(), 0.5 * k as f64))
    return if x < 0.0 { dd.neg(y) } else { y }
}

pub fn atanh(x: f64) -> f64 {
    let a = dd.abs(x)
    var y = dd.of(0.0)
    if a >= 0.125 && a < 0.984375 {
        let u = mem.f64_bits(1.0 - a)
        let i = 16367 - (u >> 48) as i32
        let c = 1.0 - mem.f64_from_bits((u & 0xffff000000000000) | 0x0000800000000000)
        let product = dd.prod(a, c)
        let den = dd.sum(1.0, -product.hi)
        let s = dd.div(dd.of(a - c), dd.pair(den.hi, den.lo - product.lo))
        let z = s.hi * s.hi
        let correction = s.hi * z * plain(z, ATANH, 1, 6)
        let base = table.erf_atanh_centers(i)
        let t = dd.fast_sum(base.hi, s.hi)
        y = dd.fast_sum(t.hi, (t.lo + base.lo) + (s.lo + correction))
        if x < 0.0 {
            y = dd.neg(y)
        }
    } else {
        y = inverse_tanh(x, true)
    }
    return if doubtful(y) { inverse_tanh(x, false).hi } else { y.hi }
}

pub fn atanhf(x: f32) -> f32 {
    let a = dd.abs(x as f64)
    if !(a < 1.0) {
        return dd.narrow(inverse_tanh(x as f64, false))
    }
    if a < dd.power_of_two(-13) {
        return x
    }
    var s = a
    var k: i32 = 0
    if a > 0.17 {
        k = log_index(a)
        let p = 1.0 + a
        let q = (1.0 - a) * dd.power_of_two(k)
        s = (p - q) / (p + q)
    }
    let y = s * plain(s * s, ATANH, 0, 10) + 0.5 * k as f64 * table.erf_ln2().hi
    let residual = y * dd.power_of_two(-44)
    let lo = (y - residual) as f32
    let hi = (y + residual) as f32
    if lo == hi {
        return if x < 0.0 as f32 { -lo } else { lo }
    }
    return dd.narrow(inverse_tanh(x as f64, false))
}

// The renderer clamps endpoints inside (-1,1). Two Halley corrections
// use erfc in the tail to preserve the difference from one.
pub fn erfinv(x: f64) -> f64 {
    if x == 0.0 || x != x {
        return x
    }
    let upper = mem.f64_from_bits(0x3fefffffffffffff)
    let a = if dd.abs(x) > upper { upper } else { dd.abs(x) }
    let om = 1.0 - a
    var w = -lg.binary64(om * (1.0 + a), 0)
    var y = 0.0
    if w < 5.0 {
        w = w - 2.5
        var p = 0.0000000281022636
        p = dd.fma(p, w, 0.000000343273939)
        p = dd.fma(p, w, -0.0000035233877)
        p = dd.fma(p, w, -0.00000439150654)
        p = dd.fma(p, w, 0.00021858087)
        p = dd.fma(p, w, -0.00125372503)
        p = dd.fma(p, w, -0.00417768164)
        p = dd.fma(p, w, 0.246640727)
        p = dd.fma(p, w, 1.50140941)
        y = p * a
    } else if w < 16.0 {
        w = dd.sqrt(w) - 3.0
        var p = -0.000200214257
        p = dd.fma(p, w, 0.000100950558)
        p = dd.fma(p, w, 0.00134934322)
        p = dd.fma(p, w, -0.00367342844)
        p = dd.fma(p, w, 0.00573950773)
        p = dd.fma(p, w, -0.0076224613)
        p = dd.fma(p, w, 0.00943887047)
        p = dd.fma(p, w, 1.00167406)
        p = dd.fma(p, w, 2.83297682)
        y = p * a
    } else {
        let t = -lg.binary64(om, 0)
        y = dd.sqrt(dd.fma(-0.5, lg.binary64(3.141592653589793 * t, 0), t))
    }
    var i: i32 = 0
    while i < 2 {
        let residual = if y >= 1.25 { erfc(y) - om } else { a - erf(y) }
        let d = residual * (0.886226925452758 * ex.binary64(y * y, false, false))
        y = y + d / dd.fma(-y, d, 1.0)
        i = i + 1
    }
    return dd.copy_sign(y, x)
}

pub fn erfinvf(x: f32) -> f32 {
    return erfinv(x as f64) as f32
}
