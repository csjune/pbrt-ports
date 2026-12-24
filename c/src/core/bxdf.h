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
    Float d = cf_fma(wo.z, n.z, cf_fma(wo.x, n.x, wo.y * n.y));
    Float d2 = d + d;
    return (Vec3f){
        cf_fma(d2, n.x, -wo.x),
        cf_fma(d2, n.y, -wo.y),
        cf_fma(d2, n.z, -wo.z)
    };
}

PBRT_INLINE bool pbrt_refract(Vec3f wi, Vec3f n, Float eta, Float *etap_out, Vec3f *wt_out) {
    Float cos_theta_i = v3_dot_normal(wi, n);
    if (cos_theta_i < PBRT_F(0.0)) {
        eta = PBRT_F(1.0) / eta;
        cos_theta_i = -cos_theta_i;
        n = v3_neg(n);
    }
    Float sin2_theta_i = cf_max(PBRT_F(0.0), cf_fma(-cos_theta_i, cos_theta_i, PBRT_F(1.0)));
    Float sin2_theta_t = sin2_theta_i / (eta * eta);
    if (sin2_theta_t >= PBRT_F(1.0)) return false;
    Float cos_theta_t = cf_sqrt(PBRT_F(1.0) - sin2_theta_t);
    if (wt_out) {
        Float k = cos_theta_i / eta - cos_theta_t;
        *wt_out = vec3(cf_fma(k, n.x, -wi.x / eta),
                       cf_fma(k, n.y, -wi.y / eta),
                       cf_fma(k, n.z, -wi.z / eta));
    }
    if (etap_out) *etap_out = eta;
    return true;
}

PBRT_INLINE Float pbrt_fr_dielectric(Float cos_theta_i, Float eta) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
    cos_theta_i = cf_clamp(cos_theta_i, -PBRT_F(1.0), PBRT_F(1.0));
    if (cos_theta_i < PBRT_F(0.0)) {
        eta = PBRT_F(1.0) / eta;
        cos_theta_i = -cos_theta_i;
    }
    /* Match Refract at the critical angle. Multiplying by the squared
       reciprocal can change total internal reflection in either direction. */
    Float sin2_t = cf_fma(-cos_theta_i, cos_theta_i, PBRT_F(1.0)) / cf_sqr(eta);
    if (sin2_t >= PBRT_F(1.0)) return PBRT_F(1.0);
    Float cos_t = cf_safe_sqrt(PBRT_F(1.0) - sin2_t);
    /* CPU reference reuses the rounded incident product but contracts the
       transmitted product. Changing either changes the discrete BSDF PDF. */
    Float eci = eta * cos_theta_i;
    Float r_parl = (eci - cos_t) / (eci + cos_t);
    Float r_perp = cf_fma(-eta, cos_t, cos_theta_i) / cf_fma(eta, cos_t, cos_theta_i);
    return cf_fma(r_parl, r_parl, cf_sqr(r_perp)) / PBRT_F(2.0);
}

Float             pbrt_fr_complex_scalar(Float cos_theta_i, Float eta, Float k);
SampledSpectrum pbrt_fr_complex(Float cos_theta_i, SampledSpectrum eta, SampledSpectrum k);
Float             pbrt_fresnel_moment1(Float eta);
Float             pbrt_fresnel_moment2(Float eta);

typedef struct TrowbridgeReitz {
    Float alpha_x;
    Float alpha_y;
} TrowbridgeReitz;

PBRT_INLINE Float tr_roughness_to_alpha(Float roughness) {
    return cf_sqrt(cf_max(roughness, PBRT_F(0.0)));
}

PBRT_INLINE TrowbridgeReitz tr_make(Float alpha_x, Float alpha_y) {
    if (cf_max(alpha_x, alpha_y) >= PBRT_F(1e-3)) {
        alpha_x = cf_max(alpha_x, PBRT_F(1e-4));
        alpha_y = cf_max(alpha_y, PBRT_F(1e-4));
    }
    return (TrowbridgeReitz){ alpha_x, alpha_y };
}

PBRT_INLINE bool tr_is_smooth(TrowbridgeReitz tr) {
    return cf_max(tr.alpha_x, tr.alpha_y) < PBRT_F(1e-3);
}

/* Exact pbrt-v4 TrowbridgeReitzDistribution::Regularize() */
PBRT_INLINE void tr_regularize(TrowbridgeReitz *tr) {
    if (tr->alpha_x < PBRT_F(0.3)) tr->alpha_x = cf_clamp(PBRT_F(2.0) * tr->alpha_x, PBRT_F(0.1), PBRT_F(0.3));
    if (tr->alpha_y < PBRT_F(0.3)) tr->alpha_y = cf_clamp(PBRT_F(2.0) * tr->alpha_y, PBRT_F(0.1), PBRT_F(0.3));
}

/* Keep v4's angular evaluation: at the pole, z can round to 1 even
 * when x or y is nonzero. x*x + y*y is then not Sin2Theta(w). */
PBRT_INLINE Float tr_D(TrowbridgeReitz tr, Vec3f wm) {
    Float tan2 = pbrt_tan2_theta(wm);
    Float cos4 = cf_sqr(pbrt_cos2_theta(wm));
    if (cf_isinf(tan2) || cos4 < PBRT_F(1e-16)) return PBRT_F(0.0);
    Float cx = pbrt_cos_phi(wm) / tr.alpha_x;
    Float sy = pbrt_sin_phi(wm) / tr.alpha_y;
    Float one_plus_e = cf_fma(tan2, cf_fma(sy, sy, cx * cx), PBRT_F(1.0));
    return PBRT_F(1.0) / (PBRT_PI * tr.alpha_x * tr.alpha_y * cos4 * cf_sqr(one_plus_e));
}

PBRT_INLINE Float tr_lambda(TrowbridgeReitz tr, Vec3f w) {
    Float tan2 = pbrt_tan2_theta(w);
    if (cf_isinf(tan2)) return PBRT_F(0.0);
    Float cx = pbrt_cos_phi(w) * tr.alpha_x;
    Float sy = pbrt_sin_phi(w) * tr.alpha_y;
    Float alpha2 = cf_fma(sy, sy, cx * cx);
    return (cf_sqrt(cf_fma(alpha2, tan2, PBRT_F(1.0))) - PBRT_F(1.0)) * PBRT_F(0.5);
}

PBRT_INLINE Float tr_G1(TrowbridgeReitz tr, Vec3f w) {
    return PBRT_F(1.0) / (PBRT_F(1.0) + tr_lambda(tr, w));
}

PBRT_INLINE Float tr_G(TrowbridgeReitz tr, Vec3f wo, Vec3f wi) {
    return PBRT_F(1.0) / (PBRT_F(1.0) + tr_lambda(tr, wo) + tr_lambda(tr, wi));
}

PBRT_INLINE Float tr_D_wm(TrowbridgeReitz tr, Vec3f w, Vec3f wm) {
    return tr_G1(tr, w) / pbrt_abs_cos_theta(w) * tr_D(tr, wm) * cf_fabs(v3_dot_y_first(w, wm));
}

PBRT_INLINE Float tr_pdf(TrowbridgeReitz tr, Vec3f w, Vec3f wm) {
    return tr_D_wm(tr, w, wm);
}

PBRT_INLINE Vec3f tr_sample_wm(TrowbridgeReitz tr, Vec3f w, Vec2f u) {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
    Vec3f wh = v3_norm_y_first((Vec3f){ tr.alpha_x * w.x, tr.alpha_y * w.y, w.z });
    if (wh.z < PBRT_F(0.0)) wh = v3_neg(wh);

    Vec3f t1 = (wh.z < PBRT_F(0.99999)) ? v3_norm_y_first(v3_cross(vec3(0, 0, 1), wh))
                                 : vec3(1, 0, 0);
    Vec3f t2 = v3_cross(wh, t1);

    Vec2f p = pbrt_sample_uniform_disk_polar(u);
    Float px2 = p.x * p.x;
    Float h = cf_sqrt(cf_max(PBRT_F(0.0), PBRT_F(1.0) - px2));
    Float t = (PBRT_F(1.0) + wh.z) * PBRT_F(0.5);
    Float py = cf_fma(PBRT_F(1.0) - t, h, t * p.y);

    Float p2 = cf_fma(py, py, px2);
    Float pz2 = PBRT_F(1.0) - p2;
    Float pz = (pz2 > PBRT_F(0.0)) ? cf_sqrt(pz2) : PBRT_F(0.0);
    Vec3f nh = {
        cf_fma(pz, wh.x, cf_fma(py, t2.x, p.x * t1.x)),
        cf_fma(pz, wh.y, cf_fma(py, t2.y, p.x * t1.y)),
        cf_fma(pz, wh.z, cf_fma(py, t2.z, p.x * t1.z))
    };
    Float rx = tr.alpha_x * nh.x;
    Float ry = tr.alpha_y * nh.y;
    Float rz = cf_max(PBRT_F(1e-6), nh.z);
    Float xy2 = cf_fma(rx, rx, ry * ry);
    Float rz2 = rz * rz;
    Float len = cf_sqrt(xy2 + rz2);
    return (Vec3f){ rx / len, ry / len, rz / len };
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
    Float             pdf;
    u32             flags;
    Float             eta;
    bool            pdf_is_proportional;
    bool            valid;
} BSDFSample;

/* Dupuy-Jakob RGL Measured BRDF Data */
typedef struct MeasuredBxDFData {
    Float              *wavelengths;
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
    Float             h;
    Float             eta;
    SampledSpectrum sigma_a;
    Float             beta_m;
    Float             beta_n;
    Float             v[4];
    Float             s;
    Float             sin2k_alpha[3];
    Float             cos2k_alpha[3];
    /* Precomputed 4-lobe SIMD constants */
    Float4           inv_v;
    Float4           mp_c;
    FloatMask4      mp_small;
    Float             gamma_o;
    Float             cos_go;
    Float             inv_s;
    Float             inv_norm_s;
} HairBxDFData;

typedef struct LayeredBxDFData {
    TrowbridgeReitz top_tr;
    Float             top_eta;
    /* Bottom: Diffuse (R) or Conductor (bottom_tr, eta, k) */
    TrowbridgeReitz bottom_tr;
    SampledSpectrum bottom_r_or_eta;
    SampledSpectrum bottom_k;
    /* Interface medium & walk parameters */
    SampledSpectrum albedo;
    Float             thickness;
    Float             g;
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
            Float             eta;
            bool            is_dispersive;
        } dielectric;
        struct {
            Float  eta;
            bool is_dispersive;
        } thin_dielectric;
        LayeredBxDFData layered;
        HairBxDFData    hair;
        struct {
            Float eta;
        } norm_fresnel;
        struct {
            const MeasuredBxDFData *data;
            Float4                   lambda;
        } measured;
    };
} PbrtBxDF;

/* Constructors */
PbrtBxDF pbrt_bxdf_diffuse(SampledSpectrum R);
PbrtBxDF pbrt_bxdf_diffuse_trans(SampledSpectrum R, SampledSpectrum T, Float scale);
PbrtBxDF pbrt_bxdf_conductor(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k);
PbrtBxDF pbrt_bxdf_conductor_cu(TrowbridgeReitz tr, const SampledWavelengths *swl);
PbrtBxDF pbrt_bxdf_dielectric(Float eta, TrowbridgeReitz tr);
/* Evaluates spectral IOR at hero wavelength and calls pbrt_swl_terminate_secondary(swl) */
PbrtBxDF pbrt_bxdf_dielectric_spectral(i32 eta_spec_id, TrowbridgeReitz tr, SampledWavelengths *swl);
PbrtBxDF pbrt_bxdf_thin_dielectric(Float eta);
PbrtBxDF pbrt_bxdf_thin_dielectric_spectral(i32 eta_spec_id, SampledWavelengths *swl);
PbrtBxDF pbrt_bxdf_coated_diffuse(TrowbridgeReitz top_tr, Float top_eta, SampledSpectrum R,
                                  Float thickness, SampledSpectrum albedo, Float g,
                                  i32 max_depth, i32 n_samples, bool two_sided);
PbrtBxDF pbrt_bxdf_coated_conductor(TrowbridgeReitz top_tr, Float top_eta,
                                    TrowbridgeReitz bottom_tr, SampledSpectrum eta, SampledSpectrum k,
                                    Float thickness, SampledSpectrum albedo, Float g,
                                    i32 max_depth, i32 n_samples, bool two_sided);
PbrtBxDF pbrt_bxdf_hair(Float h, Float eta, SampledSpectrum sigma_a,
                        Float beta_m, Float beta_n, Float alpha_deg);
PbrtBxDF pbrt_bxdf_normalized_fresnel(Float eta);
PbrtBxDF pbrt_bxdf_measured(const MeasuredBxDFData *data, const SampledWavelengths *swl);

/* Hair helpers */
SampledSpectrum pbrt_hair_sigma_a_from_concentration(Float ce, Float cp, const SampledWavelengths *swl);
SampledSpectrum pbrt_hair_sigma_a_from_reflectance(SampledSpectrum c, Float beta_n);

/* Unified BxDF dispatch */
u32             pbrt_bxdf_flags(const PbrtBxDF *bxdf);
bool            pbrt_bxdf_is_pure_delta(const PbrtBxDF *bxdf);
void            pbrt_bxdf_regularize(PbrtBxDF *bxdf);
SampledSpectrum pbrt_bxdf_f(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode);
Float             pbrt_bxdf_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode,
                              u32 sample_flags);
SampledSpectrum pbrt_bxdf_f_and_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi,
                                    PbrtTransportMode mode, u32 sample_flags, Float *out_pdf);
BSDFSample      pbrt_bxdf_sample_f(const PbrtBxDF *bxdf, Vec3f wo, Float uc, Vec2f u,
                                   PbrtTransportMode mode, u32 sample_flags);
BSDFSample      pbrt_bxdf_sample_f_swl(const PbrtBxDF *bxdf, Vec3f wo, Float uc, Vec2f u,
                                       PbrtTransportMode mode, u32 sample_flags,
                                       SampledWavelengths *swl);

#endif /* PBRT_CORE_BXDF_H */
