/*
 * core/spectrum.h — Hero-Wavelength SampledSpectrum (f32x4), RGB2Spec (#embed),
 * RGBColorSpace, Blackbody, CIE D, Named Spectra & 17 Camera PixelSensors
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_CORE_SPECTRUM_H
#define PBRT_CORE_SPECTRUM_H

#include "core/vecmath.h"
#include "data/tables.h"

#define PBRT_LAMBDA_MIN      PBRT_F(360.0)
#define PBRT_LAMBDA_MAX      PBRT_F(830.0)
#define PBRT_N_CIE_SAMPLES   471
#define PBRT_CIE_Y_INTEGRAL  PBRT_F(106.856895)
#define PBRT_N_SPECTRUM      4

/* ============================================================================
 * SampledSpectrum (4-wide f32x4 SIMD) & SampledWavelengths
 * ============================================================================ */

typedef Float4 SampledSpectrum;

typedef struct SampledWavelengths {
    Float4 lambda;
    Float4 pdf;
    bool  secondary_terminated;
} SampledWavelengths;

PBRT_INLINE SampledSpectrum spec_splat(Float v) {
    return (SampledSpectrum){ v, v, v, v };
}

PBRT_INLINE SampledSpectrum spec_zero(void) {
    return (SampledSpectrum){ PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
}

PBRT_INLINE SampledSpectrum spec_make(Float a, Float b, Float c, Float d) {
    return (SampledSpectrum){ a, b, c, d };
}

PBRT_INLINE bool spec_is_zero(SampledSpectrum s) {
    return s[0] == PBRT_F(0.0) && s[1] == PBRT_F(0.0) && s[2] == PBRT_F(0.0) && s[3] == PBRT_F(0.0);
}

PBRT_INLINE bool spec_any_nonzero(SampledSpectrum s) {
    return !spec_is_zero(s);
}

PBRT_INLINE bool spec_has_nan(SampledSpectrum s) {
    return cf_isnan(s[0]) || cf_isnan(s[1]) || cf_isnan(s[2]) || cf_isnan(s[3]);
}

PBRT_INLINE Float spec_max_comp(SampledSpectrum s) {
    return cf_max(cf_max(s[0], s[1]), cf_max(s[2], s[3]));
}

PBRT_INLINE Float spec_min_comp(SampledSpectrum s) {
    return cf_min(cf_min(s[0], s[1]), cf_min(s[2], s[3]));
}

PBRT_INLINE Float spec_avg(SampledSpectrum s) {
    return PBRT_F(0.25) * (s[0] + s[1] + s[2] + s[3]);
}

PBRT_INLINE SampledSpectrum spec_clamp_zero(SampledSpectrum s) {
    const SampledSpectrum z = spec_zero();
    return (s > z) ? s : z;
}

PBRT_INLINE SampledSpectrum spec_clamp(SampledSpectrum s, Float lo, Float hi) {
    const SampledSpectrum vlo = spec_splat(lo);
    const SampledSpectrum vhi = spec_splat(hi);
    return (s < vlo) ? vlo : ((s > vhi) ? vhi : s);
}

PBRT_INLINE SampledSpectrum spec_safe_div(SampledSpectrum a, SampledSpectrum b) {
    const SampledSpectrum z = spec_zero();
    return (b != z) ? (a / b) : z;
}

PBRT_INLINE SampledSpectrum spec_exp(SampledSpectrum s) {
    return cf_exp4(s);
}

PBRT_INLINE SampledSpectrum spec_sqrt(SampledSpectrum s) {
    const SampledSpectrum z = spec_zero();
    return (s <= z) ? z : __builtin_elementwise_sqrt(s);
}

PBRT_INLINE SampledSpectrum spec_lerp(Float t, SampledSpectrum a, SampledSpectrum b) {
    return a * (PBRT_F(1.0) - t) + b * t;
}

/* ============================================================================
 * Wavelength Sampling & Idempotent Secondary Termination
 * ============================================================================ */

SampledWavelengths pbrt_swl_sample_visible(Float u);
SampledWavelengths pbrt_swl_sample_uniform(Float u, Float lambda_min, Float lambda_max);

PBRT_INLINE void pbrt_swl_terminate_secondary(SampledWavelengths *swl) {
    if (swl->secondary_terminated) return;
    if (swl->pdf[1] == PBRT_F(0.0) && swl->pdf[2] == PBRT_F(0.0) && swl->pdf[3] == PBRT_F(0.0)) {
        swl->secondary_terminated = true;
        return;
    }
    swl->pdf[0] *= PBRT_F(0.25);
    swl->pdf[1] = PBRT_F(0.0);
    swl->pdf[2] = PBRT_F(0.0);
    swl->pdf[3] = PBRT_F(0.0);
    swl->secondary_terminated = true;
}

/* DenselySampledSpectrum uses lround, not ties-to-even. Guard the
 * conversion before truncating: NaN and out-of-range wavelengths have no bin. */
PBRT_INLINE i32 pbrt_spectral_index(Float lambda_nm) {
    if (!(lambda_nm >= PBRT_LAMBDA_MIN - PBRT_F(0.5) && lambda_nm < PBRT_LAMBDA_MAX + PBRT_F(0.5)))
        return -1;
    return (i32)(lambda_nm + PBRT_F(0.5)) - (i32)PBRT_LAMBDA_MIN;
}

Vec3f pbrt_cie_xyz_eval(Float lambda_nm);
Vec3f pbrt_swl_to_xyz(SampledSpectrum L, const SampledWavelengths *swl);
Float   pbrt_swl_to_y(SampledSpectrum L, const SampledWavelengths *swl);

/* ============================================================================
 * Blackbody, Piecewise Linear Spectra, Named Spectra & CIE D
 * ============================================================================ */

/* One cache per sampled wavelength packet, shared across emission events. */
typedef struct PbrtBlackbodyCache {
    Float4 cached_lambda;
    Float4 lambda5, lambda_k;
    bool ready;
} PbrtBlackbodyCache;

SampledSpectrum pbrt_blackbody_cached(Float T, bool normalize, const SampledWavelengths *swl,
                                      PbrtBlackbodyCache *cache);
Float             pbrt_blackbody(Float lambda_nm, Float T);
Float             pbrt_blackbody_norm(Float lambda_nm, Float T);
SampledSpectrum pbrt_blackbody_sample(Float T, bool normalize, const SampledWavelengths *swl);

/* Scene-supplied spectra are zero outside their knots. */
Float             pbrt_piecewise_linear_eval(const Float *pairs, i32 n_floats, Float lambda_nm);
Float             pbrt_eval_pairs_clamped(const Float *pairs, i32 n_floats, Float lambda_nm);
Float             pbrt_named_spectrum_eval(i32 id, Float lambda_nm);
SampledSpectrum pbrt_named_spectrum_sample(i32 id, const SampledWavelengths *swl);
Float             pbrt_cie_d_spectrum(Float temperature, Float lambda_nm);
Vec3f             pbrt_daylight_xyz(Float temperature);
Vec3f             pbrt_named_spectrum_xyz(i32 id);

/* ============================================================================
 * RGBSigmoidPolynomial, RGBToSpectrumTable (#embed) & RGBColorSpace
 * ============================================================================ */

typedef enum PbrtColorSpaceId {
    PBRT_CS_SRGB = 0,
    PBRT_CS_DCI_P3 = 1,
    PBRT_CS_REC2020 = 2,
    PBRT_CS_ACES2065_1 = 3
} PbrtColorSpaceId;

typedef struct RGBSigmoidPoly {
    Float c0, c1, c2;
} RGBSigmoidPoly;

typedef struct RGBColorSpace {
    PbrtColorSpaceId id;
    const char      *name;
    Vec2f            r, g, b, w;
    Mat3             xyz_from_rgb;
    Mat3             rgb_from_xyz;
    i32              illuminant_id;
    const u8        *rgb2spec_blob;
} RGBColorSpace;

/* imgtool does not need the RGB-to-spectrum table for its transforms. */
void pbrt_colorspace_init_standard(RGBColorSpace *cs, PbrtColorSpaceId id, const u8 *blob);
const RGBColorSpace *pbrt_colorspace_get(PbrtColorSpaceId id);
const RGBColorSpace *pbrt_colorspace_find(const char *name);

PBRT_INLINE Float pbrt_sigmoid_s(Float x) {
    if (cf_isinf(x)) return x > PBRT_F(0.0) ? PBRT_F(1.0) : PBRT_F(0.0);
    return PBRT_F(0.5) + x / (PBRT_F(2.0) * cf_sqrt(PBRT_F(1.0) + x * x));
}

PBRT_INLINE Float pbrt_sigmoid_poly_eval(RGBSigmoidPoly p, Float lambda_nm) {
    return pbrt_sigmoid_s(cf_fma(lambda_nm, cf_fma(lambda_nm, p.c0, p.c1), p.c2));
}

PBRT_INLINE SampledSpectrum pbrt_sigmoid_poly_sample(RGBSigmoidPoly p, const SampledWavelengths *swl) {
    if (PBRT_UNLIKELY(cf_isinf(p.c2)))
        return spec_splat(p.c2 > PBRT_F(0.0) ? PBRT_F(1.0) : PBRT_F(0.0));
    Float4 lam = { swl->lambda[0], swl->lambda[1], swl->lambda[2], swl->lambda[3] };
    Float4 c0  = { p.c0, p.c0, p.c0, p.c0 };
    Float4 c1  = { p.c1, p.c1, p.c1, p.c1 };
    Float4 c2  = { p.c2, p.c2, p.c2, p.c2 };
    Float4 x   = __builtin_elementwise_fma(lam, __builtin_elementwise_fma(lam, c0, c1), c2);
    Float4 one = { PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0) };
    Float4 d   = PBRT_F(2.0) * __builtin_elementwise_sqrt(one + x * x);
    return PBRT_F(0.5) + x / d;
}

RGBSigmoidPoly  pbrt_rgb2spec_lookup(const RGBColorSpace *cs, Vec3f rgb);

/* RGBUnboundedSpectrum and RGBIlluminantSpectrum use channel-wise division.
 * Callers handle black (scale == 0) before normalizing. Multiplying by a
 * rounded reciprocal can change the medium's first scattering position. */
PBRT_INLINE RGBSigmoidPoly pbrt_rgb2spec_scaled(const RGBColorSpace *cs, Vec3f rgb, Float scale) {
    return pbrt_rgb2spec_lookup(cs, v3_div(rgb, scale));
}

SampledSpectrum pbrt_rgb_albedo_sample(const RGBColorSpace *cs, Vec3f rgb,
                                       const SampledWavelengths *swl);
SampledSpectrum pbrt_rgb_unbounded_sample(const RGBColorSpace *cs, Vec3f rgb,
                                          const SampledWavelengths *swl);
/* RGBColorSpace stores the illuminant at integer wavelengths, unlike a
 * generic named PiecewiseLinearSpectrum. */
Float pbrt_illuminant_eval(const RGBColorSpace *cs, Float lambda_nm);
SampledSpectrum pbrt_illuminant_sample(const RGBColorSpace *cs, const SampledWavelengths *swl);
SampledSpectrum pbrt_rgb_illuminant_sample(const RGBColorSpace *cs, Vec3f rgb,
                                           const SampledWavelengths *swl);

PBRT_INLINE Vec2f pbrt_xyz_to_xy(Vec3f xyz) {
    Float sum = xyz.x + xyz.y + xyz.z;
    if (sum == PBRT_F(0.0)) return (Vec2f){ PBRT_F(0.0), PBRT_F(0.0) };
    return (Vec2f){ xyz.x / sum, xyz.y / sum };
}

PBRT_INLINE Vec3f pbrt_xy_to_xyz(Vec2f xy, Float Y) {
    if (xy.y == PBRT_F(0.0)) return (Vec3f){ PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
    return (Vec3f){ xy.x * Y / xy.y, Y, (PBRT_F(1.0) - xy.x - xy.y) * Y / xy.y };
}

Mat3 pbrt_white_balance_mat(Vec2f src_white_xy, Vec2f dst_white_xy);
PBRT_INLINE Mat3 pbrt_white_balance_rgb(Vec2f src_white_xy, const RGBColorSpace *cs) {
    Mat3 wb = pbrt_white_balance_mat(src_white_xy, cs->w);
    return mat3_mul(mat3_mul(cs->rgb_from_xyz, wb), cs->xyz_from_rgb);
}

PBRT_INLINE Float pbrt_linear_to_srgb(Float v) {
    if (v <= PBRT_F(0.0031308)) return PBRT_F(12.92) * v;
    return PBRT_F(1.055) * cf_pow(v, PBRT_F(1.0) / PBRT_F(2.4)) - PBRT_F(0.055);
}

/* Encoded byte images use the renderer's discrete sRGB table, not the
 * continuous transfer curve. Quantization uses the same intermediate
 * float values as LinearToSRGB in both renderer precisions. */
PBRT_INLINE Float pbrt_srgb8_to_linear(u8 v) {
    return g_spec_SRGBToLinearLUT[v];
}

PBRT_INLINE Float pbrt_encode_srgb(Float v) {
    if (!(v > 0)) return 0;
    if (v >= 1) return 1;
    Float encoded = 12.92f * v;
    if (v > 0.0031308f) {
        f32 x = (f32)cf_sqrt(v);
        f32 p = c_fmaf(x, -0.016202083165206348f, 0.7551545191665577f);
        p = c_fmaf(x, p, 2.0041169284241644f);
        p = c_fmaf(x, p, 0.7642611304733891f);
        p = c_fmaf(x, p, 0.03453868659826638f);
        p = c_fmaf(x, p, -0.0016829072605308378f);
        f32 q = x + 1.8970238036421054f;
        q = c_fmaf(x, q, 0.6085338522168684f);
        q = c_fmaf(x, q, 0.03467195408529984f);
        q = c_fmaf(x, q, -0.00004375359692957097f);
        q = c_fmaf(x, q, 4.178892964897981e-7f);
        encoded = (p / q) * v;
    }
    return encoded;
}

PBRT_INLINE u8 pbrt_linear_to_srgb8(Float v) {
    return (u8)c_floor((f64)(PBRT_F(255.0) * pbrt_encode_srgb(v)) + 0.5);
}

PBRT_INLINE Float pbrt_srgb_to_linear(Float v) {
    if (v <= PBRT_F(0.04045)) return v / PBRT_F(12.92);
    return cf_pow((v + PBRT_F(0.055)) / PBRT_F(1.055), PBRT_F(2.4));
}

/* ============================================================================
 * PixelSensor (cie1931 + 17 Named Camera Sensors, ColorChecker Least-Squares)
 * ============================================================================ */

#define PBRT_NUM_NAMED_SENSORS 17

typedef struct PixelSensor {
    Float  r_lut[PBRT_N_CIE_SAMPLES];
    Float  g_lut[PBRT_N_CIE_SAMPLES];
    Float  b_lut[PBRT_N_CIE_SAMPLES];
    Mat3 xyz_from_sensor_rgb;
    Float  imaging_ratio;
    i32  sensor_id; /* 0 = cie1931, 1..17 = named camera sensors */
} PixelSensor;

i32         pbrt_find_sensor_id(const char *sensor_name);
const char *pbrt_sensor_name(i32 sensor_id);
bool        pbrt_pixel_sensor_init(PixelSensor *s, const char *sensor_name,
                                   const RGBColorSpace *out_cs, Float wb_temp,
                                   Float imaging_ratio);
Vec3f       pbrt_pixel_sensor_to_sensor_rgb(const PixelSensor *s, SampledSpectrum L,
                                            const SampledWavelengths *swl);
Vec3f       pbrt_pixel_sensor_to_output_rgb(const PixelSensor *s, const RGBColorSpace *out_cs,
                                            Vec3f sensor_rgb);

#endif /* PBRT_CORE_SPECTRUM_H */
