// zig/src/integrators/sppm.zig — Stochastic Progressive Photon Mapping (SPPM) Integrator.
// Zero-CRT pure Zig 0.17.1 port of c/src/integrators/sppm.c with exact pbrt-v4 parity (FP32 & FP64):
//   - Rejects SpectralFilm pre-render with clear stderr message & SppmError.UnsupportedSpectralFilm
//   - Iterative parallel camera pass (16x16 tiles) with specular ray differentials
//     (common.spawnRayDiff), transparent "interface" skipping, MIS direct lighting
//     (SampleLd + 1-bounce BSDF MIS), and visible-point generation (diffuse or glossy at max_depth)
//   - Parallel visible-point AABB / max-radius reduction and lock-free 3D spatial hash grid
//     (NextPrime(n_pixels) bucket count, Hash(Point3i) % hash_size, per-worker arena checkout, CAS)
//   - Deterministic chunked 64-photon block replay across arbitrary thread counts (1 vs 2 vs 4
//     bitwise identical!), scrambled-Halton photon shooting (PowerLightSampler, explicit left-to-right
//     Sample1D/Sample2D order, no adjoint correction on photon bounces matching v4)
//   - Progressive radius reduction (gamma = 2/3) & flux (tau) update with exact v4 rounding order
//   - Periodic image writes via sppm_write_freq and final sensor-RGB reconstruction into scene.film
const std = @import("std");
const types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const primes_data = @import("../data/primes_data.zig");
const vm = @import("../core/vecmath.zig");
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const bxdf = @import("../core/bxdf.zig");
const tex = @import("../core/texture.zig");
const fc = @import("../core/film_camera.zig");
const shapes = @import("../geo/shapes.zig");
const lights = @import("../geo/lights.zig");
const material = @import("../scene/material.zig");
const sc = @import("../scene/scene.zig");
const common = @import("common.zig");

const Float = types.Float;
const Float4 = types.Float4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Point2i = vm.Point2i;
const Bounds3 = vm.Bounds3;
const Ray = vm.Ray;
const RayDiff = vm.RayDiff;
const SurfaceInteraction = vm.SurfaceInteraction;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const BSDF = material.BSDF;
const TransportMode = bxdf.TransportMode;
const BxDFReflTransFlags = bxdf.BxDFReflTransFlags;

pub const SppmError = error{
    UnsupportedSpectralFilm,
    InvalidPixelBounds,
    OutOfMemory,
};

// ============================================================================
// 1. SPPM Pixel, Accumulator, Spatial Hash Grid & Iteration Context Types
// ============================================================================

const SppmVisiblePoint = struct {
    p: Vec3 = .{},
    wo: Vec3 = .{},
    bsdf: BSDF = .{},
    beta: SampledSpectrum = spec.specZero(),
    secondary_terminated: bool = false,
    valid: bool = false,
};

const SppmPixel = struct {
    radius: Float = 1.0,
    ld: Vec3 = .{}, // accumulated direct lighting (sensor RGB)
    tau: Vec3 = .{}, // accumulated total indirect flux (sensor RGB)
    n: Float = 0.0, // effective photon count N
    vp: SppmVisiblePoint = .{},
};

/// Updated in photon order, then consumed in parallel across pixels.
const SppmPhotonAcc = struct {
    phi: Vec3 = .{},
    m: u32 = 0,
};

// A record is one accepted grid hit, including hits with zero flux. Do not
// pre-sum per task: regrouping additions changes the single-thread FP32 sum.
const photons_per_block: i64 = 64;
const blocks_per_batch: i64 = 128;
const deposits_per_block: usize = 4096;

inline fn sppmBlockEnd(lo: i64, n: i64) i64 {
    return if (n - lo < photons_per_block) n else lo + photons_per_block;
}

inline fn sppmBlockCount(photons: i64) i64 {
    const blocks = @divTrunc(photons - 1, photons_per_block) + 1;
    return if (blocks < blocks_per_batch) blocks else blocks_per_batch;
}

const SppmDeposit = struct {
    pixel: u32,
    phi: Vec3,
};

const SppmBlock = struct {
    count: u32 = 0,
    hits: [deposits_per_block]SppmDeposit = undefined,
};

/// v4 visits every bucket entry, even when cells for one visible point collide.
const SppmPixelListNode = struct {
    next: ?*SppmPixelListNode,
    pixel_idx: u32,
};

const SppmBoundsRed = struct {
    bounds: Bounds3 align(64) = Bounds3.empty(),
    max_radius: Float = 0.0,
    any_vp: bool = false,
};

const SppmCtx = struct {
    scene: *sc.Scene,
    pixels: []SppmPixel,
    accs: []SppmPhotonAcc,
    shoot_ls: *const lights.LightSampler,
    proto_sampler: *const sampling.Sampler,
    digit_perms: ?*const sampling.DigitPermTable,
    grid: []std.atomic.Value(?*SppmPixelListNode),
    hash_size: u32,

    // Per-worker arena pool for zero-contention grid insertion
    arenas: []mem.Arena,
    free_stack: []usize,
    free_top: usize,
    arena_lock: thread.SpinLock = .{},
    overflow_arena: mem.Arena,
    overflow_lock: thread.SpinLock = .{},

    b_red: []SppmBoundsRed,
    b_chunks: i64,
    total_rays: std.atomic.Value(i64) = .init(0),

    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    cw: i32,
    ch: i32,
    n_pixels: i64,
    n_iterations: i32,
    iter: i32 = 0,
    max_depth: i32,
    photons_per_iter: i64,
    inv_sqrt_spp: Float,
    disable_pixel_jitter: bool,
    disable_wavelength_jitter: bool,

    pass_swl: SampledWavelengths = .{},
    time_sample: Float = 0.0,
    photon_time: Float = 0.0,
    sensor_mat: [3]Float4 = .{ @splat(0.0), @splat(0.0), @splat(0.0) },
    hero_rgb_scale: Vec3 = .{},

    grid_bounds: Bounds3 = Bounds3.empty(),
    grid_res: [3]i32 = .{ 1, 1, 1 },
};

// Optional per-iteration radius history from last SPPM render (for unit tests / diagnostics)
const sppm_radius_hist_cap: usize = 256;
var g_sppm_last_hist_count: usize = 0;
var g_sppm_last_mean_radius: [sppm_radius_hist_cap]Float = @splat(0.0);
var g_sppm_last_max_radius: [sppm_radius_hist_cap]Float = @splat(0.0);

pub fn getLastRadiusHistory(out_mean: ?[]Float, out_max: ?[]Float) usize {
    const cnt = g_sppm_last_hist_count;
    if (out_mean) |om| {
        const n = @min(cnt, om.len);
        @memcpy(om[0..n], g_sppm_last_mean_radius[0..n]);
    }
    if (out_max) |ox| {
        const n = @min(cnt, ox.len);
        @memcpy(ox[0..n], g_sppm_last_max_radius[0..n]);
    }
    return cnt;
}

// ============================================================================
// 2. Small Math, Color, Halton, Grid & Ray Helpers
// ============================================================================

inline fn sppmDot4(a: Float4, b: Float4) Float {
    const p = a * b;
    return (p[0] + p[1]) + (p[2] + p[3]);
}

inline fn sppmSpecToSensorRgb(ctx: *const SppmCtx, L: SampledSpectrum, secondary_terminated: bool) Vec3 {
    if (secondary_terminated) {
        return ctx.hero_rgb_scale.scale(L[0]);
    }
    return Vec3.init(
        sppmDot4(L, ctx.sensor_mat[0]),
        sppmDot4(L, ctx.sensor_mat[1]),
        sppmDot4(L, ctx.sensor_mat[2]),
    );
}

inline fn sppmAddLd(dst: *Vec3, ctx: *const SppmCtx, L: SampledSpectrum, secondary_terminated: bool) void {
    if (secondary_terminated) {
        if (L[0] == 0.0) return;
    } else if (spec.specIsZero(L)) {
        return;
    }
    const rgb = sppmSpecToSensorRgb(ctx, L, secondary_terminated);
    if (math.cfIsfinite(rgb.x) and math.cfIsfinite(rgb.y) and math.cfIsfinite(rgb.z)) {
        dst.x += rgb.x;
        dst.y += rgb.y;
        dst.z += rgb.z;
    }
}

/// Exact pbrt-v4 ScrambledRadicalInverse using DigitPermTable.
fn sppmScrambledRadicalInverse(dim: i32, a_in: u64, tbl_opt: ?*const sampling.DigitPermTable) Float {
    const base_index: usize = @intCast(@mod(dim, @as(i32, sampling.prime_table_size)));
    const tbl = tbl_opt orelse return sampling.radicalInverse(base_index, a_in);
    if (tbl.perms.len == 0) return sampling.radicalInverse(base_index, a_in);

    const base: u32 = @intCast(primes_data.primes[base_index]);
    const base_u64: u64 = @intCast(base);
    const limit: u64 = (~@as(u64, 0)) / base_u64 - base_u64;
    const inv_base: Float = 1.0 / @as(Float, @floatFromInt(base));
    var inv_base_m: Float = 1.0;
    var rev: u64 = 0;
    var digit_idx: i32 = 0;
    const perms = tbl.perms[@intCast(tbl.offsets[base_index])..];
    const max_digits = tbl.n_digits[base_index];
    var a = a_in;
    while (1.0 - @as(Float, @floatFromInt(base - 1)) * inv_base_m < 1.0 and
        rev < limit and digit_idx < max_digits)
    {
        const next = a / base_u64;
        const dv: u32 = @intCast(a - next * base_u64);
        const pidx: usize = @intCast(digit_idx * @as(i32, @intCast(base)) + @as(i32, @intCast(dv)));
        rev = rev * base_u64 + @as(u64, perms[pidx]);
        inv_base_m *= inv_base;
        digit_idx += 1;
        a = next;
    }
    return types.fmin(inv_base_m * @as(Float, @floatFromInt(rev)), types.one_minus_eps);
}

inline fn sppmHalton1D(dim: *i32, halton_index: u64, tbl_opt: ?*const sampling.DigitPermTable) Float {
    const u_val = sppmScrambledRadicalInverse(dim.*, halton_index, tbl_opt);
    dim.* += 1;
    return u_val;
}

inline fn sppmHalton2D(dim: *i32, halton_index: u64, tbl_opt: ?*const sampling.DigitPermTable) Vec2 {
    const a0 = sppmScrambledRadicalInverse(dim.*, halton_index, tbl_opt);
    const a1 = sppmScrambledRadicalInverse(dim.* + 1, halton_index, tbl_opt);
    dim.* += 2;
    return Vec2.init(a0, a1);
}

inline fn sppmSafeClampI32(v: Float, lo: i32, hi: i32) i32 {
    if (!math.cfIsfinite(v) or v <= @as(Float, @floatFromInt(lo))) return lo;
    if (v >= @as(Float, @floatFromInt(hi))) return hi;
    return std.math.clamp(@as(i32, @intFromFloat(v)), lo, hi);
}

inline fn sppmToGrid(p: Vec3, bounds: Bounds3, grid_res: [3]i32, out: *[3]i32) bool {
    var in_bounds = true;
    const diag = bounds.diagonal();
    const rel = p.sub(bounds.pmin);
    const r = [3]Float{ rel.x, rel.y, rel.z };
    const d = [3]Float{ diag.x, diag.y, diag.z };
    for (0..3) |axis| {
        if (!(d[axis] > 0.0) or !math.cfIsfinite(r[axis]) or !math.cfIsfinite(d[axis])) {
            out[axis] = 0;
            in_bounds = false;
            continue;
        }
        // v4 casts toward zero, so coordinates in (-1,0) are in cell zero.
        const fl = (r[axis] / d[axis]) * @as(Float, @floatFromInt(grid_res[axis]));
        if (!math.cfIsfinite(fl) or fl <= -1.0) {
            out[axis] = 0;
            in_bounds = false;
        } else if (fl >= @as(Float, @floatFromInt(grid_res[axis]))) {
            out[axis] = grid_res[axis] - 1;
            in_bounds = false;
        } else {
            out[axis] = std.math.clamp(@as(i32, @intFromFloat(fl)), 0, grid_res[axis] - 1);
        }
    }
    return in_bounds;
}

inline fn sppmGridHash(ix: i32, iy: i32, iz: i32, hash_size: u32) u32 {
    return @intCast(vm.hashI32_3(ix, iy, iz) % @as(u64, hash_size));
}

/// Same result as NextPrime(nPixels), including 1 -> 1 and 2 -> 3.
fn sppmHashTableSize(n_pixels: i64) u32 {
    var n: u32 = @as(u32, @intCast(n_pixels)) | 1;
    while (true) : (n += 2) {
        var d: u32 = 3;
        while (@as(u64, d) * @as(u64, d) <= @as(u64, n) and (n % d) != 0) : (d += 2) {}
        if (@as(u64, d) * @as(u64, d) > @as(u64, n)) return n;
    }
}

fn ensureWorkerPool(opts: *const sc.SceneOverrides) void {
    if (opts.n_threads > 0) {
        thread.setNumThreads(@intCast(opts.n_threads));
    } else if (thread.getNumThreads() <= 1 and thread.getCpuCount() > 1) {
        thread.setNumThreads(0);
    }
}

const CameraPrototypeSampler = struct {
    sampler: sampling.Sampler,
    owned: bool,

    fn init(alloc: std.mem.Allocator, scene: *const sc.Scene, n_iterations: i32) !CameraPrototypeSampler {
        if (n_iterations == scene.sampler.spp) {
            return .{ .sampler = scene.sampler.clone(), .owned = false };
        }
        const seed = scene.sampler.seed;
        if (scene.sampler.kind == .stratified) {
            var side: i32 = @intFromFloat(math.cfSqrt(@as(Float, @floatFromInt(n_iterations))));
            if (side < 1) side = 1;
            const sy = @divTrunc(n_iterations + side - 1, side);
            return .{
                .sampler = sampling.Sampler.initStratified(side, sy, scene.sampler.strat_jitter, seed),
                .owned = true,
            };
        }
        return .{
            .sampler = try sampling.Sampler.init(
                alloc,
                scene.sampler.kind,
                n_iterations,
                scene.film.full_resolution,
                scene.sampler.randomize,
                seed,
            ),
            .owned = true,
        };
    }

    fn deinit(self: *CameraPrototypeSampler, alloc: std.mem.Allocator) void {
        if (self.owned) {
            self.sampler.deinit(alloc);
            self.owned = false;
        }
    }
};

// ============================================================================
// 3. Pass 1: Direct Lighting (SampleLd) & Camera Visible-Point Worker
// ============================================================================

fn sppmSampleLd(
    ctx: *const SppmCtx,
    si: *const SurfaceInteraction,
    bsdf: *const BSDF,
    swl: *const SampledWavelengths,
    sampler: *sampling.Sampler,
    ray_cnt: *i64,
) SampledSpectrum {
    const scene = ctx.scene;
    const flags = bsdf.flags();

    // Consume sampler dimensions unconditionally to match pbrt-v4 alignment
    const u_ls = sampler.get1D();
    const u_light = sampler.get2D();

    if (scene.lights.len == 0 or !flags.isNonSpecular()) return spec.specZero();
    const light_sampler = if (scene.light_sampler) |*ls| ls else return spec.specZero();

    var lctx = lights.LightSampleContext.fromSi(si);
    if (flags.isReflective() and !flags.isTransmissive()) {
        lctx.p = vm.offsetRayOrigin(si.p, si.p_err, si.n, si.wo);
        lctx.p_err = Vec3.zero();
    } else if (flags.isTransmissive() and !flags.isReflective()) {
        lctx.p = vm.offsetRayOrigin(si.p, si.p_err, si.n, si.wo.neg());
        lctx.p_err = Vec3.zero();
    }

    const sl = light_sampler.sample(lctx, u_ls) orelse return spec.specZero();
    if (sl.light_idx < 0 or @as(usize, @intCast(sl.light_idx)) >= scene.lights.len or !(sl.pmf > 0.0)) {
        return spec.specZero();
    }

    const light = &scene.lights[@intCast(sl.light_idx)];
    const ls = light.sampleLi(
        lctx,
        u_light,
        swl,
        true,
        tex.evalAlphaCallback,
        @ptrCast(@constCast(&scene.textures)),
    );
    if (!ls.valid or !(ls.pdf > 0.0) or !spec.specAnyNonzero(ls.L)) return spec.specZero();

    var p_b: Float = 0.0;
    const f_raw = if (ls.is_delta)
        bsdf.f(si.wo, ls.wi, .radiance)
    else
        bsdf.fAndPdf(si.wo, ls.wi, .radiance, BxDFReflTransFlags.all, &p_b);
    const f = f_raw * spec.specSplat(Vec3.absDotNormal(ls.wi, si.shading.n));
    if (!spec.specAnyNonzero(f)) return spec.specZero();

    if (!common.surfaceUnoccluded(
        scene,
        si.p,
        si.p_err,
        si.n,
        ls.p_light,
        ls.p_light_err,
        ls.n_light,
        si.time,
        ray_cnt,
    )) {
        return spec.specZero();
    }

    const p_l = sl.pmf * ls.pdf;
    if (ls.is_delta) {
        return (ls.L * f) * spec.specSplat(1.0 / p_l);
    }

    const w_l = sampling.powerHeuristic(1, p_l, 1, p_b);
    return (ls.L * f) * spec.specSplat(w_l / p_l);
}

fn sppmCameraWorker(ctx: *SppmCtx, tx0: i32, ty0: i32, tx1: i32, ty1: i32) void {
    const scene = ctx.scene;
    const pixels = ctx.pixels;

    var sampler = ctx.proto_sampler.clone();

    var local_rays: i64 = 0;
    const iter = ctx.iter;
    const max_depth = ctx.max_depth;
    const bx0 = ctx.x0;
    const by0 = ctx.y0;
    const cw: i64 = @intCast(ctx.cw);

    var py = ty0;
    while (py < ty1) : (py += 1) {
        const row: i64 = @as(i64, py - by0) * cw;
        var px = tx0;
        while (px < tx1) : (px += 1) {
            sampler.startPixel(Point2i.init(px, py), iter, 0);

            // GetCameraSample consumes all dimensions even when jitter is off.
            const u_pix = sampler.getPixel2D();
            const fs_s = scene.film.filter.sample(u_pix);
            _ = sampler.get1D();
            const lens_s = sampler.get2D();
            var cs = fc.CameraSample{
                .p_film = Vec2.init(
                    @as(Float, @floatFromInt(px)) + fs_s.p.x + 0.5,
                    @as(Float, @floatFromInt(py)) + fs_s.p.y + 0.5,
                ),
                .time = ctx.time_sample,
                .p_lens = lens_s,
                .filter_weight = fs_s.weight,
            };
            if (ctx.disable_pixel_jitter) {
                cs.p_film = Vec2.init(
                    @as(Float, @floatFromInt(px)) + 0.5,
                    @as(Float, @floatFromInt(py)) + 0.5,
                );
                cs.p_lens = Vec2.init(0.5, 0.5);
                cs.filter_weight = 1.0;
            }

            var swl = ctx.pass_swl;
            var rd = RayDiff{};
            const cam_w = scene.camera.generateRayDifferential(cs, &swl, &rd);
            if (!(cam_w > 0.0) or !(rd.ray.d.lenSq() > 0.0)) continue;
            if (!ctx.disable_pixel_jitter and rd.has_diffs) {
                rd.scaleDifferentials(ctx.inv_sqrt_spp);
            }

            const pixel = &pixels[@intCast(row + @as(i64, px - bx0))];
            var beta = spec.specSplat(cam_w);
            var eta_scale: Float = 1.0;
            var p_b: Float = 0.0;
            var specular_bounce = true;
            var have_vp = false;
            var prev_ctx = lights.LightSampleContext{};
            var depth: i32 = 0;
            var null_cnt: i32 = 0;

            while (true) {
                local_rays += 1;
                const maybe_hit = scene.intersectAlpha(rd.ray, types.inf, shapes.alpha_u_hash);
                if (maybe_hit == null) {
                    if (scene.infinite_lights.len > 0) {
                        var L = spec.specZero();
                        for (scene.infinite_lights) |ilid| {
                            if (ilid < 0 or @as(usize, @intCast(ilid)) >= scene.lights.len) continue;
                            const lt = &scene.lights[@intCast(ilid)];
                            const Le = lt.le(rd.ray, &swl);
                            if (!spec.specAnyNonzero(Le)) continue;
                            if (depth == 0 or specular_bounce) {
                                L = L + beta * Le;
                            } else {
                                const pmf = if (scene.light_sampler) |*ls| ls.pmf(prev_ctx, ilid) else @as(Float, 0.0);
                                const p_l = pmf * lt.pdfLi(prev_ctx, rd.ray.d, true);
                                const w_b = sampling.powerHeuristic(1, p_b, 1, p_l);
                                L = L + beta * (spec.specSplat(w_b) * Le);
                            }
                        }
                        sppmAddLd(&pixel.ld, ctx, L, swl.secondary_terminated);
                    }
                    break;
                }

                const hit = maybe_hit.?;
                var si = hit.si;
                fc.computeDifferentials(&si, &rd, &scene.camera, ctx.n_iterations);

                const bsdf = scene.evalBsdf(&si, &swl, -1.0, true, .radiance, null) orelse {
                    null_cnt += 1;
                    if (null_cnt >= 64) break;
                    const next_med = if (Vec3.dot(rd.ray.d, si.n) > 0.0) si.medium_outside else si.medium_inside;
                    rd.ray = Ray.init(
                        vm.offsetRayOrigin(si.p, si.p_err, si.n, rd.ray.d),
                        rd.ray.d,
                        rd.ray.time,
                        next_med,
                    );
                    if (rd.has_diffs and math.cfIsfinite(hit.t_hit)) {
                        rd.rx_o = rd.rx_o.add(rd.rx_d.scale(hit.t_hit));
                        rd.ry_o = rd.ry_o.add(rd.ry_d.scale(hit.t_hit));
                    }
                    continue;
                };
                null_cnt = 0;

                const wo = rd.ray.d.neg();
                if (si.area_light_id >= 0 and @as(usize, @intCast(si.area_light_id)) < scene.lights.len) {
                    const alt = &scene.lights[@intCast(si.area_light_id)];
                    const Le = alt.lArea(
                        si.p,
                        si.n,
                        si.uv,
                        wo,
                        &swl,
                        tex.evalAlphaCallback,
                        @ptrCast(@constCast(&scene.textures)),
                    );
                    if (spec.specAnyNonzero(Le)) {
                        const L_emit = if (depth == 0 or specular_bounce)
                            beta * Le
                        else blk: {
                            const pmf = if (scene.light_sampler) |*ls| ls.pmf(prev_ctx, si.area_light_id) else @as(Float, 0.0);
                            const p_l = pmf * alt.pdfLi(prev_ctx, rd.ray.d, true);
                            const w_l = sampling.powerHeuristic(1, p_b, 1, p_l);
                            break :blk beta * (spec.specSplat(w_l) * Le);
                        };
                        sppmAddLd(&pixel.ld, ctx, L_emit, swl.secondary_terminated);
                    }
                }

                const hit_depth = depth;
                depth += 1;
                if (hit_depth == max_depth or have_vp) break;

                const Ld = sppmSampleLd(ctx, &si, &bsdf, &swl, &sampler, &local_rays);
                if (spec.specAnyNonzero(Ld)) {
                    sppmAddLd(&pixel.ld, ctx, beta * Ld, swl.secondary_terminated);
                }

                const flags = bsdf.flags();
                if (flags.isDiffuse() or (flags.isGlossy() and depth == max_depth)) {
                    pixel.vp = .{
                        .p = si.p,
                        .wo = wo,
                        .bsdf = bsdf,
                        .beta = beta,
                        .secondary_terminated = swl.secondary_terminated,
                        .valid = true,
                    };
                    have_vp = true;
                }

                const uc = sampler.get1D();
                const u_bsdf = sampler.get2D();
                const bs = bsdf.sampleFSwl(wo, uc, u_bsdf, .radiance, BxDFReflTransFlags.all, &swl);
                if (!bs.valid or !(bs.pdf > 0.0) or !spec.specAnyNonzero(bs.f)) break;

                specular_bounce = bs.flags.isSpecular();
                if (bs.flags.isTransmissive()) {
                    eta_scale *= bs.eta * bs.eta;
                }

                beta *= common.surfaceWeight(bs.f, Vec3.absDotNormal(bs.wi, si.shading.n), bs.pdf);
                if (spec.specHasNan(beta) or !spec.specAnyNonzero(beta)) break;

                p_b = if (bs.pdf_is_proportional)
                    bsdf.pdf(wo, bs.wi, .radiance, BxDFReflTransFlags.all)
                else
                    bs.pdf;

                const rr_beta = beta * spec.specSplat(eta_scale);
                const max_rr = spec.specMaxComp(rr_beta);
                if (!math.cfIsfinite(max_rr)) break;
                if (max_rr < 1.0) {
                    const q = types.fmax(0.05, 1.0 - max_rr);
                    if (sampler.get1D() < q) break;
                    const survive = 1.0 - q;
                    if (!(survive > 0.0)) break;
                    beta /= spec.specSplat(survive);
                }

                rd = common.spawnRayDiff(&si, &rd, bs.wi, bs.flags, bs.eta);
                prev_ctx = lights.LightSampleContext.fromSi(&si);
            }
        }
    }

    _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
}

// ============================================================================
// 4. Pass 2: Parallel Bounds Reduction & Lock-Free Spatial Hash Grid Insert
// ============================================================================

fn sppmBoundsWorker(ctx: *SppmCtx, start: usize, end: usize) void {
    const pixels = ctx.pixels;
    const n_pixels = ctx.n_pixels;
    const n_chunks = ctx.b_chunks;

    var ci = start;
    while (ci < end) : (ci += 1) {
        const ci_i64: i64 = @intCast(ci);
        const lo: usize = @intCast(@divTrunc(ci_i64 * n_pixels, n_chunks));
        const hi: usize = @intCast(@divTrunc((ci_i64 + 1) * n_pixels, n_chunks));
        var gbox = Bounds3.empty();
        var max_r: Float = 0.0;
        var any = false;

        for (pixels[lo..hi]) |*p| {
            if (!p.vp.valid or !spec.specAnyNonzero(p.vp.beta)) continue;
            const r = p.radius;
            const rv = Vec3.splat(r);
            gbox = gbox.unionPt(p.vp.p.sub(rv));
            gbox = gbox.unionPt(p.vp.p.add(rv));
            if (r > max_r) max_r = r;
            any = true;
        }

        ctx.b_red[ci].bounds = gbox;
        ctx.b_red[ci].max_radius = max_r;
        ctx.b_red[ci].any_vp = any;
    }
}

fn acquireGridArena(ctx: *SppmCtx) ?usize {
    ctx.arena_lock.lock();
    defer ctx.arena_lock.unlock();
    if (ctx.free_top == 0) return null;
    ctx.free_top -= 1;
    return ctx.free_stack[ctx.free_top];
}

fn releaseGridArena(ctx: *SppmCtx, slot: usize) void {
    ctx.arena_lock.lock();
    defer ctx.arena_lock.unlock();
    ctx.free_stack[ctx.free_top] = slot;
    ctx.free_top += 1;
}

fn allocGridNode(ctx: *SppmCtx, arena_slot: ?usize) ?*SppmPixelListNode {
    if (arena_slot) |slot| {
        return ctx.arenas[slot].allocator().create(SppmPixelListNode) catch null;
    }
    ctx.overflow_lock.lock();
    defer ctx.overflow_lock.unlock();
    return ctx.overflow_arena.allocator().create(SppmPixelListNode) catch null;
}

fn sppmGridInsertWorker(ctx: *SppmCtx, tx0: i32, ty0: i32, tx1: i32, ty1: i32) void {
    const pixels = ctx.pixels;
    const grid = ctx.grid;
    const arena_slot = acquireGridArena(ctx);
    defer if (arena_slot) |slot| releaseGridArena(ctx, slot);

    const gbounds = ctx.grid_bounds;
    const hash_size = ctx.hash_size;
    const bx0 = ctx.x0;
    const by0 = ctx.y0;
    const cw: i64 = @intCast(ctx.cw);

    var py = ty0;
    while (py < ty1) : (py += 1) {
        const row: i64 = @as(i64, py - by0) * cw;
        var px = tx0;
        while (px < tx1) : (px += 1) {
            const pidx: i64 = row + @as(i64, px - bx0);
            const p = &pixels[@intCast(pidx)];
            if (!p.vp.valid or !spec.specAnyNonzero(p.vp.beta)) continue;

            const rv = Vec3.splat(p.radius);
            var pmin: [3]i32 = undefined;
            var pmax: [3]i32 = undefined;
            _ = sppmToGrid(p.vp.p.sub(rv), gbounds, ctx.grid_res, &pmin);
            _ = sppmToGrid(p.vp.p.add(rv), gbounds, ctx.grid_res, &pmax);

            var gz = pmin[2];
            while (gz <= pmax[2]) : (gz += 1) {
                var gy = pmin[1];
                while (gy <= pmax[1]) : (gy += 1) {
                    var gx = pmin[0];
                    while (gx <= pmax[0]) : (gx += 1) {
                        const node = allocGridNode(ctx, arena_slot) orelse continue;
                        node.pixel_idx = @intCast(pidx);
                        const h = sppmGridHash(gx, gy, gz, hash_size);
                        var old_head = grid[h].load(.monotonic);
                        while (true) {
                            node.next = old_head;
                            if (grid[h].cmpxchgWeak(old_head, node, .release, .monotonic)) |actual| {
                                old_head = actual;
                            } else {
                                break;
                            }
                        }
                    }
                }
            }
        }
    }
}

// ============================================================================
// 5. Pass 3: Parallel Deterministic Halton Photon Shooting Worker
// ============================================================================

inline fn sppmDeposit(acc: *SppmPhotonAcc, phi: Vec3) void {
    acc.phi = acc.phi.add(phi);
    acc.m += 1;
}

/// A null log is the serial path. Overflow returns before publishing either
/// hits or ray statistics, so we can retry from the same Halton indices.
fn sppmTraceBlock(ctx: *SppmCtx, start: i64, end: i64, log_opt: ?*SppmBlock) void {
    const scene = ctx.scene;
    const pixels = ctx.pixels;
    const accs = ctx.accs;
    const grid = ctx.grid;
    const digit_perms = ctx.digit_perms;
    const gbounds = ctx.grid_bounds;
    const hash_size = ctx.hash_size;
    const max_depth = ctx.max_depth;
    const hbase: u64 = @as(u64, @intCast(ctx.iter)) * @as(u64, @intCast(ctx.photons_per_iter));

    var local_rays: i64 = 0;

    var photon_idx = start;
    while (photon_idx < end) : (photon_idx += 1) {
        const halton_index: u64 = hbase + @as(u64, @intCast(photon_idx));
        var halton_dim: i32 = 0;

        const u_l = sppmHalton1D(&halton_dim, halton_index, digit_perms);
        const sl = ctx.shoot_ls.sampleNoCtx(u_l) orelse continue;
        if (sl.light_idx < 0 or @as(usize, @intCast(sl.light_idx)) >= scene.lights.len or !(sl.pmf > 0.0)) {
            continue;
        }

        const u_light0 = sppmHalton2D(&halton_dim, halton_index, digit_perms);
        const u_light1 = sppmHalton2D(&halton_dim, halton_index, digit_perms);

        var swl = ctx.pass_swl;
        const les = scene.lights[@intCast(sl.light_idx)].sampleLe(
            u_light0,
            u_light1,
            &swl,
            ctx.photon_time,
            tex.evalAlphaCallback,
            @ptrCast(@constCast(&scene.textures)),
        );
        if (!les.valid or !(les.pdf_pos > 0.0) or !(les.pdf_dir > 0.0) or !spec.specAnyNonzero(les.L)) {
            continue;
        }

        var photon_ray = les.ray;
        const abs_cos: Float = if (les.has_surface_normal) Vec3.absDotNormal(les.n_light, photon_ray.d) else 1.0;
        const denom = sl.pmf * les.pdf_pos * les.pdf_dir;
        if (!(denom > 0.0)) continue;
        var beta = les.L * spec.specSplat(abs_cos / denom);
        if (!spec.specAnyNonzero(beta) or spec.specHasNan(beta)) continue;

        var depth: i32 = 0;
        var null_cnt: i32 = 0;
        while (depth < max_depth) {
            local_rays += 1;
            const hit = scene.intersectAlpha(photon_ray, types.inf, shapes.alpha_u_hash) orelse break;
            var si = hit.si;

            // Skip transparent "interface" surfaces before photon deposit without mutating swl
            var resolved_mat = si.material_id;
            if (scene.materials.isMix(resolved_mat)) {
                resolved_mat = scene.materials.resolveMix(&scene.textures, resolved_mat, &si, -1.0);
                si.material_id = resolved_mat;
            }
            if (scene.materials.isTransparent(resolved_mat)) {
                null_cnt += 1;
                if (null_cnt >= 64) break;
                const next_med = if (Vec3.dot(photon_ray.d, si.n) > 0.0) si.medium_outside else si.medium_inside;
                photon_ray = Ray.init(
                    vm.offsetRayOrigin(si.p, si.p_err, si.n, photon_ray.d),
                    photon_ray.d,
                    photon_ray.time,
                    next_med,
                );
                continue;
            }
            null_cnt = 0;

            // Deposit indirect photons (depth > 0; direct lighting handled in camera pass)
            if (depth > 0) {
                var pg: [3]i32 = undefined;
                if (sppmToGrid(si.p, gbounds, ctx.grid_res, &pg)) {
                    const h = sppmGridHash(pg[0], pg[1], pg[2], hash_size);
                    const wi = photon_ray.d.neg();
                    var node_opt = grid[h].load(.monotonic);
                    while (node_opt) |node| : (node_opt = node.next) {
                        if (node.next) |nxt| {
                            @prefetch(nxt, .{ .rw = .read, .locality = 3, .cache = .data });
                        }
                        const pidx = node.pixel_idx;
                        const pixel = &pixels[pidx];
                        const r = pixel.radius;
                        if (Vec3.distSq(pixel.vp.p, si.p) > r * r) continue;

                        const f_vp = pixel.vp.bsdf.f(pixel.vp.wo, wi, .radiance);
                        const phi = beta * f_vp;
                        const term = swl.secondary_terminated or pixel.vp.secondary_terminated;
                        var deposit = Vec3.zero();
                        if (if (term) (phi[0] != 0.0) else spec.specAnyNonzero(phi)) {
                            const contrib = pixel.vp.beta * phi;
                            const phi_rgb = sppmSpecToSensorRgb(ctx, contrib, term);
                            if (math.cfIsfinite(phi_rgb.x) and math.cfIsfinite(phi_rgb.y) and math.cfIsfinite(phi_rgb.z)) {
                                deposit = phi_rgb;
                            }
                        }
                        if (log_opt) |log| {
                            if (log.count < deposits_per_block) {
                                log.hits[log.count] = .{ .pixel = pidx, .phi = deposit };
                                log.count += 1;
                            } else {
                                log.count += 1; // mark the whole block for replay
                                return;
                            }
                        } else {
                            sppmDeposit(&accs[pidx], deposit);
                        }
                    }
                }
            }

            if (depth + 1 >= max_depth) break;

            fc.computeDifferentials(&si, null, &scene.camera, ctx.n_iterations);

            const photon_bsdf = scene.evalBsdf(&si, &swl, -1.0, true, .importance, null) orelse {
                null_cnt += 1;
                if (null_cnt >= 64) break;
                const next_med = if (Vec3.dot(photon_ray.d, si.n) > 0.0) si.medium_outside else si.medium_inside;
                photon_ray = Ray.init(
                    vm.offsetRayOrigin(si.p, si.p_err, si.n, photon_ray.d),
                    photon_ray.d,
                    photon_ray.time,
                    next_med,
                );
                continue;
            };

            // Sequence Sample1D before Sample2D explicitly (left-to-right).
            const uc = sppmHalton1D(&halton_dim, halton_index, digit_perms);
            const u_bsdf = sppmHalton2D(&halton_dim, halton_index, digit_perms);
            const wo = photon_ray.d.neg();
            const bs = photon_bsdf.sampleFSwl(wo, uc, u_bsdf, .importance, BxDFReflTransFlags.all, &swl);
            if (!bs.valid or !(bs.pdf > 0.0) or !spec.specAnyNonzero(bs.f)) break;

            // v4 SPPM has no BDPT adjoint correction and multiplies beta
            // before the cosine and division on this photon path.
            const bnew = ((beta * bs.f) * spec.specSplat(Vec3.absDotNormal(bs.wi, si.shading.n))) /
                spec.specSplat(bs.pdf);
            const mb_old = spec.specMaxComp(beta);
            const mb_new = spec.specMaxComp(bnew);
            if (!(mb_old > 0.0) or !(mb_new > 0.0) or !math.cfIsfinite(mb_new)) break;

            const beta_ratio = mb_new / mb_old;
            const q = types.fmax(0.0, 1.0 - beta_ratio);
            if (q > 0.0) {
                const u_rr = sppmHalton1D(&halton_dim, halton_index, digit_perms);
                if (u_rr < q) break;
                const survive = 1.0 - q;
                if (!(survive > 0.0)) break;
                beta = bnew / spec.specSplat(survive);
            } else {
                halton_dim += 1;
                beta = bnew;
            }

            const next_med = if (Vec3.dotNormal(bs.wi, si.n) > 0.0) si.medium_outside else si.medium_inside;
            photon_ray = vm.spawnRay(si.p, si.p_err, si.n, photon_ray.time, bs.wi, next_med);
            depth += 1;
        }
    }

    _ = ctx.total_rays.fetchAdd(local_rays, .monotonic);
}

const SppmBatch = struct {
    ctx: *SppmCtx,
    logs: []SppmBlock,
    first: i64,
};

fn sppmPhotonWorker(batch: *const SppmBatch, start: usize, end: usize) void {
    var idx = start;
    while (idx < end) : (idx += 1) {
        const lo = batch.first + @as(i64, @intCast(idx)) * photons_per_block;
        const hi = sppmBlockEnd(lo, batch.ctx.photons_per_iter);
        batch.logs[idx].count = 0;
        sppmTraceBlock(batch.ctx, lo, hi, &batch.logs[idx]);
    }
}

fn sppmShootPhotons(ctx: *SppmCtx, logs_opt: ?[]SppmBlock) void {
    const n = ctx.photons_per_iter;
    const logs = logs_opt orelse {
        sppmTraceBlock(ctx, 0, n, null);
        return;
    };

    var first: i64 = 0;
    while (first < n) : (first += blocks_per_batch * photons_per_block) {
        const batch = SppmBatch{ .ctx = ctx, .logs = logs, .first = first };
        const count = sppmBlockCount(n - first);
        thread.parallelFor(@intCast(count), 1, &batch, sppmPhotonWorker);
        // Join before replay. Colliding entries for the same visible point
        // add identical values at this bounce. Preserve each FP32 addition.
        const count_u: usize = @intCast(count);
        for (0..count_u) |bi| {
            const log = &logs[bi];
            if (log.count > deposits_per_block) {
                const lo = first + @as(i64, @intCast(bi)) * photons_per_block;
                sppmTraceBlock(ctx, lo, sppmBlockEnd(lo, n), null);
                continue;
            }
            for (log.hits[0..log.count]) |hit| {
                sppmDeposit(&ctx.accs[hit.pixel], hit.phi);
            }
        }
    }
}

// ============================================================================
// 6. Pass 4: Parallel Progressive Radius & Flux Update + Film Write
// ============================================================================

fn sppmUpdatePixelsWorker(ctx: *SppmCtx, start: usize, end: usize) void {
    const pixels = ctx.pixels;
    const accs = ctx.accs;
    const gamma: Float = 2.0 / 3.0;

    for (start..end) |idx| {
        const p = &pixels[idx];
        const acc = &accs[idx];

        const m = acc.m;
        if (m > 0) {
            const mf: Float = @floatFromInt(m);
            const n_new = p.n + gamma * mf;
            const ratio = n_new / (p.n + mf);
            const r_new = p.radius * math.cfSqrt(ratio);

            // v4 rounds each squared radius before multiplying and dividing.
            const flux = p.tau.add(acc.phi).scale(r_new * r_new);
            const old_r2 = p.radius * p.radius;
            p.tau = Vec3.init(flux.x / old_r2, flux.y / old_r2, flux.z / old_r2);
            p.n = n_new;
            p.radius = r_new;

            acc.* = .{};
        }

        p.vp.valid = false;
        p.vp.beta = spec.specZero();
    }
}

const WriteFilmCtx = struct {
    ctx: *const SppmCtx,
    cur_iters: i32,
};

fn sppmWriteFilmWorker(wctx: *const WriteFilmCtx, start: usize, end: usize) void {
    const ctx = wctx.ctx;
    const film = ctx.scene.film;
    const pixels = ctx.pixels;

    // RGB output is reconstructed in Float. Keep the photon count integral
    // until the multiply by Pi, and widen only the completed pixel for Film.
    const n: Float = @floatFromInt(wctx.cur_iters);
    const total_photons: u64 = @as(u64, @intCast(wctx.cur_iters)) * @as(u64, @intCast(ctx.photons_per_iter));
    const max_comp = film.max_component_value;
    const has_clamp = math.cfIsfinite(max_comp) and max_comp > 0.0;

    for (start..end) |idx| {
        const p = &pixels[idx];
        const denom = @as(Float, @floatFromInt(total_photons)) * types.pi * (p.radius * p.radius);
        var lr = p.ld.x / n + (if (denom > 0.0) p.tau.x / denom else 0.0);
        var lg = p.ld.y / n + (if (denom > 0.0) p.tau.y / denom else 0.0);
        var lb = p.ld.z / n + (if (denom > 0.0) p.tau.z / denom else 0.0);

        if (!math.cfIsfinite(lr)) lr = 0.0;
        if (!math.cfIsfinite(lg)) lg = 0.0;
        if (!math.cfIsfinite(lb)) lb = 0.0;

        if (has_clamp) {
            const m = types.fmax(lr, types.fmax(lg, lb));
            if (m > max_comp and m > 0.0) {
                const s = max_comp / m;
                lr *= s;
                lg *= s;
                lb *= s;
            }
        }

        if (film.kind == .rgb and idx < film.rgb_pixels.len) {
            const px = &film.rgb_pixels[idx];
            px.rgb_sum[0].store(types.f64ToU64(@floatCast(lr)), .monotonic);
            px.rgb_sum[1].store(types.f64ToU64(@floatCast(lg)), .monotonic);
            px.rgb_sum[2].store(types.f64ToU64(@floatCast(lb)), .monotonic);
            px.weight_sum.store(types.f64ToU64(1.0), .monotonic);
            px.splat_rgb[0].store(0, .monotonic);
            px.splat_rgb[1].store(0, .monotonic);
            px.splat_rgb[2].store(0, .monotonic);
        } else if (film.kind == .gbuffer and idx < film.gbuf_pixels.len) {
            const px = &film.gbuf_pixels[idx];
            px.rgb_sum[0] = @floatCast(lr);
            px.rgb_sum[1] = @floatCast(lg);
            px.rgb_sum[2] = @floatCast(lb);
            px.weight_sum = 1.0;
            px.splat_rgb[0].store(0, .monotonic);
            px.splat_rgb[1].store(0, .monotonic);
            px.splat_rgb[2].store(0, .monotonic);
        }
    }
}

fn writeFilmForIterations(ctx: *const SppmCtx, cur_iters: i32) void {
    ctx.scene.film.reset();
    const wctx = WriteFilmCtx{ .ctx = ctx, .cur_iters = cur_iters };
    thread.parallelFor(@intCast(ctx.n_pixels), 4096, &wctx, sppmWriteFilmWorker);
}

// ============================================================================
// 7. Public Entrypoint: integrateSppm
// ============================================================================

pub fn integrateSppm(
    scene: *sc.Scene,
    opts: *const sc.SceneOverrides,
    out_stats: ?*common.RenderStats,
) SppmError!void {
    const t0 = thread.monotonicSeconds();
    g_sppm_last_hist_count = 0;

    if (out_stats) |st| {
        st.* = .{
            .render_time_sec = 0.0,
            .total_rays = 0,
            .samples_completed = 0,
            .splat_scale = 1.0,
        };
    }
    if (!scene.has_film) return;

    if (scene.film.kind == .spectral) {
        if (!@import("builtin").is_test) {
            fs.writeStderr("pbrt: SPPM does not support spectral film\n");
        }
        return SppmError.UnsupportedSpectralFilm;
    }

    ensureWorkerPool(opts);

    const pb = scene.film.pixel_bounds;
    const x0 = pb.pmin.x;
    const y0 = pb.pmin.y;
    const x1 = pb.pmax.x;
    const y1 = pb.pmax.y;
    const cw = x1 - x0;
    const ch = y1 - y0;
    if (cw <= 0 or ch <= 0 or @as(i64, cw) * @as(i64, ch) > std.math.maxInt(i32)) {
        if (out_stats) |st| st.render_time_sec = thread.monotonicSeconds() - t0;
        return;
    }

    const alloc = scene.allocator;
    const n_pixels: i64 = @as(i64, cw) * @as(i64, ch);
    const n_pixels_u: usize = @intCast(n_pixels);
    const cfg = &scene.integrator;

    var n_iterations: i32 = if (opts.spp_override > 0) opts.spp_override else scene.sampler.spp;
    if (n_iterations < 1) n_iterations = 1;

    var max_depth: i32 = if (opts.max_depth_override >= 0) opts.max_depth_override else cfg.max_depth;
    if (max_depth < 0) max_depth = 0;

    var photons_per_iter: i64 = if (cfg.sppm_photons_per_iter > 0) @intCast(cfg.sppm_photons_per_iter) else n_pixels;
    if (photons_per_iter < 1) photons_per_iter = 1;

    const initial_radius: Float = if (cfg.sppm_radius > 0.0 and math.cfIsfinite(cfg.sppm_radius)) cfg.sppm_radius else 1.0;
    // Parsing already applied the global seed as the default. Do not
    // override an explicit SPPM seed or reuse the camera sampler's seed.
    const seed: i32 = cfg.seed;

    const n_threads: usize = @max(@as(usize, 1), thread.getNumThreads());

    const pixels = try alloc.alloc(SppmPixel, n_pixels_u);
    defer alloc.free(pixels);
    @memset(pixels, .{ .radius = initial_radius });

    const accs = try alloc.alloc(SppmPhotonAcc, n_pixels_u);
    defer alloc.free(accs);
    @memset(accs, .{});

    const hash_size = sppmHashTableSize(n_pixels);
    const grid = try alloc.alloc(std.atomic.Value(?*SppmPixelListNode), hash_size);
    defer alloc.free(grid);
    for (grid) |*slot| slot.* = .init(null);

    const arenas = try alloc.alloc(mem.Arena, n_threads);
    defer {
        for (arenas) |*a| a.deinit();
        alloc.free(arenas);
    }
    for (arenas) |*a| a.* = mem.Arena.init(alloc);

    const free_stack = try alloc.alloc(usize, n_threads);
    defer alloc.free(free_stack);
    for (0..n_threads) |slot| free_stack[slot] = slot;

    var b_chunks: i64 = @divTrunc(n_pixels, 4096);
    if (b_chunks < 1) b_chunks = 1;
    if (b_chunks > @as(i64, @intCast(n_threads))) b_chunks = @intCast(n_threads);

    const b_red = try alloc.alloc(SppmBoundsRed, @intCast(b_chunks));
    defer alloc.free(b_red);
    @memset(b_red, .{});

    // Bounded, reusable staging. A failed optional allocation must not drop photons.
    const nblocks = sppmBlockCount(photons_per_iter);
    const logs_opt: ?[]SppmBlock = if (n_threads > 1 and nblocks > 1)
        alloc.alloc(SppmBlock, @intCast(nblocks)) catch null
    else
        null;
    defer if (logs_opt) |logs| alloc.free(logs);

    // Build deterministic scrambled-Halton digit permutation table matching pbrt-v4
    var perm_holder = try sampling.Sampler.init(alloc, .halton, 1, Point2i.init(1, 1), .permute_digits, seed);
    defer perm_holder.deinit(alloc);

    // Camera prototype sampler (clones scene.sampler directly when n_iterations == scene.sampler.spp)
    var cam_proto = try CameraPrototypeSampler.init(alloc, scene, n_iterations);
    defer cam_proto.deinit(alloc);

    // Power light sampler for photon shooting (matches pbrt-v4 PowerLightSampler)
    var shoot_ls = try lights.LightSampler.init(alloc, .power, scene.lights);
    defer shoot_ls.deinit(alloc);

    var ctx = SppmCtx{
        .scene = scene,
        .pixels = pixels,
        .accs = accs,
        .shoot_ls = &shoot_ls,
        .proto_sampler = &cam_proto.sampler,
        .digit_perms = perm_holder.digit_perms,
        .grid = grid,
        .hash_size = hash_size,
        .arenas = arenas,
        .free_stack = free_stack,
        .free_top = n_threads,
        .overflow_arena = mem.Arena.init(alloc),
        .b_red = b_red,
        .b_chunks = b_chunks,
        .x0 = x0,
        .y0 = y0,
        .x1 = x1,
        .y1 = y1,
        .cw = cw,
        .ch = ch,
        .n_pixels = n_pixels,
        .n_iterations = n_iterations,
        .max_depth = max_depth,
        .photons_per_iter = photons_per_iter,
        .inv_sqrt_spp = 1.0 / math.cfSqrt(@as(Float, @floatFromInt(n_iterations))),
        .disable_pixel_jitter = scene.disable_pixel_jitter or opts.disable_pixel_jitter,
        .disable_wavelength_jitter = scene.disable_wavelength_jitter or opts.disable_wavelength_jitter,
    };
    defer ctx.overflow_arena.deinit();

    const write_freq = cfg.sppm_write_freq;

    var iter: i32 = 0;
    while (iter < n_iterations) : (iter += 1) {
        ctx.iter = iter;

        // v4 shares the base-3 wavelength and base-5 shutter sample across
        // all the camera and photon paths of one iteration.
        const u_lambda: Float = if (ctx.disable_wavelength_jitter)
            0.5
        else
            sampling.radicalInverse(1, @intCast(iter));
        ctx.pass_swl = scene.film.sampleWavelengths(u_lambda);
        ctx.time_sample = sampling.radicalInverse(2, @intCast(iter));
        ctx.photon_time = scene.camera.sampleTime(ctx.time_sample);

        // Precompute exact 3x4 spectrum -> sensor RGB matrix for this iteration
        const e0 = scene.film.sensor.toSensorRgb(spec.specMake(1.0, 0.0, 0.0, 0.0), &ctx.pass_swl);
        const e1 = scene.film.sensor.toSensorRgb(spec.specMake(0.0, 1.0, 0.0, 0.0), &ctx.pass_swl);
        const e2 = scene.film.sensor.toSensorRgb(spec.specMake(0.0, 0.0, 1.0, 0.0), &ctx.pass_swl);
        const e3 = scene.film.sensor.toSensorRgb(spec.specMake(0.0, 0.0, 0.0, 1.0), &ctx.pass_swl);
        ctx.sensor_mat[0] = .{ e0.x, e1.x, e2.x, e3.x };
        ctx.sensor_mat[1] = .{ e0.y, e1.y, e2.y, e3.y };
        ctx.sensor_mat[2] = .{ e0.z, e1.z, e2.z, e3.z };

        var term_swl = ctx.pass_swl;
        term_swl.terminateSecondary();
        ctx.hero_rgb_scale = scene.film.sensor.toSensorRgb(spec.specMake(1.0, 0.0, 0.0, 0.0), &term_swl);

        // Pass 1: Parallel Camera Pass (16x16 tiles)
        thread.parallelFor2D(x0, y0, x1, y1, 16, &ctx, sppmCameraWorker);

        // Pass 2a: Parallel visible-point bounds & max-radius reduction
        thread.parallelFor(@intCast(b_chunks), 1, &ctx, sppmBoundsWorker);

        var gbox = Bounds3.empty();
        var max_r: Float = 0.0;
        var any_vp = false;
        for (b_red) |*br| {
            if (!br.any_vp) continue;
            gbox = gbox.unionBox(br.bounds);
            if (br.max_radius > max_r) max_r = br.max_radius;
            any_vp = true;
        }

        if (any_vp and max_r > 0.0 and scene.lights.len > 0 and max_depth > 1) {
            for (grid) |*slot| slot.store(null, .monotonic);
            ctx.grid_bounds = gbox;

            const diag = gbox.diagonal();
            const max_diag = diag.maxComp();
            if (max_diag > 0.0 and math.cfIsfinite(max_diag)) {
                const base_res = sppmSafeClampI32(max_diag / max_r, 1, std.math.maxInt(i32));
                const base_f: Float = @floatFromInt(base_res);
                ctx.grid_res[0] = sppmSafeClampI32(base_f * diag.x / max_diag, 1, std.math.maxInt(i32));
                ctx.grid_res[1] = sppmSafeClampI32(base_f * diag.y / max_diag, 1, std.math.maxInt(i32));
                ctx.grid_res[2] = sppmSafeClampI32(base_f * diag.z / max_diag, 1, std.math.maxInt(i32));
            } else {
                ctx.grid_res = .{ 1, 1, 1 };
            }

            // Pass 2b: Parallel lock-free hash-grid insertion
            thread.parallelFor2D(x0, y0, x1, y1, 16, &ctx, sppmGridInsertWorker);

            // Pass 3: Parallel deterministic Halton photon shooting
            sppmShootPhotons(&ctx, logs_opt);

            for (arenas) |*a| a.reset();
            ctx.overflow_arena.reset();
        }

        // Pass 4: Parallel progressive radius & flux update
        thread.parallelFor(n_pixels_u, 4096, &ctx, sppmUpdatePixelsWorker);

        // Record diagnostic mean/max radius for this iteration
        const iter_u: usize = @intCast(iter);
        if (iter_u < sppm_radius_hist_cap) {
            var r_sum: f64 = 0.0;
            var r_max: Float = 0.0;
            for (pixels) |*p| {
                r_sum += @floatCast(p.radius);
                if (p.radius > r_max) r_max = p.radius;
            }
            g_sppm_last_mean_radius[iter_u] = @floatCast(r_sum / @as(f64, @floatFromInt(n_pixels)));
            g_sppm_last_max_radius[iter_u] = r_max;
            g_sppm_last_hist_count = iter_u + 1;
        }

        // Periodic intermediate image write if explicitly configured via writefrequency
        if (write_freq > 0 and write_freq < (1 << 30) and iter + 1 < n_iterations and @rem(iter + 1, write_freq) == 0) {
            writeFilmForIterations(&ctx, iter + 1);
            const out_path: []const u8 = if (opts.outfile_override) |o|
                (if (o.len > 0) o else scene.outputFilename())
            else
                scene.outputFilename();
            scene.film.writeFloatRgb(alloc, out_path, 1.0) catch |err| {
                std.debug.print("Warning: failed to write intermediate SPPM image '{s}': {s}\n", .{ out_path, @errorName(err) });
            };
        }
    }

    // Final Film Reconstruction: write sensor RGB directly into scene.film
    writeFilmForIterations(&ctx, n_iterations);

    if (out_stats) |st| {
        st.render_time_sec = thread.monotonicSeconds() - t0;
        st.total_rays = ctx.total_rays.load(.monotonic);
        st.samples_completed = n_pixels * @as(i64, n_iterations);
        st.splat_scale = 1.0;
    }
}

// ============================================================================
// 8. Unit Tests (FP32 & FP64, Zero-Leak via std.testing.allocator)
// ============================================================================

const test_sppm_scene_fmt =
    \\Film "{s}" "bool savefp16" false "integer xresolution" {d} "integer yresolution" {d}
    \\LookAt 0 1.6 -5  0 0.95 0.5  0 1 0
    \\Camera "perspective" "float fov" 36
    \\Sampler "sobol" "integer pixelsamples" {d}
    \\Integrator "sppm" "integer photonsperiteration" {d} "integer maxdepth" {d} "float radius" {d}
    \\WorldBegin
    \\AttributeBegin
    \\    AreaLightSource "diffuse" "rgb L" [12 10 8] "bool twosided" true
    \\    Shape "trianglemesh" "point3 P" [-2 4 -1  1 4 -1  1 4 1  -2 4 1] "integer indices" [0 1 2  0 2 3]
    \\AttributeEnd
    \\Material "diffuse" "rgb reflectance" [0.6 0.65 0.7]
    \\Shape "trianglemesh" "point3 P" [-7 0 -4  7 0 -4  7 0 4  -7 0 4  -7 6 4  7 6 4]
    \\    "integer indices" [0 2 1  0 3 2  3 4 5  3 5 2]
;

fn renderSppmRgbBytes(
    alloc: std.mem.Allocator,
    src: []const u8,
    n_threads: i32,
    seed: i32,
    out_mean: ?*f64,
) ![]u8 {
    var opts = sc.SceneOverrides.default();
    opts.n_threads = n_threads;
    opts.seed = seed;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(alloc, src, "sppm_test.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    try integrateSppm(&scene, &opts, &stats);
    try std.testing.expect(stats.total_rays > 0);
    try std.testing.expectEqual(@as(Float, 1.0), stats.splat_scale);

    const pb = scene.film.pixel_bounds;
    const w: usize = @intCast(pb.pmax.x - pb.pmin.x);
    const h: usize = @intCast(pb.pmax.y - pb.pmin.y);
    const out = try alloc.alloc(u8, w * h * 3 * @sizeOf(Float));
    var sum: f64 = 0.0;
    var cursor: usize = 0;

    var py = pb.pmin.y;
    while (py < pb.pmax.y) : (py += 1) {
        var px = pb.pmin.x;
        while (px < pb.pmax.x) : (px += 1) {
            const rgb = scene.film.getPixelRgb(Point2i.init(px, py), stats.splat_scale);
            try std.testing.expect(math.cfIsfinite(rgb.x));
            try std.testing.expect(math.cfIsfinite(rgb.y));
            try std.testing.expect(math.cfIsfinite(rgb.z));
            const arr = [3]Float{ rgb.x, rgb.y, rgb.z };
            const bytes = std.mem.asBytes(&arr);
            @memcpy(out[cursor .. cursor + bytes.len], bytes);
            cursor += bytes.len;
            sum += @as(f64, @floatCast(rgb.x)) + @as(f64, @floatCast(rgb.y)) + @as(f64, @floatCast(rgb.z));
        }
    }
    if (out_mean) |om| {
        om.* = sum / @as(f64, @floatFromInt(w * h * 3));
    }
    return out;
}

test "sppm bitwise thread-count determinism (1 vs 4 threads) and dense replay" {
    const alloc = std.testing.allocator;

    // Case 1: non-multiple of 64 photons to exercise partial tail block & progressive radius shrink.
    {
        const src = try std.fmt.allocPrint(alloc, test_sppm_scene_fmt, .{ "rgb", 16, 12, 4, 261, 5, 1.0 });
        defer alloc.free(src);

        var mean1: f64 = 0.0;
        const ref = try renderSppmRgbBytes(alloc, src, 1, 0, &mean1);
        defer alloc.free(ref);
        try std.testing.expect(mean1 > 0.05);

        // Verify progressive radius shrinkage happened across iterations.
        var r_mean: [8]Float = @splat(0.0);
        const hist_n = getLastRadiusHistory(&r_mean, null);
        try std.testing.expectEqual(@as(usize, 4), hist_n);
        try std.testing.expect(r_mean[3] < r_mean[0]);

        var mean4: f64 = 0.0;
        const multi = try renderSppmRgbBytes(alloc, src, 4, 0, &mean4);
        defer alloc.free(multi);
        try std.testing.expectEqualSlices(u8, ref, multi);
    }

    // Case 2: huge radius = 16 forces dense deposits & DEPOSITS_PER_BLOCK overflow replay.
    {
        const src = try std.fmt.allocPrint(alloc, test_sppm_scene_fmt, .{ "rgb", 16, 12, 3, 259, 5, 16.0 });
        defer alloc.free(src);

        var mean1: f64 = 0.0;
        const ref = try renderSppmRgbBytes(alloc, src, 1, 0, &mean1);
        defer alloc.free(ref);
        try std.testing.expect(mean1 > 0.05);

        const multi = try renderSppmRgbBytes(alloc, src, 4, 0, null);
        defer alloc.free(multi);
        try std.testing.expectEqualSlices(u8, ref, multi);
    }
}

test "sppm rejects SpectralFilm pre-render with zero leaks" {
    const alloc = std.testing.allocator;
    const src = try std.fmt.allocPrint(alloc, test_sppm_scene_fmt, .{ "spectral", 8, 8, 2, 64, 3, 1.0 });
    defer alloc.free(src);

    var opts = sc.SceneOverrides.default();
    opts.n_threads = 1;
    var perr = sc.ParseError{};
    var scene = try sc.loadSceneString(alloc, src, "sppm_spectral.pbrt", opts, &perr);
    defer scene.deinit();

    var stats = common.RenderStats{};
    try std.testing.expectError(SppmError.UnsupportedSpectralFilm, integrateSppm(&scene, &opts, &stats));
    try std.testing.expectEqual(@as(i64, 0), stats.total_rays);
}

test "sppm gbuffer film and independent sampler vs photon seeds" {
    const alloc = std.testing.allocator;

    // 1. GBufferFilm succeeds with finite positive radiance.
    {
        const src = try std.fmt.allocPrint(alloc, test_sppm_scene_fmt, .{ "gbuffer", 8, 8, 2, 128, 4, 1.0 });
        defer alloc.free(src);
        var mean: f64 = 0.0;
        const bytes = try renderSppmRgbBytes(alloc, src, 2, 0, &mean);
        defer alloc.free(bytes);
        try std.testing.expect(mean > 0.05);
    }

    // 2. Explicit camera sampler seed vs photon seed behave independently (check_sppm.py contract).
    const base =
        \\Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 6
        \\LookAt 0 1.6 -5  0 0.95 0.5  0 1 0
        \\Camera "perspective" "float fov" 36
        \\Sampler "sobol" "integer pixelsamples" 3 {s}
        \\Integrator "sppm" "integer photonsperiteration" 128 "integer maxdepth" 5 "float radius" 1 {s}
        \\WorldBegin
        \\AttributeBegin
        \\    AreaLightSource "diffuse" "rgb L" [12 10 8] "bool twosided" true
        \\    Shape "trianglemesh" "point3 P" [-2 4 -1  1 4 -1  1 4 1  -2 4 1] "integer indices" [0 1 2  0 2 3]
        \\AttributeEnd
        \\Material "diffuse" "rgb reflectance" [0.6 0.65 0.7]
        \\Shape "trianglemesh" "point3 P" [-7 0 -4  7 0 -4  7 0 4  -7 0 4  -7 6 4  7 6 4]
        \\    "integer indices" [0 2 1  0 3 2  3 4 5  3 5 2]
    ;

    const src_both = try std.fmt.allocPrint(alloc, base, .{ "\"integer seed\" 5", "\"integer seed\" 7" });
    defer alloc.free(src_both);
    const src_cam_default = try std.fmt.allocPrint(alloc, base, .{ "", "\"integer seed\" 7" });
    defer alloc.free(src_cam_default);
    const src_phot_default = try std.fmt.allocPrint(alloc, base, .{ "\"integer seed\" 5", "" });
    defer alloc.free(src_phot_default);

    const img_both = try renderSppmRgbBytes(alloc, src_both, 1, 0, null);
    defer alloc.free(img_both);
    const img_cam_def = try renderSppmRgbBytes(alloc, src_cam_default, 1, 5, null);
    defer alloc.free(img_cam_def);
    const img_phot_def = try renderSppmRgbBytes(alloc, src_phot_default, 1, 7, null);
    defer alloc.free(img_phot_def);

    try std.testing.expectEqualSlices(u8, img_both, img_cam_def);
    try std.testing.expectEqualSlices(u8, img_both, img_phot_def);
}
