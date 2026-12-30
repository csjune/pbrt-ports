// SPDX-License-Identifier: Apache-2.0
// Column 0 is sinh and column 1 is cosh. Tanh uses expm1(2x).
use common.arithmetic as dd
use common.exponential as ex
use common.tables as t
use std.native as mem

fn precise(x: f64, which: i32) -> dd.DD {
    if which == 2 {
        if x >= 20.0 {
            return dd.of(1.0)
        }
        let a = ex.precise(dd.of(2.0 * x), 0, false, true)
        return dd.div(a, dd.add(dd.of(2.0), a))
    }
    if x < 0.5 {
        let v = ex.precise(dd.of(x), 0, false, true)
        let h = dd.div(dd.scale(v, 0.5), dd.add(dd.of(1.0), v))
        if which == 0 {
            return dd.add(dd.scale(v, 0.5), h)
        }
        return dd.add(dd.of(1.0), dd.mul(h, v))
    }
    // Scale before the final rounding to avoid premature overflow.
    let a = ex.precise(dd.of(x), -1, false, false)
    if x >= 40.0 {
        return a
    }
    let b = ex.precise(dd.of(-x), -1, false, false)
    return dd.add(a, if which == 0 { dd.neg(b) } else { b })
}

// For wavelength and hair sampling the nearest knot is at most 1/32 away.
fn local(x: f64, which: i32) -> dd.DD {
    let i = dd.nearest(x * 16.0) as i32
    let h = x - i as f64 * 0.0625
    let z = h * h
    let ds = h * z * (1.0 / 6.0 + z * (1.0 / 120.0 + z * (1.0 / 5040.0 + z * (1.0 / 362880.0 + z / 39916800.0))))
    let dc = z * (0.5 + z * (1.0 / 24.0 + z * (1.0 / 720.0 + z * (1.0 / 40320.0 + z / 3628800.0))))
    let a = t.hyper_knots(i, which)
    let b = t.hyper_knots(i, 1 - which)
    let d = dd.prod(b.hi, h)
    let v = dd.sum(a.hi, d.hi)
    let e = (a.lo + d.lo) + (b.lo * h + (b.hi * ds + a.hi * dc))
    return dd.fast_sum(v.hi, v.lo + e)
}

pub fn binary64(x: f64, which: i32) -> f64 {
    let a = dd.abs(x)
    // At 2^-26, x^2/2 is exactly half an ulp. x^4/24 rounds cosh up.
    if which == 1 && a <= dd.power_of_two(-26) {
        return if a == dd.power_of_two(-26) { mem.f64_from_bits(0x3ff0000000000001) } else { 1.0 }
    }
    if a < dd.power_of_two(-27) {
        return x
    }
    if a <= 3.0 && which != 2 {
        let v = local(a, which)
        if !dd.near_midpoint(v, 0.015625) {
            return if which == 1 { v.hi } else { dd.copy_sign(v.hi, x) }
        }
    }
    let y = precise(a, which).hi
    return if which == 1 { y } else { dd.copy_sign(y, x) }
}

fn short(a: f64, which: i32) -> f64 {
    if a <= 3.0 && which != 2 {
        let i = dd.nearest(a * 16.0) as i32
        let h = a - i as f64 * 0.0625
        let z = h * h
        let s = t.hyper_knots(i, which).hi
        let c = t.hyper_knots(i, 1 - which).hi
        let ds = h + h * z * (1.0 / 6.0 + z * (1.0 / 120.0 + z / 5040.0))
        let dc = z * (0.5 + z * (1.0 / 24.0 + z * (1.0 / 720.0 + z / 40320.0)))
        return s + (c * ds + s * dc)
    }
    if which == 2 {
        let v = ex.binary64(2.0 * a, false, true)
        return v / (v + 2.0)
    }
    if a > 90.0 {
        return dd.inf()
    }
    let e = ex.binary64(a, false, false)
    return 0.5 * e + (if which == 0 { -0.5 } else { 0.5 }) / e
}

pub fn binary32(x: f32, which: i32) -> f32 {
    let a = dd.abs(x as f64)
    if a < dd.power_of_two(-13) {
        return if which == 1 { 1.0 as f32 } else { x }
    }
    if a != a {
        return x
    }
    if which == 2 && a >= 10.0 {
        return if x < 0.0 as f32 { -1.0 as f32 } else { 1.0 as f32 }
    }
    let y = short(a, which)
    let f = if dd.near_float_midpoint(y, 64) { dd.narrow(precise(a, which)) } else { y as f32 }
    return if which != 1 && x < 0.0 as f32 { -f } else { f }
}
