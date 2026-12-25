// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/scattering.h and scattering.cpp
//
// Refract()'s optional Float *etap output is an overload with `out`.

namespace Pbrt;

public static partial class Util
{
    // Scattering Inline Functions
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Vector3f Reflect(Vector3f wo, Vector3f n)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        Float d = FMA(wo.z, n.z, FMA(wo.x, n.x, wo.y * n.y));
        Float d2 = d + d;
        return new Vector3f(FMA(d2, n.x, -wo.x), FMA(d2, n.y, -wo.y), FMA(d2, n.z, -wo.z));
#else
        return -wo + 2 * Dot(wo, n) * n;
#endif
    }

    public static bool Refract(Vector3f wi, Normal3f n, Float eta, out Vector3f wt) =>
        Refract(wi, n, eta, out _, out wt);

    public static bool Refract(Vector3f wi, Normal3f n, Float eta, out Float etap, out Vector3f wt)
    {
        Float cosTheta_i = Dot(n, wi);
        // Potentially flip interface orientation for Snell's law
        if (cosTheta_i < 0)
        {
            eta = 1 / eta;
            cosTheta_i = -cosTheta_i;
            n = -n;
        }

        // Compute $\cos\,\theta_\roman{t}$ using Snell's law
        Float sin2Theta_i = Max<Float>(0, FMA(-cosTheta_i, cosTheta_i, 1));
        Float sin2Theta_t = sin2Theta_i / Sqr(eta);
        // Handle total internal reflection case
        if (sin2Theta_t >= 1)
        {
            etap = 0;
            wt = default;
            return false;
        }

        Float cosTheta_t = FMath.Sqrt(1 - sin2Theta_t);

        Float k = cosTheta_i / eta - cosTheta_t;
        wt = new Vector3f(FMA(k, n.x, -wi.x / eta), FMA(k, n.y, -wi.y / eta), FMA(k, n.z, -wi.z / eta));
        // Provide relative IOR along ray to caller
        etap = eta;

        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float HGOneMinusSquare(Float g)
    {
        // At the clamped endpoints the CPU reference folds the rounded square.
        const Float bound = (Float).99;
        return FMath.Abs(g) == bound ? 1 - bound * bound : FMA(-g, g, 1);
    }

    public static Float HenyeyGreenstein(Float cosTheta, Float g)
    {
        g = Clamp(g, -(Float).99, (Float).99);
        Float denom = FMA(2 * g, cosTheta, FMA(g, g, 1));
        return Inv4Pi * HGOneMinusSquare(g) / (denom * SafeSqrt(denom));
    }

    // The renderer and public sampler must agree on the actual sample density.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Vector3f SampleHenyeyGreensteinFast(Vector3f wo, Float g, Point2f u, out Float pdf) =>
        SampleHenyeyGreenstein(wo, g, u, out pdf);

    // Fresnel Inline Functions
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Float FrDielectric(Float cosTheta_i, Float eta)
    {
        cosTheta_i = Clamp(cosTheta_i, -1, 1);
        // Potentially flip interface orientation for Fresnel equations
        if (cosTheta_i < 0)
        {
            eta = 1 / eta;
            cosTheta_i = -cosTheta_i;
        }

        // Compute $\cos\,\theta_\roman{t}$ for Fresnel equations using Snell's law
        Float sin2Theta_i = FMA(-cosTheta_i, cosTheta_i, 1);
        Float sin2Theta_t = sin2Theta_i / Sqr(eta);
        if (sin2Theta_t >= 1)
            return 1f;
        Float cosTheta_t = SafeSqrt(1 - sin2Theta_t);

        // CPU reference reuses the rounded incident product but contracts the
        // transmitted one. A one-bit change in T affects the discrete BSDF PDF.
        Float etaCosI = eta * cosTheta_i;
        Float r_parl = (etaCosI - cosTheta_t) / (etaCosI + cosTheta_t);
        Float r_perp = FMA(-eta, cosTheta_t, cosTheta_i) / FMA(eta, cosTheta_t, cosTheta_i);
        return FMA(r_parl, r_parl, Sqr(r_perp)) / 2;
    }

    public static Float FrComplex(Float cosTheta_i, Complex eta)
    {
        cosTheta_i = Clamp(cosTheta_i, 0, 1);
        // Compute complex $\cos\,\theta_\roman{t}$ for Fresnel equations using Snell's law
        Float sin2Theta_i = 1 - Sqr(cosTheta_i);
        Complex sin2Theta_t = sin2Theta_i / Complex.Sqr(eta);
        Complex cosTheta_t = Complex.Sqrt(1 - sin2Theta_t);

        Complex r_parl = (eta * cosTheta_i - cosTheta_t) / (eta * cosTheta_i + cosTheta_t);
        Complex r_perp = (cosTheta_i - eta * cosTheta_t) / (cosTheta_i + eta * cosTheta_t);
        return (Complex.Norm(r_parl) + Complex.Norm(r_perp)) / 2;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum FrComplex(Float cosTheta_i, SampledSpectrum eta, SampledSpectrum k)
    {
        SampledSpectrum result = default;
        for (int i = 0; i < NSpectrumSamples; ++i)
            result[i] = FrComplex(cosTheta_i, new Complex(eta[i], k[i]));
        return result;
    }

    // BSSRDF Utility Functions
    public static Float FresnelMoment1(Float eta)
    {
        Float eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
#if PBRT_FLOAT_AS_DOUBLE
        if (eta < 1)
            return 0.45966 - 1.73965 * eta + 3.37668 * eta2 - 3.904945 * eta3 +
                   2.49277 * eta4 - 0.68441 * eta5;
        else
            return -4.61686 + 11.1136 * eta - 10.4646 * eta2 + 5.11455 * eta3 -
                   1.27198 * eta4 + 0.12746 * eta5;
#else
        if (eta < 1)
            return (Float)(0.45966f - 1.73965f * eta + 3.37668f * eta2 - 3.904945 * eta3 +
                           2.49277f * eta4 - 0.68441f * eta5);
        else
            return -4.61686f + 11.1136f * eta - 10.4646f * eta2 + 5.11455f * eta3 -
                   1.27198f * eta4 + 0.12746f * eta5;
#endif
    }

    public static Float FresnelMoment2(Float eta)
    {
        Float eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
#if PBRT_FLOAT_AS_DOUBLE
        if (eta < 1)
        {
            return 0.27614 - 0.87350 * eta + 1.12077 * eta2 - 0.65095 * eta3 +
                   0.07883 * eta4 + 0.04860 * eta5;
        }
        else
        {
            Float r_eta = 1 / eta, r_eta2 = r_eta * r_eta, r_eta3 = r_eta2 * r_eta;
            return -547.033 + 45.3087 * r_eta3 - 218.725 * r_eta2 + 458.843 * r_eta +
                   404.557 * eta - 189.519 * eta2 + 54.9327 * eta3 - 9.00603 * eta4 +
                   0.63942 * eta5;
        }
#else
        if (eta < 1)
        {
            return 0.27614f - 0.87350f * eta + 1.12077f * eta2 - 0.65095f * eta3 +
                   0.07883f * eta4 + 0.04860f * eta5;
        }
        else
        {
            Float r_eta = 1 / eta, r_eta2 = r_eta * r_eta, r_eta3 = r_eta2 * r_eta;
            return -547.033f + 45.3087f * r_eta3 - 218.725f * r_eta2 + 458.843f * r_eta +
                   404.557f * eta - 189.519f * eta2 + 54.9327f * eta3 - 9.00603f * eta4 +
                   0.63942f * eta5;
        }
#endif
    }
}

// TrowbridgeReitzDistribution Definition
//
// NOTE: like pbrt's default constructor, default(TrowbridgeReitzDistribution)
// has zero roughness.
public struct TrowbridgeReitzDistribution
{
    // TrowbridgeReitzDistribution Private Members
    private Float alpha_x, alpha_y;

    // TrowbridgeReitzDistribution Public Methods
    public TrowbridgeReitzDistribution(Float ax, Float ay)
    {
        alpha_x = ax;
        alpha_y = ay;
        if (!EffectivelySmooth())
        {
            // If one direction has some roughness, then the other can't
            // have zero (or very low) roughness; the computation of |e| in
            // D() blows up in that case.
            alpha_x = Max<Float>(alpha_x, 1e-4f);
            alpha_y = Max<Float>(alpha_y, 1e-4f);
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float D(Vector3f wm)
    {
        Float tan2Theta = Tan2Theta(wm);
        if (IsInf(tan2Theta))
            return 0;
        Float cos4Theta = Sqr(Cos2Theta(wm));
        if (cos4Theta < 1e-16f)
            return 0;
        Float cx = CosPhi(wm) / alpha_x, sy = SinPhi(wm) / alpha_y;
        Float onePlusE = FMA(tan2Theta, FMA(sy, sy, cx * cx), 1);
        return 1 / (Pi * alpha_x * alpha_y * cos4Theta * Sqr(onePlusE));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool EffectivelySmooth() => Max(alpha_x, alpha_y) < 1e-3f;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float G1(Vector3f w) => 1 / (1 + Lambda(w));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float Lambda(Vector3f w)
    {
        Float tan2Theta = Tan2Theta(w);
        if (IsInf(tan2Theta))
            return 0;
        Float cx = CosPhi(w) * alpha_x, sy = SinPhi(w) * alpha_y;
        Float alpha2 = FMA(sy, sy, cx * cx);
        return (FMath.Sqrt(FMA(alpha2, tan2Theta, 1)) - 1) / 2;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float G(Vector3f wo, Vector3f wi) => 1 / (1 + Lambda(wo) + Lambda(wi));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float D(Vector3f w, Vector3f wm) =>
        G1(w) / AbsCosTheta(w) * D(wm) * FMath.Abs(FMA(w.z, wm.z, FMA(w.x, wm.x, w.y * wm.y)));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f w, Vector3f wm) => D(w, wm);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector3f NormalizeYFirst(Float x, Float y, Float z)
    {
        Float len = FMath.Sqrt(FMA(z, z, FMA(x, x, y * y)));
        return new Vector3f(x / len, y / len, z / len);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Vector3f Sample_wm(Vector3f w, Point2f u)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        // Transform _w_ to hemispherical configuration
        Vector3f wh = NormalizeYFirst(alpha_x * w.x, alpha_y * w.y, w.z);
        if (wh.z < 0)
            wh = -wh;

        // Project a uniform disk onto the visible hemisphere in the stretched frame.
        Vector3f t1;
        if (wh.z < .99999f)
        {
            Vector3f c = Cross(new Vector3f(0, 0, 1), wh);
            t1 = NormalizeYFirst(c.x, c.y, c.z);
        }
        else
        {
            t1 = new Vector3f(1, 0, 0);
        }
        Vector3f t2 = Cross(wh, t1);
        Point2f p = SampleUniformDiskPolar(u);
        Float px2 = p.x * p.x;
        Float h = FMath.Sqrt(Max<Float>(0, 1 - px2));
        Float t = (1 + wh.z) * 0.5f;
        Float py = FMA(1 - t, h, t * p.y);
        Float p2 = FMA(py, py, px2);
        Float pz2 = 1 - p2;
        Float pz = pz2 > 0 ? FMath.Sqrt(pz2) : 0;
        Vector3f nh = new(
            FMA(pz, wh.x, FMA(py, t2.x, p.x * t1.x)),
            FMA(pz, wh.y, FMA(py, t2.y, p.x * t1.y)),
            FMA(pz, wh.z, FMA(py, t2.z, p.x * t1.z)));
        Float rx = alpha_x * nh.x;
        Float ry = alpha_y * nh.y;
        Float rz = Max<Float>(1e-6f, nh.z);
        Float len = FMath.Sqrt(FMA(rx, rx, ry * ry) + rz * rz);
        return new Vector3f(rx / len, ry / len, rz / len);
#else
        // Transform _w_ to hemispherical configuration
        Vector3f wh = Normalize(new Vector3f(alpha_x * w.x, alpha_y * w.y, w.z));
        if (wh.z < 0)
            wh = -wh;

        // Project a uniform disk onto the visible hemisphere in the stretched frame.
        Vector3f t1 = wh.z < .99999f ? Normalize(Cross(new Vector3f(0, 0, 1), wh)) : new Vector3f(1, 0, 0);
        Vector3f t2 = Cross(wh, t1);
        Point2f p = SampleUniformDiskPolar(u);
        Float h = FMath.Sqrt(1 - Sqr(p.x));
        p.y = Lerp((1 + wh.z) / 2, h, p.y);
        Float pz = FMath.Sqrt(Max<Float>(0, 1 - LengthSquared(new Vector2f(p))));
        Vector3f nh = p.x * t1 + p.y * t2 + pz * wh;
        return Normalize(new Vector3f(alpha_x * nh.x, alpha_y * nh.y, Max<Float>(1e-6f, nh.z)));
#endif
    }

    public override readonly string ToString() =>
        FormattableString.Invariant($"[ TrowbridgeReitzDistribution alpha_x: {alpha_x} alpha_y: {alpha_y} ]");

    // Note that this should probably instead be "return Sqr(roughness)" to
    // be more perceptually uniform, though this wasn't noticed until some
    // time after pbrt-v4 shipped: https://github.com/mmp/pbrt-v4/issues/479.
    // therefore, we will leave it as is so that the rendered results with
    // existing pbrt-v4 scenes doesn't change unexpectedly.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Float RoughnessToAlpha(Float roughness) => FMath.Sqrt(roughness);

    public void Regularize()
    {
        if (alpha_x < 0.3f)
            alpha_x = Clamp(2 * alpha_x, 0.1f, 0.3f);
        if (alpha_y < 0.3f)
            alpha_y = Clamp(2 * alpha_y, 0.1f, 0.3f);
    }
}
