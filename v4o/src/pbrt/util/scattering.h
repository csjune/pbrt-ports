// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_SCATTERING_H
#define PBRT_UTIL_SCATTERING_H

#include <pbrt/pbrt.h>

#include <pbrt/util/math.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/taggedptr.h>
#include <pbrt/util/vecmath.h>

namespace pbrt {

// Scattering Inline Functions
PBRT_CPU_GPU inline Vector3f Reflect(Vector3f wo, Vector3f n) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(__CUDA_ARCH__)
    // Match the CPU reference's y*y-first dot product and FMA reflection.
    Float d = FMA(wo.z, n.z, FMA(wo.x, n.x, wo.y * n.y));
    Float d2 = d + d;
    return Vector3f(FMA(d2, n.x, -wo.x), FMA(d2, n.y, -wo.y), FMA(d2, n.z, -wo.z));
#else
    return -wo + 2 * Dot(wo, n) * n;
#endif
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
    Float sin2Theta_i = std::max<Float>(0, FMA(-cosTheta_i, cosTheta_i, (Float)1));
    Float sin2Theta_t = sin2Theta_i / Sqr(eta);
    // Handle total internal reflection case
    if (sin2Theta_t >= 1)
        return false;

    Float cosTheta_t = std::sqrt(1 - sin2Theta_t);

#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE)
    Float k = cosTheta_i / eta - cosTheta_t;
    *wt = Vector3f(FMA(k, n.x, -wi.x / eta), FMA(k, n.y, -wi.y / eta),
                   FMA(k, n.z, -wi.z / eta));
#else
    *wt = -wi / eta + (cosTheta_i / eta - cosTheta_t) * Vector3f(n);
#endif
    // Provide relative IOR along ray to caller
    if (etap)
        *etap = eta;

    return true;
}

// Fresnel Inline Functions
PBRT_CPU_GPU inline Float FrDielectric(Float cosTheta_i, Float eta) {
#if defined(__clang__) && !defined(PBRT_IS_GPU_CODE)
#pragma clang fp contract(off)
#endif
    cosTheta_i = Clamp(cosTheta_i, -1, 1);
    // Potentially flip interface orientation for Fresnel equations
    if (cosTheta_i < 0) {
        eta = 1 / eta;
        cosTheta_i = -cosTheta_i;
    }

    // Compute $\cos\,\theta_\roman{t}$ for Fresnel equations using Snell's law
    Float sin2Theta_i = FMA(-cosTheta_i, cosTheta_i, (Float)1);
    Float sin2Theta_t = sin2Theta_i / Sqr(eta);
    if (sin2Theta_t >= 1)
        return 1.f;
    Float cosTheta_t = SafeSqrt(1 - sin2Theta_t);

    // CPU reference reuses the rounded incident product but contracts the
    // transmitted one. A one-bit change in T affects the discrete BSDF PDF.
    Float etaCosI = eta * cosTheta_i;
    Float r_parl = (etaCosI - cosTheta_t) / (etaCosI + cosTheta_t);
    Float r_perp = FMA(-eta, cosTheta_t, cosTheta_i) / FMA(eta, cosTheta_t, cosTheta_i);
    return FMA(r_parl, r_parl, Sqr(r_perp)) / 2;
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
    SampledSpectrum result;
    for (int i = 0; i < NSpectrumSamples; ++i)
        result[i] = FrComplex(cosTheta_i, pstd::complex<Float>(eta[i], k[i]));
    return result;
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
        Float tan2Theta = Tan2Theta(wm);
        if (IsInf(tan2Theta))
            return 0;
        Float cos4Theta = Sqr(Cos2Theta(wm));
        if (cos4Theta < 1e-16f)
            return 0;
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE)
        Float cx = CosPhi(wm) / alpha_x, sy = SinPhi(wm) / alpha_y;
        Float onePlusE = FMA(tan2Theta, FMA(sy, sy, cx * cx), 1.f);
        return 1 / (Pi * alpha_x * alpha_y * cos4Theta * Sqr(onePlusE));
#else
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
        Float tan2Theta = Tan2Theta(w);
        if (IsInf(tan2Theta))
            return 0;
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE)
        Float cx = CosPhi(w) * alpha_x, sy = SinPhi(w) * alpha_y;
        Float alpha2 = FMA(sy, sy, cx * cx);
        return (std::sqrt(FMA(alpha2, tan2Theta, 1.f)) - 1) / 2;
#else
        Float alpha2 = Sqr(CosPhi(w) * alpha_x) + Sqr(SinPhi(w) * alpha_y);
        return (std::sqrt(1 + alpha2 * tan2Theta) - 1) / 2;
#endif
    }

    PBRT_CPU_GPU
    Float G(Vector3f wo, Vector3f wi) const { return 1 / (1 + Lambda(wo) + Lambda(wi)); }

    PBRT_CPU_GPU
    Float D(Vector3f w, Vector3f wm) const {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE)
        Float absDot = std::abs(FMA(w.z, wm.z, FMA(w.x, wm.x, w.y * wm.y)));
        return G1(w) / AbsCosTheta(w) * D(wm) * absDot;
#else
        return G1(w) / AbsCosTheta(w) * D(wm) * AbsDot(w, wm);
#endif
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f w, Vector3f wm) const { return D(w, wm); }

    PBRT_CPU_GPU
    Vector3f Sample_wm(Vector3f w, Point2f u) const {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(__CUDA_ARCH__)
        auto normYFirst = [](Float x, Float y, Float z) -> Vector3f {
            Float len = std::sqrt(FMA(z, z, FMA(x, x, y * y)));
            return Vector3f(x / len, y / len, z / len);
        };
        // Transform _w_ to hemispherical configuration
        Vector3f wh = normYFirst(alpha_x * w.x, alpha_y * w.y, w.z);
        if (wh.z < 0)
            wh = -wh;

        // Find orthonormal basis for visible normal sampling
        Vector3f T1;
        if (wh.z < 0.99999f) {
            Vector3f c = Cross(Vector3f(0, 0, 1), wh);
            T1 = normYFirst(c.x, c.y, c.z);
        } else {
            T1 = Vector3f(1, 0, 0);
        }
        Vector3f T2 = Cross(wh, T1);

        // Generate uniformly distributed points on the unit disk
        Point2f p = SampleUniformDiskPolar(u);

        // Warp hemispherical projection for visible normal sampling.
        // Keep the reference's rounded squares separate under -ffp-contract=fast.
        volatile Float px2v = p.x * p.x;
        Float px2 = px2v;
        Float h = std::sqrt(std::max<Float>(0, 1 - px2));
        Float t = (1 + wh.z) * 0.5f;
        Float py = FMA(1 - t, h, t * p.y);

        // Reproject to hemisphere and transform normal to ellipsoid configuration
        volatile Float p2v = FMA(py, py, px2);
        Float pz2 = 1 - Float(p2v);
        Float pz = (pz2 > 0) ? std::sqrt(pz2) : 0;
        Vector3f nh(FMA(pz, wh.x, FMA(py, T2.x, p.x * T1.x)),
                    FMA(pz, wh.y, FMA(py, T2.y, p.x * T1.y)),
                    FMA(pz, wh.z, FMA(py, T2.z, p.x * T1.z)));
        CHECK_RARE(1e-5f, nh.z == 0);
        Float rx = alpha_x * nh.x;
        Float ry = alpha_y * nh.y;
        Float rz = std::max<Float>(1e-6f, nh.z);
        Float xy2 = FMA(rx, rx, ry * ry);
        volatile Float rz2v = rz * rz;
        Float len = std::sqrt(xy2 + Float(rz2v));
        return Vector3f(rx / len, ry / len, rz / len);
#else
        // Transform _w_ to hemispherical configuration
        Vector3f wh = Normalize(Vector3f(alpha_x * w.x, alpha_y * w.y, w.z));
        if (wh.z < 0)
            wh = -wh;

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
