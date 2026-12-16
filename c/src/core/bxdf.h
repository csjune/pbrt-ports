/*
 * core/bxdf.h — Microfacet Optics, Fresnel & Complete pbrt-v4 BxDF Suite
 * Zero-CRT freestanding C23 with #551 CoatedDiffuse/Conductor MIS, Regularize(),
 * dispersive Dielectric + TerminateSecondary(), HairBxDF, NormalizedFresnel & MeasuredBxDF.
 */
#ifndef PBRT_CORE_BXDF_H
#define PBRT_CORE_BXDF_H

#include "core/vecmath.h"
#include "core/sampling.h"
#include "core/spectrum.h"

/* ============================================================================
 * Fresnel, Reflect, Refract & Trowbridge-Reitz (GGX) Microfacet Distribution
 * ============================================================================ */

PBRT_INLINE Vec3f pbrt_reflect(Vec3f wo, Vec3f n) {
    return v3_sub(v3_scale(n, 2.0f * v3_dot(wo, n)), wo);
}

PBRT_INLINE bool pbrt_refract(Vec3f wi, Vec3f n, f32 eta, f32 *etap_out, Vec3f *wt_out) {
    f32 cos_theta_i = v3_dot(n, wi);
    if (cos_theta_i < 0.0f) {
        eta = 1.0f / eta;
        cos_theta_i = -cos_theta_i;
        n = v3_neg(n);
    }
    f32 sin2_theta_i = f32_max(0.0f, 1.0f - cos_theta_i * cos_theta_i);
    f32 sin2_theta_t = sin2_theta_i / (eta * eta);
    if (sin2_theta_t >= 1.0f) return false;
    f32 cos_theta_t = c_sqrtf(1.0f - sin2_theta_t);
    if (wt_out) {
        *wt_out = v3_add(v3_scale(wi, -1.0f / eta),
                         v3_scale(n, cos_theta_i / eta - cos_theta_t));
    }
    if (etap_out) *etap_out = eta;
    return true;
}

f32             pbrt_fr_dielectric(f32 cos_theta_i, f32 eta);
f32             pbrt_fr_complex_scalar(f32 cos_theta_i, f32 eta, f32 k);
SampledSpectrum pbrt_fr_complex(f32 cos_theta_i, SampledSpectrum eta, SampledSpectrum k);
f32             pbrt_fresnel_moment1(f32 eta);
f32             pbrt_fresnel_moment2(f32 eta);

typedef struct TrowbridgeReitz {
    f32 alpha_x;
    f32 alpha_y;
} TrowbridgeReitz;

PBRT_INLINE f32 tr_roughness_to_alpha(f32 roughness) {
    return c_sqrtf(f32_max(roughness, 0.0f));
}

PBRT_INLINE TrowbridgeReitz tr_make(f32 alpha_x, f32 alpha_y) {
    return (TrowbridgeReitz){ alpha_x, alpha_y };
}

PBRT_INLINE bool tr_is_smooth(TrowbridgeReitz tr) {
    return f32_max(tr.alpha_x, tr.alpha_y) < 1e-3f;
}

/* Exact pbrt-v4 TrowbridgeReitzDistribution::Regularize() */
PBRT_INLINE void tr_regularize(TrowbridgeReitz *tr) {
    if (tr->alpha_x < 0.3f) tr->alpha_x = f32_clamp(2.0f * tr->alpha_x, 0.1f, 0.3f);
    if (tr->alpha_y < 0.3f) tr->alpha_y = f32_clamp(2.0f * tr->alpha_y, 0.1f, 0.3f);
}

PBRT_INLINE f32 tr_D(TrowbridgeReitz tr, Vec3f wm) {
    f32 tan2 = pbrt_tan2_theta(wm);
    if (c_isinff(tan2)) return 0.0f;
    f32 cos4 = f32_sqr(pbrt_cos2_theta(wm));
    if (cos4 < 1e-16f) return 0.0f;
    f32 e = tan2 * (f32_sqr(pbrt_cos_phi(wm) / tr.alpha_x) +
                    f32_sqr(pbrt_sin_phi(wm) / tr.alpha_y));
    return 1.0f / (PBRT_PI * tr.alpha_x * tr.alpha_y * cos4 * f32_sqr(1.0f + e));
}

PBRT_INLINE f32 tr_lambda(TrowbridgeReitz tr, Vec3f w) {
    f32 tan2 = pbrt_tan2_theta(w);
    if (c_isinff(tan2)) return 0.0f;
    f32 alpha2 = f32_sqr(pbrt_cos_phi(w) * tr.alpha_x) + f32_sqr(pbrt_sin_phi(w) * tr.alpha_y);
    return (c_sqrtf(1.0f + alpha2 * tan2) - 1.0f) * 0.5f;
}

PBRT_INLINE f32 tr_G1(TrowbridgeReitz tr, Vec3f w) {
    return 1.0f / (1.0f + tr_lambda(tr, w));
}

PBRT_INLINE f32 tr_G(TrowbridgeReitz tr, Vec3f wo, Vec3f wi) {
    return 1.0f / (1.0f + tr_lambda(tr, wo) + tr_lambda(tr, wi));
}

PBRT_INLINE f32 tr_D_wm(TrowbridgeReitz tr, Vec3f w, Vec3f wm) {
    return tr_G1(tr, w) / pbrt_abs_cos_theta(w) * tr_D(tr, wm) * v3_abs_dot(w, wm);
}

PBRT_INLINE f32 tr_pdf(TrowbridgeReitz tr, Vec3f w, Vec3f wm) {
    return tr_D_wm(tr, w, wm);
}

PBRT_INLINE Vec3f tr_sample_wm(TrowbridgeReitz tr, Vec3f w, Vec2f u) {
    Vec3f wh = v3_norm((Vec3f){ tr.alpha_x * w.x, tr.alpha_y * w.y, w.z });
    if (wh.z < 0.0f) wh = v3_neg(wh);

    Vec3f t1 = (wh.z < 0.99999f) ? v3_norm(v3_cross((Vec3f){ 0.0f, 0.0f, 1.0f }, wh))
                                 : (Vec3f){ 1.0f, 0.0f, 0.0f };
    Vec3f t2 = v3_cross(wh, t1);

    Vec2f p = pbrt_sample_uniform_disk_polar(u);
    f32 h = c_sqrtf(f32_max(0.0f, 1.0f - p.x * p.x));
    p.y = f32_lerp((1.0f + wh.z) * 0.5f, h, p.y);

    f32 pz = c_sqrtf(f32_max(0.0f, 1.0f - p.x * p.x - p.y * p.y));
    Vec3f nh = v3_add(v3_add(v3_scale(t1, p.x), v3_scale(t2, p.y)), v3_scale(wh, pz));
    return v3_norm((Vec3f){ tr.alpha_x * nh.x, tr.alpha_y * nh.y, f32_max(1e-6f, nh.z) });
}

/* ============================================================================
 * BxDF Flags, TransportMode, BSDFSample & MeasuredBxDFData
 * ============================================================================ */

typedef enum PbrtTransportMode {
    PBRT_TRANSPORT_RADIANCE = 0,
    PBRT_TRANSPORT_IMPORTANCE = 1
} PbrtTransportMode;

enum PbrtReflTransFlags : u32 {
    PBRT_RT_UNSET        = 0,
    PBRT_RT_REFLECTION   = 1u << 0,
    PBRT_RT_TRANSMISSION = 1u << 1,
    PBRT_RT_ALL          = PBRT_RT_REFLECTION | PBRT_RT_TRANSMISSION
};

enum PbrtBxDFFlags : u32 {
    PBRT_BXDF_UNSET           = 0,
    PBRT_BXDF_REFLECTION      = 1u << 0,
    PBRT_BXDF_TRANSMISSION    = 1u << 1,
    PBRT_BXDF_DIFFUSE         = 1u << 2,
    PBRT_BXDF_GLOSSY          = 1u << 3,
    PBRT_BXDF_SPECULAR        = 1u << 4,
    PBRT_BXDF_DIFFUSE_REFL    = PBRT_BXDF_DIFFUSE  | PBRT_BXDF_REFLECTION,
    PBRT_BXDF_DIFFUSE_TRANS   = PBRT_BXDF_DIFFUSE  | PBRT_BXDF_TRANSMISSION,
    PBRT_BXDF_GLOSSY_REFL     = PBRT_BXDF_GLOSSY   | PBRT_BXDF_REFLECTION,
    PBRT_BXDF_GLOSSY_TRANS    = PBRT_BXDF_GLOSSY   | PBRT_BXDF_TRANSMISSION,
    PBRT_BXDF_SPECULAR_REFL   = PBRT_BXDF_SPECULAR | PBRT_BXDF_REFLECTION,
    PBRT_BXDF_SPECULAR_TRANS  = PBRT_BXDF_SPECULAR | PBRT_BXDF_TRANSMISSION,
    PBRT_BXDF_ALL             = PBRT_BXDF_DIFFUSE | PBRT_BXDF_GLOSSY | PBRT_BXDF_SPECULAR |
                                PBRT_BXDF_REFLECTION | PBRT_BXDF_TRANSMISSION
};

PBRT_INLINE bool bxdf_is_reflective(u32 f)   { return (f & PBRT_BXDF_REFLECTION) != 0; }
PBRT_INLINE bool bxdf_is_transmissive(u32 f) { return (f & PBRT_BXDF_TRANSMISSION) != 0; }
PBRT_INLINE bool bxdf_is_diffuse(u32 f)      { return (f & PBRT_BXDF_DIFFUSE) != 0; }
PBRT_INLINE bool bxdf_is_glossy(u32 f)       { return (f & PBRT_BXDF_GLOSSY) != 0; }
PBRT_INLINE bool bxdf_is_specular(u32 f)     { return (f & PBRT_BXDF_SPECULAR) != 0; }
PBRT_INLINE bool bxdf_is_non_specular(u32 f) { return (f & (PBRT_BXDF_DIFFUSE | PBRT_BXDF_GLOSSY)) != 0; }

typedef struct BSDFSample {
    SampledSpectrum f;
    Vec3f           wi;
    f32             pdf;
    u32             flags;
    f32             eta;
    bool            pdf_is_proportional;
    bool            valid;
} BSDFSample;

/* Dupuy-Jakob RGL Measured BRDF Data */
typedef struct MeasuredBxDFData {
    f32              *wavelengths;
    i32               n_wavelengths;
    bool              isotropic;
    PiecewiseLinear2D ndf;
    PiecewiseLinear2D sigma;
    PiecewiseLinear2D vndf;
    PiecewiseLinear2D luminance;
    PiecewiseLinear2D spectra;
} MeasuredBxDFData;

MeasuredBxDFData *pbrt_measured_brdf_load_mem(const u8 *buf, usize size);
MeasuredBxDFData *pbrt_measured_brdf_load_file(const char *path);
void              pbrt_measured_brdf_destroy(MeasuredBxDFData *data);

/* ============================================================================
 * Unified Tagged PbrtBxDF
 * ============================================================================ */

typedef enum PbrtBxDFKind {
    PBRT_BXDF_KIND_NONE = 0,
    PBRT_BXDF_KIND_DIFFUSE,
    PBRT_BXDF_KIND_DIFFUSE_TRANS,
    PBRT_BXDF_KIND_CONDUCTOR,
    PBRT_BXDF_KIND_DIELECTRIC,
    PBRT_BXDF_KIND_THIN_DIELECTRIC,
    PBRT_BXDF_KIND_COATED_DIFFUSE,
    PBRT_BXDF_KIND_COATED_CONDUCTOR,
    PBRT_BXDF_KIND_HAIR,
    PBRT_BXDF_KIND_NORMALIZED_FRESNEL,
    PBRT_BXDF_KIND_MEASURED
} PbrtBxDFKind;

typedef struct HairBxDFData {
    f32             h;
    f32             eta;
    SampledSpectrum sigma_a;
    f32             beta_m;
    f32             beta_n;
    f32             v[4];
    f32             s;
    f32             sin2k_alpha[3];
    f32             cos2k_alpha[3];
    /* Precomputed 4-lobe SIMD constants */
    f32x4           inv_v;
    f32x4           mp_c;
    i32x4           mp_small;
    f32             gamma_o;
    f32             cos_go;
    f32             inv_s;
    f32             inv_norm_s;
} HairBxDFData;

typedef struct LayeredBxDFData {
    TrowbridgeReitz top_tr;
    f32             top_eta;
    /* Bottom: Diffuse (R) or Conductor (bottom_tr, eta, k) */
    TrowbridgeReitz bottom_tr;
    SampledSpectrum bottom_r_or_eta;
    SampledSpectrum bottom_k;
    /* Interface medium & walk parameters */
    SampledSpectrum albedo;
    f32             thickness;
    f32             g;
    i32             max_depth;
    i32             n_samples;
    bool            two_sided;
    u32             seed;
} LayeredBxDFData;

typedef struct PbrtBxDF {
    PbrtBxDFKind kind;
    union {
        struct {
            SampledSpectrum R;
        } diffuse;
        struct {
            SampledSpectrum R;
            SampledSpectrum T;
        } diffuse_trans;
        struct {
            TrowbridgeReitz tr;
            SampledSpectrum eta;
            SampledSpectrum k;
        } conductor;
        struct {
            TrowbridgeReitz tr;
            f32             eta;
            bool            is_dispersive;
        } dielectric;
        struct {
            f32  eta;
            bool is_dispersive;
        } thin_dielectric;
        LayeredBxDFData layered;
        HairBxDFData    hair;
        struct {
            f32 eta;
        } norm_fresnel;
        struct {
            const MeasuredBxDFData *data;
            f32x4                   lambda;
        } measured;
    };
} PbrtBxDF;

/* Constructors */
PbrtBxDF pbrt_bxdf_diffuse(SampledSpectrum R);
PbrtBxDF pbrt_bxdf_diffuse_trans(SampledSpectrum R, SampledSpectrum T, f32 scale);
PbrtBxDF pbrt_bxdf_conductor(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k);
PbrtBxDF pbrt_bxdf_conductor_cu(TrowbridgeReitz tr, const SampledWavelengths *swl);
PbrtBxDF pbrt_bxdf_dielectric(f32 eta, TrowbridgeReitz tr);
/* Evaluates spectral IOR at hero wavelength and calls pbrt_swl_terminate_secondary(swl) */
PbrtBxDF pbrt_bxdf_dielectric_spectral(i32 eta_spec_id, TrowbridgeReitz tr, SampledWavelengths *swl);
PbrtBxDF pbrt_bxdf_thin_dielectric(f32 eta);
PbrtBxDF pbrt_bxdf_thin_dielectric_spectral(i32 eta_spec_id, SampledWavelengths *swl);
PbrtBxDF pbrt_bxdf_coated_diffuse(TrowbridgeReitz top_tr, f32 top_eta, SampledSpectrum R,
                                  f32 thickness, SampledSpectrum albedo, f32 g,
                                  i32 max_depth, i32 n_samples, bool two_sided);
PbrtBxDF pbrt_bxdf_coated_conductor(TrowbridgeReitz top_tr, f32 top_eta,
                                    TrowbridgeReitz bottom_tr, SampledSpectrum eta, SampledSpectrum k,
                                    f32 thickness, SampledSpectrum albedo, f32 g,
                                    i32 max_depth, i32 n_samples, bool two_sided);
PbrtBxDF pbrt_bxdf_hair(f32 h, f32 eta, SampledSpectrum sigma_a,
                        f32 beta_m, f32 beta_n, f32 alpha_deg);
PbrtBxDF pbrt_bxdf_normalized_fresnel(f32 eta);
PbrtBxDF pbrt_bxdf_measured(const MeasuredBxDFData *data, const SampledWavelengths *swl);

/* Hair helpers */
SampledSpectrum pbrt_hair_sigma_a_from_concentration(f32 ce, f32 cp, const SampledWavelengths *swl);
SampledSpectrum pbrt_hair_sigma_a_from_reflectance(SampledSpectrum c, f32 beta_n);

/* Unified BxDF dispatch */
u32             pbrt_bxdf_flags(const PbrtBxDF *bxdf);
bool            pbrt_bxdf_is_pure_delta(const PbrtBxDF *bxdf);
void            pbrt_bxdf_regularize(PbrtBxDF *bxdf);
SampledSpectrum pbrt_bxdf_f(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode);
f32             pbrt_bxdf_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode,
                              u32 sample_flags);
SampledSpectrum pbrt_bxdf_f_and_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi,
                                    PbrtTransportMode mode, u32 sample_flags, f32 *out_pdf);
BSDFSample      pbrt_bxdf_sample_f(const PbrtBxDF *bxdf, Vec3f wo, f32 uc, Vec2f u,
                                   PbrtTransportMode mode, u32 sample_flags);
BSDFSample      pbrt_bxdf_sample_f_swl(const PbrtBxDF *bxdf, Vec3f wo, f32 uc, Vec2f u,
                                       PbrtTransportMode mode, u32 sample_flags,
                                       SampledWavelengths *swl);

#endif /* PBRT_CORE_BXDF_H */
