// SPDX-License-Identifier: Apache-2.0
// Hyperbolic kernels from data/math/cpu/hyperbolic.h.
const std = @import("std");
const ar = @import("arithmetic.zig");
const DD = ar.DD;
const exponential = @import("exponential.zig");
const knots = @import("tables.zig").hyper_knots;

pub const Kind = enum { sinh, cosh, tanh };

fn precise(x: f64, comptime kind: Kind) DD {
    if (kind == .tanh) {
        if (x >= 20) return DD.of(1);
        const t = exponential.precise(DD.of(2 * x), 0, .expm1);
        return t.div(DD.of(2).add(t));
    }
    if (x < 0.5) {
        const t = exponential.precise(DD.of(x), 0, .expm1);
        const h = t.scale(0.5).div(DD.of(1).add(t));
        return if (kind == .sinh) t.scale(0.5).add(h) else DD.of(1).add(h.mul(t));
    }
    const a = exponential.precise(DD.of(x), -1, .exp);
    if (x >= 40) return a;
    const b = exponential.precise(DD.of(-x), -1, .exp);
    return a.add(if (kind == .sinh) b.neg() else b);
}

// Visible wavelengths and hair evaluate the same short interval often.
// Rotate by |h| <= 1/32 about the nearest knot.
fn local(x: f64, comptime kind: Kind) DD {
    const k = ar.nearest(x * 16);
    const i: usize = @intFromFloat(k);
    const h = x - k * 0x1p-4;
    const z = h * h;
    const ds = (h * z) * (1.0 / 6.0 + z * (1.0 / 120.0 + z * (1.0 / 5040.0 + z * (1.0 / 362880.0 + z / 39916800))));
    const dc = z * (0.5 + z * (1.0 / 24.0 + z * (1.0 / 720.0 + z * (1.0 / 40320.0 + z / 3628800))));
    const a = knots[i][@backingInt(kind)];
    const b = knots[i][1 - @backingInt(kind)];
    const d = DD.prod(b.hi, h);
    const v = DD.sum(a.hi, d.hi);
    const e = (a.lo + d.lo) + (b.lo * h + (b.hi * ds + a.hi * dc));
    return DD.fastSum(v.hi, v.lo + e);
}

pub fn binary64(x: f64, comptime kind: Kind) f64 {
    const a = @abs(x);
    // At 2^-26 the positive x^4/24 breaks the tie at 1 + x^2/2.
    if (kind == .cosh and a <= 0x1p-26) return if (a == 0x1p-26) 0x1.0000000000001p+0 else 1;
    if (a < 0x1p-27) return x;
    var y: f64 = undefined;
    if (kind != .tanh and a <= 3) {
        const t = local(a, kind);
        y = if (t.nearMidpoint(0x1p-6)) precise(a, kind).hi else t.hi;
    } else y = precise(a, kind).hi;
    return if (kind == .cosh) y else std.math.copysign(y, x);
}

pub fn binary32(x: f32, comptime kind: Kind) f32 {
    const a: f64 = @abs(x);
    if (a < 0x1p-13) return if (kind == .cosh) 1 else x;
    if (a != a) return x;
    if (kind == .tanh and a >= 10) return if (x < 0) -1 else 1;
    var y: f64 = undefined;
    if (kind != .tanh and a <= 3) {
        const k = ar.nearest(a * 16);
        const i: usize = @intFromFloat(k);
        const h = a - k * 0x1p-4;
        const z = h * h;
        const s = knots[i][@backingInt(kind)].hi;
        const c = knots[i][1 - @backingInt(kind)].hi;
        const ds = h + (h * z) * (1.0 / 6.0 + z * (1.0 / 120.0 + z / 5040));
        const dc = z * (0.5 + z * (1.0 / 24.0 + z * (1.0 / 720.0 + z / 40320)));
        y = s + (c * ds + s * dc);
    } else if (kind == .tanh) {
        const t = exponential.binary64(2 * a, .expm1);
        y = t / (t + 2);
    } else if (a > 90) {
        y = ar.inf;
    } else {
        const e = exponential.binary64(a, .exp);
        y = 0.5 * e + (if (kind == .sinh) -0.5 else 0.5) / e;
    }
    const f: f32 = if (ar.nearFloatMidpoint(y, 64)) precise(a, kind).toFloat() else @floatCast(y);
    return if (kind != .cosh and x < 0) -f else f;
}
