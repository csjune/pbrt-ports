// zig/src/scene/scene.zig — Zero-CRT Zig 0.17.1 2-Phase PBRT-v4 Scene Builder & Runtime Query Engine.
// Ported faithfully from c/src/scene/scene.h and c/src/scene/scene.c (dual FP32 & FP64).
//
// Implements:
//   - Complete CLI / Build Overrides (`SceneOverrides` / `BuildOptions`) & `Option` directives
//   - Phase 1 Parser Target: Options (Camera, Film, Filter, Sampler, Integrator, Accelerator,
//     ColorSpace, CoordinateSystems, NamedMedia) + World entities (Textures, Materials, Media,
//     Lights, AreaLights, Shapes, ObjectBegin/End/Instance, isolated Import, Attribute scopes,
//     AnimatedTransform StartTime/EndTime/All, ReverseOrientation) with strict pbrt-v4 validation
//   - Phase 2 Parallel Materializer: CameraTransform (camera_world/world/camera), deduplicated
//     parallel loading of streaming MIPMaps, Ptex, NanoVDB, measured .bsdf, and PLY meshes,
//     parallel BFS displacement (`ply.displace`), all 13 float + 13 spectrum textures,
//     all 13 materials, all 5 media, all 9 lights + 4 light samplers, all 4 cameras, 3 films,
//     5 filters, 7 samplers, 10 integrators, CWBVH8 & KdTree accelerators, Vertex Drop
//     (`compact_meshes`), pure-interface flagging, and ray-differential skip pre-analysis
//   - Runtime Scene Query API for all CPU/Wavefront integrators:
//     `intersect`, `intersectAlpha`, `intersectP`, `intersectPAlpha`, `intersectTr`,
//     `trVisibility`, `trVisibilityOffset`, `evalBsdf`, `getBssrdf`, `sampleBssrdfSp`, `evalAlbedo`
const std = @import("std");
const builtin = @import("builtin");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const codec = @import("../codec/codec.zig");
const ply = @import("../codec/ply.zig");
const nanovdb = @import("../codec/nanovdb.zig");
const spec_data = @import("../data/spectrum_data.zig");
const vm = @import("../core/vecmath.zig");
const xform = @import("../core/transform.zig");
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const bxdf_mod = @import("../core/bxdf.zig");
const bssrdf_mod = @import("../core/bssrdf.zig");
const tex = @import("../core/texture.zig");
const fc = @import("../core/film_camera.zig");
const shapes = @import("../geo/shapes.zig");
const media = @import("../geo/media.zig");
const lights = @import("../geo/lights.zig");
const bvh = @import("../geo/bvh.zig");
const lexer = @import("lexer.zig");
const parser = @import("parser.zig");
const material = @import("material.zig");

pub const Float = types.Float;
pub const Vec2 = vm.Vec2;
pub const Vec3 = vm.Vec3;
pub const Point2i = vm.Point2i;
pub const Bounds2 = vm.Bounds2;
pub const Bounds2i = vm.Bounds2i;
pub const Bounds3 = vm.Bounds3;
pub const Mat3 = vm.Mat3;
pub const Mat4 = vm.Mat4;
pub const Frame = vm.Frame;
pub const Ray = vm.Ray;
pub const SurfaceInteraction = vm.SurfaceInteraction;
pub const PbrtRNG = vm.PbrtRNG;
pub const Transform = xform.Transform;
pub const AnimatedTransform = xform.AnimatedTransform;
pub const SampledSpectrum = spec.SampledSpectrum;
pub const SampledWavelengths = spec.SampledWavelengths;
pub const RGBColorSpace = spec.RGBColorSpace;
pub const ColorSpaceId = spec.ColorSpaceId;
pub const Sampler = sampling.Sampler;
pub const BSDF = material.BSDF;
pub const TabulatedBSSRDF = bssrdf_mod.TabulatedBSSRDF;
pub const BSSRDFSample = bssrdf_mod.BSSRDFSample;
pub const TransportMode = bxdf_mod.TransportMode;
pub const FileLoc = lexer.FileLoc;
pub const ParseError = lexer.ParseError;
pub const ParamList = parser.ParamList;
pub const ParsedParam = parser.ParsedParam;
pub const ActiveTransform = parser.ActiveTransform;
pub const ParserTarget = parser.ParserTarget;

// ============================================================================
// 1. Public Errors, Configuration, CLI Overrides & Runtime Scene Types
// ============================================================================

pub const LoadError = error{
    ParseFailed,
    InvalidScene,
    OutOfMemory,
};

pub const IntegratorKind = enum(u8) {
    volpath = 0, // DEFAULT (matches pbrt-v4)
    path = 1,
    bdpt = 2,
    lightpath = 3,
    mlt = 4,
    sppm = 5,
    ao = 6,
    simplepath = 7,
    simplevolpath = 8,
    randomwalk = 9,
    function = 10,

    pub fn fromName(name: []const u8) ?IntegratorKind {
        if (std.mem.eql(u8, name, "volpath")) return .volpath;
        if (std.mem.eql(u8, name, "path")) return .path;
        if (std.mem.eql(u8, name, "bdpt")) return .bdpt;
        if (std.mem.eql(u8, name, "lightpath")) return .lightpath;
        if (std.mem.eql(u8, name, "mlt")) return .mlt;
        if (std.mem.eql(u8, name, "sppm")) return .sppm;
        if (std.mem.eql(u8, name, "ambientocclusion") or std.mem.eql(u8, name, "ao")) return .ao;
        if (std.mem.eql(u8, name, "simplepath")) return .simplepath;
        if (std.mem.eql(u8, name, "simplevolpath")) return .simplevolpath;
        if (std.mem.eql(u8, name, "randomwalk")) return .randomwalk;
        if (std.mem.eql(u8, name, "function")) return .function;
        return null;
    }

    pub fn toName(self: IntegratorKind) []const u8 {
        return switch (self) {
            .volpath => "volpath",
            .path => "path",
            .bdpt => "bdpt",
            .lightpath => "lightpath",
            .mlt => "mlt",
            .sppm => "sppm",
            .ao => "ambientocclusion",
            .simplepath => "simplepath",
            .simplevolpath => "simplevolpath",
            .randomwalk => "randomwalk",
            .function => "function",
        };
    }
};

pub const FunctionKind = enum {
    step,
    diagonal,
    disk,
    checkerboard,
    rotatedcheckerboard,
    gaussian,
};

pub const IntegratorConfig = struct {
    kind: IntegratorKind = .volpath,
    max_depth: i32 = 5,
    regularize: bool = false,
    light_sampler_kind: lights.LightSamplerKind = .bvh,
    light_sampler_name: []const u8 = "bvh",
    ao_cos_sample: bool = true,
    ao_max_dist: Float = types.inf,
    mlt_chains: i32 = 1000,
    mlt_mutations_per_pixel: i32 = 100,
    mlt_bootstrap: i32 = 100000,
    // CPU v4 promotes the float defaults, even in double builds.
    mlt_sigma: Float = @as(f32, 0.01),
    mlt_large_step_prob: Float = @as(f32, 0.3),
    sppm_photons_per_iter: i32 = -1,
    sppm_radius: Float = 1.0,
    sppm_write_freq: i32 = 1 << 30,
    bdpt_visualizestrategies: bool = false,
    bdpt_visualizeweights: bool = false,
    bdpt_regularize: bool = false,
    seed: i32 = 0,
    sample_lights: bool = true,
    sample_bsdf: bool = true,
    function_kind: FunctionKind = .step,
    function_skip_bad: bool = true,
    function_output: []const u8 = &.{},
    function_image: []const u8 = &.{},
};

pub const RenderCoordSys = enum(u8) {
    camera_world = 0,
    world = 1,
    camera = 2,

    pub inline fn toFilmSpace(self: RenderCoordSys) fc.RenderingCoordinateSystem {
        return switch (self) {
            .camera_world => .camera_world,
            .world => .world,
            .camera => .camera,
        };
    }
};

/// Complete CLI & Scene Build Overrides (superset of c/src/scene/scene.h PbrtSceneOptions
/// and all pbrt-v4 CLI options).
pub const SceneOverrides = struct {
    spp_override: i32 = 0, // <= 0 means use scene setting
    integrator_override: ?[]const u8 = null,
    pixel_material_override: ?Point2i = null,
    outfile_override: ?[]const u8 = null,
    crop_window: ?Bounds2 = null,
    pixel_bounds: ?Bounds2i = null,
    pixel_stats: bool = false,
    quick: bool = false,
    disable_pixel_jitter: bool = false,
    disable_wavelength_jitter: bool = false,
    disable_texture_filtering: bool = false,
    disable_image_textures: bool = false,
    force_diffuse: bool = false,
    use_wavefront: bool = false,
    compact_meshes: bool = false, // Vertex Drop: drop eligible TriangleMesh.p after BVH Tri8 pack
    seed: i32 = 0,
    max_depth_override: i32 = -1, // >= 0 overrides Integrator maxdepth
    n_threads: i32 = 0, // <= 0 means auto
    render_coord_sys: RenderCoordSys = .camera_world,
    fullscreen: bool = false,
    mse_reference_image: ?[]const u8 = null,
    mse_reference_out: ?[]const u8 = null,
    record_pixel_statistics: bool = false,
    display_server: ?[]const u8 = null,
    accelerator_override: ?[]const u8 = null, // "bvh" or "kdtree"
    quiet: bool = false,
    displacement_edge_scale: Float = 1.0, // <= 0 means 1.0

    pub fn default() SceneOverrides {
        return .{};
    }
};

pub const BuildOptions = SceneOverrides;
pub const SceneOptions = SceneOverrides;

pub const SceneHit = struct {
    si: SurfaceInteraction = .{},
    t_hit: Float = 0.0,
    material_id: i32 = -1,
    area_light_id: i32 = -1,
    medium_interface: media.MediumInterface = .{},
    is_interface: bool = false,
};

pub const IntersectTrResult = struct {
    hit: ?SceneHit = null,
    tr: SampledSpectrum = spec.specSplat(1.0),
    ray_medium_id: i32 = -1,
};

/// Material ray-differential analysis flags (matching c/src/integrators/path.c).
pub const mat_diff_flag_needs_diffs: u8 = 1 << 0;
pub const mat_diff_flag_specular_prop: u8 = 1 << 1;

/// Runtime PBRT-v4 Scene Container consumed by all Wave E integrators.
/// `film` is heap-allocated so `camera.film` stays pointer-stable across moves of `Scene`.
pub const Scene = struct {
    allocator: std.mem.Allocator = mem.gpa,
    film: *fc.Film = undefined,
    has_film: bool = false,
    camera: fc.Camera = .{},
    sampler: Sampler = .{},
    textures: tex.TextureStore = tex.TextureStore.init(),
    materials: material.MaterialStore = material.MaterialStore.init(),
    media: media.MediumStore = media.MediumStore.init(),

    accel: bvh.Accelerator = .{ .bvh = .{} },
    blas_list: []*bvh.BVH = &.{},
    tri_meshes: []*shapes.TriangleMesh = &.{},
    blp_meshes: []*shapes.BilinearPatchMesh = &.{},

    lights: []lights.Light = &.{},
    infinite_lights: []i32 = &.{},
    light_sampler: ?lights.LightSampler = null,

    bounds: Bounds3 = Bounds3.empty(),
    color_space: *const RGBColorSpace = undefined,
    integrator: IntegratorConfig = .{},
    render_from_world: Transform = Transform.identity(),
    world_from_render: Transform = Transform.identity(),

    // Output path & resolved runtime flags
    out_filename: []u8 = &.{},
    mse_reference_image: []u8 = &.{},
    mse_reference_out: []u8 = &.{},
    display_server: []u8 = &.{},
    pixel_material_override: ?Point2i = null,
    disable_pixel_jitter: bool = false,
    disable_wavelength_jitter: bool = false,
    disable_texture_filtering: bool = false,
    disable_image_textures: bool = false,
    force_diffuse: bool = false,
    has_option_seed: bool = false,
    has_sampler_seed: bool = false,
    use_wavefront: bool = false,
    compact_meshes: bool = false,
    quick: bool = false,
    pixel_stats: bool = false,
    record_pixel_statistics: bool = false,
    fullscreen: bool = false,

    // Pre-computed scene properties for fast integrator dispatch
    has_interface_surfaces: bool = false,
    has_textures_or_bump: bool = false,
    needs_ray_diffs: bool = false,
    mat_diff_flags: []u8 = &.{},

    // Shared asset storage owned by Scene & freed in deinit()
    owned_light_images: []codec.Image = &.{},
    owned_nvdb_grids: []*nanovdb.NanoVdbGrid = &.{},

    // Timing & geometry counts
    parse_time_sec: f64 = 0.0,
    build_time_sec: f64 = 0.0,
    bvh_time_sec: f64 = 0.0,
    n_shapes: i64 = 0,
    n_instances: i64 = 0,

    // Keep explicit zero seeds distinct from absent options, even when
    // callers supply new defaults for subsequent renders of this scene.
    pub fn renderSeed(self: *const Scene, opts: *const SceneOverrides) i32 {
        if (!self.has_option_seed and opts.seed != 0) return opts.seed;
        return @bitCast(self.materials.render_seed);
    }

    pub fn samplerSeed(self: *const Scene, opts: *const SceneOverrides) i32 {
        if (!self.has_sampler_seed and !self.has_option_seed and opts.seed != 0) return opts.seed;
        return self.sampler.seed;
    }

    pub fn renderSpp(self: *const Scene, opts: *const SceneOverrides) i32 {
        const requested = if (opts.spp_override > 0) opts.spp_override else self.sampler.spp;
        return sampling.sampleCount(self.sampler.kind, requested, opts.quick);
    }

    // The parsed MLT count already includes quick mode unless replaced at render time.
    pub fn mltMutations(self: *const Scene, opts: *const SceneOverrides) i32 {
        if (opts.spp_override > 0)
            return if (opts.quick) @max(1, @divTrunc(opts.spp_override, 16)) else opts.spp_override;
        return if (self.integrator.mlt_mutations_per_pixel > 0) self.integrator.mlt_mutations_per_pixel else 100;
    }

    pub fn deinit(self: *Scene) void {
        const alloc = self.allocator;

        if (self.light_sampler) |*ls| {
            ls.deinit(alloc);
            self.light_sampler = null;
        }
        if (self.lights.len > 0) {
            for (self.lights) |*l| l.deinit(alloc);
            alloc.free(self.lights);
            self.lights = &.{};
        }
        if (self.infinite_lights.len > 0) {
            alloc.free(self.infinite_lights);
            self.infinite_lights = &.{};
        }

        self.accel.deinit(alloc);

        if (self.blas_list.len > 0) {
            for (self.blas_list) |blas| {
                blas.deinit(alloc);
                alloc.destroy(blas);
            }
            alloc.free(self.blas_list);
            self.blas_list = &.{};
        }
        if (self.tri_meshes.len > 0) {
            for (self.tri_meshes) |tm| destroySceneMesh(alloc, tm);
            alloc.free(self.tri_meshes);
            self.tri_meshes = &.{};
        }
        if (self.blp_meshes.len > 0) {
            for (self.blp_meshes) |bm| destroySceneMesh(alloc, bm);
            alloc.free(self.blp_meshes);
            self.blp_meshes = &.{};
        }

        self.media.deinit(alloc);
        self.materials.deinit(alloc);
        self.textures.deinit(alloc);

        if (self.owned_light_images.len > 0) {
            for (self.owned_light_images) |*img| img.deinit(alloc);
            alloc.free(self.owned_light_images);
            self.owned_light_images = &.{};
        }
        if (self.owned_nvdb_grids.len > 0) {
            for (self.owned_nvdb_grids) |grid| {
                grid.deinit(alloc);
                alloc.destroy(grid);
            }
            alloc.free(self.owned_nvdb_grids);
            self.owned_nvdb_grids = &.{};
        }

        if (self.mat_diff_flags.len > 0) {
            alloc.free(self.mat_diff_flags);
            self.mat_diff_flags = &.{};
        }

        self.camera.deinit(alloc);
        self.sampler.deinit(alloc);
        if (self.has_film) {
            self.film.deinit(alloc);
            alloc.destroy(self.film);
            self.has_film = false;
        }

        alloc.free(self.integrator.function_output);
        alloc.free(self.integrator.function_image);
        self.integrator.function_output = &.{};
        self.integrator.function_image = &.{};
        if (self.out_filename.len > 0) {
            alloc.free(self.out_filename);
            self.out_filename = &.{};
        }
        if (self.mse_reference_image.len > 0) {
            alloc.free(self.mse_reference_image);
            self.mse_reference_image = &.{};
        }
        if (self.mse_reference_out.len > 0) {
            alloc.free(self.mse_reference_out);
            self.mse_reference_out = &.{};
        }
        if (self.display_server.len > 0) {
            alloc.free(self.display_server);
            self.display_server = &.{};
        }
    }

    pub inline fn outputFilename(self: *const Scene) []const u8 {
        return if (self.out_filename.len > 0) self.out_filename else "pbrt.exr";
    }

    pub inline fn effectiveSpp(self: *const Scene) i32 {
        return self.sampler.spp;
    }

    pub inline fn bvhPtr(self: *const Scene) ?*const bvh.BVH {
        return switch (self.accel) {
            .bvh => |*b| b,
            .kdtree => null,
        };
    }

    pub inline fn materialDiffFlags(self: *const Scene, mat_id: i32) u8 {
        if (mat_id < 0) return 0;
        const idx: usize = @intCast(mat_id);
        if (idx >= self.mat_diff_flags.len) return 0;
        return self.mat_diff_flags[idx];
    }

    // ---- Runtime Integrator Query API ----

    fn hitInfoToSceneHit(self: *const Scene, info: bvh.HitInfo) SceneHit {
        const si = info.si;
        return .{
            .si = si,
            .t_hit = info.t_hit,
            .material_id = si.material_id,
            .area_light_id = si.area_light_id,
            .medium_interface = media.MediumInterface.init(si.medium_inside, si.medium_outside),
            .is_interface = self.materials.isTransparent(si.material_id),
        };
    }

    /// Closest-hit ray intersection using deterministic hash alpha masks (`shapes.alpha_u_hash`).
    pub fn intersect(self: *const Scene, ray: Ray, t_max: Float) ?SceneHit {
        return self.intersectAlpha(ray, t_max, shapes.alpha_u_hash);
    }

    /// Closest-hit ray intersection with explicit stochastic alpha sample `alpha_u`.
    pub fn intersectAlpha(self: *const Scene, ray: Ray, t_max: Float, alpha_u: Float) ?SceneHit {
        const info = self.accel.intersect(
            ray,
            t_max,
            tex.evalAlphaCallback,
            @ptrCast(@constCast(&self.textures)),
            alpha_u,
        ) orelse return null;
        return self.hitInfoToSceneHit(info);
    }

    /// Any-hit shadow ray intersection (handles pure-interface pass-through & alpha masks!).
    pub fn intersectP(self: *const Scene, ray: Ray, t_max: Float) bool {
        return self.intersectPAlpha(ray, t_max, shapes.alpha_u_hash);
    }

    /// Any-hit shadow ray intersection with explicit stochastic alpha sample `alpha_u`.
    /// Matches upstream pbrt-v4 Integrator::Unoccluded and c/src/scene/scene.c:
    /// shadow rays stop at any geometry (including transparent "interface" boundaries);
    /// volumetric/interface-aware transmittance uses `intersectTr` / `trVisibility`.
    pub fn intersectPAlpha(self: *const Scene, ray_in: Ray, t_max: Float, alpha_u: Float) bool {
        return self.accel.intersectP(
            ray_in,
            t_max,
            tex.evalAlphaCallback,
            @ptrCast(@constCast(&self.textures)),
            alpha_u,
        );
    }

    /// Accumulates ratio-tracking transmittance across a single medium segment,
    /// taking the fused achromatic NanoVDB fast path when eligible.
    fn accumulateMediumTr(
        self: *const Scene,
        med_id: i32,
        ray: Ray,
        seg_t: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
        tr: *SampledSpectrum,
    ) void {
        if (med_id < 0 or !(seg_t > 0.0) or !m.cfIsfinite(seg_t) or spec.specIsZero(tr.*)) return;
        const med = self.media.getConst(med_id) orelse return;
        if (med.ratioTrackAchromatic(ray, seg_t, rng, tr, null, null)) return;
        tr.* = tr.* * med.trRatio(ray, seg_t, rng, swl);
    }

    /// Ray intersection through transparent "interface" boundaries and participating media:
    /// skips transparent `.none` surfaces, tracks inside/outside medium transitions,
    /// and accumulates ratio-tracking transmittance in `result.tr`.
    pub fn intersectTr(
        self: *const Scene,
        ray_in: Ray,
        t_max: Float,
        alpha_u: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
    ) IntersectTrResult {
        var tr = spec.specSplat(1.0);
        var ray = ray_in;
        var total_t: Float = 0.0;
        var rem_t = t_max;

        var step: u32 = 0;
        while (step < (1 << 20)) : (step += 1) {
            const maybe_hit = self.accel.intersect(
                ray,
                rem_t,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&self.textures)),
                alpha_u,
            );

            if (ray.medium_id >= 0 and !spec.specIsZero(tr)) {
                const seg_t = if (maybe_hit) |h| h.t_hit else rem_t;
                self.accumulateMediumTr(ray.medium_id, ray, seg_t, rng, swl, &tr);
            }

            const info = maybe_hit orelse {
                return .{ .hit = null, .tr = tr, .ray_medium_id = ray.medium_id };
            };

            total_t += info.t_hit;

            if (!self.materials.isTransparent(info.si.material_id)) {
                var sh = self.hitInfoToSceneHit(info);
                sh.t_hit = total_t;
                return .{ .hit = sh, .tr = tr, .ray_medium_id = ray.medium_id };
            }

            if (m.cfIsfinite(rem_t)) {
                rem_t -= info.t_hit;
                if (!(rem_t > 0.0)) {
                    return .{ .hit = null, .tr = tr, .ray_medium_id = ray.medium_id };
                }
            }

            const next_med = info.si.getMedium(ray.d, ray.medium_id);
            const next_o = vm.offsetRayOrigin(info.si.p, info.si.p_err, info.si.n, ray.d);
            ray = Ray.init(next_o, ray.d, ray.time, next_med);
        }

        return .{ .hit = null, .tr = tr, .ray_medium_id = ray.medium_id };
    }

    /// Shadow-ray visibility & transmittance between `p0` and `p1` (without surface offset errors).
    pub fn trVisibility(
        self: *const Scene,
        p0: Vec3,
        p1: Vec3,
        time: Float,
        medium_id: i32,
        alpha_u: Float,
        rng: *PbrtRNG,
        swl: *const SampledWavelengths,
    ) SampledSpectrum {
        return self.trVisibilityOffset(
            p0,
            Vec3.zero(),
            Vec3.zero(),
            medium_id,
            p1,
            Vec3.zero(),
            Vec3.zero(),
            time,
            swl,
            rng,
            alpha_u,
        );
    }

    /// Shadow-ray visibility & transmittance between `(p0, err0, n0, med0)` and `(p1, err1, n1)`:
    /// returns 0 if an opaque surface occludes the segment, otherwise ratio-tracking transmittance
    /// across all transparent interfaces and participating media along the segment.
    pub fn trVisibilityOffset(
        self: *const Scene,
        p0: Vec3,
        err0: Vec3,
        n0: Vec3,
        med0: i32,
        p1: Vec3,
        err1: Vec3,
        n1: Vec3,
        time: Float,
        swl: *const SampledWavelengths,
        source: anytype,
        alpha_u: Float,
    ) SampledSpectrum {
        return self.trVisibilityBoundary(p0, err0, n0, med0, med0, p1, err1, n1, time, swl, source, alpha_u);
    }

    /// A surface connection can cross to either side of its initial interface.
    pub fn trVisibilityBoundary(
        self: *const Scene,
        p0: Vec3,
        err0: Vec3,
        n0: Vec3,
        inside: i32,
        outside: i32,
        p1: Vec3,
        err1: Vec3,
        n1: Vec3,
        time: Float,
        swl: *const SampledWavelengths,
        source: anytype,
        alpha_u: Float,
    ) SampledSpectrum {
        var tracking_rng: ?PbrtRNG = null;
        var cur_o = vm.offsetRayOrigin(p0, err0, n0, p1.sub(p0));
        var target = vm.offsetRayOrigin(p1, err1, n1, cur_o.sub(p1));
        var cur_med = vm.boundaryMedium(n0, target.sub(cur_o), inside, outside);
        var tr = spec.specSplat(1.0);
        var inv_w = spec.specSplat(1.0);
        const t_max = 1.0 - types.shadow_eps;

        var step: i32 = 0;
        while (step < (1 << 20)) : (step += 1) {
            const dir = target.sub(cur_o);
            if (dir.x == 0 and dir.y == 0 and dir.z == 0) break;
            var ray = Ray.init(cur_o, dir, time, cur_med);
            const maybe_hit = self.accel.intersect(
                ray,
                t_max,
                tex.evalAlphaCallback,
                @ptrCast(@constCast(&self.textures)),
                alpha_u,
            );

            if (maybe_hit) |h| {
                if (!self.materials.isTransparent(h.si.material_id)) return spec.specZero();
            }

            if (self.media.getConst(cur_med)) |med| {
                // Preserve caller-provided streams. BDPT and MLT use one
                // sampler seed for the entire connection, only if needed.
                const rng = if (@TypeOf(source) == *PbrtRNG) source else blk: {
                    if (tracking_rng == null) tracking_rng = PbrtRNG.fromSampler(source);
                    break :blk &tracking_rng.?;
                };
                // Match the rounded exit point of the unnormalized shadow ray.
                const seg_t = if (maybe_hit) |h| h.t_hit else t_max;
                ray.d = ray.at(seg_t).sub(cur_o);
                if (!media.accumulateTr(med, ray, rng, swl, &tr, &inv_w)) return spec.specZero();
            }

            const info = maybe_hit orelse break;
            cur_o = vm.offsetRayOrigin(info.si.p, info.si.p_err, info.si.n, p1.sub(info.si.p));
            if (Vec3.dot(target.sub(cur_o), dir) <= 0.0) break;
            target = vm.offsetRayOrigin(p1, err1, n1, cur_o.sub(p1));
            cur_med = info.si.getMedium(target.sub(cur_o), cur_med);
        }

        const avg = spec.specAvg(inv_w);
        return if (avg > 0.0) tr / spec.specSplat(avg) else spec.specZero();
    }

    /// Evaluates surface BSDF (and optional TabulatedBSSRDF for SubsurfaceMaterial),
    /// resolving nested MixMaterial and applying NormalMap/BumpMap/Displacement.
    /// The integrator applies --force-diffuse using its own sample stream.
    pub fn evalBsdf(
        self: *const Scene,
        si: *SurfaceInteraction,
        swl: *SampledWavelengths,
        u_mix: Float,
        allow_multiple_lobes: bool,
        mode: TransportMode,
        out_bssrdf: ?*?TabulatedBSSRDF,
    ) ?BSDF {
        if (out_bssrdf) |ob| ob.* = null;
        return self.materials.evalBsdf(
            &self.textures,
            si.material_id,
            si,
            swl,
            u_mix,
            allow_multiple_lobes,
            mode,
            out_bssrdf,
        );
    }

    pub fn sampledBsdf(self: *const Scene, si: *SurfaceInteraction, swl: *SampledWavelengths, sampler: *sampling.Sampler, mode: TransportMode) ?BSDF {
        var bsdf = self.evalBsdf(si, swl, -1.0, true, mode, null) orelse return null;
        if (self.force_diffuse) {
            const uc = sampler.get1D();
            const u = sampler.get2D();
            bsdf.forceDiffuse(si.wo, uc, u);
        }
        return bsdf;
    }

    /// Evaluates TabulatedBSSRDF for a resolved SubsurfaceMaterial (returns `null` otherwise).
    pub fn getBssrdf(
        self: *const Scene,
        si: *const SurfaceInteraction,
        swl: *const SampledWavelengths,
    ) ?TabulatedBSSRDF {
        if (self.force_diffuse) return null;
        return self.materials.getBssrdf(&self.textures, si.material_id, si, swl);
    }

    /// Subsurface BSSRDF spatial probe sampling via the scene's active accelerator (BVH or KdTree).
    pub fn sampleBssrdfSp(
        self: *const Scene,
        material_id: i32,
        bssrdf: *const TabulatedBSSRDF,
        time: Float,
        u_axis: Float,
        u_disk: Vec2,
        sampler: ?*Sampler,
    ) ?BSSRDFSample {
        switch (self.accel) {
            .bvh => |*b| {
                var probe_ctx = bvh.BVHBSSRDFProbeCtx{
                    .bvh = b,
                    .target_material_id = material_id,
                    .time = time,
                    .alpha_fn = tex.evalAlphaCallback,
                    .alpha_ctx = @ptrCast(@constCast(&self.textures)),
                    .alpha_u = shapes.alpha_u_hash,
                };
                return bssrdf.sampleSp(u_axis, u_disk, sampler, bvh.BVH.probeBssrdf, &probe_ctx);
            },
            .kdtree => |*k| {
                var probe_ctx = bvh.KdTreeBSSRDFProbeCtx{
                    .kdtree = k,
                    .target_material_id = material_id,
                    .time = time,
                    .alpha_fn = tex.evalAlphaCallback,
                    .alpha_ctx = @ptrCast(@constCast(&self.textures)),
                    .alpha_u = shapes.alpha_u_hash,
                };
                return bssrdf.sampleSp(u_axis, u_disk, sampler, bvh.KdTree.probeBssrdf, &probe_ctx);
            },
        }
    }

    /// Evaluates GBufferFilm AOV albedo (does NOT mutate `si` or `swl`).
    pub fn evalAlbedo(
        self: *const Scene,
        si: *const SurfaceInteraction,
        swl: *const SampledWavelengths,
    ) SampledSpectrum {
        return self.materials.evalAlbedo(&self.textures, si.material_id, si, swl);
    }
};

// ============================================================================
// 2. Internal Utility Helpers (Paths, Curves, Params, Encodings, SPD, Diffs)
// ============================================================================

inline fn elevateQuadToCubic(q: [3]Vec3) [4]Vec3 {
    const two_thirds: Float = 2.0 / 3.0;
    const one_third: Float = 1.0 / 3.0;
    return .{
        q[0],
        Vec3.lerp(two_thirds, q[0], q[1]),
        Vec3.lerp(one_third, q[1], q[2]),
        q[2],
    };
}

inline fn bsplineToBezier(bs: [4]Vec3) [4]Vec3 {
    const two_thirds: Float = 2.0 / 3.0;
    const one_third: Float = 1.0 / 3.0;
    const p01 = Vec3.lerp(two_thirds, bs[0], bs[1]);
    const p12 = Vec3.lerp(one_third, bs[1], bs[2]);
    const p21 = Vec3.lerp(two_thirds, bs[1], bs[2]);
    const p23 = Vec3.lerp(one_third, bs[2], bs[3]);
    return .{
        Vec3.lerp(0.5, p01, p12),
        p12,
        p21,
        Vec3.lerp(0.5, p21, p23),
    };
}

fn findColorSpaceStrict(name: []const u8) ?*const RGBColorSpace {
    if (fs.asciiEqlIgnoreCase(name, "srgb")) return spec.getColorSpace(.srgb);
    if (fs.asciiEqlIgnoreCase(name, "dci-p3") or fs.asciiEqlIgnoreCase(name, "dcip3"))
        return spec.getColorSpace(.dci_p3);
    if (fs.asciiEqlIgnoreCase(name, "rec2020")) return spec.getColorSpace(.rec2020);
    if (fs.asciiEqlIgnoreCase(name, "aces2065-1")) return spec.getColorSpace(.aces2065_1);
    return null;
}

inline fn imgColorSpaceToSpecId(ics: codec.ImgColorSpace) ColorSpaceId {
    return switch (ics) {
        .srgb => .srgb,
        .dci_p3 => .dci_p3,
        .rec2020 => .rec2020,
        .aces2065_1 => .aces2065_1,
    };
}

fn stripQuotes(s: []const u8) []const u8 {
    if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') {
        return s[1 .. s.len - 1];
    }
    return s;
}

fn pathDirnameAlloc(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (path.len == 0 or std.mem.eql(u8, path, "-") or path[0] == '<') {
        return allocator.dupe(u8, ".");
    }
    const dir = std.fs.path.dirname(path) orelse return allocator.dupe(u8, ".");
    if (dir.len == 0) return allocator.dupe(u8, ".");
    if (builtin.os.tag != .windows) return allocator.dupe(u8, dir);
    return fs.normalizePath(allocator, dir);
}

/// Resolve relative asset path against root scene dir (pbrt-v4 convention) with fallback to loc dir.
fn resolveAssetPath(allocator: std.mem.Allocator, root_dir: []const u8, loc: FileLoc, raw: []const u8) ![]u8 {
    if (raw.len == 0) return allocator.dupe(u8, "");
    if (builtin.os.tag != .windows) {
        const local = if (loc.filename.len > 0 and loc.filename[0] != '<')
            std.fs.path.dirname(loc.filename) orelse "."
        else
            ".";
        return fs.resolveScenePath(allocator, root_dir, local, raw);
    }
    if (std.fs.path.isAbsolute(raw)) {
        return fs.normalizePath(allocator, raw);
    }

    const base = if (root_dir.len > 0) root_dir else ".";
    const joined1 = try std.fs.path.join(allocator, &.{ base, raw });
    defer allocator.free(joined1);
    const norm1 = try fs.normalizePath(allocator, joined1);

    if (loc.filename.len > 0 and loc.filename[0] != '<') {
        const fdir = pathDirnameAlloc(allocator, loc.filename) catch return norm1;
        defer allocator.free(fdir);
        if (!std.mem.eql(u8, fdir, base)) {
            if (!fs.fileExists(norm1)) {
                const joined2 = std.fs.path.join(allocator, &.{ fdir, raw }) catch return norm1;
                defer allocator.free(joined2);
                const norm2 = fs.normalizePath(allocator, joined2) catch return norm1;
                if (fs.fileExists(norm2)) {
                    allocator.free(norm1);
                    return norm2;
                }
                allocator.free(norm2);
            }
        }
    }
    return norm1;
}

const EncodingSpec = struct {
    enc: codec.ImgEncoding = .auto,
    gamma: Float = 1.0,
};

fn parseEncodingStr(s: []const u8) EncodingSpec {
    if (s.len == 0) return .{};
    if (fs.asciiEqlIgnoreCase(s, "srgb")) return .{ .enc = .srgb, .gamma = 1.0 };
    if (fs.asciiEqlIgnoreCase(s, "linear")) return .{ .enc = .linear, .gamma = 1.0 };
    if (s.len > 6 and fs.asciiEqlIgnoreCase(s[0..6], "gamma ")) {
        const g_str = std.mem.trim(u8, s[6..], " \t");
        if (@import("number.zig").parse(f64, g_str, true)) |value| {
            const g: Float = @floatCast(value);
            if (m.cfIsfinite(g) and g > 0.0) {
                return .{ .enc = .gamma, .gamma = g };
            }
        }
    }
    return .{};
}

fn parseTexFilterMode(s: []const u8, disable_filtering: bool) tex.FilterMode {
    if (s.len > 0 and (fs.asciiEqlIgnoreCase(s, "point") or fs.asciiEqlIgnoreCase(s, "nearest"))) {
        return .point;
    }
    if (disable_filtering) return .bilinear;
    if (s.len == 0 or fs.asciiEqlIgnoreCase(s, "bilinear")) return .bilinear;
    if (fs.asciiEqlIgnoreCase(s, "trilinear")) return .trilinear;
    if (fs.asciiEqlIgnoreCase(s, "ewa")) return .ewa;
    return .bilinear;
}

fn parseTexWrapMode(s: []const u8) tex.WrapMode {
    if (s.len == 0 or fs.asciiEqlIgnoreCase(s, "repeat")) return .repeat;
    if (fs.asciiEqlIgnoreCase(s, "black")) return .black;
    if (fs.asciiEqlIgnoreCase(s, "clamp")) return .clamp;
    if (fs.asciiEqlIgnoreCase(s, "octahedral")) return .octahedral;
    return .repeat;
}

fn parseTexChannel(s: []const u8) tex.TexChannel {
    if (s.len == 0) return .auto;
    if (fs.asciiEqlIgnoreCase(s, "r")) return .r;
    if (fs.asciiEqlIgnoreCase(s, "g")) return .g;
    if (fs.asciiEqlIgnoreCase(s, "b")) return .b;
    if (fs.asciiEqlIgnoreCase(s, "a")) return .a;
    if (fs.asciiEqlIgnoreCase(s, "y")) return .y;
    return .auto;
}

fn parseSpdFile(allocator: std.mem.Allocator, resolved_path: []const u8) !?[]Float {
    if (resolved_path.len == 0) return null;
    const buf = fs.readFileAlloc(allocator, resolved_path) catch return null;
    defer allocator.free(buf);
    if (buf.len == 0) return null;

    var vals: std.ArrayList(Float) = .empty;
    errdefer vals.deinit(allocator);

    var pos: usize = 0;
    while (pos < buf.len) {
        while (pos < buf.len and (buf[pos] == ' ' or buf[pos] == '\t' or buf[pos] == '\r' or buf[pos] == '\n')) {
            pos += 1;
        }
        if (pos >= buf.len) break;
        if (buf[pos] == '#') {
            while (pos < buf.len and buf[pos] != '\n') pos += 1;
            continue;
        }
        const start = pos;
        while (pos < buf.len and buf[pos] != ' ' and buf[pos] != '\t' and buf[pos] != '\r' and buf[pos] != '\n' and buf[pos] != '#') {
            pos += 1;
        }
        if (lexer.parseFloat(buf[start..pos])) |fv| {
            try vals.append(allocator, fv);
        }
    }
    if (vals.items.len < 2 or (vals.items.len & 1) != 0) {
        vals.deinit(allocator);
        return null;
    }
    return try vals.toOwnedSlice(allocator);
}

/// Invert the matrix as supplied, then transpose both halves of the
/// transform. Reversing the order rounds camera origins differently.
fn xfFromPbrtM16(tr: *const [16]Float, in_world: bool) Transform {
    var raw: Mat4 = undefined;
    for (0..4) |i| raw.m[i] = tr[4 * i ..][0..4].*;
    const inv = raw.inverse() orelse if (in_world) Mat4.identity() else return std.mem.zeroes(Transform);
    return Transform.fromPair(raw.transpose(), inv.transpose());
}

test "Camera matrix inverts before transposing as in v4" {
    const xf = xfFromPbrtM16(&.{
        -0.999887, 0.00390257, 0.0145262, 0,
        0,         0.965755,   -0.259457, 0,
        0.0150413, 0.259428,   0.965645,  0,
        0.146624,  -9.36998,   28.765,    1,
    }, false);
    const x = -xf.m_inv.m[0][3];
    if (types.float_as_double) {
        try std.testing.expectApproxEqAbs(@as(Float, 0x1.e09bb55673a7fp-3), x, 1e-14);
    } else {
        try std.testing.expectEqual(@as(Float, 0x1.e09bb4p-3), x);
    }
}

const sceneMatrixProduct = xform.sceneMatrixProduct;
const sceneCompose = xform.sceneCompose;

test "Concatenating a shear accumulates camera translations in v4 order" {
    const shift = Transform.translate(Vec3.init(-0.2, -0.5, 0.6));
    const shear = xfFromPbrtM16(&.{ 1, 0, 0, 0, -1, 1, 0, 0, -1, 0, 1, 0, 0, 0, 0, 1 }, false);
    const camera = sceneCompose(shift, shear);
    const expected: Float = if (types.float_as_double) 0x1.9999999999998p-4 else 0x1.99999p-4;
    try std.testing.expectEqual(expected, camera.m_inv.m[0][3]);
}

fn xfEqual(a: *const Transform, b: *const Transform) bool {
    return std.mem.eql(u8, std.mem.asBytes(&a.m), std.mem.asBytes(&b.m));
}

fn imageHasBadPixels(img: *const codec.Image) bool {
    if (img.width <= 0 or img.height <= 0) return true;
    const pix = img.pixels_f32 orelse return false;
    const n: usize = @as(usize, @intCast(img.width)) * @as(usize, @intCast(img.height)) * @as(usize, @intCast(img.n_channels));
    for (pix[0..@min(n, pix.len)]) |v| {
        if (!std.math.isFinite(v)) return true;
    }
    return false;
}

fn cloneParsedParamInto(arena_alloc: std.mem.Allocator, src: *const ParsedParam, may_be_unused: bool) !ParsedParam {
    var dst = src.*;
    dst.used = false;
    dst.may_be_unused = may_be_unused or src.may_be_unused;
    dst.name = try arena_alloc.dupe(u8, src.name);
    dst.raw_type = try arena_alloc.dupe(u8, src.raw_type);
    if (src.loc.filename.len > 0) {
        dst.loc.filename = try arena_alloc.dupe(u8, src.loc.filename);
    }
    dst.values = switch (src.values) {
        .none => .none,
        .float => |fs_arr| .{ .float = try arena_alloc.dupe(Float, fs_arr) },
        .int => |is_arr| .{ .int = try arena_alloc.dupe(i32, is_arr) },
        .bool => |bs_arr| .{ .bool = try arena_alloc.dupe(u8, bs_arr) },
        .string => |ss_arr| blk: {
            const sc = try arena_alloc.alloc([]const u8, ss_arr.len);
            for (ss_arr, 0..) |s, sidx| {
                sc[sidx] = try arena_alloc.dupe(u8, s);
            }
            break :blk .{ .string = sc };
        },
    };
    return dst;
}

fn cloneMergedParamList(arena_alloc: std.mem.Allocator, attr_pl: ?*const ParamList, pl: ?*const ParamList) !ParamList {
    const n_attr = if (attr_pl) |ap| ap.params.len else 0;
    const n_pl = if (pl) |p| p.params.len else 0;
    const total = n_attr + n_pl;
    if (total == 0) return .{};

    const arr = try arena_alloc.alloc(ParsedParam, total);
    if (attr_pl) |ap| {
        for (ap.params, 0..) |*p, idx| {
            arr[idx] = try cloneParsedParamInto(arena_alloc, p, true);
        }
    }
    if (pl) |p_list| {
        for (p_list.params, 0..) |*p, idx| {
            arr[n_attr + idx] = try cloneParsedParamInto(arena_alloc, p, false);
        }
    }
    return .{ .params = arr, .cap = total };
}

fn appendAttrParams(arena_alloc: std.mem.Allocator, dst: *ParamList, src: *const ParamList) !void {
    if (src.params.len == 0) return;
    const total = dst.params.len + src.params.len;
    const arr = try arena_alloc.alloc(ParsedParam, total);
    if (dst.params.len > 0) {
        @memcpy(arr[0..dst.params.len], dst.params);
    }
    for (src.params, 0..) |*p, idx| {
        arr[dst.params.len + idx] = try cloneParsedParamInto(arena_alloc, p, true);
    }
    dst.params = arr;
    dst.cap = total;
}

// ============================================================================
// 3. Deferred Asset Caches & 2-Phase Scene Builder Structures
// ============================================================================

const RawImgEntry = struct {
    path: []u8,
    enc: codec.ImgEncoding = .auto,
    gamma: Float = 1.0,
    is_exr: bool = false,
    keep_for_light: bool = false,
    emission_loc: ?FileLoc = null, // first Shape requiring this image as a distribution
    img: codec.Image = .{},
    loaded: bool = false,
    scene_img_idx: i32 = -1,
};

const MipmapCacheEntry = struct {
    raw_img_id: i32 = -1,
    filter: tex.FilterMode = .bilinear,
    wrap: tex.WrapMode = .repeat,
    max_aniso: Float = 8.0,
    normal_map: bool = false,
    mm: tex.MIPMap = .{},
    ok: bool = false,
    store_mm_id: i32 = -1,
};

const PtexCacheEntry = struct {
    path: []u8,
    ptx: ?*codec.PtexTexture = null,
    store_ptex_id: i32 = -1,
};

const PlyCacheEntry = struct {
    path: []u8,
    loc: FileLoc, // first Shape using this mesh
    mesh: codec.TriQuadMesh = .{},
    loaded: bool = false,
    load_error: ?anyerror = null,
    refcount: i32 = 1,
};

const NvdbCacheEntry = struct {
    path: []u8,
    grid_name: []u8,
    grid: ?*nanovdb.NanoVdbGrid = null,
    transferred: bool = false,
};

const BsdfCacheEntry = struct {
    path: []u8,
    data: ?bxdf_mod.MeasuredBxDFData = null,
    store_ptr: ?*const bxdf_mod.MeasuredBxDFData = null,
};

const NamedSpecTexIds = struct {
    id: [3]i32 = .{ -1, -1, -1 }, // indexed by RgbSpecType: albedo, unbounded, illuminant
};

const PendingTex = struct {
    name: []const u8,
    is_spectrum: bool = false,
    float_id: i32 = -1,
    texname: []const u8,
    params: ParamList = .{},
    render_from_tex: Transform = Transform.identity(),
    cs: *const RGBColorSpace,
    loc: FileLoc = .{},
    mm_cache_id: i32 = -1,
    ptex_cache_id: i32 = -1,
};

const PendingMat = struct {
    named_key: ?[]const u8 = null,
    type_name: []const u8 = "",
    params: ParamList = .{},
    cs: *const RGBColorSpace,
    loc: FileLoc = .{},
    normal_mm_cache_id: i32 = -1,
    bsdf_cache_id: i32 = -1,
};

const PendingMed = struct {
    name: []const u8 = "",
    type_name: []const u8 = "",
    params: ParamList = .{},
    render_from_med: Transform = Transform.identity(),
    cs: *const RGBColorSpace,
    loc: FileLoc = .{},
    nvdb_dens_id: i32 = -1,
    nvdb_temp_id: i32 = -1,
};

const PendingLight = struct {
    name: []const u8 = "",
    params: ParamList = .{},
    render_from_light: Transform = Transform.identity(),
    cs: *const RGBColorSpace,
    outside_med: ?[]const u8 = null,
    loc: FileLoc = .{},
    raw_img_id: i32 = -1,
};

const PendingAreaLight = struct {
    name: []const u8 = "",
    params: ParamList = .{},
    cs: *const RGBColorSpace,
    loc: FileLoc = .{},
    raw_img_id: i32 = -1,
};

fn destroySceneMesh(alloc: std.mem.Allocator, mesh: anytype) void {
    if (@TypeOf(mesh) == *shapes.BilinearPatchMesh) {
        if (mesh.image_dist) |dc| {
            const dist = @constCast(dc);
            dist.deinit(alloc);
            alloc.destroy(dist);
        }
    }
    mesh.deinit(alloc);
    alloc.destroy(mesh);
}

fn releasePendingMesh(alloc: std.mem.Allocator, payload: *const PendingShapePayload) void {
    switch (payload.*) {
        .trimesh => |opt| if (opt) |tm| destroySceneMesh(alloc, tm),
        .blpmesh => |bp| if (bp.mesh) |bm| destroySceneMesh(alloc, bm),
        else => {},
    }
}

const PendingShapePayload = union(enum) {
    plymesh: struct {
        ply_cache_id: i32 = -1,
        disp_tex_name: ?[]const u8 = null,
        edge_length: Float = 1.0,
    },
    trimesh: ?*shapes.TriangleMesh,
    blpmesh: struct {
        mesh: ?*shapes.BilinearPatchMesh = null,
        emiss_raw_img_id: i32 = -1,
    },
    sphere: shapes.Sphere,
    cylinder: shapes.Cylinder,
    disk: shapes.Disk,
    curve: struct {
        offset: u32 = 0,
        count: u32 = 0,
    },
};

const PendingShape = struct {
    payload: PendingShapePayload,
    reverse_orientation: bool = false,
    has_const_alpha: bool = false,
    mat_pending_idx: i32 = 0,
    named_mat: ?[]const u8 = null,
    area_light_idx: i32 = -1,
    inside_med: ?[]const u8 = null,
    outside_med: ?[]const u8 = null,
    alpha_tex_name: ?[]const u8 = null,
    const_alpha: Float = 1.0,
    loc: FileLoc = .{},
    render_from_obj: Transform = Transform.identity(),
};

const PendingProto = struct {
    name: ?[]const u8 = null,
    shapes: std.ArrayList(PendingShape) = .empty,
    children: std.ArrayList(PendingInstance) = .empty,
    blas: ?*bvh.BVH = null,
};

const PendingInstance = struct {
    proto_idx: i32 = -1,
    render_from_obj: Transform = Transform.identity(),
    anim_render_from_obj: AnimatedTransform = .{},
    is_animated: bool = false,
};

const CoordSysEntry = struct {
    ctm: [2]Transform = .{ Transform.identity(), Transform.identity() },
};

const GraphicsState = struct {
    ctm: [2]Transform = .{ Transform.identity(), Transform.identity() },
    active_xform_bits: u8 = 3,
    xform_start_time: Float = 0.0,
    xform_end_time: Float = 1.0,
    reverse_orientation: bool = false,
    color_space: *const RGBColorSpace,
    current_mat_idx: i32 = 0,
    current_mat_name: ?[]const u8 = null,
    current_inside_med: ?[]const u8 = null,
    current_outside_med: ?[]const u8 = null,
    area_light_name: ?[]const u8 = null,
    area_light_params: ParamList = .{},
    area_light_cs: *const RGBColorSpace,
    area_light_loc: FileLoc = .{},
    attr_shape: ParamList = .{},
    attr_light: ParamList = .{},
    attr_material: ParamList = .{},
    attr_medium: ParamList = .{},
    attr_texture: ParamList = .{},
};

const StateStackEntry = struct {
    state: GraphicsState,
    active_proto: i32,
    kind: u8, // 'a' = AttributeBegin, 't' = TransformBegin, 'o' = ObjectBegin, 'i' = Import
};

const SceneBuilder = struct {
    allocator: std.mem.Allocator,
    arena: mem.Arena,
    root_dir: []u8,
    opts: SceneOverrides,
    had_error: bool = false,
    err: ParseError = .{},
    active_target: ?*ParserTarget = null,

    // Runtime options (combined from opts & Option directives)
    render_cs: RenderCoordSys = .camera_world,
    displacement_edge_scale: Float = 1.0,
    disable_pixel_jitter: bool = false,
    disable_wavelength_jitter: bool = false,
    disable_texture_filtering: bool = false,
    disable_image_textures: bool = false,
    force_diffuse: bool = false,
    use_wavefront: bool = false,
    seed: i32 = 0,
    has_option_seed: bool = false,

    // Coordinate system & GraphicsState stack
    gs: GraphicsState,
    stack: std.ArrayList(StateStackEntry) = .empty,

    render_from_world: Transform = Transform.identity(),
    world_from_render: Transform = Transform.identity(),

    coord_sys_map: std.StringHashMapUnmanaged(i32) = .empty,
    coord_sys_list: std.ArrayList(CoordSysEntry) = .empty,

    // Options-block entities
    filter_name: []const u8 = "gaussian",
    filter_params: ParamList = .{},
    film_name: []const u8 = "rgb",
    film_params: ParamList = .{},
    film_loc: FileLoc = .{},
    film_cs: *const RGBColorSpace,
    camera_name: []const u8 = "perspective",
    camera_params: ParamList = .{},
    camera_cs: *const RGBColorSpace,
    cam_world_from_cam: [2]Transform = .{ Transform.identity(), Transform.identity() },
    cam_t0: Float = 0.0,
    cam_t1: Float = 1.0,
    cam_medium_name: ?[]const u8 = null,
    cam_loc: FileLoc = .{},
    camera_transform_error: ?[]const u8 = null,
    in_world: bool = false,
    sampler_name: []const u8 = "zsobol",
    sampler_loc: FileLoc = .{},
    sampler_params: ParamList = .{},
    integrator_name: []const u8 = "volpath",
    integrator_params: ParamList = .{},
    integrator_loc: FileLoc = .{},
    accel_name: []const u8 = "bvh",
    accel_params: ParamList = .{},

    // Deduplicated asset caches
    raw_img_map: std.StringHashMapUnmanaged(i32) = .empty,
    raw_imgs: std.ArrayList(RawImgEntry) = .empty,

    mm_cache_map: std.StringHashMapUnmanaged(i32) = .empty,
    mm_cache: std.ArrayList(MipmapCacheEntry) = .empty,

    ptex_cache_map: std.StringHashMapUnmanaged(i32) = .empty,
    ptex_cache: std.ArrayList(PtexCacheEntry) = .empty,

    ply_cache_map: std.StringHashMapUnmanaged(i32) = .empty,
    ply_cache: std.ArrayList(PlyCacheEntry) = .empty,

    nvdb_cache_map: std.StringHashMapUnmanaged(i32) = .empty,
    nvdb_cache: std.ArrayList(NvdbCacheEntry) = .empty,

    bsdf_cache_map: std.StringHashMapUnmanaged(i32) = .empty,
    bsdf_cache: std.ArrayList(BsdfCacheEntry) = .empty,

    // Pending world entities
    texs: std.ArrayList(PendingTex) = .empty,
    mats: std.ArrayList(PendingMat) = .empty,
    meds: std.ArrayList(PendingMed) = .empty,
    lights: std.ArrayList(PendingLight) = .empty,
    area_lights: std.ArrayList(PendingAreaLight) = .empty,
    world_shapes: std.ArrayList(PendingShape) = .empty,
    pending_curves: std.ArrayList(shapes.Curve) = .empty,

    proto_map: std.StringHashMapUnmanaged(i32) = .empty,
    protos: std.ArrayList(PendingProto) = .empty,
    active_proto: i32 = -1, // -1 when outside ObjectBegin

    instances: std.ArrayList(PendingInstance) = .empty,

    // Phase 2 lookup maps
    float_tex_map: std.StringHashMapUnmanaged(i32) = .empty,
    area_alpha: []const AlphaKind = &.{},
    spec_tex_map: std.StringHashMapUnmanaged(i32) = .empty,
    spec_tex_ids: std.ArrayList(NamedSpecTexIds) = .empty,
    named_mat_map: std.StringHashMapUnmanaged(i32) = .empty,
    pending_mat_to_id: []i32 = &.{},
    named_med_map: std.StringHashMapUnmanaged(i32) = .empty,

    // Intern cache for FileLoc.filename
    last_loc_interned: []const u8 = "",

    fn init(allocator: std.mem.Allocator, root_dir: []const u8, opts_in: SceneOverrides) !SceneBuilder {
        var opts = opts_in;
        if (!(opts.displacement_edge_scale > 0.0)) opts.displacement_edge_scale = 1.0;

        const rdir = if (builtin.os.tag != .windows)
            try allocator.dupe(u8, if (root_dir.len > 0) root_dir else ".")
        else if (root_dir.len > 0)
            try fs.normalizePath(allocator, root_dir)
        else
            try allocator.dupe(u8, ".");

        const srgb = spec.getColorSpace(.srgb);
        var b = SceneBuilder{
            .allocator = allocator,
            .arena = mem.Arena.init(allocator),
            .root_dir = rdir,
            .opts = opts,
            .render_cs = opts.render_coord_sys,
            .displacement_edge_scale = opts.displacement_edge_scale,
            .disable_pixel_jitter = opts.disable_pixel_jitter,
            .disable_wavelength_jitter = opts.disable_wavelength_jitter,
            .disable_texture_filtering = opts.disable_texture_filtering,
            .disable_image_textures = opts.disable_image_textures,
            .force_diffuse = opts.force_diffuse,
            .use_wavefront = opts.use_wavefront,
            .seed = opts.seed,
            .gs = .{ .color_space = srgb, .area_light_cs = srgb },
            .film_cs = srgb,
            .camera_cs = srgb,
        };
        errdefer b.deinit();

        // Material 0: default diffuse (0.5, 0.5, 0.5), matching pbrt-v4
        const empty_pl = ParamList{};
        _ = try b.addPendingMaterial(null, "diffuse", &empty_pl, .{});
        return b;
    }

    fn freeUnclaimedShapes(allocator: std.mem.Allocator, list: *std.ArrayList(PendingShape)) void {
        for (list.items) |*sh| releasePendingMesh(allocator, &sh.payload);
        list.deinit(allocator);
        list.* = .empty;
    }

    fn deinit(self: *SceneBuilder) void {
        const alloc = self.allocator;
        if (self.root_dir.len > 0) alloc.free(self.root_dir);
        self.stack.deinit(alloc);
        self.coord_sys_list.deinit(alloc);

        for (self.raw_imgs.items) |*ent| {
            if (ent.loaded) ent.img.deinit(alloc);
            alloc.free(ent.path);
        }
        self.raw_imgs.deinit(alloc);

        for (self.mm_cache.items) |*me| {
            if (me.mm.levels.len > 0) me.mm.deinit(alloc);
        }
        self.mm_cache.deinit(alloc);

        for (self.ptex_cache.items) |*pe| {
            if (pe.ptx) |ptx| ptx.deinit();
            alloc.free(pe.path);
        }
        self.ptex_cache.deinit(alloc);

        for (self.ply_cache.items) |*pe| {
            if (pe.loaded) pe.mesh.deinit(alloc);
            alloc.free(pe.path);
        }
        self.ply_cache.deinit(alloc);

        for (self.nvdb_cache.items) |*ne| {
            if (ne.grid) |g| {
                if (!ne.transferred) {
                    g.deinit(alloc);
                    alloc.destroy(g);
                }
            }
            alloc.free(ne.path);
            alloc.free(ne.grid_name);
        }
        self.nvdb_cache.deinit(alloc);

        for (self.bsdf_cache.items) |*be| {
            if (be.data) |*d| d.deinit(alloc);
            alloc.free(be.path);
        }
        self.bsdf_cache.deinit(alloc);

        self.texs.deinit(alloc);
        self.mats.deinit(alloc);
        self.meds.deinit(alloc);
        self.lights.deinit(alloc);
        self.area_lights.deinit(alloc);
        freeUnclaimedShapes(alloc, &self.world_shapes);
        self.pending_curves.deinit(alloc);
        for (self.protos.items) |*pr| {
            freeUnclaimedShapes(alloc, &pr.shapes);
            pr.children.deinit(alloc);
        }
        self.protos.deinit(alloc);
        self.instances.deinit(alloc);

        self.spec_tex_ids.deinit(alloc);
        if (self.pending_mat_to_id.len > 0) alloc.free(self.pending_mat_to_id);

        self.coord_sys_map.deinit(alloc);
        self.raw_img_map.deinit(alloc);
        self.mm_cache_map.deinit(alloc);
        self.ptex_cache_map.deinit(alloc);
        self.ply_cache_map.deinit(alloc);
        self.nvdb_cache_map.deinit(alloc);
        self.bsdf_cache_map.deinit(alloc);
        self.proto_map.deinit(alloc);
        self.float_tex_map.deinit(alloc);
        self.spec_tex_map.deinit(alloc);
        self.named_mat_map.deinit(alloc);
        self.named_med_map.deinit(alloc);

        self.arena.deinit();
    }

    inline fn arenaAlloc(self: *SceneBuilder) std.mem.Allocator {
        return self.arena.allocator();
    }

    fn arenaDup(self: *SceneBuilder, s: []const u8) ![]const u8 {
        if (s.len == 0) return "";
        return self.arenaAlloc().dupe(u8, s);
    }

    fn internLoc(self: *SceneBuilder, loc_in: FileLoc) FileLoc {
        var loc = loc_in;
        if (loc.filename.len == 0) return loc;
        if (self.last_loc_interned.len > 0 and
            (loc.filename.ptr == self.last_loc_interned.ptr or std.mem.eql(u8, loc.filename, self.last_loc_interned)))
        {
            loc.filename = self.last_loc_interned;
            return loc;
        }
        const dup = self.arenaDup(loc.filename) catch {
            loc.filename = "";
            return loc;
        };
        self.last_loc_interned = dup;
        loc.filename = dup;
        return loc;
    }

    fn setError(self: *SceneBuilder, loc: FileLoc, comptime fmt: []const u8, args: anytype) void {
        self.had_error = true;
        if (!self.err.has_error) {
            self.err.setError(loc, fmt, args);
        }
        if (self.active_target) |t| {
            t.setAbort(fmt, args);
        }
    }

    fn warn(self: *const SceneBuilder, loc: FileLoc, comptime fmt: []const u8, args: anytype) void {
        if (self.opts.quiet) return;
        var buf: [640]u8 = undefined;
        var msg_buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, fmt, args) catch return;
        const line = if (loc.filename.len > 0)
            std.fmt.bufPrint(&buf, "warning: {s}:{d}:{d}: {s}\n", .{ loc.filename, loc.line, loc.column, msg }) catch return
        else
            std.fmt.bufPrint(&buf, "warning: {s}\n", .{msg}) catch return;
        fs.writeStderr(line);
    }

    // ---- Phase 1 Deduplicated Asset Registration ----

    fn assetRegistrationError(self: *SceneBuilder, loc: FileLoc, path: []const u8, err: anyerror) void {
        self.setError(loc, "Could not register asset \"{s}\" ({s}).", .{ path, @errorName(err) });
    }

    fn cacheRegRawImg(
        self: *SceneBuilder,
        raw_path: []const u8,
        loc: FileLoc,
        enc: codec.ImgEncoding,
        gamma: Float,
        keep_for_light: bool,
    ) !i32 {
        if (raw_path.len == 0) return -1;
        const resolved = try resolveAssetPath(self.allocator, self.root_dir, loc, raw_path);
        errdefer self.allocator.free(resolved);

        const gamma_bits = if (enc == .gamma) types.floatToBits(gamma) else 0;
        var key_buf: [4352]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "{s}|{d}|{d}", .{ resolved, @backingInt(enc), gamma_bits }) catch
            return error.OutOfMemory;

        if (self.raw_img_map.get(key)) |existing| {
            self.allocator.free(resolved);
            if (keep_for_light) self.raw_imgs.items[@intCast(existing)].keep_for_light = true;
            return existing;
        }

        const id: i32 = @intCast(self.raw_imgs.items.len);
        try self.raw_imgs.append(self.allocator, .{
            .path = resolved,
            .enc = enc,
            .gamma = gamma,
            .is_exr = fs.endsWithIgnoreCase(resolved, ".exr"),
            .keep_for_light = keep_for_light,
        });
        errdefer _ = self.raw_imgs.pop();
        const arena_key = try self.arenaDup(key);
        try self.raw_img_map.put(self.allocator, arena_key, id);
        return id;
    }

    fn cacheRegMipmap(
        self: *SceneBuilder,
        raw_path: []const u8,
        loc: FileLoc,
        enc: codec.ImgEncoding,
        gamma: Float,
        filter: tex.FilterMode,
        wrap: tex.WrapMode,
        max_aniso: Float,
        normal_map: bool,
    ) !i32 {
        const raw_id = try self.cacheRegRawImg(raw_path, loc, enc, gamma, false);
        if (raw_id < 0) return -1;

        var key_buf: [128]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "{d}|{d}|{d}|{d}|{d}", .{
            raw_id,
            @backingInt(filter),
            @backingInt(wrap),
            types.floatToBits(max_aniso),
            @intFromBool(normal_map),
        }) catch return error.OutOfMemory;

        if (self.mm_cache_map.get(key)) |existing| return existing;

        const id: i32 = @intCast(self.mm_cache.items.len);
        try self.mm_cache.append(self.allocator, .{
            .raw_img_id = raw_id,
            .filter = filter,
            .wrap = wrap,
            .max_aniso = max_aniso,
            .normal_map = normal_map,
        });
        errdefer _ = self.mm_cache.pop();
        const arena_key = try self.arenaDup(key);
        try self.mm_cache_map.put(self.allocator, arena_key, id);
        return id;
    }

    fn cacheRegPtex(self: *SceneBuilder, raw_path: []const u8, loc: FileLoc) !i32 {
        if (raw_path.len == 0) return -1;
        const resolved = try resolveAssetPath(self.allocator, self.root_dir, loc, raw_path);
        errdefer self.allocator.free(resolved);

        if (self.ptex_cache_map.get(resolved)) |existing| {
            self.allocator.free(resolved);
            return existing;
        }

        const id: i32 = @intCast(self.ptex_cache.items.len);
        try self.ptex_cache.append(self.allocator, .{ .path = resolved });
        errdefer _ = self.ptex_cache.pop();
        try self.ptex_cache_map.put(self.allocator, resolved, id);
        return id;
    }

    fn cacheRegPly(self: *SceneBuilder, raw_path: []const u8, loc: FileLoc) !i32 {
        const resolved = try resolveAssetPath(self.allocator, self.root_dir, loc, raw_path);
        errdefer self.allocator.free(resolved);

        if (self.ply_cache_map.get(resolved)) |existing| {
            self.allocator.free(resolved);
            self.ply_cache.items[@intCast(existing)].refcount += 1;
            return existing;
        }

        const id: i32 = @intCast(self.ply_cache.items.len);
        try self.ply_cache.ensureUnusedCapacity(self.allocator, 1);
        try self.ply_cache_map.put(self.allocator, resolved, id);
        self.ply_cache.appendAssumeCapacity(.{ .path = resolved, .loc = self.internLoc(loc) });
        return id;
    }

    fn cacheRegNvdb(self: *SceneBuilder, raw_path: []const u8, grid_name_in: []const u8, loc: FileLoc) !i32 {
        if (raw_path.len == 0) return -1;
        const resolved = try resolveAssetPath(self.allocator, self.root_dir, loc, raw_path);
        errdefer self.allocator.free(resolved);
        const gn = if (grid_name_in.len > 0) grid_name_in else "density";

        var key_buf: [4352]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "{s}|{s}", .{ resolved, gn }) catch return error.OutOfMemory;
        if (self.nvdb_cache_map.get(key)) |existing| {
            self.allocator.free(resolved);
            return existing;
        }

        const gn_dup = try self.allocator.dupe(u8, gn);
        errdefer self.allocator.free(gn_dup);

        const id: i32 = @intCast(self.nvdb_cache.items.len);
        try self.nvdb_cache.append(self.allocator, .{ .path = resolved, .grid_name = gn_dup });
        errdefer _ = self.nvdb_cache.pop();
        const arena_key = try self.arenaDup(key);
        try self.nvdb_cache_map.put(self.allocator, arena_key, id);
        return id;
    }

    fn cacheRegBsdf(self: *SceneBuilder, raw_path: []const u8, loc: FileLoc) !i32 {
        if (raw_path.len == 0) return -1;
        const resolved = try resolveAssetPath(self.allocator, self.root_dir, loc, raw_path);
        errdefer self.allocator.free(resolved);

        if (self.bsdf_cache_map.get(resolved)) |existing| {
            self.allocator.free(resolved);
            return existing;
        }

        const id: i32 = @intCast(self.bsdf_cache.items.len);
        try self.bsdf_cache.append(self.allocator, .{ .path = resolved });
        errdefer _ = self.bsdf_cache.pop();
        try self.bsdf_cache_map.put(self.allocator, resolved, id);
        return id;
    }

    // ---- GraphicsState & Transform Helpers ----

    fn gsApplyXform(self: *SceneBuilder, t: Transform, replace: bool) void {
        if ((self.gs.active_xform_bits & 1) != 0) {
            self.gs.ctm[0] = if (replace) t else sceneCompose(self.gs.ctm[0], t);
        }
        if ((self.gs.active_xform_bits & 2) != 0) {
            self.gs.ctm[1] = if (replace) t else sceneCompose(self.gs.ctm[1], t);
        }
    }

    fn renderFromObj(self: *const SceneBuilder, idx: usize) Transform {
        return Transform.fromMat4(sceneMatrixProduct(self.render_from_world.m, self.gs.ctm[idx].m));
    }

    fn gsIsAnimated(self: *const SceneBuilder) bool {
        if (self.gs.xform_start_time == self.gs.xform_end_time) return false;
        return !xfEqual(&self.gs.ctm[0], &self.gs.ctm[1]);
    }

    fn saveCoordSys(self: *SceneBuilder, name: []const u8, ctm: [2]Transform) !void {
        if (name.len == 0) return;
        if (self.coord_sys_map.get(name)) |idx| {
            self.coord_sys_list.items[@intCast(idx)].ctm = ctm;
            return;
        }
        const idx: i32 = @intCast(self.coord_sys_list.items.len);
        try self.coord_sys_list.append(self.allocator, .{ .ctm = ctm });
        const key = try self.arenaDup(name);
        try self.coord_sys_map.put(self.allocator, key, idx);
    }

    fn pushState(self: *SceneBuilder, kind: u8) !void {
        try self.stack.append(self.allocator, .{ .state = self.gs, .kind = kind, .active_proto = self.active_proto });
    }

    fn popState(self: *SceneBuilder, expected_kind: u8, loc: FileLoc) void {
        if (self.stack.items.len == 0 or self.stack.items[self.stack.items.len - 1].kind == 'i') {
            self.warn(loc, "unmatched End directive", .{});
            return;
        }
        const top = self.stack.pop().?;
        if (expected_kind == 't' and top.kind == 't') {
            self.gs.ctm = top.state.ctm;
            self.gs.active_xform_bits = top.state.active_xform_bits;
        } else {
            self.gs = top.state;
        }
    }

    fn cameraEndpointValid(wfc: *const Transform) bool {
        for (0..4) |i| for (0..4) |j| {
            if (!std.math.isFinite(wfc.m.m[i][j]) or !std.math.isFinite(wfc.m_inv.m[i][j]))
                return false;
        };

        // Check the original camera-from-world matrix. Re-inverting its
        // rounded reciprocal may overflow for valid large scales.
        if (wfc.m_inv.inverse() == null) return false;
        const w = wfc.m.m[3][3];
        if (w == 0) return false;
        for (0..3) |i| {
            if (!std.math.isFinite(wfc.m.m[i][3] / w)) return false;
        }
        return true;
    }

    fn computeRenderXform(self: *SceneBuilder) void {
        // A later Camera may replace this declaration before finalization.
        self.world_from_render = Transform.identity();
        self.render_from_world = Transform.identity();
        if (!cameraEndpointValid(&self.cam_world_from_cam[0]) or
            !cameraEndpointValid(&self.cam_world_from_cam[1]))
        {
            self.camera_transform_error = "Camera transform must be finite and invertible with a finite camera origin.";
            return;
        }
        const wfc = AnimatedTransform.make(
            self.cam_world_from_cam[0],
            self.cam_t0,
            self.cam_world_from_cam[1],
            self.cam_t1,
        );
        if (wfc.decomposition_failed) {
            self.camera_transform_error = "Animated camera transform cannot be decomposed.";
            return;
        }
        self.camera_transform_error = null;
        const cam_xf = fc.CameraTransform.init(wfc, self.render_cs.toFilmSpace());
        self.world_from_render = cam_xf.world_from_render;
        self.render_from_world = cam_xf.render_from_world;
    }

    fn addPendingMaterial(
        self: *SceneBuilder,
        named_key: ?[]const u8,
        type_name: []const u8,
        params: *const ParamList,
        loc: FileLoc,
    ) !i32 {
        const merged = try cloneMergedParamList(self.arenaAlloc(), &self.gs.attr_material, params);
        const eff_type = if (type_name.len > 0) type_name else merged.getOneString("type", "");

        var normal_mm_id: i32 = -1;
        const nmap_fn = merged.getOneString("normalmap", "");
        if (nmap_fn.len > 0) {
            normal_mm_id = try self.cacheRegMipmap(nmap_fn, loc, .linear, 1.0, .bilinear, .repeat, 1.0, true);
        }

        var bsdf_id: i32 = -1;
        if (std.mem.eql(u8, eff_type, "measured")) {
            const bfn = merged.getOneString("filename", "");
            if (bfn.len > 0) bsdf_id = try self.cacheRegBsdf(bfn, loc);
        }

        const idx: i32 = @intCast(self.mats.items.len);
        try self.mats.append(self.allocator, .{
            .named_key = if (named_key) |nk| try self.arenaDup(nk) else null,
            .type_name = try self.arenaDup(eff_type),
            .params = merged,
            .cs = self.gs.color_space,
            .loc = self.internLoc(loc),
            .normal_mm_cache_id = normal_mm_id,
            .bsdf_cache_id = bsdf_id,
        });
        return idx;
    }

    fn validMeshIndices(self: *SceneBuilder, loc: FileLoc, kind: []const u8, indices: []const i32, n_verts: usize) bool {
        for (indices) |vi| {
            if (vi < 0 or @as(usize, @intCast(vi)) >= n_verts) {
                self.setError(loc, "{s}: vertex index {d} out of bounds for {d} vertices", .{ kind, vi, n_verts });
                return false;
            }
        }
        return true;
    }

    fn buildInlineTrimesh(self: *SceneBuilder, loc: FileLoc, name: []const u8, pl: *const ParamList, xf: *const Transform, rev: bool) !?*shapes.TriangleMesh {
        const pts = pl.getPoint3s("P") orelse return null;
        if (pts.len == 0) return null;

        const default_idx = [3]i32{ 0, 1, 2 };
        const idx_in: []const i32 = if (pl.getInts("indices")) |arr|
            arr
        else if (pts.len == 3)
            &default_idx
        else
            return null;

        const n_tris = idx_in.len / 3;
        if (n_tris == 0) return null;
        if (!self.validMeshIndices(loc, name, idx_in[0 .. n_tris * 3], pts.len)) return null;

        const alloc = self.allocator;
        const mesh = try alloc.create(shapes.TriangleMesh);
        mesh.* = .{
            .n_verts = @intCast(pts.len),
            .n_tris = @intCast(n_tris),
            .reverse_orientation = rev,
            .transform_swaps_handedness = xf.swaps_handedness,
        };
        errdefer {
            mesh.deinit(alloc);
            alloc.destroy(mesh);
        }

        mesh.p = try alloc.alloc(Vec3, pts.len);
        for (pts, 0..) |pt, idx| mesh.p[idx] = xf.applyPoint(pt);

        mesh.indices = try alloc.alloc(i32, n_tris * 3);
        @memcpy(mesh.indices, idx_in[0 .. n_tris * 3]);

        if (pl.getNormal3s("N")) |normals_in| {
            if (normals_in.len == pts.len) {
                const normals = try alloc.alloc(Vec3, pts.len);
                for (normals_in, 0..) |no, idx| {
                    // Lengths affect interpolation and dN/du,v; normalize only at hit.
                    var nw = xf.applyNormal(no);
                    if (rev) nw = nw.neg();
                    normals[idx] = nw;
                }
                mesh.n = normals;
            }
        }

        if (pl.getVector3s("S")) |tangents_in| {
            if (tangents_in.len == pts.len) {
                const tangents = try alloc.alloc(Vec3, pts.len);
                for (tangents_in, 0..) |tv, idx| tangents[idx] = xf.applyVec(tv);
                mesh.s = tangents;
            }
        }

        if (pl.getPoint2s("uv") orelse pl.getPoint2s("st")) |uvs_in| {
            if (uvs_in.len == pts.len) {
                mesh.uv = try alloc.dupe(Vec2, uvs_in);
            }
        } else if (pl.getFloats("uv") orelse pl.getFloats("st")) |fuv| {
            if (fuv.len == 2 * pts.len) {
                const uvs = try alloc.alloc(Vec2, pts.len);
                for (0..pts.len) |idx| uvs[idx] = Vec2.init(fuv[2 * idx], fuv[2 * idx + 1]);
                mesh.uv = uvs;
            }
        }

        if (pl.getInts("faceIndices")) |fi| {
            if (fi.len == n_tris) {
                mesh.face_indices = try alloc.dupe(i32, fi);
            }
        }

        return mesh;
    }

    fn buildInlineBlpmesh(self: *SceneBuilder, loc: FileLoc, name: []const u8, pl: *const ParamList, xf: *const Transform, rev: bool) !?*shapes.BilinearPatchMesh {
        const pts = pl.getPoint3s("P") orelse return null;
        if (pts.len == 0) return null;

        const default_idx = [4]i32{ 0, 1, 2, 3 };
        const idx_in: []const i32 = if (pl.getInts("indices")) |arr|
            arr
        else if (pts.len == 4)
            &default_idx
        else
            return null;

        const n_patches = idx_in.len / 4;
        if (n_patches == 0) return null;
        if (!self.validMeshIndices(loc, name, idx_in[0 .. n_patches * 4], pts.len)) return null;

        const alloc = self.allocator;
        const mesh = try alloc.create(shapes.BilinearPatchMesh);
        mesh.* = .{
            .n_verts = @intCast(pts.len),
            .n_patches = @intCast(n_patches),
            .reverse_orientation = rev,
            .transform_swaps_handedness = xf.swaps_handedness,
        };
        errdefer {
            mesh.deinit(alloc);
            alloc.destroy(mesh);
        }

        mesh.p = try alloc.alloc(Vec3, pts.len);
        for (pts, 0..) |pt, idx| mesh.p[idx] = xf.applyPoint(pt);

        mesh.indices = try alloc.alloc(i32, n_patches * 4);
        @memcpy(mesh.indices, idx_in[0 .. n_patches * 4]);

        if (pl.getNormal3s("N")) |normals_in| {
            if (normals_in.len == pts.len) {
                const normals = try alloc.alloc(Vec3, pts.len);
                for (normals_in, 0..) |no, idx| {
                    var nw = xf.applyNormal(no);
                    if (rev) nw = nw.neg();
                    normals[idx] = nw;
                }
                mesh.n = normals;
            }
        }

        if (pl.getPoint2s("uv")) |uvs_in| {
            if (uvs_in.len == pts.len) {
                mesh.uv = try alloc.dupe(Vec2, uvs_in);
            }
        }

        if (pl.getInts("faceIndices")) |fi| {
            if (fi.len == n_patches) {
                mesh.face_indices = try alloc.dupe(i32, fi);
            }
        }

        return mesh;
    }

    const CurveBatch = struct {
        offset: u32,
        count: u32,
    };

    fn buildInlineCurvesInto(self: *SceneBuilder, pl: *const ParamList, xf: *const Transform, rev: bool) !?CurveBatch {
        const cp_in = pl.getPoint3s("P") orelse return null;
        if (cp_in.len < 3) return null;

        const width = pl.getOneFloat("width", 1.0);
        const width0 = pl.getOneFloat("width0", width);
        const width1 = pl.getOneFloat("width1", width);
        const degree = pl.getOneInt("degree", 3);
        if (degree != 2 and degree != 3) return null;
        const deg_u: usize = @intCast(degree);

        const basis = pl.getOneString("basis", "bezier");
        const is_bspline = std.mem.eql(u8, basis, "bspline");
        if (!is_bspline and !std.mem.eql(u8, basis, "bezier")) return null;

        var n_segs: usize = 0;
        if (!is_bspline) {
            if (cp_in.len < deg_u + 1 or ((cp_in.len - 1) % deg_u) != 0) return null;
            n_segs = (cp_in.len - 1) / deg_u;
        } else {
            if (cp_in.len < deg_u + 1) return null;
            n_segs = cp_in.len - deg_u;
        }
        if (n_segs == 0) return null;

        const type_str = pl.getOneString("type", "flat");
        var ctype: shapes.CurveType = .flat;
        if (std.mem.eql(u8, type_str, "cylinder")) {
            ctype = .cylinder;
        } else if (std.mem.eql(u8, type_str, "ribbon")) {
            ctype = .ribbon;
        }

        const normals = pl.getNormal3s("N");
        if (ctype == .ribbon and (normals == null or normals.?.len < n_segs + 1)) {
            ctype = .flat;
        }

        const sd: u8 = @intCast(std.math.clamp(pl.getOneInt("splitdepth", 3), 0, 6));

        const base: u32 = @intCast(self.pending_curves.items.len);
        try self.pending_curves.ensureUnusedCapacity(self.allocator, n_segs);
        const n_segs_f: Float = @floatFromInt(n_segs);

        for (0..n_segs) |seg| {
            var seg_cp: [4]Vec3 = undefined;
            if (!is_bspline) {
                if (degree == 2) {
                    const q = [3]Vec3{
                        cp_in[seg * 2 + 0],
                        cp_in[seg * 2 + 1],
                        cp_in[seg * 2 + 2],
                    };
                    seg_cp = elevateQuadToCubic(q);
                } else {
                    for (0..4) |k| seg_cp[k] = cp_in[seg * 3 + k];
                }
            } else {
                if (degree == 2) {
                    const p0 = cp_in[seg + 0];
                    const p1 = cp_in[seg + 1];
                    const p2 = cp_in[seg + 2];
                    const q = [3]Vec3{
                        p0.add(p1).scale(0.5),
                        p1,
                        p1.add(p2).scale(0.5),
                    };
                    seg_cp = elevateQuadToCubic(q);
                } else {
                    const bs = [4]Vec3{
                        cp_in[seg + 0],
                        cp_in[seg + 1],
                        cp_in[seg + 2],
                        cp_in[seg + 3],
                    };
                    seg_cp = bsplineToBezier(bs);
                }
            }

            const t0 = @as(Float, @floatFromInt(seg)) / n_segs_f;
            const t1 = @as(Float, @floatFromInt(seg + 1)) / n_segs_f;
            const sw0 = types.flerp(t0, width0, width1);
            const sw1 = types.flerp(t1, width0, width1);

            var rib_opt: ?[2]Vec3 = null;
            if (ctype == .ribbon) {
                if (normals) |ns| {
                    rib_opt = .{
                        ns[seg],
                        ns[seg + 1],
                    };
                }
            }

            self.pending_curves.appendAssumeCapacity(shapes.Curve.init(
                seg_cp,
                sw0,
                sw1,
                ctype,
                rib_opt,
                0.0,
                1.0,
                sd,
                rev,
                xf.swaps_handedness,
            ));
        }

        return .{ .offset = base, .count = @intCast(n_segs) };
    }

    fn optStrEql(a: ?[]const u8, b: ?[]const u8) bool {
        if (a == null and b == null) return true;
        if (a == null or b == null) return false;
        return std.mem.eql(u8, a.?, b.?);
    }

    fn pushPendingShape(self: *SceneBuilder, sh: PendingShape) !void {
        const list: *std.ArrayList(PendingShape) = if (self.active_proto >= 0)
            &self.protos.items[@intCast(self.active_proto)].shapes
        else
            &self.world_shapes;

        // Coalesce consecutive curve batches with identical state (matches c/ hair/fur fast path)
        if (sh.payload == .curve and list.items.len > 0) {
            const prev = &list.items[list.items.len - 1];
            if (prev.payload == .curve and
                std.meta.eql(prev.render_from_obj, sh.render_from_obj) and
                prev.payload.curve.offset + prev.payload.curve.count == sh.payload.curve.offset and
                prev.mat_pending_idx == sh.mat_pending_idx and
                prev.area_light_idx == sh.area_light_idx and
                prev.has_const_alpha == sh.has_const_alpha and
                (!sh.has_const_alpha or prev.const_alpha == sh.const_alpha) and
                optStrEql(prev.named_mat, sh.named_mat) and
                optStrEql(prev.inside_med, sh.inside_med) and
                optStrEql(prev.outside_med, sh.outside_med) and
                optStrEql(prev.alpha_tex_name, sh.alpha_tex_name))
            {
                prev.payload.curve.count += sh.payload.curve.count;
                return;
            }
        }
        try list.append(self.allocator, sh);
    }

    fn pushAnimatedShape(self: *SceneBuilder, sh: PendingShape, start: Transform) !void {
        // Interpolate the moving primitive and its enclosing instance
        // independently. Keep the nested transform in the parent BLAS.
        const pid: i32 = @intCast(self.protos.items.len);
        try self.protos.append(self.allocator, .{ .name = null });
        // The caller still owns the mesh until the instance is registered.
        errdefer {
            var proto = self.protos.pop().?;
            proto.shapes.deinit(self.allocator);
        }
        try self.protos.items[@intCast(pid)].shapes.append(self.allocator, sh);
        const destination = if (self.active_proto >= 0)
            &self.protos.items[@intCast(self.active_proto)].children
        else
            &self.instances;
        try destination.append(self.allocator, .{
            .proto_idx = pid,
            .render_from_obj = start,
            .anim_render_from_obj = AnimatedTransform.make(start, self.gs.xform_start_time, self.renderFromObj(1), self.gs.xform_end_time),
            .is_animated = true,
        });
    }
};

// ============================================================================
// 4. Phase 1 Parser Callbacks (Directives -> SceneBuilder)
// ============================================================================

fn getBuilder(user: ?*anyopaque) *SceneBuilder {
    return @ptrCast(@alignCast(user.?));
}

fn cbOption(user: ?*anyopaque, name: []const u8, value: []const u8, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0 or value.len == 0) return;
    const unq = stripQuotes(value);

    if (fs.asciiEqlIgnoreCase(name, "disablepixeljitter")) {
        b.disable_pixel_jitter = fs.asciiEqlIgnoreCase(unq, "true");
    } else if (fs.asciiEqlIgnoreCase(name, "disabletexturefiltering")) {
        b.disable_texture_filtering = fs.asciiEqlIgnoreCase(unq, "true");
    } else if (fs.asciiEqlIgnoreCase(name, "disableimagetextures")) {
        b.disable_image_textures = fs.asciiEqlIgnoreCase(unq, "true");
    } else if (fs.asciiEqlIgnoreCase(name, "disablewavelengthjitter")) {
        b.disable_wavelength_jitter = fs.asciiEqlIgnoreCase(unq, "true");
    } else if (fs.asciiEqlIgnoreCase(name, "displacementedgescale")) {
        if (lexer.parseFloat(unq)) |v| {
            if (v > 0.0) b.displacement_edge_scale = v;
        }
    } else if (fs.asciiEqlIgnoreCase(name, "rendercoordsys")) {
        if (fs.asciiEqlIgnoreCase(unq, "camera")) {
            b.render_cs = .camera;
        } else if (fs.asciiEqlIgnoreCase(unq, "cameraworld")) {
            b.render_cs = .camera_world;
        } else if (fs.asciiEqlIgnoreCase(unq, "world")) {
            b.render_cs = .world;
        } else {
            b.warn(loc, "unknown rendercoordsys \"{s}\"", .{unq});
        }
    } else if (fs.asciiEqlIgnoreCase(name, "seed")) {
        if (lexer.parseI32(unq)) |sv| {
            b.seed = sv;
            b.has_option_seed = true;
        }
    } else if (fs.asciiEqlIgnoreCase(name, "forcediffuse")) {
        b.force_diffuse = fs.asciiEqlIgnoreCase(unq, "true");
    } else if (fs.asciiEqlIgnoreCase(name, "wavefront")) {
        b.use_wavefront = fs.asciiEqlIgnoreCase(unq, "true");
    }
}

fn cbColorSpace(user: ?*anyopaque, name: []const u8, loc: FileLoc) void {
    const b = getBuilder(user);
    if (findColorSpaceStrict(name)) |cs| {
        b.gs.color_space = cs;
    } else {
        b.warn(loc, "unknown ColorSpace \"{s}\", keeping current", .{name});
    }
}

fn cbFilm(user: ?*anyopaque, film_type: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    b.film_loc = b.internLoc(loc);
    b.film_name = b.arenaDup(if (film_type.len > 0) film_type else "rgb") catch return;
    b.film_cs = b.gs.color_space;
    b.film_params = cloneMergedParamList(b.arenaAlloc(), null, params) catch return;
}

fn cbPixelFilter(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.filter_name = b.arenaDup(if (name.len > 0) name else "gaussian") catch return;
    b.filter_params = cloneMergedParamList(b.arenaAlloc(), null, params) catch return;
}

fn cbSampler(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    b.sampler_loc = b.internLoc(loc);
    b.sampler_name = b.arenaDup(if (name.len > 0) name else "zsobol") catch return;
    b.sampler_params = cloneMergedParamList(b.arenaAlloc(), null, params) catch return;
}

fn cbIntegrator(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    b.integrator_loc = b.internLoc(loc);
    b.integrator_name = b.arenaDup(name) catch return;
    b.integrator_params = cloneMergedParamList(b.arenaAlloc(), null, params) catch return;
}

fn cbAccelerator(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.accel_name = b.arenaDup(if (name.len > 0) name else "bvh") catch return;
    b.accel_params = cloneMergedParamList(b.arenaAlloc(), null, params) catch return;
}

fn cbCamera(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    const wfc = [2]Transform{ b.gs.ctm[0].invert(), b.gs.ctm[1].invert() };
    b.saveCoordSys("camera", wfc) catch |err| {
        b.setError(loc, "out of memory saving camera coordinate system ({s})", .{@errorName(err)});
        return;
    };

    b.camera_name = b.arenaDup(if (name.len > 0) name else "perspective") catch return;
    b.camera_cs = b.gs.color_space;
    b.cam_world_from_cam = wfc;
    b.cam_t0 = b.gs.xform_start_time;
    b.cam_t1 = b.gs.xform_end_time;
    b.cam_medium_name = b.gs.current_outside_med;
    b.cam_loc = b.internLoc(loc);
    b.camera_params = cloneMergedParamList(b.arenaAlloc(), null, params) catch return;
    // Camera captures the current frame. Later options affect only a new Camera.
    b.computeRenderXform();
}

fn cbWorldBegin(user: ?*anyopaque, loc: FileLoc) void {
    const b = getBuilder(user);
    b.in_world = true;
    b.gs.ctm = .{ Transform.identity(), Transform.identity() };
    b.gs.active_xform_bits = 3;
    b.saveCoordSys("world", b.gs.ctm) catch |err| {
        b.setError(loc, "out of memory saving world coordinate system ({s})", .{@errorName(err)});
    };
}

fn cbIdentity(user: ?*anyopaque, loc: FileLoc) void {
    _ = loc;
    getBuilder(user).gsApplyXform(Transform.identity(), true);
}

fn cbTranslate(user: ?*anyopaque, dx: Float, dy: Float, dz: Float, loc: FileLoc) void {
    _ = loc;
    getBuilder(user).gsApplyXform(Transform.translate(Vec3.init(dx, dy, dz)), false);
}

fn cbScale(user: ?*anyopaque, sx: Float, sy: Float, sz: Float, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    // Preserve singular inputs through further products; rounding a
    // rotated zero scale can otherwise give it a nonzero determinant.
    const t = if (!b.in_world and (sx == 0 or sy == 0 or sz == 0))
        std.mem.zeroes(Transform)
    else
        Transform.scale(sx, sy, sz);
    b.gsApplyXform(t, false);
}

fn cbRotate(user: ?*anyopaque, angle: Float, ax: Float, ay: Float, az: Float, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    const axis = Vec3.init(ax, ay, az);
    const t = if (!b.in_world and axis.lenSq() == 0) std.mem.zeroes(Transform) else Transform.rotate(angle, axis);
    b.gsApplyXform(t, false);
}

fn cbLookAt(
    user: ?*anyopaque,
    ex: Float,
    ey: Float,
    ez: Float,
    lx: Float,
    ly: Float,
    lz: Float,
    ux: Float,
    uy: Float,
    uz: Float,
    loc: FileLoc,
) void {
    _ = loc;
    const b = getBuilder(user);
    const eye = Vec3.init(ex, ey, ez);
    const target = Vec3.init(lx, ly, lz);
    const up = Vec3.init(ux, uy, uz);
    var t = Transform.lookAt(eye, target, up);
    // Normalization can round parallel vectors apart, and LookAt can
    // substitute identity when the viewing frame is singular.
    if (!b.in_world and (up.directionCross(target.sub(eye)).lenSq() == 0 or t.m_inv.inverse() == null))
        t = std.mem.zeroes(Transform);
    b.gsApplyXform(t, false);
}

fn cbTransform(user: ?*anyopaque, m16: *const [16]Float, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gsApplyXform(xfFromPbrtM16(m16, b.in_world), true);
}

fn cbConcatTransform(user: ?*anyopaque, m16: *const [16]Float, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gsApplyXform(xfFromPbrtM16(m16, b.in_world), false);
}

fn cbCoordinateSystem(user: ?*anyopaque, name: []const u8, loc: FileLoc) void {
    const b = getBuilder(user);
    b.saveCoordSys(name, b.gs.ctm) catch |err| {
        b.setError(loc, "out of memory saving coordinate system \"{s}\" ({s})", .{ name, @errorName(err) });
    };
}

fn cbCoordSysTransform(user: ?*anyopaque, name: []const u8, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0) return;
    if (b.coord_sys_map.get(name)) |idx| {
        b.gs.ctm = b.coord_sys_list.items[@intCast(idx)].ctm;
    } else {
        b.warn(loc, "couldn't find named coordinate system \"{s}\"", .{name});
    }
}

fn cbTransformTimes(user: ?*anyopaque, start: Float, end: Float, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gs.xform_start_time = start;
    b.gs.xform_end_time = end;
}

fn cbActiveTransform(user: ?*anyopaque, mode: ActiveTransform, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gs.active_xform_bits = switch (mode) {
        .start_time => 1,
        .end_time => 2,
        .all => 3,
    };
}

fn cbAttributeBegin(user: ?*anyopaque, loc: FileLoc) void {
    const b = getBuilder(user);
    b.pushState('a') catch |err| {
        b.setError(loc, "out of memory in AttributeBegin ({s})", .{@errorName(err)});
    };
}

fn cbAttributeEnd(user: ?*anyopaque, loc: FileLoc) void {
    getBuilder(user).popState('a', loc);
}

fn cbTransformBegin(user: ?*anyopaque, loc: FileLoc) void {
    const b = getBuilder(user);
    b.pushState('t') catch |err| {
        b.setError(loc, "out of memory in TransformBegin ({s})", .{@errorName(err)});
    };
}

fn cbTransformEnd(user: ?*anyopaque, loc: FileLoc) void {
    getBuilder(user).popState('t', loc);
}

fn cbReverseOrientation(user: ?*anyopaque, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gs.reverse_orientation = !b.gs.reverse_orientation;
}

fn cbAttribute(user: ?*anyopaque, target_name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    if (target_name.len == 0) return;
    const dst: *ParamList = if (std.mem.eql(u8, target_name, "shape"))
        &b.gs.attr_shape
    else if (std.mem.eql(u8, target_name, "light"))
        &b.gs.attr_light
    else if (std.mem.eql(u8, target_name, "material"))
        &b.gs.attr_material
    else if (std.mem.eql(u8, target_name, "medium"))
        &b.gs.attr_medium
    else if (std.mem.eql(u8, target_name, "texture"))
        &b.gs.attr_texture
    else {
        b.warn(loc, "unknown Attribute target \"{s}\"", .{target_name});
        return;
    };
    appendAttrParams(b.arenaAlloc(), dst, params) catch |err| {
        b.setError(loc, "out of memory appending Attribute parameters ({s})", .{@errorName(err)});
    };
}

fn cbTexture(
    user: ?*anyopaque,
    name: []const u8,
    tex_type: []const u8,
    texname: []const u8,
    params: *const ParamList,
    loc: FileLoc,
) void {
    const b = getBuilder(user);
    if (name.len == 0 or tex_type.len == 0 or texname.len == 0) return;
    if (b.gsIsAnimated()) {
        b.warn(loc, "animated transformation for texture \"{s}\" is ignored", .{name});
    }
    var is_spec = false;
    if (std.mem.eql(u8, tex_type, "spectrum") or std.mem.eql(u8, tex_type, "color")) {
        is_spec = true;
    } else if (!std.mem.eql(u8, tex_type, "float")) {
        b.warn(loc, "unknown texture type \"{s}\"", .{tex_type});
        return;
    }

    const merged = cloneMergedParamList(b.arenaAlloc(), &b.gs.attr_texture, params) catch return;

    var mm_id: i32 = -1;
    var ptex_id: i32 = -1;
    if (std.mem.eql(u8, texname, "imagemap")) {
        const fn_str = merged.getOneString("filename", "");
        if (fn_str.len > 0) {
            const enc_spec = parseEncodingStr(merged.getOneString("encoding", ""));
            const fm = parseTexFilterMode(merged.getOneString("filter", "bilinear"), b.disable_texture_filtering);
            const wm = parseTexWrapMode(merged.getOneString("wrap", "repeat"));
            const max_aniso = merged.getOneFloat("maxanisotropy", 8.0);
            mm_id = b.cacheRegMipmap(fn_str, loc, enc_spec.enc, enc_spec.gamma, fm, wm, max_aniso, false) catch |err|
                return b.assetRegistrationError(loc, fn_str, err);
        }
    } else if (std.mem.eql(u8, texname, "ptex")) {
        const fn_str = merged.getOneString("filename", "");
        if (fn_str.len > 0) ptex_id = b.cacheRegPtex(fn_str, loc) catch |err|
            return b.assetRegistrationError(loc, fn_str, err);
    }

    const name_dup = b.arenaDup(name) catch return;
    const tn_dup = b.arenaDup(texname) catch return;
    b.texs.append(b.allocator, .{
        .name = name_dup,
        .is_spectrum = is_spec,
        .texname = tn_dup,
        .params = merged,
        .render_from_tex = b.renderFromObj(0),
        .cs = b.gs.color_space,
        .loc = b.internLoc(loc),
        .mm_cache_id = mm_id,
        .ptex_cache_id = ptex_id,
    }) catch |err| {
        b.setError(loc, "out of memory registering texture \"{s}\" ({s})", .{ name, @errorName(err) });
    };
}

fn cbMaterial(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    const idx = b.addPendingMaterial(null, name, params, loc) catch |err| {
        b.setError(loc, "out of memory registering material \"{s}\" ({s})", .{ name, @errorName(err) });
        return;
    };
    b.gs.current_mat_idx = idx;
    b.gs.current_mat_name = null;
}

fn cbMakeNamedMaterial(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0) return;
    _ = b.addPendingMaterial(name, "", params, loc) catch |err| {
        b.setError(loc, "out of memory registering material \"{s}\" ({s})", .{ name, @errorName(err) });
    };
}

fn cbNamedMaterial(user: ?*anyopaque, name: []const u8, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gs.current_mat_name = if (name.len > 0) (b.arenaDup(name) catch null) else null;
    b.gs.current_mat_idx = -1;
}

fn cbMakeNamedMedium(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0) return;
    if (b.gsIsAnimated()) {
        b.warn(loc, "animated transformation for medium \"{s}\" is ignored", .{name});
    }

    const merged = cloneMergedParamList(b.arenaAlloc(), &b.gs.attr_medium, params) catch return;
    const med_type = merged.getOneString("type", "");
    var dens_id: i32 = -1;
    var temp_id: i32 = -1;
    if (std.mem.eql(u8, med_type, "nanovdb")) {
        const fn_str = merged.getOneString("filename", "");
        const gname = merged.getOneString("gridname", "density");
        const tname = merged.getOneString("temperaturename", "temperature");
        if (fn_str.len > 0) {
            dens_id = b.cacheRegNvdb(fn_str, gname, loc) catch |err|
                return b.assetRegistrationError(loc, fn_str, err);
            temp_id = b.cacheRegNvdb(fn_str, tname, loc) catch |err|
                return b.assetRegistrationError(loc, fn_str, err);
        }
    }

    // Freeze current render_from_medium at MakeNamedMedium (matching pbrt-v4)
    const rfm = b.renderFromObj(0);
    const name_dup = b.arenaDup(name) catch return;
    const type_dup = b.arenaDup(med_type) catch return;
    b.meds.append(b.allocator, .{
        .name = name_dup,
        .type_name = type_dup,
        .params = merged,
        .render_from_med = rfm,
        .cs = b.gs.color_space,
        .loc = b.internLoc(loc),
        .nvdb_dens_id = dens_id,
        .nvdb_temp_id = temp_id,
    }) catch |err| {
        b.setError(loc, "out of memory registering medium \"{s}\" ({s})", .{ name, @errorName(err) });
    };
}

fn cbMediumInterface(user: ?*anyopaque, inside: []const u8, outside: []const u8, loc: FileLoc) void {
    _ = loc;
    const b = getBuilder(user);
    b.gs.current_inside_med = if (inside.len > 0) (b.arenaDup(inside) catch null) else null;
    b.gs.current_outside_med = if (outside.len > 0) (b.arenaDup(outside) catch null) else null;
}

fn cbLightSource(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0) return;
    if (b.gsIsAnimated()) {
        b.warn(loc, "animated transformation for light \"{s}\" is ignored", .{name});
    }
    const merged = cloneMergedParamList(b.arenaAlloc(), &b.gs.attr_light, params) catch return;

    var raw_img_id: i32 = -1;
    const fn_str = merged.getOneString("filename", "");
    if (fn_str.len > 0) {
        raw_img_id = b.cacheRegRawImg(fn_str, loc, .auto, 1.0, true) catch |err|
            return b.assetRegistrationError(loc, fn_str, err);
    }

    const name_dup = b.arenaDup(name) catch return;
    b.lights.append(b.allocator, .{
        .name = name_dup,
        .params = merged,
        .render_from_light = b.renderFromObj(0),
        .cs = b.gs.color_space,
        .outside_med = b.gs.current_outside_med,
        .loc = b.internLoc(loc),
        .raw_img_id = raw_img_id,
    }) catch |err| {
        b.setError(loc, "out of memory registering light \"{s}\" ({s})", .{ name, @errorName(err) });
    };
}

fn cbAreaLightSource(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0 or std.mem.eql(u8, name, "none")) {
        b.gs.area_light_name = null;
        b.gs.area_light_params = .{};
        return;
    }
    b.gs.area_light_name = b.arenaDup(name) catch return;
    b.gs.area_light_cs = b.gs.color_space;
    b.gs.area_light_loc = b.internLoc(loc);
    b.gs.area_light_params = cloneMergedParamList(b.arenaAlloc(), &b.gs.attr_light, params) catch return;
}

fn cbShape(user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0) return;

    var merged_storage: ParamList = .{};
    const pl: *const ParamList = if (b.gs.attr_shape.params.len > 0) blk: {
        merged_storage = cloneMergedParamList(b.arenaAlloc(), &b.gs.attr_shape, params) catch return;
        break :blk &merged_storage;
    } else params;

    const animated = b.gsIsAnimated();
    // v4 stores the prototype in render space, like a top-level shape.
    const world_xf = b.renderFromObj(0);
    const xf = if (animated) Transform.identity() else world_xf;
    const rev = b.gs.reverse_orientation;

    var area_idx: i32 = -1;
    if (b.gs.area_light_name) |al_name| {
        if (al_name.len > 0) {
            if (b.active_proto >= 0) {
                b.warn(loc, "area lights inside ObjectBegin are ignored (matching pbrt-v4)", .{});
            } else if (animated) {
                b.warn(loc, "area lights on animated shapes are ignored", .{});
            } else {
                const afn = b.gs.area_light_params.getOneString("filename", "");
                const raw_id: i32 = if (afn.len > 0)
                    b.cacheRegRawImg(afn, b.gs.area_light_loc, .auto, 1.0, true) catch |err|
                        return b.assetRegistrationError(loc, afn, err)
                else
                    -1;
                area_idx = @intCast(b.area_lights.items.len);
                b.area_lights.append(b.allocator, .{
                    .name = al_name,
                    .params = b.gs.area_light_params,
                    .cs = b.gs.area_light_cs,
                    .loc = b.gs.area_light_loc,
                    .raw_img_id = raw_id,
                }) catch |err| {
                    b.setError(loc, "out of memory registering area light ({s})", .{@errorName(err)});
                    return;
                };
            }
        }
    }

    var alpha_tex_name: ?[]const u8 = null;
    var has_const_alpha = false;
    var const_alpha: Float = 1.0;
    if (pl.getTexture("alpha")) |atex| {
        if (atex.len > 0) alpha_tex_name = b.arenaDup(atex) catch null;
    } else if (pl.findTyped("alpha", .float)) |ap| {
        const flts = ap.floats();
        if (flts.len >= 1) {
            ap.used = true;
            if (flts[0] < 1.0) {
                has_const_alpha = true;
                const_alpha = flts[0];
            }
        }
    }

    var payload: ?PendingShapePayload = null;
    if (std.mem.eql(u8, name, "plymesh")) {
        const fn_str = pl.getOneString("filename", "");
        if (fn_str.len == 0) {
            b.setError(loc, "plymesh requires a non-empty \"filename\".", .{});
            return;
        }
        const pid = b.cacheRegPly(fn_str, loc) catch |err| {
            b.setError(loc, "Could not register PLY file \"{s}\" ({s}).", .{ fn_str, @errorName(err) });
            return;
        };
        var disp_name: ?[]const u8 = null;
        var edge_len: Float = 1.0;
        if (pl.getTexture("displacement")) |dtex| {
            if (dtex.len > 0) {
                disp_name = b.arenaDup(dtex) catch null;
                edge_len = pl.getOneFloat("edgelength", 1.0) * b.displacement_edge_scale;
            }
        }
        payload = .{ .plymesh = .{
            .ply_cache_id = pid,
            .disp_tex_name = disp_name,
            .edge_length = edge_len,
        } };
    } else if (std.mem.eql(u8, name, "trianglemesh")) {
        const mesh = (b.buildInlineTrimesh(loc, name, pl, &xf, rev) catch |err| {
            b.setError(loc, "out of memory building {s} ({s})", .{ name, @errorName(err) });
            return;
        }) orelse return;
        payload = .{ .trimesh = mesh };
    } else if (std.mem.eql(u8, name, "bilinearmesh") or std.mem.eql(u8, name, "bilinearpatch")) {
        const mesh = (b.buildInlineBlpmesh(loc, name, pl, &xf, rev) catch |err| {
            b.setError(loc, "out of memory building {s} ({s})", .{ name, @errorName(err) });
            return;
        }) orelse return;
        var emiss_id: i32 = -1;
        const efn = pl.getOneString("emissionfilename", "");
        if (efn.len > 0 and mesh.uv == null) {
            emiss_id = b.cacheRegRawImg(efn, loc, .auto, 1.0, true) catch -1;
            if (emiss_id < 0) {
                b.setError(loc, "Could not register emissionfilename \"{s}\".", .{efn});
            } else {
                const img = &b.raw_imgs.items[@intCast(emiss_id)];
                if (img.emission_loc == null) img.emission_loc = b.internLoc(loc);
            }
        }
        payload = .{ .blpmesh = .{ .mesh = mesh, .emiss_raw_img_id = emiss_id } };
    } else if (std.mem.eql(u8, name, "loopsubdiv")) {
        const levels = pl.getOneInt("levels", pl.getOneInt("nlevels", 3));
        const indices = pl.getInts("indices") orelse return;
        const pts = pl.getPoint3s("P") orelse return;
        if (indices.len == 0 or pts.len == 0) return;
        const mesh = b.allocator.create(shapes.TriangleMesh) catch |err| {
            b.setError(loc, "out of memory building {s} ({s})", .{ name, @errorName(err) });
            return;
        };
        mesh.* = shapes.loopSubdivide(b.allocator, &xf, rev, levels, indices, pts) catch |err| {
            b.allocator.destroy(mesh);
            if (err == error.OutOfMemory)
                b.setError(loc, "out of memory building {s} ({s})", .{ name, @errorName(err) });
            return;
        };
        payload = .{ .trimesh = mesh };
    } else if (std.mem.eql(u8, name, "sphere")) {
        const radius = pl.getOneFloat("radius", 1.0);
        const zmin = pl.getOneFloat("zmin", -radius);
        const zmax = pl.getOneFloat("zmax", radius);
        const phimax = pl.getOneFloat("phimax", 360.0);
        payload = .{ .sphere = shapes.Sphere.init(xf, rev, radius, zmin, zmax, phimax) };
    } else if (std.mem.eql(u8, name, "cylinder")) {
        const radius = pl.getOneFloat("radius", 1.0);
        const zmin = pl.getOneFloat("zmin", -1.0);
        const zmax = pl.getOneFloat("zmax", 1.0);
        const phimax = pl.getOneFloat("phimax", 360.0);
        payload = .{ .cylinder = shapes.Cylinder.init(xf, rev, radius, zmin, zmax, phimax) };
    } else if (std.mem.eql(u8, name, "disk")) {
        const height = pl.getOneFloat("height", 0.0);
        const radius = pl.getOneFloat("radius", 1.0);
        const inner = pl.getOneFloat("innerradius", 0.0);
        const phimax = pl.getOneFloat("phimax", 360.0);
        payload = .{ .disk = shapes.Disk.init(xf, rev, height, radius, inner, phimax) };
    } else if (std.mem.eql(u8, name, "curve")) {
        const batch = (b.buildInlineCurvesInto(pl, &xf, rev) catch |err| {
            b.setError(loc, "out of memory building {s} ({s})", .{ name, @errorName(err) });
            return;
        }) orelse return;
        if (batch.count == 0) return;
        payload = .{ .curve = .{ .offset = batch.offset, .count = batch.count } };
    } else {
        b.warn(loc, "unknown Shape type \"{s}\"", .{name});
        return;
    }

    if (payload) |pay| {
        const sh = PendingShape{
            .payload = pay,
            .reverse_orientation = rev,
            .has_const_alpha = has_const_alpha,
            .mat_pending_idx = b.gs.current_mat_idx,
            .named_mat = b.gs.current_mat_name,
            .area_light_idx = area_idx,
            .inside_med = b.gs.current_inside_med,
            .outside_med = b.gs.current_outside_med,
            .alpha_tex_name = alpha_tex_name,
            .const_alpha = const_alpha,
            .loc = b.internLoc(loc),
            .render_from_obj = xf,
        };
        if (animated) {
            b.pushAnimatedShape(sh, world_xf) catch |err| {
                releasePendingMesh(b.allocator, &sh.payload);
                b.setError(loc, "out of memory pushing shape instance ({s})", .{@errorName(err)});
            };
        } else {
            b.pushPendingShape(sh) catch |err| {
                releasePendingMesh(b.allocator, &sh.payload);
                b.setError(loc, "out of memory pushing shape ({s})", .{@errorName(err)});
            };
        }
    }
}

fn cbObjectBegin(user: ?*anyopaque, name: []const u8, loc: FileLoc) void {
    const b = getBuilder(user);
    b.pushState('o') catch |err| {
        b.setError(loc, "out of memory in ObjectBegin ({s})", .{@errorName(err)});
        return;
    };
    if (b.active_proto >= 0) {
        b.warn(loc, "nested ObjectBegin \"{s}\" ignored", .{name});
        return;
    }
    if (name.len == 0) return;
    const dup_name = b.arenaDup(name) catch return;
    const pid: i32 = @intCast(b.protos.items.len);
    b.protos.append(b.allocator, .{ .name = dup_name }) catch return;
    b.proto_map.put(b.allocator, dup_name, pid) catch |err| {
        b.setError(loc, "out of memory registering object \"{s}\" ({s})", .{ name, @errorName(err) });
        return;
    };
    b.active_proto = pid;
}

fn cbObjectEnd(user: ?*anyopaque, loc: FileLoc) void {
    const b = getBuilder(user);
    b.active_proto = -1;
    b.popState('o', loc);
}

fn cbObjectInstance(user: ?*anyopaque, name: []const u8, loc: FileLoc) void {
    const b = getBuilder(user);
    if (name.len == 0) return;
    if (b.active_proto >= 0) {
        b.setError(loc, "ObjectInstance can't be called inside instance definition", .{});
        return;
    }
    const pid = b.proto_map.get(name) orelse {
        b.warn(loc, "ObjectInstance \"{s}\" not defined", .{name});
        return;
    };
    // Undo the prototype's change of basis on the right at both endpoints.
    const start = sceneCompose(b.renderFromObj(0), b.world_from_render);
    const axf = if (b.gsIsAnimated())
        AnimatedTransform.make(start, b.gs.xform_start_time, sceneCompose(b.renderFromObj(1), b.world_from_render), b.gs.xform_end_time)
    else
        AnimatedTransform{};
    b.instances.append(b.allocator, .{
        .proto_idx = pid,
        .render_from_obj = start,
        .anim_render_from_obj = axf,
        .is_animated = axf.is_animated,
    }) catch |err| {
        b.setError(loc, "out of memory appending ObjectInstance \"{s}\" ({s})", .{ name, @errorName(err) });
    };
}

fn cbImportScope(user: ?*anyopaque, enter: bool, loc: FileLoc) void {
    const b = getBuilder(user);
    if (enter) {
        b.pushState('i') catch |err| {
            b.setError(loc, "out of memory in Import ({s})", .{@errorName(err)});
        };
        return;
    }
    while (b.stack.pop()) |saved| {
        if (saved.kind == 'i') {
            b.gs = saved.state;
            b.active_proto = saved.active_proto;
            return;
        }
    }
}

fn setupParserTarget(b: *SceneBuilder) ParserTarget {
    return .{
        .user = b,
        .on_option = cbOption,
        .on_color_space = cbColorSpace,
        .on_film = cbFilm,
        .on_camera = cbCamera,
        .on_sampler = cbSampler,
        .on_integrator = cbIntegrator,
        .on_pixel_filter = cbPixelFilter,
        .on_accelerator = cbAccelerator,
        .on_world_begin = cbWorldBegin,
        .on_identity = cbIdentity,
        .on_translate = cbTranslate,
        .on_scale = cbScale,
        .on_rotate = cbRotate,
        .on_look_at = cbLookAt,
        .on_coordinate_system = cbCoordinateSystem,
        .on_coord_sys_transform = cbCoordSysTransform,
        .on_transform = cbTransform,
        .on_concat_transform = cbConcatTransform,
        .on_transform_times = cbTransformTimes,
        .on_active_transform = cbActiveTransform,
        .on_attribute_begin = cbAttributeBegin,
        .on_attribute_end = cbAttributeEnd,
        .on_transform_begin = cbTransformBegin,
        .on_transform_end = cbTransformEnd,
        .on_attribute = cbAttribute,
        .on_reverse_orientation = cbReverseOrientation,
        .on_texture = cbTexture,
        .on_material = cbMaterial,
        .on_make_named_material = cbMakeNamedMaterial,
        .on_named_material = cbNamedMaterial,
        .on_make_named_medium = cbMakeNamedMedium,
        .on_medium_interface = cbMediumInterface,
        .on_light_source = cbLightSource,
        .on_area_light_source = cbAreaLightSource,
        .on_shape = cbShape,
        .on_object_begin = cbObjectBegin,
        .on_object_end = cbObjectEnd,
        .on_object_instance = cbObjectInstance,
        .on_import_scope = cbImportScope,
    };
}

// ============================================================================
// 5. Phase 2: Parallel Deduplicated Asset Loading
// ============================================================================

const StreamImgMipCtx = struct {
    allocator: std.mem.Allocator,
    raw_imgs: []RawImgEntry,
    mm_cache: []MipmapCacheEntry,
    mm_head: []const i32,
    mm_list: []const i32,
    order: ?[]const i32,
    quiet: bool,
    disable_image_textures: bool,
};

fn streamImgMipOne(idx: usize, c: *const StreamImgMipCtx) void {
    const ent = &c.raw_imgs[idx];
    const img_res = codec.readImageCompact(c.allocator, ent.path, ent.enc, ent.gamma);
    ent.img = img_res catch {
        ent.loaded = false;
        if (!c.quiet and ent.emission_loc == null) {
            var buf: [512]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "warning: failed to load image \"{s}\"\n", .{ent.path}) catch return;
            fs.writeStderr(msg);
        }
        return;
    };
    ent.loaded = true;

    const m0: usize = @intCast(c.mm_head[idx]);
    const m1: usize = @intCast(c.mm_head[idx + 1]);
    for (m0..m1) |k| {
        const me = &c.mm_cache[@intCast(c.mm_list[k])];
        var opt = tex.MIPMapOptions.default();
        opt.filter_mode = me.filter;
        opt.wrap_x = me.wrap;
        opt.wrap_y = me.wrap;
        opt.max_anisotropy = me.max_aniso;
        opt.normal_map = me.normal_map;
        opt.encoding = ent.enc;
        opt.gamma = ent.gamma;
        // CRITICAL: keep scale=1, invert=false on shared MIPMap; per-tex scale/invert runs in eval!
        opt.scale = 1.0;
        opt.invert = false;
        opt.disable_image_textures = c.disable_image_textures;

        const mm_res = if (!ent.keep_for_light and k + 1 == m1)
            tex.MIPMap.initFromImageConsume(c.allocator, &ent.img, opt)
        else
            tex.MIPMap.initFromImage(c.allocator, &ent.img, opt);

        if (mm_res) |mm| {
            me.mm = mm;
            me.ok = true;
        } else |_| {
            me.ok = false;
        }
    }

    // Immediately free decoded Image once all dependent MIPMaps are built (slashes peak RSS!)
    if (!ent.keep_for_light) {
        ent.img.deinit(c.allocator);
        ent.loaded = false;
    }
}

fn streamImgMipWorker(c: *const StreamImgMipCtx, start: usize, end: usize) void {
    for (start..end) |pos| {
        const rid: usize = if (c.order) |ord| @intCast(ord[pos]) else pos;
        streamImgMipOne(rid, c);
    }
}

fn loadAllAssetsParallel(b: *SceneBuilder, s: *Scene) !void {
    const alloc = b.allocator;

    // 1 & 2. Stream-load raw images and build compact MIPMaps immediately
    if (b.raw_imgs.items.len > 0) {
        const n_raw = b.raw_imgs.items.len;
        const n_mm = b.mm_cache.items.len;
        const mm_head = try alloc.alloc(i32, n_raw + 1);
        defer alloc.free(mm_head);
        @memset(mm_head, 0);

        const mm_list: []i32 = if (n_mm > 0) try alloc.alloc(i32, n_mm) else &.{};
        defer if (mm_list.len > 0) alloc.free(mm_list);

        for (b.mm_cache.items) |*me| {
            if (me.raw_img_id >= 0 and @as(usize, @intCast(me.raw_img_id)) < n_raw) {
                mm_head[@as(usize, @intCast(me.raw_img_id)) + 1] += 1;
            }
        }
        for (0..n_raw) |idx| mm_head[idx + 1] += mm_head[idx];

        if (n_mm > 0) {
            const cursor = try alloc.dupe(i32, mm_head[0..n_raw]);
            defer alloc.free(cursor);
            for (b.mm_cache.items, 0..) |*me, idx| {
                if (me.raw_img_id >= 0 and @as(usize, @intCast(me.raw_img_id)) < n_raw) {
                    const rid: usize = @intCast(me.raw_img_id);
                    mm_list[@intCast(cursor[rid])] = @intCast(idx);
                    cursor[rid] += 1;
                }
            }
        }

        var sctx = StreamImgMipCtx{
            .allocator = alloc,
            .raw_imgs = b.raw_imgs.items,
            .mm_cache = b.mm_cache.items,
            .mm_head = mm_head,
            .mm_list = mm_list,
            .order = null,
            .quiet = b.opts.quiet,
            .disable_image_textures = b.disable_image_textures,
        };
        const nthreads = thread.getNumThreads();
        if (n_raw == 1 or nthreads <= 1) {
            for (0..n_raw) |idx| streamImgMipOne(idx, &sctx);
        } else if (n_raw < nthreads) {
            // Few images: decode EXRs directly first (full inner parallelism), then rest in parallel
            var rem = try alloc.alloc(i32, n_raw);
            defer alloc.free(rem);
            var n_rem: usize = 0;
            for (0..n_raw) |idx| {
                if (b.raw_imgs.items[idx].is_exr) {
                    streamImgMipOne(idx, &sctx);
                } else {
                    rem[n_rem] = @intCast(idx);
                    n_rem += 1;
                }
            }
            if (n_rem > 0) {
                sctx.order = rem[0..n_rem];
                thread.parallelFor(n_rem, 1, &sctx, streamImgMipWorker);
            }
        } else {
            // Many images: schedule EXRs first on bounded pool to prevent tail stragglers
            const order = try alloc.alloc(i32, n_raw);
            defer alloc.free(order);
            var k: usize = 0;
            for (0..n_raw) |idx| {
                if (b.raw_imgs.items[idx].is_exr) {
                    order[k] = @intCast(idx);
                    k += 1;
                }
            }
            for (0..n_raw) |idx| {
                if (!b.raw_imgs.items[idx].is_exr) {
                    order[k] = @intCast(idx);
                    k += 1;
                }
            }
            sctx.order = order;
            thread.parallelFor(n_raw, 1, &sctx, streamImgMipWorker);
        }

        for (b.mm_cache.items) |*me| {
            if (me.ok) {
                me.store_mm_id = try s.textures.addMipmap(alloc, me.mm);
                me.mm = .{};
            }
        }
    }

    // 3. Ptex textures
    if (b.ptex_cache.items.len > 0) {
        const PtexCtx = struct {
            alloc: std.mem.Allocator,
            entries: []PtexCacheEntry,
            quiet: bool,
        };
        const pctx = PtexCtx{ .alloc = alloc, .entries = b.ptex_cache.items, .quiet = b.opts.quiet };
        thread.parallelFor(b.ptex_cache.items.len, 1, pctx, struct {
            fn work(c: PtexCtx, start: usize, end: usize) void {
                for (start..end) |idx| {
                    c.entries[idx].ptx = codec.PtexTexture.open(c.alloc, c.entries[idx].path) catch blk: {
                        if (!c.quiet) {
                            var buf: [512]u8 = undefined;
                            const msg = std.fmt.bufPrint(&buf, "warning: failed to open Ptex \"{s}\"\n", .{c.entries[idx].path}) catch break :blk null;
                            fs.writeStderr(msg);
                        }
                        break :blk null;
                    };
                }
            }
        }.work);

        for (b.ptex_cache.items) |*pe| {
            if (pe.ptx) |ptx| {
                pe.store_ptex_id = try s.textures.addPtex(alloc, ptx);
                pe.ptx = null;
            }
        }
    }

    // 4. NanoVDB grids
    if (b.nvdb_cache.items.len > 0) {
        const NvdbCtx = struct {
            alloc: std.mem.Allocator,
            entries: []NvdbCacheEntry,
        };
        const nctx = NvdbCtx{ .alloc = alloc, .entries = b.nvdb_cache.items };
        thread.parallelFor(b.nvdb_cache.items.len, 1, nctx, struct {
            fn work(c: NvdbCtx, start: usize, end: usize) void {
                for (start..end) |idx| {
                    const loaded = nanovdb.NanoVdbGrid.load(c.alloc, c.entries[idx].path, c.entries[idx].grid_name) catch continue;
                    const boxed = c.alloc.create(nanovdb.NanoVdbGrid) catch {
                        var mut_g = loaded;
                        mut_g.deinit(c.alloc);
                        continue;
                    };
                    boxed.* = loaded;
                    c.entries[idx].grid = boxed;
                }
            }
        }.work);

        var n_ok: usize = 0;
        for (b.nvdb_cache.items) |*ne| {
            if (ne.grid != null) n_ok += 1;
        }
        if (n_ok > 0) {
            const grids = try alloc.alloc(*nanovdb.NanoVdbGrid, n_ok);
            var pos: usize = 0;
            for (b.nvdb_cache.items) |*ne| {
                if (ne.grid) |g| {
                    grids[pos] = g;
                    pos += 1;
                    ne.transferred = true;
                }
            }
            s.owned_nvdb_grids = grids;
        }
    }

    // 5. Measured .bsdf files
    if (b.bsdf_cache.items.len > 0) {
        const BsdfCtx = struct {
            alloc: std.mem.Allocator,
            entries: []BsdfCacheEntry,
            quiet: bool,
        };
        const bctx = BsdfCtx{ .alloc = alloc, .entries = b.bsdf_cache.items, .quiet = b.opts.quiet };
        thread.parallelFor(b.bsdf_cache.items.len, 1, bctx, struct {
            fn work(c: BsdfCtx, start: usize, end: usize) void {
                for (start..end) |idx| {
                    c.entries[idx].data = bxdf_mod.MeasuredBxDFData.loadFile(c.alloc, c.entries[idx].path) catch blk: {
                        if (!c.quiet) {
                            var buf: [512]u8 = undefined;
                            const msg = std.fmt.bufPrint(&buf, "warning: failed to load measured BRDF \"{s}\"\n", .{c.entries[idx].path}) catch break :blk null;
                            fs.writeStderr(msg);
                        }
                        break :blk null;
                    };
                }
            }
        }.work);
    }

    // 6. PLY meshes
    if (b.ply_cache.items.len > 0) {
        const PlyCtx = struct {
            alloc: std.mem.Allocator,
            entries: []PlyCacheEntry,
        };
        const plctx = PlyCtx{ .alloc = alloc, .entries = b.ply_cache.items };
        thread.parallelFor(b.ply_cache.items.len, 1, plctx, struct {
            fn work(c: PlyCtx, start: usize, end: usize) void {
                for (c.entries[start..end]) |*pe| {
                    pe.mesh = ply.readFile(c.alloc, pe.path) catch |err| {
                        pe.load_error = err;
                        continue;
                    };
                    pe.loaded = true;
                }
            }
        }.work);
    }
}

// ============================================================================
// 6. Phase 2: Spectrum & Texture Extraction Helpers + All 13 Float & 13 Spec Textures
// ============================================================================

fn extractSpectrum(
    b: *const SceneBuilder,
    pl: *const ParamList,
    name: []const u8,
    stype: tex.RgbSpecType,
    cs_in: ?*const RGBColorSpace,
    loc: FileLoc,
) !?tex.PbrtSpectrum {
    const cs = cs_in orelse spec.getColorSpace(.srgb);
    const lookup = pl.findSpectrum(name);
    if (lookup == null or lookup.?.kind == .texture) {
        if (pl.findTyped(name, .float)) |fp| {
            const flts = fp.floats();
            if (flts.len >= 1) {
                fp.used = true;
                return tex.PbrtSpectrum.constant(flts[0]);
            }
        }
        return null;
    }

    const lk = lookup.?;
    const p = lk.param;
    switch (lk.kind) {
        .rgb => {
            const flts = p.floats();
            const rgb = Vec3.init(flts[0], flts[1], flts[2]);
            return switch (stype) {
                .albedo => tex.PbrtSpectrum.rgbAlbedo(rgb, cs.id),
                .illuminant => tex.PbrtSpectrum.rgbIlluminant(rgb, cs.id),
                .unbounded => tex.PbrtSpectrum.rgbUnbounded(rgb, cs.id),
            };
        },
        .blackbody => {
            const flts = p.floats();
            var sp = tex.PbrtSpectrum.blackbody(flts[0], true);
            if (flts.len >= 2) sp.scale = flts[1];
            return sp;
        },
        .inline_pairs => {
            return try tex.PbrtSpectrum.pwl(b.allocator, p.floats(), 1.0, true);
        },
        .named, .filename => {
            // A file name need not contain a slash or extension.
            const raw = p.strings()[0];
            if (spec_data.findNamedSpectrumId(raw)) |nid| {
                return tex.PbrtSpectrum.named(nid);
            }
            const resolved = try resolveAssetPath(b.allocator, b.root_dir, loc, raw);
            defer b.allocator.free(resolved);
            if (try parseSpdFile(b.allocator, resolved)) |pairs| {
                var value = tex.PbrtSpectrum.pwlBorrowed(pairs, 1.0);
                value.data.piecewise_linear.owned_buf = pairs;
                return value;
            }
            b.warn(loc, "failed to load spectrum file \"{s}\"", .{raw});
            return tex.PbrtSpectrum.constant(0.0);
        },
        else => return null,
    }
}

const ExtractedSpecParam = struct {
    param: media.SpecParam,
    extra_scale: Float = 1.0,
};

fn extractSpecParam(
    b: *const SceneBuilder,
    pl: *const ParamList,
    name: []const u8,
    stype: tex.RgbSpecType,
    cs_in: ?*const RGBColorSpace,
    loc: FileLoc,
) !?ExtractedSpecParam {
    const cs = cs_in orelse spec.getColorSpace(.srgb);
    const lookup = pl.findSpectrum(name);
    if (lookup == null or lookup.?.kind == .texture) {
        if (pl.findTyped(name, .float)) |fp| {
            const flts = fp.floats();
            if (flts.len >= 1) {
                fp.used = true;
                return .{ .param = media.SpecParam.constant(flts[0]), .extra_scale = 1.0 };
            }
        }
        return null;
    }

    const lk = lookup.?;
    const p = lk.param;
    switch (lk.kind) {
        .rgb => {
            const flts = p.floats();
            const rgb = Vec3.init(flts[0], flts[1], flts[2]);
            const sp = switch (stype) {
                .albedo => media.SpecParam.rgbAlbedo(cs, rgb),
                .illuminant => media.SpecParam.rgbIlluminant(cs, rgb),
                .unbounded => media.SpecParam.rgbUnbounded(cs, rgb),
            };
            return .{ .param = sp, .extra_scale = 1.0 };
        },
        .blackbody => {
            const flts = p.floats();
            return .{
                .param = media.SpecParam.blackbody(flts[0]),
                .extra_scale = if (flts.len >= 2) flts[1] else 1.0,
            };
        },
        .inline_pairs => {
            return .{ .param = try media.SpecParam.piecewiseOwned(b.allocator, p.floats()), .extra_scale = 1.0 };
        },
        .named, .filename => {
            // A file name need not contain a slash or extension.
            const raw = p.strings()[0];
            if (spec_data.findNamedSpectrumId(raw)) |nid| {
                return .{ .param = media.SpecParam.named(nid), .extra_scale = 1.0 };
            }
            const resolved = try resolveAssetPath(b.allocator, b.root_dir, loc, raw);
            defer b.allocator.free(resolved);
            if (try parseSpdFile(b.allocator, resolved)) |pairs| {
                var param = media.SpecParam.piecewiseBorrowed(pairs);
                param.owns_data = true;
                return .{ .param = param };
            }
            b.warn(loc, "failed to load spectrum file \"{s}\"", .{raw});
            return .{ .param = media.SpecParam.constant(0.0), .extra_scale = 1.0 };
        },
        else => return null,
    }
}

fn getFloatTexParam(
    b: *const SceneBuilder,
    ts: *tex.TextureStore,
    pl: *const ParamList,
    name: []const u8,
    def_val: Float,
    create_default: bool,
    loc: FileLoc,
) !i32 {
    if (pl.getTexture(name)) |tname| {
        if (tname.len > 0) {
            if (b.float_tex_map.get(tname)) |tid| return tid;
            b.warn(loc, "float texture \"{s}\" not found for param \"{s}\"", .{ tname, name });
            return if (create_default) try ts.addFloatConstant(b.allocator, def_val) else -1;
        }
    }
    if (pl.findTyped(name, .float)) |fp| {
        const flts = fp.floats();
        if (flts.len >= 1) {
            fp.used = true;
            return try ts.addFloatConstant(b.allocator, flts[0]);
        }
    }
    return if (create_default) try ts.addFloatConstant(b.allocator, def_val) else -1;
}

fn getSpecTexParam(
    b: *const SceneBuilder,
    ts: *tex.TextureStore,
    pl: *const ParamList,
    name: []const u8,
    stype: tex.RgbSpecType,
    cs: *const RGBColorSpace,
    def_val: Float,
    create_default: bool,
    loc: FileLoc,
) !i32 {
    if (pl.getTexture(name)) |tname| {
        if (tname.len > 0) {
            if (b.spec_tex_map.get(tname)) |slot| {
                return b.spec_tex_ids.items[@intCast(slot)].id[@backingInt(stype)];
            }
            b.warn(loc, "spectrum texture \"{s}\" not found for param \"{s}\"", .{ tname, name });
            return if (create_default)
                try ts.addSpecConstant(b.allocator, tex.PbrtSpectrum.constant(def_val))
            else
                -1;
        }
    }
    if (try extractSpectrum(b, pl, name, stype, cs, loc)) |sp_val| {
        var sp = sp_val;
        errdefer sp.deinit(b.allocator);
        return try ts.addSpecConstant(b.allocator, sp);
    }
    return if (create_default)
        try ts.addSpecConstant(b.allocator, tex.PbrtSpectrum.constant(def_val))
    else
        -1;
}

fn buildMap2D(pl: *const ParamList, render_from_tex: *const Transform) tex.TexMapping2D {
    const mapping = pl.getOneString("mapping", "uv");
    if (std.mem.eql(u8, mapping, "spherical")) {
        return tex.TexMapping2D.spherical(render_from_tex.invert());
    }
    if (std.mem.eql(u8, mapping, "cylindrical")) {
        return tex.TexMapping2D.cylindrical(render_from_tex.invert());
    }
    if (std.mem.eql(u8, mapping, "planar")) {
        const tfr = render_from_tex.invert();
        const v1 = pl.getOneVector3("v1", Vec3.init(1.0, 0.0, 0.0));
        const v2 = pl.getOneVector3("v2", Vec3.init(0.0, 1.0, 0.0));
        const du = pl.getOneFloat("udelta", 0.0);
        const dv = pl.getOneFloat("vdelta", 0.0);
        var plane = tex.TexMapping2D.planar(v1, v2, du, dv);
        plane.texture_from_render = tfr;
        return plane;
    }
    const su = pl.getOneFloat("uscale", 1.0);
    const sv = pl.getOneFloat("vscale", 1.0);
    const du = pl.getOneFloat("udelta", 0.0);
    const dv = pl.getOneFloat("vdelta", 0.0);
    return tex.TexMapping2D.uv(su, sv, du, dv);
}

fn buildMap3D(render_from_tex: *const Transform) tex.TexMapping3D {
    const id = Transform.identity();
    if (xfEqual(render_from_tex, &id)) return tex.TexMapping3D.identity();
    return tex.TexMapping3D.fromTransform(render_from_tex.invert());
}

fn buildOneFloatTex(b: *const SceneBuilder, ts: *tex.TextureStore, pt: *const PendingTex) !i32 {
    const alloc = b.allocator;
    const pl = &pt.params;
    const tn = pt.texname;

    if (std.mem.eql(u8, tn, "constant")) {
        return ts.addFloatConstant(alloc, pl.getOneFloat("value", 1.0));
    }
    if (std.mem.eql(u8, tn, "scale")) {
        const has_tex = pl.find("tex") != null;
        const has_scale = pl.find("scale") != null;
        const ta = try getFloatTexParam(b, ts, pl, if (has_tex) "tex" else "tex1", 1.0, true, pt.loc);
        const tb = try getFloatTexParam(b, ts, pl, if (has_scale) "scale" else "tex2", 1.0, true, pt.loc);
        return ts.addFloatScale(alloc, ta, tb);
    }
    if (std.mem.eql(u8, tn, "mix")) {
        const t1 = try getFloatTexParam(b, ts, pl, "tex1", 0.0, true, pt.loc);
        const t2 = try getFloatTexParam(b, ts, pl, "tex2", 1.0, true, pt.loc);
        const amt = try getFloatTexParam(b, ts, pl, "amount", 0.5, true, pt.loc);
        return ts.addFloatMix(alloc, t1, t2, amt);
    }
    if (std.mem.eql(u8, tn, "directionmix")) {
        const t1 = try getFloatTexParam(b, ts, pl, "tex1", 0.0, true, pt.loc);
        const t2 = try getFloatTexParam(b, ts, pl, "tex2", 1.0, true, pt.loc);
        var dir = pl.getOneVector3("dir", Vec3.init(0.0, 1.0, 0.0));
        dir = pt.render_from_tex.applyVec(dir);
        return ts.addFloatDirectionMix(alloc, t1, t2, dir);
    }
    if (std.mem.eql(u8, tn, "bilerp")) {
        const m2 = buildMap2D(pl, &pt.render_from_tex);
        const v00 = pl.getOneFloat("v00", 0.0);
        const v01 = pl.getOneFloat("v01", 1.0);
        const v10 = pl.getOneFloat("v10", 0.0);
        const v11 = pl.getOneFloat("v11", 1.0);
        return ts.addFloatBilerp(alloc, m2, v00, v01, v10, v11);
    }
    if (std.mem.eql(u8, tn, "checkerboard")) {
        const dim = pl.getOneInt("dimension", 2);
        const t1 = try getFloatTexParam(b, ts, pl, "tex1", 1.0, true, pt.loc);
        const t2 = try getFloatTexParam(b, ts, pl, "tex2", 0.0, true, pt.loc);
        if (dim == 3) {
            return ts.addFloatCheckerboard3D(alloc, buildMap3D(&pt.render_from_tex), t1, t2);
        }
        const aa_s = pl.getOneString("aamode", "closedform");
        const aa: tex.CheckerAA = if (std.mem.eql(u8, aa_s, "none")) .none else .closed_form;
        return ts.addFloatCheckerboard2D(alloc, buildMap2D(pl, &pt.render_from_tex), t1, t2, aa);
    }
    if (std.mem.eql(u8, tn, "dots")) {
        const in_t = try getFloatTexParam(b, ts, pl, "inside", 1.0, true, pt.loc);
        const out_t = try getFloatTexParam(b, ts, pl, "outside", 0.0, true, pt.loc);
        return ts.addFloatDots(alloc, buildMap2D(pl, &pt.render_from_tex), in_t, out_t);
    }
    if (std.mem.eql(u8, tn, "fbm")) {
        const oct = pl.getOneInt("octaves", 8);
        const omega = pl.getOneFloat("roughness", 0.5);
        return ts.addFloatFbm(alloc, buildMap3D(&pt.render_from_tex), oct, omega);
    }
    if (std.mem.eql(u8, tn, "wrinkled")) {
        const oct = pl.getOneInt("octaves", 8);
        const omega = pl.getOneFloat("roughness", 0.5);
        return ts.addFloatWrinkled(alloc, buildMap3D(&pt.render_from_tex), oct, omega);
    }
    if (std.mem.eql(u8, tn, "windy")) {
        return ts.addFloatWindy(alloc, buildMap3D(&pt.render_from_tex));
    }
    if (std.mem.eql(u8, tn, "marble")) {
        const oct = pl.getOneInt("octaves", 8);
        const omega = pl.getOneFloat("roughness", 0.5);
        const sc = pl.getOneFloat("scale", 1.0);
        const variation = pl.getOneFloat("variation", @as(f32, 0.2));
        return ts.addFloatMarble(alloc, buildMap3D(&pt.render_from_tex), oct, omega, sc, variation);
    }
    if (std.mem.eql(u8, tn, "imagemap")) {
        const m2 = buildMap2D(pl, &pt.render_from_tex);
        const sc = pl.getOneFloat("scale", 1.0);
        const inv = pl.getOneBool("invert", false);
        const ch = parseTexChannel(pl.getOneString("channel", ""));
        const mm_id: i32 = if (pt.mm_cache_id >= 0) b.mm_cache.items[@intCast(pt.mm_cache_id)].store_mm_id else -1;
        if (mm_id < 0) return ts.addFloatConstant(alloc, 0.0);
        return ts.addFloatImageMap(alloc, m2, mm_id, ch, sc, inv);
    }
    if (std.mem.eql(u8, tn, "ptex")) {
        const sc = pl.getOneFloat("scale", 1.0);
        const pid: i32 = if (pt.ptex_cache_id >= 0) b.ptex_cache.items[@intCast(pt.ptex_cache_id)].store_ptex_id else -1;
        if (pid < 0) return ts.addFloatConstant(alloc, 0.0);
        return ts.addFloatPtex(alloc, pid, sc);
    }
    b.warn(pt.loc, "unknown float texture \"{s}\"", .{tn});
    return ts.addFloatConstant(alloc, 0.0);
}

fn buildOneSpecTex(b: *const SceneBuilder, ts: *tex.TextureStore, pt: *const PendingTex, stype: tex.RgbSpecType) !i32 {
    const alloc = b.allocator;
    const pl = &pt.params;
    const tn = pt.texname;
    const cs = pt.cs;

    if (std.mem.eql(u8, tn, "constant")) {
        var sp = (try extractSpectrum(b, pl, "value", stype, cs, pt.loc)) orelse tex.PbrtSpectrum.constant(1.0);
        errdefer sp.deinit(alloc);
        return ts.addSpecConstant(alloc, sp);
    }
    if (std.mem.eql(u8, tn, "scale")) {
        const has_tex = pl.find("tex") != null;
        const has_scale = pl.find("scale") != null;
        const st = try getSpecTexParam(b, ts, pl, if (has_tex) "tex" else "tex1", stype, cs, 1.0, true, pt.loc);
        const ft = try getFloatTexParam(b, ts, pl, if (has_scale) "scale" else "tex2", 1.0, true, pt.loc);
        return ts.addSpecScale(alloc, ft, st);
    }
    if (std.mem.eql(u8, tn, "mix")) {
        const t1 = try getSpecTexParam(b, ts, pl, "tex1", stype, cs, 0.0, true, pt.loc);
        const t2 = try getSpecTexParam(b, ts, pl, "tex2", stype, cs, 1.0, true, pt.loc);
        const amt = try getFloatTexParam(b, ts, pl, "amount", 0.5, true, pt.loc);
        return ts.addSpecMix(alloc, t1, t2, amt);
    }
    if (std.mem.eql(u8, tn, "directionmix")) {
        const t1 = try getSpecTexParam(b, ts, pl, "tex1", stype, cs, 0.0, true, pt.loc);
        const t2 = try getSpecTexParam(b, ts, pl, "tex2", stype, cs, 1.0, true, pt.loc);
        var dir = pl.getOneVector3("dir", Vec3.init(0.0, 1.0, 0.0));
        dir = pt.render_from_tex.applyVec(dir);
        return ts.addSpecDirectionMix(alloc, t1, t2, dir);
    }
    if (std.mem.eql(u8, tn, "bilerp")) {
        const m2 = buildMap2D(pl, &pt.render_from_tex);
        const t00 = try getSpecTexParam(b, ts, pl, "v00", stype, cs, 0.0, true, pt.loc);
        const t01 = try getSpecTexParam(b, ts, pl, "v01", stype, cs, 1.0, true, pt.loc);
        const t10 = try getSpecTexParam(b, ts, pl, "v10", stype, cs, 0.0, true, pt.loc);
        const t11 = try getSpecTexParam(b, ts, pl, "v11", stype, cs, 1.0, true, pt.loc);
        return ts.addSpecBilerp(alloc, m2, t00, t01, t10, t11);
    }
    if (std.mem.eql(u8, tn, "checkerboard")) {
        const dim = pl.getOneInt("dimension", 2);
        const t1 = try getSpecTexParam(b, ts, pl, "tex1", stype, cs, 1.0, true, pt.loc);
        const t2 = try getSpecTexParam(b, ts, pl, "tex2", stype, cs, 0.0, true, pt.loc);
        if (dim == 3) {
            return ts.addSpecCheckerboard3D(alloc, buildMap3D(&pt.render_from_tex), t1, t2);
        }
        const aa_s = pl.getOneString("aamode", "closedform");
        const aa: tex.CheckerAA = if (std.mem.eql(u8, aa_s, "none")) .none else .closed_form;
        return ts.addSpecCheckerboard2D(alloc, buildMap2D(pl, &pt.render_from_tex), t1, t2, aa);
    }
    if (std.mem.eql(u8, tn, "dots")) {
        const in_t = try getSpecTexParam(b, ts, pl, "inside", stype, cs, 1.0, true, pt.loc);
        const out_t = try getSpecTexParam(b, ts, pl, "outside", stype, cs, 0.0, true, pt.loc);
        return ts.addSpecDots(alloc, buildMap2D(pl, &pt.render_from_tex), in_t, out_t);
    }
    if (std.mem.eql(u8, tn, "fbm")) {
        const oct = pl.getOneInt("octaves", 8);
        const omega = pl.getOneFloat("roughness", 0.5);
        return ts.addSpecFbm(alloc, buildMap3D(&pt.render_from_tex), oct, omega);
    }
    if (std.mem.eql(u8, tn, "wrinkled")) {
        const oct = pl.getOneInt("octaves", 8);
        const omega = pl.getOneFloat("roughness", 0.5);
        return ts.addSpecWrinkled(alloc, buildMap3D(&pt.render_from_tex), oct, omega);
    }
    if (std.mem.eql(u8, tn, "windy")) {
        return ts.addSpecWindy(alloc, buildMap3D(&pt.render_from_tex));
    }
    if (std.mem.eql(u8, tn, "marble")) {
        const oct = pl.getOneInt("octaves", 8);
        const omega = pl.getOneFloat("roughness", 0.5);
        const sc = pl.getOneFloat("scale", 1.0);
        const variation = pl.getOneFloat("variation", @as(f32, 0.2));
        return ts.addSpecMarble(alloc, buildMap3D(&pt.render_from_tex), oct, omega, sc, variation);
    }
    if (std.mem.eql(u8, tn, "imagemap")) {
        const m2 = buildMap2D(pl, &pt.render_from_tex);
        const sc = pl.getOneFloat("scale", 1.0);
        const inv = pl.getOneBool("invert", false);
        const mm_id: i32 = if (pt.mm_cache_id >= 0) b.mm_cache.items[@intCast(pt.mm_cache_id)].store_mm_id else -1;
        if (mm_id < 0) return ts.addSpecConstant(alloc, tex.PbrtSpectrum.constant(0.0));
        return ts.addSpecImageMap(alloc, m2, mm_id, stype, sc, inv);
    }
    if (std.mem.eql(u8, tn, "ptex")) {
        const sc = pl.getOneFloat("scale", 1.0);
        const pid: i32 = if (pt.ptex_cache_id >= 0) b.ptex_cache.items[@intCast(pt.ptex_cache_id)].store_ptex_id else -1;
        if (pid < 0) return ts.addSpecConstant(alloc, tex.PbrtSpectrum.constant(0.0));
        return ts.addSpecPtex(alloc, pid, stype, cs.id, sc);
    }
    b.warn(pt.loc, "unknown spectrum texture \"{s}\"", .{tn});
    return ts.addSpecConstant(alloc, tex.PbrtSpectrum.constant(0.0));
}

fn buildAllTextures(b: *SceneBuilder, s: *Scene) !void {
    for (b.texs.items) |*pt| {
        if (!pt.is_spectrum) {
            const tid = try buildOneFloatTex(b, &s.textures, pt);
            pt.float_id = tid;
            try b.float_tex_map.put(b.allocator, pt.name, tid);
        } else {
            var ids = NamedSpecTexIds{};
            ids.id[@backingInt(tex.RgbSpecType.albedo)] = try buildOneSpecTex(b, &s.textures, pt, .albedo);
            ids.id[@backingInt(tex.RgbSpecType.unbounded)] = try buildOneSpecTex(b, &s.textures, pt, .unbounded);
            ids.id[@backingInt(tex.RgbSpecType.illuminant)] = try buildOneSpecTex(b, &s.textures, pt, .illuminant);
            const slot: i32 = @intCast(b.spec_tex_ids.items.len);
            try b.spec_tex_ids.append(b.allocator, ids);
            try b.spec_tex_map.put(b.allocator, pt.name, slot);
        }
    }
}

// ============================================================================
// 7. Phase 2: Build All 13 Materials
// ============================================================================

fn getEtaSpec(
    b: *const SceneBuilder,
    pl: *const ParamList,
    name: []const u8,
    cs: *const RGBColorSpace,
    loc: FileLoc,
    def_val: Float,
) !tex.PbrtSpectrum {
    if (pl.findTyped(name, .float)) |fp| {
        const flts = fp.floats();
        if (flts.len >= 1) {
            fp.used = true;
            return tex.PbrtSpectrum.constant(flts[0]);
        }
    }
    if (try extractSpectrum(b, pl, name, .unbounded, cs, loc)) |sp| return sp;
    return tex.PbrtSpectrum.constant(def_val);
}

const UvRoughTex = struct { u: i32, v: i32 };

fn getUvRoughness(
    b: *const SceneBuilder,
    ts: *tex.TextureStore,
    pl: *const ParamList,
    uname: []const u8,
    vname: []const u8,
    rname: []const u8,
    loc: FileLoc,
) !UvRoughTex {
    var ur = try getFloatTexParam(b, ts, pl, uname, 0.0, false, loc);
    var vr = try getFloatTexParam(b, ts, pl, vname, 0.0, false, loc);
    if (ur < 0 or vr < 0) {
        const r = try getFloatTexParam(b, ts, pl, rname, 0.0, false, loc);
        if (ur < 0) ur = r;
        if (vr < 0) vr = r;
    }
    return .{ .u = ur, .v = vr };
}

fn buildAllMaterials(b: *SceneBuilder, s: *Scene) !void {
    const alloc = b.allocator;
    b.pending_mat_to_id = try alloc.alloc(i32, b.mats.items.len);
    @memset(b.pending_mat_to_id, 0);

    const ts = &s.textures;
    const ms = &s.materials;

    for (b.mats.items, 0..) |*pm, idx| {
        const pl = &pm.params;
        const cs = pm.cs;

        const kind = material.materialKindFromName(pm.type_name) orelse blk: {
            b.warn(pm.loc, "unknown material \"{s}\", defaulting to diffuse", .{pm.type_name});
            break :blk material.MaterialKind.diffuse;
        };

        var mat_id: i32 = -1;
        switch (kind) {
            .none => {
                mat_id = try ms.addInterface(alloc);
            },
            .diffuse => {
                const refl = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.5, false, pm.loc);
                mat_id = try ms.addDiffuse(alloc, refl);
            },
            .diffuse_transmission => {
                const refl = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.25, false, pm.loc);
                const trans = try getSpecTexParam(b, ts, pl, "transmittance", .albedo, cs, 0.25, false, pm.loc);
                const scale = pl.getOneFloat("scale", 1.0);
                mat_id = try ms.addDiffuseTransmission(alloc, refl, trans, scale);
            },
            .conductor => {
                var eta_t = try getSpecTexParam(b, ts, pl, "eta", .unbounded, cs, 0.0, false, pm.loc);
                var k_t = try getSpecTexParam(b, ts, pl, "k", .unbounded, cs, 0.0, false, pm.loc);
                const refl_t = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.5, false, pm.loc);
                if (refl_t >= 0) {
                    eta_t = -1;
                    k_t = -1;
                }
                const uv_r = try getUvRoughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm.loc);
                const remap = pl.getOneBool("remaproughness", true);
                mat_id = try ms.addConductor(alloc, eta_t, k_t, refl_t, uv_r.u, uv_r.v, remap);
            },
            .dielectric => {
                var eta = try getEtaSpec(b, pl, "eta", cs, pm.loc, 1.5);
                errdefer eta.deinit(alloc);
                const uv_r = try getUvRoughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm.loc);
                const remap = pl.getOneBool("remaproughness", true);
                mat_id = try ms.addDielectric(alloc, eta, uv_r.u, uv_r.v, remap);
            },
            .thin_dielectric => {
                var eta = try getEtaSpec(b, pl, "eta", cs, pm.loc, 1.5);
                errdefer eta.deinit(alloc);
                mat_id = try ms.addThinDielectric(alloc, eta);
            },
            .coated_diffuse => {
                const refl = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.5, false, pm.loc);
                const uv_r = try getUvRoughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm.loc);
                const remap = pl.getOneBool("remaproughness", true);
                var eta = try getEtaSpec(b, pl, "eta", cs, pm.loc, 1.5);
                errdefer eta.deinit(alloc);
                const thick = try getFloatTexParam(b, ts, pl, "thickness", 0.01, false, pm.loc);
                const albedo = try getSpecTexParam(b, ts, pl, "albedo", .albedo, cs, 0.0, false, pm.loc);
                const g = try getFloatTexParam(b, ts, pl, "g", 0.0, false, pm.loc);
                const mdepth = pl.getOneInt("maxdepth", 10);
                const nsamp = pl.getOneInt("nsamples", 1);
                const two = pl.getOneBool("twosided", true);
                mat_id = try ms.addCoatedDiffuse(alloc, refl, uv_r.u, uv_r.v, remap, eta, thick, albedo, g, mdepth, nsamp, two);
            },
            .coated_conductor => {
                const i_uv = try getUvRoughness(b, ts, pl, "interface.uroughness", "interface.vroughness", "interface.roughness", pm.loc);
                const c_uv = try getUvRoughness(b, ts, pl, "conductor.uroughness", "conductor.vroughness", "conductor.roughness", pm.loc);
                var ieta = try getEtaSpec(b, pl, "interface.eta", cs, pm.loc, 1.5);
                errdefer ieta.deinit(alloc);
                var ceta = try getSpecTexParam(b, ts, pl, "conductor.eta", .unbounded, cs, 0.0, false, pm.loc);
                var ck = try getSpecTexParam(b, ts, pl, "conductor.k", .unbounded, cs, 0.0, false, pm.loc);
                const refl = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.5, false, pm.loc);
                if (refl >= 0) {
                    ceta = -1;
                    ck = -1;
                }
                const remap = pl.getOneBool("remaproughness", true);
                const thick = try getFloatTexParam(b, ts, pl, "thickness", 0.01, false, pm.loc);
                const albedo = try getSpecTexParam(b, ts, pl, "albedo", .albedo, cs, 0.0, false, pm.loc);
                const g = try getFloatTexParam(b, ts, pl, "g", 0.0, false, pm.loc);
                const mdepth = pl.getOneInt("maxdepth", 10);
                const nsamp = pl.getOneInt("nsamples", 1);
                const two = pl.getOneBool("twosided", true);
                mat_id = try ms.addCoatedConductor(
                    alloc,
                    i_uv.u,
                    i_uv.v,
                    ieta,
                    c_uv.u,
                    c_uv.v,
                    ceta,
                    ck,
                    refl,
                    remap,
                    thick,
                    albedo,
                    g,
                    mdepth,
                    nsamp,
                    two,
                );
            },
            .hair => {
                const sa = try getSpecTexParam(b, ts, pl, "sigma_a", .unbounded, cs, 0.0, false, pm.loc);
                var co = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.0, false, pm.loc);
                if (co < 0) co = try getSpecTexParam(b, ts, pl, "color", .albedo, cs, 0.0, false, pm.loc);
                var eu = try getFloatTexParam(b, ts, pl, "eumelanin", 0.0, false, pm.loc);
                var ph = try getFloatTexParam(b, ts, pl, "pheomelanin", 0.0, false, pm.loc);
                if (sa >= 0) {
                    co = -1;
                    eu = -1;
                    ph = -1;
                } else if (co >= 0) {
                    eu = -1;
                    ph = -1;
                }
                const eta = try getFloatTexParam(b, ts, pl, "eta", bxdf_mod.hair_default_eta, false, pm.loc);
                const bm = try getFloatTexParam(b, ts, pl, "beta_m", bxdf_mod.hair_default_beta, false, pm.loc);
                const bn = try getFloatTexParam(b, ts, pl, "beta_n", bxdf_mod.hair_default_beta, false, pm.loc);
                const al = try getFloatTexParam(b, ts, pl, "alpha", 2.0, false, pm.loc);
                mat_id = try ms.addHair(alloc, sa, co, eu, ph, eta, bm, bn, al);
            },
            .measured => {
                var ptr: ?*const bxdf_mod.MeasuredBxDFData = null;
                if (pm.bsdf_cache_id >= 0) {
                    const be = &b.bsdf_cache.items[@intCast(pm.bsdf_cache_id)];
                    if (be.store_ptr) |p| {
                        ptr = p;
                    } else if (be.data) |d| {
                        const taken = try ms.takeMeasuredData(alloc, d);
                        be.data = null;
                        be.store_ptr = taken;
                        ptr = taken;
                    }
                }
                if (ptr != null) {
                    mat_id = try ms.addMeasured(alloc, ptr);
                } else {
                    mat_id = try ms.addDiffuse(alloc, -1);
                }
            },
            .subsurface => {
                const scale = pl.getOneFloat("scale", 1.0);
                const eta = pl.getOneFloat("eta", bssrdf_mod.default_eta);
                const g = pl.getOneFloat("g", 0.0);
                const uv_r = try getUvRoughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm.loc);
                const remap = pl.getOneBool("remaproughness", true);

                const preset = pl.getOneString("name", "");
                if (preset.len > 0) {
                    mat_id = try ms.addSubsurfacePreset(alloc, preset, scale, eta, uv_r.u, uv_r.v, remap);
                } else {
                    const sa = try getSpecTexParam(b, ts, pl, "sigma_a", .unbounded, cs, 0.0, false, pm.loc);
                    const ss = try getSpecTexParam(b, ts, pl, "sigma_s", .unbounded, cs, 0.0, false, pm.loc);
                    if (sa >= 0 and ss >= 0) {
                        mat_id = try ms.addSubsurfaceSigma(alloc, sa, ss, scale, g, eta, uv_r.u, uv_r.v, remap);
                    } else {
                        const refl = try getSpecTexParam(b, ts, pl, "reflectance", .albedo, cs, 0.5, false, pm.loc);
                        if (refl >= 0) {
                            const mfp = try getSpecTexParam(b, ts, pl, "mfp", .unbounded, cs, 1.0, false, pm.loc);
                            mat_id = try ms.addSubsurfaceDiffuse(alloc, refl, mfp, scale, g, eta, uv_r.u, uv_r.v, remap);
                        } else {
                            mat_id = try ms.addSubsurfaceSigma(alloc, -1, -1, scale, g, eta, uv_r.u, uv_r.v, remap);
                        }
                    }
                }
            },
            .mix => {
                var id0: i32 = 0;
                var id1: i32 = 0;
                const names = pl.getStrings("materials");
                if (names) |mnames| {
                    if (mnames.len >= 2) {
                        id0 = b.named_mat_map.get(mnames[0]) orelse blk: {
                            b.warn(pm.loc, "mix material \"{s}\" not found", .{mnames[0]});
                            break :blk 0;
                        };
                        id1 = b.named_mat_map.get(mnames[1]) orelse blk: {
                            b.warn(pm.loc, "mix material \"{s}\" not found", .{mnames[1]});
                            break :blk 0;
                        };
                    }
                }
                const amt = try getFloatTexParam(b, ts, pl, "amount", 0.5, false, pm.loc);
                mat_id = try ms.addMix(alloc, id0, id1, amt);
                if (names) |mnames| {
                    if (mnames.len >= 2) {
                        const mix = ms.getMut(mat_id).?;
                        mix.data.mix.keys = .{ vm.murmurHash64A(mnames[0], 0), vm.murmurHash64A(mnames[1], 0) };
                    }
                }
            },
        }

        if (mat_id >= 0 and kind != .none and kind != .mix) {
            const norm_mm: i32 = if (pm.normal_mm_cache_id >= 0)
                b.mm_cache.items[@intCast(pm.normal_mm_cache_id)].store_mm_id
            else
                -1;
            const bump_id = try getFloatTexParam(b, ts, pl, "bumpmap", 0.0, false, pm.loc);
            const disp_id = try getFloatTexParam(b, ts, pl, "displacement", 0.0, false, pm.loc);
            ms.setMaps(mat_id, norm_mm, bump_id, disp_id);
        }

        b.pending_mat_to_id[idx] = mat_id;
        if (pm.named_key) |nk| {
            if (nk.len > 0) {
                try b.named_mat_map.put(alloc, nk, mat_id);
            }
        }
    }
}

// ============================================================================
// 8. Phase 2: Build Participating Media
// ============================================================================

// CloudMedium requests a spectrum value. The generic extractor also
// accepts scalar coefficients and looks up textures, which would mark
// those parameters used and hide invalid declarations from ReportUnused.
fn cloudSpectrum(b: *const SceneBuilder, pm: *const PendingMed, name: []const u8) !media.SpecParam {
    const params = pm.params.params;
    var i = params.len;
    while (i > 0) {
        i -= 1;
        const p = &params[i];
        if (p.param_type != .rgb and p.param_type != .blackbody and p.param_type != .spectrum) continue;
        if (!std.mem.eql(u8, p.name, name)) continue;
        const one = ParamList{ .params = params[i .. i + 1] };
        if (try extractSpecParam(b, &one, name, .unbounded, pm.cs, pm.loc)) |ex| return ex.param;
    }
    return media.SpecParam.constant(1);
}

fn buildAllMedia(b: *SceneBuilder, s: *Scene) !void {
    const alloc = b.allocator;

    for (b.meds.items) |*pm| {
        const pl = &pm.params;
        const cs = pm.cs;
        const rfm = pm.render_from_med;

        var med_opt: ?media.Medium = null;

        if (std.mem.eql(u8, pm.type_name, "homogeneous")) {
            var sa = media.SpecParam.constant(1.0);
            var ss = media.SpecParam.constant(1.0);
            var has_preset = false;
            const preset = pl.getOneString("preset", "");
            if (preset.len > 0) {
                if (media.getScatteringPreset(preset)) |ps| {
                    sa = ps.sigma_a;
                    ss = ps.sigma_s;
                    has_preset = true;
                } else {
                    b.warn(pm.loc, "medium preset \"{s}\" not found", .{preset});
                }
            }
            if (!has_preset) {
                if (try extractSpecParam(b, pl, "sigma_a", .unbounded, cs, pm.loc)) |ex| sa = ex.param;
                if (try extractSpecParam(b, pl, "sigma_s", .unbounded, cs, pm.loc)) |ex| ss = ex.param;
            }
            var le = media.SpecParam.constant(0.0);
            var le_scale: Float = 0.0;
            if (try extractSpecParam(b, pl, "Le", .illuminant, cs, pm.loc)) |ex| {
                le = ex.param;
                le_scale = pl.getOneFloat("Lescale", 1.0) * ex.extra_scale;
                if (le.maxValue() <= 0.0) {
                    le.deinit(alloc);
                    le = media.SpecParam.constant(0.0);
                    le_scale = 0.0;
                } else {
                    const phot = le.toPhotometric();
                    if (phot > 0.0) le_scale /= phot;
                }
            }
            const scale = pl.getOneFloat("scale", 1.0);
            const g = pl.getOneFloat("g", 0.0);
            med_opt = media.Medium.initHomogeneous(sa, ss, scale, le, le_scale, g);
        } else if (std.mem.eql(u8, pm.type_name, "cloud")) {
            var sa = try cloudSpectrum(b, pm, "sigma_a");
            errdefer sa.deinit(alloc);
            var ss = try cloudSpectrum(b, pm, "sigma_s");
            errdefer ss.deinit(alloc);
            // CloudMedium has no separate extinction scale or emission.
            med_opt = media.Medium.initCloud(.{
                .render_from_medium = rfm,
                .bounds = Bounds3.init(pl.getOnePoint3("p0", Vec3.zero()), pl.getOnePoint3("p1", Vec3.splat(1))),
                .sigma_a = sa,
                .sigma_s = ss,
                .g = pl.getOneFloat("g", 0),
                .density = pl.getOneFloat("density", 1),
                .wispiness = pl.getOneFloat("wispiness", 1),
                .frequency = pl.getOneFloat("frequency", 5),
            });
            if (pl.firstUnused()) |unused| {
                b.setError(unused.loc, "\"{s}\": unused parameter.", .{unused.name});
                return error.InvalidScene;
            }
        } else if (std.mem.eql(u8, pm.type_name, "uniformgrid")) {
            var nx = pl.getOneInt("nx", 1);
            var ny = pl.getOneInt("ny", 1);
            var nz = pl.getOneInt("nz", 1);
            const one = [1]Float{1.0};
            var dens: []const Float = &one;
            if (pl.getFloats("density")) |d_arr| {
                if (@as(i64, @intCast(d_arr.len)) == @as(i64, nx) * ny * nz) {
                    dens = d_arr;
                } else {
                    nx = 1;
                    ny = 1;
                    nz = 1;
                }
            } else {
                nx = 1;
                ny = 1;
                nz = 1;
            }
            const nvox_i64: i64 = @as(i64, nx) * ny * nz;
            var temp: ?[]const Float = pl.getFloats("temperature");
            if (temp) |t_arr| {
                if (@as(i64, @intCast(t_arr.len)) != nvox_i64) temp = null;
            }
            const les = pl.getFloats("Lescale");

            var sa = if (try extractSpecParam(b, pl, "sigma_a", .unbounded, cs, pm.loc)) |ex|
                ex.param
            else
                media.SpecParam.constant(1.0);
            errdefer sa.deinit(alloc);
            var ss = if (try extractSpecParam(b, pl, "sigma_s", .unbounded, cs, pm.loc)) |ex|
                ex.param
            else
                media.SpecParam.constant(1.0);
            errdefer ss.deinit(alloc);

            var le = media.SpecParam.constant(0.0);
            var le_norm: Float = 1.0;
            if (try extractSpecParam(b, pl, "Le", .illuminant, cs, pm.loc)) |ex| {
                le = ex.param;
                le_norm = ex.extra_scale;
                if (le.maxValue() <= 0.0) {
                    le.deinit(alloc);
                    le = media.SpecParam.constant(0.0);
                    le_norm = 1.0;
                } else {
                    const phot = le.toPhotometric();
                    if (phot > 0.0) le_norm /= phot;
                }
            }
            errdefer le.deinit(alloc);

            const le_scalar: Float = if (les) |l_arr| (if (l_arr.len == 1) l_arr[0] * le_norm else le_norm) else le_norm;
            const le_grid: ?[]const Float = if (les) |l_arr|
                (if (@as(i64, @intCast(l_arr.len)) == nvox_i64 and l_arr.len > 1) l_arr else null)
            else
                null;
            const t_off = pl.getOneFloat("temperatureoffset", pl.getOneFloat("temperaturecutoff", 0.0));
            const t_scale = pl.getOneFloat("temperaturescale", 1.0);
            const p0 = pl.getOnePoint3("p0", Vec3.zero());
            const p1 = pl.getOnePoint3("p1", Vec3.init(1.0, 1.0, 1.0));
            const scale = pl.getOneFloat("scale", 1.0);
            const g = pl.getOneFloat("g", 0.0);

            med_opt = try media.Medium.initUniformGrid(alloc, .{
                .render_from_medium = rfm,
                .bounds = Bounds3.init(p0, p1),
                .sigma_a = sa,
                .sigma_s = ss,
                .sigma_scale = scale,
                .g = g,
                .nx = nx,
                .ny = ny,
                .nz = nz,
                .density = dens,
                .temperature = temp,
                .temperature_offset = t_off,
                .temperature_scale = t_scale,
                .Le = le,
                .le_scale_grid = le_grid,
                .le_nx = if (le_grid != null) nx else 0,
                .le_ny = if (le_grid != null) ny else 0,
                .le_nz = if (le_grid != null) nz else 0,
                .le_scale = le_scalar,
                .maj_res = 0,
            });
        } else if (std.mem.eql(u8, pm.type_name, "nanovdb")) {
            const dg: ?*const nanovdb.NanoVdbGrid = if (pm.nvdb_dens_id >= 0)
                b.nvdb_cache.items[@intCast(pm.nvdb_dens_id)].grid
            else
                null;
            const tg: ?*const nanovdb.NanoVdbGrid = if (pm.nvdb_temp_id >= 0)
                b.nvdb_cache.items[@intCast(pm.nvdb_temp_id)].grid
            else
                null;
            var sa = if (try extractSpecParam(b, pl, "sigma_a", .unbounded, cs, pm.loc)) |ex|
                ex.param
            else
                media.SpecParam.constant(1.0);
            var ss = if (try extractSpecParam(b, pl, "sigma_s", .unbounded, cs, pm.loc)) |ex|
                ex.param
            else
                media.SpecParam.constant(1.0);
            const scale = pl.getOneFloat("scale", 1.0);
            const g = pl.getOneFloat("g", 0.0);
            const le_sc = pl.getOneFloat("Lescale", 1.0);
            const t_off = pl.getOneFloat("temperatureoffset", pl.getOneFloat("temperaturecutoff", 0.0));
            const t_scale = pl.getOneFloat("temperaturescale", 1.0);

            if (dg) |dens_grid| {
                // Scene owns NanoVdbGrid* handles in s.owned_nvdb_grids -> borrow pointer
                errdefer {
                    sa.deinit(alloc);
                    ss.deinit(alloc);
                }
                med_opt = try media.Medium.initNanoVdb(alloc, dens_grid, tg, .{
                    .render_from_medium = rfm,
                    .sigma_a = sa,
                    .sigma_s = ss,
                    .sigma_scale = scale,
                    .g = g,
                    .le_scale = le_sc,
                    .temperature_offset = t_off,
                    .temperature_scale = t_scale,
                });
            } else {
                sa.deinit(alloc);
                ss.deinit(alloc);
                b.warn(pm.loc, "nanovdb medium \"{s}\": failed to load density grid", .{pm.name});
            }
        } else if (std.mem.eql(u8, pm.type_name, "rgbgrid")) {
            const nx = pl.getOneInt("nx", 1);
            const ny = pl.getOneInt("ny", 1);
            const nz = pl.getOneInt("nz", 1);
            const nv: i64 = @as(i64, nx) * ny * nz;

            const pa = pl.findTyped("sigma_a", .rgb);
            const ps = pl.findTyped("sigma_s", .rgb);
            const ple = pl.findTyped("Le", .rgb);

            const sa_rgb: ?[]const Vec3 = if (pa) |p| blk: {
                const flts = p.floats();
                if (@as(i64, @intCast(flts.len / 3)) == nv and flts.len >= 3) {
                    p.used = true;
                    const ptr: [*]const Vec3 = @ptrCast(flts.ptr);
                    break :blk ptr[0..@intCast(nv)];
                }
                break :blk null;
            } else null;
            const ss_rgb: ?[]const Vec3 = if (ps) |p| blk: {
                const flts = p.floats();
                if (@as(i64, @intCast(flts.len / 3)) == nv and flts.len >= 3) {
                    p.used = true;
                    const ptr: [*]const Vec3 = @ptrCast(flts.ptr);
                    break :blk ptr[0..@intCast(nv)];
                }
                break :blk null;
            } else null;
            const le_rgb: ?[]const Vec3 = if (ple) |p| blk: {
                const flts = p.floats();
                if (@as(i64, @intCast(flts.len / 3)) == nv and flts.len >= 3) {
                    p.used = true;
                    const ptr: [*]const Vec3 = @ptrCast(flts.ptr);
                    break :blk ptr[0..@intCast(nv)];
                }
                break :blk null;
            } else null;

            if (sa_rgb != null or ss_rgb != null) {
                const p0 = pl.getOnePoint3("p0", Vec3.zero());
                const p1 = pl.getOnePoint3("p1", Vec3.init(1.0, 1.0, 1.0));
                const scale = pl.getOneFloat("scale", 1.0);
                const le_sc = pl.getOneFloat("Lescale", 1.0);
                const g = pl.getOneFloat("g", 0.0);
                med_opt = try media.Medium.initRgbGrid(alloc, .{
                    .render_from_medium = rfm,
                    .bounds = Bounds3.init(p0, p1),
                    .cs = cs,
                    .nx = nx,
                    .ny = ny,
                    .nz = nz,
                    .sigma_a_rgb = sa_rgb,
                    .sigma_s_rgb = ss_rgb,
                    .sigma_scale = scale,
                    .le_rgb = le_rgb,
                    .le_scale = le_sc,
                    .g = g,
                    .maj_res = 0,
                });
            }
        } else {
            b.warn(pm.loc, "unknown medium type \"{s}\"", .{pm.type_name});
        }

        if (med_opt) |med_val| {
            var med = med_val;
            const mid = s.media.add(alloc, med) catch |err| {
                med.deinit(alloc);
                return err;
            };
            try b.named_med_map.put(alloc, pm.name, mid);
        }
    }
}

// ============================================================================
// 9. Phase 2: Filter, Film, Sampler, Integrator Config & Camera
// ============================================================================

fn buildFilter(b: *const SceneBuilder) !fc.Filter {
    const alloc = b.allocator;
    const name = if (b.filter_name.len > 0) b.filter_name else "gaussian";
    const pl = &b.filter_params;

    if (std.mem.eql(u8, name, "box")) {
        const xr = pl.getOneFloat("xradius", 0.5);
        const yr = pl.getOneFloat("yradius", 0.5);
        return fc.Filter.initBox(Vec2.init(xr, yr));
    }
    if (std.mem.eql(u8, name, "triangle")) {
        const xr = pl.getOneFloat("xradius", 2.0);
        const yr = pl.getOneFloat("yradius", 2.0);
        return fc.Filter.initTriangle(Vec2.init(xr, yr));
    }
    if (std.mem.eql(u8, name, "mitchell")) {
        const xr = pl.getOneFloat("xradius", 2.0);
        const yr = pl.getOneFloat("yradius", 2.0);
        const b_val = pl.getOneFloat("B", 1.0 / 3.0);
        const c_val = pl.getOneFloat("C", 1.0 / 3.0);
        return fc.Filter.initMitchell(alloc, Vec2.init(xr, yr), b_val, c_val);
    }
    if (std.mem.eql(u8, name, "sinc") or std.mem.eql(u8, name, "lanczos")) {
        const xr = pl.getOneFloat("xradius", 4.0);
        const yr = pl.getOneFloat("yradius", 4.0);
        const tau = pl.getOneFloat("tau", 3.0);
        return fc.Filter.initLanczos(alloc, Vec2.init(xr, yr), tau);
    }
    const xr = pl.getOneFloat("xradius", 1.5);
    const yr = pl.getOneFloat("yradius", 1.5);
    const sigma = pl.getOneFloat("sigma", 0.5);
    return fc.Filter.initGaussian(alloc, Vec2.init(xr, yr), sigma);
}

fn buildFilmSamplerIntegrator(b: *SceneBuilder, s: *Scene) !void {
    const alloc = b.allocator;
    var filt = try buildFilter(b);
    defer filt.deinit(alloc);

    const fname = if (b.film_name.len > 0) b.film_name else "rgb";
    const fpl = &b.film_params;
    const fcs = b.film_cs;

    var xres = fpl.getOneInt("xresolution", 1280);
    var yres = fpl.getOneInt("yresolution", 720);
    if (xres < 1) xres = 1;
    if (yres < 1) yres = 1;
    if (b.opts.quick) {
        xres = @max(1, @divTrunc(xres, 4));
        yres = @max(1, @divTrunc(yres, 4));
    }

    var fcfg = fc.FilmConfig.default(xres, yres);
    if (std.mem.eql(u8, fname, "gbuffer")) {
        fcfg.kind = .gbuffer;
    } else if (std.mem.eql(u8, fname, "spectral")) {
        fcfg.kind = .spectral;
    } else {
        fcfg.kind = .rgb;
    }

    // Pixel bounds / crop window precedence matching pbrt-v4
    const full_b = Bounds2i{ .pmin = Point2i.init(0, 0), .pmax = Point2i.init(xres, yres) };
    var pb = full_b;

    const pb_arr = fpl.getInts("pixelbounds");
    if (b.opts.pixel_bounds) |opt_pb| {
        pb = Bounds2i.intersect(opt_pb, full_b);
    } else if (pb_arr) |arr| {
        if (arr.len == 4) {
            pb = Bounds2i.intersect(
                Bounds2i.init(Point2i.init(arr[0], arr[2]), Point2i.init(arr[1], arr[3])),
                full_b,
            );
        }
    }

    const cr_arr = fpl.getFloats("cropwindow");
    if (b.opts.crop_window) |cr| {
        const x0 = types.fclamp(types.fmin(cr.pmin.x, cr.pmax.x), 0.0, 1.0);
        const x1 = types.fclamp(types.fmax(cr.pmin.x, cr.pmax.x), 0.0, 1.0);
        const y0 = types.fclamp(types.fmin(cr.pmin.y, cr.pmax.y), 0.0, 1.0);
        const y1 = types.fclamp(types.fmax(cr.pmin.y, cr.pmax.y), 0.0, 1.0);
        const xf: Float = @floatFromInt(xres);
        const yf: Float = @floatFromInt(yres);
        pb = .{
            .pmin = Point2i.init(@intFromFloat(m.cfCeil(xf * x0)), @intFromFloat(m.cfCeil(yf * y0))),
            .pmax = Point2i.init(@intFromFloat(m.cfCeil(xf * x1)), @intFromFloat(m.cfCeil(yf * y1))),
        };
    } else if (b.opts.pixel_bounds == null and cr_arr != null and cr_arr.?.len == 4) {
        const arr = cr_arr.?;
        const x0 = types.fclamp(types.fmin(arr[0], arr[1]), 0.0, 1.0);
        const x1 = types.fclamp(types.fmax(arr[0], arr[1]), 0.0, 1.0);
        const y0 = types.fclamp(types.fmin(arr[2], arr[3]), 0.0, 1.0);
        const y1 = types.fclamp(types.fmax(arr[2], arr[3]), 0.0, 1.0);
        const xf: Float = @floatFromInt(xres);
        const yf: Float = @floatFromInt(yres);
        pb = .{
            .pmin = Point2i.init(@intFromFloat(m.cfCeil(xf * x0)), @intFromFloat(m.cfCeil(yf * y0))),
            .pmax = Point2i.init(@intFromFloat(m.cfCeil(xf * x1)), @intFromFloat(m.cfCeil(yf * y1))),
        };
    }
    pb = Bounds2i.intersect(pb, full_b);
    if (pb.area() <= 0) {
        if (b.opts.crop_window != null or (b.opts.pixel_bounds == null and cr_arr != null and cr_arr.?.len == 4)) {
            b.setError(b.film_loc, "Empty pixel bounds after applying cropwindow.", .{});
            return error.InvalidScene;
        }
        pb = full_b;
    }
    fcfg.pixel_bounds = pb;

    const shutter_open = b.camera_params.getOneFloat("shutteropen", 0.0);
    const shutter_close = b.camera_params.getOneFloat("shutterclose", 1.0);
    const exp_time = shutter_close - shutter_open;
    if (!(exp_time > 0.0)) {
        b.setError(b.cam_loc, "Camera shutterclose must exceed shutteropen.", .{});
        return error.InvalidScene;
    }
    if (b.camera_transform_error) |message| {
        b.setError(b.cam_loc, "{s}", .{message});
        return error.InvalidScene;
    }

    fcfg.diagonal_mm = fpl.getOneFloat("diagonal", 35.0);
    fcfg.sensor_name = fpl.getOneString("sensor", "cie1931");
    fcfg.colorspace_id = fcs.id;
    fcfg.whitebalance = fpl.getOneFloat("whitebalance", 0.0);
    fcfg.iso = fpl.getOneFloat("iso", 100.0);
    fcfg.exposure_time = exp_time;
    fcfg.scale = fpl.getOneFloat("scale", 1.0);
    fcfg.max_component_value = fpl.getOneFloat("maxcomponentvalue", types.inf);
    fcfg.write_fp16 = fpl.getOneBool("savefp16", true);

    if (fcfg.kind == .gbuffer) {
        const csys = fpl.getOneString("coordinatesystem", "camera");
        if (std.mem.eql(u8, csys, "world")) {
            fcfg.output_from_render = AnimatedTransform.static(b.world_from_render);
            fcfg.apply_inverse = false;
        } else {
            const rfc0 = sceneCompose(b.render_from_world, b.cam_world_from_cam[0]);
            const rfc1 = sceneCompose(b.render_from_world, b.cam_world_from_cam[1]);
            fcfg.output_from_render = AnimatedTransform.make(rfc0, b.cam_t0, rfc1, b.cam_t1);
            fcfg.apply_inverse = true;
        }
    } else if (fcfg.kind == .spectral) {
        fcfg.lambda_min = fpl.getOneFloat("lambdamin", spec.lambda_min);
        fcfg.lambda_max = fpl.getOneFloat("lambdamax", spec.lambda_max);
        fcfg.n_buckets = fpl.getOneInt("nbuckets", 16);
    }

    const scene_out = fpl.getOneString("filename", "pbrt.exr");
    const eff_out: []const u8 = if (b.opts.outfile_override) |ovr|
        (if (ovr.len > 0) ovr else if (scene_out.len > 0) scene_out else "pbrt.exr")
    else if (scene_out.len > 0)
        scene_out
    else
        "pbrt.exr";
    s.out_filename = try alloc.dupe(u8, eff_out);
    s.color_space = fcs;

    const film_ptr = try alloc.create(fc.Film);
    // Once installed, the scene owns the film on all later error paths.
    film_ptr.* = fc.Film.init(alloc, &fcfg, &filt) catch |err| {
        alloc.destroy(film_ptr);
        return err;
    };
    s.film = film_ptr;
    s.has_film = true;

    // Sampler
    const sname = if (b.sampler_name.len > 0) b.sampler_name else "zsobol";
    const spl = &b.sampler_params;
    const independent = std.mem.eql(u8, sname, "independent") or std.mem.eql(u8, sname, "random");
    var spp = spl.getOneInt("pixelsamples", if (independent) 4 else 16);
    if (b.opts.spp_override > 0) spp = b.opts.spp_override;
    if (b.opts.quick and !independent) spp = 1;
    if (spp < 1) spp = 1;

    const rand_s = spl.getOneString(
        "randomization",
        if (std.mem.eql(u8, sname, "halton")) "permutedigits" else "fastowen",
    );
    const rstrat: sampling.RandomizeStrategy = if (std.mem.eql(u8, rand_s, "none"))
        .none
    else if (std.mem.eql(u8, rand_s, "permutedigits"))
        .permute_digits
    else if (std.mem.eql(u8, rand_s, "owen"))
        .owen
    else
        .fast_owen;

    s.materials.render_seed = @bitCast(b.seed);
    s.has_option_seed = b.has_option_seed;
    s.has_sampler_seed = spl.findTyped("seed", .integer) != null;
    const samp_seed = spl.getOneInt("seed", b.seed);
    if (std.mem.eql(u8, sname, "stratified")) {
        var xs = spl.getOneInt("xsamples", 4);
        var ys = spl.getOneInt("ysamples", 4);
        const jit = spl.getOneBool("jitter", true);
        if (b.opts.spp_override > 0) {
            const n = b.opts.spp_override;
            var d: i32 = @intFromFloat(m.cfSqrt(@as(Float, @floatFromInt(n))));
            while (d > 1 and @rem(n, d) != 0) d -= 1;
            xs = @divTrunc(n, d);
            ys = d;
        }
        if (b.opts.quick) {
            xs = 1;
            ys = 1;
        }
        s.sampler = Sampler.initStratified(xs, ys, jit, samp_seed);
    } else {
        const sk: sampling.SamplerKind = if (std.mem.eql(u8, sname, "halton"))
            .halton
        else if (std.mem.eql(u8, sname, "sobol"))
            .sobol
        else if (std.mem.eql(u8, sname, "paddedsobol"))
            .padded_sobol
        else if (std.mem.eql(u8, sname, "pmj02bn"))
            .pmj02bn
        else if (independent)
            .independent
        else
            .zsobol;
        s.sampler = try Sampler.init(alloc, sk, spp, Point2i.init(xres, yres), rstrat, samp_seed);
    }

    // Integrator configuration (with CLI overrides!)
    const iname: []const u8 = if (b.opts.integrator_override) |ovr|
        (if (ovr.len > 0) ovr else b.integrator_name)
    else
        b.integrator_name;
    const ipl = &b.integrator_params;

    const reg = ipl.getOneBool("regularize", false);
    var ic = IntegratorConfig{
        .kind = IntegratorKind.fromName(iname) orelse blk: {
            if (b.use_wavefront or b.opts.use_wavefront) break :blk .volpath;
            b.setError(b.integrator_loc, "{s}: integrator type unknown.", .{iname});
            return error.InvalidScene;
        },
        .max_depth = ipl.getOneInt("maxdepth", 5),
        .regularize = reg,
        .light_sampler_kind = .bvh,
        .light_sampler_name = "bvh",
        .ao_cos_sample = ipl.getOneBool("cossample", true),
        .ao_max_dist = ipl.getOneFloat("maxdistance", types.inf),
        .mlt_chains = ipl.getOneInt("chains", 1000),
        .mlt_mutations_per_pixel = ipl.getOneInt("mutationsperpixel", 100),
        .mlt_bootstrap = ipl.getOneInt("bootstrapsamples", 100000),
        .mlt_sigma = ipl.getOneFloat("sigma", @as(f32, 0.01)),
        .mlt_large_step_prob = ipl.getOneFloat("largestepprobability", @as(f32, 0.3)),
        .sppm_photons_per_iter = ipl.getOneInt("photonsperiteration", -1),
        .sppm_radius = ipl.getOneFloat("radius", 1.0),
        .sppm_write_freq = ipl.getOneInt("writefrequency", 1 << 30),
        .bdpt_visualizestrategies = ipl.getOneBool("visualizestrategies", false),
        .bdpt_visualizeweights = ipl.getOneBool("visualizeweights", false),
        .bdpt_regularize = reg,
        .seed = ipl.getOneInt("seed", b.seed),
        .sample_lights = ipl.getOneBool("samplelights", true),
        .sample_bsdf = ipl.getOneBool("samplebsdf", true),
    };

    const ls_s = ipl.getOneString("lightsampler", "bvh");
    if (std.mem.eql(u8, ls_s, "uniform")) {
        ic.light_sampler_kind = .uniform;
        ic.light_sampler_name = "uniform";
    } else if (std.mem.eql(u8, ls_s, "power")) {
        ic.light_sampler_kind = .power;
        ic.light_sampler_name = "power";
    } else if (std.mem.eql(u8, ls_s, "exhaustive")) {
        ic.light_sampler_kind = .exhaustive;
        ic.light_sampler_name = "exhaustive";
    } else {
        ic.light_sampler_kind = .bvh;
        ic.light_sampler_name = "bvh";
    }

    // Validate the scene before applying sample and depth overrides or quick mode.
    if (ic.kind == .sppm and (!(ic.sppm_radius > 0) or !m.cfIsfinite(ic.sppm_radius))) {
        b.setError(b.integrator_loc, "SPPM radius must be finite and positive (got {e}).", .{ic.sppm_radius});
        return error.InvalidScene;
    }
    if (ic.kind == .mlt) {
        if (ic.max_depth < 0)
            b.setError(b.integrator_loc, "MLT maxdepth must be nonnegative (got {d}).", .{ic.max_depth})
        else if (ic.mlt_bootstrap <= 0)
            b.setError(b.integrator_loc, "MLT bootstrapsamples must be positive (got {d}).", .{ic.mlt_bootstrap})
        else if (ic.mlt_chains <= 0)
            b.setError(b.integrator_loc, "MLT chains must be positive (got {d}).", .{ic.mlt_chains})
        else if (ic.mlt_mutations_per_pixel <= 0)
            b.setError(b.integrator_loc, "MLT mutationsperpixel must be positive (got {d}).", .{ic.mlt_mutations_per_pixel});
        if (b.err.has_error) return error.InvalidScene;
    }
    if (b.opts.max_depth_override >= 0) ic.max_depth = b.opts.max_depth_override;
    if (b.opts.spp_override > 0) ic.mlt_mutations_per_pixel = b.opts.spp_override;
    if (b.opts.quick) {
        ic.mlt_mutations_per_pixel = @max(1, @divTrunc(ic.mlt_mutations_per_pixel, 16));
        ic.mlt_bootstrap = @max(1, @divTrunc(ic.mlt_bootstrap, 16));
    }
    if ((ic.bdpt_visualizestrategies or ic.bdpt_visualizeweights) and ic.max_depth > 5) {
        ic.max_depth = 5;
    }

    if (ic.kind == .function) {
        const name = ipl.getOneString("function", "step");
        ic.function_kind = std.meta.stringToEnum(FunctionKind, name) orelse {
            b.setError(b.integrator_loc, "{s}: function for FunctionIntegrator unknown", .{name});
            return error.InvalidScene;
        };
        if (s.sampler.kind == .sobol) {
            b.setError(b.integrator_loc, "\"sobol\" sampler should be replaced with \"paddedsobol\" for the \"function\" integrator.", .{});
            return error.InvalidScene;
        }
        ic.function_skip_bad = ipl.getOneBool("skipbad", true);
        var fallback: [40]u8 = undefined;
        const path = b.opts.outfile_override orelse "";
        const default = if (path.len > 0) path else std.fmt.bufPrint(&fallback, "{s}-mse.txt", .{name}) catch unreachable;
        ic.function_output = try alloc.dupe(u8, ipl.getOneString("filename", default));
        errdefer alloc.free(ic.function_output);
        ic.function_image = try alloc.dupe(u8, ipl.getOneString("imagefilename", ""));
    }
    if (s.sampler.kind == .zsobol and spp != s.sampler.spp and
        (ic.kind != .mlt or b.use_wavefront or b.opts.use_wavefront))
        b.warn(b.sampler_loc, "ZSobolSampler requires a power-of-two sample count. " ++
            "Requested {d} samples per pixel, using {d}.", .{ spp, s.sampler.spp });
    s.integrator = ic;
}

fn buildCamera(b: *SceneBuilder, s: *Scene) !void {
    const cname = if (b.camera_name.len > 0) b.camera_name else "perspective";
    const cpl = &b.camera_params;

    const rfc0 = sceneCompose(b.render_from_world, b.cam_world_from_cam[0]);
    const rfc1 = sceneCompose(b.render_from_world, b.cam_world_from_cam[1]);
    const rfc = AnimatedTransform.make(rfc0, b.cam_t0, rfc1, b.cam_t1);

    if (rfc.decomposition_failed) {
        b.setError(b.cam_loc, "Animated camera transform cannot be decomposed.", .{});
        return error.InvalidScene;
    }
    const sopen = cpl.getOneFloat("shutteropen", 0.0);
    const sclose = cpl.getOneFloat("shutterclose", 1.0);

    const cam_med: i32 = if (b.cam_medium_name) |mname|
        (if (mname.len > 0) (b.named_med_map.get(mname) orelse -1) else -1)
    else
        -1;

    const full_res = s.film.full_resolution;
    const default_aspect: Float = @as(Float, @floatFromInt(full_res.x)) / @as(Float, @floatFromInt(full_res.y));
    const aspect = cpl.getOneFloat("frameaspectratio", default_aspect);
    var screen = fc.defaultScreenWindow(full_res, aspect);
    if (cpl.getFloats("screenwindow")) |sw| {
        if (sw.len == 4) {
            screen = .{ .pmin = Vec2.init(sw[0], sw[2]), .pmax = Vec2.init(sw[1], sw[3]) };
        }
    }

    const lens_r = cpl.getOneFloat("lensradius", 0.0);
    const focal = cpl.getOneFloat("focaldistance", 1e6);

    if (std.mem.eql(u8, cname, "orthographic")) {
        s.camera = fc.Camera.initOrthographic(&rfc, s.film, sopen, sclose, cam_med, screen, lens_r, focal);
        return;
    }
    if (std.mem.eql(u8, cname, "spherical")) {
        const ms = cpl.getOneString("mapping", "equalarea");
        const sm: fc.SphericalMapping = if (std.mem.eql(u8, ms, "equirectangular")) .equirectangular else .equal_area;
        s.camera = fc.Camera.initSpherical(&rfc, s.film, sopen, sclose, cam_med, sm);
        return;
    }
    if (std.mem.eql(u8, cname, "realistic")) {
        const lfile = cpl.getOneString("lensfile", "");
        const ap_diam = cpl.getOneFloat("aperturediameter", 1.0);
        const foc_dist = cpl.getOneFloat("focusdistance", 10.0);
        if (lfile.len == 0) {
            b.setError(b.cam_loc, "Realistic camera requires a lensfile.", .{});
            return error.InvalidScene;
        }
        const resolved = try resolveAssetPath(b.allocator, b.root_dir, b.cam_loc, lfile);
        defer b.allocator.free(resolved);
        const aperture = cpl.getOneString("aperture", "");
        const mask = if (aperture.len != 0 and !fc.builtinAperture(aperture))
            try resolveAssetPath(b.allocator, b.root_dir, b.cam_loc, aperture)
        else
            null;
        defer if (mask) |path| b.allocator.free(path);
        s.camera = fc.Camera.initRealisticWithAperture(b.allocator, &rfc, s.film, sopen, sclose, cam_med, resolved, foc_dist, ap_diam, mask orelse aperture) catch |err| {
            if (err == error.OutOfMemory) return err;
            b.setError(b.cam_loc, "Could not read realistic camera lensfile \"{s}\".", .{lfile});
            return error.InvalidScene;
        };
        return;
    }

    const fov = cpl.getOneFloat("fov", 90.0);
    s.camera = fc.Camera.initPerspective(&rfc, s.film, sopen, sclose, cam_med, fov, screen, lens_r, focal);
}

// ============================================================================
// 10. Phase 2: Light Images, Area Lights & Non-Area Lights (All 9 Light Types)
// ============================================================================

fn transferLightImagesToScene(b: *SceneBuilder, s: *Scene) !void {
    var n_keep: usize = 0;
    for (b.raw_imgs.items) |*ent| {
        if (ent.keep_for_light and ent.loaded) n_keep += 1;
    }
    if (n_keep == 0) return;

    const arr = try b.allocator.alloc(codec.Image, n_keep);
    var pos: usize = 0;
    for (b.raw_imgs.items) |*ent| {
        if (ent.keep_for_light and ent.loaded) {
            arr[pos] = ent.img;
            ent.scene_img_idx = @intCast(pos);
            ent.img = .{};
            ent.loaded = false;
            pos += 1;
        }
    }
    s.owned_light_images = arr;
}

fn getSceneLightImage(b: *const SceneBuilder, s: *const Scene, raw_id: i32) ?*const codec.Image {
    if (raw_id < 0 or @as(usize, @intCast(raw_id)) >= b.raw_imgs.items.len) return null;
    const sid = b.raw_imgs.items[@intCast(raw_id)].scene_img_idx;
    if (sid < 0 or @as(usize, @intCast(sid)) >= s.owned_light_images.len) return null;
    return &s.owned_light_images[@intCast(sid)];
}

fn computeAreaLightScale(
    pal: *const PendingAreaLight,
    img_opt: ?*const codec.Image,
    img_cs: *const RGBColorSpace,
    L_spec: *const media.SpecParam,
    extra_scale: Float,
    two_sided: bool,
    area: Float,
) Float {
    const pl = &pal.params;
    var scale = pl.getOneFloat("scale", 1.0) * extra_scale;

    const phot_spec = if (img_opt != null) media.SpecParam.named(img_cs.illuminant_id) else L_spec.*;
    const phot = phot_spec.toPhotometric();
    if (phot > 0.0) scale /= phot;

    const phi_v = pl.getOneFloat("power", -1.0);
    if (phi_v > 0.0 and area > 0.0) {
        var k_e: Float = 1.0;
        if (img_opt) |img| {
            if (img.width > 0 and img.height > 0 and (img.pixels_f32 != null or img.pixels_u8 != null))
                k_e = lights.lightImageMeanLuminance(img, img_cs);
        }
        k_e *= (if (two_sided) @as(Float, 2.0) else @as(Float, 1.0)) * area * types.pi;
        if (k_e > 0.0) scale *= phi_v / k_e;
    }
    return scale;
}

fn emitDiffuseAreaLight(
    b: *const SceneBuilder,
    s: *const Scene,
    lv: *std.ArrayList(lights.Light),
    pal: *const PendingAreaLight,
    render_from_light: Transform,
    lshape: lights.LightShape,
    alpha_tex_id: i32,
    alpha_const_zero: bool,
    outside_med: i32,
) !i32 {
    const alloc = b.allocator;
    if (!(lshape.area > 0.0)) return -1;
    try lv.ensureUnusedCapacity(alloc, 1);

    const pl = &pal.params;
    const cs = pal.cs;
    const two_sided = pl.getOneBool("twosided", false);

    const img = getSceneLightImage(b, s, pal.raw_img_id);
    const img_cs = if (img) |im| spec.getColorSpace(imgColorSpaceToSpecId(im.colorspace)) else cs;

    var L_spec = media.SpecParam.constant(1.0);
    var extra_scale: Float = 1.0;
    if (img == null) {
        if (try extractSpecParam(b, pl, "L", .illuminant, cs, pal.loc)) |ex| {
            L_spec = ex.param;
            extra_scale = ex.extra_scale;
        } else {
            L_spec = media.SpecParam.named(cs.illuminant_id);
        }
    }
    errdefer L_spec.deinit(alloc);

    const scale = computeAreaLightScale(pal, img, img_cs, &L_spec, extra_scale, two_sided, lshape.area);

    const light = try lights.Light.initDiffuseArea(
        alloc,
        render_from_light,
        lshape,
        L_spec,
        img,
        false,
        img_cs,
        scale,
        two_sided,
        alpha_tex_id,
        alpha_const_zero,
        outside_med,
    );
    const lid: i32 = @intCast(lv.items.len);
    lv.appendAssumeCapacity(light);
    return lid;
}

fn buildNonAreaLights(b: *const SceneBuilder, s: *const Scene, lv: *std.ArrayList(lights.Light)) !void {
    const alloc = b.allocator;
    for (b.lights.items) |*pl_ent| {
        const pl = &pl_ent.params;
        const cs = pl_ent.cs;
        const med_id: i32 = if (pl_ent.outside_med) |mname|
            (if (mname.len > 0) (b.named_med_map.get(mname) orelse -1) else -1)
        else
            -1;

        if (std.mem.eql(u8, pl_ent.name, "point")) {
            var I_spec = media.SpecParam.named(cs.illuminant_id);
            var extra: Float = 1.0;
            if (try extractSpecParam(b, pl, "I", .illuminant, cs, pl_ent.loc)) |ex| {
                I_spec = ex.param;
                extra = ex.extra_scale;
            }
            var sc = pl.getOneFloat("scale", 1.0) * extra;
            const phot = I_spec.toPhotometric();
            if (phot > 0.0) sc /= phot;
            const phi_v = pl.getOneFloat("power", -1.0);
            if (phi_v > 0.0) sc *= phi_v / (4.0 * types.pi);
            const from = pl.getOnePoint3("from", Vec3.zero());
            const rfl = Transform.compose(pl_ent.render_from_light, Transform.translate(from));
            var l = lights.Light.initPoint(rfl, I_spec, sc, med_id);
            lv.append(alloc, l) catch |err| {
                l.deinit(alloc);
                return err;
            };
        } else if (std.mem.eql(u8, pl_ent.name, "distant")) {
            var L_spec = media.SpecParam.named(cs.illuminant_id);
            var extra: Float = 1.0;
            if (try extractSpecParam(b, pl, "L", .illuminant, cs, pl_ent.loc)) |ex| {
                L_spec = ex.param;
                extra = ex.extra_scale;
            }
            var sc = pl.getOneFloat("scale", 1.0) * extra;
            const phot = L_spec.toPhotometric();
            if (phot > 0.0) sc /= phot;
            const E_v = pl.getOneFloat("illuminance", -1.0);
            if (E_v > 0.0) sc *= E_v;

            const from = pl.getOnePoint3("from", Vec3.zero());
            const to = pl.getOnePoint3("to", Vec3.init(0.0, 0.0, 1.0));
            var w = from.sub(to).norm();
            if (w.lenSq() == 0.0) w = Vec3.init(0.0, 0.0, -1.0);
            const basis = vm.coordinateSystem(w);
            const mat = Mat4{ .m = .{
                .{ basis.v2.x, basis.v3.x, w.x, 0.0 },
                .{ basis.v2.y, basis.v3.y, w.y, 0.0 },
                .{ basis.v2.z, basis.v3.z, w.z, 0.0 },
                .{ 0.0, 0.0, 0.0, 1.0 },
            } };
            const rfl = Transform.compose(pl_ent.render_from_light, Transform.fromMat4(mat));
            var l = lights.Light.initDistant(rfl, L_spec, sc);
            lv.append(alloc, l) catch |err| {
                l.deinit(alloc);
                return err;
            };
        } else if (std.mem.eql(u8, pl_ent.name, "spot")) {
            var I_spec = media.SpecParam.named(cs.illuminant_id);
            var extra: Float = 1.0;
            if (try extractSpecParam(b, pl, "I", .illuminant, cs, pl_ent.loc)) |ex| {
                I_spec = ex.param;
                extra = ex.extra_scale;
            }
            var sc = pl.getOneFloat("scale", 1.0) * extra;
            const cone = pl.getOneFloat("coneangle", 30.0);
            const delta = pl.getOneFloat("conedeltaangle", 5.0);
            const falloff_start = types.fmax(0.0, cone - delta);
            const from = pl.getOnePoint3("from", Vec3.zero());
            const to = pl.getOnePoint3("to", Vec3.init(0.0, 0.0, 1.0));
            var dir = to.sub(from).norm();
            if (dir.lenSq() == 0.0) dir = Vec3.init(0.0, 0.0, 1.0);
            const fr = Frame.fromZ(dir);
            // Use the inverse of the rounded frame in the spot falloff region.
            const to_z = Mat4{ .m = .{
                .{ fr.x.x, fr.x.y, fr.x.z, 0.0 },
                .{ fr.y.x, fr.y.y, fr.y.z, 0.0 },
                .{ fr.z.x, fr.z.y, fr.z.z, 0.0 },
                .{ 0.0, 0.0, 0.0, 1.0 },
            } };
            const oriented = sceneCompose(Transform.translate(from), Transform.fromMat4(to_z).invert());
            const rfl = sceneCompose(pl_ent.render_from_light, oriented);
            const phot = I_spec.toPhotometric();
            if (phot > 0.0) sc /= phot;
            const phi_v = pl.getOneFloat("power", -1.0);
            if (phi_v > 0.0) {
                const ce = m.cfCos(vm.radians(cone));
                const cs_a = m.cfCos(vm.radians(falloff_start));
                const k_e = 2.0 * types.pi * ((1.0 - cs_a) + 0.5 * (cs_a - ce));
                if (k_e > 0.0) sc *= phi_v / k_e;
            }
            var l = lights.Light.initSpot(rfl, I_spec, sc, cone, falloff_start, med_id);
            lv.append(alloc, l) catch |err| {
                l.deinit(alloc);
                return err;
            };
        } else if (std.mem.eql(u8, pl_ent.name, "projection")) {
            const img = getSceneLightImage(b, s, pl_ent.raw_img_id) orelse {
                b.warn(pl_ent.loc, "projection light missing or invalid image", .{});
                continue;
            };
            if (imageHasBadPixels(img)) {
                b.warn(pl_ent.loc, "projection light missing or invalid image", .{});
                continue;
            }
            const ics = spec.getColorSpace(imgColorSpaceToSpecId(img.colorspace));
            var sc = pl.getOneFloat("scale", 1.0);
            const power = pl.getOneFloat("power", -1.0);
            const fov = pl.getOneFloat("fov", 90.0);
            const ill = media.SpecParam.named(ics.illuminant_id);
            const phot = ill.toPhotometric();
            if (phot > 0.0) sc /= phot;

            const rfl = Transform.compose(pl_ent.render_from_light, Transform.scale(1.0, -1.0, 1.0));
            if (lights.Light.initProjection(alloc, rfl, img.*, false, ics, sc, fov, med_id)) |light_val| {
                var l = light_val;
                if (power > 0) {
                    const k_e = l.projection.power();
                    if (k_e > 0) l.projection.scale *= power / k_e;
                }
                lv.append(alloc, l) catch |err| {
                    l.deinit(alloc);
                    return err;
                };
            } else |_| {}
        } else if (std.mem.eql(u8, pl_ent.name, "goniometric")) {
            var I_spec = media.SpecParam.named(cs.illuminant_id);
            var extra: Float = 1.0;
            if (try extractSpecParam(b, pl, "I", .illuminant, cs, pl_ent.loc)) |ex| {
                I_spec = ex.param;
                extra = ex.extra_scale;
            }
            var sc = pl.getOneFloat("scale", 1.0) * extra;
            const phot = I_spec.toPhotometric();
            if (phot > 0.0) sc /= phot;

            const src_opt = getSceneLightImage(b, s, pl_ent.raw_img_id);
            if (src_opt == null or (src_opt.?.pixels_f32 == null and src_opt.?.pixels_u8 == null)) {
                const phi_v = pl.getOneFloat("power", -1.0);
                if (phi_v > 0.0) sc *= phi_v / (4.0 * types.pi);
                var l = lights.Light.initPoint(pl_ent.render_from_light, I_spec, sc, med_id);
                lv.append(alloc, l) catch |err| {
                    l.deinit(alloc);
                    return err;
                };
                continue;
            }
            const src_img = src_opt.?;
            var sum_y: Float = 0;
            var yimg = lights.lightGoniometricImage(alloc, src_img, &sum_y) catch |err| {
                I_spec.deinit(alloc);
                return err;
            };
            const phi_v = pl.getOneFloat("power", -1.0);
            if (phi_v > 0 and sum_y > 0) {
                const npix = @as(usize, @intCast(yimg.width)) * @as(usize, @intCast(yimg.height));
                const k_e = 4 * types.pi * sum_y / @as(Float, @floatFromInt(npix));
                sc *= phi_v / k_e;
            }
            const swap_yz = Mat4{ .m = .{ .{ 1, 0, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 0, 1 } } };
            const rfl = Transform.compose(pl_ent.render_from_light, Transform.fromPair(swap_yz, swap_yz));
            if (lights.Light.initGoniometric(alloc, rfl, I_spec, sc, yimg, true, med_id)) |light_val| {
                var l = light_val;
                lv.append(alloc, l) catch |err| {
                    l.deinit(alloc);
                    return err;
                };
            } else |_| {
                yimg.deinit(alloc);
                I_spec.deinit(alloc);
            }
        } else if (std.mem.eql(u8, pl_ent.name, "infinite")) {
            var sc = pl.getOneFloat("scale", 1.0);
            const E_v = pl.getOneFloat("illuminance", -1.0);
            const portal_pts = pl.getPoint3s("portal");
            const has_portal = portal_pts != null and portal_pts.?.len == 4;
            const img = getSceneLightImage(b, s, pl_ent.raw_img_id);

            var has_L = false;
            var L_spec = media.SpecParam.constant(1.0);
            if (try extractSpecParam(b, pl, "L", .illuminant, cs, pl_ent.loc)) |ex| {
                L_spec = ex.param;
                sc *= ex.extra_scale;
                has_L = true;
            }

            if (img == null and !has_portal) {
                if (!has_L) L_spec = media.SpecParam.named(cs.illuminant_id);
                const phot = L_spec.toPhotometric();
                if (phot > 0.0) sc /= phot;
                if (E_v > 0.0) sc *= E_v / types.pi;
                var l = lights.Light.initUniformInfinite(pl_ent.render_from_light, L_spec, sc);
                lv.append(alloc, l) catch |err| {
                    l.deinit(alloc);
                    return err;
                };
            } else {
                var synth_img = codec.Image{};
                var used_synth = false;
                var use_img_ptr: ?*const codec.Image = img;
                var ics: *const RGBColorSpace = spec.getColorSpace(.srgb);

                if (use_img_ptr == null) {
                    if (!has_L) L_spec = media.SpecParam.named(cs.illuminant_id);
                    const srgb = spec.getColorSpace(.srgb);
                    const xyz = L_spec.toXyz();
                    const rgb = srgb.rgb_from_xyz.mulVec(xyz);
                    L_spec.deinit(alloc);
                    const pix = try alloc.alloc(f32, 3);
                    pix[0] = @floatCast(rgb.x);
                    pix[1] = @floatCast(rgb.y);
                    pix[2] = @floatCast(rgb.z);
                    synth_img = .{
                        .width = 1,
                        .height = 1,
                        .n_channels = 3,
                        .fmt = .float,
                        .colorspace = .srgb,
                        .pixels_f32 = pix,
                    };
                    use_img_ptr = &synth_img;
                    ics = srgb;
                    used_synth = true;
                } else {
                    if (has_L) L_spec.deinit(alloc);
                    ics = spec.getColorSpace(imgColorSpaceToSpecId(use_img_ptr.?.colorspace));
                }

                const use_img = use_img_ptr.?;
                if ((use_img.pixels_f32 == null and use_img.pixels_u8 == null) or imageHasBadPixels(use_img)) {
                    if (used_synth) synth_img.deinit(alloc);
                    b.warn(pl_ent.loc, "infinite light has invalid image", .{});
                    continue;
                }

                const ill = media.SpecParam.named(ics.illuminant_id);
                const phot = ill.toPhotometric();
                if (phot > 0.0) sc /= phot;

                if (E_v > 0.0) {
                    const k_e = lights.lightImageIlluminance(use_img, ics);
                    if (k_e > 0) sc *= E_v / k_e;
                }

                if (has_portal) {
                    var portal_render: [4]Vec3 = undefined;
                    for (0..4) |k| portal_render[k] = b.render_from_world.applyPoint(portal_pts.?[k]);
                    if (lights.Light.initPortalImageInfinite(alloc, pl_ent.render_from_light, use_img, ics, sc, portal_render)) |light_val| {
                        var l = light_val;
                        lv.append(alloc, l) catch |err| {
                            l.deinit(alloc);
                            if (used_synth) synth_img.deinit(alloc);
                            return err;
                        };
                    } else |_| {}
                    if (used_synth) synth_img.deinit(alloc);
                } else {
                    if (lights.Light.initImageInfinite(alloc, pl_ent.render_from_light, use_img.*, used_synth, ics, sc)) |light_val| {
                        var l = light_val;
                        lv.append(alloc, l) catch |err| {
                            l.deinit(alloc);
                            return err;
                        };
                    } else |_| {
                        if (used_synth) synth_img.deinit(alloc);
                    }
                }
            }
        } else {
            b.warn(pl_ent.loc, "unknown LightSource \"{s}\"", .{pl_ent.name});
        }
    }
}

// ============================================================================
// 11. Phase 2: Geometry Materialization, Parallel Displace, BLAS/TLAS & Vertex Drop
// ============================================================================

const MeshStoreVec = struct {
    tris: std.ArrayList(*shapes.TriangleMesh) = .empty,
    blps: std.ArrayList(*shapes.BilinearPatchMesh) = .empty,

    fn deinitAll(self: *MeshStoreVec, alloc: std.mem.Allocator) void {
        for (self.tris.items) |tm| destroySceneMesh(alloc, tm);
        self.tris.deinit(alloc);
        for (self.blps.items) |bm| destroySceneMesh(alloc, bm);
        self.blps.deinit(alloc);
    }
};

const DispCbCtx = struct {
    render_from_obj: Transform,
    tex_store: *const tex.TextureStore,
    disp_tex_id: i32,
};

fn sceneDispDistFn(p0: *const [3]Float, p1: *const [3]Float, raw: ?*anyopaque) Float {
    const c: *const DispCbCtx = @ptrCast(@alignCast(raw.?));
    const v0 = c.render_from_obj.applyPoint(Vec3.init(p0[0], p0[1], p0[2]));
    const v1 = c.render_from_obj.applyPoint(Vec3.init(p1[0], p1[1], p1[2]));
    const d = v1.sub(v0);
    const scale = d.abs().maxComp();
    if (scale == 0 or !m.cfIsfinite(scale)) return scale;
    const lo: Float = if (types.float_as_double) 1e-150 else 1e-18;
    const hi: Float = if (types.float_as_double) 1e150 else 1e18;
    return if (scale >= lo and scale <= hi) d.len() else scale * d.div(scale).len();
}

const DispVertParCtx = struct {
    p: []Float,
    n: []const Float,
    uv: []const Float,
    tex_store: *const tex.TextureStore,
    disp_tex_id: i32,
};

fn dispVertWorker(c: *const DispVertParCtx, start: usize, end: usize) void {
    for (start..end) |idx| {
        const tctx = tex.TexEvalContext{
            .p = Vec3.init(c.p[3 * idx + 0], c.p[3 * idx + 1], c.p[3 * idx + 2]),
            .uv = Vec2.init(c.uv[2 * idx + 0], c.uv[2 * idx + 1]),
        };
        const d = c.tex_store.evalFloat(c.disp_tex_id, &tctx);
        c.p[3 * idx + 0] += d * c.n[3 * idx + 0];
        c.p[3 * idx + 1] += d * c.n[3 * idx + 1];
        c.p[3 * idx + 2] += d * c.n[3 * idx + 2];
    }
}

fn sceneDispEvalFn(p: []Float, n_opt: ?[]const Float, uv_opt: ?[]const Float, n_verts: i32, raw: ?*anyopaque) void {
    const c: *const DispCbCtx = @ptrCast(@alignCast(raw orelse return));
    const n = n_opt orelse return;
    const uv = uv_opt orelse return;
    if (n_verts <= 0 or c.disp_tex_id < 0) return;
    const nv: usize = @intCast(n_verts);
    const pctx = DispVertParCtx{
        .p = p,
        .n = n,
        .uv = uv,
        .tex_store = c.tex_store,
        .disp_tex_id = c.disp_tex_id,
    };
    if (nv >= 1024 and thread.getNumThreads() > 1) {
        thread.parallelFor(nv, 256, &pctx, dispVertWorker);
    } else {
        dispVertWorker(&pctx, 0, nv);
    }
}

fn resolveShapeMaterial(b: *const SceneBuilder, sh: *const PendingShape) i32 {
    if (sh.named_mat) |nm| {
        if (nm.len > 0) {
            if (b.named_mat_map.get(nm)) |mid| return mid;
            b.warn(sh.loc, "named material \"{s}\" not found, using default", .{nm});
            return 0;
        }
    }
    if (sh.mat_pending_idx >= 0 and @as(usize, @intCast(sh.mat_pending_idx)) < b.pending_mat_to_id.len) {
        return b.pending_mat_to_id[@intCast(sh.mat_pending_idx)];
    }
    return 0;
}

fn resolveShapeMedium(b: *const SceneBuilder, name_opt: ?[]const u8) i32 {
    const name = name_opt orelse return -1;
    if (name.len == 0) return -1;
    return b.named_med_map.get(name) orelse -1;
}

// v4's FloatScaledTexture::Create strips unit factors. Classify in creation
// order without rewriting textures shared with materials or other masks.
const AlphaKind = enum { other, zero, one };

fn classifyAreaAlpha(b: *SceneBuilder, ts: *const tex.TextureStore) !void {
    if (b.area_lights.items.len == 0 or b.float_tex_map.count() == 0) return;
    const kinds = try b.arenaAlloc().alloc(AlphaKind, ts.float_texs.items.len);
    for (ts.float_texs.items, 0..) |*t, i| {
        kinds[i] = switch (t.*) {
            .constant => |v| if (v == 0) .zero else if (v == 1) .one else .other,
            else => .other,
        };
    }
    for (b.texs.items) |*pt| {
        if (pt.float_id < 0) continue;
        const id: usize = @intCast(pt.float_id);
        switch (ts.float_texs.items[id]) {
            .constant => {
                // Missing images and unsupported textures use a black fallback.
                if (!std.mem.eql(u8, pt.texname, "constant")) kinds[id] = .other;
            },
            .scale => |sc| {
                const left = kinds[@intCast(sc.tex_a)];
                const right = kinds[@intCast(sc.tex_b)];
                kinds[id] = if (left == .one) right else if (right == .one) left else .other;
            },
            else => {},
        }
    }
    b.area_alpha = kinds;
}

const AlphaResolveResult = struct {
    tex_id: i32 = -1,
    const_zero: bool = false,
};

fn resolveShapeAlpha(b: *const SceneBuilder, ts: *tex.TextureStore, sh: *const PendingShape) !AlphaResolveResult {
    if (sh.alpha_tex_name) |tname| {
        if (tname.len > 0) {
            if (b.float_tex_map.get(tname)) |tid| return .{
                .tex_id = tid,
                .const_zero = b.area_alpha.len != 0 and b.area_alpha[@intCast(tid)] == .zero,
            };
            b.warn(sh.loc, "alpha texture \"{s}\" not found", .{tname});
            return .{};
        }
    }
    if (sh.has_const_alpha) {
        const tid = try ts.addFloatConstant(b.allocator, sh.const_alpha);
        return .{ .tex_id = tid, .const_zero = sh.const_alpha == 0.0 };
    }
    return .{};
}

const TriXformParCtx = struct {
    src_p: []const Float,
    src_n: ?[]const Float,
    dst_p: []Vec3,
    dst_n: ?[]Vec3,
    xf: Transform,
    reverse_orientation: bool,
};

fn triXformWorker(c: *const TriXformParCtx, start: usize, end: usize) void {
    const xf = &c.xf;
    for (start..end) |idx| {
        const po = Vec3.init(c.src_p[3 * idx + 0], c.src_p[3 * idx + 1], c.src_p[3 * idx + 2]);
        c.dst_p[idx] = xf.applyPoint(po);
    }
    if (c.dst_n) |dn| {
        if (c.src_n) |sn| {
            for (start..end) |idx| {
                const no = Vec3.init(sn[3 * idx + 0], sn[3 * idx + 1], sn[3 * idx + 2]);
                var nw = xf.applyNormal(no);
                if (c.reverse_orientation) nw = nw.neg();
                dn[idx] = nw;
            }
        }
    }
}

/// Fast TriQuadMesh -> TriangleMesh conversion with parallel vertex/normal transform
/// (for large meshes >= 16k verts) and safe i32 index slice stealing when `steal && n_quads == 0`.
/// Always allocates properly typed `[]Vec3`/`[]Vec2` slices for allocator safety in Zig.
fn trimeshFromTriQuadFast(
    allocator: std.mem.Allocator,
    tq: *codec.TriQuadMesh,
    steal_indices: bool,
    xf: *const Transform,
    rev: bool,
) !?*shapes.TriangleMesh {
    if (tq.n_verts <= 0 or tq.n_tris <= 0 or tq.p.len == 0 or tq.tri_indices.len == 0) return null;
    const nv: usize = @intCast(tq.n_verts);
    const nt: usize = @intCast(tq.n_tris);

    const mesh = try allocator.create(shapes.TriangleMesh);
    mesh.* = .{
        .n_verts = tq.n_verts,
        .n_tris = tq.n_tris,
        .reverse_orientation = rev,
        .transform_swaps_handedness = xf.swaps_handedness,
    };
    errdefer {
        mesh.deinit(allocator);
        allocator.destroy(mesh);
    }

    mesh.p = try allocator.alloc(Vec3, nv);
    if (steal_indices and tq.n_quads == 0) {
        mesh.indices = tq.tri_indices;
        tq.tri_indices = &.{};
        if (tq.tri_face_indices) |tfi| {
            mesh.face_indices = tfi;
            tq.tri_face_indices = null;
        }
        tq.n_tris = 0;
    } else {
        mesh.indices = try allocator.dupe(i32, tq.tri_indices[0 .. nt * 3]);
        if (tq.tri_face_indices) |tfi| {
            mesh.face_indices = try allocator.dupe(i32, tfi[0..nt]);
        }
    }

    if (tq.n != null) {
        mesh.n = try allocator.alloc(Vec3, nv);
    }
    if (tq.uv) |src_uv| {
        const uvs = try allocator.alloc(Vec2, nv);
        for (0..nv) |idx| uvs[idx] = Vec2.init(src_uv[2 * idx + 0], src_uv[2 * idx + 1]);
        mesh.uv = uvs;
    }

    const pctx = TriXformParCtx{
        .src_p = tq.p,
        .src_n = tq.n,
        .dst_p = mesh.p,
        .dst_n = mesh.n,
        .xf = xf.*,
        .reverse_orientation = rev,
    };
    if (nv >= 16384 and thread.getNumThreads() > 1) {
        thread.parallelFor(nv, 4096, &pctx, triXformWorker);
    } else {
        triXformWorker(&pctx, 0, nv);
    }

    return mesh;
}

fn materializeTrimeshIntoBvh(
    b: *const SceneBuilder,
    s: *Scene,
    bvh_b: *bvh.BVHBuilder,
    ms: *MeshStoreVec,
    lv_opt: ?*std.ArrayList(lights.Light),
    mesh: *shapes.TriangleMesh,
    mat_id: i32,
    area_light_idx: i32,
    med_in: i32,
    med_out: i32,
    alpha_id: i32,
    alpha_const_zero: bool,
    xf: Transform,
    is_in_proto: bool,
) !void {
    const alloc = b.allocator;
    if (mesh.n_tris <= 0) {
        destroySceneMesh(alloc, mesh);
        return;
    }
    ms.tris.append(alloc, mesh) catch |err| {
        destroySceneMesh(alloc, mesh);
        return err;
    };
    const first_prim: u32 = @intCast(bvh_b.prim_refs.items.len);
    _ = try bvh_b.addTrimesh(alloc, mesh, mat_id, -1, med_in, med_out, alpha_id);

    if (!is_in_proto and area_light_idx >= 0 and lv_opt != null and !s.materials.isTransparent(mat_id)) {
        const lv = lv_opt.?;
        const pal = &b.area_lights.items[@intCast(area_light_idx)];
        const flip = mesh.reverse_orientation != mesh.transform_swaps_handedness;
        const nt: usize = @intCast(mesh.n_tris);
        for (0..nt) |t_idx| {
            const v0: usize = @intCast(mesh.indices[3 * t_idx + 0]);
            const v1: usize = @intCast(mesh.indices[3 * t_idx + 1]);
            const v2: usize = @intCast(mesh.indices[3 * t_idx + 2]);
            const uv3: ?[3]Vec2 = if (mesh.uv) |uvs| .{ uvs[v0], uvs[v1], uvs[v2] } else null;
            const n3: ?[3]Vec3 = if (mesh.n) |ns| .{ ns[v0], ns[v1], ns[v2] } else null;
            const fi: i32 = if (mesh.face_indices) |fis| fis[t_idx] else 0;
            const ls = lights.LightShape.triangle(mesh.p[v0], mesh.p[v1], mesh.p[v2], uv3, n3, fi, flip);
            const lid = try emitDiffuseAreaLight(b, s, lv, pal, xf, ls, alpha_id, alpha_const_zero, med_out);
            if (lid >= 0) try bvh_b.setPrimAreaLight(alloc, first_prim + @as(u32, @intCast(t_idx)), lid);
        }
    }
}

fn materializeBlpmeshIntoBvh(
    b: *const SceneBuilder,
    s: *Scene,
    bvh_b: *bvh.BVHBuilder,
    ms: *MeshStoreVec,
    lv_opt: ?*std.ArrayList(lights.Light),
    mesh: *shapes.BilinearPatchMesh,
    mat_id: i32,
    area_light_idx: i32,
    med_in: i32,
    med_out: i32,
    alpha_id: i32,
    alpha_const_zero: bool,
    xf: Transform,
    is_in_proto: bool,
) !void {
    const alloc = b.allocator;
    if (mesh.n_patches <= 0) {
        destroySceneMesh(alloc, mesh);
        return;
    }
    ms.blps.append(alloc, mesh) catch |err| {
        destroySceneMesh(alloc, mesh);
        return err;
    };
    const first_prim: u32 = @intCast(bvh_b.prim_refs.items.len);
    _ = try bvh_b.addBlpmesh(alloc, mesh, mat_id, -1, med_in, med_out, alpha_id);

    if (!is_in_proto and area_light_idx >= 0 and lv_opt != null and !s.materials.isTransparent(mat_id)) {
        const lv = lv_opt.?;
        const pal = &b.area_lights.items[@intCast(area_light_idx)];
        const flip = mesh.reverse_orientation != mesh.transform_swaps_handedness;
        const np: usize = @intCast(mesh.n_patches);
        for (0..np) |p_idx| {
            const idx00: usize = @intCast(mesh.indices[4 * p_idx + 0]);
            const idx10: usize = @intCast(mesh.indices[4 * p_idx + 1]);
            const idx01: usize = @intCast(mesh.indices[4 * p_idx + 2]);
            const idx11: usize = @intCast(mesh.indices[4 * p_idx + 3]);
            const uv4: ?[4]Vec2 = if (mesh.uv) |uvs| .{ uvs[idx00], uvs[idx10], uvs[idx01], uvs[idx11] } else null;
            const n4: ?[4]Vec3 = if (mesh.n) |ns| .{ ns[idx00], ns[idx10], ns[idx01], ns[idx11] } else null;
            const fi: i32 = if (mesh.face_indices) |fis| fis[p_idx] else 0;
            var ls = lights.LightShape.blp(mesh.p[idx00], mesh.p[idx10], mesh.p[idx01], mesh.p[idx11], uv4, n4, fi, flip);
            ls.data.blp.emission_distrib = mesh.image_dist;
            const lid = try emitDiffuseAreaLight(b, s, lv, pal, xf, ls, alpha_id, alpha_const_zero, med_out);
            if (lid >= 0) try bvh_b.setPrimAreaLight(alloc, first_prim + @as(u32, @intCast(p_idx)), lid);
        }
    }
}

fn materializeShape(
    b: *SceneBuilder,
    s: *Scene,
    sh: *PendingShape,
    bvh_b: *bvh.BVHBuilder,
    ms: *MeshStoreVec,
    lv_opt: ?*std.ArrayList(lights.Light),
    is_in_proto: bool,
) !void {
    const alloc = b.allocator;
    const mat_id = resolveShapeMaterial(b, sh);
    const med_in = resolveShapeMedium(b, sh.inside_med);
    const med_out = resolveShapeMedium(b, sh.outside_med);
    const alpha_res = try resolveShapeAlpha(b, &s.textures, sh);
    const alpha_id = alpha_res.tex_id;
    const alpha_zero = alpha_res.const_zero;
    const want_area = !is_in_proto and sh.area_light_idx >= 0 and lv_opt != null and !s.materials.isTransparent(mat_id);

    switch (sh.payload) {
        .plymesh => |*pl_pay| {
            if (pl_pay.ply_cache_id < 0 or @as(usize, @intCast(pl_pay.ply_cache_id)) >= b.ply_cache.items.len) return;
            const pe = &b.ply_cache.items[@intCast(pl_pay.ply_cache_id)];
            if (!pe.loaded) return;
            pe.refcount -= 1;
            const last_ply_use = pe.refcount <= 0;

            var disp_mesh = codec.TriQuadMesh{};
            var use_tq: *codec.TriQuadMesh = &pe.mesh;
            var is_disp = false;
            defer if (is_disp) disp_mesh.deinit(alloc);

            if (pl_pay.disp_tex_name) |dname| {
                if (dname.len > 0) {
                    if (b.float_tex_map.get(dname)) |disp_tid| {
                        var dctx = DispCbCtx{
                            .render_from_obj = sh.render_from_obj,
                            .tex_store = &s.textures,
                            .disp_tex_id = disp_tid,
                        };
                        if (ply.displace(alloc, &pe.mesh, sceneDispDistFn, pl_pay.edge_length, sceneDispEvalFn, &dctx)) |dm| {
                            disp_mesh = dm;
                            use_tq = &disp_mesh;
                            is_disp = true;
                            if (last_ply_use) {
                                pe.mesh.deinit(alloc);
                                pe.loaded = false;
                            }
                        } else |_| {
                            b.warn(sh.loc, "displacement failed on PLY \"{s}\", using base mesh", .{pe.path});
                        }
                    } else {
                        b.warn(sh.loc, "displacement texture \"{s}\" not found", .{dname});
                    }
                }
            }

            const can_steal_idx = (use_tq.n_quads == 0) and (is_disp or last_ply_use);
            if (use_tq.n_tris > 0 and use_tq.tri_indices.len > 0) {
                if (try trimeshFromTriQuadFast(alloc, use_tq, can_steal_idx, &sh.render_from_obj, sh.reverse_orientation)) |tm| {
                    try materializeTrimeshIntoBvh(
                        b,
                        s,
                        bvh_b,
                        ms,
                        lv_opt,
                        tm,
                        mat_id,
                        sh.area_light_idx,
                        med_in,
                        med_out,
                        alpha_id,
                        alpha_zero,
                        sh.render_from_obj,
                        is_in_proto,
                    );
                }
            }
            if (use_tq.n_quads > 0 and use_tq.quad_indices.len > 0) {
                const bm = try alloc.create(shapes.BilinearPatchMesh);
                if (shapes.BilinearPatchMesh.fromTriQuad(alloc, use_tq, &sh.render_from_obj, sh.reverse_orientation)) |built| {
                    bm.* = built;
                    try materializeBlpmeshIntoBvh(
                        b,
                        s,
                        bvh_b,
                        ms,
                        lv_opt,
                        bm,
                        mat_id,
                        sh.area_light_idx,
                        med_in,
                        med_out,
                        alpha_id,
                        alpha_zero,
                        sh.render_from_obj,
                        is_in_proto,
                    );
                } else |_| {
                    alloc.destroy(bm);
                }
            }

            if (last_ply_use and pe.loaded) {
                pe.mesh.deinit(alloc);
                pe.loaded = false;
            }
        },
        .trimesh => |*tm_opt| {
            const tm = tm_opt.* orelse return;
            tm_opt.* = null; // transfer ownership to MeshStoreVec/Scene
            try materializeTrimeshIntoBvh(
                b,
                s,
                bvh_b,
                ms,
                lv_opt,
                tm,
                mat_id,
                sh.area_light_idx,
                med_in,
                med_out,
                alpha_id,
                alpha_zero,
                sh.render_from_obj,
                is_in_proto,
            );
        },
        .blpmesh => |*bp| {
            const bm = bp.mesh orelse return;
            if (bp.emiss_raw_img_id >= 0) {
                if (getSceneLightImage(b, s, bp.emiss_raw_img_id)) |eimg| {
                    bm.image_dist = try lights.blpEmissionDistribution(alloc, eimg);
                }
            }
            bp.mesh = null; // transfer ownership
            try materializeBlpmeshIntoBvh(
                b,
                s,
                bvh_b,
                ms,
                lv_opt,
                bm,
                mat_id,
                sh.area_light_idx,
                med_in,
                med_out,
                alpha_id,
                alpha_zero,
                sh.render_from_obj,
                is_in_proto,
            );
        },
        .sphere => |*sph| {
            var lid: i32 = -1;
            if (want_area) {
                const pal = &b.area_lights.items[@intCast(sh.area_light_idx)];
                const ls = lights.LightShape.sphere(
                    sph.render_from_obj,
                    sph.radius,
                    sph.z_min,
                    sph.z_max,
                    vm.degrees(sph.phi_max),
                    sph.reverse_orientation != sph.render_from_obj.swaps_handedness,
                );
                lid = try emitDiffuseAreaLight(b, s, lv_opt.?, pal, sph.render_from_obj, ls, alpha_id, alpha_zero, med_out);
            }
            _ = try bvh_b.addSphere(alloc, sph, mat_id, lid, med_in, med_out, alpha_id);
        },
        .cylinder => |*cyl| {
            var lid: i32 = -1;
            if (want_area) {
                const pal = &b.area_lights.items[@intCast(sh.area_light_idx)];
                const ls = lights.LightShape.cylinder(
                    cyl.render_from_obj,
                    cyl.radius,
                    cyl.z_min,
                    cyl.z_max,
                    vm.degrees(cyl.phi_max),
                    cyl.reverse_orientation != cyl.render_from_obj.swaps_handedness,
                );
                lid = try emitDiffuseAreaLight(b, s, lv_opt.?, pal, cyl.render_from_obj, ls, alpha_id, alpha_zero, med_out);
            }
            _ = try bvh_b.addCylinder(alloc, cyl, mat_id, lid, med_in, med_out, alpha_id);
        },
        .disk => |*dsk| {
            var lid: i32 = -1;
            if (want_area) {
                const pal = &b.area_lights.items[@intCast(sh.area_light_idx)];
                const ls = lights.LightShape.disk(
                    dsk.render_from_obj,
                    dsk.height,
                    dsk.radius,
                    dsk.inner_radius,
                    vm.degrees(dsk.phi_max),
                    dsk.reverse_orientation != dsk.render_from_obj.swaps_handedness,
                );
                lid = try emitDiffuseAreaLight(b, s, lv_opt.?, pal, dsk.render_from_obj, ls, alpha_id, alpha_zero, med_out);
            }
            _ = try bvh_b.addDisk(alloc, dsk, mat_id, lid, med_in, med_out, alpha_id);
        },
        .curve => |*cv| {
            if (cv.count > 0) {
                const start_u: usize = @intCast(cv.offset);
                const end_u: usize = start_u + @as(usize, @intCast(cv.count));
                _ = try bvh_b.addCurvesXf(alloc, b.pending_curves.items[start_u..end_u], sh.render_from_obj, mat_id, -1, med_in, med_out, alpha_id);
                cv.count = 0;
            }
        },
    }
}

/// Drops render-space `TriangleMesh.p` on meshes whose triangles are fully packed in BVH Tri8
/// blocks and not referenced by area lights or generic leaves (`compact_meshes` / Vertex Drop).
fn releasePackedPositions(allocator: std.mem.Allocator, bvh_tree: *const bvh.BVH) void {
    for (0..bvh_tree.trimeshes.len) |idx| {
        if (bvh_tree.canDropMeshPositions(idx)) {
            @constCast(bvh_tree.trimeshes[idx]).dropPositions(allocator);
        }
    }
}

const BlasBuildJob = struct {
    builder: bvh.BVHBuilder = bvh.BVHBuilder.init(),
    blas: ?*bvh.BVH = null,
    proto_idx: usize = 0,
};

fn parseBvhBuildOptions(pl: *const ParamList) bvh.BuildOptions {
    var opts = bvh.BuildOptions{};
    const sm = pl.getOneString("splitmethod", "sah");
    if (std.mem.eql(u8, sm, "middle")) {
        opts.split_method = .middle;
    } else if (std.mem.eql(u8, sm, "equal")) {
        opts.split_method = .equal;
    } else if (std.mem.eql(u8, sm, "hlbvh")) {
        opts.split_method = .hlbvh;
    } else {
        opts.split_method = .sah;
    }
    const mp = pl.getOneInt("maxnodeprims", 0);
    if (mp > 0) opts.max_prims_in_node = @intCast(mp);
    return opts;
}

fn parseKdTreeOptions(pl: *const ParamList) bvh.KdTreeOptions {
    return .{
        .isect_cost = pl.getOneInt("intersectcost", 5),
        .traversal_cost = pl.getOneInt("traversalcost", 1),
        .empty_bonus = pl.getOneFloat("emptybonus", 0.5),
        .max_prims = @intCast(@max(1, pl.getOneInt("maxprims", 1))),
        .max_depth = pl.getOneInt("maxdepth", -1),
    };
}

fn addInstances(b: *SceneBuilder, builder: *bvh.BVHBuilder, instances: []const PendingInstance) !i64 {
    var valid_instances: i64 = 0;
    for (instances) |*pi| {
        if (pi.proto_idx < 0 or @as(usize, @intCast(pi.proto_idx)) >= b.protos.items.len) continue;
        const blas = b.protos.items[@intCast(pi.proto_idx)].blas orelse continue;
        if (blas.isEmpty()) continue;
        const inst = bvh.BVHInstance{
            .blas = blas,
            .render_from_obj = pi.render_from_obj,
            .anim_render_from_obj = pi.anim_render_from_obj,
            .material_override = -1,
            .area_light_override = -1,
            .medium_inside = -1,
            .medium_outside = -1,
            .has_medium_override = false,
            .is_animated = pi.is_animated,
        };
        _ = try builder.addInstance(b.allocator, &inst);
        valid_instances += 1;
    }
    return valid_instances;
}

fn buildGeometryAndLights(b: *SceneBuilder, s: *Scene) !void {
    try classifyAreaAlpha(b, &s.textures);
    const alloc = b.allocator;

    var ms = MeshStoreVec{};
    errdefer ms.deinitAll(alloc);

    var lv: std.ArrayList(lights.Light) = .empty;
    errdefer {
        for (lv.items) |*l| l.deinit(alloc);
        lv.deinit(alloc);
    }

    var blas_vec: std.ArrayList(*bvh.BVH) = .empty;
    errdefer {
        for (blas_vec.items) |blas| {
            blas.deinit(alloc);
            alloc.destroy(blas);
        }
        blas_vec.deinit(alloc);
    }

    const eff_accel: []const u8 = if (b.opts.accelerator_override) |ovr|
        (if (ovr.len > 0) ovr else if (b.accel_name.len > 0) b.accel_name else "bvh")
    else if (b.accel_name.len > 0)
        b.accel_name
    else
        "bvh";
    const use_kdtree = std.mem.eql(u8, eff_accel, "kdtree");
    const bvh_opts = if (!use_kdtree) parseBvhBuildOptions(&b.accel_params) else bvh.BuildOptions{};

    // BVHAggregate uses singleton binary leaves for prototypes and animated
    // shapes. World accelerator parameters would change coincident hit order.
    const prototype_opts = bvh.BuildOptions{ .max_prims_in_node = 1 };

    // 1. Prototype BLAS builds (giant serially with full inner parallelism; small in parallel)
    var blas_bvh_sec: f64 = 0.0;
    // Object definitions with animated shapes depend on the leaf BLASes.
    var needs_parent_pass = false;
    for ([_]bool{ false, true }) |parent_pass| {
        if (parent_pass and !needs_parent_pass) break;
        var small_jobs: std.ArrayList(BlasBuildJob) = .empty;
        defer {
            for (small_jobs.items) |*j| {
                j.builder.deinit(alloc);
                if (j.blas) |bl| {
                    bl.deinit(alloc);
                    alloc.destroy(bl);
                }
            }
            small_jobs.deinit(alloc);
        }

        for (b.protos.items, 0..) |*pr, p_idx| {
            const has_children = pr.children.items.len > 0;
            if (has_children) needs_parent_pass = true;
            if (has_children != parent_pass or (!has_children and pr.shapes.items.len == 0)) continue;

            var is_giant = false;
            var est_prims: u64 = 0;
            for (pr.shapes.items) |*sh| {
                switch (sh.payload) {
                    .plymesh => |pl_pay| {
                        if (pl_pay.disp_tex_name != null and pl_pay.disp_tex_name.?.len > 0) {
                            is_giant = true;
                            break;
                        }
                        if (pl_pay.ply_cache_id >= 0 and @as(usize, @intCast(pl_pay.ply_cache_id)) < b.ply_cache.items.len) {
                            const pe = &b.ply_cache.items[@intCast(pl_pay.ply_cache_id)];
                            if (pe.loaded) {
                                est_prims += @as(u64, @intCast(@max(0, pe.mesh.n_tris))) +
                                    @as(u64, @intCast(@max(0, pe.mesh.n_quads)));
                            }
                        }
                    },
                    .trimesh => |tm_opt| {
                        if (tm_opt) |tm| est_prims += @intCast(@max(0, tm.n_tris));
                    },
                    .blpmesh => |bp| {
                        if (bp.mesh) |bm| est_prims += @intCast(@max(0, bm.n_patches));
                    },
                    .curve => |cv| {
                        est_prims += @as(u64, cv.count) * 8;
                    },
                    else => est_prims += 1,
                }
                if (est_prims >= 32768) {
                    is_giant = true;
                    break;
                }
            }

            if (is_giant) {
                var gb = bvh.BVHBuilder.init();
                defer gb.deinit(alloc);
                for (pr.shapes.items) |*sh| {
                    try materializeShape(b, s, sh, &gb, &ms, null, true);
                }
                _ = try addInstances(b, &gb, pr.children.items);
                SceneBuilder.freeUnclaimedShapes(alloc, &pr.shapes);

                if (gb.prim_refs.items.len > 0) {
                    const tg0 = thread.monotonicSeconds();
                    const blas = try alloc.create(bvh.BVH);
                    errdefer alloc.destroy(blas);
                    blas.* = try gb.buildConsumeWithOptions(alloc, prototype_opts);
                    blas_bvh_sec += thread.monotonicSeconds() - tg0;
                    if (!blas.isEmpty()) {
                        if (b.opts.compact_meshes) releasePackedPositions(alloc, blas);
                        pr.blas = blas;
                        try blas_vec.append(alloc, blas);
                    } else {
                        blas.deinit(alloc);
                        alloc.destroy(blas);
                    }
                }
            } else {
                var job = BlasBuildJob{ .proto_idx = p_idx };
                errdefer job.builder.deinit(alloc);
                for (pr.shapes.items) |*sh| {
                    try materializeShape(b, s, sh, &job.builder, &ms, null, true);
                }
                _ = try addInstances(b, &job.builder, pr.children.items);
                SceneBuilder.freeUnclaimedShapes(alloc, &pr.shapes);
                try small_jobs.append(alloc, job);
            }
        }

        if (small_jobs.items.len > 0) {
            const ts0 = thread.monotonicSeconds();
            const BlasParCtx = struct {
                alloc: std.mem.Allocator,
                jobs: []BlasBuildJob,
                opts: bvh.BuildOptions,
            };
            const pctx = BlasParCtx{ .alloc = alloc, .jobs = small_jobs.items, .opts = prototype_opts };
            thread.parallelFor(small_jobs.items.len, 1, pctx, struct {
                fn work(c: BlasParCtx, start: usize, end: usize) void {
                    for (start..end) |idx| {
                        const j = &c.jobs[idx];
                        if (j.builder.prim_refs.items.len > 0) {
                            const blas = c.alloc.create(bvh.BVH) catch continue;
                            if (j.builder.buildConsumeWithOptions(c.alloc, c.opts)) |built| {
                                blas.* = built;
                                j.blas = blas;
                            } else |_| {
                                c.alloc.destroy(blas);
                            }
                        }
                        j.builder.deinit(c.alloc);
                    }
                }
            }.work);
            blas_bvh_sec += thread.monotonicSeconds() - ts0;

            for (small_jobs.items) |*j| {
                if (j.blas) |blas| {
                    j.blas = null; // transfer ownership
                    if (!blas.isEmpty()) {
                        if (b.opts.compact_meshes) releasePackedPositions(alloc, blas);
                        b.protos.items[j.proto_idx].blas = blas;
                        try blas_vec.append(alloc, blas);
                    } else {
                        blas.deinit(alloc);
                        alloc.destroy(blas);
                    }
                }
            }
        }
    }

    // 2. Materialize all world shapes + area lights into TLAS builder
    var tlas_b = bvh.BVHBuilder.init();
    defer tlas_b.deinit(alloc);

    const n_world_shapes_saved: i64 = @intCast(b.world_shapes.items.len);
    for (b.world_shapes.items) |*sh| {
        try materializeShape(b, s, sh, &tlas_b, &ms, &lv, false);
    }

    // 3. Add all ObjectInstances referencing non-empty BLASes to TLAS
    const valid_instances = try addInstances(b, &tlas_b, b.instances.items);

    // Free temporary parse buffers immediately BEFORE TLAS build to minimize peak RSS
    SceneBuilder.freeUnclaimedShapes(alloc, &b.world_shapes);
    b.pending_curves.deinit(alloc);
    b.pending_curves = .empty;
    for (b.ply_cache.items) |*pe| {
        if (pe.loaded) {
            pe.mesh.deinit(alloc);
            pe.loaded = false;
        }
    }

    // 4. Build top-level Accelerator (CWBVH8 BVH or SAH KdTree)
    const t_tlas0 = thread.monotonicSeconds();
    if (use_kdtree) {
        const kd_opts = parseKdTreeOptions(&b.accel_params);
        s.accel = .{ .kdtree = try tlas_b.buildKdTreeConsume(alloc, kd_opts) };
    } else {
        var root_bvh = try tlas_b.buildConsumeWithOptions(alloc, bvh_opts);
        if (b.opts.compact_meshes) releasePackedPositions(alloc, &root_bvh);
        s.accel = .{ .bvh = root_bvh };
    }
    const t_tlas1 = thread.monotonicSeconds();

    s.bvh_time_sec = blas_bvh_sec + (t_tlas1 - t_tlas0);
    s.bounds = s.accel.bounds();
    s.blas_list = try blas_vec.toOwnedSlice(alloc);
    s.tri_meshes = try ms.tris.toOwnedSlice(alloc);
    s.blp_meshes = try ms.blps.toOwnedSlice(alloc);
    s.n_shapes = n_world_shapes_saved;
    s.n_instances = valid_instances;

    // 5. Build non-area lights, preprocess with final scene bounds & build LightSampler
    try buildNonAreaLights(b, s, &lv);
    s.lights = try lv.toOwnedSlice(alloc);

    if (s.lights.len > 0) {
        var inf_list: std.ArrayList(i32) = .empty;
        errdefer inf_list.deinit(alloc);
        for (s.lights, 0..) |*l, idx| {
            l.preprocess(s.bounds);
            if (l.lightType() == .infinite) {
                try inf_list.append(alloc, @intCast(idx));
            }
        }
        s.infinite_lights = try inf_list.toOwnedSlice(alloc);
        s.light_sampler = try lights.LightSampler.init(alloc, s.integrator.light_sampler_kind, s.lights);
    }
}

// ============================================================================
// 12. Phase 2: Pure-Interface Flagging & Ray-Differential Pre-Analysis
// ============================================================================

fn floatTexNeedsDiffs(ts: *const tex.TextureStore, id: i32, depth: u32) bool {
    if (id < 0) return false;
    const idx: usize = @intCast(id);
    if (idx >= ts.float_texs.items.len) return false;
    if (depth > 16) return true;
    return switch (ts.float_texs.items[idx]) {
        .constant => false,
        .scale => |sc| floatTexNeedsDiffs(ts, sc.tex_a, depth + 1) or floatTexNeedsDiffs(ts, sc.tex_b, depth + 1),
        .mix => |mx| floatTexNeedsDiffs(ts, mx.tex1, depth + 1) or floatTexNeedsDiffs(ts, mx.tex2, depth + 1) or floatTexNeedsDiffs(ts, mx.amount, depth + 1),
        .direction_mix => |dm| floatTexNeedsDiffs(ts, dm.tex1, depth + 1) or floatTexNeedsDiffs(ts, dm.tex2, depth + 1),
        else => true,
    };
}

fn specTexNeedsDiffs(ts: *const tex.TextureStore, id: i32, depth: u32) bool {
    if (id < 0) return false;
    const idx: usize = @intCast(id);
    if (idx >= ts.spec_texs.items.len) return false;
    if (depth > 16) return true;
    return switch (ts.spec_texs.items[idx]) {
        .constant => false,
        .scale => |sc| floatTexNeedsDiffs(ts, sc.scale_float_id, depth + 1) or specTexNeedsDiffs(ts, sc.spec_tex_id, depth + 1),
        .mix => |mx| specTexNeedsDiffs(ts, mx.tex1, depth + 1) or specTexNeedsDiffs(ts, mx.tex2, depth + 1) or floatTexNeedsDiffs(ts, mx.amount, depth + 1),
        .direction_mix => |dm| specTexNeedsDiffs(ts, dm.tex1, depth + 1) or specTexNeedsDiffs(ts, dm.tex2, depth + 1),
        else => true,
    };
}

fn computeMaterialDiffFlags(ms: *const material.MaterialStore, ts: *const tex.TextureStore, mat_id: i32, depth: u32) u8 {
    const mat = ms.get(mat_id) orelse return 0;
    if (depth > 16) return mat_diff_flag_needs_diffs | mat_diff_flag_specular_prop;

    if (mat.data == .none) return 0;
    if (mat.data == .mix) {
        const mx = mat.data.mix;
        var f: u8 = if (floatTexNeedsDiffs(ts, mx.amount_tex, 0)) mat_diff_flag_needs_diffs else 0;
        f |= computeMaterialDiffFlags(ms, ts, mx.mat_id[0], depth + 1);
        f |= computeMaterialDiffFlags(ms, ts, mx.mat_id[1], depth + 1);
        return f;
    }

    var flags: u8 = 0;
    if (mat.normal_map_id >= 0 or mat.bump_tex_id >= 0 or mat.displacement_tex_id >= 0) {
        flags |= mat_diff_flag_needs_diffs;
    }

    switch (mat.data) {
        .diffuse => |d| {
            if (specTexNeedsDiffs(ts, d.reflectance_tex, 0)) flags |= mat_diff_flag_needs_diffs;
        },
        .diffuse_transmission => |dt| {
            if (specTexNeedsDiffs(ts, dt.reflectance_tex, 0) or specTexNeedsDiffs(ts, dt.transmittance_tex, 0))
                flags |= mat_diff_flag_needs_diffs;
        },
        .conductor => |c| {
            if (specTexNeedsDiffs(ts, c.eta_tex, 0) or
                specTexNeedsDiffs(ts, c.k_tex, 0) or
                specTexNeedsDiffs(ts, c.reflectance_tex, 0) or
                floatTexNeedsDiffs(ts, c.uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, c.vroughness_tex, 0))
            {
                flags |= mat_diff_flag_needs_diffs;
            }
            if (!c.baked_tr_valid or c.baked_tr.isSmooth()) flags |= mat_diff_flag_specular_prop;
        },
        .dielectric => |d| {
            if (floatTexNeedsDiffs(ts, d.uroughness_tex, 0) or floatTexNeedsDiffs(ts, d.vroughness_tex, 0))
                flags |= mat_diff_flag_needs_diffs;
            if (!d.baked_tr_valid or d.baked_tr.isSmooth()) flags |= mat_diff_flag_specular_prop;
        },
        .thin_dielectric => {
            flags |= mat_diff_flag_specular_prop;
        },
        .coated_diffuse => |cd| {
            if (specTexNeedsDiffs(ts, cd.reflectance_tex, 0) or
                floatTexNeedsDiffs(ts, cd.uroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cd.vroughness_tex, 0) or
                floatTexNeedsDiffs(ts, cd.thickness_tex, 0) or
                specTexNeedsDiffs(ts, cd.albedo_tex, 0) or
                floatTexNeedsDiffs(ts, cd.g_tex, 0))
            {
                flags |= mat_diff_flag_needs_diffs;
            }
            if (!cd.baked_tr_valid or cd.baked_tr.isSmooth()) flags |= mat_diff_flag_specular_prop;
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
                flags |= mat_diff_flag_needs_diffs;
            }
            if (!cc.baked_if_tr_valid or cc.baked_if_tr.isSmooth()) flags |= mat_diff_flag_specular_prop;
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
                flags |= mat_diff_flag_needs_diffs;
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
                flags |= mat_diff_flag_needs_diffs;
            }
            if (!sub.baked_tr_valid or sub.baked_tr.isSmooth()) flags |= mat_diff_flag_specular_prop;
        },
        else => {},
    }
    return flags;
}

fn markPureInterfaceGroups(groups: []bvh.ShapeGroup, ms: *const material.MaterialStore) bool {
    var has_any_interface = false;
    for (groups) |*g| {
        if (g.shape_kind == .instance) continue;
        const is_trans = (g.material_id < 0 or ms.isTransparent(g.material_id));
        if (is_trans) has_any_interface = true;
        if (g.area_light_id < 0 and g.alpha_tex_id < 0 and is_trans) {
            g.flags |= bvh.shape_group_flag_pure_interface;
        }
    }
    return has_any_interface;
}

fn finalizeSceneAnalysis(s: *Scene) !void {
    s.materials.bake(&s.textures);

    // 1. Mark pure-interface ShapeGroups on TLAS & all BLASes
    var has_iface = switch (s.accel) {
        .bvh => |*b| markPureInterfaceGroups(b.groups, &s.materials),
        .kdtree => |*k| markPureInterfaceGroups(k.groups, &s.materials),
    };
    for (s.blas_list) |blas| {
        if (markPureInterfaceGroups(blas.groups, &s.materials)) has_iface = true;
    }
    s.has_interface_surfaces = has_iface;

    // 2. Ray-differential skip pre-analysis across all materials
    const n_mats = s.materials.materials.items.len;
    if (n_mats > 0) {
        s.mat_diff_flags = try s.allocator.alloc(u8, n_mats);
        var any_needs = false;
        for (0..n_mats) |idx| {
            const fl = computeMaterialDiffFlags(&s.materials, &s.textures, @intCast(idx), 0);
            s.mat_diff_flags[idx] = fl;
            if ((fl & mat_diff_flag_needs_diffs) != 0) any_needs = true;
        }
        s.has_textures_or_bump = any_needs;
        // GBufferFilm computes dpdx/dpdy differentials even when no material is textured
        s.needs_ray_diffs = any_needs or (s.film.kind == .gbuffer);
    } else {
        s.has_textures_or_bump = false;
        s.needs_ray_diffs = (s.film.kind == .gbuffer);
    }
}

// ============================================================================
// 13. Public Scene Loading Entrypoints
// ============================================================================

fn ensureThreadPool(opts: SceneOverrides) void {
    if (opts.n_threads > 0) {
        thread.setNumThreads(@intCast(opts.n_threads));
    } else if (thread.getNumThreads() <= 1 and thread.getCpuCount() > 1) {
        thread.setNumThreads(0);
    }
}

fn finalizeBuilderIntoScene(
    b: *SceneBuilder,
    parse_sec: f64,
    out_err: ?*ParseError,
) LoadError!Scene {
    const t_build0 = thread.monotonicSeconds();
    const alloc = b.allocator;

    var s = Scene{
        .allocator = alloc,
        .color_space = spec.getColorSpace(.srgb),
    };
    errdefer s.deinit();

    s.render_from_world = b.render_from_world;
    s.world_from_render = b.world_from_render;
    s.disable_pixel_jitter = b.disable_pixel_jitter;
    s.disable_wavelength_jitter = b.disable_wavelength_jitter;
    s.disable_texture_filtering = b.disable_texture_filtering;
    s.disable_image_textures = b.disable_image_textures;
    s.force_diffuse = b.force_diffuse;
    s.use_wavefront = b.use_wavefront;
    s.compact_meshes = b.opts.compact_meshes;
    s.quick = b.opts.quick;
    s.pixel_stats = b.opts.pixel_stats;
    s.record_pixel_statistics = b.opts.record_pixel_statistics;
    s.fullscreen = b.opts.fullscreen;
    s.pixel_material_override = b.opts.pixel_material_override;
    s.parse_time_sec = parse_sec;

    if (b.opts.mse_reference_image) |p| {
        if (p.len > 0) s.mse_reference_image = try alloc.dupe(u8, p);
    }
    if (b.opts.mse_reference_out) |p| {
        if (p.len > 0) s.mse_reference_out = try alloc.dupe(u8, p);
    }
    if (b.opts.display_server) |p| {
        if (p.len > 0) s.display_server = try alloc.dupe(u8, p);
    }

    buildFilmSamplerIntegrator(b, &s) catch |err| {
        if (out_err) |oe| {
            if (b.err.has_error)
                oe.copyFrom(&b.err)
            else
                oe.setError(.{}, "failed to initialize film/sampler/integrator ({s})", .{@errorName(err)});
        }
        return if (err == error.OutOfMemory) LoadError.OutOfMemory else LoadError.InvalidScene;
    };

    loadAllAssetsParallel(b, &s) catch |err| {
        if (out_err) |oe| oe.setError(.{}, "failed to load scene assets ({s})", .{@errorName(err)});
        return if (err == error.OutOfMemory) LoadError.OutOfMemory else LoadError.InvalidScene;
    };
    // Report failures in scene order after all mesh workers have joined.
    for (b.ply_cache.items) |pe| {
        if (pe.load_error) |err| {
            if (out_err) |oe| oe.setError(pe.loc, "Could not read PLY file \"{s}\" ({s}).", .{ pe.path, @errorName(err) });
            return if (err == error.OutOfMemory) LoadError.OutOfMemory else LoadError.InvalidScene;
        }
        if (pe.mesh.n_tris == 0 and pe.mesh.n_quads == 0) {
            if (out_err) |oe| oe.setError(pe.loc, "PLY file \"{s}\" contains no triangles or quads.", .{pe.path});
            return LoadError.InvalidScene;
        }
    }
    for (b.raw_imgs.items) |img| {
        if (img.emission_loc) |loc| {
            if (!img.loaded) {
                if (out_err) |oe| oe.setError(loc, "Could not read emissionfilename \"{s}\".", .{img.path});
                return LoadError.InvalidScene;
            }
        }
    }
    transferLightImagesToScene(b, &s) catch return LoadError.OutOfMemory;
    buildAllTextures(b, &s) catch return LoadError.OutOfMemory;
    buildAllMaterials(b, &s) catch return LoadError.OutOfMemory;
    buildAllMedia(b, &s) catch |err| {
        if (out_err) |oe| {
            if (b.err.has_error)
                oe.copyFrom(&b.err)
            else
                oe.setError(.{}, "failed to build participating media ({s})", .{@errorName(err)});
        }
        return if (err == error.OutOfMemory) LoadError.OutOfMemory else LoadError.InvalidScene;
    };
    buildCamera(b, &s) catch |err| {
        if (out_err) |oe| {
            if (b.err.has_error)
                oe.copyFrom(&b.err)
            else
                oe.setError(b.cam_loc, "failed to initialize camera ({s})", .{@errorName(err)});
        }
        return if (err == error.OutOfMemory) LoadError.OutOfMemory else LoadError.InvalidScene;
    };
    s.film.camera_metadata = s.camera.metadata(s.render_from_world);
    buildGeometryAndLights(b, &s) catch |err| {
        if (out_err) |oe| oe.setError(.{}, "failed to build scene geometry / accelerator ({s})", .{@errorName(err)});
        return if (err == error.OutOfMemory) LoadError.OutOfMemory else LoadError.InvalidScene;
    };
    finalizeSceneAnalysis(&s) catch return LoadError.OutOfMemory;

    s.build_time_sec = thread.monotonicSeconds() - t_build0;
    return s;
}

/// Load and build a complete `Scene` from one or more `.pbrt` files (empty slice reads stdin `"-"`).
pub fn loadScene(
    allocator: std.mem.Allocator,
    filenames: []const []const u8,
    opts: SceneOverrides,
    out_err: ?*ParseError,
) LoadError!Scene {
    if (out_err) |oe| oe.reset();
    ensureThreadPool(opts);

    const first_path: []const u8 = if (filenames.len > 0) filenames[0] else "-";
    const root_dir = pathDirnameAlloc(allocator, first_path) catch return LoadError.OutOfMemory;
    defer allocator.free(root_dir);

    var b = SceneBuilder.init(allocator, root_dir, opts) catch return LoadError.OutOfMemory;
    defer b.deinit();

    var target = setupParserTarget(&b);
    b.active_target = &target;

    const t0 = thread.monotonicSeconds();
    var perr: ParseError = .{};
    const parsed = parser.parseFiles(allocator, filenames, &target, &perr);
    const parse_sec = thread.monotonicSeconds() - t0;

    if (!parsed or b.had_error) {
        if (out_err) |oe| {
            if (b.err.has_error) {
                oe.copyFrom(&b.err);
            } else if (perr.has_error) {
                oe.copyFrom(&perr);
            } else {
                oe.setError(.{ .filename = first_path }, "scene parse failed", .{});
            }
        }
        return LoadError.ParseFailed;
    }

    return finalizeBuilderIntoScene(&b, parse_sec, out_err);
}

/// Convenience wrapper to load and build a `Scene` from a single `.pbrt` file path.
pub fn loadSceneFile(
    allocator: std.mem.Allocator,
    path: []const u8,
    opts: SceneOverrides,
    out_err: ?*ParseError,
) LoadError!Scene {
    const single = [_][]const u8{path};
    return loadScene(allocator, &single, opts, out_err);
}

/// Load and build a complete `Scene` directly from an in-memory `.pbrt` source string.
pub fn loadSceneString(
    allocator: std.mem.Allocator,
    src: []const u8,
    filename: []const u8,
    opts: SceneOverrides,
    out_err: ?*ParseError,
) LoadError!Scene {
    if (out_err) |oe| oe.reset();
    ensureThreadPool(opts);

    const eff_name = if (filename.len > 0) filename else "<string>";
    const root_dir = pathDirnameAlloc(allocator, eff_name) catch return LoadError.OutOfMemory;
    defer allocator.free(root_dir);

    var b = SceneBuilder.init(allocator, root_dir, opts) catch return LoadError.OutOfMemory;
    defer b.deinit();

    var target = setupParserTarget(&b);
    b.active_target = &target;

    const t0 = thread.monotonicSeconds();
    var perr: ParseError = .{};
    const parsed = parser.parseString(allocator, src, eff_name, &target, &perr);
    const parse_sec = thread.monotonicSeconds() - t0;

    if (!parsed or b.had_error) {
        if (out_err) |oe| {
            if (b.err.has_error) {
                oe.copyFrom(&b.err);
            } else if (perr.has_error) {
                oe.copyFrom(&perr);
            } else {
                oe.setError(.{ .filename = eff_name }, "scene parse failed", .{});
            }
        }
        return LoadError.ParseFailed;
    }

    return finalizeBuilderIntoScene(&b, parse_sec, out_err);
}

// ============================================================================
// 14. Comprehensive Unit Tests (FP32 & FP64, Zero-Leak via std.testing.allocator)
// ============================================================================

const test_scene_full =
    \\Option "rendercoordsys" "world"
    \\LookAt 0 0 -6  0 0 0  0 1 0
    \\Camera "perspective" "float fov" [ 45 ]
    \\PixelFilter "mitchell" "float xradius" [ 2 ] "float yradius" [ 2 ]
    \\Film "rgb"
    \\    "integer xresolution" [ 64 ]
    \\    "integer yresolution" [ 48 ]
    \\    "string filename" "test_out.exr"
    \\Sampler "zsobol" "integer pixelsamples" [ 8 ]
    \\Integrator "volpath" "integer maxdepth" [ 7 ] "string lightsampler" "bvh" "bool regularize" true
    \\Accelerator "bvh" "string splitmethod" "sah"
    \\
    \\WorldBegin
    \\
    \\# Participating medium
    \\MakeNamedMedium "fog" "string type" "homogeneous"
    \\    "rgb sigma_a" [ 0.05 0.05 0.05 ]
    \\    "rgb sigma_s" [ 0.15 0.15 0.15 ]
    \\    "float scale" [ 1.0 ]
    \\    "float g" [ 0.2 ]
    \\
    \\# Procedural textures
    \\Texture "checker_tex" "spectrum" "checkerboard"
    \\    "rgb tex1" [ 0.8 0.2 0.2 ]
    \\    "rgb tex2" [ 0.2 0.2 0.8 ]
    \\    "float uscale" [ 4 ] "float vscale" [ 4 ]
    \\Texture "mix_amt" "float" "constant" "float value" [ 0.5 ]
    \\
    \\# Materials: diffuse, dielectric, subsurface, mix, interface
    \\MakeNamedMaterial "matte_red" "string type" "diffuse" "rgb reflectance" [ 0.7 0.2 0.2 ]
    \\MakeNamedMaterial "glass" "string type" "dielectric" "float eta" [ 1.5 ] "float roughness" [ 0.0 ]
    \\MakeNamedMaterial "skin" "string type" "subsurface"
    \\    "string name" "Wholemilk" "float scale" [ 1.0 ] "float eta" [ 1.33 ]
    \\MakeNamedMaterial "blended" "string type" "mix"
    \\    "string materials" [ "matte_red" "glass" ]
    \\    "texture amount" "mix_amt"
    \\MakeNamedMaterial "med_bound" "string type" "interface"
    \\
    \\# Non-area lights
    \\LightSource "infinite" "rgb L" [ 0.3 0.3 0.4 ]
    \\LightSource "point" "point3 from" [ 0 4 -2 ] "rgb I" [ 20 20 20 ]
    \\LightSource "distant" "point3 from" [ 1 2 -1 ] "point3 to" [ 0 0 0 ] "rgb L" [ 1 1 1 ]
    \\
    \\# Area light on triangle mesh at z = 3
    \\AttributeBegin
    \\    AreaLightSource "diffuse" "rgb L" [ 5 5 5 ] "bool twosided" true
    \\    NamedMaterial "matte_red"
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\        "point3 P" [ -1 -1 3   1 -1 3   1 1 3   -1 1 3 ]
    \\        "point2 uv" [ 0 0  1 0  1 1  0 1 ]
    \\AttributeEnd
    \\
    \\# Pure interface plane at z = -2 transitioning vacuum -> fog
    \\AttributeBegin
    \\    NamedMaterial "med_bound"
    \\    MediumInterface "" "fog"
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2  0 2 3 ]
    \\        "point3 P" [ -2 -2 -2   2 -2 -2   2 2 -2   -2 2 -2 ]
    \\AttributeEnd
    \\
    \\# Diffuse textured sphere at (0, 0, 0)
    \\AttributeBegin
    \\    Material "diffuse" "texture reflectance" "checker_tex"
    \\    Shape "sphere" "float radius" [ 0.8 ]
    \\AttributeEnd
    \\
    \\# Subsurface sphere at (3, 0, 0)
    \\AttributeBegin
    \\    Translate 3 0 0
    \\    NamedMaterial "skin"
    \\    Shape "sphere" "float radius" [ 0.7 ]
    \\AttributeEnd
    \\
    \\# Mix material sphere at (-3, 0, 0)
    \\AttributeBegin
    \\    Translate -3 0 0
    \\    NamedMaterial "blended"
    \\    Shape "sphere" "float radius" [ 0.6 ]
    \\AttributeEnd
    \\
    \\# Bilinear patch at (0, 2.5, 0)
    \\AttributeBegin
    \\    NamedMaterial "matte_red"
    \\    Shape "bilinearmesh"
    \\        "point3 P" [ -0.5 2.5 -0.5   0.5 2.5 -0.5   -0.5 2.5 0.5   0.5 2.5 0.5 ]
    \\        "integer indices" [ 0 1 2 3 ]
    \\AttributeEnd
    \\
    \\# Cubic Bezier curve at (0, -2.5, 0)
    \\AttributeBegin
    \\    NamedMaterial "matte_red"
    \\    Shape "curve" "string type" "cylinder" "string basis" "bezier" "integer degree" [ 3 ]
    \\        "float width0" [ 0.1 ] "float width1" [ 0.05 ]
    \\        "point3 P" [ -0.5 -2.5 0   -0.2 -2.3 0   0.2 -2.7 0   0.5 -2.5 0 ]
    \\AttributeEnd
    \\
    \\# ObjectBegin / ObjectInstance at (0, 0, 1.8)
    \\ObjectBegin "inst_box"
    \\    NamedMaterial "glass"
    \\    Shape "trianglemesh"
    \\        "integer indices" [ 0 1 2 ]
    \\        "point3 P" [ -0.4 -0.4 0   0.4 -0.4 0   0 0.4 0 ]
    \\ObjectEnd
    \\
    \\AttributeBegin
    \\    Translate 0 0 1.8
    \\    ObjectInstance "inst_box"
    \\AttributeEnd
    \\
;

test "inline mesh indices reject invalid faces at the included shape and ignore incomplete tails" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = fs.defaultIo();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const main = try std.fs.path.join(t.allocator, &.{ dir, "main.pbrt" });
    defer t.allocator.free(main);
    const cases = [_]struct { kind: []const u8, points: []const u8, face: []const u8, prefix: []const u8, count: i32 }{
        .{ .kind = "trianglemesh", .points = "0 0 2  2 0 2  0 2 2", .face = "0 1 2", .prefix = "0 1", .count = 3 },
        .{ .kind = "bilinearmesh", .points = "0 0 2  2 0 2  0 2 2  2 2 2", .face = "0 1 2 3", .prefix = "0 1 2", .count = 4 },
    };
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Include "part.pbrt"
    ;
    var err: ParseError = .{};
    for (cases) |case| {
        try fs.writeFile(main, src ++ "\nBadDirective\n");
        for ([_]i32{ -1, case.count }) |bad| {
            const part = try std.fmt.bufPrint(&buf, "# included mesh\n  Shape \"{s}\" \"point3 P\" [{s}] \"integer indices\" [{s} {s} {d}]\n", .{ case.kind, case.points, case.face, case.prefix, bad });
            try tmp.dir.writeFile(io, .{ .sub_path = "part.pbrt", .data = part });
            try t.expectError(LoadError.ParseFailed, loadSceneFile(t.allocator, main, .{ .quiet = true }, &err));
            try t.expect(std.mem.endsWith(u8, err.filename(), "part.pbrt"));
            try t.expectEqual(2, err.line);
            try t.expectEqual(3, err.column);
            const expected = try std.fmt.bufPrint(&buf, "{s}: vertex index {d} out of bounds for {d} vertices", .{ case.kind, bad, case.count });
            try t.expectEqualStrings(expected, err.message());
        }
        try fs.writeFile(main, src);
        const tail = try std.fmt.bufPrint(&buf, "Shape \"{s}\" \"point3 P\" [{s}] \"integer indices\" [{s} {d}]\n", .{ case.kind, case.points, case.face, case.count });
        try tmp.dir.writeFile(io, .{ .sub_path = "part.pbrt", .data = tail });
        var scene = try loadSceneFile(t.allocator, main, .{ .quiet = true }, &err);
        defer scene.deinit();
        try t.expectEqual(1, scene.n_shapes);
        const ray = Ray.init(Vec3.init(0.25, 0.25, 0), Vec3.init(0, 0, 1), 0, -1);
        try t.expect(scene.intersectP(ray, 3));
    }
}

test "triangle area samples distinguish constant zero, black bilerp and fractional alpha" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Texture "black" "float" "bilerp" "float v00" 0 "float v01" 0 "float v10" 0 "float v11" 0
        \\AreaLightSource "diffuse"
        \\Shape "trianglemesh" "point3 P" [0 0 2  2 0 2  0 2 2] "float alpha" 0
        \\Shape "trianglemesh" "point3 P" [0 0 2  2 0 2  0 2 2] "texture alpha" "black"
        \\Shape "trianglemesh" "point3 P" [0 0 2  2 0 2  0 2 2] "float alpha" 0.5
        \\Shape "trianglemesh" "point3 P" [0 0 2  2 0 2  0 2 2] "float alpha" 1
    ;
    var s = try loadSceneString(t.allocator, src, "alpha.pbrt", .{ .quiet = true }, null);
    defer s.deinit();
    try t.expectEqual(4, s.lights.len);
    const swl = SampledWavelengths{ .lambda = .{ 460, 550, 625, 730 } };
    const u = [_]Vec2{ Vec2.init(0.375, 0.375), Vec2.init(0.5, 0.875) };
    const p = [_]Vec3{ Vec3.init(0.375, 1.25, 2), Vec3.init(1.25, 0.25, 2) };
    const n = Vec3.init(0, 0, 1);
    for (s.lights, 0..) |*light, i| {
        try t.expectEqual(if (i == 0) lights.LightType.delta_position else .area, light.lightType());
        for (u, p, 0..) |sample, point, j| {
            const le = light.sampleLe(sample, Vec2.init(0.5, 0.5), &swl, 0, tex.evalAlphaCallback, @ptrCast(&s.textures));
            try t.expectEqual(i == 0 or i == 3 or (i == 2 and j == 0), le.valid);
            if (le.valid) try t.expect(le.L[0] > 0 and le.pdf_pos == 0.5 and le.pdf_dir == types.inv_pi);
            const pdf = light.pdfLePos(point, n, Vec2.init(0, 0), n);
            try t.expect(pdf.pdf_pos == 0.5 and pdf.pdf_dir == types.inv_pi);
        }
    }
}

test "constant zero alpha removes the area light mask but keeps the primitive masked" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const file = try std.fs.path.join(t.allocator, &.{ dir, "alpha.pbrt" });
    defer t.allocator.free(file);
    try tmp.dir.writeFile(fs.defaultIo(), .{ .sub_path = "black.pfm", .data = "PF\n1 1\n-1.0\n\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" });
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Texture "zero" "float" "constant" "float value" -0
        \\Texture "negative" "float" "constant" "float value" -0.5
        \\Texture "pass" "float" "scale" "texture tex" "zero" "float scale" 1
        \\Texture "nested" "float" "scale" "float tex" 1 "texture scale" "pass"
        \\Texture "product" "float" "scale" "texture tex" "zero" "float scale" 2
        \\Texture "black" "float" "imagemap" "string filename" "black.pfm"
        \\AreaLightSource "diffuse" "bool twosided" true
        \\Shape "disk" "float alpha" 0
        \\Translate 3 0 0 Shape "disk" "texture alpha" "zero"
        \\Translate 3 0 0 Shape "disk" "texture alpha" "nested"
        \\Translate 3 0 0 Shape "disk" "float alpha" -0.5
        \\Translate 3 0 0 Shape "disk" "texture alpha" "negative"
        \\Translate 3 0 0 Shape "disk" "texture alpha" "product"
        \\Translate 3 0 0 Shape "disk" "texture alpha" "black"
        \\Translate 3 0 0 Shape "disk" "float alpha" 1
    ;
    var perr: ParseError = .{};
    var s = try loadSceneString(t.allocator, src, file, SceneOverrides.default(), &perr);
    defer s.deinit();
    try t.expectEqual(@as(usize, 8), s.lights.len);
    try t.expectEqual(@as(usize, 1), s.textures.mipmaps.items.len);
    const swl = SampledWavelengths{ .lambda = .{ 460, 550, 625, 730 } };
    for (s.lights, 0..) |*light, i| {
        const invisible = i < 3;
        const visible = i == 7;
        try t.expectEqual(if (invisible) lights.LightType.delta_position else .area, light.lightType());
        try t.expectEqual(invisible or visible, light.diffuse_area.alpha_tex_id < 0);
        const from = Vec3.init(@as(Float, @floatFromInt(3 * i)) + 0.25, 0, 2);
        const ray = Ray.init(from, Vec3.init(0, 0, -1), 0, -1);
        try t.expectEqual(visible, s.intersectPAlpha(ray, 3, 0.5));
        const li = light.sampleLi(lights.LightSampleContext.point(from, 0), Vec2.init(0.25, 0.75), &swl, false, tex.evalAlphaCallback, @ptrCast(&s.textures));
        try t.expectEqual(invisible or visible, li.valid);
        if (li.valid) try t.expect(li.pdf > 0 and li.L[0] > 0);
    }
}

test "bilinear emission is independent of the shared shape sampling distribution" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const file = try std.fs.path.join(t.allocator, &.{ dir, "lamp.pbrt" });
    defer t.allocator.free(file);
    // Emission varies left to right. The independent shape image has row
    // averages 3 and -1, so after FlipY the bottom gets 1/4 of the mass.
    var radiance = [_]f32{ 1, 1, 1, 3, 3, 3 };
    var guide = [_]f32{ -3, 3, 9, -5, 1, 1 };
    const names = [_][]const u8{ "lamp.pfm", "guide.pfm" };
    for (names, 0..) |name, i| {
        const bytes = try codec.img_pfm.encodePfmMem(t.allocator, &.{
            .width = if (i == 0) 2 else 1,
            .height = if (i == 0) 1 else 2,
            .n_channels = 3,
            .fmt = .float,
            .pixels_f32 = if (i == 0) &radiance else &guide,
        });
        defer t.allocator.free(bytes);
        try tmp.dir.writeFile(fs.defaultIo(), .{ .sub_path = name, .data = bytes });
    }
    const src =
        \\WorldBegin
        \\ReverseOrientation
        \\AreaLightSource "diffuse" "string filename" "lamp.pfm"
        \\Shape "bilinearmesh" "point3 P" [0 0 2 2 0 2 0 2 2 2 2 2]
        \\Shape "bilinearmesh" "point3 P" [0 0 2 2 0 2 0 2 2 2 2 2 4 0 2 4 2 2]
        \\  "integer indices" [0 1 2 3 1 4 3 5] "string emissionfilename" "guide.pfm"
        \\Shape "bilinearmesh" "point3 P" [0 0 2 2 0 2 0 2 2 2 2 2]
        \\  "point2 uv" [1 0 0 0 1 1 0 1] "string emissionfilename" "unused.pfm"
    ;
    var perr: ParseError = .{};
    var s = try loadSceneString(t.allocator, src, file, SceneOverrides.default(), &perr);
    defer s.deinit();
    try t.expectEqual(@as(usize, 3), s.blp_meshes.len);
    try t.expectEqual(@as(usize, 4), s.lights.len);
    const dist = s.blp_meshes[1].image_dist;
    try t.expect(dist != null);
    const swl = SampledWavelengths{ .lambda = .{ 460, 550, 625, 730 } };
    for (s.lights, 0..) |*light, i| {
        const guided = i == 1 or i == 2;
        try t.expect(light.diffuse_area.shape.data.blp.emission_distrib == (if (guided) dist else null));
        const u = Vec2.init(0.25, if (i == 2) 0.125 else 0.625);
        const area_pdf: Float = if (i == 1) 0.375 else if (i == 2) 0.125 else 0.25;
        const le = light.sampleLe(u, Vec2.init(0.5, 0.5), &swl, 0, null, null);
        try t.expect(le.valid and le.L[0] > 0);
        try t.expectEqual(@as(Float, if (i == 3) 0.75 else u.x), le.uv_light.x);
        try t.expectEqual(@as(Float, if (guided) (if (i == 1) 0.75 else 0.25) else u.y), le.uv_light.y);
        try t.expectEqual(area_pdf, le.pdf_pos);
        const reverse = light.pdfLePos(le.p_light, le.n_light, le.uv_light, le.ray.d);
        try t.expectEqual(area_pdf, reverse.pdf_pos);

        const ctx = lights.LightSampleContext.point(Vec3.init(if (i == 2) 3 else 1, 1, 0), 0);
        const li = light.sampleLi(ctx, u, &swl, false, null, null);
        try t.expect(li.valid and li.L[0] > 0);
        // The guided samples have squared distance 4.5. Without a guide,
        // the density is the reciprocal solid angle of the square.
        const pdf = if (guided) area_pdf * 4.5 * m.cfSqrt(4.5) / 2 else 1 / (4 * m.cfAtan2(1, 2 * m.cfSqrt(6)));
        try t.expectApproxEqAbs(pdf, li.pdf, 1e-5);
        try t.expectApproxEqAbs(pdf, light.pdfLi(ctx, li.wi, false), 1e-5);
    }
}

test "missing or damaged emissionfilename reports the shape even for a shared image and discarded UVs" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const file = try std.fs.path.join(t.allocator, &.{ dir, "required.pbrt" });
    defer t.allocator.free(file);
    const src =
        \\WorldBegin
        \\AreaLightSource "diffuse" "string filename" "broken-guide.pfm"
        \\  Shape "bilinearmesh" "point3 P" [0 0 2 2 0 2 0 2 2 2 2 2]
        \\    "point2 uv" [0 0 1 0] "string emissionfilename" "broken-guide.pfm"
    ;
    for (0..2) |i| {
        if (i == 1) try tmp.dir.writeFile(fs.defaultIo(), .{ .sub_path = "broken-guide.pfm", .data = "PF\n" });
        var perr: ParseError = .{};
        try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, src, file, .{ .quiet = true }, &perr));
        try t.expectEqualStrings(file, perr.filename());
        try t.expectEqual(@as(u32, 3), perr.line);
        try t.expectEqual(@as(u32, 3), perr.column);
        try t.expect(std.mem.indexOf(u8, perr.message(), "emissionfilename") != null);
        try t.expect(std.mem.indexOf(u8, perr.message(), "broken-guide.pfm") != null);
    }
}

test "oblique disk reverse PDF and spot penumbra match the CPU" {
    const src =
        \\Camera "perspective"
        \\WorldBegin
        \\LightSource "spot" "point3 from" [-0.54878 2.25110 2.37222] "point3 to" [0 0 0]
        \\    "rgb I" [5.09842 16.48745 31.66482] "float coneangle" 20
        \\Translate -0.54878 2.25110 2.37222
        \\Rotate 63.58197 -0.54968 -0.94181 -0.76670
        \\AreaLightSource "diffuse" "bool twosided" true
        \\Shape "disk" "float radius" 0.03291
    ;
    var perr: ParseError = .{};
    var scene = try loadSceneString(std.testing.allocator, src, "tilted.pbrt", SceneOverrides.default(), &perr);
    defer scene.deinit();
    try std.testing.expectEqual(@as(usize, 2), scene.lights.len);
    const swl = SampledWavelengths{ .lambda = .{ 460, 550, 625, 730 } };
    const ctx = lights.LightSampleContext.point(Vec3.init(-1.125, -0.875, -2.25), 0);
    const u = Vec2.init(235.5 / 257.0, 196.5 / 259.0);
    const spot_index: usize = if (scene.lights[0] == .spot) 0 else 1;
    const spot_li = scene.lights[spot_index].sampleLi(ctx, u, &swl, false, null, null);
    const disk_li = scene.lights[1 - spot_index].sampleLi(ctx, u, &swl, false, null, null);
    try std.testing.expect(spot_li.valid and disk_li.valid);
    const pdf = scene.lights[1 - spot_index].pdfLi(ctx, disk_li.wi, false);
    const dp = types.float_as_double;
    try std.testing.expectEqual(@as(Float, if (dp) 0x1.025eb2003b43ep-8 else 0x1.025e9cp-8), spot_li.L[0]);
    try std.testing.expectEqual(@as(Float, if (dp) 0x1.8p-52 else 0x1.8p-23), disk_li.p_light_err.x);
    try std.testing.expectEqual(@as(Float, if (dp) 0x1.6d69e4069b500p+13 else 0x1.6d69e4p+13), pdf);

    // Evaluating a sampled ray transformed back into the light frame
    // can differ by one ULP from the forward penumbra density.
    const pos = Vec2.init(62.5 / 257.0, 238.5 / 259.0);
    const le = scene.lights[spot_index].sampleLe(pos, Vec2.init(247.5 / 256.0, 0), &swl, 0, null, null);
    try std.testing.expect(le.valid);
    const rev = scene.lights[spot_index].pdfLeInf(le.ray);
    try std.testing.expect(le.pdf_pos == 1 and rev.pdf_pos == 0);
    try std.testing.expectEqual(@as(Float, if (dp) 0x1.b45000ad02a7dp-2 else 0x1.b45p-2), le.ray.d.x);
    try std.testing.expectEqual(@as(Float, if (dp) 0x1.f265147efbf77p+0 else 0x1.f26532p+0), le.pdf_dir);
    try std.testing.expectEqual(@as(Float, if (dp) 0x1.f265147efbf78p+0 else 0x1.f26534p+0), rev.pdf_dir);
}

test "connection transmittance normalizes once across media and clips the endpoint" {
    // At 400 nm no collision is possible. Other channels still attenuate.
    const src =
        \\MakeNamedMedium "a" "string type" "homogeneous" "spectrum sigma_a" [400 0 500 0.25 600 0.5 700 1] "rgb sigma_s" [0 0 0]
        \\MakeNamedMedium "b" "string type" "homogeneous" "spectrum sigma_a" [400 0 500 0.25 600 0.5 700 1] "rgb sigma_s" [0 0 0]
        \\WorldBegin
        \\Material "interface"
        \\MediumInterface "a" "b"
        \\Shape "disk" "float height" [1]
        \\MediumInterface "" ""
        \\Shape "disk" "float height" [2]
    ;
    var perr: ParseError = .{};
    var scene = try loadSceneString(std.testing.allocator, src, "connection.pbrt", SceneOverrides.default(), &perr);
    defer scene.deinit();
    const zero = Vec3.init(0, 0, 0);
    const swl = SampledWavelengths{ .lambda = .{ 400, 500, 600, 700 } };
    var rng = PbrtRNG.init(13, 37);
    const tr = scene.trVisibilityOffset(zero, zero, zero, 0, Vec3.init(0, 0, 2), zero, zero, 0, &swl, &rng, shapes.alpha_u_hash);
    const sigma = SampledSpectrum{ 0, 0.25, 0.5, 1 };
    var ref = vm.fastExp4(-sigma) * vm.fastExp4(sigma * spec.specSplat(types.shadow_eps - 1));
    ref /= spec.specSplat(spec.specAvg(ref));
    inline for (0..4) |i| try std.testing.expectApproxEqAbs(ref[i], tr[i], 2e-6);

    // The disk at z=2 is transparent and has no medium transition.
    const from = Vec3.init(0, 0, 1.5);
    const to = Vec3.init(0, 0, 2.5);
    const through = scene.trVisibilityOffset(from, zero, zero, 1, to, zero, zero, 0, &swl, &rng, shapes.alpha_u_hash);
    try std.testing.expectApproxEqAbs(m.cfExp(-1.0 + types.shadow_eps / 2), through[3] / through[0], 2e-6);
    const ray = Ray.init(from, Vec3.init(0, 0, 1), 0, 1);
    const result = scene.intersectTr(ray, 1, shapes.alpha_u_hash, &rng, &swl);
    try std.testing.expect(result.hit == null);
    try std.testing.expectEqual(@as(i32, 1), result.ray_medium_id);
    try std.testing.expectApproxEqAbs(m.cfExp(-1.0), result.tr[3] / result.tr[0], 2e-6);

    // The target starts above the interface. Offsetting either endpoint
    // reverses the normal component, placing the segment in medium b.
    const n = Vec3.init(0, 0, 1);
    const e = Vec3.init(0, 0, 0.125);
    const near = Vec3.init(1, 0, 0.0625);
    const length = m.cfSqrt(1.0 + 0.0625 * 0.0625);
    for ([_]bool{ false, true }) |end| {
        const grazing = scene.trVisibilityBoundary(zero, if (end) zero else e, n, 1, -1, near, if (end) e else zero, n, 0, &swl, &rng, shapes.alpha_u_hash);
        try std.testing.expectApproxEqAbs(m.cfExp(length * (types.shadow_eps - 1)), grazing[3] / grazing[0], 2e-6);
    }
    const vacuum = scene.trVisibilityBoundary(zero, zero, n, 1, -1, near, zero, n, 0, &swl, &rng, shapes.alpha_u_hash);
    try std.testing.expectEqual(@as(Float, 1), vacuum[3]);
}

test "Scene full inline load, queries, interface pass-through, BSDF/BSSRDF, Vertex Drop & zero leaks" {
    const t = std.testing;
    const alloc = t.allocator;

    var perr: ParseError = .{};
    var opts = SceneOverrides.default();
    opts.compact_meshes = true;
    opts.quiet = true;

    var scene = try loadSceneString(alloc, test_scene_full, "inline_full.pbrt", opts, &perr);
    defer scene.deinit();

    // Verify parsed options & scene entities
    try t.expectEqual(@as(i32, 64), scene.film.full_resolution.x);
    try t.expectEqual(@as(i32, 48), scene.film.full_resolution.y);
    try t.expectEqualStrings("test_out.exr", scene.outputFilename());
    try t.expectEqual(@as(i32, 8), scene.effectiveSpp());
    try t.expectEqual(IntegratorKind.volpath, scene.integrator.kind);
    try t.expectEqual(@as(i32, 7), scene.integrator.max_depth);
    try t.expect(scene.integrator.regularize);
    try t.expectEqual(lights.LightSamplerKind.bvh, scene.integrator.light_sampler_kind);
    try t.expect(scene.camera.film == scene.film);
    try t.expect(scene.has_interface_surfaces);
    try t.expect(scene.has_textures_or_bump);
    try t.expect(scene.needs_ray_diffs);
    try t.expectEqual(@as(usize, 1), scene.blas_list.len);
    try t.expectEqual(@as(i64, 1), scene.n_instances);
    // The camera translation (+6 Z) is already in the prototype.
    const instances = scene.bvhPtr().?.hot_instances;
    try t.expectEqual(@as(usize, 1), instances.len);
    try t.expectApproxEqAbs(@as(Float, 1.8), instances[0].render_from_obj.m.m[2][3], 1e-6);
    // Lights: 2 area triangles + infinite + point + distant = 5 lights
    try t.expectEqual(@as(usize, 5), scene.lights.len);
    try t.expectEqual(@as(usize, 1), scene.infinite_lights.len);
    try t.expect(scene.light_sampler != null);

    // Vertex Drop check: non-area-light tri meshes should have dropped positions!
    var dropped_count: usize = 0;
    var kept_count: usize = 0;
    for (scene.tri_meshes) |tm| {
        if (tm.positions_dropped) dropped_count += 1 else kept_count += 1;
    }
    try t.expect(dropped_count >= 1); // interface plane + inst_box tri
    try t.expect(kept_count >= 1); // area-light tri mesh kept positions

    // 1. intersect() hits pure interface plane first at z = -2 (t = 3 from z = -5)
    const r_center = Ray.init(Vec3.init(0.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1);
    const h_iface = scene.intersect(r_center, 100.0) orelse return error.TestUnexpectedResult;
    try t.expect(h_iface.is_interface);
    try t.expectApproxEqAbs(@as(Float, 3.0), h_iface.t_hit, 1e-3);
    try t.expect(h_iface.medium_interface.isTransition());

    // 2. intersectP() matches pbrt-v4 Unoccluded: stops at interface plane at z = -2 (t = 3)
    try t.expect(!scene.intersectP(r_center, 2.5)); // stops before z=-2 interface
    try t.expect(scene.intersectP(r_center, 3.5)); // hits z=-2 interface at t=3
    try t.expect(scene.intersectP(r_center, 5.0)); // hits before/at sphere

    // 3. intersectTr() skips pure interface, enters fog medium, accumulates Tr < 1, hits textured diffuse sphere!
    var swl = spec.sampleVisibleWavelengths(0.42);
    var rng = PbrtRNG.init(77, 13);
    const tr_res = scene.intersectTr(r_center, 100.0, shapes.alpha_u_hash, &rng, &swl);
    const h_sph = tr_res.hit orelse return error.TestUnexpectedResult;
    try t.expect(!h_sph.is_interface);
    try t.expect(tr_res.ray_medium_id >= 0);
    try t.expectApproxEqAbs(@as(Float, 4.2), h_sph.t_hit, 1e-2);
    try t.expect(tr_res.tr[0] >= 0.0 and tr_res.tr[0] <= 1.0 + 1e-3);

    // 4. evalBsdf & evalAlbedo on textured diffuse sphere
    var si_sph = h_sph.si;
    const albedo = scene.evalAlbedo(&si_sph, &swl);
    try t.expect(spec.specAnyNonzero(albedo));
    var opt_bssrdf: ?TabulatedBSSRDF = null;
    const bsdf = scene.evalBsdf(&si_sph, &swl, -1.0, true, .radiance, &opt_bssrdf) orelse return error.TestUnexpectedResult;
    try t.expect(bsdf.isDiffuse());
    try t.expect(opt_bssrdf == null);

    // 5. Subsurface sphere at (3, 0, 0): evalBsdf returns BSDF + TabulatedBSSRDF, sampleBssrdfSp probes geometry!
    const r_sub = Ray.init(Vec3.init(3.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1);
    const h_sub = scene.intersect(r_sub, 100.0) orelse return error.TestUnexpectedResult;
    var si_sub = h_sub.si;
    var bssrdf_out: ?TabulatedBSSRDF = null;
    const bsdf_sub = scene.evalBsdf(&si_sub, &swl, -1.0, true, .radiance, &bssrdf_out) orelse return error.TestUnexpectedResult;
    try t.expect(bsdf_sub.isValid());
    const tab_bssrdf = bssrdf_out orelse return error.TestUnexpectedResult;
    const direct_bssrdf = scene.getBssrdf(&si_sub, &swl);
    try t.expect(direct_bssrdf != null);
    // Try probing until a hit inside the sphere succeeds
    var got_sp = false;
    var probe_rng = PbrtRNG.init(99, 101);
    for (0..32) |_| {
        if (scene.sampleBssrdfSp(si_sub.material_id, &tab_bssrdf, 0.0, probe_rng.nextFloat(), Vec2.init(probe_rng.nextFloat(), probe_rng.nextFloat()), null)) |sp| {
            try t.expect(sp.valid and spec.specAnyNonzero(sp.pdf));
            got_sp = true;
            break;
        }
    }
    try t.expect(got_sp);

    // 6. Mix material sphere at (-3, 0, 0)
    const r_mix = Ray.init(Vec3.init(-3.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1);
    const h_mix = scene.intersect(r_mix, 100.0) orelse return error.TestUnexpectedResult;
    var si_mix0 = h_mix.si;
    var si_mix1 = h_mix.si;
    const b0 = scene.evalBsdf(&si_mix0, &swl, 0.1, true, .radiance, null) orelse return error.TestUnexpectedResult;
    const b1 = scene.evalBsdf(&si_mix1, &swl, 0.9, true, .radiance, null) orelse return error.TestUnexpectedResult;
    try t.expect(b0.isDiffuse() != b1.isDiffuse());

    // 7. trVisibility across interface & occluded by sphere
    // Half a unit of fog at sigma_t = 0.2. One valid sample can be zero.
    var visible_sum: f64 = 0;
    for (0..2048) |_| {
        const vis_clear = scene.trVisibility(Vec3.init(0.0, 0.0, -5.0), Vec3.init(0.0, 0.0, -1.5), 0.0, -1, shapes.alpha_u_hash, &rng, &swl);
        visible_sum += vis_clear[0];
    }
    try t.expectApproxEqAbs(@exp(@as(f64, -0.1)), visible_sum / 2048, 0.035);
    const vis_blocked = scene.trVisibility(Vec3.init(0.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 5.0), 0.0, -1, shapes.alpha_u_hash, &rng, &swl);
    try t.expect(spec.specIsZero(vis_blocked)); // blocked by opaque sphere at origin

    // The generic sampler consumes no dimensions in vacuum or on an
    // immediately blocked segment. A boundary into fog consumes exactly two.
    const TrackingSampler = struct {
        calls: usize = 0,

        pub fn get1D(self: *@This()) Float {
            self.calls += 1;
            return if (self.calls == 1) 0.25 else 0.75;
        }
    };
    var tracking: TrackingSampler = .{};
    const z = Vec3.zero();
    const eye = Vec3.init(0, 0, -5);
    const clear = scene.trVisibilityOffset(eye, z, z, -1, Vec3.init(0, 0, -3), z, z, 0, &swl, &tracking, shapes.alpha_u_hash);
    try t.expectEqual(@as(Float, 1), clear[0]);
    const blocked = scene.trVisibilityOffset(Vec3.init(0, 0, -1.5), z, z, 0, z, z, z, 0, &swl, &tracking, shapes.alpha_u_hash);
    try t.expect(spec.specIsZero(blocked));
    try t.expectEqual(@as(usize, 0), tracking.calls);
    _ = scene.trVisibilityOffset(eye, z, z, -1, Vec3.init(0, 0, -1.5), z, z, 0, &swl, &tracking, shapes.alpha_u_hash);
    try t.expectEqual(@as(usize, 2), tracking.calls);

    // 8. Hit ObjectInstance at (0, 0, 1.8) from behind the origin sphere
    const r_inst = Ray.init(Vec3.init(0.0, 0.0, 1.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1);
    const h_inst = scene.intersect(r_inst, 10.0) orelse return error.TestUnexpectedResult;
    try t.expectApproxEqAbs(@as(Float, 0.8), h_inst.t_hit, 1e-3);
}

test "Scene KdTree accelerator, CLI overrides (force_diffuse, quick, crop_window, integrator_override) & strict ObjectInstance rejection" {
    const t = std.testing;
    const alloc = t.allocator;

    // 1. CLI overrides + KdTree accelerator override
    var opts = SceneOverrides.default();
    opts.quiet = true;
    opts.spp_override = 4;
    opts.integrator_override = "ao";
    opts.max_depth_override = 3;
    opts.outfile_override = "override.exr";
    opts.accelerator_override = "kdtree";
    opts.force_diffuse = true;
    opts.quick = true;
    opts.crop_window = .{ .pmin = Vec2.init(0.25, 0.25), .pmax = Vec2.init(0.75, 0.75) };

    var scene = try loadSceneString(alloc, test_scene_full, "override.pbrt", opts, null);
    defer scene.deinit();

    try t.expectEqual(bvh.AcceleratorKind.kdtree, std.meta.activeTag(scene.accel));
    try t.expectEqual(IntegratorKind.ao, scene.integrator.kind);
    try t.expectEqual(@as(i32, 3), scene.integrator.max_depth);
    try t.expectEqual(@as(i32, 1), scene.effectiveSpp()); // quick forces 1 spp
    try t.expectEqual(@as(i32, 16), scene.film.full_resolution.x); // 64 / 4
    try t.expectEqual(@as(i32, 12), scene.film.full_resolution.y); // 48 / 4
    try t.expectEqual(@as(i32, 4), scene.film.pixel_bounds.pmin.x);
    try t.expectEqual(@as(i32, 12), scene.film.pixel_bounds.pmax.x);
    try t.expectEqualStrings("override.exr", scene.outputFilename());

    // force_diffuse converts glass ObjectInstance to diffuse BSDF
    var swl = spec.sampleVisibleWavelengths(0.5);
    const r_inst = Ray.init(Vec3.init(0.0, 0.0, 1.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1);
    const h_inst = scene.intersect(r_inst, 10.0) orelse return error.TestUnexpectedResult;
    var si_glass = h_inst.si;
    var sampled = try sampling.Sampler.init(alloc, .independent, 1, .{ .x = 1, .y = 1 }, .none, 0);
    defer sampled.deinit(alloc);
    sampled.startPixel(.{ .x = 0, .y = 0 }, 0, 0);
    const bsdf = scene.sampledBsdf(&si_glass, &swl, &sampled, .radiance) orelse return error.TestUnexpectedResult;
    try t.expect(bsdf.isDiffuse());

    // 2. Strict pbrt-v4 validation: ObjectInstance inside ObjectBegin MUST fail!
    const bad_scene =
        \\WorldBegin
        \\ObjectBegin "inner"
        \\    Shape "sphere" "float radius" [ 1 ]
        \\ObjectEnd
        \\ObjectBegin "outer"
        \\    ObjectInstance "inner"
        \\ObjectEnd
    ;
    var perr: ParseError = .{};
    const res = loadSceneString(alloc, bad_scene, "bad.pbrt", .{ .quiet = true }, &perr);
    try t.expectError(LoadError.ParseFailed, res);
    try t.expect(perr.has_error);
    try t.expect(std.mem.indexOf(u8, perr.message(), "ObjectInstance") != null);
}

test "named mix hashes preserve pair boundaries, UTF-8 and declaration order" {
    const t = std.testing;
    // CPU choices of the second child at 64 consecutive hit points.
    const pairs = [_]struct { []const u8, []const u8, u64, u64 }{
        .{ "ab", "c", 0x36d7f7e5f4350a19, 0x27f8c838cab2aead },
        .{ "a", "bc", 0x41e077462de70e1c, 0x7fe22efe26abb169 },
        .{ "café", "silver", 0xf8088b5507754aa8, 0x50f14b02681b0785 },
    };
    for (pairs) |pair| {
        for ([_]bool{ false, true }) |reverse| {
            var buf: [512]u8 = undefined;
            const src = try std.fmt.bufPrint(&buf, "Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\n" ++
                "MakeNamedMaterial \"{s}\" \"string type\" \"diffuse\"\n" ++
                "MakeNamedMaterial \"{s}\" \"string type\" \"diffuse\"\n" ++
                "Material \"mix\" \"string materials\" [\"{s}\" \"{s}\"]\nShape \"disk\"\n", .{
                if (reverse) pair[1] else pair[0], if (reverse) pair[0] else pair[1], pair[0], pair[1],
            });
            var scene = try loadSceneString(t.allocator, src, "mix.pbrt", .{ .quiet = true }, null);
            defer scene.deinit();
            var found: usize = 0;
            for (scene.materials.materials.items, 0..) |*mat, i| {
                if (mat.kind() != .mix) continue;
                found += 1;
                var mask: u64 = 0;
                var si = SurfaceInteraction{ .wo = Vec3.init(0, 0, 1) };
                for (0..64) |k| {
                    si.p = Vec3.init(@floatFromInt(k), 0, 0);
                    const id = scene.materials.resolveMix(&scene.textures, @intCast(i), &si, -1);
                    if (id == mat.data.mix.mat_id[1]) mask |= @as(u64, 1) << @intCast(k);
                }
                try t.expectEqual(if (types.float_as_double) pair[3] else pair[2], mask);
            }
            try t.expectEqual(1, found);
        }
    }
}

test "MIPMap cache keys retain every gamma and anisotropy bit" {
    const t = std.testing;
    var b = try SceneBuilder.init(t.allocator, ".", .{});
    defer b.deinit();
    const a = try b.cacheRegMipmap("cache.png", .{}, .gamma, 2, .ewa, .repeat, 8, false);
    const gamma = parseEncodingStr("gamma 2.0000001");
    const next = try b.cacheRegMipmap("cache.png", .{}, gamma.enc, gamma.gamma, .ewa, .repeat, 8, false);
    const different = try b.cacheRegMipmap("cache.png", .{}, .gamma, 2.0002, .ewa, .repeat, 8, false);
    const shape = try b.cacheRegMipmap("cache.png", .{}, .gamma, 2, .ewa, .repeat, 8.001, false);
    try t.expectEqual(Float == f32, a == next);
    try t.expect(different != a and different != next and shape != a and shape != different);
    try t.expectEqual(a, try b.cacheRegMipmap("cache.png", .{}, .gamma, 2, .ewa, .repeat, 8, false));
}

test "cropwindow rounds at film precision and rejects empty pixel bounds" {
    const t = std.testing;
    const film = "\n  Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 8 \"float cropwindow\" [0 ";
    const end = " 0 1]\nWorldBegin\n";
    const above = if (Float == f32) "0.50000002980232238770" else "0.50000000000000005552";
    const valid = film ++ above ++ end;
    var scene = try loadSceneString(t.allocator, valid, "crop.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(@as(i32, 9), scene.film.pixel_bounds.pmax.x);

    const invalid = film ++ "1e-100000" ++ end;
    var perr: ParseError = .{};
    try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, invalid, "crop.pbrt", .{}, &perr));
    try t.expectEqualStrings("crop.pbrt", perr.filename());
    try t.expectEqual(2, perr.line);
    try t.expectEqual(3, perr.column);
    try t.expect(std.mem.indexOf(u8, perr.message(), "pixel bounds") != null);
    try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, valid, "crop.pbrt", .{
        .crop_window = .{ .pmin = Vec2.init(0, 0.25), .pmax = Vec2.init(1, 0.25) },
    }, &perr));
}

test "CloudMedium rejects unused options at the parameter location" {
    const t = std.testing;
    const cases = [_]struct { []const u8, []const u8, u32 }{
        .{ "\"float scale\" 2", "scale", 4 },
        .{ "\"rgb Le\" [1 2 3]", "Le", 4 },
        .{ "\"float Lescale\" 2", "Lescale", 4 },
        .{ "\"float densityy\" 1", "densityy", 4 },
        .{ "\"integer density\" 1 \"float density\" 0.5", "density", 4 },
        .{ "\"vector3 p1\" [1 1 1]", "p1", 4 },
        .{ "\"float sigma_a\" 0.5", "sigma_a", 4 },
        .{ "\"texture sigma_s\" \"paint\"", "sigma_s", 4 },
        .{ "\"rgb sigma_s\" [1 1 1] \"spectrum sigma_s\" [400 1 700 2]", "sigma_s", 4 },
        .{ "\"float scale\" 2\n    \"rgb Le\" [1 1 1]", "Le", 5 },
    };
    for (cases) |c| {
        var src_buf: [512]u8 = undefined;
        const src = try std.fmt.bufPrint(&src_buf, "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n" ++
            "WorldBegin\nMakeNamedMedium \"sky\" \"string type\" \"cloud\"\n    {s}\n", .{c[0]});
        var perr: ParseError = .{};
        try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, src, "cloud-options.pbrt", .{ .quiet = true }, &perr));
        try t.expect(perr.has_error);
        try t.expectEqualStrings("cloud-options.pbrt", perr.filename());
        try t.expectEqual(c[2], perr.line);
        try t.expectEqual(5, perr.column);
        var msg_buf: [96]u8 = undefined;
        const expected = try std.fmt.bufPrint(&msg_buf, "\"{s}\": unused parameter.", .{c[1]});
        try t.expectEqualStrings(expected, perr.message());
    }

    // Unused Attribute defaults are allowed. Only a used declaration with
    // the same type and name shadows a previous explicit parameter.
    const src =
        \\Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        \\WorldBegin
        \\Attribute "medium" "float scale" 7 "float sigma_s" 3
        \\MakeNamedMedium "sky" "string type" "cloud"
        \\    "float g" 0.1 "float g" 0.5 "blackbody sigma_a" 3500
    ;
    var perr: ParseError = .{};
    var scene = try loadSceneString(t.allocator, src, "cloud-attrs.pbrt", .{ .quiet = true }, &perr);
    defer scene.deinit();
    const swl = spec.SampledWavelengths{ .lambda = .{ 400, 500, 600, 700 } };
    try t.expectEqual(1, scene.media.items.items.len);
    const mp = scene.media.items.items[0].samplePoint(Vec3.splat(0.5), &swl);
    var blackbody = media.SpecParam.blackbody(3500);
    defer blackbody.deinit(t.allocator);
    const sa = blackbody.sampleTabulated(&swl);
    try t.expect(mp.g == 0.5 and mp.sigma_s[0] > 0 and mp.sigma_a[0] == mp.sigma_s[0] * sa[0]);
}

test "CloudMedium parsing keeps the camera link and medium transform" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 4 "integer yresolution" 4
        \\MakeNamedMedium "sky" "string type" "cloud"
        \\MediumInterface "" "sky"
        \\Camera "perspective"
        \\WorldBegin
        \\AttributeBegin
        \\    Translate -3 4 2
        \\    Scale 2 0.5 4
        \\    MakeNamedMedium "bank" "string type" "cloud"
        \\        "point3 p0" [2 2 2] "point3 p1" [-1 -1 -1]
        \\        "float density" 1.75 "float wispiness" 0.625 "float frequency" 3.25
        \\        "spectrum sigma_a" [400 0.125 500 0.5 600 1 700 1.25]
        \\        "rgb sigma_s" [0.25 0.75 1.5] "float g" -0.375
        \\AttributeEnd
    ;
    var perr: ParseError = .{};
    var scene = try loadSceneString(t.allocator, src, "cloud.pbrt", .{ .quiet = true }, &perr);
    defer scene.deinit();
    try t.expectEqual(@as(i32, 0), scene.camera.medium_id);
    try t.expectEqual(@as(usize, 2), scene.media.items.items.len);
    const sky = &scene.media.items.items[0];
    const bank = &scene.media.items.items[1];
    try t.expect(sky.* == .cloud and bank.* == .cloud);
    try t.expect(sky.cloud.bounds.pmin.x == 0 and sky.cloud.bounds.pmax.z == 1);
    try t.expect(bank.cloud.bounds.pmin.y == -1 and bank.cloud.bounds.pmax.y == 2);
    const d0: Float = if (Float == f64) 0x1.68c0e3aba6f27p-4 else 0x1.68b8fep-4;
    const d1: Float = if (Float == f64) 0x1.3cb403489e4f8p-2 else 0x1.3cb25p-2;
    const swl = spec.SampledWavelengths{ .lambda = .{ 400, 500, 600, 700 } };
    const def = sky.samplePoint(Vec3.splat(0.5), &swl);
    try t.expect(def.sigma_a[0] == d0 and def.sigma_s[0] == d0 and def.g == 0);

    // Local (.375,.625,.125). The bounds clip rays without renormalizing
    // the density coordinates.
    const p = Vec3.init(-2.25, 4.3125, 2.5);
    const mp = bank.samplePoint(p, &swl);
    try t.expect(mp.g == -0.375 and !bank.isEmissive());
    const sa = spec.SampledSpectrum{ 0.125, 0.5, 1, 1.25 };
    var rgb = media.SpecParam.rgbUnbounded(spec.getColorSpace(.srgb), Vec3.init(0.25, 0.75, 1.5));
    defer rgb.deinit(t.allocator);
    const ss = rgb.sampleTabulated(&swl);
    var it = bank.sampleRay(Ray.init(p, Vec3.init(1, 0, 0), 0, 1), 1, &swl);
    const seg = it.next().?;
    try t.expectEqual(sa * spec.specSplat(d1), mp.sigma_a);
    try t.expectEqual(ss * spec.specSplat(d1), mp.sigma_s);
    try t.expectEqual(spec.specZero(), mp.Le);
    try t.expectEqual(sa + ss, seg.sigma_maj);
}

test "medium emission uses filtered temperatures and per-voxel light spectra" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 4 "integer yresolution" 4
        \\WorldBegin
        \\MakeNamedMedium "thermal" "string type" "uniformgrid"
        \\    "integer nx" 2 "integer ny" 1 "integer nz" 1
        \\    "float density" [0.3125 0.9375] "float temperature" [2400 3600] "float temperaturecutoff" 100
        \\MakeNamedMedium "thermal-scaled" "string type" "uniformgrid"
        \\    "integer nx" 2 "integer ny" 1 "integer nz" 1
        \\    "float density" [0.3125 0.9375] "float temperature" [2400 3600] "float temperatureoffset" 100
        \\    "float Lescale" [2 6]
        \\MakeNamedMedium "rgb" "string type" "rgbgrid"
        \\    "integer nx" 2 "integer ny" 1 "integer nz" 1
        \\    "rgb sigma_a" [0.1875 0.25 0.3125 0.1875 0.25 0.3125]
        \\    "rgb Le" [0.875 0.3125 0.1875 0.125 0.5 0.9375] "float Lescale" 3
        \\MakeNamedMedium "uniform-scaled" "string type" "uniformgrid"
        \\    "integer nx" 2 "integer ny" 1 "integer nz" 1
        \\    "float density" [0.3125 0.9375] "rgb sigma_a" [0.1875 0.25 0.3125] "float scale" 1.8125
        \\    "rgb Le" [0.875 0.3125 0.1875] "float Lescale" [3 7]
    ;
    var perr: ParseError = .{};
    var scene = try loadSceneString(t.allocator, src, "emission.pbrt", .{ .quiet = true }, &perr);
    defer scene.deinit();
    try t.expectEqual(@as(usize, 4), scene.media.items.items.len);

    // v4 SamplePoint at the first cell center, between voxels and near a boundary.
    const swl = spec.SampledWavelengths{ .lambda = .{ 477.5, 595, 712.5, 830 } };
    const x = [_]Float{ 0.25, 0.5, 0.40625, 3.0 / 129.0 };
    const expected = if (Float == f64) [_]spec.SampledSpectrum{
        .{ 0.027901373614518395, 0.12344733980615044, 0.28391065032247048, 0.45884964432622044 },
        .{ 0.70215124337073087, 1.8193032563134437, 2.9246056690866169, 3.6593330565946816 },
        .{ 1.4063800848504449, 1.2936269483746097, 2.3351994128271327, 2.1777221678139496 },
        .{ 0.0039475855698687182, 0.0077956491185807398, 0.017002927438308675, 0.016089580571453231 },
    } else [_]spec.SampledSpectrum{
        .{ 0.0279014073, 0.123447344, 0.283910751, 0.45884943 },
        .{ 0.702151418, 1.81930315, 2.92460561, 3.65933132 },
        .{ 1.40638113, 1.29362833, 2.33520007, 2.17772245 },
        .{ 0.00394759234, 0.00779566215, 0.0170029402, 0.0160895903 },
    };
    for (scene.media.items.items, x, expected) |*med, px, le| {
        const mp = med.samplePoint(Vec3.init(px, 0.5, 0.5), &swl);
        try t.expectEqual(le, mp.Le);
    }
}

test "scene seed precedence preserves explicit zero for each stream" {
    const t = std.testing;
    const cases = [_][]const u8{
        "Sampler \"independent\"\nWorldBegin\n",
        "Option \"seed\" 0\nSampler \"independent\" \"integer seed\" 719\nWorldBegin\n",
        "Sampler \"independent\" \"integer seed\" 0\nOption \"seed\" 311\nWorldBegin\n",
        "Sampler \"independent\"\nOption \"seed\" 0\nWorldBegin\n",
        "Sampler \"independent\" \"integer seed\" -1\nWorldBegin\n",
    };
    const render = [_]i32{ 91, 0, 311, 0, 91 };
    const camera = [_]i32{ 91, 719, 0, 0, -1 };
    for (cases, 0..) |text, i| {
        var opts = SceneOverrides{ .seed = 91 };
        var scene = try loadSceneString(t.allocator, text, "seed.pbrt", opts, null);
        defer scene.deinit();
        try t.expectEqual(render[i], scene.renderSeed(&opts));
        try t.expectEqual(camera[i], scene.samplerSeed(&opts));
        opts.seed = 37;
        try t.expectEqual(if (i == 0 or i == 4) @as(i32, 37) else render[i], scene.renderSeed(&opts));
        try t.expectEqual(if (i == 0) @as(i32, 37) else camera[i], scene.samplerSeed(&opts));
    }
}

test "MLT promotes v4 float defaults and retains explicit precision" {
    const t = std.testing;
    const cases = [_][]const u8{
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nIntegrator \"mlt\"\nWorldBegin\n",
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nIntegrator \"mlt\" \"float sigma\" 0.01 \"float largestepprobability\" 0.3\nWorldBegin\n",
    };
    for (cases, 0..) |text, i| {
        var perr: ParseError = .{};
        var scene = try loadSceneString(t.allocator, text, "mlt.pbrt", .{}, &perr);
        defer scene.deinit();
        const sigma: Float = if (i == 0) @as(f32, 0.01) else 0.01;
        const large: Float = if (i == 0) @as(f32, 0.3) else 0.3;
        try t.expectEqual(sigma, scene.integrator.mlt_sigma);
        try t.expectEqual(large, scene.integrator.mlt_large_step_prob);
    }
}

test "camera declaration captures the render frame before later options" {
    const t = std.testing;
    const cases = [_]struct { []const u8, Float, Float }{
        .{ "Camera \"perspective\" Option \"rendercoordsys\" \"world\"", -1, 3 },
        .{ "Option \"rendercoordsys\" \"world\" Camera \"perspective\"", 1, 0 },
        .{ "Camera \"perspective\" Option \"rendercoordsys\" \"cameraworld\" " ++
            "Camera \"orthographic\" Option \"rendercoordsys\" \"world\"", 1, -3 },
        .{ "", 1, 0 },
    };
    for (cases) |case| {
        var buf: [512]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\Translate 3 0 0 Scale -1 1 1
            \\{s}
            \\WorldBegin
        , .{case[0]});
        var perr: ParseError = .{};
        var scene = try loadSceneString(t.allocator, src, "frame.pbrt", .{ .quiet = true, .render_coord_sys = .camera }, &perr);
        defer scene.deinit();
        try t.expectEqual(case[1], scene.render_from_world.m.m[0][0]);
        try t.expectEqual(case[2], scene.render_from_world.m.m[0][3]);
    }
}

test "final camera validates shutter, animated transform and lens at its own source location" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = @splat(0);
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const name = try std.fs.path.join(t.allocator, &.{ dir, "camera.pbrt" });
    defer t.allocator.free(name);
    const lens = try std.fs.path.join(t.allocator, &.{ dir, "broken-lens.dat" });
    defer t.allocator.free(lens);
    try fs.writeFile(lens, "50 5 1.5 30\n0 2 1.0\n");
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "", "\"perspective\" \"float shutteropen\" 2 \"float shutterclose\" 2", "shutterclose" },
        .{ "", "\"orthographic\" \"float shutterclose\" -1", "shutterclose" },
        .{ "", "\"realistic\"", "lensfile" },
        .{ "", "\"realistic\" \"string lensfile\" \"\"", "lensfile" },
        .{ "", "\"realistic\" \"string lensfile\" \"missing-lens.dat\"", "missing-lens.dat" },
        .{ "", "\"realistic\" \"string lensfile\" \"broken-lens.dat\"", "broken-lens.dat" },
        .{ "Rotate 32 0 0 0", "\"perspective\"", "transform" },
        .{ "ActiveTransform StartTime LookAt 0 0 0 0 0 1 0 0 1 ActiveTransform All", "\"perspective\"", "transform" },
        .{ "ConcatTransform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]", "\"perspective\"", "transform" },
        .{ "Rotate 35 2 4 5 Scale 0 1 1 Rotate 32 3 4 1", "\"perspective\"", "transform" },
        .{ "Scale 1 0 1", "\"perspective\"", "transform" },
        .{ "Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]", "\"spherical\"", "transform" },
        .{ "Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]", "\"orthographic\"", "transform" },
        .{ "ActiveTransform StartTime Scale 0 1 1 ActiveTransform All", "\"perspective\"", "transform" },
        .{ "ActiveTransform EndTime Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All", "\"orthographic\"", "transform" },
        .{ "LookAt 0 0 0 0 0 0 0 1 0", "\"perspective\"", "transform" },
        .{ "LookAt 0 0 0 0 0 1 0 0 0", "\"perspective\"", "transform" },
        .{ "LookAt 0 0 0 0 0 1 0 0 1", "\"perspective\"", "transform" },
        .{ "LookAt 0 0 0 1 2 3 3 6 9", "\"perspective\"", "transform" },
        .{ "Scale 1 0 1", "\"realistic\"", "transform" },
        .{ "Scale 1 0 1", "\"realistic\" \"float shutterclose\" 0", "shutterclose" },
        // Finite inputs can overflow the matrix, its inverse, or the camera position.
        .{ if (Float == f32) "Transform [1e20 0 0 0  0 1e20 0 0  0 0 1e20 0  1 0 0 1]" else "Transform [1e200 0 0 0  0 1e200 0 0  0 0 1e200 0  1 0 0 1]", "\"perspective\"", "transform" },
        .{ if (Float == f32) "Scale 1e20 1 1 Scale 1e20 1 1" else "Scale 1e200 1 1 Scale 1e200 1 1", "\"perspective\"", "transform" },
        .{ if (Float == f32) "Scale 1e-20 1 1 Scale 1e-20 1 1" else "Scale 1e-200 1 1 Scale 1e-200 1 1", "\"perspective\"", "transform" },
        .{ if (Float == f32) "Transform [1e-20 0 0 0  0 1 0 0  0 0 1 0  -1e19 0 0 2e19]" else "Transform [1e-200 0 0 0  0 1 0 0  0 0 1 0  -1e199 0 0 2e199]", "\"perspective\"", "transform" },
        .{ "ActiveTransform EndTime Scale 1 0 1 ActiveTransform All", "\"perspective\"", "transform" },
        .{ "ActiveTransform EndTime Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1] ActiveTransform All", "\"perspective\"", "transform" },
        .{ "ActiveTransform StartTime Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All", "\"orthographic\"", "transform" },
    };
    for (cases) |c| {
        var src_buf: [512]u8 = undefined;
        const src = try std.fmt.bufPrint(&src_buf, "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n" ++
            "{s}\n  Camera {s}\nWorldBegin\n", .{ c[0], c[1] });
        var perr: ParseError = .{};
        try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, src, name, .{ .quiet = true }, &perr));
        try t.expect(perr.has_error);
        try t.expectEqualStrings(name, perr.filename());
        try t.expectEqual(3, perr.line);
        try t.expectEqual(3, perr.column);
        try t.expect(std.mem.indexOf(u8, perr.message(), c[2]) != null);
    }
    for ([_][]const u8{
        if (Float == f32) "Scale 3.4028234663852886e38 1 1" else "Scale 1.7976931348623157e308 1 1",
        "Scale 1 -1 1",
        "ActiveTransform EndTime Scale 1 2 3 ActiveTransform All",
        "Transform [1 0 0 0.25  0 1 0 0  0 0 1 0  0 0 0 1]",
        "LookAt 0 0 -1 0 0 1 0 1 0",
    }) |xf| {
        var buf_ok: [512]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf_ok, "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n" ++
            "{s}\nCamera \"perspective\"\nWorldBegin\nScale 0 1 1\n", .{xf});
        var valid_scene = try loadSceneString(t.allocator, src, name, .{ .quiet = true }, null);
        valid_scene.deinit();
    }
    const valid =
        \\Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        \\Camera "realistic" "string lensfile" "missing-lens.dat"
        \\Camera "spherical" "float shutterclose" 0
        \\Rotate 32 0 0 0
        \\Camera "perspective"
        \\Identity
        \\LookAt 0 0 0 0 0 1 0 0 1
        \\Camera "perspective"
        \\Identity
        \\Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]
        \\Camera "perspective"
        \\Identity
        \\ActiveTransform EndTime Scale 1 0 1 ActiveTransform All
        \\Camera "perspective"
        \\Identity
        \\Camera "orthographic"
        \\WorldBegin
    ;
    var scene = try loadSceneString(t.allocator, valid, name, .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expect(scene.camera.kind == .orthographic);
    try t.expect(scene.render_from_world.isIdentity());
    try t.expect(scene.camera.render_from_camera.start_xf.isIdentity());
    try t.expect(scene.camera.render_from_camera.end_xf.isIdentity());
    for ([_][]const u8{ "50 5 junk 1.5 30", "50 5 1.5 30x", "50 5 nan 30", "50 5 1.5 30 0" }) |bad| {
        try t.expectError(error.InvalidLensData, fc.parseLensDat(t.allocator, bad));
    }
}

test "integrator budgets are checked at their source location before overrides" {
    const t = std.testing;
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "\"sppm\" \"float radius\" -0.0", "SPPM radius must be finite and positive" },
        .{ "\"sppm\" \"float radius\" -1", "SPPM radius must be finite and positive" },
        .{ "\"mlt\" \"integer chains\" 0", "MLT chains must be positive" },
        .{ "\"mlt\" \"integer mutationsperpixel\" -1", "MLT mutationsperpixel must be positive" },
        .{ "\"mlt\" \"integer bootstrapsamples\" 0", "MLT bootstrapsamples must be positive" },
        .{ "\"mlt\" \"integer maxdepth\" -1", "MLT maxdepth must be nonnegative" },
    };
    for (cases) |c| {
        var buf: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf, "Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\n" ++
            "  Integrator {s}\nWorldBegin\n", .{c[0]});
        var perr: ParseError = .{};
        try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, src, "budget.pbrt", .{
            .quick = true,
            .spp_override = 4,
        }, &perr));
        try t.expect(perr.has_error);
        try t.expectEqualStrings("budget.pbrt", perr.filename());
        try t.expectEqual(2, perr.line);
        try t.expectEqual(3, perr.column);
        try t.expect(std.mem.indexOf(u8, perr.message(), c[1]) != null);
    }
}

test "prototype BVH hit order uses SAH singleton leaves regardless of world options" {
    const t = std.testing;
    const mesh =
        \\Shape "trianglemesh"
        \\    "point3 P" [-4.25 -4 4 3.75 -4 4 -0.25 4 4
        \\                -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4]
        \\    "integer indices" [0 1 2 3 4 5 6 7 8]
        \\    "integer faceIndices" [31 41 51]
    ;
    // The world BVH keeps these coplanar triangles in one leaf. Prototypes
    // split them along x and visit the leftmost triangle first.
    for ([_][]const u8{
        mesh,
        "ObjectBegin \"item\"\n" ++ mesh ++ "\nObjectEnd\nObjectInstance \"item\"",
        "ActiveTransform EndTime Translate 1 0 0 ActiveTransform All\n" ++ mesh,
    }, 0..) |body, i| {
        var buf: [768]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\Accelerator "bvh" "string splitmethod" "sah" "integer maxnodeprims" 255
            \\WorldBegin
            \\{s}
        , .{body});
        var perr: ParseError = .{};
        var scene = try loadSceneString(t.allocator, src, "prototype.pbrt", .{ .quiet = true }, &perr);
        defer scene.deinit();
        const ray = Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0, -1);
        const hit = scene.intersect(ray, 4) orelse return error.ExpectedHit;
        try t.expectEqual(@as(i32, if (i == 0) 51 else 31), hit.si.face_index);
        try t.expectEqual(@as(Float, 4), hit.t_hit);
    }
}

test "Scene nested animated shape and moving instance interpolate separately" {
    const t = std.testing;
    const text =
        \\Option "rendercoordsys" "world"
        \\Film "rgb" "integer xresolution" 8 "integer yresolution" 8
        \\TransformTimes 2 4
        \\Camera "perspective"
        \\WorldBegin
        \\ObjectBegin "carrier"
        \\AttributeBegin
        \\Translate -2 0 0
        \\Shape "sphere" "float radius" 0.125
        \\AttributeEnd
        \\ActiveTransform EndTime
        \\Translate 2 0 0
        \\ActiveTransform All
        \\Shape "sphere" "float radius" 0.125
        \\ObjectEnd
        \\AttributeBegin
        \\ActiveTransform EndTime
        \\Translate 0 2 0
        \\Scale 3 1 1
        \\ActiveTransform All
        \\ObjectInstance "carrier"
        \\AttributeEnd
        \\Translate 0 -5 0
        \\ObjectInstance "carrier"
        \\Identity
        \\ObjectBegin "swing"
        \\Translate 2 0 0
        \\Shape "sphere" "float radius" 0.125
        \\ObjectEnd
        \\Translate 0 8 0
        \\ActiveTransform StartTime
        \\Rotate -80 0 0 1
        \\ActiveTransform EndTime
        \\Rotate 80 0 0 1
        \\ActiveTransform All
        \\ObjectInstance "swing"
    ;
    var perr: ParseError = .{};
    var scene = try loadSceneString(t.allocator, text, "nested.pbrt", .{ .quiet = true }, &perr);
    defer scene.deinit();

    // Halfway through [2,4], x = 2 * 1 = 2, not (0 + 6) / 2 = 3.
    const probes = [_]struct { Float, Float, Float, bool }{
        .{ 0, 0, 0, true },
        .{ 2, 1, 3, true },
        .{ 3, 1, 3, false },
        .{ 0, 1, 3, false },
        .{ 6, 2, 5, true },
        .{ -4, 1, 3, true },
        .{ 1, -5, 3, true },
        .{ 0, -5, 3, false },
        // The swinging instance reaches x=2 only between its endpoints.
        .{ 2, 8, 2, false },
        .{ 2, 8, 3, true },
        .{ 2, 8, 4, false },
    };
    for (probes) |probe| {
        const ray = Ray.init(Vec3.init(probe[0], probe[1], -5), Vec3.init(0, 0, 1), probe[2], -1);
        try t.expectEqual(probe[3], scene.intersect(ray, 10) != null);
        try t.expectEqual(probe[3], scene.intersectP(ray, 10));
        try t.expect(!scene.intersectP(ray, 4));
    }
}

test "transformed patterns match v4 at a fixed screen footprint" {
    const src =
        \\WorldBegin
        \\AttributeBegin
        \\Translate 0.26 0.13 0.42
        \\Rotate 37 1 2 3
        \\Scale 0.85 0.42 1.3
        \\Texture "direction-float" "float" "directionmix" "float tex1" 0.07 "float tex2" 0.81 "vector3 dir" [0.24 0.95 0.19]
        \\Texture "bilerp-planar-float" "float" "bilerp" "float v00" 0.07 "float v10" 0.81 "string mapping" "planar" "vector3 v1" [0.94 0.77 -0.29] "vector3 v2" [0.1 0.28 0.85]
        \\Texture "wrinkled" "float" "wrinkled" "integer octaves" 5 "float roughness" 0.65
        \\Texture "marble" "spectrum" "marble" "float scale" 5 "float variation" 0.36
        \\AttributeEnd
        \\Shape "sphere"
    ;
    var scene = try loadSceneString(std.testing.allocator, src, "patterns.pbrt", .{}, null);
    defer scene.deinit();
    const ctx = tex.TexEvalContext{
        .p = Vec3.init(-1.5, -0.875, -1.75),
        .n = Vec3.init(0.6, 0.0, 0.8),
        .uv = Vec2.init(0.4375, -0.4375),
        .dpdx = Vec3.init(0.015625, 0.015625, -0.0078125),
        .dpdy = Vec3.init(0.015625, -0.03125, 0.015625),
    };
    const wl = SampledWavelengths{ .lambda = .{ 420, 510, 610, 700 } };
    const expected: [4]Float = if (types.float_as_double)
        .{ 0x1.b9c84ef4784d2p-2, -0x1.b4d664bff6b16p+2, 0x1.f5f410540fa9dp-2, 0x1.ad7f7b3782945p-1 }
    else
        .{ 0x1.b9c84ep-2, -0x1.b4d666p+2, 0x1.f5f40ep-2, 0x1.ad7f94p-1 };
    var count: usize = 0;
    for (scene.textures.float_texs.items, 0..) |entry, i| {
        if (entry == .constant) continue;
        try std.testing.expect(count < 3);
        try std.testing.expectEqual(expected[count], scene.textures.evalFloat(@intCast(i), &ctx));
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), count);
    try std.testing.expect(scene.textures.spec_texs.items.len != 0);
    try std.testing.expectEqual(expected[3], scene.textures.evalSpectrum(0, &ctx, &wl)[0]);
}

test "Scene all materials, procedural textures, shapes, media, animated transform & GBufferFilm" {
    const t = std.testing;
    const alloc = t.allocator;

    const rich_scene =
        \\Option "rendercoordsys" "world"
        \\Camera "orthographic" "float shutteropen" [ 0 ] "float shutterclose" [ 1 ]
        \\PixelFilter "lanczos" "float xradius" [ 3 ] "float yradius" [ 3 ] "float tau" [ 3 ]
        \\Film "gbuffer" "integer xresolution" [ 32 ] "integer yresolution" [ 24 ]
        \\Sampler "stratified" "integer xsamples" [ 2 ] "integer ysamples" [ 2 ]
        \\Integrator "bdpt" "integer maxdepth" [ 6 ] "string lightsampler" "power"
        \\
        \\WorldBegin
        \\
        \\MakeNamedMedium "milk" "string type" "homogeneous" "string preset" "Wholemilk"
        \\MakeNamedMedium "ugrid" "string type" "uniformgrid"
        \\    "integer nx" [ 2 ] "integer ny" [ 2 ] "integer nz" [ 2 ]
        \\    "float density" [ 0.5 0.5 0.5 0.5 0.5 0.5 0.5 0.5 ]
        \\    "rgb sigma_a" [ 0.1 0.1 0.1 ] "rgb sigma_s" [ 0.4 0.4 0.4 ]
        \\MakeNamedMedium "rgrid" "string type" "rgbgrid"
        \\    "integer nx" [ 1 ] "integer ny" [ 1 ] "integer nz" [ 1 ]
        \\    "rgb sigma_a" [ 0.2 0.1 0.05 ] "rgb sigma_s" [ 0.3 0.3 0.3 ]
        \\
        \\Texture "f_const" "float" "constant" "float value" [ 0.25 ]
        \\Texture "f_scale" "float" "scale" "texture tex" "f_const" "float scale" [ 2.0 ]
        \\Texture "f_mix" "float" "mix" "float tex1" [ 0.1 ] "float tex2" [ 0.9 ] "texture amount" "f_const"
        \\Texture "f_dmix" "float" "directionmix" "float tex1" [ 0.2 ] "float tex2" [ 0.8 ] "vector3 dir" [ 0 1 0 ]
        \\Texture "f_bilerp" "float" "bilerp" "float v00" [ 0 ] "float v01" [ 0.5 ] "float v10" [ 0.5 ] "float v11" [ 1 ]
        \\Texture "f_chk3" "float" "checkerboard" "integer dimension" [ 3 ]
        \\Texture "f_dots" "float" "dots" "float inside" [ 1 ] "float outside" [ 0 ]
        \\Texture "f_fbm" "float" "fbm" "integer octaves" [ 4 ] "float roughness" [ 0.5 ]
        \\Texture "f_wrink" "float" "wrinkled" "integer octaves" [ 4 ]
        \\Texture "f_wind" "float" "windy"
        \\Texture "f_marb" "float" "marble" "integer octaves" [ 4 ]
        \\Texture "s_marb" "spectrum" "marble" "integer octaves" [ 4 ]
        \\Texture "s_dots" "spectrum" "dots" "rgb inside" [ 0.9 0.1 0.1 ] "rgb outside" [ 0.1 0.9 0.1 ]
        \\Texture "s_bilerp" "spectrum" "bilerp" "rgb v00" [ 1 0 0 ] "rgb v01" [ 0 1 0 ] "rgb v10" [ 0 0 1 ] "rgb v11" [ 1 1 1 ]
        \\
        \\LightSource "spot" "point3 from" [ 0 5 0 ] "point3 to" [ 0 0 0 ] "rgb I" [ 10 10 10 ] "float coneangle" [ 40 ]
        \\
        \\# Conductor cylinder at (0, 0, 0)
        \\AttributeBegin
        \\    Material "conductor" "float roughness" [ 0.1 ] "texture bumpmap" "f_fbm"
        \\    Shape "cylinder" "float radius" [ 0.5 ] "float zmin" [ -1 ] "float zmax" [ 1 ]
        \\AttributeEnd
        \\
        \\# CoatedDiffuse disk at (2, 0, 0)
        \\AttributeBegin
        \\    Translate 2 0 0
        \\    Material "coateddiffuse" "texture reflectance" "s_marb" "float roughness" [ 0.05 ]
        \\    Shape "disk" "float height" [ 0 ] "float radius" [ 0.8 ]
        \\AttributeEnd
        \\
        \\# CoatedConductor + ThinDielectric + DiffuseTransmission + Hair
        \\AttributeBegin
        \\    Translate 4 0 0
        \\    Material "coatedconductor" "float interface.roughness" [ 0.05 ] "float conductor.roughness" [ 0.1 ]
        \\    Shape "sphere" "float radius" [ 0.5 ]
        \\AttributeEnd
        \\
        \\AttributeBegin
        \\    Translate 6 0 0
        \\    Material "thindielectric" "float eta" [ 1.5 ]
        \\    Shape "sphere" "float radius" [ 0.5 ]
        \\AttributeEnd
        \\
        \\AttributeBegin
        \\    Translate 8 0 0
        \\    Material "diffusetransmission" "texture reflectance" "s_dots" "texture transmittance" "s_bilerp"
        \\    Shape "sphere" "float radius" [ 0.5 ]
        \\AttributeEnd
        \\
        \\AttributeBegin
        \\    Translate 10 0 0
        \\    Material "hair" "float eumelanin" [ 1.3 ] "float beta_m" [ 0.3 ] "float beta_n" [ 0.3 ]
        \\    Shape "curve" "string type" "ribbon" "string basis" "bspline" "integer degree" [ 3 ]
        \\        "float width" [ 0.1 ]
        \\        "point3 P" [ -0.5 0 0  -0.2 0.1 0  0.2 -0.1 0  0.5 0 0 ]
        \\        "normal N" [ 0 0 -1  0 0 -1 ]
        \\AttributeEnd
        \\
        \\# LoopSubdiv cube tetrahedron at (12, 0, 0)
        \\AttributeBegin
        \\    Translate 12 0 0
        \\    Material "diffuse" "rgb reflectance" [ 0.6 0.6 0.6 ]
        \\    Shape "loopsubdiv" "integer levels" [ 1 ]
        \\        "integer indices" [ 0 1 2  0 2 3  0 3 1  1 3 2 ]
        \\        "point3 P" [ 0 0.5 0  -0.5 -0.5 0.5  0.5 -0.5 0.5  0 -0.5 -0.5 ]
        \\AttributeEnd
        \\
        \\# Animated sphere via TransformTimes + ActiveTransform
        \\AttributeBegin
        \\    TransformTimes 0 1
        \\    ActiveTransform StartTime
        \\    Translate 14 0 0
        \\    ActiveTransform EndTime
        \\    Translate 14 1 0
        \\    ActiveTransform All
        \\    Material "diffuse" "rgb reflectance" [ 0.3 0.7 0.3 ]
        \\    Shape "sphere" "float radius" [ 0.4 ]
        \\AttributeEnd
        \\
    ;

    var perr: ParseError = .{};
    var scene = try loadSceneString(alloc, rich_scene, "rich.pbrt", .{ .quiet = true }, &perr);
    defer scene.deinit();

    try t.expectEqual(fc.FilmKind.gbuffer, scene.film.kind);
    try t.expectEqual(fc.CameraKind.orthographic, scene.camera.kind);
    try t.expectEqual(sampling.SamplerKind.stratified, scene.sampler.kind);
    try t.expectEqual(IntegratorKind.bdpt, scene.integrator.kind);
    try t.expectEqual(lights.LightSamplerKind.power, scene.integrator.light_sampler_kind);
    try t.expectEqual(@as(usize, 3), scene.media.items.items.len);
    try t.expectEqual(@as(i64, 1), scene.n_instances); // animated sphere wrapped in anon proto!

    var swl = spec.sampleVisibleWavelengths(0.5);
    // Test intersections & BSDF evaluation across all 7 shapes/materials
    const test_rays = [_]Ray{
        Ray.init(Vec3.init(0.0, -5.0, 0.0), Vec3.init(0.0, 1.0, 0.0), 0.0, -1), // conductor cylinder (Z-axis)
        Ray.init(Vec3.init(2.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1), // coateddiffuse disk
        Ray.init(Vec3.init(4.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1), // coatedconductor sphere
        Ray.init(Vec3.init(6.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1), // thindielectric sphere
        Ray.init(Vec3.init(8.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1), // diffusetransmission sphere
        Ray.init(Vec3.init(10.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1), // hair ribbon bspline curve
        Ray.init(Vec3.init(12.0, -0.1, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1), // loopsubdiv mesh
    };
    for (test_rays) |ray| {
        const h = scene.intersect(ray, 20.0) orelse return error.TestUnexpectedResult;
        var si = h.si;
        const bsdf = scene.evalBsdf(&si, &swl, -1.0, true, .radiance, null) orelse return error.TestUnexpectedResult;
        try t.expect(bsdf.isValid());
    }

    // Animated sphere at x=14: at time=0 centered at y=0; at time=1 centered at y=1!
    const r_t0 = Ray.init(Vec3.init(14.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1);
    const r_t1 = Ray.init(Vec3.init(14.0, 1.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 1.0, -1);
    try t.expect(scene.intersect(r_t0, 20.0) != null);
    try t.expect(scene.intersect(r_t1, 20.0) != null);
    const r_miss_t1 = Ray.init(Vec3.init(14.0, 0.0, -5.0), Vec3.init(0.0, 0.0, 1.0), 1.0, -1);
    try t.expect(scene.intersect(r_miss_t1, 20.0) == null);
}

test "required PLY reports the first imported shape even when shared by an area light" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = fs.defaultIo();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const main = try std.fs.path.join(t.allocator, &.{ dir, "main.pbrt" });
    defer t.allocator.free(main);
    const mesh =
        "ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\n" ++
        "element face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n0 1 0\n3 0 1 2\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "valid.ply", .data = mesh });
    try tmp.dir.writeFile(io, .{ .sub_path = "part.pbrt", .data =
        \\AreaLightSource "diffuse"
        \\  Shape "plymesh" "string filename" "required.ply"
    });
    try fs.writeFile(main,
        \\Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        \\WorldBegin
        \\Shape "plymesh" "string filename" "valid.ply"
        \\Import "part.pbrt"
        \\Shape "plymesh" "string filename" "required.ply"
    );
    var err: ParseError = .{};
    for (0..2) |i| {
        if (i == 1) try tmp.dir.writeFile(io, .{ .sub_path = "required.ply", .data = "ply\n" });
        try t.expectError(LoadError.InvalidScene, loadSceneFile(t.allocator, main, .{ .quiet = true }, &err));
        try t.expect(std.mem.endsWith(u8, err.filename(), "part.pbrt"));
        try t.expectEqual(@as(u32, 2), err.line);
        try t.expectEqual(@as(u32, 3), err.column);
        try t.expect(std.mem.indexOf(u8, err.message(), "PLY") != null);
        try t.expect(std.mem.indexOf(u8, err.message(), "required.ply") != null);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "required.ply", .data = mesh });
    var scene = try loadSceneFile(t.allocator, main, .{ .quiet = true }, &err);
    defer scene.deinit();
    try t.expectEqual(3, scene.n_shapes);
    try t.expectEqual(1, scene.lights.len);

    const empty = "WorldBegin\n  Shape \"plymesh\" \"string filename\" \"\"\n";
    try t.expectError(LoadError.ParseFailed, loadSceneString(t.allocator, empty, main, .{ .quiet = true }, &err));
    try t.expect(err.line == 2 and err.column == 3);
    try t.expect(std.mem.indexOf(u8, err.message(), "filename") != null);
}

test "PLY geometry and area lights need at least one supported face" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = fs.defaultIo();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const file = try std.fs.path.join(t.allocator, &.{ dir, "faces.pbrt" });
    defer t.allocator.free(file);
    const cases = [_]struct { count: u8, faces: []const u8, usable: bool }{
        .{ .count = 0, .faces = "", .usable = false },
        .{ .count = 1, .faces = "5 0 1 2 4 3\n", .usable = false },
        .{ .count = 2, .faces = "5 0 1 2 4 3\n3 0 1 3\n", .usable = true },
        .{ .count = 1, .faces = "4 0 1 2 3\n", .usable = true },
    };
    for (cases) |case| {
        var data: [512]u8 = undefined;
        const mesh = try std.fmt.bufPrint(&data, "ply\nformat ascii 1.0\nelement vertex 5\n" ++
            "property float x\nproperty float y\nproperty float z\nelement face {d}\n" ++
            "property list uchar int vertex_indices\nend_header\n" ++
            "0 0 0\n1 0 0\n1 1 0\n0 1 0\n0.5 1.5 0\n{s}", .{ case.count, case.faces });
        try tmp.dir.writeFile(io, .{ .sub_path = "faces.ply", .data = mesh });
        for ([_][]const u8{ "", "AreaLightSource \"diffuse\"" }, 0..) |light, count| {
            var text: [256]u8 = undefined;
            const src = try std.fmt.bufPrint(&text, "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n" ++
                "WorldBegin\n{s}\n  Shape \"plymesh\" \"string filename\" \"faces.ply\"\n", .{light});
            var err: ParseError = .{};
            const result = loadSceneString(t.allocator, src, file, .{ .quiet = true }, &err);
            if (case.usable) {
                var scene = try result;
                defer scene.deinit();
                const ray = Ray.init(Vec3.init(0.25, 0.25, -1), Vec3.init(0, 0, 1), 0, -1);
                try t.expect(scene.intersectPAlpha(ray, 5, 0.5));
                try t.expectEqual(count, scene.lights.len);
            } else {
                try t.expectError(LoadError.InvalidScene, result);
                try t.expectEqualStrings(file, err.filename());
                try t.expect(err.line == 4 and err.column == 3);
                try t.expect(std.mem.indexOf(u8, err.message(), "faces.ply") != null);
                try t.expect(std.mem.indexOf(u8, err.message(), "no triangles or quads") != null);
            }
        }
    }
}

test "extreme PLY edge lengths and a midpoint that rounds to an endpoint" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = @splat(0);
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const main = try std.fs.path.join(t.allocator, &.{ dir, "p7_edge.pbrt" });
    defer t.allocator.free(main);
    const mesh_path = try std.fs.path.join(t.allocator, &.{ dir, "p7_edge.ply" });
    defer t.allocator.free(mesh_path);
    try fs.writeFile(mesh_path,
        \\ply
        \\format ascii 1.0
        \\element vertex 3
        \\property float x
        \\property float y
        \\property float z
        \\property float nx
        \\property float ny
        \\property float nz
        \\property float u
        \\property float v
        \\element face 1
        \\property list uchar int vertex_indices
        \\property int face_indices
        \\end_header
        \\0 0 0 0 0 1 0 0
        \\1 0 0 0 0 1 1 0
        \\0 1 0 0 0 1 0 1
        \\3 0 1 2 17
    );
    const prefix = "Option \"displacementedgescale\" 1\n" ++
        "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\n" ++
        "WorldBegin\n" ++
        "Texture \"flat\" \"float\" \"constant\" \"float value\" 0\n";
    const shape = "\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" ";
    const large = if (types.float_as_double) "1e+170" else "1e+024";
    const small = if (types.float_as_double) "1e-170" else "1e-024";
    const translate = if (types.float_as_double) "4503599627370496" else "8388608";
    const cases = [_]struct { text: []const u8, triangles: i32, vertices: i32 }{
        .{ .text = prefix ++ "Scale 1 1 1" ++ shape ++ "1\n", .triangles = 4, .vertices = 6 },
        .{ .text = prefix ++ "Scale " ++ large ++ " " ++ large ++ " " ++ large ++ shape ++ large ++ "\n", .triangles = 4, .vertices = 6 },
        .{ .text = prefix ++ "Scale " ++ small ++ " " ++ small ++ " " ++ small ++ shape ++ small ++ "\n", .triangles = 4, .vertices = 6 },
        .{ .text = prefix ++ "Scale " ++ large ++ " " ++ large ++ " " ++ large ++ shape ++ (if (types.float_as_double) "2e+170\n" else "2e+024\n"), .triangles = 1, .vertices = 3 },
        .{ .text = prefix ++ "Translate " ++ translate ++ " 0 0\nScale 1 1e-9 1" ++ shape ++ "1\n", .triangles = 1, .vertices = 3 },
        .{ .text = prefix ++ (if (types.float_as_double) "Scale 1.17e18 3e16 1" else "Scale 1.01e18 2e16 1") ++ shape ++ (if (types.float_as_double) "1.1703845521878697e18\n" else "1.0101979546543718e18\n"), .triangles = 1, .vertices = 3 },
    };
    for (cases) |case| {
        try fs.writeFile(main, case.text);
        var err: ParseError = .{};
        var scene = try loadSceneFile(t.allocator, main, .{}, &err);
        defer scene.deinit();
        try t.expectEqual(1, scene.tri_meshes.len);
        const mesh = scene.tri_meshes[0];
        try t.expectEqual(case.triangles, mesh.n_tris);
        try t.expectEqual(case.vertices, mesh.n_verts);
        try t.expect(mesh.face_indices != null);
        for (mesh.face_indices.?) |face| try t.expectEqual(17, face);
    }
}

test "spectrum tables retain all knots after a nested Include" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = @splat(0);
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const sub = try std.fs.path.join(alloc, &.{ dir, "sub" });
    try std.Io.Dir.createDirAbsolute(fs.defaultIo(), sub, .default_dir);
    const entry = try std.fs.path.join(alloc, &.{ dir, "main.pbrt" });
    try fs.writeFile(entry,
        \\Film "rgb" "integer xresolution" 8 "integer yresolution" 8
        \\WorldBegin
        \\Include "sub/glass.pbrt"
    );
    try fs.writeFile(try std.fs.path.join(alloc, &.{ sub, "glass.pbrt" }),
        \\Material "dielectric" "spectrum eta" [450 1.25 475 1.75 500 1.375 525 1.5 550 1.875 625 1.3125 650 1.75]
        \\Shape "sphere"
        \\Material "dielectric" "spectrum eta" "ior.spd"
        \\Shape "sphere"
        \\Material "dielectric" "spectrum eta" "curve"
        \\Shape "sphere"
    );
    const table = "# glass\n450 1.25\n475 1.75\n500 1.375\n525 1.5\n550 1.875\n625 1.3125\n650 1.75\n";
    try fs.writeFile(try std.fs.path.join(alloc, &.{ dir, "ior.spd" }), table);
    try fs.writeFile(try std.fs.path.join(alloc, &.{ dir, "curve" }), table);
    try fs.writeFile(try std.fs.path.join(alloc, &.{ sub, "ior.spd" }), "450 1.875\n650 2\n");
    var err: ParseError = .{};
    var scene = try loadSceneFile(t.allocator, entry, .{}, &err);
    defer scene.deinit();
    try t.expectEqual(4, scene.materials.materials.items.len);
    var si = SurfaceInteraction{};
    si.wo = Vec3.init(0, 0, 1);
    si.n = si.wo;
    si.shading.n = si.n;
    si.dpdu = Vec3.init(1, 0, 0);
    si.shading.dpdu = si.dpdu;
    si.dpdv = Vec3.init(0, 1, 0);
    si.shading.dpdv = si.dpdv;
    for (scene.materials.materials.items[1..], 1..) |*mat, id| {
        try t.expect(mat.data == .dielectric);
        const curve = &mat.data.dielectric.eta_spec;
        si.material_id = @intCast(id);
        const wavelengths = [_]Float{ 449.5, 450, 475, 550, 600, 650, 650.5 };
        const expected = [_]Float{ 0, 1.25, 1.75, 1.875, 1.5, 1.75, 0 };
        for (wavelengths, expected) |lambda, value| {
            try t.expectEqual(value, curve.evalLambda(lambda));
            var swl = spec.sampleVisibleWavelengths(0.4);
            swl.lambda[0] = lambda;
            const bsdf = scene.materials.evalBsdf(&scene.textures, si.material_id, &si, &swl, 0.5, true, .radiance, null).?;
            try t.expect(swl.secondary_terminated);
            try t.expectEqual(if (value == 0) @as(Float, 1) else value, bsdf.bxdf.dielectric.eta);
        }
    }
}

test "Import keeps inclusion history and isolates the final directive" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = @splat(0);
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const main = try std.fs.path.join(t.allocator, &.{ dir, "entry.pbrt" });
    defer t.allocator.free(main);
    const sub = try std.fs.path.join(t.allocator, &.{ dir, "part.pbrt" });
    defer t.allocator.free(sub);
    try fs.writeFile(main,
        \\Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        \\WorldBegin
        \\Import "part.pbrt"
        \\Shape "sphere"
    );
    try fs.writeFile(sub, "Translate 4 0 0\nShape \"sphere\"\n");
    var err: ParseError = .{};
    var scene = try loadSceneFile(t.allocator, main, .{}, &err);
    defer scene.deinit();
    for ([_]Float{ 0, 4 }) |x| {
        const ray = Ray.init(Vec3.init(x, 0, -3), Vec3.init(0, 0, 1), 0, -1);
        try t.expect(scene.intersect(ray, 5) != null);
    }
    try fs.writeFile(sub, "Import \"entry.pbrt\"\n");
    try t.expectError(LoadError.ParseFailed, loadSceneFile(t.allocator, main, .{}, &err));
    try t.expect(std.mem.indexOf(u8, err.message(), "recursive") != null);
}

test "unknown color space preserves the current selection and later directives still apply" {
    const t = std.testing;
    const cases = [_]struct { []const u8, ColorSpaceId }{
        .{ "ColorSpace \"no-such-space\"", .srgb },
        .{ "ColorSpace \"rec2020\"\nColorSpace \"no-such-space\"", .rec2020 },
        .{ "ColorSpace \"DCI-P3\"\nColorSpace \"no-such-space\"", .dci_p3 },
        .{ "ColorSpace \"DCIP3\"\nColorSpace \"no-such-space\"", .dci_p3 },
        .{ "ColorSpace \"no-such-space\"\nColorSpace \"ACES2065-1\"", .aces2065_1 },
        .{ "ColorSpace \"Rec2020\"\nColorSpace \"no-such-space\"\nColorSpace \"sRGB\"", .srgb },
    };
    for (cases) |case| {
        var buf: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\{s}
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\ColorSpace "srgb"
            \\WorldBegin
        , .{case[0]});
        var scene = try loadSceneString(t.allocator, src, "colors.pbrt", .{ .quiet = true }, null);
        defer scene.deinit();
        try t.expectEqual(case[1], scene.color_space.id);
    }

    const bad = "ColorSpace \"rec2020\"\nColorSpace unquoted\nWorldBegin\n";
    var err: ParseError = .{};
    try t.expectError(LoadError.ParseFailed, loadSceneString(t.allocator, bad, "bad.pbrt", .{ .quiet = true }, &err));
    try t.expect(std.mem.indexOf(u8, err.message(), "expected quoted string") != null);
    try t.expectEqual(2, err.line);
}

test "named coordinate systems survive table growth, redefinition and transform scopes" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\AttributeEnd
        \\Translate 2 0 0
        \\CoordinateSystem "anchor"
        \\CoordinateSystem "n1"
        \\CoordinateSystem "n2"
        \\CoordinateSystem "n3"
        \\CoordinateSystem "n4"
        \\CoordinateSystem "n5"
        \\CoordinateSystem "n6"
        \\CoordinateSystem "n7"
        \\CoordinateSystem "n8"
        \\Translate 3 0 0
        \\CoordinateSystem "n1"
        \\TransformBegin
        \\  CoordSysTransform "anchor"
        \\  CoordSysTransform "missing"
        \\  Shape "sphere" "float radius" 0.5
        \\TransformEnd
        \\Shape "sphere" "float radius" 0.25
        \\Identity
        \\CoordSysTransform "n1"
        \\Translate 0 3 0
        \\Shape "sphere" "float radius" 0.5
    ;
    var scene = try loadSceneString(t.allocator, src, "coords.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(3, scene.n_shapes);
    const probes = [_][3]Float{ .{ 2, 0, 4.5 }, .{ 5, 0, 4.75 }, .{ 5, 3, 4.5 } };
    for (probes) |p| {
        const ray = Ray.init(Vec3.init(p[0], p[1], -5), Vec3.init(0, 0, 1), 0, -1);
        const hit = scene.intersect(ray, 10) orelse return error.TestUnexpectedResult;
        try t.expectApproxEqAbs(p[2], hit.t_hit, 1e-6);
    }
    const miss = Ray.init(Vec3.init(2, 3, -5), Vec3.init(0, 0, 1), 0, -1);
    try t.expect(!scene.intersectP(miss, 10));
}

test "curve batching preserves material changes and nonuniform width" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\MakeNamedMaterial "a" "string type" "diffuse"
        \\MakeNamedMaterial "b" "string type" "dielectric"
        \\Scale 10 1 1
        \\NamedMaterial "a"
        \\Shape "curve" "string type" "cylinder" "float width" 1 "point3 P" [0 -2 0 0 -1 0 0 1 0 0 2 0]
        \\NamedMaterial "a"
        \\Shape "curve" "string type" "cylinder" "float width" 1 "point3 P" [2 -2 0 2 -1 0 2 1 0 2 2 0]
        \\NamedMaterial "b"
        \\Shape "curve" "string type" "cylinder" "float width" 1 "point3 P" [4 -2 0 4 -1 0 4 1 0 4 2 0]
    ;
    var scene = try loadSceneString(t.allocator, src, "curves.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(2, scene.n_shapes);
    for (0..3) |i| {
        var ray = Ray.init(Vec3.init(@floatFromInt(20 * i + 3), 0, -5), Vec3.init(0, 0, 1), 0, -1);
        const hit = scene.intersect(ray, 10) orelse return error.TestUnexpectedResult;
        const mat = scene.materials.get(hit.si.material_id) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(material.MaterialKind, if (i < 2) .diffuse else .dielectric), mat.kind());
        ray.o.x += 3;
        try t.expect(!scene.intersectP(ray, 10));
    }
}

test "shared Ptex, point-filtered images and measured data have one owner per asset" {
    const t = std.testing;
    const src =
        \\Option "disabletexturefiltering" true
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Texture "a" "float" "ptex" "string filename" "../ll/tests/data/test.ptx"
        \\Texture "b" "spectrum" "ptex" "string filename" "../ll/tests/data/test.ptx"
        \\Texture "pt" "spectrum" "imagemap" "string filename" "../ll/tests/data/tex8.png" "string filter" "point"
        \\Texture "pt2" "float" "imagemap" "string filename" "../ll/tests/data/tex8.png" "string filter" "point"
        \\Material "measured" "string filename" "../ll/tests/data/measured.bsdf"
        \\Shape "sphere"
        \\Translate 3 0 0
        \\Material "measured" "string filename" "../ll/tests/data/measured.bsdf"
        \\Shape "sphere"
    ;
    var scene = try loadSceneString(t.allocator, src, "assets.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(1, scene.textures.ptexs.items.len);
    try t.expectEqual(1, scene.textures.mipmaps.items.len);
    try t.expect(scene.textures.mipmaps.items[0].filter_mode == .point);
    try t.expectEqual(1, scene.materials.owned_measured.items.len);
    var measured: usize = 0;
    for (scene.materials.materials.items) |mat| {
        if (mat.data != .measured) continue;
        try t.expect(mat.data.measured.data == scene.materials.owned_measured.items[0]);
        measured += 1;
    }
    try t.expectEqual(2, measured);
}

test "function integrator diagnostics identify the directive before integration" {
    const t = std.testing;
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "halton", "invalid-function", "invalid-function: function for FunctionIntegrator unknown" },
        .{ "sobol", "step", "paddedsobol" },
    };
    for (cases) |case| {
        var buf: [320]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\Sampler "{s}"
            \\  Integrator "function" "string function" "{s}"
            \\WorldBegin
        , .{ case[0], case[1] });
        var err: ParseError = .{};
        try t.expectError(LoadError.InvalidScene, loadSceneString(t.allocator, src, "func.pbrt", .{ .quiet = true }, &err));
        try t.expect(std.mem.indexOf(u8, err.message(), case[2]) != null);
        try t.expectEqualStrings("func.pbrt", err.filename());
        try t.expectEqual(3, err.line);
        try t.expectEqual(3, err.column);
    }
}

test "only the final integrator name is validated with its directive location" {
    const t = std.testing;
    for ([_][]const u8{ "missing-integrator", "Path", "" }) |name| {
        var buf: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\Integrator "path"
            \\  Integrator "{s}"
            \\WorldBegin
        , .{name});
        var err: ParseError = .{};
        if (loadSceneString(t.allocator, src, "integrator.pbrt", .{ .quiet = true }, &err)) |result| {
            var scene = result;
            scene.deinit();
            return error.TestUnexpectedResult;
        } else |failure| try t.expectEqual(LoadError.InvalidScene, failure);
        var msg: [96]u8 = undefined;
        const expected = try std.fmt.bufPrint(&msg, "{s}: integrator type unknown.", .{name});
        try t.expectEqualStrings(expected, err.message());
        try t.expectEqualStrings("integrator.pbrt", err.filename());
        try t.expectEqual(3, err.line);
        try t.expectEqual(3, err.column);
    }
}

test "integrator replacement, aliases and wavefront preserve effective selection" {
    const t = std.testing;
    const cases = [_]struct { []const u8, bool, IntegratorKind }{
        .{ "", false, .volpath },
        .{ "Integrator \"obsolete\"\nIntegrator \"path\"", false, .path },
        .{ "Integrator \"ao\"", false, .ao },
        .{ "Integrator \"ambientocclusion\"", false, .ao },
        .{ "Integrator \"obsolete\"\nOption \"wavefront\" true", false, .volpath },
        .{ "Integrator \"obsolete\"", true, .volpath },
        .{ "Option \"wavefront\" false\nIntegrator \"obsolete\"", true, .volpath },
    };
    for (cases, 0..) |case, i| {
        var buf: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            \\{s}
            \\WorldBegin
        , .{case[0]});
        const opts = SceneOverrides{ .quiet = true, .use_wavefront = case[1] };
        var scene = try loadSceneString(t.allocator, src, "integrator.pbrt", opts, null);
        defer scene.deinit();
        try t.expectEqual(case[2], scene.integrator.kind);
        try t.expectEqual(i >= 4, scene.use_wavefront or opts.use_wavefront);
    }
    var scene = try loadSceneString(t.allocator,
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\Integrator "obsolete"
        \\WorldBegin
    , "override.pbrt", .{ .quiet = true, .integrator_override = "bdpt" }, null);
    defer scene.deinit();
    try t.expectEqual(IntegratorKind.bdpt, scene.integrator.kind);
}

test "ZSobol rounds integer counts down and preserves the complete sample sequence" {
    const t = std.testing;
    const cases = [_]struct { i32, i32 }{
        .{ 0, 1 },   .{ 1, 1 },   .{ 2, 2 },   .{ 3, 2 },   .{ 15, 8 },             .{ 16, 16 },
        .{ 17, 16 }, .{ 31, 16 }, .{ 32, 32 }, .{ 33, 32 }, .{ 16777215, 8388608 }, .{ std.math.maxInt(i32), 1 << 30 },
    };
    for (cases) |case| {
        var s = try Sampler.init(t.allocator, .zsobol, case[0], Point2i.init(8, 8), .fast_owen, 41);
        defer s.deinit(t.allocator);
        try t.expectEqual(case[1], s.spp);
        try t.expectEqual(case[1], @as(i32, 1) << @intCast(s.zsobol_log2_spp));
    }
    var a = try Sampler.init(t.allocator, .zsobol, 17, Point2i.init(8, 8), .fast_owen, 41);
    defer a.deinit(t.allocator);
    var b = try Sampler.init(t.allocator, .zsobol, 16, Point2i.init(8, 8), .fast_owen, 41);
    defer b.deinit(t.allocator);
    for (0..16) |i| {
        a.startPixel(Point2i.init(1, 0), @intCast(i), 0);
        b.startPixel(Point2i.init(1, 0), @intCast(i), 0);
        try t.expectEqual(a.getPixel2D(), b.getPixel2D());
        try t.expectEqual(a.get1D(), b.get1D());
    }
}

test "sampler quick and CLI overrides follow per-sampler precedence at parse and render time" {
    const t = std.testing;
    const cases = [_]struct { []const u8, sampling.SamplerKind, [4]i32 }{
        .{ "\"independent\"", .independent, .{ 4, 33, 4, 33 } },
        .{ "\"independent\" \"integer pixelsamples\" 17", .independent, .{ 17, 33, 17, 33 } },
        .{ "\"random\" \"integer pixelsamples\" 17", .independent, .{ 17, 33, 17, 33 } },
        .{ "\"zsobol\" \"integer pixelsamples\" 17", .zsobol, .{ 16, 32, 1, 1 } },
        .{ "\"halton\" \"integer pixelsamples\" 17", .halton, .{ 17, 33, 1, 1 } },
        .{ "\"sobol\" \"integer pixelsamples\" 17", .sobol, .{ 17, 33, 1, 1 } },
        .{ "\"paddedsobol\" \"integer pixelsamples\" 17", .padded_sobol, .{ 17, 33, 1, 1 } },
        .{ "\"pmj02bn\" \"integer pixelsamples\" 17", .pmj02bn, .{ 17, 33, 1, 1 } },
        .{ "\"stratified\" \"integer xsamples\" 3 \"integer ysamples\" 5", .stratified, .{ 15, 33, 1, 1 } },
    };
    for (cases) |case| {
        var buf: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 8 "integer yresolution" 8
            \\Sampler {s}
            \\WorldBegin
        , .{case[0]});
        for (case[2], 0..) |count, j| {
            var opts = SceneOverrides{ .quiet = true, .quick = j >= 2, .spp_override = if (j & 1 != 0) 33 else 0 };
            var scene = try loadSceneString(t.allocator, src, "spp.pbrt", opts, null);
            defer scene.deinit();
            try t.expectEqual(case[1], scene.sampler.kind);
            try t.expectEqual(count, scene.sampler.spp);
            try t.expectEqual(count, scene.renderSpp(&opts));
            try t.expectEqual(if (opts.quick) @as(i32, 2) else 8, scene.film.full_resolution.x);
            opts.spp_override = 33;
            try t.expectEqual(case[2][j | 1], scene.renderSpp(&opts));
        }
    }
}

test "MLT quick mode scales mutations once independently of ZSobol" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 8 "integer yresolution" 8
        \\Sampler "zsobol" "integer pixelsamples" 17
        \\Integrator "mlt" "integer mutationsperpixel" 81 "integer bootstrapsamples" 320
        \\WorldBegin
    ;
    const cases = [_]struct { i32, bool, i32 }{
        .{ 0, false, 81 }, .{ 17, false, 17 }, .{ 0, true, 5 }, .{ 33, true, 2 }, .{ 3, true, 1 },
    };
    for (cases) |case| {
        const opts = SceneOverrides{ .quiet = true, .quick = case[1], .spp_override = case[0] };
        var scene = try loadSceneString(t.allocator, src, "mlt.pbrt", opts, null);
        defer scene.deinit();
        try t.expectEqual(case[2], scene.integrator.mlt_mutations_per_pixel);
        try t.expectEqual(case[2], scene.mltMutations(&opts));
        try t.expectEqual(if (opts.quick) @as(i32, 20) else 320, scene.integrator.mlt_bootstrap);
    }
}

test "portal without an image or L uses the active color space illuminant" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 4 "integer yresolution" 4
        \\WorldBegin
        \\ColorSpace "srgb"
        \\LightSource "infinite" "point3 portal" [-1 -1 2 1 -1 2 1 1 2 -1 1 2]
        \\LightSource "infinite" "point3 portal" [-1 -1 2 1 -1 2 1 1 2 -1 1 2] "spectrum L" "stdillum-D65"
        \\ColorSpace "aces2065-1"
        \\LightSource "infinite" "point3 portal" [-1 -1 2 1 -1 2 1 1 2 -1 1 2]
        \\LightSource "infinite" "point3 portal" [-1 -1 2 1 -1 2 1 1 2 -1 1 2] "spectrum L" "illum-acesD60"
    ;
    var scene = try loadSceneString(t.allocator, src, "portal.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(4, scene.lights.len);
    try t.expectEqual(4, scene.infinite_lights.len);
    const swl = SampledWavelengths{ .lambda = .{ 450, 520, 610, 700 }, .pdf = spec.specSplat(1) };
    const ray = Ray.init(Vec3.init(0, 0, 4), Vec3.init(0, 0, -1), 0, -1);
    for (scene.lights, 0..) |*l, i| {
        try t.expect(l.* == .portal_image_infinite);
        const portal = &l.portal_image_infinite;
        try t.expect(portal.scale > 0);
        try t.expectEqual(1, portal.image.width);
        try t.expectEqual(1, portal.image.height);
        try t.expectEqual(3, portal.image.n_channels);
        const rgb = portal.image.pixels_f32 orelse return error.TestUnexpectedResult;
        if (i < 2) {
            for (rgb[0..3]) |v| try t.expectApproxEqAbs(@as(f32, 1), v, 1e-5);
        } else {
            try t.expect(rgb[0] > 1 and rgb[2] < 1);
        }
        if (i % 2 == 1) {
            const implicit = &scene.lights[i - 1].portal_image_infinite;
            try t.expectEqual(portal.scale, implicit.scale);
            try t.expectEqualSlices(f32, rgb[0..3], implicit.image.pixels_f32.?[0..3]);
            const le = implicit.le(ray, &swl);
            const expected = portal.le(ray, &swl);
            inline for (0..4) |ch| {
                try t.expect(le[ch] > 0);
                try t.expectEqual(expected[ch], le[ch]);
            }
        }
    }
}

test "a curve and its translated instances share one prototype and keep midpoint coordinates" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 4 "integer yresolution" 4
        \\WorldBegin
        \\Shape "curve" "string type" "cylinder" "integer splitdepth" 0 "float width" 0.25 "point3 P" [-0.75 0 2 -0.25 0 2 0.25 0 2 0.75 0 2]
        \\ObjectBegin "strand"
        \\Shape "curve" "string type" "cylinder" "integer splitdepth" 0 "float width" 0.25 "point3 P" [-0.75 0 2 -0.25 0 2 0.25 0 2 0.75 0 2]
        \\ObjectEnd
        \\AttributeBegin
        \\Translate 4 0 3
        \\ObjectInstance "strand"
        \\AttributeEnd
        \\Translate -4 0 1
        \\ObjectInstance "strand"
    ;
    var scene = try loadSceneString(t.allocator, src, "strand.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(1, scene.blas_list.len);
    try t.expectEqual(2, scene.n_instances);
    const centers = [_]Vec3{ Vec3.init(0, 0, 2), Vec3.init(4, 0, 5), Vec3.init(-4, 0, 3) };
    for (centers) |p| {
        var ray = Ray.init(Vec3.init(p.x, 0, 0), Vec3.init(0, 0, 1), 0, -1);
        try t.expect(!scene.intersectP(ray, p.z - 0.25));
        const hit = scene.intersect(ray, p.z + 0.25) orelse return error.TestUnexpectedResult;
        try t.expectEqual(p.z, hit.t_hit);
        try t.expectEqual(p, hit.si.p);
        try t.expectEqual(@as(Float, 0.5), hit.si.uv.x);
        try t.expectEqual(@as(Float, 0.5), hit.si.uv.y);
        ray.o.y = 0.25;
        try t.expect(!scene.intersectP(ray, 10));
    }
}

test "infinite lights read named, blackbody, piecewise and RGB emission with the requested scale" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 4 "integer yresolution" 4
        \\WorldBegin
        \\LightSource "infinite"
        \\LightSource "infinite" "spectrum L" "stdillum-D65"
        \\LightSource "infinite" "blackbody L" 6500
        \\LightSource "infinite" "blackbody L" [6500 2]
        \\LightSource "infinite" "blackbody L" [6500 2] "float scale" 0.5
        \\LightSource "infinite" "spectrum L" [440 0 450 1 460 1 470 0]
        \\LightSource "infinite" "rgb L" [0.25 0.5 1]
    ;
    var scene = try loadSceneString(t.allocator, src, "emission.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(7, scene.lights.len);
    try t.expectEqual(7, scene.infinite_lights.len);
    const swl = SampledWavelengths{ .lambda = .{ 440, 445, 455, 470 }, .pdf = spec.specSplat(1) };
    const ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0, -1);
    var le: [7]spec.SampledSpectrum = undefined;
    for (scene.lights, 0..) |*light, i| {
        try t.expect(light.* == .uniform_infinite and light.uniform_infinite.scale > 0);
        le[i] = light.le(ray, &swl);
    }
    const cs = spec.getColorSpace(.srgb);
    const daylight_scale = spec.specSplat(scene.lights[0].uniform_infinite.scale);
    const lamp_scale = spec.specSplat(scene.lights[2].uniform_infinite.scale);
    try t.expectEqual(spec.namedSpectrumSample(cs.illuminant_id, &swl) * daylight_scale, le[0]);
    try t.expectEqual(le[0], le[1]);
    try t.expectEqual(spec.blackbodySample(6500, true, &swl) * lamp_scale, le[2]);
    try t.expectEqual(spec.specSplat(2) * le[2], le[3]);
    try t.expectEqual(le[2], le[4]);
    try t.expect(le[5][0] == 0 and le[5][3] == 0 and le[5][2] > 0 and 2 * le[5][1] == le[5][2]);
    const rgb = spec.rgbIlluminantSample(cs, Vec3.init(0.25, 0.5, 1), &swl);
    try t.expectEqual(rgb * daylight_scale, le[6]);
}

test "film white balance and gain from ISO, shutter exposure and scale with default and explicit spherical mappings" {
    const t = std.testing;
    const Case = struct { mapping: []const u8, scale: []const u8, expected: fc.SphericalMapping, gain: Float };
    const cases = [_]Case{
        .{ .mapping = "", .scale = "", .expected = .equal_area, .gain = 2 },
        .{ .mapping = " \"string mapping\" \"equalarea\"", .scale = " \"float scale\" 0.5", .expected = .equal_area, .gain = 1 },
        .{ .mapping = " \"string mapping\" \"equirectangular\"", .scale = " \"float scale\" 2", .expected = .equirectangular, .gain = 4 },
    };
    const srgb = spec.getColorSpace(.srgb);
    const reference = spec.PixelSensor.init("cie1931", srgb, 0, 1).?;
    const src_white = spec.xyToXyz(spec.xyzToXy(spec.daylightXyz(5000)), 1);
    const dst_white = spec.xyToXyz(srgb.w, 1);
    for (cases) |case| {
        var buf: [512]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 8 "integer yresolution" 4 "float iso" 400 "float whitebalance" 5000{s}
            \\Camera "spherical" "float shutteropen" 0.25 "float shutterclose" 0.75{s}
            \\WorldBegin
        , .{ case.scale, case.mapping });
        var scene = try loadSceneString(t.allocator, src, "exposure.pbrt", .{ .quiet = true }, null);
        defer scene.deinit();
        try t.expectEqual(fc.CameraKind.spherical, scene.camera.kind);
        try t.expectEqual(case.expected, scene.camera.spherical_mapping);
        const sensor = &scene.film.sensor;
        const corrected = sensor.xyz_from_sensor_rgb.mulVec(src_white);
        try t.expect(corrected.sub(dst_white).len() < 2e-6);
        for ([_]Float{ 0.125, 0.25, 0.375, 0.75 }) |u| {
            const swl = spec.sampleVisibleWavelengths(u);
            const L = spec.illuminantSample(srgb, &swl);
            const normal = reference.toSensorRgb(L, &swl);
            try t.expect(normal.x > 0 and normal.y > 0 and normal.z > 0);
            try t.expectEqual(normal.scale(case.gain), sensor.toSensorRgb(L, &swl));
        }
    }
}

test "scene builder initialization releases the root directory on every allocation failure" {
    const Check = struct {
        fn init(allocator: std.mem.Allocator) !void {
            var b = try SceneBuilder.init(allocator, "models", .{});
            defer b.deinit();
            try std.testing.expectEqualStrings("models", b.root_dir);
            try std.testing.expectEqual(1, b.mats.items.len);
            try std.testing.expectEqualStrings("diffuse", b.mats.items[0].type_name);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Check.init, .{});
}

test "asset registration publishes only complete entries and can be retried after allocation failure" {
    const t = std.testing;
    const Check = struct {
        fn register(b: *SceneBuilder) !void {
            try t.expectEqual(0, try b.cacheRegMipmap("albedo.exr", .{}, .linear, 1, .bilinear, .repeat, 8, false));
            try t.expectEqual(0, try b.cacheRegPtex("face.ptx", .{}));
            try t.expectEqual(0, try b.cacheRegBsdf("paint.bsdf", .{}));
            try t.expectEqual(0, try b.cacheRegNvdb("fog.nvdb", "density", .{}));
            try t.expectEqual(1, try b.cacheRegNvdb("fog.nvdb", "temperature", .{}));
            try t.expectEqual(0, try b.cacheRegPly("model.ply", .{}));
        }
    };

    // Keep the builder alive after each failure. Retrying must find prior
    // entries by key and must never reuse a dangling path or grid name.
    var step: usize = 0;
    while (true) : (step += 1) {
        var fail = t.FailingAllocator.init(t.allocator, .{ .resize_fail_index = 0 });
        var b = try SceneBuilder.init(fail.allocator(), ".", .{});
        defer b.deinit();
        fail.fail_index = fail.alloc_index + step;
        Check.register(&b) catch |err| {
            try t.expectEqual(error.OutOfMemory, err);
            try t.expect(fail.has_induced_failure);
            try t.expectEqual(b.raw_img_map.count(), b.raw_imgs.items.len);
            try t.expectEqual(b.mm_cache_map.count(), b.mm_cache.items.len);
            try t.expectEqual(b.ptex_cache_map.count(), b.ptex_cache.items.len);
            try t.expectEqual(b.bsdf_cache_map.count(), b.bsdf_cache.items.len);
            try t.expectEqual(b.nvdb_cache_map.count(), b.nvdb_cache.items.len);
            try t.expectEqual(b.ply_cache_map.count(), b.ply_cache.items.len);
        };
        fail.fail_index = std.math.maxInt(usize);
        try Check.register(&b);
        try t.expectEqual(1, b.raw_imgs.items.len);
        try t.expectEqual(1, b.mm_cache.items.len);
        try t.expectEqual(1, b.ptex_cache.items.len);
        try t.expectEqual(1, b.bsdf_cache.items.len);
        try t.expectEqual(2, b.nvdb_cache.items.len);
        try t.expectEqualStrings("temperature", b.nvdb_cache.items[1].grid_name);
        try t.expectEqual(1, b.ply_cache.items.len);
        if (!fail.has_induced_failure) break;
    }
}

test "builder allocation errors abort parsing at the directive before later state changes" {
    const t = std.testing;
    const Case = struct { setup: []const u8 = "", directive: []const u8, reason: []const u8 };
    const cases = [_]Case{
        .{ .directive = "Camera \"perspective\"", .reason = "camera coordinate system" },
        .{ .directive = "WorldBegin", .reason = "world coordinate system" },
        .{ .directive = "CoordinateSystem \"frame\"", .reason = "coordinate system \"frame\"" },
        .{ .directive = "AttributeBegin", .reason = "AttributeBegin" },
        .{ .directive = "TransformBegin", .reason = "TransformBegin" },
        .{ .directive = "ObjectBegin \"ball\"", .reason = "ObjectBegin" },
        .{ .directive = "Texture \"mask\" \"float\" \"constant\"", .reason = "texture \"mask\"" },
        .{ .directive = "Material \"measured\" \"string filename\" \"paint.bsdf\"", .reason = "material \"measured\"" },
        .{ .directive = "MakeNamedMaterial \"glass\" \"string type\" \"dielectric\" \"string normalmap\" \"n.exr\"", .reason = "material \"glass\"" },
        .{ .directive = "MakeNamedMedium \"fog\" \"string type\" \"homogeneous\"", .reason = "medium \"fog\"" },
        .{ .directive = "LightSource \"point\"", .reason = "light \"point\"" },
        .{ .directive = "Shape \"sphere\"", .reason = "pushing shape" },
        .{ .setup = "ActiveTransform EndTime Translate 1 0 0", .directive = "Shape \"sphere\"", .reason = "pushing shape instance" },
        .{ .setup = "ObjectBegin \"ball\" Shape \"sphere\" ObjectEnd", .directive = "ObjectInstance \"ball\"", .reason = "ObjectInstance \"ball\"" },
        .{ .directive = "Shape \"plymesh\" \"string filename\" \"unit.ply\"", .reason = "register PLY file \"unit.ply\"" },
    };
    for (cases) |case| {
        var b = try SceneBuilder.init(t.allocator, ".", .{ .quiet = true });
        defer b.deinit();
        var target = setupParserTarget(&b);
        b.active_target = &target;
        var err = ParseError{};
        try t.expect(parser.parseString(t.allocator, case.setup, "setup.pbrt", &target, &err));

        // Keep parser scratch space and the string arena working. Only the
        // allocation requested by the builder callback should fail.
        b.allocator = t.failing_allocator;
        defer b.allocator = t.allocator;
        var buf: [256]u8 = undefined;
        const input = try std.fmt.bufPrint(&buf, "\n  {s}\nReverseOrientation", .{case.directive});
        try t.expect(!parser.parseString(t.allocator, input, "input.pbrt", &target, &err));
        try t.expect(b.had_error and b.err.has_error and target.abort_parse and err.has_error);
        try t.expect(!b.gs.reverse_orientation);
        try t.expectEqualStrings("input.pbrt", err.filename());
        try t.expect(err.line == 2 and err.column == 3);
        try t.expectEqualStrings(b.err.message(), err.message());
        try t.expectEqualStrings(target.abortMsg(), err.message());
        try t.expect(std.mem.indexOf(u8, err.message(), case.reason) != null);
        try t.expect(std.mem.indexOf(u8, err.message(), "OutOfMemory") != null);
    }
}

test "failed geometry construction frees pending and transferred triangle and patch meshes" {
    const t = std.testing;
    const src =
        \\Shape "trianglemesh" "point3 P" [0 0 0 1 0 0 0 1 0]
        \\Shape "bilinearmesh" "point3 P" [0 0 2 1 0 2 0 1 2 1 1 2]
    ;
    var step: usize = 0;
    while (true) : (step += 1) {
        var fail = t.FailingAllocator.init(t.allocator, .{ .resize_fail_index = 0 });
        const allocator = fail.allocator();
        var b = try SceneBuilder.init(allocator, ".", .{});
        defer b.deinit();
        var target = setupParserTarget(&b);
        try t.expect(parser.parseString(t.allocator, src, "meshes.pbrt", &target, null));
        try t.expectEqual(2, b.world_shapes.items.len);
        var scene = Scene{ .allocator = allocator };
        defer scene.deinit();
        fail.fail_index = fail.alloc_index + step;
        try t.expectError(error.OutOfMemory, buildGeometryAndLights(&b, &scene));
        try t.expect(fail.has_induced_failure);
        // A failure at the first accelerator allocation occurs after both
        // meshes have moved out of the builder. Later allocations are BVH work.
        if (b.world_shapes.items.len == 0) break;
    }
}

test "out of memory building inline geometry aborts the shape instead of dropping it" {
    const t = std.testing;
    for ([_][]const u8{
        "Shape \"trianglemesh\" \"point3 P\" [0 0 0 1 0 0 0 1 0]",
        "Shape \"bilinearmesh\" \"point3 P\" [0 0 2 1 0 2 0 1 2 1 1 2]",
        "Shape \"curve\" \"point3 P\" [0 0 0 1 0 0 2 0 1 3 0 1]",
        "Shape \"loopsubdiv\" \"integer levels\" 1 \"integer indices\" [0 1 2] \"point3 P\" [0 0 0 1 0 0 0 1 0]",
    }) |src| {
        for ([_]bool{ false, true }) |animated| {
            var step: usize = 0;
            while (true) : (step += 1) {
                var fail = t.FailingAllocator.init(t.allocator, .{ .resize_fail_index = 0 });
                var b = try SceneBuilder.init(fail.allocator(), ".", .{});
                defer b.deinit();
                var target = setupParserTarget(&b);
                b.active_target = &target;
                var err = ParseError{};
                if (animated) try t.expect(parser.parseString(t.allocator, "ActiveTransform EndTime Translate 1 0 0", "moving.pbrt", &target, &err));
                fail.fail_index = fail.alloc_index + step;
                const ok = parser.parseString(t.allocator, src, "shape.pbrt", &target, &err);
                if (!fail.has_induced_failure) {
                    try t.expect(ok);
                    try t.expectEqual(1, if (animated) b.instances.items.len else b.world_shapes.items.len);
                    break;
                }
                try t.expect(!ok and b.had_error and target.abort_parse);
                try t.expectEqualStrings("shape.pbrt", err.filename());
                try t.expect(err.line == 1 and err.column == 1);
                try t.expect(std.mem.indexOf(u8, err.message(), "OutOfMemory") != null);
                try t.expect(b.instances.items.len == 0 and b.world_shapes.items.len == 0);
            }
        }
    }
}

test "padded Sobol scenes reproduce v4 samples and stratification in all randomization modes" {
    const t = std.testing;
    // CPU v4, pixel (4, 9), sample 7, dimensions 3, 4-5 and 6.
    const cases = [_]struct { []const u8, [4]Float }{
        .{ "none", .{ 0x1.8p-3, 0x1p-4, 0x1.ep-1, 0x1.ep-1 } },
        .{ "permutedigits", .{ 0x1.e7ddc714p-2, 0x1.7b319c58p-1, 0x1.c8bd3062p-1, 0x1.ec121392p-1 } },
        .{ "fastowen", .{ 0x1.0e6918f6p-1, 0x1.85726a38p-3, 0x1.753d85d8p-2, 0x1.91a695a8p-2 } },
        .{ "owen", .{ 0x1.4b60127ep-1, 0x1.77bbcd5p-2, 0x1.14df2cdp-2, 0x1.80cc764p-6 } },
    };
    for (cases) |case| {
        var buf: [256]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\Film "rgb" "integer xresolution" 16 "integer yresolution" 16
            \\Sampler "paddedsobol" "integer pixelsamples" 16 "integer seed" 71 "string randomization" "{s}"
            \\WorldBegin
        , .{case[0]});
        var scene = try loadSceneString(t.allocator, src, "sobol.pbrt", .{ .quiet = true }, null);
        defer scene.deinit();
        var strata: [16]bool = @splat(false);
        var cells: [16]bool = @splat(false);
        for (0..16) |k| {
            scene.sampler.startPixel(Point2i.init(4, 9), @intCast(k), 3);
            const a = scene.sampler.get1D();
            const b = scene.sampler.get2D();
            const c = scene.sampler.get1D();
            if (k == 7) try t.expectEqual(case[1], [4]Float{ a, b.x, b.y, c });
            try t.expect(a >= 0 and a < 1 and b.x >= 0 and b.x < 1 and b.y >= 0 and b.y < 1);
            const j: usize = @intFromFloat(16 * a);
            const x: usize = @intFromFloat(4 * b.x);
            const y: usize = @intFromFloat(4 * b.y);
            try t.expect(!strata[j] and !cells[4 * y + x]);
            strata[j] = true;
            cells[4 * y + x] = true;
        }
    }
}

test "a bilinear mix chooses the correct spectral response across a triangle" {
    const t = std.testing;
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\Texture "ramp" "float" "bilerp" "float v00" -1 "float v01" -1 "float v10" 2 "float v11" 2
        \\MakeNamedMaterial "dark" "string type" "diffuse" "spectrum reflectance" [360 .25 830 .25]
        \\MakeNamedMaterial "light" "string type" "diffuse" "spectrum reflectance" [360 .75 830 .75]
        \\Material "mix" "string materials" ["dark" "light"] "texture amount" "ramp"
        \\Shape "trianglemesh" "point3 P" [0 0 0  1 0 0  0 1 0] "integer indices" [0 1 2]
        \\    "point2 uv" [0 0  1 0  0 1]
    ;
    var scene = try loadSceneString(t.allocator, src, "ramp.pbrt", .{ .quiet = true }, null);
    defer scene.deinit();
    // Amount is 3u - 1. At u = 1/2 an exact tie selects the second material.
    const cases = [_]struct { x: Float, draw: Float, rho: Float }{
        .{ .x = 0.25, .draw = 0, .rho = 0.25 },
        .{ .x = 0.5, .draw = 0.5, .rho = 0.75 },
        .{ .x = 0.5, .draw = vm.nextFloatUp(0.5), .rho = 0.25 },
        .{ .x = 0.75, .draw = 1, .rho = 0.75 },
    };
    for (cases) |case| {
        const ray = Ray.init(Vec3.init(case.x, 0.125, 1), Vec3.init(0, 0, -1), 0, -1);
        const hit = scene.intersect(ray, 2) orelse return error.TestUnexpectedResult;
        var si = hit.si;
        try t.expectEqual(case.x, si.uv.x);
        var swl = spec.sampleVisibleWavelengths(0.375);
        if (case.x != 0.5) {
            const aov = scene.evalAlbedo(&si, &swl);
            inline for (0..4) |i| try t.expectApproxEqAbs(case.rho, aov[i], vm.gamma(32));
        }
        const bsdf = scene.evalBsdf(&si, &swl, case.draw, true, .radiance, null) orelse return error.TestUnexpectedResult;
        const f = bsdf.f(si.wo, si.n, .radiance);
        inline for (0..4) |i| try t.expectApproxEqAbs(case.rho, types.pi * f[i], vm.gamma(8));
    }
}

test "asset allocation failures cannot silently replace textures, media or emitters" {
    const t = std.testing;
    const Case = struct { area: []const u8 = "", directive: []const u8, asset: []const u8 };
    const cases = [_]Case{
        .{ .directive = "Texture \"color\" \"spectrum\" \"imagemap\" \"string filename\" \"map.exr\"", .asset = "map.exr" },
        .{ .directive = "Texture \"mask\" \"float\" \"ptex\" \"string filename\" \"face.ptx\"", .asset = "face.ptx" },
        .{ .directive = "MakeNamedMedium \"mist\" \"string type\" \"nanovdb\" \"string filename\" \"fog.nvdb\"", .asset = "fog.nvdb" },
        .{ .directive = "LightSource \"infinite\" \"string filename\" \"sky.exr\"", .asset = "sky.exr" },
        .{ .area = "AreaLightSource \"diffuse\" \"string filename\" \"lamp.exr\"", .directive = "Shape \"disk\"", .asset = "lamp.exr" },
        .{ .area = "AreaLightSource \"diffuse\"", .directive = "Shape \"disk\"", .asset = "area light" },
    };
    for (cases) |case| {
        var b = try SceneBuilder.init(t.allocator, ".", .{ .quiet = true });
        defer b.deinit();
        var target = setupParserTarget(&b);
        b.active_target = &target;
        var err = ParseError{};
        if (case.area.len > 0) try t.expect(parser.parseString(t.allocator, case.area, "setup.pbrt", &target, &err));
        // Leave room for a pending directive, but not for its asset.
        try b.texs.ensureUnusedCapacity(t.allocator, 1);
        try b.meds.ensureUnusedCapacity(t.allocator, 1);
        try b.lights.ensureUnusedCapacity(t.allocator, 1);
        try b.world_shapes.ensureUnusedCapacity(t.allocator, 1);
        if (case.area.len > 0 and std.mem.indexOf(u8, case.area, "filename") != null)
            try b.area_lights.ensureUnusedCapacity(t.allocator, 1);
        b.allocator = t.failing_allocator;
        defer b.allocator = t.allocator;
        try t.expect(!parser.parseString(t.allocator, case.directive, "assets.pbrt", &target, &err));
        try t.expect(b.had_error and target.abort_parse and err.has_error);
        try t.expect(std.mem.indexOf(u8, err.message(), case.asset) != null);
        try t.expect(std.mem.indexOf(u8, err.message(), "OutOfMemory") != null);
        try t.expect(b.texs.items.len == 0 and b.meds.items.len == 0 and b.lights.items.len == 0);
        try t.expect(b.world_shapes.items.len == 0 and b.area_lights.items.len == 0);
    }
}
