// zig/src/scene/material.zig — Complete PBRT-v4 BSDF & 13-Material System.
// Zero-CRT pure Zig 0.17.1 port of c/src/scene/material.{h,c} (FP32 & FP64).
//
// Implements:
//   - BSDF (shading Frame + unified BxDF world<->local dispatch with exact v4 local-frame
//     dot rounding, Diffuse world-space fast path, f, pdf, fAndPdf, sampleF, sampleFSwl,
//     regularize, rho, flag predicates)
//   - All PBRT-v4 materials in MaterialStore:
//       interface (none), diffuse, diffusetransmission, conductor, dielectric, thindielectric,
//       coateddiffuse, coatedconductor, hair, measured, subsurface (preset / diffuse+mfp /
//       sigma_a+sigma_s / Wholemilk default), mix, plus NormalMap / BumpMap / Displacement
//   - Full pbrt-v4 / c/ parity:
//       * DiffuseTransmission default reflectance=0.25, transmittance=0.25, clamped scale
//       * Conductor & CoatedConductor reflectance -> (eta=1, k=2*sqrt(R)/sqrt(max(1-R,1e-6)))
//         plus CoatedConductor relative IOR division (ce /= ieta, ck /= ieta)
//       * Dispersive spectral eta (named e.g. glass-BK7 or PWL) -> hero lambda[0] + terminateSecondary
//       * Textured roughness on CoatedDiffuse/CoatedConductor/Conductor/Dielectric/Subsurface
//         with v4 anisotropic 1e-4 floor when !effectivelySmooth()
//       * Hair h = -1 + 2*uv.y, sigma_a / color / eumelanin+pheomelanin / default brown (1.3, 0)
//       * Subsurface cached 100x64 BSSRDFTable, preset (enforces g=0), subsurfaceFromDiffuse,
//         explicit sigma, Wholemilk fallback, deferred BSSRDF when out_bssrdf == null
//       * Nested MixMaterial stochastic resolution (v4 MurmurHash64A or remapped u_mix)
//       * NormalMap (level-0 Bilerp) priority over BumpMap / Displacement
//       * GBufferFilm AOV albedo evaluation (without mutating caller swl or si)
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("../core/vecmath.zig");
const spec = @import("../core/spectrum.zig");
const spec_data = @import("../data/spectrum_data.zig");
const bxdf_mod = @import("../core/bxdf.zig");
const bssrdf_mod = @import("../core/bssrdf.zig");
const tex = @import("../core/texture.zig");

const Float = types.Float;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Frame = vm.Frame;
const SurfaceInteraction = vm.SurfaceInteraction;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const RGBSigmoidPoly = spec.RGBSigmoidPoly;
const BxDF = bxdf_mod.BxDF;
const BxDFFlags = bxdf_mod.BxDFFlags;
const BSDFSample = bxdf_mod.BSDFSample;
const TransportMode = bxdf_mod.TransportMode;
const BxDFReflTransFlags = bxdf_mod.BxDFReflTransFlags;
const TrowbridgeReitz = bxdf_mod.TrowbridgeReitz;
const MeasuredBxDFData = bxdf_mod.MeasuredBxDFData;
const BSSRDFTable = bssrdf_mod.BSSRDFTable;
const TabulatedBSSRDF = bssrdf_mod.TabulatedBSSRDF;
const SubsurfaceSigma = bssrdf_mod.SubsurfaceSigma;
const TextureStore = tex.TextureStore;
const TexEvalContext = tex.TexEvalContext;
const PbrtSpectrum = tex.PbrtSpectrum;
const MIPMap = tex.MIPMap;

// ============================================================================
// 1. BSDF — Shading Frame + Unified BxDF (matches v4/src/pbrt/bsdf.h & c/)
// ============================================================================

/// Fixed 16-sample sequences used by pbrt-v4 GBufferFilm / BSDF::rho albedo estimator.
pub const rho_uc_samples = [16]Float{
    0.75741637, 0.37870818, 0.7083487, 0.18935409,
    0.9149363,  0.35417435, 0.5990858, 0.09467703,
    0.8578725,  0.45746812, 0.686759,  0.17708716,
    0.9674518,  0.2995429,  0.5083201, 0.047338516,
};

pub const rho_u_samples = [16]Vec2{
    Vec2.init(0.855985, 0.570367), Vec2.init(0.381823, 0.851844),
    Vec2.init(0.285328, 0.764262), Vec2.init(0.733380, 0.114073),
    Vec2.init(0.542663, 0.344465), Vec2.init(0.127274, 0.414848),
    Vec2.init(0.964700, 0.947162), Vec2.init(0.594089, 0.643463),
    Vec2.init(0.095109, 0.170369), Vec2.init(0.825444, 0.263359),
    Vec2.init(0.429467, 0.454469), Vec2.init(0.244460, 0.816459),
    Vec2.init(0.756135, 0.731258), Vec2.init(0.516165, 0.152852),
    Vec2.init(0.180888, 0.214174), Vec2.init(0.898579, 0.503897),
};

pub const BSDF = struct {
    shading_frame: Frame = Frame.identity(),
    bxdf: BxDF = BxDF.initNone(),

    pub inline fn shadingFrame(si: ?*const SurfaceInteraction) Frame {
        return if (si) |s| s.shadingFrame() else Frame.identity();
    }

    pub inline fn init(frame: Frame, bxdf_in: BxDF) BSDF {
        return .{ .shading_frame = frame, .bxdf = bxdf_in };
    }

    pub inline fn fromSi(si: ?*const SurfaceInteraction, bxdf_in: BxDF) BSDF {
        return init(shadingFrame(si), bxdf_in);
    }

    pub inline fn isValid(self: *const BSDF) bool {
        return self.bxdf != .none;
    }

    /// PDF and f must hash the same local inputs, including the low bits.
    pub inline fn toLocal(self: *const BSDF, v: Vec3) Vec3 {
        return self.shading_frame.toLocal(v);
    }

    pub inline fn toLocalFWi(self: *const BSDF, v: Vec3) Vec3 {
        return self.toLocal(v);
    }

    pub inline fn toLocalPdfWo(self: *const BSDF, v: Vec3) Vec3 {
        return self.toLocal(v);
    }

    pub inline fn toLocalPdfWi(self: *const BSDF, v: Vec3) Vec3 {
        return self.toLocal(v);
    }

    pub inline fn fromLocal(self: *const BSDF, v: Vec3) Vec3 {
        return self.shading_frame.fromLocal(v);
    }

    pub inline fn flags(self: *const BSDF) BxDFFlags {
        return self.bxdf.flags();
    }

    pub inline fn isPureDelta(self: *const BSDF) bool {
        return self.bxdf.isPureDelta();
    }

    pub inline fn isNonSpecular(self: *const BSDF) bool {
        return self.bxdf.flags().isNonSpecular();
    }

    pub inline fn isDiffuse(self: *const BSDF) bool {
        return self.bxdf.flags().isDiffuse();
    }

    pub inline fn isGlossy(self: *const BSDF) bool {
        return self.bxdf.flags().isGlossy();
    }

    pub inline fn isSpecular(self: *const BSDF) bool {
        return self.bxdf.flags().isSpecular();
    }

    pub inline fn isReflective(self: *const BSDF) bool {
        return self.bxdf.flags().isReflective();
    }

    pub inline fn isTransmissive(self: *const BSDF) bool {
        return self.bxdf.flags().isTransmissive();
    }

    pub inline fn regularize(self: *BSDF) void {
        self.bxdf.regularize();
    }

    pub inline fn f(self: *const BSDF, wo_render: Vec3, wi_render: Vec3, mode: TransportMode) SampledSpectrum {
        if (self.bxdf == .none) return spec.specZero();
        // World-space fast path for DiffuseBxDF (1 dot each with shading normal, skips 3-axis toLocal)
        if (self.bxdf == .diffuse) {
            const cos_o = Vec3.dot(wo_render, self.shading_frame.z);
            if (cos_o == 0.0) return spec.specZero();
            const cos_i = Vec3.dot(wi_render, self.shading_frame.z);
            return if (cos_o * cos_i > 0.0)
                (self.bxdf.diffuse.r * spec.specSplat(types.inv_pi))
            else
                spec.specZero();
        }
        const wo = self.toLocal(wo_render);
        if (wo.z == 0.0) return spec.specZero();
        const wi = self.toLocalFWi(wi_render);
        return self.bxdf.f(wo, wi, mode);
    }

    pub inline fn pdf(
        self: *const BSDF,
        wo_render: Vec3,
        wi_render: Vec3,
        mode: TransportMode,
        refl_trans: BxDFReflTransFlags,
    ) Float {
        if (self.bxdf == .none) return 0.0;
        if (self.bxdf == .diffuse) {
            if (!refl_trans.hasReflection()) return 0.0;
            const cos_o = Vec3.dot(wo_render, self.shading_frame.z);
            if (cos_o == 0.0) return 0.0;
            const cos_i = Vec3.dot(wi_render, self.shading_frame.z);
            return if (cos_o * cos_i > 0.0) (m.cfFabs(cos_i) * types.inv_pi) else 0.0;
        }
        const wo = self.toLocalPdfWo(wo_render);
        if (wo.z == 0.0) return 0.0;
        const wi = self.toLocalPdfWi(wi_render);
        return self.bxdf.pdf(wo, wi, mode, refl_trans);
    }

    pub inline fn fAndPdf(
        self: *const BSDF,
        wo_render: Vec3,
        wi_render: Vec3,
        mode: TransportMode,
        refl_trans: BxDFReflTransFlags,
        out_pdf: ?*Float,
    ) SampledSpectrum {
        if (self.bxdf == .none) {
            if (out_pdf) |p| p.* = 0.0;
            return spec.specZero();
        }
        if (self.bxdf == .diffuse) {
            const cos_o = Vec3.dot(wo_render, self.shading_frame.z);
            if (cos_o == 0.0) {
                if (out_pdf) |p| p.* = 0.0;
                return spec.specZero();
            }
            const cos_i = Vec3.dot(wi_render, self.shading_frame.z);
            if (cos_o * cos_i > 0.0) {
                if (out_pdf) |p| {
                    p.* = if (refl_trans.hasReflection()) (m.cfFabs(cos_i) * types.inv_pi) else 0.0;
                }
                return self.bxdf.diffuse.r * spec.specSplat(types.inv_pi);
            }
            if (out_pdf) |p| p.* = 0.0;
            return spec.specZero();
        }
        if (self.bxdf == .coated_diffuse or self.bxdf == .coated_conductor) {
            const wo = self.toLocal(wo_render);
            const wi_f = self.toLocalFWi(wi_render);
            if (out_pdf) |p| {
                const wo_p = self.toLocalPdfWo(wo_render);
                const wi_p = self.toLocalPdfWi(wi_render);
                p.* = if (wo_p.z == 0.0) 0.0 else self.bxdf.pdf(wo_p, wi_p, mode, refl_trans);
            }
            if (wo.z == 0.0) return spec.specZero();
            return self.bxdf.f(wo, wi_f, mode);
        }
        const wo = self.toLocal(wo_render);
        if (wo.z == 0.0) {
            if (out_pdf) |p| p.* = 0.0;
            return spec.specZero();
        }
        const wi = self.toLocalFWi(wi_render);
        return self.bxdf.fAndPdf(wo, wi, mode, refl_trans, out_pdf);
    }

    pub inline fn sampleF(
        self: *const BSDF,
        wo_render: Vec3,
        uc: Float,
        u_sample: Vec2,
        mode: TransportMode,
        refl_trans: BxDFReflTransFlags,
    ) BSDFSample {
        return self.sampleFSwl(wo_render, uc, u_sample, mode, refl_trans, null);
    }

    pub inline fn sampleFSwl(
        self: *const BSDF,
        wo_render: Vec3,
        uc: Float,
        u_sample: Vec2,
        mode: TransportMode,
        refl_trans: BxDFReflTransFlags,
        swl: ?*SampledWavelengths,
    ) BSDFSample {
        if (self.bxdf == .none) return BSDFSample.invalid();
        const wo = self.toLocal(wo_render);
        if (wo.z == 0.0 or !self.bxdf.flags().matchesReflTrans(refl_trans)) {
            return BSDFSample.invalid();
        }
        var bs = self.bxdf.sampleFSwl(wo, uc, u_sample, mode, refl_trans, swl);
        if (!bs.valid or !spec.specAnyNonzero(bs.f) or bs.pdf <= 0.0 or bs.wi.z == 0.0) {
            return BSDFSample.invalid();
        }
        bs.wi = self.fromLocal(bs.wi);
        return bs;
    }

    /// Hemispherical-directional reflectance estimate (exact pbrt-v4 BSDF::rho).
    pub inline fn rho(
        self: *const BSDF,
        wo_render: Vec3,
        uc_samples: []const Float,
        u_samples: []const Vec2,
    ) SampledSpectrum {
        const n = @min(uc_samples.len, u_samples.len);
        if (self.bxdf == .none or n == 0) return spec.specZero();
        const wo = self.toLocal(wo_render);
        if (wo.z == 0.0) return spec.specZero();
        var r = spec.specZero();
        for (0..n) |idx| {
            const bs = self.bxdf.sampleF(
                wo,
                uc_samples[idx],
                u_samples[idx],
                .radiance,
                BxDFReflTransFlags.all,
            );
            if (bs.valid and bs.pdf > 0.0) {
                r += bs.f * spec.specSplat(vm.absCosTheta(bs.wi)) / spec.specSplat(bs.pdf);
            }
        }
        return r / spec.specSplat(@floatFromInt(n));
    }

    /// Use v4's fixed local-frame samples for every G-buffer material, including diffuse.
    pub fn albedo(self: *const BSDF, wo: Vec3) SampledSpectrum {
        return self.rho(wo, &rho_uc_samples, &rho_u_samples);
    }

    pub inline fn forceDiffuse(self: *BSDF, wo: Vec3, uc: Float, u: Vec2) void {
        const reflectance = self.rho(wo, &.{uc}, &.{u});
        self.bxdf = BxDF.initDiffuse(reflectance);
    }
};

// ============================================================================
// 2. Unified Tagged Material Types & MaterialStore
// ============================================================================

pub const MaterialKind = enum(u8) {
    none = 0, // "interface" (and deprecated "none" / "")
    diffuse = 1, // "diffuse"
    diffuse_transmission = 2, // "diffusetransmission"
    conductor = 3, // "conductor"
    dielectric = 4, // "dielectric"
    thin_dielectric = 5, // "thindielectric"
    coated_diffuse = 6, // "coateddiffuse"
    coated_conductor = 7, // "coatedconductor"
    hair = 8, // "hair"
    measured = 9, // "measured"
    subsurface = 10, // "subsurface"
    mix = 11, // "mix"
};

pub const SubsurfaceMode = enum(u8) {
    sigma = 0, // explicit sigma_a_tex + sigma_s_tex (or v4 Wholemilk default)
    diffuse = 1, // reflectance_tex + mfp_tex -> subsurfaceFromDiffuse
    preset = 2, // named measured preset (e.g. "Skin1", "Marble", "Wholemilk")
};

pub const DiffuseMaterial = struct {
    reflectance_tex: i32 = -1, // spectrum tex id, -1 -> constant 0.5
};

pub const DiffuseTransmissionMaterial = struct {
    reflectance_tex: i32 = -1, // spectrum tex id, -1 -> constant 0.25
    transmittance_tex: i32 = -1, // spectrum tex id, -1 -> constant 0.25
    scale: Float = 1.0,
};

pub const ConductorMaterial = struct {
    eta_tex: i32 = -1, // spectrum tex id, -1 -> metal-Cu-eta (if reflectance_tex < 0)
    k_tex: i32 = -1, // spectrum tex id, -1 -> metal-Cu-k   (if reflectance_tex < 0)
    reflectance_tex: i32 = -1, // spectrum tex id, -1 if eta/k used
    uroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    vroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    remap_roughness: bool = true,
    baked_tr_valid: bool = false,
    baked_tr: TrowbridgeReitz = .{},
};

pub const DielectricMaterial = struct {
    eta_spec: PbrtSpectrum = PbrtSpectrum.constant(1.5), // constant or dispersive named/pwl spectrum
    uroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    vroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    remap_roughness: bool = true,
    baked_tr_valid: bool = false,
    baked_tr: TrowbridgeReitz = .{},
};

pub const ThinDielectricMaterial = struct {
    eta_spec: PbrtSpectrum = PbrtSpectrum.constant(1.5), // constant or dispersive named/pwl spectrum
};

pub const CoatedDiffuseMaterial = struct {
    reflectance_tex: i32 = -1, // spectrum tex id, -1 -> constant 0.5
    uroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    vroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    remap_roughness: bool = true,
    baked_tr_valid: bool = false,
    baked_tr: TrowbridgeReitz = .{},
    eta_spec: PbrtSpectrum = PbrtSpectrum.constant(1.5),
    thickness_tex: i32 = -1, // float tex id, -1 -> 0.01
    albedo_tex: i32 = -1, // spectrum tex id, -1 -> 0.0
    g_tex: i32 = -1, // float tex id, -1 -> 0.0
    max_depth: i32 = 10,
    n_samples: i32 = 1,
    two_sided: bool = true,
};

pub const CoatedConductorMaterial = struct {
    interface_uroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    interface_vroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    interface_eta_spec: PbrtSpectrum = PbrtSpectrum.constant(1.5),
    conductor_uroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    conductor_vroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    conductor_eta_tex: i32 = -1, // spectrum tex id, -1 -> Cu
    conductor_k_tex: i32 = -1, // spectrum tex id, -1 -> Cu
    reflectance_tex: i32 = -1, // spectrum tex id, -1 if eta/k used
    remap_roughness: bool = true,
    baked_if_tr_valid: bool = false,
    baked_cond_tr_valid: bool = false,
    baked_if_tr: TrowbridgeReitz = .{},
    baked_cond_tr: TrowbridgeReitz = .{},
    thickness_tex: i32 = -1, // float tex id, -1 -> 0.01
    albedo_tex: i32 = -1, // spectrum tex id, -1 -> 0.0
    g_tex: i32 = -1, // float tex id, -1 -> 0.0
    max_depth: i32 = 10,
    n_samples: i32 = 1,
    two_sided: bool = true,
};

pub const HairMaterial = struct {
    sigma_a_tex: i32 = -1, // spectrum tex id, -1 if unset
    color_tex: i32 = -1, // spectrum tex id, -1 if unset ("color" or "reflectance")
    eumelanin_tex: i32 = -1, // float tex id, -1 if unset
    pheomelanin_tex: i32 = -1, // float tex id, -1 if unset
    eta_tex: i32 = -1, // float tex id, -1 -> 1.55
    beta_m_tex: i32 = -1, // float tex id, -1 -> 0.3
    beta_n_tex: i32 = -1, // float tex id, -1 -> 0.3
    alpha_tex: i32 = -1, // float tex id, -1 -> 2.0 (degrees)
    baked_params_valid: bool = false,
    baked_sigma_a_valid: bool = false,
    baked_eta: Float = bxdf_mod.hair_default_eta,
    baked_bm: Float = bxdf_mod.hair_default_beta,
    baked_bn: Float = bxdf_mod.hair_default_beta,
    baked_alpha: Float = 2.0,
    baked_sigma_a_poly: RGBSigmoidPoly = .{},
    baked_sigma_a_scale: Float = 0.0,
};

pub const MeasuredMaterial = struct {
    data: ?*const MeasuredBxDFData = null,
};

pub const SubsurfaceMaterial = struct {
    mode: SubsurfaceMode = .sigma,
    eta: Float = bssrdf_mod.default_eta,
    g: Float = 0.0, // enforced 0.0 for preset
    scale: Float = 1.0,
    uroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    vroughness_tex: i32 = -1, // float tex id, -1 -> 0.0
    remap_roughness: bool = true,
    baked_tr_valid: bool = false,
    baked_tr: TrowbridgeReitz = .{},
    table: ?*const BSSRDFTable = null, // cached via getBssrdfTable(g, eta)
    preset_name_buf: [64]u8 = @splat(0),
    preset_name_len: u8 = 0,
    reflectance_tex: i32 = -1, // SubsurfaceMode.diffuse: spectrum tex id
    mfp_tex: i32 = -1, // SubsurfaceMode.diffuse: spectrum tex id (-1 -> 1.0)
    sigma_a_tex: i32 = -1, // SubsurfaceMode.sigma: spectrum tex id (-1 -> default)
    sigma_s_tex: i32 = -1, // SubsurfaceMode.sigma: spectrum tex id (-1 -> default)

    pub inline fn presetName(self: *const SubsurfaceMaterial) []const u8 {
        return self.preset_name_buf[0..self.preset_name_len];
    }

    pub fn setPresetName(self: *SubsurfaceMaterial, name: []const u8) void {
        const n = @min(name.len, self.preset_name_buf.len);
        @memcpy(self.preset_name_buf[0..n], name[0..n]);
        self.preset_name_len = @intCast(n);
    }
};

pub const MixMaterial = struct {
    mat_id: [2]i32 = .{ -1, -1 },
    keys: [2]u64 = .{ 0, 0 },
    amount_tex: i32 = -1, // float tex id, -1 -> constant 0.5
};

pub const Material = struct {
    has_subsurface: bool = false,
    normal_map_id: i32 = -1, // MIPMap id in TextureStore, or -1
    bump_tex_id: i32 = -1, // Float tex id in TextureStore, or -1
    displacement_tex_id: i32 = -1, // Float tex id in TextureStore, or -1
    data: Data = .{ .none = {} },

    pub const Data = union(MaterialKind) {
        none: void,
        diffuse: DiffuseMaterial,
        diffuse_transmission: DiffuseTransmissionMaterial,
        conductor: ConductorMaterial,
        dielectric: DielectricMaterial,
        thin_dielectric: ThinDielectricMaterial,
        coated_diffuse: CoatedDiffuseMaterial,
        coated_conductor: CoatedConductorMaterial,
        hair: HairMaterial,
        measured: MeasuredMaterial,
        subsurface: SubsurfaceMaterial,
        mix: MixMaterial,
    };

    pub inline fn kind(self: *const Material) MaterialKind {
        return std.meta.activeTag(self.data);
    }

    pub fn default(mat_kind: MaterialKind) Material {
        return switch (mat_kind) {
            .none => .{ .data = .{ .none = {} } },
            .diffuse => .{ .data = .{ .diffuse = .{} } },
            .diffuse_transmission => .{ .data = .{ .diffuse_transmission = .{} } },
            .conductor => .{ .data = .{ .conductor = .{} } },
            .dielectric => .{ .data = .{ .dielectric = .{} } },
            .thin_dielectric => .{ .data = .{ .thin_dielectric = .{} } },
            .coated_diffuse => .{ .data = .{ .coated_diffuse = .{} } },
            .coated_conductor => .{ .data = .{ .coated_conductor = .{} } },
            .hair => .{ .data = .{ .hair = .{} } },
            .measured => .{ .data = .{ .measured = .{} } },
            .subsurface => .{ .has_subsurface = true, .data = .{ .subsurface = .{} } },
            .mix => .{ .data = .{ .mix = .{} } },
        };
    }

    fn deinitResources(self: *Material, allocator: std.mem.Allocator) void {
        switch (self.data) {
            .dielectric => |*d| d.eta_spec.deinit(allocator),
            .thin_dielectric => |*td| td.eta_spec.deinit(allocator),
            .coated_diffuse => |*cd| cd.eta_spec.deinit(allocator),
            .coated_conductor => |*cc| cc.interface_eta_spec.deinit(allocator),
            else => {},
        }
    }
};

pub fn materialKindFromName(name: []const u8) ?MaterialKind {
    if (name.len == 0 or std.mem.eql(u8, name, "interface") or std.mem.eql(u8, name, "none")) {
        return .none;
    }
    if (std.mem.eql(u8, name, "diffuse")) return .diffuse;
    if (std.mem.eql(u8, name, "diffusetransmission")) return .diffuse_transmission;
    if (std.mem.eql(u8, name, "conductor")) return .conductor;
    if (std.mem.eql(u8, name, "dielectric")) return .dielectric;
    if (std.mem.eql(u8, name, "thindielectric")) return .thin_dielectric;
    if (std.mem.eql(u8, name, "coateddiffuse")) return .coated_diffuse;
    if (std.mem.eql(u8, name, "coatedconductor")) return .coated_conductor;
    if (std.mem.eql(u8, name, "hair")) return .hair;
    if (std.mem.eql(u8, name, "measured")) return .measured;
    if (std.mem.eql(u8, name, "subsurface")) return .subsurface;
    if (std.mem.eql(u8, name, "mix")) return .mix;
    return null;
}

/// v4 HashFloat(p, wo, mat0, mat1) with stable 64-bit material identities.
pub fn materialMixHash(p: Vec3, wo: Vec3, mat_a: i32, mat_b: i32) Float {
    return mixKeyHash(p, wo, @bitCast(@as(i64, mat_a)), @bitCast(@as(i64, mat_b)));
}

fn mixKeyHash(p: Vec3, wo: Vec3, key0: u64, key1: u64) Float {
    const Key = extern struct {
        p: Vec3,
        wo: Vec3,
        m0: u64,
        m1: u64,
    };
    comptime {
        std.debug.assert(@sizeOf(Key) == 6 * @sizeOf(Float) + 2 * @sizeOf(u64));
    }
    const key = Key{
        .p = p,
        .wo = wo,
        .m0 = key0,
        .m1 = key1,
    };
    const h = vm.murmurHash64A(std.mem.asBytes(&key), 0);
    return @as(Float, @floatFromInt(@as(u32, @truncate(h)))) * 0x1p-32;
}

// ============================================================================
// 3. Internal Helpers: Named Cu Cache, Roughness -> TR, Spectral Eta, Subsurface
// ============================================================================

var g_cu_eta_id: std.atomic.Value(i32) = .init(-2);
var g_cu_k_id: std.atomic.Value(i32) = .init(-2);

fn getCuEtaId() i32 {
    var id = g_cu_eta_id.load(.monotonic);
    if (id == -2) {
        @branchHint(.cold);
        id = spec_data.findNamedSpectrumId("metal-Cu-eta") orelse -1;
        g_cu_eta_id.store(id, .monotonic);
    }
    return id;
}

fn getCuKId() i32 {
    var id = g_cu_k_id.load(.monotonic);
    if (id == -2) {
        @branchHint(.cold);
        id = spec_data.findNamedSpectrumId("metal-Cu-k") orelse -1;
        g_cu_k_id.store(id, .monotonic);
    }
    return id;
}

/// Evaluate anisotropic Trowbridge-Reitz microfacet parameters from float textures.
/// Matches pbrt-v4 TrowbridgeReitzDistribution(ax, ay) + RoughnessToAlpha + 1e-4 floor
/// when !effectivelySmooth() (prevents blowup in D() for extreme anisotropy).
fn evalTr(
    tex_store: ?*const TextureStore,
    ctx: *const TexEvalContext,
    urough_tex: i32,
    vrough_tex: i32,
    remap_roughness: bool,
) TrowbridgeReitz {
    var urough: Float = if (urough_tex >= 0 and tex_store != null)
        tex_store.?.evalFloat(urough_tex, ctx)
    else
        0.0;
    var vrough: Float = if (vrough_tex >= 0 and tex_store != null)
        tex_store.?.evalFloat(vrough_tex, ctx)
    else
        0.0;
    if (!m.cfIsfinite(urough) or urough < 0.0) urough = 0.0;
    if (!m.cfIsfinite(vrough) or vrough < 0.0) vrough = 0.0;
    if (remap_roughness) {
        urough = TrowbridgeReitz.roughnessToAlpha(urough);
        vrough = TrowbridgeReitz.roughnessToAlpha(vrough);
    }
    var tr = TrowbridgeReitz.init(urough, vrough);
    if (!tr.isSmooth()) {
        tr.alpha_x = types.fmax(tr.alpha_x, 1e-4);
        tr.alpha_y = types.fmax(tr.alpha_y, 1e-4);
    }
    return tr;
}

/// Evaluate scalar or dispersive spectral IOR at hero wavelength swl.lambda[0].
/// CRITICAL pbrt-v4 parity: if eta_spec is non-constant (e.g. glass-BK7 or PWL),
/// terminates secondary wavelengths on swl!
fn evalEtaSpec(
    eta_spec: *const PbrtSpectrum,
    swl: ?*SampledWavelengths,
    out_is_dispersive: ?*bool,
) Float {
    const dispersive = (eta_spec.kind() != .constant);
    if (out_is_dispersive) |flag| flag.* = dispersive;

    var sampled_eta: Float = 1.5;
    if (!dispersive) {
        sampled_eta = eta_spec.data.constant * eta_spec.scale;
    } else {
        const lambda0: Float = if (swl) |s| s.lambda[0] else 550.0;
        sampled_eta = eta_spec.evalLambda(lambda0);
        if (swl) |s| s.terminateSecondary();
    }
    if (!m.cfIsfinite(sampled_eta) or sampled_eta <= 0.0) {
        sampled_eta = 1.0;
    }
    return sampled_eta;
}

const ConductorEtaK = struct {
    eta: SampledSpectrum,
    k: SampledSpectrum,
};

/// Evaluate conductor (eta, k) either from explicit textures, default Cu, or reflectance remap:
///   eta = 1, k = 2 * sqrt(R) / sqrt(max(1 - R, 1e-6))   (exact pbrt-v4 / c/ parity)
fn evalConductorEtaK(
    tex_store: ?*const TextureStore,
    ctx: *const TexEvalContext,
    swl: *const SampledWavelengths,
    eta_tex: i32,
    k_tex: i32,
    reflectance_tex: i32,
) ConductorEtaK {
    if (reflectance_tex >= 0 and eta_tex < 0 and k_tex < 0) {
        var r = if (tex_store) |ts|
            ts.evalSpectrum(reflectance_tex, ctx, swl)
        else
            spec.specSplat(0.5);
        r = spec.specClamp(r, 0.0, 0.9999);
        const one_minus_r = spec.specClamp(spec.specSplat(1.0) - r, 1e-6, 1.0);
        return .{
            .eta = spec.specSplat(1.0),
            .k = (spec.specSqrt(r) * spec.specSplat(2.0)) / spec.specSqrt(one_minus_r),
        };
    }
    const eta_val = if (eta_tex >= 0 and tex_store != null)
        spec.specClampZero(tex_store.?.evalSpectrum(eta_tex, ctx, swl))
    else
        spec.namedSpectrumSample(getCuEtaId(), swl);
    const k_val = if (k_tex >= 0 and tex_store != null)
        spec.specClampZero(tex_store.?.evalSpectrum(k_tex, ctx, swl))
    else
        spec.namedSpectrumSample(getCuKId(), swl);
    return .{ .eta = eta_val, .k = k_val };
}

const BakedUnboundedSrgb = struct {
    poly: RGBSigmoidPoly,
    scale: Float,
};

fn bakeUnboundedSrgb(rgb: Vec3) BakedUnboundedSrgb {
    const cl = Vec3.init(types.fmax(0.0, rgb.x), types.fmax(0.0, rgb.y), types.fmax(0.0, rgb.z));
    const sc = 2.0 * cl.maxComp();
    if (sc > 0.0) {
        const srgb = spec.getColorSpace(.srgb);
        return .{ .poly = spec.rgb2specScaled(srgb, cl, sc), .scale = sc };
    }
    return .{
        .poly = .{ .c0 = 0.0, .c1 = 0.0, .c2 = -types.inf },
        .scale = 0.0,
    };
}

fn tryConstFloatTex(ts: ?*const TextureStore, id: i32, def_val: Float) ?Float {
    if (id < 0) return def_val;
    const store = ts orelse return def_val;
    const idx: usize = @intCast(id);
    if (idx >= store.float_texs.items.len) return def_val;
    return switch (store.float_texs.items[idx]) {
        .constant => |v| v,
        else => null,
    };
}

fn tryBakeTr(
    ts: ?*const TextureStore,
    urough_tex: i32,
    vrough_tex: i32,
    remap_roughness: bool,
) ?TrowbridgeReitz {
    var ur = tryConstFloatTex(ts, urough_tex, 0.0) orelse return null;
    var vr = tryConstFloatTex(ts, vrough_tex, 0.0) orelse return null;
    if (!m.cfIsfinite(ur) or ur < 0.0) ur = 0.0;
    if (!m.cfIsfinite(vr) or vr < 0.0) vr = 0.0;
    if (remap_roughness) {
        ur = TrowbridgeReitz.roughnessToAlpha(ur);
        vr = TrowbridgeReitz.roughnessToAlpha(vr);
    }
    var tr = TrowbridgeReitz.init(ur, vr);
    if (!tr.isSmooth()) {
        tr.alpha_x = types.fmax(tr.alpha_x, 1e-4);
        tr.alpha_y = types.fmax(tr.alpha_y, 1e-4);
    }
    return tr;
}

// One-time thread-safe lazy caches for default Wholemilk subsurface & default brown hair
var g_wholemilk_lock: thread.SpinLock = .{};
var g_wholemilk_ready: std.atomic.Value(u32) = .init(0);
var g_wholemilk_sa_poly: RGBSigmoidPoly = .{};
var g_wholemilk_ss_poly: RGBSigmoidPoly = .{};
var g_wholemilk_sa_scale: Float = 0.0;
var g_wholemilk_ss_scale: Float = 0.0;

fn ensureWholemilkBaked() void {
    if (g_wholemilk_ready.load(.acquire) != 0) return;
    g_wholemilk_lock.lock();
    defer g_wholemilk_lock.unlock();
    if (g_wholemilk_ready.load(.monotonic) != 0) return;
    // v4's unnamed defaults use float literals in both precisions.
    const sa = bakeUnboundedSrgb(Vec3.init(@as(f32, 0.0011), @as(f32, 0.0024), @as(f32, 0.014)));
    const ss = bakeUnboundedSrgb(Vec3.init(@as(f32, 2.55), @as(f32, 3.21), @as(f32, 3.77)));
    g_wholemilk_sa_poly = sa.poly;
    g_wholemilk_sa_scale = sa.scale;
    g_wholemilk_ss_poly = ss.poly;
    g_wholemilk_ss_scale = ss.scale;
    g_wholemilk_ready.store(1, .release);
}

var g_default_hair_lock: thread.SpinLock = .{};
var g_default_hair_ready: std.atomic.Value(u32) = .init(0);
var g_default_hair_poly: RGBSigmoidPoly = .{};
var g_default_hair_scale: Float = 0.0;

fn ensureDefaultHairBaked() void {
    if (g_default_hair_ready.load(.acquire) != 0) return;
    g_default_hair_lock.lock();
    defer g_default_hair_lock.unlock();
    if (g_default_hair_ready.load(.monotonic) != 0) return;
    const rgb = bxdf_mod.hairConcentrationRgb(1.3, 0.0);
    const baked = bakeUnboundedSrgb(rgb);
    g_default_hair_poly = baked.poly;
    g_default_hair_scale = baked.scale;
    g_default_hair_ready.store(1, .release);
}

fn evalSubsurfaceSigmas(
    sub: *const SubsurfaceMaterial,
    tex_store: ?*const TextureStore,
    ctx: *const TexEvalContext,
    swl: *const SampledWavelengths,
    tbl: *const BSSRDFTable,
) SubsurfaceSigma {
    const sc = types.fmax(0.0, sub.scale);
    if (sub.mode == .preset and sub.preset_name_len > 0) {
        if (bssrdf_mod.sampleSubsurfacePreset(sub.presetName(), sc, swl)) |sig| {
            return .{
                .sigma_a = spec.specClampZero(sig.sigma_a),
                .sigma_s = spec.specClampZero(sig.sigma_s),
            };
        }
    } else if (sub.mode == .diffuse) {
        var mfree = if (sub.mfp_tex >= 0 and tex_store != null)
            tex_store.?.evalSpectrum(sub.mfp_tex, ctx, swl)
        else
            spec.specSplat(1.0);
        mfree = spec.specClampZero(mfree * spec.specSplat(sc));
        var r = if (sub.reflectance_tex >= 0 and tex_store != null)
            tex_store.?.evalSpectrum(sub.reflectance_tex, ctx, swl)
        else
            spec.specSplat(0.5);
        r = spec.specClamp(r, 0.0, 1.0);
        const sig = bssrdf_mod.subsurfaceFromDiffuse(tbl, r, mfree);
        return .{
            .sigma_a = spec.specClampZero(sig.sigma_a),
            .sigma_s = spec.specClampZero(sig.sigma_s),
        };
    } else if (sub.sigma_a_tex >= 0 and sub.sigma_s_tex >= 0 and tex_store != null) {
        const sa = tex_store.?.evalSpectrum(sub.sigma_a_tex, ctx, swl);
        const ss = tex_store.?.evalSpectrum(sub.sigma_s_tex, ctx, swl);
        const sv = spec.specSplat(sc);
        return .{
            .sigma_a = spec.specClampZero(sa * sv),
            .sigma_s = spec.specClampZero(ss * sv),
        };
    }

    // Fallback: pre-baked pbrt-v4 default Wholemilk (0.0011, 0.0024, 0.014) & (2.55, 3.21, 3.77) * scale
    ensureWholemilkBaked();
    return .{
        .sigma_a = spec.specClampZero(g_wholemilk_sa_poly.sample(swl) * spec.specSplat(g_wholemilk_sa_scale) * spec.specSplat(sc)),
        .sigma_s = spec.specClampZero(g_wholemilk_ss_poly.sample(swl) * spec.specSplat(g_wholemilk_ss_scale) * spec.specSplat(sc)),
    };
}

// ============================================================================
// 4. MaterialStore — Storage, Owned Measured Data, Named Lookup & Evaluation
// ============================================================================

pub const MaterialStore = struct {
    materials: std.ArrayList(Material) = .empty,
    owned_measured: std.ArrayList(*MeasuredBxDFData) = .empty,
    named: std.StringHashMapUnmanaged(i32) = .empty,
    /// Independent of the camera sampler seed (used to seed LayeredBxDF walks).
    render_seed: u32 = 0,

    pub fn init() MaterialStore {
        return .{};
    }

    pub fn deinit(self: *MaterialStore, allocator: std.mem.Allocator) void {
        for (self.materials.items) |*mat| {
            mat.deinitResources(allocator);
        }
        self.materials.deinit(allocator);

        for (self.owned_measured.items) |ptr| {
            ptr.deinit(allocator);
            allocator.destroy(ptr);
        }
        self.owned_measured.deinit(allocator);

        var key_it = self.named.keyIterator();
        while (key_it.next()) |key_ptr| {
            allocator.free(key_ptr.*);
        }
        self.named.deinit(allocator);
    }

    pub inline fn count(self: *const MaterialStore) usize {
        return self.materials.items.len;
    }

    pub inline fn get(self: *const MaterialStore, mat_id: i32) ?*const Material {
        if (mat_id < 0) return null;
        const idx: usize = @intCast(mat_id);
        if (idx >= self.materials.items.len) return null;
        return &self.materials.items[idx];
    }

    pub inline fn getMut(self: *MaterialStore, mat_id: i32) ?*Material {
        if (mat_id < 0) return null;
        const idx: usize = @intCast(mat_id);
        if (idx >= self.materials.items.len) return null;
        return &self.materials.items[idx];
    }

    /// Register or overwrite a named material mapping (dupes `name`, owned by store).
    pub fn registerNamed(self: *MaterialStore, allocator: std.mem.Allocator, name: []const u8, mat_id: i32) !void {
        if (self.named.getPtr(name)) |val_ptr| {
            val_ptr.* = mat_id;
            return;
        }
        const key_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(key_copy);
        try self.named.put(allocator, key_copy, mat_id);
    }

    pub fn findNamed(self: *const MaterialStore, name: []const u8) ?i32 {
        return self.named.get(name);
    }

    /// Pre-bake constant TrowbridgeReitz roughnesses & Hair melanin RGBSigmoidPoly once before render.
    pub fn bake(self: *MaterialStore, tex_store: ?*const TextureStore) void {
        for (self.materials.items) |*mat| {
            switch (mat.data) {
                .conductor => |*c| {
                    if (tryBakeTr(tex_store, c.uroughness_tex, c.vroughness_tex, c.remap_roughness)) |tr| {
                        c.baked_tr = tr;
                        c.baked_tr_valid = true;
                    } else {
                        c.baked_tr_valid = false;
                    }
                },
                .dielectric => |*d| {
                    if (tryBakeTr(tex_store, d.uroughness_tex, d.vroughness_tex, d.remap_roughness)) |tr| {
                        d.baked_tr = tr;
                        d.baked_tr_valid = true;
                    } else {
                        d.baked_tr_valid = false;
                    }
                },
                .coated_diffuse => |*cd| {
                    if (tryBakeTr(tex_store, cd.uroughness_tex, cd.vroughness_tex, cd.remap_roughness)) |tr| {
                        cd.baked_tr = tr;
                        cd.baked_tr_valid = true;
                    } else {
                        cd.baked_tr_valid = false;
                    }
                },
                .coated_conductor => |*cc| {
                    if (tryBakeTr(tex_store, cc.interface_uroughness_tex, cc.interface_vroughness_tex, cc.remap_roughness)) |tr| {
                        cc.baked_if_tr = tr;
                        cc.baked_if_tr_valid = true;
                    } else {
                        cc.baked_if_tr_valid = false;
                    }
                    if (tryBakeTr(tex_store, cc.conductor_uroughness_tex, cc.conductor_vroughness_tex, cc.remap_roughness)) |tr| {
                        cc.baked_cond_tr = tr;
                        cc.baked_cond_tr_valid = true;
                    } else {
                        cc.baked_cond_tr_valid = false;
                    }
                },
                .hair => |*h_mat| {
                    if (tryConstFloatTex(tex_store, h_mat.beta_m_tex, bxdf_mod.hair_default_beta)) |bm| {
                        if (tryConstFloatTex(tex_store, h_mat.beta_n_tex, bxdf_mod.hair_default_beta)) |bn| {
                            if (tryConstFloatTex(tex_store, h_mat.alpha_tex, 2.0)) |alpha| {
                                if (tryConstFloatTex(tex_store, h_mat.eta_tex, bxdf_mod.hair_default_eta)) |eta| {
                                    h_mat.baked_bm = types.fclamp(bm, 1e-2, 1.0);
                                    h_mat.baked_bn = types.fclamp(bn, 1e-2, 1.0);
                                    h_mat.baked_alpha = alpha;
                                    h_mat.baked_eta = eta;
                                    h_mat.baked_params_valid = true;
                                }
                            }
                        }
                    }
                    if (h_mat.sigma_a_tex < 0 and h_mat.color_tex < 0) {
                        var ce: Float = 0.0;
                        var cp: Float = 0.0;
                        var ok_mel = false;
                        if (h_mat.eumelanin_tex >= 0 or h_mat.pheomelanin_tex >= 0) {
                            if (tryConstFloatTex(tex_store, h_mat.eumelanin_tex, 0.0)) |e_val| {
                                if (tryConstFloatTex(tex_store, h_mat.pheomelanin_tex, 0.0)) |p_val| {
                                    ce = types.fmax(0.0, e_val);
                                    cp = types.fmax(0.0, p_val);
                                    ok_mel = true;
                                }
                            }
                        } else {
                            ce = 1.3;
                            cp = 0.0;
                            ok_mel = true;
                        }
                        if (ok_mel) {
                            const rgb = bxdf_mod.hairConcentrationRgb(ce, cp);
                            const baked = bakeUnboundedSrgb(rgb);
                            h_mat.baked_sigma_a_poly = baked.poly;
                            h_mat.baked_sigma_a_scale = baked.scale;
                            h_mat.baked_sigma_a_valid = true;
                        }
                    }
                },
                .subsurface => |*sub| {
                    if (tryBakeTr(tex_store, sub.uroughness_tex, sub.vroughness_tex, sub.remap_roughness)) |tr| {
                        sub.baked_tr = tr;
                        sub.baked_tr_valid = true;
                    } else {
                        sub.baked_tr_valid = false;
                    }
                },
                else => {},
            }
        }
    }

    pub fn add(self: *MaterialStore, allocator: std.mem.Allocator, mat_in: Material) !i32 {
        var mat = mat_in;
        // Finalize derived properties & BSSRDF table cache
        switch (mat.data) {
            .subsurface => |*sub| {
                mat.has_subsurface = true;
                if (!(sub.eta > 0.0) or !m.cfIsfinite(sub.eta)) {
                    sub.eta = bssrdf_mod.default_eta;
                }
                if (sub.mode == .preset) {
                    // Exact pbrt-v4: database stores reduced scattering coefficients -> enforce g=0
                    sub.g = 0.0;
                } else {
                    sub.g = types.fclamp(sub.g, -0.999, 0.999);
                }
                if (sub.table == null) {
                    sub.table = bssrdf_mod.getBssrdfTable(sub.g, sub.eta);
                }
            },
            .mix => |mx| {
                mat.has_subsurface = self.hasSubsurface(mx.mat_id[0]) or self.hasSubsurface(mx.mat_id[1]);
            },
            else => {
                mat.has_subsurface = false;
            },
        }

        const id: i32 = @intCast(self.materials.items.len);
        try self.materials.append(allocator, mat);
        return id;
    }

    pub fn setMaps(
        self: *MaterialStore,
        mat_id: i32,
        normal_map_id: i32,
        bump_tex_id: i32,
        displacement_tex_id: i32,
    ) void {
        const mat = self.getMut(mat_id) orelse return;
        mat.normal_map_id = normal_map_id;
        mat.bump_tex_id = bump_tex_id;
        mat.displacement_tex_id = displacement_tex_id;
    }

    // ---- Typed Material Registration Constructors (all 12 material kinds) ----

    pub fn addInterface(self: *MaterialStore, allocator: std.mem.Allocator) !i32 {
        return self.add(allocator, Material.default(.none));
    }

    pub fn addDiffuse(self: *MaterialStore, allocator: std.mem.Allocator, reflectance_tex: i32) !i32 {
        var mat = Material.default(.diffuse);
        mat.data.diffuse.reflectance_tex = reflectance_tex;
        return self.add(allocator, mat);
    }

    pub fn addDiffuseTransmission(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        reflectance_tex: i32,
        transmittance_tex: i32,
        scale: Float,
    ) !i32 {
        var mat = Material.default(.diffuse_transmission);
        mat.data.diffuse_transmission.reflectance_tex = reflectance_tex;
        mat.data.diffuse_transmission.transmittance_tex = transmittance_tex;
        mat.data.diffuse_transmission.scale = scale;
        return self.add(allocator, mat);
    }

    pub fn addConductor(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        eta_tex: i32,
        k_tex: i32,
        reflectance_tex: i32,
        uroughness_tex: i32,
        vroughness_tex: i32,
        remap_roughness: bool,
    ) !i32 {
        var mat = Material.default(.conductor);
        mat.data.conductor.eta_tex = eta_tex;
        mat.data.conductor.k_tex = k_tex;
        mat.data.conductor.reflectance_tex = reflectance_tex;
        mat.data.conductor.uroughness_tex = uroughness_tex;
        mat.data.conductor.vroughness_tex = vroughness_tex;
        mat.data.conductor.remap_roughness = remap_roughness;
        return self.add(allocator, mat);
    }

    pub fn addDielectric(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        eta_spec: PbrtSpectrum,
        uroughness_tex: i32,
        vroughness_tex: i32,
        remap_roughness: bool,
    ) !i32 {
        var mat = Material.default(.dielectric);
        mat.data.dielectric.eta_spec = eta_spec;
        mat.data.dielectric.uroughness_tex = uroughness_tex;
        mat.data.dielectric.vroughness_tex = vroughness_tex;
        mat.data.dielectric.remap_roughness = remap_roughness;
        return self.add(allocator, mat);
    }

    pub fn addThinDielectric(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        eta_spec: PbrtSpectrum,
    ) !i32 {
        var mat = Material.default(.thin_dielectric);
        mat.data.thin_dielectric.eta_spec = eta_spec;
        return self.add(allocator, mat);
    }

    pub fn addCoatedDiffuse(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        reflectance_tex: i32,
        uroughness_tex: i32,
        vroughness_tex: i32,
        remap_roughness: bool,
        eta_spec: PbrtSpectrum,
        thickness_tex: i32,
        albedo_tex: i32,
        g_tex: i32,
        max_depth: i32,
        n_samples: i32,
        two_sided: bool,
    ) !i32 {
        var mat = Material.default(.coated_diffuse);
        mat.data.coated_diffuse.reflectance_tex = reflectance_tex;
        mat.data.coated_diffuse.uroughness_tex = uroughness_tex;
        mat.data.coated_diffuse.vroughness_tex = vroughness_tex;
        mat.data.coated_diffuse.remap_roughness = remap_roughness;
        mat.data.coated_diffuse.eta_spec = eta_spec;
        mat.data.coated_diffuse.thickness_tex = thickness_tex;
        mat.data.coated_diffuse.albedo_tex = albedo_tex;
        mat.data.coated_diffuse.g_tex = g_tex;
        mat.data.coated_diffuse.max_depth = max_depth;
        mat.data.coated_diffuse.n_samples = if (n_samples > 0) n_samples else 1;
        mat.data.coated_diffuse.two_sided = two_sided;
        return self.add(allocator, mat);
    }

    pub fn addCoatedConductor(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        interface_uroughness_tex: i32,
        interface_vroughness_tex: i32,
        interface_eta_spec: PbrtSpectrum,
        conductor_uroughness_tex: i32,
        conductor_vroughness_tex: i32,
        conductor_eta_tex: i32,
        conductor_k_tex: i32,
        reflectance_tex: i32,
        remap_roughness: bool,
        thickness_tex: i32,
        albedo_tex: i32,
        g_tex: i32,
        max_depth: i32,
        n_samples: i32,
        two_sided: bool,
    ) !i32 {
        var mat = Material.default(.coated_conductor);
        mat.data.coated_conductor.interface_uroughness_tex = interface_uroughness_tex;
        mat.data.coated_conductor.interface_vroughness_tex = interface_vroughness_tex;
        mat.data.coated_conductor.interface_eta_spec = interface_eta_spec;
        mat.data.coated_conductor.conductor_uroughness_tex = conductor_uroughness_tex;
        mat.data.coated_conductor.conductor_vroughness_tex = conductor_vroughness_tex;
        mat.data.coated_conductor.conductor_eta_tex = conductor_eta_tex;
        mat.data.coated_conductor.conductor_k_tex = conductor_k_tex;
        mat.data.coated_conductor.reflectance_tex = reflectance_tex;
        mat.data.coated_conductor.remap_roughness = remap_roughness;
        mat.data.coated_conductor.thickness_tex = thickness_tex;
        mat.data.coated_conductor.albedo_tex = albedo_tex;
        mat.data.coated_conductor.g_tex = g_tex;
        mat.data.coated_conductor.max_depth = max_depth;
        mat.data.coated_conductor.n_samples = if (n_samples > 0) n_samples else 1;
        mat.data.coated_conductor.two_sided = two_sided;
        return self.add(allocator, mat);
    }

    pub fn addHair(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        sigma_a_tex: i32,
        color_tex: i32,
        eumelanin_tex: i32,
        pheomelanin_tex: i32,
        eta_tex: i32,
        beta_m_tex: i32,
        beta_n_tex: i32,
        alpha_tex: i32,
    ) !i32 {
        var mat = Material.default(.hair);
        mat.data.hair.sigma_a_tex = sigma_a_tex;
        mat.data.hair.color_tex = color_tex;
        mat.data.hair.eumelanin_tex = eumelanin_tex;
        mat.data.hair.pheomelanin_tex = pheomelanin_tex;
        mat.data.hair.eta_tex = eta_tex;
        mat.data.hair.beta_m_tex = beta_m_tex;
        mat.data.hair.beta_n_tex = beta_n_tex;
        mat.data.hair.alpha_tex = alpha_tex;
        return self.add(allocator, mat);
    }

    /// Take ownership of a `MeasuredBxDFData` value into the store's owned pool (freed on `deinit`).
    /// Returned pointer stays stable for the lifetime of the store and can be shared across materials.
    /// On error, ownership of `data`'s buffers is NOT consumed (caller's errdefer should free it).
    pub fn takeMeasuredData(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        data: MeasuredBxDFData,
    ) !*const MeasuredBxDFData {
        const ptr = try allocator.create(MeasuredBxDFData);
        errdefer allocator.destroy(ptr);
        ptr.* = data;
        try self.owned_measured.append(allocator, ptr);
        return ptr;
    }

    /// Add a measured material referencing an existing `MeasuredBxDFData` (borrowed or from `takeMeasuredData`).
    pub fn addMeasured(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        data: ?*const MeasuredBxDFData,
    ) !i32 {
        var mat = Material.default(.measured);
        mat.data.measured.data = data;
        return self.add(allocator, mat);
    }

    /// Add a measured material taking ownership of `data` (freed automatically on `deinit`).
    /// On error, ownership of `data`'s buffers is NOT consumed.
    pub fn addMeasuredOwned(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        data: MeasuredBxDFData,
    ) !i32 {
        const ptr = try self.takeMeasuredData(allocator, data);
        errdefer {
            const popped = self.owned_measured.pop().?;
            allocator.destroy(popped);
        }
        return self.addMeasured(allocator, ptr);
    }

    /// Load a `.bsdf` RGL binary tensor file from disk and register an owned measured material.
    pub fn loadMeasured(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !i32 {
        var data = try MeasuredBxDFData.loadFile(allocator, path);
        errdefer data.deinit(allocator);
        return self.addMeasuredOwned(allocator, data);
    }

    pub fn addSubsurfacePreset(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        preset_name: []const u8,
        scale: Float,
        eta: Float,
        uroughness_tex: i32,
        vroughness_tex: i32,
        remap_roughness: bool,
    ) !i32 {
        var mat = Material.default(.subsurface);
        mat.data.subsurface.mode = .preset;
        mat.data.subsurface.scale = scale;
        mat.data.subsurface.eta = if (eta > 0.0) eta else bssrdf_mod.default_eta;
        mat.data.subsurface.g = 0.0;
        mat.data.subsurface.uroughness_tex = uroughness_tex;
        mat.data.subsurface.vroughness_tex = vroughness_tex;
        mat.data.subsurface.remap_roughness = remap_roughness;
        mat.data.subsurface.setPresetName(preset_name);
        return self.add(allocator, mat);
    }

    pub fn addSubsurfaceDiffuse(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        reflectance_tex: i32,
        mfp_tex: i32,
        scale: Float,
        g: Float,
        eta: Float,
        uroughness_tex: i32,
        vroughness_tex: i32,
        remap_roughness: bool,
    ) !i32 {
        var mat = Material.default(.subsurface);
        mat.data.subsurface.mode = .diffuse;
        mat.data.subsurface.reflectance_tex = reflectance_tex;
        mat.data.subsurface.mfp_tex = mfp_tex;
        mat.data.subsurface.scale = scale;
        mat.data.subsurface.g = g;
        mat.data.subsurface.eta = if (eta > 0.0) eta else bssrdf_mod.default_eta;
        mat.data.subsurface.uroughness_tex = uroughness_tex;
        mat.data.subsurface.vroughness_tex = vroughness_tex;
        mat.data.subsurface.remap_roughness = remap_roughness;
        return self.add(allocator, mat);
    }

    pub fn addSubsurfaceSigma(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        sigma_a_tex: i32,
        sigma_s_tex: i32,
        scale: Float,
        g: Float,
        eta: Float,
        uroughness_tex: i32,
        vroughness_tex: i32,
        remap_roughness: bool,
    ) !i32 {
        var mat = Material.default(.subsurface);
        mat.data.subsurface.mode = .sigma;
        mat.data.subsurface.sigma_a_tex = sigma_a_tex;
        mat.data.subsurface.sigma_s_tex = sigma_s_tex;
        mat.data.subsurface.scale = scale;
        mat.data.subsurface.g = g;
        mat.data.subsurface.eta = if (eta > 0.0) eta else bssrdf_mod.default_eta;
        mat.data.subsurface.uroughness_tex = uroughness_tex;
        mat.data.subsurface.vroughness_tex = vroughness_tex;
        mat.data.subsurface.remap_roughness = remap_roughness;
        return self.add(allocator, mat);
    }

    pub fn addMix(
        self: *MaterialStore,
        allocator: std.mem.Allocator,
        mat_a: i32,
        mat_b: i32,
        amount_tex: i32,
    ) !i32 {
        var mat = Material.default(.mix);
        mat.data.mix.mat_id = .{ mat_a, mat_b };
        // Hand-built materials have no names. The parser supplies name keys.
        mat.data.mix.keys = .{ @bitCast(@as(i64, mat_a)), @bitCast(@as(i64, mat_b)) };
        mat.data.mix.amount_tex = amount_tex;
        return self.add(allocator, mat);
    }

    // ---- Queries ----

    pub inline fn isTransparent(self: *const MaterialStore, mat_id: i32) bool {
        const mat = self.get(mat_id) orelse return true;
        return mat.kind() == .none;
    }

    pub inline fn isInterface(self: *const MaterialStore, mat_id: i32) bool {
        return self.isTransparent(mat_id);
    }

    pub inline fn hasSubsurface(self: *const MaterialStore, mat_id: i32) bool {
        const mat = self.get(mat_id) orelse return false;
        return mat.has_subsurface;
    }

    pub inline fn isMix(self: *const MaterialStore, mat_id: i32) bool {
        const mat = self.get(mat_id) orelse return false;
        return mat.kind() == .mix;
    }

    // ---- Mix Resolution, Bump/Normal, BSSRDF, BSDF & AOV Albedo ----

    /// Recursively resolves nested MixMaterials to a concrete material id.
    /// - If `u_mix >= 0.0` (in [0, 1)), uses conditional-probability remapping across nested mixes
    ///   so a single uniform sample yields exact independent weights at every depth.
    /// - If `u_mix < 0.0` (e.g. -1.0), uses exact pbrt-v4 HashFloat(p, wo, m0, m1) at each node.
    pub fn resolveMix(
        self: *const MaterialStore,
        tex_store: ?*const TextureStore,
        mat_id: i32,
        si: ?*const SurfaceInteraction,
        u_mix: Float,
    ) i32 {
        const use_hash = !(u_mix >= 0.0 and m.cfIsfinite(u_mix));
        var u_cur: Float = if (use_hash) 0.0 else types.fmin(u_mix, types.one_minus_eps);

        const ctx: TexEvalContext = if (si) |s| TexEvalContext.fromSurfaceInteraction(s) else .{};

        var cur = mat_id;
        // An acyclic chain visits at most the number of stored materials.
        for (0..self.materials.items.len) |_| {
            const mat = self.get(cur) orelse return cur;
            if (mat.data != .mix) return cur;
            const mx = &mat.data.mix;

            var amt: Float = if (mx.amount_tex >= 0 and tex_store != null)
                tex_store.?.evalFloat(mx.amount_tex, &ctx)
            else
                0.5;
            if (!m.cfIsfinite(amt)) amt = 0.5;
            amt = types.fclamp(amt, 0.0, 1.0);

            if (amt <= 0.0) {
                cur = mx.mat_id[0];
            } else if (amt >= 1.0) {
                cur = mx.mat_id[1];
            } else {
                const u_draw: Float = if (use_hash)
                    mixKeyHash(
                        if (si) |s| s.p else Vec3.zero(),
                        if (si) |s| s.wo else Vec3.init(0.0, 0.0, 1.0),
                        mx.keys[0],
                        mx.keys[1],
                    )
                else
                    u_cur;
                if (amt < u_draw) {
                    cur = mx.mat_id[0];
                    if (!use_hash) {
                        u_cur = types.fclamp((u_cur - amt) / (1.0 - amt), 0.0, types.one_minus_eps);
                    }
                } else {
                    cur = mx.mat_id[1];
                    if (!use_hash) {
                        u_cur = types.fclamp(u_cur / amt, 0.0, types.one_minus_eps);
                    }
                }
            }
        }
        return cur;
    }

    /// Alias for `resolveMix`.
    pub const evalMixMaterial = resolveMix;

    /// Applies `normal_map_id` (level-0 Bilerp) if >= 0, else `bump_tex_id` (or `displacement_tex_id`) if >= 0.
    pub fn applyBumpOrNormal(
        self: *const MaterialStore,
        tex_store: ?*const TextureStore,
        mat_id: i32,
        si: *SurfaceInteraction,
    ) void {
        const ts = tex_store orelse return;
        const mat = self.get(mat_id) orelse return;
        switch (mat.kind()) {
            .none, .mix, .hair => return,
            else => {},
        }

        if (mat.normal_map_id >= 0) {
            if (ts.getMipmap(mat.normal_map_id)) |mm| {
                tex.normalMap(mm, si);
            }
        } else if (mat.bump_tex_id >= 0) {
            tex.bumpMap(ts, mat.bump_tex_id, si);
        } else if (mat.displacement_tex_id >= 0) {
            tex.bumpMap(ts, mat.displacement_tex_id, si);
        }
    }

    /// Evaluates TabulatedBSSRDF for a resolved `.subsurface` material (returns `null` otherwise).
    pub fn getBssrdf(
        self: *const MaterialStore,
        tex_store: ?*const TextureStore,
        mat_id: i32,
        si: *const SurfaceInteraction,
        swl: *const SampledWavelengths,
    ) ?TabulatedBSSRDF {
        const mat = self.get(mat_id) orelse return null;
        if (mat.data != .subsurface) return null;
        const sub = &mat.data.subsurface;

        const tbl = sub.table orelse bssrdf_mod.getBssrdfTable(sub.g, sub.eta);
        const ctx = TexEvalContext.fromSurfaceInteraction(si);
        const sig = evalSubsurfaceSigmas(sub, tex_store, &ctx, swl, tbl);

        // Keep the original shading frame for SampleSp, including its rounding.
        var ns = si.shading.n;
        if (!(ns.lenSq() > 0) or !m.cfIsfinite(ns.lenSq())) ns = si.n;
        return TabulatedBSSRDF.init(si.p, ns, si.wo, sub.eta, sig.sigma_a, sig.sigma_s, tbl);
    }

    /// Full surface material evaluation:
    ///   1. Resolves nested MixMaterial -> updates `si.material_id`
    ///   2. Returns `null` immediately for `.none` ("interface")
    ///   3. Applies NormalMap or BumpMap / Displacement to `si.shading`
    ///   4. Evaluates exact `BSDF` (and optional `TabulatedBSSRDF` if Subsurface and `out_bssrdf != null`)
    ///   5. Terminates secondary wavelengths on dispersive dielectric / thin / coated materials
    pub fn evalBsdf(
        self: *const MaterialStore,
        tex_store: ?*const TextureStore,
        mat_id: i32,
        si: *SurfaceInteraction,
        swl: *SampledWavelengths,
        u_mix: Float,
        allow_multiple_lobes: bool,
        transport_mode: TransportMode,
        out_bssrdf: ?*?TabulatedBSSRDF,
    ) ?BSDF {
        _ = allow_multiple_lobes;
        _ = transport_mode;
        if (out_bssrdf) |ob| ob.* = null;

        // 1. Recursively resolve nested MixMaterial
        const resolved_id = self.resolveMix(tex_store, mat_id, si, u_mix);
        si.material_id = resolved_id;

        const mat = self.get(resolved_id) orelse return null;
        if (mat.kind() == .none or mat.kind() == .mix) return null;

        // 2. Apply NormalMap or BumpMap / Displacement before evaluating BSDF
        self.applyBumpOrNormal(tex_store, resolved_id, si);

        const ctx = TexEvalContext.fromSurfaceInteraction(si);
        var bxdf_val: BxDF = BxDF.initNone();

        switch (mat.data) {
            .diffuse => |d| {
                var r = if (d.reflectance_tex >= 0 and tex_store != null)
                    tex_store.?.evalSpectrum(d.reflectance_tex, &ctx, swl)
                else
                    spec.specSplat(0.5);
                r = spec.specClamp(r, 0.0, 1.0);
                bxdf_val = BxDF.initDiffuse(r);
            },
            .diffuse_transmission => |dt| {
                const sc = types.fmax(0.0, dt.scale);
                var r = if (dt.reflectance_tex >= 0 and tex_store != null)
                    tex_store.?.evalSpectrum(dt.reflectance_tex, &ctx, swl)
                else
                    spec.specSplat(0.25);
                var t = if (dt.transmittance_tex >= 0 and tex_store != null)
                    tex_store.?.evalSpectrum(dt.transmittance_tex, &ctx, swl)
                else
                    spec.specSplat(0.25);
                const sv = spec.specSplat(sc);
                r = spec.specClamp(r * sv, 0.0, 1.0);
                t = spec.specClamp(t * sv, 0.0, 1.0);
                bxdf_val = BxDF.initDiffuseTransmission(r, t, 1.0);
            },
            .conductor => |c| {
                const ek = evalConductorEtaK(
                    tex_store,
                    &ctx,
                    swl,
                    c.eta_tex,
                    c.k_tex,
                    c.reflectance_tex,
                );
                const tr = if (c.baked_tr_valid)
                    c.baked_tr
                else
                    evalTr(tex_store, &ctx, c.uroughness_tex, c.vroughness_tex, c.remap_roughness);
                bxdf_val = BxDF.initConductor(tr, ek.eta, ek.k);
            },
            .dielectric => |*d| {
                var is_disp = false;
                const eta = evalEtaSpec(&d.eta_spec, swl, &is_disp);
                const tr = if (d.baked_tr_valid)
                    d.baked_tr
                else
                    evalTr(tex_store, &ctx, d.uroughness_tex, d.vroughness_tex, d.remap_roughness);
                bxdf_val = BxDF.initDielectric(eta, tr);
                bxdf_val.dielectric.is_dispersive = is_disp;
            },
            .thin_dielectric => |*td| {
                var is_disp = false;
                const eta = evalEtaSpec(&td.eta_spec, swl, &is_disp);
                bxdf_val = BxDF.initThinDielectric(eta);
                bxdf_val.thin_dielectric.is_dispersive = is_disp;
            },
            .coated_diffuse => |*cd| {
                var r = if (cd.reflectance_tex >= 0 and tex_store != null)
                    tex_store.?.evalSpectrum(cd.reflectance_tex, &ctx, swl)
                else
                    spec.specSplat(0.5);
                r = spec.specClamp(r, 0.0, 1.0);

                const top_tr = if (cd.baked_tr_valid)
                    cd.baked_tr
                else
                    evalTr(tex_store, &ctx, cd.uroughness_tex, cd.vroughness_tex, cd.remap_roughness);
                const eta = evalEtaSpec(&cd.eta_spec, swl, null);

                const thick: Float = if (cd.thickness_tex >= 0 and tex_store != null)
                    tex_store.?.evalFloat(cd.thickness_tex, &ctx)
                else
                    0.01;
                var albedo = if (cd.albedo_tex >= 0 and tex_store != null)
                    tex_store.?.evalSpectrum(cd.albedo_tex, &ctx, swl)
                else
                    spec.specZero();
                albedo = spec.specClamp(albedo, 0.0, 1.0);
                var g: Float = if (cd.g_tex >= 0 and tex_store != null)
                    tex_store.?.evalFloat(cd.g_tex, &ctx)
                else
                    0.0;
                g = types.fclamp(g, -1.0, 1.0);

                bxdf_val = BxDF.initCoatedDiffuse(
                    top_tr,
                    eta,
                    r,
                    thick,
                    albedo,
                    g,
                    cd.max_depth,
                    cd.n_samples,
                    cd.two_sided,
                );
                bxdf_val.coated_diffuse.seed = self.render_seed;
            },
            .coated_conductor => |*cc| {
                const if_tr = if (cc.baked_if_tr_valid)
                    cc.baked_if_tr
                else
                    evalTr(
                        tex_store,
                        &ctx,
                        cc.interface_uroughness_tex,
                        cc.interface_vroughness_tex,
                        cc.remap_roughness,
                    );
                const ieta = evalEtaSpec(&cc.interface_eta_spec, swl, null);

                const ek = evalConductorEtaK(
                    tex_store,
                    &ctx,
                    swl,
                    cc.conductor_eta_tex,
                    cc.conductor_k_tex,
                    cc.reflectance_tex,
                );
                // Divide each channel directly, as in CoatedConductorMaterial::GetBxDF.
                const ce = ek.eta / spec.specSplat(ieta);
                const ck = ek.k / spec.specSplat(ieta);

                const cond_tr = if (cc.baked_cond_tr_valid)
                    cc.baked_cond_tr
                else
                    evalTr(
                        tex_store,
                        &ctx,
                        cc.conductor_uroughness_tex,
                        cc.conductor_vroughness_tex,
                        cc.remap_roughness,
                    );
                const thick: Float = if (cc.thickness_tex >= 0 and tex_store != null)
                    tex_store.?.evalFloat(cc.thickness_tex, &ctx)
                else
                    0.01;
                var albedo = if (cc.albedo_tex >= 0 and tex_store != null)
                    tex_store.?.evalSpectrum(cc.albedo_tex, &ctx, swl)
                else
                    spec.specZero();
                albedo = spec.specClamp(albedo, 0.0, 1.0);
                var g: Float = if (cc.g_tex >= 0 and tex_store != null)
                    tex_store.?.evalFloat(cc.g_tex, &ctx)
                else
                    0.0;
                g = types.fclamp(g, -1.0, 1.0);

                bxdf_val = BxDF.initCoatedConductor(
                    if_tr,
                    ieta,
                    cond_tr,
                    ce,
                    ck,
                    thick,
                    albedo,
                    g,
                    cc.max_depth,
                    cc.n_samples,
                    cc.two_sided,
                );
                bxdf_val.coated_conductor.seed = self.render_seed;
            },
            .hair => |*h_mat| {
                var bm: Float = undefined;
                var bn: Float = undefined;
                var alpha: Float = undefined;
                var eta: Float = undefined;
                if (h_mat.baked_params_valid) {
                    bm = h_mat.baked_bm;
                    bn = h_mat.baked_bn;
                    alpha = h_mat.baked_alpha;
                    eta = h_mat.baked_eta;
                } else {
                    bm = if (h_mat.beta_m_tex >= 0 and tex_store != null)
                        tex_store.?.evalFloat(h_mat.beta_m_tex, &ctx)
                    else
                        bxdf_mod.hair_default_beta;
                    bn = if (h_mat.beta_n_tex >= 0 and tex_store != null)
                        tex_store.?.evalFloat(h_mat.beta_n_tex, &ctx)
                    else
                        bxdf_mod.hair_default_beta;
                    bm = types.fclamp(bm, 1e-2, 1.0);
                    bn = types.fclamp(bn, 1e-2, 1.0);
                    alpha = if (h_mat.alpha_tex >= 0 and tex_store != null)
                        tex_store.?.evalFloat(h_mat.alpha_tex, &ctx)
                    else
                        2.0;
                    eta = if (h_mat.eta_tex >= 0 and tex_store != null)
                        tex_store.?.evalFloat(h_mat.eta_tex, &ctx)
                    else
                        bxdf_mod.hair_default_eta;
                }

                var sig_a: SampledSpectrum = undefined;
                if (h_mat.baked_sigma_a_valid) {
                    sig_a = if (h_mat.baked_sigma_a_scale > 0.0)
                        h_mat.baked_sigma_a_poly.sample(swl) * spec.specSplat(h_mat.baked_sigma_a_scale)
                    else
                        spec.specZero();
                } else if (h_mat.sigma_a_tex >= 0 and tex_store != null) {
                    sig_a = spec.specClampZero(tex_store.?.evalSpectrum(h_mat.sigma_a_tex, &ctx, swl));
                } else if (h_mat.color_tex >= 0 and tex_store != null) {
                    const c = spec.specClamp(
                        tex_store.?.evalSpectrum(h_mat.color_tex, &ctx, swl),
                        0.0,
                        1.0,
                    );
                    sig_a = bxdf_mod.hairSigmaAFromReflectance(c, bn);
                } else if (h_mat.eumelanin_tex >= 0 or h_mat.pheomelanin_tex >= 0) {
                    const ce: Float = if (h_mat.eumelanin_tex >= 0 and tex_store != null)
                        types.fmax(0.0, tex_store.?.evalFloat(h_mat.eumelanin_tex, &ctx))
                    else
                        0.0;
                    const cp: Float = if (h_mat.pheomelanin_tex >= 0 and tex_store != null)
                        types.fmax(0.0, tex_store.?.evalFloat(h_mat.pheomelanin_tex, &ctx))
                    else
                        0.0;
                    sig_a = bxdf_mod.hairSigmaAFromConcentration(ce, cp, swl);
                } else {
                    // Pre-baked default brown-ish hair (ce = 1.3, cp = 0.0) matching pbrt-v4
                    ensureDefaultHairBaked();
                    sig_a = g_default_hair_poly.sample(swl) * spec.specSplat(g_default_hair_scale);
                }

                const h = -1.0 + 2.0 * si.uv.y;
                bxdf_val = BxDF.initHair(h, eta, sig_a, bm, bn, alpha);
            },
            .measured => |ms| {
                const data = ms.data orelse return null;
                bxdf_val = BxDF.initMeasured(data, swl);
            },
            .subsurface => |*sub| {
                const tr = if (sub.baked_tr_valid)
                    sub.baked_tr
                else
                    evalTr(tex_store, &ctx, sub.uroughness_tex, sub.vroughness_tex, sub.remap_roughness);
                bxdf_val = BxDF.initDielectric(sub.eta, tr);

                // A null output defers texture and diffusion work until transmission.
                if (out_bssrdf) |ob| {
                    ob.* = self.getBssrdf(tex_store, resolved_id, si, swl);
                }
            },
            .none, .mix => return null,
        }

        return BSDF.fromSi(si, bxdf_val);
    }

    /// Evaluates surface albedo for GBufferFilm AOV (does NOT mutate caller `si` or `swl`).
    pub fn evalAlbedo(
        self: *const MaterialStore,
        tex_store: ?*const TextureStore,
        mat_id: i32,
        si: *const SurfaceInteraction,
        swl: *const SampledWavelengths,
    ) SampledSpectrum {
        const resolved_id = self.resolveMix(tex_store, mat_id, si, -1.0);
        const mat = self.get(resolved_id) orelse return spec.specZero();
        if (mat.kind() == .none or mat.kind() == .mix) return spec.specZero();

        var local_si = si.*;
        var local_swl = swl.*;
        const bsdf = self.evalBsdf(
            tex_store,
            resolved_id,
            &local_si,
            &local_swl,
            -1.0,
            true,
            .radiance,
            null,
        ) orelse return spec.specZero();

        return bsdf.albedo(local_si.wo);
    }
};

// ============================================================================
// 5. Unit Tests (FP32 & FP64 — Zero Leaks under std.testing.allocator)
// ============================================================================

fn makeTestSi() SurfaceInteraction {
    var si = SurfaceInteraction{};
    si.p = Vec3.init(0.25, -0.5, 1.25);
    si.n = Vec3.init(0.0, 0.0, 1.0);
    si.wo = Vec3.init(0.3, -0.4, 0.8660254).norm();
    si.uv = Vec2.init(0.4, 0.65);
    si.dpdu = Vec3.init(1.0, 0.0, 0.0);
    si.dpdv = Vec3.init(0.0, 1.0, 0.0);
    si.shading.n = Vec3.init(0.0, 0.0, 1.0);
    si.shading.dpdu = Vec3.init(1.0, 0.0, 0.0);
    si.shading.dpdv = Vec3.init(0.0, 1.0, 0.0);
    si.dudx = 0.01;
    si.dvdy = 0.01;
    return si;
}

fn makeTiltedSi() SurfaceInteraction {
    var si = makeTestSi();
    const n = Vec3.init(0.3, 0.4, 0.8660254).norm();
    const cs = vm.coordinateSystem(n);
    si.n = n;
    si.shading.n = n;
    si.dpdu = cs.v2;
    si.dpdv = cs.v3;
    si.shading.dpdu = cs.v2;
    si.shading.dpdv = cs.v3;
    si.wo = n.scale(0.8).add(cs.v2.scale(0.5)).add(cs.v3.scale(0.33)).norm();
    return si;
}

fn buildSyntheticMeasuredBsdf(allocator: std.mem.Allocator) !MeasuredBxDFData {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);

    const FieldSpec = struct {
        name: []const u8,
        shape: []const u64,
        vals: []const f32,
    };
    const phi_vals = [_]f32{ 0.0, 1.0 };
    const theta_vals = [_]f32{ 0.0, 1.5 };
    const wl_vals = [_]f32{ 400.0, 700.0 };
    const grid2x2 = [_]f32{ 1.0, 1.0, 1.0, 1.0 };
    const grid16: [16]f32 = @splat(1.0);
    const grid32: [32]f32 = @splat(0.5);
    const specs = [_]FieldSpec{
        .{ .name = "phi_i", .shape = &.{2}, .vals = &phi_vals },
        .{ .name = "theta_i", .shape = &.{2}, .vals = &theta_vals },
        .{ .name = "wavelengths", .shape = &.{2}, .vals = &wl_vals },
        .{ .name = "ndf", .shape = &.{ 2, 2 }, .vals = &grid2x2 },
        .{ .name = "sigma", .shape = &.{ 2, 2 }, .vals = &grid2x2 },
        .{ .name = "vndf", .shape = &.{ 2, 2, 2, 2 }, .vals = &grid16 },
        .{ .name = "luminance", .shape = &.{ 2, 2, 2, 2 }, .vals = &grid16 },
        .{ .name = "spectra", .shape = &.{ 2, 2, 2, 2, 2 }, .vals = &grid32 },
    };

    var header_size: usize = 18;
    for (specs) |sp| {
        header_size += 2 + sp.name.len + 2 + 1 + 8 + sp.shape.len * 8;
    }

    try buf.appendSlice(allocator, "tensor_file\x00");
    try buf.appendSlice(allocator, &.{ 1, 0 });
    var n_fields_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &n_fields_bytes, specs.len, .little);
    try buf.appendSlice(allocator, &n_fields_bytes);

    var cur_off: u64 = header_size;
    for (specs) |sp| {
        var u16b: [2]u8 = undefined;
        var u64b: [8]u8 = undefined;
        std.mem.writeInt(u16, &u16b, @intCast(sp.name.len), .little);
        try buf.appendSlice(allocator, &u16b);
        try buf.appendSlice(allocator, sp.name);
        std.mem.writeInt(u16, &u16b, @intCast(sp.shape.len), .little);
        try buf.appendSlice(allocator, &u16b);
        try buf.append(allocator, 10); // f32 dtype
        std.mem.writeInt(u64, &u64b, cur_off, .little);
        try buf.appendSlice(allocator, &u64b);
        for (sp.shape) |dim| {
            std.mem.writeInt(u64, &u64b, dim, .little);
            try buf.appendSlice(allocator, &u64b);
        }
        cur_off += sp.vals.len * 4;
    }
    for (specs) |sp| {
        for (sp.vals) |val| {
            var fb: [4]u8 = undefined;
            std.mem.writeInt(u32, &fb, @bitCast(val), .little);
            try buf.appendSlice(allocator, &fb);
        }
    }
    return MeasuredBxDFData.loadMem(allocator, buf.items);
}

test "BSDF world<->local round-trip, diffuse world-space fast path, flags, rho, regularize" {
    const t = std.testing;
    const tol: Float = if (types.float_as_double) 1e-12 else 1e-5;

    const si = makeTiltedSi();
    const refl = spec.specMake(0.8, 0.5, 0.3, 0.2);
    const bsdf = BSDF.fromSi(&si, BxDF.initDiffuse(refl));
    try t.expect(bsdf.isValid());
    try t.expect(bsdf.isDiffuse());
    try t.expect(bsdf.isNonSpecular());
    try t.expect(bsdf.isReflective());
    try t.expect(!bsdf.isGlossy());
    try t.expect(!bsdf.isSpecular());
    try t.expect(!bsdf.isTransmissive());
    try t.expect(!bsdf.isPureDelta());

    // The stochastic coating walk hashes the local inputs. A round trip
    // alone cannot distinguish different rounding in the two projections.
    if (!types.float_as_double) {
        const ns = Vec3.init(@bitCast(@as(u32, 0x3f3e3ce9)), @bitCast(@as(u32, 0xbeca1018)), @bitCast(@as(u32, 0xbf0a5740)));
        const du = Vec3.init(@bitCast(@as(u32, 0x3ffdeb70)), @bitCast(@as(u32, 0x406f0f5e)), 0);
        const wi = Vec3.init(@bitCast(@as(u32, 0x3f2e692b)), @bitCast(@as(u32, 0x3d06cba9)), @bitCast(@as(u32, 0xbf3b349a)));
        const b = BSDF.init(vm.frameFromShading(du, ns), BxDF.initDiffuse(refl));
        for ([_]Vec3{ b.toLocal(wi), b.toLocalFWi(wi), b.toLocalPdfWi(wi), b.toLocalPdfWo(wi) }) |v| {
            try t.expectEqual(@as(u32, 0x3eb27dd5), @as(u32, @bitCast(v.x)));
            try t.expectEqual(@as(u32, 0xbe98d31e), @as(u32, @bitCast(v.y)));
            try t.expectEqual(@as(u32, 0x3f63728c), @as(u32, @bitCast(v.z)));
        }
        const w = b.fromLocal(wi);
        try t.expectEqual(@as(u32, 0xbe552874), @as(u32, @bitCast(w.x)));
        try t.expectEqual(@as(u32, 0x3f61c826), @as(u32, @bitCast(w.y)));
        try t.expectEqual(@as(u32, 0x3ed881b6), @as(u32, @bitCast(w.z)));
    }

    // World <-> local round-trip on tilted frame
    const v_world = Vec3.init(0.5, -0.6, 0.6244998).norm();
    const v_local = bsdf.toLocal(v_world);
    const v_back = bsdf.fromLocal(v_local);
    try t.expectApproxEqAbs(v_world.x, v_back.x, tol);
    try t.expectApproxEqAbs(v_world.y, v_back.y, tol);
    try t.expectApproxEqAbs(v_world.z, v_back.z, tol);

    // Diffuse world-space fast path matches local evaluation & sampling
    const bs = bsdf.sampleF(si.wo, 0.5, Vec2.init(0.35, 0.72), .radiance, BxDFReflTransFlags.all);
    try t.expect(bs.valid and bs.pdf > 0.0);
    const f_val = bsdf.f(si.wo, bs.wi, .radiance);
    const p_val = bsdf.pdf(si.wo, bs.wi, .radiance, BxDFReflTransFlags.all);
    var fused_pdf: Float = 0.0;
    const f_fused = bsdf.fAndPdf(si.wo, bs.wi, .radiance, BxDFReflTransFlags.all, &fused_pdf);
    try t.expectApproxEqAbs(bs.pdf, p_val, tol);
    try t.expectApproxEqAbs(p_val, fused_pdf, tol);
    inline for (0..4) |lane| {
        try t.expectApproxEqAbs(refl[lane] * types.inv_pi, f_val[lane], tol);
        try t.expectApproxEqAbs(f_val[lane], f_fused[lane], tol);
    }

    // Opposite hemisphere returns zero for pure diffuse
    const wi_back = si.shading.n.neg();
    try t.expect(spec.specIsZero(bsdf.f(si.wo, wi_back, .radiance)));
    try t.expectEqual(@as(Float, 0.0), bsdf.pdf(si.wo, wi_back, .radiance, BxDFReflTransFlags.all));

    // BSDF.rho on diffuse approximates R exactly
    const rho_est = bsdf.rho(si.wo, &rho_uc_samples, &rho_u_samples);
    inline for (0..4) |lane| {
        try t.expectApproxEqAbs(refl[lane], rho_est[lane], 1e-4);
    }

    // BSDF.regularize bumps small roughness
    var cond_bsdf = BSDF.fromSi(
        &si,
        BxDF.initConductor(TrowbridgeReitz.init(0.01, 0.02), spec.specSplat(0.2), spec.specSplat(3.0)),
    );
    try t.expect(cond_bsdf.isGlossy() and !cond_bsdf.isSpecular());
    cond_bsdf.regularize();
    try t.expect(cond_bsdf.bxdf.conductor.tr.alpha_x >= 0.1);
    try t.expect(cond_bsdf.bxdf.conductor.tr.alpha_y >= 0.1);
}

test "G-buffer reflectance uses the fixed local-frame transmission samples" {
    const si = makeTestSi();
    const split = BxDF.initDiffuseTransmission(.{ 1, 0, 0, 0 }, .{ 0, 0.5, 0, 0 }, 1);
    const bsdf = BSDF.fromSi(&si, split);
    const estimate = bsdf.albedo(si.wo);
    // Ten of sixteen samples reflect. R + T would give (1, .5).
    try std.testing.expectApproxEqAbs(@as(Float, 0.9375), estimate[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(Float, 0.5625), estimate[1], 1e-6);
}

test "materialKindFromName, Interface, Diffuse, and DiffuseTransmission" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-12 else 1e-5;

    // Name mapping
    try t.expectEqual(MaterialKind.none, materialKindFromName("").?);
    try t.expectEqual(MaterialKind.none, materialKindFromName("interface").?);
    try t.expectEqual(MaterialKind.none, materialKindFromName("none").?);
    try t.expectEqual(MaterialKind.diffuse, materialKindFromName("diffuse").?);
    try t.expectEqual(MaterialKind.diffuse_transmission, materialKindFromName("diffusetransmission").?);
    try t.expectEqual(MaterialKind.conductor, materialKindFromName("conductor").?);
    try t.expectEqual(MaterialKind.dielectric, materialKindFromName("dielectric").?);
    try t.expectEqual(MaterialKind.thin_dielectric, materialKindFromName("thindielectric").?);
    try t.expectEqual(MaterialKind.coated_diffuse, materialKindFromName("coateddiffuse").?);
    try t.expectEqual(MaterialKind.coated_conductor, materialKindFromName("coatedconductor").?);
    try t.expectEqual(MaterialKind.hair, materialKindFromName("hair").?);
    try t.expectEqual(MaterialKind.measured, materialKindFromName("measured").?);
    try t.expectEqual(MaterialKind.subsurface, materialKindFromName("subsurface").?);
    try t.expectEqual(MaterialKind.mix, materialKindFromName("mix").?);
    try t.expect(materialKindFromName("unknown_mat") == null);

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);

    const m_iface = try ms.addInterface(alloc);
    const m_diff_def = try ms.addDiffuse(alloc, -1);
    const t_r = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.6));
    const t_tr = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.3));
    const m_dt = try ms.addDiffuseTransmission(alloc, t_r, t_tr, 2.0); // r*2 clamped to 1.0, t*2 = 0.6

    try t.expect(ms.isInterface(m_iface) and ms.isTransparent(m_iface));
    try t.expect(!ms.isInterface(m_diff_def));

    var si = makeTestSi();
    var swl = spec.sampleVisibleWavelengths(0.4);

    // Interface yields null BSDF and zero albedo
    try t.expect(ms.evalBsdf(&ts, m_iface, &si, &swl, -1.0, true, .radiance, null) == null);
    try t.expect(spec.specIsZero(ms.evalAlbedo(&ts, m_iface, &si, &swl)));

    // Diffuse default 0.5
    const bsdf_d = ms.evalBsdf(&ts, m_diff_def, &si, &swl, -1.0, true, .radiance, null).?;
    const alb_d = ms.evalAlbedo(&ts, m_diff_def, &si, &swl);
    inline for (0..4) |lane| {
        try t.expectApproxEqAbs(@as(Float, 0.5), bsdf_d.bxdf.diffuse.r[lane], tol);
        try t.expectApproxEqAbs(@as(Float, 0.5), alb_d[lane], tol);
    }

    // A grazing local direction has no BSDF sample, even for diffuse.
    var grazing = si;
    grazing.wo = Vec3.init(1, 0, 0);
    try t.expect(spec.specIsZero(ms.evalAlbedo(&ts, m_diff_def, &grazing, &swl)));

    // DiffuseTransmission clamping & both lobes
    const bsdf_dt = ms.evalBsdf(&ts, m_dt, &si, &swl, -1.0, true, .radiance, null).?;
    try t.expect(bsdf_dt.isDiffuse() and bsdf_dt.isReflective() and bsdf_dt.isTransmissive());
    const alb_dt = ms.evalAlbedo(&ts, m_dt, &si, &swl);
    inline for (0..4) |lane| {
        try t.expectApproxEqAbs(@as(Float, 1.0), bsdf_dt.bxdf.diffuse_transmission.r[lane], tol);
        try t.expectApproxEqAbs(@as(Float, 0.6), bsdf_dt.bxdf.diffuse_transmission.t[lane], tol);
        try t.expectApproxEqAbs(@as(Float, 1.6), alb_dt[lane], tol);
    }
}

test "Conductor, Dielectric (constant & dispersive PWL/named), ThinDielectric" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);

    // Conductor with reflectance remap + extreme anisotropic roughness
    const t_refl = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.64));
    const t_ur = try ts.addFloatConstant(alloc, 0.04); // sqrt(0.04) = 0.2
    const t_vr = try ts.addFloatConstant(alloc, 0.0); // floored to 1e-4 since !smooth
    const m_cond_r = try ms.addConductor(alloc, -1, -1, t_refl, t_ur, t_vr, true);
    const m_cond_cu = try ms.addConductor(alloc, -1, -1, -1, -1, -1, true);

    // Dielectric constant vs dispersive named ("glass-BK7") vs owned PWL
    const m_diel_const = try ms.addDielectric(alloc, PbrtSpectrum.constant(1.5), t_ur, t_ur, true);
    const m_diel_bk7 = try ms.addDielectric(alloc, PbrtSpectrum.namedByName("glass-BK7"), -1, -1, true);
    const pwl_pairs = [_]Float{ 400.0, 1.60, 700.0, 1.50 };
    const pwl_spec = try PbrtSpectrum.pwlOwned(alloc, &pwl_pairs, 1.0);
    const m_thin_disp = try ms.addThinDielectric(alloc, pwl_spec);

    ms.bake(&ts);
    try t.expect(ms.get(m_cond_r).?.data.conductor.baked_tr_valid);
    try t.expectApproxEqAbs(@as(Float, 0.2), ms.get(m_cond_r).?.data.conductor.baked_tr.alpha_x, tol);
    try t.expectApproxEqAbs(@as(Float, 1e-4), ms.get(m_cond_r).?.data.conductor.baked_tr.alpha_y, tol);

    var si = makeTestSi();
    var swl = spec.sampleVisibleWavelengths(0.42);

    // Reflectance remap: R = 0.64 -> eta = 1, k = 2 * 0.8 / 0.6 = 8/3
    const bsdf_cr = ms.evalBsdf(&ts, m_cond_r, &si, &swl, -1.0, true, .radiance, null).?;
    inline for (0..4) |lane| {
        try t.expectApproxEqAbs(@as(Float, 1.0), bsdf_cr.bxdf.conductor.eta[lane], tol);
        try t.expectApproxEqAbs(@as(Float, 8.0 / 3.0), bsdf_cr.bxdf.conductor.k[lane], tol);
    }

    // Default Cu conductor
    const bsdf_cu = ms.evalBsdf(&ts, m_cond_cu, &si, &swl, -1.0, true, .radiance, null).?;
    try t.expect(bsdf_cu.isSpecular() and bsdf_cu.isReflective());
    try t.expect(bsdf_cu.bxdf.conductor.k[0] > 0.0);

    // Constant dielectric does NOT terminate secondary wavelengths
    const bsdf_dc = ms.evalBsdf(&ts, m_diel_const, &si, &swl, -1.0, true, .radiance, null).?;
    try t.expect(!swl.secondary_terminated);
    try t.expect(!bsdf_dc.bxdf.dielectric.is_dispersive);
    try t.expectApproxEqAbs(@as(Float, 1.5), bsdf_dc.bxdf.dielectric.eta, tol);

    // Dispersive named glass-BK7 DOES terminate secondary wavelengths
    var swl_disp = spec.sampleVisibleWavelengths(0.42);
    const bsdf_bk7 = ms.evalBsdf(&ts, m_diel_bk7, &si, &swl_disp, -1.0, true, .radiance, null).?;
    try t.expect(swl_disp.secondary_terminated);
    try t.expect(bsdf_bk7.bxdf.dielectric.is_dispersive);
    try t.expect(bsdf_bk7.bxdf.dielectric.eta > 1.45 and bsdf_bk7.bxdf.dielectric.eta < 1.60);
    try t.expect(bsdf_bk7.isPureDelta());

    // ThinDielectric with owned PWL terminates secondary wavelengths & samples specular R/T
    var swl_thin = spec.sampleVisibleWavelengths(0.5);
    const bsdf_thin = ms.evalBsdf(&ts, m_thin_disp, &si, &swl_thin, -1.0, true, .radiance, null).?;
    try t.expect(swl_thin.secondary_terminated);
    try t.expect(bsdf_thin.bxdf.thin_dielectric.is_dispersive);
    try t.expect(bsdf_thin.isPureDelta());
    const s_thin = bsdf_thin.sampleF(si.wo, 0.9, Vec2.init(0.5, 0.5), .radiance, BxDFReflTransFlags.all);
    try t.expect(s_thin.valid and s_thin.flags.isSpecular());
}

test "directionmix uses the geometric normal while the BSDF uses the shading frame" {
    const t = std.testing;
    const alloc = t.allocator;
    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);
    const bright = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.75));
    const dark = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.125));
    const refl = try ts.addSpecDirectionMix(alloc, bright, dark, Vec3.init(0, 1, 0));
    const coarse = try ts.addFloatConstant(alloc, 0.5);
    const fine = try ts.addFloatConstant(alloc, 0.25);
    const rough = try ts.addFloatDirectionMix(alloc, coarse, fine, Vec3.init(0, 0, -1));
    const mat = try ms.addCoatedDiffuse(alloc, refl, rough, rough, false, PbrtSpectrum.constant(1.5), -1, -1, -1, 10, 1, true);
    ms.bake(&ts);

    var si = makeTestSi();
    si.shading.n = Vec3.init(0, 0.6, 0.8);
    si.shading.dpdv = Vec3.init(0, 0.8, -0.6);
    var swl = spec.sampleVisibleWavelengths(0.5);
    const bsdf = ms.evalBsdf(&ts, mat, &si, &swl, -1, true, .radiance, null).?;
    try t.expectEqual(si.shading.n.y, bsdf.shading_frame.z.y);
    try t.expectEqual(@as(Float, 0.5), bsdf.bxdf.coated_diffuse.top_tr.alpha_x);
    inline for (0..4) |i| try t.expectEqual(@as(Float, 0.125), bsdf.bxdf.coated_diffuse.bottom_r_or_eta[i]);
}

test "CoatedDiffuse & CoatedConductor relative IOR division, render_seed, and fAndPdf" {
    const t = std.testing;
    const alloc = t.allocator;
    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);
    ms.render_seed = 0x12345678;

    const t_r = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.6));
    const t_rough = try ts.addFloatConstant(alloc, 0.09); // alpha = 0.3
    const t_thick = try ts.addFloatConstant(alloc, 0.25);
    const t_alb = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.2));
    const t_g = try ts.addFloatConstant(alloc, 0.3);
    // Both ratios distinguish division from multiplying by a rounded reciprocal.
    const t_ceta = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.625));
    const t_ck = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(5.0));

    const m_cd = try ms.addCoatedDiffuse(
        alloc,
        t_r,
        t_rough,
        t_rough,
        true,
        PbrtSpectrum.constant(1.5),
        t_thick,
        t_alb,
        t_g,
        10,
        2,
        true,
    );
    const m_cc = try ms.addCoatedConductor(
        alloc,
        t_rough,
        t_rough,
        PbrtSpectrum.constant(1.5),
        t_rough,
        t_rough,
        t_ceta,
        t_ck,
        -1,
        true,
        -1,
        -1,
        -1,
        10,
        1,
        true,
    );

    ms.bake(&ts);
    try t.expect(ms.get(m_cd).?.data.coated_diffuse.baked_tr_valid);
    try t.expect(ms.get(m_cc).?.data.coated_conductor.baked_if_tr_valid);
    try t.expect(ms.get(m_cc).?.data.coated_conductor.baked_cond_tr_valid);

    var si = makeTiltedSi();
    var swl = spec.sampleVisibleWavelengths(0.35);

    const bsdf_cd = ms.evalBsdf(&ts, m_cd, &si, &swl, -1.0, true, .radiance, null).?;
    try t.expectEqual(@as(u32, 0x12345678), bsdf_cd.bxdf.coated_diffuse.seed);
    var cd_valid_count: usize = 0;
    for (0..rho_uc_samples.len) |idx| {
        const s_cd = bsdf_cd.sampleF(si.wo, rho_uc_samples[idx], rho_u_samples[idx], .radiance, BxDFReflTransFlags.all);
        if (!s_cd.valid) continue;
        cd_valid_count += 1;
        try t.expect(s_cd.pdf > 0.0 and !spec.specHasNan(s_cd.f));
        var p_cd: Float = 0.0;
        const f_cd = bsdf_cd.fAndPdf(si.wo, s_cd.wi, .radiance, BxDFReflTransFlags.all, &p_cd);
        try t.expect(p_cd > 0.0 and !spec.specHasNan(f_cd));
        try t.expectApproxEqAbs(bsdf_cd.pdf(si.wo, s_cd.wi, .radiance, BxDFReflTransFlags.all), p_cd, tol);
    }
    try t.expect(cd_valid_count > 0);

    // CoatedConductor divides conductor eta/k by interface eta (1.5)
    const bsdf_cc = ms.evalBsdf(&ts, m_cc, &si, &swl, -1.0, true, .radiance, null).?;
    try t.expectEqual(@as(u32, 0x12345678), bsdf_cc.bxdf.coated_conductor.seed);
    inline for (0..4) |lane| {
        try t.expectEqual(@as(Float, 0.625 / 1.5), bsdf_cc.bxdf.coated_conductor.bottom_r_or_eta[lane]);
        try t.expectEqual(@as(Float, 5.0 / 1.5), bsdf_cc.bxdf.coated_conductor.bottom_k[lane]);
    }
    var cc_valid_count: usize = 0;
    for (0..rho_uc_samples.len) |idx| {
        const s_cc = bsdf_cc.sampleF(si.wo, rho_uc_samples[idx], rho_u_samples[idx], .radiance, BxDFReflTransFlags.all);
        if (!s_cc.valid) continue;
        cc_valid_count += 1;
        var p_cc: Float = 0.0;
        const f_cc = bsdf_cc.fAndPdf(si.wo, s_cc.wi, .radiance, BxDFReflTransFlags.all, &p_cc);
        try t.expect(p_cc > 0.0 and !spec.specHasNan(f_cc));
        try t.expectApproxEqAbs(bsdf_cc.pdf(si.wo, s_cc.wi, .radiance, BxDFReflTransFlags.all), p_cc, tol);
    }
    try t.expect(cc_valid_count > 0);

    const alb_cc = ms.evalAlbedo(&ts, m_cc, &si, &swl);
    try t.expect(!spec.specHasNan(alb_cc) and alb_cc[0] > 0.0);
}

test "Subsurface (preset, diffuse+mfp, explicit sigma, default Wholemilk) + BSSRDF" {
    const t = std.testing;
    const alloc = t.allocator;

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);

    const t_refl = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.7));
    const t_mfp = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.5));
    const t_sa = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.05));
    const t_ss = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(1.5));

    const m_preset = try ms.addSubsurfacePreset(alloc, "Skin1", 1.0, 1.33, -1, -1, true);
    const m_diff = try ms.addSubsurfaceDiffuse(alloc, t_refl, t_mfp, 1.0, 0.2, 1.33, -1, -1, true);
    const m_sig = try ms.addSubsurfaceSigma(alloc, t_sa, t_ss, 2.0, 0.0, 1.33, -1, -1, true);
    const m_fallback = try ms.addSubsurfaceSigma(alloc, -1, -1, 3.0, 0.0, 1.33, -1, -1, true);

    try t.expect(ms.hasSubsurface(m_preset));
    try t.expect(ms.hasSubsurface(m_diff));
    try t.expect(ms.hasSubsurface(m_sig));
    try t.expect(ms.hasSubsurface(m_fallback));
    // Preset enforces g == 0.0
    try t.expectEqual(@as(Float, 0.0), ms.get(m_preset).?.data.subsurface.g);

    var si = makeTestSi();
    var swl = spec.sampleVisibleWavelengths(0.45);

    // Immediate BSSRDF evaluation
    var bssrdf_opt: ?TabulatedBSSRDF = null;
    const bsdf_p = ms.evalBsdf(&ts, m_preset, &si, &swl, -1.0, true, .radiance, &bssrdf_opt).?;
    try t.expect(bsdf_p.isValid() and bssrdf_opt != null);
    const sr_p = bssrdf_opt.?.evalSr(0.05);
    inline for (0..4) |lane| try t.expect(sr_p[lane] > 0.0);

    // Deferred BSSRDF (out_bssrdf = null) then explicit getBssrdf
    const bsdf_d = ms.evalBsdf(&ts, m_diff, &si, &swl, -1.0, true, .radiance, null).?;
    try t.expect(bsdf_d.isValid());
    var rounded = si;
    rounded.shading.n = Vec3.init(0, 0, types.one_minus_eps);
    const bss_d = ms.getBssrdf(&ts, si.material_id, &rounded, &swl).?;
    try t.expectEqual(rounded.shading.n.z, bss_d.ns.z);
    try t.expect(bss_d.evalSr(0.1)[0] > 0.0);

    // Explicit sigma scaled by 2.0
    const bss_s = ms.getBssrdf(&ts, m_sig, &si, &swl).?;
    try t.expectApproxEqAbs(@as(Float, 3.1), bss_s.sigma_t[0], if (types.float_as_double) 1e-10 else 1e-4);

    // Fallback Wholemilk
    const bss_fb = ms.getBssrdf(&ts, m_fallback, &si, &swl).?;
    try t.expect(bss_fb.sigma_t[0] > 0.0 and bss_fb.evalSr(0.05)[0] > 0.0);
    const srgb = spec.getColorSpace(.srgb);
    const a = Vec3.init(@as(f32, 0.0011), @as(f32, 0.0024), @as(f32, 0.014));
    const s = Vec3.init(@as(f32, 2.55), @as(f32, 3.21), @as(f32, 3.77));
    for (0..8) |i| {
        swl = spec.sampleVisibleWavelengths(@as(Float, @floatFromInt(i)) / 8);
        const bss = ms.getBssrdf(&ts, m_fallback, &si, &swl).?;
        const sa = spec.rgbUnboundedSample(srgb, a, &swl) * spec.specSplat(3);
        const ss = spec.rgbUnboundedSample(srgb, s, &swl) * spec.specSplat(3);
        try t.expectEqual(sa + ss, bss.sigma_t);
        try t.expectEqual(ss / (sa + ss), bss.rho);
    }
}

test "Hair (all absorption modes & bake), Measured (owned & borrowed), Named lookup" {
    const t = std.testing;
    const alloc = t.allocator;

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);

    const t_sa = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.4));
    const t_col = try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.35));
    const t_eu = try ts.addFloatConstant(alloc, 1.2);
    const t_ph = try ts.addFloatConstant(alloc, 0.4);
    const t_bm = try ts.addFloatConstant(alloc, 0.25);
    const t_bn = try ts.addFloatConstant(alloc, 0.35);

    const m_hair_def = try ms.addHair(alloc, -1, -1, -1, -1, -1, -1, -1, -1);
    const m_hair_mel = try ms.addHair(alloc, -1, -1, t_eu, t_ph, -1, t_bm, t_bn, -1);
    const m_hair_col = try ms.addHair(alloc, -1, t_col, -1, -1, -1, t_bm, t_bn, -1);
    const m_hair_sa = try ms.addHair(alloc, t_sa, -1, -1, -1, -1, -1, -1, -1);

    // Measured: owned, shared via takeMeasuredData, and null data
    const mdata_owned = try buildSyntheticMeasuredBsdf(alloc);
    const m_meas_owned = try ms.addMeasuredOwned(alloc, mdata_owned);
    const mdata_shared = try buildSyntheticMeasuredBsdf(alloc);
    const shared_ptr = try ms.takeMeasuredData(alloc, mdata_shared);
    const m_meas_shared1 = try ms.addMeasured(alloc, shared_ptr);
    const m_meas_shared2 = try ms.addMeasured(alloc, shared_ptr);
    const m_meas_null = try ms.addMeasured(alloc, null);

    // Named lookup & overwrite without leak
    try ms.registerNamed(alloc, "brown_hair", m_hair_def);
    try ms.registerNamed(alloc, "brown_hair", m_hair_mel);
    try t.expectEqual(m_hair_mel, ms.findNamed("brown_hair").?);
    try t.expect(ms.findNamed("missing") == null);

    ms.bake(&ts);
    try t.expect(ms.get(m_hair_def).?.data.hair.baked_params_valid);
    try t.expect(ms.get(m_hair_def).?.data.hair.baked_sigma_a_valid);
    try t.expect(ms.get(m_hair_mel).?.data.hair.baked_sigma_a_valid);
    try t.expect(!ms.get(m_hair_col).?.data.hair.baked_sigma_a_valid);

    var si = makeTestSi();
    si.uv = Vec2.init(0.2, 0.75); // h = -1 + 2*0.75 = 0.5
    var swl = spec.sampleVisibleWavelengths(0.3);

    for ([_]i32{ m_hair_def, m_hair_mel, m_hair_col, m_hair_sa }) |mid| {
        const bsdf_h = ms.evalBsdf(&ts, mid, &si, &swl, -1.0, true, .radiance, null).?;
        try t.expect(bsdf_h.isGlossy());
        try t.expectApproxEqAbs(@as(Float, 0.5), bsdf_h.bxdf.hair.h, 1e-6);
        if (mid == m_hair_def) {
            try t.expectEqual(@as(Float, @as(f32, 1.55)), bsdf_h.bxdf.hair.eta);
            try t.expectEqual(@as(Float, @as(f32, 0.3)), bsdf_h.bxdf.hair.beta_m);
            try t.expectEqual(@as(Float, @as(f32, 0.3)), bsdf_h.bxdf.hair.beta_n);
        } else if (mid == m_hair_mel) {
            const ce: Float = 1.2;
            const cp: Float = 0.4;
            const pigment = Vec3.init(
                ce * @as(f32, 0.419) + cp * @as(f32, 0.187),
                ce * @as(f32, 0.697) + cp * @as(f32, 0.4),
                ce * @as(f32, 1.37) + cp * @as(f32, 1.05),
            );
            const measured = spec.rgbUnboundedSample(spec.getColorSpace(.srgb), pigment, &swl);
            try t.expectEqual(measured, bsdf_h.bxdf.hair.sigma_a);
            try t.expectEqual(measured, bxdf_mod.hairSigmaAFromConcentration(ce, cp, &swl));
        }
        const hs = bsdf_h.sampleF(si.wo, 0.4, Vec2.init(0.3, 0.7), .radiance, BxDFReflTransFlags.all);
        try t.expect(hs.valid and hs.pdf > 0.0 and !spec.specHasNan(hs.f));
    }

    // Measured evaluation
    for ([_]i32{ m_meas_owned, m_meas_shared1, m_meas_shared2 }) |mid| {
        const bsdf_m = ms.evalBsdf(&ts, mid, &si, &swl, -1.0, true, .radiance, null).?;
        try t.expect(bsdf_m.isGlossy());
        const sm = bsdf_m.sampleF(si.wo, 0.5, Vec2.init(0.3, 0.4), .radiance, BxDFReflTransFlags.all);
        try t.expect(sm.valid and sm.pdf > 0.0 and sm.f[0] > 0.0);
    }
    try t.expect(ms.evalBsdf(&ts, m_meas_null, &si, &swl, -1.0, true, .radiance, null) == null);
}

test "Nested MixMaterial conditional remapping, hash determinism, hasSubsurface, and non-mutating albedo" {
    const t = std.testing;
    const alloc = t.allocator;

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);

    const m0 = try ms.addDiffuse(alloc, try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.2)));
    const m1 = try ms.addDiffuse(alloc, try ts.addSpecConstant(alloc, PbrtSpectrum.constant(0.5)));
    const m2 = try ms.addSubsurfacePreset(alloc, "Marble", 1.0, 1.33, -1, -1, true);

    // Inner mix: 50% m0 / 50% m1; Outer mix: 50% inner / 50% m2 => exact weights 0.25, 0.25, 0.50
    const t_half = try ts.addFloatConstant(alloc, 0.5);
    const m_inner = try ms.addMix(alloc, m0, m1, t_half);
    const m_outer = try ms.addMix(alloc, m_inner, m2, t_half);

    try t.expect(ms.isMix(m_outer));
    try t.expect(!ms.hasSubsurface(m_inner));
    try t.expect(ms.hasSubsurface(m_outer));

    const si = makeTestSi();
    var c0: usize = 0;
    var c1: usize = 0;
    var c2: usize = 0;
    const N: usize = 1000;
    for (0..N) |idx| {
        const u_mix = (@as(Float, @floatFromInt(idx)) + 0.5) / @as(Float, @floatFromInt(N));
        const res = ms.resolveMix(&ts, m_outer, &si, u_mix);
        if (res == m0) c0 += 1 else if (res == m1) c1 += 1 else if (res == m2) c2 += 1 else unreachable;
    }
    try t.expectEqual(@as(usize, 250), c0);
    try t.expectEqual(@as(usize, 250), c1);
    try t.expectEqual(@as(usize, 500), c2);

    // Deterministic hash mode
    const h1 = materialMixHash(si.p, si.wo, m0, m1);
    const h2 = materialMixHash(si.p, si.wo, m0, m1);
    try t.expectEqual(h1, h2);
    try t.expect(h1 >= 0.0 and h1 < 1.0);
    const resolved_hash = ms.evalMixMaterial(&ts, m_outer, &si, -1.0);
    try t.expect(resolved_hash == m0 or resolved_hash == m1 or resolved_hash == m2);

    // Extreme amount 0 and 1 shortcuts
    const m_zero = try ms.addMix(alloc, m0, m1, try ts.addFloatConstant(alloc, 0.0));
    const m_one = try ms.addMix(alloc, m0, m1, try ts.addFloatConstant(alloc, 1.0));
    try t.expectEqual(m0, ms.resolveMix(&ts, m_zero, &si, 0.1));
    try t.expectEqual(m1, ms.resolveMix(&ts, m_one, &si, 0.9));

    // Self-referential cycle terminates cleanly and evalBsdf returns null
    const m_cycle = try ms.addMix(alloc, -1, -1, t_half);
    ms.getMut(m_cycle).?.data.mix.mat_id = .{ m_cycle, m_cycle };
    var si_cyc = makeTestSi();
    var swl_cyc = spec.sampleVisibleWavelengths(0.42);
    try t.expect(ms.evalBsdf(&ts, m_cycle, &si_cyc, &swl_cyc, 0.5, true, .radiance, null) == null);

    // evalAlbedo on dispersive dielectric never mutates caller's swl or si
    const m_disp = try ms.addDielectric(alloc, PbrtSpectrum.namedByName("glass-BK7"), -1, -1, true);
    const swl_const = spec.sampleVisibleWavelengths(0.42);
    const alb_disp = ms.evalAlbedo(&ts, m_disp, &si, &swl_const);
    try t.expect(!swl_const.secondary_terminated);
    try t.expect(!spec.specHasNan(alb_disp) and alb_disp[0] >= 0.0);
}

test "NormalMap priority over BumpMap, BumpMap, Displacement fallback, and Hair skip" {
    const t = std.testing;
    const alloc = t.allocator;
    const codec = @import("../codec/codec.zig");

    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);

    // Create 2x2 constant normal map encoding local normal (0.6, 0.0, 0.8) -> RGB (0.8, 0.5, 0.9)
    const pix = try alloc.alloc(f32, 2 * 2 * 3);
    for (0..4) |px| {
        pix[px * 3 + 0] = 0.8;
        pix[px * 3 + 1] = 0.5;
        pix[px * 3 + 2] = 0.9;
    }
    var img = codec.Image{
        .width = 2,
        .height = 2,
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = pix,
    };
    defer img.deinit(alloc);
    const mm = try MIPMap.initFromImage(alloc, &img, tex.MIPMapOptions.default());
    const nm_id = try ts.addMipmap(alloc, mm);

    // Linear ramp bump texture along +v: value = v => gradient along +y tilts shading normal toward -y
    const bump_id = try ts.addFloatBilerp(alloc, tex.TexMapping2D.uv(1.0, 1.0, 0.0, 0.0), 0.0, 1.0, 0.0, 1.0);

    const m_both = try ms.addDiffuse(alloc, -1);
    ms.setMaps(m_both, nm_id, bump_id, -1);

    const m_bump = try ms.addDiffuse(alloc, -1);
    ms.setMaps(m_bump, -1, bump_id, -1);

    const m_disp = try ms.addDiffuse(alloc, -1);
    ms.setMaps(m_disp, -1, -1, bump_id);

    const m_hair = try ms.addHair(alloc, -1, -1, -1, -1, -1, -1, -1, -1);
    ms.setMaps(m_hair, nm_id, bump_id, -1);

    var swl = spec.sampleVisibleWavelengths(0.5);

    // 1. NormalMap has priority over BumpMap -> tilts +x (0.6, 0.0, 0.8)
    var si_both = makeTestSi();
    _ = ms.evalBsdf(&ts, m_both, &si_both, &swl, -1.0, true, .radiance, null).?;
    try t.expectApproxEqAbs(@as(Float, 0.6), si_both.shading.n.x, 1e-4);
    try t.expectApproxEqAbs(@as(Float, 0.0), si_both.shading.n.y, 1e-4);
    try t.expectApproxEqAbs(@as(Float, 0.8), si_both.shading.n.z, 1e-4);

    // 2. BumpMap perturbs shading normal along -y
    var si_bump = makeTestSi();
    _ = ms.evalBsdf(&ts, m_bump, &si_bump, &swl, -1.0, true, .radiance, null).?;
    try t.expect(si_bump.shading.n.y < -0.5);
    try t.expectApproxEqAbs(@as(Float, 0.0), si_bump.shading.n.x, 1e-4);

    // 3. Displacement falls back to bump perturbation when normal & bump are unset
    var si_disp = makeTestSi();
    _ = ms.evalBsdf(&ts, m_disp, &si_disp, &swl, -1.0, true, .radiance, null).?;
    try t.expectApproxEqAbs(si_bump.shading.n.y, si_disp.shading.n.y, 1e-5);

    // 4. Hair ignores normal & bump maps
    var si_hair = makeTestSi();
    _ = ms.evalBsdf(&ts, m_hair, &si_hair, &swl, -1.0, true, .radiance, null).?;
    try t.expectApproxEqAbs(@as(Float, 0.0), si_hair.shading.n.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.0), si_hair.shading.n.y, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.0), si_hair.shading.n.z, 1e-6);
}

test "default hair pigment matches all wavelength lanes before and after baking" {
    const t = std.testing;
    const alloc = t.allocator;
    var ts = TextureStore.init();
    defer ts.deinit(alloc);
    var ms = MaterialStore.init();
    defer ms.deinit(alloc);
    const hair = try ms.addHair(alloc, -1, -1, -1, -1, -1, -1, -1, -1);
    const ce: Float = 1.3;
    const pigment = Vec3.init(ce * @as(f32, 0.419), ce * @as(f32, 0.697), ce * @as(f32, 1.37));
    const empty = BSDF{};
    try t.expect(!empty.isValid() and !empty.isPureDelta());
    for ([_]bool{ false, true }) |baked| {
        if (baked) ms.bake(&ts);
        for ([_]Float{ 0.125, 0.5, 0.875 }) |u| {
            var swl = spec.sampleVisibleWavelengths(u);
            var si = makeTestSi();
            si.uv = Vec2.init(0.5, u);
            const expected = spec.rgbUnboundedSample(spec.getColorSpace(.srgb), pigment, &swl);
            const bsdf = ms.evalBsdf(&ts, hair, &si, &swl, 0.5, true, .radiance, null) orelse return error.TestUnexpectedResult;
            try t.expect(bsdf.isValid() and !bsdf.isPureDelta());
            try t.expectEqual(2 * u - 1, bsdf.bxdf.hair.h);
            try t.expectEqual(expected, bsdf.bxdf.hair.sigma_a);
        }
    }
}
