// SPDX-License-Identifier: Apache-2.0
// Exponential reduction and rounding from data/math/cpu/logexp.h.
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const fma = ar.fma;
const t = @import("tables.zig");

pub const Kind = enum { exp, exp2, expm1 };

// Scale a normalized pair by 2^e. At subnormal spacing, round once and
// let the low component decide which side of a midpoint to select.
pub fn scale(input: DD, exponent: i32) DD {
    var a = input;
    var e = exponent;
    if (e <= -1022 or e >= 1024) {
        const n = @as(i32, @intCast(ar.bits(a.hi) >> 52)) - 1023;
        const f = ar.powerOfTwo(-n);
        a = DD.init(a.hi * f, a.lo * f);
        e += n;
        if (e > 1023) return DD.of(ar.inf);
        if (e < -1075) return DD.of(0);
        if (e < -1022) {
            const v = a.hi * ar.powerOfTwo(1074 + e);
            var q = ar.nearest(v);
            if (v - q == 0.5 and a.lo > 0) q += 1;
            if (v - q == -0.5 and a.lo < 0) q -= 1;
            return DD.of(ar.fromBits(@intFromFloat(q)));
        }
    }
    const f = ar.powerOfTwo(e);
    return DD.init(a.hi * f, a.lo * f);
}

// Round the small addend to odd before adding it. This keeps the cubic
// term of expm1(2^-52) available to break a tie at half an ulp.
pub inline fn addSmall(x: f64, delta: DD) DD {
    var bits = ar.bits(delta.hi);
    if (delta.lo != 0 and (bits & 1) == 0) {
        bits = if ((delta.hi > 0) == (delta.lo > 0)) bits +% 1 else bits -% 1;
    }
    const h = x + ar.fromBits(bits);
    return DD.init(h, (x - h + delta.hi) + delta.lo);
}

fn small(r: DD) DD {
    const x = r.hi;
    var p = fma(x, 1.0 / 3628800.0, 1.0 / 362880.0);
    p = fma(x, p, 1.0 / 40320.0);
    p = fma(x, p, 1.0 / 5040.0);
    var q = DD.of(p);
    inline for (0..4) |i| q = t.exp_series[3 - i].add(q.scale(x));
    q = DD.of(0.5).add(q.scale(x));
    const v = DD.prod(x, x).mul(q);
    const lo = fma(1 + (x + v.hi), r.lo, v.lo);
    return addSmall(x, DD.sum(v.hi, lo));
}

pub const Reduction = struct {
    r: DD,
    i: usize,
    e: i32,
};

pub inline fn reduce(x: DD, comptime kind: Kind) Reduction {
    const k = ar.nearest(x.hi * (if (kind == .exp2) 128 else t.log_inv_ln2.hi * 128));
    // In the natural-base case the first remainder is exact on this grid.
    const r = if (kind == .exp2)
        DD.init(x.hi - k / 128, x.lo).mul(t.log_ln2)
    else
        DD.sum(fma(-k, t.log_ln2.hi / 128, x.hi), fma(-k, t.log_ln2.lo / 128, x.lo));
    const n: i32 = @intFromFloat(k);
    return .{ .r = r, .i = @intCast(n & 127), .e = @divFloor(n, 128) };
}

// Applying the scale before rounding permits sinh and cosh to use
// exp(|x|)/2 all the way to their true overflow threshold.
pub fn precise(x: DD, exponent: i32, comptime kind: Kind) DD {
    if (x.hi != x.hi) return DD.of(x.hi);
    if (kind == .expm1 and x.hi == 0 and x.lo == 0) return x;
    if (x.hi > (if (kind == .exp2) 1028 else 714)) return DD.of(ar.inf);
    if (x.hi < (if (kind == .exp2) -1080 else -750)) return DD.of(if (kind == .expm1) -1 else 0);
    const z = reduce(x, kind);
    const tail = small(z.r);
    if (kind == .expm1 and z.i == 0 and z.e == 0) return tail;
    const a = t.exp_anchor[z.i];
    const value = if (z.i == 0) addSmall(1, tail) else a.add(a.mul(tail));
    const y = scale(value, exponent + z.e);
    return if (kind == .expm1 and y.hi < ar.inf) y.add(DD.of(-1)) else y;
}

pub fn compensated(z: Reduction, comptime kind: Kind) DD {
    // Taylor remainder below 2^-82 on the reduced interval.
    const r = z.r.hi;
    var p = fma(r, 1.0 / 5040.0, 1.0 / 720.0);
    p = fma(r, p, 1.0 / 120.0);
    p = fma(r, p, 1.0 / 24.0);
    p = fma(r, p, 1.0 / 6.0);
    p = fma(r, p, 0.5);
    var w = r * r * p;
    w = fma(1 + (r + w), z.r.lo, w);
    if (kind == .expm1 and z.i == 0 and z.e == 0) return DD.fastSum(r, w);
    const a = t.exp_anchor[z.i];
    const b = DD.prod(a.hi, r);
    const c = DD.fastSum(a.hi, b.hi);
    const l = fma(a.lo, r, (a.lo + b.lo) + c.lo);
    const u = DD.fastSum(c.hi, fma(a.hi, w, l));
    const factor = ar.powerOfTwo(z.e);
    if (kind == .expm1) {
        const v = DD.sum(u.hi * factor, -1);
        return DD.fastSum(v.hi, v.lo + u.lo * factor);
    }
    return DD.init(u.hi * factor, u.lo * factor);
}

pub fn binary64(x: f64, comptime kind: Kind) f64 {
    if (@abs(x) < 0x1p-54) return if (kind == .expm1) x else 1;
    if (kind == .expm1 and x < -38) return -1;
    if (@abs(x) <= (if (kind == .exp2) 1024 else 710)) {
        const z = reduce(DD.of(x), kind);
        if (z.e > -1022 and z.e < 1024) {
            const v = compensated(z, kind);
            const guard: f64 = if (kind == .expm1 and @abs(x) < 0.25) 0x1p-5 else 0x1p-10;
            if (!v.nearMidpoint(guard)) return v.hi;
        }
    }
    return precise(DD.of(x), 0, kind).hi;
}

pub fn short(x: f64, comptime kind: Kind) f64 {
    if (x > 160) return ar.inf;
    if (x < -160) return if (kind == .expm1) -1 else 0;
    const k = ar.nearest(x * (if (kind == .exp2) 128 else t.log_inv_ln2.hi * 128));
    const r = if (kind == .exp2) (x - k / 128) * t.log_ln2.hi else fma(-k, t.log_ln2.hi / 128, x) - k * (t.log_ln2.lo / 128);
    var p = fma(r, 1.0 / 120.0, 1.0 / 24.0);
    p = fma(r, p, 1.0 / 6.0);
    p = fma(r, p, 0.5);
    const tail = fma(r * r, p, r);
    const n: i32 = @intFromFloat(k);
    const a = ar.powerOfTwo(@divFloor(n, 128)) * t.exp_anchor[@intCast(n & 127)].hi;
    return fma(a, tail, if (kind == .expm1) a - 1 else a);
}

// Translate subnormal binary32 values to the first normal binade before
// inspecting the midpoint. Its ulp is also 2^-149.
pub inline fn nearMidpoint(v: f64) bool {
    const x = @abs(v);
    return ar.nearFloatMidpoint(if (x < 0x1p-126) x + 0x1p-126 else x, 16384);
}

pub fn binary32(x: f32, comptime kind: Kind) f32 {
    if (x != x) return x;
    if (@abs(x) < 0x1p-25) return if (kind == .expm1) x else 1;
    const y = short(x, kind);
    if (nearMidpoint(y)) return precise(DD.of(x), 0, kind).toFloat();
    return @floatCast(y);
}
