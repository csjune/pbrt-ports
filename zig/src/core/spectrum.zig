// zig/src/core/spectrum.zig — Hero-Wavelength SampledSpectrum (Float4 SIMD),
// RGB2Spec (@embedFile), RGBColorSpace, Blackbody, CIE D, Named Spectra & 17 Camera PixelSensors.
// Exact pbrt-v4 & c/ parity (both FP32 and FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("vecmath.zig");
const spec_data = @import("../data/spectrum_data.zig");
const luts = @import("../data/embedded_luts.zig");

const Float = types.Float;
const Float4 = types.Float4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Mat3 = vm.Mat3;

pub const lambda_min: Float = 360.0;
pub const lambda_max: Float = 830.0;
pub const n_cie_samples: usize = 471;
pub const cie_y_integral: Float = 106.856895;
pub const n_spectrum: usize = 4;

// ============================================================================
// 1. SampledSpectrum (4-wide SIMD) & SampledWavelengths
// ============================================================================

pub const SampledSpectrum = Float4;

pub const SampledWavelengths = struct {
    lambda: Float4 = .{ 400.0, 500.0, 600.0, 700.0 },
    pdf: Float4 = .{ 1.0, 1.0, 1.0, 1.0 },
    secondary_terminated: bool = false,

    pub inline fn terminateSecondary(swl: *SampledWavelengths) void {
        if (swl.secondary_terminated) return;
        if (swl.pdf[1] == 0.0 and swl.pdf[2] == 0.0 and swl.pdf[3] == 0.0) {
            swl.secondary_terminated = true;
            return;
        }
        swl.pdf[0] *= 0.25;
        swl.pdf[1] = 0.0;
        swl.pdf[2] = 0.0;
        swl.pdf[3] = 0.0;
        swl.secondary_terminated = true;
    }
};

pub inline fn specSplat(v: Float) SampledSpectrum {
    return @splat(v);
}
pub inline fn specZero() SampledSpectrum {
    return @splat(0.0);
}
pub inline fn specMake(a: Float, b: Float, c: Float, d: Float) SampledSpectrum {
    return .{ a, b, c, d };
}
pub inline fn specIsZero(s: SampledSpectrum) bool {
    return s[0] == 0.0 and s[1] == 0.0 and s[2] == 0.0 and s[3] == 0.0;
}
pub inline fn specAnyNonzero(s: SampledSpectrum) bool {
    return !specIsZero(s);
}
pub inline fn specHasNan(s: SampledSpectrum) bool {
    return m.cfIsnan(s[0]) or m.cfIsnan(s[1]) or m.cfIsnan(s[2]) or m.cfIsnan(s[3]);
}
pub inline fn specMaxComp(s: SampledSpectrum) Float {
    return types.fmax(types.fmax(s[0], s[1]), types.fmax(s[2], s[3]));
}
pub inline fn specMinComp(s: SampledSpectrum) Float {
    return types.fmin(types.fmin(s[0], s[1]), types.fmin(s[2], s[3]));
}
pub inline fn specAvg(s: SampledSpectrum) Float {
    return 0.25 * (s[0] + s[1] + s[2] + s[3]);
}
pub inline fn specClampZero(s: SampledSpectrum) SampledSpectrum {
    return .{
        types.fmax(0.0, s[0]),
        types.fmax(0.0, s[1]),
        types.fmax(0.0, s[2]),
        types.fmax(0.0, s[3]),
    };
}
pub inline fn specClamp(s: SampledSpectrum, lo: Float, hi: Float) SampledSpectrum {
    return .{
        types.fclamp(s[0], lo, hi),
        types.fclamp(s[1], lo, hi),
        types.fclamp(s[2], lo, hi),
        types.fclamp(s[3], lo, hi),
    };
}
pub inline fn specSafeDiv(a: SampledSpectrum, b: SampledSpectrum) SampledSpectrum {
    return .{
        if (b[0] != 0.0) a[0] / b[0] else 0.0,
        if (b[1] != 0.0) a[1] / b[1] else 0.0,
        if (b[2] != 0.0) a[2] / b[2] else 0.0,
        if (b[3] != 0.0) a[3] / b[3] else 0.0,
    };
}
pub inline fn specExp(s: SampledSpectrum) SampledSpectrum {
    return m.cfExp4(s);
}
pub inline fn specSqrt(s: SampledSpectrum) SampledSpectrum {
    return .{ m.cfSafeSqrt(s[0]), m.cfSafeSqrt(s[1]), m.cfSafeSqrt(s[2]), m.cfSafeSqrt(s[3]) };
}
pub inline fn specLerp(t: Float, a: SampledSpectrum, b: SampledSpectrum) SampledSpectrum {
    return a * specSplat(1.0 - t) + b * specSplat(t);
}

// ============================================================================
// 2. Visible Wavelength Sampling & CIE XYZ Conversion
// ============================================================================

pub fn sampleVisibleWavelengths(u: Float) SampledWavelengths {
    var swl = SampledWavelengths{ .secondary_terminated = false };
    inline for (0..n_spectrum) |i| {
        var up = u + @as(Float, @floatFromInt(i)) / @as(Float, n_spectrum);
        if (up > 1.0) up -= 1.0;
        // The CPU inverse and PDF use binary32 constants in both modes.
        // Keep both products separate: the FP32 u == 1 lane is in range.
        const t = @as(f32, 0.85691062) - @as(f32, 1.82750197) * up;
        const lambda = 538.0 - @as(f32, 138.888889) * m.cfAtanh(t);
        swl.lambda[i] = lambda;
        if (lambda < lambda_min or lambda > lambda_max) {
            swl.pdf[i] = 0.0;
        } else {
            const ch = m.cfCosh(@as(f32, 0.0072) * (lambda - 538.0));
            swl.pdf[i] = @as(f32, 0.0039398042) / (ch * ch);
        }
    }
    return swl;
}

pub fn sampleUniformWavelengths(u: Float, lmin: Float, lmax: Float) SampledWavelengths {
    var swl = SampledWavelengths{ .secondary_terminated = false };
    const span = lmax - lmin;
    const l0 = types.flerp(u, lmin, lmax);
    const delta = span * 0.25;
    const p = 1.0 / span;
    swl.lambda[0] = l0;
    swl.pdf[0] = p;
    inline for (1..4) |i| {
        var li = swl.lambda[i - 1] + delta;
        if (li > lmax) li = lmin + (li - lmax);
        swl.lambda[i] = li;
        swl.pdf[i] = p;
    }
    return swl;
}

/// DenselySampledSpectrum uses lround (half away from zero).
pub inline fn spectralIndex(lambda_nm: Float) ?usize {
    if (!(lambda_nm >= lambda_min - 0.5 and lambda_nm < lambda_max + 0.5)) return null;
    const idx: i32 = @as(i32, @intFromFloat(lambda_nm + 0.5)) - @as(i32, @intFromFloat(lambda_min));
    if (idx < 0 or idx >= n_cie_samples) return null;
    return @intCast(idx);
}

pub fn cieXyzEval(lambda_nm: Float) Vec3 {
    const idx = spectralIndex(lambda_nm) orelse return Vec3.zero();
    return .{
        .x = spec_data.spec_CIE_X[idx],
        .y = spec_data.spec_CIE_Y[idx],
        .z = spec_data.spec_CIE_Z[idx],
    };
}

pub fn swlToXyz(L: SampledSpectrum, swl: *const SampledWavelengths) Vec3 {
    // SampledSpectrum::ToXYZ weights each lane before dividing by its PDF.
    var x = specZero();
    var y = specZero();
    var z = specZero();
    inline for (0..4) |i| {
        if (spectralIndex(swl.lambda[i])) |idx| {
            x[i] = spec_data.spec_CIE_X[idx];
            y[i] = spec_data.spec_CIE_Y[idx];
            z[i] = spec_data.spec_CIE_Z[idx];
        }
    }
    return .{
        .x = specAvg(specSafeDiv(x * L, swl.pdf)) / cie_y_integral,
        .y = specAvg(specSafeDiv(y * L, swl.pdf)) / cie_y_integral,
        .z = specAvg(specSafeDiv(z * L, swl.pdf)) / cie_y_integral,
    };
}

pub fn swlToY(L: SampledSpectrum, swl: *const SampledWavelengths) Float {
    var weighted = specZero();
    inline for (0..4) |i| {
        if (spectralIndex(swl.lambda[i])) |idx| {
            weighted[i] = spec_data.spec_CIE_Y[idx] * L[i];
        }
    }
    const terms = specSafeDiv(weighted, swl.pdf);
    const sy = terms[0] + terms[1] + terms[2] + terms[3];
    return (sy * 0.25) / cie_y_integral;
}

// ============================================================================
// 3. Blackbody, Piecewise Linear, Named Spectra & CIE D
// ============================================================================

const c_light: Float = @as(f32, 299792458.0);
const planck_h: Float = @as(f32, 6.62606957e-34);
const boltzmann_k: Float = @as(f32, 1.3806488e-23);

pub const BlackbodyCache = struct {
    cached_lambda: Float4 = specZero(),
    lambda5: Float4 = specZero(),
    lambda_k: Float4 = specZero(),
    ready: bool = false,
};

fn planckRadiance(lambda5: Float, lambda_k: Float, T: Float) Float {
    const arg = (planck_h * c_light) / (lambda_k * T);
    const e: Float = vm.fastExp(arg);
    const denom = lambda5 * (e - 1.0);
    return if (denom > 0.0) (2.0 * planck_h * c_light * c_light) / denom else 0.0;
}

pub fn blackbody(lambda_nm: Float, T: Float) Float {
    if (!(T > 0.0 and lambda_nm > 0.0)) return 0.0;
    const l = lambda_nm * @as(f32, 1e-9);
    const l2 = l * l;
    return planckRadiance(l2 * l2 * l, l * boltzmann_k, T);
}

pub fn blackbodyNorm(lambda_nm: Float, T: Float) Float {
    if (!(T > 0.0)) return 0.0;
    const lmax = @as(f32, 2.8977721e-3) / T;
    const peak = blackbody(lmax * 1e9, T);
    return if (peak > 0.0) blackbody(lambda_nm, T) * (1.0 / peak) else 0.0;
}

pub fn blackbodyCached(T: Float, normalize: bool, swl: *const SampledWavelengths, cache: *BlackbodyCache) SampledSpectrum {
    if (!(T > 0.0)) return specZero();
    if (!cache.ready or @reduce(.Or, cache.cached_lambda != swl.lambda)) {
        const l = swl.lambda * specSplat(@as(f32, 1e-9));
        const l2 = l * l;
        cache.cached_lambda = swl.lambda;
        cache.lambda5 = l2 * l2 * l;
        cache.lambda_k = l * specSplat(boltzmann_k);
        cache.ready = true;
    }
    var sc: Float = 1.0;
    if (normalize) {
        const lmax = @as(f32, 2.8977721e-3) / T;
        const peak = blackbody(lmax * 1e9, T);
        if (!(peak > 0.0)) return specZero();
        sc = 1.0 / peak;
    }
    const valid = cache.lambda_k > specZero();
    const safe_lk = @select(Float, valid, cache.lambda_k, specSplat(1.0));
    const arg = specSplat(planck_h * c_light) / (safe_lk * specSplat(T));
    const e4 = vm.fastExp4(arg);
    const denom = cache.lambda5 * (e4 - specSplat(1.0));
    const good = valid & (denom > specZero()) & (denom < specSplat(std.math.inf(Float)));
    const safe_denom = @select(Float, good, denom, specSplat(1.0));
    const le = @select(Float, good, specSplat(2.0 * planck_h * c_light * c_light) / safe_denom, specZero());
    return le * specSplat(sc);
}

pub fn blackbodySample(T: Float, normalize: bool, swl: *const SampledWavelengths) SampledSpectrum {
    var cache = BlackbodyCache{};
    return blackbodyCached(T, normalize, swl, &cache);
}

// Inline and file spectra use the original knots without the padding
// that FromInterleaved adds to built-in tables.
pub fn piecewiseLinearEval(pairs: []const Float, lambda_nm: Float) Float {
    const n = pairs.len / 2;
    if (n == 0 or lambda_nm < pairs[0] or lambda_nm > pairs[2 * (n - 1)]) return 0;
    return evalScaledPairs(pairs, lambda_nm, 1);
}

pub fn evalPairsClamped(pairs: []const Float, lambda_nm: Float) Float {
    return evalScaledPairs(pairs, lambda_nm, 1.0);
}

fn evalScaledPairs(pairs: []const Float, lambda_nm: Float, scale: Float) Float {
    if (pairs.len < 2) return 0.0;
    const n = pairs.len / 2;
    if (n == 1 or lambda_nm <= pairs[0]) return pairs[1] * scale;
    if (lambda_nm >= pairs[2 * (n - 1)]) return pairs[2 * n - 1] * scale;
    var lo: usize = 0;
    var hi: usize = n - 1;
    while (lo + 1 < hi) {
        const mid = (lo + hi) >> 1;
        if (pairs[2 * mid] <= lambda_nm) lo = mid else hi = mid;
    }
    const l0 = pairs[2 * lo];
    const l1 = pairs[2 * (lo + 1)];
    const t = if (l1 > l0) ((lambda_nm - l0) / (l1 - l0)) else 0.0;
    return types.flerp(t, pairs[2 * lo + 1] * scale, pairs[2 * (lo + 1) + 1] * scale);
}

// FromInterleaved pads only the missing ends of the visible range. Even
// identical endpoint values round at each of the two products in Lerp.
fn evalInterleaved(pairs: []const Float, lambda_nm: Float, scale: Float) Float {
    if (pairs.len < 2) return 0;
    if (lambda_nm < pairs[0]) {
        if (pairs[0] <= lambda_min or lambda_nm < 359) return 0;
        const v = pairs[1] * scale;
        return types.flerp((lambda_nm - 359) / (pairs[0] - 359), v, v);
    }
    const last = pairs[pairs.len - 2];
    if (lambda_nm > last) {
        if (last >= lambda_max or lambda_nm > 831) return 0;
        const v = pairs[pairs.len - 1] * scale;
        return types.flerp((lambda_nm - last) / (831 - last), v, v);
    }
    return evalScaledPairs(pairs, lambda_nm, scale);
}

var g_named_lock: thread.SpinLock = .{};
var g_named_ready: std.atomic.Value(u32) = .init(0);
var g_named_norm_scales: [128]Float = @splat(1.0);
var g_named_has_dense: [128]bool = @splat(false);
var g_named_dense_buf: [128][n_cie_samples]Float = undefined;
var g_named_has_hint: [128]bool = @splat(false);
var g_named_hint_buf: [128][471]u8 = undefined;

fn ensureNamedNormScales() void {
    if (g_named_ready.load(.acquire) != 0) return;
    g_named_lock.lock();
    defer g_named_lock.unlock();
    if (g_named_ready.load(.monotonic) != 0) return;

    const cnt = @min(spec_data.named_spectra.len, 128);
    for (0..cnt) |id| {
        const entry = spec_data.named_spectra[id];
        if (entry.normalize) {
            var ip: Float = 0.0;
            for (0..n_cie_samples) |k| {
                const lam = lambda_min + @as(Float, @floatFromInt(k));
                ip += evalInterleaved(entry.data, lam, 1) * spec_data.spec_CIE_Y[k];
            }
            g_named_norm_scales[id] = if (ip > 0.0) cie_y_integral / ip else 1.0;
        } else {
            g_named_norm_scales[id] = 1.0;
        }

        // Only integer-bin illuminants can use a table of rounded values.
        // For arbitrary wavelengths cache the original interval, not its value.
        const n = entry.data.len / 2;
        if (entry.normalize) {
            const sc = g_named_norm_scales[id];
            for (0..n_cie_samples) |k| {
                g_named_dense_buf[id][k] = evalInterleaved(entry.data, lambda_min + @as(Float, @floatFromInt(k)), sc);
            }
            g_named_has_dense[id] = true;
        }
        if (n > 1 and n <= 255) {
            var lo: usize = 0;
            for (0..n_cie_samples) |k| {
                const lam = lambda_min + @as(Float, @floatFromInt(k));
                while (lo + 1 < n - 1 and entry.data[2 * (lo + 1)] <= lam) lo += 1;
                g_named_hint_buf[id][k] = @intCast(lo);
            }
            g_named_has_hint[id] = true;
        }
    }
    g_named_ready.store(1, .release);
}

inline fn namedEvalReady(id: usize, lambda_nm: Float) Float {
    if (id < 128 and lambda_nm >= lambda_min and lambda_nm <= lambda_max) {
        if (g_named_has_hint[id]) {
            const pairs = spec_data.named_spectra[id].data;
            const n = pairs.len / 2;
            if (lambda_nm < pairs[0] or lambda_nm > pairs[2 * (n - 1)])
                return evalInterleaved(pairs, lambda_nm, g_named_norm_scales[id]);
            var lo: usize = g_named_hint_buf[id][@intFromFloat(lambda_nm - lambda_min)];
            while (lo + 1 < n - 1 and pairs[2 * (lo + 1)] <= lambda_nm) lo += 1;
            const l0 = pairs[2 * lo];
            const l1 = pairs[2 * (lo + 1)];
            const t = if (l1 > l0) ((lambda_nm - l0) / (l1 - l0)) else 0.0;
            const sc = g_named_norm_scales[id];
            return types.flerp(t, pairs[2 * lo + 1] * sc, pairs[2 * (lo + 1) + 1] * sc);
        }
    }
    return evalInterleaved(spec_data.named_spectra[id].data, lambda_nm, if (id < 128) g_named_norm_scales[id] else 1.0);
}

pub fn namedSpectrumEval(id: i32, lambda_nm: Float) Float {
    if (id < 0 or @as(usize, @intCast(id)) >= spec_data.named_spectra.len) return 0.0;
    ensureNamedNormScales();
    return namedEvalReady(@intCast(id), lambda_nm);
}

pub fn namedSpectrumSample(id: i32, swl: *const SampledWavelengths) SampledSpectrum {
    if (id < 0 or @as(usize, @intCast(id)) >= spec_data.named_spectra.len) return specZero();
    ensureNamedNormScales();
    const uid: usize = @intCast(id);
    return .{
        namedEvalReady(uid, swl.lambda[0]),
        namedEvalReady(uid, swl.lambda[1]),
        namedEvalReady(uid, swl.lambda[2]),
        namedEvalReady(uid, swl.lambda[3]),
    };
}

pub fn cieDSpectrum(temperature: Float, lambda_nm: Float) Float {
    // Spectra::D rounds its literals and coefficient products to f32
    // before evaluating the daylight model in the active precision.
    const cct = temperature * @as(f32, 1.4388) / @as(f32, 1.4380);
    if (cct < 4000.0) return blackbodyNorm(lambda_nm, cct);
    const x: Float = if (cct <= 7000.0)
        (@as(f32, -4.607) * 1e9) / (cct * cct * cct) + (@as(f32, 2.9678) * 1e6) / (cct * cct) +
            (@as(f32, 0.09911) * 1e3) / cct + @as(f32, 0.244063)
    else
        (@as(f32, -2.0064) * 1e9) / (cct * cct * cct) + (@as(f32, 1.9018) * 1e6) / (cct * cct) +
            (@as(f32, 0.24748) * 1e3) / cct + @as(f32, 0.23704);
    const y = -3.0 * x * x + @as(f32, 2.870) * x - @as(f32, 0.275);
    const M = @as(f32, 0.0241) + @as(f32, 0.2562) * x - @as(f32, 0.7341) * y;
    const M1 = (@as(f32, -1.3515) - @as(f32, 1.7703) * x + @as(f32, 5.9114) * y) / M;
    const M2 = (@as(f32, 0.0300) - @as(f32, 31.4424) * x + @as(f32, 30.0717) * y) / M;

    const s_lam = &spec_data.spec_CIE_S_lambda;
    if (lambda_nm < s_lam[0] or lambda_nm > s_lam[s_lam.len - 1]) return 0.0;
    const idx = vm.findInterval(Float, s_lam, lambda_nm);
    const l0 = s_lam[idx];
    const l1 = s_lam[idx + 1];
    const t = if (l1 > l0) ((lambda_nm - l0) / (l1 - l0)) else 0.0;
    const a: Float = @floatCast(@as(f64, @floatCast(spec_data.spec_CIE_S0[idx] + M1 * spec_data.spec_CIE_S1[idx] + M2 * spec_data.spec_CIE_S2[idx])) * 0.01);
    const b: Float = @floatCast(@as(f64, @floatCast(spec_data.spec_CIE_S0[idx + 1] + M1 * spec_data.spec_CIE_S1[idx + 1] + M2 * spec_data.spec_CIE_S2[idx + 1])) * 0.01);
    return types.flerp(t, a, b);
}

// ============================================================================
// 4. RGBSigmoidPolynomial, RGBToSpectrumTable & RGBColorSpace
// ============================================================================

pub const ColorSpaceId = enum(u8) {
    srgb = 0,
    dci_p3 = 1,
    rec2020 = 2,
    aces2065_1 = 3,
};

pub const RGBSigmoidPoly = struct {
    c0: Float = 0,
    c1: Float = 0,
    c2: Float = 0,

    pub inline fn eval(p: RGBSigmoidPoly, lambda_nm: Float) Float {
        return sigmoidS(m.cfFma(lambda_nm, m.cfFma(lambda_nm, p.c0, p.c1), p.c2));
    }

    pub inline fn sample(p: RGBSigmoidPoly, swl: *const SampledWavelengths) SampledSpectrum {
        if (m.cfIsinf(p.c2)) return specSplat(if (p.c2 > 0.0) 1.0 else 0.0);
        const lam = swl.lambda;
        const x = @mulAdd(Float4, lam, @mulAdd(Float4, lam, specSplat(p.c0), specSplat(p.c1)), specSplat(p.c2));
        const d = specSplat(2.0) * @sqrt(specSplat(1.0) + x * x);
        return specSplat(0.5) + x / d;
    }
};

pub inline fn sigmoidS(x: Float) Float {
    if (m.cfIsinf(x)) return if (x > 0.0) 1.0 else 0.0;
    return 0.5 + x / (2.0 * m.cfSqrt(1.0 + x * x));
}

pub const RGBColorSpace = struct {
    id: ColorSpaceId,
    name: []const u8,
    r: Vec2,
    g: Vec2,
    b: Vec2,
    w: Vec2,
    xyz_from_rgb: Mat3,
    rgb_from_xyz: Mat3,
    illuminant_id: i32,
    rgb2spec_blob: []const u8,
};

fn illuminantXyz(comptime daylight: bool, id: i32, temperature: Float) Vec3 {
    var wx: Float = 0.0;
    var wy: Float = 0.0;
    var wz: Float = 0.0;
    for (0..n_cie_samples) |k| {
        const lam = lambda_min + @as(Float, @floatFromInt(k));
        const iv = if (daylight) cieDSpectrum(temperature, lam) else namedSpectrumEval(id, lam);
        wx += iv * spec_data.spec_CIE_X[k];
        wy += iv * spec_data.spec_CIE_Y[k];
        wz += iv * spec_data.spec_CIE_Z[k];
    }
    return Vec3.init(wx / cie_y_integral, wy / cie_y_integral, wz / cie_y_integral);
}

pub fn daylightXyz(temperature: Float) Vec3 {
    return illuminantXyz(true, -1, temperature);
}

pub fn namedSpectrumXyz(id: i32) Vec3 {
    return illuminantXyz(false, id, 0);
}

pub fn whiteBalanceRgb(src_white_xy: Vec2, cs: *const RGBColorSpace) Mat3 {
    const wb = whiteBalanceMat(src_white_xy, cs.w);
    return Mat3.mul(Mat3.mul(cs.rgb_from_xyz, wb), cs.xyz_from_rgb);
}

var g_cs_lock: thread.SpinLock = .{};
var g_cs_ready: std.atomic.Value(u32) = .init(0);
var g_colorspaces: [4]RGBColorSpace = undefined;

fn initSingleColorSpace(
    cs: *RGBColorSpace,
    id: ColorSpaceId,
    name: []const u8,
    r: Vec2,
    g: Vec2,
    b: Vec2,
    illum_name: []const u8,
    blob: []const u8,
) void {
    cs.id = id;
    cs.name = name;
    cs.r = r;
    cs.g = g;
    cs.b = b;
    cs.illuminant_id = spec_data.findNamedSpectrumId(illum_name) orelse -1;
    cs.rgb2spec_blob = blob;

    const W = namedSpectrumXyz(cs.illuminant_id);
    cs.w = xyzToXy(W);

    const R = xyToXyz(r, 1.0);
    const G = xyToXyz(g, 1.0);
    const B = xyToXyz(b, 1.0);
    const rgb_mat = Mat3{ .m = .{
        .{ R.x, G.x, B.x },
        .{ R.y, G.y, B.y },
        .{ R.z, G.z, B.z },
    } };
    const rgb_inv = rgb_mat.inverse() orelse Mat3.identity();
    const C = rgb_inv.mulVec(W);
    const diag = Mat3{ .m = .{
        .{ C.x, 0, 0 },
        .{ 0, C.y, 0 },
        .{ 0, 0, C.z },
    } };
    cs.xyz_from_rgb = Mat3.mul(rgb_mat, diag);
    cs.rgb_from_xyz = cs.xyz_from_rgb.inverse() orelse Mat3.identity();
}

/// imgtool passes an empty blob to avoid embedding unused RGB-to-spectrum tables.
pub fn initStandardColorSpace(cs: *RGBColorSpace, id: ColorSpaceId, blob: []const u8) void {
    switch (id) {
        .srgb => initSingleColorSpace(cs, id, "srgb", Vec2.init(0.64, 0.33), Vec2.init(0.30, 0.60), Vec2.init(0.15, 0.06), "stdillum-D65", blob),
        .dci_p3 => initSingleColorSpace(cs, id, "dci-p3", Vec2.init(0.68, 0.32), Vec2.init(0.265, 0.690), Vec2.init(0.15, 0.06), "stdillum-D65", blob),
        .rec2020 => initSingleColorSpace(cs, id, "rec2020", Vec2.init(0.708, 0.292), Vec2.init(0.170, 0.797), Vec2.init(0.131, 0.046), "stdillum-D65", blob),
        .aces2065_1 => initSingleColorSpace(cs, id, "aces2065-1", Vec2.init(0.7347, 0.2653), Vec2.init(0.0, 1.0), Vec2.init(0.0001, -0.077), "illum-acesD60", blob),
    }
}

fn ensureColorSpaces() void {
    if (g_cs_ready.load(.acquire) != 0) return;
    g_cs_lock.lock();
    defer g_cs_lock.unlock();
    if (g_cs_ready.load(.monotonic) != 0) return;
    initStandardColorSpace(&g_colorspaces[0], .srgb, luts.rgb2spec_srgb);
    initStandardColorSpace(&g_colorspaces[1], .dci_p3, luts.rgb2spec_dci_p3);
    initStandardColorSpace(&g_colorspaces[2], .rec2020, luts.rgb2spec_rec2020);
    initStandardColorSpace(&g_colorspaces[3], .aces2065_1, luts.rgb2spec_aces2065_1);
    g_cs_ready.store(1, .release);
}

pub fn getColorSpace(id: ColorSpaceId) *const RGBColorSpace {
    ensureColorSpaces();
    return &g_colorspaces[@intFromEnum(id)];
}

pub fn findColorSpace(name: []const u8) *const RGBColorSpace {
    ensureColorSpaces();
    if (std.ascii.eqlIgnoreCase(name, "srgb")) return &g_colorspaces[0];
    if (std.ascii.eqlIgnoreCase(name, "dci-p3") or std.ascii.eqlIgnoreCase(name, "dcip3")) return &g_colorspaces[1];
    if (std.ascii.eqlIgnoreCase(name, "rec2020")) return &g_colorspaces[2];
    if (std.ascii.eqlIgnoreCase(name, "aces2065-1")) return &g_colorspaces[3];
    return &g_colorspaces[0];
}

pub fn rgb2specLookup(cs: *const RGBColorSpace, rgb: Vec3) RGBSigmoidPoly {
    const c = [3]Float{
        types.fclamp(rgb.x, 0.0, 1.0),
        types.fclamp(rgb.y, 0.0, 1.0),
        types.fclamp(rgb.z, 0.0, 1.0),
    };
    if (c[0] == c[1] and c[1] == c[2]) {
        const v = c[0];
        if (v <= 0.0) return .{ .c0 = 0, .c1 = 0, .c2 = -types.inf };
        if (v >= 1.0) return .{ .c0 = 0, .c1 = 0, .c2 = types.inf };
        return .{ .c0 = 0, .c1 = 0, .c2 = (v - 0.5) / m.cfSqrt(v * (1.0 - v)) };
    }

    const blob = cs.rgb2spec_blob;
    const res: usize = @intCast(std.mem.readInt(i32, blob[0..4], .little));
    const z_nodes = std.mem.bytesAsSlice(f32, blob[4 .. 4 + res * 4]);
    const data = std.mem.bytesAsSlice(f32, blob[4 + res * 4 ..]);

    const maxc: usize = if (c[0] > c[1]) (if (c[0] > c[2]) 0 else 2) else (if (c[1] > c[2]) 1 else 2);
    // Float table coordinates and scale differences even in double mode.
    const z: f32 = @floatCast(c[maxc]);
    const c1_idx: usize = if (maxc == 2) 0 else maxc + 1;
    const c2_idx: usize = if (maxc == 0) 2 else maxc - 1;
    const x: f32 = @floatCast(c[c1_idx] * @as(Float, @floatFromInt(res - 1)) / z);
    const y: f32 = @floatCast(c[c2_idx] * @as(Float, @floatFromInt(res - 1)) / z);

    const xi: usize = @min(@as(usize, @intFromFloat(x)), res - 2);
    const yi: usize = @min(@as(usize, @intFromFloat(y)), res - 2);

    var sz: isize = @as(isize, @intCast(res)) - 2;
    var first: isize = 1;
    while (sz > 0) {
        const half = sz >> 1;
        const mid = first + half;
        const pred = @as(Float, @floatCast(z_nodes[@intCast(mid)])) < z;
        first = if (pred) (mid + 1) else first;
        sz = if (pred) (sz - half - 1) else half;
    }
    const zi: usize = @intCast(std.math.clamp(first - 1, 0, @as(isize, @intCast(res)) - 2));

    const dx = x - @as(Float, @floatFromInt(xi));
    const dy = y - @as(Float, @floatFromInt(yi));
    const dz: Float = (z - z_nodes[zi]) / (z_nodes[zi + 1] - z_nodes[zi]);

    const stride_x: usize = 3;
    const stride_y: usize = res * stride_x;
    const stride_z: usize = res * stride_y;
    const stride_c: usize = res * stride_z;
    const base = maxc * stride_c + zi * stride_z + yi * stride_y + xi * stride_x;

    const load3 = struct {
        inline fn f(d: []align(1) const f32, off: usize) Float4 {
            return .{ @floatCast(d[off]), @floatCast(d[off + 1]), @floatCast(d[off + 2]), 0.0 };
        }
    }.f;

    const v000 = load3(data, base);
    const v100 = load3(data, base + stride_x);
    const v010 = load3(data, base + stride_y);
    const v110 = load3(data, base + stride_y + stride_x);
    const v001 = load3(data, base + stride_z);
    const v101 = load3(data, base + stride_z + stride_x);
    const v011 = load3(data, base + stride_z + stride_y);
    const v111 = load3(data, base + stride_z + stride_y + stride_x);

    const vdx = Float4{ dx, dx, dx, 0.0 };
    const vdy = Float4{ dy, dy, dy, 0.0 };
    const vdz = Float4{ dz, dz, dz, 0.0 };
    const one = Float4{ 1.0, 1.0, 1.0, 1.0 };

    const c00 = (one - vdx) * v000 + vdx * v100;
    const c10 = (one - vdx) * v010 + vdx * v110;
    const c01 = (one - vdx) * v001 + vdx * v101;
    const c11 = (one - vdx) * v011 + vdx * v111;
    const c0 = (one - vdy) * c00 + vdy * c10;
    const c1 = (one - vdy) * c01 + vdy * c11;
    const res4 = (one - vdz) * c0 + vdz * c1;
    return .{ .c0 = res4[0], .c1 = res4[1], .c2 = res4[2] };
}

pub inline fn rgb2specScaled(cs: *const RGBColorSpace, rgb: Vec3, sc: Float) RGBSigmoidPoly {
    return rgb2specLookup(cs, rgb.div(sc));
}

pub fn rgbAlbedoSample(cs: *const RGBColorSpace, rgb: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
    return rgb2specLookup(cs, rgb).sample(swl);
}

pub fn rgbUnboundedSample(cs: *const RGBColorSpace, rgb: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
    const clamped = Vec3.init(types.fmax(0.0, rgb.x), types.fmax(0.0, rgb.y), types.fmax(0.0, rgb.z));
    const sc = 2.0 * clamped.maxComp();
    if (sc == 0.0) return specZero();
    return rgb2specScaled(cs, clamped, sc).sample(swl) * specSplat(sc);
}

pub fn illuminantEval(cs: *const RGBColorSpace, lambda_nm: Float) Float {
    const bin = spectralIndex(lambda_nm) orelse return 0.0;
    return namedSpectrumEval(cs.illuminant_id, lambda_min + @as(Float, @floatFromInt(bin)));
}

pub fn illuminantSample(cs: *const RGBColorSpace, swl: *const SampledWavelengths) SampledSpectrum {
    if (cs.illuminant_id < 0 or @as(usize, @intCast(cs.illuminant_id)) >= spec_data.named_spectra.len) return specZero();
    ensureNamedNormScales();
    const uid: usize = @intCast(cs.illuminant_id);
    const has_dense = uid < 128 and g_named_has_dense[uid];
    var ill = specZero();
    inline for (0..4) |i| {
        if (spectralIndex(swl.lambda[i])) |bin| {
            ill[i] = if (has_dense) g_named_dense_buf[uid][bin] else namedEvalReady(uid, lambda_min + @as(Float, @floatFromInt(bin)));
        }
    }
    return ill;
}

pub fn rgbIlluminantSample(cs: *const RGBColorSpace, rgb: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
    return rgbUnboundedSample(cs, rgb, swl) * illuminantSample(cs, swl);
}

pub inline fn xyzToXy(xyz: Vec3) Vec2 {
    const sum = xyz.x + xyz.y + xyz.z;
    if (sum == 0.0) return .{ .x = 0, .y = 0 };
    return .{ .x = xyz.x / sum, .y = xyz.y / sum };
}

pub inline fn xyToXyz(xy: Vec2, Y: Float) Vec3 {
    if (xy.y == 0.0) return Vec3.zero();
    return .{ .x = xy.x * Y / xy.y, .y = Y, .z = (1.0 - xy.x - xy.y) * Y / xy.y };
}

pub fn whiteBalanceMat(src_white_xy: Vec2, dst_white_xy: Vec2) Mat3 {
    const lms_from_xyz = Mat3{ .m = .{
        .{ 0.8951, 0.2664, -0.1614 },
        .{ -0.7502, 1.7135, 0.0367 },
        .{ 0.0389, -0.0685, 1.0296 },
    } };
    const xyz_from_lms = Mat3{ .m = .{
        .{ 0.986993, -0.147054, 0.159963 },
        .{ 0.432305, 0.51836, 0.0492912 },
        .{ -0.00852866, 0.0400428, 0.968487 },
    } };
    const src_lms = lms_from_xyz.mulVec(xyToXyz(src_white_xy, 1.0));
    const dst_lms = lms_from_xyz.mulVec(xyToXyz(dst_white_xy, 1.0));
    const scale_mat = Mat3{ .m = .{
        .{ dst_lms.x / src_lms.x, 0, 0 },
        .{ 0, dst_lms.y / src_lms.y, 0 },
        .{ 0, 0, dst_lms.z / src_lms.z },
    } };
    return Mat3.mul(Mat3.mul(xyz_from_lms, scale_mat), lms_from_xyz);
}

pub inline fn linearToSrgb(v: Float) Float {
    if (v <= 0.0031308) return 12.92 * v;
    return 1.055 * m.cfPow(v, 1.0 / 2.4) - 0.055;
}

/// Encoded byte images use the renderer's discrete table. The inverse
/// keeps the float intermediates of LinearToSRGB in both precisions.
pub inline fn srgb8ToLinear(v: u8) Float {
    return spec_data.spec_SRGBToLinearLUT[v];
}

pub inline fn encodeSrgb(v: Float) Float {
    if (!(v > 0)) return 0;
    if (v >= 1) return 1;
    const encoded = if (v <= @as(f32, 0.0031308)) @as(f32, 12.92) * v else blk: {
        const x: f32 = @floatCast(m.cfSqrt(v));
        var p = m.fmaf(x, @as(f32, -0.016202083165206348), @as(f32, 0.7551545191665577));
        p = m.fmaf(x, p, @as(f32, 2.0041169284241644));
        p = m.fmaf(x, p, @as(f32, 0.7642611304733891));
        p = m.fmaf(x, p, @as(f32, 0.03453868659826638));
        p = m.fmaf(x, p, @as(f32, -0.0016829072605308378));
        var q = x + @as(f32, 1.8970238036421054);
        q = m.fmaf(x, q, @as(f32, 0.6085338522168684));
        q = m.fmaf(x, q, @as(f32, 0.03467195408529984));
        q = m.fmaf(x, q, @as(f32, -0.00004375359692957097));
        q = m.fmaf(x, q, @as(f32, 4.178892964897981e-7));
        break :blk (p / q) * v;
    };
    return encoded;
}

pub inline fn linearToSrgb8(v: Float) u8 {
    return @intFromFloat(@round(255.0 * encodeSrgb(v)));
}

pub inline fn srgbToLinear(v: Float) Float {
    if (v <= 0.04045) return v / 12.92;
    return m.cfPow((v + 0.055) / 1.055, 2.4);
}

// ============================================================================
// 5. PixelSensor (cie1931 + 17 Named Camera Sensors, ColorChecker Least-Squares)
// ============================================================================

pub const num_named_sensors: usize = 17;

const SensorDesc = struct { name: []const u8, r: []const u8, g: []const u8, b: []const u8 };

const sensor_descs = [num_named_sensors]SensorDesc{
    .{ .name = "canon_eos_100d", .r = "canon_eos_100d_r", .g = "canon_eos_100d_g", .b = "canon_eos_100d_b" },
    .{ .name = "canon_eos_1dx_mkii", .r = "canon_eos_1dx_mkii_r", .g = "canon_eos_1dx_mkii_g", .b = "canon_eos_1dx_mkii_b" },
    .{ .name = "canon_eos_200d", .r = "canon_eos_200d_r", .g = "canon_eos_200d_g", .b = "canon_eos_200d_b" },
    .{ .name = "canon_eos_200d_mkii", .r = "canon_eos_200d_mkii_r", .g = "canon_eos_200d_mkii_g", .b = "canon_eos_200d_mkii_b" },
    .{ .name = "canon_eos_5d", .r = "canon_eos_5d_r", .g = "canon_eos_5d_g", .b = "canon_eos_5d_b" },
    .{ .name = "canon_eos_5d_mkii", .r = "canon_eos_5d_mkii_r", .g = "canon_eos_5d_mkii_g", .b = "canon_eos_5d_mkii_b" },
    .{ .name = "canon_eos_5d_mkiii", .r = "canon_eos_5d_mkiii_r", .g = "canon_eos_5d_mkiii_g", .b = "canon_eos_5d_mkiii_b" },
    .{ .name = "canon_eos_5d_mkiv", .r = "canon_eos_5d_mkiv_r", .g = "canon_eos_5d_mkiv_g", .b = "canon_eos_5d_mkiv_b" },
    .{ .name = "canon_eos_5ds", .r = "canon_eos_5ds_r", .g = "canon_eos_5ds_g", .b = "canon_eos_5ds_b" },
    .{ .name = "canon_eos_m", .r = "canon_eos_m_r", .g = "canon_eos_m_g", .b = "canon_eos_m_b" },
    .{ .name = "hasselblad_l1d_20c", .r = "hasselblad_l1d_20c_r", .g = "hasselblad_l1d_20c_g", .b = "hasselblad_l1d_20c_b" },
    .{ .name = "nikon_d810", .r = "nikon_d810_r", .g = "nikon_d810_g", .b = "nikon_d810_b" },
    .{ .name = "nikon_d850", .r = "nikon_d850_r", .g = "nikon_d850_g", .b = "nikon_d850_b" },
    .{ .name = "sony_ilce_6400", .r = "sony_ilce_6400_r", .g = "sony_ilce_6400_g", .b = "sony_ilce_6400_b" },
    .{ .name = "sony_ilce_7m3", .r = "sony_ilce_7m3_r", .g = "sony_ilce_7m3_g", .b = "sony_ilce_7m3_b" },
    .{ .name = "sony_ilce_7rm3", .r = "sony_ilce_7rm3_r", .g = "sony_ilce_7rm3_g", .b = "sony_ilce_7rm3_b" },
    .{ .name = "sony_ilce_9", .r = "sony_ilce_9_r", .g = "sony_ilce_9_g", .b = "sony_ilce_9_b" },
};

const swatches = [24][36]Float{
    .{ 0.055, 0.058, 0.061, 0.062, 0.062, 0.062, 0.062, 0.062, 0.062, 0.062, 0.062, 0.063, 0.065, 0.070, 0.076, 0.079, 0.081, 0.084, 0.091, 0.103, 0.119, 0.134, 0.143, 0.147, 0.151, 0.158, 0.168, 0.179, 0.188, 0.190, 0.186, 0.181, 0.182, 0.187, 0.196, 0.209 },
    .{ 0.117, 0.143, 0.175, 0.191, 0.196, 0.199, 0.204, 0.213, 0.228, 0.251, 0.280, 0.309, 0.329, 0.333, 0.315, 0.286, 0.273, 0.276, 0.277, 0.289, 0.339, 0.420, 0.488, 0.525, 0.546, 0.562, 0.578, 0.595, 0.612, 0.625, 0.638, 0.656, 0.678, 0.700, 0.717, 0.734 },
    .{ 0.130, 0.177, 0.251, 0.306, 0.324, 0.330, 0.333, 0.331, 0.323, 0.311, 0.298, 0.285, 0.269, 0.250, 0.231, 0.214, 0.199, 0.185, 0.169, 0.157, 0.149, 0.145, 0.142, 0.141, 0.141, 0.141, 0.143, 0.147, 0.152, 0.154, 0.150, 0.144, 0.136, 0.132, 0.135, 0.147 },
    .{ 0.051, 0.054, 0.056, 0.057, 0.058, 0.059, 0.060, 0.061, 0.062, 0.063, 0.065, 0.067, 0.075, 0.101, 0.145, 0.178, 0.184, 0.170, 0.149, 0.133, 0.122, 0.115, 0.109, 0.105, 0.104, 0.106, 0.109, 0.112, 0.114, 0.114, 0.112, 0.112, 0.115, 0.120, 0.125, 0.130 },
    .{ 0.144, 0.198, 0.294, 0.375, 0.408, 0.421, 0.426, 0.426, 0.419, 0.403, 0.379, 0.346, 0.311, 0.281, 0.254, 0.229, 0.214, 0.208, 0.202, 0.194, 0.193, 0.200, 0.214, 0.230, 0.241, 0.254, 0.279, 0.313, 0.348, 0.366, 0.366, 0.359, 0.358, 0.365, 0.377, 0.398 },
    .{ 0.136, 0.179, 0.247, 0.297, 0.320, 0.337, 0.355, 0.381, 0.419, 0.466, 0.510, 0.546, 0.567, 0.574, 0.569, 0.551, 0.524, 0.488, 0.445, 0.400, 0.350, 0.299, 0.252, 0.221, 0.204, 0.196, 0.191, 0.188, 0.191, 0.199, 0.212, 0.223, 0.232, 0.233, 0.229, 0.229 },
    .{ 0.054, 0.054, 0.053, 0.054, 0.054, 0.055, 0.055, 0.055, 0.056, 0.057, 0.058, 0.061, 0.068, 0.089, 0.125, 0.154, 0.174, 0.199, 0.248, 0.335, 0.444, 0.538, 0.587, 0.595, 0.591, 0.587, 0.584, 0.584, 0.590, 0.603, 0.620, 0.639, 0.655, 0.663, 0.663, 0.667 },
    .{ 0.122, 0.164, 0.229, 0.286, 0.327, 0.361, 0.388, 0.400, 0.392, 0.362, 0.316, 0.260, 0.209, 0.168, 0.138, 0.117, 0.104, 0.096, 0.090, 0.086, 0.084, 0.084, 0.084, 0.084, 0.084, 0.085, 0.090, 0.098, 0.109, 0.123, 0.143, 0.169, 0.205, 0.244, 0.287, 0.332 },
    .{ 0.096, 0.115, 0.131, 0.135, 0.133, 0.132, 0.130, 0.128, 0.125, 0.120, 0.115, 0.110, 0.105, 0.100, 0.095, 0.093, 0.092, 0.093, 0.096, 0.108, 0.156, 0.265, 0.399, 0.500, 0.556, 0.579, 0.588, 0.591, 0.593, 0.594, 0.598, 0.602, 0.607, 0.609, 0.609, 0.610 },
    .{ 0.092, 0.116, 0.146, 0.169, 0.178, 0.173, 0.158, 0.139, 0.119, 0.101, 0.087, 0.075, 0.066, 0.060, 0.056, 0.053, 0.051, 0.051, 0.052, 0.052, 0.051, 0.052, 0.058, 0.073, 0.096, 0.119, 0.141, 0.166, 0.194, 0.227, 0.265, 0.309, 0.355, 0.396, 0.436, 0.478 },
    .{ 0.061, 0.061, 0.062, 0.063, 0.064, 0.066, 0.069, 0.075, 0.085, 0.105, 0.139, 0.192, 0.271, 0.376, 0.476, 0.531, 0.549, 0.546, 0.528, 0.504, 0.471, 0.428, 0.381, 0.347, 0.327, 0.318, 0.312, 0.310, 0.314, 0.327, 0.345, 0.363, 0.376, 0.381, 0.378, 0.379 },
    .{ 0.063, 0.063, 0.063, 0.064, 0.064, 0.064, 0.065, 0.066, 0.067, 0.068, 0.071, 0.076, 0.087, 0.125, 0.206, 0.305, 0.383, 0.431, 0.469, 0.518, 0.568, 0.607, 0.628, 0.637, 0.640, 0.642, 0.645, 0.648, 0.651, 0.653, 0.657, 0.664, 0.673, 0.680, 0.684, 0.688 },
    .{ 0.066, 0.079, 0.102, 0.146, 0.200, 0.244, 0.282, 0.309, 0.308, 0.278, 0.231, 0.178, 0.130, 0.094, 0.070, 0.054, 0.046, 0.042, 0.039, 0.038, 0.038, 0.038, 0.038, 0.039, 0.039, 0.040, 0.041, 0.042, 0.044, 0.045, 0.046, 0.046, 0.048, 0.052, 0.057, 0.065 },
    .{ 0.052, 0.053, 0.054, 0.055, 0.057, 0.059, 0.061, 0.066, 0.075, 0.093, 0.125, 0.178, 0.246, 0.307, 0.337, 0.334, 0.317, 0.293, 0.262, 0.230, 0.198, 0.165, 0.135, 0.115, 0.104, 0.098, 0.094, 0.092, 0.093, 0.097, 0.102, 0.108, 0.113, 0.115, 0.114, 0.114 },
    .{ 0.050, 0.049, 0.048, 0.047, 0.047, 0.047, 0.047, 0.047, 0.046, 0.045, 0.044, 0.044, 0.045, 0.046, 0.047, 0.048, 0.049, 0.050, 0.054, 0.060, 0.072, 0.104, 0.178, 0.312, 0.467, 0.581, 0.644, 0.675, 0.690, 0.698, 0.706, 0.715, 0.724, 0.730, 0.734, 0.738 },
    .{ 0.058, 0.054, 0.052, 0.052, 0.053, 0.054, 0.056, 0.059, 0.067, 0.081, 0.107, 0.152, 0.225, 0.336, 0.462, 0.559, 0.616, 0.650, 0.672, 0.694, 0.710, 0.723, 0.731, 0.739, 0.746, 0.752, 0.758, 0.764, 0.769, 0.771, 0.776, 0.782, 0.790, 0.796, 0.799, 0.804 },
    .{ 0.145, 0.195, 0.283, 0.346, 0.362, 0.354, 0.334, 0.306, 0.276, 0.248, 0.218, 0.190, 0.168, 0.149, 0.127, 0.107, 0.100, 0.102, 0.104, 0.109, 0.137, 0.200, 0.290, 0.400, 0.516, 0.615, 0.687, 0.732, 0.760, 0.774, 0.783, 0.793, 0.803, 0.812, 0.817, 0.825 },
    .{ 0.108, 0.141, 0.192, 0.236, 0.261, 0.286, 0.317, 0.353, 0.390, 0.426, 0.446, 0.444, 0.423, 0.385, 0.337, 0.283, 0.231, 0.185, 0.146, 0.118, 0.101, 0.090, 0.082, 0.076, 0.074, 0.073, 0.073, 0.074, 0.076, 0.077, 0.076, 0.075, 0.073, 0.072, 0.074, 0.079 },
    .{ 0.189, 0.255, 0.423, 0.660, 0.811, 0.862, 0.877, 0.884, 0.891, 0.896, 0.899, 0.904, 0.907, 0.909, 0.911, 0.910, 0.911, 0.914, 0.913, 0.916, 0.915, 0.916, 0.914, 0.915, 0.918, 0.919, 0.921, 0.923, 0.924, 0.922, 0.922, 0.925, 0.927, 0.930, 0.930, 0.933 },
    .{ 0.171, 0.232, 0.365, 0.507, 0.567, 0.583, 0.588, 0.590, 0.591, 0.590, 0.588, 0.588, 0.589, 0.589, 0.591, 0.590, 0.590, 0.590, 0.589, 0.591, 0.590, 0.590, 0.587, 0.585, 0.583, 0.580, 0.578, 0.576, 0.574, 0.572, 0.571, 0.569, 0.568, 0.568, 0.566, 0.566 },
    .{ 0.144, 0.192, 0.272, 0.331, 0.350, 0.357, 0.361, 0.363, 0.363, 0.361, 0.359, 0.358, 0.358, 0.359, 0.360, 0.360, 0.361, 0.361, 0.360, 0.362, 0.362, 0.361, 0.359, 0.358, 0.355, 0.352, 0.350, 0.348, 0.345, 0.343, 0.340, 0.338, 0.335, 0.334, 0.332, 0.331 },
    .{ 0.105, 0.131, 0.163, 0.180, 0.186, 0.190, 0.193, 0.194, 0.194, 0.192, 0.191, 0.191, 0.191, 0.192, 0.192, 0.192, 0.192, 0.192, 0.192, 0.193, 0.192, 0.192, 0.191, 0.189, 0.188, 0.186, 0.184, 0.182, 0.181, 0.179, 0.178, 0.176, 0.174, 0.173, 0.172, 0.171 },
    .{ 0.068, 0.077, 0.084, 0.087, 0.089, 0.090, 0.092, 0.092, 0.091, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.090, 0.089, 0.089, 0.088, 0.087, 0.086, 0.086, 0.085, 0.084, 0.084, 0.083, 0.083, 0.082, 0.081, 0.081, 0.081 },
    .{ 0.031, 0.032, 0.032, 0.033, 0.033, 0.033, 0.033, 0.033, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.032, 0.033 },
};

fn evalSwatch(sw: usize, k: usize) Float {
    const row = &swatches[sw];
    if (k < 20) return types.flerp(@as(Float, @floatFromInt(k + 1)) / 21, row[0], row[0]);
    if (k >= 370) return types.flerp(@as(Float, @floatFromInt(k - 370)) / 101, row[35], row[35]);
    const first = (k - 20) / 10;
    return types.flerp(@as(Float, @floatFromInt((k - 20) % 10)) / 10, row[first], row[first + 1]);
}

pub fn findSensorId(name: ?[]const u8) ?i32 {
    const n = name orelse return 0;
    if (n.len == 0 or std.ascii.eqlIgnoreCase(n, "cie1931")) return 0;
    for (sensor_descs, 0..) |d, i| {
        if (std.ascii.eqlIgnoreCase(n, d.name)) return @intCast(i + 1);
    }
    return null;
}

pub const PixelSensor = struct {
    r_lut: [n_cie_samples]Float = spec_data.spec_CIE_X,
    g_lut: [n_cie_samples]Float = spec_data.spec_CIE_Y,
    b_lut: [n_cie_samples]Float = spec_data.spec_CIE_Z,
    xyz_from_sensor_rgb: Mat3 = Mat3.identity(),
    imaging_ratio: Float = 1.0,
    sensor_id: i32 = 0,

    pub fn init(sensor_name: ?[]const u8, out_cs_in: ?*const RGBColorSpace, wb_temp: Float, imaging_ratio: Float) ?PixelSensor {
        const out_cs = out_cs_in orelse getColorSpace(.srgb);
        const sid = findSensorId(sensor_name) orelse return null;
        var s = PixelSensor{ .sensor_id = sid, .imaging_ratio = imaging_ratio };
        if (sid == 0) {
            s.r_lut = spec_data.spec_CIE_X;
            s.g_lut = spec_data.spec_CIE_Y;
            s.b_lut = spec_data.spec_CIE_Z;
            if (wb_temp > 0.0) {
                const src_xyz = daylightXyz(wb_temp);
                s.xyz_from_sensor_rgb = whiteBalanceMat(xyzToXy(src_xyz), out_cs.w);
            } else {
                s.xyz_from_sensor_rgb = Mat3.identity();
            }
            return s;
        }

        const desc = sensor_descs[@intCast(sid - 1)];
        const re = spec_data.findNamedSpectrum(desc.r) orelse return null;
        const ge = spec_data.findNamedSpectrum(desc.g) orelse return null;
        const be = spec_data.findNamedSpectrum(desc.b) orelse return null;
        for (0..n_cie_samples) |k| {
            const lam = lambda_min + @as(Float, @floatFromInt(k));
            s.r_lut[k] = evalInterleaved(re.data, lam, 1);
            s.g_lut[k] = evalInterleaved(ge.data, lam, 1);
            s.b_lut[k] = evalInterleaved(be.data, lam, 1);
        }

        const temp = if (wb_temp > 0.0) wb_temp else 6500.0;
        var sensor_illum: [n_cie_samples]Float = undefined;
        var out_illum: [n_cie_samples]Float = undefined;
        var sensor_white_g: Float = 0.0;
        var sensor_white_y: Float = 0.0;
        var out_white_y: Float = 0.0;
        for (0..n_cie_samples) |k| {
            const lam = lambda_min + @as(Float, @floatFromInt(k));
            sensor_illum[k] = cieDSpectrum(temp, lam);
            out_illum[k] = namedSpectrumEval(out_cs.illuminant_id, lam);
            sensor_white_g += sensor_illum[k] * s.g_lut[k];
            sensor_white_y += sensor_illum[k] * spec_data.spec_CIE_Y[k];
            out_white_y += out_illum[k] * spec_data.spec_CIE_Y[k];
        }
        if (!(sensor_white_g > 0.0 and out_white_y > 0.0)) return null;
        const y_scale = sensor_white_y / sensor_white_g;

        var A: [24][3]Float = undefined;
        var B: [24][3]Float = undefined;
        for (0..24) |sw| {
            var cr: Float = 0;
            var cg: Float = 0;
            var cb: Float = 0;
            var ox: Float = 0;
            var oy: Float = 0;
            var oz: Float = 0;
            for (0..n_cie_samples) |k| {
                const refl = evalSwatch(sw, k);
                cr += s.r_lut[k] * refl * sensor_illum[k];
                cg += s.g_lut[k] * refl * sensor_illum[k];
                cb += s.b_lut[k] * refl * sensor_illum[k];
                ox += spec_data.spec_CIE_X[k] * refl * out_illum[k];
                oy += spec_data.spec_CIE_Y[k] * refl * out_illum[k];
                oz += spec_data.spec_CIE_Z[k] * refl * out_illum[k];
            }
            A[sw] = .{ cr / sensor_white_g, cg / sensor_white_g, cb / sensor_white_g };
            B[sw] = .{ (ox / out_white_y) * y_scale, (oy / out_white_y) * y_scale, (oz / out_white_y) * y_scale };
        }

        var AtA = Mat3{ .m = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } } };
        var AtB = Mat3{ .m = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } } };
        for (0..3) |i| for (0..3) |j| {
            var sa: Float = 0;
            var sb: Float = 0;
            for (0..24) |r| {
                sa += A[r][i] * A[r][j];
                sb += A[r][i] * B[r][j];
            }
            AtA.m[i][j] = sa;
            AtB.m[i][j] = sb;
        };
        const AtA_inv = AtA.inverse() orelse return null;
        const Mt = Mat3.mul(AtA_inv, AtB);
        s.xyz_from_sensor_rgb = Mt.transpose();
        return s;
    }

    pub fn toSensorRgb(s: *const PixelSensor, L: SampledSpectrum, swl: *const SampledWavelengths) Vec3 {
        const Lv = specSafeDiv(L, swl.pdf);
        var sr: Float = 0;
        var sg: Float = 0;
        var sb: Float = 0;
        inline for (0..4) |i| {
            if (spectralIndex(swl.lambda[i])) |idx| {
                const lv = Lv[i];
                sr += s.r_lut[idx] * lv;
                sg += s.g_lut[idx] * lv;
                sb += s.b_lut[idx] * lv;
            }
        }
        const k = 0.25 * s.imaging_ratio;
        return .{ .x = sr * k, .y = sg * k, .z = sb * k };
    }

    pub fn toOutputRgb(s: *const PixelSensor, out_cs: *const RGBColorSpace, sensor_rgb: Vec3) Vec3 {
        const xyz = s.xyz_from_sensor_rgb.mulVec(sensor_rgb);
        return out_cs.rgb_from_xyz.mulVec(xyz);
    }
};

test "ISS-87: blackbodyCached SIMD matches scalar blackbodyNorm" {
    const temps = [_]Float{ 800.0, 2500.0, 5000.0, 12000.0 };
    var cache = BlackbodyCache{};
    const swl = SampledWavelengths{
        .lambda = .{ 410.0, 520.0, 615.0, 740.0 },
        .pdf = specSplat(1.0 / 470.0),
    };
    for (temps) |T| {
        const v_norm = blackbodyCached(T, true, &swl, &cache);
        const v_raw = blackbodyCached(T, false, &swl, &cache);
        inline for (0..4) |k| {
            const ref_norm = blackbodyNorm(swl.lambda[k], T);
            const ref_raw = blackbody(swl.lambda[k], T);
            try std.testing.expect(@abs(v_norm[k] - ref_norm) <= @max(@as(Float, 2e-6), @abs(ref_norm) * 2e-6));
            try std.testing.expect(@abs(v_raw[k] - ref_raw) <= @max(@as(Float, 1e-4), @abs(ref_raw) * 2e-6));
        }
    }
    const zero_v = blackbodyCached(0.0, true, &swl, &cache);
    inline for (0..4) |k| try std.testing.expectEqual(@as(Float, 0.0), zero_v[k]);
}

test "CPU sRGB floor interpolation and sigmoid before roulette" {
    const rgb = Vec3.init(@as(f32, 0.6), @as(f32, 0.65), @as(f32, 0.7));
    const poly = rgb2specLookup(getColorSpace(.srgb), rgb);
    if (Float == f32) {
        try std.testing.expectEqual(@as(Float, 4.067419468e-7), poly.c0);
        try std.testing.expectEqual(@as(Float, -0.001596300979), poly.c1);
    } else {
        try std.testing.expectEqual(@as(Float, 4.0673048030033817e-07), poly.c0);
        try std.testing.expectEqual(@as(Float, -0.0015962886834243685), poly.c1);
        try std.testing.expectEqual(@as(Float, 1.061770000109487), poly.c2);
    }
    var swl = sampleVisibleWavelengths(0.5);
    swl.lambda = .{ 443.08682, 469.13367, 464.40857, 500.0 };
    const samples = poly.sample(&swl);
    inline for (0..4) |i| try std.testing.expectEqual(poly.eval(swl.lambda[i]), samples[i]);
    if (Float == f32) try std.testing.expectEqual(@as(Float, 0.69918745756), samples[0]);
}

test "sampled XYZ matches CPU v4 at distinct wavelengths and PDFs" {
    // Inputs are exact binary values. PDF weights are in units of 1/1024.
    const cases = [_]struct { Float4, Float4, SampledSpectrum, bool }{
        .{ .{ 361, 465.5, 521.125, 829.5 }, .{ 3, 3, 3, 3 }, .{ 0.3125, 0.125, 0.875, 0.75 }, false },
        .{ .{ 401.375, 503.75, 612.75, 719 }, .{ 1, 3, 5, 7 }, .{ 0.375, 0.25, 0.8125, 0.5625 }, false },
        .{ .{ 449.5, 465.5, 635, 650.5 }, .{ 0, 3, 0, 7 }, .{ 99, 0.125, 137, 0.5625 }, false },
        .{ .{ 510.25, 555.5, 619.75, 770 }, .{ 7, 3, 1, 9 }, .{ 0.875, 42, 295, 165 }, true },
        .{ .{ 359, 360, 830, 831 }, .{ 11, 3, 7, 9 }, .{ 0.125, 0.875, 0.625, 0.375 }, false },
        .{ .{ 410, 490, 525, 660 }, .{ 0, 0, 0, 0 }, .{ 0.625, 0.75, 0.875, 1 }, false },
    };
    const reference = if (Float == f32) [cases.len][3]Float{
        .{ 0x1.2fa768p-4, 0x1.08743p-1, 0x1.98ed66p-3 },
        .{ 0x1.90cef6p-2, 0x1.09d8aep-2, 0x1.c93f76p-4 },
        .{ 0x1.37058p-4, 0x1.be0778p-6, 0x1.2fd056p-3 },
        .{ 0x1.6d0a34p-7, 0x1.347e38p-1, 0x1.8419a4p-3 },
        .{ 0x1.7dd4e4p-14, 0x1.7c53e8p-19, 0x1.bc165ep-12 },
        .{ 0, 0, 0 },
    } else [cases.len][3]Float{
        .{ 0x1.2fa767a5026b4p-4, 0x1.087430ec2dc02p-1, 0x1.98ed672f41512p-3 },
        .{ 0x1.90cef89702f4p-2, 0x1.09d8aeb3017acp-2, 0x1.c93f7579cba0bp-4 },
        .{ 0x1.37057dec88656p-4, 0x1.be077787315cbp-6, 0x1.2fd054f00443ap-3 },
        .{ 0x1.6d0a3501ad2b9p-7, 0x1.347e37a25cedp-1, 0x1.8419a5c641669p-3 },
        .{ 0x1.7dd4e43c650d8p-14, 0x1.7c53ea77e347cp-19, 0x1.bc165d1ce0584p-12 },
        .{ 0, 0, 0 },
    };
    for (cases, reference) |t, want| {
        var swl = SampledWavelengths{ .lambda = t[0], .pdf = t[1] * specSplat(0.0009765625) };
        if (t[3]) swl.terminateSecondary();
        const xyz = swlToXyz(t[2], &swl);
        try std.testing.expectEqual(want[0], xyz.x);
        try std.testing.expectEqual(want[1], xyz.y);
        try std.testing.expectEqual(want[2], xyz.z);
    }
}

test "named spectrum padding interpolates scaled equal endpoints" {
    // v4 glass-F11 starts at 370 nm. The last two wavelengths are from Kroken.
    const id = spec_data.findNamedSpectrumId("glass-F11").?;
    const probe = SampledWavelengths{
        .lambda = .{ 360.0625, 362.875, 362.7199222754738, 360.5873754567746 },
        .pdf = specSplat(1),
    };
    const ref: [4]Float = if (Float == f32)
        .{ 0x1.deb9bep+0, 0x1.deb9bap+0, 0x1.deb9bcp+0, 0x1.deb9bcp+0 }
    else
        @splat(0x1.deb9bc99378f6p+0);
    const sampled = namedSpectrumSample(id, &probe);
    inline for (0..4) |i| {
        try std.testing.expectEqual(ref[i], namedSpectrumEval(id, probe.lambda[i]));
        try std.testing.expectEqual(ref[i], sampled[i]);
    }
    try std.testing.expectEqual(@as(Float, 0), namedSpectrumEval(id, 358));
    // The far endpoint of this normalized illuminant is 780 nm.
    const f2 = spec_data.findNamedSpectrumId("stdillum-F2").?;
    const expected: Float = if (Float == f32) 0x1.42f37cp-6 else 0x1.42f368cf24f3ap-6;
    try std.testing.expectEqual(expected, namedSpectrumEval(f2, 782.6875));
    try std.testing.expectEqual(@as(Float, 0), namedSpectrumEval(f2, 832));
}

test "dispersive BK7 uses original knots at fractional wavelengths" {
    // v4 PiecewiseLinearSpectrum at four transparent-machines wavelengths.
    const id = spec_data.findNamedSpectrumId("glass-BK7").?;
    const probe = SampledWavelengths{
        .lambda = .{ 399.88922119140625, 559.97235107421875, 504.6134033203125, 735.349609375 },
        .pdf = specSplat(1),
    };
    const ref: [4]Float = if (Float == f32)
        .{ 0x1.87eafp+0, 0x1.849e6cp+0, 0x1.8568d4p+0, 0x1.831e3p+0 }
    else
        .{ 0x1.87eaf0a7f7f64p+0, 0x1.849e6c6e1f7a6p+0, 0x1.8568d49ff2cb4p+0, 0x1.831e3161c1b23p+0 };
    const sampled = namedSpectrumSample(id, &probe);
    inline for (ref, 0..) |eta, i| {
        try std.testing.expectEqual(eta, namedSpectrumEval(id, probe.lambda[i]));
        try std.testing.expectEqual(eta, sampled[i]);
    }
}

test "imgtool white balance in RGB coordinates" {
    const Case = struct {
        space: ColorSpaceId,
        kelvin: Float = 0,
        illuminant: ?[]const u8 = null,
        index: usize,
        expected: Float,
    };
    const cases = [_]Case{
        .{ .space = .srgb, .kelvin = 3997, .index = 0, .expected = if (Float == f32) 0x1.bd0f140000000p-1 else 0x1.bd0f0ab09ab4fp-1 },
        .{ .space = .aces2065_1, .kelvin = 3998, .index = 5, .expected = if (Float == f32) 0x1.dc49580000000p-5 else 0x1.dc48b31f97965p-5 },
        .{ .space = .dci_p3, .kelvin = 6500, .index = 4, .expected = if (Float == f32) 0x1.fffef80000000p-1 else 0x1.ffff12621c501p-1 },
        .{ .space = .rec2020, .illuminant = "stdillum-A", .index = 6, .expected = if (Float == f32) 0x1.e4ace00000000p-7 else 0x1.e4acb89b2171dp-7 },
        .{ .space = .srgb, .illuminant = "stdillum-F12", .index = 1, .expected = if (Float == f32) -0x1.ab48760000000p-2 else -0x1.ab4953c87dffdp-2 },
    };
    for (cases) |case| {
        var cs: RGBColorSpace = undefined;
        initStandardColorSpace(&cs, case.space, &.{});
        const xyz = if (case.illuminant) |name| namedSpectrumXyz(spec_data.findNamedSpectrumId(name).?) else daylightXyz(case.kelvin);
        const matrix = whiteBalanceRgb(xyzToXy(xyz), &cs);
        try std.testing.expectEqual(case.expected, matrix.m[case.index / 3][case.index % 3]);
    }
}

test "cached D65 bins use the same pre-scaled knots as scalar samples" {
    const cs = getColorSpace(.srgb);
    for (0..n_cie_samples) |k| {
        const lam = lambda_min + @as(Float, @floatFromInt(k));
        const bins = SampledWavelengths{ .lambda = specSplat(lam), .pdf = specSplat(1) };
        try std.testing.expectEqual(illuminantEval(cs, lam), illuminantSample(cs, &bins)[0]);
    }
}

test "spectral interpolation clamps endpoints and preserves independent lane math" {
    const t = std.testing;
    const knots = [_]Float{ 420, 0.25, 500, 1, 700, 0.5 };
    try t.expect(evalPairsClamped(&knots, 360) == 0.25);
    try t.expect(evalPairsClamped(&knots, 460) == 0.625);
    try t.expect(evalPairsClamped(&knots, 500) == 1);
    try t.expect(evalPairsClamped(&knots, 550) == 0.875);
    try t.expect(evalPairsClamped(&knots, 830) == 0.5);
    const v = SampledSpectrum{ -2, 0, 1, -4 };
    try t.expect(specMinComp(v) == -4);
    const ratio = specSafeDiv(specExp(v), .{ 0, 2, 1, -2 });
    try t.expect(ratio[0] == 0 and ratio[1] == 0.5);
    try t.expectApproxEqAbs(@as(Float, 2.718281828459045), ratio[2], 3e-7);
    try t.expectApproxEqAbs(@as(Float, -0.00915781944436709), ratio[3], 2e-9);
}

test "continuous sRGB transfer and every encoded byte round trip" {
    const t = std.testing;
    try t.expectApproxEqAbs(@as(Float, 0.01292), linearToSrgb(0.001), 1e-8);
    try t.expectApproxEqAbs(@as(Float, 0.21404114048223255), srgbToLinear(0.5), 5e-8);
    try t.expectApproxEqAbs(@as(Float, 0.73535698305244945), linearToSrgb(0.5), 1e-7);
    for (0..256) |i| {
        const v = @as(Float, @floatFromInt(i)) / 255;
        try t.expectApproxEqAbs(v, linearToSrgb(srgbToLinear(v)), 2e-7);
        try t.expectEqual(@as(u8, @intCast(i)), linearToSrgb8(srgb8ToLinear(@intCast(i))));
    }
}

test "CIE sensor and Bradford white balance in all four spaces" {
    // Product of v4's rounded Bradford matrices, computed in decimal for equal whites.
    const equal = Mat3{ .m = .{
        .{ 0.9999999058, 4.407e-7, 3.528e-7 },
        .{ -3.882e-8, 0.9999994648, 4.52e-9 },
        .{ 3.2174e-8, -5.6724e-8, 1.000000311684 },
    } };
    const tol: Float = if (Float == f32) 1e-6 else 1e-13;
    const d65_to_d50 = whiteBalanceMat(Vec2.init(0.3127, 0.3290), Vec2.init(0.34567, 0.35850));
    const adapted = d65_to_d50.mulVec(Vec3.init(0.25, 0.75, 1.5));
    try std.testing.expectApproxEqAbs(@as(Float, 0.20389564085639972), adapted.x, tol);
    try std.testing.expectApproxEqAbs(@as(Float, 0.7246577644621902), adapted.y, tol);
    try std.testing.expectApproxEqAbs(@as(Float, 1.1369061606280064), adapted.z, tol);
    const t = std.testing;
    for ([_]ColorSpaceId{ .srgb, .dci_p3, .rec2020, .aces2065_1 }) |id| {
        const cs = getColorSpace(id);
        const sensor = PixelSensor.init("cie1931", cs, 0, 1) orelse return error.TestUnexpectedResult;
        const wb = whiteBalanceRgb(cs.w, cs);
        const rgb = Vec3.init(0.125, 0.75, 1.5);
        const xyz = cs.xyz_from_rgb.mulVec(rgb);
        const result = sensor.toOutputRgb(cs, xyz);
        try t.expectApproxEqAbs(@as(Float, 0), result.sub(rgb).len(), 1e-6);
        const ref = cs.rgb_from_xyz.mulVec(equal.mulVec(xyz));
        try t.expectApproxEqAbs(@as(Float, 0), wb.mulVec(rgb).sub(ref).len(), tol);
    }
}
