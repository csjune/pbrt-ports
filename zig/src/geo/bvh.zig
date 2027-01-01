// zig/src/geo/bvh.zig — Parallel SAH/Middle/Equal/HLBVH BVH2 -> 128B Quantized CWBVH8 (FP32) /
// Exact Unquantized CWBVH8 (FP64) + SIMD8 Tri8/AlphaTri8 + HotCurve + HotBLP + 2-level TLAS/BLAS
// HotInstance (Static & Animated) + Vertex Drop + KdTree + BSSRDF Reservoir Probe.
// Zero-CRT pure Zig 0.17.1 matching pbrt-v4 & c/src/geo/bvh.{h,c} parity.
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("../core/vecmath.zig");
const xform = @import("../core/transform.zig");
const bssrdf = @import("../core/bssrdf.zig");
const fc = @import("../core/film_camera.zig");
const shapes = @import("shapes.zig");

pub const Float = types.Float;
pub const Float4 = types.Float4;
pub const Float8 = types.Float8;
pub const FloatMask8 = types.FloatMask8;
pub const Vec2 = vm.Vec2;
pub const Vec3 = vm.Vec3;
pub const Bounds3 = vm.Bounds3;
pub const Ray = vm.Ray;
pub const SurfaceInteraction = vm.SurfaceInteraction;
pub const PbrtRNG = vm.PbrtRNG;
pub const Transform = xform.Transform;
pub const AnimatedTransform = xform.AnimatedTransform;
pub const BSSRDFProbeHit = bssrdf.BSSRDFProbeHit;
pub const BSSRDFProbeSegment = bssrdf.BSSRDFProbeSegment;
pub const AlphaEvalFn = shapes.AlphaEvalFn;
pub const TriangleMesh = shapes.TriangleMesh;
pub const BilinearPatchMesh = shapes.BilinearPatchMesh;
pub const Sphere = shapes.Sphere;
pub const Cylinder = shapes.Cylinder;
pub const Disk = shapes.Disk;
pub const Curve = shapes.Curve;
pub const CurveType = shapes.CurveType;
pub const HotCurve = shapes.HotCurve;
pub const CurveRibbonData = shapes.CurveRibbonData;
pub const CurveHit = shapes.CurveHit;
pub const TriHit = shapes.TriHit;
pub const BlpHit = shapes.BlpHit;

pub const invalid_index: u32 = std.math.maxInt(u32);
pub const shape_group_flag_pure_interface: u8 = 1 << 0;

// ============================================================================
// 1. Primitive Kinds, Metadata, Hit Result & Options
// ============================================================================

pub const ShapeKind = enum(u8) {
    triangle = 0,
    blp = 1,
    sphere = 2,
    cylinder = 3,
    disk = 4,
    curve = 5,
    instance = 6,
};

pub const ShapeGroup = extern struct {
    material_id: i32 = -1,
    area_light_id: i32 = -1,
    medium_inside: i32 = -1,
    medium_outside: i32 = -1,
    alpha_tex_id: i32 = -1,
    shape_id: u32 = 0, // Mesh / analytic shape / instance index (0 for curves)
    shape_kind: ShapeKind = .triangle,
    flags: u8 = 0, // bit 0 = pure interface (no material/area_light/alpha)
    _pad: [2]u8 = .{ 0, 0 },
};

comptime {
    std.debug.assert(@sizeOf(ShapeGroup) == 28);
}

pub const PrimRef = extern struct {
    group_id: u32 = 0,
    prim_id: u32 = 0, // Local tri / patch / encoded curve ((parent_cid << 6) | seg_idx) / slot
};

comptime {
    std.debug.assert(@sizeOf(PrimRef) == 8);
}

pub const HitInfo = struct {
    si: SurfaceInteraction = .{},
    t_hit: Float = 0.0,
};

pub const SplitMethod = enum(u8) {
    sah = 0,
    middle = 1,
    equal = 2,
    hlbvh = 3,
};

pub const BuildOptions = struct {
    split_method: SplitMethod = .sah,
    max_prims_in_node: u32 = 0, // 0 => default (4)
};

// ============================================================================
// 2. 128-Byte Aligned 8-Wide Compressed Wide BVH Node (FP32) / Unquantized (FP64)
// ============================================================================

pub const LeafKind = enum(u8) {
    empty = 0,
    interior = 1,
    tri8 = 2, // 1..8 opaque tris in tri8_verts[leaf_idx], count in meta[lane]
    tri8_multi = 3, // >8 opaque tris via multi_leaves[leaf_idx]
    alpha8 = 4, // 1..8 alpha tris in alpha_verts/meta[leaf_idx], count in meta[lane]
    alpha8_multi = 5, // >8 alpha tris via multi_leaves[leaf_idx]
    curve = 6, // 1..255 HotCurves at hot_curves[leaf_idx], count in meta[lane]
    curve_multi = 7, // >255 HotCurves via multi_leaves[leaf_idx]
    blp = 8, // 1..255 HotBLPs at hot_blps[leaf_idx], count in meta[lane]
    blp_multi = 9, // >255 HotBLPs via multi_leaves[leaf_idx]
    instance = 10, // 1..255 HotInstances at hot_instances[leaf_idx], count in meta[lane]
    instance_multi = 11, // >255 HotInstances via multi_leaves[leaf_idx]
    generic = 12, // Generic/analytic prims via multi_leaves[leaf_idx] -> generic_refs[]
};

/// 128-byte (2-cache-line) conservatively quantized 8-wide CWBVH8 node in FP32,
/// or exact unquantized FP64 AABB node when `types.float_as_double == true`.
/// In FP32:
///   - Cache line 0 (bytes 0..63): 100% of AABB slab test data (p[3], e[3], valid_mask, qmin/qmax).
///     Misses touch ONLY 1 cache line!
///   - Cache line 1 (bytes 64..127): hit-only dispatch metadata (leaf_idx, leaf_kind, meta, etc.).
pub const CWBVH8Node = if (types.float_as_double) extern struct {
    bmin_x: [8]Float align(64) = @splat(types.inf),
    bmax_x: [8]Float = @splat(-types.inf),
    bmin_y: [8]Float = @splat(types.inf),
    bmax_y: [8]Float = @splat(-types.inf),
    bmin_z: [8]Float = @splat(types.inf),
    bmax_z: [8]Float = @splat(-types.inf),
    leaf_idx: [8]u32 = @splat(0),
    leaf_kind: [8]LeafKind = @splat(.empty),
    meta: [8]u8 = @splat(0),
    visit: VisitRanks = zero_ranks,
    valid_mask: u8 = 0,
    imask: u8 = 0,
    _pad: [2]u8 = @splat(0),
} else extern struct {
    // Cache line 0 (bytes 0..63)
    p: [3]f32 align(64) = .{ 0.0, 0.0, 0.0 },
    e: [3]u8 = .{ 0, 0, 0 }, // biased power-of-2 exponents (0 => 0.0f; b => 2^(b-127))
    valid_mask: u8 = 0,
    qmin_x: [8]u8 = @splat(255),
    qmax_x: [8]u8 = @splat(0),
    qmin_y: [8]u8 = @splat(255),
    qmax_y: [8]u8 = @splat(0),
    qmin_z: [8]u8 = @splat(255),
    qmax_z: [8]u8 = @splat(0),
    // Cache line 1 (bytes 64..127)
    leaf_idx: [8]u32 = @splat(0),
    leaf_kind: [8]LeafKind = @splat(.empty),
    meta: [8]u8 = @splat(0),
    visit: VisitRanks = zero_ranks,
    imask: u8 = 0,
    _pad: [3]u8 = @splat(0),
};

comptime {
    if (!types.float_as_double) {
        std.debug.assert(@sizeOf(CWBVH8Node) == 128);
        std.debug.assert(@alignOf(CWBVH8Node) == 64);
    }
}

// ============================================================================
// 3. Cache-Hot SIMD Leaf Packets: Tri8, AlphaTri8, HotBLP, HotInstance
// ============================================================================

/// 288-byte hot SoA 8-triangle vertex block (9 x 32B AVX2 loads; ZERO cold metadata).
/// Stored as `[3][8]Float` aligned to `@alignOf(Float8)` so SIMD8 vector loads coerce in 1 op
/// while scalar lane indexing on winning hits needs no runtime vector indexing.
pub const Tri8 = extern struct {
    p0: [3][8]Float align(@alignOf(Float8)) = .{ @splat(0), @splat(0), @splat(0) },
    p1: [3][8]Float = .{ @splat(0), @splat(0), @splat(0) },
    p2: [3][8]Float = .{ @splat(0), @splat(0), @splat(0) },
};

comptime {
    if (!types.float_as_double) {
        std.debug.assert(@sizeOf(Tri8) == 288);
    }
}

/// Cold opaque Tri8 sidecar metadata (loaded ONLY on winning closest hit).
pub const Tri8Meta = extern struct {
    group_id: [8]u32 = @splat(0),
    local_tri: [8]u32 = @splat(0),
};

/// Warm AlphaTri8 sidecar metadata (loaded ONLY on candidate triangle hit).
pub const AlphaTri8Meta = extern struct {
    uv0: [8]Vec2 align(32) = @splat(.{}),
    uv1: [8]Vec2 = @splat(.{}),
    uv2: [8]Vec2 = @splat(.{}),
    alpha_tex_id: [8]i32 = @splat(-1),
    face_index: [8]i32 = @splat(0),
    group_id: [8]u32 = @splat(0),
    local_tri: [8]u32 = @splat(0),
};

/// 64-byte (in FP32) cache-hot bilinear patch record (1 cache line).
pub const HotBLP = extern struct {
    p00: Vec3 align(64) = .{},
    p10: Vec3 = .{},
    p01: Vec3 = .{},
    p11: Vec3 = .{},
    group_id: u32 = 0,
    alpha_tex_id: i32 = -1,
    face_index: i32 = 0,
    local_patch: u32 = 0,
};

comptime {
    if (!types.float_as_double) {
        std.debug.assert(@sizeOf(HotBLP) == 64);
    }
}

pub const MultiLeaf = struct {
    bounds: Bounds3 = Bounds3.empty(),
    first: u32 = 0,
    count: u32 = 0,
    last_block_count: u8 = 0, // 1..8 for Tri8/AlphaTri8 multi-leaves
    _pad: [3]u8 = .{ 0, 0, 0 },
};

pub const BVHInstance = struct {
    blas: *const BVH,
    render_from_obj: Transform = Transform.identity(),
    anim_render_from_obj: AnimatedTransform = .{},
    material_override: i32 = -1, // -1 = keep BLAS primitive material_id
    area_light_override: i32 = -1, // -1 = keep BLAS primitive area_light_id
    medium_inside: i32 = -1, // used when has_medium_override == true
    medium_outside: i32 = -1, // used when has_medium_override == true
    has_medium_override: bool = false,
    is_animated: bool = false,
};

pub const hot_instance_flag_identity: u32 = 1 << 0;
pub const hot_instance_flag_animated: u32 = 1 << 1;

/// Cache-line-aligned hot instance record (TLAS -> BLAS traversal).
pub const HotInstance = struct {
    blas: *const BVH align(64),
    obj_from_render: [3][4]Float = .{
        .{ 1, 0, 0, 0 },
        .{ 0, 1, 0, 0 },
        .{ 0, 0, 1, 0 },
    },
    flags: u32 = 0, // bit 0 = identity transform, bit 1 = animated transform
    anim_idx: u32 = invalid_index, // index into anim_xforms (invalid_index if static)
    render_from_obj: Transform = Transform.identity(),
    material_override: i32 = -1,
    area_light_override: i32 = -1,
    medium_inside: i32 = -1,
    medium_outside: i32 = -1,
    has_medium_override: bool = false,
    leaf_bounds: Bounds3 = Bounds3.empty(), // Original binary bounds on the first instance of a leaf.
};

// ============================================================================
// 4. Freestanding SIMD Helpers
// ============================================================================

inline fn v4Splat(x: Float) Float4 {
    return @splat(x);
}

inline fn v4Min(a: Float4, b: Float4) Float4 {
    return @select(Float, a < b, a, b);
}

inline fn v4Max(a: Float4, b: Float4) Float4 {
    return @select(Float, a > b, a, b);
}

inline fn v8Splat(x: Float) Float8 {
    return @splat(x);
}

inline fn v8Min(a: Float8, b: Float8) Float8 {
    return @select(Float, a < b, a, b);
}

inline fn v8Max(a: Float8, b: Float8) Float8 {
    return @select(Float, a > b, a, b);
}

inline fn v8Abs(a: Float8) Float8 {
    return @abs(a);
}

inline fn v8Fma(a: Float8, b: Float8, c: Float8) Float8 {
    return @mulAdd(Float8, a, b, c);
}

inline fn v8Movemask(mask: FloatMask8) u32 {
    const bits: u8 = @bitCast(mask);
    return @as(u32, bits);
}

inline fn v8DiffOfProd(a: Float8, b: Float8, c: Float8, d: Float8) Float8 {
    const cd = c * d;
    const dop = v8Fma(a, b, -cd);
    const err = v8Fma(-c, d, cd);
    return dop + err;
}

inline fn decodeCwbvhScale(exp_biased: u8) f32 {
    // exp_biased == 0 => 0x00000000 => +0.0f; 1..254 => 2^(exp_biased - 127)
    return types.u32ToF32(@as(u32, exp_biased) << 23);
}

inline fn v8LoadQ8(ptr: [*]const u8) types.f32x8 {
    const q: @Vector(8, u8) = ptr[0..8].*;
    return @floatFromInt(q);
}

inline fn v8LoadF64(ptr: [*]const u8) types.f64x8 {
    const p: *align(64) const [8]f64 = @ptrCast(@alignCast(ptr));
    return p.*;
}

inline fn transformIsIdentity(t: *const Transform) bool {
    for (0..4) |r| {
        for (0..4) |c| {
            const expected: Float = if (r == c) 1.0 else 0.0;
            if (t.m.m[r][c] != expected) return false;
        }
    }
    return true;
}

// ============================================================================
// 5. BVH Container & Builder API
// ============================================================================

pub const BVH = struct {
    nodes: []align(64) CWBVH8Node = &.{},
    world_bounds: Bounds3 = Bounds3.empty(),

    // Opaque Tri8 leaves
    tri8_verts: []align(64) Tri8 = &.{},
    tri8_order: []u32 = &.{},
    tri8_meta: []Tri8Meta = &.{},

    // AlphaTri8 leaves
    alpha_verts: []align(64) Tri8 = &.{},
    alpha_order: []u32 = &.{},
    alpha_meta: []align(32) AlphaTri8Meta = &.{},

    // Direct HotCurve leaves + optional ribbon normals side-table
    curve_xforms: []Transform = &.{},
    hot_curves: []align(64) HotCurve = &.{},
    hot_curve_ribbon_idx: []u32 = &.{},
    curve_ribbons: []CurveRibbonData = &.{},

    // Direct HotBLP leaves
    hot_blps: []align(64) HotBLP = &.{},

    // Direct HotInstance leaves (TLAS -> BLAS)
    hot_instances: []align(64) HotInstance = &.{},
    anim_xforms: []AnimatedTransform = &.{},

    // Multi-block & generic leaves
    multi_leaves: []MultiLeaf = &.{},
    generic_refs: []PrimRef = &.{},

    // Compact per-shape-group metadata table & referenced geometry arrays
    groups: []ShapeGroup = &.{},
    trimeshes: []*const TriangleMesh = &.{},
    blpmeshes: []*const BilinearPatchMesh = &.{},

    // Owned copies of analytic shapes
    spheres: []Sphere = &.{},
    cylinders: []Cylinder = &.{},
    disks: []Disk = &.{},

    // Fast traversal hints
    has_tri8: bool = false,
    has_hot_curves: bool = false,
    root_leaf_only: bool = false,

    pub fn deinit(self: *BVH, allocator: std.mem.Allocator) void {
        if (self.nodes.len > 0) mem.freeAligned64(allocator, self.nodes);
        allocator.free(self.tri8_order);
        if (self.tri8_verts.len > 0) mem.freeAligned64(allocator, self.tri8_verts);
        if (self.tri8_meta.len > 0) allocator.free(self.tri8_meta);
        allocator.free(self.alpha_order);
        if (self.alpha_verts.len > 0) mem.freeAligned64(allocator, self.alpha_verts);
        if (self.alpha_meta.len > 0) allocator.free(self.alpha_meta);
        if (self.hot_curves.len > 0) mem.freeAligned64(allocator, self.hot_curves);
        if (self.hot_curve_ribbon_idx.len > 0) allocator.free(self.hot_curve_ribbon_idx);
        if (self.curve_ribbons.len > 0) allocator.free(self.curve_ribbons);
        if (self.hot_blps.len > 0) mem.freeAligned64(allocator, self.hot_blps);
        if (self.hot_instances.len > 0) mem.freeAligned64(allocator, self.hot_instances);
        if (self.anim_xforms.len > 0) allocator.free(self.anim_xforms);
        if (self.multi_leaves.len > 0) allocator.free(self.multi_leaves);
        if (self.generic_refs.len > 0) allocator.free(self.generic_refs);
        if (self.curve_xforms.len > 0) allocator.free(self.curve_xforms);
        if (self.groups.len > 0) allocator.free(self.groups);
        if (self.trimeshes.len > 0) allocator.free(self.trimeshes);
        if (self.blpmeshes.len > 0) allocator.free(self.blpmeshes);
        if (self.spheres.len > 0) allocator.free(self.spheres);
        if (self.cylinders.len > 0) allocator.free(self.cylinders);
        if (self.disks.len > 0) allocator.free(self.disks);
        self.* = .{};
    }

    pub inline fn bounds(self: *const BVH) Bounds3 {
        return self.world_bounds;
    }

    pub inline fn isEmpty(self: *const BVH) bool {
        return self.nodes.len == 0;
    }

    /// Returns true if triangle mesh `mesh_idx` has all its positions packed into `Tri8`/`AlphaTri8`
    /// and is NOT referenced by an area light or generic leaf, so the caller can safely call
    /// `mesh.dropPositions(allocator)` (Vertex Drop / compact_meshes mode).
    pub fn canDropMeshPositions(self: *const BVH, mesh_idx: usize) bool {
        if (mesh_idx >= self.trimeshes.len) return false;
        const target_id: u32 = @intCast(mesh_idx);
        for (self.groups) |g| {
            if (g.shape_kind == .triangle and g.shape_id == target_id and g.area_light_id >= 0) {
                return false;
            }
        }
        for (self.generic_refs) |ref| {
            const g = self.groups[ref.group_id];
            if (g.shape_kind == .triangle and g.shape_id == target_id) {
                return false;
            }
        }
        return true;
    }

    pub fn intersect(
        self: *const BVH,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
    ) ?HitInfo {
        return bvhIntersectImpl(self, ray, t_max, alpha_fn, alpha_ctx, alpha_u);
    }

    pub fn intersectP(
        self: *const BVH,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
    ) bool {
        return bvhIntersectPImpl(self, ray, t_max, alpha_fn, alpha_ctx, alpha_u);
    }

    /// Intersects BSSRDF probe segment `[p0, p1]` against all geometry matching `filter_mat_id`
    /// using exact pbrt-v4 WeightedReservoirSampler uniform selection, returning total hit count.
    pub fn intersectProbe(
        self: *const BVH,
        p0: Vec3,
        p1: Vec3,
        time: Float,
        filter_mat_id: i32,
        seed: u64,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
        out_hit: ?*BSSRDFProbeHit,
    ) u64 {
        var rng = PbrtRNG.init(seed, vm.mixBits(seed));
        var count: u64 = 0;
        const seg_d = p1.sub(p0);
        const ray = Ray.init(p0, seg_d, time, -1);
        const maybe = self.intersectProbeWithRng(ray, 1.0, filter_mat_id, &rng, alpha_fn, alpha_ctx, alpha_u, &count);
        if (maybe) |h| {
            if (out_hit) |oh| oh.* = h;
        }
        return count;
    }

    /// Reservoir-samples all intersections with `si.material_id == filter_mat_id` along
    /// `ray.o -> ray.o + ray.d * t_max` using the caller-provided `rng`.
    pub fn intersectProbeWithRng(
        self: *const BVH,
        ray: Ray,
        t_max: Float,
        filter_mat_id: i32,
        rng: *PbrtRNG,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
        out_count: ?*u64,
    ) ?BSSRDFProbeHit {
        if (out_count) |oc| oc.* = 0;
        if (self.nodes.len == 0 or !(t_max > 0.0)) return null;

        const p0 = ray.o;
        const p1 = ray.at(t_max);
        const seg_d = p1.sub(p0);
        const seg_len_sq = seg_d.lenSq();
        if (!(seg_len_sq > 0.0)) return null;

        var cur_o = p0;
        var cur_d = seg_d;
        var total_hits: u64 = 0;
        var selected: BSSRDFProbeHit = .{};
        var has_selected = false;

        var guard: u32 = 0;
        while (guard < 4096) : (guard += 1) {
            if (cur_d.x == 0.0 and cur_d.y == 0.0 and cur_d.z == 0.0) break;

            const r = Ray.init(cur_o, cur_d, ray.time, -1);
            const hit = self.intersect(r, 1.0, alpha_fn, alpha_ctx, alpha_u) orelse break;
            const si = hit.si;

            if (si.material_id == filter_mat_id) {
                total_hits += 1;
                // WeightedReservoirSampler::Add draws even for the first hit.
                if (rng.nextFloat() < 1.0 / @as(Float, @floatFromInt(total_hits))) {
                    selected = .{
                        .p = si.p,
                        .p_err = si.p_err,
                        .n = si.n,
                        .ns = si.shading.n,
                        .dpdu = si.dpdu,
                        .dpdv = si.dpdv,
                        .dpdus = si.shading.dpdu,
                        .dpdvs = si.shading.dpdv,
                        .t = Vec3.dot(si.p.sub(p0), seg_d) / seg_len_sq,
                    };
                    has_selected = true;
                }
            }

            cur_d = p1.sub(si.p);
            cur_o = vm.offsetRayOrigin(si.p, si.p_err, si.n, cur_d);
        }
        if (out_count) |oc| oc.* = total_hits;
        return if (has_selected) selected else null;
    }

    /// Exact `bssrdf.ProbeFn` callback matching `core/bssrdf.zig`.
    pub fn probeBssrdf(
        ctx_opaque: ?*anyopaque,
        p0: Vec3,
        p1: Vec3,
        hit: *BSSRDFProbeHit,
        seed: u64,
    ) u64 {
        const ctx: *const BVHBSSRDFProbeCtx = @ptrCast(@alignCast(ctx_opaque orelse return 0));
        return ctx.bvh.intersectProbe(
            p0,
            p1,
            ctx.time,
            ctx.target_material_id,
            seed,
            ctx.alpha_fn,
            ctx.alpha_ctx,
            ctx.alpha_u,
            hit,
        );
    }
};

pub const BVHBSSRDFProbeCtx = struct {
    bvh: *const BVH,
    target_material_id: i32,
    time: Float = 0.0,
    alpha_fn: ?AlphaEvalFn = null,
    alpha_ctx: ?*anyopaque = null,
    alpha_u: Float = shapes.alpha_u_hash,
};

pub const BVHBuilder = struct {
    groups: std.ArrayList(ShapeGroup) = .empty,
    prim_refs: std.ArrayList(PrimRef) = .empty,
    trimeshes: std.ArrayList(*const TriangleMesh) = .empty,
    blpmeshes: std.ArrayList(*const BilinearPatchMesh) = .empty,
    spheres: std.ArrayList(Sphere) = .empty,
    cylinders: std.ArrayList(Cylinder) = .empty,
    disks: std.ArrayList(Disk) = .empty,
    curve_xforms: std.ArrayList(Transform) = .empty,
    curves: std.ArrayList(Curve) = .empty,
    instances: std.ArrayList(BVHInstance) = .empty,
    has_ribbon_curves: bool = false,

    pub fn init() BVHBuilder {
        return .{};
    }

    pub fn deinit(self: *BVHBuilder, allocator: std.mem.Allocator) void {
        self.groups.deinit(allocator);
        self.prim_refs.deinit(allocator);
        self.trimeshes.deinit(allocator);
        self.blpmeshes.deinit(allocator);
        self.spheres.deinit(allocator);
        self.cylinders.deinit(allocator);
        self.disks.deinit(allocator);
        self.curve_xforms.deinit(allocator);
        self.curves.deinit(allocator);
        self.instances.deinit(allocator);
        self.* = .{};
    }

    fn pushGroup(self: *BVHBuilder, allocator: std.mem.Allocator, grp: ShapeGroup) !u32 {
        const gid: u32 = @intCast(self.groups.items.len);
        try self.groups.append(allocator, grp);
        return gid;
    }

    pub fn setPrimAreaLight(self: *BVHBuilder, allocator: std.mem.Allocator, prim_idx: u32, area_light_id: i32) !void {
        if (prim_idx >= self.prim_refs.items.len) return;
        const ref = &self.prim_refs.items[prim_idx];
        var g = self.groups.items[ref.group_id];
        if (g.area_light_id == area_light_id) return;
        g.area_light_id = area_light_id;
        ref.group_id = try self.pushGroup(allocator, g);
    }

    pub fn addTrimesh(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        mesh: *const TriangleMesh,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        if (mesh.n_tris <= 0) return invalid_index;
        const sid: u32 = @intCast(self.trimeshes.items.len);
        try self.trimeshes.append(allocator, mesh);

        const gid = try self.pushGroup(allocator, .{
            .material_id = material_id,
            .area_light_id = area_light_id,
            .medium_inside = medium_inside,
            .medium_outside = medium_outside,
            .alpha_tex_id = alpha_tex_id,
            .shape_id = sid,
            .shape_kind = .triangle,
        });

        const nt: usize = @intCast(mesh.n_tris);
        try self.prim_refs.ensureUnusedCapacity(allocator, nt);
        for (0..nt) |t_idx| {
            self.prim_refs.appendAssumeCapacity(.{ .group_id = gid, .prim_id = @intCast(t_idx) });
        }
        return sid;
    }

    pub fn addBlpmesh(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        mesh: *const BilinearPatchMesh,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        if (mesh.n_patches <= 0) return invalid_index;
        const sid: u32 = @intCast(self.blpmeshes.items.len);
        try self.blpmeshes.append(allocator, mesh);

        const gid = try self.pushGroup(allocator, .{
            .material_id = material_id,
            .area_light_id = area_light_id,
            .medium_inside = medium_inside,
            .medium_outside = medium_outside,
            .alpha_tex_id = alpha_tex_id,
            .shape_id = sid,
            .shape_kind = .blp,
        });

        const np: usize = @intCast(mesh.n_patches);
        try self.prim_refs.ensureUnusedCapacity(allocator, np);
        for (0..np) |p_idx| {
            self.prim_refs.appendAssumeCapacity(.{ .group_id = gid, .prim_id = @intCast(p_idx) });
        }
        return sid;
    }

    pub fn addSphere(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        sphere: *const Sphere,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        const sid: u32 = @intCast(self.spheres.items.len);
        try self.spheres.append(allocator, sphere.*);

        const gid = try self.pushGroup(allocator, .{
            .material_id = material_id,
            .area_light_id = area_light_id,
            .medium_inside = medium_inside,
            .medium_outside = medium_outside,
            .alpha_tex_id = alpha_tex_id,
            .shape_id = sid,
            .shape_kind = .sphere,
        });

        try self.prim_refs.append(allocator, .{ .group_id = gid, .prim_id = 0 });
        return sid;
    }

    pub fn addCylinder(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        cyl: *const Cylinder,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        const sid: u32 = @intCast(self.cylinders.items.len);
        try self.cylinders.append(allocator, cyl.*);

        const gid = try self.pushGroup(allocator, .{
            .material_id = material_id,
            .area_light_id = area_light_id,
            .medium_inside = medium_inside,
            .medium_outside = medium_outside,
            .alpha_tex_id = alpha_tex_id,
            .shape_id = sid,
            .shape_kind = .cylinder,
        });

        try self.prim_refs.append(allocator, .{ .group_id = gid, .prim_id = 0 });
        return sid;
    }

    pub fn addDisk(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        disk: *const Disk,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        const sid: u32 = @intCast(self.disks.items.len);
        try self.disks.append(allocator, disk.*);

        const gid = try self.pushGroup(allocator, .{
            .material_id = material_id,
            .area_light_id = area_light_id,
            .medium_inside = medium_inside,
            .medium_outside = medium_outside,
            .alpha_tex_id = alpha_tex_id,
            .shape_id = sid,
            .shape_kind = .disk,
        });

        try self.prim_refs.append(allocator, .{ .group_id = gid, .prim_id = 0 });
        return sid;
    }

    pub fn addCurves(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        curves_in: []const Curve,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        return self.addCurvesXf(allocator, curves_in, Transform.identity(), material_id, area_light_id, medium_inside, medium_outside, alpha_tex_id);
    }

    pub fn addCurvesXf(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        curves_in: []const Curve,
        xf: Transform,
        material_id: i32,
        area_light_id: i32,
        medium_inside: i32,
        medium_outside: i32,
        alpha_tex_id: i32,
    ) !u32 {
        if (curves_in.len == 0) return invalid_index;
        const xid: u32 = @intCast(self.curve_xforms.items.len);
        try self.curve_xforms.append(allocator, xf);
        const first_cid: u32 = @intCast(self.curves.items.len);
        const gid = try self.pushGroup(allocator, .{
            .material_id = material_id,
            .area_light_id = area_light_id,
            .medium_inside = medium_inside,
            .medium_outside = medium_outside,
            .alpha_tex_id = alpha_tex_id,
            .shape_id = xid,
            .shape_kind = .curve,
        });

        var add_curves: usize = 0;
        var add_prims: usize = 0;
        for (curves_in) |c| {
            if (c.type == .ribbon) self.has_ribbon_curves = true;
            if (c.split_depth <= 6) {
                add_curves += 1;
                add_prims += @as(usize, 1) << @intCast(c.split_depth);
            } else {
                const shift: u4 = @intCast(@min(c.split_depth, 10));
                const n_segs: usize = @as(usize, 1) << shift;
                add_curves += n_segs;
                add_prims += n_segs;
            }
        }
        if (self.curves.items.len + add_curves > (@as(usize, 1) << 26)) {
            return error.CurveCapacityOverflow;
        }
        try self.curves.ensureUnusedCapacity(allocator, add_curves);
        try self.prim_refs.ensureUnusedCapacity(allocator, add_prims);

        for (curves_in) |c| {
            if (c.split_depth <= 6) {
                const cid: u32 = @intCast(self.curves.items.len);
                self.curves.appendAssumeCapacity(c);
                const n_segs: u32 = @as(u32, 1) << @intCast(c.split_depth);
                const enc_base: u32 = cid << 6;
                for (0..n_segs) |seg_i| {
                    self.prim_refs.appendAssumeCapacity(.{
                        .group_id = gid,
                        .prim_id = enc_base | @as(u32, @intCast(seg_i)),
                    });
                }
            } else {
                const shift: u4 = @intCast(@min(c.split_depth, 10));
                const n_segs: usize = @as(usize, 1) << shift;
                const base_cid: u32 = @intCast(self.curves.items.len);
                const dst_slice = self.curves.addManyAsSliceAssumeCapacity(n_segs);
                _ = c.split(dst_slice);
                for (0..n_segs) |seg_i| {
                    self.prim_refs.appendAssumeCapacity(.{
                        .group_id = gid,
                        .prim_id = (base_cid + @as(u32, @intCast(seg_i))) << 6,
                    });
                }
            }
        }
        return first_cid;
    }

    pub fn addInstance(
        self: *BVHBuilder,
        allocator: std.mem.Allocator,
        inst: *const BVHInstance,
    ) !u32 {
        if (inst.blas.nodes.len == 0) return invalid_index;
        const iid: u32 = @intCast(self.instances.items.len);
        try self.instances.append(allocator, inst.*);

        const gid = try self.pushGroup(allocator, .{
            .material_id = inst.material_override,
            .area_light_id = inst.area_light_override,
            .medium_inside = inst.medium_inside,
            .medium_outside = inst.medium_outside,
            .alpha_tex_id = -1,
            .shape_id = iid,
            .shape_kind = .instance,
        });

        try self.prim_refs.append(allocator, .{ .group_id = gid, .prim_id = iid });
        return iid;
    }

    pub fn build(self: *const BVHBuilder, allocator: std.mem.Allocator) !BVH {
        return self.buildWithOptions(allocator, .{});
    }

    pub fn buildConsume(self: *BVHBuilder, allocator: std.mem.Allocator) !BVH {
        return self.buildConsumeWithOptions(allocator, .{});
    }

    pub fn buildWithOptions(self: *const BVHBuilder, allocator: std.mem.Allocator, opts: BuildOptions) !BVH {
        var mutable_copy = self.*;
        return bvhBuildImpl(&mutable_copy, allocator, opts, false);
    }

    pub fn buildConsumeWithOptions(self: *BVHBuilder, allocator: std.mem.Allocator, opts: BuildOptions) !BVH {
        return bvhBuildImpl(self, allocator, opts, true);
    }

    pub fn buildKdTree(self: *const BVHBuilder, allocator: std.mem.Allocator, opts: KdTreeOptions) !KdTree {
        var mutable_copy = self.*;
        return kdTreeBuildImpl(&mutable_copy, allocator, opts, false);
    }

    pub fn buildKdTreeConsume(self: *BVHBuilder, allocator: std.mem.Allocator, opts: KdTreeOptions) !KdTree {
        return kdTreeBuildImpl(self, allocator, opts, true);
    }
};

// ============================================================================
// 6. Parallel 12-Bucket SAH / Middle / Equal / HLBVH BVH2 Builder
// ============================================================================

const BVHBuildPrim = extern struct {
    pmin: [3]Float align(32) = .{ 0, 0, 0 },
    prim_index: u32 = 0,
    pmax: [3]Float = .{ 0, 0, 0 },
    _pad: u32 = 0,
};

comptime {
    if (!types.float_as_double) {
        std.debug.assert(@sizeOf(BVHBuildPrim) == 32);
        std.debug.assert(@alignOf(BVHBuildPrim) == 32);
    }
}

const SimdBox = struct {
    bmin: Float4 align(@alignOf(Float4)) = .{ types.inf, types.inf, types.inf, 0.0 },
    bmax: Float4 = .{ -types.inf, -types.inf, -types.inf, 0.0 },

    inline fn empty() SimdBox {
        return .{};
    }

    inline fn accum(self: *SimdBox, c2: *SimdBox, bp: *const BVHBuildPrim) void {
        const mn = Float4{ bp.pmin[0], bp.pmin[1], bp.pmin[2], 0.0 };
        const mx = Float4{ bp.pmax[0], bp.pmax[1], bp.pmax[2], 0.0 };
        self.bmin = v4Min(self.bmin, mn);
        self.bmax = v4Max(self.bmax, mx);
        const half: Float4 = @splat(0.5);
        const c2v = mn * half + mx * half;
        c2.bmin = v4Min(c2.bmin, c2v);
        c2.bmax = v4Max(c2.bmax, c2v);
    }

    inline fn unionInPlace(self: *SimdBox, other: SimdBox) void {
        self.bmin = v4Min(self.bmin, other.bmin);
        self.bmax = v4Max(self.bmax, other.bmax);
    }

    inline fn toBounds3(self: SimdBox) Bounds3 {
        return .{
            .pmin = Vec3.init(self.bmin[0], self.bmin[1], self.bmin[2]),
            .pmax = Vec3.init(self.bmax[0], self.bmax[1], self.bmax[2]),
        };
    }

    inline fn surfaceArea(self: SimdBox) Float {
        const d = self.bmax - self.bmin;
        if (d[0] < 0.0 or d[1] < 0.0 or d[2] < 0.0) return 0.0;
        return 2.0 * (d[0] * d[1] + d[0] * d[2] + d[1] * d[2]);
    }

    inline fn maxDim(self: SimdBox) usize {
        const d = self.bmax - self.bmin;
        return if (d[0] > d[1]) (if (d[0] > d[2]) 0 else 2) else (if (d[1] > d[2]) 1 else 2);
    }
};

inline fn bprimMin4(bp: *const BVHBuildPrim) Float4 {
    return .{ bp.pmin[0], bp.pmin[1], bp.pmin[2], 0.0 };
}

inline fn bprimMax4(bp: *const BVHBuildPrim) Float4 {
    return .{ bp.pmax[0], bp.pmax[1], bp.pmax[2], 0.0 };
}

fn builderPrimBounds(b: *const BVHBuilder, pi: u32) Bounds3 {
    const ref = b.prim_refs.items[pi];
    const g = b.groups.items[ref.group_id];
    return switch (g.shape_kind) {
        .triangle => shapes.triangleBounds(b.trimeshes.items[g.shape_id], @intCast(ref.prim_id)),
        .blp => shapes.blpBounds(b.blpmeshes.items[g.shape_id], @intCast(ref.prim_id)),
        .sphere => b.spheres.items[g.shape_id].bounds(),
        .cylinder => b.cylinders.items[g.shape_id].bounds(),
        .disk => b.disks.items[g.shape_id].bounds(),
        .curve => blk: {
            const seg = b.curves.items[ref.prim_id >> 6].extractSubseg(ref.prim_id & 63);
            break :blk b.curve_xforms.items[g.shape_id].applyBounds(seg.bounds());
        },
        .instance => blk: {
            const inst = &b.instances.items[g.shape_id];
            if (inst.is_animated) {
                break :blk fc.motionBoundsExact(&inst.anim_render_from_obj, inst.blas.world_bounds);
            }
            break :blk inst.render_from_obj.applyBounds(inst.blas.world_bounds);
        },
    };
}

const FillBuildPrimsCtx = struct {
    b: *const BVHBuilder,
    bprims: []BVHBuildPrim,
};

fn fillBprimsWorker(ctx: FillBuildPrimsCtx, start: usize, end: usize) void {
    for (start..end) |idx| {
        const box = builderPrimBounds(ctx.b, @intCast(idx));
        ctx.bprims[idx] = .{
            .pmin = .{ box.pmin.x, box.pmin.y, box.pmin.z },
            .prim_index = @intCast(idx),
            .pmax = .{ box.pmax.x, box.pmax.y, box.pmax.z },
            ._pad = 0,
        };
    }
}

fn computeRangeBounds(bprims: []const BVHBuildPrim, start: u32, end: u32, out_b: *SimdBox, out_c2: *SimdBox) void {
    var box = SimdBox.empty();
    var c2 = SimdBox.empty();
    for (start..end) |idx| {
        box.accum(&c2, &bprims[idx]);
    }
    out_b.* = box;
    out_c2.* = c2;
}

inline fn primCenter(p: *const BVHBuildPrim, dim: usize) Float {
    return p.pmin[dim] * 0.5 + p.pmax[dim] * 0.5;
}

inline fn bucketCoord(x: Float, lo: Float, extent: Float) Float {
    const coord = 12.0 * ((x - lo) / extent);
    return if (m.isfinite(coord)) coord else if (x > lo) 12.0 else 0.0;
}

/// Hoare 2-pointer in-place partition computing exact Left & Right (bounds, c2bounds) in 1 pass.
fn hoarePartitionBounds(
    comptime buckets: bool,
    bprims: []BVHBuildPrim,
    start: u32,
    end: u32,
    dim: usize,
    c2min: Float,
    extent: Float,
    thresh: Float,
    out_lb: *SimdBox,
    out_lc2: *SimdBox,
    out_rb: *SimdBox,
    out_rc2: *SimdBox,
) u32 {
    var lB = SimdBox.empty();
    var lC = SimdBox.empty();
    var rB = SimdBox.empty();
    var rC = SimdBox.empty();
    var lo: u32 = start;
    var hi: u32 = end;
    while (true) {
        while (lo < hi) {
            const c2a = primCenter(&bprims[lo], dim);
            if ((if (buckets) bucketCoord(c2a, c2min, extent) else c2a) >= thresh) break;
            lB.accum(&lC, &bprims[lo]);
            lo += 1;
        }
        while (lo < hi) {
            const c2a = primCenter(&bprims[hi - 1], dim);
            if ((if (buckets) bucketCoord(c2a, c2min, extent) else c2a) < thresh) break;
            hi -= 1;
            rB.accum(&rC, &bprims[hi]);
        }
        if (lo >= hi) break;
        hi -= 1;
        const tmp = bprims[lo];
        bprims[lo] = bprims[hi];
        bprims[hi] = tmp;
        lB.accum(&lC, &bprims[lo]);
        rB.accum(&rC, &bprims[hi]);
        lo += 1;
    }
    out_lb.* = lB;
    out_lc2.* = lC;
    out_rb.* = rB;
    out_rc2.* = rC;
    return lo;
}

const Order = @import("primitive_order.zig").Order;

fn centroidLess(dim: usize, a: BVHBuildPrim, b: BVHBuildPrim) bool {
    return primCenter(&a, dim) < primCenter(&b, dim);
}

fn nthElementCentroid(bprims: []BVHBuildPrim, start: u32, mid: u32, end: u32, dim: usize) void {
    Order(BVHBuildPrim, usize, centroidLess).select(bprims[start..end], mid - start, dim);
}

const NodeKind = enum(u8) {
    tri_opaque = 0,
    tri_alpha = 1,
    curve = 2,
    blp = 3,
    instance = 4,
    generic = 5,
};

const BVH2Node = struct {
    bounds: Bounds3 = Bounds3.empty(),
    // Interior: a = c0, b = c1 (node indices in bvh2_nodes)
    // Leaf: a = first_prim, b = n_prims
    a: u32 = 0,
    b: u32 = 0,
    subtree_prims: u32 = 0,
    is_leaf: bool = false,
    axis: u2 = 0,
    kind: NodeKind = .generic,
    collapse: bool = false,

    inline fn c0(self: *const BVH2Node) u32 {
        return self.a;
    }
    inline fn c1(self: *const BVH2Node) u32 {
        return self.b;
    }
    inline fn firstPrim(self: *const BVH2Node) u32 {
        return self.a;
    }
    inline fn primCount(self: *const BVH2Node) u32 {
        return self.b;
    }
};

inline fn binIndexClamp(raw_f: Float, comptime n_buckets: usize) usize {
    if (raw_f <= 0.0 or m.cfIsnan(raw_f)) return 0;
    const max_f: Float = @floatFromInt(n_buckets - 1);
    if (raw_f >= max_f) return n_buckets - 1;
    return @intFromFloat(raw_f);
}

fn bvh2BuildRec(
    bprims: []BVHBuildPrim,
    start: u32,
    end: u32,
    depth: i32,
    leaf_stop: u32,
    split_method: SplitMethod,
    b_in: SimdBox,
    c2_in: SimdBox,
    nodes: []BVH2Node,
    node_cnt: *u32,
) u32 {
    const my_idx = node_cnt.*;
    node_cnt.* += 1;
    nodes[my_idx] = .{ .bounds = b_in.toBounds3() };
    const n = end - start;

    // maxnodeprims limits the SAH cost test. Equal and middle split
    // until a single primitive remains or its centroids coincide.
    if (n <= 1 or depth >= 120 or b_in.surfaceArea() == 0) {
        nodes[my_idx].is_leaf = true;
        nodes[my_idx].a = start;
        nodes[my_idx].b = n;
        return my_idx;
    }

    const dim = c2_in.maxDim();
    nodes[my_idx].axis = @intCast(dim);
    const c2min_arr: [4]Float = c2_in.bmin;
    const c2max_arr: [4]Float = c2_in.bmax;
    const c2min = c2min_arr[dim];
    const c2max = c2max_arr[dim];
    const c2ext = c2max - c2min;

    if (!(c2ext > 0.0)) {
        nodes[my_idx].is_leaf = true;
        nodes[my_idx].a = start;
        nodes[my_idx].b = n;
        return my_idx;
    }

    if (depth >= 64) {
        const mid = start + (n >> 1);
        var lb: SimdBox = undefined;
        var lc2: SimdBox = undefined;
        var rb: SimdBox = undefined;
        var rc2: SimdBox = undefined;
        computeRangeBounds(bprims, start, mid, &lb, &lc2);
        computeRangeBounds(bprims, mid, end, &rb, &rc2);
        nodes[my_idx].is_leaf = false;
        const left_c = bvh2BuildRec(bprims, start, mid, depth + 1, leaf_stop, split_method, lb, lc2, nodes, node_cnt);
        const right_c = bvh2BuildRec(bprims, mid, end, depth + 1, leaf_stop, split_method, rb, rc2, nodes, node_cnt);
        nodes[my_idx].a = left_c;
        nodes[my_idx].b = right_c;
        return my_idx;
    }

    if (n == 2) {
        const c0a = primCenter(&bprims[start], dim);
        const c1a = primCenter(&bprims[start + 1], dim);
        if (c0a > c1a) {
            const tmp = bprims[start];
            bprims[start] = bprims[start + 1];
            bprims[start + 1] = tmp;
        }
        var lb = SimdBox.empty();
        var lc2 = SimdBox.empty();
        var rb = SimdBox.empty();
        var rc2 = SimdBox.empty();
        lb.accum(&lc2, &bprims[start]);
        rb.accum(&rc2, &bprims[start + 1]);
        nodes[my_idx].is_leaf = false;
        const left_c = bvh2BuildRec(bprims, start, start + 1, depth + 1, leaf_stop, split_method, lb, lc2, nodes, node_cnt);
        const right_c = bvh2BuildRec(bprims, start + 1, end, depth + 1, leaf_stop, split_method, rb, rc2, nodes, node_cnt);
        nodes[my_idx].a = left_c;
        nodes[my_idx].b = right_c;
        return my_idx;
    }

    var lb: SimdBox = undefined;
    var lc2: SimdBox = undefined;
    var rb: SimdBox = undefined;
    var rc2: SimdBox = undefined;
    var mid: u32 = start + (n >> 1);

    switch (split_method) {
        .middle => {
            mid = hoarePartitionBounds(false, bprims, start, end, dim, c2min, c2ext, (c2min + c2max) / 2, &lb, &lc2, &rb, &rc2);
            if (mid == start or mid == end) {
                mid = start + (n >> 1);
                nthElementCentroid(bprims, start, mid, end, dim);
                computeRangeBounds(bprims, start, mid, &lb, &lc2);
                computeRangeBounds(bprims, mid, end, &rb, &rc2);
            }
        },
        .equal => {
            mid = start + (n >> 1);
            nthElementCentroid(bprims, start, mid, end, dim);
            computeRangeBounds(bprims, start, mid, &lb, &lc2);
            computeRangeBounds(bprims, mid, end, &rb, &rc2);
        },
        .sah, .hlbvh => {
            // 12-Bucket SAH Binning
            const n_buckets: usize = 12;
            var bk_box: [n_buckets]SimdBox = @splat(SimdBox.empty());
            var bk_cnt: [n_buckets]u32 = @splat(0);

            const extent = c2ext;
            for (start..end) |idx| {
                const c2a = primCenter(&bprims[idx], dim);
                const bi = binIndexClamp(bucketCoord(c2a, c2min, extent), n_buckets);
                bk_box[bi].bmin = v4Min(bk_box[bi].bmin, bprimMin4(&bprims[idx]));
                bk_box[bi].bmax = v4Max(bk_box[bi].bmax, bprimMax4(&bprims[idx]));
                bk_cnt[bi] += 1;
            }

            var cost: [n_buckets - 1]Float = undefined;
            var cur_b = SimdBox.empty();
            var cur_c: u32 = 0;
            for (0..n_buckets - 1) |k| {
                cur_b.unionInPlace(bk_box[k]);
                cur_c += bk_cnt[k];
                cost[k] = @as(Float, @floatFromInt(cur_c)) * cur_b.surfaceArea();
            }
            cur_b = SimdBox.empty();
            cur_c = 0;
            var k_rev: usize = n_buckets - 1;
            while (k_rev >= 1) : (k_rev -= 1) {
                cur_b.unionInPlace(bk_box[k_rev]);
                cur_c += bk_cnt[k_rev];
                cost[k_rev - 1] += @as(Float, @floatFromInt(cur_c)) * cur_b.surfaceArea();
            }

            var best_split: usize = 0;
            var min_cost: Float = cost[0];
            for (1..n_buckets - 1) |k| {
                if (cost[k] < min_cost) {
                    min_cost = cost[k];
                    best_split = k;
                }
            }

            const sa_tot = b_in.surfaceArea();
            const leaf_cost: Float = @floatFromInt(n);
            const split_cost: Float = if (sa_tot > 0.0) (0.5 + min_cost / sa_tot) else 0.0;
            if (n <= leaf_stop and !(split_cost < leaf_cost)) {
                nodes[my_idx].is_leaf = true;
                nodes[my_idx].a = start;
                nodes[my_idx].b = n;
                return my_idx;
            }

            const thresh: Float = @floatFromInt(best_split + 1);
            mid = hoarePartitionBounds(true, bprims, start, end, dim, c2min, extent, thresh, &lb, &lc2, &rb, &rc2);
            if (mid == start or mid == end) {
                mid = start + (n >> 1);
                computeRangeBounds(bprims, start, mid, &lb, &lc2);
                computeRangeBounds(bprims, mid, end, &rb, &rc2);
            }
        },
    }

    nodes[my_idx].is_leaf = false;
    const left_c = bvh2BuildRec(bprims, start, mid, depth + 1, leaf_stop, split_method, lb, lc2, nodes, node_cnt);
    const right_c = bvh2BuildRec(bprims, mid, end, depth + 1, leaf_stop, split_method, rb, rc2, nodes, node_cnt);
    nodes[my_idx].a = left_c;
    nodes[my_idx].b = right_c;
    return my_idx;
}

// Parallel top-frontier SAH BVH2 build (parallel binning + O(1)-scratch in-place parallel Hoare partition)
const bvh2_max_tasks: usize = 128;
const bvh2_par_slices: usize = 32;
const bvh2_par_thresh: u32 = 32768;
const bvh2_hoare_max_chunks: usize = 128;

const BVH2Task = struct {
    parent_node: i32 = -1,
    child_slot: u8 = 0, // 0 or 1
    start: u32 = 0,
    end: u32 = 0,
    depth: i32 = 0,
    box: SimdBox = SimdBox.empty(),
    c2box: SimdBox = SimdBox.empty(),
    node_slice_base: u32 = 0,
};

const BVH2BoundsParCtx = struct {
    src: []const BVHBuildPrim,
    start: u32,
    len: u32,
    n_slices: usize,
    slice_b: [bvh2_par_slices]SimdBox = @splat(SimdBox.empty()),
    slice_c2: [bvh2_par_slices]SimdBox = @splat(SimdBox.empty()),
};

fn bvh2BoundsSliceWorker(ctx: *BVH2BoundsParCtx, s0: usize, s1: usize) void {
    for (s0..s1) |s| {
        const a: u32 = ctx.start + @as(u32, @intCast((@as(u64, s) * @as(u64, ctx.len)) / @as(u64, ctx.n_slices)));
        const b: u32 = ctx.start + @as(u32, @intCast((@as(u64, s + 1) * @as(u64, ctx.len)) / @as(u64, ctx.n_slices)));
        computeRangeBounds(ctx.src, a, b, &ctx.slice_b[s], &ctx.slice_c2[s]);
    }
}

fn computeRangeBoundsPar(
    src: []const BVHBuildPrim,
    start: u32,
    end: u32,
    nthreads: usize,
    out_b: *SimdBox,
    out_c2: *SimdBox,
) void {
    const len = end - start;
    if (nthreads <= 1 or len < bvh2_par_thresh) {
        computeRangeBounds(src, start, end, out_b, out_c2);
        return;
    }
    const ns = @min(bvh2_par_slices, nthreads * 2);
    var ctx = BVH2BoundsParCtx{ .src = src, .start = start, .len = len, .n_slices = ns };
    thread.parallelFor(ns, 1, &ctx, bvh2BoundsSliceWorker);
    var box = SimdBox.empty();
    var c2 = SimdBox.empty();
    for (0..ns) |s| {
        box.unionInPlace(ctx.slice_b[s]);
        c2.unionInPlace(ctx.slice_c2[s]);
    }
    out_b.* = box;
    out_c2.* = c2;
}

const BVH2BinParCtx = struct {
    src: []const BVHBuildPrim,
    start: u32,
    len: u32,
    n_slices: usize,
    dim: usize,
    c2min: Float,
    extent: Float,
    bk_box: [bvh2_par_slices][12]SimdBox = undefined,
    bk_cnt: [bvh2_par_slices][12]u32 = undefined,
};

fn bvh2BinSliceWorker(ctx: *BVH2BinParCtx, s0: usize, s1: usize) void {
    const dim = ctx.dim;
    const c2min = ctx.c2min;
    const extent = ctx.extent;
    for (s0..s1) |s| {
        var bkb: [12]SimdBox = @splat(SimdBox.empty());
        var bkc: [12]u32 = @splat(0);
        const a: u32 = ctx.start + @as(u32, @intCast((@as(u64, s) * @as(u64, ctx.len)) / @as(u64, ctx.n_slices)));
        const b: u32 = ctx.start + @as(u32, @intCast((@as(u64, s + 1) * @as(u64, ctx.len)) / @as(u64, ctx.n_slices)));
        for (a..b) |idx| {
            const c2a = primCenter(&ctx.src[idx], dim);
            const bi = binIndexClamp(bucketCoord(c2a, c2min, extent), 12);
            bkb[bi].bmin = v4Min(bkb[bi].bmin, bprimMin4(&ctx.src[idx]));
            bkb[bi].bmax = v4Max(bkb[bi].bmax, bprimMax4(&ctx.src[idx]));
            bkc[bi] += 1;
        }
        ctx.bk_box[s] = bkb;
        ctx.bk_cnt[s] = bkc;
    }
}

// Classify once, then pair misplaced lanes by global rank. This gives
// every worker the same disjoint swaps as a serial two-pointer partition.
const BVH2SplitChunk = struct {
    lb: SimdBox align(64) = .{},
    lc2: SimdBox = .{},
    rb: SimdBox = .{},
    rc2: SimdBox = .{},
    left: u32 = 0,
};

const BVH2Split = struct {
    prims: []BVHBuildPrim,
    left: []u64,
    dim: usize,
    c2min: Float,
    extent: Float,
    thresh: Float,
    chunks: usize,
    mid: u32 = 0,
    first: [bvh2_hoare_max_chunks + 1]u32 = undefined,
    prefix: [bvh2_hoare_max_chunks + 1]u32 = undefined,
    out: [bvh2_hoare_max_chunks]BVH2SplitChunk = undefined,

    fn mark(ctx: *BVH2Split, c0: usize, c1: usize) void {
        for (c0..c1) |c| {
            const o = &ctx.out[c];
            o.* = .{};
            var i = ctx.first[c];
            const end = ctx.first[c + 1];
            while (i < end) {
                const w = i / 64;
                const count = @min(64, end - i);
                var mask: u64 = 0;
                for (0..count) |k| {
                    const p = &ctx.prims[i];
                    if (bucketCoord(primCenter(p, ctx.dim), ctx.c2min, ctx.extent) < ctx.thresh) {
                        mask |= @as(u64, 1) << @intCast(k);
                        o.lb.accum(&o.lc2, p);
                        o.left += 1;
                    } else {
                        o.rb.accum(&o.rc2, p);
                    }
                    i += 1;
                }
                ctx.left[w] = mask;
            }
        }
    }

    inline fn isLeft(ctx: *const BVH2Split, i: u32) bool {
        return (ctx.left[i / 64] >> @as(u6, @truncate(i))) & 1 != 0;
    }

    fn swapRanks(ctx: *BVH2Split, c0: usize, c1: usize) void {
        for (c0..c1) |c| {
            var i = ctx.first[c];
            const end = @min(ctx.first[c + 1], ctx.mid);
            while (i < end and ctx.isLeft(i)) i += 1;
            if (i >= end) continue;
            const rank = ctx.mid - (ctx.first[c] - ctx.prefix[c]);
            var r = ctx.chunks;
            while (ctx.prefix[r - 1] >= rank) r -= 1;
            var j = ctx.first[r];
            var skip = ctx.prefix[r] - rank;
            while (skip > 0) {
                j -= 1;
                if (ctx.isLeft(j)) skip -= 1;
            }
            while (i < end) : (i += 1) {
                if (ctx.isLeft(i)) continue;
                j -= 1;
                while (!ctx.isLeft(j)) j -= 1;
                std.mem.swap(BVHBuildPrim, &ctx.prims[i], &ctx.prims[j]);
            }
        }
    }
};

fn bvh2ParallelPartitionBounds(
    scratch: []u64,
    bprims: []BVHBuildPrim,
    start: u32,
    end: u32,
    dim: usize,
    c2min: Float,
    extent: Float,
    thresh: Float,
    lb: *SimdBox,
    lc2: *SimdBox,
    rb: *SimdBox,
    rc2: *SimdBox,
) u32 {
    const len = end - start;
    const words = (len - 1) / 64 + 1;
    const chunks = std.math.clamp(@as(usize, len / 16384), 16, bvh2_hoare_max_chunks);
    var ctx = BVH2Split{
        .prims = bprims[start..end],
        .left = scratch[0..words],
        .dim = dim,
        .c2min = c2min,
        .extent = extent,
        .thresh = thresh,
        .chunks = chunks,
    };
    for (0..chunks) |c| ctx.first[c] = @intCast(c * words / chunks * 64);
    ctx.first[chunks] = len;
    thread.parallelFor(chunks, 1, &ctx, BVH2Split.mark);
    lb.* = .{};
    lc2.* = .{};
    rb.* = .{};
    rc2.* = .{};
    ctx.prefix[0] = 0;
    for (0..chunks) |c| {
        const o = &ctx.out[c];
        lb.unionInPlace(o.lb);
        lc2.unionInPlace(o.lc2);
        rb.unionInPlace(o.rb);
        rc2.unionInPlace(o.rc2);
        ctx.prefix[c + 1] = ctx.prefix[c] + o.left;
    }
    ctx.mid = ctx.prefix[chunks];
    thread.parallelFor(chunks, 1, &ctx, BVH2Split.swapRanks);
    return start + ctx.mid;
}

const BVH2ParCtx = struct {
    bprims: []BVHBuildPrim,
    nodes: []BVH2Node,
    tasks: []const BVH2Task,
    leaf_stop: u32,
    split_method: SplitMethod,
};

fn bvh2ParWorker(ctx: *const BVH2ParCtx, start: usize, end: usize) void {
    for (start..end) |t_idx| {
        const tk = ctx.tasks[t_idx];
        var local_cnt = tk.node_slice_base;
        const sub_root = bvh2BuildRec(
            ctx.bprims,
            tk.start,
            tk.end,
            tk.depth,
            ctx.leaf_stop,
            ctx.split_method,
            tk.box,
            tk.c2box,
            ctx.nodes,
            &local_cnt,
        );
        const parent_u: usize = @intCast(tk.parent_node);
        if (tk.child_slot == 0) {
            ctx.nodes[parent_u].a = sub_root;
        } else {
            ctx.nodes[parent_u].b = sub_root;
        }
    }
}

fn buildBvh2Parallel(
    allocator: std.mem.Allocator,
    bprims: []BVHBuildPrim,
    n_prims: u32,
    leaf_stop: u32,
    split_method: SplitMethod,
    nodes: []BVH2Node,
    out_node_cnt: *u32,
) !u32 {
    const nthreads = thread.getNumThreads();
    var root_b: SimdBox = undefined;
    var root_c2: SimdBox = undefined;
    computeRangeBoundsPar(bprims, 0, n_prims, nthreads, &root_b, &root_c2);

    if (nthreads <= 1 or n_prims < 8192 or split_method != .sah) {
        var cnt: u32 = 0;
        const r = bvh2BuildRec(bprims, 0, n_prims, 0, leaf_stop, split_method, root_b, root_c2, nodes, &cnt);
        out_node_cnt.* = cnt;
        return r;
    }

    // Reuse a single bit per primitive across all top-level partitions.
    const words = if (n_prims >= bvh2_par_thresh) (n_prims - 1) / 64 + 1 else 0;
    const scratch = try allocator.alloc(u64, words);
    defer allocator.free(scratch);
    var tasks: [bvh2_max_tasks]BVH2Task = undefined;
    var n_tasks: usize = 1;
    var top_nodes: u32 = 0;
    tasks[0] = .{
        .parent_node = -1,
        .child_slot = 0,
        .start = 0,
        .end = n_prims,
        .depth = 0,
        .box = root_b,
        .c2box = root_c2,
        .node_slice_base = 0,
    };

    while (n_tasks < bvh2_max_tasks) {
        var best: ?usize = null;
        var best_n: u32 = 2048;
        for (0..n_tasks) |idx| {
            const len = tasks[idx].end - tasks[idx].start;
            if (len > best_n) {
                const centers = tasks[idx].c2box;
                const axis = centers.maxDim();
                const hi: [4]Float = centers.bmax;
                const lo: [4]Float = centers.bmin;
                if (!(hi[axis] > lo[axis]) or tasks[idx].box.surfaceArea() == 0) continue;
                best_n = len;
                best = idx;
            }
        }
        const best_idx = best orelse break;
        const tk = tasks[best_idx];
        const len = tk.end - tk.start;

        const dim = tk.c2box.maxDim();
        const c2min_arr: [4]Float = tk.c2box.bmin;
        const c2max_arr: [4]Float = tk.c2box.bmax;
        const c2min = c2min_arr[dim];
        const c2ext = c2max_arr[dim] - c2min;
        var lb: SimdBox = undefined;
        var lc2: SimdBox = undefined;
        var rb: SimdBox = undefined;
        var rc2: SimdBox = undefined;
        var mid: u32 = undefined;

        if (len >= bvh2_par_thresh) {
            const nb: usize = 12;
            const ns = @min(bvh2_par_slices, nthreads * 2);
            const extent = c2ext;
            var bctx = BVH2BinParCtx{
                .src = bprims,
                .start = tk.start,
                .len = len,
                .n_slices = ns,
                .dim = dim,
                .c2min = c2min,
                .extent = extent,
            };
            thread.parallelFor(ns, 1, &bctx, bvh2BinSliceWorker);

            var bkb: [nb]SimdBox = @splat(SimdBox.empty());
            var bkc: [nb]u32 = @splat(0);
            for (0..ns) |s| {
                for (0..nb) |k| {
                    bkb[k].unionInPlace(bctx.bk_box[s][k]);
                    bkc[k] += bctx.bk_cnt[s][k];
                }
            }

            var cost: [nb - 1]Float = undefined;
            var cb = SimdBox.empty();
            var cc: u32 = 0;
            for (0..nb - 1) |k| {
                cb.unionInPlace(bkb[k]);
                cc += bkc[k];
                cost[k] = @as(Float, @floatFromInt(cc)) * cb.surfaceArea();
            }
            cb = SimdBox.empty();
            cc = 0;
            var kr: usize = nb - 1;
            while (kr >= 1) : (kr -= 1) {
                cb.unionInPlace(bkb[kr]);
                cc += bkc[kr];
                cost[kr - 1] += @as(Float, @floatFromInt(cc)) * cb.surfaceArea();
            }
            var bs: usize = 0;
            for (1..nb - 1) |k| {
                if (cost[k] < cost[bs]) bs = k;
            }
            var bin_left: u32 = 0;
            for (0..bs + 1) |k| bin_left += bkc[k];

            if (bin_left == 0 or bin_left == len) {
                mid = tk.start + (len >> 1);
                computeRangeBoundsPar(bprims, tk.start, mid, nthreads, &lb, &lc2);
                computeRangeBoundsPar(bprims, mid, tk.end, nthreads, &rb, &rc2);
            } else {
                mid = bvh2ParallelPartitionBounds(
                    scratch,
                    bprims,
                    tk.start,
                    tk.end,
                    dim,
                    c2min,
                    extent,
                    @floatFromInt(bs + 1),
                    &lb,
                    &lc2,
                    &rb,
                    &rc2,
                );
                if (mid == tk.start or mid == tk.end) {
                    mid = tk.start + (len >> 1);
                    computeRangeBoundsPar(bprims, tk.start, mid, nthreads, &lb, &lc2);
                    computeRangeBoundsPar(bprims, mid, tk.end, nthreads, &rb, &rc2);
                }
            }
        } else {
            const nb: usize = 12;
            var bkb: [nb]SimdBox = @splat(SimdBox.empty());
            var bkc: [nb]u32 = @splat(0);
            const extent = c2ext;
            for (tk.start..tk.end) |idx| {
                const c2a = primCenter(&bprims[idx], dim);
                const bi = binIndexClamp(bucketCoord(c2a, c2min, extent), nb);
                bkb[bi].bmin = v4Min(bkb[bi].bmin, bprimMin4(&bprims[idx]));
                bkb[bi].bmax = v4Max(bkb[bi].bmax, bprimMax4(&bprims[idx]));
                bkc[bi] += 1;
            }
            var cost: [nb - 1]Float = undefined;
            var cb = SimdBox.empty();
            var cc: u32 = 0;
            for (0..nb - 1) |k| {
                cb.unionInPlace(bkb[k]);
                cc += bkc[k];
                cost[k] = @as(Float, @floatFromInt(cc)) * cb.surfaceArea();
            }
            cb = SimdBox.empty();
            cc = 0;
            var kr: usize = nb - 1;
            while (kr >= 1) : (kr -= 1) {
                cb.unionInPlace(bkb[kr]);
                cc += bkc[kr];
                cost[kr - 1] += @as(Float, @floatFromInt(cc)) * cb.surfaceArea();
            }
            var bs: usize = 0;
            for (1..nb - 1) |k| {
                if (cost[k] < cost[bs]) bs = k;
            }
            mid = hoarePartitionBounds(
                true,
                bprims,
                tk.start,
                tk.end,
                dim,
                c2min,
                extent,
                @floatFromInt(bs + 1),
                &lb,
                &lc2,
                &rb,
                &rc2,
            );
            if (mid == tk.start or mid == tk.end) {
                mid = tk.start + (len >> 1);
                computeRangeBounds(bprims, tk.start, mid, &lb, &lc2);
                computeRangeBounds(bprims, mid, tk.end, &rb, &rc2);
            }
        }

        const ni = top_nodes;
        top_nodes += 1;
        nodes[ni] = .{ .bounds = tk.box.toBounds3(), .is_leaf = false, .axis = @intCast(dim) };
        if (tk.parent_node >= 0) {
            const p_u: usize = @intCast(tk.parent_node);
            if (tk.child_slot == 0) nodes[p_u].a = ni else nodes[p_u].b = ni;
        }

        tasks[best_idx] = .{
            .parent_node = @intCast(ni),
            .child_slot = 0,
            .start = tk.start,
            .end = mid,
            .depth = tk.depth + 1,
            .box = lb,
            .c2box = lc2,
            .node_slice_base = 0,
        };
        tasks[n_tasks] = .{
            .parent_node = @intCast(ni),
            .child_slot = 1,
            .start = mid,
            .end = tk.end,
            .depth = tk.depth + 1,
            .box = rb,
            .c2box = rc2,
            .node_slice_base = 0,
        };
        n_tasks += 1;
    }

    if (top_nodes == 0) {
        var cnt: u32 = 0;
        const r = bvh2BuildRec(bprims, 0, n_prims, 0, leaf_stop, split_method, root_b, root_c2, nodes, &cnt);
        out_node_cnt.* = cnt;
        return r;
    }

    // LPT-sort descending by primitive count to eliminate tail stragglers
    for (1..n_tasks) |idx| {
        const key = tasks[idx];
        const key_len = key.end - key.start;
        var j: usize = idx;
        while (j > 0 and (tasks[j - 1].end - tasks[j - 1].start) < key_len) : (j -= 1) {
            tasks[j] = tasks[j - 1];
        }
        tasks[j] = key;
    }

    var offset = top_nodes;
    for (0..n_tasks) |idx| {
        tasks[idx].node_slice_base = offset;
        const len = tasks[idx].end - tasks[idx].start;
        offset += 2 * len;
    }
    const pctx = BVH2ParCtx{
        .bprims = bprims,
        .nodes = nodes,
        .tasks = tasks[0..n_tasks],
        .leaf_stop = leaf_stop,
        .split_method = split_method,
    };
    thread.parallelFor(n_tasks, 1, &pctx, bvh2ParWorker);
    out_node_cnt.* = offset;
    return 0;
}

// ---- HLBVH (30-bit Morton + 5-pass 6-bit Radix Sort + LBVH Treelets + Upper SAH) ----

const MortonPrim = struct {
    prim_idx_in_bprims: u32,
    morton_code: u32,
};

fn radixSortMorton(allocator: std.mem.Allocator, items: []MortonPrim) !void {
    const tmp = try allocator.alloc(MortonPrim, items.len);
    defer allocator.free(tmp);

    const bits_per_pass: u5 = 6;
    const n_buckets: usize = 1 << bits_per_pass;
    const bit_mask: u32 = n_buckets - 1;
    const n_passes: usize = 30 / bits_per_pass;

    for (0..n_passes) |pass| {
        const low_bit: u5 = @intCast(pass * bits_per_pass);
        const in_arr = if ((pass & 1) == 0) items else tmp;
        const out_arr = if ((pass & 1) == 0) tmp else items;

        var bucket_count: [n_buckets]usize = @splat(0);
        for (in_arr) |mp| {
            const bucket: usize = (mp.morton_code >> low_bit) & bit_mask;
            bucket_count[bucket] += 1;
        }
        var out_index: [n_buckets]usize = undefined;
        var sum: usize = 0;
        for (0..n_buckets) |bk| {
            out_index[bk] = sum;
            sum += bucket_count[bk];
        }
        for (in_arr) |mp| {
            const bucket: usize = (mp.morton_code >> low_bit) & bit_mask;
            out_arr[out_index[bucket]] = mp;
            out_index[bucket] += 1;
        }
    }
    if ((n_passes & 1) != 0) {
        @memcpy(items, tmp);
    }
}

fn emitLbvhRec(
    bprims: []const BVHBuildPrim,
    morton_codes: []const u32,
    start: u32,
    count: u32,
    bit_index: i32,
    leaf_stop: u32,
    nodes: []BVH2Node,
    next_node: *u32,
) u32 {
    if (bit_index < 0 or count < leaf_stop) {
        const idx = next_node.*;
        next_node.* += 1;
        var box = Bounds3.empty();
        for (start..start + count) |p_i| {
            const bp = &bprims[p_i];
            box = box.unionBox(.{
                .pmin = Vec3.init(bp.pmin[0], bp.pmin[1], bp.pmin[2]),
                .pmax = Vec3.init(bp.pmax[0], bp.pmax[1], bp.pmax[2]),
            });
        }
        nodes[idx] = .{
            .bounds = box,
            .a = start,
            .b = count,
            .is_leaf = true,
        };
        return idx;
    }

    const bit_mask: u32 = @as(u32, 1) << @intCast(bit_index);
    const first_bit = morton_codes[start] & bit_mask;
    if (first_bit == (morton_codes[start + count - 1] & bit_mask)) {
        return emitLbvhRec(bprims, morton_codes, start, count, bit_index - 1, leaf_stop, nodes, next_node);
    }

    // Binary search for split point where bit flips from 0 to 1
    var lo: u32 = 0;
    var hi: u32 = count - 1;
    while (lo + 1 < hi) {
        const mid = lo + ((hi - lo) >> 1);
        if ((morton_codes[start + mid] & bit_mask) == first_bit) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    const split_offset = lo + 1;
    const my_idx = next_node.*;
    next_node.* += 1;
    const left_c = emitLbvhRec(bprims, morton_codes, start, split_offset, bit_index - 1, leaf_stop, nodes, next_node);
    const right_c = emitLbvhRec(bprims, morton_codes, start + split_offset, count - split_offset, bit_index - 1, leaf_stop, nodes, next_node);
    nodes[my_idx] = .{
        .bounds = nodes[left_c].bounds.unionBox(nodes[right_c].bounds),
        .a = left_c,
        .b = right_c,
        .axis = @intCast(@mod(bit_index, 3)),
        .is_leaf = false,
    };
    return my_idx;
}

fn treeletBucket(box: Bounds3, dim: i32, lo: Float, extent: Float) usize {
    const x = box.pmin.comp(dim) * 0.5 + box.pmax.comp(dim) * 0.5;
    return binIndexClamp(bucketCoord(x, lo, extent), 12);
}

fn buildUpperSah(
    treelet_roots: []u32,
    depth: usize,
    start: usize,
    end: usize,
    nodes: []BVH2Node,
    next_node: *u32,
) u32 {
    const n_nodes = end - start;
    if (n_nodes == 1) return treelet_roots[start];

    var bounds = Bounds3.empty();
    var centroid_bounds = Bounds3.empty();
    for (start..end) |idx| {
        const b = nodes[treelet_roots[idx]].bounds;
        bounds = bounds.unionBox(b);
        centroid_bounds = centroid_bounds.unionPt(b.pmin.scale(0.5).add(b.pmax.scale(0.5)));
    }

    const dim: i32 = centroid_bounds.maxDim();
    const c_min = centroid_bounds.pmin.comp(dim);
    const c_max = centroid_bounds.pmax.comp(dim);
    var mid: usize = start + (n_nodes >> 1);

    const extent = c_max - c_min;
    const area = bounds.surfaceArea();
    if (depth < 64 and extent > 0 and m.isfinite(extent) and area > 0 and m.isfinite(area)) {
        const n_buckets: usize = 12;
        var bk_bounds: [n_buckets]Bounds3 = @splat(Bounds3.empty());
        var bk_count: [n_buckets]u32 = @splat(0);
        for (start..end) |idx| {
            const b = nodes[treelet_roots[idx]].bounds;
            const bi = treeletBucket(b, dim, c_min, extent);
            bk_bounds[bi] = bk_bounds[bi].unionBox(b);
            bk_count[bi] += 1;
        }

        var cost: [n_buckets - 1]Float = undefined;
        var cur_b = Bounds3.empty();
        var cur_c: u32 = 0;
        for (0..n_buckets - 1) |k| {
            cur_b = cur_b.unionBox(bk_bounds[k]);
            cur_c += bk_count[k];
            cost[k] = @as(Float, @floatFromInt(cur_c)) * cur_b.surfaceArea();
        }
        cur_b = Bounds3.empty();
        cur_c = 0;
        var kr: usize = n_buckets - 1;
        while (kr >= 1) : (kr -= 1) {
            cur_b = cur_b.unionBox(bk_bounds[kr]);
            cur_c += bk_count[kr];
            cost[kr - 1] += @as(Float, @floatFromInt(cur_c)) * cur_b.surfaceArea();
        }
        var best_cost: Float = types.inf;
        var best_split: ?usize = null;
        for (cost, 0..) |partial, k| {
            const value = 0.125 + partial / area;
            if (value < best_cost) {
                best_split = k;
                best_cost = value;
            }
        }
        if (best_split) |split| {
            var lo = start;
            var hi = end;
            while (lo < hi) {
                while (lo < hi and treeletBucket(nodes[treelet_roots[lo]].bounds, dim, c_min, extent) <= split) lo += 1;
                while (lo < hi and treeletBucket(nodes[treelet_roots[hi - 1]].bounds, dim, c_min, extent) > split) hi -= 1;
                if (lo == hi) break;
                hi -= 1;
                std.mem.swap(u32, &treelet_roots[lo], &treelet_roots[hi]);
                lo += 1;
            }
            if (lo > start and lo < end) mid = lo;
        }
    }

    const my_idx = next_node.*;
    next_node.* += 1;
    const left_c = buildUpperSah(treelet_roots, depth + 1, start, mid, nodes, next_node);
    const right_c = buildUpperSah(treelet_roots, depth + 1, mid, end, nodes, next_node);
    nodes[my_idx] = .{
        .bounds = bounds,
        .a = left_c,
        .b = right_c,
        .axis = @intCast(dim),
        .is_leaf = false,
    };
    return my_idx;
}

fn mortonAxis(x: Float, lo: Float, hi: Float) u32 {
    if (!(hi > lo)) return 0;
    const offset = if (m.isfinite(hi - lo))
        (x - lo) / (hi - lo)
    else
        (x * 0.5 - lo * 0.5) / (hi * 0.5 - lo * 0.5);
    return @intCast(binIndexClamp(offset * 1024.0, 1024));
}

fn buildBvh2Hlbvh(
    allocator: std.mem.Allocator,
    bprims: []BVHBuildPrim,
    n_prims: u32,
    leaf_stop: u32,
    nodes: []BVH2Node,
    out_node_cnt: *u32,
) !u32 {
    const np: usize = @intCast(n_prims);
    var c_bounds = Bounds3.empty();
    for (bprims[0..np]) |*bp| {
        c_bounds = c_bounds.unionPt(Vec3.init(primCenter(bp, 0), primCenter(bp, 1), primCenter(bp, 2)));
    }

    const morton_prims = try allocator.alloc(MortonPrim, np);
    defer allocator.free(morton_prims);
    for (bprims[0..np], 0..) |*bp, idx| {
        const mx = mortonAxis(primCenter(bp, 0), c_bounds.pmin.x, c_bounds.pmax.x);
        const my = mortonAxis(primCenter(bp, 1), c_bounds.pmin.y, c_bounds.pmax.y);
        const mz = mortonAxis(primCenter(bp, 2), c_bounds.pmin.z, c_bounds.pmax.z);
        morton_prims[idx] = .{
            .prim_idx_in_bprims = @intCast(idx),
            .morton_code = vm.encodeMorton3(mx, my, mz),
        };
    }
    try radixSortMorton(allocator, morton_prims);

    // Apply the stable permutation in place. Only the codes are needed by
    // the treelet workers once the bounds are in Morton order.
    const codes = try allocator.alloc(u32, np);
    defer allocator.free(codes);
    for (morton_prims, 0..) |mp, idx| {
        codes[idx] = mp.morton_code;
        if (mp.prim_idx_in_bprims == idx) continue;
        const tmp = bprims[idx];
        var j = idx;
        while (morton_prims[j].prim_idx_in_bprims != idx) {
            const from = morton_prims[j].prim_idx_in_bprims;
            bprims[j] = bprims[from];
            morton_prims[j].prim_idx_in_bprims = @intCast(j);
            j = from;
        }
        bprims[j] = tmp;
        morton_prims[j].prim_idx_in_bprims = @intCast(j);
    }

    // Find treelets sharing top 12 Morton bits
    const Treelet = struct {
        start: u32,
        count: u32,
        node_base: u32,
        root: u32 = 0,
    };
    var treelets: std.ArrayList(Treelet) = .empty;
    defer treelets.deinit(allocator);

    const top_mask: u32 = 0b00111111111111000000000000000000;
    var node_cursor: u32 = 0;
    var t_start: usize = 0;
    var t_end: usize = 1;
    while (t_end <= np) : (t_end += 1) {
        if (t_end == np or (codes[t_start] & top_mask) != (codes[t_end] & top_mask)) {
            const cnt: u32 = @intCast(t_end - t_start);
            try treelets.append(allocator, .{
                .start = @intCast(t_start),
                .count = cnt,
                .node_base = node_cursor,
            });
            node_cursor += 2 * cnt - 1;
            t_start = t_end;
        }
    }

    const TreeletCtx = struct {
        bprims: []const BVHBuildPrim,
        codes: []const u32,
        nodes: []BVH2Node,
        treelets: []Treelet,
        leaf_stop: u32,
    };
    const tctx = TreeletCtx{
        .bprims = bprims,
        .codes = codes,
        .nodes = nodes,
        .treelets = treelets.items,
        .leaf_stop = leaf_stop,
    };
    thread.parallelFor(treelets.items.len, 1, &tctx, struct {
        fn work(c: *const TreeletCtx, s0: usize, s1: usize) void {
            for (s0..s1) |ti| {
                var local_next = c.treelets[ti].node_base;
                c.treelets[ti].root = emitLbvhRec(
                    c.bprims,
                    c.codes,
                    c.treelets[ti].start,
                    c.treelets[ti].count,
                    29 - 12,
                    c.leaf_stop,
                    c.nodes,
                    &local_next,
                );
            }
        }
    }.work);

    const roots = try allocator.alloc(u32, treelets.items.len);
    defer allocator.free(roots);
    for (treelets.items, 0..) |tr, idx| roots[idx] = tr.root;

    const root_idx = buildUpperSah(roots, 0, 0, roots.len, nodes, &node_cursor);
    out_node_cnt.* = node_cursor;
    return root_idx;
}

// ============================================================================
// 7. BVH2 Classification & Collapse to 128-Byte CWBVH8
// ============================================================================

fn classifyBvh2Combine(nodes: []BVH2Node, idx: u32) void {
    const n = &nodes[idx];
    const c0 = &nodes[n.c0()];
    const c1 = &nodes[n.c1()];
    const tp = c0.subtree_prims + c1.subtree_prims;
    n.subtree_prims = tp;

    const k0 = c0.kind;
    const k1 = c1.kind;
    var kind: NodeKind = .generic;
    if (k0 == k1) {
        kind = k0;
    } else if ((k0 == .tri_opaque and k1 == .tri_alpha) or
        (k0 == .tri_alpha and k1 == .tri_opaque))
    {
        kind = .tri_alpha;
    }
    n.kind = kind;
    n.collapse = false;

    if (kind == .tri_opaque and tp <= 8) {
        const sa_p = n.bounds.surfaceArea();
        const sa_c = c0.bounds.surfaceArea() + c1.bounds.surfaceArea();
        if (tp <= 6 or sa_p == 0.0 or sa_c >= 0.45 * sa_p) n.collapse = true;
    } else if (kind == .tri_alpha and tp <= 8) {
        const sa_p = n.bounds.surfaceArea();
        const sa_c = c0.bounds.surfaceArea() + c1.bounds.surfaceArea();
        if (tp <= 4 or sa_p == 0.0 or sa_c >= 0.55 * sa_p) n.collapse = true;
    }
}

fn classifyBvh2(
    nodes: []BVH2Node,
    idx: u32,
    prim_order: []const u32,
    prim_refs: []const PrimRef,
    groups: []const ShapeGroup,
) void {
    const n = &nodes[idx];
    if (n.is_leaf) {
        n.subtree_prims = n.primCount();
        n.collapse = true;
        var has_tri = false;
        var has_alpha = false;
        var has_curve = false;
        var has_blp = false;
        var has_inst = false;
        var has_other = false;
        const first = n.firstPrim();
        const count = n.primCount();
        for (0..count) |k| {
            const g = &groups[prim_refs[prim_order[first + k]].group_id];
            switch (g.shape_kind) {
                .triangle => {
                    if (g.alpha_tex_id >= 0) has_alpha = true else has_tri = true;
                },
                .curve => has_curve = true,
                .blp => has_blp = true,
                .instance => has_inst = true,
                else => has_other = true,
            }
        }
        if (!has_other and !has_curve and !has_blp and !has_inst) {
            n.kind = if (has_alpha) .tri_alpha else if (has_tri) .tri_opaque else .generic;
        } else if (has_curve and !has_other and !has_tri and !has_alpha and !has_blp and !has_inst) {
            n.kind = .curve;
        } else if (has_blp and !has_other and !has_tri and !has_alpha and !has_curve and !has_inst) {
            n.kind = .blp;
        } else if (has_inst and !has_other and !has_tri and !has_alpha and !has_curve and !has_blp) {
            n.kind = .instance;
        } else {
            n.kind = .generic;
        }
        return;
    }
    classifyBvh2(nodes, n.c0(), prim_order, prim_refs, groups);
    classifyBvh2(nodes, n.c1(), prim_order, prim_refs, groups);
    classifyBvh2Combine(nodes, idx);
}

const ClassifyParCtx = struct {
    nodes: []BVH2Node,
    prim_order: []const u32,
    prim_refs: []const PrimRef,
    groups: []const ShapeGroup,
    front: []const u32,
};

fn classifyBvh2Worker(ctx: *const ClassifyParCtx, s0: usize, s1: usize) void {
    for (s0..s1) |idx| {
        classifyBvh2(ctx.nodes, ctx.front[idx], ctx.prim_order, ctx.prim_refs, ctx.groups);
    }
}

fn classifyBvh2Parallel(
    nodes: []BVH2Node,
    root_idx: u32,
    n_prims: u32,
    prim_order: []const u32,
    prim_refs: []const PrimRef,
    groups: []const ShapeGroup,
) void {
    const nthreads = thread.getNumThreads();
    if (nthreads <= 1 or n_prims < bvh2_par_thresh or nodes[root_idx].is_leaf) {
        classifyBvh2(nodes, root_idx, prim_order, prim_refs, groups);
        return;
    }

    const target = @min(bvh2_max_tasks, nthreads * 8);
    var front: [bvh2_max_tasks]u32 = undefined;
    var top_order: [bvh2_max_tasks]u32 = undefined;
    var n_front: usize = 1;
    var n_top: usize = 0;
    front[0] = root_idx;

    while (n_front < target) {
        var best: ?usize = null;
        var best_sa: Float = -1.0;
        for (0..n_front) |idx| {
            const nd = &nodes[front[idx]];
            if (!nd.is_leaf) {
                const sa = nd.bounds.surfaceArea();
                if (sa > best_sa) {
                    best_sa = sa;
                    best = idx;
                }
            }
        }
        const b_idx = best orelse break;
        const p = front[b_idx];
        top_order[n_top] = p;
        n_top += 1;
        front[b_idx] = nodes[p].c0();
        front[n_front] = nodes[p].c1();
        n_front += 1;
    }

    const cctx = ClassifyParCtx{
        .nodes = nodes,
        .prim_order = prim_order,
        .prim_refs = prim_refs,
        .groups = groups,
        .front = front[0..n_front],
    };
    thread.parallelFor(n_front, 1, &cctx, classifyBvh2Worker);
    var k: usize = n_top;
    while (k > 0) {
        k -= 1;
        classifyBvh2Combine(nodes, top_order[k]);
    }
}

inline fn bvh2IsCwLeaf(n: *const BVH2Node) bool {
    return n.is_leaf or n.collapse;
}

// A direction and its opposite visit the binary subtrees in reverse
// order. Four sets of 3-bit child ranks fit in the existing node.
const VisitRanks = [4][3]u8;
const zero_ranks: VisitRanks = @splat(@splat(0));

fn splitChildRank(ranks: *[4][8]u8, slot: usize, count: usize, axis: u2) void {
    for (0..4) |o| {
        const rank = ranks[o][slot];
        const flip: u8 = @intCast((o >> axis) & 1);
        for (0..count) |i| {
            if (ranks[o][i] > rank) ranks[o][i] += 1;
        }
        ranks[o][slot] = rank + flip;
        ranks[o][count] = rank + (1 - flip);
    }
}

fn expandCwChildren(nodes: []const BVH2Node, idx: u32, out_ch: *[8]u32, visit: ?*VisitRanks) usize {
    var ranks: [4][8]u8 = @splat(@splat(0));
    if (visit != null) splitChildRank(&ranks, 0, 1, nodes[idx].axis);
    const n = &nodes[idx];
    out_ch[0] = n.c0();
    out_ch[1] = n.c1();
    var nch: usize = 2;
    while (nch < 8) {
        var best_slot: ?usize = null;
        var best_sa: Float = -1.0;
        for (0..nch) |slot| {
            const c = &nodes[out_ch[slot]];
            if (!bvh2IsCwLeaf(c)) {
                const sa = c.bounds.surfaceArea();
                if (sa > best_sa) {
                    best_sa = sa;
                    best_slot = slot;
                }
            }
        }
        const bs = best_slot orelse break;
        const exp = &nodes[out_ch[bs]];
        if (visit != null) splitChildRank(&ranks, bs, nch, exp.axis);
        out_ch[bs] = exp.c0();
        out_ch[nch] = exp.c1();
        nch += 1;
    }
    if (visit) |dst| {
        for (0..4) |o| {
            var packed_ranks: u32 = 0;
            for (0..nch) |i| packed_ranks |= @as(u32, ranks[o][i]) << @intCast(3 * i);
            for (0..3) |i| dst[o][i] = @truncate(packed_ranks >> @intCast(8 * i));
        }
    }
    return nch;
}

const CWCounts = struct {
    n_nodes: u32 = 0,
    n_tri8_blocks: u32 = 0,
    n_alpha_blocks: u32 = 0,
    n_hot_curves: u32 = 0,
    n_curve_ribbons: u32 = 0,
    n_hot_blps: u32 = 0,
    n_hot_instances: u32 = 0,
    n_anim_xforms: u32 = 0,
    n_multi_leaves: u32 = 0,
    n_generic_prims: u32 = 0,

    inline fn add(self: *CWCounts, other: CWCounts) void {
        self.n_nodes += other.n_nodes;
        self.n_tri8_blocks += other.n_tri8_blocks;
        self.n_alpha_blocks += other.n_alpha_blocks;
        self.n_hot_curves += other.n_hot_curves;
        self.n_curve_ribbons += other.n_curve_ribbons;
        self.n_hot_blps += other.n_hot_blps;
        self.n_hot_instances += other.n_hot_instances;
        self.n_anim_xforms += other.n_anim_xforms;
        self.n_multi_leaves += other.n_multi_leaves;
        self.n_generic_prims += other.n_generic_prims;
    }
};

fn collectSubtreePrims(nodes: []const BVH2Node, idx: u32, prim_order: []const u32, out: []u32, cnt: *u32) void {
    const n = &nodes[idx];
    if (n.is_leaf) {
        const first = n.firstPrim();
        const pc = n.primCount();
        for (0..pc) |k| {
            out[cnt.*] = prim_order[first + k];
            cnt.* += 1;
        }
        return;
    }
    collectSubtreePrims(nodes, n.c0(), prim_order, out, cnt);
    collectSubtreePrims(nodes, n.c1(), prim_order, out, cnt);
}

fn countCwLeaf(
    allocator: std.mem.Allocator,
    nodes: []const BVH2Node,
    idx: u32,
    prim_order: []const u32,
    builder: *const BVHBuilder,
    c: *CWCounts,
) !void {
    const n = &nodes[idx];
    const np = n.subtree_prims;
    switch (n.kind) {
        .tri_opaque => {
            const nb = (np + 7) / 8;
            c.n_tri8_blocks += nb;
            if (nb > 1) c.n_multi_leaves += 1;
        },
        .tri_alpha => {
            const nb = (np + 7) / 8;
            c.n_alpha_blocks += nb;
            if (nb > 1) c.n_multi_leaves += 1;
        },
        .curve => {
            c.n_hot_curves += np;
            if (np > 255) c.n_multi_leaves += 1;
            if (builder.has_ribbon_curves) {
                var stack_buf: [32]u32 = undefined;
                const heap_buf: ?[]u32 = if (np > stack_buf.len) try allocator.alloc(u32, np) else null;
                defer if (heap_buf) |hb| allocator.free(hb);
                const buf: []u32 = heap_buf orelse stack_buf[0..np];
                var cnt: u32 = 0;
                collectSubtreePrims(nodes, idx, prim_order, buf, &cnt);
                for (0..cnt) |k| {
                    const cid = builder.prim_refs.items[buf[k]].prim_id >> 6;
                    if (builder.curves.items[cid].type == .ribbon) c.n_curve_ribbons += 1;
                }
            }
        },
        .blp => {
            c.n_hot_blps += np;
            if (np > 255) c.n_multi_leaves += 1;
        },
        .instance => {
            c.n_hot_instances += np;
            if (np > 255) c.n_multi_leaves += 1;
            var stack_buf: [32]u32 = undefined;
            const heap_buf: ?[]u32 = if (np > stack_buf.len) try allocator.alloc(u32, np) else null;
            defer if (heap_buf) |hb| allocator.free(hb);
            const buf: []u32 = heap_buf orelse stack_buf[0..np];
            var cnt: u32 = 0;
            collectSubtreePrims(nodes, idx, prim_order, buf, &cnt);
            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[buf[k]];
                const g = builder.groups.items[ref.group_id];
                if (builder.instances.items[g.shape_id].is_animated) c.n_anim_xforms += 1;
            }
        },
        .generic => {
            c.n_multi_leaves += 1;
            c.n_generic_prims += np;
            var stack_buf: [32]u32 = undefined;
            const heap_buf: ?[]u32 = if (np > stack_buf.len) try allocator.alloc(u32, np) else null;
            defer if (heap_buf) |hb| allocator.free(hb);
            const buf: []u32 = heap_buf orelse stack_buf[0..np];
            var cnt: u32 = 0;
            collectSubtreePrims(nodes, idx, prim_order, buf, &cnt);
            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[buf[k]];
                const g = builder.groups.items[ref.group_id];
                if (g.shape_kind == .instance) {
                    c.n_hot_instances += 1;
                    if (builder.instances.items[g.shape_id].is_animated) c.n_anim_xforms += 1;
                } else if (g.shape_kind == .curve) {
                    c.n_hot_curves += 1;
                    if (builder.has_ribbon_curves and builder.curves.items[ref.prim_id >> 6].type == .ribbon) {
                        c.n_curve_ribbons += 1;
                    }
                }
            }
        },
    }
}

fn countCwSubtree(
    allocator: std.mem.Allocator,
    nodes: []const BVH2Node,
    idx: u32,
    prim_order: []const u32,
    builder: *const BVHBuilder,
    c: *CWCounts,
) !void {
    c.n_nodes += 1;
    var ch: [8]u32 = undefined;
    const nch = expandCwChildren(nodes, idx, &ch, null);
    for (0..nch) |slot| {
        if (bvh2IsCwLeaf(&nodes[ch[slot]])) {
            try countCwLeaf(allocator, nodes, ch[slot], prim_order, builder, c);
        } else {
            try countCwSubtree(allocator, nodes, ch[slot], prim_order, builder, c);
        }
    }
}

/// Conservative outward-rounded Ylitie power-of-2 quantization into 128B CWBVH8Node (FP32)
/// or exact unquantized FP64 child AABBs (FP64).
fn packCwbvh8Node(
    dst: *CWBVH8Node,
    out_slot: usize,
    child_bounds: *const [8]Bounds3,
    child_idx: *const [8]u32,
    child_kind: *const [8]LeafKind,
    child_meta: *const [8]u8,
    imask: u8,
    visit: VisitRanks,
) void {
    dst.* = .{};
    if (types.float_as_double) {
        var valid: u8 = 0;
        for (0..out_slot) |slot| {
            dst.bmin_x[slot] = child_bounds[slot].pmin.x;
            dst.bmax_x[slot] = child_bounds[slot].pmax.x;
            dst.bmin_y[slot] = child_bounds[slot].pmin.y;
            dst.bmax_y[slot] = child_bounds[slot].pmax.y;
            dst.bmin_z[slot] = child_bounds[slot].pmin.z;
            dst.bmax_z[slot] = child_bounds[slot].pmax.z;
            dst.leaf_idx[slot] = child_idx[slot];
            dst.leaf_kind[slot] = child_kind[slot];
            dst.meta[slot] = child_meta[slot];
            valid |= @as(u8, 1) << @intCast(slot);
        }
        for (out_slot..8) |slot| {
            dst.bmin_x[slot] = types.inf;
            dst.bmax_x[slot] = -types.inf;
            dst.bmin_y[slot] = types.inf;
            dst.bmax_y[slot] = -types.inf;
            dst.bmin_z[slot] = types.inf;
            dst.bmax_z[slot] = -types.inf;
        }
        dst.valid_mask = valid;
        dst.imask = imask;
        dst.visit = visit;
    } else {
        if (out_slot == 0) return;

        var parent = child_bounds[0];
        for (1..out_slot) |slot| {
            parent = parent.unionBox(child_bounds[slot]);
        }

        const pmin_arr = [3]f32{ parent.pmin.x, parent.pmin.y, parent.pmin.z };
        const pmax_arr = [3]f32{ parent.pmax.x, parent.pmax.y, parent.pmax.z };
        const qmin_ptrs = [3]*[8]u8{ &dst.qmin_x, &dst.qmin_y, &dst.qmin_z };
        const qmax_ptrs = [3]*[8]u8{ &dst.qmax_x, &dst.qmax_y, &dst.qmax_z };

        for (0..3) |axis| {
            const orig: f32 = pmin_arr[axis];
            const hi: f32 = pmax_arr[axis];
            const ext: f64 = @as(f64, hi) - @as(f64, orig);
            dst.p[axis] = orig;
            if (!(ext > 0.0) or !m.isfinite(ext)) {
                dst.e[axis] = 0; // decodes to scale = 0.0f
                for (0..out_slot) |slot| {
                    qmin_ptrs[axis][slot] = 0;
                    qmax_ptrs[axis][slot] = 0;
                }
            } else {
                var s_min: f32 = @floatCast(ext / 255.0);
                if (!(s_min > 0.0)) s_min = std.math.floatMin(f32);
                const bits = types.f32ToU32(s_min);
                var exp_b: i32 = @intCast((bits >> 23) & 0xFF);
                if ((bits & 0x007F_FFFF) != 0) exp_b += 1;
                exp_b = std.math.clamp(exp_b, 1, 254);
                var scale = decodeCwbvhScale(@intCast(exp_b));
                while (exp_b < 254 and (orig + 255.0 * scale < hi or m.fmaf(255.0, scale, orig) < hi)) {
                    exp_b += 1;
                    scale = decodeCwbvhScale(@intCast(exp_b));
                }
                dst.e[axis] = @intCast(exp_b);
                const inv_s: f64 = 1.0 / @as(f64, scale);
                for (0..out_slot) |slot| {
                    const cmin: f32 = child_bounds[slot].pmin.comp(@intCast(axis));
                    const cmax: f32 = child_bounds[slot].pmax.comp(@intCast(axis));
                    const fl_lo = m.floor((@as(f64, cmin) - @as(f64, orig)) * inv_s);
                    var qlo: i32 = if (fl_lo <= 0.0 or m.isnan(fl_lo))
                        0
                    else if (fl_lo >= 255.0)
                        255
                    else
                        @intFromFloat(fl_lo);
                    while (qlo > 0) {
                        const qf: f32 = @floatFromInt(qlo);
                        if (orig + qf * scale > cmin or m.fmaf(qf, scale, orig) > cmin) {
                            qlo -= 1;
                        } else break;
                    }
                    const cl_hi = m.ceil((@as(f64, cmax) - @as(f64, orig)) * inv_s);
                    var qhi: i32 = if (cl_hi <= 0.0 or m.isnan(cl_hi))
                        0
                    else if (cl_hi >= 255.0)
                        255
                    else
                        @intFromFloat(cl_hi);
                    while (qhi < 255) {
                        const qf: f32 = @floatFromInt(qhi);
                        if (orig + qf * scale < cmax or m.fmaf(qf, scale, orig) < cmax) {
                            qhi += 1;
                        } else break;
                    }
                    qmin_ptrs[axis][slot] = @intCast(qlo);
                    qmax_ptrs[axis][slot] = @intCast(qhi);
                }
            }
            for (out_slot..8) |slot| {
                qmin_ptrs[axis][slot] = 255;
                qmax_ptrs[axis][slot] = 0;
            }
        }

        dst.imask = imask;
        dst.visit = visit;
        for (0..out_slot) |slot| {
            dst.leaf_idx[slot] = child_idx[slot];
            dst.leaf_kind[slot] = child_kind[slot];
            dst.meta[slot] = child_meta[slot];
        }
        for (out_slot..8) |slot| {
            dst.leaf_idx[slot] = 0;
            dst.leaf_kind[slot] = .empty;
            dst.meta[slot] = 0;
        }
        dst.valid_mask = @truncate((@as(u16, 1) << @intCast(out_slot)) - 1);
    }
}

fn fillHotInstance(
    dst: *HotInstance,
    src: *const BVHInstance,
    anim_xforms: []AnimatedTransform,
    anim_cursor: *u32,
) void {
    dst.* = .{ .blas = src.blas };
    if (src.is_animated) {
        const ai = anim_cursor.*;
        anim_cursor.* += 1;
        anim_xforms[ai] = src.anim_render_from_obj;
        dst.flags = hot_instance_flag_animated;
        dst.anim_idx = ai;
        dst.render_from_obj = src.anim_render_from_obj.start_xf;
    } else {
        for (0..3) |r| {
            for (0..4) |c| {
                dst.obj_from_render[r][c] = src.render_from_obj.m_inv.m[r][c];
            }
        }
        dst.flags = if (transformIsIdentity(&src.render_from_obj)) hot_instance_flag_identity else 0;
        dst.anim_idx = invalid_index;
        dst.render_from_obj = src.render_from_obj;
    }
    dst.material_override = src.material_override;
    dst.area_light_override = src.area_light_override;
    dst.medium_inside = src.medium_inside;
    dst.medium_outside = src.medium_outside;
    dst.has_medium_override = src.has_medium_override;
}

const EmitLeafOut = struct {
    idx: u32 = 0,
    kind: LeafKind = .empty,
    meta: u8 = 0,
};

// Prefix code for up to eight leaves: 0 for one lane, 0111 for two,
// a 3-bit count after 1111 for larger leaves, or 1 + a 2-bit split axis.
// A full eight-lane binary tree uses at most 29 bits, low bits first.
const packet_degenerate: u32 = 1 << 31;
const PacketTree = struct { code: u32, used: u5 };

fn packetTree(nodes: []const BVH2Node, idx: u32) PacketTree {
    const n = &nodes[idx];
    if (n.is_leaf) {
        const k = n.primCount();
        return switch (k) {
            1 => .{ .code = 0, .used = 1 },
            2 => .{ .code = 7, .used = 4 },
            else => .{ .code = 15 | ((k - 3) << 4), .used = 7 },
        };
    }
    const l = packetTree(nodes, n.c0());
    const r = packetTree(nodes, n.c1());
    return .{
        .code = 1 | (@as(u32, n.axis) << 1) | (l.code << 3) | (r.code << (3 + l.used)),
        .used = 3 + l.used + r.used,
    };
}

fn emitCwLeaf(
    allocator: std.mem.Allocator,
    nodes: []const BVH2Node,
    idx: u32,
    prim_order: []const u32,
    builder: *const BVHBuilder,
    bvh: *BVH,
    cur: *CWCounts,
) !EmitLeafOut {
    const n = &nodes[idx];
    const np = n.subtree_prims;
    var stack_buf: [32]u32 = undefined;
    const heap_buf: ?[]u32 = if (np > stack_buf.len) try allocator.alloc(u32, np) else null;
    defer if (heap_buf) |hb| allocator.free(hb);
    const pbuf: []u32 = heap_buf orelse stack_buf[0..np];
    var cnt: u32 = 0;
    collectSubtreePrims(nodes, idx, prim_order, pbuf, &cnt);

    switch (n.kind) {
        .tri_opaque => {
            const first_blk = cur.n_tri8_blocks;
            var cur_blk = first_blk;
            var lane: usize = 0;

            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[pbuf[k]];
                const g = builder.groups.items[ref.group_id];
                const mesh = builder.trimeshes.items[g.shape_id];
                const base: usize = @as(usize, ref.prim_id) * 3;
                const p0 = mesh.p[@intCast(mesh.indices[base + 0])];
                const p1 = mesh.p[@intCast(mesh.indices[base + 1])];
                const p2 = mesh.p[@intCast(mesh.indices[base + 2])];
                if (lane == 0) bvh.tri8_order[cur_blk] = if (cnt <= 8) packetTree(nodes, idx).code else 0;
                if (Vec3.directionCross(p2.sub(p0), p1.sub(p0)).lenSq() == 0.0)
                    bvh.tri8_order[cur_blk] |= packet_degenerate;

                const blk = &bvh.tri8_verts[cur_blk];
                blk.p0[0][lane] = p0.x;
                blk.p0[1][lane] = p0.y;
                blk.p0[2][lane] = p0.z;
                blk.p1[0][lane] = p1.x;
                blk.p1[1][lane] = p1.y;
                blk.p1[2][lane] = p1.z;
                blk.p2[0][lane] = p2.x;
                blk.p2[1][lane] = p2.y;
                blk.p2[2][lane] = p2.z;
                bvh.tri8_meta[cur_blk].group_id[lane] = ref.group_id;
                bvh.tri8_meta[cur_blk].local_tri[lane] = ref.prim_id;
                lane += 1;
                if (lane == 8) {
                    cur_blk += 1;
                    lane = 0;
                }
            }
            var last_cnt: u8 = 8;
            if (lane > 0) {
                const blk = &bvh.tri8_verts[cur_blk];
                for (lane..8) |pad_l| {
                    blk.p0[0][pad_l] = 0.0;
                    blk.p0[1][pad_l] = 0.0;
                    blk.p0[2][pad_l] = 0.0;
                    blk.p1[0][pad_l] = 0.0;
                    blk.p1[1][pad_l] = 0.0;
                    blk.p1[2][pad_l] = 0.0;
                    blk.p2[0][pad_l] = 0.0;
                    blk.p2[1][pad_l] = 0.0;
                    blk.p2[2][pad_l] = 0.0;
                    bvh.tri8_meta[cur_blk].group_id[pad_l] = 0;
                    bvh.tri8_meta[cur_blk].local_tri[pad_l] = 0;
                }
                last_cnt = @intCast(lane);
                cur_blk += 1;
            }
            const n_blks = cur_blk - first_blk;
            cur.n_tri8_blocks = cur_blk;
            if (n_blks == 1) {
                return .{ .idx = first_blk, .kind = .tri8, .meta = last_cnt };
            }
            const ml_idx = cur.n_multi_leaves;
            cur.n_multi_leaves += 1;
            bvh.multi_leaves[ml_idx] = .{ .first = first_blk, .count = n_blks, .last_block_count = last_cnt, .bounds = n.bounds };
            return .{ .idx = ml_idx, .kind = .tri8_multi, .meta = 0 };
        },
        .tri_alpha => {
            const first_blk = cur.n_alpha_blocks;
            var cur_blk = first_blk;
            var lane: usize = 0;

            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[pbuf[k]];
                const g = builder.groups.items[ref.group_id];
                const mesh = builder.trimeshes.items[g.shape_id];
                const base: usize = @as(usize, ref.prim_id) * 3;
                const v0: usize = @intCast(mesh.indices[base + 0]);
                const v1: usize = @intCast(mesh.indices[base + 1]);
                const v2: usize = @intCast(mesh.indices[base + 2]);
                const p0 = mesh.p[v0];
                const p1 = mesh.p[v1];
                const p2 = mesh.p[v2];
                if (lane == 0) bvh.alpha_order[cur_blk] = if (cnt <= 8) packetTree(nodes, idx).code else 0;
                if (Vec3.directionCross(p2.sub(p0), p1.sub(p0)).lenSq() == 0.0)
                    bvh.alpha_order[cur_blk] |= packet_degenerate;

                const blk = &bvh.alpha_verts[cur_blk];
                blk.p0[0][lane] = p0.x;
                blk.p0[1][lane] = p0.y;
                blk.p0[2][lane] = p0.z;
                blk.p1[0][lane] = p1.x;
                blk.p1[1][lane] = p1.y;
                blk.p1[2][lane] = p1.z;
                blk.p2[0][lane] = p2.x;
                blk.p2[1][lane] = p2.y;
                blk.p2[2][lane] = p2.z;

                const am = &bvh.alpha_meta[cur_blk];
                if (mesh.uv) |uvs| {
                    am.uv0[lane] = uvs[v0];
                    am.uv1[lane] = uvs[v1];
                    am.uv2[lane] = uvs[v2];
                } else {
                    am.uv0[lane] = Vec2.init(0.0, 0.0);
                    am.uv1[lane] = Vec2.init(1.0, 0.0);
                    am.uv2[lane] = Vec2.init(1.0, 1.0);
                }
                am.alpha_tex_id[lane] = g.alpha_tex_id;
                am.face_index[lane] = if (mesh.face_indices) |fi| fi[ref.prim_id] else 0;
                am.group_id[lane] = ref.group_id;
                am.local_tri[lane] = ref.prim_id;

                lane += 1;
                if (lane == 8) {
                    cur_blk += 1;
                    lane = 0;
                }
            }
            var last_cnt: u8 = 8;
            if (lane > 0) {
                const blk = &bvh.alpha_verts[cur_blk];
                const am = &bvh.alpha_meta[cur_blk];
                for (lane..8) |pad_l| {
                    blk.p0[0][pad_l] = 0.0;
                    blk.p0[1][pad_l] = 0.0;
                    blk.p0[2][pad_l] = 0.0;
                    blk.p1[0][pad_l] = 0.0;
                    blk.p1[1][pad_l] = 0.0;
                    blk.p1[2][pad_l] = 0.0;
                    blk.p2[0][pad_l] = 0.0;
                    blk.p2[1][pad_l] = 0.0;
                    blk.p2[2][pad_l] = 0.0;
                    am.uv0[pad_l] = .{};
                    am.uv1[pad_l] = .{};
                    am.uv2[pad_l] = .{};
                    am.alpha_tex_id[pad_l] = -1;
                    am.face_index[pad_l] = 0;
                    am.group_id[pad_l] = 0;
                    am.local_tri[pad_l] = 0;
                }
                last_cnt = @intCast(lane);
                cur_blk += 1;
            }
            const n_blks = cur_blk - first_blk;
            cur.n_alpha_blocks = cur_blk;
            if (n_blks == 1) {
                return .{ .idx = first_blk, .kind = .alpha8, .meta = last_cnt };
            }
            const ml_idx = cur.n_multi_leaves;
            cur.n_multi_leaves += 1;
            bvh.multi_leaves[ml_idx] = .{ .first = first_blk, .count = n_blks, .last_block_count = last_cnt, .bounds = n.bounds };
            return .{ .idx = ml_idx, .kind = .alpha8_multi, .meta = 0 };
        },
        .curve => {
            const first = cur.n_hot_curves;
            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[pbuf[k]];
                const g = builder.groups.items[ref.group_id];
                const seg = builder.curves.items[ref.prim_id >> 6].extractSubseg(ref.prim_id & 63);
                const hc_slot = cur.n_hot_curves;
                cur.n_hot_curves += 1;
                var rib_ptr: ?*CurveRibbonData = null;
                if (seg.type == .ribbon) {
                    const rib_idx = cur.n_curve_ribbons;
                    cur.n_curve_ribbons += 1;
                    rib_ptr = &bvh.curve_ribbons[rib_idx];
                    bvh.hot_curve_ribbon_idx[hc_slot] = rib_idx;
                } else if (bvh.hot_curve_ribbon_idx.len > 0) {
                    bvh.hot_curve_ribbon_idx[hc_slot] = invalid_index;
                }
                seg.packHot(ref.group_id, g.alpha_tex_id >= 0, &bvh.hot_curves[hc_slot], rib_ptr);
            }
            if (cnt <= 255) {
                return .{ .idx = first, .kind = .curve, .meta = @intCast(cnt) };
            }
            const ml_idx = cur.n_multi_leaves;
            cur.n_multi_leaves += 1;
            bvh.multi_leaves[ml_idx] = .{ .first = first, .count = cnt, .last_block_count = 0 };
            return .{ .idx = ml_idx, .kind = .curve_multi, .meta = 0 };
        },
        .blp => {
            const first = cur.n_hot_blps;
            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[pbuf[k]];
                const g = builder.groups.items[ref.group_id];
                const mesh = builder.blpmeshes.items[g.shape_id];
                const base: usize = @as(usize, ref.prim_id) * 4;
                bvh.hot_blps[cur.n_hot_blps] = .{
                    .p00 = mesh.p[@intCast(mesh.indices[base + 0])],
                    .p10 = mesh.p[@intCast(mesh.indices[base + 1])],
                    .p01 = mesh.p[@intCast(mesh.indices[base + 2])],
                    .p11 = mesh.p[@intCast(mesh.indices[base + 3])],
                    .group_id = ref.group_id,
                    .alpha_tex_id = g.alpha_tex_id,
                    .face_index = if (mesh.face_indices) |fi| fi[ref.prim_id] else 0,
                    .local_patch = ref.prim_id,
                };
                cur.n_hot_blps += 1;
            }
            if (cnt <= 255) {
                return .{ .idx = first, .kind = .blp, .meta = @intCast(cnt) };
            }
            const ml_idx = cur.n_multi_leaves;
            cur.n_multi_leaves += 1;
            bvh.multi_leaves[ml_idx] = .{ .first = first, .count = cnt, .last_block_count = 0, .bounds = n.bounds };
            return .{ .idx = ml_idx, .kind = .blp_multi, .meta = 0 };
        },
        .instance => {
            const first = cur.n_hot_instances;
            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[pbuf[k]];
                const g = builder.groups.items[ref.group_id];
                const src = &builder.instances.items[g.shape_id];
                const dst = &bvh.hot_instances[cur.n_hot_instances];
                cur.n_hot_instances += 1;
                fillHotInstance(dst, src, bvh.anim_xforms, &cur.n_anim_xforms);
            }
            if (cnt <= 255) {
                bvh.hot_instances[first].leaf_bounds = n.bounds;
                return .{ .idx = first, .kind = .instance, .meta = @intCast(cnt) };
            }
            const ml_idx = cur.n_multi_leaves;
            cur.n_multi_leaves += 1;
            bvh.multi_leaves[ml_idx] = .{ .first = first, .count = cnt, .last_block_count = 0, .bounds = n.bounds };
            return .{ .idx = ml_idx, .kind = .instance_multi, .meta = 0 };
        },
        .generic => {
            const first = cur.n_generic_prims;
            for (0..cnt) |k| {
                const ref = builder.prim_refs.items[pbuf[k]];
                const g = builder.groups.items[ref.group_id];
                var out_ref = ref;
                if (g.shape_kind == .instance) {
                    const src = &builder.instances.items[g.shape_id];
                    const inst_slot = cur.n_hot_instances;
                    cur.n_hot_instances += 1;
                    fillHotInstance(&bvh.hot_instances[inst_slot], src, bvh.anim_xforms, &cur.n_anim_xforms);
                    out_ref.prim_id = inst_slot;
                } else if (g.shape_kind == .curve) {
                    const seg = builder.curves.items[ref.prim_id >> 6].extractSubseg(ref.prim_id & 63);
                    const hc_slot = cur.n_hot_curves;
                    cur.n_hot_curves += 1;
                    var rib_ptr: ?*CurveRibbonData = null;
                    if (seg.type == .ribbon) {
                        const rib_idx = cur.n_curve_ribbons;
                        cur.n_curve_ribbons += 1;
                        rib_ptr = &bvh.curve_ribbons[rib_idx];
                        bvh.hot_curve_ribbon_idx[hc_slot] = rib_idx;
                    } else if (bvh.hot_curve_ribbon_idx.len > 0) {
                        bvh.hot_curve_ribbon_idx[hc_slot] = invalid_index;
                    }
                    seg.packHot(ref.group_id, g.alpha_tex_id >= 0, &bvh.hot_curves[hc_slot], rib_ptr);
                    out_ref.prim_id = hc_slot;
                }
                bvh.generic_refs[cur.n_generic_prims] = out_ref;
                cur.n_generic_prims += 1;
            }
            const ml_idx = cur.n_multi_leaves;
            cur.n_multi_leaves += 1;
            bvh.multi_leaves[ml_idx] = .{ .first = first, .count = cnt, .last_block_count = 0 };
            return .{ .idx = ml_idx, .kind = .generic, .meta = 0 };
        },
    }
}

fn emitCwNode(
    allocator: std.mem.Allocator,
    nodes: []const BVH2Node,
    bvh2_idx: u32,
    dst_node_idx: u32,
    prim_order: []const u32,
    builder: *const BVHBuilder,
    bvh: *BVH,
    cur: *CWCounts,
) !void {
    var ch: [8]u32 = undefined;
    var visit: VisitRanks = undefined;
    const nch = expandCwChildren(nodes, bvh2_idx, &ch, &visit);

    var c_bounds: [8]Bounds3 = undefined;
    var c_idx: [8]u32 = undefined;
    var c_kind: [8]LeafKind = undefined;
    var c_meta: [8]u8 = undefined;
    var int_bvh2: [8]u32 = undefined;
    var int_dst: [8]u32 = undefined;
    var n_internal: u32 = 0;
    var out_slot: usize = 0;
    var imask: u8 = 0;

    for (0..nch) |slot| {
        if (!bvh2IsCwLeaf(&nodes[ch[slot]])) n_internal += 1;
    }
    const base_child = cur.n_nodes;
    cur.n_nodes += n_internal;

    var int_rank: u32 = 0;
    for (0..nch) |slot| {
        if (bvh2IsCwLeaf(&nodes[ch[slot]])) {
            const leaf = try emitCwLeaf(allocator, nodes, ch[slot], prim_order, builder, bvh, cur);
            if (leaf.kind != .empty) {
                c_bounds[out_slot] = nodes[ch[slot]].bounds;
                c_idx[out_slot] = leaf.idx;
                c_kind[out_slot] = leaf.kind;
                c_meta[out_slot] = leaf.meta;
                out_slot += 1;
            }
        } else {
            const child_node_id = base_child + int_rank;
            c_bounds[out_slot] = nodes[ch[slot]].bounds;
            c_idx[out_slot] = child_node_id;
            c_kind[out_slot] = .interior;
            c_meta[out_slot] = @truncate(0x20 | int_rank);
            imask |= @as(u8, 1) << @intCast(out_slot);
            int_bvh2[int_rank] = ch[slot];
            int_dst[int_rank] = child_node_id;
            int_rank += 1;
            out_slot += 1;
        }
    }

    packCwbvh8Node(&bvh.nodes[dst_node_idx], out_slot, &c_bounds, &c_idx, &c_kind, &c_meta, imask, visit);

    for (0..int_rank) |r| {
        try emitCwNode(allocator, nodes, int_bvh2[r], int_dst[r], prim_order, builder, bvh, cur);
    }
}

const cw_max_top: usize = 128;
const cw_max_front: usize = 256;

const CWTopItem = struct {
    bvh2_idx: u32,
    dst_node_idx: u32,
    base_child: u32,
};

const CWFrontTask = struct {
    bvh2_idx: u32,
    dst_node_idx: u32,
    subtree_prims: u32,
    counts: CWCounts = .{},
    off: CWCounts = .{},
};

const CWParCtx = struct {
    allocator: std.mem.Allocator,
    nodes: []const BVH2Node,
    prim_order: []const u32,
    builder: *const BVHBuilder,
    bvh: *BVH,
    front: []CWFrontTask,
    order: []const usize,
    failed: std.atomic.Value(bool) = .init(false),
};

fn cwCountParWorker(ctx: *CWParCtx, s0: usize, s1: usize) void {
    for (s0..s1) |idx| {
        const ft = &ctx.front[idx];
        ft.counts = .{};
        countCwSubtree(ctx.allocator, ctx.nodes, ft.bvh2_idx, ctx.prim_order, ctx.builder, &ft.counts) catch {
            ctx.failed.store(true, .release);
            return;
        };
        if (ft.counts.n_nodes > 0) ft.counts.n_nodes -= 1;
    }
}

fn cwEmitParWorker(ctx: *CWParCtx, s0: usize, s1: usize) void {
    for (s0..s1) |idx| {
        const ft = &ctx.front[ctx.order[idx]];
        var local = ft.off;
        emitCwNode(ctx.allocator, ctx.nodes, ft.bvh2_idx, ft.dst_node_idx, ctx.prim_order, ctx.builder, ctx.bvh, &local) catch {
            ctx.failed.store(true, .release);
            return;
        };
    }
}

const CompactOrderCtx = struct {
    bprims: []const BVHBuildPrim,
    prim_order: []u32,
};

fn compactOrderWorker(ctx: CompactOrderCtx, s0: usize, s1: usize) void {
    for (s0..s1) |idx| {
        ctx.prim_order[idx] = ctx.bprims[idx].prim_index;
    }
}

fn allocCwbvh8Arrays(allocator: std.mem.Allocator, out_bvh: *BVH, totals: *const CWCounts) !void {
    if (totals.n_nodes > 0) {
        out_bvh.nodes = try mem.allocAligned64(CWBVH8Node, allocator, totals.n_nodes);
        mem.adviseHugePages(out_bvh.nodes);
    }
    if (totals.n_tri8_blocks > 0) {
        out_bvh.tri8_order = try allocator.alloc(u32, totals.n_tri8_blocks);
        out_bvh.tri8_verts = try mem.allocAligned64(Tri8, allocator, totals.n_tri8_blocks);
        mem.adviseHugePages(out_bvh.tri8_verts);
        out_bvh.tri8_meta = try allocator.alloc(Tri8Meta, totals.n_tri8_blocks);
        mem.adviseHugePages(out_bvh.tri8_meta);
    }
    if (totals.n_alpha_blocks > 0) {
        out_bvh.alpha_order = try allocator.alloc(u32, totals.n_alpha_blocks);
        out_bvh.alpha_verts = try mem.allocAligned64(Tri8, allocator, totals.n_alpha_blocks);
        mem.adviseHugePages(out_bvh.alpha_verts);
        out_bvh.alpha_meta = try allocator.alignedAlloc(AlphaTri8Meta, .fromByteUnits(32), totals.n_alpha_blocks);
        mem.adviseHugePages(out_bvh.alpha_meta);
    }
    if (totals.n_hot_curves > 0) {
        out_bvh.hot_curves = try mem.allocAligned64(HotCurve, allocator, totals.n_hot_curves);
        mem.adviseHugePages(out_bvh.hot_curves);
    }
    if (totals.n_curve_ribbons > 0) {
        out_bvh.hot_curve_ribbon_idx = try allocator.alloc(u32, totals.n_hot_curves);
        out_bvh.curve_ribbons = try allocator.alloc(CurveRibbonData, totals.n_curve_ribbons);
    }
    if (totals.n_hot_blps > 0) {
        out_bvh.hot_blps = try mem.allocAligned64(HotBLP, allocator, totals.n_hot_blps);
        mem.adviseHugePages(out_bvh.hot_blps);
    }
    if (totals.n_hot_instances > 0) {
        out_bvh.hot_instances = try mem.allocAligned64(HotInstance, allocator, totals.n_hot_instances);
        mem.adviseHugePages(out_bvh.hot_instances);
    }
    if (totals.n_anim_xforms > 0) {
        out_bvh.anim_xforms = try allocator.alloc(AnimatedTransform, totals.n_anim_xforms);
    }
    if (totals.n_multi_leaves > 0) {
        out_bvh.multi_leaves = try allocator.alloc(MultiLeaf, totals.n_multi_leaves);
    }
    if (totals.n_generic_prims > 0) {
        out_bvh.generic_refs = try allocator.alloc(PrimRef, totals.n_generic_prims);
    }
}

fn bvhBuildImpl(b: *BVHBuilder, allocator: std.mem.Allocator, opts: BuildOptions, consume: bool) !BVH {
    var out_bvh = BVH{};
    errdefer out_bvh.deinit(allocator);

    if (b.prim_refs.items.len == 0) {
        if (consume) b.deinit(allocator);
        return out_bvh;
    }

    const n_prims: u32 = @intCast(b.prim_refs.items.len);
    const max_bvh2_nodes: usize = @as(usize, n_prims) * 2 + 256;
    if (max_bvh2_nodes > std.math.maxInt(i32)) return error.BVHNodeIndexOverflow;

    const leaf_stop: u32 = if (opts.max_prims_in_node > 0) opts.max_prims_in_node else 4;

    // 1. Compute per-primitive bounds in parallel
    const bprims = try mem.allocAligned64(BVHBuildPrim, allocator, n_prims);
    var bprims_freed = false;
    defer if (!bprims_freed) mem.freeAligned64(allocator, bprims);

    const fctx = FillBuildPrimsCtx{ .b = b, .bprims = bprims };
    if (n_prims >= 16384 and thread.getNumThreads() > 1) {
        thread.parallelFor(n_prims, 4096, fctx, fillBprimsWorker);
    } else {
        fillBprimsWorker(fctx, 0, n_prims);
    }

    // 2. Build BVH2 (SAH / Middle / Equal / HLBVH)
    const bvh2_nodes = try allocator.alloc(BVH2Node, max_bvh2_nodes);
    defer allocator.free(bvh2_nodes);

    var bvh2_cnt: u32 = 0;
    const root_idx: u32 = if (opts.split_method == .hlbvh)
        try buildBvh2Hlbvh(allocator, bprims, n_prims, leaf_stop, bvh2_nodes, &bvh2_cnt)
    else
        try buildBvh2Parallel(allocator, bprims, n_prims, leaf_stop, opts.split_method, bvh2_nodes, &bvh2_cnt);
    out_bvh.world_bounds = bvh2_nodes[root_idx].bounds;

    // Compact 32B BVHBuildPrim[] -> 4B prim_order[] and release bprims BEFORE classify/emit
    const prim_order = try allocator.alloc(u32, n_prims);
    defer allocator.free(prim_order);
    const co_ctx = CompactOrderCtx{ .bprims = bprims, .prim_order = prim_order };
    if (n_prims >= 65536 and thread.getNumThreads() > 1) {
        thread.parallelFor(n_prims, 8192, co_ctx, compactOrderWorker);
    } else {
        compactOrderWorker(co_ctx, 0, n_prims);
    }
    mem.freeAligned64(allocator, bprims);
    bprims_freed = true;

    // 3. Bottom-up classification & collapse marking
    classifyBvh2Parallel(bvh2_nodes, root_idx, n_prims, prim_order, b.prim_refs.items, b.groups.items);

    // 4-6. Count, allocate & emit CWBVH8 (parallel subtree collapse for large meshes)
    if (n_prims >= bvh2_par_thresh and !bvh2IsCwLeaf(&bvh2_nodes[root_idx])) {
        const target_front = bvh2_max_tasks;
        var top_items: [cw_max_top]CWTopItem = undefined;
        var n_top: usize = 0;
        const QueueItem = struct { bvh2_idx: u32, dst_node_idx: u32 };
        var queue: [cw_max_top + cw_max_front + 16]QueueItem = undefined;
        var q_head: usize = 0;
        var q_tail: usize = 0;
        queue[q_tail] = .{ .bvh2_idx = root_idx, .dst_node_idx = 0 };
        q_tail += 1;
        var next_node_id: u32 = 1;
        var top_counts = CWCounts{};

        while (q_head < q_tail and
            (q_tail - q_head) < target_front and
            n_top < cw_max_top and
            (q_tail - q_head + 8) <= cw_max_front)
        {
            const cur_bvh2 = queue[q_head].bvh2_idx;
            const cur_dst = queue[q_head].dst_node_idx;
            q_head += 1;

            var ch: [8]u32 = undefined;
            const nch = expandCwChildren(bvh2_nodes, cur_bvh2, &ch, null);
            var n_internal: u32 = 0;
            for (0..nch) |slot| {
                if (!bvh2IsCwLeaf(&bvh2_nodes[ch[slot]])) n_internal += 1;
            }
            const base_child = next_node_id;
            next_node_id += n_internal;
            top_items[n_top] = .{ .bvh2_idx = cur_bvh2, .dst_node_idx = cur_dst, .base_child = base_child };
            n_top += 1;

            var int_rank: u32 = 0;
            for (0..nch) |slot| {
                if (bvh2IsCwLeaf(&bvh2_nodes[ch[slot]])) {
                    try countCwLeaf(allocator, bvh2_nodes, ch[slot], prim_order, b, &top_counts);
                } else {
                    queue[q_tail] = .{ .bvh2_idx = ch[slot], .dst_node_idx = base_child + int_rank };
                    q_tail += 1;
                    int_rank += 1;
                }
            }
        }
        top_counts.n_nodes = next_node_id;

        const n_front = q_tail - q_head;
        var front: [cw_max_front]CWFrontTask = undefined;
        var order: [cw_max_front]usize = undefined;
        for (0..n_front) |f| {
            const bi = queue[q_head + f].bvh2_idx;
            front[f] = .{
                .bvh2_idx = bi,
                .dst_node_idx = queue[q_head + f].dst_node_idx,
                .subtree_prims = bvh2_nodes[bi].subtree_prims,
            };
            order[f] = f;
        }

        var pctx = CWParCtx{
            .allocator = allocator,
            .nodes = bvh2_nodes,
            .prim_order = prim_order,
            .builder = b,
            .bvh = &out_bvh,
            .front = front[0..n_front],
            .order = order[0..n_front],
        };
        if (n_front > 0) {
            thread.parallelFor(n_front, 1, &pctx, cwCountParWorker);
            if (pctx.failed.load(.acquire)) return error.OutOfMemory;
        }

        var totals = top_counts;
        for (0..n_front) |f| {
            front[f].off = totals;
            totals.add(front[f].counts);
        }

        try allocCwbvh8Arrays(allocator, &out_bvh, &totals);

        // Emit small top CWBVH8 tree serially (exact same BFS order)
        var top_cur = CWCounts{};
        for (0..n_top) |t_i| {
            var ch: [8]u32 = undefined;
            var visit: VisitRanks = undefined;
            const nch = expandCwChildren(bvh2_nodes, top_items[t_i].bvh2_idx, &ch, &visit);
            var c_bounds: [8]Bounds3 = undefined;
            var c_idx: [8]u32 = undefined;
            var c_kind: [8]LeafKind = undefined;
            var c_meta: [8]u8 = undefined;
            var out_slot: usize = 0;
            var imask: u8 = 0;
            const base_child = top_items[t_i].base_child;
            var int_rank: u32 = 0;
            for (0..nch) |slot| {
                if (bvh2IsCwLeaf(&bvh2_nodes[ch[slot]])) {
                    const leaf = try emitCwLeaf(allocator, bvh2_nodes, ch[slot], prim_order, b, &out_bvh, &top_cur);
                    if (leaf.kind != .empty) {
                        c_bounds[out_slot] = bvh2_nodes[ch[slot]].bounds;
                        c_idx[out_slot] = leaf.idx;
                        c_kind[out_slot] = leaf.kind;
                        c_meta[out_slot] = leaf.meta;
                        out_slot += 1;
                    }
                } else {
                    c_bounds[out_slot] = bvh2_nodes[ch[slot]].bounds;
                    c_idx[out_slot] = base_child + int_rank;
                    c_kind[out_slot] = .interior;
                    c_meta[out_slot] = @truncate(0x20 | int_rank);
                    imask |= @as(u8, 1) << @intCast(out_slot);
                    int_rank += 1;
                    out_slot += 1;
                }
            }
            packCwbvh8Node(&out_bvh.nodes[top_items[t_i].dst_node_idx], out_slot, &c_bounds, &c_idx, &c_kind, &c_meta, imask, visit);
        }

        // LPT-sort frontier subtrees descending by prim count and emit in parallel
        // Both root children can be unsplittable leaves. Then the whole
        // hierarchy is already in the top node and the frontier is empty.
        if (n_front > 0) {
            for (1..n_front) |idx| {
                const key = order[idx];
                const kp = front[key].subtree_prims;
                var j: usize = idx;
                while (j > 0 and front[order[j - 1]].subtree_prims < kp) : (j -= 1) {
                    order[j] = order[j - 1];
                }
                order[j] = key;
            }
            pctx.order = order[0..n_front];
            thread.parallelFor(n_front, 1, &pctx, cwEmitParWorker);
            if (pctx.failed.load(.acquire)) return error.OutOfMemory;
        }

        out_bvh.has_tri8 = (totals.n_tri8_blocks > 0 or totals.n_alpha_blocks > 0);
        out_bvh.has_hot_curves = (totals.n_hot_curves > 0);
        out_bvh.root_leaf_only = (out_bvh.nodes.len > 0 and out_bvh.nodes[0].imask == 0);
    } else {
        // Small-mesh serial path
        var totals = CWCounts{};
        if (bvh2IsCwLeaf(&bvh2_nodes[root_idx])) {
            totals.n_nodes = 1;
            try countCwLeaf(allocator, bvh2_nodes, root_idx, prim_order, b, &totals);
        } else {
            try countCwSubtree(allocator, bvh2_nodes, root_idx, prim_order, b, &totals);
        }

        try allocCwbvh8Arrays(allocator, &out_bvh, &totals);

        var cur = CWCounts{ .n_nodes = 1 }; // root is always at nodes[0]
        if (bvh2IsCwLeaf(&bvh2_nodes[root_idx])) {
            const leaf = try emitCwLeaf(allocator, bvh2_nodes, root_idx, prim_order, b, &out_bvh, &cur);
            var cb: [8]Bounds3 = @splat(Bounds3.empty());
            cb[0] = bvh2_nodes[root_idx].bounds;
            var ci: [8]u32 = @splat(0);
            ci[0] = leaf.idx;
            var ck: [8]LeafKind = @splat(.empty);
            ck[0] = leaf.kind;
            var cm: [8]u8 = @splat(0);
            cm[0] = leaf.meta;
            packCwbvh8Node(&out_bvh.nodes[0], if (leaf.kind != .empty) 1 else 0, &cb, &ci, &ck, &cm, 0, zero_ranks);
        } else {
            try emitCwNode(allocator, bvh2_nodes, root_idx, 0, prim_order, b, &out_bvh, &cur);
        }

        out_bvh.has_tri8 = (cur.n_tri8_blocks > 0 or cur.n_alpha_blocks > 0);
        out_bvh.has_hot_curves = (cur.n_hot_curves > 0);
        out_bvh.root_leaf_only = (out_bvh.nodes.len > 0 and out_bvh.nodes[0].imask == 0);
    }

    // Transfer (zero-copy when consume) or copy shape-group & referenced geometry tables
    if (consume) {
        out_bvh.groups = try b.groups.toOwnedSlice(allocator);
        out_bvh.curve_xforms = try b.curve_xforms.toOwnedSlice(allocator);
        out_bvh.trimeshes = try b.trimeshes.toOwnedSlice(allocator);
        out_bvh.blpmeshes = try b.blpmeshes.toOwnedSlice(allocator);
        out_bvh.spheres = try b.spheres.toOwnedSlice(allocator);
        out_bvh.cylinders = try b.cylinders.toOwnedSlice(allocator);
        out_bvh.disks = try b.disks.toOwnedSlice(allocator);
        b.prim_refs.deinit(allocator);
        b.curves.deinit(allocator);
        b.instances.deinit(allocator);
        b.* = .{};
    } else {
        if (b.groups.items.len > 0) out_bvh.groups = try allocator.dupe(ShapeGroup, b.groups.items);
        out_bvh.curve_xforms = try allocator.dupe(Transform, b.curve_xforms.items);
        if (b.trimeshes.items.len > 0) out_bvh.trimeshes = try allocator.dupe(*const TriangleMesh, b.trimeshes.items);
        if (b.blpmeshes.items.len > 0) out_bvh.blpmeshes = try allocator.dupe(*const BilinearPatchMesh, b.blpmeshes.items);
        if (b.spheres.items.len > 0) out_bvh.spheres = try allocator.dupe(Sphere, b.spheres.items);
        if (b.cylinders.items.len > 0) out_bvh.cylinders = try allocator.dupe(Cylinder, b.cylinders.items);
        if (b.disks.items.len > 0) out_bvh.disks = try allocator.dupe(Disk, b.disks.items);
    }

    return out_bvh;
}

// ============================================================================
// 8. SIMD8 Watertight Tri8 & AlphaTri8 Kernels (Zero Spills on Miss)
// ============================================================================

const RayTriPrecomp = struct {
    kx: usize = 0,
    ky: usize = 1,
    kz: usize = 2,
    ox: Float = 0,
    oy: Float = 0,
    oz: Float = 0,
    sx: Float = 0,
    sy: Float = 0,
    sz: Float = 0,
};

const BVHRayTriCtx = struct {
    ray: Ray,
    rp: RayTriPrecomp = .{},
};

const CompactHitKind = enum(u8) {
    none = 0,
    tri = 1,
    alpha = 2,
    curve = 3,
    blp = 4,
    materialized = 5,
};

const BVHCompactHit = struct {
    kind: CompactHitKind = .none,
    tri_hit: TriHit = .{},
    tri_block: u32 = 0,
    tri_lane: u32 = 0,
    curve_hit: CurveHit = .{},
    curve_idx: u32 = 0,
    blp_hit: BlpHit = .{},
    blp_idx: u32 = 0,
};

/// Combined single packed SIMD division for ray slab reciprocals (1/dx, 1/dy, 1/dz)
/// AND exact IEEE-754 watertight triangle shear (-dx/dz, -dy/dz, 1/dz).
inline fn bvhPrepRayInvAndTri(ray: Ray, has_tri8: bool, out_rp: *RayTriPrecomp) Float4 {
    if (has_tri8) {
        const kz_i = ray.d.abs().maxDim();
        const kx_i: i32 = if (kz_i == 2) 0 else (kz_i + 1);
        const ky_i: i32 = if (kx_i == 2) 0 else (kx_i + 1);
        const dx = ray.d.comp(kx_i);
        const dy = ray.d.comp(ky_i);
        const dz = ray.d.comp(kz_i);
        const num8 = Float8{ 1.0, 1.0, 1.0, 0.0, -dx, -dy, 1.0, 1.0 };
        const den8 = Float8{ ray.d.x, ray.d.y, ray.d.z, 1.0, dz, dz, 1.0, 1.0 };
        const q8 = num8 / den8;
        const inv_d4 = Float4{ q8[0], q8[1], q8[2], 0.0 };
        const inv_arr: [4]Float = inv_d4;
        out_rp.* = .{
            .kx = @intCast(kx_i),
            .ky = @intCast(ky_i),
            .kz = @intCast(kz_i),
            .ox = ray.o.comp(kx_i),
            .oy = ray.o.comp(ky_i),
            .oz = ray.o.comp(kz_i),
            .sx = q8[4],
            .sy = q8[5],
            .sz = inv_arr[@intCast(kz_i)],
        };
        return inv_d4;
    }
    const d4 = Float4{ ray.d.x, ray.d.y, ray.d.z, 1.0 };
    return Float4{ 1.0, 1.0, 1.0, 0.0 } / d4;
}

inline fn testTri8Edges(
    blk: *const Tri8,
    count: usize,
    rp: *const RayTriPrecomp,
    out_e0: *Float8,
    out_e1: *Float8,
    out_e2: *Float8,
) u32 {
    const vox = v8Splat(rp.ox);
    const voy = v8Splat(rp.oy);
    const voz = v8Splat(rp.oz);
    const vsx = v8Splat(rp.sx);
    const vsy = v8Splat(rp.sy);

    const p1z_v: Float8 = blk.p1[rp.kz];
    const p1x_v: Float8 = blk.p1[rp.kx];
    const p1y_v: Float8 = blk.p1[rp.ky];
    const p1tz = p1z_v - voz;
    const p1tx = (p1x_v - vox) + vsx * p1tz;
    const p1ty = (p1y_v - voy) + vsy * p1tz;

    const p2z_v: Float8 = blk.p2[rp.kz];
    const p2x_v: Float8 = blk.p2[rp.kx];
    const p2y_v: Float8 = blk.p2[rp.ky];
    const p2tz = p2z_v - voz;
    const p2tx = (p2x_v - vox) + vsx * p2tz;
    const p2ty = (p2y_v - voy) + vsy * p2tz;

    const e0 = v8DiffOfProd(p1tx, p2ty, p1ty, p2tx);

    const p0z_v: Float8 = blk.p0[rp.kz];
    const p0x_v: Float8 = blk.p0[rp.kx];
    const p0y_v: Float8 = blk.p0[rp.ky];
    const p0tz = p0z_v - voz;
    const p0tx = (p0x_v - vox) + vsx * p0tz;
    const p0ty = (p0y_v - voy) + vsy * p0tz;

    const e1 = v8DiffOfProd(p2tx, p0ty, p2ty, p0tx);
    const e2 = v8DiffOfProd(p0tx, p1ty, p0ty, p1tx);

    // Flag lanes for the scalar edge fallback before the sign test. There
    // we can recover collapsed projections and scale each axis separately.
    const mx = v8Max(v8Abs(p0tx), v8Max(v8Abs(p1tx), v8Abs(p2tx)));
    const my = v8Max(v8Abs(p0ty), v8Max(v8Abs(p1ty), v8Abs(p2ty)));
    const scaled = (v8Min(mx, my) < v8Splat(1 / vm.geometry_limit)) |
        (v8Max(mx, my) > v8Splat(vm.geometry_limit));
    out_e0.* = @select(Float, scaled, v8Splat(0), e0);
    out_e1.* = e1;
    out_e2.* = e2;

    const vzero = v8Splat(0.0);
    const min_e = v8Min(e0, v8Min(e1, e2));
    const max_e = v8Max(e0, v8Max(e1, e2));
    const valid_mask: u32 = (@as(u32, 1) << @intCast(count)) - 1;
    return v8Movemask(scaled | (min_e >= vzero) | (max_e <= vzero)) & valid_mask;
}

inline fn tri8LaneCheckDt(
    blk: *const Tri8,
    rp: *const RayTriPrecomp,
    lane: usize,
    e0_l: Float,
    e1_l: Float,
    e2_l: Float,
    inv_det: Float,
    t: Float,
) bool {
    const p0z_raw = blk.p0[rp.kz][lane] - rp.oz;
    const p1z_raw = blk.p1[rp.kz][lane] - rp.oz;
    const p2z_raw = blk.p2[rp.kz][lane] - rp.oz;
    const p0x = (blk.p0[rp.kx][lane] - rp.ox) + rp.sx * p0z_raw;
    const p0y = (blk.p0[rp.ky][lane] - rp.oy) + rp.sy * p0z_raw;
    const p1x = (blk.p1[rp.kx][lane] - rp.ox) + rp.sx * p1z_raw;
    const p1y = (blk.p1[rp.ky][lane] - rp.oy) + rp.sy * p1z_raw;
    const p2x = (blk.p2[rp.kx][lane] - rp.ox) + rp.sx * p2z_raw;
    const p2y = (blk.p2[rp.ky][lane] - rp.oy) + rp.sy * p2z_raw;
    const p0z = p0z_raw * rp.sz;
    const p1z = p1z_raw * rp.sz;
    const p2z = p2z_raw * rp.sz;

    const max_zt = types.fmax(m.cfFabs(p0z), types.fmax(m.cfFabs(p1z), m.cfFabs(p2z)));
    const delta_z = vm.gamma(3) * max_zt;
    const max_xt = types.fmax(m.cfFabs(p0x), types.fmax(m.cfFabs(p1x), m.cfFabs(p2x)));
    const max_yt = types.fmax(m.cfFabs(p0y), types.fmax(m.cfFabs(p1y), m.cfFabs(p2y)));
    const delta_x = vm.gamma(5) * (max_xt + max_zt);
    const delta_y = vm.gamma(5) * (max_yt + max_zt);
    const delta_e = 2.0 * (vm.gamma(2) * max_xt * max_yt + delta_y * max_xt + delta_x * max_yt);
    const max_e = types.fmax(m.cfFabs(e0_l), types.fmax(m.cfFabs(e1_l), m.cfFabs(e2_l)));
    const delta_t = 3.0 * (vm.gamma(3) * max_e * max_zt + delta_e * max_zt + delta_z * max_e) * m.cfFabs(inv_det);
    return t > delta_t or (t > 0 and @min(p0z, p1z, p2z) > delta_z);
}

fn tri8ClosestFallback(
    blk: *const Tri8,
    fb_mask_in: u32,
    ray: *const Ray,
    cur_tmax: *Float,
    hit: *BVHCompactHit,
    blk_idx: u32,
) void {
    @branchHint(.cold);
    var fb_mask = fb_mask_in;
    while (fb_mask != 0) {
        const lane: usize = @ctz(fb_mask);
        fb_mask &= fb_mask - 1;
        const p0 = Vec3.init(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        const p1 = Vec3.init(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        const p2 = Vec3.init(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        if (shapes.intersectTriangleRaw(ray.*, cur_tmax.*, p0, p1, p2)) |th| {
            cur_tmax.* = th.t;
            hit.kind = .tri;
            hit.tri_hit = th;
            hit.tri_block = blk_idx;
            hit.tri_lane = @intCast(lane);
        }
    }
}

fn tri8AnyFallback(blk: *const Tri8, fb_mask_in: u32, ray: *const Ray, t_max: Float) bool {
    @branchHint(.cold);
    var fb_mask = fb_mask_in;
    while (fb_mask != 0) {
        const lane: usize = @ctz(fb_mask);
        fb_mask &= fb_mask - 1;
        const p0 = Vec3.init(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        const p1 = Vec3.init(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        const p2 = Vec3.init(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        if (shapes.intersectTriangleRaw(ray.*, t_max, p0, p1, p2) != null) return true;
    }
    return false;
}

// The current limit can reject the whole batch if no lane is eligible.
// Otherwise tScaled * (1 / det) can round above the limit after a hit.
// Keep all forward candidates for the per-lane limit checks in leaf order.
inline fn tri8ClosestCandidates(mask: u32, det: Float8, t_scaled: Float8, limit: Float) u32 {
    const zero = v8Splat(0.0);
    const bound = v8Splat(limit) * det;
    const pos = (det > zero) & (t_scaled > zero);
    const neg = (det < zero) & (t_scaled < zero);
    const within = (pos & (t_scaled <= bound)) | (neg & (t_scaled >= bound));
    if (mask & v8Movemask(within) == 0) return 0;
    return mask & v8Movemask(pos | neg);
}

fn tri8ClosestTail(
    blk: *const Tri8,
    cand_mask_in: u32,
    e0: Float8,
    e1: Float8,
    e2: Float8,
    rctx: *const BVHRayTriCtx,
    cur_tmax: *Float,
    hit: *BVHCompactHit,
    blk_idx: u32,
) void {
    const rp = &rctx.rp;
    const vzero = v8Splat(0.0);
    var cand_mask = cand_mask_in;

    const fb_mask = v8Movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (fb_mask != 0) {
        cand_mask &= ~fb_mask;
        tri8ClosestFallback(blk, fb_mask, &rctx.ray, cur_tmax, hit, blk_idx);
        if (cand_mask == 0) return;
    }

    const det = (e0 + e1) + e2;
    const voz = v8Splat(rp.oz);
    const vsz = v8Splat(rp.sz);
    const p0tz = (@as(Float8, blk.p0[rp.kz]) - voz) * vsz;
    const p1tz = (@as(Float8, blk.p1[rp.kz]) - voz) * vsz;
    const p2tz = (@as(Float8, blk.p2[rp.kz]) - voz) * vsz;
    const t_scaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

    cand_mask = tri8ClosestCandidates(cand_mask, det, t_scaled, cur_tmax.*);
    if (cand_mask == 0) return;

    const det_arr: [8]Float = det;
    const ts_arr: [8]Float = t_scaled;
    const e0_arr: [8]Float = e0;
    const e1_arr: [8]Float = e1;
    const e2_arr: [8]Float = e2;

    while (cand_mask != 0) {
        const lane: usize = @ctz(cand_mask);
        cand_mask &= cand_mask - 1;
        const d_l = det_arr[lane];
        const ts_l = ts_arr[lane];
        if (d_l == 0.0) continue;
        if (d_l < 0.0) {
            if (ts_l >= 0.0 or ts_l < cur_tmax.* * d_l) continue;
        } else {
            if (ts_l <= 0.0 or ts_l > cur_tmax.* * d_l) continue;
        }
        const inv_det = 1.0 / d_l;
        const e0_l = e0_arr[lane];
        const e1_l = e1_arr[lane];
        const e2_l = e2_arr[lane];
        const t = ts_l * inv_det;
        if (!tri8LaneCheckDt(blk, rp, lane, e0_l, e1_l, e2_l, inv_det, t)) continue;

        cur_tmax.* = t;
        hit.kind = .tri;
        hit.tri_hit = .{ .b0 = e0_l * inv_det, .b1 = e1_l * inv_det, .b2 = e2_l * inv_det, .t = t };
        hit.tri_block = blk_idx;
        hit.tri_lane = @intCast(lane);
    }
}

inline fn tri8AnyDtMask(
    blk: *const Tri8,
    cand_mask_in: u32,
    e0: Float8,
    e1: Float8,
    e2: Float8,
    rp: *const RayTriPrecomp,
    t_max: Float,
    out_inv_det: ?*Float8,
    out_t: ?*Float8,
) u32 {
    const vzero = v8Splat(0.0);
    const det = (e0 + e1) + e2;
    const voz = v8Splat(rp.oz);
    const vsz = v8Splat(rp.sz);
    const p0z_raw = @as(Float8, blk.p0[rp.kz]) - voz;
    const p1z_raw = @as(Float8, blk.p1[rp.kz]) - voz;
    const p2z_raw = @as(Float8, blk.p2[rp.kz]) - voz;
    const p0tz = p0z_raw * vsz;
    const p1tz = p1z_raw * vsz;
    const p2tz = p2z_raw * vsz;
    const t_scaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

    const tmax_det = v8Splat(t_max) * det;
    const det_pos = det > vzero;
    const det_neg = det < vzero;
    const ok_pos = (t_scaled > vzero) & (t_scaled <= tmax_det);
    const ok_neg = (t_scaled < vzero) & (t_scaled >= tmax_det);
    const cand_mask = cand_mask_in & v8Movemask((det_pos & ok_pos) | (det_neg & ok_neg));
    if (cand_mask == 0) return 0;

    const max_zt = v8Max(v8Abs(p0tz), v8Max(v8Abs(p1tz), v8Abs(p2tz)));
    const max_e = v8Max(v8Abs(e0), v8Max(v8Abs(e1), v8Abs(e2)));
    const vox = v8Splat(rp.ox);
    const vsx = v8Splat(rp.sx);
    const p0x = (@as(Float8, blk.p0[rp.kx]) - vox) + vsx * p0z_raw;
    const p1x = (@as(Float8, blk.p1[rp.kx]) - vox) + vsx * p1z_raw;
    const p2x = (@as(Float8, blk.p2[rp.kx]) - vox) + vsx * p2z_raw;
    const max_xt = v8Max(v8Abs(p0x), v8Max(v8Abs(p1x), v8Abs(p2x)));

    const voy = v8Splat(rp.oy);
    const vsy = v8Splat(rp.sy);
    const p0y = (@as(Float8, blk.p0[rp.ky]) - voy) + vsy * p0z_raw;
    const p1y = (@as(Float8, blk.p1[rp.ky]) - voy) + vsy * p1z_raw;
    const p2y = (@as(Float8, blk.p2[rp.ky]) - voy) + vsy * p2z_raw;
    const max_yt = v8Max(v8Abs(p0y), v8Max(v8Abs(p1y), v8Abs(p2y)));

    const vg2 = v8Splat(vm.gamma(2));
    const vg3 = v8Splat(vm.gamma(3));
    const vg5 = v8Splat(vm.gamma(5));
    const delta_z = vg3 * max_zt;
    const delta_x = vg5 * (max_xt + max_zt);
    const delta_y = vg5 * (max_yt + max_zt);
    const delta_e = v8Splat(2.0) * ((vg2 * max_xt * max_yt + delta_y * max_xt) + delta_x * max_yt);
    const inv_det = v8Splat(1.0) / det;
    const t = t_scaled * inv_det;
    const delta_t = v8Splat(3.0) * ((vg3 * max_e * max_zt + delta_e * max_zt) + delta_z * max_e) * v8Abs(inv_det);
    if (out_inv_det) |oid| oid.* = inv_det;
    if (out_t) |ot| ot.* = t;
    const min_z = v8Min(p0tz, v8Min(p1tz, p2tz));
    return cand_mask & v8Movemask((t > delta_t) | ((t > vzero) & (min_z > delta_z)));
}

fn tri8AnyTail(
    blk: *const Tri8,
    cand_mask_in: u32,
    e0: Float8,
    e1: Float8,
    e2: Float8,
    rctx: *const BVHRayTriCtx,
    t_max: Float,
) bool {
    const vzero = v8Splat(0.0);
    var cand_mask = cand_mask_in;
    const fb_mask = v8Movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (fb_mask != 0) {
        cand_mask &= ~fb_mask;
        if (tri8AnyFallback(blk, fb_mask, &rctx.ray, t_max)) return true;
        if (cand_mask == 0) return false;
    }
    return tri8AnyDtMask(blk, cand_mask, e0, e1, e2, &rctx.rp, t_max, null, null) != 0;
}

inline fn passAlphaTriLane(
    am: *const AlphaTri8Meta,
    lane: usize,
    b0: Float,
    b1: Float,
    b2: Float,
    t: Float,
    ray: Ray,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
) bool {
    const tid = am.alpha_tex_id[lane];
    if (tid < 0 or alpha_fn == null) return true;
    const uv = Vec2.init(
        b0 * am.uv0[lane].x + b1 * am.uv1[lane].x + b2 * am.uv2[lane].x,
        b0 * am.uv0[lane].y + b1 * am.uv1[lane].y + b2 * am.uv2[lane].y,
    );
    return shapes.alphaTest(alpha_fn, alpha_ctx, tid, uv, am.face_index[lane], ray, t, alpha_u);
}

fn alphaTri8ClosestTail(
    blk: *const Tri8,
    am: *const AlphaTri8Meta,
    cand_mask_in: u32,
    e0: Float8,
    e1: Float8,
    e2: Float8,
    rctx: *const BVHRayTriCtx,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    cur_tmax: *Float,
    hit: *BVHCompactHit,
    blk_idx: u32,
) void {
    const rp = &rctx.rp;
    const vzero = v8Splat(0.0);
    var cand_mask = cand_mask_in;

    var fb_mask = v8Movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (fb_mask != 0) {
        cand_mask &= ~fb_mask;
        while (fb_mask != 0) {
            const lane: usize = @ctz(fb_mask);
            fb_mask &= fb_mask - 1;
            const p0 = Vec3.init(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
            const p1 = Vec3.init(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
            const p2 = Vec3.init(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
            if (shapes.intersectTriangleRaw(rctx.ray, cur_tmax.*, p0, p1, p2)) |th| {
                if (passAlphaTriLane(am, lane, th.b0, th.b1, th.b2, th.t, rctx.ray, alpha_fn, alpha_ctx, alpha_u)) {
                    cur_tmax.* = th.t;
                    hit.kind = .alpha;
                    hit.tri_hit = th;
                    hit.tri_block = blk_idx;
                    hit.tri_lane = @intCast(lane);
                }
            }
        }
        if (cand_mask == 0) return;
    }

    const det = (e0 + e1) + e2;
    const voz = v8Splat(rp.oz);
    const vsz = v8Splat(rp.sz);
    const p0tz = (@as(Float8, blk.p0[rp.kz]) - voz) * vsz;
    const p1tz = (@as(Float8, blk.p1[rp.kz]) - voz) * vsz;
    const p2tz = (@as(Float8, blk.p2[rp.kz]) - voz) * vsz;
    const t_scaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

    cand_mask = tri8ClosestCandidates(cand_mask, det, t_scaled, cur_tmax.*);
    if (cand_mask == 0) return;

    const det_arr: [8]Float = det;
    const ts_arr: [8]Float = t_scaled;
    const e0_arr: [8]Float = e0;
    const e1_arr: [8]Float = e1;
    const e2_arr: [8]Float = e2;

    while (cand_mask != 0) {
        const lane: usize = @ctz(cand_mask);
        cand_mask &= cand_mask - 1;
        const d_l = det_arr[lane];
        const ts_l = ts_arr[lane];
        if (d_l == 0.0) continue;
        if (d_l < 0.0) {
            if (ts_l >= 0.0 or ts_l < cur_tmax.* * d_l) continue;
        } else {
            if (ts_l <= 0.0 or ts_l > cur_tmax.* * d_l) continue;
        }
        const inv_det = 1.0 / d_l;
        const e0_l = e0_arr[lane];
        const e1_l = e1_arr[lane];
        const e2_l = e2_arr[lane];
        const t = ts_l * inv_det;
        if (!tri8LaneCheckDt(blk, rp, lane, e0_l, e1_l, e2_l, inv_det, t)) continue;

        const b0 = e0_l * inv_det;
        const b1 = e1_l * inv_det;
        const b2 = e2_l * inv_det;
        if (!passAlphaTriLane(am, lane, b0, b1, b2, t, rctx.ray, alpha_fn, alpha_ctx, alpha_u)) continue;

        cur_tmax.* = t;
        hit.kind = .alpha;
        hit.tri_hit = .{ .b0 = b0, .b1 = b1, .b2 = b2, .t = t };
        hit.tri_block = blk_idx;
        hit.tri_lane = @intCast(lane);
    }
}

fn alphaTri8AnyTail(
    blk: *const Tri8,
    am: *const AlphaTri8Meta,
    cand_mask_in: u32,
    e0: Float8,
    e1: Float8,
    e2: Float8,
    rctx: *const BVHRayTriCtx,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    t_max: Float,
) bool {
    const vzero = v8Splat(0.0);
    var cand_mask = cand_mask_in;
    var fb_mask = v8Movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (fb_mask != 0) {
        cand_mask &= ~fb_mask;
        while (fb_mask != 0) {
            const lane: usize = @ctz(fb_mask);
            fb_mask &= fb_mask - 1;
            const p0 = Vec3.init(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
            const p1 = Vec3.init(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
            const p2 = Vec3.init(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
            if (shapes.intersectTriangleRaw(rctx.ray, t_max, p0, p1, p2)) |th| {
                if (passAlphaTriLane(am, lane, th.b0, th.b1, th.b2, th.t, rctx.ray, alpha_fn, alpha_ctx, alpha_u)) {
                    return true;
                }
            }
        }
        if (cand_mask == 0) return false;
    }

    var inv_det: Float8 = undefined;
    var t_vec: Float8 = undefined;
    cand_mask = tri8AnyDtMask(blk, cand_mask, e0, e1, e2, &rctx.rp, t_max, &inv_det, &t_vec);
    if (cand_mask == 0) return false;

    const b0_arr: [8]Float = e0 * inv_det;
    const b1_arr: [8]Float = e1 * inv_det;
    const b2_arr: [8]Float = e2 * inv_det;
    const t_arr: [8]Float = t_vec;
    while (cand_mask != 0) {
        const lane: usize = @ctz(cand_mask);
        cand_mask &= cand_mask - 1;
        if (passAlphaTriLane(am, lane, b0_arr[lane], b1_arr[lane], b2_arr[lane], t_arr[lane], rctx.ray, alpha_fn, alpha_ctx, alpha_u)) {
            return true;
        }
    }
    return false;
}

// ============================================================================
// 9. CWBVH8 8-Box SIMD Slab Test, Instance & Generic Primitive Helpers
// ============================================================================

// The reciprocal of a nonzero, subnormal direction may overflow even
// when the face distance is finite. The caller handles parallel rays.
inline fn slabDistance(offset: Float, d: Float, inv: Float) Float {
    return if (m.isfinite(inv)) offset * inv else offset / d;
}

fn evalCwbvh8NodeSlow(
    node: *const CWBVH8Node,
    ray: Ray,
    cur_tmax: Float,
    out_tmin: ?*Float8,
) u32 {
    @branchHint(.cold);
    const pad: Float = 1.0 + 4.0 * vm.gamma(3);
    var hit_mask: u32 = 0;
    var tmins: [8]Float = @splat(types.inf);
    const ro = [3]Float{ ray.o.x, ray.o.y, ray.o.z };
    const rd = [3]Float{ ray.d.x, ray.d.y, ray.d.z };

    var bx0_arr: [8]Float = undefined;
    var bx1_arr: [8]Float = undefined;
    var by0_arr: [8]Float = undefined;
    var by1_arr: [8]Float = undefined;
    var bz0_arr: [8]Float = undefined;
    var bz1_arr: [8]Float = undefined;
    if (types.float_as_double) {
        bx0_arr = node.bmin_x;
        bx1_arr = node.bmax_x;
        by0_arr = node.bmin_y;
        by1_arr = node.bmax_y;
        bz0_arr = node.bmin_z;
        bz1_arr = node.bmax_z;
    } else {
        const sx = decodeCwbvhScale(node.e[0]);
        const sy = decodeCwbvhScale(node.e[1]);
        const sz = decodeCwbvhScale(node.e[2]);
        bx0_arr = v8Fma(v8LoadQ8(&node.qmin_x), v8Splat(sx), v8Splat(node.p[0]));
        bx1_arr = v8Fma(v8LoadQ8(&node.qmax_x), v8Splat(sx), v8Splat(node.p[0]));
        by0_arr = v8Fma(v8LoadQ8(&node.qmin_y), v8Splat(sy), v8Splat(node.p[1]));
        by1_arr = v8Fma(v8LoadQ8(&node.qmax_y), v8Splat(sy), v8Splat(node.p[1]));
        bz0_arr = v8Fma(v8LoadQ8(&node.qmin_z), v8Splat(sz), v8Splat(node.p[2]));
        bz1_arr = v8Fma(v8LoadQ8(&node.qmax_z), v8Splat(sz), v8Splat(node.p[2]));
    }

    for (0..8) |lane| {
        if ((node.valid_mask & (@as(u8, 1) << @intCast(lane))) == 0) continue;
        const bmn = [3]Float{ bx0_arr[lane], by0_arr[lane], bz0_arr[lane] };
        const bmx = [3]Float{ bx1_arr[lane], by1_arr[lane], bz1_arr[lane] };
        var t0: Float = 0.0;
        var t1: Float = cur_tmax;
        var ok = true;
        for (0..3) |axis| {
            if (rd[axis] == 0.0) {
                if (ro[axis] < bmn[axis] or ro[axis] > bmx[axis]) {
                    ok = false;
                    break;
                }
            } else {
                const inv = 1.0 / rd[axis];
                var tn = slabDistance(bmn[axis] - ro[axis], rd[axis], inv);
                var tf = slabDistance(bmx[axis] - ro[axis], rd[axis], inv);
                if (tn > tf) {
                    const tmp = tn;
                    tn = tf;
                    tf = tmp;
                }
                tf *= pad;
                if (tn > t0) t0 = tn;
                if (tf < t1) t1 = tf;
                if (!(t0 <= t1)) {
                    ok = false;
                    break;
                }
            }
        }
        if (ok) {
            tmins[lane] = t0;
            hit_mask |= @as(u32, 1) << @intCast(lane);
        }
    }
    if (out_tmin) |ot| ot.* = tmins;
    return hit_mask;
}

inline fn evalCwbvh8NodeFast(
    node: *const CWBVH8Node,
    ray_o4: Float4,
    inv_d4: Float4,
    off_nx: usize,
    off_fx: usize,
    off_ny: usize,
    off_fy: usize,
    off_nz: usize,
    off_fz: usize,
    cur_tmax: Float,
    out_tmin: ?*Float8,
) u32 {
    const nb: [*]const u8 = @ptrCast(node);
    const pad_v = v8Splat(1.0 + 4.0 * vm.gamma(3));

    if (types.float_as_double) {
        const t0x = (v8LoadF64(nb + off_nx) - v8Splat(ray_o4[0])) * v8Splat(inv_d4[0]);
        const t1x = (v8LoadF64(nb + off_fx) - v8Splat(ray_o4[0])) * v8Splat(inv_d4[0]);
        var t_min = v8Max(t0x, v8Splat(0.0));
        var t_max = t1x;

        const t0y = (v8LoadF64(nb + off_ny) - v8Splat(ray_o4[1])) * v8Splat(inv_d4[1]);
        const t1y = (v8LoadF64(nb + off_fy) - v8Splat(ray_o4[1])) * v8Splat(inv_d4[1]);
        t_min = v8Max(t0y, t_min);
        t_max = v8Min(t1y, t_max);

        const t0z = (v8LoadF64(nb + off_nz) - v8Splat(ray_o4[2])) * v8Splat(inv_d4[2]);
        const t1z = (v8LoadF64(nb + off_fz) - v8Splat(ray_o4[2])) * v8Splat(inv_d4[2]);
        t_min = v8Max(t0z, t_min);
        t_max = v8Min(t1z, t_max);

        t_max = v8Min(v8Splat(cur_tmax), t_max * pad_v);
        if (out_tmin) |ot| ot.* = t_min;
        return v8Movemask(t_min <= t_max) & @as(u32, node.valid_mask);
    } else {
        // Reconstruct child bounds first before subtracting ray origin to avoid cancellation false misses.
        const sx = decodeCwbvhScale(node.e[0]);
        const sy = decodeCwbvhScale(node.e[1]);
        const sz = decodeCwbvhScale(node.e[2]);

        const px = v8Splat(node.p[0]);
        const vsx = v8Splat(sx);
        const ro_x = v8Splat(ray_o4[0]);
        const inv_x = v8Splat(inv_d4[0]);
        const t0x = (v8Fma(v8LoadQ8(nb + off_nx), vsx, px) - ro_x) * inv_x;
        const t1x = (v8Fma(v8LoadQ8(nb + off_fx), vsx, px) - ro_x) * inv_x;
        var t_min = v8Max(t0x, v8Splat(0.0));
        var t_max = t1x;

        const py = v8Splat(node.p[1]);
        const vsy = v8Splat(sy);
        const ro_y = v8Splat(ray_o4[1]);
        const inv_y = v8Splat(inv_d4[1]);
        const t0y = (v8Fma(v8LoadQ8(nb + off_ny), vsy, py) - ro_y) * inv_y;
        const t1y = (v8Fma(v8LoadQ8(nb + off_fy), vsy, py) - ro_y) * inv_y;
        t_min = v8Max(t0y, t_min);
        t_max = v8Min(t1y, t_max);

        const pz = v8Splat(node.p[2]);
        const vsz = v8Splat(sz);
        const ro_z = v8Splat(ray_o4[2]);
        const inv_z = v8Splat(inv_d4[2]);
        const t0z = (v8Fma(v8LoadQ8(nb + off_nz), vsz, pz) - ro_z) * inv_z;
        const t1z = (v8Fma(v8LoadQ8(nb + off_fz), vsz, pz) - ro_z) * inv_z;
        t_min = v8Max(t0z, t_min);
        t_max = v8Min(t1z, t_max);

        t_max = v8Min(v8Splat(cur_tmax), t_max * pad_v);
        if (out_tmin) |ot| ot.* = t_min;
        return v8Movemask(t_min <= t_max) & @as(u32, node.valid_mask);
    }
}

const InstRayResult = struct {
    obj_ray: Ray,
    tmax_obj: Float,
    dt: Float,
    xf: Transform,
};

// Child intersections test the transformed limit before rounding t.
// The parent only restores the offset, even if t rounded above the limit.
inline fn transformHotInstanceRay(
    anim_xforms: []const AnimatedTransform,
    inst: *const HotInstance,
    r: Ray,
    cur_tmax: Float,
) InstRayResult {
    // Keep the hit interval even when the inverse ray transform is exact.
    const xf: Transform = if ((inst.flags & hot_instance_flag_animated) != 0)
        anim_xforms[inst.anim_idx].interpolate(r.time)
    else
        inst.render_from_obj;
    var tmax_tmp = cur_tmax;
    var dt: Float = undefined;
    const obj_ray = xf.applyInvGeometryRay(r, &tmax_tmp, &dt);
    return .{ .obj_ray = obj_ray, .tmax_obj = tmax_tmp, .dt = dt, .xf = xf };
}

inline fn applyGroupMeta(si: *SurfaceInteraction, g: *const ShapeGroup, local_prim: u32) void {
    si.material_id = g.material_id;
    si.area_light_id = g.area_light_id;
    si.medium_inside = g.medium_inside;
    si.medium_outside = g.medium_outside;
    si.shape_id = g.shape_id;
    si.prim_id = local_prim;
}

inline fn applyInstanceOverrides(si: *SurfaceInteraction, inst: *const HotInstance) void {
    if (inst.material_override >= 0) si.material_id = inst.material_override;
    if (inst.area_light_override >= 0) si.area_light_id = inst.area_light_override;
    if (inst.has_medium_override) {
        si.medium_inside = inst.medium_inside;
        si.medium_outside = inst.medium_outside;
    }
}

const PrimTables = struct {
    groups: []const ShapeGroup,
    trimeshes: []const *const TriangleMesh,
    blpmeshes: []const *const BilinearPatchMesh,
    spheres: []const Sphere,
    cylinders: []const Cylinder,
    disks: []const Disk,
    curve_xforms: []const Transform,
    hot_curves: []const HotCurve,
    hot_curve_ribbon_idx: []const u32,
    curve_ribbons: []const CurveRibbonData,
    hot_instances: []const HotInstance,
    anim_xforms: []const AnimatedTransform,
};

fn intersectGenericPrim(
    tbl: PrimTables,
    ref: PrimRef,
    ray: Ray,
    cur_tmax: *Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    any_hit: bool,
    out_si: ?*SurfaceInteraction,
) bool {
    const g = &tbl.groups[ref.group_id];
    var th: Float = 0.0;

    switch (g.shape_kind) {
        .sphere => {
            if ((g.flags & shape_group_flag_pure_interface) != 0 and g.alpha_tex_id < 0) {
                const res = tbl.spheres[g.shape_id].intersectInterface(ray, cur_tmax.*) orelse return false;
                th = res.t_hit;
                if (out_si) |osi| osi.* = res.intr;
            } else if (any_hit) {
                return tbl.spheres[g.shape_id].intersectP(ray, cur_tmax.*, alpha_fn, alpha_ctx, g.alpha_tex_id, alpha_u);
            } else {
                const res = tbl.spheres[g.shape_id].intersect(ray, cur_tmax.*, alpha_fn, alpha_ctx, g.alpha_tex_id, alpha_u) orelse return false;
                th = res.t_hit;
                if (out_si) |osi| osi.* = res.intr;
            }
        },
        .cylinder => {
            if (any_hit) {
                return tbl.cylinders[g.shape_id].intersectP(ray, cur_tmax.*, alpha_fn, alpha_ctx, g.alpha_tex_id, alpha_u);
            }
            const res = tbl.cylinders[g.shape_id].intersect(ray, cur_tmax.*, alpha_fn, alpha_ctx, g.alpha_tex_id, alpha_u) orelse return false;
            th = res.t_hit;
            if (out_si) |osi| osi.* = res.intr;
        },
        .disk => {
            if (any_hit) {
                return tbl.disks[g.shape_id].intersectP(ray, cur_tmax.*, alpha_fn, alpha_ctx, g.alpha_tex_id, alpha_u);
            }
            const res = tbl.disks[g.shape_id].intersect(ray, cur_tmax.*, alpha_fn, alpha_ctx, g.alpha_tex_id, alpha_u) orelse return false;
            th = res.t_hit;
            if (out_si) |osi| osi.* = res.intr;
        },
        .triangle => {
            const mesh = tbl.trimeshes[g.shape_id];
            const base: usize = @as(usize, ref.prim_id) * 3;
            const v0: usize = @intCast(mesh.indices[base + 0]);
            const v1: usize = @intCast(mesh.indices[base + 1]);
            const v2: usize = @intCast(mesh.indices[base + 2]);
            const hit = shapes.intersectTriangleRaw(ray, cur_tmax.*, mesh.p[v0], mesh.p[v1], mesh.p[v2]) orelse return false;
            if (g.alpha_tex_id >= 0 and alpha_fn != null) {
                const uv: Vec2 = if (mesh.uv) |uvs|
                    Vec2.init(
                        hit.b0 * uvs[v0].x + hit.b1 * uvs[v1].x + hit.b2 * uvs[v2].x,
                        hit.b0 * uvs[v0].y + hit.b1 * uvs[v1].y + hit.b2 * uvs[v2].y,
                    )
                else
                    Vec2.init(hit.b1 + hit.b2, hit.b2);
                const fi: i32 = if (mesh.face_indices) |fis| fis[ref.prim_id] else 0;
                if (!shapes.alphaTest(alpha_fn, alpha_ctx, g.alpha_tex_id, uv, fi, ray, hit.t, alpha_u)) {
                    return false;
                }
            }
            th = hit.t;
            if (out_si) |osi| {
                osi.* = shapes.triangleInteractionFromHit(mesh, @intCast(ref.prim_id), hit, ray.time, ray.d.neg());
            }
        },
        .blp => {
            const mesh = tbl.blpmeshes[g.shape_id];
            const base: usize = @as(usize, ref.prim_id) * 4;
            const v0: usize = @intCast(mesh.indices[base + 0]);
            const v1: usize = @intCast(mesh.indices[base + 1]);
            const v2: usize = @intCast(mesh.indices[base + 2]);
            const v3: usize = @intCast(mesh.indices[base + 3]);
            if (g.alpha_tex_id < 0 or alpha_fn == null) {
                if (any_hit) return shapes.blpIntersectP(mesh, @intCast(ref.prim_id), ray, cur_tmax.*);
                const res = shapes.blpIntersect(mesh, @intCast(ref.prim_id), ray, cur_tmax.*) orelse return false;
                th = res.t_hit;
                if (out_si) |osi| osi.* = res.intr;
            } else {
                var hits: [2]BlpHit = undefined;
                const nh = shapes.intersectBlpRawAll(ray, cur_tmax.*, mesh.p[v0], mesh.p[v1], mesh.p[v2], mesh.p[v3], &hits);
                var ok = false;
                const fi: i32 = if (mesh.face_indices) |fis| fis[ref.prim_id] else 0;
                for (0..@intCast(nh)) |k| {
                    const st: Vec2 = if (mesh.uv) |uvs|
                        Vec2.lerp(hits[k].uv.x, Vec2.lerp(hits[k].uv.y, uvs[v0], uvs[v2]), Vec2.lerp(hits[k].uv.y, uvs[v1], uvs[v3]))
                    else
                        hits[k].uv;
                    if (!shapes.alphaTest(alpha_fn, alpha_ctx, g.alpha_tex_id, st, fi, ray, hits[k].t, alpha_u)) {
                        continue;
                    }
                    th = hits[k].t;
                    if (out_si) |osi| {
                        osi.* = shapes.blpInteractionFromHit(mesh, @intCast(ref.prim_id), hits[k].uv, ray.time, ray.d.neg());
                    }
                    ok = true;
                    break;
                }
                if (!ok) return false;
            }
        },
        .curve => {
            const hc_idx = ref.prim_id;
            const hc = &tbl.hot_curves[hc_idx];
            const rib: ?*const CurveRibbonData = if (hc.curveType() == .ribbon and tbl.curve_ribbons.len > 0 and tbl.hot_curve_ribbon_idx.len > 0)
                &tbl.curve_ribbons[tbl.hot_curve_ribbon_idx[hc_idx]]
            else
                null;
            const xf = &tbl.curve_xforms[g.shape_id];
            var ch: CurveHit = .{};
            if (!hc.intersectRaw(
                rib,
                g.alpha_tex_id,
                xf,
                cur_tmax.*,
                alpha_fn,
                alpha_ctx,
                ray,
                alpha_u,
                if (out_si != null) &ch else null,
            )) return false;
            th = if (out_si != null) ch.t else cur_tmax.*;
            if (out_si) |osi| osi.* = hc.fillSi(&ch, xf, ray);
        },
        .instance => {
            const inst = &tbl.hot_instances[ref.prim_id];
            const ir = transformHotInstanceRay(tbl.anim_xforms, inst, ray, cur_tmax.*);
            if (!(ir.tmax_obj > 0.0)) return false;
            if (out_si == null) {
                return inst.blas.intersectP(ir.obj_ray, ir.tmax_obj, alpha_fn, alpha_ctx, alpha_u);
            }
            const inst_hit = inst.blas.intersect(ir.obj_ray, ir.tmax_obj, alpha_fn, alpha_ctx, alpha_u) orelse return false;
            cur_tmax.* = Transform.restoreRayParameter(inst_hit.t_hit, ir.dt);
            const osi = out_si.?;
            osi.* = ir.xf.applySurfaceInteraction(&inst_hit.si);
            shapes.roundHitBounds(&osi.p, &osi.p_err);
            applyInstanceOverrides(osi, inst);
            return true;
        },
    }

    cur_tmax.* = th;
    if (out_si) |osi| applyGroupMeta(osi, g, ref.prim_id);
    return true;
}

inline fn bvhPrimTables(bvh: *const BVH) PrimTables {
    return .{
        .groups = bvh.groups,
        .trimeshes = bvh.trimeshes,
        .blpmeshes = bvh.blpmeshes,
        .spheres = bvh.spheres,
        .cylinders = bvh.cylinders,
        .disks = bvh.disks,
        .curve_xforms = bvh.curve_xforms,
        .hot_curves = bvh.hot_curves,
        .hot_curve_ribbon_idx = bvh.hot_curve_ribbon_idx,
        .curve_ribbons = bvh.curve_ribbons,
        .hot_instances = bvh.hot_instances,
        .anim_xforms = bvh.anim_xforms,
    };
}

fn intersectHotBlpOne(
    bvh: *const BVH,
    q: *const HotBLP,
    ray: Ray,
    cur_tmax: *Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    out_hit: ?*BlpHit,
) bool {
    if (q.alpha_tex_id < 0 or alpha_fn == null) {
        if (out_hit) |oh| {
            const h = shapes.intersectBlpRaw(ray, cur_tmax.*, q.p00, q.p10, q.p01, q.p11) orelse return false;
            oh.* = h;
            cur_tmax.* = h.t;
            return true;
        }
        return shapes.intersectBlpRawP(ray, cur_tmax.*, q.p00, q.p10, q.p01, q.p11);
    }
    var hits: [2]BlpHit = undefined;
    const nh = shapes.intersectBlpRawAll(ray, cur_tmax.*, q.p00, q.p10, q.p01, q.p11, &hits);
    const g = &bvh.groups[q.group_id];
    const mesh = bvh.blpmeshes[g.shape_id];
    for (0..@intCast(nh)) |k| {
        var st = hits[k].uv;
        if (mesh.uv) |uvs| {
            const base: usize = @as(usize, q.local_patch) * 4;
            st = Vec2.lerp(
                st.x,
                Vec2.lerp(st.y, uvs[@intCast(mesh.indices[base + 0])], uvs[@intCast(mesh.indices[base + 2])]),
                Vec2.lerp(st.y, uvs[@intCast(mesh.indices[base + 1])], uvs[@intCast(mesh.indices[base + 3])]),
            );
        }
        if (!shapes.alphaTest(alpha_fn, alpha_ctx, q.alpha_tex_id, st, q.face_index, ray, hits[k].t, alpha_u)) {
            continue;
        }
        cur_tmax.* = hits[k].t;
        if (out_hit) |oh| oh.* = hits[k];
        return true;
    }
    return false;
}

// ============================================================================
// 10. CWBVH8 Traversal (Closest Hit & Early-Exit Shadow)
// ============================================================================

const BVHStackItem = struct {
    idx: u32,
    kind: LeafKind,
    meta: u8,
    t_min: Float,
};

const BVHStackItemP = struct {
    idx: u32,
    kind: LeafKind,
    meta: u8,
};

inline fn prefetchBvhChild(bvh: *const BVH, idx: u32, kind: LeafKind) void {
    switch (kind) {
        .interior => @prefetch(&bvh.nodes[idx], .{ .rw = .read, .locality = 3, .cache = .data }),
        .tri8 => {
            const p: [*]const u8 = @ptrCast(&bvh.tri8_verts[idx]);
            @prefetch(p, .{ .rw = .read, .locality = 1, .cache = .data });
            @prefetch(p + 64, .{ .rw = .read, .locality = 1, .cache = .data });
        },
        .curve => @prefetch(&bvh.hot_curves[idx], .{ .rw = .read, .locality = 1, .cache = .data }),
        else => {},
    }
}

fn growStack(comptime T: type, stk: *[]T, heap_stk: *?[]T, sp: usize) void {
    @branchHint(.cold);
    const ncap = stk.len * 2;
    const nb = mem.gpa.alloc(T, ncap) catch @panic("BVH traversal stack OOM");
    @memcpy(nb[0..sp], stk.*[0..sp]);
    if (heap_stk.*) |old| mem.gpa.free(old);
    heap_stk.* = nb;
    stk.* = nb;
}

fn bvhLeafCurveClosest(
    bvh: *const BVH,
    cur_idx: u32,
    cur_kind: LeafKind,
    cur_meta: u8,
    ray: *const Ray,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    cur_tmax: *Float,
    hit: *BVHCompactHit,
) void {
    var first = cur_idx;
    var count: u32 = cur_meta;
    if (cur_kind == .curve_multi) {
        first = bvh.multi_leaves[cur_idx].first;
        count = bvh.multi_leaves[cur_idx].count;
    }
    const has_ribbons = bvh.curve_ribbons.len > 0 and bvh.hot_curve_ribbon_idx.len > 0;
    for (0..count) |k| {
        const hc_idx = first + @as(u32, @intCast(k));
        const hc = &bvh.hot_curves[hc_idx];
        const rib: ?*const CurveRibbonData = if (has_ribbons and hc.curveType() == .ribbon)
            &bvh.curve_ribbons[bvh.hot_curve_ribbon_idx[hc_idx]]
        else
            null;
        const alpha_tex_id: i32 = if (hc.hasAlpha()) bvh.groups[hc.group()].alpha_tex_id else -1;
        var ch: CurveHit = .{};
        if (hc.intersectRaw(
            rib,
            alpha_tex_id,
            &bvh.curve_xforms[bvh.groups[hc.group()].shape_id],
            cur_tmax.*,
            alpha_fn,
            alpha_ctx,
            ray.*,
            alpha_u,
            &ch,
        )) {
            cur_tmax.* = ch.t;
            hit.kind = .curve;
            hit.curve_hit = ch;
            hit.curve_idx = hc_idx;
        }
    }
}

fn bvhLeafExtClosest(
    bvh: *const BVH,
    cur_idx: u32,
    cur_kind: LeafKind,
    cur_meta: u8,
    ray: *const Ray,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    cur_tmax: *Float,
    hit: *BVHCompactHit,
    out_si: *SurfaceInteraction,
) void {
    switch (cur_kind) {
        .blp, .blp_multi => {
            var first = cur_idx;
            var count: u32 = cur_meta;
            if (cur_kind == .blp_multi) {
                first = bvh.multi_leaves[cur_idx].first;
                count = bvh.multi_leaves[cur_idx].count;
            }
            // A coplanar patch can round its distance below the current hit.
            // Test the exact binary leaf once, before visiting any of its patches.
            if (hit.kind != .none) {
                const box = if (cur_kind == .blp_multi)
                    bvh.multi_leaves[cur_idx].bounds
                else
                    blpLeafBounds(bvh.hot_blps[first..][0..count]);
                if (!binaryLeafHit(box, ray.*, cur_tmax.*, false)) return;
            }
            for (0..count) |k| {
                const idx = first + @as(u32, @intCast(k));
                var bh: BlpHit = .{};
                if (intersectHotBlpOne(bvh, &bvh.hot_blps[idx], ray.*, cur_tmax, alpha_fn, alpha_ctx, alpha_u, &bh)) {
                    hit.kind = .blp;
                    hit.blp_hit = bh;
                    hit.blp_idx = idx;
                }
            }
        },
        .instance, .instance_multi => {
            var first = cur_idx;
            var count: u32 = cur_meta;
            if (cur_kind == .instance_multi) {
                first = bvh.multi_leaves[cur_idx].first;
                count = bvh.multi_leaves[cur_idx].count;
            }
            // A quantized box can admit a coplanar instance whose local hit
            // rounds below the current distance. Check the original leaf once
            // in render space, keeping the first hit and same-leaf ties intact.
            if (hit.kind != .none) {
                const box = if (cur_kind == .instance_multi)
                    bvh.multi_leaves[cur_idx].bounds
                else
                    bvh.hot_instances[first].leaf_bounds;
                if (!binaryLeafHit(box, ray.*, cur_tmax.*, false)) return;
            }
            for (0..count) |k| {
                const inst = &bvh.hot_instances[first + @as(u32, @intCast(k))];
                const ir = transformHotInstanceRay(bvh.anim_xforms, inst, ray.*, cur_tmax.*);
                if (!(ir.tmax_obj > 0.0)) continue;
                if (inst.blas.intersect(ir.obj_ray, ir.tmax_obj, alpha_fn, alpha_ctx, alpha_u)) |inst_hit| {
                    cur_tmax.* = Transform.restoreRayParameter(inst_hit.t_hit, ir.dt);
                    hit.kind = .materialized;
                    out_si.* = ir.xf.applySurfaceInteraction(&inst_hit.si);
                    shapes.roundHitBounds(&out_si.p, &out_si.p_err);
                    applyInstanceOverrides(out_si, inst);
                }
            }
        },
        .generic => {
            const ml = bvh.multi_leaves[cur_idx];
            const tbl = bvhPrimTables(bvh);
            for (0..ml.count) |k| {
                var gen_si: SurfaceInteraction = undefined;
                if (intersectGenericPrim(tbl, bvh.generic_refs[ml.first + @as(u32, @intCast(k))], ray.*, cur_tmax, alpha_fn, alpha_ctx, alpha_u, false, &gen_si)) {
                    hit.kind = .materialized;
                    out_si.* = gen_si;
                }
            }
        },
        else => {},
    }
}

/// Both opaque and alpha winners identify the exact triangle used by traversal.
/// Supports Vertex Drop (`!mesh.hasPositions()`): reconstructs `p0, p1, p2` from `Tri8`.
inline fn finishTriangle(
    bvh: *const BVH,
    hit: *const BVHCompactHit,
    ray: *const Ray,
    out_si: *SurfaceInteraction,
    blk: *const Tri8,
    gid: u32,
    tid: u32,
) void {
    const g = &bvh.groups[gid];
    const mesh = bvh.trimeshes[g.shape_id];
    if (mesh.hasPositions()) {
        out_si.* = shapes.triangleInteractionFromHit(mesh, @intCast(tid), hit.tri_hit, ray.time, ray.d.neg());
    } else {
        const lane: usize = hit.tri_lane;
        const p0 = Vec3.init(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        const p1 = Vec3.init(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        const p2 = Vec3.init(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        out_si.* = shapes.triangleInteractionFromVertices(mesh, @intCast(tid), p0, p1, p2, hit.tri_hit, ray.time, ray.d.neg());
    }
    applyGroupMeta(out_si, g, tid);
}

fn bvhMaterializeOther(bvh: *const BVH, hit: *const BVHCompactHit, ray: *const Ray, out_si: *SurfaceInteraction) void {
    switch (hit.kind) {
        .alpha => {
            const am = &bvh.alpha_meta[hit.tri_block];
            const lane: usize = hit.tri_lane;
            finishTriangle(bvh, hit, ray, out_si, &bvh.alpha_verts[hit.tri_block], am.group_id[lane], am.local_tri[lane]);
        },
        .curve => {
            const hc = &bvh.hot_curves[hit.curve_idx];
            out_si.* = hc.fillSi(&hit.curve_hit, &bvh.curve_xforms[bvh.groups[hc.group()].shape_id], ray.*);
            applyGroupMeta(out_si, &bvh.groups[hc.group()], hit.curve_idx);
        },
        .blp => {
            const q = &bvh.hot_blps[hit.blp_idx];
            const g = &bvh.groups[q.group_id];
            out_si.* = shapes.blpInteractionFromHit(bvh.blpmeshes[g.shape_id], @intCast(q.local_patch), hit.blp_hit.uv, ray.time, ray.d.neg());
            applyGroupMeta(out_si, g, q.local_patch);
        },
        else => {},
    }
}

inline fn bvhFinishHit(bvh: *const BVH, hit: *const BVHCompactHit, ray: *const Ray, out_si: *SurfaceInteraction) void {
    if (hit.kind == .tri) {
        const meta = &bvh.tri8_meta[hit.tri_block];
        const gid = meta.group_id[hit.tri_lane];
        const tid = meta.local_tri[hit.tri_lane];
        finishTriangle(bvh, hit, ray, out_si, &bvh.tri8_verts[hit.tri_block], gid, tid);
    } else if (hit.kind != .materialized) {
        bvhMaterializeOther(bvh, hit, ray, out_si);
    }
}

inline fn negativeBit(x: Float) u32 {
    const I = if (types.float_as_double) i64 else i32;
    return @intFromBool(@as(I, @bitCast(x)) < 0);
}

inline fn rayOctant(ray: Ray) u32 {
    return negativeBit(ray.d.x) | (negativeBit(ray.d.y) << 1) | (negativeBit(ray.d.z) << 2);
}

// Store one nibble per rank. The top bit marks a live slot, including slot 0.
inline fn orderedSlots(node: *const CWBVH8Node, mask_in: u32, octant: u32) u32 {
    var mask = mask_in;
    if (mask & (mask - 1) == 0) return 8 | @as(u32, @ctz(mask));
    const v = node.visit[if (octant < 4) octant else 7 - octant];
    var ranks = @as(u32, v[0]) | (@as(u32, v[1]) << 8) | (@as(u32, v[2]) << 16);
    if (ranks == 0) ranks = 0xfac688;
    if (octant >= 4) ranks = ~ranks;
    var order: u32 = 0;
    while (mask != 0) : (mask &= mask - 1) {
        const slot: u32 = @ctz(mask);
        const rank = (ranks >> @intCast(3 * slot)) & 7;
        order |= (slot | 8) << @intCast(4 * rank);
    }
    return order;
}

inline fn popSlot(order: *u32) usize {
    const shift: u5 = @intCast(@ctz(order.*) & ~@as(u6, 3));
    const slot = (order.* >> shift) & 7;
    order.* &= ~(@as(u32, 15) << shift);
    return slot;
}

// Recover the original leaves in traversal order, with a byte of lane
// bits per leaf. Primitives in a leaf always stay in their original order.
fn packetLeaves(bits: *u32, octant: u32, lane: *u32) u64 {
    const code = bits.*;
    if (code & 1 == 0 or code & 7 == 7) {
        const count: u32 = if (code & 1 == 0) 1 else if (code & 8 == 0) 2 else 3 + ((code >> 4) & 7);
        bits.* >>= if (count == 1) @as(u5, 1) else if (count == 2) @as(u5, 4) else @as(u5, 7);
        const mask = ((@as(u32, 1) << @intCast(count)) - 1) << @intCast(lane.*);
        lane.* += count;
        return mask;
    }
    bits.* >>= 3;
    var a = packetLeaves(bits, octant, lane);
    var b = packetLeaves(bits, octant, lane);
    if ((octant >> @intCast((code >> 1) & 3)) & 1 != 0) std.mem.swap(u64, &a, &b);
    const shift: u6 = @intCast(64 - (@clz(a) & ~@as(u7, 7)));
    return a | (b << shift);
}

inline fn binaryLeafHit(box: Bounds3, ray: Ray, t_max: Float, initial: bool) bool {
    const limit = if (initial) vm.nextFloatUp(t_max) else t_max;
    const interval = boundsIntersectRayRange(box, ray, limit) orelse return false;
    return interval.t0 < limit and interval.t1 > 0;
}

fn blpLeafBounds(patches: []const HotBLP) Bounds3 {
    var box = Bounds3.empty();
    for (patches) |q| {
        box = box.unionBox(Bounds3.init(q.p00, q.p01));
        box = box.unionBox(Bounds3.init(q.p10, q.p11));
    }
    return box;
}

inline fn triPoint(p: *const [3][8]Float, i: usize) Vec3 {
    return Vec3.init(p[0][i], p[1][i], p[2][i]);
}

inline fn triangleLeafBounds(blk: *const Tri8, group: u32) Bounds3 {
    var box = Bounds3.empty();
    var mask = group;
    while (mask != 0) : (mask &= mask - 1) {
        const i: usize = @ctz(mask);
        box = box.unionPt(triPoint(&blk.p0, i));
        box = box.unionPt(triPoint(&blk.p1, i));
        box = box.unionPt(triPoint(&blk.p2, i));
    }
    return box;
}

fn removeDegenerate(blk: *const Tri8, cand: u32) u32 {
    var keep = cand;
    var mask = cand;
    while (mask != 0) : (mask &= mask - 1) {
        const i: u5 = @intCast(@ctz(mask));
        const p0 = triPoint(&blk.p0, i);
        const p1 = triPoint(&blk.p1, i);
        const p2 = triPoint(&blk.p2, i);
        if (Vec3.directionCross(p2.sub(p0), p1.sub(p0)).lenSq() == 0) keep &= ~(@as(u32, 1) << i);
    }
    return keep;
}

inline fn candidateGroups(code: u32, ray: Ray, mask: u32, blk_cnt: u32) u64 {
    if (blk_cnt != 1) return mask;
    if (code == 0) return 1;
    var lane: u32 = 0;
    var bits = code;
    return packetLeaves(&bits, rayOctant(ray), &lane);
}

inline fn bvhDispatchLeafClosest(
    bvh: *const BVH,
    cur_idx: u32,
    cur_kind: LeafKind,
    cur_meta: u8,
    rctx: *const BVHRayTriCtx,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    cur_tmax: *Float,
    hit: *BVHCompactHit,
    out_si: *SurfaceInteraction,
) void {
    const kind_u = @backingInt(cur_kind);
    if (kind_u >= @backingInt(LeafKind.tri8) and kind_u <= @backingInt(LeafKind.alpha8_multi)) {
        const is_alpha = kind_u >= @backingInt(LeafKind.alpha8);
        const verts: []const Tri8 = if (is_alpha) bvh.alpha_verts else bvh.tri8_verts;
        var blk_idx = cur_idx;
        var blk_cnt: u32 = 1;
        var last_cnt: u8 = cur_meta;
        if ((kind_u & 1) != 0) {
            const ml = bvh.multi_leaves[cur_idx];
            blk_idx = ml.first;
            blk_cnt = ml.count;
            last_cnt = ml.last_block_count;
            if (!binaryLeafHit(ml.bounds, rctx.ray, cur_tmax.*, hit.kind == .none)) return;
        }
        for (0..blk_cnt) |b_off| {
            const bi = blk_idx + @as(u32, @intCast(b_off));
            const blk = &verts[bi];
            if (b_off + 1 < blk_cnt) {
                const np: [*]const u8 = @ptrCast(&verts[bi + 1]);
                @prefetch(np, .{ .rw = .read, .locality = 1, .cache = .data });
                @prefetch(np + 64, .{ .rw = .read, .locality = 1, .cache = .data });
            }
            const cnt: usize = if (b_off + 1 == blk_cnt) last_cnt else 8;
            var e0: Float8 = undefined;
            var e1: Float8 = undefined;
            var e2: Float8 = undefined;
            var cand = testTri8Edges(blk, cnt, &rctx.rp, &e0, &e1, &e2);
            if (cand == 0) continue;
            const code = if (is_alpha) bvh.alpha_order[bi] else bvh.tri8_order[bi];
            if (code & packet_degenerate != 0) cand = removeDegenerate(blk, cand);
            var groups = candidateGroups(code, rctx.ray, cand, blk_cnt);
            while (groups != 0 and cand != 0) : (groups >>= 8) {
                const group: u32 = @as(u8, @truncate(groups));
                var lanes = group & cand;
                if (lanes == 0) continue;
                cand &= ~group;
                if (blk_cnt == 1 and !binaryLeafHit(triangleLeafBounds(blk, group), rctx.ray, cur_tmax.*, hit.kind == .none)) continue;
                // Interleave scalar edge fallbacks with regular lanes in primitive order.
                const zero = v8Splat(0);
                const edge = v8Movemask((e0 == zero) | (e1 == zero) | (e2 == zero));
                while (lanes != 0) {
                    const batch = if (edge & lanes != 0) lanes & (0 -% lanes) else lanes;
                    if (!is_alpha) {
                        tri8ClosestTail(blk, batch, e0, e1, e2, rctx, cur_tmax, hit, bi);
                    } else {
                        alphaTri8ClosestTail(blk, &bvh.alpha_meta[bi], batch, e0, e1, e2, rctx, alpha_fn, alpha_ctx, alpha_u, cur_tmax, hit, bi);
                    }
                    lanes &= ~batch;
                }
            }
        }
    } else if (cur_kind == .curve or cur_kind == .curve_multi) {
        bvhLeafCurveClosest(bvh, cur_idx, cur_kind, cur_meta, &rctx.ray, alpha_fn, alpha_ctx, alpha_u, cur_tmax, hit);
    } else if (kind_u >= @backingInt(LeafKind.blp)) {
        bvhLeafExtClosest(bvh, cur_idx, cur_kind, cur_meta, &rctx.ray, alpha_fn, alpha_ctx, alpha_u, cur_tmax, hit, out_si);
    }
}

const NodeOffsets = struct {
    nx: usize,
    fx: usize,
    ny: usize,
    fy: usize,
    nz: usize,
    fz: usize,
};

inline fn nodeSlabOffsets(neg_x: bool, neg_y: bool, neg_z: bool) NodeOffsets {
    if (types.float_as_double) {
        return .{
            .nx = if (neg_x) @offsetOf(CWBVH8Node, "bmax_x") else @offsetOf(CWBVH8Node, "bmin_x"),
            .fx = if (neg_x) @offsetOf(CWBVH8Node, "bmin_x") else @offsetOf(CWBVH8Node, "bmax_x"),
            .ny = if (neg_y) @offsetOf(CWBVH8Node, "bmax_y") else @offsetOf(CWBVH8Node, "bmin_y"),
            .fy = if (neg_y) @offsetOf(CWBVH8Node, "bmin_y") else @offsetOf(CWBVH8Node, "bmax_y"),
            .nz = if (neg_z) @offsetOf(CWBVH8Node, "bmax_z") else @offsetOf(CWBVH8Node, "bmin_z"),
            .fz = if (neg_z) @offsetOf(CWBVH8Node, "bmin_z") else @offsetOf(CWBVH8Node, "bmax_z"),
        };
    } else {
        return .{
            .nx = if (neg_x) @offsetOf(CWBVH8Node, "qmax_x") else @offsetOf(CWBVH8Node, "qmin_x"),
            .fx = if (neg_x) @offsetOf(CWBVH8Node, "qmin_x") else @offsetOf(CWBVH8Node, "qmax_x"),
            .ny = if (neg_y) @offsetOf(CWBVH8Node, "qmax_y") else @offsetOf(CWBVH8Node, "qmin_y"),
            .fy = if (neg_y) @offsetOf(CWBVH8Node, "qmin_y") else @offsetOf(CWBVH8Node, "qmax_y"),
            .nz = if (neg_z) @offsetOf(CWBVH8Node, "qmax_z") else @offsetOf(CWBVH8Node, "qmin_z"),
            .fz = if (neg_z) @offsetOf(CWBVH8Node, "qmin_z") else @offsetOf(CWBVH8Node, "qmax_z"),
        };
    }
}

/// Stackless fast path for leaf-only wide roots (small aggregates & small BLASes).
fn bvhIntersectLeafOnlyRoot(
    bvh: *const BVH,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
) ?HitInfo {
    var rctx = BVHRayTriCtx{ .ray = ray };
    const inv_d4 = bvhPrepRayInvAndTri(ray, bvh.has_tri8, &rctx.rp);
    const neg_x = inv_d4[0] < 0.0;
    const neg_y = inv_d4[1] < 0.0;
    const neg_z = inv_d4[2] < 0.0;
    const use_fast_slab = m.cfFabs(inv_d4[0]) < 1e18 and m.cfFabs(inv_d4[1]) < 1e18 and m.cfFabs(inv_d4[2]) < 1e18;
    const ray_o4 = Float4{ ray.o.x, ray.o.y, ray.o.z, 0.0 };
    const node = &bvh.nodes[0];

    var tmin_v: Float8 = undefined;
    const hit_mask: u32 = if (use_fast_slab) blk: {
        const off = nodeSlabOffsets(neg_x, neg_y, neg_z);
        break :blk evalCwbvh8NodeFast(node, ray_o4, inv_d4, off.nx, off.fx, off.ny, off.fy, off.nz, off.fz, t_max, &tmin_v);
    } else evalCwbvh8NodeSlow(node, ray, t_max, &tmin_v);
    if (hit_mask == 0) return null;

    const tmin_arr: [8]Float = tmin_v;
    var hit = BVHCompactHit{};
    var out_si = SurfaceInteraction{};
    var cur_tmax = t_max;

    var order = orderedSlots(node, hit_mask, rayOctant(ray));
    while (order != 0) {
        const ln = popSlot(&order);
        if (tmin_arr[ln] > cur_tmax) continue;
        bvhDispatchLeafClosest(bvh, node.leaf_idx[ln], node.leaf_kind[ln], node.meta[ln], &rctx, alpha_fn, alpha_ctx, alpha_u, &cur_tmax, &hit, &out_si);
    }

    if (hit.kind == .none) return null;
    bvhFinishHit(bvh, &hit, &rctx.ray, &out_si);
    return .{ .si = out_si, .t_hit = cur_tmax };
}

fn bvhIntersectImpl(
    bvh: *const BVH,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
) ?HitInfo {
    if (bvh.nodes.len == 0 or !(t_max > 0.0) or ray.o.hasNan() or ray.d.hasNan() or (ray.d.x == 0 and ray.d.y == 0 and ray.d.z == 0)) {
        return null;
    }

    if (bvh.root_leaf_only) {
        return bvhIntersectLeafOnlyRoot(bvh, ray, t_max, alpha_fn, alpha_ctx, alpha_u);
    }

    var rctx = BVHRayTriCtx{ .ray = ray };
    const inv_d4 = bvhPrepRayInvAndTri(ray, bvh.has_tri8, &rctx.rp);
    const neg_x = inv_d4[0] < 0.0;
    const neg_y = inv_d4[1] < 0.0;
    const neg_z = inv_d4[2] < 0.0;
    const use_fast_slab = m.cfFabs(inv_d4[0]) < 1e18 and m.cfFabs(inv_d4[1]) < 1e18 and m.cfFabs(inv_d4[2]) < 1e18;
    const ray_o4 = Float4{ ray.o.x, ray.o.y, ray.o.z, 0.0 };
    const off = nodeSlabOffsets(neg_x, neg_y, neg_z);

    var stack_buf: [128]BVHStackItem = undefined;
    var stk: []BVHStackItem = &stack_buf;
    var heap_stk: ?[]BVHStackItem = null;
    defer if (heap_stk) |hs| mem.gpa.free(hs);
    var sp: usize = 0;

    var hit = BVHCompactHit{};
    var out_si = SurfaceInteraction{};
    var cur_tmax = t_max;

    var cur_idx: u32 = 0;
    var cur_kind: LeafKind = .interior;
    var cur_meta: u8 = 0;

    while (true) {
        if (cur_kind == .interior) {
            const node = &bvh.nodes[cur_idx];
            var tmin_v: Float8 = undefined;
            const hit_mask: u32 = if (use_fast_slab)
                evalCwbvh8NodeFast(node, ray_o4, inv_d4, off.nx, off.fx, off.ny, off.fy, off.nz, off.fz, cur_tmax, &tmin_v)
            else
                evalCwbvh8NodeSlow(node, rctx.ray, cur_tmax, &tmin_v);

            if (hit_mask != 0) {
                var order = orderedSlots(node, hit_mask, rayOctant(ray));
                const first = popSlot(&order);
                cur_idx = node.leaf_idx[first];
                cur_kind = node.leaf_kind[first];
                cur_meta = node.meta[first];
                if (order != 0) {
                    prefetchBvhChild(bvh, cur_idx, cur_kind);
                    if (sp > stk.len - 8) growStack(BVHStackItem, &stk, &heap_stk, sp);
                    const tmin_arr: [8]Float = tmin_v;
                    // Push the remaining children in reverse rank order.
                    while (order != 0) {
                        const shift: u5 = @intCast(28 - (@clz(order) & ~@as(u6, 3)));
                        const slot = (order >> shift) & 7;
                        order &= ~(@as(u32, 15) << shift);
                        stk[sp] = .{ .idx = node.leaf_idx[slot], .kind = node.leaf_kind[slot], .meta = node.meta[slot], .t_min = tmin_arr[slot] };
                        sp += 1;
                    }
                }
                continue;
            }
        } else {
            bvhDispatchLeafClosest(bvh, cur_idx, cur_kind, cur_meta, &rctx, alpha_fn, alpha_ctx, alpha_u, &cur_tmax, &hit, &out_si);
        }

        // Pop next unpruned stack entry
        var found = false;
        while (sp > 0) {
            sp -= 1;
            const next = stk[sp];
            if (next.t_min <= cur_tmax) {
                cur_idx = next.idx;
                cur_kind = next.kind;
                cur_meta = next.meta;
                found = true;
                break;
            }
        }
        if (!found) break;
    }

    if (hit.kind == .none) return null;
    bvhFinishHit(bvh, &hit, &rctx.ray, &out_si);
    return .{ .si = out_si, .t_hit = cur_tmax };
}

fn bvhLeafExtAny(
    bvh: *const BVH,
    cur_idx: u32,
    cur_kind: LeafKind,
    cur_meta: u8,
    ray: *const Ray,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    t_max: Float,
) bool {
    switch (cur_kind) {
        .curve, .curve_multi => {
            var first = cur_idx;
            var count: u32 = cur_meta;
            if (cur_kind == .curve_multi) {
                first = bvh.multi_leaves[cur_idx].first;
                count = bvh.multi_leaves[cur_idx].count;
            }
            const has_ribbons = bvh.curve_ribbons.len > 0 and bvh.hot_curve_ribbon_idx.len > 0;
            for (0..count) |k| {
                const hc_idx = first + @as(u32, @intCast(k));
                const hc = &bvh.hot_curves[hc_idx];
                const rib: ?*const CurveRibbonData = if (has_ribbons and hc.curveType() == .ribbon)
                    &bvh.curve_ribbons[bvh.hot_curve_ribbon_idx[hc_idx]]
                else
                    null;
                const alpha_tex_id: i32 = if (hc.hasAlpha()) bvh.groups[hc.group()].alpha_tex_id else -1;
                if (hc.intersectRaw(rib, alpha_tex_id, &bvh.curve_xforms[bvh.groups[hc.group()].shape_id], t_max, alpha_fn, alpha_ctx, ray.*, alpha_u, null)) {
                    return true;
                }
            }
            return false;
        },
        .blp, .blp_multi => {
            var first = cur_idx;
            var count: u32 = cur_meta;
            if (cur_kind == .blp_multi) {
                first = bvh.multi_leaves[cur_idx].first;
                count = bvh.multi_leaves[cur_idx].count;
            }
            for (0..count) |k| {
                var tl = t_max;
                if (intersectHotBlpOne(bvh, &bvh.hot_blps[first + @as(u32, @intCast(k))], ray.*, &tl, alpha_fn, alpha_ctx, alpha_u, null)) {
                    return true;
                }
            }
            return false;
        },
        .instance, .instance_multi => {
            var first = cur_idx;
            var count: u32 = cur_meta;
            if (cur_kind == .instance_multi) {
                first = bvh.multi_leaves[cur_idx].first;
                count = bvh.multi_leaves[cur_idx].count;
            }
            for (0..count) |k| {
                const inst = &bvh.hot_instances[first + @as(u32, @intCast(k))];
                const ir = transformHotInstanceRay(bvh.anim_xforms, inst, ray.*, t_max);
                if (ir.tmax_obj > 0.0 and inst.blas.intersectP(ir.obj_ray, ir.tmax_obj, alpha_fn, alpha_ctx, alpha_u)) {
                    return true;
                }
            }
            return false;
        },
        .generic => {
            const ml = bvh.multi_leaves[cur_idx];
            const tbl = bvhPrimTables(bvh);
            for (0..ml.count) |k| {
                var tl = t_max;
                if (intersectGenericPrim(tbl, bvh.generic_refs[ml.first + @as(u32, @intCast(k))], ray.*, &tl, alpha_fn, alpha_ctx, alpha_u, true, null)) {
                    return true;
                }
            }
            return false;
        },
        else => return false,
    }
}

inline fn bvhDispatchLeafAny(
    bvh: *const BVH,
    cur_idx: u32,
    cur_kind: LeafKind,
    cur_meta: u8,
    rctx: *const BVHRayTriCtx,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
    t_max: Float,
) bool {
    const kind_u = @backingInt(cur_kind);
    if (kind_u >= @backingInt(LeafKind.tri8) and kind_u <= @backingInt(LeafKind.alpha8_multi)) {
        const is_alpha = kind_u >= @backingInt(LeafKind.alpha8);
        const verts: []const Tri8 = if (is_alpha) bvh.alpha_verts else bvh.tri8_verts;
        var blk_idx = cur_idx;
        var blk_cnt: u32 = 1;
        var last_cnt: u8 = cur_meta;
        if ((kind_u & 1) != 0) {
            const ml = bvh.multi_leaves[cur_idx];
            blk_idx = ml.first;
            blk_cnt = ml.count;
            last_cnt = ml.last_block_count;
            if (!binaryLeafHit(ml.bounds, rctx.ray, t_max, true)) return false;
        }
        for (0..blk_cnt) |b_off| {
            const bi = blk_idx + @as(u32, @intCast(b_off));
            const blk = &verts[bi];
            if (b_off + 1 < blk_cnt) {
                const np: [*]const u8 = @ptrCast(&verts[bi + 1]);
                @prefetch(np, .{ .rw = .read, .locality = 1, .cache = .data });
                @prefetch(np + 64, .{ .rw = .read, .locality = 1, .cache = .data });
            }
            const cnt: usize = if (b_off + 1 == blk_cnt) last_cnt else 8;
            var e0: Float8 = undefined;
            var e1: Float8 = undefined;
            var e2: Float8 = undefined;
            var cand = testTri8Edges(blk, cnt, &rctx.rp, &e0, &e1, &e2);
            if (cand == 0) continue;
            const code = if (is_alpha) bvh.alpha_order[bi] else bvh.tri8_order[bi];
            if (code & packet_degenerate != 0) cand = removeDegenerate(blk, cand);
            var groups = candidateGroups(code, rctx.ray, cand, blk_cnt);
            while (groups != 0 and cand != 0) : (groups >>= 8) {
                const group: u32 = @as(u8, @truncate(groups));
                const lanes = group & cand;
                if (lanes == 0) continue;
                cand &= ~group;
                if (blk_cnt == 1 and !binaryLeafHit(triangleLeafBounds(blk, group), rctx.ray, t_max, true)) continue;
                if (!is_alpha) {
                    if (tri8AnyTail(blk, lanes, e0, e1, e2, rctx, t_max)) return true;
                } else {
                    if (alphaTri8AnyTail(blk, &bvh.alpha_meta[bi], lanes, e0, e1, e2, rctx, alpha_fn, alpha_ctx, alpha_u, t_max)) return true;
                }
            }
        }
        return false;
    }
    return bvhLeafExtAny(bvh, cur_idx, cur_kind, cur_meta, &rctx.ray, alpha_fn, alpha_ctx, alpha_u, t_max);
}

fn bvhIntersectPLeafOnlyRoot(
    bvh: *const BVH,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
) bool {
    var rctx = BVHRayTriCtx{ .ray = ray };
    const inv_d4 = bvhPrepRayInvAndTri(ray, bvh.has_tri8, &rctx.rp);
    const neg_x = inv_d4[0] < 0.0;
    const neg_y = inv_d4[1] < 0.0;
    const neg_z = inv_d4[2] < 0.0;
    const use_fast_slab = m.cfFabs(inv_d4[0]) < 1e18 and m.cfFabs(inv_d4[1]) < 1e18 and m.cfFabs(inv_d4[2]) < 1e18;
    const ray_o4 = Float4{ ray.o.x, ray.o.y, ray.o.z, 0.0 };
    const node = &bvh.nodes[0];

    var hit_mask: u32 = if (use_fast_slab) blk: {
        const off = nodeSlabOffsets(neg_x, neg_y, neg_z);
        break :blk evalCwbvh8NodeFast(node, ray_o4, inv_d4, off.nx, off.fx, off.ny, off.fy, off.nz, off.fz, t_max, null);
    } else evalCwbvh8NodeSlow(node, ray, t_max, null);
    if (hit_mask == 0) return false;

    while (hit_mask != 0) {
        const ln: usize = @ctz(hit_mask);
        hit_mask &= hit_mask - 1;
        if (bvhDispatchLeafAny(bvh, node.leaf_idx[ln], node.leaf_kind[ln], node.meta[ln], &rctx, alpha_fn, alpha_ctx, alpha_u, t_max)) {
            return true;
        }
    }
    return false;
}

fn bvhIntersectPImpl(
    bvh: *const BVH,
    ray: Ray,
    t_max: Float,
    alpha_fn: ?AlphaEvalFn,
    alpha_ctx: ?*anyopaque,
    alpha_u: Float,
) bool {
    if (bvh.nodes.len == 0 or !(t_max > 0.0) or ray.o.hasNan() or ray.d.hasNan() or (ray.d.x == 0 and ray.d.y == 0 and ray.d.z == 0)) {
        return false;
    }

    if (bvh.root_leaf_only) {
        return bvhIntersectPLeafOnlyRoot(bvh, ray, t_max, alpha_fn, alpha_ctx, alpha_u);
    }

    var rctx = BVHRayTriCtx{ .ray = ray };
    const inv_d4 = bvhPrepRayInvAndTri(ray, bvh.has_tri8, &rctx.rp);
    const neg_x = inv_d4[0] < 0.0;
    const neg_y = inv_d4[1] < 0.0;
    const neg_z = inv_d4[2] < 0.0;
    const use_fast_slab = m.cfFabs(inv_d4[0]) < 1e18 and m.cfFabs(inv_d4[1]) < 1e18 and m.cfFabs(inv_d4[2]) < 1e18;
    const ray_o4 = Float4{ ray.o.x, ray.o.y, ray.o.z, 0.0 };
    const off = nodeSlabOffsets(neg_x, neg_y, neg_z);

    var stack_buf: [128]BVHStackItemP = undefined;
    var stk: []BVHStackItemP = &stack_buf;
    var heap_stk: ?[]BVHStackItemP = null;
    defer if (heap_stk) |hs| mem.gpa.free(hs);
    var sp: usize = 0;

    var cur_idx: u32 = 0;
    var cur_kind: LeafKind = .interior;
    var cur_meta: u8 = 0;

    while (true) {
        if (cur_kind == .interior) {
            const node = &bvh.nodes[cur_idx];
            var hit_mask: u32 = if (use_fast_slab)
                evalCwbvh8NodeFast(node, ray_o4, inv_d4, off.nx, off.fx, off.ny, off.fy, off.nz, off.fz, t_max, null)
            else
                evalCwbvh8NodeSlow(node, rctx.ray, t_max, null);

            if (hit_mask != 0) {
                const lane0: usize = @ctz(hit_mask);
                hit_mask &= hit_mask - 1;
                cur_idx = node.leaf_idx[lane0];
                cur_kind = node.leaf_kind[lane0];
                cur_meta = node.meta[lane0];
                if (hit_mask != 0) {
                    prefetchBvhChild(bvh, cur_idx, cur_kind);
                    if (sp > stk.len - 8) growStack(BVHStackItemP, &stk, &heap_stk, sp);
                    while (hit_mask != 0) {
                        const lane: usize = @ctz(hit_mask);
                        hit_mask &= hit_mask - 1;
                        stk[sp] = .{ .idx = node.leaf_idx[lane], .kind = node.leaf_kind[lane], .meta = node.meta[lane] };
                        sp += 1;
                    }
                }
                continue;
            }
        } else {
            if (bvhDispatchLeafAny(bvh, cur_idx, cur_kind, cur_meta, &rctx, alpha_fn, alpha_ctx, alpha_u, t_max)) {
                return true;
            }
        }

        if (sp == 0) break;
        sp -= 1;
        const next = stk[sp];
        cur_idx = next.idx;
        cur_kind = next.kind;
        cur_meta = next.meta;
    }
    return false;
}

// ============================================================================
// 11. KdTree Accelerator (Exact pbrt-v4 SAH Surface-Area Sweep-Line KdTree)
// ============================================================================

pub const KdTreeOptions = struct {
    isect_cost: i32 = 5,
    traversal_cost: i32 = 1,
    empty_bonus: Float = 0.5,
    max_prims: u32 = 1,
    max_depth: i32 = -1, // <= 0 => round(8 + 1.3 * log2Int(n_prims))
};

pub const KdTreeNode = extern struct {
    payload: extern union {
        split: Float,
        one_prim: u32,
        prim_indices_offset: u32,
    } = .{ .one_prim = 0 },
    flags: u32 = 3, // low 2 bits: 0/1/2 = split axis, 3 = leaf; upper 30 bits = n_prims or above_child

    pub inline fn isLeaf(self: *const KdTreeNode) bool {
        return (self.flags & 3) == 3;
    }
    pub inline fn splitAxis(self: *const KdTreeNode) i32 {
        return @intCast(self.flags & 3);
    }
    pub inline fn nPrimitives(self: *const KdTreeNode) u32 {
        return self.flags >> 2;
    }
    pub inline fn aboveChild(self: *const KdTreeNode) u32 {
        return self.flags >> 2;
    }
    pub inline fn splitPos(self: *const KdTreeNode) Float {
        return self.payload.split;
    }
};

const KdEdgeType = enum(u8) {
    start = 0,
    end = 1,
};

const KdBoundEdge = struct {
    t: Float = 0,
    prim_num: u32 = 0,
    edge_type: KdEdgeType = .start,

    fn lessThan(_: void, a: KdBoundEdge, b: KdBoundEdge) bool {
        if (a.t != b.t) return a.t < b.t;
        return @backingInt(a.edge_type) < @backingInt(b.edge_type);
    }
};

const KdTreeBuildState = struct {
    allocator: std.mem.Allocator,
    opts: KdTreeOptions,
    all_prim_bounds: []const Bounds3,
    nodes: std.ArrayList(KdTreeNode) = .empty,
    prim_indices: std.ArrayList(u32) = .empty,
    edges: [3][]KdBoundEdge,

    fn initLeaf(self: *KdTreeBuildState, node_num: usize, prim_nums: []const u32) !void {
        const node = &self.nodes.items[node_num];
        node.flags = 3 | (@as(u32, @intCast(prim_nums.len)) << 2);
        if (prim_nums.len == 0) {
            node.payload = .{ .one_prim = 0 };
        } else if (prim_nums.len == 1) {
            node.payload = .{ .one_prim = prim_nums[0] };
        } else {
            node.payload = .{ .prim_indices_offset = @intCast(self.prim_indices.items.len) };
            try self.prim_indices.appendSlice(self.allocator, prim_nums);
        }
    }

    fn buildTree(
        self: *KdTreeBuildState,
        node_num: usize,
        node_bounds: Bounds3,
        prim_nums: []const u32,
        depth: i32,
        prims0: []u32,
        prims1: []u32,
        bad_refines_in: i32,
    ) !void {
        std.debug.assert(node_num == self.nodes.items.len);
        try self.nodes.append(self.allocator, .{});

        const n_prims = prim_nums.len;
        const total_sa = node_bounds.surfaceArea();
        if (n_prims <= self.opts.max_prims or depth <= 0 or !(total_sa > 0.0)) {
            try self.initLeaf(node_num, prim_nums);
            return;
        }

        var best_axis: i32 = -1;
        var best_offset: usize = 0;
        var best_cost: Float = types.inf;
        const leaf_cost: Float = @as(Float, @floatFromInt(self.opts.isect_cost)) * @as(Float, @floatFromInt(n_prims));
        const inv_total_sa: Float = 1.0 / total_sa;
        const d = node_bounds.diagonal();

        var axis: i32 = node_bounds.maxDim();
        var retries: i32 = 0;
        while (true) {
            const ax_u: usize = @intCast(axis);
            const axis_edges = self.edges[ax_u][0 .. 2 * n_prims];
            for (0..n_prims) |idx| {
                const pn = prim_nums[idx];
                const pb = self.all_prim_bounds[pn];
                axis_edges[2 * idx] = .{ .t = pb.pmin.comp(axis), .prim_num = pn, .edge_type = .start };
                axis_edges[2 * idx + 1] = .{ .t = pb.pmax.comp(axis), .prim_num = pn, .edge_type = .end };
            }
            Order(KdBoundEdge, void, KdBoundEdge.lessThan).sort(axis_edges, {});

            var n_below: usize = 0;
            var n_above: usize = n_prims;
            const other0: i32 = @mod(axis + 1, 3);
            const other1: i32 = @mod(axis + 2, 3);
            const d0 = d.comp(other0);
            const d1 = d.comp(other1);
            const d0_d1 = d0 * d1;
            const d0_plus_d1 = d0 + d1;
            const b_lo = node_bounds.pmin.comp(axis);
            const b_hi = node_bounds.pmax.comp(axis);

            for (0..2 * n_prims) |idx| {
                if (axis_edges[idx].edge_type == .end) n_above -= 1;
                const edge_t = axis_edges[idx].t;
                if (edge_t > b_lo and edge_t < b_hi) {
                    const below_sa = 2.0 * (d0_d1 + (edge_t - b_lo) * d0_plus_d1);
                    const above_sa = 2.0 * (d0_d1 + (b_hi - edge_t) * d0_plus_d1);
                    const p_below = below_sa * inv_total_sa;
                    const p_above = above_sa * inv_total_sa;
                    const eb: Float = if (n_above == 0 or n_below == 0) self.opts.empty_bonus else 0.0;
                    const cost = @as(Float, @floatFromInt(self.opts.traversal_cost)) +
                        @as(Float, @floatFromInt(self.opts.isect_cost)) * (1.0 - eb) *
                            (p_below * @as(Float, @floatFromInt(n_below)) + p_above * @as(Float, @floatFromInt(n_above)));
                    if (cost < best_cost) {
                        best_cost = cost;
                        best_axis = axis;
                        best_offset = idx;
                    }
                }
                if (axis_edges[idx].edge_type == .start) n_below += 1;
            }

            if (best_axis == -1 and retries < 2) {
                retries += 1;
                axis = @mod(axis + 1, 3);
                continue;
            }
            break;
        }

        var bad_refines = bad_refines_in;
        if (best_cost > leaf_cost) bad_refines += 1;
        if ((best_cost > 4.0 * leaf_cost and n_prims < 16) or best_axis == -1 or bad_refines == 3) {
            try self.initLeaf(node_num, prim_nums);
            return;
        }

        const best_ax_u: usize = @intCast(best_axis);
        const best_edges = self.edges[best_ax_u][0 .. 2 * n_prims];
        var n0: usize = 0;
        var n1: usize = 0;
        for (0..best_offset) |idx| {
            if (best_edges[idx].edge_type == .start) {
                prims0[n0] = best_edges[idx].prim_num;
                n0 += 1;
            }
        }
        for (best_offset + 1..2 * n_prims) |idx| {
            if (best_edges[idx].edge_type == .end) {
                prims1[n1] = best_edges[idx].prim_num;
                n1 += 1;
            }
        }

        const t_split = best_edges[best_offset].t;
        var bounds0 = node_bounds;
        var bounds1 = node_bounds;
        bounds0.pmax.setComp(best_axis, t_split);
        bounds1.pmin.setComp(best_axis, t_split);

        try self.buildTree(node_num + 1, bounds0, prims0[0..n0], depth - 1, prims0, prims1[n1..], bad_refines);
        const above_child: u32 = @intCast(self.nodes.items.len);
        self.nodes.items[node_num] = .{
            .payload = .{ .split = t_split },
            .flags = @as(u32, @intCast(best_axis)) | (above_child << 2),
        };
        try self.buildTree(above_child, bounds1, prims1[0..n1], depth - 1, prims0, prims1[n1..], bad_refines);
    }
};

fn boundsIntersectRayRange(b: Bounds3, ray: Ray, t_max_in: Float) ?struct { t0: Float, t1: Float } {
    var t0: Float = 0.0;
    var t1: Float = t_max_in;
    const pad: Float = 1.0 + 2.0 * vm.gamma(3);
    inline for (0..3) |axis| {
        const o = ray.o.comp(@intCast(axis));
        const d = ray.d.comp(@intCast(axis));
        const bmin = b.pmin.comp(@intCast(axis));
        const bmax = b.pmax.comp(@intCast(axis));
        if (d == 0.0) {
            if (o < bmin or o > bmax) return null;
        } else {
            const inv = 1.0 / d;
            var t_near = slabDistance(bmin - o, d, inv);
            var t_far = slabDistance(bmax - o, d, inv);
            if (t_near > t_far) {
                const tmp = t_near;
                t_near = t_far;
                t_far = tmp;
            }
            t_far *= pad;
            if (t_near > t0) t0 = t_near;
            if (t_far < t1) t1 = t_far;
            if (!(t0 <= t1)) return null;
        }
    }
    return .{ .t0 = t0, .t1 = t1 };
}

pub const KdTreeBSSRDFProbeCtx = struct {
    kdtree: *const KdTree,
    target_material_id: i32,
    time: Float = 0.0,
    alpha_fn: ?AlphaEvalFn = null,
    alpha_ctx: ?*anyopaque = null,
    alpha_u: Float = shapes.alpha_u_hash,
};

pub const KdTree = struct {
    nodes: []KdTreeNode = &.{},
    prim_indices: []u32 = &.{},
    prim_refs: []PrimRef = &.{},
    world_bounds: Bounds3 = Bounds3.empty(),

    groups: []ShapeGroup = &.{},
    trimeshes: []*const TriangleMesh = &.{},
    blpmeshes: []*const BilinearPatchMesh = &.{},
    spheres: []Sphere = &.{},
    cylinders: []Cylinder = &.{},
    disks: []Disk = &.{},

    curve_xforms: []Transform = &.{},
    hot_curves: []align(64) HotCurve = &.{},
    hot_curve_ribbon_idx: []u32 = &.{},
    curve_ribbons: []CurveRibbonData = &.{},
    hot_instances: []align(64) HotInstance = &.{},
    anim_xforms: []AnimatedTransform = &.{},

    pub fn deinit(self: *KdTree, allocator: std.mem.Allocator) void {
        if (self.nodes.len > 0) allocator.free(self.nodes);
        if (self.prim_indices.len > 0) allocator.free(self.prim_indices);
        if (self.prim_refs.len > 0) allocator.free(self.prim_refs);
        if (self.curve_xforms.len > 0) allocator.free(self.curve_xforms);
        if (self.groups.len > 0) allocator.free(self.groups);
        if (self.trimeshes.len > 0) allocator.free(self.trimeshes);
        if (self.blpmeshes.len > 0) allocator.free(self.blpmeshes);
        if (self.spheres.len > 0) allocator.free(self.spheres);
        if (self.cylinders.len > 0) allocator.free(self.cylinders);
        if (self.disks.len > 0) allocator.free(self.disks);
        if (self.hot_curves.len > 0) mem.freeAligned64(allocator, self.hot_curves);
        if (self.hot_curve_ribbon_idx.len > 0) allocator.free(self.hot_curve_ribbon_idx);
        if (self.curve_ribbons.len > 0) allocator.free(self.curve_ribbons);
        if (self.hot_instances.len > 0) mem.freeAligned64(allocator, self.hot_instances);
        if (self.anim_xforms.len > 0) allocator.free(self.anim_xforms);
        self.* = .{};
    }

    pub inline fn bounds(self: *const KdTree) Bounds3 {
        return self.world_bounds;
    }

    pub inline fn isEmpty(self: *const KdTree) bool {
        return self.nodes.len == 0;
    }

    inline fn primTables(self: *const KdTree) PrimTables {
        return .{
            .groups = self.groups,
            .trimeshes = self.trimeshes,
            .blpmeshes = self.blpmeshes,
            .spheres = self.spheres,
            .cylinders = self.cylinders,
            .disks = self.disks,
            .curve_xforms = self.curve_xforms,
            .hot_curves = self.hot_curves,
            .hot_curve_ribbon_idx = self.hot_curve_ribbon_idx,
            .curve_ribbons = self.curve_ribbons,
            .hot_instances = self.hot_instances,
            .anim_xforms = self.anim_xforms,
        };
    }

    pub fn intersect(
        self: *const KdTree,
        ray: Ray,
        t_max_in: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
    ) ?HitInfo {
        if (self.nodes.len == 0 or !(t_max_in > 0.0) or ray.o.hasNan() or ray.d.hasNan() or (ray.d.x == 0 and ray.d.y == 0 and ray.d.z == 0)) {
            return null;
        }
        const range = boundsIntersectRayRange(self.world_bounds, ray, t_max_in) orelse return null;
        var t_min = range.t0;
        var t_max = range.t1;
        var ray_t_max = t_max_in;

        const inv_dir = [3]Float{
            if (ray.d.x != 0.0) (1.0 / ray.d.x) else types.inf,
            if (ray.d.y != 0.0) (1.0 / ray.d.y) else types.inf,
            if (ray.d.z != 0.0) (1.0 / ray.d.z) else types.inf,
        };

        const Todo = struct { node_idx: u32, t_min: Float, t_max: Float };
        var stack_buf: [64]Todo = undefined;
        var stk: []Todo = &stack_buf;
        var heap_stk: ?[]Todo = null;
        defer if (heap_stk) |hs| mem.gpa.free(hs);
        var sp: usize = 0;

        const tbl = self.primTables();
        var hit_si = SurfaceInteraction{};
        var has_hit = false;
        var node_idx: u32 = 0;

        while (true) {
            const node = &self.nodes[node_idx];
            if (!node.isLeaf()) {
                const axis = node.splitAxis();
                const ax_u: usize = @intCast(axis);
                const split_pos = node.splitPos();
                const ro = ray.o.comp(axis);
                const rd = ray.d.comp(axis);

                const below_first = (ro < split_pos) or (ro == split_pos and rd <= 0.0);
                const first_child: u32 = if (below_first) (node_idx + 1) else node.aboveChild();
                const second_child: u32 = if (below_first) node.aboveChild() else (node_idx + 1);

                if (rd == 0.0) {
                    if (ro == split_pos) {
                        if (sp >= stk.len) growStack(Todo, &stk, &heap_stk, sp);
                        stk[sp] = .{ .node_idx = second_child, .t_min = t_min, .t_max = t_max };
                        sp += 1;
                    }
                    node_idx = first_child;
                } else {
                    const t_split = slabDistance(split_pos - ro, rd, inv_dir[ax_u]);
                    if (t_split > t_max or t_split <= 0.0) {
                        node_idx = first_child;
                    } else if (t_split < t_min) {
                        node_idx = second_child;
                    } else {
                        if (sp >= stk.len) growStack(Todo, &stk, &heap_stk, sp);
                        stk[sp] = .{ .node_idx = second_child, .t_min = t_split, .t_max = t_max };
                        sp += 1;
                        node_idx = first_child;
                        t_max = t_split;
                    }
                }
            } else {
                const n_prims = node.nPrimitives();
                if (n_prims == 1) {
                    var cand_si: SurfaceInteraction = undefined;
                    if (intersectGenericPrim(tbl, self.prim_refs[node.payload.one_prim], ray, &ray_t_max, alpha_fn, alpha_ctx, alpha_u, false, &cand_si)) {
                        hit_si = cand_si;
                        has_hit = true;
                    }
                } else if (n_prims > 1) {
                    const off = node.payload.prim_indices_offset;
                    for (0..n_prims) |k| {
                        const pid = self.prim_indices[off + @as(u32, @intCast(k))];
                        var cand_si: SurfaceInteraction = undefined;
                        if (intersectGenericPrim(tbl, self.prim_refs[pid], ray, &ray_t_max, alpha_fn, alpha_ctx, alpha_u, false, &cand_si)) {
                            hit_si = cand_si;
                            has_hit = true;
                        }
                    }
                }

                // A ray on a split plane visits overlapping sibling intervals.
                // A pruned subtree can precede a nearer sibling on the stack.
                while (sp > 0 and ray_t_max < stk[sp - 1].t_min) sp -= 1;
                if (sp == 0) break;
                sp -= 1;
                node_idx = stk[sp].node_idx;
                t_min = stk[sp].t_min;
                t_max = stk[sp].t_max;
            }
        }
        if (!has_hit) return null;
        return .{ .si = hit_si, .t_hit = ray_t_max };
    }

    pub fn intersectP(
        self: *const KdTree,
        ray: Ray,
        t_max_in: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
    ) bool {
        if (self.nodes.len == 0 or !(t_max_in > 0.0) or ray.o.hasNan() or ray.d.hasNan() or (ray.d.x == 0 and ray.d.y == 0 and ray.d.z == 0)) {
            return false;
        }
        const range = boundsIntersectRayRange(self.world_bounds, ray, t_max_in) orelse return false;
        var t_min = range.t0;
        var t_max = range.t1;

        const inv_dir = [3]Float{
            if (ray.d.x != 0.0) (1.0 / ray.d.x) else types.inf,
            if (ray.d.y != 0.0) (1.0 / ray.d.y) else types.inf,
            if (ray.d.z != 0.0) (1.0 / ray.d.z) else types.inf,
        };

        const Todo = struct { node_idx: u32, t_min: Float, t_max: Float };
        var stack_buf: [64]Todo = undefined;
        var stk: []Todo = &stack_buf;
        var heap_stk: ?[]Todo = null;
        defer if (heap_stk) |hs| mem.gpa.free(hs);
        var sp: usize = 0;

        const tbl = self.primTables();
        var node_idx: u32 = 0;

        while (true) {
            const node = &self.nodes[node_idx];
            if (node.isLeaf()) {
                const n_prims = node.nPrimitives();
                if (n_prims == 1) {
                    var tl = t_max_in;
                    if (intersectGenericPrim(tbl, self.prim_refs[node.payload.one_prim], ray, &tl, alpha_fn, alpha_ctx, alpha_u, true, null)) {
                        return true;
                    }
                } else if (n_prims > 1) {
                    const off = node.payload.prim_indices_offset;
                    for (0..n_prims) |k| {
                        const pid = self.prim_indices[off + @as(u32, @intCast(k))];
                        var tl = t_max_in;
                        if (intersectGenericPrim(tbl, self.prim_refs[pid], ray, &tl, alpha_fn, alpha_ctx, alpha_u, true, null)) {
                            return true;
                        }
                    }
                }
                if (sp == 0) break;
                sp -= 1;
                node_idx = stk[sp].node_idx;
                t_min = stk[sp].t_min;
                t_max = stk[sp].t_max;
            } else {
                const axis = node.splitAxis();
                const ax_u: usize = @intCast(axis);
                const split_pos = node.splitPos();
                const ro = ray.o.comp(axis);
                const rd = ray.d.comp(axis);

                const below_first = (ro < split_pos) or (ro == split_pos and rd <= 0.0);
                const first_child: u32 = if (below_first) (node_idx + 1) else node.aboveChild();
                const second_child: u32 = if (below_first) node.aboveChild() else (node_idx + 1);

                if (rd == 0.0) {
                    if (ro == split_pos) {
                        if (sp >= stk.len) growStack(Todo, &stk, &heap_stk, sp);
                        stk[sp] = .{ .node_idx = second_child, .t_min = t_min, .t_max = t_max };
                        sp += 1;
                    }
                    node_idx = first_child;
                } else {
                    const t_split = slabDistance(split_pos - ro, rd, inv_dir[ax_u]);
                    if (t_split > t_max or t_split <= 0.0) {
                        node_idx = first_child;
                    } else if (t_split < t_min) {
                        node_idx = second_child;
                    } else {
                        if (sp >= stk.len) growStack(Todo, &stk, &heap_stk, sp);
                        stk[sp] = .{ .node_idx = second_child, .t_min = t_split, .t_max = t_max };
                        sp += 1;
                        node_idx = first_child;
                        t_max = t_split;
                    }
                }
            }
        }
        return false;
    }

    pub fn intersectProbe(
        self: *const KdTree,
        p0: Vec3,
        p1: Vec3,
        time: Float,
        filter_mat_id: i32,
        seed: u64,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
        out_hit: ?*BSSRDFProbeHit,
    ) u64 {
        var rng = PbrtRNG.init(seed, vm.mixBits(seed));
        var count: u64 = 0;
        const ray = Ray.init(p0, p1.sub(p0), time, -1);
        const maybe = self.intersectProbeWithRng(ray, 1.0, filter_mat_id, &rng, alpha_fn, alpha_ctx, alpha_u, &count);
        if (maybe) |h| {
            if (out_hit) |oh| oh.* = h;
        }
        return count;
    }

    pub fn intersectProbeWithRng(
        self: *const KdTree,
        ray: Ray,
        t_max: Float,
        filter_mat_id: i32,
        rng: *PbrtRNG,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
        out_count: ?*u64,
    ) ?BSSRDFProbeHit {
        if (out_count) |oc| oc.* = 0;
        if (self.nodes.len == 0 or !(t_max > 0.0)) return null;

        const p0 = ray.o;
        const p1 = ray.at(t_max);
        const seg_d = p1.sub(p0);
        const seg_len_sq = seg_d.lenSq();
        if (!(seg_len_sq > 0.0)) return null;

        var cur_o = p0;
        var cur_d = seg_d;
        var total_hits: u64 = 0;
        var selected: BSSRDFProbeHit = .{};
        var has_selected = false;

        var guard: u32 = 0;
        while (guard < 4096) : (guard += 1) {
            if (cur_d.x == 0.0 and cur_d.y == 0.0 and cur_d.z == 0.0) break;

            const r = Ray.init(cur_o, cur_d, ray.time, -1);
            const hit = self.intersect(r, 1.0, alpha_fn, alpha_ctx, alpha_u) orelse break;
            const si = hit.si;

            if (si.material_id == filter_mat_id) {
                total_hits += 1;
                if (rng.nextFloat() < 1.0 / @as(Float, @floatFromInt(total_hits))) {
                    selected = .{
                        .p = si.p,
                        .p_err = si.p_err,
                        .n = si.n,
                        .ns = si.shading.n,
                        .dpdu = si.dpdu,
                        .dpdv = si.dpdv,
                        .dpdus = si.shading.dpdu,
                        .dpdvs = si.shading.dpdv,
                        .t = Vec3.dot(si.p.sub(p0), seg_d) / seg_len_sq,
                    };
                    has_selected = true;
                }
            }

            cur_d = p1.sub(si.p);
            cur_o = vm.offsetRayOrigin(si.p, si.p_err, si.n, cur_d);
        }
        if (out_count) |oc| oc.* = total_hits;
        return if (has_selected) selected else null;
    }

    pub fn probeBssrdf(
        ctx_opaque: ?*anyopaque,
        p0: Vec3,
        p1: Vec3,
        hit: *BSSRDFProbeHit,
        seed: u64,
    ) u64 {
        const ctx: *const KdTreeBSSRDFProbeCtx = @ptrCast(@alignCast(ctx_opaque orelse return 0));
        return ctx.kdtree.intersectProbe(
            p0,
            p1,
            ctx.time,
            ctx.target_material_id,
            seed,
            ctx.alpha_fn,
            ctx.alpha_ctx,
            ctx.alpha_u,
            hit,
        );
    }
};

fn kdTreeBuildImpl(b: *BVHBuilder, allocator: std.mem.Allocator, opts_in: KdTreeOptions, consume: bool) !KdTree {
    var out = KdTree{};
    errdefer out.deinit(allocator);

    const n_prims = b.prim_refs.items.len;
    if (n_prims == 0) {
        if (consume) b.deinit(allocator);
        return out;
    }

    // Compute per-primitive bounds & world bounds
    const prim_bounds = try allocator.alloc(Bounds3, n_prims);
    defer allocator.free(prim_bounds);
    var world = Bounds3.empty();
    for (0..n_prims) |idx| {
        const pb = builderPrimBounds(b, @intCast(idx));
        prim_bounds[idx] = pb;
        world = world.unionBox(pb);
    }
    out.world_bounds = world;

    var opts = opts_in;
    if (opts.max_depth <= 0) {
        const l2: Float = @floatFromInt(vm.log2Int(@intCast(@min(n_prims, std.math.maxInt(u32)))));
        opts.max_depth = @intFromFloat(m.cfRint(8.0 + 1.3 * l2));
    }
    if (opts.max_depth > 64) opts.max_depth = 64;
    if (opts.max_prims == 0) opts.max_prims = 1;

    // Pack curves & instances into runtime hot tables so KdTree supports all 7 primitive kinds
    var n_curves_packed: usize = 0;
    var n_ribbons: usize = 0;
    var n_insts: usize = 0;
    var n_anims: usize = 0;
    for (b.prim_refs.items) |ref| {
        const g = b.groups.items[ref.group_id];
        if (g.shape_kind == .curve) {
            n_curves_packed += 1;
            if (b.has_ribbon_curves and b.curves.items[ref.prim_id >> 6].type == .ribbon) n_ribbons += 1;
        } else if (g.shape_kind == .instance) {
            n_insts += 1;
            if (b.instances.items[g.shape_id].is_animated) n_anims += 1;
        }
    }

    if (n_curves_packed > 0) out.hot_curves = try mem.allocAligned64(HotCurve, allocator, n_curves_packed);
    if (n_ribbons > 0) {
        out.hot_curve_ribbon_idx = try allocator.alloc(u32, n_curves_packed);
        out.curve_ribbons = try allocator.alloc(CurveRibbonData, n_ribbons);
    }
    if (n_insts > 0) out.hot_instances = try mem.allocAligned64(HotInstance, allocator, n_insts);
    if (n_anims > 0) out.anim_xforms = try allocator.alloc(AnimatedTransform, n_anims);

    out.prim_refs = try allocator.alloc(PrimRef, n_prims);
    var c_cur: u32 = 0;
    var r_cur: u32 = 0;
    var i_cur: u32 = 0;
    var a_cur: u32 = 0;
    for (b.prim_refs.items, 0..) |ref, idx| {
        const g = b.groups.items[ref.group_id];
        var out_ref = ref;
        if (g.shape_kind == .curve) {
            const seg = b.curves.items[ref.prim_id >> 6].extractSubseg(ref.prim_id & 63);
            var rib_ptr: ?*CurveRibbonData = null;
            if (seg.type == .ribbon) {
                rib_ptr = &out.curve_ribbons[r_cur];
                out.hot_curve_ribbon_idx[c_cur] = r_cur;
                r_cur += 1;
            } else if (out.hot_curve_ribbon_idx.len > 0) {
                out.hot_curve_ribbon_idx[c_cur] = invalid_index;
            }
            seg.packHot(ref.group_id, g.alpha_tex_id >= 0, &out.hot_curves[c_cur], rib_ptr);
            out_ref.prim_id = c_cur;
            c_cur += 1;
        } else if (g.shape_kind == .instance) {
            fillHotInstance(&out.hot_instances[i_cur], &b.instances.items[g.shape_id], out.anim_xforms, &a_cur);
            out_ref.prim_id = i_cur;
            i_cur += 1;
        }
        out.prim_refs[idx] = out_ref;
    }

    // Allocate KdTree build scratch
    var edges: [3][]KdBoundEdge = undefined;
    edges[0] = try allocator.alloc(KdBoundEdge, 2 * n_prims);
    defer allocator.free(edges[0]);
    edges[1] = try allocator.alloc(KdBoundEdge, 2 * n_prims);
    defer allocator.free(edges[1]);
    edges[2] = try allocator.alloc(KdBoundEdge, 2 * n_prims);
    defer allocator.free(edges[2]);

    const prims0 = try allocator.alloc(u32, n_prims);
    defer allocator.free(prims0);
    const prims1 = try allocator.alloc(u32, @as(usize, @intCast(opts.max_depth + 1)) * n_prims);
    defer allocator.free(prims1);
    const init_prim_nums = try allocator.alloc(u32, n_prims);
    defer allocator.free(init_prim_nums);
    for (0..n_prims) |idx| init_prim_nums[idx] = @intCast(idx);

    var state = KdTreeBuildState{
        .allocator = allocator,
        .opts = opts,
        .all_prim_bounds = prim_bounds,
        .edges = edges,
    };
    errdefer {
        state.nodes.deinit(allocator);
        state.prim_indices.deinit(allocator);
    }

    try state.buildTree(0, world, init_prim_nums, opts.max_depth, prims0, prims1, 0);

    out.nodes = try state.nodes.toOwnedSlice(allocator);
    out.prim_indices = try state.prim_indices.toOwnedSlice(allocator);
    mem.adviseHugePages(out.nodes);

    if (consume) {
        out.groups = try b.groups.toOwnedSlice(allocator);
        out.curve_xforms = try b.curve_xforms.toOwnedSlice(allocator);
        out.trimeshes = try b.trimeshes.toOwnedSlice(allocator);
        out.blpmeshes = try b.blpmeshes.toOwnedSlice(allocator);
        out.spheres = try b.spheres.toOwnedSlice(allocator);
        out.cylinders = try b.cylinders.toOwnedSlice(allocator);
        out.disks = try b.disks.toOwnedSlice(allocator);
        b.prim_refs.deinit(allocator);
        b.curves.deinit(allocator);
        b.instances.deinit(allocator);
        b.* = .{};
    } else {
        if (b.groups.items.len > 0) out.groups = try allocator.dupe(ShapeGroup, b.groups.items);
        out.curve_xforms = try allocator.dupe(Transform, b.curve_xforms.items);
        if (b.trimeshes.items.len > 0) out.trimeshes = try allocator.dupe(*const TriangleMesh, b.trimeshes.items);
        if (b.blpmeshes.items.len > 0) out.blpmeshes = try allocator.dupe(*const BilinearPatchMesh, b.blpmeshes.items);
        if (b.spheres.items.len > 0) out.spheres = try allocator.dupe(Sphere, b.spheres.items);
        if (b.cylinders.items.len > 0) out.cylinders = try allocator.dupe(Cylinder, b.cylinders.items);
        if (b.disks.items.len > 0) out.disks = try allocator.dupe(Disk, b.disks.items);
    }
    return out;
}

// ============================================================================
// 12. Unified Accelerator Tagged Union (BVH / KdTree)
// ============================================================================

pub const AcceleratorKind = enum(u8) {
    bvh = 0,
    kdtree = 1,
};

pub const Accelerator = union(AcceleratorKind) {
    bvh: BVH,
    kdtree: KdTree,

    pub fn deinit(self: *Accelerator, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .bvh => |*b| b.deinit(allocator),
            .kdtree => |*k| k.deinit(allocator),
        }
    }

    pub inline fn bounds(self: *const Accelerator) Bounds3 {
        return switch (self.*) {
            .bvh => |*b| b.bounds(),
            .kdtree => |*k| k.bounds(),
        };
    }

    pub inline fn intersect(
        self: *const Accelerator,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
    ) ?HitInfo {
        return switch (self.*) {
            .bvh => |*b| b.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_u),
            .kdtree => |*k| k.intersect(ray, t_max, alpha_fn, alpha_ctx, alpha_u),
        };
    }

    pub inline fn intersectP(
        self: *const Accelerator,
        ray: Ray,
        t_max: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
    ) bool {
        return switch (self.*) {
            .bvh => |*b| b.intersectP(ray, t_max, alpha_fn, alpha_ctx, alpha_u),
            .kdtree => |*k| k.intersectP(ray, t_max, alpha_fn, alpha_ctx, alpha_u),
        };
    }

    pub inline fn intersectProbe(
        self: *const Accelerator,
        p0: Vec3,
        p1: Vec3,
        time: Float,
        filter_mat_id: i32,
        seed: u64,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
        alpha_u: Float,
        out_hit: ?*BSSRDFProbeHit,
    ) u64 {
        return switch (self.*) {
            .bvh => |*b| b.intersectProbe(p0, p1, time, filter_mat_id, seed, alpha_fn, alpha_ctx, alpha_u, out_hit),
            .kdtree => |*k| k.intersectProbe(p0, p1, time, filter_mat_id, seed, alpha_fn, alpha_ctx, alpha_u, out_hit),
        };
    }
};

// ============================================================================
// 13. Comprehensive Unit Tests (FP32 & FP64, Zero-Leak via std.testing.allocator)
// ============================================================================

fn makeRandomTriMesh(allocator: std.mem.Allocator, n_tris: usize, seed: u64) !TriangleMesh {
    var rng = PbrtRNG.init(seed, vm.mixBits(seed));
    const p = try allocator.alloc(Vec3, n_tris * 3);
    const uv = try allocator.alloc(Vec2, n_tris * 3);
    const indices = try allocator.alloc(i32, n_tris * 3);
    for (0..n_tris) |ti| {
        const cx = (rng.nextFloat() * 2.0 - 1.0) * 5.0;
        const cy = (rng.nextFloat() * 2.0 - 1.0) * 5.0;
        const cz = (rng.nextFloat() * 2.0 - 1.0) * 5.0;
        const center = Vec3.init(cx, cy, cz);
        const s: Float = 0.6;
        p[3 * ti + 0] = center.add(Vec3.init((rng.nextFloat() - 0.5) * s, (rng.nextFloat() - 0.5) * s, (rng.nextFloat() - 0.5) * s));
        p[3 * ti + 1] = center.add(Vec3.init((rng.nextFloat() - 0.5) * s, (rng.nextFloat() - 0.5) * s, (rng.nextFloat() - 0.5) * s));
        p[3 * ti + 2] = center.add(Vec3.init((rng.nextFloat() - 0.5) * s, (rng.nextFloat() - 0.5) * s, (rng.nextFloat() - 0.5) * s));
        uv[3 * ti + 0] = Vec2.init(0.0, 0.0);
        uv[3 * ti + 1] = Vec2.init(1.0, 0.0);
        uv[3 * ti + 2] = Vec2.init(0.0, 1.0);
        indices[3 * ti + 0] = @intCast(3 * ti + 0);
        indices[3 * ti + 1] = @intCast(3 * ti + 1);
        indices[3 * ti + 2] = @intCast(3 * ti + 2);
    }
    return .{
        .p = p,
        .uv = uv,
        .indices = indices,
        .n_verts = @intCast(n_tris * 3),
        .n_tris = @intCast(n_tris),
    };
}

fn bruteForceMeshHit(mesh: *const TriangleMesh, ray: Ray, t_max_in: Float) ?struct { t: Float, tri_idx: u32 } {
    var best_t = t_max_in;
    var best_tri: ?u32 = null;
    const nt: usize = @intCast(mesh.n_tris);
    for (0..nt) |ti| {
        const p0 = mesh.p[@intCast(mesh.indices[3 * ti + 0])];
        const p1 = mesh.p[@intCast(mesh.indices[3 * ti + 1])];
        const p2 = mesh.p[@intCast(mesh.indices[3 * ti + 2])];
        if (shapes.intersectTriangleRaw(ray, best_t, p0, p1, p2)) |th| {
            best_t = th.t;
            best_tri = @intCast(ti);
        }
    }
    if (best_tri) |bt| return .{ .t = best_t, .tri_idx = bt };
    return null;
}

test "SAH/Middle/Equal/HLBVH CWBVH8 + SIMD8 Tri8 vs brute-force reference and KdTree parity" {
    const t = std.testing;
    const alloc = t.allocator;

    var mesh = try makeRandomTriMesh(alloc, 250, 0x12345);
    defer mesh.deinit(alloc);

    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 7, -1, 1, 2, -1);

    const methods = [_]SplitMethod{ .sah, .middle, .equal, .hlbvh };
    var bvhs: [methods.len]BVH = undefined;
    for (methods, 0..) |method, mi| {
        bvhs[mi] = try builder.buildWithOptions(alloc, .{ .split_method = method });
    }
    defer for (&bvhs) |*b| b.deinit(alloc);

    var kdtree = try builder.buildKdTree(alloc, .{});
    defer kdtree.deinit(alloc);

    try t.expect(bvhs[0].has_tri8);
    try t.expect(bvhs[0].tri8_verts.len > 0);
    try t.expect(!kdtree.isEmpty());

    var rng = PbrtRNG.init(99, 777);
    var total_hits: usize = 0;
    const tol: Float = if (types.float_as_double) 1e-12 else 1e-5;
    for (0..600) |ri| {
        // Mix of axis-aligned rays (slow slab path), centroid-aimed rays (dense hits), and random rays
        const ray: Ray = if (ri % 20 == 0)
            Ray.init(Vec3.init((rng.nextFloat() * 2.0 - 1.0) * 4.0, (rng.nextFloat() * 2.0 - 1.0) * 4.0, -10.0), Vec3.init(0.0, 0.0, 1.0), 0.0, -1)
        else if (ri % 2 == 0) blk: {
            const ti: usize = @intCast(rng.nextU32Bounded(@intCast(mesh.n_tris)));
            const v0 = mesh.p[@intCast(mesh.indices[3 * ti + 0])];
            const v1 = mesh.p[@intCast(mesh.indices[3 * ti + 1])];
            const v2 = mesh.p[@intCast(mesh.indices[3 * ti + 2])];
            const centroid = v0.add(v1).add(v2).scale(1.0 / 3.0);
            const o = Vec3.init((rng.nextFloat() * 2.0 - 1.0) * 8.0, (rng.nextFloat() * 2.0 - 1.0) * 8.0, (rng.nextFloat() * 2.0 - 1.0) * 8.0);
            break :blk Ray.init(o, centroid.sub(o).norm(), 0.0, -1);
        } else blk: {
            const o = Vec3.init((rng.nextFloat() * 2.0 - 1.0) * 8.0, (rng.nextFloat() * 2.0 - 1.0) * 8.0, (rng.nextFloat() * 2.0 - 1.0) * 8.0);
            const target = Vec3.init((rng.nextFloat() * 2.0 - 1.0) * 4.0, (rng.nextFloat() * 2.0 - 1.0) * 4.0, (rng.nextFloat() * 2.0 - 1.0) * 4.0);
            break :blk Ray.init(o, target.sub(o).norm(), 0.0, -1);
        };
        const ref = bruteForceMeshHit(&mesh, ray, 50.0);

        for (&bvhs) |*bvh| {
            const hit = bvh.intersect(ray, 50.0, null, null, 0.0);
            const hit_p = bvh.intersectP(ray, 50.0, null, null, 0.0);
            try t.expectEqual(ref != null, hit != null);
            try t.expectEqual(ref != null, hit_p);
            if (ref) |r| {
                const h = hit.?;
                try t.expectApproxEqAbs(r.t, h.t_hit, tol);
                try t.expectEqual(@as(i32, 7), h.si.material_id);
                try t.expectEqual(@as(i32, 1), h.si.medium_inside);
                try t.expectEqual(@as(i32, 2), h.si.medium_outside);
            }
        }

        const kd_hit = kdtree.intersect(ray, 50.0, null, null, 0.0);
        const kd_hit_p = kdtree.intersectP(ray, 50.0, null, null, 0.0);
        try t.expectEqual(ref != null, kd_hit != null);
        try t.expectEqual(ref != null, kd_hit_p);
        if (ref) |r| {
            total_hits += 1;
            try t.expectApproxEqAbs(r.t, kd_hit.?.t_hit, tol);
            try t.expectEqual(@as(i32, 7), kd_hit.?.si.material_id);
        }
    }
    try t.expect(total_hits > 250);
}

test "shared diagonal follows v4 equal-count and kd-tree edge order" {
    const t = std.testing;
    const alloc = t.allocator;
    var p: [27]Vec3 = undefined;
    var idx: [27]i32 = undefined;
    var faces: [9]i32 = undefined;
    for (0..9) |i| {
        const x: Float = if (i < 2) 0 else @floatFromInt(i + 2);
        p[3 * i] = Vec3.init(x - 1, -1, 4);
        p[3 * i + 1] = Vec3.init(x + 1, if (i == 1) 1 else -1, 4);
        p[3 * i + 2] = Vec3.init(if (i == 0) 1 else if (i == 1) -1 else x, 1, 4);
        faces[i] = @intCast(i);
        for (0..3) |j| idx[3 * i + j] = @intCast(3 * i + j);
    }
    const ray = Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0, -1);
    for ([_]u32{ 4, 9 }) |n| {
        var mesh = TriangleMesh{ .p = p[0 .. n * 3], .indices = idx[0 .. n * 3], .face_indices = faces[0..n], .n_verts = @intCast(n * 3), .n_tris = @intCast(n) };
        var builder = BVHBuilder.init();
        defer builder.deinit(alloc);
        _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
        if (n == 4) {
            var tree = try builder.buildWithOptions(alloc, .{ .split_method = .equal, .max_prims_in_node = 1 });
            defer tree.deinit(alloc);
            const hit = tree.intersect(ray, types.inf, null, null, 0) orelse return error.TestUnexpectedResult;
            try t.expectEqual(@as(i32, 0), hit.si.face_index);
        } else {
            var tree = try builder.buildKdTree(alloc, .{});
            defer tree.deinit(alloc);
            const hit = tree.intersect(ray, types.inf, null, null, 0) orelse return error.TestUnexpectedResult;
            try t.expectEqual(@as(i32, 0), hit.si.face_index);
            try t.expect(tree.intersectP(ray, types.inf, null, null, 0));
            try t.expect(!tree.intersectP(ray, 3, null, null, 0));
        }
    }
}

test "HLBVH keeps stable cells and orders distinct treelets by the upper SAH" {
    const t = std.testing;
    const alloc = t.allocator;
    var indices = [_]i32{ 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    var faces = [_]i32{ 31, 41, 51 };
    var cell = [_]Vec3{
        Vec3.init(-1, -1, 4),    Vec3.init(1, -1, 4),    Vec3.init(0, 1, 4),
        Vec3.init(-0.75, -1, 4), Vec3.init(1.25, -1, 4), Vec3.init(0.25, 1, 4),
        Vec3.init(2047, -1, 4),  Vec3.init(2049, -1, 4), Vec3.init(2048, 1, 4),
    };
    // The upper split must use x even though the highest Morton bit uses y.
    var upper = [_]Vec3{
        Vec3.init(-2, -1, 4),   Vec3.init(1, -1, 4),   Vec3.init(-0.5, 1.5, 4),
        Vec3.init(-1, -1.5, 4), Vec3.init(2, -1.5, 4), Vec3.init(0.5, 1, 4),
    };
    for (0..4) |i| {
        const points: []Vec3 = if (i < 2) &cell else &upper;
        const n = points.len / 3;
        var mesh = TriangleMesh{
            .p = points,
            .indices = indices[0..points.len],
            .face_indices = faces[0..n],
            .n_verts = @intCast(points.len),
            .n_tris = @intCast(n),
        };
        var builder = BVHBuilder.init();
        defer builder.deinit(alloc);
        _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
        var tree = try builder.buildWithOptions(alloc, .{
            .split_method = if (i == 1) .sah else .hlbvh,
            .max_prims_in_node = if (i == 3) 255 else 1,
        });
        defer tree.deinit(alloc);
        const ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0, -1);
        const hit = tree.intersect(ray, types.inf, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(i32, if (i == 0) 41 else 31), hit.si.face_index);
    }
}

test "parallel Hoare swaps preserve coincident triangles in a leaf over 65535" {
    const t = std.testing;
    const alloc = t.allocator;
    const n = 65539;
    var p = [_]Vec3{
        Vec3.init(-1, -1, 4), Vec3.init(1, -1, 4),  Vec3.init(0, 1, 4),
        Vec3.init(9, -1, 4),  Vec3.init(11, -1, 4), Vec3.init(10, 1, 4),
    };
    const indices = try alloc.alloc(i32, 3 * n);
    defer alloc.free(indices);
    const faces = try alloc.alloc(i32, n);
    defer alloc.free(faces);
    for (0..n) |i| {
        const base: i32 = if (i == 1 or i == n - 1) 0 else 3;
        for (0..3) |j| indices[3 * i + j] = base + @as(i32, @intCast(j));
        faces[i] = @intCast(i);
    }
    var mesh = TriangleMesh{ .p = &p, .indices = indices, .face_indices = faces, .n_verts = 6, .n_tris = n };
    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
    const workers = thread.getNumThreads();
    defer thread.setNumThreads(workers);
    for ([_]usize{ 1, 4 }) |count| {
        thread.setNumThreads(count);
        for ([_]SplitMethod{ .sah, .hlbvh }) |method| {
            var bvh = try builder.buildWithOptions(alloc, .{ .split_method = method });
            defer bvh.deinit(alloc);
            for (0..2) |side| {
                const ray = Ray.init(Vec3.init(@floatFromInt(10 * side), 0, 0), Vec3.init(0, 0, 1), 0, -1);
                const hit = bvh.intersect(ray, types.inf, null, null, 0) orelse return error.TestUnexpectedResult;
                try t.expectEqual(@as(i32, @intCast(if (method == .hlbvh) n - 1 - side else 1 - side)), hit.si.face_index);
            }
        }
    }
}

test "coplanar patches keep the binary leaf interval" {
    const t = std.testing;
    const alloc = t.allocator;
    const alphaEval = struct {
        fn eval(_: ?*anyopaque, _: i32, _: Vec2, _: i32) Float {
            return 1;
        }
    }.eval;
    // The second patch rounds t below z in both precisions. Its leaf can
    // be entered at the initial limit, but not after another hit at z.
    const z: Float = 1.9;
    const ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0, -1);
    // Equal centers keep both patches in one leaf. Repeating the second
    // patch 256 times exercises the stored bounds of a large leaf.
    const Case = struct { x: Float, first_z: Float, count: usize, winner: i32 };
    for ([_]Case{
        .{ .x = 1, .first_z = z, .count = 2, .winner = 2 },
        .{ .x = 3, .first_z = z, .count = 2, .winner = 1 },
        .{ .x = 3, .first_z = z, .count = 257, .winner = 1 },
        .{ .x = 3, .first_z = 2, .count = 257, .winner = 2 },
    }) |c| {
        const x = c.x;
        const a = c.first_z;
        var p = [_]Vec3{
            Vec3.init(-1, -1, a), Vec3.init(1, -1, a), Vec3.init(-1, 1, a), Vec3.init(1, 1, a),
            Vec3.init(-1, -3, z), Vec3.init(x, -3, z), Vec3.init(-1, 3, z), Vec3.init(x, 3, z),
        };
        var idx: [4 * 257]i32 = undefined;
        var faces: [257]i32 = undefined;
        for (0..c.count) |i| {
            @memcpy(idx[4 * i ..][0..4], if (i == 0) &[_]i32{ 0, 1, 2, 3 } else &[_]i32{ 4, 5, 6, 7 });
            faces[i] = if (i == 0) 1 else 2;
        }
        var mesh = BilinearPatchMesh{
            .p = &p,
            .indices = idx[0 .. 4 * c.count],
            .face_indices = faces[0..c.count],
            .n_verts = 8,
            .n_patches = @intCast(c.count),
        };
        const second = shapes.intersectBlpRaw(ray, z, p[4], p[5], p[6], p[7]) orelse return error.TestUnexpectedResult;
        try t.expect(second.t < z);
        for ([_]i32{ -1, 0 }) |alpha| {
            var builder = BVHBuilder.init();
            defer builder.deinit(alloc);
            _ = try builder.addBlpmesh(alloc, &mesh, 7, -1, -1, -1, alpha);
            var bvh = try builder.build(alloc);
            defer bvh.deinit(alloc);
            if (c.count > 255) try t.expectEqual(@as(usize, 1), bvh.multi_leaves.len);
            const hit = bvh.intersect(ray, types.inf, alphaEval, null, 0) orelse return error.TestUnexpectedResult;
            try t.expectEqual(c.winner, hit.si.face_index);
            try t.expectEqual(if (c.winner == 1) z else second.t, hit.t_hit);
            const bounded = bvh.intersect(ray, z, alphaEval, null, 0) orelse return error.TestUnexpectedResult;
            try t.expectEqual(@as(i32, 2), bounded.si.face_index);
            try t.expectEqual(second.t, bounded.t_hit);
            try t.expect(bvh.intersectP(ray, z, alphaEval, null, 0));
        }

        // Put the same two surfaces in separate object definitions. A local
        // intersection must not bypass the parent leaf's distance limit.
        var parts = [_]BilinearPatchMesh{ mesh, mesh };
        var objects: [2]BVH = undefined;
        var built: usize = 0;
        defer for (objects[0..built]) |*obj| obj.deinit(alloc);
        var top = BVHBuilder.init();
        defer top.deinit(alloc);
        for (&parts, 0..) |*part, i| {
            part.indices = idx[4 * i ..][0..4];
            part.face_indices = faces[i..][0..1];
            part.n_patches = 1;
            var builder = BVHBuilder.init();
            defer builder.deinit(alloc);
            _ = try builder.addBlpmesh(alloc, part, 7, -1, -1, -1, -1);
            objects[i] = try builder.build(alloc);
            built += 1;
            const copies = if (i == 0) 1 else c.count - 1;
            for (0..copies) |_| _ = try top.addInstance(alloc, &.{ .blas = &objects[i] });
        }
        var tlas = try top.build(alloc);
        defer tlas.deinit(alloc);
        if (c.count > 255) try t.expectEqual(@as(usize, 1), tlas.multi_leaves.len);
        const hit = tlas.intersect(ray, types.inf, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(c.winner, hit.si.face_index);
        try t.expectEqual(if (c.winner == 1) z else second.t, hit.t_hit);
        const bounded = tlas.intersect(ray, z, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(i32, 2), bounded.si.face_index);
        try t.expectEqual(second.t, bounded.t_hit);
        try t.expect(tlas.intersectP(ray, z, null, null, 0));
    }
}

test "rounded triangle distance updates the limit within one packet" {
    const t = std.testing;
    const alloc = t.allocator;
    const alphaEval = struct {
        fn eval(ctx: ?*anyopaque, _: i32, _: Vec2, _: i32) Float {
            const opacity: *const Float = @ptrCast(@alignCast(ctx.?));
            return opacity.*;
        }
    }.eval;
    // Scalar v4 accepts the first triangle at tMax, then tScaled *
    // (1 / det) rounds up one ULP. That admits the opposite winding,
    // which rounds up once more and must win in primitive order.
    const z: Float = 6.7;
    const t2 = vm.nextFloatUp(vm.nextFloatUp(z));
    const ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0, -1);
    for ([_]Float{ -1, 1 }) |sign| {
        var p = [_]Vec3{ Vec3.init(-sign, -5, z), Vec3.init(12 * sign, -5, z), Vec3.init(-sign, 12, z) };
        var indices = [_]i32{ 0, 1, 2, 0, 2, 1 };
        var faces = [_]i32{ 101, 102 };
        var mesh = TriangleMesh{ .p = &p, .indices = &indices, .face_indices = &faces, .n_verts = 3, .n_tris = 2 };
        for ([_]i32{ -1, 0 }) |alpha| {
            var builder = BVHBuilder.init();
            defer builder.deinit(alloc);
            _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, alpha);
            var bvh = try builder.build(alloc);
            defer bvh.deinit(alloc);
            var opacity: Float = 1;
            const hit = bvh.intersect(ray, z, alphaEval, &opacity, 0.5) orelse return error.TestUnexpectedResult;
            try t.expectEqual(t2, hit.t_hit);
            try t.expectEqual(@as(i32, 102), hit.si.face_index);
            try t.expectEqual(-sign, hit.si.n.z);
            try t.expect(bvh.intersectP(ray, z, alphaEval, &opacity, 0.5));
            try t.expect(!bvh.intersectP(ray, vm.nextFloatDown(z), alphaEval, &opacity, 0.5));

            // Exercise both an instance-only leaf and a mixed leaf. The extra
            // triangle has the same bounds but sets the initial limit to z
            // exactly, even when the ray starts with an infinite limit.
            var q = [_]Vec3{ Vec3.init(-sign, -5, z), Vec3.init(12 * sign, -3, z), Vec3.init(2 * sign, 12, z) };
            var first_face = [_]i32{77};
            var first = TriangleMesh{ .p = &q, .indices = &indices, .face_indices = &first_face, .n_verts = 3, .n_tris = 1 };
            for ([_]bool{ false, true }) |mixed| {
                var tb = BVHBuilder.init();
                if (mixed) _ = try tb.addTrimesh(alloc, &first, 8, -1, -1, -1, alpha);
                _ = try tb.addInstance(alloc, &.{ .blas = &bvh, .render_from_obj = Transform.identity() });
                var tlas = try tb.buildConsume(alloc);
                defer tlas.deinit(alloc);
                try t.expectEqual(mixed, tlas.generic_refs.len != 0);
                const limit = if (mixed) std.math.inf(Float) else z;
                try t.expect(tlas.intersectP(ray, limit, alphaEval, &opacity, 0.5));
                const outer = tlas.intersect(ray, limit, alphaEval, &opacity, 0.5) orelse return error.TestUnexpectedResult;
                try t.expectEqual(t2, outer.t_hit);
                try t.expectEqual(@as(i32, 102), outer.si.face_index);
                try t.expect(tlas.intersect(ray, vm.nextFloatDown(z), alphaEval, &opacity, 0.5) == null);
            }
            if (alpha == 0) {
                opacity = 0;
                try t.expect(bvh.intersect(ray, z, alphaEval, &opacity, 0.5) == null);
                try t.expect(!bvh.intersectP(ray, z, alphaEval, &opacity, 0.5));
            }
        }
    }
}

test "coincident triangles preserve the binary leaf interval and split direction" {
    const t = std.testing;
    const alloc = t.allocator;
    for ([_]Float{ 0, 0.5 }) |s| {
        var p = [_]Vec3{
            Vec3.init(-3, -1, 4 - 3 * s), Vec3.init(1, -1, 4 + s),     Vec3.init(0, 2, 4),
            Vec3.init(-1, -1, 4 - s),     Vec3.init(3, -1, 4 + 3 * s), Vec3.init(0, 2, 4),
        };
        var idx = [_]i32{ 0, 1, 2, 3, 4, 5 };
        var faces = [_]i32{ 1, 2 };
        var mesh = TriangleMesh{ .p = &p, .indices = &idx, .face_indices = &faces, .n_verts = 6, .n_tris = 2 };
        for ([_]i32{ -1, 0 }) |alpha| {
            var builder = BVHBuilder.init();
            defer builder.deinit(alloc);
            _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, alpha);
            var bvh = try builder.build(alloc);
            defer bvh.deinit(alloc);
            for ([_]Float{ -1, 1 }) |sign| {
                const r = Ray.init(Vec3.init(-sign, 0, 0), Vec3.init(sign * 0.25, 0, 1), 0, -1);
                const first: i32 = if (sign < 0) 2 else 1;
                // A sloping second leaf starts before t=4. A planar one does not.
                for ([_]Float{ 4, types.inf }) |limit| {
                    const hit = bvh.intersect(r, limit, null, null, 0) orelse return error.TestUnexpectedResult;
                    try t.expectEqual(@as(Float, 4), hit.t_hit);
                    try t.expectEqual(if (s == 0) first else 3 - first, hit.si.face_index);
                }
                try t.expect(bvh.intersectP(r, 4, null, null, 0));
                try t.expect(!bvh.intersectP(r, 3.99, null, null, 0));
            }
        }
    }
}

test "KdTree retains a nearer coplanar sibling after pruning a distant subtree" {
    const t = std.testing;
    const alloc = t.allocator;
    var points: [12]Vec3 = undefined;
    var indices: [12]i32 = undefined;
    const widths = [_]Float{ 1, -8, -8, -8 };
    const heights = [_]Float{ 2, 3, 5, 7 };
    for (widths, heights, 0..) |x, y, i| {
        points[3 * i] = Vec3.init(0, y, -1);
        points[3 * i + 1] = Vec3.init(x, y, 0);
        points[3 * i + 2] = Vec3.init(0, y, 1);
    }
    for (&indices, 0..) |*index, i| index.* = @intCast(i);
    var mesh = TriangleMesh{ .p = &points, .indices = &indices, .n_verts = 12, .n_tris = 4 };
    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
    var kd = try builder.buildKdTree(alloc, .{});
    defer kd.deinit(alloc);
    for ([_]Float{ 0, -0.125, 0.125 }) |x| {
        const ray = Ray.init(Vec3.init(x, 0, 0), Vec3.init(0, 1, 0), 0, -1);
        const closest: Float = if (x < 0) 3 else 2;
        const hit = kd.intersect(ray, 100, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(closest, hit.t_hit);
        try t.expect(kd.intersectP(ray, closest, null, null, 0));
        try t.expect(!kd.intersectP(ray, closest - 1, null, null, 0));
    }
}

test "subnormal slab directions preserve finite crossings in BVH and KdTree" {
    const t = std.testing;
    const alloc = t.allocator;
    const delta: Float = if (types.float_as_double) 0x1p-1026 else 0x1p-130;
    var vertices = [_]Vec3{ Vec3.init(0, 2, -1), Vec3.init(1, 2, 0), Vec3.init(0, 2, 1) };
    var indices = [_]i32{ 0, 1, 2 };
    var mesh = TriangleMesh{ .p = &vertices, .indices = &indices, .n_verts = 3, .n_tris = 1 };
    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
    var bvh = try builder.build(alloc);
    defer bvh.deinit(alloc);
    var kd = try builder.buildKdTree(alloc, .{});
    defer kd.deinit(alloc);
    const cases = [_]struct { Float, Float, bool }{
        .{ -1, 1, true },  .{ 1, -1, false }, .{ 3, -1, true },
        .{ 0, 1, true },   .{ 0, -1, false }, .{ 0, 0, true },
        .{ -1, 0, false },
    };
    for (cases) |c| {
        const ray = Ray.init(Vec3.init(c[0] * delta, 0, 0), Vec3.init(c[1] * delta, 1, 0), 0, -1);
        inline for (.{ &bvh, &kd }) |accel| {
            const hit = accel.intersect(ray, 2, null, null, 0);
            try t.expectEqual(c[2], hit != null);
            if (hit) |h| try t.expectEqual(@as(Float, 2), h.t_hit);
            try t.expectEqual(c[2], accel.intersectP(ray, 2, null, null, 0));
            try t.expect(!accel.intersectP(ray, 1, null, null, 0));
        }
    }
}

test "oblique instance rays at overflow and underflow scales" {
    const t = std.testing;
    const alloc = t.allocator;
    const exponent: i32 = if (types.float_as_double) 560 else 80;
    for ([_]i32{ -exponent, 0, exponent }) |k| {
        const z = m.cfLdexp(1, k);
        for ([_]Float{ 1, z }) |s| {
            var p = [_]Vec3{ Vec3.init(-0.25 * s, 0.75 * s, 2 * z), Vec3.init(0.25 * s, 0.75 * s, 2 * z), Vec3.init(0, 1.25 * s, 2 * z) };
            var idx = [_]i32{ 0, 1, 2 };
            var mesh = TriangleMesh{ .p = &p, .indices = &idx, .n_verts = 3, .n_tris = 1 };
            var builder = BVHBuilder.init();
            defer builder.deinit(alloc);
            _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
            var bvh = try builder.build(alloc);
            defer bvh.deinit(alloc);
            var kd = try builder.buildKdTree(alloc, .{});
            defer kd.deinit(alloc);
            const ray = Ray.init(Vec3.init(0, 0, 4 * z), Vec3.init(0, 2 * s, -4 * z), 0, -1);
            inline for (.{ &bvh, &kd }) |accel| {
                const hit = accel.intersect(ray, 1, null, null, 0) orelse return error.TestUnexpectedResult;
                try t.expectEqual(@as(Float, 0.5), hit.t_hit);
                try t.expect(accel.intersectP(ray, 1, null, null, 0));
                try t.expect(!accel.intersectP(ray, 0.49, null, null, 0));
            }
        }
    }
}

test "projected triangles retain extreme areas, hit distance and shadow visibility" {
    const t = std.testing;
    const alloc = t.allocator;
    const power: i32 = if (types.float_as_double) 280 else 40;
    for ([_]i32{ -power, power }) |e| {
        const s = m.cfLdexp(1, e);
        var vertices = [_]Vec3{ Vec3.init(-s, -s, 2), Vec3.init(s, -s, 2), Vec3.init(0, s, 2) };
        var indices = [_]i32{ 0, 1, 2 };
        var mesh = TriangleMesh{ .p = &vertices, .indices = &indices, .n_verts = 3, .n_tris = 1 };
        const area = m.cfLdexp(2, 2 * e);
        try t.expectEqual(area, shapes.triangleArea(&mesh, 0));
        const sample = shapes.triangleSample(&mesh, 0, Vec2.init(0.25, 0.5));
        try t.expect(sample.valid and sample.pdf == 1 / area and sample.n.z == 1);
        var builder = BVHBuilder.init();
        _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);
        var bvh = try builder.buildConsume(alloc);
        defer bvh.deinit(alloc);
        // The oblique ray loses all x residuals during the initial shear.
        for ([_]Float{ 0, 1 }) |offset| {
            const ray = Ray.init(Vec3.init(-offset, 0, 0), Vec3.init(0.5 * offset, 0, 1), 0, -1);
            const hit = shapes.triangleIntersect(&mesh, 0, ray, 2) orelse return error.TestUnexpectedResult;
            try t.expect(hit.t_hit == 2 and hit.intr.n.z == 1);
            try t.expect(!shapes.triangleIntersectP(&mesh, 0, ray, 1));
            const fast = bvh.intersect(ray, 3, null, null, 0) orelse return error.TestUnexpectedResult;
            try t.expect(fast.t_hit == 2 and fast.si.n.z == 1 and fast.si.material_id == 7);
            try t.expect(bvh.intersectP(ray, 3, null, null, 0));
            try t.expect(!bvh.intersectP(ray, 1, null, null, 0));
        }
    }
}

test "Vertex Drop consistency after dropping TriangleMesh positions" {
    const t = std.testing;
    const alloc = t.allocator;

    var mesh = try makeRandomTriMesh(alloc, 48, 0xCAFE);
    defer mesh.deinit(alloc);

    var builder = BVHBuilder.init();
    _ = try builder.addTrimesh(alloc, &mesh, 3, -1, -1, -1, -1);
    var bvh = try builder.buildConsume(alloc);
    defer bvh.deinit(alloc);

    try t.expect(bvh.canDropMeshPositions(0));

    // Record hits BEFORE dropping positions
    var rays: [64]Ray = undefined;
    var before_hits: [64]?HitInfo = undefined;
    var rng = PbrtRNG.init(11, 22);
    for (0..64) |idx| {
        const o = Vec3.init((rng.nextFloat() * 2.0 - 1.0) * 6.0, (rng.nextFloat() * 2.0 - 1.0) * 6.0, -8.0);
        const d = Vec3.init((rng.nextFloat() - 0.5) * 0.5, (rng.nextFloat() - 0.5) * 0.5, 1.0).norm();
        rays[idx] = Ray.init(o, d, 0.0, -1);
        before_hits[idx] = bvh.intersect(rays[idx], 100.0, null, null, 0.0);
    }

    // Drop vertex positions from mesh
    mesh.dropPositions(alloc);
    try t.expect(!mesh.hasPositions());

    // Hits AFTER dropping positions must match bit-for-bit!
    var matched_hits: usize = 0;
    for (0..64) |idx| {
        const after = bvh.intersect(rays[idx], 100.0, null, null, 0.0);
        try t.expectEqual(before_hits[idx] != null, after != null);
        if (before_hits[idx]) |bh| {
            matched_hits += 1;
            const ah = after.?;
            try t.expectEqual(bh.t_hit, ah.t_hit);
            try t.expectEqual(bh.si.p.x, ah.si.p.x);
            try t.expectEqual(bh.si.p.y, ah.si.p.y);
            try t.expectEqual(bh.si.p.z, ah.si.p.z);
            try t.expectEqual(bh.si.n.x, ah.si.n.x);
            try t.expectEqual(bh.si.n.y, ah.si.n.y);
            try t.expectEqual(bh.si.n.z, ah.si.n.z);
            try t.expectEqual(bh.si.uv.x, ah.si.uv.x);
            try t.expectEqual(bh.si.uv.y, ah.si.uv.y);
        }
    }
    try t.expect(matched_hits > 0);
}

test "AlphaTri8 stochastic alpha pass-through and opaque fallback" {
    const t = std.testing;
    const alloc = t.allocator;

    // Front triangle at z = 2 with alpha = 0.3 (tex 0); back triangle at z = 4 opaque (tex -1)
    const p_front = try alloc.dupe(Vec3, &.{ Vec3.init(-2, -2, 2), Vec3.init(2, -2, 2), Vec3.init(0, 2, 2) });
    const idx_front = try alloc.dupe(i32, &.{ 0, 1, 2 });
    var mesh_front = TriangleMesh{ .p = p_front, .indices = idx_front, .n_verts = 3, .n_tris = 1 };
    defer mesh_front.deinit(alloc);

    const p_back = try alloc.dupe(Vec3, &.{ Vec3.init(-2, -2, 4), Vec3.init(2, -2, 4), Vec3.init(0, 2, 4) });
    const idx_back = try alloc.dupe(i32, &.{ 0, 1, 2 });
    var mesh_back = TriangleMesh{ .p = p_back, .indices = idx_back, .n_verts = 3, .n_tris = 1 };
    defer mesh_back.deinit(alloc);

    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh_front, 10, -1, -1, -1, 0);
    _ = try builder.addTrimesh(alloc, &mesh_back, 20, -1, -1, -1, -1);

    var bvh = try builder.build(alloc);
    defer bvh.deinit(alloc);
    try t.expect(bvh.alpha_verts.len > 0);

    const alphaEval = struct {
        fn eval(_: ?*anyopaque, tex_id: i32, _: Vec2, _: i32) Float {
            return if (tex_id == 0) 0.3 else 1.0;
        }
    }.eval;

    const ray = Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0.0, -1);

    // alpha_u = 0.2 <= 0.3 => front triangle accepted (mat 10, t = 2)
    const h_front = bvh.intersect(ray, 10.0, alphaEval, null, 0.2).?;
    try t.expectEqual(@as(i32, 10), h_front.si.material_id);
    try t.expectApproxEqAbs(@as(Float, 2.0), h_front.t_hit, 1e-5);
    try t.expect(bvh.intersectP(ray, 3.0, alphaEval, null, 0.2));

    // alpha_u = 0.8 > 0.3 => front rejected, passes through to back triangle (mat 20, t = 4)
    const h_back = bvh.intersect(ray, 10.0, alphaEval, null, 0.8).?;
    try t.expectEqual(@as(i32, 20), h_back.si.material_id);
    try t.expectApproxEqAbs(@as(Float, 4.0), h_back.t_hit, 1e-5);
    // Shadow ray with t_max = 3.0 misses back triangle when front is rejected!
    try t.expect(!bvh.intersectP(ray, 3.0, alphaEval, null, 0.8));
    try t.expect(bvh.intersectP(ray, 5.0, alphaEval, null, 0.8));
}

test "HotBLP, HotCurve (cylinder & ribbon), Sphere, Cylinder, Disk mixed leaves" {
    const t = std.testing;
    const alloc = t.allocator;

    // BilinearPatch at x = -3
    const blp_p = try alloc.dupe(Vec3, &.{
        Vec3.init(-4, -1, 3), Vec3.init(-2, -1, 3),
        Vec3.init(-4, 1, 3),  Vec3.init(-2, 1, 3),
    });
    const blp_idx = try alloc.dupe(i32, &.{ 0, 1, 2, 3 });
    var blp_mesh = BilinearPatchMesh{ .p = blp_p, .indices = blp_idx, .n_verts = 4, .n_patches = 1 };
    defer blp_mesh.deinit(alloc);

    // Cubic curve (cylinder) at x = 0
    const curve_cyl = Curve.init(
        .{ Vec3.init(0, -1, 3), Vec3.init(0, -0.3, 3), Vec3.init(0, 0.3, 3), Vec3.init(0, 1, 3) },
        0.3,
        0.3,
        .cylinder,
        null,
        0.0,
        1.0,
        2,
        false,
        false,
    );
    // Ribbon curve at x = 2
    const curve_rib = Curve.init(
        .{ Vec3.init(2, -1, 3), Vec3.init(2, -0.3, 3), Vec3.init(2, 0.3, 3), Vec3.init(2, 1, 3) },
        0.3,
        0.3,
        .ribbon,
        .{ Vec3.init(0, 0, -1), Vec3.init(0, 0, -1) },
        0.0,
        1.0,
        1,
        false,
        false,
    );

    // Sphere at x = 5, Cylinder (axis rotated along Y so +Z ray hits wall) at x = 8, Disk at x = 11
    const sph = Sphere.init(Transform.translate(Vec3.init(5, 0, 3)), false, 0.8, -0.8, 0.8, 360.0);
    const cyl = Cylinder.init(
        Transform.compose(Transform.translate(Vec3.init(8, 0, 3)), Transform.rotateX(90.0)),
        false,
        0.5,
        -1.0,
        1.0,
        360.0,
    );
    const dsk = Disk.init(Transform.translate(Vec3.init(11, 0, 3)), false, 0.0, 0.8, 0.0, 360.0);

    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addBlpmesh(alloc, &blp_mesh, 101, -1, -1, -1, -1);
    _ = try builder.addCurves(alloc, &.{curve_cyl}, 102, -1, -1, -1, -1);
    _ = try builder.addCurves(alloc, &.{curve_rib}, 103, -1, -1, -1, -1);
    _ = try builder.addSphere(alloc, &sph, 104, -1, -1, -1, -1);
    _ = try builder.addCylinder(alloc, &cyl, 105, -1, -1, -1, -1);
    _ = try builder.addDisk(alloc, &dsk, 106, -1, -1, -1, -1);

    var bvh = try builder.build(alloc);
    defer bvh.deinit(alloc);
    var kdtree = try builder.buildKdTree(alloc, .{});
    defer kdtree.deinit(alloc);

    try t.expect(bvh.has_hot_curves);
    try t.expect(bvh.curve_ribbons.len > 0);

    const targets = [_]struct { x: Float, mat: i32 }{
        .{ .x = -3.0, .mat = 101 },
        .{ .x = 0.0, .mat = 102 },
        .{ .x = 2.0, .mat = 103 },
        .{ .x = 5.0, .mat = 104 },
        .{ .x = 8.0, .mat = 105 },
        .{ .x = 11.0, .mat = 106 },
    };
    const tol: Float = if (types.float_as_double) 1e-9 else 1e-4;
    for (targets) |tgt| {
        const ray = Ray.init(Vec3.init(tgt.x, 0.0, 0.0), Vec3.init(0, 0, 1), 0.0, -1);
        const bh = bvh.intersect(ray, 20.0, null, null, 0.0).?;
        const kh = kdtree.intersect(ray, 20.0, null, null, 0.0).?;
        try t.expectEqual(tgt.mat, bh.si.material_id);
        try t.expectEqual(tgt.mat, kh.si.material_id);
        try t.expectApproxEqAbs(bh.t_hit, kh.t_hit, tol);
        try t.expect(bvh.intersectP(ray, 20.0, null, null, 0.0));
        try t.expect(kdtree.intersectP(ray, 20.0, null, null, 0.0));
    }
}

test "near translated curve survives the instance and object transforms" {
    const t = std.testing;
    const alloc = t.allocator;
    const large: Float = if (types.float_as_double) 0x1p52 else 0x1p23;
    for ([_]Float{ large, 2 * large }) |z| {
        const h = z + 4;
        const cp = [4]Vec3{ Vec3.init(0, -1.5, h), Vec3.init(0, -0.5, h), Vec3.init(0, 0.5, h), Vec3.init(0, 1.5, h) };
        const curve = Curve.init(cp, 0.5, 0.5, .flat, null, 0, 1, 0, false, false);
        var bb = BVHBuilder.init();
        _ = try bb.addCurves(alloc, &.{curve}, 17, -1, -1, -1, -1);
        var blas = try bb.buildConsume(alloc);
        defer blas.deinit(alloc);
        for ([_]bool{ false, true }) |animated| {
            const inst = BVHInstance{
                .blas = &blas,
                .render_from_obj = Transform.translate(Vec3.init(0, 0, -z)),
                .anim_render_from_obj = AnimatedTransform.make(Transform.translate(Vec3.init(-1, 0, -z)), 0, Transform.translate(Vec3.init(1, 0, -z)), 1),
                .is_animated = animated,
            };
            var tb = BVHBuilder.init();
            _ = try tb.addInstance(alloc, &inst);
            var tlas = try tb.buildConsume(alloc);
            defer tlas.deinit(alloc);
            const r = Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0.5, -1);
            const before = vm.nextFloatDown(4);
            const hit = tlas.intersect(r, 4, null, null, 0) orelse return error.TestUnexpectedResult;
            try t.expect(hit.t_hit == 4 and hit.si.p.z == vm.nextFloatUp(4));
            try t.expect(tlas.intersectP(r, 4, null, null, 0));
            try t.expect(!tlas.intersectP(r, before, null, null, 0));
            try t.expect(tlas.intersect(r, before, null, null, 0) == null);
        }
    }
}

test "instance restores parent parameter at shutter endpoints and interior" {
    const t = std.testing;
    const alloc = t.allocator;
    // The translated face at t=5 is behind the face at t=4.
    const z: Float = if (types.float_as_double) 0x1p52 else 0x1p23;
    var far_p = [_]Vec3{ Vec3.init(-2, -2, z), Vec3.init(2, -2, z), Vec3.init(0, 2, z) };
    var near_p = [_]Vec3{ Vec3.init(-2, -2, 1), Vec3.init(2, -2, 1), Vec3.init(0, 2, 1) };
    var idx = [_]i32{ 0, 1, 2 };
    var face = TriangleMesh{ .p = &far_p, .indices = &idx, .n_verts = 3, .n_tris = 1 };
    var front = TriangleMesh{ .p = &near_p, .indices = &idx, .n_verts = 3, .n_tris = 1 };
    var bb = BVHBuilder.init();
    _ = try bb.addTrimesh(alloc, &face, 17, -1, -1, -1, -1);
    var blas = try bb.buildConsume(alloc);
    defer blas.deinit(alloc);
    for (0..4) |i| {
        const inst = BVHInstance{
            .blas = &blas,
            .render_from_obj = Transform.translate(Vec3.init(0, 0, -z)),
            .anim_render_from_obj = AnimatedTransform.make(
                Transform.translate(Vec3.init(-1, 0, -z)),
                0,
                Transform.translate(Vec3.init(1, 0, -z)),
                1,
            ),
            .is_animated = i & 1 != 0,
        };
        var tb = BVHBuilder.init();
        _ = try tb.addInstance(alloc, &inst);
        if (i >= 2) _ = try tb.addTrimesh(alloc, &front, 31, -1, -1, -1, -1);
        var tlas = try tb.buildConsume(alloc);
        defer tlas.deinit(alloc);
        for ([_]Float{ 0, 0.5, 1 }) |time| {
            // At the shutter endpoints the ray touches a triangle edge.
            const ray = Ray.init(Vec3.init(0, 0, 5), Vec3.init(0, 0, -1), time, -1);
            const hit = tlas.intersect(ray, types.inf, null, null, 0) orelse return error.TestUnexpectedResult;
            try t.expectEqual(if (i >= 2) @as(Float, 4) else 5, hit.t_hit);
            try t.expectEqual(if (i >= 2) @as(i32, 31) else 17, hit.si.material_id);
            try t.expectEqual(if (i >= 2) @as(Float, 1) else 0, hit.si.p.z);
            const before = vm.nextFloatDown(hit.t_hit);
            try t.expect(tlas.intersectP(ray, hit.t_hit, null, null, 0));
            try t.expect(tlas.intersect(ray, hit.t_hit, null, null, 0) != null);
            try t.expect(!tlas.intersectP(ray, before, null, null, 0));
            try t.expect(tlas.intersect(ray, before, null, null, 0) == null);
        }
    }
}

test "identity instance preserves the ray and encloses the hit" {
    const t = std.testing;
    const alloc = t.allocator;
    var mesh = TriangleMesh{
        .p = try alloc.dupe(Vec3, &.{
            Vec3.init(0, 0, 1), Vec3.init(1, 0, 1), Vec3.init(0, 1, 1), Vec3.init(1, 1, 1),
        }),
        .indices = try alloc.dupe(i32, &.{ 0, 1, 2, 1, 3, 2 }),
        .n_verts = 4,
        .n_tris = 2,
    };
    defer mesh.deinit(alloc);
    var bb = BVHBuilder.init();
    _ = try bb.addTrimesh(alloc, &mesh, 10, -1, -1, -1, -1);
    var blas = try bb.buildConsume(alloc);
    defer blas.deinit(alloc);
    const unit: Float = if (types.float_as_double) 0x1p-50 else 0x1p-21;
    for ([_]Float{ 0, 1, 0 }, [_]Float{ 1, 1, 2 }) |z, s| {
        const xf = if (s == 1) Transform.translate(Vec3.init(0, 0, z)) else Transform.scale(1, 1, s);
        const inst = BVHInstance{ .blas = &blas, .render_from_obj = xf };
        var tb = BVHBuilder.init();
        _ = try tb.addInstance(alloc, &inst);
        var tlas = try tb.buildConsume(alloc);
        defer tlas.deinit(alloc);
        var ray = Ray.init(Vec3.init(0.25, 0.25, 2 * s + z), Vec3.init(0, 0, -s), 0, -1);
        const hit = tlas.intersect(ray, 8, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(Float, 1), hit.t_hit);
        try t.expect(tlas.intersectP(ray, hit.t_hit, null, null, 0));
        try t.expect(!tlas.intersectP(ray, vm.nextFloatDown(hit.t_hit), null, null, 0));
        try t.expectEqual((if (z == 0) @as(Float, 1.6875) else 2.375) * s * unit, hit.si.p_err.z);
        try t.expect(tlas.intersectP(ray, 8, null, null, 0));
        try t.expect(!tlas.intersectP(ray, 0.5, null, null, 0));

        // Non-unit scale shifts both origins. Both shifts must be restored.
        ray.o.z *= s;
        ray.d.z *= s;
        var outer = BVHBuilder.init();
        _ = try outer.addInstance(alloc, &.{ .blas = &tlas, .render_from_obj = Transform.scale(1, 1, s) });
        var nested = try outer.buildConsume(alloc);
        defer nested.deinit(alloc);
        const second = nested.intersect(ray, 8, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(Float, 1), second.t_hit);
        try t.expect(nested.intersectP(ray, second.t_hit, null, null, 0));
        try t.expect(nested.intersect(ray, second.t_hit, null, null, 0) != null);
        const before = vm.nextFloatDown(second.t_hit);
        try t.expect(!nested.intersectP(ray, before, null, null, 0));
        try t.expect(nested.intersect(ray, before, null, null, 0) == null);
    }
}

test "2-level TLAS/BLAS static and animated HotInstance traversal" {
    const t = std.testing;
    const alloc = t.allocator;

    // Unit square BLAS in z = 0 plane: [-1, 1] x [-1, 1]
    const p = try alloc.dupe(Vec3, &.{
        Vec3.init(-1, -1, 0), Vec3.init(1, -1, 0), Vec3.init(1, 1, 0), Vec3.init(-1, 1, 0),
    });
    const indices = try alloc.dupe(i32, &.{ 0, 1, 2, 0, 2, 3 });
    var mesh = TriangleMesh{ .p = p, .indices = indices, .n_verts = 4, .n_tris = 2 };
    defer mesh.deinit(alloc);

    var blas_b = BVHBuilder.init();
    _ = try blas_b.addTrimesh(alloc, &mesh, 50, -1, -1, -1, -1);
    var blas = try blas_b.buildConsume(alloc);
    defer blas.deinit(alloc);

    // Instance 0: static translate to (0, 0, 5) with material override 77
    const inst_static = BVHInstance{
        .blas = &blas,
        .render_from_obj = Transform.translate(Vec3.init(0, 0, 5)),
        .material_override = 77,
    };
    // Instance 1: animated translate from (4, 0, 5) at t=0 to (8, 0, 5) at t=1
    const inst_anim = BVHInstance{
        .blas = &blas,
        .anim_render_from_obj = AnimatedTransform.make(
            Transform.translate(Vec3.init(4, 0, 5)),
            0.0,
            Transform.translate(Vec3.init(8, 0, 5)),
            1.0,
        ),
        .is_animated = true,
        .material_override = 88,
    };

    var tlas_b = BVHBuilder.init();
    defer tlas_b.deinit(alloc);
    _ = try tlas_b.addInstance(alloc, &inst_static);
    _ = try tlas_b.addInstance(alloc, &inst_anim);

    var tlas = try tlas_b.build(alloc);
    defer tlas.deinit(alloc);

    const tol: Float = if (types.float_as_double) 1e-10 else 1e-4;

    // Static hit at (0, 0, 5)
    const h_static = tlas.intersect(Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0.25, -1), 20.0, null, null, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 5.0), h_static.t_hit, tol);
    try t.expectEqual(@as(i32, 77), h_static.si.material_id);

    // Animated hit at t=0.0 is centered at x=4; at t=0.5 centered at x=6; at t=1.0 centered at x=8
    const h_t0 = tlas.intersect(Ray.init(Vec3.init(4, 0, 0), Vec3.init(0, 0, 1), 0.0, -1), 20.0, null, null, 0.0).?;
    try t.expectEqual(@as(i32, 88), h_t0.si.material_id);
    try t.expect(tlas.intersect(Ray.init(Vec3.init(8, 0, 0), Vec3.init(0, 0, 1), 0.0, -1), 20.0, null, null, 0.0) == null);

    const h_t05 = tlas.intersect(Ray.init(Vec3.init(6, 0, 0), Vec3.init(0, 0, 1), 0.5, -1), 20.0, null, null, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 5.0), h_t05.t_hit, tol);
    try t.expectEqual(@as(i32, 88), h_t05.si.material_id);

    const h_t1 = tlas.intersect(Ray.init(Vec3.init(8, 0, 0), Vec3.init(0, 0, 1), 1.0, -1), 20.0, null, null, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 5.0), h_t1.t_hit, tol);
    try t.expect(tlas.intersectP(Ray.init(Vec3.init(8, 0, 0), Vec3.init(0, 0, 1), 1.0, -1), 20.0, null, null, 0.0));
    try t.expect(!tlas.intersectP(Ray.init(Vec3.init(4, 0, 0), Vec3.init(0, 0, 1), 1.0, -1), 20.0, null, null, 0.0));
}

test "BSSRDF reservoir probe across multiple overlapping same-material sheets" {
    const t = std.testing;
    const alloc = t.allocator;

    // 4 overlapping quads at z = 1, 2, 3 (material 42) and z = 2.5 (material 99 - filtered out)
    const z_vals = [_]Float{ 1.0, 2.0, 2.5, 3.0 };
    const mats = [_]i32{ 42, 42, 99, 42 };
    var meshes: [4]TriangleMesh = undefined;
    for (0..4) |mi| {
        const z = z_vals[mi];
        const pts = try alloc.dupe(Vec3, &.{
            Vec3.init(-2, -2, z), Vec3.init(2, -2, z), Vec3.init(2, 2, z), Vec3.init(-2, 2, z),
        });
        const idxs = try alloc.dupe(i32, &.{ 0, 1, 2, 0, 2, 3 });
        meshes[mi] = .{ .p = pts, .indices = idxs, .n_verts = 4, .n_tris = 2 };
    }
    defer for (&meshes) |*ms| ms.deinit(alloc);

    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    for (0..4) |mi| {
        _ = try builder.addTrimesh(alloc, &meshes[mi], mats[mi], -1, -1, -1, -1);
    }

    var bvh = try builder.build(alloc);
    defer bvh.deinit(alloc);
    var kdtree = try builder.buildKdTree(alloc, .{});
    defer kdtree.deinit(alloc);

    var probe_ctx = BVHBSSRDFProbeCtx{ .bvh = &bvh, .target_material_id = 42 };
    const probe_fn: bssrdf.ProbeFn = BVH.probeBssrdf;

    // Reservoir distribution test across 300 seeds: every call must report n_hits == 3,
    // and all 3 sheets (z = 1, 2, 3) must be selected roughly uniformly (~100 each).
    var counts = [3]usize{ 0, 0, 0 };
    for (0..300) |s_idx| {
        var hit: BSSRDFProbeHit = .{};
        const n_hits = probe_fn(&probe_ctx, Vec3.init(0, 0, 0), Vec3.init(0, 0, 4), &hit, @intCast(s_idx + 1));
        try t.expectEqual(@as(u64, 3), n_hits);
        if (m.cfFabs(hit.p.z - 1.0) < 1e-4) {
            counts[0] += 1;
        } else if (m.cfFabs(hit.p.z - 2.0) < 1e-4) {
            counts[1] += 1;
        } else if (m.cfFabs(hit.p.z - 3.0) < 1e-4) {
            counts[2] += 1;
        } else {
            return error.UnexpectedProbeHitZ;
        }
    }
    for (counts) |c| {
        try t.expect(c > 60 and c < 140);
    }

    // KdTree probe must also count exact 3 hits
    var kd_hit: BSSRDFProbeHit = .{};
    const kd_n = kdtree.intersectProbe(Vec3.init(0, 0, 0), Vec3.init(0, 0, 4), 0.0, 42, 123, null, null, 0.0, &kd_hit);
    try t.expectEqual(@as(u64, 3), kd_n);
}

test "Watertight shared triangle edge (FP32->f64 fallback), multi-block Tri8, twisted HotBLP 2-root alpha, pure-interface Sphere" {
    const t = std.testing;
    const alloc = t.allocator;

    // 1. Two triangles sharing diagonal edge (0,0,2)-(1,1,2) + 12 coincident triangles -> triggers tri8_multi & edge fallback
    var pts_list: std.ArrayList(Vec3) = .empty;
    defer pts_list.deinit(alloc);
    var idx_list: std.ArrayList(i32) = .empty;
    defer idx_list.deinit(alloc);
    try pts_list.appendSlice(alloc, &.{
        Vec3.init(0, 0, 2), Vec3.init(1, 0, 2), Vec3.init(1, 1, 2), Vec3.init(0, 1, 2),
    });
    try idx_list.appendSlice(alloc, &.{ 0, 1, 2, 0, 2, 3 });
    // Add 10 stacked triangles sharing identical centroid at (5, 5, 2) so >8 prims land in one leaf (tri8_multi)
    for (0..10) |k| {
        const base: i32 = @intCast(pts_list.items.len);
        const z: Float = 2.0 + @as(Float, @floatFromInt(k)) * 0.01;
        try pts_list.appendSlice(alloc, &.{
            Vec3.init(4, 4, z), Vec3.init(6, 4, z), Vec3.init(5, 6, z),
        });
        try idx_list.appendSlice(alloc, &.{ base, base + 1, base + 2 });
    }
    var mesh = TriangleMesh{
        .p = try pts_list.toOwnedSlice(alloc),
        .indices = try idx_list.toOwnedSlice(alloc),
        .n_verts = 4 + 30,
        .n_tris = 12,
    };
    defer mesh.deinit(alloc);

    var b1 = BVHBuilder.init();
    _ = try b1.addTrimesh(alloc, &mesh, 5, -1, -1, -1, -1);
    var bvh_tri = try b1.buildConsume(alloc);
    defer bvh_tri.deinit(alloc);

    // Ray directly hitting the shared diagonal edge at (0.5, 0.5, 2.0): watertight MUST hit!
    const edge_ray = Ray.init(Vec3.init(0.5, 0.5, 0.0), Vec3.init(0, 0, 1), 0.0, -1);
    const edge_hit = bvh_tri.intersect(edge_ray, 10.0, null, null, 0.0);
    try t.expect(edge_hit != null);
    try t.expectApproxEqAbs(@as(Float, 2.0), edge_hit.?.t_hit, 1e-5);
    try t.expect(bvh_tri.intersectP(edge_ray, 10.0, null, null, 0.0));

    // Coincident stack hits closest triangle at z = 2.0
    const stack_ray = Ray.init(Vec3.init(5.0, 4.5, 0.0), Vec3.init(0, 0, 1), 0.0, -1);
    const stack_hit = bvh_tri.intersect(stack_ray, 10.0, null, null, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 2.0), stack_hit.t_hit, 1e-5);

    // 2. Twisted saddle bilinear patch intersected TWICE by a single ray:
    // z(u,v) = (2u-1)*(2v-1) => saddle surface; ray along diagonal hits both roots!
    const blp_p = try alloc.dupe(Vec3, &.{
        Vec3.init(-1, -1, 1), Vec3.init(1, -1, -1),
        Vec3.init(-1, 1, -1), Vec3.init(1, 1, 1),
    });
    const blp_idx = try alloc.dupe(i32, &.{ 0, 1, 2, 3 });
    var blp_mesh = BilinearPatchMesh{ .p = blp_p, .indices = blp_idx, .n_verts = 4, .n_patches = 1 };
    defer blp_mesh.deinit(alloc);

    var b2 = BVHBuilder.init();
    _ = try b2.addBlpmesh(alloc, &blp_mesh, 15, -1, -1, -1, 0);
    var bvh_blp = try b2.buildConsume(alloc);
    defer bvh_blp.deinit(alloc);

    // Ray passing through (u=0.25, v=0.25, z=0.25) and (u=0.75, v=0.75, z=0.25)
    // Wait: at z = 0.25, u=v => (2u-1)^2 = 0.25 => 2u-1 = +-0.5 => u=0.25 (-0.5,-0.5,0.25) and u=0.75 (0.5,0.5,0.25)!
    const saddle_ray = Ray.init(Vec3.init(-2.0, -2.0, 0.25), Vec3.init(1.0, 1.0, 0.0).norm(), 0.0, -1);
    const rejectFirstHalf = struct {
        fn eval(_: ?*anyopaque, _: i32, uv: Vec2, _: i32) Float {
            return if (uv.x < 0.5) 0.0 else 1.0;
        }
    }.eval;
    const h_first = bvh_blp.intersect(saddle_ray, 10.0, null, null, 0.0).?;
    const h_second = bvh_blp.intersect(saddle_ray, 10.0, rejectFirstHalf, null, 0.5).?;
    try t.expect(h_second.t_hit > h_first.t_hit + 0.5);
    try t.expectApproxEqAbs(@as(Float, -0.5), h_first.si.p.x, 1e-4);
    try t.expectApproxEqAbs(@as(Float, 0.5), h_second.si.p.x, 1e-4);

    // 3. Pure-interface Sphere fast path (flags |= shape_group_flag_pure_interface)
    const sph = Sphere.init(Transform.translate(Vec3.init(0, 0, 5)), false, 1.0, -1.0, 1.0, 360.0);
    var b3 = BVHBuilder.init();
    _ = try b3.addSphere(alloc, &sph, -1, -1, 2, 3, -1);
    var bvh_if = try b3.buildConsume(alloc);
    defer bvh_if.deinit(alloc);
    bvh_if.groups[0].flags |= shape_group_flag_pure_interface;

    const if_hit = bvh_if.intersect(Ray.init(Vec3.init(0, 0, 0), Vec3.init(0, 0, 1), 0.0, -1), 20.0, null, null, 0.0).?;
    try t.expectApproxEqAbs(@as(Float, 4.0), if_hit.t_hit, 1e-5);
    try t.expectEqual(@as(i32, 2), if_hit.si.medium_inside);
    try t.expectEqual(@as(i32, 3), if_hit.si.medium_outside);
}

test "Large-mesh parallel SAH BVH2 + parallel CWBVH8 collapse and HLBVH (>32k triangles)" {
    const t = std.testing;
    const alloc = t.allocator;

    // 35,000 triangles exceeds bvh2_par_thresh (32,768), exercising parallel binning,
    // parallel 2-pass Hoare partition, parallel classify, and parallel CWBVH8 collapse!
    var mesh = try makeRandomTriMesh(alloc, 35000, 0xBEEF);
    defer mesh.deinit(alloc);

    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 33, -1, -1, -1, -1);

    var bvh_sah = try builder.buildWithOptions(alloc, .{ .split_method = .sah });
    defer bvh_sah.deinit(alloc);
    var bvh_hlbvh = try builder.buildWithOptions(alloc, .{ .split_method = .hlbvh });
    defer bvh_hlbvh.deinit(alloc);

    try t.expect(bvh_sah.nodes.len > 100);
    try t.expect(bvh_hlbvh.nodes.len > 100);
    try t.expect(!bvh_sah.root_leaf_only);

    var rng = PbrtRNG.init(555, 666);
    var hits: usize = 0;
    const tol: Float = if (types.float_as_double) 1e-11 else 1e-4;
    for (0..80) |_| {
        const ti: usize = @intCast(rng.nextU32Bounded(@intCast(mesh.n_tris)));
        const p0 = mesh.p[@intCast(mesh.indices[3 * ti + 0])];
        const p1 = mesh.p[@intCast(mesh.indices[3 * ti + 1])];
        const p2 = mesh.p[@intCast(mesh.indices[3 * ti + 2])];
        const target = p0.add(p1).add(p2).scale(1.0 / 3.0);
        const o = Vec3.init((rng.nextFloat() * 2.0 - 1.0) * 10.0, (rng.nextFloat() * 2.0 - 1.0) * 10.0, (rng.nextFloat() * 2.0 - 1.0) * 10.0);
        const ray = Ray.init(o, target.sub(o).norm(), 0.0, -1);

        const h_sah = bvh_sah.intersect(ray, 100.0, null, null, 0.0);
        const h_hl = bvh_hlbvh.intersect(ray, 100.0, null, null, 0.0);
        try t.expectEqual(h_sah != null, h_hl != null);
        if (h_sah) |hs| {
            hits += 1;
            try t.expectApproxEqAbs(hs.t_hit, h_hl.?.t_hit, tol);
            try t.expect(bvh_sah.intersectP(ray, 100.0, null, null, 0.0));
            try t.expect(bvh_hlbvh.intersectP(ray, 100.0, null, null, 0.0));
        }
    }
    try t.expect(hits > 50);
}

test "BVH and kd-tree ignore a degenerate triangle sharing bounds and probe the valid face in both directions" {
    const t = std.testing;
    const alloc = t.allocator;
    var points = [_]Vec3{
        Vec3.init(-1, -1, 1), Vec3.init(0, 0, 1),  Vec3.init(1, 1, 1),
        Vec3.init(-1, -1, 1), Vec3.init(1, -1, 1), Vec3.init(0, 1, 1),
    };
    var indices = [_]i32{ 0, 1, 2, 3, 4, 5 };
    var faces = [_]i32{ 11, 22 };
    var mesh = TriangleMesh{ .p = &points, .indices = &indices, .face_indices = &faces, .n_verts = 6, .n_tris = 2 };
    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);

    inline for (.{ BVH, KdTree }, .{ BVHBSSRDFProbeCtx, KdTreeBSSRDFProbeCtx }) |Tree, Context| {
        var tree = if (Tree == BVH) try builder.build(alloc) else try builder.buildKdTree(alloc, .{});
        defer tree.deinit(alloc);
        var ray = Ray.init(Vec3.zero(), Vec3.init(0, 0, 1), 0.5, -1);
        const nearest = tree.intersect(ray, 2, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(22, nearest.si.face_index);
        try t.expectEqual(7, nearest.si.material_id);
        try t.expectEqual(@as(Float, 1), nearest.t_hit);
        try t.expect(tree.intersectP(ray, 2, null, null, 0));
        ray.o = Vec3.init(0.75, 0.75, 0);
        try t.expect(tree.intersect(ray, 2, null, null, 0) == null);
        try t.expect(!tree.intersectP(ray, 2, null, null, 0));

        var ctx: Context = if (Tree == BVH)
            .{ .bvh = &tree, .target_material_id = 7, .time = 0.5 }
        else
            .{ .kdtree = &tree, .target_material_id = 7, .time = 0.5 };
        const probe: bssrdf.ProbeFn = Tree.probeBssrdf;
        var hit: BSSRDFProbeHit = .{};
        const start = Vec3.zero();
        const end = Vec3.init(0, 0, 4);
        try t.expectEqual(1, probe(&ctx, start, end, &hit, 9));
        try t.expect(hit.p.z == 1 and hit.n.z == 1 and hit.t == 0.25);
        try t.expectEqual(1, probe(&ctx, end, start, &hit, 9));
        try t.expect(hit.p.z == 1 and hit.t == 0.75);
        try t.expectEqual(0, probe(&ctx, start, start, &hit, 9));
        ctx.target_material_id = 8;
        try t.expectEqual(0, probe(&ctx, start, end, &hit, 9));
    }
}

test "rotated centroids and coincident kd edges preserve every primitive through the heap fallback" {
    const t = std.testing;
    // A one-place rotation exhausts the median-of-three depth budget naturally.
    var prims: [128]BVHBuildPrim = undefined;
    var edges: [128]KdBoundEdge = undefined;
    for (&prims, &edges, 0..) |*prim, *edge, i| {
        const rank = (i + 1) % prims.len;
        const value: Float = @floatFromInt(rank);
        prim.* = .{ .pmin = .{ 0, value, 0 }, .pmax = .{ 0, value, 0 }, .prim_index = @intCast(i) };
        edge.* = .{ .t = @floatFromInt(rank / 2), .prim_num = @intCast(i), .edge_type = if (rank & 1 != 0) .end else .start };
    }
    nthElementCentroid(&prims, 0, 64, prims.len, 1);
    try t.expectEqual(@as(Float, 64), primCenter(&prims[64], 1));
    try t.expectEqual(63, prims[64].prim_index);
    var seen: [prims.len]bool = @splat(false);
    for (&prims, 0..) |*prim, i| {
        const index = prim.prim_index;
        try t.expect(index < prims.len and !seen[index]);
        seen[index] = true;
        const value = primCenter(prim, 1);
        try t.expectEqual(@as(Float, @floatFromInt((index + 1) % prims.len)), value);
        try t.expect(if (i < 64) value < 64 else value >= 64);
    }
    Order(KdBoundEdge, void, KdBoundEdge.lessThan).sort(&edges, {});
    for (edges, 0..) |edge, i| {
        try t.expectEqual(@as(Float, @floatFromInt(i / 2)), edge.t);
        try t.expectEqual(if (i & 1 != 0) KdEdgeType.end else .start, edge.edge_type);
        try t.expectEqual((i + 127) % 128, edge.prim_num);
    }
}

test "BVH and kd-tree retain the oldest pending hit through multiple stack expansions" {
    const t = std.testing;
    const alloc = t.allocator;
    var points = [_]Vec3{ Vec3.init(-1, -1, 261), Vec3.init(1, -1, 261), Vec3.init(0, 1, 261) };
    var indices = [_]i32{ 0, 1, 2 };
    var faces = [_]i32{17};
    var mesh = TriangleMesh{ .p = &points, .indices = &indices, .face_indices = &faces, .n_verts = 3, .n_tris = 1 };
    var builder = BVHBuilder.init();
    defer builder.deinit(alloc);
    _ = try builder.addTrimesh(alloc, &mesh, 7, -1, -1, -1, -1);

    // Visit overlapping empty subtrees first. The oldest pending sibling holds
    // the only triangle and must survive growth from 128 to 256 to 512 entries.
    const depth = 260;
    const bounds = Bounds3.init(Vec3.init(-1, -1, 0), Vec3.init(1, 1, 262));
    var leaf = try builder.build(alloc);
    defer leaf.deinit(alloc);
    try t.expect(leaf.nodes.len == 1 and leaf.root_leaf_only);
    var deep = leaf;
    deep.nodes = try alloc.alloc(CWBVH8Node, depth + 2);
    defer alloc.free(deep.nodes);
    @memset(deep.nodes, .{});
    deep.nodes[depth + 1] = leaf.nodes[0];
    deep.root_leaf_only = false;
    deep.world_bounds = bounds;
    for (deep.nodes[0..depth], 0..) |*n, i| {
        n.valid_mask = 3;
        n.imask = 3;
        if (!types.float_as_double) {
            n.p = .{ -1, -1, 0 };
            n.e = .{ 127, 127, 128 };
        }
        for (0..2) |j| {
            n.leaf_kind[j] = .interior;
            if (types.float_as_double) {
                n.bmin_x[j] = -1;
                n.bmin_y[j] = -1;
                n.bmin_z[j] = 0;
                n.bmax_x[j] = 1;
                n.bmax_y[j] = 1;
                n.bmax_z[j] = 262;
            } else {
                n.qmin_x[j] = 0;
                n.qmin_y[j] = 0;
                n.qmin_z[j] = 0;
                n.qmax_x[j] = 2;
                n.qmax_y[j] = 2;
                n.qmax_z[j] = 131;
            }
        }
        n.leaf_idx[0] = @intCast(i + 1);
        n.leaf_idx[1] = if (i == 0) depth + 1 else depth;
    }

    // The kd-tree descends through successive z planes from 260 down to 1.
    // All lower intervals are empty. Only the upper child of the root can hit.
    var kd_leaf = try builder.buildKdTree(alloc, .{});
    defer kd_leaf.deinit(alloc);
    try t.expect(kd_leaf.nodes.len == 1 and kd_leaf.nodes[0].isLeaf());
    var kd = kd_leaf;
    kd.nodes = try alloc.alloc(KdTreeNode, 2 * depth + 1);
    defer alloc.free(kd.nodes);
    @memset(kd.nodes, .{});
    kd.world_bounds = bounds;
    kd.nodes[2 * depth] = kd_leaf.nodes[0];
    for (kd.nodes[0..depth], 0..) |*n, i| {
        const above: u32 = @intCast(2 * depth - i);
        n.flags = (above << 2) | 2;
        n.payload = .{ .split = @floatFromInt(depth - i) };
    }

    inline for (.{ &deep, &kd }) |tree| {
        var ray = Ray.init(Vec3.init(0, 0, -1), Vec3.init(0, 0, 1), 0, -1);
        const hit = tree.intersect(ray, 263, null, null, 0) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(Float, 262), hit.t_hit);
        try t.expectEqual(7, hit.si.material_id);
        try t.expectEqual(17, hit.si.face_index);
        try t.expect(tree.intersectP(ray, 263, null, null, 0));
        try t.expect(tree.intersect(ray, 261, null, null, 0) == null);
        try t.expect(!tree.intersectP(ray, 261, null, null, 0));
        ray.d = Vec3.init(1.0 / 512.0, 1.0 / 512.0, 1);
        try t.expect(tree.intersect(ray, 263, null, null, 0) == null);
        try t.expect(!tree.intersectP(ray, 263, null, null, 0));
    }
}
