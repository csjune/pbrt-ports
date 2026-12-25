// zig/src/sys/math.zig — Freestanding IEEE-754 f64/f32/Float math + 4-wide SIMD math.
// Ported directly from c/src/sys/math.{h,c} for cross-platform bit consistency & strict FP.
const std = @import("std");
const types = @import("types.zig");

const Float = types.Float;
const Float4 = types.Float4;
const f32x4 = types.f32x4;
const f64x4 = types.f64x4;
const i32x4 = types.i32x4;
const u32x4 = types.u32x4;
const u64x4 = types.u64x4;

// ============================================================================
// Hardware-lowered elementary operations
// ============================================================================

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

// ============================================================================
// Accurate f64 transcendentals (Cody-Waite, Payne-Hanek, double-double)
// ============================================================================

pub fn ldexp(x_in: f64, exp_in: i32) f64 {
    var x = x_in;
    var e = exp_in;
    if (x == 0.0 or !isfinite(x) or e == 0) return x;
    while (e > 1023) {
        x *= 0x1p1023;
        e -= 1023;
        if (!isfinite(x)) return x;
    }
    while (e < -1022) {
        x *= 0x1p-1022;
        e += 1022;
        if (x == 0.0) return x;
    }
    const scale = types.u64ToF64(@as(u64, @intCast(e + 1023)) << 52);
    return x * scale;
}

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

inline fn kernelSin(x: f64, y: f64) f64 {
    const x2 = x * x;
    var p: f64 = 1.58969099521155010221e-10;
    p = fma(p, x2, -2.50507602534068634195e-08);
    p = fma(p, x2, 2.75573137070700676789e-06);
    p = fma(p, x2, -1.98412698298579493134e-04);
    p = fma(p, x2, 8.33333333332248946124e-03);
    p = fma(p, x2, -1.66666666666666324348e-01);
    return x + fma(x * x2, p, y * (1.0 - 0.5 * x2));
}

inline fn kernelCos(x: f64, y: f64) f64 {
    const x2 = x * x;
    var p: f64 = -1.13596475577881948265e-11;
    p = fma(p, x2, 2.08757232129817482790e-09);
    p = fma(p, x2, -2.75573143513906633035e-07);
    p = fma(p, x2, 2.48015872894767294178e-05);
    p = fma(p, x2, -1.38888888888741095749e-03);
    p = fma(p, x2, 4.16666666666666019037e-02);
    const hz = 0.5 * x2;
    const w = 1.0 - hz;
    const t = (1.0 - w) - hz;
    return w + fma(x2 * x2, p, t - x * y);
}

const two_over_pi = [42]u32{
    0xa2f9836e, 0x4e441529, 0xfc2757d1, 0xf534ddc0, 0xdb629599, 0x3c439041,
    0xfe5163ab, 0xdebbc561, 0xb7246e3a, 0x424dd2e0, 0x06492eea, 0x09d1921c,
    0xfe1deb1c, 0xb129a73e, 0xe88235f5, 0x2ebb4484, 0xe99c7026, 0xb45f7e41,
    0x3991d639, 0x835339f4, 0x9c845f8b, 0xbdf9283b, 0x1ff897ff, 0xde05980f,
    0xef2f118b, 0x5a0a6d1f, 0x6d367ecf, 0x27cb09b7, 0x4f463f66, 0x9e5fea2d,
    0x7527bac7, 0xebe5f17b, 0x3d0739f7, 0x8a5292ea, 0x6bfb5fb1, 0x1f8d5d08,
    0x56033046, 0xfc7b6bab, 0xf0cfbc20, 0x9af4361d, 0xa9e39161, 0x5ee61b08,
};

inline fn phGetU64Below(p: *const [9]u32, bit_pos: i32) u64 {
    const w: usize = @intCast(bit_pos >> 5);
    const r: u6 = @intCast(bit_pos & 31);
    if (r == 0) return (@as(u64, p[w - 1]) << 32) | @as(u64, p[w - 2]);
    return (@as(u64, p[w]) << (@as(u6, 0) -% r)) | (@as(u64, p[w - 1]) << (@as(u6, 32) - r)) | (@as(u64, p[w - 2]) >> r);
}

fn reducePi2Large(x: f64, r_hi_out: *f64, r_lo_out: *f64) i32 {
    const ux = types.f64ToU64(x);
    const neg_x = (ux >> 63) != 0;
    const e: i32 = @as(i32, @intCast((ux >> 52) & 0x7FF)) - 1023;
    const m: u64 = (ux & 0x000F_FFFF_FFFF_FFFF) | (@as(u64, 1) << 52);

    const k: usize = if (e >= 54) @intCast((e - 54) >> 5) else 0;
    var p: [9]u32 = @splat(0);
    const m_lo: u64 = m & 0xFFFF_FFFF;
    const m_hi: u64 = m >> 32;
    for (0..7) |j| {
        const w: u64 = two_over_pi[k + 6 - j];
        const lo = m_lo * w;
        const hi = m_hi * w;
        const s0 = @as(u64, p[j]) + (lo & 0xFFFF_FFFF);
        p[j] = @truncate(s0);
        const s1 = @as(u64, p[j + 1]) + (lo >> 32) + (hi & 0xFFFF_FFFF) + (s0 >> 32);
        p[j + 1] = @truncate(s1);
        const s2 = @as(u64, p[j + 2]) + (hi >> 32) + (s1 >> 32);
        p[j + 2] = @truncate(s2);
    }

    const bp: i32 = @as(i32, @intCast(32 * (k + 7))) + 52 - e;
    const qw: usize = @intCast(bp >> 5);
    const qb: u6 = @intCast(bp & 31);
    const top: u64 = (@as(u64, p[qw + 1]) << 32) | @as(u64, p[qw]);
    var q: i32 = @intCast((top >> qb) & 3);

    var f_hi = phGetU64Below(&p, bp);
    var f_lo = phGetU64Below(&p, bp - 64);

    var neg_frac = false;
    if ((f_hi >> 63) != 0) {
        q = (q + 1) & 3;
        f_lo = (~f_lo) +% 1;
        f_hi = (~f_hi) +% (if (f_lo == 0) @as(u64, 1) else 0);
        neg_frac = true;
    }

    var exp_f: i32 = 0;
    if (f_hi == 0) {
        if (f_lo == 0) {
            r_hi_out.* = 0.0;
            r_lo_out.* = 0.0;
            return if (neg_x) ((-q) & 3) else q;
        }
        const lz: i32 = @intCast(@clz(f_lo));
        f_hi = f_lo << @intCast(lz);
        f_lo = 0;
        exp_f = -(64 + lz);
    } else {
        const lz: u6 = @intCast(@clz(f_hi));
        if (lz > 0) {
            f_hi = (f_hi << lz) | (f_lo >> (@as(u6, 0) -% lz));
            f_lo <<= lz;
        }
        exp_f = -@as(i32, lz);
    }

    const fh: f64 = @as(f64, @floatFromInt(f_hi >> 11)) * 0x1p-53;
    const fl: f64 = @as(f64, @floatFromInt(((f_hi & 0x7FF) << 42) | (f_lo >> 22))) * 0x1p-106;

    const pi2_hi: f64 = 0x1.921fb54442d18p+0;
    const pi2_lo: f64 = 0x1.1a62633145c07p-54;
    const rh = fh * pi2_hi;
    const rl = fma(fh, pi2_hi, -rh) + fh * pi2_lo + fl * pi2_hi;
    var r_hi = rh + rl;
    var r_lo = (rh - r_hi) + rl;
    r_hi = ldexp(r_hi, exp_f);
    r_lo = ldexp(r_lo, exp_f);

    if (neg_frac) {
        r_hi = -r_hi;
        r_lo = -r_lo;
    }
    if (neg_x) {
        q = (-q) & 3;
        r_hi = -r_hi;
        r_lo = -r_lo;
    }
    r_hi_out.* = r_hi;
    r_lo_out.* = r_lo;
    return q;
}

inline fn reducePi2(x: f64, r_hi_out: *f64, r_lo_out: *f64) i32 {
    if (fabs(x) > 1e7) return reducePi2Large(x, r_hi_out, r_lo_out);
    const inv_pi2: f64 = 0.636619772367581343075535053490057448;
    const pi2_0: f64 = 0x1.921fb54000000p+0;
    const pi2_1: f64 = 0x1.10b4611000000p-30;
    const pi2_2: f64 = 0x1.4c4c662000000p-59;
    const pi2_3: f64 = 0x1.1701b839a2520p-88;
    const k = rint(x * inv_pi2);
    const t1 = fma(-k, pi2_0, x);
    const w1 = -k * pi2_1;
    const s1 = t1 + w1;
    const v1 = s1 - t1;
    const e1 = (t1 - (s1 - v1)) + (w1 - v1);
    const w2 = -k * pi2_2;
    const s2 = s1 + w2;
    const v2 = s2 - s1;
    const e2 = (s1 - (s2 - v2)) + (w2 - v2) + e1;
    const w3 = -k * pi2_3;
    const s3 = s2 + w3;
    const v3 = s3 - s2;
    const e3 = (s2 - (s3 - v3)) + (w3 - v3) + e2;
    const r_hi = s3 + e3;
    r_hi_out.* = r_hi;
    r_lo_out.* = (s3 - r_hi) + e3;
    return @intCast(@as(i64, @intFromFloat(k)) & 3);
}

pub const SinCosF64 = struct { s: f64, c: f64 };
pub const SinCosF32 = struct { s: f32, c: f32 };
pub const SinCosFloat = struct { s: Float, c: Float };

pub fn sincos(x: f64) SinCosF64 {
    if (!isfinite(x)) return .{ .s = types.nan_d, .c = types.nan_d };
    if (x == 0.0) return .{ .s = x, .c = 1.0 };
    var r_hi: f64 = undefined;
    var r_lo: f64 = undefined;
    const q = reducePi2(x, &r_hi, &r_lo);
    const sr = kernelSin(r_hi, r_lo);
    const cr = kernelCos(r_hi, r_lo);
    return switch (q) {
        0 => .{ .s = sr, .c = cr },
        1 => .{ .s = cr, .c = -sr },
        2 => .{ .s = -sr, .c = -cr },
        else => .{ .s = -cr, .c = sr },
    };
}

pub fn sin(x: f64) f64 {
    return sincos(x).s;
}
pub fn cos(x: f64) f64 {
    return sincos(x).c;
}
pub fn tan(x: f64) f64 {
    const sc = sincos(x);
    return sc.s / sc.c;
}

pub fn atan(x: f64) f64 {
    if (isnan(x)) return x;
    const ax = fabs(x);
    if (ax == 0.0) return x;
    if (isinf(ax)) return copysign(0.5 * types.pi_d, x);

    var t: f64 = undefined;
    var t_lo: f64 = undefined;
    var base: f64 = undefined;
    var base_lo: f64 = undefined;
    if (ax > 2.4142135623730950488) {
        t = -1.0 / ax;
        t_lo = fma(-t, ax, -1.0) / ax;
        base = 0x1.921fb54442d18p+0;
        base_lo = 0x1.1a62633145c07p-54;
    } else if (ax > 0.4142135623730950488) {
        const num = ax - 1.0;
        const den = ax + 1.0;
        t = num / den;
        t_lo = fma(-t, den, num) / den;
        base = 0x1.921fb54442d18p-1;
        base_lo = 0x1.1a62633145c07p-55;
    } else {
        t = ax;
        t_lo = 0.0;
        base = 0.0;
        base_lo = 0.0;
    }
    const t2 = t * t;
    var p: f64 = -1.0 / 23.0;
    p = fma(p, t2, 1.0 / 21.0);
    p = fma(p, t2, -1.0 / 19.0);
    p = fma(p, t2, 1.0 / 17.0);
    p = fma(p, t2, -1.0 / 15.0);
    p = fma(p, t2, 1.0 / 13.0);
    p = fma(p, t2, -1.0 / 11.0);
    p = fma(p, t2, 1.0 / 9.0);
    p = fma(p, t2, -1.0 / 7.0);
    p = fma(p, t2, 1.0 / 5.0);
    p = fma(p, t2, -1.0 / 3.0);
    var q: f64 = 1.0 / 37.0;
    q = fma(q, t2, -1.0 / 35.0);
    q = fma(q, t2, 1.0 / 33.0);
    q = fma(q, t2, -1.0 / 31.0);
    q = fma(q, t2, 1.0 / 29.0);
    q = fma(q, t2, -1.0 / 27.0);
    q = fma(q, t2, 1.0 / 25.0);
    const t4 = t2 * t2;
    const t8 = t4 * t4;
    const t22 = t2 * t4 * t8 * t8;
    const poly_lo = fma(t * t2, fma(t22, q, p), base_lo) + t_lo / (1.0 + t2);
    const r = base + (t + poly_lo);
    return copysign(r, x);
}

pub fn atan2(y: f64, x: f64) f64 {
    if (isnan(x) or isnan(y)) return types.nan_d;
    if (y == 0.0) {
        if ((types.f64ToU64(x) >> 63) != 0) return copysign(types.pi_d, y);
        return y;
    }
    if (x == 0.0) return copysign(0.5 * types.pi_d, y);
    if (isinf(x) and isinf(y)) return copysign(if (x < 0.0) 0.75 * types.pi_d else 0.25 * types.pi_d, y);
    if (isinf(x)) return if (x < 0.0) copysign(types.pi_d, y) else copysign(0.0, y);
    if (isinf(y)) return copysign(0.5 * types.pi_d, y);
    if (x > 0.0) return atan(y / x);
    if (y > 0.0) return atan(y / x) + types.pi_d;
    return atan(y / x) - types.pi_d;
}

pub fn asin(x: f64) f64 {
    if (isnan(x) or x < -1.0 or x > 1.0) return types.nan_d;
    if (x == 1.0) return 0.5 * types.pi_d;
    if (x == -1.0) return -0.5 * types.pi_d;
    const ax = fabs(x);
    return copysign(atan2(ax, sqrt((1.0 - ax) * (1.0 + ax))), x);
}

pub fn acos(x: f64) f64 {
    if (isnan(x) or x < -1.0 or x > 1.0) return types.nan_d;
    if (x == 1.0) return 0.0;
    if (x == -1.0) return types.pi_d;
    return atan2(sqrt((1.0 - x) * (1.0 + x)), x);
}

fn expDdD(x_hi: f64, x_lo: f64) f64 {
    if (x_hi > 710.0) return types.inf_d;
    if (x_hi < -746.0) return 0.0;
    const inv_ln2: f64 = 1.44269504088896340736;
    const ln2_hi: f64 = 0x1.62e42fefa0000p-1;
    const ln2_lo: f64 = 0x1.cf79abc9e3b3ap-40;
    const k = rint(x_hi * inv_ln2);
    const t1 = fma(-k, ln2_hi, x_hi);
    const w = -k * ln2_lo;
    const s = t1 + w;
    const v = s - t1;
    const e = (t1 - (s - v)) + (w - v) + x_lo;
    const r_hi = s + e;
    const r_lo = (s - r_hi) + e;
    var q: f64 = 1.0 / 87178291200.0;
    q = fma(q, r_hi, 1.0 / 6227020800.0);
    q = fma(q, r_hi, 1.0 / 479001600.0);
    q = fma(q, r_hi, 1.0 / 39916800.0);
    q = fma(q, r_hi, 1.0 / 3628800.0);
    q = fma(q, r_hi, 1.0 / 362880.0);
    q = fma(q, r_hi, 1.0 / 40320.0);
    q = fma(q, r_hi, 1.0 / 5040.0);
    q = fma(q, r_hi, 1.0 / 720.0);
    q = fma(q, r_hi, 1.0 / 120.0);
    q = fma(q, r_hi, 1.0 / 24.0);
    q = fma(q, r_hi, 1.0 / 6.0);
    q = fma(q, r_hi, 0.5);
    const poly = fma(r_hi * r_hi, q, r_hi) + r_lo * (1.0 + r_hi);
    return ldexp(1.0 + poly, @intFromFloat(k));
}

pub fn exp(x: f64) f64 {
    if (isnan(x)) return x;
    return expDdD(x, 0.0);
}

fn expm1D(x: f64) f64 {
    const ax = fabs(x);
    if (ax < 1e-16) return x;
    if (ax < 0.5) {
        var p: f64 = 1.0 / 20922789888000.0;
        p = fma(p, x, 1.0 / 1307674368000.0);
        p = fma(p, x, 1.0 / 87178291200.0);
        p = fma(p, x, 1.0 / 6227020800.0);
        p = fma(p, x, 1.0 / 479001600.0);
        p = fma(p, x, 1.0 / 39916800.0);
        p = fma(p, x, 1.0 / 3628800.0);
        p = fma(p, x, 1.0 / 362880.0);
        p = fma(p, x, 1.0 / 40320.0);
        p = fma(p, x, 1.0 / 5040.0);
        p = fma(p, x, 1.0 / 720.0);
        p = fma(p, x, 1.0 / 120.0);
        p = fma(p, x, 1.0 / 24.0);
        p = fma(p, x, 1.0 / 6.0);
        p = fma(p, x, 0.5);
        return fma(x * x, p, x);
    }
    return exp(x) - 1.0;
}

pub fn exp2(x: f64) f64 {
    if (isnan(x)) return x;
    if (x > 1024.0) return types.inf_d;
    if (x < -1075.0) return 0.0;
    const k = rint(x);
    const f = x - k;
    const ln2_hi: f64 = 0x1.62e42fefa0000p-1;
    const ln2_lo: f64 = 0x1.cf79abc9e3b3ap-40;
    return ldexp(expDdD(f * ln2_hi, f * ln2_lo), @intFromFloat(k));
}

fn logMDd(x: f64, e_out: *i32, lm_hi_out: *f64, lm_lo_out: *f64) void {
    var u = types.f64ToU64(x);
    var e: i32 = @as(i32, @intCast((u >> 52) & 0x7FF)) - 1023;
    if (e == -1023) {
        u = types.f64ToU64(x * 0x1p54);
        e = @as(i32, @intCast((u >> 52) & 0x7FF)) - 1023 - 54;
    }
    var m = types.u64ToF64((u & 0x000F_FFFF_FFFF_FFFF) | 0x3FF0_0000_0000_0000);
    if (m > 1.4142135623730950488) {
        m *= 0.5;
        e += 1;
    }
    e_out.* = e;
    const num = m - 1.0;
    const den = m + 1.0;
    const dv = den - 1.0;
    const den_lo = (1.0 - (den - dv)) + (m - dv);
    const s = num / den;
    const s_err = (fma(-s, den, num) - s * den_lo) / den;
    const s2_hi = s * s;
    const s2_lo = fma(s, s, -s2_hi) + 2.0 * s * s_err;
    const s3_hi = s * s2_hi;
    const s3_lo = fma(s, s2_hi, -s3_hi) + s * s2_lo + s_err * s2_hi;
    var p: f64 = 1.0 / 23.0;
    p = fma(p, s2_hi, 1.0 / 21.0);
    p = fma(p, s2_hi, 1.0 / 19.0);
    p = fma(p, s2_hi, 1.0 / 17.0);
    p = fma(p, s2_hi, 1.0 / 15.0);
    p = fma(p, s2_hi, 1.0 / 13.0);
    p = fma(p, s2_hi, 1.0 / 11.0);
    p = fma(p, s2_hi, 1.0 / 9.0);
    p = fma(p, s2_hi, 1.0 / 7.0);
    p = fma(p, s2_hi, 1.0 / 5.0);
    const t23_hi: f64 = 0x1.5555555555555p-1;
    const t23_lo: f64 = 0x1.5555555555555p-55;
    const c3_hi = t23_hi * s3_hi;
    const c3_lo = fma(t23_hi, s3_hi, -c3_hi) + t23_hi * s3_lo + t23_lo * s3_hi;
    const tail = (2.0 * s3_hi * s2_hi) * p;
    const v_hi = c3_hi + tail;
    const v_lo = (c3_hi - v_hi) + tail + c3_lo;
    const a_hi = 2.0 * s;
    const u_hi = a_hi + v_hi;
    const u_lo = (a_hi - u_hi) + v_hi + (2.0 * s_err + v_lo);
    const r_hi = u_hi + u_lo;
    lm_hi_out.* = r_hi;
    lm_lo_out.* = (u_hi - r_hi) + u_lo;
}

fn logDdD(x: f64, out_hi: *f64, out_lo: *f64) void {
    var e: i32 = undefined;
    var t_hi: f64 = undefined;
    var t_lo: f64 = undefined;
    logMDd(x, &e, &t_hi, &t_lo);
    const ln2_hi: f64 = 0x1.62e42fefa0000p-1;
    const ln2_lo: f64 = 0x1.cf79abc9e3b3ap-40;
    const e_hi = @as(f64, @floatFromInt(e)) * ln2_hi;
    const e_lo = @as(f64, @floatFromInt(e)) * ln2_lo;
    const sum_hi = e_hi + t_hi;
    const v = sum_hi - e_hi;
    const sum_lo = (e_hi - (sum_hi - v)) + (t_hi - v) + e_lo + t_lo;
    const res_hi = sum_hi + sum_lo;
    const res_lo = (sum_hi - res_hi) + sum_lo;
    out_hi.* = res_hi;
    out_lo.* = res_lo;
}

pub fn log(x: f64) f64 {
    if (isnan(x) or x < 0.0) return types.nan_d;
    if (x == 0.0) return -types.inf_d;
    if (isinf(x)) return types.inf_d;
    var hi: f64 = undefined;
    var lo: f64 = undefined;
    logDdD(x, &hi, &lo);
    return hi;
}

fn log1pD(x: f64) f64 {
    if (isnan(x) or x < -1.0) return types.nan_d;
    if (x == -1.0) return -types.inf_d;
    if (isinf(x)) return types.inf_d;
    const ax = fabs(x);
    if (ax < 1e-16) return x;
    if (ax < 0.2928932188134524) {
        const s = x / (2.0 + x);
        const s2 = s * s;
        var p: f64 = 1.0 / 19.0;
        p = fma(p, s2, 1.0 / 17.0);
        p = fma(p, s2, 1.0 / 15.0);
        p = fma(p, s2, 1.0 / 13.0);
        p = fma(p, s2, 1.0 / 11.0);
        p = fma(p, s2, 1.0 / 9.0);
        p = fma(p, s2, 1.0 / 7.0);
        p = fma(p, s2, 1.0 / 5.0);
        p = fma(p, s2, 1.0 / 3.0);
        return x + s * fma(2.0 * s2, p, -x);
    }
    const u = 1.0 + x;
    const err = if (u >= 2.0) (1.0 - (u - x)) else (x - (u - 1.0));
    var hi: f64 = undefined;
    var lo: f64 = undefined;
    logDdD(u, &hi, &lo);
    return hi + (lo + err / u);
}

pub fn log2(x: f64) f64 {
    if (isnan(x) or x < 0.0) return types.nan_d;
    if (x == 0.0) return -types.inf_d;
    if (isinf(x)) return types.inf_d;
    var e: i32 = undefined;
    var lm_hi: f64 = undefined;
    var lm_lo: f64 = undefined;
    logMDd(x, &e, &lm_hi, &lm_lo);
    const log2e_hi: f64 = 0x1.71547652b82fep+0;
    const log2e_lo: f64 = 0x1.777d0ffda0d24p-56;
    const f_hi = lm_hi * log2e_hi;
    const f_lo = fma(lm_hi, log2e_hi, -f_hi) + lm_hi * log2e_lo + lm_lo * log2e_hi;
    const ef: f64 = @floatFromInt(e);
    const sum_hi = ef + f_hi;
    const v = sum_hi - ef;
    const sum_lo = (ef - (sum_hi - v)) + (f_hi - v) + f_lo;
    return sum_hi + sum_lo;
}

pub fn log10(x: f64) f64 {
    if (isnan(x) or x < 0.0) return types.nan_d;
    if (x == 0.0) return -types.inf_d;
    if (isinf(x)) return types.inf_d;
    var e: i32 = undefined;
    var lm_hi: f64 = undefined;
    var lm_lo: f64 = undefined;
    logMDd(x, &e, &lm_hi, &lm_lo);
    const log10e_hi: f64 = 0x1.bcb7b1526e50ep-2;
    const log10e_lo: f64 = 0x1.95355baaafad3p-57;
    const log10_2_hi: f64 = 0x1.34413509f79ffp-2;
    const log10_2_lo: f64 = -0x1.9dc1da994fd21p-59;
    const ef: f64 = @floatFromInt(e);
    const e_hi = ef * log10_2_hi;
    const e_lo = fma(ef, log10_2_hi, -e_hi) + ef * log10_2_lo;
    const f_hi = lm_hi * log10e_hi;
    const f_lo = fma(lm_hi, log10e_hi, -f_hi) + lm_hi * log10e_lo + lm_lo * log10e_hi;
    const sum_hi = e_hi + f_hi;
    const v = sum_hi - e_hi;
    const sum_lo = (e_hi - (sum_hi - v)) + (f_hi - v) + e_lo + f_lo;
    return sum_hi + sum_lo;
}

pub fn pow(x_in: f64, y: f64) f64 {
    var x = x_in;
    if (y == 0.0 or x == 1.0) return 1.0;
    if (isnan(x) or isnan(y)) return types.nan_d;
    if (y == 1.0) return x;
    if (y == 2.0) return x * x;
    if (y == 0.5 and x > 0.0) return sqrt(x);
    if (x == 0.0) {
        const neg_zero = (types.f64ToU64(x) >> 63) != 0;
        const odd_int = neg_zero and isfinite(y) and (trunc(y) == y) and (fabs(y) < 0x1p53) and ((@as(i64, @intFromFloat(y)) & 1) != 0);
        const r: f64 = if (y > 0.0) 0.0 else types.inf_d;
        return if (odd_int) -r else r;
    }
    if (isinf(x)) {
        const odd_int = (x < 0.0) and isfinite(y) and (trunc(y) == y) and (fabs(y) < 0x1p53) and ((@as(i64, @intFromFloat(y)) & 1) != 0);
        const r: f64 = if (y > 0.0) types.inf_d else 0.0;
        return if (odd_int) -r else r;
    }
    var neg_res = false;
    if (x < 0.0) {
        if (isinf(y)) {
            const ax = -x;
            if (ax == 1.0) return 1.0;
            return if ((ax > 1.0) == (y > 0.0)) types.inf_d else 0.0;
        }
        const yi = trunc(y);
        if (yi != y) return types.nan_d;
        if (fabs(yi) < 0x1p53 and ((@as(i64, @intFromFloat(yi)) & 1) != 0)) neg_res = true;
        x = -x;
    }
    if (isinf(y)) return if ((x > 1.0) == (y > 0.0)) types.inf_d else 0.0;
    var lh: f64 = undefined;
    var ll: f64 = undefined;
    logDdD(x, &lh, &ll);
    const ph = y * lh;
    const pl = fma(y, lh, -ph) + y * ll;
    const r = expDdD(ph, pl);
    return if (neg_res) -r else r;
}

pub fn cbrt(x: f64) f64 {
    if (x == 0.0 or !isfinite(x)) return x;
    var ax = fabs(x);
    var u = types.f64ToU64(ax);
    var e: i32 = @as(i32, @intCast((u >> 52) & 0x7FF)) - 1023;
    if (e == -1023) {
        ax *= 0x1p54;
        u = types.f64ToU64(ax);
        e = @as(i32, @intCast((u >> 52) & 0x7FF)) - 1023 - 54;
    }
    var q: i32 = @divTrunc(e, 3);
    var r: i32 = e - 3 * q;
    if (r < 0) {
        r += 3;
        q -= 1;
    }
    const m = types.u64ToF64((u & 0x000F_FFFF_FFFF_FFFF) | (@as(u64, @intCast(1023 + r)) << 52));
    var y = types.u64ToF64(types.f64ToU64(m) / 3 + 0x2a9f7893e0000000);
    for (0..3) |_| {
        const y3 = y * y * y;
        y *= (y3 + 2.0 * m) / (2.0 * y3 + m);
    }
    const y2_hi = y * y;
    const y2_lo = fma(y, y, -y2_hi);
    const err = fma(y, y2_hi, -m) + y * y2_lo;
    y -= err / (3.0 * y2_hi);
    return copysign(ldexp(y, q), x);
}

fn erfcDenom(ax: f64) f64 {
    const steps: i32 = if (ax < 1.5) 160 else if (ax < 2.2) 100 else 60;
    var cf: f64 = 0.0;
    var n: i32 = steps;
    while (n >= 1) : (n -= 1) {
        cf = (0.5 * @as(f64, @floatFromInt(n))) / (ax + cf);
    }
    return ax + cf;
}

fn erfcPos(ax: f64) f64 {
    const x2_hi = ax * ax;
    const x2_lo = fma(ax, ax, -x2_hi);
    return 0.56418958354775628695 * expDdD(-x2_hi, -x2_lo) / erfcDenom(ax);
}

pub fn erf(x: f64) f64 {
    if (isnan(x)) return x;
    const ax = fabs(x);
    if (ax >= 6.0) return copysign(1.0, x);
    if (ax < 1.5) {
        const x2_hi = ax * ax;
        const x2_lo = fma(ax, ax, -x2_hi);
        const two_x2 = 2.0 * x2_hi;
        var s_val: f64 = 1.0;
        var n: i32 = 28;
        while (n >= 1) : (n -= 1) {
            s_val = fma(s_val, two_x2 / @as(f64, @floatFromInt(2 * n + 1)), 1.0);
        }
        const ax_s = ax * s_val;
        const corr: f64 = if (ax > 0.0) ((x2_lo / (2.0 * ax)) * (1.0 - s_val)) else 0.0;
        const res = 1.12837916709551257390 * expDdD(-x2_hi, 0.0) * (ax_s + corr);
        return copysign(if (res > 1.0) 1.0 else res, x);
    }
    return copysign(1.0 - erfcPos(ax), x);
}

pub fn erfinv(x: f64) f64 {
    if (isnan(x)) return x;
    var ax = fabs(x);
    if (ax == 0.0) return x;
    if (ax > 0x1.fffffffffffffp-1) ax = 0x1.fffffffffffffp-1;
    const one_minus_ax = 1.0 - ax;
    if (one_minus_ax <= 0.1) {
        var lt_hi: f64 = undefined;
        var lt_lo: f64 = undefined;
        logDdD(one_minus_ax, &lt_hi, &lt_lo);
        var y = sqrt(-lt_hi);
        const sqrt_pi_hi: f64 = 0x1.c5bf891b4ef6bp+0;
        const sqrt_pi_lo: f64 = -0x1.618f13eb7ca89p-54;
        for (0..5) |_| {
            const d = erfcDenom(y);
            const sd_hi = sqrt_pi_hi * d;
            const sd_lo = fma(sqrt_pi_hi, d, -sd_hi) + sqrt_pi_lo * d;
            var ld_hi: f64 = undefined;
            var ld_lo: f64 = undefined;
            logDdD(sd_hi, &ld_hi, &ld_lo);
            ld_lo += sd_lo / sd_hi;
            const y2_hi = y * y;
            const y2_lo = fma(y, y, -y2_hi);
            const s1 = -y2_hi - lt_hi;
            const v1 = s1 + y2_hi;
            const e1 = (-y2_hi - (s1 - v1)) + (-lt_hi - v1) - y2_lo - lt_lo;
            const f = (s1 - ld_hi) + (e1 - ld_lo);
            y += f / (2.0 * d);
        }
        return copysign(y, x);
    }
    var w = -log(one_minus_ax * (1.0 + ax));
    var p: f64 = undefined;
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
    } else {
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
    }
    var y = p * ax;
    for (0..3) |_| {
        const err = erf(y) - ax;
        const deriv = 1.12837916709551257390 * exp(-y * y);
        y -= err / deriv;
    }
    return copysign(y, x);
}

pub fn sinh(x: f64) f64 {
    if (isnan(x)) return x;
    const ax = fabs(x);
    if (ax == 0.0) return x;
    if (ax < 22.0) {
        const t = expm1D(ax);
        return copysign(0.5 * (t + t / (t + 1.0)), x);
    }
    if (ax < 709.782712893384) return copysign(0.5 * exp(ax), x);
    if (ax <= 710.4758600739439) {
        const h = exp(0.5 * ax);
        return copysign((0.5 * h) * h, x);
    }
    return copysign(types.inf_d, x);
}

pub fn cosh(x: f64) f64 {
    if (isnan(x)) return x;
    const ax = fabs(x);
    if (ax < 22.0) {
        const e = exp(ax);
        return 0.5 * (e + 1.0 / e);
    }
    if (ax < 709.782712893384) return 0.5 * exp(ax);
    if (ax <= 710.4758600739439) {
        const h = exp(0.5 * ax);
        return (0.5 * h) * h;
    }
    return types.inf_d;
}

pub fn tanh(x: f64) f64 {
    if (isnan(x)) return x;
    const ax = fabs(x);
    if (ax == 0.0) return x;
    if (ax > 20.0) return copysign(1.0, x);
    const t = expm1D(2.0 * ax);
    return copysign(t / (t + 2.0), x);
}

pub fn atanh(x: f64) f64 {
    if (isnan(x)) return x;
    const ax = fabs(x);
    if (ax == 0.0) return x;
    if (ax == 1.0) return copysign(types.inf_d, x);
    if (ax > 1.0) return types.nan_d;
    const arg = if (ax < 0.5) (2.0 * ax + (2.0 * ax * ax) / (1.0 - ax)) else (2.0 * ax / (1.0 - ax));
    return copysign(0.5 * log1pD(arg), x);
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

// ============================================================================
// Fast correctly-rounded (~0.5 ULP) single-precision & SIMD4 transcendentals
// ============================================================================

pub inline fn fastSincosf(x: f32) SinCosF32 {
    if (x == 0.0) return .{ .s = x, .c = 1.0 };
    const ax = fabsf(x);
    if (!(ax <= 100000.0)) {
        const sc = sincos(@floatCast(x));
        return .{ .s = @floatCast(sc.s), .c = @floatCast(sc.c) };
    }
    if (ax <= 0x1.921fb6p+2) {
        const a: f64 = @floatCast(x);
        const q = rint(a * 0x1.45f306dc9c883p-1);
        const t = fma(q, -0x1.921fb54442d18p+0, a);
        const t2 = t * t;
        const t3 = t2 * t;
        const t4 = t2 * t2;
        const t5 = t3 * t2;
        const t6 = t4 * t2;
        const s0 = fma(t3, -0x1.555545995a603p-3, t);
        const s1 = fma(t2, -0x1.994eb3774cf24p-13, 0x1.1107605230bc4p-7);
        const sv = fma(t5, s1, s0);
        const c0 = fma(t2, -0x1.ffffffd0c621cp-2, 1.0);
        const c1 = fma(t4, 0x1.55553e1068f19p-5, c0);
        const c2 = fma(t2, 0x1.99343027bf8c3p-16, -0x1.6c087e89a359dp-10);
        const cv = fma(t6, c2, c1);
        const sf: f32 = @floatCast(sv);
        const cf: f32 = @floatCast(cv);
        const qi: i32 = @intFromFloat(q);
        return switch (qi & 3) {
            0 => .{ .s = sf, .c = cf },
            1 => .{ .s = cf, .c = -sf },
            2 => .{ .s = -sf, .c = -cf },
            else => .{ .s = -cf, .c = sf },
        };
    }
    const xd: f64 = @floatCast(x);
    const kd = rint(xd * 0.636619772367581343075535053490057448);
    const pi2_hi: f64 = 0x1.921fb54442d18p+0;
    const pi2_lo: f64 = 0x1.1a62633145c07p-54;
    const r = fma(-kd, pi2_lo, fma(-kd, pi2_hi, xd));
    const r2 = r * r;
    const ps = fma(fma(fma(fma(2.755731922398589e-6, r2, -1.984126984126984e-4), r2, 8.333333333333333e-3), r2, -1.6666666666666666e-1), r * r2, r);
    const pc = fma(fma(fma(fma(-2.755731922398589e-7, r2, 2.480158730158730e-5), r2, -1.388888888888889e-3), r2, 4.1666666666666664e-2), r2 * r2, fma(-0.5, r2, 1.0));
    const q: i32 = @intFromFloat(kd);
    const sw = (q & 1) != 0;
    const s0: f32 = @floatCast(if (sw) pc else ps);
    const c0: f32 = @floatCast(if (sw) ps else pc);
    const sm: u32 = @as(u32, @intCast(q & 2)) << 30;
    const cm: u32 = @as(u32, @intCast((q + 1) & 2)) << 30;
    return .{
        .s = types.u32ToF32(types.f32ToU32(s0) ^ sm),
        .c = types.u32ToF32(types.f32ToU32(c0) ^ cm),
    };
}

pub fn sincosf(x: f32) SinCosF32 {
    return fastSincosf(x);
}
pub fn sinf(x: f32) f32 {
    return fastSincosf(x).s;
}
pub fn cosf(x: f32) f32 {
    return fastSincosf(x).c;
}
pub fn tanf(x: f32) f32 {
    const sc = fastSincosf(x);
    return sc.s / sc.c;
}

inline fn fastAtanDForF32(x: f64) f64 {
    const ax = fabs(x);
    var t: f64 = undefined;
    var base: f64 = undefined;
    if (ax > 2.4142135623730950488) {
        t = -1.0 / ax;
        base = 0.5 * types.pi_d;
    } else if (ax > 0.4142135623730950488) {
        t = (ax - 1.0) / (ax + 1.0);
        base = 0.25 * types.pi_d;
    } else {
        t = ax;
        base = 0.0;
    }
    const t2 = t * t;
    var p: f64 = 1.0 / 17.0;
    p = fma(p, t2, -1.0 / 15.0);
    p = fma(p, t2, 1.0 / 13.0);
    p = fma(p, t2, -1.0 / 11.0);
    p = fma(p, t2, 1.0 / 9.0);
    p = fma(p, t2, -1.0 / 7.0);
    p = fma(p, t2, 1.0 / 5.0);
    p = fma(p, t2, -1.0 / 3.0);
    const r = base + fma(t * t2, p, t);
    return copysign(r, x);
}

pub fn atanf(x: f32) f32 {
    if (isnanf(x)) return x;
    if (x == 0.0) return x;
    if (isinff(x)) return copysignf(1.57079632679489661923, x);
    return @floatCast(fastAtanDForF32(@floatCast(x)));
}

pub fn atan2f(y: f32, x: f32) f32 {
    if (isnanf(x) or isnanf(y)) return std.math.nan(f32);
    const pi_f: f32 = 3.14159265358979323846;
    const pi2_f: f32 = 1.57079632679489661923;
    if (y == 0.0) {
        if ((types.f32ToU32(x) >> 31) != 0) return copysignf(pi_f, y);
        return y;
    }
    if (x == 0.0) return copysignf(pi2_f, y);
    if (isinff(x) or isinff(y)) {
        if (isinff(x) and isinff(y)) return copysignf(if (x < 0.0) 0.75 * pi_f else 0.25 * pi_f, y);
        if (isinff(x)) return if (x < 0.0) copysignf(pi_f, y) else copysignf(0.0, y);
        return copysignf(pi2_f, y);
    }
    if (x > 0.0) return @floatCast(fastAtanDForF32(@as(f64, @floatCast(y)) / @as(f64, @floatCast(x))));
    const a = fastAtanDForF32(@as(f64, @floatCast(y)) / @as(f64, @floatCast(x)));
    return @floatCast(if (y > 0.0) (a + types.pi_d) else (a - types.pi_d));
}

pub fn asinf(x: f32) f32 {
    if (isnanf(x) or x < -1.0 or x > 1.0) return std.math.nan(f32);
    if (x == 1.0) return 1.57079632679489661923;
    if (x == -1.0) return -1.57079632679489661923;
    const xd: f64 = @floatCast(x);
    return @floatCast(fastAtanDForF32(xd / sqrt((1.0 - xd) * (1.0 + xd))));
}

pub fn acosf(x: f32) f32 {
    if (isnanf(x) or x < -1.0 or x > 1.0) return std.math.nan(f32);
    if (x == 1.0) return 0.0;
    if (x == -1.0) return 3.14159265358979323846;
    const xd: f64 = @floatCast(x);
    const s = sqrt((1.0 - xd) * (1.0 + xd));
    if (xd > 0.0) return @floatCast(fastAtanDForF32(s / xd));
    if (xd < 0.0) return @floatCast(fastAtanDForF32(s / xd) + types.pi_d);
    return 1.57079632679489661923;
}

pub fn expf(x: f32) f32 {
    if (isnanf(x)) return x;
    if (x > 88.72283905) return std.math.inf(f32);
    if (x < -103.972077) return 0.0;
    const xd: f64 = @floatCast(x);
    const k = rint(xd * 1.44269504088896340736);
    const r = fma(-k, 0.693147180559945309417232121458176568, xd);
    var p: f64 = 1.0 / 5040.0;
    p = fma(p, r, 1.0 / 720.0);
    p = fma(p, r, 1.0 / 120.0);
    p = fma(p, r, 1.0 / 24.0);
    p = fma(p, r, 1.0 / 6.0);
    p = fma(p, r, 0.5);
    p = fma(p, r, 1.0);
    p = fma(p, r, 1.0);
    const scale = types.u64ToF64(@as(u64, @intCast(@as(i32, @intFromFloat(k)) + 1023)) << 52);
    return @floatCast(p * scale);
}

pub fn exp2f(x: f32) f32 {
    if (isnanf(x)) return x;
    if (x > 128.0) return std.math.inf(f32);
    if (x < -150.0) return 0.0;
    const xd: f64 = @floatCast(x);
    const k = rint(xd);
    const r = (xd - k) * 0.693147180559945309417232121458176568;
    var p: f64 = 1.0 / 5040.0;
    p = fma(p, r, 1.0 / 720.0);
    p = fma(p, r, 1.0 / 120.0);
    p = fma(p, r, 1.0 / 24.0);
    p = fma(p, r, 1.0 / 6.0);
    p = fma(p, r, 0.5);
    p = fma(p, r, 1.0);
    p = fma(p, r, 1.0);
    const scale = types.u64ToF64(@as(u64, @intCast(@as(i32, @intFromFloat(k)) + 1023)) << 52);
    return @floatCast(p * scale);
}

inline fn fastLogDForF32(x: f32) f64 {
    const u = types.f64ToU64(@floatCast(x));
    var e: i32 = @as(i32, @intCast((u >> 52) & 0x7FF)) - 1023;
    var m = types.u64ToF64((u & 0x000F_FFFF_FFFF_FFFF) | 0x3FF0_0000_0000_0000);
    if (m > 1.4142135623730950488) {
        m *= 0.5;
        e += 1;
    }
    const s = (m - 1.0) / (m + 1.0);
    const s2 = s * s;
    const p = fma(fma(fma(fma(1.0 / 9.0, s2, 1.0 / 7.0), s2, 0.2), s2, 1.0 / 3.0), s2, 1.0);
    return fma(@floatFromInt(e), 0.693147180559945309417232121458176568, 2.0 * s * p);
}

pub fn logf(x: f32) f32 {
    if (isnanf(x) or x < 0.0) return std.math.nan(f32);
    if (x == 0.0) return -std.math.inf(f32);
    if (isinff(x)) return std.math.inf(f32);
    return @floatCast(fastLogDForF32(x));
}

pub fn log2f(x: f32) f32 {
    if (isnanf(x) or x < 0.0) return std.math.nan(f32);
    if (x == 0.0) return -std.math.inf(f32);
    if (isinff(x)) return std.math.inf(f32);
    return @floatCast(fastLogDForF32(x) * 1.44269504088896340736);
}

pub fn log10f(x: f32) f32 {
    if (isnanf(x) or x < 0.0) return std.math.nan(f32);
    if (x == 0.0) return -std.math.inf(f32);
    if (isinff(x)) return std.math.inf(f32);
    return @floatCast(fastLogDForF32(x) * 0.43429448190325182765);
}

pub fn powf(x: f32, y: f32) f32 {
    return @floatCast(pow(@floatCast(x), @floatCast(y)));
}
pub fn cbrtf(x: f32) f32 {
    return @floatCast(cbrt(@floatCast(x)));
}
pub fn erff(x: f32) f32 {
    return @floatCast(erf(@floatCast(x)));
}
pub fn erfinvf(x: f32) f32 {
    return @floatCast(erfinv(@floatCast(x)));
}
pub fn sinhf(x: f32) f32 {
    return @floatCast(sinh(@floatCast(x)));
}
pub fn coshf(x: f32) f32 {
    return @floatCast(cosh(@floatCast(x)));
}
pub fn tanhf(x: f32) f32 {
    return @floatCast(tanh(@floatCast(x)));
}

pub fn atanhf(x: f32) f32 {
    const a = fabsf(x);
    if (a < 0x1p-12) return x;
    if (a > 1.0) return std.math.nan(f32);
    if (a == 1.0) return copysignf(std.math.inf(f32), x);
    const twice = 2.0 * a;
    const delta = if (a < 0.5) (twice + (twice * a) / (1.0 - a)) else (twice / (1.0 - a));
    const value: f32 = 0.5 * @as(f32, @floatCast(log(1.0 + @as(f64, @floatCast(delta)))));
    return copysignf(value, x);
}

pub fn hypotf(x: f32, y: f32) f32 {
    if (isinff(x) or isinff(y)) return std.math.inf(f32);
    if (isnanf(x) or isnanf(y)) return std.math.nan(f32);
    const a: f64 = @floatCast(x);
    const b: f64 = @floatCast(y);
    return @floatCast(sqrt(a * a + b * b));
}

pub inline fn exp4f(x: f32x4) f32x4 {
    const lo: f32x4 = @splat(-103.972077);
    const hi: f32x4 = @splat(88.72283905);
    const in_range = (x >= lo) & (x <= hi);
    if (!@reduce(.And, in_range)) {
        return .{ expf(x[0]), expf(x[1]), expf(x[2]), expf(x[3]) };
    }
    const xd: f64x4 = @floatCast(x);
    const k: f64x4 = .{
        rint(xd[0] * 1.44269504088896340736),
        rint(xd[1] * 1.44269504088896340736),
        rint(xd[2] * 1.44269504088896340736),
        rint(xd[3] * 1.44269504088896340736),
    };
    const ln2: f64x4 = @splat(0.693147180559945309417232121458176568);
    const r = @mulAdd(f64x4, -k, ln2, xd);
    var p: f64x4 = @splat(1.0 / 5040.0);
    p = @mulAdd(f64x4, p, r, @splat(1.0 / 720.0));
    p = @mulAdd(f64x4, p, r, @splat(1.0 / 120.0));
    p = @mulAdd(f64x4, p, r, @splat(1.0 / 24.0));
    p = @mulAdd(f64x4, p, r, @splat(1.0 / 6.0));
    p = @mulAdd(f64x4, p, r, @splat(0.5));
    p = @mulAdd(f64x4, p, r, @splat(1.0));
    p = @mulAdd(f64x4, p, r, @splat(1.0));
    const ki: i32x4 = @intFromFloat(k);
    const biased: u64x4 = @intCast(ki + @as(i32x4, @splat(1023)));
    const scale: f64x4 = @bitCast(biased << @as(@Vector(4, u6), @splat(52)));
    return @floatCast(p * scale);
}

pub inline fn fastLogf(x: f32) f32 {
    return logf(x);
}

pub inline fn fastLog4f(x: f32x4) f32x4 {
    return .{ logf(x[0]), logf(x[1]), logf(x[2]), logf(x[3]) };
}

// ============================================================================
// Precision-generic Float math dispatch (FP32 or FP64)
// ============================================================================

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
pub inline fn cfExp2(x: Float) Float {
    return if (types.float_as_double) exp2(x) else exp2f(x);
}
pub inline fn cfLog(x: Float) Float {
    return if (types.float_as_double) log(x) else logf(x);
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
