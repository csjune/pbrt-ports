// zig/src/integrators/wavefront.zig — Zero-CRT Pure Zig 0.17.1 CPU Tiled Wavefront Path Integrator.
//
// Ported faithfully from c/src/integrators/wavefront.c (dual FP32 & FP64).
//
// Architecture & Parity:
//   - v4o-class L2-cache-hot per-tile SoA wavefront queues (ZERO cross-thread queue
//     contention, ZERO atomic queue counters, ZERO heap allocations inside render loop).
//   - Per-worker reusable single-slab 64B-aligned TileWavefrontState.
//   - All 7 SoA queues:
//       1. Double-buffered RayQueue (ray_q[0] / ray_q[1])
//       2. EscapedRayQueue (#557-safe local r_l_light MIS, allow_incomplete_pdf = true)
//       3. HitAreaLightQueue (exact depth==0 || specular_bounce vs MIS)
//       4. MediumSampleQueue + MediumScatterQueue (#574/#572 preserved depth & last-depth
//          emission routing, #535 zero-PDF / zero-T_maj[0] NaN guards, NanoVDB achromatic
//          delta-tracking fast path + generic sampleTMaj, HG phase NEE & scatter)
//       5. MaterialEvalQueue (counting-sorted/bucketed by MaterialKind for coherent
//          instruction cache & branch prediction; interface pass-through without incrementing
//          depth; BSDF.regularize(); NEE; BSDF bounce + RR; specular ray-diff propagation)
//       6. SubsurfaceScatterQueue (exact 100x64 TabulatedBSSRDF probe sampling + hero-wavelength
//          4-channel r_u MIS + reservoir PDF separation + exit NEE + Sw NormalizedFresnel)
//       7. ShadowRayQueue (fast opaque accel.intersectP when !has_media && !has_interface,
//          else NanoVDB achromatic ratio-tracking fast path + generic volumetric ratio-tracking
//          transmittance with hero-wavelength tr_r_u / tr_r_l MIS & transparent interface skipping)
//   - Full RGBFilm (lock-free disjoint-tile accumulation) / GBufferFilm (VisibleSurface) /
//     SpectralFilm support, and both BVH & KdTree accelerators.
const std = @import("std");
const types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const nanovdb = @import("../codec/nanovdb.zig");
const vm = @import("../core/vecmath.zig");
const Transform = @import("../core/transform.zig").Transform;
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const bxdf = @import("../core/bxdf.zig");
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
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;
const PbrtRNG = vm.PbrtRNG;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const BxDFFlags = bxdf.BxDFFlags;
const BxDFReflTransFlags = bxdf.BxDFReflTransFlags;
const MaterialKind = mat_mod.MaterialKind;
const TabulatedBSSRDF = bssrdf_mod.TabulatedBSSRDF;
const LightSampleContext = lights.LightSampleContext;

// ============================================================================
// 1. Configuration Constants, Flags & Sampler Helpers
// ============================================================================

const wf_mat_kind_count: usize = 12; // MaterialKind.none (0) .. MaterialKind.mix (11)
comptime {
    std.debug.assert(@backingInt(MaterialKind.mix) + 1 == wf_mat_kind_count);
}

const wf_shadow_eps: Float = common.shadow_eps;
const wf_max_batch_cap: i32 = 4096;

const wf_flag_specular: u8 = 1 << 0;
const wf_flag_any_non_spec: u8 = 1 << 1;
const wf_flag_has_diffs: u8 = 1 << 2;

const WfRaySamples = struct {
    direct_uc: Float = 0.0,
    direct_u: Vec2 = .{},
    indirect_uc: Float = 0.0,
    indirect_u: Vec2 = .{},
    indirect_rr: Float = 0.0,
};

const WfSssSamples = struct {
    probe_uc: Float = 0.0,
    probe_u: Vec2 = .{},
    direct_uc: Float = 0.0,
    direct_u: Vec2 = .{},
    indirect_u: Vec2 = .{},
    indirect_rr: Float = 0.0,
};

inline fn sampleDimBase(depth: i32, has_subsurface: bool) i32 {
    return 6 + (if (has_subsurface) @as(i32, 14) else @as(i32, 7)) * depth;
}

inline fn genRaySamples(
    sampler: *sampling.Sampler,
    p_pixel: Point2i,
    sample_idx: i32,
    depth: i32,
    has_subsurface: bool,
) WfRaySamples {
    sampler.startPixel(p_pixel, sample_idx, sampleDimBase(depth, has_subsurface));
    const direct_uc = sampler.get1D();
    const direct_u = sampler.get2D();
    const indirect_uc = sampler.get1D();
    const indirect_u = sampler.get2D();
    const indirect_rr = sampler.get1D();
    return .{
        .direct_uc = direct_uc,
        .direct_u = direct_u,
        .indirect_uc = indirect_uc,
        .indirect_u = indirect_u,
        .indirect_rr = indirect_rr,
    };
}

inline fn genSssSamples(
    sampler: *sampling.Sampler,
    p_pixel: Point2i,
    sample_idx: i32,
    depth: i32,
) WfSssSamples {
    // Subsurface dimensions immediately follow the 7 primary bounce dimensions.
    sampler.startPixel(p_pixel, sample_idx, sampleDimBase(depth, true) + 7);
    const probe_uc = sampler.get1D();
    const probe_u = sampler.get2D();
    const direct_uc = sampler.get1D();
    const direct_u = sampler.get2D();
    const indirect_u = sampler.get2D();
    const indirect_rr = sampler.get1D();
    return .{
        .probe_uc = probe_uc,
        .probe_u = probe_u,
        .direct_uc = direct_uc,
        .direct_u = direct_u,
        .indirect_u = indirect_u,
        .indirect_rr = indirect_rr,
    };
}

inline fn samplerCaptureState(s: *const sampling.Sampler) u64 {
    return switch (s.kind) {
        .halton => @bitCast(s.halton_index),
        .sobol => @bitCast(s.sobol_index),
        .zsobol => s.zsobol_morton,
        else => 0,
    };
}

inline fn samplerSeekCachedImpl(
    s: *sampling.Sampler,
    p_pixel: Point2i,
    sample_idx: i32,
    saved: u64,
    dim: i32,
) void {
    s.pixel = p_pixel;
    s.sample_index = sample_idx;
    switch (s.kind) {
        .halton => {
            s.halton_index = @bitCast(saved);
            s.dimension = @max(@as(i32, 2), dim);
        },
        .sobol => {
            const saved_i64: i64 = @bitCast(saved);
            if (s.sobol_index != saved_i64) {
                s.sobol_index = saved_i64;
                s.sobol_block = -1;
                var ua = saved & ((@as(u64, 1) << sampling.sobol_matrix_size) - 1);
                var nb: usize = 0;
                while (ua != 0) {
                    s.sobol_bits[nb] = @intCast(@ctz(ua));
                    nb += 1;
                    ua &= ua - 1;
                }
                s.sobol_n_bits = nb;
            }
            s.dimension = @max(@as(i32, 2), dim);
        },
        .zsobol => {
            s.zsobol_morton = saved;
            s.dimension = dim;
        },
        .pmj02bn => {
            s.dimension = @max(@as(i32, 2), dim);
        },
        else => {
            s.dimension = dim;
        },
    }
}

/// Fast dimension-indexed sampler seek using cached pixel/sample state from camera ray gen.
/// Matches `pbrt_wf_sampler_seek_cached` in c/src/integrators/wavefront.c.
pub fn samplerSeekCached(
    s: *sampling.Sampler,
    p_pixel: Point2i,
    sample_idx: i32,
    saved: u64,
    dim: i32,
) void {
    samplerSeekCachedImpl(s, p_pixel, sample_idx, saved, dim);
}

inline fn specIsFiniteAndNonzero(s: SampledSpectrum) bool {
    return spec.specAnyNonzero(s) and
        math.cfIsfinite(s[0]) and math.cfIsfinite(s[1]) and
        math.cfIsfinite(s[2]) and math.cfIsfinite(s[3]);
}

// Match the raw components in v4's Hash(ray.o, tMax) and Hash(ray.d).
// Shadow transmittance uses Hash(ray.o) rather than a distance or sample ID.
inline fn hashRaySeed(o: Vec3, t: Float) u64 {
    const key = [_]Float{ o.x, o.y, o.z, t };
    return vm.murmurHash64A(std.mem.asBytes(&key), 0);
}

// Match v4 Hash(pixel, sampleIndex, depth, seed). A fixed camera ray
// must still sample free flight separately for each pixel sample.
inline fn mediumPathSeed(pixel: Point2i, sample_index: i32, depth: i32, seed: i32) u64 {
    const key = [_]i32{ pixel.x, pixel.y, sample_index, depth, seed };
    return vm.murmurHash64A(std.mem.asBytes(&key), 0);
}

inline fn hashVecSeed(v: Vec3) u64 {
    const key = [_]Float{ v.x, v.y, v.z };
    return vm.murmurHash64A(std.mem.asBytes(&key), 0);
}

// ============================================================================
// 2. Per-Tile SoA Queues & Single-Slab Worker Scratch State
// ============================================================================

const WfPixelState = struct {
    p_pixel: []Point2i = &.{},
    sample_idx: []i32 = &.{},
    sampler_state: []u64 = &.{}, // cached halton_index / sobol_index / zsobol_morton
    filter_weight: []Float = &.{},
    cam_weight: []Float = &.{},
    L: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
    vis_surf: []fc.VisibleSurface = &.{}, // empty unless FilmKind.gbuffer
};

const WfRayQueue = struct {
    count: i32 = 0,
    ray: []Ray = &.{},
    depth: []i32 = &.{},
    pixel_idx: []u32 = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    r_l: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
    eta_scale: []Float = &.{},
    flags: []u8 = &.{},
    prev_intr_ctx: []LightSampleContext = &.{},
    rx_o: []Vec3 = &.{}, // empty unless use_ray_diffs
    rx_d: []Vec3 = &.{},
    ry_o: []Vec3 = &.{},
    ry_d: []Vec3 = &.{},
};

const WfEscapedRayQueue = struct {
    count: i32 = 0,
    ray_o: []Vec3 = &.{},
    ray_d: []Vec3 = &.{},
    ray_time: []Float = &.{},
    depth: []i32 = &.{},
    pixel_idx: []u32 = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    r_l: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
    specular_bounce: []u8 = &.{},
    prev_intr_ctx: []LightSampleContext = &.{},
};

const WfHitAreaLightQueue = struct {
    count: i32 = 0,
    area_light_id: []i32 = &.{},
    p: []Vec3 = &.{},
    n: []Vec3 = &.{},
    wo: []Vec3 = &.{},
    uv: []Vec2 = &.{},
    depth: []i32 = &.{},
    pixel_idx: []u32 = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    r_l: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
    specular_bounce: []u8 = &.{},
    prev_intr_ctx: []LightSampleContext = &.{},
};

const WfMediumSampleQueue = struct {
    count: i32 = 0,
    ray: []Ray = &.{},
    depth: []i32 = &.{}, // #572/#574: always preserved
    t_hit: []Float = &.{},
    has_hit: []u8 = &.{},
    flags: []u8 = &.{},
    pixel_idx: []u32 = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    r_l: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
    eta_scale: []Float = &.{},
    prev_intr_ctx: []LightSampleContext = &.{},
    si: []SurfaceInteraction = &.{},
    rx_o: []Vec3 = &.{},
    rx_d: []Vec3 = &.{},
    ry_o: []Vec3 = &.{},
    ry_d: []Vec3 = &.{},
};

const WfMediumScatterQueue = struct {
    count: i32 = 0,
    p: []Vec3 = &.{},
    wo: []Vec3 = &.{},
    time: []Float = &.{},
    g: []Float = &.{},
    eta_scale: []Float = &.{},
    depth: []i32 = &.{},
    medium_id: []i32 = &.{},
    pixel_idx: []u32 = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
};

const WfMaterialEvalQueue = struct {
    count: i32 = 0,
    kind_counts: [wf_mat_kind_count]u32 = @splat(0),
    order: []u16 = &.{}, // counting-sorted indices grouped by MaterialKind
    mat_kind: []u8 = &.{},
    flags: []u8 = &.{},
    orig_mat_id: []i32 = &.{}, // empty unless has_subsurface (preserves pre-Mix BVH primitive id)
    si: []SurfaceInteraction = &.{},
    depth: []i32 = &.{},
    pixel_idx: []u32 = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
    eta_scale: []Float = &.{},
    rx_o: []Vec3 = &.{},
    rx_d: []Vec3 = &.{},
    ry_o: []Vec3 = &.{},
    ry_d: []Vec3 = &.{},
};

const WfSubsurfaceScatterQueue = struct {
    count: i32 = 0,
    material_id: []i32 = &.{},
    bssrdf: []TabulatedBSSRDF = &.{},
    swl: []SampledWavelengths = &.{},
    beta: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    medium_inside: []i32 = &.{},
    medium_outside: []i32 = &.{},
    time: []Float = &.{},
    depth: []i32 = &.{},
    eta_scale: []Float = &.{},
    pixel_idx: []u32 = &.{},
};

const WfShadowRayQueue = struct {
    count: i32 = 0,
    depth: []i32 = &.{},
    ray: []Ray = &.{},
    t_max: []Float = &.{},
    pixel_idx: []u32 = &.{},
    Ld: []SampledSpectrum = &.{},
    r_u: []SampledSpectrum = &.{},
    r_l: []SampledSpectrum = &.{},
    swl: []SampledWavelengths = &.{},
};

const TileWavefrontState = struct {
    slab: []align(64) u8 align(64) = &.{},
    cap: i32 = 0,
    sampler: sampling.Sampler = .{},

    pixels: WfPixelState = .{},
    ray_q: [2]WfRayQueue = .{ .{}, .{} },
    escaped_q: WfEscapedRayQueue = .{},
    area_q: WfHitAreaLightQueue = .{},
    med_sample_q: WfMediumSampleQueue = .{},
    med_scatter_q: WfMediumScatterQueue = .{},
    mat_q: WfMaterialEvalQueue = .{},
    sss_q: WfSubsurfaceScatterQueue = .{},
    shadow_q: WfShadowRayQueue = .{},

    // Per-worker cached NanoVDB accessors & blackbody cache for achromatic volume fast paths
    nvdb_acc_d: ?nanovdb.NanoVdbAccessor = null,
    nvdb_acc_t: ?nanovdb.NanoVdbAccessor = null,
    bb_cache: spec.BlackbodyCache = .{},

    total_rays: i64 = 0,
    samples_completed: i64 = 0,
};

const WfRenderCtx = struct {
    scene: *sc.Scene,
    workers: []TileWavefrontState,
    mat_diff_flags: []const u8,
    epoch: u64,
    next_worker_id: std.atomic.Value(usize) = .init(0),
    spp: i32,
    render_seed: i32,
    max_depth: i32,
    tile_w: i32,
    tile_h: i32,
    samples_per_batch: i32,
    n_tiles_x: i32,
    n_tiles_y: i32,
    pixel_bounds: Bounds2i,
    spp_diff_scale: Float,
    regularize: bool,
    disable_pixel_jitter: bool,
    disable_wl_jitter: bool,
    disable_tex_filter: bool,
    has_media: bool,
    has_interface: bool,
    has_subsurface: bool,
    has_infinite_lights: bool,
    has_area_lights: bool,
    init_vis_surf: bool,
    any_mat_needs_diffs: bool,
    use_ray_diffs: bool,
    sampler_dim_indexed: bool,
};

var g_wf_epoch: std.atomic.Value(u64) = .init(0);
threadlocal var tls_wf_epoch: u64 = 0;
threadlocal var tls_wf_wid: usize = 0;

// ============================================================================
// 3. Single-Slab 64B-Aligned Allocator for TileWavefrontState
// ============================================================================

fn slabCarve(comptime T: type, base_opt: ?[*]align(64) u8, offset: *usize, count: usize) []T {
    const a: usize = @max(@as(usize, 64), @alignOf(T));
    const off = (offset.* + a - 1) & ~(a - 1);
    const bytes = count * @sizeOf(T);
    offset.* = off + bytes;
    const base = base_opt orelse return &.{};
    const ptr: [*]T = @ptrCast(@alignCast(base + off));
    return ptr[0..count];
}

fn bindStateArrays(
    st: *TileWavefrontState,
    ctx: *const WfRenderCtx,
    base_opt: ?[*]align(64) u8,
    off: *usize,
) void {
    const cap: usize = @intCast(st.cap);

    // 1. Per-tile pixel accumulator
    st.pixels.p_pixel = slabCarve(Point2i, base_opt, off, cap);
    st.pixels.sample_idx = slabCarve(i32, base_opt, off, cap);
    if (ctx.sampler_dim_indexed) {
        st.pixels.sampler_state = slabCarve(u64, base_opt, off, cap);
    }
    st.pixels.filter_weight = slabCarve(Float, base_opt, off, cap);
    st.pixels.cam_weight = slabCarve(Float, base_opt, off, cap);
    st.pixels.L = slabCarve(SampledSpectrum, base_opt, off, cap);
    st.pixels.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
    if (ctx.init_vis_surf) {
        st.pixels.vis_surf = slabCarve(fc.VisibleSurface, base_opt, off, cap);
    }

    // 2. Double-buffered RayQueue
    for (0..2) |b| {
        const rq = &st.ray_q[b];
        rq.ray = slabCarve(Ray, base_opt, off, cap);
        rq.depth = slabCarve(i32, base_opt, off, cap);
        rq.pixel_idx = slabCarve(u32, base_opt, off, cap);
        rq.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        rq.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        rq.r_l = slabCarve(SampledSpectrum, base_opt, off, cap);
        rq.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
        rq.eta_scale = slabCarve(Float, base_opt, off, cap);
        rq.flags = slabCarve(u8, base_opt, off, cap);
        rq.prev_intr_ctx = slabCarve(LightSampleContext, base_opt, off, cap);
        if (ctx.use_ray_diffs) {
            rq.rx_o = slabCarve(Vec3, base_opt, off, cap);
            rq.rx_d = slabCarve(Vec3, base_opt, off, cap);
            rq.ry_o = slabCarve(Vec3, base_opt, off, cap);
            rq.ry_d = slabCarve(Vec3, base_opt, off, cap);
        }
    }

    // 3. EscapedRayQueue
    if (ctx.has_infinite_lights) {
        const eq = &st.escaped_q;
        eq.ray_o = slabCarve(Vec3, base_opt, off, cap);
        eq.ray_d = slabCarve(Vec3, base_opt, off, cap);
        eq.ray_time = slabCarve(Float, base_opt, off, cap);
        eq.depth = slabCarve(i32, base_opt, off, cap);
        eq.pixel_idx = slabCarve(u32, base_opt, off, cap);
        eq.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        eq.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        eq.r_l = slabCarve(SampledSpectrum, base_opt, off, cap);
        eq.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
        eq.specular_bounce = slabCarve(u8, base_opt, off, cap);
        eq.prev_intr_ctx = slabCarve(LightSampleContext, base_opt, off, cap);
    }

    // 4. HitAreaLightQueue
    if (ctx.has_area_lights) {
        const aq = &st.area_q;
        aq.area_light_id = slabCarve(i32, base_opt, off, cap);
        aq.p = slabCarve(Vec3, base_opt, off, cap);
        aq.n = slabCarve(Vec3, base_opt, off, cap);
        aq.wo = slabCarve(Vec3, base_opt, off, cap);
        aq.uv = slabCarve(Vec2, base_opt, off, cap);
        aq.depth = slabCarve(i32, base_opt, off, cap);
        aq.pixel_idx = slabCarve(u32, base_opt, off, cap);
        aq.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        aq.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        aq.r_l = slabCarve(SampledSpectrum, base_opt, off, cap);
        aq.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
        aq.specular_bounce = slabCarve(u8, base_opt, off, cap);
        aq.prev_intr_ctx = slabCarve(LightSampleContext, base_opt, off, cap);
    }

    // 5. MediumSampleQueue + MediumScatterQueue
    if (ctx.has_media) {
        const mq = &st.med_sample_q;
        mq.ray = slabCarve(Ray, base_opt, off, cap);
        mq.depth = slabCarve(i32, base_opt, off, cap);
        mq.t_hit = slabCarve(Float, base_opt, off, cap);
        mq.has_hit = slabCarve(u8, base_opt, off, cap);
        mq.flags = slabCarve(u8, base_opt, off, cap);
        mq.pixel_idx = slabCarve(u32, base_opt, off, cap);
        mq.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        mq.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        mq.r_l = slabCarve(SampledSpectrum, base_opt, off, cap);
        mq.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
        mq.eta_scale = slabCarve(Float, base_opt, off, cap);
        mq.prev_intr_ctx = slabCarve(LightSampleContext, base_opt, off, cap);
        mq.si = slabCarve(SurfaceInteraction, base_opt, off, cap);
        if (ctx.use_ray_diffs) {
            mq.rx_o = slabCarve(Vec3, base_opt, off, cap);
            mq.rx_d = slabCarve(Vec3, base_opt, off, cap);
            mq.ry_o = slabCarve(Vec3, base_opt, off, cap);
            mq.ry_d = slabCarve(Vec3, base_opt, off, cap);
        }

        const sq = &st.med_scatter_q;
        sq.p = slabCarve(Vec3, base_opt, off, cap);
        sq.wo = slabCarve(Vec3, base_opt, off, cap);
        sq.time = slabCarve(Float, base_opt, off, cap);
        sq.g = slabCarve(Float, base_opt, off, cap);
        sq.eta_scale = slabCarve(Float, base_opt, off, cap);
        sq.depth = slabCarve(i32, base_opt, off, cap);
        sq.medium_id = slabCarve(i32, base_opt, off, cap);
        sq.pixel_idx = slabCarve(u32, base_opt, off, cap);
        sq.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        sq.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        sq.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
    }

    // 6. MaterialEvalQueue (bucketed by MaterialKind)
    {
        const me = &st.mat_q;
        me.order = slabCarve(u16, base_opt, off, cap);
        me.mat_kind = slabCarve(u8, base_opt, off, cap);
        me.flags = slabCarve(u8, base_opt, off, cap);
        if (ctx.has_subsurface) {
            me.orig_mat_id = slabCarve(i32, base_opt, off, cap);
        }
        me.si = slabCarve(SurfaceInteraction, base_opt, off, cap);
        me.depth = slabCarve(i32, base_opt, off, cap);
        me.pixel_idx = slabCarve(u32, base_opt, off, cap);
        me.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        me.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        me.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
        me.eta_scale = slabCarve(Float, base_opt, off, cap);
        if (ctx.use_ray_diffs) {
            me.rx_o = slabCarve(Vec3, base_opt, off, cap);
            me.rx_d = slabCarve(Vec3, base_opt, off, cap);
            me.ry_o = slabCarve(Vec3, base_opt, off, cap);
            me.ry_d = slabCarve(Vec3, base_opt, off, cap);
        }
    }

    // 7. SubsurfaceScatterQueue
    if (ctx.has_subsurface) {
        const ss = &st.sss_q;
        ss.material_id = slabCarve(i32, base_opt, off, cap);
        ss.bssrdf = slabCarve(TabulatedBSSRDF, base_opt, off, cap);
        ss.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
        ss.beta = slabCarve(SampledSpectrum, base_opt, off, cap);
        ss.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        ss.medium_inside = slabCarve(i32, base_opt, off, cap);
        ss.medium_outside = slabCarve(i32, base_opt, off, cap);
        ss.time = slabCarve(Float, base_opt, off, cap);
        ss.depth = slabCarve(i32, base_opt, off, cap);
        ss.eta_scale = slabCarve(Float, base_opt, off, cap);
        ss.pixel_idx = slabCarve(u32, base_opt, off, cap);
    }

    // 8. ShadowRayQueue
    if (ctx.scene.lights.len > 0) {
        const sq = &st.shadow_q;
        sq.ray = slabCarve(Ray, base_opt, off, cap);
        sq.t_max = slabCarve(Float, base_opt, off, cap);
        sq.depth = slabCarve(i32, base_opt, off, cap);
        sq.pixel_idx = slabCarve(u32, base_opt, off, cap);
        sq.Ld = slabCarve(SampledSpectrum, base_opt, off, cap);
        sq.r_u = slabCarve(SampledSpectrum, base_opt, off, cap);
        sq.r_l = slabCarve(SampledSpectrum, base_opt, off, cap);
        sq.swl = slabCarve(SampledWavelengths, base_opt, off, cap);
    }
}

fn stateInit(
    allocator: std.mem.Allocator,
    st: *TileWavefrontState,
    ctx: *const WfRenderCtx,
    proto_sampler: *const sampling.Sampler,
    cap: i32,
) bool {
    st.* = .{};
    st.cap = cap;
    st.sampler = proto_sampler.clone();

    var total_bytes: usize = 0;
    bindStateArrays(st, ctx, null, &total_bytes);

    const slab = allocator.alignedAlloc(u8, .fromByteUnits(64), total_bytes) catch return false;
    @memset(slab, 0);
    st.slab = slab;

    var off: usize = 0;
    bindStateArrays(st, ctx, slab.ptr, &off);
    return true;
}

fn stateDeinit(allocator: std.mem.Allocator, st: *TileWavefrontState) void {
    st.sampler.deinit(allocator);
    if (st.slab.len > 0) {
        allocator.free(st.slab);
    }
    st.* = .{};
}

// ============================================================================
// 4. Scene Pre-Analysis (Differential Needs & Fast-Path Flags)
// ============================================================================

fn floatTexNeedsDiffs(ts: *const tex.TextureStore, id: i32, depth: i32) bool {
    if (id < 0 or depth > 16) return false;
    const idx: usize = @intCast(id);
    if (idx >= ts.float_texs.items.len) return false;
    return switch (ts.float_texs.items[idx]) {
        .constant => false,
        .scale => |s| floatTexNeedsDiffs(ts, s.tex_a, depth + 1) or
            floatTexNeedsDiffs(ts, s.tex_b, depth + 1),
        .mix => |mx| floatTexNeedsDiffs(ts, mx.tex1, depth + 1) or
            floatTexNeedsDiffs(ts, mx.tex2, depth + 1) or
            floatTexNeedsDiffs(ts, mx.amount, depth + 1),
        .direction_mix => |dm| floatTexNeedsDiffs(ts, dm.tex1, depth + 1) or
            floatTexNeedsDiffs(ts, dm.tex2, depth + 1),
        else => true,
    };
}

fn specTexNeedsDiffs(ts: *const tex.TextureStore, id: i32, depth: i32) bool {
    if (id < 0 or depth > 16) return false;
    const idx: usize = @intCast(id);
    if (idx >= ts.spec_texs.items.len) return false;
    return switch (ts.spec_texs.items[idx]) {
        .constant => false,
        .scale => |s| floatTexNeedsDiffs(ts, s.scale_float_id, depth + 1) or
            specTexNeedsDiffs(ts, s.spec_tex_id, depth + 1),
        .mix => |mx| specTexNeedsDiffs(ts, mx.tex1, depth + 1) or
            specTexNeedsDiffs(ts, mx.tex2, depth + 1) or
            floatTexNeedsDiffs(ts, mx.amount, depth + 1),
        .direction_mix => |dm| specTexNeedsDiffs(ts, dm.tex1, depth + 1) or
            specTexNeedsDiffs(ts, dm.tex2, depth + 1),
        else => true,
    };
}

fn materialDiffFlags(ms: *const mat_mod.MaterialStore, ts: *const tex.TextureStore, mat_id: i32, depth: i32) u8 {
    const m = ms.get(mat_id) orelse return 0;
    if (depth > 16) return sc.mat_diff_flag_needs_diffs | sc.mat_diff_flag_specular_prop;
    if (m.data == .none) return 0;
    if (m.data == .mix) {
        const mx = m.data.mix;
        var fl: u8 = if (floatTexNeedsDiffs(ts, mx.amount_tex, 0)) sc.mat_diff_flag_needs_diffs else 0;
        fl |= materialDiffFlags(ms, ts, mx.mat_id[0], depth + 1);
        fl |= materialDiffFlags(ms, ts, mx.mat_id[1], depth + 1);
        return fl;
    }

    var fl: u8 = 0;
    if (m.normal_map_id >= 0 or m.bump_tex_id >= 0 or m.displacement_tex_id >= 0) {
        fl |= sc.mat_diff_flag_needs_diffs;
    }

    switch (m.data) {
        .diffuse => |d| {
            if (specTexNeedsDiffs(ts, d.reflectance_tex, 0)) fl |= sc.mat_diff_flag_needs_diffs;
        },
        .diffuse_transmission => |dt| {
            if (specTexNeedsDiffs(ts, dt.reflectance_tex, 0) or
                specTexNeedsDiffs(ts, dt.transmittance_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
        },
        .conductor => |c| {
            if (specTexNeedsDiffs(ts, c.eta_tex, 0) or
                specTexNeedsDiffs(ts, c.k_tex, 0) or
                specTexNeedsDiffs(ts, c.reflectance_tex, 0) or
                floatTexNeedsDiffs(ts, c.uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, c.vroughness_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
            if (!c.baked_tr_valid or c.baked_tr.isSmooth()) fl |= sc.mat_diff_flag_specular_prop;
        },
        .dielectric => |d| {
            if (floatTexNeedsDiffs(ts, d.uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, d.vroughness_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
            if (!d.baked_tr_valid or d.baked_tr.isSmooth()) fl |= sc.mat_diff_flag_specular_prop;
        },
        .thin_dielectric => {
            fl |= sc.mat_diff_flag_specular_prop;
        },
        .coated_diffuse => |cd| {
            if (specTexNeedsDiffs(ts, cd.reflectance_tex, 0) or
                floatTexNeedsDiffs(ts, cd.uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cd.vroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cd.thickness_tex, 0) or
                specTexNeedsDiffs(ts, cd.albedo_tex, 0) or
                floatTexNeedsDiffs(ts, cd.g_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
            if (!cd.baked_tr_valid or cd.baked_tr.isSmooth()) fl |= sc.mat_diff_flag_specular_prop;
        },
        .coated_conductor => |cc| {
            if (floatTexNeedsDiffs(ts, cc.interface_uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cc.interface_vroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cc.conductor_uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cc.conductor_vroughness_tex, 0) or
                specTexNeedsDiffs(ts, cc.conductor_eta_tex, 0) or
                specTexNeedsDiffs(ts, cc.conductor_k_tex, 0) or
                specTexNeedsDiffs(ts, cc.reflectance_tex, 0) or
                floatTexNeedsDiffs(ts, cc.thickness_tex, 0) or
                specTexNeedsDiffs(ts, cc.albedo_tex, 0) or
                floatTexNeedsDiffs(ts, cc.g_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
            if (!cc.baked_if_tr_valid or cc.baked_if_tr.isSmooth()) fl |= sc.mat_diff_flag_specular_prop;
        },
        .hair => |h| {
            if (specTexNeedsDiffs(ts, h.sigma_a_tex, 0) or
                specTexNeedsDiffs(ts, h.color_tex, 0) or
                floatTexNeedsDiffs(ts, h.eumelanin_tex, 0) or
                floatTexNeedsDiffs(ts, h.pheomelanin_tex, 0) or
                floatTexNeedsDiffs(ts, h.eta_tex, 0) or
                floatTexNeedsDiffs(ts, h.beta_m_tex, 0) or
                floatTexNeedsDiffs(ts, h.beta_n_tex, 0) or
                floatTexNeedsDiffs(ts, h.alpha_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
        },
        .subsurface => |sub| {
            if (floatTexNeedsDiffs(ts, sub.uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, sub.vroughness_tex, 0) or
                specTexNeedsDiffs(ts, sub.reflectance_tex, 0) or
                specTexNeedsDiffs(ts, sub.mfp_tex, 0) or
                specTexNeedsDiffs(ts, sub.sigma_a_tex, 0) or
                specTexNeedsDiffs(ts, sub.sigma_s_tex, 0))
            {
                fl |= sc.mat_diff_flag_needs_diffs;
            }
            if (!sub.baked_tr_valid or sub.baked_tr.isSmooth()) fl |= sc.mat_diff_flag_specular_prop;
        },
        .measured, .none, .mix => {},
    }
    return fl;
}

// ============================================================================
// 5. Inline SoA Queue Push Helpers & Shared Surface Routing
// ============================================================================

inline fn rayQPush(
    q: *WfRayQueue,
    cap: i32,
    ray: Ray,
    depth: i32,
    pixel_idx: u32,
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    r_l: SampledSpectrum,
    swl: SampledWavelengths,
    eta_scale: Float,
    flags: u8,
    prev_ctx: LightSampleContext,
    rx_o: Vec3,
    rx_d: Vec3,
    ry_o: Vec3,
    ry_d: Vec3,
) void {
    if (q.count >= cap) {
        @branchHint(.unlikely);
        return;
    }
    const idx: usize = @intCast(q.count);
    q.count += 1;
    q.ray[idx] = ray;
    q.depth[idx] = depth;
    q.pixel_idx[idx] = pixel_idx;
    q.beta[idx] = beta;
    q.r_u[idx] = r_u;
    q.r_l[idx] = r_l;
    q.swl[idx] = swl;
    q.eta_scale[idx] = eta_scale;
    q.flags[idx] = flags;
    q.prev_intr_ctx[idx] = prev_ctx;
    if (q.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
        q.rx_o[idx] = rx_o;
        q.rx_d[idx] = rx_d;
        q.ry_o[idx] = ry_o;
        q.ry_d[idx] = ry_d;
    }
}

inline fn escapedQPush(
    q: *WfEscapedRayQueue,
    cap: i32,
    ro: Vec3,
    rd: Vec3,
    time: Float,
    depth: i32,
    pixel_idx: u32,
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    r_l: SampledSpectrum,
    swl: SampledWavelengths,
    spec_bounce: u8,
    prev_ctx: LightSampleContext,
) void {
    if (q.count >= cap) {
        @branchHint(.unlikely);
        return;
    }
    const idx: usize = @intCast(q.count);
    q.count += 1;
    q.ray_o[idx] = ro;
    q.ray_d[idx] = rd;
    q.ray_time[idx] = time;
    q.depth[idx] = depth;
    q.pixel_idx[idx] = pixel_idx;
    q.beta[idx] = beta;
    q.r_u[idx] = r_u;
    q.r_l[idx] = r_l;
    q.swl[idx] = swl;
    q.specular_bounce[idx] = spec_bounce;
    q.prev_intr_ctx[idx] = prev_ctx;
}

inline fn areaQPush(
    q: *WfHitAreaLightQueue,
    cap: i32,
    area_light_id: i32,
    p: Vec3,
    n: Vec3,
    wo: Vec3,
    uv: Vec2,
    depth: i32,
    pixel_idx: u32,
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    r_l: SampledSpectrum,
    swl: SampledWavelengths,
    spec_bounce: u8,
    prev_ctx: LightSampleContext,
) void {
    if (q.count >= cap) {
        @branchHint(.unlikely);
        return;
    }
    const idx: usize = @intCast(q.count);
    q.count += 1;
    q.area_light_id[idx] = area_light_id;
    q.p[idx] = p;
    q.n[idx] = n;
    q.wo[idx] = wo;
    q.uv[idx] = uv;
    q.depth[idx] = depth;
    q.pixel_idx[idx] = pixel_idx;
    q.beta[idx] = beta;
    q.r_u[idx] = r_u;
    q.r_l[idx] = r_l;
    q.swl[idx] = swl;
    q.specular_bounce[idx] = spec_bounce;
    q.prev_intr_ctx[idx] = prev_ctx;
}

inline fn matQPush(
    q: *WfMaterialEvalQueue,
    cap: i32,
    kind: MaterialKind,
    orig_mat_id: i32,
    si: *const SurfaceInteraction,
    depth: i32,
    pixel_idx: u32,
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    swl: SampledWavelengths,
    eta_scale: Float,
    flags: u8,
    rx_o: Vec3,
    rx_d: Vec3,
    ry_o: Vec3,
    ry_d: Vec3,
) void {
    if (q.count >= cap) {
        @branchHint(.unlikely);
        return;
    }
    const idx: usize = @intCast(q.count);
    q.count += 1;
    const k: u8 = @backingInt(kind);
    q.mat_kind[idx] = k;
    q.flags[idx] = flags;
    if (q.orig_mat_id.len > 0) {
        q.orig_mat_id[idx] = orig_mat_id;
    }
    q.si[idx] = si.*;
    q.depth[idx] = depth;
    q.pixel_idx[idx] = pixel_idx;
    q.beta[idx] = beta;
    q.r_u[idx] = r_u;
    q.swl[idx] = swl;
    q.eta_scale[idx] = eta_scale;
    q.kind_counts[k] += 1;
    if (q.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
        q.rx_o[idx] = rx_o;
        q.rx_d[idx] = rx_d;
        q.ry_o[idx] = ry_o;
        q.ry_d[idx] = ry_d;
    }
}

inline fn shadowQPush(
    q: *WfShadowRayQueue,
    cap: i32,
    ray: Ray,
    t_max: Float,
    pixel_idx: u32,
    depth: i32,
    Ld: SampledSpectrum,
    r_u: SampledSpectrum,
    r_l: SampledSpectrum,
    swl: SampledWavelengths,
) void {
    if (q.count >= cap) {
        @branchHint(.unlikely);
        return;
    }
    const idx: usize = @intCast(q.count);
    q.count += 1;
    q.ray[idx] = ray;
    q.t_max[idx] = t_max;
    q.depth[idx] = depth;
    q.pixel_idx[idx] = pixel_idx;
    q.Ld[idx] = Ld;
    q.r_u[idx] = r_u;
    q.r_l[idx] = r_l;
    q.swl[idx] = swl;
}

inline fn resolveMaterial(scene: *const sc.Scene, si: *SurfaceInteraction) MaterialKind {
    if (scene.force_diffuse) {
        @branchHint(.unlikely);
        const mid = scene.materials.resolveMix(&scene.textures, si.material_id, si, -1.0);
        si.material_id = mid;
        return if (scene.materials.isTransparent(mid)) .none else .diffuse;
    }
    var m = scene.materials.get(si.material_id);
    if (m != null and m.?.kind() == .mix) {
        @branchHint(.unlikely);
        const mid = scene.materials.resolveMix(&scene.textures, si.material_id, si, -1.0);
        si.material_id = mid;
        m = scene.materials.get(mid);
    }
    if (m == null) {
        @branchHint(.unlikely);
        return .none;
    }
    const mk = m.?.kind();
    if (mk == .none or mk == .mix) {
        @branchHint(.unlikely);
        return .none;
    }
    return mk;
}

// Shared routing for a surface hit (used by both Stage 2 Intersect & Stage 3 Unscattered Medium).
fn routeSurfaceHit(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    next_rays: *WfRayQueue,
    ray: Ray,
    t_hit: Float,
    si: *SurfaceInteraction,
    depth: i32,
    pixel_idx: u32,
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    r_l: SampledSpectrum,
    swl: SampledWavelengths,
    eta_scale: Float,
    flags: u8,
    prev_ctx: LightSampleContext,
    rx_o: Vec3,
    rx_d: Vec3,
    ry_o: Vec3,
    ry_d: Vec3,
) void {
    const scene = ctx.scene;
    // Exact v4 EnqueueWorkAfterIntersection: non-transition surfaces inherit ray.medium_id.
    if (ctx.has_media and si.medium_inside == si.medium_outside) {
        si.medium_inside = ray.medium_id;
        si.medium_outside = ray.medium_id;
    }
    const orig_mat_id = si.material_id;
    const mk = resolveMaterial(scene, si);

    // Transparent "interface" boundary: skip without incrementing depth!
    if (mk == .none) {
        const next_med: i32 = if (Vec3.dotNormal(ray.d, si.n) > 0.0) si.medium_outside else si.medium_inside;
        const cont = vm.spawnRay(si.p, si.p_err, si.n, ray.time, ray.d, next_med);
        var n_rx_o = rx_o;
        var n_ry_o = ry_o;
        if ((flags & wf_flag_has_diffs) != 0 and math.cfIsfinite(t_hit)) {
            n_rx_o = rx_o.add(rx_d.scale(t_hit));
            n_ry_o = ry_o.add(ry_d.scale(t_hit));
        }
        rayQPush(
            next_rays,
            st.cap,
            cont,
            depth,
            pixel_idx,
            beta,
            r_u,
            r_l,
            swl,
            eta_scale,
            flags,
            prev_ctx,
            n_rx_o,
            rx_d,
            n_ry_o,
            ry_d,
        );
        return;
    }

    // Emitting area light: ALWAYS enqueue even when depth == max_depth (#574)!
    if (ctx.has_area_lights and si.area_light_id >= 0) {
        areaQPush(
            &st.area_q,
            st.cap,
            si.area_light_id,
            si.p,
            si.n,
            si.wo,
            si.uv,
            depth,
            pixel_idx,
            beta,
            r_u,
            r_l,
            swl,
            flags & wf_flag_specular,
            prev_ctx,
        );
    }

    // Stop bouncing at max_depth (unless GBuffer depth-0 visible surface still needs init).
    if (depth >= ctx.max_depth and !(depth == 0 and ctx.init_vis_surf)) {
        return;
    }

    matQPush(
        &st.mat_q,
        st.cap,
        mk,
        orig_mat_id,
        si,
        depth,
        pixel_idx,
        beta,
        r_u,
        swl,
        eta_scale,
        flags,
        rx_o,
        rx_d,
        ry_o,
        ry_d,
    );
}

// ============================================================================
// 6. Stage 1: Generate Camera Rays (Per-Tile Sample Batch)
// ============================================================================

fn stageGenCameraRays(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    s0: i32,
    s1: i32,
) i32 {
    const scene = ctx.scene;
    const cam_q = &st.ray_q[0];
    cam_q.count = 0;

    const one = spec.specSplat(1.0);
    const empty_ctx = LightSampleContext{};
    const z3 = Vec3.zero();
    const cam = &scene.camera;
    // GenerateCameraRays applies even the identity motion transform.
    // Its ray error bound advances origins away from the lens.
    const moving_from_camera = Transform.identity();

    var batch_count: i32 = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const p_pixel = Point2i.init(x, y);
            var s = s0;
            while (s < s1) : (s += 1) {
                const idx: usize = @intCast(batch_count);
                batch_count += 1;

                st.sampler.startPixel(p_pixel, s, 0);
                if (ctx.sampler_dim_indexed) {
                    st.pixels.sampler_state[idx] = samplerCaptureState(&st.sampler);
                }

                var lu = st.sampler.get1D();
                if (ctx.disable_wl_jitter) lu = 0.5;
                var swl = scene.film.sampleWavelengths(lu);

                const cs = fc.getCameraSample(&scene.film.filter, &st.sampler, p_pixel, ctx.disable_pixel_jitter);

                st.pixels.p_pixel[idx] = p_pixel;
                st.pixels.sample_idx[idx] = s;
                st.pixels.filter_weight[idx] = cs.filter_weight;
                st.pixels.L[idx] = spec.specZero();
                st.pixels.swl[idx] = swl;
                if (ctx.init_vis_surf) {
                    st.pixels.vis_surf[idx] = .{};
                }

                if (ctx.use_ray_diffs) {
                    var rd = RayDiff{};
                    const w_cam = cam.generateRayDifferential(cs, &swl, &rd);
                    st.pixels.swl[idx] = swl;
                    if (w_cam > 0.0 and math.cfIsfinite(w_cam)) {
                        st.pixels.cam_weight[idx] = w_cam;
                        if (rd.has_diffs) rd.scaleDifferentials(ctx.spp_diff_scale);
                        const flags: u8 = if (rd.has_diffs) wf_flag_has_diffs else 0;
                        rayQPush(
                            cam_q,
                            st.cap,
                            moving_from_camera.applyRay(rd.ray),
                            0,
                            @intCast(idx),
                            one,
                            one,
                            one,
                            swl,
                            1.0,
                            flags,
                            empty_ctx,
                            rd.rx_o,
                            rd.rx_d,
                            rd.ry_o,
                            rd.ry_d,
                        );
                    } else {
                        st.pixels.cam_weight[idx] = 0.0;
                    }
                } else {
                    var ray = Ray{};
                    const w_cam = cam.generateRay(cs, &swl, &ray);
                    st.pixels.swl[idx] = swl;
                    if (w_cam > 0.0 and math.cfIsfinite(w_cam)) {
                        st.pixels.cam_weight[idx] = w_cam;
                        rayQPush(
                            cam_q,
                            st.cap,
                            moving_from_camera.applyRay(ray),
                            0,
                            @intCast(idx),
                            one,
                            one,
                            one,
                            swl,
                            1.0,
                            0,
                            empty_ctx,
                            z3,
                            z3,
                            z3,
                            z3,
                        );
                    } else {
                        st.pixels.cam_weight[idx] = 0.0;
                    }
                }
            }
        }
    }

    st.total_rays += cam_q.count;
    st.samples_completed += batch_count;
    return batch_count;
}

// ============================================================================
// 7. Stage 2: Closest-Hit Ray Intersection & Direct Queue Routing
// ============================================================================

fn stageIntersect(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    cur_rays: *const WfRayQueue,
    next_rays: *WfRayQueue,
) void {
    const scene = ctx.scene;
    const n: usize = @intCast(cur_rays.count);
    const z3 = Vec3.zero();
    const alpha_ctx: ?*anyopaque = @ptrCast(@constCast(&scene.textures));

    // Fast zero-copy path when scene has no participating media.
    if (!ctx.has_media) {
        const mq = &st.mat_q;
        var si_fallback = SurfaceInteraction{};
        for (0..n) |idx| {
            const ray = cur_rays.ray[idx];
            const slot = mq.count;
            const hit_opt = scene.accel.intersect(
                ray,
                types.inf,
                tex.evalAlphaCallback,
                alpha_ctx,
                shapes.alpha_u_hash,
            );

            if (hit_opt == null) {
                if (ctx.has_infinite_lights) {
                    const flags = cur_rays.flags[idx];
                    escapedQPush(
                        &st.escaped_q,
                        st.cap,
                        ray.o,
                        ray.d,
                        ray.time,
                        cur_rays.depth[idx],
                        cur_rays.pixel_idx[idx],
                        cur_rays.beta[idx],
                        cur_rays.r_u[idx],
                        cur_rays.r_l[idx],
                        cur_rays.swl[idx],
                        flags & wf_flag_specular,
                        cur_rays.prev_intr_ctx[idx],
                    );
                }
                continue;
            }

            const hit_info = hit_opt.?;
            const slot_u: usize = @intCast(slot);
            const si: *SurfaceInteraction = if (slot < st.cap) &mq.si[slot_u] else &si_fallback;
            si.* = hit_info.si;

            const orig_mat_id = si.material_id;
            const mk = resolveMaterial(scene, si);
            const depth = cur_rays.depth[idx];
            const pidx = cur_rays.pixel_idx[idx];
            const flags = cur_rays.flags[idx];

            if (mk == .none) {
                @branchHint(.unlikely);
                const next_med: i32 = if (Vec3.dotNormal(ray.d, si.n) > 0.0) si.medium_outside else si.medium_inside;
                const cont = vm.spawnRay(si.p, si.p_err, si.n, ray.time, ray.d, next_med);
                var rx_o = z3;
                var rx_d = z3;
                var ry_o = z3;
                var ry_d = z3;
                if (cur_rays.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
                    rx_d = cur_rays.rx_d[idx];
                    ry_d = cur_rays.ry_d[idx];
                    rx_o = if (math.cfIsfinite(hit_info.t_hit))
                        cur_rays.rx_o[idx].add(rx_d.scale(hit_info.t_hit))
                    else
                        cur_rays.rx_o[idx];
                    ry_o = if (math.cfIsfinite(hit_info.t_hit))
                        cur_rays.ry_o[idx].add(ry_d.scale(hit_info.t_hit))
                    else
                        cur_rays.ry_o[idx];
                }
                rayQPush(
                    next_rays,
                    st.cap,
                    cont,
                    depth,
                    pidx,
                    cur_rays.beta[idx],
                    cur_rays.r_u[idx],
                    cur_rays.r_l[idx],
                    cur_rays.swl[idx],
                    cur_rays.eta_scale[idx],
                    flags,
                    cur_rays.prev_intr_ctx[idx],
                    rx_o,
                    rx_d,
                    ry_o,
                    ry_d,
                );
                continue;
            }

            if (ctx.has_area_lights and si.area_light_id >= 0) {
                areaQPush(
                    &st.area_q,
                    st.cap,
                    si.area_light_id,
                    si.p,
                    si.n,
                    si.wo,
                    si.uv,
                    depth,
                    pidx,
                    cur_rays.beta[idx],
                    cur_rays.r_u[idx],
                    cur_rays.r_l[idx],
                    cur_rays.swl[idx],
                    flags & wf_flag_specular,
                    cur_rays.prev_intr_ctx[idx],
                );
            }

            if (depth >= ctx.max_depth and !(depth == 0 and ctx.init_vis_surf)) {
                continue;
            }

            if (slot < st.cap) {
                @branchHint(.likely);
                const k: u8 = @backingInt(mk);
                mq.mat_kind[slot_u] = k;
                mq.flags[slot_u] = flags;
                if (mq.orig_mat_id.len > 0) {
                    mq.orig_mat_id[slot_u] = orig_mat_id;
                }
                mq.depth[slot_u] = depth;
                mq.pixel_idx[slot_u] = pidx;
                mq.beta[slot_u] = cur_rays.beta[idx];
                mq.r_u[slot_u] = cur_rays.r_u[idx];
                mq.swl[slot_u] = cur_rays.swl[idx];
                mq.eta_scale[slot_u] = cur_rays.eta_scale[idx];
                if (mq.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
                    mq.rx_o[slot_u] = cur_rays.rx_o[idx];
                    mq.rx_d[slot_u] = cur_rays.rx_d[idx];
                    mq.ry_o[slot_u] = cur_rays.ry_o[idx];
                    mq.ry_d[slot_u] = cur_rays.ry_d[idx];
                }
                mq.kind_counts[k] += 1;
                mq.count = slot + 1;
            }
        }
        return;
    }

    for (0..n) |idx| {
        const ray = cur_rays.ray[idx];
        const hit_opt = scene.accel.intersect(
            ray,
            types.inf,
            tex.evalAlphaCallback,
            alpha_ctx,
            shapes.alpha_u_hash,
        );

        const depth = cur_rays.depth[idx];
        const pidx = cur_rays.pixel_idx[idx];
        const beta = cur_rays.beta[idx];
        const r_u = cur_rays.r_u[idx];
        const r_l = cur_rays.r_l[idx];
        const swl = cur_rays.swl[idx];
        const eta_scale = cur_rays.eta_scale[idx];
        const flags = cur_rays.flags[idx];
        const prev_ctx = cur_rays.prev_intr_ctx[idx];

        var rx_o = z3;
        var rx_d = z3;
        var ry_o = z3;
        var ry_d = z3;
        if (cur_rays.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
            rx_o = cur_rays.rx_o[idx];
            rx_d = cur_rays.rx_d[idx];
            ry_o = cur_rays.ry_o[idx];
            ry_d = cur_rays.ry_d[idx];
        }

        if (ray.medium_id >= 0) {
            // #572/#574: preserve depth, prev_intr_ctx, flags, eta_scale, has_hit, si, t_hit
            const mq = &st.med_sample_q;
            if (mq.count < st.cap) {
                @branchHint(.likely);
                const mi: usize = @intCast(mq.count);
                mq.count += 1;
                mq.ray[mi] = ray;
                mq.depth[mi] = depth;
                mq.t_hit[mi] = if (hit_opt) |h| h.t_hit else types.inf;
                mq.has_hit[mi] = if (hit_opt != null) 1 else 0;
                mq.flags[mi] = flags;
                mq.pixel_idx[mi] = pidx;
                mq.beta[mi] = beta;
                mq.r_u[mi] = r_u;
                mq.r_l[mi] = r_l;
                mq.swl[mi] = swl;
                mq.eta_scale[mi] = eta_scale;
                mq.prev_intr_ctx[mi] = prev_ctx;
                if (hit_opt) |h| mq.si[mi] = h.si;
                if (mq.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
                    mq.rx_o[mi] = rx_o;
                    mq.rx_d[mi] = rx_d;
                    mq.ry_o[mi] = ry_o;
                    mq.ry_d[mi] = ry_d;
                }
            }
            continue;
        }

        if (hit_opt == null) {
            if (ctx.has_infinite_lights) {
                escapedQPush(
                    &st.escaped_q,
                    st.cap,
                    ray.o,
                    ray.d,
                    ray.time,
                    depth,
                    pidx,
                    beta,
                    r_u,
                    r_l,
                    swl,
                    flags & wf_flag_specular,
                    prev_ctx,
                );
            }
            continue;
        }

        const hit_info = hit_opt.?;
        var si = hit_info.si;
        routeSurfaceHit(
            ctx,
            st,
            next_rays,
            ray,
            hit_info.t_hit,
            &si,
            depth,
            pidx,
            beta,
            r_u,
            r_l,
            swl,
            eta_scale,
            flags,
            prev_ctx,
            rx_o,
            rx_d,
            ry_o,
            ry_d,
        );
    }
}

// ============================================================================
// 8. Stage 3: Medium Delta/Ratio Tracking & HG Phase Scattering (#574/#572/#535)
// ============================================================================

const WfMediumSampleCbCtx = struct {
    beta: SampledSpectrum,
    r_u: SampledSpectrum,
    r_l: SampledSpectrum,
    L: SampledSpectrum,
    rng: *PbrtRNG,
    u_mode: Float,
    depth: i32,
    max_depth: i32,
    scatter_p: Vec3,
    scatter_g: Float,
    scattered: bool,
};

// Use the refined hit point. Squared lengths can underflow or overflow
// while the boundary parameter itself remains representable.
inline fn shadowBoundaryParameter(o: Vec3, d: Vec3, hit: Vec3) Float {
    const delta = o.sub(hit);
    const p2 = delta.lenSq();
    const d2 = d.lenSq();
    if (p2 < types.float_min or d2 < types.float_min or math.cfIsinf(p2) or math.cfIsinf(d2)) {
        const ps = delta.abs().maxComp();
        const ds = d.abs().maxComp();
        if (ps == 0 or ds == 0) return 0;
        return (ps / ds) * (delta.div(ps).len() / d.div(ds).len());
    }
    return math.cfSqrt(p2) / math.cfSqrt(d2);
}

inline fn sampleMediumMode(sa: Float, ss: Float, maj: Float, u: Float) usize {
    const pa = sa / maj;
    const ps = ss / maj;
    const weights = [_]Float{ pa, ps, types.fmax(0.0, 1.0 - pa - ps) };
    return sampling.sampleDiscrete(&weights, u, null, null) orelse 0;
}

// Normalize the event weight before applying it to the path.
inline fn mediumWeight(T: SampledSpectrum, sigma: SampledSpectrum, pdf: Float) SampledSpectrum {
    return T * sigma / spec.specSplat(pdf);
}

fn mediumSampleCb(
    cb: *WfMediumSampleCbCtx,
    p: Vec3,
    mp: media.MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    if (!spec.specAnyNonzero(cb.beta) or !spec.specAnyNonzero(cb.r_u)) {
        cb.beta = spec.specZero();
        return false;
    }

    // #535 guard on hero majorant
    if (!(sigma_maj[0] > 0.0) or !(T_maj[0] > 0.0)) {
        cb.beta = spec.specZero();
        return false;
    }

    // Emissive media contribution (exact v4 VolPathIntegrator & Wavefront depth < max_depth)
    if (cb.depth < cb.max_depth and spec.specAnyNonzero(mp.Le)) {
        const pr = sigma_maj[0] * T_maj[0];
        if (pr > 0.0 and math.cfIsfinite(pr)) {
            const vpr = spec.specSplat(pr);
            const r_e = (cb.r_u * sigma_maj * T_maj) / vpr;
            const re_avg = spec.specAvg(r_e);
            if (re_avg > 0.0 and math.cfIsfinite(re_avg)) {
                const em = (cb.beta * mp.sigma_a * T_maj * mp.Le) / spec.specSplat(pr * re_avg);
                if (specIsFiniteAndNonzero(em)) {
                    cb.L = cb.L + em;
                }
            }
        }
    }

    const mode = sampleMediumMode(mp.sigma_a[0], mp.sigma_s[0], sigma_maj[0], cb.u_mode);
    if (mode == 0) {
        // Absorption
        cb.beta = spec.specZero();
        return false;
    } else if (mode == 1) {
        // Real scattering
        const pr = T_maj[0] * mp.sigma_s[0];
        if (!(pr > 0.0) or math.cfIsinf(pr)) {
            cb.beta = spec.specZero();
            return false;
        }
        const weight = mediumWeight(T_maj, mp.sigma_s, pr);
        cb.beta *= weight;
        cb.r_u *= weight;
        cb.scattered = true;
        cb.scatter_p = p;
        cb.scatter_g = mp.g;
        return false;
    } else {
        // Null scattering
        const sigma_n = spec.specClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
        const pr = T_maj[0] * sigma_n[0];
        if (!(pr > 0.0) or math.cfIsinf(pr)) {
            cb.beta = spec.specZero();
            return false;
        }
        const weight = mediumWeight(T_maj, sigma_n, pr);
        cb.beta *= weight;
        cb.r_u *= weight;
        cb.r_l *= mediumWeight(T_maj, sigma_maj, pr);
        cb.u_mode = cb.rng.nextFloat();
        return specIsFiniteAndNonzero(cb.beta) and specIsFiniteAndNonzero(cb.r_u);
    }
}

fn stageSampleMedium(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    next_rays: *WfRayQueue,
) void {
    const scene = ctx.scene;
    const mq = &st.med_sample_q;
    const scq = &st.med_scatter_q;
    const n: usize = @intCast(mq.count);
    const z3 = Vec3.zero();

    for (0..n) |idx| {
        const ray = mq.ray[idx];
        const depth = mq.depth[idx];
        const t_hit = mq.t_hit[idx];
        const has_hit = mq.has_hit[idx] != 0;
        const flags = mq.flags[idx];
        const pidx = mq.pixel_idx[idx];
        const swl = mq.swl[idx];
        const eta_scale = mq.eta_scale[idx];
        const prev_ctx = mq.prev_intr_ctx[idx];

        const med_opt = scene.media.getConst(ray.medium_id);
        var beta = mq.beta[idx];
        var r_u = mq.r_u[idx];
        var r_l = mq.r_l[idx];

        if (med_opt) |med| {
            // Keep -ray.d as in v4. Renormalizing shifts the next medium RNG key.
            const path = mediumPathSeed(st.pixels.p_pixel[pidx], st.pixels.sample_idx[pidx], depth, ctx.render_seed);
            var rng = PbrtRNG.init(hashRaySeed(ray.o, t_hit), hashVecSeed(ray.d) ^ path);
            const u_dist = rng.nextFloat();

            // Accuracy-preserving NanoVDB achromatic delta-tracking fast path
            var handled_achrom = false;
            if (med.* == .nanovdb and med.nanovdb.tracking.density != null) {
                const ru_avg = spec.specAvg(r_u);
                if (ru_avg > 0.0 and math.cfIsfinite(ru_avg) and specIsFiniteAndNonzero(beta)) {
                    const dg = med.nanovdb.tracking.density.?;
                    if (st.nvdb_acc_d == null or st.nvdb_acc_d.?.grid != dg) {
                        st.nvdb_acc_d = dg.initAccessor();
                    }
                    var acc_t_ptr: ?*nanovdb.NanoVdbAccessor = null;
                    if (med.nanovdb.nvdb_temperature) |tg| {
                        if (st.nvdb_acc_t == null or st.nvdb_acc_t.?.grid != tg) {
                            st.nvdb_acc_t = tg.initAccessor();
                        }
                        acc_t_ptr = &st.nvdb_acc_t.?;
                    }
                    var L_em = spec.specZero();
                    st.bb_cache.ready = false;
                    const dt = med.nanovdb.deltaTrackPath(
                        ray,
                        t_hit,
                        u_dist,
                        &rng,
                        &st.nvdb_acc_d.?,
                        acc_t_ptr,
                        &st.bb_cache,
                        &swl,
                        depth < ctx.max_depth,
                        true,
                        beta,
                        r_u,
                        &r_l,
                        &L_em,
                    );
                    if (dt.status != .not_eligible) {
                        handled_achrom = true;
                        if (specIsFiniteAndNonzero(L_em)) {
                            st.pixels.L[pidx] = st.pixels.L[pidx] + L_em;
                        }
                        if (dt.status == .absorbed) {
                            continue;
                        }
                        if (dt.status == .scattered) {
                            if (depth < ctx.max_depth and scq.count < st.cap) {
                                const si_idx: usize = @intCast(scq.count);
                                scq.count += 1;
                                scq.p[si_idx] = dt.p;
                                scq.wo[si_idx] = ray.d.neg();
                                scq.time[si_idx] = ray.time;
                                scq.g[si_idx] = dt.g;
                                scq.eta_scale[si_idx] = eta_scale;
                                scq.depth[si_idx] = depth;
                                scq.medium_id[si_idx] = ray.medium_id;
                                scq.pixel_idx[si_idx] = pidx;
                                scq.beta[si_idx] = beta;
                                scq.r_u[si_idx] = r_u;
                                scq.swl[si_idx] = swl;
                            }
                            continue;
                        }
                        if (!specIsFiniteAndNonzero(beta) or !specIsFiniteAndNonzero(r_u)) {
                            continue;
                        }
                    }
                }
            }

            if (!handled_achrom) {
                const u_mode = rng.nextFloat();
                var cb = WfMediumSampleCbCtx{
                    .beta = beta,
                    .r_u = r_u,
                    .r_l = r_l,
                    .L = spec.specZero(),
                    .rng = &rng,
                    .u_mode = u_mode,
                    .depth = depth,
                    .max_depth = ctx.max_depth,
                    .scatter_p = z3,
                    .scatter_g = 0.0,
                    .scattered = false,
                };

                const T_rem = med.sampleTMaj(ray, t_hit, u_dist, &rng, &swl, &cb, mediumSampleCb);

                if (specIsFiniteAndNonzero(cb.L)) {
                    st.pixels.L[pidx] = st.pixels.L[pidx] + cb.L;
                }

                if (cb.scattered) {
                    // Enqueue HG medium scatter if path still below max_depth.
                    if (depth < ctx.max_depth and
                        specIsFiniteAndNonzero(cb.beta) and
                        specIsFiniteAndNonzero(cb.r_u) and
                        scq.count < st.cap)
                    {
                        const si_idx: usize = @intCast(scq.count);
                        scq.count += 1;
                        scq.p[si_idx] = cb.scatter_p;
                        scq.wo[si_idx] = ray.d.neg();
                        scq.time[si_idx] = ray.time;
                        scq.g[si_idx] = cb.scatter_g;
                        scq.eta_scale[si_idx] = eta_scale;
                        scq.depth[si_idx] = depth;
                        scq.medium_id[si_idx] = ray.medium_id;
                        scq.pixel_idx[si_idx] = pidx;
                        scq.beta[si_idx] = cb.beta;
                        scq.r_u[si_idx] = cb.r_u;
                        scq.swl[si_idx] = swl;
                    }
                    continue;
                }

                if (!specIsFiniteAndNonzero(cb.beta) or !specIsFiniteAndNonzero(cb.r_u)) {
                    continue;
                }

                // #535 guard on post-SampleT_maj T_maj[0]
                if (!(T_rem[0] > 0.0) or !math.cfIsfinite(T_rem[0])) {
                    continue;
                }
                const weight = T_rem / spec.specSplat(T_rem[0]);
                beta = cb.beta * weight;
                r_u = cb.r_u * weight;
                r_l = cb.r_l * weight;
                if (!specIsFiniteAndNonzero(beta) or !specIsFiniteAndNonzero(r_u)) {
                    continue;
                }
            }
        }

        // Unscattered ray survived to infinity or surface hit (#574: emit even at depth==max_depth!)
        if (!has_hit) {
            if (ctx.has_infinite_lights) {
                escapedQPush(
                    &st.escaped_q,
                    st.cap,
                    ray.o,
                    ray.d,
                    ray.time,
                    depth,
                    pidx,
                    beta,
                    r_u,
                    r_l,
                    swl,
                    flags & wf_flag_specular,
                    prev_ctx,
                );
            }
            continue;
        }

        var rx_o = z3;
        var rx_d = z3;
        var ry_o = z3;
        var ry_d = z3;
        if (mq.rx_o.len > 0 and (flags & wf_flag_has_diffs) != 0) {
            rx_o = mq.rx_o[idx];
            rx_d = mq.rx_d[idx];
            ry_o = mq.ry_o[idx];
            ry_d = mq.ry_d[idx];
        }
        var si = mq.si[idx];
        routeSurfaceHit(
            ctx,
            st,
            next_rays,
            ray,
            t_hit,
            &si,
            depth,
            pidx,
            beta,
            r_u,
            r_l,
            swl,
            eta_scale,
            flags,
            prev_ctx,
            rx_o,
            rx_d,
            ry_o,
            ry_d,
        );
    }
    mq.count = 0;

    // Process MediumScatterQueue: HG phase NEE -> ShadowRayQueue + HG bounce -> next_rays.
    const n_scat: usize = @intCast(scq.count);
    const alpha_ctx: ?*anyopaque = @ptrCast(@constCast(&scene.textures));
    for (0..n_scat) |idx| {
        const p = scq.p[idx];
        const wo = scq.wo[idx];
        const time = scq.time[idx];
        const g = scq.g[idx];
        const eta_scale = scq.eta_scale[idx];
        const depth = scq.depth[idx];
        const med_id = scq.medium_id[idx];
        const pidx = scq.pixel_idx[idx];
        const beta = scq.beta[idx];
        const r_u = scq.r_u[idx];
        const swl = scq.swl[idx];

        const dim_base = sampleDimBase(depth, ctx.has_subsurface);
        if (ctx.sampler_dim_indexed and dim_base + 7 < 999) {
            samplerSeekCachedImpl(
                &st.sampler,
                st.pixels.p_pixel[pidx],
                st.pixels.sample_idx[pidx],
                st.pixels.sampler_state[pidx],
                dim_base,
            );
        } else {
            st.sampler.startPixel(st.pixels.p_pixel[pidx], st.pixels.sample_idx[pidx], dim_base);
        }
        var rs: WfRaySamples = undefined;
        rs.direct_uc = st.sampler.get1D();
        rs.direct_u = st.sampler.get2D();
        rs.indirect_uc = st.sampler.get1D();
        rs.indirect_u = st.sampler.get2D();
        rs.indirect_rr = st.sampler.get1D();

        const lctx = LightSampleContext.point(p, time);

        // Direct lighting (NEE) via Henyey-Greenstein phase function
        if (scene.lights.len > 0) {
            if (scene.light_sampler) |*lsampler| {
                if (lsampler.sample(lctx, rs.direct_uc)) |sl| {
                    if (sl.light_idx >= 0 and sl.pmf > 0.0) {
                        const light = &scene.lights[@intCast(sl.light_idx)];
                        const ls = light.sampleLi(
                            lctx,
                            rs.direct_u,
                            &swl,
                            true,
                            tex.evalAlphaCallback,
                            alpha_ctx,
                        );
                        if (ls.valid and ls.pdf > 0.0 and spec.specAnyNonzero(ls.L)) {
                            const ph = sampling.hgP(Vec3.dot(wo, ls.wi), g);
                            if (ph > 0.0 and math.cfIsfinite(ph)) {
                                const light_pdf = ls.pdf * sl.pmf;
                                const phase_pdf: Float = if (ls.is_delta) 0.0 else ph;
                                const sh_r_u = r_u * spec.specSplat(phase_pdf);
                                const sh_r_l = r_u * spec.specSplat(light_pdf);
                                const Ld = beta * spec.specSplat(ph) * ls.L;
                                // A medium vertex uses the sampled endpoint without a surface offset.
                                const sh_ray = Ray.init(p, ls.p_light.sub(p), time, med_id);
                                shadowQPush(
                                    &st.shadow_q,
                                    st.cap,
                                    sh_ray,
                                    1.0 - wf_shadow_eps,
                                    pidx,
                                    depth,
                                    Ld,
                                    sh_r_u,
                                    sh_r_l,
                                    swl,
                                );
                            }
                        }
                    }
                }
            }
        }

        // Indirect volume scattering via HG phase function + Russian roulette
        var phase_pdf: Float = 0.0;
        const wi = sampling.sampleHg(wo, g, rs.indirect_u, &phase_pdf);
        if (!(phase_pdf > 0.0) or !math.cfIsfinite(phase_pdf)) {
            continue;
        }

        var next_beta = beta * spec.specSplat(phase_pdf) / spec.specSplat(phase_pdf);
        const next_r_u = r_u;
        const next_r_l = r_u / spec.specSplat(phase_pdf);

        const ru_avg = spec.specAvg(next_r_u);
        if (!(ru_avg > 0.0) or !math.cfIsfinite(ru_avg)) {
            continue;
        }
        const rr_beta = (next_beta * spec.specSplat(eta_scale)) / spec.specSplat(ru_avg);
        const max_c = spec.specMaxComp(rr_beta);
        if (max_c < 1.0 and depth >= 1) {
            const q_rr = types.fmax(0.0, 1.0 - max_c);
            if (rs.indirect_rr < q_rr) continue;
            next_beta = next_beta / spec.specSplat(1.0 - q_rr);
        }

        const scat_ray = Ray.init(p, wi, time, med_id);
        rayQPush(
            next_rays,
            st.cap,
            scat_ray,
            depth + 1,
            pidx,
            next_beta,
            next_r_u,
            next_r_l,
            swl,
            eta_scale,
            wf_flag_any_non_spec,
            lctx,
            z3,
            z3,
            z3,
            z3,
        );
    }
    scq.count = 0;
}

// ============================================================================
// 9. Stage 4: Escaped Rays (Infinite Lights with #557-Safe MIS)
// ============================================================================

fn stageEscapedRays(ctx: *const WfRenderCtx, st: *TileWavefrontState) void {
    const scene = ctx.scene;
    const eq = &st.escaped_q;
    const n: usize = @intCast(eq.count);

    for (0..n) |idx| {
        const ro = eq.ray_o[idx];
        const rd = eq.ray_d[idx];
        const r = Ray.init(ro, rd, eq.ray_time[idx], -1);
        const depth = eq.depth[idx];
        const pidx = eq.pixel_idx[idx];
        const beta = eq.beta[idx];
        const r_u = eq.r_u[idx];
        const r_l = eq.r_l[idx];
        const swl = eq.swl[idx];
        const no_mis = (depth == 0 or eq.specular_bounce[idx] != 0);
        const prev_ctx = eq.prev_intr_ctx[idx];

        var L_acc = spec.specZero();
        for (scene.infinite_lights) |lid| {
            const light = &scene.lights[@intCast(lid)];
            const Le = light.le(r, &swl);
            if (!spec.specAnyNonzero(Le)) continue;

            if (no_mis) {
                const ru_avg = spec.specAvg(r_u);
                if (ru_avg > 0.0 and math.cfIsfinite(ru_avg)) {
                    L_acc = L_acc + (beta * Le) / spec.specSplat(ru_avg);
                }
            } else {
                // #557-safe local r_l_light: NEVER mutate r_l across multiple infinite lights!
                const pmf: Float = if (scene.light_sampler) |*lsampler| lsampler.pmf(prev_ctx, lid) else 0.0;
                const pdf_li = light.pdfLi(prev_ctx, rd, true);
                const r_l_light = r_l * spec.specSplat(pmf * pdf_li);
                const denom = spec.specAvg(r_u + r_l_light);
                if (denom > 0.0 and math.cfIsfinite(denom)) {
                    L_acc = L_acc + (beta * Le) / spec.specSplat(denom);
                }
            }
        }

        if (specIsFiniteAndNonzero(L_acc)) {
            st.pixels.L[pidx] = st.pixels.L[pidx] + L_acc;
        }
    }
    eq.count = 0;
}

// ============================================================================
// 10. Stage 5: Hit Area Lights (Direct & MIS Emission)
// ============================================================================

fn stageHitAreaLights(ctx: *const WfRenderCtx, st: *TileWavefrontState) void {
    const scene = ctx.scene;
    const aq = &st.area_q;
    const n: usize = @intCast(aq.count);
    const alpha_ctx: ?*anyopaque = @ptrCast(@constCast(&scene.textures));

    for (0..n) |idx| {
        const lid = aq.area_light_id[idx];
        if (lid < 0 or @as(usize, @intCast(lid)) >= scene.lights.len) continue;
        const light = &scene.lights[@intCast(lid)];
        const swl = aq.swl[idx];
        const wo = aq.wo[idx];

        const Le = light.lArea(
            aq.p[idx],
            aq.n[idx],
            aq.uv[idx],
            wo,
            &swl,
            tex.evalAlphaCallback,
            alpha_ctx,
        );
        if (!spec.specAnyNonzero(Le)) continue;

        const depth = aq.depth[idx];
        const pidx = aq.pixel_idx[idx];
        const beta = aq.beta[idx];
        const r_u = aq.r_u[idx];
        var L = spec.specZero();

        if (depth == 0 or aq.specular_bounce[idx] != 0) {
            const ru_avg = spec.specAvg(r_u);
            if (ru_avg > 0.0 and math.cfIsfinite(ru_avg)) {
                L = (beta * Le) / spec.specSplat(ru_avg);
            }
        } else {
            const wi = wo.neg();
            const prev_ctx = aq.prev_intr_ctx[idx];
            const pmf: Float = if (scene.light_sampler) |*lsampler| lsampler.pmf(prev_ctx, lid) else 0.0;
            const pdf_li = light.pdfLi(prev_ctx, wi, true);
            const r_l_light = aq.r_l[idx] * spec.specSplat(pmf * pdf_li);
            const denom = spec.specAvg(r_u + r_l_light);
            if (denom > 0.0 and math.cfIsfinite(denom)) {
                L = (beta * Le) / spec.specSplat(denom);
            }
        }

        if (specIsFiniteAndNonzero(L)) {
            st.pixels.L[pidx] = st.pixels.L[pidx] + L;
        }
    }
    aq.count = 0;
}

// ============================================================================
// 11. Stage 6: Material Evaluation Bucketed by MaterialKind
// ============================================================================

fn bsdfAlbedoForGbuffer(bsdf: *const mat_mod.BSDF, wo: Vec3) SampledSpectrum {
    if (bsdf.bxdf == .diffuse) return bsdf.bxdf.diffuse.r;
    if (bsdf.bxdf == .diffuse_transmission) {
        return bsdf.bxdf.diffuse_transmission.r + bsdf.bxdf.diffuse_transmission.t;
    }
    return bsdf.rho(wo, &mat_mod.rho_uc_samples, &mat_mod.rho_u_samples);
}

fn evalMaterialBucket(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    next_rays: *WfRayQueue,
    beg: u32,
    end: u32,
) void {
    const scene = ctx.scene;
    const mq = &st.mat_q;
    const z3 = Vec3.zero();
    const alpha_ctx: ?*anyopaque = @ptrCast(@constCast(&scene.textures));

    var ord = beg;
    while (ord < end) : (ord += 1) {
        const idx: usize = mq.order[ord];
        const si = &mq.si[idx];
        const depth = mq.depth[idx];
        const pidx = mq.pixel_idx[idx];
        const beta = mq.beta[idx];
        const r_u = mq.r_u[idx];
        var swl = mq.swl[idx];
        const eta_scale = mq.eta_scale[idx];
        const flags = mq.flags[idx];
        const any_non_spec = (flags & wf_flag_any_non_spec) != 0;

        // 1. Texture, GBuffer, & specular-propagation differentials (only when needed)
        const mdf: u8 = if (si.material_id >= 0 and @as(usize, @intCast(si.material_id)) < ctx.mat_diff_flags.len)
            ctx.mat_diff_flags[@intCast(si.material_id)]
        else
            0;
        const has_in_diffs = (mq.rx_o.len > 0) and ((flags & wf_flag_has_diffs) != 0);
        const need_diffs = !ctx.disable_tex_filter and
            ((ctx.init_vis_surf and depth == 0) or
                ((mdf & sc.mat_diff_flag_needs_diffs) != 0) or
                (has_in_diffs and ((mdf & sc.mat_diff_flag_specular_prop) != 0) and ctx.any_mat_needs_diffs));

        const in_med: i32 = if (ctx.has_media) blk: {
            if (si.medium_inside == si.medium_outside) break :blk si.medium_inside;
            break :blk if (Vec3.dotNormal(si.wo, si.n) > 0.0) si.medium_outside else si.medium_inside;
        } else -1;
        const in_rd = RayDiff{
            .ray = Ray.init(si.p, si.wo.neg(), si.time, in_med),
            .has_diffs = has_in_diffs,
            .rx_o = if (has_in_diffs) mq.rx_o[idx] else z3,
            .rx_d = if (has_in_diffs) mq.rx_d[idx] else z3,
            .ry_o = if (has_in_diffs) mq.ry_o[idx] else z3,
            .ry_d = if (has_in_diffs) mq.ry_d[idx] else z3,
        };

        if (need_diffs) {
            if (has_in_diffs) {
                fc.computeDifferentials(si, &in_rd, &scene.camera, ctx.spp);
            } else {
                fc.computeDifferentials(si, null, &scene.camera, ctx.spp);
            }
        }

        // 2. Evaluate concrete BSDF (defers TabulatedBSSRDF eval until transmission occurs)
        var bsdf = scene.evalBsdf(si, &swl, -1.0, true, .radiance, null) orelse continue;
        const has_bssrdf = !scene.force_diffuse and scene.materials.hasSubsurface(si.material_id);
        if (swl.secondary_terminated) {
            st.pixels.swl[pidx] = swl;
        }

        // 3. GBuffer VisibleSurface at depth 0
        if (ctx.init_vis_surf and depth == 0 and !st.pixels.vis_surf[pidx].set) {
            const albedo = bsdfAlbedoForGbuffer(&bsdf, si.wo);
            st.pixels.vis_surf[pidx] = fc.VisibleSurface.fromSurfaceInteraction(si, albedo);
        }

        if (depth >= ctx.max_depth) {
            continue;
        }

        // 4. BSDF Regularization
        if (ctx.regularize and any_non_spec) {
            bsdf.regularize();
        }

        const dim_base = sampleDimBase(depth, ctx.has_subsurface);
        const fast_sampler = ctx.sampler_dim_indexed and (dim_base + 7 < 999);
        const p_pix = st.pixels.p_pixel[pidx];
        const s_idx = st.pixels.sample_idx[pidx];

        var rs = WfRaySamples{};
        var indir_uc: Float = 0.5;
        var indir_u: Vec2 = undefined;
        if (fast_sampler) {
            const s_state = st.pixels.sampler_state[pidx];
            const needs_uc = switch (bsdf.bxdf) {
                .diffuse, .conductor, .measured, .normalized_fresnel => false,
                else => true,
            };
            if (needs_uc) {
                samplerSeekCachedImpl(&st.sampler, p_pix, s_idx, s_state, dim_base + 3);
                indir_uc = st.sampler.get1D();
            } else {
                samplerSeekCachedImpl(&st.sampler, p_pix, s_idx, s_state, dim_base + 4);
            }
            indir_u = st.sampler.get2D();
        } else {
            rs = genRaySamples(&st.sampler, p_pix, s_idx, depth, ctx.has_subsurface);
            indir_uc = rs.indirect_uc;
            indir_u = rs.indirect_u;
        }

        const wo = si.wo;
        const ns = si.shading.n;

        // 5. Sample BSDF bounce -> next_rays or SubsurfaceScatterQueue
        const bs = bsdf.sampleFSwl(wo, indir_uc, indir_u, .radiance, BxDFReflTransFlags.all, &swl);
        if (swl.secondary_terminated) {
            st.pixels.swl[pidx] = swl;
        }

        if (bs.valid and bs.pdf > 0.0 and math.cfIsfinite(bs.pdf) and spec.specAnyNonzero(bs.f)) {
            const abs_cos = Vec3.absDotNormal(bs.wi, ns);
            var next_beta = (beta * bs.f * spec.specSplat(abs_cos)) / spec.specSplat(bs.pdf);
            const next_r_u = r_u;
            const pdf_mis = if (bs.pdf_is_proportional)
                bsdf.pdf(wo, bs.wi, .radiance, BxDFReflTransFlags.all)
            else
                bs.pdf;
            const next_r_l = if (pdf_mis > 0.0 and math.cfIsfinite(pdf_mis))
                (next_r_u / spec.specSplat(pdf_mis))
            else
                spec.specZero();

            var next_eta = eta_scale;
            if (bs.flags.isTransmissive()) {
                next_eta *= bs.eta * bs.eta;
            }

            // Russian roulette (depth >= 1 matches v4 VolPath & Wavefront)
            const ru_avg = spec.specAvg(next_r_u);
            if (ru_avg > 0.0 and math.cfIsfinite(ru_avg) and specIsFiniteAndNonzero(next_beta)) {
                const rr_beta = (next_beta * spec.specSplat(next_eta)) / spec.specSplat(ru_avg);
                const max_c = spec.specMaxComp(rr_beta);
                if (max_c < 1.0 and depth >= 1) {
                    const q_rr = types.fmax(0.0, 1.0 - max_c);
                    const rr_u = if (fast_sampler) st.sampler.get1D() else rs.indirect_rr;
                    if (rr_u < q_rr) {
                        next_beta = spec.specZero();
                    } else {
                        next_beta = next_beta / spec.specSplat(1.0 - q_rr);
                    }
                }
            } else {
                next_beta = spec.specZero();
            }

            if (specIsFiniteAndNonzero(next_beta)) {
                if (ctx.has_subsurface and has_bssrdf and bs.flags.isTransmissive()) {
                    if (scene.getBssrdf(si, &swl)) |bssrdf| {
                        const ssq = &st.sss_q;
                        if (ssq.count < st.cap) {
                            @branchHint(.likely);
                            const ssi: usize = @intCast(ssq.count);
                            ssq.count += 1;
                            ssq.material_id[ssi] = if (mq.orig_mat_id.len > 0) mq.orig_mat_id[idx] else si.material_id;
                            ssq.bssrdf[ssi] = bssrdf;
                            ssq.swl[ssi] = swl;
                            ssq.beta[ssi] = next_beta;
                            ssq.r_u[ssi] = next_r_u;
                            ssq.medium_inside[ssi] = si.medium_inside;
                            ssq.medium_outside[ssi] = si.medium_outside;
                            ssq.time[ssi] = si.time;
                            ssq.depth[ssi] = depth;
                            ssq.eta_scale[ssi] = next_eta;
                            ssq.pixel_idx[ssi] = pidx;
                        }
                    }
                } else {
                    const is_spec_prop = ctx.use_ray_diffs and has_in_diffs and
                        (bs.flags.eql(BxDFFlags.specular_reflection) or
                            bs.flags.eql(BxDFFlags.specular_transmission));
                    var next_ray: Ray = undefined;
                    var out_rx_o = z3;
                    var out_rx_d = z3;
                    var out_ry_o = z3;
                    var out_ry_d = z3;
                    var diff_flag: u8 = 0;

                    if (is_spec_prop) {
                        const next_rd = common.spawnRayDiff(si, &in_rd, bs.wi, bs.flags, bs.eta);
                        next_ray = next_rd.ray;
                        if (!ctx.has_media) next_ray.medium_id = -1;
                        if (next_rd.has_diffs) {
                            out_rx_o = next_rd.rx_o;
                            out_rx_d = next_rd.rx_d;
                            out_ry_o = next_rd.ry_o;
                            out_ry_d = next_rd.ry_d;
                            diff_flag = wf_flag_has_diffs;
                        }
                    } else {
                        const next_med: i32 = if (ctx.has_media)
                            (if (Vec3.dotNormal(bs.wi, si.n) > 0.0) si.medium_outside else si.medium_inside)
                        else
                            -1;
                        next_ray = vm.spawnRay(si.p, si.p_err, si.n, si.time, bs.wi, next_med);
                    }

                    const is_spec = bs.flags.isSpecular();
                    const next_flags: u8 = (if (is_spec) wf_flag_specular else 0) |
                        (if (!is_spec or any_non_spec) wf_flag_any_non_spec else 0) |
                        diff_flag;
                    const next_ctx = LightSampleContext.fromSi(si);
                    rayQPush(
                        next_rays,
                        st.cap,
                        next_ray,
                        depth + 1,
                        pidx,
                        next_beta,
                        next_r_u,
                        next_r_l,
                        swl,
                        next_eta,
                        next_flags,
                        next_ctx,
                        out_rx_o,
                        out_rx_d,
                        out_ry_o,
                        out_ry_d,
                    );
                }
            }
        }

        // 6. Next Event Estimation (NEE, allow_incomplete_pdf = true) -> ShadowRayQueue
        const bsdf_flags = bsdf.flags();
        if (scene.lights.len > 0 and bsdf_flags.isNonSpecular()) {
            const lsampler = if (scene.light_sampler) |*ls_ptr| ls_ptr else continue;

            var direct_uc: Float = undefined;
            var direct_u: Vec2 = undefined;
            if (fast_sampler) {
                st.sampler.dimension = dim_base;
                direct_uc = st.sampler.get1D();
                direct_u = st.sampler.get2D();
            } else {
                direct_uc = rs.direct_uc;
                direct_u = rs.direct_u;
            }

            var lctx = LightSampleContext.fromSi(si);
            if (bsdf_flags.isReflective() and !bsdf_flags.isTransmissive()) {
                lctx.p = vm.offsetRayOrigin(si.p, si.p_err, si.n, wo);
            } else if (bsdf_flags.isTransmissive() and !bsdf_flags.isReflective()) {
                lctx.p = vm.offsetRayOrigin(si.p, si.p_err, si.n, wo.neg());
            }

            const sl = lsampler.sample(lctx, direct_uc) orelse continue;
            if (sl.light_idx < 0 or !(sl.pmf > 0.0)) continue;

            const light = &scene.lights[@intCast(sl.light_idx)];
            const ls = light.sampleLi(
                lctx,
                direct_u,
                &swl,
                true,
                tex.evalAlphaCallback,
                alpha_ctx,
            );
            if (!ls.valid or !(ls.pdf > 0.0) or !spec.specAnyNonzero(ls.L)) continue;

            const wi = ls.wi;
            var bsdf_pdf: Float = 0.0;
            const f = if (ls.is_delta)
                bsdf.f(wo, wi, .radiance)
            else
                bsdf.fAndPdf(wo, wi, .radiance, BxDFReflTransFlags.all, &bsdf_pdf);
            if (!spec.specAnyNonzero(f)) continue;

            const abs_cos = Vec3.absDotNormal(wi, ns);
            const ld_beta = beta * f * spec.specSplat(abs_cos);
            const light_pdf = ls.pdf * sl.pmf;
            const sh_r_u = r_u * spec.specSplat(bsdf_pdf);
            const sh_r_l = r_u * spec.specSplat(light_pdf);
            const Ld = ld_beta * ls.L;

            const sh_med: i32 = if (ctx.has_media)
                (if (Vec3.dotNormal(wi, si.n) > 0.0) si.medium_outside else si.medium_inside)
            else
                -1;
            const sh_ray = vm.spawnRayTo(
                si.p,
                si.p_err,
                si.n,
                si.time,
                ls.p_light,
                ls.p_light_err,
                ls.n_light,
                sh_med,
            );
            shadowQPush(
                &st.shadow_q,
                st.cap,
                sh_ray,
                1.0 - wf_shadow_eps,
                pidx,
                depth,
                Ld,
                sh_r_u,
                sh_r_l,
                swl,
            );
        }
    }
}

fn stageEvalMaterials(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    next_rays: *WfRayQueue,
) void {
    const mq = &st.mat_q;
    const n: usize = @intCast(mq.count);
    if (n == 0) return;

    // Counting-sort MaterialEvalQueue by MaterialKind for coherent icache & branch prediction.
    var offsets: [wf_mat_kind_count + 1]u32 = undefined;
    var cursor: [wf_mat_kind_count]u32 = undefined;
    var running: u32 = 0;
    for (0..wf_mat_kind_count) |k| {
        offsets[k] = running;
        cursor[k] = running;
        running += mq.kind_counts[k];
        mq.kind_counts[k] = 0;
    }
    offsets[wf_mat_kind_count] = running;

    for (0..n) |idx| {
        const k = mq.mat_kind[idx];
        mq.order[cursor[k]] = @intCast(idx);
        cursor[k] += 1;
    }

    for (1..wf_mat_kind_count) |k| {
        const beg = offsets[k];
        const end = offsets[k + 1];
        if (beg < end) {
            evalMaterialBucket(ctx, st, next_rays, beg, end);
        }
    }

    mq.count = 0;
}

// ============================================================================
// 12. Stage 7: Shadow Rays (Fast Opaque Accel or Volumetric Ratio-Tracking MIS)
// ============================================================================

const WfShadowTrCbCtx = struct {
    T_ray: SampledSpectrum,
    tr_r_u: SampledSpectrum,
    tr_r_l: SampledSpectrum,
    rng: *PbrtRNG,
};

fn shadowTrCb(
    cb: *WfShadowTrCbCtx,
    _: Vec3,
    mp: media.MediumProperties,
    sigma_maj: SampledSpectrum,
    T_maj: SampledSpectrum,
) bool {
    // #535 guard
    const pr = T_maj[0] * sigma_maj[0];
    if (!(pr > 0.0) or math.cfIsinf(pr)) {
        cb.T_ray = spec.specZero();
        return false;
    }

    const sigma_n = spec.specClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
    const weight = mediumWeight(T_maj, sigma_n, pr);
    cb.T_ray *= weight;
    cb.tr_r_l *= mediumWeight(T_maj, sigma_maj, pr);
    cb.tr_r_u *= weight;

    const denom = spec.specAvg(cb.tr_r_l + cb.tr_r_u);
    if (!(denom > 0.0) or !specIsFiniteAndNonzero(cb.T_ray)) {
        cb.T_ray = spec.specZero();
        return false;
    }

    const tr_est = cb.T_ray / spec.specSplat(denom);
    if (spec.specMaxComp(tr_est) < @as(f32, 0.05)) {
        const q_rr: Float = 0.75;
        if (cb.rng.nextFloat() < q_rr) {
            cb.T_ray = spec.specZero();
            return false;
        }
        cb.T_ray = cb.T_ray / spec.specSplat(1.0 - q_rr);
    }
    return spec.specAnyNonzero(cb.T_ray);
}

fn stageTraceShadows(ctx: *const WfRenderCtx, st: *TileWavefrontState) void {
    const scene = ctx.scene;
    const sq = &st.shadow_q;
    const n: usize = @intCast(sq.count);
    if (n == 0) return;

    st.total_rays += sq.count;
    const alpha_ctx: ?*anyopaque = @ptrCast(@constCast(&scene.textures));

    // Fast path: no participating media and no transparent "interface" surfaces in scene.
    if (!ctx.has_media and !ctx.has_interface) {
        for (0..n) |idx| {
            const ray = sq.ray[idx];
            const occluded = (ray.d.abs().maxComp() > 0.0) and
                scene.accel.intersectP(
                    ray,
                    sq.t_max[idx],
                    tex.evalAlphaCallback,
                    alpha_ctx,
                    shapes.alpha_u_hash,
                );
            if (!occluded) {
                const denom = spec.specAvg(sq.r_u[idx] + sq.r_l[idx]);
                if (denom > 0.0 and math.cfIsfinite(denom)) {
                    const contrib = sq.Ld[idx] / spec.specSplat(denom);
                    if (specIsFiniteAndNonzero(contrib)) {
                        const pidx = sq.pixel_idx[idx];
                        st.pixels.L[pidx] = st.pixels.L[pidx] + contrib;
                    }
                }
            }
        }
        sq.count = 0;
        return;
    }

    // Full volumetric transmittance + transparent interface skipping path.
    for (0..n) |idx| {
        var ray = sq.ray[idx];
        const t_max = sq.t_max[idx];
        const pidx = sq.pixel_idx[idx];

        // Per-ray fast path when ray is in vacuum and scene has no transparent interfaces.
        if (ray.medium_id < 0 and !ctx.has_interface) {
            const occluded = (ray.d.abs().maxComp() > 0.0) and
                scene.accel.intersectP(
                    ray,
                    t_max,
                    tex.evalAlphaCallback,
                    alpha_ctx,
                    shapes.alpha_u_hash,
                );
            if (!occluded) {
                const denom = spec.specAvg(sq.r_u[idx] + sq.r_l[idx]);
                if (denom > 0.0 and math.cfIsfinite(denom)) {
                    const contrib = sq.Ld[idx] * spec.specSplat(1.0 / denom);
                    if (specIsFiniteAndNonzero(contrib)) {
                        st.pixels.L[pidx] = st.pixels.L[pidx] + contrib;
                    }
                }
            }
            continue;
        }

        const swl = sq.swl[idx];
        const p_target = ray.at(t_max);
        const orig_dir = ray.d;

        const path = mediumPathSeed(st.pixels.p_pixel[pidx], st.pixels.sample_idx[pidx], sq.depth[idx], ctx.render_seed);
        var rng = PbrtRNG.init(hashVecSeed(ray.o), hashVecSeed(ray.d) ^ path);

        var T_ray = spec.specSplat(1.0);
        var tr_r_u = spec.specSplat(1.0);
        var tr_r_l = spec.specSplat(1.0);

        while (true) {
            const size = ray.d.abs().maxComp();
            if (!(size > 0.0) or !math.cfIsfinite(size)) break;

            const hit_opt = scene.accel.intersect(
                ray,
                t_max,
                tex.evalAlphaCallback,
                alpha_ctx,
                shapes.alpha_u_hash,
            );

            var hit_si = SurfaceInteraction{};
            if (hit_opt) |h| {
                hit_si = h.si;
                const mk = resolveMaterial(scene, &hit_si);
                if (mk != .none) {
                    T_ray = spec.specZero();
                    break;
                }
            }

            if (ray.medium_id >= 0) {
                if (scene.media.getConst(ray.medium_id)) |med| {
                    const t_end = if (hit_opt != null) shadowBoundaryParameter(ray.o, ray.d, hit_si.p) else t_max;
                    var handled_achrom = false;
                    if (med.* == .nanovdb and med.nanovdb.tracking.density != null) {
                        const dg = med.nanovdb.tracking.density.?;
                        if (st.nvdb_acc_d == null or st.nvdb_acc_d.?.grid != dg) {
                            st.nvdb_acc_d = dg.initAccessor();
                        }
                        handled_achrom = med.ratioTrackAchromaticAcc(
                            ray,
                            t_end,
                            &rng,
                            &st.nvdb_acc_d.?,
                            &T_ray,
                            &tr_r_l,
                            &tr_r_u,
                        );
                        if (handled_achrom and !specIsFiniteAndNonzero(T_ray)) {
                            T_ray = spec.specZero();
                            break;
                        }
                    }

                    if (!handled_achrom) {
                        var cb = WfShadowTrCbCtx{
                            .T_ray = T_ray,
                            .tr_r_u = tr_r_u,
                            .tr_r_l = tr_r_l,
                            .rng = &rng,
                        };
                        const u_start = rng.nextFloat();
                        const T_rem = med.sampleTMaj(ray, t_end, u_start, &rng, &swl, &cb, shadowTrCb);
                        if (!(T_rem[0] > 0.0) or !math.cfIsfinite(T_rem[0]) or
                            !specIsFiniteAndNonzero(cb.T_ray))
                        {
                            T_ray = spec.specZero();
                            break;
                        }
                        const weight = T_rem / spec.specSplat(T_rem[0]);
                        T_ray = cb.T_ray * weight;
                        tr_r_l = cb.tr_r_l * weight;
                        tr_r_u = cb.tr_r_u * weight;
                    }
                }
            }

            if (hit_opt == null or !spec.specAnyNonzero(T_ray)) {
                break;
            }

            // Cross transparent interface toward p_target (preserve ray.medium_id if non-transition)
            const next_med: i32 = if (hit_si.medium_inside != hit_si.medium_outside)
                (if (Vec3.dotNormal(ray.d, hit_si.n) > 0.0) hit_si.medium_outside else hit_si.medium_inside)
            else
                ray.medium_id;
            const next_o = vm.offsetRayOrigin(hit_si.p, hit_si.p_err, hit_si.n, ray.d);
            const next_d = p_target.sub(next_o);
            if (Vec3.dot(next_d, orig_dir) <= 0.0) {
                break;
            }
            ray = Ray.init(next_o, next_d, ray.time, next_med);
        }

        if (specIsFiniteAndNonzero(T_ray)) {
            const mis_denom = spec.specAvg(sq.r_u[idx] * tr_r_u + sq.r_l[idx] * tr_r_l);
            if (mis_denom > 0.0 and math.cfIsfinite(mis_denom)) {
                const contrib = sq.Ld[idx] * (T_ray / spec.specSplat(mis_denom));
                if (specIsFiniteAndNonzero(contrib)) {
                    st.pixels.L[pidx] = st.pixels.L[pidx] + contrib;
                }
            }
        }
    }

    sq.count = 0;
}

// ============================================================================
// 13. Stage 8: Subsurface Scattering (100x64 TabulatedBSSRDF + Hero r_u MIS)
// ============================================================================

fn stageSubsurface(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    next_rays: *WfRayQueue,
) void {
    const scene = ctx.scene;
    const ssq = &st.sss_q;
    const n: usize = @intCast(ssq.count);
    if (n == 0) return;

    const z3 = Vec3.zero();
    const alpha_ctx: ?*anyopaque = @ptrCast(@constCast(&scene.textures));
    st.total_rays += ssq.count;

    for (0..n) |idx| {
        const mat_id = ssq.material_id[idx];
        const bssrdf = ssq.bssrdf[idx];
        var swl = ssq.swl[idx];
        const beta = ssq.beta[idx];
        const r_u = ssq.r_u[idx];
        const med_in = ssq.medium_inside[idx];
        const med_out = ssq.medium_outside[idx];
        const time = ssq.time[idx];
        const depth = ssq.depth[idx];
        const eta_scale = ssq.eta_scale[idx];
        const pidx = ssq.pixel_idx[idx];

        const ss = genSssSamples(
            &st.sampler,
            st.pixels.p_pixel[pidx],
            st.pixels.sample_idx[pidx],
            depth,
        );

        const bsp = scene.sampleBssrdfSp(
            mat_id,
            &bssrdf,
            time,
            ss.probe_uc,
            ss.probe_u,
            null,
        ) orelse continue;

        if (!bsp.valid or !(bsp.pdf[0] > 0.0) or !math.cfIsfinite(bsp.pdf[0]) or
            !spec.specAnyNonzero(bsp.sp))
        {
            continue;
        }

        // The reservoir PDF is part of the path weight, not the spectral ratio.
        const vpdf0 = spec.specSplat(bsp.pdf[0]);
        const betap = (beta * bsp.sp) / spec.specSplat(bsp.reservoir_pdf * bsp.pdf[0]);
        const r_u_e = (r_u * bsp.pdf) / vpdf0;
        if (!specIsFiniteAndNonzero(betap) or !specIsFiniteAndNonzero(r_u_e)) {
            continue;
        }

        // Build exit NormalizedFresnel BSDF Sw at probe hit
        var ns = bsp.hit.ns;
        if (!(ns.lenSq() > 0.0) or !math.cfIsfinite(ns.lenSq())) {
            ns = bsp.hit.n;
        }
        const exit_frame = vm.frameFromShading(bsp.hit.dpdus, ns);
        const sw_bsdf = mat_mod.BSDF.init(exit_frame, bsp.sw);
        const exit_wo = ns;

        const exit_ctx = LightSampleContext.surface(
            bsp.hit.p,
            bsp.hit.p_err,
            bsp.hit.n,
            ns,
            time,
        );

        // 1. Exit Direct Lighting (NEE) -> ShadowRayQueue
        if (scene.lights.len > 0 and sw_bsdf.flags().isNonSpecular()) {
            if (scene.light_sampler) |*lsampler| {
                if (lsampler.sample(exit_ctx, ss.direct_uc)) |sl| {
                    if (sl.light_idx >= 0 and sl.pmf > 0.0) {
                        const light = &scene.lights[@intCast(sl.light_idx)];
                        const ls = light.sampleLi(
                            exit_ctx,
                            ss.direct_u,
                            &swl,
                            true,
                            tex.evalAlphaCallback,
                            alpha_ctx,
                        );
                        if (ls.valid and ls.pdf > 0.0 and spec.specAnyNonzero(ls.L)) {
                            const wi = ls.wi;
                            var bsdf_pdf: Float = 0.0;
                            const f = if (ls.is_delta)
                                sw_bsdf.f(exit_wo, wi, .radiance)
                            else
                                sw_bsdf.fAndPdf(exit_wo, wi, .radiance, BxDFReflTransFlags.all, &bsdf_pdf);
                            if (spec.specAnyNonzero(f)) {
                                const abs_cos = Vec3.absDotNormal(wi, ns);
                                const light_pdf = ls.pdf * sl.pmf;
                                const sh_r_u = r_u_e * spec.specSplat(bsdf_pdf);
                                const sh_r_l = r_u_e * spec.specSplat(light_pdf);
                                const Ld = betap * f * spec.specSplat(abs_cos) * ls.L;
                                const sh_med: i32 = if (ctx.has_media)
                                    (if (Vec3.dot(wi, bsp.hit.n) > 0.0) med_out else med_in)
                                else
                                    -1;
                                const sh_ray = vm.spawnRayTo(
                                    bsp.hit.p,
                                    bsp.hit.p_err,
                                    bsp.hit.n,
                                    time,
                                    ls.p_light,
                                    ls.p_light_err,
                                    ls.n_light,
                                    sh_med,
                                );
                                shadowQPush(
                                    &st.shadow_q,
                                    st.cap,
                                    sh_ray,
                                    1.0 - wf_shadow_eps,
                                    pidx,
                                    depth,
                                    Ld,
                                    sh_r_u,
                                    sh_r_l,
                                    swl,
                                );
                            }
                        }
                    }
                }
            }
        }

        // 2. Exit Sw Continuation Ray -> next_rays
        const bs = sw_bsdf.sampleFSwl(exit_wo, 0.5, ss.indirect_u, .radiance, BxDFReflTransFlags.all, &swl);
        if (bs.valid and bs.pdf > 0.0 and math.cfIsfinite(bs.pdf) and spec.specAnyNonzero(bs.f)) {
            const abs_cos = Vec3.absDotNormal(bs.wi, ns);
            var next_beta = (betap * bs.f * spec.specSplat(abs_cos)) / spec.specSplat(bs.pdf);
            const next_r_u = r_u_e;
            const next_r_l = r_u_e / spec.specSplat(bs.pdf);

            const ru_avg = spec.specAvg(next_r_u);
            if (ru_avg > 0.0 and math.cfIsfinite(ru_avg) and specIsFiniteAndNonzero(next_beta)) {
                const rr_beta = (next_beta * spec.specSplat(eta_scale)) / spec.specSplat(ru_avg);
                const max_c = spec.specMaxComp(rr_beta);
                if (max_c < 1.0 and depth > 1) {
                    const q_rr = types.fmax(0.0, 1.0 - max_c);
                    if (ss.indirect_rr < q_rr) {
                        next_beta = spec.specZero();
                    } else {
                        next_beta = next_beta / spec.specSplat(1.0 - q_rr);
                    }
                }
            } else {
                next_beta = spec.specZero();
            }

            if (specIsFiniteAndNonzero(next_beta)) {
                const next_med: i32 = if (ctx.has_media)
                    (if (Vec3.dot(bs.wi, bsp.hit.n) > 0.0) med_out else med_in)
                else
                    -1;
                const cont = vm.spawnRay(bsp.hit.p, bsp.hit.p_err, bsp.hit.n, time, bs.wi, next_med);
                rayQPush(
                    next_rays,
                    st.cap,
                    cont,
                    depth + 1,
                    pidx,
                    next_beta,
                    next_r_u,
                    next_r_l,
                    swl,
                    eta_scale,
                    wf_flag_any_non_spec,
                    exit_ctx,
                    z3,
                    z3,
                    z3,
                    z3,
                );
            }
        }
    }

    ssq.count = 0;

    // Trace subsurface exit NEE shadow rays immediately before next bounce.
    if (st.shadow_q.count > 0) {
        stageTraceShadows(ctx, st);
    }
}

// ============================================================================
// 14. Stage 9: Flush Tile Batch to Film + Tile Driver Loop
// ============================================================================

fn processTileBatch(
    ctx: *const WfRenderCtx,
    st: *TileWavefrontState,
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    s0: i32,
    s1: i32,
) void {
    // 1. Generate camera rays for (x0..x1) x (y0..y1) x (s0..s1)
    const batch_count = stageGenCameraRays(ctx, st, x0, y0, x1, y1, s0, s1);

    // 2. L2-cache-hot lockstep tiled wavefront bounce loop
    var cur_buf: usize = 0;
    // Surface and medium stages enforce the scattering depth. A null
    // interface advances the ray without spending a scattering vertex.
    var primary = true;
    while (true) : (primary = false) {
        const cur_rays = &st.ray_q[cur_buf];
        if (cur_rays.count == 0) break;

        const next_rays = &st.ray_q[cur_buf ^ 1];
        next_rays.count = 0;
        if (!primary) {
            st.total_rays += cur_rays.count;
        }

        // Stage 2: Closest-hit BVH/KdTree intersection
        stageIntersect(ctx, st, cur_rays, next_rays);

        // Stage 3: Participating media delta/ratio tracking & HG phase scattering
        if (ctx.has_media and st.med_sample_q.count > 0) {
            stageSampleMedium(ctx, st, next_rays);
        }

        // Stage 4: Escaped rays -> Infinite lights
        if (ctx.has_infinite_lights and st.escaped_q.count > 0) {
            stageEscapedRays(ctx, st);
        }

        // Stage 5: Hit area lights
        if (ctx.has_area_lights and st.area_q.count > 0) {
            stageHitAreaLights(ctx, st);
        }

        // Stage 6: Material-bucketed BSDF evaluation, NEE, and bounce sampling
        if (st.mat_q.count > 0) {
            stageEvalMaterials(ctx, st, next_rays);
        }

        // Stage 7: Shadow rays (opaque or volumetric transmittance)
        if (st.shadow_q.count > 0) {
            stageTraceShadows(ctx, st);
        }

        // Stage 8: Subsurface scattering (TabulatedBSSRDF probe + exit NEE/Sw)
        if (ctx.has_subsurface and st.sss_q.count > 0) {
            stageSubsurface(ctx, st, next_rays);
        }

        cur_buf ^= 1;
    }

    // 3. Flush tile batch to scene.film (disjoint tiles => zero cross-thread pixel contention)
    const film = ctx.scene.film;
    const batch_n: usize = @intCast(batch_count);
    if (film.kind == .rgb) {
        const fx0 = film.pixel_bounds.pmin.x;
        const fy0 = film.pixel_bounds.pmin.y;
        const fw: usize = @intCast(film.width);
        const max_c = film.max_component_value;
        const pixels = film.rgb_pixels;

        var idx: usize = 0;
        while (idx < batch_n) {
            const p = st.pixels.p_pixel[idx];
            var sum_r: f64 = 0.0;
            var sum_g: f64 = 0.0;
            var sum_b: f64 = 0.0;
            var sum_w: f64 = 0.0;
            while (true) {
                const Lw = st.pixels.L[idx] * spec.specSplat(st.pixels.cam_weight[idx]);
                var rgb = film.sensor.toSensorRgb(Lw, &st.pixels.swl[idx]);
                if (math.cfIsfinite(rgb.x) and math.cfIsfinite(rgb.y) and math.cfIsfinite(rgb.z)) {
                    const mc = types.fmax(rgb.x, types.fmax(rgb.y, rgb.z));
                    if (mc > max_c and mc > 0.0) {
                        rgb = rgb.scale(max_c / mc);
                    }
                    const wt = st.pixels.filter_weight[idx];
                    sum_r += @as(f64, @floatCast(wt * rgb.x));
                    sum_g += @as(f64, @floatCast(wt * rgb.y));
                    sum_b += @as(f64, @floatCast(wt * rgb.z));
                    sum_w += @as(f64, @floatCast(wt));
                }
                idx += 1;
                if (idx >= batch_n or
                    st.pixels.p_pixel[idx].x != p.x or
                    st.pixels.p_pixel[idx].y != p.y)
                {
                    break;
                }
            }

            if (sum_w != 0.0) {
                const p_off: usize = @as(usize, @intCast(p.y - fy0)) * fw + @as(usize, @intCast(p.x - fx0));
                const dst = &pixels[p_off];
                const r = types.u64ToF64(dst.rgb_sum[0].load(.monotonic)) + sum_r;
                const g = types.u64ToF64(dst.rgb_sum[1].load(.monotonic)) + sum_g;
                const b = types.u64ToF64(dst.rgb_sum[2].load(.monotonic)) + sum_b;
                const wt = types.u64ToF64(dst.weight_sum.load(.monotonic)) + sum_w;
                dst.rgb_sum[0].store(types.f64ToU64(r), .monotonic);
                dst.rgb_sum[1].store(types.f64ToU64(g), .monotonic);
                dst.rgb_sum[2].store(types.f64ToU64(b), .monotonic);
                dst.weight_sum.store(types.f64ToU64(wt), .monotonic);
            }
        }
    } else if (ctx.init_vis_surf) {
        for (0..batch_n) |idx| {
            const Lw = st.pixels.L[idx] * spec.specSplat(st.pixels.cam_weight[idx]);
            film.addSample(
                st.pixels.p_pixel[idx],
                Lw,
                &st.pixels.swl[idx],
                &st.pixels.vis_surf[idx],
                st.pixels.filter_weight[idx],
            );
        }
    } else {
        for (0..batch_n) |idx| {
            const Lw = st.pixels.L[idx] * spec.specSplat(st.pixels.cam_weight[idx]);
            film.addSample(
                st.pixels.p_pixel[idx],
                Lw,
                &st.pixels.swl[idx],
                null,
                st.pixels.filter_weight[idx],
            );
        }
    }
}

fn tileWorker(ctx: *WfRenderCtx, start_tile: usize, end_tile: usize) void {
    const wid: usize = blk: {
        if (tls_wf_epoch == ctx.epoch) break :blk tls_wf_wid;
        const id = ctx.next_worker_id.fetchAdd(1, .monotonic);
        const clamped = if (id < ctx.workers.len) id else (id % ctx.workers.len);
        tls_wf_epoch = ctx.epoch;
        tls_wf_wid = clamped;
        break :blk clamped;
    };
    const st = &ctx.workers[wid];
    const n_tiles_x: usize = @intCast(ctx.n_tiles_x);

    var tile_idx = start_tile;
    while (tile_idx < end_tile) : (tile_idx += 1) {
        const tx: i32 = @intCast(tile_idx % n_tiles_x);
        const ty: i32 = @intCast(tile_idx / n_tiles_x);
        const x0 = ctx.pixel_bounds.pmin.x + tx * ctx.tile_w;
        const y0 = ctx.pixel_bounds.pmin.y + ty * ctx.tile_h;
        const x1 = @min(x0 + ctx.tile_w, ctx.pixel_bounds.pmax.x);
        const y1 = @min(y0 + ctx.tile_h, ctx.pixel_bounds.pmax.y);

        var s0: i32 = 0;
        while (s0 < ctx.spp) : (s0 += ctx.samples_per_batch) {
            const s1 = @min(s0 + ctx.samples_per_batch, ctx.spp);
            processTileBatch(ctx, st, x0, y0, x1, y1, s0, s1);
        }
    }
}

// ============================================================================
// 15. Public Entry Point: integrateWavefront
// ============================================================================

pub fn integrateWavefront(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) void {
    if (out_stats) |st| st.* = .{};
    const t0 = thread.monotonicSeconds();

    if (!scene.has_film) {
        if (out_stats) |st| {
            st.render_time_sec = thread.monotonicSeconds() - t0;
            st.splat_scale = 1.0;
        }
        return;
    }

    const pb = scene.film.pixel_bounds;
    const res_x = pb.pmax.x - pb.pmin.x;
    const res_y = pb.pmax.y - pb.pmin.y;
    if (res_x <= 0 or res_y <= 0) {
        if (out_stats) |st| {
            st.render_time_sec = thread.monotonicSeconds() - t0;
            st.splat_scale = 1.0;
        }
        return;
    }

    if (opts.n_threads > 0) {
        thread.setNumThreads(@intCast(opts.n_threads));
    }

    var spp: i32 = if (opts.spp_override > 0) opts.spp_override else scene.sampler.spp;
    if (opts.quick and opts.spp_override <= 0) spp = 1;
    if (spp < 1) spp = 1;

    var max_depth: i32 = if (opts.max_depth_override >= 0) opts.max_depth_override else scene.integrator.max_depth;
    if (max_depth < 0) max_depth = 0;

    const n_threads: usize = @max(@as(usize, 1), thread.getNumThreads());
    const alloc = scene.allocator;

    // If runtime spp differs from scene.sampler.spp, construct a matching temporary prototype sampler.
    var temp_proto = sampling.Sampler{};
    var owns_temp_proto = false;
    var proto_sampler: *const sampling.Sampler = &scene.sampler;
    if (spp != scene.sampler.spp) {
        const seed: i32 = if (opts.seed != 0) opts.seed else scene.sampler.seed;
        if (scene.sampler.kind == .stratified) {
            var d: i32 = @intFromFloat(math.cfSqrt(@as(Float, @floatFromInt(spp))));
            if (d < 1) d = 1;
            while (d > 1 and @rem(spp, d) != 0) d -= 1;
            temp_proto = sampling.Sampler.initStratified(
                @divTrunc(spp, d),
                d,
                scene.sampler.strat_jitter,
                seed,
            );
            proto_sampler = &temp_proto;
            owns_temp_proto = true;
        } else if (sampling.Sampler.init(
            alloc,
            scene.sampler.kind,
            spp,
            scene.film.full_resolution,
            scene.sampler.randomize,
            seed,
        )) |built| {
            temp_proto = built;
            proto_sampler = &temp_proto;
            owns_temp_proto = true;
        } else |_| {}
    }
    defer if (owns_temp_proto) temp_proto.deinit(alloc);

    // Analyze scene features & per-material differential requirements once.
    const has_media = (scene.media.len() > 0);
    var has_interface = false;
    var has_subsurface = false;
    var any_mat_needs_diffs = false;

    const n_mats = scene.materials.count();
    const mat_diff_flags: []u8 = if (n_mats > 0)
        (alloc.alloc(u8, n_mats) catch return)
    else
        &.{};
    defer if (mat_diff_flags.len > 0) alloc.free(mat_diff_flags);
    if (mat_diff_flags.len > 0) @memset(mat_diff_flags, 0);

    for (0..n_mats) |idx| {
        const m = &scene.materials.materials.items[idx];
        if (m.kind() == .none) has_interface = true;
        if (m.has_subsurface or m.kind() == .subsurface) has_subsurface = true;
        if (!scene.force_diffuse and mat_diff_flags.len > 0) {
            const fl = materialDiffFlags(&scene.materials, &scene.textures, @intCast(idx), 0);
            mat_diff_flags[idx] = fl;
            if ((fl & sc.mat_diff_flag_needs_diffs) != 0) {
                any_mat_needs_diffs = true;
            }
        }
    }

    var has_area_lights = false;
    for (scene.lights) |*l| {
        if (l.kind() == .diffuse_area) {
            has_area_lights = true;
            break;
        }
    }

    const disable_pixel_jitter = scene.disable_pixel_jitter or opts.disable_pixel_jitter;
    const disable_wl_jitter = scene.disable_wavelength_jitter or opts.disable_wavelength_jitter;
    const disable_tex_filter = scene.disable_texture_filtering or opts.disable_texture_filtering;
    const init_vis_surf = (scene.film.kind == .gbuffer);
    const use_ray_diffs = !disable_tex_filter and (any_mat_needs_diffs or init_vis_surf);

    // Choose L2-cache-hot tile dimensions & sample batch size (v4o-class 8x8 x 4 = 256 paths):
    //   - 8x8 tiles (64 px) x up to 4 samples/batch = 256 active paths (~320 KB SoA slab):
    //     fits cleanly inside per-core L2 cache, keeps pixel samples adjacent in L1 for BVH
    //     traversal coherence, and gives fine-grained load balancing.
    const tile_dim: i32 = 8;
    const tile_w = @min(tile_dim, res_x);
    const tile_h = @min(tile_dim, res_y);
    const tile_px = tile_w * tile_h;

    const target_batch: i32 = @min(@as(i32, 256), wf_max_batch_cap);
    var samples_per_batch = @divTrunc(target_batch, @max(@as(i32, 1), tile_px));
    if (samples_per_batch < 1) samples_per_batch = 1;
    if (samples_per_batch > spp) samples_per_batch = spp;
    var batch_cap = tile_px * samples_per_batch;
    if (batch_cap > wf_max_batch_cap) {
        samples_per_batch = @max(@as(i32, 1), @divTrunc(wf_max_batch_cap, @max(@as(i32, 1), tile_px)));
        batch_cap = tile_px * samples_per_batch;
    }

    const n_tiles_x = @divTrunc(res_x + tile_w - 1, tile_w);
    const n_tiles_y = @divTrunc(res_y + tile_h - 1, tile_h);
    const n_tiles: usize = @intCast(@as(i64, n_tiles_x) * @as(i64, n_tiles_y));

    const sampler_dim_indexed = (proto_sampler.kind != .independent and
        proto_sampler.kind != .stratified);

    const workers = alloc.alignedAlloc(TileWavefrontState, .fromByteUnits(64), n_threads) catch return;
    defer alloc.free(workers);

    const epoch = g_wf_epoch.fetchAdd(1, .monotonic) + 1;
    var ctx = WfRenderCtx{
        .scene = scene,
        .workers = workers,
        .mat_diff_flags = mat_diff_flags,
        .epoch = epoch,
        .spp = spp,
        .render_seed = opts.seed,
        .max_depth = max_depth,
        .tile_w = tile_w,
        .tile_h = tile_h,
        .samples_per_batch = samples_per_batch,
        .n_tiles_x = n_tiles_x,
        .n_tiles_y = n_tiles_y,
        .pixel_bounds = pb,
        .spp_diff_scale = if (disable_pixel_jitter)
            1.0
        else
            types.fmax(0.125, 1.0 / math.cfSqrt(@as(Float, @floatFromInt(spp)))),
        .regularize = scene.integrator.regularize,
        .disable_pixel_jitter = disable_pixel_jitter,
        .disable_wl_jitter = disable_wl_jitter,
        .disable_tex_filter = disable_tex_filter,
        .has_media = has_media,
        .has_interface = has_interface,
        .has_subsurface = has_subsurface,
        .has_infinite_lights = (scene.infinite_lights.len > 0),
        .has_area_lights = has_area_lights,
        .init_vis_surf = init_vis_surf,
        .any_mat_needs_diffs = any_mat_needs_diffs,
        .use_ray_diffs = use_ray_diffs,
        .sampler_dim_indexed = sampler_dim_indexed,
    };

    var initialized: usize = 0;
    var init_ok = true;
    for (0..n_threads) |w| {
        if (!stateInit(alloc, &workers[w], &ctx, proto_sampler, batch_cap)) {
            init_ok = false;
            break;
        }
        initialized = w + 1;
    }
    defer {
        for (0..initialized) |w| {
            stateDeinit(alloc, &workers[w]);
        }
    }

    if (!init_ok) return;

    thread.parallelFor(n_tiles, 1, &ctx, tileWorker);

    var total_rays: i64 = 0;
    var samples_completed: i64 = 0;
    for (0..n_threads) |w| {
        total_rays += workers[w].total_rays;
        samples_completed += workers[w].samples_completed;
    }

    if (out_stats) |st| {
        st.render_time_sec = thread.monotonicSeconds() - t0;
        st.total_rays = total_rays;
        st.samples_completed = samples_completed;
        st.splat_scale = 1.0 / @as(Float, @floatFromInt(spp));
    }
}

// ============================================================================
// 16. Unit Tests (FP32 & FP64, Zero-Leak via std.testing.allocator)
// ============================================================================

fn verifyFilmFiniteAndPositive(scene: *const sc.Scene, splat_scale: Float) !struct { mean_luma: f64, nonzero_pixels: usize } {
    const t = std.testing;
    const pb = scene.film.pixel_bounds;
    var sum_luma: f64 = 0.0;
    var n_pix: usize = 0;
    var nonzero: usize = 0;

    var py = pb.pmin.y;
    while (py < pb.pmax.y) : (py += 1) {
        var px = pb.pmin.x;
        while (px < pb.pmax.x) : (px += 1) {
            const rgb = scene.film.getPixelRgb(Point2i.init(px, py), splat_scale);
            try t.expect(math.cfIsfinite(rgb.x) and !math.cfIsnan(rgb.x));
            try t.expect(math.cfIsfinite(rgb.y) and !math.cfIsnan(rgb.y));
            try t.expect(math.cfIsfinite(rgb.z) and !math.cfIsnan(rgb.z));
            const luma: f64 = @as(f64, @floatCast(rgb.x)) + @as(f64, @floatCast(rgb.y)) + @as(f64, @floatCast(rgb.z));
            if (luma > 0.0) nonzero += 1;
            sum_luma += luma;
            n_pix += 1;
        }
    }
    try t.expect(n_pix > 0);
    return .{
        .mean_luma = sum_luma / @as(f64, @floatFromInt(n_pix)),
        .nonzero_pixels = nonzero,
    };
}

test "wavefront boundary parameters and normalized medium weights" {
    // A blocker just above the decimal value 0.9999 is visible in FP64.
    const limit: Float = 1.0 - wf_shadow_eps;
    try std.testing.expectEqual(@as(Float, if (Float == f64) 0x1.fff2e48e9p-1 else 0x1.fff2e4p-1), limit);
    if (Float == f64) try std.testing.expect(0.999900000001 < limit);
    const distances = if (Float == f64) [_]Float{ 0x1p-600, 8, 0x1p600 } else [_]Float{ 0x1p-80, 8, 0x1p80 };
    const o = Vec3.zero();
    for (distances) |distance| {
        const d = Vec3.init(0, distance, 0);
        try std.testing.expectEqual(@as(Float, 0.5), shadowBoundaryParameter(o, d, d.scale(0.5)));
        try std.testing.expectEqual(@as(Float, 0), shadowBoundaryParameter(o, d, o));
        try std.testing.expectEqual(@as(Float, 0), shadowBoundaryParameter(o, o, d));
    }
    // Direct division is one ulp above multiplication by 1/maj.
    const maj: Float = if (Float == f64) 6 else 25;
    const u: Float = 5 * (1 / maj);
    try std.testing.expectEqual(@as(usize, 0), sampleMediumMode(5, 0, maj, u));
    try std.testing.expectEqual(@as(usize, 1), sampleMediumMode(0, 5, maj, u));
    try std.testing.expectEqual(@as(usize, 1), sampleMediumMode(1, 3, 4, 1));
    const tiny = spec.specSplat(types.float_min);
    const weight = mediumWeight(tiny, spec.specSplat(1), types.float_min);
    const beta = tiny * weight;
    for (0..4) |i| try std.testing.expectEqual(types.float_min, beta[i]);
}

test "wavefront camera sample preserves medium hashes and time before lens" {
    const t = std.testing;
    var filter = try fc.Filter.initGaussian(t.allocator, Vec2.init(1.5, 1.5), 0.5);
    defer filter.deinit(t.allocator);
    var sampler = try sampling.Sampler.init(t.allocator, .sobol, 32, Point2i.init(24, 16), .fast_owen, 11);
    defer sampler.deinit(t.allocator);
    // media/scatter, first sample whose rounded ray changes the medium seed.
    const pixel = Point2i.init(4, 0);
    const index: i32 = if (Float == f32) 7 else 29;
    sampler.startPixel(pixel, index, 0);
    _ = sampler.get1D();
    const fs = filter.sample(sampler.getPixel2D());
    const time = sampler.get1D();
    const lens = sampler.get2D();
    const next = sampler.get1D();
    const px = (4.0 + fs.p.x) + 0.5;
    try t.expect(px != 4.5 + fs.p.x);
    for ([_]bool{ false, true }) |off| {
        sampler.startPixel(pixel, index, 0);
        _ = sampler.get1D();
        const cs = fc.getCameraSample(&filter, &sampler, pixel, off);
        try t.expectEqual(if (off) @as(Float, 4.5) else px, cs.p_film.x);
        try t.expectEqual(if (off) @as(Float, 0.5) else fs.p.y + 0.5, cs.p_film.y);
        try t.expectEqual(if (off) @as(Float, 0.5) else time, cs.time);
        try t.expectEqual(if (off) Vec2.init(0.5, 0.5) else lens, cs.p_lens);
        try t.expectEqual(if (off) @as(Float, 1) else fs.weight, cs.filter_weight);
        try t.expectEqual(next, sampler.get1D());
    }
}

test "medium samples distinguish paths even when the ray is fixed" {
    const pixel = Point2i{ .x = 5, .y = 7 };
    const path = mediumPathSeed(pixel, 3, 1, 11);
    try std.testing.expectEqual(@as(u64, 10615658774624131495), mediumPathSeed(.{ .x = -17, .y = 9 }, 117, 3, -7));
    try std.testing.expectEqual(path, mediumPathSeed(pixel, 3, 1, 11));
    try std.testing.expect(path != mediumPathSeed(.{ .x = 6, .y = 7 }, 3, 1, 11));
    try std.testing.expect(path != mediumPathSeed(pixel, 4, 1, 11));
    try std.testing.expect(path != mediumPathSeed(pixel, 3, 2, 11));
    try std.testing.expect(path != mediumPathSeed(pixel, 3, 1, 12));
}

test "wavefront medium and shadow seeds preserve the raw ray components" {
    const o = Vec3{ .x = 1.25, .y = -0.0, .z = -3.5 };
    const d = Vec3{ .x = -0.75, .y = 0.5, .z = 0.25 };
    const medium = hashRaySeed(o, 9.125);
    const shadow = hashVecSeed(o);
    const direction = hashVecSeed(d);
    try std.testing.expectEqual(@as(u64, if (Float == f64) 0x31f392ebab40b227 else 0xda322d0622415610), medium);
    try std.testing.expectEqual(@as(u64, if (Float == f64) 0x7c26e92feb2ee593 else 0x6111707d18ca8fe3), shadow);
    try std.testing.expectEqual(@as(u64, if (Float == f64) 0xae3142605a676da3 else 0xd3ae0236adeafd1f), direction);

    const path = mediumPathSeed(.{ .x = 10, .y = 31 }, 19, 2, -7);
    var rng = PbrtRNG.init(hashRaySeed(Vec3.init(1, -2, 0.5), 4), hashVecSeed(Vec3.init(0.5, -0.0, -1)) ^ path);
    const Bits = if (Float == f64) u64 else u32;
    const expected = if (Float == f64)
        [_]Bits{ 4601642712434184122, 4606142951142690959, 4606798747549317419, 4598361951928325813, 4606446741632240495 }
    else
        [_]Bits{ 1062331104, 1026828124, 1060687156, 1043908202, 1064977629 };
    for (expected) |bits| try std.testing.expectEqual(bits, @as(Bits, @bitCast(rng.nextFloat())));
}

test "samplerSeekCached matches startPixel across all dimension-indexed samplers" {
    const t = std.testing;
    const alloc = t.allocator;

    const kinds = [_]sampling.SamplerKind{ .halton, .sobol, .zsobol, .padded_sobol, .pmj02bn };
    for (kinds) |kind| {
        var ref_s = try sampling.Sampler.init(alloc, kind, 8, Point2i.init(16, 16), .fast_owen, 7);
        defer ref_s.deinit(alloc);
        var seek_s = ref_s.clone();

        const pix = Point2i.init(5, 9);
        const s_idx: i32 = 3;
        seek_s.startPixel(pix, s_idx, 0);
        const saved = samplerCaptureState(&seek_s);

        const test_dims = [_]i32{ 6, 9, 13, 20, 34 };
        for (test_dims) |dim| {
            ref_s.startPixel(pix, s_idx, dim);
            samplerSeekCached(&seek_s, pix, s_idx, saved, dim);

            const r1 = ref_s.get1D();
            const k1 = seek_s.get1D();
            const r2 = ref_s.get2D();
            const k2 = seek_s.get2D();
            try t.expectEqual(r1, k1);
            try t.expectEqual(r2.x, k2.x);
            try t.expectEqual(r2.y, k2.y);
        }
    }
}

test "wavefront surface + dielectric + area light + infinite light (zsobol & independent)" {
    const t = std.testing;
    const alloc = t.allocator;

    const scene_src =
        \\LookAt 0 0 -5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "rgb" "integer xresolution" [ 16 ] "integer yresolution" [ 16 ]
        \\Sampler "zsobol" "integer pixelsamples" [ 4 ]
        \\Integrator "volpath" "integer maxdepth" [ 5 ]
        \\WorldBegin
        \\    LightSource "infinite" "rgb L" [ 0.25 0.25 0.3 ]
        \\    AttributeBegin
        \\        AreaLightSource "diffuse" "rgb L" [ 8 8 8 ] "bool twosided" true
        \\        Material "diffuse" "rgb reflectance" [ 0.5 0.5 0.5 ]
        \\        Shape "trianglemesh"
        \\            "integer indices" [ 0 1 2  0 2 3 ]
        \\            "point3 P" [ -1.5 2.0 -1.5   1.5 2.0 -1.5   1.5 2.0 1.5   -1.5 2.0 1.5 ]
        \\    AttributeEnd
        \\    Texture "chk" "spectrum" "checkerboard"
        \\        "rgb tex1" [ 0.7 0.2 0.2 ] "rgb tex2" [ 0.2 0.7 0.2 ]
        \\        "float uscale" [ 4 ] "float vscale" [ 4 ]
        \\    AttributeBegin
        \\        Material "diffuse" "texture reflectance" "chk"
        \\        Shape "trianglemesh"
        \\            "integer indices" [ 0 1 2  0 2 3 ]
        \\            "point3 P" [ -4 -1 -4   4 -1 -4   4 -1 4   -4 -1 4 ]
        \\            "point2 uv" [ 0 0  1 0  1 1  0 1 ]
        \\    AttributeEnd
        \\    AttributeBegin
        \\        Translate -0.8 0 0
        \\        Material "dielectric" "float eta" [ 1.5 ] "float roughness" [ 0.0 ]
        \\        Shape "sphere" "float radius" [ 0.7 ]
        \\    AttributeEnd
        \\    AttributeBegin
        \\        Translate 0.9 0 0
        \\        Material "conductor" "float roughness" [ 0.05 ]
        \\        Shape "sphere" "float radius" [ 0.6 ]
        \\    AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var opts = sc.SceneOverrides.default();
    opts.quiet = true;
    opts.use_wavefront = true;

    var scene = try sc.loadSceneString(alloc, scene_src, "wf_surface.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    integrateWavefront(&scene, &opts, &stats);
    try t.expect(stats.total_rays > 0);
    try t.expectEqual(@as(i64, 16 * 16 * 4), stats.samples_completed);
    try t.expectApproxEqAbs(@as(Float, 0.25), stats.splat_scale, 1e-6);

    const check = try verifyFilmFiniteAndPositive(&scene, stats.splat_scale);
    try t.expect(check.mean_luma > 0.05);
    try t.expectEqual(@as(usize, 16 * 16), check.nonzero_pixels);

    // Also test non-dimension-indexed sampler (independent) + spp_override
    const indep_src =
        \\LookAt 0 0 -5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "rgb" "integer xresolution" [ 12 ] "integer yresolution" [ 12 ]
        \\Sampler "independent" "integer pixelsamples" [ 2 ]
        \\Integrator "volpath" "integer maxdepth" [ 4 ]
        \\WorldBegin
        \\    LightSource "infinite" "rgb L" [ 0.4 0.4 0.4 ]
        \\    AttributeBegin
        \\        Material "diffuse" "rgb reflectance" [ 0.6 0.6 0.6 ]
        \\        Shape "sphere" "float radius" [ 1.0 ]
        \\    AttributeEnd
    ;
    var opts2 = sc.SceneOverrides.default();
    opts2.quiet = true;
    opts2.spp_override = 3;
    var scene2 = try sc.loadSceneString(alloc, indep_src, "wf_indep.pbrt", opts2, &perr);
    defer scene2.deinit();

    var stats2 = common.RenderStats{};
    integrateWavefront(&scene2, &opts2, &stats2);
    try t.expectEqual(@as(i64, 12 * 12 * 3), stats2.samples_completed);
    const check2 = try verifyFilmFiniteAndPositive(&scene2, stats2.splat_scale);
    try t.expect(check2.mean_luma > 0.1);
}

test "wavefront homogeneous participating medium + interface boundary" {
    const t = std.testing;
    const alloc = t.allocator;

    const med_src =
        \\LookAt 0 0 -5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "rgb" "integer xresolution" [ 16 ] "integer yresolution" [ 16 ]
        \\Sampler "zsobol" "integer pixelsamples" [ 4 ]
        \\Integrator "volpath" "integer maxdepth" [ 5 ]
        \\WorldBegin
        \\    MakeNamedMedium "fog" "string type" "homogeneous"
        \\        "rgb sigma_a" [ 0.05 0.08 0.1 ]
        \\        "rgb sigma_s" [ 0.4 0.4 0.4 ]
        \\        "float scale" [ 1.0 ]
        \\        "float g" [ 0.3 ]
        \\    LightSource "infinite" "rgb L" [ 0.5 0.5 0.6 ]
        \\    LightSource "point" "point3 from" [ 0 3 -2 ] "rgb I" [ 25 25 25 ]
        \\    AttributeBegin
        \\        Material "interface"
        \\        MediumInterface "fog" ""
        \\        Shape "sphere" "float radius" [ 2.2 ]
        \\    AttributeEnd
        \\    AttributeBegin
        \\        Material "diffuse" "rgb reflectance" [ 0.7 0.3 0.2 ]
        \\        Shape "sphere" "float radius" [ 0.8 ]
        \\    AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var opts = sc.SceneOverrides.default();
    opts.quiet = true;

    // The corrected v4 free-flight stream leaves no dark pixels at seed
    // zero. Exercise the exact location of one dark pixel in each width.
    opts.seed = if (Float == f32) 13 else 1;
    for ([_]i32{ 4, 8 }) |spp| {
        opts.spp_override = spp;
        var scene = try sc.loadSceneString(alloc, med_src, "wf_medium.pbrt", opts, &perr);
        defer scene.deinit();

        var stats = common.RenderStats{};
        integrateWavefront(&scene, &opts, &stats);
        const samples: i64 = 16 * 16 * spp;
        try t.expect(stats.total_rays > samples);
        try t.expectEqual(samples, stats.samples_completed);

        const check = try verifyFilmFiniteAndPositive(&scene, stats.splat_scale);
        try t.expect(check.mean_luma > 0.05);
        if (spp == 4) {
            const pos = if (Float == f32) Point2i.init(15, 5) else Point2i.init(11, 10);
            const dark = scene.film.getPixelRgb(pos, stats.splat_scale);
            try t.expect(dark.x == 0 and dark.y == 0 and dark.z == 0);
        }
        const expected: usize = if (spp == 4) 255 else 256;
        try t.expectEqual(expected, check.nonzero_pixels);
    }
}

test "wavefront subsurface material (TabulatedBSSRDF probe + exit NEE & Sw)" {
    const t = std.testing;
    const alloc = t.allocator;

    const sss_src =
        \\LookAt 0 0 -4  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 40 ]
        \\Film "rgb" "integer xresolution" [ 16 ] "integer yresolution" [ 16 ]
        \\Sampler "zsobol" "integer pixelsamples" [ 4 ]
        \\Integrator "volpath" "integer maxdepth" [ 5 ]
        \\WorldBegin
        \\    LightSource "infinite" "rgb L" [ 0.4 0.4 0.4 ]
        \\    AttributeBegin
        \\        AreaLightSource "diffuse" "rgb L" [ 12 10 8 ] "bool twosided" true
        \\        Material "diffuse" "rgb reflectance" [ 0.5 0.5 0.5 ]
        \\        Shape "trianglemesh"
        \\            "integer indices" [ 0 1 2  0 2 3 ]
        \\            "point3 P" [ -1 2.2 -1   1 2.2 -1   1 2.2 1   -1 2.2 1 ]
        \\    AttributeEnd
        \\    AttributeBegin
        \\        Material "subsurface" "string name" "Wholemilk" "float scale" [ 1.0 ] "float eta" [ 1.33 ]
        \\        Shape "sphere" "float radius" [ 1.0 ]
        \\    AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var opts = sc.SceneOverrides.default();
    opts.quiet = true;

    var scene = try sc.loadSceneString(alloc, sss_src, "wf_sss.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    integrateWavefront(&scene, &opts, &stats);
    try t.expect(stats.total_rays > 16 * 16 * 4);
    try t.expectEqual(@as(i64, 16 * 16 * 4), stats.samples_completed);

    const check = try verifyFilmFiniteAndPositive(&scene, stats.splat_scale);
    try t.expect(check.mean_luma > 0.05);
    try t.expect(check.nonzero_pixels >= 200);
    // Center pixel hits the subsurface sphere directly and must receive positive radiance
    const center_rgb = scene.film.getPixelRgb(Point2i.init(8, 8), stats.splat_scale);
    try t.expect(center_rgb.x + center_rgb.y + center_rgb.z > 0.0);
}

test "wavefront emissive medium, mixed subsurface & single-vs-multi-thread bit-exact parity" {
    const t = std.testing;
    const alloc = t.allocator;

    const mixed_src =
        \\LookAt 0 0 -4.5  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "rgb" "integer xresolution" [ 16 ] "integer yresolution" [ 16 ]
        \\Sampler "zsobol" "integer pixelsamples" [ 4 ]
        \\Integrator "volpath" "integer maxdepth" [ 5 ]
        \\WorldBegin
        \\    MakeNamedMedium "glow" "string type" "homogeneous"
        \\        "rgb sigma_a" [ 0.2 0.2 0.2 ]
        \\        "rgb sigma_s" [ 0.1 0.1 0.1 ]
        \\        "rgb Le" [ 1.5 0.8 0.3 ]
        \\        "float scale" [ 1.0 ]
        \\    MakeNamedMaterial "sub_m" "string type" "subsurface"
        \\        "string name" "Wholemilk" "float scale" [ 1.0 ] "float eta" [ 1.33 ]
        \\    MakeNamedMaterial "dif_m" "string type" "diffuse" "rgb reflectance" [ 0.6 0.4 0.3 ]
        \\    MakeNamedMaterial "mix_sub" "string type" "mix"
        \\        "string materials" [ "sub_m" "dif_m" ] "float amount" [ 0.5 ]
        \\    LightSource "infinite" "rgb L" [ 0.3 0.3 0.35 ]
        \\    AttributeBegin
        \\        Material "interface"
        \\        MediumInterface "glow" ""
        \\        Shape "sphere" "float radius" [ 2.0 ]
        \\    AttributeEnd
        \\    AttributeBegin
        \\        NamedMaterial "mix_sub"
        \\        Shape "sphere" "float radius" [ 0.9 ]
        \\    AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    const prev_threads = thread.getNumThreads();
    defer thread.setNumThreads(prev_threads);

    var opts1 = sc.SceneOverrides.default();
    opts1.quiet = true;
    opts1.n_threads = 1;
    var scene1 = try sc.loadSceneString(alloc, mixed_src, "wf_mix1.pbrt", opts1, &perr);
    defer scene1.deinit();
    var stats1 = common.RenderStats{};
    integrateWavefront(&scene1, &opts1, &stats1);
    const check1 = try verifyFilmFiniteAndPositive(&scene1, stats1.splat_scale);
    try t.expect(check1.mean_luma > 0.1);

    var opts4 = sc.SceneOverrides.default();
    opts4.quiet = true;
    opts4.n_threads = 4;
    var scene4 = try sc.loadSceneString(alloc, mixed_src, "wf_mix4.pbrt", opts4, &perr);
    defer scene4.deinit();
    var stats4 = common.RenderStats{};
    integrateWavefront(&scene4, &opts4, &stats4);
    try t.expectEqual(stats1.samples_completed, stats4.samples_completed);
    try t.expectEqual(stats1.total_rays, stats4.total_rays);

    // Spatially disjoint tiles => 1-thread and 4-thread renders must be bit-exact per pixel!
    var py: i32 = 0;
    while (py < 16) : (py += 1) {
        var px: i32 = 0;
        while (px < 16) : (px += 1) {
            const c1 = scene1.film.getPixelRgb(Point2i.init(px, py), stats1.splat_scale);
            const c4 = scene4.film.getPixelRgb(Point2i.init(px, py), stats4.splat_scale);
            try t.expectEqual(c1.x, c4.x);
            try t.expectEqual(c1.y, c4.y);
            try t.expectEqual(c1.z, c4.z);
        }
    }
}

test "wavefront GBufferFilm, SpectralFilm, KdTree & BSDF regularize" {
    const t = std.testing;
    const alloc = t.allocator;

    const gbuf_src =
        \\LookAt 0 0 -4  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "gbuffer" "integer xresolution" [ 12 ] "integer yresolution" [ 12 ]
        \\Sampler "halton" "integer pixelsamples" [ 4 ]
        \\Integrator "volpath" "integer maxdepth" [ 4 ] "bool regularize" true
        \\Accelerator "kdtree"
        \\WorldBegin
        \\    LightSource "infinite" "rgb L" [ 0.6 0.5 0.4 ]
        \\    AttributeBegin
        \\        Material "coateddiffuse" "rgb reflectance" [ 0.6 0.3 0.2 ] "float roughness" [ 0.1 ]
        \\        Shape "sphere" "float radius" [ 1.0 ]
        \\    AttributeEnd
    ;

    var perr: sc.ParseError = .{};
    var opts = sc.SceneOverrides.default();
    opts.quiet = true;

    var scene_g = try sc.loadSceneString(alloc, gbuf_src, "wf_gbuf.pbrt", opts, &perr);
    defer scene_g.deinit();

    var stats_g = common.RenderStats{};
    integrateWavefront(&scene_g, &opts, &stats_g);
    const check_g = try verifyFilmFiniteAndPositive(&scene_g, stats_g.splat_scale);
    try t.expect(check_g.mean_luma > 0.05);
    // Center pixel hits sphere => GBuffer weight sum > 0
    const center_idx: usize = 6 * 12 + 6;
    try t.expect(scene_g.film.gbuf_pixels[center_idx].gbuffer_weight_sum > 0.0);

    const spec_src =
        \\LookAt 0 0 -4  0 0 0  0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\Film "spectral" "integer xresolution" [ 10 ] "integer yresolution" [ 10 ] "integer nbuckets" [ 8 ]
        \\Sampler "sobol" "integer pixelsamples" [ 4 ]
        \\Integrator "volpath" "integer maxdepth" [ 3 ]
        \\WorldBegin
        \\    LightSource "infinite" "rgb L" [ 0.5 0.6 0.7 ]
        \\    AttributeBegin
        \\        Material "diffuse" "rgb reflectance" [ 0.5 0.5 0.5 ]
        \\        Shape "sphere" "float radius" [ 1.0 ]
        \\    AttributeEnd
    ;

    var scene_s = try sc.loadSceneString(alloc, spec_src, "wf_spec.pbrt", opts, &perr);
    defer scene_s.deinit();

    var stats_s = common.RenderStats{};
    integrateWavefront(&scene_s, &opts, &stats_s);
    const check_s = try verifyFilmFiniteAndPositive(&scene_s, stats_s.splat_scale);
    try t.expect(check_s.mean_luma > 0.05);
}
