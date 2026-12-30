// SPDX-License-Identifier: Apache-2.0
// Quadrant folding and compensated inverse angles from data/math/cpu/inverse.h.
const std = @import("std");
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const fma = ar.fma;
const t = @import("tables.zig");
const pi: f64 = 0x1.921fb54442d18p+1;
const half_pi: f64 = pi * 0.5;
const Kind = enum { atan, asin, acos };

inline fn copySign(x: f64, sign: f64) f64 {
    return std.math.copysign(x, sign);
}

inline fn angleRow(y: f64, x: f64) usize {
    return 2 * @as(usize, @intFromBool(y > @abs(x))) + @as(usize, @intFromBool(x < 0));
}
inline fn angleIndex(a: f64, b: f64) usize {
    return @intFromFloat(ar.nearest(16 * (a / b)));
}
inline fn ambiguous(angle: f64) bool {
    return angle < 0x1p-126 or ar.nearFloatMidpoint(angle, 256);
}

// In the folded octant atan(a/b) = atan(s) + atan((a-s*b)/(b+s*a)).
// The table includes the quadrant offset. Rows 1 and 2 subtract the residual.
fn preciseAngle(a: f64, b: f64, row: usize, k: usize, correction: f64) DD {
    const s = @as(f64, @floatFromInt(k)) * 0x1p-4;
    const num = DD.of(a).add(DD.prod(-s, b));
    const den = DD.of(b).add(DD.prod(s, a));
    var v = num.div(den);
    if (row == 1 or row == 2) v = v.neg();
    const z = v.mul(v);
    var p = t.atan_coeff[10];
    var i: usize = 10;
    while (i > 0) {
        i -= 1;
        p = t.atan_coeff[i].add(z.mul(p));
    }
    const r = v.add(z.mul(v).mul(p));
    return t.quadrant[row][k].add(r.add(DD.of(correction)));
}

fn smallAngle(a: f64, b: f64, row: usize, k: usize) f64 {
    const s = @as(f64, @floatFromInt(k)) * 0x1p-4;
    const v = fma(-s, b, a) / fma(s, a, b);
    const z = v * v;
    var p = fma(z, 1.0 / 9.0, -1.0 / 7.0);
    p = fma(z, p, 1.0 / 5.0);
    p = fma(z, p, -1.0 / 3.0);
    const r = fma(z * v, p, v);
    return t.quadrant[row][k].hi + (if (row == 1 or row == 2) -r else r);
}

// Only extremely rare midpoint ties need the four-component series.
const AngleSum = struct {
    v: [4]f64 = @splat(0),

    fn accumulate(self: *AngleSum, first: usize, input: f64) void {
        var x = input;
        for (first..4) |i| {
            const s = DD.sum(self.v[i], x);
            self.v[i] = s.hi;
            x = s.lo;
        }
    }

    fn step(self: AngleSum, m: DD, n: f64) AngleSum {
        var z = AngleSum{};
        for (self.v) |value| {
            const p = DD.prod(value, m.hi);
            const q = DD.prod(value, m.lo);
            z.accumulate(0, p.hi);
            z.accumulate(1, p.lo);
            z.accumulate(1, q.hi);
            z.accumulate(2, q.lo);
        }
        for (0..4) |i| {
            const v = z.v[i];
            z.v[i] = v / n;
            z.accumulate(i + 1, fma(-z.v[i], n, v));
        }
        return z;
    }
};

// Determine the side of the midpoint from y*cos(m)-x*sin(m) for atan,
// y-sin(m) for asin, and cos(m)-x for acos. At |m| <= pi the remaining
// terms after degree 72 have magnitude below 2^-228.
fn angleTie(angle: DD, a: f64, b: f64, row: usize, comptime kind: Kind) f64 {
    const u = ar.bits(angle.hi);
    const other = ar.fromBits(if (angle.lo > 0) u + 1 else u - 1);
    const low = if (angle.lo > 0) angle.hi else other;
    const high = if (angle.lo > 0) other else angle.hi;
    const mid = DD.init(low, (high - low) * 0.5);
    var x = if (row >= 2) a else b;
    const y = if (row >= 2) b else a;
    if (row & 1 != 0) x = -x;
    const c: f64 = switch (kind) {
        .atan => y,
        .acos => 1,
        .asin => 0,
    };
    const s: f64 = switch (kind) {
        .atan => -x,
        .asin => -1,
        .acos => 0,
    };
    const coeff = [4]f64{ c, s, -c, -s };
    var result = AngleSum{};
    var n: usize = 72;
    while (n != 0) : (n -= 1) {
        result.accumulate(0, coeff[n & 3]);
        result = result.step(mid, @floatFromInt(n));
    }
    result.accumulate(0, if (kind == .asin) y else c);
    if (kind == .acos) result.accumulate(0, -x);
    const v = result.v;
    return if (v[0] + v[1] + v[2] + v[3] > 0) high else low;
}

fn angle64(a: f64, b: f64, row: usize, correction: f64, comptime kind: Kind) f64 {
    const k = angleIndex(a, b);
    const s = @as(f64, @floatFromInt(k)) * 0x1p-4;
    const num = fma(-s, b, a);
    const den = fma(s, a, b);
    const dl = fma(s, a, b - den);
    var v = num / den;
    const residual = fma(-v, den, num) - v * dl;
    const z = v * v;
    var p = fma(z, 1.0 / 13.0, -1.0 / 11.0);
    p = fma(z, p, 1.0 / 9.0);
    p = fma(z, p, -1.0 / 7.0);
    p = fma(z, p, 1.0 / 5.0);
    p = fma(z, p, -1.0 / 3.0);
    var tail = fma(z * v, p, residual / (den * (1 + z)));
    if (row == 1 or row == 2) {
        v = -v;
        tail = -tail;
    }
    const center = t.quadrant[row][k];
    const sum = DD.fastSum(center.hi, v);
    const lo = sum.lo + ((center.lo + correction) + tail);
    var result = DD.fastSum(sum.hi, lo);
    if (result.hi + 1.015625 * result.lo == result.hi) return result.hi;
    result = preciseAngle(a, b, row, k, correction);
    if (result.hi + 0x1.00000000004p+0 * result.lo != result.hi)
        return angleTie(result, a, b, row, kind);
    return result.hi;
}

// atan(q) is strictly smaller than q at a positive subnormal midpoint.
fn tinyRatio(a: f64, b: f64, row: usize) f64 {
    if (row != 0) return t.quadrant[row][0].hi;
    var q = a / b;
    if (q > 0 and q <= 0x1p-1022) {
        const scaled = a * 0x1p100;
        const r = scaled / b;
        if (q * 0x1p100 - r == 0x1p-975 and fma(-r, b, scaled) == 0)
            q = ar.fromBits(ar.bits(q) - 1);
    }
    return q;
}

pub fn atan2(y: f64, x: f64) f64 {
    const ay = @abs(y);
    const ax = @abs(x);
    if (x != x or y != y) return ar.nan;
    if (ay == 0) return if (ar.bits(x) >> 63 != 0) copySign(pi, y) else y;
    if (ax == 0 or (ay == ar.inf and ax != ar.inf)) return copySign(half_pi, y);
    if (ax == ar.inf) {
        const v: f64 = if (ay == ar.inf)
            (if (x < 0) 0x1.2d97c7f3321d2p+1 else pi * 0.25)
        else
            (if (x < 0) pi else 0);
        return copySign(v, y);
    }
    const row = angleRow(ay, x);
    var a = if (row >= 2) ax else ay;
    var b = if (row >= 2) ay else ax;
    if (b < 0x1p-500) {
        a *= 0x1p600;
        b *= 0x1p600;
    } else if (b > 0x1p500) {
        if (a < b * 0x1p-60) return copySign(tinyRatio(a, b, row), y);
        a *= 0x1p-600;
        b *= 0x1p-600;
    }
    if (a < b * 0x1p-60) return copySign(tinyRatio(a, b, row), y);
    return copySign(angle64(a, b, row, 0, .atan), y);
}

pub fn atan2f(y: f32, x: f32) f32 {
    const ay: f64 = @abs(y);
    const ax: f64 = @abs(x);
    if (ay == 0 or ax == 0 or !(ay < ar.inf and ax < ar.inf)) return @floatCast(atan2(y, x));
    const row = angleRow(ay, x);
    const a = if (row >= 2) ax else ay;
    const b = if (row >= 2) ay else ax;
    const k = angleIndex(a, b);
    var angle = smallAngle(a, b, row, k);
    if (ambiguous(angle)) angle = preciseAngle(a, b, row, k, 0).toFloat();
    return @floatCast(copySign(angle, y));
}

pub fn atan(x: f64) f64 {
    return if (@abs(x) < 0x1p-27) x else atan2(x, 1);
}
pub fn atanf(x: f32) f32 {
    return if (@abs(x) < 0x1p-13) x else atan2f(x, 1);
}

// Recover the low part of sqrt(1-x*x) from the unit-circle equation.
fn rootCorrection(x: f64, z: f64, s: f64) f64 {
    const u = 1 - z;
    const zl = fma(-x, x, u) + ((1 - u) - z);
    return x * ((fma(-s, s, z) + zl) / (2 * s));
}

fn chord64(x: f64, comptime cosine: bool) f64 {
    const a = @abs(x);
    if (!(a <= 1)) return ar.nan;
    if (a == 1) return if (cosine) (if (x < 0) pi else 0) else copySign(half_pi, x);
    if (!cosine and a < 0x1p-27) return x;
    if (cosine and a < 0x1p-58) return half_pi;
    const z = fma(-a, a, 1);
    const s = @sqrt(z);
    const corr = rootCorrection(a, z, s);
    const row = if (cosine) angleRow(s, x) else angleRow(a, s);
    const delta = if (cosine) copySign(1, x) * corr else -corr;
    const angle = angle64(@min(a, s), @max(a, s), row, delta, if (cosine) .acos else .asin);
    return if (cosine) angle else copySign(angle, x);
}

fn chordPoly(z: f64) f64 {
    const p = t.chord_fast;
    const z2 = z * z;
    const z4 = z2 * z2;
    const a = fma(z2, fma(z, p[3], p[2]), fma(z, p[1], p[0]));
    const b = fma(z2, fma(z, p[7], p[6]), fma(z, p[5], p[4]));
    const c = fma(z2, fma(z, p[11], p[10]), fma(z, p[9], p[8]));
    return fma(z4, fma(z4, c, b), a);
}

fn chord32(x: f32, comptime cosine: bool) f32 {
    const a: f64 = @abs(x);
    if (!(a < 1) or a == 0) return @floatCast(chord64(x, cosine));
    // acos(a) = 2 asin(sqrt((1-a)/2)) above one half.
    const reflect = a > 0.5;
    var z = if (reflect) (1 - a) * 0.5 else a * a;
    const r = (if (reflect) @sqrt(z) else a) * chordPoly(z);
    var angle = if (cosine)
        (if (reflect) (if (x < 0) pi - 2 * r else 2 * r) else half_pi - copySign(r, x))
    else
        (if (reflect) half_pi - 2 * r else r);
    if (ambiguous(angle)) {
        z = fma(-a, a, 1);
        const s = @sqrt(z);
        const row = if (cosine) angleRow(s, x) else angleRow(a, s);
        const u = @min(a, s);
        const v = @max(a, s);
        const corr = rootCorrection(a, z, s);
        const delta = if (cosine) copySign(1, x) * corr else -corr;
        angle = preciseAngle(u, v, row, angleIndex(u, v), delta).toFloat();
    }
    return @floatCast(if (cosine) angle else copySign(angle, x));
}

pub fn asin(x: f64) f64 {
    return chord64(x, false);
}
pub fn acos(x: f64) f64 {
    return chord64(x, true);
}
pub fn asinf(x: f32) f32 {
    return chord32(x, false);
}
pub fn acosf(x: f32) f32 {
    return chord32(x, true);
}
