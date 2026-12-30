// SPDX-License-Identifier: Apache-2.0
// Sine, cosine and tangent share a quadrant reduction and a table of
// angles spaced by 1/128 radian. The last column retains the cosine tail.
use common.arithmetic as dd
use common.tables as table
use std.native as mem

type Reduction {
    a: dd.DD
    q: i32
}

type Phase {
    s: dd.DD
    c: dd.DD
}

fn word(words: usize, bit: i32) -> u32 {
    let p = words + (bit >> 5) as usize * 4
    let v = mem.load_u32(p) as u64 | (mem.load_u32(p + 4) as u64 << 32)
    return (v >> (bit & 31) as u64) as u32
}

// Payne-Hanek reduction. The product of a 53-bit mantissa with the
// 1280-bit expansion of 2/pi retains 192 fraction bits even at DBL_MAX.
fn large(x: f64) -> Reduction {
    let u = mem.f64_bits(x)
    let e = (u >> 52) as i32 - 1023
    let m = (u & 0xfffffffffffff) | 0x10000000000000
    let words = mem.stack(172, 4)
    var j: i32 = 0
    while j < 43 {
        mem.store_u32(words + j as usize * 4, 0)
        j = j + 1
    }
    j = 0
    while j < 2 {
        var carry: u64 = 0
        let limb = (m >> (32 * j) as u64) as u32 as u64
        var i: i32 = 0
        while i < 40 {
            let dst = words + (i + j) as usize * 4
            let t = limb * table.two_over_pi(i) as u64 + mem.load_u32(dst) as u64 + carry
            mem.store_u32(dst, t as u32)
            carry = t >> 32
            i = i + 1
        }
        mem.store_u32(words + (40 + j) as usize * 4, carry as u32)
        j = j + 1
    }
    let point = 1332 - e
    let up = word(words, point - 32) >> 31
    let q = ((word(words, point) + up) & 3) as i32
    // Complement first to preserve the leading digits just below one.
    var a = dd.of(0.0)
    var i: i32 = 6
    while i > 0 {
        let z = word(words, point - 32 * i)
        let chunk = if up != 0 { z ^ 0xffffffff } else { z }
        let sum = dd.add(a, dd.of(chunk as f64))
        a = dd.pair(sum.hi * dd.power_of_two(-32), sum.lo * dd.power_of_two(-32))
        i = i - 1
    }
    let sign = if up != 0 { dd.neg(a) } else { a }
    return Reduction { a: dd.mul(sign, table.half_pi()), q }
}

fn reduce(x: f64, precise: bool) -> Reduction {
    if x <= 0.7853981633974483 {
        return Reduction { a: dd.of(x), q: 0 }
    }
    if precise || x >= 262144.0 {
        return large(x)
    }
    let k = dd.nearest(x * 0.6366197723675814)
    let r = dd.sum(x - k * table.split_pi(0), -k * table.split_pi(1))
    if dd.abs(r.hi) < dd.power_of_two(-15) {
        return large(x)
    }
    return Reduction { a: dd.fast_sum(r.hi, r.lo - k * table.split_pi(2)), q: k as i32 & 3 }
}

fn rotate(s: dd.DD, c: dd.DD, q: i32) -> Phase {
    let sn = if (q & 1) != 0 { c } else { s }
    let cs = if (q & 1) != 0 { dd.neg(s) } else { c }
    if (q & 2) != 0 {
        return Phase { s: dd.neg(sn), c: dd.neg(cs) }
    }
    return Phase { s: sn, c: cs }
}

fn phase(x: f64, precise: bool) -> Phase {
    let v = reduce(x, precise)
    let a = v.a
    let k = dd.nearest(a.hi * 128.0) as i32
    let index = if k < 0 { -k } else { k }
    let base = table.phases(index, 0)
    let s = if k < 0 { dd.neg(base) } else { base }
    let c = table.phases(index, 1)
    let h = a.hi - k as f64 * 0.0078125
    if precise {
        // A midpoint needs both components of the series and angle addition.
        let angle = dd.sum(h, a.lo)
        let square = dd.mul(angle, angle)
        var ds = table.sin_coeff(5)
        var dc = table.cos_coeff(5)
        var i: i32 = 4
        while i >= 0 {
            ds = dd.add(table.sin_coeff(i), dd.mul(ds, square))
            dc = dd.add(table.cos_coeff(i), dd.mul(dc, square))
            i = i - 1
        }
        ds = dd.add(angle, dd.mul(angle, dd.mul(square, ds)))
        dc = dd.mul(square, dc)
        let sn = dd.add(s, dd.add(dd.mul(c, ds), dd.mul(s, dc)))
        let cs = dd.add(c, dd.add(dd.mul(s, dd.neg(ds)), dd.mul(c, dc)))
        return rotate(sn, cs, v.q)
    }
    let z = h * h
    var ds = table.sin_coeff(3).hi
    var dc = table.cos_coeff(3).hi
    var j: i32 = 2
    while j >= 0 {
        ds = table.sin_coeff(j).hi + z * ds
        dc = table.cos_coeff(j).hi + z * dc
        j = j - 1
    }
    ds = h * z * ds + (a.lo - 0.5 * z * a.lo)
    dc = z * dc - a.lo * h
    let u = dd.prod(c.hi, h)
    let w = dd.prod(-s.hi, h)
    let sn = dd.sum(s.hi, u.hi)
    let cs = dd.sum(c.hi, w.hi)
    let se = (s.lo + u.lo) + (c.lo * h + (c.hi * ds + s.hi * dc))
    let ce = (c.lo + w.lo) + (-s.lo * h + (c.hi * dc - s.hi * ds))
    return rotate(dd.fast_sum(sn.hi, sn.lo + se), dd.fast_sum(cs.hi, cs.lo + ce), v.q)
}

fn component(p: Phase, which: i32) -> dd.DD {
    if which == 0 {
        return p.s
    }
    if which == 1 {
        return p.c
    }
    return dd.div(p.s, p.c)
}

pub fn binary64(x: f64, which: i32) -> f64 {
    let a = dd.abs(x)
    if !(a < dd.inf()) {
        return dd.nan()
    }
    if a < dd.power_of_two(-27) {
        return if which == 1 { 1.0 } else { x }
    }
    var y = component(phase(a, false), which)
    if dd.near_midpoint(y, 0.001953125) {
        y = component(phase(a, true), which)
    }
    return if which != 1 && x < 0.0 { -y.hi } else { y.hi }
}

fn reduce32(x: f64) -> Reduction {
    if x >= 262144.0 {
        return large(x)
    }
    let k = dd.nearest(x * 0.6366197723675814)
    let a = dd.fma(-k, table.half_pi().hi, x)
    let r = dd.fma(-k, table.half_pi().lo, a)
    return Reduction { a: dd.of(r), q: k as i32 & 3 }
}

pub fn binary32(x: f32, which: i32) -> f32 {
    let a = dd.abs(x as f64)
    if !(a < dd.inf()) {
        return dd.nan() as f32
    }
    if a < dd.power_of_two(-13) {
        return if which == 1 { 1.0 as f32 } else { x }
    }
    let v = reduce32(a)
    let r = v.a.hi
    let i = dd.nearest(r * 128.0) as i32
    let index = if i < 0 { -i } else { i }
    let h = r - i as f64 * 0.0078125
    let z = h * h
    let ds = h + h * z * (table.sin_coeff(0).hi + z * table.sin_coeff(1).hi)
    let dc = z * (table.cos_coeff(0).hi + z * (table.cos_coeff(1).hi + z * table.cos_coeff(2).hi))
    let base = table.phases(index, 0).hi
    let s = if i < 0 { -base } else { base }
    let c = table.phases(index, 1).hi
    let sn = s + (c * ds + s * dc)
    let cs = c + (c * dc - s * ds)
    let p = rotate(dd.of(sn), dd.of(cs), v.q)
    let y = if which == 0 { p.s.hi } else { if which == 1 { p.c.hi } else { p.s.hi / p.c.hi } }
    let f = if dd.near_float_midpoint(y, 128) { dd.narrow(component(phase(a, true), which)) } else { y as f32 }
    return if which != 1 && x < 0.0 as f32 { -f } else { f }
}
