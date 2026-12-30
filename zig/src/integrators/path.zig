// zig/src/integrators/path.zig — P5-A Path-Family Ray Integrators:
//   - integrateVolPath        (PRIMARY default — exact pbrt-v4/c/ll 19-scene parity)
//   - integratePath           (surface BSDF + Regularize + power MIS; BSSRDF is VolPath only)
//   - integrateSimplePath     (Uniform light selection, allow_incomplete_pdf=false, optional MIS)
//   - integrateSimpleVolPath  (terminateSecondary + delta tracking)
//   - integrateAO             (Ambient occlusion with photometric-normalized color-space illuminant)
//   - integrateRandomWalk     (Iterative uniform-sphere random walk)
//
// Zero-CRT pure Zig 0.17.1 matching c/src/integrators/path.c & pbrt-v4 parity
// (dual FP32/FP64, #535 & #557 fixes, lock-free per-tile FilmTile -> film.mergeTile).
const std = @import("std");
const types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const nanovdb = @import("../codec/nanovdb.zig");
const vm = @import("../core/vecmath.zig");
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const bxdf_mod = @import("../core/bxdf.zig");
const bssrdf_mod = @import("../core/bssrdf.zig");
const tex = @import("../core/texture.zig");
const fc = @import("../core/film_camera.zig");
const shapes = @import("../geo/shapes.zig");
const media = @import("../geo/media.zig");
const lights = @import("../geo/lights.zig");
const mat_mod = @import("../scene/material.zig");
const sc = @import("../scene/scene.zig");
const common = @import("common.zig");

const Float = types.Float;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Point2i = vm.Point2i;
const Bounds2i = vm.Bounds2i;
const Frame = vm.Frame;
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;
const PbrtRNG = vm.PbrtRNG;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const RGBColorSpace = spec.RGBColorSpace;
const BxDFReflTransFlags = bxdf_mod.BxDFReflTransFlags;
const BSDF = mat_mod.BSDF;
const BSSRDFSample = bssrdf_mod.BSSRDFSample;
const MediumProperties = media.MediumProperties;
const LightSampleContext = lights.LightSampleContext;

// ============================================================================
// 1. Shared Constants, Guards & Geometry/Differential Helpers
// ============================================================================

const tile_size: i32 = 16;

inline fn specAllFinite(s: SampledSpectrum) bool {
    return math.cfIsfinite(s[0]) and math.cfIsfinite(s[1]) and
        math.cfIsfinite(s[2]) and math.cfIsfinite(s[3]);
}

inline fn specIsValidRadiance(s: SampledSpectrum) bool {
    return specAllFinite(s) and !spec.specHasNan(s);
}

inline fn rayDiffFromRay(r: Ray) RayDiff {
    return .{
        .ray = r,
        .has_diffs = false,
        .rx_o = Vec3.zero(),
        .rx_d = Vec3.zero(),
        .ry_o = Vec3.zero(),
        .ry_d = Vec3.zero(),
    };
}

/// Exact pbrt-v4 SurfaceInteraction::ComputeDifferentials respecting disableTextureFiltering.
inline fn computeSiDiffs(
    scene: *const sc.Scene,
    si: *SurfaceInteraction,
    rd: *const RayDiff,
    spp: i32,
    disable_tex_filt: bool,
) void {
    if (disable_tex_filt) {
        si.dpdx = Vec3.zero();
        si.dpdy = Vec3.zero();
        si.dudx = 0.0;
        si.dvdx = 0.0;
        si.dudy = 0.0;
        si.dvdy = 0.0;
        return;
    }
    fc.computeDifferentials(si, rd, &scene.camera, spp);
}

/// Exact pbrt-v4 SurfaceInteraction::SkipIntersection.
inline fn siSkipIntersection(si: *const SurfaceInteraction, rd: *RayDiff, t_hit: Float) void {
    const next_med = si.getMedium(rd.ray.d, rd.ray.medium_id);
    rd.ray = vm.spawnRay(si.p, si.p_err, si.n, rd.ray.time, rd.ray.d, next_med);
    if (rd.has_diffs) {
        rd.rx_o = rd.rx_o.add(rd.rx_d.scale(t_hit));
        rd.ry_o = rd.ry_o.add(rd.ry_d.scale(t_hit));
    }
}

fn evalVisibleSurface(si: *const SurfaceInteraction, bsdf: *const BSDF) fc.VisibleSurface {
    const albedo: SampledSpectrum = if (bsdf.bxdf == .diffuse)
        bsdf.bxdf.diffuse.r
    else
        bsdf.rho(si.wo, &mat_mod.rho_uc_samples, &mat_mod.rho_u_samples);
    return fc.VisibleSurface.fromSurfaceInteraction(si, albedo);
}

fn sceneHasTransparent(scene: *const sc.Scene) bool {
    if (scene.has_interface_surfaces) return true;
    if (scene.materials.count() == 0) return true;
    for (scene.materials.materials.items) |*mat| {
        if (mat.kind() == .none) return true;
    }
    return false;
}

fn ensureThreadPool(opts: *const sc.SceneOverrides) void {
    if (opts.n_threads > 0) {
        if (thread.getNumThreads() != @as(usize, @intCast(opts.n_threads))) {
            thread.setNumThreads(@intCast(opts.n_threads));
        }
    } else if (thread.getNumThreads() <= 1 and thread.getCpuCount() > 1) {
        thread.setNumThreads(0);
    }
}

/// Build exit SurfaceInteraction & Sw BSDF from a BSSRDFSample.
fn bssrdfInitExitSi(
    entry_si: *const SurfaceInteraction,
    bss: *const BSSRDFSample,
    out_pi: *SurfaceInteraction,
    out_sw: *BSDF,
) void {
    out_pi.* = .{
        .p = bss.hit.p,
        .p_err = bss.hit.p_err,
        .n = bss.hit.n,
        .dpdu = bss.hit.dpdu,
        .dpdv = bss.hit.dpdv,
        .shading = .{
            .n = bss.hit.ns,
            .dpdu = bss.hit.dpdus,
            .dpdv = bss.hit.dpdvs,
        },
        .time = entry_si.time,
        .material_id = entry_si.material_id,
        .area_light_id = -1,
        .medium_inside = entry_si.medium_inside,
        .medium_outside = entry_si.medium_outside,
    };

    out_pi.wo = bss.hit.ns;
    out_sw.* = BSDF.fromSi(out_pi, bss.sw);
}

// ============================================================================
// 2. Shared 16x16 Parallel Tile Driver (Zero Hot-Loop Heap Allocations)
// ============================================================================

/// Stack-resident per-tile NanoVDB ReadAccessor cache (zero heap allocs, 100% thread-safe).
const TileNvdbCache = struct {
    has_d: bool = false,
    has_t: bool = false,
    acc_d: nanovdb.NanoVdbAccessor = undefined,
    acc_t: nanovdb.NanoVdbAccessor = undefined,
    bb_cache: spec.BlackbodyCache = .{},

    inline fn getDensity(self: *TileNvdbCache, dg: *const nanovdb.NanoVdbGrid) *nanovdb.NanoVdbAccessor {
        if (!self.has_d or self.acc_d.grid != dg) {
            self.acc_d = dg.initAccessor();
            self.has_d = true;
        }
        return &self.acc_d;
    }

    inline fn getTemperature(self: *TileNvdbCache, tg: *const nanovdb.NanoVdbGrid) *nanovdb.NanoVdbAccessor {
        if (!self.has_t or self.acc_t.grid != tg) {
            self.acc_t = tg.initAccessor();
            self.has_t = true;
        }
        return &self.acc_t;
    }
};

const LiFn = fn (
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum;

const RayTileCtx = struct {
    scene: *sc.Scene,
    proto_sampler: *const sampling.Sampler,
    spp: i32,
    max_depth: i32,
    ray_diff_scale: Float,
    disable_pixel_jitter: bool,
    disable_wavelength_jitter: bool,
    disable_texture_filtering: bool,
    any_mat_needs_diffs: bool,
    use_ray_diffs: bool,
    uses_visible_surface: bool,
    has_transparent: bool,
    has_media: bool,
    regularize: bool,
    // AO precomputed constants
    ao_space: *const RGBColorSpace,
    ao_illum_scale: Float,
    ao_cos_sample: bool,
    ao_max_dist: Float,
    // SimplePath options
    sp_sample_lights: bool,
    sp_sample_bsdf: bool,
    // SimpleVolPath reports unsupported BSDF samples after all workers join.
    surface_scattering: ?*std.atomic.Value(bool),
    // Aggregated ray counter (updated once per tile)
    total_rays: std.atomic.Value(i64) align(64) = .init(0),
};

inline fn maybeComputeSiDiffs(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    si: *SurfaceInteraction,
    rd: *const RayDiff,
    depth: i32,
    visible_surf: ?*const fc.VisibleSurface,
) void {
    if (!rctx.use_ray_diffs) {
        si.dpdx = Vec3.zero();
        si.dpdy = Vec3.zero();
        si.dudx = 0.0;
        si.dvdx = 0.0;
        si.dudy = 0.0;
        si.dvdy = 0.0;
        return;
    }
    const mdf: u8 = if (si.material_id >= 0 and @as(usize, @intCast(si.material_id)) < scene.mat_diff_flags.len)
        scene.materialDiffFlags(si.material_id)
    else
        sc.mat_diff_flag_needs_diffs;

    const need = (depth == 0 and visible_surf != null) or
        ((mdf & sc.mat_diff_flag_needs_diffs) != 0) or
        (rd.has_diffs and ((mdf & sc.mat_diff_flag_specular_prop) != 0) and rctx.any_mat_needs_diffs);
    if (!need) {
        si.dpdx = Vec3.zero();
        si.dpdy = Vec3.zero();
        si.dudx = 0.0;
        si.dvdx = 0.0;
        si.dudy = 0.0;
        si.dvdy = 0.0;
        return;
    }
    computeSiDiffs(scene, si, rd, rctx.spp, rctx.disable_texture_filtering);
}

fn makeTileWorker(comptime li_fn: LiFn) fn (*RayTileCtx, i32, i32, i32, i32) void {
    return struct {
        fn work(ctx: *RayTileCtx, x0: i32, y0: i32, x1: i32, y1: i32) void {
            const scene = ctx.scene;
            const film = scene.film;
            const cam = &scene.camera;
            const filter = &film.filter;
            const spp = ctx.spp;
            const no_pix_jit = ctx.disable_pixel_jitter;
            const no_wl_jit = ctx.disable_wavelength_jitter;
            const no_tex_flt = ctx.disable_texture_filtering;
            const use_diffs = ctx.use_ray_diffs;
            const uses_vs = ctx.uses_visible_surface;
            const rd_scale = ctx.ray_diff_scale;
            const fast_rgb = (film.kind == .rgb);
            const max_c = film.max_component_value;

            // Stack-allocated per-tile Sampler clone, NanoVDB accessor cache, and lock-free FilmTile
            var sampler = ctx.proto_sampler.clone();
            var nvdb_cache = TileNvdbCache{};
            const nvdb_ptr: ?*TileNvdbCache = if (ctx.has_media) &nvdb_cache else null;

            const tile_w = x1 - x0;
            const tile_h = y1 - y0;
            const tile_n: usize = @intCast(@as(i64, tile_w) * @as(i64, tile_h));
            var tile_buf: [tile_size * tile_size]fc.FilmTilePixel = undefined;
            var film_tile = fc.FilmTile{
                .bounds = .{
                    .pmin = Point2i.init(x0, y0),
                    .pmax = Point2i.init(x1, y1),
                },
                .width = tile_w,
                .height = tile_h,
                .pixels = tile_buf[0..tile_n],
            };
            if (fast_rgb) {
                @memset(film_tile.pixels, .{});
            }

            var local_rays: i64 = 0;

            var py = y0;
            while (py < y1) : (py += 1) {
                var px = x0;
                while (px < x1) : (px += 1) {
                    const p_pix = Point2i.init(px, py);

                    var s: i32 = 0;
                    while (s < spp) : (s += 1) {
                        if (li_fn == simpleVolpathLi and ctx.surface_scattering.?.load(.monotonic)) return;
                        sampler.startPixel(p_pix, s, 0);

                        var lu = sampler.get1D();
                        if (no_wl_jit) lu = 0.5;
                        var swl = film.sampleWavelengths(lu);

                        const cs = fc.getCameraSample(filter, &sampler, p_pix, no_pix_jit);

                        var rd: RayDiff = .{};
                        var cam_w: Float = 0.0;
                        if (use_diffs) {
                            cam_w = cam.generateRayDifferential(cs, &swl, &rd);
                        } else {
                            var r: Ray = .{};
                            cam_w = cam.generateRay(cs, &swl, &r);
                            rd = rayDiffFromRay(r);
                        }

                        var L = spec.specZero();
                        var vs = fc.VisibleSurface{};
                        if (cam_w > 0.0) {
                            if (rd.has_diffs) {
                                if (no_tex_flt) {
                                    rd.scaleDifferentials(0.0);
                                } else if (!no_pix_jit) {
                                    rd.scaleDifferentials(rd_scale);
                                }
                            }
                            L = li_fn(
                                scene,
                                ctx,
                                rd,
                                &swl,
                                &sampler,
                                if (uses_vs) &vs else null,
                                nvdb_ptr,
                                &local_rays,
                            ) * spec.specSplat(cam_w);
                            if (!specIsValidRadiance(L)) {
                                L = spec.specZero();
                            }
                        }

                        if (fast_rgb) {
                            var rgb = film.sensor.toSensorRgb(L, &swl);
                            if (math.cfIsfinite(rgb.x) and math.cfIsfinite(rgb.y) and math.cfIsfinite(rgb.z)) {
                                const max_val = types.fmax(rgb.x, types.fmax(rgb.y, rgb.z));
                                if (max_val > max_c and max_val > 0.0) {
                                    rgb = rgb.scale(max_c / max_val);
                                }
                                film_tile.addSampleRgb(p_pix, rgb, cs.filter_weight);
                            }
                        } else {
                            film.addSample(p_pix, L, &swl, if (uses_vs) &vs else null, cs.filter_weight);
                        }
                    }
                }
            }

            if (fast_rgb) {
                film.mergeTile(&film_tile);
            }
            _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
        }
    }.work;
}

fn runRayIntegrator(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    comptime li_fn: LiFn,
    comptime init_ao: bool,
    surface_scattering: ?*std.atomic.Value(bool),
    out_stats: ?*common.RenderStats,
) void {
    const t0 = thread.monotonicSeconds();
    if (!scene.has_film) {
        if (out_stats) |st| st.* = .{};
        return;
    }

    ensureThreadPool(opts);

    var spp: i32 = scene.sampler.spp;
    if (opts.spp_override > 0) spp = opts.spp_override;
    if (opts.quick) spp = 1;
    if (spp < 1) spp = 1;

    var max_depth: i32 = scene.integrator.max_depth;
    if (opts.max_depth_override >= 0) max_depth = opts.max_depth_override;

    // If runtime spp differs from scene.sampler.spp, construct a temporary prototype sampler
    var temp_proto: sampling.Sampler = .{};
    var proto: *const sampling.Sampler = &scene.sampler;
    var owns_temp_proto = false;
    defer if (owns_temp_proto) temp_proto.deinit(scene.allocator);

    const seed = scene.samplerSeed(opts);
    if (spp != scene.sampler.spp or seed != scene.sampler.seed) {
        if (scene.sampler.kind == .stratified) {
            var d: i32 = @intFromFloat(math.cfSqrt(@floatFromInt(spp)));
            if (d < 1) d = 1;
            while (d > 1 and @rem(spp, d) != 0) : (d -= 1) {}
            temp_proto = sampling.Sampler.initStratified(
                @divTrunc(spp, d),
                d,
                scene.sampler.strat_jitter,
                seed,
            );
            proto = &temp_proto;
            owns_temp_proto = true;
        } else {
            if (sampling.Sampler.init(
                scene.allocator,
                scene.sampler.kind,
                spp,
                scene.film.full_resolution,
                scene.sampler.randomize,
                seed,
            )) |s_new| {
                temp_proto = s_new;
                proto = &temp_proto;
                owns_temp_proto = true;
            } else |_| {
                // Fallback to scene prototype on OOM
                proto = &scene.sampler;
            }
        }
    }

    const disable_pixel_jitter = scene.disable_pixel_jitter or opts.disable_pixel_jitter;
    const disable_wavelength_jitter = scene.disable_wavelength_jitter or opts.disable_wavelength_jitter;
    const disable_texture_filtering = scene.disable_texture_filtering or opts.disable_texture_filtering;
    const any_mat_needs_diffs = scene.has_textures_or_bump;
    const uses_visible_surface = (scene.film.kind == .gbuffer);
    const use_ray_diffs = !disable_texture_filtering and
        (scene.needs_ray_diffs or any_mat_needs_diffs or uses_visible_surface);

    const ao_cs: *const RGBColorSpace = scene.color_space;
    var ao_illum_scale: Float = 1.0;
    if (comptime init_ao) {
        const ill_sp = media.SpecParam.named(ao_cs.illuminant_id);
        const phot = ill_sp.toPhotometric();
        if (phot > 0.0 and math.cfIsfinite(phot)) {
            ao_illum_scale = 1.0 / phot;
        }
    }

    var ctx = RayTileCtx{
        .scene = scene,
        .proto_sampler = proto,
        .spp = spp,
        .max_depth = max_depth,
        .ray_diff_scale = types.fmax(0.125, 1.0 / math.cfSqrt(@floatFromInt(spp))),
        .disable_pixel_jitter = disable_pixel_jitter,
        .disable_wavelength_jitter = disable_wavelength_jitter,
        .disable_texture_filtering = disable_texture_filtering,
        .any_mat_needs_diffs = any_mat_needs_diffs,
        .use_ray_diffs = use_ray_diffs,
        .uses_visible_surface = uses_visible_surface,
        .has_transparent = sceneHasTransparent(scene),
        .has_media = (scene.media.len() > 0),
        .regularize = scene.integrator.regularize,
        .ao_space = ao_cs,
        .ao_illum_scale = ao_illum_scale,
        .ao_cos_sample = scene.integrator.ao_cos_sample,
        .ao_max_dist = scene.integrator.ao_max_dist,
        .sp_sample_lights = scene.integrator.sample_lights,
        .sp_sample_bsdf = scene.integrator.sample_bsdf,
        .surface_scattering = surface_scattering,
        .total_rays = .init(0),
    };

    const pb = scene.film.pixel_bounds;
    if (pb.pmax.x > pb.pmin.x and pb.pmax.y > pb.pmin.y) {
        thread.parallelFor2D(
            pb.pmin.x,
            pb.pmin.y,
            pb.pmax.x,
            pb.pmax.y,
            tile_size,
            &ctx,
            makeTileWorker(li_fn),
        );
    }

    if (out_stats) |st| {
        st.render_time_sec = thread.monotonicSeconds() - t0;
        st.total_rays = ctx.total_rays.load(.monotonic);
        st.samples_completed = pb.area() * @as(i64, spp);
        st.splat_scale = 1.0 / @as(Float, @floatFromInt(spp));
    }
}

// ============================================================================
// 3. VolPathIntegrator (PRIMARY DEFAULT — Exact pbrt-v4/c/ll 19-Scene Parity)
// ============================================================================

const VolShadowTMajCtx = struct {
    T_ray: SampledSpectrum,
    r_l: SampledSpectrum,
    r_u: SampledSpectrum,
    rng: *PbrtRNG,
};

fn volpathShadowTMajCb(
    st: *VolShadowTMajCtx,
    p: Vec3,
    mp: MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    _ = p;
    const pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) {
        st.T_ray = spec.specZero();
        return false;
    }

    const sigma_n = spec.specClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
    const weight = media.mediumWeight(T_maj, sigma_n, pdf);
    st.T_ray *= weight;
    st.r_l *= media.mediumWeight(T_maj, sigma_maj, pdf);
    st.r_u *= weight;

    const avg_r = spec.specAvg(st.r_l + st.r_u);
    if (!(avg_r > 0.0) or !math.cfIsfinite(avg_r) or
        !specAllFinite(st.T_ray) or !specAllFinite(st.r_l) or !specAllFinite(st.r_u))
    {
        st.T_ray = spec.specZero();
        return false;
    }

    const Tr = st.T_ray / spec.specSplat(avg_r);
    if (spec.specMaxComp(Tr) < 0.05) {
        const q: Float = 0.75;
        if (st.rng.nextFloat() < q) {
            st.T_ray = spec.specZero();
        } else {
            st.T_ray = st.T_ray / spec.specSplat(1.0 - q);
        }
    }

    return spec.specAnyNonzero(st.T_ray);
}

fn volpathSampleLd(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    si_opt: ?*const SurfaceInteraction,
    bsdf_opt: ?*const BSDF,
    med_p: Vec3,
    med_wo: Vec3,
    med_time: Float,
    med_g: Float,
    ray_medium_id: i32,
    swl: *const SampledWavelengths,
    sampler: *sampling.Sampler,
    beta: SampledSpectrum,
    r_p: SampledSpectrum,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    if (scene.lights.len == 0) return spec.specZero();
    const light_sampler = if (scene.light_sampler) |*ls| ls else return spec.specZero();

    var ctx: LightSampleContext = undefined;
    if (bsdf_opt) |bsdf| {
        const si = si_opt.?;
        ctx = LightSampleContext.fromSi(si);
        const flags = bsdf.flags();
        if (flags.isReflective() and !flags.isTransmissive()) {
            ctx.offset(si.wo);
        } else if (flags.isTransmissive() and !flags.isReflective()) {
            ctx.offset(si.wo.neg());
        }
    } else {
        ctx = LightSampleContext.point(med_p, med_time);
    }

    const u_light_sel = sampler.get1D();
    const sampled_light = light_sampler.sample(ctx, u_light_sel);
    const u_light = sampler.get2D();
    const sl = sampled_light orelse return spec.specZero();
    if (sl.light_idx < 0 or @as(usize, @intCast(sl.light_idx)) >= scene.lights.len or !(sl.pmf > 0.0)) {
        return spec.specZero();
    }

    const light = &scene.lights[@intCast(sl.light_idx)];
    const ls = light.sampleLi(
        ctx,
        u_light,
        swl,
        true,
        tex.evalAlphaCallback,
        @ptrCast(@constCast(&scene.textures)),
    );
    if (!ls.valid or !spec.specAnyNonzero(ls.L) or !(ls.pdf > 0.0) or !math.cfIsfinite(ls.pdf)) {
        return spec.specZero();
    }

    const p_l = sl.pmf * ls.pdf;
    if (!(p_l > 0.0) or !math.cfIsfinite(p_l)) return spec.specZero();

    const wo = if (bsdf_opt != null) si_opt.?.wo else med_wo;
    const wi = ls.wi;
    var f_hat: SampledSpectrum = undefined;
    var scatter_pdf: Float = 0.0;
    if (bsdf_opt) |bsdf| {
        const si = si_opt.?;
        const abs_cos = Vec3.absDotNormal(wi, si.shading.n);
        if (ls.is_delta) {
            f_hat = bsdf.f(wo, wi, .radiance) * spec.specSplat(abs_cos);
        } else {
            f_hat = bsdf.fAndPdf(wo, wi, .radiance, BxDFReflTransFlags.all, &scatter_pdf) *
                spec.specSplat(abs_cos);
        }
    } else {
        const p_hg = sampling.hgP(Vec3.dot(wo, wi), med_g);
        f_hat = spec.specSplat(p_hg);
        scatter_pdf = p_hg;
    }
    if (!spec.specAnyNonzero(f_hat) or !specAllFinite(f_hat)) {
        return spec.specZero();
    }

    // Initial shadow ray matching v4 Interaction::SpawnRayTo(ls->pLight).
    var pf: Vec3 = undefined;
    var pt: Vec3 = undefined;
    var d0: Vec3 = undefined;
    var time: Float = undefined;
    var cur_med: i32 = undefined;
    if (bsdf_opt != null) {
        const si = si_opt.?;
        pf = vm.offsetRayOrigin(si.p, si.p_err, si.n, ls.p_light.sub(si.p));
        pt = vm.offsetRayOrigin(ls.p_light, ls.p_light_err, ls.n_light, pf.sub(ls.p_light));
        d0 = pt.sub(pf);
        time = si.time;
        cur_med = si.getMedium(d0, ray_medium_id);
    } else {
        pf = med_p;
        pt = vm.offsetRayOrigin(ls.p_light, ls.p_light_err, ls.n_light, pf.sub(ls.p_light));
        d0 = pt.sub(pf);
        time = med_time;
        cur_med = ray_medium_id;
    }
    var light_ray = Ray.init(pf, d0, time, cur_med);

    var T_ray = spec.specSplat(1.0);
    var r_l = spec.specSplat(1.0);
    var r_u = spec.specSplat(1.0);

    // Fast path: shadow ray in vacuum with no transparent interfaces in scene
    if (light_ray.medium_id < 0 and !rctx.has_transparent) {
        if (light_ray.d.x != 0.0 or light_ray.d.y != 0.0 or light_ray.d.z != 0.0) {
            ray_count.* += 1;
            if (scene.intersectPAlpha(light_ray, 1.0 - common.shadow_eps, shapes.alpha_u_hash)) {
                return spec.specZero();
            }
        }
    } else {
        // Full volumetric + transparent-interface ratio-tracking shadow ray
        var tracking_rng: ?PbrtRNG = null;

        while (light_ray.d.x != 0.0 or light_ray.d.y != 0.0 or light_ray.d.z != 0.0) {
            ray_count.* += 1;
            const maybe_hit = scene.intersectAlpha(light_ray, 1.0 - common.shadow_eps, shapes.alpha_u_hash);

            if (maybe_hit) |hit| {
                if (!scene.materials.isTransparent(hit.si.material_id)) {
                    return spec.specZero();
                }
            }

            if (light_ray.medium_id >= 0) {
                if (scene.media.getConst(light_ray.medium_id)) |med| {
                    if (tracking_rng == null) tracking_rng = PbrtRNG.fromSampler(sampler);
                    const rng = &tracking_rng.?;
                    const seg_t: Float = if (maybe_hit) |h| h.t_hit else (1.0 - common.shadow_eps);
                    var handled_achrom = false;
                    if (med.* == .nanovdb and med.nanovdb.tracking.density != null) {
                        const dg = med.nanovdb.tracking.density.?;
                        const acc_d: ?*nanovdb.NanoVdbAccessor = if (nvdb) |nc| nc.getDensity(dg) else null;
                        handled_achrom = med.ratioTrackAchromaticAcc(
                            light_ray,
                            seg_t,
                            rng,
                            acc_d,
                            &T_ray,
                            &r_l,
                            &r_u,
                        );
                    }
                    if (!handled_achrom) {
                        const u_maj = rng.nextFloat();
                        var T_maj: SampledSpectrum = undefined;
                        if (med.* == .nanovdb and med.nanovdb.nvdb_density != null) {
                            const dg = med.nanovdb.nvdb_density.?;
                            const acc_d: ?*nanovdb.NanoVdbAccessor = if (nvdb) |nc| nc.getDensity(dg) else null;
                            T_maj = med.nanovdb.sampleTMajShadow(
                                light_ray,
                                seg_t,
                                u_maj,
                                rng,
                                swl,
                                acc_d,
                                &T_ray,
                                &r_l,
                                &r_u,
                            );
                        } else {
                            var sctx = VolShadowTMajCtx{
                                .T_ray = T_ray,
                                .r_l = r_l,
                                .r_u = r_u,
                                .rng = rng,
                            };
                            T_maj = media.sampleTMaj(
                                med,
                                light_ray,
                                seg_t,
                                u_maj,
                                rng,
                                swl,
                                &sctx,
                                volpathShadowTMajCb,
                            );
                            T_ray = sctx.T_ray;
                            r_l = sctx.r_l;
                            r_u = sctx.r_u;
                        }

                        if (!(T_maj[0] > 0.0) or !math.cfIsfinite(T_maj[0])) {
                            T_ray = spec.specZero();
                        } else {
                            const tr_rem = T_maj / spec.specSplat(T_maj[0]);
                            T_ray = T_ray * tr_rem;
                            r_l = r_l * tr_rem;
                            r_u = r_u * tr_rem;
                        }
                    }
                }
            }

            if (!spec.specAnyNonzero(T_ray) or !specAllFinite(T_ray)) {
                return spec.specZero();
            }
            const hit = maybe_hit orelse break;

            const npf = vm.offsetRayOrigin(hit.si.p, hit.si.p_err, hit.si.n, ls.p_light.sub(hit.si.p));
            const npt = vm.offsetRayOrigin(ls.p_light, ls.p_light_err, ls.n_light, npf.sub(ls.p_light));
            const nd = npt.sub(npf);
            const nmed = hit.si.getMedium(nd, light_ray.medium_id);
            light_ray = Ray.init(npf, nd, hit.si.time, nmed);
        }
    }

    const denom = common.volpathMisDensity(r_l, r_u, r_p, p_l, scatter_pdf, ls.is_delta);
    if (!(denom > 0.0) or !math.cfIsfinite(denom)) {
        return spec.specZero();
    }
    const contrib = (beta * f_hat * T_ray * ls.L) / spec.specSplat(denom);
    return if (specIsValidRadiance(contrib)) contrib else spec.specZero();
}

const VolPathTMajCtx = struct {
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    swl: *const SampledWavelengths,
    sampler: *sampling.Sampler,
    rng: *PbrtRNG,
    rd: *RayDiff,
    L: *SampledSpectrum,
    beta: *SampledSpectrum,
    r_u: *SampledSpectrum,
    r_l: *SampledSpectrum,
    prev_intr_ctx: *LightSampleContext,
    depth: *i32,
    max_depth: i32,
    specular_bounce: *bool,
    any_non_specular_bounces: *bool,
    scattered: bool,
    terminated: bool,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
};

fn volpathTMajCb(
    st: *VolPathTMajCtx,
    p: Vec3,
    mp: MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    if (!spec.specAnyNonzero(st.beta.*) or
        !(sigma_maj[0] > 0.0) or !math.cfIsfinite(sigma_maj[0]) or
        !(T_maj[0] > 0.0) or !math.cfIsfinite(T_maj[0]))
    {
        st.terminated = true;
        return false;
    }

    // Emissive participating medium (e.g. explosion)
    if (st.depth.* < st.max_depth and spec.specAnyNonzero(mp.Le)) {
        const pdf_e = sigma_maj[0] * T_maj[0];
        if (pdf_e > 0.0 and math.cfIsfinite(pdf_e)) {
            const vpdf = spec.specSplat(pdf_e);
            const betap = (st.beta.* * T_maj) / vpdf;
            const r_e = (st.r_u.* * sigma_maj * T_maj) / vpdf;
            const r_e_avg = spec.specAvg(r_e);
            if (r_e_avg > 0.0 and math.cfIsfinite(r_e_avg)) {
                const em = (betap * mp.sigma_a * mp.Le) / spec.specSplat(r_e_avg);
                if (specIsValidRadiance(em)) {
                    st.L.* = st.L.* + em;
                }
            }
        }
    }

    // Compute medium event probabilities from hero channel [0]
    const p_absorb = types.fmax(0.0, mp.sigma_a[0] / sigma_maj[0]);
    const p_scatter = types.fmax(0.0, mp.sigma_s[0] / sigma_maj[0]);
    const p_null = types.fmax(0.0, 1.0 - p_absorb - p_scatter);
    const p_sum = p_absorb + p_scatter + p_null;
    if (!(p_sum > 0.0) or !math.cfIsfinite(p_sum)) {
        st.terminated = true;
        return false;
    }

    const um = st.rng.nextFloat() * p_sum;
    const mode: i32 = if (um < p_absorb)
        0
    else if (um < p_absorb + p_scatter)
        1
    else
        2;

    if (mode == 0) {
        // Absorption
        st.terminated = true;
        return false;
    } else if (mode == 1) {
        // Real scattering
        const cur_depth = st.depth.*;
        st.depth.* += 1;
        if (cur_depth >= st.max_depth) {
            st.terminated = true;
            return false;
        }
        const pdf = T_maj[0] * mp.sigma_s[0];
        if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) {
            st.terminated = true;
            return false;
        }
        const weight = media.mediumWeight(T_maj, mp.sigma_s, pdf);
        st.beta.* = st.beta.* * weight;
        st.r_u.* = st.r_u.* * weight;

        if (!specAllFinite(st.beta.*) or !specAllFinite(st.r_u.*)) {
            st.beta.* = spec.specZero();
            st.terminated = true;
            return false;
        }

        if (spec.specAnyNonzero(st.beta.*) and spec.specAnyNonzero(st.r_u.*)) {
            const wo = st.rd.ray.d.neg();
            st.L.* = st.L.* + volpathSampleLd(
                st.scene,
                st.rctx,
                null,
                null,
                p,
                wo,
                st.rd.ray.time,
                mp.g,
                st.rd.ray.medium_id,
                st.swl,
                st.sampler,
                st.beta.*,
                st.r_u.*,
                st.nvdb,
                st.ray_count,
            );

            const u_ph = st.sampler.get2D();
            var ph_pdf: Float = 0.0;
            const wi = sampling.sampleHg(wo, mp.g, u_ph, &ph_pdf);
            if (!(ph_pdf > 0.0) or !math.cfIsfinite(ph_pdf)) {
                st.terminated = true;
            } else {
                // HG returns p == pdf; a second dot product would perturb throughput.
                st.r_l.* = st.r_u.* / spec.specSplat(ph_pdf);
                st.prev_intr_ctx.* = LightSampleContext.point(p, st.rd.ray.time);
                st.scattered = true;
                st.rd.* = rayDiffFromRay(Ray.init(p, wi, st.rd.ray.time, st.rd.ray.medium_id));
                st.specular_bounce.* = false;
                st.any_non_specular_bounces.* = true;
            }
        }
        return false;
    } else {
        // Null scattering
        const sigma_n = spec.specClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
        const pdf = T_maj[0] * sigma_n[0];
        if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) {
            st.beta.* = spec.specZero();
            return false;
        }
        const weight = media.mediumWeight(T_maj, sigma_n, pdf);
        st.beta.* *= weight;
        st.r_u.* *= weight;
        st.r_l.* *= media.mediumWeight(T_maj, sigma_maj, pdf);
        if (!specAllFinite(st.beta.*) or !specAllFinite(st.r_u.*) or !specAllFinite(st.r_l.*)) {
            st.beta.* = spec.specZero();
            return false;
        }
        return spec.specAnyNonzero(st.beta.*) and spec.specAnyNonzero(st.r_u.*);
    }
}

fn volpathLi(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd_in: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    var rd = rd_in;
    var L = spec.specZero();
    var beta = spec.specSplat(1.0);
    var r_u = spec.specSplat(1.0);
    var r_l = spec.specSplat(1.0);
    var specular_bounce = false;
    var any_non_specular_bounces = false;
    var depth: i32 = 0;
    var eta_scale: Float = 1.0;
    var prev_intr_ctx = LightSampleContext{};

    while (true) {
        ray_count.* += 1;
        const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);

        if (rd.ray.medium_id >= 0) {
            if (scene.media.getConst(rd.ray.medium_id)) |med| {
                const t_max: Float = if (maybe_hit) |h| h.t_hit else types.inf;
                var rng = PbrtRNG.fromSampler(sampler);
                const u_maj = sampler.get1D();

                var handled_achrom = false;
                if (med.* == .nanovdb and med.nanovdb.tracking.density != null) {
                    const nv = &med.nanovdb;
                    const dg = nv.tracking.density.?;
                    const acc_d: ?*nanovdb.NanoVdbAccessor = if (nvdb) |nc| nc.getDensity(dg) else null;
                    const acc_t: ?*nanovdb.NanoVdbAccessor = if (nv.nvdb_temperature) |tg|
                        (if (nvdb) |nc| nc.getTemperature(tg) else null)
                    else
                        null;
                    const bb_ptr: ?*spec.BlackbodyCache = if (nvdb) |nc| &nc.bb_cache else null;
                    const dt = nv.deltaTrackPath(
                        rd.ray,
                        t_max,
                        u_maj,
                        &rng,
                        acc_d,
                        acc_t,
                        bb_ptr,
                        swl,
                        depth < rctx.max_depth,
                        false,
                        beta,
                        r_u,
                        &r_l,
                        &L,
                    );
                    if (dt.status != .not_eligible) {
                        handled_achrom = true;
                        if (dt.status == .absorbed or !spec.specAnyNonzero(beta) or !spec.specAnyNonzero(r_u)) {
                            return L;
                        }
                        if (dt.status == .scattered) {
                            const cur_depth = depth;
                            depth += 1;
                            if (cur_depth >= rctx.max_depth) return L;
                            const p_scat = dt.p;
                            const wo = rd.ray.d.neg();
                            L = L + volpathSampleLd(
                                scene,
                                rctx,
                                null,
                                null,
                                p_scat,
                                wo,
                                rd.ray.time,
                                dt.g,
                                rd.ray.medium_id,
                                swl,
                                sampler,
                                beta,
                                r_u,
                                nvdb,
                                ray_count,
                            );
                            const u_ph = sampler.get2D();
                            var ph_pdf: Float = 0.0;
                            const wi = sampling.sampleHg(wo, dt.g, u_ph, &ph_pdf);
                            if (!(ph_pdf > 0.0) or !math.cfIsfinite(ph_pdf)) return L;
                            r_l = r_u / spec.specSplat(ph_pdf);
                            prev_intr_ctx = LightSampleContext.point(p_scat, rd.ray.time);
                            rd = rayDiffFromRay(Ray.init(p_scat, wi, rd.ray.time, rd.ray.medium_id));
                            specular_bounce = false;
                            any_non_specular_bounces = true;
                            continue;
                        }
                        if (!specAllFinite(r_l)) return L;
                    }
                }

                if (!handled_achrom) {
                    var T_maj: SampledSpectrum = undefined;
                    if (med.* == .nanovdb and med.nanovdb.nvdb_density != null) {
                        const nv = &med.nanovdb;
                        const dg = nv.nvdb_density.?;
                        const acc_d: ?*nanovdb.NanoVdbAccessor = if (nvdb) |nc| nc.getDensity(dg) else null;
                        const acc_t: ?*nanovdb.NanoVdbAccessor = if (nv.nvdb_temperature) |tg|
                            (if (nvdb) |nc| nc.getTemperature(tg) else null)
                        else
                            null;
                        const nv_out = nv.sampleTMajVolpath(
                            rd.ray,
                            t_max,
                            u_maj,
                            &rng,
                            swl,
                            acc_d,
                            acc_t,
                            depth,
                            rctx.max_depth,
                            &L,
                            &beta,
                            &r_u,
                            &r_l,
                        );
                        T_maj = nv_out.T_maj;
                        if (nv_out.status == .terminated or !spec.specAnyNonzero(beta) or !spec.specAnyNonzero(r_u)) {
                            return L;
                        }
                        if (nv_out.status == .scattered) {
                            const cur_depth = depth;
                            depth += 1;
                            if (cur_depth >= rctx.max_depth) return L;
                            const pdf = T_maj[0] * nv_out.sigma_s[0];
                            if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) return L;
                            const weight = media.mediumWeight(T_maj, nv_out.sigma_s, pdf);
                            beta = beta * weight;
                            r_u = r_u * weight;
                            if (!specAllFinite(beta) or !specAllFinite(r_u)) return L;
                            if (spec.specAnyNonzero(beta) and spec.specAnyNonzero(r_u)) {
                                const wo = rd.ray.d.neg();
                                L = L + volpathSampleLd(
                                    scene,
                                    rctx,
                                    null,
                                    null,
                                    nv_out.p_scatter,
                                    wo,
                                    rd.ray.time,
                                    nv_out.g,
                                    rd.ray.medium_id,
                                    swl,
                                    sampler,
                                    beta,
                                    r_u,
                                    nvdb,
                                    ray_count,
                                );
                                const u_ph = sampler.get2D();
                                var ph_pdf: Float = 0.0;
                                const wi = sampling.sampleHg(wo, nv_out.g, u_ph, &ph_pdf);
                                if (!(ph_pdf > 0.0) or !math.cfIsfinite(ph_pdf)) return L;
                                r_l = r_u / spec.specSplat(ph_pdf);
                                prev_intr_ctx = LightSampleContext.point(nv_out.p_scatter, rd.ray.time);
                                rd = rayDiffFromRay(Ray.init(nv_out.p_scatter, wi, rd.ray.time, rd.ray.medium_id));
                                specular_bounce = false;
                                any_non_specular_bounces = true;
                                continue;
                            }
                            return L;
                        }
                    } else {
                        var mctx = VolPathTMajCtx{
                            .scene = scene,
                            .rctx = rctx,
                            .swl = swl,
                            .sampler = sampler,
                            .rng = &rng,
                            .rd = &rd,
                            .L = &L,
                            .beta = &beta,
                            .r_u = &r_u,
                            .r_l = &r_l,
                            .prev_intr_ctx = &prev_intr_ctx,
                            .depth = &depth,
                            .max_depth = rctx.max_depth,
                            .specular_bounce = &specular_bounce,
                            .any_non_specular_bounces = &any_non_specular_bounces,
                            .scattered = false,
                            .terminated = false,
                            .nvdb = nvdb,
                            .ray_count = ray_count,
                        };
                        T_maj = media.sampleTMaj(
                            med,
                            rd.ray,
                            t_max,
                            u_maj,
                            &rng,
                            swl,
                            &mctx,
                            volpathTMajCb,
                        );
                        if (mctx.terminated or !spec.specAnyNonzero(beta) or !spec.specAnyNonzero(r_u)) {
                            return L;
                        }
                        if (mctx.scattered) continue;
                    }

                    if (!(T_maj[0] > 0.0) or !math.cfIsfinite(T_maj[0])) return L;
                    const tr_ratio = T_maj / spec.specSplat(T_maj[0]);
                    beta = beta * tr_ratio;
                    r_u = r_u * tr_ratio;
                    r_l = r_l * tr_ratio;
                    if (!specAllFinite(beta) or !specAllFinite(r_u) or !specAllFinite(r_l)) return L;
                }
            }
        }

        // Ray escaped scene -> infinite lights (#557 FIX: local r_l_light per light!)
        const hit = maybe_hit orelse {
            for (scene.infinite_lights) |lid| {
                const light = &scene.lights[@intCast(lid)];
                const Le = light.le(rd.ray, swl);
                if (spec.specAnyNonzero(Le)) {
                    if (depth == 0 or specular_bounce) {
                        const avg = spec.specAvg(r_u);
                        if (avg > 0.0 and math.cfIsfinite(avg)) {
                            L = L + (beta * Le) / spec.specSplat(avg);
                        }
                    } else {
                        const l_pmf: Float = if (scene.light_sampler) |*ls| ls.pmf(prev_intr_ctx, lid) else 0.0;
                        const p_l = l_pmf * light.pdfLi(prev_intr_ctx, rd.ray.d, true);
                        const r_l_light = r_l * spec.specSplat(p_l);
                        const avg = spec.specAvg(r_u + r_l_light);
                        if (avg > 0.0 and math.cfIsfinite(avg)) {
                            L = L + (beta * Le) / spec.specSplat(avg);
                        }
                    }
                }
            }
            break;
        };

        var si = hit.si;
        const t_hit = hit.t_hit;

        // Area light emission on hit
        if (si.area_light_id >= 0 and @as(usize, @intCast(si.area_light_id)) < scene.lights.len) {
            const area_l = &scene.lights[@intCast(si.area_light_id)];
            const Le = area_l.lArea(
                si.p,
                si.n,
                si.uv,
                rd.ray.d.neg(),
                swl,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&scene.textures)),
            );
            if (spec.specAnyNonzero(Le)) {
                if (depth == 0 or specular_bounce) {
                    const avg = spec.specAvg(r_u);
                    if (avg > 0.0 and math.cfIsfinite(avg)) {
                        L = L + (beta * Le) / spec.specSplat(avg);
                    }
                } else {
                    const l_pmf: Float = if (scene.light_sampler) |*ls| ls.pmf(prev_intr_ctx, si.area_light_id) else 0.0;
                    const p_l = l_pmf * area_l.pdfLi(prev_intr_ctx, rd.ray.d, true);
                    const r_l_local = r_l * spec.specSplat(p_l);
                    const avg = spec.specAvg(r_u + r_l_local);
                    if (avg > 0.0 and math.cfIsfinite(avg)) {
                        L = L + (beta * Le) / spec.specSplat(avg);
                    }
                }
            }
        }

        // Compute ray differentials, resolve MixMaterial, Normal/Bump and BSDF
        const orig_mat_id = si.material_id;
        if (scene.materials.isTransparent(orig_mat_id)) {
            siSkipIntersection(&si, &rd, t_hit);
            continue;
        }
        maybeComputeSiDiffs(scene, rctx, &si, &rd, depth, visible_surf);
        var bsdf = scene.sampledBsdf(&si, swl, sampler, .radiance) orelse {
            siSkipIntersection(&si, &rd, t_hit);
            continue;
        };
        const has_bssrdf = !scene.force_diffuse and scene.materials.hasSubsurface(si.material_id);

        if (depth == 0) {
            if (visible_surf) |vs| {
                vs.* = evalVisibleSurface(&si, &bsdf);
            }
        }

        const cur_depth = depth;
        depth += 1;
        if (cur_depth >= rctx.max_depth) return L;

        if (rctx.regularize and any_non_specular_bounces) {
            bsdf.regularize();
        }

        // Direct lighting
        if (bsdf.isNonSpecular()) {
            L = L + volpathSampleLd(
                scene,
                rctx,
                &si,
                &bsdf,
                Vec3.zero(),
                Vec3.zero(),
                0.0,
                0.0,
                rd.ray.medium_id,
                swl,
                sampler,
                beta,
                r_u,
                nvdb,
                ray_count,
            );
        }
        prev_intr_ctx = LightSampleContext.fromSi(&si);

        // BSDF bounce
        const in_med = rd.ray.medium_id;
        const wo = si.wo;
        const uc = sampler.get1D();
        const u_bsdf = sampler.get2D();
        const bs = bsdf.sampleFSwl(wo, uc, u_bsdf, .radiance, BxDFReflTransFlags.all, swl);
        if (!bs.valid or !(bs.pdf > 0.0) or !math.cfIsfinite(bs.pdf)) break;

        beta *= common.surfaceWeight(bs.f, Vec3.absDotNormal(bs.wi, si.shading.n), bs.pdf);
        const p_b: Float = if (bs.pdf_is_proportional)
            bsdf.pdf(wo, bs.wi, .radiance, BxDFReflTransFlags.all)
        else
            bs.pdf;
        r_l = if (p_b > 0.0 and math.cfIsfinite(p_b)) (r_u / spec.specSplat(p_b)) else spec.specZero();

        specular_bounce = bs.flags.isSpecular();
        any_non_specular_bounces = any_non_specular_bounces or !specular_bounce;
        if (bs.flags.isTransmissive()) {
            eta_scale *= bs.eta * bs.eta;
        }

        rd = common.spawnRayDiff(&si, &rd, bs.wi, bs.flags, bs.eta);

        // Subsurface scattering (TabulatedBSSRDF)
        if (has_bssrdf and bs.flags.isTransmissive()) {
            const bssrdf = scene.getBssrdf(&si, swl) orelse break;
            const u_bss1 = sampler.get1D();
            const u_bss2 = sampler.get2D();
            const bss = scene.sampleBssrdfSp(
                orig_mat_id,
                &bssrdf,
                rd.ray.time,
                u_bss1,
                u_bss2,
                sampler,
            ) orelse break;
            if (!bss.valid or !spec.specAnyNonzero(bss.sp) or
                !(bss.pdf[0] > 0.0) or !math.cfIsfinite(bss.pdf[0]) or
                !spec.specAnyNonzero(bss.pdf))
            {
                break;
            }

            beta = beta * (bss.sp / spec.specSplat(bss.reservoir_pdf * bss.pdf[0]));
            r_u = r_u * (bss.pdf / spec.specSplat(bss.pdf[0]));
            if (!specAllFinite(beta) or !specAllFinite(r_u)) break;

            var pi: SurfaceInteraction = undefined;
            var sw_bsdf: BSDF = undefined;
            bssrdfInitExitSi(&si, &bss, &pi, &sw_bsdf);
            prev_intr_ctx = LightSampleContext.fromSi(&pi);
            any_non_specular_bounces = true;
            if (rctx.regularize) {
                sw_bsdf.regularize();
            }

            // Direct lighting at subsurface exit point
            L = L + volpathSampleLd(
                scene,
                rctx,
                &pi,
                &sw_bsdf,
                Vec3.zero(),
                Vec3.zero(),
                0.0,
                0.0,
                in_med,
                swl,
                sampler,
                beta,
                r_u,
                nvdb,
                ray_count,
            );

            // Sample continuation ray from Sw
            const uc_sw = sampler.get1D();
            const u_sw = sampler.get2D();
            const bs_sw = sw_bsdf.sampleFSwl(pi.wo, uc_sw, u_sw, .radiance, BxDFReflTransFlags.all, swl);
            if (!bs_sw.valid or !(bs_sw.pdf > 0.0) or !math.cfIsfinite(bs_sw.pdf)) break;

            beta *= common.surfaceWeight(bs_sw.f, Vec3.absDotNormal(bs_sw.wi, pi.shading.n), bs_sw.pdf);
            r_l = r_u / spec.specSplat(bs_sw.pdf);
            specular_bounce = bs_sw.flags.isSpecular();
            rd = rayDiffFromRay(vm.spawnRay(
                pi.p,
                pi.p_err,
                pi.n,
                pi.time,
                bs_sw.wi,
                pi.getMedium(bs_sw.wi, in_med),
            ));
        }

        // Russian roulette (unconditional u_rr draw matching pbrt-v4 VolPath)
        if (!spec.specAnyNonzero(beta) or !specAllFinite(beta)) break;
        const r_u_avg = spec.specAvg(r_u);
        if (!(r_u_avg > 0.0) or !math.cfIsfinite(r_u_avg)) break;
        const rr_beta = (beta * spec.specSplat(eta_scale)) / spec.specSplat(r_u_avg);
        const u_rr = sampler.get1D();
        const max_rr = spec.specMaxComp(rr_beta);
        if (max_rr < 1.0 and depth > 1) {
            const q = types.fmax(0.0, 1.0 - max_rr);
            if (u_rr < q) break;
            beta = beta / spec.specSplat(1.0 - q);
        }
    }

    return L;
}

pub fn integrateVolPath(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    // Even in vacuum VolPath uses balance MIS and reserves u_rr after the
    // first surface bounce. Path uses power MIS and conditional roulette.
    runRayIntegrator(scene, opts, volpathLi, false, null, out_stats);
}

// ============================================================================
// 4. PathIntegrator (Surface BSDF + Regularize + Power MIS)
// ============================================================================

fn pathSampleLd(
    scene: *const sc.Scene,
    si: *const SurfaceInteraction,
    bsdf: *const BSDF,
    swl: *const SampledWavelengths,
    sampler: *sampling.Sampler,
    ray_count: *i64,
) SampledSpectrum {
    if (scene.lights.len == 0) return spec.specZero();
    const light_sampler = if (scene.light_sampler) |*ls| ls else return spec.specZero();

    var ctx = LightSampleContext.fromSi(si);
    const flags = bsdf.flags();
    if (flags.isReflective() and !flags.isTransmissive()) {
        ctx.offset(si.wo);
    } else if (flags.isTransmissive() and !flags.isReflective()) {
        ctx.offset(si.wo.neg());
    }

    const u_sel = sampler.get1D();
    const sampled_light = light_sampler.sample(ctx, u_sel);
    const u_light = sampler.get2D();
    const sl = sampled_light orelse return spec.specZero();
    if (sl.light_idx < 0 or @as(usize, @intCast(sl.light_idx)) >= scene.lights.len or !(sl.pmf > 0.0)) {
        return spec.specZero();
    }

    const light = &scene.lights[@intCast(sl.light_idx)];
    const ls = light.sampleLi(
        ctx,
        u_light,
        swl,
        true,
        tex.evalAlphaCallback,
        @ptrCast(@constCast(&scene.textures)),
    );
    if (!ls.valid or !spec.specAnyNonzero(ls.L) or !(ls.pdf > 0.0) or !math.cfIsfinite(ls.pdf)) {
        return spec.specZero();
    }

    const wo = si.wo;
    const wi = ls.wi;
    var p_b: Float = 0.0;
    const abs_cos = Vec3.absDotNormal(wi, si.shading.n);
    const defer_pdf = ls.is_delta or
        bsdf.bxdf == .coated_diffuse or
        bsdf.bxdf == .coated_conductor;
    const f: SampledSpectrum = if (defer_pdf)
        bsdf.f(wo, wi, .radiance) * spec.specSplat(abs_cos)
    else
        bsdf.fAndPdf(wo, wi, .radiance, BxDFReflTransFlags.all, &p_b) * spec.specSplat(abs_cos);
    if (!spec.specAnyNonzero(f) or !specAllFinite(f)) return spec.specZero();

    if (!common.surfaceUnoccluded(
        scene,
        si.p,
        si.p_err,
        si.n,
        ls.p_light,
        ls.p_light_err,
        ls.n_light,
        si.time,
        ray_count,
    )) {
        return spec.specZero();
    }

    const p_l = sl.pmf * ls.pdf;
    if (!(p_l > 0.0) or !math.cfIsfinite(p_l)) return spec.specZero();

    if (ls.is_delta) {
        return common.misDirect(1, ls.L, f, p_l);
    }
    if (defer_pdf) {
        p_b = bsdf.pdf(wo, wi, .radiance, BxDFReflTransFlags.all);
    }
    const w_l = sampling.powerHeuristic(1, p_l, 1, p_b);
    return common.misDirect(w_l, ls.L, f, p_l);
}

fn pathLi(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd_in: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    _ = nvdb;
    var rd = rd_in;
    var L = spec.specZero();
    var beta = spec.specSplat(1.0);
    var depth: i32 = 0;
    var p_b: Float = 0.0;
    var eta_scale: Float = 1.0;
    var specular_bounce = false;
    var any_non_specular_bounces = false;
    var prev_intr_ctx = LightSampleContext{};

    while (true) {
        ray_count.* += 1;
        const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);

        const hit = maybe_hit orelse {
            for (scene.infinite_lights) |lid| {
                const light = &scene.lights[@intCast(lid)];
                const Le = light.le(rd.ray, swl);
                if (!spec.specAnyNonzero(Le)) continue;
                if (depth == 0 or specular_bounce) {
                    L = L + beta * Le;
                } else {
                    const l_pmf: Float = if (scene.light_sampler) |*ls| ls.pmf(prev_intr_ctx, lid) else 0.0;
                    const p_l = l_pmf * light.pdfLi(prev_intr_ctx, rd.ray.d, true);
                    const w_b = sampling.powerHeuristic(1, p_b, 1, p_l);
                    L = L + common.misEmission(beta, w_b, Le);
                }
            }
            break;
        };

        var si = hit.si;
        const t_hit = hit.t_hit;

        if (si.area_light_id >= 0 and @as(usize, @intCast(si.area_light_id)) < scene.lights.len) {
            const area_l = &scene.lights[@intCast(si.area_light_id)];
            const Le = area_l.lArea(
                si.p,
                si.n,
                si.uv,
                rd.ray.d.neg(),
                swl,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&scene.textures)),
            );
            if (spec.specAnyNonzero(Le)) {
                if (depth == 0 or specular_bounce) {
                    L = L + beta * Le;
                } else {
                    const l_pmf: Float = if (scene.light_sampler) |*ls| ls.pmf(prev_intr_ctx, si.area_light_id) else 0.0;
                    const p_l = l_pmf * area_l.pdfLi(prev_intr_ctx, rd.ray.d, true);
                    const w_b = sampling.powerHeuristic(1, p_b, 1, p_l);
                    L = L + common.misEmission(beta, w_b, Le);
                }
            }
        }

        if (scene.materials.isTransparent(si.material_id)) {
            specular_bounce = true;
            siSkipIntersection(&si, &rd, t_hit);
            continue;
        }
        maybeComputeSiDiffs(scene, rctx, &si, &rd, depth, visible_surf);
        // v4 Path uses only the surface BSDF, even for subsurface materials.
        var bsdf = scene.sampledBsdf(&si, swl, sampler, .radiance) orelse {
            specular_bounce = true;
            siSkipIntersection(&si, &rd, t_hit);
            continue;
        };

        if (depth == 0) {
            if (visible_surf) |vs| {
                vs.* = evalVisibleSurface(&si, &bsdf);
            }
        }

        if (rctx.regularize and any_non_specular_bounces) {
            bsdf.regularize();
        }

        const cur_depth = depth;
        depth += 1;
        if (cur_depth >= rctx.max_depth) break;

        if (bsdf.isNonSpecular()) {
            const Ld = pathSampleLd(scene, &si, &bsdf, swl, sampler, ray_count);
            if (spec.specAnyNonzero(Ld)) {
                L = L + beta * Ld;
            }
        }

        const wo = rd.ray.d.neg();
        const uc = sampler.get1D();
        const u_bsdf = sampler.get2D();
        const bs = bsdf.sampleFSwl(wo, uc, u_bsdf, .radiance, BxDFReflTransFlags.all, swl);
        if (!bs.valid or !(bs.pdf > 0.0) or !math.cfIsfinite(bs.pdf)) break;

        beta *= common.surfaceWeight(bs.f, Vec3.absDotNormal(bs.wi, si.shading.n), bs.pdf);
        p_b = if (bs.pdf_is_proportional)
            bsdf.pdf(wo, bs.wi, .radiance, BxDFReflTransFlags.all)
        else
            bs.pdf;
        specular_bounce = bs.flags.isSpecular();
        any_non_specular_bounces = any_non_specular_bounces or !specular_bounce;
        if (bs.flags.isTransmissive()) {
            eta_scale *= bs.eta * bs.eta;
        }
        prev_intr_ctx = LightSampleContext.fromSi(&si);

        rd = common.spawnRayDiff(&si, &rd, bs.wi, bs.flags, bs.eta);

        if (!spec.specAnyNonzero(beta) or !specAllFinite(beta)) break;

        const rr_beta = beta * spec.specSplat(eta_scale);
        const max_rr = spec.specMaxComp(rr_beta);
        if (max_rr < 1.0 and depth > 1) {
            const q = types.fmax(0.0, 1.0 - max_rr);
            if (sampler.get1D() < q) break;
            beta = beta / spec.specSplat(1.0 - q);
        }
    }

    return L;
}

pub fn integratePath(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    runRayIntegrator(scene, opts, pathLi, false, null, out_stats);
}

// ============================================================================
// 5. SimplePathIntegrator (Uniform Light Selection, allow_incomplete_pdf=false)
// ============================================================================

fn simplePathLi(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd_in: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    _ = nvdb;
    var rd = rd_in;
    var L = spec.specZero();
    var beta = spec.specSplat(1.0);
    var specular_bounce = true;
    var depth: i32 = 0;
    const sample_lights = rctx.sp_sample_lights;
    const sample_bsdf = rctx.sp_sample_bsdf;

    while (spec.specAnyNonzero(beta)) {
        ray_count.* += 1;
        const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);

        const hit = maybe_hit orelse {
            if (!sample_lights or specular_bounce) {
                for (scene.infinite_lights) |lid| {
                    const l = &scene.lights[@intCast(lid)];
                    L = L + beta * l.le(rd.ray, swl);
                }
            }
            break;
        };

        var si = hit.si;
        const t_hit = hit.t_hit;

        if ((!sample_lights or specular_bounce) and
            si.area_light_id >= 0 and @as(usize, @intCast(si.area_light_id)) < scene.lights.len)
        {
            const area_l = &scene.lights[@intCast(si.area_light_id)];
            const Le = area_l.lArea(
                si.p,
                si.n,
                si.uv,
                rd.ray.d.neg(),
                swl,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&scene.textures)),
            );
            L = L + beta * Le;
        }

        // Unlike Path, SimplePath counts an interface before skipping it.
        if (depth >= rctx.max_depth) break;
        maybeComputeSiDiffs(scene, rctx, &si, &rd, depth, visible_surf);
        depth += 1;
        const bsdf = scene.sampledBsdf(&si, swl, sampler, .radiance) orelse {
            specular_bounce = true;
            siSkipIntersection(&si, &rd, t_hit);
            continue;
        };

        const wo = rd.ray.d.neg();
        if (sample_lights and scene.lights.len > 0) {
            const u_sel = sampler.get1D();
            const n_lights: i32 = @intCast(scene.lights.len);
            const lid: i32 = @min(@as(i32, @intFromFloat(u_sel * @as(Float, @floatFromInt(n_lights)))), n_lights - 1);
            const pmf = lights.uniformLightPmf(n_lights);
            const u_light = sampler.get2D();
            const ctx = LightSampleContext.fromSi(&si);
            const ls = scene.lights[@intCast(lid)].sampleLi(
                ctx,
                u_light,
                swl,
                false,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&scene.textures)),
            );
            if (ls.valid and spec.specAnyNonzero(ls.L) and ls.pdf > 0.0 and math.cfIsfinite(ls.pdf)) {
                const wi = ls.wi;
                const f = bsdf.f(wo, wi, .radiance) * spec.specSplat(Vec3.absDotNormal(wi, si.shading.n));
                if (spec.specAnyNonzero(f) and
                    common.surfaceUnoccluded(
                        scene,
                        si.p,
                        si.p_err,
                        si.n,
                        ls.p_light,
                        ls.p_light_err,
                        ls.n_light,
                        si.time,
                        ray_count,
                    ))
                {
                    L = L + (beta * f * ls.L) / spec.specSplat(pmf * ls.pdf);
                }
            }
        }

        if (sample_bsdf) {
            const uc = sampler.get1D();
            const u_bsdf = sampler.get2D();
            const bs = bsdf.sampleFSwl(wo, uc, u_bsdf, .radiance, BxDFReflTransFlags.all, swl);
            if (!bs.valid or !(bs.pdf > 0.0) or !math.cfIsfinite(bs.pdf)) break;
            beta *= common.surfaceWeight(bs.f, Vec3.absDotNormal(bs.wi, si.shading.n), bs.pdf);
            specular_bounce = bs.flags.isSpecular();
            rd = rayDiffFromRay(vm.spawnRay(
                si.p,
                si.p_err,
                si.n,
                si.time,
                bs.wi,
                si.getMedium(bs.wi, rd.ray.medium_id),
            ));
        } else {
            var pdf: Float = undefined;
            var wi: Vec3 = undefined;
            const flags = bsdf.flags();
            if (flags.isReflective() and flags.isTransmissive()) {
                wi = sampling.sampleUniformSphere(sampler.get2D());
                pdf = sampling.uniformSpherePdf();
            } else {
                // Sample in world coordinates, then fold to the required side.
                wi = sampling.sampleUniformHemisphere(sampler.get2D());
                pdf = sampling.uniformHemispherePdf();
                if (flags.isReflective() and Vec3.dot(wo, si.n) * Vec3.dot(wi, si.n) < 0.0) {
                    wi = wi.neg();
                } else if (flags.isTransmissive() and Vec3.dot(wo, si.n) * Vec3.dot(wi, si.n) > 0.0) {
                    wi = wi.neg();
                }
            }
            beta = beta * (bsdf.f(wo, wi, .radiance) *
                spec.specSplat(Vec3.absDotNormal(wi, si.shading.n)) / spec.specSplat(pdf));
            specular_bounce = false;
            rd = rayDiffFromRay(vm.spawnRay(
                si.p,
                si.p_err,
                si.n,
                si.time,
                wi,
                si.getMedium(wi, rd.ray.medium_id),
            ));
        }

        if (!specAllFinite(beta)) break;
    }

    return L;
}

pub fn integrateSimplePath(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    runRayIntegrator(scene, opts, simplePathLi, false, null, out_stats);
}

// ============================================================================
// 6. SimpleVolPathIntegrator (terminateSecondary + Delta Tracking)
// ============================================================================

const SimpleVolTMajCtx = struct {
    rng: *PbrtRNG,
    rd: *RayDiff,
    L: *SampledSpectrum,
    beta: *Float,
    u_mode: Float,
    depth: *i32,
    max_depth: i32,
    scattered: bool,
    terminated: bool,
};

fn simpleVolpathTMajCb(
    st: *SimpleVolTMajCtx,
    p: Vec3,
    mp: MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    _ = T_maj;
    if (!(sigma_maj[0] > 0.0) or !math.cfIsfinite(sigma_maj[0])) {
        st.terminated = true;
        return false;
    }

    const p_absorb = types.fmax(0.0, mp.sigma_a[0] / sigma_maj[0]);
    const p_scatter = types.fmax(0.0, mp.sigma_s[0] / sigma_maj[0]);
    const p_null = types.fmax(0.0, 1.0 - p_absorb - p_scatter);
    const p_sum = p_absorb + p_scatter + p_null;
    if (!(p_sum > 0.0) or !math.cfIsfinite(p_sum)) {
        st.terminated = true;
        return false;
    }

    const um = st.u_mode * p_sum;
    const mode: i32 = if (um < p_absorb)
        0
    else if (um < p_absorb + p_scatter)
        1
    else if (p_null > 0.0)
        2
    else if (p_scatter > 0.0)
        1
    else
        0;

    if (mode == 0) {
        st.L.* = st.L.* + spec.specSplat(st.beta.*) * mp.Le;
        st.terminated = true;
        return false;
    } else if (mode == 1) {
        const cur_depth = st.depth.*;
        st.depth.* += 1;
        if (cur_depth >= st.max_depth) {
            st.terminated = true;
            return false;
        }
        const ux = st.rng.nextFloat();
        const uy = st.rng.nextFloat();
        const u_ph = Vec2.init(ux, uy);
        const wo = st.rd.ray.d.neg();
        var ph_pdf: Float = 0.0;
        const wi = sampling.sampleHg(wo, mp.g, u_ph, &ph_pdf);
        if (!(ph_pdf > 0.0) or !math.cfIsfinite(ph_pdf)) {
            st.terminated = true;
            return false;
        }
        // HG returns p == pdf; a second dot product would perturb throughput.
        st.rd.* = rayDiffFromRay(Ray.init(p, wi, st.rd.ray.time, st.rd.ray.medium_id));
        st.scattered = true;
        return false;
    } else {
        st.u_mode = st.rng.nextFloat();
        return true;
    }
}

fn simpleVolpathLi(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd_in: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    _ = nvdb;
    var rd = rd_in;
    var L = spec.specZero();
    var beta: Float = 1.0;
    var depth: i32 = 0;

    swl.terminateSecondary();

    while (true) {
        ray_count.* += 1;
        const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);

        var scattered = false;
        var terminated = false;
        if (rd.ray.medium_id >= 0) {
            if (scene.media.getConst(rd.ray.medium_id)) |med| {
                var rng = PbrtRNG.fromSampler(sampler);
                const t_max: Float = if (maybe_hit) |h| h.t_hit else types.inf;
                const u = sampler.get1D();
                const u_mode = sampler.get1D();

                var mctx = SimpleVolTMajCtx{
                    .rng = &rng,
                    .rd = &rd,
                    .L = &L,
                    .beta = &beta,
                    .u_mode = u_mode,
                    .depth = &depth,
                    .max_depth = rctx.max_depth,
                    .scattered = false,
                    .terminated = false,
                };
                _ = media.sampleTMaj(med, rd.ray, t_max, u, &rng, swl, &mctx, simpleVolpathTMajCb);
                scattered = mctx.scattered;
                terminated = mctx.terminated;
            }
        }

        if (terminated) return L;
        if (scattered) continue;

        const hit = maybe_hit orelse {
            for (scene.infinite_lights) |lid| {
                const l = &scene.lights[@intCast(lid)];
                L = L + spec.specSplat(beta) * l.le(rd.ray, swl);
            }
            return L;
        };

        var si = hit.si;
        const t_hit = hit.t_hit;

        if (si.area_light_id >= 0 and @as(usize, @intCast(si.area_light_id)) < scene.lights.len) {
            const area_l = &scene.lights[@intCast(si.area_light_id)];
            const Le = area_l.lArea(
                si.p,
                si.n,
                si.uv,
                rd.ray.d.neg(),
                swl,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&scene.textures)),
            );
            L = L + spec.specSplat(beta) * Le;
        }

        maybeComputeSiDiffs(scene, rctx, &si, &rd, depth, visible_surf);
        if (scene.sampledBsdf(&si, swl, sampler, .radiance)) |bsdf| {
            // A black emitter can have a BSDF without a valid scattering sample.
            const uc = sampler.get1D();
            const u = sampler.get2D();
            const bs = bsdf.sampleFSwl(rd.ray.d.neg(), uc, u, .radiance, BxDFReflTransFlags.all, swl);
            if (bs.valid) rctx.surface_scattering.?.store(true, .monotonic);
            break;
        }
        siSkipIntersection(&si, &rd, t_hit);
    }

    return L;
}

pub const SimpleVolPathError = error{ UnsupportedSimpleVolPathLight, UnsupportedSurfaceScattering };

pub fn integrateSimpleVolPath(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) SimpleVolPathError!void {
    errdefer if (out_stats) |stats| {
        stats.* = .{};
    };
    for (scene.lights) |*light| {
        if (light.isDelta()) return error.UnsupportedSimpleVolPathLight;
    }
    var surface_scattering = std.atomic.Value(bool).init(false);
    runRayIntegrator(scene, opts, simpleVolpathLi, false, &surface_scattering, out_stats);
    if (surface_scattering.load(.monotonic)) return error.UnsupportedSurfaceScattering;
}

// ============================================================================
// 7. AOIntegrator (Ambient Occlusion with Color-Space Illuminant)
// ============================================================================

fn aoLi(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd_in: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    _ = nvdb;
    _ = visible_surf;
    var rd = rd_in;

    while (true) {
        ray_count.* += 1;
        const hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash) orelse
            return spec.specZero();

        var si = hit.si;
        // Only mix resolution calls GetBSDF in AO. Ordinary surfaces leave
        // the sampler and active wavelengths unchanged, even with --force-diffuse.
        if (scene.materials.isInterface(si.material_id)) {
            siSkipIntersection(&si, &rd, hit.t_hit);
            continue;
        }
        if (scene.materials.isMix(si.material_id)) {
            maybeComputeSiDiffs(scene, rctx, &si, &rd, 0, null);
            if (scene.sampledBsdf(&si, swl, sampler, .radiance) == null) {
                siSkipIntersection(&si, &rd, hit.t_hit);
                continue;
            }
        }

        // True geometric normal (not shading normal), matching pbrt-v4 AOIntegrator
        const n = if (Vec3.dotNormal(rd.ray.d, si.n) > 0) si.n.neg() else si.n;
        const u = sampler.get2D();
        var wi_local: Vec3 = undefined;
        var pdf: Float = undefined;
        if (rctx.ao_cos_sample) {
            wi_local = sampling.sampleCosineHemisphere(u);
            pdf = sampling.cosineHemispherePdf(math.cfFabs(wi_local.z));
        } else {
            wi_local = sampling.sampleUniformHemisphere(u);
            pdf = sampling.uniformHemispherePdf();
        }
        if (!(pdf > 0.0) or !math.cfIsfinite(pdf)) return spec.specZero();

        const f = Frame.fromZ(n);
        const wi = f.fromLocal(wi_local);

        const ao_ray = vm.spawnRay(si.p, si.p_err, si.n, si.time, wi, -1);
        ray_count.* += 1;
        if (!scene.intersectPAlpha(ao_ray, rctx.ao_max_dist, shapes.alpha_u_hash)) {
            const cos_w = Vec3.dotNormal(wi, n);
            const ill = spec.illuminantSample(rctx.ao_space, swl);
            // Keep v4's rounding at each spectral product and the final division.
            return (spec.specSplat(rctx.ao_illum_scale) * ill * spec.specSplat(cos_w)) /
                spec.specSplat(types.pi * pdf);
        }
        return spec.specZero();
    }
}

pub fn integrateAO(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    runRayIntegrator(scene, opts, aoLi, true, null, out_stats);
}

// ============================================================================
// 8. RandomWalkIntegrator (Exact Iterative pbrt-v4 Uniform-Sphere Random Walk)
// ============================================================================

const RandomWalkStep = struct { emitted: SampledSpectrum, fcos: SampledSpectrum };

// LiRandomWalk returns from the last bounce first. Dividing the weighted
// incident radiance by the PDF preserves v4's rounding at each vertex.
fn randomWalkUnwind(steps: []const RandomWalkStep, tail: SampledSpectrum) SampledSpectrum {
    const pdf = spec.specSplat(sampling.uniformSpherePdf());
    var L = tail;
    var i = steps.len;
    while (i > 0) {
        i -= 1;
        L = steps[i].emitted + (steps[i].fcos * L) / pdf;
    }
    return L;
}

test "Random walk unwinds scattering and emission in return order" {
    // Forward throughput gives the float below 11.5 in both precisions.
    const pdf = sampling.uniformSpherePdf();
    const steps = [_]RandomWalkStep{
        .{ .emitted = spec.specSplat(0.125), .fcos = spec.specSplat(13 * pdf) },
        .{ .emitted = spec.specSplat(0.375), .fcos = spec.specSplat(0.5 * pdf) },
    };
    const tail = spec.specSplat(1);
    try std.testing.expectEqual(@as(Float, 1), randomWalkUnwind(&.{}, tail)[0]);
    try std.testing.expectEqual(@as(Float, 11.5), randomWalkUnwind(&steps, tail)[0]);
}

fn randomWalkLi(
    scene: *const sc.Scene,
    rctx: *const RayTileCtx,
    rd_in: RayDiff,
    swl: *SampledWavelengths,
    sampler: *sampling.Sampler,
    visible_surf: ?*fc.VisibleSurface,
    nvdb: ?*TileNvdbCache,
    ray_count: *i64,
) SampledSpectrum {
    _ = nvdb;
    var rd = rd_in;
    // Keep common paths on the stack and grow only for actual long walks.
    var local: [16]RandomWalkStep = undefined;
    var steps: []RandomWalkStep = &local;
    defer if (steps.ptr != local[0..].ptr) scene.allocator.free(steps);
    var L: SampledSpectrum = undefined;
    var depth: i32 = 0;

    while (true) {
        L = spec.specZero();
        ray_count.* += 1;
        const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);
        const hit = maybe_hit orelse {
            for (scene.infinite_lights) |lid| {
                const l = &scene.lights[@intCast(lid)];
                L += l.le(rd.ray, swl);
            }
            break;
        };

        var si = hit.si;
        const wo = rd.ray.d.neg();
        if (si.area_light_id >= 0 and @as(usize, @intCast(si.area_light_id)) < scene.lights.len) {
            const area_l = &scene.lights[@intCast(si.area_light_id)];
            L = area_l.lArea(
                si.p,
                si.n,
                si.uv,
                wo,
                swl,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&scene.textures)),
            );
        }
        if (depth >= rctx.max_depth) break;

        maybeComputeSiDiffs(scene, rctx, &si, &rd, depth, visible_surf);
        const bsdf = scene.sampledBsdf(&si, swl, sampler, .radiance) orelse break;

        const wp = sampling.sampleUniformSphere(sampler.get2D());
        const fcos = bsdf.f(wo, wp, .radiance) * spec.specSplat(Vec3.absDotNormal(wp, si.shading.n));
        if (!spec.specAnyNonzero(fcos) or !specAllFinite(fcos)) break;

        if (steps.len == @as(usize, @intCast(depth))) {
            const next = scene.allocator.alloc(RandomWalkStep, 2 * steps.len) catch {
                @import("../sys/fs.zig").writeStderr("Random walk exceeds available memory\n");
                std.process.exit(1);
            };
            @memcpy(next[0..steps.len], steps);
            if (steps.ptr != local[0..].ptr) scene.allocator.free(steps);
            steps = next;
        }
        steps[@intCast(depth)] = .{ .emitted = L, .fcos = fcos };
        depth += 1;
        rd = rayDiffFromRay(vm.spawnRay(
            si.p,
            si.p_err,
            si.n,
            si.time,
            wp,
            si.getMedium(wp, rd.ray.medium_id),
        ));
    }

    return randomWalkUnwind(steps[0..@intCast(depth)], L);
}

pub fn integrateRandomWalk(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    runRayIntegrator(scene, opts, randomWalkLi, false, null, out_stats);
}

// ============================================================================
// Unit Tests (All 6 Integrators, RGB/GBuffer/Spectral, Media, BSSRDF, Zero-Leak)
// ============================================================================

const FilmCheckSummary = struct {
    n_pixels: usize = 0,
    n_positive: usize = 0,
    mean_lum: f64 = 0.0,
};

fn verifyFilmFinitePositive(film: *const fc.Film, splat_scale: Float) !FilmCheckSummary {
    const t = std.testing;
    const pb = film.pixel_bounds;
    var summary = FilmCheckSummary{};
    var lum_sum: f64 = 0.0;

    var py = pb.pmin.y;
    while (py < pb.pmax.y) : (py += 1) {
        var px = pb.pmin.x;
        while (px < pb.pmax.x) : (px += 1) {
            const rgb = film.getPixelRgb(Point2i.init(px, py), splat_scale);
            try t.expect(math.cfIsfinite(rgb.x) and !math.cfIsnan(rgb.x));
            try t.expect(math.cfIsfinite(rgb.y) and !math.cfIsnan(rgb.y));
            try t.expect(math.cfIsfinite(rgb.z) and !math.cfIsnan(rgb.z));
            const lum: f64 = 0.2126 * @as(f64, @floatCast(rgb.x)) +
                0.7152 * @as(f64, @floatCast(rgb.y)) +
                0.0722 * @as(f64, @floatCast(rgb.z));
            if (lum > 1e-6) summary.n_positive += 1;
            lum_sum += lum;
            summary.n_pixels += 1;
        }
    }
    if (summary.n_pixels > 0) {
        summary.mean_lum = lum_sum / @as(f64, @floatFromInt(summary.n_pixels));
    }
    try t.expect(summary.n_positive > 0);
    try t.expect(summary.mean_lum > 0.0);
    return summary;
}

const cornell_box_pbrt =
    \\LookAt 0 0 -4.5  0 0 0  0 1 0
    \\Camera "perspective" "float fov" [ 40 ]
    \\Sampler "zsobol" "integer pixelsamples" [ 8 ]
    \\PixelFilter "gaussian" "float xradius" [ 1.5 ] "float yradius" [ 1.5 ]
    \\Film "rgb" "integer xresolution" [ 16 ] "integer yresolution" [ 16 ]
    \\Integrator "volpath" "integer maxdepth" [ 5 ] "bool regularize" [ true ]
    \\
    \\WorldBegin
    \\
    \\# Overhead area light
    \\AttributeBegin
    \\    AreaLightSource "diffuse" "rgb L" [ 15 15 15 ] "bool twosided" [ true ]
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\        "point3 P" [ -0.6 1.45 -0.6  0.6 1.45 -0.6  0.6 1.45 0.6  -0.6 1.45 0.6 ]
    \\AttributeEnd
    \\
    \\# Floor (y = -1.5)
    \\AttributeBegin
    \\    Material "diffuse" "rgb reflectance" [ 0.72 0.72 0.72 ]
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\        "point3 P" [ -1.5 -1.5 -1.5  1.5 -1.5 -1.5  1.5 -1.5 1.5  -1.5 -1.5 1.5 ]
    \\AttributeEnd
    \\
    \\# Ceiling (y = 1.5)
    \\AttributeBegin
    \\    Material "diffuse" "rgb reflectance" [ 0.72 0.72 0.72 ]
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 2 1  0 3 2 ]
    \\        "point3 P" [ -1.5 1.5 -1.5  1.5 1.5 -1.5  1.5 1.5 1.5  -1.5 1.5 1.5 ]
    \\AttributeEnd
    \\
    \\# Back wall (z = 1.5)
    \\AttributeBegin
    \\    Material "diffuse" "rgb reflectance" [ 0.72 0.72 0.72 ]
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\        "point3 P" [ -1.5 -1.5 1.5  1.5 -1.5 1.5  1.5 1.5 1.5  -1.5 1.5 1.5 ]
    \\AttributeEnd
    \\
    \\# Left red wall (x = -1.5)
    \\AttributeBegin
    \\    Material "diffuse" "rgb reflectance" [ 0.65 0.08 0.08 ]
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\        "point3 P" [ -1.5 -1.5 -1.5  -1.5 -1.5 1.5  -1.5 1.5 1.5  -1.5 1.5 -1.5 ]
    \\AttributeEnd
    \\
    \\# Right green wall (x = 1.5)
    \\AttributeBegin
    \\    Material "diffuse" "rgb reflectance" [ 0.12 0.55 0.12 ]
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 2 1  0 3 2 ]
    \\        "point3 P" [ 1.5 -1.5 -1.5  1.5 -1.5 1.5  1.5 1.5 1.5  1.5 1.5 -1.5 ]
    \\AttributeEnd
    \\
    \\# Center diffuse sphere
    \\AttributeBegin
    \\    Translate -0.45 -0.9 0.2
    \\    Material "coateddiffuse" "rgb reflectance" [ 0.75 0.65 0.55 ] "float roughness" [ 0.1 ]
    \\    Shape "sphere" "float radius" [ 0.55 ]
    \\AttributeEnd
    \\
    \\# Specular glass sphere (tests specular ray-diff propagation & transmissive eta_scale)
    \\AttributeBegin
    \\    Translate 0.55 -0.95 -0.2
    \\    Material "dielectric" "float eta" [ 1.5 ]
    \\    Shape "sphere" "float radius" [ 0.48 ]
    \\AttributeEnd
;

test "Cornell box: VolPath, Path, SimplePath (all modes), AO (cos & uniform), and RandomWalk" {
    const t = std.testing;
    const alloc = t.allocator;
    const opts = sc.SceneOverrides{ .quiet = true, .n_threads = 2 };

    var perr: sc.ParseError = .{};
    var scene = try sc.loadSceneString(alloc, cornell_box_pbrt, "cornell.pbrt", opts, &perr);
    defer scene.deinit();

    // 1. VolPath
    var st_vp = common.RenderStats{};
    integrateVolPath(&scene, &opts, &st_vp);
    try t.expect(st_vp.total_rays > 0);
    try t.expectEqual(@as(i64, 16 * 16 * 8), st_vp.samples_completed);
    try t.expectApproxEqRel(@as(Float, 1.0 / 8.0), st_vp.splat_scale, 1e-6);
    const sum_vp = try verifyFilmFinitePositive(scene.film, st_vp.splat_scale);

    // 2. Path (should converge to similar luminance as VolPath in vacuum)
    scene.film.reset();
    var st_p = common.RenderStats{};
    integratePath(&scene, &opts, &st_p);
    try t.expect(st_p.total_rays > 0);
    const sum_p = try verifyFilmFinitePositive(scene.film, st_p.splat_scale);
    try t.expect(sum_p.mean_lum > sum_vp.mean_lum * 0.4 and sum_p.mean_lum < sum_vp.mean_lum * 2.5);

    // 3a. SimplePath (sample_lights=true, sample_bsdf=true)
    scene.film.reset();
    scene.integrator.sample_lights = true;
    scene.integrator.sample_bsdf = true;
    var st_sp1 = common.RenderStats{};
    integrateSimplePath(&scene, &opts, &st_sp1);
    try t.expect(st_sp1.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_sp1.splat_scale);

    // 3b. SimplePath (sample_lights=true, sample_bsdf=false -> uniform hemisphere/sphere bounce)
    scene.film.reset();
    scene.integrator.sample_lights = true;
    scene.integrator.sample_bsdf = false;
    var st_sp2 = common.RenderStats{};
    integrateSimplePath(&scene, &opts, &st_sp2);
    try t.expect(st_sp2.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_sp2.splat_scale);

    // 3c. SimplePath (sample_lights=false, sample_bsdf=true)
    scene.film.reset();
    scene.integrator.sample_lights = false;
    scene.integrator.sample_bsdf = true;
    var st_sp3 = common.RenderStats{};
    integrateSimplePath(&scene, &opts, &st_sp3);
    try t.expect(st_sp3.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_sp3.splat_scale);

    // 4. RandomWalk
    scene.film.reset();
    var st_rw = common.RenderStats{};
    integrateRandomWalk(&scene, &opts, &st_rw);
    try t.expect(st_rw.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_rw.splat_scale);

    // 5. AO (cosine-weighted & uniform hemisphere) on open sphere + floor scene
    const ao_pbrt =
        \\LookAt 0 1.2 -4.0  0 0.3 0  0 1 0
        \\Camera "perspective" "float fov" [ 40 ]
        \\Sampler "independent" "integer pixelsamples" [ 8 ]
        \\Film "rgb" "integer xresolution" [ 12 ] "integer yresolution" [ 12 ]
        \\Integrator "ambientocclusion" "bool cossample" [ true ] "float maxdistance" [ 2.0 ]
        \\WorldBegin
        \\    Material "diffuse" "rgb reflectance" [ 0.8 0.8 0.8 ]
        \\    Shape "trianglemesh"
        \\        "integer indices" [ 0 1 2  0 2 3 ]
        \\        "point3 P" [ -4 0 -4  4 0 -4  4 0 4  -4 0 4 ]
        \\    AttributeBegin
        \\        Translate 0 0.6 0
        \\        Shape "sphere" "float radius" [ 0.6 ]
        \\    AttributeEnd
    ;
    var ao_scene = try sc.loadSceneString(alloc, ao_pbrt, "ao.pbrt", opts, &perr);
    defer ao_scene.deinit();

    var st_ao1 = common.RenderStats{};
    integrateAO(&ao_scene, &opts, &st_ao1);
    try t.expect(st_ao1.total_rays > 0);
    _ = try verifyFilmFinitePositive(ao_scene.film, st_ao1.splat_scale);

    ao_scene.film.reset();
    ao_scene.integrator.ao_cos_sample = false;
    var st_ao2 = common.RenderStats{};
    integrateAO(&ao_scene, &opts, &st_ao2);
    try t.expect(st_ao2.total_rays > 0);
    _ = try verifyFilmFinitePositive(ao_scene.film, st_ao2.splat_scale);
}

test "Participating media & emissive volume: VolPath and SimpleVolPath" {
    const t = std.testing;
    const alloc = t.allocator;
    const opts = sc.SceneOverrides{ .quiet = true, .n_threads = 2 };

    const vol_pbrt =
        \\LookAt 0 0 -4.5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Sampler "zsobol" "integer pixelsamples" [ 8 ]
        \\Film "rgb" "integer xresolution" [ 14 ] "integer yresolution" [ 14 ]
        \\Integrator "volpath" "integer maxdepth" [ 5 ]
        \\
        \\WorldBegin
        \\
        \\MakeNamedMedium "glowcloud" "string type" "homogeneous"
        \\    "rgb sigma_a" [ 0.25 0.2 0.15 ]
        \\    "rgb sigma_s" [ 0.6 0.6 0.6 ]
        \\    "rgb Le" [ 1.2 0.7 0.3 ]
        \\    "float lescale" [ 1.0 ]
        \\    "float g" [ 0.3 ]
        \\
        \\LightSource "infinite" "rgb L" [ 0.25 0.3 0.4 ]
        \\LightSource "point" "point3 from" [ 2.0 2.0 -1.0 ] "rgb I" [ 20 20 20 ]
        \\
        \\# Transparent medium boundary sphere containing glowing scattering cloud
        \\AttributeBegin
        \\    MediumInterface "glowcloud" ""
        \\    Material "interface"
        \\    Shape "sphere" "float radius" [ 1.3 ]
        \\AttributeEnd
        \\
        \\# Opaque diffuse core inside the medium
        \\AttributeBegin
        \\    Material "diffuse" "rgb reflectance" [ 0.7 0.7 0.7 ]
        \\    Shape "sphere" "float radius" [ 0.45 ]
        \\AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var scene = try sc.loadSceneString(alloc, vol_pbrt, "volume.pbrt", opts, &perr);
    defer scene.deinit();

    // 1. VolPath with scattering, emission, transparent interface & volumetric shadow rays
    var st_vp = common.RenderStats{};
    integrateVolPath(&scene, &opts, &st_vp);
    try t.expect(st_vp.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_vp.splat_scale);

    // 2. The point light makes this scene invalid for SimpleVolPath.
    scene.film.reset();
    var st_svp = common.RenderStats{};
    try t.expectError(error.UnsupportedSimpleVolPathLight, integrateSimpleVolPath(&scene, &opts, &st_svp));
    try t.expectEqual(@as(i64, 0), st_svp.samples_completed);
}

test "GBufferFilm, SpectralFilm, TabulatedBSSRDF subsurface, MixMaterial & spp_override" {
    const t = std.testing;
    const alloc = t.allocator;
    const opts = sc.SceneOverrides{ .quiet = true, .n_threads = 2 };

    // 1. GBufferFilm + Subsurface (BSSRDF) + MixMaterial + procedural texture (exercises ray diffs)
    const gbuf_sub_pbrt =
        \\LookAt 0 0 -3.5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 40 ]
        \\Sampler "stratified" "integer xsamples" [ 2 ] "integer ysamples" [ 2 ]
        \\Film "gbuffer" "integer xresolution" [ 10 ] "integer yresolution" [ 10 ]
        \\Integrator "volpath" "integer maxdepth" [ 4 ] "bool regularize" [ true ]
        \\
        \\WorldBegin
        \\
        \\LightSource "infinite" "rgb L" [ 1.0 0.95 0.9 ]
        \\LightSource "point" "point3 from" [ 1.5 2.0 -2.0 ] "rgb I" [ 25 25 25 ]
        \\
        \\Texture "chk" "spectrum" "checkerboard" "rgb tex1" [ 0.8 0.2 0.2 ] "rgb tex2" [ 0.2 0.2 0.8 ]
        \\MakeNamedMaterial "mat_sub" "string type" "subsurface" "string name" "Wholemilk" "float scale" [ 10.0 ]
        \\MakeNamedMaterial "mat_dif" "string type" "diffuse" "texture reflectance" "chk"
        \\
        \\AttributeBegin
        \\    Material "mix" "string materials" [ "mat_sub" "mat_dif" ] "float amount" [ 0.5 ]
        \\    Shape "sphere" "float radius" [ 1.0 ]
        \\AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var gscene = try sc.loadSceneString(alloc, gbuf_sub_pbrt, "gbuf_sub.pbrt", opts, &perr);
    defer gscene.deinit();

    // Test runtime spp_override (triggers temporary prototype stratified sampler path)
    const ovr_opts = sc.SceneOverrides{ .quiet = true, .n_threads = 2, .spp_override = 6 };
    var st_g = common.RenderStats{};
    integrateVolPath(&gscene, &ovr_opts, &st_g);
    try t.expectEqual(@as(i64, 10 * 10 * 6), st_g.samples_completed);
    _ = try verifyFilmFinitePositive(gscene.film, st_g.splat_scale);

    // Verify GBuffer visible surface channels populated at center pixel (5, 5)
    const center_gpx = &gscene.film.gbuf_pixels[5 * 10 + 5];
    try t.expect(center_gpx.gbuffer_weight_sum > 0.0);
    try t.expect(center_gpx.n_sum.lenSq() > 0.0);
    try t.expect(center_gpx.albedo_sum[0] + center_gpx.albedo_sum[1] + center_gpx.albedo_sum[2] > 0.0);

    // Also run Path on the same scene (uses surface BSDF only on subsurface)
    gscene.film.reset();
    var st_gp = common.RenderStats{};
    integratePath(&gscene, &opts, &st_gp);
    _ = try verifyFilmFinitePositive(gscene.film, st_gp.splat_scale);

    // 2. SpectralFilm with VolPath
    const spec_pbrt =
        \\LookAt 0 0 -3.5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 40 ]
        \\Sampler "sobol" "integer pixelsamples" [ 4 ]
        \\Film "spectral" "integer xresolution" [ 8 ] "integer yresolution" [ 8 ] "integer nbuckets" [ 8 ]
        \\Integrator "volpath" "integer maxdepth" [ 3 ]
        \\WorldBegin
        \\    LightSource "infinite" "rgb L" [ 0.8 0.9 1.0 ]
        \\    Material "diffuse" "rgb reflectance" [ 0.6 0.4 0.3 ]
        \\    Shape "sphere" "float radius" [ 1.0 ]
    ;
    var sscene = try sc.loadSceneString(alloc, spec_pbrt, "spec.pbrt", opts, &perr);
    defer sscene.deinit();

    var st_s = common.RenderStats{};
    integrateVolPath(&sscene, &opts, &st_s);
    _ = try verifyFilmFinitePositive(sscene.film, st_s.splat_scale);
    var total_bucket_w: f64 = 0.0;
    for (sscene.film.bucket_weights) |*bw| {
        total_bucket_w += types.u64ToF64(bw.load(.monotonic));
    }
    try t.expect(total_bucket_w > 0.0);
}

fn buildTestNvdbGrid(allocator: std.mem.Allocator, grid_name: []const u8, fill_val: f32) !nanovdb.NanoVdbGrid {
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

    // Map world [-1.75, 1.75]^3 to index [0, 7]^3: worldToIndex(p) = 2 * (p - (-1.75))
    std.mem.writeInt(u32, raw[332 + 0 * 4 ..][0..4], @bitCast(@as(f32, 2.0)), .little);
    std.mem.writeInt(u32, raw[332 + 4 * 4 ..][0..4], @bitCast(@as(f32, 2.0)), .little);
    std.mem.writeInt(u32, raw[332 + 8 * 4 ..][0..4], @bitCast(@as(f32, 2.0)), .little);
    for (0..3) |c| {
        std.mem.writeInt(u32, raw[368 + c * 4 ..][0..4], @bitCast(@as(f32, -1.75)), .little);
        std.mem.writeInt(u64, raw[560 + c * 8 ..][0..8], @bitCast(@as(f64, -1.75)), .little);
        std.mem.writeInt(u64, raw[584 + c * 8 ..][0..8], @bitCast(@as(f64, 1.75)), .little);
    }
    std.mem.writeInt(u32, raw[636..640], @backingInt(nanovdb.NvdbGridType.float), .little);
    std.mem.writeInt(u64, raw[696..704], 64, .little);

    for (0..3) |c| {
        std.mem.writeInt(i32, raw[root_off + c * 4 ..][0..4], 0, .little);
        std.mem.writeInt(i32, raw[root_off + 12 + c * 4 ..][0..4], 7, .little);
    }
    std.mem.writeInt(u32, raw[root_off + 24 ..][0..4], 1, .little);
    std.mem.writeInt(u32, raw[root_off + 28 ..][0..4], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, raw[root_off + 32 ..][0..4], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, raw[root_off + 36 ..][0..4], @bitCast(fill_val), .little);

    const tile_off = root_off + 64;
    std.mem.writeInt(u64, raw[tile_off..][0..8], 0, .little);
    std.mem.writeInt(i64, raw[tile_off + 8 ..][0..8], @intCast(upper_off - root_off), .little);

    std.mem.writeInt(u64, raw[upper_off + 4128 ..][0..8], 1, .little);
    std.mem.writeInt(i64, raw[upper_off + 8256 ..][0..8], @intCast(lower_off - upper_off), .little);

    std.mem.writeInt(u64, raw[lower_off + 544 ..][0..8], 1, .little);
    std.mem.writeInt(i64, raw[lower_off + 1088 ..][0..8], @intCast(leaf_off - lower_off), .little);

    raw[leaf_off + 15] = 2; // has minmax
    std.mem.writeInt(u32, raw[leaf_off + 84 ..][0..4], @bitCast(fill_val), .little);
    for (0..512) |vidx| {
        std.mem.writeInt(u32, raw[leaf_off + 96 + vidx * 4 ..][0..4], @bitCast(fill_val), .little);
    }

    return nanovdb.NanoVdbGrid.loadMem(allocator, raw, grid_name);
}

test "NanoVdbMedium VolPath fast paths (sampleTMajVolpath + sampleTMajShadow + emissive temperature)" {
    const t = std.testing;
    const alloc = t.allocator;
    const opts = sc.SceneOverrides{ .quiet = true, .n_threads = 2 };

    const nvdb_scene_pbrt =
        \\LookAt 0 0 -4.5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Sampler "zsobol" "integer pixelsamples" [ 8 ]
        \\Film "rgb" "integer xresolution" [ 12 ] "integer yresolution" [ 12 ]
        \\Integrator "volpath" "integer maxdepth" [ 4 ]
        \\WorldBegin
        \\    MakeNamedMedium "nvdb_vol" "string type" "homogeneous" "rgb sigma_a" [ 0.1 0.1 0.1 ] "rgb sigma_s" [ 0.1 0.1 0.1 ]
        \\    LightSource "infinite" "rgb L" [ 0.2 0.25 0.3 ]
        \\    AttributeBegin
        \\        MediumInterface "nvdb_vol" ""
        \\        Material "interface"
        \\        Shape "sphere" "float radius" [ 1.4 ]
        \\    AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var scene = try sc.loadSceneString(alloc, nvdb_scene_pbrt, "nvdb_vol.pbrt", opts, &perr);
    defer scene.deinit();

    // Swap placeholder medium 0 with a real in-memory emissive NanoVdbMedium (density + temperature)
    try t.expectEqual(@as(usize, 1), scene.media.len());
    const nv_med = blk: {
        var dg = try buildTestNvdbGrid(alloc, "density", 1.0);
        var dg_owned = true;
        errdefer if (dg_owned) dg.deinit(alloc);
        var tg = try buildTestNvdbGrid(alloc, "temperature", 2500.0);
        var tg_owned = true;
        errdefer if (tg_owned) tg.deinit(alloc);

        // initNanoVdbOwned transfers ownership of dg & tg on success; only cleans up its own allocations on error.
        dg_owned = false;
        tg_owned = false;
        break :blk try media.Medium.initNanoVdbOwned(alloc, dg, tg, .{
            .sigma_a = media.SpecParam.constant(0.3),
            .sigma_s = media.SpecParam.constant(0.7),
            .sigma_scale = 1.0,
            .g = 0.25,
            .le_scale = 2.0,
            .temperature_offset = 0.0,
            .temperature_scale = 1.0,
        });
    };
    scene.media.items.items[0].deinit(alloc);
    scene.media.items.items[0] = nv_med;

    var st_vp = common.RenderStats{};
    integrateVolPath(&scene, &opts, &st_vp);
    try t.expect(st_vp.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_vp.splat_scale);

    scene.film.reset();
    var st_svp = common.RenderStats{};
    try integrateSimpleVolPath(&scene, &opts, &st_svp);
    try t.expect(st_svp.total_rays > 0);
    _ = try verifyFilmFinitePositive(scene.film, st_svp.splat_scale);
}
