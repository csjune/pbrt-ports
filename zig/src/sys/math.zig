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

const tab = @import("sampling_tables.zig");

// Rotate a high/low phase pair by at most 1/256 radian. Retain the low
// reduction part separately for sine, especially for near-axial angles.
fn reducedPhase(a: f64, b: f64) SinCosF64 {
    const u = fabs(a);
    const e = if (a < 0) -b else b;
    const k = rint(u * 128);
    const row = &tab.phases[@intFromFloat(k)];
    var h = u - k * 0x1p-7;
    var z = h * h;
    const sv = if (u < 0.126) small: {
        const v = u * u;
        var p = tab.sin_tail[4];
        inline for (0..4) |i| p = fma(p, v, tab.sin_tail[3 - i]);
        break :small u + fma(v, fma(u, p, -0.5 * e), e);
    } else rotate: {
        const st = h + fma(h * z, fma(z, fma(z, -1.0 / 5040.0, 1.0 / 120.0), -1.0 / 6.0), e);
        const ct = fma(z, fma(z, fma(z, 1.0 / 720.0, -1.0 / 24.0), 0.5), h * e);
        const f = fma(-row[0], ct, fma(st, row[3], row[1]));
        break :rotate row[0] + fma(st, row[2], f);
    };
    h += e;
    z = h * h;
    const st = fma(h * z, fma(z, fma(z, -1.0 / 5040.0, 1.0 / 120.0), -1.0 / 6.0), h);
    const ct = z * fma(z, fma(z, 1.0 / 720.0, -1.0 / 24.0), 0.5);
    const f = fma(-row[2], ct, fma(-st, row[1], row[3]));
    return .{ .s = copysign(sv, a), .c = row[2] + fma(-st, row[0], f) };
}

fn asinCorrection(z: f64) f64 {
    var p = tab.asin_tail[5];
    inline for (0..5) |i| p = fma(p, z, tab.asin_tail[4 - i]);
    return p;
}

// Chord half-angle: only |x| < 1. Near the branch point carry the
// square-root residual into the subtraction from pi/2.
fn chordAsin(x: f64) f64 {
    const u = fabs(x);
    if (u < 0.125) {
        const z = u * u;
        return copysign(fma(z * u, asinCorrection(z), u), x);
    }
    if (u < 0.96875) {
        const n: usize = @intFromFloat(u * 256);
        const row = &tab.chords[n - 32];
        const d = u - (@as(f64, @floatFromInt(n)) + 0.5) * 0x1p-8;
        var p = row[11];
        inline for (0..8) |i| p = fma(p, d, row[10 - i]);
        return copysign(row[0] + fma(d, row[2], fma(d * d, p, row[1])), x);
    }
    const z = (1 - u) * 0.5;
    const h = sqrt(z);
    const w = fma(-h, h, z) / (h + h);
    const s = 0x1.921fb54442d18p0 - 2 * h;
    const t = (0x1.921fb54442d18p0 - s) - 2 * h;
    const tail = fma(h * z, asinCorrection(z), w);
    return copysign(s + ((t + 0x1.1a62633145c07p-54) - 2 * tail), x);
}

// Adapted from Arm optimized-routines v23.01, MIT (data/math/Arm-LICENSE.txt).
// Copyright (c) 2018-2019, Arm Limited. Positive normal inputs only.
fn normalLog(x: f64) f64 {
    if (x >= 0.9375 and x < 0x1.109p0) {
        const t = x - 1;
        const r = t * t;
        const q = r * t;
        const a = tab.log_near_one;
        const p = fma(q, a[10], fma(r, a[9], fma(t, a[8], a[7])));
        const v = fma(q, p, fma(r, a[6], fma(t, a[5], a[4])));
        const y = fma(q, v, fma(r, a[3], fma(t, a[2], a[1])));
        const u = 0x1p27 * t;
        const h = t + u - u;
        const d = -0.5 * h * h;
        const big = t + d;
        return big + fma(q, y, fma(-0.5 * (t - h), h + t, t - big + d));
    }
    const bits = types.f64ToU64(x);
    const diff = bits -% 0x3fe6000000000000;
    const k: f64 = @floatFromInt(@as(i64, @bitCast(diff)) >> 52);
    const row = tab.log_centers[(diff >> 45) & 127];
    const m = types.u64ToF64(bits -% (diff & 0xfff0000000000000));
    const r = fma(m, row[0], -1);
    const s = r * r;
    const v = fma(k, 0x1.62e42fefa3800p-1, row[1]);
    const y = v + r;
    const z = fma(k, 0x1.ef35793c76730p-45, v - y + r);
    const a = tab.log_poly;
    const q = fma(s, fma(r, a[4], a[3]), fma(r, a[2], a[1]));
    return y + fma(s, fma(r, q, a[0]), z);
}

pub fn sincos(x: f64) SinCosF64 {
    if (!isfinite(x)) return .{ .s = types.nan_d, .c = types.nan_d };
    if (x == 0.0) return .{ .s = x, .c = 1.0 };
    var r_hi: f64 = undefined;
    var r_lo: f64 = undefined;
    const phase = types.float_as_double and fabs(x) <= 3 * types.pi_d;
    if (phase and fabs(x) < 0x1.b6p-1) return reducedPhase(x, 0);
    if (phase and fabs(x) < 0x1.368fdp1) {
        const a = 0x1.921fb54442d18p0 - fabs(x);
        const b = 0x1.1a62633145c07p-54;
        const h = a + b;
        const sc = reducedPhase(h, (a - h) + b);
        return .{ .s = copysign(sc.c, x), .c = sc.s };
    }
    const q = reducePi2(x, &r_hi, &r_lo);
    const sc = if (phase) reducedPhase(r_hi, r_lo) else SinCosF64{ .s = kernelSin(r_hi, r_lo), .c = kernelCos(r_hi, r_lo) };
    const sr = sc.s;
    const cr = sc.c;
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
    if (types.float_as_double) return chordAsin(x);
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
    if (types.float_as_double and x >= 0x1p-1022) return normalLog(x);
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

const logf_invc = [128]f64{
    0x1.6d1a62681c861p+0, 0x1.6b1490aa31a3dp+0, 0x1.691473a88d0c0p+0, 0x1.6719f3601671ap+0,
    0x1.6524f853b4aa3p+0, 0x1.63356b88ac0dep+0, 0x1.614b36831ae94p+0, 0x1.5f66434292dfcp+0,
    0x1.5d867c3ece2a5p+0, 0x1.5babcc647fa91p+0, 0x1.59d61f123ccaap+0, 0x1.5805601580560p+0,
    0x1.56397ba7c52e2p+0, 0x1.54725e6bb82fep+0, 0x1.52aff56a8054bp+0, 0x1.50f22e111c4c5p+0,
    0x1.4f38f62dd4c9bp+0, 0x1.4d843bedc2c4cp+0, 0x1.4bd3edda68fe1p+0, 0x1.4a27fad76014ap+0,
    0x1.4880522014880p+0, 0x1.46dce34596066p+0, 0x1.453d9e2c776cap+0, 0x1.43a2730abee4dp+0,
    0x1.420b5265e5951p+0, 0x1.40782d10e6566p+0, 0x1.3ee8f42a5af07p+0, 0x1.3d5d991aa75c6p+0,
    0x1.3bd60d9232955p+0, 0x1.3a524387ac822p+0, 0x1.38d22d366088ep+0, 0x1.3755bd1c945eep+0,
    0x1.35dce5f9f2af8p+0, 0x1.34679ace01346p+0, 0x1.32f5ced6a1dfap+0, 0x1.3187758e9ebb6p+0,
    0x1.301c82ac40260p+0, 0x1.2eb4ea1fed14bp+0, 0x1.2d50a012d50a0p+0, 0x1.2bef98e5a3711p+0,
    0x1.2a91c92f3c105p+0, 0x1.293725bb804a5p+0, 0x1.27dfa38a1ce4dp+0, 0x1.268b37cd60127p+0,
    0x1.2539d7e9177b2p+0, 0x1.23eb79717605bp+0, 0x1.22a0122a0122ap+0, 0x1.21579804855e6p+0,
    0x1.2012012012012p+0, 0x1.1ecf43c7fb84cp+0, 0x1.1d8f5672e4abdp+0, 0x1.1c522fc1ce059p+0,
    0x1.1b17c67f2bae3p+0, 0x1.19e0119e0119ep+0, 0x1.18ab083902bdbp+0, 0x1.1778a191bd684p+0,
    0x1.1648d50fc3201p+0, 0x1.151b9a3fdd5c9p+0, 0x1.13f0e8d344724p+0, 0x1.12c8b89edc0acp+0,
    0x1.11a3019a74826p+0, 0x1.107fbbe011080p+0, 0x1.0f5edfab325a2p+0, 0x1.0e40655826011p+0,
    0x1.0d24456359e3ap+0, 0x1.0c0a7868b4171p+0, 0x1.0af2f722eecb5p+0, 0x1.09ddba6af8360p+0,
    0x1.08cabb37565e2p+0, 0x1.07b9f29b8eae2p+0, 0x1.06ab59c7912fbp+0, 0x1.059eea0727586p+0,
    0x1.04949cc1664c5p+0, 0x1.038c6b78247fcp+0, 0x1.02864fc7729e9p+0, 0x1.0182436517a37p+0,
    0x1.0080402010080p+0, 0x1.0000000000000p+0, 0x1.fa11caa01fa12p-1, 0x1.f6310aca0dbb5p-1,
    0x1.f25f644230ab5p-1, 0x1.ee9c7f8458e02p-1, 0x1.eae807aba01ebp-1, 0x1.e741aa59750e4p-1,
    0x1.e3a9179dc1a73p-1, 0x1.e01e01e01e01ep-1, 0x1.dca01dca01dcap-1, 0x1.d92f2231e7f8ap-1,
    0x1.d5cac807572b2p-1, 0x1.d272ca3fc5b1ap-1, 0x1.cf26e5c44bfc6p-1, 0x1.cbe6d9601cbe7p-1,
    0x1.c8b265afb8a42p-1, 0x1.c5894d10d4986p-1, 0x1.c26b5392ea01cp-1, 0x1.bf583ee868d8bp-1,
    0x1.bc4fd65883e7bp-1, 0x1.b951e2b18ff23p-1, 0x1.b65e2e3beee05p-1, 0x1.b37484ad806cep-1,
    0x1.b094b31d922a4p-1, 0x1.adbe87f94905ep-1, 0x1.aaf1d2f87ebfdp-1, 0x1.a82e65130e159p-1,
    0x1.a574107688a4ap-1, 0x1.a2c2a87c51ca0p-1, 0x1.a01a01a01a01ap-1, 0x1.9d79f176b682dp-1,
    0x1.9ae24ea5510dap-1, 0x1.9852f0d8ec0ffp-1, 0x1.95cbb0be377aep-1, 0x1.934c67f9b2ce6p-1,
    0x1.90d4f120190d5p-1, 0x1.8e6527af1373fp-1, 0x1.8bfce8062ff3ap-1, 0x1.899c0f601899cp-1,
    0x1.87427bcc092b9p-1, 0x1.84f00c2780614p-1, 0x1.82a4a0182a4a0p-1, 0x1.8060180601806p-1,
    0x1.7e225515a4f1dp-1, 0x1.7beb3922e017cp-1, 0x1.79baa6bb6398bp-1, 0x1.77908119ac60dp-1,
    0x1.756cac201756dp-1, 0x1.734f0c541fe8dp-1, 0x1.713786d9c7c09p-1, 0x1.6f26016f26017p-1,
};

const logf_logc = [128]f64{
    -0x1.6b85b4cffa3fdp-2, -0x1.65d558d4ce00bp-2, -0x1.602d08af091ecp-2, -0x1.5a8cadbbedfa1p-2,
    -0x1.54f431b7be1a8p-2, -0x1.4f637ebba9810p-2, -0x1.49da7f3bcc420p-2, -0x1.44591e0539f49p-2,
    -0x1.3edf463c1683ep-2, -0x1.396ce359bbf53p-2, -0x1.3401e12aecba0p-2, -0x1.2e9e2bce12286p-2,
    -0x1.2941afb186b7cp-2, -0x1.23ec5991eba49p-2, -0x1.1e9e1678899f5p-2, -0x1.1956d3b9bc2f9p-2,
    -0x1.14167ef367784p-2, -0x1.0edd060b78082p-2, -0x1.09aa572e6c6d4p-2, -0x1.047e60cde83b7p-2,
    -0x1.feb2233ea07cbp-3, -0x1.f474b134df228p-3, -0x1.ea4449f04aaf5p-3, -0x1.e020cc6235ab5p-3,
    -0x1.d60a17f903514p-3, -0x1.cc000c9db3c52p-3, -0x1.c2028ab17f9b5p-3, -0x1.b811730b823d4p-3,
    -0x1.ae2ca6f672bd8p-3, -0x1.a454082e6ab03p-3, -0x1.9a8778debaa3ap-3, -0x1.90c6db9fcbcdbp-3,
    -0x1.871213750e994p-3, -0x1.7d6903caf5acdp-3, -0x1.73cb9074fd14dp-3, -0x1.6a399dabbd383p-3,
    -0x1.60b3100b09474p-3, -0x1.5737cc9018cddp-3, -0x1.4dc7b897bc1c7p-3, -0x1.4462b9dc9b3dcp-3,
    -0x1.3b08b6757f2a7p-3, -0x1.31b994d3a4f86p-3, -0x1.28753bc11aba2p-3, -0x1.1f3b925f25d44p-3,
    -0x1.160c8024b27b0p-3, -0x1.0ce7ecdccc28bp-3, -0x1.03cdc0a51ec0dp-3, -0x1.f57bc7d9005dbp-4,
    -0x1.e3707ee30487bp-4, -0x1.d179788219362p-4, -0x1.bf968769fca18p-4, -0x1.adc77ee5aea8ep-4,
    -0x1.9c0c32d4d254dp-4, -0x1.8a6477a91dc29p-4, -0x1.78d02263d82d7p-4, -0x1.674f089365a78p-4,
    -0x1.55e10050e0382p-4, -0x1.4485e03dbdfb0p-4, -0x1.333d7f8183f4ap-4, -0x1.2207b5c7854a1p-4,
    -0x1.10e45b3cae829p-4, -0x1.ffa6911ab9309p-5, -0x1.dda8adc67ee59p-5, -0x1.bbcebfc68f424p-5,
    -0x1.9a187b573de81p-5, -0x1.788595a3577c8p-5, -0x1.5715c4c03cee1p-5, -0x1.35c8bfaa13069p-5,
    -0x1.149e3e4005a8dp-5, -0x1.e72bf2813ce6ap-6, -0x1.a55f548c5c427p-6, -0x1.63d6178690bbep-6,
    -0x1.228fb1fea2e0ap-6, -0x1.c317384c75f0dp-7, -0x1.41929f968330cp-7, -0x1.8121214586b02p-8,
    -0x1.0040155d5881ep-9,  0x0.0p+0,               0x1.7dc475f810a69p-7,  0x1.3cea44346a584p-6,
    0x1.b9fc027af919ap-6,   0x1.1b0d98923d97fp-5,   0x1.58a5bafc8e4d3p-5,  0x1.95c830ec8e3f2p-5,
    0x1.d276b8adb0b56p-5,   0x1.075983598e471p-4,   0x1.253f62f0a1417p-4,  0x1.42edcbea646eep-4,
    0x1.60658a93750c4p-4,   0x1.7da766d7b12d0p-4,   0x1.9ab42462033aep-4,  0x1.b78c82bb0eda0p-4,
    0x1.d4313d66cb35dp-4,   0x1.f0a30c01162a4p-4,   0x1.0671512ca596fp-3,  0x1.14785846742acp-3,
    0x1.2266f190a5acdp-3,   0x1.303d718e47fd5p-3,   0x1.3dfc2b0ecc62ap-3,  0x1.4ba36f39a55e5p-3,
    0x1.59338d9982085p-3,   0x1.66acd4272ad51p-3,   0x1.740f8f54037a3p-3,  0x1.815c0a14357e9p-3,
    0x1.8e928de886d41p-3,   0x1.9bb362e7dfb85p-3,   0x1.a8becfc882f19p-3,  0x1.b5b519e8fb5a6p-3,
    0x1.c2968558c18c2p-3,   0x1.cf6354e09c5ddp-3,   0x1.dc1bca0abec7bp-3,  0x1.e8c0252aa5a60p-3,
    0x1.f550a564b7b37p-3,   0x1.00e6c45ad501dp-2,   0x1.071b85fcd590dp-2,  0x1.0d46b579ab74bp-2,
    0x1.136870293a8b0p-2,   0x1.1980d2dd4236fp-2,   0x1.1f8ff9e48a2f3p-2,  0x1.2596010df763ap-2,
    0x1.2b9303ab89d25p-2,   0x1.31871c9544185p-2,   0x1.3772662bfd85cp-2,  0x1.3d54fa5c1f710p-2,
    0x1.432ef2a04e813p-2,   0x1.49006804009d0p-2,   0x1.4ec9732600269p-2,  0x1.548a2c3add263p-2,
};

const exp2f_tab = [64]f64{
    0x1.0000000000000p+0, 0x1.02c9a3e778061p+0, 0x1.059b0d3158574p+0, 0x1.0874518759bc8p+0,
    0x1.0b5586cf9890fp+0, 0x1.0e3ec32d3d1a2p+0, 0x1.11301d0125b51p+0, 0x1.1429aaea92de0p+0,
    0x1.172b83c7d517bp+0, 0x1.1a35beb6fcb75p+0, 0x1.1d4873168b9aap+0, 0x1.2063b88628cd6p+0,
    0x1.2387a6e756238p+0, 0x1.26b4565e27cddp+0, 0x1.29e9df51fdee1p+0, 0x1.2d285a6e4030bp+0,
    0x1.306fe0a31b715p+0, 0x1.33c08b26416ffp+0, 0x1.371a7373aa9cbp+0, 0x1.3a7db34e59ff7p+0,
    0x1.3dea64c123422p+0, 0x1.4160a21f72e2ap+0, 0x1.44e086061892dp+0, 0x1.486a2b5c13cd0p+0,
    0x1.4bfdad5362a27p+0, 0x1.4f9b2769d2ca7p+0, 0x1.5342b569d4f82p+0, 0x1.56f4736b527dap+0,
    0x1.5ab07dd485429p+0, 0x1.5e76f15ad2148p+0, 0x1.6247eb03a5585p+0, 0x1.6623882552225p+0,
    0x1.6a09e667f3bcdp+0, 0x1.6dfb23c651a2fp+0, 0x1.71f75e8ec5f74p+0, 0x1.75feb564267c9p+0,
    0x1.7a11473eb0187p+0, 0x1.7e2f336cf4e62p+0, 0x1.82589994cce13p+0, 0x1.868d99b4492edp+0,
    0x1.8ace5422aa0dbp+0, 0x1.8f1ae99157736p+0, 0x1.93737b0cdc5e5p+0, 0x1.97d829fde4e50p+0,
    0x1.9c49182a3f090p+0, 0x1.a0c667b5de565p+0, 0x1.a5503b23e255dp+0, 0x1.a9e6b5579fdbfp+0,
    0x1.ae89f995ad3adp+0, 0x1.b33a2b84f15fbp+0, 0x1.b7f76f2fb5e47p+0, 0x1.bcc1e904bc1d2p+0,
    0x1.c199bdd85529cp+0, 0x1.c67f12e57d14bp+0, 0x1.cb720dcef9069p+0, 0x1.d072d4a07897cp+0,
    0x1.d5818dcfba487p+0, 0x1.da9e603db3285p+0, 0x1.dfc97337b9b5fp+0, 0x1.e502ee78b3ff6p+0,
    0x1.ea4afa2a490dap+0, 0x1.efa1bee615a27p+0, 0x1.f50765b6e4540p+0, 0x1.fa7c1819e90d8p+0,
};

inline fn fastSinReducedF32(t: f64, t2: f64) f32 {
    const t3 = t2 * t;
    const t5 = t3 * t2;
    const s0 = fma(t3, -0x1.555545995a603p-3, t);
    const s1 = fma(t2, -0x1.994eb3774cf24p-13, 0x1.1107605230bc4p-7);
    return @floatCast(fma(t5, s1, s0));
}

inline fn fastCosReducedF32(t2: f64) f32 {
    const t4 = t2 * t2;
    const t6 = t4 * t2;
    const c0 = fma(t2, -0x1.ffffffd0c621cp-2, 1.0);
    const c1 = fma(t4, 0x1.55553e1068f19p-5, c0);
    const c2 = fma(t2, 0x1.99343027bf8c3p-16, -0x1.6c087e89a359dp-10);
    return @floatCast(fma(t6, c2, c1));
}

pub fn sincosf(x: f32) SinCosF32 {
    return fastSincosf(x);
}
pub fn sinf(x: f32) f32 {
    if (x == 0.0) return x;
    const ax = fabsf(x);
    if (ax <= 0x1.921fb6p+2) {
        const a: f64 = @floatCast(x);
        const q = rint(a * 0x1.45f306dc9c883p-1);
        const t = fma(q, -0x1.921fb54442d18p+0, a);
        const t2 = t * t;
        const qi: i32 = @intFromFloat(q);
        const v = if ((qi & 1) != 0) fastCosReducedF32(t2) else fastSinReducedF32(t, t2);
        return if ((qi & 2) != 0) -v else v;
    }
    if (!(ax <= 100000.0)) return @floatCast(sincos(@floatCast(x)).s);
    return fastSincosf(x).s;
}
pub fn cosf(x: f32) f32 {
    const ax = fabsf(x);
    if (ax <= 0x1.921fb6p+2) {
        const a: f64 = @floatCast(x);
        const q = rint(a * 0x1.45f306dc9c883p-1);
        const t = fma(q, -0x1.921fb54442d18p+0, a);
        const t2 = t * t;
        const qi: i32 = @as(i32, @intFromFloat(q)) + 1;
        const v = if ((qi & 1) != 0) fastCosReducedF32(t2) else fastSinReducedF32(t, t2);
        return if ((qi & 2) != 0) -v else v;
    }
    if (!(ax <= 100000.0)) return @floatCast(sincos(@floatCast(x)).c);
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
    const t4 = t2 * t2;
    const t8 = t4 * t4;
    // Degree-23 odd polynomial via Estrin's scheme on |t| <= tan(pi/8) (~0 ULP in f32)
    const p01 = fma(1.0 / 5.0, t2, -1.0 / 3.0);
    const p23 = fma(1.0 / 9.0, t2, -1.0 / 7.0);
    const p45 = fma(1.0 / 13.0, t2, -1.0 / 11.0);
    const p67 = fma(1.0 / 17.0, t2, -1.0 / 15.0);
    const p89 = fma(1.0 / 21.0, t2, -1.0 / 19.0);
    const p03 = fma(p23, t4, p01);
    const p47 = fma(p67, t4, p45);
    const p8a = fma(-1.0 / 23.0, t4, p89);
    const p = fma(t8, fma(t8, p8a, p47), p03);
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

inline fn fastExp2FromF64(xd: f64) f32 {
    const kf = rint(xd * 64.0);
    const k: i64 = @intFromFloat(kf);
    const r = (xd - kf * 0.015625) * 0x1.62e42fefa39efp-1;
    const j: usize = @intCast(k & 63);
    const m: u64 = @bitCast(k >> 6);
    const scale = types.u64ToF64(types.f64ToU64(exp2f_tab[j]) +% (m << 52));
    const r2 = r * r;
    const p = fma(r2, fma(r2, 1.0 / 24.0, fma(r, 1.0 / 6.0, 0.5)), 1.0 + r);
    return @floatCast(scale * p);
}

pub fn expf(x: f32) f32 {
    if (isnanf(x)) return x;
    if (x > 88.72283905) return std.math.inf(f32);
    if (x < -103.972077) return 0.0;
    const xd: f64 = @floatCast(x);
    const kf = rint(xd * 0x1.71547652b82fep+6);
    const k: i64 = @intFromFloat(kf);
    const r = fma(-kf, 0x1.62e42fefa39efp-7, xd);
    const j: usize = @intCast(k & 63);
    const m: u64 = @bitCast(k >> 6);
    const scale = types.u64ToF64(types.f64ToU64(exp2f_tab[j]) +% (m << 52));
    const r2 = r * r;
    const p = fma(r2, fma(r2, 1.0 / 24.0, fma(r, 1.0 / 6.0, 0.5)), 1.0 + r);
    return @floatCast(scale * p);
}

pub fn exp2f(x: f32) f32 {
    if (isnanf(x)) return x;
    if (x > 128.0) return std.math.inf(f32);
    if (x < -150.0) return 0.0;
    return fastExp2FromF64(@floatCast(x));
}

inline fn fastLogDForF32(x_in: f32) f64 {
    var x = x_in;
    var e_bias: i32 = 0;
    if (x < 0x1p-126) {
        x *= 0x1p24;
        e_bias = -24;
    }
    const u = types.f32ToU32(x);
    const tmp = u -% 0x3f330000;
    const e: i32 = (@as(i32, @bitCast(tmp)) >> 23) + e_bias;
    const idx: usize = @intCast((tmp >> 16) & 0x7F);
    const m: f64 = @floatCast(types.u32ToF32((tmp & 0x007FFFFF) +% 0x3f330000));
    const r = fma(m, logf_invc[idx], -1.0);
    const r2 = r * r;
    const p = fma(r2, fma(r, 0.2, -0.25), fma(r, 1.0 / 3.0, -0.5));
    const log1pr = fma(r2, p, r);
    return fma(@floatFromInt(e), 0x1.62e42fefa39efp-1, logf_logc[idx] + log1pr);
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
    return @floatCast(fastLogDForF32(x) * 0x1.71547652b82fep+0);
}

pub fn log10f(x: f32) f32 {
    if (isnanf(x) or x < 0.0) return std.math.nan(f32);
    if (x == 0.0) return -std.math.inf(f32);
    if (isinff(x)) return std.math.inf(f32);
    return @floatCast(fastLogDForF32(x) * 0.43429448190325182765);
}

pub fn powf(x: f32, y: f32) f32 {
    if (x > 0.0 and isfinitef(x) and isfinitef(y)) {
        if (y == 0.0 or x == 1.0) return 1.0;
        if (y == 1.0) return x;
        if (y == 2.0) return x * x;
        if (y == 0.5) return sqrtf(x);
        const p = @as(f64, @floatCast(y)) * (fastLogDForF32(x) * 0x1.71547652b82fep+0);
        if (p > 128.0) return std.math.inf(f32);
        if (p < -150.0) return 0.0;
        return fastExp2FromF64(p);
    }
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
    const k = @round(xd * @as(f64x4, @splat(1.44269504088896340736)));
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

/// True 4-wide branchless SIMD logf (subnormal-safe and IEEE-754 special-value compliant).
pub inline fn fastLog4f(x: f32x4) f32x4 {
    const zero: f32x4 = @splat(0.0);
    const min_norm: f32x4 = @splat(0x1p-126);
    const is_sub = (x > zero) & (x < min_norm);
    const xn = @select(f32, is_sub, x * @as(f32x4, @splat(0x1p24)), x);
    const bits: u32x4 = @bitCast(xn);
    const e_bias = @select(i32, is_sub, @as(i32x4, @splat(-151)), @as(i32x4, @splat(-127)));
    const e0: i32x4 = @as(i32x4, @bitCast(bits >> @as(@Vector(4, u5), @splat(23)))) + e_bias;
    const mb0: u32x4 = (bits & @as(u32x4, @splat(0x007FFFFF))) | @as(u32x4, @splat(0x3F800000));
    const ge_sq2 = mb0 >= @as(u32x4, @splat(0x3FB504F3));
    const e = @select(i32, ge_sq2, e0 + @as(i32x4, @splat(1)), e0);
    const mb = @select(u32, ge_sq2, mb0 - @as(u32x4, @splat(0x00800000)), mb0);
    const m: f32x4 = @bitCast(mb);
    const one: f32x4 = @splat(1.0);
    const t = (m - one) / (m + one);
    const t2 = t * t;
    var p: f32x4 = @splat(1.0 / 11.0);
    p = @mulAdd(f32x4, p, t2, @splat(1.0 / 9.0));
    p = @mulAdd(f32x4, p, t2, @splat(1.0 / 7.0));
    p = @mulAdd(f32x4, p, t2, @splat(0.2));
    p = @mulAdd(f32x4, p, t2, @splat(1.0 / 3.0));
    p = @mulAdd(f32x4, p, t2, one);
    const ef: f32x4 = @floatFromInt(e);
    const ln2_hi: f32x4 = @splat(0.693145751953125);
    const ln2_lo: f32x4 = @splat(1.428606765330187e-6);
    var res = @mulAdd(f32x4, ef, ln2_hi, @mulAdd(f32x4, ef, ln2_lo, (t * @as(f32x4, @splat(2.0))) * p));
    const inf_v: f32x4 = @splat(std.math.inf(f32));
    const ninf_v: f32x4 = @splat(-std.math.inf(f32));
    const nan_v: f32x4 = @splat(std.math.nan(f32));
    res = @select(f32, x == zero, ninf_v, res);
    res = @select(f32, x == inf_v, inf_v, res);
    const bad = (x < zero) | (x != x);
    res = @select(f32, bad, nan_v, res);
    return res;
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
