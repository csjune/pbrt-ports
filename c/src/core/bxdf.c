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

/* v4 pstd::complex divides first and takes the norm of the quotient.
 * Moving the norm across the division or using a real-only Fresnel
 * identity loses weak absorption at the critical angle. */
PBRT_INLINE Float complex_ratio_norm(Float nr, Float ni, Float dr, Float di) {
    Float scale = PBRT_F(1.0) / (dr * dr + di * di);
    Float re = scale * (nr * dr + ni * di);
    Float im = scale * (ni * dr - nr * di);
    return re * re + im * im;
}

Float pbrt_fr_complex_scalar(Float cos_theta_i, Float eta, Float k) {
    Float c = cf_clamp(cos_theta_i, PBRT_F(0.0), PBRT_F(1.0));
    Float sin2_i = PBRT_F(1.0) - c * c;
    Float e2_r = eta * eta - k * k;
    Float e2_i = eta * k + k * eta;
    Float scale = PBRT_F(1.0) / (e2_r * e2_r + e2_i * e2_i);
    Float zr = PBRT_F(1.0) - scale * (sin2_i * e2_r + PBRT_F(0.0) * e2_i);
    Float zi = PBRT_F(0.0) - scale * (PBRT_F(0.0) * e2_r - sin2_i * e2_i);

    /* Principal square root of 1 - sin^2(theta_t), including the
       negative-real half plane and the zero returned by pstd::sqrt. */
    Float mag = cf_sqrt(zr * zr + zi * zi);
    Float t1 = cf_sqrt(PBRT_F(0.5) * (mag + cf_fabs(zr)));
    Float ct_r = 0, ct_i = 0;
    if (mag != PBRT_F(0.0)) {
        Float t2 = PBRT_F(0.5) * zi / t1;
        ct_r = zr >= PBRT_F(0.0) ? t1 : cf_fabs(t2);
        ct_i = zr >= PBRT_F(0.0) ? t2 : cf_copysign(t1, zi);
    }
    Float ec_r = eta * c, ec_i = k * c;
    Float ect_r = eta * ct_r - k * ct_i;
    Float ect_i = eta * ct_i + k * ct_r;
    Float rp = complex_ratio_norm(ec_r - ct_r, ec_i - ct_i, ec_r + ct_r, ec_i + ct_i);
    Float rs = complex_ratio_norm(c - ect_r, -ect_i, c + ect_r, ect_i);
    return (rp + rs) * PBRT_F(0.5);
}

PBRT_INLINE Float4 complex_ratio_norm4(Float4 nr, Float4 ni, Float4 dr, Float4 di) {
    Float4 scale = spec_splat(PBRT_F(1.0)) / (dr * dr + di * di);
    Float4 re = scale * (nr * dr + ni * di);
    Float4 im = scale * (ni * dr - nr * di);
    return re * re + im * im;
}

SampledSpectrum pbrt_fr_complex(Float cos_theta_i, SampledSpectrum eta, SampledSpectrum k) {
    Float c = cf_clamp(cos_theta_i, PBRT_F(0.0), PBRT_F(1.0));
    Float sin2_i = PBRT_F(1.0) - c * c;
    const Float4 vc    = spec_splat(c);
    const Float4 vsin2 = spec_splat(sin2_i);
    const Float4 vzero = spec_zero();
    const Float4 vhalf = spec_splat(PBRT_F(0.5));
    const Float4 vone  = spec_splat(PBRT_F(1.0));

    Float4 e2_r = eta * eta - k * k;
    Float4 e2_i = eta * k + k * eta;
    Float4 scale = vone / (e2_r * e2_r + e2_i * e2_i);
    Float4 zr = vone - scale * (vsin2 * e2_r + vzero * e2_i);
    Float4 zi = vzero - scale * (vzero * e2_r - vsin2 * e2_i);

    Float4 mag = __builtin_elementwise_sqrt(zr * zr + zi * zi);
    Float4 t1  = __builtin_elementwise_sqrt(vhalf * (mag + __builtin_elementwise_abs(zr)));
    FloatMask4 nz = (mag != vzero);
    Float4 safe_t1 = nz ? t1 : vone;
    Float4 t2 = vhalf * zi / safe_t1;
    FloatMask4 pos = (zr >= vzero);
    Float4 ct_r = nz ? (pos ? t1 : __builtin_elementwise_abs(t2)) : vzero;
    Float4 ct_i = nz ? (pos ? t2 : __builtin_elementwise_copysign(t1, zi)) : vzero;

    Float4 ec_r = eta * vc, ec_i = k * vc;
    Float4 ect_r = eta * ct_r - k * ct_i;
    Float4 ect_i = eta * ct_i + k * ct_r;
    Float4 rp = complex_ratio_norm4(ec_r - ct_r, ec_i - ct_i, ec_r + ct_r, ec_i + ct_i);
    Float4 rs = complex_ratio_norm4(vc - ect_r, -ect_i, vc + ect_r, ect_i);
    return (rp + rs) * vhalf;
}

Float pbrt_fresnel_moment1(Float eta) {
    Float eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
    /* v4's unsuffixed cubic coefficient promotes the partial sum, but
     * not the individual fourth- and fifth-order products. */
    if (eta < PBRT_F(1.0))
        return (Float)(PBRT_F(0.45966) - PBRT_F(1.73965) * eta + PBRT_F(3.37668) * eta2 - 3.904945 * eta3 +
                     PBRT_F(2.49277) * eta4 - PBRT_F(0.68441) * eta5);
    else
        return -PBRT_F(4.61686) + PBRT_F(11.1136) * eta - PBRT_F(10.4646) * eta2 + PBRT_F(5.11455) * eta3 -
               PBRT_F(1.27198) * eta4 + PBRT_F(0.12746) * eta5;
}

Float pbrt_fresnel_moment2(Float eta) {
    Float eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
    if (eta < PBRT_F(1.0)) {
        return PBRT_F(0.27614) - PBRT_F(0.87350) * eta + PBRT_F(1.12077) * eta2 - PBRT_F(0.65095) * eta3 +
               PBRT_F(0.07883) * eta4 + PBRT_F(0.04860) * eta5;
    } else {
        Float r_eta = PBRT_F(1.0) / eta, r_eta2 = r_eta * r_eta, r_eta3 = r_eta2 * r_eta;
        return -PBRT_F(547.033) + PBRT_F(45.3087) * r_eta3 - PBRT_F(218.725) * r_eta2 + PBRT_F(458.843) * r_eta +
               PBRT_F(404.557) * eta - PBRT_F(189.519) * eta2 + PBRT_F(54.9327) * eta3 - PBRT_F(9.00603) * eta4 +
               PBRT_F(0.63942) * eta5;
    }
}

/* ============================================================================
 * Internal Primitive BxDF Evaluators (reused directly by LayeredBxDF)
 * ============================================================================ */

PBRT_INLINE BSDFSample bsdf_invalid(void) {
    BSDFSample s = {};
    s.eta = PBRT_F(1.0);
    return s;
}

PBRT_INLINE BSDFSample bsdf_make(SampledSpectrum f, Vec3f wi, Float pdf, u32 flags,
                                 Float eta, bool pdf_prop) {
    return (BSDFSample){ f, wi, pdf, flags, eta, pdf_prop, true };
}

/* --- Diffuse --- */
PBRT_INLINE SampledSpectrum diffuse_f(SampledSpectrum R, Vec3f wo, Vec3f wi) {
    if (!pbrt_same_hemisphere(wo, wi)) return spec_zero();
    return R * PBRT_INV_PI;
}

PBRT_INLINE Float diffuse_pdf(Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION) || !pbrt_same_hemisphere(wo, wi))
        return PBRT_F(0.0);
    return pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
}

PBRT_INLINE BSDFSample diffuse_sample_f(SampledSpectrum R, Vec3f wo, Vec2f u, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
    Vec3f wi = pbrt_sample_cosine_hemisphere(u);
    if (wo.z < PBRT_F(0.0)) wi.z = -wi.z;
    Float pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
    return bsdf_make(R * PBRT_INV_PI, wi, pdf, PBRT_BXDF_DIFFUSE_REFL, PBRT_F(1.0), false);
}

/* --- Conductor --- */
PBRT_NOINLINE static SampledSpectrum conductor_f(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k,
                                                 Vec3f wo, Vec3f wi) {
    if (!pbrt_same_hemisphere(wo, wi) || tr_is_smooth(tr)) return spec_zero();
    Float cos_o = pbrt_abs_cos_theta(wo), cos_i = pbrt_abs_cos_theta(wi);
    if (cos_o == PBRT_F(0.0) || cos_i == PBRT_F(0.0)) return spec_zero();
    Vec3f wm = v3_add(wi, wo);
    Float wm_l2 = v3_len_sq(wm);
    if (wm_l2 == PBRT_F(0.0)) return spec_zero();
    wm = v3_div(wm, cf_sqrt(wm_l2));
    SampledSpectrum F = pbrt_fr_complex(v3_abs_dot(wo, wm), eta, k);
    return tr_D(tr, wm) * F * tr_G(tr, wo, wi) / (PBRT_F(4.0) * cos_i * cos_o);
}

PBRT_NOINLINE static Float conductor_pdf(TrowbridgeReitz tr, Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION) || !pbrt_same_hemisphere(wo, wi) || tr_is_smooth(tr))
        return PBRT_F(0.0);
    Vec3f wm = v3_add(wo, wi);
    Float wm_l2 = v3_len_sq(wm);
    if (wm_l2 == PBRT_F(0.0)) return PBRT_F(0.0);
    wm = v3_div(wm, cf_sqrt(wm_l2));
    if (wm.z < PBRT_F(0.0)) wm = v3_neg(wm);
    Float wo_dot_wm = v3_abs_dot(wo, wm);
    Float cos_o = pbrt_abs_cos_theta(wo);
    if (wo_dot_wm == PBRT_F(0.0) || cos_o == PBRT_F(0.0)) return PBRT_F(0.0);
    return (tr_G1(tr, wo) / cos_o * tr_D(tr, wm) * wo_dot_wm) / (PBRT_F(4.0) * wo_dot_wm);
}

PBRT_NOINLINE static BSDFSample conductor_sample_f(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k,
                                                   Vec3f wo, Vec2f u, u32 sample_flags) {
    if (!(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
    if (tr_is_smooth(tr)) {
        Vec3f wi = { -wo.x, -wo.y, wo.z };
        Float cos_i = pbrt_abs_cos_theta(wi);
        if (cos_i == PBRT_F(0.0)) return bsdf_invalid();
        SampledSpectrum f = pbrt_fr_complex(cos_i, eta, k) / cos_i;
        return bsdf_make(f, wi, PBRT_F(1.0), PBRT_BXDF_SPECULAR_REFL, PBRT_F(1.0), false);
    }
    if (wo.z == PBRT_F(0.0)) return bsdf_invalid();
    Vec3f wm = tr_sample_wm(tr, wo, u);
    Vec3f wi = pbrt_reflect(wo, wm);
    Float wo_dot_wm = v3_dot(wo, wm);
    if (!pbrt_same_hemisphere(wo, wi)) return bsdf_invalid();

    Float cos_o = pbrt_abs_cos_theta(wo), cos_i = pbrt_abs_cos_theta(wi);
    if (cos_i == PBRT_F(0.0) || cos_o == PBRT_F(0.0)) return bsdf_invalid();
    Float D     = tr_D(tr, wm);
    Float lam_o = tr_lambda(tr, wo);
    Float lam_i = tr_lambda(tr, wi);
    Float abs_wom = cf_fabs(wo_dot_wm);
    Float G = PBRT_F(1.0) / (PBRT_F(1.0) + lam_o + lam_i);
    Float G1_o = PBRT_F(1.0) / (PBRT_F(1.0) + lam_o);
    Float pdf = (abs_wom > PBRT_F(0.0)) ? ((G1_o / cos_o * D * abs_wom) / (PBRT_F(4.0) * abs_wom)) : PBRT_F(0.0);
    SampledSpectrum F = pbrt_fr_complex(abs_wom, eta, k);
    SampledSpectrum f = D * F * G / (PBRT_F(4.0) * cos_i * cos_o);
    return bsdf_make(f, wi, pdf, PBRT_BXDF_GLOSSY_REFL, PBRT_F(1.0), false);
}

/* --- Dielectric --- */
PBRT_INLINE u32 dielectric_flags(Float eta, TrowbridgeReitz tr) {
    if (eta == PBRT_F(1.0)) return PBRT_BXDF_SPECULAR_TRANS;
    return (PBRT_BXDF_REFLECTION | PBRT_BXDF_TRANSMISSION) |
           (tr_is_smooth(tr) ? PBRT_BXDF_SPECULAR : PBRT_BXDF_GLOSSY);
}

/* f and PDF share the reconstructed half-vector. Sampling must instead
 * use the original sampled normal: recovering it from wi loses precision. */
PBRT_INLINE SampledSpectrum dielectric_f_and_pdf(Float eta, TrowbridgeReitz tr, Vec3f wo, Vec3f wi,
                                                 PbrtTransportMode mode, u32 sample_flags, Float *out_pdf) {
    if (out_pdf) *out_pdf = PBRT_F(0.0);
    if (eta == PBRT_F(1.0) || tr_is_smooth(tr) || wo.z == PBRT_F(0.0) || wi.z == PBRT_F(0.0)) return spec_zero();
    bool reflect = pbrt_same_hemisphere(wo, wi);
    Float etap = reflect ? PBRT_F(1.0) : (wo.z > PBRT_F(0.0) ? eta : PBRT_F(1.0) / eta);
    Vec3f wm = v3_add(wo, v3_scale(wi, etap));
    Float wm_l2 = v3_dot(wm, wm);
    if (wm_l2 == PBRT_F(0.0)) return spec_zero();
    wm = v3_div(wm, cf_sqrt(wm_l2));
    if (wm.z < PBRT_F(0.0)) wm = v3_neg(wm);
    Float wi_dot = v3_dot(wi, wm), wo_dot = v3_dot(wo, wm);
    if (wi_dot * wi.z < PBRT_F(0.0) || wo_dot * wo.z < PBRT_F(0.0)) return spec_zero();

    Float R = pbrt_fr_dielectric(wo_dot, eta), T = PBRT_F(1.0) - R;
    Float denom = reflect ? PBRT_F(0.0) : cf_sqr(wi_dot + wo_dot / etap);
    if (out_pdf) {
        Float pr = (sample_flags & PBRT_RT_REFLECTION) ? R : PBRT_F(0.0);
        Float pt = (sample_flags & PBRT_RT_TRANSMISSION) ? T : PBRT_F(0.0);
        if (pr + pt > PBRT_F(0.0)) {
            if (reflect && wo_dot != PBRT_F(0.0))
                *out_pdf = tr_pdf(tr, wo, wm) / (PBRT_F(4.0) * cf_fabs(wo_dot)) * pr / (pr + pt);
            else if (!reflect && denom != PBRT_F(0.0))
                *out_pdf = tr_pdf(tr, wo, wm) * (cf_fabs(wi_dot) / denom) * pt / (pr + pt);
        }
    }
    if (reflect)
        return spec_splat(tr_D(tr, wm) * tr_G(tr, wo, wi) * R / cf_fabs(PBRT_F(4.0) * wi.z * wo.z));
    denom = denom * wi.z * wo.z;
    if (denom == PBRT_F(0.0)) return spec_zero();
    Float ft = tr_D(tr, wm) * T * tr_G(tr, wo, wi) * cf_fabs(wi_dot * wo_dot / denom);
    if (mode == PBRT_TRANSPORT_RADIANCE) ft /= cf_sqr(etap);
    return spec_splat(ft);
}

static SampledSpectrum dielectric_f(Float eta, TrowbridgeReitz tr, Vec3f wo, Vec3f wi, PbrtTransportMode mode) {
    return dielectric_f_and_pdf(eta, tr, wo, wi, mode, PBRT_RT_ALL, nullptr);
}

static Float dielectric_pdf(Float eta, TrowbridgeReitz tr, Vec3f wo, Vec3f wi, u32 sample_flags) {
    Float pdf;
    dielectric_f_and_pdf(eta, tr, wo, wi, PBRT_TRANSPORT_RADIANCE, sample_flags, &pdf);
    return pdf;
}

PBRT_NOINLINE static BSDFSample dielectric_sample_f(Float eta, TrowbridgeReitz tr, Vec3f wo, Float uc, Vec2f u,
                                                    PbrtTransportMode mode, u32 sample_flags) {
    bool smooth = eta == PBRT_F(1.0) || tr_is_smooth(tr);
    Vec3f wm = smooth ? vec3(0, 0, 1) : tr_sample_wm(tr, wo, u);
    Float wo_dot = smooth ? wo.z : v3_dot(wo, wm);
    Float R = pbrt_fr_dielectric(wo_dot, eta), T = PBRT_F(1.0) - R;
    Float pr = (sample_flags & PBRT_RT_REFLECTION) ? R : PBRT_F(0.0);
    Float pt = (sample_flags & PBRT_RT_TRANSMISSION) ? T : PBRT_F(0.0);
    if (pr == PBRT_F(0.0) && pt == PBRT_F(0.0)) return bsdf_invalid();

    if (uc < pr / (pr + pt)) {
        if (smooth) {
            Vec3f wi = vec3(-wo.x, -wo.y, wo.z);
            if (wi.z == PBRT_F(0.0)) return bsdf_invalid();
            return bsdf_make(spec_splat(R / pbrt_abs_cos_theta(wi)), wi, pr / (pr + pt),
                             PBRT_BXDF_SPECULAR_REFL, PBRT_F(1.0), false);
        }
        Vec3f wi = pbrt_reflect(wo, wm);
        if (!pbrt_same_hemisphere(wo, wi) || wo_dot == PBRT_F(0.0)) return bsdf_invalid();
        Float pdf = tr_pdf(tr, wo, wm) / (PBRT_F(4.0) * cf_fabs(wo_dot)) * pr / (pr + pt);
        Float f = tr_D(tr, wm) * tr_G(tr, wo, wi) * R / (PBRT_F(4.0) * wi.z * wo.z);
        return bsdf_make(spec_splat(f), wi, pdf, PBRT_BXDF_GLOSSY_REFL, PBRT_F(1.0), false);
    }

    Float etap, ft, pdf;
    Vec3f wi;
    if (!pbrt_refract(wo, wm, eta, &etap, &wi) || wi.z == PBRT_F(0.0)) return bsdf_invalid();
    if (smooth) {
        ft = T / pbrt_abs_cos_theta(wi);
        pdf = pt / (pr + pt);
    } else {
        if (pbrt_same_hemisphere(wo, wi) || wo.z == PBRT_F(0.0)) return bsdf_invalid();
        Float wi_dot = v3_dot(wi, wm);
        Float denom = cf_sqr(wi_dot + wo_dot / etap);
        if (denom == PBRT_F(0.0)) return bsdf_invalid();
        pdf = tr_pdf(tr, wo, wm) * (cf_fabs(wi_dot) / denom) * pt / (pr + pt);
        ft = T * tr_D(tr, wm) * tr_G(tr, wo, wi) *
             cf_fabs(wi_dot * wo_dot / (wi.z * wo.z * denom));
    }
    if (mode == PBRT_TRANSPORT_RADIANCE) ft /= cf_sqr(etap);
    return bsdf_make(spec_splat(ft), wi, pdf, smooth ? PBRT_BXDF_SPECULAR_TRANS : PBRT_BXDF_GLOSSY_TRANS,
                     etap, false);
}

PBRT_NOINLINE static SampledSpectrum conductor_f_and_pdf(TrowbridgeReitz tr, SampledSpectrum eta, SampledSpectrum k,
                                                         Vec3f wo, Vec3f wi, u32 sample_flags, Float *out_pdf) {
    if (!pbrt_same_hemisphere(wo, wi) || tr_is_smooth(tr)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    Float cos_o = pbrt_abs_cos_theta(wo), cos_i = pbrt_abs_cos_theta(wi);
    if (cos_o == PBRT_F(0.0) || cos_i == PBRT_F(0.0)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    Vec3f wm = v3_add(wi, wo);
    Float wm_l2 = v3_len_sq(wm);
    if (wm_l2 == PBRT_F(0.0)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    wm = v3_div(wm, cf_sqrt(wm_l2));
    if (wm.z < PBRT_F(0.0)) wm = v3_neg(wm);

    Float D     = tr_D(tr, wm);
    Float lam_o = tr_lambda(tr, wo);
    Float lam_i = tr_lambda(tr, wi);
    Float G     = PBRT_F(1.0) / (PBRT_F(1.0) + lam_o + lam_i);
    if (out_pdf) {
        if (sample_flags & PBRT_RT_REFLECTION) {
            Float G1_o = PBRT_F(1.0) / (PBRT_F(1.0) + lam_o);
            Float abs_wom = v3_abs_dot(wo, wm);
            *out_pdf = (abs_wom > PBRT_F(0.0)) ? ((G1_o / cos_o * D * abs_wom) / (PBRT_F(4.0) * abs_wom)) : PBRT_F(0.0);
        } else {
            *out_pdf = PBRT_F(0.0);
        }
    }
    SampledSpectrum F = pbrt_fr_complex(v3_abs_dot(wo, wm), eta, k);
    return D * F * G / (PBRT_F(4.0) * cos_i * cos_o);
}

/* ============================================================================
 * LayeredBxDF (CoatedDiffuse & CoatedConductor)
 * ============================================================================ */

static PbrtTransportMode flip_mode(PbrtTransportMode m) {
    return (m == PBRT_TRANSPORT_RADIANCE) ? PBRT_TRANSPORT_IMPORTANCE : PBRT_TRANSPORT_RADIANCE;
}

static Float layered_tr(Float dz, Vec3f w) {
    if (cf_fabs(dz) <= PBRT_FLOAT_MIN) return PBRT_F(1.0);
    return pbrt_fast_exp(-cf_fabs(dz / w.z));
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

static Float layered_bottom_pdf(const LayeredBxDFData *ld, bool is_conductor,
                              Vec3f wo, Vec3f wi, u32 sample_flags) {
    return is_conductor
               ? conductor_pdf(ld->bottom_tr, wo, wi, sample_flags)
               : diffuse_pdf(wo, wi, sample_flags);
}

static SampledSpectrum layered_bottom_f_and_pdf(const LayeredBxDFData *ld, bool is_conductor,
                                                Vec3f wo, Vec3f wi, u32 sample_flags, Float *out_pdf) {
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

static u64 hash_seed_vec3(u32 seed, Vec3f v) {
    u8 key[sizeof(u32) + 3 * sizeof(Float)];
    memcpy(key, &seed, sizeof(u32));
    memcpy(key + sizeof(u32), &v.x, sizeof(Float));
    memcpy(key + sizeof(u32) + sizeof(Float), &v.y, sizeof(Float));
    memcpy(key + sizeof(u32) + 2 * sizeof(Float), &v.z, sizeof(Float));
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

static u64 hash_vec3(Vec3f v) {
    Float key[3] = { v.x, v.y, v.z };
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

static u64 hash_uc_u(Float uc, Vec2f u) {
    Float key[3] = { uc, u.x, u.y };
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

/* Outlined volume-scattering step for coated layers with nonzero medium albedo.
 * Returns true if the depth iteration was consumed (scatter or zero-step continue). */
PBRT_NOINLINE static bool layered_f_volume_step(
    const LayeredBxDFData *ld, bool top_is_smooth,
    Vec3f wi, BSDFSample wis, PbrtTransportMode mode,
    PbrtRNG *rng, Float *z_io, Vec3f *w_io, SampledSpectrum *beta_io, SampledSpectrum *f_io) {
    Float z = *z_io;
    Vec3f w = *w_io;
    Float dz = pbrt_sample_exponential(pbrt_rng_float(rng), PBRT_F(1.0) / cf_fabs(w.z));
    Float zp = (w.z > PBRT_F(0.0)) ? (z + dz) : (z - dz);
    if (z == zp) return true;
    if (PBRT_F(0.0) < zp && zp < ld->thickness) {
        Float exit_z = ld->thickness;
        Float ph_val = pbrt_hg_p(v3_dot(v3_neg(w), v3_neg(wis.wi)), ld->g);
        Float wt = top_is_smooth ? PBRT_F(1.0) : pbrt_power_heuristic(1, wis.pdf, 1, ph_val);
        *f_io += *beta_io * ld->albedo * ph_val * wt * layered_tr(zp - exit_z, wis.wi) * wis.f / wis.pdf;

        Float ux = pbrt_rng_float(rng);
        Float uy = pbrt_rng_float(rng);
        Vec2f up = vec2(ux, uy);
        Float ps_pdf = PBRT_F(0.0);
        Vec3f ps_wi = pbrt_sample_hg(v3_neg(w), ld->g, up, &ps_pdf);
        if (ps_pdf == PBRT_F(0.0) || ps_wi.z == PBRT_F(0.0)) return true;
        *beta_io *= ld->albedo * ps_pdf / ps_pdf;
        *w_io = ps_wi;
        *z_io = zp;

        if (((zp < exit_z && ps_wi.z > PBRT_F(0.0)) || (zp > exit_z && ps_wi.z < PBRT_F(0.0))) &&
            !top_is_smooth) {
            SampledSpectrum f_exit = dielectric_f(ld->top_eta, ld->top_tr,
                                                  v3_neg(ps_wi), wi, mode);
            if (spec_any_nonzero(f_exit)) {
                Float exit_pdf = dielectric_pdf(ld->top_eta, ld->top_tr,
                                              wi, v3_neg(ps_wi), PBRT_RT_TRANSMISSION);
                Float wt2 = pbrt_power_heuristic(1, ps_pdf, 1, exit_pdf);
                *f_io += *beta_io * layered_tr(zp - exit_z, ps_wi) * f_exit * wt2;
            }
        }
        return true;
    }
    *z_io = cf_clamp(zp, PBRT_F(0.0), ld->thickness);
    return false;
}

/* Sequence Point2f draws explicitly left-to-right (x then y). */
static Vec2f layered_walk_point(PbrtRNG *rng) {
    Float x = pbrt_rng_float(rng);
    Float y = pbrt_rng_float(rng);
    return vec2(x, y);
}

PBRT_NOINLINE static SampledSpectrum layered_f(const LayeredBxDFData *ld, bool is_conductor,
                                               Vec3f wo, Vec3f wi, PbrtTransportMode mode) {
    if (ld->two_sided && wo.z < PBRT_F(0.0)) {
        wo = v3_neg(wo);
        wi = v3_neg(wi);
    }

    /* CoatedDiffuse and CoatedConductor both have opaque reflective bottoms -> zero transmission */
    if (!pbrt_same_hemisphere(wo, wi))
        return spec_zero();

    bool entered_top = ld->two_sided || (wo.z > PBRT_F(0.0));
    if (PBRT_UNLIKELY(!entered_top))
        return layered_bottom_f(ld, is_conductor, wo, wi);

    const bool top_is_smooth    = (ld->top_eta == PBRT_F(1.0) || tr_is_smooth(ld->top_tr));
    const bool bottom_is_spec   = is_conductor && tr_is_smooth(ld->bottom_tr);
    const bool has_albedo       = spec_any_nonzero(ld->albedo);

    SampledSpectrum f = top_is_smooth
                            ? spec_zero()
                            : (dielectric_f(ld->top_eta, ld->top_tr, wo, wi, mode) *
                               (Float)ld->n_samples);

    PbrtRNG rng = pbrt_rng_make(hash_seed_vec3(ld->seed, wo), hash_vec3(wi));

    for (i32 s = 0; s < ld->n_samples; ++s) {
        Float uc = pbrt_rng_float(&rng);
        BSDFSample wos = dielectric_sample_f(ld->top_eta, ld->top_tr, wo, uc, layered_walk_point(&rng),
                                             mode, PBRT_RT_TRANSMISSION);
        if (!wos.valid || !spec_any_nonzero(wos.f) || wos.pdf == PBRT_F(0.0) || wos.wi.z == PBRT_F(0.0)) continue;
        uc = pbrt_rng_float(&rng);
        BSDFSample wis = dielectric_sample_f(ld->top_eta, ld->top_tr, wi, uc, layered_walk_point(&rng),
                                             flip_mode(mode), PBRT_RT_TRANSMISSION);
        if (!wis.valid || !spec_any_nonzero(wis.f) || wis.pdf == PBRT_F(0.0) || wis.wi.z == PBRT_F(0.0)) continue;

        SampledSpectrum beta = wos.f * pbrt_abs_cos_theta(wos.wi) / wos.pdf;
        Float z = ld->thickness;
        Vec3f w = wos.wi;

        for (i32 depth = 0; depth < ld->max_depth; ++depth) {
            if (depth > 3 && spec_max_comp(beta) < PBRT_F(0.25)) {
                Float q = cf_max(PBRT_F(0.0), PBRT_F(1.0) - spec_max_comp(beta));
                if (pbrt_rng_float(&rng) < q) break;
                beta /= PBRT_F(1.0) - q;
            }

            if (PBRT_LIKELY(!has_albedo)) {
                z = (z == ld->thickness) ? PBRT_F(0.0) : ld->thickness;
                beta = beta * layered_tr(ld->thickness, w);
            } else {
                if (layered_f_volume_step(ld, top_is_smooth, wi, wis, mode,
                                          &rng, &z, &w, &beta, &f))
                    continue;
            }

            if (z == ld->thickness) {
                uc = pbrt_rng_float(&rng);
                BSDFSample bs = dielectric_sample_f(ld->top_eta, ld->top_tr, v3_neg(w), uc,
                                                    layered_walk_point(&rng), mode, PBRT_RT_REFLECTION);
                if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == PBRT_F(0.0) || bs.wi.z == PBRT_F(0.0)) break;
                beta *= bs.f * pbrt_abs_cos_theta(bs.wi) / bs.pdf;
                w = bs.wi;
            } else {
                if (!bottom_is_spec) {
                    Float wt = PBRT_F(1.0);
                    SampledSpectrum ne_f;
                    Vec3f nw = v3_neg(w), nwis = v3_neg(wis.wi);
                    if (!top_is_smooth) {
                        Float ne_pdf = PBRT_F(0.0);
                        ne_f = layered_bottom_f_and_pdf(ld, is_conductor, nw, nwis, PBRT_RT_ALL, &ne_pdf);
                        wt = pbrt_power_heuristic(1, wis.pdf, 1, ne_pdf);
                    } else {
                        ne_f = layered_bottom_f(ld, is_conductor, nw, nwis);
                    }
                    f += beta * ne_f * pbrt_abs_cos_theta(wis.wi) * wt *
                         layered_tr(ld->thickness, wis.wi) * wis.f / wis.pdf;
                }

                (void)pbrt_rng_float(&rng); /* u_c for bottom reflection */
                Vec2f u_b = layered_walk_point(&rng);
                BSDFSample bs = layered_bottom_sample_f(ld, is_conductor, v3_neg(w), u_b, PBRT_RT_REFLECTION);
                if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == PBRT_F(0.0) || bs.wi.z == PBRT_F(0.0))
                    break;
                beta *= bs.f * pbrt_abs_cos_theta(bs.wi) / bs.pdf;
                w = bs.wi;

                if (!top_is_smooth) {
                    SampledSpectrum f_exit = dielectric_f(ld->top_eta, ld->top_tr,
                                                          v3_neg(w), wi, mode);
                    if (spec_any_nonzero(f_exit)) {
                        Float wt = PBRT_F(1.0);
                        if (!bottom_is_spec) {
                            Float exit_pdf = dielectric_pdf(ld->top_eta, ld->top_tr,
                                                          wi, v3_neg(w), PBRT_RT_TRANSMISSION);
                            wt = pbrt_power_heuristic(1, bs.pdf, 1, exit_pdf);
                        }
                        f += beta * layered_tr(ld->thickness, bs.wi) * f_exit * wt;
                    }
                }
            }
        }
    }

    return f / (Float)ld->n_samples;
}

PBRT_NOINLINE static BSDFSample layered_sample_f(const LayeredBxDFData *ld, bool is_conductor,
                                                 Vec3f wo, Float uc, Vec2f u, PbrtTransportMode mode) {
    bool flip_wi = false;
    if (ld->two_sided && wo.z < PBRT_F(0.0)) {
        wo = v3_neg(wo);
        flip_wi = true;
    }

    bool entered_top = ld->two_sided || (wo.z > PBRT_F(0.0));
    if (PBRT_UNLIKELY(!entered_top)) {
        BSDFSample bs = layered_bottom_sample_f(ld, is_conductor, wo, u, PBRT_RT_ALL);
        if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == PBRT_F(0.0) || bs.wi.z == PBRT_F(0.0))
            return bsdf_invalid();
        if (flip_wi) bs.wi = v3_neg(bs.wi);
        bs.pdf_is_proportional = true;
        return bs;
    }

    BSDFSample bs = dielectric_sample_f(ld->top_eta, ld->top_tr,
                                        wo, uc, u, mode, PBRT_RT_ALL);
    if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf == PBRT_F(0.0) || bs.wi.z == PBRT_F(0.0))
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
    Float pdf = bs.pdf;
    Float z = ld->thickness;
    bool has_albedo = spec_any_nonzero(ld->albedo);

    for (i32 depth = 0; depth < ld->max_depth; ++depth) {
        Float rr_beta = spec_max_comp(f) / pdf;
        if (depth > 3 && rr_beta < PBRT_F(0.25)) {
            Float q = cf_max(PBRT_F(0.0), PBRT_F(1.0) - rr_beta);
            if (pbrt_rng_float(&rng) < q) return bsdf_invalid();
            pdf *= (PBRT_F(1.0) - q);
        }
        if (w.z == PBRT_F(0.0)) return bsdf_invalid();

        if (PBRT_UNLIKELY(has_albedo)) {
            Float dz = pbrt_sample_exponential(pbrt_rng_float(&rng), PBRT_F(1.0) / pbrt_abs_cos_theta(w));
            Float zp = (w.z > PBRT_F(0.0)) ? (z + dz) : (z - dz);
            if (zp == z) return bsdf_invalid();
            if (PBRT_F(0.0) < zp && zp < ld->thickness) {
                Vec2f up = layered_walk_point(&rng);
                Float ps_pdf = PBRT_F(0.0);
                Vec3f ps_wi = pbrt_sample_hg(v3_neg(w), ld->g, up, &ps_pdf);
                if (ps_pdf == PBRT_F(0.0) || ps_wi.z == PBRT_F(0.0)) return bsdf_invalid();
                f *= ld->albedo * ps_pdf;
                pdf *= ps_pdf;
                specular_path = false;
                w = ps_wi;
                z = zp;
                continue;
            }
            z = cf_clamp(zp, PBRT_F(0.0), ld->thickness);
        } else {
            z = (z == ld->thickness) ? PBRT_F(0.0) : ld->thickness;
            f = f * layered_tr(ld->thickness, w);
        }

        Float u_c = pbrt_rng_float(&rng);
        Vec2f u_b = layered_walk_point(&rng);
        BSDFSample ibs = (z != PBRT_F(0.0))
                             ? dielectric_sample_f(ld->top_eta, ld->top_tr,
                                                   v3_neg(w), u_c, u_b, mode, PBRT_RT_ALL)
                             : layered_bottom_sample_f(ld, is_conductor, v3_neg(w), u_b, PBRT_RT_ALL);
        if (!ibs.valid || !spec_any_nonzero(ibs.f) || ibs.pdf == PBRT_F(0.0) || ibs.wi.z == PBRT_F(0.0))
            return bsdf_invalid();
        f = f * ibs.f;
        pdf *= ibs.pdf;
        specular_path = specular_path && bxdf_is_specular(ibs.flags);
        w = ibs.wi;

        if (bxdf_is_transmissive(ibs.flags)) {
            u32 flags = pbrt_same_hemisphere(wo, w) ? PBRT_BXDF_REFLECTION : PBRT_BXDF_TRANSMISSION;
            flags |= specular_path ? PBRT_BXDF_SPECULAR : PBRT_BXDF_GLOSSY;
            if (flip_wi) w = v3_neg(w);
            return bsdf_make(f, w, pdf, flags, PBRT_F(1.0), true);
        }
        f = f * pbrt_abs_cos_theta(ibs.wi);
    }
    return bsdf_invalid();
}

/* Sequence component selector before the 2D point explicitly (left-to-right). */
static Vec2f layered_pdf_point(PbrtRNG *rng, Float *uc) {
    *uc = pbrt_rng_float(rng);
    Float x = pbrt_rng_float(rng);
    Float y = pbrt_rng_float(rng);
    return vec2(x, y);
}

PBRT_NOINLINE static Float layered_pdf(const LayeredBxDFData *ld, bool is_conductor,
                                     Vec3f wo, Vec3f wi, PbrtTransportMode mode) {
    if (ld->two_sided && wo.z < PBRT_F(0.0)) {
        wo = v3_neg(wo);
        wi = v3_neg(wi);
    }

    /* Bottom reflector never transmits -> opposite-hemisphere estimator is identically 0 */
    if (!pbrt_same_hemisphere(wo, wi))
        return cf_lerp((Float)0.9f, PBRT_INV_4PI, PBRT_F(0.0));

    bool entered_top = ld->two_sided || (wo.z > PBRT_F(0.0));
    if (PBRT_UNLIKELY(!entered_top)) {
        Float bp = layered_bottom_pdf(ld, is_conductor, wo, wi, PBRT_RT_REFLECTION);
        return cf_lerp((Float)0.9f, PBRT_INV_4PI, bp);
    }

    PbrtRNG rng = pbrt_rng_make(hash_seed_vec3(ld->seed, wi), hash_vec3(wo));
    const bool bottom_is_spec = is_conductor && tr_is_smooth(ld->bottom_tr);
    const bool top_is_spec = (ld->top_eta == PBRT_F(1.0) || tr_is_smooth(ld->top_tr));
    Float pdf_sum = (Float)ld->n_samples * dielectric_pdf(ld->top_eta, ld->top_tr, wo, wi, PBRT_RT_REFLECTION);
    for (i32 s = 0; s < ld->n_samples; ++s) {
        /* Both draws precede the validity checks in v4, even for TIR. */
        Float uc;
        Vec2f u = layered_pdf_point(&rng, &uc);
        BSDFSample wos = dielectric_sample_f(ld->top_eta, ld->top_tr, wo, uc, u, mode, PBRT_RT_TRANSMISSION);
        u = layered_pdf_point(&rng, &uc);
        BSDFSample wis = dielectric_sample_f(ld->top_eta, ld->top_tr, wi, uc, u, flip_mode(mode),
                                             PBRT_RT_TRANSMISSION);
        if (!wos.valid || !spec_any_nonzero(wos.f) || !(wos.pdf > PBRT_F(0.0)) ||
            !wis.valid || !spec_any_nonzero(wis.f) || !(wis.pdf > PBRT_F(0.0))) continue;
        if (top_is_spec) {
            pdf_sum += layered_bottom_pdf(ld, is_conductor, v3_neg(wos.wi), v3_neg(wis.wi), PBRT_RT_ALL);
            continue;
        }
        BSDFSample rs = layered_bottom_sample_f(ld, is_conductor, v3_neg(wos.wi),
                                                layered_pdf_point(&rng, &uc), PBRT_RT_ALL);
        if (!rs.valid || !spec_any_nonzero(rs.f) || !(rs.pdf > PBRT_F(0.0))) continue;
        Float t_pdf = dielectric_pdf(ld->top_eta, ld->top_tr, v3_neg(rs.wi), wi, PBRT_RT_ALL);
        if (bottom_is_spec) {
            pdf_sum += t_pdf;
        } else {
            Float r_pdf = layered_bottom_pdf(ld, is_conductor, v3_neg(wos.wi), v3_neg(wis.wi), PBRT_RT_ALL);
            pdf_sum += pbrt_power_heuristic(1, wis.pdf, 1, r_pdf) * r_pdf;
            pdf_sum += pbrt_power_heuristic(1, rs.pdf, 1, t_pdf) * t_pdf;
        }
    }

    return cf_lerp((Float)0.9f, PBRT_INV_4PI, pdf_sum / (Float)ld->n_samples);
}

/* ============================================================================
 * HairBxDF (Exact Marschner / Chiang pbrt-v4, 4-Lobe f32x4 SIMD Vectorized)
 * ============================================================================ */

/* Sum v4's I0 series in term order, with four independent lobes. */
PBRT_INLINE Float4 hair_i0_4(Float4 x) {
    Float4 sum = {}, power = {1, 1, 1, 1};
    i64 factorial = 1;
    for (i32 i = 0; i < 10; ++i) {
        if (i > 1) factorial *= i;
        sum += power / (Float)(((i64)1 << (2 * i)) * factorial * factorial);
        power *= x * x;
    }
    return sum;
}

/* 4-lobe longitudinal scattering Mp[0..3] in one SIMD pass */
PBRT_INLINE Float4 hair_mp4(const HairBxDFData *hd, Float cos_ti, Float sin_ti, Float cos_to, Float sin_to) {
    Float4 c2k    = { hd->cos2k_alpha[1],  hd->cos2k_alpha[0], hd->cos2k_alpha[2], PBRT_F(1.0) };
    Float4 s2k    = { -hd->sin2k_alpha[1], hd->sin2k_alpha[0], hd->sin2k_alpha[2], PBRT_F(0.0) };
    Float4 sin_tp = sin_to * c2k + cos_to * s2k;
    Float4 cos_tp = __builtin_elementwise_abs(cos_to * c2k - sin_to * s2k);

    Float4 v      = { hd->v[0], hd->v[1], hd->v[2], hd->v[3] };
    Float4 a4     = (cos_ti * cos_tp) / v;
    Float4 b4     = (sin_ti * sin_tp) / v;

    Float4 v12    = { PBRT_F(12.0), PBRT_F(12.0), PBRT_F(12.0), PBRT_F(12.0) };
    Float4 v1     = { PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0) };
    FloatMask4 gt12   = (a4 > v12);
    Float4 a_poly = gt12 ? v12 : a4;
    Float4 i0_4   = hair_i0_4(a_poly);
    Float4 a_safe = gt12 ? a4 : v1;
    Float4 inv_a  = v1 / a_safe;
    Float4 log_in = gt12 ? inv_a : i0_4;
    Float4 lg4    = (Float4){ cf_log(log_in[0]), cf_log(log_in[1]),
                              cf_log(log_in[2]), cf_log(log_in[3]) };
    // LogI0 uses log(2 * Pi) with Pi already rounded to Float.
    Float4 asym   = a4 + PBRT_F(0.5) * (lg4 - PBRT_F(1.8378770664093453) + PBRT_F(0.125) * inv_a);
    Float4 log_i0 = gt12 ? asym : lg4;

    Float4 arg_s  = log_i0 - b4 - hd->inv_v + 0.6931f + hd->mp_c;
    Float4 arg_l  = -b4;
    Float4 arg    = hd->mp_small ? arg_s : arg_l;
    Float4 e4     = pbrt_fast_exp4(arg);
    Float4 denom  = hd->mp_small ? v1 : hd->mp_c;
    Float4 res_l  = (e4 * i0_4) / denom;
    return hd->mp_small ? e4 : res_l;
}

/* 4-lobe azimuthal scattering Np[0..2] + 1/(2*pi) for lobe 3 in one SIMD pass */
PBRT_INLINE Float4 hair_np4(const HairBxDFData *hd, Float phi, Float gamma_t) {
    Float4 idx = {0, 1, 2, 0};
    Float4 phip = 2 * idx * gamma_t - 2 * hd->gamma_o + idx * PBRT_PI;
    Float4 d = phi - phip;
    // |phi| <= 2 pi for evaluation. Subtract one turn at a time as in
    // HairBxDF::Np. The most distant lobe can be up to 7 pi away.
    for (i32 i = 0; i < 3; ++i) {
        d = (d > PBRT_PI) ? d - 2 * PBRT_PI : d;
        d = (d < -PBRT_PI) ? d + 2 * PBRT_PI : d;
    }
    Float4 e4 = cf_exp4(-__builtin_elementwise_abs(d) / hd->logistic_scale);
    Float4 ope = PBRT_F(1.0) + e4;
    Float4 np4 = (e4 / (hd->logistic_scale * (ope * ope))) / hd->logistic_mass;
    np4[3] = PBRT_INV_2PI;
    return np4;
}

static void hair_ap(Float cos_to, Float eta, Float cos_go, SampledSpectrum T, SampledSpectrum out[4]) {
    Float cos_t = cos_to * cos_go;
    Float f = pbrt_fr_dielectric(cos_t, eta);
    out[0] = spec_splat(f);
    out[1] = T * cf_sqr(PBRT_F(1.0) - f);
    out[2] = out[1] * T * f;
    SampledSpectrum denom = spec_splat(PBRT_F(1.0)) - T * f;
    out[3] = spec_safe_div(out[2] * f * T, denom);
}

static Float hair_phi(i32 p, Float gamma_o, Float gamma_t) {
    return PBRT_F(2.0) * (Float)p * gamma_t - PBRT_F(2.0) * gamma_o + (Float)p * PBRT_PI;
}

static void hair_scale_tilt(const HairBxDFData *hd, i32 p, Float sin_to, Float cos_to,
                            Float *sin_tp, Float *cos_tp) {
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
    *cos_tp = cf_fabs(*cos_tp);
}

static Float hair_path_length(const HairBxDFData *hd, Float sin_to, Float cos_to, Float *out_gamma_t) {
    Float sin_tt = sin_to / hd->eta;
    Float cos_tt = cf_safe_sqrt(PBRT_F(1.0) - sin_tt * sin_tt);
    Float etap   = (cos_to > PBRT_F(0.0)) ? (cf_safe_sqrt(hd->eta * hd->eta - sin_to * sin_to) / cos_to) : PBRT_INF;
    Float sin_gt = hd->h / etap;
    Float cos_gt = cf_safe_sqrt(PBRT_F(1.0) - sin_gt * sin_gt);
    if (out_gamma_t) *out_gamma_t = cf_safe_asin(sin_gt);

    return (cos_tt > PBRT_F(0.0)) ? (PBRT_F(2.0) * cos_gt / cos_tt) : PBRT_INF;
}

static void hair_attenuation(const HairBxDFData *hd, Float path_c, Float cos_to, SampledSpectrum ap[4]) {
    SampledSpectrum T;
    for (i32 k = 0; k < 4; ++k) {
        Float sa = hd->sigma_a[k];
        T[k] = (sa == PBRT_F(0.0) || path_c == PBRT_F(0.0)) ? PBRT_F(1.0) : cf_exp(-sa * path_c);
    }
    hair_ap(cos_to, hd->eta, hd->cos_go, T, ap);
}

/* v4 ApPDF receives only cos(theta_o). Recovering the sine and dividing
 * by the sum per lobe matter for both selection and remapping of uc. */
static void hair_compute_ap_and_pdf(const HairBxDFData *hd, Float sin_to, Float cos_to,
                                    Float *out_gamma_t, SampledSpectrum ap[4], Float pdf[4]) {
    Float path = hair_path_length(hd, sin_to, cos_to, out_gamma_t);
    hair_attenuation(hd, path, cos_to, ap);
    if (!pdf) return;

    Float sin_pdf = cf_safe_sqrt(PBRT_F(1.0) - cos_to * cos_to);
    Float pdf_path = hair_path_length(hd, sin_pdf, cos_to, nullptr);
    SampledSpectrum pdf_ap[4];
    if (pdf_path != path) {
        hair_attenuation(hd, pdf_path, cos_to, pdf_ap);
        ap = pdf_ap;
    }
    Float y[4], sum = 0;
    for (i32 i = 0; i < 4; ++i) {
        y[i] = spec_avg(ap[i]);
        sum += y[i];
    }
    for (i32 i = 0; i < 4; ++i)
        pdf[i] = sum > 0 ? y[i] / sum : PBRT_F(0.25);
}

static SampledSpectrum hair_value(const SampledSpectrum ap[4], Float4 mp, Float4 np, Vec3f wi) {
    SampledSpectrum f = ap[0] * mp[0] * np[0] + ap[1] * mp[1] * np[1] +
                        ap[2] * mp[2] * np[2] + (ap[3] * mp[3]) / (2 * PBRT_PI);
    Float abs_ct = pbrt_abs_cos_theta(wi);
    return abs_ct > 0 ? f / abs_ct : f;
}

static Float hair_density(const Float weights[4], Float4 mp, Float4 np) {
    Float4 v = mp * (Float4){ weights[0], weights[1], weights[2], weights[3] } * np;
    return v[0] + v[1] + v[2] + v[3];
}

static void hair_eval_core(const HairBxDFData *hd, Vec3f wo, Vec3f wi,
                           SampledSpectrum *out_f, Float *out_pdf) {
    Float sin_to = wo.x, cos_to = cf_safe_sqrt(PBRT_F(1.0) - sin_to * sin_to);
    Float phi_o  = cf_atan2(wo.z, wo.y);
    Float sin_ti = wi.x, cos_ti = cf_safe_sqrt(PBRT_F(1.0) - sin_ti * sin_ti);
    Float phi_i  = cf_atan2(wi.z, wi.y);

    Float gamma_t = PBRT_F(0.0);
    SampledSpectrum ap[4];
    Float ap_pdf[4];
    hair_compute_ap_and_pdf(hd, sin_to, cos_to, &gamma_t, ap, out_pdf ? ap_pdf : nullptr);

    Float4 mp = hair_mp4(hd, cos_ti, sin_ti, cos_to, sin_to);
    Float4 np = hair_np4(hd, phi_i - phi_o, gamma_t);
    if (out_f) *out_f = hair_value(ap, mp, np, wi);
    if (out_pdf) *out_pdf = hair_density(ap_pdf, mp, np);
}

static SampledSpectrum hair_f(const HairBxDFData *hd, Vec3f wo, Vec3f wi) {
    SampledSpectrum f;
    hair_eval_core(hd, wo, wi, &f, nullptr);
    return f;
}

static Float hair_pdf(const HairBxDFData *hd, Vec3f wo, Vec3f wi) {
    Float pdf = PBRT_F(0.0);
    hair_eval_core(hd, wo, wi, nullptr, &pdf);
    return pdf;
}

static BSDFSample hair_sample_f(const HairBxDFData *hd, Vec3f wo, Float uc, Vec2f u) {
    Float sin_to = wo.x, cos_to = cf_safe_sqrt(PBRT_F(1.0) - sin_to * sin_to);
    Float phi_o  = cf_atan2(wo.z, wo.y);

    Float gamma_t = PBRT_F(0.0);
    SampledSpectrum ap[4];
    Float ap_pdf[4];
    hair_compute_ap_and_pdf(hd, sin_to, cos_to, &gamma_t, ap, ap_pdf);

    i32 p = pbrt_sample_discrete(ap_pdf, 4, uc, nullptr, &uc);
    if (p < 0) return bsdf_invalid();

    Float sin_tp, cos_tp;
    hair_scale_tilt(hd, p, sin_to, cos_to, &sin_tp, &cos_tp);

    Float cos_t = PBRT_F(1.0) + hd->v[p] * cf_log(cf_max(u.x, PBRT_F(1e-5)) + (PBRT_F(1.0) - u.x) * pbrt_fast_exp(-PBRT_F(2.0) / hd->v[p]));
    Float sin_t = cf_safe_sqrt(PBRT_F(1.0) - cos_t * cos_t);
    Float cos_p = cf_cos(PBRT_F(2.0) * PBRT_PI * u.y);
    Float sin_ti = -cos_t * sin_tp + sin_t * cos_p * cos_tp;
    Float cos_ti = cf_safe_sqrt(PBRT_F(1.0) - sin_ti * sin_ti);

    Float dphi = (p < 3) ? (hair_phi(p, hd->gamma_o, gamma_t) + pbrt_sample_trimmed_logistic(uc, hd->s, -PBRT_PI, PBRT_PI))
                       : (PBRT_F(2.0) * PBRT_PI * uc);
    Float phi_i = phi_o + dphi;
    Float sp, cp;
    cf_sincos(phi_i, &sp, &cp);
    Vec3f wi = { sin_ti, cos_ti * cp, cos_ti * sp };

    Float4 mp = hair_mp4(hd, cos_ti, sin_ti, cos_to, sin_to);
    // The sample density uses the drawn azimuth. Evaluate f at the
    // resulting direction, exactly as a separate call to hair_f would.
    Float pdf = hair_density(ap_pdf, mp, hair_np4(hd, dphi, gamma_t));
    Float phi = cf_atan2(wi.z, wi.y) - phi_o;
    SampledSpectrum fsum = hair_value(ap, mp, hair_np4(hd, phi, gamma_t), wi);
    return bsdf_make(fsum, wi, pdf, PBRT_BXDF_GLOSSY_REFL, PBRT_F(1.0), false);
}

SampledSpectrum pbrt_hair_sigma_a_from_concentration(Float ce, Float cp, const SampledWavelengths *swl) {
    Vec3f rgb = pbrt_hair_concentration_rgb(ce, cp);
    return pbrt_rgb_unbounded_sample(pbrt_colorspace_get(PBRT_CS_SRGB), rgb, swl);
}

SampledSpectrum pbrt_hair_sigma_a_from_reflectance(SampledSpectrum c, Float beta_n) {
    Float b2 = beta_n * beta_n, b3 = b2 * beta_n, b4 = b2 * b2, b5 = b4 * beta_n;
    Float denom = 5.969f - 0.215f * beta_n + 2.532f * b2 - 10.73f * b3 +
                  5.574f * b4 + 0.245f * b5;
    SampledSpectrum res;
    for (i32 k = 0; k < 4; ++k) {
        Float ck = c[k];
        if (ck <= PBRT_F(0.0)) {
            res[k] = (ck < PBRT_F(0.0)) ? PBRT_F(0.0) : PBRT_INF;
        } else {
            if (ck > PBRT_F(1.0)) ck = PBRT_F(1.0);
            Float q = cf_log(ck) / denom;
            res[k] = q * q;
        }
    }
    return res;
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

#ifdef PBRT_FLOAT_AS_DOUBLE
/* Promote a validated RGL dtype-10 (IEEE-754 f32) tensor field to Float (f64). */
static Float *rgl_promote_f32(const RglField *f) {
    usize count = 1u;
    for (u16 j = 0; j < f->ndim; ++j) count *= f->shape[j];
    Float *dst = (Float *)sys_alloc(count * sizeof(Float));
    if (!dst) return nullptr;
    for (usize i = 0; i < count; ++i) {
        f32 v;
        memcpy(&v, f->data + i * 4u, 4u);
        dst[i] = (Float)v;
    }
    return dst;
}
#endif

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
    if (!brdf) {
        sys_free(fields);
        return nullptr;
    }
    brdf->isotropic = (f_phi_i->shape[0] <= 2);

    brdf->n_wavelengths = (i32)f_wls->shape[0];
#ifdef PBRT_FLOAT_AS_DOUBLE
    /* RGL tensor_file dtype 10 stores IEEE-754 32-bit floats on disk. */
    Float *phi_buf   = rgl_promote_f32(f_phi_i);
    Float *theta_buf = rgl_promote_f32(f_theta_i);
    Float *wl_buf    = rgl_promote_f32(f_wls);
    Float *ndf_buf   = rgl_promote_f32(f_ndf);
    Float *sigma_buf = rgl_promote_f32(f_sigma);
    Float *vndf_buf  = rgl_promote_f32(f_vndf);
    Float *lum_buf   = rgl_promote_f32(f_luminance);
    Float *spec_buf  = rgl_promote_f32(f_spectra);
    if (!phi_buf || !theta_buf || !wl_buf || !ndf_buf ||
        !sigma_buf || !vndf_buf || !lum_buf || !spec_buf) {
        sys_free(phi_buf); sys_free(theta_buf); sys_free(wl_buf);
        sys_free(ndf_buf); sys_free(sigma_buf); sys_free(vndf_buf);
        sys_free(lum_buf); sys_free(spec_buf);
        sys_free(brdf);
        sys_free(fields);
        return nullptr;
    }
    brdf->wavelengths = wl_buf;

    pbrt_pl2d_init(&brdf->ndf, ndf_buf,
                   (i32)f_ndf->shape[1], (i32)f_ndf->shape[0], 0, nullptr, nullptr, false, false);
    pbrt_pl2d_init(&brdf->sigma, sigma_buf,
                   (i32)f_sigma->shape[1], (i32)f_sigma->shape[0], 0, nullptr, nullptr, false, false);

    i32 pres2[2] = { (i32)f_phi_i->shape[0], (i32)f_theta_i->shape[0] };
    const Float *pval2[2] = { phi_buf, theta_buf };
    pbrt_pl2d_init(&brdf->vndf, vndf_buf,
                   (i32)f_vndf->shape[3], (i32)f_vndf->shape[2], 2, pres2, pval2, true, true);
    pbrt_pl2d_init(&brdf->luminance, lum_buf,
                   (i32)f_luminance->shape[3], (i32)f_luminance->shape[2], 2, pres2, pval2, true, true);

    i32 pres3[3] = { (i32)f_phi_i->shape[0], (i32)f_theta_i->shape[0], (i32)f_wls->shape[0] };
    const Float *pval3[3] = { phi_buf, theta_buf, wl_buf };
    pbrt_pl2d_init(&brdf->spectra, spec_buf,
                   (i32)f_spectra->shape[4], (i32)f_spectra->shape[3], 3, pres3, pval3, false, false);

    sys_free(phi_buf); sys_free(theta_buf);
    sys_free(ndf_buf); sys_free(sigma_buf); sys_free(vndf_buf);
    sys_free(lum_buf); sys_free(spec_buf);
#else
    const Float *phi_ptr   = (const Float *)f_phi_i->data;
    const Float *theta_ptr = (const Float *)f_theta_i->data;
    const Float *wl_ptr    = (const Float *)f_wls->data;

    brdf->wavelengths = (Float *)sys_alloc((usize)brdf->n_wavelengths * sizeof(Float));
    if (!brdf->wavelengths) {
        sys_free(brdf);
        sys_free(fields);
        return nullptr;
    }
    memcpy(brdf->wavelengths, wl_ptr, (usize)brdf->n_wavelengths * sizeof(Float));

    pbrt_pl2d_init(&brdf->ndf, (const Float *)f_ndf->data,
                   (i32)f_ndf->shape[1], (i32)f_ndf->shape[0], 0, nullptr, nullptr, false, false);
    pbrt_pl2d_init(&brdf->sigma, (const Float *)f_sigma->data,
                   (i32)f_sigma->shape[1], (i32)f_sigma->shape[0], 0, nullptr, nullptr, false, false);

    i32 pres2[2] = { (i32)f_phi_i->shape[0], (i32)f_theta_i->shape[0] };
    const Float *pval2[2] = { phi_ptr, theta_ptr };
    pbrt_pl2d_init(&brdf->vndf, (const Float *)f_vndf->data,
                   (i32)f_vndf->shape[3], (i32)f_vndf->shape[2], 2, pres2, pval2, true, true);
    pbrt_pl2d_init(&brdf->luminance, (const Float *)f_luminance->data,
                   (i32)f_luminance->shape[3], (i32)f_luminance->shape[2], 2, pres2, pval2, true, true);

    i32 pres3[3] = { (i32)f_phi_i->shape[0], (i32)f_theta_i->shape[0], (i32)f_wls->shape[0] };
    const Float *pval3[3] = { phi_ptr, theta_ptr, wl_ptr };
    pbrt_pl2d_init(&brdf->spectra, (const Float *)f_spectra->data,
                   (i32)f_spectra->shape[4], (i32)f_spectra->shape[3], 3, pres3, pval3, false, false);
#endif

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

static Float meas_theta2u(Float theta) { return cf_sqrt(cf_max(PBRT_F(0.0), theta * (PBRT_F(2.0) / PBRT_PI))); }
static Float meas_phi2u(Float phi)     { return phi * PBRT_INV_2PI + PBRT_F(0.5); }
static Float meas_u2theta(Float u)     { return u * u * PBRT_PI_OVER_2; }
static Float meas_u2phi(Float u)       { return (PBRT_F(2.0) * u - PBRT_F(1.0)) * PBRT_PI; }

static Float measured_pdf(const MeasuredBxDFData *brdf, Vec3f wo, Vec3f wi, u32 sample_flags) {
    if (!brdf || !(sample_flags & PBRT_RT_REFLECTION) || !pbrt_same_hemisphere(wo, wi))
        return PBRT_F(0.0);
    if (wo.z < PBRT_F(0.0)) { wo = v3_neg(wo); wi = v3_neg(wi); }
    Vec3f wm = v3_add(wi, wo);
    if (v3_len_sq(wm) == PBRT_F(0.0)) return PBRT_F(0.0);
    wm = v3_norm(wm);

    Float theta_o = pbrt_spherical_theta(wo), phi_o = cf_atan2(wo.y, wo.x);
    Float sin_tm = cf_sqrt(wm.x * wm.x + wm.y * wm.y);
    Float theta_m = cf_atan2(sin_tm, wm.z), phi_m = cf_atan2(wm.y, wm.x);
    Vec2f u_wm = { meas_theta2u(theta_m), meas_phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m) };
    u_wm.y -= cf_floor(u_wm.y);

    PL2DAngles angles = pbrt_pl2d_angles(&brdf->vndf, phi_o, theta_o);
    PLSample ui = pbrt_pl2d_invert2(&brdf->vndf, u_wm, &angles);
    Float lum_pdf = pbrt_pl2d_eval2(&brdf->luminance, ui.p, &angles);
    Float jac = PBRT_F(4.0) * v3_dot(wo, wm) * cf_max(PBRT_F(2.0) * PBRT_PI * PBRT_PI * u_wm.x * sin_tm, (Float)1e-6f);
    return jac > PBRT_F(0.0) ? (ui.pdf * lum_pdf / jac) : PBRT_F(0.0);
}

static SampledSpectrum measured_f_and_pdf(const MeasuredBxDFData *brdf, Float4 lambda,
                                          Vec3f wo, Vec3f wi, u32 sample_flags, Float *out_pdf) {
    if (!brdf || !pbrt_same_hemisphere(wo, wi)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    if (wo.z < PBRT_F(0.0)) { wo = v3_neg(wo); wi = v3_neg(wi); }
    Vec3f wm = v3_add(wi, wo);
    Float wm_l2 = v3_len_sq(wm);
    if (wm_l2 == PBRT_F(0.0)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    wm = v3_div(wm, cf_sqrt(wm_l2));

    Float theta_o = pbrt_spherical_theta(wo), phi_o = cf_atan2(wo.y, wo.x);
    Float sin_tm = cf_sqrt(wm.x * wm.x + wm.y * wm.y);
    Float theta_m = cf_atan2(sin_tm, wm.z), phi_m = cf_atan2(wm.y, wm.x);
    Vec2f u_wo = { meas_theta2u(theta_o), meas_phi2u(phi_o) };
    Vec2f u_wm = { meas_theta2u(theta_m), meas_phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m) };
    u_wm.y -= cf_floor(u_wm.y);

    PL2DAngles angles = pbrt_pl2d_angles(&brdf->vndf, phi_o, theta_o);
    PLSample ui = pbrt_pl2d_invert2(&brdf->vndf, u_wm, &angles);

    // Direct evaluation multiplies the spectrum before dividing. Sample_f
    // instead computes one scalar factor for all wavelengths.
    SampledSpectrum fr = spec_clamp_zero(pbrt_pl2d_eval_spectra(&brdf->spectra, ui.p, &angles, lambda));
    Float ndf = pbrt_pl2d_eval(&brdf->ndf, u_wm, nullptr);
    Float den = PBRT_F(4.0) * pbrt_pl2d_eval(&brdf->sigma, u_wo, nullptr) * pbrt_cos_theta(wi);
    SampledSpectrum value = fr * ndf / den;
    if (out_pdf) {
        if ((sample_flags & PBRT_RT_REFLECTION) && spec_any_nonzero(value)) {
            Float lum_pdf = pbrt_pl2d_eval2(&brdf->luminance, ui.p, &angles);
            Float jac     = PBRT_F(4.0) * v3_dot(wo, wm) * cf_max(PBRT_F(2.0) * PBRT_PI * PBRT_PI * u_wm.x * sin_tm, (Float)1e-6f);
            *out_pdf    = jac > PBRT_F(0.0) ? (ui.pdf * lum_pdf / jac) : PBRT_F(0.0);
        } else {
            *out_pdf = PBRT_F(0.0);
        }
    }
    return value;
}

static SampledSpectrum measured_f(const MeasuredBxDFData *brdf, Float4 lambda, Vec3f wo, Vec3f wi) {
    return measured_f_and_pdf(brdf, lambda, wo, wi, PBRT_RT_ALL, nullptr);
}

static BSDFSample measured_sample_f(const MeasuredBxDFData *brdf, Float4 lambda,
                                    Vec3f wo, Vec2f u, u32 sample_flags) {
    if (!brdf || !(sample_flags & PBRT_RT_REFLECTION)) return bsdf_invalid();
    bool flip_wi = false;
    if (wo.z <= PBRT_F(0.0)) { wo = v3_neg(wo); flip_wi = true; }

    Float theta_o = pbrt_spherical_theta(wo), phi_o = cf_atan2(wo.y, wo.x);
    PL2DAngles angles = pbrt_pl2d_angles(&brdf->vndf, phi_o, theta_o);

    PLSample sl = pbrt_pl2d_sample2(&brdf->luminance, u, &angles);
    if (!(sl.pdf > 0) || !cf_isfinite(sl.pdf)) return bsdf_invalid();
    Vec2f ul = sl.p;
    Float lum_pdf = sl.pdf;

    PLSample sv = pbrt_pl2d_sample2(&brdf->vndf, ul, &angles);
    if (!(sv.pdf > 0) || !cf_isfinite(sv.pdf)) return bsdf_invalid();
    Vec2f u_wm = sv.p;
    Float pdf = sv.pdf;

    Float phi_m = meas_u2phi(u_wm.y), theta_m = meas_u2theta(u_wm.x);
    if (brdf->isotropic) phi_m += phi_o;
    Float sin_tm, cos_tm;
    cf_sincos(theta_m, &sin_tm, &cos_tm);
    Vec3f wm = pbrt_spherical_direction(sin_tm, cos_tm, phi_m);
    Vec3f wi = pbrt_reflect(wo, wm);
    if (wi.z <= PBRT_F(0.0)) return bsdf_invalid();

    // Rounding a reflected direction near a pole or seam may change its
    // reconstructed azimuth. Keep the sampled side when representable.
    Float extent = v3_dot(wo, wm) * sin_tm;
    if (extent * cf_min(u_wm.y, 1 - u_wm.y) <= cf_sqrt(1 - PBRT_ONE_MINUS_EPS)) {
        Float phi = meas_u2phi(u_wm.y);
        for (int step = 0; step < 2; ++step) {
            Vec3f m = v3_add(wo, wi);
            if (v3_len_sq(m) == 0) return bsdf_invalid();
            m = v3_norm(m);
            Float azimuth = cf_atan2(m.y, m.x);
            Float y = meas_phi2u(brdf->isotropic ? azimuth - phi_o : azimuth);
            y -= cf_floor(y);
            if (cf_fabs(y - u_wm.y) <= .5f) break;
            phi = phi > 0 ? pbrt_next_float_down(phi) : pbrt_next_float_up(phi);
            Vec3f next = pbrt_spherical_direction(sin_tm, cos_tm, brdf->isotropic ? phi + phi_o : phi);
            Vec3f candidate = pbrt_reflect(wo, next);
            if (candidate.z <= 0) break;
            wi = candidate;
        }
        pdf = measured_pdf(brdf, wo, wi, sample_flags);
        if (!(pdf > 0) || !cf_isfinite(pdf)) return bsdf_invalid();
        SampledSpectrum value = measured_f(brdf, lambda, wo, wi);
        return bsdf_make(value, flip_wi ? v3_neg(wi) : wi, pdf, PBRT_BXDF_GLOSSY_REFL, PBRT_F(1.0), false);
    }

    SampledSpectrum fr = spec_clamp_zero(pbrt_pl2d_eval_spectra(&brdf->spectra, ul, &angles, lambda));
    Vec2f u_wo = { meas_theta2u(theta_o), meas_phi2u(phi_o) };
    Float scale = pbrt_pl2d_eval(&brdf->ndf, u_wm, nullptr) /
                (PBRT_F(4.0) * pbrt_pl2d_eval(&brdf->sigma, u_wo, nullptr) * pbrt_abs_cos_theta(wi));
    fr = fr * scale;

    Float jac = PBRT_F(4.0) * v3_dot(wo, wm) * cf_max(PBRT_F(2.0) * PBRT_PI * PBRT_PI * u_wm.x * sin_tm, (Float)1e-6f);
    // Match the separate VNDF density conversion before applying luminance.
    pdf = (jac > PBRT_F(0.0)) ? ((pdf / jac) * lum_pdf) : PBRT_F(0.0);
    if (flip_wi) wi = v3_neg(wi);
    return bsdf_make(fr, wi, pdf, PBRT_BXDF_GLOSSY_REFL, PBRT_F(1.0), false);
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

PbrtBxDF pbrt_bxdf_diffuse_trans(SampledSpectrum R, SampledSpectrum T, Float scale) {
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

PbrtBxDF pbrt_bxdf_dielectric(Float eta, TrowbridgeReitz tr) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_DIELECTRIC;
    Float e = (eta == PBRT_F(0.0)) ? PBRT_F(1.0) : eta;
    b.dielectric.eta = e;
    b.dielectric.tr = tr;
    b.dielectric.is_dispersive = false;
    return b;
}

PbrtBxDF pbrt_bxdf_dielectric_spectral(i32 eta_spec_id, TrowbridgeReitz tr, SampledWavelengths *swl) {
    Float sampled_eta = pbrt_named_spectrum_eval(eta_spec_id, swl->lambda[0]);
    pbrt_swl_terminate_secondary(swl);
    if (sampled_eta == PBRT_F(0.0)) sampled_eta = PBRT_F(1.0);
    PbrtBxDF b = pbrt_bxdf_dielectric(sampled_eta, tr);
    b.dielectric.is_dispersive = true;
    return b;
}

PbrtBxDF pbrt_bxdf_thin_dielectric(Float eta) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_THIN_DIELECTRIC;
    b.thin_dielectric.eta = (eta == PBRT_F(0.0)) ? PBRT_F(1.0) : eta;
    b.thin_dielectric.is_dispersive = false;
    return b;
}

PbrtBxDF pbrt_bxdf_thin_dielectric_spectral(i32 eta_spec_id, SampledWavelengths *swl) {
    Float sampled_eta = pbrt_named_spectrum_eval(eta_spec_id, swl->lambda[0]);
    pbrt_swl_terminate_secondary(swl);
    if (sampled_eta == PBRT_F(0.0)) sampled_eta = PBRT_F(1.0);
    PbrtBxDF b = pbrt_bxdf_thin_dielectric(sampled_eta);
    b.thin_dielectric.is_dispersive = true;
    return b;
}

PbrtBxDF pbrt_bxdf_coated_diffuse(TrowbridgeReitz top_tr, Float top_eta, SampledSpectrum R,
                                  Float thickness, SampledSpectrum albedo, Float g,
                                  i32 max_depth, i32 n_samples, bool two_sided) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_COATED_DIFFUSE;
    b.layered.top_tr = top_tr;
    Float te = (top_eta == PBRT_F(0.0)) ? PBRT_F(1.0) : top_eta;
    b.layered.top_eta = te;
    b.layered.bottom_r_or_eta = R;
    b.layered.thickness = cf_max(thickness, PBRT_FLOAT_MIN);
    b.layered.albedo = albedo;
    b.layered.g = g;
    b.layered.max_depth = max_depth;
    b.layered.n_samples = n_samples > 0 ? n_samples : 1;
    b.layered.two_sided = two_sided;
    b.layered.seed = 0;
    return b;
}

PbrtBxDF pbrt_bxdf_coated_conductor(TrowbridgeReitz top_tr, Float top_eta,
                                    TrowbridgeReitz bottom_tr, SampledSpectrum eta, SampledSpectrum k,
                                    Float thickness, SampledSpectrum albedo, Float g,
                                    i32 max_depth, i32 n_samples, bool two_sided) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_COATED_CONDUCTOR;
    b.layered.top_tr = top_tr;
    Float te = (top_eta == PBRT_F(0.0)) ? PBRT_F(1.0) : top_eta;
    b.layered.top_eta = te;
    b.layered.bottom_tr = bottom_tr;
    b.layered.bottom_r_or_eta = eta;
    b.layered.bottom_k = k;
    b.layered.thickness = cf_max(thickness, PBRT_FLOAT_MIN);
    b.layered.albedo = albedo;
    b.layered.g = g;
    b.layered.max_depth = max_depth;
    b.layered.n_samples = n_samples > 0 ? n_samples : 1;
    b.layered.two_sided = two_sided;
    b.layered.seed = 0;
    return b;
}

PbrtBxDF pbrt_bxdf_hair(Float h, Float eta, SampledSpectrum sigma_a,
                        Float beta_m, Float beta_n, Float alpha_deg) {
    PbrtBxDF b = {0};
    b.kind = PBRT_BXDF_KIND_HAIR;
    HairBxDFData *hd = &b.hair;
    hd->h = cf_clamp(h, -PBRT_F(1.0), PBRT_F(1.0));
    hd->eta = eta;
    hd->sigma_a = sigma_a;
    hd->beta_m = cf_clamp(beta_m, PBRT_F(0.0), PBRT_F(1.0));
    hd->beta_n = cf_clamp(beta_n, PBRT_F(0.0), PBRT_F(1.0));

    Float bm = hd->beta_m;
    Float bm2 = bm * bm;
    Float bm4 = bm2 * bm2;
    // Pow<20> and Pow<22> in v4 square the fifth power first.
    Float bm10 = cf_sqr(bm4 * bm);
    hd->v[0] = cf_sqr(0.726f * bm + 0.812f * bm2 + 3.7f * cf_sqr(bm10));
    hd->v[1] = PBRT_F(0.25) * hd->v[0];
    hd->v[2] = PBRT_F(4.0) * hd->v[0];
    hd->v[3] = hd->v[2];

    Float bn = hd->beta_n;
    Float bn2 = bn * bn;
    Float bn4 = bn2 * bn2;
    Float bn11 = cf_sqr(bn4 * bn) * bn;
    hd->s = 0.626657069f * (0.265f * bn + 1.194f * bn2 + 5.372f * cf_sqr(bn11));

    hd->sin2k_alpha[0] = cf_sin(pbrt_radians(alpha_deg));
    hd->cos2k_alpha[0] = cf_safe_sqrt(PBRT_F(1.0) - cf_sqr(hd->sin2k_alpha[0]));
    for (i32 i = 1; i < 3; ++i) {
        hd->sin2k_alpha[i] = PBRT_F(2.0) * hd->cos2k_alpha[i - 1] * hd->sin2k_alpha[i - 1];
        hd->cos2k_alpha[i] = cf_sqr(hd->cos2k_alpha[i - 1]) - cf_sqr(hd->sin2k_alpha[i - 1]);
    }

    /* Precompute 4-lobe SIMD constants for HairBxDF */
    for (i32 p = 0; p < 4; ++p) {
        Float vp = hd->v[p];
        Float inv = PBRT_F(1.0) / vp;
        hd->inv_v[p] = inv;
        if (vp <= PBRT_F(0.1)) {
            hd->mp_small[p] = -1;
            hd->mp_c[p] = cf_log(PBRT_F(1.0) / (PBRT_F(2.0) * vp));
        } else {
            hd->mp_small[p] = 0;
            hd->mp_c[p] = cf_sinh(inv) * PBRT_F(2.0) * vp;
        }
    }
    hd->gamma_o = cf_safe_asin(hd->h);
    hd->cos_go  = cf_safe_sqrt(PBRT_F(1.0) - hd->h * hd->h);
    Float s_safe = hd->s > 0 ? hd->s : PBRT_F(1e-6);
    hd->logistic_scale = s_safe;
    Float pa      = pbrt_invert_logistic_sample(-PBRT_PI, s_safe);
    Float pb      = pbrt_invert_logistic_sample(PBRT_PI, s_safe);
    Float span    = pb - pa;
    hd->logistic_mass = span;
    return b;
}

PbrtBxDF pbrt_bxdf_normalized_fresnel(Float eta) {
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
        return dielectric_f(bxdf->dielectric.eta, bxdf->dielectric.tr, wo, wi, mode);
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
        Float eta = bxdf->norm_fresnel.eta;
        Float c = PBRT_F(1.0) - PBRT_F(2.0) * pbrt_fresnel_moment1(PBRT_F(1.0) / eta);
        Float val = (PBRT_F(1.0) - pbrt_fr_dielectric(pbrt_cos_theta(wi), eta)) / (c * PBRT_PI);
        if (mode == PBRT_TRANSPORT_RADIANCE) val *= eta * eta;
        return spec_splat(val);
    }
    case PBRT_BXDF_KIND_MEASURED:
        return measured_f(bxdf->measured.data, bxdf->measured.lambda, wo, wi);
    default:
        return spec_zero();
    }
}

Float pbrt_bxdf_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi, PbrtTransportMode mode,
                  u32 sample_flags) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        return diffuse_pdf(wo, wi, sample_flags);
    case PBRT_BXDF_KIND_DIFFUSE_TRANS: {
        Float pr = (sample_flags & PBRT_RT_REFLECTION)   ? spec_max_comp(bxdf->diffuse_trans.R) : PBRT_F(0.0);
        Float pt = (sample_flags & PBRT_RT_TRANSMISSION) ? spec_max_comp(bxdf->diffuse_trans.T) : PBRT_F(0.0);
        if (pr == PBRT_F(0.0) && pt == PBRT_F(0.0)) return PBRT_F(0.0);
        Float w = pbrt_same_hemisphere(wo, wi) ? (pr / (pr + pt)) : (pt / (pr + pt));
        return w * pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi));
    }
    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_pdf(bxdf->conductor.tr, wo, wi, sample_flags);
    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_pdf(bxdf->dielectric.eta, bxdf->dielectric.tr, wo, wi, sample_flags);
    case PBRT_BXDF_KIND_THIN_DIELECTRIC:
        return PBRT_F(0.0);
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
        return PBRT_F(0.0);
    }
}

SampledSpectrum pbrt_bxdf_f_and_pdf(const PbrtBxDF *bxdf, Vec3f wo, Vec3f wi,
                                    PbrtTransportMode mode, u32 sample_flags, Float *out_pdf) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        if (!pbrt_same_hemisphere(wo, wi)) {
            if (out_pdf) *out_pdf = PBRT_F(0.0);
            return spec_zero();
        }
        if (out_pdf)
            *out_pdf = (sample_flags & PBRT_RT_REFLECTION)
                           ? pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi))
                           : PBRT_F(0.0);
        return bxdf->diffuse.R * PBRT_INV_PI;
    case PBRT_BXDF_KIND_DIFFUSE_TRANS: {
        bool same = pbrt_same_hemisphere(wo, wi);
        if (out_pdf) {
            Float pr = (sample_flags & PBRT_RT_REFLECTION)   ? spec_max_comp(bxdf->diffuse_trans.R) : PBRT_F(0.0);
            Float pt = (sample_flags & PBRT_RT_TRANSMISSION) ? spec_max_comp(bxdf->diffuse_trans.T) : PBRT_F(0.0);
            Float ps = pr + pt;
            *out_pdf = (ps > PBRT_F(0.0))
                           ? ((same ? pr : pt) / ps * pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi)))
                           : PBRT_F(0.0);
        }
        return same ? (bxdf->diffuse_trans.R * PBRT_INV_PI)
                    : (bxdf->diffuse_trans.T * PBRT_INV_PI);
    }
    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_f_and_pdf(bxdf->conductor.tr, bxdf->conductor.eta, bxdf->conductor.k,
                                   wo, wi, sample_flags, out_pdf);
    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_f_and_pdf(bxdf->dielectric.eta, bxdf->dielectric.tr,
                                    wo, wi, mode, sample_flags, out_pdf);
    case PBRT_BXDF_KIND_THIN_DIELECTRIC:
        if (out_pdf) *out_pdf = PBRT_F(0.0);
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
            if (out_pdf) *out_pdf = PBRT_F(0.0);
            return spec_zero();
        }
        if (out_pdf)
            *out_pdf = (sample_flags & PBRT_RT_REFLECTION)
                           ? pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi))
                           : PBRT_F(0.0);
        Float eta = bxdf->norm_fresnel.eta;
        Float c = PBRT_F(1.0) - PBRT_F(2.0) * pbrt_fresnel_moment1(PBRT_F(1.0) / eta);
        Float val = (PBRT_F(1.0) - pbrt_fr_dielectric(pbrt_cos_theta(wi), eta)) / (c * PBRT_PI);
        if (mode == PBRT_TRANSPORT_RADIANCE) val *= eta * eta;
        return spec_splat(val);
    }
    case PBRT_BXDF_KIND_MEASURED:
        return measured_f_and_pdf(bxdf->measured.data, bxdf->measured.lambda,
                                  wo, wi, sample_flags, out_pdf);
    default:
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
}

BSDFSample pbrt_bxdf_sample_f(const PbrtBxDF *bxdf, Vec3f wo, Float uc, Vec2f u,
                              PbrtTransportMode mode, u32 sample_flags) {
    switch (bxdf->kind) {
    case PBRT_BXDF_KIND_DIFFUSE:
        return diffuse_sample_f(bxdf->diffuse.R, wo, u, sample_flags);

    case PBRT_BXDF_KIND_DIFFUSE_TRANS: {
        Float pr = (sample_flags & PBRT_RT_REFLECTION)   ? spec_max_comp(bxdf->diffuse_trans.R) : PBRT_F(0.0);
        Float pt = (sample_flags & PBRT_RT_TRANSMISSION) ? spec_max_comp(bxdf->diffuse_trans.T) : PBRT_F(0.0);
        if (pr == PBRT_F(0.0) && pt == PBRT_F(0.0)) return bsdf_invalid();
        if (uc < pr / (pr + pt)) {
            Vec3f wi = pbrt_sample_cosine_hemisphere(u);
            if (wo.z < PBRT_F(0.0)) wi.z = -wi.z;
            Float pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi)) * pr / (pr + pt);
            return bsdf_make(bxdf->diffuse_trans.R * PBRT_INV_PI, wi, pdf,
                             PBRT_BXDF_DIFFUSE_REFL, PBRT_F(1.0), false);
        } else {
            Vec3f wi = pbrt_sample_cosine_hemisphere(u);
            if (wo.z > PBRT_F(0.0)) wi.z = -wi.z;
            Float pdf = pbrt_cosine_hemisphere_pdf(pbrt_abs_cos_theta(wi)) * pt / (pr + pt);
            return bsdf_make(bxdf->diffuse_trans.T * PBRT_INV_PI, wi, pdf,
                             PBRT_BXDF_DIFFUSE_TRANS, PBRT_F(1.0), false);
        }
    }

    case PBRT_BXDF_KIND_CONDUCTOR:
        return conductor_sample_f(bxdf->conductor.tr, bxdf->conductor.eta,
                                  bxdf->conductor.k, wo, u, sample_flags);

    case PBRT_BXDF_KIND_DIELECTRIC:
        return dielectric_sample_f(bxdf->dielectric.eta, bxdf->dielectric.tr,
                                   wo, uc, u, mode, sample_flags);

    case PBRT_BXDF_KIND_THIN_DIELECTRIC: {
        Float R = pbrt_fr_dielectric(pbrt_abs_cos_theta(wo), bxdf->thin_dielectric.eta);
        Float T = PBRT_F(1.0) - R;
        if (R < PBRT_F(1.0)) {
            R += (T * T * R) / (PBRT_F(1.0) - R * R);
            T = PBRT_F(1.0) - R;
        }
        Float pr = (sample_flags & PBRT_RT_REFLECTION)   ? R : PBRT_F(0.0);
        Float pt = (sample_flags & PBRT_RT_TRANSMISSION) ? T : PBRT_F(0.0);
        if (pr == PBRT_F(0.0) && pt == PBRT_F(0.0)) return bsdf_invalid();
        if (uc < pr / (pr + pt)) {
            Vec3f wi = { -wo.x, -wo.y, wo.z };
            Float ct = pbrt_abs_cos_theta(wi);
            if (ct == PBRT_F(0.0)) return bsdf_invalid();
            return bsdf_make(spec_splat(R / ct), wi, pr / (pr + pt),
                             PBRT_BXDF_SPECULAR_REFL, PBRT_F(1.0), false);
        } else {
            Vec3f wi = v3_neg(wo);
            Float ct = pbrt_abs_cos_theta(wi);
            if (ct == PBRT_F(0.0)) return bsdf_invalid();
            return bsdf_make(spec_splat(T / ct), wi, pt / (pr + pt),
                             PBRT_BXDF_SPECULAR_TRANS, PBRT_F(1.0), false);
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
        if (wo.z < PBRT_F(0.0)) wi.z = -wi.z;
        return bsdf_make(pbrt_bxdf_f(bxdf, wo, wi, mode), wi,
                         diffuse_pdf(wo, wi, sample_flags), PBRT_BXDF_DIFFUSE_REFL, PBRT_F(1.0), false);
    }

    case PBRT_BXDF_KIND_MEASURED:
        return measured_sample_f(bxdf->measured.data, bxdf->measured.lambda, wo, u, sample_flags);

    default:
        return bsdf_invalid();
    }
}

BSDFSample pbrt_bxdf_sample_f_swl(const PbrtBxDF *bxdf, Vec3f wo, Float uc, Vec2f u,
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
