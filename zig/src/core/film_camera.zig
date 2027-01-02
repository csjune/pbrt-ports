// zig/src/core/film_camera.zig — Pure Zig 0.17.1 Zero-CRT Film, Filter, and Camera subsystem.
// Exact port of c/src/core/film_camera.{h,c} matching pbrt-v4 & pbrt-c parity (FP32 and FP64):
//   1. Exact AnimatedTransform motionBoundsExact (ISS-51 interval-arithmetic derivative zero-finder)
//      + CameraTransform (Camera / CameraWorld / World rendering spaces).
//   2. All 5 Pixel Filters (Box, Triangle, Gaussian w/ FastExp edge subtraction, Mitchell, LanczosSinc)
//      + FilterSampler (32/unit 2D CDF table, 64x64 MC Lanczos integral, signed negative-lobe weights).
//   3. All 3 Films (RGBFilm, GBufferFilm w/ 25 channels & Welford variance, SpectralFilm w/ arbitrary
//      wavelength bins), atomic FP64 accumulators, filter-convolved AddSplat, FilmTile + mergeTile,
//      multi-channel ZIP OpenEXR writer, EXR/PNG/PFM/QOI export, and toImage() for tev live updates.
//   4. All 4 Cameras (Perspective, Orthographic, Spherical [equirectangular/equal-area], Realistic w/
//      .dat lens parser, sequential thick-lens ray tracing, parallel exit-pupil bounding, focus adjust)
//      + GenerateRay, GenerateRayDifferential, We, PDF_We, SampleWi, ApproximateDpDxy, ComputeDifferentials.
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const vm = @import("vecmath.zig");
const xf = @import("transform.zig");
const spec = @import("spectrum.zig");
const sampling = @import("sampling.zig");
const bxdf = @import("bxdf.zig");
const codec = @import("../codec/codec.zig");

const Float = types.Float;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Point2i = vm.Point2i;
const Bounds2i = vm.Bounds2i;
const Bounds2 = vm.Bounds2;
const Bounds3 = vm.Bounds3;
const Mat3 = vm.Mat3;
const Mat4 = vm.Mat4;
const Frame = vm.Frame;
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;
const PbrtRNG = vm.PbrtRNG;

const Transform = xf.Transform;
pub const Quaternion = xf.Quaternion;
pub const AnimatedTransform = xf.AnimatedTransform;

const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const RGBColorSpace = spec.RGBColorSpace;
const ColorSpaceId = spec.ColorSpaceId;
const PixelSensor = spec.PixelSensor;
const PiecewiseConstant1D = sampling.PiecewiseConstant1D;
const PiecewiseConstant2D = sampling.PiecewiseConstant2D;

pub const FilmError = error{
    InvalidFilmConfig,
    InvalidSensor,
    DuplicateSpectralChannel,
    InvalidCameraConfig,
    InvalidLensData,
    FocusFailed,
    EmptyImage,
    UnsupportedImageFormat,
    OutOfMemory,
};

// ============================================================================
// 1. Exact AnimatedTransform Motion Bounds (ISS-51) & CameraTransform
// ============================================================================

const AnimInterval = struct {
    lo: Float,
    hi: Float,

    inline fn exact(v: Float) AnimInterval {
        return .{ .lo = v, .hi = v };
    }

    inline fn pair(lo: Float, hi: Float) AnimInterval {
        return if (lo < hi) .{ .lo = lo, .hi = hi } else .{ .lo = hi, .hi = lo };
    }

    inline fn add(a: AnimInterval, b: AnimInterval) AnimInterval {
        return .{ .lo = vm.nextFloatDown(a.lo + b.lo), .hi = vm.nextFloatUp(a.hi + b.hi) };
    }

    inline fn mul(a: AnimInterval, b: AnimInterval) AnimInterval {
        const p0 = a.lo * b.lo;
        const p1 = a.hi * b.lo;
        const p2 = a.lo * b.hi;
        const p3 = a.hi * b.hi;
        var mn = p0;
        if (p1 < mn) mn = p1;
        if (p2 < mn) mn = p2;
        if (p3 < mn) mn = p3;
        var mx = p0;
        if (p1 > mx) mx = p1;
        if (p2 > mx) mx = p2;
        if (p3 > mx) mx = p3;
        return .{ .lo = vm.nextFloatDown(mn), .hi = vm.nextFloatUp(mx) };
    }

    inline fn inRange(v: Float, iv: AnimInterval) bool {
        return v >= iv.lo and v <= iv.hi;
    }

    inline fn sinIv(iv: AnimInterval) AnimInterval {
        var low = m.cfSin(types.fmax(0.0, iv.lo));
        var high = m.cfSin(iv.hi);
        if (low > high) {
            const tmp = low;
            low = high;
            high = tmp;
        }
        low = types.fmax(-1.0, vm.nextFloatDown(low));
        high = types.fmin(1.0, vm.nextFloatUp(high));
        if (inRange(types.pi * 0.5, iv)) high = 1.0;
        if (inRange(types.pi * 1.5, iv)) low = -1.0;
        return .{ .lo = low, .hi = high };
    }

    inline fn cosIv(iv: AnimInterval) AnimInterval {
        var low = m.cfCos(types.fmax(0.0, iv.lo));
        var high = m.cfCos(iv.hi);
        if (low > high) {
            const tmp = low;
            low = high;
            high = tmp;
        }
        low = types.fmax(-1.0, vm.nextFloatDown(low));
        high = types.fmin(1.0, vm.nextFloatUp(high));
        if (inRange(types.pi, iv)) low = -1.0;
        return .{ .lo = low, .hi = high };
    }
};

const AnimDerivTerm = struct {
    kc: Float,
    kx: Float,
    ky: Float,
    kz: Float,

    inline fn eval(d: AnimDerivTerm, p: Vec3) Float {
        return d.kc + d.kx * p.x + d.ky * p.y + d.kz * p.z;
    }
};

fn animFindZeros(
    c1: Float,
    c2: Float,
    c3: Float,
    c4: Float,
    c5: Float,
    theta: Float,
    t_iv: AnimInterval,
    zeros: *[8]Float,
    n_zeros: *usize,
    depth: i32,
) void {
    const two_t = AnimInterval.mul(AnimInterval.exact(2.0 * theta), t_iv);
    const dadt = AnimInterval.add(
        AnimInterval.add(
            AnimInterval.exact(c1),
            AnimInterval.mul(
                AnimInterval.add(AnimInterval.exact(c2), AnimInterval.mul(AnimInterval.exact(c3), t_iv)),
                AnimInterval.cosIv(two_t),
            ),
        ),
        AnimInterval.mul(
            AnimInterval.add(AnimInterval.exact(c4), AnimInterval.mul(AnimInterval.exact(c5), t_iv)),
            AnimInterval.sinIv(two_t),
        ),
    );
    if (dadt.lo > 0.0 or dadt.hi < 0.0 or dadt.lo == dadt.hi) return;

    if (depth > 0 and @as(f64, dadt.hi - dadt.lo) > 1e-3) {
        const mid = (t_iv.lo + t_iv.hi) * 0.5;
        animFindZeros(c1, c2, c3, c4, c5, theta, AnimInterval.pair(t_iv.lo, mid), zeros, n_zeros, depth - 1);
        animFindZeros(c1, c2, c3, c4, c5, theta, AnimInterval.pair(mid, t_iv.hi), zeros, n_zeros, depth - 1);
    } else {
        var tn = (t_iv.lo + t_iv.hi) * 0.5;
        for (0..4) |_| {
            const ct = m.cfCos(2.0 * theta * tn);
            const st = m.cfSin(2.0 * theta * tn);
            const fn_val = c1 + (c2 + c3 * tn) * ct + (c4 + c5 * tn) * st;
            const fpn = (c3 + 2.0 * (c4 + c5 * tn) * theta) * ct +
                (c5 - 2.0 * (c2 + c3 * tn) * theta) * st;
            if (fn_val == 0.0 or fpn == 0.0) break;
            tn -= fn_val / fpn;
        }
        if (tn >= t_iv.lo - @as(f32, 1e-3) and tn < t_iv.hi + @as(f32, 1e-3) and n_zeros.* < 8) {
            zeros[n_zeros.*] = tn;
            n_zeros.* += 1;
        }
    }
}

/// Exact analytical motion bounds (pbrt-v4 BoundPointMotion / ISS-51) using interval arithmetic
/// subdivision + Newton refinement on the derivative of the interpolated point trajectory.
pub fn motionBoundsExact(at: *const AnimatedTransform, b: Bounds3) Bounds3 {
    if (!at.is_animated) return at.start_xf.applyBounds(b);
    if (!at.has_rotation) {
        return at.start_xf.applyBounds(b).unionBox(at.end_xf.applyBounds(b));
    }

    // Use the same shortest-arc pair as interpolate(). Renormalizing
    // either endpoint here perturbs the extrema of the transformed box.
    const q0 = at.R[0];
    const q1 = at.R[1];
    const cos_theta = Quaternion.dot(q0, q1);
    const theta = m.cfAcos(types.fclamp(cos_theta, -1.0, 1.0));
    const qperp = Quaternion.norm(.{
        .v = q1.v.sub(q0.v.scale(cos_theta)),
        .w = q1.w - q0.w * cos_theta,
    });

    const t0x = at.T[0].x;
    const t0y = at.T[0].y;
    const t0z = at.T[0].z;
    const t1x = at.T[1].x;
    const t1y = at.T[1].y;
    const t1z = at.T[1].z;
    const q0x = q0.v.x;
    const q0y = q0.v.y;
    const q0z = q0.v.z;
    const q0w = q0.w;
    const qperpx = qperp.v.x;
    const qperpy = qperp.v.y;
    const qperpz = qperp.v.z;
    const qperpw = qperp.w;
    const s000 = at.S[0].m[0][0];
    const s001 = at.S[0].m[0][1];
    const s002 = at.S[0].m[0][2];
    const s010 = at.S[0].m[1][0];
    const s011 = at.S[0].m[1][1];
    const s012 = at.S[0].m[1][2];
    const s020 = at.S[0].m[2][0];
    const s021 = at.S[0].m[2][1];
    const s022 = at.S[0].m[2][2];
    const s100 = at.S[1].m[0][0];
    const s101 = at.S[1].m[0][1];
    const s102 = at.S[1].m[0][2];
    const s110 = at.S[1].m[1][0];
    const s111 = at.S[1].m[1][1];
    const s112 = at.S[1].m[1][2];
    const s120 = at.S[1].m[2][0];
    const s121 = at.S[1].m[2][1];
    const s122 = at.S[1].m[2][2];

    var c1: [3]AnimDerivTerm = undefined;
    var c2: [3]AnimDerivTerm = undefined;
    var c3: [3]AnimDerivTerm = undefined;
    var c4: [3]AnimDerivTerm = undefined;
    var c5: [3]AnimDerivTerm = undefined;

    c1[0] = .{
        .kc = -t0x + t1x,
        .kx = (-1.0 + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s000 +
            q0w * q0z * s010 - qperpx * qperpy * s010 + qperpw * qperpz * s010 -
            q0w * q0y * s020 - qperpw * qperpy * s020 - qperpx * qperpz * s020 +
            s100 - q0y * q0y * s100 - q0z * q0z * s100 - qperpy * qperpy * s100 -
            qperpz * qperpz * s100 - q0w * q0z * s110 + qperpx * qperpy * s110 -
            qperpw * qperpz * s110 + q0w * q0y * s120 + qperpw * qperpy * s120 +
            qperpx * qperpz * s120 +
            q0x * (-(q0y * s010) - q0z * s020 + q0y * s110 + q0z * s120),
        .ky = (-1.0 + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s001 +
            q0w * q0z * s011 - qperpx * qperpy * s011 + qperpw * qperpz * s011 -
            q0w * q0y * s021 - qperpw * qperpy * s021 - qperpx * qperpz * s021 +
            s101 - q0y * q0y * s101 - q0z * q0z * s101 - qperpy * qperpy * s101 -
            qperpz * qperpz * s101 - q0w * q0z * s111 + qperpx * qperpy * s111 -
            qperpw * qperpz * s111 + q0w * q0y * s121 + qperpw * qperpy * s121 +
            qperpx * qperpz * s121 +
            q0x * (-(q0y * s011) - q0z * s021 + q0y * s111 + q0z * s121),
        .kz = (-1.0 + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s002 +
            q0w * q0z * s012 - qperpx * qperpy * s012 + qperpw * qperpz * s012 -
            q0w * q0y * s022 - qperpw * qperpy * s022 - qperpx * qperpz * s022 +
            s102 - q0y * q0y * s102 - q0z * q0z * s102 - qperpy * qperpy * s102 -
            qperpz * qperpz * s102 - q0w * q0z * s112 + qperpx * qperpy * s112 -
            qperpw * qperpz * s112 + q0w * q0y * s122 + qperpw * qperpy * s122 +
            qperpx * qperpz * s122 +
            q0x * (-(q0y * s012) - q0z * s022 + q0y * s112 + q0z * s122),
    };

    c2[0] = .{
        .kc = 0.0,
        .kx = -(qperpy * qperpy * s000) - qperpz * qperpz * s000 + qperpx * qperpy * s010 -
            qperpw * qperpz * s010 + qperpw * qperpy * s020 + qperpx * qperpz * s020 +
            q0y * q0y * (s000 - s100) + q0z * q0z * (s000 - s100) +
            qperpy * qperpy * s100 + qperpz * qperpz * s100 - qperpx * qperpy * s110 +
            qperpw * qperpz * s110 - qperpw * qperpy * s120 - qperpx * qperpz * s120 +
            2.0 * q0x * qperpy * s010 * theta - 2.0 * q0w * qperpz * s010 * theta +
            2.0 * q0w * qperpy * s020 * theta + 2.0 * q0x * qperpz * s020 * theta +
            q0y * (q0x * (-s010 + s110) + q0w * (-s020 + s120) +
                2.0 * (-2.0 * qperpy * s000 + qperpx * s010 + qperpw * s020) * theta) +
            q0z * (q0w * (s010 - s110) + q0x * (-s020 + s120) -
                2.0 * (2.0 * qperpz * s000 + qperpw * s010 - qperpx * s020) * theta),
        .ky = -(qperpy * qperpy * s001) - qperpz * qperpz * s001 + qperpx * qperpy * s011 -
            qperpw * qperpz * s011 + qperpw * qperpy * s021 + qperpx * qperpz * s021 +
            q0y * q0y * (s001 - s101) + q0z * q0z * (s001 - s101) +
            qperpy * qperpy * s101 + qperpz * qperpz * s101 - qperpx * qperpy * s111 +
            qperpw * qperpz * s111 - qperpw * qperpy * s121 - qperpx * qperpz * s121 +
            2.0 * q0x * qperpy * s011 * theta - 2.0 * q0w * qperpz * s011 * theta +
            2.0 * q0w * qperpy * s021 * theta + 2.0 * q0x * qperpz * s021 * theta +
            q0y * (q0x * (-s011 + s111) + q0w * (-s021 + s121) +
                2.0 * (-2.0 * qperpy * s001 + qperpx * s011 + qperpw * s021) * theta) +
            q0z * (q0w * (s011 - s111) + q0x * (-s021 + s121) -
                2.0 * (2.0 * qperpz * s001 + qperpw * s011 - qperpx * s021) * theta),
        .kz = -(qperpy * qperpy * s002) - qperpz * qperpz * s002 + qperpx * qperpy * s012 -
            qperpw * qperpz * s012 + qperpw * qperpy * s022 + qperpx * qperpz * s022 +
            q0y * q0y * (s002 - s102) + q0z * q0z * (s002 - s102) +
            qperpy * qperpy * s102 + qperpz * qperpz * s102 - qperpx * qperpy * s112 +
            qperpw * qperpz * s112 - qperpw * qperpy * s122 - qperpx * qperpz * s122 +
            2.0 * q0x * qperpy * s012 * theta - 2.0 * q0w * qperpz * s012 * theta +
            2.0 * q0w * qperpy * s022 * theta + 2.0 * q0x * qperpz * s022 * theta +
            q0y * (q0x * (-s012 + s112) + q0w * (-s022 + s122) +
                2.0 * (-2.0 * qperpy * s002 + qperpx * s012 + qperpw * s022) * theta) +
            q0z * (q0w * (s012 - s112) + q0x * (-s022 + s122) -
                2.0 * (2.0 * qperpz * s002 + qperpw * s012 - qperpx * s022) * theta),
    };

    c3[0] = .{
        .kc = 0.0,
        .kx = -2.0 *
            (q0x * qperpy * s010 - q0w * qperpz * s010 + q0w * qperpy * s020 +
                q0x * qperpz * s020 - q0x * qperpy * s110 + q0w * qperpz * s110 -
                q0w * qperpy * s120 - q0x * qperpz * s120 +
                q0y * (-2.0 * qperpy * s000 + qperpx * s010 + qperpw * s020 +
                    2.0 * qperpy * s100 - qperpx * s110 - qperpw * s120) +
                q0z * (-2.0 * qperpz * s000 - qperpw * s010 + qperpx * s020 +
                    2.0 * qperpz * s100 + qperpw * s110 - qperpx * s120)) *
            theta,
        .ky = -2.0 *
            (q0x * qperpy * s011 - q0w * qperpz * s011 + q0w * qperpy * s021 +
                q0x * qperpz * s021 - q0x * qperpy * s111 + q0w * qperpz * s111 -
                q0w * qperpy * s121 - q0x * qperpz * s121 +
                q0y * (-2.0 * qperpy * s001 + qperpx * s011 + qperpw * s021 +
                    2.0 * qperpy * s101 - qperpx * s111 - qperpw * s121) +
                q0z * (-2.0 * qperpz * s001 - qperpw * s011 + qperpx * s021 +
                    2.0 * qperpz * s101 + qperpw * s111 - qperpx * s121)) *
            theta,
        .kz = -2.0 *
            (q0x * qperpy * s012 - q0w * qperpz * s012 + q0w * qperpy * s022 +
                q0x * qperpz * s022 - q0x * qperpy * s112 + q0w * qperpz * s112 -
                q0w * qperpy * s122 - q0x * qperpz * s122 +
                q0y * (-2.0 * qperpy * s002 + qperpx * s012 + qperpw * s022 +
                    2.0 * qperpy * s102 - qperpx * s112 - qperpw * s122) +
                q0z * (-2.0 * qperpz * s002 - qperpw * s012 + qperpx * s022 +
                    2.0 * qperpz * s102 + qperpw * s112 - qperpx * s122)) *
            theta,
    };

    c4[0] = .{
        .kc = 0.0,
        .kx = -(q0x * qperpy * s010) + q0w * qperpz * s010 - q0w * qperpy * s020 -
            q0x * qperpz * s020 + q0x * qperpy * s110 - q0w * qperpz * s110 +
            q0w * qperpy * s120 + q0x * qperpz * s120 + 2.0 * q0y * q0y * s000 * theta +
            2.0 * q0z * q0z * s000 * theta - 2.0 * qperpy * qperpy * s000 * theta -
            2.0 * qperpz * qperpz * s000 * theta + 2.0 * qperpx * qperpy * s010 * theta -
            2.0 * qperpw * qperpz * s010 * theta + 2.0 * qperpw * qperpy * s020 * theta +
            2.0 * qperpx * qperpz * s020 * theta +
            q0y * (-(qperpx * s010) - qperpw * s020 + 2.0 * qperpy * (s000 - s100) +
                qperpx * s110 + qperpw * s120 - 2.0 * q0x * s010 * theta -
                2.0 * q0w * s020 * theta) +
            q0z * (2.0 * qperpz * s000 + qperpw * s010 - qperpx * s020 -
                2.0 * qperpz * s100 - qperpw * s110 + qperpx * s120 +
                2.0 * q0w * s010 * theta - 2.0 * q0x * s020 * theta),
        .ky = -(q0x * qperpy * s011) + q0w * qperpz * s011 - q0w * qperpy * s021 -
            q0x * qperpz * s021 + q0x * qperpy * s111 - q0w * qperpz * s111 +
            q0w * qperpy * s121 + q0x * qperpz * s121 + 2.0 * q0y * q0y * s001 * theta +
            2.0 * q0z * q0z * s001 * theta - 2.0 * qperpy * qperpy * s001 * theta -
            2.0 * qperpz * qperpz * s001 * theta + 2.0 * qperpx * qperpy * s011 * theta -
            2.0 * qperpw * qperpz * s011 * theta + 2.0 * qperpw * qperpy * s021 * theta +
            2.0 * qperpx * qperpz * s021 * theta +
            q0y * (-(qperpx * s011) - qperpw * s021 + 2.0 * qperpy * (s001 - s101) +
                qperpx * s111 + qperpw * s121 - 2.0 * q0x * s011 * theta -
                2.0 * q0w * s021 * theta) +
            q0z * (2.0 * qperpz * s001 + qperpw * s011 - qperpx * s021 -
                2.0 * qperpz * s101 - qperpw * s111 + qperpx * s121 +
                2.0 * q0w * s011 * theta - 2.0 * q0x * s021 * theta),
        .kz = -(q0x * qperpy * s012) + q0w * qperpz * s012 - q0w * qperpy * s022 -
            q0x * qperpz * s022 + q0x * qperpy * s112 - q0w * qperpz * s112 +
            q0w * qperpy * s122 + q0x * qperpz * s122 + 2.0 * q0y * q0y * s002 * theta +
            2.0 * q0z * q0z * s002 * theta - 2.0 * qperpy * qperpy * s002 * theta -
            2.0 * qperpz * qperpz * s002 * theta + 2.0 * qperpx * qperpy * s012 * theta -
            2.0 * qperpw * qperpz * s012 * theta + 2.0 * qperpw * qperpy * s022 * theta +
            2.0 * qperpx * qperpz * s022 * theta +
            q0y * (-(qperpx * s012) - qperpw * s022 + 2.0 * qperpy * (s002 - s102) +
                qperpx * s112 + qperpw * s122 - 2.0 * q0x * s012 * theta -
                2.0 * q0w * s022 * theta) +
            q0z * (2.0 * qperpz * s002 + qperpw * s012 - qperpx * s022 -
                2.0 * qperpz * s102 - qperpw * s112 + qperpx * s122 +
                2.0 * q0w * s012 * theta - 2.0 * q0x * s022 * theta),
    };

    c5[0] = .{
        .kc = 0.0,
        .kx = 2.0 *
            (qperpy * qperpy * s000 + qperpz * qperpz * s000 -
                qperpx * qperpy * s010 + qperpw * qperpz * s010 -
                qperpw * qperpy * s020 - qperpx * qperpz * s020 -
                qperpy * qperpy * s100 - qperpz * qperpz * s100 +
                q0y * q0y * (-s000 + s100) + q0z * q0z * (-s000 + s100) +
                qperpx * qperpy * s110 - qperpw * qperpz * s110 +
                q0y * (q0x * (s010 - s110) + q0w * (s020 - s120)) +
                qperpw * qperpy * s120 + qperpx * qperpz * s120 +
                q0z * (-(q0w * s010) + q0x * s020 + q0w * s110 - q0x * s120)) *
            theta,
        .ky = 2.0 *
            (qperpy * qperpy * s001 + qperpz * qperpz * s001 -
                qperpx * qperpy * s011 + qperpw * qperpz * s011 -
                qperpw * qperpy * s021 - qperpx * qperpz * s021 -
                qperpy * qperpy * s101 - qperpz * qperpz * s101 +
                q0y * q0y * (-s001 + s101) + q0z * q0z * (-s001 + s101) +
                qperpx * qperpy * s111 - qperpw * qperpz * s111 +
                q0y * (q0x * (s011 - s111) + q0w * (s021 - s121)) +
                qperpw * qperpy * s121 + qperpx * qperpz * s121 +
                q0z * (-(q0w * s011) + q0x * s021 + q0w * s111 - q0x * s121)) *
            theta,
        .kz = 2.0 *
            (qperpy * qperpy * s002 + qperpz * qperpz * s002 -
                qperpx * qperpy * s012 + qperpw * qperpz * s012 -
                qperpw * qperpy * s022 - qperpx * qperpz * s022 -
                qperpy * qperpy * s102 - qperpz * qperpz * s102 +
                q0y * q0y * (-s002 + s102) + q0z * q0z * (-s002 + s102) +
                qperpx * qperpy * s112 - qperpw * qperpz * s112 +
                q0y * (q0x * (s012 - s112) + q0w * (s022 - s122)) +
                qperpw * qperpy * s122 + qperpx * qperpz * s122 +
                q0z * (-(q0w * s012) + q0x * s022 + q0w * s112 - q0x * s122)) *
            theta,
    };

    c1[1] = .{
        .kc = -t0y + t1y,
        .kx = -(qperpx * qperpy * s000) - qperpw * qperpz * s000 - s010 + q0z * q0z * s010 +
            qperpx * qperpx * s010 + qperpz * qperpz * s010 - q0y * q0z * s020 +
            qperpw * qperpx * s020 - qperpy * qperpz * s020 + qperpx * qperpy * s100 +
            qperpw * qperpz * s100 + q0w * q0z * (-s000 + s100) +
            q0x * q0x * (s010 - s110) + s110 - q0z * q0z * s110 -
            qperpx * qperpx * s110 - qperpz * qperpz * s110 +
            q0x * (q0y * (-s000 + s100) + q0w * (s020 - s120)) + q0y * q0z * s120 -
            qperpw * qperpx * s120 + qperpy * qperpz * s120,
        .ky = -(qperpx * qperpy * s001) - qperpw * qperpz * s001 - s011 + q0z * q0z * s011 +
            qperpx * qperpx * s011 + qperpz * qperpz * s011 - q0y * q0z * s021 +
            qperpw * qperpx * s021 - qperpy * qperpz * s021 + qperpx * qperpy * s101 +
            qperpw * qperpz * s101 + q0w * q0z * (-s001 + s101) +
            q0x * q0x * (s011 - s111) + s111 - q0z * q0z * s111 -
            qperpx * qperpx * s111 - qperpz * qperpz * s111 +
            q0x * (q0y * (-s001 + s101) + q0w * (s021 - s121)) + q0y * q0z * s121 -
            qperpw * qperpx * s121 + qperpy * qperpz * s121,
        .kz = -(qperpx * qperpy * s002) - qperpw * qperpz * s002 - s012 + q0z * q0z * s012 +
            qperpx * qperpx * s012 + qperpz * qperpz * s012 - q0y * q0z * s022 +
            qperpw * qperpx * s022 - qperpy * qperpz * s022 + qperpx * qperpy * s102 +
            qperpw * qperpz * s102 + q0w * q0z * (-s002 + s102) +
            q0x * q0x * (s012 - s112) + s112 - q0z * q0z * s112 -
            qperpx * qperpx * s112 - qperpz * qperpz * s112 +
            q0x * (q0y * (-s002 + s102) + q0w * (s022 - s122)) + q0y * q0z * s122 -
            qperpw * qperpx * s122 + qperpy * qperpz * s122,
    };

    c2[1] = .{
        .kc = 0.0,
        .kx = qperpx * qperpy * s000 + qperpw * qperpz * s000 + q0z * q0z * s010 -
            qperpx * qperpx * s010 - qperpz * qperpz * s010 - q0y * q0z * s020 -
            qperpw * qperpx * s020 + qperpy * qperpz * s020 - qperpx * qperpy * s100 -
            qperpw * qperpz * s100 + q0x * q0x * (s010 - s110) - q0z * q0z * s110 +
            qperpx * qperpx * s110 + qperpz * qperpz * s110 + q0y * q0z * s120 +
            qperpw * qperpx * s120 - qperpy * qperpz * s120 +
            2.0 * q0z * qperpw * s000 * theta + 2.0 * q0y * qperpx * s000 * theta -
            4.0 * q0z * qperpz * s010 * theta + 2.0 * q0z * qperpy * s020 * theta +
            2.0 * q0y * qperpz * s020 * theta +
            q0x * (q0w * s020 + q0y * (-s000 + s100) - q0w * s120 +
                2.0 * qperpy * s000 * theta - 4.0 * qperpx * s010 * theta -
                2.0 * qperpw * s020 * theta) +
            q0w * (-(q0z * s000) + q0z * s100 + 2.0 * qperpz * s000 * theta -
                2.0 * qperpx * s020 * theta),
        .ky = qperpx * qperpy * s001 + qperpw * qperpz * s001 + q0z * q0z * s011 -
            qperpx * qperpx * s011 - qperpz * qperpz * s011 - q0y * q0z * s021 -
            qperpw * qperpx * s021 + qperpy * qperpz * s021 - qperpx * qperpy * s101 -
            qperpw * qperpz * s101 + q0x * q0x * (s011 - s111) - q0z * q0z * s111 +
            qperpx * qperpx * s111 + qperpz * qperpz * s111 + q0y * q0z * s121 +
            qperpw * qperpx * s121 - qperpy * qperpz * s121 +
            2.0 * q0z * qperpw * s001 * theta + 2.0 * q0y * qperpx * s001 * theta -
            4.0 * q0z * qperpz * s011 * theta + 2.0 * q0z * qperpy * s021 * theta +
            2.0 * q0y * qperpz * s021 * theta +
            q0x * (q0w * s021 + q0y * (-s001 + s101) - q0w * s121 +
                2.0 * qperpy * s001 * theta - 4.0 * qperpx * s011 * theta -
                2.0 * qperpw * s021 * theta) +
            q0w * (-(q0z * s001) + q0z * s101 + 2.0 * qperpz * s001 * theta -
                2.0 * qperpx * s021 * theta),
        .kz = qperpx * qperpy * s002 + qperpw * qperpz * s002 + q0z * q0z * s012 -
            qperpx * qperpx * s012 - qperpz * qperpz * s012 - q0y * q0z * s022 -
            qperpw * qperpx * s022 + qperpy * qperpz * s022 - qperpx * qperpy * s102 -
            qperpw * qperpz * s102 + q0x * q0x * (s012 - s112) - q0z * q0z * s112 +
            qperpx * qperpx * s112 + qperpz * qperpz * s112 + q0y * q0z * s122 +
            qperpw * qperpx * s122 - qperpy * qperpz * s122 +
            2.0 * q0z * qperpw * s002 * theta + 2.0 * q0y * qperpx * s002 * theta -
            4.0 * q0z * qperpz * s012 * theta + 2.0 * q0z * qperpy * s022 * theta +
            2.0 * q0y * qperpz * s022 * theta +
            q0x * (q0w * s022 + q0y * (-s002 + s102) - q0w * s122 +
                2.0 * qperpy * s002 * theta - 4.0 * qperpx * s012 * theta -
                2.0 * qperpw * s022 * theta) +
            q0w * (-(q0z * s002) + q0z * s102 + 2.0 * qperpz * s002 * theta -
                2.0 * qperpx * s022 * theta),
    };

    c3[1] = .{
        .kc = 0.0,
        .kx = 2.0 *
            (-(q0x * qperpy * s000) - q0w * qperpz * s000 + 2.0 * q0x * qperpx * s010 +
                q0x * qperpw * s020 + q0w * qperpx * s020 + q0x * qperpy * s100 +
                q0w * qperpz * s100 - 2.0 * q0x * qperpx * s110 - q0x * qperpw * s120 -
                q0w * qperpx * s120 +
                q0z * (2.0 * qperpz * s010 - qperpy * s020 + qperpw * (-s000 + s100) -
                    2.0 * qperpz * s110 + qperpy * s120) +
                q0y *
                    (-(qperpx * s000) - qperpz * s020 + qperpx * s100 + qperpz * s120)) *
            theta,
        .ky = 2.0 *
            (-(q0x * qperpy * s001) - q0w * qperpz * s001 + 2.0 * q0x * qperpx * s011 +
                q0x * qperpw * s021 + q0w * qperpx * s021 + q0x * qperpy * s101 +
                q0w * qperpz * s101 - 2.0 * q0x * qperpx * s111 - q0x * qperpw * s121 -
                q0w * qperpx * s121 +
                q0z * (2.0 * qperpz * s011 - qperpy * s021 + qperpw * (-s001 + s101) -
                    2.0 * qperpz * s111 + qperpy * s121) +
                q0y *
                    (-(qperpx * s001) - qperpz * s021 + qperpx * s101 + qperpz * s121)) *
            theta,
        .kz = 2.0 *
            (-(q0x * qperpy * s002) - q0w * qperpz * s002 + 2.0 * q0x * qperpx * s012 +
                q0x * qperpw * s022 + q0w * qperpx * s022 + q0x * qperpy * s102 +
                q0w * qperpz * s102 - 2.0 * q0x * qperpx * s112 - q0x * qperpw * s122 -
                q0w * qperpx * s122 +
                q0z * (2.0 * qperpz * s012 - qperpy * s022 + qperpw * (-s002 + s102) -
                    2.0 * qperpz * s112 + qperpy * s122) +
                q0y *
                    (-(qperpx * s002) - qperpz * s022 + qperpx * s102 + qperpz * s122)) *
            theta,
    };

    c4[1] = .{
        .kc = 0.0,
        .kx = -(q0x * qperpy * s000) - q0w * qperpz * s000 + 2.0 * q0x * qperpx * s010 +
            q0x * qperpw * s020 + q0w * qperpx * s020 + q0x * qperpy * s100 +
            q0w * qperpz * s100 - 2.0 * q0x * qperpx * s110 - q0x * qperpw * s120 -
            q0w * qperpx * s120 + 2.0 * qperpx * qperpy * s000 * theta +
            2.0 * qperpw * qperpz * s000 * theta + 2.0 * q0x * q0x * s010 * theta +
            2.0 * q0z * q0z * s010 * theta - 2.0 * qperpx * qperpx * s010 * theta -
            2.0 * qperpz * qperpz * s010 * theta + 2.0 * q0w * q0x * s020 * theta -
            2.0 * qperpw * qperpx * s020 * theta + 2.0 * qperpy * qperpz * s020 * theta +
            q0y * (-(qperpx * s000) - qperpz * s020 + qperpx * s100 + qperpz * s120 -
                2.0 * q0x * s000 * theta) +
            q0z * (2.0 * qperpz * s010 - qperpy * s020 + qperpw * (-s000 + s100) -
                2.0 * qperpz * s110 + qperpy * s120 - 2.0 * q0w * s000 * theta -
                2.0 * q0y * s020 * theta),
        .ky = -(q0x * qperpy * s001) - q0w * qperpz * s001 + 2.0 * q0x * qperpx * s011 +
            q0x * qperpw * s021 + q0w * qperpx * s021 + q0x * qperpy * s101 +
            q0w * qperpz * s101 - 2.0 * q0x * qperpx * s111 - q0x * qperpw * s121 -
            q0w * qperpx * s121 + 2.0 * qperpx * qperpy * s001 * theta +
            2.0 * qperpw * qperpz * s001 * theta + 2.0 * q0x * q0x * s011 * theta +
            2.0 * q0z * q0z * s011 * theta - 2.0 * qperpx * qperpx * s011 * theta -
            2.0 * qperpz * qperpz * s011 * theta + 2.0 * q0w * q0x * s021 * theta -
            2.0 * qperpw * qperpx * s021 * theta + 2.0 * qperpy * qperpz * s021 * theta +
            q0y * (-(qperpx * s001) - qperpz * s021 + qperpx * s101 + qperpz * s121 -
                2.0 * q0x * s001 * theta) +
            q0z * (2.0 * qperpz * s011 - qperpy * s021 + qperpw * (-s001 + s101) -
                2.0 * qperpz * s111 + qperpy * s121 - 2.0 * q0w * s001 * theta -
                2.0 * q0y * s021 * theta),
        .kz = -(q0x * qperpy * s002) - q0w * qperpz * s002 + 2.0 * q0x * qperpx * s012 +
            q0x * qperpw * s022 + q0w * qperpx * s022 + q0x * qperpy * s102 +
            q0w * qperpz * s102 - 2.0 * q0x * qperpx * s112 - q0x * qperpw * s122 -
            q0w * qperpx * s122 + 2.0 * qperpx * qperpy * s002 * theta +
            2.0 * qperpw * qperpz * s002 * theta + 2.0 * q0x * q0x * s012 * theta +
            2.0 * q0z * q0z * s012 * theta - 2.0 * qperpx * qperpx * s012 * theta -
            2.0 * qperpz * qperpz * s012 * theta + 2.0 * q0w * q0x * s022 * theta -
            2.0 * qperpw * qperpx * s022 * theta + 2.0 * qperpy * qperpz * s022 * theta +
            q0y * (-(qperpx * s002) - qperpz * s022 + qperpx * s102 + qperpz * s122 -
                2.0 * q0x * s002 * theta) +
            q0z * (2.0 * qperpz * s012 - qperpy * s022 + qperpw * (-s002 + s102) -
                2.0 * qperpz * s112 + qperpy * s122 - 2.0 * q0w * s002 * theta -
                2.0 * q0y * s022 * theta),
    };

    c5[1] = .{
        .kc = 0.0,
        .kx = -2.0 *
            (qperpx * qperpy * s000 + qperpw * qperpz * s000 + q0z * q0z * s010 -
                qperpx * qperpx * s010 - qperpz * qperpz * s010 - q0y * q0z * s020 -
                qperpw * qperpx * s020 + qperpy * qperpz * s020 -
                qperpx * qperpy * s100 - qperpw * qperpz * s100 +
                q0w * q0z * (-s000 + s100) + q0x * q0x * (s010 - s110) -
                q0z * q0z * s110 + qperpx * qperpx * s110 + qperpz * qperpz * s110 +
                q0x * (q0y * (-s000 + s100) + q0w * (s020 - s120)) + q0y * q0z * s120 +
                qperpw * qperpx * s120 - qperpy * qperpz * s120) *
            theta,
        .ky = -2.0 *
            (qperpx * qperpy * s001 + qperpw * qperpz * s001 + q0z * q0z * s011 -
                qperpx * qperpx * s011 - qperpz * qperpz * s011 - q0y * q0z * s021 -
                qperpw * qperpx * s021 + qperpy * qperpz * s021 -
                qperpx * qperpy * s101 - qperpw * qperpz * s101 +
                q0w * q0z * (-s001 + s101) + q0x * q0x * (s011 - s111) -
                q0z * q0z * s111 + qperpx * qperpx * s111 + qperpz * qperpz * s111 +
                q0x * (q0y * (-s001 + s101) + q0w * (s021 - s121)) + q0y * q0z * s121 +
                qperpw * qperpx * s121 - qperpy * qperpz * s121) *
            theta,
        .kz = -2.0 *
            (qperpx * qperpy * s002 + qperpw * qperpz * s002 + q0z * q0z * s012 -
                qperpx * qperpx * s012 - qperpz * qperpz * s012 - q0y * q0z * s022 -
                qperpw * qperpx * s022 + qperpy * qperpz * s022 -
                qperpx * qperpy * s102 - qperpw * qperpz * s102 +
                q0w * q0z * (-s002 + s102) + q0x * q0x * (s012 - s112) -
                q0z * q0z * s112 + qperpx * qperpx * s112 + qperpz * qperpz * s112 +
                q0x * (q0y * (-s002 + s102) + q0w * (s022 - s122)) + q0y * q0z * s122 +
                qperpw * qperpx * s122 - qperpy * qperpz * s122) *
            theta,
    };

    c1[2] = .{
        .kc = -t0z + t1z,
        .kx = (qperpw * qperpy * s000 - qperpx * qperpz * s000 - q0y * q0z * s010 -
            qperpw * qperpx * s010 - qperpy * qperpz * s010 - s020 + q0y * q0y * s020 +
            qperpx * qperpx * s020 + qperpy * qperpy * s020 - qperpw * qperpy * s100 +
            qperpx * qperpz * s100 + q0x * q0z * (-s000 + s100) + q0y * q0z * s110 +
            qperpw * qperpx * s110 + qperpy * qperpz * s110 +
            q0w * (q0y * (s000 - s100) + q0x * (-s010 + s110)) +
            q0x * q0x * (s020 - s120) + s120 - q0y * q0y * s120 -
            qperpx * qperpx * s120 - qperpy * qperpy * s120),
        .ky = (qperpw * qperpy * s001 - qperpx * qperpz * s001 - q0y * q0z * s011 -
            qperpw * qperpx * s011 - qperpy * qperpz * s011 - s021 + q0y * q0y * s021 +
            qperpx * qperpx * s021 + qperpy * qperpy * s021 - qperpw * qperpy * s101 +
            qperpx * qperpz * s101 + q0x * q0z * (-s001 + s101) + q0y * q0z * s111 +
            qperpw * qperpx * s111 + qperpy * qperpz * s111 +
            q0w * (q0y * (s001 - s101) + q0x * (-s011 + s111)) +
            q0x * q0x * (s021 - s121) + s121 - q0y * q0y * s121 -
            qperpx * qperpx * s121 - qperpy * qperpy * s121),
        .kz = (qperpw * qperpy * s002 - qperpx * qperpz * s002 - q0y * q0z * s012 -
            qperpw * qperpx * s012 - qperpy * qperpz * s012 - s022 + q0y * q0y * s022 +
            qperpx * qperpx * s022 + qperpy * qperpy * s022 - qperpw * qperpy * s102 +
            qperpx * qperpz * s102 + q0x * q0z * (-s002 + s102) + q0y * q0z * s112 +
            qperpw * qperpx * s112 + qperpy * qperpz * s112 +
            q0w * (q0y * (s002 - s102) + q0x * (-s012 + s112)) +
            q0x * q0x * (s022 - s122) + s122 - q0y * q0y * s122 -
            qperpx * qperpx * s122 - qperpy * qperpy * s122),
    };

    c2[2] = .{
        .kc = 0.0,
        .kx = (q0w * q0y * s000 - q0x * q0z * s000 - qperpw * qperpy * s000 +
            qperpx * qperpz * s000 - q0w * q0x * s010 - q0y * q0z * s010 +
            qperpw * qperpx * s010 + qperpy * qperpz * s010 + q0x * q0x * s020 +
            q0y * q0y * s020 - qperpx * qperpx * s020 - qperpy * qperpy * s020 -
            q0w * q0y * s100 + q0x * q0z * s100 + qperpw * qperpy * s100 -
            qperpx * qperpz * s100 + q0w * q0x * s110 + q0y * q0z * s110 -
            qperpw * qperpx * s110 - qperpy * qperpz * s110 - q0x * q0x * s120 -
            q0y * q0y * s120 + qperpx * qperpx * s120 + qperpy * qperpy * s120 -
            2.0 * q0y * qperpw * s000 * theta + 2.0 * q0z * qperpx * s000 * theta -
            2.0 * q0w * qperpy * s000 * theta + 2.0 * q0x * qperpz * s000 * theta +
            2.0 * q0x * qperpw * s010 * theta + 2.0 * q0w * qperpx * s010 * theta +
            2.0 * q0z * qperpy * s010 * theta + 2.0 * q0y * qperpz * s010 * theta -
            4.0 * q0x * qperpx * s020 * theta - 4.0 * q0y * qperpy * s020 * theta),
        .ky = (q0w * q0y * s001 - q0x * q0z * s001 - qperpw * qperpy * s001 +
            qperpx * qperpz * s001 - q0w * q0x * s011 - q0y * q0z * s011 +
            qperpw * qperpx * s011 + qperpy * qperpz * s011 + q0x * q0x * s021 +
            q0y * q0y * s021 - qperpx * qperpx * s021 - qperpy * qperpy * s021 -
            q0w * q0y * s101 + q0x * q0z * s101 + qperpw * qperpy * s101 -
            qperpx * qperpz * s101 + q0w * q0x * s111 + q0y * q0z * s111 -
            qperpw * qperpx * s111 - qperpy * qperpz * s111 - q0x * q0x * s121 -
            q0y * q0y * s121 + qperpx * qperpx * s121 + qperpy * qperpy * s121 -
            2.0 * q0y * qperpw * s001 * theta + 2.0 * q0z * qperpx * s001 * theta -
            2.0 * q0w * qperpy * s001 * theta + 2.0 * q0x * qperpz * s001 * theta +
            2.0 * q0x * qperpw * s011 * theta + 2.0 * q0w * qperpx * s011 * theta +
            2.0 * q0z * qperpy * s011 * theta + 2.0 * q0y * qperpz * s011 * theta -
            4.0 * q0x * qperpx * s021 * theta - 4.0 * q0y * qperpy * s021 * theta),
        .kz = (q0w * q0y * s002 - q0x * q0z * s002 - qperpw * qperpy * s002 +
            qperpx * qperpz * s002 - q0w * q0x * s012 - q0y * q0z * s012 +
            qperpw * qperpx * s012 + qperpy * qperpz * s012 + q0x * q0x * s022 +
            q0y * q0y * s022 - qperpx * qperpx * s022 - qperpy * qperpy * s022 -
            q0w * q0y * s102 + q0x * q0z * s102 + qperpw * qperpy * s102 -
            qperpx * qperpz * s102 + q0w * q0x * s112 + q0y * q0z * s112 -
            qperpw * qperpx * s112 - qperpy * qperpz * s112 - q0x * q0x * s122 -
            q0y * q0y * s122 + qperpx * qperpx * s122 + qperpy * qperpy * s122 -
            2.0 * q0y * qperpw * s002 * theta + 2.0 * q0z * qperpx * s002 * theta -
            2.0 * q0w * qperpy * s002 * theta + 2.0 * q0x * qperpz * s002 * theta +
            2.0 * q0x * qperpw * s012 * theta + 2.0 * q0w * qperpx * s012 * theta +
            2.0 * q0z * qperpy * s012 * theta + 2.0 * q0y * qperpz * s012 * theta -
            4.0 * q0x * qperpx * s022 * theta - 4.0 * q0y * qperpy * s022 * theta),
    };

    c3[2] = .{
        .kc = 0.0,
        .kx = -2.0 *
            (-(q0w * qperpy * s000) + q0x * qperpz * s000 + q0x * qperpw * s010 +
                q0w * qperpx * s010 - 2.0 * q0x * qperpx * s020 + q0w * qperpy * s100 -
                q0x * qperpz * s100 - q0x * qperpw * s110 - q0w * qperpx * s110 +
                q0z * (qperpx * s000 + qperpy * s010 - qperpx * s100 - qperpy * s110) +
                2.0 * q0x * qperpx * s120 +
                q0y * (qperpz * s010 - 2.0 * qperpy * s020 + qperpw * (-s000 + s100) -
                    qperpz * s110 + 2.0 * qperpy * s120)) *
            theta,
        .ky = -2.0 *
            (-(q0w * qperpy * s001) + q0x * qperpz * s001 + q0x * qperpw * s011 +
                q0w * qperpx * s011 - 2.0 * q0x * qperpx * s021 + q0w * qperpy * s101 -
                q0x * qperpz * s101 - q0x * qperpw * s111 - q0w * qperpx * s111 +
                q0z * (qperpx * s001 + qperpy * s011 - qperpx * s101 - qperpy * s111) +
                2.0 * q0x * qperpx * s121 +
                q0y * (qperpz * s011 - 2.0 * qperpy * s021 + qperpw * (-s001 + s101) -
                    qperpz * s111 + 2.0 * qperpy * s121)) *
            theta,
        .kz = -2.0 *
            (-(q0w * qperpy * s002) + q0x * qperpz * s002 + q0x * qperpw * s012 +
                q0w * qperpx * s012 - 2.0 * q0x * qperpx * s022 + q0w * qperpy * s102 -
                q0x * qperpz * s102 - q0x * qperpw * s112 - q0w * qperpx * s112 +
                q0z * (qperpx * s002 + qperpy * s012 - qperpx * s102 - qperpy * s112) +
                2.0 * q0x * qperpx * s122 +
                q0y * (qperpz * s012 - 2.0 * qperpy * s022 + qperpw * (-s002 + s102) -
                    qperpz * s112 + 2.0 * qperpy * s122)) *
            theta,
    };

    c4[2] = .{
        .kc = 0.0,
        .kx = q0w * qperpy * s000 - q0x * qperpz * s000 - q0x * qperpw * s010 -
            q0w * qperpx * s010 + 2.0 * q0x * qperpx * s020 - q0w * qperpy * s100 +
            q0x * qperpz * s100 + q0x * qperpw * s110 + q0w * qperpx * s110 -
            2.0 * q0x * qperpx * s120 - 2.0 * qperpw * qperpy * s000 * theta +
            2.0 * qperpx * qperpz * s000 * theta - 2.0 * q0w * q0x * s010 * theta +
            2.0 * qperpw * qperpx * s010 * theta + 2.0 * qperpy * qperpz * s010 * theta +
            2.0 * q0x * q0x * s020 * theta + 2.0 * q0y * q0y * s020 * theta -
            2.0 * qperpx * qperpx * s020 * theta - 2.0 * qperpy * qperpy * s020 * theta +
            q0z * (-(qperpx * s000) - qperpy * s010 + qperpx * s100 + qperpy * s110 -
                2.0 * q0x * s000 * theta) +
            q0y * (-(qperpz * s010) + 2.0 * qperpy * s020 + qperpw * (s000 - s100) +
                qperpz * s110 - 2.0 * qperpy * s120 + 2.0 * q0w * s000 * theta -
                2.0 * q0z * s010 * theta),
        .ky = q0w * qperpy * s001 - q0x * qperpz * s001 - q0x * qperpw * s011 -
            q0w * qperpx * s011 + 2.0 * q0x * qperpx * s021 - q0w * qperpy * s101 +
            q0x * qperpz * s101 + q0x * qperpw * s111 + q0w * qperpx * s111 -
            2.0 * q0x * qperpx * s121 - 2.0 * qperpw * qperpy * s001 * theta +
            2.0 * qperpx * qperpz * s001 * theta - 2.0 * q0w * q0x * s011 * theta +
            2.0 * qperpw * qperpx * s011 * theta + 2.0 * qperpy * qperpz * s011 * theta +
            2.0 * q0x * q0x * s021 * theta + 2.0 * q0y * q0y * s021 * theta -
            2.0 * qperpx * qperpx * s021 * theta - 2.0 * qperpy * qperpy * s021 * theta +
            q0z * (-(qperpx * s001) - qperpy * s011 + qperpx * s101 + qperpy * s111 -
                2.0 * q0x * s001 * theta) +
            q0y * (-(qperpz * s011) + 2.0 * qperpy * s021 + qperpw * (s001 - s101) +
                qperpz * s111 - 2.0 * qperpy * s121 + 2.0 * q0w * s001 * theta -
                2.0 * q0z * s011 * theta),
        .kz = q0w * qperpy * s002 - q0x * qperpz * s002 - q0x * qperpw * s012 -
            q0w * qperpx * s012 + 2.0 * q0x * qperpx * s022 - q0w * qperpy * s102 +
            q0x * qperpz * s102 + q0x * qperpw * s112 + q0w * qperpx * s112 -
            2.0 * q0x * qperpx * s122 - 2.0 * qperpw * qperpy * s002 * theta +
            2.0 * qperpx * qperpz * s002 * theta - 2.0 * q0w * q0x * s012 * theta +
            2.0 * qperpw * qperpx * s012 * theta + 2.0 * qperpy * qperpz * s012 * theta +
            2.0 * q0x * q0x * s022 * theta + 2.0 * q0y * q0y * s022 * theta -
            2.0 * qperpx * qperpx * s022 * theta - 2.0 * qperpy * qperpy * s022 * theta +
            q0z * (-(qperpx * s002) - qperpy * s012 + qperpx * s102 + qperpy * s112 -
                2.0 * q0x * s002 * theta) +
            q0y * (-(qperpz * s012) + 2.0 * qperpy * s022 + qperpw * (s002 - s102) +
                qperpz * s112 - 2.0 * qperpy * s122 + 2.0 * q0w * s002 * theta -
                2.0 * q0z * s012 * theta),
    };

    c5[2] = .{
        .kc = 0.0,
        .kx = 2.0 *
            (qperpw * qperpy * s000 - qperpx * qperpz * s000 + q0y * q0z * s010 -
                qperpw * qperpx * s010 - qperpy * qperpz * s010 - q0y * q0y * s020 +
                qperpx * qperpx * s020 + qperpy * qperpy * s020 +
                q0x * q0z * (s000 - s100) - qperpw * qperpy * s100 +
                qperpx * qperpz * s100 +
                q0w * (q0y * (-s000 + s100) + q0x * (s010 - s110)) - q0y * q0z * s110 +
                qperpw * qperpx * s110 + qperpy * qperpz * s110 + q0y * q0y * s120 -
                qperpx * qperpx * s120 - qperpy * qperpy * s120 +
                q0x * q0x * (-s020 + s120)) *
            theta,
        .ky = 2.0 *
            (qperpw * qperpy * s001 - qperpx * qperpz * s001 + q0y * q0z * s011 -
                qperpw * qperpx * s011 - qperpy * qperpz * s011 - q0y * q0y * s021 +
                qperpx * qperpx * s021 + qperpy * qperpy * s021 +
                q0x * q0z * (s001 - s101) - qperpw * qperpy * s101 +
                qperpx * qperpz * s101 +
                q0w * (q0y * (-s001 + s101) + q0x * (s011 - s111)) - q0y * q0z * s111 +
                qperpw * qperpx * s111 + qperpy * qperpz * s111 + q0y * q0y * s121 -
                qperpx * qperpx * s121 - qperpy * qperpy * s121 +
                q0x * q0x * (-s021 + s121)) *
            theta,
        .kz = 2.0 *
            (qperpw * qperpy * s002 - qperpx * qperpz * s002 + q0y * q0z * s012 -
                qperpw * qperpx * s012 - qperpy * qperpz * s012 - q0y * q0y * s022 +
                qperpx * qperpx * s022 + qperpy * qperpy * s022 +
                q0x * q0z * (s002 - s102) - qperpw * qperpy * s102 +
                qperpx * qperpz * s102 +
                q0w * (q0y * (-s002 + s102) + q0x * (s012 - s112)) - q0y * q0z * s112 +
                qperpw * qperpx * s112 + qperpy * qperpz * s112 + q0y * q0y * s122 -
                qperpx * qperpx * s122 - qperpy * qperpy * s122 +
                q0x * q0x * (-s022 + s122)) *
            theta,
    };

    var out = Bounds3.empty();
    for (0..8) |corner| {
        const p = b.corner(corner);
        out = out.unionPt(at.start_xf.applyPoint(p));
        out = out.unionPt(at.end_xf.applyPoint(p));
        for (0..3) |axis| {
            var zeros: [8]Float = @splat(0.0);
            var n_zeros: usize = 0;
            animFindZeros(
                c1[axis].eval(p),
                c2[axis].eval(p),
                c3[axis].eval(p),
                c4[axis].eval(p),
                c5[axis].eval(p),
                theta,
                AnimInterval.pair(0.0, 1.0),
                &zeros,
                &n_zeros,
                8,
            );
            for (0..n_zeros) |idx| {
                const t = types.flerp(zeros[idx], at.start_time, at.end_time);
                out = out.unionPt(at.applyPoint(p, t));
            }
        }
    }
    return out;
}

/// Rendering coordinate space convention matching pbrt-v4 Options::renderingSpace.
pub const RenderingCoordinateSystem = enum(u8) {
    camera = 0,
    camera_world = 1,
    world = 2,
};

/// World <-> Render <-> Camera transform hub matching pbrt-v4 CameraTransform.
pub const CameraTransform = struct {
    render_from_camera: AnimatedTransform = .{},
    world_from_render: Transform = Transform.identity(),
    render_from_world: Transform = Transform.identity(),

    pub fn init(world_from_camera: AnimatedTransform, rendering_space: RenderingCoordinateSystem) CameraTransform {
        const t_mid = (world_from_camera.start_time + world_from_camera.end_time) * 0.5;
        const world_from_render: Transform = switch (rendering_space) {
            .camera => world_from_camera.interpolate(t_mid),
            .camera_world => Transform.translate(world_from_camera.applyPoint(Vec3.zero(), t_mid)),
            .world => Transform.identity(),
        };
        const render_from_world = world_from_render.invert();
        const rfc0 = xf.sceneCompose(render_from_world, world_from_camera.start_xf);
        const rfc1 = xf.sceneCompose(render_from_world, world_from_camera.end_xf);
        return .{
            .render_from_camera = AnimatedTransform.make(rfc0, world_from_camera.start_time, rfc1, world_from_camera.end_time),
            .world_from_render = world_from_render,
            .render_from_world = render_from_world,
        };
    }

    pub inline fn renderFromWorldPoint(self: *const CameraTransform, p: Vec3) Vec3 {
        return self.render_from_world.applyPoint(p);
    }

    pub inline fn worldFromRenderPoint(self: *const CameraTransform, p: Vec3) Vec3 {
        return self.world_from_render.applyPoint(p);
    }

    pub inline fn cameraFromRender(self: *const CameraTransform, time: Float) Transform {
        return self.render_from_camera.interpolate(time).invert();
    }

    pub inline fn cameraFromWorld(self: *const CameraTransform, time: Float) Transform {
        return Transform.compose(self.world_from_render, self.render_from_camera.interpolate(time)).invert();
    }

    pub inline fn renderFromCameraRay(self: *const CameraTransform, r: Ray) Ray {
        return self.render_from_camera.applyRay(r);
    }

    pub inline fn renderFromCameraRayDiff(self: *const CameraTransform, rd: RayDiff) RayDiff {
        return self.render_from_camera.applyRayDiff(rd);
    }
};

// ============================================================================
// 2. Pixel Filters & FilterSampler (Box, Triangle, Gaussian, Mitchell, Lanczos)
// ============================================================================

pub const FilterKind = enum(u8) {
    box = 0,
    triangle = 1,
    gaussian = 2,
    mitchell = 3,
    lanczos_sinc = 4,
};

pub const FilterSample = struct {
    p: Vec2 = .{},
    weight: Float = 1.0,
};

pub const FilterSampler = struct {
    domain: Bounds2 = Bounds2.empty(),
    nx: i32 = 0,
    ny: i32 = 0,
    f: []Float = &.{}, // row-major [y * nx + x] (signed filter values)
    dist: PiecewiseConstant2D = .{},

    pub fn deinit(self: *FilterSampler, allocator: std.mem.Allocator) void {
        self.dist.deinit(allocator);
        if (self.f.len > 0) allocator.free(self.f);
        self.* = .{};
    }
};

inline fn gaussian1d(x: Float, sigma: Float, edge: Float) Float {
    const fe = vm.fastExp(-(x * x) / (2.0 * sigma * sigma));
    return 1.0 / m.cfSqrt(2.0 * types.pi * sigma * sigma) * fe - edge;
}

inline fn gaussianIntegral1d(x0: Float, x1: Float, sigma: Float) Float {
    const denom = @as(Float, 1.414213562373095) * sigma;
    return 0.5 * (m.cfErf(x1 / denom) - m.cfErf(x0 / denom));
}

inline fn mitchell1d(x_in: Float, B: Float, C: Float) Float {
    const x = m.cfFabs(x_in);
    if (x <= 1.0) {
        return ((12.0 - 9.0 * B - 6.0 * C) * x * x * x +
            (-18.0 + 12.0 * B + 6.0 * C) * x * x +
            (6.0 - 2.0 * B)) * (1.0 / 6.0);
    }
    if (x <= 2.0) {
        return ((-B - 6.0 * C) * x * x * x +
            (6.0 * B + 30.0 * C) * x * x +
            (-12.0 * B - 48.0 * C) * x +
            (8.0 * B + 24.0 * C)) * (1.0 / 6.0);
    }
    return 0.0;
}

inline fn sinc(x: Float) Float {
    const px = types.pi * x;
    return if (1.0 - px * px == 1.0) 1.0 else m.cfSin(px) / px;
}

inline fn lanczosSinc1d(x: Float, radius: Float, tau: Float) Float {
    return if (m.cfFabs(x) > radius) 0.0 else sinc(x) * sinc(x / tau);
}

inline fn sampleTent1d(u: Float, r: Float) Float {
    if (u < 0.5) {
        const uu = 2.0 * u;
        return -r + r * sampling.sampleLinear(uu, 0.0, 1.0);
    }
    const uu = 2.0 * (u - 0.5);
    return r * sampling.sampleLinear(uu, 1.0, 0.0);
}

pub const Filter = struct {
    kind: FilterKind = .box,
    radius: Vec2 = Vec2.init(0.5, 0.5),
    sigma: Float = 0.5,
    exp_x: Float = 0.0,
    exp_y: Float = 0.0,
    b: Float = 1.0 / 3.0,
    c: Float = 1.0 / 3.0,
    tau: Float = 3.0,
    integral: Float = 1.0,
    sampler: FilterSampler = .{},
    has_sampler: bool = false,

    fn buildSampler(self: *Filter, allocator: std.mem.Allocator) !void {
        self.has_sampler = false;
        // Match v4's int(32 * radius). Reject unrepresentable dimensions rather
        // than downsampling a valid kernel. The 2D CDF stores two floats per
        // cell plus row headers and an optional 129-entry u16 guide per row.
        const width = 32.0 * self.radius.x;
        const height = 32.0 * self.radius.y;
        if (!(width < 0x1p31 and height < 0x1p31)) return;
        const nx_i32: i32 = @intFromFloat(types.fmax(1.0, width));
        const ny_i32: i32 = @intFromFloat(types.fmax(1.0, height));
        const nx: usize = @intCast(nx_i32);
        const ny: usize = @intCast(ny_i32);
        const pitch: usize = @sizeOf(PiecewiseConstant1D) + (2 * nx + 1) * @sizeOf(Float) + 129 * @sizeOf(u16);
        if (ny > 0x7fffffffffffffff / pitch) return;

        const dom = Bounds2{
            .pmin = Vec2.init(-self.radius.x, -self.radius.y),
            .pmax = Vec2.init(self.radius.x, self.radius.y),
        };
        const vals = try allocator.alloc(Float, nx * ny);
        errdefer allocator.free(vals);

        // CPU v4 forms the grid ratios in f32 even when Point2f holds doubles.
        const nxf: f32 = @floatFromInt(nx);
        const nyf: f32 = @floatFromInt(ny);
        for (0..ny) |y| {
            const ty: Float = (@as(f32, @floatFromInt(y)) + 0.5) / nyf;
            const py = (1.0 - ty) * dom.pmin.y + ty * dom.pmax.y;
            for (0..nx) |x| {
                const tx: Float = (@as(f32, @floatFromInt(x)) + 0.5) / nxf;
                const p = Vec2.init((1.0 - tx) * dom.pmin.x + tx * dom.pmax.x, py);
                vals[y * nx + x] = self.eval(p);
            }
        }

        const dist = try PiecewiseConstant2D.init(allocator, vals, nx, ny, dom);
        self.sampler = .{
            .domain = dom,
            .nx = nx_i32,
            .ny = ny_i32,
            .f = vals,
            .dist = dist,
        };
        self.has_sampler = true;
    }

    pub fn initBox(radius: Vec2) Filter {
        return .{
            .kind = .box,
            .radius = radius,
            .integral = 4.0 * radius.x * radius.y,
            .has_sampler = false,
        };
    }

    pub fn initTriangle(radius: Vec2) Filter {
        return .{
            .kind = .triangle,
            .radius = radius,
            .integral = radius.x * radius.x * radius.y * radius.y,
            .has_sampler = false,
        };
    }

    pub fn initGaussian(allocator: std.mem.Allocator, radius: Vec2, sigma_in: Float) !Filter {
        const sigma: Float = if (sigma_in > 0.0) sigma_in else 0.5;
        const exp_x = gaussian1d(radius.x, sigma, 0.0);
        const exp_y = gaussian1d(radius.y, sigma, 0.0);
        const ix = gaussianIntegral1d(-radius.x, radius.x, sigma) - 2.0 * radius.x * exp_x;
        const iy = gaussianIntegral1d(-radius.y, radius.y, sigma) - 2.0 * radius.y * exp_y;
        var f = Filter{
            .kind = .gaussian,
            .radius = radius,
            .sigma = sigma,
            .exp_x = exp_x,
            .exp_y = exp_y,
            .integral = ix * iy,
        };
        try f.buildSampler(allocator);
        return f;
    }

    pub fn initMitchell(allocator: std.mem.Allocator, radius: Vec2, b_param: Float, c_param: Float) !Filter {
        var f = Filter{
            .kind = .mitchell,
            .radius = radius,
            .b = b_param,
            .c = c_param,
            .integral = 0.25 * radius.x * radius.y,
        };
        try f.buildSampler(allocator);
        return f;
    }

    pub fn initLanczos(allocator: std.mem.Allocator, radius: Vec2, tau_in: Float) !Filter {
        const tau: Float = if (tau_in > 0.0) tau_in else 3.0;
        var f = Filter{
            .kind = .lanczos_sinc,
            .radius = radius,
            .tau = tau,
        };
        // LanczosSincFilter::Integral: sequence draws explicitly left-to-right (x then y).
        var rng = PbrtRNG.default();
        var sum: Float = 0.0;
        for (0..64) |y| {
            for (0..64) |x| {
                const ux = (@as(Float, @floatFromInt(x)) + rng.nextFloat()) / 64.0;
                const uy = (@as(Float, @floatFromInt(y)) + rng.nextFloat()) / 64.0;
                const p = Vec2.init(
                    types.flerp(ux, -radius.x, radius.x),
                    types.flerp(uy, -radius.y, radius.y),
                );
                sum += f.eval(p);
            }
        }
        f.integral = sum / 4096.0 * (2.0 * radius.x * 2.0 * radius.y);
        try f.buildSampler(allocator);
        return f;
    }

    pub fn clone(self: *const Filter, allocator: std.mem.Allocator) !Filter {
        return switch (self.kind) {
            .box => initBox(self.radius),
            .triangle => initTriangle(self.radius),
            .gaussian => initGaussian(allocator, self.radius, self.sigma),
            .mitchell => initMitchell(allocator, self.radius, self.b, self.c),
            .lanczos_sinc => initLanczos(allocator, self.radius, self.tau),
        };
    }

    pub fn deinit(self: *Filter, allocator: std.mem.Allocator) void {
        if (self.has_sampler) {
            self.sampler.deinit(allocator);
        }
        self.* = .{};
    }

    pub fn eval(self: *const Filter, p: Vec2) Float {
        return switch (self.kind) {
            .box => if (m.cfFabs(p.x) <= self.radius.x and m.cfFabs(p.y) <= self.radius.y) 1.0 else 0.0,
            .triangle => types.fmax(0.0, self.radius.x - m.cfFabs(p.x)) *
                types.fmax(0.0, self.radius.y - m.cfFabs(p.y)),
            .gaussian => types.fmax(0.0, gaussian1d(p.x, self.sigma, self.exp_x)) *
                types.fmax(0.0, gaussian1d(p.y, self.sigma, self.exp_y)),
            .mitchell => mitchell1d(2.0 * p.x / self.radius.x, self.b, self.c) *
                mitchell1d(2.0 * p.y / self.radius.y, self.b, self.c),
            .lanczos_sinc => lanczosSinc1d(p.x, self.radius.x, self.tau) *
                lanczosSinc1d(p.y, self.radius.y, self.tau),
        };
    }

    pub inline fn getIntegral(self: *const Filter) Float {
        return self.integral;
    }

    pub fn sample(self: *const Filter, u: Vec2) FilterSample {
        if (self.kind == .box) {
            return .{
                .p = Vec2.init(
                    types.flerp(u.x, -self.radius.x, self.radius.x),
                    types.flerp(u.y, -self.radius.y, self.radius.y),
                ),
                .weight = 1.0,
            };
        }
        if (self.kind == .triangle) {
            return .{
                .p = Vec2.init(sampleTent1d(u.x, self.radius.x), sampleTent1d(u.y, self.radius.y)),
                .weight = 1.0,
            };
        }
        if (self.has_sampler) {
            var pdf: Float = 0.0;
            var pi = Point2i{};
            const p = self.sampler.dist.sample(u, &pdf, &pi);
            const fval = self.sampler.f[@as(usize, @intCast(pi.y)) * @as(usize, @intCast(self.sampler.nx)) + @as(usize, @intCast(pi.x))];
            const w: Float = if (pdf > 0.0) (fval / pdf) else 0.0;
            return .{ .p = p, .weight = w };
        }
        return .{ .p = Vec2.init(0.0, 0.0), .weight = 1.0 };
    }
};

// ============================================================================
// 3. Film (RGBFilm, GBufferFilm, SpectralFilm + FilmTile + Multi-Channel EXR)
// ============================================================================

pub inline fn atomicAddF64(addr: *std.atomic.Value(u64), delta: f64) void {
    if (delta == 0.0) return;
    var old_u = addr.load(.monotonic);
    while (true) {
        const nv = types.u64ToF64(old_u) + delta;
        const new_u = types.f64ToU64(nv);
        if (addr.cmpxchgWeak(old_u, new_u, .monotonic, .monotonic)) |actual| {
            old_u = actual;
        } else {
            return;
        }
    }
}

pub const FilmKind = enum(u8) {
    rgb = 0,
    gbuffer = 1,
    spectral = 2,
};

pub const VisibleSurface = struct {
    set: bool = false,
    p: Vec3 = .{},
    n: Vec3 = .{},
    ns: Vec3 = .{},
    dpdx: Vec3 = .{},
    dpdy: Vec3 = .{},
    uv: Vec2 = .{},
    time: Float = 0.0,
    albedo: SampledSpectrum = spec.specZero(),

    pub fn fromSurfaceInteraction(si_opt: ?*const SurfaceInteraction, albedo: SampledSpectrum) VisibleSurface {
        const si = si_opt orelse return .{};
        return .{
            .set = true,
            .p = si.p,
            .n = si.n.faceForward(si.wo),
            .ns = si.shading.n.faceForward(si.wo),
            .dpdx = si.dpdx,
            .dpdy = si.dpdy,
            .uv = si.uv,
            .time = si.time,
            .albedo = albedo,
        };
    }
};

pub const VarianceEst = struct {
    count: i64 = 0,
    mean: Float = 0.0,
    s: Float = 0.0,

    pub inline fn add(self: *VarianceEst, x: Float) void {
        self.count += 1;
        const delta = x - self.mean;
        self.mean += delta / @as(Float, @floatFromInt(self.count));
        self.s += delta * (x - self.mean);
    }

    pub inline fn variance(self: *const VarianceEst) Float {
        return if (self.count > 1) self.s / @as(Float, @floatFromInt(self.count - 1)) else 0.0;
    }

    pub inline fn relativeVariance(self: *const VarianceEst) Float {
        return if (self.mean != 0.0) self.variance() / self.mean else 0.0;
    }
};

/// RGB, weight, and splat accumulators hold IEEE-754 double values atomically.
pub const RGBPixel = struct {
    rgb_sum: [3]std.atomic.Value(u64) = .{ .init(0), .init(0), .init(0) },
    weight_sum: std.atomic.Value(u64) = .init(0),
    splat_rgb: [3]std.atomic.Value(u64) = .{ .init(0), .init(0), .init(0) },
};

pub const GBufferPixel = struct {
    lock: thread.SpinLock = .{},
    rgb_sum: [3]f64 = .{ 0.0, 0.0, 0.0 },
    weight_sum: f64 = 0.0,
    gbuffer_weight_sum: f64 = 0.0,
    splat_rgb: [3]std.atomic.Value(u64) = .{ .init(0), .init(0), .init(0) },
    p_sum: Vec3 = .{},
    dzdx_sum: Float = 0.0,
    dzdy_sum: Float = 0.0,
    n_sum: Vec3 = .{},
    ns_sum: Vec3 = .{},
    uv_sum: Vec2 = .{},
    albedo_sum: [3]f64 = .{ 0.0, 0.0, 0.0 },
    variance: [3]VarianceEst = .{ .{}, .{}, .{} },
};

pub const SpectralPixel = struct {
    rgb_sum: [3]std.atomic.Value(u64) = .{ .init(0), .init(0), .init(0) },
    rgb_weight_sum: std.atomic.Value(u64) = .init(0),
    splat_rgb: [3]std.atomic.Value(u64) = .{ .init(0), .init(0), .init(0) },
};

/// Thread-local tile buffer for lock-free RGB accumulation followed by atomic merge into Film.
pub const FilmTilePixel = struct {
    rgb_sum: [3]f64 = .{ 0.0, 0.0, 0.0 },
    weight_sum: f64 = 0.0,

    pub fn load(src: *const RGBPixel) FilmTilePixel {
        var pixel: FilmTilePixel = .{};
        inline for (0..3) |i| pixel.rgb_sum[i] = types.u64ToF64(src.rgb_sum[i].load(.monotonic));
        pixel.weight_sum = types.u64ToF64(src.weight_sum.load(.monotonic));
        return pixel;
    }

    pub fn add(self: *FilmTilePixel, rgb: Vec3, weight: Float) void {
        self.rgb_sum[0] += weight * rgb.x;
        self.rgb_sum[1] += weight * rgb.y;
        self.rgb_sum[2] += weight * rgb.z;
        self.weight_sum += weight;
    }

    /// Disjoint tiles have exclusive ownership. Mitchell and sinc weights
    /// can cancel while their RGB contribution remains.
    pub fn storeExclusive(self: FilmTilePixel, dst: *RGBPixel) void {
        inline for (0..3) |i| dst.rgb_sum[i].store(types.f64ToU64(self.rgb_sum[i]), .monotonic);
        dst.weight_sum.store(types.f64ToU64(self.weight_sum), .monotonic);
    }
};

pub const FilmTile = struct {
    bounds: Bounds2i = Bounds2i.empty(),
    width: i32 = 0,
    height: i32 = 0,
    pixels: []FilmTilePixel = &.{},

    pub fn init(allocator: std.mem.Allocator, bounds: Bounds2i) !FilmTile {
        if (bounds.pmax.x <= bounds.pmin.x or bounds.pmax.y <= bounds.pmin.y) {
            return .{ .bounds = bounds };
        }
        const w = bounds.pmax.x - bounds.pmin.x;
        const h = bounds.pmax.y - bounds.pmin.y;
        const npix: usize = @intCast(@as(i64, w) * @as(i64, h));
        const pix = try allocator.alloc(FilmTilePixel, npix);
        @memset(pix, .{});
        return .{
            .bounds = bounds,
            .width = w,
            .height = h,
            .pixels = pix,
        };
    }

    pub fn deinit(self: *FilmTile, allocator: std.mem.Allocator) void {
        if (self.pixels.len > 0) allocator.free(self.pixels);
        self.* = .{};
    }

    pub fn reset(self: *FilmTile) void {
        @memset(self.pixels, .{});
    }

    pub inline fn addSampleRgb(self: *FilmTile, p_film: Point2i, sensor_rgb: Vec3, weight: Float) void {
        if (p_film.x < self.bounds.pmin.x or p_film.x >= self.bounds.pmax.x or
            p_film.y < self.bounds.pmin.y or p_film.y >= self.bounds.pmax.y)
            return;
        if (!m.cfIsfinite(sensor_rgb.x) or !m.cfIsfinite(sensor_rgb.y) or !m.cfIsfinite(sensor_rgb.z)) return;
        const idx: usize = @as(usize, @intCast(p_film.y - self.bounds.pmin.y)) * @as(usize, @intCast(self.width)) +
            @as(usize, @intCast(p_film.x - self.bounds.pmin.x));
        self.pixels[idx].add(sensor_rgb, weight);
    }
};

pub fn pixelBoundsFromCropWindow(full_res: Point2i, crop: Bounds2) Bounds2i {
    const x0 = types.fclamp(types.fmin(crop.pmin.x, crop.pmax.x), 0.0, 1.0);
    const x1 = types.fclamp(types.fmax(crop.pmin.x, crop.pmax.x), 0.0, 1.0);
    const y0 = types.fclamp(types.fmin(crop.pmin.y, crop.pmax.y), 0.0, 1.0);
    const y1 = types.fclamp(types.fmax(crop.pmin.y, crop.pmax.y), 0.0, 1.0);
    const full_b = Bounds2i{ .pmin = Point2i.init(0, 0), .pmax = full_res };
    const pb = Bounds2i{
        .pmin = Point2i.init(
            @intFromFloat(m.cfCeil(@as(Float, @floatFromInt(full_res.x)) * x0)),
            @intFromFloat(m.cfCeil(@as(Float, @floatFromInt(full_res.y)) * y0)),
        ),
        .pmax = Point2i.init(
            @intFromFloat(m.cfCeil(@as(Float, @floatFromInt(full_res.x)) * x1)),
            @intFromFloat(m.cfCeil(@as(Float, @floatFromInt(full_res.y)) * y1)),
        ),
    };
    return Bounds2i.intersect(pb, full_b);
}

pub const FilmConfig = struct {
    kind: FilmKind = .rgb,
    full_resolution: Point2i = Point2i.init(1280, 720),
    pixel_bounds: Bounds2i = Bounds2i.empty(), // empty -> crop_window or [0..full_resolution)
    crop_window: ?Bounds2 = null,
    diagonal_mm: Float = 35.0,
    sensor_name: ?[]const u8 = "cie1931",
    colorspace_id: ColorSpaceId = .srgb,
    whitebalance: Float = 0.0,
    iso: Float = 100.0,
    exposure_time: Float = 1.0,
    scale: Float = 1.0,
    max_component_value: Float = types.inf,
    write_fp16: bool = true,
    // GBufferFilm options
    output_from_render: AnimatedTransform = AnimatedTransform.static(Transform.identity()),
    apply_inverse: bool = false,
    // SpectralFilm options
    lambda_min: Float = spec.lambda_min,
    lambda_max: Float = spec.lambda_max,
    n_buckets: i32 = 16,

    pub fn default(width: i32, height: i32) FilmConfig {
        return .{
            .kind = .rgb,
            .full_resolution = Point2i.init(width, height),
            .pixel_bounds = .{ .pmin = Point2i.init(0, 0), .pmax = Point2i.init(width, height) },
            .crop_window = null,
            .diagonal_mm = 35.0,
            .sensor_name = "cie1931",
            .colorspace_id = .srgb,
            .whitebalance = 0.0,
            .iso = 100.0,
            .exposure_time = 1.0,
            .scale = 1.0,
            .max_component_value = types.inf,
            .write_fp16 = true,
            .output_from_render = AnimatedTransform.static(Transform.identity()),
            .apply_inverse = false,
            .lambda_min = spec.lambda_min,
            .lambda_max = spec.lambda_max,
            .n_buckets = 16,
        };
    }
};

pub const Film = struct {
    kind: FilmKind = .rgb,
    full_resolution: Point2i = .{},
    pixel_bounds: Bounds2i = Bounds2i.empty(),
    diagonal_m: Float = 0.035, // stored in meters = diagonal_mm * 0.001
    filter: Filter = .{},
    filter_integral: Float = 1.0,
    sensor: PixelSensor = .{},
    colorspace: *const RGBColorSpace = undefined,
    output_rgb_from_sensor_rgb: Mat3 = Mat3.identity(),
    pixels_in_output_space: bool = false, // Reconstructed SPPM pixels already use output RGB.
    max_component_value: Float = types.inf,
    write_fp16: bool = true,
    render_time_sec: Float = 0.0,
    spp: i32 = 0,
    camera_metadata: codec.types.CameraMetadata = .{},
    // Storage for RGB / GBuffer / Spectral
    width: i32 = 0,
    height: i32 = 0,
    rgb_pixels: []RGBPixel = &.{},
    gbuf_pixels: []GBufferPixel = &.{},
    spec_pixels: []SpectralPixel = &.{},
    // GBuffer transform
    output_from_render: AnimatedTransform = .{},
    apply_inverse: bool = false,
    // Spectral bucket flat buffers
    lambda_min: Float = spec.lambda_min,
    lambda_max: Float = spec.lambda_max,
    n_buckets: i32 = 16,
    bucket_sums: []std.atomic.Value(u64) = &.{},
    bucket_weights: []std.atomic.Value(u64) = &.{},
    bucket_splats: []std.atomic.Value(u64) = &.{},

    pub fn init(allocator: std.mem.Allocator, cfg: *const FilmConfig, filter_opt: ?*const Filter) !Film {
        if (cfg.full_resolution.x <= 0 or cfg.full_resolution.y <= 0) {
            return FilmError.InvalidFilmConfig;
        }

        const full_b = Bounds2i{ .pmin = Point2i.init(0, 0), .pmax = cfg.full_resolution };
        var pb = cfg.pixel_bounds;
        if (pb.pmax.x <= pb.pmin.x or pb.pmax.y <= pb.pmin.y) {
            if (cfg.crop_window) |cw| {
                pb = pixelBoundsFromCropWindow(cfg.full_resolution, cw);
            } else {
                pb = full_b;
            }
        }
        pb = Bounds2i.intersect(pb, full_b);
        if (pb.pmax.x <= pb.pmin.x or pb.pmax.y <= pb.pmin.y) {
            return FilmError.InvalidFilmConfig;
        }

        const width = pb.pmax.x - pb.pmin.x;
        const height = pb.pmax.y - pb.pmin.y;
        const diag_mm: Float = if (cfg.diagonal_mm > 0.0) cfg.diagonal_mm else 35.0;

        var filt = if (filter_opt) |flt|
            try flt.clone(allocator)
        else
            try Filter.initGaussian(allocator, Vec2.init(1.5, 1.5), 0.5);
        errdefer filt.deinit(allocator);

        var fi = filt.getIntegral();
        if (fi == 0.0) fi = 1.0;

        const cs = spec.getColorSpace(cfg.colorspace_id);
        const iso: Float = if (cfg.iso > 0.0) cfg.iso else 100.0;
        const exp_t: Float = if (cfg.exposure_time > 0.0) cfg.exposure_time else 1.0;
        const sc: Float = if (cfg.scale > 0.0) cfg.scale else 1.0;
        const imaging_ratio = exp_t * (iso / 100.0) * sc;
        const sname: []const u8 = if (cfg.sensor_name) |sn| (if (sn.len > 0) sn else "cie1931") else "cie1931";

        const sensor = PixelSensor.init(sname, cs, cfg.whitebalance, imaging_ratio) orelse
            return FilmError.InvalidSensor;

        var film = Film{
            .kind = cfg.kind,
            .full_resolution = cfg.full_resolution,
            .pixel_bounds = pb,
            .diagonal_m = diag_mm * @as(f32, 0.001),
            .filter = filt,
            .filter_integral = fi,
            .sensor = sensor,
            .colorspace = cs,
            .output_rgb_from_sensor_rgb = Mat3.mul(cs.rgb_from_xyz, sensor.xyz_from_sensor_rgb),
            .max_component_value = if (cfg.max_component_value > 0.0) cfg.max_component_value else types.inf,
            .write_fp16 = cfg.write_fp16,
            .render_time_sec = 0.0,
            .spp = 0,
            .width = width,
            .height = height,
        };

        const npix: usize = @intCast(@as(i64, width) * @as(i64, height));
        switch (cfg.kind) {
            .rgb => {
                const buf = try allocator.alloc(RGBPixel, npix);
                @memset(buf, .{});
                mem.adviseHugePages(buf);
                film.rgb_pixels = buf;
            },
            .gbuffer => {
                film.output_from_render = cfg.output_from_render;
                film.apply_inverse = cfg.apply_inverse;
                const buf = try allocator.alloc(GBufferPixel, npix);
                @memset(buf, .{});
                mem.adviseHugePages(buf);
                film.gbuf_pixels = buf;
            },
            .spectral => {
                film.lambda_min = cfg.lambda_min;
                film.lambda_max = cfg.lambda_max;
                film.n_buckets = cfg.n_buckets;
                if (!(film.lambda_min >= spec.lambda_min and film.lambda_max <= spec.lambda_max and
                    film.lambda_min < film.lambda_max) or film.n_buckets <= 0 or
                    @as(Float, @floatFromInt(film.n_buckets)) > (film.lambda_max - film.lambda_min) * 1000.0 or
                    npix > std.math.maxInt(usize) / @sizeOf(std.atomic.Value(u64)) / @as(usize, @intCast(film.n_buckets)))
                {
                    return FilmError.InvalidFilmConfig;
                }
                const nb = npix * @as(usize, @intCast(film.n_buckets));
                const sp = try allocator.alloc(SpectralPixel, npix);
                errdefer allocator.free(sp);
                const bs = try allocator.alloc(std.atomic.Value(u64), nb);
                errdefer allocator.free(bs);
                const bw = try allocator.alloc(std.atomic.Value(u64), nb);
                errdefer allocator.free(bw);
                const bsp = try allocator.alloc(std.atomic.Value(u64), nb);
                errdefer allocator.free(bsp);

                @memset(sp, .{});
                for (bs) |*a| a.* = .init(0);
                for (bw) |*a| a.* = .init(0);
                for (bsp) |*a| a.* = .init(0);
                mem.adviseHugePages(sp);
                mem.adviseHugePages(bs);
                mem.adviseHugePages(bw);
                mem.adviseHugePages(bsp);

                film.spec_pixels = sp;
                film.bucket_sums = bs;
                film.bucket_weights = bw;
                film.bucket_splats = bsp;
            },
        }
        return film;
    }

    /// BDPT strategy films use the same crop and calibrated sensor as the main film.
    pub fn initMatchingRgb(allocator: std.mem.Allocator, source: *const Film) !Film {
        var cfg = FilmConfig.default(source.full_resolution.x, source.full_resolution.y);
        cfg.pixel_bounds = source.pixel_bounds;
        cfg.max_component_value = source.max_component_value;
        cfg.write_fp16 = source.write_fp16;
        var film = try init(allocator, &cfg, &source.filter);
        film.diagonal_m = source.diagonal_m;
        film.sensor = source.sensor;
        film.colorspace = source.colorspace;
        film.output_rgb_from_sensor_rgb = source.output_rgb_from_sensor_rgb;
        return film;
    }

    pub fn deinit(self: *Film, allocator: std.mem.Allocator) void {
        self.filter.deinit(allocator);
        if (self.rgb_pixels.len > 0) allocator.free(self.rgb_pixels);
        if (self.gbuf_pixels.len > 0) allocator.free(self.gbuf_pixels);
        if (self.spec_pixels.len > 0) allocator.free(self.spec_pixels);
        if (self.bucket_sums.len > 0) allocator.free(self.bucket_sums);
        if (self.bucket_weights.len > 0) allocator.free(self.bucket_weights);
        if (self.bucket_splats.len > 0) allocator.free(self.bucket_splats);
        self.rgb_pixels = &.{};
        self.gbuf_pixels = &.{};
        self.spec_pixels = &.{};
        self.bucket_sums = &.{};
        self.bucket_weights = &.{};
        self.bucket_splats = &.{};
        self.width = 0;
        self.height = 0;
    }

    pub fn reset(self: *Film) void {
        self.pixels_in_output_space = false;
        if (self.rgb_pixels.len > 0) @memset(self.rgb_pixels, .{});
        if (self.gbuf_pixels.len > 0) @memset(self.gbuf_pixels, .{});
        if (self.spec_pixels.len > 0) {
            @memset(self.spec_pixels, .{});
            for (self.bucket_sums) |*a| a.* = .init(0);
            for (self.bucket_weights) |*a| a.* = .init(0);
            for (self.bucket_splats) |*a| a.* = .init(0);
        }
    }

    pub inline fn sampleBounds(self: *const Film) Bounds2 {
        const r = self.filter.radius;
        return .{
            .pmin = Vec2.init(
                @as(Float, @floatFromInt(self.pixel_bounds.pmin.x)) - r.x + 0.5,
                @as(Float, @floatFromInt(self.pixel_bounds.pmin.y)) - r.y + 0.5,
            ),
            .pmax = Vec2.init(
                @as(Float, @floatFromInt(self.pixel_bounds.pmax.x)) + r.x - 0.5,
                @as(Float, @floatFromInt(self.pixel_bounds.pmax.y)) + r.y - 0.5,
            ),
        };
    }

    pub inline fn sampleWavelengths(self: *const Film, u: Float) SampledWavelengths {
        if (self.kind == .spectral) {
            return spec.sampleUniformWavelengths(u, self.lambda_min, self.lambda_max);
        }
        return spec.sampleVisibleWavelengths(u);
    }

    pub inline fn spectralLambdaToBucket(self: *const Film, lambda: Float) i32 {
        const b = @as(Float, @floatFromInt(self.n_buckets)) * (lambda - self.lambda_min) /
            (self.lambda_max - self.lambda_min);
        if (!(b > 0.0)) return 0;
        const max_b: Float = @floatFromInt(self.n_buckets - 1);
        if (b >= max_b) return self.n_buckets - 1;
        return @intFromFloat(b);
    }

    /// Thread-safe direct sensor-RGB sample accumulation.
    pub fn addSampleRgb(self: *Film, p_film: Point2i, sensor_rgb_in: Vec3, weight: Float) void {
        if (p_film.x < self.pixel_bounds.pmin.x or p_film.x >= self.pixel_bounds.pmax.x or
            p_film.y < self.pixel_bounds.pmin.y or p_film.y >= self.pixel_bounds.pmax.y)
            return;

        var rgb = sensor_rgb_in;
        if (!m.cfIsfinite(rgb.x) or !m.cfIsfinite(rgb.y) or !m.cfIsfinite(rgb.z)) return;

        const max_c = types.fmax(rgb.x, types.fmax(rgb.y, rgb.z));
        if (max_c > self.max_component_value and max_c > 0.0) {
            rgb = rgb.scale(self.max_component_value / max_c);
        }

        const idx: usize = @as(usize, @intCast(p_film.y - self.pixel_bounds.pmin.y)) * @as(usize, @intCast(self.width)) +
            @as(usize, @intCast(p_film.x - self.pixel_bounds.pmin.x));

        switch (self.kind) {
            .rgb => {
                const px = &self.rgb_pixels[idx];
                atomicAddF64(&px.rgb_sum[0], @floatCast(weight * rgb.x));
                atomicAddF64(&px.rgb_sum[1], @floatCast(weight * rgb.y));
                atomicAddF64(&px.rgb_sum[2], @floatCast(weight * rgb.z));
                atomicAddF64(&px.weight_sum, @floatCast(weight));
            },
            .gbuffer => {
                const px = &self.gbuf_pixels[idx];
                px.lock.lock();
                defer px.lock.unlock();
                px.rgb_sum[0] += @as(f64, @floatCast(weight * rgb.x));
                px.rgb_sum[1] += @as(f64, @floatCast(weight * rgb.y));
                px.rgb_sum[2] += @as(f64, @floatCast(weight * rgb.z));
                px.weight_sum += @as(f64, @floatCast(weight));
            },
            .spectral => {
                const px = &self.spec_pixels[idx];
                atomicAddF64(&px.rgb_sum[0], @floatCast(weight * rgb.x));
                atomicAddF64(&px.rgb_sum[1], @floatCast(weight * rgb.y));
                atomicAddF64(&px.rgb_sum[2], @floatCast(weight * rgb.z));
                atomicAddF64(&px.rgb_weight_sum, @floatCast(weight));
            },
        }
    }

    /// Atomically flush a FilmTile's accumulated RGB sums and weights into the Film.
    pub fn mergeTile(self: *Film, tile: *const FilmTile) void {
        if (tile.pixels.len == 0) return;
        const overlap = Bounds2i.intersect(tile.bounds, self.pixel_bounds);
        if (overlap.pmax.x <= overlap.pmin.x or overlap.pmax.y <= overlap.pmin.y) return;

        var py = overlap.pmin.y;
        while (py < overlap.pmax.y) : (py += 1) {
            var px_coord = overlap.pmin.x;
            while (px_coord < overlap.pmax.x) : (px_coord += 1) {
                const tidx: usize = @as(usize, @intCast(py - tile.bounds.pmin.y)) * @as(usize, @intCast(tile.width)) +
                    @as(usize, @intCast(px_coord - tile.bounds.pmin.x));
                const tp = tile.pixels[tidx];
                if (tp.weight_sum == 0.0 and tp.rgb_sum[0] == 0.0 and tp.rgb_sum[1] == 0.0 and tp.rgb_sum[2] == 0.0) {
                    continue;
                }
                const fidx: usize = @as(usize, @intCast(py - self.pixel_bounds.pmin.y)) * @as(usize, @intCast(self.width)) +
                    @as(usize, @intCast(px_coord - self.pixel_bounds.pmin.x));
                switch (self.kind) {
                    .rgb => {
                        const dst = &self.rgb_pixels[fidx];
                        atomicAddF64(&dst.rgb_sum[0], tp.rgb_sum[0]);
                        atomicAddF64(&dst.rgb_sum[1], tp.rgb_sum[1]);
                        atomicAddF64(&dst.rgb_sum[2], tp.rgb_sum[2]);
                        atomicAddF64(&dst.weight_sum, tp.weight_sum);
                    },
                    .gbuffer => {
                        const dst = &self.gbuf_pixels[fidx];
                        dst.lock.lock();
                        defer dst.lock.unlock();
                        dst.rgb_sum[0] += tp.rgb_sum[0];
                        dst.rgb_sum[1] += tp.rgb_sum[1];
                        dst.rgb_sum[2] += tp.rgb_sum[2];
                        dst.weight_sum += tp.weight_sum;
                    },
                    .spectral => {
                        const dst = &self.spec_pixels[fidx];
                        atomicAddF64(&dst.rgb_sum[0], tp.rgb_sum[0]);
                        atomicAddF64(&dst.rgb_sum[1], tp.rgb_sum[1]);
                        atomicAddF64(&dst.rgb_sum[2], tp.rgb_sum[2]);
                        atomicAddF64(&dst.rgb_weight_sum, tp.weight_sum);
                    },
                }
            }
        }
    }

    /// Thread-safe spectral sample accumulation (RGB / GBuffer / Spectral).
    pub fn addSample(
        self: *Film,
        p_film: Point2i,
        L_in: SampledSpectrum,
        swl: *const SampledWavelengths,
        vs_opt: ?*const VisibleSurface,
        weight: Float,
    ) void {
        if (p_film.x < self.pixel_bounds.pmin.x or p_film.x >= self.pixel_bounds.pmax.x or
            p_film.y < self.pixel_bounds.pmin.y or p_film.y >= self.pixel_bounds.pmax.y)
            return;

        var rgb = self.sensor.toSensorRgb(L_in, swl);
        if (!m.cfIsfinite(rgb.x) or !m.cfIsfinite(rgb.y) or !m.cfIsfinite(rgb.z)) return;

        const max_c = types.fmax(rgb.x, types.fmax(rgb.y, rgb.z));
        if (max_c > self.max_component_value and max_c > 0.0) {
            rgb = rgb.scale(self.max_component_value / max_c);
        }

        const idx: usize = @as(usize, @intCast(p_film.y - self.pixel_bounds.pmin.y)) * @as(usize, @intCast(self.width)) +
            @as(usize, @intCast(p_film.x - self.pixel_bounds.pmin.x));

        switch (self.kind) {
            .rgb => {
                const px = &self.rgb_pixels[idx];
                atomicAddF64(&px.rgb_sum[0], @floatCast(weight * rgb.x));
                atomicAddF64(&px.rgb_sum[1], @floatCast(weight * rgb.y));
                atomicAddF64(&px.rgb_sum[2], @floatCast(weight * rgb.z));
                atomicAddF64(&px.weight_sum, @floatCast(weight));
            },
            .gbuffer => {
                const px = &self.gbuf_pixels[idx];
                px.lock.lock();
                defer px.lock.unlock();
                if (vs_opt) |vs| {
                    if (vs.set) {
                        px.gbuffer_weight_sum += @as(f64, @floatCast(weight));
                        px.variance[0].add(rgb.x);
                        px.variance[1].add(rgb.y);
                        px.variance[2].add(rgb.z);

                        const gp = if (self.apply_inverse)
                            self.output_from_render.applyInvPoint(vs.p, vs.time)
                        else
                            self.output_from_render.applyPoint(vs.p, vs.time);
                        const gn = if (self.apply_inverse)
                            self.output_from_render.applyInvNormal(vs.n, vs.time)
                        else
                            self.output_from_render.applyNormal(vs.n, vs.time);
                        const gns = if (self.apply_inverse)
                            self.output_from_render.applyInvNormal(vs.ns, vs.time)
                        else
                            self.output_from_render.applyNormal(vs.ns, vs.time);
                        const gdpdx = if (self.apply_inverse)
                            self.output_from_render.applyInvVec(vs.dpdx, vs.time)
                        else
                            self.output_from_render.applyVec(vs.dpdx, vs.time);
                        const gdpdy = if (self.apply_inverse)
                            self.output_from_render.applyInvVec(vs.dpdy, vs.time)
                        else
                            self.output_from_render.applyVec(vs.dpdy, vs.time);

                        px.p_sum = px.p_sum.add(gp.scale(weight));
                        px.n_sum = px.n_sum.add(gn.scale(weight));
                        px.ns_sum = px.ns_sum.add(gns.scale(weight));
                        px.dzdx_sum += weight * gdpdx.z;
                        px.dzdy_sum += weight * gdpdy.z;
                        px.uv_sum = px.uv_sum.add(vs.uv.scale(weight));

                        const ill = spec.illuminantSample(self.colorspace, swl);
                        const alb_xyz = spec.swlToXyz(vs.albedo * ill, swl);
                        const alb_rgb = self.colorspace.rgb_from_xyz.mulVec(alb_xyz);
                        px.albedo_sum[0] += @as(f64, @floatCast(weight * alb_rgb.x));
                        px.albedo_sum[1] += @as(f64, @floatCast(weight * alb_rgb.y));
                        px.albedo_sum[2] += @as(f64, @floatCast(weight * alb_rgb.z));
                    }
                }
                px.rgb_sum[0] += @as(f64, @floatCast(weight * rgb.x));
                px.rgb_sum[1] += @as(f64, @floatCast(weight * rgb.y));
                px.rgb_sum[2] += @as(f64, @floatCast(weight * rgb.z));
                px.weight_sum += @as(f64, @floatCast(weight));
            },
            .spectral => {
                const px = &self.spec_pixels[idx];
                atomicAddF64(&px.rgb_sum[0], @floatCast(weight * rgb.x));
                atomicAddF64(&px.rgb_sum[1], @floatCast(weight * rgb.y));
                atomicAddF64(&px.rgb_sum[2], @floatCast(weight * rgb.z));
                atomicAddF64(&px.rgb_weight_sum, @floatCast(weight));

                var L = L_in;
                const terminated = swl.secondary_terminated;
                const lm = if (terminated) L[0] else spec.specMaxComp(L);
                if (lm > self.max_component_value and lm > 0.0) {
                    L *= spec.specSplat(self.max_component_value / lm);
                }
                L *= spec.specSplat(weight * spec.cie_y_integral);

                const base = idx * @as(usize, @intCast(self.n_buckets));
                if (terminated) {
                    const b: usize = @intCast(self.spectralLambdaToBucket(swl.lambda[0]));
                    atomicAddF64(&self.bucket_sums[base + b], 4.0 * @as(f64, @floatCast(L[0])));
                    atomicAddF64(&self.bucket_weights[base + b], 4.0 * @as(f64, @floatCast(weight)));
                } else {
                    inline for (0..4) |lane| {
                        const b: usize = @intCast(self.spectralLambdaToBucket(swl.lambda[lane]));
                        atomicAddF64(&self.bucket_sums[base + b], @floatCast(L[lane]));
                        atomicAddF64(&self.bucket_weights[base + b], @floatCast(weight));
                    }
                }
            },
        }
    }

    /// Filter-convolved thread-safe splat accumulation.
    pub fn addSplat(
        self: *Film,
        p_film: Vec2,
        L_in: SampledSpectrum,
        swl: *const SampledWavelengths,
    ) void {
        if (spec.specHasNan(L_in)) return;

        var rgb = self.sensor.toSensorRgb(L_in, swl);
        if (!m.cfIsfinite(rgb.x) or !m.cfIsfinite(rgb.y) or !m.cfIsfinite(rgb.z)) return;

        const max_c = types.fmax(rgb.x, types.fmax(rgb.y, rgb.z));
        if (max_c > self.max_component_value and max_c > 0.0) {
            rgb = rgb.scale(self.max_component_value / max_c);
        }

        // Use v4's half-open pixel convention at exact box-filter boundaries.
        const r = self.filter.radius;
        const p = p_film.add(Vec2.init(0.5, 0.5));
        const x0_f = m.cfFloor(p.x - r.x);
        const y0_f = m.cfFloor(p.y - r.y);
        const x1_f = m.cfFloor(p.x + r.x);
        const y1_f = m.cfFloor(p.y + r.y);
        if (!m.cfIsfinite(x0_f) or !m.cfIsfinite(y0_f) or !m.cfIsfinite(x1_f) or !m.cfIsfinite(y1_f)) return;

        const min_x_f: f64 = @floatFromInt(self.pixel_bounds.pmin.x);
        const min_y_f: f64 = @floatFromInt(self.pixel_bounds.pmin.y);
        const max_x_f: f64 = @floatFromInt(self.pixel_bounds.pmax.x - 1);
        const max_y_f: f64 = @floatFromInt(self.pixel_bounds.pmax.y - 1);
        if (x1_f < min_x_f or y1_f < min_y_f or x0_f > max_x_f or y0_f > max_y_f) return;

        const x0: i32 = @intFromFloat(@max(x0_f, min_x_f));
        const y0: i32 = @intFromFloat(@max(y0_f, min_y_f));
        const x1: i32 = @intFromFloat(@min(x1_f, max_x_f));
        const y1: i32 = @intFromFloat(@min(y1_f, max_y_f));
        if (x0 > x1 or y0 > y1) return;

        var L_spec = spec.specZero();
        if (self.kind == .spectral) {
            var L = L_in;
            const lm = if (swl.secondary_terminated) L[0] else spec.specMaxComp(L);
            if (lm > self.max_component_value and lm > 0.0) {
                L *= spec.specSplat(self.max_component_value / lm);
            }
            L_spec = spec.specSafeDiv(L, swl.pdf) * spec.specSplat(0.25);
        }

        var py = y0;
        while (py <= y1) : (py += 1) {
            var px = x0;
            while (px <= x1) : (px += 1) {
                const offset = Vec2.init(
                    p_film.x - @as(Float, @floatFromInt(px)) - 0.5,
                    p_film.y - @as(Float, @floatFromInt(py)) - 0.5,
                );
                const wt = self.filter.eval(offset);
                if (wt == 0.0) continue;

                const idx: usize = @as(usize, @intCast(py - self.pixel_bounds.pmin.y)) * @as(usize, @intCast(self.width)) +
                    @as(usize, @intCast(px - self.pixel_bounds.pmin.x));

                const splat: *[3]std.atomic.Value(u64) = switch (self.kind) {
                    .rgb => &self.rgb_pixels[idx].splat_rgb,
                    .gbuffer => &self.gbuf_pixels[idx].splat_rgb,
                    .spectral => &self.spec_pixels[idx].splat_rgb,
                };
                // Like RGBFilm::AddSplat, widen the filtered contribution before summing.
                atomicAddF64(&splat[0], @floatCast(wt * rgb.x));
                atomicAddF64(&splat[1], @floatCast(wt * rgb.y));
                atomicAddF64(&splat[2], @floatCast(wt * rgb.z));

                if (self.kind == .spectral) {
                    const base = idx * @as(usize, @intCast(self.n_buckets));
                    inline for (0..4) |lane| {
                        if (L_spec[lane] != 0.0) {
                            const b: usize = @intCast(self.spectralLambdaToBucket(swl.lambda[lane]));
                            atomicAddF64(&self.bucket_splats[base + b], @floatCast(wt * L_spec[lane]));
                        }
                    }
                }
            }
        }
    }

    pub fn getPixelRgb(self: *const Film, p: Point2i, splat_scale: Float) Vec3 {
        if (p.x < self.pixel_bounds.pmin.x or p.x >= self.pixel_bounds.pmax.x or
            p.y < self.pixel_bounds.pmin.y or p.y >= self.pixel_bounds.pmax.y)
            return Vec3.zero();

        const idx: usize = @as(usize, @intCast(p.y - self.pixel_bounds.pmin.y)) * @as(usize, @intCast(self.width)) +
            @as(usize, @intCast(p.x - self.pixel_bounds.pmin.x));

        var r: f64 = 0.0;
        var g: f64 = 0.0;
        var b: f64 = 0.0;
        var wsum: f64 = 0.0;
        var splat: *const [3]std.atomic.Value(u64) = undefined;

        switch (self.kind) {
            .rgb => {
                const px = &self.rgb_pixels[idx];
                r = types.u64ToF64(px.rgb_sum[0].load(.monotonic));
                g = types.u64ToF64(px.rgb_sum[1].load(.monotonic));
                b = types.u64ToF64(px.rgb_sum[2].load(.monotonic));
                wsum = types.u64ToF64(px.weight_sum.load(.monotonic));
                splat = &px.splat_rgb;
            },
            .gbuffer => {
                const px = &self.gbuf_pixels[idx];
                r = px.rgb_sum[0];
                g = px.rgb_sum[1];
                b = px.rgb_sum[2];
                wsum = px.weight_sum;
                splat = &px.splat_rgb;
            },
            .spectral => {
                const px = &self.spec_pixels[idx];
                r = types.u64ToF64(px.rgb_sum[0].load(.monotonic));
                g = types.u64ToF64(px.rgb_sum[1].load(.monotonic));
                b = types.u64ToF64(px.rgb_sum[2].load(.monotonic));
                wsum = types.u64ToF64(px.rgb_weight_sum.load(.monotonic));
                splat = &px.splat_rgb;
            },
        }

        var rgb = Vec3.init(@floatCast(r), @floatCast(g), @floatCast(b));
        // v4 normalizes the camera RGB as Float, then adds the scaled double splat in f64.
        const weight: Float = @floatCast(wsum);
        if (weight != 0.0) {
            rgb.x /= weight;
            rgb.y /= weight;
            rgb.z /= weight;
        }

        const sr = types.u64ToF64(splat[0].load(.monotonic));
        const sg = types.u64ToF64(splat[1].load(.monotonic));
        const sb = types.u64ToF64(splat[2].load(.monotonic));
        const ss: f64 = @floatCast(splat_scale);
        const fi: f64 = @floatCast(self.filter_integral);
        rgb.x = @floatCast(@as(f64, @floatCast(rgb.x)) + ss * sr / fi);
        rgb.y = @floatCast(@as(f64, @floatCast(rgb.y)) + ss * sg / fi);
        rgb.z = @floatCast(@as(f64, @floatCast(rgb.z)) + ss * sb / fi);

        return if (self.pixels_in_output_space) rgb else self.output_rgb_from_sensor_rgb.mulVec(rgb);
    }

    pub inline fn toOutputRgb(self: *const Film, L: SampledSpectrum, swl: *const SampledWavelengths) Vec3 {
        const srgb = self.sensor.toSensorRgb(L, swl);
        return self.output_rgb_from_sensor_rgb.mulVec(srgb);
    }

    /// Reconstruct an interleaved f32 RGB `codec.Image` (usable for `--display-server` / `tev` live updates).
    pub fn toImage(self: *const Film, allocator: std.mem.Allocator, splat_scale: Float, clamp_half: bool) !codec.Image {
        if (self.width <= 0 or self.height <= 0) return FilmError.EmptyImage;
        const w: usize = @intCast(self.width);
        const h: usize = @intCast(self.height);
        const npix = w * h;
        const pixels = try allocator.alloc(f32, npix * 3);
        errdefer allocator.free(pixels);

        for (0..h) |y| {
            for (0..w) |x| {
                const p = Point2i.init(
                    self.pixel_bounds.pmin.x + @as(i32, @intCast(x)),
                    self.pixel_bounds.pmin.y + @as(i32, @intCast(y)),
                );
                const rgb = self.getPixelRgb(p, splat_scale);
                const off = (y * w + x) * 3;
                pixels[off + 0] = @floatCast(clampFp16IfNeeded(rgb.x, clamp_half));
                pixels[off + 1] = @floatCast(clampFp16IfNeeded(rgb.y, clamp_half));
                pixels[off + 2] = @floatCast(clampFp16IfNeeded(rgb.z, clamp_half));
            }
        }

        return .{
            .width = self.width,
            .height = self.height,
            .n_channels = 3,
            .fmt = if (clamp_half) .half else .float,
            .colorspace = @fromBackingInt(@intCast(@backingInt(self.colorspace.id))),
            .has_alpha = false,
            .alpha_linear = false,
            .pixels_f32 = pixels,
            .pixels_u8 = null,
            .data_x0 = self.pixel_bounds.pmin.x,
            .data_y0 = self.pixel_bounds.pmin.y,
            .data_x1 = self.pixel_bounds.pmax.x,
            .data_y1 = self.pixel_bounds.pmax.y,
            .full_w = self.full_resolution.x,
            .full_h = self.full_resolution.y,
            .render_time_sec = @floatCast(self.render_time_sec),
            .spp = self.spp,
            .camera_metadata = self.camera_metadata,
        };
    }

    /// Encode GBuffer (25 channels) or Spectral (3 + n_buckets channels) OpenEXR into an owned byte slice.
    pub fn writeMultichannelExrMem(self: *const Film, allocator: std.mem.Allocator, splat_scale: Float) ![]u8 {
        if (self.width <= 0 or self.height <= 0) return FilmError.EmptyImage;
        const w: usize = @intCast(self.width);
        const h: usize = @intCast(self.height);
        const npix = w * h;

        if (self.kind == .gbuffer) {
            const gbuf_names = [25][]const u8{
                "R",                  "G",                  "B",
                "Albedo.R",           "Albedo.G",           "Albedo.B",
                "P.X",                "P.Y",                "P.Z",
                "dzdx",               "dzdy",               "N.X",
                "N.Y",                "N.Z",                "Ns.X",
                "Ns.Y",               "Ns.Z",               "u",
                "v",                  "Variance.R",         "Variance.G",
                "Variance.B",         "RelativeVariance.R", "RelativeVariance.G",
                "RelativeVariance.B",
            };
            const slab = try allocator.alloc(Float, 25 * npix);
            defer allocator.free(slab);
            var planes: [25][]const Float = undefined;
            for (0..25) |c| planes[c] = slab[c * npix .. (c + 1) * npix];

            for (0..h) |y| {
                for (0..w) |x| {
                    const idx = y * w + x;
                    const p = Point2i.init(
                        self.pixel_bounds.pmin.x + @as(i32, @intCast(x)),
                        self.pixel_bounds.pmin.y + @as(i32, @intCast(y)),
                    );
                    const rgb = self.getPixelRgb(p, splat_scale);
                    const px = &self.gbuf_pixels[idx];

                    // v4 casts sums to Float before division. Albedo includes the
                    // background weight; position and derivatives do not.
                    var wsum: Float = @floatCast(px.weight_sum);
                    var gwsum: Float = @floatCast(px.gbuffer_weight_sum);
                    if (wsum == 0.0) wsum = 1.0;
                    if (gwsum == 0.0) gwsum = 1.0;
                    const pt = Vec3.init(px.p_sum.x / gwsum, px.p_sum.y / gwsum, px.p_sum.z / gwsum);
                    const uv = Vec2.init(px.uv_sum.x / gwsum, px.uv_sum.y / gwsum);
                    const n = if (px.n_sum.lenSq() > 0.0) px.n_sum.norm() else Vec3.zero();
                    const ns = if (px.ns_sum.lenSq() > 0.0) px.ns_sum.norm() else Vec3.zero();

                    const vals = [25]Float{
                        clampFp16IfNeeded(rgb.x, self.write_fp16),
                        clampFp16IfNeeded(rgb.y, self.write_fp16),
                        clampFp16IfNeeded(rgb.z, self.write_fp16),
                        @as(Float, @floatCast(px.albedo_sum[0])) / wsum,
                        @as(Float, @floatCast(px.albedo_sum[1])) / wsum,
                        @as(Float, @floatCast(px.albedo_sum[2])) / wsum,
                        pt.x,
                        pt.y,
                        pt.z,
                        m.cfFabs(px.dzdx_sum / gwsum),
                        m.cfFabs(px.dzdy_sum / gwsum),
                        n.x,
                        n.y,
                        n.z,
                        ns.x,
                        ns.y,
                        ns.z,
                        uv.x,
                        uv.y,
                        px.variance[0].variance(),
                        px.variance[1].variance(),
                        px.variance[2].variance(),
                        px.variance[0].relativeVariance(),
                        px.variance[1].relativeVariance(),
                        px.variance[2].relativeVariance(),
                    };
                    for (0..25) |c| slab[c * npix + idx] = vals[c];
                }
            }
            return encodeMultichannelExr(allocator, self, &gbuf_names, &planes);
        }

        if (self.kind == .spectral) {
            const nb: usize = @intCast(self.n_buckets);
            const n_ch = 3 + nb;
            const slab = try allocator.alloc(Float, n_ch * npix);
            defer allocator.free(slab);
            const names = try allocator.alloc([]const u8, n_ch);
            defer allocator.free(names);
            const name_buf = try allocator.alloc(u8, n_ch * 32);
            defer allocator.free(name_buf);
            const planes = try allocator.alloc([]const Float, n_ch);
            defer allocator.free(planes);

            names[0] = "R";
            names[1] = "G";
            names[2] = "B";
            for (0..nb) |b| {
                const dst = name_buf[(3 + b) * 32 .. (4 + b) * 32];
                const lam = types.flerp(
                    (@as(Float, @floatFromInt(b)) + 0.5) / @as(Float, @floatFromInt(nb)),
                    self.lambda_min,
                    self.lambda_max,
                );
                // Match v4 StringPrintf("%.3fnm", lam) and IEEE round-half-to-even,
                // with OpenEXR spectral convention '.' -> ','.
                const milli: u64 = if (lam > 0.0) @intFromFloat(m.rint(@as(f64, @floatCast(lam)) * 1000.0)) else 0;
                const formatted = std.fmt.bufPrint(dst, "S0.{d},{d:0>3}nm", .{ milli / 1000, milli % 1000 }) catch
                    return FilmError.InvalidFilmConfig;
                if (b > 0 and std.mem.eql(u8, formatted, names[2 + b])) {
                    return FilmError.DuplicateSpectralChannel;
                }
                names[3 + b] = formatted;
            }
            for (0..n_ch) |c| planes[c] = slab[c * npix .. (c + 1) * npix];

            const denominator = (self.lambda_max - self.lambda_min) * self.filter_integral;
            for (0..h) |y| {
                for (0..w) |x| {
                    const idx = y * w + x;
                    const p = Point2i.init(
                        self.pixel_bounds.pmin.x + @as(i32, @intCast(x)),
                        self.pixel_bounds.pmin.y + @as(i32, @intCast(y)),
                    );
                    const rgb = self.getPixelRgb(p, splat_scale);
                    slab[0 * npix + idx] = clampFp16IfNeeded(rgb.x, self.write_fp16);
                    slab[1 * npix + idx] = clampFp16IfNeeded(rgb.y, self.write_fp16);
                    slab[2 * npix + idx] = clampFp16IfNeeded(rgb.z, self.write_fp16);

                    const base = idx * nb;
                    for (0..nb) |b| {
                        const bsum = types.u64ToF64(self.bucket_sums[base + b].load(.monotonic));
                        const bw = types.u64ToF64(self.bucket_weights[base + b].load(.monotonic));
                        const bs = types.u64ToF64(self.bucket_splats[base + b].load(.monotonic));
                        var val: Float = @floatCast(
                            @as(f64, @floatCast(splat_scale)) * bs * @as(f64, @floatCast(spec.cie_y_integral)) *
                                @as(f64, @floatFromInt(nb)) / @as(f64, @floatCast(denominator)),
                        );
                        if (bw > 0.0) {
                            val = @floatCast(@as(f64, @floatCast(val)) + bsum / bw);
                        }
                        slab[(3 + b) * npix + idx] = clampFp16IfNeeded(val, self.write_fp16);
                    }
                }
            }
            return encodeMultichannelExr(allocator, self, names, planes);
        }

        // Standard RGB EXR
        var img = try self.toImage(allocator, splat_scale, self.write_fp16);
        defer img.deinit(allocator);
        const cs = self.colorspace;
        const xy = [8]f32{
            @floatCast(cs.r.x), @floatCast(cs.r.y),
            @floatCast(cs.g.x), @floatCast(cs.g.y),
            @floatCast(cs.b.x), @floatCast(cs.b.y),
            @floatCast(cs.w.x), @floatCast(cs.w.y),
        };
        return codec.img_exr.writeMemChromaticities(allocator, &img, self.write_fp16, &xy);
    }

    /// SPPM outputs the reconstructed FP32 RGB image, not the film's named channels.
    pub fn writeFloatRgb(self: *const Film, allocator: std.mem.Allocator, path: []const u8, splat_scale: Float) !void {
        if (self.width <= 0 or self.height <= 0 or path.len == 0) return FilmError.EmptyImage;
        return self.writeRgbImage(allocator, path, splat_scale, false);
    }

    /// Write full film image (GBuffer 25-ch EXR, Spectral multi-ch EXR, or RGB EXR/PNG/PFM/QOI).
    pub fn writeImage(self: *const Film, allocator: std.mem.Allocator, path: []const u8, splat_scale: Float) !void {
        if (self.width <= 0 or self.height <= 0 or path.len == 0) return FilmError.EmptyImage;
        if ((self.kind == .gbuffer or self.kind == .spectral) and fs.endsWithIgnoreCase(path, ".exr")) {
            const bytes = try self.writeMultichannelExrMem(allocator, splat_scale);
            defer allocator.free(bytes);
            try fs.writeFile(path, bytes);
            return;
        }
        return self.writeRgbImage(allocator, path, splat_scale, self.write_fp16);
    }

    fn convertImageToSrgb(self: *const Film, img: *codec.Image) void {
        if (self.colorspace.id == .srgb) return;
        const to_srgb = Mat3.mul(spec.getColorSpace(.srgb).rgb_from_xyz, self.colorspace.xyz_from_rgb);
        const pixels = img.pixels_f32.?;
        // PBRT converts the stored float image, including for a double build.
        var i: usize = 0;
        while (i < pixels.len) : (i += 3) {
            const v = to_srgb.mulVec(Vec3.init(pixels[i], pixels[i + 1], pixels[i + 2]));
            pixels[i] = @floatCast(v.x);
            pixels[i + 1] = @floatCast(v.y);
            pixels[i + 2] = @floatCast(v.z);
        }
        img.colorspace = .srgb;
    }

    fn writeRgbImage(self: *const Film, allocator: std.mem.Allocator, path: []const u8, splat_scale: Float, half: bool) !void {
        const is_exr = fs.endsWithIgnoreCase(path, ".exr");
        const clamp_half = is_exr and half;
        var img = try self.toImage(allocator, splat_scale, clamp_half);
        defer img.deinit(allocator);
        img.fmt = if (half) .half else .float;
        if (!is_exr) self.convertImageToSrgb(&img);

        if (is_exr) {
            const cs = self.colorspace;
            const xy = [8]f32{
                @floatCast(cs.r.x), @floatCast(cs.r.y),
                @floatCast(cs.g.x), @floatCast(cs.g.y),
                @floatCast(cs.b.x), @floatCast(cs.b.y),
                @floatCast(cs.w.x), @floatCast(cs.w.y),
            };
            try codec.img_exr.writeFileChromaticities(allocator, path, &img, half, &xy);
        } else if (fs.endsWithIgnoreCase(path, ".png")) {
            try codec.img_png.writeFile(allocator, path, &img);
        } else if (fs.endsWithIgnoreCase(path, ".pfm")) {
            try codec.img_pfm.writePfm(allocator, path, &img);
        } else if (fs.endsWithIgnoreCase(path, ".qoi")) {
            try codec.img_pfm.writeQoi(allocator, path, &img);
        } else {
            try codec.writeImage(allocator, path, &img);
        }
    }
};

inline fn clampFp16IfNeeded(v: Float, fp16: bool) Float {
    if (!fp16) return v;
    return if (v > 65504.0) 65504.0 else v;
}

// ---------------- Lightweight OpenEXR 2.0 Multi-Channel ZIP Scanline Writer ----------------

fn mcPushI32(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, v: i32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(i32, &b, v, .little);
    try buf.appendSlice(allocator, &b);
}

fn mcPushU32(buf: *std.ArrayList(u8), allocator: std.mem.Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try buf.appendSlice(allocator, &b);
}

fn mcPushAttr(
    buf: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    name: []const u8,
    attr_type: []const u8,
    val: []const u8,
) !void {
    try buf.appendSlice(allocator, name);
    try buf.append(allocator, 0);
    try buf.appendSlice(allocator, attr_type);
    try buf.append(allocator, 0);
    try mcPushU32(buf, allocator, @intCast(val.len));
    if (val.len > 0) try buf.appendSlice(allocator, val);
}

fn mcDeinterleavePredict(src: []const u8, dst: []u8) void {
    const n = src.len;
    const half = (n + 1) >> 1;
    var even_idx: usize = 0;
    var odd_idx: usize = half;
    for (0..n) |idx| {
        if ((idx & 1) == 0) {
            dst[even_idx] = src[idx];
            even_idx += 1;
        } else {
            dst[odd_idx] = src[idx];
            odd_idx += 1;
        }
    }
    var k: usize = n;
    while (k > 1) : (k -= 1) {
        const d: u32 = (@as(u32, dst[k - 1]) -% @as(u32, dst[k - 2])) +% 128;
        dst[k - 1] = @truncate(d);
    }
}

fn encodeMultichannelExr(
    allocator: std.mem.Allocator,
    film: *const Film,
    ch_names: []const []const u8,
    planes: []const []const Float,
) ![]u8 {
    const w_i32 = film.width;
    const h_i32 = film.height;
    const pixel_bounds = film.pixel_bounds;
    const full_res = film.full_resolution;
    const cs_id = film.colorspace.id;
    const write_half = film.write_fp16;
    const n_ch = ch_names.len;
    const w: usize = @intCast(w_i32);
    const h: usize = @intCast(h_i32);

    // OpenEXR requires channels sorted lexicographically by name.
    const order = try allocator.alloc(usize, n_ch);
    defer allocator.free(order);
    for (0..n_ch) |idx| order[idx] = idx;
    for (1..n_ch) |idx| {
        const key = order[idx];
        var j: usize = idx;
        while (j > 0 and std.mem.order(u8, ch_names[order[j - 1]], ch_names[key]) == .gt) {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = key;
    }

    const pt: i32 = if (write_half) 1 else 2; // HALF=1, FLOAT=2
    const bps: usize = if (write_half) 2 else 4;

    var ob: std.ArrayList(u8) = .empty;
    errdefer ob.deinit(allocator);
    try ob.ensureTotalCapacity(allocator, 4096);

    try mcPushU32(&ob, allocator, 0x01312F76);
    try mcPushU32(&ob, allocator, 2);

    {
        var chlist: std.ArrayList(u8) = .empty;
        defer chlist.deinit(allocator);
        for (0..n_ch) |c| {
            try chlist.appendSlice(allocator, ch_names[order[c]]);
            try chlist.append(allocator, 0);
            try mcPushI32(&chlist, allocator, pt);
            try chlist.appendSlice(allocator, &[_]u8{ 0, 0, 0, 0 });
            try mcPushI32(&chlist, allocator, 1);
            try mcPushI32(&chlist, allocator, 1);
        }
        try chlist.append(allocator, 0);
        try mcPushAttr(&ob, allocator, "channels", "chlist", chlist.items);
    }

    const comp = [1]u8{3}; // ZIP
    try mcPushAttr(&ob, allocator, "compression", "compression", &comp);

    const dw = [4]i32{
        pixel_bounds.pmin.x,
        pixel_bounds.pmin.y,
        pixel_bounds.pmax.x - 1,
        pixel_bounds.pmax.y - 1,
    };
    const disp = [4]i32{ 0, 0, full_res.x - 1, full_res.y - 1 };
    var dw_bytes: [16]u8 = undefined;
    var disp_bytes: [16]u8 = undefined;
    for (0..4) |k| {
        std.mem.writeInt(i32, dw_bytes[k * 4 ..][0..4], dw[k], .little);
        std.mem.writeInt(i32, disp_bytes[k * 4 ..][0..4], disp[k], .little);
    }
    try mcPushAttr(&ob, allocator, "dataWindow", "box2i", &dw_bytes);
    try mcPushAttr(&ob, allocator, "displayWindow", "box2i", &disp_bytes);

    const line_order = [1]u8{0};
    try mcPushAttr(&ob, allocator, "lineOrder", "lineOrder", &line_order);

    var f32_b: [4]u8 = undefined;
    std.mem.writeInt(u32, &f32_b, types.f32ToU32(1.0), .little);
    try mcPushAttr(&ob, allocator, "pixelAspectRatio", "float", &f32_b);

    const swc_b = [8]u8{ 0, 0, 0, 0, 0, 0, 0, 0 };
    try mcPushAttr(&ob, allocator, "screenWindowCenter", "v2f", &swc_b);
    try mcPushAttr(&ob, allocator, "screenWindowWidth", "float", &f32_b);

    if (cs_id != .srgb) {
        const cs = spec.getColorSpace(cs_id);
        const chr = [8]f32{
            @floatCast(cs.r.x), @floatCast(cs.r.y),
            @floatCast(cs.g.x), @floatCast(cs.g.y),
            @floatCast(cs.b.x), @floatCast(cs.b.y),
            @floatCast(cs.w.x), @floatCast(cs.w.y),
        };
        var chr_b: [32]u8 = undefined;
        for (0..8) |k| {
            std.mem.writeInt(u32, chr_b[k * 4 ..][0..4], types.f32ToU32(chr[k]), .little);
        }
        try mcPushAttr(&ob, allocator, "chromaticities", "chromaticities", &chr_b);
    }
    if (film.render_time_sec > 0.0) {
        std.mem.writeInt(u32, &f32_b, types.f32ToU32(@floatCast(film.render_time_sec)), .little);
        try mcPushAttr(&ob, allocator, "renderTimeSeconds", "float", &f32_b);
    }
    if (film.spp > 0) {
        var spp_b: [4]u8 = undefined;
        std.mem.writeInt(i32, &spp_b, film.spp, .little);
        try mcPushAttr(&ob, allocator, "samplesPerPixel", "int", &spp_b);
    }
    try codec.img_exr.appendCameraMetadata(&ob, allocator, &film.camera_metadata);
    if (film.kind == .spectral) {
        try mcPushAttr(&ob, allocator, "spectralLayoutVersion", "string", "1.0");
        try mcPushAttr(&ob, allocator, "emissiveUnits", "string", "W.m^-2.sr^-1");
    }
    try ob.append(allocator, 0); // End header

    const lpb: usize = 16;
    const n_chunks = (h + lpb - 1) / lpb;
    const max_raw = lpb * w * n_ch * bps;

    const McChunk = struct {
        y_coord: i32 = 0,
        payload: []u8 = &.{},
    };
    const McScratch = struct {
        raw_blk: []u8 = &.{},
        tmp_blk: []u8 = &.{},
    };
    const McEncodeCtx = struct {
        allocator: std.mem.Allocator,
        w: usize,
        h: usize,
        n_ch: usize,
        bps: usize,
        max_raw: usize,
        write_half: bool,
        dw_y0: i32,
        order: []const usize,
        planes: []const []const Float,
        chunks: []McChunk,
        scratches: []McScratch,
        had_error: std.atomic.Value(u32) = .init(0),
    };

    const chunks = try allocator.alloc(McChunk, n_chunks);
    @memset(chunks, McChunk{});
    defer {
        for (chunks) |ch| {
            if (ch.payload.len > 0) allocator.free(ch.payload);
        }
        allocator.free(chunks);
    }

    const use_par = thread.getNumThreads() > 1 and n_chunks >= 4;
    const n_slots: usize = if (use_par) thread.maxWorkerSlots() else 1;
    const scratches = try allocator.alloc(McScratch, n_slots);
    @memset(scratches, McScratch{});
    defer {
        for (scratches) |sc| {
            if (sc.raw_blk.len > 0) allocator.free(sc.raw_blk);
            if (sc.tmp_blk.len > 0) allocator.free(sc.tmp_blk);
        }
        allocator.free(scratches);
    }

    var mctx = McEncodeCtx{
        .allocator = allocator,
        .w = w,
        .h = h,
        .n_ch = n_ch,
        .bps = bps,
        .max_raw = max_raw,
        .write_half = write_half,
        .dw_y0 = dw[1],
        .order = order,
        .planes = planes,
        .chunks = chunks,
        .scratches = scratches,
    };

    const mcWorker = struct {
        fn run(ctx: *McEncodeCtx, start: usize, end: usize) void {
            const slot = @min(thread.currentWorkerIndex(), ctx.scratches.len - 1);
            const sc = &ctx.scratches[slot];
            if (sc.raw_blk.len < ctx.max_raw) {
                if (sc.raw_blk.len > 0) ctx.allocator.free(sc.raw_blk);
                sc.raw_blk = ctx.allocator.alloc(u8, ctx.max_raw) catch {
                    sc.raw_blk = &.{};
                    ctx.had_error.store(1, .release);
                    return;
                };
            }
            if (sc.tmp_blk.len < ctx.max_raw) {
                if (sc.tmp_blk.len > 0) ctx.allocator.free(sc.tmp_blk);
                sc.tmp_blk = ctx.allocator.alloc(u8, ctx.max_raw) catch {
                    sc.tmp_blk = &.{};
                    ctx.had_error.store(1, .release);
                    return;
                };
            }
            const raw_blk = sc.raw_blk;
            const tmp_blk = sc.tmp_blk;

            for (start..end) |ci| {
                if (ctx.had_error.load(.monotonic) != 0) break;
                const y0 = ci * 16;
                const bh = @min(@as(usize, 16), ctx.h - y0);
                const raw_sz = bh * ctx.w * ctx.n_ch * ctx.bps;
                var rpos: usize = 0;
                for (0..bh) |ly| {
                    const y = y0 + ly;
                    for (0..ctx.n_ch) |c| {
                        const src = ctx.planes[ctx.order[c]][y * ctx.w .. (y + 1) * ctx.w];
                        if (ctx.write_half) {
                            for (0..ctx.w) |x| {
                                const hv = types.f32ToHalf(@floatCast(src[x]));
                                std.mem.writeInt(u16, raw_blk[rpos..][0..2], hv, .little);
                                rpos += 2;
                            }
                        } else {
                            for (0..ctx.w) |x| {
                                const fv: f32 = @floatCast(src[x]);
                                std.mem.writeInt(u32, raw_blk[rpos..][0..4], types.f32ToU32(fv), .little);
                                rpos += 4;
                            }
                        }
                    }
                }
                mcDeinterleavePredict(raw_blk[0..raw_sz], tmp_blk[0..raw_sz]);
                const zbuf_opt: ?[]u8 = codec.deflate.zlibCompress(ctx.allocator, tmp_blk[0..raw_sz], 6) catch null;
                var payload: []u8 = undefined;
                if (zbuf_opt) |zbuf| {
                    if (zbuf.len < raw_sz) {
                        payload = zbuf;
                    } else {
                        ctx.allocator.free(zbuf);
                        payload = ctx.allocator.dupe(u8, raw_blk[0..raw_sz]) catch {
                            ctx.had_error.store(1, .release);
                            return;
                        };
                    }
                } else {
                    payload = ctx.allocator.dupe(u8, raw_blk[0..raw_sz]) catch {
                        ctx.had_error.store(1, .release);
                        return;
                    };
                }
                ctx.chunks[ci] = .{
                    .y_coord = ctx.dw_y0 + @as(i32, @intCast(y0)),
                    .payload = payload,
                };
            }
        }
    }.run;

    if (use_par) {
        thread.parallelFor(n_chunks, 1, &mctx, mcWorker);
    } else {
        mcWorker(&mctx, 0, n_chunks);
    }
    if (mctx.had_error.load(.acquire) != 0) return error.OutOfMemory;

    var tot_body: usize = 0;
    for (chunks) |ch| tot_body += 8 + ch.payload.len;
    try ob.ensureTotalCapacity(allocator, ob.items.len + n_chunks * 8 + tot_body);

    const tbl_off = ob.items.len;
    try ob.appendNTimes(allocator, 0, n_chunks * 8);

    for (chunks, 0..) |ch, ci| {
        const chunk_off: u64 = @intCast(ob.items.len);
        std.mem.writeInt(u64, ob.items[tbl_off + ci * 8 ..][0..8], chunk_off, .little);
        try mcPushI32(&ob, allocator, ch.y_coord);
        try mcPushI32(&ob, allocator, @intCast(ch.payload.len));
        try ob.appendSlice(allocator, ch.payload);
    }

    return ob.toOwnedSlice(allocator);
}

// ============================================================================
// 4. Cameras (Perspective, Orthographic, Spherical, Realistic)
// ============================================================================

pub const CameraKind = enum(u8) {
    perspective = 0,
    orthographic = 1,
    spherical = 2,
    realistic = 3,
};

pub const SphericalMapping = enum(u8) {
    equirectangular = 0,
    equal_area = 1,
};

pub const CameraSample = struct {
    p_film: Vec2 = .{},
    p_lens: Vec2 = .{},
    time: Float = 0.0,
    filter_weight: Float = 1.0,
};

/// Keep GetCameraSample's dimensions and addition order. Even a one-bit
/// change in p_film can change the ray hash for volume scattering.
pub fn getCameraSample(filter: *const Filter, samp: *sampling.Sampler, pixel: Point2i, disable_pixel_jitter: bool) CameraSample {
    // Preserve sampler dimensions even when sampled values are overridden.
    const filt = filter.sample(samp.getPixel2D());
    const time = samp.get1D();
    const lens = samp.get2D();
    const x: Float = @floatFromInt(pixel.x);
    const y: Float = @floatFromInt(pixel.y);
    return if (disable_pixel_jitter) .{
        .p_film = Vec2.init(x + 0.5, y + 0.5),
        .time = 0.5,
        .p_lens = Vec2.init(0.5, 0.5),
        .filter_weight = 1,
    } else .{
        .p_film = Vec2.init(x + filt.p.x + 0.5, y + filt.p.y + 0.5),
        .time = time,
        .p_lens = lens,
        .filter_weight = filt.weight,
    };
}

pub const CameraWiSample = struct {
    Wi: SampledSpectrum = spec.specZero(),
    wi: Vec3 = .{},
    pdf: Float = 0.0,
    pdf_dir: Float = 0.0,
    p_raster: Vec2 = .{},
    p_lens: Vec3 = .{},
    n_lens: Vec3 = .{},
    time: Float = 0.0,
    medium_id: i32 = -1,
};

pub const CameraPdfWe = struct {
    pdf_pos: Float = 0.0,
    pdf_dir: Float = 0.0,
};

pub const DpDxy = struct {
    dpdx: Vec3 = .{},
    dpdy: Vec3 = .{},
};

pub const LensElement = struct {
    curvature_radius: Float = 0.0, // meters (0 = aperture stop)
    thickness: Float = 0.0, // meters
    eta: Float = 0.0, // IOR on film-side of element (0 or 1 = air)
    aperture_radius: Float = 0.0, // meters
};

const RealisticExitPupilSample = struct {
    p_pupil: Vec3 = .{},
    pdf: Float = 0.0,
    valid: bool = false,
};

pub fn defaultScreenWindow(full_res: Point2i, frame_aspect_ratio: Float) Bounds2 {
    const frame: Float = if (frame_aspect_ratio > 0.0)
        frame_aspect_ratio
    else
        @as(Float, @floatFromInt(full_res.x)) / @as(Float, @floatFromInt(full_res.y));
    if (frame > 1.0) {
        return .{ .pmin = Vec2.init(-frame, -1.0), .pmax = Vec2.init(frame, 1.0) };
    }
    return .{ .pmin = Vec2.init(-1.0, -1.0 / frame), .pmax = Vec2.init(1.0, 1.0 / frame) };
}

/// Parse a RealisticCamera `.dat` lens file (ignoring `#` comments and whitespace).
/// Returns an owned slice of `4 * n_elements` floats: (curvature_radius_mm, thickness_mm, eta, aperture_diam_mm).
pub fn parseLensDat(allocator: std.mem.Allocator, data: []const u8) ![]Float {
    if (std.mem.indexOfScalar(u8, data, 0) != null) return FilmError.InvalidLensData;
    var vals: std.ArrayList(Float) = .empty;
    errdefer vals.deinit(allocator);

    var pos: usize = 0;
    while (pos < data.len) {
        while (pos < data.len and isAsciiWs(data[pos])) pos += 1;
        if (pos >= data.len) break;
        if (data[pos] == '#') {
            while (pos < data.len and data[pos] != '\n') pos += 1;
            continue;
        }
        const tok_start = pos;
        while (pos < data.len and !isAsciiWs(data[pos]) and data[pos] != '#') pos += 1;
        const token = data[tok_start..pos];
        // Skipping a bad field would shift the rest of the lens stack.
        const v = std.fmt.parseFloat(Float, token) catch return FilmError.InvalidLensData;
        if (!m.cfIsfinite(v)) return FilmError.InvalidLensData;
        try vals.append(allocator, v);
    }

    if (vals.items.len == 0 or (vals.items.len % 4) != 0) {
        return FilmError.InvalidLensData;
    }
    return vals.toOwnedSlice(allocator);
}

inline fn isAsciiWs(c: u8) bool {
    return c == ' ' or (c >= '\t' and c <= '\r');
}

const FrontElement = struct {
    z: Float = 0,
    radius: Float = 0,
    aperture: Float = 0,
    height: Float = 0,
    area: Float = 0,

    fn normal(self: FrontElement, p: Vec3) Vec3 {
        if (self.radius == 0) return Vec3.init(0, 0, 1);
        return Vec3.init(p.x / self.radius, p.y / self.radius, 1 + (p.z - self.z) / self.radius).norm();
    }

    fn sample(self: FrontElement, u: Vec2) Vec3 {
        const d = sampling.sampleUniformDiskConcentric(u);
        if (self.radius == 0) return Vec3.init(self.aperture * d.x, self.aperture * d.y, self.z);
        // Area on a spherical cap is uniform in height.
        const s = self.height * d.lenSq();
        const k = m.cfSafeSqrt(self.height * (2 * m.cfFabs(self.radius) - s));
        return Vec3.init(d.x * k, d.y * k, self.z - m.cfCopysign(s, self.radius));
    }
};

pub fn builtinAperture(name: []const u8) bool {
    for ([_][]const u8{ "square", "gaussian", "pentagon", "star" }) |shape|
        if (std.mem.eql(u8, name, shape)) return true;
    return false;
}

fn apertureBuiltin(p: Vec2, gaussian: bool, vertices: []const Vec2) Float {
    if (gaussian) return @max(0, m.cfExp(-p.lenSq()) - m.cfExp(-1));
    if (vertices.len == 0) return if (@abs(p.x) < 0.5 and @abs(p.y) < 0.5) 4 else 0;
    var winding: i32 = 0;
    for (vertices, 0..) |a, i| {
        const b = vertices[(i + 1) % vertices.len];
        const e = (p.x - a.x) * (b.y - a.y) - (p.y - a.y) * (b.x - a.x);
        if (a.y <= p.y) {
            if (b.y > p.y and e > 0) winding += 1;
        } else if (b.y <= p.y and e < 0) winding -= 1;
    }
    return if (winding == 0) 0 else 1;
}

pub const Camera = struct {
    kind: CameraKind = .perspective,
    render_from_camera: AnimatedTransform = .{},
    shutter_open: Float = 0.0,
    shutter_close: Float = 1.0,
    film: ?*const Film = null,
    medium_id: i32 = -1,
    min_pos_diff_x: Vec3 = .{},
    min_pos_diff_y: Vec3 = .{},
    min_dir_diff_x: Vec3 = .{},
    min_dir_diff_y: Vec3 = .{},

    // Projective (Perspective & Orthographic)
    screen_from_camera: Transform = Transform.identity(),
    camera_from_raster: Transform = Transform.identity(),
    raster_from_screen: Transform = Transform.identity(),
    screen_from_raster: Transform = Transform.identity(),
    lens_radius: Float = 0.0,
    focal_distance: Float = 0.0,
    dx_camera: Vec3 = .{},
    dy_camera: Vec3 = .{},
    image_area: Float = 0.0,

    // Spherical
    spherical_mapping: SphericalMapping = .equirectangular,

    // Realistic
    front: FrontElement = .{},
    aperture_mask: []f32 = &.{},
    mask_width: i32 = 0,
    mask_height: i32 = 0,
    mask_radius: Float = 1,
    physical_extent: Bounds2 = Bounds2.empty(),
    elements: []LensElement = &.{},
    exit_pupil_bounds: []Bounds2 = &.{},
    focal_length_approx: Float = 0.0,

    fn m44f(matrix: Mat4) [16]f32 {
        var values: [16]f32 = undefined;
        for (0..4) |r| {
            for (0..4) |c| values[4 * r + c] = @floatCast(matrix.m[r][c]);
        }
        return values;
    }

    pub fn metadata(self: *const Camera, render_from_world: Transform) codec.types.CameraMetadata {
        // The fixed render frame may differ from the camera at shutter open.
        const frame = self.render_from_camera.interpolate(self.shutter_open);
        const view = xf.sceneMatrixProduct(frame.m_inv, render_from_world.m);
        var result: codec.types.CameraMetadata = .{ .world_to_camera = m44f(view) };
        if (self.kind == .perspective or self.kind == .orthographic) {
            const bias: Mat4 = .{ .m = .{
                .{ 0.5, 0, 0, 0.5 },
                .{ 0, 0.5, 0, 0.5 },
                .{ 0, 0, 0.5, 0.5 },
                .{ 0, 0, 0, 1 },
            } };
            const projection = xf.sceneMatrixProduct(bias, self.screen_from_camera.m);
            result.world_to_ndc = m44f(xf.sceneMatrixProduct(projection, view));
        }
        return result;
    }

    fn initBase(
        kind: CameraKind,
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open_in: Float,
        shutter_close_in: Float,
        medium_id: i32,
    ) Camera {
        var sopen = shutter_open_in;
        var sclose = shutter_close_in;
        if (sclose < sopen) {
            const tmp = sopen;
            sopen = sclose;
            sclose = tmp;
        }
        return .{
            .kind = kind,
            .render_from_camera = if (render_from_camera) |rfc| rfc.* else AnimatedTransform.static(Transform.identity()),
            .shutter_open = sopen,
            .shutter_close = sclose,
            .film = film,
            .medium_id = medium_id,
        };
    }

    fn initProjective(
        self: *Camera,
        screen_from_camera: Transform,
        screen_window: Bounds2,
        lens_radius: Float,
        focal_distance: Float,
    ) void {
        const film = self.film.?;
        self.screen_from_camera = screen_from_camera;
        self.lens_radius = lens_radius;
        self.focal_distance = focal_distance;

        const ndc_from_screen = Transform.compose(
            Transform.scale(
                1.0 / (screen_window.pmax.x - screen_window.pmin.x),
                1.0 / (screen_window.pmax.y - screen_window.pmin.y),
                1.0,
            ),
            Transform.translate(Vec3.init(-screen_window.pmin.x, -screen_window.pmax.y, 0.0)),
        );
        const raster_from_ndc = Transform.scale(
            @floatFromInt(film.full_resolution.x),
            -@as(Float, @floatFromInt(film.full_resolution.y)),
            1.0,
        );
        self.raster_from_screen = Transform.compose(raster_from_ndc, ndc_from_screen);
        self.screen_from_raster = self.raster_from_screen.invert();
        self.camera_from_raster = Transform.compose(screen_from_camera.invert(), self.screen_from_raster);
    }

    fn findMinDifferentials(self: *Camera) void {
        const film = self.film orelse return;
        self.min_pos_diff_x = Vec3.splat(types.inf);
        self.min_pos_diff_y = Vec3.splat(types.inf);
        self.min_dir_diff_x = Vec3.splat(types.inf);
        self.min_dir_diff_y = Vec3.splat(types.inf);

        var sample = CameraSample{
            .p_film = Vec2.init(0.0, 0.0),
            .p_lens = Vec2.init(0.5, 0.5),
            .time = 0.5,
            .filter_weight = 1.0,
        };
        var swl = spec.sampleVisibleWavelengths(0.5);

        const n_samples: usize = 512;
        const res_x: Float = @floatFromInt(film.full_resolution.x);
        const res_y: Float = @floatFromInt(film.full_resolution.y);
        for (0..n_samples) |idx| {
            const t = @as(Float, @floatFromInt(idx)) / @as(Float, @floatFromInt(n_samples - 1));
            sample.p_film.x = t * res_x;
            sample.p_film.y = t * res_y;

            var rd: RayDiff = .{};
            if (self.generateRayDifferential(sample, &swl, &rd) <= 0.0 or !rd.has_diffs) continue;

            const dox = self.render_from_camera.applyInvVec(rd.rx_o.sub(rd.ray.o), rd.ray.time);
            if (dox.len() < self.min_pos_diff_x.len()) self.min_pos_diff_x = dox;

            const doy = self.render_from_camera.applyInvVec(rd.ry_o.sub(rd.ray.o), rd.ray.time);
            if (doy.len() < self.min_pos_diff_y.len()) self.min_pos_diff_y = doy;

            const d = rd.ray.d.norm();
            const dx = rd.rx_d.norm();
            const dy = rd.ry_d.norm();
            const f = Frame.fromZ(d);
            const df = f.toLocal(d);
            const dxf = f.toLocal(dx).norm();
            const dyf = f.toLocal(dy).norm();
            const diff_x = dxf.sub(df);
            const diff_y = dyf.sub(df);
            if (diff_x.len() < self.min_dir_diff_x.len()) self.min_dir_diff_x = diff_x;
            if (diff_y.len() < self.min_dir_diff_y.len()) self.min_dir_diff_y = diff_y;
        }

        if (!m.cfIsfinite(self.min_pos_diff_x.x)) self.min_pos_diff_x = Vec3.zero();
        if (!m.cfIsfinite(self.min_pos_diff_y.x)) self.min_pos_diff_y = Vec3.zero();
        if (!m.cfIsfinite(self.min_dir_diff_x.x)) self.min_dir_diff_x = Vec3.zero();
        if (!m.cfIsfinite(self.min_dir_diff_y.x)) self.min_dir_diff_y = Vec3.zero();
    }

    pub fn initPerspective(
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        fov_deg: Float,
        screen_window: Bounds2,
        lens_radius: Float,
        focal_distance: Float,
    ) Camera {
        var cam = initBase(.perspective, render_from_camera, film, shutter_open, shutter_close, medium_id);
        cam.initProjective(Transform.perspective(fov_deg, @as(f32, 1e-2), 1000.0), screen_window, lens_radius, focal_distance);

        const p0 = cam.camera_from_raster.applyPoint(Vec3.zero());
        cam.dx_camera = cam.camera_from_raster.applyPoint(Vec3.init(1.0, 0.0, 0.0)).sub(p0);
        cam.dy_camera = cam.camera_from_raster.applyPoint(Vec3.init(0.0, 1.0, 0.0)).sub(p0);

        const res = film.full_resolution;
        var pmin = cam.camera_from_raster.applyPoint(Vec3.zero());
        var pmax = cam.camera_from_raster.applyPoint(Vec3.init(@floatFromInt(res.x), @floatFromInt(res.y), 0.0));
        pmin = pmin.div(pmin.z);
        pmax = pmax.div(pmax.z);
        cam.image_area = m.cfFabs((pmax.x - pmin.x) * (pmax.y - pmin.y));

        cam.findMinDifferentials();
        return cam;
    }

    pub fn initOrthographic(
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        screen_window: Bounds2,
        lens_radius: Float,
        focal_distance: Float,
    ) Camera {
        var cam = initBase(.orthographic, render_from_camera, film, shutter_open, shutter_close, medium_id);
        cam.initProjective(Transform.orthographic(0.0, 1.0), screen_window, lens_radius, focal_distance);

        cam.dx_camera = cam.camera_from_raster.applyVec(Vec3.init(1.0, 0.0, 0.0));
        cam.dy_camera = cam.camera_from_raster.applyVec(Vec3.init(0.0, 1.0, 0.0));
        const d = screen_window.diagonal();
        cam.image_area = m.cfFabs(d.x * d.y);
        if (lens_radius > 0) {
            cam.findMinDifferentials();
        } else {
            cam.min_pos_diff_x = cam.dx_camera;
            cam.min_pos_diff_y = cam.dy_camera;
        }
        return cam;
    }

    pub fn initSpherical(
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        mapping: SphericalMapping,
    ) Camera {
        var cam = initBase(.spherical, render_from_camera, film, shutter_open, shutter_close, medium_id);
        cam.spherical_mapping = mapping;
        cam.findMinDifferentials();
        return cam;
    }

    pub fn initRealisticFromParams(
        allocator: std.mem.Allocator,
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        lens_params: []const Float,
        focus_distance: Float,
        aperture_diameter_mm: Float,
    ) !Camera {
        return initRealistic(allocator, render_from_camera, film, shutter_open, shutter_close, medium_id, lens_params, focus_distance, aperture_diameter_mm, "");
    }

    fn initRealistic(
        allocator: std.mem.Allocator,
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        lens_params: []const Float,
        focus_distance: Float,
        aperture_diameter_mm: Float,
        aperture: []const u8,
    ) !Camera {
        if (lens_params.len < 4 or (lens_params.len % 4) != 0) {
            return FilmError.InvalidLensData;
        }
        var cam = initBase(.realistic, render_from_camera, film, shutter_open, shutter_close, medium_id);

        const aspect = @as(Float, @floatFromInt(film.full_resolution.y)) / @as(Float, @floatFromInt(film.full_resolution.x));
        const diag = film.diagonal_m;
        const x = m.cfSqrt((diag * diag) / (1.0 + aspect * aspect));
        const y = aspect * x;
        cam.physical_extent = .{
            .pmin = Vec2.init(-0.5 * x, -0.5 * y),
            .pmax = Vec2.init(0.5 * x, 0.5 * y),
        };

        const n_elem = lens_params.len / 4;
        const elements = try allocator.alloc(LensElement, n_elem);
        errdefer allocator.free(elements);

        const req_stop_d: Float = if (aperture_diameter_mm > 0.0) aperture_diameter_mm / 1000 else types.inf;
        for (0..n_elem) |idx| {
            const curv_r = lens_params[4 * idx + 0] / 1000;
            const thick = lens_params[4 * idx + 1] / 1000;
            const eta = lens_params[4 * idx + 2];
            var ap_d = lens_params[4 * idx + 3] / 1000;
            if (curv_r == 0.0 and req_stop_d < ap_d) ap_d = req_stop_d;
            elements[idx] = .{
                .curvature_radius = curv_r,
                .thickness = thick,
                .eta = eta,
                .aperture_radius = 0.5 * ap_d,
            };
        }
        cam.elements = elements;

        if (aperture.len != 0) {
            cam.loadAperture(allocator, aperture) catch |err| {
                std.debug.print("Warning: could not load aperture \"{s}\", using circular stops ({s}).\n", .{ aperture, @errorName(err) });
            };
        }
        errdefer if (cam.aperture_mask.len != 0) allocator.free(cam.aperture_mask);
        if (focus_distance > 0.0) {
            if (!cam.realisticFocusThickLens(focus_distance)) {
                return FilmError.FocusFailed;
            }
        }

        const front = &cam.front;
        front.z = cam.realisticLensFrontZ();
        front.radius = elements[0].curvature_radius;
        front.aperture = elements[0].aperture_radius;
        if (front.radius == 0) {
            front.aperture *= cam.mask_radius;
            front.area = types.pi * types.fsqr(front.aperture);
        } else {
            const r = @abs(front.radius);
            const a = @min(r, front.aperture);
            front.aperture = a;
            front.height = a * a / (r + m.cfSafeSqrt((r - a) * (r + a)));
            front.area = 2 * types.pi * r * front.height;
        }

        const n_bins: usize = 64;
        const pupil_bounds = try allocator.alloc(Bounds2, n_bins);
        errdefer allocator.free(pupil_bounds);

        // All radial bins use the same million points on the rear plane.
        var radius = cam.realisticRearRadius();
        if (elements[n_elem - 1].curvature_radius == 0) radius *= @max(1, cam.mask_radius);
        radius *= 1.5;
        const proj = Bounds2.init(Vec2.init(-radius, -radius), Vec2.init(radius, radius));
        const points = try allocator.alloc(Vec2, 1024 * 1024);
        defer allocator.free(points);
        for (points, 0..) |*p, i|
            p.* = proj.lerp(Vec2.init(sampling.radicalInverse(0, @intCast(i)), sampling.radicalInverse(1, @intCast(i))));
        const ExitPupilCtx = struct {
            cam: *const Camera,
            diag: Float,
            n_bins: usize,
            bounds: []Bounds2,
            points: []const Vec2,
            expand: Float,
        };
        thread.parallelFor(n_bins, 1, ExitPupilCtx{
            .cam = &cam,
            .diag = diag,
            .n_bins = n_bins,
            .bounds = pupil_bounds,
            .points = points,
            .expand = 2 * proj.diagonal().len() / m.cfSqrt(@floatFromInt(points.len)),
        }, struct {
            fn work(ctx: ExitPupilCtx, start: usize, end: usize) void {
                const nbf: Float = @floatFromInt(ctx.n_bins);
                for (start..end) |bin| {
                    const r0 = @as(Float, @floatFromInt(bin)) / nbf * (0.5 * ctx.diag);
                    const r1 = @as(Float, @floatFromInt(bin + 1)) / nbf * (0.5 * ctx.diag);
                    ctx.bounds[bin] = ctx.cam.realisticBoundExitPupil(r0, r1, ctx.points, ctx.expand);
                }
            }
        }.work);

        cam.exit_pupil_bounds = pupil_bounds;
        cam.findMinDifferentials();
        return cam;
    }

    pub fn initRealisticFromFile(
        allocator: std.mem.Allocator,
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        lens_dat_path: []const u8,
        focus_distance: Float,
        aperture_diameter_mm: Float,
    ) !Camera {
        return initRealisticWithAperture(allocator, render_from_camera, film, shutter_open, shutter_close, medium_id, lens_dat_path, focus_distance, aperture_diameter_mm, "");
    }

    pub fn initRealisticWithAperture(
        allocator: std.mem.Allocator,
        render_from_camera: ?*const AnimatedTransform,
        film: *const Film,
        shutter_open: Float,
        shutter_close: Float,
        medium_id: i32,
        lens_dat_path: []const u8,
        focus_distance: Float,
        aperture_diameter_mm: Float,
        aperture: []const u8,
    ) !Camera {
        const data = try fs.readFileAlloc(allocator, lens_dat_path);
        defer allocator.free(data);
        const params = try parseLensDat(allocator, data);
        defer allocator.free(params);
        return initRealistic(
            allocator,
            render_from_camera,
            film,
            shutter_open,
            shutter_close,
            medium_id,
            params,
            focus_distance,
            aperture_diameter_mm,
            aperture,
        );
    }

    pub fn deinit(self: *Camera, allocator: std.mem.Allocator) void {
        if (self.elements.len > 0) allocator.free(self.elements);
        if (self.exit_pupil_bounds.len > 0) allocator.free(self.exit_pupil_bounds);
        if (self.aperture_mask.len > 0) allocator.free(self.aperture_mask);
        self.* = .{};
    }

    pub inline fn sampleTime(self: *const Camera, u: Float) Float {
        return types.flerp(u, self.shutter_open, self.shutter_close);
    }

    // ---------------- RealisticCamera Helpers ----------------

    fn loadAperture(self: *Camera, allocator: std.mem.Allocator, name: []const u8) !void {
        var image = codec.Image{};
        defer image.deinit(allocator);
        var width: usize = 256;
        var height: usize = 256;
        var n: usize = 0;
        var vertices: [10]Vec2 = undefined;
        const gaussian = std.mem.eql(u8, name, "gaussian");
        if (std.mem.eql(u8, name, "pentagon")) {
            const c1 = (@sqrt(@as(f32, 5)) - 1) / 4;
            const c2 = (@sqrt(@as(f32, 5)) + 1) / 4;
            const s1 = @sqrt(10 + 2 * @sqrt(@as(f32, 5))) / 4;
            const s2 = @sqrt(10 - 2 * @sqrt(@as(f32, 5))) / 4;
            n = 5;
            vertices[0] = Vec2.init(0, 1);
            vertices[1] = Vec2.init(s1, c1);
            vertices[2] = Vec2.init(s2, -c2);
            vertices[3] = Vec2.init(-s2, -c2);
            vertices[4] = Vec2.init(-s1, c1);
            for (vertices[0..n]) |*v| v.* = v.scale(@as(f32, 0.8));
        } else if (std.mem.eql(u8, name, "star")) {
            n = 10;
            const inner = m.cfCos(vm.radians(72)) / m.cfCos(vm.radians(36));
            for (0..n) |i| {
                const r: Float = if (i & 1 != 0) 1 else inner;
                const phi = types.pi * @as(Float, @floatFromInt(i)) / 5;
                vertices[n - 1 - i] = Vec2.init(r * m.cfCos(phi), r * m.cfSin(phi));
            }
        } else if (!gaussian and !std.mem.eql(u8, name, "square")) {
            image = try codec.readImage(allocator, name, .auto, 0);
            if (image.pixels_f32 == null or (image.n_channels != 1 and image.n_channels < 3))
                return error.InvalidAperture;
            width = @intCast(image.width);
            height = @intCast(image.height);
        }
        const mask = try allocator.alloc(f32, width * height);
        errdefer allocator.free(mask);
        var sum: Float = 0;
        var max_r2: Float = 0;
        const wf: Float = @floatFromInt(width);
        const hf: Float = @floatFromInt(height);
        for (0..height) |y| {
            const src_y = height - 1 - y;
            for (0..width) |x| {
                const u: Float = @floatFromInt(2 * x + 1);
                const v: Float = @floatFromInt(2 * src_y + 1);
                const value: Float = if (image.pixels_f32) |pixels| blk: {
                    const j = (src_y * width + x) * @as(usize, @intCast(image.n_channels));
                    break :blk if (image.n_channels == 1) pixels[j] else (@as(Float, pixels[j]) + pixels[j + 1] + pixels[j + 2]) / 3;
                } else apertureBuiltin(Vec2.init(-1 + u / wf, -1 + v / hf), gaussian, vertices[0..n]);
                mask[y * width + x] = @floatCast(value);
                sum += mask[y * width + x];
                if (value == 0) continue;
                // Include the bilinear footprint of a nonzero texel under rotation.
                const dx = (@abs(u - wf) + 2) / wf;
                const dy = (@abs(v - hf) + 2) / hf;
                max_r2 = @max(max_r2, dx * dx + dy * dy);
            }
        }
        if (!(sum > 0) or !m.cfIsfinite(sum)) return error.InvalidAperture;
        const scale = (types.pi / 4) / (sum / @as(Float, @floatFromInt(mask.len)));
        for (mask) |*texel| texel.* = @floatCast(texel.* * scale);
        self.aperture_mask = mask;
        self.mask_width = @intCast(width);
        self.mask_height = @intCast(height);
        self.mask_radius = vm.nextFloatUp(m.cfSqrt(max_r2));
    }

    fn apertureTexel(self: *const Camera, x: i32, y: i32) Float {
        if (x < 0 or y < 0 or x >= self.mask_width or y >= self.mask_height) return 0;
        return self.aperture_mask[@intCast(@as(i64, y) * self.mask_width + x)];
    }

    fn realisticStopTransmission(self: *const Camera, p: Vec3, radius: Float) Float {
        if (!(radius > 0) or !(p.x * p.x + p.y * p.y <= types.fsqr(self.mask_radius * radius))) return 0;
        const wf: Float = @floatFromInt(self.mask_width);
        const hf: Float = @floatFromInt(self.mask_height);
        const x = ((p.x / radius + 1) / 2) * wf - 0.5;
        const y = ((p.y / radius + 1) / 2) * hf - 0.5;
        if (!(x > -1 and y > -1 and x < wf and y < hf)) return 0;
        const ix: i32 = @intFromFloat(@floor(x));
        const iy: i32 = @intFromFloat(@floor(y));
        const dx = x - @floor(x);
        const dy = y - @floor(y);
        return (1 - dx) * (1 - dy) * self.apertureTexel(ix, iy) +
            dx * (1 - dy) * self.apertureTexel(ix + 1, iy) +
            (1 - dx) * dy * self.apertureTexel(ix, iy + 1) +
            dx * dy * self.apertureTexel(ix + 1, iy + 1);
    }

    inline fn realisticLensRearZ(self: *const Camera) Float {
        return self.elements[self.elements.len - 1].thickness;
    }

    fn realisticLensFrontZ(self: *const Camera) Float {
        var z: Float = 0.0;
        for (self.elements) |el| z += el.thickness;
        return z;
    }

    inline fn realisticRearRadius(self: *const Camera) Float {
        return self.elements[self.elements.len - 1].aperture_radius;
    }

    fn realisticIntersectSphere(radius: Float, z_center: Float, ray: Ray, t_out: *Float, n_out: *Vec3) bool {
        const o = Vec3.init(ray.o.x, ray.o.y, ray.o.z - z_center);
        const A = ray.d.lenSq();
        const B = 2.0 * Vec3.dot(ray.d, o);
        const C = o.lenSq() - radius * radius;
        const roots = vm.quadratic(A, B, C) orelse return false;

        const use_closer = (ray.d.z > 0.0) != (radius < 0.0);
        const t = if (use_closer) types.fmin(roots.t0, roots.t1) else types.fmax(roots.t0, roots.t1);
        if (t < 0.0) return false;

        var n = o.add(ray.d.scale(t)).norm();
        n = n.faceForward(ray.d.neg());
        t_out.* = t;
        n_out.* = n;
        return true;
    }

    /// Trace a ray in camera space from the film through the lens elements toward the scene.
    /// Returns the aperture transmission, or zero for a rejected ray.
    pub fn realisticTraceFromFilm(self: *const Camera, r_cam: Ray, r_out: ?*Ray) Float {
        return self.traceFromFilm(r_cam, r_out, false);
    }

    fn traceFromFilm(self: *const Camera, r_cam: Ray, r_out: ?*Ray, bound_pupil: bool) Float {
        var weight: Float = 1;
        var element_z: Float = 0.0;
        var r_lens = Ray.init(
            Vec3.init(r_cam.o.x, r_cam.o.y, -r_cam.o.z),
            Vec3.init(r_cam.d.x, r_cam.d.y, -r_cam.d.z),
            r_cam.time,
            r_cam.medium_id,
        );

        var idx: usize = self.elements.len;
        while (idx > 0) {
            idx -= 1;
            const el = self.elements[idx];
            element_z -= el.thickness;

            var t: Float = 0.0;
            var n = Vec3.init(0.0, 0.0, 1.0);
            const is_stop = (el.curvature_radius == 0.0);
            if (is_stop) {
                if (r_lens.d.z == 0.0) return 0.0;
                t = (element_z - r_lens.o.z) / r_lens.d.z;
                if (t < 0.0) return 0.0;
            } else {
                const z_center = element_z + el.curvature_radius;
                if (!realisticIntersectSphere(el.curvature_radius, z_center, r_lens, &t, &n)) return 0.0;
            }

            const p_hit = r_lens.at(t);
            if (is_stop and self.aperture_mask.len != 0 and !bound_pupil) {
                weight *= self.realisticStopTransmission(p_hit, el.aperture_radius);
                if (weight == 0) return 0;
            } else {
                var radius = el.aperture_radius;
                if (is_stop and bound_pupil) radius *= self.mask_radius;
                if (p_hit.x * p_hit.x + p_hit.y * p_hit.y > radius * radius) return 0;
            }
            r_lens.o = p_hit;

            if (!is_stop) {
                const eta_i: Float = if (el.eta != 0.0) el.eta else 1.0;
                const eta_t: Float = if (idx > 0 and self.elements[idx - 1].eta != 0.0)
                    self.elements[idx - 1].eta
                else
                    1.0;
                var wt: Vec3 = undefined;
                if (!bxdf.refract(r_lens.d.neg().norm(), n, eta_t / eta_i, null, &wt)) return 0.0;
                r_lens.d = wt;
            }
        }

        if (r_out) |out| {
            out.* = Ray.init(
                Vec3.init(r_lens.o.x, r_lens.o.y, -r_lens.o.z),
                Vec3.init(r_lens.d.x, r_lens.d.y, -r_lens.d.z),
                r_lens.time,
                r_lens.medium_id,
            );
        }
        return weight;
    }

    /// Trace a ray in camera space from the scene through the lens elements toward the film.
    /// Returns 1.0 on transmission, 0.0 if vignetted or totally internally reflected.
    pub fn realisticTraceFromScene(self: *const Camera, r_cam: Ray, r_out: ?*Ray) Float {
        return self.traceFromScene(r_cam, r_out, null);
    }

    fn traceFromScene(self: *const Camera, r_cam: Ray, r_out: ?*Ray, front_normal: ?Vec3) Float {
        var weight: Float = 1;
        var element_z = -self.realisticLensFrontZ();
        var r_lens = if (front_normal == null) Transform.scale(1, 1, -1).applyRay(r_cam) else Ray.init(
            Vec3.init(r_cam.o.x, r_cam.o.y, -r_cam.o.z),
            Vec3.init(r_cam.d.x, r_cam.d.y, -r_cam.d.z),
            r_cam.time,
            r_cam.medium_id,
        );

        for (self.elements, 0..) |el, idx| {
            var t: Float = 0.0;
            var n = Vec3.init(0.0, 0.0, 1.0);
            const is_stop = (el.curvature_radius == 0.0);
            if (idx == 0 and front_normal != null) {
                // The reverse connection already lies on the front surface.
                const normal = front_normal.?;
                n = Vec3.init(normal.x, normal.y, -normal.z);
            } else if (is_stop) {
                if (r_lens.d.z == 0.0) return 0.0;
                t = (element_z - r_lens.o.z) / r_lens.d.z;
                if (t < 0.0) return 0.0;
            } else {
                const z_center = element_z + el.curvature_radius;
                if (!realisticIntersectSphere(el.curvature_radius, z_center, r_lens, &t, &n)) return 0.0;
            }

            const p_hit = r_lens.at(t);
            if (is_stop and self.aperture_mask.len != 0 and front_normal != null) {
                weight *= self.realisticStopTransmission(p_hit, el.aperture_radius);
                if (weight == 0) return 0;
            } else if (p_hit.x * p_hit.x + p_hit.y * p_hit.y > types.fsqr(el.aperture_radius)) return 0.0;
            r_lens.o = p_hit;

            if (!is_stop) {
                const eta_i: Float = if (idx == 0 or self.elements[idx - 1].eta == 0.0)
                    1.0
                else
                    self.elements[idx - 1].eta;
                const eta_t: Float = if (el.eta != 0.0) el.eta else 1.0;
                var wt: Vec3 = undefined;
                if (!bxdf.refract(r_lens.d.neg().norm(), n, eta_t / eta_i, null, &wt)) return 0.0;
                r_lens.d = wt;
            }
            element_z += el.thickness;
        }

        if (r_out) |out| {
            out.* = Ray.init(
                Vec3.init(r_lens.o.x, r_lens.o.y, -r_lens.o.z),
                Vec3.init(r_lens.d.x, r_lens.d.y, -r_lens.d.z),
                r_lens.time,
                r_lens.medium_id,
            );
        }
        return weight;
    }

    fn realisticCardinalPoints(r_in: Ray, r_out: Ray) struct { pz: Float, fz: Float } {
        const tf = -r_out.o.x / r_out.d.x;
        const fz = -r_out.at(tf).z;
        const tp = (r_in.o.x - r_out.o.x) / r_out.d.x;
        const pz = -r_out.at(tp).z;
        return .{ .pz = pz, .fz = fz };
    }

    fn realisticFocusThickLens(self: *Camera, focus_distance: Float) bool {
        const film = self.film.?;
        const x = @as(f32, 0.001) * film.diagonal_m;
        var r_scene = Ray.init(
            Vec3.init(x, 0.0, self.realisticLensFrontZ() + 1.0),
            Vec3.init(0.0, 0.0, -1.0),
            0.0,
            -1,
        );
        var r_film: Ray = .{};
        if (self.realisticTraceFromScene(r_scene, &r_film) == 0.0) return false;
        const c0 = realisticCardinalPoints(r_scene, r_film);

        r_film = Ray.init(
            Vec3.init(x, 0.0, self.realisticLensRearZ() - 1.0),
            Vec3.init(0.0, 0.0, 1.0),
            0.0,
            -1,
        );
        if (self.realisticTraceFromFilm(r_film, &r_scene) == 0.0) return false;
        const c1 = realisticCardinalPoints(r_film, r_scene);

        const f = c0.fz - c0.pz;
        self.focal_length_approx = f;
        const z = -focus_distance;
        const c = (c1.pz - z - c0.pz) * (c1.pz - z - 4.0 * f - c0.pz);
        if (!(c > 0.0)) return false;
        const delta = 0.5 * (c1.pz - z + c0.pz - m.cfSqrt(c));
        self.elements[self.elements.len - 1].thickness += delta;
        return true;
    }

    fn realisticBoundExitPupil(self: *const Camera, film_x0: Float, film_x1: Float, points: []const Vec2, expand: Float) Bounds2 {
        var pupil = Bounds2.empty();
        const rear_z = self.realisticLensRearZ();
        const nsf: Float = @floatFromInt(points.len);
        for (points, 0..) |p_rear2, idx| {
            if (inside(p_rear2, pupil)) continue;
            const p_film = Vec3.init(
                types.flerp((@as(Float, @floatFromInt(idx)) + 0.5) / nsf, film_x0, film_x1),
                0.0,
                0.0,
            );
            const p_rear = Vec3.init(p_rear2.x, p_rear2.y, rear_z);
            const r = Ray.init(p_film, p_rear.sub(p_film), 0.0, -1);
            if (self.traceFromFilm(r, null, true) > 0.0) {
                pupil.pmin = Vec2.min(pupil.pmin, p_rear2);
                pupil.pmax = Vec2.max(pupil.pmax, p_rear2);
            }
        }

        if (pupil.pmin.x > pupil.pmax.x or pupil.pmin.y > pupil.pmax.y) return pupil;

        pupil.pmin.x -= expand;
        pupil.pmin.y -= expand;
        pupil.pmax.x += expand;
        pupil.pmax.y += expand;
        return pupil;
    }

    fn realisticExitPupilBounds(self: *const Camera, r_film: Float) Bounds2 {
        const n = self.exit_pupil_bounds.len;
        if (n == 0 or !(r_film >= 0)) return .{};
        const nf: Float = @floatFromInt(n);
        const index = @min(nf, r_film / (self.film.?.diagonal_m / 2) * nf);
        const i = @min(n - 1, @as(usize, @intFromFloat(index)));
        const b = self.exit_pupil_bounds[i];
        // Blend only the outer 1/16 of each radial bin toward its neighbor.
        const width = 0.0625;
        const f = index - @as(Float, @floatFromInt(i));
        if (f >= width and f <= 1 - width) return b;
        if ((f < width and i == 0) or (f >= width and i + 1 == n) or b.area() == 0) return b;
        const neighbor = self.exit_pupil_bounds[if (f < width) i - 1 else i + 1];
        if (neighbor.area() == 0) return b;
        const x = @min(f, 1 - f) / width;
        const t = x * x * (3 - 2 * x);
        const lo = Vec2.lerp(t, Vec2.min(b.pmin, neighbor.pmin), b.pmin);
        const hi = Vec2.lerp(t, Vec2.max(b.pmax, neighbor.pmax), b.pmax);
        return .{ .pmin = Vec2.min(b.pmin, lo), .pmax = Vec2.max(b.pmax, hi) };
    }

    fn realisticSampleExitPupil(self: *const Camera, p_film: Vec2, u_lens: Vec2) RealisticExitPupilSample {
        const r_film = p_film.len();
        const pb = self.realisticExitPupilBounds(r_film);
        const area = pb.area();
        if (!(area > 0.0)) return .{};

        const p_lens = pb.lerp(u_lens);
        const sin_t: Float = if (r_film != 0.0) (p_film.y / r_film) else 0.0;
        const cos_t: Float = if (r_film != 0.0) (p_film.x / r_film) else 1.0;
        return .{
            .p_pupil = Vec3.init(
                cos_t * p_lens.x - sin_t * p_lens.y,
                sin_t * p_lens.x + cos_t * p_lens.y,
                self.realisticLensRearZ(),
            ),
            .pdf = 1.0 / area,
            .valid = true,
        };
    }

    // ---------------- Ray Generation & Differentials ----------------

    fn realisticDirectionPdf(self: *const Camera, cos_scene: Float, cos_film: Float, pupil_pdf: Float) Float {
        // Conserve etendue through the lens, then factor out the front area.
        const joint = types.fsqr(self.realisticLensRearZ()) * cos_scene * pupil_pdf /
            (self.physical_extent.area() * types.fsqr(types.fsqr(cos_film)));
        return joint * self.front.area;
    }

    /// Generate a camera ray in render space. Returns ray weight (> 0 on success, 0 if vignetted/invalid).
    pub fn generateRay(self: *const Camera, sample: CameraSample, swl: ?*SampledWavelengths, out_ray: *Ray) Float {
        _ = swl;
        return self.generateRayPdf(sample, out_ray, null);
    }

    fn generateRayPdf(self: *const Camera, sample: CameraSample, out_ray: *Ray, pdf_dir: ?*Float) Float {
        const film = self.film orelse return 0.0;
        const time = self.sampleTime(sample.time);

        switch (self.kind) {
            .perspective => {
                const p_cam = self.camera_from_raster.applyPoint(Vec3.init(sample.p_film.x, sample.p_film.y, 0.0));
                var r = Ray.init(Vec3.zero(), p_cam.norm(), time, self.medium_id);
                if (self.lens_radius > 0.0) {
                    const p_lens = sampling.sampleUniformDiskConcentric(sample.p_lens).scale(self.lens_radius);
                    const ft = self.focal_distance / r.d.z;
                    const p_focus = r.at(ft);
                    r.o = Vec3.init(p_lens.x, p_lens.y, 0.0);
                    r.d = p_focus.sub(r.o).norm();
                }
                out_ray.* = self.render_from_camera.applyRay(r);
                return 1.0;
            },
            .orthographic => {
                const p_cam = self.camera_from_raster.applyPoint(Vec3.init(sample.p_film.x, sample.p_film.y, 0.0));
                var r = Ray.init(p_cam, Vec3.init(0.0, 0.0, 1.0), time, self.medium_id);
                if (self.lens_radius > 0.0) {
                    const p_lens = sampling.sampleUniformDiskConcentric(sample.p_lens).scale(self.lens_radius);
                    const ft = self.focal_distance / r.d.z;
                    const p_focus = r.at(ft);
                    r.o = Vec3.init(p_lens.x, p_lens.y, 0.0);
                    r.d = p_focus.sub(r.o).norm();
                }
                out_ray.* = self.render_from_camera.applyRay(r);
                return 1.0;
            },
            .spherical => {
                var uv = Vec2.init(
                    sample.p_film.x / @as(Float, @floatFromInt(film.full_resolution.x)),
                    sample.p_film.y / @as(Float, @floatFromInt(film.full_resolution.y)),
                );
                var dir: Vec3 = undefined;
                if (self.spherical_mapping == .equirectangular) {
                    const theta = types.pi * uv.y;
                    const phi = 2.0 * types.pi * uv.x;
                    const sc = m.cfSincos(theta);
                    dir = vm.sphericalDirection(sc.s, sc.c, phi);
                } else {
                    if (uv.x < -1 or uv.x > 2) uv.x -= 2 * @floor(uv.x / 2);
                    if (uv.y < -1 or uv.y > 2) uv.y -= 2 * @floor(uv.y / 2);
                    uv = vm.wrapEqualAreaSquare(uv);
                    dir = vm.equalAreaSquareToSphere(uv);
                }
                // Match pbrt-v4 SphericalCamera: swap y and z
                const tmp = dir.y;
                dir.y = dir.z;
                dir.z = tmp;
                const r = Ray.init(Vec3.zero(), dir, time, self.medium_id);
                out_ray.* = self.render_from_camera.applyRay(r);
                return 1.0;
            },
            .realistic => {
                const s = Vec2.init(
                    sample.p_film.x / @as(Float, @floatFromInt(film.full_resolution.x)),
                    sample.p_film.y / @as(Float, @floatFromInt(film.full_resolution.y)),
                );
                const p_film2 = self.physical_extent.lerp(s);
                const p_film = Vec3.init(-p_film2.x, p_film2.y, 0.0);

                const eps = self.realisticSampleExitPupil(Vec2.init(p_film.x, p_film.y), sample.p_lens);
                if (!eps.valid) return 0.0;

                const r_film = Ray.init(p_film, eps.p_pupil.sub(p_film), time, self.medium_id);
                var r_cam: Ray = .{};
                const tr_w = self.realisticTraceFromFilm(r_film, &r_cam);
                if (tr_w == 0.0) return 0.0;

                const cos_theta = r_film.d.norm().z;
                if (pdf_dir) |pdf| {
                    // Cache before a transform can move an edge ray outside a stop.
                    const cos_scene = Vec3.dotNormal(r_cam.d.norm(), self.front.normal(r_cam.o));
                    pdf.* = self.realisticDirectionPdf(cos_scene, cos_theta, eps.pdf);
                }
                r_cam.time = time;
                r_cam.medium_id = self.medium_id;
                var r_ren = self.render_from_camera.applyRay(r_cam);
                r_ren.d = r_ren.d.norm();
                out_ray.* = r_ren;

                return tr_w * (types.fsqr(types.fsqr(cos_theta)) / (eps.pdf * types.fsqr(self.realisticLensRearZ())));
            },
        }
    }

    /// Generate a camera ray with differentials in render space. Returns ray weight (> 0 on success).
    pub fn generateRayDifferential(
        self: *const Camera,
        sample: CameraSample,
        swl: ?*SampledWavelengths,
        out_rd: *RayDiff,
    ) Float {
        return self.generateRayDifferentialPdf(sample, swl, out_rd, null);
    }

    pub fn generateRayDifferentialPdf(
        self: *const Camera,
        sample: CameraSample,
        swl: ?*SampledWavelengths,
        out_rd: *RayDiff,
        pdf_dir: ?*Float,
    ) Float {
        if (pdf_dir) |pdf| pdf.* = 0;
        if (self.film == null) return 0.0;
        const time = self.sampleTime(sample.time);

        if (self.kind == .perspective) {
            const p_cam = self.camera_from_raster.applyPoint(Vec3.init(sample.p_film.x, sample.p_film.y, 0.0));
            var rd = RayDiff{
                .ray = Ray.init(Vec3.zero(), p_cam.norm(), time, self.medium_id),
                .has_diffs = true,
            };
            if (self.lens_radius > 0.0) {
                const p_lens = sampling.sampleUniformDiskConcentric(sample.p_lens).scale(self.lens_radius);
                const ft = self.focal_distance / rd.ray.d.z;
                const p_focus = rd.ray.at(ft);
                rd.ray.o = Vec3.init(p_lens.x, p_lens.y, 0.0);
                rd.ray.d = p_focus.sub(rd.ray.o).norm();

                const dx = p_cam.add(self.dx_camera).norm();
                const pf_x = dx.scale(self.focal_distance / dx.z);
                rd.rx_o = Vec3.init(p_lens.x, p_lens.y, 0.0);
                rd.rx_d = pf_x.sub(rd.rx_o).norm();

                const dy = p_cam.add(self.dy_camera).norm();
                const pf_y = dy.scale(self.focal_distance / dy.z);
                rd.ry_o = Vec3.init(p_lens.x, p_lens.y, 0.0);
                rd.ry_d = pf_y.sub(rd.ry_o).norm();
            } else {
                rd.rx_o = rd.ray.o;
                rd.ry_o = rd.ray.o;
                rd.rx_d = p_cam.add(self.dx_camera).norm();
                rd.ry_d = p_cam.add(self.dy_camera).norm();
            }
            out_rd.* = self.render_from_camera.applyRayDiff(rd);
            return 1.0;
        }

        if (self.kind == .orthographic) {
            const p_cam = self.camera_from_raster.applyPoint(Vec3.init(sample.p_film.x, sample.p_film.y, 0.0));
            var rd = RayDiff{
                .ray = Ray.init(p_cam, Vec3.init(0.0, 0.0, 1.0), time, self.medium_id),
                .has_diffs = true,
            };
            if (self.lens_radius > 0.0) {
                const p_lens = sampling.sampleUniformDiskConcentric(sample.p_lens).scale(self.lens_radius);
                const ft = self.focal_distance / rd.ray.d.z;
                const p_focus = rd.ray.at(ft);
                rd.ray.o = Vec3.init(p_lens.x, p_lens.y, 0.0);
                rd.ray.d = p_focus.sub(rd.ray.o).norm();

                rd.rx_o = rd.ray.o;
                rd.ry_o = rd.ray.o;
                rd.rx_d = p_focus.add(self.dx_camera).sub(rd.ray.o).norm();
                rd.ry_d = p_focus.add(self.dy_camera).sub(rd.ray.o).norm();
            } else {
                rd.rx_o = rd.ray.o.add(self.dx_camera);
                rd.ry_o = rd.ray.o.add(self.dy_camera);
                rd.rx_d = rd.ray.d;
                rd.ry_d = rd.ray.d;
            }
            out_rd.* = self.render_from_camera.applyRayDiff(rd);
            return 1.0;
        }

        // Generic finite-difference ray differential (Spherical & Realistic, exact pbrt-v4)
        var base_ray: Ray = .{};
        const w = self.generateRayPdf(sample, &base_ray, pdf_dir);
        if (w <= 0.0) return 0.0;

        var rd = RayDiff{ .ray = base_ray, .has_diffs = false };
        var got_x = false;
        var got_y = false;
        const eps_list = [2]Float{ @as(f32, 0.05), @as(f32, -0.05) };

        for (eps_list) |eps| {
            var sh = sample;
            sh.p_film.x += eps;
            var rx: Ray = .{};
            if (self.generateRay(sh, swl, &rx) > 0.0) {
                rd.rx_o = base_ray.o.add(rx.o.sub(base_ray.o).div(eps));
                rd.rx_d = base_ray.d.add(rx.d.sub(base_ray.d).div(eps));
                got_x = true;
                break;
            }
        }
        for (eps_list) |eps| {
            var sh = sample;
            sh.p_film.y += eps;
            var ry: Ray = .{};
            if (self.generateRay(sh, swl, &ry) > 0.0) {
                rd.ry_o = base_ray.o.add(ry.o.sub(base_ray.o).div(eps));
                rd.ry_d = base_ray.d.add(ry.d.sub(base_ray.d).div(eps));
                got_y = true;
                break;
            }
        }
        rd.has_diffs = got_x and got_y;
        out_rd.* = rd;
        return w;
    }

    // ---------------- We / PDF_We / SampleWi (for BDPT / LightPath / MLT) ----------------

    const Evaluation = struct {
        importance: Float = 0,
        pdf: CameraPdfWe = .{},
        raster: Vec2 = .{},
    };

    fn inside(p: Vec2, b: Bounds2) bool {
        return p.x >= b.pmin.x and p.x <= b.pmax.x and p.y >= b.pmin.y and p.y <= b.pmax.y;
    }

    fn originTolerance(ray: Ray) Float {
        return vm.gamma(32) * @max(1, ray.o.abs().maxComp());
    }

    fn normalizeDirection(v: Vec3) Vec3 {
        const len2 = v.lenSq();
        if (len2 < std.math.floatMin(Float) or !m.cfIsfinite(len2)) {
            const s = v.abs().maxComp();
            if (s == 0) return v;
            return v.div(s).norm();
        }
        return v.norm();
    }

    fn lensArea(self: *const Camera) Float {
        return if (self.lens_radius != 0) types.pi * types.fsqr(self.lens_radius) else 1;
    }

    fn projectiveEval(self: *const Camera, ray: Ray) Evaluation {
        const to_render = self.render_from_camera.interpolate(ray.time);
        var p: Vec3 = undefined;
        var pos: Float = undefined;
        var dir: Float = undefined;
        var importance: Float = undefined;
        if (self.kind == .perspective) {
            // A cone through one film corner can miss valid off-axis rays.
            const c = Vec3.dot(ray.d, to_render.applyVec(Vec3.init(0, 0, 1)));
            if (!(c > 0)) return .{};
            const t = (if (self.lens_radius > 0) self.focal_distance else 1) / c;
            if (!m.cfIsfinite(t)) return .{};
            p = to_render.applyInvPoint(ray.at(t));
            const lens_area = self.lensArea();
            pos = 1 / lens_area;
            dir = 1 / (self.image_area * (c * c * c));
            importance = 1 / (self.image_area * lens_area * types.fsqr(c * c));
        } else {
            // Orthographic, spherical and realistic EvaluateRay apply the
            // inverse matrix as a forward transform, unlike applyInvPoint.
            const o = Transform.matApplyPoint(&to_render.m_inv, ray.o);
            const d = normalizeDirection(to_render.applyInvVec(ray.d));
            const tolerance = originTolerance(ray);
            if (@abs(o.z) > tolerance or !(self.image_area > 0)) return .{};
            if (self.lens_radius <= 0) {
                if (!(d.z > 0) or @abs(d.x) > vm.gamma(32) or @abs(d.y) > vm.gamma(32)) return .{};
                p = o;
                dir = 1;
                pos = 1 / self.image_area;
                importance = pos;
            } else {
                if (!(d.z * self.focal_distance > 0) or
                    o.x * o.x + o.y * o.y > types.fsqr(self.lens_radius + tolerance)) return .{};
                const t = (self.focal_distance - o.z) / d.z;
                if (!m.cfIsfinite(t)) return .{};
                p = o.add(d.scale(t));
                const c = @abs(d.z);
                pos = 1 / self.lensArea();
                dir = types.fsqr(self.focal_distance / c) / (self.image_area * c);
                importance = pos * dir / c;
            }
        }
        const q = self.camera_from_raster.applyInvPoint(p);
        const raster = Vec2.init(q.x, q.y);
        if (!inside(raster, self.film.?.sampleBounds()) or !(importance > 0 and dir > 0) or
            !m.cfIsfinite(importance) or !m.cfIsfinite(dir)) return .{ .raster = raster };
        return .{ .importance = importance, .pdf = .{ .pdf_pos = pos, .pdf_dir = dir }, .raster = raster };
    }

    // Select one raster preimage for a splat. All preimages contribute
    // the same Jacobian to the marginal directional density.
    fn sphericalRaster(self: *const Camera, p: Vec2, u: Float, raster: *Vec2) Float {
        const film = self.film.?;
        const w: Float = @floatFromInt(film.full_resolution.x);
        const h: Float = @floatFromInt(film.full_resolution.y);
        const bounds = film.sampleBounds();
        const dx = @max(-bounds.pmin.x, bounds.pmax.x - w);
        const dy = @max(-bounds.pmin.y, bounds.pmax.y - h);
        if (inside(p, bounds) and (dx <= 0 or (p.x > dx and p.x < w - dx)) and
            (dy <= 0 or (p.y > dy and p.y < h - dy)))
        {
            raster.* = p;
            return 1;
        }

        var origins: [4]Vec2 = undefined;
        origins[0] = p;
        const yp = 2 * h;
        var xp: Float = undefined;
        var n: usize = undefined;
        if (self.spherical_mapping == .equirectangular) {
            origins[1] = Vec2.init(p.x + w / 2, -p.y);
            n = 2;
            xp = w;
        } else {
            origins[1] = Vec2.init(-p.x, h - p.y);
            origins[2] = Vec2.init(w - p.x, -p.y);
            origins[3] = Vec2.init(p.x + w, p.y + h);
            n = 4;
            xp = 2 * w;
        }
        var count: [4]Float = undefined;
        var nx: [4]Float = undefined;
        var total: Float = 0;
        for (origins[0..n], 0..) |*q, i| {
            q.x += xp * @ceil((bounds.pmin.x - q.x) / xp);
            q.y += yp * @ceil((bounds.pmin.y - q.y) / yp);
            nx[i] = @floor((bounds.pmax.x - q.x) / xp) + 1;
            const ny = @floor((bounds.pmax.y - q.y) / yp) + 1;
            count[i] = nx[i] * ny;
            for (origins[0..i]) |old| {
                if (old.x == q.x and old.y == q.y) count[i] = 0;
            }
            total += count[i];
        }
        if (!(total > 0) or !m.cfIsfinite(total)) return 0;
        var index = @min(@floor(u * total), total - 1);
        for (origins[0..n], 0..) |origin, i| {
            if (index < count[i]) {
                const y = @floor(index / nx[i]);
                const x = index - y * nx[i];
                raster.* = origin.add(Vec2.init(x * xp, y * yp));
                return total;
            }
            index -= count[i];
        }
        return 0;
    }

    fn sphericalEval(self: *const Camera, ray: Ray, sample_u: Float) Evaluation {
        const to_render = self.render_from_camera.interpolate(ray.time);
        if (Transform.matApplyPoint(&to_render.m_inv, ray.o).abs().maxComp() > originTolerance(ray)) return .{};
        const w = normalizeDirection(to_render.applyInvVec(ray.d));
        const d = Vec3.init(w.x, w.z, w.y);
        if (d.lenSq() == 0) return .{};
        const x = @abs(d.x);
        const y = @abs(d.y);
        const hi = @max(x, y);
        const lo = @min(x, y);
        const st = if (hi == 0) 0 else hi * m.cfSqrt(1 + types.fsqr(lo / hi));
        var uv: Vec2 = undefined;
        var pdf: Float = undefined;
        if (self.spherical_mapping == .equirectangular) {
            if (st == 0) return .{};
            uv = Vec2.init(vm.sphericalPhi(d) / (2 * types.pi), m.cfAtan2(st, d.z) / types.pi);
            pdf = 1 / (2 * types.fsqr(types.pi) * st);
        } else {
            // Stable near the poles, where 1 - abs(z) can round to zero.
            const r = @min(1, st / m.cfSqrt(1 + @abs(d.z)));
            var v = if (r == 0) 0 else r * (2 / types.pi) * m.cfAtan2(y, x);
            var u = r - v;
            if (d.z < 0) {
                const old_u = u;
                u = 1 - v;
                v = 1 - old_u;
            }
            uv = Vec2.init((1 + m.cfCopysign(u, d.x)) / 2, (1 + m.cfCopysign(v, d.y)) / 2);
            pdf = types.inv_4pi;
        }
        const res = self.film.?.full_resolution;
        var raster = Vec2.init(uv.x * @as(Float, @floatFromInt(res.x)), uv.y * @as(Float, @floatFromInt(res.y)));
        pdf *= self.sphericalRaster(raster, sample_u, &raster);
        if (!(pdf > 0) or !m.cfIsfinite(pdf)) return .{ .raster = raster };
        return .{ .importance = pdf, .pdf = .{ .pdf_pos = 1, .pdf_dir = pdf }, .raster = raster };
    }

    fn realisticFrontEval(self: *const Camera, p: Vec3, w: Vec3, time: Float) Evaluation {
        const n = self.front.normal(p);
        const cos_scene = Vec3.dotNormal(w, n);
        if (!(cos_scene > 0)) return .{};
        var rear: Ray = undefined;
        const incoming = Ray.init(p, w.neg(), time, self.medium_id);
        const tr = self.traceFromScene(incoming, &rear, n);
        if (!(tr > 0 and rear.d.z < 0)) return .{};
        const t_film = -rear.o.z / rear.d.z;
        if (!(t_film > 0) or !m.cfIsfinite(t_film)) return .{};
        const pf = rear.at(t_film);
        const uv = self.physical_extent.offset(Vec2.init(-pf.x, pf.y));
        const res = self.film.?.full_resolution;
        const raster = Vec2.init(uv.x * @as(Float, @floatFromInt(res.x)), uv.y * @as(Float, @floatFromInt(res.y)));
        if (!inside(raster, self.film.?.sampleBounds())) return .{ .raster = raster };

        const r = m.cfSqrt(pf.x * pf.x + pf.y * pf.y);
        const pupil = self.realisticExitPupilBounds(r);
        const area = pupil.area();
        if (!(area > 0)) return .{ .raster = raster };
        const pr = rear.at((self.realisticLensRearZ() - rear.o.z) / rear.d.z);
        const c = if (r == 0) 1 else pf.x / r;
        const s = if (r == 0) 0 else pf.y / r;
        if (!inside(Vec2.init(c * pr.x + s * pr.y, -s * pr.x + c * pr.y), pupil)) return .{ .raster = raster };
        const dir = self.realisticDirectionPdf(cos_scene, -rear.d.norm().z, 1 / area);
        if (!(dir > 0) or !m.cfIsfinite(dir)) return .{ .raster = raster };
        return .{
            .importance = tr / self.physical_extent.area(),
            .pdf = .{ .pdf_pos = 1 / self.front.area, .pdf_dir = dir },
            .raster = raster,
        };
    }

    fn evaluateRay(self: *const Camera, ray: Ray, sample_u: Float) Evaluation {
        if (self.film == null) return .{};
        if (self.kind == .spherical) return self.sphericalEval(ray, sample_u);
        if (self.kind != .realistic) return self.projectiveEval(ray);
        const front = self.front;
        if (!(front.area > 0)) return .{};
        const to_render = self.render_from_camera.interpolate(ray.time);
        var p = Transform.matApplyPoint(&to_render.m_inv, ray.o);
        const w = normalizeDirection(to_render.applyInvVec(ray.d));
        const tolerance = originTolerance(ray);
        if (p.x * p.x + p.y * p.y > types.fsqr(front.aperture + tolerance)) return .{};
        if (front.radius == 0) {
            if (@abs(p.z - front.z) > tolerance) return .{};
            p.z = front.z;
        } else {
            const r = @abs(front.radius);
            const op = Vec3.init(p.x, p.y, (p.z - front.z) + front.radius);
            const length = op.len();
            if (!(length > 0) or @abs(length - r) > tolerance or op.z * front.radius < 0) return .{};
            p = p.add(op.scale((r - length) / length));
        }
        return self.realisticFrontEval(p, w, ray.time);
    }

    pub fn we(self: *const Camera, ray: Ray, out_p_raster: ?*Vec2) SampledSpectrum {
        const eval = self.evaluateRay(ray, 0);
        if (out_p_raster) |pr| pr.* = eval.raster;
        return spec.specSplat(eval.importance);
    }

    pub fn pdfWe(self: *const Camera, ray: Ray) CameraPdfWe {
        return self.evaluateRay(ray, 0).pdf;
    }

    pub fn sampleWi(self: *const Camera, p_ref: Vec3, n_ref: Vec3, time: Float, u: Vec2) ?CameraWiSample {
        _ = n_ref;
        if (self.film == null) return null;
        const to_render = self.render_from_camera.interpolate(time);
        var local = Vec3.zero();
        var n = to_render.applyVec(Vec3.init(0, 0, 1));
        const delta = self.kind == .orthographic and self.lens_radius <= 0;
        if (delta) {
            const p = to_render.applyInvPoint(p_ref);
            if (!(p.z > 0)) return null;
            local = Vec3.init(p.x, p.y, 0);
            n = n.norm();
        } else if (self.kind == .realistic) {
            if (!(self.front.area > 0)) return null;
            local = self.front.sample(u);
            n = to_render.applyNormal(self.front.normal(local)).norm();
        } else if (self.kind != .spherical) {
            const disk = sampling.sampleUniformDiskConcentric(u).scale(self.lens_radius);
            local = Vec3.init(disk.x, disk.y, 0);
            if (self.kind == .orthographic)
                n = (if (self.focal_distance < 0) n.neg() else n).norm();
        }

        const lens = to_render.applyPoint(local);
        var wi = n.neg();
        var pdf: Float = 1;
        if (!delta) {
            wi = lens.sub(p_ref);
            const dist2 = wi.lenSq();
            if (!(dist2 > 0) or !m.cfIsfinite(dist2)) return null;
            const dist = m.cfSqrt(dist2);
            wi = wi.div(dist);
            if (self.kind == .spherical) {
                n = wi.neg();
                pdf = dist2;
            } else if (self.kind == .perspective) {
                const cosine = Vec3.absDotNormal(wi, n);
                if (!(cosine > 0)) return null;
                pdf = dist * dist / (cosine * self.lensArea());
            } else {
                const cosine = if (self.kind == .realistic) -Vec3.dotNormal(wi, n) else -Vec3.dot(wi, n);
                if (!(cosine > 0)) return null;
                pdf = if (self.kind == .realistic)
                    dist2 / (self.front.area * cosine)
                else
                    dist2 / (cosine * types.pi * types.fsqr(self.lens_radius));
            }
            if (!(pdf > 0) or !m.cfIsfinite(pdf)) return null;
        }

        // Preserve the sampled cap point across thin mask edges.
        const eval = if (self.kind == .realistic)
            self.realisticFrontEval(local, normalizeDirection(to_render.applyInvVec(wi.neg())), time)
        else
            self.evaluateRay(Ray.init(lens, wi.neg(), time, self.medium_id), u.x);
        if (!(eval.importance > 0)) return null;
        return .{
            .Wi = spec.specSplat(eval.importance),
            .wi = wi,
            .pdf = pdf,
            .pdf_dir = eval.pdf.pdf_dir,
            .p_raster = eval.raster,
            .p_lens = lens,
            .n_lens = n,
            .time = time,
            .medium_id = self.medium_id,
        };
    }

    // ---------------- ApproximateDpDxy & ComputeDifferentials ----------------

    pub fn approximateDpDxy(self: *const Camera, p: Vec3, n: Vec3, time: Float, spp: i32) DpDxy {
        const spp_scale: Float = if (spp > 1)
            types.fmax(0.125, 1.0 / m.cfSqrt(@floatFromInt(spp)))
        else
            1.0;
        return self.approximateDpDxyScaled(p, n, time, spp_scale);
    }

    fn approximateDpDxyScaled(self: *const Camera, p: Vec3, n: Vec3, time: Float, spp_scale: Float) DpDxy {
        const p_cam = self.render_from_camera.applyInvPoint(p, time);
        if (p_cam.lenSq() == 0) return .{};
        const down_z = Transform.rotateFromTo(p_cam.norm(), Vec3.init(0.0, 0.0, 1.0));
        const p_dz = down_z.applyPoint(p_cam);
        const n_cam = self.render_from_camera.applyInvNormal(n, time);
        const n_dz = down_z.applyNormal(n_cam);
        const d = n_dz.z * p_dz.z;

        const x_o = self.min_pos_diff_x;
        const x_d = Vec3.init(0.0, 0.0, 1.0).add(self.min_dir_diff_x);
        const denom_x = Vec3.dotNormal(x_d, n_dz);
        const tx: Float = if (denom_x != 0.0) (-(Vec3.dotNormal(x_o, n_dz) - d) / denom_x) else 0.0;

        const y_o = self.min_pos_diff_y;
        const y_d = Vec3.init(0.0, 0.0, 1.0).add(self.min_dir_diff_y);
        const denom_y = Vec3.dotNormal(y_d, n_dz);
        const ty: Float = if (denom_y != 0.0) (-(Vec3.dotNormal(y_o, n_dz) - d) / denom_y) else 0.0;

        const px = x_o.add(x_d.scale(tx));
        const py = y_o.add(y_d.scale(ty));

        return .{
            .dpdx = self.render_from_camera.applyVec(down_z.applyInvVec(px.sub(p_dz)), time).scale(spp_scale),
            .dpdy = self.render_from_camera.applyVec(down_z.applyInvVec(py.sub(p_dz)), time).scale(spp_scale),
        };
    }
};

pub fn approximateDifferentials(si: *SurfaceInteraction, cam: *const Camera, spp_scale: Float) void {
    const dp = cam.approximateDpDxyScaled(si.p, si.n, si.time, spp_scale);
    si.dpdx = dp.dpdx;
    si.dpdy = dp.dpdy;
    computeUvDifferentials(si);
}

pub fn computeDifferentials(
    si: *SurfaceInteraction,
    rd_opt: ?*const RayDiff,
    cam_opt: ?*const Camera,
    spp: i32,
    disable_texture_filtering: bool,
) void {
    // v4 disables both projected and approximate texture footprints.
    if (disable_texture_filtering) {
        si.dpdx = Vec3.zero();
        si.dpdy = Vec3.zero();
        si.dudx = 0;
        si.dvdx = 0;
        si.dudy = 0;
        si.dvdy = 0;
        return;
    }
    if (rd_opt) |rd| {
        if (rd.has_diffs and Vec3.dotNormal(rd.rx_d, si.n) != 0.0 and Vec3.dotNormal(rd.ry_d, si.n) != 0.0) {
            const d = -Vec3.dotNormal(si.p, si.n);
            const tx = (-Vec3.dotNormal(rd.rx_o, si.n) - d) / Vec3.dotNormal(rd.rx_d, si.n);
            const px = rd.rx_o.add(rd.rx_d.scale(tx));
            const ty = (-Vec3.dotNormal(rd.ry_o, si.n) - d) / Vec3.dotNormal(rd.ry_d, si.n);
            const py = rd.ry_o.add(rd.ry_d.scale(ty));
            si.dpdx = px.sub(si.p);
            si.dpdy = py.sub(si.p);
        } else if (cam_opt) |cam| {
            const dp = cam.approximateDpDxy(si.p, si.n, si.time, spp);
            si.dpdx = dp.dpdx;
            si.dpdy = dp.dpdy;
        } else {
            si.dpdx = Vec3.zero();
            si.dpdy = Vec3.zero();
        }
    } else if (cam_opt) |cam| {
        const dp = cam.approximateDpDxy(si.p, si.n, si.time, spp);
        si.dpdx = dp.dpdx;
        si.dpdy = dp.dpdy;
    } else {
        si.dpdx = Vec3.zero();
        si.dpdy = Vec3.zero();
    }
    computeUvDifferentials(si);
}

fn computeUvDifferentials(si: *SurfaceInteraction) void {
    const ata00 = Vec3.dot(si.dpdu, si.dpdu);
    const ata01 = Vec3.dot(si.dpdu, si.dpdv);
    const ata11 = Vec3.dot(si.dpdv, si.dpdv);
    const det = vm.diffOfProducts(ata00, ata11, ata01, ata01);
    var inv_det: Float = if (det != 0.0) (1.0 / det) else 0.0;
    if (!m.cfIsfinite(inv_det)) inv_det = 0.0;

    const atb0x = Vec3.dot(si.dpdu, si.dpdx);
    const atb1x = Vec3.dot(si.dpdv, si.dpdx);
    const atb0y = Vec3.dot(si.dpdu, si.dpdy);
    const atb1y = Vec3.dot(si.dpdv, si.dpdy);

    const dudx = vm.diffOfProducts(ata11, atb0x, ata01, atb1x) * inv_det;
    const dvdx = vm.diffOfProducts(ata00, atb1x, ata01, atb0x) * inv_det;
    const dudy = vm.diffOfProducts(ata11, atb0y, ata01, atb1y) * inv_det;
    const dvdy = vm.diffOfProducts(ata00, atb1y, ata01, atb0y) * inv_det;

    si.dudx = if (m.cfIsfinite(dudx)) types.fclamp(dudx, -1e8, 1e8) else 0.0;
    si.dvdx = if (m.cfIsfinite(dvdx)) types.fclamp(dvdx, -1e8, 1e8) else 0.0;
    si.dudy = if (m.cfIsfinite(dudy)) types.fclamp(dudy, -1e8, 1e8) else 0.0;
    si.dvdy = if (m.cfIsfinite(dvdy)) types.fclamp(dvdy, -1e8, 1e8) else 0.0;
}

// ============================================================================
// Unit Tests (FP32 & FP64, Zero-Leak Verified under std.testing.allocator)
// ============================================================================

test "perspective half-angle rounding matches v4 camera scale (#264)" {
    if (types.float_as_double) {
        const p = xf.Transform.perspective(90, 0.01, 1000);
        try std.testing.expectApproxEqAbs(@as(Float, 1), p.m.m[0][0], 1e-14);
        return;
    }
    // CPU v4: 1 / tanf(Radians(fov) / 2), not cosf / sinf.
    const fovs = [_]f32{ 28.841503, 17, 22.275333, 45, 48 };
    const scales = [_]u32{ 0x4078e3a8, 0x40d61df4, 0x40a28a28, 0x401a8279, 0x400fbf11 };
    // ApplyInverse also includes the projective matrix inversion.
    const rays = [_]u32{ 0x3e83a82c, 0x3e1909ae, 0x3e499999, 0x3ed413cd, 0x3ee3f503 };
    for (fovs, scales, rays) |fov, bits, ray_bits| {
        const p = xf.Transform.perspective(fov, 0.01, 1000);
        const expected: f32 = @bitCast(bits);
        try std.testing.expectEqual(expected, p.m.m[0][0]);
        try std.testing.expectEqual(expected, p.m.m[1][1]);
        const ray = p.applyInvVec(.{ .x = 1, .y = -1, .z = 0 });
        try std.testing.expectEqual(@as(f32, @bitCast(ray_bits)), ray.x);
        try std.testing.expectEqual(-ray.x, ray.y);
    }
}

test "Extreme affine camera transforms retain tiny rows during inversion" {
    const t = std.testing;
    const large = m.cfLdexp(1.0, if (types.float_as_double) 700 else 100);
    const small = 1.0 / large;
    const a = Mat4{ .m = .{
        .{ large, large, 0, large },
        .{ small, -small, 0, small },
        .{ 0, 0, large, 2 },
        .{ 0, 0, 0, 1 },
    } };
    const inv = a.inverse() orelse return error.TestUnexpectedResult;
    try t.expectEqual(small / 2, inv.m[0][0]);
    try t.expectEqual(large / 2, inv.m[0][1]);
    try t.expectEqual(small / 2, inv.m[1][0]);
    try t.expectEqual(-large / 2, inv.m[1][1]);
    try t.expectEqual(@as(Float, -1), inv.m[0][3]);
    try t.expectEqual(@as(Float, 0), inv.m[1][3]);
    try t.expectEqual(-2 * small, inv.m[2][3]);
    for ([_]Float{ small, large }) |scale| {
        var diagonal = Transform.scale(scale, scale, scale).m;
        const inverse = diagonal.inverse() orelse return error.TestUnexpectedResult;
        try t.expectEqual(1 / scale, inverse.m[0][0]);
        try t.expectEqual(1 / scale, inverse.m[2][2]);
        diagonal.m[1][1] = 0;
        try t.expect(diagonal.inverse() == null);
    }
}

test "Moving LookAt trajectory matches CPU v4 in all three render spaces" {
    const t = std.testing;
    const start = Transform.lookAt(Vec3.init(0, 1.6, -5), Vec3.init(0, 0.95, 0.5), Vec3.init(0, 1, 0)).invert();
    const end = Transform.lookAt(Vec3.init(-1, 2.1, -4.3), Vec3.init(0.1, 0.95, 0.6), Vec3.init(0, 1, 0)).invert();
    const world = AnimatedTransform.make(start, 1, end, 3);
    const expected = if (types.float_as_double) [3][2]Float{
        .{ 0.10807253116945663, 4.8934050418925365e-17 },
        .{ 0.10807253116945663, -0.009933577963054963 },
        .{ 0.08123823374049227, 0.41867422907585006 },
    } else [3][2]Float{
        .{ 0.10807252675294876, 1.770547042312387e-10 },
        .{ 0.10807252675294876, -0.009933593682944775 },
        .{ 0.08123824000358582, 0.41867417097091675 },
    };
    for ([_]RenderingCoordinateSystem{ .camera_world, .world, .camera }, 0..) |mode, i| {
        const camera = CameraTransform.init(world, mode);
        const sample = camera.render_from_camera.interpolate(if (i == 2) 2.75 else 2.0);
        try t.expectEqual(expected[i][0], sample.m.m[0][2]);
        try t.expectEqual(expected[i][1], sample.m_inv.m[0][3]);
    }
}

test "AnimatedTransform extrema use the original quaternion pair" {
    const a = xf.sceneCompose(
        xf.sceneCompose(Transform.translate(Vec3.init(0.125, -0.625, 0.25)), Transform.rotate(-32, Vec3.init(1, 5, 5))),
        Transform.scale(1.25, 0.75, 1.125),
    );
    const b = xf.sceneCompose(
        xf.sceneCompose(Transform.translate(Vec3.init(-0.5, 0.375, -0.125)), Transform.rotate(33, Vec3.init(2, 2, -2))),
        Transform.scale(0.625, 1.5, 0.875),
    );
    const at = AnimatedTransform.make(a, -0.25, b, 1.25);
    const box = Bounds3.init(Vec3.init(-1.5, -0.25, -0.5), Vec3.init(0.5, 1.25, 0.375));
    // v4's minimum x occurs between the endpoints in both precisions.
    const expected: Float = if (Float == f32) -1.7003313302993774 else -1.7003314641805318;
    try std.testing.expectEqual(expected, motionBoundsExact(&at, box).pmin.x);
}

test "AnimatedTransform exact motion bounds (ISS-51) and CameraTransform" {
    const t = std.testing;

    const a0 = Transform.identity();
    const a1 = Transform.compose(
        Transform.translate(Vec3.init(2.0, 4.0, 6.0)),
        Transform.compose(Transform.rotateZ(90.0), Transform.scale(3.0, 1.0, 1.0)),
    );
    const at = AnimatedTransform.make(a0, 0.0, a1, 1.0);
    try t.expect(at.is_animated);
    try t.expect(at.has_rotation);

    const pm = at.applyPoint(Vec3.init(1.0, 0.0, 0.0), 0.5);
    try t.expectApproxEqAbs(@as(Float, 1.0) + types.sqrt2, pm.x, 1e-3);
    try t.expectApproxEqAbs(@as(Float, 2.0) + types.sqrt2, pm.y, 1e-3);
    try t.expectApproxEqAbs(@as(Float, 3.0), pm.z, 1e-4);

    const mb = motionBoundsExact(&at, Bounds3.init(Vec3.zero(), Vec3.splat(1.0)));
    try t.expect(Bounds3.inside(pm, mb));

    // ISS-51: odd angle sweep where analytical +X/+Y extremum lies strictly between 64-step grid points
    const ra = Transform.rotateZ(-23.17);
    const rb = Transform.rotateZ(113.83);
    const at2 = AnimatedTransform.make(ra, 0.0, rb, 1.0);
    const box = Bounds3{ .pmin = Vec3.init(10.0, 0.0, 0.0), .pmax = Vec3.init(10.0, 0.0, 0.0) };
    const mb2 = motionBoundsExact(&at2, box);
    var max_step_x: Float = -1e30;
    for (0..65) |step| {
        const tf = @as(Float, @floatFromInt(step)) / 64.0;
        const pt = at2.applyPoint(Vec3.init(10.0, 0.0, 0.0), tf);
        if (pt.x > max_step_x) max_step_x = pt.x;
    }
    try t.expect(mb2.pmax.x >= max_step_x);
    try t.expectApproxEqAbs(@as(Float, 10.0), mb2.pmax.x, 1e-4);
    try t.expectApproxEqAbs(@as(Float, 10.0), mb2.pmax.y, 1e-4);

    // CameraTransform rendering spaces
    const wfc = AnimatedTransform.static(Transform.translate(Vec3.init(5.0, 10.0, -3.0)));
    const ct_cw = CameraTransform.init(wfc, .camera_world);
    const origin_render = ct_cw.renderFromWorldPoint(Vec3.init(5.0, 10.0, -3.0));
    try t.expectApproxEqAbs(@as(Float, 0.0), origin_render.len(), 1e-5);
}

test "All 5 pixel filters and FilterSampler exact parity & Monte Carlo integral" {
    const t = std.testing;
    const alloc = t.allocator;

    var filters = [5]Filter{
        Filter.initBox(Vec2.init(0.5, 0.5)),
        Filter.initTriangle(Vec2.init(2.0, 2.0)),
        try Filter.initGaussian(alloc, Vec2.init(1.5, 1.5), 0.5),
        try Filter.initMitchell(alloc, Vec2.init(2.0, 2.0), 1.0 / 3.0, 1.0 / 3.0),
        try Filter.initLanczos(alloc, Vec2.init(4.0, 4.0), 3.0),
    };
    defer for (&filters) |*f| f.deinit(alloc);

    if (!types.float_as_double) {
        try t.expectApproxEqAbs(@as(Float, 0x1.02e242p+0), filters[4].getIntegral(), 1e-5);
    } else {
        try t.expectApproxEqAbs(@as(Float, 1.02383), filters[4].getIntegral(), 0.02);
    }

    // Gaussian FastExp & CDF sample parity
    const u_gauss = Vec2.init(32.5 / 256.0, 217.5 / 256.0);
    const gs1 = filters[2].sample(u_gauss);
    try t.expectApproxEqAbs(@as(Float, 0.137074342), filters[2].eval(u_gauss), 1e-7);
    try t.expectApproxEqAbs(@as(Float, -0.556321753), gs1.p.x, 4e-7);
    try t.expectApproxEqAbs(@as(Float, 0.505180094), gs1.p.y, 4e-7);
    try t.expectApproxEqAbs(@as(Float, 0.942309699), gs1.weight, 4e-7);

    // Bit-exact CPU v4 grid + inverse CDF check
    const gs2 = filters[2].sample(Vec2.init(75.5 / 256.0, 218.5 / 256.0));
    try t.expectEqual(@as(Float, if (types.float_as_double) -0.26444871402216175 else -0.264448643), gs2.p.x);
    try t.expectEqual(@as(Float, if (types.float_as_double) 0.51370370302134916 else 0.513703585), gs2.p.y);
    try t.expectEqual(@as(Float, if (types.float_as_double) 0.94230969887518512 else 0.942309797), gs2.weight);

    // Wide Lanczos negative lobe sign and magnitude
    {
        var wide = try Filter.initLanczos(alloc, Vec2.init(9.0, 2.0), 3.0);
        defer wide.deinit(alloc);
        try t.expectEqual(@as(i32, 288), wide.sampler.nx);
        const lobe = wide.sample(Vec2.init(0.392578125, 0.001953125));
        try t.expectApproxEqAbs(@as(Float, -0.15372026), lobe.p.x, 2e-6);
        try t.expectApproxEqAbs(@as(Float, -1.8553288), lobe.p.y, 2e-6);
        try t.expectApproxEqAbs(@as(Float, -1.8625923), lobe.weight, 2e-6);
    }

    // Narrow Gaussian subpixel resolution check
    {
        var narrow = try Filter.initGaussian(alloc, Vec2.init(0.5, 0.75), 0.25);
        defer narrow.deinit(alloc);
        try t.expectEqual(@as(i32, 16), narrow.sampler.nx);
        try t.expectEqual(@as(i32, 24), narrow.sampler.ny);
    }

    // Box & Triangle exact values
    try t.expectApproxEqAbs(@as(Float, 1.0), filters[0].eval(Vec2.init(0.0, 0.0)), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.0), filters[0].eval(Vec2.init(0.6, 0.0)), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.0), filters[0].getIntegral(), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 4.0), filters[1].eval(Vec2.init(0.0, 0.0)), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 16.0), filters[1].getIntegral(), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.0), filters[3].getIntegral(), 1e-6);

    // Symmetry, support, and Monte Carlo E[weight] == Integral()
    var rng = PbrtRNG.init(1234, 5678);
    const n_mc: usize = 20000;
    for (0..5) |k| {
        const f = &filters[k];
        try t.expectApproxEqAbs(f.eval(Vec2.init(0.3, 0.2)), f.eval(Vec2.init(-0.3, -0.2)), 1e-6);
        try t.expectApproxEqAbs(@as(Float, 0.0), f.eval(Vec2.init(f.radius.x + 0.1, 0.0)), 1e-6);

        var sum_w: f64 = 0.0;
        var sum_x: f64 = 0.0;
        var sum_y: f64 = 0.0;
        for (0..n_mc) |_| {
            const u = Vec2.init(@floatCast(rng.nextF32()), @floatCast(rng.nextF32()));
            const fs_sample = f.sample(u);
            try t.expect(m.cfFabs(fs_sample.p.x) <= f.radius.x + 1e-5);
            try t.expect(m.cfFabs(fs_sample.p.y) <= f.radius.y + 1e-5);
            sum_w += @floatCast(fs_sample.weight);
            sum_x += @floatCast(fs_sample.p.x);
            sum_y += @floatCast(fs_sample.p.y);
        }
        const mean_w = sum_w / @as(f64, @floatFromInt(n_mc));
        try t.expectApproxEqAbs(@as(f64, 0.0), sum_x / @as(f64, @floatFromInt(n_mc)), 0.08);
        try t.expectApproxEqAbs(@as(f64, 0.0), sum_y / @as(f64, @floatFromInt(n_mc)), 0.08);
        if (k >= 2) {
            const exp_int: f64 = @floatCast(f.getIntegral());
            try t.expectApproxEqAbs(exp_int, mean_w, 0.03 * m.fabs(exp_int) + 0.02);
        } else {
            try t.expectApproxEqAbs(@as(f64, 1.0), mean_w, 1e-6);
        }
    }
}

test "Film double-precision atomic accumulators, splat cancellation, and FilmTile merge" {
    const t = std.testing;
    const alloc = t.allocator;

    const kinds = [3]FilmKind{ .rgb, .gbuffer, .spectral };
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const tiny: Float = 0x1p-28;

    for (kinds) |kind| {
        var cfg = FilmConfig.default(1, 1);
        cfg.kind = kind;
        var film = try Film.init(alloc, &cfg, &box);
        defer film.deinit(alloc);

        const swl = film.sampleWavelengths(0.42);
        const p = Point2i.init(0, 0);
        const center = Vec2.init(0.5, 0.5);

        film.addSample(p, spec.specSplat(1.0), &swl, null, 1.0);
        film.addSample(p, spec.specSplat(1.0), &swl, null, tiny);
        const w: f64 = switch (kind) {
            .rgb => types.u64ToF64(film.rgb_pixels[0].weight_sum.load(.monotonic)),
            .gbuffer => film.gbuf_pixels[0].weight_sum,
            .spectral => types.u64ToF64(film.spec_pixels[0].rgb_weight_sum.load(.monotonic)),
        };
        try t.expectEqual(@as(f64, 1.0) + @as(f64, @floatCast(tiny)), w);

        const splat: *[3]std.atomic.Value(u64) = switch (kind) {
            .rgb => &film.rgb_pixels[0].splat_rgb,
            .gbuffer => &film.gbuf_pixels[0].splat_rgb,
            .spectral => &film.spec_pixels[0].splat_rgb,
        };
        film.addSplat(center, spec.specSplat(1.0), &swl);
        const first = types.u64ToF64(splat[1].load(.monotonic));
        try t.expect(first > 0.0);

        var bucket_before: f64 = 0.0;
        if (film.bucket_splats.len > 0) {
            for (film.bucket_splats) |*a| bucket_before += types.u64ToF64(a.load(.monotonic));
        }

        film.addSplat(center, spec.specSplat(tiny), &swl);
        try t.expectEqual(first + @as(f64, @floatCast(tiny)) * first, types.u64ToF64(splat[1].load(.monotonic)));
        if (film.bucket_splats.len > 0) {
            var sum_b: f64 = 0.0;
            for (film.bucket_splats) |*a| sum_b += types.u64ToF64(a.load(.monotonic));
            try t.expect(bucket_before > 0.0);
            try t.expectEqual(bucket_before + @as(f64, @floatCast(tiny)) * bucket_before, sum_b);
        }

        film.reset();
        try t.expectEqual(@as(f64, 0.0), types.u64ToF64(splat[1].load(.monotonic)));

        if (kind == .rgb) {
            const L = spec.specSplat(0.7);
            const rgb = film.sensor.toSensorRgb(L, &swl);
            film.addSample(p, L, &swl, null, 0.3);
            try t.expectEqual(@as(f64, @floatCast(rgb.x * 0.3)), types.u64ToF64(film.rgb_pixels[0].rgb_sum[0].load(.monotonic)));

            // Double splat + Float RGB cancellation test
            film.reset();
            film.rgb_pixels[0].rgb_sum[0].store(types.f64ToU64(-1.0), .monotonic);
            film.rgb_pixels[0].weight_sum.store(types.f64ToU64(1.0), .monotonic);
            splat[0].store(types.f64ToU64(1.0 + @as(f64, @floatCast(tiny))), .monotonic);
            const expected = film.output_rgb_from_sensor_rgb.mulVec(Vec3.init(tiny, 0.0, 0.0));
            const actual = film.getPixelRgb(p, 1.0);
            try t.expect(actual.x != 0.0 and actual.x == expected.x);

            // FilmTile lock-free accumulate + mergeTile check
            film.reset();
            var tile = try FilmTile.init(alloc, film.pixel_bounds);
            defer tile.deinit(alloc);
            tile.addSampleRgb(p, Vec3.init(0.25, 0.5, 0.75), 2.0);
            film.mergeTile(&tile);
            const merged = film.getPixelRgb(p, 1.0);
            const ref_out = film.output_rgb_from_sensor_rgb.mulVec(Vec3.init(0.25, 0.5, 0.75));
            try t.expectApproxEqAbs(ref_out.x, merged.x, 1e-5);
            try t.expectApproxEqAbs(ref_out.y, merged.y, 1e-5);
            try t.expectApproxEqAbs(ref_out.z, merged.z, 1e-5);
        }
    }
}

test "RGBFilm, GBufferFilm (25-ch EXR), SpectralFilm (multi-ch EXR), white balance & splat energy" {
    const t = std.testing;
    const alloc = t.allocator;

    var gauss = try Filter.initGaussian(alloc, Vec2.init(1.5, 1.5), 0.5);
    defer gauss.deinit(alloc);

    const srgb = spec.getColorSpace(.srgb);
    const swl = spec.sampleVisibleWavelengths(0.42);
    const L_white = spec.rgbIlluminantSample(srgb, Vec3.splat(1.0), &swl);

    // 1. RGBFilm filter-convolved splat + EXR round-trip via toImage / writeMultichannelExrMem
    {
        var cfg = FilmConfig.default(16, 16);
        cfg.write_fp16 = false;
        var film = try Film.init(alloc, &cfg, &gauss);
        defer film.deinit(alloc);

        film.addSplat(Vec2.init(8.5, 8.5), L_white, &swl);
        const c_center = film.getPixelRgb(Point2i.init(8, 8), 1.0);
        const c_adj = film.getPixelRgb(Point2i.init(9, 8), 1.0);
        const c_diag = film.getPixelRgb(Point2i.init(9, 9), 1.0);
        const c_far = film.getPixelRgb(Point2i.init(11, 8), 1.0);
        try t.expect(c_center.y > c_adj.y and c_adj.y > c_diag.y and c_diag.y > 0.0);
        try t.expectApproxEqAbs(@as(Float, 0.0), c_far.y, 1e-6);

        const ref_rgb = film.toOutputRgb(L_white, &swl);
        var sum_rgb = Vec3.zero();
        for (0..16) |y| {
            for (0..16) |x| {
                sum_rgb = sum_rgb.add(film.getPixelRgb(Point2i.init(@intCast(x), @intCast(y)), 1.0));
            }
        }
        try t.expectApproxEqAbs(ref_rgb.x, sum_rgb.x, 0.05 * m.cfFabs(ref_rgb.x) + 1e-3);
        try t.expectApproxEqAbs(ref_rgb.y, sum_rgb.y, 0.05 * m.cfFabs(ref_rgb.y) + 1e-3);
        try t.expectApproxEqAbs(ref_rgb.z, sum_rgb.z, 0.05 * m.cfFabs(ref_rgb.z) + 1e-3);

        // Full RGB EXR round-trip in memory
        film.reset();
        for (0..16) |y| {
            for (0..16) |x| {
                const rgb_in = Vec3.init(@as(Float, @floatFromInt(x)) / 15.0, @as(Float, @floatFromInt(y)) / 15.0, 0.5);
                for (0..16) |s| {
                    const w = film.sampleWavelengths((@as(Float, @floatFromInt(s)) + 0.5) / 16.0);
                    film.addSample(Point2i.init(@intCast(x), @intCast(y)), spec.rgbIlluminantSample(srgb, rgb_in, &w), &w, null, 1.0);
                }
            }
        }
        const exr_bytes = try film.writeMultichannelExrMem(alloc, 1.0);
        defer alloc.free(exr_bytes);
        var decoded = try codec.img_exr.readMem(alloc, exr_bytes);
        defer decoded.deinit(alloc);
        try t.expectEqual(@as(i32, 16), decoded.width);
        try t.expectEqual(@as(i32, 16), decoded.height);
        const px77 = film.getPixelRgb(Point2i.init(7, 7), 1.0);
        const off77: usize = (7 * 16 + 7) * @as(usize, @intCast(decoded.n_channels));
        const pf = decoded.pixels_f32.?;
        try t.expectApproxEqAbs(@as(f32, @floatCast(px77.x)), pf[off77 + 0], 1e-4);
        try t.expectApproxEqAbs(@as(f32, @floatCast(px77.y)), pf[off77 + 1], 1e-4);
        try t.expectApproxEqAbs(@as(f32, @floatCast(px77.z)), pf[off77 + 2], 1e-4);
    }

    // 2. nikon_d850 sensor + white balance check (6500K vs 3200K)
    {
        var cfg65 = FilmConfig.default(4, 4);
        cfg65.sensor_name = "nikon_d850";
        cfg65.whitebalance = 6500.0;
        var cfg32 = cfg65;
        cfg32.whitebalance = 3200.0;

        var f65 = try Film.init(alloc, &cfg65, &gauss);
        defer f65.deinit(alloc);
        var f32k = try Film.init(alloc, &cfg32, &gauss);
        defer f32k.deinit(alloc);

        for (0..64) |s| {
            const w = spec.sampleVisibleWavelengths((@as(Float, @floatFromInt(s)) + 0.5) / 64.0);
            const L = spec.rgbIlluminantSample(srgb, Vec3.splat(1.0), &w);
            f65.addSample(Point2i.init(0, 0), L, &w, null, 1.0);
            f32k.addSample(Point2i.init(0, 0), L, &w, null, 1.0);
        }
        const wb65 = f65.getPixelRgb(Point2i.init(0, 0), 1.0);
        const wb32 = f32k.getPixelRgb(Point2i.init(0, 0), 1.0);
        try t.expectApproxEqAbs(@as(Float, 1.0), wb65.x / wb65.y, 0.08);
        try t.expectApproxEqAbs(@as(Float, 1.0), wb65.z / wb65.y, 0.08);
        try t.expect(wb32.z > wb32.x * 1.4);
    }

    // 3. GBufferFilm Welford variance & 25-channel EXR round-trip
    {
        var ve = VarianceEst{ .count = 2, .mean = 2.0, .s = 2.0 };
        try t.expectEqual(@as(Float, 2.0), ve.variance());
        try t.expectEqual(@as(Float, 1.0), ve.relativeVariance());
        ve.mean = 0.0;
        try t.expectEqual(@as(Float, 0.0), ve.relativeVariance());

        var gcfg = FilmConfig.default(8, 8);
        gcfg.kind = .gbuffer;
        gcfg.write_fp16 = false;
        var gfilm = try Film.init(alloc, &gcfg, &gauss);
        defer gfilm.deinit(alloc);
        gfilm.render_time_sec = 1.25;

        var si = SurfaceInteraction{};
        si.p = Vec3.init(1.0, 2.0, 3.0);
        si.n = Vec3.init(0.0, 0.0, 1.0);
        si.shading.n = Vec3.init(0.0, 0.0, 1.0);
        si.wo = Vec3.init(0.0, 0.0, 1.0);
        si.uv = Vec2.init(0.5, 0.5);
        const vs = VisibleSurface.fromSurfaceInteraction(&si, spec.specSplat(0.5));
        gfilm.addSample(Point2i.init(2, 3), L_white, &swl, &vs, 1.0);

        const exr_bytes = try gfilm.writeMultichannelExrMem(alloc, 1.0);
        defer alloc.free(exr_bytes);
        // Verify exact pbrt-v4 GBuffer channel names appear in EXR header
        try t.expect(std.mem.indexOf(u8, exr_bytes, "Albedo.R\x00") != null);
        try t.expect(std.mem.indexOf(u8, exr_bytes, "P.X\x00") != null);
        try t.expect(std.mem.indexOf(u8, exr_bytes, "Ns.Z\x00") != null);
        try t.expect(std.mem.indexOf(u8, exr_bytes, "RelativeVariance.B\x00") != null);

        var decoded = try codec.img_exr.readMem(alloc, exr_bytes);
        defer decoded.deinit(alloc);
        try t.expectEqual(@as(i32, 8), decoded.width);
        try t.expectEqual(@as(i32, 8), decoded.height);
        const gpx = gfilm.getPixelRgb(Point2i.init(2, 3), 1.0);
        const goff: usize = (3 * 8 + 2) * @as(usize, @intCast(decoded.n_channels));
        const pf = decoded.pixels_f32.?;
        try t.expectApproxEqAbs(@as(f32, @floatCast(gpx.x)), pf[goff + 0], 1e-4);
        try t.expectApproxEqAbs(@as(f32, @floatCast(gpx.y)), pf[goff + 1], 1e-4);
        try t.expectApproxEqAbs(@as(f32, @floatCast(gpx.z)), pf[goff + 2], 1e-4);
    }

    // 4. SpectralFilm multi-channel EXR & IEEE round-half-to-even channel names
    {
        var scfg = FilmConfig.default(8, 8);
        scfg.kind = .spectral;
        scfg.n_buckets = 16;
        scfg.write_fp16 = false;
        var sfilm = try Film.init(alloc, &scfg, &gauss);
        defer sfilm.deinit(alloc);

        const sw_u = sfilm.sampleWavelengths(0.3);
        try t.expectApproxEqAbs(@as(Float, 1.0 / (830.0 - 360.0)), sw_u.pdf[0], 1e-6);
        sfilm.addSample(Point2i.init(1, 1), spec.specSplat(0.5), &sw_u, null, 1.0);

        const exr_bytes = try sfilm.writeMultichannelExrMem(alloc, 1.0);
        defer alloc.free(exr_bytes);
        // Bucket 1 center = 404.0625 nm -> S0.404,062nm (IEEE round-half-to-even, not 063)
        try t.expect(std.mem.indexOf(u8, exr_bytes, "S0.404,062nm") != null);
        try t.expect(std.mem.indexOf(u8, exr_bytes, "S0.404,063nm") == null);
        try t.expect(std.mem.indexOf(u8, exr_bytes, "spectralLayoutVersion") != null);

        var decoded = try codec.img_exr.readMem(alloc, exr_bytes);
        defer decoded.deinit(alloc);
        try t.expectEqual(@as(i32, 8), decoded.width);
        const spx = sfilm.getPixelRgb(Point2i.init(1, 1), 1.0);
        const soff: usize = (1 * 8 + 1) * @as(usize, @intCast(decoded.n_channels));
        const pf = decoded.pixels_f32.?;
        try t.expectApproxEqAbs(@as(f32, @floatCast(spx.x)), pf[soff + 0], 1e-4);
        try t.expectApproxEqAbs(@as(f32, @floatCast(spx.y)), pf[soff + 1], 1e-4);
        try t.expectApproxEqAbs(@as(f32, @floatCast(spx.z)), pf[soff + 2], 1e-4);
    }

    // 5. Spectral bucket boundary rounding precision (multiply before divide) + invalid config rejection
    {
        var scfg = FilmConfig.default(2, 2);
        scfg.kind = .spectral;
        scfg.n_buckets = 9;
        var sfilm = try Film.init(alloc, &scfg, &gauss);
        defer sfilm.deinit(alloc);

        var sw_u = sfilm.sampleWavelengths(0.3);
        sw_u.lambda = spec.specSplat(725.5555419921875);
        sfilm.addSample(Point2i.init(0, 0), spec.specSplat(1.0), &sw_u, null, 1.0);
        if (!types.float_as_double) {
            try t.expectEqual(@as(f64, 4.0), types.u64ToF64(sfilm.bucket_weights[7].load(.monotonic)));
            try t.expectEqual(@as(f64, 0.0), types.u64ToF64(sfilm.bucket_weights[6].load(.monotonic)));
        } else {
            try t.expectEqual(@as(f64, 4.0), types.u64ToF64(sfilm.bucket_weights[6].load(.monotonic)));
            try t.expectEqual(@as(f64, 0.0), types.u64ToF64(sfilm.bucket_weights[7].load(.monotonic)));
            sw_u.lambda = spec.specSplat(360.0 + 7.0 * 470.0 / 9.0);
            sfilm.addSample(Point2i.init(0, 0), spec.specSplat(1.0), &sw_u, null, 1.0);
            try t.expectEqual(@as(f64, 4.0), types.u64ToF64(sfilm.bucket_weights[7].load(.monotonic)));
        }

        scfg.n_buckets = 0;
        try t.expectError(FilmError.InvalidFilmConfig, Film.init(alloc, &scfg, &gauss));
    }
}

test "Perspective, Orthographic, and Spherical cameras: rays, differentials, We/PDF_We/SampleWi" {
    const t = std.testing;
    const alloc = t.allocator;

    const box = Filter.initBox(Vec2.init(0.5, 0.5));

    // Bit-exact oblique raster check for PerspectiveCamera
    {
        const fcfg = FilmConfig.default(24, 16);
        var film = try Film.init(alloc, &fcfg, &box);
        defer film.deinit(alloc);

        const id = AnimatedTransform.static(Transform.identity());
        const sw = defaultScreenWindow(film.full_resolution, 0.0);
        var cam = Camera.initPerspective(&id, &film, 0.0, 1.0, -1, 36.0, sw, 0.0, 10.0);
        defer cam.deinit(alloc);

        const s = CameraSample{
            .p_film = Vec2.init(3.65653467, 9.34346581),
            .p_lens = Vec2.init(0.5, 0.5),
            .time = 0.5,
            .filter_weight = 1.0,
        };
        var w = spec.sampleVisibleWavelengths(0.5);
        var r: Ray = .{};
        var d: RayDiff = .{};
        try t.expectEqual(@as(Float, 1.0), cam.generateRay(s, &w, &r));
        try t.expectEqual(@as(Float, 1.0), cam.generateRayDifferential(s, &w, &d));
        try t.expect(d.has_diffs);
        try t.expectEqual(r.d.x, d.ray.d.x);
        try t.expectEqual(r.d.y, d.ray.d.y);
        try t.expectEqual(r.d.z, d.ray.d.z);
        if (types.float_as_double) {
            // The CPU reference promotes the near-plane literal 1e-2f.
            var corner = s;
            corner.p_film = Vec2.init(0, 0);
            var ray: Ray = .{};
            try t.expectEqual(@as(Float, 1), cam.generateRay(corner, &w, &ray));
            try t.expectEqual(@as(Float, 0x1.b9c9b9c4ff281p-1), ray.d.z);
        }
        if (!types.float_as_double) {
            try t.expectEqual(@as(Float, -0.32051512599), r.d.x);
            try t.expectEqual(@as(Float, -0.0516093820333), r.d.y);
            try t.expectEqual(@as(Float, 0.945836365223), r.d.z);
            try t.expectEqual(@as(Float, -0.28542304039), d.rx_d.x);
            try t.expectEqual(@as(Float, -0.0897805989), d.ry_d.y);
        } else {
            try t.expectApproxEqAbs(@as(Float, -0.32051512599), r.d.x, 1e-6);
            try t.expectApproxEqAbs(@as(Float, -0.0516093820333), r.d.y, 1e-6);
            try t.expectApproxEqAbs(@as(Float, 0.945836365223), r.d.z, 1e-6);
            try t.expectApproxEqAbs(@as(Float, -0.28542304039), d.rx_d.x, 1e-6);
            try t.expectApproxEqAbs(@as(Float, -0.0897805989), d.ry_d.y, 1e-6);
        }
    }

    // Perspective (pinhole & DOF), Orthographic, Spherical (equirect & equal-area)
    {
        const fcfg = FilmConfig.default(640, 480);
        var film = try Film.init(alloc, &fcfg, &box);
        defer film.deinit(alloc);

        const sw = defaultScreenWindow(film.full_resolution, 0.0);
        const cam_xf = AnimatedTransform.static(Transform.translate(Vec3.init(1.0, 2.0, -5.0)));
        var w = spec.sampleVisibleWavelengths(0.5);
        const cs = CameraSample{
            .p_film = Vec2.init(320.0, 240.0),
            .p_lens = Vec2.init(0.5, 0.5),
            .time = 0.5,
            .filter_weight = 1.0,
        };

        var pcam = Camera.initPerspective(&cam_xf, &film, 0.0, 1.0, -1, 90.0, sw, 0.0, 10.0);
        defer pcam.deinit(alloc);

        var r: Ray = .{};
        try t.expectApproxEqAbs(@as(Float, 1.0), pcam.generateRay(cs, &w, &r), 1e-6);
        try t.expectApproxEqAbs(@as(Float, 1.0), r.o.x, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 2.0), r.o.y, 1e-5);
        try t.expectApproxEqAbs(@as(Float, -5.0), r.o.z, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 0.0), r.d.x, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 0.0), r.d.y, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 1.0), r.d.z, 1e-5);

        var rd: RayDiff = .{};
        try t.expectApproxEqAbs(@as(Float, 1.0), pcam.generateRayDifferential(cs, &w, &rd), 1e-6);
        try t.expect(rd.has_diffs);
        var cs_x = cs;
        cs_x.p_film.x += 1.0;
        var rx: Ray = .{};
        _ = pcam.generateRay(cs_x, &w, &rx);
        try t.expectApproxEqAbs(rx.d.x, rd.rx_d.x, 1e-5);
        try t.expectApproxEqAbs(rx.d.y, rd.rx_d.y, 1e-5);
        try t.expectApproxEqAbs(rx.d.z, rd.rx_d.z, 1e-5);

        // We / PDF_We / SampleWi consistency for both pinhole & DOF
        for ([2]Float{ 0.0, 0.08 }) |lr| {
            var cam_t = Camera.initPerspective(&cam_xf, &film, 0.0, 1.0, -1, 60.0, sw, lr, 6.0);
            defer cam_t.deinit(alloc);

            const s_off = CameraSample{
                .p_film = Vec2.init(420.0, 180.0),
                .p_lens = Vec2.init(0.3, 0.7),
                .time = 0.2,
                .filter_weight = 1.0,
            };
            var r_off: Ray = .{};
            try t.expect(cam_t.generateRay(s_off, &w, &r_off) > 0.0);

            var p_ras = Vec2{};
            const We = cam_t.we(r_off, &p_ras);
            const pdfs = cam_t.pdfWe(r_off);
            try t.expect(We[0] > 0.0 and pdfs.pdf_pos > 0.0 and pdfs.pdf_dir > 0.0);
            try t.expectApproxEqAbs(@as(Float, 420.0), p_ras.x, 1e-2);
            try t.expectApproxEqAbs(@as(Float, 180.0), p_ras.y, 1e-2);

            const cos_t = Vec3.dot(r_off.d, Vec3.init(0.0, 0.0, 1.0));
            try t.expectApproxEqAbs(1.0 / cos_t, We[0] / (pdfs.pdf_pos * pdfs.pdf_dir), 1e-4);

            const p_ref = r_off.at(6.0);
            const wi_s = cam_t.sampleWi(p_ref, Vec3.init(0.0, 0.0, -1.0), 0.2, Vec2.init(0.3, 0.7)) orelse
                return error.TestUnexpectedResult;
            try t.expectApproxEqAbs(@as(Float, 420.0), wi_s.p_raster.x, 1e-2);
            try t.expectApproxEqAbs(@as(Float, 180.0), wi_s.p_raster.y, 1e-2);
            try t.expectApproxEqAbs(We[0], wi_s.Wi[0], 1e-3 * We[0] + 1e-4);
            try t.expect(wi_s.pdf > 0.0);
        }

        // Orthographic
        const id_xf = AnimatedTransform.static(Transform.identity());
        var ocam = Camera.initOrthographic(&id_xf, &film, 0.0, 1.0, -1, sw, 0.0, 10.0);
        defer ocam.deinit(alloc);
        var r0: Ray = .{};
        var r1: Ray = .{};
        _ = ocam.generateRay(.{ .p_film = Vec2.init(100.0, 100.0), .p_lens = Vec2.init(0.5, 0.5) }, &w, &r0);
        _ = ocam.generateRay(.{ .p_film = Vec2.init(500.0, 300.0), .p_lens = Vec2.init(0.5, 0.5) }, &w, &r1);
        try t.expectApproxEqAbs(@as(Float, 1.0), r0.d.z, 1e-6);
        try t.expectApproxEqAbs(@as(Float, 1.0), r1.d.z, 1e-6);
        try t.expect(r1.o.x > r0.o.x and r1.o.y < r0.o.y);

        // Spherical (Equirectangular & Equal-Area)
        var scam_eq = Camera.initSpherical(&id_xf, &film, 0.0, 1.0, -1, .equirectangular);
        defer scam_eq.deinit(alloc);
        var scam_ea = Camera.initSpherical(&id_xf, &film, 0.0, 1.0, -1, .equal_area);
        defer scam_ea.deinit(alloc);

        var req: Ray = .{};
        var rea: Ray = .{};
        var rdeq: RayDiff = .{};
        var rdea: RayDiff = .{};
        try t.expectApproxEqAbs(@as(Float, 1.0), scam_eq.generateRay(cs, &w, &req), 1e-6);
        try t.expectApproxEqAbs(@as(Float, 1.0), scam_ea.generateRay(cs, &w, &rea), 1e-6);
        try t.expectApproxEqAbs(@as(Float, 1.0), req.d.len(), 1e-5);
        try t.expectApproxEqAbs(@as(Float, 1.0), rea.d.len(), 1e-5);
        try t.expect(scam_eq.generateRayDifferential(cs, &w, &rdeq) > 0.0 and rdeq.has_diffs);
        try t.expect(scam_ea.generateRayDifferential(cs, &w, &rdea) > 0.0 and rdea.has_diffs);

        // SurfaceInteraction differential computation
        var si = SurfaceInteraction{};
        si.p = r.at(5.0);
        si.n = Vec3.init(0.0, 0.0, -1.0);
        si.dpdu = Vec3.init(1.0, 0.0, 0.0);
        si.dpdv = Vec3.init(0.0, 1.0, 0.0);
        computeDifferentials(&si, &rd, &pcam, 16, false);
        try t.expect(si.dpdx.len() > 0.0 and si.dpdy.len() > 0.0);
        try t.expect(m.cfFabs(si.dudx) > 0.0 and m.cfFabs(si.dvdy) > 0.0);
    }
}

test "Differential filtering disabled for camera and photon rays" {
    var si = SurfaceInteraction{};
    si.p = Vec3.init(0, 0, 2);
    si.n = Vec3.init(0, 0, 1);
    si.dpdu = Vec3.init(1, 0, 0);
    si.dpdv = Vec3.init(0, 1, 0);
    const rd = RayDiff{ .has_diffs = true, .rx_d = Vec3.init(1, 2, 1), .ry_d = Vec3.init(3, 4, 1) };
    const cam = Camera{
        .render_from_camera = AnimatedTransform.static(Transform.identity()),
        .min_pos_diff_x = Vec3.init(2, 4, 0),
        .min_pos_diff_y = Vec3.init(6, 8, 0),
    };
    for ([_]?*const RayDiff{ &rd, null }) |input| {
        computeDifferentials(&si, input, &cam, 1, false);
        try std.testing.expect(si.dudx == 2 and si.dvdx == 4 and si.dudy == 6 and si.dvdy == 8);
        computeDifferentials(&si, input, &cam, 1, true);
        try std.testing.expect(si.dpdx.len() == 0 and si.dpdy.len() == 0);
        try std.testing.expect(si.dudx == 0 and si.dvdx == 0 and si.dudy == 0 and si.dvdy == 0);
        try std.testing.expectEqual(@as(Float, 1), si.n.z);
    }
}

test "Differential plane uses the normal-vector dot" {
    var si = SurfaceInteraction{};
    si.p = Vec3.init(1.75, 0.25, 0);
    si.n = Vec3.init(@as(f32, 0.6), @as(f32, 0.8), 0);
    si.dpdu = Vec3.init(-0.8, 0.6, 0);
    si.dpdv = Vec3.init(0, 0, 1);
    const rd = RayDiff{ .has_diffs = true, .rx_d = Vec3.init(0, 1, 0), .ry_d = Vec3.init(0, 1, 0) };
    computeDifferentials(&si, &rd, null, 1, false);
    try std.testing.expectApproxEqAbs(@as(Float, 1.3125), si.dpdx.y, 5e-8);
    try std.testing.expectEqual(si.dpdx.y, si.dpdy.y);
}

test "RealisticCamera: .dat parser, synthetic biconvex lens, and Double-Gauss 50mm" {
    const t = std.testing;
    const alloc = t.allocator;

    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    var fcfg = FilmConfig.default(320, 240);
    fcfg.diagonal_mm = 35.0;
    var film = try Film.init(alloc, &fcfg, &box);
    defer film.deinit(alloc);

    const id_xf = AnimatedTransform.static(Transform.identity());
    var w = spec.sampleVisibleWavelengths(0.5);
    const cs = CameraSample{
        .p_film = Vec2.init(160.0, 120.0),
        .p_lens = Vec2.init(0.5, 0.5),
        .time = 0.5,
        .filter_weight = 1.0,
    };

    // 1. Synthetic 2-element biconvex lens
    {
        const synth_lens = [_]Float{
            100.0,  10.0,  1.5, 40.0,
            -100.0, 100.0, 1.0, 40.0,
        };
        var scam = try Camera.initRealisticFromParams(alloc, &id_xf, &film, 0.0, 1.0, -1, &synth_lens, 5.0, 0.0);
        defer scam.deinit(alloc);

        try t.expectApproxEqAbs(@as(Float, 0.1017), scam.focal_length_approx, 0.01);
        var r: Ray = .{};
        const wt = scam.generateRay(cs, &w, &r);
        try t.expect(wt > 0.0);
        try t.expectApproxEqAbs(@as(Float, 1.0), r.d.len(), 1e-5);
        try t.expect(r.d.z > 0.99);

        var rd: RayDiff = .{};
        try t.expect(scam.generateRayDifferential(cs, &w, &rd) > 0.0 and rd.has_diffs);
    }

    // 2. Full 11-element Double-Gauss 50mm lens parsed from inline .dat specification
    {
        const dgauss_dat =
            "# D-GAUSS F/2 22deg HFOV\r\n" ++
            "#    radius\taxpos\tN\taperture\r\n" ++
            "29.475\t3.76\t1.67\t25.2\r\n" ++
            "84.83\t0.12\t1\t25.2\r\n" ++
            "19.275\t4.025\t1.67\t23\r\n" ++
            "40.77\t3.275\t1.699\t23\r\n" ++
            "12.75\t5.705\t1\t18\r\n" ++
            "0\t4.5\t0\t17.1\r\n" ++
            "-14.495\t1.18\t1.603\t17\r\n" ++
            "40.77\t6.065\t1.658\t20\r\n" ++
            "-20.385\t0.19\t1\t20\r\n" ++
            "437.065\t3.22\t1.717\t20\r\n" ++
            "-39.73\t0\t1\t20\r\n";
        const params = try parseLensDat(alloc, dgauss_dat);
        defer alloc.free(params);
        try t.expectEqual(@as(usize, 44), params.len);

        var dcam = try Camera.initRealisticFromParams(alloc, &id_xf, &film, 0.0, 1.0, -1, params, 5.0, 20.0);
        defer dcam.deinit(alloc);
        try t.expectEqual(@as(usize, 11), dcam.elements.len);
        try t.expectApproxEqAbs(@as(Float, 0.050), dcam.focal_length_approx, 0.005);

        var passed: usize = 0;
        var rng = PbrtRNG.init(99, 101);
        for (0..64) |_| {
            const s = CameraSample{
                .p_film = Vec2.init(160.0, 120.0),
                .p_lens = Vec2.init(@floatCast(rng.nextF32()), @floatCast(rng.nextF32())),
                .time = 0.5,
                .filter_weight = 1.0,
            };
            var dr: Ray = .{};
            if (dcam.generateRay(s, &w, &dr) > 0.0) {
                passed += 1;
                try t.expectApproxEqAbs(@as(Float, 1.0), dr.d.len(), 1e-5);
                try t.expect(dr.d.z > 0.8);
            }
        }
        try t.expect(passed >= 32);

        var drd: RayDiff = .{};
        try t.expect(dcam.generateRayDifferential(cs, &w, &drd) > 0.0 and drd.has_diffs);
    }
}

test "Camera minimum differentials, crop window EXR dataWindow, wide Mitchell, and GBuffer/Spectral edge cases" {
    const t = std.testing;
    const alloc = t.allocator;

    // 1. 517x363 EqualArea SphericalCamera minimum differentials oracle check
    {
        const box = Filter.initBox(Vec2.init(0.5, 0.5));
        const cfg = FilmConfig.default(517, 363);
        var film = try Film.init(alloc, &cfg, &box);
        defer film.deinit(alloc);

        const id = AnimatedTransform.static(Transform.identity());
        var cam = Camera.initSpherical(&id, &film, 0.0, 1.0, -1, .equal_area);
        defer cam.deinit(alloc);

        var w = spec.sampleVisibleWavelengths(0.5);
        var best_x = Vec3.splat(types.inf);
        var best_y = Vec3.splat(types.inf);
        for (0..512) |step| {
            const tf = @as(Float, @floatFromInt(step)) / 511.0;
            const probe = CameraSample{
                .p_film = Vec2.init(tf * 517.0, tf * 363.0),
                .p_lens = Vec2.init(0.5, 0.5),
                .time = 0.5,
                .filter_weight = 1.0,
            };
            var aux: RayDiff = .{};
            try t.expect(cam.generateRayDifferential(probe, &w, &aux) > 0.0 and aux.has_diffs);
            const d = aux.ray.d.norm();
            const f = Frame.fromZ(d);
            const base = f.toLocal(d);
            const dx = f.toLocal(aux.rx_d.norm()).norm().sub(base);
            const dy = f.toLocal(aux.ry_d.norm()).norm().sub(base);
            if (dx.len() < best_x.len()) best_x = dx;
            if (dy.len() < best_y.len()) best_y = dy;
        }
        try t.expectApproxEqAbs(@as(Float, 0.0), cam.min_dir_diff_x.sub(best_x).len(), 1e-8);
        try t.expectApproxEqAbs(@as(Float, 0.0), cam.min_dir_diff_y.sub(best_y).len(), 1e-8);
    }

    // 2. Wide Mitchell filter negative-lobe parity (129x2 -> 4128x64)
    {
        var wide = try Filter.initMitchell(alloc, Vec2.init(129.0, 2.0), 1.0 / 3.0, 1.0 / 3.0);
        defer wide.deinit(alloc);
        try t.expectEqual(@as(i32, 4128), wide.sampler.nx);
        try t.expectEqual(@as(i32, 64), wide.sampler.ny);
        const lobe = wide.sample(Vec2.init(0.01, 0.5));
        if (!types.float_as_double) {
            try t.expectApproxEqAbs(@as(Float, -91.549408), lobe.p.x, 2e-5);
        } else {
            try t.expectApproxEqAbs(@as(Float, -91.5495987), lobe.p.x, 1e-3);
        }
        try t.expectApproxEqAbs(@as(Float, -5.96046448e-08), lobe.p.y, 2e-5);
        try t.expectApproxEqAbs(@as(Float, -73.8430481), lobe.weight, 1e-4);
    }

    // 3. Crop window + non-zero pixel_bounds + EXR dataWindow/displayWindow + toImage
    {
        const box = Filter.initBox(Vec2.init(0.5, 0.5));
        var cfg = FilmConfig.default(32, 32);
        cfg.pixel_bounds = Bounds2i.empty();
        cfg.crop_window = Bounds2.init(Vec2.init(0.25, 0.25), Vec2.init(0.75, 0.75));
        cfg.colorspace_id = .rec2020;
        cfg.write_fp16 = true;
        var film = try Film.init(alloc, &cfg, &box);
        defer film.deinit(alloc);

        try t.expectEqual(@as(i32, 8), film.pixel_bounds.pmin.x);
        try t.expectEqual(@as(i32, 8), film.pixel_bounds.pmin.y);
        try t.expectEqual(@as(i32, 24), film.pixel_bounds.pmax.x);
        try t.expectEqual(@as(i32, 24), film.pixel_bounds.pmax.y);
        try t.expectEqual(@as(i32, 16), film.width);
        try t.expectEqual(@as(i32, 16), film.height);

        const swl = film.sampleWavelengths(0.5);
        // Out-of-bounds pixel ignored; in-bounds pixel clamped to FP16 max (65504)
        film.addSample(Point2i.init(2, 2), spec.specSplat(1.0), &swl, null, 1.0);
        film.addSample(Point2i.init(10, 12), spec.specSplat(1e6), &swl, null, 1.0);
        try t.expectEqual(@as(Float, 0.0), film.getPixelRgb(Point2i.init(2, 2), 1.0).y);

        var img = try film.toImage(alloc, 1.0, true);
        defer img.deinit(alloc);
        try t.expectEqual(@as(i32, 16), img.width);
        try t.expectEqual(@as(i32, 16), img.height);
        try t.expectEqual(@as(i32, 8), img.data_x0);
        try t.expectEqual(@as(i32, 32), img.full_w);
        const pf = img.pixels_f32.?;
        const off: usize = ((12 - 8) * 16 + (10 - 8)) * 3;
        try t.expect(pf[off + 1] <= 65504.0 and pf[off + 1] > 0.0);

        const exr_bytes = try film.writeMultichannelExrMem(alloc, 1.0);
        defer alloc.free(exr_bytes);
        var dec = try codec.img_exr.readMem(alloc, exr_bytes);
        defer dec.deinit(alloc);
        try t.expectEqual(@as(i32, 16), dec.width);
        try t.expectEqual(@as(i32, 16), dec.height);
        try t.expectEqual(codec.ImgColorSpace.rec2020, dec.colorspace);
    }

    // 4. GBufferFilm camera-space apply_inverse + SpectralFilm secondary_terminated + Orthographic DOF
    {
        const box = Filter.initBox(Vec2.init(0.5, 0.5));
        var gcfg = FilmConfig.default(4, 4);
        gcfg.kind = .gbuffer;
        gcfg.output_from_render = AnimatedTransform.static(Transform.translate(Vec3.init(1.0, 2.0, 3.0)));
        gcfg.apply_inverse = true;
        var gfilm = try Film.init(alloc, &gcfg, &box);
        defer gfilm.deinit(alloc);

        var si = SurfaceInteraction{};
        si.p = Vec3.init(4.0, 6.0, 8.0);
        si.n = Vec3.init(0.0, 0.0, 1.0);
        si.shading.n = Vec3.init(0.0, 0.0, 1.0);
        si.wo = Vec3.init(0.0, 0.0, 1.0);
        si.dpdx = Vec3.init(0.1, 0.0, 0.25);
        si.dpdy = Vec3.init(0.0, 0.1, -0.5);
        const vs = VisibleSurface.fromSurfaceInteraction(&si, spec.specSplat(0.5));
        const swl = gfilm.sampleWavelengths(0.5);
        gfilm.addSample(Point2i.init(1, 1), spec.specSplat(1.0), &swl, &vs, 1.0);
        const px = &gfilm.gbuf_pixels[1 * 4 + 1];
        // Inverse translate (1,2,3) applied to (4,6,8) -> (3,4,5)
        try t.expectApproxEqAbs(@as(Float, 3.0), px.p_sum.x, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 4.0), px.p_sum.y, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 5.0), px.p_sum.z, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 0.25), px.dzdx_sum, 1e-5);
        try t.expectApproxEqAbs(@as(Float, -0.5), px.dzdy_sum, 1e-5);

        // SpectralFilm terminated secondary wavelengths -> 4x weight in hero bucket
        var scfg = FilmConfig.default(2, 2);
        scfg.kind = .spectral;
        scfg.n_buckets = 16;
        var sfilm = try Film.init(alloc, &scfg, &box);
        defer sfilm.deinit(alloc);
        var sw_term = sfilm.sampleWavelengths(0.25);
        sw_term.terminateSecondary();
        sfilm.addSample(Point2i.init(0, 0), spec.specSplat(2.0), &sw_term, null, 1.5);
        const hero_b: usize = @intCast(sfilm.spectralLambdaToBucket(sw_term.lambda[0]));
        try t.expectApproxEqAbs(@as(f64, 6.0), types.u64ToF64(sfilm.bucket_weights[hero_b].load(.monotonic)), 1e-6);

        // OrthographicCamera with DOF & differentials
        const id_xf = AnimatedTransform.static(Transform.identity());
        const sw = defaultScreenWindow(gfilm.full_resolution, 0.0);
        var ocam = Camera.initOrthographic(&id_xf, &gfilm, 0.0, 1.0, -1, sw, 0.1, 5.0);
        defer ocam.deinit(alloc);
        var rd: RayDiff = .{};
        var sw_m = swl;
        const ow = ocam.generateRayDifferential(.{
            .p_film = Vec2.init(2.0, 2.0),
            .p_lens = Vec2.init(0.7, 0.3),
            .time = 0.5,
        }, &sw_m, &rd);
        try t.expectEqual(@as(Float, 1.0), ow);
        try t.expect(rd.has_diffs);
        try t.expectApproxEqAbs(@as(Float, 1.0), rd.ray.d.len(), 1e-5);
    }
}

test "sensor calibration at the CCT branch points and with D60 output" {
    const Case = struct {
        sensor: []const u8,
        space: ColorSpaceId,
        kelvin: Float,
        index: usize,
        expected: Float,
    };
    const cases = [_]Case{
        .{ .sensor = "cie1931", .space = .srgb, .kelvin = 3200, .index = 0, .expected = if (Float == f64) 0x1.791d3e6d8732cp+1 else 0x1.791d2cp+1 },
        .{ .sensor = "cie1931", .space = .dci_p3, .kelvin = 3998, .index = 3, .expected = if (Float == f64) -0x1.bb2f664e2f0a9p-1 else -0x1.bb2f72p-1 },
        .{ .sensor = "cie1931", .space = .rec2020, .kelvin = 6997, .index = 1, .expected = if (Float == f64) -0x1.641e2af9d9c32p-2 else -0x1.641e2cp-2 },
        .{ .sensor = "cie1931", .space = .aces2065_1, .kelvin = 6996, .index = 8, .expected = if (Float == f64) 0x1.b7ae1c550ac8ep-1 else 0x1.b7ae1p-1 },
        .{ .sensor = "nikon_d850", .space = .srgb, .kelvin = 0, .index = 0, .expected = if (Float == f64) 0x1.04930b19070d6p+2 else 0x1.0492f4p+2 },
        .{ .sensor = "nikon_d850", .space = .aces2065_1, .kelvin = 3200, .index = 2, .expected = if (Float == f64) 0x1.64a844173a9cfp-2 else 0x1.64aap-2 },
        .{ .sensor = "canon_eos_100d", .space = .rec2020, .kelvin = 8000, .index = 1, .expected = if (Float == f64) -0x1.ca9547fddb06p-3 else -0x1.ca9b0ap-3 },
        .{ .sensor = "sony_ilce_9", .space = .dci_p3, .kelvin = 3997, .index = 7, .expected = if (Float == f64) -0x1.41cef68c2b6cbp-1 else -0x1.41ce64p-1 },
    };
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    for (cases) |case| {
        var cfg = FilmConfig.default(1, 1);
        cfg.sensor_name = case.sensor;
        cfg.colorspace_id = case.space;
        cfg.whitebalance = case.kelvin;
        var film = try Film.init(std.testing.allocator, &cfg, &box);
        defer film.deinit(std.testing.allocator);
        const k = case.index;
        try std.testing.expectEqual(case.expected, film.output_rgb_from_sensor_rgb.m[k / 3][k % 3]);
    }
}

test "wide gamut to sRGB matrix coefficients follow v4 ordered FMAs" {
    const to = spec.getColorSpace(.srgb).rgb_from_xyz;
    const p3 = Mat3.mul(to, spec.getColorSpace(.dci_p3).xyz_from_rgb);
    const rec = Mat3.mul(to, spec.getColorSpace(.rec2020).xyz_from_rgb);
    const aces = Mat3.mul(to, spec.getColorSpace(.aces2065_1).xyz_from_rgb);
    const actual = [_]Float{ p3.m[0][2], rec.m[1][0], aces.m[1][2], aces.m[2][0] };
    const expected = if (Float == f64)
        [_]Float{ -0x1.bf52d13e21e10p-54, -0x1.fe36a741198c6p-4, -0x1.7eede544539c7p-4, -0x1.1963c5fd74f96p-6 }
    else
        [_]Float{ -0x1.81192ap-24, -0x1.fe36dep-4, -0x1.7eee0cp-4, -0x1.196408p-6 };
    try std.testing.expectEqualSlices(Float, &expected, &actual);
}

test "film output preserves HDR in PFM and explicit float EXR, and clips only for smaller output formats" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(1, 1);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    film.pixels_in_output_space = true;
    const values = [_]f32{ 131072, 1, 0 };
    for (values, 0..) |v, j| film.rgb_pixels[0].rgb_sum[j].store(types.f64ToU64(v), .monotonic);
    film.rgb_pixels[0].weight_sum.store(types.f64ToU64(1), .monotonic);

    const Case = struct { name: []const u8, fmt: codec.PixelFmt, red: f32, force_float: bool = false };
    for ([_]Case{
        .{ .name = "default.exr", .fmt = .half, .red = 65504 },
        .{ .name = "default.pfm", .fmt = .float, .red = 131072 },
        .{ .name = "sppm.exr", .fmt = .float, .red = 131072, .force_float = true },
        .{ .name = "preview.png", .fmt = .u8, .red = 1 },
        .{ .name = "preview.qoi", .fmt = .u8, .red = 1 },
    }) |c| {
        const path = try std.fs.path.join(t.allocator, &.{ dir, c.name });
        defer t.allocator.free(path);
        if (c.force_float) try film.writeFloatRgb(t.allocator, path, 1) else try film.writeImage(t.allocator, path, 1);
        var img = try codec.readImage(t.allocator, path, .linear, 0);
        defer img.deinit(t.allocator);
        try t.expectEqual(c.fmt, img.fmt);
        try t.expectEqualSlices(f32, &.{ c.red, 1, 0 }, img.pixels_f32.?[0..3]);
    }
    try t.expectEqual(Vec3.init(131072, 1, 0), film.getPixelRgb(.{}, 1));
    try t.expectError(FilmError.EmptyImage, film.writeImage(t.allocator, "", 1));
    try t.expectError(FilmError.EmptyImage, film.writeFloatRgb(t.allocator, "", 1));
}

test "non-EXR film writes convert the stored ACES float image to linear sRGB" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    var cfg = FilmConfig.default(1, 1);
    cfg.colorspace_id = .aces2065_1;
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    film.pixels_in_output_space = true;
    const values = [_]f32{ 0.875, 0.25, 0.0625 };
    for (values, 0..) |v, j| film.rgb_pixels[0].rgb_sum[j].store(types.f64ToU64(v), .monotonic);
    film.rgb_pixels[0].weight_sum.store(types.f64ToU64(1), .monotonic);
    var img = try film.toImage(t.allocator, 1, false);
    defer img.deinit(t.allocator);
    try t.expectEqualSlices(f32, &values, img.pixels_f32.?);
    film.convertImageToSrgb(&img);
    const expected = if (Float == f64)
        [_]f32{ 1.9338981, 0.09242911, 0.0154100675 }
    else
        [_]f32{ 1.9338957, 0.09242928, 0.015410088 };
    try t.expectEqualSlices(f32, &expected, img.pixels_f32.?);
    try t.expectEqual(codec.ImgColorSpace.srgb, img.colorspace);
    try t.expectEqual(Vec3.init(0.875, 0.25, 0.0625), film.getPixelRgb(Point2i.init(0, 0), 1));
}

test "Spectral clamping, strategy film calibration, splat edges and SPPM output space" {
    const t = std.testing;
    const alloc = t.allocator;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const p = Point2i.init(3, 2);
    const cfg = FilmConfig{
        .kind = .spectral,
        .full_resolution = Point2i.init(8, 6),
        .pixel_bounds = Bounds2i.init(p, Point2i.init(6, 4)),
        .n_buckets = 1,
        .lambda_min = 400,
        .lambda_max = 700,
        .max_component_value = 4,
        .sensor_name = "nikon_d850",
        .whitebalance = 3200,
        .write_fp16 = false,
    };
    var film = try Film.init(alloc, &cfg, &box);
    defer film.deinit(alloc);
    var debug = try Film.initMatchingRgb(alloc, &film);
    defer debug.deinit(alloc);
    try t.expect(debug.kind == .rgb and debug.width == 3 and debug.height == 2);
    try t.expect(!debug.write_fp16 and debug.filter.kind == .box);
    try t.expect(debug.max_component_value == 4 and debug.full_resolution.x == 8);
    var w = film.sampleWavelengths(0.25);
    w.terminateSecondary();
    for ([_]Float{ 2, 8 }, [_]Float{ 2, 4 }) |primary, expected| {
        // #315 Inactive components must not influence either clamping path.
        const L = SampledSpectrum{ primary, 1024, 1024, 1024 };
        for ([_]*Film{ &film, &debug }) |f| {
            f.addSample(p, L, &w, null, 1);
            f.addSplat(Vec2.init(3.5, 2.5), L, &w);
        }
        try t.expectEqual(@as(f64, 4), types.u64ToF64(film.bucket_weights[0].load(.monotonic)));
        try t.expectEqual(@as(f64, 4 * expected * spec.cie_y_integral), types.u64ToF64(film.bucket_sums[0].load(.monotonic)));
        try t.expectApproxEqAbs(@as(f64, expected * 300), types.u64ToF64(film.bucket_splats[0].load(.monotonic)), 0.0002);
        try t.expectEqual(film.getPixelRgb(p, 1), debug.getPixelRgb(p, 1));
        film.reset();
        debug.reset();
    }
    w = film.sampleWavelengths(0.25);
    const active = SampledSpectrum{ 2, 8, 0, 0 };
    film.addSample(p, active, &w, null, 1);
    try t.expectEqual(5 * @as(f64, spec.cie_y_integral), types.u64ToF64(film.bucket_sums[0].load(.monotonic)));

    // A box-filter boundary belongs to the pixel to its right and below.
    debug.addSplat(Vec2.init(4, 3), active, &w);
    for (debug.rgb_pixels, 0..) |*pixel, i|
        try t.expectEqual(i == 4, types.u64ToF64(pixel.splat_rgb[1].load(.monotonic)) > 0);
    debug.rgb_pixels[0].rgb_sum[1].store(types.f64ToU64(4), .monotonic);
    debug.rgb_pixels[0].weight_sum.store(types.f64ToU64(2), .monotonic);
    debug.pixels_in_output_space = true;
    try t.expectEqual(Vec3.init(0, 2, 0), debug.getPixelRgb(p, 1));
    debug.reset();
    try t.expect(!debug.pixels_in_output_space);
}

test "GBuffer inverse transform groups z with translation before cancellation" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    var cfg = FilmConfig.default(1, 1);
    cfg.kind = .gbuffer;
    var shear = Transform.identity();
    shear.m.m[1][2] = 1;
    shear.m.m[1][3] = 1;
    shear.m_inv.m[1][2] = -1;
    shear.m_inv.m[1][3] = -1;
    const far_z: Float = if (Float == f32) 0x1p24 else 0x1p53;
    const hit = VisibleSurface{ .set = true, .p = Vec3.init(0, -far_z, far_z) };
    for ([_]bool{ false, true }) |inverse| {
        cfg.apply_inverse = inverse;
        cfg.output_from_render = AnimatedTransform.static(if (inverse) shear.invert() else shear);
        var film = try Film.init(t.allocator, &cfg, &box);
        defer film.deinit(t.allocator);
        const w = film.sampleWavelengths(0.25);
        film.addSample(Point2i.init(0, 0), spec.specSplat(1), &w, &hit, 1);
        try t.expectEqual(@as(Float, if (inverse) 0 else 1), film.gbuf_pixels[0].p_sum.y);
    }
}

const camera_tol: Float = if (Float == f32) 0x1p-15 else 0x1p-44;

fn checkCameraRejection(cam: *const Camera, ray: Ray) !void {
    const pdf = cam.pdfWe(ray);
    try std.testing.expect(pdf.pdf_pos == 0 and pdf.pdf_dir == 0 and cam.we(ray, null)[0] == 0);
}

fn checkCameraRoundTrip(cam: *const Camera, s: CameraSample, pos: Float, dir: Float, we: Float, scale: Float) !void {
    const t = std.testing;
    var ray: Ray = .{};
    try t.expect(cam.generateRay(s, null, &ray) == 1);
    try t.expectEqual(cam.sampleTime(s.time), ray.time);
    const pdf = cam.pdfWe(ray);
    try t.expectApproxEqAbs(pos, pdf.pdf_pos, camera_tol * pos);
    try t.expectApproxEqAbs(dir, pdf.pdf_dir, camera_tol * dir);
    var raster: Vec2 = .{};
    try t.expectApproxEqAbs(we, cam.we(ray, &raster)[0], camera_tol * we);
    try t.expect(raster.sub(s.p_film).len() < camera_tol * 80);
    for ([_]Float{ 2, 11 }) |depth| {
        const wi = cam.sampleWi(ray.at(depth), .{}, ray.time, s.p_lens) orelse return error.ExpectedWi;
        try t.expect(wi.time == ray.time and wi.medium_id == cam.medium_id);
        try t.expect(wi.wi.add(ray.d).len() < camera_tol);
        try t.expect(wi.p_raster.sub(s.p_film).len() < camera_tol * 80);
        try t.expectApproxEqAbs(we, wi.Wi[0], camera_tol * we);
        try t.expectApproxEqAbs(dir, wi.pdf_dir, camera_tol * dir);
        const expected = if (scale == 0) 1 else scale * depth * depth;
        try t.expectApproxEqAbs(expected, wi.pdf, camera_tol * expected);
    }
}

test "orthographic reverse projection cancels coordinates before translation" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(80, 40);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);

    // Camera y = (world y + world z) + 0.6.
    var from_render = Mat4.identity();
    from_render.m[1][2] = 1;
    from_render.m[1][3] = 0.6;
    from_render.m[2][3] = -4;
    const camera_frame = AnimatedTransform.static(Transform.fromMat4(from_render).invert());
    const screen = Bounds2.init(Vec2.init(-1, -1), Vec2.init(1, 1));
    const cam = Camera.initOrthographic(&camera_frame, &film, 0, 1, -1, screen, 0, 4);
    const ray = Ray.init(Vec3.init(0, -4, 4), Vec3.init(0, -1, 1), 0, -1);
    var raster: Vec2 = undefined;
    try t.expectEqual(@as(Float, 0.25), cam.we(ray, &raster)[0]);
    try t.expectEqual(Vec2.init(40, 8), raster);
}

test "Reverse perspective and orthographic densities, rejection and finite-aperture differentials" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(80, 40);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    const id = AnimatedTransform.static(Transform.identity());
    const screen = Bounds2.init(Vec2.init(-1, -2), Vec2.init(3, 1));
    var ray: Ray = .{};
    for ([_]bool{ false, true }) |lens| {
        const s = CameraSample{ .p_film = Vec2.init(76, 19), .p_lens = Vec2.init(0.125, 0.5), .time = 0.25 };
        const off = Bounds2.init(Vec2.init(if (lens) -1 else 0, -1), Vec2.init(if (lens) 1 else 2, 1));
        const cam = Camera.initPerspective(&id, &film, 0.125, 0.625, 7, if (lens) 30 else 90, off, if (lens) 1 else 0, 1);
        try t.expect(cam.generateRay(s, null, &ray) == 1);
        const area: Float = if (lens) 4 * types.fsqr(m.cfTan(vm.radians(15))) else 4;
        const c = ray.d.z;
        const pos: Float = if (lens) types.inv_pi else 1;
        const dir = 1 / (area * c * c * c);
        try checkCameraRoundTrip(&cam, s, pos, dir, pos * dir / c, pos / c);
        try checkCameraRejection(&cam, Ray.init(.{}, Vec3.init(0, 0, -1), 0, -1));
        try checkCameraRejection(&cam, Ray.init(.{}, Vec3.init(4, 0, 1).norm(), 0, -1));
    }

    const s = CameraSample{ .p_film = Vec2.init(60, 20), .p_lens = Vec2.init(0.75, 0.5), .time = 0.25 };
    const parallel = Camera.initOrthographic(&id, &film, 0.125, 0.625, 7, screen, 0, 4);
    try checkCameraRoundTrip(&parallel, s, 1.0 / 12.0, 1, 1.0 / 12.0, 0);
    try checkCameraRejection(&parallel, Ray.init(.{}, Vec3.init(0.01, 0, 1).norm(), 0, -1));
    try t.expect(parallel.sampleWi(Vec3.init(0, 0, -1), .{}, 0, s.p_lens) == null);

    const finite = Camera.initOrthographic(&id, &film, 0.125, 0.625, 7, screen, 0.25, 4);
    const c = Vec3.init(2 - 0.125, -0.5, 4).norm().z;
    const pos = 16 * types.inv_pi;
    const dir = 16 / (12 * c * c * c);
    try checkCameraRoundTrip(&finite, s, pos, dir, pos * dir / c, pos / c);
    var rd: RayDiff = .{};
    try t.expect(finite.generateRayDifferential(s, null, &rd) == 1 and rd.has_diffs);
    for ([_]bool{ false, true }) |y| {
        var neighbor = s;
        neighbor.p_film = s.p_film.add(if (y) Vec2.init(0, 1) else Vec2.init(1, 0));
        try t.expect(finite.generateRay(neighbor, null, &ray) == 1);
        try t.expect(ray.o.sub(if (y) rd.ry_o else rd.rx_o).len() < camera_tol);
        try t.expect(ray.d.sub(if (y) rd.ry_d else rd.rx_d).len() < camera_tol);
    }
    try checkCameraRejection(&finite, Ray.init(Vec3.init(0.5, 0, 0), Vec3.init(0, 0, 1), 0, -1));
}

test "Spherical densities at poles and all sixteen preimages of a one-pixel wide filter" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(80, 40);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    const id = AnimatedTransform.static(Transform.identity());
    for ([_]SphericalMapping{ .equirectangular, .equal_area }) |mapping| {
        const cam = Camera.initSpherical(&id, &film, 0.125, 0.625, 7, mapping);
        for ([_]Vec2{ Vec2.init(7.25, 13.75), Vec2.init(50.125, 33.25), Vec2.init(15.5, 0.0001), Vec2.init(40, 20) }) |p| {
            const s = CameraSample{ .p_film = p, .p_lens = Vec2.init(0.5, 0.5), .time = 0.25 };
            const pdf = if (mapping == .equal_area) types.inv_4pi else 1 / (2 * types.fsqr(types.pi) * m.cfSin(types.pi * (p.y / 40)));
            try checkCameraRoundTrip(&cam, s, 1, pdf, pdf, 1);
        }
        for ([_]Float{ -1, 1 }) |y| {
            const pole = Ray.init(.{}, Vec3.init(0, y, 0), 0, -1);
            if (mapping == .equal_area) try t.expectEqual(types.inv_4pi, cam.we(pole, null)[0]) else try checkCameraRejection(&cam, pole);
        }
        try checkCameraRejection(&cam, Ray.init(Vec3.init(1, 0, 0), Vec3.init(0, 0, 1), 0, -1));
    }
    const wide = Filter.initBox(Vec2.init(2, 2));
    const single_cfg = FilmConfig.default(1, 1);
    var single = try Film.init(t.allocator, &single_cfg, &wide);
    defer single.deinit(t.allocator);
    const cam = Camera.initSpherical(&id, &single, 0.125, 0.625, 7, .equal_area);
    var primary: Ray = .{};
    try t.expect(cam.generateRay(.{ .p_film = Vec2.init(-1.25, -1.125) }, null, &primary) == 1);
    try t.expectEqual(16 * types.inv_4pi, cam.we(primary, null)[0]);
    var seen: [16]Vec2 = undefined;
    for (&seen, 0..) |*p, i| {
        const u = Vec2.init((@as(Float, @floatFromInt(i)) + 0.5) / 16, 0);
        const wi = cam.sampleWi(primary.at(3), .{}, primary.time, u) orelse return error.ExpectedWi;
        for (seen[0..i]) |q| try t.expect(q.sub(wi.p_raster).len() > camera_tol);
        p.* = wi.p_raster;
        var other: Ray = .{};
        try t.expect(cam.generateRay(.{ .p_film = p.* }, null, &other) == 1);
        try t.expect(other.d.sub(primary.d).len() < camera_tol);
    }
}

test "shutter-open camera matrices survive RGB and auxiliary EXR encoding" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    var cfg = FilmConfig.default(2, 1);
    const screen = Bounds2.init(Vec2.init(-1, -1), Vec2.init(1, 1));
    const render_from_world = Transform.translate(Vec3.init(-2, 0, 4));
    const motion = AnimatedTransform.make(
        Transform.translate(Vec3.init(-2, 0, 0)),
        2,
        Transform.translate(Vec3.init(2, 0, 0)),
        6,
    );
    // At shutter open (3), the camera is at x = -1 in the fixed render frame.
    const view = [16]f32{ 1, 0, 0, -1, 0, 1, 0, 0, 0, 0, 1, 4, 0, 0, 0, 1 };
    const ndc = [16]f32{ 0.5, 0, 0, 0, 0, 0.5, 0, 0.5, 0, 0, 0.5, 2.5, 0, 0, 0, 1 };
    for ([_]FilmKind{ .rgb, .gbuffer, .spectral }) |kind| {
        cfg.kind = kind;
        var film = try Film.init(t.allocator, &cfg, &box);
        defer film.deinit(t.allocator);
        try t.expect(film.camera_metadata.world_to_camera == null and film.camera_metadata.world_to_ndc == null);
        const ortho = Camera.initOrthographic(&motion, &film, 3, 5, -1, screen, 0, 4);
        const perspective = Camera.initPerspective(&motion, &film, 3, 5, -1, 90, screen, 0, 4);
        const projection = perspective.metadata(render_from_world).world_to_ndc.?;
        try t.expect(projection[14] == 1 and projection[15] == 4);
        const spherical = Camera.initSpherical(&motion, &film, 3, 5, -1, .equal_area);
        for ([_]*const Camera{ &ortho, &spherical }) |cam| {
            film.camera_metadata = cam.metadata(render_from_world);
            const bytes = try film.writeMultichannelExrMem(t.allocator, 1);
            defer t.allocator.free(bytes);
            var decoded = try codec.img_exr.readMem(t.allocator, bytes);
            defer decoded.deinit(t.allocator);
            const meta = decoded.camera_metadata;
            try t.expectEqual(view, meta.world_to_camera.?);
            if (cam.kind == .orthographic) {
                try t.expectEqual(ndc, meta.world_to_ndc.?);
            } else {
                try t.expect(meta.world_to_ndc == null);
            }
        }
    }
}

test "Crop support tracks moving cameras throughout the shutter interval" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(2, 2));
    var cfg = FilmConfig.default(80, 40);
    cfg.pixel_bounds = Bounds2i.init(Point2i.init(20, 10), Point2i.init(60, 30));
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    const moving = AnimatedTransform.make(
        Transform.compose(Transform.translate(Vec3.init(-1, 2, 3)), Transform.rotateY(15)),
        0,
        Transform.compose(Transform.translate(Vec3.init(3, 1, -1)), Transform.rotateY(-35)),
        1,
    );
    const screen = Bounds2.init(Vec2.init(-1, -2), Vec2.init(3, 1));
    const cameras = [_]Camera{
        Camera.initPerspective(&moving, &film, 0.125, 0.625, 7, 90, screen, 0.5, 4),
        Camera.initOrthographic(&moving, &film, 0.125, 0.625, 7, screen, 0, 4),
        Camera.initOrthographic(&moving, &film, 0.125, 0.625, 7, screen, 0.5, 4),
        Camera.initSpherical(&moving, &film, 0.125, 0.625, 7, .equirectangular),
        Camera.initSpherical(&moving, &film, 0.125, 0.625, 7, .equal_area),
    };
    for (&cameras) |*cam| {
        var ray: Ray = .{};
        var s = CameraSample{ .p_film = Vec2.init(19, 9), .p_lens = Vec2.init(0.25, 0.75), .time = 0.25 };
        try t.expect(cam.generateRay(s, null, &ray) == 1);
        try t.expect(ray.time == 0.25);
        const wi = cam.sampleWi(ray.at(5), .{}, ray.time, s.p_lens) orelse return error.ExpectedWi;
        try t.expect(wi.time == ray.time and wi.p_raster.sub(s.p_film).len() < camera_tol * 80);
        s.p_film = Vec2.init(17, 7);
        try t.expect(cam.generateRay(s, null, &ray) == 1);
        try checkCameraRejection(cam, ray);
        try t.expect(cam.sampleWi(ray.at(5), .{}, ray.time, s.p_lens) == null);
    }
}

test "film aperture masks preserve energy, polygon orientation and Gaussian falloff" {
    const t = std.testing;
    try t.expect(!builtinAperture("star.exr"));
    for ([_][]const u8{ "square", "gaussian", "pentagon", "star" }) |name| {
        try t.expect(builtinAperture(name));
        var camera = Camera{};
        defer camera.deinit(t.allocator);
        try camera.loadAperture(t.allocator, name);
        try t.expectEqual(256, camera.mask_width);
        try t.expectEqual(256, camera.mask_height);
        const mask = camera.aperture_mask;
        var sum: f64 = 0;
        for (mask) |value| sum += value;
        try t.expectApproxEqAbs(@as(f64, std.math.pi / 4.0), sum / @as(f64, @floatFromInt(mask.len)), 2e-5);
        const center = camera.realisticStopTransmission(.{}, 1);
        try t.expect(center > 0 and camera.realisticStopTransmission(Vec3.init(1, 1, 0), 1) == 0);
        if (std.mem.eql(u8, name, "pentagon")) {
            // The top tip reaches y=0.8. The flat base ends above -0.7.
            try t.expect(mask[38 * 256 + 127] > 0 and mask[217 * 256 + 127] == 0);
            try t.expect(camera.mask_radius > 0.8 and camera.mask_radius < 0.82);
        } else if (std.mem.eql(u8, name, "gaussian")) {
            const mid = camera.realisticStopTransmission(Vec3.init(0.5, 0, 0), 1);
            try t.expect(0 < mid and mid < center);
        } else if (std.mem.eql(u8, name, "star")) {
            try t.expect(camera.realisticStopTransmission(Vec3.init(-0.8, 0, 0), 1) > 0);
            try t.expect(camera.realisticStopTransmission(Vec3.init(0.8, 0, 0), 1) == 0);
        }
    }
}

test "Realistic minimum footprint needs a complete aperture probe" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const path = try std.fs.path.join(t.allocator, &.{ dir, "differentials.pfm" });
    defer t.allocator.free(path);

    // A single transparent texel admits an off-center primary ray.
    const header = "Pf\n512 1\n-1\n";
    var pfm = @as([header.len + 512 * 4]u8, @splat(0));
    @memcpy(pfm[0..header.len], header);
    @memcpy(pfm[header.len + 257 * 4 ..][0..4], "\x00\x00\x80\x3f");
    try fs.writeFile(path, &pfm);
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const id = AnimatedTransform.static(Transform.identity());
    const lens = [_]Float{ 50, 5, 1.5, 20, -50, 2, 1, 20, 0, 45, 0, 16 };
    for ([_][2]i32{ .{ 1, 1 }, .{ 1, 128 }, .{ 16, 16 } }) |size| {
        const cfg = FilmConfig.default(size[0], size[1]);
        var film = try Film.init(t.allocator, &cfg, &box);
        defer film.deinit(t.allocator);
        var cam = try Camera.initRealistic(t.allocator, &id, &film, 0, 1, -1, &lens, 2, 16, path);
        defer cam.deinit(t.allocator);
        const w: Float = @floatFromInt(size[0]);
        const h: Float = @floatFromInt(size[1]);
        var sample = CameraSample{ .p_film = .{}, .p_lens = Vec2.init(0.5, 0.5), .time = 0.5 };
        var rd: RayDiff = .{};
        var complete: usize = 0;
        var partial: usize = 0;
        for (0..512) |i| {
            const u = @as(Float, @floatFromInt(i)) / 511;
            sample.p_film = Vec2.init(u * w, u * h);
            if (cam.generateRayDifferential(sample, null, &rd) <= 0) continue;
            if (rd.has_diffs) complete += 1 else partial += 1;
        }
        const d = cam.approximateDpDxy(Vec3.init(0, 0, 2), Vec3.init(0, 0, 1), 0.5, 1);
        if (size[0] == 1) {
            try t.expectEqual(0, complete);
            try t.expectEqual(@as(usize, if (size[1] == 1) 16 else 0), partial);
            sample.p_film = Vec2.init(0.5, 0.5 * h);
            sample.p_lens = Vec2.init(257.0 / 512.0, 0.5);
            try t.expect(cam.generateRayDifferential(sample, null, &rd) > 0 and !rd.has_diffs);
            try t.expect(d.dpdx.len() == 0 and d.dpdy.len() == 0);
        } else {
            try t.expectEqual(15, complete);
            try t.expectEqual(1, partial);
            try t.expectApproxEqAbs(@as(Float, 0.059255), d.dpdx.x, 4e-6);
            try t.expectApproxEqAbs(@as(Float, -0.059237), d.dpdy.y, 4e-6);
            try t.expect(std.math.isFinite(d.dpdx.len()) and std.math.isFinite(d.dpdy.len()));
        }
    }
}

test "Realistic curved lens matches front cap area, cached density and square stop" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    var cfg = FilmConfig.default(80, 40);
    cfg.pixel_bounds = Bounds2i.init(Point2i.init(16, 8), Point2i.init(64, 32));
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    const id = AnimatedTransform.static(Transform.identity());
    const lens = [_]Float{ 50, 5, 1.5, 20, -50, 2, 1, 20, 0, 45, 0, 16 };
    var cam = try Camera.initRealistic(t.allocator, &id, &film, 0.125, 0.625, 7, &lens, 2, 16, "square");
    defer cam.deinit(t.allocator);
    const footprint = cam.approximateDpDxy(Vec3.init(0, 0, 2), Vec3.init(0, 0, 1), 0.25, 1);
    try t.expect(std.math.isFinite(footprint.dpdx.len()) and footprint.dpdx.len() > 0);
    try t.expect(std.math.isFinite(footprint.dpdy.len()) and footprint.dpdy.len() > 0);
    const r: Float = 0.05;
    const a: Float = 0.01;
    const area = 2 * types.pi * r * (r - m.cfSqrt(r * r - a * a));
    const we = @as(Float, @as(f32, @floatCast(types.pi))) / (types.fsqr(film.diagonal_m) * 2 / 5);
    const s = CameraSample{ .p_film = Vec2.init(53, 13), .p_lens = Vec2.init(0.52, 0.68), .time = 0.75 };
    var rd: RayDiff = .{};
    var cached: Float = 0;
    // v4 retains .001f for the film diagonal and the paraxial ray height.
    var probe = s;
    probe.p_lens = Vec2.init(0.5625, 0.625);
    const wt = cam.generateRayDifferentialPdf(probe, null, &rd, &cached);
    try t.expectEqual(if (types.float_as_double) 0x1.8b719ecfd1a87p-4 else 0x1.8b70e4p-4, rd.ray.d.x);
    try t.expectEqual(if (types.float_as_double) 0x1.62fcb724e26eep-3 else 0x1.62fb78p-3, wt);
    try t.expectEqual(if (types.float_as_double) 0x1.750a6de1d3cdbp+3 else 0x1.750bbep+3, cached);
    const weight = cam.generateRayDifferentialPdf(s, null, &rd, &cached);
    try t.expect(weight > 0 and cached > 0);
    var raster: Vec2 = .{};
    try t.expectApproxEqAbs(we, cam.we(rd.ray, &raster)[0], camera_tol * we);
    try t.expect(raster.sub(s.p_film).len() < camera_tol * 80);
    const pdf = cam.pdfWe(rd.ray);
    try t.expectApproxEqAbs(1 / area, pdf.pdf_pos, camera_tol / area);
    try t.expectApproxEqAbs(cached, pdf.pdf_dir, camera_tol * cached);
    const o = rd.ray.o;
    const n = Vec3.init(o.x, o.y, m.cfSqrt(r * r - o.x * o.x - o.y * o.y)).div(r);
    try t.expectApproxEqAbs(weight, we * n.dot(rd.ray.d) / (pdf.pdf_pos * pdf.pdf_dir), camera_tol * weight);
    try checkCameraRejection(&cam, Ray.init(o, rd.ray.d.neg(), rd.ray.time, 7));
    try checkCameraRejection(&cam, Ray.init(rd.ray.at(1), rd.ray.d, rd.ray.time, 7));
    const target = Vec3.init(-0.12, -0.12, 2);
    const wi = cam.sampleWi(target, .{}, 0.25, Vec2.init(0.75, 0.75)) orelse return error.ExpectedWi;
    try t.expectApproxEqAbs(we, wi.Wi[0], camera_tol * we);
    try t.expect(wi.pdf_dir > 0);
    try t.expect(cam.sampleWi(target, .{}, 0.25, Vec2.init(0.85, 0.85)) == null);
}

test "rectangular filter support, triangle quantiles and negative Mitchell lobes" {
    const t = std.testing;
    const radius = Vec2.init(2, 1);
    const box = Filter.initBox(radius);
    const triangle = Filter.initTriangle(radius);
    var mitchell = try Filter.initMitchell(t.allocator, radius, 0, 0.5);
    defer mitchell.deinit(t.allocator);
    try t.expect(box.getIntegral() == 8);
    try t.expect(box.eval(Vec2.init(-2, 1)) == 1);
    try t.expect(box.eval(Vec2.init(2, -1.125)) == 0);
    const uniform = box.sample(Vec2.init(0.25, 0.75));
    try t.expect(uniform.p.x == -1 and uniform.p.y == 0.5 and uniform.weight == 1);
    try t.expect(triangle.getIntegral() == 4);
    try t.expect(triangle.eval(Vec2.init(-1, 0.5)) == 0.5);
    try t.expect(triangle.eval(Vec2.init(2, 0)) == 0);
    const tent = triangle.sample(Vec2.init(0.125, 0.875));
    try t.expect(tent.p.x == -1 and tent.p.y == 0.5 and tent.weight == 1);
    // B=0, C=1/2 is Catmull-Rom. At 3/4 radius its one-dimensional value is -1/16.
    try t.expect(mitchell.getIntegral() == 0.5);
    try t.expect(mitchell.eval(.{}) == 1);
    try t.expect(mitchell.eval(Vec2.init(-1.5, 0)) == -0.0625);
    try t.expect(mitchell.eval(Vec2.init(1.5, -0.75)) == 1.0 / 256.0);
    try t.expect(mitchell.eval(Vec2.init(2, 0)) == 0);
}

test "animated inverse rays clamp to the shutter and preserve direction, time and medium" {
    const t = std.testing;
    const id = Quaternion.identity().toTransform();
    const start = id.compose(Transform.translate(Vec3.init(-2, 2, 0)));
    const end = Transform.translate(Vec3.init(6, -2, 0));
    const at = AnimatedTransform.make(start, 1, end, 3);
    const times = [_]Float{ -1, 1, 1.5, 2, 3, 4 };
    const x = [_]Float{ -1, -1, 1, 3, 7, 7 };
    const y = [_]Float{ 4, 4, 3, 2, 0, 0 };
    for (times, x, y) |time, wx, wy| {
        const input = Ray.init(Vec3.init(1, 2, 0), Vec3.init(0, 0, 2), time, 17);
        const world = at.applyRay(input);
        try t.expectEqual(Vec3.init(wx, wy, 0), world.o);
        try t.expectEqual(input.d, world.d);
        try t.expectEqual(input, at.applyInvRay(world));
    }
}

test "wide Rec.2020 crop preserves EXR metadata and converts the weighted corners to sRGB for PFM" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    var cfg = FilmConfig.default(130, 130);
    cfg.pixel_bounds = .{ .pmin = Point2i.init(1, 1), .pmax = Point2i.init(129, 129) };
    cfg.colorspace_id = .rec2020;
    cfg.write_fp16 = false;
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    film.spp = 16;
    const swl = SampledWavelengths{ .lambda = spec.specSplat(555), .pdf = spec.specSplat(1) };
    film.addSample(Point2i.init(1, 1), spec.specSplat(1), &swl, null, 2);
    film.addSample(Point2i.init(128, 128), spec.specSplat(1), &swl, null, 1);
    film.addSample(Point2i.init(128, 128), spec.specZero(), &swl, null, 1);
    film.addSample(Point2i.init(129, 1), spec.specSplat(10), &swl, null, 1);

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    // CIE XYZ at 555 nm, in linear Rec.2020 (EXR) and linear sRGB (PFM).
    const expected = [_][3]f32{ .{ 0.52189, 1.27518, -0.02832 }, .{ 0.119292, 1.37991, -0.169417 } };
    for ([_][]const u8{ "crop.exr", "crop.pfm" }, expected, 0..) |name, rgb, i| {
        const path = try std.fs.path.join(t.allocator, &.{ dir, name });
        defer t.allocator.free(path);
        try film.writeImage(t.allocator, path, 1);
        var img = try codec.readImage(t.allocator, path, .linear, 0);
        defer img.deinit(t.allocator);
        try t.expectEqual(128, img.width);
        try t.expectEqual(128, img.height);
        try t.expectEqual(3, img.n_channels);
        try t.expectEqual(@as(codec.ImgColorSpace, if (i == 0) .rec2020 else .srgb), img.colorspace);
        if (i == 0) {
            try t.expect(img.data_x0 == 1 and img.data_y0 == 1 and img.data_x1 == 129 and img.data_y1 == 129);
            try t.expect(img.full_w == 130 and img.full_h == 130 and img.spp == 16);
        }
        const pixels = img.pixels_f32 orelse return error.TestUnexpectedResult;
        const last = (128 * 128 - 1) * 3;
        for (rgb, 0..) |v, ch| {
            try t.expectApproxEqAbs(v, pixels[ch], 1e-3);
            try t.expectApproxEqAbs(v * 0.5, pixels[last + ch], 1e-3);
        }
        try t.expect(std.mem.allEqual(f32, pixels[3..last], 0));
    }
}

test "perspective footprints scale and saturate with missing or parallel differential rays" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(100, 100);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    const screen = defaultScreenWindow(film.full_resolution, 0);
    var cam = Camera.initPerspective(null, &film, 0, 1, -1, 10, screen, 0, 10);
    defer cam.deinit(t.allocator);

    const hit = SurfaceInteraction{
        .p = Vec3.init(0, 0, 5),
        .n = Vec3.init(0, 0, -1),
        .time = 0.5,
        .dpdu = Vec3.init(1, 0, 0),
        .dpdv = Vec3.init(0, 1, 0),
    };
    const base = cam.approximateDpDxy(hit.p, hit.n, hit.time, 1);
    // The minimum over the film is slightly smaller than a pixel at the center.
    const size = 2 * m.cfTan(vm.radians(5)) * hit.p.z / 100;
    try t.expectApproxEqAbs(size, base.dpdx.len(), 0.03 * size);
    try t.expectApproxEqAbs(size, base.dpdy.len(), 0.03 * size);
    const missing = RayDiff{};
    const parallel = RayDiff{ .has_diffs = true, .rx_d = Vec3.init(1, 0, 0), .ry_d = Vec3.init(0, 1, 1) };
    for ([_]i32{ 1, 16, 64, 256 }, [_]Float{ 1, 0.25, 0.125, 0.125 }) |count, scale| {
        const dx = base.dpdx.scale(scale);
        const dy = base.dpdy.scale(scale);
        for ([_]?*const RayDiff{ null, &missing, &parallel, null }, 0..) |rd, i| {
            var si = hit;
            if (i == 3)
                approximateDifferentials(&si, &cam, scale)
            else
                computeDifferentials(&si, rd, &cam, count, false);
            try t.expectEqual(dx, si.dpdx);
            try t.expectEqual(dy, si.dpdy);
            try t.expect(si.dudx == dx.x and si.dvdx == dx.y and si.dudy == dy.x and si.dvdy == dy.y);
        }
    }
}

test "orthographic animated screen window preserves world and camera origins and pixel spacing" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(80, 40);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    // CameraWorld uses the camera's midpoint (3, 3, 2) as its origin.
    const world_from_render = Transform.translate(Vec3.init(3, 3, 2));
    const rotation = Transform.rotateY(90);
    const moving = AnimatedTransform.make(
        Transform.compose(Transform.translate(Vec3.init(-2, -1, 1)), rotation),
        0,
        Transform.compose(Transform.translate(Vec3.init(2, 1, -1)), rotation),
        1,
    );
    const screen = Bounds2.init(Vec2.init(-1, -2), Vec2.init(3, 1));
    var cam = Camera.initOrthographic(&moving, &film, 0, 1, -1, screen, 0, 10);
    defer cam.deinit(t.allocator);
    for ([_]Float{ 0, 0.25, 0.5, 1 }) |time| {
        const s = CameraSample{ .p_film = Vec2.init(20, 30), .p_lens = Vec2.init(0.5, 0.5), .time = time };
        var rd: RayDiff = .{};
        try t.expect(cam.generateRayDifferential(s, null, &rd) == 1 and rd.has_diffs);
        const world = Vec3.init(1 + 4 * time, 2 + 2 * time - 1.25, 3 - 2 * time);
        const origin = world_from_render.applyInvPoint(world);
        try t.expectEqual(time, rd.ray.time);
        try t.expect(world_from_render.applyPoint(rd.ray.o).sub(world).len() < 1e-6);
        try t.expect(rd.ray.o.sub(origin).len() < 1e-6);
        try t.expect(rd.ray.d.sub(Vec3.init(1, 0, 0)).len() < 1e-6);
        const local = moving.applyInvPoint(origin, time);
        try t.expect(local.sub(Vec3.init(0, -1.25, 0)).len() < 1e-6);
        try t.expect(rd.rx_o.sub(origin.add(Vec3.init(0, 0, -0.05))).len() < 1e-6);
        try t.expect(rd.ry_o.sub(origin.add(Vec3.init(0, -0.075, 0))).len() < 1e-6);
    }
}

test "spherical camera mappings cover both hemispheres and sort the shutter times" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = FilmConfig.default(80, 40);
    var film = try Film.init(t.allocator, &cfg, &box);
    defer film.deinit(t.allocator);
    for ([_]SphericalMapping{ .equirectangular, .equal_area }) |mapping| {
        var cam = Camera.initSpherical(null, &film, 0.75, 0.25, -1, mapping);
        defer cam.deinit(t.allocator);
        try t.expect(cam.sampleTime(0) == 0.25 and cam.sampleTime(1) == 0.75);
        var s = CameraSample{ .p_film = Vec2.init(40, 20), .p_lens = Vec2.init(0.5, 0.5), .time = 0.25 };
        var ray: Ray = .{};
        try t.expect(cam.generateRay(s, null, &ray) == 1);
        const axis = if (mapping == .equirectangular) Vec3.init(-1, 0, 0) else Vec3.init(0, 1, 0);
        try t.expect(ray.d.sub(axis).len() < 1e-6);
        var sum = Vec3.zero();
        for (0..16) |iy| {
            const y = @as(Float, @floatFromInt(iy)) + 0.5;
            for (0..32) |ix| {
                const x = @as(Float, @floatFromInt(ix)) + 0.5;
                s.p_film = Vec2.init(x * 2.5, y * 2.5);
                var rd: RayDiff = .{};
                try t.expect(cam.generateRay(s, null, &ray) == 1);
                try t.expect(cam.generateRayDifferential(s, null, &rd) == 1 and rd.has_diffs);
                try t.expect(ray.time == 0.375 and rd.ray.time == ray.time);
                try t.expectEqual(ray.d, rd.ray.d);
                try t.expectApproxEqAbs(@as(Float, 1), ray.d.len(), 1e-5);
                if (mapping == .equirectangular)
                    try t.expectApproxEqAbs(m.cfCos(types.pi * y / 16), ray.d.y, 1e-6);
                sum = sum.add(ray.d);
            }
        }
        try t.expect(sum.len() / 512 < 1e-5);
    }
}

test "film output reports open and write failures before a clean PFM or EXR retry" {
    const t = std.testing;
    const box = Filter.initBox(Vec2.init(0.5, 0.5));
    const swl = SampledWavelengths{ .lambda = spec.specSplat(555), .pdf = spec.specSplat(1) };
    const cases = [_]struct { kind: FilmKind, name: []const u8 }{
        .{ .kind = .rgb, .name = "film.pfm" },
        .{ .kind = .rgb, .name = "film.exr" },
        .{ .kind = .gbuffer, .name = "gbuffer.exr" },
        .{ .kind = .spectral, .name = "spectral.exr" },
    };
    for (cases) |case| {
        var cfg = FilmConfig.default(5, 4);
        cfg.kind = case.kind;
        cfg.pixel_bounds = .{ .pmin = Point2i.init(2, 1), .pmax = Point2i.init(4, 3) };
        cfg.write_fp16 = false;
        var film = try Film.init(t.allocator, &cfg, &box);
        defer film.deinit(t.allocator);
        film.spp = 7;
        var expected: [4][3]f32 = undefined;
        for (&expected, 0..) |*value, i| {
            const p = Point2i.init(@intCast(2 + i % 2), @intCast(1 + i / 2));
            film.addSample(p, spec.specSplat(@floatFromInt(i + 1)), &swl, null, 2);
            const rgb = film.getPixelRgb(p, 1);
            value.* = .{ @floatCast(rgb.x), @floatCast(rgb.y), @floatCast(rgb.z) };
        }
        try t.expect(expected[0][1] > 0 and expected[3][1] > expected[0][1]);

        const io = fs.defaultIo();
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var buf: [4096]u8 = undefined;
        const dir = buf[0..try tmp.dir.realPath(io, &buf)];
        const path = try std.fs.path.join(t.allocator, &.{ dir, "output", case.name });
        defer t.allocator.free(path);
        try t.expectError(error.FileNotFound, film.writeImage(t.allocator, path, 1));
        if (case.kind != .spectral)
            try t.expectError(error.FileNotFound, film.writeFloatRgb(t.allocator, path, 1));
        try tmp.dir.createDir(io, "output", .default_dir);
        if (@import("builtin").os.tag == .linux and fs.fileExists("/dev/full")) {
            // Keep the extension for format dispatch. /dev/full opens normally
            // but rejects the encoded bytes with ENOSPC.
            try std.Io.Dir.symLinkAbsolute(io, "/dev/full", path, .{});
            try t.expectError(error.NoSpaceLeft, film.writeImage(t.allocator, path, 1));
            try std.Io.Dir.deleteFileAbsolute(io, path);
        }
        try film.writeImage(t.allocator, path, 1);
        var img = try codec.readImage(t.allocator, path, .linear, 0);
        defer img.deinit(t.allocator);
        const channels: usize = switch (case.kind) {
            .rgb => 3,
            .gbuffer => 25,
            .spectral => @intCast(3 + cfg.n_buckets),
        };
        try t.expect(img.width == 2 and img.height == 2 and img.n_channels == channels);
        const pixels = img.pixels_f32 orelse return error.TestUnexpectedResult;
        for (&expected, 0..) |*rgb, i| try t.expectEqualSlices(f32, rgb, pixels[i * channels ..][0..3]);
        if (std.mem.endsWith(u8, case.name, ".exr")) {
            try t.expect(img.full_w == 5 and img.full_h == 4 and img.spp == 7);
            try t.expect(img.data_x0 == 2 and img.data_y0 == 1 and img.data_x1 == 4 and img.data_y1 == 3);
        }
    }
}
