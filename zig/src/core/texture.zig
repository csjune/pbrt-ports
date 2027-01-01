// zig/src/core/texture.zig — PbrtSpectrum, Perlin/FBm Noise, MIPMap (EWA/Trilinear/Bilinear/Point),
// Texture Coordinate Mappings, Unified TextureStore (13 Float + 13 Spectrum Textures),
// BumpMap (ray-diff du/dv) & Level-0 NormalMap.
// Zero-CRT pure Zig 0.17.1 matching pbrt-v4 & c/src/core/texture.{h,c} parity (FP32 & FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("vecmath.zig");
const xform = @import("transform.zig");
const spec = @import("spectrum.zig");
const spec_data = @import("../data/spectrum_data.zig");
const codec = @import("../codec/codec.zig");

const Float = types.Float;
const Float4 = types.Float4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Frame = vm.Frame;
const SurfaceInteraction = vm.SurfaceInteraction;
const Transform = xform.Transform;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const RGBColorSpace = spec.RGBColorSpace;
const RGBSigmoidPoly = spec.RGBSigmoidPoly;
const ColorSpaceId = spec.ColorSpaceId;

pub const Error = error{
    InvalidImage,
    OutOfMemory,
};

// ============================================================================
// 1. Reusable PbrtSpectrum Descriptor (for Textures, Lights, Media, Scene)
// ============================================================================

pub const PbrtSpectrumKind = enum(u8) {
    constant = 0,
    rgb_albedo = 1,
    rgb_unbounded = 2,
    rgb_illuminant = 3,
    blackbody = 4,
    named = 5,
    piecewise_linear = 6,
    dense = 7,
};

pub const RgbSpectrumData = struct {
    rgb: Vec3 = .{},
    cs_id: ColorSpaceId = .srgb,
    poly: RGBSigmoidPoly = .{},
    rgb_scale: Float = 1.0,
};

pub const BlackbodySpectrumData = struct {
    temperature: Float = 6500.0,
    normalize: bool = true,
};

pub const PwlSpectrumData = struct {
    /// Interleaved (lambda_0, val_0, lambda_1, val_1, ...).
    pairs: []const Float = &.{},
    owned_buf: ?[]Float = null,
};

pub const DenseSpectrumData = struct {
    lambda_min: i32 = 360,
    lambda_max: i32 = 830,
    values: []const Float = &.{},
    owned_buf: ?[]Float = null,
};

pub const PbrtSpectrum = struct {
    scale: Float = 1.0,
    baked_valid: bool = false,
    data: Data = .{ .constant = 0.0 },

    pub const Data = union(PbrtSpectrumKind) {
        constant: Float,
        rgb_albedo: RgbSpectrumData,
        rgb_unbounded: RgbSpectrumData,
        rgb_illuminant: RgbSpectrumData,
        blackbody: BlackbodySpectrumData,
        named: i32,
        piecewise_linear: PwlSpectrumData,
        dense: DenseSpectrumData,
    };

    pub inline fn kind(self: *const PbrtSpectrum) PbrtSpectrumKind {
        return std.meta.activeTag(self.data);
    }

    pub fn constant(c: Float) PbrtSpectrum {
        return .{
            .scale = 1.0,
            .baked_valid = false,
            .data = .{ .constant = c },
        };
    }

    pub fn rgbAlbedo(rgb: Vec3, cs_id: ColorSpaceId) PbrtSpectrum {
        const cs = spec.getColorSpace(cs_id);
        return .{
            .scale = 1.0,
            .baked_valid = true,
            .data = .{ .rgb_albedo = .{
                .rgb = rgb,
                .cs_id = cs_id,
                .poly = spec.rgb2specLookup(cs, rgb),
                .rgb_scale = 1.0,
            } },
        };
    }

    pub fn rgbUnbounded(rgb: Vec3, cs_id: ColorSpaceId) PbrtSpectrum {
        const cs = spec.getColorSpace(cs_id);
        const clamped = Vec3.init(types.fmax(0.0, rgb.x), types.fmax(0.0, rgb.y), types.fmax(0.0, rgb.z));
        const rs = 2.0 * clamped.maxComp();
        const poly = if (rs > 0.0)
            spec.rgb2specScaled(cs, clamped, rs)
        else
            RGBSigmoidPoly{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf };
        return .{
            .scale = 1.0,
            .baked_valid = true,
            .data = .{ .rgb_unbounded = .{
                .rgb = rgb,
                .cs_id = cs_id,
                .poly = poly,
                .rgb_scale = rs,
            } },
        };
    }

    pub fn rgbIlluminant(rgb: Vec3, cs_id: ColorSpaceId) PbrtSpectrum {
        const cs = spec.getColorSpace(cs_id);
        const clamped = Vec3.init(types.fmax(0.0, rgb.x), types.fmax(0.0, rgb.y), types.fmax(0.0, rgb.z));
        const rs = 2.0 * clamped.maxComp();
        const poly = if (rs > 0.0)
            spec.rgb2specScaled(cs, clamped, rs)
        else
            RGBSigmoidPoly{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf };
        return .{
            .scale = 1.0,
            .baked_valid = true,
            .data = .{ .rgb_illuminant = .{
                .rgb = rgb,
                .cs_id = cs_id,
                .poly = poly,
                .rgb_scale = rs,
            } },
        };
    }

    pub fn blackbody(temperature: Float, normalize: bool) PbrtSpectrum {
        return .{
            .scale = 1.0,
            .baked_valid = false,
            .data = .{ .blackbody = .{
                .temperature = temperature,
                .normalize = normalize,
            } },
        };
    }

    pub fn named(named_id: i32) PbrtSpectrum {
        return .{
            .scale = 1.0,
            .baked_valid = false,
            .data = .{ .named = named_id },
        };
    }

    pub fn namedByName(name: []const u8) PbrtSpectrum {
        return named(spec_data.findNamedSpectrumId(name) orelse -1);
    }

    pub fn pwlBorrowed(pairs: []const Float, scale: Float) PbrtSpectrum {
        return .{
            .scale = scale,
            .baked_valid = false,
            .data = .{ .piecewise_linear = .{
                .pairs = pairs,
                .owned_buf = null,
            } },
        };
    }

    pub fn pwlOwned(allocator: std.mem.Allocator, pairs: []const Float, scale: Float) !PbrtSpectrum {
        if (pairs.len == 0) return pwlBorrowed(&.{}, scale);
        const buf = try allocator.dupe(Float, pairs);
        return .{
            .scale = scale,
            .baked_valid = false,
            .data = .{ .piecewise_linear = .{
                .pairs = buf,
                .owned_buf = buf,
            } },
        };
    }

    pub fn pwl(allocator: std.mem.Allocator, pairs: []const Float, scale: Float, copy: bool) !PbrtSpectrum {
        return if (copy) pwlOwned(allocator, pairs, scale) else pwlBorrowed(pairs, scale);
    }

    pub fn denseBorrowed(values: []const Float, lambda_min_in: i32, lambda_max_in: i32, scale: Float) PbrtSpectrum {
        return .{
            .scale = scale,
            .baked_valid = false,
            .data = .{ .dense = .{
                .lambda_min = lambda_min_in,
                .lambda_max = lambda_max_in,
                .values = values,
                .owned_buf = null,
            } },
        };
    }

    pub fn denseOwned(allocator: std.mem.Allocator, values: []const Float, lambda_min_in: i32, lambda_max_in: i32, scale: Float) !PbrtSpectrum {
        if (values.len == 0) return denseBorrowed(&.{}, lambda_min_in, lambda_max_in, scale);
        const buf = try allocator.dupe(Float, values);
        return .{
            .scale = scale,
            .baked_valid = false,
            .data = .{ .dense = .{
                .lambda_min = lambda_min_in,
                .lambda_max = lambda_max_in,
                .values = buf,
                .owned_buf = buf,
            } },
        };
    }

    pub fn fromSpectrumDense(
        allocator: std.mem.Allocator,
        src: *const PbrtSpectrum,
        lambda_min_in: i32,
        lambda_max_in: i32,
    ) !PbrtSpectrum {
        if (lambda_max_in < lambda_min_in) return denseBorrowed(&.{}, lambda_min_in, lambda_max_in, 1.0);
        const count: usize = @intCast(lambda_max_in - lambda_min_in + 1);
        const buf = try allocator.alloc(Float, count);
        for (0..count) |k| {
            const lam: Float = @floatFromInt(lambda_min_in + @as(i32, @intCast(k)));
            buf[k] = src.evalLambda(lam);
        }
        return .{
            .scale = 1.0,
            .baked_valid = false,
            .data = .{ .dense = .{
                .lambda_min = lambda_min_in,
                .lambda_max = lambda_max_in,
                .values = buf,
                .owned_buf = buf,
            } },
        };
    }

    /// Return a scaled spectrum (transfers ownership of any internal buffer by value).
    pub inline fn scaled(self: PbrtSpectrum, factor: Float) PbrtSpectrum {
        var copy = self;
        copy.scale *= factor;
        return copy;
    }

    /// Scale this spectrum in place.
    pub inline fn scaleBy(self: *PbrtSpectrum, factor: Float) void {
        self.scale *= factor;
    }

    pub fn deinit(self: *PbrtSpectrum, allocator: std.mem.Allocator) void {
        switch (self.data) {
            .piecewise_linear => |*pl| {
                if (pl.owned_buf) |buf| {
                    allocator.free(buf);
                    pl.owned_buf = null;
                    pl.pairs = &.{};
                }
            },
            .dense => |*d| {
                if (d.owned_buf) |buf| {
                    allocator.free(buf);
                    d.owned_buf = null;
                    d.values = &.{};
                }
            },
            else => {},
        }
    }

    pub fn evalLambda(self: *const PbrtSpectrum, lambda_nm: Float) Float {
        const sc = self.scale;
        switch (self.data) {
            .constant => |c| return c * sc,
            .rgb_albedo => |r| {
                if (self.baked_valid) return r.poly.eval(lambda_nm) * sc;
                const cs = spec.getColorSpace(r.cs_id);
                return spec.rgb2specLookup(cs, r.rgb).eval(lambda_nm) * sc;
            },
            .rgb_unbounded => |r| {
                if (self.baked_valid) {
                    if (r.rgb_scale == 0.0) return 0.0;
                    return r.rgb_scale * r.poly.eval(lambda_nm) * sc;
                }
                const cs = spec.getColorSpace(r.cs_id);
                const c = Vec3.init(types.fmax(0.0, r.rgb.x), types.fmax(0.0, r.rgb.y), types.fmax(0.0, r.rgb.z));
                const rs = 2.0 * c.maxComp();
                if (rs == 0.0) return 0.0;
                return rs * spec.rgb2specScaled(cs, c, rs).eval(lambda_nm) * sc;
            },
            .rgb_illuminant => |r| {
                const cs = spec.getColorSpace(r.cs_id);
                if (self.baked_valid) {
                    if (r.rgb_scale == 0.0) return 0.0;
                    const u_val = r.rgb_scale * r.poly.eval(lambda_nm);
                    const ill = spec.illuminantEval(cs, lambda_nm);
                    return u_val * ill * sc;
                }
                const c = Vec3.init(types.fmax(0.0, r.rgb.x), types.fmax(0.0, r.rgb.y), types.fmax(0.0, r.rgb.z));
                const rs = 2.0 * c.maxComp();
                if (rs == 0.0) return 0.0;
                const u_val = rs * spec.rgb2specScaled(cs, c, rs).eval(lambda_nm);
                const ill = spec.illuminantEval(cs, lambda_nm);
                return u_val * ill * sc;
            },
            .blackbody => |bb| {
                const v = if (bb.normalize)
                    spec.blackbodyNorm(lambda_nm, bb.temperature)
                else
                    spec.blackbody(lambda_nm, bb.temperature);
                return v * sc;
            },
            .named => |id| return spec.namedSpectrumEval(id, lambda_nm) * sc,
            .piecewise_linear => |pl| {
                if (pl.pairs.len < 2) return 0.0;
                return spec.piecewiseLinearEval(pl.pairs, lambda_nm) * sc;
            },
            .dense => |d| return evalDenseLambda(&d, lambda_nm) * sc,
        }
    }

    pub fn eval(self: *const PbrtSpectrum, swl: *const SampledWavelengths) SampledSpectrum {
        const sc = self.scale;
        switch (self.data) {
            .constant => |c| return spec.specSplat(c * sc),
            .rgb_albedo => |r| {
                if (self.baked_valid) return r.poly.sample(swl) * spec.specSplat(sc);
                const cs = spec.getColorSpace(r.cs_id);
                return spec.rgbAlbedoSample(cs, r.rgb, swl) * spec.specSplat(sc);
            },
            .rgb_unbounded => |r| {
                if (self.baked_valid) {
                    if (r.rgb_scale == 0.0) return spec.specZero();
                    return r.poly.sample(swl) * spec.specSplat(r.rgb_scale * sc);
                }
                const cs = spec.getColorSpace(r.cs_id);
                return spec.rgbUnboundedSample(cs, r.rgb, swl) * spec.specSplat(sc);
            },
            .rgb_illuminant => |r| {
                const cs = spec.getColorSpace(r.cs_id);
                if (self.baked_valid) {
                    if (r.rgb_scale == 0.0) return spec.specZero();
                    const s = r.poly.sample(swl) * spec.specSplat(r.rgb_scale * sc);
                    return s * evalIlluminant4(cs, swl);
                }
                return spec.rgbUnboundedSample(cs, r.rgb, swl) * evalIlluminant4(cs, swl) * spec.specSplat(sc);
            },
            .blackbody => |bb| return evalBlackbody4(bb.temperature, bb.normalize, swl) * spec.specSplat(sc),
            .named => |id| return spec.namedSpectrumSample(id, swl) * spec.specSplat(sc),
            .piecewise_linear => |pl| {
                if (pl.pairs.len < 2) return spec.specZero();
                return spec.specMake(
                    spec.piecewiseLinearEval(pl.pairs, swl.lambda[0]) * sc,
                    spec.piecewiseLinearEval(pl.pairs, swl.lambda[1]) * sc,
                    spec.piecewiseLinearEval(pl.pairs, swl.lambda[2]) * sc,
                    spec.piecewiseLinearEval(pl.pairs, swl.lambda[3]) * sc,
                );
            },
            .dense => |d| {
                return spec.specMake(
                    evalDenseLambda(&d, swl.lambda[0]) * sc,
                    evalDenseLambda(&d, swl.lambda[1]) * sc,
                    evalDenseLambda(&d, swl.lambda[2]) * sc,
                    evalDenseLambda(&d, swl.lambda[3]) * sc,
                );
            },
        }
    }

    pub fn maxValue(self: *const PbrtSpectrum) Float {
        const sc = m.cfFabs(self.scale);
        switch (self.data) {
            .constant => |c| return c * self.scale,
            .rgb_albedo => |r| {
                const cs = spec.getColorSpace(r.cs_id);
                const poly = spec.rgb2specLookup(cs, r.rgb);
                return rgbPolyMaxValue(poly) * sc;
            },
            .rgb_unbounded => |r| {
                const cs = spec.getColorSpace(r.cs_id);
                const c = Vec3.init(types.fmax(0.0, r.rgb.x), types.fmax(0.0, r.rgb.y), types.fmax(0.0, r.rgb.z));
                const rs = 2.0 * c.maxComp();
                if (rs == 0.0) return 0.0;
                const poly = spec.rgb2specScaled(cs, c, rs);
                return rs * rgbPolyMaxValue(poly) * sc;
            },
            .rgb_illuminant => |r| {
                const cs = spec.getColorSpace(r.cs_id);
                const c = Vec3.init(types.fmax(0.0, r.rgb.x), types.fmax(0.0, r.rgb.y), types.fmax(0.0, r.rgb.z));
                const rs = 2.0 * c.maxComp();
                if (rs == 0.0) return 0.0;
                const poly = spec.rgb2specScaled(cs, c, rs);
                var vmax: Float = 0.0;
                for (0..spec.n_cie_samples) |k| {
                    const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
                    const val = rs * poly.eval(lam) * spec.namedSpectrumEval(cs.illuminant_id, lam);
                    if (val > vmax) vmax = val;
                }
                return vmax * sc;
            },
            .blackbody => |bb| {
                if (bb.normalize) return sc;
                if (bb.temperature <= 0.0) return 0.0;
                const peak_lam = types.fclamp(2.8977721e6 / bb.temperature, spec.lambda_min, spec.lambda_max);
                return spec.blackbody(peak_lam, bb.temperature) * sc;
            },
            .named => |id| {
                if (id < 0 or @as(usize, @intCast(id)) >= spec_data.named_spectra.len) return 0.0;
                var vmax: Float = 0.0;
                for (0..spec.n_cie_samples) |k| {
                    const v = spec.namedSpectrumEval(id, spec.lambda_min + @as(Float, @floatFromInt(k)));
                    if (v > vmax) vmax = v;
                }
                return vmax * sc;
            },
            .piecewise_linear => |pl| {
                if (pl.pairs.len < 2) return 0.0;
                var vmax = pl.pairs[1];
                var idx: usize = 3;
                while (idx < pl.pairs.len) : (idx += 2) {
                    if (pl.pairs[idx] > vmax) vmax = pl.pairs[idx];
                }
                return vmax * sc;
            },
            .dense => |d| {
                if (d.values.len == 0) return 0.0;
                var vmax = d.values[0];
                for (d.values[1..]) |v| {
                    if (v > vmax) vmax = v;
                }
                return vmax * sc;
            },
        }
    }

    pub fn toXYZ(self: *const PbrtSpectrum) Vec3 {
        var sx: f64 = 0.0;
        var sy: f64 = 0.0;
        var sz: f64 = 0.0;
        for (0..spec.n_cie_samples) |k| {
            const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
            const v: f64 = @floatCast(self.evalLambda(lam));
            sx += v * @as(f64, @floatCast(spec_data.spec_CIE_X[k]));
            sy += v * @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
            sz += v * @as(f64, @floatCast(spec_data.spec_CIE_Z[k]));
        }
        const inv = 1.0 / @as(f64, @floatCast(spec.cie_y_integral));
        return Vec3.init(@floatCast(sx * inv), @floatCast(sy * inv), @floatCast(sz * inv));
    }

    pub fn toRGB(self: *const PbrtSpectrum, cs: *const RGBColorSpace) Vec3 {
        return cs.rgb_from_xyz.mulVec(self.toXYZ());
    }

    /// Match pbrt-v4 SpectrumToPhotometric: RGBIlluminant integrates illuminant only.
    pub fn photometricNorm(self: *const PbrtSpectrum) Float {
        if (self.data == .rgb_illuminant) {
            const cs = spec.getColorSpace(self.data.rgb_illuminant.cs_id);
            var sum: f64 = 0.0;
            for (0..spec.n_cie_samples) |k| {
                const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
                sum += @as(f64, @floatCast(spec.namedSpectrumEval(cs.illuminant_id, lam))) *
                    @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
            }
            return @floatCast(sum);
        }
        var sum: f64 = 0.0;
        for (0..spec.n_cie_samples) |k| {
            const lam = spec.lambda_min + @as(Float, @floatFromInt(k));
            sum += @as(f64, @floatCast(self.evalLambda(lam))) *
                @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
        }
        return @floatCast(sum);
    }
};

inline fn evalDenseLambda(d: *const DenseSpectrumData, lambda_nm: Float) Float {
    if (d.values.len == 0 or !m.cfIsfinite(lambda_nm)) return 0.0;
    const lmin_f: Float = @floatFromInt(d.lambda_min);
    const lmax_f: Float = @floatFromInt(d.lambda_max);
    if (!(lambda_nm >= lmin_f - 0.5 and lambda_nm < lmax_f + 0.5)) return 0.0;
    // Match std::lround (half away from zero).
    const rounded: i32 = if (lambda_nm >= 0.0)
        @intFromFloat(m.cfFloor(lambda_nm + 0.5))
    else
        @intFromFloat(m.cfCeil(lambda_nm - 0.5));
    const offset = rounded - d.lambda_min;
    if (offset < 0 or @as(usize, @intCast(offset)) >= d.values.len) return 0.0;
    return d.values[@intCast(offset)];
}

fn rgbPolyMaxValue(p: RGBSigmoidPoly) Float {
    var mv = types.fmax(p.eval(spec.lambda_min), p.eval(spec.lambda_max));
    if (p.c0 != 0.0) {
        const lam = -p.c1 / (2.0 * p.c0);
        if (lam >= spec.lambda_min and lam <= spec.lambda_max) {
            mv = types.fmax(mv, p.eval(lam));
        }
    }
    return mv;
}

inline fn evalIlluminant4(cs: *const RGBColorSpace, swl: *const SampledWavelengths) SampledSpectrum {
    return .{
        spec.illuminantEval(cs, swl.lambda[0]),
        spec.illuminantEval(cs, swl.lambda[1]),
        spec.illuminantEval(cs, swl.lambda[2]),
        spec.illuminantEval(cs, swl.lambda[3]),
    };
}

inline fn evalBlackbody4(temperature: Float, normalize: bool, swl: *const SampledWavelengths) SampledSpectrum {
    if (!(temperature > 0.0)) return spec.specZero();
    const sc: Float = if (normalize) blk: {
        const lmax = 2.8977721e-3 / temperature;
        const peak = spec.blackbody(lmax * 1e9, temperature);
        if (!(peak > 0.0)) return spec.specZero();
        break :blk 1.0 / peak;
    } else 1.0;
    return spec.specMake(
        spec.blackbody(swl.lambda[0], temperature),
        spec.blackbody(swl.lambda[1], temperature),
        spec.blackbody(swl.lambda[2], temperature),
        spec.blackbody(swl.lambda[3], temperature),
    ) * spec.specSplat(sc);
}

// ============================================================================
// 2. Perlin Noise, FBm, Turbulence & Procedural Helpers (Exact pbrt-v4)
// ============================================================================

const noise_perm = [512]u8{
    151, 160, 137, 91,  90,  15,  131, 13,  201, 95,  96,  53,  194, 233, 7,   225,
    140, 36,  103, 30,  69,  142, 8,   99,  37,  240, 21,  10,  23,  190, 6,   148,
    247, 120, 234, 75,  0,   26,  197, 62,  94,  252, 219, 203, 117, 35,  11,  32,
    57,  177, 33,  88,  237, 149, 56,  87,  174, 20,  125, 136, 171, 168, 68,  175,
    74,  165, 71,  134, 139, 48,  27,  166, 77,  146, 158, 231, 83,  111, 229, 122,
    60,  211, 133, 230, 220, 105, 92,  41,  55,  46,  245, 40,  244, 102, 143, 54,
    65,  25,  63,  161, 1,   216, 80,  73,  209, 76,  132, 187, 208, 89,  18,  169,
    200, 196, 135, 130, 116, 188, 159, 86,  164, 100, 109, 198, 173, 186, 3,   64,
    52,  217, 226, 250, 124, 123, 5,   202, 38,  147, 118, 126, 255, 82,  85,  212,
    207, 206, 59,  227, 47,  16,  58,  17,  182, 189, 28,  42,  223, 183, 170, 213,
    119, 248, 152, 2,   44,  154, 163, 70,  221, 153, 101, 155, 167, 43,  172, 9,
    129, 22,  39,  253, 19,  98,  108, 110, 79,  113, 224, 232, 178, 185, 112, 104,
    218, 246, 97,  228, 251, 34,  242, 193, 238, 210, 144, 12,  191, 179, 162, 241,
    81,  51,  145, 235, 249, 14,  239, 107, 49,  192, 214, 31,  181, 199, 106, 157,
    184, 84,  204, 176, 115, 121, 50,  45,  127, 4,   150, 254, 138, 236, 205, 93,
    222, 114, 67,  29,  24,  72,  243, 141, 128, 195, 78,  66,  215, 61,  156, 180,
    151, 160, 137, 91,  90,  15,  131, 13,  201, 95,  96,  53,  194, 233, 7,   225,
    140, 36,  103, 30,  69,  142, 8,   99,  37,  240, 21,  10,  23,  190, 6,   148,
    247, 120, 234, 75,  0,   26,  197, 62,  94,  252, 219, 203, 117, 35,  11,  32,
    57,  177, 33,  88,  237, 149, 56,  87,  174, 20,  125, 136, 171, 168, 68,  175,
    74,  165, 71,  134, 139, 48,  27,  166, 77,  146, 158, 231, 83,  111, 229, 122,
    60,  211, 133, 230, 220, 105, 92,  41,  55,  46,  245, 40,  244, 102, 143, 54,
    65,  25,  63,  161, 1,   216, 80,  73,  209, 76,  132, 187, 208, 89,  18,  169,
    200, 196, 135, 130, 116, 188, 159, 86,  164, 100, 109, 198, 173, 186, 3,   64,
    52,  217, 226, 250, 124, 123, 5,   202, 38,  147, 118, 126, 255, 82,  85,  212,
    207, 206, 59,  227, 47,  16,  58,  17,  182, 189, 28,  42,  223, 183, 170, 213,
    119, 248, 152, 2,   44,  154, 163, 70,  221, 153, 101, 155, 167, 43,  172, 9,
    129, 22,  39,  253, 19,  98,  108, 110, 79,  113, 224, 232, 178, 185, 112, 104,
    218, 246, 97,  228, 251, 34,  242, 193, 238, 210, 144, 12,  191, 179, 162, 241,
    81,  51,  145, 235, 249, 14,  239, 107, 49,  192, 214, 31,  181, 199, 106, 157,
    184, 84,  204, 176, 115, 121, 50,  45,  127, 4,   150, 254, 138, 236, 205, 93,
    222, 114, 67,  29,  24,  72,  243, 141, 128, 195, 78,  66,  215, 61,  156, 180,
};

inline fn noiseGrad(x: usize, y: usize, z: usize, dx: Float, dy: Float, dz: Float) Float {
    const h: u8 = noise_perm[@as(usize, noise_perm[@as(usize, noise_perm[x]) + y]) + z] & 15;
    const u_val = if (h < 8 or h == 12 or h == 13) dx else dy;
    const v_val = if (h < 4 or h == 12 or h == 13) dy else dz;
    return (if ((h & 1) != 0) -u_val else u_val) + (if ((h & 2) != 0) -v_val else v_val);
}

inline fn noiseWeight(t: Float) Float {
    // Keep v4's Pow<5>, Pow<4>, Pow<3> order for bump-map differences.
    const t2 = t * t;
    const t4 = t2 * t2;
    return 6 * (t4 * t) - 15 * t4 + 10 * (t2 * t);
}

pub inline fn smoothStep(x: Float, a: Float, b: Float) Float {
    if (a == b) return if (x < a) 0.0 else 1.0;
    const t = types.fclamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

pub fn noise3(p: Vec3) Float {
    const period: Float = @floatFromInt(@as(i32, 1) << 30);
    const x = m.cfFmod(p.x, period);
    const y = m.cfFmod(p.y, period);
    const z = m.cfFmod(p.z, period);
    if (!m.cfIsfinite(x) or !m.cfIsfinite(y) or !m.cfIsfinite(z)) return 0.0;

    const fx = m.cfFloor(x);
    const fy = m.cfFloor(y);
    const fz = m.cfFloor(z);
    const ix_i: i32 = @intFromFloat(fx);
    const iy_i: i32 = @intFromFloat(fy);
    const iz_i: i32 = @intFromFloat(fz);
    const dx = x - fx;
    const dy = y - fy;
    const dz = z - fz;

    const ix: usize = @intCast(@as(u32, @bitCast(ix_i)) & 255);
    const iy: usize = @intCast(@as(u32, @bitCast(iy_i)) & 255);
    const iz: usize = @intCast(@as(u32, @bitCast(iz_i)) & 255);

    const w000 = noiseGrad(ix, iy, iz, dx, dy, dz);
    const w100 = noiseGrad(ix + 1, iy, iz, dx - 1.0, dy, dz);
    const w010 = noiseGrad(ix, iy + 1, iz, dx, dy - 1.0, dz);
    const w110 = noiseGrad(ix + 1, iy + 1, iz, dx - 1.0, dy - 1.0, dz);
    const w001 = noiseGrad(ix, iy, iz + 1, dx, dy, dz - 1.0);
    const w101 = noiseGrad(ix + 1, iy, iz + 1, dx - 1.0, dy, dz - 1.0);
    const w011 = noiseGrad(ix, iy + 1, iz + 1, dx, dy - 1.0, dz - 1.0);
    const w111 = noiseGrad(ix + 1, iy + 1, iz + 1, dx - 1.0, dy - 1.0, dz - 1.0);

    const wx = noiseWeight(dx);
    const wy = noiseWeight(dy);
    const wz = noiseWeight(dz);
    const x00 = types.flerp(wx, w000, w100);
    const x10 = types.flerp(wx, w010, w110);
    const x01 = types.flerp(wx, w001, w101);
    const x11 = types.flerp(wx, w011, w111);
    const y0 = types.flerp(wy, x00, x10);
    const y1 = types.flerp(wy, x01, x11);
    return types.flerp(wz, y0, y1);
}

pub fn dnoise3(p: Vec3) Vec3 {
    // DNoise uses the rounded float step even in double-precision builds.
    const delta: Float = @as(f32, 0.01);
    const n = noise3(p);
    const nx = noise3(Vec3.init(p.x + delta, p.y, p.z));
    const ny = noise3(Vec3.init(p.x, p.y + delta, p.z));
    const nz = noise3(Vec3.init(p.x, p.y, p.z + delta));
    return Vec3.init((nx - n) / delta, (ny - n) / delta, (nz - n) / delta);
}

// v4 Log2 multiplies the rounded natural logarithm by 1/log(2).
fn noiseOctaves(dpdx: Vec3, dpdy: Vec3, max_octaves: i32) Float {
    const limit: Float = @floatFromInt(@max(@as(i32, 0), max_octaves));
    const len2 = types.fmax(dpdx.lenSq(), dpdy.lenSq());
    if (len2 <= 0) return limit;
    const log2_len = m.cfLog(len2) * 1.4426950408889634;
    return types.fclamp(-1 - log2_len / 2, 0, limit);
}

pub fn fbm(p: Vec3, dpdx: Vec3, dpdy: Vec3, omega: Float, max_octaves: i32) Float {
    const n = noiseOctaves(dpdx, dpdy, max_octaves);
    const n_int: i32 = @intFromFloat(m.cfFloor(n));

    var sum: Float = 0.0;
    var lambda: Float = 1.0;
    var o: Float = 1.0;
    var oct: i32 = 0;
    while (oct < n_int) : (oct += 1) {
        sum += o * noise3(p.scale(lambda));
        lambda *= @as(f32, 1.99);
        o *= omega;
    }
    const n_partial = n - @as(Float, @floatFromInt(n_int));
    sum += o * smoothStep(n_partial, @as(f32, 0.3), @as(f32, 0.7)) * noise3(p.scale(lambda));
    return sum;
}

pub fn turbulence(p: Vec3, dpdx: Vec3, dpdy: Vec3, omega: Float, max_octaves: i32) Float {
    const n = noiseOctaves(dpdx, dpdy, max_octaves);
    const n_int: i32 = @intFromFloat(m.cfFloor(n));

    var sum: Float = 0.0;
    var lambda: Float = 1.0;
    var o: Float = 1.0;
    var oct: i32 = 0;
    while (oct < n_int) : (oct += 1) {
        sum += o * m.cfFabs(noise3(p.scale(lambda)));
        lambda *= @as(f32, 1.99);
        o *= omega;
    }
    const n_partial = n - @as(Float, @floatFromInt(n_int));
    sum += o * types.flerp(smoothStep(n_partial, @as(f32, 0.3), @as(f32, 0.7)), 0.2, m.cfFabs(noise3(p.scale(lambda))));
    var rem: i32 = n_int;
    while (rem < max_octaves) : (rem += 1) {
        sum += o * @as(f32, 0.2);
        o *= omega;
    }
    return sum;
}

pub inline fn windy(p: Vec3, dpdx: Vec3, dpdy: Vec3) Float {
    const scale: Float = @as(f32, 0.1);
    const wind_strength = fbm(p.scale(scale), dpdx.scale(scale), dpdy.scale(scale), 0.5, 3);
    const wave_height = fbm(p, dpdx, dpdy, 0.5, 6);
    return m.cfFabs(wind_strength) * wave_height;
}

pub inline fn wrinkled(p: Vec3, dpdx: Vec3, dpdy: Vec3, omega: Float, max_octaves: i32) Float {
    return turbulence(p, dpdx, dpdy, omega, max_octaves);
}

const marble_colors = [9]Vec3{
    Vec3.init(@as(f32, 0.58), @as(f32, 0.58), @as(f32, 0.60)), Vec3.init(@as(f32, 0.58), @as(f32, 0.58), @as(f32, 0.60)), Vec3.init(@as(f32, 0.58), @as(f32, 0.58), @as(f32, 0.60)),
    Vec3.init(@as(f32, 0.50), @as(f32, 0.50), @as(f32, 0.50)), Vec3.init(@as(f32, 0.60), @as(f32, 0.59), @as(f32, 0.58)), Vec3.init(@as(f32, 0.58), @as(f32, 0.58), @as(f32, 0.60)),
    Vec3.init(@as(f32, 0.58), @as(f32, 0.58), @as(f32, 0.60)), Vec3.init(@as(f32, 0.20), @as(f32, 0.20), @as(f32, 0.33)), Vec3.init(@as(f32, 0.58), @as(f32, 0.58), @as(f32, 0.60)),
};

pub fn marbleRgb(p_in: Vec3, dpdx: Vec3, dpdy: Vec3, octaves: i32, omega: Float, scale: Float, variation: Float) Vec3 {
    const p = p_in.scale(scale);
    const m_val = p.y + variation * fbm(p, dpdx.scale(scale), dpdy.scale(scale), omega, octaves);
    var t = 0.5 + 0.5 * m.cfSin(m_val);
    const n_seg: i32 = 6;
    const first_i = std.math.clamp(@as(i32, @intFromFloat(m.cfFloor(t * @as(Float, @floatFromInt(n_seg))))), 0, n_seg - 1);
    const first: usize = @intCast(first_i);
    t = types.fclamp(t * @as(Float, @floatFromInt(n_seg)) - @as(Float, @floatFromInt(first_i)), 0.0, 1.0);

    // Cubic Bezier evaluation over marble_colors[first .. first + 3]
    const c0 = marble_colors[first + 0];
    const c1 = marble_colors[first + 1];
    const c2 = marble_colors[first + 2];
    const c3 = marble_colors[first + 3];
    const p01 = Vec3.lerp(t, c0, c1);
    const p12 = Vec3.lerp(t, c1, c2);
    const p23 = Vec3.lerp(t, c2, c3);
    const q0 = Vec3.lerp(t, p01, p12);
    const q1 = Vec3.lerp(t, p12, p23);
    return Vec3.lerp(t, q0, q1).scale(1.5);
}

pub inline fn marbleFloat(p: Vec3, dpdx: Vec3, dpdy: Vec3, octaves: i32, omega: Float, scale: Float, variation: Float) Float {
    const rgb = marbleRgb(p, dpdx, dpdy, octaves, omega, scale, variation);
    return 0.212671 * rgb.x + 0.715160 * rgb.y + 0.072169 * rgb.z;
}

// ============================================================================
// 3. MIPMap (Power-of-2 Lanczos Resampling + EWA / Trilinear / Bilinear / Point)
// ============================================================================

pub const WrapMode = enum(u8) {
    repeat = 0,
    black = 1,
    clamp = 2,
    octahedral = 3,
};

pub const FilterMode = enum(u8) {
    ewa = 0,
    trilinear = 1,
    bilinear = 2,
    point = 3,
};

pub const MipStorage = enum(u8) {
    f32 = 0,
    u8 = 1,
    f16 = 2,
};

pub const TexChannel = enum(i8) {
    auto = -1, // avg RGB or single channel (or alpha for 4-ch)
    r = 0,
    g = 1,
    b = 2,
    a = 3,
    y = 4, // CIE luminance of RGB (or ch 0 if 1-ch)
};

pub const MIPMapOptions = struct {
    filter_mode: FilterMode = .ewa,
    wrap_x: WrapMode = .repeat,
    wrap_y: WrapMode = .repeat,
    max_anisotropy: Float = 8.0,
    scale: Float = 1.0,
    invert: bool = false,
    encoding: codec.ImgEncoding = .auto,
    gamma: Float = 0.0,
    disable_image_textures: bool = false,
    normal_map: bool = false, // Sample the original image, without a MIP pyramid.

    pub inline fn default() MIPMapOptions {
        return .{};
    }
};

pub const MIPLevelData = union(MipStorage) {
    f32: []Float,
    u8: []u8,
    f16: []u16,
};

pub const MIPLevel = struct {
    width: i32 = 0,
    height: i32 = 0,
    mask_x: u32 = 0, // width - 1 when is_pow2
    mask_y: u32 = 0, // height - 1 when is_pow2
    is_pow2: bool = false,
    data: MIPLevelData = .{ .f32 = &.{} },
};

const mip_ewa_lut_size: usize = 128;

// Tabulate once in the renderer precision, including the smallest EWA
// weights. Promoting a binary32 table changes FP64 lookups.
var ewa_lut: [mip_ewa_lut_size]Float = undefined;
var ewa_lock: thread.SpinLock = .{};
var ewa_ready: std.atomic.Value(bool) = .init(false);

fn ensureEwaLut() void {
    if (ewa_ready.load(.acquire)) return;
    ewa_lock.lock();
    defer ewa_lock.unlock();
    if (ewa_ready.load(.monotonic)) return;
    const edge = m.cfExp(-2);
    for (&ewa_lut, 0..) |*v, i| {
        const r2 = @as(Float, @floatFromInt(i)) / (mip_ewa_lut_size - 1);
        v.* = m.cfExp(-2 * r2) - edge;
    }
    ewa_ready.store(true, .release);
}

inline fn mipLevel(n_levels: i32, width: Float) Float {
    return @as(Float, @floatFromInt(n_levels - 1)) + m.cfLog(width) * 1.4426950408889634;
}

fn sincFloat(x_in: Float) Float {
    const x = x_in * types.pi;
    if (1.0 - x * x == 1.0) return 1.0;
    return m.cfSin(x) / x;
}

fn windowedSinc(x: Float, radius: Float, tau: Float) Float {
    if (m.cfFabs(x) > radius) return 0.0;
    return sincFloat(x) * sincFloat(x / tau);
}

const ResampleWeight = struct {
    first_texel: i32,
    weight: [4]Float,
};

fn computeResampleWeights(allocator: std.mem.Allocator, old_res: i32, new_res: i32) ![]ResampleWeight {
    const wt = try allocator.alloc(ResampleWeight, @intCast(new_res));
    const filter_width: Float = 2.0;
    const old_f: f32 = @floatFromInt(old_res);
    const new_f: f32 = @floatFromInt(new_res);
    for (0..@as(usize, @intCast(new_res))) |idx| {
        const center: Float = (@as(f32, @floatFromInt(idx)) + 0.5) * old_f / new_f;
        const ft: i32 = @intFromFloat(m.cfFloor((center - filter_width) + 0.5));
        wt[idx].first_texel = ft;
        var sum: Float = 0.0;
        for (0..4) |j| {
            const pos = @as(Float, @floatFromInt(ft)) + @as(Float, @floatFromInt(j)) + 0.5;
            wt[idx].weight[j] = windowedSinc(pos - center, filter_width, 2.0);
            sum += wt[idx].weight[j];
        }
        const inv_sum: Float = if (sum != 0.0) (1.0 / sum) else 0.0;
        for (0..4) |j| {
            wt[idx].weight[j] *= inv_sum;
        }
    }
    return wt;
}

inline fn wrapCoord1D(c: *i32, res: i32, wm: WrapMode) bool {
    if (c.* >= 0 and c.* < res) return true;
    switch (wm) {
        .repeat => {
            c.* = vm.modI32(c.*, res);
            return true;
        },
        .clamp => {
            c.* = std.math.clamp(c.*, 0, res - 1);
            return true;
        },
        .black => return false,
        .octahedral => {
            // Handled jointly in wrapCoord2D
            c.* = std.math.clamp(c.*, 0, res - 1);
            return true;
        },
    }
}

inline fn wrapCoord2D(x: *i32, y: *i32, w: i32, h: i32, wx: WrapMode, wy: WrapMode) bool {
    if (wx == .octahedral and wy == .octahedral) {
        var ix = x.*;
        var iy = y.*;
        if (ix < 0) {
            ix = -ix - 1;
            iy = h - 1 - iy;
        } else if (ix >= w) {
            ix = 2 * w - 1 - ix;
            iy = h - 1 - iy;
        }
        if (iy < 0) {
            iy = -iy - 1;
            ix = w - 1 - ix;
        } else if (iy >= h) {
            iy = 2 * h - 1 - iy;
            ix = w - 1 - ix;
        }
        x.* = std.math.clamp(ix, 0, w - 1);
        y.* = std.math.clamp(iy, 0, h - 1);
        return true;
    }
    return wrapCoord1D(x, w, wx) and wrapCoord1D(y, h, wy);
}

inline fn mipmapEncodeU8Linear(v: Float) u8 {
    const cl = types.fclamp(v, 0.0, 1.0);
    const q: i32 = @intFromFloat(m.cfFloor(cl * 255.0 + 0.5));
    return @intCast(std.math.clamp(q, 0, 255));
}

// GammaColorEncoding::FromLinear truncates the inverse table index.
const MipGammaTable = [1024]u8;

inline fn mipmapEncodeU8(v: Float, gamma: ?*const MipGammaTable) u8 {
    if (!(v > 0.0)) return 0;
    if (v >= 1.0) return 255;
    const table = gamma orelse return spec.linearToSrgb8(v);
    return table[@intFromFloat(v * 1023.0)];
}

// Image::GeneratePyramid reduces float pixels, even in FP64 builds.
inline fn mipDecodeU8(v: u8, channel: i32, alpha_ch: i32, lut: *const [256]Float) f32 {
    return if (channel == alpha_ch) @as(f32, @floatFromInt(v)) / 255.0 else @floatCast(lut[v]);
}

const MipResampleXCtx = struct {
    src: ?[]const Float,
    src_u8: ?[]const u8,
    u8_lut: *const [256]Float,
    alpha_ch: i32,
    dst: []Float,
    weights: []const ResampleWeight,
    src_w: i32,
    src_h: i32,
    dst_w: i32,
    src_nc: i32,
    dst_nc: i32,
    wrap_x: WrapMode,
    wrap_y: WrapMode,
};

fn mipResampleXRows(c: *const MipResampleXCtx, y0: usize, y1: usize) void {
    const sw = c.src_w;
    const sh = c.src_h;
    const dw = c.dst_w;
    const snc: usize = @intCast(c.src_nc);
    const dnc: usize = @intCast(c.dst_nc);
    const sw_u: usize = @intCast(sw);
    const dw_u: usize = @intCast(dw);
    const simple_wrap = !(c.wrap_x == .octahedral and c.wrap_y == .octahedral);

    if (simple_wrap and c.src_u8 != null) {
        const src_u8 = c.src_u8.?;
        const lut = c.u8_lut;
        const ach = c.alpha_ch;
        for (y0..y1) |y| {
            const srow = src_u8[y * sw_u * snc ..];
            const drow = c.dst[y * dw_u * dnc ..];
            for (0..dw_u) |x| {
                const rw = &c.weights[x];
                const ft = rw.first_texel;
                const w0 = rw.weight[0];
                const w1 = rw.weight[1];
                const w2 = rw.weight[2];
                const w3 = rw.weight[3];
                const dst = drow[x * dnc ..];
                if (ft >= 0 and ft + 3 < sw) {
                    const ft_u: usize = @intCast(ft);
                    const s0 = srow[ft_u * snc ..];
                    const s1 = s0[snc..];
                    const s2 = s1[snc..];
                    const s3 = s2[snc..];
                    if (dnc == 3 and ach < 0) {
                        dst[0] = w0 * lut[s0[0]] + w1 * lut[s1[0]] + w2 * lut[s2[0]] + w3 * lut[s3[0]];
                        dst[1] = w0 * lut[s0[1]] + w1 * lut[s1[1]] + w2 * lut[s2[1]] + w3 * lut[s3[1]];
                        dst[2] = w0 * lut[s0[2]] + w1 * lut[s1[2]] + w2 * lut[s2[2]] + w3 * lut[s3[2]];
                    } else {
                        for (0..dnc) |k| {
                            const ki: i32 = @intCast(k);
                            const v0 = if (ki == ach) (@as(f32, @floatFromInt(s0[k])) / 255.0) else lut[s0[k]];
                            const v1 = if (ki == ach) (@as(f32, @floatFromInt(s1[k])) / 255.0) else lut[s1[k]];
                            const v2 = if (ki == ach) (@as(f32, @floatFromInt(s2[k])) / 255.0) else lut[s2[k]];
                            const v3 = if (ki == ach) (@as(f32, @floatFromInt(s3[k])) / 255.0) else lut[s3[k]];
                            dst[k] = w0 * v0 + w1 * v1 + w2 * v2 + w3 * v3;
                        }
                    }
                } else {
                    for (0..dnc) |k| dst[k] = 0.0;
                    for (0..4) |j| {
                        var ox = ft + @as(i32, @intCast(j));
                        if (!wrapCoord1D(&ox, sw, c.wrap_x)) continue;
                        const sp = srow[@as(usize, @intCast(ox)) * snc ..];
                        const w = rw.weight[j];
                        for (0..dnc) |k| {
                            const ki: i32 = @intCast(k);
                            dst[k] += w * (if (ki == ach) (@as(f32, @floatFromInt(sp[k])) / 255.0) else lut[sp[k]]);
                        }
                    }
                }
            }
        }
        return;
    }

    if (simple_wrap) {
        const src = c.src.?;
        for (y0..y1) |y| {
            const srow = src[y * sw_u * snc ..];
            const drow = c.dst[y * dw_u * dnc ..];
            for (0..dw_u) |x| {
                const rw = &c.weights[x];
                const ft = rw.first_texel;
                const w0 = rw.weight[0];
                const w1 = rw.weight[1];
                const w2 = rw.weight[2];
                const w3 = rw.weight[3];
                const dst = drow[x * dnc ..];
                if (ft >= 0 and ft + 3 < sw) {
                    const ft_u: usize = @intCast(ft);
                    const s0 = srow[ft_u * snc ..];
                    const s1 = s0[snc..];
                    const s2 = s1[snc..];
                    const s3 = s2[snc..];
                    if (dnc == 3) {
                        dst[0] = w0 * s0[0] + w1 * s1[0] + w2 * s2[0] + w3 * s3[0];
                        dst[1] = w0 * s0[1] + w1 * s1[1] + w2 * s2[1] + w3 * s3[1];
                        dst[2] = w0 * s0[2] + w1 * s1[2] + w2 * s2[2] + w3 * s3[2];
                    } else if (dnc == 4) {
                        dst[0] = w0 * s0[0] + w1 * s1[0] + w2 * s2[0] + w3 * s3[0];
                        dst[1] = w0 * s0[1] + w1 * s1[1] + w2 * s2[1] + w3 * s3[1];
                        dst[2] = w0 * s0[2] + w1 * s1[2] + w2 * s2[2] + w3 * s3[2];
                        dst[3] = w0 * s0[3] + w1 * s1[3] + w2 * s2[3] + w3 * s3[3];
                    } else {
                        for (0..dnc) |k| {
                            dst[k] = w0 * s0[k] + w1 * s1[k] + w2 * s2[k] + w3 * s3[k];
                        }
                    }
                } else {
                    for (0..dnc) |k| dst[k] = 0.0;
                    for (0..4) |j| {
                        var ox = ft + @as(i32, @intCast(j));
                        if (!wrapCoord1D(&ox, sw, c.wrap_x)) continue;
                        const sp = srow[@as(usize, @intCast(ox)) * snc ..];
                        const w = rw.weight[j];
                        for (0..dnc) |k| dst[k] += w * sp[k];
                    }
                }
            }
        }
        return;
    }

    // Octahedral wrap fallback
    const lut = c.u8_lut;
    const ach = c.alpha_ch;
    for (y0..y1) |y| {
        for (0..dw_u) |x| {
            const dst = c.dst[(y * dw_u + x) * dnc ..];
            for (0..dnc) |k| dst[k] = 0.0;
            for (0..4) |j| {
                var ox = c.weights[x].first_texel + @as(i32, @intCast(j));
                var oy: i32 = @intCast(y);
                if (!wrapCoord2D(&ox, &oy, sw, sh, c.wrap_x, c.wrap_y)) continue;
                const w = c.weights[x].weight[j];
                const off = (@as(usize, @intCast(oy)) * sw_u + @as(usize, @intCast(ox))) * snc;
                if (c.src_u8) |src_u8| {
                    const sp = src_u8[off..];
                    for (0..dnc) |k| {
                        const ki: i32 = @intCast(k);
                        dst[k] += w * (if (ki == ach) (@as(f32, @floatFromInt(sp[k])) / 255.0) else lut[sp[k]]);
                    }
                } else {
                    const sp = c.src.?[off..];
                    for (0..dnc) |k| dst[k] += w * sp[k];
                }
            }
        }
    }
}

const MipResampleYCtx = struct {
    src: []const Float,
    dst: []Float,
    weights: []const ResampleWeight,
    w: i32,
    src_h: i32,
    dst_h: i32,
    nc: i32,
    wrap_x: WrapMode,
    wrap_y: WrapMode,
};

fn mipResampleYRows(c: *const MipResampleYCtx, y0: usize, y1: usize) void {
    const w = c.w;
    const sh = c.src_h;
    const nc: usize = @intCast(c.nc);
    const w_u: usize = @intCast(w);
    const row_floats = w_u * nc;

    if (!(c.wrap_x == .octahedral and c.wrap_y == .octahedral)) {
        for (y0..y1) |y| {
            const rw = &c.weights[y];
            var row_offs: [4]usize = undefined;
            var wts: [4]Float = undefined;
            for (0..4) |j| {
                var oy = rw.first_texel + @as(i32, @intCast(j));
                if (wrapCoord1D(&oy, sh, c.wrap_y)) {
                    row_offs[j] = @as(usize, @intCast(oy)) * row_floats;
                    wts[j] = rw.weight[j];
                } else {
                    row_offs[j] = 0;
                    wts[j] = 0.0;
                }
            }
            const r0 = c.src[row_offs[0] .. row_offs[0] + row_floats];
            const r1 = c.src[row_offs[1] .. row_offs[1] + row_floats];
            const r2 = c.src[row_offs[2] .. row_offs[2] + row_floats];
            const r3 = c.src[row_offs[3] .. row_offs[3] + row_floats];
            const drow = c.dst[y * row_floats .. y * row_floats + row_floats];
            const w0 = wts[0];
            const w1 = wts[1];
            const w2 = wts[2];
            const w3 = wts[3];
            for (0..row_floats) |idx| {
                const v = w0 * @as(f32, @floatCast(r0[idx])) + w1 * @as(f32, @floatCast(r1[idx])) + w2 * @as(f32, @floatCast(r2[idx])) + w3 * @as(f32, @floatCast(r3[idx]));
                drow[idx] = if (v > 0.0) @as(f32, @floatCast(v)) else 0.0;
            }
        }
        return;
    }

    for (y0..y1) |y| {
        for (0..w_u) |x| {
            const dst = c.dst[(y * w_u + x) * nc ..];
            for (0..nc) |k| dst[k] = 0.0;
            for (0..4) |j| {
                var ox: i32 = @intCast(x);
                var oy = c.weights[y].first_texel + @as(i32, @intCast(j));
                if (!wrapCoord2D(&ox, &oy, w, sh, c.wrap_x, c.wrap_y)) continue;
                const src = c.src[(@as(usize, @intCast(oy)) * w_u + @as(usize, @intCast(ox))) * nc ..];
                const wgt = c.weights[y].weight[j];
                for (0..nc) |k| dst[k] += wgt * @as(f32, @floatCast(src[k]));
            }
            for (0..nc) |k| {
                dst[k] = if (dst[k] > 0.0) @as(f32, @floatCast(dst[k])) else 0.0;
            }
        }
    }
}

const MipEncodeCtx = struct {
    src: []const Float,
    src_nc: i32,
    w: i32,
    h: i32,
    nc: i32,
    dst: MIPLevelData,
    use_linear: bool,
    alpha_ch: i32,
    gamma: ?*const MipGammaTable,
};

fn mipEncodeRows(c: *const MipEncodeCtx, y0: usize, y1: usize) void {
    const w_u: usize = @intCast(c.w);
    const nc: usize = @intCast(c.nc);
    const snc: usize = @intCast(c.src_nc);
    switch (c.dst) {
        .u8 => |dst_u8| {
            const ulin = c.use_linear;
            const ach = c.alpha_ch;
            if (ulin) {
                for (y0..y1) |y| {
                    const srow = c.src[y * w_u * snc ..];
                    const drow = dst_u8[y * w_u * nc ..];
                    if (snc == nc) {
                        const n = w_u * nc;
                        for (0..n) |idx| drow[idx] = mipmapEncodeU8Linear(srow[idx]);
                    } else {
                        for (0..w_u) |x| {
                            for (0..nc) |k| {
                                drow[x * nc + k] = mipmapEncodeU8Linear(srow[x * snc + k]);
                            }
                        }
                    }
                }
            } else if (ach < 0 and snc == nc) {
                for (y0..y1) |y| {
                    const srow = c.src[y * w_u * nc ..];
                    const drow = dst_u8[y * w_u * nc ..];
                    const n = w_u * nc;
                    for (0..n) |idx| drow[idx] = mipmapEncodeU8(srow[idx], c.gamma);
                }
            } else {
                for (y0..y1) |y| {
                    const srow = c.src[y * w_u * snc ..];
                    const drow = dst_u8[y * w_u * nc ..];
                    for (0..w_u) |x| {
                        const sp = srow[x * snc ..];
                        const dp = drow[x * nc ..];
                        for (0..nc) |k| {
                            const ki: i32 = @intCast(k);
                            dp[k] = if (ki == ach)
                                mipmapEncodeU8Linear(sp[k])
                            else
                                mipmapEncodeU8(sp[k], c.gamma);
                        }
                    }
                }
            }
        },
        .f16 => |dst_f16| {
            for (y0..y1) |y| {
                const srow = c.src[y * w_u * snc ..];
                const drow = dst_f16[y * w_u * nc ..];
                for (0..w_u) |x| {
                    const sp = srow[x * snc ..];
                    const dp = drow[x * nc ..];
                    for (0..nc) |k| dp[k] = types.f32ToHalf(@floatCast(sp[k]));
                }
            }
        },
        .f32 => {},
    }
}

const MipDownsampleCtx = struct {
    src: ?[]const Float,
    bytes: ?[]const u8,
    lut: *const [256]Float,
    dst: []Float,
    pw: i32,
    ph: i32,
    stride: i32,
    sw: i32,
    nc: i32,
    alpha_ch: i32,
};

fn mipDownsampleRows(c: *const MipDownsampleCtx, y0: usize, y1: usize) void {
    const stride_u: usize = @intCast(c.stride);
    const pw_u: usize = @intCast(c.pw);
    const sw_u: usize = @intCast(c.sw);
    const nc: usize = @intCast(c.nc);
    const dx: usize = if (c.pw > 1) stride_u else 0;
    const dy: usize = if (c.ph > 1) pw_u * stride_u else 0;

    for (y0..y1) |y| {
        var idx = 2 * y * dy;
        var out_idx = y * sw_u * nc;
        for (0..sw_u) |_| {
            if (c.bytes) |bytes| {
                const v = bytes[idx..];
                for (0..nc) |k| {
                    const ki: i32 = @intCast(k);
                    c.dst[out_idx] = 0.25 * (mipDecodeU8(v[k], ki, c.alpha_ch, c.lut) +
                        mipDecodeU8(v[k + dx], ki, c.alpha_ch, c.lut) +
                        mipDecodeU8(v[k + dy], ki, c.alpha_ch, c.lut) +
                        mipDecodeU8(v[k + dx + dy], ki, c.alpha_ch, c.lut));
                    out_idx += 1;
                }
            } else {
                const v = c.src.?[idx..];
                for (0..nc) |k| {
                    c.dst[out_idx] = 0.25 * (@as(f32, @floatCast(v[k])) + @as(f32, @floatCast(v[k + dx])) +
                        @as(f32, @floatCast(v[k + dy])) + @as(f32, @floatCast(v[k + dx + dy])));
                    out_idx += 1;
                }
            }
            idx += 2 * dx;
        }
    }
}

inline fn mipMakeLevel(w: i32, h: i32, data: MIPLevelData) MIPLevel {
    const wu: u32 = @intCast(w);
    const hu: u32 = @intCast(h);
    return .{
        .width = w,
        .height = h,
        .is_pow2 = w > 0 and h > 0 and (wu & (wu - 1)) == 0 and (hu & (hu - 1)) == 0,
        .mask_x = wu - 1,
        .mask_y = hu - 1,
        .data = data,
    };
}

fn freeLevelData(allocator: std.mem.Allocator, data: MIPLevelData) void {
    switch (data) {
        .f32 => |s| if (s.len > 0) allocator.free(s),
        .u8 => |s| if (s.len > 0) allocator.free(s),
        .f16 => |s| if (s.len > 0) allocator.free(s),
    }
}

inline fn bilerpReference(w00: Float, w10: Float, w01: Float, w11: Float, v0: Float, v1: Float, v2: Float, v3: Float) Float {
    // Match Image::BilerpChannel, including the rounding of displacement.
    return w00 * v0 + w10 * v1 + w01 * v2 + w11 * v3;
}

inline fn applyScaleInvert(v_in: Float, scale: Float, invert: bool) Float {
    const v = v_in * scale;
    return if (invert) types.fmax(0.0, 1.0 - v) else v;
}

inline fn safeFloatToI32(x: Float) i32 {
    if (!m.cfIsfinite(x)) return 0;
    // Keep strictly within [minInt(i32)+1, maxInt(i32)-1] so subsequent +1 / loop bounds never overflow i32.
    const max_bound: Float = if (types.float_as_double) 2147483646.0 else 2147483520.0;
    const min_bound: Float = if (types.float_as_double) -2147483647.0 else -2147483520.0;
    if (x >= max_bound) return std.math.maxInt(i32) - 1;
    if (x <= min_bound) return std.math.minInt(i32) + 1;
    return @intFromFloat(x);
}

inline fn roundTexelIndex(x: Float) i32 {
    if (!m.cfIsfinite(x)) return 0;
    const r = @round(x);
    const max_bound: Float = if (types.float_as_double) 2147483647.0 else 2147483648.0;
    const min_bound: Float = -2147483648.0;
    if (r >= max_bound) return std.math.maxInt(i32);
    if (r <= min_bound) return std.math.minInt(i32);
    return @intFromFloat(r);
}

// Nonnegative channel indices request a stored component. For a scalar
// texture the RGB mean follows bilerp but is computed per tap during EWA.
const mip_rgba = -1;
const mip_rgb_mean = -2;

fn hasNonopaqueAlpha(img: *const codec.Image, total: usize) bool {
    if (img.n_channels != 2 and img.n_channels != 4) return false;
    if (img.source_nonopaque_alpha) return true;
    const nc: usize = @intCast(img.n_channels);
    var i = nc - 1;
    if (img.pixels_u8) |bytes| {
        while (i < total) : (i += nc) if (bytes[i] != 255) return true;
    } else {
        const pixels = img.pixels_f32.?;
        while (i < total) : (i += nc) if (pixels[i] != 1) return true;
    }
    return false;
}

pub const MIPMap = struct {
    levels: []MIPLevel = &.{},
    n_channels: i32 = 0, // 1, 2, 3, or 4
    orig_width: i32 = 0,
    orig_height: i32 = 0,
    storage: MipStorage = .f32,
    filter_mode: FilterMode = .ewa,
    wrap_x: WrapMode = .repeat,
    wrap_y: WrapMode = .repeat,
    colorspace: ColorSpaceId = .srgb,
    max_anisotropy: Float = 8.0,
    scale: Float = 1.0,
    invert: bool = false,
    has_alpha: bool = false,
    alpha_linear: bool = false,
    alpha_ch: i8 = -1, // channel index of linear alpha, or -1
    u8_lut: [256]Float = @splat(0.0), // 8-bit color decode LUT (sRGB/gamma/linear)

    pub fn initFromImage(allocator: std.mem.Allocator, img: *const codec.Image, opt: MIPMapOptions) !MIPMap {
        var copy = img.*;
        return initFromImageImpl(allocator, &copy, opt, false);
    }

    /// Ownership-transfer variant: moves compatible pow2 u8/f32 level-0 buffer out of `img` (zero copy).
    /// `img` must have been allocated with `allocator`.
    pub fn initFromImageConsume(allocator: std.mem.Allocator, img: *codec.Image, opt: MIPMapOptions) !MIPMap {
        return initFromImageImpl(allocator, img, opt, true);
    }

    pub fn initFromFile(allocator: std.mem.Allocator, path: []const u8, opt: MIPMapOptions) !MIPMap {
        var img = try codec.readImageCompact(allocator, path, opt.encoding, opt.gamma);
        defer img.deinit(allocator);
        return initFromImageConsume(allocator, &img, opt);
    }

    /// Build a 1x1 constant-color MIPMap directly without intermediate Image setup.
    pub fn initConstant(allocator: std.mem.Allocator, rgba: [4]Float, n_channels_in: i32, opt: MIPMapOptions) !MIPMap {
        ensureEwaLut();
        const nc = std.math.clamp(n_channels_in, 1, 4);
        const buf = try allocator.alloc(Float, @intCast(nc));
        errdefer allocator.free(buf);
        for (0..@as(usize, @intCast(nc))) |c| buf[c] = rgba[c];
        const levels = try allocator.alloc(MIPLevel, 1);
        levels[0] = mipMakeLevel(1, 1, .{ .f32 = buf });
        return .{
            .levels = levels,
            .n_channels = nc,
            .orig_width = 1,
            .orig_height = 1,
            .storage = .f32,
            .filter_mode = opt.filter_mode,
            .wrap_x = opt.wrap_x,
            .wrap_y = opt.wrap_y,
            .colorspace = .srgb,
            .max_anisotropy = if (opt.max_anisotropy > 0.0) opt.max_anisotropy else 8.0,
            .scale = opt.scale,
            .invert = opt.invert,
            .has_alpha = (nc == 4 or nc == 2) and rgba[@intCast(nc - 1)] != 1,
            .alpha_linear = true,
            .alpha_ch = if (nc == 4 or nc == 2) @as(i8, @intCast(nc - 1)) else -1,
        };
    }

    pub fn deinit(self: *MIPMap, allocator: std.mem.Allocator) void {
        if (self.levels.len > 0) {
            for (self.levels) |lv| freeLevelData(allocator, lv.data);
            allocator.free(self.levels);
        }
        self.* = .{};
    }

    fn initFromImageImpl(
        allocator: std.mem.Allocator,
        img: *codec.Image,
        opt: MIPMapOptions,
        take_ownership: bool,
    ) !MIPMap {
        if ((img.pixels_f32 == null and img.pixels_u8 == null) or
            img.width <= 0 or img.height <= 0 or img.n_channels <= 0)
        {
            return error.InvalidImage;
        }
        const total_src: usize = @as(usize, @intCast(img.width)) *
            @as(usize, @intCast(img.height)) *
            @as(usize, @intCast(img.n_channels));
        if (img.pixels_f32) |pf| {
            if (pf.len < total_src) return error.InvalidImage;
        }
        if (img.pixels_u8) |pu| {
            if (pu.len < total_src) return error.InvalidImage;
        }

        const nc = std.math.clamp(img.n_channels, 1, 4);
        const nc_u: usize = @intCast(nc);
        const cs_id: ColorSpaceId = @fromBackingInt(@intCast(@backingInt(img.colorspace)));

        var storage: MipStorage = .f32;
        if (img.fmt == .u8 or img.pixels_f32 == null) {
            storage = .u8;
        } else if (img.fmt == .half) {
            storage = .f16;
        }

        ensureEwaLut();
        const encoding = if (img.u8_encoding == .auto) opt.encoding else img.u8_encoding;
        const use_linear = encoding == .linear;
        const use_gamma = encoding == .gamma and opt.gamma > 0.0 and m.cfIsfinite(opt.gamma);
        const alpha_ch: i8 = if (img.alpha_linear and (nc == 4 or nc == 2)) @intCast(nc - 1) else -1;

        var mm = MIPMap{
            .n_channels = nc,
            .orig_width = img.width,
            .orig_height = img.height,
            .storage = storage,
            .filter_mode = opt.filter_mode,
            .wrap_x = opt.wrap_x,
            .wrap_y = opt.wrap_y,
            .colorspace = cs_id,
            .max_anisotropy = if (opt.max_anisotropy > 0.0) opt.max_anisotropy else 8.0,
            .scale = opt.scale,
            .invert = opt.invert,
            .has_alpha = hasNonopaqueAlpha(img, total_src),
            .alpha_linear = img.alpha_linear,
            .alpha_ch = alpha_ch,
        };

        var gamma_table: MipGammaTable = undefined;
        if (storage == .u8) {
            if (!use_linear and !use_gamma) {
                mm.u8_lut = spec_data.spec_SRGBToLinearLUT;
            } else {
                for (0..256) |idx| {
                    const uv = @as(Float, @floatFromInt(idx)) / 255.0;
                    if (use_linear) {
                        mm.u8_lut[idx] = uv;
                    } else {
                        mm.u8_lut[idx] = if (idx == 0) 0.0 else if (idx == 255) 1.0 else m.cfPow(uv, opt.gamma);
                    }
                }
                if (use_gamma) {
                    const inverse = 1.0 / opt.gamma;
                    for (&gamma_table, 0..) |*v, i|
                        v.* = mipmapEncodeU8Linear(m.cfPow(@as(Float, @floatFromInt(i)) / 1023.0, inverse));
                }
            }
        }

        // v4 NormalMap reads the original Image. Resizing even level zero
        // moves texel centers and changes the tangent-space normal.
        const w0: i32 = if (opt.normal_map) img.width else @intCast(vm.roundUpPow2(@intCast(img.width)));
        const h0: i32 = if (opt.normal_map) img.height else @intCast(vm.roundUpPow2(@intCast(img.height)));
        const w0_u: usize = @intCast(w0);
        const h0_u: usize = @intCast(h0);

        // Convert f32 source pixels to Float when Float == f64.
        var img_float_conv: ?[]Float = null;
        defer if (img_float_conv) |b| allocator.free(b);

        var img_pixels_float: ?[]const Float = null;
        if (types.float_as_double) {
            if (img.pixels_f32) |pf| {
                const conv = try allocator.alloc(Float, total_src);
                for (0..total_src) |idx| conv[idx] = @floatCast(pf[idx]);
                img_float_conv = conv;
                img_pixels_float = conv;
            }
        } else {
            img_pixels_float = img.pixels_f32;
        }

        var lv0_src_f32: ?[]const Float = img_pixels_float;
        var lv0_src_u8: ?[]const u8 = if (storage == .u8 and img.pixels_u8 != null and img.pixels_f32 == null)
            img.pixels_u8
        else
            null;
        var lv0_src_nc: i32 = img.n_channels;
        var resampled_f32: ?[]Float = null;
        errdefer if (resampled_f32) |b| allocator.free(b);

        if (w0 != img.width or h0 != img.height) {
            // FloatResizeUp runs both passes, storing the inputs and outputs of
            // each pass as f32 even when only one dimension needs enlargement.
            const tmp = try allocator.alloc(Float, w0_u * @as(usize, @intCast(img.height)) * nc_u);
            defer allocator.free(tmp);
            {
                var resize_lut: [256]Float = undefined;
                if (lv0_src_u8 != null) {
                    for (mm.u8_lut, 0..) |v, i| resize_lut[i] = @as(f32, @floatCast(v));
                }
                const s_weights = try computeResampleWeights(allocator, img.width, w0);
                defer allocator.free(s_weights);
                const rx_ctx = MipResampleXCtx{
                    .src = img_pixels_float,
                    .src_u8 = lv0_src_u8,
                    .u8_lut = &resize_lut,
                    .alpha_ch = alpha_ch,
                    .dst = tmp,
                    .weights = s_weights,
                    .src_w = img.width,
                    .src_h = img.height,
                    .dst_w = w0,
                    .src_nc = img.n_channels,
                    .dst_nc = nc,
                    .wrap_x = opt.wrap_x,
                    .wrap_y = opt.wrap_y,
                };
                if (img.height >= 64 and thread.getNumThreads() > 1) {
                    thread.parallelFor(@intCast(img.height), 8, &rx_ctx, mipResampleXRows);
                } else {
                    mipResampleXRows(&rx_ctx, 0, @intCast(img.height));
                }
            }

            {
                const t_weights = try computeResampleWeights(allocator, img.height, h0);
                defer allocator.free(t_weights);
                const resamp = try allocator.alloc(Float, w0_u * h0_u * nc_u);
                resampled_f32 = resamp;
                const ry_ctx = MipResampleYCtx{
                    .src = tmp,
                    .dst = resamp,
                    .weights = t_weights,
                    .w = w0,
                    .src_h = img.height,
                    .dst_h = h0,
                    .nc = nc,
                    .wrap_x = opt.wrap_x,
                    .wrap_y = opt.wrap_y,
                };
                if (h0 >= 64 and thread.getNumThreads() > 1) {
                    thread.parallelFor(h0_u, 8, &ry_ctx, mipResampleYRows);
                } else {
                    mipResampleYRows(&ry_ctx, 0, h0_u);
                }
                lv0_src_f32 = resamp;
                lv0_src_u8 = null;
                lv0_src_nc = nc;
            }
        }

        // Build level-0 compact or float buffer
        var level0_data: MIPLevelData = undefined;
        var level0_owned = false;
        errdefer if (level0_owned) freeLevelData(allocator, level0_data);

        const lv0_count = w0_u * h0_u * nc_u;
        if (storage == .f32) {
            if (resampled_f32) |rf| {
                level0_data = .{ .f32 = rf };
                resampled_f32 = null;
                level0_owned = true;
            } else if (img_float_conv != null and lv0_src_nc == nc) {
                level0_data = .{ .f32 = img_float_conv.? };
                img_float_conv = null;
                level0_owned = true;
            } else if (!types.float_as_double and take_ownership and lv0_src_nc == nc and img.pixels_f32 != null) {
                level0_data = .{ .f32 = img.pixels_f32.? };
                img.pixels_f32 = null;
                level0_owned = true;
            } else {
                const buf = try allocator.alloc(Float, lv0_count);
                const src = lv0_src_f32.?;
                if (lv0_src_nc == nc) {
                    @memcpy(buf, src[0..lv0_count]);
                } else {
                    const npix = w0_u * h0_u;
                    const snc_u: usize = @intCast(lv0_src_nc);
                    for (0..npix) |idx| {
                        for (0..nc_u) |c| buf[idx * nc_u + c] = src[idx * snc_u + c];
                    }
                }
                level0_data = .{ .f32 = buf };
                level0_owned = true;
            }
        } else if (storage == .u8 and lv0_src_u8 != null) {
            // Direct u8 power-of-2 fast path: zero f32 expansion, zero copy when transferring ownership!
            if (take_ownership and lv0_src_nc == nc and img.pixels_u8 != null) {
                const moved = img.pixels_u8.?;
                img.pixels_u8 = null;
                level0_data = .{ .u8 = moved };
                lv0_src_u8 = moved;
                level0_owned = true;
            } else {
                const buf = try allocator.alloc(u8, lv0_count);
                const src = lv0_src_u8.?;
                if (lv0_src_nc == nc) {
                    @memcpy(buf, src[0..lv0_count]);
                } else {
                    const npix = w0_u * h0_u;
                    const snc_u: usize = @intCast(lv0_src_nc);
                    for (0..npix) |idx| {
                        for (0..nc_u) |c| buf[idx * nc_u + c] = src[idx * snc_u + c];
                    }
                }
                level0_data = .{ .u8 = buf };
                level0_owned = true;
            }
        } else {
            level0_data = switch (storage) {
                .u8 => .{ .u8 = try allocator.alloc(u8, lv0_count) },
                .f16 => .{ .f16 = try allocator.alloc(u16, lv0_count) },
                .f32 => unreachable,
            };
            level0_owned = true;
            const ectx = MipEncodeCtx{
                .src = lv0_src_f32.?,
                .src_nc = lv0_src_nc,
                .w = w0,
                .h = h0,
                .nc = nc,
                .dst = level0_data,
                .use_linear = use_linear,
                .alpha_ch = alpha_ch,
                .gamma = if (use_gamma) &gamma_table else null,
            };
            if (h0 >= 64 and thread.getNumThreads() > 1) {
                thread.parallelFor(h0_u, 8, &ectx, mipEncodeRows);
            } else {
                mipEncodeRows(&ectx, 0, h0_u);
            }
        }

        // Transfer unquantized temporary scratch buffer ownership for level 0 -> level 1 downsample.
        var scratch: ?[]Float = resampled_f32;
        resampled_f32 = null;
        if (storage != .f32 and scratch == null and img_float_conv != null) {
            scratch = img_float_conv;
            img_float_conv = null;
        }
        defer if (scratch) |b| allocator.free(b);

        const n_levels: usize = if (opt.normal_map) 1 else @intCast(1 + vm.log2Int(@intCast(@max(w0, h0))));
        var levels = try allocator.alloc(MIPLevel, n_levels);
        var built_levels: usize = 0;
        errdefer {
            for (0..built_levels) |lv| freeLevelData(allocator, levels[lv].data);
            allocator.free(levels);
        }

        switch (level0_data) {
            .f32 => |s| mem.adviseHugePages(s),
            .u8 => |s| mem.adviseHugePages(s),
            .f16 => |s| mem.adviseHugePages(s),
        }

        levels[0] = mipMakeLevel(w0, h0, level0_data);
        level0_owned = false;
        built_levels = 1;

        // Keep unquantized pixels for the next level only. Stored U8/Half values
        // must never feed back into the box filter (Image::GeneratePyramid).
        var src_f: ?[]const Float = if (storage == .f32) levels[0].data.f32 else lv0_src_f32;
        var stride: i32 = if (storage == .f32) nc else lv0_src_nc;

        for (1..n_levels) |lv| {
            const prev = &levels[lv - 1];
            const sw = @max(@as(i32, 1), @divTrunc(prev.width, 2));
            const sh = @max(@as(i32, 1), @divTrunc(prev.height, 2));
            const count = @as(usize, @intCast(sw)) * @as(usize, @intCast(sh)) * nc_u;
            const next = try allocator.alloc(Float, count);
            errdefer allocator.free(next);

            const dctx = MipDownsampleCtx{
                .src = src_f,
                .bytes = lv0_src_u8,
                .lut = &mm.u8_lut,
                .dst = next,
                .pw = prev.width,
                .ph = prev.height,
                .stride = stride,
                .sw = sw,
                .nc = nc,
                .alpha_ch = alpha_ch,
            };
            const parallel = (sh >= 64 and thread.getNumThreads() > 1);
            if (parallel) {
                thread.parallelFor(@intCast(sh), 8, &dctx, mipDownsampleRows);
            } else {
                mipDownsampleRows(&dctx, 0, @intCast(sh));
            }

            if (scratch) |old| {
                allocator.free(old);
                scratch = null;
            }
            src_f = next;
            stride = nc;
            lv0_src_u8 = null;

            if (storage == .f32) {
                levels[lv] = mipMakeLevel(sw, sh, .{ .f32 = next });
            } else {
                const cur: MIPLevelData = switch (storage) {
                    .u8 => .{ .u8 = try allocator.alloc(u8, count) },
                    .f16 => .{ .f16 = try allocator.alloc(u16, count) },
                    .f32 => unreachable,
                };
                const ectx = MipEncodeCtx{
                    .src = next,
                    .src_nc = nc,
                    .w = sw,
                    .h = sh,
                    .nc = nc,
                    .dst = cur,
                    .use_linear = use_linear,
                    .alpha_ch = alpha_ch,
                    .gamma = if (use_gamma) &gamma_table else null,
                };
                if (parallel) {
                    thread.parallelFor(@intCast(sh), 8, &ectx, mipEncodeRows);
                } else {
                    mipEncodeRows(&ectx, 0, @intCast(sh));
                }
                scratch = next;
                levels[lv] = mipMakeLevel(sw, sh, cur);
            }
            built_levels = lv + 1;
        }

        if (opt.disable_image_textures and n_levels > 1) {
            const one = try allocator.alloc(MIPLevel, 1);
            const top = n_levels - 1;
            for (0..top) |lv| freeLevelData(allocator, levels[lv].data);
            one[0] = levels[top];
            allocator.free(levels);
            levels = one;
        }

        mm.levels = levels;
        return mm;
    }

    inline fn fetchTexel(self: *const MIPMap, level: usize, x_in: i32, y_in: i32) [4]Float {
        const lv = &self.levels[level];
        var x = x_in;
        var y = y_in;
        if (lv.is_pow2 and self.wrap_x == .repeat and self.wrap_y == .repeat) {
            x = @intCast(@as(u32, @bitCast(x)) & lv.mask_x);
            y = @intCast(@as(u32, @bitCast(y)) & lv.mask_y);
        } else if (!wrapCoord2D(&x, &y, lv.width, lv.height, self.wrap_x, self.wrap_y)) {
            return .{ 0.0, 0.0, 0.0, 0.0 };
        }
        const nc: usize = @intCast(self.n_channels);
        const base = (@as(usize, @intCast(y)) * @as(usize, @intCast(lv.width)) + @as(usize, @intCast(x))) * nc;
        var out: [4]Float = .{ 0.0, 0.0, 0.0, 1.0 };
        switch (lv.data) {
            .u8 => |data_u8| {
                const src = data_u8[base..];
                const ach: i32 = self.alpha_ch;
                for (0..nc) |c| {
                    out[c] = if (@as(i32, @intCast(c)) == ach)
                        @as(Float, @floatFromInt(src[c])) / 255.0
                    else
                        self.u8_lut[src[c]];
                }
            },
            .f16 => |data_f16| {
                const src = data_f16[base..];
                for (0..nc) |c| out[c] = @floatCast(types.halfToF32(src[c]));
            },
            .f32 => |data_f32| {
                const src = data_f32[base..];
                for (0..nc) |c| out[c] = src[c];
            },
        }
        for (nc..4) |c| out[c] = if (c == 3) 1.0 else out[0];
        return out;
    }

    inline fn fetchOne(self: *const MIPMap, lv: *const MIPLevel, x_in: i32, y_in: i32, ch: usize) Float {
        var x = x_in;
        var y = y_in;
        if (lv.is_pow2 and self.wrap_x == .repeat and self.wrap_y == .repeat) {
            x = @intCast(@as(u32, @bitCast(x)) & lv.mask_x);
            y = @intCast(@as(u32, @bitCast(y)) & lv.mask_y);
        } else if (!wrapCoord2D(&x, &y, lv.width, lv.height, self.wrap_x, self.wrap_y)) {
            return 0.0;
        }
        const idx = (@as(usize, @intCast(y)) * @as(usize, @intCast(lv.width)) + @as(usize, @intCast(x))) *
            @as(usize, @intCast(self.n_channels)) + ch;
        return switch (lv.data) {
            .u8 => |data_u8| blk: {
                const v = data_u8[idx];
                break :blk if (@as(i32, @intCast(ch)) == self.alpha_ch)
                    @as(Float, @floatFromInt(v)) / 255.0
                else
                    self.u8_lut[v];
            },
            .f16 => |data_f16| @floatCast(types.halfToF32(data_f16[idx])),
            .f32 => |data_f32| data_f32[idx],
        };
    }

    inline fn fetchFiltered(self: *const MIPMap, ch: i32, level: usize, x: i32, y: i32) [4]Float {
        if (ch >= 0) {
            return .{ self.fetchOne(&self.levels[level], x, y, @intCast(ch)), 0.0, 0.0, 1.0 };
        }
        var tex = self.fetchTexel(level, x, y);
        if (ch == mip_rgb_mean) tex[0] = (tex[0] + tex[1] + tex[2]) / 3.0;
        return tex;
    }

    fn bilerpLevel(self: *const MIPMap, ch: i32, level: usize, st: Vec2) [4]Float {
        var tex = self.bilerpChannels(ch, level, st);
        if (ch == mip_rgb_mean) tex[0] = (tex[0] + tex[1] + tex[2]) / 3.0;
        return tex;
    }

    fn bilerpChannels(self: *const MIPMap, ch: i32, level: usize, st: Vec2) [4]Float {
        const lv = &self.levels[level];
        const s = st.x * @as(Float, @floatFromInt(lv.width)) - 0.5;
        const t = st.y * @as(Float, @floatFromInt(lv.height)) - 0.5;
        const fl_s = m.cfFloor(s);
        const fl_t = m.cfFloor(t);
        const is = safeFloatToI32(fl_s);
        const it = safeFloatToI32(fl_t);
        const ds = s - fl_s;
        const dt = t - fl_t;

        const omx = 1.0 - ds;
        const omy = 1.0 - dt;
        const w00 = omx * omy;
        const w10 = ds * omy;
        const w01 = omx * dt;
        const w11 = ds * dt;

        if (ch >= 0) {
            const i: usize = @intCast(ch);
            const a = self.fetchOne(lv, is, it, i);
            const b = self.fetchOne(lv, is + 1, it, i);
            const c = self.fetchOne(lv, is, it + 1, i);
            const d = self.fetchOne(lv, is + 1, it + 1, i);
            return .{ bilerpReference(w00, w10, w01, w11, a, b, c, d), 0, 0, 1 };
        }

        if (lv.is_pow2 and self.wrap_x == .repeat and self.wrap_y == .repeat and self.storage == .u8) {
            const data_u8 = lv.data.u8;
            const x0: usize = @intCast(@as(u32, @bitCast(is)) & lv.mask_x);
            const x1: usize = @intCast(@as(u32, @bitCast(is +% 1)) & lv.mask_x);
            const y0: usize = @intCast(@as(u32, @bitCast(it)) & lv.mask_y);
            const y1: usize = @intCast(@as(u32, @bitCast(it +% 1)) & lv.mask_y);
            const w: usize = @intCast(lv.width);
            const lut = &self.u8_lut;
            const nc = self.n_channels;
            if (nc == 3 or nc == 4) {
                const stride: usize = @intCast(nc);
                const r0 = data_u8[y0 * w * stride ..];
                const r1 = data_u8[y1 * w * stride ..];
                const p00 = r0[x0 * stride ..];
                const p10 = r0[x1 * stride ..];
                const p01 = r1[x0 * stride ..];
                const p11 = r1[x1 * stride ..];
                var out: [4]Float = .{ 0, 0, 0, 1 };
                for (0..stride) |k| {
                    out[k] = if (k == 3 and self.alpha_ch == 3)
                        bilerpReference(
                            w00,
                            w10,
                            w01,
                            w11,
                            @as(Float, @floatFromInt(p00[k])) / 255,
                            @as(Float, @floatFromInt(p10[k])) / 255,
                            @as(Float, @floatFromInt(p01[k])) / 255,
                            @as(Float, @floatFromInt(p11[k])) / 255,
                        )
                    else
                        bilerpReference(w00, w10, w01, w11, lut[p00[k]], lut[p10[k]], lut[p01[k]], lut[p11[k]]);
                }
                return out;
            }
            if (nc == 1) {
                const r0 = data_u8[y0 * w ..];
                const r1 = data_u8[y1 * w ..];
                const v = bilerpReference(w00, w10, w01, w11, lut[r0[x0]], lut[r0[x1]], lut[r1[x0]], lut[r1[x1]]);
                return .{ v, v, v, 1.0 };
            }
        }

        const t00 = self.fetchTexel(level, is, it);
        const t10 = self.fetchTexel(level, is + 1, it);
        const t01 = self.fetchTexel(level, is, it + 1);
        const t11 = self.fetchTexel(level, is + 1, it + 1);
        var out: [4]Float = undefined;
        for (0..4) |c| out[c] = bilerpReference(w00, w10, w01, w11, t00[c], t10[c], t01[c], t11[c]);
        return out;
    }

    fn pointLevel(self: *const MIPMap, ch: i32, level: usize, st: Vec2) [4]Float {
        const lv = &self.levels[level];
        const is = roundTexelIndex(st.x * @as(Float, @floatFromInt(lv.width)) - 0.5);
        const it = roundTexelIndex(st.y * @as(Float, @floatFromInt(lv.height)) - 0.5);
        return self.fetchFiltered(ch, level, is, it);
    }

    fn ewaLevel(self: *const MIPMap, ch: i32, level: usize, st: Vec2, dst0: Vec2, dst1: Vec2) [4]Float {
        // Strict IEEE-754 arithmetic (no FMA contraction): matches pbrt-v4 & c/ #pragma STDC FP_CONTRACT OFF.
        if (level >= self.levels.len) {
            return self.fetchFiltered(ch, self.levels.len - 1, 0, 0);
        }
        const lv = &self.levels[level];
        const fw: Float = @floatFromInt(lv.width);
        const fh: Float = @floatFromInt(lv.height);
        const s = st.x * fw - 0.5;
        const t = st.y * fh - 0.5;
        const d0x = dst0.x * fw;
        const d0y = dst0.y * fh;
        const d1x = dst1.x * fw;
        const d1y = dst1.y * fh;

        var A = d0y * d0y + d1y * d1y + 1.0;
        var B = -2.0 * (d0x * d0y + d1x * d1y);
        var C = d0x * d0x + d1x * d1x + 1.0;
        const det = A * C - B * B * 0.25;
        if (det <= 0.0 or !m.cfIsfinite(det)) {
            return self.bilerpLevel(ch, level, st);
        }
        const inv_f = 1.0 / det;
        A *= inv_f;
        B *= inv_f;
        C *= inv_f;

        const d = -B * B + 4.0 * A * C;
        if (!(d > 0.0) or !m.cfIsfinite(d)) {
            return self.bilerpLevel(ch, level, st);
        }
        const inv_d = 1.0 / d;
        const u_sqrt = 2.0 * inv_d * m.cfSafeSqrt(d * C);
        const v_sqrt = 2.0 * inv_d * m.cfSafeSqrt(A * d);
        const s0 = safeFloatToI32(m.cfCeil(s - u_sqrt));
        const s1 = safeFloatToI32(m.cfFloor(s + u_sqrt));
        const t0 = safeFloatToI32(m.cfCeil(t - v_sqrt));
        const t1 = safeFloatToI32(m.cfFloor(t + v_sqrt));

        var sum: [4]Float = .{ 0.0, 0.0, 0.0, 0.0 };
        var sum_wts: Float = 0.0;
        const lut_size_f: Float = @floatFromInt(mip_ewa_lut_size);

        if (lv.is_pow2 and self.wrap_x == .repeat and self.wrap_y == .repeat and
            self.storage == .u8 and self.n_channels == 3)
        {
            const data_u8 = lv.data.u8;
            const mx = lv.mask_x;
            const my = lv.mask_y;
            const w3 = @as(usize, @intCast(lv.width)) * 3;
            const lut = &self.u8_lut;
            var s0_c: Float = 0.0;
            var s1_c: Float = 0.0;
            var s2_c: Float = 0.0;
            var it = t0;
            while (it <= t1) : (it += 1) {
                const tt = @as(Float, @floatFromInt(it)) - t;
                const row_idx: usize = @intCast(@as(u32, @bitCast(it)) & my);
                const row = data_u8[row_idx * w3 ..];
                var is = s0;
                while (is <= s1) : (is += 1) {
                    const ss = @as(Float, @floatFromInt(is)) - s;
                    const r2 = A * (ss * ss) + B * ss * tt + C * (tt * tt);
                    if (r2 < 1.0) {
                        const idx_i = std.math.clamp(safeFloatToI32(r2 * lut_size_f), 0, @as(i32, @intCast(mip_ewa_lut_size - 1)));
                        const wt = ewa_lut[@intCast(idx_i)];
                        const col_idx: usize = @intCast(@as(u32, @bitCast(is)) & mx);
                        const p = row[col_idx * 3 ..];
                        if (ch >= 0) {
                            s0_c += wt * lut[p[@intCast(ch)]];
                        } else if (ch == mip_rgb_mean) {
                            s0_c += wt * ((lut[p[0]] + lut[p[1]] + lut[p[2]]) / 3.0);
                        } else {
                            s0_c += wt * lut[p[0]];
                            s1_c += wt * lut[p[1]];
                            s2_c += wt * lut[p[2]];
                        }
                        sum_wts += wt;
                    }
                }
            }
            if (sum_wts > 0.0) {
                return .{ s0_c / sum_wts, s1_c / sum_wts, s2_c / sum_wts, 1.0 };
            }
            return self.bilerpLevel(ch, level, st);
        }

        var it = t0;
        while (it <= t1) : (it += 1) {
            const tt = @as(Float, @floatFromInt(it)) - t;
            var is = s0;
            while (is <= s1) : (is += 1) {
                const ss = @as(Float, @floatFromInt(is)) - s;
                const r2 = A * (ss * ss) + B * ss * tt + C * (tt * tt);
                if (r2 < 1.0) {
                    const idx_i = std.math.clamp(safeFloatToI32(r2 * lut_size_f), 0, @as(i32, @intCast(mip_ewa_lut_size - 1)));
                    const wt = ewa_lut[@intCast(idx_i)];
                    const tex = self.fetchFiltered(ch, level, is, it);
                    const count: usize = if (ch == mip_rgba) 4 else 1;
                    for (0..count) |c| sum[c] += wt * tex[c];
                    sum_wts += wt;
                }
            }
        }
        if (sum_wts > 0.0) {
            return .{ sum[0] / sum_wts, sum[1] / sum_wts, sum[2] / sum_wts, sum[3] / sum_wts };
        }
        return self.bilerpLevel(ch, level, st);
    }

    fn lookupRaw(self: *const MIPMap, ch: i32, st: Vec2, dst0_in: Vec2, dst1_in: Vec2) [4]Float {
        if (self.levels.len == 0) return .{ 0.0, 0.0, 0.0, 1.0 };
        const n_levels: i32 = @intCast(self.levels.len);

        if (self.filter_mode != .ewa) {
            // Exact pbrt-v4 MIPMap::Filter non-EWA level selection (factor of 2 * max derivative)
            const width = 2.0 * types.fmax(
                types.fmax(m.cfFabs(dst0_in.x), m.cfFabs(dst0_in.y)),
                types.fmax(m.cfFabs(dst1_in.x), m.cfFabs(dst1_in.y)),
            );
            const level = mipLevel(n_levels, types.fmax(width, 1e-8));
            if (level >= @as(Float, @floatFromInt(n_levels - 1))) {
                return self.fetchFiltered(ch, self.levels.len - 1, 0, 0);
            }
            const i_level: usize = @intCast(@max(@as(i32, 0), safeFloatToI32(m.cfFloor(level))));
            switch (self.filter_mode) {
                .point => return self.pointLevel(ch, i_level, st),
                .bilinear => return self.bilerpLevel(ch, i_level, st),
                .trilinear => {
                    if (!(level > 0.0)) return self.bilerpLevel(ch, 0, st);
                    const delta = level - @as(Float, @floatFromInt(i_level));
                    const a = self.bilerpLevel(ch, i_level, st);
                    const b = self.bilerpLevel(ch, i_level + 1, st);
                    var out: [4]Float = .{ 0.0, 0.0, 0.0, 1.0 };
                    const cnt: usize = if (ch == mip_rgba) 4 else 1;
                    for (0..cnt) |c| out[c] = types.flerp(delta, a[c], b[c]);
                    return out;
                },
                .ewa => unreachable,
            }
        }

        // FilterMode.ewa
        var dst0 = dst0_in;
        var dst1 = dst1_in;
        if (dst0.lenSq() < dst1.lenSq()) {
            const tmp = dst0;
            dst0 = dst1;
            dst1 = tmp;
        }
        const major_len = dst0.len();
        var minor_len = dst1.len();
        if (minor_len * self.max_anisotropy < major_len and minor_len > 0.0) {
            const sc = major_len / (minor_len * self.max_anisotropy);
            dst1 = dst1.scale(sc);
            minor_len *= sc;
        }
        if (minor_len == 0.0) {
            return self.bilerpLevel(ch, 0, st);
        }
        const lod = types.fmax(0.0, mipLevel(n_levels, minor_len));
        const i_lod_i = safeFloatToI32(m.cfFloor(lod));
        const i_lod: usize = @intCast(@max(@as(i32, 0), i_lod_i));
        const delta = lod - @as(Float, @floatFromInt(i_lod));
        const a = self.ewaLevel(ch, i_lod, st, dst0, dst1);
        const b = self.ewaLevel(ch, i_lod + 1, st, dst0, dst1);
        var out: [4]Float = .{ 0.0, 0.0, 0.0, 1.0 };
        const cnt: usize = if (ch == mip_rgba) 4 else 1;
        for (0..cnt) |c| out[c] = types.flerp(delta, a[c], b[c]);
        return out;
    }

    /// Raw multi-channel lookup (applies scale & invert to RGB/gray, preserves linear alpha in [3]).
    pub fn lookupRgba(self: *const MIPMap, st: Vec2, dst0: Vec2, dst1: Vec2) [4]Float {
        var out = self.lookupRaw(mip_rgba, st, dst0, dst1);
        if (self.n_channels == 1) {
            const v = applyScaleInvert(out[0], self.scale, self.invert);
            return .{ v, v, v, 1.0 };
        } else if (self.n_channels == 2) {
            const v = applyScaleInvert(out[0], self.scale, self.invert);
            const a = out[1];
            return .{ v, v, v, a };
        } else {
            for (0..3) |c| out[c] = applyScaleInvert(out[c], self.scale, self.invert);
            // Preserve linear alpha in out[3] (1.0 for 3-ch)
            return out;
        }
    }

    pub fn lookupRgb(self: *const MIPMap, st: Vec2, dst0: Vec2, dst1: Vec2) Vec3 {
        const rgba = self.lookupRgba(st, dst0, dst1);
        return Vec3.init(rgba[0], rgba[1], rgba[2]);
    }

    pub fn lookupFloat(self: *const MIPMap, st: Vec2, dst0: Vec2, dst1: Vec2) Float {
        return self.lookupChannel(st, dst0, dst1, .auto);
    }

    pub fn lookupChannel(self: *const MIPMap, st: Vec2, dst0: Vec2, dst1: Vec2, ch_enum: TexChannel) Float {
        const nc = self.n_channels;
        if (ch_enum == .y and nc >= 3) {
            const tex = self.lookupRaw(mip_rgba, st, dst0, dst1);
            const v = 0.212671 * tex[0] + 0.715160 * tex[1] + 0.072169 * tex[2];
            return applyScaleInvert(v, self.scale, self.invert);
        }
        const alpha = (ch_enum == .a and nc > 1);
        if (alpha and nc == 3) return 1.0;
        var ch: i32 = @backingInt(ch_enum);
        if (alpha) {
            ch = nc - 1;
        } else if (ch_enum == .auto) {
            ch = if (self.has_alpha) nc - 1 else if (nc >= 3) mip_rgb_mean else 0;
        } else if (ch >= nc) {
            ch = 0;
        }
        const tex = self.lookupRaw(ch, st, dst0, dst1);
        return if (alpha) tex[0] else applyScaleInvert(tex[0], self.scale, self.invert);
    }

    /// Alpha mask lookup (channel 3 for RGBA, channel 1 for YA, channel 0 for Y, avg for RGB).
    pub fn lookupAlpha(self: *const MIPMap, st: Vec2) Float {
        if (self.levels.len == 0) return 1.0;
        const nc = self.n_channels;
        const raw = self.bilerpLevel(if (nc == 3) mip_rgb_mean else nc - 1, 0, st);
        return if (nc == 4 or nc == 2) raw[0] else applyScaleInvert(raw[0], self.scale, self.invert);
    }

    /// CRITICAL parity fix: direct level-0 Bilerp lookup (NEVER MIP-blurred) for normal maps!
    pub fn lookupNormal(self: *const MIPMap, st: Vec2) Vec3 {
        if (self.levels.len == 0) return Vec3.init(0.5, 0.5, 1.0);
        // NormalMap uses Image::BilerpChannel, not a fused MIP filter.
        const lv = &self.levels[0];
        const x = st.x * @as(Float, @floatFromInt(lv.width)) - 0.5;
        const y = st.y * @as(Float, @floatFromInt(lv.height)) - 0.5;
        const ix = safeFloatToI32(m.cfFloor(x));
        const iy = safeFloatToI32(m.cfFloor(y));
        const dx = x - m.cfFloor(x);
        const dy = y - m.cfFloor(y);
        const sx = 1.0 - dx;
        const sy = 1.0 - dy;
        const a = self.fetchTexel(0, ix, iy);
        const b = self.fetchTexel(0, ix + 1, iy);
        const c = self.fetchTexel(0, ix, iy + 1);
        const d = self.fetchTexel(0, ix + 1, iy + 1);
        var rgb: [3]Float = undefined;
        inline for (0..3) |i| {
            rgb[i] = sx * sy * a[i] + dx * sy * b[i] + sx * dy * c[i] + dx * dy * d[i];
        }
        return Vec3.init(rgb[0], rgb[1], rgb[2]);
    }
};

// ============================================================================
// 4. Texture Coordinate Mappings (2D & 3D) and Evaluation Context
// ============================================================================

pub const TexEvalContext = struct {
    p: Vec3 = .{},
    dpdx: Vec3 = .{},
    dpdy: Vec3 = .{},
    n: Vec3 = .{},
    uv: Vec2 = .{},
    dudx: Float = 0.0,
    dvdx: Float = 0.0,
    dudy: Float = 0.0,
    dvdy: Float = 0.0,
    face_index: i32 = 0,

    pub inline fn fromSurfaceInteraction(si: *const SurfaceInteraction) TexEvalContext {
        return .{
            .p = si.p,
            .dpdx = si.dpdx,
            .dpdy = si.dpdy,
            .n = si.n, // DirectionMix uses the geometric normal even on smooth surfaces.
            .uv = si.uv,
            .dudx = si.dudx,
            .dvdx = si.dvdx,
            .dudy = si.dudy,
            .dvdy = si.dvdy,
            .face_index = si.face_index,
        };
    }
};

pub const TexCoord2D = struct {
    st: Vec2,
    dstdx: Vec2,
    dstdy: Vec2,
};

pub const TexCoord3D = struct {
    p: Vec3,
    dpdx: Vec3,
    dpdy: Vec3,
};

pub const Mapping2DKind = enum(u8) {
    uv = 0,
    spherical = 1,
    cylindrical = 2,
    planar = 3,
};

pub const TexMapping2D = struct {
    kind: Mapping2DKind = .uv,
    su: Float = 1.0,
    sv: Float = 1.0,
    du: Float = 0.0,
    dv: Float = 0.0,
    texture_from_render: Transform = Transform.identity(),
    vs: Vec3 = .{},
    vt: Vec3 = .{},
    ds: Float = 0.0,
    dt: Float = 0.0,

    pub inline fn uv(su: Float, sv: Float, du: Float, dv: Float) TexMapping2D {
        return .{
            .kind = .uv,
            .su = su,
            .sv = sv,
            .du = du,
            .dv = dv,
            .texture_from_render = Transform.identity(),
        };
    }

    pub inline fn spherical(texture_from_render: Transform) TexMapping2D {
        return .{
            .kind = .spherical,
            .texture_from_render = texture_from_render,
        };
    }

    pub inline fn cylindrical(texture_from_render: Transform) TexMapping2D {
        return .{
            .kind = .cylindrical,
            .texture_from_render = texture_from_render,
        };
    }

    pub inline fn planar(vs: Vec3, vt: Vec3, ds: Float, dt: Float) TexMapping2D {
        return .{
            .kind = .planar,
            .texture_from_render = Transform.identity(),
            .vs = vs,
            .vt = vt,
            .ds = ds,
            .dt = dt,
        };
    }

    pub fn eval(self: *const TexMapping2D, ctx: *const TexEvalContext) TexCoord2D {
        if (self.kind == .uv) return .{
            .st = Vec2.init(self.su * ctx.uv.x + self.du, self.sv * ctx.uv.y + self.dv),
            .dstdx = Vec2.init(self.su * ctx.dudx, self.sv * ctx.dvdx),
            .dstdy = Vec2.init(self.su * ctx.dudy, self.sv * ctx.dvdy),
        };

        const p = self.texture_from_render.applyPoint(ctx.p);
        const dx = self.texture_from_render.applyVec(ctx.dpdx);
        const dy = self.texture_from_render.applyVec(ctx.dpdy);
        var st: Vec2 = undefined;
        var ds: Vec3 = undefined;
        var dt: Vec3 = undefined;
        if (self.kind == .planar) {
            ds = self.vs;
            dt = self.vt;
            st = Vec2.init(self.ds + Vec3.dot(p, ds), self.dt + Vec3.dot(p, dt));
        } else {
            // Differentiate the angle across its seam. On the axis there is
            // no defined azimuth, so use a zero angular footprint.
            const r2 = p.x * p.x + p.y * p.y;
            const denom = 2 * types.pi * r2;
            const azimuth = if (r2 > 0) Vec3.init(-p.y / denom, p.x / denom, 0) else Vec3.zero();
            if (self.kind == .cylindrical) {
                st = Vec2.init((types.pi + m.cfAtan2(p.y, p.x)) * types.inv_2pi, p.z);
                ds = azimuth;
                dt = Vec3.init(0, 0, 1);
            } else {
                // The sphere uses theta for s and phi for t.
                const v = p.norm();
                st = Vec2.init(vm.sphericalTheta(v) * types.inv_pi, vm.sphericalPhi(v) * types.inv_2pi);
                ds = .{};
                dt = azimuth;
                if (r2 > 0) {
                    const r = m.cfSqrt(r2);
                    const scale = 1.0 / (types.pi * (r2 + p.z * p.z));
                    ds = Vec3.init(p.x * p.z / r, p.y * p.z / r, -r).scale(scale);
                }
            }
        }
        return .{
            .st = st,
            .dstdx = Vec2.init(Vec3.dot(ds, dx), Vec3.dot(dt, dx)),
            .dstdy = Vec2.init(Vec3.dot(ds, dy), Vec3.dot(dt, dy)),
        };
    }
};

pub const TexMapping3D = struct {
    is_identity: bool = true,
    texture_from_render: Transform = Transform.identity(),

    pub inline fn identity() TexMapping3D {
        return .{ .is_identity = true, .texture_from_render = Transform.identity() };
    }

    pub inline fn fromTransform(texture_from_render: Transform) TexMapping3D {
        return .{ .is_identity = false, .texture_from_render = texture_from_render };
    }

    pub inline fn eval(self: *const TexMapping3D, ctx: *const TexEvalContext) TexCoord3D {
        if (self.is_identity) {
            return .{ .p = ctx.p, .dpdx = ctx.dpdx, .dpdy = ctx.dpdy };
        }
        return .{
            .p = self.texture_from_render.applyPoint(ctx.p),
            .dpdx = self.texture_from_render.applyVec(ctx.dpdx),
            .dpdy = self.texture_from_render.applyVec(ctx.dpdy),
        };
    }
};

// ============================================================================
// 5. Unified TextureStore (13 Float + 13 Spectrum Tagged Texture Nodes)
// ============================================================================

pub const TexKind = enum(u8) {
    constant = 0,
    scale = 1,
    mix = 2,
    direction_mix = 3,
    bilerp = 4,
    checkerboard = 5,
    dots = 6,
    fbm = 7,
    wrinkled = 8,
    windy = 9,
    marble = 10,
    imagemap = 11,
    ptex = 12,
};

pub const RgbSpecType = enum(u8) {
    albedo = 0,
    unbounded = 1,
    illuminant = 2,
};

pub const CheckerAA = enum(u8) {
    none = 0,
    closed_form = 1,
};

pub const FloatTex = union(TexKind) {
    constant: Float,
    scale: struct { tex_a: i32, tex_b: i32 },
    mix: struct { tex1: i32, tex2: i32, amount: i32 },
    direction_mix: struct { tex1: i32, tex2: i32, dir: Vec3 },
    bilerp: struct { map2d: TexMapping2D, v00: Float, v01: Float, v10: Float, v11: Float },
    checkerboard: struct {
        is_3d: bool,
        aa: CheckerAA,
        map2d: TexMapping2D,
        map3d: TexMapping3D,
        tex1: i32,
        tex2: i32,
    },
    dots: struct { map2d: TexMapping2D, inside: i32, outside: i32 },
    fbm: struct { map3d: TexMapping3D, octaves: i32, omega: Float },
    wrinkled: struct { map3d: TexMapping3D, octaves: i32, omega: Float },
    windy: struct { map3d: TexMapping3D },
    marble: struct { map3d: TexMapping3D, octaves: i32, omega: Float, scale: Float, variation: Float },
    imagemap: struct { map2d: TexMapping2D, mipmap_id: i32, channel: TexChannel, scale: Float, invert: bool },
    ptex: struct { ptex_id: i32, scale: Float },
};

pub const SpecTex = union(TexKind) {
    constant: PbrtSpectrum,
    scale: struct { scale_float_id: i32, spec_tex_id: i32 },
    mix: struct { tex1: i32, tex2: i32, amount: i32 },
    direction_mix: struct { tex1: i32, tex2: i32, dir: Vec3 },
    bilerp: struct { map2d: TexMapping2D, t00: i32, t01: i32, t10: i32, t11: i32 },
    checkerboard: struct {
        is_3d: bool,
        aa: CheckerAA,
        map2d: TexMapping2D,
        map3d: TexMapping3D,
        tex1: i32,
        tex2: i32,
    },
    dots: struct { map2d: TexMapping2D, inside: i32, outside: i32 },
    fbm: struct { map3d: TexMapping3D, octaves: i32, omega: Float },
    wrinkled: struct { map3d: TexMapping3D, octaves: i32, omega: Float },
    windy: struct { map3d: TexMapping3D },
    marble: struct { map3d: TexMapping3D, octaves: i32, omega: Float, scale: Float, variation: Float },
    imagemap: struct { map2d: TexMapping2D, mipmap_id: i32, spec_type: RgbSpecType, scale: Float, invert: bool },
    ptex: struct { ptex_id: i32, spec_type: RgbSpecType, cs_id: ColorSpaceId, scale: Float },
};

/// Direct BVH alpha-mask callback contract matching c/src/core/texture.h.
pub const AlphaEvalFn = *const fn (store_ctx: ?*anyopaque, alpha_tex_id: i32, uv: Vec2, face_index: i32) Float;

pub fn evalAlphaCallback(store_ctx: ?*anyopaque, alpha_tex_id: i32, uv: Vec2, face_index: i32) Float {
    const raw = store_ctx orelse return 1.0;
    const store: *const TextureStore = @ptrCast(@alignCast(raw));
    return store.evalAlpha(alpha_tex_id, uv, face_index);
}

pub const TextureStore = struct {
    float_texs: std.ArrayList(FloatTex) = .empty,
    spec_texs: std.ArrayList(SpecTex) = .empty,
    mipmaps: std.ArrayList(MIPMap) = .empty,
    ptexs: std.ArrayList(*codec.PtexTexture) = .empty,

    pub fn init() TextureStore {
        return .{};
    }

    pub fn deinit(self: *TextureStore, allocator: std.mem.Allocator) void {
        for (self.spec_texs.items) |*st| {
            if (st.* == .constant) st.constant.deinit(allocator);
        }
        for (self.mipmaps.items) |*mm| mm.deinit(allocator);
        for (self.ptexs.items) |ptx| ptx.deinit();
        self.float_texs.deinit(allocator);
        self.spec_texs.deinit(allocator);
        self.mipmaps.deinit(allocator);
        self.ptexs.deinit(allocator);
    }

    // ---- Resource registration (store takes ownership and frees on deinit) ----

    pub fn addMipmap(self: *TextureStore, allocator: std.mem.Allocator, mm: MIPMap) !i32 {
        const id: i32 = @intCast(self.mipmaps.items.len);
        try self.mipmaps.append(allocator, mm);
        return id;
    }

    pub fn loadMipmap(self: *TextureStore, allocator: std.mem.Allocator, path: []const u8, opt: MIPMapOptions) !i32 {
        var mm = try MIPMap.initFromFile(allocator, path, opt);
        errdefer mm.deinit(allocator);
        return self.addMipmap(allocator, mm);
    }

    pub fn addPtex(self: *TextureStore, allocator: std.mem.Allocator, ptx: *codec.PtexTexture) !i32 {
        const id: i32 = @intCast(self.ptexs.items.len);
        try self.ptexs.append(allocator, ptx);
        return id;
    }

    pub fn loadPtex(self: *TextureStore, allocator: std.mem.Allocator, path: []const u8) !i32 {
        const ptx = try codec.PtexTexture.open(allocator, path);
        errdefer ptx.deinit();
        return self.addPtex(allocator, ptx);
    }

    pub fn getMipmap(self: *const TextureStore, mipmap_id: i32) ?*const MIPMap {
        if (mipmap_id < 0) return null;
        const idx: usize = @intCast(mipmap_id);
        if (idx >= self.mipmaps.items.len) return null;
        return &self.mipmaps.items[idx];
    }

    pub fn getPtex(self: *const TextureStore, ptex_id: i32) ?*const codec.PtexTexture {
        if (ptex_id < 0) return null;
        const idx: usize = @intCast(ptex_id);
        if (idx >= self.ptexs.items.len) return null;
        return self.ptexs.items[idx];
    }

    fn pushFloatTex(self: *TextureStore, allocator: std.mem.Allocator, tex: FloatTex) !i32 {
        const id: i32 = @intCast(self.float_texs.items.len);
        try self.float_texs.append(allocator, tex);
        return id;
    }

    fn pushSpecTex(self: *TextureStore, allocator: std.mem.Allocator, tex: SpecTex) !i32 {
        const id: i32 = @intCast(self.spec_texs.items.len);
        try self.spec_texs.append(allocator, tex);
        return id;
    }

    // ---- Float texture constructors (all 13 kinds, return tex_id >= 0) ----

    pub fn addFloatConstant(self: *TextureStore, allocator: std.mem.Allocator, val: Float) !i32 {
        return self.pushFloatTex(allocator, .{ .constant = val });
    }

    pub fn addFloatScale(self: *TextureStore, allocator: std.mem.Allocator, tex_a: i32, tex_b: i32) !i32 {
        return self.pushFloatTex(allocator, .{ .scale = .{ .tex_a = tex_a, .tex_b = tex_b } });
    }

    pub fn addFloatMix(self: *TextureStore, allocator: std.mem.Allocator, tex1: i32, tex2: i32, amount_id: i32) !i32 {
        return self.pushFloatTex(allocator, .{ .mix = .{ .tex1 = tex1, .tex2 = tex2, .amount = amount_id } });
    }

    pub fn addFloatDirectionMix(self: *TextureStore, allocator: std.mem.Allocator, tex1: i32, tex2: i32, dir: Vec3) !i32 {
        return self.pushFloatTex(allocator, .{ .direction_mix = .{ .tex1 = tex1, .tex2 = tex2, .dir = dir.norm() } });
    }

    pub fn addFloatBilerp(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, v00: Float, v01: Float, v10: Float, v11: Float) !i32 {
        return self.pushFloatTex(allocator, .{ .bilerp = .{ .map2d = map2d, .v00 = v00, .v01 = v01, .v10 = v10, .v11 = v11 } });
    }

    pub fn addFloatCheckerboard2D(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, tex1: i32, tex2: i32, aa: CheckerAA) !i32 {
        return self.pushFloatTex(allocator, .{ .checkerboard = .{
            .is_3d = false,
            .aa = aa,
            .map2d = map2d,
            .map3d = TexMapping3D.identity(),
            .tex1 = tex1,
            .tex2 = tex2,
        } });
    }

    pub fn addFloatCheckerboard3D(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, tex1: i32, tex2: i32) !i32 {
        return self.pushFloatTex(allocator, .{ .checkerboard = .{
            .is_3d = true,
            .aa = .closed_form,
            .map2d = TexMapping2D.uv(1.0, 1.0, 0.0, 0.0),
            .map3d = map3d,
            .tex1 = tex1,
            .tex2 = tex2,
        } });
    }

    pub fn addFloatDots(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, inside_id: i32, outside_id: i32) !i32 {
        return self.pushFloatTex(allocator, .{ .dots = .{ .map2d = map2d, .inside = inside_id, .outside = outside_id } });
    }

    pub fn addFloatFbm(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, octaves: i32, omega: Float) !i32 {
        return self.pushFloatTex(allocator, .{ .fbm = .{ .map3d = map3d, .octaves = octaves, .omega = omega } });
    }

    pub fn addFloatWrinkled(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, octaves: i32, omega: Float) !i32 {
        return self.pushFloatTex(allocator, .{ .wrinkled = .{ .map3d = map3d, .octaves = octaves, .omega = omega } });
    }

    pub fn addFloatWindy(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D) !i32 {
        return self.pushFloatTex(allocator, .{ .windy = .{ .map3d = map3d } });
    }

    pub fn addFloatMarble(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, octaves: i32, omega: Float, scale: Float, variation: Float) !i32 {
        return self.pushFloatTex(allocator, .{ .marble = .{
            .map3d = map3d,
            .octaves = octaves,
            .omega = omega,
            .scale = scale,
            .variation = variation,
        } });
    }

    pub fn addFloatImageMap(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, mipmap_id: i32, channel: TexChannel, scale: Float, invert: bool) !i32 {
        return self.pushFloatTex(allocator, .{ .imagemap = .{
            .map2d = map2d,
            .mipmap_id = mipmap_id,
            .channel = channel,
            .scale = scale,
            .invert = invert,
        } });
    }

    pub fn addFloatPtex(self: *TextureStore, allocator: std.mem.Allocator, ptex_id: i32, scale: Float) !i32 {
        return self.pushFloatTex(allocator, .{ .ptex = .{ .ptex_id = ptex_id, .scale = scale } });
    }

    // ---- Spectrum texture constructors (all 13 kinds, return tex_id >= 0) ----

    pub fn addSpecConstant(self: *TextureStore, allocator: std.mem.Allocator, s: PbrtSpectrum) !i32 {
        return self.pushSpecTex(allocator, .{ .constant = s });
    }

    pub fn addSpecScale(self: *TextureStore, allocator: std.mem.Allocator, scale_float_id: i32, spec_tex_id: i32) !i32 {
        // Keep the product outside the image's inversion and RGB conversion.
        return self.pushSpecTex(allocator, .{ .scale = .{ .scale_float_id = scale_float_id, .spec_tex_id = spec_tex_id } });
    }

    pub fn addSpecMix(self: *TextureStore, allocator: std.mem.Allocator, tex1: i32, tex2: i32, amount_float_id: i32) !i32 {
        return self.pushSpecTex(allocator, .{ .mix = .{ .tex1 = tex1, .tex2 = tex2, .amount = amount_float_id } });
    }

    pub fn addSpecDirectionMix(self: *TextureStore, allocator: std.mem.Allocator, tex1: i32, tex2: i32, dir: Vec3) !i32 {
        return self.pushSpecTex(allocator, .{ .direction_mix = .{ .tex1 = tex1, .tex2 = tex2, .dir = dir.norm() } });
    }

    pub fn addSpecBilerp(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, t00: i32, t01: i32, t10: i32, t11: i32) !i32 {
        return self.pushSpecTex(allocator, .{ .bilerp = .{ .map2d = map2d, .t00 = t00, .t01 = t01, .t10 = t10, .t11 = t11 } });
    }

    pub fn addSpecCheckerboard2D(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, tex1: i32, tex2: i32, aa: CheckerAA) !i32 {
        return self.pushSpecTex(allocator, .{ .checkerboard = .{
            .is_3d = false,
            .aa = aa,
            .map2d = map2d,
            .map3d = TexMapping3D.identity(),
            .tex1 = tex1,
            .tex2 = tex2,
        } });
    }

    pub fn addSpecCheckerboard3D(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, tex1: i32, tex2: i32) !i32 {
        return self.pushSpecTex(allocator, .{ .checkerboard = .{
            .is_3d = true,
            .aa = .closed_form,
            .map2d = TexMapping2D.uv(1.0, 1.0, 0.0, 0.0),
            .map3d = map3d,
            .tex1 = tex1,
            .tex2 = tex2,
        } });
    }

    pub fn addSpecDots(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, inside_id: i32, outside_id: i32) !i32 {
        return self.pushSpecTex(allocator, .{ .dots = .{ .map2d = map2d, .inside = inside_id, .outside = outside_id } });
    }

    pub fn addSpecFbm(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, octaves: i32, omega: Float) !i32 {
        return self.pushSpecTex(allocator, .{ .fbm = .{ .map3d = map3d, .octaves = octaves, .omega = omega } });
    }

    pub fn addSpecWrinkled(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, octaves: i32, omega: Float) !i32 {
        return self.pushSpecTex(allocator, .{ .wrinkled = .{ .map3d = map3d, .octaves = octaves, .omega = omega } });
    }

    pub fn addSpecWindy(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D) !i32 {
        return self.pushSpecTex(allocator, .{ .windy = .{ .map3d = map3d } });
    }

    pub fn addSpecMarble(self: *TextureStore, allocator: std.mem.Allocator, map3d: TexMapping3D, octaves: i32, omega: Float, scale: Float, variation: Float) !i32 {
        return self.pushSpecTex(allocator, .{ .marble = .{
            .map3d = map3d,
            .octaves = octaves,
            .omega = omega,
            .scale = scale,
            .variation = variation,
        } });
    }

    pub fn addSpecImageMap(self: *TextureStore, allocator: std.mem.Allocator, map2d: TexMapping2D, mipmap_id: i32, spec_type: RgbSpecType, scale: Float, invert: bool) !i32 {
        return self.pushSpecTex(allocator, .{ .imagemap = .{
            .map2d = map2d,
            .mipmap_id = mipmap_id,
            .spec_type = spec_type,
            .scale = scale,
            .invert = invert,
        } });
    }

    pub fn addSpecPtex(self: *TextureStore, allocator: std.mem.Allocator, ptex_id: i32, spec_type: RgbSpecType, cs_id: ColorSpaceId, scale: Float) !i32 {
        return self.pushSpecTex(allocator, .{ .ptex = .{
            .ptex_id = ptex_id,
            .spec_type = spec_type,
            .cs_id = cs_id,
            .scale = scale,
        } });
    }

    // ---- Texture evaluation ----

    pub fn evalFloat(self: *const TextureStore, tex_id: i32, ctx: *const TexEvalContext) Float {
        if (tex_id < 0) return 0.0;
        const idx: usize = @intCast(tex_id);
        if (idx >= self.float_texs.items.len) return 0.0;
        switch (self.float_texs.items[idx]) {
            .constant => |v| return v,
            .scale => |sc| {
                const b = self.evalFloat(sc.tex_b, ctx);
                if (b == 0.0) return 0.0;
                return self.evalFloat(sc.tex_a, ctx) * b;
            },
            .mix => |mx| {
                const amt = self.evalFloat(mx.amount, ctx);
                const v1 = if (amt != 1.0) self.evalFloat(mx.tex1, ctx) else 0.0;
                const v2 = if (amt != 0.0) self.evalFloat(mx.tex2, ctx) else 0.0;
                return (1.0 - amt) * v1 + amt * v2;
            },
            .direction_mix => |dm| {
                const amt = Vec3.absDotNormal(dm.dir, ctx.n);
                const v1 = if (amt != 0.0) self.evalFloat(dm.tex1, ctx) else 0.0;
                const v2 = if (amt != 1.0) self.evalFloat(dm.tex2, ctx) else 0.0;
                return amt * v1 + (1.0 - amt) * v2;
            },
            .bilerp => |bl| {
                const c2 = bl.map2d.eval(ctx);
                return (1.0 - c2.st.x) * (1.0 - c2.st.y) * bl.v00 +
                    c2.st.x * (1.0 - c2.st.y) * bl.v10 +
                    (1.0 - c2.st.x) * c2.st.y * bl.v01 +
                    c2.st.x * c2.st.y * bl.v11;
            },
            .checkerboard => |ck| {
                const w = evalCheckerWeight(ck.is_3d, ck.aa, &ck.map2d, &ck.map3d, ctx);
                const v1 = if (w != 1.0) self.evalFloat(ck.tex1, ctx) else 0.0;
                const v2 = if (w != 0.0) self.evalFloat(ck.tex2, ctx) else 0.0;
                return (1.0 - w) * v1 + w * v2;
            },
            .dots => |dt| {
                const c2 = dt.map2d.eval(ctx);
                return if (insidePolkaDot(c2.st))
                    self.evalFloat(dt.inside, ctx)
                else
                    self.evalFloat(dt.outside, ctx);
            },
            .fbm => |fb| {
                const c3 = fb.map3d.eval(ctx);
                return fbm(c3.p, c3.dpdx, c3.dpdy, fb.omega, fb.octaves);
            },
            .wrinkled => |wr| {
                const c3 = wr.map3d.eval(ctx);
                return turbulence(c3.p, c3.dpdx, c3.dpdy, wr.omega, wr.octaves);
            },
            .windy => |wd| {
                const c3 = wd.map3d.eval(ctx);
                return windy(c3.p, c3.dpdx, c3.dpdy);
            },
            .marble => |mb| {
                const c3 = mb.map3d.eval(ctx);
                return marbleFloat(c3.p, c3.dpdx, c3.dpdy, mb.octaves, mb.omega, mb.scale, mb.variation);
            },
            .imagemap => |im| {
                const mm = self.getMipmap(im.mipmap_id) orelse return 0.0;
                const c2 = im.map2d.eval(ctx);
                // CPU image mapping flips the coordinate and preserves the
                // original mapped differentials for the EWA ellipse.
                const st = Vec2.init(c2.st.x, 1.0 - c2.st.y);
                const v = mm.lookupChannel(st, c2.dstdx, c2.dstdy, im.channel);
                return applyScaleInvert(v, im.scale, im.invert);
            },
            .ptex => |px| {
                const ptx = self.getPtex(px.ptex_id) orelse return 0.0;
                const rgba = ptx.eval(
                    ctx.face_index,
                    @floatCast(ctx.uv.x),
                    @floatCast(ctx.uv.y),
                    @floatCast(ctx.dudx),
                    @floatCast(ctx.dvdx),
                    @floatCast(ctx.dudy),
                    @floatCast(ctx.dvdy),
                );
                const nc = ptx.numChannels();
                const val: Float = if (nc == 1)
                    @floatCast(rgba[0])
                else
                    (@as(Float, @floatCast(rgba[0])) + @as(Float, @floatCast(rgba[1])) + @as(Float, @floatCast(rgba[2]))) * (1.0 / 3.0);
                return val * px.scale;
            },
        }
    }

    pub fn evalSpectrum(self: *const TextureStore, tex_id: i32, ctx: *const TexEvalContext, swl: *const SampledWavelengths) SampledSpectrum {
        if (tex_id < 0) return spec.specZero();
        const idx: usize = @intCast(tex_id);
        if (idx >= self.spec_texs.items.len) return spec.specZero();
        switch (self.spec_texs.items[idx]) {
            .constant => |*sp| return sp.eval(swl),
            .scale => |sc| {
                const f = self.evalFloat(sc.scale_float_id, ctx);
                if (f == 0.0) return spec.specZero();
                return self.evalSpectrum(sc.spec_tex_id, ctx, swl) * spec.specSplat(f);
            },
            .mix => |mx| {
                const amt = self.evalFloat(mx.amount, ctx);
                const s1 = if (amt != 1.0) self.evalSpectrum(mx.tex1, ctx, swl) else spec.specZero();
                const s2 = if (amt != 0.0) self.evalSpectrum(mx.tex2, ctx, swl) else spec.specZero();
                return s1 * spec.specSplat(1.0 - amt) + s2 * spec.specSplat(amt);
            },
            .direction_mix => |dm| {
                const amt = Vec3.absDotNormal(dm.dir, ctx.n);
                const s1 = if (amt != 0.0) self.evalSpectrum(dm.tex1, ctx, swl) else spec.specZero();
                const s2 = if (amt != 1.0) self.evalSpectrum(dm.tex2, ctx, swl) else spec.specZero();
                return s1 * spec.specSplat(amt) + s2 * spec.specSplat(1.0 - amt);
            },
            .bilerp => |bl| {
                const c2 = bl.map2d.eval(ctx);
                const s00 = self.evalSpectrum(bl.t00, ctx, swl);
                const s01 = self.evalSpectrum(bl.t01, ctx, swl);
                const s10 = self.evalSpectrum(bl.t10, ctx, swl);
                const s11 = self.evalSpectrum(bl.t11, ctx, swl);
                return s00 * spec.specSplat((1.0 - c2.st.x) * (1.0 - c2.st.y)) +
                    s10 * spec.specSplat(c2.st.x * (1.0 - c2.st.y)) +
                    s01 * spec.specSplat((1.0 - c2.st.x) * c2.st.y) +
                    s11 * spec.specSplat(c2.st.x * c2.st.y);
            },
            .checkerboard => |ck| {
                const w = evalCheckerWeight(ck.is_3d, ck.aa, &ck.map2d, &ck.map3d, ctx);
                const s1 = if (w != 1.0) self.evalSpectrum(ck.tex1, ctx, swl) else spec.specZero();
                const s2 = if (w != 0.0) self.evalSpectrum(ck.tex2, ctx, swl) else spec.specZero();
                return s1 * spec.specSplat(1.0 - w) + s2 * spec.specSplat(w);
            },
            .dots => |dt| {
                const c2 = dt.map2d.eval(ctx);
                return if (insidePolkaDot(c2.st))
                    self.evalSpectrum(dt.inside, ctx, swl)
                else
                    self.evalSpectrum(dt.outside, ctx, swl);
            },
            .fbm => |fb| {
                const c3 = fb.map3d.eval(ctx);
                return spec.specSplat(fbm(c3.p, c3.dpdx, c3.dpdy, fb.omega, fb.octaves));
            },
            .wrinkled => |wr| {
                const c3 = wr.map3d.eval(ctx);
                return spec.specSplat(turbulence(c3.p, c3.dpdx, c3.dpdy, wr.omega, wr.octaves));
            },
            .windy => |wd| {
                const c3 = wd.map3d.eval(ctx);
                return spec.specSplat(windy(c3.p, c3.dpdx, c3.dpdy));
            },
            .marble => |mb| {
                const c3 = mb.map3d.eval(ctx);
                const rgb = marbleRgb(c3.p, c3.dpdx, c3.dpdy, mb.octaves, mb.omega, mb.scale, mb.variation);
                const srgb = spec.getColorSpace(.srgb);
                return spec.rgbAlbedoSample(srgb, rgb, swl);
            },
            .imagemap => |im| {
                const mm = self.getMipmap(im.mipmap_id) orelse return spec.specZero();
                const c2 = im.map2d.eval(ctx);
                const st = Vec2.init(c2.st.x, 1.0 - c2.st.y);
                var rgb = mm.lookupRgb(st, c2.dstdx, c2.dstdy);
                rgb.x = applyScaleInvert(rgb.x, im.scale, im.invert);
                rgb.y = applyScaleInvert(rgb.y, im.scale, im.invert);
                rgb.z = applyScaleInvert(rgb.z, im.scale, im.invert);
                const cs = spec.getColorSpace(mm.colorspace);
                return rgbToSampledSpec(cs, rgb, im.spec_type, swl);
            },
            .ptex => |px| {
                const ptx = self.getPtex(px.ptex_id) orelse return spec.specZero();
                const rgba = ptx.eval(
                    ctx.face_index,
                    @floatCast(ctx.uv.x),
                    @floatCast(ctx.uv.y),
                    @floatCast(ctx.dudx),
                    @floatCast(ctx.dvdx),
                    @floatCast(ctx.dudy),
                    @floatCast(ctx.dvdy),
                );
                if (ptx.numChannels() == 1) {
                    return spec.specSplat(@as(Float, @floatCast(rgba[0])) * px.scale);
                }
                const rgb = Vec3.init(@floatCast(rgba[0]), @floatCast(rgba[1]), @floatCast(rgba[2])).scale(px.scale);
                const cs = spec.getColorSpace(px.cs_id);
                return rgbToSampledSpec(cs, rgb, px.spec_type, swl);
            },
        }
    }

    pub fn evalAlpha(self: *const TextureStore, alpha_tex_id: i32, uv: Vec2, face_index: i32) Float {
        if (alpha_tex_id < 0 or @as(usize, @intCast(alpha_tex_id)) >= self.float_texs.items.len) return 1.0;
        const ctx = TexEvalContext{
            .uv = uv,
            .face_index = face_index,
        };
        return self.evalFloat(alpha_tex_id, &ctx);
    }
};

// ---- Procedural Checkerboard / Dots / RGB-to-Spectrum Helpers ----

inline fn safeFloorParity(x: Float) i32 {
    if (!m.cfIsfinite(x)) return 0;
    var mv = m.cfFmod(m.cfFloor(x), 2.0);
    if (mv < 0.0) mv += 2.0;
    return if (mv >= 0.5) 1 else 0;
}

inline fn checkerD(x: Float) Float {
    const y = x * 0.5 - m.cfFloor(x * 0.5) - 0.5;
    return x * 0.5 + y * (1.0 - 2.0 * m.cfFabs(y));
}

inline fn checkerBf(x: Float, r: Float) Float {
    if (r <= 0.0 or !m.cfIsfinite(r) or m.cfFloor(x - r) == m.cfFloor(x + r)) {
        return @floatFromInt(1 - 2 * safeFloorParity(x));
    }
    return (checkerD(x + r) - 2.0 * checkerD(x) + checkerD(x - r)) / (r * r);
}

fn evalCheckerWeight(
    is_3d: bool,
    aa: CheckerAA,
    map2d: *const TexMapping2D,
    map3d: *const TexMapping3D,
    ctx: *const TexEvalContext,
) Float {
    if (!is_3d) {
        const c2 = map2d.eval(ctx);
        if (aa == .none) {
            return @floatFromInt((safeFloorParity(c2.st.x) + safeFloorParity(c2.st.y)) & 1);
        }
        const ds = 1.5 * types.fmax(m.cfFabs(c2.dstdx.x), m.cfFabs(c2.dstdy.x));
        const dt = 1.5 * types.fmax(m.cfFabs(c2.dstdx.y), m.cfFabs(c2.dstdy.y));
        return 0.5 - 0.5 * checkerBf(c2.st.x, ds) * checkerBf(c2.st.y, dt);
    } else {
        const c3 = map3d.eval(ctx);
        const dx = 1.5 * types.fmax(m.cfFabs(c3.dpdx.x), m.cfFabs(c3.dpdy.x));
        const dy = 1.5 * types.fmax(m.cfFabs(c3.dpdx.y), m.cfFabs(c3.dpdy.y));
        const dz = 1.5 * types.fmax(m.cfFabs(c3.dpdx.z), m.cfFabs(c3.dpdy.z));
        return 0.5 - 0.5 * checkerBf(c3.p.x, dx) * checkerBf(c3.p.y, dy) * checkerBf(c3.p.z, dz);
    }
}

fn insidePolkaDot(st: Vec2) bool {
    const s_cell = m.cfFloor(st.x + 0.5);
    const t_cell = m.cfFloor(st.y + 0.5);
    const sf: f32 = @floatCast(s_cell);
    const tf: f32 = @floatCast(t_cell);
    if (noise3(Vec3.init(sf + 0.5, tf + 0.5, 0.5)) > 0.0) {
        const radius: Float = @as(f32, 0.35);
        const max_shift: Float = 0.5 - radius;
        const s_center = sf + max_shift * noise3(Vec3.init(sf + 1.5, tf + 2.8, 0.5));
        const t_center = tf + max_shift * noise3(Vec3.init(sf + 4.5, tf + 9.8, 0.5));
        const d = Vec2.init(st.x - s_center, st.y - t_center);
        if (d.lenSq() < radius * radius) return true;
    }
    return false;
}

inline fn rgbToSampledSpec(
    cs: *const RGBColorSpace,
    rgb: Vec3,
    stype: RgbSpecType,
    swl: *const SampledWavelengths,
) SampledSpectrum {
    return switch (stype) {
        .albedo => spec.rgbAlbedoSample(cs, rgb, swl),
        .unbounded => spec.rgbUnboundedSample(cs, rgb, swl),
        .illuminant => spec.rgbUnboundedSample(cs, rgb, swl) * evalIlluminant4(cs, swl),
    };
}

// ============================================================================
// 6. BumpMap (Ray-Differential Finite Difference) & NormalMap (Level-0 Bilerp)
// ============================================================================

pub fn bumpMap(store: *const TextureStore, bump_tex_id: i32, si: *SurfaceInteraction) void {
    if (bump_tex_id < 0 or @as(usize, @intCast(bump_tex_id)) >= store.float_texs.items.len) return;

    const base_ctx = TexEvalContext.fromSurfaceInteraction(si);

    // Ray-differential finite-difference step matching v4 Bump() & ll/c parity fix
    var du = 0.5 * (m.cfFabs(si.dudx) + m.cfFabs(si.dudy));
    if (!(du > 0.0) or !m.cfIsfinite(du)) du = 0.0005;

    var dv = 0.5 * (m.cfFabs(si.dvdx) + m.cfFabs(si.dvdy));
    if (!(dv > 0.0) or !m.cfIsfinite(dv)) dv = 0.0005;

    var u_ctx = base_ctx;
    u_ctx.p = si.p.add(si.shading.dpdu.scale(du));
    u_ctx.uv = Vec2.init(si.uv.x + du, si.uv.y);

    var v_ctx = base_ctx;
    v_ctx.p = si.p.add(si.shading.dpdv.scale(dv));
    v_ctx.uv = Vec2.init(si.uv.x, si.uv.y + dv);

    const displace = store.evalFloat(bump_tex_id, &base_ctx);
    const u_displace = store.evalFloat(bump_tex_id, &u_ctx);
    const v_displace = store.evalFloat(bump_tex_id, &v_ctx);

    // BumpMap starts with the supplied derivatives, not their projections.
    const ns = si.shading.n;
    const base_dpdu = si.shading.dpdu;
    const base_dpdv = si.shading.dpdv;
    const dpdu = base_dpdu.add(ns.scale((u_displace - displace) / du)).add(si.shading.dndu.scale(displace));
    const dpdv = base_dpdv.add(ns.scale((v_displace - displace) / dv)).add(si.shading.dndv.scale(displace));

    var new_n = Vec3.cross(dpdu, dpdv);
    const n_len2 = new_n.lenSq();
    if (n_len2 > 0.0) {
        new_n = new_n.div(m.cfSqrt(n_len2));
        if (Vec3.dotNormal(new_n, si.n) < 0.0) new_n = new_n.neg();
        si.shading.n = new_n;
        si.setShadingTangents(dpdu, dpdv);
    }
}

pub fn normalMap(normal_map: *const MIPMap, si: *SurfaceInteraction) void {
    // CRITICAL parity fix: direct level-0 Bilerp at (u, 1 - v), NEVER MIP-blurred!
    const c = normal_map.lookupNormal(Vec2.init(si.uv.x, 1.0 - si.uv.y));
    var ns_local = Vec3.init(2.0 * c.x - 1.0, 2.0 * c.y - 1.0, 2.0 * c.z - 1.0);
    ns_local = ns_local.norm();

    // v4 NormalMap: use the given tangent, then reconstruct the shading
    // normal from the new derivatives as SurfaceInteraction::GetBSDF does.
    const u = si.shading.dpdu;
    const f = Frame.fromXZ(u.norm(), si.shading.n);
    const ns = f.x.scale(ns_local.x).add(f.y.scale(ns_local.y)).add(f.z.scale(ns_local.z));
    const du = u.gramSchmidt(ns).norm().scale(u.len());
    const dv = Vec3.cross(ns, du).norm().scale(si.shading.dpdv.len());
    const n = Vec3.cross(du, dv).norm();
    if (n.lenSq() == 0.0) return;
    si.shading.n = if (Vec3.dotNormal(n, si.n) < 0.0) n.neg() else n;
    si.setShadingTangents(du, dv);
}

// ============================================================================
// 7. Unit Tests (FP32 & FP64, Zero-Leak Verified under std.testing.allocator)
// ============================================================================

test "PbrtSpectrum all variants, scaling, maxValue, toRGB, photometricNorm" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.42);
    const srgb = spec.getColorSpace(.srgb);

    // Constant + Scaled
    const c_spec = PbrtSpectrum.constant(0.5).scaled(3.0);
    try t.expectApproxEqAbs(@as(Float, 1.5), c_spec.evalLambda(550.0), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.5), c_spec.maxValue(), 1e-6);
    const c_swl = c_spec.eval(&swl);
    inline for (0..4) |k| try t.expectApproxEqAbs(@as(Float, 1.5), c_swl[k], 1e-6);
    try t.expectApproxEqRel(@as(Float, 1.5 * spec.cie_y_integral), c_spec.photometricNorm(), 1e-3);

    // RGBAlbedo evaluation consistency + RGBIlluminant toRGB roundtrip
    const alb_in = Vec3.init(0.75, 0.25, 0.45);
    const alb = PbrtSpectrum.rgbAlbedo(alb_in, .srgb);
    try t.expect(alb.maxValue() > 0.0 and alb.maxValue() <= 1.0 + 1e-5);
    const alb_swl = alb.eval(&swl);
    inline for (0..4) |k| {
        try t.expectApproxEqAbs(alb.evalLambda(swl.lambda[k]), alb_swl[k], 1e-5);
    }
    // Under D65 illuminant, rgbIlluminant recovers the input sRGB triple
    const ill_rt = PbrtSpectrum.rgbIlluminant(alb_in, .srgb);
    const ill_rgb = ill_rt.toRGB(srgb);
    try t.expectApproxEqAbs(alb_in.x, ill_rgb.x, 1e-3);
    try t.expectApproxEqAbs(alb_in.y, ill_rgb.y, 1e-3);
    try t.expectApproxEqAbs(alb_in.z, ill_rgb.z, 1e-3);

    // RGBUnbounded (> 1.0)
    const unb = PbrtSpectrum.rgbUnbounded(Vec3.init(4.0, 1.5, 0.2), .srgb);
    try t.expect(unb.maxValue() > 3.5);
    const unb_zero = PbrtSpectrum.rgbUnbounded(Vec3.zero(), .srgb);
    try t.expectEqual(@as(Float, 0.0), unb_zero.evalLambda(550.0));
    try t.expectEqual(@as(Float, 0.0), unb_zero.maxValue());

    // RGBIlluminant photometricNorm integrates illuminant only (matches v4 SpectrumToPhotometric)
    const ill1 = PbrtSpectrum.rgbIlluminant(Vec3.init(0.5, 0.5, 0.5), .srgb);
    const ill2 = PbrtSpectrum.rgbIlluminant(Vec3.init(5.0, 2.0, 1.0), .srgb);
    try t.expectApproxEqRel(ill1.photometricNorm(), ill2.photometricNorm(), 1e-5);
    try t.expectApproxEqRel(spec.cie_y_integral, ill1.photometricNorm(), 1e-3);
    const ill_swl = ill1.eval(&swl);
    inline for (0..4) |k| {
        try t.expectApproxEqAbs(ill1.evalLambda(swl.lambda[k]), ill_swl[k], 1e-4);
    }

    // Blackbody (normalized and raw)
    const bb_norm = PbrtSpectrum.blackbody(6500.0, true);
    try t.expectApproxEqAbs(@as(Float, 1.0), bb_norm.maxValue(), 1e-6);
    const bb_peak = bb_norm.evalLambda(2.8977721e6 / 6500.0);
    try t.expectApproxEqAbs(@as(Float, 1.0), bb_peak, 1e-4);
    const bb_raw = PbrtSpectrum.blackbody(3000.0, false);
    try t.expect(bb_raw.maxValue() > 1e10);

    // Named spectrum
    const d65 = PbrtSpectrum.namedByName("stdillum-D65");
    try t.expect(d65.evalLambda(550.0) > 0.0);
    try t.expectApproxEqRel(spec.cie_y_integral, d65.photometricNorm(), 1e-3);

    // PiecewiseLinear (owned copy + deinit)
    const pairs = [_]Float{ 400.0, 0.2, 500.0, 0.8, 700.0, 0.4 };
    var pwl_sp = try PbrtSpectrum.pwl(alloc, &pairs, 2.0, true);
    defer pwl_sp.deinit(alloc);
    try t.expectApproxEqAbs(@as(Float, 1.0), pwl_sp.evalLambda(450.0), 1e-5);
    try t.expectApproxEqAbs(@as(Float, 1.6), pwl_sp.maxValue(), 1e-5);

    const endpoints = SampledWavelengths{ .lambda = .{ 399.5, 400, 700, 700.5 }, .pdf = spec.specSplat(1) };
    try t.expectEqual(@as(Float, 0), pwl_sp.evalLambda(350));
    try t.expectEqual(@as(Float, 0), pwl_sp.evalLambda(750));
    try t.expectEqual(SampledSpectrum{ 0, 0.4, 0.8, 0 }, pwl_sp.eval(&endpoints));

    // Dense spectrum sampled from PWL
    var dense_sp = try PbrtSpectrum.fromSpectrumDense(alloc, &pwl_sp, 360, 830);
    defer dense_sp.deinit(alloc);
    try t.expectApproxEqAbs(@as(Float, 1.0), dense_sp.evalLambda(450.0), 1e-5);
    try t.expectEqual(@as(Float, 0.0), dense_sp.evalLambda(300.0));
    const dense_swl = dense_sp.eval(&swl);
    inline for (0..4) |k| {
        try t.expectApproxEqAbs(dense_sp.evalLambda(swl.lambda[k]), dense_swl[k], 1e-6);
    }
}

test "Perlin noise3, dnoise3, fbm, turbulence, windy, marble" {
    const t = std.testing;

    // v4 near the cell boundary, where reassociation changes the weight.
    const expected: Float = if (types.float_as_double) -0x1.a5319ffdb349bp-2 else -0x1.a531b4p-2;
    try t.expectEqual(expected, noise3(Vec3.init(0.28125, -0.0029296875, 1.28125)));

    // Exact zeros at integer lattice points (Perlin property)
    try t.expectApproxEqAbs(@as(Float, 0.0), noise3(Vec3.init(0.0, 0.0, 0.0)), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.0), noise3(Vec3.init(3.0, -5.0, 7.0)), 1e-6);

    // Deterministic non-zero interior sample & finite gradient match
    const p = Vec3.init(1.37, -2.41, 0.83);
    const n0 = noise3(p);
    try t.expect(m.cfIsfinite(n0) and m.cfFabs(n0) <= 1.0);
    const dn = dnoise3(p);
    try t.expect(dn.lenSq() > 0.0 and !dn.hasNan());

    // FBm & Turbulence bounds and finite values
    const dpdx = Vec3.init(0.02, 0.0, 0.0);
    const dpdy = Vec3.init(0.0, 0.02, 0.0);
    const f_val = fbm(p, dpdx, dpdy, 0.5, 8);
    const turb_val = turbulence(p, dpdx, dpdy, 0.5, 8);
    try t.expect(m.cfIsfinite(f_val));
    try t.expect(m.cfIsfinite(turb_val) and turb_val >= 0.0);

    // Windy & Marble
    const w_val = windy(p, dpdx, dpdy);
    try t.expect(m.cfIsfinite(w_val));
    const m_rgb = marbleRgb(p, dpdx, dpdy, 8, 0.5, 1.0, 0.2);
    try t.expect(m_rgb.x > 0.0 and m_rgb.y > 0.0 and m_rgb.z > 0.0);
}

test "MIPMap F32/F16/U8 storage, NPOT Lanczos, EWA/Trilinear/Bilinear/Point, Octahedral wrap & NormalMap" {
    const t = std.testing;
    const alloc = t.allocator;

    // 1. Constant 6x5 NPOT F32 RGBA image (tests NPOT Lanczos resampling + linear alpha preservation)
    const npot_w: i32 = 6;
    const npot_h: i32 = 5;
    const npot_pix = try alloc.alloc(f32, @intCast(npot_w * npot_h * 4));
    defer alloc.free(npot_pix);
    for (0..@as(usize, @intCast(npot_w * npot_h))) |idx| {
        npot_pix[idx * 4 + 0] = 0.8;
        npot_pix[idx * 4 + 1] = 0.4;
        npot_pix[idx * 4 + 2] = 0.2;
        npot_pix[idx * 4 + 3] = 0.6;
    }
    const npot_img = codec.Image{
        .width = npot_w,
        .height = npot_h,
        .n_channels = 4,
        .fmt = .float,
        .has_alpha = true,
        .alpha_linear = true,
        .pixels_f32 = npot_pix,
    };

    const modes = [_]FilterMode{ .ewa, .trilinear, .bilinear, .point };
    for (modes) |fm| {
        var opt = MIPMapOptions.default();
        opt.filter_mode = fm;
        var mm = try MIPMap.initFromImage(alloc, &npot_img, opt);
        defer mm.deinit(alloc);
        try t.expectEqual(@as(i32, 8), mm.levels[0].width);
        try t.expectEqual(@as(i32, 8), mm.levels[0].height);
        try t.expectEqual(@as(usize, 4), mm.levels.len);

        const rgba = mm.lookupRgba(Vec2.init(0.37, 0.61), Vec2.init(0.08, 0.0), Vec2.init(0.0, 0.08));
        try t.expectApproxEqAbs(@as(Float, 0.8), rgba[0], 1e-4);
        try t.expectApproxEqAbs(@as(Float, 0.4), rgba[1], 1e-4);
        try t.expectApproxEqAbs(@as(Float, 0.2), rgba[2], 1e-4);
        try t.expectApproxEqAbs(@as(Float, 0.6), rgba[3], 1e-4);
        try t.expectApproxEqAbs(@as(Float, 0.6), mm.lookupAlpha(Vec2.init(0.37, 0.61)), 1e-4);
        try t.expectApproxEqAbs(@as(Float, 0.6), mm.lookupChannel(Vec2.init(0.37, 0.61), Vec2.init(0.05, 0), Vec2.init(0, 0.05), .a), 1e-4);
    }

    // 2. Compact U8 RGBA image (sRGB color + linear alpha) + zero-copy ownership transfer
    const u8_pix = try alloc.alloc(u8, 8 * 8 * 4);
    for (0..64) |idx| {
        u8_pix[idx * 4 + 0] = 188; // sRGB ~0.5 linear
        u8_pix[idx * 4 + 1] = 0;
        u8_pix[idx * 4 + 2] = 255; // 1.0 linear
        u8_pix[idx * 4 + 3] = 128; // linear alpha 128/255
    }
    var u8_img = codec.Image{
        .width = 8,
        .height = 8,
        .n_channels = 4,
        .fmt = .u8,
        .has_alpha = true,
        .alpha_linear = true,
        .pixels_u8 = u8_pix,
    };
    defer u8_img.deinit(alloc);

    var mm_u8 = try MIPMap.initFromImageConsume(alloc, &u8_img, MIPMapOptions.default());
    defer mm_u8.deinit(alloc);
    try t.expect(u8_img.pixels_u8 == null); // zero-copy consumed!
    try t.expectEqual(MipStorage.u8, mm_u8.storage);
    const u8_rgba = mm_u8.lookupRgba(Vec2.init(0.25, 0.75), Vec2.init(0.15, 0.02), Vec2.init(0.01, 0.05));
    try t.expectApproxEqAbs(spec.srgbToLinear(188.0 / 255.0), u8_rgba[0], 0.01);
    try t.expectApproxEqAbs(@as(Float, 0.0), u8_rgba[1], 1e-5);
    try t.expectApproxEqAbs(@as(Float, 1.0), u8_rgba[2], 1e-5);
    try t.expectApproxEqAbs(@as(Float, 128.0 / 255.0), u8_rgba[3], 1e-4);

    // 3. F16 storage + disable_image_textures collapse to 1x1
    var half_img = codec.Image{
        .width = 4,
        .height = 4,
        .n_channels = 3,
        .fmt = .half,
        .pixels_f32 = try alloc.alloc(f32, 4 * 4 * 3),
    };
    defer half_img.deinit(alloc);
    for (0..16) |idx| {
        half_img.pixels_f32.?[idx * 3 + 0] = 0.25;
        half_img.pixels_f32.?[idx * 3 + 1] = 0.5;
        half_img.pixels_f32.?[idx * 3 + 2] = 0.75;
    }
    var dis_opt = MIPMapOptions.default();
    dis_opt.disable_image_textures = true;
    var mm_half = try MIPMap.initFromImage(alloc, &half_img, dis_opt);
    defer mm_half.deinit(alloc);
    try t.expectEqual(MipStorage.f16, mm_half.storage);
    try t.expectEqual(@as(usize, 1), mm_half.levels.len);
    const h_rgb = mm_half.lookupRgb(Vec2.init(0.5, 0.5), Vec2.init(0.01, 0), Vec2.init(0, 0.01));
    try t.expectApproxEqAbs(@as(Float, 0.25), h_rgb.x, 1e-3);
    try t.expectApproxEqAbs(@as(Float, 0.5), h_rgb.y, 1e-3);
    try t.expectApproxEqAbs(@as(Float, 0.75), h_rgb.z, 1e-3);

    // 4. Octahedral wrap & black wrap modes
    var oct_opt = MIPMapOptions.default();
    oct_opt.wrap_x = .octahedral;
    oct_opt.wrap_y = .octahedral;
    oct_opt.filter_mode = .bilinear;
    var mm_oct = try MIPMap.initFromImage(alloc, &half_img, oct_opt);
    defer mm_oct.deinit(alloc);
    const oct_rgb = mm_oct.lookupRgb(Vec2.init(-0.1, 1.1), Vec2.init(0.01, 0), Vec2.init(0, 0.01));
    try t.expectApproxEqAbs(@as(Float, 0.25), oct_rgb.x, 1e-3);
    try t.expectApproxEqAbs(@as(Float, 0.5), oct_rgb.y, 1e-3);

    var blk_opt = MIPMapOptions.default();
    blk_opt.wrap_x = .black;
    blk_opt.wrap_y = .black;
    blk_opt.filter_mode = .point;
    var mm_blk = try MIPMap.initFromImage(alloc, &half_img, blk_opt);
    defer mm_blk.deinit(alloc);
    const blk_rgb = mm_blk.lookupRgb(Vec2.init(1.5, 1.5), Vec2.init(0.0, 0.0), Vec2.init(0.0, 0.0));
    try t.expectEqual(@as(Float, 0.0), blk_rgb.x);

    // 5. Level-0 NormalMap lookup (never MIP-blurred!)
    // Build a 2x2 alternating normal map whose MIP average would be (0.5, 0.5, 1.0),
    // while level-0 texels hold tilted normals.
    const nm_pix = try alloc.alloc(f32, 2 * 2 * 3);
    defer alloc.free(nm_pix);
    // (0,0) = tilted +X, (1,0) = tilted -X, (0,1) = tilted +X, (1,1) = tilted -X
    const tilt_pos = [3]f32{ 0.9, 0.5, 0.8 };
    const tilt_neg = [3]f32{ 0.1, 0.5, 0.8 };
    @memcpy(nm_pix[0..3], &tilt_pos);
    @memcpy(nm_pix[3..6], &tilt_neg);
    @memcpy(nm_pix[6..9], &tilt_pos);
    @memcpy(nm_pix[9..12], &tilt_neg);
    const nm_img = codec.Image{
        .width = 2,
        .height = 2,
        .n_channels = 3,
        .fmt = .float,
        .pixels_f32 = nm_pix,
    };
    var mm_nm = try MIPMap.initFromImage(alloc, &nm_img, MIPMapOptions.default());
    defer mm_nm.deinit(alloc);
    const nm_sample = mm_nm.lookupNormal(Vec2.init(0.25, 0.25)); // exact center of texel (0,0)
    try t.expectApproxEqAbs(@as(Float, 0.9), nm_sample.x, 1e-5);
}

test "Image mapping uses analytic differentials in texture space" {
    const t = std.testing;
    const xf = Transform.translate(Vec3.init(1, 0, 0));
    var ctx = TexEvalContext{ .dpdx = Vec3.init(0, 2, 3), .dpdy = Vec3.init(1, -1, -2) };
    const cyl = TexMapping2D.cylindrical(xf).eval(&ctx);
    try t.expectApproxEqAbs(@as(Float, 0.5), cyl.st.x, 1e-6);
    try t.expectApproxEqAbs(types.inv_pi, cyl.dstdx.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 3), cyl.dstdx.y, 1e-6);
    try t.expectApproxEqAbs(-types.inv_2pi, cyl.dstdy.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, -2), cyl.dstdy.y, 1e-6);

    const sph = TexMapping2D.spherical(xf).eval(&ctx);
    try t.expectApproxEqAbs(@as(Float, 0.5), sph.st.x, 1e-6);
    try t.expectEqual(0, sph.st.y);
    try t.expectApproxEqAbs(-3 * types.inv_pi, sph.dstdx.x, 1e-6);
    try t.expectApproxEqAbs(types.inv_pi, sph.dstdx.y, 1e-6);
    try t.expectApproxEqAbs(2 * types.inv_pi, sph.dstdy.x, 1e-6);
    try t.expectApproxEqAbs(-types.inv_2pi, sph.dstdy.y, 1e-6);

    var mapping = TexMapping2D.planar(Vec3.init(2, 3, -1), Vec3.init(3, 0, 2), 0.25, -0.5);
    mapping.texture_from_render = xf;
    const plane = mapping.eval(&ctx);
    try t.expect(plane.st.x == 2.25 and plane.st.y == 2.5);
    try t.expect(plane.dstdx.x == 3 and plane.dstdx.y == 6);
    try t.expect(plane.dstdy.x == 1 and plane.dstdy.y == -1);
    for ([_]Float{ -1, 0, 1 }) |z| {
        ctx.p = Vec3.init(-1, 0, z);
        const pole = TexMapping2D.spherical(xf).eval(&ctx);
        try t.expectApproxEqAbs((1 - z) * 0.5, pole.st.x, 1e-6);
        try t.expectEqual(0, pole.st.y);
        try t.expect(pole.dstdx.x == 0 and pole.dstdx.y == 0 and pole.dstdy.x == 0 and pole.dstdy.y == 0);
        const axis = TexMapping2D.cylindrical(xf).eval(&ctx);
        try t.expectApproxEqAbs(@as(Float, 0.5), axis.st.x, 1e-6);
        try t.expectEqual(z, axis.st.y);
        try t.expect(axis.dstdx.x == 0 and axis.dstdy.x == 0 and axis.dstdx.y == 3 and axis.dstdy.y == -2);
    }
}

test "TextureStore all float & spectrum texture nodes, alpha callback, bumpMap & normalMap" {
    const t = std.testing;
    const alloc = t.allocator;

    var store = TextureStore.init();
    defer store.deinit(alloc);

    const map_uv = TexMapping2D.uv(1.0, 1.0, 0.0, 0.0);
    const map_3d = TexMapping3D.identity();

    // Build float texture graph covering all procedural + image nodes
    const fc0 = try store.addFloatConstant(alloc, 0.2);
    const fc1 = try store.addFloatConstant(alloc, 0.8);
    const f_half = try store.addFloatConstant(alloc, 0.5);
    const f_scale = try store.addFloatScale(alloc, fc0, fc1);
    const f_mix = try store.addFloatMix(alloc, fc0, fc1, f_half);
    const f_dmix = try store.addFloatDirectionMix(alloc, fc0, fc1, Vec3.init(0, 0, 1));
    const f_bilerp = try store.addFloatBilerp(alloc, map_uv, 0.0, 1.0, 2.0, 3.0);
    const f_chk2 = try store.addFloatCheckerboard2D(alloc, TexMapping2D.uv(2.0, 2.0, 0.0, 0.0), fc0, fc1, .closed_form);
    const f_chk3 = try store.addFloatCheckerboard3D(alloc, map_3d, fc0, fc1);
    const f_dots = try store.addFloatDots(alloc, map_uv, fc1, fc0);
    const f_fbm = try store.addFloatFbm(alloc, map_3d, 6, 0.5);
    const f_wrink = try store.addFloatWrinkled(alloc, map_3d, 6, 0.5);
    const f_windy = try store.addFloatWindy(alloc, map_3d);
    const f_marble = try store.addFloatMarble(alloc, map_3d, 6, 0.5, 1.0, 0.2);

    const mm_const = try MIPMap.initConstant(alloc, .{ 0.6, 0.3, 0.9, 0.5 }, 4, MIPMapOptions.default());
    const mm_id = try store.addMipmap(alloc, mm_const);
    const f_img = try store.addFloatImageMap(alloc, map_uv, mm_id, .r, 1.0, false);

    const ctx = TexEvalContext{
        .p = Vec3.init(0.25, 0.75, 0.25),
        .dpdx = Vec3.init(0.01, 0, 0),
        .dpdy = Vec3.init(0, 0.01, 0),
        .n = Vec3.init(0, 0, 1),
        .uv = Vec2.init(0.5, 0.5),
        .dudx = 0.01,
        .dvdy = 0.01,
    };

    try t.expectApproxEqAbs(@as(Float, 0.16), store.evalFloat(f_scale, &ctx), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.5), store.evalFloat(f_mix, &ctx), 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.2), store.evalFloat(f_dmix, &ctx), 1e-6); // |dot(n, dir)| = 1 -> tex1
    try t.expectApproxEqAbs(@as(Float, 1.5), store.evalFloat(f_bilerp, &ctx), 1e-6);
    try t.expect(store.evalFloat(f_chk2, &ctx) >= 0.2 - 1e-5 and store.evalFloat(f_chk2, &ctx) <= 0.8 + 1e-5);
    try t.expect(store.evalFloat(f_chk3, &ctx) >= 0.2 - 1e-5 and store.evalFloat(f_chk3, &ctx) <= 0.8 + 1e-5);
    const dot_val = store.evalFloat(f_dots, &ctx);
    try t.expect(dot_val == 0.2 or dot_val == 0.8);
    try t.expect(m.cfIsfinite(store.evalFloat(f_fbm, &ctx)));
    try t.expect(store.evalFloat(f_wrink, &ctx) >= 0.0);
    try t.expect(m.cfIsfinite(store.evalFloat(f_windy, &ctx)));
    try t.expect(store.evalFloat(f_marble, &ctx) > 0.0);
    try t.expectApproxEqAbs(@as(Float, 0.6), store.evalFloat(f_img, &ctx), 1e-5);

    // Alpha callback contract
    const alpha_cb: AlphaEvalFn = evalAlphaCallback;
    try t.expectApproxEqAbs(@as(Float, 0.6), alpha_cb(@ptrCast(&store), f_img, Vec2.init(0.5, 0.5), 0), 1e-5);

    // Spectrum texture graph
    const swl = spec.sampleVisibleWavelengths(0.31);
    const sc0 = try store.addSpecConstant(alloc, PbrtSpectrum.constant(0.25));
    const sc1 = try store.addSpecConstant(alloc, PbrtSpectrum.constant(0.75));
    const s_scale = try store.addSpecScale(alloc, f_half, sc1);
    const s_mix = try store.addSpecMix(alloc, sc0, sc1, f_half);
    const s_dmix = try store.addSpecDirectionMix(alloc, sc0, sc1, Vec3.init(1, 0, 0));
    const s_bilerp = try store.addSpecBilerp(alloc, map_uv, sc0, sc1, sc0, sc1);
    const s_chk2 = try store.addSpecCheckerboard2D(alloc, map_uv, sc0, sc1, .none);
    const s_chk3 = try store.addSpecCheckerboard3D(alloc, map_3d, sc0, sc1);
    const s_dots = try store.addSpecDots(alloc, map_uv, sc1, sc0);
    const s_fbm = try store.addSpecFbm(alloc, map_3d, 5, 0.5);
    const s_wrink = try store.addSpecWrinkled(alloc, map_3d, 5, 0.5);
    const s_windy = try store.addSpecWindy(alloc, map_3d);
    const s_marble = try store.addSpecMarble(alloc, map_3d, 5, 0.5, 1.0, 0.2);
    const s_img = try store.addSpecImageMap(alloc, map_uv, mm_id, .albedo, 1.0, false);

    try t.expectApproxEqAbs(@as(Float, 0.375), store.evalSpectrum(s_scale, &ctx, &swl)[0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.5), store.evalSpectrum(s_mix, &ctx, &swl)[0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.75), store.evalSpectrum(s_dmix, &ctx, &swl)[0], 1e-6); // |dot((0,0,1),(1,0,0))|=0 -> tex2
    try t.expectApproxEqAbs(@as(Float, 0.5), store.evalSpectrum(s_bilerp, &ctx, &swl)[0], 1e-6);
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_chk2, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_chk3, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_dots, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_fbm, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_wrink, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_windy, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_marble, &ctx, &swl)));
    try t.expect(!spec.specHasNan(store.evalSpectrum(s_img, &ctx, &swl)));

    // 2D Spherical / Cylindrical / Planar mappings
    const m_sph = TexMapping2D.spherical(Transform.identity());
    const m_cyl = TexMapping2D.cylindrical(Transform.identity());
    const m_pln = TexMapping2D.planar(Vec3.init(1, 0, 0), Vec3.init(0, 1, 0), 0.1, 0.2);
    const sph_c = m_sph.eval(&ctx);
    const cyl_c = m_cyl.eval(&ctx);
    const pln_c = m_pln.eval(&ctx);
    try t.expect(m.cfIsfinite(sph_c.st.x) and m.cfIsfinite(sph_c.st.y));
    try t.expect(m.cfIsfinite(cyl_c.st.x) and m.cfIsfinite(cyl_c.st.y));
    try t.expectApproxEqAbs(@as(Float, 0.35), pln_c.st.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.95), pln_c.st.y, 1e-6);

    // BumpMap: linear ramp h(u, v) = u tilts normal toward -X
    const ramp_tex = try store.addFloatBilerp(alloc, map_uv, 0.0, 0.0, 1.0, 1.0);
    var si_bump = SurfaceInteraction{
        .p = Vec3.init(0.5, 0.5, 0.0),
        .n = Vec3.init(0.0, 0.0, 1.0),
        .uv = Vec2.init(0.5, 0.5),
        .shading = .{
            .n = Vec3.init(0.0, 0.0, 1.0),
            .dpdu = Vec3.init(1.0, 0.0, 0.0),
            .dpdv = Vec3.init(0.0, 1.0, 0.0),
        },
        .dudx = 0.01,
        .dvdy = 0.01,
    };
    bumpMap(&store, ramp_tex, &si_bump);
    // dpdu = (1, 0, 1), dpdv = (0, 1, 0) -> cross = (-1, 0, 1)/sqrt(2)
    const inv_sqrt2: Float = 1.0 / types.sqrt2;
    try t.expectApproxEqAbs(-inv_sqrt2, si_bump.shading.n.x, 1e-4);
    try t.expectApproxEqAbs(@as(Float, 0.0), si_bump.shading.n.y, 1e-4);
    try t.expectApproxEqAbs(inv_sqrt2, si_bump.shading.n.z, 1e-4);

    // NormalMap: tangent-space normal (0.5, 0, sqrt(0.75)) encoded as (0.75, 0.5, 0.5 + 0.5*sqrt(0.75))
    const nz_loc = m.cfSqrt(0.75);
    var mm_nm = try MIPMap.initConstant(alloc, .{ 0.75, 0.5, 0.5 + 0.5 * nz_loc, 1.0 }, 3, MIPMapOptions.default());
    defer mm_nm.deinit(alloc);
    var si_nm = SurfaceInteraction{
        .p = Vec3.zero(),
        .n = Vec3.init(0.0, 0.0, 1.0),
        .uv = Vec2.init(0.5, 0.5),
        .shading = .{
            .n = Vec3.init(0.0, 0.0, 1.0),
            .dpdu = Vec3.init(1.0, 0.0, 0.0),
            .dpdv = Vec3.init(0.0, 1.0, 0.0),
        },
    };
    normalMap(&mm_nm, &si_nm);
    try t.expectApproxEqAbs(@as(Float, 0.5), si_nm.shading.n.x, 1e-5);
    try t.expectApproxEqAbs(@as(Float, 0.0), si_nm.shading.n.y, 1e-5);
    try t.expectApproxEqAbs(nz_loc, si_nm.shading.n.z, 1e-5);

    // NormalMap takes the given shading tangent, not a pre-projected one.
    si_nm.shading.n = si_nm.n;
    si_nm.shading.dpdu = Vec3.init(3, 0, 4);
    si_nm.shading.dpdv = Vec3.init(0, 2, 0);
    normalMap(&mm_nm, &si_nm);
    const n_ref = Vec3.cross(si_nm.shading.dpdu, si_nm.shading.dpdv).norm();
    try t.expectEqual(n_ref, si_nm.shading.n);
    try t.expectApproxEqAbs(@as(Float, 0.9464855835437048), si_nm.shading.n.x, 1e-6);

    // A flat bump keeps both input derivatives, even on a tilted surface.
    var si_flat = SurfaceInteraction{
        .p = Vec3.init(0.5, 0.5, 0.0),
        .n = Vec3.init(0.0, 0.0, 1.0),
        .uv = Vec2.init(0.5, 0.5),
        .shading = .{
            .n = Vec3.init(0.2, 0.1, 0.9746794).norm(),
            .dpdu = Vec3.init(1.0, 0.0, 0.0),
            .dpdv = Vec3.init(0.0, 1.0, 0.0),
        },
        .dudx = 0.01,
        .dvdy = 0.01,
    };
    const orig_ns = si_flat.shading.n;
    bumpMap(&store, fc1, &si_flat);
    try t.expectEqual(Vec3.init(1, 0, 0), si_flat.shading.dpdu);
    try t.expectEqual(Vec3.init(0, 1, 0), si_flat.shading.dpdv);
    try t.expectEqual(si_flat.n, si_flat.shading.n);

    const tilted = Frame.fromZ(orig_ns);
    si_flat.shading.n = orig_ns;
    si_flat.shading.dpdu = tilted.x;
    si_flat.shading.dpdv = tilted.y;
    bumpMap(&store, fc1, &si_flat);
    try t.expectApproxEqAbs(orig_ns.x, si_flat.shading.n.x, 1e-5);
    try t.expectApproxEqAbs(orig_ns.y, si_flat.shading.n.y, 1e-5);
    try t.expectApproxEqAbs(orig_ns.z, si_flat.shading.n.z, 1e-5);

    // Invalid texture ids return safe defaults
    try t.expectEqual(@as(Float, 0.0), store.evalFloat(-1, &ctx));
    try t.expectEqual(@as(Float, 0.0), store.evalFloat(999, &ctx));
    try t.expect(spec.specIsZero(store.evalSpectrum(-1, &ctx, &swl)));
    try t.expectEqual(@as(Float, 1.0), store.evalAlpha(-1, Vec2.init(0.5, 0.5), 0));
}

test "normal maps preserve the native texel centers and repeat seam" {
    const alloc = std.testing.allocator;
    var pixels = [_]f32{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };
    const image = codec.Image{ .width = 3, .height = 1, .n_channels = 3, .fmt = .half, .pixels_f32 = &pixels };
    var mm = try MIPMap.initFromImage(alloc, &image, .{ .normal_map = true, .encoding = .linear });
    defer mm.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), mm.levels.len);
    try std.testing.expectEqual(@as(i32, 3), mm.levels[0].width);
    try std.testing.expectEqual(Vec3.init(0, 1, 0), mm.lookupNormal(Vec2.init(0.5, 0.5)));
    try std.testing.expectEqual(Vec3.init(0.5, 0, 0.5), mm.lookupNormal(Vec2.init(-1, 0.5)));
}

test "linear normal maps decode bytes in renderer precision" {
    const alloc = std.testing.allocator;
    var bytes: [256 * 3]u8 = undefined;
    for (&bytes, 0..) |*v, i| v.* = @intCast(i / 3);
    const image = codec.Image{ .width = 16, .height = 16, .n_channels = 3, .fmt = .u8, .pixels_u8 = &bytes };
    var opt = MIPMapOptions.default();
    opt.encoding = .linear;
    var mm = try MIPMap.initFromImage(alloc, &image, opt);
    defer mm.deinit(alloc);
    for (0..256) |i| {
        const u = (@as(Float, @floatFromInt(i % 16)) + 0.5) / 16;
        const v = (@as(Float, @floatFromInt(i / 16)) + 0.5) / 16;
        const n = mm.lookupNormal(Vec2.init(u, v));
        const expected: Float = @as(Float, @floatFromInt(i)) / 255.0;
        try std.testing.expectEqual(expected, n.x);
        try std.testing.expectEqual(expected, n.y);
        try std.testing.expectEqual(expected, n.z);
    }
}

test "MIPMap opaque and sparse alpha select one scalar channel for every level" {
    const t = std.testing;
    const zero = Vec2.init(0, 0);
    const center = Vec2.init(0.25, 0.25);
    for ([_]usize{ 2, 4 }) |nc| {
        var pixels: [16]u8 = undefined;
        for (0..4) |i| {
            pixels[i * nc] = 26;
            if (nc == 4) {
                pixels[i * nc + 1] = 59;
                pixels[i * nc + 2] = 170;
            }
            pixels[i * nc + nc - 1] = 255;
        }
        const img = codec.Image{
            .width = 2,
            .height = 2,
            .n_channels = @intCast(nc),
            .fmt = .u8,
            .has_alpha = true,
            .alpha_linear = true,
            .pixels_u8 = &pixels,
        };
        for (0..3) |mode| {
            pixels[4 * nc - 1] = if (mode == 0) 255 else 254;
            var mm = try MIPMap.initFromImage(t.allocator, &img, .{ .encoding = .linear, .disable_image_textures = mode == 2 });
            defer mm.deinit(t.allocator);
            const y: Float = 26.0 / 255.0;
            const gray: Float = if (nc == 2) y else (y + @as(Float, 59.0 / 255.0) + @as(Float, 170.0 / 255.0)) / 3.0;
            for ([_]FilterMode{ .point, .bilinear, .trilinear, .ewa }) |filter| {
                mm.filter_mode = filter;
                try t.expectEqual(if (mode == 0) gray else 1, mm.lookupFloat(center, zero, zero));
                try t.expectEqual(y, mm.lookupRgb(center, zero, zero).x);
                try t.expectEqual(@as(Float, 1), mm.lookupChannel(center, zero, zero, .a));
                if (mode == 1)
                    try t.expectEqual(@as(Float, 254.0 / 255.0), mm.lookupFloat(Vec2.init(0.75, 0.75), zero, zero));
            }
        }
    }
}

test "MIPMap gamma, oblique EWA taps and trilinear interpolation match CPU rounding" {
    const alloc = std.testing.allocator;
    var pixels: [8 * 8 * 3]u8 = undefined;
    for (0..8) |y| {
        for (0..8) |x| {
            for (0..3) |c|
                pixels[(8 * y + x) * 3 + c] = @intCast(10 + (13 + 53 * x + 87 * y + 43 * c + 19 * y * x + 17 * y * c + 29 * x * c) % 244);
        }
    }
    const image = codec.Image{ .width = 8, .height = 8, .n_channels = 3, .fmt = .u8, .pixels_u8 = &pixels };
    var store = TextureStore.init();
    defer store.deinit(alloc);
    var mm = try MIPMap.initFromImage(alloc, &image, .{ .encoding = .gamma, .gamma = 2.2 });
    const id = store.addMipmap(alloc, mm) catch |err| {
        mm.deinit(alloc);
        return err;
    };
    const tex = try store.addFloatImageMap(alloc, TexMapping2D.uv(1, 1, 0, 0), id, .auto, 1, false);
    const st = Vec2.init(0.37, 0.13);
    const dx = Vec2.init(0.1, 0.4);
    const dy = Vec2.init(0.1, 0.005);
    const ctx = TexEvalContext{ .uv = Vec2.init(st.x, 1 - st.y), .dudx = dx.x, .dvdx = dx.y, .dudy = dy.x, .dvdy = dy.y };
    const scalar: [4]types.FloatBits = if (Float == f64)
        .{ 0x3fd2848c04d5fc89, 0x3fd3695ba9527b23, 0x3fd4834d674908d4, 0x3fd9018d55829516 }
    else
        .{ 0x3e942461, 0x3e9b4ade, 0x3ea41a6c, 0x3ec80c6c };
    const green: [4]types.FloatBits = if (Float == f64)
        .{ 0x3fcf9727f969f345, 0x3fd20a70cb896768, 0x3fd31d5fbb145ccc, 0x3fdf1c4553f99e38 }
    else
        .{ 0x3e7cb941, 0x3e905387, 0x3e98eafe, 0x3ef8e22a };
    for ([_]FilterMode{ .point, .bilinear, .trilinear, .ewa }, 0..) |filter, i| {
        const map = &store.mipmaps.items[@intCast(id)];
        map.filter_mode = filter;
        try std.testing.expectEqual(scalar[i], types.floatToBits(store.evalFloat(tex, &ctx)));
        try std.testing.expectEqual(scalar[i], types.floatToBits(map.lookupFloat(st, dx, dy)));
        try std.testing.expectEqual(green[i], types.floatToBits(map.lookupRgb(st, dx, dy).y));
    }
}

test "RGB image channels are filtered before averaging, inversion and outer scaling" {
    const alloc = std.testing.allocator;
    var pixels = [_]u8{ 11, 48, 85, 122, 159, 196, 233, 14, 51, 88, 125, 162 };
    const image = codec.Image{ .width = 2, .height = 2, .n_channels = 3, .fmt = .u8, .pixels_u8 = &pixels };
    var opt = MIPMapOptions.default();
    opt.encoding = .srgb;
    opt.filter_mode = .bilinear;
    var store = TextureStore.init();
    defer store.deinit(alloc);
    var mm = try MIPMap.initFromImage(alloc, &image, opt);
    const id = store.addMipmap(alloc, mm) catch |err| {
        mm.deinit(alloc);
        return err;
    };
    const tex = try store.addFloatImageMap(alloc, TexMapping2D.uv(1, 1, 0, 0), id, .auto, 1, false);
    for (1..16) |i| {
        const u = @as(Float, @floatFromInt(i)) / 16;
        const v: Float = 0.4375;
        const ctx = TexEvalContext{
            .uv = Vec2.init((u + 0.5) / 2, 1 - (v + 0.5) / 2),
            .dudx = 0.125,
            .dvdy = 0.0625,
        };
        var sum: Float = 0;
        for (0..3) |c| {
            sum += (1 - u) * (1 - v) * mm.u8_lut[pixels[c]] +
                u * (1 - v) * mm.u8_lut[pixels[3 + c]] +
                (1 - u) * v * mm.u8_lut[pixels[6 + c]] +
                u * v * mm.u8_lut[pixels[9 + c]];
        }
        try std.testing.expectEqual(sum / 3, store.evalFloat(tex, &ctx));
    }

    // Equal bilerp corners provide the same multiplier through a varying texture.
    const point = TexEvalContext{ .uv = Vec2.init(0.25, 0.25) };
    const swl = spec.sampleVisibleWavelengths(0.31);
    const uv = TexMapping2D.uv(1, 1, 0, 0);
    const inverted = try store.addFloatImageMap(alloc, uv, id, .auto, 1.5, true);
    const scalar = store.evalFloat(inverted, &point);
    for ([_]Float{ 0, 2, -0.5 }) |k| {
        const fixed = try store.addFloatConstant(alloc, k);
        const varying = try store.addFloatBilerp(alloc, uv, k, k, k, k);
        for ([_]i32{ fixed, varying }) |factor| {
            const left = try store.addFloatScale(alloc, factor, inverted);
            const right = try store.addFloatScale(alloc, inverted, factor);
            try std.testing.expectEqual(scalar * k, store.evalFloat(left, &point));
            try std.testing.expectEqual(scalar * k, store.evalFloat(right, &point));
        }
        for ([_]RgbSpecType{ .albedo, .unbounded, .illuminant }) |kind| {
            const src = try store.addSpecImageMap(alloc, uv, id, kind, 1.5, kind != .albedo);
            const original = store.evalSpectrum(src, &point, &swl);
            const outer = try store.addSpecScale(alloc, fixed, src);
            const dynamic = try store.addSpecScale(alloc, varying, src);
            const expected = original * spec.specSplat(k);
            try std.testing.expectEqual(expected, store.evalSpectrum(outer, &point, &swl));
            try std.testing.expectEqual(expected, store.evalSpectrum(dynamic, &point, &swl));
            try std.testing.expectEqual(original, store.evalSpectrum(src, &point, &swl));
        }
    }
}

test "sRGB displacement decodes bytes, interpolates and encodes the next mip" {
    const alloc = std.testing.allocator;
    var bytes = [_]u8{ 21, 141, 202, 106 };
    const image = codec.Image{ .width = 2, .height = 2, .n_channels = 1, .fmt = .u8, .pixels_u8 = &bytes };
    var opt = MIPMapOptions.default();
    opt.encoding = .srgb;
    opt.filter_mode = .bilinear;
    var mm = try MIPMap.initFromImage(alloc, &image, opt);
    defer mm.deinit(alloc);
    for (mm.u8_lut, 0..) |linear, i| {
        try std.testing.expectEqual(spec.srgb8ToLinear(@intCast(i)), linear);
        try std.testing.expectEqual(@as(u8, @intCast(i)), spec.linearToSrgb8(linear));
    }
    const zero = Vec2.init(0, 0);
    const st = Vec2.init(0.5, 0.453125);
    const v = mm.lookupFloat(st, zero, zero);
    try std.testing.expectEqual(Vec3.init(v, v, v), mm.lookupRgb(st, zero, zero));
    mm.wrap_x = .clamp;
    mm.wrap_y = .clamp;
    try std.testing.expectEqual(Vec3.init(v, v, v), mm.lookupRgb(st, zero, zero));
    // The renderer's sRGB table and encoder place the 1x1 mip on the
    // same side of the byte boundary in both precisions.
    try std.testing.expectEqual(@as(u8, 138), mm.levels[1].data.u8[0]);
    try std.testing.expectEqual(@as(Float, 0x1.d828981b3f4bap-3), v);
}

test "MIPMap applies both f32 resampling passes when one axis is power of two" {
    const alloc = std.testing.allocator;
    var values = [_]f32{ 0.25, 0.75, 0.5, 1, 0, 0.125 };
    var opt = MIPMapOptions.default();
    opt.wrap_x = .repeat;
    opt.wrap_y = .repeat;
    opt.filter_mode = .point;
    for (0..2) |vertical| {
        const image = codec.Image{
            .width = if (vertical == 0) 3 else 2,
            .height = if (vertical == 0) 2 else 3,
            .n_channels = 1,
            .fmt = .float,
            .pixels_f32 = &values,
        };
        var mm = try MIPMap.initFromImage(alloc, &image, opt);
        defer mm.deinit(alloc);
        const zero = Vec2.init(0, 0);
        const v = mm.lookupFloat(Vec2.init(0.125, 0.125), zero, zero);
        const bits: [2]types.FloatBits = if (Float == f64)
            .{ 0x3fcf0f76c0000000, 0x3fcac6e960000000 }
        else
            .{ 0x3e787bb3, 0x3e563749 };
        try std.testing.expectEqual(bits[vertical], @as(types.FloatBits, @bitCast(v)));
    }
}

test "MIPMap parallel NPOT U8/F32 paths, X-only/Y-only resize, gamma/linear U8, channels & Ptex store" {
    const t = std.testing;
    const alloc = t.allocator;

    // 1. Parallel NPOT U8 (>= 64 rows triggers thread.parallelFor in resampleX, resampleY, encode, downsample)
    const pw: i32 = 70;
    const ph: i32 = 70;
    const u8_big = try alloc.alloc(u8, @intCast(pw * ph * 3));
    defer alloc.free(u8_big);
    for (0..@as(usize, @intCast(pw * ph))) |idx| {
        u8_big[idx * 3 + 0] = 200;
        u8_big[idx * 3 + 1] = 100;
        u8_big[idx * 3 + 2] = 50;
    }
    const big_img = codec.Image{
        .width = pw,
        .height = ph,
        .n_channels = 3,
        .fmt = .u8,
        .pixels_u8 = u8_big,
    };
    var mm_big = try MIPMap.initFromImage(alloc, &big_img, MIPMapOptions.default());
    defer mm_big.deinit(alloc);
    try t.expectEqual(@as(i32, 128), mm_big.levels[0].width);
    try t.expectEqual(@as(i32, 128), mm_big.levels[0].height);
    const big_rgb = mm_big.lookupRgb(Vec2.init(0.4, 0.6), Vec2.init(0.03, 0.01), Vec2.init(0.0, 0.06));
    try t.expectApproxEqAbs(spec.srgbToLinear(200.0 / 255.0), big_rgb.x, 0.015);
    try t.expectApproxEqAbs(spec.srgbToLinear(100.0 / 255.0), big_rgb.y, 0.015);
    try t.expectApproxEqAbs(spec.srgbToLinear(50.0 / 255.0), big_rgb.z, 0.015);

    // 2. Vertical-only NPOT U8 (width=8 pow2, height=6 NPOT) with linear encoding
    const vy_pix = try alloc.alloc(u8, 8 * 6 * 2);
    defer alloc.free(vy_pix);
    for (0..48) |idx| {
        vy_pix[idx * 2 + 0] = 153; // 0.6
        vy_pix[idx * 2 + 1] = 102; // 0.4 alpha
    }
    const vy_img = codec.Image{
        .width = 8,
        .height = 6,
        .n_channels = 2,
        .fmt = .u8,
        .has_alpha = true,
        .alpha_linear = true,
        .pixels_u8 = vy_pix,
    };
    var lin_opt = MIPMapOptions.default();
    lin_opt.encoding = .linear;
    var mm_vy = try MIPMap.initFromImage(alloc, &vy_img, lin_opt);
    defer mm_vy.deinit(alloc);
    try t.expectEqual(@as(i32, 8), mm_vy.levels[0].width);
    try t.expectEqual(@as(i32, 8), mm_vy.levels[0].height);
    const vy_rgba = mm_vy.lookupRgba(Vec2.init(0.5, 0.5), Vec2.init(0.05, 0), Vec2.init(0, 0.05));
    try t.expectApproxEqAbs(@as(Float, 0.6), vy_rgba[0], 0.01);
    try t.expectApproxEqAbs(@as(Float, 0.4), vy_rgba[3], 0.01);

    // 3. Horizontal-only NPOT U8 (width=6 NPOT, height=8 pow2) with gamma=2.2 + scale/invert
    const hx_pix = try alloc.alloc(u8, 6 * 8);
    defer alloc.free(hx_pix);
    @memset(hx_pix, 128);
    const hx_img = codec.Image{
        .width = 6,
        .height = 8,
        .n_channels = 1,
        .fmt = .u8,
        .pixels_u8 = hx_pix,
    };
    var gam_opt = MIPMapOptions.default();
    gam_opt.encoding = .gamma;
    gam_opt.gamma = 2.2;
    gam_opt.scale = 2.0;
    gam_opt.invert = true;
    var mm_hx = try MIPMap.initFromImage(alloc, &hx_img, gam_opt);
    defer mm_hx.deinit(alloc);
    const expected_gam = 1.0 - 2.0 * m.cfPow(128.0 / 255.0, 2.2);
    try t.expectApproxEqAbs(expected_gam, mm_hx.lookupFloat(Vec2.init(0.3, 0.7), Vec2.init(0.02, 0), Vec2.init(0, 0.02)), 0.02);

    // 4. In-memory Ptex texture registered inside TextureStore (Float & Spectrum)
    const PtexFi = extern struct {
        ulog2: u8,
        vlog2: u8,
        adjedges: u8,
        flags: u8,
        adjface: [4]i32,
    };
    const PtexLi = extern struct {
        leveldatasize: u64,
        levelheadersize: u32,
        nfaces: u32,
    };
    var fi = PtexFi{ .ulog2 = 2, .vlog2 = 2, .adjedges = 0, .flags = 0, .adjface = .{ -1, -1, -1, -1 } };
    const fi_z = try codec.deflate.zlibCompress(alloc, std.mem.asBytes(&fi), 6);
    defer alloc.free(fi_z);
    const const_px = [3]u8{ 255, 128, 0 };
    const cd_z = try codec.deflate.zlibCompress(alloc, &const_px, 6);
    defer alloc.free(cd_z);
    var planar: [4 * 4 * 3]u8 = undefined;
    @memset(planar[0..16], 255);
    @memset(planar[16..32], 128);
    @memset(planar[32..48], 0);
    const face_z = try codec.deflate.zlibCompress(alloc, &planar, 6);
    defer alloc.free(face_z);
    var fdh_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &fdh_bytes, (@as(u32, 1) << 30) | @as(u32, @intCast(face_z.len)), .little);
    const fdh_z = try codec.deflate.zlibCompress(alloc, &fdh_bytes, 6);
    defer alloc.free(fdh_z);
    var li = PtexLi{ .leveldatasize = fdh_z.len + face_z.len, .levelheadersize = @intCast(fdh_z.len), .nfaces = 1 };
    const li_bytes = std.mem.asBytes(&li);
    var hdr: [64]u8 = @splat(0);
    std.mem.writeInt(u32, hdr[0..4], 0x7865_7450, .little);
    std.mem.writeInt(u32, hdr[4..8], 1, .little);
    std.mem.writeInt(u32, hdr[8..12], 1, .little);
    std.mem.writeInt(u32, hdr[12..16], 0, .little);
    std.mem.writeInt(i32, hdr[16..20], -1, .little);
    std.mem.writeInt(u16, hdr[20..22], 3, .little);
    std.mem.writeInt(u16, hdr[22..24], 1, .little);
    std.mem.writeInt(u32, hdr[24..28], 1, .little);
    std.mem.writeInt(u32, hdr[32..36], @intCast(fi_z.len), .little);
    std.mem.writeInt(u32, hdr[36..40], @intCast(cd_z.len), .little);
    std.mem.writeInt(u32, hdr[40..44], @intCast(li_bytes.len), .little);
    std.mem.writeInt(u64, hdr[48..56], li.leveldatasize, .little);
    const ptx_buf = try std.mem.concat(alloc, u8, &.{ &hdr, fi_z, cd_z, li_bytes, fdh_z, face_z });
    defer alloc.free(ptx_buf);

    var store = TextureStore.init();
    defer store.deinit(alloc);
    const ptx = try codec.PtexTexture.openMem(alloc, ptx_buf);
    const ptx_id = try store.addPtex(alloc, ptx);
    const f_ptx = try store.addFloatPtex(alloc, ptx_id, 1.0);
    const s_ptx = try store.addSpecPtex(alloc, ptx_id, .albedo, .srgb, 1.0);
    const ctx = TexEvalContext{
        .uv = Vec2.init(0.5, 0.5),
        .dudx = 0.05,
        .dvdy = 0.05,
        .face_index = 0,
    };
    const expected_avg: Float = (1.0 + 128.0 / 255.0 + 0.0) / 3.0;
    try t.expectApproxEqAbs(expected_avg, store.evalFloat(f_ptx, &ctx), 1e-4);
    const swl = spec.sampleVisibleWavelengths(0.4);
    const sp_ptx = store.evalSpectrum(s_ptx, &ctx, &swl);
    try t.expect(!spec.specHasNan(sp_ptx) and spec.specAnyNonzero(sp_ptx));
}

test "file texture store keeps the first PNG texel and scales Ptex by face and footprint" {
    const alloc = std.testing.allocator;
    var store = TextureStore.init();
    defer store.deinit(alloc);
    const opt = MIPMapOptions{ .filter_mode = .point };
    try std.testing.expectError(error.FileNotFound, store.loadMipmap(alloc, "../ll/tests/data/no-such-map.png", opt));
    const image = try store.loadMipmap(alloc, "../ll/tests/data/tex8.png", opt);
    const mm = store.getMipmap(image) orelse return error.TestUnexpectedResult;
    try std.testing.expect(image == 0 and mm.orig_width == 256 and mm.orig_height == 256 and mm.levels.len == 9);
    const first = mm.lookupRgb(Vec2.init(1.0 / 512.0, 1.0 / 512.0), .{}, .{});
    // First source texel, before the scene's vertical UV flip.
    try std.testing.expectApproxEqAbs(spec.srgb8ToLinear(188), first.x, 1e-7);
    try std.testing.expectApproxEqAbs(spec.srgb8ToLinear(249), first.y, 1e-7);
    try std.testing.expectApproxEqAbs(spec.srgb8ToLinear(231), first.z, 1e-7);

    try std.testing.expectError(error.FileNotFound, store.loadPtex(alloc, "../ll/tests/data/no-such-face.ptx"));
    const ptex = try store.loadPtex(alloc, "../ll/tests/data/test.ptx");
    try std.testing.expect(ptex == 0 and store.ptexs.items.len == 1);
    const scalar = try store.addFloatPtex(alloc, ptex, 2);
    const albedo = try store.addSpecPtex(alloc, ptex, .albedo, .srgb, 0.5);
    // Reference libPtex B-spline RGB samples at a texel center, a footprint and a face edge.
    const samples = [_]struct { face: i32, uv: Float, width: Float, rgb: Vec3 }{
        .{ .face = 0, .uv = 8.5 / 16.0, .width = 0, .rgb = Vec3.init(0.25, 0.53333336, 0.86410499) },
        .{ .face = 0, .uv = 0.5, .width = 0.25, .rgb = Vec3.init(0.23437499, 0.51250005, 0.56160372) },
        .{ .face = 3, .uv = 15.5 / 16.0, .width = 0, .rgb = Vec3.init(0.95295143, 0.71504629, 0.37316090) },
    };
    const swl = spec.sampleVisibleWavelengths(0.25);
    for (samples) |s| {
        const ctx = TexEvalContext{ .uv = Vec2.init(s.uv, s.uv), .face_index = s.face, .dudx = s.width, .dvdy = s.width };
        try std.testing.expectApproxEqAbs(2 * (s.rgb.x + s.rgb.y + s.rgb.z) / 3, store.evalFloat(scalar, &ctx), 2e-5);
        const ref = spec.rgbAlbedoSample(spec.getColorSpace(.srgb), s.rgb.scale(0.5), &swl);
        const got = store.evalSpectrum(albedo, &ctx, &swl);
        inline for (0..4) |lane| try std.testing.expectApproxEqAbs(ref[lane], got[lane], 2e-5);
    }
}

test "transformed checker footprint and procedural values agree in all spectral lanes" {
    const alloc = std.testing.allocator;
    var store = TextureStore.init();
    defer store.deinit(alloc);
    const map = TexMapping3D.fromTransform(Transform.translate(Vec3.init(1, 0, 0)));
    const a = try store.addSpecConstant(alloc, PbrtSpectrum.constant(0.25));
    const b = try store.addSpecConstant(alloc, PbrtSpectrum.constant(0.75));
    const checker = try store.addSpecCheckerboard3D(alloc, map, a, b);
    const scalar = [_]i32{
        try store.addFloatFbm(alloc, map, 5, 0.625),
        try store.addFloatWrinkled(alloc, map, 5, 0.625),
        try store.addFloatWindy(alloc, map),
    };
    const spectral = [_]i32{
        try store.addSpecFbm(alloc, map, 5, 0.625),
        try store.addSpecWrinkled(alloc, map, 5, 0.625),
        try store.addSpecWindy(alloc, map),
    };
    const swl = spec.sampleVisibleWavelengths(0.25);
    for ([_]Float{ -0.75, 0.25, 0 }, [_]Float{ 0.25, 0.75, 0.5 }) |x, expected| {
        const ctx = TexEvalContext{ .p = Vec3.init(x, 0.375, 0.625), .dpdx = Vec3.init(0.0625, 0, 0), .dpdy = Vec3.init(0, 0.125, 0) };
        const check = store.evalSpectrum(checker, &ctx, &swl);
        inline for (0..4) |lane| try std.testing.expectApproxEqAbs(expected, check[lane], 1e-6);
        const p = ctx.p.add(Vec3.init(1, 0, 0));
        for (scalar, spectral, 0..) |f_id, s_id, k| {
            const f = store.evalFloat(f_id, &ctx);
            if (k == 0) try std.testing.expectApproxEqAbs(fbm(p, ctx.dpdx, ctx.dpdy, 0.625, 5), f, 1e-7);
            if (k == 1) try std.testing.expectApproxEqAbs(turbulence(p, ctx.dpdx, ctx.dpdy, 0.625, 5), f, 1e-7);
            const lanes = store.evalSpectrum(s_id, &ctx, &swl);
            inline for (0..4) |lane| try std.testing.expectApproxEqAbs(f, lanes[lane], 1e-7);
        }
    }
}

test "polar texture derivatives match transformed central differences including both seams" {
    const t = std.testing;
    const xf = Transform.compose(Transform.translate(Vec3.init(2, -1, 3)), Transform.scale(-2, 3, 4));
    const maps = [_]TexMapping2D{
        .spherical(xf), .cylindrical(xf), .spherical(Transform.identity()), .cylindrical(Transform.identity()),
    };
    const h: Float = if (Float == f32) 0x1p-10 else 0x1p-16;
    const tol: Float = if (Float == f32) 0.00015 else 1e-9;
    for (maps, 0..) |map, i| {
        const ctx = TexEvalContext{
            .p = if (i < 2) Vec3.init(0.25, 1, 0.5) else Vec3.init(if (i == 2) @as(Float, 1) else -1, 0, -0.5),
            .dpdx = Vec3.init(1.5, -0.25, 2),
            .dpdy = Vec3.init(0.5, 1, -0.75),
        };
        const coords = map.eval(&ctx);
        for ([_]Vec3{ ctx.dpdx, ctx.dpdy }, [_]Vec2{ coords.dstdx, coords.dstdy }) |dp, d| {
            var minus = ctx;
            var plus = ctx;
            minus.p = ctx.p.sub(dp.scale(h));
            plus.p = ctx.p.add(dp.scale(h));
            var diff = map.eval(&plus).st.sub(map.eval(&minus).st);
            // Only the angular coordinate wraps at the seam.
            const angle = if (map.kind == .spherical) &diff.y else &diff.x;
            if (angle.* > 0.5) angle.* -= 1;
            if (angle.* < -0.5) angle.* += 1;
            try t.expectApproxEqAbs(d.x, diff.x / (2 * h), tol);
            try t.expectApproxEqAbs(d.y, diff.y / (2 * h), tol);
        }
    }
}
