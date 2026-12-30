// SPDX-License-Identifier: Apache-2.0
use common.arithmetic as dd
use common.exponential as ex
use common.logarithm as lg
use std.native as mem

// Separate the power of two to keep product residuals normal until the
// final rounding even when the result is subnormal.
fn integer(x: dd.Parts, n: i32) -> dd.DD {
    var a = dd.of(x.m)
    var p = dd.of(1.0)
    var k = if n < 0 { -n } else { n }
    while k != 0 {
        if (k & 1) != 0 {
            p = dd.mul(p, a)
        }
        k = k >> 1
        if k != 0 {
            a = dd.mul(a, a)
        }
    }
    if n < 0 {
        p = dd.div(dd.of(1.0), p)
    }
    let j = (mem.f64_bits(p.hi) >> 52) as i32 - 1023
    let f = dd.power_of_two(-j)
    return ex.scale(dd.pair(p.hi * f, p.lo * f), n * x.e + j)
}

fn positive(x: f64, y: f64) -> dd.DD {
    if x == 1.0 || dd.abs(y) < dd.power_of_two(-65) {
        return dd.of(1.0)
    }
    if dd.abs(y) >= dd.power_of_two(63) {
        return dd.of(if (x > 1.0) == (y > 0.0) { dd.inf() } else { 0.0 })
    }
    let p = dd.parts(x)
    if p.m == 1.0 {
        return ex.precise(dd.prod(y, p.e as f64), 0, true, false)
    }
    // Remove exact square roots first. The logarithmic route can perturb
    // exact halfway results of small integral and dyadic powers.
    if dd.abs(y) <= 64.0 && (32.0 * y) as i32 as f64 == 32.0 * y {
        var n = y
        var m = p.m
        var e = p.e
        while n as i32 as f64 != n {
            if e % 2 != 0 {
                m = m * 2.0
                e = e - 1
            }
            let root = dd.sqrt(m)
            if dd.fma(root, root, -m) != 0.0 {
                break
            }
            m = root
            e = e / 2
            n = n * 2.0
        }
        if n as i32 as f64 == n && dd.abs(n) <= 64.0 {
            return integer(dd.Parts { m, e }, n as i32)
        }
    }
    // Near a power of two keep the small quadratic correction centered
    // around one, and restore an exactly integral exponent at the end.
    let mantissa = if p.m > 1.5 { p.m * 0.5 } else { p.m }
    let exponent = p.e + (p.m > 1.5) as i32
    let product = y * exponent as f64
    if dd.abs(mantissa - 1.0) < dd.power_of_two(-16) && dd.abs(product) < 1100.0 && product == product as i32 as f64 && dd.fma(y, exponent as f64, -product) == 0.0 {
        return ex.precise(dd.scale(lg.small(mantissa - 1.0), y), product as i32, false, false)
    }
    return ex.precise(dd.scale(lg.precise(x), y), 0, false, false)
}

fn precise(x: f64, y: f64) -> dd.DD {
    if y == 0.0 || x == 1.0 {
        return dd.of(1.0)
    }
    if x != x || y != y {
        return dd.of(dd.nan())
    }
    if y == 1.0 {
        return dd.of(x)
    }
    if y == 2.0 {
        return dd.of(x * x)
    }
    if y == 0.5 && x > 0.0 {
        return dd.of(dd.sqrt(x))
    }
    let a = dd.abs(x)
    let b = dd.abs(y)
    if b == dd.inf() {
        if a == 1.0 {
            return dd.of(1.0)
        }
        return dd.of(if (a > 1.0) == (y > 0.0) { dd.inf() } else { 0.0 })
    }
    var odd = false
    if (mem.f64_bits(x) >> 63) != 0 && b < dd.power_of_two(53) {
        let n = b as u64
        if b != n as f64 {
            if a != 0.0 && a != dd.inf() {
                return dd.of(dd.nan())
            }
        } else {
            odd = (n & 1) != 0
        }
    }
    if a == 0.0 || a == dd.inf() {
        let m = if (a == 0.0) == (y > 0.0) { 0.0 } else { dd.inf() }
        return dd.of(if odd { -m } else { m })
    }
    let result = positive(a, y)
    return if odd { dd.neg(result) } else { result }
}

pub fn pow(x: f64, y: f64) -> f64 {
    if x > 0.0 && x != 1.0 && x < dd.inf() && dd.abs(y) <= 4096.0 {
        if y == 0.0 {
            return 1.0
        }
        if y == 1.0 {
            return x
        }
        if y == 2.0 {
            return x * x
        }
        if y == 0.5 {
            return dd.sqrt(x)
        }
        if y == -1.0 {
            return 1.0 / x
        }
        let a = dd.scale(lg.compensated(lg.reduce(x)), y)
        if dd.abs(a.hi) < 700.0 {
            let v = ex.compensated(ex.reduce(a, false), false)
            let guard = dd.power_of_two(-10) + dd.abs(y) * dd.power_of_two(-17)
            if !dd.near_midpoint(v, guard) {
                return v.hi
            }
        }
    }
    return precise(x, y).hi
}

pub fn powf(x: f32, y: f32) -> f32 {
    let a = x as f64
    let b = y as f64
    if a > 0.0 && a < dd.inf() && dd.abs(b) < dd.inf() {
        if a == 1.0 || b == 0.0 {
            return 1.0 as f32
        }
        if b == 1.0 {
            return x
        }
        if b == 2.0 {
            return x * x
        }
        if b == 0.5 {
            return dd.sqrt(a) as f32
        }
        let v = ex.short(lg.short(a) * b, false, false)
        if !ex.near_midpoint32(v) {
            return v as f32
        }
    }
    return dd.narrow(precise(a, b))
}

pub fn cube_root(x: f64) -> dd.DD {
    if x == 0.0 || !(dd.abs(x) < dd.inf()) {
        return dd.of(x)
    }
    let p = dd.parts(dd.abs(x))
    let e = (if p.e >= 0 { p.e } else { p.e - 2 }) / 3
    let m = p.m * dd.power_of_two(p.e - 3 * e)
    // Three cubic iterations followed by a compensated Newton correction.
    var y = 1.0 + (m - 1.0) / 7.0
    var i: i32 = 0
    while i < 3 {
        let t = y * y * y
        y = y + y * (m - t) / (2.0 * t + m)
        i = i + 1
    }
    let sq = dd.prod(y, y)
    let r = dd.fma(-y, sq.hi, m) - y * sq.lo
    let result = ex.scale(dd.fast_sum(y, r / (3.0 * sq.hi)), e)
    return if x < 0.0 { dd.neg(result) } else { result }
}
