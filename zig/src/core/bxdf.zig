// zig/src/core/bxdf.zig — Microfacet Optics, Fresnel & Complete pbrt-v4 BxDF Suite.
// Zero-CRT pure Zig 0.17.1 with #551 CoatedDiffuse/Conductor MIS, Regularize(),
// dispersive Dielectric + terminateSecondary(), 4-lobe SIMD HairBxDF, NormalizedFresnel & MeasuredBxDF (RGL).
// Exact pbrt-v4 & c/ parity (both FP32 and FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const fs = @import("../sys/fs.zig");
const vm = @import("vecmath.zig");
const spec = @import("spectrum.zig");
const spec_data = @import("../data/spectrum_data.zig");
const sampling = @import("sampling.zig");

const Float = types.Float;
const Float4 = types.Float4;
const FloatMask4 = types.FloatMask4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const PbrtRNG = vm.PbrtRNG;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const PiecewiseLinear2D = sampling.PiecewiseLinear2D;

inline fn fastExpFloat(x: Float) Float {
    return vm.fastExp(x);
}

// ============================================================================
// 1. Reflect, Refract, Fresnel & Fresnel Moments
// ============================================================================

pub inline fn reflect(wo: Vec3, n: Vec3) Vec3 {
    return n.scale(2.0 * Vec3.dot(wo, n)).sub(wo);
}

pub inline fn refract(wi: Vec3, n_in: Vec3, eta_in: Float, etap_out: ?*Float, wt_out: ?*Vec3) bool {
    var eta = eta_in;
    var n = n_in;
    var cos_theta_i = Vec3.dotNormal(wi, n);
    if (cos_theta_i < 0.0) {
        eta = 1.0 / eta;
        cos_theta_i = -cos_theta_i;
        n = n.neg();
    }
    const sin2_theta_i = types.fmax(0.0, (1.0 - types.fsqr(cos_theta_i)));
    const sin2_theta_t = sin2_theta_i / (eta * eta);
    if (sin2_theta_t >= 1.0) return false;
    const cos_theta_t = m.cfSqrt(1.0 - sin2_theta_t);
    if (wt_out) |wt| {
        const k = cos_theta_i / eta - cos_theta_t;
        wt.* = wi.neg().div(eta).add(n.scale(k));
    }
    if (etap_out) |ep| ep.* = eta;
    return true;
}

pub inline fn frDielectric(cos_theta_i_in: Float, eta_in: Float) Float {
    var cos_theta_i = types.fclamp(cos_theta_i_in, -1.0, 1.0);
    var eta = eta_in;
    if (cos_theta_i < 0.0) {
        eta = 1.0 / eta;
        cos_theta_i = -cos_theta_i;
    }
    // Match Refract at the critical angle. Multiplying by the squared
    // reciprocal can change total internal reflection in either direction.
    const sin2_t = (1.0 - types.fsqr(cos_theta_i)) / types.fsqr(eta);
    if (sin2_t >= 1.0) return 1.0;
    const cos_t = m.cfSafeSqrt(1.0 - sin2_t);
    const eci = eta * cos_theta_i;
    const r_parl = (eci - cos_t) / (eci + cos_t);
    const ect = eta * cos_t;
    const r_perp = (cos_theta_i - ect) / (cos_theta_i + ect);
    return (types.fsqr(r_parl) + types.fsqr(r_perp)) / 2.0;
}

// v4 pstd::complex divides first and takes the norm of the quotient.
// Moving the norm across the division or using a real-only Fresnel
// identity loses weak absorption at the critical angle.
inline fn complexRatioNorm(nr: Float, ni: Float, dr: Float, di: Float) Float {
    const scale = 1.0 / (dr * dr + di * di);
    const re = scale * (nr * dr + ni * di);
    const im = scale * (ni * dr - nr * di);
    return re * re + im * im;
}

inline fn complexRatioNorm4(nr: Float4, ni: Float4, dr: Float4, di: Float4) Float4 {
    const ones: Float4 = @splat(1.0);
    const scale = ones / (dr * dr + di * di);
    const re = scale * (nr * dr + ni * di);
    const im = scale * (ni * dr - nr * di);
    return re * re + im * im;
}

pub fn frComplexScalar(cos_theta_i: Float, eta: Float, k: Float) Float {
    const c = types.fclamp(cos_theta_i, 0.0, 1.0);
    const sin2_i = 1.0 - c * c;
    const e2_r = eta * eta - k * k;
    const e2_i = eta * k + k * eta;
    const scale = 1.0 / (e2_r * e2_r + e2_i * e2_i);
    const zero: Float = 0.0;
    const zr = 1.0 - scale * (sin2_i * e2_r + zero * e2_i);
    const zi = zero - scale * (zero * e2_r - sin2_i * e2_i);

    // Principal square root of 1 - sin^2(theta_t), including the
    // negative-real half plane and the zero returned by pstd::sqrt.
    const mag = m.cfSqrt(zr * zr + zi * zi);
    const t1 = m.cfSqrt(0.5 * (mag + m.cfFabs(zr)));
    var ct_r: Float = 0.0;
    var ct_i: Float = 0.0;
    if (mag != 0.0) {
        const t2 = 0.5 * zi / t1;
        ct_r = if (zr >= 0.0) t1 else m.cfFabs(t2);
        ct_i = if (zr >= 0.0) t2 else m.cfCopysign(t1, zi);
    }
    const ec_r = eta * c;
    const ec_i = k * c;
    const ect_r = eta * ct_r - k * ct_i;
    const ect_i = eta * ct_i + k * ct_r;
    const rp = complexRatioNorm(ec_r - ct_r, ec_i - ct_i, ec_r + ct_r, ec_i + ct_i);
    const rs = complexRatioNorm(c - ect_r, -ect_i, c + ect_r, ect_i);
    return (rp + rs) * 0.5;
}

/// 4-wide SIMD complex Fresnel over SampledSpectrum, bit-exact with frComplexScalar.
pub fn frComplex(cos_theta_i: Float, eta: SampledSpectrum, k: SampledSpectrum) SampledSpectrum {
    const c_s = types.fclamp(cos_theta_i, 0.0, 1.0);
    const c: Float4 = @splat(c_s);
    const sin2_i: Float4 = @splat(1.0 - c_s * c_s);
    const zero: Float4 = @splat(0.0);
    const half: Float4 = @splat(0.5);
    const one: Float4 = @splat(1.0);

    const e2_r = eta * eta - k * k;
    const e2_i = eta * k + k * eta;
    const scale = one / (e2_r * e2_r + e2_i * e2_i);
    const zr = one - scale * (sin2_i * e2_r + zero * e2_i);
    const zi = zero - scale * (zero * e2_r - sin2_i * e2_i);

    const mag = @sqrt(zr * zr + zi * zi);
    const t1 = @sqrt(half * (mag + @abs(zr)));
    const nonzero = mag != zero;
    const t1_safe = @select(Float, nonzero, t1, one);
    const t2 = half * zi / t1_safe;
    const zr_nonneg = zr >= zero;
    const ct_r = @select(Float, nonzero, @select(Float, zr_nonneg, t1, @abs(t2)), zero);
    const signed_t1 = Float4{
        m.cfCopysign(t1[0], zi[0]),
        m.cfCopysign(t1[1], zi[1]),
        m.cfCopysign(t1[2], zi[2]),
        m.cfCopysign(t1[3], zi[3]),
    };
    const ct_i = @select(Float, nonzero, @select(Float, zr_nonneg, t2, signed_t1), zero);

    const ec_r = eta * c;
    const ec_i = k * c;
    const ect_r = eta * ct_r - k * ct_i;
    const ect_i = eta * ct_i + k * ct_r;
    const rp = complexRatioNorm4(ec_r - ct_r, ec_i - ct_i, ec_r + ct_r, ec_i + ct_i);
    const rs = complexRatioNorm4(c - ect_r, -ect_i, c + ect_r, ect_i);
    return (rp + rs) * half;
}

pub fn fresnelMoment1(eta: Float) Float {
    const eta2 = eta * eta;
    const eta3 = eta2 * eta;
    const eta4 = eta3 * eta;
    const eta5 = eta4 * eta;
    // v4's unsuffixed cubic coefficient promotes the partial sum, but
    // not the individual fourth- and fifth-order products.
    if (eta < 1.0) {
        const partial: Float = @as(Float, 0.45966) - @as(Float, 1.73965) * eta + @as(Float, 3.37668) * eta2;
        const term4: Float = @as(Float, 2.49277) * eta4;
        const term5: Float = @as(Float, 0.68441) * eta5;
        const sum_d: f64 = @as(f64, @floatCast(partial)) - 3.904945 * @as(f64, @floatCast(eta3)) +
            @as(f64, @floatCast(term4)) - @as(f64, @floatCast(term5));
        return @floatCast(sum_d);
    } else {
        return -4.61686 + 11.1136 * eta - 10.4646 * eta2 + 5.11455 * eta3 -
            1.27198 * eta4 + 0.12746 * eta5;
    }
}

pub fn fresnelMoment2(eta: Float) Float {
    const eta2 = eta * eta;
    const eta3 = eta2 * eta;
    const eta4 = eta3 * eta;
    const eta5 = eta4 * eta;
    if (eta < 1.0) {
        return 0.27614 - 0.87350 * eta + 1.12077 * eta2 - 0.65095 * eta3 +
            0.07883 * eta4 + 0.04860 * eta5;
    } else {
        const r_eta = 1.0 / eta;
        const r_eta2 = r_eta * r_eta;
        const r_eta3 = r_eta2 * r_eta;
        return -547.033 + 45.3087 * r_eta3 - 218.725 * r_eta2 + 458.843 * r_eta +
            404.557 * eta - 189.519 * eta2 + 54.9327 * eta3 - 9.00603 * eta4 +
            0.63942 * eta5;
    }
}

// ============================================================================
// 2. Trowbridge-Reitz (GGX) Microfacet Distribution
// ============================================================================

pub const TrowbridgeReitz = struct {
    alpha_x: Float = 0.0,
    alpha_y: Float = 0.0,

    pub inline fn roughnessToAlpha(roughness: Float) Float {
        return m.cfSqrt(types.fmax(roughness, 0.0));
    }

    // CPU v4 defines the GGX cutoffs as f32 literals in both precisions.
    pub inline fn init(alpha_x_in: Float, alpha_y_in: Float) TrowbridgeReitz {
        var ax = alpha_x_in;
        var ay = alpha_y_in;
        if (types.fmax(ax, ay) >= @as(f32, 1e-3)) {
            ax = types.fmax(ax, @as(f32, 1e-4));
            ay = types.fmax(ay, @as(f32, 1e-4));
        }
        return .{ .alpha_x = ax, .alpha_y = ay };
    }

    pub inline fn effectivelySmooth(self: TrowbridgeReitz) bool {
        return types.fmax(self.alpha_x, self.alpha_y) < @as(f32, 1e-3);
    }

    pub inline fn isSmooth(self: TrowbridgeReitz) bool {
        return self.effectivelySmooth();
    }

    /// Exact pbrt-v4 TrowbridgeReitzDistribution::Regularize().
    pub inline fn regularize(self: *TrowbridgeReitz) void {
        const lo: Float = @as(f32, 0.1);
        const hi: Float = @as(f32, 0.3);
        if (self.alpha_x < hi) self.alpha_x = types.fclamp(2 * self.alpha_x, lo, hi);
        if (self.alpha_y < hi) self.alpha_y = types.fclamp(2 * self.alpha_y, lo, hi);
    }

    /// Keep v4's angular evaluation: at the pole, z can round to 1 even
    /// when x or y is nonzero. x*x + y*y is then not Sin2Theta(w).
    pub inline fn d(self: TrowbridgeReitz, wm: Vec3) Float {
        const tan2 = vm.tan2Theta(wm);
        const cos4 = types.fsqr(vm.cos2Theta(wm));
        if (m.cfIsinf(tan2) or cos4 < @as(f32, 1e-16)) return 0.0;
        const cx = vm.cosPhi(wm) / self.alpha_x;
        const sy = vm.sinPhi(wm) / self.alpha_y;
        const one_plus_e = 1.0 + tan2 * (cx * cx + sy * sy);
        return 1.0 / (types.pi * self.alpha_x * self.alpha_y * cos4 * types.fsqr(one_plus_e));
    }

    pub inline fn lambda(self: TrowbridgeReitz, w: Vec3) Float {
        const tan2 = vm.tan2Theta(w);
        if (m.cfIsinf(tan2)) return 0.0;
        const cx = vm.cosPhi(w) * self.alpha_x;
        const sy = vm.sinPhi(w) * self.alpha_y;
        const alpha2 = cx * cx + sy * sy;
        return (m.cfSqrt(1.0 + alpha2 * tan2) - 1.0) * 0.5;
    }

    pub inline fn g1(self: TrowbridgeReitz, w: Vec3) Float {
        return 1.0 / (1.0 + self.lambda(w));
    }

    pub inline fn g(self: TrowbridgeReitz, wo: Vec3, wi: Vec3) Float {
        return 1.0 / (1.0 + self.lambda(wo) + self.lambda(wi));
    }

    pub inline fn dWm(self: TrowbridgeReitz, w: Vec3, wm: Vec3) Float {
        return self.g1(w) / vm.absCosTheta(w) * self.d(wm) * m.cfFabs(Vec3.dot(w, wm));
    }

    pub inline fn pdf(self: TrowbridgeReitz, w: Vec3, wm: Vec3) Float {
        return self.dWm(w, wm);
    }

    pub inline fn sampleWm(self: TrowbridgeReitz, w: Vec3, u: Vec2) Vec3 {
        var wh = Vec3.init(self.alpha_x * w.x, self.alpha_y * w.y, w.z).norm();
        if (wh.z < 0.0) wh = wh.neg();

        // Near the pole, keep the tangent orthogonal to wh and +X at normal incidence.
        const t1 = if (wh.z < @as(f32, 0.99999))
            Vec3.cross(Vec3.init(0.0, 0.0, 1.0), wh).norm()
        else
            Vec3.init(wh.z, 0.0, -wh.x).norm();
        const t2 = Vec3.cross(wh, t1);

        const p = sampling.sampleUniformDiskPolar(u);
        const px2 = p.x * p.x;
        const h = m.cfSqrt(types.fmax(0.0, 1.0 - px2));
        const t = (1.0 + wh.z) * 0.5;
        const py = (1.0 - t) * h + t * p.y;

        const p2 = px2 + py * py;
        const pz2 = 1.0 - p2;
        const pz: Float = if (pz2 > 0.0) m.cfSqrt(pz2) else 0.0;
        const nh = t1.scale(p.x).add(t2.scale(py)).add(wh.scale(pz));
        return Vec3.init(self.alpha_x * nh.x, self.alpha_y * nh.y, types.fmax(@as(f32, 1e-6), nh.z)).norm();
    }
};

// ============================================================================
// 3. TransportMode, BxDFReflTransFlags, BxDFFlags & BSDFSample
// ============================================================================

pub const TransportMode = enum(u8) {
    radiance = 0,
    importance = 1,

    pub inline fn flip(self: TransportMode) TransportMode {
        return if (self == .radiance) .importance else .radiance;
    }
};

pub const BxDFReflTransFlags = extern struct {
    bits: u32 = 0,

    pub const unset: BxDFReflTransFlags = .{ .bits = 0 };
    pub const reflection: BxDFReflTransFlags = .{ .bits = 1 << 0 };
    pub const transmission: BxDFReflTransFlags = .{ .bits = 1 << 1 };
    pub const all: BxDFReflTransFlags = .{ .bits = (1 << 0) | (1 << 1) };

    pub inline fn hasReflection(self: BxDFReflTransFlags) bool {
        return (self.bits & reflection.bits) != 0;
    }
    pub inline fn hasTransmission(self: BxDFReflTransFlags) bool {
        return (self.bits & transmission.bits) != 0;
    }
    pub inline fn combine(a: BxDFReflTransFlags, b: BxDFReflTransFlags) BxDFReflTransFlags {
        return .{ .bits = a.bits | b.bits };
    }
    pub inline fn intersect(a: BxDFReflTransFlags, b: BxDFReflTransFlags) BxDFReflTransFlags {
        return .{ .bits = a.bits & b.bits };
    }
    pub inline fn eql(a: BxDFReflTransFlags, b: BxDFReflTransFlags) bool {
        return a.bits == b.bits;
    }
    pub inline fn isUnset(self: BxDFReflTransFlags) bool {
        return self.bits == 0;
    }
};

pub const BxDFFlags = extern struct {
    bits: u32 = 0,

    pub const unset: BxDFFlags = .{ .bits = 0 };
    pub const reflection: BxDFFlags = .{ .bits = 1 << 0 };
    pub const transmission: BxDFFlags = .{ .bits = 1 << 1 };
    pub const diffuse: BxDFFlags = .{ .bits = 1 << 2 };
    pub const glossy: BxDFFlags = .{ .bits = 1 << 3 };
    pub const specular: BxDFFlags = .{ .bits = 1 << 4 };
    pub const diffuse_reflection: BxDFFlags = .{ .bits = (1 << 2) | (1 << 0) };
    pub const diffuse_transmission: BxDFFlags = .{ .bits = (1 << 2) | (1 << 1) };
    pub const glossy_reflection: BxDFFlags = .{ .bits = (1 << 3) | (1 << 0) };
    pub const glossy_transmission: BxDFFlags = .{ .bits = (1 << 3) | (1 << 1) };
    pub const specular_reflection: BxDFFlags = .{ .bits = (1 << 4) | (1 << 0) };
    pub const specular_transmission: BxDFFlags = .{ .bits = (1 << 4) | (1 << 1) };
    pub const all: BxDFFlags = .{ .bits = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) };

    pub inline fn isReflective(self: BxDFFlags) bool {
        return (self.bits & reflection.bits) != 0;
    }
    pub inline fn isTransmissive(self: BxDFFlags) bool {
        return (self.bits & transmission.bits) != 0;
    }
    pub inline fn isDiffuse(self: BxDFFlags) bool {
        return (self.bits & diffuse.bits) != 0;
    }
    pub inline fn isGlossy(self: BxDFFlags) bool {
        return (self.bits & glossy.bits) != 0;
    }
    pub inline fn isSpecular(self: BxDFFlags) bool {
        return (self.bits & specular.bits) != 0;
    }
    pub inline fn isNonSpecular(self: BxDFFlags) bool {
        return (self.bits & (diffuse.bits | glossy.bits)) != 0;
    }
    pub inline fn isUnset(self: BxDFFlags) bool {
        return self.bits == 0;
    }
    pub inline fn matchesReflTrans(self: BxDFFlags, rt: BxDFReflTransFlags) bool {
        return (self.bits & rt.bits) != 0;
    }
    pub inline fn combine(a: BxDFFlags, b: BxDFFlags) BxDFFlags {
        return .{ .bits = a.bits | b.bits };
    }
    pub inline fn intersect(a: BxDFFlags, b: BxDFFlags) BxDFFlags {
        return .{ .bits = a.bits & b.bits };
    }
    pub inline fn eql(a: BxDFFlags, b: BxDFFlags) bool {
        return a.bits == b.bits;
    }
};

pub const BSDFSample = struct {
    f: SampledSpectrum = spec.specZero(),
    wi: Vec3 = .{},
    pdf: Float = 0.0,
    flags: BxDFFlags = BxDFFlags.unset,
    eta: Float = 1.0,
    pdf_is_proportional: bool = false,
    valid: bool = false,

    pub inline fn invalid() BSDFSample {
        return .{};
    }

    pub inline fn make(
        f_val: SampledSpectrum,
        wi: Vec3,
        pdf_val: Float,
        flags_val: BxDFFlags,
        eta: Float,
        pdf_is_proportional: bool,
    ) BSDFSample {
        return .{
            .f = f_val,
            .wi = wi,
            .pdf = pdf_val,
            .flags = flags_val,
            .eta = eta,
            .pdf_is_proportional = pdf_is_proportional,
            .valid = true,
        };
    }
};

// ============================================================================
// 4. Dupuy-Jakob RGL MeasuredBxDFData (.bsdf Binary Tensor File Loader)
// ============================================================================

pub const MeasuredBxDFError = error{
    InvalidHeader,
    InvalidField,
    MissingRequiredField,
    UnsupportedFormat,
    OutOfMemory,
};

const RglField = struct {
    name: []const u8 = &.{},
    dtype: u8 = 0,
    ndim: u16 = 0,
    shape: [6]usize = @splat(0),
    data: []const u8 = &.{},
};

fn rglDtypeSize(dtype: u8) usize {
    return switch (dtype) {
        1, 2 => 1,
        3, 4, 9 => 2,
        5, 6, 10 => 4,
        7, 8, 11 => 8,
        else => 0,
    };
}

fn rglFindField(fields: []const RglField, name: []const u8) ?*const RglField {
    for (fields) |*fld| {
        if (std.mem.eql(u8, fld.name, name)) return fld;
    }
    return null;
}

/// Read validated RGL dtype-10 (little-endian IEEE-754 f32) tensor field into a Float slice.
fn rglReadF32Slice(allocator: std.mem.Allocator, fld: *const RglField) ![]Float {
    var count: usize = 1;
    for (0..fld.ndim) |j| count *= fld.shape[j];
    const dst = try allocator.alloc(Float, count);
    for (0..count) |idx| {
        const bits = std.mem.readInt(u32, fld.data[idx * 4 ..][0..4], .little);
        const vf: f32 = @bitCast(bits);
        dst[idx] = @floatCast(vf);
    }
    return dst;
}

pub const MeasuredBxDFData = struct {
    wavelengths: []Float = &.{},
    isotropic: bool = false,
    ndf: PiecewiseLinear2D = .{},
    sigma: PiecewiseLinear2D = .{},
    vndf: PiecewiseLinear2D = .{},
    luminance: PiecewiseLinear2D = .{},
    spectra: PiecewiseLinear2D = .{},

    pub fn loadMem(allocator: std.mem.Allocator, buf: []const u8) !MeasuredBxDFData {
        if (buf.len < 18) return error.InvalidHeader;
        const magic = "tensor_file\x00";
        if (!std.mem.eql(u8, buf[0..12], magic)) return error.InvalidHeader;
        if (buf[12] != 1 or buf[13] != 0) return error.InvalidHeader;

        const n_fields = std.mem.readInt(u32, buf[14..18], .little);
        if (n_fields == 0 or n_fields > 64) return error.InvalidHeader;

        var fields_buf: [64]RglField = @splat(.{});
        const fields = fields_buf[0..n_fields];
        var pos: usize = 18;

        for (fields) |*fld| {
            if (pos + 2 > buf.len) return error.InvalidField;
            const name_len = std.mem.readInt(u16, buf[pos..][0..2], .little);
            pos += 2;
            if (pos + name_len + 2 + 1 + 8 > buf.len) return error.InvalidField;
            fld.name = buf[pos .. pos + name_len];
            pos += name_len;

            const ndim = std.mem.readInt(u16, buf[pos..][0..2], .little);
            pos += 2;
            const dtype = buf[pos];
            pos += 1;
            const offset = std.mem.readInt(u64, buf[pos..][0..8], .little);
            pos += 8;

            const tsz = rglDtypeSize(dtype);
            if (tsz == 0 or ndim > 6 or pos + @as(usize, ndim) * 8 > buf.len) return error.InvalidField;

            fld.dtype = dtype;
            fld.ndim = ndim;
            var total_bytes: usize = tsz;
            for (0..ndim) |j| {
                const dim_sz = std.mem.readInt(u64, buf[pos..][0..8], .little);
                pos += 8;
                const s_usize = std.math.cast(usize, dim_sz) orelse return error.InvalidField;
                fld.shape[j] = s_usize;
                total_bytes = std.math.mul(usize, total_bytes, s_usize) catch return error.InvalidField;
            }
            const off_usize = std.math.cast(usize, offset) orelse return error.InvalidField;
            if (off_usize > buf.len or total_bytes > buf.len - off_usize) return error.InvalidField;
            fld.data = buf[off_usize .. off_usize + total_bytes];
        }

        const f_theta_i = rglFindField(fields, "theta_i") orelse return error.MissingRequiredField;
        const f_phi_i = rglFindField(fields, "phi_i") orelse return error.MissingRequiredField;
        const f_ndf = rglFindField(fields, "ndf") orelse return error.MissingRequiredField;
        const f_sigma = rglFindField(fields, "sigma") orelse return error.MissingRequiredField;
        const f_vndf = rglFindField(fields, "vndf") orelse return error.MissingRequiredField;
        const f_spectra = rglFindField(fields, "spectra") orelse return error.MissingRequiredField;
        const f_luminance = rglFindField(fields, "luminance") orelse return error.MissingRequiredField;
        const f_wls = rglFindField(fields, "wavelengths") orelse return error.MissingRequiredField;

        if (f_theta_i.ndim != 1 or f_theta_i.dtype != 10 or
            f_phi_i.ndim != 1 or f_phi_i.dtype != 10 or
            f_wls.ndim != 1 or f_wls.dtype != 10 or
            f_ndf.ndim != 2 or f_ndf.dtype != 10 or
            f_sigma.ndim != 2 or f_sigma.dtype != 10 or
            f_vndf.ndim != 4 or f_vndf.dtype != 10 or
            f_luminance.ndim != 4 or f_luminance.dtype != 10 or
            f_spectra.ndim != 5 or f_spectra.dtype != 10)
        {
            return error.UnsupportedFormat;
        }

        const phi_buf = try rglReadF32Slice(allocator, f_phi_i);
        defer allocator.free(phi_buf);
        const theta_buf = try rglReadF32Slice(allocator, f_theta_i);
        defer allocator.free(theta_buf);
        const ndf_buf = try rglReadF32Slice(allocator, f_ndf);
        defer allocator.free(ndf_buf);
        const sigma_buf = try rglReadF32Slice(allocator, f_sigma);
        defer allocator.free(sigma_buf);
        const vndf_buf = try rglReadF32Slice(allocator, f_vndf);
        defer allocator.free(vndf_buf);
        const lum_buf = try rglReadF32Slice(allocator, f_luminance);
        defer allocator.free(lum_buf);
        const spec_buf = try rglReadF32Slice(allocator, f_spectra);
        defer allocator.free(spec_buf);

        var brdf = MeasuredBxDFData{
            .isotropic = (f_phi_i.shape[0] <= 2),
        };
        errdefer brdf.deinit(allocator);

        brdf.wavelengths = try rglReadF32Slice(allocator, f_wls);

        brdf.ndf = try PiecewiseLinear2D.init(
            allocator,
            ndf_buf,
            f_ndf.shape[1],
            f_ndf.shape[0],
            0,
            &.{},
            &.{},
            false,
            false,
        );
        brdf.sigma = try PiecewiseLinear2D.init(
            allocator,
            sigma_buf,
            f_sigma.shape[1],
            f_sigma.shape[0],
            0,
            &.{},
            &.{},
            false,
            false,
        );

        const pres2 = [2]usize{ f_phi_i.shape[0], f_theta_i.shape[0] };
        const pval2 = [2][]const Float{ phi_buf, theta_buf };
        brdf.vndf = try PiecewiseLinear2D.init(
            allocator,
            vndf_buf,
            f_vndf.shape[3],
            f_vndf.shape[2],
            2,
            &pres2,
            &pval2,
            true,
            true,
        );
        brdf.luminance = try PiecewiseLinear2D.init(
            allocator,
            lum_buf,
            f_luminance.shape[3],
            f_luminance.shape[2],
            2,
            &pres2,
            &pval2,
            true,
            true,
        );

        const pres3 = [3]usize{ f_phi_i.shape[0], f_theta_i.shape[0], f_wls.shape[0] };
        const pval3 = [3][]const Float{ phi_buf, theta_buf, brdf.wavelengths };
        brdf.spectra = try PiecewiseLinear2D.init(
            allocator,
            spec_buf,
            f_spectra.shape[4],
            f_spectra.shape[3],
            3,
            &pres3,
            &pval3,
            false,
            false,
        );

        return brdf;
    }

    pub fn loadFile(allocator: std.mem.Allocator, path: []const u8) !MeasuredBxDFData {
        const buf = try fs.readFileAlloc(allocator, path);
        defer allocator.free(buf);
        return loadMem(allocator, buf);
    }

    pub fn deinit(self: *MeasuredBxDFData, allocator: std.mem.Allocator) void {
        if (self.wavelengths.len > 0) allocator.free(self.wavelengths);
        self.ndf.deinit(allocator);
        self.sigma.deinit(allocator);
        self.vndf.deinit(allocator);
        self.luminance.deinit(allocator);
        self.spectra.deinit(allocator);
        self.* = .{};
    }
};

// ============================================================================
// 5. Internal Primitive BxDF Evaluators (reused directly by LayeredBxDF)
// ============================================================================

inline fn diffuseF(r: SampledSpectrum, wo: Vec3, wi: Vec3) SampledSpectrum {
    if (!vm.sameHemisphere(wo, wi)) return spec.specZero();
    return r * spec.specSplat(types.inv_pi);
}

inline fn diffusePdf(wo: Vec3, wi: Vec3, sample_flags: BxDFReflTransFlags) Float {
    if (!sample_flags.hasReflection() or !vm.sameHemisphere(wo, wi)) return 0.0;
    return sampling.cosineHemispherePdf(vm.absCosTheta(wi));
}

inline fn diffuseSampleF(r: SampledSpectrum, wo: Vec3, u: Vec2, sample_flags: BxDFReflTransFlags) BSDFSample {
    if (!sample_flags.hasReflection()) return BSDFSample.invalid();
    var wi = sampling.sampleCosineHemisphere(u);
    if (wo.z < 0.0) wi.z = -wi.z;
    const pdf_val = sampling.cosineHemispherePdf(vm.absCosTheta(wi));
    return BSDFSample.make(r * spec.specSplat(types.inv_pi), wi, pdf_val, BxDFFlags.diffuse_reflection, 1.0, false);
}

fn conductorF(tr: TrowbridgeReitz, eta: SampledSpectrum, k: SampledSpectrum, wo: Vec3, wi: Vec3) SampledSpectrum {
    if (!vm.sameHemisphere(wo, wi) or tr.effectivelySmooth()) return spec.specZero();
    const cos_o = vm.absCosTheta(wo);
    const cos_i = vm.absCosTheta(wi);
    if (cos_o == 0.0 or cos_i == 0.0) return spec.specZero();
    var wm = wi.add(wo);
    const wm_l2 = wm.lenSq();
    if (wm_l2 == 0.0) return spec.specZero();
    wm = wm.div(m.cfSqrt(wm_l2));
    const F = frComplex(Vec3.absDot(wo, wm), eta, k);
    return spec.specSplat(tr.d(wm)) * F * spec.specSplat(tr.g(wo, wi)) / spec.specSplat(4.0 * cos_i * cos_o);
}

fn conductorPdf(tr: TrowbridgeReitz, wo: Vec3, wi: Vec3, sample_flags: BxDFReflTransFlags) Float {
    if (!sample_flags.hasReflection() or !vm.sameHemisphere(wo, wi) or tr.effectivelySmooth()) return 0.0;
    var wm = wo.add(wi);
    const wm_l2 = wm.lenSq();
    if (wm_l2 == 0.0) return 0.0;
    wm = wm.div(m.cfSqrt(wm_l2));
    if (wm.z < 0.0) wm = wm.neg();
    const wo_dot_wm = Vec3.absDot(wo, wm);
    const cos_o = vm.absCosTheta(wo);
    if (wo_dot_wm == 0.0 or cos_o == 0.0) return 0.0;
    return (tr.g1(wo) / cos_o * tr.d(wm) * wo_dot_wm) / (4.0 * wo_dot_wm);
}

fn conductorFAndPdf(
    tr: TrowbridgeReitz,
    eta: SampledSpectrum,
    k: SampledSpectrum,
    wo: Vec3,
    wi: Vec3,
    sample_flags: BxDFReflTransFlags,
    out_pdf: ?*Float,
) SampledSpectrum {
    if (!vm.sameHemisphere(wo, wi) or tr.effectivelySmooth()) {
        if (out_pdf) |p| p.* = 0.0;
        return spec.specZero();
    }
    const cos_o = vm.absCosTheta(wo);
    const cos_i = vm.absCosTheta(wi);
    if (cos_o == 0.0 or cos_i == 0.0) {
        if (out_pdf) |p| p.* = 0.0;
        return spec.specZero();
    }
    var wm = wi.add(wo);
    const wm_l2 = wm.lenSq();
    if (wm_l2 == 0.0) {
        if (out_pdf) |p| p.* = 0.0;
        return spec.specZero();
    }
    wm = wm.div(m.cfSqrt(wm_l2));
    if (wm.z < 0.0) wm = wm.neg();

    const D = tr.d(wm);
    const lam_o = tr.lambda(wo);
    const lam_i = tr.lambda(wi);
    const G = 1.0 / (1.0 + lam_o + lam_i);
    if (out_pdf) |p| {
        if (sample_flags.hasReflection()) {
            const g1_o = 1.0 / (1.0 + lam_o);
            const abs_wom = Vec3.absDot(wo, wm);
            p.* = if (abs_wom > 0.0) ((g1_o / cos_o * D * abs_wom) / (4.0 * abs_wom)) else 0.0;
        } else {
            p.* = 0.0;
        }
    }
    const F = frComplex(Vec3.absDot(wo, wm), eta, k);
    return spec.specSplat(D) * F * spec.specSplat(G) / spec.specSplat(4.0 * cos_i * cos_o);
}

fn conductorSampleF(
    tr: TrowbridgeReitz,
    eta: SampledSpectrum,
    k: SampledSpectrum,
    wo: Vec3,
    u: Vec2,
    sample_flags: BxDFReflTransFlags,
) BSDFSample {
    if (!sample_flags.hasReflection()) return BSDFSample.invalid();
    if (tr.effectivelySmooth()) {
        const wi = Vec3.init(-wo.x, -wo.y, wo.z);
        const cos_i = vm.absCosTheta(wi);
        if (cos_i == 0.0) return BSDFSample.invalid();
        const f_val = frComplex(cos_i, eta, k) / spec.specSplat(cos_i);
        return BSDFSample.make(f_val, wi, 1.0, BxDFFlags.specular_reflection, 1.0, false);
    }
    if (wo.z == 0.0) return BSDFSample.invalid();
    const wm = tr.sampleWm(wo, u);
    const wi = reflect(wo, wm);
    const wo_dot_wm = Vec3.dot(wo, wm);
    if (!vm.sameHemisphere(wo, wi)) return BSDFSample.invalid();

    const cos_o = vm.absCosTheta(wo);
    const cos_i = vm.absCosTheta(wi);
    if (cos_i == 0.0 or cos_o == 0.0) return BSDFSample.invalid();
    const D = tr.d(wm);
    const lam_o = tr.lambda(wo);
    const lam_i = tr.lambda(wi);
    const abs_wom = m.cfFabs(wo_dot_wm);
    const G = 1.0 / (1.0 + lam_o + lam_i);
    const g1_o = 1.0 / (1.0 + lam_o);
    const pdf_val: Float = if (abs_wom > 0.0) ((g1_o / cos_o * D * abs_wom) / (4.0 * abs_wom)) else 0.0;
    const F = frComplex(abs_wom, eta, k);
    const f_val = spec.specSplat(D) * F * spec.specSplat(G) / spec.specSplat(4.0 * cos_i * cos_o);
    return BSDFSample.make(f_val, wi, pdf_val, BxDFFlags.glossy_reflection, 1.0, false);
}

inline fn dielectricFlags(eta: Float, tr: TrowbridgeReitz) BxDFFlags {
    if (eta == 1.0) return BxDFFlags.specular_transmission;
    const rt = BxDFFlags.reflection.combine(BxDFFlags.transmission);
    return rt.combine(if (tr.effectivelySmooth()) BxDFFlags.specular else BxDFFlags.glossy);
}

// f and PDF share the reconstructed half-vector. Sampling must instead
// use the original sampled normal: recovering it from wi loses precision.
inline fn dielectricFAndPdf(
    eta: Float,
    tr: TrowbridgeReitz,
    wo: Vec3,
    wi: Vec3,
    mode: TransportMode,
    sample_flags: BxDFReflTransFlags,
    out_pdf: ?*Float,
) SampledSpectrum {
    if (out_pdf) |p| p.* = 0.0;
    if (eta == 1.0 or tr.effectivelySmooth() or wo.z == 0.0 or wi.z == 0.0) return spec.specZero();
    const is_refl = vm.sameHemisphere(wo, wi);
    const etap: Float = if (is_refl) 1.0 else if (wo.z > 0.0) eta else (1.0 / eta);
    var wm = wo.add(wi.scale(etap));
    const wm_l2 = Vec3.dot(wm, wm);
    if (wm_l2 == 0.0) return spec.specZero();
    wm = wm.div(m.cfSqrt(wm_l2));
    if (wm.z < 0.0) wm = wm.neg();
    const wi_dot = Vec3.dot(wi, wm);
    const wo_dot = Vec3.dot(wo, wm);
    if (wi_dot * wi.z < 0.0 or wo_dot * wo.z < 0.0) return spec.specZero();

    const R = frDielectric(wo_dot, eta);
    const T = 1.0 - R;
    var denom: Float = if (is_refl) 0.0 else types.fsqr(wi_dot + wo_dot / etap);
    if (out_pdf) |p| {
        const pr: Float = if (sample_flags.hasReflection()) R else 0.0;
        const pt: Float = if (sample_flags.hasTransmission()) T else 0.0;
        if (pr + pt > 0.0) {
            if (is_refl and wo_dot != 0.0) {
                p.* = tr.pdf(wo, wm) / (4.0 * m.cfFabs(wo_dot)) * pr / (pr + pt);
            } else if (!is_refl and denom != 0.0) {
                p.* = tr.pdf(wo, wm) * (m.cfFabs(wi_dot) / denom) * pt / (pr + pt);
            }
        }
    }
    if (is_refl) {
        return spec.specSplat(tr.d(wm) * tr.g(wo, wi) * R / m.cfFabs(4.0 * wi.z * wo.z));
    }
    denom = denom * wi.z * wo.z;
    if (denom == 0.0) return spec.specZero();
    var ft = tr.d(wm) * T * tr.g(wo, wi) * m.cfFabs(wi_dot * wo_dot / denom);
    if (mode == .radiance) ft /= types.fsqr(etap);
    return spec.specSplat(ft);
}

fn dielectricF(eta: Float, tr: TrowbridgeReitz, wo: Vec3, wi: Vec3, mode: TransportMode) SampledSpectrum {
    return dielectricFAndPdf(eta, tr, wo, wi, mode, BxDFReflTransFlags.all, null);
}

fn dielectricPdf(eta: Float, tr: TrowbridgeReitz, wo: Vec3, wi: Vec3, sample_flags: BxDFReflTransFlags) Float {
    var pdf_val: Float = 0.0;
    _ = dielectricFAndPdf(eta, tr, wo, wi, .radiance, sample_flags, &pdf_val);
    return pdf_val;
}

fn dielectricSampleF(
    eta: Float,
    tr: TrowbridgeReitz,
    wo: Vec3,
    uc: Float,
    u: Vec2,
    mode: TransportMode,
    sample_flags: BxDFReflTransFlags,
) BSDFSample {
    const smooth = (eta == 1.0) or tr.effectivelySmooth();
    const wm = if (smooth) Vec3.init(0.0, 0.0, 1.0) else tr.sampleWm(wo, u);
    const wo_dot = if (smooth) wo.z else Vec3.dot(wo, wm);
    const R = frDielectric(wo_dot, eta);
    const T = 1.0 - R;
    const pr: Float = if (sample_flags.hasReflection()) R else 0.0;
    const pt: Float = if (sample_flags.hasTransmission()) T else 0.0;
    if (pr == 0.0 and pt == 0.0) return BSDFSample.invalid();

    if (uc < pr / (pr + pt)) {
        if (smooth) {
            const wi = Vec3.init(-wo.x, -wo.y, wo.z);
            if (wi.z == 0.0) return BSDFSample.invalid();
            return BSDFSample.make(
                spec.specSplat(R / vm.absCosTheta(wi)),
                wi,
                pr / (pr + pt),
                BxDFFlags.specular_reflection,
                1.0,
                false,
            );
        }
        const wi = reflect(wo, wm);
        if (!vm.sameHemisphere(wo, wi) or wo_dot == 0.0) return BSDFSample.invalid();
        const pdf_val = tr.pdf(wo, wm) / (4.0 * m.cfFabs(wo_dot)) * pr / (pr + pt);
        const f_val = tr.d(wm) * tr.g(wo, wi) * R / (4.0 * wi.z * wo.z);
        return BSDFSample.make(spec.specSplat(f_val), wi, pdf_val, BxDFFlags.glossy_reflection, 1.0, false);
    }

    var etap: Float = 1.0;
    var wi: Vec3 = .{};
    if (!refract(wo, wm, eta, &etap, &wi) or wi.z == 0.0) return BSDFSample.invalid();
    var ft: Float = 0.0;
    var pdf_val: Float = 0.0;
    if (smooth) {
        ft = T / vm.absCosTheta(wi);
        pdf_val = pt / (pr + pt);
    } else {
        if (vm.sameHemisphere(wo, wi) or wo.z == 0.0) return BSDFSample.invalid();
        const wi_dot = Vec3.dot(wi, wm);
        const denom = types.fsqr(wi_dot + wo_dot / etap);
        if (denom == 0.0) return BSDFSample.invalid();
        pdf_val = tr.pdf(wo, wm) * (m.cfFabs(wi_dot) / denom) * pt / (pr + pt);
        ft = T * tr.d(wm) * tr.g(wo, wi) * m.cfFabs(wi_dot * wo_dot / (wi.z * wo.z * denom));
    }
    if (mode == .radiance) ft /= types.fsqr(etap);
    return BSDFSample.make(
        spec.specSplat(ft),
        wi,
        pdf_val,
        if (smooth) BxDFFlags.specular_transmission else BxDFFlags.glossy_transmission,
        etap,
        false,
    );
}

// ============================================================================
// 6. LayeredBxDF (CoatedDiffuse & CoatedConductor, with #551 MIS Fix)
// ============================================================================

pub const LayeredBxDFData = struct {
    top_tr: TrowbridgeReitz = .{},
    top_eta: Float = 1.5,
    // Bottom: Diffuse (R) or Conductor (bottom_tr, eta, k)
    bottom_tr: TrowbridgeReitz = .{},
    bottom_r_or_eta: SampledSpectrum = spec.specZero(),
    bottom_k: SampledSpectrum = spec.specZero(),
    // Interface medium & random-walk parameters
    albedo: SampledSpectrum = spec.specZero(),
    thickness: Float = types.float_min,
    g: Float = 0.0,
    max_depth: i32 = 10,
    n_samples: i32 = 1,
    two_sided: bool = true,
    seed: u32 = 0,
};

inline fn layeredTr(dz: Float, w: Vec3) Float {
    if (m.cfFabs(dz) <= types.float_min) return 1.0;
    return fastExpFloat(-m.cfFabs(dz / w.z));
}

fn layeredIfaceFlags(ld: *const LayeredBxDFData, is_conductor: bool, is_top: bool) BxDFFlags {
    if (is_top) return dielectricFlags(ld.top_eta, ld.top_tr);
    if (is_conductor) {
        return if (ld.bottom_tr.effectivelySmooth()) BxDFFlags.specular_reflection else BxDFFlags.glossy_reflection;
    }
    return if (spec.specAnyNonzero(ld.bottom_r_or_eta)) BxDFFlags.diffuse_reflection else BxDFFlags.unset;
}

fn layeredBottomF(ld: *const LayeredBxDFData, is_conductor: bool, wo: Vec3, wi: Vec3) SampledSpectrum {
    return if (is_conductor)
        conductorF(ld.bottom_tr, ld.bottom_r_or_eta, ld.bottom_k, wo, wi)
    else
        diffuseF(ld.bottom_r_or_eta, wo, wi);
}

fn layeredBottomPdf(ld: *const LayeredBxDFData, is_conductor: bool, wo: Vec3, wi: Vec3, sample_flags: BxDFReflTransFlags) Float {
    return if (is_conductor)
        conductorPdf(ld.bottom_tr, wo, wi, sample_flags)
    else
        diffusePdf(wo, wi, sample_flags);
}

fn layeredBottomFAndPdf(
    ld: *const LayeredBxDFData,
    is_conductor: bool,
    wo: Vec3,
    wi: Vec3,
    sample_flags: BxDFReflTransFlags,
    out_pdf: ?*Float,
) SampledSpectrum {
    if (is_conductor) {
        return conductorFAndPdf(ld.bottom_tr, ld.bottom_r_or_eta, ld.bottom_k, wo, wi, sample_flags, out_pdf);
    }
    if (out_pdf) |p| p.* = diffusePdf(wo, wi, sample_flags);
    return diffuseF(ld.bottom_r_or_eta, wo, wi);
}

fn layeredBottomSampleF(
    ld: *const LayeredBxDFData,
    is_conductor: bool,
    wo: Vec3,
    u: Vec2,
    sample_flags: BxDFReflTransFlags,
) BSDFSample {
    return if (is_conductor)
        conductorSampleF(ld.bottom_tr, ld.bottom_r_or_eta, ld.bottom_k, wo, u, sample_flags)
    else
        diffuseSampleF(ld.bottom_r_or_eta, wo, u, sample_flags);
}

fn hashSeedVec3(seed: u32, v: Vec3) u64 {
    var key: [@sizeOf(u32) + 3 * @sizeOf(Float)]u8 = undefined;
    @memcpy(key[0..@sizeOf(u32)], std.mem.asBytes(&seed));
    @memcpy(key[@sizeOf(u32) .. @sizeOf(u32) + @sizeOf(Float)], std.mem.asBytes(&v.x));
    @memcpy(key[@sizeOf(u32) + @sizeOf(Float) .. @sizeOf(u32) + 2 * @sizeOf(Float)], std.mem.asBytes(&v.y));
    @memcpy(key[@sizeOf(u32) + 2 * @sizeOf(Float) ..], std.mem.asBytes(&v.z));
    return vm.murmurHash64A(&key, 0);
}

fn hashVec3(v: Vec3) u64 {
    const key = [3]Float{ v.x, v.y, v.z };
    return vm.murmurHash64A(std.mem.asBytes(&key), 0);
}

fn hashUcU(uc: Float, u: Vec2) u64 {
    const key = [3]Float{ uc, u.x, u.y };
    return vm.murmurHash64A(std.mem.asBytes(&key), 0);
}

/// Sequence Point2f draws explicitly left-to-right (x then y).
fn layeredWalkPoint(rng: *PbrtRNG) Vec2 {
    const x = rng.nextFloat();
    const y = rng.nextFloat();
    return Vec2.init(x, y);
}

/// Outlined volume-scattering step for coated layers with nonzero medium albedo.
/// Returns true if the depth iteration was consumed (scatter or zero-step continue).
fn layeredFVolumeStep(
    ld: *const LayeredBxDFData,
    top_is_smooth: bool,
    wi: Vec3,
    wis: BSDFSample,
    mode: TransportMode,
    rng: *PbrtRNG,
    z_io: *Float,
    w_io: *Vec3,
    beta_io: *SampledSpectrum,
    f_io: *SampledSpectrum,
) bool {
    @branchHint(.cold);
    const z = z_io.*;
    const w = w_io.*;
    const dz = sampling.sampleExponential(rng.nextFloat(), 1.0 / m.cfFabs(w.z));
    const zp = if (w.z > 0.0) (z + dz) else (z - dz);
    if (z == zp) return true;
    if (0.0 < zp and zp < ld.thickness) {
        const exit_z = ld.thickness;
        const ph_val = sampling.hgP(Vec3.dot(w.neg(), wis.wi.neg()), ld.g);
        const wt: Float = if (top_is_smooth) 1.0 else sampling.powerHeuristic(1, wis.pdf, 1, ph_val);
        f_io.* += beta_io.* * ld.albedo * spec.specSplat(ph_val) * spec.specSplat(wt) *
            spec.specSplat(layeredTr(zp - exit_z, wis.wi)) * wis.f / spec.specSplat(wis.pdf);

        const ux = rng.nextFloat();
        const uy = rng.nextFloat();
        const up = Vec2.init(ux, uy);
        var ps_pdf: Float = 0.0;
        const ps_wi = sampling.sampleHg(w.neg(), ld.g, up, &ps_pdf);
        if (ps_pdf == 0.0 or ps_wi.z == 0.0) return true;
        beta_io.* *= ld.albedo * spec.specSplat(ps_pdf) / spec.specSplat(ps_pdf);
        w_io.* = ps_wi;
        z_io.* = zp;

        if (((zp < exit_z and ps_wi.z > 0.0) or (zp > exit_z and ps_wi.z < 0.0)) and !top_is_smooth) {
            const f_exit = dielectricF(ld.top_eta, ld.top_tr, ps_wi.neg(), wi, mode);
            if (spec.specAnyNonzero(f_exit)) {
                const exit_pdf = dielectricPdf(ld.top_eta, ld.top_tr, wi, ps_wi.neg(), BxDFReflTransFlags.transmission);
                const wt2 = sampling.powerHeuristic(1, ps_pdf, 1, exit_pdf);
                f_io.* += beta_io.* * spec.specSplat(layeredTr(zp - exit_z, ps_wi)) * f_exit * spec.specSplat(wt2);
            }
        }
        return true;
    }
    z_io.* = types.fclamp(zp, 0.0, ld.thickness);
    return false;
}

fn layeredF(ld: *const LayeredBxDFData, is_conductor: bool, wo_in: Vec3, wi_in: Vec3, mode: TransportMode) SampledSpectrum {
    var wo = wo_in;
    var wi = wi_in;
    if (ld.two_sided and wo.z < 0.0) {
        wo = wo.neg();
        wi = wi.neg();
    }

    // CoatedDiffuse and CoatedConductor both have opaque reflective bottoms -> zero transmission
    if (!vm.sameHemisphere(wo, wi)) return spec.specZero();

    const entered_top = ld.two_sided or (wo.z > 0.0);
    if (!entered_top) return layeredBottomF(ld, is_conductor, wo, wi);

    const top_is_smooth = (ld.top_eta == 1.0 or ld.top_tr.effectivelySmooth());
    const bottom_is_spec = is_conductor and ld.bottom_tr.effectivelySmooth();
    const has_albedo = spec.specAnyNonzero(ld.albedo);
    const ns_f: Float = @floatFromInt(ld.n_samples);

    var f_acc = if (top_is_smooth)
        spec.specZero()
    else
        (dielectricF(ld.top_eta, ld.top_tr, wo, wi, mode) * spec.specSplat(ns_f));

    var rng = PbrtRNG.init(hashSeedVec3(ld.seed, wo), hashVec3(wi));

    var s_idx: i32 = 0;
    while (s_idx < ld.n_samples) : (s_idx += 1) {
        var uc = rng.nextFloat();
        const wos = dielectricSampleF(ld.top_eta, ld.top_tr, wo, uc, layeredWalkPoint(&rng), mode, BxDFReflTransFlags.transmission);
        if (!wos.valid or !spec.specAnyNonzero(wos.f) or wos.pdf == 0.0 or wos.wi.z == 0.0) continue;
        uc = rng.nextFloat();
        const wis = dielectricSampleF(ld.top_eta, ld.top_tr, wi, uc, layeredWalkPoint(&rng), mode.flip(), BxDFReflTransFlags.transmission);
        if (!wis.valid or !spec.specAnyNonzero(wis.f) or wis.pdf == 0.0 or wis.wi.z == 0.0) continue;

        var beta = wos.f * spec.specSplat(vm.absCosTheta(wos.wi)) / spec.specSplat(wos.pdf);
        var z = ld.thickness;
        var w = wos.wi;

        var depth: i32 = 0;
        while (depth < ld.max_depth) : (depth += 1) {
            if (depth > 3 and spec.specMaxComp(beta) < 0.25) {
                const q = types.fmax(0.0, 1.0 - spec.specMaxComp(beta));
                if (rng.nextFloat() < q) break;
                beta /= spec.specSplat(1.0 - q);
            }

            if (!has_albedo) {
                z = if (z == ld.thickness) 0.0 else ld.thickness;
                beta = beta * spec.specSplat(layeredTr(ld.thickness, w));
            } else {
                if (layeredFVolumeStep(ld, top_is_smooth, wi, wis, mode, &rng, &z, &w, &beta, &f_acc))
                    continue;
            }

            if (z == ld.thickness) {
                uc = rng.nextFloat();
                const bs = dielectricSampleF(ld.top_eta, ld.top_tr, w.neg(), uc, layeredWalkPoint(&rng), mode, BxDFReflTransFlags.reflection);
                if (!bs.valid or !spec.specAnyNonzero(bs.f) or bs.pdf == 0.0 or bs.wi.z == 0.0) break;
                beta *= bs.f * spec.specSplat(vm.absCosTheta(bs.wi)) / spec.specSplat(bs.pdf);
                w = bs.wi;
            } else {
                if (!bottom_is_spec) {
                    var wt: Float = 1.0;
                    var ne_f: SampledSpectrum = undefined;
                    const nw = w.neg();
                    const nwis = wis.wi.neg();
                    if (!top_is_smooth) {
                        var ne_pdf: Float = 0.0;
                        ne_f = layeredBottomFAndPdf(ld, is_conductor, nw, nwis, BxDFReflTransFlags.all, &ne_pdf);
                        wt = sampling.powerHeuristic(1, wis.pdf, 1, ne_pdf);
                    } else {
                        ne_f = layeredBottomF(ld, is_conductor, nw, nwis);
                    }
                    f_acc += beta * ne_f * spec.specSplat(vm.absCosTheta(wis.wi)) * spec.specSplat(wt) *
                        spec.specSplat(layeredTr(ld.thickness, wis.wi)) * wis.f / spec.specSplat(wis.pdf);
                }

                _ = rng.nextFloat(); // u_c for bottom reflection
                const u_b = layeredWalkPoint(&rng);
                const bs = layeredBottomSampleF(ld, is_conductor, w.neg(), u_b, BxDFReflTransFlags.reflection);
                if (!bs.valid or !spec.specAnyNonzero(bs.f) or bs.pdf == 0.0 or bs.wi.z == 0.0) break;
                beta *= bs.f * spec.specSplat(vm.absCosTheta(bs.wi)) / spec.specSplat(bs.pdf);
                w = bs.wi;

                if (!top_is_smooth) {
                    const f_exit = dielectricF(ld.top_eta, ld.top_tr, w.neg(), wi, mode);
                    if (spec.specAnyNonzero(f_exit)) {
                        var wt: Float = 1.0;
                        if (!bottom_is_spec) {
                            const exit_pdf = dielectricPdf(ld.top_eta, ld.top_tr, wi, w.neg(), BxDFReflTransFlags.transmission);
                            wt = sampling.powerHeuristic(1, bs.pdf, 1, exit_pdf);
                        }
                        f_acc += beta * spec.specSplat(layeredTr(ld.thickness, bs.wi)) * f_exit * spec.specSplat(wt);
                    }
                }
            }
        }
    }

    return f_acc / spec.specSplat(ns_f);
}

fn layeredSampleF(
    ld: *const LayeredBxDFData,
    is_conductor: bool,
    wo_in: Vec3,
    uc: Float,
    u: Vec2,
    mode: TransportMode,
) BSDFSample {
    var wo = wo_in;
    var flip_wi = false;
    if (ld.two_sided and wo.z < 0.0) {
        wo = wo.neg();
        flip_wi = true;
    }

    const entered_top = ld.two_sided or (wo.z > 0.0);
    if (!entered_top) {
        var bs = layeredBottomSampleF(ld, is_conductor, wo, u, BxDFReflTransFlags.all);
        if (!bs.valid or !spec.specAnyNonzero(bs.f) or bs.pdf == 0.0 or bs.wi.z == 0.0) return BSDFSample.invalid();
        if (flip_wi) bs.wi = bs.wi.neg();
        bs.pdf_is_proportional = true;
        return bs;
    }

    var bs = dielectricSampleF(ld.top_eta, ld.top_tr, wo, uc, u, mode, BxDFReflTransFlags.all);
    if (!bs.valid or !spec.specAnyNonzero(bs.f) or bs.pdf == 0.0 or bs.wi.z == 0.0) return BSDFSample.invalid();
    if (bs.flags.isReflective()) {
        if (flip_wi) bs.wi = bs.wi.neg();
        bs.pdf_is_proportional = true;
        return bs;
    }

    var w = bs.wi;
    var specular_path = bs.flags.isSpecular();
    var rng = PbrtRNG.init(hashSeedVec3(ld.seed, wo), hashUcU(uc, u));

    var f_acc = bs.f * spec.specSplat(vm.absCosTheta(bs.wi));
    var pdf_acc = bs.pdf;
    var z = ld.thickness;
    const has_albedo = spec.specAnyNonzero(ld.albedo);

    var depth: i32 = 0;
    while (depth < ld.max_depth) : (depth += 1) {
        const rr_beta = spec.specMaxComp(f_acc) / pdf_acc;
        if (depth > 3 and rr_beta < 0.25) {
            const q = types.fmax(0.0, 1.0 - rr_beta);
            if (rng.nextFloat() < q) return BSDFSample.invalid();
            pdf_acc *= (1.0 - q);
        }
        if (w.z == 0.0) return BSDFSample.invalid();

        if (has_albedo) {
            const dz = sampling.sampleExponential(rng.nextFloat(), 1.0 / vm.absCosTheta(w));
            const zp = if (w.z > 0.0) (z + dz) else (z - dz);
            if (zp == z) return BSDFSample.invalid();
            if (0.0 < zp and zp < ld.thickness) {
                const up = layeredWalkPoint(&rng);
                var ps_pdf: Float = 0.0;
                const ps_wi = sampling.sampleHg(w.neg(), ld.g, up, &ps_pdf);
                if (ps_pdf == 0.0 or ps_wi.z == 0.0) return BSDFSample.invalid();
                f_acc *= ld.albedo * spec.specSplat(ps_pdf);
                pdf_acc *= ps_pdf;
                specular_path = false;
                w = ps_wi;
                z = zp;
                continue;
            }
            z = types.fclamp(zp, 0.0, ld.thickness);
        } else {
            z = if (z == ld.thickness) 0.0 else ld.thickness;
            f_acc = f_acc * spec.specSplat(layeredTr(ld.thickness, w));
        }

        const u_c = rng.nextFloat();
        const u_b = layeredWalkPoint(&rng);
        const ibs = if (z != 0.0)
            dielectricSampleF(ld.top_eta, ld.top_tr, w.neg(), u_c, u_b, mode, BxDFReflTransFlags.all)
        else
            layeredBottomSampleF(ld, is_conductor, w.neg(), u_b, BxDFReflTransFlags.all);
        if (!ibs.valid or !spec.specAnyNonzero(ibs.f) or ibs.pdf == 0.0 or ibs.wi.z == 0.0) return BSDFSample.invalid();
        f_acc = f_acc * ibs.f;
        pdf_acc *= ibs.pdf;
        specular_path = specular_path and ibs.flags.isSpecular();
        w = ibs.wi;

        if (ibs.flags.isTransmissive()) {
            const rt = if (vm.sameHemisphere(wo, w)) BxDFFlags.reflection else BxDFFlags.transmission;
            const fl = rt.combine(if (specular_path) BxDFFlags.specular else BxDFFlags.glossy);
            if (flip_wi) w = w.neg();
            return BSDFSample.make(f_acc, w, pdf_acc, fl, 1.0, true);
        }
        f_acc = f_acc * spec.specSplat(vm.absCosTheta(ibs.wi));
    }
    return BSDFSample.invalid();
}

/// Sequence component selector before the 2D point explicitly (left-to-right).
fn layeredPdfPoint(rng: *PbrtRNG, uc_out: *Float) Vec2 {
    uc_out.* = rng.nextFloat();
    const x = rng.nextFloat();
    const y = rng.nextFloat();
    return Vec2.init(x, y);
}

fn layeredPdf(ld: *const LayeredBxDFData, is_conductor: bool, wo_in: Vec3, wi_in: Vec3, mode: TransportMode) Float {
    var wo = wo_in;
    var wi = wi_in;
    if (ld.two_sided and wo.z < 0.0) {
        wo = wo.neg();
        wi = wi.neg();
    }

    // Bottom reflector never transmits -> opposite-hemisphere estimator is identically 0
    if (!vm.sameHemisphere(wo, wi)) return types.flerp(@as(f32, 0.9), types.inv_4pi, 0.0);

    const entered_top = ld.two_sided or (wo.z > 0.0);
    if (!entered_top) {
        const bp = layeredBottomPdf(ld, is_conductor, wo, wi, BxDFReflTransFlags.reflection);
        return types.flerp(@as(f32, 0.9), types.inv_4pi, bp);
    }

    var rng = PbrtRNG.init(hashSeedVec3(ld.seed, wi), hashVec3(wo));
    const bottom_is_spec = is_conductor and ld.bottom_tr.effectivelySmooth();
    const top_is_spec = (ld.top_eta == 1.0 or ld.top_tr.effectivelySmooth());
    const ns_f: Float = @floatFromInt(ld.n_samples);
    var pdf_sum = ns_f * dielectricPdf(ld.top_eta, ld.top_tr, wo, wi, BxDFReflTransFlags.reflection);

    var s_idx: i32 = 0;
    while (s_idx < ld.n_samples) : (s_idx += 1) {
        // Both draws precede the validity checks in v4, even for TIR.
        var uc: Float = 0.0;
        var u = layeredPdfPoint(&rng, &uc);
        const wos = dielectricSampleF(ld.top_eta, ld.top_tr, wo, uc, u, mode, BxDFReflTransFlags.transmission);
        u = layeredPdfPoint(&rng, &uc);
        const wis = dielectricSampleF(ld.top_eta, ld.top_tr, wi, uc, u, mode.flip(), BxDFReflTransFlags.transmission);
        if (!wos.valid or !spec.specAnyNonzero(wos.f) or !(wos.pdf > 0.0) or
            !wis.valid or !spec.specAnyNonzero(wis.f) or !(wis.pdf > 0.0)) continue;
        if (top_is_spec) {
            pdf_sum += layeredBottomPdf(ld, is_conductor, wos.wi.neg(), wis.wi.neg(), BxDFReflTransFlags.all);
            continue;
        }
        const rs = layeredBottomSampleF(ld, is_conductor, wos.wi.neg(), layeredPdfPoint(&rng, &uc), BxDFReflTransFlags.all);
        if (!rs.valid or !spec.specAnyNonzero(rs.f) or !(rs.pdf > 0.0)) continue;
        const t_pdf = dielectricPdf(ld.top_eta, ld.top_tr, rs.wi.neg(), wi, BxDFReflTransFlags.all);
        if (bottom_is_spec) {
            pdf_sum += t_pdf;
        } else {
            const r_pdf = layeredBottomPdf(ld, is_conductor, wos.wi.neg(), wis.wi.neg(), BxDFReflTransFlags.all);
            pdf_sum += sampling.powerHeuristic(1, wis.pdf, 1, r_pdf) * r_pdf;
            pdf_sum += sampling.powerHeuristic(1, rs.pdf, 1, t_pdf) * t_pdf;
        }
    }

    return types.flerp(@as(f32, 0.9), types.inv_4pi, pdf_sum / ns_f);
}

// ============================================================================
// 7. HairBxDF (Exact Marschner / Chiang pbrt-v4, 4-Lobe SIMD Vectorized)
// ============================================================================

// Hair defaults and pigment data are binary32 literals in v4, even for double builds.
pub const hair_default_eta: Float = @as(f32, 1.55);
pub const hair_default_beta: Float = @as(f32, 0.3);

pub const HairBxDFData = struct {
    h: Float = 0.0,
    eta: Float = hair_default_eta,
    sigma_a: SampledSpectrum = spec.specZero(),
    beta_m: Float = hair_default_beta,
    beta_n: Float = hair_default_beta,
    v: [4]Float = @splat(0.0),
    s: Float = 0.0,
    sin2k_alpha: [3]Float = @splat(0.0),
    cos2k_alpha: [3]Float = @splat(1.0),
    // Precomputed 4-lobe SIMD constants
    inv_v: Float4 = @splat(0.0),
    mp_c: Float4 = @splat(0.0),
    mp_small: FloatMask4 = @splat(false),
    gamma_o: Float = 0.0,
    cos_go: Float = 1.0,
    logistic_scale: Float = 0.0,
    logistic_mass: Float = 0.0,

    pub fn sigmaAFromConcentration(ce: Float, cp: Float, swl: *const SampledWavelengths) SampledSpectrum {
        return hairSigmaAFromConcentration(ce, cp, swl);
    }

    pub fn sigmaAFromReflectance(c: SampledSpectrum, beta_n: Float) SampledSpectrum {
        return hairSigmaAFromReflectance(c, beta_n);
    }
};

/// Sum v4's I0 series in term order, with four independent lobes.
inline fn hairBesselI0_4(x: Float4) Float4 {
    var sum: Float4 = @splat(0.0);
    var power: Float4 = @splat(1.0);
    var factorial: i64 = 1;
    var term: i32 = 0;
    while (term < 10) : (term += 1) {
        if (term > 1) factorial *= term;
        const shift: u6 = @intCast(2 * term);
        const denom: Float = @floatFromInt((@as(i64, 1) << shift) * factorial * factorial);
        sum += power / @as(Float4, @splat(denom));
        power *= x * x;
    }
    return sum;
}

/// 4-lobe longitudinal scattering Mp[0..3] in one SIMD pass.
inline fn hairMp4(hd: *const HairBxDFData, cos_ti: Float, sin_ti: Float, cos_to: Float, sin_to: Float) Float4 {
    const c2k = Float4{ hd.cos2k_alpha[1], hd.cos2k_alpha[0], hd.cos2k_alpha[2], 1.0 };
    const s2k = Float4{ -hd.sin2k_alpha[1], hd.sin2k_alpha[0], hd.sin2k_alpha[2], 0.0 };
    const sin_tp = @as(Float4, @splat(sin_to)) * c2k + @as(Float4, @splat(cos_to)) * s2k;
    const cos_tp = @abs(@as(Float4, @splat(cos_to)) * c2k - @as(Float4, @splat(sin_to)) * s2k);

    const v = Float4{ hd.v[0], hd.v[1], hd.v[2], hd.v[3] };
    const a4 = (@as(Float4, @splat(cos_ti)) * cos_tp) / v;
    const b4 = (@as(Float4, @splat(sin_ti)) * sin_tp) / v;

    const v12: Float4 = @splat(12.0);
    const v1: Float4 = @splat(1.0);
    const gt12 = a4 > v12;
    const a_poly = @select(Float, gt12, v12, a4);
    const bessel_vec = hairBesselI0_4(a_poly);
    const a_safe = @select(Float, gt12, a4, v1);
    const inv_a = v1 / a_safe;
    const log_in = @select(Float, gt12, inv_a, bessel_vec);
    const lg4 = Float4{ m.cfLog(log_in[0]), m.cfLog(log_in[1]), m.cfLog(log_in[2]), m.cfLog(log_in[3]) };
    // LogI0 uses log(2 * Pi) with Pi already rounded to Float.
    const asym = a4 + @as(Float4, @splat(0.5)) * (lg4 - @as(Float4, @splat(1.8378770664093453)) + @as(Float4, @splat(0.125)) * inv_a);
    const log_i0 = @select(Float, gt12, asym, lg4);

    const arg_s = log_i0 - b4 - hd.inv_v + @as(Float4, @splat(@as(f32, 0.6931))) + hd.mp_c;
    const arg_l = -b4;
    const arg = @select(Float, hd.mp_small, arg_s, arg_l);
    const e4 = vm.fastExp4(arg);
    const denom = @select(Float, hd.mp_small, v1, hd.mp_c);
    const res_l = (e4 * bessel_vec) / denom;
    return @select(Float, hd.mp_small, e4, res_l);
}

/// 4-lobe azimuthal scattering Np[0..2] + 1/(2*pi) for lobe 3 in one SIMD pass.
inline fn hairNp4(hd: *const HairBxDFData, phi: Float, gamma_t: Float) Float4 {
    const idx = Float4{ 0.0, 1.0, 2.0, 0.0 };
    const pi: Float4 = @splat(types.pi);
    const two_pi = pi + pi;
    const phip = idx * @as(Float4, @splat(2.0 * gamma_t)) - @as(Float4, @splat(2.0 * hd.gamma_o)) + idx * pi;
    var d = @as(Float4, @splat(phi)) - phip;
    // Subtract individual turns as in HairBxDF::Np. The most distant
    // lobe can be up to 7 pi away.
    inline for (0..3) |_| {
        d = @select(Float, d > pi, d - two_pi, d);
        d = @select(Float, d < -pi, d + two_pi, d);
    }
    const scale: Float4 = @splat(hd.logistic_scale);
    const e4 = m.cfExp4(-@abs(d) / scale);
    const ope = @as(Float4, @splat(1.0)) + e4;
    var np4 = (e4 / (scale * (ope * ope))) / @as(Float4, @splat(hd.logistic_mass));
    np4[3] = types.inv_2pi;
    return np4;
}

fn hairAp(cos_to: Float, eta: Float, cos_go: Float, t_att: SampledSpectrum) [4]SampledSpectrum {
    const cos_t = cos_to * cos_go;
    const f_val = frDielectric(cos_t, eta);
    const f_v = spec.specSplat(f_val);
    var out: [4]SampledSpectrum = undefined;
    out[0] = f_v;
    out[1] = t_att * spec.specSplat(types.fsqr(1.0 - f_val));
    out[2] = out[1] * t_att * f_v;
    const denom = spec.specSplat(1.0) - t_att * f_v;
    out[3] = spec.specSafeDiv(out[2] * f_v * t_att, denom);
    return out;
}

inline fn hairPhi(p: usize, gamma_o: Float, gamma_t: Float) Float {
    const pf: Float = @floatFromInt(p);
    return 2.0 * pf * gamma_t - 2.0 * gamma_o + pf * types.pi;
}

const HairTilt = struct { sin_tp: Float, cos_tp: Float };

fn hairScaleTilt(hd: *const HairBxDFData, p: usize, sin_to: Float, cos_to: Float) HairTilt {
    var sin_tp: Float = undefined;
    var cos_tp: Float = undefined;
    if (p == 0) {
        sin_tp = sin_to * hd.cos2k_alpha[1] - cos_to * hd.sin2k_alpha[1];
        cos_tp = cos_to * hd.cos2k_alpha[1] + sin_to * hd.sin2k_alpha[1];
    } else if (p == 1) {
        sin_tp = sin_to * hd.cos2k_alpha[0] + cos_to * hd.sin2k_alpha[0];
        cos_tp = cos_to * hd.cos2k_alpha[0] - sin_to * hd.sin2k_alpha[0];
    } else if (p == 2) {
        sin_tp = sin_to * hd.cos2k_alpha[2] + cos_to * hd.sin2k_alpha[2];
        cos_tp = cos_to * hd.cos2k_alpha[2] - sin_to * hd.sin2k_alpha[2];
    } else {
        sin_tp = sin_to;
        cos_tp = cos_to;
    }
    return .{ .sin_tp = sin_tp, .cos_tp = m.cfFabs(cos_tp) };
}

fn hairPathLength(hd: *const HairBxDFData, sin_to: Float, cos_to: Float, out_gamma_t: ?*Float) Float {
    const sin_tt = sin_to / hd.eta;
    const cos_tt = m.cfSafeSqrt(1.0 - sin_tt * sin_tt);
    const etap: Float = if (cos_to > 0.0) (m.cfSafeSqrt(hd.eta * hd.eta - sin_to * sin_to) / cos_to) else types.inf;
    const sin_gt = hd.h / etap;
    const cos_gt = m.cfSafeSqrt(1.0 - sin_gt * sin_gt);
    if (out_gamma_t) |gt| gt.* = m.cfSafeAsin(sin_gt);

    return if (cos_tt > 0.0) (2.0 * cos_gt / cos_tt) else types.inf;
}

fn hairAttenuation(hd: *const HairBxDFData, path_c: Float, cos_to: Float) [4]SampledSpectrum {
    var t_att: SampledSpectrum = undefined;
    inline for (0..4) |k| {
        const sa = hd.sigma_a[k];
        t_att[k] = if (sa == 0.0 or path_c == 0.0) 1.0 else m.cfExp(-sa * path_c);
    }
    return hairAp(cos_to, hd.eta, hd.cos_go, t_att);
}

fn hairComputeApAndPdf(
    hd: *const HairBxDFData,
    sin_to: Float,
    cos_to: Float,
    out_gamma_t: ?*Float,
    ap_out: *[4]SampledSpectrum,
    ap_pdf_out: ?*[4]Float,
) void {
    const path = hairPathLength(hd, sin_to, cos_to, out_gamma_t);
    ap_out.* = hairAttenuation(hd, path, cos_to);
    if (ap_pdf_out) |pdf| {
        // ApPDF recovers the sine from cos(theta_o) before evaluating
        // attenuation. Use the same weights for selection and remapping.
        const sin_pdf = m.cfSafeSqrt(1.0 - cos_to * cos_to);
        const pdf_path = hairPathLength(hd, sin_pdf, cos_to, null);
        const ap = if (pdf_path == path) ap_out.* else hairAttenuation(hd, pdf_path, cos_to);
        var sum: Float = 0;
        inline for (0..4) |i| {
            pdf[i] = spec.specAvg(ap[i]);
            sum += pdf[i];
        }
        inline for (0..4) |i| {
            pdf[i] = if (sum > 0) pdf[i] / sum else 0.25;
        }
    }
}

fn hairValue(ap: *const [4]SampledSpectrum, mp: Float4, np: Float4, wi: Vec3) SampledSpectrum {
    var f = spec.specZero();
    inline for (0..3) |p| {
        f += ap[p] * spec.specSplat(mp[p]) * spec.specSplat(np[p]);
    }
    f += ap[3] * spec.specSplat(mp[3]) / spec.specSplat(2.0 * types.pi);
    const abs_ct = vm.absCosTheta(wi);
    return if (abs_ct > 0.0) f / spec.specSplat(abs_ct) else f;
}

fn hairDensity(weights: [4]Float, mp: Float4, np: Float4) Float {
    const v = mp * @as(Float4, weights) * np;
    return v[0] + v[1] + v[2] + v[3];
}

/// Unified single-pass SIMD4 Hair evaluator for f, pdf, or fused f_and_pdf.
fn hairEvalCore(
    hd: *const HairBxDFData,
    wo: Vec3,
    wi: Vec3,
    out_f: ?*SampledSpectrum,
    out_pdf: ?*Float,
) void {
    const sin_to = wo.x;
    const cos_to = m.cfSafeSqrt(1.0 - sin_to * sin_to);
    const phi_o = m.cfAtan2(wo.z, wo.y);
    const sin_ti = wi.x;
    const cos_ti = m.cfSafeSqrt(1.0 - sin_ti * sin_ti);
    const phi_i = m.cfAtan2(wi.z, wi.y);

    var gamma_t: Float = 0.0;
    var ap: [4]SampledSpectrum = undefined;
    var ap_pdf: [4]Float = undefined;
    hairComputeApAndPdf(hd, sin_to, cos_to, &gamma_t, &ap, if (out_pdf != null) &ap_pdf else null);

    const mp = hairMp4(hd, cos_ti, sin_ti, cos_to, sin_to);
    const np = hairNp4(hd, phi_i - phi_o, gamma_t);
    if (out_f) |fp| fp.* = hairValue(&ap, mp, np, wi);
    if (out_pdf) |pp| pp.* = hairDensity(ap_pdf, mp, np);
}

fn hairF(hd: *const HairBxDFData, wo: Vec3, wi: Vec3) SampledSpectrum {
    var f_val: SampledSpectrum = undefined;
    hairEvalCore(hd, wo, wi, &f_val, null);
    return f_val;
}

fn hairPdf(hd: *const HairBxDFData, wo: Vec3, wi: Vec3) Float {
    var pdf_val: Float = 0.0;
    hairEvalCore(hd, wo, wi, null, &pdf_val);
    return pdf_val;
}

fn hairSampleF(hd: *const HairBxDFData, wo: Vec3, uc_in: Float, u: Vec2) BSDFSample {
    const sin_to = wo.x;
    const cos_to = m.cfSafeSqrt(1.0 - sin_to * sin_to);
    const phi_o = m.cfAtan2(wo.z, wo.y);

    var gamma_t: Float = 0.0;
    var ap: [4]SampledSpectrum = undefined;
    var ap_pdf: [4]Float = undefined;
    hairComputeApAndPdf(hd, sin_to, cos_to, &gamma_t, &ap, &ap_pdf);

    var uc = uc_in;
    const p = sampling.sampleDiscrete(&ap_pdf, uc, null, &uc) orelse return BSDFSample.invalid();

    const tilt = hairScaleTilt(hd, p, sin_to, cos_to);

    const cos_t = 1.0 + hd.v[p] * m.cfLog(types.fmax(u.x, 1e-5) + (1.0 - u.x) * fastExpFloat(-2.0 / hd.v[p]));
    const sin_t = m.cfSafeSqrt(1.0 - cos_t * cos_t);
    const cos_p = m.cfCos(2.0 * types.pi * u.y);
    const sin_ti = -cos_t * tilt.sin_tp + sin_t * cos_p * tilt.cos_tp;
    const cos_ti = m.cfSafeSqrt(1.0 - sin_ti * sin_ti);

    const dphi: Float = if (p < 3)
        (hairPhi(p, hd.gamma_o, gamma_t) + sampling.sampleTrimmedLogistic(uc, hd.s, -types.pi, types.pi))
    else
        (2.0 * types.pi * uc);
    const phi_i = phi_o + dphi;
    const sc = m.cfSincos(phi_i);
    const wi = Vec3.init(sin_ti, cos_ti * sc.c, cos_ti * sc.s);

    const mp = hairMp4(hd, cos_ti, sin_ti, cos_to, sin_to);
    // Evaluate the density at the sampled azimuth and f at the actual wi.
    const pdf_val = hairDensity(ap_pdf, mp, hairNp4(hd, dphi, gamma_t));
    const phi = m.cfAtan2(wi.z, wi.y) - phi_o;
    const fsum = hairValue(&ap, mp, hairNp4(hd, phi, gamma_t), wi);
    return BSDFSample.make(fsum, wi, pdf_val, BxDFFlags.glossy_reflection, 1.0, false);
}

pub fn hairConcentrationRgb(ce: Float, cp: Float) Vec3 {
    return Vec3.init(
        ce * @as(f32, 0.419) + cp * @as(f32, 0.187),
        ce * @as(f32, 0.697) + cp * @as(f32, 0.4),
        ce * @as(f32, 1.37) + cp * @as(f32, 1.05),
    );
}

pub fn hairSigmaAFromConcentration(ce: Float, cp: Float, swl: *const SampledWavelengths) SampledSpectrum {
    const rgb = hairConcentrationRgb(ce, cp);
    return spec.rgbUnboundedSample(spec.getColorSpace(.srgb), rgb, swl);
}

pub fn hairSigmaAFromReflectance(c: SampledSpectrum, beta_n: Float) SampledSpectrum {
    const b2 = beta_n * beta_n;
    const b3 = b2 * beta_n;
    const b4 = b2 * b2;
    const b5 = b4 * beta_n;
    const denom = @as(f32, 5.969) - @as(f32, 0.215) * beta_n + @as(f32, 2.532) * b2 -
        @as(f32, 10.73) * b3 + @as(f32, 5.574) * b4 + @as(f32, 0.245) * b5;
    var res: SampledSpectrum = undefined;
    inline for (0..4) |k| {
        var ck = c[k];
        if (ck <= 0.0) {
            res[k] = if (ck < 0.0) 0.0 else types.inf;
        } else {
            if (ck > 1.0) ck = 1.0;
            const q = m.cfLog(ck) / denom;
            res[k] = q * q;
        }
    }
    return res;
}

pub const sigmaAFromConcentration = hairSigmaAFromConcentration;
pub const sigmaAFromReflectance = hairSigmaAFromReflectance;

// ============================================================================
// 8. MeasuredBxDF Evaluators (Dupuy-Jakob RGL)
// ============================================================================

inline fn measTheta2U(theta: Float) Float {
    return m.cfSqrt(types.fmax(0.0, theta * (2.0 / types.pi)));
}
inline fn measPhi2U(phi: Float) Float {
    return phi * types.inv_2pi + 0.5;
}
inline fn measU2Theta(u: Float) Float {
    return u * u * types.pi_over_2;
}
inline fn measU2Phi(u: Float) Float {
    return (2.0 * u - 1.0) * types.pi;
}

fn measuredSampleF(
    brdf_opt: ?*const MeasuredBxDFData,
    lambda: Float4,
    wo_in: Vec3,
    u: Vec2,
    sample_flags: BxDFReflTransFlags,
) BSDFSample {
    const brdf = brdf_opt orelse return BSDFSample.invalid();
    if (!sample_flags.hasReflection()) return BSDFSample.invalid();
    var wo = wo_in;
    var flip_wi = false;
    if (wo.z <= 0.0) {
        wo = wo.neg();
        flip_wi = true;
    }

    const theta_o = vm.sphericalTheta(wo);
    const phi_o = m.cfAtan2(wo.y, wo.x);
    const angles = brdf.vndf.angles(phi_o, theta_o);

    const sl = brdf.luminance.sample2(u, &angles);
    if (!(sl.pdf > 0) or !std.math.isFinite(sl.pdf)) return BSDFSample.invalid();
    const ul = sl.p;
    const lum_pdf = sl.pdf;

    const sv = brdf.vndf.sample2(ul, &angles);
    if (!(sv.pdf > 0) or !std.math.isFinite(sv.pdf)) return BSDFSample.invalid();
    const u_wm = sv.p;
    var pdf_val = sv.pdf;

    var phi_m = measU2Phi(u_wm.y);
    const theta_m = measU2Theta(u_wm.x);
    if (brdf.isotropic) phi_m += phi_o;
    const sc = m.cfSincos(theta_m);
    const wm = vm.sphericalDirection(sc.s, sc.c, phi_m);
    var wi = reflect(wo, wm);
    if (wi.z <= 0.0) return BSDFSample.invalid();

    // A rounded reflection can cross the seam. Prefer the sampled side,
    // then evaluate the actual returned direction near the seam or pole.
    const extent = Vec3.dot(wo, wm) * sc.s;
    if (extent * types.fmin(u_wm.y, 1.0 - u_wm.y) <= m.cfSqrt(1.0 - types.one_minus_eps)) {
        var phi = measU2Phi(u_wm.y);
        for (0..2) |_| {
            const sum = wo.add(wi);
            if (sum.lenSq() == 0) return BSDFSample.invalid();
            const normal = sum.norm();
            const azimuth = m.cfAtan2(normal.y, normal.x);
            var y = measPhi2U(if (brdf.isotropic) azimuth - phi_o else azimuth);
            y -= m.cfFloor(y);
            if (m.cfFabs(y - u_wm.y) <= 0.5) break;
            phi = if (phi > 0) vm.nextFloatDown(phi) else vm.nextFloatUp(phi);
            const next = vm.sphericalDirection(sc.s, sc.c, if (brdf.isotropic) phi + phi_o else phi);
            const candidate = reflect(wo, next);
            if (candidate.z <= 0) break;
            wi = candidate;
        }
        pdf_val = measuredPdf(brdf, wo, wi, sample_flags);
        if (!(pdf_val > 0) or !std.math.isFinite(pdf_val)) return BSDFSample.invalid();
        const value = measuredF(brdf, lambda, wo, wi);
        return BSDFSample.make(value, if (flip_wi) wi.neg() else wi, pdf_val, BxDFFlags.glossy_reflection, 1.0, false);
    }

    var fr = spec.specClampZero(brdf.spectra.evalSpectra(ul, &angles, lambda));
    const u_wo = Vec2.init(measTheta2U(theta_o), measPhi2U(phi_o));
    const scale = brdf.ndf.eval(u_wm, &.{}) / (4.0 * brdf.sigma.eval(u_wo, &.{}) * vm.absCosTheta(wi));
    fr = fr * spec.specSplat(scale);

    const jac = 4.0 * Vec3.dot(wo, wm) * types.fmax(2.0 * types.pi * types.pi * u_wm.x * sc.s, @as(f32, 1e-6));
    // Match the separate VNDF density conversion before applying luminance.
    pdf_val = if (jac > 0.0) ((pdf_val / jac) * lum_pdf) else 0.0;
    if (flip_wi) wi = wi.neg();
    return BSDFSample.make(fr, wi, pdf_val, BxDFFlags.glossy_reflection, 1.0, false);
}

fn measuredPdf(brdf_opt: ?*const MeasuredBxDFData, wo_in: Vec3, wi_in: Vec3, sample_flags: BxDFReflTransFlags) Float {
    const brdf = brdf_opt orelse return 0.0;
    if (!sample_flags.hasReflection() or !vm.sameHemisphere(wo_in, wi_in)) return 0.0;
    var wo = wo_in;
    var wi = wi_in;
    if (wo.z < 0.0) {
        wo = wo.neg();
        wi = wi.neg();
    }
    var wm = wi.add(wo);
    if (wm.lenSq() == 0.0) return 0.0;
    wm = wm.norm();

    const theta_o = vm.sphericalTheta(wo);
    const phi_o = m.cfAtan2(wo.y, wo.x);
    const sin_tm = m.cfSqrt(wm.x * wm.x + wm.y * wm.y);
    const theta_m = m.cfAtan2(sin_tm, wm.z);
    const phi_m = m.cfAtan2(wm.y, wm.x);
    var u_wm = Vec2.init(measTheta2U(theta_m), measPhi2U(if (brdf.isotropic) (phi_m - phi_o) else phi_m));
    u_wm.y -= m.cfFloor(u_wm.y);

    const angles = brdf.vndf.angles(phi_o, theta_o);
    const ui = brdf.vndf.invert2(u_wm, &angles);
    const lum_pdf = brdf.luminance.eval2(ui.p, &angles);
    const jac = 4.0 * Vec3.dot(wo, wm) * types.fmax(2.0 * types.pi * types.pi * u_wm.x * sin_tm, @as(f32, 1e-6));
    return if (jac > 0.0) (ui.pdf * lum_pdf / jac) else 0.0;
}

fn measuredFAndPdf(
    brdf_opt: ?*const MeasuredBxDFData,
    lambda: Float4,
    wo_in: Vec3,
    wi_in: Vec3,
    sample_flags: BxDFReflTransFlags,
    out_pdf: ?*Float,
) SampledSpectrum {
    const brdf = brdf_opt orelse {
        if (out_pdf) |p| p.* = 0.0;
        return spec.specZero();
    };
    if (!vm.sameHemisphere(wo_in, wi_in)) {
        if (out_pdf) |p| p.* = 0.0;
        return spec.specZero();
    }
    var wo = wo_in;
    var wi = wi_in;
    if (wo.z < 0.0) {
        wo = wo.neg();
        wi = wi.neg();
    }
    var wm = wi.add(wo);
    const wm_l2 = wm.lenSq();
    if (wm_l2 == 0.0) {
        if (out_pdf) |p| p.* = 0.0;
        return spec.specZero();
    }
    wm = wm.div(m.cfSqrt(wm_l2));

    const theta_o = vm.sphericalTheta(wo);
    const phi_o = m.cfAtan2(wo.y, wo.x);
    const sin_tm = m.cfSqrt(wm.x * wm.x + wm.y * wm.y);
    const theta_m = m.cfAtan2(sin_tm, wm.z);
    const phi_m = m.cfAtan2(wm.y, wm.x);
    const u_wo = Vec2.init(measTheta2U(theta_o), measPhi2U(phi_o));
    var u_wm = Vec2.init(measTheta2U(theta_m), measPhi2U(if (brdf.isotropic) (phi_m - phi_o) else phi_m));
    u_wm.y -= m.cfFloor(u_wm.y);

    const angles = brdf.vndf.angles(phi_o, theta_o);
    const ui = brdf.vndf.invert2(u_wm, &angles);

    // Direct evaluation multiplies the spectrum before dividing. Sample_f
    // instead computes one scalar factor for all wavelengths.
    const fr = spec.specClampZero(brdf.spectra.evalSpectra(ui.p, &angles, lambda));
    const ndf = brdf.ndf.eval(u_wm, &.{});
    const den = 4.0 * brdf.sigma.eval(u_wo, &.{}) * vm.cosTheta(wi);
    const value = fr * spec.specSplat(ndf) / spec.specSplat(den);
    if (out_pdf) |p| {
        if (sample_flags.hasReflection() and !spec.specIsZero(value)) {
            const lum_pdf = brdf.luminance.eval2(ui.p, &angles);
            const jac = 4.0 * Vec3.dot(wo, wm) * types.fmax(2.0 * types.pi * types.pi * u_wm.x * sin_tm, @as(f32, 1e-6));
            p.* = if (jac > 0.0) (ui.pdf * lum_pdf / jac) else 0.0;
        } else {
            p.* = 0.0;
        }
    }
    return value;
}

fn measuredF(brdf: ?*const MeasuredBxDFData, lambda: Float4, wo: Vec3, wi: Vec3) SampledSpectrum {
    return measuredFAndPdf(brdf, lambda, wo, wi, .all, null);
}

// ============================================================================
// 9. Unified Tagged BxDF & Complete Dispatch
// ============================================================================

pub const DiffuseBxDF = struct {
    r: SampledSpectrum = spec.specZero(),
};

pub const DiffuseTransmissionBxDF = struct {
    r: SampledSpectrum = spec.specZero(),
    t: SampledSpectrum = spec.specZero(),
};

pub const ConductorBxDF = struct {
    tr: TrowbridgeReitz = .{},
    eta: SampledSpectrum = spec.specZero(),
    k: SampledSpectrum = spec.specZero(),
};

pub const DielectricBxDF = struct {
    tr: TrowbridgeReitz = .{},
    eta: Float = 1.0,
    is_dispersive: bool = false,
};

pub const ThinDielectricBxDF = struct {
    eta: Float = 1.0,
    is_dispersive: bool = false,
};

pub const NormalizedFresnelBxDF = struct {
    eta: Float = 1.0,
};

pub const MeasuredBxDF = struct {
    data: ?*const MeasuredBxDFData = null,
    lambda: Float4 = @splat(0.0),
};

pub const BxDF = union(enum) {
    none: void,
    diffuse: DiffuseBxDF,
    diffuse_transmission: DiffuseTransmissionBxDF,
    conductor: ConductorBxDF,
    dielectric: DielectricBxDF,
    thin_dielectric: ThinDielectricBxDF,
    coated_diffuse: LayeredBxDFData,
    coated_conductor: LayeredBxDFData,
    hair: HairBxDFData,
    normalized_fresnel: NormalizedFresnelBxDF,
    measured: MeasuredBxDF,

    // --- Constructors ---

    pub inline fn initNone() BxDF {
        return .{ .none = {} };
    }

    pub fn initDiffuse(r: SampledSpectrum) BxDF {
        return .{ .diffuse = .{ .r = r } };
    }

    pub fn initDiffuseTransmission(r: SampledSpectrum, t: SampledSpectrum, scale: Float) BxDF {
        const sv = spec.specSplat(scale);
        return .{ .diffuse_transmission = .{ .r = r * sv, .t = t * sv } };
    }

    pub fn initConductor(tr: TrowbridgeReitz, eta: SampledSpectrum, k: SampledSpectrum) BxDF {
        return .{ .conductor = .{ .tr = tr, .eta = eta, .k = k } };
    }

    pub fn initConductorCu(tr: TrowbridgeReitz, swl: *const SampledWavelengths) BxDF {
        const id_eta = spec_data.findNamedSpectrumId("metal-Cu-eta") orelse -1;
        const id_k = spec_data.findNamedSpectrumId("metal-Cu-k") orelse -1;
        return initConductor(
            tr,
            spec.namedSpectrumSample(id_eta, swl),
            spec.namedSpectrumSample(id_k, swl),
        );
    }

    pub fn initDielectric(eta: Float, tr: TrowbridgeReitz) BxDF {
        const e: Float = if (eta == 0.0) 1.0 else eta;
        return .{ .dielectric = .{ .tr = tr, .eta = e, .is_dispersive = false } };
    }

    /// Evaluates spectral IOR at hero wavelength and calls swl.terminateSecondary().
    pub fn initDielectricSpectral(eta_spec_id: i32, tr: TrowbridgeReitz, swl: *SampledWavelengths) BxDF {
        var sampled_eta = spec.namedSpectrumEval(eta_spec_id, swl.lambda[0]);
        swl.terminateSecondary();
        if (sampled_eta == 0.0) sampled_eta = 1.0;
        var b = initDielectric(sampled_eta, tr);
        b.dielectric.is_dispersive = true;
        return b;
    }

    pub fn initThinDielectric(eta: Float) BxDF {
        return .{ .thin_dielectric = .{
            .eta = if (eta == 0.0) 1.0 else eta,
            .is_dispersive = false,
        } };
    }

    pub fn initThinDielectricSpectral(eta_spec_id: i32, swl: *SampledWavelengths) BxDF {
        var sampled_eta = spec.namedSpectrumEval(eta_spec_id, swl.lambda[0]);
        swl.terminateSecondary();
        if (sampled_eta == 0.0) sampled_eta = 1.0;
        var b = initThinDielectric(sampled_eta);
        b.thin_dielectric.is_dispersive = true;
        return b;
    }

    pub fn initCoatedDiffuse(
        top_tr: TrowbridgeReitz,
        top_eta: Float,
        r: SampledSpectrum,
        thickness: Float,
        albedo: SampledSpectrum,
        g: Float,
        max_depth: i32,
        n_samples: i32,
        two_sided: bool,
    ) BxDF {
        return .{ .coated_diffuse = .{
            .top_tr = top_tr,
            .top_eta = if (top_eta == 0.0) 1.0 else top_eta,
            .bottom_tr = .{},
            .bottom_r_or_eta = r,
            .bottom_k = spec.specZero(),
            .albedo = albedo,
            .thickness = types.fmax(thickness, types.float_min),
            .g = g,
            .max_depth = max_depth,
            .n_samples = if (n_samples > 0) n_samples else 1,
            .two_sided = two_sided,
            .seed = 0,
        } };
    }

    pub fn initCoatedConductor(
        top_tr: TrowbridgeReitz,
        top_eta: Float,
        bottom_tr: TrowbridgeReitz,
        eta: SampledSpectrum,
        k: SampledSpectrum,
        thickness: Float,
        albedo: SampledSpectrum,
        g: Float,
        max_depth: i32,
        n_samples: i32,
        two_sided: bool,
    ) BxDF {
        return .{ .coated_conductor = .{
            .top_tr = top_tr,
            .top_eta = if (top_eta == 0.0) 1.0 else top_eta,
            .bottom_tr = bottom_tr,
            .bottom_r_or_eta = eta,
            .bottom_k = k,
            .albedo = albedo,
            .thickness = types.fmax(thickness, types.float_min),
            .g = g,
            .max_depth = max_depth,
            .n_samples = if (n_samples > 0) n_samples else 1,
            .two_sided = two_sided,
            .seed = 0,
        } };
    }

    pub fn initHair(
        h_in: Float,
        eta: Float,
        sigma_a: SampledSpectrum,
        beta_m_in: Float,
        beta_n_in: Float,
        alpha_deg: Float,
    ) BxDF {
        var hd = HairBxDFData{
            .h = types.fclamp(h_in, -1.0, 1.0),
            .eta = eta,
            .sigma_a = sigma_a,
            .beta_m = types.fclamp(beta_m_in, 0.0, 1.0),
            .beta_n = types.fclamp(beta_n_in, 0.0, 1.0),
        };

        const bm = hd.beta_m;
        const bm2 = bm * bm;
        const bm4 = bm2 * bm2;
        // Pow<20> and Pow<22> in v4 square the fifth power first.
        const bm10 = types.fsqr(bm4 * bm);
        hd.v[0] = types.fsqr(@as(f32, 0.726) * bm + @as(f32, 0.812) * bm2 + @as(f32, 3.7) * types.fsqr(bm10));
        hd.v[1] = 0.25 * hd.v[0];
        hd.v[2] = 4.0 * hd.v[0];
        hd.v[3] = hd.v[2];

        const bn = hd.beta_n;
        const bn2 = bn * bn;
        const bn4 = bn2 * bn2;
        const bn11 = types.fsqr(bn4 * bn) * bn;
        const sqrt_pi_over_8: Float = @as(f32, 0.626657069);
        hd.s = sqrt_pi_over_8 * (@as(f32, 0.265) * bn + @as(f32, 1.194) * bn2 + @as(f32, 5.372) * types.fsqr(bn11));

        hd.sin2k_alpha[0] = m.cfSin(vm.radians(alpha_deg));
        hd.cos2k_alpha[0] = m.cfSafeSqrt(1.0 - types.fsqr(hd.sin2k_alpha[0]));
        for (1..3) |idx| {
            hd.sin2k_alpha[idx] = 2.0 * hd.cos2k_alpha[idx - 1] * hd.sin2k_alpha[idx - 1];
            hd.cos2k_alpha[idx] = types.fsqr(hd.cos2k_alpha[idx - 1]) - types.fsqr(hd.sin2k_alpha[idx - 1]);
        }

        // Precompute 4-lobe SIMD constants for HairBxDF
        inline for (0..4) |p| {
            const vp = hd.v[p];
            const inv = 1.0 / vp;
            hd.inv_v[p] = inv;
            if (vp <= 0.1) {
                hd.mp_small[p] = true;
                hd.mp_c[p] = m.cfLog(1.0 / (2.0 * vp));
            } else {
                hd.mp_small[p] = false;
                hd.mp_c[p] = m.cfSinh(inv) * 2.0 * vp;
            }
        }
        hd.gamma_o = m.cfSafeAsin(hd.h);
        hd.cos_go = m.cfSafeSqrt(1.0 - hd.h * hd.h);
        const s_safe: Float = if (hd.s > 0) hd.s else 1e-6;
        hd.logistic_scale = s_safe;
        const pa = sampling.invertLogisticSample(-types.pi, s_safe);
        const pb = sampling.invertLogisticSample(types.pi, s_safe);
        const span = pb - pa;
        hd.logistic_mass = span;
        return .{ .hair = hd };
    }

    pub fn initNormalizedFresnel(eta: Float) BxDF {
        return .{ .normalized_fresnel = .{ .eta = eta } };
    }

    pub fn initMeasured(data: *const MeasuredBxDFData, swl: *const SampledWavelengths) BxDF {
        return .{ .measured = .{ .data = data, .lambda = swl.lambda } };
    }

    // --- Queries & Regularization ---

    pub fn flags(self: *const BxDF) BxDFFlags {
        return switch (self.*) {
            .none => BxDFFlags.unset,
            .diffuse => |d| if (spec.specAnyNonzero(d.r)) BxDFFlags.diffuse_reflection else BxDFFlags.unset,
            .diffuse_transmission => |dt| blk: {
                var fl = BxDFFlags.unset;
                if (spec.specAnyNonzero(dt.r)) fl = fl.combine(BxDFFlags.diffuse_reflection);
                if (spec.specAnyNonzero(dt.t)) fl = fl.combine(BxDFFlags.diffuse_transmission);
                break :blk fl;
            },
            .conductor => |c| if (c.tr.effectivelySmooth()) BxDFFlags.specular_reflection else BxDFFlags.glossy_reflection,
            .dielectric => |d| dielectricFlags(d.eta, d.tr),
            .thin_dielectric => BxDFFlags.reflection.combine(BxDFFlags.transmission).combine(BxDFFlags.specular),
            .coated_diffuse => |*ld| layeredFlags(ld, false),
            .coated_conductor => |*ld| layeredFlags(ld, true),
            .hair => BxDFFlags.glossy_reflection,
            .normalized_fresnel => BxDFFlags.diffuse_reflection,
            .measured => BxDFFlags.glossy_reflection,
        };
    }

    fn layeredFlags(ld: *const LayeredBxDFData, is_cond: bool) BxDFFlags {
        const tf = layeredIfaceFlags(ld, is_cond, true);
        const bf = layeredIfaceFlags(ld, is_cond, false);
        var fl = BxDFFlags.reflection;
        if (tf.isSpecular()) fl = fl.combine(BxDFFlags.specular);
        if (tf.isDiffuse() or bf.isDiffuse() or spec.specAnyNonzero(ld.albedo)) {
            fl = fl.combine(BxDFFlags.diffuse);
        } else if (tf.isGlossy() or bf.isGlossy()) {
            fl = fl.combine(BxDFFlags.glossy);
        }
        if (tf.isTransmissive() and bf.isTransmissive()) {
            fl = fl.combine(BxDFFlags.transmission);
        }
        return fl;
    }

    pub fn isPureDelta(self: *const BxDF) bool {
        const fl = self.flags();
        return fl.isSpecular() and !fl.isNonSpecular();
    }

    /// True iff this BxDF is a pure Lambertian DiffuseBxDF (enables world-space BSDF fast path).
    pub inline fn isDiffuseOnly(self: *const BxDF) bool {
        return self.* == .diffuse;
    }

    pub fn regularize(self: *BxDF) void {
        switch (self.*) {
            .conductor => |*c| c.tr.regularize(),
            .dielectric => |*d| d.tr.regularize(),
            .coated_diffuse => |*ld| ld.top_tr.regularize(),
            .coated_conductor => |*ld| {
                ld.top_tr.regularize();
                ld.bottom_tr.regularize();
            },
            else => {},
        }
    }

    // --- Evaluation, PDF & Sampling ---

    pub fn f(self: *const BxDF, wo: Vec3, wi: Vec3, mode: TransportMode) SampledSpectrum {
        return switch (self.*) {
            .none => spec.specZero(),
            .diffuse => |d| diffuseF(d.r, wo, wi),
            .diffuse_transmission => |dt| if (vm.sameHemisphere(wo, wi))
                (dt.r * spec.specSplat(types.inv_pi))
            else
                (dt.t * spec.specSplat(types.inv_pi)),
            .conductor => |c| conductorF(c.tr, c.eta, c.k, wo, wi),
            .dielectric => |d| dielectricF(d.eta, d.tr, wo, wi, mode),
            .thin_dielectric => spec.specZero(),
            .coated_diffuse => |*ld| layeredF(ld, false, wo, wi, mode),
            .coated_conductor => |*ld| layeredF(ld, true, wo, wi, mode),
            .hair => |*hd| hairF(hd, wo, wi),
            .normalized_fresnel => |nf| blk: {
                if (!vm.sameHemisphere(wo, wi)) break :blk spec.specZero();
                const eta = nf.eta;
                const c = 1.0 - 2.0 * fresnelMoment1(1.0 / eta);
                var val = (1.0 - frDielectric(vm.cosTheta(wi), eta)) / (c * types.pi);
                if (mode == .radiance) val *= eta * eta;
                break :blk spec.specSplat(val);
            },
            .measured => |ms| measuredF(ms.data, ms.lambda, wo, wi),
        };
    }

    pub fn pdf(self: *const BxDF, wo: Vec3, wi: Vec3, mode: TransportMode, sample_flags: BxDFReflTransFlags) Float {
        return switch (self.*) {
            .none => 0.0,
            .diffuse => diffusePdf(wo, wi, sample_flags),
            .diffuse_transmission => |dt| blk: {
                const pr: Float = if (sample_flags.hasReflection()) spec.specMaxComp(dt.r) else 0.0;
                const pt: Float = if (sample_flags.hasTransmission()) spec.specMaxComp(dt.t) else 0.0;
                if (pr == 0.0 and pt == 0.0) break :blk 0.0;
                const w = if (vm.sameHemisphere(wo, wi)) (pr / (pr + pt)) else (pt / (pr + pt));
                break :blk w * sampling.cosineHemispherePdf(vm.absCosTheta(wi));
            },
            .conductor => |c| conductorPdf(c.tr, wo, wi, sample_flags),
            .dielectric => |d| dielectricPdf(d.eta, d.tr, wo, wi, sample_flags),
            .thin_dielectric => 0.0,
            .coated_diffuse => |*ld| layeredPdf(ld, false, wo, wi, mode),
            .coated_conductor => |*ld| layeredPdf(ld, true, wo, wi, mode),
            .hair => |*hd| hairPdf(hd, wo, wi),
            .normalized_fresnel => diffusePdf(wo, wi, sample_flags),
            .measured => |ms| measuredPdf(ms.data, wo, wi, sample_flags),
        };
    }

    pub fn fAndPdf(
        self: *const BxDF,
        wo: Vec3,
        wi: Vec3,
        mode: TransportMode,
        sample_flags: BxDFReflTransFlags,
        out_pdf: ?*Float,
    ) SampledSpectrum {
        return switch (self.*) {
            .none => blk: {
                if (out_pdf) |p| p.* = 0.0;
                break :blk spec.specZero();
            },
            .diffuse => |d| blk: {
                if (!vm.sameHemisphere(wo, wi)) {
                    if (out_pdf) |p| p.* = 0.0;
                    break :blk spec.specZero();
                }
                if (out_pdf) |p| {
                    p.* = if (sample_flags.hasReflection()) sampling.cosineHemispherePdf(vm.absCosTheta(wi)) else 0.0;
                }
                break :blk d.r * spec.specSplat(types.inv_pi);
            },
            .diffuse_transmission => |dt| blk: {
                const same = vm.sameHemisphere(wo, wi);
                if (out_pdf) |p| {
                    const pr: Float = if (sample_flags.hasReflection()) spec.specMaxComp(dt.r) else 0.0;
                    const pt: Float = if (sample_flags.hasTransmission()) spec.specMaxComp(dt.t) else 0.0;
                    const ps = pr + pt;
                    p.* = if (ps > 0.0)
                        ((if (same) pr else pt) / ps * sampling.cosineHemispherePdf(vm.absCosTheta(wi)))
                    else
                        0.0;
                }
                break :blk if (same) (dt.r * spec.specSplat(types.inv_pi)) else (dt.t * spec.specSplat(types.inv_pi));
            },
            .conductor => |c| conductorFAndPdf(c.tr, c.eta, c.k, wo, wi, sample_flags, out_pdf),
            .dielectric => |d| dielectricFAndPdf(d.eta, d.tr, wo, wi, mode, sample_flags, out_pdf),
            .thin_dielectric => blk: {
                if (out_pdf) |p| p.* = 0.0;
                break :blk spec.specZero();
            },
            .coated_diffuse => |*ld| blk: {
                const f_val = layeredF(ld, false, wo, wi, mode);
                if (out_pdf) |p| p.* = layeredPdf(ld, false, wo, wi, mode);
                break :blk f_val;
            },
            .coated_conductor => |*ld| blk: {
                const f_val = layeredF(ld, true, wo, wi, mode);
                if (out_pdf) |p| p.* = layeredPdf(ld, true, wo, wi, mode);
                break :blk f_val;
            },
            .hair => |*hd| blk: {
                var f_val: SampledSpectrum = undefined;
                hairEvalCore(hd, wo, wi, &f_val, out_pdf);
                break :blk f_val;
            },
            .normalized_fresnel => |nf| blk: {
                if (!vm.sameHemisphere(wo, wi)) {
                    if (out_pdf) |p| p.* = 0.0;
                    break :blk spec.specZero();
                }
                if (out_pdf) |p| {
                    p.* = if (sample_flags.hasReflection()) sampling.cosineHemispherePdf(vm.absCosTheta(wi)) else 0.0;
                }
                const eta = nf.eta;
                const c = 1.0 - 2.0 * fresnelMoment1(1.0 / eta);
                var val = (1.0 - frDielectric(vm.cosTheta(wi), eta)) / (c * types.pi);
                if (mode == .radiance) val *= eta * eta;
                break :blk spec.specSplat(val);
            },
            .measured => |ms| measuredFAndPdf(ms.data, ms.lambda, wo, wi, sample_flags, out_pdf),
        };
    }

    pub fn sampleF(
        self: *const BxDF,
        wo: Vec3,
        uc: Float,
        u: Vec2,
        mode: TransportMode,
        sample_flags: BxDFReflTransFlags,
    ) BSDFSample {
        return switch (self.*) {
            .none => BSDFSample.invalid(),
            .diffuse => |d| diffuseSampleF(d.r, wo, u, sample_flags),
            .diffuse_transmission => |dt| blk: {
                const pr: Float = if (sample_flags.hasReflection()) spec.specMaxComp(dt.r) else 0.0;
                const pt: Float = if (sample_flags.hasTransmission()) spec.specMaxComp(dt.t) else 0.0;
                if (pr == 0.0 and pt == 0.0) break :blk BSDFSample.invalid();
                if (uc < pr / (pr + pt)) {
                    var wi = sampling.sampleCosineHemisphere(u);
                    if (wo.z < 0.0) wi.z = -wi.z;
                    const pdf_val = sampling.cosineHemispherePdf(vm.absCosTheta(wi)) * pr / (pr + pt);
                    break :blk BSDFSample.make(
                        dt.r * spec.specSplat(types.inv_pi),
                        wi,
                        pdf_val,
                        BxDFFlags.diffuse_reflection,
                        1.0,
                        false,
                    );
                } else {
                    var wi = sampling.sampleCosineHemisphere(u);
                    if (wo.z > 0.0) wi.z = -wi.z;
                    const pdf_val = sampling.cosineHemispherePdf(vm.absCosTheta(wi)) * pt / (pr + pt);
                    break :blk BSDFSample.make(
                        dt.t * spec.specSplat(types.inv_pi),
                        wi,
                        pdf_val,
                        BxDFFlags.diffuse_transmission,
                        1.0,
                        false,
                    );
                }
            },
            .conductor => |c| conductorSampleF(c.tr, c.eta, c.k, wo, u, sample_flags),
            .dielectric => |d| dielectricSampleF(d.eta, d.tr, wo, uc, u, mode, sample_flags),
            .thin_dielectric => |td| blk: {
                var R = frDielectric(vm.absCosTheta(wo), td.eta);
                var T = 1.0 - R;
                if (R < 1.0) {
                    R += (T * T * R) / (1.0 - R * R);
                    T = 1.0 - R;
                }
                const pr: Float = if (sample_flags.hasReflection()) R else 0.0;
                const pt: Float = if (sample_flags.hasTransmission()) T else 0.0;
                if (pr == 0.0 and pt == 0.0) break :blk BSDFSample.invalid();
                if (uc < pr / (pr + pt)) {
                    const wi = Vec3.init(-wo.x, -wo.y, wo.z);
                    const ct = vm.absCosTheta(wi);
                    if (ct == 0.0) break :blk BSDFSample.invalid();
                    break :blk BSDFSample.make(
                        spec.specSplat(R / ct),
                        wi,
                        pr / (pr + pt),
                        BxDFFlags.specular_reflection,
                        1.0,
                        false,
                    );
                } else {
                    const wi = wo.neg();
                    const ct = vm.absCosTheta(wi);
                    if (ct == 0.0) break :blk BSDFSample.invalid();
                    break :blk BSDFSample.make(
                        spec.specSplat(T / ct),
                        wi,
                        pt / (pr + pt),
                        BxDFFlags.specular_transmission,
                        1.0,
                        false,
                    );
                }
            },
            .coated_diffuse => |*ld| layeredSampleF(ld, false, wo, uc, u, mode),
            .coated_conductor => |*ld| layeredSampleF(ld, true, wo, uc, u, mode),
            .hair => |*hd| hairSampleF(hd, wo, uc, u),
            .normalized_fresnel => blk: {
                if (!sample_flags.hasReflection()) break :blk BSDFSample.invalid();
                var wi = sampling.sampleCosineHemisphere(u);
                if (wo.z < 0.0) wi.z = -wi.z;
                break :blk BSDFSample.make(
                    self.f(wo, wi, mode),
                    wi,
                    diffusePdf(wo, wi, sample_flags),
                    BxDFFlags.diffuse_reflection,
                    1.0,
                    false,
                );
            },
            .measured => |ms| measuredSampleF(ms.data, ms.lambda, wo, u, sample_flags),
        };
    }

    pub fn sampleFSwl(
        self: *const BxDF,
        wo: Vec3,
        uc: Float,
        u: Vec2,
        mode: TransportMode,
        sample_flags: BxDFReflTransFlags,
        swl_opt: ?*SampledWavelengths,
    ) BSDFSample {
        if (swl_opt) |swl| {
            switch (self.*) {
                .dielectric => |d| if (d.is_dispersive) swl.terminateSecondary(),
                .thin_dielectric => |td| if (td.is_dispersive) swl.terminateSecondary(),
                else => {},
            }
        }
        return self.sampleF(wo, uc, u, mode, sample_flags);
    }
};

// ============================================================================
// 10. Unit Tests (FP32 & FP64)
// ============================================================================

test "glass transmission uses separate FP32 products at both interfaces" {
    if (Float != f32) return;
    const cosines = [_]Float{ 0.546302021, -0.715714335, 0.401260883, -0.693808079 };
    const expected = [_]u32{ 0x3f73b25d, 0x3f62e32d, 0x3f6747b2, 0x3f51fbd4 };
    for (cosines, expected) |ci, bits| {
        const transmission: f32 = 1 - frDielectric(ci, 1.33);
        try std.testing.expectEqual(bits, @as(u32, @bitCast(transmission)));
    }
}

test "fresnel dielectric reciprocity, TIR, complex SIMD bit-exactness, and moments" {
    const t = std.testing;
    const tol: Float = if (types.float_as_double) 1e-12 else 1e-5;

    // Normal incidence Schlick / exact formula: ((eta-1)/(eta+1))^2
    const eta: Float = 1.5;
    const f0 = frDielectric(1.0, eta);
    try t.expectApproxEqAbs(@as(Float, 0.04), f0, tol);
    // Grazing incidence -> 1.0
    try t.expectApproxEqAbs(@as(Float, 1.0), frDielectric(0.0, eta), tol);
    // Reciprocity: Fr(cos_i, eta) == Fr(cos_t, 1/eta) for valid refraction
    const cos_i: Float = 0.6;
    const sin2_t = (1.0 - cos_i * cos_i) / (eta * eta);
    const cos_t = m.cfSqrt(1.0 - sin2_t);
    try t.expectApproxEqAbs(frDielectric(cos_i, eta), frDielectric(cos_t, 1.0 / eta), tol);
    try t.expectApproxEqAbs(frDielectric(cos_i, eta), frDielectric(-cos_t, eta), tol);
    // Total internal reflection (cos_i < 0 means inside glass eta=1.5 -> air, sin_i > 1/1.5)
    try t.expectEqual(@as(Float, 1.0), frDielectric(-0.2, eta));

    // Complex Fresnel: 4-wide SIMD matches scalar bit-for-bit across lanes
    const eta4 = SampledSpectrum{ 0.2, 1.5, 0.15, 2.4 };
    const k4 = SampledSpectrum{ 3.1, 0.0, 4.2, 1.8 };
    const fc4 = frComplex(0.7, eta4, k4);
    inline for (0..4) |lane| {
        const sc = frComplexScalar(0.7, eta4[lane], k4[lane]);
        try t.expectEqual(types.floatToBits(sc), types.floatToBits(fc4[lane]));
        try t.expect(fc4[lane] >= 0.0 and fc4[lane] <= 1.0);
    }
    // Zero absorption reduces to dielectric Fresnel
    try t.expectApproxEqAbs(frDielectric(0.7, 1.5), fc4[1], tol);

    // Fresnel moments in expected ranges
    const fm1_in = fresnelMoment1(1.0 / 1.5);
    const fm1_out = fresnelMoment1(1.5);
    const fm2_out = fresnelMoment2(1.5);
    try t.expect(fm1_in > 0.0 and fm1_in < 0.5);
    try t.expect(fm1_out > 0.0 and fm1_out < 0.5);
    try t.expect(fm2_out > 0.0 and fm2_out < 0.5);
}

test "GGX cutoffs use binary32 literals in both precisions" {
    const t = std.testing;
    const threshold: Float = 1.0 / 1000.0;
    try t.expectEqual(threshold < @as(f32, 1e-3), TrowbridgeReitz.init(0, threshold).isSmooth());
    var narrow = TrowbridgeReitz.init(0, 0.25);
    try t.expectEqual(@as(Float, @as(f32, 1e-4)), narrow.alpha_x);
    narrow.regularize();
    try t.expectEqual(@as(Float, @as(f32, 0.1)), narrow.alpha_x);
    try t.expectEqual(@as(Float, @as(f32, 0.3)), narrow.alpha_y);

    const tr = TrowbridgeReitz.init(1, 1);
    try t.expectEqual(@as(Float, 0), tr.d(Vec3.init(1, 0, 1.0 / 10000.0)));
    // After normalization, wh.z lies between 0.99999f and 0.99999 in FP64.
    const tilted = tr.sampleWm(Vec3.init(0.004474, 0, 1), Vec2.init(0.25, 0));
    try t.expect(tilted.x > 0.5);
    const rim = tr.sampleWm(Vec3.init(0, 0, 1), Vec2.init(1, 0));
    try t.expectEqual(Vec3.init(1, 0, @as(f32, 1e-6)).norm().z, rim.z);
}

test "GGX visible normals near the stretched pole" {
    const t = std.testing;
    const tol: Float = if (types.float_as_double) 1e-12 else 1e-5;
    const cutoff: Float = @as(f32, 0.99999);
    const tr = TrowbridgeReitz.init(1, 1);
    const glass = BxDF.initDielectric(1.5, tr);
    for ([_]Float{ vm.nextFloatDown(cutoff), cutoff, vm.nextFloatUp(cutoff), 1 }) |z| {
        const w = Vec3.init(m.cfSqrt((1 - z) * (1 + z)), 0, z);
        try t.expectEqual(z, w.norm().z);
        const u = Vec2.init(0.25, 0);
        const py = (1 - (1 + z) * 0.5) * m.cfSqrt(0.75);
        for ([_]Vec3{ w, w.neg() }) |wo| {
            const wm = tr.sampleWm(wo, u);
            try t.expect(if (z < cutoff) wm.y > 0.49 else wm.x >= 0.5);
            try t.expectApproxEqAbs(m.cfSqrt(0.75 - py * py), Vec3.dot(w, wm), tol);
            const s = glass.sampleF(wo, 0, u, .radiance, BxDFReflTransFlags.all);
            try t.expect(s.valid and s.pdf > 0);
            try t.expectApproxEqRel(s.pdf, glass.pdf(wo, s.wi, .radiance, BxDFReflTransFlags.all), tol);
        }
    }
}

test "GGX coated dielectric exits reject hidden microfacets" {
    // Binary32 samples from explosion and zero-day, promoted exactly in FP64.
    const cases = [_]struct { alpha: Float, wo: Vec3, uc: Float, u: Vec2 }{
        .{ .alpha = 0x1.030dc6p-5, .wo = Vec3.init(-0x1.dd0046p-4, -0x1.759dfep-6, -0x1.fc61dcp-1), .uc = 0x1.f4f498p-1, .u = Vec2.init(0x1.ffff44p-1, 0x1.183ac2p-1) },
        .{ .alpha = 0x1.47ae14p-7, .wo = Vec3.init(0x1.71a2f6p-2, -0x1.1af3dep-7, -0x1.dd7562p-1), .uc = 0x1.42b9bep-1, .u = Vec2.init(0x1.ffff58p-1, 0x1.fa6a72p-1) },
    };
    for (cases) |c| {
        const tr = TrowbridgeReitz.init(c.alpha, c.alpha);
        const wm = tr.sampleWm(c.wo, c.u);
        try std.testing.expect(Vec3.dot(c.wo, wm) * c.wo.z > 0);
        const glass = BxDF.initDielectric(1.5, tr);
        try std.testing.expect(!glass.sampleF(c.wo, c.uc, c.u, .radiance, BxDFReflTransFlags.all).valid);
    }
}

test "TrowbridgeReitz GGX VNDF sampling PDF integration and regularize" {
    const t = std.testing;
    const tr = TrowbridgeReitz.init(0.25, 0.45);
    try t.expect(!tr.effectivelySmooth());

    const wo = Vec3.init(0.4, 0.3, 0.8660254).norm();
    var rng = PbrtRNG.init(1, 42);
    const n_samples: usize = 2000;
    var sum_w: f64 = 0.0;
    for (0..n_samples) |_| {
        const u = Vec2.init(rng.nextFloat(), rng.nextFloat());
        const wm = tr.sampleWm(wo, u);
        try t.expect(wm.z >= 0.0);
        const p = tr.pdf(wo, wm);
        try t.expect(p > 0.0 and m.cfIsfinite(p));
        // Visible normal distribution: E[1 / (G1(wo) * D(wm) * |wo.wm| / |wo.z|) * D_wm] = 1
        // Verify white-furnace normalization of G1: int D_wm(wo, wm) * (wo.wm / wo.z) d(wm) ~ 1
        // Here E[(wo.wm) / (p * wo.z) * D(wm)] = 1 / G1(wo) => E[D_wm / p] = 1
        // Better check: sample uniform hemisphere and integrate pdf(wo, wm) d(wm) ~= 1.0
        const wm_unif = sampling.sampleUniformHemisphere(u);
        sum_w += @as(f64, @floatCast(tr.pdf(wo, wm_unif))) * (2.0 * types.pi_d);
    }
    const integral = sum_w / @as(f64, @floatFromInt(n_samples));
    try t.expectApproxEqAbs(@as(f64, 1.0), integral, 0.08);

    // Regularize clamps very small roughness into [0.1, 0.3]
    var tr_smooth = TrowbridgeReitz.init(0.0001, 0.08);
    try t.expect(!tr_smooth.effectivelySmooth());
    tr_smooth.regularize();
    try t.expectApproxEqAbs(@as(Float, 0.1), tr_smooth.alpha_x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.16), tr_smooth.alpha_y, 1e-6);
}

test "BxDF Diffuse, Conductor, Dielectric, ThinDielectric, CoatedDiffuse, Hair consistency" {
    const t = std.testing;
    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;
    const wo = Vec3.init(0.3, -0.4, 0.8660254).norm();
    const u = Vec2.init(0.37, 0.61);

    // 1. Diffuse
    const diff = BxDF.initDiffuse(spec.specMake(0.8, 0.5, 0.3, 0.2));
    try t.expect(diff.isDiffuseOnly());
    try t.expect(!diff.isPureDelta());
    try t.expect(diff.flags().isDiffuse() and diff.flags().isReflective());
    const ds = diff.sampleF(wo, 0.5, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(ds.valid and ds.pdf > 0.0);
    var fused_pdf: Float = 0.0;
    const df = diff.fAndPdf(wo, ds.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqAbs(ds.pdf, fused_pdf, tol);
    try t.expectApproxEqAbs(ds.pdf, diff.pdf(wo, ds.wi, .radiance, BxDFReflTransFlags.all), tol);
    try t.expectApproxEqAbs(ds.f[0], df[0], tol);

    // 2. Rough Conductor
    const cond = BxDF.initConductor(
        TrowbridgeReitz.init(0.2, 0.3),
        spec.specMake(0.2, 0.3, 0.5, 1.1),
        spec.specMake(3.0, 2.5, 2.1, 1.8),
    );
    try t.expect(!cond.isDiffuseOnly());
    try t.expect(!cond.isPureDelta());
    const cs = cond.sampleF(wo, 0.2, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(cs.valid and cs.pdf > 0.0);
    const cf = cond.fAndPdf(wo, cs.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqAbs(cs.pdf, fused_pdf, tol);
    try t.expectApproxEqAbs(cs.pdf, cond.pdf(wo, cs.wi, .radiance, BxDFReflTransFlags.all), tol);
    try t.expectApproxEqRel(cs.f[0], cf[0], if (types.float_as_double) 1e-8 else 1e-3);

    // 3. Rough Dielectric (both reflection and transmission)
    const diel = BxDF.initDielectric(1.5, TrowbridgeReitz.init(0.25, 0.25));
    const rs_d = diel.sampleF(wo, 0.01, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(rs_d.valid and rs_d.flags.isReflective());
    const rf_d = diel.fAndPdf(wo, rs_d.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqRel(rs_d.pdf, fused_pdf, if (types.float_as_double) 1e-8 else 1e-3);
    try t.expectApproxEqRel(rs_d.f[0], rf_d[0], if (types.float_as_double) 1e-8 else 1e-3);

    const ts_d = diel.sampleF(wo, 0.99, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(ts_d.valid and ts_d.flags.isTransmissive());
    const tf_d = diel.fAndPdf(wo, ts_d.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqRel(ts_d.pdf, fused_pdf, if (types.float_as_double) 1e-7 else 1e-3);
    try t.expectApproxEqRel(ts_d.f[0], tf_d[0], if (types.float_as_double) 1e-7 else 1e-3);

    // 4. Smooth Dielectric & Dispersive secondary wavelength termination
    var swl = spec.sampleVisibleWavelengths(0.4);
    try t.expect(!swl.secondary_terminated);
    const id_glass = spec_data.findNamedSpectrumId("glass-BK7") orelse 0;
    const disp = BxDF.initDielectricSpectral(id_glass, TrowbridgeReitz.init(0.0, 0.0), &swl);
    try t.expect(swl.secondary_terminated);
    try t.expect(disp.isPureDelta());

    // 5. ThinDielectric
    const thin = BxDF.initThinDielectric(1.5);
    try t.expect(thin.isPureDelta());
    const th_s = thin.sampleF(wo, 0.9, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(th_s.valid and th_s.flags.isSpecular());

    // 6. CoatedDiffuse (clear coat & scattering medium) + CoatedConductor
    var cd = BxDF.initCoatedDiffuse(
        TrowbridgeReitz.init(0.15, 0.15),
        1.5,
        spec.specSplat(0.6),
        0.01,
        spec.specZero(),
        0.0,
        10,
        1,
        true,
    );
    const cd_s = cd.sampleF(wo, 0.5, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(cd_s.valid and cd_s.pdf > 0.0 and cd_s.pdf_is_proportional);
    const cd_f = cd.f(wo, cd_s.wi, .radiance);
    const cd_p = cd.pdf(wo, cd_s.wi, .radiance, BxDFReflTransFlags.all);
    try t.expect(cd_p > 0.0 and !spec.specHasNan(cd_f));
    cd.regularize();
    try t.expect(cd.coated_diffuse.top_tr.alpha_x >= 0.1);

    const cd_vol = BxDF.initCoatedDiffuse(
        TrowbridgeReitz.init(0.2, 0.2),
        1.5,
        spec.specSplat(0.5),
        0.5,
        spec.specSplat(0.4),
        0.3,
        10,
        2,
        true,
    );
    const cdv_s = cd_vol.sampleF(wo, 0.6, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(cdv_s.valid and cdv_s.pdf > 0.0);
    const cdv_f = cd_vol.f(wo, cdv_s.wi, .radiance);
    try t.expect(!spec.specHasNan(cdv_f));

    var cc = BxDF.initCoatedConductor(
        TrowbridgeReitz.init(0.1, 0.1),
        1.5,
        TrowbridgeReitz.init(0.05, 0.05),
        spec.specSplat(0.2),
        spec.specSplat(3.0),
        0.01,
        spec.specZero(),
        0.0,
        10,
        1,
        true,
    );
    const cc_s = cc.sampleF(wo, 0.5, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(cc_s.valid and cc_s.pdf > 0.0);
    try t.expect(!spec.specHasNan(cc.f(wo, cc_s.wi, .radiance)));
    cc.regularize();
    try t.expect(cc.coated_conductor.bottom_tr.alpha_x >= 0.1);

    // 6b. DiffuseTransmission & ConductorCu & ThinDielectricSpectral
    const dt = BxDF.initDiffuseTransmission(spec.specSplat(0.3), spec.specSplat(0.5), 1.0);
    try t.expect(dt.flags().isReflective() and dt.flags().isTransmissive() and dt.flags().isDiffuse());
    const dts = dt.sampleF(wo, 0.8, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(dts.valid and dts.flags.isTransmissive());
    _ = dt.fAndPdf(wo, dts.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqAbs(dts.pdf, fused_pdf, tol);

    const cu = BxDF.initConductorCu(TrowbridgeReitz.init(0.2, 0.2), &swl);
    const cus = cu.sampleF(wo, 0.5, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(cus.valid and cus.f[0] > 0.0);

    var swl_thin = spec.sampleVisibleWavelengths(0.6);
    const thin_disp = BxDF.initThinDielectricSpectral(id_glass, &swl_thin);
    try t.expect(swl_thin.secondary_terminated);
    var swl_thin2 = spec.sampleVisibleWavelengths(0.6);
    _ = thin_disp.sampleFSwl(wo, 0.5, u, .radiance, BxDFReflTransFlags.all, &swl_thin2);
    try t.expect(swl_thin2.secondary_terminated);

    // 7. HairBxDF
    const swl_h = spec.sampleVisibleWavelengths(0.25);
    const sa_conc = hairSigmaAFromConcentration(0.5, 0.2, &swl_h);
    const sa_refl = hairSigmaAFromReflectance(spec.specMake(0.4, 0.25, 0.15, 0.1), 0.3);
    // v4 powers and the color-to-absorption conversion.
    const rough = BxDF.initHair(0, 1.55, sa_conc, @as(f32, 0.96), @as(f32, 0.96), 2);
    try t.expectEqual(@as(Float, if (types.float_as_double) 0x1.2fb44ac1265e6p3 else 0x1.2fb44cp3), rough.hair.v[0]);
    try t.expectEqual(@as(Float, if (types.float_as_double) 0x1.1c3278373e404p1 else 0x1.1c327ap1), rough.hair.s);
    const gray = hairSigmaAFromReflectance(spec.specMake(0.5, 0.125, 0.5, 0.125), 0.5);
    try t.expectEqual(@as(Float, if (types.float_as_double) 0x1.0358cb785d483p-6 else 0x1.0358dp-6), gray[0]);
    try t.expectEqual(@as(Float, if (types.float_as_double) 0x1.23c3e4e768f13p-3 else 0x1.23c3e8p-3), gray[1]);
    inline for (0..4) |lane| {
        try t.expect(sa_conc[lane] >= 0.0 and m.cfIsfinite(sa_conc[lane]));
        try t.expect(sa_refl[lane] >= 0.0 and m.cfIsfinite(sa_refl[lane]));
    }
    const hair = BxDF.initHair(0.25, 1.55, sa_conc, 0.3, 0.3, 2.0);
    const hs = hair.sampleF(wo, 0.45, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(hs.valid and hs.pdf > 0.0);
    const hf = hair.fAndPdf(wo, hs.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqRel(hs.pdf, fused_pdf, if (types.float_as_double) 1e-8 else 1e-4);
    try t.expectApproxEqRel(hs.f[0], hf[0], if (types.float_as_double) 1e-8 else 1e-4);

    // 8. NormalizedFresnel
    const nf = BxDF.initNormalizedFresnel(1.3);
    const nfs = nf.sampleF(wo, 0.5, u, .radiance, BxDFReflTransFlags.all);
    try t.expect(nfs.valid and nfs.pdf > 0.0 and nfs.f[0] > 0.0);
}

test "HairBxDF transmission crosses the LogI0 rounding boundary at beta_m = 7/16" {
    const lobe = BxDF.initHair(0, 1.5, spec.specZero(), 0.4375, 0.25, 0);
    const wo = Vec3.init(0, 0, 1);
    const wi = Vec3.init(0, 0, -1);
    const pdf = lobe.pdf(wo, wi, .radiance, BxDFReflTransFlags.all);
    const expected: Float = if (types.float_as_double) 0x1.1ab676d55bfdcp+2 else 0x1.1ab67cp+2;
    try std.testing.expectEqual(expected, pdf);
    try std.testing.expectEqual(expected, lobe.f(wo, wi, .radiance)[0]);
}

test "HairBxDF remaps the residual lobe as in v4" {
    const t = std.testing;
    const hair = BxDF.initHair(0, @as(f32, 1.55), spec.specSplat(@as(f32, 0.2)), 0.25, @as(f32, 0.3), 2);
    const wo = Vec3.init(@as(f32, 0.6), 0, @as(f32, 0.8));
    const bs = hair.sampleF(wo, @as(f32, 0.999), Vec2.init(0.375, 0.625), .radiance, BxDFReflTransFlags.all);
    const z: Float = if (types.float_as_double) 0.275721101047 else 0.275287867;
    const f: Float = if (types.float_as_double) 0.000682247732 else 0.000680743775;
    const pdf: Float = if (types.float_as_double) 0.000287403765 else 0.000286320021;
    try t.expect(bs.valid);
    try t.expectApproxEqAbs(z, bs.wi.z, 3e-6);
    try t.expectApproxEqRel(f, bs.f[0], 1e-4);
    try t.expectApproxEqRel(pdf, bs.pdf, 1e-4);
    try t.expectEqual(hair.f(wo, bs.wi, .radiance)[0], bs.f[0]);
}

test "MeasuredBxDFData file clamps and interpolates wavelengths at normal incidence" {
    const t = std.testing;
    try t.expectError(error.FileNotFound, MeasuredBxDFData.loadFile(t.allocator, "../ll/tests/data/missing-measured.bsdf"));
    try t.expectError(error.InvalidHeader, MeasuredBxDFData.loadFile(t.allocator, "../ll/tests/data/invalid.exr"));
    var data = try MeasuredBxDFData.loadFile(t.allocator, "../ll/tests/data/measured.bsdf");
    defer data.deinit(t.allocator);

    // Lower clamp, first knot, midpoint and upper clamp. At normal incidence
    // the two table slices are 3/8 and 25/64, and NDF/(4*sigma) = 2/9.
    const first: Float = @as(f32, 362.7);
    const swl = SampledWavelengths{ .lambda = .{ 360, first, (first + 828.125) / 2, 830 } };
    const material = BxDF.initMeasured(&data, &swl);
    const n = Vec3.init(0, 0, 1);
    const value = material.f(n, n, .radiance);
    inline for ([_]Float{ 0.375, 0.375, 0.3828125, 0.390625 }, 0..) |slice, i| {
        try t.expectApproxEqAbs(slice * 2 / 9, value[i], 8 * types.machine_eps);
    }
}

test "MeasuredBxDFData binary tensor_file loader and evaluation" {
    const t = std.testing;
    const alloc = t.allocator;

    // Build a minimal valid synthetic isotropic RGL tensor_file in memory
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);

    const FieldSpec = struct {
        name: []const u8,
        shape: []const u64,
        vals: []const f32,
    };
    const spectra = blk: {
        var samples: [16]f32 = undefined;
        for (&samples, 0..) |*v, i| v.* = @as(f32, @floatFromInt(7 + i * 5 % 13)) / 32;
        break :blk samples;
    };
    const specs = [_]FieldSpec{
        .{ .name = "phi_i", .shape = &.{1}, .vals = &.{0} },
        .{ .name = "theta_i", .shape = &.{2}, .vals = &.{ 0.2, 1.57 } },
        .{ .name = "wavelengths", .shape = &.{2}, .vals = &.{ 362.7, 828.125 } },
        .{ .name = "ndf", .shape = &.{ 2, 2 }, .vals = &.{ 0.625, 1, 0.375, 0.8125 } },
        .{ .name = "sigma", .shape = &.{ 2, 2 }, .vals = &.{ 0.5, 0.3125, 0.625, 0.8125 } },
        .{ .name = "vndf", .shape = &.{ 1, 2, 2, 2 }, .vals = &.{ 1, 2, 1, 2, 2, 3, 1, 2 } },
        .{ .name = "luminance", .shape = &.{ 1, 2, 2, 2 }, .vals = &.{ 1, 1, 2, 2, 2, 1, 3, 1 } },
        .{ .name = "spectra", .shape = &.{ 1, 2, 2, 2, 2 }, .vals = &spectra },
    };

    // Compute header size to know exact data offsets
    var header_size: usize = 18;
    for (specs) |sp| {
        header_size += 2 + sp.name.len + 2 + 1 + 8 + sp.shape.len * 8;
    }

    try buf.appendSlice(alloc, "tensor_file\x00");
    try buf.appendSlice(alloc, &.{ 1, 0 });
    var n_fields_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &n_fields_bytes, specs.len, .little);
    try buf.appendSlice(alloc, &n_fields_bytes);

    var cur_off: u64 = header_size;
    for (specs) |sp| {
        var u16b: [2]u8 = undefined;
        var u64b: [8]u8 = undefined;
        std.mem.writeInt(u16, &u16b, @intCast(sp.name.len), .little);
        try buf.appendSlice(alloc, &u16b);
        try buf.appendSlice(alloc, sp.name);
        std.mem.writeInt(u16, &u16b, @intCast(sp.shape.len), .little);
        try buf.appendSlice(alloc, &u16b);
        try buf.append(alloc, 10); // f32 dtype
        std.mem.writeInt(u64, &u64b, cur_off, .little);
        try buf.appendSlice(alloc, &u64b);
        for (sp.shape) |d| {
            std.mem.writeInt(u64, &u64b, d, .little);
            try buf.appendSlice(alloc, &u64b);
        }
        cur_off += sp.vals.len * 4;
    }
    for (specs) |sp| {
        for (sp.vals) |v| {
            var fb: [4]u8 = undefined;
            std.mem.writeInt(u32, &fb, @bitCast(v), .little);
            try buf.appendSlice(alloc, &fb);
        }
    }

    var mdata = try MeasuredBxDFData.loadMem(alloc, buf.items);
    defer mdata.deinit(alloc);
    try t.expect(mdata.isotropic);
    try t.expectEqual(@as(usize, 2), mdata.wavelengths.len);

    // CPU v4 uses Float spectra, binary32 interpolation weights, and
    // different multiplication orders for direct and sampled evaluation.
    const swl = SampledWavelengths{ .lambda = .{ 409.875, 534.125, 627.75, 765 } };
    const mbxdf = BxDF.initMeasured(&mdata, &swl);
    const wo = Vec3.init(0.36, 0.48, 0.8);
    const wi = Vec3.init(-wo.y, wo.x, wo.z);
    const u = Vec2.init(0.328125, 0.453125);
    const ms = mbxdf.sampleF(wo, 0.5, u, .radiance, .all);
    try t.expect(ms.valid and ms.pdf > 0.0 and ms.f[0] > 0.0);
    const expected = if (Float == f64) .{
        .f = Float4{ 0x1.1812f12b4722fp-3, 0x1.23c0d9a25f903p-3, 0x1.2c8dcf2308edfp-3, 0x1.39748b631818bp-3 },
        .pdf = @as(Float, 0x1.e2f5dd1aa07efp-5),
        .wi = Vec3.init(-0x1.05d80f53d5bdp-3, -0x1.575b05497b2cap-3, 0x1.f47d847fca7c8p-1),
        .sample = Float4{ 0x1.a45bea5d017a4p-4, 0x1.b392661bc36b3p-4, 0x1.bf08f978700b7p-4, 0x1.cfd6edc6fcc4bp-4 },
        .sample_pdf = @as(Float, 0x1.61bfa9489d8b8p-3),
        .pole_pdf = @as(Float, 0x1.45855605e1ddep+17),
        .seam_pdf = @as(Float, 0x1.23dee28fb17f3p-1),
        .seam_eval = @as(Float, 0x1.23dee28fb17f3p-1),
    } else .{
        .f = Float4{ 0x1.1812fp-3, 0x1.23c0dap-3, 0x1.2c8dcep-3, 0x1.39748ap-3 },
        .pdf = @as(Float, 0x1.e2f5dcp-5),
        .wi = Vec3.init(-0x1.05d7f2p-3, -0x1.575b1cp-3, 0x1.f47d82p-1),
        .sample = Float4{ 0x1.a45beep-4, 0x1.b3926cp-4, 0x1.bf08fep-4, 0x1.cfd6f2p-4 },
        .sample_pdf = @as(Float, 0x1.61bfaep-3),
        .pole_pdf = @as(Float, 0x1.458556p+17),
        .seam_pdf = @as(Float, 0x1.23deecp-1),
        .seam_eval = @as(Float, 0x1.23deecp-1),
    };
    var pdf: Float = 0;
    const f = mbxdf.fAndPdf(wo, wi, .radiance, .all, &pdf);
    try t.expectEqual(expected.f, f);
    try t.expectEqual(expected.f, mbxdf.f(wo, wi, .radiance));
    try t.expectEqual(expected.pdf, pdf);
    try t.expectEqual(pdf, mbxdf.pdf(wo, wi, .radiance, .all));
    try t.expectEqual(expected.wi, ms.wi);
    try t.expectEqual(expected.sample, ms.f);
    try t.expectEqual(expected.sample_pdf, ms.pdf);
    const pole = Vec3.init(0, 0, 1);
    try t.expectEqual(expected.pole_pdf, mbxdf.pdf(pole, pole, .radiance, .all));
    var pdf_check: Float = 0.0;
    const f_check = mbxdf.fAndPdf(wo, ms.wi, .radiance, BxDFReflTransFlags.all, &pdf_check);
    try t.expectApproxEqRel(ms.pdf, pdf_check, if (types.float_as_double) 1e-6 else 1e-3);
    try t.expectApproxEqRel(ms.f[0], f_check[0], if (types.float_as_double) 1e-6 else 1e-3);
    // An out-of-range VNDF azimuth used to wrap to the opposite PDF seam.
    const z: Float = 0.734375;
    const seam = Vec3.init(m.cfSqrt(1 - z * z), 0, z);
    const angles = mdata.vndf.angles(0, vm.sphericalTheta(seam));
    for ([_]Float{ 1, types.one_minus_eps }) |uy| {
        const edge = Vec2.init(0.25, uy);
        const lum = mdata.luminance.sample2(edge, &angles);
        const normal = mdata.vndf.sample2(lum.p, &angles);
        try t.expectEqual(types.one_minus_eps, normal.p.y);
        const s = mbxdf.sampleF(seam, 0.5, edge, .radiance, .all);
        try t.expect(s.valid and s.wi.y > 0);
        try t.expectEqual(expected.seam_pdf, s.pdf);
        try t.expectEqual(expected.seam_eval, mbxdf.pdf(seam, s.wi, .radiance, .all));
    }
    // Rotated directions on both sides of the seam and a nearly axial normal.
    for ([_]Float{ 856, 7136, 0 }) |k| {
        const w = if (k == 0) pole else vm.sphericalDirection(seam.x, z, 2 * types.pi * k / 8192);
        const edge = if (k == 0)
            Vec2.init(if (Float == f32) 0x1p-7 else 0x1p-15, 0.25)
        else
            Vec2.init(0.25, if (k == 856) 1.0 - types.one_minus_eps else types.one_minus_eps);
        for ([_]Vec3{ w, w.neg() }) |direction| {
            const s = mbxdf.sampleF(direction, 0.5, edge, .radiance, .all);
            try t.expect(s.valid and s.pdf > 0 and std.math.isFinite(s.pdf));
            try t.expectEqual(s.pdf, mbxdf.pdf(direction, s.wi, .radiance, .all));
            try t.expectEqual(s.f, mbxdf.f(direction, s.wi, .radiance));
        }
    }
    var zeros: [8]Float = @splat(0);
    for ([_]*PiecewiseLinear2D{ &mdata.luminance, &mdata.vndf }) |table| {
        const saved = table.*;
        defer table.* = saved;
        table.marginal_cdf = zeros[0..4];
        table.conditional_cdf = &zeros;
        table.data = &zeros;
        try t.expect(!mbxdf.sampleF(wo, 0.5, u, .radiance, .all).valid);
    }
    // A black spectrum suppresses only the combined PDF.
    @memset(mdata.spectra.data, 0);
    try t.expectEqual(spec.specZero(), mbxdf.fAndPdf(wo, wi, .radiance, .all, &pdf));
    try t.expectEqual(@as(Float, 0), pdf);
    try t.expectEqual(expected.pdf, mbxdf.pdf(wo, wi, .radiance, .all));
}

test "thin glass sums internal reflections and normalizes forced events" {
    const t = std.testing;
    const bk7 = spec_data.findNamedSpectrumId("glass-BK7").?;
    var swl = SampledWavelengths{ .lambda = .{ 520, 630, 410, 454 }, .pdf = @splat(0.5) };
    const sheet = BxDF.initThinDielectricSpectral(bk7, &swl);
    const eta: Float = 1.5201596882463; // BK7 knot at 520 nm
    try t.expectEqual(eta, sheet.thin_dielectric.eta);
    try t.expect(swl.secondary_terminated and sheet.thin_dielectric.is_dispersive);
    try t.expectEqual(Float4{ 0.125, 0, 0, 0 }, swl.pdf);

    // At normal incidence the geometric series sums to 2R/(1+R),
    // where R = ((eta-1)/(eta+1))^2 for a single interface.
    const reflectance = (eta - 1) * (eta - 1) / (eta * eta + 1);
    const uv = Vec2.init(0, 0);
    for ([_]Float{ -1, 1 }) |side| {
        const wo = Vec3.init(0, 0, side);
        for ([_]bool{ false, true }) |is_reflection| {
            const weight = if (is_reflection) reflectance else 1 - reflectance;
            const s = sheet.sampleFSwl(wo, if (is_reflection) 0.0625 else 0.125, uv, .radiance, .all, &swl);
            try t.expect(s.valid and s.eta == 1 and swl.pdf[0] == 0.125);
            const flags = if (is_reflection) BxDFFlags.specular_reflection else BxDFFlags.specular_transmission;
            try t.expectEqual(flags, s.flags);
            try t.expectEqual(if (is_reflection) wo else wo.neg(), s.wi);
            try t.expectApproxEqAbs(weight, s.pdf, 8 * types.machine_eps);
            const mask = if (is_reflection) BxDFReflTransFlags.reflection else BxDFReflTransFlags.transmission;
            const forced = sheet.sampleF(wo, if (is_reflection) 0.875 else 0.03125, uv, .importance, mask);
            try t.expect(forced.valid and forced.pdf == 1);
            try t.expectEqual(s.wi, forced.wi);
            try t.expectEqual(s.f, forced.f);
            inline for (0..4) |i| try t.expectApproxEqAbs(weight, s.f[i], 8 * types.machine_eps);
        }
    }
}

test "one-sided coating leaves the diffuse or conductor base exposed on the back" {
    const t = std.testing;
    const top = TrowbridgeReitz.init(0.125, 0.125);
    const r = Float4{ 0.125, 0.25, 0.5, 0.75 };
    const matte = BxDF.initCoatedDiffuse(top, 1.5, r, 0.25, spec.specZero(), 0, 4, 1, false);
    const base = TrowbridgeReitz.init(0.5, 0.25);
    const metal = BxDF.initCoatedConductor(top, 1.5, base, spec.specSplat(2), spec.specSplat(1), 0.25, spec.specZero(), 0, 4, 1, false);
    const n = Vec3.init(0, 0, -1);
    const diffuse = matte.f(n, n, .radiance);
    const glossy = metal.f(n, n, .radiance);
    // eta=2, k=1 gives F=1/5. With D=8/pi and G=1, F*D*G/4 = 2/(5*pi).
    inline for (0..4) |i| {
        try t.expectEqual(r[i] * types.inv_pi, diffuse[i]);
        try t.expectApproxEqAbs(2 / (5 * types.pi), glossy[i], 8 * types.machine_eps);
    }
}

test "v4 conductor rounding and scattering inside the coating" {
    const t = std.testing;
    const base = TrowbridgeReitz.init(@as(f32, 0.49), @as(f32, 0.49));
    const eta = spec.specSplat(@as(f32, 0.13));
    const k = spec.specSplat(3);
    const metal = BxDF.initConductor(base, eta, k);
    const coat = BxDF.initCoatedConductor(
        TrowbridgeReitz.init(@as(f32, 0.4), @as(f32, 0.4)),
        1.5,
        base,
        eta,
        k,
        @as(f32, 0.6),
        spec.specSplat(@as(f32, 0.86)),
        @as(f32, 0.23),
        10,
        1,
        true,
    );
    const wi = sampling.sampleUniformHemisphere(Vec2.init(1.0 / 6.0, 0));
    var rng = PbrtRNG.init(293, 105);
    for (0..8) |i| {
        const uc = rng.nextFloat();
        const ux = rng.nextFloat();
        const uy = rng.nextFloat();
        if (i != 0 and i != 7) continue;
        const wo = sampling.sampleUniformHemisphere(Vec2.init(@as(Float, @floatFromInt(i + 1)) / 10.0, 0));
        const b = if (i == 0) &metal else &coat;
        var pdf: Float = 0;
        const f = b.fAndPdf(wo, wi, .radiance, BxDFReflTransFlags.all, &pdf);
        const s = b.sampleF(wo, uc, Vec2.init(ux, uy), .radiance, BxDFReflTransFlags.all);
        try t.expect(s.valid);
        try t.expectEqual(b.f(wo, wi, .radiance)[0], f[0]);
        if (Float == f32) {
            try t.expectEqual(@as(u32, if (i == 0) 0x3e8e62e9 else 0x3da578d9), types.floatToBits(f[0]));
            try t.expectEqual(@as(u32, if (i == 0) 0x3ff369dc else 0x396528ef), types.floatToBits(s.f[0]));
            if (i != 0) try t.expectEqual(0x3dd0982d, types.floatToBits(pdf));
        } else {
            try t.expectEqual(@as(u64, if (i == 0) 0x3fd1cc5d1b42b349 else 0x3f902759fa115c26), types.floatToBits(f[0]));
            try t.expectEqual(@as(u64, if (i == 0) 0x3fc0bab22243cc9f else 0x3e9b67e0cd47ed15), types.floatToBits(s.f[0]));
            if (i != 0) try t.expectEqual(0x3fb1331bd55491c3, types.floatToBits(pdf));
        }
    }
}
