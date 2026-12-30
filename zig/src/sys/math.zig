// SPDX-License-Identifier: Apache-2.0
// Native, freestanding IEEE-754 CPU math. Keep explicit rounding points
// and table reductions consistent with data/math/cpu.
const std = @import("std");
const types = @import("types.zig");
const trig = @import("math/trig.zig");
const inverse = @import("math/inverse.zig");
const exponential = @import("math/exponential.zig");
const logarithm = @import("math/logarithm.zig");
const power = @import("math/power.zig");
const errors = @import("math/errors.zig");
const hyperbolic = @import("math/hyperbolic.zig");

const Float = types.Float;
const Float4 = types.Float4;
const f32x4 = types.f32x4;

pub inline fn fabsf(x: f32) f32 {
    return @abs(x);
}
pub inline fn fabs(x: f64) f64 {
    return @abs(x);
}
pub inline fn sqrtf(x: f32) f32 {
    return @sqrt(x);
}
pub inline fn sqrt(x: f64) f64 {
    return @sqrt(x);
}
pub inline fn fmaf(a: f32, b: f32, c: f32) f32 {
    return @mulAdd(f32, a, b, c);
}
pub inline fn fma(a: f64, b: f64, c: f64) f64 {
    return @mulAdd(f64, a, b, c);
}
pub inline fn floorf(x: f32) f32 {
    return @floor(x);
}
pub inline fn floor(x: f64) f64 {
    return @floor(x);
}
pub inline fn ceilf(x: f32) f32 {
    return @ceil(x);
}
pub inline fn ceil(x: f64) f64 {
    return @ceil(x);
}
pub inline fn truncf(x: f32) f32 {
    return @trunc(x);
}
pub inline fn trunc(x: f64) f64 {
    return @trunc(x);
}

/// IEEE-754 round-to-nearest-even (matches C rint/rintf under default rounding mode).
pub inline fn rintf(x: f32) f32 {
    const ax = @abs(x);
    const toint: f32 = 0x1.0p23;
    if (ax >= toint or !(ax == ax)) return x;
    const y = (ax + toint) - toint;
    return std.math.copysign(y, x);
}
pub inline fn rint(x: f64) f64 {
    const ax = @abs(x);
    const toint: f64 = 0x1.0p52;
    if (ax >= toint or !(ax == ax)) return x;
    const y = (ax + toint) - toint;
    return std.math.copysign(y, x);
}

pub inline fn copysignf(x: f32, y: f32) f32 {
    return std.math.copysign(x, y);
}
pub inline fn copysign(x: f64, y: f64) f64 {
    return std.math.copysign(x, y);
}

pub inline fn isnanf(x: f32) bool {
    return x != x;
}
pub inline fn isnan(x: f64) bool {
    return x != x;
}
pub inline fn isinff(x: f32) bool {
    return (types.f32ToU32(x) & 0x7FFF_FFFF) == 0x7F80_0000;
}
pub inline fn isinf(x: f64) bool {
    return (types.f64ToU64(x) & 0x7FFF_FFFF_FFFF_FFFF) == 0x7FF0_0000_0000_0000;
}
pub inline fn isfinitef(x: f32) bool {
    return (types.f32ToU32(x) & 0x7F80_0000) != 0x7F80_0000;
}
pub inline fn isfinite(x: f64) bool {
    return (types.f64ToU64(x) & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000;
}

pub inline fn safeSqrtf(x: f32) f32 {
    return if (x <= 0.0) 0.0 else @sqrt(x);
}
pub inline fn safeSqrt(x: f64) f64 {
    return if (x <= 0.0) 0.0 else @sqrt(x);
}

pub const ldexp = @import("math/arithmetic.zig").ldexp;
pub fn ldexpf(x: f32, e: i32) f32 {
    return @floatCast(ldexp(@floatCast(x), e));
}

pub fn fmod(x: f64, y: f64) f64 {
    if (!isfinite(x) or isnan(y) or y == 0.0) return types.nan_d;
    if (isinf(y)) return x;
    const ay = fabs(y);
    const ax = fabs(x);
    if (ax < ay) return x;
    const ux = types.f64ToU64(ax);
    const uy = types.f64ToU64(ay);
    var ex: i32 = @intCast(ux >> 52);
    var ey: i32 = @intCast(uy >> 52);
    var mx: u64 = if (ex == 0) (ux & 0x000F_FFFF_FFFF_FFFF) else ((ux & 0x000F_FFFF_FFFF_FFFF) | (@as(u64, 1) << 52));
    var my: u64 = if (ey == 0) (uy & 0x000F_FFFF_FFFF_FFFF) else ((uy & 0x000F_FFFF_FFFF_FFFF) | (@as(u64, 1) << 52));
    if (ex == 0) {
        const lz: i32 = @as(i32, @intCast(@clz(mx))) - 11;
        mx <<= @intCast(lz);
        ex = 1 - lz;
    }
    if (ey == 0) {
        const lz: i32 = @as(i32, @intCast(@clz(my))) - 11;
        my <<= @intCast(lz);
        ey = 1 - lz;
    }
    var n: i32 = ex - ey;
    while (n > 0) : (n -= 1) {
        if (mx >= my) mx -= my;
        mx <<= 1;
    }
    if (mx >= my) mx -= my;
    if (mx == 0) return copysign(0.0, x);
    while ((mx & (@as(u64, 1) << 52)) == 0) {
        mx <<= 1;
        ey -= 1;
    }
    const res: f64 = if (ey > 0)
        types.u64ToF64((@as(u64, @intCast(ey)) << 52) | (mx & 0x000F_FFFF_FFFF_FFFF))
    else blk: {
        const shift: i32 = 1 - ey;
        break :blk if (shift >= 53) 0.0 else types.u64ToF64(mx >> @intCast(shift));
    };
    return copysign(res, x);
}

pub fn fmodf(x: f32, y: f32) f32 {
    return @floatCast(fmod(@floatCast(x), @floatCast(y)));
}

pub const SinCosF64 = struct { s: f64, c: f64 };
pub const SinCosF32 = struct { s: f32, c: f32 };
pub const SinCosFloat = struct { s: Float, c: Float };

pub fn sin(x: f64) f64 {
    return trig.binary64(x, .sin);
}
pub fn cos(x: f64) f64 {
    return trig.binary64(x, .cos);
}
pub fn tan(x: f64) f64 {
    return trig.binary64(x, .tan);
}
pub fn sincos(x: f64) SinCosF64 {
    return .{ .s = sin(x), .c = cos(x) };
}

pub const asin = inverse.asin;
pub const acos = inverse.acos;
pub const atan = inverse.atan;
pub const atan2 = inverse.atan2;

pub fn exp(x: f64) f64 {
    return exponential.binary64(x, .exp);
}
pub fn exp2(x: f64) f64 {
    return exponential.binary64(x, .exp2);
}
pub fn expm1(x: f64) f64 {
    return exponential.binary64(x, .expm1);
}

pub fn log(x: f64) f64 {
    return logarithm.binary64(x, .natural);
}
pub fn log2(x: f64) f64 {
    return logarithm.binary64(x, .two);
}
pub fn log10(x: f64) f64 {
    return logarithm.binary64(x, .ten);
}
pub const log1p = logarithm.log1p;

pub const pow = power.pow;
pub const cbrt = power.cbrt;

pub const erf = errors.erf;
pub const erfc = errors.erfc;
pub const atanh = errors.atanh;

pub fn sinh(x: f64) f64 {
    return hyperbolic.binary64(x, .sinh);
}
pub fn cosh(x: f64) f64 {
    return hyperbolic.binary64(x, .cosh);
}
pub fn tanh(x: f64) f64 {
    return hyperbolic.binary64(x, .tanh);
}

pub fn sinf(x: f32) f32 {
    return trig.binary32(x, .sin);
}
pub fn cosf(x: f32) f32 {
    return trig.binary32(x, .cos);
}
pub fn tanf(x: f32) f32 {
    return trig.binary32(x, .tan);
}
pub fn sincosf(x: f32) SinCosF32 {
    return .{ .s = sinf(x), .c = cosf(x) };
}

pub const asinf = inverse.asinf;
pub const acosf = inverse.acosf;
pub const atanf = inverse.atanf;
pub const atan2f = inverse.atan2f;

pub fn expf(x: f32) f32 {
    return exponential.binary32(x, .exp);
}
pub fn exp2f(x: f32) f32 {
    return exponential.binary32(x, .exp2);
}
pub fn expm1f(x: f32) f32 {
    return exponential.binary32(x, .expm1);
}

pub fn logf(x: f32) f32 {
    return logarithm.binary32(x, .natural);
}
pub fn log2f(x: f32) f32 {
    return logarithm.binary32(x, .two);
}
pub fn log10f(x: f32) f32 {
    return logarithm.binary32(x, .ten);
}
pub const log1pf = logarithm.log1pf;

pub const powf = power.powf;
pub const cbrtf = power.cbrtf;

pub const erff = errors.erff;
pub const erfcf = errors.erfcf;
pub const atanhf = errors.atanhf;

pub fn sinhf(x: f32) f32 {
    return hyperbolic.binary32(x, .sinh);
}
pub fn coshf(x: f32) f32 {
    return hyperbolic.binary32(x, .cosh);
}
pub fn tanhf(x: f32) f32 {
    return hyperbolic.binary32(x, .tanh);
}

// Match the renderer's binary64 MLT quantile, including the two
// complementary-error corrections in the tails.
pub fn erfinv(x: f64) f64 {
    if (isnan(x)) return x;
    var ax = fabs(x);
    if (ax == 0.0) return x;
    if (ax > 0x1.fffffffffffffp-1) ax = 0x1.fffffffffffffp-1;
    const one_minus_ax = 1.0 - ax;
    var w = -log(one_minus_ax * (1.0 + ax));
    var p: f64 = undefined;
    var y: f64 = undefined;
    if (w < 5.0) {
        w -= 2.5;
        p = 2.81022636e-08;
        p = fma(p, w, 3.43273939e-07);
        p = fma(p, w, -3.5233877e-06);
        p = fma(p, w, -4.39150654e-06);
        p = fma(p, w, 0.00021858087);
        p = fma(p, w, -0.00125372503);
        p = fma(p, w, -0.00417768164);
        p = fma(p, w, 0.246640727);
        p = fma(p, w, 1.50140941);
        y = p * ax;
    } else if (w < 16.0) {
        w = sqrt(w) - 3.0;
        p = -0.000200214257;
        p = fma(p, w, 0.000100950558);
        p = fma(p, w, 0.00134934322);
        p = fma(p, w, -0.00367342844);
        p = fma(p, w, 0.00573950773);
        p = fma(p, w, -0.0076224613);
        p = fma(p, w, 0.00943887047);
        p = fma(p, w, 1.00167406);
        p = fma(p, w, 2.83297682);
        y = p * ax;
    } else {
        const t = -log(one_minus_ax);
        y = sqrt(fma(-0.5, log(types.pi_d * t), t));
    }
    for (0..2) |_| {
        const err = if (y >= 1.25) erfc(y) - one_minus_ax else ax - erf(y);
        const d = err * (0.88622692545275801365 * exp(y * y));
        y += d / fma(-y, d, 1.0);
    }
    return copysign(y, x);
}

pub fn erfinvf(x: f32) f32 {
    return @floatCast(erfinv(@floatCast(x)));
}
pub fn hypot(x: f64, y: f64) f64 {
    var a = fabs(x);
    var b = fabs(y);
    if (isinf(a) or isinf(b)) return types.inf_d;
    if (isnan(a) or isnan(b)) return types.nan_d;
    if (a < b) {
        const t = a;
        a = b;
        b = t;
    }
    if (a == 0.0) return 0.0;
    const r = b / a;
    return a * sqrt(1.0 + r * r);
}

pub fn hypotf(x: f32, y: f32) f32 {
    if (isinff(x) or isinff(y)) return std.math.inf(f32);
    if (isnanf(x) or isnanf(y)) return std.math.nan(f32);
    const a: f64 = @floatCast(x);
    const b: f64 = @floatCast(y);
    return @floatCast(sqrt(a * a + b * b));
}

// Retain the existing packed APIs with the same reduction, rounding and
// special cases as the scalar entry points.
pub const fastSincosf = sincosf;
pub const fastLogf = logf;

pub inline fn exp4f(x: f32x4) f32x4 {
    return .{ expf(x[0]), expf(x[1]), expf(x[2]), expf(x[3]) };
}

pub inline fn fastLog4f(x: f32x4) f32x4 {
    return .{ logf(x[0]), logf(x[1]), logf(x[2]), logf(x[3]) };
}

pub inline fn cfFabs(x: Float) Float {
    return @abs(x);
}
pub inline fn cfSqrt(x: Float) Float {
    return @sqrt(x);
}
pub inline fn cfSafeSqrt(x: Float) Float {
    return if (x <= 0.0) 0.0 else @sqrt(x);
}
pub inline fn cfFma(a: Float, b: Float, c: Float) Float {
    return @mulAdd(Float, a, b, c);
}
pub inline fn cfFloor(x: Float) Float {
    return @floor(x);
}
pub inline fn cfCeil(x: Float) Float {
    return @ceil(x);
}
pub inline fn cfTrunc(x: Float) Float {
    return @trunc(x);
}
pub inline fn cfRint(x: Float) Float {
    return if (types.float_as_double) rint(x) else rintf(x);
}
pub inline fn cfCopysign(x: Float, y: Float) Float {
    return std.math.copysign(x, y);
}
pub inline fn cfIsnan(x: Float) bool {
    return x != x;
}
pub inline fn cfIsinf(x: Float) bool {
    return if (types.float_as_double) isinf(x) else isinff(x);
}
pub inline fn cfIsfinite(x: Float) bool {
    return if (types.float_as_double) isfinite(x) else isfinitef(x);
}
pub inline fn cfSin(x: Float) Float {
    return if (types.float_as_double) sin(x) else sinf(x);
}
pub inline fn cfCos(x: Float) Float {
    return if (types.float_as_double) cos(x) else cosf(x);
}
pub inline fn cfSincos(x: Float) SinCosFloat {
    if (types.float_as_double) {
        const sc = sincos(x);
        return .{ .s = sc.s, .c = sc.c };
    } else {
        const sc = sincosf(x);
        return .{ .s = sc.s, .c = sc.c };
    }
}
pub inline fn cfFastSincos(x: Float) SinCosFloat {
    return cfSincos(x);
}
pub inline fn cfTan(x: Float) Float {
    return if (types.float_as_double) tan(x) else tanf(x);
}
pub inline fn cfAtan(x: Float) Float {
    return if (types.float_as_double) atan(x) else atanf(x);
}
pub inline fn cfAtan2(y: Float, x: Float) Float {
    return if (types.float_as_double) atan2(y, x) else atan2f(y, x);
}
pub inline fn cfAsin(x: Float) Float {
    return if (types.float_as_double) asin(x) else asinf(x);
}
pub inline fn cfAcos(x: Float) Float {
    return if (types.float_as_double) acos(x) else acosf(x);
}
pub inline fn cfSafeAcos(x: Float) Float {
    return cfAcos(types.fclamp(x, -1.0, 1.0));
}
pub inline fn cfSafeAsin(x: Float) Float {
    return cfAsin(types.fclamp(x, -1.0, 1.0));
}
pub inline fn cfExp(x: Float) Float {
    return if (types.float_as_double) exp(x) else expf(x);
}
pub inline fn cfExpm1(x: Float) Float {
    return if (types.float_as_double) expm1(x) else expm1f(x);
}
pub inline fn cfExp2(x: Float) Float {
    return if (types.float_as_double) exp2(x) else exp2f(x);
}
pub inline fn cfLog(x: Float) Float {
    return if (types.float_as_double) log(x) else logf(x);
}
pub inline fn cfLog1p(x: Float) Float {
    return if (types.float_as_double) log1p(x) else log1pf(x);
}
pub inline fn cfLog2(x: Float) Float {
    return if (types.float_as_double) log2(x) else log2f(x);
}
pub inline fn cfLog10(x: Float) Float {
    return if (types.float_as_double) log10(x) else log10f(x);
}
pub inline fn cfPow(x: Float, y: Float) Float {
    return if (types.float_as_double) pow(x, y) else powf(x, y);
}
pub inline fn cfCbrt(x: Float) Float {
    return if (types.float_as_double) cbrt(x) else cbrtf(x);
}
pub inline fn cfErf(x: Float) Float {
    return if (types.float_as_double) erf(x) else erff(x);
}
pub inline fn cfErfc(x: Float) Float {
    return if (types.float_as_double) erfc(x) else erfcf(x);
}
pub inline fn cfErfinv(x: Float) Float {
    return if (types.float_as_double) erfinv(x) else erfinvf(x);
}
pub inline fn cfSinh(x: Float) Float {
    return if (types.float_as_double) sinh(x) else sinhf(x);
}
pub inline fn cfCosh(x: Float) Float {
    return if (types.float_as_double) cosh(x) else coshf(x);
}
pub inline fn cfTanh(x: Float) Float {
    return if (types.float_as_double) tanh(x) else tanhf(x);
}
pub inline fn cfAtanh(x: Float) Float {
    return if (types.float_as_double) atanh(x) else atanhf(x);
}
pub inline fn cfHypot(x: Float, y: Float) Float {
    return if (types.float_as_double) hypot(x, y) else hypotf(x, y);
}
pub inline fn cfFmod(x: Float, y: Float) Float {
    return if (types.float_as_double) fmod(x, y) else fmodf(x, y);
}
pub inline fn cfLdexp(x: Float, e: i32) Float {
    return if (types.float_as_double) ldexp(x, e) else ldexpf(x, e);
}
pub inline fn cfExp4(x: Float4) Float4 {
    if (types.float_as_double) {
        return .{ exp(x[0]), exp(x[1]), exp(x[2]), exp(x[3]) };
    } else {
        return exp4f(x);
    }
}
pub inline fn cfFastLog4(x: Float4) Float4 {
    if (types.float_as_double) {
        return .{ log(x[0]), log(x[1]), log(x[2]), log(x[3]) };
    } else {
        return fastLog4f(x);
    }
}
pub inline fn cfFastLog(x: Float) Float {
    return cfLog(x);
}
pub inline fn cfFastLog2(x: Float) Float {
    return cfLog2(x);
}

test "ISS-76: fastSincosf preserves -0.0f sign bit" {
    const sc = fastSincosf(-0.0);
    try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(sc.s)));
    try std.testing.expectEqual(@as(u32, 0x3f800000), @as(u32, @bitCast(sc.c)));
}

test "ISS-87: fast f32 libm and SIMD exp4f/fastLog4f accuracy vs f64" {
    const xs = [_]f32{ -6.0, -2.5, -0.7, -0.0, 0.0, 0.3, 1.25, 3.14, 12.7, 50.0 };
    for (xs) |x| {
        const xd: f64 = @floatCast(x);
        const s_ref: f32 = @floatCast(sin(xd));
        const c_ref: f32 = @floatCast(cos(xd));
        const a_ref: f32 = @floatCast(atan(xd));
        try std.testing.expect(@abs(sinf(x) - s_ref) <= 2e-6);
        try std.testing.expect(@abs(cosf(x) - c_ref) <= 2e-6);
        try std.testing.expect(@abs(atanf(x) - a_ref) <= 2e-6);
        if (x > -80.0 and x < 80.0) {
            const e_ref: f32 = @floatCast(exp(xd));
            try std.testing.expect(@abs(expf(x) - e_ref) <= @max(@as(f32, 1e-6), @abs(e_ref) * 2e-6));
        }
    }
    const pos = [_]f32{ 1e-38, 1e-20, 0.01, 0.5, 1.0, 1.4142135, 2.7182818, 100.0, 1e20 };
    for (pos) |x| {
        const l_ref: f32 = @floatCast(log(@floatCast(x)));
        try std.testing.expect(@abs(logf(x) - l_ref) <= @max(@as(f32, 1e-6), @abs(l_ref) * 2e-6));
        const p_ref: f32 = @floatCast(pow(@floatCast(x), 0.37));
        try std.testing.expect(@abs(powf(x, 0.37) - p_ref) <= @max(@as(f32, 1e-6), @abs(p_ref) * 4e-6));
    }
    const v4 = f32x4{ -12.3, -0.5, 0.75, 14.2 };
    const e4 = exp4f(v4);
    inline for (0..4) |k| {
        const ref = expf(v4[k]);
        try std.testing.expect(@abs(e4[k] - ref) <= @max(@as(f32, 1e-6), @abs(ref) * 2e-6));
    }
    const lv4 = f32x4{ 1e-40, 0.25, 1.5, 12345.6 };
    const l4 = fastLog4f(lv4);
    inline for (0..4) |k| {
        const ref = logf(lv4[k]);
        try std.testing.expect(@abs(l4[k] - ref) <= @max(@as(f32, 1e-5), @abs(ref) * 2e-5));
    }
}

test {
    _ = @import("math/test.zig");
}
