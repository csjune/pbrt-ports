// SPDX-License-Identifier: Apache-2.0
// Reduce x to 2^e m with 1 <= m < 2. The nine-bit reciprocal in each
// table row makes m * inv - 1 exactly representable with magnitude < 2^-7.
use common.arithmetic as dd
use common.exponential as ex
use common.tables as t
use std.native as mem

pub type Reduction {
    pub r: f64
    pub offset: dd.DD
    pub e: i32
}

pub fn reduce(x: f64) -> Reduction {
    let a = dd.parts(x)
    let bits = mem.f64_bits(a.m) & 0xfffffffffffff
    let i = ((bits + 0x100000000000) >> 45) as i32
    let e = a.e + (i >= 64) as i32
    return Reduction { r: dd.fma(a.m, t.log_inv(i), -1.0), offset: t.log_offset(i), e }
}

// Keep the linear term separate so that log1p(x) retains tiny inputs.
pub fn small(r: f64) -> dd.DD {
    var p = dd.fma(r, 1.0 / 15.0, -1.0 / 14.0)
    p = dd.fma(r, p, 1.0 / 13.0)
    p = dd.fma(r, p, -1.0 / 12.0)
    p = dd.fma(r, p, 1.0 / 11.0)
    p = dd.fma(r, p, -1.0 / 10.0)
    p = dd.fma(r, p, 1.0 / 9.0)
    p = dd.fma(r, p, -1.0 / 8.0)
    var a = dd.of(p)
    var i: i32 = 4
    while i >= 0 {
        a = dd.add(t.log_series(i), dd.scale(a, r))
        i = i - 1
    }
    a = dd.add(dd.of(-0.5), dd.scale(a, r))
    return ex.add_small(r, dd.mul(dd.prod(r, r), a))
}

pub fn precise(x: f64) -> dd.DD {
    let z = reduce(x)
    let base = dd.add(dd.scale(t.log_ln2(), z.e as f64), z.offset)
    return dd.add(base, small(z.r))
}

fn convert(v: dd.DD, base: i32) -> dd.DD {
    if base == 2 {
        return dd.mul(v, t.log_inv_ln2())
    }
    if base == 10 {
        return dd.mul(v, t.log_inv_ln10())
    }
    return v
}

fn with_base(x: f64, base: i32) -> dd.DD {
    if x == 0.0 {
        return dd.of(-dd.inf())
    }
    if !(x > 0.0) {
        return dd.of(dd.nan())
    }
    if x == dd.inf() || x == 1.0 {
        return dd.of(if x == 1.0 { 0.0 } else { x })
    }
    return convert(precise(x), base)
}

fn log1p_precise(x: f64) -> dd.DD {
    if x == -1.0 {
        return dd.of(-dd.inf())
    }
    if !(x > -1.0) {
        return dd.of(dd.nan())
    }
    if x == dd.inf() || x == 0.0 {
        return dd.of(x)
    }
    if dd.abs(x) < 0.0078125 {
        return small(x)
    }
    let u = dd.sum(x, 1.0)
    let v = precise(u.hi)
    return dd.fast_sum(v.hi, v.lo + u.lo / u.hi)
}

// Retain the square's residual separately so coefficient error starts at r^3.
pub fn compensated(z: Reduction) -> dd.DD {
    let r = z.r
    var p = dd.fma(r, -1.0 / 10.0, 1.0 / 9.0)
    p = dd.fma(r, p, -1.0 / 8.0)
    p = dd.fma(r, p, 1.0 / 7.0)
    p = dd.fma(r, p, -1.0 / 6.0)
    p = dd.fma(r, p, 1.0 / 5.0)
    p = dd.fma(r, p, -1.0 / 4.0)
    p = dd.fma(r, p, 1.0 / 3.0)
    let e = z.e as f64
    let a = dd.prod(e, t.log_ln2().hi)
    let b = dd.sum(a.hi, z.offset.hi)
    let c = dd.sum(b.hi, r)
    let q = dd.prod(-0.5 * r, r)
    let d = dd.fast_sum(c.hi, q.hi)
    let tail = dd.fma(e, t.log_ln2().lo, a.lo) + (z.offset.lo + b.lo)
    let l = tail + (c.lo + (q.lo + d.lo))
    return dd.fast_sum(d.hi, dd.fma(r * r * r, p, l))
}

pub fn binary64(x: f64, base: i32) -> f64 {
    if x > 0.0 && x != 1.0 && x < dd.inf() {
        let v = convert(compensated(reduce(x)), base)
        if !dd.near_midpoint(v, 0.001953125) {
            return v.hi
        }
    }
    return with_base(x, base).hi
}

pub fn log1p(x: f64) -> f64 {
    if dd.abs(x) < dd.power_of_two(-54) {
        return x
    }
    if x > -1.0 && x < dd.inf() {
        var z = Reduction { r: x, offset: dd.of(0.0), e: 0 }
        var correction = 0.0
        if dd.abs(x) >= 0.0078125 {
            let u = dd.sum(1.0, x)
            z = reduce(u.hi)
            correction = u.lo / u.hi
        }
        let a = compensated(z)
        let v = dd.fast_sum(a.hi, a.lo + correction)
        if !dd.near_midpoint(v, 0.001953125) {
            return v.hi
        }
    }
    return log1p_precise(x).hi
}

pub fn short(x: f64) -> f64 {
    let z = reduce(x)
    let r = z.r
    var p = dd.fma(r, 1.0 / 7.0, -1.0 / 6.0)
    p = dd.fma(r, p, 1.0 / 5.0)
    p = dd.fma(r, p, -1.0 / 4.0)
    p = dd.fma(r, p, 1.0 / 3.0)
    p = dd.fma(r, p, -0.5)
    let base = dd.fma(z.e as f64, t.log_ln2().hi, z.offset.hi)
    return base + dd.fma(r * r, p, r)
}

pub fn binary32(x: f32, base: i32) -> f32 {
    let a = x as f64
    if !(a > 0.0 && a < dd.inf()) {
        return with_base(a, base).hi as f32
    }
    var v = short(a)
    if base == 2 {
        v = v * t.log_inv_ln2().hi
    }
    if base == 10 {
        v = v * t.log_inv_ln10().hi
    }
    if ex.near_midpoint32(v) {
        return dd.narrow(with_base(a, base))
    }
    return v as f32
}

pub fn log1pf(x: f32) -> f32 {
    let a = x as f64
    if dd.abs(a) < dd.power_of_two(-25) {
        return x
    }
    if a > -1.0 && a < dd.inf() {
        let v = short(1.0 + a)
        if !ex.near_midpoint32(v) {
            return v as f32
        }
    }
    return dd.narrow(log1p_precise(a))
}
