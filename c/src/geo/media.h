/*
 * geo/media.h — Participating Media (Homogeneous, UniformGrid, NanoVDB, RGBGrid, Cloud),
 * 3D DDA MajorantGrid, Ratio/Delta Tracking (SampleT_maj with #535 NaN/zero guards),
 * and Lightweight Self-Contained Spectrum Descriptors (PbrtSpecParam).
 *
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_GEO_MEDIA_H
#define PBRT_GEO_MEDIA_H

#include "sys/types.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "codec/codec.h"
#include "core/vecmath.h"
#include "core/transform.h"
#include "core/sampling.h"
#include "core/spectrum.h"

/* ============================================================================
 * 1. Lightweight Self-Contained Spectrum Parameter Descriptor (PbrtSpecParam)
 *    Collision-free with core/texture.h; supports Constant, RGB{Albedo,Unbounded,
 *    Illuminant}, Blackbody, Named, PiecewiseLinear, and Dense 471-entry LUT.
 * ============================================================================ */

typedef enum PbrtSpecParamKind : u8 {
    PBRT_SP_CONSTANT = 0,
    PBRT_SP_RGB_ALBEDO,
    PBRT_SP_RGB_UNBOUNDED,
    PBRT_SP_RGB_ILLUMINANT,
    PBRT_SP_BLACKBODY,
    PBRT_SP_NAMED,
    PBRT_SP_PIECEWISE_LINEAR,
    PBRT_SP_DENSE
} PbrtSpecParamKind;

typedef struct PbrtSpecParam {
    PbrtSpecParamKind    kind;
    bool                 baked_valid;
    bool                 owns_data;
    Float                  val;           /* Constant value OR Blackbody temperature (K) */
    Vec3f                rgb;           /* RGB value for RGB_* kinds */
    const RGBColorSpace *cs;            /* Color space (nullptr -> sRGB) */
    i32                  named_id;      /* Named spectrum id for PBRT_SP_NAMED */
    const Float           *pairs;         /* Interleaved (lambda, val) for PIECEWISE_LINEAR */
    i32                  n_floats;      /* 2 * n_pairs for PIECEWISE_LINEAR */
    Float                 *dense;         /* 471 floats (360..830nm) for PBRT_SP_DENSE */
    RGBSigmoidPoly       baked_poly;    /* Pre-baked sigmoid poly (avoids 9.4 MiB LUT on hot path) */
    Float                  baked_scale;   /* Pre-baked unbounded scale */
    Float                  max_val;       /* Cached MaxValue() */
} PbrtSpecParam;

PbrtSpecParam pbrt_spec_param_const(Float v);
PbrtSpecParam pbrt_spec_param_rgb_albedo(const RGBColorSpace *cs, Vec3f rgb);
PbrtSpecParam pbrt_spec_param_rgb_unbounded(const RGBColorSpace *cs, Vec3f rgb);
PbrtSpecParam pbrt_spec_param_rgb_illuminant(const RGBColorSpace *cs, Vec3f rgb);
PbrtSpecParam pbrt_spec_param_blackbody(Float temp_k);
PbrtSpecParam pbrt_spec_param_named(i32 named_id);
PbrtSpecParam pbrt_spec_param_named_str(const char *name);
PbrtSpecParam pbrt_spec_param_piecewise(const Float *pairs, i32 n_floats, bool copy_data);
void          pbrt_spec_param_bake(PbrtSpecParam *sp);
void          pbrt_spec_param_destroy(PbrtSpecParam *sp);

Float             pbrt_spec_param_eval(const PbrtSpecParam *sp, Float lambda_nm);
SampledSpectrum pbrt_spec_param_sample(const PbrtSpecParam *sp, const SampledWavelengths *swl);
/* v4 DenselySampledSpectrum: round the entire spectrum, not just its illuminant.
 * For fixed lights and medium coefficients, not RGB grid texels or blackbodies. */
SampledSpectrum pbrt_spec_param_sample_tabulated(const PbrtSpecParam *sp, const SampledWavelengths *swl);
Float             pbrt_spec_param_max_value(const PbrtSpecParam *sp);
Float             pbrt_spec_param_to_photometric(const PbrtSpecParam *sp);
Vec3f           pbrt_spec_param_to_xyz(const PbrtSpecParam *sp);

/* ============================================================================
 * 2. MajorantGrid & RayMajorantIterator (Homogeneous + Amanatides-Woo 3D DDA)
 * ============================================================================ */

typedef struct PbrtMajorantGrid {
    Bounds3f bounds;
    i32      res[3];
    Float     *voxels; /* res[0] * res[1] * res[2], indexed x + rx * (y + ry * z) */
} PbrtMajorantGrid;

void pbrt_majorant_grid_init(PbrtMajorantGrid *g, Bounds3f bounds, i32 rx, i32 ry, i32 rz);
void pbrt_majorant_grid_destroy(PbrtMajorantGrid *g);

PBRT_INLINE Float pbrt_majorant_grid_lookup(const PbrtMajorantGrid *g, i32 x, i32 y, i32 z) {
    return g->voxels[(usize)x + (usize)g->res[0] * ((usize)y + (usize)g->res[1] * (usize)z)];
}

PBRT_INLINE void pbrt_majorant_grid_set(PbrtMajorantGrid *g, i32 x, i32 y, i32 z, Float v) {
    g->voxels[(usize)x + (usize)g->res[0] * ((usize)y + (usize)g->res[1] * (usize)z)] = v;
}

PBRT_INLINE Bounds3f pbrt_majorant_grid_voxel_bounds(const PbrtMajorantGrid *g, i32 x, i32 y, i32 z) {
    Vec3f p0 = { (Float)x / (Float)g->res[0], (Float)y / (Float)g->res[1], (Float)z / (Float)g->res[2] };
    Vec3f p1 = { (Float)(x + 1) / (Float)g->res[0], (Float)(y + 1) / (Float)g->res[1], (Float)(z + 1) / (Float)g->res[2] };
    return (Bounds3f){ p0, p1 };
}

typedef struct PbrtRayMajSeg {
    Float             t_min;
    Float             t_max;
    SampledSpectrum sigma_maj;
} PbrtRayMajSeg;

typedef struct PbrtRayMajIter {
    bool                    is_dda;
    bool                    called;
    Float                     t_min;
    Float                     t_max;
    SampledSpectrum         sigma_t;
    const PbrtMajorantGrid *grid;
    Float                     next_crossing_t[3];
    Float                     delta_t[3];
    i32                     step[3];
    i32                     voxel_limit[3];
    i32                     voxel[3];
} PbrtRayMajIter;

/* Safe NaN/zero-direction ray-AABB slab intersection clipped to [0, ray_tmax]. */
bool pbrt_bounds_intersect_t(Bounds3f b, Vec3f ro, Vec3f rd, Float ray_tmax,
                             Float *out_t0, Float *out_t1);

void pbrt_dda_maj_iter_init(PbrtRayMajIter *it, Ray ray, Float t_min, Float t_max,
                            const PbrtMajorantGrid *grid, SampledSpectrum sigma_t);
void pbrt_homo_maj_iter_init(PbrtRayMajIter *it, Float t_min, Float t_max,
                             SampledSpectrum sigma_maj);
bool pbrt_ray_maj_next(PbrtRayMajIter *it, PbrtRayMajSeg *out_seg);

/* ============================================================================
 * 3. Participating Media (Homogeneous, UniformGrid, NanoVDB, RGBGrid, Cloud)
 * ============================================================================ */

typedef enum PbrtMediumKind : u8 {
    PBRT_MEDIUM_HOMOGENEOUS = 0,
    PBRT_MEDIUM_UNIFORM_GRID,
    PBRT_MEDIUM_NANOVDB,
    PBRT_MEDIUM_RGB_GRID,
    PBRT_MEDIUM_CLOUD
} PbrtMediumKind;

/* Pre-baked RGBUnbounded voxel for RGBGridMedium (avoids 9.4 MiB LUT on hot path) */
typedef struct PbrtBakedRGBVoxel {
    RGBSigmoidPoly poly;
    Float            scale;
} PbrtBakedRGBVoxel;

typedef struct PbrtMediumProps {
    SampledSpectrum sigma_a;
    SampledSpectrum sigma_s;
    SampledSpectrum Le;
    Float             g;
} PbrtMediumProps;

/* Apply this normalized event weight to the path only after division.
 * Multiplying the path first can underflow even for a unit ratio. */
PBRT_INLINE SampledSpectrum pbrt_medium_weight(SampledSpectrum T, SampledSpectrum sigma,
                                              Float pdf) {
    return (T * sigma) / spec_splat(pdf);
}

/* Borrow the immutable grid and cache the scaled coefficients. Copying
 * the grid descriptor is safe when the medium store moves its elements. */
typedef struct PbrtNvdbTracking {
    const CNanoVdbGrid *density;
    PbrtMajorantGrid grid;
    Mat4 medium_from_render;
    Float sigma_a, sigma_s;
} PbrtNvdbTracking;

typedef struct PbrtMedium {
    PbrtMediumKind   kind;
    Transform        render_from_medium;
    Bounds3f         bounds;
    PbrtSpecParam    sigma_a;
    PbrtSpecParam    sigma_s;
    PbrtSpecParam    Le;
    Float              sigma_scale;
    Float              le_scale;
    Float              g;
    Float              temperature_offset;
    Float              temperature_scale;
    bool             is_emissive;
    bool             is_achromatic;
    Float              sigma_a_achrom;     /* Unscaled sigma_a when is_achromatic */
    Float              sigma_s_achrom;     /* Unscaled sigma_s when is_achromatic */

    PbrtMajorantGrid majorant_grid;

    /* Grid dimensions (for UNIFORM_GRID and RGB_GRID) */
    i32              nx, ny, nz;

    /* UNIFORM_GRID storage */
    Float             *density_grid;       /* nx * ny * nz */
    Float             *temperature_grid;   /* optional nx * ny * nz */
    Float             *le_scale_grid;      /* optional le_nx * le_ny * le_nz */
    i32              le_nx, le_ny, le_nz;

    /* NANOVDB storage */
    PbrtNvdbTracking tracking;
    CNanoVdbGrid    *nvdb_density;
    CNanoVdbGrid    *nvdb_temperature;   /* optional */
    bool             owns_nvdb_density;
    bool             owns_nvdb_temperature;

    /* RGB_GRID storage (pre-baked RGBSigmoidPoly + scale per voxel) */
    const RGBColorSpace *rgb_cs;
    PbrtBakedRGBVoxel   *rgb_sigma_a;    /* optional nx * ny * nz */
    PbrtBakedRGBVoxel   *rgb_sigma_s;    /* optional nx * ny * nz */
    PbrtBakedRGBVoxel   *rgb_le;         /* optional nx * ny * nz */

    /* Procedural cloud parameters in medium space. */
    Float            cloud_density, cloud_wispiness, cloud_frequency;
} PbrtMedium;

/* Measured subsurface scattering preset lookup (47 pbrt-v4 presets) */
bool pbrt_medium_get_scattering_preset(const char *name, PbrtSpecParam *out_sigma_a,
                                       PbrtSpecParam *out_sigma_s);

/* Constructors & Destructor */
void pbrt_medium_init_homogeneous(PbrtMedium *m, PbrtSpecParam sigma_a, PbrtSpecParam sigma_s,
                                  Float sigma_scale, PbrtSpecParam Le, Float le_scale, Float g);

void pbrt_medium_init_cloud(PbrtMedium *m, Transform render_from_medium, Bounds3f bounds,
                            PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float g,
                            Float density, Float wispiness, Float frequency);

/* Copies input grid arrays into owned buffers and builds MajorantGrid.
 * Optional pointers (temperature, le_scale_grid) may be nullptr.
 * maj_res == 0 uses default 16 (matching pbrt-v4 GridMedium). */
void pbrt_medium_init_uniform_grid(PbrtMedium *m, Transform render_from_medium, Bounds3f bounds,
                                   PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float sigma_scale,
                                   Float g, i32 nx, i32 ny, i32 nz, const Float *density,
                                   const Float *temperature, Float temp_offset, Float temp_scale,
                                   PbrtSpecParam Le, const Float *le_scale_grid,
                                   i32 le_nx, i32 le_ny, i32 le_nz, Float le_scale,
                                   i32 maj_res);

/* Initializes NanoVDBMedium from loaded CNanoVdbGrid handles and builds 64^3 MajorantGrid
 * via c_nanovdb_build_majorant. */
bool pbrt_medium_init_nanovdb(PbrtMedium *m, Transform render_from_medium,
                              CNanoVdbGrid *density_grid, bool owns_density,
                              CNanoVdbGrid *temperature_grid, bool owns_temperature,
                              PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float sigma_scale,
                              Float g, Float le_scale, Float temp_offset, Float temp_scale);

/* Convenience loader directly from .nvdb file path. */
bool pbrt_medium_init_nanovdb_file(PbrtMedium *m, Transform render_from_medium,
                                   const char *filename, const char *density_name,
                                   const char *temperature_name,
                                   PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float sigma_scale,
                                   Float g, Float le_scale, Float temp_offset, Float temp_scale);

/* Initializes RGBGridMedium from optional Vec3f RGB arrays (pre-bakes RGBSigmoidPoly voxels
 * and builds MajorantGrid). */
void pbrt_medium_init_rgb_grid(PbrtMedium *m, Transform render_from_medium, Bounds3f bounds,
                               const RGBColorSpace *cs, i32 nx, i32 ny, i32 nz,
                               const Vec3f *sigma_a_rgb, const Vec3f *sigma_s_rgb, Float sigma_scale,
                               const Vec3f *le_rgb, Float le_scale, Float g, i32 maj_res);

void pbrt_medium_destroy(PbrtMedium *m);

/* Medium Queries */
PBRT_INLINE bool pbrt_medium_is_emissive(const PbrtMedium *m) {
    return m && m->is_emissive;
}

PbrtMediumProps pbrt_medium_sample_point(const PbrtMedium *m, Vec3f p,
                                         const SampledWavelengths *swl);

void pbrt_medium_sample_ray(const PbrtMedium *m, Ray ray, Float t_max,
                            const SampledWavelengths *swl, PbrtRayMajIter *out_iter);

/* Generic Ratio/Delta Tracking Majorant Loop with #535 NaN/zero guards.
 * Callback returns true to continue marching along the ray, false to terminate early. */
typedef bool (*PbrtSampleTMajCb)(Vec3f p, PbrtMediumProps mp,
                                 SampledSpectrum sigma_maj,
                                 SampledSpectrum T_maj,
                                 void *ctx);

SampledSpectrum pbrt_sample_t_maj(const PbrtMedium *m, Ray ray, Float t_max,
                                  Float u, PbrtRNG *rng,
                                  const SampledWavelengths *swl,
                                  PbrtSampleTMajCb cb, void *ctx);

typedef enum PbrtNvdbStepStatus : i32 {
    PBRT_NVDB_STEP_ESCAPED = 0,
    PBRT_NVDB_STEP_TERMINATED = 1,
    PBRT_NVDB_STEP_SCATTERED = 2
} PbrtNvdbStepStatus;

/* Callback-free NanoVDB tracking loops bit-exact to pbrt_sample_t_maj + volpath callbacks. */
SampledSpectrum pbrt_nvdb_sample_t_maj_shadow(const PbrtMedium *m, Ray ray, Float t_max,
                                              Float u, PbrtRNG *rng,
                                              const SampledWavelengths *swl,
                                              CNanoVdbAccessor *acc_d_cache,
                                              SampledSpectrum *io_T_ray,
                                              SampledSpectrum *io_r_l,
                                              SampledSpectrum *io_r_u);

PbrtNvdbStepStatus pbrt_nvdb_sample_t_maj_volpath(const PbrtMedium *m, Ray ray, Float t_max,
                                                  Float u, PbrtRNG *rng,
                                                  const SampledWavelengths *swl,
                                                  CNanoVdbAccessor *acc_d_cache,
                                                  CNanoVdbAccessor *acc_t_cache,
                                                  i32 depth, i32 max_depth,
                                                  SampledSpectrum *io_L,
                                                  SampledSpectrum *io_beta,
                                                  SampledSpectrum *io_r_u,
                                                  SampledSpectrum *io_r_l,
                                                  SampledSpectrum *out_T_maj,
                                                  Vec3f *out_p_scatter,
                                                  SampledSpectrum *out_sigma_s,
                                                  Float *out_g);

// Update a BDPT/MLT connection on ray[0,1]. Divide by avg(inv_w) only
// after the last segment. False means the entire contribution is zero.
bool pbrt_medium_accumulate_tr(const PbrtMedium *m, Ray ray, PbrtRNG *rng,
                               const SampledWavelengths *swl, SampledSpectrum *tr,
                               SampledSpectrum *inv_w);

/* #535-safe ratio-tracking transmittance estimator over [0, t_max] (with Russian roulette). */
SampledSpectrum pbrt_medium_tr_ratio(const PbrtMedium *m, Ray ray, Float t_max,
                                     PbrtRNG *rng, const SampledWavelengths *swl);

typedef struct PbrtTrackingRay {
    Vec3f o, d;
    Float t_max, inv_length;
} PbrtTrackingRay;

typedef struct PbrtTrackingHit {
    Float t, rl_scale;
    Vec3f p;
    i64 interactions;
} PbrtTrackingHit;

/* The collision point also seeds direct lighting. Divide each component,
 * rescaling first only if a finite direction lost its length when squared. */
PBRT_INLINE PbrtTrackingRay pbrt_tracking_ray(Ray r, Float t_max) {
    if (!(t_max >= 0)) return (PbrtTrackingRay){};
    Float len2 = v3_len_sq(r.d), scale = 1;
    if (len2 < PBRT_MIN_NORMAL || cf_isinf(len2)) {
        scale = v3_max_comp(v3_abs(r.d));
        if (!(scale > 0) || !cf_isfinite(scale)) return (PbrtTrackingRay){};
        r.d = v3_div(r.d, scale);
        t_max *= scale;
        len2 = v3_len_sq(r.d);
    }
    if (!(len2 > 0)) return (PbrtTrackingRay){};
    Float len = cf_sqrt(len2);
    return (PbrtTrackingRay){ r.o, v3_div(r.d, len), t_max * len,
                              (PBRT_F(1.0) / len) / scale };
}

/* Normalized segment, initialized density accessor, disjoint RNG and result. */
i32 pbrt_nvdb_delta(const PbrtNvdbTracking *tr, const PbrtTrackingRay *ray,
                    Float u, PbrtRNG *restrict rng, CNanoVdbAccessor *restrict acc,
                    PbrtTrackingHit *restrict hit);
void pbrt_nvdb_ratio(const PbrtNvdbTracking *tr, const PbrtTrackingRay *ray,
                     PbrtRNG *restrict rng, CNanoVdbAccessor *restrict acc,
                     SampledSpectrum *io_Tr, const SampledSpectrum *io_r_l,
                     SampledSpectrum *io_r_u);

/* Achromatic NanoVDB tracking shares the DDA with spectral tracking.
 * Returns true if handled (updates *io_Tr and optional *io_r_u in place; *io_r_l is invariant),
 * or false if caller should fall back to generic pbrt_sample_t_maj. */
bool pbrt_medium_nvdb_ratio_track_achrom_acc(const PbrtMedium *m, Ray ray, Float t_max,
                                             PbrtRNG *rng,
                                             CNanoVdbAccessor *acc_d_cache,
                                             SampledSpectrum *io_Tr,
                                             SampledSpectrum *io_r_l,
                                             SampledSpectrum *io_r_u);
bool pbrt_medium_nvdb_ratio_track_achrom(const PbrtMedium *m, Ray ray, Float t_max,
                                         PbrtRNG *rng,
                                         SampledSpectrum *io_Tr,
                                         SampledSpectrum *io_r_l,
                                         SampledSpectrum *io_r_u);

/* Preserve the actual collision point and each MIS update in the integrators.
 * Returns: -1 = not eligible (fallback), 0 = unscattered,
 *           1 = scattered (hit->p), 2 = absorbed/terminated. */
i32  pbrt_medium_nvdb_delta_track_achrom_acc(const PbrtMedium *m, Ray ray, Float t_max,
                                             Float u_init, PbrtRNG *rng,
                                             CNanoVdbAccessor *acc_d_cache,
                                             CNanoVdbAccessor *acc_t_cache,
                                             PbrtBlackbodyCache *bb_cache,
                                             const SampledWavelengths *swl,
                                             bool allow_emit, bool wavefront,
                                             SampledSpectrum beta, SampledSpectrum r_u,
                                             SampledSpectrum *io_r_l, SampledSpectrum *io_L,
                                             PbrtTrackingHit *hit);
i32  pbrt_medium_nvdb_delta_track_achrom(const PbrtMedium *m, Ray ray, Float t_max,
                                         Float u_init, PbrtRNG *rng,
                                         const SampledWavelengths *swl,
                                         bool allow_emit,
                                         SampledSpectrum beta,
                                         Float inv_ru_avg,
                                         SampledSpectrum *io_L,
                                         Float *out_t,
                                         Float *out_rl_scale,
                                         Float *out_g);

/* ============================================================================
 * 4. PbrtMediumStore (Indexed Scene Medium Container)
 * ============================================================================ */

typedef struct PbrtMediumStore {
    PbrtMedium *items;
    i32         count;
    i32         cap;
} PbrtMediumStore;

void        pbrt_medium_store_init(PbrtMediumStore *s);
void        pbrt_medium_store_destroy(PbrtMediumStore *s);
i32         pbrt_medium_store_add(PbrtMediumStore *s, PbrtMedium m);
PbrtMedium *pbrt_medium_store_get(PbrtMediumStore *s, i32 id);
const PbrtMedium *pbrt_medium_store_get_const(const PbrtMediumStore *s, i32 id);

#endif /* PBRT_GEO_MEDIA_H */
