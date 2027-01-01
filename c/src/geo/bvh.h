/*
 * geo/bvh.h — Parallel SAH BVH2 -> 128B Quantized CWBVH8 + AVX2 Tri8/AlphaTri8 + HotCurve + TLAS/BLAS
 * Zero-CRT freestanding C23 matching pbrt-v4 / v4o / pbrt-ll parity and SIMD throughput.
 */
#ifndef PBRT_GEO_BVH_H
#define PBRT_GEO_BVH_H

#include "core/bssrdf.h"
#include "core/film_camera.h"
#include "core/transform.h"
#include "core/vecmath.h"
#include "geo/shapes.h"
#include "sys/types.h"

/* ============================================================================
 * 1. Primitive Kinds & Per-Primitive Metadata
 * ============================================================================ */

typedef enum : u8 {
    PBRT_SHAPE_TRIANGLE = 0,
    PBRT_SHAPE_BLP      = 1,
    PBRT_SHAPE_SPHERE   = 2,
    PBRT_SHAPE_CYLINDER = 3,
    PBRT_SHAPE_DISK     = 4,
    PBRT_SHAPE_CURVE    = 5,
    PBRT_SHAPE_INSTANCE = 6,
} PbrtShapeKind;

typedef struct PbrtShapeGroup {
    i32           material_id;
    i32           area_light_id;
    i32           medium_inside;
    i32           medium_outside;
    i32           alpha_tex_id;
    u32           shape_id;   /* Mesh / analytic shape / instance or curve transform index */
    PbrtShapeKind shape_kind;
    u8            flags;      /* bit 0 = pure interface (no material/area_light/alpha) */
    u8            _pad[2];
} PbrtShapeGroup;
static_assert(sizeof(PbrtShapeGroup) == 28, "PbrtShapeGroup must be 28 bytes");

typedef struct PbrtPrimRef {
    u32 group_id;
    u32 prim_id; /* Local tri / patch / encoded curve ((parent_cid << 6) | seg_idx) / slot */
} PbrtPrimRef;
static_assert(sizeof(PbrtPrimRef) == 8, "PbrtPrimRef must be 8 bytes");

/* ============================================================================
 * 2. 128-Byte Aligned 8-Wide Compressed Wide BVH Node (Ylitie et al. / v4o / ll)
 * ============================================================================ */

typedef enum : u8 {
    PBRT_LEAF_EMPTY          = 0,
    PBRT_LEAF_INTERIOR       = 1,
    PBRT_LEAF_TRI8           = 2,  /* 1..8 opaque tris in tri8_verts[leaf_idx], count in meta[i] */
    PBRT_LEAF_TRI8_MULTI     = 3,  /* >8 opaque tris via multi_leaves[leaf_idx] */
    PBRT_LEAF_ALPHA8         = 4,  /* 1..8 alpha tris in alpha_verts/meta[leaf_idx], count in meta[i] */
    PBRT_LEAF_ALPHA8_MULTI   = 5,  /* >8 alpha tris via multi_leaves[leaf_idx] */
    PBRT_LEAF_CURVE          = 6,  /* 1..255 HotCurves at hot_curves[leaf_idx], count in meta[i] */
    PBRT_LEAF_CURVE_MULTI    = 7,  /* >255 HotCurves via multi_leaves[leaf_idx] */
    PBRT_LEAF_BLP            = 8,  /* 1..255 HotBLPs at hot_blps[leaf_idx], count in meta[i] */
    PBRT_LEAF_BLP_MULTI      = 9,  /* >255 HotBLPs via multi_leaves[leaf_idx] */
    PBRT_LEAF_INSTANCE       = 10, /* 1..255 HotInstances at hot_instances[leaf_idx], count in meta[i] */
    PBRT_LEAF_INSTANCE_MULTI = 11, /* >255 HotInstances via multi_leaves[leaf_idx] */
    PBRT_LEAF_GENERIC        = 12, /* Generic/analytic prims via multi_leaves[leaf_idx] -> generic_refs[] */
} PbrtBVHLeafKind;

/*
 * 128-byte (2-cache-line) conservatively quantized 8-wide CWBVH8 node:
 *   - Cache line 0 (bytes 0..63): 100% of AABB slab test data — origin p[3],
 *     biased u8 power-of-2 exponents e[3], valid_mask, and all 6 quantized bound arrays.
 *     Misses touch ONLY 1 cache line!
 *   - Cache line 1 (bytes 64..127): hit-only dispatch metadata (leaf_idx, leaf_kind, meta, etc.).
 */
#ifdef PBRT_FLOAT_AS_DOUBLE
typedef struct PbrtCWBVH8Node {
    /* Cache line 0..5: unquantized FP64 AABB bounds */
    alignas(64) Float bmin_x[8];
    Float bmax_x[8];
    Float bmin_y[8];
    Float bmax_y[8];
    Float bmin_z[8];
    Float bmax_z[8];
    /* Dispatch metadata */
    u32 leaf_idx[8];
    u8  leaf_kind[8];
    u8  meta[8];
    u8  visit[4][3];       /* 3-bit visit rank per child and direction octant */
    u8  valid_mask;
    u8  imask;
    u8  _pad[2];
} PbrtCWBVH8Node;
#else
typedef struct PbrtCWBVH8Node {
    /* Cache line 0 (bytes 0..63) */
    alignas(64) f32 p[3];   /*  0..11: quantized AABB origin (pmin) */
    u8  e[3];               /* 12..14: biased power-of-2 exponents (0 => 0.0f; b => 2^(b-127)) */
    u8  valid_mask;         /* 15:     8-bit bitmask of non-empty slots (internal | leaf) */
    u8  qmin_x[8];          /* 16..23 */
    u8  qmax_x[8];          /* 24..31 */
    u8  qmin_y[8];          /* 32..39 */
    u8  qmax_y[8];          /* 40..47 */
    u8  qmin_z[8];          /* 48..55 */
    u8  qmax_z[8];          /* 56..63 */
    /* Cache line 1 (bytes 64..127) */
    u32 leaf_idx[8];        /* 64..95:  child node idx (internal) or leaf block/item idx */
    u8  leaf_kind[8];       /* 96..103: PbrtBVHLeafKind */
    u8  meta[8];            /* 104..111: internal = 0x20|rank (0..7); leaf = inline count (1..255) */
    u8  visit[4][3];       /* 112..123: 3-bit visit rank per child, four octants */
    u8  imask;              /* 124: bitmask of internal child slots */
    u8  _pad[3];
} PbrtCWBVH8Node;
static_assert(sizeof(PbrtCWBVH8Node) == 128, "PbrtCWBVH8Node must be 128 bytes");
#endif

/* ============================================================================
 * 3. Cache-Hot SIMD Leaf Packets: Tri8, AlphaTri8, HotBLP, HotInstance
 * ============================================================================ */

/* 288-byte hot SoA 8-triangle vertex block (9 x 32B AVX2 loads; ZERO cold metadata) */
typedef struct PbrtTri8 {
    alignas(alignof(Float8)) Float8 p0[3];
    Float8 p1[3];
    Float8 p2[3];
} PbrtTri8;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(PbrtTri8) == 288, "PbrtTri8 must be 288 bytes");
#endif

/* Cold opaque Tri8 sidecar metadata (loaded ONLY on winning closest hit) */
typedef struct PbrtTri8Meta {
    u32 group_id[8];
    u32 local_tri[8];
} PbrtTri8Meta;

/* Warm AlphaTri8 sidecar metadata (loaded ONLY on candidate triangle hit) */
typedef struct PbrtAlphaTri8Meta {
    alignas(32) Vec2f uv0[8];
    Vec2f uv1[8];
    Vec2f uv2[8];
    i32   alpha_tex_id[8];
    i32   face_index[8];
    u32   group_id[8];
    u32   local_tri[8];
} PbrtAlphaTri8Meta;

/* 64-byte cache-hot bilinear patch record (1 cache line) */
typedef struct PbrtHotBLP {
    alignas(64) Vec3f p00;
    Vec3f p10, p01, p11;
    u32   group_id;
    i32   alpha_tex_id;
    i32   face_index;
    u32   local_patch;
} PbrtHotBLP;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(PbrtHotBLP) == 64, "PbrtHotBLP must be 64 bytes");
#endif

typedef struct PbrtMultiLeaf {
    u32 first;
    u32 count;
    u8  last_block_count; /* 1..8 for Tri8/AlphaTri8 multi-leaves */
    u8  _pad[3];
    Bounds3f bounds;       /* The entire leaf shares a single interval test. */
} PbrtMultiLeaf;

/* Forward declaration for 2-level TLAS/BLAS instancing */
typedef struct PbrtBVH PbrtBVH;

typedef struct PbrtBVHInstance {
    const PbrtBVH        *blas;
    Transform             render_from_obj;
    PbrtAnimatedTransform anim_render_from_obj;
    i32                   material_override;   /* -1 = keep BLAS primitive material_id */
    i32                   area_light_override; /* -1 = keep BLAS primitive area_light_id */
    i32                   medium_inside;       /* used when has_medium_override == true */
    i32                   medium_outside;      /* used when has_medium_override == true */
    bool                  has_medium_override;
    bool                  is_animated;
} PbrtBVHInstance;

/* Runtime 256-byte 64B-aligned hot instance record (size unchanged by anim_idx replacing _pad0) */
typedef struct PbrtHotInstance {
    alignas(64) const PbrtBVH *blas;
    Float            obj_from_render[3][4]; /* Hot cache line 0 ray xform */
    u32            flags;                 /* bit 0 = identity transform, bit 1 = animated transform */
    u32            anim_idx;              /* index into PbrtBVH::anim_xforms (UINT32_MAX if static) */
    Transform      render_from_obj;       /* Cold hit-only SI transform */
    i32            material_override;
    i32            area_light_override;
    i32            medium_inside;
    i32            medium_outside;
    bool           has_medium_override;
    u8             _pad[3];
    Bounds3f       leaf_bounds; /* Original binary bounds on the first instance of a leaf. */
} PbrtHotInstance;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(PbrtHotInstance) == 256, "PbrtHotInstance must be 256 bytes");
#endif

/* ============================================================================
 * 4. PbrtBVH Container & Builder API
 * ============================================================================ */

struct PbrtBVH {
    PbrtCWBVH8Node *nodes;
    struct PbrtKdNode *kd_nodes;
    u32 *kd_indices;
    u32 kd_depth;
    u32             n_nodes;
    Bounds3f        world_bounds;

    /* Opaque Tri8 leaves */
    PbrtTri8       *tri8_verts;
    PbrtTri8Meta   *tri8_meta;
    u32            *tri8_order;  /* Original binary splits within each packet. */
    u32             n_tri8_blocks;

    /* AlphaTri8 leaves */
    PbrtTri8          *alpha_verts;
    PbrtAlphaTri8Meta *alpha_meta;
    u32               *alpha_order;
    u32                n_alpha_blocks;

    /* Direct HotCurve leaves + optional ribbon normals side-table */
    Transform           *curve_xforms;
    PbrtHotCurve        *hot_curves;
    u32                 *hot_curve_ribbon_idx; /* nullptr if no ribbon curves */
    PbrtCurveRibbonData *curve_ribbons;        /* nullptr if no ribbon curves */
    u32                  n_hot_curves;
    u32                  n_curve_ribbons;

    /* Direct HotBLP leaves */
    PbrtHotBLP *hot_blps;
    u32         n_hot_blps;

    /* Direct HotInstance leaves (TLAS -> BLAS) */
    PbrtHotInstance       *hot_instances;
    u32                    n_hot_instances;
    PbrtAnimatedTransform *anim_xforms;
    u32                    n_anim_xforms;

    /* Multi-block & generic leaves */
    PbrtMultiLeaf *multi_leaves;
    u32            n_multi_leaves;
    PbrtPrimRef   *generic_refs;
    u32            n_generic_prims;

    /* Compact per-shape-group metadata table & referenced geometry arrays */
    PbrtShapeGroup *groups;
    u32             n_groups;

    const PbrtTriangleMesh      **trimeshes;
    u32                           n_trimeshes;
    const PbrtBilinearPatchMesh **blpmeshes;
    u32                           n_blpmeshes;

    /* Owned copies of analytic shapes */
    PbrtSphere   *spheres;
    u32           n_spheres;
    PbrtCylinder *cylinders;
    u32           n_cylinders;
    PbrtDisk     *disks;
    u32           n_disks;

    /* Fast traversal hints */
    bool has_tri8;
    bool has_hot_curves;
    bool root_leaf_only;
};

typedef enum {
    PBRT_ACCEL_SAH,
    PBRT_ACCEL_MIDDLE,
    PBRT_ACCEL_EQUAL,
    PBRT_ACCEL_KDTREE,
    PBRT_ACCEL_HLBVH,
} PbrtAccelMethod;

typedef struct {
    PbrtAccelMethod method;
    u32 max_node_prims;
    i32 isect_cost, traversal_cost, max_depth;
    Float empty_bonus;
} PbrtAccelOptions;

typedef struct PbrtBVHBuilder {
    PbrtAccelOptions options;

    PbrtShapeGroup               *groups;
    u32                           n_groups, cap_groups;

    PbrtPrimRef                  *prim_refs;
    u32                           n_prims, cap_prims;

    const PbrtTriangleMesh      **trimeshes;
    u32                           n_trimeshes, cap_trimeshes;
    const PbrtBilinearPatchMesh **blpmeshes;
    u32                           n_blpmeshes, cap_blpmeshes;

    PbrtSphere                   *spheres;
    u32                           n_spheres, cap_spheres;
    PbrtCylinder                 *cylinders;
    u32                           n_cylinders, cap_cylinders;
    PbrtDisk                     *disks;
    u32                           n_disks, cap_disks;

    Transform                    *curve_xforms;
    u32                           n_curve_xforms, cap_curve_xforms;
    PbrtCurve                    *curves;
    u32                           n_curves, cap_curves;

    PbrtBVHInstance              *instances;
    u32                           n_instances, cap_instances;

    bool                          has_ribbon_curves;
} PbrtBVHBuilder;

void pbrt_bvh_builder_init(PbrtBVHBuilder *b);
void pbrt_bvh_builder_destroy(PbrtBVHBuilder *b);
void pbrt_bvh_builder_set_prim_area_light(PbrtBVHBuilder *b, u32 prim_idx, i32 area_light_id);

u32 pbrt_bvh_builder_add_trimesh(PbrtBVHBuilder *b, const PbrtTriangleMesh *mesh,
                                 i32 material_id, i32 area_light_id,
                                 i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_blpmesh(PbrtBVHBuilder *b, const PbrtBilinearPatchMesh *mesh,
                                 i32 material_id, i32 area_light_id,
                                 i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_sphere(PbrtBVHBuilder *b, const PbrtSphere *sphere,
                                i32 material_id, i32 area_light_id,
                                i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_cylinder(PbrtBVHBuilder *b, const PbrtCylinder *cyl,
                                  i32 material_id, i32 area_light_id,
                                  i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_disk(PbrtBVHBuilder *b, const PbrtDisk *disk,
                              i32 material_id, i32 area_light_id,
                              i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_curves(PbrtBVHBuilder *b, const PbrtCurve *curves, i32 n_curves,
                                i32 material_id, i32 area_light_id,
                                i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_curves_xf(PbrtBVHBuilder *b, const PbrtCurve *curves, i32 n_curves,
                                const Transform *xf, i32 material_id, i32 area_light_id,
                                i32 medium_inside, i32 medium_outside, i32 alpha_tex_id);
u32 pbrt_bvh_builder_add_instance(PbrtBVHBuilder *b, const PbrtBVHInstance *inst);

bool pbrt_bvh_build(const PbrtBVHBuilder *b, PbrtBVH *out_bvh);
/* Destructive zero-copy build: moves group/geometry tables into out_bvh and frees builder memory early. */
bool pbrt_bvh_build_consume(PbrtBVHBuilder *b, PbrtBVH *out_bvh);

/* ============================================================================
 * 5. Public Ray Queries & BSSRDF Probe Callback
 * ============================================================================ */

bool     pbrt_bvh_intersect(const PbrtBVH *bvh, Ray ray, Float t_max,
                            PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
                            SurfaceInteraction *out_si, Float *out_t_hit);
bool     pbrt_bvh_intersect_p(const PbrtBVH *bvh, Ray ray, Float t_max,
                              PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u);

typedef struct PbrtBVHBSSRDFProbeCtx {
    const PbrtBVH  *bvh;
    i32             target_material_id;
    Float             time;
    PbrtAlphaEvalFn alpha_fn;
    void           *alpha_ctx;
    Float             alpha_u;
} PbrtBVHBSSRDFProbeCtx;

/* Exact PbrtBSSRDFProbeFn callback signature from core/bssrdf.h */
u64      pbrt_bvh_probe_bssrdf(void *bvh_probe_ctx, Vec3f p0, Vec3f p1,
                               BSSRDFProbeHit *hit, u64 seed);

Bounds3f pbrt_bvh_bounds(const PbrtBVH *bvh);
void     pbrt_bvh_destroy(PbrtBVH *bvh);

#endif /* PBRT_GEO_BVH_H */
