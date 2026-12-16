/*
 * core/bxdf.c — Microfacet Optics, Fresnel & All pbrt-v4 BxDFs
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "core/bxdf.h"
#include "sys/mem.h"
#include "sys/io_fmt.h"

/* ============================================================================
 * Fresnel Functions & Moments
 * ============================================================================ */

/* pbrt_fr_dielectric is PBRT_INLINE in core/bxdf.h */

/* Exact complex Fresnel reflectance matching pbrt-v4 FrComplex(cosTheta_i, complex(eta, k)) */
f32 pbrt_fr_complex_scalar(f32 cos_theta_i, f32 eta, f32 k) {
    cos_theta_i = f32_clamp(cos_theta_i, 0.0f, 1.0f);
    f32 sin2_i = 1.0f - cos_theta_i * cos_theta_i;

    /* eta_c^2 = (eta^2 - k^2) + i*(2*eta*k); sin2_t = sin2_i / eta_c^2; z = 1 - sin2_t */
    f32 e2_r = eta * eta - k * k;
    f32 e2_i = 2.0f * eta * k;
    f32 e2_norm = e2_r * e2_r + e2_i * e2_i;

    f32 zr = 1.0f, zi = 0.0f;
    if (e2_norm > 0.0f) {
        f32 inv_n = sin2_i / e2_norm;
        zr = 1.0f - e2_r * inv_n;
        zi = e2_i * inv_n;
    }

    /* cos_t = sqrt(1 - sin2_t) in principal half-plane (re >= 0) */
    f32 mag = c_sqrtf(zr * zr + zi * zi);
    f32 ct_r = c_sqrtf(f32_max(0.0f, 0.5f * (mag + zr)));
    f32 ct_i = c_copysignf(c_sqrtf(f32_max(0.0f, 0.5f * (mag - zr))), zi);

    /* r_parl = (eta_c * cos_i - cos_t) / (eta_c * cos_i + cos_t) */
    f32 ec_r = eta * cos_theta_i;
    f32 ec_i = k * cos_theta_i;
    f32 np_r = ec_r - ct_r, np_i = ec_i - ct_i;
    f32 dp_r = ec_r + ct_r, dp_i = ec_i + ct_i;
    f32 r_parl_sq = (np_r * np_r + np_i * np_i) / f32_max(dp_r * dp_r + dp_i * dp_i, 1e-30f);

    /* r_perp = (cos_i - eta_c * cos_t) / (cos_i + eta_c * cos_t) */
    f32 ect_r = eta * ct_r - k * ct_i;
    f32 ect_i = eta * ct_i + k * ct_r;
    f32 ns_r = cos_theta_i - ect_r, ns_i = -ect_i;
    f32 ds_r = cos_theta_i + ect_r, ds_i =  ect_i;
    f32 r_perp_sq = (ns_r * ns_r + ns_i * ns_i) / f32_max(ds_r * ds_r + ds_i * ds_i, 1e-30f);

    return 0.5f * (r_parl_sq + r_perp_sq);
}

/* 4-wide SIMD cancellation-free complex Fresnel matching v4o/src/pbrt/util/scattering.h:94
 * (2 sqrtps + 2 divps across all 4 wavelengths simultaneously). */
SampledSpectrum pbrt_fr_complex(f32 cos_theta_i, SampledSpectrum eta, SampledSpectrum k) {
    f32 c  = f32_clamp(cos_theta_i, 0.0f, 1.0f);
    f32 c2 = c * c;
    f32 s2 = 1.0f - c2;
    f32 s4 = s2 * s2;

    f32x4 vc    = { c, c, c, c };
    f32x4 vc2   = { c2, c2, c2, c2 };
    f32x4 vs2   = { s2, s2, s2, s2 };
    f32x4 vs4   = { s4, s4, s4, s4 };
    f32x4 vzero = { 0.0f, 0.0f, 0.0f, 0.0f };
    f32x4 vone  = { 1.0f, 1.0f, 1.0f, 1.0f };

    f32x4 eta2     = eta * eta;
    f32x4 k2       = k * k;
    f32x4 t0       = (eta2 - k2) - vs2;
    f32x4 a2plusb2 = __builtin_elementwise_sqrt(t0 * t0 + 4.0f * eta2 * k2);
    f32x4 t1       = a2plusb2 + vc2;
    f32x4 half_sum = 0.5f * (a2plusb2 + t0);
    f32x4 a        = __builtin_elementwise_sqrt((half_sum > vzero) ? half_sum : vzero);
    f32x4 t2       = 2.0f * vc * a;

    f32x4 denom_rs = t1 + t2;
    f32x4 rs_raw   = (t1 - t2) / denom_rs;
    f32x4 rs       = (denom_rs > vzero) ? rs_raw : vone;

    f32x4 t3       = vc2 * a2plusb2 + vs4;
    f32x4 t4       = t2 * vs2;
    f32x4 denom_rp = t3 + t4;
    f32x4 rp_raw   = rs * ((t3 - t4) / denom_rp);
    f32x4 rp       = (denom_rp > vzero) ? rp_raw : rs;

    return 0.5f * (rp + rs);
}

f32 pbrt_fresnel_moment1(f32 eta) {
    f32 eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
    if (eta < 1.0f)
        return 0.45966f - 1.73965f * eta + 3.37668f * eta2 - 3.904945f * eta3 +
               2.49277f * eta4 - 0.68441f * eta5;
    else
        return -4.61686f + 11.1136f * eta - 10.4646f * eta2 + 5.11455f * eta3 -
               1.27198f * eta4 + 0.12746f * eta5;
}

f32 pbrt_fresnel_moment2(f32 eta) {
    f32 eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
    if (eta < 1.0f) {
        return 0.27614f - 0.87350f * eta + 1.12077f * eta2 - 0.65095f * eta3 +
               0.07883f * eta4 + 0.04860f * eta5;
    } else {
        f32 r_eta = 1.0f / eta, r_eta2 = r_eta * r_eta, r_eta3 = r_eta2 * r_eta;
        return -547.033f + 45.3087f * r_eta3 - 218.725f * r_eta2 + 458.843f * r_eta +
               404.557f * eta - 189.519f * eta2 + 54.9327f * eta3 - 9.00603f * eta4 +
               0.63942f * eta5;
    }
}

/* ============================================================================
 * Internal Primitive BxDF Evaluators (reused directly by LayeredBxDF)
 * ============================================================================ */

PBRT_INLINE BSDFSample bsdf_invalid(void) {
    BSDFSample s = {};
    s.eta = 1.0f;
    return s;
}

PBRT_INLINE BSDFSample bsdf_make(SampledSpectrum f, Vec3f wi, f32 pdf, u32 flags,
                                 f32 eta, bool pdf_prop) {
    return (BSDFSample){ f, wi, pdf, flags, eta, pdf_prop, true };
}

/* --- Diffuse --- */
PBRT_INLINE SampledSpectrum diffuse_f(SampledSpectrum R, Vec3f wo, Vec3f wi) {
    if (!pbrt_same_hemisphere(wo, wi)) return spec_zero();
    return R * PBRT_INV_PI;
}

PBRT_INLINE f32 diffuse_pdf(Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION) || !pbrt_same_hemisphere(wo, wi))
        return 0.0f;
    return pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
}

PBRT_INLINE BSDFSample diffuse_sample_f(SampledSpectrum R, Vec3f wo, Vec2f u, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
    Vec3f wi = pbrt_sample_cosine_hemisphere(u);
    if (wo.z < 0.0f) wi.z = -wi.z;
    f32 pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
    return bsdf_make(R * PBRT_INV_PI, wi, pdf, PBRT_BXDF_DIFFUSE_REFL, 1.0f, false);
}

/* --- Conductor --- */
PBRT_NOINLINE static SampledSpectrum conductor_f(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k,
                                                 Vec3f wo, Vec3f wi) {
    if (!pbrt_same_hemisphere(wo, wi) || tr_is_smooth(tr)) return spec_zero();
    f32 cos_o = pbrt_abs_cos_theta(wo), cos_i = pbrt_abs_cos_theta(wi);
    if (cos_o == 0.0f || cos_i == 0.0f) return spec_zero();
    Vec3f wm = v3_add(wi, wo);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) return spec_zero();
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));
    SampledSpectrum F = pbrt_fr_complex(v3_abs_dot(wo, wm), eta, k);
    return F * (tr_D(tr, wm) * tr_G(tr, wo, wi) / (4.0f * cos_i * cos_o));
}

PBRT_NOINLINE static f32 conductor_pdf(TrowbridgeReitz tr, Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION) || !pbrt_same_hemisphere(wo, wi) || tr_is_smooth(tr))
        return 0.0f;
    Vec3f wm = v3_add(wo, wi);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) return 0.0f;
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));
    if (wm.z < 0.0f) wm = v3_neg(wm);
    f32 wo_dot_wm = v3_abs_dot(wo, wm);
    if (wo_dot_wm == 0.0f) return 0.0f;
    return tr_G1(tr, wo) * tr_D(tr, wm) / (4.0f * pbrt_abs_cos_theta(wo));
}

PBRT_NOINLINE static BSDFSample conductor_sample_f(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k,
                                                   Vec3f wo, Vec2f u, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
    if (tr_is_smooth(tr)) {
        Vec3f wi = { -wo.x, -wo.y, wo.z };
        f32 cos_i = pbrt_abs_cos_theta(wi);
        if (cos_i == 0.0f) return bsdf_invalid();
        SampledSpectrum f = pbrt_fr_complex(cos_i, eta, k) * (1.0f / cos_i);
        return bsdf_make(f, wi, 1.0f, PBRT_BXDF_SPECULAR_REFL, 1.0f, false);
    }
    if (wo.z == 0.0f) return bsdf_invalid();
    Vec3f wm = tr_sample_wm(tr, wo, u);
    f32 wo_dot_wm = v3_dot(wo, wm);
    Vec3f wi = v3_sub(v3_scale(wm, 2.0f * wo_dot_wm), wo);
    if (!pbrt_same_hemisphere(wo, wi)) return bsdf_invalid();

    f32 cos_o = pbrt_abs_cos_theta(wo), cos_i = pbrt_abs_cos_theta(wi);
    if (cos_i == 0.0f || cos_o == 0.0f) return bsdf_invalid();
    f32 D     = tr_D(tr, wm);
    f32 lam_o = tr_lambda(tr, wo);
    f32 lam_i = tr_lambda(tr, wi);
    f32 abs_wom = c_fabsf(wo_dot_wm);
    f32 inv_4co = 0.25f / cos_o;
    f32 pdf = (abs_wom > 0.0f) ? (D * inv_4co / (1.0f + lam_o)) : 0.0f;
    SampledSpectrum F = pbrt_fr_complex(abs_wom, eta, k);
    SampledSpectrum f = F * (D * inv_4co / ((1.0f + lam_o + lam_i) * cos_i));
    return bsdf_make(f, wi, pdf, PBRT_BXDF_GLOSSY_REFL, 1.0f, false);
}

/* --- Dielectric --- */
PBRT_INLINE u32 dielectric_flags(f32 eta, TrowbridgeReitz tr) {
    u32 f = (eta == 1.0f) ? PBRT_BXDF_TRANSMISSION : (PBRT_BXDF_REFLECTION | PBRT_BXDF_TRANSMISSION);
    return f | (tr_is_smooth(tr) ? PBRT_BXDF_SPECULAR : PBRT_BXDF_GLOSSY);
}

PBRT_NOINLINE static SampledSpectrum dielectric_f(f32 eta, f32 inv_eta, TrowbridgeReitz tr, Vec3f wo, Vec3f wi,
                                                  PbrtTransportMode mode) {
    if (eta == 1.0f || tr_is_smooth(tr)) return spec_zero();
    f32 cos_o = pbrt_cos_theta(wo), cos_i = pbrt_cos_theta(wi);
    if (cos_o == 0.0f || cos_i == 0.0f) return spec_zero();
    bool reflect = (cos_i * cos_o) > 0.0f;
    f32 etap = 1.0f, inv_etap = 1.0f;
    if (!reflect) {
        if (cos_o > 0.0f) { etap = eta; inv_etap = inv_eta; }
        else              { inv_etap = eta; etap = inv_eta; }
    }

    Vec3f wm = v3_add(v3_scale(wi, etap), wo);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) return spec_zero();
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));
    if (wm.z < 0.0f) wm = v3_neg(wm);

    f32 wi_dot_wm = v3_dot(wm, wi);
    f32 wo_dot_wm = v3_dot(wm, wo);
    if (wi_dot_wm * cos_i < 0.0f || wo_dot_wm * cos_o < 0.0f)
        return spec_zero();

    f32 F = pbrt_fr_dielectric_inv(wo_dot_wm, eta, inv_eta);
    if (reflect) {
        return spec_splat(tr_D(tr, wm) * tr_G(tr, wo, wi) * F /
                          c_fabsf(4.0f * cos_i * cos_o));
    } else {
        f32 denom = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap) * cos_i * cos_o;
        if (denom == 0.0f) return spec_zero();
        f32 ft = tr_D(tr, wm) * (1.0f - F) * tr_G(tr, wo, wi) *
                 c_fabsf(wi_dot_wm * wo_dot_wm / denom);
        if (mode == PBRT_TRANSPORT_RADIANCE) ft *= (inv_etap * inv_etap);
        return spec_splat(ft);
    }
}

PBRT_NOINLINE static f32 dielectric_pdf(f32 eta, f32 inv_eta, TrowbridgeReitz tr, Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (eta == 1.0f || tr_is_smooth(tr)) return 0.0f;
    f32 cos_o = pbrt_cos_theta(wo), cos_i = pbrt_cos_theta(wi);
    if (cos_o == 0.0f || cos_i == 0.0f) return 0.0f;
    bool reflect = (cos_i * cos_o) > 0.0f;
    f32 etap = 1.0f, inv_etap = 1.0f;
    if (!reflect) {
        if (cos_o > 0.0f) { etap = eta; inv_etap = inv_eta; }
        else              { inv_etap = eta; etap = inv_eta; }
    }

    Vec3f wm = v3_add(v3_scale(wi, etap), wo);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) return 0.0f;
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));
    if (wm.z < 0.0f) wm = v3_neg(wm);

    f32 wi_dot_wm = v3_dot(wm, wi);
    f32 wo_dot_wm = v3_dot(wm, wo);
    if (wi_dot_wm * cos_i < 0.0f || wo_dot_wm * cos_o < 0.0f)
        return 0.0f;

    f32 R = pbrt_fr_dielectric_inv(wo_dot_wm, eta, inv_eta);
    f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? R : 0.0f;
    f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? (1.0f - R) : 0.0f;
    f32 ps = pr + pt;
    if (ps == 0.0f) return 0.0f;

    f32 D    = tr_D(tr, wm);
    f32 G1_o = tr_G1(tr, wo);
    if (reflect) {
        if (wo_dot_wm == 0.0f) return 0.0f;
        return (D * G1_o / (4.0f * c_fabsf(cos_o))) * (pr / ps);
    } else {
        f32 denom = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap);
        if (denom == 0.0f) return 0.0f;
        f32 dwm_dwi = c_fabsf(wi_dot_wm) / denom;
        return (G1_o / c_fabsf(cos_o) * D * c_fabsf(wo_dot_wm)) * dwm_dwi * (pt / ps);
    }
}

PBRT_NOINLINE static BSDFSample dielectric_sample_f(f32 eta, f32 inv_eta, TrowbridgeReitz tr, Vec3f wo, f32 uc, Vec2f u,
                                                    PbrtTransportMode mode, u32 sample_flags) {
    if (eta == 1.0f || tr_is_smooth(tr)) {
        f32 cos_o = pbrt_cos_theta(wo);
        f32 etap, inv_etap, cos_i_abs, cos_t;
        bool tir;
        f32 R = pbrt_fr_dielectric_snell(cos_o, eta, inv_eta, &etap, &inv_etap, &cos_i_abs, &cos_t, &tir);
        f32 T = 1.0f - R;
        f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? R : 0.0f;
        f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? T : 0.0f;
        f32 ps = pr + pt;
        if (ps == 0.0f) return bsdf_invalid();

        if (uc * ps < pr) {
            Vec3f wi = { -wo.x, -wo.y, wo.z };
            f32 abs_ci = pbrt_abs_cos_theta(wi);
            if (abs_ci == 0.0f) return bsdf_invalid();
            return bsdf_make(spec_splat(R / abs_ci), wi, pr / ps,
                             PBRT_BXDF_SPECULAR_REFL, 1.0f, false);
        } else {
            if (tir) return bsdf_invalid();
            f32 nz = (cos_o < 0.0f) ? -1.0f : 1.0f;
            Vec3f wi = {
                -wo.x * inv_etap,
                -wo.y * inv_etap,
                -wo.z * inv_etap + (cos_i_abs * inv_etap - cos_t) * nz
            };
            f32 abs_ci = pbrt_abs_cos_theta(wi);
            if (abs_ci == 0.0f) return bsdf_invalid();
            f32 ft = T / abs_ci;
            if (mode == PBRT_TRANSPORT_RADIANCE) ft *= (inv_etap * inv_etap);
            return bsdf_make(spec_splat(ft), wi, pt / ps,
                             PBRT_BXDF_SPECULAR_TRANS, etap, false);
        }
    } else {
        Vec3f wm = tr_sample_wm(tr, wo, u);
        f32 wo_dot_wm = v3_dot(wo, wm);
        f32 etap, inv_etap, cos_i_abs, cos_t;
        bool tir;
        f32 R = pbrt_fr_dielectric_snell(wo_dot_wm, eta, inv_eta, &etap, &inv_etap, &cos_i_abs, &cos_t, &tir);
        f32 T = 1.0f - R;
        f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? R : 0.0f;
        f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? T : 0.0f;
        f32 ps = pr + pt;
        if (ps == 0.0f) return bsdf_invalid();

        if (uc * ps < pr) {
            Vec3f wi = v3_sub(v3_scale(wm, 2.0f * wo_dot_wm), wo);
            if (!pbrt_same_hemisphere(wo, wi)) return bsdf_invalid();
            if (wo_dot_wm == 0.0f) return bsdf_invalid();
            f32 D     = tr_D(tr, wm);
            f32 lam_o = tr_lambda(tr, wo);
            f32 lam_i = tr_lambda(tr, wi);
            f32 abs_wo = c_fabsf(wo.z);
            f32 inv_4co = 0.25f / abs_wo;
            f32 pdf  = (D * inv_4co / (1.0f + lam_o)) * (pr / ps);
            f32 fval = (D * R * inv_4co) / ((1.0f + lam_o + lam_i) * c_fabsf(wi.z));
            return bsdf_make(spec_splat(fval), wi, pdf, PBRT_BXDF_GLOSSY_REFL, 1.0f, false);
        } else {
            if (tir) return bsdf_invalid();
            Vec3f n_eff = (wo_dot_wm < 0.0f) ? v3_neg(wm) : wm;
            Vec3f wi = v3_add(v3_scale(wo, -inv_etap),
                              v3_scale(n_eff, cos_i_abs * inv_etap - cos_t));
            if (pbrt_same_hemisphere(wo, wi) || wi.z == 0.0f)
                return bsdf_invalid();
            f32 wi_dot_wm = v3_dot(wi, wm);
            f32 denom = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap);
            if (denom == 0.0f) return bsdf_invalid();
            f32 D     = tr_D(tr, wm);
            f32 lam_o = tr_lambda(tr, wo);
            f32 lam_i = tr_lambda(tr, wi);
            f32 abs_wo = c_fabsf(wo.z);
            f32 num_abs = c_fabsf(wi_dot_wm * wo_dot_wm);
            f32 inv_denom_abs_wo = 1.0f / (denom * abs_wo);
            f32 pdf = (D * num_abs * inv_denom_abs_wo / (1.0f + lam_o)) * (pt / ps);
            f32 ft  = (T * D * num_abs * inv_denom_abs_wo) / ((1.0f + lam_o + lam_i) * c_fabsf(wi.z));
            if (mode == PBRT_TRANSPORT_RADIANCE) ft *= (inv_etap * inv_etap);
            return bsdf_make(spec_splat(ft), wi, pdf, PBRT_BXDF_GLOSSY_TRANS, etap, false);
        }
    }
}

/* Deterministic smooth dielectric refraction helper (shared by layered_f & layered_pdf) */
PBRT_INLINE bool dielectric_smooth_trans(f32 eta, f32 inv_eta, Vec3f wo,
                                         Vec3f *out_wi, f32 *out_T, f32 *out_inv_etap) {
    f32 cos_o = pbrt_cos_theta(wo);
    f32 etap, inv_etap, cos_i_abs, cos_t;
    bool tir;
    f32 R = pbrt_fr_dielectric_snell(cos_o, eta, inv_eta, &etap, &inv_etap, &cos_i_abs, &cos_t, &tir);
    f32 T = 1.0f - R;
    if (tir || !(T > 0.0f)) return false;
    f32 nz = (cos_o < 0.0f) ? -1.0f : 1.0f;
    Vec3f wi = {
        -wo.x * inv_etap,
        -wo.y * inv_etap,
        -wo.z * inv_etap + (cos_i_abs * inv_etap - cos_t) * nz
    };
    if (wi.z == 0.0f) return false;
    *out_wi = wi;
    if (out_T) *out_T = T;
    if (out_inv_etap) *out_inv_etap = inv_etap;
    return true;
}

/* Outlined lightweight transmission-only dielectric sampler for LayeredBxDF::PDF
 * (skips tr_lambda(wi) and ft, and skips tr_D + tr_lambda(wo) when out_pdf == nullptr). */
PBRT_NOINLINE static bool dielectric_sample_trans_dir(f32 eta, f32 inv_eta, TrowbridgeReitz tr,
                                                      Vec3f wo, Vec2f u, Vec3f *out_wi, f32 *out_pdf) {
    if (eta == 1.0f || tr_is_smooth(tr)) {
        if (!dielectric_smooth_trans(eta, inv_eta, wo, out_wi, nullptr, nullptr))
            return false;
        if (out_pdf) *out_pdf = 1.0f;
        return true;
    }
    Vec3f wm = tr_sample_wm(tr, wo, u);
    f32 wo_dot_wm = v3_dot(wo, wm);
    f32 etap, inv_etap, cos_i_abs, cos_t;
    bool tir;
    f32 R = pbrt_fr_dielectric_snell(wo_dot_wm, eta, inv_eta, &etap, &inv_etap, &cos_i_abs, &cos_t, &tir);
    if (tir || R >= 1.0f) return false;
    Vec3f n_eff = (wo_dot_wm < 0.0f) ? v3_neg(wm) : wm;
    Vec3f wi = v3_add(v3_scale(wo, -inv_etap),
                      v3_scale(n_eff, cos_i_abs * inv_etap - cos_t));
    if (pbrt_same_hemisphere(wo, wi) || wi.z == 0.0f) return false;
    f32 wm_z2 = wm.z * wm.z;
    if (wm_z2 * wm_z2 < 1e-16f) return false;
    f32 wi_dot_wm = v3_dot(wi, wm);
    if (out_pdf) {
        f32 denom = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap);
        if (denom == 0.0f) return false;
        f32 D = tr_D(tr, wm);
        f32 lam_o = tr_lambda(tr, wo);
        f32 pdf = (D * c_fabsf(wi_dot_wm * wo_dot_wm)) / (denom * c_fabsf(wo.z) * (1.0f + lam_o));
        if (!(pdf > 0.0f)) return false;
        *out_pdf = pdf;
    } else {
        if (wi_dot_wm == 0.0f || wo_dot_wm == 0.0f) return false;
    }
    *out_wi = wi;
    return true;
}

/* Outlined lightweight transmission-only dielectric sampler returning cancelled beta = f * |wi.z| / pdf */
PBRT_NOINLINE static bool dielectric_sample_trans_beta(f32 eta, f32 inv_eta, TrowbridgeReitz tr,
                                                       Vec3f wo, Vec2f u, PbrtTransportMode mode,
                                                       Vec3f *out_wi, f32 *out_beta) {
    if (eta == 1.0f || tr_is_smooth(tr)) {
        f32 T, inv_etap;
        if (!dielectric_smooth_trans(eta, inv_eta, wo, out_wi, &T, &inv_etap))
            return false;
        *out_beta = (mode == PBRT_TRANSPORT_RADIANCE) ? (T * inv_etap * inv_etap) : T;
        return true;
    }
    Vec3f wm = tr_sample_wm(tr, wo, u);
    f32 wo_dot_wm = v3_dot(wo, wm);
    f32 etap, inv_etap, cos_i_abs, cos_t;
    bool tir;
    f32 R = pbrt_fr_dielectric_snell(wo_dot_wm, eta, inv_eta, &etap, &inv_etap, &cos_i_abs, &cos_t, &tir);
    f32 T = 1.0f - R;
    if (tir || !(T > 0.0f)) return false;
    Vec3f n_eff = (wo_dot_wm < 0.0f) ? v3_neg(wm) : wm;
    Vec3f wi = v3_add(v3_scale(wo, -inv_etap),
                      v3_scale(n_eff, cos_i_abs * inv_etap - cos_t));
    if (pbrt_same_hemisphere(wo, wi) || wi.z == 0.0f) return false;
    f32 wm_z2 = wm.z * wm.z;
    if (wm_z2 * wm_z2 < 1e-16f) return false;
    f32 wi_dot_wm = v3_dot(wi, wm);
    if (wi_dot_wm == 0.0f || wo_dot_wm == 0.0f) return false;
    f32 lam_o = tr_lambda(tr, wo);
    f32 lam_i = tr_lambda(tr, wi);
    f32 b = T * (1.0f + lam_o) / (1.0f + lam_o + lam_i);
    if (mode == PBRT_TRANSPORT_RADIANCE) b *= (inv_etap * inv_etap);
    *out_wi = wi;
    *out_beta = b;
    return true;
}

/* Outlined transmission-only dielectric sampler returning scalar (wi, ft, pdf) without BSDFSample */
PBRT_NOINLINE static bool dielectric_sample_trans_f_pdf(f32 eta, f32 inv_eta, TrowbridgeReitz tr,
                                                        Vec3f wo, Vec2f u, PbrtTransportMode mode,
                                                        Vec3f *out_wi, f32 *out_f, f32 *out_pdf) {
    if (eta == 1.0f || tr_is_smooth(tr)) {
        f32 T, inv_etap;
        Vec3f wi;
        if (!dielectric_smooth_trans(eta, inv_eta, wo, &wi, &T, &inv_etap))
            return false;
        f32 ft = T / c_fabsf(wi.z);
        if (mode == PBRT_TRANSPORT_RADIANCE) ft *= (inv_etap * inv_etap);
        if (!(ft > 0.0f)) return false;
        *out_wi  = wi;
        *out_f   = ft;
        *out_pdf = 1.0f;
        return true;
    }
    Vec3f wm = tr_sample_wm(tr, wo, u);
    f32 wo_dot_wm = v3_dot(wo, wm);
    f32 etap, inv_etap, cos_i_abs, cos_t;
    bool tir;
    f32 R = pbrt_fr_dielectric_snell(wo_dot_wm, eta, inv_eta, &etap, &inv_etap, &cos_i_abs, &cos_t, &tir);
    f32 T = 1.0f - R;
    if (tir || !(T > 0.0f)) return false;
    Vec3f n_eff = (wo_dot_wm < 0.0f) ? v3_neg(wm) : wm;
    Vec3f wi = v3_add(v3_scale(wo, -inv_etap),
                      v3_scale(n_eff, cos_i_abs * inv_etap - cos_t));
    if (pbrt_same_hemisphere(wo, wi) || wi.z == 0.0f) return false;
    f32 wi_dot_wm = v3_dot(wi, wm);
    f32 denom = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap);
    if (denom == 0.0f) return false;
    f32 D     = tr_D(tr, wm);
    f32 lam_o = tr_lambda(tr, wo);
    f32 lam_i = tr_lambda(tr, wi);
    f32 num_abs = c_fabsf(wi_dot_wm * wo_dot_wm);
    f32 inv_denom_abs_wo = 1.0f / (denom * c_fabsf(wo.z));
    f32 pdf = (D * num_abs * inv_denom_abs_wo) / (1.0f + lam_o);
    f32 ft  = (T * D * num_abs * inv_denom_abs_wo) / ((1.0f + lam_o + lam_i) * c_fabsf(wi.z));
    if (mode == PBRT_TRANSPORT_RADIANCE) ft *= (inv_etap * inv_etap);
    if (!(ft > 0.0f) || !(pdf > 0.0f)) return false;
    *out_wi  = wi;
    *out_f   = ft;
    *out_pdf = pdf;
    return true;
}

/* Outlined reflection-only dielectric sampler returning cancelled beta = f * |wi.z| / pdf */
PBRT_NOINLINE static bool dielectric_sample_refl_beta(f32 eta, f32 inv_eta, TrowbridgeReitz tr,
                                                      Vec3f wo, Vec2f u, Vec3f *out_wi, f32 *out_beta) {
    if (eta == 1.0f || tr_is_smooth(tr)) {
        f32 R = pbrt_fr_dielectric_inv(pbrt_cos_theta(wo), eta, inv_eta);
        if (!(R > 0.0f) || wo.z == 0.0f) return false;
        *out_wi   = (Vec3f){ -wo.x, -wo.y, wo.z };
        *out_beta = R;
        return true;
    }
    Vec3f wm = tr_sample_wm(tr, wo, u);
    f32 wo_dot_wm = v3_dot(wo, wm);
    if (wo_dot_wm == 0.0f) return false;
    f32 R = pbrt_fr_dielectric_inv(wo_dot_wm, eta, inv_eta);
    if (!(R > 0.0f)) return false;
    Vec3f wi = v3_sub(v3_scale(wm, 2.0f * wo_dot_wm), wo);
    if (!pbrt_same_hemisphere(wo, wi) || wi.z == 0.0f) return false;
    f32 wm_z2 = wm.z * wm.z;
    if (wm_z2 * wm_z2 < 1e-16f) return false;
    f32 lam_o = tr_lambda(tr, wo);
    f32 lam_i = tr_lambda(tr, wi);
    *out_wi   = wi;
    *out_beta = R * (1.0f + lam_o) / (1.0f + lam_o + lam_i);
    return true;
}

PBRT_NOINLINE static SampledSpectrum conductor_f_and_pdf(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k,
                                                         Vec3f wo, Vec3f wi, u32 sample_flags, f32 *out_pdf) {
    if (!pbrt_same_hemisphere(wo, wi) || tr_is_smooth(tr)) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    f32 cos_o = pbrt_abs_cos_theta(wo), cos_i = pbrt_abs_cos_theta(wi);
    if (cos_o == 0.0f || cos_i == 0.0f) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    Vec3f wm = v3_add(wi, wo);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));
    if (wm.z < 0.0f) wm = v3_neg(wm);

    f32 D     = tr_D(tr, wm);
    f32 lam_o = tr_lambda(tr, wo);
    f32 lam_i = tr_lambda(tr, wi);
    f32 G     = 1.0f / (1.0f + lam_o + lam_i);
    if (out_pdf) {
        if (sample_flags & PBRT_RT_REFLECTION) {
            f32 G1_o = 1.0f / (1.0f + lam_o);
            *out_pdf = (D * G1_o) / (4.0f * cos_o);
        } else {
            *out_pdf = 0.0f;
        }
    }
    SampledSpectrum F = pbrt_fr_complex(v3_abs_dot(wo, wm), eta, k);
    return F * (D * G / (4.0f * cos_i * cos_o));
}

PBRT_NOINLINE static SampledSpectrum dielectric_f_and_pdf(f32 eta, f32 inv_eta, TrowbridgeReitz tr, Vec3f wo, Vec3f wi,
                                                          PbrtTransportMode mode, u32 sample_flags,
                                                          f32 *out_pdf) {
    if (eta == 1.0f || tr_is_smooth(tr)) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    f32 cos_o = pbrt_cos_theta(wo), cos_i = pbrt_cos_theta(wi);
    if (cos_o == 0.0f || cos_i == 0.0f) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    bool reflect = (cos_i * cos_o) > 0.0f;
    f32 etap = 1.0f, inv_etap = 1.0f;
    if (!reflect) {
        if (cos_o > 0.0f) { etap = eta; inv_etap = inv_eta; }
        else              { inv_etap = eta; etap = inv_eta; }
    }

    Vec3f wm = v3_add(v3_scale(wi, etap), wo);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));
    if (wm.z < 0.0f) wm = v3_neg(wm);

    f32 wi_dot_wm = v3_dot(wm, wi);
    f32 wo_dot_wm = v3_dot(wm, wo);
    if (wi_dot_wm * cos_i < 0.0f || wo_dot_wm * cos_o < 0.0f) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }

    f32 F     = pbrt_fr_dielectric_inv(wo_dot_wm, eta, inv_eta);
    f32 D     = tr_D(tr, wm);
    f32 lam_o = tr_lambda(tr, wo);
    f32 lam_i = tr_lambda(tr, wi);
    f32 G     = 1.0f / (1.0f + lam_o + lam_i);
    f32 abs_o = c_fabsf(cos_o);

    if (out_pdf) {
        f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? F : 0.0f;
        f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? (1.0f - F) : 0.0f;
        f32 ps = pr + pt;
        if (ps == 0.0f) {
            *out_pdf = 0.0f;
        } else {
            f32 G1_o = 1.0f / (1.0f + lam_o);
            if (reflect) {
                *out_pdf = (D * G1_o / (4.0f * abs_o)) * (pr / ps);
            } else {
                f32 denom_t = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap);
                if (denom_t == 0.0f) {
                    *out_pdf = 0.0f;
                } else {
                    f32 d_wm_o = (G1_o / abs_o) * D * c_fabsf(wo_dot_wm);
                    *out_pdf = d_wm_o * (c_fabsf(wi_dot_wm) / denom_t) * (pt / ps);
                }
            }
        }
    }

    if (reflect) {
        return spec_splat(D * G * F / c_fabsf(4.0f * cos_i * cos_o));
    } else {
        f32 denom = f32_sqr(wi_dot_wm + wo_dot_wm * inv_etap) * cos_i * cos_o;
        if (denom == 0.0f) return spec_zero();
        f32 ft = D * (1.0f - F) * G * c_fabsf(wi_dot_wm * wo_dot_wm / denom);
        if (mode == PBRT_TRANSPORT_RADIANCE) ft *= (inv_etap * inv_etap);
        return spec_splat(ft);
    }
}

/* ============================================================================
 * LayeredBxDF (CoatedDiffuse & CoatedConductor) with Exact #551 MIS Consistency
 * ============================================================================ */

static PbrtTransportMode flip_mode(PbrtTransportMode m) {
    return (m == PBRT_TRANSPORT_RADIANCE) ? PBRT_TRANSPORT_IMPORTANCE : PBRT_TRANSPORT_RADIANCE;
}

static f32 layered_tr(f32 dz, Vec3f w) {
    if (c_fabsf(dz) <= PBRT_FLOAT_MIN) return 1.0f;
    return c_fast_expf(-c_fabsf(dz / w.z));
}

static u32 layered_iface_flags(const LayeredBxDFData *ld, bool is_conductor, bool is_top) {
    if (is_top) return dielectric_flags(ld->top_eta, ld->top_tr);
    if (is_conductor)
        return tr_is_smooth(ld->bottom_tr) ? PBRT_BXDF_SPECULAR_REFL : PBRT_BXDF_GLOSSY_REFL;
    return spec_any_nonzero(ld->bottom_r_or_eta) ? PBRT_BXDF_DIFFUSE_REFL : PBRT_BXDF_UNSET;
}

static SampledSpectrum layered_bottom_f(const LayeredBxDFData *ld, bool is_conductor,
                                        Vec3f wo, Vec3f wi) {
    return is_conductor
               ? conductor_f(ld->bottom_tr, ld->bottom_r_or_eta, ld->bottom_k, wo, wi)
               : diffuse_f(ld->bottom_r_or_eta, wo, wi);
}

static f32 layered_bottom_pdf(const LayeredBxDFData *ld, bool is_conductor,
                              Vec3f wo, Vec3f wi, u32 sample_flags) {
    return is_conductor
               ? conductor_pdf(ld->bottom_tr, wo, wi, sample_flags)
               : diffuse_pdf(wo, wi, sample_flags);
}

static SampledSpectrum layered_bottom_f_and_pdf(const LayeredBxDFData *ld, bool is_conductor,
                                                Vec3f wo, Vec3f wi, u32 sample_flags, f32 *out_pdf) {
    if (is_conductor)
        return conductor_f_and_pdf(ld->bottom_tr, ld->bottom_r_or_eta, ld->bottom_k,
                                   wo, wi, sample_flags, out_pdf);
    if (out_pdf) *out_pdf = diffuse_pdf(wo, wi, sample_flags);
    return diffuse_f(ld->bottom_r_or_eta, wo, wi);
}

static BSDFSample layered_bottom_sample_f(const LayeredBxDFData *ld, bool is_conductor,
                                          Vec3f wo, Vec2f u, u32 sample_flags) {
    return is_conductor
               ? conductor_sample_f(ld->bottom_tr, ld->bottom_r_or_eta, ld->bottom_k, wo, u, sample_flags)
               : diffuse_sample_f(ld->bottom_r_or_eta, wo, u, sample_flags);
}

/* Lightweight direction+PDF bottom reflector sampler for LayeredBxDF::PDF
 * (avoids complex Fresnel and tr_lambda(wi) on rough conductors). */
PBRT_NOINLINE static bool layered_bottom_sample_dir(const LayeredBxDFData *ld, bool is_conductor,
                                                    Vec3f wo, Vec2f u,
                                                    Vec3f *out_wi, f32 *out_pdf) {
    if (!is_conductor) {
        if (!spec_any_nonzero(ld->bottom_r_or_eta)) return false;
        Vec3f wi = pbrt_sample_cosine_hemisphere(u);
        if (wo.z < 0.0f) wi.z = -wi.z;
        f32 pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
        if (!(pdf > 0.0f)) return false;
        *out_wi  = wi;
        *out_pdf = pdf;
        return true;
    }
    if (!spec_any_nonzero(ld->bottom_k) &&
        !spec_any_nonzero(ld->bottom_r_or_eta - spec_splat(1.0f)))
        return false;
    if (tr_is_smooth(ld->bottom_tr)) {
        if (wo.z == 0.0f) return false;
        *out_wi  = (Vec3f){ -wo.x, -wo.y, wo.z };
        *out_pdf = 1.0f;
        return true;
    }
    if (wo.z == 0.0f) return false;
    Vec3f wm = tr_sample_wm(ld->bottom_tr, wo, u);
    f32 wo_dot_wm = v3_dot(wo, wm);
    Vec3f wi = v3_sub(v3_scale(wm, 2.0f * wo_dot_wm), wo);
    if (!pbrt_same_hemisphere(wo, wi) || wi.z == 0.0f || wo_dot_wm == 0.0f)
        return false;
    f32 D = tr_D(ld->bottom_tr, wm);
    if (!(D > 0.0f)) return false;
    f32 lam_o = tr_lambda(ld->bottom_tr, wo);
    f32 pdf = D * (0.25f / c_fabsf(wo.z)) / (1.0f + lam_o);
    if (!(pdf > 0.0f)) return false;
    *out_wi  = wi;
    *out_pdf = pdf;
    return true;
}

static u64 hash_seed_vec3(u32 seed, Vec3f v) {
    struct { u32 s; f32 x, y, z; } key = { seed, v.x, v.y, v.z };
    return pbrt_murmur_hash64a(&key, sizeof(key), 0);
}

static u64 hash_vec3(Vec3f v) {
    f32 key[3] = { v.x, v.y, v.z };
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

static u64 hash_uc_u(f32 uc, Vec2f u) {
    f32 key[3] = { uc, u.x, u.y };
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

/* Outlined volume-scattering step for coated layers with nonzero medium albedo.
 * Returns true if the depth iteration was consumed (scatter or zero-step continue). */
PBRT_NOINLINE static bool layered_f_volume_step(
    const LayeredBxDFData *ld, bool top_is_smooth,
    Vec3f wi, Vec3f wis_wi, f32 wis_f, f32 wis_pdf, PbrtTransportMode mode,
    PbrtRNG *rng, f32 *z_io, Vec3f *w_io, SampledSpectrum *beta_io, SampledSpectrum *f_io) {
    f32 z = *z_io;
    Vec3f w = *w_io;
    f32 dz = pbrt_sample_exponential(pbrt_rng_f32(rng), 1.0f / c_fabsf(w.z));
    f32 zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
    if (z == zp) return true;
    if (0.0f < zp && zp < ld->thickness) {
        f32 exit_z = ld->thickness;
        f32 ph_val = pbrt_hg_p(v3_dot(v3_neg(w), v3_neg(wis_wi)), ld->g);
        f32 wt = top_is_smooth ? 1.0f : pbrt_power_heuristic(1, wis_pdf, 1, ph_val);
        *f_io = *f_io + (*beta_io) * ld->albedo *
                        (wis_f * ph_val * wt * layered_tr(zp - exit_z, wis_wi) / wis_pdf);

        Vec2f up = { pbrt_rng_f32(rng), pbrt_rng_f32(rng) };
        f32 ps_pdf = 0.0f;
        Vec3f ps_wi = pbrt_sample_hg(v3_neg(w), ld->g, up, &ps_pdf);
        if (ps_pdf == 0.0f || ps_wi.z == 0.0f) return true;
        *beta_io = (*beta_io) * ld->albedo;
        *w_io = ps_wi;
        *z_io = zp;

        if (((zp < exit_z && ps_wi.z > 0.0f) || (zp > exit_z && ps_wi.z < 0.0f)) &&
            !top_is_smooth) {
            SampledSpectrum f_exit = dielectric_f(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                                  v3_neg(ps_wi), wi, mode);
            if (spec_any_nonzero(f_exit)) {
                f32 exit_pdf = dielectric_pdf(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                              wi, v3_neg(ps_wi), PBRT_RT_TRANSMISSION);
                f32 wt2 = pbrt_power_heuristic(1, ps_pdf, 1, exit_pdf);
                *f_io = *f_io + (*beta_io) * f_exit * (layered_tr(zp - exit_z, ps_wi) * wt2);
            }
        }
        return true;
    }
    *z_io = f32_clamp(zp, 0.0f, ld->thickness);
    return false;
}

PBRT_NOINLINE static SampledSpectrum layered_f(const LayeredBxDFData *ld, bool is_conductor,
                                               Vec3f wo, Vec3f wi, PbrtTransportMode mode) {
    if (ld->two_sided && wo.z < 0.0f) {
        wo = v3_neg(wo);
        wi = v3_neg(wi);
    }

    /* CoatedDiffuse and CoatedConductor both have opaque reflective bottoms -> zero transmission */
    if (!pbrt_same_hemisphere(wo, wi))
        return spec_zero();

    bool entered_top = ld->two_sided || (wo.z > 0.0f);
    if (PBRT_UNLIKELY(!entered_top))
        return layered_bottom_f(ld, is_conductor, wo, wi);

    const bool top_is_smooth    = (ld->top_eta == 1.0f || tr_is_smooth(ld->top_tr));
    const bool bottom_is_spec   = is_conductor && tr_is_smooth(ld->bottom_tr);
    const bool has_albedo       = spec_any_nonzero(ld->albedo);

    SampledSpectrum f = top_is_smooth
                            ? spec_zero()
                            : (dielectric_f(ld->top_eta, ld->top_inv_eta, ld->top_tr, wo, wi, mode) *
                               (f32)ld->n_samples);

    PbrtRNG rng = pbrt_rng_make(hash_seed_vec3(ld->seed, wo), hash_vec3(wi));

    for (i32 s = 0; s < ld->n_samples; ++s) {
        (void)pbrt_rng_f32(&rng); /* uc for wos (transmission-only) */
        Vec2f u1 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        Vec3f wos_wi;
        f32 b_val;
        if (!dielectric_sample_trans_beta(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                          wo, u1, mode, &wos_wi, &b_val))
            continue;

        (void)pbrt_rng_f32(&rng); /* uc for wis (transmission-only) */
        Vec2f u2 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        Vec3f wis_wi;
        f32 wis_f, wis_pdf;
        if (!dielectric_sample_trans_f_pdf(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                           wi, u2, flip_mode(mode), &wis_wi, &wis_f, &wis_pdf))
            continue;

        SampledSpectrum beta = spec_splat(b_val);
        f32 z = ld->thickness;
        Vec3f w = wos_wi;

        for (i32 depth = 0; depth < ld->max_depth; ++depth) {
            if (depth > 3 && spec_max_comp(beta) < 0.25f) {
                f32 q = f32_max(0.0f, 1.0f - spec_max_comp(beta));
                if (pbrt_rng_f32(&rng) < q) break;
                beta = beta * (1.0f / (1.0f - q));
            }

            if (PBRT_LIKELY(!has_albedo)) {
                z = (z == ld->thickness) ? 0.0f : ld->thickness;
                beta = beta * layered_tr(ld->thickness, w);
            } else {
                if (layered_f_volume_step(ld, top_is_smooth, wi, wis_wi, wis_f, wis_pdf, mode,
                                          &rng, &z, &w, &beta, &f))
                    continue;
            }

            if (z == ld->thickness) {
                (void)pbrt_rng_f32(&rng); /* u_c for top reflection */
                Vec2f u_b = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
                Vec3f next_w;
                f32 r_beta;
                if (!dielectric_sample_refl_beta(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                                 v3_neg(w), u_b, &next_w, &r_beta))
                    break;
                beta = beta * r_beta;
                w = next_w;
            } else {
                if (!bottom_is_spec) {
                    f32 wt = 1.0f;
                    SampledSpectrum ne_f;
                    Vec3f nw = v3_neg(w), nwis = v3_neg(wis_wi);
                    if (!top_is_smooth) {
                        f32 ne_pdf = 0.0f;
                        ne_f = layered_bottom_f_and_pdf(ld, is_conductor, nw, nwis, PBRT_RT_ALL, &ne_pdf);
                        wt = pbrt_power_heuristic(1, wis_pdf, 1, ne_pdf);
                    } else {
                        ne_f = layered_bottom_f(ld, is_conductor, nw, nwis);
                    }
                    f = f + beta * ne_f *
                                (wis_f * pbrt_abs_cos_theta(wis_wi) * wt *
                                 layered_tr(ld->thickness, wis_wi) / wis_pdf);
                }

                (void)pbrt_rng_f32(&rng); /* u_c for bottom reflection */
                Vec2f u_b = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
                BSDFSample bs = layered_bottom_sample_f(ld, is_conductor, v3_neg(w), u_b, PBRT_RT_REFLECTION);
                if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == 0.0f || bs.wi.z == 0.0f)
                    break;
                beta = beta * bs.f * (pbrt_abs_cos_theta(bs.wi) / bs.pdf);
                w = bs.wi;

                if (!top_is_smooth) {
                    SampledSpectrum f_exit = dielectric_f(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                                          v3_neg(w), wi, mode);
                    if (spec_any_nonzero(f_exit)) {
                        f32 wt = 1.0f;
                        if (!bottom_is_spec) {
                            f32 exit_pdf = dielectric_pdf(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                                          wi, v3_neg(w), PBRT_RT_TRANSMISSION);
                            wt = pbrt_power_heuristic(1, bs.pdf, 1, exit_pdf);
                        }
                        f = f + beta * f_exit * (layered_tr(ld->thickness, bs.wi) * wt);
                    }
                }
            }
        }
    }

    return f * (1.0f / (f32)ld->n_samples);
}

PBRT_NOINLINE static BSDFSample layered_sample_f(const LayeredBxDFData *ld, bool is_conductor,
                                                 Vec3f wo, f32 uc, Vec2f u, PbrtTransportMode mode) {
    bool flip_wi = false;
    if (ld->two_sided && wo.z < 0.0f) {
        wo = v3_neg(wo);
        flip_wi = true;
    }

    bool entered_top = ld->two_sided || (wo.z > 0.0f);
    if (PBRT_UNLIKELY(!entered_top)) {
        BSDFSample bs = layered_bottom_sample_f(ld, is_conductor, wo, u, PBRT_RT_ALL);
        if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == 0.0f || bs.wi.z == 0.0f)
            return bsdf_invalid();
        if (flip_wi) bs.wi = v3_neg(bs.wi);
        bs.pdf_is_proportional = true;
        return bs;
    }

    BSDFSample bs = dielectric_sample_f(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                        wo, uc, u, mode, PBRT_RT_ALL);
    if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == 0.0f || bs.wi.z == 0.0f)
        return bsdf_invalid();
    if (bxdf_is_reflective(bs.flags)) {
        if (flip_wi) bs.wi = v3_neg(bs.wi);
        bs.pdf_is_proportional = true;
        return bs;
    }

    Vec3f w = bs.wi;
    bool specular_path = bxdf_is_specular(bs.flags);
    PbrtRNG rng = pbrt_rng_make(hash_seed_vec3(ld->seed, wo), hash_uc_u(uc, u));

    SampledSpectrum f = bs.f * pbrt_abs_cos_theta(bs.wi);
    f32 pdf = bs.pdf;
    f32 z = ld->thickness;
    bool has_albedo = spec_any_nonzero(ld->albedo);

    for (i32 depth = 0; depth < ld->max_depth; ++depth) {
        f32 rr_beta = spec_max_comp(f) / pdf;
        if (depth > 3 && rr_beta < 0.25f) {
            f32 q = f32_max(0.0f, 1.0f - rr_beta);
            if (pbrt_rng_f32(&rng) < q) return bsdf_invalid();
            pdf *= (1.0f - q);
        }
        if (w.z == 0.0f) return bsdf_invalid();

        if (PBRT_UNLIKELY(has_albedo)) {
            f32 dz = pbrt_sample_exponential(pbrt_rng_f32(&rng), 1.0f / pbrt_abs_cos_theta(w));
            f32 zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
            if (zp == z) return bsdf_invalid();
            if (0.0f < zp && zp < ld->thickness) {
                Vec2f up = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
                f32 ps_pdf = 0.0f;
                Vec3f ps_wi = pbrt_sample_hg(v3_neg(w), ld->g, up, &ps_pdf);
                if (ps_pdf == 0.0f || ps_wi.z == 0.0f) return bsdf_invalid();
                f = f * ld->albedo * ps_pdf;
                pdf *= ps_pdf;
                specular_path = false;
                w = ps_wi;
                z = zp;
                continue;
            }
            z = f32_clamp(zp, 0.0f, ld->thickness);
        } else {
            z = (z == ld->thickness) ? 0.0f : ld->thickness;
            f = f * layered_tr(ld->thickness, w);
        }

        f32 u_c = pbrt_rng_f32(&rng);
        Vec2f u_b = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        BSDFSample ibs = (z != 0.0f)
                             ? dielectric_sample_f(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                                   v3_neg(w), u_c, u_b, mode, PBRT_RT_ALL)
                             : layered_bottom_sample_f(ld, is_conductor, v3_neg(w), u_b, PBRT_RT_ALL);
        if (!ibs.valid || !spec_any_nonzero(ibs.f) || ibs.pdf == 0.0f || ibs.wi.z == 0.0f)
            return bsdf_invalid();
        f = f * ibs.f;
        pdf *= ibs.pdf;
        specular_path = specular_path && bxdf_is_specular(ibs.flags);
        w = ibs.wi;

        if (bxdf_is_transmissive(ibs.flags)) {
            u32 flags = pbrt_same_hemisphere(wo, w) ? PBRT_BXDF_REFLECTION : PBRT_BXDF_TRANSMISSION;
            flags |= specular_path ? PBRT_BXDF_SPECULAR : PBRT_BXDF_GLOSSY;
            if (flip_wi) w = v3_neg(w);
            return bsdf_make(f, w, pdf, flags, 1.0f, true);
        }
        f = f * pbrt_abs_cos_theta(ibs.wi);
    }
    return bsdf_invalid();
}

PBRT_NOINLINE static f32 layered_pdf(const LayeredBxDFData *ld, bool is_conductor,
                                     Vec3f wo, Vec3f wi, PbrtTransportMode mode) {
    (void)mode;
    if (ld->two_sided && wo.z < 0.0f) {
        wo = v3_neg(wo);
        wi = v3_neg(wi);
    }

    /* Bottom reflector never transmits -> opposite-hemisphere estimator is identically 0 */
    if (!pbrt_same_hemisphere(wo, wi))
        return f32_lerp(0.9f, PBRT_INV_4PI, 0.0f);

    bool entered_top = ld->two_sided || (wo.z > 0.0f);
    if (PBRT_UNLIKELY(!entered_top)) {
        f32 bp = layered_bottom_pdf(ld, is_conductor, wo, wi, PBRT_RT_REFLECTION);
        return f32_lerp(0.9f, PBRT_INV_4PI, bp);
    }

    /* Deterministic smooth-top specialization: zero RNG, zero loop! */
    if (ld->top_eta == 1.0f || tr_is_smooth(ld->top_tr)) {
        Vec3f wos_wi, wis_wi;
        f32 pdf_val = 0.0f;
        if (dielectric_smooth_trans(ld->top_eta, ld->top_inv_eta, wo, &wos_wi, nullptr, nullptr) &&
            dielectric_smooth_trans(ld->top_eta, ld->top_inv_eta, wi, &wis_wi, nullptr, nullptr)) {
            pdf_val = layered_bottom_pdf(ld, is_conductor, v3_neg(wos_wi), v3_neg(wis_wi), PBRT_RT_ALL);
        }
        return f32_lerp(0.9f, PBRT_INV_4PI, pdf_val);
    }

    PbrtRNG rng = pbrt_rng_make(hash_seed_vec3(ld->seed, wi), hash_vec3(wo));
    const bool bottom_is_spec = is_conductor && tr_is_smooth(ld->bottom_tr);
    f32 pdf_sum = (f32)ld->n_samples *
                  dielectric_pdf(ld->top_eta, ld->top_inv_eta, ld->top_tr, wo, wi, PBRT_RT_REFLECTION);

    for (i32 s = 0; s < ld->n_samples; ++s) {
        (void)pbrt_rng_f32(&rng);
        Vec2f u02 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
        (void)pbrt_rng_f32(&rng);
        Vec2f u12 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };

        Vec3f wos_wi, wis_wi;
        f32 wis_pdf = 0.0f;
        if (dielectric_sample_trans_dir(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                        wo, u02, &wos_wi, nullptr) &&
            dielectric_sample_trans_dir(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                        wi, u12, &wis_wi, &wis_pdf)) {
            (void)pbrt_rng_f32(&rng);
            Vec2f u22 = { pbrt_rng_f32(&rng), pbrt_rng_f32(&rng) };
            Vec3f rs_wi;
            f32 rs_pdf;
            if (layered_bottom_sample_dir(ld, is_conductor, v3_neg(wos_wi), u22, &rs_wi, &rs_pdf)) {
                if (bottom_is_spec) {
                    pdf_sum += dielectric_pdf(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                              v3_neg(rs_wi), wi, PBRT_RT_ALL);
                } else {
                    f32 r_pdf = layered_bottom_pdf(ld, is_conductor,
                                                   v3_neg(wos_wi), v3_neg(wis_wi), PBRT_RT_ALL);
                    f32 wt = pbrt_power_heuristic(1, wis_pdf, 1, r_pdf);
                    pdf_sum += wt * r_pdf;

                    f32 t_pdf = dielectric_pdf(ld->top_eta, ld->top_inv_eta, ld->top_tr,
                                               v3_neg(rs_wi), wi, PBRT_RT_ALL);
                    wt = pbrt_power_heuristic(1, rs_pdf, 1, t_pdf);
                    pdf_sum += wt * t_pdf;
                }
            }
        }
    }

    return f32_lerp(0.9f, PBRT_INV_4PI, pdf_sum / (f32)ld->n_samples);
}

/* ============================================================================
 * HairBxDF (Exact Marschner / Chiang pbrt-v4, 4-Lobe f32x4 SIMD Vectorized)
 * ============================================================================ */

/* Fast positive-input 4-wide logf (deg-7 Estrin, max abs err <= 2.7e-6) */
PBRT_INLINE f32x4 hair_fast_log4f(f32x4 x) {
    i32x4 bits;
    __builtin_memcpy(&bits, &x, sizeof(bits));
    i32x4 exp_u  = (i32x4)((u32x4)bits >> 23);
    i32x4 e0     = exp_u - 127;
    i32x4 mant   = bits & 0x007FFFFF;
    i32x4 mb0    = mant | 0x3F800000;
    i32x4 ge_sq2 = (i32x4)((u32x4)mb0 >= (u32)0x3FB504F3u);
    i32x4 e      = ge_sq2 ? (e0 + 1) : e0;
    i32x4 mb     = ge_sq2 ? (mb0 - 0x00800000) : mb0;
    f32x4 m;
    __builtin_memcpy(&m, &mb, sizeof(m));
    f32x4 f   = m - 1.0f;
    f32x4 f2  = f * f;
    f32x4 f4  = f2 * f2;
    f32x4 q01 = f * (-0.24953630f) + 0.33331335f;
    f32x4 q23 = f * (-0.18328801f) + 0.20191112f;
    f32x4 q03 = q23 * f2 + q01;
    f32x4 q   = f4 * 0.12941428f + q03;
    f32x4 lm  = f2 * (f * q - 0.5f) + f;
    f32x4 ef  = __builtin_convertvector(e, f32x4);
    return ef * 0.69314718f + lm;
}

/* 10-term Horner Bessel I0 across all 4 lobes simultaneously */
PBRT_INLINE f32x4 hair_i0_4(f32x4 x) {
    f32x4 x2 = x * x;
    f32x4 r  = x2 * 2.8969034e-17f + 9.3859670e-15f;
    r = x2 * r + 2.4028075e-12f;
    r = x2 * r + 4.7095028e-10f;
    r = x2 * r + 6.7816840e-8f;
    r = x2 * r + 6.7816840e-6f;
    r = x2 * r + 4.3402778e-4f;
    r = x2 * r + 1.5625e-2f;
    r = x2 * r + 0.25f;
    return x2 * r + 1.0f;
}

/* 4-lobe longitudinal scattering Mp[0..3] in one SIMD pass */
PBRT_INLINE f32x4 hair_mp4(const HairBxDFData *hd, f32 cos_ti, f32 sin_ti, f32 cos_to, f32 sin_to) {
    f32x4 c2k    = { hd->cos2k_alpha[1],  hd->cos2k_alpha[0], hd->cos2k_alpha[2], 1.0f };
    f32x4 s2k    = { -hd->sin2k_alpha[1], hd->sin2k_alpha[0], hd->sin2k_alpha[2], 0.0f };
    f32x4 sin_tp = sin_to * c2k + cos_to * s2k;
    f32x4 cos_tp = __builtin_elementwise_abs(cos_to * c2k - sin_to * s2k);

    f32x4 a4     = (cos_ti * cos_tp) * hd->inv_v;
    f32x4 b4     = (sin_ti * sin_tp) * hd->inv_v;

    f32x4 v12    = { 12.0f, 12.0f, 12.0f, 12.0f };
    f32x4 v1     = { 1.0f, 1.0f, 1.0f, 1.0f };
    f32x4 vzero  = { 0.0f, 0.0f, 0.0f, 0.0f };
    i32x4 gt12   = (a4 > v12);
    f32x4 a_poly = gt12 ? v12 : a4;
    f32x4 i0_4   = hair_i0_4(a_poly);
    f32x4 a_safe = gt12 ? a4 : v1;
    f32x4 inv_a  = v1 / a_safe;
    f32x4 log_in = gt12 ? inv_a : i0_4;
    f32x4 lg4    = hair_fast_log4f(log_in);
    f32x4 asym   = a4 + 0.5f * (lg4 - 1.83787707f + 0.125f * inv_a);
    f32x4 log_i0 = gt12 ? asym : lg4;

    f32x4 arg_s  = (log_i0 - b4) + hd->mp_c;
    f32x4 arg_l  = -b4;
    f32x4 arg    = hd->mp_small ? arg_s : arg_l;
    f32x4 vmin   = { -88.0f, -88.0f, -88.0f, -88.0f };
    i32x4 under  = (arg < vmin);
    f32x4 arg_c  = under ? vmin : arg;
    f32x4 e4_raw = c_fast_exp4f(arg_c);
    f32x4 e4     = under ? vzero : e4_raw;
    f32x4 res_l  = (e4 * i0_4) * hd->mp_c;
    return hd->mp_small ? e4 : res_l;
}

/* 4-lobe azimuthal scattering Np[0..2] + 1/(2*pi) for lobe 3 in one SIMD pass */
PBRT_INLINE f32x4 hair_np4(const HairBxDFData *hd, f32 phi, f32 gamma_t) {
    f32 step   = 2.0f * gamma_t + PBRT_PI;
    f32 neg2go = -2.0f * hd->gamma_o;
    f32x4 idx  = { 0.0f, 1.0f, 2.0f, 0.0f };
    f32x4 phip = idx * step + neg2go;
    f32x4 dp   = phi - phip;
    f32x4 turns = __builtin_elementwise_floor((dp + PBRT_PI) * PBRT_INV_2PI);
    f32x4 d    = dp - turns * (2.0f * PBRT_PI);
    f32x4 arg  = -__builtin_elementwise_abs(d) * hd->inv_s;
    f32x4 vmin = { -88.0f, -88.0f, -88.0f, -88.0f };
    f32x4 vzero = { 0.0f, 0.0f, 0.0f, 0.0f };
    i32x4 under = (arg < vmin);
    f32x4 e4   = c_fast_exp4f(under ? vmin : arg);
    f32x4 ope  = 1.0f + e4;
    f32x4 np4  = under ? vzero : ((e4 * hd->inv_norm_s) / (ope * ope));
    np4[3]     = PBRT_INV_2PI;
    return np4;
}

static void hair_ap(f32 cos_to, f32 eta, f32 cos_go, SampledSpectrum T, SampledSpectrum out[4]) {
    f32 cos_t = cos_to * cos_go;
    f32 f = pbrt_fr_dielectric(cos_t, eta);
    out[0] = spec_splat(f);
    out[1] = T * f32_sqr(1.0f - f);
    out[2] = out[1] * T * f;
    SampledSpectrum denom = spec_splat(1.0f) - T * f;
    out[3] = spec_safe_div(out[2] * T * f, denom);
}

static f32 hair_phi(i32 p, f32 gamma_o, f32 gamma_t) {
    return 2.0f * (f32)p * gamma_t - 2.0f * gamma_o + (f32)p * PBRT_PI;
}

static void hair_scale_tilt(const HairBxDFData *hd, i32 p, f32 sin_to, f32 cos_to,
                            f32 *sin_tp, f32 *cos_tp) {
    if (p == 0) {
        *sin_tp = sin_to * hd->cos2k_alpha[1] - cos_to * hd->sin2k_alpha[1];
        *cos_tp = cos_to * hd->cos2k_alpha[1] + sin_to * hd->sin2k_alpha[1];
    } else if (p == 1) {
        *sin_tp = sin_to * hd->cos2k_alpha[0] + cos_to * hd->sin2k_alpha[0];
        *cos_tp = cos_to * hd->cos2k_alpha[0] - sin_to * hd->sin2k_alpha[0];
    } else if (p == 2) {
        *sin_tp = sin_to * hd->cos2k_alpha[2] + cos_to * hd->sin2k_alpha[2];
        *cos_tp = cos_to * hd->cos2k_alpha[2] - sin_to * hd->sin2k_alpha[2];
    } else {
        *sin_tp = sin_to;
        *cos_tp = cos_to;
    }
    *cos_tp = c_fabsf(*cos_tp);
}

static void hair_compute_ap_and_pdf(const HairBxDFData *hd, f32 sin_to, f32 cos_to,
                                    f32 *out_gamma_t, SampledSpectrum ap[4], f32 ap_pdf[4]) {
    f32 sin_tt = sin_to / hd->eta;
    f32 cos_tt = c_safe_sqrtf(1.0f - sin_tt * sin_tt);
    f32 etap   = (cos_to > 0.0f) ? (c_safe_sqrtf(hd->eta * hd->eta - sin_to * sin_to) / cos_to) : 1.0f;
    f32 sin_gt = hd->h / etap;
    f32 cos_gt = c_safe_sqrtf(1.0f - sin_gt * sin_gt);
    if (out_gamma_t) *out_gamma_t = c_safe_asinf(sin_gt);

    SampledSpectrum T = spec_fast_exp(-hd->sigma_a * (2.0f * cos_gt / f32_max(cos_tt, 1e-6f)));
    hair_ap(cos_to, hd->eta, hd->cos_go, T, ap);
    if (ap_pdf) {
        f32 y0 = spec_avg(ap[0]), y1 = spec_avg(ap[1]), y2 = spec_avg(ap[2]), y3 = spec_avg(ap[3]);
        f32 sum_y = y0 + y1 + y2 + y3;
        if (sum_y > 0.0f) {
            f32 inv_sy = 1.0f / sum_y;
            ap_pdf[0] = y0 * inv_sy;
            ap_pdf[1] = y1 * inv_sy;
            ap_pdf[2] = y2 * inv_sy;
            ap_pdf[3] = y3 * inv_sy;
        } else {
            ap_pdf[0] = ap_pdf[1] = ap_pdf[2] = ap_pdf[3] = 0.25f;
        }
    }
}

/* Unified single-pass SIMD4 Hair evaluator for f, pdf, or fused f_and_pdf */
static void hair_eval_core(const HairBxDFData *hd, Vec3f wo, Vec3f wi,
                           SampledSpectrum *out_f, f32 *out_pdf) {
    f32 sin_to = wo.x, cos_to = c_safe_sqrtf(1.0f - sin_to * sin_to);
    f32 phi_o  = c_atan2f(wo.z, wo.y);
    f32 sin_ti = wi.x, cos_ti = c_safe_sqrtf(1.0f - sin_ti * sin_ti);
    f32 phi_i  = c_atan2f(wi.z, wi.y);

    f32 gamma_t = 0.0f;
    SampledSpectrum ap[4];
    f32 ap_pdf[4];
    hair_compute_ap_and_pdf(hd, sin_to, cos_to, &gamma_t, ap, out_pdf ? ap_pdf : nullptr);

    f32x4 k4 = hair_mp4(hd, cos_ti, sin_ti, cos_to, sin_to) *
               hair_np4(hd, phi_i - phi_o, gamma_t);

    if (out_f) {
        SampledSpectrum fsum = ap[0] * k4[0] + ap[1] * k4[1] + ap[2] * k4[2] + ap[3] * k4[3];
        f32 abs_ct = pbrt_abs_cos_theta(wi);
        if (abs_ct > 0.0f) fsum = fsum * (1.0f / abs_ct);
        *out_f = fsum;
    }
    if (out_pdf) {
        *out_pdf = k4[0] * ap_pdf[0] + k4[1] * ap_pdf[1] +
                   k4[2] * ap_pdf[2] + k4[3] * ap_pdf[3];
    }
}

static SampledSpectrum hair_f(const HairBxDFData *hd, Vec3f wo, Vec3f wi) {
    SampledSpectrum f;
    hair_eval_core(hd, wo, wi, &f, nullptr);
    return f;
}

static f32 hair_pdf(const HairBxDFData *hd, Vec3f wo, Vec3f wi) {
    f32 pdf = 0.0f;
    hair_eval_core(hd, wo, wi, nullptr, &pdf);
    return pdf;
}

static BSDFSample hair_sample_f(const HairBxDFData *hd, Vec3f wo, f32 uc, Vec2f u) {
    f32 sin_to = wo.x, cos_to = c_safe_sqrtf(1.0f - sin_to * sin_to);
    f32 phi_o  = c_atan2f(wo.z, wo.y);

    f32 gamma_t = 0.0f;
    SampledSpectrum ap[4];
    f32 ap_pdf[4];
    hair_compute_ap_and_pdf(hd, sin_to, cos_to, &gamma_t, ap, ap_pdf);

    i32 p = pbrt_sample_discrete(ap_pdf, 4, uc, nullptr, &uc);
    if (p < 0) return bsdf_invalid();

    f32 sin_tp, cos_tp;
    hair_scale_tilt(hd, p, sin_to, cos_to, &sin_tp, &cos_tp);

    f32 cos_t = 1.0f + hd->v[p] * c_logf(f32_max(u.x, 1e-5f) + (1.0f - u.x) * c_fast_expf(-2.0f * hd->inv_v[p]));
    f32 sin_t = c_safe_sqrtf(1.0f - cos_t * cos_t);
    f32 cos_p = c_cosf(2.0f * PBRT_PI * u.y);
    f32 sin_ti = -cos_t * sin_tp + sin_t * cos_p * cos_tp;
    f32 cos_ti = c_safe_sqrtf(1.0f - sin_ti * sin_ti);

    f32 dphi = (p < 3) ? (hair_phi(p, hd->gamma_o, gamma_t) + pbrt_sample_trimmed_logistic(uc, hd->s, -PBRT_PI, PBRT_PI))
                       : (2.0f * PBRT_PI * uc);
    f32 phi_i = phi_o + dphi;
    f32 sp, cp;
    c_sincosf(phi_i, &sp, &cp);
    Vec3f wi = { sin_ti, cos_ti * cp, cos_ti * sp };

    /* Reuse already-computed ap[4], ap_pdf[4], sin_ti, cos_ti, gamma_t, dphi for BOTH f and pdf! */
    f32x4 k4 = hair_mp4(hd, cos_ti, sin_ti, cos_to, sin_to) *
               hair_np4(hd, dphi, gamma_t);
    f32 pdf = k4[0] * ap_pdf[0] + k4[1] * ap_pdf[1] +
              k4[2] * ap_pdf[2] + k4[3] * ap_pdf[3];
    SampledSpectrum fsum = ap[0] * k4[0] + ap[1] * k4[1] + ap[2] * k4[2] + ap[3] * k4[3];
    f32 abs_ct = pbrt_abs_cos_theta(wi);
    if (abs_ct > 0.0f) fsum = fsum * (1.0f / abs_ct);

    return bsdf_make(fsum, wi, pdf, PBRT_BXDF_GLOSSY_REFL, 1.0f, false);
}

SampledSpectrum pbrt_hair_sigma_a_from_concentration(f32 ce, f32 cp, const SampledWavelengths *swl) {
    Vec3f rgb = {
        ce * 0.419f + cp * 0.187f,
        ce * 0.697f + cp * 0.400f,
        ce * 1.370f + cp * 1.050f
    };
    return pbrt_rgb_unbounded_sample(pbrt_colorspace_get(PBRT_CS_SRGB), rgb, swl);
}

SampledSpectrum pbrt_hair_sigma_a_from_reflectance(SampledSpectrum c, f32 beta_n) {
    f32 b2 = beta_n * beta_n, b3 = b2 * beta_n, b4 = b3 * beta_n, b5 = b4 * beta_n;
    f32 inv_denom = 1.0f / (5.969f - 0.215f * beta_n + 2.532f * b2 - 10.73f * b3 + 5.574f * b4 + 0.245f * b5);
    f32x4 vlo = { 1e-6f, 1e-6f, 1e-6f, 1e-6f };
    f32x4 vhi = { 1.0f, 1.0f, 1.0f, 1.0f };
    f32x4 cc  = (c > vlo) ? c : vlo;
    cc        = (cc < vhi) ? cc : vhi;
    f32x4 q   = hair_fast_log4f(cc) * inv_denom;
    return q * q;
}

/* ============================================================================
 * MeasuredBxDF (Dupuy-Jakob RGL Binary Tensor File Loader + Eval/Sample/PDF)
 * ============================================================================ */

typedef struct RglField {
    char  name[64];
    u8    dtype;
    u16   ndim;
    usize shape[6];
    const u8 *data;
} RglField;

static usize rgl_dtype_size(u8 dtype) {
    switch (dtype) {
    case 1: case 2: return 1;
    case 3: case 4: case 9: return 2;
    case 5: case 6: case 10: return 4;
    case 7: case 8: case 11: return 8;
    default: return 0;
    }
}

static const RglField *rgl_find_field(const RglField *fields, u32 n, const char *name) {
    for (u32 i = 0; i < n; ++i) {
        if (c_streq(fields[i].name, name)) return &fields[i];
    }
    return nullptr;
}

MeasuredBxDFData *pbrt_measured_brdf_load_mem(const u8 *buf, usize size) {
    if (!buf || size < 18) return nullptr;
    if (memcmp(buf, "tensor_file", 12) != 0) return nullptr;
    if (buf[12] != 1 || buf[13] != 0) return nullptr;

    u32 n_fields = 0;
    memcpy(&n_fields, buf + 14, 4);
    if (n_fields == 0 || n_fields > 64) return nullptr;

    RglField *fields = (RglField *)sys_alloc_zero((usize)n_fields * sizeof(RglField));
    usize pos = 18;
    bool ok = true;

    for (u32 i = 0; i < n_fields; ++i) {
        if (pos + 2 > size) { ok = false; break; }
        u16 name_len = 0;
        memcpy(&name_len, buf + pos, 2); pos += 2;
        if (pos + name_len + 2 + 1 + 8 > size) { ok = false; break; }
        usize copy_len = name_len < 63 ? (usize)name_len : 63;
        memcpy(fields[i].name, buf + pos, copy_len);
        fields[i].name[copy_len] = '\0';
        pos += name_len;

        u16 ndim = 0;
        u8 dtype = 0;
        u64 offset = 0;
        memcpy(&ndim, buf + pos, 2); pos += 2;
        dtype = buf[pos++];
        memcpy(&offset, buf + pos, 8); pos += 8;
        usize tsz = rgl_dtype_size(dtype);
        if (tsz == 0 || ndim > 6 || pos + (usize)ndim * 8 > size) { ok = false; break; }

        fields[i].dtype = dtype;
        fields[i].ndim = ndim;
        usize total_bytes = tsz;
        for (u16 j = 0; j < ndim; ++j) {
            u64 s = 0;
            memcpy(&s, buf + pos, 8); pos += 8;
            fields[i].shape[j] = (usize)s;
            total_bytes *= (usize)s;
        }
        if (offset + total_bytes > size) { ok = false; break; }
        fields[i].data = buf + offset;
    }

    if (!ok) {
        sys_free(fields);
        return nullptr;
    }

    const RglField *f_theta_i   = rgl_find_field(fields, n_fields, "theta_i");
    const RglField *f_phi_i     = rgl_find_field(fields, n_fields, "phi_i");
    const RglField *f_ndf       = rgl_find_field(fields, n_fields, "ndf");
    const RglField *f_sigma     = rgl_find_field(fields, n_fields, "sigma");
    const RglField *f_vndf      = rgl_find_field(fields, n_fields, "vndf");
    const RglField *f_spectra   = rgl_find_field(fields, n_fields, "spectra");
    const RglField *f_luminance = rgl_find_field(fields, n_fields, "luminance");
    const RglField *f_wls       = rgl_find_field(fields, n_fields, "wavelengths");

    if (!f_theta_i || !f_phi_i || !f_ndf || !f_sigma || !f_vndf ||
        !f_spectra || !f_luminance || !f_wls ||
        f_theta_i->ndim != 1 || f_theta_i->dtype != 10 ||
        f_phi_i->ndim != 1 || f_phi_i->dtype != 10 ||
        f_wls->ndim != 1 || f_wls->dtype != 10 ||
        f_ndf->ndim != 2 || f_ndf->dtype != 10 ||
        f_sigma->ndim != 2 || f_sigma->dtype != 10 ||
        f_vndf->ndim != 4 || f_vndf->dtype != 10 ||
        f_luminance->ndim != 4 || f_luminance->dtype != 10 ||
        f_spectra->ndim != 5 || f_spectra->dtype != 10) {
        sys_free(fields);
        return nullptr;
    }

    MeasuredBxDFData *brdf = (MeasuredBxDFData *)sys_alloc_zero(sizeof(MeasuredBxDFData));
    brdf->isotropic = (f_phi_i->shape[0] <= 2);

    const f32 *phi_ptr   = (const f32 *)f_phi_i->data;
    const f32 *theta_ptr = (const f32 *)f_theta_i->data;
    const f32 *wl_ptr    = (const f32 *)f_wls->data;

    brdf->n_wavelengths = (i32)f_wls->shape[0];
    brdf->wavelengths = (f32 *)sys_alloc((usize)brdf->n_wavelengths * sizeof(f32));
    memcpy(brdf->wavelengths, wl_ptr, (usize)brdf->n_wavelengths * sizeof(f32));

    pbrt_pl2d_init(&brdf->ndf, (const f32 *)f_ndf->data,
                   (i32)f_ndf->shape[1], (i32)f_ndf->shape[0], 0, nullptr, nullptr, false, false);
    pbrt_pl2d_init(&brdf->sigma, (const f32 *)f_sigma->data,
                   (i32)f_sigma->shape[1], (i32)f_sigma->shape[0], 0, nullptr, nullptr, false, false);

    i32 pres2[2] = { (i32)f_phi_i->shape[0], (i32)f_theta_i->shape[0] };
    const f32 *pval2[2] = { phi_ptr, theta_ptr };
    pbrt_pl2d_init(&brdf->vndf, (const f32 *)f_vndf->data,
                   (i32)f_vndf->shape[3], (i32)f_vndf->shape[2], 2, pres2, pval2, true, true);
    pbrt_pl2d_init(&brdf->luminance, (const f32 *)f_luminance->data,
                   (i32)f_luminance->shape[3], (i32)f_luminance->shape[2], 2, pres2, pval2, true, true);

    i32 pres3[3] = { (i32)f_phi_i->shape[0], (i32)f_theta_i->shape[0], (i32)f_wls->shape[0] };
    const f32 *pval3[3] = { phi_ptr, theta_ptr, wl_ptr };
    pbrt_pl2d_init(&brdf->spectra, (const f32 *)f_spectra->data,
                   (i32)f_spectra->shape[4], (i32)f_spectra->shape[3], 3, pres3, pval3, false, false);

    sys_free(fields);
    return brdf;
}

MeasuredBxDFData *pbrt_measured_brdf_load_file(const char *path) {
    usize sz = 0;
    u8 *buf = sys_read_entire_file(path, &sz);
    if (!buf) return nullptr;
    MeasuredBxDFData *brdf = pbrt_measured_brdf_load_mem(buf, sz);
    sys_free(buf);
    return brdf;
}

void pbrt_measured_brdf_destroy(MeasuredBxDFData *data) {
    if (!data) return;
    sys_free(data->wavelengths);
    pbrt_pl2d_destroy(&data->ndf);
    pbrt_pl2d_destroy(&data->sigma);
    pbrt_pl2d_destroy(&data->vndf);
    pbrt_pl2d_destroy(&data->luminance);
    pbrt_pl2d_destroy(&data->spectra);
    sys_free(data);
}

static f32 meas_theta2u(f32 theta) { return c_sqrtf(f32_max(0.0f, theta * (2.0f / PBRT_PI))); }
static f32 meas_phi2u(f32 phi)     { return phi * PBRT_INV_2PI + 0.5f; }
static f32 meas_u2theta(f32 u)     { return u * u * PBRT_PI_OVER_2; }
static f32 meas_u2phi(f32 u)       { return (2.0f * u - 1.0f) * PBRT_PI; }

static SampledSpectrum measured_f(const MeasuredBxDFData *brdf, f32x4 lambda, Vec3f wo, Vec3f wi) {
    if (!brdf || !pbrt_same_hemisphere(wo, wi)) return spec_zero();
    if (wo.z < 0.0f) { wo = v3_neg(wo); wi = v3_neg(wi); }
    Vec3f wm = v3_add(wi, wo);
    if (v3_len_sq(wm) == 0.0f) return spec_zero();
    wm = v3_norm(wm);

    f32 theta_o = pbrt_spherical_theta(wo), phi_o = c_atan2f(wo.y, wo.x);
    f32 theta_m = pbrt_spherical_theta(wm), phi_m = c_atan2f(wm.y, wm.x);
    Vec2f u_wo = { meas_theta2u(theta_o), meas_phi2u(phi_o) };
    Vec2f u_wm = { meas_theta2u(theta_m), meas_phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m) };
    u_wm.y -= c_floorf(u_wm.y);

    f32 p2[2] = { phi_o, theta_o };
    PLSample ui = pbrt_pl2d_invert(&brdf->vndf, u_wm, p2);

    SampledSpectrum fr;
    for (i32 i = 0; i < 4; ++i) {
        f32 p3[3] = { phi_o, theta_o, lambda[i] };
        fr[i] = f32_max(0.0f, pbrt_pl2d_eval(&brdf->spectra, ui.p, p3));
    }
    f32 scale = pbrt_pl2d_eval(&brdf->ndf, u_wm, nullptr) /
                f32_max(4.0f * pbrt_pl2d_eval(&brdf->sigma, u_wo, nullptr) * pbrt_cos_theta(wi), 1e-30f);
    return fr * scale;
}

static BSDFSample measured_sample_f(const MeasuredBxDFData *brdf, f32x4 lambda,
                                    Vec3f wo, Vec2f u, u32 sample_flags) {
    if (!brdf || !(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
    bool flip_wi = false;
    if (wo.z <= 0.0f) { wo = v3_neg(wo); flip_wi = true; }

    f32 theta_o = pbrt_spherical_theta(wo), phi_o = c_atan2f(wo.y, wo.x);
    f32 p2[2] = { phi_o, theta_o };

    PLSample sl = pbrt_pl2d_sample(&brdf->luminance, u, p2);
    Vec2f ul = sl.p;
    f32 lum_pdf = sl.pdf;

    PLSample sv = pbrt_pl2d_sample(&brdf->vndf, ul, p2);
    Vec2f u_wm = sv.p;
    f32 pdf = sv.pdf;

    f32 phi_m = meas_u2phi(u_wm.y), theta_m = meas_u2theta(u_wm.x);
    if (brdf->isotropic) phi_m += phi_o;
    f32 sin_tm, cos_tm;
    c_sincosf(theta_m, &sin_tm, &cos_tm);
    Vec3f wm = pbrt_spherical_direction(sin_tm, cos_tm, phi_m);
    Vec3f wi = pbrt_reflect(wo, wm);
    if (wi.z <= 0.0f) return bsdf_invalid();

    SampledSpectrum fr;
    for (i32 i = 0; i < 4; ++i) {
        f32 p3[3] = { phi_o, theta_o, lambda[i] };
        fr[i] = f32_max(0.0f, pbrt_pl2d_eval(&brdf->spectra, ul, p3));
    }
    Vec2f u_wo = { meas_theta2u(theta_o), meas_phi2u(phi_o) };
    f32 scale = pbrt_pl2d_eval(&brdf->ndf, u_wm, nullptr) /
                f32_max(4.0f * pbrt_pl2d_eval(&brdf->sigma, u_wo, nullptr) * pbrt_abs_cos_theta(wi), 1e-30f);
    fr = fr * scale;

    f32 jac = 4.0f * v3_dot(wo, wm) * f32_max(2.0f * PBRT_PI * PBRT_PI * u_wm.x * sin_tm, 1e-6f);
    pdf = (jac > 0.0f) ? (pdf * lum_pdf / jac) : 0.0f;
    if (flip_wi) wi = v3_neg(wi);
    return bsdf_make(fr, wi, pdf, PBRT_BXDF_GLOSSY_REFL, 1.0f, false);
}

static f32 measured_pdf(const MeasuredBxDFData *brdf, Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (!brdf || !(sample_flags & PBRT_RT_REFLECTION) || !pbrt_same_hemisphere(wo, wi))
        return 0.0f;
    if (wo.z < 0.0f) { wo = v3_neg(wo); wi = v3_neg(wi); }
    Vec3f wm = v3_add(wi, wo);
    if (v3_len_sq(wm) == 0.0f) return 0.0f;
    wm = v3_norm(wm);

    f32 theta_o = pbrt_spherical_theta(wo), phi_o = c_atan2f(wo.y, wo.x);
    f32 theta_m = pbrt_spherical_theta(wm), phi_m = c_atan2f(wm.y, wm.x);
    Vec2f u_wm = { meas_theta2u(theta_m), meas_phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m) };
    u_wm.y -= c_floorf(u_wm.y);

    f32 p2[2] = { phi_o, theta_o };
    PLSample ui = pbrt_pl2d_invert(&brdf->vndf, u_wm, p2);
    f32 lum_pdf = pbrt_pl2d_eval(&brdf->luminance, ui.p, p2);
    f32 sin_tm = c_sqrtf(wm.x * wm.x + wm.y * wm.y);
    f32 jac = 4.0f * v3_dot(wo, wm) * f32_max(2.0f * PBRT_PI * PBRT_PI * u_wm.x * sin_tm, 1e-6f);
    return jac > 0.0f ? (ui.pdf * lum_pdf / jac) : 0.0f;
}

static SampledSpectrum measured_f_and_pdf(const MeasuredBxDFData *brdf, f32x4 lambda,
                                          Vec3f wo, Vec3f wi, u32 sample_flags, f32 *out_pdf) {
    if (!brdf || !pbrt_same_hemisphere(wo, wi)) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    if (wo.z < 0.0f) { wo = v3_neg(wo); wi = v3_neg(wi); }
    Vec3f wm = v3_add(wi, wo);
    f32 wm_l2 = v3_len_sq(wm);
    if (wm_l2 == 0.0f) {
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
    wm = v3_scale(wm, 1.0f / c_sqrtf(wm_l2));

    f32 theta_o = pbrt_spherical_theta(wo), phi_o = c_atan2f(wo.y, wo.x);
    f32 theta_m = pbrt_spherical_theta(wm), phi_m = c_atan2f(wm.y, wm.x);
    Vec2f u_wo = { meas_theta2u(theta_o), meas_phi2u(phi_o) };
    Vec2f u_wm = { meas_theta2u(theta_m), meas_phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m) };
    u_wm.y -= c_floorf(u_wm.y);

    f32 p2[2] = { phi_o, theta_o };
    PLSample ui = pbrt_pl2d_invert(&brdf->vndf, u_wm, p2);

    if (out_pdf) {
        if (sample_flags & PBRT_RT_REFLECTION) {
            f32 lum_pdf = pbrt_pl2d_eval(&brdf->luminance, ui.p, p2);
            f32 sin_tm  = c_sqrtf(wm.x * wm.x + wm.y * wm.y);
            f32 jac     = 4.0f * v3_dot(wo, wm) * f32_max(2.0f * PBRT_PI * PBRT_PI * u_wm.x * sin_tm, 1e-6f);
            *out_pdf    = jac > 0.0f ? (ui.pdf * lum_pdf / jac) : 0.0f;
        } else {
            *out_pdf = 0.0f;
        }
    }

    SampledSpectrum fr;
    for (i32 i = 0; i < 4; ++i) {
        f32 p3[3] = { phi_o, theta_o, lambda[i] };
        fr[i] = f32_max(0.0f, pbrt_pl2d_eval(&brdf->spectra, ui.p, p3));
    }
    f32 scale = pbrt_pl2d_eval(&brdf->ndf, u_wm, nullptr) /
                f32_max(4.0f * pbrt_pl2d_eval(&brdf->sigma, u_wo, nullptr) * pbrt_cos_theta(wi), 1e-30f);
    return fr * scale;
}

/* ============================================================================
 * Constructors & Unified Dispatch
 * ============================================================================ */

PbrtBxDF pbrt_bxdf_diffuse(SampledSpectrum R) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_DIFFUSE;
    b.diffuse.R = R;
    return b;
}

PbrtBxDF pbrt_bxdf_diffuse_trans(SampledSpectrum R, SampledSpectrum T, f32 scale) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_DIFFUSE_TRANS;
    b.diffuse_trans.R = R * scale;
    b.diffuse_trans.T = T * scale;
    return b;
}

PbrtBxDF pbrt_bxdf_conductor(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_CONDUCTOR;
    b.conductor.tr = tr;
    b.conductor.eta = eta;
    b.conductor.k = k;
    return b;
}

PbrtBxDF pbrt_bxdf_conductor_cu(TrowbridgeReitz tr, const SampledWavelengths *swl) {
    i32 id_eta = pbrt_find_named_spectrum_id("metal-Cu-eta");
    i32 id_k   = pbrt_find_named_spectrum_id("metal-Cu-k");
    return pbrt_bxdf_conductor(tr,
                               pbrt_named_spectrum_sample(id_eta, swl),
                               pbrt_named_spectrum_sample(id_k, swl));
}

PbrtBxDF pbrt_bxdf_dielectric(f32 eta, TrowbridgeReitz tr) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_DIELECTRIC;
    f32 e = (eta == 0.0f) ? 1.0f : eta;
    b.dielectric.eta = e;
    b.dielectric.inv_eta = 1.0f / e;
    b.dielectric.tr = tr;
    b.dielectric.is_dispersive = false;
    return b;
}

PbrtBxDF pbrt_bxdf_dielectric_spectral(i32 eta_spec_id, TrowbridgeReitz tr, SampledWavelengths *swl) {
    f32 sampled_eta = pbrt_named_spectrum_eval(eta_spec_id, swl->lambda[0]);
    pbrt_swl_terminate_secondary(swl);
    if (sampled_eta == 0.0f) sampled_eta = 1.0f;
    PbrtBxDF b = pbrt_bxdf_dielectric(sampled_eta, tr);
    b.dielectric.is_dispersive = true;
    return b;
}

PbrtBxDF pbrt_bxdf_thin_dielectric(f32 eta) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_THIN_DIELECTRIC;
    b.thin_dielectric.eta = (eta == 0.0f) ? 1.0f : eta;
    b.thin_dielectric.is_dispersive = false;
    return b;
}

PbrtBxDF pbrt_bxdf_thin_dielectric_spectral(i32 eta_spec_id, SampledWavelengths *swl) {
    f32 sampled_eta = pbrt_named_spectrum_eval(eta_spec_id, swl->lambda[0]);
    pbrt_swl_terminate_secondary(swl);
    if (sampled_eta == 0.0f) sampled_eta = 1.0f;
    PbrtBxDF b = pbrt_bxdf_thin_dielectric(sampled_eta);
    b.thin_dielectric.is_dispersive = true;
    return b;
}

PbrtBxDF pbrt_bxdf_coated_diffuse(TrowbridgeReitz top_tr, f32 top_eta, SampledSpectrum R,
                                  f32 thickness, SampledSpectrum albedo, f32 g,
                                  i32 max_depth, i32 n_samples, bool two_sided) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_COATED_DIFFUSE;
    b.layered.top_tr = top_tr;
    f32 te = (top_eta == 0.0f) ? 1.0f : top_eta;
    b.layered.top_eta = te;
    b.layered.top_inv_eta = 1.0f / te;
    b.layered.bottom_r_or_eta = R;
    b.layered.thickness = f32_max(thickness, PBRT_FLOAT_MIN);
    b.layered.albedo = albedo;
    b.layered.g = g;
    b.layered.max_depth = max_depth > 0 ? max_depth : 10;
    b.layered.n_samples = n_samples > 0 ? n_samples : 1;
    b.layered.two_sided = two_sided;
    b.layered.seed = 0;
    return b;
}

PbrtBxDF pbrt_bxdf_coated_conductor(TrowbridgeReitz top_tr, f32 top_eta,
                                    TrowbridgeReitz bottom_tr, SampledSpectrum eta, SampledSpectrum k,
                                    f32 thickness, SampledSpectrum albedo, f32 g,
                                    i32 max_depth, i32 n_samples, bool two_sided) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_COATED_CONDUCTOR;
    b.layered.top_tr = top_tr;
    f32 te = (top_eta == 0.0f) ? 1.0f : top_eta;
    b.layered.top_eta = te;
    b.layered.top_inv_eta = 1.0f / te;
    b.layered.bottom_tr = bottom_tr;
    b.layered.bottom_r_or_eta = eta;
    b.layered.bottom_k = k;
    b.layered.thickness = f32_max(thickness, PBRT_FLOAT_MIN);
    b.layered.albedo = albedo;
    b.layered.g = g;
    b.layered.max_depth = max_depth > 0 ? max_depth : 10;
    b.layered.n_samples = n_samples > 0 ? n_samples : 1;
    b.layered.two_sided = two_sided;
    b.layered.seed = 0;
    return b;
}

PbrtBxDF pbrt_bxdf_hair(f32 h, f32 eta, SampledSpectrum sigma_a,
                        f32 beta_m, f32 beta_n, f32 alpha_deg) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_HAIR;
    HairBxDFData *hd = &b.hair;
    hd->h = f32_clamp(h, -1.0f, 1.0f);
    hd->eta = eta;
    hd->sigma_a = sigma_a;
    hd->beta_m = f32_clamp(beta_m, 0.0f, 1.0f);
    hd->beta_n = f32_clamp(beta_n, 0.0f, 1.0f);

    f32 bm = hd->beta_m;
    f32 bm2 = bm * bm;
    f32 bm4 = bm2 * bm2;
    f32 bm8 = bm4 * bm4;
    f32 bm20 = bm8 * bm8 * bm4;
    hd->v[0] = f32_sqr(0.726f * bm + 0.812f * bm2 + 3.7f * bm20);
    hd->v[1] = 0.25f * hd->v[0];
    hd->v[2] = 4.0f * hd->v[0];
    hd->v[3] = hd->v[2];

    f32 bn = hd->beta_n;
    f32 bn2 = bn * bn;
    f32 bn4 = bn2 * bn2;
    f32 bn8 = bn4 * bn4;
    f32 bn22 = bn8 * bn8 * bn4 * bn2;
    const f32 sqrt_pi_over_8 = 0.626657069f;
    hd->s = sqrt_pi_over_8 * (0.265f * bn + 1.194f * bn2 + 5.372f * bn22);

    hd->sin2k_alpha[0] = c_sinf(pbrt_radians(alpha_deg));
    hd->cos2k_alpha[0] = c_safe_sqrtf(1.0f - f32_sqr(hd->sin2k_alpha[0]));
    for (i32 i = 1; i < 3; ++i) {
        hd->sin2k_alpha[i] = 2.0f * hd->cos2k_alpha[i - 1] * hd->sin2k_alpha[i - 1];
        hd->cos2k_alpha[i] = f32_sqr(hd->cos2k_alpha[i - 1]) - f32_sqr(hd->sin2k_alpha[i - 1]);
    }

    /* Precompute 4-lobe SIMD constants for HairBxDF */
    for (i32 p = 0; p < 4; ++p) {
        f32 vp = f32_max(hd->v[p], 1e-6f);
        f32 inv = 1.0f / vp;
        hd->inv_v[p] = inv;
        if (vp <= 0.1f) {
            hd->mp_small[p] = -1;
            hd->mp_c[p] = -inv + 0.6931f + c_logf(0.5f * inv);
        } else {
            hd->mp_small[p] = 0;
            hd->mp_c[p] = 1.0f / (c_sinhf(inv) * 2.0f * vp);
        }
    }
    hd->gamma_o = c_safe_asinf(hd->h);
    hd->cos_go  = c_safe_sqrtf(1.0f - hd->h * hd->h);
    f32 s_safe  = f32_max(hd->s, 1e-6f);
    hd->inv_s   = 1.0f / s_safe;
    f32 pa      = pbrt_invert_logistic_sample(-PBRT_PI, s_safe);
    f32 pb      = pbrt_invert_logistic_sample(PBRT_PI, s_safe);
    f32 span    = pb - pa;
    hd->inv_norm_s = (span > 1e-30f) ? (1.0f / (s_safe * span)) : 0.0f;
    return b;
}

PbrtBxDF pbrt_bxdf_normalized_fresnel(f32 eta) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_NORMALIZED_FRESNEL;
    b.norm_fresnel.eta = eta;
    return b;
}

PbrtBxDF pbrt_bxdf_measured(const MeasuredBxDFData *data, const SampledWavelengths *swl) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_MEASURED;
    b.measured.data = data;
    b.measured.lambda = swl->lambda;
    return b;
}

u32 pbrt_bxdf_flags(const PbrtBxDF *bxdf) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        return spec_any_nonzero(bxdf->diffuse.R) ? PBRT_BXDF_DIFFUSE_REFL : PBRT_BXDF_UNSET;
    case PBRT_BXDF_KIND_DIFFUSE_TRANS:
        return (spec_any_nonzero(bxdf->diffuse_trans.R) ? PBRT_BXDF_DIFFUSE_REFL : 0u) |
               (spec_any_nonzero(bxdf->diffuse_trans.T) ? PBRT_BXDF_DIFFUSE_TRANS : 0u);
    case PBRT_BXDF_KIND_CONDUCTOR:
        return tr_is_smooth(bxdf->conductor.tr) ? PBRT_BXDF_SPECULAR_REFL : PBRT_BXDF_GLOSSY_REFL;
    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_flags(bxdf->dielectric.eta, bxdf->dielectric.tr);
    case PBRT_BXDF_KIND_THIN_DIELECTRIC:
        return PBRT_BXDF_REFLECTION | PBRT_BXDF_TRANSMISSION | PBRT_BXDF_SPECULAR;
    case PBRT_BXDF_KIND_COATED_DIFFUSE:
    case PBRT_BXDF_KIND_COATED_CONDUCTOR: {
        bool is_cond = (bxdf->kind == PBRT_BXDF_KIND_COATED_CONDUCTOR);
        u32 tf = layered_iface_flags(&bxdf->layered, is_cond, true);
        u32 bf = layered_iface_flags(&bxdf->layered, is_cond, false);
        u32 fl = PBRT_BXDF_REFLECTION;
        if (bxdf_is_specular(tf)) fl |= PBRT_BXDF_SPECULAR;
        if (bxdf_is_diffuse(tf) || bxdf_is_diffuse(bf) || spec_any_nonzero(bxdf->layered.albedo))
            fl |= PBRT_BXDF_DIFFUSE;
        else if (bxdf_is_glossy(tf) || bxdf_is_glossy(bf))
            fl |= PBRT_BXDF_GLOSSY;
        if (bxdf_is_transmissive(tf) && bxdf_is_transmissive(bf))
            fl |= PBRT_BXDF_TRANSMISSION;
        return fl;
    }
    case PBRT_BXDF_KIND_HAIR:
        return PBRT_BXDF_GLOSSY_REFL;
    case PBRT_BXDF_KIND_NORMALIZED_FRESNEL:
        return PBRT_BXDF_DIFFUSE_REFL;
    case PBRT_BXDF_KIND_MEASURED:
        return PBRT_BXDF_GLOSSY_REFL;
    default:
        return PBRT_BXDF_UNSET;
    }
}

bool pbrt_bxdf_is_pure_delta(const PbrtBxDF *bxdf) {
    u32 f = pbrt_bxdf_flags(bxdf);
    return bxdf_is_specular(f) && !bxdf_is_non_specular(f);
}

void pbrt_bxdf_regularize(PbrtBxDF *bxdf) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_CONDUCTOR:
        tr_regularize(&bxdf->conductor.tr);
        break;
    case PBRT_BXDF_KIND_DIELECTRIC:
        tr_regularize(&bxdf->dielectric.tr);
        break;
    case PBRT_BXDF_KIND_COATED_DIFFUSE:
        tr_regularize(&bxdf->layered.top_tr);
        break;
    case PBRT_BXDF_KIND_COATED_CONDUCTOR:
        tr_regularize(&bxdf->layered.top_tr);
        tr_regularize(&bxdf->layered.bottom_tr);
        break;
    default:
        break;
    }
}

SampledSpectrum pbrt_bxdf_f(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        return diffuse_f(bxdf->diffuse.R, wo, wi);
    case PBRT_BXDF_KIND_DIFFUSE_TRANS:
        return pbrt_same_hemisphere(wo, wi) ? (bxdf->diffuse_trans.R * PBRT_INV_PI)
                                            : (bxdf->diffuse_trans.T * PBRT_INV_PI);
    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_f(bxdf->conductor.tr, bxdf->conductor.eta, bxdf->conductor.k, wo, wi);
    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_f(bxdf->dielectric.eta, bxdf->dielectric.inv_eta, bxdf->dielectric.tr, wo, wi, mode);
    case PBRT_BXDF_KIND_THIN_DIELECTRIC:
        return spec_zero();
    case PBRT_BXDF_KIND_COATED_DIFFUSE:
        return layered_f(&bxdf->layered, false, wo, wi, mode);
    case PBRT_BXDF_KIND_COATED_CONDUCTOR:
        return layered_f(&bxdf->layered, true, wo, wi, mode);
    case PBRT_BXDF_KIND_HAIR:
        return hair_f(&bxdf->hair, wo, wi);
    case PBRT_BXDF_KIND_NORMALIZED_FRESNEL: {
        if (!pbrt_same_hemisphere(wo, wi)) return spec_zero();
        f32 eta = bxdf->norm_fresnel.eta;
        f32 c = 1.0f - 2.0f * pbrt_fresnel_moment1(1.0f / eta);
        f32 val = (1.0f - pbrt_fr_dielectric(pbrt_cos_theta(wi), eta)) / (c * PBRT_PI);
        if (mode == PBRT_TRANSPORT_RADIANCE) val *= eta * eta;
        return spec_splat(val);
    }
    case PBRT_BXDF_KIND_MEASURED:
        return measured_f(bxdf->measured.data, bxdf->measured.lambda, wo, wi);
    default:
        return spec_zero();
    }
}

f32 pbrt_bxdf_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode,
                  u32 sample_flags) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        return diffuse_pdf(wo, wi, sample_flags);
    case PBRT_BXDF_KIND_DIFFUSE_TRANS: {
        f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? spec_max_comp(bxdf->diffuse_trans.R) : 0.0f;
        f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? spec_max_comp(bxdf->diffuse_trans.T) : 0.0f;
        if (pr == 0.0f && pt == 0.0f) return 0.0f;
        f32 w = pbrt_same_hemisphere(wo, wi) ? (pr / (pr + pt)) : (pt / (pr + pt));
        return w * pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
    }
    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_pdf(bxdf->conductor.tr, wo, wi, sample_flags);
    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_pdf(bxdf->dielectric.eta, bxdf->dielectric.inv_eta, bxdf->dielectric.tr, wo, wi, sample_flags);
    case PBRT_BXDF_KIND_THIN_DIELECTRIC:
        return 0.0f;
    case PBRT_BXDF_KIND_COATED_DIFFUSE:
        return layered_pdf(&bxdf->layered, false, wo, wi, mode);
    case PBRT_BXDF_KIND_COATED_CONDUCTOR:
        return layered_pdf(&bxdf->layered, true, wo, wi, mode);
    case PBRT_BXDF_KIND_HAIR:
        return hair_pdf(&bxdf->hair, wo, wi);
    case PBRT_BXDF_KIND_NORMALIZED_FRESNEL:
        return diffuse_pdf(wo, wi, sample_flags);
    case PBRT_BXDF_KIND_MEASURED:
        return measured_pdf(bxdf->measured.data, wo, wi, sample_flags);
    default:
        return 0.0f;
    }
}

SampledSpectrum pbrt_bxdf_f_and_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi,
                                    PbrtTransportMode mode, u32 sample_flags, f32 *out_pdf) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        if (!pbrt_same_hemisphere(wo, wi)) {
            if (out_pdf) *out_pdf = 0.0f;
            return spec_zero();
        }
        if (out_pdf)
            *out_pdf = (sample_flags & PBRT_RT_REFLECTION)
                           ? pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi))
                           : 0.0f;
        return bxdf->diffuse.R * PBRT_INV_PI;
    case PBRT_BXDF_KIND_DIFFUSE_TRANS: {
        bool same = pbrt_same_hemisphere(wo, wi);
        if (out_pdf) {
            f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? spec_max_comp(bxdf->diffuse_trans.R) : 0.0f;
            f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? spec_max_comp(bxdf->diffuse_trans.T) : 0.0f;
            f32 ps = pr + pt;
            *out_pdf = (ps > 0.0f)
                           ? ((same ? pr : pt) / ps * pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi)))
                           : 0.0f;
        }
        return same ? (bxdf->diffuse_trans.R * PBRT_INV_PI)
                    : (bxdf->diffuse_trans.T * PBRT_INV_PI);
    }
    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_f_and_pdf(bxdf->conductor.tr, bxdf->conductor.eta, bxdf->conductor.k,
                                   wo, wi, sample_flags, out_pdf);
    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_f_and_pdf(bxdf->dielectric.eta, bxdf->dielectric.inv_eta, bxdf->dielectric.tr,
                                    wo, wi, mode, sample_flags, out_pdf);
    case PBRT_BXDF_KIND_THIN_DIELECTRIC:
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    case PBRT_BXDF_KIND_COATED_DIFFUSE: {
        SampledSpectrum f = layered_f(&bxdf->layered, false, wo, wi, mode);
        if (out_pdf) *out_pdf = layered_pdf(&bxdf->layered, false, wo, wi, mode);
        return f;
    }
    case PBRT_BXDF_KIND_COATED_CONDUCTOR: {
        SampledSpectrum f = layered_f(&bxdf->layered, true, wo, wi, mode);
        if (out_pdf) *out_pdf = layered_pdf(&bxdf->layered, true, wo, wi, mode);
        return f;
    }
    case PBRT_BXDF_KIND_HAIR: {
        SampledSpectrum f;
        hair_eval_core(&bxdf->hair, wo, wi, &f, out_pdf);
        return f;
    }
    case PBRT_BXDF_KIND_NORMALIZED_FRESNEL: {
        if (!pbrt_same_hemisphere(wo, wi)) {
            if (out_pdf) *out_pdf = 0.0f;
            return spec_zero();
        }
        if (out_pdf)
            *out_pdf = (sample_flags & PBRT_RT_REFLECTION)
                           ? pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi))
                           : 0.0f;
        f32 eta = bxdf->norm_fresnel.eta;
        f32 c = 1.0f - 2.0f * pbrt_fresnel_moment1(1.0f / eta);
        f32 val = (1.0f - pbrt_fr_dielectric(pbrt_cos_theta(wi), eta)) / (c * PBRT_PI);
        if (mode == PBRT_TRANSPORT_RADIANCE) val *= eta * eta;
        return spec_splat(val);
    }
    case PBRT_BXDF_KIND_MEASURED:
        return measured_f_and_pdf(bxdf->measured.data, bxdf->measured.lambda,
                                  wo, wi, sample_flags, out_pdf);
    default:
        if (out_pdf) *out_pdf = 0.0f;
        return spec_zero();
    }
}

BSDFSample pbrt_bxdf_sample_f(const PbrtBxDF *bxdf, Vec3f wo, f32 uc, Vec2f u,
                              PbrtTransportMode mode, u32 sample_flags) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        return diffuse_sample_f(bxdf->diffuse.R, wo, u, sample_flags);

    case PBRT_BXDF_KIND_DIFFUSE_TRANS: {
        f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? spec_max_comp(bxdf->diffuse_trans.R) : 0.0f;
        f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? spec_max_comp(bxdf->diffuse_trans.T) : 0.0f;
        if (pr == 0.0f && pt == 0.0f) return bsdf_invalid();
        if (uc < pr / (pr + pt)) {
            Vec3f wi = pbrt_sample_cosine_hemisphere(u);
            if (wo.z < 0.0f) wi.z = -wi.z;
            f32 pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi)) * pr / (pr + pt);
            return bsdf_make(bxdf->diffuse_trans.R * PBRT_INV_PI, wi, pdf,
                             PBRT_BXDF_DIFFUSE_REFL, 1.0f, false);
        } else {
            Vec3f wi = pbrt_sample_cosine_hemisphere(u);
            if (wo.z > 0.0f) wi.z = -wi.z;
            f32 pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi)) * pt / (pr + pt);
            return bsdf_make(bxdf->diffuse_trans.T * PBRT_INV_PI, wi, pdf,
                             PBRT_BXDF_DIFFUSE_TRANS, 1.0f, false);
        }
    }

    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_sample_f(bxdf->conductor.tr, bxdf->conductor.eta,
                                  bxdf->conductor.k, wo, u, sample_flags);

    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_sample_f(bxdf->dielectric.eta, bxdf->dielectric.inv_eta, bxdf->dielectric.tr,
                                   wo, uc, u, mode, sample_flags);

    case PBRT_BXDF_KIND_THIN_DIELECTRIC: {
        f32 R = pbrt_fr_dielectric(pbrt_abs_cos_theta(wo), bxdf->thin_dielectric.eta);
        f32 T = 1.0f - R;
        if (R < 1.0f) {
            R += (T * T * R) / (1.0f - R * R);
            T = 1.0f - R;
        }
        f32 pr = (sample_flags & PBRT_RT_REFLECTION)   ? R : 0.0f;
        f32 pt = (sample_flags & PBRT_RT_TRANSMISSION) ? T : 0.0f;
        if (pr == 0.0f && pt == 0.0f) return bsdf_invalid();
        if (uc < pr / (pr + pt)) {
            Vec3f wi = { -wo.x, -wo.y, wo.z };
            f32 ct = pbrt_abs_cos_theta(wi);
            if (ct == 0.0f) return bsdf_invalid();
            return bsdf_make(spec_splat(R / ct), wi, pr / (pr + pt),
                             PBRT_BXDF_SPECULAR_REFL, 1.0f, false);
        } else {
            Vec3f wi = v3_neg(wo);
            f32 ct = pbrt_abs_cos_theta(wi);
            if (ct == 0.0f) return bsdf_invalid();
            return bsdf_make(spec_splat(T / ct), wi, pt / (pr + pt),
                             PBRT_BXDF_SPECULAR_TRANS, 1.0f, false);
        }
    }

    case PBRT_BXDF_KIND_COATED_DIFFUSE:
        return layered_sample_f(&bxdf->layered, false, wo, uc, u, mode);

    case PBRT_BXDF_KIND_COATED_CONDUCTOR:
        return layered_sample_f(&bxdf->layered, true, wo, uc, u, mode);

    case PBRT_BXDF_KIND_HAIR:
        return hair_sample_f(&bxdf->hair, wo, uc, u);

    case PBRT_BXDF_KIND_NORMALIZED_FRESNEL: {
        if (!(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
        Vec3f wi = pbrt_sample_cosine_hemisphere(u);
        if (wo.z < 0.0f) wi.z = -wi.z;
        return bsdf_make(pbrt_bxdf_f(bxdf, wo, wi, mode), wi,
                         diffuse_pdf(wo, wi, sample_flags), PBRT_BXDF_DIFFUSE_REFL, 1.0f, false);
    }

    case PBRT_BXDF_KIND_MEASURED:
        return measured_sample_f(bxdf->measured.data, bxdf->measured.lambda, wo, u, sample_flags);

    default:
        return bsdf_invalid();
    }
}

BSDFSample pbrt_bxdf_sample_f_swl(const PbrtBxDF *bxdf, Vec3f wo, f32 uc, Vec2f u,
                                  PbrtTransportMode mode, u32 sample_flags,
                                  SampledWavelengths *swl) {
    if (swl) {
        if ((bxdf->kind == PBRT_BXDF_KIND_DIELECTRIC && bxdf->dielectric.is_dispersive) ||
            (bxdf->kind == PBRT_BXDF_KIND_THIN_DIELECTRIC && bxdf->thin_dielectric.is_dispersive)) {
            pbrt_swl_terminate_secondary(swl);
        }
    }
    return pbrt_bxdf_sample_f(bxdf, wo, uc, u, mode, sample_flags);
}
