// SPDX-License-Identifier: Apache-2.0
// For 0 <= a <= b choose s near a/b on a 1/16 grid. The table includes
// the quadrant shift, leaving only atan((a - s*b) / (b + s*a)) to add.
use common.arithmetic as dd
use common.tables as table
use std.native as mem

fn quadrant(y: f64, x: f64) -> i32 {
    return 2 * (y > dd.abs(x)) as i32 + (x < 0.0) as i32
}

fn index(a: f64, b: f64) -> i32 {
    return dd.nearest(16.0 * (a / b)) as i32
}

fn precise(a: f64, b: f64, row: i32, k: i32, correction: f64) -> dd.DD {
    let s = k as f64 * 0.0625
    let num = dd.add(dd.of(a), dd.prod(-s, b))
    let den = dd.add(dd.of(b), dd.prod(s, a))
    let ratio = dd.div(num, den)
    let t = if row == 1 || row == 2 { dd.neg(ratio) } else { ratio }
    let z = dd.mul(t, t)
    var p = table.atan_coeff(10)
    var i: i32 = 9
    while i >= 0 {
        p = dd.add(table.atan_coeff(i), dd.mul(z, p))
        i = i - 1
    }
    let r = dd.add(t, dd.mul(dd.mul(z, t), p))
    return dd.add(table.quadrant(row, k), dd.add(r, dd.of(correction)))
}

fn ambiguous(angle: f64) -> bool {
    return angle < dd.power_of_two(-126) || dd.near_float_midpoint(angle, 256)
}

fn short_angle(a: f64, b: f64, row: i32, k: i32) -> f64 {
    let s = k as f64 * 0.0625
    let t = dd.fma(-s, b, a) / dd.fma(s, a, b)
    let z = t * t
    var p = dd.fma(z, 1.0 / 9.0, -1.0 / 7.0)
    p = dd.fma(z, p, 1.0 / 5.0)
    p = dd.fma(z, p, -1.0 / 3.0)
    let r = dd.fma(z * t, p, t)
    return table.quadrant(row, k).hi + (if row == 1 || row == 2 { -r } else { r })
}

// Four-component expansion for the rare ties unresolved by a pair of
// doubles. Each component absorbs the rounding error of its predecessor.
fn accumulate(a: usize, first: i32, x: f64) {
    var v = x
    var i = first
    while i < 4 {
        let dst = a + i as usize * 8
        let s = dd.sum(mem.load_f64(dst), v)
        mem.store_f64(dst, s.hi)
        v = s.lo
        i = i + 1
    }
}

fn step(a: usize, z: usize, mid: dd.DD, n: f64) {
    var i: i32 = 0
    while i < 4 {
        mem.store_f64(z + i as usize * 8, 0.0)
        i = i + 1
    }
    i = 0
    while i < 4 {
        let v = mem.load_f64(a + i as usize * 8)
        let p = dd.prod(v, mid.hi)
        let q = dd.prod(v, mid.lo)
        accumulate(z, 0, p.hi)
        accumulate(z, 1, p.lo)
        accumulate(z, 1, q.hi)
        accumulate(z, 2, q.lo)
        i = i + 1
    }
    i = 0
    while i < 4 {
        let v = mem.load_f64(z + i as usize * 8)
        let quotient = v / n
        mem.store_f64(a + i as usize * 8, quotient)
        accumulate(z, i + 1, dd.fma(-quotient, n, v))
        i = i + 1
    }
}

// kind 0, 1 and 2 compare the midpoint m against atan, asin and acos
// via y*cos(m) - x*sin(m), y - sin(m) and cos(m) - x respectively.
fn tie(angle: dd.DD, a: f64, b: f64, row: i32, kind: i32) -> f64 {
    let bits = mem.f64_bits(angle.hi)
    let low = if angle.lo > 0.0 { angle.hi } else { mem.f64_from_bits(bits - 1) }
    let high = if angle.lo > 0.0 { mem.f64_from_bits(bits + 1) } else { angle.hi }
    let mid = dd.pair(low, (high - low) * 0.5)
    let ax = if row >= 2 { a } else { b }
    let x = if (row & 1) != 0 { -ax } else { ax }
    let y = if row >= 2 { b } else { a }
    let c = if kind == 0 { y } else { if kind == 2 { 1.0 } else { 0.0 } }
    let s = if kind == 0 { -x } else { if kind == 1 { -1.0 } else { 0.0 } }
    let sum = mem.stack(32, 8)
    let scratch = mem.stack(32, 8)
    var i: i32 = 0
    while i < 4 {
        mem.store_f64(sum + i as usize * 8, 0.0)
        i = i + 1
    }
    var n: i32 = 72
    while n > 0 {
        let v = if (n & 1) == 0 { c } else { s }
        accumulate(sum, 0, if (n & 2) == 0 { v } else { -v })
        step(sum, scratch, mid, n as f64)
        n = n - 1
    }
    accumulate(sum, 0, if kind == 1 { y } else { c })
    if kind == 2 {
        accumulate(sum, 0, -x)
    }
    let residual = mem.load_f64(sum) + mem.load_f64(sum + 8) + mem.load_f64(sum + 16) + mem.load_f64(sum + 24)
    return if residual > 0.0 { high } else { low }
}

fn angle64(a: f64, b: f64, row: i32, correction: f64, kind: i32) -> f64 {
    let k = index(a, b)
    let s = k as f64 * 0.0625
    let num = dd.fma(-s, b, a)
    let den = dd.fma(s, a, b)
    let dl = dd.fma(s, a, b - den)
    var t = num / den
    let residual = dd.fma(-t, den, num) - t * dl
    let z = t * t
    var p = dd.fma(z, 1.0 / 13.0, -1.0 / 11.0)
    p = dd.fma(z, p, 1.0 / 9.0)
    p = dd.fma(z, p, -1.0 / 7.0)
    p = dd.fma(z, p, 1.0 / 5.0)
    p = dd.fma(z, p, -1.0 / 3.0)
    var tail = dd.fma(z * t, p, residual / (den * (1.0 + z)))
    if row == 1 || row == 2 {
        t = -t
        tail = -tail
    }
    let center = table.quadrant(row, k)
    let sum = dd.fast_sum(center.hi, t)
    let lo = sum.lo + ((center.lo + correction) + tail)
    let result = dd.fast_sum(sum.hi, lo)
    if result.hi + 1.015625 * result.lo == result.hi {
        return result.hi
    }
    let refined = precise(a, b, row, k, correction)
    if refined.hi + 1.0000000000002274 * refined.lo != refined.hi {
        return tie(refined, a, b, row, kind)
    }
    return refined.hi
}

// If a/b is exactly on a subnormal midpoint, atan(a/b) is just below it.
fn tiny_ratio(a: f64, b: f64, row: i32) -> f64 {
    if row != 0 {
        return table.quadrant(row, 0).hi
    }
    let q = a / b
    if q > 0.0 && q <= dd.power_of_two(-1022) {
        let scaled = a * dd.power_of_two(100)
        let r = scaled / b
        if q * dd.power_of_two(100) - r == dd.power_of_two(-975) && dd.fma(-r, b, scaled) == 0.0 {
            return mem.f64_from_bits(mem.f64_bits(q) - 1)
        }
    }
    return q
}

pub fn atan2(y: f64, x: f64) -> f64 {
    let ay = dd.abs(y)
    let ax = dd.abs(x)
    if x != x || y != y {
        return dd.nan()
    }
    if ay == 0.0 {
        return if (mem.f64_bits(x) >> 63) != 0 { dd.copy_sign(3.141592653589793, y) } else { y }
    }
    if ax == 0.0 || (ay == dd.inf() && ax != dd.inf()) {
        return dd.copy_sign(table.half_pi().hi, y)
    }
    if ax == dd.inf() {
        if ay == dd.inf() {
            return dd.copy_sign(if x < 0.0 { 2.356194490192345 } else { 0.7853981633974483 }, y)
        }
        return dd.copy_sign(if x < 0.0 { 3.141592653589793 } else { 0.0 }, y)
    }
    let row = quadrant(ay, x)
    var a = if row >= 2 { ax } else { ay }
    var b = if row >= 2 { ay } else { ax }
    if b < dd.power_of_two(-500) {
        a = a * dd.power_of_two(600)
        b = b * dd.power_of_two(600)
    } else if b > dd.power_of_two(500) {
        if a < b * dd.power_of_two(-60) {
            return dd.copy_sign(tiny_ratio(a, b, row), y)
        }
        a = a * dd.power_of_two(-600)
        b = b * dd.power_of_two(-600)
    }
    if a < b * dd.power_of_two(-60) {
        return dd.copy_sign(tiny_ratio(a, b, row), y)
    }
    return dd.copy_sign(angle64(a, b, row, 0.0, 0), y)
}

pub fn atan2f(y: f32, x: f32) -> f32 {
    let ay = dd.abs(y as f64)
    let ax = dd.abs(x as f64)
    if ay == 0.0 || ax == 0.0 || !(ay < dd.inf() && ax < dd.inf()) {
        return atan2(y as f64, x as f64) as f32
    }
    let row = quadrant(ay, x as f64)
    let a = if row >= 2 { ax } else { ay }
    let b = if row >= 2 { ay } else { ax }
    let k = index(a, b)
    var angle = short_angle(a, b, row, k)
    if ambiguous(angle) {
        angle = dd.narrow(precise(a, b, row, k, 0.0)) as f64
    }
    return dd.copy_sign(angle, y as f64) as f32
}

pub fn atan(x: f64) -> f64 {
    return if dd.abs(x) < dd.power_of_two(-27) { x } else { atan2(x, 1.0) }
}

pub fn atanf(x: f32) -> f32 {
    return if dd.abs(x as f64) < dd.power_of_two(-13) { x } else { atan2f(x, 1.0 as f32) }
}

// Recover the low part of sqrt(1-x*x) from the unit circle residual.
fn root_correction(x: f64, z: f64, s: f64) -> f64 {
    let u = 1.0 - z
    let zl = dd.fma(-x, x, u) + ((1.0 - u) - z)
    return x * ((dd.fma(-s, s, z) + zl) / (2.0 * s))
}

fn chord64(x: f64, cosine: bool) -> f64 {
    let a = dd.abs(x)
    if !(a <= 1.0) {
        return dd.nan()
    }
    if a == 1.0 {
        if cosine {
            return if x < 0.0 { 3.141592653589793 } else { 0.0 }
        }
        return dd.copy_sign(table.half_pi().hi, x)
    }
    if !cosine && a < dd.power_of_two(-27) {
        return x
    }
    if cosine && a < dd.power_of_two(-58) {
        return table.half_pi().hi
    }
    let z = dd.fma(-a, a, 1.0)
    let s = dd.sqrt(z)
    let corr = root_correction(a, z, s)
    let row = if cosine { quadrant(s, x) } else { quadrant(a, s) }
    let u = if a < s { a } else { s }
    let v = if a < s { s } else { a }
    let delta = if cosine { dd.copy_sign(1.0, x) * corr } else { -corr }
    let angle = angle64(u, v, row, delta, if cosine { 2 } else { 1 })
    return if cosine { angle } else { dd.copy_sign(angle, x) }
}

fn chord_block(z: f64, z2: f64, i: i32) -> f64 {
    let lo = dd.fma(z, table.chord_fast(i + 1), table.chord_fast(i))
    let hi = dd.fma(z, table.chord_fast(i + 3), table.chord_fast(i + 2))
    return dd.fma(z2, hi, lo)
}

fn chord_poly(z: f64) -> f64 {
    let z2 = z * z
    let z4 = z2 * z2
    return dd.fma(z4, dd.fma(z4, chord_block(z, z2, 8), chord_block(z, z2, 4)), chord_block(z, z2, 0))
}

fn chord32(x: f32, cosine: bool) -> f32 {
    let xf = x as f64
    let a = dd.abs(xf)
    if !(a < 1.0) || a == 0.0 {
        return chord64(xf, cosine) as f32
    }
    let reflect = a > 0.5
    let z = if reflect { (1.0 - a) * 0.5 } else { a * a }
    let t = if reflect { dd.sqrt(z) } else { a }
    let r = t * chord_poly(z)
    var angle = if reflect { table.half_pi().hi - 2.0 * r } else { r }
    if cosine {
        if reflect {
            angle = if xf < 0.0 { 3.141592653589793 - 2.0 * r } else { 2.0 * r }
        } else {
            angle = table.half_pi().hi - dd.copy_sign(r, xf)
        }
    }
    if ambiguous(angle) {
        let zc = dd.fma(-a, a, 1.0)
        let s = dd.sqrt(zc)
        let row = if cosine { quadrant(s, xf) } else { quadrant(a, s) }
        let u = if a < s { a } else { s }
        let v = if a < s { s } else { a }
        let corr = root_correction(a, zc, s)
        let delta = if cosine { dd.copy_sign(1.0, xf) * corr } else { -corr }
        angle = dd.narrow(precise(u, v, row, index(u, v), delta)) as f64
    }
    return (if cosine { angle } else { dd.copy_sign(angle, xf) }) as f32
}

pub fn asin(x: f64) -> f64 {
    return chord64(x, false)
}

pub fn acos(x: f64) -> f64 {
    return chord64(x, true)
}

pub fn asinf(x: f32) -> f32 {
    return chord32(x, false)
}

pub fn acosf(x: f32) -> f32 {
    return chord32(x, true)
}
