// SPDX-License-Identifier: Apache-2.0
// Logarithmic reduction and rounding from data/math/cpu/logexp.h.
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const fma = ar.fma;
const t = @import("tables.zig");
const exponential = @import("exponential.zig");

pub const Base = enum { natural, two, ten };

pub const Parts = struct { m: f64, e: i32 };

pub fn parts(x: f64) Parts {
    const subnormal = x < 0x1p-1022;
    const u = ar.bits(if (subnormal) x * 0x1p54 else x);
    const e = @as(i32, @intCast(u >> 52)) - 1023;
    return .{
        .m = ar.fromBits((u & 0xfffffffffffff) | 0x3ff0000000000000),
        .e = if (subnormal) e - 54 else e,
    };
}

pub const Reduction = struct {
    r: f64,
    offset: DD,
    e: f64,
};

// A nine-bit reciprocal ensures m*c/256-1 is exact and below 2^-7 in magnitude.
pub fn reduce(x: f64) Reduction {
    const p = parts(x);
    const mantissa = ar.bits(p.m) & 0xfffffffffffff;
    const i: usize = @intCast((mantissa + (1 << 44)) >> 45);
    const a = t.log_anchor[i];
    return .{ .r = fma(p.m, a.inv, -1), .offset = a.offset, .e = @floatFromInt(p.e + @as(i32, @intFromBool(i >= 64))) };
}

// Keep the linear term separate. Forming 1+x first loses tiny inputs.
pub fn small(r: f64) DD {
    var p = fma(r, 1.0 / 15.0, -1.0 / 14.0);
    p = fma(r, p, 1.0 / 13.0);
    p = fma(r, p, -1.0 / 12.0);
    p = fma(r, p, 1.0 / 11.0);
    p = fma(r, p, -1.0 / 10.0);
    p = fma(r, p, 1.0 / 9.0);
    p = fma(r, p, -1.0 / 8.0);
    var q = DD.of(p);
    inline for (0..5) |i| q = t.log_series[4 - i].add(q.scale(r));
    q = DD.of(-0.5).add(q.scale(r));
    return exponential.addSmall(r, DD.prod(r, r).mul(q));
}

pub fn precise(x: f64) DD {
    const z = reduce(x);
    return t.log_ln2.scale(z.e).add(z.offset).add(small(z.r));
}

fn convert(v: DD, comptime base: Base) DD {
    return switch (base) {
        .natural => v,
        .two => v.mul(t.log_inv_ln2),
        .ten => v.mul(t.log_inv_ln10),
    };
}

fn withBase(x: f64, comptime base: Base) DD {
    if (x == 0) return DD.of(-ar.inf);
    if (!(x > 0)) return DD.of(ar.nan);
    if (x == ar.inf or x == 1) return DD.of(if (x == 1) 0 else x);
    return convert(precise(x), base);
}

fn log1pPrecise(x: f64) DD {
    if (x == -1) return DD.of(-ar.inf);
    if (!(x > -1)) return DD.of(ar.nan);
    if (x == ar.inf or x == 0) return DD.of(x);
    if (@abs(x) < 0x1p-7) return small(x);
    const u = DD.sum(x, 1);
    const v = precise(u.hi);
    return DD.fastSum(v.hi, v.lo + u.lo / u.hi);
}

pub fn compensated(z: Reduction) DD {
    // Keep the square exact, so polynomial errors are multiplied by r^3.
    const r = z.r;
    var p = fma(r, -1.0 / 10.0, 1.0 / 9.0);
    p = fma(r, p, -1.0 / 8.0);
    p = fma(r, p, 1.0 / 7.0);
    p = fma(r, p, -1.0 / 6.0);
    p = fma(r, p, 1.0 / 5.0);
    p = fma(r, p, -1.0 / 4.0);
    p = fma(r, p, 1.0 / 3.0);
    const a = DD.prod(z.e, t.log_ln2.hi);
    const b = DD.sum(a.hi, z.offset.hi);
    const c = DD.sum(b.hi, r);
    const q = DD.prod(-0.5 * r, r);
    const d = DD.fastSum(c.hi, q.hi);
    var l = fma(z.e, t.log_ln2.lo, a.lo) + (z.offset.lo + b.lo);
    l += c.lo + (q.lo + d.lo);
    return DD.fastSum(d.hi, fma(r * r * r, p, l));
}

pub fn binary64(x: f64, comptime base: Base) f64 {
    if (x > 0 and x != 1 and x < ar.inf) {
        const v = convert(compensated(reduce(x)), base);
        if (!v.nearMidpoint(0x1p-9)) return v.hi;
    }
    return withBase(x, base).hi;
}

pub fn log1p(x: f64) f64 {
    if (@abs(x) < 0x1p-54) return x;
    if (x > -1 and x < ar.inf) {
        var z = Reduction{ .r = x, .offset = DD.of(0), .e = 0 };
        var correction: f64 = 0;
        if (@abs(x) >= 0x1p-7) {
            const u = DD.sum(1, x);
            z = reduce(u.hi);
            correction = u.lo / u.hi;
        }
        const a = compensated(z);
        const v = DD.fastSum(a.hi, a.lo + correction);
        if (!v.nearMidpoint(0x1p-9)) return v.hi;
    }
    return log1pPrecise(x).hi;
}

pub fn short(x: f64) f64 {
    const z = reduce(x);
    const r = z.r;
    var p = fma(r, 1.0 / 7.0, -1.0 / 6.0);
    p = fma(r, p, 1.0 / 5.0);
    p = fma(r, p, -1.0 / 4.0);
    p = fma(r, p, 1.0 / 3.0);
    p = fma(r, p, -0.5);
    const base = fma(z.e, t.log_ln2.hi, z.offset.hi);
    return base + fma(r * r, p, r);
}

pub fn binary32(x: f32, comptime base: Base) f32 {
    if (!(x > 0 and x < ar.inf)) return @floatCast(withBase(x, base).hi);
    var v = short(x);
    if (base == .two) v *= t.log_inv_ln2.hi;
    if (base == .ten) v *= t.log_inv_ln10.hi;
    if (exponential.nearMidpoint(v)) return withBase(x, base).toFloat();
    return @floatCast(v);
}

pub fn log1pf(x: f32) f32 {
    if (@abs(x) < 0x1p-25) return x;
    if (x > -1 and x < ar.inf) {
        const v = short(1.0 + @as(f64, x));
        if (!exponential.nearMidpoint(v)) return @floatCast(v);
    }
    return log1pPrecise(x).toFloat();
}
