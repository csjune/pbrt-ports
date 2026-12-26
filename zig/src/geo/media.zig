// zig/src/geo/media.zig — Participating Media (Homogeneous, UniformGrid, NanoVDB, RGBGrid),
// 3D DDA MajorantGrid, HGPhaseFunction, MediumInterface, Ratio/Delta Tracking (#535 safe),
// Fused Achromatic NanoVDB Fast Paths, and Lightweight Spectral Descriptors (SpecParam).
//
// Zero-CRT pure Zig 0.17.1 matching c/src/geo/media.{h,c} & pbrt-v4 parity (FP32 & FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const vm = @import("../core/vecmath.zig");
const xf = @import("../core/transform.zig");
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const spec_data = @import("../data/spectrum_data.zig");
const nanovdb = @import("../codec/nanovdb.zig");

const Float = types.Float;
const Float4 = types.Float4;
const i32x4 = types.i32x4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Mat4 = vm.Mat4;
const Bounds3 = vm.Bounds3;
const Ray = vm.Ray;
const PbrtRNG = vm.PbrtRNG;
const Transform = xf.Transform;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const RGBColorSpace = spec.RGBColorSpace;
const RGBSigmoidPoly = spec.RGBSigmoidPoly;
const BlackbodyCache = spec.BlackbodyCache;
const NanoVdbGrid = nanovdb.NanoVdbGrid;
const NanoVdbAccessor = nanovdb.NanoVdbAccessor;

// ============================================================================
// 1. Lightweight Self-Contained Spectrum Parameter Descriptor (SpecParam)
//    Supports Constant, RGB{Albedo,Unbounded,Illuminant}, Blackbody, Named,
//    PiecewiseLinear, Dense 471-entry LUT, and Scaled variants.
// ============================================================================

pub const SpecParamKind = enum(u8) {
    constant = 0,
    rgb_albedo,
    rgb_unbounded,
    rgb_illuminant,
    blackbody,
    named,
    piecewise_linear,
    dense,
};

pub inline fn rgbSigmoidPolyMax(p: RGBSigmoidPoly) Float {
    var r = types.fmax(p.eval(spec.lambda_min), p.eval(spec.lambda_max));
    if (p.c0 != 0.0) {
        const lam = -p.c1 / (2.0 * p.c0);
        if (lam >= spec.lambda_min and lam <= spec.lambda_max) {
            r = types.fmax(r, p.eval(lam));
        }
    }
    return r;
}

fn namedSpectrumMaxValue(id: i32) Float {
    var mx: Float = 0.0;
    for (0..spec.n_cie_samples) |k| {
        const v = spec.namedSpectrumEval(id, spec.lambda_min + @as(Float, @floatFromInt(k)));
        if (v > mx) mx = v;
    }
    return mx;
}

pub const SpecParam = struct {
    kind: SpecParamKind = .constant,
    baked_valid: bool = false,
    owns_data: bool = false,
    val: Float = 0.0, // Constant value OR Blackbody temperature (K)
    scale: Float = 1.0, // Optional multiplicative scale (1.0 = unscaled, zero extra FLOPs)
    rgb: Vec3 = Vec3.zero(), // RGB value for rgb_* kinds
    cs: ?*const RGBColorSpace = null, // Color space (null -> sRGB)
    named_id: i32 = -1, // Named spectrum id for .named
    pairs: []const Float = &.{}, // Interleaved (lambda, val) for .piecewise_linear
    dense: []const Float = &.{}, // 471 floats (360..830nm) for .dense
    baked_poly: RGBSigmoidPoly = .{}, // Pre-baked sigmoid poly (avoids 9.4 MiB LUT on hot path)
    baked_scale: Float = 0.0, // Pre-baked unbounded scale
    max_val: Float = 0.0, // Cached MaxValue()

    inline fn resolveCs(self: *const SpecParam) *const RGBColorSpace {
        return self.cs orelse spec.getColorSpace(.srgb);
    }

    pub fn constant(v: Float) SpecParam {
        return .{
            .kind = .constant,
            .val = v,
            .max_val = types.fmax(0.0, v),
            .baked_valid = true,
        };
    }

    pub fn rgbAlbedo(cs: ?*const RGBColorSpace, rgb: Vec3) SpecParam {
        var sp = SpecParam{
            .kind = .rgb_albedo,
            .rgb = rgb,
            .cs = cs orelse spec.getColorSpace(.srgb),
        };
        sp.bake();
        return sp;
    }

    pub fn rgbUnbounded(cs: ?*const RGBColorSpace, rgb: Vec3) SpecParam {
        var sp = SpecParam{
            .kind = .rgb_unbounded,
            .rgb = rgb,
            .cs = cs orelse spec.getColorSpace(.srgb),
        };
        sp.bake();
        return sp;
    }

    pub fn rgbIlluminant(cs: ?*const RGBColorSpace, rgb: Vec3) SpecParam {
        var sp = SpecParam{
            .kind = .rgb_illuminant,
            .rgb = rgb,
            .cs = cs orelse spec.getColorSpace(.srgb),
        };
        sp.bake();
        return sp;
    }

    pub fn blackbody(temp_k: Float) SpecParam {
        return .{
            .kind = .blackbody,
            .val = temp_k,
            .max_val = if (temp_k > 0.0) 1.0 else 0.0,
            .baked_valid = true,
        };
    }

    pub fn named(named_id: i32) SpecParam {
        var sp = SpecParam{
            .kind = .named,
            .named_id = named_id,
        };
        sp.bake();
        return sp;
    }

    pub fn namedStr(name: []const u8) SpecParam {
        const id = spec_data.findNamedSpectrumId(name) orelse return constant(0.0);
        return named(id);
    }

    pub fn piecewiseBorrowed(pairs: []const Float) SpecParam {
        var sp = SpecParam{
            .kind = .piecewise_linear,
            .pairs = pairs,
            .owns_data = false,
        };
        sp.bake();
        return sp;
    }

    pub fn piecewiseOwned(allocator: std.mem.Allocator, pairs: []const Float) !SpecParam {
        var sp = SpecParam{
            .kind = .piecewise_linear,
        };
        if (pairs.len > 0) {
            const buf = try allocator.alloc(Float, pairs.len);
            @memcpy(buf, pairs);
            sp.pairs = buf;
            sp.owns_data = true;
        }
        sp.bake();
        return sp;
    }

    pub fn denseBorrowed(samples: []const Float) SpecParam {
        var sp = SpecParam{
            .kind = .dense,
            .dense = samples,
            .owns_data = false,
        };
        sp.bake();
        return sp;
    }

    pub fn denseOwned(allocator: std.mem.Allocator, samples: []const Float) !SpecParam {
        var sp = SpecParam{
            .kind = .dense,
        };
        if (samples.len > 0) {
            const buf = try allocator.alloc(Float, spec.n_cie_samples);
            @memset(buf, 0.0);
            const ncopy = @min(samples.len, spec.n_cie_samples);
            @memcpy(buf[0..ncopy], samples[0..ncopy]);
            sp.dense = buf;
            sp.owns_data = true;
        }
        sp.bake();
        return sp;
    }

    pub fn scaled(base: SpecParam, factor: Float) SpecParam {
        var sp = base;
        sp.scale *= factor;
        if (sp.baked_valid) {
            sp.max_val *= types.fmax(0.0, factor);
        } else {
            sp.bake();
        }
        return sp;
    }

    pub fn bake(self: *SpecParam) void {
        var raw_max: Float = 0.0;
        switch (self.kind) {
            .constant => {
                raw_max = types.fmax(0.0, self.val);
            },
            .rgb_albedo => {
                const cs = self.resolveCs();
                self.cs = cs;
                self.baked_poly = spec.rgb2specLookup(cs, self.rgb);
                self.baked_scale = 1.0;
                raw_max = rgbSigmoidPolyMax(self.baked_poly);
            },
            .rgb_unbounded => {
                const cs = self.resolveCs();
                self.cs = cs;
                const cl = Vec3.init(
                    types.fmax(0.0, self.rgb.x),
                    types.fmax(0.0, self.rgb.y),
                    types.fmax(0.0, self.rgb.z),
                );
                const max_c = cl.maxComp();
                const sc = 2.0 * max_c;
                self.baked_scale = sc;
                if (sc > 0.0) {
                    self.baked_poly = spec.rgb2specScaled(cs, cl, sc);
                    raw_max = sc * rgbSigmoidPolyMax(self.baked_poly);
                } else {
                    self.baked_poly = .{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf };
                    raw_max = 0.0;
                }
            },
            .rgb_illuminant => {
                const cs = self.resolveCs();
                self.cs = cs;
                const cl = Vec3.init(
                    types.fmax(0.0, self.rgb.x),
                    types.fmax(0.0, self.rgb.y),
                    types.fmax(0.0, self.rgb.z),
                );
                const max_c = cl.maxComp();
                const sc = 2.0 * max_c;
                self.baked_scale = sc;
                if (sc > 0.0) {
                    self.baked_poly = spec.rgb2specScaled(cs, cl, sc);
                    const ill_max = namedSpectrumMaxValue(cs.illuminant_id);
                    raw_max = sc * rgbSigmoidPolyMax(self.baked_poly) * ill_max;
                } else {
                    self.baked_poly = .{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf };
                    raw_max = 0.0;
                }
            },
            .blackbody => {
                raw_max = if (self.val > 0.0) 1.0 else 0.0;
            },
            .named => {
                raw_max = namedSpectrumMaxValue(self.named_id);
            },
            .piecewise_linear => {
                var mx: Float = 0.0;
                if (self.pairs.len >= 2) {
                    var idx: usize = 1;
                    while (idx < self.pairs.len) : (idx += 2) {
                        if (self.pairs[idx] > mx) mx = self.pairs[idx];
                    }
                }
                raw_max = mx;
            },
            .dense => {
                var mx: Float = 0.0;
                const n = @min(self.dense.len, spec.n_cie_samples);
                for (0..n) |k| {
                    if (self.dense[k] > mx) mx = self.dense[k];
                }
                raw_max = mx;
            },
        }
        self.max_val = if (self.scale != 1.0) raw_max * types.fmax(0.0, self.scale) else raw_max;
        self.baked_valid = true;
    }

    pub fn deinit(self: *SpecParam, allocator: std.mem.Allocator) void {
        if (self.owns_data) {
            if (self.kind == .piecewise_linear and self.pairs.len > 0) {
                allocator.free(self.pairs);
                self.pairs = &.{};
            }
            if (self.kind == .dense and self.dense.len > 0) {
                allocator.free(self.dense);
                self.dense = &.{};
            }
            self.owns_data = false;
        }
    }

    pub fn eval(self: *const SpecParam, lambda_nm: Float) Float {
        const raw: Float = switch (self.kind) {
            .constant => self.val,
            .rgb_albedo => if (self.baked_valid)
                self.baked_poly.eval(lambda_nm)
            else
                spec.rgb2specLookup(self.resolveCs(), self.rgb).eval(lambda_nm),
            .rgb_unbounded => blk: {
                if (self.baked_valid) {
                    if (self.baked_scale <= 0.0) break :blk 0.0;
                    break :blk self.baked_scale * self.baked_poly.eval(lambda_nm);
                }
                const cl = Vec3.init(
                    types.fmax(0.0, self.rgb.x),
                    types.fmax(0.0, self.rgb.y),
                    types.fmax(0.0, self.rgb.z),
                );
                const sc = 2.0 * cl.maxComp();
                if (sc <= 0.0) break :blk 0.0;
                break :blk sc * spec.rgb2specScaled(self.resolveCs(), cl, sc).eval(lambda_nm);
            },
            .rgb_illuminant => blk: {
                const cs = self.resolveCs();
                const ill = spec.illuminantEval(cs, lambda_nm);
                if (self.baked_valid) {
                    if (self.baked_scale <= 0.0) break :blk 0.0;
                    break :blk self.baked_scale * self.baked_poly.eval(lambda_nm) * ill;
                }
                const cl = Vec3.init(
                    types.fmax(0.0, self.rgb.x),
                    types.fmax(0.0, self.rgb.y),
                    types.fmax(0.0, self.rgb.z),
                );
                const sc = 2.0 * cl.maxComp();
                if (sc <= 0.0) break :blk 0.0;
                break :blk sc * spec.rgb2specScaled(cs, cl, sc).eval(lambda_nm) * ill;
            },
            .blackbody => spec.blackbodyNorm(lambda_nm, self.val),
            .named => spec.namedSpectrumEval(self.named_id, lambda_nm),
            .piecewise_linear => spec.evalPairsClamped(self.pairs, lambda_nm),
            .dense => blk: {
                if (self.dense.len == 0) break :blk 0.0;
                const idx = spec.spectralIndex(lambda_nm) orelse break :blk 0.0;
                if (idx >= self.dense.len) break :blk 0.0;
                break :blk self.dense[idx];
            },
        };
        return if (self.scale != 1.0) raw * self.scale else raw;
    }

    pub fn sample(self: *const SpecParam, swl: *const SampledWavelengths) SampledSpectrum {
        const raw: SampledSpectrum = switch (self.kind) {
            .constant => spec.specSplat(self.val),
            .rgb_albedo => if (self.baked_valid)
                self.baked_poly.sample(swl)
            else
                spec.rgbAlbedoSample(self.resolveCs(), self.rgb, swl),
            .rgb_unbounded => blk: {
                if (self.baked_valid) {
                    if (self.baked_scale <= 0.0) break :blk spec.specZero();
                    break :blk self.baked_poly.sample(swl) * spec.specSplat(self.baked_scale);
                }
                break :blk spec.rgbUnboundedSample(self.resolveCs(), self.rgb, swl);
            },
            .rgb_illuminant => blk: {
                const cs = self.resolveCs();
                if (self.baked_valid) {
                    if (self.baked_scale <= 0.0) break :blk spec.specZero();
                    const u_spec = self.baked_poly.sample(swl) * spec.specSplat(self.baked_scale);
                    break :blk u_spec * spec.illuminantSample(cs, swl);
                }
                break :blk spec.rgbIlluminantSample(cs, self.rgb, swl);
            },
            .blackbody => spec.blackbodySample(self.val, true, swl),
            .named => spec.namedSpectrumSample(self.named_id, swl),
            .piecewise_linear => .{
                spec.evalPairsClamped(self.pairs, swl.lambda[0]),
                spec.evalPairsClamped(self.pairs, swl.lambda[1]),
                spec.evalPairsClamped(self.pairs, swl.lambda[2]),
                spec.evalPairsClamped(self.pairs, swl.lambda[3]),
            },
            .dense => blk: {
                if (self.dense.len == 0) break :blk spec.specZero();
                var res = spec.specZero();
                inline for (0..4) |lane| {
                    if (spec.spectralIndex(swl.lambda[lane])) |idx| {
                        if (idx < self.dense.len) res[lane] = self.dense[idx];
                    }
                }
                break :blk res;
            },
        };
        return if (self.scale != 1.0) raw * spec.specSplat(self.scale) else raw;
    }

    /// v4 DenselySampledSpectrum: round the entire spectrum, not just its illuminant.
    /// For fixed lights and medium coefficients, not RGB grid texels or blackbodies.
    pub fn sampleTabulated(self: *const SpecParam, swl: *const SampledWavelengths) SampledSpectrum {
        var bins = SampledWavelengths{};
        inline for (0..4) |lane| {
            if (spec.spectralIndex(swl.lambda[lane])) |idx| {
                bins.lambda[lane] = spec.lambda_min + @as(Float, @floatFromInt(idx));
            } else {
                bins.lambda[lane] = spec.lambda_min - 1.0;
            }
        }
        var result = self.sample(&bins);
        inline for (0..4) |lane| {
            if (bins.lambda[lane] < spec.lambda_min) result[lane] = 0.0;
        }
        return result;
    }

    pub fn maxValue(self: *const SpecParam) Float {
        if (self.baked_valid) return self.max_val;
        var tmp = self.*;
        tmp.owns_data = false;
        tmp.bake();
        return tmp.max_val;
    }

    pub fn toPhotometric(self: *const SpecParam) Float {
        // Match pbrt-v4 SpectrumToPhotometric: RGBIlluminant integrates illuminant only
        if (self.kind == .rgb_illuminant) {
            const cs = self.resolveCs();
            var sum: f64 = 0.0;
            for (0..spec.n_cie_samples) |k| {
                const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
                sum += @as(f64, @floatCast(spec.namedSpectrumEval(cs.illuminant_id, lam))) *
                    @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
            }
            return if (self.scale != 1.0)
                @floatCast(sum * @as(f64, @floatCast(self.scale)))
            else
                @floatCast(sum);
        }
        var sum: f64 = 0.0;
        for (0..spec.n_cie_samples) |k| {
            const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
            sum += @as(f64, @floatCast(self.eval(lam))) *
                @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
        }
        return @floatCast(sum);
    }

    pub fn toXyz(self: *const SpecParam) Vec3 {
        var sx: f64 = 0.0;
        var sy: f64 = 0.0;
        var sz: f64 = 0.0;
        for (0..spec.n_cie_samples) |k| {
            const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
            const v: f64 = @floatCast(self.eval(lam));
            sx += v * @as(f64, @floatCast(spec_data.spec_CIE_X[k]));
            sy += v * @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
            sz += v * @as(f64, @floatCast(spec_data.spec_CIE_Z[k]));
        }
        const inv: f64 = 1.0 / @as(f64, @floatCast(spec.cie_y_integral));
        return Vec3.init(@floatCast(sx * inv), @floatCast(sy * inv), @floatCast(sz * inv));
    }

    pub fn isAchromatic(self: *const SpecParam) ?Float {
        if (!m.cfIsfinite(self.scale) or self.scale < 0.0) return null;
        if (self.kind == .constant) {
            return if (self.scale != 1.0) self.val * self.scale else self.val;
        }
        var v_first: Float = 0.0;
        if (self.kind == .piecewise_linear and self.pairs.len >= 2 and (self.pairs.len & 1) == 0) {
            v_first = self.pairs[1];
            if (!m.cfIsfinite(v_first) or v_first < 0.0) return null;
            var idx: usize = 3;
            while (idx < self.pairs.len) : (idx += 2) {
                if (self.pairs[idx] != v_first) return null;
            }
        } else if (self.kind == .dense and self.dense.len >= spec.n_cie_samples) {
            v_first = self.dense[0];
            if (!m.cfIsfinite(v_first) or v_first < 0.0) return null;
            for (1..spec.n_cie_samples) |k| {
                if (self.dense[k] != v_first) return null;
            }
        } else {
            return null;
        }
        return if (self.scale != 1.0) v_first * self.scale else v_first;
    }
};

// ============================================================================
// 2. Henyey-Greenstein Phase Function & MediumInterface
// ============================================================================

pub const PhaseFunctionSample = struct {
    p: Float,
    wi: Vec3,
    pdf: Float,
};

pub const HGPhaseFunction = struct {
    g: Float = 0.0,

    pub inline fn init(g: Float) HGPhaseFunction {
        return .{ .g = g };
    }

    pub inline fn p(self: HGPhaseFunction, wo: Vec3, wi: Vec3) Float {
        return sampling.hgP(Vec3.dot(wo, wi), self.g);
    }

    pub inline fn sampleP(self: HGPhaseFunction, wo: Vec3, u: Vec2) PhaseFunctionSample {
        var pdf_val: Float = 0.0;
        const wi = sampling.sampleHg(wo, self.g, u, &pdf_val);
        return .{ .p = pdf_val, .wi = wi, .pdf = pdf_val };
    }

    pub inline fn pdf(self: HGPhaseFunction, wo: Vec3, wi: Vec3) Float {
        return self.p(wo, wi);
    }
};

pub const MediumInterface = struct {
    inside: i32 = -1,
    outside: i32 = -1,

    pub inline fn init(inside: i32, outside: i32) MediumInterface {
        return .{ .inside = inside, .outside = outside };
    }

    pub inline fn uniform(medium_id: i32) MediumInterface {
        return .{ .inside = medium_id, .outside = medium_id };
    }

    pub inline fn isTransition(self: MediumInterface) bool {
        return self.inside != self.outside;
    }
};

// ============================================================================
// 3. MajorantGrid & RayMajorantIterator (Homogeneous + Amanatides-Woo 3D DDA)
// ============================================================================

pub const MajorantGrid = struct {
    bounds: Bounds3 = Bounds3.empty(),
    res: [3]i32 = .{ 0, 0, 0 },
    voxels: []Float = &.{}, // res[0] * res[1] * res[2], indexed x + rx * (y + ry * z)

    pub fn init(allocator: std.mem.Allocator, bounds: Bounds3, rx: i32, ry: i32, rz: i32) !MajorantGrid {
        const crx: i32 = if (rx > 0) rx else 1;
        const cry: i32 = if (ry > 0) ry else 1;
        const crz: i32 = if (rz > 0) rz else 1;
        const n: usize = @as(usize, @intCast(crx)) * @as(usize, @intCast(cry)) * @as(usize, @intCast(crz));
        const voxels = try allocator.alloc(Float, n);
        @memset(voxels, 0.0);
        return .{
            .bounds = bounds,
            .res = .{ crx, cry, crz },
            .voxels = voxels,
        };
    }

    pub fn deinit(self: *MajorantGrid, allocator: std.mem.Allocator) void {
        if (self.voxels.len > 0) allocator.free(self.voxels);
        self.* = .{};
    }

    pub inline fn lookup(self: *const MajorantGrid, x: i32, y: i32, z: i32) Float {
        const idx: usize = @as(usize, @intCast(x)) +
            @as(usize, @intCast(self.res[0])) *
                (@as(usize, @intCast(y)) + @as(usize, @intCast(self.res[1])) * @as(usize, @intCast(z)));
        return self.voxels[idx];
    }

    pub inline fn set(self: *MajorantGrid, x: i32, y: i32, z: i32, v: Float) void {
        const idx: usize = @as(usize, @intCast(x)) +
            @as(usize, @intCast(self.res[0])) *
                (@as(usize, @intCast(y)) + @as(usize, @intCast(self.res[1])) * @as(usize, @intCast(z)));
        self.voxels[idx] = v;
    }

    pub inline fn voxelBounds(self: *const MajorantGrid, x: i32, y: i32, z: i32) Bounds3 {
        const p0 = Vec3.init(
            @as(Float, @floatFromInt(x)) / @as(Float, @floatFromInt(self.res[0])),
            @as(Float, @floatFromInt(y)) / @as(Float, @floatFromInt(self.res[1])),
            @as(Float, @floatFromInt(z)) / @as(Float, @floatFromInt(self.res[2])),
        );
        const p1 = Vec3.init(
            @as(Float, @floatFromInt(x + 1)) / @as(Float, @floatFromInt(self.res[0])),
            @as(Float, @floatFromInt(y + 1)) / @as(Float, @floatFromInt(self.res[1])),
            @as(Float, @floatFromInt(z + 1)) / @as(Float, @floatFromInt(self.res[2])),
        );
        return .{ .pmin = p0, .pmax = p1 };
    }
};

pub const RayBoundsT = struct {
    t0: Float,
    t1: Float,
};

/// Safe NaN/zero-direction ray-AABB slab intersection clipped to [0, ray_tmax].
pub fn boundsIntersectT(b: Bounds3, ro: Vec3, rd: Vec3, ray_tmax: Float) ?RayBoundsT {
    if (!m.cfIsfinite(ro.x) or !m.cfIsfinite(ro.y) or !m.cfIsfinite(ro.z) or
        !m.cfIsfinite(rd.x) or !m.cfIsfinite(rd.y) or !m.cfIsfinite(rd.z) or
        !(ray_tmax > 0.0) or
        !(b.pmin.x <= b.pmax.x and b.pmin.y <= b.pmax.y and b.pmin.z <= b.pmax.z) or
        (rd.x == 0.0 and rd.y == 0.0 and rd.z == 0.0))
    {
        return null;
    }

    const p0 = [3]Float{ b.pmin.x, b.pmin.y, b.pmin.z };
    const p1 = [3]Float{ b.pmax.x, b.pmax.y, b.pmax.z };
    const o = [3]Float{ ro.x, ro.y, ro.z };
    const d = [3]Float{ rd.x, rd.y, rd.z };

    var t0: Float = 0.0;
    var t1: Float = ray_tmax;
    const g3_bound: Float = 1.0 + 2.0 * vm.gamma(3);

    for (0..3) |a| {
        if (d[a] == 0.0) {
            if (o[a] < p0[a] or o[a] > p1[a]) return null;
            continue;
        }
        const inv_d = 1.0 / d[a];
        var t_near = (p0[a] - o[a]) * inv_d;
        var t_far = (p1[a] - o[a]) * inv_d;
        if (m.cfIsnan(t_near) or m.cfIsnan(t_far)) return null;
        if (t_near > t_far) {
            const tmp = t_near;
            t_near = t_far;
            t_far = tmp;
        }
        // Conservative slab bound matching pbrt-v4 Bounds3::IntersectP
        t_far *= g3_bound;
        if (t_near > t0) t0 = t_near;
        if (t_far < t1) t1 = t_far;
        if (t0 > t1) return null;
    }
    if (!(t0 < t1) or !m.cfIsfinite(t0)) return null;
    return .{ .t0 = t0, .t1 = t1 };
}

pub const RayMajorantSegment = struct {
    t_min: Float,
    t_max: Float,
    sigma_maj: SampledSpectrum,
};

pub const HomogeneousMajorantIterator = struct {
    t_min: Float = types.inf,
    t_max: Float = -types.inf,
    sigma_maj: SampledSpectrum = spec.specZero(),
    called: bool = true,

    pub inline fn init(t_min: Float, t_max: Float, sigma_maj: SampledSpectrum) HomogeneousMajorantIterator {
        return .{
            .t_min = t_min,
            .t_max = t_max,
            .sigma_maj = sigma_maj,
            .called = !(t_min < t_max),
        };
    }

    pub inline fn next(self: *HomogeneousMajorantIterator) ?RayMajorantSegment {
        if (self.called or !(self.t_min < self.t_max)) return null;
        self.called = true;
        return .{
            .t_min = self.t_min,
            .t_max = self.t_max,
            .sigma_maj = self.sigma_maj,
        };
    }
};

pub const DDAMajorantIterator = struct {
    t_min: Float = types.inf,
    t_max: Float = -types.inf,
    sigma_t: SampledSpectrum = spec.specZero(),
    sigma_maj: SampledSpectrum = spec.specZero(),
    terminated: bool = true,
    grid: ?*const MajorantGrid = null,
    next_crossing_t: [3]Float = @splat(0.0),
    delta_t: [3]Float = @splat(0.0),
    step: [3]i32 = @splat(0),
    voxel_limit: [3]i32 = @splat(0),
    voxel: [3]i32 = @splat(0),

    pub fn init(ray: Ray, t_min: Float, t_max: Float, grid: *const MajorantGrid, sigma_t: SampledSpectrum) DDAMajorantIterator {
        var it = DDAMajorantIterator{
            .t_min = t_min,
            .t_max = t_max,
            .sigma_t = sigma_t,
            .grid = grid,
            .terminated = false,
        };
        if (grid.voxels.len == 0 or !(t_min < t_max)) {
            it.t_min = types.inf;
            it.t_max = -types.inf;
            it.terminated = true;
            return it;
        }

        const diag = grid.bounds.diagonal();
        if (!(diag.x > 0.0 and diag.y > 0.0 and diag.z > 0.0)) {
            it.t_min = types.inf;
            it.t_max = -types.inf;
            it.terminated = true;
            return it;
        }

        const go = grid.bounds.offset(ray.o);
        const gd = Vec3.init(ray.d.x / diag.x, ray.d.y / diag.y, ray.d.z / diag.z);
        const gi = Vec3.init(
            m.cfFma(t_min, gd.x, go.x),
            m.cfFma(t_min, gd.y, go.y),
            m.cfFma(t_min, gd.z, go.z),
        );

        const gi_a = [3]Float{ gi.x, gi.y, gi.z };
        var gd_a = [3]Float{ gd.x, gd.y, gd.z };

        for (0..3) |axis| {
            const res = grid.res[axis];
            const res_f: Float = @floatFromInt(res);
            const vpos = m.cfFloor(gi_a[axis] * res_f);
            const vidx: i32 = if (m.cfIsnan(vpos) or vpos <= 0.0)
                0
            else if (vpos >= @as(Float, @floatFromInt(res - 1)))
                res - 1
            else
                @intFromFloat(vpos);
            it.voxel[axis] = vidx;

            if (gd_a[axis] == -0.0) gd_a[axis] = 0.0;

            if (gd_a[axis] == 0.0) {
                it.delta_t[axis] = types.inf;
                it.next_crossing_t[axis] = types.inf;
                it.step[axis] = 1;
                it.voxel_limit[axis] = res;
            } else if (gd_a[axis] > 0.0) {
                it.delta_t[axis] = 1.0 / (gd_a[axis] * res_f);
                const next_voxel_pos = @as(Float, @floatFromInt(vidx + 1)) / res_f;
                it.next_crossing_t[axis] = t_min + (next_voxel_pos - gi_a[axis]) / gd_a[axis];
                it.step[axis] = 1;
                it.voxel_limit[axis] = res;
            } else {
                it.delta_t[axis] = 1.0 / (-gd_a[axis] * res_f);
                const next_voxel_pos = @as(Float, @floatFromInt(vidx)) / res_f;
                it.next_crossing_t[axis] = t_min + (next_voxel_pos - gi_a[axis]) / gd_a[axis];
                it.step[axis] = -1;
                it.voxel_limit[axis] = -1;
            }
        }
        return it;
    }

    pub fn next(self: *DDAMajorantIterator) ?RayMajorantSegment {
        if (self.terminated or !(self.t_min < self.t_max)) {
            self.terminated = true;
            return null;
        }
        const grid = self.grid orelse {
            self.terminated = true;
            return null;
        };

        // Exact pbrt-v4 Amanatides-Woo DDA axis selection
        const bits: usize = (@as(usize, @intFromBool(self.next_crossing_t[0] < self.next_crossing_t[1])) << 2) +
            (@as(usize, @intFromBool(self.next_crossing_t[0] < self.next_crossing_t[2])) << 1) +
            @as(usize, @intFromBool(self.next_crossing_t[1] < self.next_crossing_t[2]));
        const cmp_to_axis = [8]usize{ 2, 1, 2, 1, 2, 2, 0, 0 };
        const step_axis = cmp_to_axis[bits];
        const t_voxel_exit = types.fmin(self.t_max, self.next_crossing_t[step_axis]);

        const max_d = grid.lookup(self.voxel[0], self.voxel[1], self.voxel[2]);
        const seg_sigma = self.sigma_t * spec.specSplat(max_d);
        self.sigma_maj = seg_sigma;
        const seg = RayMajorantSegment{
            .t_min = self.t_min,
            .t_max = t_voxel_exit,
            .sigma_maj = seg_sigma,
        };

        self.t_min = t_voxel_exit;
        if (self.next_crossing_t[step_axis] > self.t_max)
            self.t_min = self.t_max;
        self.voxel[step_axis] += self.step[step_axis];
        if (self.voxel[step_axis] == self.voxel_limit[step_axis])
            self.t_min = self.t_max;
        self.next_crossing_t[step_axis] += self.delta_t[step_axis];
        if (!(self.t_min < self.t_max)) self.terminated = true;
        return seg;
    }
};

pub const RayMajorantIterator = union(enum) {
    homogeneous: HomogeneousMajorantIterator,
    dda: DDAMajorantIterator,

    pub inline fn initHomogeneous(t_min: Float, t_max: Float, sigma_maj: SampledSpectrum) RayMajorantIterator {
        return .{ .homogeneous = HomogeneousMajorantIterator.init(t_min, t_max, sigma_maj) };
    }

    pub inline fn initDda(ray: Ray, t_min: Float, t_max: Float, grid: *const MajorantGrid, sigma_t: SampledSpectrum) RayMajorantIterator {
        return .{ .dda = DDAMajorantIterator.init(ray, t_min, t_max, grid, sigma_t) };
    }

    pub inline fn empty() RayMajorantIterator {
        return initHomogeneous(types.inf, -types.inf, spec.specZero());
    }

    pub inline fn next(self: *RayMajorantIterator) ?RayMajorantSegment {
        return switch (self.*) {
            .homogeneous => |*it| it.next(),
            .dda => |*it| it.next(),
        };
    }
};

// ============================================================================
// 4. SampledGrid Trilinear Lookups & MaxValue (Exact pbrt-v4)
// ============================================================================

inline fn gridFloatAt(vals: []const Float, nx: i32, ny: i32, nz: i32, x: i32, y: i32, z: i32) Float {
    if (vals.len == 0 or x < 0 or x >= nx or y < 0 or y >= ny or z < 0 or z >= nz)
        return 0.0;
    const idx = (@as(usize, @intCast(z)) * @as(usize, @intCast(ny)) + @as(usize, @intCast(y))) *
        @as(usize, @intCast(nx)) + @as(usize, @intCast(x));
    return vals[idx];
}

fn gridFloatLookup(vals: []const Float, nx: i32, ny: i32, nz: i32, p: Vec3) Float {
    if (vals.len == 0 or nx <= 0 or ny <= 0 or nz <= 0)
        return 0.0;
    const sx = m.cfFma(p.x, @as(Float, @floatFromInt(nx)), -0.5);
    const sy = m.cfFma(p.y, @as(Float, @floatFromInt(ny)), -0.5);
    const sz = m.cfFma(p.z, @as(Float, @floatFromInt(nz)), -0.5);
    const fx = m.cfFloor(sx);
    const fy = m.cfFloor(sy);
    const fz = m.cfFloor(sz);
    if (m.cfIsnan(fx) or m.cfIsnan(fy) or m.cfIsnan(fz))
        return 0.0;
    const dx = sx - fx;
    const dy = sy - fy;
    const dz = sz - fz;
    const ix: i32 = @intFromFloat(types.fclamp(fx, -2.0, @as(Float, @floatFromInt(nx)) + 1.0));
    const iy: i32 = @intFromFloat(types.fclamp(fy, -2.0, @as(Float, @floatFromInt(ny)) + 1.0));
    const iz: i32 = @intFromFloat(types.fclamp(fz, -2.0, @as(Float, @floatFromInt(nz)) + 1.0));

    // Fast interior path
    if (ix >= 0 and ix < nx - 1 and iy >= 0 and iy < ny - 1 and iz >= 0 and iz < nz - 1) {
        const nxu: usize = @intCast(nx);
        const nyu: usize = @intCast(ny);
        const stride_z = nxu * nyu;
        const base = @as(usize, @intCast(iz)) * stride_z + @as(usize, @intCast(iy)) * nxu + @as(usize, @intCast(ix));
        const v000 = vals[base];
        const v100 = vals[base + 1];
        const v010 = vals[base + nxu];
        const v110 = vals[base + nxu + 1];
        const v001 = vals[base + stride_z];
        const v101 = vals[base + stride_z + 1];
        const v011 = vals[base + stride_z + nxu];
        const v111 = vals[base + stride_z + nxu + 1];
        const d00 = types.flerp(dx, v000, v100);
        const d10 = types.flerp(dx, v010, v110);
        const d01 = types.flerp(dx, v001, v101);
        const d11 = types.flerp(dx, v011, v111);
        return types.flerp(dz, types.flerp(dy, d00, d10), types.flerp(dy, d01, d11));
    }

    const d00 = types.flerp(dx, gridFloatAt(vals, nx, ny, nz, ix, iy, iz), gridFloatAt(vals, nx, ny, nz, ix + 1, iy, iz));
    const d10 = types.flerp(dx, gridFloatAt(vals, nx, ny, nz, ix, iy + 1, iz), gridFloatAt(vals, nx, ny, nz, ix + 1, iy + 1, iz));
    const d01 = types.flerp(dx, gridFloatAt(vals, nx, ny, nz, ix, iy, iz + 1), gridFloatAt(vals, nx, ny, nz, ix + 1, iy, iz + 1));
    const d11 = types.flerp(dx, gridFloatAt(vals, nx, ny, nz, ix, iy + 1, iz + 1), gridFloatAt(vals, nx, ny, nz, ix + 1, iy + 1, iz + 1));
    return types.flerp(dz, types.flerp(dy, d00, d10), types.flerp(dy, d01, d11));
}

inline fn floorToI32Clamped(v: Float, lo: i32, hi: i32) i32 {
    if (m.cfIsnan(v)) return lo;
    const fl = m.cfFloor(v);
    const lof: Float = @floatFromInt(lo);
    const hif: Float = @floatFromInt(hi);
    if (fl <= lof) return lo;
    if (fl >= hif) return hi;
    return @intFromFloat(fl);
}

fn gridFloatMaxValue(vals: []const Float, nx: i32, ny: i32, nz: i32, vb: Bounds3) Float {
    if (vals.len == 0 or nx <= 0 or ny <= 0 or nz <= 0)
        return 0.0;
    const x0 = floorToI32Clamped(vb.pmin.x * @as(Float, @floatFromInt(nx)) - 0.5, 0, nx - 1);
    const y0 = floorToI32Clamped(vb.pmin.y * @as(Float, @floatFromInt(ny)) - 0.5, 0, ny - 1);
    const z0 = floorToI32Clamped(vb.pmin.z * @as(Float, @floatFromInt(nz)) - 0.5, 0, nz - 1);
    const x1 = floorToI32Clamped(vb.pmax.x * @as(Float, @floatFromInt(nx)) - 0.5 + 1.0, 0, nx - 1);
    const y1 = floorToI32Clamped(vb.pmax.y * @as(Float, @floatFromInt(ny)) - 0.5 + 1.0, 0, ny - 1);
    const z1 = floorToI32Clamped(vb.pmax.z * @as(Float, @floatFromInt(nz)) - 0.5 + 1.0, 0, nz - 1);

    var mx: Float = 0.0;
    var z = z0;
    while (z <= z1) : (z += 1) {
        var y = y0;
        while (y <= y1) : (y += 1) {
            var x = x0;
            while (x <= x1) : (x += 1) {
                const v = gridFloatAt(vals, nx, ny, nz, x, y, z);
                if (v > mx) mx = v;
            }
        }
    }
    return mx;
}

/// Pre-baked RGBUnbounded voxel for RGBGridMedium (avoids 9.4 MiB LUT on hot path).
pub const BakedRGBVoxel = struct {
    poly: RGBSigmoidPoly = .{},
    scale: Float = 0.0,
};

inline fn bakedVoxelSample(v: *const BakedRGBVoxel, swl: *const SampledWavelengths) SampledSpectrum {
    if (v.scale <= 0.0) return spec.specZero();
    const sc = v.scale;
    const p = v.poly;
    return .{
        sc * p.eval(swl.lambda[0]),
        sc * p.eval(swl.lambda[1]),
        sc * p.eval(swl.lambda[2]),
        sc * p.eval(swl.lambda[3]),
    };
}

inline fn gridRgbAt(vals: []const BakedRGBVoxel, nx: i32, ny: i32, nz: i32, x: i32, y: i32, z: i32, swl: *const SampledWavelengths) SampledSpectrum {
    if (vals.len == 0 or x < 0 or x >= nx or y < 0 or y >= ny or z < 0 or z >= nz)
        return spec.specZero();
    const idx = (@as(usize, @intCast(z)) * @as(usize, @intCast(ny)) + @as(usize, @intCast(y))) *
        @as(usize, @intCast(nx)) + @as(usize, @intCast(x));
    return bakedVoxelSample(&vals[idx], swl);
}

fn gridRgbLookup(vals: []const BakedRGBVoxel, nx: i32, ny: i32, nz: i32, p: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
    if (vals.len == 0 or nx <= 0 or ny <= 0 or nz <= 0)
        return spec.specZero();
    const sx = m.cfFma(p.x, @as(Float, @floatFromInt(nx)), -0.5);
    const sy = m.cfFma(p.y, @as(Float, @floatFromInt(ny)), -0.5);
    const sz = m.cfFma(p.z, @as(Float, @floatFromInt(nz)), -0.5);
    const fx = m.cfFloor(sx);
    const fy = m.cfFloor(sy);
    const fz = m.cfFloor(sz);
    if (m.cfIsnan(fx) or m.cfIsnan(fy) or m.cfIsnan(fz))
        return spec.specZero();
    const dx = sx - fx;
    const dy = sy - fy;
    const dz = sz - fz;
    const ix: i32 = @intFromFloat(types.fclamp(fx, -2.0, @as(Float, @floatFromInt(nx)) + 1.0));
    const iy: i32 = @intFromFloat(types.fclamp(fy, -2.0, @as(Float, @floatFromInt(ny)) + 1.0));
    const iz: i32 = @intFromFloat(types.fclamp(fz, -2.0, @as(Float, @floatFromInt(nz)) + 1.0));

    const d00 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy, iz, swl), gridRgbAt(vals, nx, ny, nz, ix + 1, iy, iz, swl));
    const d10 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy + 1, iz, swl), gridRgbAt(vals, nx, ny, nz, ix + 1, iy + 1, iz, swl));
    const d01 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy, iz + 1, swl), gridRgbAt(vals, nx, ny, nz, ix + 1, iy, iz + 1, swl));
    const d11 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy + 1, iz + 1, swl), gridRgbAt(vals, nx, ny, nz, ix + 1, iy + 1, iz + 1, swl));
    return spec.specLerp(dz, spec.specLerp(dy, d00, d10), spec.specLerp(dy, d01, d11));
}

fn gridRgbMaxValue(vals: []const BakedRGBVoxel, nx: i32, ny: i32, nz: i32, vb: Bounds3) Float {
    if (vals.len == 0 or nx <= 0 or ny <= 0 or nz <= 0)
        return 0.0;
    const x0 = floorToI32Clamped(vb.pmin.x * @as(Float, @floatFromInt(nx)) - 0.5, 0, nx - 1);
    const y0 = floorToI32Clamped(vb.pmin.y * @as(Float, @floatFromInt(ny)) - 0.5, 0, ny - 1);
    const z0 = floorToI32Clamped(vb.pmin.z * @as(Float, @floatFromInt(nz)) - 0.5, 0, nz - 1);
    const x1 = floorToI32Clamped(vb.pmax.x * @as(Float, @floatFromInt(nx)) - 0.5 + 1.0, 0, nx - 1);
    const y1 = floorToI32Clamped(vb.pmax.y * @as(Float, @floatFromInt(ny)) - 0.5 + 1.0, 0, ny - 1);
    const z1 = floorToI32Clamped(vb.pmax.z * @as(Float, @floatFromInt(nz)) - 0.5 + 1.0, 0, nz - 1);

    var mx: Float = 0.0;
    var z = z0;
    while (z <= z1) : (z += 1) {
        var y = y0;
        while (y <= y1) : (y += 1) {
            var x = x0;
            while (x <= x1) : (x += 1) {
                const idx = (@as(usize, @intCast(z)) * @as(usize, @intCast(ny)) + @as(usize, @intCast(y))) *
                    @as(usize, @intCast(nx)) + @as(usize, @intCast(x));
                const v = &vals[idx];
                if (v.scale > 0.0) {
                    const mv = v.scale * rgbSigmoidPolyMax(v.poly);
                    if (mv > mx) mx = mv;
                }
            }
        }
    }
    return mx;
}

fn bakeRgbGrid(allocator: std.mem.Allocator, cs: *const RGBColorSpace, src: []const Vec3, nvox: usize) ![]BakedRGBVoxel {
    if (src.len == 0 or nvox == 0) return &.{};
    const dst = try allocator.alloc(BakedRGBVoxel, nvox);
    const n = @min(src.len, nvox);
    for (0..n) |k| {
        const cl = Vec3.init(
            types.fmax(0.0, src[k].x),
            types.fmax(0.0, src[k].y),
            types.fmax(0.0, src[k].z),
        );
        const sc = 2.0 * cl.maxComp();
        dst[k].scale = sc;
        if (sc > 0.0) {
            dst[k].poly = spec.rgb2specScaled(cs, cl, sc);
        } else {
            dst[k].poly = .{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf };
        }
    }
    for (n..nvox) |k| {
        dst[k] = .{ .poly = .{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf }, .scale = 0.0 };
    }
    return dst;
}

// ============================================================================
// 5. Measured Subsurface Scattering Presets (47 pbrt-v4 Presets)
// ============================================================================

const MeasuredSSPreset = struct {
    name: []const u8,
    sigma_prime_s: Vec3,
    sigma_a: Vec3,
};

const medium_presets = [_]MeasuredSSPreset{
    .{ .name = "Apple", .sigma_prime_s = Vec3.init(2.29, 2.39, 1.97), .sigma_a = Vec3.init(0.0030, 0.0034, 0.046) },
    .{ .name = "Chicken1", .sigma_prime_s = Vec3.init(0.15, 0.21, 0.38), .sigma_a = Vec3.init(0.015, 0.077, 0.19) },
    .{ .name = "Chicken2", .sigma_prime_s = Vec3.init(0.19, 0.25, 0.32), .sigma_a = Vec3.init(0.018, 0.088, 0.20) },
    .{ .name = "Cream", .sigma_prime_s = Vec3.init(7.38, 5.47, 3.15), .sigma_a = Vec3.init(0.0002, 0.0028, 0.0163) },
    .{ .name = "Ketchup", .sigma_prime_s = Vec3.init(0.18, 0.07, 0.03), .sigma_a = Vec3.init(0.061, 0.97, 1.45) },
    .{ .name = "Marble", .sigma_prime_s = Vec3.init(2.19, 2.62, 3.00), .sigma_a = Vec3.init(0.0021, 0.0041, 0.0071) },
    .{ .name = "Potato", .sigma_prime_s = Vec3.init(0.68, 0.70, 0.55), .sigma_a = Vec3.init(0.0024, 0.0090, 0.12) },
    .{ .name = "Skimmilk", .sigma_prime_s = Vec3.init(0.70, 1.22, 1.90), .sigma_a = Vec3.init(0.0014, 0.0025, 0.0142) },
    .{ .name = "Skin1", .sigma_prime_s = Vec3.init(0.74, 0.88, 1.01), .sigma_a = Vec3.init(0.032, 0.17, 0.48) },
    .{ .name = "Skin2", .sigma_prime_s = Vec3.init(1.09, 1.59, 1.79), .sigma_a = Vec3.init(0.013, 0.070, 0.145) },
    .{ .name = "Spectralon", .sigma_prime_s = Vec3.init(11.6, 20.4, 14.9), .sigma_a = Vec3.init(0.00, 0.00, 0.00) },
    .{ .name = "Wholemilk", .sigma_prime_s = Vec3.init(2.55, 3.21, 3.77), .sigma_a = Vec3.init(0.0011, 0.0024, 0.014) },
    .{ .name = "Lowfat Milk", .sigma_prime_s = Vec3.init(0.89187, 1.5136, 2.532), .sigma_a = Vec3.init(0.002875, 0.00575, 0.0115) },
    .{ .name = "Reduced Milk", .sigma_prime_s = Vec3.init(2.4858, 3.1669, 4.5214), .sigma_a = Vec3.init(0.0025556, 0.0051111, 0.012778) },
    .{ .name = "Regular Milk", .sigma_prime_s = Vec3.init(4.5513, 5.8294, 7.136), .sigma_a = Vec3.init(0.0015333, 0.0046, 0.019933) },
    .{ .name = "Espresso", .sigma_prime_s = Vec3.init(0.72378, 0.84557, 1.0247), .sigma_a = Vec3.init(4.7984, 6.5751, 8.8493) },
    .{ .name = "Mint Mocha Coffee", .sigma_prime_s = Vec3.init(0.31602, 0.38538, 0.48131), .sigma_a = Vec3.init(3.772, 5.8228, 7.82) },
    .{ .name = "Lowfat Soy Milk", .sigma_prime_s = Vec3.init(0.30576, 0.34233, 0.61664), .sigma_a = Vec3.init(0.0014375, 0.0071875, 0.035937) },
    .{ .name = "Regular Soy Milk", .sigma_prime_s = Vec3.init(0.59223, 0.73866, 1.4693), .sigma_a = Vec3.init(0.0019167, 0.0095833, 0.065167) },
    .{ .name = "Lowfat Chocolate Milk", .sigma_prime_s = Vec3.init(0.64925, 0.83916, 1.1057), .sigma_a = Vec3.init(0.0115, 0.0368, 0.1564) },
    .{ .name = "Regular Chocolate Milk", .sigma_prime_s = Vec3.init(1.4585, 2.1289, 2.9527), .sigma_a = Vec3.init(0.010063, 0.043125, 0.14375) },
    .{ .name = "Coke", .sigma_prime_s = Vec3.init(8.9053e-05, 8.372e-05, 0.0), .sigma_a = Vec3.init(0.10014, 0.16503, 0.2468) },
    .{ .name = "Pepsi", .sigma_prime_s = Vec3.init(6.1697e-05, 4.2564e-05, 0.0), .sigma_a = Vec3.init(0.091641, 0.14158, 0.20729) },
    .{ .name = "Sprite", .sigma_prime_s = Vec3.init(6.0306e-06, 6.4139e-06, 6.5504e-06), .sigma_a = Vec3.init(0.001886, 0.0018308, 0.0020025) },
    .{ .name = "Gatorade", .sigma_prime_s = Vec3.init(0.0024574, 0.003007, 0.0037325), .sigma_a = Vec3.init(0.024794, 0.019289, 0.008878) },
    .{ .name = "Chardonnay", .sigma_prime_s = Vec3.init(1.7982e-05, 1.3758e-05, 1.2023e-05), .sigma_a = Vec3.init(0.010782, 0.011855, 0.023997) },
    .{ .name = "White Zinfandel", .sigma_prime_s = Vec3.init(1.7501e-05, 1.9069e-05, 1.288e-05), .sigma_a = Vec3.init(0.012072, 0.016184, 0.019843) },
    .{ .name = "Merlot", .sigma_prime_s = Vec3.init(2.1129e-05, 0.0, 0.0), .sigma_a = Vec3.init(0.11632, 0.25191, 0.29434) },
    .{ .name = "Budweiser Beer", .sigma_prime_s = Vec3.init(2.4356e-05, 2.4079e-05, 1.0564e-05), .sigma_a = Vec3.init(0.011492, 0.024911, 0.057786) },
    .{ .name = "Coors Light Beer", .sigma_prime_s = Vec3.init(5.0922e-05, 4.301e-05, 0.0), .sigma_a = Vec3.init(0.006164, 0.013984, 0.034983) },
    .{ .name = "Clorox", .sigma_prime_s = Vec3.init(0.0024035, 0.0031373, 0.003991), .sigma_a = Vec3.init(0.0033542, 0.014892, 0.026297) },
    .{ .name = "Apple Juice", .sigma_prime_s = Vec3.init(0.00013612, 0.00015836, 0.000227), .sigma_a = Vec3.init(0.012957, 0.023741, 0.052184) },
    .{ .name = "Cranberry Juice", .sigma_prime_s = Vec3.init(0.00010402, 0.00011646, 7.8139e-05), .sigma_a = Vec3.init(0.039437, 0.094223, 0.12426) },
    .{ .name = "Grape Juice", .sigma_prime_s = Vec3.init(5.382e-05, 0.0, 0.0), .sigma_a = Vec3.init(0.10404, 0.23958, 0.29325) },
    .{ .name = "Ruby Grapefruit Juice", .sigma_prime_s = Vec3.init(0.011002, 0.010927, 0.011036), .sigma_a = Vec3.init(0.085867, 0.18314, 0.25262) },
    .{ .name = "White Grapefruit Juice", .sigma_prime_s = Vec3.init(0.22826, 0.23998, 0.32748), .sigma_a = Vec3.init(0.0138, 0.018831, 0.056781) },
    .{ .name = "Shampoo", .sigma_prime_s = Vec3.init(0.0007176, 0.0008303, 0.0009016), .sigma_a = Vec3.init(0.014107, 0.045693, 0.061717) },
    .{ .name = "Strawberry Shampoo", .sigma_prime_s = Vec3.init(0.00015671, 0.00015947, 1.518e-05), .sigma_a = Vec3.init(0.01449, 0.05796, 0.075823) },
    .{ .name = "Head & Shoulders Shampoo", .sigma_prime_s = Vec3.init(0.023805, 0.028804, 0.034306), .sigma_a = Vec3.init(0.084621, 0.15688, 0.20365) },
    .{ .name = "Lemon Tea Powder", .sigma_prime_s = Vec3.init(0.040224, 0.045264, 0.051081), .sigma_a = Vec3.init(2.4288, 4.5757, 7.2127) },
    .{ .name = "Orange Powder", .sigma_prime_s = Vec3.init(0.00015617, 0.00017482, 0.0001762), .sigma_a = Vec3.init(0.001449, 0.003441, 0.007863) },
    .{ .name = "Pink Lemonade Powder", .sigma_prime_s = Vec3.init(0.00012103, 0.00013073, 0.00012528), .sigma_a = Vec3.init(0.001165, 0.002366, 0.003195) },
    .{ .name = "Cappuccino Powder", .sigma_prime_s = Vec3.init(1.8436, 2.5851, 2.1662), .sigma_a = Vec3.init(35.844, 49.547, 61.084) },
    .{ .name = "Salt Powder", .sigma_prime_s = Vec3.init(0.027333, 0.032451, 0.031979), .sigma_a = Vec3.init(0.28415, 0.3257, 0.34148) },
    .{ .name = "Sugar Powder", .sigma_prime_s = Vec3.init(0.00022272, 0.00025513, 0.000271), .sigma_a = Vec3.init(0.012638, 0.031051, 0.050124) },
    .{ .name = "Suisse Mocha Powder", .sigma_prime_s = Vec3.init(2.7979, 3.5452, 4.3365), .sigma_a = Vec3.init(17.502, 27.004, 35.433) },
    .{ .name = "Pacific Ocean Surface Water", .sigma_prime_s = Vec3.init(0.0001764, 0.00032095, 0.00019617), .sigma_a = Vec3.init(0.031845, 0.031324, 0.030147) },
};

pub const ScatteringPresetSpecs = struct {
    sigma_a: SpecParam,
    sigma_s: SpecParam,
};

pub fn getScatteringPreset(name: []const u8) ?ScatteringPresetSpecs {
    const srgb = spec.getColorSpace(.srgb);
    for (medium_presets) |preset| {
        if (std.mem.eql(u8, name, preset.name)) {
            return .{
                .sigma_a = SpecParam.rgbUnbounded(srgb, preset.sigma_a),
                .sigma_s = SpecParam.rgbUnbounded(srgb, preset.sigma_prime_s),
            };
        }
    }
    return null;
}

// ============================================================================
// 6. Participating Media Types
// ============================================================================

pub const MediumKind = enum(u8) {
    homogeneous = 0,
    uniform_grid,
    nanovdb,
    rgb_grid,
};

pub const MediumProperties = struct {
    sigma_a: SampledSpectrum = spec.specZero(),
    sigma_s: SampledSpectrum = spec.specZero(),
    Le: SampledSpectrum = spec.specZero(),
    g: Float = 0.0,
};

const AchromaticPair = struct {
    is_achromatic: bool = false,
    sigma_a: Float = 0.0,
    sigma_s: Float = 0.0,
};

fn detectAchromatic(sigma_a: *const SpecParam, sigma_s: *const SpecParam) AchromaticPair {
    if (sigma_a.isAchromatic()) |sa| {
        if (sigma_s.isAchromatic()) |ss| {
            return .{ .is_achromatic = true, .sigma_a = sa, .sigma_s = ss };
        }
    }
    return .{};
}

/// 1) HomogeneousMedium
pub const HomogeneousMedium = struct {
    sigma_a: SpecParam = SpecParam.constant(0.0),
    sigma_s: SpecParam = SpecParam.constant(0.0),
    Le: SpecParam = SpecParam.constant(0.0),
    sigma_scale: Float = 1.0,
    le_scale: Float = 0.0,
    g: Float = 0.0,
    is_emissive: bool = false,
    is_achromatic: bool = true,
    sigma_a_achrom: Float = 0.0,
    sigma_s_achrom: Float = 0.0,

    pub fn init(
        sigma_a_in: SpecParam,
        sigma_s_in: SpecParam,
        sigma_scale: Float,
        Le_in: SpecParam,
        le_scale: Float,
        g: Float,
    ) HomogeneousMedium {
        var sa = sigma_a_in;
        var ss = sigma_s_in;
        var le = Le_in;
        sa.bake();
        ss.bake();
        le.bake();
        const ach = detectAchromatic(&sa, &ss);
        return .{
            .sigma_a = sa,
            .sigma_s = ss,
            .Le = le,
            .sigma_scale = sigma_scale,
            .le_scale = le_scale,
            .g = g,
            .is_emissive = (le_scale > 0.0) and (le.maxValue() > 0.0),
            .is_achromatic = ach.is_achromatic,
            .sigma_a_achrom = ach.sigma_a,
            .sigma_s_achrom = ach.sigma_s,
        };
    }

    pub fn deinit(self: *HomogeneousMedium, allocator: std.mem.Allocator) void {
        self.sigma_a.deinit(allocator);
        self.sigma_s.deinit(allocator);
        self.Le.deinit(allocator);
        self.* = .{};
    }

    pub inline fn isEmissive(self: *const HomogeneousMedium) bool {
        return self.is_emissive;
    }

    pub fn samplePoint(self: *const HomogeneousMedium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        _ = p;
        const sc = spec.specSplat(self.sigma_scale);
        var out = MediumProperties{
            .sigma_a = self.sigma_a.sampleTabulated(swl) * sc,
            .sigma_s = self.sigma_s.sampleTabulated(swl) * sc,
            .Le = spec.specZero(),
            .g = self.g,
        };
        if (self.is_emissive) {
            out.Le = self.Le.sampleTabulated(swl) * spec.specSplat(self.le_scale);
        }
        return out;
    }

    pub fn sampleRay(self: *const HomogeneousMedium, ray: Ray, t_max: Float, swl: *const SampledWavelengths) HomogeneousMajorantIterator {
        _ = ray;
        const sc = spec.specSplat(self.sigma_scale);
        const sa = self.sigma_a.sampleTabulated(swl) * sc;
        const ss = self.sigma_s.sampleTabulated(swl) * sc;
        return HomogeneousMajorantIterator.init(0.0, t_max, sa + ss);
    }
};

/// 2) UniformGridMedium
pub const UniformGridMedium = struct {
    render_from_medium: Transform = Transform.identity(),
    bounds: Bounds3 = Bounds3.empty(),
    sigma_a: SpecParam = SpecParam.constant(0.0),
    sigma_s: SpecParam = SpecParam.constant(0.0),
    Le: SpecParam = SpecParam.constant(0.0),
    sigma_scale: Float = 1.0,
    le_scale: Float = 0.0,
    g: Float = 0.0,
    temperature_offset: Float = 0.0,
    temperature_scale: Float = 1.0,
    is_emissive: bool = false,
    is_achromatic: bool = true,
    sigma_a_achrom: Float = 0.0,
    sigma_s_achrom: Float = 0.0,
    majorant_grid: MajorantGrid = .{},
    nx: i32 = 0,
    ny: i32 = 0,
    nz: i32 = 0,
    density_grid: []Float = &.{},
    temperature_grid: []Float = &.{},
    le_scale_grid: []Float = &.{},
    le_nx: i32 = 0,
    le_ny: i32 = 0,
    le_nz: i32 = 0,

    pub const InitParams = struct {
        render_from_medium: Transform = Transform.identity(),
        bounds: Bounds3,
        sigma_a: SpecParam,
        sigma_s: SpecParam,
        sigma_scale: Float = 1.0,
        g: Float = 0.0,
        nx: i32,
        ny: i32,
        nz: i32,
        density: ?[]const Float = null,
        temperature: ?[]const Float = null,
        temperature_offset: Float = 0.0,
        temperature_scale: Float = 1.0,
        Le: SpecParam = SpecParam.constant(0.0),
        le_scale_grid: ?[]const Float = null,
        le_nx: i32 = 0,
        le_ny: i32 = 0,
        le_nz: i32 = 0,
        le_scale: Float = 0.0,
        maj_res: i32 = 0, // 0 uses default 16 (matching pbrt-v4 GridMedium)
    };

    pub fn init(allocator: std.mem.Allocator, params: InitParams) !UniformGridMedium {
        var sa = params.sigma_a;
        var ss = params.sigma_s;
        var le = params.Le;
        sa.bake();
        ss.bake();
        le.bake();
        const ach = detectAchromatic(&sa, &ss);

        const nx: i32 = if (params.nx > 0) params.nx else 1;
        const ny: i32 = if (params.ny > 0) params.ny else 1;
        const nz: i32 = if (params.nz > 0) params.nz else 1;
        const nvox: usize = @as(usize, @intCast(nx)) * @as(usize, @intCast(ny)) * @as(usize, @intCast(nz));

        var density_grid: []Float = &.{};
        errdefer if (density_grid.len > 0) allocator.free(density_grid);
        if (params.density) |dsrc| {
            density_grid = try allocator.alloc(Float, nvox);
            @memset(density_grid, 0.0);
            const ncopy = @min(dsrc.len, nvox);
            @memcpy(density_grid[0..ncopy], dsrc[0..ncopy]);
        }

        var temperature_grid: []Float = &.{};
        errdefer if (temperature_grid.len > 0) allocator.free(temperature_grid);
        if (params.temperature) |tsrc| {
            temperature_grid = try allocator.alloc(Float, nvox);
            @memset(temperature_grid, 0.0);
            const ncopy = @min(tsrc.len, nvox);
            @memcpy(temperature_grid[0..ncopy], tsrc[0..ncopy]);
        }

        var le_scale_grid: []Float = &.{};
        errdefer if (le_scale_grid.len > 0) allocator.free(le_scale_grid);
        var le_nx: i32 = 0;
        var le_ny: i32 = 0;
        var le_nz: i32 = 0;
        if (params.le_scale_grid) |lsrc| {
            if (params.le_nx > 0 and params.le_ny > 0 and params.le_nz > 0) {
                const nle: usize = @as(usize, @intCast(params.le_nx)) *
                    @as(usize, @intCast(params.le_ny)) *
                    @as(usize, @intCast(params.le_nz));
                le_scale_grid = try allocator.alloc(Float, nle);
                @memset(le_scale_grid, 0.0);
                const ncopy = @min(lsrc.len, nle);
                @memcpy(le_scale_grid[0..ncopy], lsrc[0..ncopy]);
                le_nx = params.le_nx;
                le_ny = params.le_ny;
                le_nz = params.le_nz;
            }
        }

        const mr: i32 = if (params.maj_res > 0) params.maj_res else 16;
        var majorant_grid = try MajorantGrid.init(allocator, params.bounds, mr, mr, mr);
        errdefer majorant_grid.deinit(allocator);

        var z: i32 = 0;
        while (z < mr) : (z += 1) {
            var y: i32 = 0;
            while (y < mr) : (y += 1) {
                var x: i32 = 0;
                while (x < mr) : (x += 1) {
                    const vb = majorant_grid.voxelBounds(x, y, z);
                    const mv = gridFloatMaxValue(density_grid, nx, ny, nz, vb);
                    majorant_grid.set(x, y, z, mv);
                }
            }
        }

        const is_em = (temperature_grid.len > 0) or ((params.le_scale > 0.0) and (le.maxValue() > 0.0));
        return .{
            .render_from_medium = params.render_from_medium,
            .bounds = params.bounds,
            .sigma_a = sa,
            .sigma_s = ss,
            .Le = le,
            .sigma_scale = params.sigma_scale,
            .le_scale = params.le_scale,
            .g = params.g,
            .temperature_offset = params.temperature_offset,
            .temperature_scale = params.temperature_scale,
            .is_emissive = is_em,
            .is_achromatic = ach.is_achromatic,
            .sigma_a_achrom = ach.sigma_a,
            .sigma_s_achrom = ach.sigma_s,
            .majorant_grid = majorant_grid,
            .nx = nx,
            .ny = ny,
            .nz = nz,
            .density_grid = density_grid,
            .temperature_grid = temperature_grid,
            .le_scale_grid = le_scale_grid,
            .le_nx = le_nx,
            .le_ny = le_ny,
            .le_nz = le_nz,
        };
    }

    pub fn deinit(self: *UniformGridMedium, allocator: std.mem.Allocator) void {
        self.sigma_a.deinit(allocator);
        self.sigma_s.deinit(allocator);
        self.Le.deinit(allocator);
        self.majorant_grid.deinit(allocator);
        if (self.density_grid.len > 0) allocator.free(self.density_grid);
        if (self.temperature_grid.len > 0) allocator.free(self.temperature_grid);
        if (self.le_scale_grid.len > 0) allocator.free(self.le_scale_grid);
        self.* = .{};
    }

    pub inline fn isEmissive(self: *const UniformGridMedium) bool {
        return self.is_emissive;
    }

    pub fn samplePoint(self: *const UniformGridMedium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        const pm = self.render_from_medium.applyInvPoint(p);
        const po = self.bounds.offset(pm);
        var d = gridFloatLookup(self.density_grid, self.nx, self.ny, self.nz, po);
        if (d < 0.0) d = 0.0;
        const sc = spec.specSplat(self.sigma_scale * d);
        var out = MediumProperties{
            .sigma_a = self.sigma_a.sampleTabulated(swl) * sc,
            .sigma_s = self.sigma_s.sampleTabulated(swl) * sc,
            .Le = spec.specZero(),
            .g = self.g,
        };

        if (self.is_emissive) {
            const scale = if (self.le_scale_grid.len > 0)
                gridFloatLookup(self.le_scale_grid, self.le_nx, self.le_ny, self.le_nz, po) * self.le_scale
            else
                self.le_scale;
            if (scale > 0.0) {
                if (self.temperature_grid.len > 0) {
                    var temp = gridFloatLookup(self.temperature_grid, self.nx, self.ny, self.nz, po);
                    temp = (temp - self.temperature_offset) * self.temperature_scale;
                    if (temp > 100.0) {
                        out.Le = spec.specSplat(scale) * spec.blackbodySample(temp, true, swl);
                    }
                } else {
                    out.Le = spec.specSplat(scale) * self.Le.sampleTabulated(swl);
                }
            }
        }
        return out;
    }

    pub fn sampleRay(self: *const UniformGridMedium, ray: Ray, t_max_in: Float, swl: *const SampledWavelengths) RayMajorantIterator {
        var t_max = t_max_in;
        const ray_m = self.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit_t = boundsIntersectT(self.bounds, ray_m.o, ray_m.d, t_max) orelse return RayMajorantIterator.empty();
        const sc = spec.specSplat(self.sigma_scale);
        const sa = self.sigma_a.sampleTabulated(swl) * sc;
        const ss = self.sigma_s.sampleTabulated(swl) * sc;
        return RayMajorantIterator.initDda(ray_m, hit_t.t0, hit_t.t1, &self.majorant_grid, sa + ss);
    }
};

/// Immutable tracking payload after NanoVDB construction. `density != null` is the eligibility flag.
/// Stores both extinction roundings used by the two estimators (st_delta vs st_ratio).
pub const NanoVdbTracking = struct {
    density: ?*const NanoVdbGrid = null,
    voxels: []const Float = &.{},
    bounds: Bounds3 = Bounds3.empty(),
    inv_diag: Vec3 = Vec3.zero(),
    medium_from_render: Mat4 = Mat4.identity(),
    st_delta: Float = 0.0,
    p_abs: Float = 0.0,
    p_sca: Float = 0.0,
    st_ratio: Float = 0.0,
    g: Float = 0.0,
};

pub const TrackingRay = struct {
    o: Vec3 = Vec3.zero(),
    d: Vec3 = Vec3.zero(),
    t_max: Float = 0.0,
    inv_length: Float = 0.0,

    pub inline fn init(r: Ray, t_max: Float) TrackingRay {
        const len = r.d.len();
        if (!(len > 0.0) or !m.cfIsfinite(len) or !(t_max > 0.0)) return .{};
        const inv = 1.0 / len;
        return .{
            .o = r.o,
            .d = r.d.scale(inv),
            .t_max = if (m.cfIsinf(t_max)) types.inf else t_max * len,
            .inv_length = inv,
        };
    }
};

pub const TrackingHit = struct {
    t: Float = 0.0,
    rl_scale: Float = 1.0,
};

pub const NvdbStepStatus = enum(i32) {
    escaped = 0,
    terminated = 1,
    scattered = 2,
};

pub const DeltaTrackStatus = enum(i32) {
    not_eligible = -1,
    unscattered = 0,
    scattered = 1,
    absorbed = 2,
};

pub const NvdbVolpathOut = struct {
    status: NvdbStepStatus,
    T_maj: SampledSpectrum,
    p_scatter: Vec3 = Vec3.zero(),
    sigma_s: SampledSpectrum = spec.specZero(),
    g: Float = 0.0,
};

pub const DeltaTrackOut = struct {
    status: DeltaTrackStatus,
    t: Float = 0.0,
    rl_scale: Float = 1.0,
    g: Float = 0.0,
};

/// 3) NanoVdbMedium
pub const NanoVdbMedium = struct {
    render_from_medium: Transform = Transform.identity(),
    bounds: Bounds3 = Bounds3.empty(),
    sigma_a: SpecParam = SpecParam.constant(0.0),
    sigma_s: SpecParam = SpecParam.constant(0.0),
    sigma_scale: Float = 1.0,
    le_scale: Float = 0.0,
    g: Float = 0.0,
    temperature_offset: Float = 0.0,
    temperature_scale: Float = 1.0,
    is_emissive: bool = false,
    is_achromatic: bool = true,
    sigma_a_achrom: Float = 0.0,
    sigma_s_achrom: Float = 0.0,
    majorant_grid: MajorantGrid = .{},
    tracking: NanoVdbTracking = .{},
    nvdb_density: ?*const NanoVdbGrid = null,
    nvdb_temperature: ?*const NanoVdbGrid = null,
    owned_density: ?*NanoVdbGrid = null,
    owned_temperature: ?*NanoVdbGrid = null,

    pub const InitParams = struct {
        render_from_medium: Transform = Transform.identity(),
        sigma_a: SpecParam,
        sigma_s: SpecParam,
        sigma_scale: Float = 1.0,
        g: Float = 0.0,
        le_scale: Float = 0.0,
        temperature_offset: Float = 0.0,
        temperature_scale: Float = 1.0,
    };

    /// Initialize NanoVdbMedium from borrowed grid pointers (caller guarantees lifetime >= medium).
    pub fn init(
        allocator: std.mem.Allocator,
        density_grid: *const NanoVdbGrid,
        temperature_grid: ?*const NanoVdbGrid,
        params: InitParams,
    ) !NanoVdbMedium {
        return initInternal(allocator, density_grid, temperature_grid, null, null, params);
    }

    /// Initialize NanoVdbMedium taking ownership of value-passed NanoVdbGrid(s).
    /// Boxes them on the heap so moving NanoVdbMedium inside MediumStore never invalidates pointers.
    pub fn initOwned(
        allocator: std.mem.Allocator,
        density_grid: NanoVdbGrid,
        temperature_grid: ?NanoVdbGrid,
        params: InitParams,
    ) !NanoVdbMedium {
        const dg = try allocator.create(NanoVdbGrid);
        dg.* = density_grid;
        errdefer {
            dg.deinit(allocator);
            allocator.destroy(dg);
        }

        var tg: ?*NanoVdbGrid = null;
        if (temperature_grid) |tval| {
            const tp = try allocator.create(NanoVdbGrid);
            tp.* = tval;
            tg = tp;
        }
        errdefer if (tg) |tp| {
            tp.deinit(allocator);
            allocator.destroy(tp);
        };

        return initInternal(allocator, dg, tg, dg, tg, params);
    }

    /// Convenience loader directly from a .nvdb file path.
    pub fn initFromFile(
        allocator: std.mem.Allocator,
        filename: []const u8,
        density_name: ?[]const u8,
        temperature_name: ?[]const u8,
        params: InitParams,
    ) !NanoVdbMedium {
        const dname = if (density_name) |dn| (if (dn.len > 0) dn else "density") else "density";
        const tname = if (temperature_name) |tn| (if (tn.len > 0) tn else "temperature") else "temperature";

        const dg = try allocator.create(NanoVdbGrid);
        dg.* = try NanoVdbGrid.load(allocator, filename, dname);
        errdefer {
            dg.deinit(allocator);
            allocator.destroy(dg);
        }

        var tg: ?*NanoVdbGrid = null;
        if (NanoVdbGrid.load(allocator, filename, tname)) |tval| {
            const tp = try allocator.create(NanoVdbGrid);
            tp.* = tval;
            tg = tp;
        } else |_| {}
        errdefer if (tg) |tp| {
            tp.deinit(allocator);
            allocator.destroy(tp);
        };

        return initInternal(allocator, dg, tg, dg, tg, params);
    }

    fn initInternal(
        allocator: std.mem.Allocator,
        density_grid: *const NanoVdbGrid,
        temperature_grid: ?*const NanoVdbGrid,
        owned_density: ?*NanoVdbGrid,
        owned_temperature: ?*NanoVdbGrid,
        params: InitParams,
    ) !NanoVdbMedium {
        var sa = params.sigma_a;
        var ss = params.sigma_s;
        sa.bake();
        ss.bake();
        const ach = detectAchromatic(&sa, &ss);

        var dmin: [3]f32 = undefined;
        var dmax: [3]f32 = undefined;
        density_grid.worldBounds(&dmin, &dmax);
        const d_bounds = Bounds3{
            .pmin = Vec3.init(@floatCast(dmin[0]), @floatCast(dmin[1]), @floatCast(dmin[2])),
            .pmax = Vec3.init(@floatCast(dmax[0]), @floatCast(dmax[1]), @floatCast(dmax[2])),
        };
        var u_bounds = d_bounds;

        var expanded = false;
        if (temperature_grid) |tg| {
            var tmin: [3]f32 = undefined;
            var tmax: [3]f32 = undefined;
            tg.worldBounds(&tmin, &tmax);
            const t_bounds = Bounds3{
                .pmin = Vec3.init(@floatCast(tmin[0]), @floatCast(tmin[1]), @floatCast(tmin[2])),
                .pmax = Vec3.init(@floatCast(tmax[0]), @floatCast(tmax[1]), @floatCast(tmax[2])),
            };
            u_bounds = d_bounds.unionBox(t_bounds);
            expanded = (u_bounds.pmin.x != d_bounds.pmin.x or u_bounds.pmin.y != d_bounds.pmin.y or
                u_bounds.pmin.z != d_bounds.pmin.z or u_bounds.pmax.x != d_bounds.pmax.x or
                u_bounds.pmax.y != d_bounds.pmax.y or u_bounds.pmax.z != d_bounds.pmax.z);
        }

        const RES: i32 = 64;
        const RES_U: usize = 64;
        const RES_F: Float = 64.0;
        var majorant_grid = try MajorantGrid.init(allocator, u_bounds, RES, RES, RES);
        errdefer majorant_grid.deinit(allocator);

        if (!expanded) {
            if (comptime types.float_as_double) {
                const n_vox: usize = RES_U * RES_U * RES_U;
                const tmp32 = try allocator.alloc(f32, n_vox);
                defer allocator.free(tmp32);
                @memset(tmp32, 0.0);
                density_grid.buildMajorant(RES, RES, RES, tmp32);
                for (0..n_vox) |k| majorant_grid.voxels[k] = @floatCast(tmp32[k]);
            } else {
                density_grid.buildMajorant(RES, RES, RES, majorant_grid.voxels);
            }
        } else {
            // Build 64^3 majorant over density bounds via nanovdb.buildMajorant, then conservatively
            // remap onto union bounds so every cell intersecting density_bounds bounds all overlapping cells.
            const n_vox: usize = RES_U * RES_U * RES_U;
            const tmp = try allocator.alloc(f32, n_vox);
            defer allocator.free(tmp);
            @memset(tmp, 0.0);
            density_grid.buildMajorant(RES, RES, RES, tmp);

            const d_diag = d_bounds.diagonal();
            const valid_d = (d_diag.x > 0.0 and d_diag.y > 0.0 and d_diag.z > 0.0);
            var z: i32 = 0;
            while (z < RES) : (z += 1) {
                const wz0 = types.flerp(@as(Float, @floatFromInt(z)) / RES_F, u_bounds.pmin.z, u_bounds.pmax.z);
                const wz1 = types.flerp(@as(Float, @floatFromInt(z + 1)) / RES_F, u_bounds.pmin.z, u_bounds.pmax.z);
                var y: i32 = 0;
                while (y < RES) : (y += 1) {
                    const wy0 = types.flerp(@as(Float, @floatFromInt(y)) / RES_F, u_bounds.pmin.y, u_bounds.pmax.y);
                    const wy1 = types.flerp(@as(Float, @floatFromInt(y + 1)) / RES_F, u_bounds.pmin.y, u_bounds.pmax.y);
                    var x: i32 = 0;
                    while (x < RES) : (x += 1) {
                        const wx0 = types.flerp(@as(Float, @floatFromInt(x)) / RES_F, u_bounds.pmin.x, u_bounds.pmax.x);
                        const wx1 = types.flerp(@as(Float, @floatFromInt(x + 1)) / RES_F, u_bounds.pmin.x, u_bounds.pmax.x);
                        if (!valid_d or wx1 < d_bounds.pmin.x or wx0 > d_bounds.pmax.x or
                            wy1 < d_bounds.pmin.y or wy0 > d_bounds.pmax.y or
                            wz1 < d_bounds.pmin.z or wz0 > d_bounds.pmax.z)
                        {
                            continue;
                        }
                        const tx0 = floorToI32Clamped((wx0 - d_bounds.pmin.x) / d_diag.x * RES_F, 0, RES - 1);
                        const tx1 = floorToI32Clamped((wx1 - d_bounds.pmin.x) / d_diag.x * RES_F, 0, RES - 1);
                        const ty0 = floorToI32Clamped((wy0 - d_bounds.pmin.y) / d_diag.y * RES_F, 0, RES - 1);
                        const ty1 = floorToI32Clamped((wy1 - d_bounds.pmin.y) / d_diag.y * RES_F, 0, RES - 1);
                        const tz0 = floorToI32Clamped((wz0 - d_bounds.pmin.z) / d_diag.z * RES_F, 0, RES - 1);
                        const tz1 = floorToI32Clamped((wz1 - d_bounds.pmin.z) / d_diag.z * RES_F, 0, RES - 1);
                        var mx: Float = 0.0;
                        var tz = tz0;
                        while (tz <= tz1) : (tz += 1) {
                            var ty = ty0;
                            while (ty <= ty1) : (ty += 1) {
                                var tx = tx0;
                                while (tx <= tx1) : (tx += 1) {
                                    const tidx = @as(usize, @intCast(tx)) +
                                        RES_U * (@as(usize, @intCast(ty)) + RES_U * @as(usize, @intCast(tz)));
                                    const v: Float = @floatCast(tmp[tidx]);
                                    if (v > mx) mx = v;
                                }
                            }
                        }
                        majorant_grid.set(x, y, z, mx);
                    }
                }
            }
        }

        var tracking = NanoVdbTracking{};
        const diag = u_bounds.diagonal();
        if (ach.is_achromatic and majorant_grid.voxels.len > 0 and
            diag.x > 0.0 and diag.y > 0.0 and diag.z > 0.0 and
            m.cfIsfinite(diag.x) and m.cfIsfinite(diag.y) and m.cfIsfinite(diag.z))
        {
            const sa_sc = ach.sigma_a * params.sigma_scale;
            const ss_sc = ach.sigma_s * params.sigma_scale;
            const st = sa_sc + ss_sc;
            const ratio = (ach.sigma_a + ach.sigma_s) * params.sigma_scale;
            const inv = if (st > 0.0) 1.0 / st else 0.0;
            tracking = .{
                .density = density_grid,
                .voxels = majorant_grid.voxels,
                .bounds = u_bounds,
                .inv_diag = Vec3.init(1.0 / diag.x, 1.0 / diag.y, 1.0 / diag.z),
                .medium_from_render = params.render_from_medium.m_inv,
                .st_delta = st,
                .p_abs = sa_sc * inv,
                .p_sca = ss_sc * inv,
                .st_ratio = ratio,
                .g = params.g,
            };
        }

        return .{
            .render_from_medium = params.render_from_medium,
            .bounds = u_bounds,
            .sigma_a = sa,
            .sigma_s = ss,
            .sigma_scale = params.sigma_scale,
            .le_scale = params.le_scale,
            .g = params.g,
            .temperature_offset = params.temperature_offset,
            .temperature_scale = params.temperature_scale,
            .is_emissive = (temperature_grid != null) and (params.le_scale > 0.0),
            .is_achromatic = ach.is_achromatic,
            .sigma_a_achrom = ach.sigma_a,
            .sigma_s_achrom = ach.sigma_s,
            .majorant_grid = majorant_grid,
            .tracking = tracking,
            .nvdb_density = density_grid,
            .nvdb_temperature = temperature_grid,
            .owned_density = owned_density,
            .owned_temperature = owned_temperature,
        };
    }

    pub fn deinit(self: *NanoVdbMedium, allocator: std.mem.Allocator) void {
        self.sigma_a.deinit(allocator);
        self.sigma_s.deinit(allocator);
        self.majorant_grid.deinit(allocator);
        if (self.owned_density) |dg| {
            dg.deinit(allocator);
            allocator.destroy(dg);
        }
        if (self.owned_temperature) |tg| {
            tg.deinit(allocator);
            allocator.destroy(tg);
        }
        self.* = .{};
    }

    pub inline fn isEmissive(self: *const NanoVdbMedium) bool {
        return self.is_emissive;
    }

    pub fn samplePoint(self: *const NanoVdbMedium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        var out = MediumProperties{ .g = self.g };
        const pm = self.render_from_medium.applyInvPoint(p);
        const pw = [3]f32{ @floatCast(pm.x), @floatCast(pm.y), @floatCast(pm.z) };
        var d: Float = if (self.nvdb_density) |dg| @floatCast(dg.sampleWorld(pw)) else 0.0;
        if (d < 0.0) d = 0.0;
        if (d > 0.0) {
            const sc = spec.specSplat(self.sigma_scale * d);
            out.sigma_a = self.sigma_a.sampleTabulated(swl) * sc;
            out.sigma_s = self.sigma_s.sampleTabulated(swl) * sc;
        }
        if (self.nvdb_temperature) |tg| {
            if (self.le_scale > 0.0) {
                var temp: Float = @floatCast(tg.sampleWorld(pw));
                temp = (temp - self.temperature_offset) * self.temperature_scale;
                if (temp > 100.0) {
                    out.Le = spec.specSplat(self.le_scale) * spec.blackbodySample(temp, true, swl);
                }
            }
        }
        return out;
    }

    pub fn sampleRay(self: *const NanoVdbMedium, ray: Ray, t_max_in: Float, swl: *const SampledWavelengths) RayMajorantIterator {
        var t_max = t_max_in;
        const ray_m = self.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit_t = boundsIntersectT(self.bounds, ray_m.o, ray_m.d, t_max) orelse return RayMajorantIterator.empty();
        const sc = spec.specSplat(self.sigma_scale);
        const sa = self.sigma_a.sampleTabulated(swl) * sc;
        const ss = self.sigma_s.sampleTabulated(swl) * sc;
        return RayMajorantIterator.initDda(ray_m, hit_t.t0, hit_t.t1, &self.majorant_grid, sa + ss);
    }

    /// Callback-free NanoVDB shadow tracking loop bit-exact to sampleTMaj + volpath shadow callback.
    pub fn sampleTMajShadow(
        self: *const NanoVdbMedium,
        ray_in: Ray,
        t_max_in: Float,
        u_in: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
        acc_d_cache: ?*NanoVdbAccessor,
        io_T_ray: *SampledSpectrum,
        io_r_l: *SampledSpectrum,
        io_r_u: *SampledSpectrum,
    ) SampledSpectrum {
        const dg = self.nvdb_density orelse return spec.specSplat(1.0);

        const d = ray_in.d;
        const dir_len = m.cfSqrt(m.cfFma(d.z, d.z, m.cfFma(d.x, d.x, d.y * d.y)));
        if (!(dir_len > 0.0) or !m.cfIsfinite(dir_len) or !(t_max_in > 0.0))
            return spec.specSplat(1.0);

        var t_max = if (m.cfIsinf(t_max_in)) types.inf else (t_max_in * dir_len);
        var ray = ray_in;
        ray.d = d.div(dir_len);

        const ray_m = self.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit_t = boundsIntersectT(self.bounds, ray_m.o, ray_m.d, t_max) orelse
            return spec.specSplat(1.0);

        var sa_base: SampledSpectrum = undefined;
        var ss_base: SampledSpectrum = undefined;
        if (self.is_achromatic) {
            sa_base = spec.specSplat(self.sigma_a_achrom * self.sigma_scale);
            ss_base = spec.specSplat(self.sigma_s_achrom * self.sigma_scale);
        } else {
            const sc = spec.specSplat(self.sigma_scale);
            sa_base = self.sigma_a.sampleTabulated(swl) * sc;
            ss_base = self.sigma_s.sampleTabulated(swl) * sc;
        }

        var iter = DDAMajorantIterator.init(ray_m, hit_t.t0, hit_t.t1, &self.majorant_grid, sa_base + ss_base);
        var acc_d_local = dg.initAccessor();
        const acc_d: *NanoVdbAccessor = if (acc_d_cache) |c| blk: {
            if (c.grid != dg) c.* = dg.initAccessor();
            break :blk c;
        } else &acc_d_local;

        var T_ray = io_T_ray.*;
        var r_l = io_r_l.*;
        var r_u = io_r_u.*;
        var T_maj = spec.specSplat(1.0);
        var u = u_in;

        while (iter.next()) |seg| {
            if (!(seg.sigma_maj[0] > 0.0)) {
                T_maj *= safeExpNegTau(seg.t_max - seg.t_min, seg.sigma_maj);
                continue;
            }

            var t_min = seg.t_min;
            while (true) {
                const t = t_min + sampling.sampleExponential(u, seg.sigma_maj[0]);
                u = rng.nextFloat();

                if (t < seg.t_max) {
                    T_maj *= safeExpNegTau(t - t_min, seg.sigma_maj);
                    const pdf = T_maj[0] * seg.sigma_maj[0];
                    if (!(pdf > 0.0) or !m.cfIsfinite(pdf)) {
                        io_T_ray.* = spec.specZero();
                        io_r_l.* = r_l;
                        io_r_u.* = r_u;
                        return spec.specSplat(1.0);
                    }

                    const p = Vec3.init(
                        m.cfFma(t, ray.d.x, ray.o.x),
                        m.cfFma(t, ray.d.y, ray.o.y),
                        m.cfFma(t, ray.d.z, ray.o.z),
                    );
                    const pm = self.render_from_medium.applyInvPoint(p);
                    const pw = [3]f32{ @floatCast(pm.x), @floatCast(pm.y), @floatCast(pm.z) };
                    const pi = dg.worldToIndex(pw);
                    const dv: Float = @floatCast(acc_d.sampleIndexFast(pi[0], pi[1], pi[2]));

                    const sigma_n: SampledSpectrum = if (dv > 0.0) blk: {
                        const vd = spec.specSplat(dv);
                        break :blk spec.specClampZero(seg.sigma_maj - (sa_base * vd) - (ss_base * vd));
                    } else spec.specClampZero(seg.sigma_maj);

                    const vpdf = spec.specSplat(pdf);
                    T_ray = (T_ray * T_maj * sigma_n) / vpdf;
                    r_l = (r_l * T_maj * seg.sigma_maj) / vpdf;
                    r_u = (r_u * T_maj * sigma_n) / vpdf;

                    const avg_r = spec.specAvg(r_l + r_u);
                    if (!(avg_r > 0.0) or !m.cfIsfinite(avg_r) or
                        !specAllFinite(T_ray) or !specAllFinite(r_l) or !specAllFinite(r_u))
                    {
                        io_T_ray.* = spec.specZero();
                        io_r_l.* = r_l;
                        io_r_u.* = r_u;
                        return spec.specSplat(1.0);
                    }

                    const Tr = T_ray / spec.specSplat(avg_r);
                    if (spec.specMaxComp(Tr) < 0.05) {
                        const q: Float = 0.75;
                        if (rng.nextFloat() < q) {
                            T_ray = spec.specZero();
                        } else {
                            T_ray = T_ray / spec.specSplat(1.0 - q);
                        }
                    }

                    if (!spec.specAnyNonzero(T_ray)) {
                        io_T_ray.* = T_ray;
                        io_r_l.* = r_l;
                        io_r_u.* = r_u;
                        return spec.specSplat(1.0);
                    }
                    T_maj = spec.specSplat(1.0);
                    t_min = t;
                } else {
                    T_maj *= safeExpNegTau(seg.t_max - t_min, seg.sigma_maj);
                    break;
                }
            }
        }

        io_T_ray.* = T_ray;
        io_r_l.* = r_l;
        io_r_u.* = r_u;
        return T_maj;
    }

    /// Callback-free NanoVDB volpath tracking loop bit-exact to sampleTMaj + volpath callback.
    pub fn sampleTMajVolpath(
        self: *const NanoVdbMedium,
        ray_in: Ray,
        t_max_in: Float,
        u_in: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
        acc_d_cache: ?*NanoVdbAccessor,
        acc_t_cache: ?*NanoVdbAccessor,
        depth: i32,
        max_depth: i32,
        io_L: *SampledSpectrum,
        io_beta: *SampledSpectrum,
        io_r_u: *SampledSpectrum,
        io_r_l: *SampledSpectrum,
    ) NvdbVolpathOut {
        const dg = self.nvdb_density orelse
            return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };

        const d = ray_in.d;
        const dir_len = m.cfSqrt(m.cfFma(d.z, d.z, m.cfFma(d.x, d.x, d.y * d.y)));
        if (!(dir_len > 0.0) or !m.cfIsfinite(dir_len) or !(t_max_in > 0.0))
            return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };

        var t_max = if (m.cfIsinf(t_max_in)) types.inf else (t_max_in * dir_len);
        var ray = ray_in;
        ray.d = d.div(dir_len);

        const ray_m = self.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit_t = boundsIntersectT(self.bounds, ray_m.o, ray_m.d, t_max) orelse
            return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };

        var sa_base: SampledSpectrum = undefined;
        var ss_base: SampledSpectrum = undefined;
        if (self.is_achromatic) {
            sa_base = spec.specSplat(self.sigma_a_achrom * self.sigma_scale);
            ss_base = spec.specSplat(self.sigma_s_achrom * self.sigma_scale);
        } else {
            const sc = spec.specSplat(self.sigma_scale);
            sa_base = self.sigma_a.sampleTabulated(swl) * sc;
            ss_base = self.sigma_s.sampleTabulated(swl) * sc;
        }

        var iter = DDAMajorantIterator.init(ray_m, hit_t.t0, hit_t.t1, &self.majorant_grid, sa_base + ss_base);
        var acc_d_local = dg.initAccessor();
        const acc_d: *NanoVdbAccessor = if (acc_d_cache) |c| blk: {
            if (c.grid != dg) c.* = dg.initAccessor();
            break :blk c;
        } else &acc_d_local;

        const has_em = (self.nvdb_temperature != null and self.le_scale > 0.0);
        var acc_t_local: NanoVdbAccessor = undefined;
        var acc_t: ?*NanoVdbAccessor = null;
        var bb_cache = BlackbodyCache{};
        if (has_em) {
            const tg = self.nvdb_temperature.?;
            if (acc_t_cache) |c| {
                if (c.grid != tg) c.* = tg.initAccessor();
                acc_t = c;
            } else {
                acc_t_local = tg.initAccessor();
                acc_t = &acc_t_local;
            }
        }

        var beta = io_beta.*;
        var r_u = io_r_u.*;
        var r_l = io_r_l.*;
        var T_maj = spec.specSplat(1.0);
        var u = u_in;

        while (iter.next()) |seg| {
            if (!(seg.sigma_maj[0] > 0.0)) {
                T_maj *= safeExpNegTau(seg.t_max - seg.t_min, seg.sigma_maj);
                continue;
            }

            var t_min = seg.t_min;
            while (true) {
                const t = t_min + sampling.sampleExponential(u, seg.sigma_maj[0]);
                u = rng.nextFloat();

                if (t < seg.t_max) {
                    T_maj *= safeExpNegTau(t - t_min, seg.sigma_maj);
                    if (!spec.specAnyNonzero(beta) or
                        !(seg.sigma_maj[0] > 0.0) or !m.cfIsfinite(seg.sigma_maj[0]) or
                        !(T_maj[0] > 0.0) or !m.cfIsfinite(T_maj[0]))
                    {
                        io_beta.* = beta;
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{ .status = .terminated, .T_maj = T_maj };
                    }

                    const p = Vec3.init(
                        m.cfFma(t, ray.d.x, ray.o.x),
                        m.cfFma(t, ray.d.y, ray.o.y),
                        m.cfFma(t, ray.d.z, ray.o.z),
                    );
                    const pm = self.render_from_medium.applyInvPoint(p);
                    const pw = [3]f32{ @floatCast(pm.x), @floatCast(pm.y), @floatCast(pm.z) };
                    const pi = dg.worldToIndex(pw);
                    const dv: Float = @floatCast(acc_d.sampleIndexFast(pi[0], pi[1], pi[2]));

                    var sa = spec.specZero();
                    var ss = spec.specZero();
                    if (dv > 0.0) {
                        const vd = spec.specSplat(dv);
                        sa = sa_base * vd;
                        ss = ss_base * vd;
                    }

                    if (has_em and depth < max_depth) {
                        const tg = self.nvdb_temperature.?;
                        const ti = tg.worldToIndex(pw);
                        var temp: Float = @floatCast(acc_t.?.sampleIndexFast(ti[0], ti[1], ti[2]));
                        temp = (temp - self.temperature_offset) * self.temperature_scale;
                        if (temp > 100.0) {
                            const le = spec.specSplat(self.le_scale) *
                                spec.blackbodyCached(temp, true, swl, &bb_cache);
                            if (spec.specAnyNonzero(le)) {
                                const pdf_e = seg.sigma_maj[0] * T_maj[0];
                                if (pdf_e > 0.0 and m.cfIsfinite(pdf_e)) {
                                    const vpdf = spec.specSplat(pdf_e);
                                    const betap = (beta * T_maj) / vpdf;
                                    const r_e = (r_u * seg.sigma_maj * T_maj) / vpdf;
                                    const r_e_avg = spec.specAvg(r_e);
                                    if (r_e_avg > 0.0 and m.cfIsfinite(r_e_avg)) {
                                        const em = (betap * sa * le) / spec.specSplat(r_e_avg);
                                        if (specIsValidRadiance(em))
                                            io_L.* = io_L.* + em;
                                    }
                                }
                            }
                        }
                    }

                    const p_absorb = types.fmax(0.0, sa[0] / seg.sigma_maj[0]);
                    const p_scatter = types.fmax(0.0, ss[0] / seg.sigma_maj[0]);
                    const p_null = types.fmax(0.0, 1.0 - p_absorb - p_scatter);
                    const p_sum = p_absorb + p_scatter + p_null;
                    if (!(p_sum > 0.0) or !m.cfIsfinite(p_sum)) {
                        io_beta.* = beta;
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{ .status = .terminated, .T_maj = T_maj };
                    }

                    const um = rng.nextFloat() * p_sum;
                    if (um < p_absorb) {
                        io_beta.* = beta;
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{ .status = .terminated, .T_maj = T_maj };
                    }
                    if (um < p_absorb + p_scatter) {
                        io_beta.* = beta;
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{
                            .status = .scattered,
                            .T_maj = T_maj,
                            .p_scatter = p,
                            .sigma_s = ss,
                            .g = self.g,
                        };
                    }

                    // Null scattering
                    const sigma_n = spec.specClampZero(seg.sigma_maj - sa - ss);
                    const pdf = T_maj[0] * sigma_n[0];
                    if (!(pdf > 0.0) or !m.cfIsfinite(pdf)) {
                        io_beta.* = spec.specZero();
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };
                    }
                    const vpdf = spec.specSplat(pdf);
                    beta = (beta * T_maj * sigma_n) / vpdf;
                    r_u = (r_u * T_maj * sigma_n) / vpdf;
                    r_l = (r_l * T_maj * seg.sigma_maj) / vpdf;
                    if (!specAllFinite(beta) or !specAllFinite(r_u) or !specAllFinite(r_l)) {
                        io_beta.* = spec.specZero();
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };
                    }
                    if (!spec.specAnyNonzero(beta) or !spec.specAnyNonzero(r_u)) {
                        io_beta.* = beta;
                        io_r_u.* = r_u;
                        io_r_l.* = r_l;
                        return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };
                    }
                    T_maj = spec.specSplat(1.0);
                    t_min = t;
                } else {
                    T_maj *= safeExpNegTau(seg.t_max - t_min, seg.sigma_maj);
                    break;
                }
            }
        }

        io_beta.* = beta;
        io_r_u.* = r_u;
        io_r_l.* = r_l;
        return .{ .status = .escaped, .T_maj = T_maj };
    }

    /// Fused register-resident achromatic NanoVDB ratio-tracking fast path (zero FastExp4,
    /// zero callback overhead, affine index stepping, cached NanoVdbAccessor reuse).
    /// Returns true if handled (updates io_Tr and optional io_r_u in place; io_r_l is invariant),
    /// or false if caller should fall back to generic sampleTMaj.
    pub fn ratioTrackAchromaticAcc(
        self: *const NanoVdbMedium,
        ray: Ray,
        t_max: Float,
        rng: *PbrtRNG,
        acc_d_cache: ?*NanoVdbAccessor,
        io_Tr: *SampledSpectrum,
        io_r_l: ?*const SampledSpectrum,
        io_r_u: ?*SampledSpectrum,
    ) bool {
        const dg = self.tracking.density orelse return false;
        var local = dg.initAccessor();
        const acc: *NanoVdbAccessor = if (acc_d_cache) |c| blk: {
            if (c.grid != dg) c.* = dg.initAccessor();
            break :blk c;
        } else &local;
        const seg = TrackingRay.init(ray, t_max);
        nvdbRatio(&self.tracking, &seg, rng, acc, io_Tr, io_r_l, io_r_u);
        return true;
    }

    pub fn ratioTrackAchromatic(
        self: *const NanoVdbMedium,
        ray: Ray,
        t_max: Float,
        rng: *PbrtRNG,
        io_Tr: *SampledSpectrum,
        io_r_l: ?*const SampledSpectrum,
        io_r_u: ?*SampledSpectrum,
    ) bool {
        return self.ratioTrackAchromaticAcc(ray, t_max, rng, null, io_Tr, io_r_l, io_r_u);
    }

    /// Fused register-resident achromatic NanoVDB delta-tracking fast path (supports both
    /// non-emissive clouds and emissive blackbody temperature volumes).
    pub fn deltaTrackAchromaticAcc(
        self: *const NanoVdbMedium,
        ray: Ray,
        t_max: Float,
        u_init: Float,
        rng: *PbrtRNG,
        acc_d_cache: ?*NanoVdbAccessor,
        acc_t_cache: ?*NanoVdbAccessor,
        bb_cache_in: ?*BlackbodyCache,
        swl: ?*const SampledWavelengths,
        allow_emit: bool,
        beta: SampledSpectrum,
        inv_ru_avg: Float,
        io_L: ?*SampledSpectrum,
    ) DeltaTrackOut {
        const dg = self.tracking.density orelse return .{ .status = .not_eligible };
        const seg = TrackingRay.init(ray, t_max);
        var local_d = dg.initAccessor();
        const acc_d: *NanoVdbAccessor = if (acc_d_cache) |c| blk: {
            if (c.grid != dg) c.* = dg.initAccessor();
            break :blk c;
        } else &local_d;

        var hit = TrackingHit{};
        var status: DeltaTrackStatus = .unscattered;
        if (allow_emit and self.is_emissive and self.nvdb_temperature != null and
            self.le_scale > 0.0 and self.sigma_a_achrom * self.sigma_scale > 0.0 and
            swl != null and io_L != null and inv_ru_avg > 0.0 and m.cfIsfinite(inv_ru_avg))
        {
            const tg = self.nvdb_temperature.?;
            var local_t = tg.initAccessor();
            const acc_t: *NanoVdbAccessor = if (acc_t_cache) |c| blk: {
                if (c.grid != tg) c.* = tg.initAccessor();
                break :blk c;
            } else &local_t;
            var local_bb = BlackbodyCache{};
            const bb = bb_cache_in orelse &local_bb;
            status = nvdbDeltaImpl(
                true,
                &self.tracking,
                &seg,
                u_init,
                rng,
                acc_d,
                &hit,
                self,
                acc_t,
                bb,
                swl.?,
                beta,
                self.le_scale * inv_ru_avg,
                io_L.?,
            );
        } else {
            status = nvdbDelta(&self.tracking, &seg, u_init, rng, acc_d, &hit);
        }
        return .{
            .status = status,
            .t = if (status == .scattered) hit.t else 0.0,
            .rl_scale = if (status != .absorbed) hit.rl_scale else 1.0,
            .g = if (status == .scattered) self.g else 0.0,
        };
    }

    pub fn deltaTrackAchromatic(
        self: *const NanoVdbMedium,
        ray: Ray,
        t_max: Float,
        u_init: Float,
        rng: *PbrtRNG,
        swl: ?*const SampledWavelengths,
        allow_emit: bool,
        beta: SampledSpectrum,
        inv_ru_avg: Float,
        io_L: ?*SampledSpectrum,
    ) DeltaTrackOut {
        var bb_cache = BlackbodyCache{};
        return self.deltaTrackAchromaticAcc(
            ray,
            t_max,
            u_init,
            rng,
            null,
            null,
            &bb_cache,
            swl,
            allow_emit,
            beta,
            inv_ru_avg,
            io_L,
        );
    }
};

/// 4) RGBGridMedium
pub const RGBGridMedium = struct {
    render_from_medium: Transform = Transform.identity(),
    bounds: Bounds3 = Bounds3.empty(),
    rgb_cs: ?*const RGBColorSpace = null,
    sigma_scale: Float = 1.0,
    le_scale: Float = 0.0,
    g: Float = 0.0,
    is_emissive: bool = false,
    majorant_grid: MajorantGrid = .{},
    nx: i32 = 0,
    ny: i32 = 0,
    nz: i32 = 0,
    rgb_sigma_a: []BakedRGBVoxel = &.{},
    rgb_sigma_s: []BakedRGBVoxel = &.{},
    rgb_le: []BakedRGBVoxel = &.{},

    pub const InitParams = struct {
        render_from_medium: Transform = Transform.identity(),
        bounds: Bounds3,
        cs: ?*const RGBColorSpace = null,
        nx: i32,
        ny: i32,
        nz: i32,
        sigma_a_rgb: ?[]const Vec3 = null,
        sigma_s_rgb: ?[]const Vec3 = null,
        sigma_scale: Float = 1.0,
        le_rgb: ?[]const Vec3 = null,
        le_scale: Float = 0.0,
        g: Float = 0.0,
        maj_res: i32 = 0, // 0 uses default 16
    };

    pub fn init(allocator: std.mem.Allocator, params: InitParams) !RGBGridMedium {
        const cs = params.cs orelse spec.getColorSpace(.srgb);
        const nx: i32 = if (params.nx > 0) params.nx else 1;
        const ny: i32 = if (params.ny > 0) params.ny else 1;
        const nz: i32 = if (params.nz > 0) params.nz else 1;
        const nvox: usize = @as(usize, @intCast(nx)) * @as(usize, @intCast(ny)) * @as(usize, @intCast(nz));

        var rgb_sigma_a: []BakedRGBVoxel = &.{};
        errdefer if (rgb_sigma_a.len > 0) allocator.free(rgb_sigma_a);
        if (params.sigma_a_rgb) |sa_src| {
            rgb_sigma_a = try bakeRgbGrid(allocator, cs, sa_src, nvox);
        }

        var rgb_sigma_s: []BakedRGBVoxel = &.{};
        errdefer if (rgb_sigma_s.len > 0) allocator.free(rgb_sigma_s);
        if (params.sigma_s_rgb) |ss_src| {
            rgb_sigma_s = try bakeRgbGrid(allocator, cs, ss_src, nvox);
        }

        var rgb_le: []BakedRGBVoxel = &.{};
        errdefer if (rgb_le.len > 0) allocator.free(rgb_le);
        if (params.le_rgb) |le_src| {
            rgb_le = try bakeRgbGrid(allocator, cs, le_src, nvox);
        }

        const mr: i32 = if (params.maj_res > 0) params.maj_res else 16;
        var majorant_grid = try MajorantGrid.init(allocator, params.bounds, mr, mr, mr);
        errdefer majorant_grid.deinit(allocator);

        var z: i32 = 0;
        while (z < mr) : (z += 1) {
            var y: i32 = 0;
            while (y < mr) : (y += 1) {
                var x: i32 = 0;
                while (x < mr) : (x += 1) {
                    const vb = majorant_grid.voxelBounds(x, y, z);
                    const ma: Float = if (rgb_sigma_a.len > 0) gridRgbMaxValue(rgb_sigma_a, nx, ny, nz, vb) else 1.0;
                    const ms: Float = if (rgb_sigma_s.len > 0) gridRgbMaxValue(rgb_sigma_s, nx, ny, nz, vb) else 1.0;
                    majorant_grid.set(x, y, z, params.sigma_scale * (ma + ms));
                }
            }
        }

        return .{
            .render_from_medium = params.render_from_medium,
            .bounds = params.bounds,
            .rgb_cs = cs,
            .sigma_scale = params.sigma_scale,
            .le_scale = params.le_scale,
            .g = params.g,
            .is_emissive = (rgb_le.len > 0) and (params.le_scale > 0.0),
            .majorant_grid = majorant_grid,
            .nx = nx,
            .ny = ny,
            .nz = nz,
            .rgb_sigma_a = rgb_sigma_a,
            .rgb_sigma_s = rgb_sigma_s,
            .rgb_le = rgb_le,
        };
    }

    pub fn deinit(self: *RGBGridMedium, allocator: std.mem.Allocator) void {
        self.majorant_grid.deinit(allocator);
        if (self.rgb_sigma_a.len > 0) allocator.free(self.rgb_sigma_a);
        if (self.rgb_sigma_s.len > 0) allocator.free(self.rgb_sigma_s);
        if (self.rgb_le.len > 0) allocator.free(self.rgb_le);
        self.* = .{};
    }

    pub inline fn isEmissive(self: *const RGBGridMedium) bool {
        return self.is_emissive;
    }

    pub fn samplePoint(self: *const RGBGridMedium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        const pm = self.render_from_medium.applyInvPoint(p);
        const po = self.bounds.offset(pm);
        const sc = spec.specSplat(self.sigma_scale);
        var out = MediumProperties{
            .sigma_a = sc * (if (self.rgb_sigma_a.len > 0)
                gridRgbLookup(self.rgb_sigma_a, self.nx, self.ny, self.nz, po, swl)
            else
                spec.specSplat(1.0)),
            .sigma_s = sc * (if (self.rgb_sigma_s.len > 0)
                gridRgbLookup(self.rgb_sigma_s, self.nx, self.ny, self.nz, po, swl)
            else
                spec.specSplat(1.0)),
            .Le = spec.specZero(),
            .g = self.g,
        };
        if (self.rgb_le.len > 0 and self.le_scale > 0.0) {
            const cs = self.rgb_cs orelse spec.getColorSpace(.srgb);
            const raw = gridRgbLookup(self.rgb_le, self.nx, self.ny, self.nz, po, swl);
            out.Le = spec.specSplat(self.le_scale) * raw * spec.illuminantSample(cs, swl);
        }
        return out;
    }

    pub fn sampleRay(self: *const RGBGridMedium, ray: Ray, t_max_in: Float, swl: *const SampledWavelengths) RayMajorantIterator {
        _ = swl;
        var t_max = t_max_in;
        const ray_m = self.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit_t = boundsIntersectT(self.bounds, ray_m.o, ray_m.d, t_max) orelse return RayMajorantIterator.empty();
        return RayMajorantIterator.initDda(ray_m, hit_t.t0, hit_t.t1, &self.majorant_grid, spec.specSplat(1.0));
    }
};

/// Polymorphic Participating Medium (tagged union of all 4 medium types).
pub const Medium = union(MediumKind) {
    homogeneous: HomogeneousMedium,
    uniform_grid: UniformGridMedium,
    nanovdb: NanoVdbMedium,
    rgb_grid: RGBGridMedium,

    pub fn initHomogeneous(
        sigma_a: SpecParam,
        sigma_s: SpecParam,
        sigma_scale: Float,
        Le: SpecParam,
        le_scale: Float,
        g: Float,
    ) Medium {
        return .{ .homogeneous = HomogeneousMedium.init(sigma_a, sigma_s, sigma_scale, Le, le_scale, g) };
    }

    pub fn initUniformGrid(allocator: std.mem.Allocator, params: UniformGridMedium.InitParams) !Medium {
        return .{ .uniform_grid = try UniformGridMedium.init(allocator, params) };
    }

    pub fn initNanoVdb(
        allocator: std.mem.Allocator,
        density_grid: *const NanoVdbGrid,
        temperature_grid: ?*const NanoVdbGrid,
        params: NanoVdbMedium.InitParams,
    ) !Medium {
        return .{ .nanovdb = try NanoVdbMedium.init(allocator, density_grid, temperature_grid, params) };
    }

    pub fn initNanoVdbOwned(
        allocator: std.mem.Allocator,
        density_grid: NanoVdbGrid,
        temperature_grid: ?NanoVdbGrid,
        params: NanoVdbMedium.InitParams,
    ) !Medium {
        return .{ .nanovdb = try NanoVdbMedium.initOwned(allocator, density_grid, temperature_grid, params) };
    }

    pub fn initNanoVdbFile(
        allocator: std.mem.Allocator,
        filename: []const u8,
        density_name: ?[]const u8,
        temperature_name: ?[]const u8,
        params: NanoVdbMedium.InitParams,
    ) !Medium {
        return .{ .nanovdb = try NanoVdbMedium.initFromFile(allocator, filename, density_name, temperature_name, params) };
    }

    pub fn initRgbGrid(allocator: std.mem.Allocator, params: RGBGridMedium.InitParams) !Medium {
        return .{ .rgb_grid = try RGBGridMedium.init(allocator, params) };
    }

    pub fn deinit(self: *Medium, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .homogeneous => |*h| h.deinit(allocator),
            .uniform_grid => |*u| u.deinit(allocator),
            .nanovdb => |*n| n.deinit(allocator),
            .rgb_grid => |*r| r.deinit(allocator),
        }
    }

    pub inline fn isEmissive(self: *const Medium) bool {
        return switch (self.*) {
            .homogeneous => |*h| h.isEmissive(),
            .uniform_grid => |*u| u.isEmissive(),
            .nanovdb => |*n| n.isEmissive(),
            .rgb_grid => |*r| r.isEmissive(),
        };
    }

    pub fn samplePoint(self: *const Medium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        return switch (self.*) {
            .homogeneous => |*h| h.samplePoint(p, swl),
            .uniform_grid => |*u| u.samplePoint(p, swl),
            .nanovdb => |*n| n.samplePoint(p, swl),
            .rgb_grid => |*r| r.samplePoint(p, swl),
        };
    }

    pub fn sampleRay(self: *const Medium, ray: Ray, t_max: Float, swl: *const SampledWavelengths) RayMajorantIterator {
        return switch (self.*) {
            .homogeneous => |*h| .{ .homogeneous = h.sampleRay(ray, t_max, swl) },
            .uniform_grid => |*u| u.sampleRay(ray, t_max, swl),
            .nanovdb => |*n| n.sampleRay(ray, t_max, swl),
            .rgb_grid => |*r| r.sampleRay(ray, t_max, swl),
        };
    }

    pub fn sampleTMaj(
        self: *const Medium,
        ray: Ray,
        t_max: Float,
        u: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
        ctx: anytype,
        comptime cb: fn (@TypeOf(ctx), Vec3, MediumProperties, SampledSpectrum, SampledSpectrum) bool,
    ) SampledSpectrum {
        return sampleTMajGeneric(self, ray, t_max, u, rng, swl, ctx, cb);
    }

    pub fn trRatio(
        self: *const Medium,
        ray: Ray,
        t_max: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
    ) SampledSpectrum {
        return mediumTrRatio(self, ray, t_max, rng, swl);
    }

    pub fn ratioTrackAchromaticAcc(
        self: *const Medium,
        ray: Ray,
        t_max: Float,
        rng: *PbrtRNG,
        acc_d_cache: ?*NanoVdbAccessor,
        io_Tr: *SampledSpectrum,
        io_r_l: ?*const SampledSpectrum,
        io_r_u: ?*SampledSpectrum,
    ) bool {
        return switch (self.*) {
            .nanovdb => |*n| n.ratioTrackAchromaticAcc(ray, t_max, rng, acc_d_cache, io_Tr, io_r_l, io_r_u),
            else => false,
        };
    }

    pub fn ratioTrackAchromatic(
        self: *const Medium,
        ray: Ray,
        t_max: Float,
        rng: *PbrtRNG,
        io_Tr: *SampledSpectrum,
        io_r_l: ?*const SampledSpectrum,
        io_r_u: ?*SampledSpectrum,
    ) bool {
        return self.ratioTrackAchromaticAcc(ray, t_max, rng, null, io_Tr, io_r_l, io_r_u);
    }

    pub fn deltaTrackAchromaticAcc(
        self: *const Medium,
        ray: Ray,
        t_max: Float,
        u_init: Float,
        rng: *PbrtRNG,
        acc_d_cache: ?*NanoVdbAccessor,
        acc_t_cache: ?*NanoVdbAccessor,
        bb_cache: ?*BlackbodyCache,
        swl: ?*const SampledWavelengths,
        allow_emit: bool,
        beta: SampledSpectrum,
        inv_ru_avg: Float,
        io_L: ?*SampledSpectrum,
    ) DeltaTrackOut {
        return switch (self.*) {
            .nanovdb => |*n| n.deltaTrackAchromaticAcc(
                ray,
                t_max,
                u_init,
                rng,
                acc_d_cache,
                acc_t_cache,
                bb_cache,
                swl,
                allow_emit,
                beta,
                inv_ru_avg,
                io_L,
            ),
            else => .{ .status = .not_eligible },
        };
    }

    pub fn deltaTrackAchromatic(
        self: *const Medium,
        ray: Ray,
        t_max: Float,
        u_init: Float,
        rng: *PbrtRNG,
        swl: ?*const SampledWavelengths,
        allow_emit: bool,
        beta: SampledSpectrum,
        inv_ru_avg: Float,
        io_L: ?*SampledSpectrum,
    ) DeltaTrackOut {
        return switch (self.*) {
            .nanovdb => |*n| n.deltaTrackAchromatic(ray, t_max, u_init, rng, swl, allow_emit, beta, inv_ru_avg, io_L),
            else => .{ .status = .not_eligible },
        };
    }
};

// ============================================================================
// 7. Generic SampleT_maj (#535 Safe) & Ratio-Tracking Transmittance
// ============================================================================

pub inline fn safeExpNegTau(dt_in: Float, sigma: SampledSpectrum) SampledSpectrum {
    if (!(dt_in > 0.0)) return spec.specSplat(1.0);
    const dt = if (m.cfIsinf(dt_in)) types.float_max else dt_in;
    // #535 guard: avoid 0 * Inf = NaN and NaN propagation
    const arg = SampledSpectrum{
        if (sigma[0] > 0.0) (-dt * sigma[0]) else 0.0,
        if (sigma[1] > 0.0) (-dt * sigma[1]) else 0.0,
        if (sigma[2] > 0.0) (-dt * sigma[2]) else 0.0,
        if (sigma[3] > 0.0) (-dt * sigma[3]) else 0.0,
    };
    return vm.fastExp4(arg);
}

inline fn specAllFinite(s: SampledSpectrum) bool {
    return m.cfIsfinite(s[0]) and m.cfIsfinite(s[1]) and m.cfIsfinite(s[2]) and m.cfIsfinite(s[3]);
}

inline fn specIsValidRadiance(s: SampledSpectrum) bool {
    return specAllFinite(s) and !spec.specHasNan(s);
}

/// Generic Ratio/Delta Tracking Majorant Loop with #535 NaN/zero guards.
/// Callback returns true to continue marching along the ray, false to terminate early.
pub fn sampleTMaj(
    med: *const Medium,
    ray_in: Ray,
    t_max_in: Float,
    u_in: Float,
    rng: *PbrtRNG,
    swl: *const SampledWavelengths,
    ctx: anytype,
    comptime cb: fn (@TypeOf(ctx), Vec3, MediumProperties, SampledSpectrum, SampledSpectrum) bool,
) SampledSpectrum {
    return sampleTMajGeneric(med, ray_in, t_max_in, u_in, rng, swl, ctx, cb);
}

fn sampleTMajGeneric(
    med: *const Medium,
    ray_in: Ray,
    t_max_in: Float,
    u_in: Float,
    rng: *PbrtRNG,
    swl: *const SampledWavelengths,
    ctx: anytype,
    comptime cb: fn (@TypeOf(ctx), Vec3, MediumProperties, SampledSpectrum, SampledSpectrum) bool,
) SampledSpectrum {
    // SampleT_maj's rounded collision position seeds the direct-light RNG.
    const d = ray_in.d;
    const dir_len = m.cfSqrt(m.cfFma(d.z, d.z, m.cfFma(d.x, d.x, d.y * d.y)));
    if (!(dir_len > 0.0) or !m.cfIsfinite(dir_len) or !(t_max_in > 0.0))
        return spec.specSplat(1.0);

    var t_max = if (m.cfIsinf(t_max_in)) types.inf else (t_max_in * dir_len);
    var ray = ray_in;
    ray.d = d.div(dir_len);

    // Hoist medium-space ray, base spectra, and NanoVDB ReadAccessors ONCE per ray
    const is_nvdb = (med.* == .nanovdb);
    var acc_d: NanoVdbAccessor = undefined;
    var acc_t: NanoVdbAccessor = undefined;
    var has_acc_d = false;
    var has_acc_t = false;
    var bb_cache = BlackbodyCache{};
    var sa_base = spec.specZero();
    var ss_base = spec.specZero();
    var iter: RayMajorantIterator = undefined;

    if (is_nvdb) {
        const nv = &med.nanovdb;
        const ray_m = nv.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit_t = boundsIntersectT(nv.bounds, ray_m.o, ray_m.d, t_max) orelse
            return spec.specSplat(1.0);
        if (nv.is_achromatic) {
            sa_base = spec.specSplat(nv.sigma_a_achrom * nv.sigma_scale);
            ss_base = spec.specSplat(nv.sigma_s_achrom * nv.sigma_scale);
        } else {
            const sc = spec.specSplat(nv.sigma_scale);
            sa_base = nv.sigma_a.sampleTabulated(swl) * sc;
            ss_base = nv.sigma_s.sampleTabulated(swl) * sc;
        }
        iter = RayMajorantIterator.initDda(ray_m, hit_t.t0, hit_t.t1, &nv.majorant_grid, sa_base + ss_base);
        if (nv.nvdb_density) |dg| {
            acc_d = dg.initAccessor();
            has_acc_d = true;
        }
        if (nv.nvdb_temperature) |tg| {
            if (nv.le_scale > 0.0) {
                acc_t = tg.initAccessor();
                has_acc_t = true;
            }
        }
    } else {
        iter = med.sampleRay(ray, t_max, swl);
    }

    var u = u_in;
    var T_maj = spec.specSplat(1.0);
    while (iter.next()) |seg| {
        // #535 guard: zero, negative, or NaN hero majorant skips exponential sampling.
        // Zero-length segments with positive majorant still consume one RNG draw
        // matching pbrt-v4 SampleT_maj.
        if (!(seg.sigma_maj[0] > 0.0)) {
            T_maj *= safeExpNegTau(seg.t_max - seg.t_min, seg.sigma_maj);
            continue;
        }

        var t_min = seg.t_min;
        while (true) {
            // Like SampleT_maj, consume the next variate even when the
            // sampled distance rounds back to t_min. Never inflate dt.
            const t = t_min + sampling.sampleExponential(u, seg.sigma_maj[0]);
            u = rng.nextFloat();

            if (t < seg.t_max) {
                T_maj *= safeExpNegTau(t - t_min, seg.sigma_maj);
                // The next shadow seed hashes this point, including the rounded
                // addition to the nonzero origin after a scattering event.
                const p = Vec3.init(
                    m.cfFma(t, ray.d.x, ray.o.x),
                    m.cfFma(t, ray.d.y, ray.o.y),
                    m.cfFma(t, ray.d.z, ray.o.z),
                );
                var mp: MediumProperties = undefined;
                if (is_nvdb) {
                    const nv = &med.nanovdb;
                    mp = .{ .g = nv.g };
                    const pm = nv.render_from_medium.applyInvPoint(p);
                    const pw = [3]f32{ @floatCast(pm.x), @floatCast(pm.y), @floatCast(pm.z) };
                    if (has_acc_d) {
                        const pi = nv.nvdb_density.?.worldToIndex(pw);
                        const dv: Float = @floatCast(acc_d.sampleIndexFast(pi[0], pi[1], pi[2]));
                        if (dv > 0.0) {
                            const vd = spec.specSplat(dv);
                            mp.sigma_a = sa_base * vd;
                            mp.sigma_s = ss_base * vd;
                        }
                    }
                    if (has_acc_t) {
                        const ti = nv.nvdb_temperature.?.worldToIndex(pw);
                        var temp: Float = @floatCast(acc_t.sampleIndexFast(ti[0], ti[1], ti[2]));
                        temp = (temp - nv.temperature_offset) * nv.temperature_scale;
                        if (temp > 100.0) {
                            mp.Le = spec.specSplat(nv.le_scale) * spec.blackbodyCached(temp, true, swl, &bb_cache);
                        }
                    }
                } else {
                    mp = med.samplePoint(p, swl);
                }
                if (!cb(ctx, p, mp, seg.sigma_maj, T_maj))
                    return spec.specSplat(1.0);
                T_maj = spec.specSplat(1.0);
                t_min = t;
            } else {
                T_maj *= safeExpNegTau(seg.t_max - t_min, seg.sigma_maj);
                break;
            }
        }
    }
    return T_maj;
}

const RatioTrackCtx = struct {
    Tr: SampledSpectrum,
    inv_w: SampledSpectrum,
    rng: *PbrtRNG,
};

fn ratioTrackCb(
    st: *RatioTrackCtx,
    p: Vec3,
    mp: MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    _ = p;
    // #535 guard: NaN-safe <= 0 check + direct fdiv without reciprocal overflow
    const pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > 0.0) or m.cfIsinf(pdf)) {
        st.Tr = spec.specZero();
        return false;
    }

    const sigma_n = spec.specClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
    const vpdf = spec.specSplat(pdf);
    st.Tr = (st.Tr * T_maj * sigma_n) / vpdf;
    st.inv_w = (st.inv_w * T_maj * sigma_maj) / vpdf;

    // Russian roulette matching pbrt-v4
    const w_avg = spec.specAvg(st.inv_w);
    if (!(w_avg > 0.0) or spec.specIsZero(st.Tr) or spec.specHasNan(st.Tr) or spec.specHasNan(st.inv_w)) {
        st.Tr = spec.specZero();
        return false;
    }
    const est = st.Tr / spec.specSplat(w_avg);
    if (spec.specMaxComp(est) < 0.05) {
        const q: Float = 0.75;
        if (st.rng.nextFloat() < q) {
            st.Tr = spec.specZero();
            return false;
        }
        st.Tr = st.Tr / spec.specSplat(1.0 - q);
    }
    return true;
}

/// #535-safe ratio-tracking transmittance estimator over [0, t_max] (with Russian roulette).
pub fn mediumTrRatio(
    med: *const Medium,
    ray: Ray,
    t_max: Float,
    rng: *PbrtRNG,
    swl: *const SampledWavelengths,
) SampledSpectrum {
    var st = RatioTrackCtx{
        .Tr = spec.specSplat(1.0),
        .inv_w = spec.specSplat(1.0),
        .rng = rng,
    };
    const u_init = rng.nextFloat();
    const T_rem = sampleTMaj(med, ray, t_max, u_init, rng, swl, &st, ratioTrackCb);
    if (!(T_rem[0] > 0.0)) {
        st.Tr = spec.specZero();
    } else {
        const vt0 = spec.specSplat(T_rem[0]);
        st.Tr = (st.Tr * T_rem) / vt0;
        st.inv_w = (st.inv_w * T_rem) / vt0;
    }
    const w_avg = spec.specAvg(st.inv_w);
    if (!(w_avg > 0.0) or spec.specHasNan(st.Tr))
        return spec.specZero();
    return st.Tr / spec.specSplat(w_avg);
}

// ============================================================================
// 8. Fused Achromatic NanoVDB Ratio-Tracking & Delta-Tracking Fast Paths
// ============================================================================

const NvdbDDA = struct {
    t0: Float = 0.0,
    t1: Float = 0.0,
    vox: [3]i32 = @splat(0),
    step: [3]i32 = @splat(0),
    lim: [3]i32 = @splat(0),
    next_t: [3]Float = @splat(0.0),
    delta_t: [3]Float = @splat(0.0),
    origin: [3]Float = @splat(0.0),
    direction: [3]Float = @splat(0.0),
    stride: [3]isize = @splat(0),
    index: isize = 0,
};

/// The NanoVDB constructor always builds a 64^3 majorant (also for the
/// temperature union). Preserve the scalar FMA boundaries and XYZ tie order.
noinline fn nvdbDdaInit(
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    dda: *NvdbDDA,
    emit_o: ?*Vec3,
    emit_d: ?*Vec3,
) bool {
    const o = Transform.matApplyPoint(&tr.medium_from_render, ray.o);
    const d = Transform.matApplyVec(&tr.medium_from_render, ray.d);
    const hit_t = boundsIntersectT(tr.bounds, o, d, ray.t_max) orelse return false;
    dda.t0 = hit_t.t0;
    dda.t1 = hit_t.t1;
    if (emit_o) |eo| {
        eo.* = o;
        emit_d.?.* = d;
    }

    const lo = tr.bounds.pmin;
    const inv = tr.inv_diag;
    const inv_diag = Float4{ inv.x, inv.y, inv.z, 0.0 };
    const go = Float4{ o.x - lo.x, o.y - lo.y, o.z - lo.z, 0.0 } * inv_diag;
    const gd = Float4{ d.x, d.y, d.z, 0.0 } * inv_diag;
    const gi = @mulAdd(Float4, @splat(dda.t0), gd, go);
    const gv = @floor(gi * @as(Float4, @splat(64.0)));
    const gv_safe = @select(
        Float,
        gv == gv,
        @min(@max(gv, @as(Float4, @splat(0.0))), @as(Float4, @splat(63.0))),
        @as(Float4, @splat(0.0)),
    );
    const vox_v: i32x4 = @intFromFloat(gv_safe);
    const positive = gd > @as(Float4, @splat(0.0));
    const zero = gd == @as(Float4, @splat(0.0));
    const recip_den = @select(Float, zero, @as(Float4, @splat(1.0)), gd);
    const reciprocal = @as(Float4, @splat(1.0)) / recip_den;
    const add_one = @select(i32, positive, @as(i32x4, @splat(1)), @as(i32x4, @splat(0)));
    const edge: Float4 = @as(Float4, @floatFromInt(vox_v + add_one)) * @as(Float4, @splat(1.0 / 64.0));
    const next_v = @mulAdd(Float4, edge - gi, reciprocal, @splat(dda.t0));
    const delta_v = @abs(reciprocal) * @as(Float4, @splat(1.0 / 64.0));

    inline for (0..3) |a| {
        const va = vox_v[a];
        const za = zero[a];
        const pa = positive[a];
        dda.vox[a] = va;
        dda.step[a] = if (za) 0 else if (pa) 1 else -1;
        dda.lim[a] = if (pa) 64 else -1;
        dda.next_t[a] = if (za) types.inf else next_v[a];
        dda.delta_t[a] = if (za) types.inf else delta_v[a];
        const shift: u5 = @intCast(6 * a);
        dda.stride[a] = @as(isize, dda.step[a]) * (@as(isize, 1) << shift);
    }
    dda.index = @as(isize, dda.vox[0]) + 64 * @as(isize, dda.vox[1]) + 4096 * @as(isize, dda.vox[2]);

    const dg = tr.density.?;
    const orig_f32 = dg.worldToIndex(.{ @floatCast(o.x), @floatCast(o.y), @floatCast(o.z) });
    const dir_f32 = dg.worldToIndexDir(.{ @floatCast(d.x), @floatCast(d.y), @floatCast(d.z) });
    dda.origin = .{ @floatCast(orig_f32[0]), @floatCast(orig_f32[1]), @floatCast(orig_f32[2]) };
    dda.direction = .{ @floatCast(dir_f32[0]), @floatCast(dir_f32[1]), @floatCast(dir_f32[2]) };
    return true;
}

inline fn nvdbAdvance(it: *NvdbDDA, exit_out: *Float) bool {
    const t = &it.next_t;
    const axis: usize = if (t[0] < t[1]) (if (t[0] < t[2]) 0 else 2) else (if (t[1] < t[2]) 1 else 2);
    const nt = t[axis];
    exit_out.* = types.fmin(it.t1, nt);
    it.vox[axis] += it.step[axis];
    it.index += it.stride[axis];
    it.next_t[axis] += it.delta_t[axis];
    return nt >= it.t1 or it.vox[axis] == it.lim[axis];
}

pub noinline fn nvdbRatio(
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    rng: *PbrtRNG,
    acc_d: *NanoVdbAccessor,
    io_Tr: *SampledSpectrum,
    io_r_l: ?*const SampledSpectrum,
    io_r_u: ?*SampledSpectrum,
) void {
    const st_sc = tr.st_ratio;
    if (!(st_sc > 0.0) or !m.cfIsfinite(st_sc) or !(ray.t_max > 0.0)) return;
    const tr0_max = spec.specMaxComp(io_Tr.*);
    if (!(tr0_max > 0.0) or spec.specHasNan(io_Tr.*)) {
        io_Tr.* = spec.specZero();
        return;
    }
    const has_mis = (io_r_l != null and io_r_u != null);
    const rl0_avg: Float = if (has_mis) spec.specAvg(io_r_l.?.*) else 1.0;
    const ru0_avg: Float = if (has_mis) spec.specAvg(io_r_u.?.*) else 0.0;
    if (has_mis and (spec.specHasNan(io_r_l.?.*) or spec.specHasNan(io_r_u.?.*))) {
        io_Tr.* = spec.specZero();
        return;
    }

    var dda = NvdbDDA{};
    if (!nvdbDdaInit(tr, ray, &dda, null, null)) return;
    var cur_tmin = dda.t0;
    var tr_scale: Float = 1.0;
    var ru_scale: Float = 1.0;
    var rr_safe = (rl0_avg + ru0_avg > 0.0) and (tr0_max >= 0.05 * (rl0_avg + ru0_avg));
    var u = rng.nextFloat();

    while (cur_tmin < dda.t1) {
        const maj_d = tr.voxels[@intCast(dda.index)];
        var t_exit: Float = 0.0;
        const stop = nvdbAdvance(&dda, &t_exit);

        if (maj_d > 0.0 and cur_tmin < t_exit) {
            const maj = maj_d * st_sc;
            if (maj > 0.0 and m.cfIsfinite(maj)) {
                @branchHint(.likely);
                const inv_maj_d = 1.0 / maj_d;
                var t_cur = cur_tmin;
                while (true) {
                    const t_next = t_cur + sampling.sampleExponential(u, maj);
                    u = rng.nextFloat();
                    if (!(t_next < t_exit)) break;

                    const ix = m.cfFma(t_next, dda.direction[0], dda.origin[0]);
                    const iy = m.cfFma(t_next, dda.direction[1], dda.origin[1]);
                    const iz = m.cfFma(t_next, dda.direction[2], dda.origin[2]);
                    const d_val: Float = @floatCast(acc_d.sampleIndexFast(@floatCast(ix), @floatCast(iy), @floatCast(iz)));
                    if (d_val <= 0.0 and rr_safe) {
                        @branchHint(.likely);
                        t_cur = t_next;
                        continue;
                    }
                    if (d_val > 0.0) {
                        const sn_d = maj_d - d_val;
                        if (!(sn_d > 0.0)) {
                            io_Tr.* = spec.specZero();
                            if (has_mis) io_r_u.?.* = spec.specZero();
                            return;
                        }
                        const ratio = sn_d * inv_maj_d;
                        tr_scale *= ratio;
                        ru_scale *= ratio;
                    }

                    const avg_w = rl0_avg + ru0_avg * ru_scale;
                    if (!(avg_w > 0.0) or !(tr_scale > 0.0) or !m.cfIsfinite(tr_scale)) {
                        @branchHint(.unlikely);
                        io_Tr.* = spec.specZero();
                        if (has_mis) io_r_u.?.* = spec.specZero();
                        return;
                    }
                    if (tr0_max * tr_scale < 0.05 * avg_w) {
                        @branchHint(.unlikely);
                        if (rng.nextFloat() < 0.75) {
                            io_Tr.* = spec.specZero();
                            if (has_mis) io_r_u.?.* = spec.specZero();
                            return;
                        }
                        tr_scale *= 4.0;
                        rr_safe = (tr0_max * tr_scale >= 0.05 * avg_w);
                    } else {
                        rr_safe = true;
                    }
                    t_cur = t_next;
                }
            }
        }

        if (stop) break;
        cur_tmin = t_exit;
    }

    io_Tr.* = io_Tr.* * spec.specSplat(tr_scale);
    if (has_mis)
        io_r_u.?.* = io_r_u.?.* * spec.specSplat(ru_scale);
}

/// Instantiate the same event loop with no temperature state in the ordinary
/// kernel (with_emit == false). The next distance variate is consumed even on a cell exit.
inline fn nvdbDeltaImpl(
    comptime with_emit: bool,
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    u_in: Float,
    rng: *PbrtRNG,
    acc_d: *NanoVdbAccessor,
    hit: *TrackingHit,
    emit: if (with_emit) *const NanoVdbMedium else void,
    acc_t: if (with_emit) *NanoVdbAccessor else void,
    bb_cache: if (with_emit) *BlackbodyCache else void,
    swl: if (with_emit) *const SampledWavelengths else void,
    beta: if (with_emit) SampledSpectrum else void,
    emit_base: if (with_emit) Float else void,
    io_L: if (with_emit) *SampledSpectrum else void,
) DeltaTrackStatus {
    hit.rl_scale = 1.0;
    const st_sc = tr.st_delta;
    if (!(st_sc > 0.0) or !m.cfIsfinite(st_sc)) return .unscattered;

    var o = Vec3.zero();
    var d = Vec3.zero();
    var dda = NvdbDDA{};
    if (!nvdbDdaInit(tr, ray, &dda, if (with_emit) &o else null, if (with_emit) &d else null))
        return .unscattered;

    var o_tidx: [3]Float = @splat(0.0);
    var d_tidx: [3]Float = @splat(0.0);
    if (comptime with_emit) {
        const tg = emit.nvdb_temperature.?;
        const oi = tg.worldToIndex(.{ @floatCast(o.x), @floatCast(o.y), @floatCast(o.z) });
        const di = tg.worldToIndexDir(.{ @floatCast(d.x), @floatCast(d.y), @floatCast(d.z) });
        o_tidx = .{ @floatCast(oi[0]), @floatCast(oi[1]), @floatCast(oi[2]) };
        d_tidx = .{ @floatCast(di[0]), @floatCast(di[1]), @floatCast(di[2]) };
    }

    const p_abs_fac = tr.p_abs;
    const p_sca_fac = tr.p_sca;
    var cur_tmin = dda.t0;
    var rl_scale: Float = 1.0;
    var u = u_in;

    while (cur_tmin < dda.t1) {
        const maj_d = tr.voxels[@intCast(dda.index)];
        var t_exit: Float = 0.0;
        const stop = nvdbAdvance(&dda, &t_exit);

        if (maj_d > 0.0 and cur_tmin < t_exit) {
            const maj = maj_d * st_sc;
            if (maj > 0.0 and m.cfIsfinite(maj)) {
                @branchHint(.likely);
                const inv_maj_d = 1.0 / maj_d;
                var t_cur = cur_tmin;
                while (true) {
                    const t_next = t_cur + sampling.sampleExponential(u, maj);
                    u = rng.nextFloat();
                    if (!(t_next < t_exit)) break;

                    const ix = m.cfFma(t_next, dda.direction[0], dda.origin[0]);
                    const iy = m.cfFma(t_next, dda.direction[1], dda.origin[1]);
                    const iz = m.cfFma(t_next, dda.direction[2], dda.origin[2]);
                    const d_val: Float = @floatCast(acc_d.sampleIndexFast(@floatCast(ix), @floatCast(iy), @floatCast(iz)));
                    if (d_val <= 0.0) {
                        // Pure null-scatter in empty sub-region: sigma_n == sigma_maj -> rl unchanged
                        t_cur = t_next;
                        continue;
                    }

                    const u_ev = rng.nextFloat();
                    const d_norm = d_val * inv_maj_d;
                    const p_abs = p_abs_fac * d_norm;
                    const p_sca = p_sca_fac * d_norm;

                    if (comptime with_emit) {
                        if (p_abs > 0.0) {
                            const tx = m.cfFma(t_next, d_tidx[0], o_tidx[0]);
                            const ty = m.cfFma(t_next, d_tidx[1], o_tidx[1]);
                            const tz = m.cfFma(t_next, d_tidx[2], o_tidx[2]);
                            var temp: Float = @floatCast(acc_t.sampleIndexFast(@floatCast(tx), @floatCast(ty), @floatCast(tz)));
                            temp = (temp - emit.temperature_offset) * emit.temperature_scale;
                            if (temp > 100.0) {
                                const bb = spec.blackbodyCached(temp, true, swl, bb_cache);
                                io_L.* = io_L.* + beta * bb * spec.specSplat(p_abs * emit_base);
                            }
                        }
                    }

                    const sn_d = maj_d - d_val;
                    const p_as = p_abs + p_sca;
                    if (sn_d > 0.0 and p_as <= 1.0) {
                        @branchHint(.likely);
                        if (u_ev < p_abs) return .absorbed;
                        if (u_ev < p_as) {
                            if (!(p_sca > 0.0)) return .absorbed;
                            hit.t = t_next * ray.inv_length;
                            hit.rl_scale = rl_scale;
                            return .scattered;
                        }
                        // Null scatter (sn_d > 0 guaranteed)
                        rl_scale *= maj_d / sn_d;
                        if (!m.cfIsfinite(rl_scale)) return .absorbed;
                        t_cur = t_next;
                    } else {
                        // d >= maj_d (sn_d <= 0) or FP overshoot p_as > 1: p_null == 0, normalize over {abs, sca}
                        const up = u_ev * p_as;
                        if (up < p_abs or !(p_sca > 0.0)) return .absorbed;
                        hit.t = t_next * ray.inv_length;
                        hit.rl_scale = rl_scale;
                        return .scattered;
                    }
                }
            }
        }

        if (stop) break;
        cur_tmin = t_exit;
    }

    hit.rl_scale = rl_scale;
    return .unscattered;
}

pub noinline fn nvdbDelta(
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    u: Float,
    rng: *PbrtRNG,
    acc: *NanoVdbAccessor,
    hit: *TrackingHit,
) DeltaTrackStatus {
    return nvdbDeltaImpl(false, tr, ray, u, rng, acc, hit, {}, {}, {}, {}, {}, {}, {});
}

// ============================================================================
// 9. MediumStore (Indexed Scene Medium Container)
// ============================================================================

pub const MediumStore = struct {
    items: std.ArrayList(Medium) = .empty,

    pub fn init() MediumStore {
        return .{ .items = .empty };
    }

    pub fn deinit(self: *MediumStore, allocator: std.mem.Allocator) void {
        for (self.items.items) |*med| {
            med.deinit(allocator);
        }
        self.items.deinit(allocator);
        self.* = .{};
    }

    pub fn add(self: *MediumStore, allocator: std.mem.Allocator, med: Medium) !i32 {
        const id: i32 = @intCast(self.items.items.len);
        try self.items.append(allocator, med);
        return id;
    }

    pub inline fn get(self: *MediumStore, id: i32) ?*Medium {
        if (id < 0) return null;
        const idx: usize = @intCast(id);
        if (idx >= self.items.items.len) return null;
        return &self.items.items[idx];
    }

    pub inline fn getConst(self: *const MediumStore, id: i32) ?*const Medium {
        if (id < 0) return null;
        const idx: usize = @intCast(id);
        if (idx >= self.items.items.len) return null;
        return &self.items.items[idx];
    }

    pub inline fn len(self: *const MediumStore) usize {
        return self.items.items.len;
    }
};

// ============================================================================
// 10. Unit Tests
// ============================================================================

fn buildSyntheticNvdb(
    allocator: std.mem.Allocator,
    grid_name: []const u8,
    fill_val: Float,
    linear_ramp: bool,
) !NanoVdbGrid {
    const NVDB_MAGIC: u64 = 0x304244566f6e614e; // "NanoVDB0"
    const root_off: usize = 672 + 64;
    const upper_off: usize = root_off + 64 + 32;
    const lower_off: usize = upper_off + 270400;
    const leaf_off: usize = lower_off + 33856;
    const total_sz: usize = leaf_off + 2144;

    const raw = try allocator.alloc(u8, total_sz);
    defer allocator.free(raw);
    @memset(raw, 0);

    std.mem.writeInt(u64, raw[0..8], NVDB_MAGIC, .little);
    std.mem.writeInt(u32, raw[16..20], @as(u32, 32) << 21, .little);
    std.mem.writeInt(u32, raw[20..24], 4, .little); // HasMinMax
    @memcpy(raw[40 .. 40 + grid_name.len], grid_name);

    // Identity world->index transform (world [0,7]^3 == index [0,7]^3)
    std.mem.writeInt(u32, raw[332 + 0 * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    std.mem.writeInt(u32, raw[332 + 4 * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    std.mem.writeInt(u32, raw[332 + 8 * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    for (0..3) |c| {
        std.mem.writeInt(u64, raw[560 + c * 8 ..][0..8], @bitCast(@as(f64, 0.0)), .little);
        std.mem.writeInt(u64, raw[584 + c * 8 ..][0..8], @bitCast(@as(f64, 7.0)), .little);
    }
    std.mem.writeInt(u32, raw[636..640], @backingInt(nanovdb.NvdbGridType.float), .little);
    std.mem.writeInt(u64, raw[696..704], 64, .little);

    var max_v: f32 = @floatCast(fill_val);
    if (linear_ramp) max_v = @floatCast(fill_val * 2.0);
    for (0..3) |c| {
        std.mem.writeInt(i32, raw[root_off + c * 4 ..][0..4], 0, .little);
        std.mem.writeInt(i32, raw[root_off + 12 + c * 4 ..][0..4], 7, .little);
    }
    std.mem.writeInt(u32, raw[root_off + 24 ..][0..4], 1, .little);
    std.mem.writeInt(u32, raw[root_off + 28 ..][0..4], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, raw[root_off + 32 ..][0..4], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, raw[root_off + 36 ..][0..4], @bitCast(max_v), .little);

    const tile_off = root_off + 64;
    std.mem.writeInt(u64, raw[tile_off..][0..8], 0, .little);
    std.mem.writeInt(i64, raw[tile_off + 8 ..][0..8], @intCast(upper_off - root_off), .little);

    std.mem.writeInt(u64, raw[upper_off + 4128 ..][0..8], 1, .little);
    std.mem.writeInt(i64, raw[upper_off + 8256 ..][0..8], @intCast(lower_off - upper_off), .little);

    std.mem.writeInt(u64, raw[lower_off + 544 ..][0..8], 1, .little);
    std.mem.writeInt(i64, raw[lower_off + 1088 ..][0..8], @intCast(leaf_off - lower_off), .little);

    raw[leaf_off + 15] = 2; // has minmax
    std.mem.writeInt(u32, raw[leaf_off + 84 ..][0..4], @bitCast(max_v), .little);
    for (0..8) |x| {
        for (0..8) |y| {
            for (0..8) |z| {
                const vidx = (x << 6) | (y << 3) | z;
                const val: f32 = if (linear_ramp)
                    @as(f32, @floatCast(fill_val)) * (0.25 + 1.75 * (@as(f32, @floatFromInt(x)) / 7.0))
                else
                    @floatCast(fill_val);
                std.mem.writeInt(u32, raw[leaf_off + 96 + vidx * 4 ..][0..4], @bitCast(val), .little);
            }
        }
    }

    return NanoVdbGrid.loadMem(allocator, raw, grid_name);
}

test "HGPhaseFunction normalization, symmetry, and sampling consistency" {
    const t = std.testing;
    const gs = [_]Float{ -0.75, -0.25, 0.0, 0.4, 0.85 };
    const wo = Vec3.init(0.3, -0.5, 0.8).norm();

    for (gs) |g| {
        const pf = HGPhaseFunction.init(g);
        // Numerical integration over sphere via uniform cosine/phi grid -> integral should equal 1.0
        const n_cos: usize = 256;
        const n_phi: usize = 64;
        var integral: f64 = 0.0;
        const d_cos: f64 = 2.0 / @as(f64, @floatFromInt(n_cos));
        const d_phi: f64 = (2.0 * types.pi_d) / @as(f64, @floatFromInt(n_phi));
        for (0..n_cos) |ci| {
            const cos_t: Float = @floatCast(-1.0 + (@as(f64, @floatFromInt(ci)) + 0.5) * d_cos);
            const sin_t = m.cfSafeSqrt(1.0 - cos_t * cos_t);
            for (0..n_phi) |pi_idx| {
                const phi: Float = @floatCast((@as(f64, @floatFromInt(pi_idx)) + 0.5) * d_phi);
                const wi = vm.sphericalDirection(sin_t, cos_t, phi);
                integral += @as(f64, @floatCast(pf.p(wo, wi))) * d_cos * d_phi;
            }
        }
        try t.expectApproxEqAbs(@as(f64, 1.0), integral, 5e-3);

        // Sample consistency: p == pdf == pf.pdf(wo, wi), unit length wi, mean cos(theta) ~= -g
        var rng = PbrtRNG.init(42, 1337);
        var mean_cos: f64 = 0.0;
        const n_samples: usize = 20000;
        for (0..n_samples) |_| {
            const u = Vec2.init(rng.nextFloat(), rng.nextFloat());
            const smp = pf.sampleP(wo, u);
            try t.expectApproxEqAbs(smp.p, smp.pdf, 1e-6);
            try t.expectApproxEqAbs(@as(Float, 1.0), smp.wi.len(), 1e-4);
            try t.expectApproxEqRel(smp.pdf, pf.pdf(wo, smp.wi), 1e-3);
            mean_cos += @as(f64, @floatCast(Vec3.dot(wo, smp.wi)));
        }
        mean_cos /= @as(f64, @floatFromInt(n_samples));
        // Note: in pbrt-v4 HG convention, Dot(wo, wi) = -cos(scatter_angle), so E[Dot(wo, wi)] = -g
        try t.expectApproxEqAbs(@as(f64, @floatCast(-g)), mean_cos, 0.03);
    }
}

test "SpecParam all kinds, scaled, tabulated, photometric, XYZ & scattering presets" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.37);

    // Constant & achromatic
    const c = SpecParam.constant(2.5);
    try t.expectEqual(@as(Float, 2.5), c.eval(550.0));
    try t.expectEqual(@as(Float, 2.5), c.maxValue());
    try t.expectEqual(@as(?Float, 2.5), c.isAchromatic());

    // Scaled
    const cs_scaled = SpecParam.scaled(c, 0.4);
    try t.expectApproxEqAbs(@as(Float, 1.0), cs_scaled.eval(550.0), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.0), cs_scaled.isAchromatic().?, 1e-6);

    // RGB Unbounded & Albedo & Illuminant
    const srgb = spec.getColorSpace(.srgb);
    const rgb_u = SpecParam.rgbUnbounded(srgb, Vec3.init(0.8, 0.4, 0.2));
    const su = rgb_u.sample(&swl);
    try t.expect(su[0] > 0.0 and rgb_u.maxValue() > 0.0);
    try t.expect(rgb_u.isAchromatic() == null);

    const rgb_a = SpecParam.rgbAlbedo(srgb, Vec3.init(0.5, 0.5, 0.5));
    try t.expectApproxEqAbs(@as(Float, 0.5), rgb_a.eval(550.0), 1e-4);

    const rgb_i = SpecParam.rgbIlluminant(srgb, Vec3.init(1.0, 1.0, 1.0));
    try t.expect(rgb_i.toPhotometric() > 50.0);
    const xyz_i = rgb_i.toXyz();
    try t.expect(xyz_i.x > 0.0 and xyz_i.y > 0.0 and xyz_i.z > 0.0);

    // Blackbody
    const bb = SpecParam.blackbody(4500.0);
    try t.expect(bb.eval(600.0) > 0.0 and bb.eval(600.0) <= 1.0 + 1e-4);

    // Named
    const d65 = SpecParam.namedStr("stdillum-D65");
    try t.expect(d65.eval(550.0) > 0.5);
    try t.expectApproxEqRel(spec.cie_y_integral, d65.toPhotometric(), 1e-2);

    // PiecewiseLinear owned & achromatic detection
    const pairs = [_]Float{ 400.0, 1.25, 550.0, 1.25, 700.0, 1.25 };
    var pw = try SpecParam.piecewiseOwned(alloc, &pairs);
    defer pw.deinit(alloc);
    try t.expectEqual(@as(?Float, 1.25), pw.isAchromatic());
    const pw_tab = pw.sampleTabulated(&swl);
    try t.expectApproxEqAbs(@as(Float, 1.25), pw_tab[0], 1e-6);

    // Dense owned
    var dense_buf: [spec.n_cie_samples]Float = @splat(0.75);
    var dn = try SpecParam.denseOwned(alloc, &dense_buf);
    defer dn.deinit(alloc);
    try t.expectEqual(@as(?Float, 0.75), dn.isAchromatic());
    try t.expectApproxEqAbs(@as(Float, 0.75), dn.eval(500.0), 1e-6);

    // Scattering presets
    const milk = getScatteringPreset("Wholemilk") orelse return error.TestUnexpectedResult;
    try t.expect(milk.sigma_s.maxValue() > milk.sigma_a.maxValue());
    try t.expect(getScatteringPreset("NonExistentPreset") == null);

    // MediumInterface
    const mi_same = MediumInterface.uniform(3);
    try t.expect(!mi_same.isTransition());
    const mi_diff = MediumInterface.init(1, 2);
    try t.expect(mi_diff.isTransition());
}

test "SampleT_maj second collision uses the CPU ray rounding before hashing" {
    var med = Medium.initHomogeneous(SpecParam.constant(0.1), SpecParam.constant(0.15), 1.0, SpecParam.constant(0), 0, 0);
    defer med.deinit(std.testing.allocator);
    const swl = spec.sampleVisibleWavelengths(0.5);
    var rng = PbrtRNG.init(7, 99);
    const ray = Ray.init(Vec3.init(-0.4865855, -0.61537629, 1.5193783), Vec3.init(-0.89092582, -0.24332856, -0.38346118), 0, 0);
    const Capture = struct {
        fn record(out: *?Vec3, p: Vec3, _: MediumProperties, _: SampledSpectrum, _: SampledSpectrum) bool {
            out.* = p;
            return false;
        }
    };
    var hit: ?Vec3 = null;
    _ = sampleTMaj(&med, ray, types.inf, 0.61387312, &rng, &swl, &hit, Capture.record);
    const p = hit orelse return error.TestUnexpectedResult;
    // Exact CPU coordinates for the FP32 shadow-ray seed; FP64 has different inputs.
    const expected = Vec3.init(-3.87776756, -1.54157162, 0.059788108);
    if (Float == f32) {
        try std.testing.expectEqual(expected, p);
    } else {
        try std.testing.expectApproxEqAbs(expected.x, p.x, 1e-6);
        try std.testing.expectApproxEqAbs(expected.y, p.y, 1e-6);
        try std.testing.expectApproxEqAbs(expected.z, p.z, 1e-6);
    }
}

test "HomogeneousMedium majorant, transmittance & #535 zero/Inf/NaN guards" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.5);

    var med = Medium.initHomogeneous(
        SpecParam.constant(0.3),
        SpecParam.constant(0.7),
        2.0, // sigma_t = 2.0
        SpecParam.constant(0.5),
        1.5,
        0.4,
    );
    defer med.deinit(alloc);

    try t.expect(med.isEmissive());
    const mp = med.samplePoint(Vec3.init(1, 2, 3), &swl);
    try t.expectApproxEqAbs(@as(Float, 0.6), mp.sigma_a[0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.4), mp.sigma_s[0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.75), mp.Le[0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.4), mp.g, 1e-6);

    // Majorant iterator returns single segment [0, t_max] with sigma_t = 2.0
    const ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0.0, 0);
    var it = med.sampleRay(ray, 3.0, &swl);
    const seg = it.next() orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(Float, 0.0), seg.t_min);
    try t.expectEqual(@as(Float, 3.0), seg.t_max);
    try t.expectApproxEqAbs(@as(Float, 2.0), seg.sigma_maj[0], 1e-6);
    try t.expect(it.next() == null);

    // Ratio tracking on homogeneous medium with exact majorant:
    // Every event inside [0, t_max] has sigma_n = 0 -> Tr = 0; unscattered probability is exp(-sigma_t * t_max).
    var rng = PbrtRNG.init(7, 99);
    const dist: Float = 0.5;
    const expected_tr = m.cfExp(-2.0 * dist);
    var sum_tr: f64 = 0.0;
    const n_trials: usize = 8000;
    for (0..n_trials) |_| {
        const tr = med.trRatio(ray, dist, &rng, &swl);
        try t.expect(!spec.specHasNan(tr));
        sum_tr += @as(f64, @floatCast(tr[0]));
    }
    try t.expectApproxEqAbs(@as(f64, @floatCast(expected_tr)), sum_tr / @as(f64, @floatFromInt(n_trials)), 0.025);

    // #535 guard: zero extinction over infinite ray must yield Tr = 1.0 (never 0 * Inf = NaN!)
    var vac = Medium.initHomogeneous(SpecParam.constant(0.0), SpecParam.constant(0.0), 1.0, SpecParam.constant(0.0), 0.0, 0.0);
    defer vac.deinit(alloc);
    const tr_vac = vac.trRatio(ray, types.inf, &rng, &swl);
    try t.expect(!spec.specHasNan(tr_vac));
    try t.expectApproxEqAbs(@as(Float, 1.0), tr_vac[0], 1e-6);
}

test "UniformGridMedium DDA traversal, trilinear lookup, blackbody emission & sampleTMaj" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.25);

    // 4x4x4 grid over [0, 2]^3 with constant interior density = 0.5 and temperature = 3000K
    const n = 4;
    var dens: [n * n * n]Float = @splat(0.5);
    var temp: [n * n * n]Float = @splat(3000.0);

    var med = try Medium.initUniformGrid(alloc, .{
        .bounds = Bounds3.init(Vec3.zero(), Vec3.init(2.0, 2.0, 2.0)),
        .sigma_a = SpecParam.constant(0.4),
        .sigma_s = SpecParam.constant(0.6),
        .sigma_scale = 1.0,
        .g = 0.25,
        .nx = n,
        .ny = n,
        .nz = n,
        .density = &dens,
        .temperature = &temp,
        .temperature_offset = 0.0,
        .temperature_scale = 1.0,
        .le_scale = 2.0,
        .maj_res = 4,
    });
    defer med.deinit(alloc);

    try t.expect(med.isEmissive());
    const mp = med.samplePoint(Vec3.init(1.0, 1.0, 1.0), &swl);
    try t.expectApproxEqAbs(@as(Float, 0.2), mp.sigma_a[0], 1e-5);
    try t.expectApproxEqAbs(@as(Float, 0.3), mp.sigma_s[0], 1e-5);
    try t.expect(spec.specAnyNonzero(mp.Le));

    // DDA ray marching through [0, 2] along +X at y=1, z=1 should traverse 4 macro-cells seamlessly
    const ray = Ray.init(Vec3.init(-1.0, 1.0, 1.0), Vec3.init(1.0, 0.0, 0.0), 0.0, 0);
    var iter = med.sampleRay(ray, 10.0, &swl);
    var seg_count: usize = 0;
    var prev_t: Float = 1.0;
    while (iter.next()) |seg| {
        try t.expectApproxEqAbs(prev_t, seg.t_min, 1e-4);
        try t.expect(seg.t_max > seg.t_min);
        try t.expectApproxEqAbs(@as(Float, 0.5), seg.sigma_maj[0], 1e-5);
        prev_t = seg.t_max;
        seg_count += 1;
    }
    try t.expectEqual(@as(usize, 4), seg_count);
    try t.expectApproxEqAbs(@as(Float, 3.0), prev_t, 1e-4);

    // Ratio tracking transmittance through [0, 2] (interior density 0.5, edge taper near boundary)
    var rng = PbrtRNG.init(123, 456);
    var sum_tr: f64 = 0.0;
    const n_trials: usize = 4000;
    for (0..n_trials) |_| {
        const tr = med.trRatio(ray, 10.0, &rng, &swl);
        try t.expect(!spec.specHasNan(tr));
        try t.expect(tr[0] >= 0.0);
        sum_tr += @as(f64, @floatCast(tr[0]));
    }
    const mean_tr = sum_tr / @as(f64, @floatFromInt(n_trials));
    // With 4 voxels over length 2 (voxel width 0.5), linear ramp at both borders makes integral = 0.5 * 1.75 = 0.875 -> exp(-0.875) ~= 0.417
    try t.expectApproxEqAbs(@as(f64, @floatCast(m.cfExp(-0.875))), mean_tr, 0.03);
}

test "RGBGridMedium pre-baked voxel lookup, DDA majorant & transmittance" {
    const t = std.testing;
    const alloc = t.allocator;
    const srgb = spec.getColorSpace(.srgb);
    const swl = spec.sampleVisibleWavelengths(0.42);

    var sa_rgb: [8]Vec3 = @splat(Vec3.init(0.2, 0.1, 0.05));
    var ss_rgb: [8]Vec3 = @splat(Vec3.init(0.3, 0.4, 0.5));
    var le_rgb: [8]Vec3 = @splat(Vec3.init(0.5, 0.25, 0.1));

    var med = try Medium.initRgbGrid(alloc, .{
        .bounds = Bounds3.init(Vec3.zero(), Vec3.init(1.0, 1.0, 1.0)),
        .cs = srgb,
        .nx = 2,
        .ny = 2,
        .nz = 2,
        .sigma_a_rgb = &sa_rgb,
        .sigma_s_rgb = &ss_rgb,
        .sigma_scale = 1.5,
        .le_rgb = &le_rgb,
        .le_scale = 1.0,
        .g = -0.2,
        .maj_res = 2,
    });
    defer med.deinit(alloc);

    try t.expect(med.isEmissive());
    const mp = med.samplePoint(Vec3.init(0.5, 0.5, 0.5), &swl);
    try t.expect(mp.sigma_a[0] > 0.0 and mp.sigma_s[0] > 0.0 and spec.specAnyNonzero(mp.Le));
    try t.expectApproxEqAbs(@as(Float, -0.2), mp.g, 1e-6);

    const ray = Ray.init(Vec3.init(-0.5, 0.5, 0.5), Vec3.init(1.0, 0.0, 0.0), 0.0, 0);
    var iter = med.sampleRay(ray, 5.0, &swl);
    const first_seg = iter.next() orelse return error.TestUnexpectedResult;
    try t.expect(first_seg.sigma_maj[0] >= mp.sigma_a[0] + mp.sigma_s[0] - 1e-4);

    var rng = PbrtRNG.init(5, 19);
    const tr = med.trRatio(ray, 5.0, &rng, &swl);
    try t.expect(!spec.specHasNan(tr));
    try t.expect(tr[0] >= 0.0 and tr[0] <= 1.0 + 1e-4);
}

test "NanoVdbMedium: majorant, generic sampleTMaj, fused achromatic ratio & delta tracking (cloud + emissive)" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.31);

    // 1) Non-emissive cloud with spatially varying density (linear ramp 0.25..2.0 across x in [0,7])
    const dg = try buildSyntheticNvdb(alloc, "density", 0.5, true);
    var store = MediumStore.init();
    defer store.deinit(alloc);

    const mid = try store.add(alloc, try Medium.initNanoVdbOwned(alloc, dg, null, .{
        .sigma_a = SpecParam.constant(0.1),
        .sigma_s = SpecParam.constant(0.9),
        .sigma_scale = 0.25,
        .g = 0.6,
    }));
    const med = store.getConst(mid) orelse return error.TestUnexpectedResult;
    const nv = &med.nanovdb;
    try t.expect(nv.tracking.density != null); // eligible for fused achromatic fast path!
    try t.expect(!med.isEmissive());

    // Ray through interior [1, 6] along +X at y=3.5, z=3.5
    const ray = Ray.init(Vec3.init(1.0, 3.5, 3.5), Vec3.init(1.0, 0.0, 0.0), 0.0, mid);
    const seg_len: Float = 5.0;

    // Compare generic ratio tracking vs fused achromatic ratioTrackAchromatic mean transmittance!
    var rng_gen = PbrtRNG.init(101, 202);
    var rng_fast = PbrtRNG.init(303, 404);
    var acc_d = nv.nvdb_density.?.initAccessor();

    var sum_gen: f64 = 0.0;
    var sum_fast: f64 = 0.0;
    const n_trials: usize = 6000;
    for (0..n_trials) |_| {
        const tr_g = med.trRatio(ray, seg_len, &rng_gen, &swl);
        try t.expect(!spec.specHasNan(tr_g));
        sum_gen += @as(f64, @floatCast(tr_g[0]));

        var tr_f = spec.specSplat(1.0);
        const handled = nv.ratioTrackAchromaticAcc(ray, seg_len, &rng_fast, &acc_d, &tr_f, null, null);
        try t.expect(handled);
        try t.expect(!spec.specHasNan(tr_f));
        sum_fast += @as(f64, @floatCast(tr_f[0]));
    }
    const mean_gen = sum_gen / @as(f64, @floatFromInt(n_trials));
    const mean_fast = sum_fast / @as(f64, @floatFromInt(n_trials));
    // Analytical optical depth along x in [1, 6]:
    // density(x) = 0.5 * (0.25 + 1.75 * x / 7) = 0.125 + 0.125 * x, integral from 1..6 = 0.125*5 + 0.125*(35/2) = 2.8125
    // sigma_t = 0.25 * (0.1 + 0.9) = 0.25 -> tau = 0.25 * 2.8125 = 0.703125 -> exp(-tau) ~= 0.495035
    const exact_tr: f64 = @floatCast(m.cfExp(-0.703125));
    try t.expectApproxEqAbs(exact_tr, mean_gen, 0.025);
    try t.expectApproxEqAbs(exact_tr, mean_fast, 0.025);
    try t.expectApproxEqAbs(mean_gen, mean_fast, 0.025);

    // Fused deltaTrackAchromatic: verify unscattered fraction matches exp(-tau) and scattered hits stay in (0, seg_len)
    var rng_delta = PbrtRNG.init(777, 888);
    var n_unscattered: usize = 0;
    var n_scattered: usize = 0;
    var n_absorbed: usize = 0;
    for (0..n_trials) |_| {
        const u_init = rng_delta.nextFloat();
        const res = nv.deltaTrackAchromaticAcc(
            ray,
            seg_len,
            u_init,
            &rng_delta,
            &acc_d,
            null,
            null,
            null,
            false,
            spec.specSplat(1.0),
            1.0,
            null,
        );
        switch (res.status) {
            .unscattered => {
                n_unscattered += 1;
                try t.expect(res.rl_scale >= 1.0 - 1e-5 and m.cfIsfinite(res.rl_scale));
            },
            .scattered => {
                n_scattered += 1;
                try t.expect(res.t > 0.0 and res.t < seg_len);
                try t.expectApproxEqAbs(@as(Float, 0.6), res.g, 1e-6);
            },
            .absorbed => {
                n_absorbed += 1;
            },
            .not_eligible => return error.TestUnexpectedResult,
        }
    }
    const unscat_frac = @as(f64, @floatFromInt(n_unscattered)) / @as(f64, @floatFromInt(n_trials));
    try t.expectApproxEqAbs(exact_tr, unscat_frac, 0.025);
    try t.expect(n_scattered > n_absorbed); // albedo = 0.9 -> ~9x more scattering than absorption!

    // ISS-75: d == maj_d == 49.0 (49 * (1/49) == 1 - 1 ULP in f32) with pure scattering (sigma_a == 0)
    // and u_ev == OneMinusEpsilon must NEVER phantom-absorb via null-scatter!
    const dg49 = try buildSyntheticNvdb(alloc, "density", 49.0, false);
    const id49 = try store.add(alloc, try Medium.initNanoVdbOwned(alloc, dg49, null, .{
        .sigma_a = SpecParam.constant(0.0),
        .sigma_s = SpecParam.constant(1.0),
        .sigma_scale = 1.0,
        .g = 0.0,
    }));
    const nv49 = &store.getConst(id49).?.nanovdb;
    var acc49 = nv49.nvdb_density.?.initAccessor();
    var rng49 = PbrtRNG.init(0, 0xadf2bdec1e6a2b31);
    const res49 = nv49.deltaTrackAchromaticAcc(
        Ray.init(Vec3.init(1.5, 3.5, 3.5), Vec3.init(1.0, 0.0, 0.0), 0.0, 0.0),
        5.0,
        0.5,
        &rng49,
        &acc49,
        null,
        null,
        null,
        false,
        spec.specSplat(1.0),
        1.0,
        null,
    );
    try t.expectEqual(DeltaTrackStatus.scattered, res49.status);

    // 2) Emissive NanoVDB (density + temperature blackbody) + sampleTMajShadow + sampleTMajVolpath
    const dg2 = try buildSyntheticNvdb(alloc, "density", 0.5, false);
    const tg2 = try buildSyntheticNvdb(alloc, "temperature", 2500.0, false);
    const em_id = try store.add(alloc, try Medium.initNanoVdbOwned(alloc, dg2, tg2, .{
        .sigma_a = SpecParam.constant(0.4),
        .sigma_s = SpecParam.constant(0.6),
        .sigma_scale = 0.5,
        .g = 0.1,
        .le_scale = 3.0,
        .temperature_offset = 0.0,
        .temperature_scale = 1.0,
    }));
    const em_nv = &store.getConst(em_id).?.nanovdb;
    try t.expect(em_nv.isEmissive());

    var acc_d2 = em_nv.nvdb_density.?.initAccessor();
    var acc_t2 = em_nv.nvdb_temperature.?.initAccessor();
    var bb_cache = BlackbodyCache{};
    var emit_L_fast = spec.specZero();
    var emit_L_vp = spec.specZero();
    var rng_em1 = PbrtRNG.init(51, 62);
    var rng_em2 = PbrtRNG.init(73, 84);
    for (0..1000) |_| {
        _ = em_nv.deltaTrackAchromaticAcc(
            ray,
            seg_len,
            rng_em1.nextFloat(),
            &rng_em1,
            &acc_d2,
            &acc_t2,
            &bb_cache,
            &swl,
            true,
            spec.specSplat(1.0),
            1.0,
            &emit_L_fast,
        );
        var beta = spec.specSplat(1.0);
        var r_u = spec.specSplat(1.0);
        var r_l = spec.specSplat(1.0);
        _ = em_nv.sampleTMajVolpath(
            ray,
            seg_len,
            rng_em2.nextFloat(),
            &rng_em2,
            &swl,
            &acc_d2,
            &acc_t2,
            0,
            5,
            &emit_L_vp,
            &beta,
            &r_u,
            &r_l,
        );
    }
    try t.expect(spec.specAnyNonzero(emit_L_fast) and !spec.specHasNan(emit_L_fast));
    try t.expect(spec.specAnyNonzero(emit_L_vp) and !spec.specHasNan(emit_L_vp));

    // Shadow callback-free NanoVDB loop sanity
    var sh_T = spec.specSplat(1.0);
    var sh_rl = spec.specSplat(1.0);
    var sh_ru = spec.specSplat(1.0);
    const sh_Trem = em_nv.sampleTMajShadow(ray, seg_len, rng_em2.nextFloat(), &rng_em2, &swl, &acc_d2, &sh_T, &sh_rl, &sh_ru);
    try t.expect(!spec.specHasNan(sh_Trem) and !spec.specHasNan(sh_T));
}

test "DDAMajorantIterator negative/axis-aligned directions & boundsIntersectT edge cases" {
    const t = std.testing;
    const alloc = t.allocator;
    const b = Bounds3.init(Vec3.init(0.0, 0.0, 0.0), Vec3.init(4.0, 4.0, 4.0));

    // NaN origin/dir, zero dir, negative t_max, miss -> null
    try t.expect(boundsIntersectT(b, Vec3.init(types.nan, 0, 0), Vec3.init(1, 0, 0), 10.0) == null);
    try t.expect(boundsIntersectT(b, Vec3.init(1, 1, 1), Vec3.zero(), 10.0) == null);
    try t.expect(boundsIntersectT(b, Vec3.init(1, 1, 1), Vec3.init(1, 0, 0), -1.0) == null);
    try t.expect(boundsIntersectT(b, Vec3.init(10, 10, 10), Vec3.init(1, 0, 0), 10.0) == null);

    // Negative direction ray through 4x4x4 MajorantGrid with varying values along X
    var mg = try MajorantGrid.init(alloc, b, 4, 4, 4);
    defer mg.deinit(alloc);
    var z: i32 = 0;
    while (z < 4) : (z += 1) {
        var y: i32 = 0;
        while (y < 4) : (y += 1) {
            var x: i32 = 0;
            while (x < 4) : (x += 1) {
                mg.set(x, y, z, @as(Float, @floatFromInt(x + 1)));
            }
        }
    }

    const neg_ray = Ray.init(Vec3.init(5.0, 2.5, 2.5), Vec3.init(-1.0, 0.0, 0.0), 0.0, 0);
    const hit_t = boundsIntersectT(b, neg_ray.o, neg_ray.d, 20.0) orelse return error.TestUnexpectedResult;
    try t.expectApproxEqAbs(@as(Float, 1.0), hit_t.t0, 1e-4);
    try t.expectApproxEqAbs(@as(Float, 5.0), hit_t.t1, 1e-4);

    var it = DDAMajorantIterator.init(neg_ray, hit_t.t0, hit_t.t1, &mg, spec.specSplat(1.0));
    var expected_val: Float = 4.0;
    var count: usize = 0;
    while (it.next()) |seg| {
        try t.expectApproxEqAbs(expected_val, seg.sigma_maj[0], 1e-5);
        expected_val -= 1.0;
        count += 1;
    }
    try t.expectEqual(@as(usize, 4), count);
    try t.expect(it.terminated);
}

test "NanoVdbMedium transformed, chromatic fallback & expanded union bounds + UniformGrid le_scale_grid" {
    const t = std.testing;
    const alloc = t.allocator;
    const srgb = spec.getColorSpace(.srgb);
    const swl = spec.sampleVisibleWavelengths(0.45);

    // 1) Transformed achromatic NanoVDB (translated by (10, -5, 2))
    const dg_t = try buildSyntheticNvdb(alloc, "density", 0.5, false);
    const xform = Transform.translate(Vec3.init(10.0, -5.0, 2.0));
    var med_t = try Medium.initNanoVdbOwned(alloc, dg_t, null, .{
        .render_from_medium = xform,
        .sigma_a = SpecParam.constant(0.2),
        .sigma_s = SpecParam.constant(0.8),
        .sigma_scale = 0.5,
        .g = 0.3,
    });
    defer med_t.deinit(alloc);

    const mp_t = med_t.samplePoint(Vec3.init(13.5, -1.5, 5.5), &swl);
    try t.expectApproxEqAbs(@as(Float, 0.05), mp_t.sigma_a[0], 1e-5);
    try t.expectApproxEqAbs(@as(Float, 0.20), mp_t.sigma_s[0], 1e-5);

    const ray_t = Ray.init(Vec3.init(11.0, -1.5, 5.5), Vec3.init(1.0, 0.0, 0.0), 0.0, 0);
    var rng = PbrtRNG.init(999, 111);
    var tr_fast = spec.specSplat(1.0);
    try t.expect(med_t.ratioTrackAchromatic(ray_t, 4.0, &rng, &tr_fast, null, null));
    try t.expect(!spec.specHasNan(tr_fast) and tr_fast[0] >= 0.0);

    // 2) Chromatic NanoVDB must NOT claim achromatic fast path (returns false / .not_eligible)
    const dg_c = try buildSyntheticNvdb(alloc, "density", 0.5, false);
    var med_c = try Medium.initNanoVdbOwned(alloc, dg_c, null, .{
        .sigma_a = SpecParam.rgbUnbounded(srgb, Vec3.init(0.8, 0.2, 0.1)),
        .sigma_s = SpecParam.rgbUnbounded(srgb, Vec3.init(0.1, 0.5, 0.9)),
        .sigma_scale = 0.4,
        .g = 0.0,
    });
    defer med_c.deinit(alloc);
    try t.expect(med_c.nanovdb.tracking.density == null);
    var tr_c = spec.specSplat(1.0);
    try t.expect(!med_c.ratioTrackAchromatic(Ray.init(Vec3.init(1, 3.5, 3.5), Vec3.init(1, 0, 0), 0, 0), 4.0, &rng, &tr_c, null, null));
    const dt_c = med_c.deltaTrackAchromatic(Ray.init(Vec3.init(1, 3.5, 3.5), Vec3.init(1, 0, 0), 0, 0), 4.0, 0.5, &rng, &swl, false, spec.specSplat(1.0), 1.0, null);
    try t.expectEqual(DeltaTrackStatus.not_eligible, dt_c.status);
    const tr_c_gen = med_c.trRatio(Ray.init(Vec3.init(1, 3.5, 3.5), Vec3.init(1, 0, 0), 0, 0), 4.0, &rng, &swl);
    try t.expect(!spec.specHasNan(tr_c_gen));

    // 3) Expanded union bounds on NanoVdbMedium (temperature grid shifted in world space)
    const dg_u = try buildSyntheticNvdb(alloc, "density", 0.5, false);
    var tg_u = try buildSyntheticNvdb(alloc, "temperature", 2000.0, false);
    tg_u.wmin = .{ -2.0, -2.0, -2.0 };
    tg_u.wmax = .{ 9.0, 9.0, 9.0 };
    var med_u = try Medium.initNanoVdbOwned(alloc, dg_u, tg_u, .{
        .sigma_a = SpecParam.constant(0.3),
        .sigma_s = SpecParam.constant(0.7),
        .sigma_scale = 0.5,
        .le_scale = 1.0,
    });
    defer med_u.deinit(alloc);
    try t.expectApproxEqAbs(@as(Float, -2.0), med_u.nanovdb.bounds.pmin.x, 1e-5);
    try t.expectApproxEqAbs(@as(Float, 9.0), med_u.nanovdb.bounds.pmax.x, 1e-5);
    // Center macro-cell must conservatively bound density = 0.5
    try t.expect(med_u.nanovdb.majorant_grid.lookup(32, 32, 32) >= 0.5 - 1e-5);

    // 4) UniformGridMedium with le_scale_grid + constant Le
    const dens8: [8]Float = @splat(0.5);
    const lesc8: [8]Float = @splat(0.25);
    var ug_le = try Medium.initUniformGrid(alloc, .{
        .bounds = Bounds3.init(Vec3.zero(), Vec3.init(2, 2, 2)),
        .sigma_a = SpecParam.constant(0.2),
        .sigma_s = SpecParam.constant(0.3),
        .nx = 2,
        .ny = 2,
        .nz = 2,
        .density = &dens8,
        .Le = SpecParam.constant(4.0),
        .le_scale_grid = &lesc8,
        .le_nx = 2,
        .le_ny = 2,
        .le_nz = 2,
        .le_scale = 2.0,
        .maj_res = 2,
    });
    defer ug_le.deinit(alloc);
    try t.expect(ug_le.isEmissive());
    const mp_le = ug_le.samplePoint(Vec3.init(1, 1, 1), &swl);
    // Le = (le_scale_grid=0.25 * le_scale=2.0) * (Le=4.0) = 2.0
    try t.expectApproxEqAbs(@as(Float, 2.0), mp_le.Le[0], 1e-5);
}
