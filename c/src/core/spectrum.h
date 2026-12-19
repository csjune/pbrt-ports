/*
 * core/spectrum.h — Hero-Wavelength SampledSpectrum (f32x4), RGB2Spec (#embed),
 * RGBColorSpace, Blackbody, CIE D, Named Spectra & 17 Camera PixelSensors
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_CORE_SPECTRUM_H
#define PBRT_CORE_SPECTRUM_H

#include "core/vecmath.h"
#include "data/tables.h"

#define PBRT_LAMBDA_MIN      360.0f
#define PBRT_LAMBDA_MAX      830.0f
#define PBRT_N_CIE_SAMPLES   471
#define PBRT_CIE_Y_INTEGRAL  106.856895f
#define PBRT_N_SPECTRUM      4

/* ============================================================================
 * SampledSpectrum (4-wide f32x4 SIMD) & SampledWavelengths
 * ============================================================================ */

typedef f32x4 SampledSpectrum;

typedef struct SampledWavelengths {
    f32x4 lambda;
    f32x4 pdf;
    bool  secondary_terminated;
} SampledWavelengths;

PBRT_INLINE SampledSpectrum spec_splat(f32 v) {
    return (SampledSpectrum){ v, v, v, v };
}

PBRT_INLINE SampledSpectrum spec_zero(void) {
    return (SampledSpectrum){ 0.0f, 0.0f, 0.0f, 0.0f };
}

PBRT_INLINE SampledSpectrum spec_make(f32 a, f32 b, f32 c, f32 d) {
    return (SampledSpectrum){ a, b, c, d };
}

PBRT_INLINE bool spec_is_zero(SampledSpectrum s) {
    return s[0] == 0.0f && s[1] == 0.0f && s[2] == 0.0f && s[3] == 0.0f;
}

PBRT_INLINE bool spec_any_nonzero(SampledSpectrum s) {
    return !spec_is_zero(s);
}

PBRT_INLINE bool spec_has_nan(SampledSpectrum s) {
    return c_isnanf(s[0]) || c_isnanf(s[1]) || c_isnanf(s[2]) || c_isnanf(s[3]);
}

PBRT_INLINE f32 spec_max_comp(SampledSpectrum s) {
    return f32_max(f32_max(s[0], s[1]), f32_max(s[2], s[3]));
}

PBRT_INLINE f32 spec_min_comp(SampledSpectrum s) {
    return f32_min(f32_min(s[0], s[1]), f32_min(s[2], s[3]));
}

PBRT_INLINE f32 spec_avg(SampledSpectrum s) {
    return 0.25f * (s[0] + s[1] + s[2] + s[3]);
}

PBRT_INLINE SampledSpectrum spec_clamp_zero(SampledSpectrum s) {
    return (SampledSpectrum){
        f32_max(0.0f, s[0]), f32_max(0.0f, s[1]),
        f32_max(0.0f, s[2]), f32_max(0.0f, s[3])
    };
}

PBRT_INLINE SampledSpectrum spec_clamp(SampledSpectrum s, f32 lo, f32 hi) {
    return (SampledSpectrum){
        f32_clamp(s[0], lo, hi), f32_clamp(s[1], lo, hi),
        f32_clamp(s[2], lo, hi), f32_clamp(s[3], lo, hi)
    };
}

PBRT_INLINE SampledSpectrum spec_safe_div(SampledSpectrum a, SampledSpectrum b) {
    return (SampledSpectrum){
        b[0] != 0.0f ? a[0] / b[0] : 0.0f,
        b[1] != 0.0f ? a[1] / b[1] : 0.0f,
        b[2] != 0.0f ? a[2] / b[2] : 0.0f,
        b[3] != 0.0f ? a[3] / b[3] : 0.0f
    };
}

PBRT_INLINE SampledSpectrum spec_exp(SampledSpectrum s) {
    return c_exp4f(s);
}

PBRT_INLINE SampledSpectrum spec_sqrt(SampledSpectrum s) {
    return (SampledSpectrum){
        c_safe_sqrtf(s[0]), c_safe_sqrtf(s[1]), c_safe_sqrtf(s[2]), c_safe_sqrtf(s[3])
    };
}

PBRT_INLINE SampledSpectrum spec_lerp(f32 t, SampledSpectrum a, SampledSpectrum b) {
    return a * (1.0f - t) + b * t;
}

/* ============================================================================
 * Wavelength Sampling & Idempotent Secondary Termination
 * ============================================================================ */

SampledWavelengths pbrt_swl_sample_visible(f32 u);
SampledWavelengths pbrt_swl_sample_uniform(f32 u, f32 lambda_min, f32 lambda_max);

PBRT_INLINE void pbrt_swl_terminate_secondary(SampledWavelengths *swl) {
    if (swl->secondary_terminated) return;
    if (swl->pdf[1] == 0.0f && swl->pdf[2] == 0.0f && swl->pdf[3] == 0.0f) {
        swl->secondary_terminated = true;
        return;
    }
    swl->pdf[0] *= 0.25f;
    swl->pdf[1] = 0.0f;
    swl->pdf[2] = 0.0f;
    swl->pdf[3] = 0.0f;
    swl->secondary_terminated = true;
}

/* DenselySampledSpectrum uses lround, not ties-to-even. Guard the
 * conversion before truncating: NaN and out-of-range wavelengths have no bin. */
PBRT_INLINE i32 pbrt_spectral_index(f32 lambda_nm) {
    if (!(lambda_nm >= PBRT_LAMBDA_MIN - 0.5f && lambda_nm < PBRT_LAMBDA_MAX + 0.5f))
        return -1;
    return (i32)(lambda_nm + 0.5f) - (i32)PBRT_LAMBDA_MIN;
}

Vec3f pbrt_cie_xyz_eval(f32 lambda_nm);
Vec3f pbrt_swl_to_xyz(SampledSpectrum L, const SampledWavelengths *swl);
f32   pbrt_swl_to_y(SampledSpectrum L, const SampledWavelengths *swl);

/* ============================================================================
 * Blackbody, Piecewise Linear Endpoint-Clamped Eval, Named Spectra & CIE D
 * ============================================================================ */

/* One cache per sampled wavelength packet, shared across emission events. */
typedef struct PbrtBlackbodyCache {
    f32x4 lambda5, lambda_k;
    bool ready;
} PbrtBlackbodyCache;

SampledSpectrum pbrt_blackbody_cached(f32 T, bool normalize, const SampledWavelengths *swl,
                                      PbrtBlackbodyCache *cache);
f32             pbrt_blackbody(f32 lambda_nm, f32 T);
f32             pbrt_blackbody_norm(f32 lambda_nm, f32 T);
SampledSpectrum pbrt_blackbody_sample(f32 T, bool normalize, const SampledWavelengths *swl);

/* Exact PiecewiseLinearSpectrum::FromInterleaved endpoint clamping */
f32             pbrt_eval_pairs_clamped(const f32 *pairs, i32 n_floats, f32 lambda_nm);
f32             pbrt_named_spectrum_eval(i32 id, f32 lambda_nm);
SampledSpectrum pbrt_named_spectrum_sample(i32 id, const SampledWavelengths *swl);
f32             pbrt_cie_d_spectrum(f32 temperature, f32 lambda_nm);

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
    f32 c0, c1, c2;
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

const RGBColorSpace *pbrt_colorspace_get(PbrtColorSpaceId id);
const RGBColorSpace *pbrt_colorspace_find(const char *name);

PBRT_INLINE f32 pbrt_sigmoid_s(f32 x) {
    if (c_isinff(x)) return x > 0.0f ? 1.0f : 0.0f;
    return 0.5f + x / (2.0f * c_sqrtf(1.0f + x * x));
}

PBRT_INLINE f32 pbrt_sigmoid_poly_eval(RGBSigmoidPoly p, f32 lambda_nm) {
    return pbrt_sigmoid_s(c_fmaf(lambda_nm, c_fmaf(lambda_nm, p.c0, p.c1), p.c2));
}

PBRT_INLINE SampledSpectrum pbrt_sigmoid_poly_sample(RGBSigmoidPoly p, const SampledWavelengths *swl) {
    if (PBRT_UNLIKELY(c_isinff(p.c2)))
        return spec_splat(p.c2 > 0.0f ? 1.0f : 0.0f);
    f32x4 lam = { swl->lambda[0], swl->lambda[1], swl->lambda[2], swl->lambda[3] };
    f32x4 c0  = { p.c0, p.c0, p.c0, p.c0 };
    f32x4 c1  = { p.c1, p.c1, p.c1, p.c1 };
    f32x4 c2  = { p.c2, p.c2, p.c2, p.c2 };
    f32x4 x   = lam * (lam * c0 + c1) + c2;
    f32x4 d   = 2.0f * __builtin_elementwise_sqrt(1.0f + x * x);
    return 0.5f + x / d;
}

RGBSigmoidPoly  pbrt_rgb2spec_lookup(const RGBColorSpace *cs, Vec3f rgb);
SampledSpectrum pbrt_rgb_albedo_sample(const RGBColorSpace *cs, Vec3f rgb,
                                       const SampledWavelengths *swl);
SampledSpectrum pbrt_rgb_unbounded_sample(const RGBColorSpace *cs, Vec3f rgb,
                                          const SampledWavelengths *swl);
SampledSpectrum pbrt_rgb_illuminant_sample(const RGBColorSpace *cs, Vec3f rgb,
                                           const SampledWavelengths *swl);

PBRT_INLINE Vec2f pbrt_xyz_to_xy(Vec3f xyz) {
    f32 sum = xyz.x + xyz.y + xyz.z;
    if (sum == 0.0f) return (Vec2f){ 0.0f, 0.0f };
    return (Vec2f){ xyz.x / sum, xyz.y / sum };
}

PBRT_INLINE Vec3f pbrt_xy_to_xyz(Vec2f xy, f32 Y) {
    if (xy.y == 0.0f) return (Vec3f){ 0.0f, 0.0f, 0.0f };
    return (Vec3f){ xy.x * Y / xy.y, Y, (1.0f - xy.x - xy.y) * Y / xy.y };
}

Mat3 pbrt_white_balance_mat(Vec2f src_white_xy, Vec2f dst_white_xy);

PBRT_INLINE f32 pbrt_linear_to_srgb(f32 v) {
    if (v <= 0.0031308f) return 12.92f * v;
    return 1.055f * c_powf(v, 1.0f / 2.4f) - 0.055f;
}

PBRT_INLINE f32 pbrt_srgb_to_linear(f32 v) {
    if (v <= 0.04045f) return v / 12.92f;
    return c_powf((v + 0.055f) / 1.055f, 2.4f);
}

/* ============================================================================
 * PixelSensor (cie1931 + 17 Named Camera Sensors, ColorChecker Least-Squares)
 * ============================================================================ */

#define PBRT_NUM_NAMED_SENSORS 17

typedef struct PixelSensor {
    f32  r_lut[PBRT_N_CIE_SAMPLES];
    f32  g_lut[PBRT_N_CIE_SAMPLES];
    f32  b_lut[PBRT_N_CIE_SAMPLES];
    Mat3 xyz_from_sensor_rgb;
    f32  imaging_ratio;
    i32  sensor_id; /* 0 = cie1931, 1..17 = named camera sensors */
} PixelSensor;

i32         pbrt_find_sensor_id(const char *sensor_name);
const char *pbrt_sensor_name(i32 sensor_id);
bool        pbrt_pixel_sensor_init(PixelSensor *s, const char *sensor_name,
                                   const RGBColorSpace *out_cs, f32 wb_temp,
                                   f32 imaging_ratio);
Vec3f       pbrt_pixel_sensor_to_sensor_rgb(const PixelSensor *s, SampledSpectrum L,
                                            const SampledWavelengths *swl);
Vec3f       pbrt_pixel_sensor_to_output_rgb(const PixelSensor *s, const RGBColorSpace *out_cs,
                                            Vec3f sensor_rgb);

#endif /* PBRT_CORE_SPECTRUM_H */
