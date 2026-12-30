// SPDX-License-Identifier: Apache-2.0
// Native error functions and atanh from data/math/cpu/erf_atanh.h.
const std = @import("std");
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const t = @import("tables.zig");

fn plain(x: f64, c: []const DD) f64 {
    var i = c.len - 1;
    var p = c[i].hi;
    while (i > 0) {
        i -= 1;
        p = p * x + c[i].hi;
    }
    return p;
}

// The high-order terms only affect the low bits. Retain residuals for
// the beginning of the series, where the coefficients dominate.
fn poly(x: DD, c: []const DD, degree: usize, cutoff: usize) DD {
    var p = DD.of(plain(x.hi, c[cutoff .. degree + 1]));
    var i = cutoff;
    while (i > 0) {
        i -= 1;
        const m = DD.prod(x.hi, p.hi);
        const residue = (m.lo + p.lo * x.hi) + (p.hi * x.lo + c[i].lo);
        p = DD.fastSum(c[i].hi, m.hi);
        p.lo += residue;
    }
    return DD.fastSum(p.hi, p.lo);
}

// Scale a positive normalized pair. At subnormal spacing the low part
// decides which side of an exact halfway significand to choose.
fn rescale(a: DD, power: i32) DD {
    const u = ar.bits(a.hi);
    const exponent = @as(i32, @intCast(u >> 52)) + power;
    const fraction = u & 0xfffffffffffff;
    if (exponent > 0) {
        const lo = if (exponent >= 870) ar.ldexp(a.lo, power) else 0;
        return DD.init(ar.fromBits((@as(u64, @intCast(exponent)) << 52) | fraction), lo);
    }
    if (1 - exponent > 53) return DD.of(0);
    const shift: u6 = @intCast(1 - exponent);
    const significand = (1 << 52) | fraction;
    const half = @as(u64, 1) << (shift - 1);
    const remainder = significand & (2 * half - 1);
    var result = significand >> shift;
    if (remainder > half or (remainder == half and (a.lo > 0 or (a.lo == 0 and (result & 1) != 0))))
        result += 1;
    return DD.of(ar.fromBits(result));
}

inline fn tailCenter(i: u64) f64 {
    return ar.fromBits(((1023 + (i >> 1)) << 52) | ((1 + 2 * (i & 1)) << 50));
}

// Approximate exp(x*x) erfc(x) about the midpoint of each half-binade,
// then restore exp(-x*x) with a two-part reduced square.
fn tailValue(x: f64, quick: bool) DD {
    const i = (ar.bits(x) >> 51) - 2 * 1023;
    const scaled = poly(DD.of(x - tailCenter(i)), &t.erf_tail_coeff[i], if (quick) 31 else 48, if (quick) 9 else 25);
    const square = DD.prod(x, x);
    const k: i32 = @intFromFloat(square.hi / t.erf_ln2.hi + 0.5);
    const r = t.erf_ln2.scale(@floatFromInt(k)).add(square.neg());
    const e = poly(r, &t.erf_exp_coeff, if (quick) 17 else 24, if (quick) 7 else 14);
    return rescale(scaled.mul(e), -k);
}

fn fromTail(x: f64, comptime complement: bool, tail: DD) DD {
    if (complement) return if (x < 0) DD.of(2).add(tail.neg()) else tail;
    const y = DD.of(1).add(tail.neg());
    return if (x < 0) y.neg() else y;
}

fn core(x: f64, comptime complement: bool, comptime quick: bool) DD {
    const a = @abs(x);
    if (x != x) return DD.of(x + x);
    if (a == 0) return DD.of(if (complement) 1 else x);
    if (a < 1) {
        var y: DD = undefined;
        if (a < 0x1p-60) {
            // Keep the product residual for even the smallest subnormal.
            y = rescale(t.erf_coeff[0].scale(a * 0x1p128), -128);
        } else {
            const degree: usize = if (quick) 10 else if (a <= 0.25) 15 else if (a <= 0.5) 21 else 30;
            const cutoff: usize = if (quick) 4 else if (a <= 0.25) 9 else if (a <= 0.5) 12 else 18;
            y = poly(DD.prod(a, a), &t.erf_coeff, degree, cutoff).scale(a);
        }
        if (x < 0) y = y.neg();
        return if (complement) DD.of(1).add(y.neg()) else y;
    }
    if (a >= 6 and (!complement or x < 0)) return DD.of(if (complement) 2 else std.math.copysign(@as(f64, 1), x));
    if (a >= 28) return DD.of(0);
    return fromTail(x, complement, tailValue(a, quick and a < 10));
}

// Round log2((1+a)/(1-a)) using the normalized significand and sqrt(2).
fn logIndex(a: f64) i32 {
    const ratio = ar.bits((1 + a) / (1 - a));
    const k = @as(i32, @intCast(ratio >> 52)) - 1023;
    return k + @as(i32, @intFromBool((ratio & 0xfffffffffffff) >= 0x6a09e667f3bcd));
}

fn atanhCore(x: f64, comptime quick: bool) DD {
    const a = @abs(x);
    if (x != x) return DD.of(x + x);
    if (a > 1) return DD.of(ar.nan);
    if (a == 1) return DD.of(std.math.copysign(ar.inf, x));
    if (a < 0x1p-27) return DD.of(x);

    // (1+a)/(1-a) = 2^k (1+s)/(1-s), |s| <= 3-2*sqrt(2).
    var s = DD.of(a);
    var k: i32 = 0;
    if (a > 0.17) {
        k = logIndex(a);
        const p = DD.sum(1, a);
        const q = DD.sum(1, -a).scale(ar.powerOfTwo(k));
        s = p.add(q.neg()).div(p.add(q));
    }
    const p = poly(s.mul(s), &t.erf_atanh_coeff, if (quick) 13 else 20, if (quick) 3 else 10);
    const y = s.mul(p).add(t.erf_ln2.scale(0.5 * @as(f64, @floatFromInt(k))));
    return if (x < 0) y.neg() else y;
}

// Taylor expansion of erfc around midpoints within [1/8, 3).
fn window(x: f64, comptime complement: bool) DD {
    const a = @abs(x);
    const i: usize = @intFromFloat(a * 16);
    const d = a - (@as(f64, @floatFromInt(i)) + 0.5) * 0x1p-4;
    const w = &t.erf_windows[i - 2];
    const d2 = d * d;
    var even = w.high[10];
    var odd = w.high[11];
    inline for (0..5) |j| {
        even = even * d2 + w.high[8 - 2 * j];
        odd = odd * d2 + w.high[9 - 2 * j];
    }
    var p = DD.of(even + d * odd);
    inline for (0..5) |j| {
        const product = DD.prod(p.hi, d);
        const rem = (p.lo * d + product.lo) + w.low[4 - j].lo;
        p = DD.sum(w.low[4 - j].hi, product.hi);
        p.lo += rem;
    }
    return fromTail(x, complement, DD.fastSum(p.hi, p.lo));
}

fn doubt(y: DD) bool {
    if (y.lo == 0) return false;
    const u = ar.bits(y.hi);
    const adj = if ((y.hi > 0) == (y.lo > 0)) u + 1 else u - 1;
    return @abs(y.lo) >= 0.499 * @abs(ar.fromBits(adj) - y.hi);
}

fn rounded(x: f64, comptime complement: bool) f64 {
    const a = @abs(x);
    const y = if (a >= 0.125 and a < 3) window(x, complement) else core(x, complement, true);
    return if (doubt(y)) core(x, complement, false).hi else y.hi;
}

pub fn erf(x: f64) f64 {
    return rounded(x, false);
}
pub fn erfc(x: f64) f64 {
    return rounded(x, true);
}

pub fn atanh(x: f64) f64 {
    const a = @abs(x);
    var y: DD = undefined;
    if (a >= 0.125 and a < 0.984375) {
        // Pick c in the binade of 1-a, making a-c exact and bounding the
        // reduced argument (a-c)/(1-ac) by 1/32.
        const u = ar.bits(1 - a);
        const i = 1023 * 16 - 1 - (u >> 48);
        const c = 1 - ar.fromBits((u & 0xffff000000000000) | 0x0000800000000000);
        const product = DD.prod(a, c);
        var denominator = DD.sum(1, -product.hi);
        denominator.lo -= product.lo;
        const s = DD.of(a - c).div(denominator);
        const z = s.hi * s.hi;
        const correction = s.hi * z * plain(z, t.erf_atanh_coeff[1..7]);
        const base = t.erf_atanh_centers[i];
        const sum = DD.fastSum(base.hi, s.hi);
        y = DD.fastSum(sum.hi, (sum.lo + base.lo) + (s.lo + correction));
        if (x < 0) y = y.neg();
    } else y = atanhCore(x, true);
    return if (doubt(y)) atanhCore(x, false).hi else y.hi;
}

fn single(x: f32, comptime complement: bool) f32 {
    const a: f64 = @abs(x);
    var y: f64 = undefined;
    if (a < 1) {
        y = @as(f64, x) * plain(a * a, t.erf_coeff[0..17]);
        if (complement) y = 1 - y;
    } else if (a < 11) {
        if (a >= 4 and (!complement or x < 0)) return if (complement) 2 else if (x < 0) -1 else 1;
        const i = (ar.bits(a) >> 51) - 2 * 1023;
        const k: i32 = @intFromFloat(a * a / t.erf_ln2.hi + 0.5);
        const rem = @as(f64, @floatFromInt(k)) * t.erf_ln2.hi - a * a;
        const scaled = plain(a - tailCenter(i), t.erf_tail_coeff[i][0..21]);
        const tail = scaled * plain(rem, t.erf_exp_coeff[0..13]) * ar.powerOfTwo(-k);
        y = if (complement) (if (x < 0) 2 - tail else tail) else std.math.copysign(1 - tail, @as(f64, x));
    } else return core(x, complement, false).toFloat();
    const err = y * 0x1p-41;
    const lo: f32 = @floatCast(y - err);
    const hi: f32 = @floatCast(y + err);
    return if (lo == hi) lo else core(x, complement, false).toFloat();
}

pub fn erff(x: f32) f32 {
    return if (x == 0) x else single(x, false);
}
pub fn erfcf(x: f32) f32 {
    return single(x, true);
}

pub fn atanhf(x: f32) f32 {
    const a: f64 = @abs(x);
    if (!(a < 1)) return atanhCore(x, false).toFloat();
    if (a < 0x1p-13) return x;
    var s = a;
    var k: i32 = 0;
    if (a > 0.17) {
        k = logIndex(a);
        const p = 1 + a;
        const q = (1 - a) * ar.powerOfTwo(k);
        s = (p - q) / (p + q);
    }
    const y = s * plain(s * s, t.erf_atanh_coeff[0..11]) + 0.5 * @as(f64, @floatFromInt(k)) * t.erf_ln2.hi;
    const err = y * 0x1p-44;
    const lo: f32 = @floatCast(y - err);
    const hi: f32 = @floatCast(y + err);
    return if (lo == hi) (if (x < 0) -lo else lo) else atanhCore(x, false).toFloat();
}
