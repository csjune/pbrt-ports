/*
 * geo/shapes.h — Complete pbrt-v4 Shape Suite, HotCurve, LoopSubdiv & Spherical Sampling
 * Zero-CRT freestanding C23 matching pbrt-v4 / v4o / pbrt-ll parity (including #568 fix).
 */
#ifndef PBRT_GEO_SHAPES_H
#define PBRT_GEO_SHAPES_H

#include "codec/codec.h"
#include "core/sampling.h"
#include "core/transform.h"
#include "core/vecmath.h"
#include "sys/math.h"
#include "sys/types.h"

/* ============================================================================
 * 1. Decoupled Alpha Mask Callback & Exact pbrt-v4 Stochastic Alpha Test
 * ============================================================================ */

/* Decoupled from texture.h: returns alpha in [0, 1] (or > 1 for opaque). */
typedef Float (*PbrtAlphaEvalFn)(void *ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index);

/* Pass as alpha_u to use exact pbrt-v4 per-hit HashFloat(ray.o, ray.d, t_hit). */
#define PBRT_ALPHA_U_HASH (-PBRT_F(1.0))

PBRT_INLINE Float pbrt_alpha_hash_u(Vec3f ro, Vec3f rd, Float t) {
    Float buf[7] = { ro.x, ro.y, ro.z, rd.x, rd.y, rd.z, t };
    u64 h = pbrt_murmur_hash64a(buf, sizeof(buf), 0);
    return (Float)(u32)h * PBRT_F(0x1p-32);
}

/*
 * Alpha mask acceptance test:
 * - alpha_tex_id < 0 or alpha_fn == nullptr => always accept (opaque)
 * - a >= 1.0f => always accept; a <= 0.0f => always reject
 * - alpha_u < 0.0f => use pbrt-v4 HashFloat(ray.o, ray.d, t_hit)
 * - alpha_u in [0, 1] => accept iff alpha_u <= a
 */
PBRT_INLINE bool pbrt_alpha_test(PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                 i32 alpha_tex_id, Vec2f uv, i32 face_index,
                                 Ray ray, Float t_hit, Float alpha_u) {
    if (alpha_tex_id < 0 || !alpha_fn) return true;
    Float a = alpha_fn(alpha_ctx, alpha_tex_id, uv, face_index);
    if (a >= PBRT_F(1.0)) return true;
    if (a <= PBRT_F(0.0)) return false;
    Float u = (alpha_u < PBRT_F(0.0)) ? pbrt_alpha_hash_u(ray.o, ray.d, t_hit) : alpha_u;
    return u <= a;
}

/* ============================================================================
 * 2. Shape Sampling Types & Spherical Geometry Utilities (Exact pbrt-v4)
 * ============================================================================ */

typedef struct PbrtShapeSampleContext {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec3f ns;
    Float   time;
} PbrtShapeSampleContext;

typedef struct PbrtShapeSample {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec2f uv;
    Float   time;
    Float   pdf;
    bool  valid;
} PbrtShapeSample;

/* Area to solid angle: v4 divides by the rounded projected density.
 * Reassociating these divisions changes near-grazing MIS weights. */
PBRT_INLINE Float pbrt_area_to_solid_angle_pdf(Float area_pdf, Vec3f n, Vec3f wi,
                                                Float distance_sq) {
    if (!(distance_sq > 0)) return 0;
    Float jacobian = v3_abs_dot_normal(wi, n) / distance_sq;
    if (!(jacobian > 0)) return 0;
    Float pdf = area_pdf / jacobian;
    return pdf > 0 && cf_isfinite(pdf) ? pdf : 0;
}

PBRT_INLINE PbrtShapeSampleContext pbrt_ssc_from_si(const SurfaceInteraction *si) {
    return (PbrtShapeSampleContext){ si->p, si->p_err, si->n, si->shading.n, si->time };
}

PBRT_INLINE Vec3f pbrt_ssc_offset_origin(const PbrtShapeSampleContext *ctx, Vec3f w) {
    return pbrt_offset_ray_origin(ctx->p, ctx->p_err, ctx->n, w);
}

PBRT_INLINE Ray pbrt_ssc_spawn_ray(const PbrtShapeSampleContext *ctx, Vec3f w) {
    return ray_make(pbrt_ssc_offset_origin(ctx, w), w, ctx->time, -1);
}

/* Numerically accurate angle between unit vectors (Hatch / pbrt-v4) */
PBRT_INLINE Float pbrt_angle_between(Vec3f v1, Vec3f v2) {
    if (v3_dot(v1, v2) < PBRT_F(0.0))
        return PBRT_PI - PBRT_F(2.0) * cf_safe_asin(v3_len(v3_add(v1, v2)) * PBRT_F(0.5));
    return PBRT_F(2.0) * cf_safe_asin(v3_len(v3_sub(v2, v1)) * PBRT_F(0.5));
}

PBRT_INLINE Float pbrt_spherical_triangle_area(Vec3f a, Vec3f b, Vec3f c) {
    return cf_fabs(PBRT_F(2.0) * cf_atan2(v3_dot(a, v3_cross(b, c)),
                                   PBRT_F(1.0) + v3_dot(a, b) + v3_dot(a, c) + v3_dot(b, c)));
}

Float       pbrt_spherical_quad_area(Vec3f a, Vec3f b, Vec3f c, Vec3f d);
Float pbrt_triangle_cosine_warp(const Vec3f v[3], Vec3f p, Vec3f ns, Vec2f *u, bool sample);
void pbrt_blp_round_point(Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                          Vec3f *point, Vec3f *error);
void pbrt_triangle_sample_point(Vec3f p0, Vec3f p1, Vec3f p2, Vec3f b,
                                Vec3f *point, Vec3f *error);
Vec3f     pbrt_sample_spherical_triangle(const Vec3f v[3], Vec3f p, Vec2f u, Float *out_pdf);
Vec2f     pbrt_invert_spherical_triangle_sample(const Vec3f v[3], Vec3f p, Vec3f w);
Vec3f     pbrt_sample_spherical_rectangle(Vec3f p_ref, Vec3f s, Vec3f ex, Vec3f ey,
                                          Vec2f u, Float *out_pdf);
Vec2f     pbrt_invert_spherical_rectangle_sample(Vec3f p_ref, Vec3f s, Vec3f ex, Vec3f ey,
                                                 Vec3f p_rect);
Vec2f     pbrt_invert_bilinear(Vec2f p, const Vec2f vert[4]);
Transform pbrt_xf_rotate_from_to(Vec3f from, Vec3f to);

/* Reconstruct the Point3fi midpoint and half-width after each transform. */
void pbrt_round_hit_bounds(Vec3f *p, Vec3f *error);

void pbrt_si_init_geom(SurfaceInteraction *si, Vec3f p, Vec3f p_err, Vec2f uv, Vec3f wo,
                       Vec3f dpdu, Vec3f dpdv, Vec3f dndu, Vec3f dndv,
                       Float time, bool flip_normal, i32 face_index);
void pbrt_si_set_shading_geometry(SurfaceInteraction *si, Vec3f ns,
                                  Vec3f dpdus, Vec3f dpdvs, Vec3f dndus, Vec3f dndvs,
                                  bool orientation_is_authoritative);

/* ============================================================================
 * 3. Triangle Mesh & Watertight Woop-Benthin-Wald Intersection
 * ============================================================================ */

typedef struct PbrtTriangleMesh {
    Vec3f *p;               /* n_verts (render-space) */
    Vec3f *n;               /* n_verts or nullptr */
    Vec3f *s;               /* n_verts or nullptr */
    Vec2f *uv;              /* n_verts or nullptr */
    i32   *indices;         /* 3 * n_tris */
    i32   *face_indices;    /* n_tris or nullptr */
    i32    n_verts;
    i32    n_tris;
    bool   reverse_orientation;
    bool   transform_swaps_handedness;
} PbrtTriangleMesh;

typedef struct PbrtTriHit {
    Float b0, b1, b2;
    Float t;
} PbrtTriHit;

void pbrt_trimesh_destroy(PbrtTriangleMesh *mesh);
bool pbrt_trimesh_from_triquad(const CTriQuadMesh *tq, const Transform *render_from_obj,
                               bool reverse_orientation, PbrtTriangleMesh *out_mesh);

Bounds3f pbrt_triangle_bounds(const PbrtTriangleMesh *mesh, i32 tri_idx);
Float pbrt_triangle_area_from_vertices(Vec3f p0, Vec3f p1, Vec3f p2);
Float      pbrt_triangle_area(const PbrtTriangleMesh *mesh, i32 tri_idx);
Float      pbrt_triangle_solid_angle(const PbrtTriangleMesh *mesh, i32 tri_idx, Vec3f p);

bool pbrt_intersect_triangle_raw(Ray ray, Float t_max, Vec3f p0, Vec3f p1, Vec3f p2,
                                 PbrtTriHit *out_hit);
void pbrt_triangle_interaction_from_vertices(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                             Vec3f p0, Vec3f p1, Vec3f p2,
                                             PbrtTriHit hit, Float time, Vec3f wo,
                                             SurfaceInteraction *out_si);
void pbrt_triangle_interaction_from_hit(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                        PbrtTriHit hit, Float time, Vec3f wo,
                                        SurfaceInteraction *out_si);

bool pbrt_triangle_intersect(const PbrtTriangleMesh *mesh, i32 tri_idx,
                             Ray ray, Float t_max,
                             SurfaceInteraction *out_si, Float *out_t_hit);
bool pbrt_triangle_intersect_p(const PbrtTriangleMesh *mesh, i32 tri_idx,
                               Ray ray, Float t_max);

PbrtShapeSample pbrt_triangle_sample(const PbrtTriangleMesh *mesh, i32 tri_idx, Vec2f u);
Float             pbrt_triangle_pdf(const PbrtTriangleMesh *mesh, i32 tri_idx);
PbrtShapeSample pbrt_triangle_sample_from_ctx(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                              const PbrtShapeSampleContext *ctx, Vec2f u);
Float             pbrt_triangle_pdf_from_ctx(const PbrtTriangleMesh *mesh, i32 tri_idx,
                                           const PbrtShapeSampleContext *ctx, Vec3f wi);

/* ============================================================================
 * 4. Bilinear Patch Mesh ([p00, p10, p01, p11] matching v4 & codec/ply.c)
 * ============================================================================ */

typedef struct PbrtBilinearPatchMesh {
    Vec3f                     *p;            /* n_verts (render-space) */
    Vec3f                     *n;            /* n_verts or nullptr */
    Vec2f                     *uv;           /* n_verts or nullptr */
    i32                       *indices;      /* 4 * n_patches: [p00, p10, p01, p11] */
    i32                       *face_indices; /* n_patches or nullptr */
    const PiecewiseConstant2D *image_dist;   /* optional emission distribution */
    i32                        n_verts;
    i32                        n_patches;
    bool                       reverse_orientation;
    bool                       transform_swaps_handedness;
} PbrtBilinearPatchMesh;

typedef struct PbrtBLPHit {
    Vec2f uv;
    Float   t;
} PbrtBLPHit;

void pbrt_blpmesh_destroy(PbrtBilinearPatchMesh *mesh);
bool pbrt_blpmesh_from_triquad(const CTriQuadMesh *tq, const Transform *render_from_obj,
                               bool reverse_orientation, PbrtBilinearPatchMesh *out_mesh);

Bounds3f pbrt_blp_bounds(const PbrtBilinearPatchMesh *mesh, i32 patch_idx);
bool     pbrt_blp_is_rectangle(const PbrtBilinearPatchMesh *mesh, i32 patch_idx);
Float      pbrt_blp_area(const PbrtBilinearPatchMesh *mesh, i32 patch_idx);

bool pbrt_intersect_blp_raw(Ray ray, Float t_max,
                            Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                            PbrtBLPHit *out_hit);
/* Returns 0, 1, or 2 hits sorted by ascending t (supports alpha pass-through on twisted quads). */
i32  pbrt_intersect_blp_raw_all(Ray ray, Float t_max,
                                Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                                PbrtBLPHit out_hits[2]);
void pbrt_blp_interaction_from_hit(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                                   Vec2f uv, Float time, Vec3f wo,
                                   SurfaceInteraction *out_si);

bool pbrt_blp_intersect(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                        Ray ray, Float t_max,
                        SurfaceInteraction *out_si, Float *out_t_hit);
bool pbrt_blp_intersect_p(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                          Ray ray, Float t_max);

PbrtShapeSample pbrt_blp_sample(const PbrtBilinearPatchMesh *mesh, i32 patch_idx, Vec2f u);
Float             pbrt_blp_pdf(const PbrtBilinearPatchMesh *mesh, i32 patch_idx, Vec2f uv_st);
PbrtShapeSample pbrt_blp_sample_from_ctx(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                                         const PbrtShapeSampleContext *ctx, Vec2f u);
Float             pbrt_blp_pdf_from_ctx(const PbrtBilinearPatchMesh *mesh, i32 patch_idx,
                                      const PbrtShapeSampleContext *ctx, Vec3f wi);

/* ============================================================================
 * 5. Analytic Quadrics: Sphere, Cylinder, Disk (Exact Interval Arithmetic)
 * ============================================================================ */

typedef struct PbrtSphere {
    Transform render_from_obj;
    Float       radius;
    Float       inv_radius;
    Float       z_min, z_max;
    Float       theta_z_min, theta_z_max;
    Float       phi_max; /* radians */
    bool      reverse_orientation;
    bool      is_full_sphere;
    bool      is_identity;
    bool      is_translate_only;
} PbrtSphere;

typedef struct PbrtCylinder {
    Transform render_from_obj;
    Float       radius;
    Float       z_min, z_max;
    Float       phi_max; /* radians */
    bool      reverse_orientation;
} PbrtCylinder;

typedef struct PbrtDisk {
    Transform render_from_obj;
    Float       height;
    Float       radius;
    Float       inner_radius;
    Float       phi_max; /* radians */
    bool      reverse_orientation;
} PbrtDisk;

/* Sphere */
PbrtSphere      pbrt_sphere_make(Transform render_from_obj, bool reverse_orientation,
                                 Float radius, Float z_min, Float z_max, Float phi_max_deg);
Bounds3f        pbrt_sphere_bounds(const PbrtSphere *s);
Float             pbrt_sphere_area(const PbrtSphere *s);
bool            pbrt_sphere_intersect(const PbrtSphere *s, Ray ray, Float t_max,
                                      PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                      i32 alpha_tex_id, Float alpha_u,
                                      SurfaceInteraction *out_si, Float *out_t_hit);
bool            pbrt_sphere_intersect_interface(const PbrtSphere *s, Ray ray, Float t_max,
                                                SurfaceInteraction *out_si, Float *out_t_hit);
bool            pbrt_sphere_intersect_p(const PbrtSphere *s, Ray ray, Float t_max,
                                        PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                        i32 alpha_tex_id, Float alpha_u);
PbrtShapeSample pbrt_sphere_sample(const PbrtSphere *s, Vec2f u);
Float             pbrt_sphere_pdf(const PbrtSphere *s);
PbrtShapeSample pbrt_sphere_sample_from_ctx(const PbrtSphere *s,
                                            const PbrtShapeSampleContext *ctx, Vec2f u);
Float             pbrt_sphere_pdf_from_ctx(const PbrtSphere *s,
                                         const PbrtShapeSampleContext *ctx, Vec3f wi);

/* Cylinder */
PbrtCylinder    pbrt_cylinder_make(Transform render_from_obj, bool reverse_orientation,
                                   Float radius, Float z_min, Float z_max, Float phi_max_deg);
Bounds3f        pbrt_cylinder_bounds(const PbrtCylinder *c);
Float             pbrt_cylinder_area(const PbrtCylinder *c);
bool            pbrt_cylinder_intersect(const PbrtCylinder *c, Ray ray, Float t_max,
                                        PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                        i32 alpha_tex_id, Float alpha_u,
                                        SurfaceInteraction *out_si, Float *out_t_hit);
bool            pbrt_cylinder_intersect_p(const PbrtCylinder *c, Ray ray, Float t_max,
                                          PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                          i32 alpha_tex_id, Float alpha_u);
PbrtShapeSample pbrt_cylinder_sample(const PbrtCylinder *c, Vec2f u);
Float             pbrt_cylinder_pdf(const PbrtCylinder *c);
PbrtShapeSample pbrt_cylinder_sample_from_ctx(const PbrtCylinder *c,
                                              const PbrtShapeSampleContext *ctx, Vec2f u);
Float             pbrt_cylinder_pdf_from_ctx(const PbrtCylinder *c,
                                           const PbrtShapeSampleContext *ctx, Vec3f wi);

/* Disk */
PbrtDisk        pbrt_disk_make(Transform render_from_obj, bool reverse_orientation,
                               Float height, Float radius, Float inner_radius, Float phi_max_deg);
Bounds3f        pbrt_disk_bounds(const PbrtDisk *d);
Float             pbrt_disk_area(const PbrtDisk *d);
bool            pbrt_disk_intersect(const PbrtDisk *d, Ray ray, Float t_max,
                                    PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                    i32 alpha_tex_id, Float alpha_u,
                                    SurfaceInteraction *out_si, Float *out_t_hit);
bool            pbrt_disk_intersect_p(const PbrtDisk *d, Ray ray, Float t_max,
                                      PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                      i32 alpha_tex_id, Float alpha_u);
PbrtShapeSample pbrt_disk_sample(const PbrtDisk *d, Vec2f u);
Float             pbrt_disk_pdf(const PbrtDisk *d);
PbrtShapeSample pbrt_disk_sample_from_ctx(const PbrtDisk *d,
                                          const PbrtShapeSampleContext *ctx, Vec2f u);
Float             pbrt_disk_pdf_from_ctx(const PbrtDisk *d,
                                       const PbrtShapeSampleContext *ctx, Vec3f wi);

/* ============================================================================
 * 6. Cubic Bezier Curves (Flat, Cylinder with #568 Fix, Ribbon) & PbrtHotCurve
 * ============================================================================ */

typedef enum : u8 {
    PBRT_CURVE_FLAT     = 0,
    PBRT_CURVE_CYLINDER = 1,
    PBRT_CURVE_RIBBON   = 2,
} PbrtCurveType;

typedef struct PbrtCurve {
    Vec3f         cp[4];                /* Parent object-space control points */
    Float           width[2];             /* Endpoint widths over full [0, 1] curve */
    Float           u_min, u_max;         /* Parametric sub-segment in [0, 1] */
    Vec3f         n[2];                 /* Ribbon endpoint normals (normalized) */
    Float           normal_angle;
    Float           inv_sin_normal_angle;
    PbrtCurveType type;
    u8            split_depth;
    bool          reverse_orientation;
    bool          transform_swaps_handedness;
} PbrtCurve;

/* Optional side-table entry for RIBBON curves (not touched for Flat/Cylinder) */
typedef struct PbrtCurveRibbonData {
    Vec3f n0;
    Vec3f n1;
    Float   normal_angle;
    Float   inv_sin_normal_angle;
} PbrtCurveRibbonData;

/* 64-byte (1-cache-line) curve record for direct BVH leaf traversal */
enum : u32 {
    PBRT_HC_GROUP_MASK       = 0x00FFFFFFu,
    PBRT_HC_TYPE_SHIFT       = 24u,
    PBRT_HC_TYPE_MASK        = 0x03000000u,
    PBRT_HC_FLAG_FLIP_NORMAL = 1u << 26,
    PBRT_HC_FLAG_HAS_ALPHA   = 1u << 27,
};

typedef struct PbrtHotCurve {
    Vec3f cp[4];             /* Parent control points, not a rounded sub-curve */
    Float width[2];          /* Parent endpoint widths */
    u16   u_min_q;          /* 56..57: Quantized u_min = u_min_q / 65536.0f */
    u16   du_m1_q;          /* 58..59: Quantized du = (du_m1_q + 1) / 65536.0f */
    u32   group_flags;      /* 60..63: group_id[0..23] | curve_type[24..25] | flags[26..31] */
} PbrtHotCurve;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(PbrtHotCurve) == 64, "PbrtHotCurve must be 64 bytes");
#endif

PBRT_INLINE Float pbrt_hot_curve_u_min(const PbrtHotCurve *hc) {
    return (Float)hc->u_min_q * (PBRT_F(1.0) / PBRT_F(65536.0));
}
PBRT_INLINE Float pbrt_hot_curve_du(const PbrtHotCurve *hc) {
    return (Float)((u32)hc->du_m1_q + 1u) * (PBRT_F(1.0) / PBRT_F(65536.0));
}
PBRT_INLINE Float pbrt_hot_curve_u_max(const PbrtHotCurve *hc) {
    return pbrt_hot_curve_u_min(hc) + pbrt_hot_curve_du(hc);
}
PBRT_INLINE u32 pbrt_hot_curve_group(const PbrtHotCurve *hc) {
    return hc->group_flags & PBRT_HC_GROUP_MASK;
}
PBRT_INLINE PbrtCurveType pbrt_hot_curve_type(const PbrtHotCurve *hc) {
    return (PbrtCurveType)((hc->group_flags >> PBRT_HC_TYPE_SHIFT) & 3u);
}
PBRT_INLINE bool pbrt_hot_curve_has_alpha(const PbrtHotCurve *hc) {
    return (hc->group_flags & PBRT_HC_FLAG_HAS_ALPHA) != 0u;
}

typedef struct PbrtCurveHit {
    Float   t;         /* Caller ray, used to order hits */
    Float   local_t;   /* Shifted, rescaled ray, used to evaluate the hit */
    Float   u;         /* Parent curve parameter */
    Float   v;         /* Transverse parameter in [0, 1] */
    Float   hit_width;
    Vec3f n_hit;     /* Ribbon interpolated normal */
} PbrtCurveHit;

PbrtCurve pbrt_curve_make(const Vec3f cp[4], Float w0, Float w1,
                          PbrtCurveType type, const Vec3f ribbon_n[2],
                          Float u_min, Float u_max, u8 split_depth,
                          bool reverse_orientation, bool transform_swaps_handedness);
void      pbrt_curve_cubic_subseg(const Vec3f cp[4], Float u_min, Float u_max, Vec3f out_cp[4]);
void      pbrt_curve_elevate_quad_to_cubic(const Vec3f q[3], Vec3f out_cp[4]);
void      pbrt_curve_bspline_to_bezier(const Vec3f bs[4], Vec3f out_cp[4]);
/* Splits curve into (1 << split_depth) parent-parameter sub-segments written to out_segs[]. */
i32       pbrt_curve_split(const PbrtCurve *src, PbrtCurve *out_segs);
/* Extracts a single parent-parameter sub-segment seg_idx in [0, 1 << split_depth) on the fly. */
void      pbrt_curve_extract_subseg(const PbrtCurve *parent, u32 seg_idx, PbrtCurve *out_seg);
void      pbrt_curve_pack_hot(const PbrtCurve *src, u32 group_id, bool has_alpha,
                              PbrtHotCurve *out_hot, PbrtCurveRibbonData *out_ribbon);

Bounds3f pbrt_curve_bounds(const PbrtCurve *c);
Float      pbrt_curve_area(const PbrtCurve *c);

bool pbrt_hot_curve_intersect_raw(const PbrtHotCurve *hc, const PbrtCurveRibbonData *ribbon,
                                  i32 alpha_tex_id,
                                  const Transform *xf,
                                  Float t_max, PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                                  Ray orig_ray, Float alpha_u, PbrtCurveHit *out_hit);
void pbrt_hot_curve_fill_si(const PbrtHotCurve *hc, const PbrtCurveHit *hit,
                            const Transform *xf, Ray ray, SurfaceInteraction *out_si);

bool pbrt_curve_intersect(const PbrtCurve *c, Ray ray, Float t_max,
                          PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                          i32 alpha_tex_id, Float alpha_u,
                          SurfaceInteraction *out_si, Float *out_t_hit);
bool pbrt_curve_intersect_p(const PbrtCurve *c, Ray ray, Float t_max,
                            PbrtAlphaEvalFn alpha_fn, void *alpha_ctx,
                            i32 alpha_tex_id, Float alpha_u);

/* ============================================================================
 * 7. Exact pbrt-v4 Loop Subdivision Surface Tessellator
 * ============================================================================ */

bool pbrt_loop_subdiv(const Transform *render_from_obj, bool reverse_orientation,
                      i32 n_levels, const i32 *indices, i32 n_indices,
                      const Vec3f *p, i32 n_verts, PbrtTriangleMesh *out_mesh);

#endif /* PBRT_GEO_SHAPES_H */
