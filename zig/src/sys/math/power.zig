// SPDX-License-Identifier: Apache-2.0
// Power and cube root from data/math/cpu/logexp.h.
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const exponential = @import("exponential.zig");
const logarithm = @import("logarithm.zig");

fn integer(x: logarithm.Parts, n: i32) DD {
    // Keep the significand normal until a single final subnormal rounding.
    var a = DD.of(x.m);
    var p = DD.of(1);
    var k = @abs(n);
    while (k != 0) {
        if (k & 1 != 0) p = p.mul(a);
        k >>= 1;
        if (k != 0) a = a.mul(a);
    }
    if (n < 0) p = DD.of(1).div(p);
    const j = @as(i32, @intCast(ar.bits(p.hi) >> 52)) - 1023;
    const f = ar.powerOfTwo(-j);
    return exponential.scale(DD.init(p.hi * f, p.lo * f), n * x.e + j);
}

fn positive(x: f64, y: f64) DD {
    if (x == 1 or @abs(y) < 0x1p-65) return DD.of(1);
    if (@abs(y) >= 0x1p63) return DD.of(if ((x > 1) == (y > 0)) ar.inf else 0);
    const parts = logarithm.parts(x);
    if (parts.m == 1) return exponential.precise(DD.prod(y, @floatFromInt(parts.e)), 0, .exp2);

    // Preserve exact ties by removing exact square roots before trying a
    // small integer power. A nontrivial odd significand to the 64th power
    // exceeds 54 bits.
    if (@abs(y) <= 64 and @trunc(32 * y) == 32 * y) {
        var p = parts;
        var n = y;
        while (@trunc(n) != n) {
            if (@rem(p.e, 2) != 0) {
                p.m *= 2;
                p.e -= 1;
            }
            const root = @sqrt(p.m);
            if (ar.fma(root, root, -p.m) != 0) break;
            p.m = root;
            p.e = @divExact(p.e, 2);
            n *= 2;
        }
        if (@trunc(n) == n and @abs(n) <= 64) return integer(p, @intFromFloat(n));
    }

    // A dyadic exponent close to a power of two can put the linear term at
    // a midpoint. Keep the quadratic correction by working near one.
    var p = parts;
    if (p.m > 1.5) {
        p.m *= 0.5;
        p.e += 1;
    }
    const e: f64 = @floatFromInt(p.e);
    const n = y * e;
    if (@abs(p.m - 1) < 0x1p-16 and @abs(n) < 1100 and @trunc(n) == n and ar.fma(y, e, -n) == 0)
        return exponential.precise(logarithm.small(p.m - 1).scale(y), @intFromFloat(n), .exp);
    return exponential.precise(logarithm.precise(x).scale(y), 0, .exp);
}

fn precise(x: f64, y: f64) DD {
    if (y == 0 or x == 1) return DD.of(1);
    if (x != x or y != y) return DD.of(ar.nan);
    if (y == 1) return DD.of(x);
    if (y == 2) return DD.of(x * x);
    if (y == 0.5 and x > 0) return DD.of(@sqrt(x));
    const a = @abs(x);
    const b = @abs(y);
    if (b == ar.inf) {
        if (a == 1) return DD.of(1);
        return DD.of(if ((a > 1) == (y > 0)) ar.inf else 0);
    }
    var odd = false;
    if (ar.bits(x) >> 63 != 0 and b < 0x1p53) {
        if (b != @trunc(b)) {
            if (a != 0 and a != ar.inf) return DD.of(ar.nan);
        } else odd = @as(u64, @intFromFloat(b)) & 1 != 0;
    }
    if (a == 0 or a == ar.inf) {
        const m: f64 = if ((a == 0) == (y > 0)) 0 else ar.inf;
        return DD.of(if (odd) -m else m);
    }
    const v = positive(a, y);
    return if (odd) v.neg() else v;
}

pub fn pow(x: f64, y: f64) f64 {
    if (x > 0 and x != 1 and x < ar.inf and @abs(y) <= 4096) {
        if (y == 0) return 1;
        if (y == 1) return x;
        if (y == 2) return x * x;
        if (y == 0.5) return @sqrt(x);
        if (y == -1) return 1 / x;
        const t = logarithm.compensated(logarithm.reduce(x)).scale(y);
        if (@abs(t.hi) < 700) {
            const v = exponential.compensated(exponential.reduce(t, .exp), .exp);
            // Error in log grows in proportion to the exponent.
            if (!v.nearMidpoint(0x1p-10 + @abs(y) * 0x1p-17)) return v.hi;
        }
    }
    return precise(x, y).hi;
}

pub fn powf(x: f32, y: f32) f32 {
    if (x > 0 and x < ar.inf and @abs(y) < ar.inf) {
        if (x == 1 or y == 0) return 1;
        if (y == 1) return x;
        if (y == 2) return x * x;
        if (y == 0.5) return @floatCast(@sqrt(@as(f64, x)));
        const z = exponential.short(logarithm.short(x) * @as(f64, y), .exp);
        if (!exponential.nearMidpoint(z)) return @floatCast(z);
    }
    return precise(x, y).toFloat();
}

fn cubeRoot(x: f64) DD {
    if (x == 0 or !(@abs(x) < ar.inf)) return DD.of(x);
    const p = logarithm.parts(@abs(x));
    const e = @divFloor(p.e, 3);
    const m = p.m * ar.powerOfTwo(p.e - 3 * e);
    // Chord on [1,8], followed by three cubic iterations and a compensated
    // Newton correction using both parts of y^2.
    var y = 1 + (m - 1) / 7;
    for (0..3) |_| {
        const t = y * y * y;
        y += y * (m - t) / (2 * t + m);
    }
    const sq = DD.prod(y, y);
    const r = ar.fma(-y, sq.hi, m) - y * sq.lo;
    const v = exponential.scale(DD.fastSum(y, r / (3 * sq.hi)), e);
    return if (x < 0) v.neg() else v;
}

pub fn cbrt(x: f64) f64 {
    return cubeRoot(x).hi;
}
pub fn cbrtf(x: f32) f32 {
    return cubeRoot(x).toFloat();
}
