// zig/src/geo/media.zig — Participating Media (Homogeneous, UniformGrid, NanoVDB, RGBGrid, Cloud),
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
const texture = @import("../core/texture.zig");
const sampling = @import("../core/sampling.zig");
const spec_data = @import("../data/spectrum_data.zig");
const nanovdb = @import("../codec/nanovdb.zig");

const Float = types.Float;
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
            .piecewise_linear => spec.piecewiseLinearEval(self.pairs, lambda_nm),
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
                spec.piecewiseLinearEval(self.pairs, swl.lambda[0]),
                spec.piecewiseLinearEval(self.pairs, swl.lambda[1]),
                spec.piecewiseLinearEval(self.pairs, swl.lambda[2]),
                spec.piecewiseLinearEval(self.pairs, swl.lambda[3]),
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
        // Match SpectrumToPhotometric's ordered Float inner product.
        const cs = if (self.kind == .rgb_illuminant) self.resolveCs() else null;
        var sum: Float = 0;
        for (0..spec.n_cie_samples) |k| {
            const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
            const v = if (cs) |space| spec.namedSpectrumEval(space.illuminant_id, lam) else self.eval(lam);
            sum += v * spec_data.spec_CIE_Y[k];
        }
        return if (cs != null) sum * self.scale else sum;
    }

    pub fn toXyz(self: *const SpecParam) Vec3 {
        // Match SpectrumToXYZ's sequential inner products and final division.
        var sx: Float = 0;
        var sy: Float = 0;
        var sz: Float = 0;
        for (0..spec.n_cie_samples) |k| {
            const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
            const v = self.eval(lam);
            sx += v * spec_data.spec_CIE_X[k];
            sy += v * spec_data.spec_CIE_Y[k];
            sz += v * spec_data.spec_CIE_Z[k];
        }
        return Vec3.init(sx / spec.cie_y_integral, sy / spec.cie_y_integral, sz / spec.cie_y_integral);
    }

    pub fn isAchromatic(self: *const SpecParam) ?Float {
        if (!m.cfIsfinite(self.scale) or self.scale < 0.0) return null;
        if (self.kind == .constant) {
            return if (self.scale != 1.0) self.val * self.scale else self.val;
        }
        var v_first: Float = 0.0;
        if (self.kind == .piecewise_linear and self.pairs.len >= 2 and (self.pairs.len & 1) == 0) {
            v_first = self.pairs[1];
            // An otherwise flat curve can still be zero on part of the visible range.
            if (v_first != 0 and (self.pairs[0] > spec.lambda_min or self.pairs[self.pairs.len - 2] < spec.lambda_max))
                return null;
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
    return mediumBoundsIntersect(b, ro, rd, ray_tmax, false);
}

fn mediumBoundsIntersect(b: Bounds3, ro: Vec3, rd: Vec3, ray_tmax: Float, closed: bool) ?RayBoundsT {
    if (!m.cfIsfinite(ro.x) or !m.cfIsfinite(ro.y) or !m.cfIsfinite(ro.z) or
        !m.cfIsfinite(rd.x) or !m.cfIsfinite(rd.y) or !m.cfIsfinite(rd.z) or
        !(ray_tmax >= 0.0) or
        !(b.pmin.x <= b.pmax.x and b.pmin.y <= b.pmax.y and b.pmin.z <= b.pmax.z) or
        (!closed and rd.x == 0.0 and rd.y == 0.0 and rd.z == 0.0))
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
        // A nonzero subnormal direction may overflow its reciprocal.
        var t_near = if (m.cfIsinf(inv_d)) (p0[a] - o[a]) / d[a] else (p0[a] - o[a]) * inv_d;
        var t_far = if (m.cfIsinf(inv_d)) (p1[a] - o[a]) / d[a] else (p1[a] - o[a]) * inv_d;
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
    if ((!closed and !(t0 < t1)) or !m.cfIsfinite(t0)) return null;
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
        if (self.called or !(self.t_min <= self.t_max)) return null;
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
            go.x + t_min * gd.x,
            go.y + t_min * gd.y,
            go.z + t_min * gd.z,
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
    const sx = p.x * @as(Float, @floatFromInt(nx)) - 0.5;
    const sy = p.y * @as(Float, @floatFromInt(ny)) - 0.5;
    const sz = p.z * @as(Float, @floatFromInt(nz)) - 0.5;
    const fx = m.cfFloor(sx);
    const fy = m.cfFloor(sy);
    const fz = m.cfFloor(sz);
    if (!m.cfIsfinite(fx) or !m.cfIsfinite(fy) or !m.cfIsfinite(fz))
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

inline fn gridRgbAt(vals: []const BakedRGBVoxel, nx: i32, ny: i32, nz: i32, x: i32, y: i32, z: i32, swl: *const SampledWavelengths, illuminant: ?SampledSpectrum) SampledSpectrum {
    if (vals.len == 0 or x < 0 or x >= nx or y < 0 or y >= ny or z < 0 or z >= nz)
        return spec.specZero();
    const idx = (@as(usize, @intCast(z)) * @as(usize, @intCast(ny)) + @as(usize, @intCast(y))) *
        @as(usize, @intCast(nx)) + @as(usize, @intCast(x));
    const v = bakedVoxelSample(&vals[idx], swl);
    return if (illuminant) |il| v * il else v;
}

fn gridRgbLookup(vals: []const BakedRGBVoxel, nx: i32, ny: i32, nz: i32, p: Vec3, swl: *const SampledWavelengths, illuminant: ?SampledSpectrum) SampledSpectrum {
    if (vals.len == 0 or nx <= 0 or ny <= 0 or nz <= 0)
        return spec.specZero();
    const sx = p.x * @as(Float, @floatFromInt(nx)) - 0.5;
    const sy = p.y * @as(Float, @floatFromInt(ny)) - 0.5;
    const sz = p.z * @as(Float, @floatFromInt(nz)) - 0.5;
    const fx = m.cfFloor(sx);
    const fy = m.cfFloor(sy);
    const fz = m.cfFloor(sz);
    if (!m.cfIsfinite(fx) or !m.cfIsfinite(fy) or !m.cfIsfinite(fz))
        return spec.specZero();
    const dx = sx - fx;
    const dy = sy - fy;
    const dz = sz - fz;
    const ix: i32 = @intFromFloat(types.fclamp(fx, -2.0, @as(Float, @floatFromInt(nx)) + 1.0));
    const iy: i32 = @intFromFloat(types.fclamp(fy, -2.0, @as(Float, @floatFromInt(ny)) + 1.0));
    const iz: i32 = @intFromFloat(types.fclamp(fz, -2.0, @as(Float, @floatFromInt(nz)) + 1.0));

    const d00 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy, iz, swl, illuminant), gridRgbAt(vals, nx, ny, nz, ix + 1, iy, iz, swl, illuminant));
    const d10 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy + 1, iz, swl, illuminant), gridRgbAt(vals, nx, ny, nz, ix + 1, iy + 1, iz, swl, illuminant));
    const d01 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy, iz + 1, swl, illuminant), gridRgbAt(vals, nx, ny, nz, ix + 1, iy, iz + 1, swl, illuminant));
    const d11 = spec.specLerp(dx, gridRgbAt(vals, nx, ny, nz, ix, iy + 1, iz + 1, swl, illuminant), gridRgbAt(vals, nx, ny, nz, ix + 1, iy + 1, iz + 1, swl, illuminant));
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
    cloud,
};

pub const MediumProperties = struct {
    sigma_a: SampledSpectrum = spec.specZero(),
    sigma_s: SampledSpectrum = spec.specZero(),
    Le: SampledSpectrum = spec.specZero(),
    g: Float = 0.0,
};

/// Normalize the event before applying it to the path. The intermediate
/// product with the path can underflow even for a unit ratio.
pub inline fn mediumWeight(T: SampledSpectrum, sigma: SampledSpectrum, pdf: Float) SampledSpectrum {
    return (T * sigma) / spec.specSplat(pdf);
}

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

/// A cloud uses a single constant majorant inside its transformed bounds.
pub const CloudMedium = struct {
    render_from_medium: Transform = Transform.identity(),
    bounds: Bounds3 = Bounds3.init(Vec3.zero(), Vec3.splat(1)),
    sigma_a: SpecParam = SpecParam.constant(1),
    sigma_s: SpecParam = SpecParam.constant(1),
    g: Float = 0,
    density: Float = 1,
    wispiness: Float = 1,
    frequency: Float = 5,

    pub fn deinit(self: *CloudMedium, allocator: std.mem.Allocator) void {
        self.sigma_a.deinit(allocator);
        self.sigma_s.deinit(allocator);
        self.* = .{};
    }

    fn densityAt(self: *const CloudMedium, p: Vec3) Float {
        var pp = p.scale(self.frequency);
        if (self.wispiness > 0) {
            var weight: Float = @as(f32, 0.05) * self.wispiness;
            var frequency: Float = 10;
            for (0..2) |_| {
                pp = pp.add(texture.dnoise3(pp.scale(frequency)).scale(weight));
                weight *= 0.5;
                frequency *= @as(f32, 1.99);
            }
        }
        var d: Float = 0;
        var weight: Float = 0.5;
        var frequency: Float = 1;
        for (0..5) |_| {
            d += weight * texture.noise3(pp.scale(frequency));
            weight *= 0.5;
            frequency *= @as(f32, 1.99);
        }
        // Altitude is the actual medium-space height, not a bounds offset.
        d = types.fclamp((1 - p.y) * 4.5 * self.density * d, 0, 1);
        return types.fclamp(d + 2 * types.fmax(0, 0.5 - p.y), 0, 1);
    }

    pub fn samplePoint(self: *const CloudMedium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        const d = spec.specSplat(self.densityAt(self.render_from_medium.applyInvPoint(p)));
        return .{
            .sigma_a = d * self.sigma_a.sampleTabulated(swl),
            .sigma_s = d * self.sigma_s.sampleTabulated(swl),
            .g = self.g,
        };
    }

    pub fn sampleRay(self: *const CloudMedium, ray: Ray, t_max_in: Float, swl: *const SampledWavelengths) RayMajorantIterator {
        var t_max = t_max_in;
        const ray_m = self.render_from_medium.applyInvRayTMax(ray, &t_max);
        const hit = mediumBoundsIntersect(self.bounds, ray_m.o, ray_m.d, t_max, true) orelse return RayMajorantIterator.empty();
        const sigma_t = self.sigma_a.sampleTabulated(swl) + self.sigma_s.sampleTabulated(swl);
        // A hit exactly at tMax still consumes a draw in SampleT_maj.
        return .{ .homogeneous = .{ .t_min = hit.t0, .t_max = hit.t1, .sigma_maj = sigma_t, .called = false } };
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
                // GridMedium normalizes each voxel before trilinear filtering.
                for (le_scale_grid[0..ncopy], lsrc[0..ncopy]) |*dst, v| dst.* = v * params.le_scale;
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
        const sc = spec.specSplat(self.sigma_scale);
        var out = MediumProperties{
            .sigma_a = self.sigma_a.sampleTabulated(swl) * sc * spec.specSplat(d),
            .sigma_s = self.sigma_s.sampleTabulated(swl) * sc * spec.specSplat(d),
            .Le = spec.specZero(),
            .g = self.g,
        };

        if (self.is_emissive) {
            const scale = if (self.le_scale_grid.len > 0)
                gridFloatLookup(self.le_scale_grid, self.le_nx, self.le_ny, self.le_nz, po)
            else
                gridFloatLookup(&.{self.le_scale}, 1, 1, 1, po);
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

/// Borrow the grid and cache the scaled coefficients. Copying the descriptor
/// is safe when the medium store moves its elements.
pub const NanoVdbTracking = struct {
    density: ?*const NanoVdbGrid = null,
    grid: MajorantGrid = .{},
    medium_from_render: Mat4 = Mat4.identity(),
    sigma_a: Float = 0.0,
    sigma_s: Float = 0.0,
};

pub const TrackingRay = struct {
    o: Vec3 = Vec3.zero(),
    d: Vec3 = Vec3.zero(),
    t_max: Float = 0.0,
    inv_length: Float = 0.0,

    pub inline fn init(r: Ray, t_max: Float) TrackingRay {
        if (!(t_max >= 0)) return .{};
        var d = r.d;
        var len2 = d.lenSq();
        var scale: Float = 1;
        var limit = t_max;
        // Avoid losing the length of a finite direction when squaring it.
        // Divide each component to preserve the rounded collision point.
        if (len2 < types.float_min or m.cfIsinf(len2)) {
            scale = d.abs().maxComp();
            if (!(scale > 0) or !m.cfIsfinite(scale)) return .{};
            d = d.div(scale);
            limit *= scale;
            len2 = d.lenSq();
        }
        if (!(len2 > 0)) return .{};
        const len = m.cfSqrt(len2);
        return .{ .o = r.o, .d = d.div(len), .t_max = limit * len, .inv_length = (1 / len) / scale };
    }
};

pub const TrackingHit = struct {
    t: Float = 0.0,
    rl_scale: Float = 1.0,
    p: Vec3 = Vec3.zero(),
    interactions: i64 = 0,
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
    p: Vec3 = Vec3.zero(),
    interactions: i64 = 0,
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

        var lo = density_grid.wmin;
        var hi = density_grid.wmax;
        if (temperature_grid) |tg| {
            for (0..3) |i| {
                lo[i] = @min(lo[i], tg.wmin[i]);
                hi[i] = @max(hi[i], tg.wmax[i]);
            }
        }
        const u_bounds = Bounds3.init(Vec3.init(lo[0], lo[1], lo[2]), Vec3.init(hi[0], hi[1], hi[2]));
        const RES = 64;
        var majorant_grid = try MajorantGrid.init(allocator, u_bounds, RES, RES, RES);
        errdefer majorant_grid.deinit(allocator);

        // Bound the actual DDA cells, including the trilinear footprint
        // extending into temperature-only cells near the density boundary.
        if (comptime types.float_as_double) {
            const maxima = try allocator.alloc(f32, majorant_grid.voxels.len);
            defer allocator.free(maxima);
            density_grid.buildMajorantInBounds(RES, RES, RES, lo, hi, maxima);
            for (majorant_grid.voxels, maxima) |*v, mx| v.* = mx;
        } else {
            density_grid.buildMajorantInBounds(RES, RES, RES, lo, hi, majorant_grid.voxels);
        }

        var tracking = NanoVdbTracking{};
        const diag = u_bounds.diagonal();
        if (ach.is_achromatic and majorant_grid.voxels.len > 0 and
            diag.x > 0.0 and diag.y > 0.0 and diag.z > 0.0 and
            m.cfIsfinite(diag.x) and m.cfIsfinite(diag.y) and m.cfIsfinite(diag.z))
        {
            const sa_sc = ach.sigma_a * params.sigma_scale;
            const ss_sc = ach.sigma_s * params.sigma_scale;
            tracking = .{
                .density = density_grid,
                .grid = majorant_grid,
                .medium_from_render = params.render_from_medium.m_inv,
                .sigma_a = sa_sc,
                .sigma_s = ss_sc,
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
        const pw = [3]Float{ pm.x, pm.y, pm.z };
        var d: Float = if (self.nvdb_density) |dg| dg.sampleWorld(pw) else 0.0;
        if (d < 0.0) d = 0.0;
        if (d > 0.0) {
            const sc = spec.specSplat(self.sigma_scale);
            out.sigma_a = self.sigma_a.sampleTabulated(swl) * sc * spec.specSplat(d);
            out.sigma_s = self.sigma_s.sampleTabulated(swl) * sc * spec.specSplat(d);
        }
        if (self.nvdb_temperature) |tg| {
            if (self.le_scale > 0.0) {
                var temp: Float = tg.sampleWorld(pw);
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

        const normalized = TrackingRay.init(ray_in, t_max_in);
        if (!(normalized.t_max > 0))
            return spec.specSplat(1.0);

        var t_max = normalized.t_max;
        var ray = ray_in;
        ray.d = normalized.d;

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

                    const p = ray.at(t);
                    const pm = self.render_from_medium.applyInvPoint(p);
                    const pw = [3]Float{ pm.x, pm.y, pm.z };
                    const pi = dg.worldToIndex(pw);
                    const dv: Float = acc_d.sampleIndexFast(pi[0], pi[1], pi[2]);

                    const sigma_n: SampledSpectrum = if (dv > 0.0) blk: {
                        const vd = spec.specSplat(dv);
                        break :blk spec.specClampZero(seg.sigma_maj - (sa_base * vd) - (ss_base * vd));
                    } else spec.specClampZero(seg.sigma_maj);

                    const weight = mediumWeight(T_maj, sigma_n, pdf);
                    T_ray *= weight;
                    r_l *= mediumWeight(T_maj, seg.sigma_maj, pdf);
                    r_u *= weight;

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
                    if (spec.specMaxComp(Tr) < @as(f32, 0.05)) {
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

        const normalized = TrackingRay.init(ray_in, t_max_in);
        if (!(normalized.t_max > 0))
            return .{ .status = .escaped, .T_maj = spec.specSplat(1.0) };

        var t_max = normalized.t_max;
        var ray = ray_in;
        ray.d = normalized.d;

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

                    const p = ray.at(t);
                    const pm = self.render_from_medium.applyInvPoint(p);
                    const pw = [3]Float{ pm.x, pm.y, pm.z };
                    const pi = dg.worldToIndex(pw);
                    const dv: Float = acc_d.sampleIndexFast(pi[0], pi[1], pi[2]);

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
                        var temp: Float = acc_t.?.sampleIndexFast(ti[0], ti[1], ti[2]);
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
                    const weight = mediumWeight(T_maj, sigma_n, pdf);
                    beta *= weight;
                    r_u *= weight;
                    r_l *= mediumWeight(T_maj, seg.sigma_maj, pdf);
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

    /// Achromatic tracking shares the spectral DDA and caches leaf access.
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
        const ru = if (inv_ru_avg > 0) 1.0 / inv_ru_avg else 0.0;
        return self.deltaTrackPath(ray, t_max, u_init, rng, acc_d_cache, acc_t_cache, bb_cache_in, swl, allow_emit, false, beta, spec.specSplat(ru), null, io_L);
    }

    /// Preserve the actual collision point and every spectral MIS update.
    pub fn deltaTrackPath(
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
        wavefront: bool,
        beta: SampledSpectrum,
        r_u: SampledSpectrum,
        io_r_l: ?*SampledSpectrum,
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
        var emission: ?NvdbEmission = null;
        var local_t: NanoVdbAccessor = undefined;
        var local_bb = BlackbodyCache{};
        if (allow_emit and self.is_emissive and self.nvdb_temperature != null and swl != null and io_L != null) {
            const tg = self.nvdb_temperature.?;
            const acc_t = acc_t_cache orelse &local_t;
            if (acc_t_cache == null or acc_t.grid != tg) acc_t.* = tg.initAccessor();
            emission = .{ .med = self, .acc = acc_t, .bb = bb_cache_in orelse &local_bb, .swl = swl.?, .io_L = io_L.? };
        }
        const status = nvdbDeltaImpl(&self.tracking, &seg, u_init, rng, acc_d, &hit, emission, wavefront, beta, r_u, io_r_l);
        return .{
            .status = status,
            .p = hit.p,
            .interactions = hit.interactions,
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
                gridRgbLookup(self.rgb_sigma_a, self.nx, self.ny, self.nz, po, swl, null)
            else
                spec.specSplat(1.0)),
            .sigma_s = sc * (if (self.rgb_sigma_s.len > 0)
                gridRgbLookup(self.rgb_sigma_s, self.nx, self.ny, self.nz, po, swl, null)
            else
                spec.specSplat(1.0)),
            .Le = spec.specZero(),
            .g = self.g,
        };
        if (self.rgb_le.len > 0 and self.le_scale > 0.0) {
            const cs = self.rgb_cs orelse spec.getColorSpace(.srgb);
            const illuminant = spec.illuminantSample(cs, swl);
            out.Le = spec.specSplat(self.le_scale) * gridRgbLookup(self.rgb_le, self.nx, self.ny, self.nz, po, swl, illuminant);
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

/// Polymorphic Participating Medium (tagged union of all 5 medium types).
pub const Medium = union(MediumKind) {
    homogeneous: HomogeneousMedium,
    uniform_grid: UniformGridMedium,
    nanovdb: NanoVdbMedium,
    rgb_grid: RGBGridMedium,
    cloud: CloudMedium,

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

    pub fn initCloud(params: CloudMedium) Medium {
        var cloud = params;
        cloud.sigma_a.bake();
        cloud.sigma_s.bake();
        return .{ .cloud = cloud };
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
            .cloud => |*c| c.deinit(allocator),
        }
    }

    pub inline fn isEmissive(self: *const Medium) bool {
        return switch (self.*) {
            .homogeneous => |*h| h.isEmissive(),
            .uniform_grid => |*u| u.isEmissive(),
            .nanovdb => |*n| n.isEmissive(),
            .rgb_grid => |*r| r.isEmissive(),
            .cloud => false,
        };
    }

    pub fn samplePoint(self: *const Medium, p: Vec3, swl: *const SampledWavelengths) MediumProperties {
        return switch (self.*) {
            .homogeneous => |*h| h.samplePoint(p, swl),
            .uniform_grid => |*u| u.samplePoint(p, swl),
            .nanovdb => |*n| n.samplePoint(p, swl),
            .rgb_grid => |*r| r.samplePoint(p, swl),
            .cloud => |*c| c.samplePoint(p, swl),
        };
    }

    pub fn sampleRay(self: *const Medium, ray: Ray, t_max: Float, swl: *const SampledWavelengths) RayMajorantIterator {
        return switch (self.*) {
            .homogeneous => |*h| .{ .homogeneous = h.sampleRay(ray, t_max, swl) },
            .uniform_grid => |*u| u.sampleRay(ray, t_max, swl),
            .nanovdb => |*n| n.sampleRay(ray, t_max, swl),
            .rgb_grid => |*r| r.sampleRay(ray, t_max, swl),
            .cloud => |*c| c.sampleRay(ray, t_max, swl),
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
    const normalized = TrackingRay.init(ray_in, t_max_in);
    if (!(normalized.t_max > 0)) {
        // A stationary point in a cloud has a closed zero-length interval.
        if (med.* != .cloud or !(t_max_in >= 0) or !m.cfIsfinite(ray_in.d.x) or
            !m.cfIsfinite(ray_in.d.y) or !m.cfIsfinite(ray_in.d.z))
            return spec.specSplat(1.0);
    }

    var t_max = normalized.t_max;
    var ray = ray_in;
    ray.d = normalized.d;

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
                const p = ray.at(t);
                var mp: MediumProperties = undefined;
                if (is_nvdb) {
                    const nv = &med.nanovdb;
                    mp = .{ .g = nv.g };
                    const pm = nv.render_from_medium.applyInvPoint(p);
                    const pw = [3]Float{ pm.x, pm.y, pm.z };
                    if (has_acc_d) {
                        const pi = nv.nvdb_density.?.worldToIndex(pw);
                        const dv: Float = acc_d.sampleIndexFast(pi[0], pi[1], pi[2]);
                        if (dv > 0.0) {
                            const vd = spec.specSplat(dv);
                            mp.sigma_a = sa_base * vd;
                            mp.sigma_s = ss_base * vd;
                        }
                    }
                    if (has_acc_t) {
                        const ti = nv.nvdb_temperature.?.worldToIndex(pw);
                        var temp: Float = acc_t.sampleIndexFast(ti[0], ti[1], ti[2]);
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
    rng: ?*PbrtRNG,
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
    st.Tr *= T_maj * sigma_n / vpdf;
    st.inv_w *= T_maj * sigma_maj / vpdf;

    // An Integrator::Tr connection has one seed and no roulette.
    if (st.rng == null)
        return !spec.specIsZero(st.Tr) and !spec.specIsZero(st.inv_w) and
            specAllFinite(st.Tr) and specAllFinite(st.inv_w);

    // Standalone segment estimator with Russian roulette.
    const w_avg = spec.specAvg(st.inv_w);
    if (!(w_avg > 0.0) or spec.specIsZero(st.Tr) or spec.specHasNan(st.Tr) or spec.specHasNan(st.inv_w)) {
        st.Tr = spec.specZero();
        return false;
    }
    const est = st.Tr / spec.specSplat(w_avg);
    if (spec.specMaxComp(est) < 0.05) {
        const q: Float = 0.75;
        if (st.rng.?.nextFloat() < q) {
            st.Tr = spec.specZero();
            return false;
        }
        st.Tr = st.Tr / spec.specSplat(1.0 - q);
    }
    return true;
}

fn ratioTrackSegment(
    med: *const Medium,
    ray: Ray,
    t_max: Float,
    rng: *PbrtRNG,
    swl: *const SampledWavelengths,
    st: *RatioTrackCtx,
) bool {
    const u_init = rng.nextFloat();
    const tail = sampleTMaj(med, ray, t_max, u_init, rng, swl, st, ratioTrackCb);
    if (!(tail[0] > 0.0)) return false;
    const weight = tail / spec.specSplat(tail[0]);
    st.Tr *= weight;
    st.inv_w *= weight;
    return !spec.specIsZero(st.Tr) and !spec.specIsZero(st.inv_w) and
        specAllFinite(st.Tr) and specAllFinite(st.inv_w);
}

/// Update a BDPT/MLT connection on ray[0,1]. Divide by avg(inv_w) only
/// after the last segment. False means the entire contribution is zero.
pub fn accumulateTr(
    med: *const Medium,
    ray: Ray,
    rng: *PbrtRNG,
    swl: *const SampledWavelengths,
    tr: *SampledSpectrum,
    inv_w: *SampledSpectrum,
) bool {
    var st = RatioTrackCtx{ .Tr = tr.*, .inv_w = inv_w.*, .rng = null };
    if (!ratioTrackSegment(med, ray, 1.0, rng, swl, &st)) return false;
    tr.* = st.Tr;
    inv_w.* = st.inv_w;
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
    if (!ratioTrackSegment(med, ray, t_max, rng, swl, &st)) return spec.specZero();
    const w_avg = spec.specAvg(st.inv_w);
    if (!(w_avg > 0.0))
        return spec.specZero();
    return st.Tr / spec.specSplat(w_avg);
}

// ============================================================================
// 8. Fused Achromatic NanoVDB Ratio-Tracking & Delta-Tracking Fast Paths
// ============================================================================

const NvdbEvent = struct {
    p: Vec3,
    pm: Vec3,
    sa: Float,
    ss: Float,
    tr: Float,
};

/// Both estimators consume a variate for each positive-majorant segment,
/// including zero-length segments at coincident grid boundaries.
const NvdbTrack = struct {
    iter: DDAMajorantIterator,
    u: Float,
    t: Float = 0,
    exit: Float = 0,
    maj: Float = 0,
    tr: Float = 1,

    fn init(data: *const NanoVdbTracking, ray: *const TrackingRay, u: Float) ?NvdbTrack {
        const sigma_t = data.sigma_a + data.sigma_s;
        if (!(ray.t_max > 0) or !(sigma_t > 0) or !m.cfIsfinite(sigma_t)) return null;
        var limit = ray.t_max;
        const xform = Transform{ .m_inv = data.medium_from_render };
        const rm = xform.applyInvRayTMax(Ray.init(ray.o, ray.d, 0, -1), &limit);
        const hit = boundsIntersectT(data.grid.bounds, rm.o, rm.d, limit) orelse return null;
        return .{ .iter = DDAMajorantIterator.init(rm, hit.t0, hit.t1, &data.grid, spec.specSplat(sigma_t)), .u = u };
    }

    inline fn next(it: *NvdbTrack, data: *const NanoVdbTracking, ray: *const TrackingRay, rng: *PbrtRNG, acc: *NanoVdbAccessor) ?NvdbEvent {
        while (true) {
            if (it.maj == 0) {
                const seg = it.iter.next() orelse return null;
                if (!(seg.sigma_maj[0] > 0) or !m.cfIsfinite(seg.sigma_maj[0])) continue;
                it.maj = seg.sigma_maj[0];
                it.t = seg.t_min;
                it.exit = seg.t_max;
            }
            const t = it.t + sampling.sampleExponential(it.u, it.maj);
            it.u = rng.nextFloat();
            if (!(t < it.exit)) {
                it.tr *= vm.fastExp(-(it.exit - it.t) * it.maj);
                it.maj = 0;
                continue;
            }
            const transmission = it.tr * vm.fastExp(-(t - it.t) * it.maj);
            it.tr = 1;
            it.t = t;
            // Transform the sampled world point. Interpolating a transformed
            // ray shifts the stencil as well as the next shadow seed.
            const p = ray.o.add(ray.d.scale(t));
            const pm = Transform.matApplyInvPoint(&data.medium_from_render, p);
            const idx = data.density.?.worldToIndex(.{ pm.x, pm.y, pm.z });
            const density = acc.sampleIndexFast(idx[0], idx[1], idx[2]);
            return .{ .tr = transmission, .p = p, .pm = pm, .sa = data.sigma_a * density, .ss = data.sigma_s * density };
        }
    }
};

pub noinline fn nvdbRatio(
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    rng: *PbrtRNG,
    acc_d: *NanoVdbAccessor,
    io_Tr: *SampledSpectrum,
    io_r_l: ?*const SampledSpectrum,
    io_r_u: ?*SampledSpectrum,
) void {
    var it = NvdbTrack.init(tr, ray, rng.nextFloat()) orelse return;
    const mis = io_r_l != null and io_r_u != null;
    while (it.next(tr, ray, rng, acc_d)) |ev| {
        const pdf = ev.tr * it.maj;
        if (!(pdf > 0.0) or !m.cfIsfinite(pdf)) {
            io_Tr.* = spec.specZero();
            return;
        }
        const ratio = spec.specSplat(ev.tr * @max(0, it.maj - ev.sa - ev.ss) / pdf);
        io_Tr.* *= ratio;
        if (mis) io_r_u.?.* *= ratio;
        const avg: Float = if (mis) spec.specAvg(io_r_l.?.* + io_r_u.?.*) else 1;
        if (!(avg > 0.0) or !m.cfIsfinite(avg) or !specAllFinite(io_Tr.*)) {
            io_Tr.* = spec.specZero();
            return;
        }
        if (spec.specMaxComp(io_Tr.* / spec.specSplat(avg)) < @as(f32, 0.05)) {
            if (rng.nextFloat() < 0.75) {
                io_Tr.* = spec.specZero();
            } else {
                io_Tr.* *= spec.specSplat(4);
            }
        }
        if (spec.specIsZero(io_Tr.*)) return;
    }
    if (it.tr == 0) io_Tr.* = spec.specZero();
}

const NvdbEmission = struct {
    med: *const NanoVdbMedium,
    acc: *NanoVdbAccessor,
    bb: *BlackbodyCache,
    swl: *const SampledWavelengths,
    io_L: *SampledSpectrum,
};

fn nvdbDeltaImpl(
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    u: Float,
    rng: *PbrtRNG,
    acc_d: *NanoVdbAccessor,
    hit: *TrackingHit,
    emission: ?NvdbEmission,
    wavefront: bool,
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    io_r_l: ?*SampledSpectrum,
) DeltaTrackStatus {
    hit.* = .{};
    // Wavefront prefetches the event variate. VolPath draws at the event.
    var mode_u: Float = if (wavefront) rng.nextFloat() else 0;
    var it = NvdbTrack.init(tr, ray, u) orelse return .unscattered;
    while (it.next(tr, ray, rng, acc_d)) |ev| {
        if (spec.specIsZero(beta)) return .absorbed;
        hit.interactions += 1;
        const pdf = it.maj * ev.tr;
        if (emission) |e| {
            if (pdf > 0) {
                const idx = e.med.nvdb_temperature.?.worldToIndex(.{ ev.pm.x, ev.pm.y, ev.pm.z });
                const raw = e.acc.sampleIndexFast(idx[0], idx[1], idx[2]);
                const temp = (raw - e.med.temperature_offset) * e.med.temperature_scale;
                if (temp > 100) {
                    const le = spec.specSplat(e.med.le_scale) * spec.blackbodyCached(temp, true, e.swl, e.bb);
                    const avg = spec.specAvg(r_u * spec.specSplat(it.maj) * spec.specSplat(ev.tr) / spec.specSplat(pdf));
                    if (avg > 0 and m.cfIsfinite(avg)) {
                        const sa = spec.specSplat(ev.sa);
                        const transmission = spec.specSplat(ev.tr);
                        e.io_L.* += if (wavefront)
                            beta * sa * transmission * le / spec.specSplat(pdf * avg)
                        else
                            (beta * transmission / spec.specSplat(pdf)) * sa * le / spec.specSplat(avg);
                    }
                }
            }
        }
        const pa = ev.sa / it.maj;
        const ps = ev.ss / it.maj;
        const weights = [_]Float{ pa, ps, @max(0, 1 - pa - ps) };
        if (!wavefront) mode_u = rng.nextFloat();
        const mode = sampling.sampleDiscrete(&weights, mode_u, null, null) orelse return .absorbed;
        if (mode == 0) return .absorbed;
        if (mode == 1) {
            if (ev.tr * ev.ss == 0 or spec.specIsZero(r_u)) return .absorbed;
            hit.t = it.t * ray.inv_length;
            hit.p = ev.p;
            return .scattered;
        }
        const null_pdf = ev.tr * @max(0, it.maj - ev.sa - ev.ss);
        if (!(null_pdf > 0)) return .absorbed;
        const ratio = ev.tr * it.maj / null_pdf;
        if (io_r_l) |rl| {
            rl.* *= spec.specSplat(ratio);
        } else {
            hit.rl_scale *= ratio;
        }
        if (wavefront) mode_u = rng.nextFloat();
        if (spec.specIsZero(r_u)) return .absorbed;
    }
    return if (it.tr == 0) .absorbed else .unscattered;
}

pub noinline fn nvdbDelta(
    tr: *const NanoVdbTracking,
    ray: *const TrackingRay,
    u: Float,
    rng: *PbrtRNG,
    acc: *NanoVdbAccessor,
    hit: *TrackingHit,
) DeltaTrackStatus {
    return nvdbDeltaImpl(tr, ray, u, rng, acc, hit, null, false, spec.specSplat(1), spec.specSplat(1), null);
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
    const raw = try syntheticMediumBytes(allocator, grid_name, fill_val, linear_ramp);
    defer allocator.free(raw);
    return NanoVdbGrid.loadMem(allocator, raw, grid_name);
}

fn syntheticMediumBytes(
    allocator: std.mem.Allocator,
    grid_name: []const u8,
    fill_val: Float,
    linear_ramp: bool,
) ![]u8 {
    const NVDB_MAGIC: u64 = 0x304244566f6e614e; // "NanoVDB0"
    const root_off: usize = 672 + 64;
    const upper_off: usize = root_off + 64 + 32;
    const lower_off: usize = upper_off + 270400;
    const leaf_off: usize = lower_off + 33856;
    const total_sz: usize = leaf_off + 2144;

    const raw = try allocator.alloc(u8, total_sz);
    errdefer allocator.free(raw);
    @memset(raw, 0);

    std.mem.writeInt(u64, raw[0..8], NVDB_MAGIC, .little);
    std.mem.writeInt(u32, raw[16..20], @as(u32, 32) << 21, .little);
    std.mem.writeInt(u32, raw[20..24], 4, .little); // HasMinMax
    @memcpy(raw[40 .. 40 + grid_name.len], grid_name);

    // Identity world->index transform (world [0,7]^3 == index [0,7]^3)
    for (0..3) |i| std.mem.writeInt(u64, raw[456 + i * 32 ..][0..8], @bitCast(@as(f64, 1.0)), .little);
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

    return raw;
}

const TestEvent = struct {
    p: Vec3 = Vec3.splat(-1),
    props: MediumProperties = .{},
    majorant: Float = 0,
    fn capture(e: *TestEvent, p: Vec3, props: MediumProperties, maj: SampledSpectrum, _: SampledSpectrum) bool {
        e.* = .{ .p = p, .props = props, .majorant = maj[0] };
        return false;
    }
};

test "CloudMedium noise, transformed support and ratio tracking" {
    const t = std.testing;
    // v4 DNoise(.5,.5,.5) and SamplePoint for default, unperturbed and
    // custom clouds at (.375,.625,.125).
    const gradient = if (Float == f64)
        Vec3.init(-0x1.06b44f11ec8f2p+0, 0x1.74bc171dd0a13p-1, 0x1.5b12c37b6774bp-2)
    else
        Vec3.init(-0x1.06b458p+0, 0x1.74bc1ep-1, 0x1.5b12c8p-2);
    const density = if (Float == f64)
        [_]Float{ 0x1.8319e30fc3ee8p-2, 0x1.66643c2ed68b7p-2, 0x1.3cb403489e4f8p-2 }
    else
        [_]Float{ 0x1.831b66p-2, 0x1.66643ap-2, 0x1.3cb25p-2 };
    const start: Float = if (Float == f64) 0x1.ffffffffffff4p-1 else 0x1.ffffe8p-1;
    const tiny: Float = if (Float == f64) 0x1p-1074 else 0x1p-149;
    try t.expectEqual(gradient, texture.dnoise3(Vec3.splat(0.5)));
    const tr = Transform.compose(Transform.translate(Vec3.init(-3, 4, 2)), Transform.scale(2, 0.5, 4));
    var med = Medium.initCloud(.{
        .render_from_medium = tr,
        .sigma_s = SpecParam.constant(2),
        .g = -0.375,
    });
    defer med.deinit(t.allocator);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const p = tr.applyPoint(Vec3.init(0.375, 0.625, 0.125));
    const mp = med.samplePoint(p, &swl);
    try t.expect(!med.isEmissive() and mp.g == -0.375);
    try t.expectEqual(spec.specSplat(density[0]), mp.sigma_a);
    try t.expectEqual(spec.specSplat(2 * density[0]), mp.sigma_s);
    try t.expectEqual(spec.specZero(), mp.Le);
    med.cloud.wispiness = 0;
    try t.expectEqual(density[1], med.samplePoint(p, &swl).sigma_a[0]);
    med.cloud.wispiness = -1;
    try t.expectEqual(density[1], med.samplePoint(p, &swl).sigma_a[0]);
    med.cloud.density = 1.75;
    med.cloud.wispiness = 0.625;
    med.cloud.frequency = 3.25;
    try t.expectEqual(density[2], med.samplePoint(p, &swl).sigma_a[0]);
    try t.expectEqual(@as(Float, 1), med.samplePoint(tr.applyPoint(Vec3.zero()), &swl).sigma_a[0]);
    try t.expectEqual(@as(Float, 0), med.samplePoint(tr.applyPoint(Vec3.splat(1)), &swl).sigma_a[0]);

    var ray = Ray.init(p, Vec3.init(0, 0, 1), 0, 0);
    var rng = PbrtRNG.init(7, 99);
    var event = TestEvent{};
    _ = sampleTMaj(&med, ray, 1, 0, &rng, &swl, &event, TestEvent.capture);
    try t.expect(event.majorant == 3 and event.props.sigma_a[0] == density[2]);
    try t.expect(event.props.sigma_s[0] == 2 * density[2] and event.props.g == -0.375);
    med.cloud.density = 0;
    try t.expectEqual(@as(Float, 0.5), med.samplePoint(tr.applyPoint(Vec3.init(0, 0.25, 0)), &swl).sigma_a[0]);

    // The clipped majorant is independent of the point density.
    ray = Ray.init(Vec3.init(-5, 4.125, 4.5), Vec3.init(2, 0, 0), 0, 0);
    var it = med.sampleRay(ray, 3, &swl);
    try t.expect(it == .homogeneous);
    const seg = it.next().?;
    try t.expectEqual(start, seg.t_min);
    try t.expect(seg.t_max == 2 and seg.sigma_maj[0] == 3);
    try t.expect(it.next() == null);
    it = med.sampleRay(ray, 0.5, &swl);
    try t.expect(it.next() == null);
    ray.o.y = 5;
    it = med.sampleRay(ray, 3, &swl);
    try t.expect(it.next() == null);

    med.cloud.render_from_medium = Transform.identity();
    ray = Ray.init(Vec3.init(0, 0.5, 0.5), Vec3.init(tiny, 0, 1), 0, 0);
    it = med.sampleRay(ray, 1, &swl);
    const face = it.next().?;
    try t.expect(face.t_min == 0 and face.t_max > 0);

    // An outward ray on a closed face still draws once, with no collision.
    ray.d = Vec3.init(-1, 0, 0);
    it = med.sampleRay(ray, 1, &swl);
    const edge = it.next().?;
    try t.expect(edge.t_min == 0 and edge.t_max == 0);
    try t.expect(it.next() == null);
    var expected = rng;
    _ = expected.nextFloat();
    event = .{};
    const trans = sampleTMaj(&med, ray, 1, 0, &rng, &swl, &event, TestEvent.capture);
    try t.expect(rng.state == expected.state and trans[0] == 1 and event.majorant == 0);

    ray.o = Vec3.splat(0.5);
    ray.d = Vec3.zero();
    it = med.sampleRay(ray, 3, &swl);
    const stationary = it.next().?;
    try t.expect(stationary.t_min == 0 and stationary.t_max == 3);
    _ = expected.nextFloat();
    const still = sampleTMaj(&med, ray, 3, 0, &rng, &swl, &event, TestEvent.capture);
    try t.expect(rng.state == expected.state and still[0] == 1 and event.majorant == 0);
}

test "SampleT_maj preserves physical length for extreme finite directions" {
    const t = std.testing;
    var med = Medium.initHomogeneous(SpecParam.constant(1), SpecParam.constant(0), 1, SpecParam.constant(0), 0, 0);
    defer med.deinit(t.allocator);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const large: Float = if (Float == f32) 0x1p90 else 0x1p650;
    for ([_]Float{ 1, large, 1 / large, 0 }) |d| {
        const ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, d), 0, 0);
        var rng = PbrtRNG.init(7, 99);
        var expected = rng;
        var event = TestEvent{};
        _ = sampleTMaj(&med, ray, if (d != 0) 2 / d else 1, 0.5, &rng, &swl, &event, TestEvent.capture);
        if (d != 0) _ = expected.nextFloat();
        try t.expectEqual(expected.state, rng.state);
        try t.expectEqual(if (d != 0) sampling.sampleExponential(0.5, 1) else -1, event.p.z);
    }
    var transform = Transform.identity();
    transform.m_inv.m[0][2] = 0x1p55;
    transform.m_inv.m[0][3] = -0x1p55;
    try t.expectEqual(@as(Float, 0.5), transform.applyInvPoint(Vec3.init(0.5, 0, 1)).x);
}

fn makeMediumGrid(scale: f64, offset: f64, base: f32, slope: f32, peak: bool) !NanoVdbGrid {
    const alloc = std.testing.allocator;
    const raw = try syntheticMediumBytes(alloc, "density", 0, false);
    defer alloc.free(raw);
    for (0..3) |a| {
        const x = if (a == 0) offset else 0;
        std.mem.writeInt(u32, raw[296 + 16 * a ..][0..4], @bitCast(@as(f32, @floatCast(scale))), .little);
        std.mem.writeInt(u32, raw[332 + 16 * a ..][0..4], @bitCast(@as(f32, @floatCast(1 / scale))), .little);
        std.mem.writeInt(u32, raw[368 + 4 * a ..][0..4], @bitCast(@as(f32, @floatCast(x))), .little);
        std.mem.writeInt(u64, raw[384 + 32 * a ..][0..8], @bitCast(scale), .little);
        std.mem.writeInt(u64, raw[456 + 32 * a ..][0..8], @bitCast(1 / scale), .little);
        std.mem.writeInt(u64, raw[528 + 8 * a ..][0..8], @bitCast(x), .little);
        std.mem.writeInt(u64, raw[560 + 8 * a ..][0..8], @bitCast(x), .little);
        std.mem.writeInt(u64, raw[584 + 8 * a ..][0..8], @bitCast(x + 8 * scale), .little);
    }
    const values = raw[raw.len - 2048 ..];
    if (peak) {
        std.mem.writeInt(u32, values[4 * (7 << 3) ..][0..4], @bitCast(@as(f32, 3)), .little);
    } else {
        for (0..512) |i| {
            const v = base + slope * @as(f32, @floatFromInt(i >> 6));
            std.mem.writeInt(u32, values[4 * i ..][0..4], @bitCast(v), .little);
        }
    }
    return NanoVdbGrid.loadMem(alloc, raw, "density");
}

test "NanoVDB translated density and temperature keep independent sub-voxel coordinates" {
    const t = std.testing;
    const offset: Float = if (Float == f32) 1 else 100000004;
    var dg = try makeMediumGrid(0.5, offset, 1, 1, false);
    defer dg.deinit(t.allocator);
    var tg = try makeMediumGrid(0.5, offset + 0.125, 2000, 100, false);
    defer tg.deinit(t.allocator);
    var med = Medium{ .nanovdb = try NanoVdbMedium.init(t.allocator, &dg, &tg, .{
        .sigma_a = SpecParam.constant(1),
        .sigma_s = SpecParam.constant(1),
        .le_scale = 2,
    }) };
    defer med.deinit(t.allocator);
    try t.expectEqual(offset, med.nanovdb.bounds.pmin.x);
    try t.expectEqual(offset + 4.125, med.nanovdb.bounds.pmax.x);
    const swl = spec.sampleVisibleWavelengths(0.5);
    for ([_]Float{ 0, 1 }) |i| {
        const p = Vec3.init(offset + 1.125 + i / 4, 1, 1);
        const d = 3.25 + i / 2;
        const le = spec.specSplat(2) * spec.blackbodySample(2200 + i * 50, true, &swl);
        const mp = med.samplePoint(p, &swl);
        try t.expectEqual(d, mp.sigma_a[0]);
        try t.expectEqual(le, mp.Le);
        const ray = Ray.init(p, Vec3.init(1, 0, 0), 0, 0);
        var rng = PbrtRNG.init(1, 2);
        var event = TestEvent{};
        _ = sampleTMaj(&med, ray, 0.001, 0, &rng, &swl, &event, TestEvent.capture);
        try t.expectEqual(p, event.p);
        try t.expectEqual(d, event.props.sigma_s[0]);
        try t.expectEqual(le, event.props.Le);
        try t.expect(event.majorant >= 2 * d);
        for ([_]bool{ false, true }) |wave| {
            var L = spec.specZero();
            const beta = spec.specMake(1, 2, 3, 4);
            const ru = spec.specMake(2, 4, 6, 8);
            var rl = spec.specSplat(1);
            rng = PbrtRNG.init(1, 2);
            const hit = med.nanovdb.deltaTrackPath(ray, 0.001, 0, &rng, null, null, null, &swl, true, wave, beta, ru, &rl, &L);
            try t.expectEqual(@as(i64, 1), hit.interactions);
            const maj = spec.specSplat(event.majorant);
            const avg = spec.specSplat(spec.specAvg(ru * maj / maj));
            const want = if (wave) beta * spec.specSplat(d) * le / (maj * avg) else (beta / maj) * spec.specSplat(d) * le / avg;
            try t.expectEqual(want, L);
        }
    }
}

test "NanoVDB upper halo, simultaneous cell crossings and misses preserve the RNG stream" {
    const t = std.testing;
    var dg = try makeMediumGrid(1.95, 0, 0, 0, true);
    defer dg.deinit(t.allocator);
    var med = Medium{ .nanovdb = try NanoVdbMedium.init(t.allocator, &dg, null, .{
        .sigma_a = SpecParam.constant(1),
        .sigma_s = SpecParam.constant(1),
    }) };
    defer med.deinit(t.allocator);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const cell: Float = 1.95 / 8.0;
    // The upper face of cell 39 maps just above 5. Its padded footprint
    // includes (0, 7, 0) even though local density is zero.
    for ([_]Float{ 38, 39 }) |y| {
        const p = Vec3.init(cell / 2, (y + 0.5) * cell, cell / 2);
        try t.expectEqual(@as(Float, 0), med.samplePoint(p, &swl).sigma_a[0]);
        var actual = PbrtRNG.init(1, 2);
        var expected = actual;
        var event = TestEvent{};
        const ray = Ray.init(p, Vec3.init(1, 0, 0), 0, 0);
        _ = sampleTMaj(&med, ray, cell / 4, 0.001, &actual, &swl, &event, TestEvent.capture);
        if (y == 39) _ = expected.nextFloat();
        try t.expectEqual(expected.state, actual.state);
        try t.expectEqual(@as(Float, if (y == 39) 6 else 0), event.majorant);
        if (y == 39) {
            // The forced null collision leaves Tr at 1/20. Only FP64
            // puts it strictly below v4's promoted 0.05f threshold.
            const tr0: Float = 1.0 / 20.0;
            var tr = spec.specSplat(tr0);
            var rl = spec.specSplat(1);
            var ru = spec.specZero();
            actual = PbrtRNG.init(1, 2);
            expected = actual;
            _ = expected.nextFloat(); // next distance
            const want: Float = if (Float == f32) tr0 else if (expected.nextFloat() < 0.75) 0 else 4 * tr0;
            if (want > 0) _ = expected.nextFloat(); // overshoot
            _ = med.nanovdb.sampleTMajShadow(ray, cell / 1024, 0, &actual, &swl, null, &tr, &rl, &ru);
            try t.expectEqual(want, tr[0]);
            try t.expectEqual(expected.state, actual.state);
        }
    }
    // Each of the two zero-length segments consumes one overshoot.
    var voxels: [8]Float = @splat(1);
    med.nanovdb.tracking.grid = .{ .bounds = Bounds3.init(Vec3.zero(), Vec3.splat(2)), .res = .{ 2, 2, 2 }, .voxels = &voxels };
    med.nanovdb.tracking.sigma_a = 1e-7;
    med.nanovdb.tracking.sigma_s = 1e-7;
    for ([_]bool{ false, true }) |miss| {
        const ray = Ray.init(Vec3.splat(if (miss) 3 else 0.25), Vec3.splat(1), 0, 0);
        for (0..3) |mode| {
            var actual = PbrtRNG.init(5, 13);
            var expected = actual;
            const draws = @as(usize, if (miss) 0 else 4) + @as(usize, @intFromBool(mode != 0));
            for (0..draws) |_| _ = expected.nextFloat();
            var tr = spec.specSplat(1);
            var ru = tr;
            var rl = tr;
            if (mode == 2) {
                try t.expect(med.ratioTrackAchromatic(ray, 1, &actual, &tr, &rl, &ru));
            } else {
                const hit = med.nanovdb.deltaTrackPath(ray, 1, 0.5, &actual, null, null, null, &swl, false, mode == 1, tr, ru, &rl, null);
                try t.expectEqual(DeltaTrackStatus.unscattered, hit.status);
                try t.expectEqual(@as(i64, 0), hit.interactions);
            }
            try t.expectEqual(expected.state, actual.state);
        }
    }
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

test "portal blackbody XYZ uses renderer precision before conversion to a 1x1 image" {
    const xyz = SpecParam.blackbody(6500).toXyz();
    const expected = if (Float == f64)
        Vec3.init(0.85823464075970168, 0.8858886572052953, 0.99324117800511458)
    else
        Vec3.init(0.85823440551757812, 0.88588869571685791, 0.99324113130569458);
    try std.testing.expectEqual(expected, xyz);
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
    try t.expect(pw.isAchromatic() == null);
    const band = SampledWavelengths{ .lambda = .{ 399, 400, 700, 701 }, .pdf = spec.specSplat(1) };
    try t.expectEqual(SampledSpectrum{ 0, 1.25, 1.25, 0 }, pw.sampleTabulated(&band));
    const full = SpecParam.piecewiseBorrowed(&.{ 360, 1.25, 830, 1.25 });
    try t.expectEqual(@as(?Float, 1.25), full.isAchromatic());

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

    // A loose majorant over empty space. Force one candidate at t=0, then escape.
    // v4 draws the next distance, the event mode and the overshoot's successor.
    {
        var tr = nv.tracking;
        tr.grid.bounds = Bounds3.init(Vec3.splat(128.0), Vec3.splat(129.0));
        var voxel = [_]Float{1.0};
        tr.grid.voxels = &voxel; // the segment stays in cell 0
        const seg = TrackingRay{ .o = Vec3.splat(128.001), .d = Vec3.init(1, 0, 0), .t_max = 0.001, .inv_length = 1 };
        var expected = PbrtRNG.init(101, 202);
        var actual = expected;
        for (0..3) |_| _ = expected.nextFloat();
        var hit = TrackingHit{};
        try t.expectEqual(DeltaTrackStatus.unscattered, nvdbDelta(&tr, &seg, 0, &actual, &acc_d, &hit));
        try t.expectEqual(@as(Float, 1), hit.rl_scale);
        try t.expectEqual(expected.state, actual.state);
    }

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
    // Cell 8 spans [-0.625, -0.453125]. Its trilinear footprint still
    // reaches voxel 0. Remapping a precomputed density grid loses this cell.
    try t.expectEqual(@as(Float, 0.5), med_u.nanovdb.majorant_grid.lookup(8, 32, 32));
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

test "homogeneous media combine RGB albedo with named emission and distinguish zero scale from missing spectra" {
    const t = std.testing;
    const swl = SampledWavelengths{ .lambda = .{ 450, 520, 610, 700 }, .pdf = spec.specSplat(1) };
    const rgb = Vec3.init(0.25, 0.75, 0.5);
    const cs = spec.getColorSpace(.srgb);
    const albedo = SpecParam.rgbAlbedo(null, rgb);
    const daylight = SpecParam.namedStr("stdillum-D65");
    const unknown = SpecParam.namedStr("no-such-illuminant");
    try t.expect(albedo.cs == cs and albedo.kind == .rgb_albedo);
    try t.expect(daylight.kind == .named and daylight.maxValue() > 0);
    try t.expect(unknown.kind == .constant and unknown.maxValue() == 0);
    const absorption = spec.rgbAlbedoSample(cs, rgb, &swl);
    const emission = spec.namedSpectrumSample(daylight.named_id, &swl);
    for (0..3) |i| {
        var medium = Medium.initHomogeneous(albedo, SpecParam.constant(0.25), 2, if (i == 2) unknown else daylight, if (i == 1) 0 else 0.5, -0.25);
        defer medium.deinit(t.allocator);
        try t.expectEqual(i == 0, medium.isEmissive());
        const props = medium.samplePoint(Vec3.init(3, 4, 5), &swl);
        try t.expectEqual(@as(Float, -0.25), props.g);
        try t.expectEqual(absorption * spec.specSplat(2), props.sigma_a);
        try t.expectEqual(spec.specSplat(0.5), props.sigma_s);
        try t.expectEqual(if (i == 0) emission * spec.specSplat(0.5) else spec.specZero(), props.Le);
    }
}

test "NanoVDB single absorption emits scaled blackbody light only below the depth limit with finite weights" {
    const t = std.testing;
    var density = try makeMediumGrid(1, 0, 2, 0, false);
    defer density.deinit(t.allocator);
    var temp = try makeMediumGrid(1, 0, 1300, 0, false);
    defer temp.deinit(t.allocator);
    var med = Medium{ .nanovdb = try NanoVdbMedium.init(t.allocator, &density, &temp, .{
        .sigma_a = SpecParam.constant(1),
        .sigma_s = SpecParam.constant(0),
        .le_scale = 4,
        .temperature_offset = 100,
        .temperature_scale = 2,
    }) };
    defer med.deinit(t.allocator);
    try t.expect(med.nanovdb.isEmissive());
    // u=0 fixes the first event at the ray origin. Pure absorption has unit probability.
    const ray = Ray.init(Vec3.init(2, 2, 2), Vec3.init(1, 0, 0), 0, 0);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const bb = spec.blackbodySample(2400, true, &swl);
    const initial = spec.specSplat(0.25);
    const weight = spec.specMake(1, 2, 4, 8);
    // Density cancels the majorant, leaving Le_scale / average(r_u) = 4 / 2.
    const expected = initial + weight * spec.specSplat(2) * bb;
    var after = PbrtRNG.init(1, 2);
    _ = after.nextFloat();
    _ = after.nextFloat();
    for (0..3) |i| {
        var rng = PbrtRNG.init(1, 2);
        var L = initial;
        var beta = weight;
        var ru = spec.specSplat(2);
        var rl = spec.specSplat(1);
        if (i == 2) beta[3] = std.math.inf(Float);
        const event = med.nanovdb.sampleTMajVolpath(ray, 1, 0, &rng, &swl, null, null, if (i == 1) 1 else 0, 1, &L, &beta, &ru, &rl);
        try t.expectEqual(NvdbStepStatus.terminated, event.status);
        try t.expectEqual(after.state, rng.state);
        // At max depth or with a nonfinite lane the whole contribution must be skipped.
        inline for (0..4) |ch| try t.expect(expected[ch] > initial[ch]);
        try t.expectEqual(if (i == 0) expected else initial, L);
    }
}
