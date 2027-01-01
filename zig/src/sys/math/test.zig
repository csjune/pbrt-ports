// SPDX-License-Identifier: Apache-2.0
// MPFR reference cases from data/math/cpu/cpu_math_tests.inc. Compare
// binary encodings so a wrong sign of zero fails as well.
const std = @import("std");
const math = @import("../math.zig");
const types = @import("../types.zig");

fn check32(actual: f32, expected: f32) !void {
    try std.testing.expectEqual(types.f32ToU32(expected), types.f32ToU32(actual));
}

fn check64(actual: f64, expected: f64) !void {
    try std.testing.expectEqual(types.f64ToU64(expected), types.f64ToU64(actual));
}

test "CPU math: ExponentialRounding" {
    try check32(math.expf(-0x1.94588p-9), 0x1.fe6c46p-1);
    try check32(math.exp2f(0x1.853a6ep-9), 0x1.00870ap+0);
    try check32(math.expm1f(0x1.000002p-1), 0x1.4c2536p-1);
    try check64(math.exp(-0x1.d53c7ea069a48p-10), 0x1.ff159779e61efp-1);
    try check64(math.exp2(0.5), 0x1.6a09e667f3bcdp+0);
    try check64(math.expm1(0x1p-52), 0x1.0000000000001p-52);
    try check64(math.exp2(-1075.0), 0.0);
    try check64(math.exp2(-1074.0), 0x1p-1074);
}

test "CPU math: LogarithmRounding" {
    try check32(math.logf(0x1.827a74p-7), -0x1.1c2b1ep+2);
    try check32(math.log2f(0x1.01c74ep+0), 0x1.474c1ap-7);
    try check32(math.log10f(0x1.01e376p+0), 0x1.a26332p-9);
    try check32(math.log1pf(0x1.800006p-21), 0x1.7ffffep-21);
    try check64(math.log(0x1.1000000000001p+0), 0x1.f0a30c01162c4p-5);
    try check64(math.log2(0x1p-1074), -1074.0);
    try check64(math.log10(0x1.8cdaadf755596p-1), -0x1.c52d5c11a8b91p-4);
    try check64(math.log1p(2.0), 0x1.193ea7aad030bp+0);
}

test "CPU math: PowerRounding" {
    try check32(math.powf(11.0, 7.0), 19487172.0);
    try check64(math.pow(5.0, 23.0), 0x1.52d02c7e14af6p+53);
    try check64(math.pow(0x1.8p-214, 5.0), 0x1.e8p-1068);
    try check64(math.pow(0x1.fffffffffffffp-1, 1.5), 0x1.fffffffffffffp-1);
    try check64(math.pow(0x1.0000000000001p+618, 1.5), 0x1.0000000000002p+927);
    try check64(math.cbrt(-0x1p-1074), -0x1p-358);
}

test "CPU math: InverseAngles" {
    try check32(math.asinf(0x1.107434p-1), 0x1.1f4b64p-1);
    try check32(math.acosf(0x1.110b46p-26), 0x1.921fb6p+0);
    try check32(math.acosf(0x1.04c444p-12), 0x1.920f6ap+0);
    try check32(math.atanf(0x1.1ad646p-4), 0x1.1a6386p-4);
    try check32(math.atan2f(0x1.09582ap+27, -0x1.949654p+23), 0x1.aa7256p+0);
    try check32(math.atan2f(0x1.8p-148, 2.0), 0x1p-149);
    try check64(math.asin(0x1.e3f7e2ff5115fp-6), 0x1.e409e957e1366p-6);
    try check64(math.asin(0x1.f6dac57a0d493p-4), 0x1.f8205a0932912p-4);
    try check64(math.acos(0x1.fffffffffffffp-1), 0x1p-26);
    try check64(math.acos(-0x1.fffffffffffffp-1), 0x1.921fb52442d18p+1);
    try check64(math.atan(0x1.fffffffffffffp-1), 0x1.921fb54442d18p-1);
    try check64(math.atan2(0x1.8f830d8fb5b0ep+51, 0x1.9e784f740b792p+51), 0x1.88b759d2fd1e3p-1);
    try check64(math.atan2(0x1.d3f11d261a742p+42, 0x1.8632bb130799cp+52), 0x1.3301752ab8d17p-10);
    try check64(math.atan2(0x1.8p-1073, 2.0), 0x0.0000000000001p-1022);
    try check64(math.atan2(-0x1.8p-1073, 2.0), -0x0.0000000000001p-1022);
}

test "CPU math: LargeAngles" {
    try check32(math.cosf(0x1.921fb6p+0), -0x1.777a5cp-25);
    try check32(math.tanf(0x1.921fb6p+0), -0x1.5d1494p+24);
    try check64(math.cos(0x1.921fb54442d18p+0), 0x1.1a62633145c07p-54);
    try check64(math.tan(0x1.921fb54442d18p+0), 0x1.d02967c31cdb5p+53);
    try check32(math.sinf(0x1.fffffep+127), -0x1.0b3366p-1);
    try check32(math.cosf(0x1.fffffep+127), 0x1.b4bf2cp-1);
    try check32(math.tanf(0x1.fffffep+127), -0x1.393d94p-1);
    try check64(math.sin(0x1.fffffffffffffp+1023), 0x1.452fc98b34e97p-8);
    try check64(math.cos(0x1.fffffffffffffp+1023), -0x1.fffe62ecfab75p-1);
    try check64(math.tan(0x1.fffffffffffffp+1023), -0x1.4530cfe729484p-8);
}

test "CPU math: WavelengthAndScattering" {
    try check32(math.sinhf(0x1p-3), 0x1.00aaccp-3);
    try check32(math.coshf(0x1p-3), 0x1.0200aap+0);
    try check32(math.tanhf(0x1p-3), 0x1.fd5992p-4);
    try check32(math.atanhf(0x1p-3), 0x1.015892p-3);
    try check32(math.erff(0x1p-3), 0x1.1f5e1ap-3);
    try check32(math.erfcf(0x1p-3), 0x1.b8287ap-1);
    try check64(math.sinh(0x1p-3), 0x1.00aaccd00d2f1p-3);
    try check64(math.cosh(0x1p-3), 0x1.0200aac16db6fp+0);
    try check64(math.cosh(0x1.fffffffffffffp-27), 1.0);
    try check64(math.cosh(0x1p-26), 0x1.0000000000001p+0);
    try check64(math.cosh(-0x1p-26), 0x1.0000000000001p+0);
    try check64(math.cosh(0x1.0000000000001p-26), 0x1.0000000000001p+0);
    try check64(math.tanh(0x1p-3), 0x1.fd5992bc4b835p-4);
    try check64(math.atanh(0x1p-3), 0x1.015891c9eaef7p-3);
    try check64(math.erf(0x1p-3), 0x1.1f5e1a35c3b89p-3);
    try check64(math.erfc(0x1p-3), 0x1.b82879728f11ep-1);
    try check32(math.atanhf(0x1.fffffep-1), 0x1.154246p+3);
    try check64(math.atanh(0x1.fffffffffffffp-1), 0x1.2b708872320e2p+4);
    try check32(math.erfcf(0x1.3p+3), 0x1.a448p-135);
    try check64(math.erfc(0x1.ap+4), 0x1.284bfe1cdea24p-981);
}

test "CPU math: ScalingAndRemainders" {
    try check32(math.ldexpf(1.5, -149), 0x1p-148);
    try check64(math.ldexp(-1.5, -1074), -0x1p-1073);
    try check32(math.fmodf(0x1p+120, 3.0), 1.0);
    try check64(math.fmod(-0x1p+1023, 3.0), -2.0);
}

test "CPU math: FusedRounding" {
    try check64(math.fma(0x1.0000000000001p+0, 0x1.ffffffffffffep-1, -1.0), -0x1p-104);
    try check64(math.fma(0x1.fffffffffffffp+1023, 2.0, -0x1.fffffffffffffp+1023), 0x1.fffffffffffffp+1023);
    try check64(math.fma(0x1p-1074, 0x1p+1023, -0x1p-52), 0x1p-52);
    try check64(math.fma(0x1.0000000000001p+0, 1.5, -0x1p-1074), 0x1.8000000000001p+0);
    try check64(math.fma(0x1.0000000000001p+0, 1.5, 0x1p-1074), 0x1.8000000000002p+0);
    try check64(math.fma(0x1p-1022, 0x1p-53, 0x1p-1074), 0x1p-1073);
    try check64(math.fma(0x1p-1022, 0x1p-53, 0x1p-1073), 0x1p-1073);
    try check64(math.fma(-0x1p-1022, 0x1p-53, -0.0), -0.0);
    try check64(math.fma(-0.0, 1.0, -0.0), -0.0);
    try check64(math.fma(-1.0, 1.0, 1.0), 0.0);
    try check32(math.fmaf(0x1.000002p+0, 0x1.fffffcp-1, -1.0), -0x1p-46);
    try check32(math.fmaf(0x1.000002p+0, 1.5, -0x1p-149), 0x1.800002p+0);
    try check32(math.fmaf(0x1.000002p+0, 1.5, 0x1p-149), 0x1.800004p+0);
}

test "CPU math: binary64 MLT quantile uses the renderer's two correction steps" {
    try check64(math.erfinv(0.92), 0x1.3ce874a9b1a69p+0);
    try check64(math.erfinv(-0.92), -0x1.3ce874a9b1a69p+0);
    try check64(math.erfinv(1.0), math.erfinv(0x1.fffffffffffffp-1));
    try check64(math.erfinv(-0.0), -0.0);
}

test "CPU math: signed zeros, infinities and domain errors" {
    try check32(math.sinf(-0.0), -0.0);
    try check64(math.log1p(-0.0), -0.0);
    try check32(math.fmodf(-2.0, 1.0), -0.0);
    try check64(math.ldexp(-1.0, -1075), -0.0);
    try check64(math.atan2(-0.0, -0.0), -0x1.921fb54442d18p+1);
    try check32(math.atan2f(0.0, -0.0), 0x1.921fb6p+1);
    try check64(math.pow(-0.0, -3.0), -types.inf_d);
    try check32(math.expf(-std.math.inf(f32)), 0.0);
    try check64(math.log(0.0), -types.inf_d);
    try std.testing.expect(math.isnan(math.pow(-2.0, 0.5)));
    try std.testing.expect(math.isnan(math.sin(types.inf_d)));
    try std.testing.expect(math.isnanf(math.atanhf(1.5)));
}

test "CPU math: Float aliases and vector lanes use the same rounding as scalar calls" {
    const tiny: types.Float = if (types.float_as_double) 0x1p-55 else 0x1p-26;
    try std.testing.expectEqual(tiny, math.cfLog1p(tiny));
    try std.testing.expectEqual(tiny, math.cfExpm1(tiny));
    try std.testing.expectEqual(@as(types.Float, 1), math.cfErfc(0));
    const args = types.Float4{ 0x1.827a74p-7, 0x1p-149, 0x1.01c74ep+0, 0x1.fffffep+127 };
    const logarithms = math.cfFastLog4(args);
    inline for (0..4) |i| {
        const x = args[i];
        const sc = math.cfFastSincos(x);
        try std.testing.expectEqual(math.cfSin(x), sc.s);
        try std.testing.expectEqual(math.cfCos(x), sc.c);
        try std.testing.expectEqual(math.cfLog(x), logarithms[i]);
        try std.testing.expectEqual(math.cfLog(x), math.cfFastLog(x));
        try std.testing.expectEqual(math.cfLog2(x), math.cfFastLog2(x));
    }
    const exponentials = math.exp4f(.{ -0x1.94588p-9, -90, 0, 100 });
    try check32(exponentials[0], 0x1.fe6c46p-1);
    try check32(exponentials[1], 0x1.1d85p-130);
    try check32(exponentials[2], 1.0);
    try check32(exponentials[3], std.math.inf(f32));
}

test "Float rounding, domain clamps and scaled elementary functions" {
    const t = std.testing;
    const Float = types.Float;
    const values = [_]Float{ -2.5, -1.5, -0.5, 0.5, 1.5, 2.5 };
    const nearest = [_]Float{ -2, -2, -0.0, 0, 2, 2 };
    const toward_zero = [_]Float{ -2, -1, -0.0, 0, 1, 2 };
    const tol: Float = if (Float == f32) 2e-6 else 1e-13;
    for (values, nearest, toward_zero) |x, rounded, truncated| {
        try t.expectEqual(types.floatToBits(rounded), types.floatToBits(math.cfRint(x)));
        try t.expectEqual(types.floatToBits(truncated), types.floatToBits(math.cfTrunc(x)));
        try t.expectApproxEqAbs(x, math.cfLog2(math.cfExp2(x)), tol);
        try t.expectApproxEqAbs(x, math.cfLog1p(math.cfExpm1(x)), tol);
        try t.expectApproxEqAbs(x, math.cfAtanh(math.cfTanh(x)), tol);
    }
    try t.expect(math.cfSafeSqrt(-1) == 0 and math.cfSafeSqrt(9) == 3);
    try t.expect(math.cfSafeAcos(2) == 0 and math.cfSafeAsin(-2) == -std.math.pi / 2.0);
    try t.expectApproxEqAbs(@as(Float, std.math.pi / 6.0), math.cfAsin(0.5), tol);
    try t.expectApproxEqAbs(@as(Float, -std.math.pi / 4.0), math.cfAtan(-1), tol);
    try t.expectApproxEqAbs(@as(Float, -3), math.cfCbrt(-27), tol);
    try t.expectApproxEqAbs(@as(Float, 3), math.cfLog10(1000), tol);
    const scale: Float = if (Float == f32) 0x1p95 else 0x1p700;
    try t.expectEqual(5 * scale, math.cfHypot(3 * scale, -4 * scale));
    try t.expectEqual(5 / scale, math.cfHypot(3 / scale, -4 / scale));
    // An infinite magnitude takes precedence over a NaN in either argument.
    inline for (.{ f32, f64 }) |T| {
        const length = if (T == f32) math.hypotf else math.hypot;
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        try t.expectEqual(inf, length(-inf, nan));
        try t.expectEqual(inf, length(nan, -inf));
        try t.expect(std.math.isNan(length(nan, 1)));
    }
    try check32(math.hypotf(-0.0, -0.0), 0);
    try check64(math.hypot(-0.0, -0.0), 0);
    try check64(math.hypot(3 * 0x1p700, -4 * 0x1p700), 5 * 0x1p700);
    try check64(math.hypot(-4 * 0x1p-700, 3 * 0x1p-700), 5 * 0x1p-700);
    const args: types.Float4 = .{ -3, -0.25, 0, 4 };
    const exponentials = math.cfExp4(args);
    inline for (0..4) |i| try t.expectEqual(math.cfExp(args[i]), exponentials[i]);
}

test "inverse error function retains odd symmetry and finite tails" {
    const t = std.testing;
    const Float = types.Float;
    for ([_]f32{ 0, 0.1125, 0.25, 0.753, 1.521, 2.5115 }) |x| {
        const y = math.cfErf(x);
        try t.expectApproxEqAbs(@as(Float, x), math.cfErfinv(y), 1e-4 * @as(Float, x));
        try t.expectApproxEqAbs(@as(Float, 1), y + math.cfErfc(x), if (Float == f32) 1e-7 else 1e-15);
    }
    for ([_]Float{ 0.5, 0.99, types.one_minus_eps, 1 }) |x| {
        const y = math.cfErfinv(x);
        try t.expect(y > 0 and math.cfIsfinite(y));
        try t.expectEqual(-y, math.cfErfinv(-x));
        try t.expectApproxEqAbs(x, math.cfErf(y), if (Float == f32) 1e-7 else 1e-12);
    }
}

test "Float logarithm lanes keep signed zero, nonfinite values and precision-specific exponent limits" {
    const t = std.testing;
    const special = math.cfFastLog4(.{ -0.0, -1, types.nan, types.inf });
    try t.expectEqual(-types.inf, special[0]);
    try t.expect(math.cfIsnan(special[1]) and math.cfIsnan(special[2]));
    try t.expectEqual(types.inf, special[3]);
    try t.expectEqual(-types.inf, math.cfFastLog2(0));
    try t.expect(math.cfIsnan(math.cfFastLog2(-1)));
    const args: types.Float4 = if (types.float_as_double)
        .{ 0x1p-1022, 0x1p-8, 1, 0x1p1023 }
    else
        .{ 0x1p-126, 0x1p-8, 1, 0x1p127 };
    const exponents: types.Float4 = if (types.float_as_double) .{ -1022, -8, 0, 1023 } else .{ -126, -8, 0, 127 };
    const lanes = math.cfFastLog4(args);
    inline for (0..4) |i| {
        try t.expectEqual(lanes[i], math.cfFastLog(args[i]));
        try t.expectEqual(exponents[i], math.cfFastLog2(args[i]));
        const expected: f64 = @as(f64, exponents[i]) * 0x1.62e42fefa39efp-1;
        try t.expectApproxEqAbs(expected, @as(f64, lanes[i]), if (types.float_as_double) 2e-13 else 4e-6);
    }
}

test "CPU math rounds near-midpoint inverse angles, error functions and hyperbolics to the nearest double" {
    // MPFR 4.2.1, rounded to nearest at both 256 and 512 bits. The adjacent
    // inverse-angle inputs cross a rounding boundary within a fraction of an ulp.
    try check64(math.asin(0x1.7137449123ef5p-26), 0x1.7137449123ef5p-26);
    try check64(math.asin(0x1.7137449123ef6p-26), 0x1.7137449123ef7p-26);
    try check64(math.atan(0x1.250bfe1b082f5p-26), 0x1.250bfe1b082f5p-26);
    try check64(math.atan(0x1.250bfe1b082f6p-26), 0x1.250bfe1b082f5p-26);
    try check64(math.acos(0x1.8d313198a2e03p-53), 0x1.921fb54442d18p+0);
    try check64(math.acos(0x1.8d313198a2e04p-53), 0x1.921fb54442d17p+0);
    try check64(math.erf(0x1.43ep+0), 0x1.da52d22304694p-1);
    try check64(math.erf(0x1.b2p-1), 0x1.89ec5cd5c2ffdp-1);
    try check64(math.erfc(0x1.7c1p+1), 0x1.c184d4e0ec2d3p-16);
    try check64(math.erfc(0x1.c12p+0), 0x1.ad338691fa1c9p-7);
    try check64(math.sinh(0x1.e65p+1), 0x1.652f9e70268d4p+4);
    try check64(math.sinh(0x1.3p-6), 0x1.3004772fb44fep-6);
    try check64(math.cosh(0x1.616p+1), 0x1.fbfe837d3c900p+2);
    try check64(math.cosh(0x1.774p+1), 0x1.2cfcaee763265p+3);
    try check64(math.tanh(0x1.994p-1), 0x1.53ca8372b3cf1p-1);
    try check64(math.tanh(0x1.bdep+1), 0x1.ff091e3ab804ep-1);
}

test "interpolation stays finite across opposite extreme endpoints and clamp keeps negative zero" {
    const t = std.testing;
    const Float = types.Float;
    const scale: Float = if (Float == f32) 0x1p127 else 0x1p1023;
    // The endpoint difference overflows even though every expected result is finite.
    const ts = [_]Float{ -0.25, 0, 0.125, 0.5, 0.875, 1, 1.25 };
    const ys = [_]Float{ 1.5, 1, 0.75, 0, -0.75, -1, -1.5 };
    for (ts, ys, 0..) |u, y, i| {
        const v = types.flerp(u, scale, -scale);
        try t.expectEqual(y * scale, v);
        const clipped: Float = if (i == 0) 1 else if (i == 6) -1 else y;
        try t.expectEqual(clipped * scale, types.fclamp(v, -scale, scale));
    }
    try t.expect(std.math.signbit(types.fclamp(-0.0, -1, 1)));
    const root: Float = if (Float == f32) 0x1p-63 else 0x1p-511;
    try t.expectEqual(std.math.floatMin(Float), types.fsqr(-root));
}
