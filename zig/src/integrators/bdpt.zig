// zig/src/integrators/bdpt.zig — Zero-CRT Zig 0.17.1 BDPT, LightPath & MLT Integrators.
// Ported faithfully from c/src/integrators/bdpt.c with exact pbrt-v4 / c/ parity (FP32 & FP64):
//   - integrateBdpt      (Bidirectional Path Tracing with surface + medium vertices)
//   - integrateLightPath (Light-tracing from SampleLe with camera connections)
//   - integrateMlt       (Primary Sample Space Multiplexed Metropolis Light Transport)
//
// Preserves all upstream pbrt-v4 parity fixes:
//   - mmp/pbrt-v4#385: Veach CorrectShadingNormal at all 5 TransportMode.importance sites
//   - mmp/pbrt-v4#347 + #552: Crop-window splatScale in connectBdpt (t==1) and misWeight
//   - Escaped infinite light endpoint at ray(1) (portal origin visibility parity)
//   - Portal emission density from the full map via light.infiniteOriginPdf(origin, wi)
//   - allow_incomplete_pdf = false everywhere for bidirectional PDF consistency
//   - Transparent "interface" boundary traversal, participating media delta/ratio tracking,
//     BSDF regularization, visualize_strategies / visualize_weights EXR output, and MLT
//     per-state dual splatting with exact FP32/FP64 ErfInv and AliasTable bootstrap selection.
const std = @import("std");
const types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const vm = @import("../core/vecmath.zig");
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const bxdf = @import("../core/bxdf.zig");
const tex = @import("../core/texture.zig");
const fc = @import("../core/film_camera.zig");
const shapes = @import("../geo/shapes.zig");
const media = @import("../geo/media.zig");
const lights = @import("../geo/lights.zig");
const material = @import("../scene/material.zig");
const sc = @import("../scene/scene.zig");
const common = @import("common.zig");

const Float = types.Float;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Point2i = vm.Point2i;
const Bounds2 = vm.Bounds2;
const Bounds2i = vm.Bounds2i;
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;
const PbrtRNG = vm.PbrtRNG;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const BSDF = material.BSDF;
const BSDFSample = bxdf.BSDFSample;
const TransportMode = bxdf.TransportMode;
const BxDFReflTransFlags = bxdf.BxDFReflTransFlags;

// ============================================================================
// 1. Shared Utilities: Adjoint Shading-Normal Correction (#385), Medium & Ray Helpers
// ============================================================================

/// Adjoint shading-normal non-symmetry correction for TransportMode.importance
/// (Eric Veach, "Non-symmetric Scattering in Light Transport Algorithms"; mmp/pbrt-v4#385).
inline fn correctShadingNormal(
    ng: Vec3,
    ns: Vec3,
    wo: Vec3,
    wi: Vec3,
    mode: TransportMode,
) Float {
    if (mode == .importance) {
        const num = Vec3.absDotNormal(wo, ns) * Vec3.absDotNormal(wi, ng);
        const denom = Vec3.absDotNormal(wo, ng) * Vec3.absDotNormal(wi, ns);
        if (denom == 0.0) return 0.0;
        const factor = num / denom;
        if (!math.cfIsfinite(factor)) return 0.0;
        return factor;
    }
    return 1.0;
}

inline fn remap0(f: Float) Float {
    return if (f != 0.0) f else 1.0;
}

inline fn specValidNonzero(s: SampledSpectrum) bool {
    return spec.specAnyNonzero(s) and !spec.specHasNan(s) and
        math.cfIsfinite(s[0]) and math.cfIsfinite(s[1]) and
        math.cfIsfinite(s[2]) and math.cfIsfinite(s[3]);
}

fn lightSceneRadius(l: *const lights.Light) Float {
    return switch (l.*) {
        .distant => |*dl| dl.scene_radius,
        .uniform_infinite => |*ul| ul.scene_radius,
        .image_infinite => |*il| il.scene_radius,
        .portal_image_infinite => |*pl| pl.scene_radius,
        else => 0.0,
    };
}

fn bdptSceneRadius(scene: *const sc.Scene) Float {
    if (scene.lights.len > 0) {
        const r0 = lightSceneRadius(&scene.lights[0]);
        if (r0 > 0.0 and math.cfIsfinite(r0)) return r0;
        for (scene.infinite_lights) |lid| {
            if (lid >= 0 and @as(usize, @intCast(lid)) < scene.lights.len) {
                const rl = lightSceneRadius(&scene.lights[@intCast(lid)]);
                if (rl > 0.0 and math.cfIsfinite(rl)) return rl;
            }
        }
    }
    const c = scene.bounds.pmin.add(scene.bounds.pmax).scale(0.5);
    const r: Float = if (vm.Bounds3.inside(c, scene.bounds)) Vec3.dist(c, scene.bounds.pmax) else 0.0;
    return if (r > 0.0 and math.cfIsfinite(r)) r else 1.0;
}

fn cameraSplatScale(film: *const fc.Film, sample_area: Float) Float {
    const full_area: Float = @as(Float, @floatFromInt(film.full_resolution.x)) *
        @as(Float, @floatFromInt(film.full_resolution.y));
    return full_area / sample_area;
}

fn bdptCropSplatScale(film: *const fc.Film) Float {
    return cameraSplatScale(film, @floatFromInt(film.pixel_bounds.area()));
}

fn siSkipIntersection(si: *const SurfaceInteraction, rd: *RayDiff, t_hit: Float) void {
    const next_med = si.getMedium(rd.ray.d, rd.ray.medium_id);
    const next_o = vm.offsetRayOrigin(si.p, si.p_err, si.n, rd.ray.d);
    rd.ray = Ray.init(next_o, rd.ray.d, rd.ray.time, next_med);
    if (rd.has_diffs) {
        rd.rx_o = rd.rx_o.add(rd.rx_d.scale(t_hit));
        rd.ry_o = rd.ry_o.add(rd.ry_d.scale(t_hit));
    }
}

fn ensureWorkerPool(opts: *const sc.SceneOverrides) void {
    if (opts.n_threads > 0) {
        thread.setNumThreads(@intCast(opts.n_threads));
    } else if (thread.getNumThreads() <= 1 and thread.getCpuCount() > 1) {
        thread.setNumThreads(0);
    }
}

const PrototypeSampler = struct {
    sampler: sampling.Sampler,
    owned: bool,

    fn init(alloc: std.mem.Allocator, scene: *const sc.Scene, spp: i32, seed: i32) !PrototypeSampler {
        if (spp == scene.sampler.spp and seed == scene.sampler.seed) {
            return .{ .sampler = scene.sampler.clone(), .owned = false };
        }
        if (scene.sampler.kind == .stratified) {
            var side: i32 = @intFromFloat(math.cfSqrt(@as(Float, @floatFromInt(spp))));
            if (side < 1) side = 1;
            const sy = @divTrunc(spp + side - 1, side);
            return .{
                .sampler = sampling.Sampler.initStratified(side, sy, scene.sampler.strat_jitter, seed),
                .owned = true,
            };
        }
        return .{
            .sampler = try sampling.Sampler.init(
                alloc,
                scene.sampler.kind,
                spp,
                scene.film.full_resolution,
                scene.sampler.randomize,
                seed,
            ),
            .owned = true,
        };
    }

    fn deinit(self: *PrototypeSampler, alloc: std.mem.Allocator) void {
        if (self.owned) {
            self.sampler.deinit(alloc);
            self.owned = false;
        }
    }
};

fn traceTrVisibility(
    scene: *const sc.Scene,
    samp: *const BdptGenericSampler,
    from: *const BdptVertex,
    to: *const BdptVertex,
    swl: *const SampledWavelengths,
    ray_count: ?*i64,
) SampledSpectrum {
    if (ray_count) |rc| rc.* += 1;
    return scene.trVisibilityBoundary(
        from.p,
        from.p_err,
        from.ng,
        from.medium_inside,
        from.medium_outside,
        to.p,
        to.p_err,
        to.ng,
        from.time,
        swl,
        samp,
        shapes.alpha_u_hash,
    );
}

// ============================================================================
// 2. Generic Sampler Interface (Shared Between Sampler & MltSampler)
// ============================================================================

const BdptGenericSampler = struct {
    ctx: *anyopaque,
    get_1d_fn: *const fn (*anyopaque) Float,
    get_2d_fn: *const fn (*anyopaque) Vec2,
    spp: i32,

    pub inline fn get1D(self: *const BdptGenericSampler) Float {
        return self.get_1d_fn(self.ctx);
    }

    inline fn get2D(self: *const BdptGenericSampler) Vec2 {
        return self.get_2d_fn(self.ctx);
    }
};

fn pbrtSampGet1D(raw: *anyopaque) Float {
    const s: *sampling.Sampler = @ptrCast(@alignCast(raw));
    return s.get1D();
}

fn pbrtSampGet2D(raw: *anyopaque) Vec2 {
    const s: *sampling.Sampler = @ptrCast(@alignCast(raw));
    return s.get2D();
}

// ============================================================================
// 3. Shared BDPT Vertex Representation & Methods
// ============================================================================

pub const BdptVertexKind = enum(u8) {
    camera = 0,
    light = 1,
    surface = 2,
    medium = 3,
};

pub const BdptVertex = struct {
    kind: BdptVertexKind = .camera,
    delta: bool = false,
    is_infinite_light: bool = false,
    ortho_area: Float = 0, // Nonzero for a parallel camera endpoint.
    beta: SampledSpectrum = spec.specZero(),
    pdf_fwd: Float = 0.0,
    pdf_rev: Float = 0.0,
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    ng: Vec3 = .{},
    ns: Vec3 = .{},
    wo: Vec3 = .{},
    uv: Vec2 = .{},
    time: Float = 0.0,
    medium_id: i32 = -1,
    medium_inside: i32 = -1,
    medium_outside: i32 = -1,
    bsdf: BSDF = .{},
    phase_g: Float = 0.0,
    light_idx: i32 = -1, // >= 0 for concrete Light; -1 if none / escaped env
    area_light_id: i32 = -1, // >= 0 for emissive surface; -1 otherwise
    material_id: i32 = -1,
    face_index: i32 = 0,
};

inline fn vertexIsOnSurface(v: *const BdptVertex) bool {
    return v.ng.x != 0.0 or v.ng.y != 0.0 or v.ng.z != 0.0;
}

inline fn vertexIsLight(v: *const BdptVertex) bool {
    return v.kind == .light or (v.kind == .surface and v.area_light_id >= 0);
}

inline fn vertexIsDeltaLight(scene: *const sc.Scene, v: *const BdptVertex) bool {
    return v.kind == .light and
        v.light_idx >= 0 and @as(usize, @intCast(v.light_idx)) < scene.lights.len and
        scene.lights[@intCast(v.light_idx)].isDelta();
}

inline fn vertexIsConnectible(scene: *const sc.Scene, v: *const BdptVertex) bool {
    return switch (v.kind) {
        .medium, .camera => true,
        .light => v.light_idx >= 0 and @as(usize, @intCast(v.light_idx)) < scene.lights.len and
            scene.lights[@intCast(v.light_idx)].lightType() != .delta_direction,
        .surface => v.bsdf.flags().isNonSpecular(),
    };
}

fn vertexConvertDensity(v: *const BdptVertex, pdf_in: Float, next: *const BdptVertex) Float {
    if (next.is_infinite_light) return pdf_in;
    const w = next.p.sub(v.p);
    const l2 = w.lenSq();
    if (!(l2 > 0.0)) return 0.0;
    const inv_dist2 = 1.0 / l2;
    var pdf = pdf_in;
    if (vertexIsOnSurface(next)) {
        pdf *= Vec3.absDotNormal(next.ng, w.scale(math.cfSqrt(inv_dist2)));
    }
    // Parallel projection has no inverse-square falloff.
    return if (v.ortho_area > 0) pdf / v.ortho_area else pdf * inv_dist2;
}

fn vertexCreateCameraRay(cam: *const fc.Camera, ray: Ray) BdptVertex {
    return .{
        .kind = .camera,
        .beta = spec.specSplat(1),
        .ortho_area = if (cam.kind == .orthographic and cam.lens_radius <= 0) cam.image_area else 0,
        .p = ray.o,
        .time = ray.time,
        .medium_id = ray.medium_id,
        .medium_inside = ray.medium_id,
        .medium_outside = ray.medium_id,
    };
}

fn vertexCreateCameraLens(cam: *const fc.Camera, cs: fc.CameraWiSample) BdptVertex {
    var v = vertexCreateCameraRay(cam, Ray.init(cs.p_lens, cs.wi.neg(), cs.time, cs.medium_id));
    v.beta = cs.Wi / spec.specSplat(cs.pdf);
    v.ng = cs.n_lens;
    v.ns = cs.n_lens;
    return v;
}

fn cameraEndpoint(cam: *const fc.Camera, u_time: Float) BdptVertex {
    return vertexCreateCameraRay(cam, .{ .time = cam.sampleTime(u_time), .medium_id = -1 });
}

fn vertexCreateLightLe(
    light: *const lights.Light,
    light_idx: i32,
    les: *const lights.LightLeSample,
    pdf_fwd: Float,
) BdptVertex {
    const ltype = light.lightType();
    var v = BdptVertex{
        .kind = .light,
        .is_infinite_light = (ltype == .infinite or ltype == .delta_direction),
        .beta = les.L,
        .pdf_fwd = pdf_fwd,
        .p = les.p_light,
        .p_err = les.p_light_err,
        .uv = les.uv_light,
        .time = les.ray.time,
        .medium_id = les.ray.medium_id,
        .medium_inside = les.ray.medium_id,
        .medium_outside = les.ray.medium_id,
        .light_idx = light_idx,
    };
    if (les.has_surface_normal) {
        v.ng = les.n_light;
        v.ns = les.n_light;
    }
    return v;
}

fn vertexCreateLightLi(
    light: *const lights.Light,
    light_idx: i32,
    ls: *const lights.LightLiSample,
    time: Float,
    beta: SampledSpectrum,
) BdptVertex {
    const ltype = light.lightType();
    var v = BdptVertex{
        .kind = .light,
        .is_infinite_light = (ltype == .infinite or ltype == .delta_direction),
        .beta = beta,
        .p = ls.p_light,
        .p_err = ls.p_light_err,
        .uv = ls.uv_light,
        .time = time,
        .medium_id = ls.medium_id,
        .medium_inside = ls.medium_id,
        .medium_outside = ls.medium_id,
        .light_idx = light_idx,
    };
    if (light.kind() == .diffuse_area) {
        v.ng = ls.n_light;
        v.ns = ls.n_light;
    }
    return v;
}

fn vertexCreateEscapedLight(ray: Ray, beta: SampledSpectrum, pdf_fwd: Float) BdptVertex {
    return .{
        .kind = .light,
        .is_infinite_light = true,
        .beta = beta,
        .pdf_fwd = pdf_fwd,
        .p = ray.at(1.0),
        .ng = ray.d.neg(),
        .ns = ray.d.neg(),
        .time = ray.time,
        .medium_id = ray.medium_id,
        .medium_inside = ray.medium_id,
        .medium_outside = ray.medium_id,
    };
}

fn vertexCreateSurface(
    si: *const SurfaceInteraction,
    bsdf: *const BSDF,
    ray_medium_id: i32,
    beta: SampledSpectrum,
    pdf: Float,
    prev: *const BdptVertex,
) BdptVertex {
    const transition = si.medium_inside != si.medium_outside;
    var v = BdptVertex{
        .kind = .surface,
        .beta = beta,
        .p = si.p,
        .p_err = si.p_err,
        .ng = si.n,
        .ns = si.shading.n,
        .wo = si.wo,
        .uv = si.uv,
        .time = si.time,
        .medium_id = ray_medium_id,
        .medium_inside = if (transition) si.medium_inside else ray_medium_id,
        .medium_outside = if (transition) si.medium_outside else ray_medium_id,
        .bsdf = bsdf.*,
        .area_light_id = si.area_light_id,
        .material_id = si.material_id,
        .face_index = si.face_index,
    };
    v.pdf_fwd = vertexConvertDensity(prev, pdf, &v);
    return v;
}

fn vertexCreateMedium(
    p: Vec3,
    wo: Vec3,
    time: Float,
    medium_id: i32,
    phase_g: Float,
    beta: SampledSpectrum,
    pdf: Float,
    prev: *const BdptVertex,
) BdptVertex {
    var v = BdptVertex{
        .kind = .medium,
        .beta = beta,
        .p = p,
        .wo = wo,
        .time = time,
        .medium_id = medium_id,
        .medium_inside = medium_id,
        .medium_outside = medium_id,
        .phase_g = phase_g,
    };
    v.pdf_fwd = vertexConvertDensity(prev, pdf, &v);
    return v;
}

fn vertexF(v: *const BdptVertex, next: *const BdptVertex, mode: TransportMode) SampledSpectrum {
    var wi = next.p.sub(v.p);
    const l2 = wi.lenSq();
    if (!(l2 > 0.0)) return spec.specZero();
    wi = wi.div(math.cfSqrt(l2));

    return switch (v.kind) {
        .surface => v.bsdf.f(v.wo, wi, mode),
        .medium => spec.specSplat(sampling.hgP(Vec3.dot(v.wo, wi), v.phase_g)),
        else => spec.specZero(),
    };
}

fn vertexLe(
    scene: *const sc.Scene,
    v: *const BdptVertex,
    prev_v: *const BdptVertex,
    swl: *const SampledWavelengths,
) SampledSpectrum {
    if (!vertexIsLight(v)) return spec.specZero();
    var w = prev_v.p.sub(v.p);
    const l2 = w.lenSq();
    if (!(l2 > 0.0)) return spec.specZero();
    w = w.div(math.cfSqrt(l2));

    if (v.is_infinite_light) {
        var Le = spec.specZero();
        // v4 Vertex::Le starts at the escaped endpoint ray(1); a portal's
        // window depends on the ray origin, not just the direction.
        const r = Ray.init(v.p, w.neg(), v.time, -1);
        for (scene.infinite_lights) |lid| {
            if (lid >= 0 and @as(usize, @intCast(lid)) < scene.lights.len) {
                Le += scene.lights[@intCast(lid)].le(r, swl);
            }
        }
        return Le;
    }
    if (v.kind == .surface and v.area_light_id >= 0 and
        @as(usize, @intCast(v.area_light_id)) < scene.lights.len)
    {
        // Vertex::Le tests the position hash independently of the ray hit.
        return scene.lights[@intCast(v.area_light_id)].lArea(
            v.p,
            v.ng,
            v.uv,
            w,
            swl,
            tex.evalAlphaCallback,
            @ptrCast(@constCast(&scene.textures)),
        );
    }
    return spec.specZero();
}

/// Directional density of the emitted light subpath, including light selection.
fn infiniteLightDensity(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    w: Vec3,
) Float {
    var pdf: Float = 0.0;
    const origin = Vec3.zero();
    const wi = w.neg();
    for (scene.infinite_lights) |lid| {
        if (lid >= 0 and @as(usize, @intCast(lid)) < scene.lights.len) {
            pdf += scene.lights[@intCast(lid)].infiniteOriginPdf(origin, wi) *
                power_ls.pmfNoCtx(lid);
        }
    }
    return pdf;
}

fn vertexPdfLight(
    scene: *const sc.Scene,
    v: *const BdptVertex,
    next: *const BdptVertex,
) Float {
    var w = next.p.sub(v.p);
    const l2 = w.lenSq();
    if (!(l2 > 0.0)) return 0.0;
    const inv_dist2 = 1.0 / l2;
    w = w.scale(math.cfSqrt(inv_dist2));

    var pdf: Float = 0.0;
    if (v.is_infinite_light) {
        const r = bdptSceneRadius(scene);
        pdf = 1.0 / (types.pi * (r * r));
    } else if (vertexIsOnSurface(v)) {
        const lid = if (v.kind == .light) v.light_idx else v.area_light_id;
        if (lid < 0 or @as(usize, @intCast(lid)) >= scene.lights.len) return 0.0;
        const ple = scene.lights[@intCast(lid)].pdfLePos(v.p, v.ng, v.uv, w);
        pdf = ple.pdf_dir * inv_dist2;
    } else {
        if (v.light_idx < 0 or @as(usize, @intCast(v.light_idx)) >= scene.lights.len) return 0.0;
        const ple = scene.lights[@intCast(v.light_idx)].pdfLeInf(Ray.init(v.p, w, v.time, v.medium_id));
        pdf = ple.pdf_dir * inv_dist2;
    }

    if (vertexIsOnSurface(next)) {
        pdf *= Vec3.absDotNormal(next.ng, w);
    }
    return pdf;
}

fn vertexPdfLightOrigin(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    v: *const BdptVertex,
    next: *const BdptVertex,
) Float {
    var w = next.p.sub(v.p);
    const l2 = w.lenSq();
    if (!(l2 > 0.0)) return 0.0;
    w = w.div(math.cfSqrt(l2));

    if (v.is_infinite_light) {
        return infiniteLightDensity(scene, power_ls, w);
    }

    const lid = if (v.kind == .light) v.light_idx else v.area_light_id;
    if (lid < 0 or @as(usize, @intCast(lid)) >= scene.lights.len) return 0.0;

    const pdf_choice = power_ls.pmfNoCtx(lid);
    const ple = if (vertexIsOnSurface(v))
        scene.lights[@intCast(lid)].pdfLePos(v.p, v.ng, v.uv, w)
    else
        scene.lights[@intCast(lid)].pdfLeInf(Ray.init(v.p, w, v.time, v.medium_id));
    return ple.pdf_pos * pdf_choice;
}

fn vertexPdf(
    scene: *const sc.Scene,
    v: *const BdptVertex,
    prev_opt: ?*const BdptVertex,
    next: *const BdptVertex,
) Float {
    if (v.kind == .light) {
        return vertexPdfLight(scene, v, next);
    }

    var wn = next.p.sub(v.p);
    const l2n = wn.lenSq();
    if (!(l2n > 0.0)) return 0.0;
    wn = wn.div(math.cfSqrt(l2n));

    var wp = Vec3.zero();
    if (prev_opt) |prev| {
        wp = prev.p.sub(v.p);
        const l2p = wp.lenSq();
        if (!(l2p > 0.0)) return 0.0;
        wp = wp.div(math.cfSqrt(l2p));
    }

    var pdf: Float = 0.0;
    switch (v.kind) {
        .camera => {
            const pw = scene.camera.pdfWe(Ray.init(v.p, wn, v.time, v.medium_id));
            pdf = pw.pdf_dir;
        },
        .surface => {
            pdf = v.bsdf.pdf(wp, wn, .radiance, BxDFReflTransFlags.all);
        },
        .medium => {
            pdf = sampling.hgP(Vec3.dot(wp, wn), v.phase_g);
        },
        .light => unreachable,
    }
    return vertexConvertDensity(v, pdf, next);
}

// ============================================================================
// 4. RandomWalk, GenerateCameraSubpath & GenerateLightSubpath
// ============================================================================

const RandomWalkMedCtx = struct {
    emitter: ?*const lights.Light,
    samp: *const BdptGenericSampler,
    vertex: *BdptVertex,
    prev: *BdptVertex,
    rd: *RayDiff,
    beta: SampledSpectrum,
    pdf_fwd: Float,
    bounces: i32,
    max_depth: i32,
    any_non_specular: bool,
    scattered: bool = false,
    terminated: bool = false,
};

fn randomWalkMedCb(
    c: *RandomWalkMedCtx,
    p: Vec3,
    mp: media.MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    if (!(sigma_maj[0] > 0.0)) {
        c.beta = spec.specZero();
        c.terminated = true;
        return false;
    }

    const p_absorb = types.fmax(0.0, mp.sigma_a[0] / sigma_maj[0]);
    const p_scatter = types.fmax(0.0, mp.sigma_s[0] / sigma_maj[0]);
    const p_null = types.fmax(0.0, 1.0 - p_absorb - p_scatter);
    const probs = [3]Float{ p_absorb, p_scatter, p_null };

    const um = c.samp.get1D();
    const ev: usize = sampling.sampleDiscrete(&probs, um, null, null) orelse 2;

    if (ev == 0) {
        c.terminated = true;
        return false;
    } else if (ev == 1) {
        if (c.emitter) |light| {
            if (!light.acceptsFirstScatter(p)) {
                c.terminated = true;
                return false;
            }
        }
        const pdf = T_maj[0] * mp.sigma_s[0];
        if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) {
            c.terminated = true;
            return false;
        }
        c.beta *= (T_maj * mp.sigma_s) / spec.specSplat(pdf);
        const wo = c.rd.ray.d.neg();
        c.vertex.* = vertexCreateMedium(p, wo, c.rd.ray.time, c.rd.ray.medium_id, mp.g, c.beta, c.pdf_fwd, c.prev);
        c.bounces += 1;
        if (c.bounces >= c.max_depth) {
            c.terminated = true;
            return false;
        }

        var ps_pdf: Float = 0.0;
        const wi = sampling.sampleHg(wo, mp.g, c.samp.get2D(), &ps_pdf);
        if (!(ps_pdf > 0.0) or !math.cfIsfinite(ps_pdf)) {
            c.terminated = true;
            return false;
        }
        // For exact HG sampling, p / pdf == 1.0
        c.pdf_fwd = ps_pdf;
        c.rd.ray = Ray.init(p, wi, c.rd.ray.time, c.rd.ray.medium_id);
        c.rd.has_diffs = false;
        c.any_non_specular = true;
        c.prev.pdf_rev = vertexConvertDensity(c.vertex, ps_pdf, c.prev);
        c.scattered = true;
        return false;
    } else {
        const sigma_n = spec.specClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
        const pdf = T_maj[0] * sigma_n[0];
        if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) {
            c.beta = spec.specZero();
            return false;
        }
        c.beta *= (T_maj * sigma_n) / spec.specSplat(pdf);
        return specValidNonzero(c.beta);
    }
}

/// Performs random walk appending up to `max_depth` vertices at `path[1 .. 1 + max_depth]`.
/// Caller must have already populated `path[0]` (the camera or light root vertex).
fn bdptRandomWalk(
    scene: *const sc.Scene,
    swl: *SampledWavelengths,
    rd_in: RayDiff,
    samp: *const BdptGenericSampler,
    beta_in: SampledSpectrum,
    pdf_init: Float,
    max_depth: i32,
    mode: TransportMode,
    emitter: ?*const lights.Light,
    path: []BdptVertex,
    regularize: bool,
    ray_count: ?*i64,
) i32 {
    if (max_depth <= 0) return 0;

    var rd = rd_in;
    var beta = beta_in;
    var bounces: i32 = 0;
    var any_non_specular = false;
    var pdf_fwd = pdf_init;

    while (true) {
        if (!specValidNonzero(beta)) break;

        const b_idx: usize = @intCast(bounces);
        const vertex = &path[b_idx + 1];
        const prev = &path[b_idx];

        if (ray_count) |rc| rc.* += 1;
        const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);

        var scattered = false;
        var terminated = false;
        if (rd.ray.medium_id >= 0) {
            if (scene.media.getConst(rd.ray.medium_id)) |med| {
                const t_max: Float = if (maybe_hit) |h| h.t_hit else types.inf;
                var med_rng = PbrtRNG.fromSampler(samp);
                const u_maj = samp.get1D();

                var mctx = RandomWalkMedCtx{
                    .emitter = if (bounces == 0) emitter else null,
                    .samp = samp,
                    .vertex = vertex,
                    .prev = prev,
                    .rd = &rd,
                    .beta = beta,
                    .pdf_fwd = pdf_fwd,
                    .bounces = bounces,
                    .max_depth = max_depth,
                    .any_non_specular = any_non_specular,
                };

                const T_maj = med.sampleTMaj(rd.ray, t_max, u_maj, &med_rng, swl, &mctx, randomWalkMedCb);
                beta = mctx.beta;
                pdf_fwd = mctx.pdf_fwd;
                bounces = mctx.bounces;
                any_non_specular = mctx.any_non_specular;
                scattered = mctx.scattered;
                terminated = mctx.terminated;

                if (!scattered) {
                    if (!(T_maj[0] > 0.0) or !math.cfIsfinite(T_maj[0])) {
                        beta = spec.specZero();
                    } else {
                        beta *= T_maj / spec.specSplat(T_maj[0]);
                    }
                }
            }
        }

        if (terminated or !specValidNonzero(beta)) return bounces;
        if (scattered) {
            continue;
        }

        const hit = maybe_hit orelse {
            if (mode == .radiance) {
                vertex.* = vertexCreateEscapedLight(rd.ray, beta, pdf_fwd);
                bounces += 1;
            }
            break;
        };

        var si = hit.si;
        if (scene.materials.isInterface(si.material_id)) {
            siSkipIntersection(&si, &rd, hit.t_hit);
            continue;
        }
        fc.computeDifferentials(&si, &rd, &scene.camera, samp.spp, scene.disable_texture_filtering);

        var bsdf = scene.evalBsdf(&si, swl, -1.0, true, mode, null) orelse {
            siSkipIntersection(&si, &rd, hit.t_hit);
            continue;
        };

        if (scene.force_diffuse) {
            const component = samp.get1D();
            const direction = samp.get2D();
            bsdf.forceDiffuse(si.wo, component, direction);
        }
        // GetBSDF consumes the override samples even on a blocked portal path.
        if (emitter) |light| {
            if (bounces == 0 and !light.acceptsFirstScatter(si.p)) break;
        }

        if (regularize and any_non_specular) {
            bsdf.regularize();
        }

        vertex.* = vertexCreateSurface(&si, &bsdf, rd.ray.medium_id, beta, pdf_fwd, prev);
        bounces += 1;
        if (bounces >= max_depth) break;

        const wo = si.wo;
        const uc = samp.get1D();
        const u_bsdf = samp.get2D();
        const bs = bsdf.sampleFSwl(wo, uc, u_bsdf, mode, BxDFReflTransFlags.all, swl);
        if (!bs.valid) break;

        pdf_fwd = if (bs.pdf_is_proportional)
            bsdf.pdf(wo, bs.wi, mode, BxDFReflTransFlags.all)
        else
            bs.pdf;
        any_non_specular = any_non_specular or !bs.flags.isSpecular();

        // #385 Site 1: Veach CorrectShadingNormal on RandomWalk surface bounce
        const csn = correctShadingNormal(si.n, si.shading.n, wo, bs.wi, mode);
        beta *= common.surfaceWeight(bs.f, Vec3.absDotNormal(bs.wi, si.shading.n), bs.pdf) * spec.specSplat(csn);
        rd = common.spawnRayDiff(&si, &rd, bs.wi, bs.flags, bs.eta);

        const rev_mode = mode.flip();
        var pdf_rev = bsdf.pdf(bs.wi, wo, rev_mode, BxDFReflTransFlags.all);
        if (bs.flags.isSpecular()) {
            vertex.delta = true;
            pdf_rev = 0.0;
            pdf_fwd = 0.0;
        }
        prev.pdf_rev = vertexConvertDensity(vertex, pdf_rev, prev);
    }
    return bounces;
}

fn generateCameraSubpath(
    scene: *const sc.Scene,
    rd: RayDiff,
    swl: *SampledWavelengths,
    samp: *const BdptGenericSampler,
    max_depth: i32,
    pdf_dir: Float,
    path: []BdptVertex,
    regularize: bool,
    ray_count: ?*i64,
) i32 {
    if (max_depth <= 0) return 0;
    path[0] = vertexCreateCameraRay(&scene.camera, rd.ray);
    return bdptRandomWalk(
        scene,
        swl,
        rd,
        samp,
        spec.specSplat(1),
        if (pdf_dir != 0) pdf_dir else scene.camera.pdfWe(rd.ray).pdf_dir,
        max_depth - 1,
        .radiance,
        null,
        path,
        regularize,
        ray_count,
    ) + 1;
}

fn generateLightSubpath(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    swl: *SampledWavelengths,
    samp: *const BdptGenericSampler,
    max_depth: i32,
    time: Float,
    path: []BdptVertex,
    regularize: bool,
    ray_count: ?*i64,
) i32 {
    if (max_depth <= 0 or scene.lights.len == 0) return 0;

    const sl = power_ls.sampleNoCtx(samp.get1D()) orelse return 0;
    if (sl.light_idx < 0 or @as(usize, @intCast(sl.light_idx)) >= scene.lights.len or !(sl.pmf > 0.0)) {
        return 0;
    }

    const light = &scene.lights[@intCast(sl.light_idx)];
    const ul0 = samp.get2D();
    const ul1 = samp.get2D();
    const les = light.sampleLe(
        ul0,
        ul1,
        swl,
        time,
        tex.evalAlphaCallback,
        @ptrCast(@constCast(&scene.textures)),
    );
    if (!les.valid or !(les.pdf_pos > 0.0) or !(les.pdf_dir > 0.0) or !specValidNonzero(les.L)) {
        return 0;
    }

    const p_l = sl.pmf * les.pdf_pos;
    path[0] = vertexCreateLightLe(light, sl.light_idx, &les, p_l);

    const abs_cos: Float = if (les.has_surface_normal) Vec3.absDotNormal(les.ray.d, les.n_light) else 1.0;
    const beta = les.L * spec.specSplat(abs_cos) / spec.specSplat(p_l * les.pdf_dir);

    const rd = RayDiff{ .ray = les.ray, .has_diffs = false };
    const n_verts = bdptRandomWalk(
        scene,
        swl,
        rd,
        samp,
        beta,
        les.pdf_dir,
        max_depth - 1,
        .importance,
        light,
        path,
        regularize,
        ray_count,
    );

    // Correct subpath sampling densities for infinite / distant lights
    if (path[0].is_infinite_light) {
        if (n_verts > 0) {
            path[1].pdf_fwd = les.pdf_pos;
            if (vertexIsOnSurface(&path[1])) {
                path[1].pdf_fwd *= Vec3.absDotNormal(les.ray.d, path[1].ng);
            }
        }
        path[0].pdf_fwd = infiniteLightDensity(scene, power_ls, les.ray.d);
    }
    return n_verts + 1;
}

// ============================================================================
// 5. Geometry Term G, MISWeight (#552 / #347), & ConnectBDPT (#385)
// ============================================================================

fn bdptG(
    scene: *const sc.Scene,
    samp: *const BdptGenericSampler,
    v0: *const BdptVertex,
    v1: *const BdptVertex,
    swl: *const SampledWavelengths,
    ray_count: ?*i64,
) SampledSpectrum {
    var d = v0.p.sub(v1.p);
    const l2 = d.lenSq();
    if (!(l2 > 0.0)) return spec.specZero();
    var g = 1.0 / l2;
    d = d.scale(math.cfSqrt(g));
    if (vertexIsOnSurface(v0)) g *= Vec3.absDotNormal(v0.ns, d);
    if (vertexIsOnSurface(v1)) g *= Vec3.absDotNormal(v1.ns, d);
    if (!(g > 0.0)) return spec.specZero();

    const tr = traceTrVisibility(scene, samp, v0, v1, swl, ray_count);
    return tr * spec.specSplat(g);
}

// SampleLi sees an offset receiver. Check emission toward the actual endpoint.
fn areaBackface(light: *const lights.Light, receiver: Vec3, ls: *const lights.LightLiSample) bool {
    return light.* == .diffuse_area and !light.diffuse_area.two_sided and
        Vec3.dotNormal(receiver.sub(ls.p_light), ls.n_light) < 0;
}

fn bdptLightContext(v: *const BdptVertex, wo_camera: Vec3) lights.LightSampleContext {
    if (!vertexIsOnSurface(v)) return lights.LightSampleContext.point(v.p, v.time);
    var ctx = lights.LightSampleContext.surface(v.p, v.p_err, v.ng, v.ns, v.time);
    if (v.kind == .surface) {
        const flags = v.bsdf.flags();
        if (flags.isReflective() and !flags.isTransmissive()) {
            ctx.offset(wo_camera);
        } else if (flags.isTransmissive() and !flags.isReflective()) {
            ctx.offset(wo_camera.neg());
        }
    }
    return ctx;
}

fn hasPortal(scene: *const sc.Scene) bool {
    for (scene.infinite_lights) |id| {
        if (id >= 0 and @as(usize, @intCast(id)) < scene.lights.len and
            scene.lights[@intCast(id)].kind() == .portal_image_infinite) return true;
    }
    return false;
}

// Preserve the direction and PDF returned by SampleLi for s == 1.
const DirectSample = struct {
    ctx: lights.LightSampleContext,
    wi: Vec3,
    pdf: Float,
};

fn directDensity(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    ctx: lights.LightSampleContext,
    wi: Vec3,
    selected: i32,
    sampled_pdf: Float,
) Float {
    var d: Float = 0;
    for (scene.infinite_lights) |id| {
        if (id < 0 or @as(usize, @intCast(id)) >= scene.lights.len) continue;
        const pdf = if (id == selected) sampled_pdf else scene.lights[@intCast(id)].pdfLi(ctx, wi, false);
        d += pdf * power_ls.pmfNoCtx(id);
    }
    return d;
}

fn misWeight(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    light_verts: []BdptVertex,
    cam_verts: []BdptVertex,
    sampled: *BdptVertex,
    direct: ?DirectSample,
    camera_pdf_dir: Float,
    s: i32,
    t: i32,
    crop_splat_scale: Float,
) Float {
    if (s + t == 2) return 1.0;

    const qs: ?*BdptVertex = if (s == 1)
        sampled
    else if (s > 0)
        &light_verts[@intCast(s - 1)]
    else
        null;
    const pt: ?*BdptVertex = if (t == 1)
        sampled
    else if (t > 0)
        &cam_verts[@intCast(t - 1)]
    else
        null;
    const qs_minus: ?*BdptVertex = if (s > 1) &light_verts[@intCast(s - 2)] else null;
    const pt_minus: ?*BdptVertex = if (t > 1) &cam_verts[@intCast(t - 2)] else null;

    // Save mutated scalar fields to avoid copying full BdptVertex structs
    var saved_pt_delta = false;
    var saved_qs_delta = false;
    var saved_pt_rev: Float = 0.0;
    var saved_ptm_rev: Float = 0.0;
    var saved_qs_rev: Float = 0.0;
    var saved_qsm_rev: Float = 0.0;

    if (pt) |p| {
        saved_pt_delta = p.delta;
        p.delta = false;
    }
    if (qs) |q| {
        saved_qs_delta = q.delta;
        q.delta = false;
    }

    if (pt) |p| {
        saved_pt_rev = p.pdf_rev;
        p.pdf_rev = if (s > 0)
            vertexPdf(scene, qs.?, qs_minus, p)
        else
            vertexPdfLightOrigin(scene, power_ls, p, pt_minus.?);
    }
    if (pt_minus) |pm| {
        saved_ptm_rev = pm.pdf_rev;
        pm.pdf_rev = if (s > 0)
            vertexPdf(scene, pt.?, qs, pm)
        else
            vertexPdfLight(scene, pt.?, pm);
    }
    if (qs) |q| {
        saved_qs_rev = q.pdf_rev;
        q.pdf_rev = if (t == 1) vertexConvertDensity(pt.?, camera_pdf_dir, q) else vertexPdf(scene, pt.?, pt_minus, q);
    }
    if (qs_minus) |qm| {
        saved_qsm_rev = qm.pdf_rev;
        qm.pdf_rev = vertexPdf(scene, qs.?, pt, qm);
    }

    // The ratios telescope through the emission density E. Only the s'=1
    // strategy samples the receiver's visible portal window with density D.
    const origin = if (s == 0) pt.? else if (s == 1) sampled else &light_verts[0];
    var direct_possible = true;
    var direct_factor: Float = 1;
    if (origin.is_infinite_light and !vertexIsDeltaLight(scene, origin) and hasPortal(scene)) {
        const e = remap0(if (s == 0) origin.pdf_rev else origin.pdf_fwd);
        const d = if (s == 1)
            directDensity(scene, power_ls, direct.?.ctx, direct.?.wi, origin.light_idx, direct.?.pdf)
        else blk: {
            const receiver = if (s == 0) pt_minus.? else &light_verts[1];
            const wi = if (s == 0) origin.ng.neg() else receiver.wo;
            const wo = if (s == 0) receiver.wo else (if (s == 2) pt.?.p else light_verts[2].p).sub(receiver.p);
            break :blk directDensity(scene, power_ls, bdptLightContext(receiver, wo), wi, -1, 0);
        };
        direct_possible = d > 0;
        if (direct_possible) direct_factor = if (s == 1) e / d else d / e;
    }

    var sum_ri: Float = 0.0;

    // Hypothetical strategies along the camera subpath (t >= 2 only)
    var ri: Float = 1.0;
    var ci: i32 = t - 1;
    while (ci > 0) : (ci -= 1) {
        const cidx: usize = @intCast(ci);
        ri *= remap0(cam_verts[cidx].pdf_rev) / remap0(cam_verts[cidx].pdf_fwd);
        // mmp/pbrt-v4#347: crop-window scaling for hypothetical t' == 1 strategy
        if (ci == 1) ri /= crop_splat_scale;
        if (!cam_verts[cidx].delta and !cam_verts[cidx - 1].delta) {
            if (s == 0 and ci == t - 1) {
                if (direct_possible) sum_ri += ri * direct_factor;
            } else {
                sum_ri += ri;
            }
        }
    }

    // Hypothetical strategies along the light subpath
    ri = 1.0;
    var li: i32 = s - 1;
    while (li >= 0) : (li -= 1) {
        const lidx: usize = @intCast(li);
        const lv: *const BdptVertex = if (s == 1 and li == 0) sampled else &light_verts[lidx];
        ri *= remap0(lv.pdf_rev) / remap0(lv.pdf_fwd);
        const delta_light_v = if (li > 0)
            light_verts[lidx - 1].delta
        else
            vertexIsDeltaLight(scene, lv);
        if (!lv.delta and !delta_light_v) {
            if (li == 1) {
                if (direct_possible) sum_ri += ri * direct_factor;
            } else {
                sum_ri += ri;
            }
        }
    }

    // CRITICAL mmp/pbrt-v4#552 fix: multiply sumRi by crop_splat_scale when t == 1
    if (t == 1) {
        sum_ri *= crop_splat_scale;
    }

    // Restore all temporarily modified fields
    if (qs_minus) |qm| qm.pdf_rev = saved_qsm_rev;
    if (qs) |q| q.pdf_rev = saved_qs_rev;
    if (pt_minus) |pm| pm.pdf_rev = saved_ptm_rev;
    if (pt) |p| p.pdf_rev = saved_pt_rev;
    if (qs) |q| q.delta = saved_qs_delta;
    if (pt) |p| p.delta = saved_pt_delta;

    if (s == 1) {
        if (!direct_possible) return 0;
        sum_ri *= direct_factor;
    }
    const w = 1.0 / (1.0 + sum_ri);
    return if (math.cfIsfinite(w) and w >= 0.0) w else 0.0;
}

fn connectBdpt(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    swl: *const SampledWavelengths,
    light_verts: []BdptVertex,
    cam_verts: []BdptVertex,
    s: i32,
    t: i32,
    samp: *const BdptGenericSampler,
    crop_splat_scale: Float,
    out_p_raster: ?*Vec2,
    out_has_p_raster: ?*bool,
    out_mis_weight: ?*Float,
    ray_count: ?*i64,
) SampledSpectrum {
    if (out_has_p_raster) |hp| hp.* = false;
    if (out_mis_weight) |mw| mw.* = 0.0;

    if (s < 0 or t < 1 or (s == 0 and t < 2) or (s == 1 and t == 1)) {
        return spec.specZero();
    }
    // Ignore invalid connections when camera endpoint is an escaped/infinite light vertex
    if (t > 1 and s != 0 and cam_verts[@intCast(t - 1)].kind == .light) {
        return spec.specZero();
    }

    var L = spec.specZero();
    var direct: ?DirectSample = null;
    var sampled = BdptVertex{};
    var camera_pdf_dir: Float = 0;

    if (s == 0) {
        // Interpret camera subpath directly as complete path hitting light
        const pt = &cam_verts[@intCast(t - 1)];
        if (vertexIsLight(pt)) {
            L = vertexLe(scene, pt, &cam_verts[@intCast(t - 2)], swl) * pt.beta;
        }
    } else if (t == 1) {
        // Connect light subpath vertex qs directly to camera lens
        const qs = &light_verts[@intCast(s - 1)];
        if (vertexIsConnectible(scene, qs)) {
            const u_cam = samp.get2D();
            if (scene.camera.sampleWi(qs.p, qs.ng, qs.time, u_cam)) |cs| {
                if (cs.pdf > 0.0) {
                    if (out_p_raster) |pr| pr.* = cs.p_raster;
                    if (out_has_p_raster) |hp| hp.* = true;

                    sampled = vertexCreateCameraLens(&scene.camera, cs);
                    camera_pdf_dir = cs.pdf_dir;
                    L = qs.beta * vertexF(qs, &sampled, .importance) * sampled.beta;
                    if (vertexIsOnSurface(qs)) {
                        L *= spec.specSplat(Vec3.absDotNormal(cs.wi, qs.ns));
                        // #385 Site 2: Veach CorrectShadingNormal for t == 1 light vertex
                        if (qs.kind == .surface) {
                            L *= spec.specSplat(correctShadingNormal(qs.ng, qs.ns, qs.wo, cs.wi, .importance));
                        }
                    }
                    if (specValidNonzero(L)) {
                        const tr = traceTrVisibility(scene, samp, qs, &sampled, swl, ray_count);
                        // mmp/pbrt-v4#347: crop-window splat scaling
                        L *= tr;
                        L *= spec.specSplat(crop_splat_scale);
                    }
                }
            }
        }
    } else if (s == 1) {
        // Sample point on a light source and connect to camera subpath vertex pt
        const pt = &cam_verts[@intCast(t - 1)];
        if (vertexIsConnectible(scene, pt) and scene.lights.len > 0) {
            if (power_ls.sampleNoCtx(samp.get1D())) |sl| {
                if (sl.light_idx >= 0 and @as(usize, @intCast(sl.light_idx)) < scene.lights.len and sl.pmf > 0.0) {
                    const lctx = bdptLightContext(pt, pt.wo);

                    // allow_incomplete_pdf = false for bidirectional consistency
                    const light = &scene.lights[@intCast(sl.light_idx)];
                    const ls = light.sampleLi(
                        lctx,
                        samp.get2D(),
                        swl,
                        false,
                        tex.evalAlphaCallback,
                        @ptrCast(@constCast(&scene.textures)),
                    );
                    if (ls.valid and specValidNonzero(ls.L) and ls.pdf > 0.0) {
                        if (areaBackface(light, pt.p, &ls)) return spec.specZero();
                        direct = .{ .ctx = lctx, .wi = ls.wi, .pdf = ls.pdf };
                        sampled = vertexCreateLightLi(
                            light,
                            sl.light_idx,
                            &ls,
                            pt.time,
                            ls.L / spec.specSplat(ls.pdf * sl.pmf),
                        );
                        sampled.pdf_fwd = vertexPdfLightOrigin(scene, power_ls, &sampled, pt);
                        L = pt.beta * vertexF(pt, &sampled, .radiance) * sampled.beta;
                        if (vertexIsOnSurface(pt)) {
                            L *= spec.specSplat(Vec3.absDotNormal(ls.wi, pt.ns));
                        }
                        if (specValidNonzero(L)) {
                            L *= traceTrVisibility(scene, samp, pt, &sampled, swl, ray_count);
                        }
                    }
                }
            }
        }
    } else {
        // General bidirectional connection: s > 1 && t > 1
        const qs = &light_verts[@intCast(s - 1)];
        const pt = &cam_verts[@intCast(t - 1)];
        if (vertexIsConnectible(scene, qs) and vertexIsConnectible(scene, pt)) {
            L = qs.beta * vertexF(qs, pt, .importance) *
                vertexF(pt, qs, .radiance) * pt.beta;
            if (specValidNonzero(L)) {
                // #385 Site 3: Veach CorrectShadingNormal for general light-subpath surface vertex
                if (qs.kind == .surface) {
                    const wi = pt.p.sub(qs.p).norm();
                    L *= spec.specSplat(correctShadingNormal(qs.ng, qs.ns, qs.wo, wi, .importance));
                }
                if (specValidNonzero(L)) {
                    L *= bdptG(scene, samp, qs, pt, swl, ray_count);
                }
            }
        }
    }

    if (!specValidNonzero(L)) return spec.specZero();

    const mis_w = misWeight(scene, power_ls, light_verts, cam_verts, &sampled, direct, camera_pdf_dir, s, t, crop_splat_scale);
    if (out_mis_weight) |mw| mw.* = mis_w;
    L *= spec.specSplat(mis_w);
    return if (specValidNonzero(L)) L else spec.specZero();
}

// ============================================================================
// 6. integrateBdpt — Bidirectional Path Tracing Integrator
// ============================================================================

inline fn bdptBufferIndex(s: i32, t: i32) i32 {
    const above = s + t - 2;
    return s + @divTrunc(above * (5 + above), 2);
}

fn bdptFilmName(buf: *[64]u8, depth: u32, s: u32, t: u32) []const u8 {
    // Zero-padded signed decimals include a '+' in Zig. The indices are nonnegative.
    return std.fmt.bufPrint(buf, "bdpt_d{d:0>2}_s{d:0>2}_t{d:0>2}.exr", .{ depth, s, t }) catch unreachable;
}

const BdptTileCtx = struct {
    scene: *sc.Scene,
    power_ls: *const lights.LightSampler,
    proto_sampler: *const sampling.Sampler,
    weight_films: []?fc.Film,
    spp: i32,
    max_depth: i32,
    crop_splat_scale: Float,
    regularize: bool,
    disable_pixel_jitter: bool,
    disable_wavelength_jitter: bool,
    visualize_weights: bool,
    total_rays: std.atomic.Value(i64) = .init(0),
    samples_completed: std.atomic.Value(i64) = .init(0),
};

fn bdptTileWorker(ctx: *BdptTileCtx, x0: i32, y0: i32, x1: i32, y1: i32) void {
    const scene = ctx.scene;
    const alloc = scene.allocator;
    const max_depth = ctx.max_depth;
    const max_cam: usize = @intCast(max_depth + 2);
    const max_light: usize = @intCast(max_depth + 1);

    var stack_cam: [64]BdptVertex = undefined;
    var stack_light: [64]BdptVertex = undefined;
    const heap_cam: ?[]BdptVertex = if (max_cam > 64) alloc.alloc(BdptVertex, max_cam) catch return else null;
    defer if (heap_cam) |hc| alloc.free(hc);
    const heap_light: ?[]BdptVertex = if (max_light > 64) alloc.alloc(BdptVertex, max_light) catch return else null;
    defer if (heap_light) |hl| alloc.free(hl);

    const cam_verts: []BdptVertex = if (heap_cam) |hc| hc else stack_cam[0..max_cam];
    const light_verts: []BdptVertex = if (heap_light) |hl| hl else stack_light[0..max_light];

    var samp = ctx.proto_sampler.clone();
    const gsamp = BdptGenericSampler{
        .ctx = @ptrCast(&samp),
        .get_1d_fn = pbrtSampGet1D,
        .get_2d_fn = pbrtSampGet2D,
        .spp = ctx.spp,
    };

    const rd_scale = types.fmax(0.125, 1.0 / math.cfSqrt(@as(Float, @floatFromInt(ctx.spp))));
    var local_rays: i64 = 0;
    var local_samples: i64 = 0;

    var py = y0;
    while (py < y1) : (py += 1) {
        var px = x0;
        while (px < x1) : (px += 1) {
            const p_pixel = Point2i.init(px, py);
            var s_idx: i32 = 0;
            while (s_idx < ctx.spp) : (s_idx += 1) {
                samp.startPixel(p_pixel, s_idx, 0);

                var lu = samp.get1D();
                if (ctx.disable_wavelength_jitter) lu = 0.5;
                var swl = scene.film.sampleWavelengths(lu);

                const cs = fc.getCameraSample(&scene.film.filter, &samp, p_pixel, ctx.disable_pixel_jitter);
                var rd = RayDiff{};
                var pdf_dir: Float = 0;
                const cam_w = scene.camera.generateRayDifferentialPdf(cs, &swl, &rd, &pdf_dir);
                var n_cam: i32 = 1;
                if (cam_w > 0) {
                    if (!ctx.disable_pixel_jitter and rd.has_diffs) rd.scaleDifferentials(rd_scale);
                    n_cam = generateCameraSubpath(scene, rd, &swl, &gsamp, @intCast(max_cam), pdf_dir, cam_verts, ctx.regularize, &local_rays);
                } else {
                    // A rejected camera ray still allows an independent t=1 connection.
                    cam_verts[0] = cameraEndpoint(&scene.camera, cs.time);
                }
                const n_light = generateLightSubpath(scene, ctx.power_ls, &swl, &gsamp, @intCast(max_light), cam_verts[0].time, light_verts, ctx.regularize, &local_rays);
                // Direct lighting (s=1) is independent of the emitted light path.
                const light_limit = @max(n_light, 1);
                const visualize = ctx.weight_films.len != 0;
                const last_camera = if (visualize) max_depth + 2 else n_cam;
                var L = spec.specZero();
                var t: i32 = 1;
                while (t <= last_camera) : (t += 1) {
                    const last_light = if (visualize and t > 1) max_depth + 2 - t else light_limit;
                    var s: i32 = 0;
                    while (s <= last_light) : (s += 1) {
                        const depth = s + t - 2;
                        if ((s == 1 and t == 1) or depth < 0 or depth > max_depth) continue;
                        var p_new = Vec2.init(0, 0);
                        var has_p_new = false;
                        var mis_w: Float = 0;
                        const path = if (t <= n_cam and s <= light_limit)
                            connectBdpt(scene, ctx.power_ls, &swl, light_verts, cam_verts, s, t, &gsamp, ctx.crop_splat_scale, &p_new, &has_p_new, &mis_w, &local_rays)
                        else
                            spec.specZero();
                        if (visualize) {
                            if (ctx.weight_films[@intCast(bdptBufferIndex(s, t))]) |*wf| {
                                var value = path;
                                if (!ctx.visualize_weights and mis_w != 0) value /= spec.specSplat(mis_w);
                                if (t == 1) {
                                    if (has_p_new and specValidNonzero(value)) wf.addSplat(p_new, value, &swl);
                                } else {
                                    // Include zero samples in every strategy's filter denominator.
                                    wf.addSample(p_pixel, value * spec.specSplat(cam_w), &swl, null, cs.filter_weight);
                                }
                            }
                        }
                        if (t != 1) {
                            L += path;
                        } else if (has_p_new and specValidNonzero(path)) {
                            scene.film.addSplat(p_new, path, &swl);
                        }
                    }
                }
                L *= spec.specSplat(cam_w);
                if (spec.specHasNan(L) or !math.cfIsfinite(spec.swlToY(L, &swl))) L = spec.specZero();
                scene.film.addSample(p_pixel, L, &swl, null, cs.filter_weight);
                local_samples += 1;
            }
        }
    }

    _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
    _ = ctx.samples_completed.fetchAdd(local_samples, .monotonic);
}

pub const BdptError = error{ BdptImageFailed, OutOfMemory };

const BdptStrategy = struct {
    depth: u32 = 0,
    s: u32 = 0,
    t: u32 = 2,

    fn reportFailure(self: BdptStrategy, err: anyerror) BdptError {
        var buf: [64]u8 = undefined;
        const path = bdptFilmName(&buf, self.depth, self.s, self.t);
        std.debug.print("pbrt: failed to write image \"{s}\": {s}\n", .{ path, @errorName(err) });
        return error.BdptImageFailed;
    }
};

fn deinitStrategyFilms(alloc: std.mem.Allocator, films: []?fc.Film) void {
    for (films) |*slot| {
        if (slot.*) |*film| film.deinit(alloc);
    }
    alloc.free(films);
}

fn initStrategyFilms(alloc: std.mem.Allocator, source: *const fc.Film, max_depth: i32, current: *BdptStrategy) ![]?fc.Film {
    const n: usize = @intCast(@divTrunc((1 + max_depth) * (6 + max_depth), 2));
    const films = try alloc.alloc(?fc.Film, n);
    @memset(films, null);
    errdefer deinitStrategyFilms(alloc, films);
    var depth: i32 = 0;
    while (depth <= max_depth) : (depth += 1) {
        var s: i32 = 0;
        while (s <= depth + 2) : (s += 1) {
            const t = depth + 2 - s;
            if (t == 0 or (s == 1 and t == 1)) continue;
            current.* = .{ .depth = @intCast(depth), .s = @intCast(s), .t = @intCast(t) };
            films[@intCast(bdptBufferIndex(s, t))] = try fc.Film.initMatchingRgb(alloc, source);
        }
    }
    return films;
}

pub fn integrateBdpt(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) BdptError!void {
    const t0 = thread.monotonicSeconds();
    if (out_stats) |st| st.* = .{};
    if (!scene.has_film) return;

    ensureWorkerPool(opts);

    const alloc = scene.allocator;
    const spp = scene.renderSpp(opts);

    var max_depth: i32 = if (opts.max_depth_override >= 0)
        opts.max_depth_override
    else if (scene.integrator.max_depth >= 0)
        scene.integrator.max_depth
    else
        5;

    const vis_strat = scene.integrator.bdpt_visualizestrategies;
    const vis_wt = scene.integrator.bdpt_visualizeweights;
    if ((vis_strat or vis_wt) and max_depth > 5) max_depth = 5;

    const seed: i32 = scene.samplerSeed(opts);

    // BDPT uses PowerLightSampler (context-less light sampling matching pbrt-v4)
    var power_ls = try lights.LightSampler.init(alloc, .power, scene.lights);
    defer power_ls.deinit(alloc);

    var proto = try PrototypeSampler.init(alloc, scene, spp, seed);
    defer proto.deinit(alloc);

    var strategy = BdptStrategy{};
    const weight_films: []?fc.Film = if (vis_strat or vis_wt)
        initStrategyFilms(alloc, scene.film, max_depth, &strategy) catch |err| return strategy.reportFailure(err)
    else
        &.{};
    defer deinitStrategyFilms(alloc, weight_films);

    var ctx = BdptTileCtx{
        .scene = scene,
        .power_ls = &power_ls,
        .proto_sampler = &proto.sampler,
        .weight_films = weight_films,
        .spp = spp,
        .max_depth = max_depth,
        .crop_splat_scale = bdptCropSplatScale(scene.film),
        .regularize = scene.integrator.regularize or scene.integrator.bdpt_regularize,
        .disable_pixel_jitter = opts.disable_pixel_jitter or scene.disable_pixel_jitter,
        .disable_wavelength_jitter = opts.disable_wavelength_jitter or scene.disable_wavelength_jitter,
        .visualize_weights = vis_wt,
    };

    const pb = scene.film.pixel_bounds;
    thread.parallelFor2D(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y, 16, &ctx, bdptTileWorker);

    const inv_spp: Float = 1.0 / @as(Float, @floatFromInt(spp));

    if (weight_films.len > 0) {
        var depth: i32 = 0;
        while (depth <= max_depth) : (depth += 1) {
            var s: i32 = 0;
            while (s <= depth + 2) : (s += 1) {
                const t = depth + 2 - s;
                if (t == 0 or (s == 1 and t == 1)) continue;
                const film = &weight_films[@intCast(bdptBufferIndex(s, t))].?;
                strategy = .{ .depth = @intCast(depth), .s = @intCast(s), .t = @intCast(t) };
                var buf: [64]u8 = undefined;
                const path = bdptFilmName(&buf, strategy.depth, strategy.s, strategy.t);
                film.writeImage(alloc, path, inv_spp) catch |err| return strategy.reportFailure(err);
            }
        }
    }

    if (out_stats) |st| {
        st.render_time_sec = thread.monotonicSeconds() - t0;
        st.total_rays = ctx.total_rays.load(.monotonic);
        st.samples_completed = ctx.samples_completed.load(.monotonic);
        st.splat_scale = inv_spp;
    }
}

// ============================================================================
// 7. integrateLightPath — LightPath Integrator (Exact pbrt-v4 + #385)
// ============================================================================

const LightPathTileCtx = struct {
    scene: *sc.Scene,
    power_ls: *const lights.LightSampler,
    proto_sampler: *const sampling.Sampler,
    spp: i32,
    max_depth: i32,
    crop_splat_scale: Float,
    disable_pixel_jitter: bool,
    disable_wavelength_jitter: bool,
    total_rays: std.atomic.Value(i64) = .init(0),
    samples_completed: std.atomic.Value(i64) = .init(0),
};

fn lightPathTileWorker(ctx: *LightPathTileCtx, x0: i32, y0: i32, x1: i32, y1: i32) void {
    const scene = ctx.scene;
    var samp = ctx.proto_sampler.clone();

    var local_rays: i64 = 0;
    var local_samples: i64 = 0;

    var py = y0;
    while (py < y1) : (py += 1) {
        var px = x0;
        while (px < x1) : (px += 1) {
            const p_pixel = Point2i.init(px, py);
            var s_idx: i32 = 0;
            while (s_idx < ctx.spp) : (s_idx += 1) {
                samp.startPixel(p_pixel, s_idx, 0);
                local_samples += 1;

                // Sample a directly visible environment with a camera ray, then
                // restore the original dimensions of the emitted light path.
                if (scene.infinite_lights.len != 0) {
                    const u = samp.get1D();
                    var lambda = scene.film.sampleWavelengths(if (ctx.disable_wavelength_jitter) 0.5 else u);
                    const cs = fc.getCameraSample(&scene.film.filter, &samp, p_pixel, ctx.disable_pixel_jitter);
                    var sky = spec.specZero();
                    var ray = RayDiff{};
                    const weight = scene.camera.generateRay(cs, &lambda, &ray.ray);
                    while (weight > 0) {
                        local_rays += 1;
                        const hit = scene.intersectAlpha(ray.ray, types.inf, shapes.alpha_u_hash) orelse {
                            for (scene.infinite_lights) |lid| {
                                sky += spec.specSplat(weight) * scene.lights[@intCast(lid)].le(ray.ray, &lambda);
                            }
                            break;
                        };
                        if (!scene.materials.isInterface(hit.si.material_id)) break;
                        siSkipIntersection(&hit.si, &ray, hit.t_hit);
                    }
                    scene.film.addSample(p_pixel, sky, &lambda, null, cs.filter_weight);
                    samp.startPixel(p_pixel, s_idx, 0);
                }
                var lu = samp.get1D();
                if (ctx.disable_wavelength_jitter) lu = 0.5;
                var swl = scene.film.sampleWavelengths(lu);

                const sl = ctx.power_ls.sampleNoCtx(samp.get1D()) orelse continue;
                if (sl.light_idx < 0 or @as(usize, @intCast(sl.light_idx)) >= scene.lights.len or !(sl.pmf > 0.0)) {
                    continue;
                }

                const light = &scene.lights[@intCast(sl.light_idx)];
                const time = scene.camera.sampleTime(samp.get1D());
                const ul0 = samp.get2D();
                const ul1 = samp.get2D();
                const les = light.sampleLe(
                    ul0,
                    ul1,
                    &swl,
                    time,
                    tex.evalAlphaCallback,
                    @ptrCast(@constCast(&scene.textures)),
                );
                if (!les.valid or !(les.pdf_pos > 0.0) or !(les.pdf_dir > 0.0) or !specValidNonzero(les.L)) {
                    continue;
                }

                // Directly visible emissive light source (t == 1, s == 1)
                if (les.has_surface_normal and light.lightType() == .area) {
                    const u_cam = samp.get2D();
                    if (scene.camera.sampleWi(les.p_light, les.n_light, time, u_cam)) |cs| {
                        if (cs.pdf > 0.0) {
                            const Le = light.lArea(les.p_light, les.n_light, les.uv_light, cs.wi, &swl, null, null);
                            const abs_cos_l = Vec3.absDotNormal(les.n_light, cs.wi);
                            if (specValidNonzero(Le) and abs_cos_l > 0.0) {
                                if (common.surfaceUnoccluded(
                                    scene,
                                    les.p_light,
                                    les.p_light_err,
                                    les.n_light,
                                    cs.p_lens,
                                    Vec3.zero(),
                                    cs.n_lens,
                                    time,
                                    &local_rays,
                                )) {
                                    // Unbiased area-density estimator matching les.pdf_pos
                                    const L = Le * spec.specSplat(abs_cos_l) * cs.Wi /
                                        spec.specSplat(sl.pmf * les.pdf_pos * cs.pdf) * spec.specSplat(ctx.crop_splat_scale);
                                    if (specValidNonzero(L)) {
                                        scene.film.addSplat(cs.p_raster, L, &swl);
                                    }
                                }
                            }
                        }
                    }
                }

                // Trace light path bounces
                var depth: i32 = 0;
                var rd = RayDiff{ .ray = les.ray, .has_diffs = false };

                const abs_cos: Float = if (les.has_surface_normal) Vec3.absDotNormal(les.ray.d, les.n_light) else 1.0;
                var beta = les.L * spec.specSplat(abs_cos) / spec.specSplat(sl.pmf * les.pdf_pos * les.pdf_dir);

                while (specValidNonzero(beta)) {
                    local_rays += 1;
                    const hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash) orelse break;
                    var si = hit.si;

                    if (scene.materials.isInterface(si.material_id)) {
                        siSkipIntersection(&si, &rd, hit.t_hit);
                        continue;
                    }
                    fc.computeDifferentials(&si, &rd, &scene.camera, ctx.spp, scene.disable_texture_filtering);
                    const bsdf = scene.sampledBsdf(&si, &swl, &samp, .importance) orelse {
                        siSkipIntersection(&si, &rd, hit.t_hit);
                        continue;
                    };

                    if (depth == 0 and !light.acceptsFirstScatter(si.p)) break;
                    const cur_depth = depth;
                    depth += 1;
                    if (cur_depth == ctx.max_depth) break;

                    // Connect surface vertex directly to camera (t == 1)
                    const u_cam = samp.get2D();
                    if (scene.camera.sampleWi(si.p, si.n, si.time, u_cam)) |cs| {
                        if (cs.pdf > 0.0) {
                            // #385 Site 4: Veach CorrectShadingNormal on LightPath camera connection
                            const csn = correctShadingNormal(si.n, si.shading.n, si.wo, cs.wi, .importance);
                            const f_val = bsdf.f(si.wo, cs.wi, .importance);
                            const L = beta * f_val * spec.specSplat(Vec3.absDotNormal(cs.wi, si.shading.n)) *
                                spec.specSplat(csn) * cs.Wi / spec.specSplat(cs.pdf) * spec.specSplat(ctx.crop_splat_scale);
                            if (specValidNonzero(L) and common.surfaceUnoccluded(
                                scene,
                                si.p,
                                si.p_err,
                                si.n,
                                cs.p_lens,
                                Vec3.zero(),
                                cs.n_lens,
                                si.time,
                                &local_rays,
                            )) {
                                scene.film.addSplat(cs.p_raster, L, &swl);
                            }
                        }
                    }

                    // Sample BSDF for next bounce
                    const uc = samp.get1D();
                    const u_bsdf = samp.get2D();
                    const bs = bsdf.sampleFSwl(si.wo, uc, u_bsdf, .importance, BxDFReflTransFlags.all, &swl);
                    if (!bs.valid) break;

                    // #385 Site 5: Veach CorrectShadingNormal on LightPath surface bounce
                    const csn = correctShadingNormal(si.n, si.shading.n, si.wo, bs.wi, .importance);
                    beta *= common.surfaceWeight(bs.f, Vec3.absDotNormal(bs.wi, si.shading.n), bs.pdf) * spec.specSplat(csn);
                    rd = common.spawnRayDiff(&si, &rd, bs.wi, bs.flags, bs.eta);
                }
            }
        }
    }

    _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
    _ = ctx.samples_completed.fetchAdd(local_samples, .monotonic);
}

pub fn integrateLightPath(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    const t0 = thread.monotonicSeconds();
    if (out_stats) |st| st.* = .{};
    if (!scene.has_film) return;

    ensureWorkerPool(opts);

    const alloc = scene.allocator;
    const spp = scene.renderSpp(opts);
    const max_depth: i32 = if (opts.max_depth_override >= 0)
        opts.max_depth_override
    else if (scene.integrator.max_depth >= 0)
        scene.integrator.max_depth
    else
        5;
    const seed: i32 = scene.samplerSeed(opts);

    const inv_spp: Float = 1.0 / @as(Float, @floatFromInt(spp));
    if (scene.lights.len == 0) {
        if (out_stats) |st| {
            st.render_time_sec = thread.monotonicSeconds() - t0;
            st.splat_scale = inv_spp;
        }
        return;
    }

    var power_ls = lights.LightSampler.init(alloc, .power, scene.lights) catch return;
    defer power_ls.deinit(alloc);

    var proto = PrototypeSampler.init(alloc, scene, spp, seed) catch return;
    defer proto.deinit(alloc);

    var ctx = LightPathTileCtx{
        .scene = scene,
        .power_ls = &power_ls,
        .proto_sampler = &proto.sampler,
        .spp = spp,
        .max_depth = max_depth,
        .crop_splat_scale = bdptCropSplatScale(scene.film),
        .disable_pixel_jitter = opts.disable_pixel_jitter or scene.disable_pixel_jitter,
        .disable_wavelength_jitter = opts.disable_wavelength_jitter or scene.disable_wavelength_jitter,
    };

    const pb = scene.film.pixel_bounds;
    thread.parallelFor2D(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y, 16, &ctx, lightPathTileWorker);

    if (out_stats) |st| {
        st.render_time_sec = thread.monotonicSeconds() - t0;
        st.total_rays = ctx.total_rays.load(.monotonic);
        st.samples_completed = ctx.samples_completed.load(.monotonic);
        st.splat_scale = inv_spp;
    }
}

// ============================================================================
// 8. integrateMlt — Primary Sample Space Multiplexed MLT (Exact pbrt-v4)
// ============================================================================

const mlt_stream_camera: i32 = 0;
const mlt_stream_light: i32 = 1;
const mlt_stream_connection: i32 = 2;
const mlt_num_streams: i32 = 3;

pub const MltPrimarySample = struct {
    value: Float = 0.0,
    last_mod_iter: i64 = 0,
    value_backup: Float = 0.0,
    mod_backup: i64 = 0,
};

fn mltNoPathsError() noreturn {
    fs.writeStderr("No light carrying paths found during bootstrap sampling! " ++
        "Are you trying to render a black image?\n");
    std.process.exit(1);
}

// Decide whether bootstrap found a path before normalizing and rounding to Float.
fn mltBootstrapSum(weights: []const Float) f64 {
    var sum: f64 = 0;
    for (weights) |weight| sum += @floatCast(weight);
    return sum;
}

fn mltSizeError() noreturn {
    fs.writeStderr("MLT table or sample index exceeds the available size\n");
    std.process.exit(1);
}

/// v4 util/math.h ErfInv (https://stackoverflow.com/a/49743348). Bound
/// the argument of log, not the sampled quantile: u=0 is a valid draw.
inline fn mltErfInv(a: Float) Float {
    if (types.float_as_double) {
        return math.erfinv(a);
    } else {
        const t = math.cfLog(types.fmax(math.cfFma(a, -a, 1.0), types.float_min));
        var p: Float = undefined;
        if (t < -6.125) {
            p = 3.03697567e-10;
            p = math.cfFma(p, t, 2.93243101e-8);
            p = math.cfFma(p, t, 1.22150334e-6);
            p = math.cfFma(p, t, 2.84108955e-5);
            p = math.cfFma(p, t, 3.93552968e-4);
            p = math.cfFma(p, t, 3.02698812e-3);
            p = math.cfFma(p, t, 4.83185798e-3);
            p = math.cfFma(p, t, -2.64646143e-1);
            p = math.cfFma(p, t, 8.40016484e-1);
        } else {
            p = 5.43877832e-9;
            p = math.cfFma(p, t, 1.43286059e-7);
            p = math.cfFma(p, t, 1.22775396e-6);
            p = math.cfFma(p, t, 1.12962631e-7);
            p = math.cfFma(p, t, -5.61531961e-5);
            p = math.cfFma(p, t, -1.47697705e-4);
            p = math.cfFma(p, t, 2.31468701e-3);
            p = math.cfFma(p, t, 1.15392562e-2);
            p = math.cfFma(p, t, -2.32015476e-1);
            p = math.cfFma(p, t, 8.86226892e-1);
        }
        return a * p;
    }
}

inline fn mltSmallStepMutate(rng: *PbrtRNG, v_in: Float, eff_sigma: Float) Float {
    const u_draw = rng.nextFloat();
    const z = 2.0 * u_draw - 1.0;
    const delta = types.sqrt2 * eff_sigma * mltErfInv(z);
    var v = v_in + delta;
    v -= math.cfFloor(v);
    if (!math.cfIsfinite(v)) v = v_in;
    return types.fclamp(v, 0.0, types.one_minus_eps);
}

pub const MltSampler = struct {
    allocator: std.mem.Allocator,
    rng: PbrtRNG,
    sigma: Float,
    large_step_prob: Float,
    stream_count: i32,
    samples: []MltPrimarySample = &.{},
    sample_len: usize = 0,
    current_iter: i64 = 0,
    large_step: bool = true,
    last_large_step_iter: i64 = 0,
    stream_idx: i32 = 0,
    sample_idx: i32 = 0,
    mutations_per_pixel: i32 = 1,

    pub fn init(
        allocator: std.mem.Allocator,
        mutations_per_pixel: i32,
        rng_seq_idx: u64,
        seed: i32,
        sigma: Float,
        large_step_prob: Float,
        stream_count: i32,
    ) MltSampler {
        const seed_u64: u64 = @bitCast(@as(i64, seed));
        const seq = vm.mixBits(rng_seq_idx) ^ vm.mixBits(seed_u64);
        return .{
            .allocator = allocator,
            .rng = PbrtRNG.init(seq, vm.mixBits(seq)),
            .sigma = sigma,
            .large_step_prob = large_step_prob,
            .stream_count = stream_count,
            .mutations_per_pixel = mutations_per_pixel,
        };
    }

    pub fn deinit(self: *MltSampler) void {
        if (self.samples.len > 0) {
            self.allocator.free(self.samples);
            self.samples = &.{};
        }
        self.sample_len = 0;
    }

    pub fn startIteration(self: *MltSampler) void {
        self.current_iter += 1;
        self.large_step = (self.rng.nextFloat() < self.large_step_prob);
    }

    pub fn accept(self: *MltSampler) void {
        if (self.large_step) {
            self.last_large_step_iter = self.current_iter;
        }
    }

    pub fn reject(self: *MltSampler) void {
        for (self.samples[0..self.sample_len]) |*xi| {
            if (xi.last_mod_iter == self.current_iter) {
                xi.value = xi.value_backup;
                xi.last_mod_iter = xi.mod_backup;
            }
        }
        self.current_iter -= 1;
    }

    pub fn startStream(self: *MltSampler, stream_idx: i32) void {
        self.stream_idx = stream_idx;
        self.sample_idx = 0;
    }

    fn ensureReady(self: *MltSampler, index: usize) void {
        if (index >= self.samples.len) {
            var cap: i64 = if (self.samples.len > 0) 2 * @as(i64, @intCast(self.samples.len)) else 64;
            while (cap <= @as(i64, @intCast(index))) cap *= 2;
            const ncap: usize = @intCast(@min(cap, @as(i64, std.math.maxInt(i32))));
            const old_len = self.samples.len;
            const nx = self.allocator.realloc(self.samples, ncap) catch mltSizeError();
            @memset(nx[old_len..ncap], .{});
            self.samples = nx;
        }
        if (index >= self.sample_len) {
            self.sample_len = index + 1;
        }

        const xi = &self.samples[index];
        if (xi.last_mod_iter < self.last_large_step_iter) {
            xi.value = self.rng.nextFloat();
            xi.last_mod_iter = self.last_large_step_iter;
        }

        // Back up before the entire proposal. A lazily revisited dimension uses
        // one Gaussian for all skipped steps, and rejection restores its timestamp.
        xi.value_backup = xi.value;
        xi.mod_backup = xi.last_mod_iter;
        if (self.large_step) {
            xi.value = self.rng.nextFloat();
        } else {
            const n_small = self.current_iter - xi.last_mod_iter;
            const eff_sigma = self.sigma * math.cfSqrt(@as(Float, @floatFromInt(n_small)));
            xi.value = mltSmallStepMutate(&self.rng, xi.value, eff_sigma);
        }
        xi.last_mod_iter = self.current_iter;
    }

    pub fn get1D(self: *MltSampler) Float {
        const index: i64 = @as(i64, self.stream_idx) + @as(i64, self.stream_count) * @as(i64, self.sample_idx);
        if (index < 0 or index >= std.math.maxInt(i32)) mltSizeError();
        self.sample_idx += 1;
        const idx: usize = @intCast(index);
        self.ensureReady(idx);
        return self.samples[idx].value;
    }

    pub fn get2D(self: *MltSampler) Vec2 {
        const s0 = self.get1D();
        const s1 = self.get1D();
        return Vec2.init(s0, s1);
    }
};

fn mltSampGet1DCb(raw: *anyopaque) Float {
    const ms: *MltSampler = @ptrCast(@alignCast(raw));
    return ms.get1D();
}

fn mltSampGet2DCb(raw: *anyopaque) Vec2 {
    const ms: *MltSampler = @ptrCast(@alignCast(raw));
    return ms.get2D();
}

inline fn mltScalarC(L: SampledSpectrum, swl: *const SampledWavelengths) Float {
    if (!specValidNonzero(L)) return 0.0;
    const y = spec.swlToY(L, swl);
    return if (math.cfIsfinite(y) and y > 0.0) y else 0.0;
}

fn mltRaster(sample_bounds: Bounds2, uv: Vec2) Vec2 {
    return sample_bounds.lerp(uv);
}

fn mltEvalL(
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    ms: *MltSampler,
    depth: i32,
    crop_splat_scale: Float,
    regularize: bool,
    disable_wavelength_jitter: bool,
    cam_verts: []BdptVertex,
    light_verts: []BdptVertex,
    out_p_raster: *Vec2,
    out_swl: *SampledWavelengths,
    ray_count: ?*i64,
) SampledSpectrum {
    if (scene.lights.len == 0) return spec.specZero();

    ms.startStream(mlt_stream_camera);

    var s: i32 = undefined;
    var t: i32 = undefined;
    var n_strategies: i32 = undefined;
    if (depth == 0) {
        n_strategies = 1;
        s = 0;
        t = 2;
    } else {
        n_strategies = depth + 2;
        s = std.math.clamp(
            @as(i32, @intFromFloat(ms.get1D() * @as(Float, @floatFromInt(n_strategies)))),
            0,
            n_strategies - 1,
        );
        t = n_strategies - s;
    }

    const u_lam: Float = if (disable_wavelength_jitter) 0.5 else ms.get1D();
    out_swl.* = scene.film.sampleWavelengths(u_lam);

    const sample_bounds = scene.film.sampleBounds();
    const uv = ms.get2D();
    out_p_raster.* = mltRaster(sample_bounds, uv);

    const t_samp = ms.get1D();
    const lens_samp = ms.get2D();
    const cs = fc.CameraSample{
        .p_film = out_p_raster.*,
        .time = t_samp,
        .p_lens = lens_samp,
        .filter_weight = 1.0,
    };

    const gsamp = BdptGenericSampler{
        .ctx = @ptrCast(ms),
        .get_1d_fn = mltSampGet1DCb,
        .get_2d_fn = mltSampGet2DCb,
        .spp = ms.mutations_per_pixel,
    };

    var cam_w: Float = 1;
    if (t == 1) {
        cam_verts[0] = cameraEndpoint(&scene.camera, cs.time);
    } else {
        var rd = RayDiff{};
        var pdf_dir: Float = 0;
        cam_w = scene.camera.generateRayDifferentialPdf(cs, out_swl, &rd, &pdf_dir);
        if (!(cam_w > 0)) return spec.specZero();
        if (rd.has_diffs) {
            const scale = types.fmax(0.125, 1.0 / math.cfSqrt(@as(Float, @floatFromInt(ms.mutations_per_pixel))));
            rd.scaleDifferentials(scale);
        }
        if (generateCameraSubpath(scene, rd, out_swl, &gsamp, t, pdf_dir, cam_verts, regularize, ray_count) != t)
            return spec.specZero();
    }

    ms.startStream(mlt_stream_light);
    const n_light = generateLightSubpath(scene, power_ls, out_swl, &gsamp, s, cam_verts[0].time, light_verts, regularize, ray_count);
    if (s > 1 and n_light != s) return spec.specZero();

    ms.startStream(mlt_stream_connection);
    var p_raster_new = Vec2.init(0.0, 0.0);
    var has_p_new = false;
    const L = connectBdpt(
        scene,
        power_ls,
        out_swl,
        light_verts,
        cam_verts,
        s,
        t,
        &gsamp,
        crop_splat_scale,
        &p_raster_new,
        &has_p_new,
        null,
        ray_count,
    ) * spec.specSplat(@floatFromInt(n_strategies)) * spec.specSplat(cam_w);
    if (has_p_new) {
        out_p_raster.* = p_raster_new;
    }
    return if (specValidNonzero(L)) L else spec.specZero();
}

inline fn mltSplatWeighted(
    film: *fc.Film,
    L: SampledSpectrum,
    w: Float,
    c: Float,
    p: Vec2,
    swl: *const SampledWavelengths,
) void {
    if (w > 0.0 and c > 0.0 and specValidNonzero(L)) {
        const Lw = (L * spec.specSplat(w)) / spec.specSplat(c);
        if (specValidNonzero(Lw)) {
            film.addSplat(p, Lw, swl);
        }
    }
}

const MltBootCtx = struct {
    scene: *const sc.Scene,
    power_ls: *const lights.LightSampler,
    weights: []Float,
    max_depth: i32,
    mutations_per_pixel: i32,
    seed: i32,
    sigma: Float,
    large_step_prob: Float,
    crop_splat_scale: Float,
    regularize: bool,
    disable_wavelength_jitter: bool,
    total_rays: std.atomic.Value(i64) = .init(0),
};

fn mltBootWorker(ctx: *MltBootCtx, start: usize, end: usize) void {
    const alloc = ctx.scene.allocator;
    const max_depth = ctx.max_depth;
    const n_depths: i64 = @as(i64, max_depth) + 1;
    const max_v: usize = @intCast(max_depth + 2);

    var stack_cam: [64]BdptVertex = undefined;
    var stack_light: [64]BdptVertex = undefined;
    const heap_cam: ?[]BdptVertex = if (max_v > 64) alloc.alloc(BdptVertex, max_v) catch mltSizeError() else null;
    defer if (heap_cam) |hc| alloc.free(hc);
    const heap_light: ?[]BdptVertex = if (max_v > 64) alloc.alloc(BdptVertex, max_v) catch mltSizeError() else null;
    defer if (heap_light) |hl| alloc.free(hl);

    const cam_verts: []BdptVertex = if (heap_cam) |hc| hc else stack_cam[0..max_v];
    const light_verts: []BdptVertex = if (heap_light) |hl| hl else stack_light[0..max_v];

    var local_rays: i64 = 0;
    var idx = start;
    while (idx < end) : (idx += 1) {
        var depth: i32 = 0;
        while (depth <= max_depth) : (depth += 1) {
            const ridx: usize = @intCast(@as(i64, @intCast(idx)) * n_depths + @as(i64, depth));
            var ms = MltSampler.init(
                alloc,
                ctx.mutations_per_pixel,
                @intCast(ridx),
                ctx.seed,
                ctx.sigma,
                ctx.large_step_prob,
                mlt_num_streams,
            );
            defer ms.deinit();

            var p_raster = Vec2.init(0.0, 0.0);
            var swl = SampledWavelengths{};
            const L = mltEvalL(
                ctx.scene,
                ctx.power_ls,
                &ms,
                depth,
                ctx.crop_splat_scale,
                ctx.regularize,
                ctx.disable_wavelength_jitter,
                cam_verts,
                light_verts,
                &p_raster,
                &swl,
                &local_rays,
            );
            ctx.weights[ridx] = mltScalarC(L, &swl);
        }
    }

    _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
}

const MltChainCtx = struct {
    scene: *sc.Scene,
    power_ls: *const lights.LightSampler,
    boot_table: *const sampling.AliasTable,
    max_depth: i32,
    mutations_per_pixel: i32,
    seed: i32,
    n_chains: i64,
    n_total_mutations: i64,
    sigma: Float,
    large_step_prob: Float,
    crop_splat_scale: Float,
    regularize: bool,
    disable_wavelength_jitter: bool,
    total_rays: std.atomic.Value(i64) = .init(0),
    samples_completed: std.atomic.Value(i64) = .init(0),
};

const MutationBudget = struct { total: i64, density: Float };

fn mutationBudget(area: Float, mutations_per_pixel: i32) ?MutationBudget {
    // Round once, then normalize by the number of mutations actually performed.
    const budget = @ceil(@as(f64, area) * @as(f64, @floatFromInt(mutations_per_pixel)));
    if (!(budget > 0 and budget < 0x1p63)) return null;
    return .{ .total = @intFromFloat(budget), .density = @floatCast(budget / area) };
}

fn chainMutations(total: i64, chains: i64, i: i64) i64 {
    // chains fits in i32, but multiplying the chain index by total may overflow.
    const remainder = @rem(total, chains);
    return @divTrunc(total, chains) + @divTrunc((i + 1) * remainder, chains) - @divTrunc(i * remainder, chains);
}

fn mltChainWorker(ctx: *MltChainCtx, start: usize, end: usize) void {
    const alloc = ctx.scene.allocator;
    const max_depth = ctx.max_depth;
    const n_depths: i32 = max_depth + 1;
    const max_v: usize = @intCast(max_depth + 2);

    var stack_cam: [64]BdptVertex = undefined;
    var stack_light: [64]BdptVertex = undefined;
    const heap_cam: ?[]BdptVertex = if (max_v > 64) alloc.alloc(BdptVertex, max_v) catch mltSizeError() else null;
    defer if (heap_cam) |hc| alloc.free(hc);
    const heap_light: ?[]BdptVertex = if (max_v > 64) alloc.alloc(BdptVertex, max_v) catch mltSizeError() else null;
    defer if (heap_light) |hl| alloc.free(hl);

    const cam_verts: []BdptVertex = if (heap_cam) |hc| hc else stack_cam[0..max_v];
    const light_verts: []BdptVertex = if (heap_light) |hl| hl else stack_light[0..max_v];

    var local_rays: i64 = 0;
    var local_muts: i64 = 0;

    var ci_u = start;
    while (ci_u < end) : (ci_u += 1) {
        const ci: i64 = @intCast(ci_u);
        const n_chain_mut = chainMutations(ctx.n_total_mutations, ctx.n_chains, ci);
        if (n_chain_mut <= 0) continue;

        // Only the primary sampler depends on the scene seed.
        var chain_rng = PbrtRNG.init(@intCast(ci), vm.mixBits(@intCast(ci)));
        const boot_idx: i32 = @intCast(ctx.boot_table.sample(chain_rng.nextFloat(), null, null));
        const depth = @rem(boot_idx, n_depths);

        var ms = MltSampler.init(
            alloc,
            ctx.mutations_per_pixel,
            @intCast(boot_idx),
            ctx.seed,
            ctx.sigma,
            ctx.large_step_prob,
            mlt_num_streams,
        );
        defer ms.deinit();

        var p_cur = Vec2.init(0.0, 0.0);
        var swl_cur = SampledWavelengths{};
        var L_cur = mltEvalL(
            ctx.scene,
            ctx.power_ls,
            &ms,
            depth,
            ctx.crop_splat_scale,
            ctx.regularize,
            ctx.disable_wavelength_jitter,
            cam_verts,
            light_verts,
            &p_cur,
            &swl_cur,
            &local_rays,
        );
        var c_cur = mltScalarC(L_cur, &swl_cur);

        // Keep the primary stream at the end of the bootstrap evaluation.
        var j: i64 = 0;
        while (j < n_chain_mut) : (j += 1) {
            ms.startIteration();

            var p_prop = Vec2.init(0.0, 0.0);
            var swl_prop = SampledWavelengths{};
            const L_prop = mltEvalL(
                ctx.scene,
                ctx.power_ls,
                &ms,
                depth,
                ctx.crop_splat_scale,
                ctx.regularize,
                ctx.disable_wavelength_jitter,
                cam_verts,
                light_verts,
                &p_prop,
                &swl_prop,
                &local_rays,
            );
            const c_prop = mltScalarC(L_prop, &swl_prop);

            const accept: Float = if (c_cur > 0.0)
                types.fmin(1.0, c_prop / c_cur)
            else if (c_prop > 0.0)
                1.0
            else
                0.0;

            // v4 applies the sensor and its per-splat clamp to each state
            // separately. Combining repeated states before this is nonlinear.
            mltSplatWeighted(ctx.scene.film, L_prop, accept, c_prop, p_prop, &swl_prop);
            mltSplatWeighted(ctx.scene.film, L_cur, 1.0 - accept, c_cur, p_cur, &swl_cur);

            if (chain_rng.nextFloat() < accept) {
                p_cur = p_prop;
                L_cur = L_prop;
                swl_cur = swl_prop;
                c_cur = c_prop;
                ms.accept();
            } else {
                ms.reject();
            }
            local_muts += 1;
        }
    }

    _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
    _ = ctx.samples_completed.fetchAdd(local_muts, .monotonic);
}

pub fn integrateMlt(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    const t0 = thread.monotonicSeconds();
    if (out_stats) |st| st.* = .{};
    if (!scene.has_film) return;

    ensureWorkerPool(opts);

    if (scene.lights.len == 0) mltNoPathsError();

    const alloc = scene.allocator;
    const max_depth: i32 = if (opts.max_depth_override >= 0)
        opts.max_depth_override
    else if (scene.integrator.max_depth >= 0)
        scene.integrator.max_depth
    else
        5;
    if (max_depth > std.math.maxInt(i32) - 3) mltSizeError();
    const n_depths: i32 = max_depth + 1;

    const mut_pp = scene.mltMutations(opts);

    const n_bootstrap: i32 = if (scene.integrator.mlt_bootstrap > 0)
        scene.integrator.mlt_bootstrap
    else
        100000;
    // A bootstrap trial evaluates every depth. Never truncate the trial count.
    if (@as(i64, n_bootstrap) * @as(i64, n_depths) > std.math.maxInt(i32)) mltSizeError();

    const n_chains: i32 = if (scene.integrator.mlt_chains > 0) scene.integrator.mlt_chains else 1000;
    const sigma: Float = if (scene.integrator.mlt_sigma > 0.0) scene.integrator.mlt_sigma else @as(f32, 0.01);
    const large_p: Float = if (scene.integrator.mlt_large_step_prob >= 0.0 and
        scene.integrator.mlt_large_step_prob <= 1.0)
        scene.integrator.mlt_large_step_prob
    else
        @as(f32, 0.3);
    const seed: i32 = scene.renderSeed(opts);
    const regularize = scene.integrator.regularize or scene.integrator.bdpt_regularize;
    const disable_wl = opts.disable_wavelength_jitter or scene.disable_wavelength_jitter;

    const sample_area = scene.film.sampleBounds().area();
    const budget = mutationBudget(sample_area, mut_pp) orelse {
        fs.writeStderr("MLT mutation count is outside the supported range.\n");
        std.process.exit(1);
    };
    const crop_splat_scale = cameraSplatScale(scene.film, sample_area);

    var power_ls = lights.LightSampler.init(alloc, .power, scene.lights) catch mltSizeError();
    defer power_ls.deinit(alloc);

    const n_boot_total: usize = @intCast(@as(i64, n_bootstrap) * @as(i64, n_depths));
    const boot_weights = alloc.alloc(Float, n_boot_total) catch mltSizeError();
    defer alloc.free(boot_weights);
    @memset(boot_weights, 0.0);

    var bctx = MltBootCtx{
        .scene = scene,
        .power_ls = &power_ls,
        .weights = boot_weights,
        .max_depth = max_depth,
        .mutations_per_pixel = mut_pp,
        .seed = seed,
        .sigma = sigma,
        .large_step_prob = large_p,
        .crop_splat_scale = crop_splat_scale,
        .regularize = regularize,
        .disable_wavelength_jitter = disable_wl,
    };

    thread.parallelFor(@intCast(n_bootstrap), 64, &bctx, mltBootWorker);

    const w_sum = mltBootstrapSum(boot_weights);
    if (w_sum == 0) mltNoPathsError();

    // v4 forms this ratio in Float before multiplying the double sum.
    const ratio_f: Float = @as(Float, @floatFromInt(n_depths)) / @as(Float, @floatFromInt(n_boot_total));
    const b: Float = @floatCast(@as(f64, @floatCast(ratio_f)) * w_sum);

    var total_rays = bctx.total_rays.load(.monotonic);
    var total_muts: i64 = 0;

    if (w_sum > 0.0 and math.cfIsfinite(b) and b > 0.0) {
        var boot_table = sampling.AliasTable.init(alloc, boot_weights) catch mltSizeError();
        defer boot_table.deinit(alloc);

        var cctx = MltChainCtx{
            .scene = scene,
            .power_ls = &power_ls,
            .boot_table = &boot_table,
            .max_depth = max_depth,
            .mutations_per_pixel = mut_pp,
            .seed = seed,
            .n_chains = @intCast(n_chains),
            .n_total_mutations = budget.total,
            .sigma = sigma,
            .large_step_prob = large_p,
            .crop_splat_scale = crop_splat_scale,
            .regularize = regularize,
            .disable_wavelength_jitter = disable_wl,
        };

        thread.parallelFor(@intCast(n_chains), 1, &cctx, mltChainWorker);

        total_rays += cctx.total_rays.load(.monotonic);
        total_muts = cctx.samples_completed.load(.monotonic);
    }

    if (out_stats) |st| {
        st.render_time_sec = thread.monotonicSeconds() - t0;
        st.total_rays = total_rays;
        st.samples_completed = total_muts;
        st.splat_scale = if (w_sum > 0.0) (b / budget.density) else 0.0;
    }
}

// ============================================================================
// 9. Unit Tests (FP32 & FP64, Zero-Leak via std.testing.allocator)
// ============================================================================

const test_cornell_box_base =
    \\LookAt 0 1 -3.5  0 1 0  0 1 0
    \\Camera "perspective" "float fov" [ 45 ]
    \\Film "rgb" "integer xresolution" [ 16 ] "integer yresolution" [ 16 ] "bool savefp16" false
    \\Sampler "independent" "integer pixelsamples" [ 8 ]
    \\{INTEGRATOR}
    \\WorldBegin
    \\AttributeBegin
    \\    AreaLightSource "diffuse" "rgb L" [ 18 16 14 ] "bool twosided" true
    \\    Shape "trianglemesh"
    \\        "point3 P" [ -0.5 1.98 -0.5  0.5 1.98 -0.5  0.5 1.98 0.5  -0.5 1.98 0.5 ]
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\AttributeEnd
    \\Material "diffuse" "rgb reflectance" [ 0.72 0.72 0.72 ]
    \\Shape "trianglemesh"
    \\    "point3 P" [ -1 0 -1  1 0 -1  1 0 1  -1 0 1  -1 2 -1  1 2 -1  1 2 1  -1 2 1 ]
    \\    "integer indices" [ 0 2 1  0 3 2  4 5 6  4 6 7  3 7 6  3 6 2 ]
    \\Material "diffuse" "rgb reflectance" [ 0.65 0.08 0.08 ]
    \\Shape "trianglemesh"
    \\    "point3 P" [ -1 0 -1  -1 0 1  -1 2 1  -1 2 -1 ]
    \\    "integer indices" [ 0 1 2  0 2 3 ]
    \\Material "diffuse" "rgb reflectance" [ 0.12 0.55 0.14 ]
    \\Shape "trianglemesh"
    \\    "point3 P" [ 1 0 -1  1 0 1  1 2 1  1 2 -1 ]
    \\    "integer indices" [ 0 2 1  0 3 2 ]
;

fn makeSceneSrc(alloc: std.mem.Allocator, integrator_line: []const u8) ![]u8 {
    return std.mem.replaceOwned(u8, alloc, test_cornell_box_base, "{INTEGRATOR}", integrator_line);
}

fn checkFilmFiniteAndMean(film: *const fc.Film, splat_scale: Float) !f64 {
    var sum: f64 = 0.0;
    var count: usize = 0;
    const pb = film.pixel_bounds;
    var py = pb.pmin.y;
    while (py < pb.pmax.y) : (py += 1) {
        var px = pb.pmin.x;
        while (px < pb.pmax.x) : (px += 1) {
            const rgb = film.getPixelRgb(Point2i.init(px, py), splat_scale);
            try std.testing.expect(math.cfIsfinite(rgb.x));
            try std.testing.expect(math.cfIsfinite(rgb.y));
            try std.testing.expect(math.cfIsfinite(rgb.z));
            try std.testing.expect(!math.cfIsnan(rgb.x) and !math.cfIsnan(rgb.y) and !math.cfIsnan(rgb.z));
            sum += @as(f64, @floatCast(rgb.x)) + @as(f64, @floatCast(rgb.y)) + @as(f64, @floatCast(rgb.z));
            count += 3;
        }
    }
    return if (count > 0) sum / @as(f64, @floatFromInt(count)) else 0.0;
}

test "BDPT releases earlier strategy films if a later allocation fails" {
    const t = std.testing;
    const box = fc.Filter.initBox(Vec2.init(0.5, 0.5));
    const cfg = fc.FilmConfig.default(2, 1);
    var source = try fc.Film.init(t.allocator, &cfg, &box);
    defer source.deinit(t.allocator);
    const Check = struct {
        fn create(alloc: std.mem.Allocator, film: *const fc.Film) !void {
            var strategy = BdptStrategy{};
            const films = try initStrategyFilms(alloc, film, 1, &strategy);
            defer deinitStrategyFilms(alloc, films);
            try std.testing.expectEqual(@as(u32, 2), strategy.s);
            try std.testing.expectEqual(@as(u32, 1), strategy.t);
            var count: usize = 0;
            for (films) |slot| {
                if (slot) |wf| {
                    try std.testing.expectEqual(2, wf.rgb_pixels.len);
                    count += 1;
                }
            }
            try std.testing.expectEqual(4, count);
        }
    };
    try t.checkAllAllocationFailures(t.allocator, Check.create, .{&source});
}

test "bdpt film names use zero-padded strategy indices without signs" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("bdpt_d00_s00_t02.exr", bdptFilmName(&buf, 0, 0, 2));
    try std.testing.expectEqualStrings("bdpt_d01_s02_t01.exr", bdptFilmName(&buf, 1, 2, 1));
    try std.testing.expectEqualStrings("bdpt_d05_s01_t06.exr", bdptFilmName(&buf, 5, 1, 6));
}

test "bdpt cornell box renders finite positive radiance with zero leaks" {
    const alloc = std.testing.allocator;
    const src = try makeSceneSrc(alloc, "Integrator \"bdpt\" \"integer maxdepth\" [ 4 ] \"bool regularize\" true");
    defer alloc.free(src);

    var opts = sc.SceneOverrides.default();
    opts.n_threads = 2;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(alloc, src, "cornell_bdpt.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    try integrateBdpt(&scene, &opts, &stats);

    try std.testing.expect(stats.total_rays > 0);
    try std.testing.expectEqual(@as(i64, 16 * 16 * 8), stats.samples_completed);
    try std.testing.expectApproxEqRel(@as(Float, 1.0 / 8.0), stats.splat_scale, 1e-6);

    const mean = try checkFilmFiniteAndMean(scene.film, stats.splat_scale);
    try std.testing.expect(mean > 0.05 and mean < 50.0);
}

// Compare the ratios against independently normalized path densities. The path
// is E-X-C or E-X-Y-C, where X receives light from the environment.
fn checkPortalMis(sources: []lights.Light, wi: Vec3, two: bool, transmit: bool) !void {
    var indices = [_]i32{ 0, 1 };
    var scene = sc.Scene{ .lights = sources, .infinite_lights = indices[0..sources.len] };
    var sampler = try lights.LightSampler.init(std.testing.allocator, if (transmit) .power else .uniform, sources);
    defer sampler.deinit(std.testing.allocator);
    const z = Vec3.init(0, 0, 1);
    const wo = if (transmit) z.neg() else z;
    const err = if (transmit) Vec3.init(0, 0, 0.5) else Vec3.zero();
    var ctx = lights.LightSampleContext.surface(Vec3.zero(), err, z, z, 0);
    ctx.offset(z);
    var d: Float = 0;
    var e: Float = 0;
    for (sources, 0..) |*l, i| {
        const pmf = sampler.pmfNoCtx(@intCast(i));
        d += l.pdfLi(ctx, wi, false) * pmf;
        e += l.infiniteOriginPdf(ctx.p, wi) * pmf;
    }
    const radius = lightSceneRadius(&sources[0]);
    const b = wi.z * types.inv_pi;
    const h = wi.z / (types.pi * (radius * radius));
    const yy: Float = if (two) types.inv_pi else 1;
    const k: Float = if (two) 0.25 else 1;
    const p = [_]Float{ b * yy, d * yy, e * h, if (two) e * h * types.inv_pi / k else 0 };
    const total = p[0] + p[1] + p[2] + p[3];
    const camera = BdptVertex{ .kind = .camera, .p = wo.scale(if (two) 0.5 else 1) };
    const lambert = bxdf.BxDF.initDiffuse(spec.specSplat(1));
    const trans = bxdf.BxDF.initDiffuseTransmission(spec.specZero(), spec.specSplat(1), 1);
    const x = BdptVertex{
        .kind = .surface,
        .ng = z,
        .ns = z,
        .wo = wo,
        .p_err = err,
        .pdf_fwd = yy,
        .pdf_rev = yy,
        .bsdf = BSDF.init(vm.Frame.identity(), if (transmit) trans else lambert),
    };
    const y = BdptVertex{
        .kind = .surface,
        .p = wo,
        .ng = wo.neg(),
        .ns = wo.neg(),
        .pdf_fwd = 1,
        .pdf_rev = types.inv_pi,
        .bsdf = BSDF.init(vm.frameFromShading(Vec3.init(1, 0, 0), wo.neg()), lambert),
    };
    var env = BdptVertex{
        .kind = .light,
        .is_infinite_light = true,
        .p = wi,
        .light_idx = @intCast(sources.len - 1),
        .pdf_fwd = e,
        .pdf_rev = b,
    };
    var cam = [_]BdptVertex{ camera, if (two) y else x, x, env };
    const n: usize = if (two) 4 else 3;
    cam[n - 1] = env;
    cam[n - 1].light_idx = -1;
    cam[n - 1].ng = wi.neg();
    cam[n - 1].pdf_fwd = b;
    var light = [_]BdptVertex{ env, x, y };
    light[1].pdf_fwd = h;
    light[1].wo = wi;
    light[2].pdf_fwd = types.inv_pi;
    var direct = DirectSample{ .ctx = ctx, .wi = wi, .pdf = sources[sources.len - 1].pdfLi(ctx, wi, false) };
    for (0..n) |s| {
        var sampled = if (s == 1) env else camera;
        const actual = misWeight(&scene, &sampler, &light, &cam, &sampled, direct, if (two) 0.25 else 1, @intCast(s), @intCast(n - s), k);
        // Products of path densities and the ratio recurrence round separately.
        try std.testing.expectApproxEqAbs(p[s] / total, actual, vm.gamma(16) * (p[s] / total));
    }
    if (sources.len == 2) {
        // A distinguishable sample PDF catches accidental reevaluation of
        // the selected sky. The other light must still evaluate its window.
        direct.pdf *= 2;
        const extra = direct.pdf / 2 * sampler.pmfNoCtx(env.light_idx) * yy;
        const expected = (p[1] + extra) / (total + extra);
        const actual = misWeight(&scene, &sampler, &light, &cam, &env, direct, 0, 1, @intCast(n - 1), k);
        try std.testing.expectApproxEqAbs(expected, actual, vm.gamma(16) * expected);
    }
    if (!two and sources.len == 2) {
        // Adding a portal to the list must leave delta and finite endpoints unchanged.
        const id = lights.Transform.identity();
        const one = lights.SpecParam.constant(1);
        const tri = lights.LightShape.triangle(Vec3.init(-1, -1, 1), Vec3.init(0, 1, 1), Vec3.init(1, -1, 1), null, null, 0, false);
        var controls = [_]lights.Light{ sources[0], undefined };
        scene.lights = &controls;
        direct.wi = z;
        for (0..2) |i| {
            controls[1] = if (i == 0)
                lights.Light.initDistant(id, one, 1)
            else
                try lights.Light.initDiffuseArea(std.testing.allocator, id, tri, one, null, false, null, 1, false, -1, false, -1);
            defer controls[1].deinit(std.testing.allocator);
            var endpoint = BdptVertex{ .kind = .light, .is_infinite_light = i == 0, .p = z, .light_idx = 1, .pdf_fwd = 1 };
            if (i == 1) {
                endpoint.ng = z.neg();
                endpoint.ns = z.neg();
            }
            scene.infinite_lights = &.{};
            const baseline = misWeight(&scene, &sampler, &light, &cam, &endpoint, direct, 0, 1, 2, 1);
            scene.infinite_lights = indices[0..1];
            const actual = misWeight(&scene, &sampler, &light, &cam, &endpoint, direct, 0, 1, 2, 1);
            try std.testing.expect(actual == baseline and baseline > 0 and baseline < 1);
        }
    }
}

test "bdpt camera endpoint checks area alpha after ray acceptance" {
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Translate 1.625 0.375 2
        \\AreaLightSource "diffuse" "rgb L" [4 4 4]
        \\Shape "disk" "float radius" 0.5 "float alpha" 0.5
    ;
    var opts = sc.SceneOverrides.default();
    opts.n_threads = 1;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(std.testing.allocator, src, "endpoint.pbrt", opts, &perr);
    defer scene.deinit();
    const swl = spec.sampleVisibleWavelengths(0.5);
    // Both ray hashes pass. Only the first position hash passes in FP32 and FP64.
    for ([_]Float{ 1.375, 1.6875 }, 0..) |x, i| {
        const ray = Ray.init(Vec3.init(x, 0.25, 3), Vec3.init(0, 0, -1), 0, -1);
        const hit = scene.intersect(ray, 2) orelse return error.TestUnexpectedResult;
        const si = hit.si;
        try std.testing.expectEqual(0, si.area_light_id);
        const prev = BdptVertex{ .kind = .surface, .p = ray.o };
        const v = vertexCreateSurface(&si, &.{}, ray.medium_id, spec.specSplat(1), 1, &prev);
        const unmasked = scene.lights[0].lArea(si.p, si.n, si.uv, si.wo, &swl, null, null);
        try std.testing.expect(unmasked[0] > 0);
        const le = vertexLe(&scene, &v, &prev, &swl);
        try std.testing.expectEqual(if (i == 0) unmasked else spec.specZero(), le);
    }
}

test "bdpt direct area connection uses the original receiver" {
    const alloc = std.testing.allocator;
    const id = lights.Transform.identity();
    const disk = lights.LightShape.disk(id, 0, 1, 0, 360, false);
    var light = try lights.Light.initDiffuseArea(alloc, id, disk, lights.SpecParam.constant(1), null, false, null, 1, false, -1, false, -1);
    defer light.deinit(alloc);
    // The surface interval straddles the disk. SampleLi sees its front.
    const n = Vec3.init(0, 0, 1);
    const p = Vec3.init(0, 0, -0x1p-10);
    var ctx = lights.LightSampleContext.surface(p, Vec3.init(0, 0, 0x1p-9), n, n, 0);
    ctx.offset(n);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const ls = light.sampleLi(ctx, Vec2.init(0.25, 0.5), &swl, false, null, null);
    try std.testing.expect(ctx.p.z > 0 and ls.valid and ls.pdf > 0 and ls.L[0] > 0);
    try std.testing.expect(areaBackface(&light, p, &ls));
    try std.testing.expect(!areaBackface(&light, ctx.p, &ls));
    try std.testing.expect(!areaBackface(&light, Vec3.zero(), &ls));
    light.diffuse_area.two_sided = true;
    try std.testing.expect(!areaBackface(&light, p, &ls));
    const point = lights.Light.initPoint(id, lights.SpecParam.constant(1), 1, -1);
    try std.testing.expect(!areaBackface(&point, p, &ls));
}

test "bdpt portal MIS uses the direct window only for s=1" {
    var texel = [_]f32{ 1, 1, 1 };
    const image = lights.Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &texel };
    const corners = [4]Vec3{
        Vec3.init(-2, -2, 2), Vec3.init(-2, 2, 2), Vec3.init(2, 2, 2), Vec3.init(2, -2, 2),
    };
    const alloc = std.testing.allocator;
    const id = lights.Transform.identity();
    var sources = [_]lights.Light{
        try lights.Light.initPortalImageInfinite(alloc, id, &image, null, 1, corners),
        lights.Light.initUniformInfinite(id, lights.SpecParam.constant(1), 1),
    };
    defer for (&sources) |*l| l.deinit(alloc);
    for (&sources) |*l| l.preprocess(vm.Bounds3.init(Vec3.init(-1, -1, 0), Vec3.init(1, 1, 0)));
    const axis = Vec3.init(0, 0, 1);
    const outside = Vec3.init(2, 0, 1).norm();
    try checkPortalMis(sources[1..], axis, false, false);
    try checkPortalMis(sources[0..1], axis, false, false);
    try checkPortalMis(sources[0..1], outside, false, false);
    try checkPortalMis(sources[0..1], axis, true, false);
    try checkPortalMis(&sources, outside, false, false);
    try checkPortalMis(&sources, axis, true, true);
}

test "bdpt portal gates the first real scattering event" {
    // Follow one axial light ray, stopping at its first real vertex. The
    // interface at z=2 is outside the z=1 window and inside the z=3 window.
    const Center = struct {
        fn one(ctx: *anyopaque) Float {
            const dimensions: *u32 = @ptrCast(@alignCast(ctx));
            dimensions.* += 1;
            return 0.5;
        }
        fn two(ctx: *anyopaque) Vec2 {
            const dimensions: *u32 = @ptrCast(@alignCast(ctx));
            dimensions.* += 2;
            return Vec2.init(0.5, 0.5);
        }
    };
    const scene_fmt =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\MakeNamedMedium "fog" "string type" "homogeneous" "rgb sigma_a" [0 0 0] "rgb sigma_s" [4 4 4]
        \\LightSource "infinite" "rgb L" [1 1 1] "point3 portal" [-1 -1 {0d}  -1 1 {0d}  1 1 {0d}  1 -1 {0d}]
        \\AttributeBegin
        \\{1s}
        \\Shape "disk" "float height" 2 "float radius" 4
        \\AttributeEnd
        \\Material "diffuse"
        \\Shape "disk" "float radius" 4
    ;
    const fog = "Material \"interface\" MediumInterface \"fog\" \"\"";
    const cases = [_]struct { top: []const u8, z: i32, vertices: i32, kind: BdptVertexKind }{
        .{ .top = "Material \"diffuse\"", .z = 1, .vertices = 1, .kind = .light },
        .{ .top = "Material \"interface\"", .z = 1, .vertices = 2, .kind = .surface },
        .{ .top = fog, .z = 1, .vertices = 1, .kind = .light },
        .{ .top = fog, .z = 3, .vertices = 2, .kind = .medium },
    };
    const alloc = std.testing.allocator;
    for (cases) |case| {
        const src = try std.fmt.allocPrint(alloc, scene_fmt, .{ case.z, case.top });
        defer alloc.free(src);
        var opts = sc.SceneOverrides.default();
        opts.n_threads = 1;
        var perr = sc.ParseError{};
        var scene = try sc.loadSceneString(alloc, src, "portal.pbrt", opts, &perr);
        defer scene.deinit();
        var sampler = try lights.LightSampler.init(alloc, .uniform, scene.lights);
        defer sampler.deinit(alloc);
        var swl = spec.sampleVisibleWavelengths(0.5);
        var dimensions: u32 = 0;
        const fixed = BdptGenericSampler{ .ctx = &dimensions, .get_1d_fn = Center.one, .get_2d_fn = Center.two, .spp = 1 };
        var path: [2]BdptVertex = undefined;
        const n = generateLightSubpath(&scene, &sampler, &swl, &fixed, 2, 0, &path, false, null);
        try std.testing.expectEqual(case.vertices, n);
        try std.testing.expectEqual(case.kind, path[@intCast(n - 1)].kind);
        if (n == 2) try std.testing.expect(path[1].p.z < @as(Float, @floatFromInt(case.z)));
        if (!std.mem.eql(u8, case.top, fog)) {
            // A rejected surface still samples the override before s=1.
            try std.testing.expectEqual(@as(u32, 5), dimensions);
            scene.force_diffuse = true;
            dimensions = 0;
            const forced = generateLightSubpath(&scene, &sampler, &swl, &fixed, 2, 0, &path, false, null);
            try std.testing.expectEqual(case.vertices, forced);
            try std.testing.expectEqual(@as(u32, 8), dimensions);
        }
    }
}

test "bdpt escaped endpoint ray(1) portal visibility" {
    const alloc = std.testing.allocator;
    // Matches tools/check_portal_bdpt.py camera_only(z):
    // Near portal at z = -0.5 is behind escaped ray(1) = (0, 0, -1) -> black.
    // Far portal at z = -2.0 is in front of escaped ray(1) -> visible (> 0).
    const near_scene_src =
        \\LookAt 0 0 0  0 0 -1  0 1 0
        \\Camera "perspective" "float fov" 50
        \\Sampler "independent" "integer pixelsamples" 4
        \\Integrator "bdpt" "integer maxdepth" 0
        \\Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 8
        \\WorldBegin
        \\LightSource "infinite" "rgb L" [ 1 1 1 ] "point3 portal" [ -1 -1 -0.5  1 -1 -0.5  1 1 -0.5  -1 1 -0.5 ]
        \\Translate 0 5 0
        \\Shape "sphere" "float radius" 0.25
    ;
    const far_scene_src =
        \\LookAt 0 0 0  0 0 -1  0 1 0
        \\Camera "perspective" "float fov" 50
        \\Sampler "independent" "integer pixelsamples" 4
        \\Integrator "bdpt" "integer maxdepth" 0
        \\Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 8
        \\WorldBegin
        \\LightSource "infinite" "rgb L" [ 1 1 1 ] "point3 portal" [ -1 -1 -2  1 -1 -2  1 1 -2  -1 1 -2 ]
        \\Translate 0 5 0
        \\Shape "sphere" "float radius" 0.25
    ;

    var opts = sc.SceneOverrides.default();
    opts.n_threads = 1;
    var perr = sc.ParseError{};

    {
        var scene_near = try sc.loadSceneString(alloc, near_scene_src, "portal_near.pbrt", opts, &perr);
        defer scene_near.deinit();
        var stats = common.RenderStats{};
        try integrateBdpt(&scene_near, &opts, &stats);
        const mean_near = try checkFilmFiniteAndMean(scene_near.film, stats.splat_scale);
        try std.testing.expectEqual(@as(f64, 0.0), mean_near);
    }
    {
        var scene_far = try sc.loadSceneString(alloc, far_scene_src, "portal_far.pbrt", opts, &perr);
        defer scene_far.deinit();
        var stats = common.RenderStats{};
        try integrateBdpt(&scene_far, &opts, &stats);
        const mean_far = try checkFilmFiniteAndMean(scene_far.film, stats.splat_scale);
        try std.testing.expect(mean_far > 0.0);
    }
}

test "bdpt participating medium renders finite positive radiance" {
    const alloc = std.testing.allocator;
    const med_src =
        \\LookAt 0 1 -3.5  0 1 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "rgb" "integer xresolution" [ 8 ] "integer yresolution" [ 8 ]
        \\Sampler "independent" "integer pixelsamples" [ 4 ]
        \\Integrator "bdpt" "integer maxdepth" [ 3 ]
        \\WorldBegin
        \\MakeNamedMedium "fog" "string type" "homogeneous" "rgb sigma_a" [ 0.02 0.02 0.02 ] "rgb sigma_s" [ 0.15 0.15 0.15 ] "float g" 0.2
        \\MediumInterface "fog" "fog"
        \\LightSource "point" "point3 from" [ 0 1.5 0 ] "rgb I" [ 4 4 4 ]
        \\Material "diffuse" "rgb reflectance" [ 0.6 0.6 0.6 ]
        \\Shape "trianglemesh"
        \\    "point3 P" [ -2 0 -2  2 0 -2  2 0 2  -2 0 2 ]
        \\    "integer indices" [ 0 2 1  0 3 2 ]
    ;

    var opts = sc.SceneOverrides.default();
    opts.n_threads = 1;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(alloc, med_src, "bdpt_med.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    try integrateBdpt(&scene, &opts, &stats);
    const mean = try checkFilmFiniteAndMean(scene.film, stats.splat_scale);
    try std.testing.expect(mean > 0.0);
}

test "lightpath cornell box splats finite positive radiance with zero leaks" {
    const alloc = std.testing.allocator;
    const src = try makeSceneSrc(alloc, "Integrator \"lightpath\" \"integer maxdepth\" [ 4 ]");
    defer alloc.free(src);

    var opts = sc.SceneOverrides.default();
    opts.n_threads = 2;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(alloc, src, "cornell_lightpath.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    integrateLightPath(&scene, &opts, &stats);

    try std.testing.expect(stats.total_rays > 0);
    try std.testing.expectEqual(@as(i64, 16 * 16 * 8), stats.samples_completed);
    try std.testing.expectApproxEqRel(@as(Float, 1.0 / 8.0), stats.splat_scale, 1e-6);

    const mean = try checkFilmFiniteAndMean(scene.film, stats.splat_scale);
    try std.testing.expect(mean > 0.05 and mean < 50.0);
}

test "MLT bootstrap uses the full double sum before normalizing" {
    try std.testing.expectEqual(@as(f64, 0), mltBootstrapSum(&.{ 0, -0.0, 0 }));
    try std.testing.expectEqual(@as(f64, 0x1p-100), mltBootstrapSum(&.{ 0, 0x1p-100, 0 }));
    try std.testing.expectEqual(@as(f64, 16777217), mltBootstrapSum(&.{ 0x1p24, 0, 1 }));
}

test "MLT raster uses separately rounded Lerp products" {
    const e: Float = if (Float == f32) 0x1p-14 else 0x1p-29;
    const u = 0.5 + e;
    const bounds = Bounds2{ .pmin = Vec2.init(-u, -u), .pmax = Vec2.init(1 - u, 1 - u) };
    const raster = mltRaster(bounds, Vec2.init(u, u));
    try std.testing.expect(raster.x == 0 and raster.y == 0);
}

test "MLT budget rounds continuous filter bounds once and splits across chains without overflow" {
    const t = std.testing;
    for ([_]Float{ 0.375, 1.875, 1.875 }, [_]i32{ 1, 1, 8 }, [_]i64{ 1, 2, 15 }) |area, mpp, total| {
        const budget = mutationBudget(area, mpp).?;
        try t.expectEqual(total, budget.total);
        try t.expectEqual(@as(Float, @floatFromInt(total)) / area, budget.density);
    }
    for ([_]Float{ 0, -1, std.math.inf(Float), std.math.nan(Float), 0x1p63 }) |area|
        try t.expect(mutationBudget(area, 1) == null);
    try t.expect(mutationBudget(1, 0) == null);
    for ([_]i64{ 2, 15, std.math.maxInt(i64) - 4095 }) |total| {
        for ([_]i64{ 1, 7, std.math.maxInt(i32) }) |chains| {
            for ([_]i64{ 0, @divTrunc(chains, 2), chains - 1 }) |i| {
                const expected = @divTrunc(@as(i128, i + 1) * total, chains) -
                    @divTrunc(@as(i128, i) * total, chains);
                try t.expectEqual(expected, chainMutations(total, chains, i));
            }
        }
    }
}

test "mlt sampler accept/reject restoration and cornell box render" {
    const alloc = std.testing.allocator;

    // 1. Verify MltSampler accept / reject restores primary sample vector exactly.
    {
        var ms = MltSampler.init(alloc, 16, 42, 7, 0.01, 0.3, mlt_num_streams);
        defer ms.deinit();
        ms.startStream(0);
        const init0 = ms.get1D();
        const init1 = ms.get1D();
        try std.testing.expect(init0 >= 0.0 and init0 < 1.0);
        try std.testing.expect(init1 >= 0.0 and init1 < 1.0);

        ms.startIteration();
        ms.startStream(0);
        _ = ms.get1D();
        _ = ms.get1D();
        ms.reject();
        try std.testing.expectEqual(@as(i64, 0), ms.current_iter);
        try std.testing.expectEqual(init0, ms.samples[0].value);
        try std.testing.expectEqual(init1, ms.samples[mlt_num_streams].value);

        ms.startIteration();
        ms.startStream(0);
        const accepted0 = ms.get1D();
        ms.accept();
        try std.testing.expectEqual(@as(i64, 1), ms.current_iter);
        try std.testing.expectEqual(accepted0, ms.samples[0].value);
    }

    // 2. Render Cornell box with MLT across multiple chains & threads.
    const src = try makeSceneSrc(
        alloc,
        "Integrator \"mlt\" \"integer maxdepth\" [ 4 ] \"integer bootstrapsamples\" [ 1000 ] \"integer chains\" [ 16 ] \"integer mutationsperpixel\" [ 16 ]",
    );
    defer alloc.free(src);

    var opts = sc.SceneOverrides.default();
    opts.n_threads = 2;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(alloc, src, "cornell_mlt.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    integrateMlt(&scene, &opts, &stats);

    try std.testing.expect(stats.total_rays > 0);
    try std.testing.expect(stats.samples_completed > 0);
    try std.testing.expect(stats.splat_scale > 0.0);

    const mean = try checkFilmFiniteAndMean(scene.film, stats.splat_scale);
    try std.testing.expect(mean > 0.05 and mean < 50.0);
}

test "bdpt isolates single scattering in a fog sphere" {
    const alloc = std.testing.allocator;
    const source =
        \\LookAt 0 0 -3 0 0 0 0 1 0
        \\Camera "perspective" "float fov" 90
        \\Film "rgb" "integer xresolution" 16 "integer yresolution" 16 "bool savefp16" false "string sensor" "cie1931"
        \\PixelFilter "box"
        \\Sampler "independent" "integer pixelsamples" 128
        \\Integrator "bdpt" "integer maxdepth" 1
        \\WorldBegin
        \\LightSource "point" "point3 from" [0 3 0] "spectrum I" [360 16 830 16]
        \\MakeNamedMedium "fog" "string type" "homogeneous" {s}
        \\MediumInterface "fog" ""
        \\Material "interface"
        \\Shape "sphere" "float radius" 1
    ;
    for ([_]bool{ false, true }) |scatter| {
        const coefficients = if (scatter)
            "\"spectrum sigma_a\" [360 .2 830 .2] \"spectrum sigma_s\" [360 .8 830 .8]"
        else
            "\"spectrum sigma_a\" [360 1 830 1] \"spectrum sigma_s\" [360 0 830 0]";
        const src = try std.fmt.allocPrint(alloc, source, .{coefficients});
        defer alloc.free(src);
        var opts = sc.SceneOverrides.default();
        opts.n_threads = 1;
        var perr = sc.ParseError{};
        var scene = try sc.loadSceneString(alloc, src, "bdpt_fog.pbrt", opts, &perr);
        defer scene.deinit();
        var stats = common.RenderStats{};
        try integrateBdpt(&scene, &opts, &stats);
        _ = try checkFilmFiniteAndMean(scene.film, stats.splat_scale);
        var center: f64 = 0;
        var upper: f64 = 0;
        var lower: f64 = 0;
        for (0..16) |y| {
            for (0..16) |x| {
                const rgb = scene.film.getPixelRgb(Point2i.init(@intCast(x), @intCast(y)), stats.splat_scale);
                if (!scatter or ((x == 0 or x == 15) and (y == 0 or y == 15)))
                    try std.testing.expect(rgb.x == 0 and rgb.y == 0 and rgb.z == 0);
                if (x >= 6 and x < 10 and y >= 6 and y < 10) center += rgb.y;
                if (x >= 5 and x < 11 and y >= 5 and y < 11) {
                    if (y < 8) upper += rgb.y else lower += rgb.y;
                }
            }
        }
        if (scatter) {
            try std.testing.expect(center > 0);
            // Attenuation raises the upper/lower ratio from about 1.6 to 3.8.
            try std.testing.expect(lower > 0 and upper > 2.2 * lower);
        }
    }
}

test "MLT growth and rejection restore interleaved camera, light and connection streams" {
    const t = std.testing;
    var ms = MltSampler.init(t.allocator, 16, 42, 7, 0.01, 1, mlt_num_streams);
    defer ms.deinit();

    // A single proposal spans both the 64- and 128-sample allocation boundaries.
    var initial: [132]Float = undefined;
    var reference = ms.rng;
    for (0..3) |stream| {
        ms.startStream(@intCast(stream));
        for (0..22) |i| {
            const pair = ms.get2D();
            initial[stream + 6 * i] = reference.nextFloat();
            initial[stream + 6 * i + 3] = reference.nextFloat();
            try t.expectEqual(initial[stream + 6 * i], pair.x);
            try t.expectEqual(initial[stream + 6 * i + 3], pair.y);
        }
    }
    try t.expectEqual(initial.len, ms.sample_len);
    for ([_]Float{ 1, 0 }) |probability| {
        ms.large_step_prob = probability;
        ms.startIteration();
        try t.expectEqual(probability == 1, ms.large_step);
        for ([_]i32{ mlt_stream_connection, mlt_stream_camera, mlt_stream_light }) |stream| {
            ms.startStream(stream);
            for (0..44) |i| {
                const value = ms.get1D();
                const index = @as(usize, @intCast(stream)) + 3 * i;
                try t.expect(value >= 0 and value < 1);
                try t.expectEqual(value, ms.samples[index].value);
                try t.expectEqual(initial[index], ms.samples[index].value_backup);
                try t.expectEqual(1, ms.samples[index].last_mod_iter);
            }
        }
        ms.reject();
        try t.expectEqual(0, ms.current_iter);
        try t.expectEqual(0, ms.last_large_step_iter);
        for (initial, ms.samples[0..initial.len]) |value, sample| {
            try t.expectEqual(value, sample.value);
            try t.expectEqual(0, sample.last_mod_iter);
        }
    }
}

test "MLT lazy dimensions reset once and combine skipped small steps before rollback" {
    const t = std.testing;
    var ms = MltSampler.init(t.allocator, 16, 3, 11, 1.0 / 64.0, 1, mlt_num_streams);
    defer ms.deinit();
    ms.startStream(mlt_stream_light);
    _ = ms.get1D();
    ms.startIteration();
    ms.startStream(mlt_stream_camera);
    _ = ms.get1D();
    ms.accept();
    ms.large_step_prob = 0;
    for (0..3) |_| {
        ms.startIteration();
        ms.startStream(mlt_stream_camera);
        _ = ms.get1D();
        ms.accept();
    }

    ms.startIteration();
    ms.startStream(mlt_stream_light);
    var reference = ms.rng;
    const reset_value = reference.nextFloat();
    const quantile = reference.nextFloat();
    const proposed = ms.get1D();
    try t.expectEqual(reference.state, ms.rng.state);
    // Four small steps have standard deviation 2*sigma. Invert the
    // wrapped displacement with the normal CDF, independent of ErfInv.
    const change = proposed - reset_value;
    const z = (change - @round(change)) / (2 * ms.sigma * types.sqrt2);
    try t.expectApproxEqAbs(quantile, (1 + math.cfErf(z)) * 0.5, if (Float == f32) 2e-6 else 1e-14);
    ms.reject();
    try t.expectEqual(4, ms.current_iter);
    try t.expectEqual(1, ms.last_large_step_iter);
    try t.expectEqual(1, ms.samples[mlt_stream_light].last_mod_iter);
    try t.expectEqual(reset_value, ms.samples[mlt_stream_light].value);
    try t.expectEqual(4, ms.samples[mlt_stream_camera].last_mod_iter);
}

test "MLT zero quantile wraps below one and nonfinite proposals preserve the previous value" {
    const t = std.testing;
    var rng = PbrtRNG{ .state = 0, .inc = 1 };
    var reference = rng;
    try t.expectEqual(@as(Float, 0), reference.nextFloat());
    // A negative displacement so small that 1 + delta rounds to 1.
    try t.expectEqual(types.one_minus_eps, mltSmallStepMutate(&rng, 0, 0x1p-70));
    try t.expectEqual(reference.state, rng.state);
    for ([_]Float{ std.math.inf(Float), std.math.nan(Float) }) |sigma| {
        try t.expectEqual(@as(Float, 0.375), mltSmallStepMutate(&rng, 0.375, sigma));
    }
}

test "bdpt normalizes both point to medium strategies and restores each subpath" {
    const t = std.testing;
    const pos = Vec3.init(0, 0, 2);
    var sources = [_]lights.Light{lights.Light.initPoint(lights.Transform.translate(pos), lights.SpecParam.constant(1), 1, -1)};
    defer sources[0].deinit(t.allocator);
    const scene = sc.Scene{ .lights = &sources };
    var sampler = try lights.LightSampler.init(t.allocator, .uniform, &sources);
    defer sampler.deinit(t.allocator);

    // A camera cannot hit a point emitter. Only the two strategies that
    // connect through the medium compete, with no surface cosine factors.
    const pe: Float = 1 / (16 * types.pi);
    for ([_]bool{ false, true }) |parallel| {
        const pc: Float = if (parallel) 0.25 else 0.125;
        var light = [_]BdptVertex{
            .{ .kind = .light, .light_idx = 0, .p = pos, .pdf_fwd = 1, .pdf_rev = 3 },
            .{ .kind = .medium, .delta = true, .pdf_fwd = pe, .pdf_rev = 5 },
        };
        var cam = [_]BdptVertex{
            .{ .kind = .camera, .p = Vec3.init(0, 0, -4), .ortho_area = if (parallel) 8 else 0, .pdf_rev = 7 },
            .{ .kind = .medium, .delta = true, .pdf_fwd = pc, .pdf_rev = 9 },
        };
        for ([_]Float{ 0.25, 1 }) |crop| {
            const total = crop * pc + pe;
            var sum: Float = 0;
            for ([_]i32{ 1, 2 }) |s| {
                var sampled = if (s == 1) light[0] else cam[0];
                sampled.delta = true;
                const w = misWeight(&scene, &sampler, &light, &cam, &sampled, null, 2, s, 3 - s, crop);
                const expected = (if (s == 1) crop * pc else pe) / total;
                try t.expectApproxEqAbs(expected, w, vm.gamma(8) * expected);
                sum += w;
                try t.expect(sampled.delta and sampled.pdf_rev == (if (s == 1) @as(Float, 3) else 7));
                try t.expect(light[1].delta and light[0].pdf_rev == 3 and light[1].pdf_rev == 5);
                try t.expect(cam[1].delta and cam[0].pdf_rev == 7 and cam[1].pdf_rev == 9);
            }
            try t.expectApproxEqAbs(@as(Float, 1), sum, vm.gamma(8));
        }
    }
}
