/*
 * geo/lights.h — Self-Contained Light Shapes, All pbrt-v4 Light Types
 * (Point, Distant, Spot, Projection, Goniometric, UniformInfinite, ImageInfinite
 * with Compensated Distribution, PortalImageInfinite with WindowedPiecewiseConstant2D,
 * DiffuseArea with Spherical-Triangle/Rectangle/Cone sampling), and Light Samplers
 * (Uniform, Power, Exact LightBVH with CompactLightBounds & Bit-Trail PMF).
 *
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_GEO_LIGHTS_H
#define PBRT_GEO_LIGHTS_H

#include "sys/types.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "codec/codec.h"
#include "core/vecmath.h"
#include "core/transform.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "geo/media.h"
#include "geo/shapes.h"

/* ============================================================================
 * 1. Spherical Geometry, DirectionCone, OctahedralVector & WindowedPC2D
 * ============================================================================ */

typedef struct PbrtDirCone {
    Vec3f w;
    Float   cos_theta; /* PBRT_INF => empty; -1.0f => entire sphere */
} PbrtDirCone;

PBRT_INLINE PbrtDirCone pbrt_dir_cone_empty(void) {
    return (PbrtDirCone){ { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0) }, PBRT_INF };
}

PBRT_INLINE PbrtDirCone pbrt_dir_cone_entire_sphere(void) {
    return (PbrtDirCone){ { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0) }, -PBRT_F(1.0) };
}

PBRT_INLINE PbrtDirCone pbrt_dir_cone_make(Vec3f w, Float cos_theta) {
    return (PbrtDirCone){ v3_norm(w), cos_theta };
}

PBRT_INLINE bool pbrt_dir_cone_is_empty(PbrtDirCone c) {
    return c.cos_theta == PBRT_INF;
}

PbrtDirCone pbrt_dir_cone_union(PbrtDirCone a, PbrtDirCone b);
PbrtDirCone pbrt_bound_subtended_directions(Bounds3f b, Vec3f p);

typedef struct PbrtOctVec {
    u16 x, y;
} PbrtOctVec;

PbrtOctVec pbrt_oct_vec_encode(Vec3f v);
Vec3f      pbrt_oct_vec_decode(PbrtOctVec ov);

Float pbrt_smoothstep(Float x, Float a, Float b);
Float pbrt_smoothstep_pdf(Float x, Float a, Float b);
Float pbrt_sample_smoothstep(Float u, Float a, Float b);

/* Exact pbrt-v4 SummedAreaTable & WindowedPiecewiseConstant2D (for PortalImageInfiniteLight) */
typedef struct PbrtSummedAreaTable {
    f64 *sum;
    i32  nx, ny;
} PbrtSummedAreaTable;

typedef struct PbrtWindowedPC2D {
    PbrtSummedAreaTable sat;
    Float                *func;
    i32                 nx, ny;
} PbrtWindowedPC2D;

void pbrt_sat_init(PbrtSummedAreaTable *sat, const Float *values, i32 nx, i32 ny);
void pbrt_sat_destroy(PbrtSummedAreaTable *sat);
Float  pbrt_sat_integral(const PbrtSummedAreaTable *sat, Bounds2f extent);

void pbrt_wpc2d_init(PbrtWindowedPC2D *w, const Float *func, i32 nx, i32 ny);
void pbrt_wpc2d_destroy(PbrtWindowedPC2D *w);
bool pbrt_wpc2d_sample(const PbrtWindowedPC2D *w, Vec2f u, Bounds2f b,
                       Vec2f *out_p, Float *out_pdf);
Float  pbrt_wpc2d_pdf(const PbrtWindowedPC2D *w, Vec2f p, Bounds2f b);

/* ============================================================================
 * 2. Self-Contained PbrtLightShape (Independent of geo/shapes.h)
 * ============================================================================ */

typedef enum PbrtLightShapeKind : u8 {
    PBRT_LSHAPE_NONE = 0,
    PBRT_LSHAPE_TRIANGLE,
    PBRT_LSHAPE_BLP,
    PBRT_LSHAPE_SPHERE,
    PBRT_LSHAPE_DISK,
    PBRT_LSHAPE_CYLINDER
} PbrtLightShapeKind;

typedef struct PbrtLightShape {
    PbrtLightShapeKind kind;
    bool               reverse_orientation;
    i32                face_index;
    Float                area;
    union {
        struct {
            Vec3f p0, p1, p2;
            Vec2f uv0, uv1, uv2;
            Vec3f n0, n1, n2;
            bool  has_n;
            bool  has_uv;
        } tri;
        struct {
            Vec3f                p00, p10, p01, p11;
            Vec2f                uv[4]; /* uv00, uv10, uv01, uv11 */
            Vec3f                n[4];  /* n00,  n10,  n01,  n11  */
            bool                 has_n;
            bool                 has_uv;
            bool                 is_rectangle;
            PiecewiseConstant2D *emission_distrib; /* optional, for textured BLP lights */
            bool                 owns_distrib;
        } blp;
        struct {
            Transform render_from_obj;
            Float       radius;
            Float       zmin, zmax;
            Float       phimax;      /* radians */
            Float       theta_zmin;
            Float       theta_zmax;
        } sphere;
        struct {
            Transform render_from_obj;
            Float       height;
            Float       radius;
            Float       inner_radius;
            Float       phimax;      /* radians */
        } disk;
        struct {
            Transform render_from_obj;
            Float       radius;
            Float       zmin, zmax;
            Float       phimax;      /* radians */
        } cylinder;
    };
} PbrtLightShape;

PbrtLightShape pbrt_lshape_triangle(Vec3f p0, Vec3f p1, Vec3f p2,
                                    const Vec2f *uv3, const Vec3f *n3,
                                    i32 face_index, bool reverse_orientation);

PbrtLightShape pbrt_lshape_blp(Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                               const Vec2f *uv4, const Vec3f *n4,
                               i32 face_index, bool reverse_orientation);

void pbrt_lshape_blp_set_image_distrib(PbrtLightShape *sh, const CImage *img);

PbrtLightShape pbrt_lshape_sphere(Transform render_from_obj, Float radius,
                                  Float zmin, Float zmax, Float phimax_deg,
                                  bool reverse_orientation);

PbrtLightShape pbrt_lshape_disk(Transform render_from_obj, Float height, Float radius,
                                Float inner_radius, Float phimax_deg,
                                bool reverse_orientation);

PbrtLightShape pbrt_lshape_cylinder(Transform render_from_obj, Float radius,
                                    Float zmin, Float zmax, Float phimax_deg,
                                    bool reverse_orientation);

void        pbrt_lshape_destroy(PbrtLightShape *sh);
Bounds3f    pbrt_lshape_bounds(const PbrtLightShape *sh);
PbrtDirCone pbrt_lshape_normal_bounds(const PbrtLightShape *sh);

/* ============================================================================
 * 3. Unified Light Context, Samples, Bounds & Light Types
 * ============================================================================ */

/* Optional alpha evaluation callback (matches PbrtAlphaEvalFn ABI) */
typedef Float (*PbrtLightAlphaFn)(void *ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index);

typedef enum PbrtLightType : u8 {
    PBRT_LTYPE_DELTA_POSITION = 0,
    PBRT_LTYPE_DELTA_DIRECTION,
    PBRT_LTYPE_AREA,
    PBRT_LTYPE_INFINITE
} PbrtLightType;

PBRT_INLINE bool pbrt_light_type_is_delta(PbrtLightType t) {
    return t == PBRT_LTYPE_DELTA_POSITION || t == PBRT_LTYPE_DELTA_DIRECTION;
}

typedef enum PbrtLightKind : u8 {
    PBRT_LIGHT_POINT = 0,
    PBRT_LIGHT_DISTANT,
    PBRT_LIGHT_SPOT,
    PBRT_LIGHT_PROJECTION,
    PBRT_LIGHT_GONIOMETRIC,
    PBRT_LIGHT_UNIFORM_INFINITE,
    PBRT_LIGHT_IMAGE_INFINITE,
    PBRT_LIGHT_PORTAL_IMAGE_INFINITE,
    PBRT_LIGHT_DIFFUSE_AREA
} PbrtLightKind;

typedef struct PbrtLightSampleCtx {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec3f ns;
    Float   time;
} PbrtLightSampleCtx;

/* OffsetRayOrigin returns a point, not the original surface interval. */
PBRT_INLINE void pbrt_light_ctx_offset(PbrtLightSampleCtx *ctx, Vec3f w) {
    ctx->p = pbrt_offset_ray_origin(ctx->p, ctx->p_err, ctx->n, w);
    ctx->p_err = vec3(0, 0, 0);
}

PBRT_INLINE PbrtLightSampleCtx pbrt_light_ctx_from_si(const SurfaceInteraction *si) {
    return (PbrtLightSampleCtx){ si->p, si->p_err, si->n, si->shading.n, si->time };
}

PBRT_INLINE PbrtLightSampleCtx pbrt_light_ctx_point(Vec3f p, Float time) {
    return (PbrtLightSampleCtx){ p, {PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)}, {PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)}, {PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)}, time };
}

PBRT_INLINE PbrtLightSampleCtx pbrt_light_ctx_surface(Vec3f p, Vec3f p_err, Vec3f n, Vec3f ns, Float time) {
    return (PbrtLightSampleCtx){ p, p_err, n, ns, time };
}

typedef struct PbrtLightLiSample {
    SampledSpectrum L;
    Vec3f           wi;
    Float             pdf;
    Vec3f           p_light;
    Vec3f           p_light_err;
    Vec3f           n_light;
    Vec2f           uv_light;
    i32             medium_id;
    bool            is_delta;
    bool            valid;
} PbrtLightLiSample;

typedef struct PbrtLightLeSample {
    SampledSpectrum L;
    Ray             ray;
    Vec3f           p_light;
    Vec3f           p_light_err;
    Vec3f           n_light;
    Vec2f           uv_light;
    bool            has_surface_normal;
    Float             pdf_pos;
    Float             pdf_dir;
    bool            valid;
} PbrtLightLeSample;

typedef struct PbrtLightBounds {
    Bounds3f bounds;
    Vec3f    w;
    Float      phi;
    Float      cos_theta_o;
    Float      cos_theta_e;
    bool     two_sided;
} PbrtLightBounds;

PbrtLightBounds pbrt_light_bounds_empty(void);
PbrtLightBounds pbrt_light_bounds_make(Bounds3f b, Vec3f w, Float phi,
                                       Float cos_theta_o, Float cos_theta_e, bool two_sided);
PbrtLightBounds pbrt_light_bounds_union(PbrtLightBounds a, PbrtLightBounds b);
Float             pbrt_light_bounds_importance(const PbrtLightBounds *lb, Vec3f p, Vec3f n);

typedef struct PbrtLight {
    PbrtLightKind        kind;
    PbrtLightType        type;
    Transform            render_from_light;
    PbrtSpecParam        spec;         /* I (Point/Spot/Gonio) or L (Distant/UniformInf/Area) */
    Float                  scale;
    i32                  medium_id;    /* -1 = vacuum */

    /* Scene bounding sphere (set by pbrt_light_preprocess) */
    Vec3f                scene_center;
    Float                  scene_radius;

    /* SpotLight */
    Float                  cos_total_width;   /* cosFalloffEnd */
    Float                  cos_falloff_start; /* cosFalloffStart */

    /* Image-based lights (Projection, Goniometric, ImageInfinite, Portal, DiffuseArea) */
    CImage               image;
    bool                 has_image;
    bool                 owns_image;
    const RGBColorSpace *image_cs;

    /* ProjectionLight */
    Float                  proj_fov;
    Float                  proj_hither;
    Float                  proj_area;
    Bounds2f             proj_screen_bounds;
    Transform            proj_screen_from_light;
    Transform            proj_light_from_screen;

    /* Sampling distributions (Projection, Goniometric, ImageInfinite) */
    PiecewiseConstant2D  distrib;
    PiecewiseConstant2D  compensated_distrib;
    bool                 has_distrib;
    bool                 has_comp_distrib;

    /* PortalImageInfiniteLight */
    Vec3f                portal[4];
    Frame                portal_frame;
    PbrtWindowedPC2D     portal_distrib;
    bool                 has_portal_distrib;

    /* DiffuseAreaLight */
    PbrtLightShape       shape;
    bool                 two_sided;
    i32                  alpha_tex_id; /* -1 = no alpha texture */
} PbrtLight;

/* Constructors (note: callers pass scale already divided by SpectrumToPhotometric,
 * or use pbrt_spec_param_to_photometric(&spec) as in pbrt-v4 Create()). */
void pbrt_light_init_point(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                           Float scale, i32 medium_id);

void pbrt_light_init_distant(PbrtLight *l, Transform render_from_light, PbrtSpecParam L,
                             Float scale);

void pbrt_light_init_spot(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                          Float scale, Float total_width_deg, Float falloff_start_deg, i32 medium_id);

/* Image-light normalization uses the same decoded pixels as lookup. */
Float pbrt_light_image_average(const CImage *img, usize pixel);
Float pbrt_light_image_mean_luminance(const CImage *img, const RGBColorSpace *cs);
Float pbrt_light_image_illuminance(const CImage *img, const RGBColorSpace *cs);
Float pbrt_light_projection_power(const PbrtLight *l);
bool pbrt_light_goniometric_image(const CImage *src, CImage *dst, Float *sum_y);

bool pbrt_light_init_projection(PbrtLight *l, Transform render_from_light,
                                CImage image, bool owns_image, const RGBColorSpace *cs,
                                Float scale, Float fov_deg, i32 medium_id);

bool pbrt_light_init_goniometric(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                                 Float scale, CImage image, bool owns_image, i32 medium_id);

void pbrt_light_init_uniform_infinite(PbrtLight *l, Transform render_from_light,
                                      PbrtSpecParam L, Float scale);

bool pbrt_light_init_image_infinite(PbrtLight *l, Transform render_from_light,
                                    CImage image, bool owns_image, const RGBColorSpace *cs,
                                    Float scale);

bool pbrt_light_init_portal_infinite(PbrtLight *l, Transform render_from_light,
                                     const CImage *equal_area_image, const RGBColorSpace *cs,
                                     Float scale, const Vec3f portal[4]);

void pbrt_light_init_diffuse_area(PbrtLight *l, Transform render_from_light,
                                  PbrtLightShape shape, PbrtSpecParam L,
                                  const CImage *opt_image, bool take_image_ownership,
                                  const RGBColorSpace *image_cs, Float scale,
                                  bool two_sided, i32 alpha_tex_id, bool alpha_const_zero,
                                  i32 medium_id);

void pbrt_light_destroy(PbrtLight *l);

/* SampleLe checks the infinite line. Its disk may lie on either side of
 * the portal, so only the first real interaction can check the half-space. */
PBRT_INLINE bool pbrt_light_accepts_first_scatter(const PbrtLight *l, Vec3f p) {
    if (l->kind != PBRT_LIGHT_PORTAL_IMAGE_INFINITE) return true;
    return v3_dot(v3_sub(l->portal[0], p), l->portal_frame.z) > 0 &&
           v3_dot(v3_sub(l->portal[2], p), l->portal_frame.z) > 0;
}

/* Full Unified Light API */
void pbrt_light_preprocess(PbrtLight *l, Bounds3f scene_bounds);

SampledSpectrum pbrt_light_le(const PbrtLight *l, Ray ray, const SampledWavelengths *swl);

SampledSpectrum pbrt_light_l_area(const PbrtLight *l, Vec3f p, Vec3f n, Vec2f uv, Vec3f w,
                                  const SampledWavelengths *swl,
                                  PbrtLightAlphaFn alpha_fn, void *alpha_ctx);

PbrtLightLiSample pbrt_light_sample_li(const PbrtLight *l, PbrtLightSampleCtx ctx, Vec2f u,
                                       const SampledWavelengths *swl, bool allow_incomplete_pdf,
                                       PbrtLightAlphaFn alpha_fn, void *alpha_ctx);

Float pbrt_light_pdf_li(const PbrtLight *l, PbrtLightSampleCtx ctx, Vec3f wi,
                      bool allow_incomplete_pdf);

/* BDPT/MLT emission density. wi points towards the light, opposite to the emitted ray. */
Float pbrt_light_infinite_origin_pdf(const PbrtLight *l, Vec3f origin, Vec3f wi);

PbrtLightLeSample pbrt_light_sample_le(const PbrtLight *l, Vec2f u1, Vec2f u2,
                                       const SampledWavelengths *swl, Float time,
                                       PbrtLightAlphaFn alpha_fn, void *alpha_ctx);

void pbrt_light_pdf_le_pos(const PbrtLight *l, Vec3f p, Vec3f n, Vec2f uv, Vec3f w,
                           Float *out_pdf_pos, Float *out_pdf_dir);

void pbrt_light_pdf_le_inf(const PbrtLight *l, Ray ray,
                           Float *out_pdf_pos, Float *out_pdf_dir);

SampledSpectrum pbrt_light_phi(const PbrtLight *l, const SampledWavelengths *swl);

/* Returns true if the light has finite bounds (writes *out_bounds), false for infinite lights. */
bool pbrt_light_bounds(const PbrtLight *l, PbrtLightBounds *out_bounds);

/* ============================================================================
 * 4. Light Samplers (Uniform, Power AliasTable, Exact LightBVH)
 * ============================================================================ */

// v4 computes 1.f / count before promotion to Float.
PBRT_INLINE Float pbrt_uniform_light_pmf(i32 count) {
    return (Float)(1.0f / (f32)count);
}

typedef enum PbrtLightSamplerKind : u8 {
    PBRT_LSAMPLER_UNIFORM = 0,
    PBRT_LSAMPLER_POWER,
    PBRT_LSAMPLER_BVH,
    PBRT_LSAMPLER_EXHAUSTIVE
} PbrtLightSamplerKind;

/* Exact pbrt-v4 24-byte CompactLightBounds (quantized box, direction, cosines) */
typedef struct PbrtCompactLightBounds {
    PbrtOctVec w;
    Float        phi;
    u32        q_cos_theta_o : 15;
    u32        q_cos_theta_e : 15;
    u32        two_sided     : 1;
    u16        qb[2][3];
} PbrtCompactLightBounds;

typedef struct PbrtLightBVHNode {
    alignas(32) PbrtCompactLightBounds light_bounds;
    u32                                child_or_light_index : 31;
    u32                                is_leaf              : 1;
    u32                                sibling_index;
} PbrtLightBVHNode;
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(PbrtCompactLightBounds) == 24, "PbrtCompactLightBounds must be 24 bytes");
static_assert(sizeof(PbrtLightBVHNode) == 32, "PbrtLightBVHNode must be 32 bytes");
#endif

typedef struct PbrtLightSampler {
    PbrtLightSamplerKind kind;
    i32                  n_lights;

    /* Power sampler */
    AliasTable           power_alias;

    /* Exhaustive retains the uncompressed bounds in scene order, even for black lights. */
    struct BVHBuildLight *bounded;

    /* LightBVH / shared infinite-light partition */
    Bounds3f             all_light_bounds;
    PbrtLightBVHNode    *nodes;
    struct LightSiblingPair *siblings; /* one SIMD pair per interior node */
    i32                  n_nodes;
    i32                  cap_nodes;
    i32                 *infinite_lights;    /* array of original light indices */
    i32                  n_infinite_lights;
    u64                 *light_bit_trails;   /* indexed by light_idx [0..n_lights-1] */
    u8                  *light_bvh_state;    /* 0=zero-power/absent, 1=in BVH, 2=infinite */
} PbrtLightSampler;

void pbrt_light_sampler_init(PbrtLightSampler *ls, PbrtLightSamplerKind kind,
                             const PbrtLight *lights, i32 n_lights);
void pbrt_light_sampler_destroy(PbrtLightSampler *ls);

bool pbrt_light_sampler_sample(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx, Float u,
                               i32 *out_light_idx, Float *out_pmf);
Float  pbrt_light_sampler_pmf(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx, i32 light_idx);

/* Context-less sampling / PMF for BDPT, LightPath, MLT, SPPM */
bool pbrt_light_sampler_sample_no_ctx(const PbrtLightSampler *ls, Float u,
                                      i32 *out_light_idx, Float *out_pmf);
Float  pbrt_light_sampler_pmf_no_ctx(const PbrtLightSampler *ls, i32 light_idx);

#endif /* PBRT_GEO_LIGHTS_H */
