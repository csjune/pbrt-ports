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

PBRT_INLINE Float pbrt_linear_pdf(Float x, Float a, Float b) {
    if (x < PBRT_F(0.0) || x > PBRT_F(1.0)) return PBRT_F(0.0);
    Float ab = a + b;
    if (ab <= PBRT_F(0.0)) return PBRT_F(1.0);
    return PBRT_F(2.0) * cf_lerp(x, a, b) / ab;
}

PBRT_INLINE Float pbrt_sample_linear(Float u, Float a, Float b) {
    Float ab = a + b;
    if (ab <= PBRT_F(0.0)) return cf_min(u, PBRT_ONE_MINUS_EPS);
    if (u == PBRT_F(0.0) && a == PBRT_F(0.0)) return PBRT_F(0.0);
    Float den = a + cf_safe_sqrt(cf_lerp(u, a * a, b * b));
    if (den <= PBRT_F(0.0)) return cf_min(u, PBRT_ONE_MINUS_EPS);
    return cf_min(u * ab / den, PBRT_ONE_MINUS_EPS);
}

PBRT_INLINE Float pbrt_invert_linear_sample(Float x, Float a, Float b) {
    Float ab = a + b;
    if (ab <= PBRT_F(0.0)) return x;
    return x * (a * (PBRT_F(2.0) - x) + b * x) / ab;
}

PBRT_INLINE Float pbrt_bilinear_pdf(Vec2f p, const Float w[4]) {
    if (p.x < PBRT_F(0.0) || p.x > PBRT_F(1.0) || p.y < PBRT_F(0.0) || p.y > PBRT_F(1.0)) return PBRT_F(0.0);
    Float wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= PBRT_F(0.0)) return PBRT_F(1.0);
    Float val = (PBRT_F(1.0) - p.x) * (PBRT_F(1.0) - p.y) * w[0] + p.x * (PBRT_F(1.0) - p.y) * w[1] +
              (PBRT_F(1.0) - p.x) * p.y * w[2] + p.x * p.y * w[3];
    return PBRT_F(4.0) * val / wsum;
}

PBRT_INLINE Vec2f pbrt_sample_bilinear(Vec2f u, const Float w[4]) {
    Float wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= PBRT_F(0.0))
        return (Vec2f){ cf_min(u.x, PBRT_ONE_MINUS_EPS), cf_min(u.y, PBRT_ONE_MINUS_EPS) };
    Vec2f p;
    p.y = pbrt_sample_linear(u.y, w[0] + w[1], w[2] + w[3]);
    p.x = pbrt_sample_linear(u.x, cf_lerp(p.y, w[0], w[2]), cf_lerp(p.y, w[1], w[3]));
    return p;
}

PBRT_INLINE Vec2f pbrt_invert_bilinear_sample(Vec2f p, const Float w[4]) {
    Float wsum = w[0] + w[1] + w[2] + w[3];
    if (wsum <= PBRT_F(0.0)) return p;
    return (Vec2f){
        pbrt_invert_linear_sample(p.x, cf_lerp(p.y, w[0], w[2]), cf_lerp(p.y, w[1], w[3])),
        pbrt_invert_linear_sample(p.y, w[0] + w[1], w[2] + w[3])
    };
}

/* ============================================================================
 * MIS Heuristics & Geometric / Analytic Distributions
 * ============================================================================ */

PBRT_INLINE Float pbrt_balance_heuristic(i32 nf, Float f_pdf, i32 ng, Float g_pdf) {
    Float num = (Float)nf * f_pdf;
    Float den = num + (Float)ng * g_pdf;
    return den > PBRT_F(0.0) ? (num / den) : PBRT_F(0.0);
}

PBRT_INLINE Float pbrt_power_heuristic(i32 nf, Float f_pdf, i32 ng, Float g_pdf) {
    Float f = (Float)nf * f_pdf;
    Float g = (Float)ng * g_pdf;
    Float f2 = f * f;
    Float den = f2 + g * g;
    if (cf_isinf(f2)) return PBRT_F(1.0);
    return den > PBRT_F(0.0) ? (f2 / den) : PBRT_F(0.0);
}

// Azimuths here lie within one turn. Match the CPU reference's
// single-precision libm rounding, including the residual at the disk rim.
// Coefficients: Arm optimized-routines math/sincosf_data.c (MIT, see
// c/LICENSES/Arm-optimized-routines.txt). No large-angle reducer is needed.
PBRT_INLINE Vec2f pbrt_azimuth_direction(Float theta) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    f64 s, c;
    c_sincos(theta, &s, &c);
    return (Vec2f){ c, s };
#else
    f64 q = c_rint((f64)theta * 0x1.45f306dc9c883p-1);
    f64 t = c_fma(-q, 0x1.921fb54442d18p+0, (f64)theta);
    f64 t2 = t * t, t3 = t * t2, t4 = t2 * t2;
    f64 s = c_fma(t3, -0x1.555545995a603p-3, t);
    f64 c = c_fma(t2, -0x1.ffffffd0c621cp-2, 1.0);
    s = c_fma(t3 * t2, c_fma(t2, -0x1.994eb3774cf24p-13, 0x1.1107605230bc4p-7), s);
    c = c_fma(t4 * t2, c_fma(t2, 0x1.99343027bf8c3p-16, -0x1.6c087e89a359dp-10),
              c_fma(t4, 0x1.55553e1068f19p-5, c));
    switch ((u32)(i32)q & 3u) {
    case  3: return (Vec2f){ (Float)s, (Float)-c };
    case  1: return (Vec2f){ (Float)-s, (Float)c };
    case  2: return (Vec2f){ (Float)-c, (Float)-s };
    default: return (Vec2f){ (Float)c, (Float)s };
    }
#endif
}

PBRT_INLINE Vec2f pbrt_sample_uniform_disk_polar(Vec2f u) {
    Float r = cf_sqrt(u.x);
    Float theta = PBRT_F(2.0) * PBRT_PI * u.y;
    return v2_scale(pbrt_azimuth_direction(theta), r);
}

PBRT_INLINE Vec2f pbrt_sample_uniform_disk_concentric(Vec2f u) {
    Vec2f uo = (Vec2f){ PBRT_F(2.0) * u.x - PBRT_F(1.0), PBRT_F(2.0) * u.y - PBRT_F(1.0) };
    if (uo.x == PBRT_F(0.0) && uo.y == PBRT_F(0.0)) return (Vec2f){ PBRT_F(0.0), PBRT_F(0.0) };
    Float theta, r;
    if (cf_fabs(uo.x) > cf_fabs(uo.y)) {
        r = uo.x;
        theta = PBRT_PI_OVER_4 * (uo.y / uo.x);
    } else {
        r = uo.y;
        theta = cf_fma(-PBRT_PI_OVER_4, uo.x / uo.y, PBRT_PI_OVER_2);
    }
    return v2_scale(pbrt_azimuth_direction(theta), r);
}

PBRT_INLINE Vec3f pbrt_sample_uniform_hemisphere(Vec2f u) {
    Float z = u.x;
    Float r = cf_safe_sqrt(PBRT_F(1.0) - z * z);
    Float phi = PBRT_F(2.0) * PBRT_PI * u.y;
    Float s, c;
    cf_fast_sincos(phi, &s, &c);
    return (Vec3f){ r * c, r * s, z };
}

PBRT_INLINE Float pbrt_uniform_hemisphere_pdf(void) { return PBRT_INV_2PI; }

PBRT_INLINE Vec3f pbrt_sample_cosine_hemisphere(Vec2f u) {
    Vec2f d = pbrt_sample_uniform_disk_concentric(u);
    Float z = cf_safe_sqrt(cf_fma(-d.y, d.y, cf_fma(-d.x, d.x, PBRT_F(1.0))));
    return (Vec3f){ d.x, d.y, z };
}

PBRT_INLINE Float pbrt_cosine_hemisphere_pdf(Float cos_theta) {
    return cos_theta * PBRT_INV_PI;
}

PBRT_INLINE Vec3f pbrt_sample_uniform_sphere(Vec2f u) {
    Float z = PBRT_F(1.0) - PBRT_F(2.0) * u.x;
    Float r = cf_safe_sqrt(PBRT_F(1.0) - z * z);
    Float phi = PBRT_F(2.0) * PBRT_PI * u.y;
    Float s, c;
    cf_fast_sincos(phi, &s, &c);
    return (Vec3f){ r * c, r * s, z };
}

PBRT_INLINE Float pbrt_uniform_sphere_pdf(void) { return PBRT_INV_4PI; }

PBRT_INLINE Vec3f pbrt_sample_uniform_cone(Vec2f u, Float cos_theta_max) {
    Float cos_theta = (PBRT_F(1.0) - u.x) + u.x * cos_theta_max;
    Float sin_theta = cf_safe_sqrt(PBRT_F(1.0) - cos_theta * cos_theta);
    Float phi = u.y * PBRT_F(2.0) * PBRT_PI;
    return pbrt_spherical_direction(sin_theta, cos_theta, phi);
}

PBRT_INLINE Float pbrt_uniform_cone_pdf(Float cos_theta_max) {
    return PBRT_F(1.0) / (PBRT_F(2.0) * PBRT_PI * (PBRT_F(1.0) - cos_theta_max));
}

PBRT_INLINE Vec3f pbrt_sample_uniform_triangle(Vec2f u) {
    Float b0, b1;
    if (u.x < u.y) {
        b0 = u.x * PBRT_F(0.5);
        b1 = u.y - b0;
    } else {
        b1 = u.y * PBRT_F(0.5);
        b0 = u.x - b1;
    }
    return (Vec3f){ b0, b1, PBRT_F(1.0) - b0 - b1 };
}

Float pbrt_sample_exponential(Float u, Float a);

PBRT_INLINE Float pbrt_exponential_pdf(Float x, Float a) {
    return a * cf_exp(-a * x);
}

PBRT_INLINE Float pbrt_logistic_pdf(Float x, Float s) {
    x = cf_fabs(x);
    Float e = cf_exp(-x / s);
    return e / (s * cf_sqr(PBRT_F(1.0) + e));
}

PBRT_INLINE Float pbrt_sample_logistic(Float u, Float s) {
    return -s * cf_log(PBRT_F(1.0) / u - PBRT_F(1.0));
}

PBRT_INLINE Float pbrt_invert_logistic_sample(Float x, Float s) {
    return PBRT_F(1.0) / (PBRT_F(1.0) + cf_exp(-x / s));
}

PBRT_INLINE Float pbrt_trimmed_logistic_pdf(Float x, Float s, Float a, Float b) {
    if (x < a || x > b) return PBRT_F(0.0);
    Float pa = pbrt_invert_logistic_sample(a, s);
    Float pb = pbrt_invert_logistic_sample(b, s);
    return pbrt_logistic_pdf(x, s) / (pb - pa);
}

PBRT_INLINE Float pbrt_sample_trimmed_logistic(Float u, Float s, Float a, Float b) {
    Float pa = pbrt_invert_logistic_sample(a, s);
    Float pb = pbrt_invert_logistic_sample(b, s);
    Float uu = cf_lerp(u, pa, pb);
    Float x = pbrt_sample_logistic(uu, s);
    return cf_clamp(x, a, b);
}

/* At the two clamp endpoints the reference folds a rounded square. */
PBRT_INLINE Float pbrt_hg_one_minus_square(Float g) {
    return cf_fabs(g) == PBRT_F(0.99) ? PBRT_F(1.0) - PBRT_F(0.99) * PBRT_F(0.99) : cf_fma(-g, g, PBRT_F(1.0));
}

PBRT_INLINE Float pbrt_hg_p(Float cos_theta, Float g) {
    g = cf_clamp(g, -PBRT_F(0.99), PBRT_F(0.99));
    Float denom = cf_fma(PBRT_F(2.0) * g, cos_theta, cf_fma(g, g, PBRT_F(1.0)));
    return PBRT_INV_4PI * pbrt_hg_one_minus_square(g) / (denom * cf_safe_sqrt(denom));
}

PBRT_INLINE Vec3f pbrt_sample_hg(Vec3f wo, Float g, Vec2f u, Float *pdf) {
    g = cf_clamp(g, -PBRT_F(0.99), PBRT_F(0.99));
    Float cos_theta;
    if (cf_fabs(g) < PBRT_F(1e-3)) {
        cos_theta = PBRT_F(1.0) - PBRT_F(2.0) * u.x;
    } else {
        Float sq = pbrt_hg_one_minus_square(g) / cf_fma(-PBRT_F(2.0) * g, u.x, PBRT_F(1.0) + g);
        cos_theta = (-PBRT_F(1.0) / (PBRT_F(2.0) * g)) * cf_fma(-sq, sq, cf_fma(g, g, PBRT_F(1.0)));
    }
    if (pdf) *pdf = pbrt_hg_p(cos_theta, g);
    Float sin_theta = cf_safe_sqrt(cf_fma(-cos_theta, cos_theta, PBRT_F(1.0)));
    Vec2f az = pbrt_azimuth_direction(PBRT_F(2.0) * PBRT_PI * u.y);
    Float x = sin_theta * az.x, y = sin_theta * az.y;
    Float z = cf_clamp(cos_theta, -PBRT_F(1.0), PBRT_F(1.0));
    /* The reference HG frame rounds the axial product separately. */
    Float sign = cf_copysign(PBRT_F(1.0), wo.z);
    Float a = -PBRT_F(1.0) / (sign + wo.z), b = wo.x * wo.y * a;
    Float xx = cf_fma(sign * wo.x * wo.x, a, PBRT_F(1.0)), yy = cf_fma(wo.y * wo.y, a, sign);
    Vec3f axial = v3_scale(wo, z);
    return (Vec3f){cf_fma(y, b, x * xx) + axial.x,
                   cf_fma(y, yy, x * (sign * b)) + axial.y,
                   cf_fma(y, -wo.y, x * (-sign * wo.x)) + axial.z};
}

i32 pbrt_sample_discrete(const Float *weights, i32 n, Float u, Float *pmf, Float *u_remapped);

/* ============================================================================
 * Catmull-Rom Splines (Exact pbrt-v4)
 * ============================================================================ */

bool pbrt_catmull_rom_weights(const Float *nodes, i32 n, Float x, i32 *offset, Float weights[4]);
Float  pbrt_catmull_rom_eval(const Float *nodes, const Float *values, i32 n, Float x);
Float  pbrt_integrate_catmull_rom(const Float *nodes, const Float *f, i32 n, Float *cdf);
Float  pbrt_invert_catmull_rom(const Float *nodes, const Float *f, i32 n, Float u);
Float  pbrt_sample_catmull_rom(const Float *nodes, const Float *f, const Float *cdf, i32 n,
                             Float u, Float *fval, Float *pdf);
Float  pbrt_sample_catmull_rom_2d(const Float *nodes1, i32 n1, const Float *nodes2, i32 n2,
                                const Float *values, const Float *cdf, Float alpha, Float u,
                                Float *fval, Float *pdf);

/* ============================================================================
 * PiecewiseConstant1D, PiecewiseConstant2D, AliasTable, PiecewiseLinear2D
 * ============================================================================ */

typedef struct PiecewiseConstant1D {
    Float *func;
    Float *cdf;
    u16 *cdf_lut;
    i32  n;
    Float  min_val;
    Float  max_val;
    Float  func_int;
} PiecewiseConstant1D;

void pbrt_pc1d_init(PiecewiseConstant1D *d, const Float *f, i32 n, Float min_val, Float max_val);
void pbrt_pc1d_destroy(PiecewiseConstant1D *d);
Float  pbrt_pc1d_sample(const PiecewiseConstant1D *d, Float u, Float *pdf, i32 *offset);
Float  pbrt_pc1d_pdf(const PiecewiseConstant1D *d, Float x);
bool pbrt_pc1d_invert(const PiecewiseConstant1D *d, Float x, Float *u_out);

typedef struct PiecewiseConstant2D {
    Bounds2f             domain;
    i32                  nu, nv;
    PiecewiseConstant1D *p_cond_v;
    PiecewiseConstant1D  p_marginal;
} PiecewiseConstant2D;

void  pbrt_pc2d_init(PiecewiseConstant2D *d, const Float *data, i32 nu, i32 nv, Bounds2f domain);
void  pbrt_pc2d_destroy(PiecewiseConstant2D *d);
Vec2f pbrt_pc2d_sample(const PiecewiseConstant2D *d, Vec2f u, Float *pdf, Point2i *offset);
Float   pbrt_pc2d_pdf(const PiecewiseConstant2D *d, Vec2f p);
bool  pbrt_pc2d_invert(const PiecewiseConstant2D *d, Vec2f p, Vec2f *u_out);

typedef struct AliasBin {
    Float q;
    Float p;
    i32 alias;
} AliasBin;

typedef struct AliasTable {
    AliasBin *bins;
    i32       n;
} AliasTable;

void pbrt_alias_init(AliasTable *t, const Float *weights, i32 n);
void pbrt_alias_destroy(AliasTable *t);
i32  pbrt_alias_sample(const AliasTable *t, Float u, Float *pmf, Float *u_remapped);
PBRT_INLINE Float pbrt_alias_pmf(const AliasTable *t, i32 idx) {
    return (idx >= 0 && idx < t->n) ? t->bins[idx].p : PBRT_F(0.0);
}

/* Conditional 2D Piecewise Linear Distribution (dim = 0..3, for MeasuredBxDF RGL) */
typedef struct PLSample {
    Vec2f p;
    Float   pdf;
} PLSample;

typedef struct PiecewiseLinear2D {
    i32   dim;
    i32   size_x, size_y;
    Vec2f patch_size;
    Vec2f inv_patch_size;
    u32   param_size[3];
    u32   param_strides[3];
    Float  *param_values[3];
    Float  *data;
    Float  *marginal_cdf;
    Float  *conditional_cdf;
} PiecewiseLinear2D;

/* Measured VNDF, luminance and spectral tables share the first two axes.
 * Prepare once on the 2D parameter grid, then reuse at all four wavelengths. */
typedef struct PL2DAngles {
    u32 offset;
    Float weights[4];
} PL2DAngles;

PL2DAngles pbrt_pl2d_angles(const PiecewiseLinear2D *pl, Float phi, Float theta);
Float      pbrt_pl2d_eval2(const PiecewiseLinear2D *pl, Vec2f pos, const PL2DAngles *angles);
PLSample pbrt_pl2d_sample2(const PiecewiseLinear2D *pl, Vec2f u, const PL2DAngles *angles);
PLSample pbrt_pl2d_invert2(const PiecewiseLinear2D *pl, Vec2f sample, const PL2DAngles *angles);
Float4    pbrt_pl2d_eval_spectra(const PiecewiseLinear2D *pl, Vec2f pos,
                                const PL2DAngles *angles, Float4 lambda);

void     pbrt_pl2d_init(PiecewiseLinear2D *pl, const Float *data, i32 x_size, i32 y_size,
                        i32 dim, const i32 *param_res, const Float *const *param_values,
                        bool normalize, bool build_cdf);
void     pbrt_pl2d_destroy(PiecewiseLinear2D *pl);
Float      pbrt_pl2d_eval(const PiecewiseLinear2D *pl, Vec2f pos, const Float *params);
PLSample pbrt_pl2d_sample(const PiecewiseLinear2D *pl, Vec2f u, const Float *params);
PLSample pbrt_pl2d_invert(const PiecewiseLinear2D *pl, Vec2f sample, const Float *params);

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

Float  pbrt_radical_inverse(i32 base_index, u64 a);
u64  pbrt_inverse_radical_inverse(u64 inverse, i32 base, i32 n_digits);
Float  pbrt_owen_scrambled_radical_inverse(i32 base_index, u64 a, u32 hash);
u32  pbrt_fast_owen_scramble(u32 v, u32 seed);
u32  pbrt_owen_scramble(u32 v, u32 seed);
Float  pbrt_sobol_sample(i64 a, i32 dimension, PbrtRandomizeStrategy strategy, u32 hash);
u64  pbrt_sobol_interval_to_index(u32 log2_scale, u64 frame, Point2i p);
Vec2f pbrt_get_pmj02bn_sample(i32 set_index, i32 sample_index);
Float  pbrt_blue_noise(i32 texture_index, Point2i p);

typedef struct PbrtDigitPermTable {
    i32  seed;
    i32  offsets[PBRT_PRIME_TABLE_SIZE];
    i32  n_digits[PBRT_PRIME_TABLE_SIZE];
    u64  div_mult[PBRT_PRIME_TABLE_SIZE];
    u8   div_shift[PBRT_PRIME_TABLE_SIZE];
    u8   tail_safe[PBRT_PRIME_TABLE_SIZE];
    Float  inv_base_n[PBRT_PRIME_TABLE_SIZE];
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
    i32                   zsobol_pixel_digits;
    u64                   zsobol_morton;

    /* Per-pixel cached Morton / Halton / RNG hash */
    Point2i               cached_pixel;
    u64                   cached_pixel_meta;

    /* Lazy ZSobol permutation of the pixel digits, indexed by dimension. */
    u64                   zsobol_prefix_key;
    u64                   zsobol_valid;
    u64                   zsobol_prefix[64];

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
Float   pbrt_sampler_get_1d(PbrtSampler *s);
Vec2f pbrt_sampler_get_2d(PbrtSampler *s);
Vec2f pbrt_sampler_get_pixel_2d(PbrtSampler *s);

#endif /* PBRT_CORE_SAMPLING_H */
