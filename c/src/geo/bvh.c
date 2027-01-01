/*
 * geo/bvh.c — Parallel SAH BVH2 -> 128B Quantized CWBVH8 + AVX2 Tri8/AlphaTri8 + HotCurve + TLAS/BLAS
 * Zero-CRT freestanding C23 matching pbrt-v4 / v4o / pbrt-ll parity and SIMD throughput.
 */
#include "geo/bvh.h"
#include "geo/primitive_order.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"
#include "sys/syscall.h"

/* ============================================================================
 * 1. Freestanding SIMD Vector Helpers (f32x4 / f32x8, Zero glibc/immintrin)
 * ============================================================================ */

typedef u8 u8x4 __attribute__((ext_vector_type(4), aligned(1)));
typedef u8 u8x8 __attribute__((ext_vector_type(8), aligned(8)));

PBRT_INLINE Float4 v4_splat(Float x) { return (Float4){ x, x, x, x }; }
PBRT_INLINE Float4 v4_min(Float4 a, Float4 b) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && defined(__SSE__)
    return __builtin_ia32_minps(a, b);
#else
    return a < b ? a : b;
#endif
}
PBRT_INLINE Float4 v4_max(Float4 a, Float4 b) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && defined(__SSE__)
    return __builtin_ia32_maxps(a, b);
#else
    return a > b ? a : b;
#endif
}

PBRT_INLINE Float8 v8_splat(Float x) { return (Float8){ x, x, x, x, x, x, x, x }; }
PBRT_INLINE Float8 v8_min(Float8 a, Float8 b) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && (defined(__AVX2__) || defined(__AVX__))
    return __builtin_ia32_minps256(a, b);
#else
    return a < b ? a : b;
#endif
}
PBRT_INLINE Float8 v8_max(Float8 a, Float8 b) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && (defined(__AVX2__) || defined(__AVX__))
    return __builtin_ia32_maxps256(a, b);
#else
    return a > b ? a : b;
#endif
}
PBRT_INLINE Float8 v8_abs(Float8 a) { return __builtin_elementwise_abs(a); }
PBRT_INLINE Float8 v8_fma(Float8 a, Float8 b, Float8 c) { return __builtin_elementwise_fma(a, b, c); }

#ifdef PBRT_FLOAT_AS_DOUBLE
#define BVH_BMIN_X bmin_x
#define BVH_BMAX_X bmax_x
#define BVH_BMIN_Y bmin_y
#define BVH_BMAX_Y bmax_y
#define BVH_BMIN_Z bmin_z
#define BVH_BMAX_Z bmax_z
PBRT_INLINE Float8 v8_load_b(const void *p) {
    Float8 v;
    __builtin_memcpy(&v, p, sizeof(v));
    return v;
}
#else
#define BVH_BMIN_X qmin_x
#define BVH_BMAX_X qmax_x
#define BVH_BMIN_Y qmin_y
#define BVH_BMAX_Y qmax_y
#define BVH_BMIN_Z qmin_z
#define BVH_BMAX_Z qmax_z
PBRT_INLINE f32x8 v8_load_q8(const u8 *p) {
    u8x8 q;
    __builtin_memcpy(&q, p, 8);
    return __builtin_convertvector(q, f32x8);
}
#endif

PBRT_INLINE u32 v8_movemask(FloatMask8 m) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && (defined(__AVX2__) || defined(__AVX__))
    f32x8 mf;
    __builtin_memcpy(&mf, &m, sizeof(mf));
    return (u32)__builtin_ia32_movmskps256(mf);
#else
    u32 r = 0u;
    for (i32 i = 0; i < 8; ++i)
        if (m[i] < 0) r |= (1u << i);
    return r;
#endif
}

PBRT_INLINE Float8 v8_diff_of_prod(Float8 a, Float8 b, Float8 c, Float8 d) {
    Float8 cd = c * d;
    Float8 dop = v8_fma(a, b, -cd);
    Float8 err = v8_fma(-c, d, cd);
    return dop + err;
}

#ifndef PBRT_FLOAT_AS_DOUBLE
PBRT_INLINE f32 decode_cwbvh_scale(u8 exp_biased) {
    /* exp_biased == 0 => 0x00000000 => +0.0f; 1..254 => 2^(exp_biased - 127) */
    return u32_to_f32((u32)exp_biased << 23);
}
#endif

/* ============================================================================
 * 2. Dynamic Builder Helpers
 * ============================================================================ */

PBRT_NORETURN PBRT_COLD static void bvh_fatal(const char *msg) {
    sys_write(2, msg, strlen(msg));
    sys_exit_group(1);
}

static usize bvh_bytes(usize count, usize elem_size) {
    usize bytes;
    /* Leave room for allocator metadata, alignment and page rounding. */
    if (ckd_mul(&bytes, count, elem_size) || bytes > PTRDIFF_MAX)
        bvh_fatal("BVH array size overflow\n");
    return bytes;
}

static void *bvh_alloc(usize count, usize elem_size, usize alignment) {
    void *p = sys_alloc_aligned(bvh_bytes(count, elem_size), alignment);
    if (!p) bvh_fatal("BVH allocation failed (out of memory)\n");
    return p;
}

static void *bvh_grow(void *ptr, u32 *cap, u32 need, usize elem_size) {
    u32 next;
    if (ckd_add(&next, *cap, usize_max(*cap >> 1, 16u)))
        next = need; /* Skip optional spare capacity near UINT32_MAX. */
    if (next < need) next = need;
    void *tmp = sys_realloc(ptr, bvh_bytes(next, elem_size));
    if (!tmp) bvh_fatal("BVH reallocation failed (out of memory)\n");
    *cap = next;
    return tmp;
}

#define BVH_VEC_GROW(ptr, len, cap, extra, T)                         \
    do {                                                              \
        u32 _need;                                                    \
        if (ckd_add(&_need, (len), (extra)))                          \
            bvh_fatal("BVH capacity overflow\n");                     \
        if (_need > (cap))                                            \
            (ptr) = bvh_grow((ptr), &(cap), _need, sizeof(T));        \
    } while (0)

static u32 builder_push_group(PbrtBVHBuilder *b, PbrtShapeGroup grp) {
    BVH_VEC_GROW(b->groups, b->n_groups, b->cap_groups, 1u, PbrtShapeGroup);
    u32 gid = b->n_groups++;
    b->groups[gid] = grp;
    return gid;
}

void pbrt_bvh_builder_init(PbrtBVHBuilder *b) {
    memset(b, 0, sizeof(*b));
}

void pbrt_bvh_builder_destroy(PbrtBVHBuilder *b) {
    if (!b) return;
    sys_free(b->groups);
    sys_free(b->curve_xforms);
    sys_free(b->prim_refs);
    sys_free(b->trimeshes);
    sys_free(b->blpmeshes);
    sys_free(b->spheres);
    sys_free(b->cylinders);
    sys_free(b->disks);
    sys_free(b->curves);
    sys_free(b->instances);
    memset(b, 0, sizeof(*b));
}

void pbrt_bvh_builder_set_prim_area_light(PbrtBVHBuilder *b, u32 prim_idx, i32 area_light_id) {
    if (!b || prim_idx >= b->n_prims) return;
    PbrtPrimRef *ref = &b->prim_refs[prim_idx];
    PbrtShapeGroup g = b->groups[ref->group_id];
    if (g.area_light_id == area_light_id) return;
    g.area_light_id = area_light_id;
    ref->group_id = builder_push_group(b, g);
}

u32 pbrt_bvh_builder_add_trimesh(PbrtBVHBuilder *b, const PbrtTriangleMesh *mesh,
                                 i32 material_id, i32 area_light_id,
                                 i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    if (!mesh || mesh->n_tris <= 0) return UINT32_MAX;
    BVH_VEC_GROW(b->trimeshes, b->n_trimeshes, b->cap_trimeshes, 1u, const PbrtTriangleMesh *);
    u32 sid = b->n_trimeshes++;
    b->trimeshes[sid] = mesh;

    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = material_id,
        .area_light_id  = area_light_id,
        .medium_inside  = medium_inside,
        .medium_outside = medium_outside,
        .alpha_tex_id   = alpha_tex_id,
        .shape_id       = sid,
        .shape_kind     = PBRT_SHAPE_TRIANGLE,
        ._pad           = {0},
    });

    u32 nt = (u32)mesh->n_tris;
    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, nt, PbrtPrimRef);
    PbrtPrimRef *dst = &b->prim_refs[b->n_prims];
    for (u32 t = 0; t < nt; ++t)
        dst[t] = (PbrtPrimRef){ gid, t };
    b->n_prims += nt;
    return sid;
}

u32 pbrt_bvh_builder_add_blpmesh(PbrtBVHBuilder *b, const PbrtBilinearPatchMesh *mesh,
                                 i32 material_id, i32 area_light_id,
                                 i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    if (!mesh || mesh->n_patches <= 0) return UINT32_MAX;
    BVH_VEC_GROW(b->blpmeshes, b->n_blpmeshes, b->cap_blpmeshes, 1u, const PbrtBilinearPatchMesh *);
    u32 sid = b->n_blpmeshes++;
    b->blpmeshes[sid] = mesh;

    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = material_id,
        .area_light_id  = area_light_id,
        .medium_inside  = medium_inside,
        .medium_outside = medium_outside,
        .alpha_tex_id   = alpha_tex_id,
        .shape_id       = sid,
        .shape_kind     = PBRT_SHAPE_BLP,
        ._pad           = {0},
    });

    u32 np = (u32)mesh->n_patches;
    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, np, PbrtPrimRef);
    PbrtPrimRef *dst = &b->prim_refs[b->n_prims];
    for (u32 p = 0; p < np; ++p)
        dst[p] = (PbrtPrimRef){ gid, p };
    b->n_prims += np;
    return sid;
}

u32 pbrt_bvh_builder_add_sphere(PbrtBVHBuilder *b, const PbrtSphere *sphere,
                                i32 material_id, i32 area_light_id,
                                i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    if (!sphere) return UINT32_MAX;
    BVH_VEC_GROW(b->spheres, b->n_spheres, b->cap_spheres, 1u, PbrtSphere);
    u32 sid = b->n_spheres++;
    b->spheres[sid] = *sphere;

    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = material_id,
        .area_light_id  = area_light_id,
        .medium_inside  = medium_inside,
        .medium_outside = medium_outside,
        .alpha_tex_id   = alpha_tex_id,
        .shape_id       = sid,
        .shape_kind     = PBRT_SHAPE_SPHERE,
        ._pad           = {0},
    });

    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, 1u, PbrtPrimRef);
    b->prim_refs[b->n_prims++] = (PbrtPrimRef){ gid, 0u };
    return sid;
}

u32 pbrt_bvh_builder_add_cylinder(PbrtBVHBuilder *b, const PbrtCylinder *cyl,
                                  i32 material_id, i32 area_light_id,
                                  i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    if (!cyl) return UINT32_MAX;
    BVH_VEC_GROW(b->cylinders, b->n_cylinders, b->cap_cylinders, 1u, PbrtCylinder);
    u32 sid = b->n_cylinders++;
    b->cylinders[sid] = *cyl;

    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = material_id,
        .area_light_id  = area_light_id,
        .medium_inside  = medium_inside,
        .medium_outside = medium_outside,
        .alpha_tex_id   = alpha_tex_id,
        .shape_id       = sid,
        .shape_kind     = PBRT_SHAPE_CYLINDER,
        ._pad           = {0},
    });

    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, 1u, PbrtPrimRef);
    b->prim_refs[b->n_prims++] = (PbrtPrimRef){ gid, 0u };
    return sid;
}

u32 pbrt_bvh_builder_add_disk(PbrtBVHBuilder *b, const PbrtDisk *disk,
                              i32 material_id, i32 area_light_id,
                              i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    if (!disk) return UINT32_MAX;
    BVH_VEC_GROW(b->disks, b->n_disks, b->cap_disks, 1u, PbrtDisk);
    u32 sid = b->n_disks++;
    b->disks[sid] = *disk;

    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = material_id,
        .area_light_id  = area_light_id,
        .medium_inside  = medium_inside,
        .medium_outside = medium_outside,
        .alpha_tex_id   = alpha_tex_id,
        .shape_id       = sid,
        .shape_kind     = PBRT_SHAPE_DISK,
        ._pad           = {0},
    });

    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, 1u, PbrtPrimRef);
    b->prim_refs[b->n_prims++] = (PbrtPrimRef){ gid, 0u };
    return sid;
}

u32 pbrt_bvh_builder_add_curves(PbrtBVHBuilder *b, const PbrtCurve *curves, i32 n_curves,
                                i32 material_id, i32 area_light_id,
                                i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    Transform identity = xf_identity();
    return pbrt_bvh_builder_add_curves_xf(b, curves, n_curves, &identity, material_id, area_light_id,
                                           medium_inside, medium_outside, alpha_tex_id);
}

u32 pbrt_bvh_builder_add_curves_xf(PbrtBVHBuilder *b, const PbrtCurve *curves, i32 n_curves,
                                   const Transform *xf, i32 material_id, i32 area_light_id,
                                   i32 medium_inside, i32 medium_outside, i32 alpha_tex_id) {
    if (!curves || n_curves <= 0) return UINT32_MAX;
    BVH_VEC_GROW(b->curve_xforms, b->n_curve_xforms, b->cap_curve_xforms, 1, Transform);
    u32 xid = b->n_curve_xforms++;
    b->curve_xforms[xid] = *xf;
    u32 first_cid = b->n_curves;
    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = material_id,
        .area_light_id  = area_light_id,
        .medium_inside  = medium_inside,
        .medium_outside = medium_outside,
        .alpha_tex_id   = alpha_tex_id,
        .shape_id       = xid,
        .shape_kind     = PBRT_SHAPE_CURVE,
        ._pad           = {0},
    });

    u64 add_curves = 0, add_prims = 0;
    for (i32 i = 0; i < n_curves; ++i) {
        if (curves[i].type == PBRT_CURVE_RIBBON) b->has_ribbon_curves = true;
        u8 sd = curves[i].split_depth;
        if (sd <= 6u) {
            add_curves += 1u;
            add_prims  += (1u << sd);
        } else {
            u32 n_segs = 1u << (sd > 10u ? 10u : sd);
            add_curves += n_segs;
            add_prims  += n_segs;
        }
    }
    if (b->n_curves + add_curves > (1u << 26))
        bvh_fatal("BVH expanded curve count exceeds 26-bit ID range\n");
    BVH_VEC_GROW(b->curves, b->n_curves, b->cap_curves, add_curves, PbrtCurve);
    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, add_prims, PbrtPrimRef);

    for (i32 i = 0; i < n_curves; ++i) {
        u8 sd = curves[i].split_depth;
        if (sd <= 6u) {
            u32 cid = b->n_curves++;
            b->curves[cid] = curves[i];
            u32 n_segs = 1u << sd;
            u32 enc_base = cid << 6;
            for (u32 s = 0; s < n_segs; ++s)
                b->prim_refs[b->n_prims++] = (PbrtPrimRef){ gid, enc_base | s };
        } else {
            u32 n_segs = 1u << (sd > 10u ? 10u : sd);
            u32 base_cid = b->n_curves;
            pbrt_curve_split(&curves[i], &b->curves[base_cid]);
            b->n_curves += n_segs;
            for (u32 s = 0; s < n_segs; ++s)
                b->prim_refs[b->n_prims++] = (PbrtPrimRef){ gid, (base_cid + s) << 6 };
        }
    }
    return first_cid;
}

u32 pbrt_bvh_builder_add_instance(PbrtBVHBuilder *b, const PbrtBVHInstance *inst) {
    if (!inst || !inst->blas || inst->blas->n_nodes == 0) return UINT32_MAX;
    BVH_VEC_GROW(b->instances, b->n_instances, b->cap_instances, 1u, PbrtBVHInstance);
    u32 iid = b->n_instances++;
    b->instances[iid] = *inst;

    u32 gid = builder_push_group(b, (PbrtShapeGroup){
        .material_id    = inst->material_override,
        .area_light_id  = inst->area_light_override,
        .medium_inside  = inst->medium_inside,
        .medium_outside = inst->medium_outside,
        .alpha_tex_id   = -1,
        .shape_id       = iid,
        .shape_kind     = PBRT_SHAPE_INSTANCE,
        ._pad           = {0},
    });

    BVH_VEC_GROW(b->prim_refs, b->n_prims, b->cap_prims, 1u, PbrtPrimRef);
    b->prim_refs[b->n_prims++] = (PbrtPrimRef){ gid, iid };
    return iid;
}

/* ============================================================================
 * 3. Parallel 12-Bucket SAH BVH2 Builder
 * ============================================================================ */

typedef struct BVHBuildPrim {
    alignas(32) Float pmin[3];
    u32 prim_index;
    Float pmax[3];
    u32 _pad;
} BVHBuildPrim;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(BVHBuildPrim) == 32, "BVHBuildPrim must be 32 bytes");
static_assert(alignof(BVHBuildPrim) == 32, "BVHBuildPrim must be 32-byte aligned");
#endif

typedef struct SimdBox {
    alignas(alignof(Float4)) Float4 bmin;
    Float4 bmax;
} SimdBox;

PBRT_INLINE SimdBox simd_box_empty(void) {
    return (SimdBox){
        (Float4){ PBRT_INF, PBRT_INF, PBRT_INF, PBRT_F(0.0) },
        (Float4){ -PBRT_INF, -PBRT_INF, -PBRT_INF, PBRT_F(0.0) }
    };
}

PBRT_INLINE Float4 bprim_min4(const BVHBuildPrim *bp) {
    return (Float4){ bp->pmin[0], bp->pmin[1], bp->pmin[2], PBRT_F(0.0) };
}

PBRT_INLINE Float4 bprim_max4(const BVHBuildPrim *bp) {
    return (Float4){ bp->pmax[0], bp->pmax[1], bp->pmax[2], PBRT_F(0.0) };
}

PBRT_INLINE void simd_box_accum(SimdBox *b, SimdBox *c2, const BVHBuildPrim *bp) {
    Float4 mn = bprim_min4(bp);
    Float4 mx = bprim_max4(bp);
    b->bmin = v4_min(b->bmin, mn);
    b->bmax = v4_max(b->bmax, mx);
    Float4 c2v = mn * PBRT_F(0.5) + mx * PBRT_F(0.5);
    c2->bmin = v4_min(c2->bmin, c2v);
    c2->bmax = v4_max(c2->bmax, c2v);
}

PBRT_INLINE void simd_box_union(SimdBox *dst, SimdBox o) {
    dst->bmin = v4_min(dst->bmin, o.bmin);
    dst->bmax = v4_max(dst->bmax, o.bmax);
}

PBRT_INLINE Bounds3f simd_box_to_bounds3f(SimdBox b) {
    return (Bounds3f){ { b.bmin[0], b.bmin[1], b.bmin[2] },
                       { b.bmax[0], b.bmax[1], b.bmax[2] } };
}

PBRT_INLINE Float simd_box_sa(SimdBox b) {
    Float4 d = b.bmax - b.bmin;
    if (d[0] < PBRT_F(0.0) || d[1] < PBRT_F(0.0) || d[2] < PBRT_F(0.0)) return PBRT_F(0.0);
    return PBRT_F(2.0) * (d[0] * d[1] + d[0] * d[2] + d[1] * d[2]);
}

PBRT_INLINE i32 simd_box_max_dim(SimdBox b) {
    Float4 d = b.bmax - b.bmin;
    return (d[0] > d[1]) ? ((d[0] > d[2]) ? 0 : 2) : ((d[1] > d[2]) ? 1 : 2);
}

static Bounds3f builder_prim_bounds(const PbrtBVHBuilder *b, u32 pi) {
    const PbrtPrimRef *ref = &b->prim_refs[pi];
    const PbrtShapeGroup *g = &b->groups[ref->group_id];
    switch (g->shape_kind) {
    case PBRT_SHAPE_TRIANGLE:
        return pbrt_triangle_bounds(b->trimeshes[g->shape_id], (i32)ref->prim_id);
    case PBRT_SHAPE_BLP:
        return pbrt_blp_bounds(b->blpmeshes[g->shape_id], (i32)ref->prim_id);
    case PBRT_SHAPE_SPHERE:
        return pbrt_sphere_bounds(&b->spheres[g->shape_id]);
    case PBRT_SHAPE_CYLINDER:
        return pbrt_cylinder_bounds(&b->cylinders[g->shape_id]);
    case PBRT_SHAPE_DISK:
        return pbrt_disk_bounds(&b->disks[g->shape_id]);
    case PBRT_SHAPE_CURVE: {
        PbrtCurve seg;
        pbrt_curve_extract_subseg(&b->curves[ref->prim_id >> 6], ref->prim_id & 63u, &seg);
        return xf_bounds(&b->curve_xforms[g->shape_id], pbrt_curve_bounds(&seg));
    }
    case PBRT_SHAPE_INSTANCE: {
        const PbrtBVHInstance *inst = &b->instances[g->shape_id];
        if (inst->is_animated)
            return pbrt_anim_xf_motion_bounds(&inst->anim_render_from_obj, inst->blas->world_bounds);
        return xf_bounds(&inst->render_from_obj, inst->blas->world_bounds);
    }
    }
    return bounds3f_empty();
}

typedef struct FillBuildPrimsCtx {
    const PbrtBVHBuilder *b;
    BVHBuildPrim         *bprims;
} FillBuildPrimsCtx;

static void fill_bprims_worker(i64 start, i64 end, i32 tid, void *vctx) {
    (void)tid;
    FillBuildPrimsCtx *ctx = (FillBuildPrimsCtx *)vctx;
    for (i64 i = start; i < end; ++i) {
        Bounds3f box = builder_prim_bounds(ctx->b, (u32)i);
        ctx->bprims[i] = (BVHBuildPrim){
            .pmin = { box.pmin.x, box.pmin.y, box.pmin.z },
            .prim_index = (u32)i,
            .pmax = { box.pmax.x, box.pmax.y, box.pmax.z },
            ._pad = 0u,
        };
    }
}

static void compute_range_bounds(const BVHBuildPrim *bprims, u32 start, u32 end,
                                 SimdBox *out_b, SimdBox *out_c2) {
    SimdBox b = simd_box_empty(), c2 = simd_box_empty();
    for (u32 i = start; i < end; ++i)
        simd_box_accum(&b, &c2, &bprims[i]);
    *out_b = b;
    *out_c2 = c2;
}

PBRT_INLINE Float prim_center(const BVHBuildPrim *p, i32 dim) {
    return PBRT_F(0.5) * p->pmin[dim] + PBRT_F(0.5) * p->pmax[dim];
}

// Offset() divides before scaling by the bucket count. Multiplication by
// a rounded reciprocal can move a primitive to an adjacent bucket.
PBRT_INLINE Float bucket_coord(Float x, Float lo, Float extent) {
    Float v = PBRT_F(12.0) * ((x - lo) / extent);
    return c_isfinite(v) ? v : (x > lo ? PBRT_F(12.0) : PBRT_F(0.0));
}

/* Hoare 2-pointer in-place partition computing exact Left & Right (bounds, c2bounds) in 1 pass */
static u32 hoare_partition_bounds(BVHBuildPrim *bprims, u32 start, u32 end,
                                  i32 dim, Float c2min, Float extent, Float thresh,
                                  SimdBox *lb, SimdBox *lc2, SimdBox *rb, SimdBox *rc2) {
    SimdBox lB = simd_box_empty(), lC = simd_box_empty();
    SimdBox rB = simd_box_empty(), rC = simd_box_empty();
    u32 i = start, j = end;
    for (;;) {
        while (i < j) {
            Float c2a = prim_center(&bprims[i], dim);
            if (bucket_coord(c2a, c2min, extent) >= thresh) break;
            simd_box_accum(&lB, &lC, &bprims[i]);
            ++i;
        }
        while (i < j) {
            Float c2a = prim_center(&bprims[j - 1], dim);
            if (bucket_coord(c2a, c2min, extent) < thresh) break;
            --j;
            simd_box_accum(&rB, &rC, &bprims[j]);
        }
        if (i >= j) break;
        --j;
        BVHBuildPrim tmp = bprims[i];
        bprims[i] = bprims[j];
        bprims[j] = tmp;
        simd_box_accum(&lB, &lC, &bprims[i]);
        simd_box_accum(&rB, &rC, &bprims[j]);
        ++i;
    }
    *lb = lB; *lc2 = lC;
    *rb = rB; *rc2 = rC;
    return i;
}

enum : u8 {
    NODE_KIND_TRI_OPAQUE = 0,
    NODE_KIND_TRI_ALPHA  = 1,
    NODE_KIND_CURVE      = 2,
    NODE_KIND_BLP        = 3,
    NODE_KIND_INSTANCE   = 4,
    NODE_KIND_GENERIC    = 5,
};

typedef struct BVH2Node {
    Bounds3f bounds;
    union {
        struct { i32 c0, c1; };              /* child indices in bvh2_nodes[] if interior */
        struct { u32 first_prim, n_prims; }; /* start/count in prim_order[] if leaf */
    };
    u32      subtree_prims; /* filled during bottom-up classification */
    u8       is_leaf;       /* 1 if leaf, 0 if interior */
    u8       kind;          /* NODE_KIND_* */
    u8       collapse;      /* 1 => collapse whole subtree into 1 CWBVH8 leaf */
    u8       axis;          /* original binary split dimension */
} BVH2Node;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(BVH2Node) == 40, "BVH2Node must be 40 bytes");
#endif

typedef struct {
    PbrtAccelMethod method;
    PrimitiveKey *keys;
} BVHSplit;

static u32 split_centroids(BVHBuildPrim *prims, u32 n, i32 dim, Float lo, Float hi,
                           const BVHSplit *split) {
    if (split->method == PBRT_ACCEL_MIDDLE) {
        const Float middle = (lo + hi) / 2;
        u32 i = 0, j = n;
        for (;;) {
            while (i < j && prim_center(&prims[i], dim) < middle) ++i;
            while (i < j && !(prim_center(&prims[j - 1], dim) < middle)) --j;
            if (i == j) break;
            BVHBuildPrim temp = prims[i];
            prims[i++] = prims[--j];
            prims[j] = temp;
        }
        if (i && i != n) return i;
    }
    PrimitiveKey *keys = split->keys;
    for (u32 i = 0; i < n; ++i)
        keys[i] = (PrimitiveKey){ .value = prim_center(&prims[i], dim), .index = i };
    key_select(keys, n, n / 2);
    // Apply the permutation in cycles using the scratch indices as marks.
    for (u32 i = 0; i < n; ++i) {
        if (keys[i].index == i) continue;
        BVHBuildPrim tmp = prims[i];
        u32 j = i;
        while (keys[j].index != i) {
            u32 from = keys[j].index;
            prims[j] = prims[from];
            keys[j].index = j;
            j = from;
        }
        prims[j] = tmp;
        keys[j].index = j;
    }
    return n / 2;
}

static i32 bvh2_build_rec(BVHBuildPrim *bprims, u32 start, u32 end, i32 depth, u32 sah_leaf_max,
                          const BVHSplit *split,
                          SimdBox b_in, SimdBox c2_in, BVH2Node *nodes, u32 *node_cnt) {
    i32 my_idx = (i32)(*node_cnt)++;
    BVH2Node *node = &nodes[my_idx];
    node->bounds = simd_box_to_bounds3f(b_in);
    u32 n = end - start;

    if (n == 1u || depth >= 120 || simd_box_sa(b_in) == PBRT_F(0.0)) {
        node->is_leaf = 1u;
        node->first_prim = start;
        node->n_prims = n;
        return my_idx;
    }

    i32 dim = simd_box_max_dim(c2_in);
    node->axis = (u8)dim;
    Float c2min = c2_in.bmin[dim];
    Float c2max = c2_in.bmax[dim];
    Float c2ext = c2max - c2min;

    if (!(c2ext > PBRT_F(0.0))) {
        node->is_leaf = 1u;
        node->first_prim = start;
        node->n_prims = n;
        return my_idx;
    }
    if (split || depth >= 64) {
        u32 mid = start + (split ? split_centroids(bprims + start, n, dim, c2min, c2max, split)
                                 : (n >> 1));
        SimdBox lb, lc2, rb, rc2;
        compute_range_bounds(bprims, start, mid, &lb, &lc2);
        compute_range_bounds(bprims, mid, end, &rb, &rc2);
        node->is_leaf = 0u;
        i32 c0 = bvh2_build_rec(bprims, start, mid, depth + 1, sah_leaf_max, split, lb, lc2, nodes, node_cnt);
        i32 c1 = bvh2_build_rec(bprims, mid, end, depth + 1, sah_leaf_max, split, rb, rc2, nodes, node_cnt);
        nodes[my_idx].c0 = c0;
        nodes[my_idx].c1 = c1;
        return my_idx;
    }

    if (n == 2u) {
        Float c0a = prim_center(&bprims[start], dim);
        Float c1a = prim_center(&bprims[start + 1], dim);
        if (c0a > c1a) {
            BVHBuildPrim tmp = bprims[start];
            bprims[start] = bprims[start + 1];
            bprims[start + 1] = tmp;
        }
        SimdBox lb = simd_box_empty(), lc2 = simd_box_empty();
        SimdBox rb = simd_box_empty(), rc2 = simd_box_empty();
        simd_box_accum(&lb, &lc2, &bprims[start]);
        simd_box_accum(&rb, &rc2, &bprims[start + 1]);
        node->is_leaf = 0u;
        i32 c0 = bvh2_build_rec(bprims, start, start + 1, depth + 1, sah_leaf_max, split, lb, lc2, nodes, node_cnt);
        i32 c1 = bvh2_build_rec(bprims, start + 1, end, depth + 1, sah_leaf_max, split, rb, rc2, nodes, node_cnt);
        nodes[my_idx].c0 = c0;
        nodes[my_idx].c1 = c1;
        return my_idx;
    }

    /* 12-Bucket SAH Binning */
    constexpr i32 N_BUCKETS = 12;
    SimdBox bk_box[N_BUCKETS];
    u32     bk_cnt[N_BUCKETS];
    for (i32 k = 0; k < N_BUCKETS; ++k) {
        bk_box[k] = simd_box_empty();
        bk_cnt[k] = 0u;
    }

    Float extent = c2ext;
    for (u32 i = start; i < end; ++i) {
        Float c2a = prim_center(&bprims[i], dim);
        i32 bi = (i32)(bucket_coord(c2a, c2min, extent));
        if (bi < 0) bi = 0;
        if (bi >= N_BUCKETS) bi = N_BUCKETS - 1;
        bk_box[bi].bmin = v4_min(bk_box[bi].bmin, bprim_min4(&bprims[i]));
        bk_box[bi].bmax = v4_max(bk_box[bi].bmax, bprim_max4(&bprims[i]));
        ++bk_cnt[bi];
    }

    Float cost[N_BUCKETS - 1];
    SimdBox cur_b = simd_box_empty();
    u32 cur_c = 0;
    for (i32 k = 0; k < N_BUCKETS - 1; ++k) {
        simd_box_union(&cur_b, bk_box[k]);
        cur_c += bk_cnt[k];
        cost[k] = (Float)cur_c * simd_box_sa(cur_b);
    }
    cur_b = simd_box_empty();
    cur_c = 0;
    for (i32 k = N_BUCKETS - 1; k >= 1; --k) {
        simd_box_union(&cur_b, bk_box[k]);
        cur_c += bk_cnt[k];
        cost[k - 1] += (Float)cur_c * simd_box_sa(cur_b);
    }

    i32 best_split = 0;
    Float min_cost = cost[0];
    for (i32 k = 1; k < N_BUCKETS - 1; ++k) {
        if (cost[k] < min_cost) {
            min_cost = cost[k];
            best_split = k;
        }
    }

    Float sa_tot = simd_box_sa(b_in);
    Float leaf_cost = (Float)n;
    Float split_cost = (sa_tot > PBRT_F(0.0)) ? (PBRT_F(0.5) + min_cost / sa_tot) : PBRT_F(0.0);
    if (n <= sah_leaf_max && !(split_cost < leaf_cost)) {
        node->is_leaf = 1u;
        node->first_prim = start;
        node->n_prims = n;
        return my_idx;
    }

    SimdBox lb, lc2, rb, rc2;
    Float thresh = (Float)(best_split + 1);
    u32 mid = hoare_partition_bounds(bprims, start, end, dim, c2min, extent, thresh,
                                     &lb, &lc2, &rb, &rc2);
    if (mid == start || mid == end) {
        mid = start + (n >> 1);
        compute_range_bounds(bprims, start, mid, &lb, &lc2);
        compute_range_bounds(bprims, mid, end, &rb, &rc2);
    }

    node->is_leaf = 0u;
    i32 c0 = bvh2_build_rec(bprims, start, mid, depth + 1, sah_leaf_max, split, lb, lc2, nodes, node_cnt);
    i32 c1 = bvh2_build_rec(bprims, mid, end, depth + 1, sah_leaf_max, split, rb, rc2, nodes, node_cnt);
    nodes[my_idx].c0 = c0;
    nodes[my_idx].c1 = c1;
    return my_idx;
}

/* Parallel top-frontier SAH BVH2 build (parallel binning + ranked in-place Hoare partition) */
constexpr i32 BVH2_MAX_TASKS        = 128;
constexpr i32 BVH2_PAR_SLICES       = 32;
constexpr u32 BVH2_PAR_THRESH       = 32768u;
constexpr i32 BVH2_HOARE_MAX_CHUNKS = 128;

typedef struct BVH2Task {
    i32     parent_node;
    i32     child_slot; /* 0 or 1 */
    u32     start, end;
    i32     depth;
    SimdBox box, c2box;
    u32     node_slice_base;
} BVH2Task;

typedef struct BVH2BoundsParCtx {
    const BVHBuildPrim *src;
    u32                 start;
    u32                 len;
    i32                 n_slices;
    SimdBox             slice_b[BVH2_PAR_SLICES];
    SimdBox             slice_c2[BVH2_PAR_SLICES];
} BVH2BoundsParCtx;

static void bvh2_bounds_slice_worker(i64 s0, i64 s1, i32 tid, void *vctx) {
    (void)tid;
    BVH2BoundsParCtx *ctx = (BVH2BoundsParCtx *)vctx;
    for (i64 s = s0; s < s1; ++s) {
        u32 a = ctx->start + (u32)(((u64)s * (u64)ctx->len) / (u64)ctx->n_slices);
        u32 b = ctx->start + (u32)(((u64)(s + 1) * (u64)ctx->len) / (u64)ctx->n_slices);
        compute_range_bounds(ctx->src, a, b, &ctx->slice_b[s], &ctx->slice_c2[s]);
    }
}

static void compute_range_bounds_par(const BVHBuildPrim *src, u32 start, u32 end,
                                     i32 nthreads, SimdBox *out_b, SimdBox *out_c2) {
    u32 len = end - start;
    if (nthreads <= 1 || len < BVH2_PAR_THRESH) {
        compute_range_bounds(src, start, end, out_b, out_c2);
        return;
    }
    i32 ns = i32_min(BVH2_PAR_SLICES, nthreads * 2);
    BVH2BoundsParCtx ctx = { .src = src, .start = start, .len = len, .n_slices = ns };
    sys_parallel_for(0, ns, 1, bvh2_bounds_slice_worker, &ctx);
    SimdBox b = simd_box_empty(), c2 = simd_box_empty();
    for (i32 s = 0; s < ns; ++s) {
        simd_box_union(&b, ctx.slice_b[s]);
        simd_box_union(&c2, ctx.slice_c2[s]);
    }
    *out_b = b;
    *out_c2 = c2;
}

typedef struct BVH2BinParCtx {
    const BVHBuildPrim *src;
    u32                 start;
    u32                 len;
    i32                 n_slices;
    i32                 dim;
    Float                 c2min;
    Float                 extent;
    SimdBox             bk_box[BVH2_PAR_SLICES][12];
    u32                 bk_cnt[BVH2_PAR_SLICES][12];
} BVH2BinParCtx;

static void bvh2_bin_slice_worker(i64 s0, i64 s1, i32 tid, void *vctx) {
    (void)tid;
    BVH2BinParCtx *ctx = (BVH2BinParCtx *)vctx;
    const i32 dim = ctx->dim;
    const Float c2min = ctx->c2min;
    const Float extent = ctx->extent;
    for (i64 s = s0; s < s1; ++s) {
        SimdBox bkb[12];
        u32     bkc[12];
        for (i32 k = 0; k < 12; ++k) {
            bkb[k] = simd_box_empty();
            bkc[k] = 0u;
        }
        u32 a = ctx->start + (u32)(((u64)s * (u64)ctx->len) / (u64)ctx->n_slices);
        u32 b = ctx->start + (u32)(((u64)(s + 1) * (u64)ctx->len) / (u64)ctx->n_slices);
        for (u32 i = a; i < b; ++i) {
            Float c2a = prim_center(&ctx->src[i], dim);
            i32 bi = i32_clamp((i32)(bucket_coord(c2a, c2min, extent)), 0, 11);
            bkb[bi].bmin = v4_min(bkb[bi].bmin, bprim_min4(&ctx->src[i]));
            bkb[bi].bmax = v4_max(bkb[bi].bmax, bprim_max4(&ctx->src[i]));
            ++bkc[bi];
        }
        for (i32 k = 0; k < 12; ++k) {
            ctx->bk_box[s][k] = bkb[k];
            ctx->bk_cnt[s][k] = bkc[k];
        }
    }
}

// Record the global partition predicate before any swaps. For each chunk
// in the front half, pair its misplaced entries with the corresponding
// back-to-front ranks, exactly as in the serial two-pointer partition.
typedef struct BVH2SplitChunk {
    alignas(64) SimdBox lb, lc2, rb, rc2;
    u32 left;
} BVH2SplitChunk;

typedef struct BVH2Split {
    BVHBuildPrim *prims;
    u64 *left;
    i32 dim;
    Float c2min, extent, thresh;
    u32 mid, chunks;
    u32 first[BVH2_HOARE_MAX_CHUNKS + 1];
    u32 prefix[BVH2_HOARE_MAX_CHUNKS + 1];
    BVH2SplitChunk out[BVH2_HOARE_MAX_CHUNKS];
} BVH2Split;

static void bvh2_mark_left(i64 c0, i64 c1, i32 tid, void *vctx) {
    (void)tid;
    BVH2Split *ctx = vctx;
    for (i64 c = c0; c < c1; ++c) {
        BVH2SplitChunk *o = &ctx->out[c];
        o->lb = o->lc2 = o->rb = o->rc2 = simd_box_empty();
        o->left = 0;
        u32 end = ctx->first[c + 1];
        for (u32 i = ctx->first[c]; i < end; ) {
            u32 w = i / 64, n = end - i < 64 ? end - i : 64;
            u64 mask = 0;
            for (u32 k = 0; k < n; ++k, ++i) {
                const BVHBuildPrim *p = &ctx->prims[i];
                if (bucket_coord(prim_center(p, ctx->dim), ctx->c2min, ctx->extent) < ctx->thresh) {
                    mask |= (u64)1 << k;
                    simd_box_accum(&o->lb, &o->lc2, p);
                    ++o->left;
                } else {
                    simd_box_accum(&o->rb, &o->rc2, p);
                }
            }
            ctx->left[w] = mask;
        }
    }
}

PBRT_INLINE bool bvh2_is_left(const BVH2Split *ctx, u32 i) {
    return (ctx->left[i / 64] >> (i % 64)) & 1u;
}

static void bvh2_swap_ranks(i64 c0, i64 c1, i32 tid, void *vctx) {
    (void)tid;
    BVH2Split *ctx = vctx;
    for (i64 c = c0; c < c1; ++c) {
        u32 i = ctx->first[c], end = ctx->first[c + 1] < ctx->mid ? ctx->first[c + 1] : ctx->mid;
        while (i < end && bvh2_is_left(ctx, i)) ++i;
        if (i >= end) continue;
        // One-based rank of the first partner among all left entries.
        u32 rank = ctx->mid - (ctx->first[c] - ctx->prefix[c]);
        u32 r = ctx->chunks;
        while (ctx->prefix[r - 1] >= rank) --r;
        u32 j = ctx->first[r], skip = ctx->prefix[r] - rank;
        while (skip) {
            if (bvh2_is_left(ctx, --j)) --skip;
        }
        for (; i < end; ++i) {
            if (bvh2_is_left(ctx, i)) continue;
            while (!bvh2_is_left(ctx, --j)) {}
            BVHBuildPrim tmp = ctx->prims[i];
            ctx->prims[i] = ctx->prims[j];
            ctx->prims[j] = tmp;
        }
    }
}

static u32 bvh2_parallel_partition_bounds(BVHBuildPrim *bprims, u32 start, u32 end,
                                          i32 dim, Float c2min, Float extent, Float thresh,
                                          SimdBox *lb, SimdBox *lc2, SimdBox *rb, SimdBox *rc2) {
    u32 len = end - start, words = (len - 1) / 64 + 1;
    u32 nchunks = (u32)i32_clamp((i32)(len / 16384u), 16, BVH2_HOARE_MAX_CHUNKS);
    BVH2Split ctx;
    ctx.prims = bprims + start;
    ctx.left = bvh_alloc(words, sizeof(u64), 16);
    ctx.dim = dim;
    ctx.c2min = c2min;
    ctx.extent = extent;
    ctx.thresh = thresh;
    ctx.chunks = nchunks;
    for (u32 c = 0; c < nchunks; ++c)
        ctx.first[c] = (u32)(((u64)c * words) / nchunks) * 64;
    ctx.first[nchunks] = len;
    sys_parallel_for(0, nchunks, 1, bvh2_mark_left, &ctx);
    *lb = *lc2 = *rb = *rc2 = simd_box_empty();
    ctx.prefix[0] = 0;
    for (u32 c = 0; c < nchunks; ++c) {
        const BVH2SplitChunk *o = &ctx.out[c];
        simd_box_union(lb, o->lb);
        simd_box_union(lc2, o->lc2);
        simd_box_union(rb, o->rb);
        simd_box_union(rc2, o->rc2);
        ctx.prefix[c + 1] = ctx.prefix[c] + o->left;
    }
    ctx.mid = ctx.prefix[nchunks];
    sys_parallel_for(0, nchunks, 1, bvh2_swap_ranks, &ctx);
    sys_free(ctx.left);
    return start + ctx.mid;
}

typedef struct BVH2ParCtx {
    BVHBuildPrim *bprims;
    BVH2Node     *nodes;
    BVH2Task     *tasks;
    u32           sah_leaf_max;
} BVH2ParCtx;

static void bvh2_par_worker(i64 start, i64 end, i32 tid, void *vctx) {
    (void)tid;
    BVH2ParCtx *ctx = (BVH2ParCtx *)vctx;
    for (i64 t = start; t < end; ++t) {
        BVH2Task *tk = &ctx->tasks[t];
        u32 local_cnt = tk->node_slice_base;
        i32 sub_root = bvh2_build_rec(ctx->bprims, tk->start, tk->end, tk->depth,
                                      ctx->sah_leaf_max, nullptr, tk->box, tk->c2box,
                                      ctx->nodes, &local_cnt);
        if (tk->child_slot == 0)
            ctx->nodes[tk->parent_node].c0 = sub_root;
        else
            ctx->nodes[tk->parent_node].c1 = sub_root;
    }
}

static i32 build_bvh2_parallel(BVHBuildPrim *bprims, u32 n_prims, u32 sah_leaf_max,
                               BVH2Node *nodes, u32 *out_node_cnt) {
    i32 nthreads = sys_parallel_nthreads();
    SimdBox root_b, root_c2;
    compute_range_bounds_par(bprims, 0u, n_prims, nthreads, &root_b, &root_c2);

    if (nthreads <= 1 || n_prims < 8192u) {
        u32 cnt = 0;
        i32 r = bvh2_build_rec(bprims, 0u, n_prims, 0, sah_leaf_max, nullptr, root_b, root_c2, nodes, &cnt);
        *out_node_cnt = cnt;
        return r;
    }

    BVH2Task tasks[BVH2_MAX_TASKS];
    i32 n_tasks = 1;
    u32 top_nodes = 0;
    tasks[0] = (BVH2Task){ -1, 0, 0u, n_prims, 0, root_b, root_c2, 0u };

    while (n_tasks < BVH2_MAX_TASKS) {
        i32 best = -1;
        u32 best_n = 2048u;
        for (i32 i = 0; i < n_tasks; ++i) {
            u32 len = tasks[i].end - tasks[i].start;
            if (len > best_n) {
                SimdBox centers = tasks[i].c2box;
                i32 axis = simd_box_max_dim(centers);
                if (!(centers.bmax[axis] > centers.bmin[axis]) ||
                    simd_box_sa(tasks[i].box) == PBRT_F(0.0)) continue;
                best_n = len;
                best = i;
            }
        }
        if (best < 0) break;

        BVH2Task tk = tasks[best];
        u32 len = tk.end - tk.start;

        i32 dim = simd_box_max_dim(tk.c2box);
        Float c2min = tk.c2box.bmin[dim];
        Float c2ext = tk.c2box.bmax[dim] - c2min;
        SimdBox lb, lc2, rb, rc2;
        u32 mid;
        if (len >= BVH2_PAR_THRESH) {
            /* Parallel 12-bucket SAH binning + ranked in-place Hoare partition */
            constexpr i32 NB = 12;
            i32 ns = i32_min(BVH2_PAR_SLICES, nthreads * 2);
            Float extent = c2ext;
            BVH2BinParCtx bctx = {
                .src = bprims, .start = tk.start, .len = len, .n_slices = ns,
                .dim = dim, .c2min = c2min, .extent = extent
            };
            sys_parallel_for(0, ns, 1, bvh2_bin_slice_worker, &bctx);

            SimdBox bkb[NB];
            u32 bkc[NB];
            for (i32 k = 0; k < NB; ++k) { bkb[k] = simd_box_empty(); bkc[k] = 0u; }
            for (i32 s = 0; s < ns; ++s) {
                for (i32 k = 0; k < NB; ++k) {
                    simd_box_union(&bkb[k], bctx.bk_box[s][k]);
                    bkc[k] += bctx.bk_cnt[s][k];
                }
            }

            Float cost[NB - 1];
            SimdBox cb = simd_box_empty(); u32 cc = 0;
            for (i32 k = 0; k < NB - 1; ++k) {
                simd_box_union(&cb, bkb[k]);
                cc += bkc[k];
                cost[k] = (Float)cc * simd_box_sa(cb);
            }
            cb = simd_box_empty(); cc = 0;
            for (i32 k = NB - 1; k >= 1; --k) {
                simd_box_union(&cb, bkb[k]);
                cc += bkc[k];
                cost[k - 1] += (Float)cc * simd_box_sa(cb);
            }
            i32 bs = 0;
            for (i32 k = 1; k < NB - 1; ++k) if (cost[k] < cost[bs]) bs = k;

            u32 bin_left = 0u;
            for (i32 k = 0; k <= bs; ++k) bin_left += bkc[k];

            if (bin_left == 0u || bin_left == len) {
                mid = tk.start + (len >> 1);
                compute_range_bounds_par(bprims, tk.start, mid, nthreads, &lb, &lc2);
                compute_range_bounds_par(bprims, mid, tk.end, nthreads, &rb, &rc2);
            } else {
                mid = bvh2_parallel_partition_bounds(bprims, tk.start, tk.end,
                                                     dim, c2min, extent, (Float)(bs + 1),
                                                     &lb, &lc2, &rb, &rc2);
                if (mid == tk.start || mid == tk.end) {
                    mid = tk.start + (len >> 1);
                    compute_range_bounds_par(bprims, tk.start, mid, nthreads, &lb, &lc2);
                    compute_range_bounds_par(bprims, mid, tk.end, nthreads, &rb, &rc2);
                }
            }
        } else {
            constexpr i32 NB = 12;
            SimdBox bkb[NB]; u32 bkc[NB];
            for (i32 k = 0; k < NB; ++k) { bkb[k] = simd_box_empty(); bkc[k] = 0; }
            Float extent = c2ext;
            for (u32 i = tk.start; i < tk.end; ++i) {
                Float c2a = prim_center(&bprims[i], dim);
                i32 bi = i32_clamp((i32)(bucket_coord(c2a, c2min, extent)), 0, NB - 1);
                bkb[bi].bmin = v4_min(bkb[bi].bmin, bprim_min4(&bprims[i]));
                bkb[bi].bmax = v4_max(bkb[bi].bmax, bprim_max4(&bprims[i]));
                ++bkc[bi];
            }
            Float cost[NB - 1];
            SimdBox cb = simd_box_empty(); u32 cc = 0;
            for (i32 k = 0; k < NB - 1; ++k) { simd_box_union(&cb, bkb[k]); cc += bkc[k]; cost[k] = (Float)cc * simd_box_sa(cb); }
            cb = simd_box_empty(); cc = 0;
            for (i32 k = NB - 1; k >= 1; --k) { simd_box_union(&cb, bkb[k]); cc += bkc[k]; cost[k - 1] += (Float)cc * simd_box_sa(cb); }
            i32 bs = 0;
            for (i32 k = 1; k < NB - 1; ++k) if (cost[k] < cost[bs]) bs = k;
            mid = hoare_partition_bounds(bprims, tk.start, tk.end, dim, c2min, extent, (Float)(bs + 1),
                                         &lb, &lc2, &rb, &rc2);
            if (mid == tk.start || mid == tk.end) {
                mid = tk.start + (len >> 1);
                compute_range_bounds(bprims, tk.start, mid, &lb, &lc2);
                compute_range_bounds(bprims, mid, tk.end, &rb, &rc2);
            }
        }

        i32 ni = (i32)top_nodes++;
        nodes[ni].bounds = simd_box_to_bounds3f(tk.box);
        nodes[ni].is_leaf = 0u;
        nodes[ni].axis = (u8)dim;
        nodes[ni].c0 = nodes[ni].c1 = -1;
        if (tk.parent_node >= 0) {
            if (tk.child_slot == 0) nodes[tk.parent_node].c0 = ni;
            else                    nodes[tk.parent_node].c1 = ni;
        }

        tasks[best] = (BVH2Task){ ni, 0, tk.start, mid, tk.depth + 1, lb, lc2, 0u };
        tasks[n_tasks++] = (BVH2Task){ ni, 1, mid, tk.end, tk.depth + 1, rb, rc2, 0u };
    }

    if (top_nodes == 0) {
        u32 cnt = 0;
        i32 r = bvh2_build_rec(bprims, 0u, n_prims, 0, sah_leaf_max, nullptr, root_b, root_c2, nodes, &cnt);
        *out_node_cnt = cnt;
        return r;
    }

    /* Sort tasks descending by primitive count (LPT scheduling eliminates tail stragglers) */
    for (i32 i = 1; i < n_tasks; ++i) {
        BVH2Task key = tasks[i];
        u32 key_len = key.end - key.start;
        i32 j = i - 1;
        while (j >= 0 && (tasks[j].end - tasks[j].start) < key_len) {
            tasks[j + 1] = tasks[j];
            --j;
        }
        tasks[j + 1] = key;
    }

    u32 offset = top_nodes;
    for (i32 i = 0; i < n_tasks; ++i) {
        tasks[i].node_slice_base = offset;
        u32 len = tasks[i].end - tasks[i].start;
        offset += 2u * len; /* safe disjoint slice upper bound */
    }
    BVH2ParCtx pctx = { bprims, nodes, tasks, sah_leaf_max };
    sys_parallel_for(0, n_tasks, 1, bvh2_par_worker, &pctx);
    *out_node_cnt = offset;
    return 0;
}

/* HLBVH: stable Morton ordering, independent 18-bit treelets and a
 * 12-bucket SAH hierarchy over their roots. Emit the same binary nodes
 * as the ordinary builder so classification and traversal stay shared. */
typedef struct {
    u32 code, index;
} MortonPrim;

typedef struct {
    u32 start, end, base;
} MortonTreelet;

typedef struct {
    BVHBuildPrim *prims;
    MortonPrim *morton;
    BVH2Node *nodes;
    MortonTreelet *trees;
    i32 *roots;
    u32 max_prims;
} MortonBuild;

static u32 morton_axis(Float x, Float lo, Float hi) {
    if (!(hi > lo)) return 0;
    if (!c_isfinite(hi - lo)) {
        lo *= PBRT_F(0.5);
        hi *= PBRT_F(0.5);
        x *= PBRT_F(0.5);
    }
    Float grid = PBRT_F(1024.0) * ((x - lo) / (hi - lo));
    if (!(grid > 0)) return 0;
    return grid >= 1023 ? 1023u : (u32)grid;
}

static MortonPrim *morton_order(BVHBuildPrim *prims, u32 n) {
    SimdBox bounds, c;
    compute_range_bounds(prims, 0, n, &bounds, &c);
    MortonPrim *a = bvh_alloc(n, sizeof(*a), 16);
    MortonPrim *b = bvh_alloc(n, sizeof(*b), 16);
    for (u32 i = 0; i < n; ++i) {
        u32 xyz[3];
        for (i32 k = 0; k < 3; ++k)
            xyz[k] = morton_axis(prim_center(&prims[i], k), c.bmin[k], c.bmax[k]);
        a[i] = (MortonPrim){pbrt_encode_morton3(xyz[0], xyz[1], xyz[2]), i};
    }
    // Stable passes keep coincident primitives in declaration order.
    for (u32 shift = 0; shift < 30; shift += 6) {
        u32 offset[64] = {};
        for (u32 i = 0; i < n; ++i) ++offset[(a[i].code >> shift) & 63];
        u32 base = 0;
        for (u32 k = 0; k < 64; ++k) {
            u32 size = offset[k];
            offset[k] = base;
            base += size;
        }
        for (u32 i = 0; i < n; ++i) b[offset[(a[i].code >> shift) & 63]++] = a[i];
        MortonPrim *tmp = a;
        a = b;
        b = tmp;
    }
    sys_free(b);
    // Apply cycles in place instead of allocating a second array of bounds.
    for (u32 i = 0; i < n; ++i) {
        if (a[i].index == i) continue;
        BVHBuildPrim tmp = prims[i];
        u32 j = i;
        while (a[j].index != i) {
            u32 from = a[j].index;
            prims[j] = prims[from];
            a[j].index = j;
            j = from;
        }
        prims[j] = tmp;
        a[j].index = j;
    }
    return a;
}

static i32 morton_emit(const MortonBuild *b, u32 start, u32 end, i32 bit, u32 *cursor) {
    i32 root = (i32)(*cursor)++;
    BVH2Node *node = &b->nodes[root];
    const u32 diff = b->morton[start].code ^ b->morton[end - 1].code;
    while (bit >= 0 && !(diff & (1u << bit))) --bit;
    if (bit < 0 || end - start < b->max_prims) {
        SimdBox bounds, centers;
        compute_range_bounds(b->prims, start, end, &bounds, &centers);
        node->bounds = simd_box_to_bounds3f(bounds);
        node->is_leaf = 1;
        node->first_prim = start;
        node->n_prims = end - start;
        return root;
    }
    u32 lo = start, hi = end - 1;
    while (hi - lo > 1) {
        u32 mid = lo + (hi - lo) / 2;
        if (b->morton[mid].code & (1u << bit)) hi = mid;
        else lo = mid;
    }
    node->is_leaf = 0;
    node->axis = (u8)(bit % 3);
    node->c0 = morton_emit(b, start, hi, bit - 1, cursor);
    node->c1 = morton_emit(b, hi, end, bit - 1, cursor);
    node->bounds = bounds3f_union(b->nodes[node->c0].bounds, b->nodes[node->c1].bounds);
    return root;
}

static void morton_treelets(i64 start, i64 end, i32 tid, void *data) {
    (void)tid;
    MortonBuild *b = data;
    for (i64 i = start; i < end; ++i) {
        MortonTreelet t = b->trees[i];
        b->roots[i] = morton_emit(b, t.start, t.end, 17, &t.base);
    }
}

static Vec3f treelet_center(Bounds3f box) {
    return v3_add(v3_scale(box.pmin, PBRT_F(0.5)), v3_scale(box.pmax, PBRT_F(0.5)));
}

static u32 treelet_bucket(Bounds3f box, i32 axis, Float lo, Float extent) {
    Float x = v3_comp(treelet_center(box), axis);
    Float b = bucket_coord(x, lo, extent);
    return b <= 0 ? 0u : b >= 11 ? 11u : (u32)b;
}

static i32 morton_upper(BVH2Node *nodes, i32 *roots, u32 n, i32 depth, u32 *cursor) {
    if (n == 1) return roots[0];
    Bounds3f bounds = bounds3f_empty(), centers = bounds3f_empty();
    for (u32 i = 0; i < n; ++i) {
        Bounds3f box = nodes[roots[i]].bounds;
        bounds = bounds3f_union(bounds, box);
        centers = bounds3f_union_pt(centers, treelet_center(box));
    }
    i32 axis = bounds3f_max_dim(centers);
    Float lo = v3_comp(centers.pmin, axis), extent = v3_comp(centers.pmax, axis) - lo;
    Float area = bounds3f_surface_area(bounds);
    u32 mid = n / 2;
    if (depth < 64 && extent > 0 && c_isfinite(extent) && area > 0 && c_isfinite(area)) {
        Bounds3f boxes[12];
        u32 counts[12] = {};
        for (i32 i = 0; i < 12; ++i) boxes[i] = bounds3f_empty();
        for (u32 i = 0; i < n; ++i) {
            Bounds3f box = nodes[roots[i]].bounds;
            u32 bin = treelet_bucket(box, axis, lo, extent);
            boxes[bin] = bounds3f_union(boxes[bin], box);
            ++counts[bin];
        }
        Float cost[11];
        Bounds3f box = bounds3f_empty();
        u32 count = 0;
        for (i32 i = 0; i < 11; ++i) {
            box = bounds3f_union(box, boxes[i]);
            count += counts[i];
            cost[i] = (Float)count * bounds3f_surface_area(box);
        }
        box = bounds3f_empty();
        count = 0;
        for (i32 i = 11; i > 0; --i) {
            box = bounds3f_union(box, boxes[i]);
            count += counts[i];
            cost[i - 1] += (Float)count * bounds3f_surface_area(box);
        }
        Float best = PBRT_INF;
        i32 split = -1;
        for (i32 i = 0; i < 11; ++i) {
            Float value = PBRT_F(0.125) + cost[i] / area;
            if (value < best) {
                best = value;
                split = i;
            }
        }
        if (split >= 0) {
            u32 i = 0, j = n;
            for (;;) {
                while (i < j && treelet_bucket(nodes[roots[i]].bounds, axis, lo, extent) <= (u32)split) ++i;
                while (i < j && treelet_bucket(nodes[roots[j - 1]].bounds, axis, lo, extent) > (u32)split) --j;
                if (i == j) break;
                i32 tmp = roots[i];
                roots[i++] = roots[--j];
                roots[j] = tmp;
            }
            if (i && i < n) mid = i;
        }
    }
    i32 root = (i32)(*cursor)++;
    BVH2Node *node = &nodes[root];
    node->is_leaf = 0;
    node->axis = (u8)axis;
    node->bounds = bounds;
    node->c0 = morton_upper(nodes, roots, mid, depth + 1, cursor);
    node->c1 = morton_upper(nodes, roots + mid, n - mid, depth + 1, cursor);
    return root;
}

static i32 build_hlbvh(BVHBuildPrim *prims, u32 n, u32 max_prims, BVH2Node *nodes) {
    MortonPrim *morton = morton_order(prims, n);
    const u32 max_trees = n < 4096 ? n : 4096;
    MortonTreelet *trees = bvh_alloc(max_trees, sizeof(*trees), 16);
    i32 *roots = bvh_alloc(max_trees, sizeof(*roots), 16);
    // Top 12 bits select one of at most 4096 disjoint treelets. Each
    // subtree needs at most 2*count-1 slots, leaving space for its parent.
    u32 count = 0, cursor = 0, start = 0;
    for (u32 end = 1; end <= n; ++end) {
        if (end == n || (morton[start].code >> 18) != (morton[end].code >> 18)) {
            trees[count++] = (MortonTreelet){start, end, cursor};
            cursor += 2 * (end - start) - 1;
            start = end;
        }
    }
    MortonBuild build = {prims, morton, nodes, trees, roots, max_prims};
    if (n >= BVH2_PAR_THRESH && count > 1 && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, count, 1, morton_treelets, &build);
    else
        morton_treelets(0, count, 0, &build);
    sys_free(trees);
    sys_free(morton);
    i32 root = morton_upper(nodes, roots, count, 0, &cursor);
    sys_free(roots);
    return root;
}

/* ============================================================================
 * 4. BVH2 Classification & Collapse to 128-Byte Quantized CWBVH8
 * ============================================================================ */

static void classify_bvh2_combine(BVH2Node *nodes, i32 idx) {
    BVH2Node *n = &nodes[idx];
    const BVH2Node *c0 = &nodes[n->c0];
    const BVH2Node *c1 = &nodes[n->c1];
    u32 tp = c0->subtree_prims + c1->subtree_prims;
    n->subtree_prims = tp;

    u8 k0 = c0->kind, k1 = c1->kind;
    u8 kind = NODE_KIND_GENERIC;
    if (k0 == k1) {
        kind = k0;
    } else if ((k0 == NODE_KIND_TRI_OPAQUE && k1 == NODE_KIND_TRI_ALPHA) ||
               (k0 == NODE_KIND_TRI_ALPHA  && k1 == NODE_KIND_TRI_OPAQUE)) {
        kind = NODE_KIND_TRI_ALPHA;
    }
    n->kind = kind;
    n->collapse = 0;

    if (kind == NODE_KIND_TRI_OPAQUE && tp <= 8u) {
        Float sa_p = bounds3f_surface_area(n->bounds);
        Float sa_c = bounds3f_surface_area(c0->bounds) + bounds3f_surface_area(c1->bounds);
        if (tp <= 6u || sa_p == PBRT_F(0.0) || sa_c >= PBRT_F(0.45) * sa_p)
            n->collapse = 1;
    } else if (kind == NODE_KIND_TRI_ALPHA && tp <= 8u) {
        Float sa_p = bounds3f_surface_area(n->bounds);
        Float sa_c = bounds3f_surface_area(c0->bounds) + bounds3f_surface_area(c1->bounds);
        if (tp <= 4u || sa_p == PBRT_F(0.0) || sa_c >= PBRT_F(0.55) * sa_p)
            n->collapse = 1;
    }
    /* Only triangle packets retain the original subtree order. Other
     * shapes keep their binary leaf boundaries in the wide node. */
}

static void classify_bvh2(BVH2Node *nodes, i32 idx, const u32 *prim_order,
                          const PbrtPrimRef *prim_refs, const PbrtShapeGroup *groups) {
    BVH2Node *n = &nodes[idx];
    if (n->is_leaf) {
        n->subtree_prims = n->n_prims;
        n->collapse = 1;
        bool has_tri = false, has_alpha = false, has_curve = false;
        bool has_blp = false, has_inst = false, has_other = false;
        for (u32 i = 0; i < n->n_prims; ++i) {
            const PbrtShapeGroup *g = &groups[prim_refs[prim_order[n->first_prim + i]].group_id];
            switch (g->shape_kind) {
            case PBRT_SHAPE_TRIANGLE:
                if (g->alpha_tex_id >= 0) has_alpha = true;
                else                      has_tri = true;
                break;
            case PBRT_SHAPE_CURVE:    has_curve = true; break;
            case PBRT_SHAPE_BLP:      has_blp = true; break;
            case PBRT_SHAPE_INSTANCE: has_inst = true; break;
            default:                  has_other = true; break;
            }
        }
        if (!has_other && !has_curve && !has_blp && !has_inst) {
            n->kind = has_alpha ? NODE_KIND_TRI_ALPHA : (has_tri ? NODE_KIND_TRI_OPAQUE : NODE_KIND_GENERIC);
        } else if (has_curve && !has_other && !has_tri && !has_alpha && !has_blp && !has_inst) {
            n->kind = NODE_KIND_CURVE;
        } else if (has_blp && !has_other && !has_tri && !has_alpha && !has_curve && !has_inst) {
            n->kind = NODE_KIND_BLP;
        } else if (has_inst && !has_other && !has_tri && !has_alpha && !has_curve && !has_blp) {
            n->kind = NODE_KIND_INSTANCE;
        } else {
            n->kind = NODE_KIND_GENERIC;
        }
        return;
    }

    classify_bvh2(nodes, n->c0, prim_order, prim_refs, groups);
    classify_bvh2(nodes, n->c1, prim_order, prim_refs, groups);
    classify_bvh2_combine(nodes, idx);
}

typedef struct ClassifyParCtx {
    BVH2Node             *nodes;
    const u32            *prim_order;
    const PbrtPrimRef    *prim_refs;
    const PbrtShapeGroup *groups;
    const i32            *front;
} ClassifyParCtx;

static void classify_bvh2_worker(i64 s0, i64 s1, i32 tid, void *vctx) {
    (void)tid;
    ClassifyParCtx *ctx = (ClassifyParCtx *)vctx;
    for (i64 i = s0; i < s1; ++i)
        classify_bvh2(ctx->nodes, ctx->front[i], ctx->prim_order, ctx->prim_refs, ctx->groups);
}

static void classify_bvh2_parallel(BVH2Node *nodes, i32 root_idx, u32 n_prims,
                                   const u32 *prim_order, const PbrtPrimRef *prim_refs,
                                   const PbrtShapeGroup *groups) {
    i32 nthreads = sys_parallel_nthreads();
    if (nthreads <= 1 || n_prims < BVH2_PAR_THRESH || nodes[root_idx].is_leaf) {
        classify_bvh2(nodes, root_idx, prim_order, prim_refs, groups);
        return;
    }

    i32 target = i32_min(BVH2_MAX_TASKS, nthreads * 8);
    i32 front[BVH2_MAX_TASKS];
    i32 top_order[BVH2_MAX_TASKS];
    i32 n_front = 1;
    i32 n_top = 0;
    front[0] = root_idx;

    while (n_front < target) {
        i32 best = -1;
        Float best_sa = -PBRT_F(1.0);
        for (i32 i = 0; i < n_front; ++i) {
            const BVH2Node *nd = &nodes[front[i]];
            if (!nd->is_leaf) {
                Float sa = bounds3f_surface_area(nd->bounds);
                if (sa > best_sa) {
                    best_sa = sa;
                    best = i;
                }
            }
        }
        if (best < 0) break;
        i32 p = front[best];
        top_order[n_top++] = p;
        front[best] = nodes[p].c0;
        front[n_front++] = nodes[p].c1;
    }

    ClassifyParCtx cctx = { nodes, prim_order, prim_refs, groups, front };
    sys_parallel_for(0, n_front, 1, classify_bvh2_worker, &cctx);
    for (i32 k = n_top - 1; k >= 0; --k)
        classify_bvh2_combine(nodes, top_order[k]);
}

PBRT_INLINE bool bvh2_is_cw_leaf(const BVH2Node *n) {
    return n->is_leaf != 0u || n->collapse != 0u;
}

/* Opposite octants visit the same binary tree in reverse order. Four
 * permutations of eight 3-bit ranks fit in the existing 128-byte node. */
static void split_child_rank(u8 ranks[4][8], i32 slot, i32 count, u8 axis) {
    for (u32 o = 0; o < 4; ++o) {
        u8 rank = ranks[o][slot];
        u8 swap = (u8)((o >> axis) & 1u);
        for (i32 i = 0; i < count; ++i)
            if (ranks[o][i] > rank) ++ranks[o][i];
        ranks[o][slot] = rank + swap;
        ranks[o][count] = rank + (1u - swap);
    }
}

static i32 expand_cw_children(const BVH2Node *nodes, i32 idx, i32 out_ch[8], u8 visit[4][3]) {
    u8 ranks[4][8] = {{0}};
    if (visit) split_child_rank(ranks, 0, 1, nodes[idx].axis);
    const BVH2Node *n = &nodes[idx];
    out_ch[0] = n->c0;
    out_ch[1] = n->c1;
    i32 nch = 2;
    while (nch < 8) {
        i32 best_slot = -1;
        Float best_sa = -PBRT_F(1.0);
        for (i32 i = 0; i < nch; ++i) {
            const BVH2Node *c = &nodes[out_ch[i]];
            if (!bvh2_is_cw_leaf(c)) {
                Float sa = bounds3f_surface_area(c->bounds);
                if (sa > best_sa) {
                    best_sa = sa;
                    best_slot = i;
                }
            }
        }
        if (best_slot < 0) break;
        const BVH2Node *exp = &nodes[out_ch[best_slot]];
        if (visit) split_child_rank(ranks, best_slot, nch, exp->axis);
        out_ch[best_slot] = exp->c0;
        out_ch[nch++] = exp->c1;
    }
    if (visit) {
        for (i32 o = 0; o < 4; ++o) {
            u32 packed = 0;
            for (i32 i = 0; i < nch; ++i) packed |= (u32)ranks[o][i] << (3 * i);
            for (i32 i = 0; i < 3; ++i) visit[o][i] = (u8)(packed >> (8 * i));
        }
    }
    return nch;
}

typedef struct CWCounts {
    u32 n_nodes;
    u32 n_tri8_blocks;
    u32 n_alpha_blocks;
    u32 n_hot_curves;
    u32 n_curve_ribbons;
    u32 n_hot_blps;
    u32 n_hot_instances;
    u32 n_anim_xforms;
    u32 n_multi_leaves;
    u32 n_generic_prims;
} CWCounts;

static void collect_subtree_prims(const BVH2Node *nodes, i32 idx, const u32 *prim_order,
                                  u32 *out, u32 *cnt) {
    const BVH2Node *n = &nodes[idx];
    if (n->is_leaf) {
        for (u32 i = 0; i < n->n_prims; ++i)
            out[(*cnt)++] = prim_order[n->first_prim + i];
        return;
    }
    collect_subtree_prims(nodes, n->c0, prim_order, out, cnt);
    collect_subtree_prims(nodes, n->c1, prim_order, out, cnt);
}

static void count_cw_leaf(const BVH2Node *nodes, i32 idx, const u32 *prim_order,
                          const PbrtBVHBuilder *builder, CWCounts *c) {
    const BVH2Node *n = &nodes[idx];
    u32 np = n->subtree_prims;
    switch (n->kind) {
    case NODE_KIND_TRI_OPAQUE: {
        u32 nb = (np + 7u) / 8u;
        c->n_tri8_blocks += nb;
        if (nb > 1u) c->n_multi_leaves += 1u;
        break;
    }
    case NODE_KIND_TRI_ALPHA: {
        u32 nb = (np + 7u) / 8u;
        c->n_alpha_blocks += nb;
        if (nb > 1u) c->n_multi_leaves += 1u;
        break;
    }
    case NODE_KIND_CURVE: {
        c->n_hot_curves += np;
        if (np > 255u) c->n_multi_leaves += 1u;
        if (builder->has_ribbon_curves) {
            u32 stack_buf[16];
            u32 *buf = (np <= 16u) ? stack_buf : (u32 *)bvh_alloc(np, sizeof(u32), 16);
            u32 cnt = 0;
            collect_subtree_prims(nodes, idx, prim_order, buf, &cnt);
            for (u32 i = 0; i < cnt; ++i) {
                u32 cid = builder->prim_refs[buf[i]].prim_id >> 6;
                if (builder->curves[cid].type == PBRT_CURVE_RIBBON)
                    c->n_curve_ribbons += 1u;
            }
            if (buf != stack_buf) sys_free(buf);
        }
        break;
    }
    case NODE_KIND_BLP: {
        c->n_hot_blps += np;
        if (np > 255u) c->n_multi_leaves += 1u;
        break;
    }
    case NODE_KIND_INSTANCE: {
        c->n_hot_instances += np;
        if (np > 255u) c->n_multi_leaves += 1u;
        u32 stack_buf[32];
        u32 *buf = (np <= 32u) ? stack_buf : (u32 *)bvh_alloc(np, sizeof(u32), 16);
        u32 cnt = 0;
        collect_subtree_prims(nodes, idx, prim_order, buf, &cnt);
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[buf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            if (builder->instances[g->shape_id].is_animated)
                c->n_anim_xforms += 1u;
        }
        if (buf != stack_buf) sys_free(buf);
        break;
    }
    default: {
        c->n_multi_leaves += 1u;
        c->n_generic_prims += np;
        u32 stack_buf[32];
        u32 *buf = (np <= 32u) ? stack_buf : (u32 *)bvh_alloc(np, sizeof(u32), 16);
        u32 cnt = 0;
        collect_subtree_prims(nodes, idx, prim_order, buf, &cnt);
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[buf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            if (g->shape_kind == PBRT_SHAPE_INSTANCE) {
                c->n_hot_instances += 1u;
                if (builder->instances[g->shape_id].is_animated)
                    c->n_anim_xforms += 1u;
            } else if (g->shape_kind == PBRT_SHAPE_CURVE) {
                c->n_hot_curves += 1u;
                if (builder->has_ribbon_curves &&
                    builder->curves[ref->prim_id >> 6].type == PBRT_CURVE_RIBBON)
                    c->n_curve_ribbons += 1u;
            }
        }
        if (buf != stack_buf) sys_free(buf);
        break;
    }
    }
}

static void count_cw_subtree(const BVH2Node *nodes, i32 idx, const u32 *prim_order,
                             const PbrtBVHBuilder *builder, CWCounts *c) {
    c->n_nodes += 1u;
    i32 ch[8];
    i32 nch = expand_cw_children(nodes, idx, ch, nullptr);
    for (i32 i = 0; i < nch; ++i) {
        if (bvh2_is_cw_leaf(&nodes[ch[i]]))
            count_cw_leaf(nodes, ch[i], prim_order, builder, c);
        else
            count_cw_subtree(nodes, ch[i], prim_order, builder, c);
    }
}

/* Conservative outward-rounded Ylitie power-of-2 quantization into 128B PbrtCWBVH8Node */
#ifdef PBRT_FLOAT_AS_DOUBLE
static void pack_cwbvh8_node(PbrtCWBVH8Node *dst, i32 out_slot,
                             const Bounds3f child_bounds[8],
                             const u32 child_idx[8],
                             const u8 child_kind[8],
                             const u8 child_meta[8],
                             u8 imask, const u8 visit[4][3]) {
    memset(dst, 0, sizeof(*dst));
    u8 valid = 0u;
    for (i32 i = 0; i < out_slot; ++i) {
        dst->bmin_x[i] = child_bounds[i].pmin.x;
        dst->bmax_x[i] = child_bounds[i].pmax.x;
        dst->bmin_y[i] = child_bounds[i].pmin.y;
        dst->bmax_y[i] = child_bounds[i].pmax.y;
        dst->bmin_z[i] = child_bounds[i].pmin.z;
        dst->bmax_z[i] = child_bounds[i].pmax.z;
        dst->leaf_idx[i]  = child_idx[i];
        dst->leaf_kind[i] = child_kind[i];
        dst->meta[i]      = child_meta[i];
        valid |= (u8)(1u << i);
    }
    for (i32 i = out_slot; i < 8; ++i) {
        dst->bmin_x[i] = PBRT_INF;
        dst->bmax_x[i] = -PBRT_INF;
        dst->bmin_y[i] = PBRT_INF;
        dst->bmax_y[i] = -PBRT_INF;
        dst->bmin_z[i] = PBRT_INF;
        dst->bmax_z[i] = -PBRT_INF;
    }
    dst->valid_mask       = valid;
    dst->imask            = imask;
    if (visit) memcpy(dst->visit, visit, sizeof(dst->visit));
}
#else
static void pack_cwbvh8_node(PbrtCWBVH8Node *dst, i32 out_slot,
                             const Bounds3f child_bounds[8],
                             const u32 child_idx[8], const u8 child_kind[8],
                             const u8 child_meta[8], u8 imask,
                             const u8 visit[4][3]) {
    memset(dst, 0, sizeof(*dst));
    if (out_slot == 0) return;

    Bounds3f parent = child_bounds[0];
    for (i32 i = 1; i < out_slot; ++i)
        parent = bounds3f_union(parent, child_bounds[i]);

    f32 pmin_arr[3] = { parent.pmin.x, parent.pmin.y, parent.pmin.z };
    f32 pmax_arr[3] = { parent.pmax.x, parent.pmax.y, parent.pmax.z };
    u8 *qmin_ptrs[3] = { dst->qmin_x, dst->qmin_y, dst->qmin_z };
    u8 *qmax_ptrs[3] = { dst->qmax_x, dst->qmax_y, dst->qmax_z };

    for (i32 a = 0; a < 3; ++a) {
        f32 orig = pmin_arr[a];
        f32 hi   = pmax_arr[a];
        f64 ext  = (f64)hi - (f64)orig;
        dst->p[a] = orig;
        if (!(ext > 0.0) || !c_isfinite(ext)) {
            dst->e[a] = 0u; /* decodes to scale = 0.0f */
            for (i32 i = 0; i < out_slot; ++i) {
                qmin_ptrs[a][i] = 0u;
                qmax_ptrs[a][i] = 0u;
            }
        } else {
            f32 s_min = (f32)(ext / 255.0);
            if (!(s_min > 0.0f)) s_min = FLT_MIN;
            u32 bits = f32_to_u32(s_min);
            i32 exp_b = (i32)((bits >> 23) & 0xFFu);
            if ((bits & 0x007FFFFFu) != 0u) ++exp_b;
            exp_b = i32_clamp(exp_b, 1, 254);
            f32 scale = decode_cwbvh_scale((u8)exp_b);
            while (exp_b < 254 && (orig + 255.0f * scale < hi || c_fmaf(255.0f, scale, orig) < hi)) {
                ++exp_b;
                scale = decode_cwbvh_scale((u8)exp_b);
            }
            dst->e[a] = (u8)exp_b;
            f64 inv_s = 1.0 / (f64)scale;
            for (i32 i = 0; i < out_slot; ++i) {
                f32 cmin = v3_comp(child_bounds[i].pmin, a);
                f32 cmax = v3_comp(child_bounds[i].pmax, a);
                i32 qlo = i32_clamp((i32)c_floor(((f64)cmin - (f64)orig) * inv_s), 0, 255);
                while (qlo > 0 && (orig + (f32)qlo * scale > cmin || c_fmaf((f32)qlo, scale, orig) > cmin))
                    --qlo;
                i32 qhi = i32_clamp((i32)c_ceil(((f64)cmax - (f64)orig) * inv_s), 0, 255);
                while (qhi < 255 && (orig + (f32)qhi * scale < cmax || c_fmaf((f32)qhi, scale, orig) < cmax))
                    ++qhi;
                qmin_ptrs[a][i] = (u8)qlo;
                qmax_ptrs[a][i] = (u8)qhi;
            }
        }
        for (i32 i = out_slot; i < 8; ++i) {
            qmin_ptrs[a][i] = 255u;
            qmax_ptrs[a][i] = 0u;
        }
    }

    dst->imask = imask;
    if (visit) memcpy(dst->visit, visit, sizeof(dst->visit));
    for (i32 i = 0; i < out_slot; ++i) {
        dst->leaf_idx[i]  = child_idx[i];
        dst->leaf_kind[i] = child_kind[i];
        dst->meta[i]      = child_meta[i];
    }
    for (i32 i = out_slot; i < 8; ++i) {
        dst->leaf_idx[i]  = 0u;
        dst->leaf_kind[i] = PBRT_LEAF_EMPTY;
        dst->meta[i]      = 0u;
    }
    dst->valid_mask = (u8)((1u << out_slot) - 1u);
}
#endif

static bool transform_is_identity(const Transform *t) {
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            if (t->m.m[i][j] != (i == j ? PBRT_F(1.0) : PBRT_F(0.0)))
                return false;
    return true;
}

/* A packet retains its binary leaves in preorder. A split takes three
 * bits (1 and the axis). Leaf sizes 1, 2 and 3..8 take 1, 4 and 7 bits.
 * At most 29 bits are needed for eight lanes. A multi-packet leaf uses
 * one bounds test before entering the block loop. */
#define PACKET_DEGENERATE (1u << 31)
static u32 packet_tree(const BVH2Node *nodes, i32 idx, u32 *used) {
    const BVH2Node *n = &nodes[idx];
    if (n->is_leaf) {
        u32 k = n->n_prims;
        *used = k == 1 ? 1 : (k == 2 ? 4 : 7);
        return k == 1 ? 0u : (k == 2 ? 7u : 15u | ((k - 3u) << 4));
    }
    u32 nl, nr;
    u32 left = packet_tree(nodes, n->c0, &nl);
    u32 right = packet_tree(nodes, n->c1, &nr);
    *used = 3 + nl + nr;
    return 1u | ((u32)n->axis << 1) | (left << 3) | (right << (3 + nl));
}

static void emit_cw_leaf(const BVH2Node *nodes, i32 idx, const u32 *prim_order,
                         const PbrtBVHBuilder *builder, PbrtBVH *bvh, CWCounts *cur,
                         u32 *out_idx, u8 *out_kind, u8 *out_meta) {
    const BVH2Node *n = &nodes[idx];
    u32 np = n->subtree_prims;
    u32 stack_buf[32];
    u32 *pbuf = (np <= 32u) ? stack_buf : (u32 *)bvh_alloc(np, sizeof(u32), 16);
    u32 cnt = 0;
    collect_subtree_prims(nodes, idx, prim_order, pbuf, &cnt);

    if (n->kind == NODE_KIND_TRI_OPAQUE) {
        u32 *orders = bvh->tri8_order;
        u32 first_blk = cur->n_tri8_blocks;
        u32 cur_blk = first_blk;
        i32 lane = 0;
        u32 used;
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[pbuf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            const PbrtTriangleMesh *mesh = builder->trimeshes[g->shape_id];
            const i32 *v = &mesh->indices[3u * ref->prim_id];
            Vec3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
            if (lane == 0)
                orders[cur_blk] = cnt <= 8 ? packet_tree(nodes, idx, &used) : 0u;
            if (v3_len_sq(v3_direction_cross(v3_sub(p2, p0), v3_sub(p1, p0))) == PBRT_F(0.0))
                orders[cur_blk] |= PACKET_DEGENERATE;

            PbrtTri8 *blk = &bvh->tri8_verts[cur_blk];
            blk->p0[0][lane] = p0.x; blk->p0[1][lane] = p0.y; blk->p0[2][lane] = p0.z;
            blk->p1[0][lane] = p1.x; blk->p1[1][lane] = p1.y; blk->p1[2][lane] = p1.z;
            blk->p2[0][lane] = p2.x; blk->p2[1][lane] = p2.y; blk->p2[2][lane] = p2.z;
            bvh->tri8_meta[cur_blk].group_id[lane]  = ref->group_id;
            bvh->tri8_meta[cur_blk].local_tri[lane] = ref->prim_id;
            ++lane;
            if (lane == 8) {
                ++cur_blk;
                lane = 0;
            }
        }
        {
            u8 last_cnt = 8u;
            if (lane > 0) {
                PbrtTri8 *blk = &bvh->tri8_verts[cur_blk];
                for (i32 k = lane; k < 8; ++k) {
                    blk->p0[0][k] = blk->p0[1][k] = blk->p0[2][k] = PBRT_F(0.0);
                    blk->p1[0][k] = blk->p1[1][k] = blk->p1[2][k] = PBRT_F(0.0);
                    blk->p2[0][k] = blk->p2[1][k] = blk->p2[2][k] = PBRT_F(0.0);
                    bvh->tri8_meta[cur_blk].group_id[k]  = 0u;
                    bvh->tri8_meta[cur_blk].local_tri[k] = 0u;
                }
                last_cnt = (u8)lane;
                ++cur_blk;
            }
            u32 n_blks = cur_blk - first_blk;
            cur->n_tri8_blocks = cur_blk;
            if (n_blks == 1u) {
                *out_idx  = first_blk;
                *out_kind = PBRT_LEAF_TRI8;
                *out_meta = last_cnt;
            } else {
                u32 ml_idx = cur->n_multi_leaves++;
                bvh->multi_leaves[ml_idx] = (PbrtMultiLeaf){ first_blk, n_blks, last_cnt, {0}, n->bounds };
                *out_idx  = ml_idx;
                *out_kind = PBRT_LEAF_TRI8_MULTI;
                *out_meta = 0u;
            }
        }
    } else if (n->kind == NODE_KIND_TRI_ALPHA) {
        u32 *orders = bvh->alpha_order;
        u32 first_blk = cur->n_alpha_blocks;
        u32 cur_blk = first_blk;
        i32 lane = 0;
        u32 used;
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[pbuf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            const PbrtTriangleMesh *mesh = builder->trimeshes[g->shape_id];
            const i32 *v = &mesh->indices[3u * ref->prim_id];
            Vec3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
            if (lane == 0)
                orders[cur_blk] = cnt <= 8 ? packet_tree(nodes, idx, &used) : 0u;
            if (v3_len_sq(v3_direction_cross(v3_sub(p2, p0), v3_sub(p1, p0))) == PBRT_F(0.0))
                orders[cur_blk] |= PACKET_DEGENERATE;

            PbrtTri8 *blk = &bvh->alpha_verts[cur_blk];
            blk->p0[0][lane] = p0.x; blk->p0[1][lane] = p0.y; blk->p0[2][lane] = p0.z;
            blk->p1[0][lane] = p1.x; blk->p1[1][lane] = p1.y; blk->p1[2][lane] = p1.z;
            blk->p2[0][lane] = p2.x; blk->p2[1][lane] = p2.y; blk->p2[2][lane] = p2.z;

            PbrtAlphaTri8Meta *am = &bvh->alpha_meta[cur_blk];
            if (mesh->uv) {
                am->uv0[lane] = mesh->uv[v[0]];
                am->uv1[lane] = mesh->uv[v[1]];
                am->uv2[lane] = mesh->uv[v[2]];
            } else {
                am->uv0[lane] = vec2(PBRT_F(0.0), PBRT_F(0.0));
                am->uv1[lane] = vec2(PBRT_F(1.0), PBRT_F(0.0));
                am->uv2[lane] = vec2(PBRT_F(1.0), PBRT_F(1.0));
            }
            am->alpha_tex_id[lane] = g->alpha_tex_id;
            am->face_index[lane]   = mesh->face_indices ? mesh->face_indices[ref->prim_id] : 0;
            am->group_id[lane]     = ref->group_id;
            am->local_tri[lane]    = ref->prim_id;

            ++lane;
            if (lane == 8) {
                ++cur_blk;
                lane = 0;
            }
        }
        {
            u8 last_cnt = 8u;
            if (lane > 0) {
                PbrtTri8 *blk = &bvh->alpha_verts[cur_blk];
                PbrtAlphaTri8Meta *am = &bvh->alpha_meta[cur_blk];
                for (i32 k = lane; k < 8; ++k) {
                    blk->p0[0][k] = blk->p0[1][k] = blk->p0[2][k] = PBRT_F(0.0);
                    blk->p1[0][k] = blk->p1[1][k] = blk->p1[2][k] = PBRT_F(0.0);
                    blk->p2[0][k] = blk->p2[1][k] = blk->p2[2][k] = PBRT_F(0.0);
                    am->uv0[k] = am->uv1[k] = am->uv2[k] = vec2(PBRT_F(0.0), PBRT_F(0.0));
                    am->alpha_tex_id[k] = -1;
                    am->face_index[k] = 0;
                    am->group_id[k]  = 0u;
                    am->local_tri[k] = 0u;
                }
                last_cnt = (u8)lane;
                ++cur_blk;
            }
            u32 n_blks = cur_blk - first_blk;
            cur->n_alpha_blocks = cur_blk;
            if (n_blks == 1u) {
                *out_idx  = first_blk;
                *out_kind = PBRT_LEAF_ALPHA8;
                *out_meta = last_cnt;
            } else {
                u32 ml_idx = cur->n_multi_leaves++;
                bvh->multi_leaves[ml_idx] = (PbrtMultiLeaf){ first_blk, n_blks, last_cnt, {0}, n->bounds };
                *out_idx  = ml_idx;
                *out_kind = PBRT_LEAF_ALPHA8_MULTI;
                *out_meta = 0u;
            }
        }
    } else if (n->kind == NODE_KIND_CURVE) {
        u32 first = cur->n_hot_curves;
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[pbuf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            PbrtCurve seg;
            pbrt_curve_extract_subseg(&builder->curves[ref->prim_id >> 6], ref->prim_id & 63u, &seg);
            u32 hc_slot = cur->n_hot_curves++;
            PbrtCurveRibbonData *rib_ptr = nullptr;
            if (seg.type == PBRT_CURVE_RIBBON) {
                u32 rib_idx = cur->n_curve_ribbons++;
                rib_ptr = &bvh->curve_ribbons[rib_idx];
                bvh->hot_curve_ribbon_idx[hc_slot] = rib_idx;
            } else if (bvh->hot_curve_ribbon_idx) {
                bvh->hot_curve_ribbon_idx[hc_slot] = UINT32_MAX;
            }
            pbrt_curve_pack_hot(&seg, ref->group_id, g->alpha_tex_id >= 0,
                                &bvh->hot_curves[hc_slot], rib_ptr);
        }
        if (cnt <= 255u) {
            *out_idx  = first;
            *out_kind = PBRT_LEAF_CURVE;
            *out_meta = (u8)cnt;
        } else {
            u32 ml_idx = cur->n_multi_leaves++;
            bvh->multi_leaves[ml_idx] = (PbrtMultiLeaf){ first, cnt, 0u, {0}, n->bounds };
            *out_idx  = ml_idx;
            *out_kind = PBRT_LEAF_CURVE_MULTI;
            *out_meta = 0u;
        }
    } else if (n->kind == NODE_KIND_BLP) {
        u32 first = cur->n_hot_blps;
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[pbuf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            const PbrtBilinearPatchMesh *mesh = builder->blpmeshes[g->shape_id];
            const i32 *v = &mesh->indices[4u * ref->prim_id];
            bvh->hot_blps[cur->n_hot_blps++] = (PbrtHotBLP){
                .p00 = mesh->p[v[0]],
                .p10 = mesh->p[v[1]],
                .p01 = mesh->p[v[2]],
                .p11 = mesh->p[v[3]],
                .group_id = ref->group_id,
                .alpha_tex_id = g->alpha_tex_id,
                .face_index = mesh->face_indices ? mesh->face_indices[ref->prim_id] : 0,
                .local_patch = ref->prim_id,
            };
        }
        if (cnt <= 255u) {
            *out_idx  = first;
            *out_kind = PBRT_LEAF_BLP;
            *out_meta = (u8)cnt;
        } else {
            u32 ml_idx = cur->n_multi_leaves++;
            bvh->multi_leaves[ml_idx] = (PbrtMultiLeaf){ first, cnt, 0u, {0}, n->bounds };
            *out_idx  = ml_idx;
            *out_kind = PBRT_LEAF_BLP_MULTI;
            *out_meta = 0u;
        }
    } else if (n->kind == NODE_KIND_INSTANCE) {
        u32 first = cur->n_hot_instances;
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[pbuf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            const PbrtBVHInstance *src = &builder->instances[g->shape_id];
            PbrtHotInstance *dst = &bvh->hot_instances[cur->n_hot_instances++];
            memset(dst, 0, sizeof(*dst));
            dst->blas = src->blas;
            if (src->is_animated) {
                u32 ai = cur->n_anim_xforms++;
                bvh->anim_xforms[ai] = src->anim_render_from_obj;
                dst->flags = 2u;
                dst->anim_idx = ai;
                dst->render_from_obj = src->anim_render_from_obj.start_xf;
            } else {
                for (i32 r = 0; r < 3; ++r)
                    for (i32 c = 0; c < 4; ++c)
                        dst->obj_from_render[r][c] = src->render_from_obj.m_inv.m[r][c];
                dst->flags = transform_is_identity(&src->render_from_obj) ? 1u : 0u;
                dst->anim_idx = UINT32_MAX;
                dst->render_from_obj = src->render_from_obj;
            }
            dst->material_override = src->material_override;
            dst->area_light_override = src->area_light_override;
            dst->medium_inside = src->medium_inside;
            dst->medium_outside = src->medium_outside;
            dst->has_medium_override = src->has_medium_override;
        }
        if (cnt <= 255u) {
            bvh->hot_instances[first].leaf_bounds = n->bounds;
            *out_idx  = first;
            *out_kind = PBRT_LEAF_INSTANCE;
            *out_meta = (u8)cnt;
        } else {
            u32 ml_idx = cur->n_multi_leaves++;
            bvh->multi_leaves[ml_idx] = (PbrtMultiLeaf){ first, cnt, 0u, {0}, n->bounds };
            *out_idx  = ml_idx;
            *out_kind = PBRT_LEAF_INSTANCE_MULTI;
            *out_meta = 0u;
        }
    } else {
        u32 first = cur->n_generic_prims;
        for (u32 i = 0; i < cnt; ++i) {
            const PbrtPrimRef *ref = &builder->prim_refs[pbuf[i]];
            const PbrtShapeGroup *g = &builder->groups[ref->group_id];
            PbrtPrimRef out_ref = *ref;
            if (g->shape_kind == PBRT_SHAPE_INSTANCE) {
                const PbrtBVHInstance *src = &builder->instances[g->shape_id];
                u32 inst_slot = cur->n_hot_instances++;
                PbrtHotInstance *dst = &bvh->hot_instances[inst_slot];
                memset(dst, 0, sizeof(*dst));
                dst->blas = src->blas;
                if (src->is_animated) {
                    u32 ai = cur->n_anim_xforms++;
                    bvh->anim_xforms[ai] = src->anim_render_from_obj;
                    dst->flags = 2u;
                    dst->anim_idx = ai;
                    dst->render_from_obj = src->anim_render_from_obj.start_xf;
                } else {
                    for (i32 r = 0; r < 3; ++r)
                        for (i32 c = 0; c < 4; ++c)
                            dst->obj_from_render[r][c] = src->render_from_obj.m_inv.m[r][c];
                    dst->flags = transform_is_identity(&src->render_from_obj) ? 1u : 0u;
                    dst->anim_idx = UINT32_MAX;
                    dst->render_from_obj = src->render_from_obj;
                }
                dst->material_override = src->material_override;
                dst->area_light_override = src->area_light_override;
                dst->medium_inside = src->medium_inside;
                dst->medium_outside = src->medium_outside;
                dst->has_medium_override = src->has_medium_override;
                out_ref.prim_id = inst_slot;
            } else if (g->shape_kind == PBRT_SHAPE_CURVE) {
                PbrtCurve seg;
                pbrt_curve_extract_subseg(&builder->curves[ref->prim_id >> 6], ref->prim_id & 63u, &seg);
                u32 hc_slot = cur->n_hot_curves++;
                PbrtCurveRibbonData *rib_ptr = nullptr;
                if (seg.type == PBRT_CURVE_RIBBON) {
                    u32 rib_idx = cur->n_curve_ribbons++;
                    rib_ptr = &bvh->curve_ribbons[rib_idx];
                    bvh->hot_curve_ribbon_idx[hc_slot] = rib_idx;
                } else if (bvh->hot_curve_ribbon_idx) {
                    bvh->hot_curve_ribbon_idx[hc_slot] = UINT32_MAX;
                }
                pbrt_curve_pack_hot(&seg, ref->group_id, g->alpha_tex_id >= 0,
                                    &bvh->hot_curves[hc_slot], rib_ptr);
                out_ref.prim_id = hc_slot;
            }
            bvh->generic_refs[cur->n_generic_prims++] = out_ref;
        }
        u32 ml_idx = cur->n_multi_leaves++;
        bvh->multi_leaves[ml_idx] = (PbrtMultiLeaf){ first, cnt, 0u, {0}, n->bounds };
        *out_idx  = ml_idx;
        *out_kind = PBRT_LEAF_GENERIC;
        *out_meta = 0u;
    }

    if (pbuf != stack_buf) sys_free(pbuf);
}

static void emit_cw_node(const BVH2Node *nodes, i32 bvh2_idx, u32 dst_node_idx,
                         const u32 *prim_order, const PbrtBVHBuilder *builder,
                         PbrtBVH *bvh, CWCounts *cur) {
    i32 ch[8];
    u8 visit[4][3];
    i32 nch = expand_cw_children(nodes, bvh2_idx, ch, visit);

    Bounds3f c_bounds[8];
    u32      c_idx[8];
    u8       c_kind[8];
    u8       c_meta[8];
    i32      int_bvh2[8];
    u32      int_dst[8];
    i32      n_internal = 0;
    i32      out_slot = 0;
    u8       imask = 0u;


    /* First count internal children so we reserve them contiguously at base_child */
    for (i32 i = 0; i < nch; ++i)
        if (!bvh2_is_cw_leaf(&nodes[ch[i]])) ++n_internal;
    u32 base_child = cur->n_nodes;
    cur->n_nodes += (u32)n_internal;

    i32 int_rank = 0;
    for (i32 i = 0; i < nch; ++i) {
        if (bvh2_is_cw_leaf(&nodes[ch[i]])) {
            u32 li = 0; u8 lk = PBRT_LEAF_EMPTY; u8 lm = 0;
            emit_cw_leaf(nodes, ch[i], prim_order, builder, bvh, cur, &li, &lk, &lm);
            if (lk != PBRT_LEAF_EMPTY) {
                c_bounds[out_slot] = nodes[ch[i]].bounds;
                c_idx[out_slot]    = li;
                c_kind[out_slot]   = lk;
                c_meta[out_slot]   = lm;
                ++out_slot;
            }
        } else {
            u32 child_node_id = base_child + (u32)int_rank;
            c_bounds[out_slot] = nodes[ch[i]].bounds;
            c_idx[out_slot]    = child_node_id;
            c_kind[out_slot]   = PBRT_LEAF_INTERIOR;
            c_meta[out_slot]   = (u8)(0x20u | (u8)int_rank);
            imask             |= (u8)(1u << out_slot);
            int_bvh2[int_rank] = ch[i];
            int_dst[int_rank]  = child_node_id;
            ++int_rank;
            ++out_slot;
        }
    }

    pack_cwbvh8_node(&bvh->nodes[dst_node_idx], out_slot, c_bounds, c_idx, c_kind, c_meta,
                     imask, visit);

    for (i32 r = 0; r < int_rank; ++r)
        emit_cw_node(nodes, int_bvh2[r], int_dst[r], prim_order, builder, bvh, cur);
}

/* Parallel CWBVH8 collapse helpers (top BFS frontier -> parallel count -> prefix-sum -> parallel emit) */
constexpr i32 CW_MAX_TOP   = 128;
constexpr i32 CW_MAX_FRONT = 256;

typedef struct CWTopItem {
    i32 bvh2_idx;
    u32 dst_node_idx;
    u32 base_child;
} CWTopItem;

typedef struct CWFrontTask {
    i32      bvh2_idx;
    u32      dst_node_idx;
    u32      subtree_prims;
    CWCounts counts;
    CWCounts off;
} CWFrontTask;

PBRT_INLINE void cw_counts_add(CWCounts *acc, const CWCounts *d) {
    acc->n_nodes         += d->n_nodes;
    acc->n_tri8_blocks   += d->n_tri8_blocks;
    acc->n_alpha_blocks  += d->n_alpha_blocks;
    acc->n_hot_curves    += d->n_hot_curves;
    acc->n_curve_ribbons += d->n_curve_ribbons;
    acc->n_hot_blps      += d->n_hot_blps;
    acc->n_hot_instances += d->n_hot_instances;
    acc->n_anim_xforms   += d->n_anim_xforms;
    acc->n_multi_leaves  += d->n_multi_leaves;
    acc->n_generic_prims += d->n_generic_prims;
}

typedef struct CWParCtx {
    const BVH2Node       *nodes;
    const u32            *prim_order;
    const PbrtBVHBuilder *builder;
    PbrtBVH              *bvh;
    CWFrontTask          *front;
    const i32            *order;
} CWParCtx;

static void cw_count_par_worker(i64 s0, i64 s1, i32 tid, void *vctx) {
    (void)tid;
    CWParCtx *ctx = (CWParCtx *)vctx;
    for (i64 i = s0; i < s1; ++i) {
        CWFrontTask *ft = &ctx->front[i];
        memset(&ft->counts, 0, sizeof(ft->counts));
        count_cw_subtree(ctx->nodes, ft->bvh2_idx, ctx->prim_order, ctx->builder, &ft->counts);
        /* Frontier root dst_node_idx was already reserved in top_counts.n_nodes */
        if (ft->counts.n_nodes > 0u) ft->counts.n_nodes -= 1u;
    }
}

static void cw_emit_par_worker(i64 s0, i64 s1, i32 tid, void *vctx) {
    (void)tid;
    CWParCtx *ctx = (CWParCtx *)vctx;
    for (i64 i = s0; i < s1; ++i) {
        CWFrontTask *ft = &ctx->front[ctx->order[i]];
        CWCounts local = ft->off;
        emit_cw_node(ctx->nodes, ft->bvh2_idx, ft->dst_node_idx,
                     ctx->prim_order, ctx->builder, ctx->bvh, &local);
    }
}

typedef struct CompactOrderCtx {
    const BVHBuildPrim *bprims;
    u32                *prim_order;
} CompactOrderCtx;

static void compact_order_worker(i64 s0, i64 s1, i32 tid, void *vctx) {
    (void)tid;
    CompactOrderCtx *ctx = (CompactOrderCtx *)vctx;
    for (i64 i = s0; i < s1; ++i)
        ctx->prim_order[i] = ctx->bprims[i].prim_index;
}

static void alloc_cwbvh8_arrays(PbrtBVH *out_bvh, const CWCounts *totals) {
    if (totals->n_nodes)
        out_bvh->nodes = bvh_alloc(totals->n_nodes, sizeof(PbrtCWBVH8Node), 64);
    if (totals->n_tri8_blocks > 0) {
        out_bvh->tri8_verts = (PbrtTri8 *)bvh_alloc(totals->n_tri8_blocks, sizeof(PbrtTri8), alignof(PbrtTri8));
        out_bvh->tri8_order = bvh_alloc(totals->n_tri8_blocks, sizeof(u32), 16);
        out_bvh->tri8_meta  = (PbrtTri8Meta *)bvh_alloc(totals->n_tri8_blocks, sizeof(PbrtTri8Meta), 16);
    }
    if (totals->n_alpha_blocks > 0) {
        out_bvh->alpha_verts = (PbrtTri8 *)bvh_alloc(totals->n_alpha_blocks, sizeof(PbrtTri8), alignof(PbrtTri8));
        out_bvh->alpha_order = bvh_alloc(totals->n_alpha_blocks, sizeof(u32), 16);
        out_bvh->alpha_meta  = (PbrtAlphaTri8Meta *)bvh_alloc(totals->n_alpha_blocks, sizeof(PbrtAlphaTri8Meta), 32);
    }
    if (totals->n_hot_curves > 0) {
        out_bvh->hot_curves = (PbrtHotCurve *)bvh_alloc(totals->n_hot_curves, sizeof(PbrtHotCurve), 64);
    }
    if (totals->n_curve_ribbons > 0) {
        out_bvh->hot_curve_ribbon_idx = (u32 *)bvh_alloc(totals->n_hot_curves, sizeof(u32), 16);
        out_bvh->curve_ribbons = (PbrtCurveRibbonData *)bvh_alloc(totals->n_curve_ribbons, sizeof(PbrtCurveRibbonData), 16);
    }
    if (totals->n_hot_blps > 0) {
        out_bvh->hot_blps = (PbrtHotBLP *)bvh_alloc(totals->n_hot_blps, sizeof(PbrtHotBLP), 64);
    }
    if (totals->n_hot_instances > 0) {
        out_bvh->hot_instances = (PbrtHotInstance *)bvh_alloc(totals->n_hot_instances, sizeof(PbrtHotInstance), 64);
    }
    if (totals->n_anim_xforms > 0) {
        out_bvh->anim_xforms = (PbrtAnimatedTransform *)bvh_alloc(totals->n_anim_xforms, sizeof(PbrtAnimatedTransform), 16);
    }
    if (totals->n_multi_leaves > 0) {
        out_bvh->multi_leaves = (PbrtMultiLeaf *)bvh_alloc(totals->n_multi_leaves, sizeof(PbrtMultiLeaf), 16);
    }
    if (totals->n_generic_prims > 0) {
        out_bvh->generic_refs = (PbrtPrimRef *)bvh_alloc(totals->n_generic_prims, sizeof(PbrtPrimRef), 16);
    }
}

/* A kd node has adjacent lower child and an explicit upper child. Leaves
 * keep primitive indices in the order produced by the bound-edge sweep. */
typedef struct PbrtKdNode {
    Float split;
    u32 index, count;
    i32 axis;  // -1 for a leaf
} PbrtKdNode;

typedef struct {
    Bounds3f bounds;
    u32 first, count, depth, bad_splits, upper_parent;
} KdBuildTask;

static void kd_set_component(Vec3f *v, i32 axis, Float value) {
    if (axis == 0) v->x = value;
    else if (axis == 1) v->y = value;
    else v->z = value;
}

static i32 kd_choose_plane(const PbrtAccelOptions *opt, const BVHBuildPrim *prims,
                           const u32 *ids, KdBuildTask *job, PrimitiveKey *edges, u32 *offset) {
    Bounds3f bounds = job->bounds;
    u32 n = job->count;
    Float total_area = bounds3f_surface_area(bounds);
    if (n <= opt->max_node_prims || !(total_area > 0)) return -1;
    Float inverse_area = 1 / total_area;
    Vec3f d = bounds3f_diagonal(bounds);
    i32 axis = bounds3f_max_dim(bounds);
    const Float leaf_cost = (Float)opt->isect_cost * (Float)n;
    for (i32 retry = 0; retry < 3; ++retry, axis = (axis + 1) % 3) {
        for (u32 i = 0; i < n; ++i) {
            u32 p = ids[i];
            edges[2 * i] = (PrimitiveKey){ prims[p].pmin[axis], p, false };
            edges[2 * i + 1] = (PrimitiveKey){ prims[p].pmax[axis], p, true };
        }
        key_sort(edges, 2 * n);
        Float lo = v3_comp(bounds.pmin, axis), hi = v3_comp(bounds.pmax, axis);
        Float a = v3_comp(d, (axis + 1) % 3), b = v3_comp(d, (axis + 2) % 3);
        Float best = PBRT_INF;
        u32 below = 0, above = n;
        for (u32 i = 0; i < 2 * n; ++i) {
            if (edges[i].end) --above;
            Float t = edges[i].value;
            if (t > lo && t < hi) {
                Float pl = 2 * (a * b + (t - lo) * (a + b)) * inverse_area;
                Float pr = 2 * (a * b + (hi - t) * (a + b)) * inverse_area;
                Float bonus = (!below || !above) ? opt->empty_bonus : 0;
                Float cost = (Float)opt->traversal_cost + (Float)opt->isect_cost * (1 - bonus) *
                             (pl * (Float)below + pr * (Float)above);
                if (cost < best) {
                    best = cost;
                    *offset = i;
                }
            }
            if (!edges[i].end) ++below;
        }
        if (best == PBRT_INF) continue;
        if (best > leaf_cost) ++job->bad_splits;
        if ((best > 4 * leaf_cost && n < 16) || job->bad_splits == 3) return -1;
        return axis;
    }
    return -1;
}

static void kd_build(PbrtBVHBuilder *b, PbrtBVH *tree, const BVHBuildPrim *prims) {
    u32 n = b->n_prims;
    const PbrtAccelOptions *opt = &b->options;
    SimdBox box, centers;
    compute_range_bounds(prims, 0, n, &box, &centers);
    tree->world_bounds = simd_box_to_bounds3f(box);
    u32 *ids = bvh_alloc(n, sizeof(u32), 16);
    for (u32 i = 0; i < n; ++i) ids[i] = i;
    // Pack each curve and instance once. Spatial splits can reference
    // a primitive from both children but share this geometry and metadata.
    BVH2Node leaf = { .bounds = tree->world_bounds, .first_prim = 0, .n_prims = n,
                      .subtree_prims = n, .is_leaf = 1, .kind = NODE_KIND_GENERIC };
    CWCounts counts = {}, cur = {};
    count_cw_leaf(&leaf, 0, ids, b, &counts);
    alloc_cwbvh8_arrays(tree, &counts);
    u32 index;
    u8 kind, meta;
    emit_cw_leaf(&leaf, 0, ids, b, tree, &cur, &index, &kind, &meta);
    tree->n_generic_prims = cur.n_generic_prims;
    tree->n_hot_curves = cur.n_hot_curves;
    tree->n_curve_ribbons = cur.n_curve_ribbons;
    tree->n_hot_instances = cur.n_hot_instances;
    tree->n_anim_xforms = cur.n_anim_xforms;
    tree->n_multi_leaves = cur.n_multi_leaves;
    tree->has_hot_curves = cur.n_hot_curves != 0;

    // Work and scratch grow with the visited tree, not a user-supplied
    // maxdepth. The next lower child consumes the tail of the index stack.
    u32 max_depth = opt->max_depth > 0 ? (u32)opt->max_depth
        : (u32)(8.5f + 1.3f * (Float)(31 - __builtin_clz(n)));
    PrimitiveKey *edges = bvh_alloc(2 * (usize)n, sizeof(PrimitiveKey), 16);
    u32 id_cap = n, node_cap = 0, pending_cap = 0, count = 0, stored = 0, stored_cap = 0;
    KdBuildTask *pending = nullptr;
    BVH_VEC_GROW(pending, count, pending_cap, 1, KdBuildTask);
    pending[count++] = (KdBuildTask){ tree->world_bounds, 0, n, 0, 0, UINT32_MAX };
    while (count) {
        KdBuildTask job = pending[--count];
        BVH_VEC_GROW(tree->kd_nodes, tree->n_nodes, node_cap, 1, PbrtKdNode);
        u32 idx = tree->n_nodes++;
        if (job.upper_parent != UINT32_MAX) tree->kd_nodes[job.upper_parent].index = idx;
        if (job.depth > tree->kd_depth) tree->kd_depth = job.depth;
        u32 off = 0;
        i32 axis = job.depth >= max_depth ? -1 :
            kd_choose_plane(opt, prims, ids + job.first, &job, edges, &off);
        if (axis < 0) {
            tree->kd_nodes[idx] = (PbrtKdNode){ .axis = -1, .index = stored, .count = job.count };
            if (job.count) {
                BVH_VEC_GROW(tree->kd_indices, stored, stored_cap, job.count, u32);
                memcpy(tree->kd_indices + stored, ids + job.first, (usize)job.count * sizeof(u32));
                stored += job.count;
            }
            continue;
        }
        Float t = edges[off].value;
        tree->kd_nodes[idx] = (PbrtKdNode){ .split = t, .axis = axis };
        KdBuildTask upper = job, lower = job;
        upper.depth = lower.depth = job.depth + 1;
        upper.upper_parent = idx;
        lower.upper_parent = UINT32_MAX;
        kd_set_component(&upper.bounds.pmin, axis, t);
        kd_set_component(&lower.bounds.pmax, axis, t);
        u32 end = job.first;
        BVH_VEC_GROW(ids, end, id_cap, 2 * job.count, u32);
        for (u32 i = off + 1; i < 2 * job.count; ++i)
            if (edges[i].end) ids[end++] = edges[i].index;
        upper.count = end - upper.first;
        lower.first = end;
        for (u32 i = 0; i < off; ++i)
            if (!edges[i].end) ids[end++] = edges[i].index;
        lower.count = end - lower.first;
        BVH_VEC_GROW(pending, count, pending_cap, 2, KdBuildTask);
        pending[count++] = upper;
        pending[count++] = lower;
    }
    sys_free(pending);
    sys_free(edges);
    sys_free(ids);
}


static bool bvh_build_impl(PbrtBVHBuilder *b, PbrtBVH *out_bvh, bool consume) {
    memset(out_bvh, 0, sizeof(*out_bvh));
    out_bvh->world_bounds = bounds3f_empty();
    if (!b || b->n_prims == 0) {
        if (b && consume) pbrt_bvh_builder_destroy(b);
        return true;
    }

    u32 n_prims = b->n_prims;
    /* BVH2 child indices are signed, including the parallel slice padding.
     * Each CWBVH8 output count is bounded by the primitive or node count. */
    usize max_bvh2_nodes = (usize)n_prims * 2u + 256u;
    if (max_bvh2_nodes > INT32_MAX)
        bvh_fatal("BVH node index overflow\n");

    /* Match the reference leaf size, including mixed primitive leaves. */
    const u32 sah_leaf_max = b->options.max_node_prims ? b->options.max_node_prims : 4u;

    /* 1. Compute per-primitive bounds in parallel */
    BVHBuildPrim *bprims = (BVHBuildPrim *)bvh_alloc(n_prims, sizeof(BVHBuildPrim), 64);
    FillBuildPrimsCtx fctx = { b, bprims };
    if (n_prims >= 16384u && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, (i64)n_prims, 4096, fill_bprims_worker, &fctx);
    else
        fill_bprims_worker(0, (i64)n_prims, 0, &fctx);

    if (b->options.method == PBRT_ACCEL_KDTREE) {
        kd_build(b, out_bvh, bprims);
        sys_free(bprims);
        goto transfer;
    }

    /* 2. Build a binary hierarchy with the requested split method. */
    BVH2Node *bvh2_nodes = (BVH2Node *)bvh_alloc(max_bvh2_nodes, sizeof(BVH2Node), 16);
    u32 bvh2_cnt = 0;
    i32 root_idx;
    if (b->options.method == PBRT_ACCEL_HLBVH) {
        root_idx = build_hlbvh(bprims, n_prims, sah_leaf_max, bvh2_nodes);
    } else if (b->options.method == PBRT_ACCEL_EQUAL || b->options.method == PBRT_ACCEL_MIDDLE) {
        SimdBox root_b, root_c;
        compute_range_bounds(bprims, 0, n_prims, &root_b, &root_c);
        BVHSplit split = { b->options.method, bvh_alloc(n_prims, sizeof(PrimitiveKey), 16) };
        root_idx = bvh2_build_rec(bprims, 0, n_prims, 0, sah_leaf_max, &split,
                                   root_b, root_c, bvh2_nodes, &bvh2_cnt);
        sys_free(split.keys);
    } else {
        root_idx = build_bvh2_parallel(bprims, n_prims, sah_leaf_max, bvh2_nodes, &bvh2_cnt);
    }
    out_bvh->world_bounds = bvh2_nodes[root_idx].bounds;

    /* Compact 32B BVHBuildPrim[] -> 4B prim_order[] and release bprims BEFORE classify/emit */
    u32 *prim_order = (u32 *)bvh_alloc(n_prims, sizeof(u32), 16);
    CompactOrderCtx co_ctx = { bprims, prim_order };
    if (n_prims >= 65536u && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, (i64)n_prims, 8192, compact_order_worker, &co_ctx);
    else
        compact_order_worker(0, (i64)n_prims, 0, &co_ctx);
    sys_free(bprims);

    /* 3. Bottom-up classification & collapse marking (parallel on large meshes) */
    classify_bvh2_parallel(bvh2_nodes, root_idx, n_prims, prim_order, b->prim_refs, b->groups);

    /* 4-6. Count, allocate & emit CWBVH8 (parallel subtree collapse for large meshes) */
    /* Use the same top-level emission order and leaf offsets for every pool. */
    if (n_prims >= BVH2_PAR_THRESH && !bvh2_is_cw_leaf(&bvh2_nodes[root_idx])) {
        constexpr i32 target_front = BVH2_MAX_TASKS;
        CWTopItem top_items[CW_MAX_TOP];
        i32 n_top = 0;
        struct { i32 bvh2_idx; u32 dst_node_idx; } queue[CW_MAX_TOP + CW_MAX_FRONT + 16];
        i32 q_head = 0, q_tail = 0;
        queue[q_tail++] = (typeof(queue[0])){ root_idx, 0u };
        u32 next_node_id = 1u;
        CWCounts top_counts = {0};

        while (q_head < q_tail &&
               (q_tail - q_head) < target_front &&
               n_top < CW_MAX_TOP &&
               (q_tail - q_head + 8) <= CW_MAX_FRONT) {
            i32 cur_bvh2 = queue[q_head].bvh2_idx;
            u32 cur_dst  = queue[q_head].dst_node_idx;
            ++q_head;

            i32 ch[8];
            i32 nch = expand_cw_children(bvh2_nodes, cur_bvh2, ch, nullptr);
            i32 n_internal = 0;
            for (i32 i = 0; i < nch; ++i)
                if (!bvh2_is_cw_leaf(&bvh2_nodes[ch[i]])) ++n_internal;
            u32 base_child = next_node_id;
            next_node_id += (u32)n_internal;
            top_items[n_top++] = (CWTopItem){ cur_bvh2, cur_dst, base_child };

            i32 int_rank = 0;
            for (i32 i = 0; i < nch; ++i) {
                if (bvh2_is_cw_leaf(&bvh2_nodes[ch[i]])) {
                    count_cw_leaf(bvh2_nodes, ch[i], prim_order, b, &top_counts);
                } else {
                    queue[q_tail++] = (typeof(queue[0])){ ch[i], base_child + (u32)int_rank };
                    ++int_rank;
                }
            }
        }
        top_counts.n_nodes = next_node_id;

        i32 n_front = q_tail - q_head;
        CWFrontTask front[CW_MAX_FRONT];
        i32 order[CW_MAX_FRONT];
        for (i32 f = 0; f < n_front; ++f) {
            i32 bi = queue[q_head + f].bvh2_idx;
            front[f] = (CWFrontTask){
                .bvh2_idx      = bi,
                .dst_node_idx  = queue[q_head + f].dst_node_idx,
                .subtree_prims = bvh2_nodes[bi].subtree_prims,
                .counts        = {0},
                .off           = {0},
            };
            order[f] = f;
        }

        CWParCtx pctx = { bvh2_nodes, prim_order, b, out_bvh, front, order };
        if (n_front > 0)
            sys_parallel_for(0, n_front, 1, cw_count_par_worker, &pctx);

        CWCounts totals = top_counts;
        for (i32 f = 0; f < n_front; ++f) {
            front[f].off = totals;
            cw_counts_add(&totals, &front[f].counts);
        }

        alloc_cwbvh8_arrays(out_bvh, &totals);

        /* Emit small top CWBVH8 tree serially (exact same BFS order) */
        CWCounts top_cur = {0};
        for (i32 t = 0; t < n_top; ++t) {
            i32 ch[8];
            u8 visit[4][3];
            i32 nch = expand_cw_children(bvh2_nodes, top_items[t].bvh2_idx, ch, visit);
            Bounds3f c_bounds[8];
            u32      c_idx[8];
            u8       c_kind[8];
            u8       c_meta[8];
            i32      out_slot = 0;
            u8       imask = 0u;

            u32      base_child = top_items[t].base_child;
            i32      int_rank = 0;
            for (i32 i = 0; i < nch; ++i) {
                if (bvh2_is_cw_leaf(&bvh2_nodes[ch[i]])) {
                    u32 li = 0; u8 lk = PBRT_LEAF_EMPTY; u8 lm = 0;
                    emit_cw_leaf(bvh2_nodes, ch[i], prim_order, b, out_bvh, &top_cur, &li, &lk, &lm);
                    if (lk != PBRT_LEAF_EMPTY) {
                        c_bounds[out_slot] = bvh2_nodes[ch[i]].bounds;
                        c_idx[out_slot]    = li;
                        c_kind[out_slot]   = lk;
                        c_meta[out_slot]   = lm;
                        ++out_slot;
                    }
                } else {
                    c_bounds[out_slot] = bvh2_nodes[ch[i]].bounds;
                    c_idx[out_slot]    = base_child + (u32)int_rank;
                    c_kind[out_slot]   = PBRT_LEAF_INTERIOR;
                    c_meta[out_slot]   = (u8)(0x20u | (u8)int_rank);
                    imask             |= (u8)(1u << out_slot);
                    ++int_rank;
                    ++out_slot;
                }
            }
            pack_cwbvh8_node(&out_bvh->nodes[top_items[t].dst_node_idx], out_slot,
                             c_bounds, c_idx, c_kind, c_meta, imask, visit);
        }

        /* LPT-sort frontier subtrees descending by prim count and emit in parallel */
        for (i32 i = 1; i < n_front; ++i) {
            i32 key = order[i];
            u32 kp = front[key].subtree_prims;
            i32 j = i - 1;
            while (j >= 0 && front[order[j]].subtree_prims < kp) {
                order[j + 1] = order[j];
                --j;
            }
            order[j + 1] = key;
        }
        if (n_front > 0)
            sys_parallel_for(0, n_front, 1, cw_emit_par_worker, &pctx);

        out_bvh->n_nodes         = totals.n_nodes;
        out_bvh->n_tri8_blocks   = totals.n_tri8_blocks;
        out_bvh->n_alpha_blocks  = totals.n_alpha_blocks;
        out_bvh->n_hot_curves    = totals.n_hot_curves;
        out_bvh->n_curve_ribbons = totals.n_curve_ribbons;
        out_bvh->n_hot_blps      = totals.n_hot_blps;
        out_bvh->n_hot_instances = totals.n_hot_instances;
        out_bvh->n_anim_xforms   = totals.n_anim_xforms;
        out_bvh->n_multi_leaves  = totals.n_multi_leaves;
        out_bvh->n_generic_prims = totals.n_generic_prims;
        out_bvh->has_tri8        = (totals.n_tri8_blocks > 0 || totals.n_alpha_blocks > 0);
        out_bvh->has_hot_curves  = (totals.n_hot_curves > 0);
        out_bvh->root_leaf_only  = (totals.n_nodes > 0u && out_bvh->nodes[0].imask == 0u);
    } else {
        /* Small-mesh serial path */
        CWCounts totals = {0};
        if (bvh2_is_cw_leaf(&bvh2_nodes[root_idx])) {
            totals.n_nodes = 1u;
            count_cw_leaf(bvh2_nodes, root_idx, prim_order, b, &totals);
        } else {
            count_cw_subtree(bvh2_nodes, root_idx, prim_order, b, &totals);
        }

        alloc_cwbvh8_arrays(out_bvh, &totals);

        CWCounts cur = {0};
        cur.n_nodes = 1u; /* root is always at nodes[0] */
        if (bvh2_is_cw_leaf(&bvh2_nodes[root_idx])) {
            u32 li = 0; u8 lk = PBRT_LEAF_EMPTY; u8 lm = 0;
            emit_cw_leaf(bvh2_nodes, root_idx, prim_order, b, out_bvh, &cur, &li, &lk, &lm);
            Bounds3f cb[8]; cb[0] = bvh2_nodes[root_idx].bounds;
            u32 ci[8] = { li }; u8 ck[8] = { lk }; u8 cm[8] = { lm };
            pack_cwbvh8_node(&out_bvh->nodes[0], lk != PBRT_LEAF_EMPTY ? 1 : 0,
                             cb, ci, ck, cm, 0u, nullptr);
        } else {
            emit_cw_node(bvh2_nodes, root_idx, 0u, prim_order, b, out_bvh, &cur);
        }

        out_bvh->n_nodes         = cur.n_nodes;
        out_bvh->n_tri8_blocks   = cur.n_tri8_blocks;
        out_bvh->n_alpha_blocks  = cur.n_alpha_blocks;
        out_bvh->n_hot_curves    = cur.n_hot_curves;
        out_bvh->n_curve_ribbons = cur.n_curve_ribbons;
        out_bvh->n_hot_blps      = cur.n_hot_blps;
        out_bvh->n_hot_instances = cur.n_hot_instances;
        out_bvh->n_anim_xforms   = cur.n_anim_xforms;
        out_bvh->n_multi_leaves  = cur.n_multi_leaves;
        out_bvh->n_generic_prims = cur.n_generic_prims;
        out_bvh->has_tri8        = (cur.n_tri8_blocks > 0 || cur.n_alpha_blocks > 0);
        out_bvh->has_hot_curves  = (cur.n_hot_curves > 0);
        out_bvh->root_leaf_only  = (cur.n_nodes > 0u && out_bvh->nodes[0].imask == 0u);
    }

    sys_free(bvh2_nodes);
    sys_free(prim_order);

transfer:
    /* Transfer (zero-copy when consume) or copy shape-group & referenced geometry tables */
    if (consume) {
        out_bvh->curve_xforms = b->curve_xforms;
        out_bvh->n_groups    = b->n_groups;    out_bvh->groups    = b->groups;
        out_bvh->n_trimeshes = b->n_trimeshes; out_bvh->trimeshes = b->trimeshes;
        out_bvh->n_blpmeshes = b->n_blpmeshes; out_bvh->blpmeshes = b->blpmeshes;
        out_bvh->n_spheres   = b->n_spheres;   out_bvh->spheres   = b->spheres;
        out_bvh->n_cylinders = b->n_cylinders; out_bvh->cylinders = b->cylinders;
        out_bvh->n_disks     = b->n_disks;     out_bvh->disks     = b->disks;
        sys_free(b->prim_refs);
        sys_free(b->curves);
        sys_free(b->instances);
        memset(b, 0, sizeof(*b));
    } else {
        if (b->n_curve_xforms) {
            out_bvh->curve_xforms = bvh_alloc(b->n_curve_xforms, sizeof(Transform), 16);
            memcpy(out_bvh->curve_xforms, b->curve_xforms, (usize)b->n_curve_xforms * sizeof(Transform));
        }
        if (b->n_groups > 0) {
            out_bvh->n_groups = b->n_groups;
            out_bvh->groups = (PbrtShapeGroup *)bvh_alloc(b->n_groups, sizeof(PbrtShapeGroup), 16);
            memcpy(out_bvh->groups, b->groups, (usize)b->n_groups * sizeof(PbrtShapeGroup));
        }
        if (b->n_trimeshes > 0) {
            out_bvh->n_trimeshes = b->n_trimeshes;
            out_bvh->trimeshes = (const PbrtTriangleMesh **)bvh_alloc(b->n_trimeshes, sizeof(PbrtTriangleMesh *), 16);
            memcpy(out_bvh->trimeshes, b->trimeshes, (usize)b->n_trimeshes * sizeof(PbrtTriangleMesh *));
        }
        if (b->n_blpmeshes > 0) {
            out_bvh->n_blpmeshes = b->n_blpmeshes;
            out_bvh->blpmeshes = (const PbrtBilinearPatchMesh **)bvh_alloc(b->n_blpmeshes, sizeof(PbrtBilinearPatchMesh *), 16);
            memcpy(out_bvh->blpmeshes, b->blpmeshes, (usize)b->n_blpmeshes * sizeof(PbrtBilinearPatchMesh *));
        }
        if (b->n_spheres > 0) {
            out_bvh->n_spheres = b->n_spheres;
            out_bvh->spheres = (PbrtSphere *)bvh_alloc(b->n_spheres, sizeof(PbrtSphere), 16);
            memcpy(out_bvh->spheres, b->spheres, (usize)b->n_spheres * sizeof(PbrtSphere));
        }
        if (b->n_cylinders > 0) {
            out_bvh->n_cylinders = b->n_cylinders;
            out_bvh->cylinders = (PbrtCylinder *)bvh_alloc(b->n_cylinders, sizeof(PbrtCylinder), 16);
            memcpy(out_bvh->cylinders, b->cylinders, (usize)b->n_cylinders * sizeof(PbrtCylinder));
        }
        if (b->n_disks > 0) {
            out_bvh->n_disks = b->n_disks;
            out_bvh->disks = (PbrtDisk *)bvh_alloc(b->n_disks, sizeof(PbrtDisk), 16);
            memcpy(out_bvh->disks, b->disks, (usize)b->n_disks * sizeof(PbrtDisk));
        }
    }
    return true;
}

bool pbrt_bvh_build(const PbrtBVHBuilder *b, PbrtBVH *out_bvh) {
    return bvh_build_impl((PbrtBVHBuilder *)b, out_bvh, false);
}

bool pbrt_bvh_build_consume(PbrtBVHBuilder *b, PbrtBVH *out_bvh) {
    return bvh_build_impl(b, out_bvh, true);
}

Bounds3f pbrt_bvh_bounds(const PbrtBVH *bvh) {
    return bvh ? bvh->world_bounds : bounds3f_empty();
}

void pbrt_bvh_destroy(PbrtBVH *bvh) {
    if (!bvh) return;
    sys_free(bvh->nodes);
    sys_free(bvh->kd_nodes);
    sys_free(bvh->kd_indices);
    sys_free(bvh->tri8_verts);
    sys_free(bvh->tri8_meta);
    sys_free(bvh->tri8_order);
    sys_free(bvh->alpha_verts);
    sys_free(bvh->alpha_meta);
    sys_free(bvh->alpha_order);
    sys_free(bvh->hot_curves);
    sys_free(bvh->hot_curve_ribbon_idx);
    sys_free(bvh->curve_ribbons);
    sys_free(bvh->hot_blps);
    sys_free(bvh->hot_instances);
    sys_free(bvh->anim_xforms);
    sys_free(bvh->multi_leaves);
    sys_free(bvh->generic_refs);
    sys_free(bvh->groups);
    sys_free(bvh->curve_xforms);
    sys_free(bvh->trimeshes);
    sys_free(bvh->blpmeshes);
    sys_free(bvh->spheres);
    sys_free(bvh->cylinders);
    sys_free(bvh->disks);
    memset(bvh, 0, sizeof(*bvh));
}

/* ============================================================================
 * 5. AVX2 / f32x8 Watertight Tri8 & AlphaTri8 Kernels (Zero Spills on Miss)
 * ============================================================================ */

typedef struct RayTriPrecomp {
    i32 kx, ky, kz;
    Float ox, oy, oz;
    Float sx, sy, sz;
} RayTriPrecomp;

typedef struct BVHRayTriCtx {
    Ray           ray;
    RayTriPrecomp rp;
} BVHRayTriCtx;


enum : u8 {
    BVH_HIT_NONE         = 0,
    BVH_HIT_TRI          = 1,
    BVH_HIT_ALPHA        = 2,
    BVH_HIT_CURVE        = 3,
    BVH_HIT_BLP          = 4,
    BVH_HIT_MATERIALIZED = 5,
};

typedef struct BVHCompactHit {
    u8 kind;
    union {
        struct {
            PbrtTriHit th;
            u32        block;
            u32        lane;
        } tri;
        struct {
            PbrtCurveHit ch;
            u32          idx;
        } curve;
        struct {
            PbrtBLPHit bh;
            u32        idx;
        } blp;
    } u;
} BVHCompactHit;

/* Combined single packed SIMD division for ray slab reciprocals (1/dx,1/dy,1/dz)
 * AND exact IEEE-754 watertight triangle shear (-dx/dz, -dy/dz, 1/dz). */
PBRT_INLINE Float4 bvh_prep_ray_inv_and_tri(Ray ray, bool has_tri8, RayTriPrecomp *out_rp) {
    if (PBRT_LIKELY(has_tri8)) {
        i32 kz = v3_max_dim(v3_abs(ray.d));
        i32 kx = (kz == 2) ? 0 : (kz + 1);
        i32 ky = (kx == 2) ? 0 : (kx + 1);
        Float dx = v3_comp(ray.d, kx);
        Float dy = v3_comp(ray.d, ky);
        Float dz = v3_comp(ray.d, kz);
        Float8 num8 = { PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0), PBRT_F(0.0), -dx, -dy, PBRT_F(1.0), PBRT_F(1.0) };
        Float8 den8 = { ray.d.x, ray.d.y, ray.d.z, PBRT_F(1.0), dz, dz, PBRT_F(1.0), PBRT_F(1.0) };
        Float8 q8   = num8 / den8;
        Float4 inv_d4 = { q8[0], q8[1], q8[2], PBRT_F(0.0) };
        out_rp->kx = kx;
        out_rp->ky = ky;
        out_rp->kz = kz;
        out_rp->ox = v3_comp(ray.o, kx);
        out_rp->oy = v3_comp(ray.o, ky);
        out_rp->oz = v3_comp(ray.o, kz);
        out_rp->sx = q8[4];
        out_rp->sy = q8[5];
        out_rp->sz = inv_d4[kz];
        return inv_d4;
    }
    Float4 d4 = { ray.d.x, ray.d.y, ray.d.z, PBRT_F(1.0) };
    return (Float4){ PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0), PBRT_F(0.0) } / d4;
}

PBRT_INLINE u32 test_tri8_edges(const PbrtTri8 *blk, i32 count, const RayTriPrecomp *rp,
                                Float8 *out_e0, Float8 *out_e1, Float8 *out_e2) {
    Float8 vox = v8_splat(rp->ox), voy = v8_splat(rp->oy), voz = v8_splat(rp->oz);
    Float8 vsx = v8_splat(rp->sx), vsy = v8_splat(rp->sy);

    Float8 p1tz = blk->p1[rp->kz] - voz;
    Float8 p1tx = (blk->p1[rp->kx] - vox) + vsx * p1tz;
    Float8 p1ty = (blk->p1[rp->ky] - voy) + vsy * p1tz;

    Float8 p2tz = blk->p2[rp->kz] - voz;
    Float8 p2tx = (blk->p2[rp->kx] - vox) + vsx * p2tz;
    Float8 p2ty = (blk->p2[rp->ky] - voy) + vsy * p2tz;

    Float8 e0 = v8_diff_of_prod(p1tx, p2ty, p1ty, p2tx);

    Float8 p0tz = blk->p0[rp->kz] - voz;
    Float8 p0tx = (blk->p0[rp->kx] - vox) + vsx * p0tz;
    Float8 p0ty = (blk->p0[rp->ky] - voy) + vsy * p0tz;

    Float8 e1 = v8_diff_of_prod(p2tx, p0ty, p2ty, p0tx);
    Float8 e2 = v8_diff_of_prod(p0tx, p1ty, p0ty, p1tx);

    /* Mark affected lanes as edge cases before rejecting by sign. The
     * existing scalar edge path recovers collapsed projections and scales
     * each transverse axis independently, including alpha and shadow rays. */
    Float8 mx = v8_max(v8_abs(p0tx), v8_max(v8_abs(p1tx), v8_abs(p2tx)));
    Float8 my = v8_max(v8_abs(p0ty), v8_max(v8_abs(p1ty), v8_abs(p2ty)));
    FloatMask8 scaled = (v8_min(mx, my) < v8_splat(1 / PBRT_GEOMETRY_LIMIT)) |
                        (v8_max(mx, my) > v8_splat(PBRT_GEOMETRY_LIMIT));
    *out_e0 = scaled ? v8_splat(0) : e0;
    *out_e1 = e1;
    *out_e2 = e2;

    const Float8 vzero = v8_splat(PBRT_F(0.0));
    Float8 min_e = v8_min(e0, v8_min(e1, e2));
    Float8 max_e = v8_max(e0, v8_max(e1, e2));
    u32 valid_mask = (1u << count) - 1u;
    return v8_movemask(scaled | (min_e >= vzero) | (max_e <= vzero)) & valid_mask;
}

PBRT_INLINE bool tri8_lane_check_dt(const PbrtTri8 *blk, const RayTriPrecomp *rp, i32 lane,
                                    Float e0_l, Float e1_l, Float e2_l, Float inv_det, Float t) {
    Float p0z_raw = blk->p0[rp->kz][lane] - rp->oz;
    Float p1z_raw = blk->p1[rp->kz][lane] - rp->oz;
    Float p2z_raw = blk->p2[rp->kz][lane] - rp->oz;
    Float p0x = (blk->p0[rp->kx][lane] - rp->ox) + rp->sx * p0z_raw;
    Float p0y = (blk->p0[rp->ky][lane] - rp->oy) + rp->sy * p0z_raw;
    Float p1x = (blk->p1[rp->kx][lane] - rp->ox) + rp->sx * p1z_raw;
    Float p1y = (blk->p1[rp->ky][lane] - rp->oy) + rp->sy * p1z_raw;
    Float p2x = (blk->p2[rp->kx][lane] - rp->ox) + rp->sx * p2z_raw;
    Float p2y = (blk->p2[rp->ky][lane] - rp->oy) + rp->sy * p2z_raw;
    Float p0z = p0z_raw * rp->sz;
    Float p1z = p1z_raw * rp->sz;
    Float p2z = p2z_raw * rp->sz;

    Float max_zt  = cf_max(cf_fabs(p0z), cf_max(cf_fabs(p1z), cf_fabs(p2z)));
    Float delta_z = pbrt_gamma(3) * max_zt;
    Float max_xt  = cf_max(cf_fabs(p0x), cf_max(cf_fabs(p1x), cf_fabs(p2x)));
    Float max_yt  = cf_max(cf_fabs(p0y), cf_max(cf_fabs(p1y), cf_fabs(p2y)));
    Float delta_x = pbrt_gamma(5) * (max_xt + max_zt);
    Float delta_y = pbrt_gamma(5) * (max_yt + max_zt);
    Float delta_e = PBRT_F(2.0) * (pbrt_gamma(2) * max_xt * max_yt + delta_y * max_xt + delta_x * max_yt);
    Float max_e   = cf_max(cf_fabs(e0_l), cf_max(cf_fabs(e1_l), cf_fabs(e2_l)));
    Float delta_t = PBRT_F(3.0) * (pbrt_gamma(3) * max_e * max_zt + delta_e * max_zt + delta_z * max_e)
                * cf_fabs(inv_det);
    return t > delta_t || (t > 0 && cf_min(p0z, cf_min(p1z, p2z)) > delta_z);
}

PBRT_NOINLINE PBRT_COLD static void tri8_closest_fallback(
    const PbrtTri8 *blk, u32 fb_mask, const Ray *ray,
    Float *cur_tmax, BVHCompactHit *hit, u32 blk_idx) {
    while (fb_mask) {
        i32 lane = __builtin_ctz(fb_mask);
        fb_mask &= fb_mask - 1u;
        Vec3f p0 = vec3(blk->p0[0][lane], blk->p0[1][lane], blk->p0[2][lane]);
        Vec3f p1 = vec3(blk->p1[0][lane], blk->p1[1][lane], blk->p1[2][lane]);
        Vec3f p2 = vec3(blk->p2[0][lane], blk->p2[1][lane], blk->p2[2][lane]);
        PbrtTriHit th;
        if (pbrt_intersect_triangle_raw(*ray, *cur_tmax, p0, p1, p2, &th)) {
            *cur_tmax    = th.t;
            hit->kind    = BVH_HIT_TRI;
            hit->u.tri.th    = th;
            hit->u.tri.block = blk_idx;
            hit->u.tri.lane  = (u32)lane;
        }
    }
}

PBRT_NOINLINE PBRT_COLD static bool tri8_any_fallback(
    const PbrtTri8 *blk, u32 fb_mask, const Ray *ray, Float t_max) {
    while (fb_mask) {
        i32 lane = __builtin_ctz(fb_mask);
        fb_mask &= fb_mask - 1u;
        Vec3f p0 = vec3(blk->p0[0][lane], blk->p0[1][lane], blk->p0[2][lane]);
        Vec3f p1 = vec3(blk->p1[0][lane], blk->p1[1][lane], blk->p1[2][lane]);
        Vec3f p2 = vec3(blk->p2[0][lane], blk->p2[1][lane], blk->p2[2][lane]);
        if (pbrt_intersect_triangle_raw(*ray, t_max, p0, p1, p2, nullptr))
            return true;
    }
    return false;
}

/* The current limit can reject the whole batch if no lane is eligible.
 * Otherwise tScaled * (1 / det) can round above the limit after a hit.
 * Keep all forward candidates for the per-lane limit checks in leaf order. */
PBRT_INLINE u32 tri8_closest_candidates(u32 mask, Float8 det, Float8 t_scaled, Float limit) {
    Float8 zero = v8_splat(PBRT_F(0.0));
    Float8 bound = v8_splat(limit) * det;
    FloatMask8 pos = (det > zero) & (t_scaled > zero);
    FloatMask8 neg = (det < zero) & (t_scaled < zero);
    FloatMask8 within = (pos & (t_scaled <= bound)) | (neg & (t_scaled >= bound));
    if (!(mask & v8_movemask(within))) return 0;
    return mask & v8_movemask(pos | neg);
}

PBRT_NOINLINE static void tri8_closest_tail(
    const PbrtTri8 *blk, u32 cand_mask,
    Float8 e0, Float8 e1, Float8 e2,
    const BVHRayTriCtx *rctx, Float *cur_tmax, BVHCompactHit *hit, u32 blk_idx) {
    const RayTriPrecomp *rp = &rctx->rp;
    const Float8 vzero = v8_splat(PBRT_F(0.0));

    u32 fb_mask = v8_movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (PBRT_UNLIKELY(fb_mask != 0u)) {
        cand_mask &= ~fb_mask;
        tri8_closest_fallback(blk, fb_mask, &rctx->ray, cur_tmax, hit, blk_idx);
        if (!cand_mask) return;
    }

    Float8 det = (e0 + e1) + e2;
    Float8 voz = v8_splat(rp->oz), vsz = v8_splat(rp->sz);
    Float8 p0tz = (blk->p0[rp->kz] - voz) * vsz;
    Float8 p1tz = (blk->p1[rp->kz] - voz) * vsz;
    Float8 p2tz = (blk->p2[rp->kz] - voz) * vsz;
    Float8 t_scaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

    cand_mask = tri8_closest_candidates(cand_mask, det, t_scaled, *cur_tmax);
    if (!cand_mask) return;

    while (cand_mask) {
        i32 lane = __builtin_ctz(cand_mask);
        cand_mask &= cand_mask - 1u;
        Float d_l = det[lane];
        Float ts_l = t_scaled[lane];
        if (d_l < PBRT_F(0.0)) {
            if (ts_l >= PBRT_F(0.0) || ts_l < (*cur_tmax) * d_l) continue;
        } else {
            if (ts_l <= PBRT_F(0.0) || ts_l > (*cur_tmax) * d_l) continue;
        }
        Float inv_det = PBRT_F(1.0) / d_l;
        Float e0_l = e0[lane], e1_l = e1[lane], e2_l = e2[lane];
        Float t = ts_l * inv_det;
        if (!tri8_lane_check_dt(blk, rp, lane, e0_l, e1_l, e2_l, inv_det, t)) continue;

        *cur_tmax     = t;
        hit->kind     = BVH_HIT_TRI;
        hit->u.tri.th    = (PbrtTriHit){ e0_l * inv_det, e1_l * inv_det, e2_l * inv_det, t };
        hit->u.tri.block = blk_idx;
        hit->u.tri.lane  = (u32)lane;
    }
}

PBRT_INLINE u32 tri8_any_dt_mask(
    const PbrtTri8 *blk, u32 cand_mask,
    Float8 e0, Float8 e1, Float8 e2,
    const RayTriPrecomp *rp, Float t_max, Float8 *out_inv_det, Float8 *out_t) {
    const Float8 vzero = v8_splat(PBRT_F(0.0));
    Float8 det = (e0 + e1) + e2;
    Float8 voz = v8_splat(rp->oz), vsz = v8_splat(rp->sz);
    Float8 p0z_raw = blk->p0[rp->kz] - voz;
    Float8 p1z_raw = blk->p1[rp->kz] - voz;
    Float8 p2z_raw = blk->p2[rp->kz] - voz;
    Float8 p0tz = p0z_raw * vsz;
    Float8 p1tz = p1z_raw * vsz;
    Float8 p2tz = p2z_raw * vsz;
    Float8 t_scaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

    Float8 tmax_det = v8_splat(t_max) * det;
    FloatMask8 det_pos = (det > vzero);
    FloatMask8 ok_pos  = (t_scaled > vzero) & (t_scaled <= tmax_det);
    FloatMask8 ok_neg  = (t_scaled < vzero) & (t_scaled >= tmax_det);
    cand_mask &= v8_movemask((det_pos & ok_pos) | (~det_pos & ok_neg));
    if (!cand_mask) return 0u;

    Float8 max_zt = v8_max(v8_abs(p0tz), v8_max(v8_abs(p1tz), v8_abs(p2tz)));
    Float8 max_e  = v8_max(v8_abs(e0),   v8_max(v8_abs(e1),   v8_abs(e2)));
    Float8 vox = v8_splat(rp->ox), vsx = v8_splat(rp->sx);
    Float8 p0x = (blk->p0[rp->kx] - vox) + vsx * p0z_raw;
    Float8 p1x = (blk->p1[rp->kx] - vox) + vsx * p1z_raw;
    Float8 p2x = (blk->p2[rp->kx] - vox) + vsx * p2z_raw;
    Float8 max_xt = v8_max(v8_abs(p0x), v8_max(v8_abs(p1x), v8_abs(p2x)));

    Float8 voy = v8_splat(rp->oy), vsy = v8_splat(rp->sy);
    Float8 p0y = (blk->p0[rp->ky] - voy) + vsy * p0z_raw;
    Float8 p1y = (blk->p1[rp->ky] - voy) + vsy * p1z_raw;
    Float8 p2y = (blk->p2[rp->ky] - voy) + vsy * p2z_raw;
    Float8 max_yt = v8_max(v8_abs(p0y), v8_max(v8_abs(p1y), v8_abs(p2y)));

    Float8 vg2 = v8_splat(pbrt_gamma(2));
    Float8 vg3 = v8_splat(pbrt_gamma(3));
    Float8 vg5 = v8_splat(pbrt_gamma(5));
    Float8 delta_z = vg3 * max_zt;
    Float8 delta_x = vg5 * (max_xt + max_zt);
    Float8 delta_y = vg5 * (max_yt + max_zt);
    Float8 delta_e = v8_splat(PBRT_F(2.0)) * ((vg2 * max_xt * max_yt + delta_y * max_xt) + delta_x * max_yt);
    Float8 inv_det = v8_splat(PBRT_F(1.0)) / det;
    Float8 t = t_scaled * inv_det;
    Float8 delta_t = v8_splat(PBRT_F(3.0)) * ((vg3 * max_e * max_zt + delta_e * max_zt) + delta_z * max_e) * v8_abs(inv_det);
    if (out_inv_det) *out_inv_det = inv_det;
    if (out_t) *out_t = t;
    Float8 min_z = v8_min(p0tz, v8_min(p1tz, p2tz));
    return cand_mask & v8_movemask((t > delta_t) | ((t > vzero) & (min_z > delta_z)));
}

PBRT_NOINLINE static bool tri8_any_tail(
    const PbrtTri8 *blk, u32 cand_mask,
    Float8 e0, Float8 e1, Float8 e2,
    const BVHRayTriCtx *rctx, Float t_max) {
    const Float8 vzero = v8_splat(PBRT_F(0.0));
    u32 fb_mask = v8_movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (PBRT_UNLIKELY(fb_mask != 0u)) {
        cand_mask &= ~fb_mask;
        if (tri8_any_fallback(blk, fb_mask, &rctx->ray, t_max)) return true;
        if (!cand_mask) return false;
    }
    return tri8_any_dt_mask(blk, cand_mask, e0, e1, e2, &rctx->rp, t_max, nullptr, nullptr) != 0u;
}

/* AlphaTri8 helper */
PBRT_INLINE bool pass_alpha_tri_lane(const PbrtAlphaTri8Meta *am, i32 lane,
                                     Float b0, Float b1, Float b2, Float t,
                                     Ray ray, PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u) {
    i32 tid = am->alpha_tex_id[lane];
    if (tid < 0 || !alpha_fn) return true;
    Vec2f uv = vec2(b0 * am->uv0[lane].x + b1 * am->uv1[lane].x + b2 * am->uv2[lane].x,
                    b0 * am->uv0[lane].y + b1 * am->uv1[lane].y + b2 * am->uv2[lane].y);
    return pbrt_alpha_test(alpha_fn, alpha_ctx, tid, uv, am->face_index[lane], ray, t, alpha_u);
}

PBRT_NOINLINE static void alpha_tri8_closest_tail(
    const PbrtTri8 *blk, const PbrtAlphaTri8Meta *am, u32 cand_mask,
    Float8 e0, Float8 e1, Float8 e2,
    const BVHRayTriCtx *rctx,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
    Float *cur_tmax, BVHCompactHit *hit, u32 blk_idx) {
    const RayTriPrecomp *rp = &rctx->rp;
    const Float8 vzero = v8_splat(PBRT_F(0.0));

    u32 fb_mask = v8_movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (PBRT_UNLIKELY(fb_mask != 0u)) {
        cand_mask &= ~fb_mask;
        while (fb_mask) {
            i32 lane = __builtin_ctz(fb_mask);
            fb_mask &= fb_mask - 1u;
            Vec3f p0 = vec3(blk->p0[0][lane], blk->p0[1][lane], blk->p0[2][lane]);
            Vec3f p1 = vec3(blk->p1[0][lane], blk->p1[1][lane], blk->p1[2][lane]);
            Vec3f p2 = vec3(blk->p2[0][lane], blk->p2[1][lane], blk->p2[2][lane]);
            PbrtTriHit th;
            if (pbrt_intersect_triangle_raw(rctx->ray, *cur_tmax, p0, p1, p2, &th)) {
                if (pass_alpha_tri_lane(am, lane, th.b0, th.b1, th.b2, th.t,
                                        rctx->ray, alpha_fn, alpha_ctx, alpha_u)) {
                    *cur_tmax     = th.t;
                    hit->kind     = BVH_HIT_ALPHA;
                    hit->u.tri.th    = th;
                    hit->u.tri.block = blk_idx;
                    hit->u.tri.lane  = (u32)lane;
                }
            }
        }
        if (!cand_mask) return;
    }

    Float8 det = (e0 + e1) + e2;
    Float8 voz = v8_splat(rp->oz), vsz = v8_splat(rp->sz);
    Float8 p0tz = (blk->p0[rp->kz] - voz) * vsz;
    Float8 p1tz = (blk->p1[rp->kz] - voz) * vsz;
    Float8 p2tz = (blk->p2[rp->kz] - voz) * vsz;
    Float8 t_scaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

    cand_mask = tri8_closest_candidates(cand_mask, det, t_scaled, *cur_tmax);
    if (!cand_mask) return;

    while (cand_mask) {
        i32 lane = __builtin_ctz(cand_mask);
        cand_mask &= cand_mask - 1u;
        Float d_l = det[lane];
        Float ts_l = t_scaled[lane];
        if (d_l < PBRT_F(0.0)) {
            if (ts_l >= PBRT_F(0.0) || ts_l < (*cur_tmax) * d_l) continue;
        } else {
            if (ts_l <= PBRT_F(0.0) || ts_l > (*cur_tmax) * d_l) continue;
        }
        Float inv_det = PBRT_F(1.0) / d_l;
        Float e0_l = e0[lane], e1_l = e1[lane], e2_l = e2[lane];
        Float t = ts_l * inv_det;
        if (!tri8_lane_check_dt(blk, rp, lane, e0_l, e1_l, e2_l, inv_det, t)) continue;

        Float b0 = e0_l * inv_det, b1 = e1_l * inv_det, b2 = e2_l * inv_det;
        if (!pass_alpha_tri_lane(am, lane, b0, b1, b2, t, rctx->ray, alpha_fn, alpha_ctx, alpha_u))
            continue;

        *cur_tmax     = t;
        hit->kind     = BVH_HIT_ALPHA;
        hit->u.tri.th    = (PbrtTriHit){ b0, b1, b2, t };
        hit->u.tri.block = blk_idx;
        hit->u.tri.lane  = (u32)lane;
    }
}

PBRT_NOINLINE static bool alpha_tri8_any_tail(
    const PbrtTri8 *blk, const PbrtAlphaTri8Meta *am, u32 cand_mask,
    Float8 e0, Float8 e1, Float8 e2,
    const BVHRayTriCtx *rctx,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u, Float t_max) {
    const Float8 vzero = v8_splat(PBRT_F(0.0));
    u32 fb_mask = v8_movemask((e0 == vzero) | (e1 == vzero) | (e2 == vzero)) & cand_mask;
    if (PBRT_UNLIKELY(fb_mask != 0u)) {
        cand_mask &= ~fb_mask;
        while (fb_mask) {
            i32 lane = __builtin_ctz(fb_mask);
            fb_mask &= fb_mask - 1u;
            Vec3f p0 = vec3(blk->p0[0][lane], blk->p0[1][lane], blk->p0[2][lane]);
            Vec3f p1 = vec3(blk->p1[0][lane], blk->p1[1][lane], blk->p1[2][lane]);
            Vec3f p2 = vec3(blk->p2[0][lane], blk->p2[1][lane], blk->p2[2][lane]);
            PbrtTriHit th;
            if (pbrt_intersect_triangle_raw(rctx->ray, t_max, p0, p1, p2, &th)) {
                if (pass_alpha_tri_lane(am, lane, th.b0, th.b1, th.b2, th.t,
                                        rctx->ray, alpha_fn, alpha_ctx, alpha_u))
                    return true;
            }
        }
        if (!cand_mask) return false;
    }

    Float8 inv_det, t;
    cand_mask = tri8_any_dt_mask(blk, cand_mask, e0, e1, e2, &rctx->rp, t_max, &inv_det, &t);
    if (!cand_mask) return false;

    Float8 b0v = e0 * inv_det, b1v = e1 * inv_det, b2v = e2 * inv_det;
    while (cand_mask) {
        i32 lane = __builtin_ctz(cand_mask);
        cand_mask &= cand_mask - 1u;
        if (pass_alpha_tri_lane(am, lane, b0v[lane], b1v[lane], b2v[lane], t[lane],
                                rctx->ray, alpha_fn, alpha_ctx, alpha_u))
            return true;
    }
    return false;
}

/* ============================================================================
 * 6. CWBVH8 8-Box SIMD Slab Test, Instance & Generic Primitive Helpers
 * ============================================================================ */

/* For a nonzero subnormal direction, 1/d can overflow even when the
 * distance to the face is finite. A parallel ray is handled separately. */
PBRT_INLINE Float slab_distance(Float offset, Float d, Float inv) {
    return cf_isinf(inv) ? offset / d : offset * inv;
}

#ifdef PBRT_FLOAT_AS_DOUBLE
PBRT_NOINLINE PBRT_COLD static u32 eval_cwbvh8_node_slow(
    const PbrtCWBVH8Node *node, Ray ray, Float cur_tmax, Float8 *out_tmin) {
    Float pad = 1.0 + 4.0 * pbrt_gamma(3);
    u32 hit_mask = 0u;
    Float8 tmins = v8_splat(PBRT_INF);
    Float ro[3] = { ray.o.x, ray.o.y, ray.o.z };
    Float rd[3] = { ray.d.x, ray.d.y, ray.d.z };

    for (i32 lane = 0; lane < 8; ++lane) {
        if (!(node->valid_mask & (1u << lane))) continue;
        Float bmn[3] = { node->bmin_x[lane], node->bmin_y[lane], node->bmin_z[lane] };
        Float bmx[3] = { node->bmax_x[lane], node->bmax_y[lane], node->bmax_z[lane] };
        Float t0 = 0.0, t1 = cur_tmax;
        bool ok = true;
        for (i32 a = 0; a < 3; ++a) {
            if (rd[a] == 0.0) {
                if (ro[a] < bmn[a] || ro[a] > bmx[a]) { ok = false; break; }
            } else {
                Float inv = 1.0 / rd[a];
                Float tn = slab_distance(bmn[a] - ro[a], rd[a], inv);
                Float tf = slab_distance(bmx[a] - ro[a], rd[a], inv);
                if (tn > tf) { Float tmp = tn; tn = tf; tf = tmp; }
                tf *= pad;
                if (tn > t0) t0 = tn;
                if (tf < t1) t1 = tf;
                if (t0 > t1) { ok = false; break; }
            }
        }
        if (ok) {
            tmins[lane] = t0;
            hit_mask |= (1u << lane);
        }
    }
    if (out_tmin) *out_tmin = tmins;
    return hit_mask;
}

PBRT_INLINE u32 eval_cwbvh8_node_fast(
    const PbrtCWBVH8Node *node, Float4 ray_o4, Float4 inv_d4,
    usize off_nx, usize off_fx, usize off_ny, usize off_fy, usize off_nz, usize off_fz,
    Float cur_tmax, Float8 *out_tmin) {
    const u8 *nb = (const u8 *)node;
    Float8 t0x = (v8_load_b(nb + off_nx) - v8_splat(ray_o4[0])) * v8_splat(inv_d4[0]);
    Float8 t1x = (v8_load_b(nb + off_fx) - v8_splat(ray_o4[0])) * v8_splat(inv_d4[0]);
    Float8 t_min = v8_max(t0x, v8_splat(0.0));
    Float8 t_max = t1x;

    Float8 t0y = (v8_load_b(nb + off_ny) - v8_splat(ray_o4[1])) * v8_splat(inv_d4[1]);
    Float8 t1y = (v8_load_b(nb + off_fy) - v8_splat(ray_o4[1])) * v8_splat(inv_d4[1]);
    t_min = v8_max(t0y, t_min);
    t_max = v8_min(t1y, t_max);

    Float8 t0z = (v8_load_b(nb + off_nz) - v8_splat(ray_o4[2])) * v8_splat(inv_d4[2]);
    Float8 t1z = (v8_load_b(nb + off_fz) - v8_splat(ray_o4[2])) * v8_splat(inv_d4[2]);
    t_min = v8_max(t0z, t_min);
    t_max = v8_min(t1z, t_max);

    t_max = v8_min(v8_splat(cur_tmax), t_max * v8_splat(1.0 + 4.0 * pbrt_gamma(3)));
    if (out_tmin) *out_tmin = t_min;
    return v8_movemask(t_min <= t_max) & (u32)node->valid_mask;
}
#else
PBRT_NOINLINE PBRT_COLD static u32 eval_cwbvh8_node_slow(
    const PbrtCWBVH8Node *node, Ray ray, f32 cur_tmax, f32x8 *out_tmin) {
    f32 sx = decode_cwbvh_scale(node->e[0]);
    f32 sy = decode_cwbvh_scale(node->e[1]);
    f32 sz = decode_cwbvh_scale(node->e[2]);

    f32x8 bx0 = v8_fma(v8_load_q8(node->qmin_x), v8_splat(sx), v8_splat(node->p[0]));
    f32x8 bx1 = v8_fma(v8_load_q8(node->qmax_x), v8_splat(sx), v8_splat(node->p[0]));
    f32x8 by0 = v8_fma(v8_load_q8(node->qmin_y), v8_splat(sy), v8_splat(node->p[1]));
    f32x8 by1 = v8_fma(v8_load_q8(node->qmax_y), v8_splat(sy), v8_splat(node->p[1]));
    f32x8 bz0 = v8_fma(v8_load_q8(node->qmin_z), v8_splat(sz), v8_splat(node->p[2]));
    f32x8 bz1 = v8_fma(v8_load_q8(node->qmax_z), v8_splat(sz), v8_splat(node->p[2]));

    f32 pad = 1.0f + 4.0f * pbrt_gamma(3);
    u32 hit_mask = 0u;
    f32x8 tmins = v8_splat(PBRT_INF);

    for (i32 lane = 0; lane < 8; ++lane) {
        if (!(node->valid_mask & (1u << lane))) continue;
        f32 bmn[3] = { bx0[lane], by0[lane], bz0[lane] };
        f32 bmx[3] = { bx1[lane], by1[lane], bz1[lane] };
        f32 ro[3]  = { ray.o.x, ray.o.y, ray.o.z };
        f32 rd[3]  = { ray.d.x, ray.d.y, ray.d.z };

        f32 t0 = 0.0f, t1 = cur_tmax;
        bool ok = true;
        for (i32 a = 0; a < 3; ++a) {
            if (rd[a] == 0.0f) {
                if (ro[a] < bmn[a] || ro[a] > bmx[a]) { ok = false; break; }
            } else {
                f32 inv = 1.0f / rd[a];
                f32 tn = slab_distance(bmn[a] - ro[a], rd[a], inv);
                f32 tf = slab_distance(bmx[a] - ro[a], rd[a], inv);
                if (tn > tf) { f32 tmp = tn; tn = tf; tf = tmp; }
                tf *= pad;
                if (tn > t0) t0 = tn;
                if (tf < t1) t1 = tf;
                if (t0 > t1) { ok = false; break; }
            }
        }
        if (ok) {
            tmins[lane] = t0;
            hit_mask |= (1u << lane);
        }
    }
    if (out_tmin) *out_tmin = tmins;
    return hit_mask;
}

PBRT_INLINE u32 eval_cwbvh8_node_fast(
    const PbrtCWBVH8Node *node, f32x4 ray_o4, f32x4 inv_d4,
    usize off_nx, usize off_fx, usize off_ny, usize off_fy, usize off_nz, usize off_fz,
    f32 cur_tmax, f32x8 *out_tmin) {

    const u8 *nb = (const u8 *)node;
    /* SIMD decode of origin p[0..2] and biased exponents e[0..2] in XMM (zero GPR->XMM crossings).
     * Reconstruct child bounds first before subtracting ray origin to avoid cancellation false misses. */
    f32x4 p4;
    __builtin_memcpy(&p4, node->p, 16);

    u8x4 eb;
    __builtin_memcpy(&eb, node->e, 4);
    u32x4 eu = __builtin_convertvector(eb, u32x4) << 23u;
    f32x4 scale4;
    __builtin_memcpy(&scale4, &eu, 16);

    f32x8 px = v8_splat(p4[0]), sx = v8_splat(scale4[0]);
    f32x8 ro_x = v8_splat(ray_o4[0]), inv_x = v8_splat(inv_d4[0]);
    f32x8 t0x = (v8_fma(v8_load_q8(nb + off_nx), sx, px) - ro_x) * inv_x;
    f32x8 t1x = (v8_fma(v8_load_q8(nb + off_fx), sx, px) - ro_x) * inv_x;
    f32x8 t_min = v8_max(t0x, v8_splat(0.0f));
    f32x8 t_max = t1x;

    f32x8 py = v8_splat(p4[1]), sy = v8_splat(scale4[1]);
    f32x8 ro_y = v8_splat(ray_o4[1]), inv_y = v8_splat(inv_d4[1]);
    f32x8 t0y = (v8_fma(v8_load_q8(nb + off_ny), sy, py) - ro_y) * inv_y;
    f32x8 t1y = (v8_fma(v8_load_q8(nb + off_fy), sy, py) - ro_y) * inv_y;
    t_min = v8_max(t0y, t_min);
    t_max = v8_min(t1y, t_max);

    f32x8 pz = v8_splat(p4[2]), sz = v8_splat(scale4[2]);
    f32x8 ro_z = v8_splat(ray_o4[2]), inv_z = v8_splat(inv_d4[2]);
    f32x8 t0z = (v8_fma(v8_load_q8(nb + off_nz), sz, pz) - ro_z) * inv_z;
    f32x8 t1z = (v8_fma(v8_load_q8(nb + off_fz), sz, pz) - ro_z) * inv_z;
    t_min = v8_max(t0z, t_min);
    t_max = v8_min(t1z, t_max);

    t_max = v8_min(v8_splat(cur_tmax), t_max * v8_splat(1.0f + 4.0f * pbrt_gamma(3)));
    if (out_tmin) *out_tmin = t_min;
    return v8_movemask(t_min <= t_max) & (u32)node->valid_mask;
}
#endif

// Child intersections test the transformed limit before rounding t.
// The parent only restores the offset, even if t rounded above the limit.
PBRT_INLINE Ray transform_hot_instance_ray(const PbrtBVH *bvh, const PbrtHotInstance *inst, Ray r,
                                           Float cur_tmax, Float *out_tmax_obj, Float *out_dt,
                                           Transform *out_xf) {
    // Keep the hit interval even when the inverse ray transform is exact.
    Transform xf_local;
    const Transform *xf = (inst->flags & 2u)
        ? (xf_local = pbrt_anim_xf_interpolate(&bvh->anim_xforms[inst->anim_idx], r.time), &xf_local)
        : &inst->render_from_obj;
    if (out_xf) *out_xf = *xf;
    *out_tmax_obj = cur_tmax;
    return mat4_apply_geometry_ray(&xf->m_inv, r, out_tmax_obj, out_dt);
}

PBRT_INLINE void apply_group_meta(SurfaceInteraction *si, const PbrtShapeGroup *g, u32 local_prim) {
    si->material_id    = g->material_id;
    si->area_light_id  = g->area_light_id;
    si->medium_inside  = g->medium_inside;
    si->medium_outside = g->medium_outside;
    si->shape_id       = g->shape_id;
    si->prim_id        = local_prim;
}

static bool intersect_generic_prim(const PbrtBVH *bvh, PbrtPrimRef ref, Ray ray, Float *cur_tmax,
                                   PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
                                   bool any_hit, SurfaceInteraction *out_si) {
    const PbrtShapeGroup *g = &bvh->groups[ref.group_id];
    Float th = PBRT_F(0.0);

    switch (g->shape_kind) {
    case PBRT_SHAPE_SPHERE:
        if ((g->flags & 1u) && g->alpha_tex_id < 0) {
            if (!pbrt_sphere_intersect_interface(&bvh->spheres[g->shape_id], ray, *cur_tmax,
                                                 out_si, &th))
                return false;
        } else {
            if (!pbrt_sphere_intersect(&bvh->spheres[g->shape_id], ray, *cur_tmax,
                                       alpha_fn, alpha_ctx, g->alpha_tex_id, alpha_u, out_si, &th))
                return false;
        }
        break;
    case PBRT_SHAPE_CYLINDER:
        if (!pbrt_cylinder_intersect(&bvh->cylinders[g->shape_id], ray, *cur_tmax,
                                     alpha_fn, alpha_ctx, g->alpha_tex_id, alpha_u, out_si, &th))
            return false;
        break;
    case PBRT_SHAPE_DISK:
        if (!pbrt_disk_intersect(&bvh->disks[g->shape_id], ray, *cur_tmax,
                                 alpha_fn, alpha_ctx, g->alpha_tex_id, alpha_u, out_si, &th))
            return false;
        break;
    case PBRT_SHAPE_TRIANGLE: {
        const PbrtTriangleMesh *mesh = bvh->trimeshes[g->shape_id];
        const i32 *v = &mesh->indices[3u * ref.prim_id];
        PbrtTriHit hit;
        if (!pbrt_intersect_triangle_raw(ray, *cur_tmax, mesh->p[v[0]], mesh->p[v[1]], mesh->p[v[2]], &hit))
            return false;
        if (g->alpha_tex_id >= 0 && alpha_fn) {
            Vec2f uv = mesh->uv
                ? vec2(hit.b0 * mesh->uv[v[0]].x + hit.b1 * mesh->uv[v[1]].x + hit.b2 * mesh->uv[v[2]].x,
                       hit.b0 * mesh->uv[v[0]].y + hit.b1 * mesh->uv[v[1]].y + hit.b2 * mesh->uv[v[2]].y)
                : vec2(hit.b1 + hit.b2, hit.b2);
            i32 fi = mesh->face_indices ? mesh->face_indices[ref.prim_id] : 0;
            if (!pbrt_alpha_test(alpha_fn, alpha_ctx, g->alpha_tex_id, uv, fi, ray, hit.t, alpha_u))
                return false;
        }
        th = hit.t;
        if (out_si)
            pbrt_triangle_interaction_from_hit(mesh, (i32)ref.prim_id, hit, ray.time, v3_neg(ray.d), out_si);
        break;
    }
    case PBRT_SHAPE_BLP: {
        const PbrtBilinearPatchMesh *mesh = bvh->blpmeshes[g->shape_id];
        const i32 *v = &mesh->indices[4u * ref.prim_id];
        if (g->alpha_tex_id < 0 || !alpha_fn) {
            if (any_hit) return pbrt_blp_intersect_p(mesh, (i32)ref.prim_id, ray, *cur_tmax);
            if (!pbrt_blp_intersect(mesh, (i32)ref.prim_id, ray, *cur_tmax, out_si, &th))
                return false;
            break;
        }
        PbrtBLPHit hits[2];
        i32 nh = pbrt_intersect_blp_raw_all(ray, *cur_tmax, mesh->p[v[0]], mesh->p[v[1]],
                                            mesh->p[v[2]], mesh->p[v[3]], hits);
        bool ok = false;
        for (i32 k = 0; k < nh; ++k) {
            Vec2f st = hits[k].uv;
            if (mesh->uv)
                st = v2_lerp(st.x, v2_lerp(st.y, mesh->uv[v[0]], mesh->uv[v[2]]),
                             v2_lerp(st.y, mesh->uv[v[1]], mesh->uv[v[3]]));
            i32 fi = mesh->face_indices ? mesh->face_indices[ref.prim_id] : 0;
            if (!pbrt_alpha_test(alpha_fn, alpha_ctx, g->alpha_tex_id, st, fi, ray, hits[k].t, alpha_u))
                continue;
            th = hits[k].t;
            if (out_si)
                pbrt_blp_interaction_from_hit(mesh, (i32)ref.prim_id, hits[k].uv, ray.time, v3_neg(ray.d), out_si);
            ok = true;
            break;
        }
        if (!ok) return false;
        break;
    }
    case PBRT_SHAPE_CURVE: {
        u32 hc_idx = ref.prim_id;
        const PbrtHotCurve *hc = &bvh->hot_curves[hc_idx];
        const PbrtCurveRibbonData *rib =
            (pbrt_hot_curve_type(hc) == PBRT_CURVE_RIBBON && bvh->curve_ribbons && bvh->hot_curve_ribbon_idx)
                ? &bvh->curve_ribbons[bvh->hot_curve_ribbon_idx[hc_idx]] : nullptr;
        const Transform *xf = &bvh->curve_xforms[g->shape_id];
        PbrtCurveHit ch;
        if (!pbrt_hot_curve_intersect_raw(hc, rib, g->alpha_tex_id, xf,
                                          *cur_tmax, alpha_fn, alpha_ctx, ray, alpha_u,
                                          out_si ? &ch : nullptr))
            return false;
        th = out_si ? ch.t : *cur_tmax;
        if (out_si)
            pbrt_hot_curve_fill_si(hc, &ch, xf, ray, out_si);
        break;
    }
    case PBRT_SHAPE_INSTANCE: {
        const PbrtHotInstance *inst = &bvh->hot_instances[ref.prim_id];
        Float tmax_obj = PBRT_F(0.0), dt = PBRT_F(0.0);
        Transform inst_xf;
        Ray obj_ray = transform_hot_instance_ray(bvh, inst, ray, *cur_tmax, &tmax_obj, &dt, &inst_xf);
        if (!(tmax_obj > PBRT_F(0.0))) return false;
        if (!out_si) {
            return pbrt_bvh_intersect_p(inst->blas, obj_ray, tmax_obj, alpha_fn, alpha_ctx, alpha_u);
        }
        SurfaceInteraction inst_si;
        Float t_obj = PBRT_F(0.0);
        if (!pbrt_bvh_intersect(inst->blas, obj_ray, tmax_obj, alpha_fn, alpha_ctx, alpha_u,
                                &inst_si, &t_obj))
            return false;
        *cur_tmax = pbrt_restore_ray_parameter(t_obj, dt);
        *out_si = xf_surface_interaction(&inst_xf, &inst_si);
        pbrt_round_hit_bounds(&out_si->p, &out_si->p_err);
        if (inst->material_override >= 0)   out_si->material_id   = inst->material_override;
        if (inst->area_light_override >= 0) out_si->area_light_id = inst->area_light_override;
        if (inst->has_medium_override) {
            out_si->medium_inside  = inst->medium_inside;
            out_si->medium_outside = inst->medium_outside;
        }
        return true;
    }
    default:
        return false;
    }

    *cur_tmax = th;
    if (out_si)
        apply_group_meta(out_si, g, ref.prim_id);
    return true;
}

static bool intersect_hot_blp_one(const PbrtBVH *bvh, const PbrtHotBLP *q, Ray ray,
                                  Float *cur_tmax, PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                  Float alpha_u, PbrtBLPHit *out_hit) {
    if (q->alpha_tex_id < 0 || !alpha_fn) {
        if (!pbrt_intersect_blp_raw(ray, *cur_tmax, q->p00, q->p10, q->p01, q->p11, out_hit))
            return false;
        if (out_hit) *cur_tmax = out_hit->t;
        return true;
    }
    PbrtBLPHit hits[2];
    i32 nh = pbrt_intersect_blp_raw_all(ray, *cur_tmax, q->p00, q->p10, q->p01, q->p11, hits);
    for (i32 k = 0; k < nh; ++k) {
        const PbrtShapeGroup *g = &bvh->groups[q->group_id];
        const PbrtBilinearPatchMesh *mesh = bvh->blpmeshes[g->shape_id];
        Vec2f st = hits[k].uv;
        if (mesh->uv) {
            const i32 *v = &mesh->indices[4u * q->local_patch];
            st = v2_lerp(st.x, v2_lerp(st.y, mesh->uv[v[0]], mesh->uv[v[2]]),
                         v2_lerp(st.y, mesh->uv[v[1]], mesh->uv[v[3]]));
        }
        if (!pbrt_alpha_test(alpha_fn, alpha_ctx, q->alpha_tex_id, st, q->face_index,
                             ray, hits[k].t, alpha_u))
            continue;
        *cur_tmax = hits[k].t;
        if (out_hit) *out_hit = hits[k];
        return true;
    }
    return false;
}

/* ============================================================================
 * 7. Public Ray Queries: Closest Hit, Any-Hit Shadow & BSSRDF Probe
 * ============================================================================ */

typedef struct BVHStackItem {
    u32 idx;
    u8  kind;
    u8  meta;
    Float t_min;
} BVHStackItem;

typedef struct BVHStackItemP {
    u32 idx;
    u8  kind;
    u8  meta;
} BVHStackItemP;

PBRT_INLINE void prefetch_bvh_child(const PbrtBVH *bvh, u32 idx, u8 kind) {
    if (kind == PBRT_LEAF_INTERIOR) {
        __builtin_prefetch(&bvh->nodes[idx], 0, 3);
    } else if (kind == PBRT_LEAF_TRI8) {
        __builtin_prefetch(&bvh->tri8_verts[idx], 0, 1);
        __builtin_prefetch((const u8 *)&bvh->tri8_verts[idx] + 64, 0, 1);
    } else if (kind == PBRT_LEAF_CURVE) {
        __builtin_prefetch(&bvh->hot_curves[idx], 0, 1);
    }
}

PBRT_NOINLINE PBRT_COLD static void bvh_stack_grow(
    BVHStackItem **stk_p, i32 *cap_p, i32 sp, const BVHStackItem *inline_buf) {
    i32 ncap;
    if (ckd_mul(&ncap, *cap_p, 2)) bvh_fatal("BVH stack capacity overflow\n");
    BVHStackItem *nb = (BVHStackItem *)bvh_alloc(ncap, sizeof(BVHStackItem), 16);
    memcpy(nb, *stk_p, (usize)sp * sizeof(BVHStackItem));
    if (*stk_p != inline_buf) sys_free(*stk_p);
    *stk_p = nb;
    *cap_p = ncap;
}

PBRT_NOINLINE PBRT_COLD static void bvh_stack_p_grow(
    BVHStackItemP **stk_p, i32 *cap_p, i32 sp, const BVHStackItemP *inline_buf) {
    i32 ncap;
    if (ckd_mul(&ncap, *cap_p, 2)) bvh_fatal("BVH stack capacity overflow\n");
    BVHStackItemP *nb = (BVHStackItemP *)bvh_alloc(ncap, sizeof(BVHStackItemP), 16);
    memcpy(nb, *stk_p, (usize)sp * sizeof(BVHStackItemP));
    if (*stk_p != inline_buf) sys_free(*stk_p);
    *stk_p = nb;
    *cap_p = ncap;
}

PBRT_NOINLINE static void bvh_leaf_curve_closest(
    const PbrtBVH *bvh, u32 cur_idx, u8 cur_kind, u8 cur_meta,
    const Ray *ray,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
    Float *cur_tmax, BVHCompactHit *hit) {
    u32 first = cur_idx, count = (u32)cur_meta;
    if (PBRT_UNLIKELY(cur_kind == PBRT_LEAF_CURVE_MULTI)) {
        first = bvh->multi_leaves[cur_idx].first;
        count = bvh->multi_leaves[cur_idx].count;
    }
    const bool has_ribbons = (bvh->curve_ribbons != nullptr && bvh->hot_curve_ribbon_idx != nullptr);
    for (u32 i = 0; i < count; ++i) {
        u32 hc_idx = first + i;
        const PbrtHotCurve *hc = &bvh->hot_curves[hc_idx];
        const PbrtCurveRibbonData *rib = nullptr;
        if (PBRT_UNLIKELY(has_ribbons && pbrt_hot_curve_type(hc) == PBRT_CURVE_RIBBON))
            rib = &bvh->curve_ribbons[bvh->hot_curve_ribbon_idx[hc_idx]];
        i32 alpha_tex_id = PBRT_UNLIKELY(pbrt_hot_curve_has_alpha(hc))
                         ? bvh->groups[pbrt_hot_curve_group(hc)].alpha_tex_id : -1;
        PbrtCurveHit ch;
        const Transform *xf = &bvh->curve_xforms[bvh->groups[pbrt_hot_curve_group(hc)].shape_id];
        if (pbrt_hot_curve_intersect_raw(hc, rib, alpha_tex_id, xf, *cur_tmax, alpha_fn, alpha_ctx,
                                         *ray, alpha_u, &ch)) {
            *cur_tmax       = ch.t;
            hit->kind       = BVH_HIT_CURVE;
            hit->u.curve.ch = ch;
            hit->u.curve.idx = hc_idx;
        }
    }
}

PBRT_INLINE bool binary_leaf_hit(Bounds3f box, Ray ray, Float t_max, bool initial);

static Bounds3f blp_leaf_bounds(const PbrtHotBLP *patches, u32 count) {
    Bounds3f box = bounds3f_empty();
    for (u32 i = 0; i < count; ++i) {
        const PbrtHotBLP *q = &patches[i];
        box = bounds3f_union(box, bounds3f_make(q->p00, q->p01));
        box = bounds3f_union(box, bounds3f_make(q->p10, q->p11));
    }
    return box;
}

PBRT_NOINLINE static void bvh_leaf_ext_closest(
    const PbrtBVH *bvh, u32 cur_idx, u8 cur_kind, u8 cur_meta,
    const Ray *ray, PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
    Float *cur_tmax, BVHCompactHit *hit, SurfaceInteraction *out_si) {
    switch (cur_kind) {
    case PBRT_LEAF_BLP:
    case PBRT_LEAF_BLP_MULTI: {
        u32 first = cur_idx, count = (u32)cur_meta;
        if (cur_kind == PBRT_LEAF_BLP_MULTI) {
            first = bvh->multi_leaves[cur_idx].first;
            count = bvh->multi_leaves[cur_idx].count;
        }
        // A coplanar patch can round its distance below the current hit.
        // Test the exact binary leaf once, before visiting any of its patches.
        if (hit->kind != BVH_HIT_NONE) {
            Bounds3f box = cur_kind == PBRT_LEAF_BLP_MULTI ? bvh->multi_leaves[cur_idx].bounds
                                                          : blp_leaf_bounds(bvh->hot_blps + first, count);
            if (!binary_leaf_hit(box, *ray, *cur_tmax, false)) return;
        }
        for (u32 i = 0; i < count; ++i) {
            PbrtBLPHit bh;
            if (intersect_hot_blp_one(bvh, &bvh->hot_blps[first + i], *ray, cur_tmax,
                                      alpha_fn, alpha_ctx, alpha_u, &bh)) {
                hit->kind      = BVH_HIT_BLP;
                hit->u.blp.bh  = bh;
                hit->u.blp.idx = first + i;
            }
        }
        break;
    }
    case PBRT_LEAF_INSTANCE:
    case PBRT_LEAF_INSTANCE_MULTI: {
        u32 first = cur_idx, count = (u32)cur_meta;
        if (cur_kind == PBRT_LEAF_INSTANCE_MULTI) {
            first = bvh->multi_leaves[cur_idx].first;
            count = bvh->multi_leaves[cur_idx].count;
        }
        /* A quantized box can admit a coplanar instance whose local hit
         * rounds below the current distance. Check the original leaf once
         * in render space, keeping the first hit and same-leaf ties intact. */
        if (hit->kind != BVH_HIT_NONE) {
            Bounds3f box = cur_kind == PBRT_LEAF_INSTANCE_MULTI ? bvh->multi_leaves[cur_idx].bounds
                                                               : bvh->hot_instances[first].leaf_bounds;
            if (!binary_leaf_hit(box, *ray, *cur_tmax, false)) return;
        }
        for (u32 i = 0; i < count; ++i) {
            const PbrtHotInstance *inst = &bvh->hot_instances[first + i];
            Float tmax_obj = PBRT_F(0.0), dt = PBRT_F(0.0);
            Transform inst_xf;
            Ray obj_ray = transform_hot_instance_ray(bvh, inst, *ray, *cur_tmax, &tmax_obj, &dt, &inst_xf);
            if (!(tmax_obj > PBRT_F(0.0))) continue;
            SurfaceInteraction inst_si;
            Float t_obj = PBRT_F(0.0);
            if (pbrt_bvh_intersect(inst->blas, obj_ray, tmax_obj,
                                   alpha_fn, alpha_ctx, alpha_u,
                                   out_si ? &inst_si : nullptr, &t_obj)) {
                *cur_tmax = pbrt_restore_ray_parameter(t_obj, dt);
                hit->kind = BVH_HIT_MATERIALIZED;
                if (out_si) {
                    *out_si = xf_surface_interaction(&inst_xf, &inst_si);
                    pbrt_round_hit_bounds(&out_si->p, &out_si->p_err);
                    if (inst->material_override >= 0)   out_si->material_id   = inst->material_override;
                    if (inst->area_light_override >= 0) out_si->area_light_id = inst->area_light_override;
                    if (inst->has_medium_override) {
                        out_si->medium_inside  = inst->medium_inside;
                        out_si->medium_outside = inst->medium_outside;
                    }
                }
            }
        }
        break;
    }
    case PBRT_LEAF_GENERIC: {
        const PbrtMultiLeaf *ml = &bvh->multi_leaves[cur_idx];
        for (u32 i = 0; i < ml->count; ++i) {
            SurfaceInteraction gen_si;
            if (intersect_generic_prim(bvh, bvh->generic_refs[ml->first + i], *ray,
                                       cur_tmax, alpha_fn, alpha_ctx, alpha_u, false,
                                       out_si ? &gen_si : nullptr)) {
                hit->kind = BVH_HIT_MATERIALIZED;
                if (out_si) *out_si = gen_si;
            }
        }
        break;
    }
    default:
        break;
    }
}

/* Both opaque and alpha winners identify the exact FP32 triangle used by
 * traversal. Only the three positions can be absent; UVs, normals and face
 * indices still come from the original indexed mesh. */
PBRT_INLINE void finish_triangle(const PbrtBVH *bvh, const BVHCompactHit *hit,
                                 const Ray *ray, SurfaceInteraction *out_si,
                                 const PbrtTri8 *blk, u32 gid, u32 tid) {
    const PbrtShapeGroup *g = &bvh->groups[gid];
    const PbrtTriangleMesh *mesh = bvh->trimeshes[g->shape_id];
    if (mesh->p) {
        pbrt_triangle_interaction_from_hit(mesh, (i32)tid, hit->u.tri.th,
                                           ray->time, v3_neg(ray->d), out_si);
    } else {
        u32 lane = hit->u.tri.lane;
        Vec3f p0 = vec3(blk->p0[0][lane], blk->p0[1][lane], blk->p0[2][lane]);
        Vec3f p1 = vec3(blk->p1[0][lane], blk->p1[1][lane], blk->p1[2][lane]);
        Vec3f p2 = vec3(blk->p2[0][lane], blk->p2[1][lane], blk->p2[2][lane]);
        pbrt_triangle_interaction_from_vertices(mesh, (i32)tid, p0, p1, p2,
                                                hit->u.tri.th, ray->time, v3_neg(ray->d), out_si);
    }
    apply_group_meta(out_si, g, tid);
}

PBRT_NOINLINE static void bvh_materialize_other(
    const PbrtBVH *bvh, const BVHCompactHit *hit, const Ray *ray, SurfaceInteraction *out_si) {
    switch (hit->kind) {
    case BVH_HIT_ALPHA: {
        const PbrtAlphaTri8Meta *am = &bvh->alpha_meta[hit->u.tri.block];
        u32 lane = hit->u.tri.lane;
        finish_triangle(bvh, hit, ray, out_si, &bvh->alpha_verts[hit->u.tri.block],
                        am->group_id[lane], am->local_tri[lane]);
        break;
    }
    case BVH_HIT_CURVE: {
        const PbrtHotCurve *hc = &bvh->hot_curves[hit->u.curve.idx];
        const Transform *xf = &bvh->curve_xforms[bvh->groups[pbrt_hot_curve_group(hc)].shape_id];
        pbrt_hot_curve_fill_si(hc, &hit->u.curve.ch, xf, *ray, out_si);
        apply_group_meta(out_si, &bvh->groups[pbrt_hot_curve_group(hc)], hit->u.curve.idx);
        break;
    }
    case BVH_HIT_BLP: {
        const PbrtHotBLP *q = &bvh->hot_blps[hit->u.blp.idx];
        const PbrtShapeGroup *g = &bvh->groups[q->group_id];
        pbrt_blp_interaction_from_hit(bvh->blpmeshes[g->shape_id], (i32)q->local_patch,
                                      hit->u.blp.bh.uv, ray->time, v3_neg(ray->d), out_si);
        apply_group_meta(out_si, g, q->local_patch);
        break;
    }
    default:
        break;
    }
}

PBRT_INLINE void bvh_finish_hit(const PbrtBVH *bvh, const BVHCompactHit *hit,
                                const Ray *ray, SurfaceInteraction *out_si) {
    if (PBRT_LIKELY(hit->kind == BVH_HIT_TRI)) {
        u32 gid = bvh->tri8_meta[hit->u.tri.block].group_id[hit->u.tri.lane];
        u32 tid = bvh->tri8_meta[hit->u.tri.block].local_tri[hit->u.tri.lane];
        finish_triangle(bvh, hit, ray, out_si, &bvh->tri8_verts[hit->u.tri.block], gid, tid);
    } else if (hit->kind != BVH_HIT_MATERIALIZED) {
        bvh_materialize_other(bvh, hit, ray, out_si);
    }
}

PBRT_INLINE u32 ray_octant(Ray ray) {
    return (u32)!!__builtin_signbit(ray.d.x) | ((u32)!!__builtin_signbit(ray.d.y) << 1) |
           ((u32)!!__builtin_signbit(ray.d.z) << 2);
}

/* Decode the original binary leaves as one byte mask per leaf. Lane
 * order inside a leaf stays fixed, only subtree order depends on signs. */
static u64 packet_leaves(u32 *bits, u32 octant, u32 *lane) {
    u32 code = *bits;
    if (!(code & 1u) || (code & 7u) == 7u) {
        u32 count = !(code & 1u) ? 1u : !(code & 8u) ? 2u : 3u + ((code >> 4) & 7u);
        *bits >>= count == 1 ? 1 : (count == 2 ? 4 : 7);
        u32 mask = ((1u << count) - 1u) << *lane;
        *lane += count;
        return mask;
    }
    *bits >>= 3;
    u64 a = packet_leaves(bits, octant, lane);
    u64 b = packet_leaves(bits, octant, lane);
    if (octant & (1u << ((code >> 1) & 3u))) {
        u64 tmp = a; a = b; b = tmp;
    }
    u32 shift = 64u - ((u32)__builtin_clzll(a) & ~7u);
    return a | (b << shift);
}

PBRT_INLINE bool clip_ray_bounds(Bounds3f box, Ray ray, Float *near_out, Float *far_out) {
    Float lo = *near_out, hi = *far_out;
    for (i32 k = 0; k < 3; ++k) {
        Float o = v3_comp(ray.o, k), d = v3_comp(ray.d, k);
        Float mn = v3_comp(box.pmin, k), mx = v3_comp(box.pmax, k);
        if (d == 0) {
            if (o < mn || o > mx) return false;
            continue;
        }
        Float inv = PBRT_F(1.0) / d;
        Float tn = slab_distance(mn - o, d, inv), tf = slab_distance(mx - o, d, inv);
        if (tn > tf) { Float tmp = tn; tn = tf; tf = tmp; }
        tf *= 1 + 2 * pbrt_gamma(3);
        if (tn > lo) lo = tn;
        if (tf < hi) hi = tf;
        if (lo > hi) return false;
    }
    *near_out = lo;
    *far_out = hi;
    return true;
}

typedef struct {
    u32 node;
    Float near, far;
} KdVisit;

PBRT_NOINLINE static bool kd_intersect(const PbrtBVH *tree, Ray ray, Float limit,
                                      PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
                                      bool any, SurfaceInteraction *out_si, Float *out_t) {
    Float lo = 0, hi = limit;
    if (!clip_ray_bounds(tree->world_bounds, ray, &lo, &hi)) return false;
    KdVisit local[64];
    KdVisit *stack = tree->kd_depth <= 64 ? local : bvh_alloc(tree->kd_depth, sizeof(KdVisit), 16);
    u32 count = 0, idx = 0;
    bool hit = false;
    SurfaceInteraction result;
    for (;;) {
        const PbrtKdNode *node = tree->kd_nodes + idx;
        if (node->axis >= 0) {
            Float o = v3_comp(ray.o, node->axis), d = v3_comp(ray.d, node->axis);
            bool lower = o < node->split || (o == node->split && d <= 0);
            u32 first = lower ? idx + 1 : node->index;
            u32 second = lower ? node->index : idx + 1;
            idx = first;
            if (d == 0) {
                if (o == node->split) stack[count++] = (KdVisit){ second, lo, hi };
                continue;
            }
            Float plane = slab_distance(node->split - o, d, 1 / d);
            if (plane > hi || plane <= 0) continue;
            if (plane < lo) {
                idx = second;
                continue;
            }
            stack[count++] = (KdVisit){ second, plane, hi };
            hi = plane;
            continue;
        }
        for (u32 i = 0; i < node->count; ++i) {
            u32 id = tree->kd_indices[node->index + i];
            SurfaceInteraction candidate;
            if (intersect_generic_prim(tree, tree->generic_refs[id], ray, &limit, alpha_fn,
                                       alpha_ctx, alpha_u, any, any ? nullptr : &candidate)) {
                hit = true;
                if (any) break;
                result = candidate;
            }
        }
        if (any && hit) break;
        // Coplanar siblings have overlapping intervals. A skipped branch
        // can still be followed by another one containing a nearer surface.
        while (count && limit < stack[count - 1].near) --count;
        if (!count) break;
        KdVisit next = stack[--count];
        idx = next.node;
        lo = next.near;
        hi = next.far;
    }
    if (stack != local) sys_free(stack);
    if (hit && !any) {
        if (out_si) *out_si = result;
        if (out_t) *out_t = limit;
    }
    return hit;
}


/* Conservative quantization can admit a primitive on the wrong side of a
 * slab, or a second leaf whose near plane is the current hit. The initial
 * upper endpoint is inclusive. Subsequent leaf entries are strictly nearer. */
PBRT_INLINE bool binary_leaf_hit(Bounds3f box, Ray ray, Float t_max, bool initial) {
    Float lo = 0, hi = initial ? pbrt_next_float_up(t_max) : t_max;
    const Float limit = hi;
    return clip_ray_bounds(box, ray, &lo, &hi) && lo < limit && hi > 0;
}

PBRT_INLINE Bounds3f triangle_leaf_bounds(const PbrtTri8 *blk, u32 group) {
    Bounds3f box = bounds3f_empty();
    do {
        u32 i = (u32)__builtin_ctz(group);
        group &= group - 1u;
        box = bounds3f_union_pt(box, vec3(blk->p0[0][i], blk->p0[1][i], blk->p0[2][i]));
        box = bounds3f_union_pt(box, vec3(blk->p1[0][i], blk->p1[1][i], blk->p1[2][i]));
        box = bounds3f_union_pt(box, vec3(blk->p2[0][i], blk->p2[1][i], blk->p2[2][i]));
    } while (group);
    return box;
}

PBRT_NOINLINE static u32 remove_degenerate(const PbrtTri8 *blk, u32 lanes) {
    u32 keep = lanes;
    while (lanes) {
        u32 i = (u32)__builtin_ctz(lanes);
        lanes &= lanes - 1;
        Vec3f p0 = vec3(blk->p0[0][i], blk->p0[1][i], blk->p0[2][i]);
        Vec3f p1 = vec3(blk->p1[0][i], blk->p1[1][i], blk->p1[2][i]);
        Vec3f p2 = vec3(blk->p2[0][i], blk->p2[1][i], blk->p2[2][i]);
        if (v3_len_sq(v3_direction_cross(v3_sub(p2, p0), v3_sub(p1, p0))) == 0)
            keep &= ~(1u << i);
    }
    return keep;
}

/* Each block in a large leaf has already passed its shared bounds test. */
PBRT_INLINE u64 candidate_groups(u32 code, Ray ray, u32 mask, u32 blk_cnt) {
    if (blk_cnt != 1) return mask;
    if (code == 0) return 1;
    u32 lane = 0;
    return packet_leaves(&code, ray_octant(ray), &lane);
}

PBRT_INLINE void bvh_dispatch_leaf_closest(
    const PbrtBVH *bvh, u32 cur_idx, u8 cur_kind, u8 cur_meta,
    const BVHRayTriCtx *rctx,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
    Float *cur_tmax, BVHCompactHit *hit, SurfaceInteraction *out_si) {
    if (PBRT_LIKELY(cur_kind >= PBRT_LEAF_TRI8 && cur_kind <= PBRT_LEAF_ALPHA8_MULTI)) {
        const bool is_alpha = (cur_kind >= PBRT_LEAF_ALPHA8);
        const PbrtTri8 *verts = is_alpha ? bvh->alpha_verts : bvh->tri8_verts;
        u32 blk_idx  = cur_idx;
        u32 blk_cnt  = 1u;
        u8  last_cnt = cur_meta;
        if (PBRT_UNLIKELY((cur_kind & 1u) != 0u)) {
            const PbrtMultiLeaf *ml = &bvh->multi_leaves[cur_idx];
            blk_idx  = ml->first;
            blk_cnt  = ml->count;
            last_cnt = ml->last_block_count;
            if (!binary_leaf_hit(ml->bounds, rctx->ray, *cur_tmax, hit->kind == BVH_HIT_NONE)) return;
        }
        for (u32 b = 0; b < blk_cnt; ++b) {
            const PbrtTri8 *blk = &verts[blk_idx + b];
            if (PBRT_UNLIKELY(b + 1u < blk_cnt)) {
                __builtin_prefetch(blk + 1, 0, 1);
                __builtin_prefetch((const u8 *)(blk + 1) + 64, 0, 1);
            }
            i32 cnt = (b + 1u == blk_cnt) ? (i32)last_cnt : 8;
            Float8 e0, e1, e2;
            u32 cand = test_tri8_edges(blk, cnt, &rctx->rp, &e0, &e1, &e2);
            if (!cand) continue;
            u32 index = blk_idx + b;
            u32 code = is_alpha ? bvh->alpha_order[index] : bvh->tri8_order[index];
            if (PBRT_UNLIKELY(code & PACKET_DEGENERATE))
                cand = remove_degenerate(blk, cand);
            u64 groups = candidate_groups(code, rctx->ray, cand, blk_cnt);
            for (; groups && cand; groups >>= 8) {
                u32 group = (u8)groups;
                u32 lanes = group & cand;
                if (!lanes) continue;
                cand &= ~group;
                if (blk_cnt == 1 && !binary_leaf_hit(triangle_leaf_bounds(blk, group), rctx->ray,
                                                     *cur_tmax, hit->kind == BVH_HIT_NONE)) continue;
                /* A zero edge takes the scalar fallback. Interleave such
                 * lanes with the vector hits in original primitive order. */
                u32 edge = v8_movemask((e0 == v8_splat(0)) | (e1 == v8_splat(0)) | (e2 == v8_splat(0)));
                do {
                    u32 batch = (edge & lanes) ? lanes & (0u - lanes) : lanes;
                    if (PBRT_LIKELY(!is_alpha))
                        tri8_closest_tail(blk, batch, e0, e1, e2, rctx, cur_tmax, hit, index);
                    else
                        alpha_tri8_closest_tail(blk, &bvh->alpha_meta[index], batch,
                                                e0, e1, e2, rctx, alpha_fn, alpha_ctx, alpha_u,
                                                cur_tmax, hit, index);
                    lanes &= ~batch;
                } while (lanes);
            }
        }
    } else if (cur_kind == PBRT_LEAF_CURVE || cur_kind == PBRT_LEAF_CURVE_MULTI) {
        bvh_leaf_curve_closest(bvh, cur_idx, cur_kind, cur_meta, &rctx->ray,
                               alpha_fn, alpha_ctx, alpha_u, cur_tmax, hit);
    } else if (cur_kind >= PBRT_LEAF_BLP) {
        bvh_leaf_ext_closest(bvh, cur_idx, cur_kind, cur_meta, &rctx->ray,
                             alpha_fn, alpha_ctx, alpha_u, cur_tmax, hit, out_si);
    }
}

/* Stackless fast path for leaf-only wide roots (e.g. small aggregates & small BLASes) */
/* Nonempty nibbles are marked with bit 3. Extracting the lowest live
 * nibble gives the next child in binary depth-first order. */
PBRT_INLINE u32 ordered_slots(const PbrtCWBVH8Node *node, u32 mask, u32 octant) {
    if ((mask & (mask - 1u)) == 0u) return 8u | (u32)__builtin_ctz(mask);
    const u8 *v = node->visit[octant < 4 ? octant : 7 - octant];
    u32 ranks = (u32)v[0] | ((u32)v[1] << 8) | ((u32)v[2] << 16);
    if (ranks == 0) ranks = 0xfac688u;  /* identity for manually built nodes */
    if (octant >= 4) ranks = ~ranks;
    u32 order = 0;
    do {
        u32 slot = (u32)__builtin_ctz(mask);
        mask &= mask - 1u;
        u32 rank = (ranks >> (3 * slot)) & 7u;
        order |= (slot | 8u) << (4 * rank);
    } while (mask);
    return order;
}

PBRT_INLINE u32 next_slot(u32 *order) {
    u32 shift = (u32)__builtin_ctz(*order) & ~3u;
    u32 slot = (*order >> shift) & 7u;
    *order &= ~(15u << shift);
    return slot;
}

PBRT_NOINLINE static bool bvh_intersect_leaf_only_root(
    const PbrtBVH *bvh, Ray ray, Float t_max,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
    SurfaceInteraction *out_si, Float *out_t_hit) {
    BVHRayTriCtx rctx;
    rctx.ray = ray;
    Float4 inv_d4 = bvh_prep_ray_inv_and_tri(ray, bvh->has_tri8, &rctx.rp);
    bool neg_x = inv_d4[0] < PBRT_F(0.0), neg_y = inv_d4[1] < PBRT_F(0.0), neg_z = inv_d4[2] < PBRT_F(0.0);
    bool use_fast_slab = (cf_fabs(inv_d4[0]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[1]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[2]) < PBRT_F(1e18));
    Float4 ray_o4 = { ray.o.x, ray.o.y, ray.o.z, PBRT_F(0.0) };
    const PbrtCWBVH8Node *node = &bvh->nodes[0];

    Float8 tmin_v;
    u32 hit_mask;
    if (PBRT_LIKELY(use_fast_slab)) {
        usize off_nx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMAX_X) : offsetof(PbrtCWBVH8Node, BVH_BMIN_X);
        usize off_fx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMIN_X) : offsetof(PbrtCWBVH8Node, BVH_BMAX_X);
        usize off_ny = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Y) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Y);
        usize off_fy = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Y) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Y);
        usize off_nz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Z) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Z);
        usize off_fz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Z) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Z);
        hit_mask = eval_cwbvh8_node_fast(node, ray_o4, inv_d4,
                                         off_nx, off_fx, off_ny, off_fy, off_nz, off_fz,
                                         t_max, &tmin_v);
    } else {
        hit_mask = eval_cwbvh8_node_slow(node, ray, t_max, &tmin_v);
    }
    if (!hit_mask) return false;

    BVHCompactHit hit;
    hit.kind = BVH_HIT_NONE;
    Float cur_tmax = t_max;

    u32 slots = ordered_slots(node, hit_mask, ray_octant(ray));
    while (slots) {
        u32 ln = next_slot(&slots);
        if (tmin_v[ln] > cur_tmax) continue;
        bvh_dispatch_leaf_closest(bvh, node->leaf_idx[ln], node->leaf_kind[ln],
                                  node->meta[ln], &rctx, alpha_fn, alpha_ctx,
                                  alpha_u, &cur_tmax, &hit, out_si);
    }

    if (hit.kind == BVH_HIT_NONE) return false;
    if (out_t_hit) *out_t_hit = cur_tmax;
    if (out_si) bvh_finish_hit(bvh, &hit, &rctx.ray, out_si);
    return true;
}

bool pbrt_bvh_intersect(const PbrtBVH *bvh, Ray ray, Float t_max,
                        PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u,
                        SurfaceInteraction *out_si, Float *out_t_hit) {
    if (!bvh || bvh->n_nodes == 0 || !(t_max > PBRT_F(0.0)) ||
        v3_has_nan(ray.o) || v3_has_nan(ray.d) || (ray.d.x == 0 && ray.d.y == 0 && ray.d.z == 0))
        return false;

    if (PBRT_UNLIKELY(bvh->kd_nodes))
        return kd_intersect(bvh, ray, t_max, alpha_fn, alpha_ctx, alpha_u, false, out_si, out_t_hit);
    if (PBRT_UNLIKELY(bvh->root_leaf_only)) {
        return bvh_intersect_leaf_only_root(bvh, ray, t_max, alpha_fn, alpha_ctx, alpha_u,
                                            out_si, out_t_hit);
    }

    /* Single packed SIMD division for (1/dx, 1/dy, 1/dz) + exact Tri8 shear (-dx/dz, -dy/dz, 1/dz) */
    BVHRayTriCtx rctx;
    rctx.ray = ray;
    Float4 inv_d4 = bvh_prep_ray_inv_and_tri(ray, bvh->has_tri8, &rctx.rp);
    bool neg_x = inv_d4[0] < PBRT_F(0.0), neg_y = inv_d4[1] < PBRT_F(0.0), neg_z = inv_d4[2] < PBRT_F(0.0);
    bool use_fast_slab = (cf_fabs(inv_d4[0]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[1]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[2]) < PBRT_F(1e18));
    Float4 ray_o4 = { ray.o.x, ray.o.y, ray.o.z, PBRT_F(0.0) };
    usize off_nx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMAX_X) : offsetof(PbrtCWBVH8Node, BVH_BMIN_X);
    usize off_fx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMIN_X) : offsetof(PbrtCWBVH8Node, BVH_BMAX_X);
    usize off_ny = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Y) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Y);
    usize off_fy = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Y) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Y);
    usize off_nz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Z) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Z);
    usize off_fz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Z) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Z);

    BVHStackItem stack_buf[128];
    BVHStackItem *stk = stack_buf;
    i32 stk_cap = 128;
    i32 sp = 0;

    BVHCompactHit hit;
    hit.kind = BVH_HIT_NONE;
    Float cur_tmax = t_max;

    u32 cur_idx  = 0u;
    u8  cur_kind = PBRT_LEAF_INTERIOR;
    u8  cur_meta = 0u;

    for (;;) {
        if (cur_kind == PBRT_LEAF_INTERIOR) {
            const PbrtCWBVH8Node *node = &bvh->nodes[cur_idx];
            Float8 tmin_v;
            u32 hit_mask;
            if (PBRT_LIKELY(use_fast_slab)) {
                hit_mask = eval_cwbvh8_node_fast(
                    node, ray_o4, inv_d4,
                    off_nx, off_fx, off_ny, off_fy, off_nz, off_fz,
                    cur_tmax, &tmin_v);
            } else {
                hit_mask = eval_cwbvh8_node_slow(node, rctx.ray, cur_tmax, &tmin_v);
            }

            if (hit_mask) {
                u32 order = ordered_slots(node, hit_mask, ray_octant(ray));
                u32 first = next_slot(&order);
                if (order) {
                    if (PBRT_UNLIKELY(sp > stk_cap - 8))
                        bvh_stack_grow(&stk, &stk_cap, sp, stack_buf);
                    prefetch_bvh_child(bvh, node->leaf_idx[first], node->leaf_kind[first]);
                    /* Push in reverse visit order. */
                    do {
                        u32 shift = (31u - (u32)__builtin_clz(order)) & ~3u;
                        u32 lane = (order >> shift) & 7u;
                        order &= ~(15u << shift);
                        stk[sp++] = (BVHStackItem){ node->leaf_idx[lane], node->leaf_kind[lane],
                                                    node->meta[lane], tmin_v[lane] };
                    } while (order);
                }
                cur_idx = node->leaf_idx[first];
                cur_kind = node->leaf_kind[first];
                cur_meta = node->meta[first];
                continue;
            }
        } else {
            bvh_dispatch_leaf_closest(bvh, cur_idx, cur_kind, cur_meta, &rctx,
                                      alpha_fn, alpha_ctx, alpha_u, &cur_tmax, &hit, out_si);
        }

        /* Pop next unpruned stack entry */
        bool found = false;
        while (sp > 0) {
            BVHStackItem next = stk[--sp];
            if (next.t_min <= cur_tmax) {
                cur_idx  = next.idx;
                cur_kind = next.kind;
                cur_meta = next.meta;
                found = true;
                break;
            }
        }
        if (!found) break;
    }

    if (PBRT_UNLIKELY(stk != stack_buf)) sys_free(stk);
    if (hit.kind == BVH_HIT_NONE) return false;
    if (out_t_hit) *out_t_hit = cur_tmax;
    if (out_si) bvh_finish_hit(bvh, &hit, &rctx.ray, out_si);
    return true;
}

PBRT_NOINLINE static bool bvh_leaf_ext_any(
    const PbrtBVH *bvh, u32 cur_idx, u8 cur_kind, u8 cur_meta,
    const Ray *ray,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u, Float t_max) {
    switch (cur_kind) {
    case PBRT_LEAF_CURVE:
    case PBRT_LEAF_CURVE_MULTI: {
        u32 first = cur_idx, count = (u32)cur_meta;
        if (cur_kind == PBRT_LEAF_CURVE_MULTI) {
            first = bvh->multi_leaves[cur_idx].first;
            count = bvh->multi_leaves[cur_idx].count;
        }
        const bool has_ribbons = (bvh->curve_ribbons != nullptr && bvh->hot_curve_ribbon_idx != nullptr);
        for (u32 i = 0; i < count; ++i) {
            u32 hc_idx = first + i;
            const PbrtHotCurve *hc = &bvh->hot_curves[hc_idx];
            const PbrtCurveRibbonData *rib =
                (PBRT_UNLIKELY(has_ribbons && pbrt_hot_curve_type(hc) == PBRT_CURVE_RIBBON))
                    ? &bvh->curve_ribbons[bvh->hot_curve_ribbon_idx[hc_idx]] : nullptr;
            i32 alpha_tex_id = PBRT_UNLIKELY(pbrt_hot_curve_has_alpha(hc))
                             ? bvh->groups[pbrt_hot_curve_group(hc)].alpha_tex_id : -1;
            const Transform *xf = &bvh->curve_xforms[bvh->groups[pbrt_hot_curve_group(hc)].shape_id];
            if (pbrt_hot_curve_intersect_raw(hc, rib, alpha_tex_id, xf, t_max, alpha_fn, alpha_ctx,
                                             *ray, alpha_u, nullptr))
                return true;
        }
        return false;
    }
    case PBRT_LEAF_BLP:
    case PBRT_LEAF_BLP_MULTI: {
        u32 first = cur_idx, count = (u32)cur_meta;
        if (cur_kind == PBRT_LEAF_BLP_MULTI) {
            first = bvh->multi_leaves[cur_idx].first;
            count = bvh->multi_leaves[cur_idx].count;
        }
        for (u32 i = 0; i < count; ++i) {
            Float tl = t_max;
            if (intersect_hot_blp_one(bvh, &bvh->hot_blps[first + i], *ray, &tl,
                                      alpha_fn, alpha_ctx, alpha_u, nullptr))
                return true;
        }
        return false;
    }
    case PBRT_LEAF_INSTANCE:
    case PBRT_LEAF_INSTANCE_MULTI: {
        u32 first = cur_idx, count = (u32)cur_meta;
        if (cur_kind == PBRT_LEAF_INSTANCE_MULTI) {
            first = bvh->multi_leaves[cur_idx].first;
            count = bvh->multi_leaves[cur_idx].count;
        }
        for (u32 i = 0; i < count; ++i) {
            const PbrtHotInstance *inst = &bvh->hot_instances[first + i];
            Float tmax_obj = PBRT_F(0.0), dt = PBRT_F(0.0);
            Ray obj_ray = transform_hot_instance_ray(bvh, inst, *ray, t_max, &tmax_obj, &dt, nullptr);
            if (tmax_obj > PBRT_F(0.0) &&
                pbrt_bvh_intersect_p(inst->blas, obj_ray, tmax_obj, alpha_fn, alpha_ctx, alpha_u))
                return true;
        }
        return false;
    }
    case PBRT_LEAF_GENERIC: {
        const PbrtMultiLeaf *ml = &bvh->multi_leaves[cur_idx];
        for (u32 i = 0; i < ml->count; ++i) {
            Float tl = t_max;
            if (intersect_generic_prim(bvh, bvh->generic_refs[ml->first + i], *ray,
                                       &tl, alpha_fn, alpha_ctx, alpha_u, true, nullptr))
                return true;
        }
        return false;
    }
    default:
        return false;
    }
}

PBRT_INLINE bool bvh_dispatch_leaf_any(
    const PbrtBVH *bvh, u32 cur_idx, u8 cur_kind, u8 cur_meta,
    const BVHRayTriCtx *rctx,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u, Float t_max) {
    if (PBRT_LIKELY(cur_kind >= PBRT_LEAF_TRI8 && cur_kind <= PBRT_LEAF_ALPHA8_MULTI)) {
        const bool is_alpha = (cur_kind >= PBRT_LEAF_ALPHA8);
        const PbrtTri8 *verts = is_alpha ? bvh->alpha_verts : bvh->tri8_verts;
        u32 blk_idx  = cur_idx;
        u32 blk_cnt  = 1u;
        u8  last_cnt = cur_meta;
        if (PBRT_UNLIKELY((cur_kind & 1u) != 0u)) {
            const PbrtMultiLeaf *ml = &bvh->multi_leaves[cur_idx];
            blk_idx  = ml->first;
            blk_cnt  = ml->count;
            last_cnt = ml->last_block_count;
            if (!binary_leaf_hit(ml->bounds, rctx->ray, t_max, true)) return false;
        }
        for (u32 b = 0; b < blk_cnt; ++b) {
            const PbrtTri8 *blk = &verts[blk_idx + b];
            if (PBRT_UNLIKELY(b + 1u < blk_cnt)) {
                __builtin_prefetch(blk + 1, 0, 1);
                __builtin_prefetch((const u8 *)(blk + 1) + 64, 0, 1);
            }
            i32 cnt = (b + 1u == blk_cnt) ? (i32)last_cnt : 8;
            Float8 e0, e1, e2;
            u32 cand = test_tri8_edges(blk, cnt, &rctx->rp, &e0, &e1, &e2);
            if (!cand) continue;
            u32 index = blk_idx + b;
            u32 code = is_alpha ? bvh->alpha_order[index] : bvh->tri8_order[index];
            if (PBRT_UNLIKELY(code & PACKET_DEGENERATE))
                cand = remove_degenerate(blk, cand);
            u64 groups = candidate_groups(code, rctx->ray, cand, blk_cnt);
            for (; groups && cand; groups >>= 8) {
                u32 group = (u8)groups;
                u32 lanes = group & cand;
                if (!lanes) continue;
                cand &= ~group;
                if (blk_cnt == 1 && !binary_leaf_hit(triangle_leaf_bounds(blk, group), rctx->ray,
                                                     t_max, true)) continue;
                if (PBRT_LIKELY(!is_alpha)) {
                    if (tri8_any_tail(blk, lanes, e0, e1, e2, rctx, t_max)) return true;
                } else if (alpha_tri8_any_tail(blk, &bvh->alpha_meta[index], lanes,
                                               e0, e1, e2, rctx, alpha_fn, alpha_ctx, alpha_u, t_max)) {
                    return true;
                }
            }
        }
        return false;
    }
    return bvh_leaf_ext_any(bvh, cur_idx, cur_kind, cur_meta, &rctx->ray,
                            alpha_fn, alpha_ctx, alpha_u, t_max);
}

PBRT_NOINLINE static bool bvh_intersect_p_leaf_only_root(
    const PbrtBVH *bvh, Ray ray, Float t_max,
    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u) {
    BVHRayTriCtx rctx;
    rctx.ray = ray;
    Float4 inv_d4 = bvh_prep_ray_inv_and_tri(ray, bvh->has_tri8, &rctx.rp);
    bool neg_x = inv_d4[0] < PBRT_F(0.0), neg_y = inv_d4[1] < PBRT_F(0.0), neg_z = inv_d4[2] < PBRT_F(0.0);
    bool use_fast_slab = (cf_fabs(inv_d4[0]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[1]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[2]) < PBRT_F(1e18));
    Float4 ray_o4 = { ray.o.x, ray.o.y, ray.o.z, PBRT_F(0.0) };
    const PbrtCWBVH8Node *node = &bvh->nodes[0];

    u32 hit_mask;
    if (PBRT_LIKELY(use_fast_slab)) {
        usize off_nx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMAX_X) : offsetof(PbrtCWBVH8Node, BVH_BMIN_X);
        usize off_fx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMIN_X) : offsetof(PbrtCWBVH8Node, BVH_BMAX_X);
        usize off_ny = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Y) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Y);
        usize off_fy = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Y) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Y);
        usize off_nz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Z) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Z);
        usize off_fz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Z) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Z);
        hit_mask = eval_cwbvh8_node_fast(node, ray_o4, inv_d4,
                                         off_nx, off_fx, off_ny, off_fy, off_nz, off_fz,
                                         t_max, nullptr);
    } else {
        hit_mask = eval_cwbvh8_node_slow(node, ray, t_max, nullptr);
    }
    if (!hit_mask) return false;


    while (hit_mask) {
        i32 ln = __builtin_ctz(hit_mask);
        hit_mask &= hit_mask - 1u;
        if (bvh_dispatch_leaf_any(bvh, node->leaf_idx[ln], node->leaf_kind[ln], node->meta[ln],
                                  &rctx, alpha_fn, alpha_ctx, alpha_u, t_max))
            return true;
    }
    return false;
}

bool pbrt_bvh_intersect_p(const PbrtBVH *bvh, Ray ray, Float t_max,
                          PbrtAlphaEvalFn alpha_fn, void *alpha_ctx, Float alpha_u) {
    if (!bvh || bvh->n_nodes == 0 || !(t_max > PBRT_F(0.0)) ||
        v3_has_nan(ray.o) || v3_has_nan(ray.d) || (ray.d.x == 0 && ray.d.y == 0 && ray.d.z == 0))
        return false;

    if (PBRT_UNLIKELY(bvh->kd_nodes))
        return kd_intersect(bvh, ray, t_max, alpha_fn, alpha_ctx, alpha_u, true, nullptr, nullptr);
    if (PBRT_UNLIKELY(bvh->root_leaf_only)) {
        return bvh_intersect_p_leaf_only_root(bvh, ray, t_max, alpha_fn, alpha_ctx, alpha_u);
    }

    BVHRayTriCtx rctx;
    rctx.ray = ray;
    Float4 inv_d4 = bvh_prep_ray_inv_and_tri(ray, bvh->has_tri8, &rctx.rp);
    bool neg_x = inv_d4[0] < PBRT_F(0.0), neg_y = inv_d4[1] < PBRT_F(0.0), neg_z = inv_d4[2] < PBRT_F(0.0);
    bool use_fast_slab = (cf_fabs(inv_d4[0]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[1]) < PBRT_F(1e18) &&
                          cf_fabs(inv_d4[2]) < PBRT_F(1e18));
    Float4 ray_o4 = { ray.o.x, ray.o.y, ray.o.z, PBRT_F(0.0) };
    usize off_nx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMAX_X) : offsetof(PbrtCWBVH8Node, BVH_BMIN_X);
    usize off_fx = neg_x ? offsetof(PbrtCWBVH8Node, BVH_BMIN_X) : offsetof(PbrtCWBVH8Node, BVH_BMAX_X);
    usize off_ny = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Y) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Y);
    usize off_fy = neg_y ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Y) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Y);
    usize off_nz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMAX_Z) : offsetof(PbrtCWBVH8Node, BVH_BMIN_Z);
    usize off_fz = neg_z ? offsetof(PbrtCWBVH8Node, BVH_BMIN_Z) : offsetof(PbrtCWBVH8Node, BVH_BMAX_Z);

    BVHStackItemP stack_buf[128];
    BVHStackItemP *stk = stack_buf;
    i32 stk_cap = 128;
    i32 sp = 0;

    u32 cur_idx  = 0u;
    u8  cur_kind = PBRT_LEAF_INTERIOR;
    u8  cur_meta = 0u;

    for (;;) {
        if (cur_kind == PBRT_LEAF_INTERIOR) {
            const PbrtCWBVH8Node *node = &bvh->nodes[cur_idx];
            u32 hit_mask;
            if (PBRT_LIKELY(use_fast_slab)) {
                hit_mask = eval_cwbvh8_node_fast(
                    node, ray_o4, inv_d4,
                    off_nx, off_fx, off_ny, off_fy, off_nz, off_fz,
                    t_max, nullptr);
            } else {
                hit_mask = eval_cwbvh8_node_slow(node, rctx.ray, t_max, nullptr);
            }

            if (hit_mask) {
                i32 i0 = __builtin_ctz(hit_mask);
                hit_mask &= hit_mask - 1u;
                cur_idx  = node->leaf_idx[i0];
                cur_kind = node->leaf_kind[i0];
                cur_meta = node->meta[i0];
                if (hit_mask) {
                    prefetch_bvh_child(bvh, cur_idx, cur_kind);
                    if (PBRT_UNLIKELY(sp > stk_cap - 8))
                        bvh_stack_p_grow(&stk, &stk_cap, sp, stack_buf);
                    while (hit_mask) {
                        i32 lane = __builtin_ctz(hit_mask);
                        hit_mask &= hit_mask - 1u;
                        stk[sp++] = (BVHStackItemP){ node->leaf_idx[lane], node->leaf_kind[lane], node->meta[lane] };
                    }
                }
                continue;
            }
        } else {
            if (bvh_dispatch_leaf_any(bvh, cur_idx, cur_kind, cur_meta, &rctx,
                                      alpha_fn, alpha_ctx, alpha_u, t_max)) {
                if (PBRT_UNLIKELY(stk != stack_buf)) sys_free(stk);
                return true;
            }
        }

        if (sp == 0) break;
        BVHStackItemP next = stk[--sp];
        cur_idx  = next.idx;
        cur_kind = next.kind;
        cur_meta = next.meta;
    }
    if (PBRT_UNLIKELY(stk != stack_buf)) sys_free(stk);
    return false;
}

u64 pbrt_bvh_probe_bssrdf(void *bvh_probe_ctx, Vec3f p0, Vec3f p1,
                          BSSRDFProbeHit *hit, u64 seed) {
    const PbrtBVHBSSRDFProbeCtx *ctx = (const PbrtBVHBSSRDFProbeCtx *)bvh_probe_ctx;
    if (!ctx || !ctx->bvh || ctx->bvh->n_nodes == 0) return 0;

    Vec3f seg_d = v3_sub(p1, p0);
    Float seg_len_sq = v3_len_sq(seg_d);
    if (!(seg_len_sq > PBRT_F(0.0))) return 0;
    Vec3f cur_o = p0;
    Vec3f cur_d = seg_d;
    u64 total_hits = 0;
    PbrtRNG rng = pbrt_rng_make(seed, pbrt_mix_bits(seed));
    for (;;) {
        if (cur_d.x == 0 && cur_d.y == 0 && cur_d.z == 0) break;

        Ray r = ray_make(cur_o, cur_d, ctx->time, -1);
        SurfaceInteraction si;
        Float t_hit = PBRT_F(0.0);
        if (!pbrt_bvh_intersect(ctx->bvh, r, PBRT_F(1.0), ctx->alpha_fn, ctx->alpha_ctx, ctx->alpha_u,
                                &si, &t_hit))
            break;

        if (si.material_id == ctx->target_material_id) {
            ++total_hits;
            // WeightedReservoirSampler::Add draws even for the first hit.
            if (pbrt_rng_float(&rng) < PBRT_F(1.0) / (Float)total_hits && hit) {
                BSSRDFProbeHit *h = hit;
                h->p     = si.p;
                h->p_err = si.p_err;
                h->n     = si.n;
                h->ns    = si.shading.n;
                h->dpdu  = si.dpdu;
                h->dpdv  = si.dpdv;
                h->dpdus = si.shading.dpdu;
                h->dpdvs = si.shading.dpdv;
                h->t     = v3_dot(v3_sub(si.p, p0), seg_d) / seg_len_sq;
            }
        }

        cur_d = v3_sub(p1, si.p);
        cur_o = pbrt_offset_ray_origin(si.p, si.p_err, si.n, cur_d);
    }
    return total_hits;
}
