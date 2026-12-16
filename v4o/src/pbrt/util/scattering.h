// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_SCATTERING_H
#define PBRT_UTIL_SCATTERING_H

#include <pbrt/pbrt.h>

#include <pbrt/util/math.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/taggedptr.h>
#include <pbrt/util/vecmath.h>

namespace pbrt {

// Scattering Inline Functions
PBRT_CPU_GPU inline Vector3f Reflect(Vector3f wo, Vector3f n) {
    return -wo + 2 * Dot(wo, n) * n;
}

PBRT_CPU_GPU inline bool Refract(Vector3f wi, Normal3f n, Float eta, Float *etap,
                                 Vector3f *wt) {
    Float cosTheta_i = Dot(n, wi);
    // Potentially flip interface orientation for Snell's law
    if (cosTheta_i < 0) {
        eta = 1 / eta;
        cosTheta_i = -cosTheta_i;
        n = -n;
    }

    // Compute $\cos\,\theta_\roman{t}$ using Snell's law
    Float sin2Theta_i = std::max<Float>(0, 1 - Sqr(cosTheta_i));
    Float sin2Theta_t = sin2Theta_i / Sqr(eta);
    // Handle total internal reflection case
    if (sin2Theta_t >= 1)
        return false;

    Float cosTheta_t = std::sqrt(1 - sin2Theta_t);

    *wt = -wi / eta + (cosTheta_i / eta - cosTheta_t) * Vector3f(n);
    // Provide relative IOR along ray to caller
    if (etap)
        *etap = eta;

    return true;
}

PBRT_CPU_GPU inline Float HenyeyGreenstein(Float cosTheta, Float g) {
    // The Henyey-Greenstein phase function isn't suitable for |g| \approx
    // 1 so we clamp it before it becomes numerically instable. (It's an
    // analogous situation to BSDFs: if the BSDF is perfectly specular, one
    // should use one based on a Dirac delta distribution rather than a
    // very smooth microfacet distribution...)
    g = Clamp(g, -.99, .99);
    Float denom = 1 + Sqr(g) + 2 * g * cosTheta;
    return Inv4Pi * (1 - Sqr(g)) / (denom * SafeSqrt(denom));
}

// Fresnel Inline Functions
PBRT_CPU_GPU inline Float FrDielectric(Float cosTheta_i, Float eta) {
    cosTheta_i = Clamp(cosTheta_i, -1, 1);
    // Potentially flip interface orientation for Fresnel equations
    if (cosTheta_i < 0) {
        eta = 1 / eta;
        cosTheta_i = -cosTheta_i;
    }

    // Compute $\cos\,\theta_\roman{t}$ for Fresnel equations using Snell's law
    Float sin2Theta_i = 1 - Sqr(cosTheta_i);
    Float sin2Theta_t = sin2Theta_i / Sqr(eta);
    if (sin2Theta_t >= 1)
        return 1.f;
    Float cosTheta_t = SafeSqrt(1 - sin2Theta_t);

    Float r_parl = (eta * cosTheta_i - cosTheta_t) / (eta * cosTheta_i + cosTheta_t);
    Float r_perp = (cosTheta_i - eta * cosTheta_t) / (cosTheta_i + eta * cosTheta_t);
    return (Sqr(r_parl) + Sqr(r_perp)) / 2;
}

PBRT_CPU_GPU inline Float FrComplex(Float cosTheta_i, pstd::complex<Float> eta) {
    using Complex = pstd::complex<Float>;
    cosTheta_i = Clamp(cosTheta_i, 0, 1);
    // Compute complex $\cos\,\theta_\roman{t}$ for Fresnel equations using Snell's law
    Float sin2Theta_i = 1 - Sqr(cosTheta_i);
    Complex sin2Theta_t = sin2Theta_i / Sqr(eta);
    Complex cosTheta_t = pstd::sqrt(1 - sin2Theta_t);

    Complex r_parl = (eta * cosTheta_i - cosTheta_t) / (eta * cosTheta_i + cosTheta_t);
    Complex r_perp = (cosTheta_i - eta * cosTheta_t) / (cosTheta_i + eta * cosTheta_t);
    return (pstd::norm(r_parl) + pstd::norm(r_perp)) / 2;
}

PBRT_CPU_GPU inline SampledSpectrum FrComplex(Float cosTheta_i, SampledSpectrum eta,
                                              SampledSpectrum k) {
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
    Float c = Clamp(cosTheta_i, Float(0), Float(1));
    Float c2 = c * c;
    Float s2 = 1.f - c2;
    Float s4 = s2 * s2;

    __m128 vc = _mm_set1_ps(c);
    __m128 vc2 = _mm_set1_ps(c2);
    __m128 vs2 = _mm_set1_ps(s2);
    __m128 vs4 = _mm_set1_ps(s4);
    __m128 vzero = _mm_setzero_ps();
    __m128 vhalf = _mm_set1_ps(0.5f);
    __m128 vtwo = _mm_set1_ps(2.f);

    __m128 veta = eta.ToSSE();
    __m128 vk = k.ToSSE();
    __m128 eta2 = _mm_mul_ps(veta, veta);
    __m128 k2 = _mm_mul_ps(vk, vk);

    // Real-algebra complex Fresnel: (a + ib)^2 = (eta + ik)^2 - sin^2(theta_i)
    __m128 t0 = _mm_sub_ps(_mm_sub_ps(eta2, k2), vs2);
    __m128 fourEta2K2 = _mm_mul_ps(_mm_set1_ps(4.f), _mm_mul_ps(eta2, k2));
    __m128 a2plusb2 = _mm_sqrt_ps(_mm_add_ps(_mm_mul_ps(t0, t0), fourEta2K2));
    __m128 t1 = _mm_add_ps(a2plusb2, vc2);
    __m128 a = _mm_sqrt_ps(_mm_max_ps(vzero, _mm_mul_ps(vhalf, _mm_add_ps(a2plusb2, t0))));
    __m128 t2 = _mm_mul_ps(_mm_mul_ps(vtwo, vc), a);

    __m128 denomRs = _mm_add_ps(t1, t2);
    __m128 rs = _mm_div_ps(_mm_sub_ps(t1, t2), denomRs);
    __m128 validRs = _mm_cmpgt_ps(denomRs, vzero);
    rs = detail::SpectrumBlendVPS(_mm_set1_ps(1.f), rs, validRs);

    __m128 t3 = _mm_add_ps(_mm_mul_ps(vc2, a2plusb2), vs4);
    __m128 t4 = _mm_mul_ps(t2, vs2);
    __m128 denomRp = _mm_add_ps(t3, t4);
    __m128 rp = _mm_mul_ps(rs, _mm_div_ps(_mm_sub_ps(t3, t4), denomRp));
    __m128 validRp = _mm_cmpgt_ps(denomRp, vzero);
    rp = detail::SpectrumBlendVPS(rs, rp, validRp);

    return SampledSpectrum::FromSSE(_mm_mul_ps(vhalf, _mm_add_ps(rp, rs)));
#else
    SampledSpectrum result;
    for (int i = 0; i < NSpectrumSamples; ++i)
        result[i] = FrComplex(cosTheta_i, pstd::complex<Float>(eta[i], k[i]));
    return result;
#endif
}

// BSSRDF Utility Declarations
PBRT_CPU_GPU
Float FresnelMoment1(Float invEta);
PBRT_CPU_GPU
Float FresnelMoment2(Float invEta);

// TrowbridgeReitzDistribution Definition
class TrowbridgeReitzDistribution {
  public:
    // TrowbridgeReitzDistribution Public Methods
    TrowbridgeReitzDistribution() = default;
    PBRT_CPU_GPU
    TrowbridgeReitzDistribution(Float ax, Float ay)
        : alpha_x(ax), alpha_y(ay) {
        if (!EffectivelySmooth()) {
            // If one direction has some roughness, then the other can't
            // have zero (or very low) roughness; the computation of |e| in
            // D() blows up in that case.
            alpha_x = std::max<Float>(alpha_x, 1e-4f);
            alpha_y = std::max<Float>(alpha_y, 1e-4f);
        }
    }

    PBRT_CPU_GPU inline Float D(Vector3f wm) const {
#ifndef PBRT_CONSERVATIVE_FP
        Float cos2Theta = Sqr(wm.z);
        Float cos4Theta = Sqr(cos2Theta);
        if (cos4Theta < 1e-16f)
            return 0;
        Float term = cos2Theta + Sqr(wm.x / alpha_x) + Sqr(wm.y / alpha_y);
        return 1 / (Pi * alpha_x * alpha_y * Sqr(term));
#else
        Float tan2Theta = Tan2Theta(wm);
        if (IsInf(tan2Theta))
            return 0;
        Float cos4Theta = Sqr(Cos2Theta(wm));
        if (cos4Theta < 1e-16f)
            return 0;
        Float e = tan2Theta * (Sqr(CosPhi(wm) / alpha_x) + Sqr(SinPhi(wm) / alpha_y));
        return 1 / (Pi * alpha_x * alpha_y * cos4Theta * Sqr(1 + e));
#endif
    }

    PBRT_CPU_GPU
    bool EffectivelySmooth() const { return std::max(alpha_x, alpha_y) < 1e-3f; }

    PBRT_CPU_GPU
    Float G1(Vector3f w) const { return 1 / (1 + Lambda(w)); }

    PBRT_CPU_GPU
    Float Lambda(Vector3f w) const {
#ifndef PBRT_CONSERVATIVE_FP
        Float cos2Theta = Sqr(w.z);
        if (cos2Theta == 0)
            return 0;
        Float a2t2 = (Sqr(w.x * alpha_x) + Sqr(w.y * alpha_y)) / cos2Theta;
        if (IsInf(a2t2))
            return 0;
        return (std::sqrt(1 + a2t2) - 1) * Float(0.5);
#else
        Float tan2Theta = Tan2Theta(w);
        if (IsInf(tan2Theta))
            return 0;
        Float alpha2 = Sqr(CosPhi(w) * alpha_x) + Sqr(SinPhi(w) * alpha_y);
        return (std::sqrt(1 + alpha2 * tan2Theta) - 1) / 2;
#endif
    }

    PBRT_CPU_GPU
    Float G(Vector3f wo, Vector3f wi) const { return 1 / (1 + Lambda(wo) + Lambda(wi)); }

    PBRT_CPU_GPU
    Float D(Vector3f w, Vector3f wm) const {
        return G1(w) / AbsCosTheta(w) * D(wm) * AbsDot(w, wm);
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f w, Vector3f wm) const { return D(w, wm); }

    PBRT_CPU_GPU
    Vector3f Sample_wm(Vector3f w, Point2f u) const {
        // Transform _w_ to hemispherical configuration
        Vector3f wh = Normalize(Vector3f(alpha_x * w.x, alpha_y * w.y, w.z));
        if (wh.z < 0)
            wh = -wh;

#ifndef PBRT_CONSERVATIVE_FP
        // Dupuy & Benyoub (HPG 2023): Sampling Visible GGX Normals with Spherical Caps
        Float phi = 2 * Pi * u[1];
        Float z = FMA(1 - u[0], 1 + wh.z, -wh.z);
        Float sinTheta = std::sqrt(Clamp(1 - Sqr(z), Float(0), Float(1)));
        Vector3f c(sinTheta * std::cos(phi), sinTheta * std::sin(phi), z);
        Vector3f nh = c + wh;
        return Normalize(
            Vector3f(alpha_x * nh.x, alpha_y * nh.y, std::max<Float>(1e-6f, nh.z)));
#else
        // Find orthonormal basis for visible normal sampling
        Vector3f T1 = (wh.z < 0.99999f) ? Normalize(Cross(Vector3f(0, 0, 1), wh))
                                        : Vector3f(1, 0, 0);
        Vector3f T2 = Cross(wh, T1);

        // Generate uniformly distributed points on the unit disk
        Point2f p = SampleUniformDiskPolar(u);

        // Warp hemispherical projection for visible normal sampling
        Float h = std::sqrt(1 - Sqr(p.x));
        p.y = Lerp((1 + wh.z) / 2, h, p.y);

        // Reproject to hemisphere and transform normal to ellipsoid configuration
        Float pz = std::sqrt(std::max<Float>(0, 1 - LengthSquared(Vector2f(p))));
        Vector3f nh = p.x * T1 + p.y * T2 + pz * wh;
        CHECK_RARE(1e-5f, nh.z == 0);
        return Normalize(
            Vector3f(alpha_x * nh.x, alpha_y * nh.y, std::max<Float>(1e-6f, nh.z)));
#endif
    }

    std::string ToString() const;

    // Note that this should probably instead be "return Sqr(roughness)" to
    // be more perceptually uniform, though this wasn't noticed until some
    // time after pbrt-v4 shipped: https://github.com/mmp/pbrt-v4/issues/479.
    // therefore, we will leave it as is so that the rendered results with
    // existing pbrt-v4 scenes doesn't change unexpectedly.
    PBRT_CPU_GPU
    static Float RoughnessToAlpha(Float roughness) { return std::sqrt(roughness); }

    PBRT_CPU_GPU
    void Regularize() {
        if (alpha_x < 0.3f)
            alpha_x = Clamp(2 * alpha_x, 0.1f, 0.3f);
        if (alpha_y < 0.3f)
            alpha_y = Clamp(2 * alpha_y, 0.1f, 0.3f);
    }

  private:
    // TrowbridgeReitzDistribution Private Members
    Float alpha_x, alpha_y;
};

}  // namespace pbrt

#endif  // PBRT_UTIL_SCATTERING_H
