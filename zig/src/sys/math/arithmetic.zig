// SPDX-License-Identifier: Apache-2.0
// Strict binary64 arithmetic shared by the native CPU kernels. Match
// data/math/cpu/base.h down to the explicit rounding points.
const std = @import("std");

pub const inf = std.math.inf(f64);
pub const nan = std.math.nan(f64);
pub const bits = @import("../types.zig").f64ToU64;
pub const fromBits = @import("../types.zig").u64ToF64;

pub inline fn fma(a: f64, b: f64, c: f64) f64 {
    return @mulAdd(f64, a, b, c);
}

// Only for bounded reduction indices. Round to nearest, ties to even.
pub inline fn nearest(x: f64) f64 {
    const bias = std.math.copysign(@as(f64, 0x1p52), x);
    return (x + bias) - bias;
}

pub inline fn powerOfTwo(e: i32) f64 {
    return fromBits(@as(u64, @intCast(e + 1023)) << 52);
}

pub fn ldexp(input: f64, exponent: i32) f64 {
    var x = input;
    var e = exponent;
    if (e > 1023) {
        x *= 0x1p1023;
        e -= 1023;
        if (e > 1023) {
            x *= 0x1p1023;
            e = @min(e - 1023, 1023);
        }
    } else if (e < -1022) {
        // Keep the intermediate normal until the final subnormal rounding.
        x *= 0x1p-969;
        e += 969;
        if (e < -1022) {
            x *= 0x1p-969;
            e = @max(e + 969, -1022);
        }
    }
    return x * powerOfTwo(e);
}

// A binary32 midpoint has the low 29 significand bits 100...0.
pub inline fn nearFloatMidpoint(x: f64, comptime margin: u32) bool {
    const low = bits(x) & 0x1fffffff;
    return low -% (0x10000000 - margin) <= 2 * margin;
}

pub const DD = struct {
    hi: f64,
    lo: f64,

    pub inline fn init(hi: f64, lo: f64) DD {
        return .{ .hi = hi, .lo = lo };
    }

    pub inline fn of(x: f64) DD {
        return init(x, 0);
    }

    pub inline fn neg(a: DD) DD {
        return init(-a.hi, -a.lo);
    }

    // Error-free addition. The shorter form requires |a| >= |b|.
    pub inline fn sum(a: f64, b: f64) DD {
        const s = a + b;
        const v = s - a;
        return init(s, (a - (s - v)) + (b - v));
    }

    pub inline fn fastSum(a: f64, b: f64) DD {
        const s = a + b;
        return init(s, b - (s - a));
    }

    pub inline fn prod(a: f64, b: f64) DD {
        const p = a * b;
        return init(p, fma(a, b, -p));
    }

    pub inline fn add(a: DD, b: DD) DD {
        const h = sum(a.hi, b.hi);
        const l = sum(a.lo, b.lo);
        const t = fastSum(h.hi, h.lo + l.hi);
        return fastSum(t.hi, t.lo + l.lo);
    }

    pub inline fn mul(a: DD, b: DD) DD {
        const p = prod(a.hi, b.hi);
        return fastSum(p.hi, p.lo + (a.hi * b.lo + a.lo * b.hi));
    }

    pub inline fn scale(a: DD, b: f64) DD {
        const p = prod(a.hi, b);
        return fastSum(p.hi, fma(a.lo, b, p.lo));
    }

    pub inline fn div(a: DD, b: DD) DD {
        const q = a.hi / b.hi;
        const r = fma(-q, b.hi, a.hi) + fma(-q, b.lo, a.lo);
        return fastSum(q, r / b.hi);
    }

    pub inline fn nearMidpoint(v: DD, guard: f64) bool {
        // At powers of two the two adjacent spacings can differ.
        const a = @abs(v.hi);
        const u = bits(a);
        const gap = if ((v.lo > 0) == (v.hi > 0)) fromBits(u + 1) - a else a - fromBits(u -% 1);
        return @abs(v.lo) >= (0.5 - guard) * gap;
    }

    pub inline fn toFloat(a: DD) f32 {
        // Round to odd before narrowing. A high component that lands on a
        // binary32 midpoint must retain the direction of its residual.
        var u = bits(a.hi);
        if (a.lo != 0 and (u & 1) == 0 and a.hi != 0 and @abs(a.hi) < inf) {
            u = if ((a.hi > 0) == (a.lo > 0)) u + 1 else u - 1;
        }
        return @floatCast(fromBits(u));
    }
};
