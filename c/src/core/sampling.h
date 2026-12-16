/*
 * core/sampling.h — Sampling Primitives, Splines, Distributions & Low-Discrepancy Samplers
 * Zero-CRT freestanding C23 with #571 zero-weight guards and #embed LUT samplers.
 */
#ifndef PBRT_CORE_SAMPLING_H
#define PBRT_CORE_SAMPLING_H

#include "core/vecmath.h"
#include "data/tables.h"

/* ============================================================================
 * Linear & Bilinear Sampling with Exact #571 Zero-Weight Guards
 * ============================================================================ */

PBRT_INLINE f32 pbrt_linear_pdf(f32 x, f32 a, f32 b) {
    if (x < 0.0f || x > 1.0f) return 0.0f;
    f32 ab = a + b;
    if (ab <= 0.0f) return 1.0f;
    return 2.0f * f32_lerp(x, a, b) / ab;
}

PBRT_INLINE f32 pbrt_sample_linear(f32 u, f32 a, f32 b) {
    f32 ab = a + b;
    if (ab <= 0.0f) return f32_min(u, PBRT_ONE_MINUS_EPS);
    if (u == 0.0f && a == 0.0f) return 0.0f;
    f32 den = a + c_safe_sqrtf(f32_lerp(u, a * a, b * b));
    if (den <= 0.0f) return f32_min(u, PBRT_ONE_MINUS_EPS);
    return f32_min(u * ab / den, PBRT_ONE_MINUS_EPS);
}

PBRT_INLINE f32 pbrt_invert_linear_sample(f32 x, f32 a, f32 b) {
    f32 ab = a + b;
    if (ab <= 0.0f) return x;
    return x * (a * (2.0f - x) + b * x) / ab;
}

PBRT_INLINE f32 pbrt_bilinear_pdf(Vec2f p, const f32 w[4]) {
    if (p.x < 0.0f || p.x > 1.0f || p.y < 0.0f || p.y > 1.0f) return 0.0f;
    f32 wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= 0.0f) return 1.0f;
    f32 val = (1.0f - p.x) * (1.0f - p.y) * w[0] + p.x * (1.0f - p.y) * w[1] +
              (1.0f - p.x) * p.y * w[2] + p.x * p.y * w[3];
    return 4.0f * val / wsum;
}

PBRT_INLINE Vec2f pbrt_sample_bilinear(Vec2f u, const f32 w[4]) {
    f32 wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= 0.0f)
        return (Vec2f){ f32_min(u.x, PBRT_ONE_MINUS_EPS), f32_min(u.y, PBRT_ONE_MINUS_EPS) };
    Vec2f p;
    p.y = pbrt_sample_linear(u.y, w[0] + w[1], w[2] + w[3]);
    p.x = pbrt_sample_linear(u.x, f32_lerp(p.y, w[0], w[2]), f32_lerp(p.y, w[1], w[3]));
    return p;
}

PBRT_INLINE Vec2f pbrt_invert_bilinear_sample(Vec2f p, const f32 w[4]) {
    f32 wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= 0.0f) return p;
    return (Vec2f){
        pbrt_invert_linear_sample(p.x, f32_lerp(p.y, w[0], w[2]), f32_lerp(p.y, w[1], w[3])),
        pbrt_invert_linear_sample(p.y, w[0] + w[1], w[2] + w[3])
    };
}

/* ============================================================================
 * MIS Heuristics & Geometric / Analytic Distributions
 * ============================================================================ */

PBRT_INLINE f32 pbrt_balance_heuristic(i32 nf, f32 f_pdf, i32 ng, f32 g_pdf) {
    f32 num = (f32)nf * f_pdf;
    f32 den = num + (f32)ng * g_pdf;
    return den > 0.0f ? (num / den) : 0.0f;
}

PBRT_INLINE f32 pbrt_power_heuristic(i32 nf, f32 f_pdf, i32 ng, f32 g_pdf) {
    f32 f = (f32)nf * f_pdf;
    f32 g = (f32)ng * g_pdf;
    f32 f2 = f * f;
    f32 den = f2 + g * g;
    if (c_isinff(f2)) return 1.0f;
    return den > 0.0f ? (f2 / den) : 0.0f;
}

PBRT_INLINE Vec2f pbrt_sample_uniform_disk_polar(Vec2f u) {
    f32 r = c_sqrtf(u.x);
    f32 theta = 2.0f * PBRT_PI * u.y;
    f32 s, c;
    c_fast_sincosf(theta, &s, &c);
    return (Vec2f){ r * c, r * s };
}

PBRT_INLINE Vec2f pbrt_sample_uniform_disk_concentric(Vec2f u) {
    Vec2f uo = (Vec2f){ 2.0f * u.x - 1.0f, 2.0f * u.y - 1.0f };
    if (uo.x == 0.0f && uo.y == 0.0f) return (Vec2f){ 0.0f, 0.0f };
    f32 theta, r;
    if (c_fabsf(uo.x) > c_fabsf(uo.y)) {
        r = uo.x;
        theta = PBRT_PI_OVER_4 * (uo.y / uo.x);
    } else {
        r = uo.y;
        theta = PBRT_PI_OVER_2 - PBRT_PI_OVER_4 * (uo.x / uo.y);
    }
    f32 s, c;
    c_fast_sincosf(theta, &s, &c);
    return (Vec2f){ r * c, r * s };
}

PBRT_INLINE Vec3f pbrt_sample_uniform_hemisphere(Vec2f u) {
    f32 z = u.x;
    f32 r = c_safe_sqrtf(1.0f - z * z);
    f32 phi = 2.0f * PBRT_PI * u.y;
    f32 s, c;
    c_fast_sincosf(phi, &s, &c);
    return (Vec3f){ r * c, r * s, z };
}

PBRT_INLINE f32 pbrt_uniform_hemisphere_pdf(void) { return PBRT_INV_2PI; }

PBRT_INLINE Vec3f pbrt_sample_cosine_hemisphere(Vec2f u) {
    Vec2f d = pbrt_sample_uniform_disk_concentric(u);
    f32 z = c_safe_sqrtf(1.0f - d.x * d.x - d.y * d.y);
    return (Vec3f){ d.x, d.y, z };
}

PBRT_INLINE f32 pbrt_cosine_hemisphere_pdf(f32 cos_theta) {
    return cos_theta * PBRT_INV_PI;
}

PBRT_INLINE Vec3f pbrt_sample_uniform_sphere(Vec2f u) {
    f32 z = 1.0f - 2.0f * u.x;
    f32 r = c_safe_sqrtf(1.0f - z * z);
    f32 phi = 2.0f * PBRT_PI * u.y;
    f32 s, c;
    c_fast_sincosf(phi, &s, &c);
    return (Vec3f){ r * c, r * s, z };
}

PBRT_INLINE f32 pbrt_uniform_sphere_pdf(void) { return PBRT_INV_4PI; }

PBRT_INLINE Vec3f pbrt_sample_uniform_cone(Vec2f u, f32 cos_theta_max) {
    f32 cos_theta = (1.0f - u.x) + u.x * cos_theta_max;
    f32 sin_theta = c_safe_sqrtf(1.0f - cos_theta * cos_theta);
    f32 phi = u.y * 2.0f * PBRT_PI;
    return pbrt_spherical_direction(sin_theta, cos_theta, phi);
}

PBRT_INLINE f32 pbrt_uniform_cone_pdf(f32 cos_theta_max) {
    return 1.0f / (2.0f * PBRT_PI * (1.0f - cos_theta_max));
}

PBRT_INLINE Vec3f pbrt_sample_uniform_triangle(Vec2f u) {
    f32 b0, b1;
    if (u.x < u.y) {
        b0 = u.x * 0.5f;
        b1 = u.y - b0;
    } else {
        b1 = u.y * 0.5f;
        b0 = u.x - b1;
    }
    return (Vec3f){ b0, b1, 1.0f - b0 - b1 };
}

PBRT_INLINE f32 pbrt_sample_exponential(f32 u, f32 a) {
    return -c_logf(1.0f - f32_min(u, PBRT_ONE_MINUS_EPS)) / a;
}

PBRT_INLINE f32 pbrt_exponential_pdf(f32 x, f32 a) {
    return a * c_expf(-a * x);
}

PBRT_INLINE f32 pbrt_logistic_pdf(f32 x, f32 s) {
    x = c_fabsf(x);
    f32 e = c_expf(-x / s);
    return e / (s * f32_sqr(1.0f + e));
}

PBRT_INLINE f32 pbrt_sample_logistic(f32 u, f32 s) {
    return -s * c_logf(1.0f / u - 1.0f);
}

PBRT_INLINE f32 pbrt_invert_logistic_sample(f32 x, f32 s) {
    return 1.0f / (1.0f + c_expf(-x / s));
}

PBRT_INLINE f32 pbrt_trimmed_logistic_pdf(f32 x, f32 s, f32 a, f32 b) {
    if (x < a || x > b) return 0.0f;
    f32 pa = pbrt_invert_logistic_sample(a, s);
    f32 pb = pbrt_invert_logistic_sample(b, s);
    return pbrt_logistic_pdf(x, s) / (pb - pa);
}

PBRT_INLINE f32 pbrt_sample_trimmed_logistic(f32 u, f32 s, f32 a, f32 b) {
    f32 pa = pbrt_invert_logistic_sample(a, s);
    f32 pb = pbrt_invert_logistic_sample(b, s);
    f32 uu = f32_lerp(u, pa, pb);
    f32 x = pbrt_sample_logistic(uu, s);
    return f32_clamp(x, a, b);
}

PBRT_INLINE f32 pbrt_hg_p(f32 cos_theta, f32 g) {
    f32 denom = 1.0f + g * g + 2.0f * g * cos_theta;
    return PBRT_INV_4PI * (1.0f - g * g) / (denom * c_safe_sqrtf(denom));
}

PBRT_INLINE Vec3f pbrt_sample_hg(Vec3f wo, f32 g, Vec2f u, f32 *pdf) {
    g = f32_clamp(g, -0.99f, 0.99f);
    f32 cos_theta;
    if (c_fabsf(g) < 1e-3f) {
        cos_theta = 1.0f - 2.0f * u.x;
    } else {
        f32 sq = (1.0f - g * g) / (1.0f + g - 2.0f * g * u.x);
        cos_theta = -1.0f / (2.0f * g) * (1.0f + g * g - sq * sq);
    }
    f32 sin_theta = c_safe_sqrtf(1.0f - cos_theta * cos_theta);
    f32 phi = 2.0f * PBRT_PI * u.y;
    Frame frame = frame_from_z(wo);
    Vec3f wi = frame_from_local(frame, pbrt_spherical_direction(sin_theta, cos_theta, phi));
    if (pdf) *pdf = pbrt_hg_p(cos_theta, g);
    return wi;
}

i32 pbrt_sample_discrete(const f32 *weights, i32 n, f32 u, f32 *pmf, f32 *u_remapped);

/* ============================================================================
 * Catmull-Rom Splines (Exact pbrt-v4)
 * ============================================================================ */

bool pbrt_catmull_rom_weights(const f32 *nodes, i32 n, f32 x, i32 *offset, f32 weights[4]);
f32  pbrt_catmull_rom_eval(const f32 *nodes, const f32 *values, i32 n, f32 x);
f32  pbrt_integrate_catmull_rom(const f32 *nodes, const f32 *f, i32 n, f32 *cdf);
f32  pbrt_invert_catmull_rom(const f32 *nodes, const f32 *f, i32 n, f32 u);
f32  pbrt_sample_catmull_rom(const f32 *nodes, const f32 *f, const f32 *cdf, i32 n,
                             f32 u, f32 *fval, f32 *pdf);
f32  pbrt_sample_catmull_rom_2d(const f32 *nodes1, i32 n1, const f32 *nodes2, i32 n2,
                                const f32 *values, const f32 *cdf, f32 alpha, f32 u,
                                f32 *fval, f32 *pdf);

/* ============================================================================
 * PiecewiseConstant1D, PiecewiseConstant2D, AliasTable, PiecewiseLinear2D
 * ============================================================================ */

typedef struct PiecewiseConstant1D {
    f32 *func;
    f32 *cdf;
    u16 *cdf_lut;
    i32  n;
    f32  min_val;
    f32  max_val;
    f32  func_int;
    f32  inv_func_int;
    f32  inv_n;
} PiecewiseConstant1D;

void pbrt_pc1d_init(PiecewiseConstant1D *d, const f32 *f, i32 n, f32 min_val, f32 max_val);
void pbrt_pc1d_destroy(PiecewiseConstant1D *d);
f32  pbrt_pc1d_sample(const PiecewiseConstant1D *d, f32 u, f32 *pdf, i32 *offset);
f32  pbrt_pc1d_pdf(const PiecewiseConstant1D *d, f32 x);
bool pbrt_pc1d_invert(const PiecewiseConstant1D *d, f32 x, f32 *u_out);

typedef struct PiecewiseConstant2D {
    Bounds2f             domain;
    i32                  nu, nv;
    PiecewiseConstant1D *p_cond_v;
    PiecewiseConstant1D  p_marginal;
} PiecewiseConstant2D;

void  pbrt_pc2d_init(PiecewiseConstant2D *d, const f32 *data, i32 nu, i32 nv, Bounds2f domain);
void  pbrt_pc2d_destroy(PiecewiseConstant2D *d);
Vec2f pbrt_pc2d_sample(const PiecewiseConstant2D *d, Vec2f u, f32 *pdf, Point2i *offset);
f32   pbrt_pc2d_pdf(const PiecewiseConstant2D *d, Vec2f p);
bool  pbrt_pc2d_invert(const PiecewiseConstant2D *d, Vec2f p, Vec2f *u_out);

typedef struct AliasBin {
    f32 q;
    f32 p;
    i32 alias;
} AliasBin;

typedef struct AliasTable {
    AliasBin *bins;
    i32       n;
} AliasTable;

void pbrt_alias_init(AliasTable *t, const f32 *weights, i32 n);
void pbrt_alias_destroy(AliasTable *t);
i32  pbrt_alias_sample(const AliasTable *t, f32 u, f32 *pmf, f32 *u_remapped);
PBRT_INLINE f32 pbrt_alias_pmf(const AliasTable *t, i32 idx) {
    return (idx >= 0 && idx < t->n) ? t->bins[idx].p : 0.0f;
}

/* Conditional 2D Piecewise Linear Distribution (dim = 0..3, for MeasuredBxDF RGL) */
typedef struct PLSample {
    Vec2f p;
    f32   pdf;
} PLSample;

typedef struct PiecewiseLinear2D {
    i32   dim;
    i32   size_x, size_y;
    Vec2f patch_size;
    Vec2f inv_patch_size;
    u32   param_size[3];
    u32   param_strides[3];
    f32  *param_values[3];
    f32  *data;
    f32  *marginal_cdf;
    f32  *conditional_cdf;
} PiecewiseLinear2D;

/* Measured VNDF, luminance and spectral tables share the first two axes.
 * Prepare once on the 2D parameter grid, then reuse at all four wavelengths. */
typedef struct PL2DAngles {
    u32 offset;
    f32 weights[4];
} PL2DAngles;

PL2DAngles pbrt_pl2d_angles(const PiecewiseLinear2D *pl, f32 phi, f32 theta);
f32      pbrt_pl2d_eval2(const PiecewiseLinear2D *pl, Vec2f pos, const PL2DAngles *angles);
PLSample pbrt_pl2d_sample2(const PiecewiseLinear2D *pl, Vec2f u, const PL2DAngles *angles);
PLSample pbrt_pl2d_invert2(const PiecewiseLinear2D *pl, Vec2f sample, const PL2DAngles *angles);
f32x4    pbrt_pl2d_eval_spectra(const PiecewiseLinear2D *pl, Vec2f pos,
                                const PL2DAngles *angles, f32x4 lambda);

void     pbrt_pl2d_init(PiecewiseLinear2D *pl, const f32 *data, i32 x_size, i32 y_size,
                        i32 dim, const i32 *param_res, const f32 *const *param_values,
                        bool normalize, bool build_cdf);
void     pbrt_pl2d_destroy(PiecewiseLinear2D *pl);
f32      pbrt_pl2d_eval(const PiecewiseLinear2D *pl, Vec2f pos, const f32 *params);
PLSample pbrt_pl2d_sample(const PiecewiseLinear2D *pl, Vec2f u, const f32 *params);
PLSample pbrt_pl2d_invert(const PiecewiseLinear2D *pl, Vec2f sample, const f32 *params);

/* ============================================================================
 * Low-Discrepancy Primitives & Unified PbrtSampler
 * ============================================================================ */

typedef enum PbrtRandomizeStrategy {
    PBRT_RAND_NONE = 0,
    PBRT_RAND_PERMUTE_DIGITS = 1,
    PBRT_RAND_FAST_OWEN = 2,
    PBRT_RAND_OWEN = 3
} PbrtRandomizeStrategy;

typedef enum PbrtSamplerKind {
    PBRT_SAMPLER_ZSOBOL = 0,
    PBRT_SAMPLER_INDEPENDENT = 1,
    PBRT_SAMPLER_HALTON = 2,
    PBRT_SAMPLER_SOBOL = 3,
    PBRT_SAMPLER_PADDED_SOBOL = 4,
    PBRT_SAMPLER_PMJ02BN = 5,
    PBRT_SAMPLER_STRATIFIED = 6
} PbrtSamplerKind;

#define PBRT_MAX_HALTON_RESOLUTION 128
#define PBRT_PRIME_TABLE_SIZE      1000
#define PBRT_SOBOL_DIMENSIONS      1024
#define PBRT_SOBOL_MATRIX_SIZE     52
#define PBRT_PMJ02BN_SETS          5
#define PBRT_PMJ02BN_SAMPLES       65536
#define PBRT_BLUENOISE_RES         128
#define PBRT_BLUENOISE_COUNT       48

f32  pbrt_radical_inverse(i32 base_index, u64 a);
u64  pbrt_inverse_radical_inverse(u64 inverse, i32 base, i32 n_digits);
f32  pbrt_owen_scrambled_radical_inverse(i32 base_index, u64 a, u32 hash);
u32  pbrt_fast_owen_scramble(u32 v, u32 seed);
u32  pbrt_owen_scramble(u32 v, u32 seed);
f32  pbrt_sobol_sample(i64 a, i32 dimension, PbrtRandomizeStrategy strategy, u32 hash);
u64  pbrt_sobol_interval_to_index(u32 log2_scale, u64 frame, Point2i p);
Vec2f pbrt_get_pmj02bn_sample(i32 set_index, i32 sample_index);
f32  pbrt_blue_noise(i32 texture_index, Point2i p);

typedef struct PbrtDigitPermTable {
    i32  seed;
    i32  offsets[PBRT_PRIME_TABLE_SIZE];
    i32  n_digits[PBRT_PRIME_TABLE_SIZE];
    u64  div_mult[PBRT_PRIME_TABLE_SIZE];
    u8   div_shift[PBRT_PRIME_TABLE_SIZE];
    u8   tail_safe[PBRT_PRIME_TABLE_SIZE];
    f32  inv_base_n[PBRT_PRIME_TABLE_SIZE];
    i32  tail_offsets[PBRT_PRIME_TABLE_SIZE];
    u16 *perms;
    u64 *base_pow_rem;
    u64 *zero_tail;
} PbrtDigitPermTable;

typedef struct PbrtSampler {
    PbrtSamplerKind       kind;
    PbrtRandomizeStrategy randomize;
    i32                   spp;
    i32                   seed;
    Point2i               full_res;

    /* Per-pixel-sample mutable state */
    Point2i               pixel;
    i32                   sample_index;
    i32                   dimension;
    PbrtRNG               rng;

    /* Halton precomputed CRT state */
    Point2i               base_scales;
    Point2i               base_exponents;
    i32                   mult_inverse[2];
    i64                   halton_index;
    const PbrtDigitPermTable *digit_perms;
    bool                  owns_digit_perms;

    /* Sobol / ZSobol state */
    i32                   sobol_scale;
    i32                   sobol_log2_scale;
    i64                   sobol_index;
    i32                   sobol_n_bits;
    i32                   sobol_block;
    u32                   sobol_values[8];
    u8                    sobol_bits[PBRT_SOBOL_MATRIX_SIZE];
    i32                   zsobol_log2_spp;
    i32                   zsobol_n_base4_digits;
    u64                   zsobol_morton;

    /* Per-pixel cached Morton / Halton / RNG hash & ZSobol active-digit metadata */
    Point2i               cached_pixel;
    u64                   cached_pixel_meta;
    u64                   cached_zsobol_shifted;
    i32                   zsobol_n_active;
    i32                   zsobol_first_zero_shift;
    bool                  zsobol_has_zero_top;
    u64                   zsobol_zero_fill_mask;

    /* Stratified state */
    i32                   strat_x, strat_y;
    bool                  strat_jitter;

    /* PMJ02BN sorted pixel samples */
    i32                   pmj_tile_size;
    Vec2f                *pmj_pixel_samples;
    bool                  owns_pmj_samples;
} PbrtSampler;

void  pbrt_sampler_init(PbrtSampler *s, PbrtSamplerKind kind, i32 spp, Point2i full_res,
                        PbrtRandomizeStrategy randomize, i32 seed);
void  pbrt_sampler_init_stratified(PbrtSampler *s, i32 x_samples, i32 y_samples,
                                   bool jitter, i32 seed);
void  pbrt_sampler_clone(PbrtSampler *dst, const PbrtSampler *src);
void  pbrt_sampler_destroy(PbrtSampler *s);
void  pbrt_sampler_start_pixel(PbrtSampler *s, Point2i p, i32 sample_index, i32 dim);
f32   pbrt_sampler_get_1d(PbrtSampler *s);
Vec2f pbrt_sampler_get_2d(PbrtSampler *s);
Vec2f pbrt_sampler_get_pixel_2d(PbrtSampler *s);

#endif /* PBRT_CORE_SAMPLING_H */
