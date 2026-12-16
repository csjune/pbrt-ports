// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/scattering.h and scattering.cpp
//
// Refract()'s optional Float *etap output is an overload with `out`.

using System.Runtime.Intrinsics;

namespace Pbrt;

public static partial class Util
{
    // Scattering Inline Functions
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Vector3f Reflect(Vector3f wo, Vector3f n) => -wo + 2 * Dot(wo, n) * n;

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
        Float sin2Theta_i = Max<Float>(0, 1 - Sqr(cosTheta_i));
        Float sin2Theta_t = sin2Theta_i / Sqr(eta);
        // Handle total internal reflection case
        if (sin2Theta_t >= 1)
        {
            etap = 0;
            wt = default;
            return false;
        }

        Float cosTheta_t = FMath.Sqrt(1 - sin2Theta_t);

        wt = -wi / eta + (cosTheta_i / eta - cosTheta_t) * new Vector3f(n);
        // Provide relative IOR along ray to caller
        etap = eta;

        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Float HenyeyGreenstein(Float cosTheta, Float g)
    {
        // The Henyey-Greenstein phase function isn't suitable for |g| \approx
        // 1 so we clamp it before it becomes numerically instable. (It's an
        // analogous situation to BSDFs: if the BSDF is perfectly specular, one
        // should use one based on a Dirac delta distribution rather than a
        // very smooth microfacet distribution...)
        g = Clamp(g, -(Float).99, (Float).99);
        // Cancellation-free 1 + g^2 + 2*g*cosTheta = (1 - |g|)^2 + 2*|g|*(1 + sign(g)*cosTheta)
        Float ag = FMath.Abs(g);
        Float om = 1 - ag;
        Float sct = g < 0 ? -cosTheta : cosTheta;
        Float denom = FMA(2 * ag, 1 + Clamp(sct, (Float)(-1), (Float)1), om * om);
        return Inv4Pi * ((1 - g) * (1 + g)) / (denom * FMath.Sqrt(denom));
    }

    // Fast Henyey-Greenstein importance sampling: zero-sqrt exact PDF, native
    // SinCos, and inlined Frame.FromZ coordinate construction.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Vector3f SampleHenyeyGreensteinFast(Vector3f wo, Float g, Point2f u, out Float pdf)
    {
        g = Clamp(g, -(Float).99, (Float).99);

        Float cosTheta;
        if (FMath.Abs(g) < 1e-3f)
        {
            cosTheta = 1 - 2 * u.x;
            pdf = g == 0 ? Inv4Pi : HenyeyGreenstein(cosTheta, g);
        }
        else
        {
            Float g2 = g * g;
            Float oneMinusG2 = (1 - g) * (1 + g);
            Float sqt = oneMinusG2 / FMA(g, 1 - 2 * u.x, 1);
            Float sqt2 = sqt * sqt;
            cosTheta = Clamp(-(1 + g2 - sqt2) / (2 * g), (Float)(-1), (Float)1);
            // Exact zero-sqrt HG PDF: 1 + g^2 + 2*g*cosTheta == sqt^2 => pdf = Inv4Pi * (1 - g^2) / sqt^3
            pdf = Inv4Pi * oneMinusG2 / (sqt2 * sqt);
        }

        Float sinTheta = FMath.Sqrt(Max<Float>(0, 1 - cosTheta * cosTheta));
        Float phi = 2 * Pi * u.y;
#if PBRT_FLOAT_AS_DOUBLE
        (double sinPhi, double cosPhi) = Math.SinCos(phi);
#else
        (float sinPhi, float cosPhi) = MathF.SinCos(phi);
#endif
        Float lx = sinTheta * cosPhi;
        Float ly = sinTheta * sinPhi;

        // Inline Frame.FromZ(wo).FromLocal(lx, ly, cosTheta)
        Float sign = FMath.CopySign(1, wo.z);
        Float a = -1 / (sign + wo.z);
        Float b = wo.x * wo.y * a;
        return new Vector3f(
            lx * (1 + sign * Sqr(wo.x) * a) + ly * b + cosTheta * wo.x,
            lx * (sign * b) + ly * (sign + Sqr(wo.y) * a) + cosTheta * wo.y,
            lx * (-sign * wo.x) + ly * (-wo.y) + cosTheta * wo.z);
    }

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
        Float sin2Theta_i = 1 - Sqr(cosTheta_i);
        Float sin2Theta_t = sin2Theta_i / Sqr(eta);
        if (sin2Theta_t >= 1)
            return 1f;
        Float cosTheta_t = SafeSqrt(1 - sin2Theta_t);

        Float r_parl = (eta * cosTheta_i - cosTheta_t) / (eta * cosTheta_i + cosTheta_t);
        Float r_perp = (cosTheta_i - eta * cosTheta_t) / (cosTheta_i + eta * cosTheta_t);
        return (Sqr(r_parl) + Sqr(r_perp)) / 2;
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
        cosTheta_i = Clamp(cosTheta_i, (Float)0, (Float)1);
        Float cos2 = cosTheta_i * cosTheta_i;
        Float sin2 = 1 - cos2;
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> vCos2 = Vector256.Create(cos2);
        Vector256<double> vSin2 = Vector256.Create(sin2);
        Vector256<double> vTwoCos = Vector256.Create(2.0 * cosTheta_i);
        Vector256<double> half = Vector256.Create(0.5);
        Vector256<double> zero = Vector256<double>.Zero;

        Vector256<double> eta2 = eta.v * eta.v;
        Vector256<double> k2 = k.v * k.v;
        Vector256<double> eta2k2 = eta2 * k2;
        Vector256<double> t0 = eta2 - k2 - vSin2;
        Vector256<double> a2plusb2 = Vector256.Sqrt(SimdFma(t0, t0, eta2k2 * 4.0));
        // Cancellation-free a^2 for both t0 >= 0 and t0 < 0
        Vector256<double> a2Pos = half * (a2plusb2 + t0);
        Vector256<double> a2Neg = (eta2k2 * 2.0) / (a2plusb2 - t0);
        Vector256<double> a2 = Vector256.ConditionalSelect(Vector256.GreaterThanOrEqual(t0, zero), a2Pos, a2Neg);
        Vector256<double> a = Vector256.Sqrt(SimdMax(zero, a2));

        Vector256<double> t1 = a2plusb2 + vCos2;
        Vector256<double> t2 = vTwoCos * a;
        Vector256<double> rs = (t1 - t2) / (t1 + t2);

        Vector256<double> t3 = SimdFma(vCos2, a2plusb2, vSin2 * vSin2);
        Vector256<double> t4 = t2 * vSin2;
        Vector256<double> rp = rs * ((t3 - t4) / (t3 + t4));
        return new SampledSpectrum(half * (rp + rs));
#else
        Vector128<float> vCos2 = Vector128.Create(cos2);
        Vector128<float> vSin2 = Vector128.Create(sin2);
        Vector128<float> vTwoCos = Vector128.Create(2f * cosTheta_i);
        Vector128<float> half = Vector128.Create(0.5f);
        Vector128<float> zero = Vector128<float>.Zero;

        Vector128<float> eta2 = eta.v * eta.v;
        Vector128<float> k2 = k.v * k.v;
        Vector128<float> eta2k2 = eta2 * k2;
        Vector128<float> t0 = eta2 - k2 - vSin2;
        Vector128<float> a2plusb2 = Vector128.Sqrt(SimdFma(t0, t0, eta2k2 * 4f));
        // Cancellation-free a^2 for both t0 >= 0 and t0 < 0
        Vector128<float> a2Pos = half * (a2plusb2 + t0);
        Vector128<float> a2Neg = (eta2k2 * 2f) / (a2plusb2 - t0);
        Vector128<float> a2 = Vector128.ConditionalSelect(Vector128.GreaterThanOrEqual(t0, zero), a2Pos, a2Neg);
        Vector128<float> a = Vector128.Sqrt(SimdMax(zero, a2));

        Vector128<float> t1 = a2plusb2 + vCos2;
        Vector128<float> t2 = vTwoCos * a;
        Vector128<float> rs = (t1 - t2) / (t1 + t2);

        Vector128<float> t3 = SimdFma(vCos2, a2plusb2, vSin2 * vSin2);
        Vector128<float> t4 = t2 * vSin2;
        Vector128<float> rp = rs * ((t3 - t4) / (t3 + t4));
        return new SampledSpectrum(half * (rp + rs));
#endif
    }

    // BSSRDF Utility Functions
    public static Float FresnelMoment1(Float eta)
    {
        Float eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
        if (eta < 1)
            return (Float)(0.45966f - 1.73965f * eta + 3.37668f * eta2 - 3.904945 * eta3 +
                           2.49277f * eta4 - 0.68441f * eta5);
        else
            return -4.61686f + 11.1136f * eta - 10.4646f * eta2 + 5.11455f * eta3 -
                   1.27198f * eta4 + 0.12746f * eta5;
    }

    public static Float FresnelMoment2(Float eta)
    {
        Float eta2 = eta * eta, eta3 = eta2 * eta, eta4 = eta3 * eta, eta5 = eta4 * eta;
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
        Float cos2Theta = Sqr(wm.z);
        Float cos4Theta = Sqr(cos2Theta);
        if (cos4Theta < 1e-16f)
            return 0;
        if (alpha_x == alpha_y)
        {
            Float a2 = alpha_x * alpha_x;
            Float term = FMA(a2, cos2Theta, wm.x * wm.x + wm.y * wm.y);
            Float denom = Pi * Sqr(term);
            return denom > 0 ? a2 / denom : 0;
        }
        Float e = cos2Theta + Sqr(wm.x / alpha_x) + Sqr(wm.y / alpha_y);
        return 1 / (Pi * alpha_x * alpha_y * Sqr(e));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal readonly bool HasNonZeroD(Vector3f wm) => Sqr(Sqr(wm.z)) >= 1e-16f;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool EffectivelySmooth() => Max(alpha_x, alpha_y) < 1e-3f;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float G1(Vector3f w) => 1 / (1 + Lambda(w));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float Lambda(Vector3f w)
    {
        Float cos2Theta = Sqr(w.z);
        if (cos2Theta == 0)
            return 0;
        Float num = alpha_x == alpha_y
            ? Sqr(alpha_x) * (Sqr(w.x) + Sqr(w.y))
            : Sqr(w.x * alpha_x) + Sqr(w.y * alpha_y);
        Float absWz = FMath.Abs(w.z);
        return (FMath.Sqrt(cos2Theta + num) - absWz) / (2 * absWz);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal readonly Float LambdaWithInvAbsZ(Vector3f w, Float invAbsWz)
    {
        Float cos2Theta = Sqr(w.z);
        if (cos2Theta == 0)
            return 0;
        Float num = alpha_x == alpha_y
            ? Sqr(alpha_x) * (Sqr(w.x) + Sqr(w.y))
            : Sqr(w.x * alpha_x) + Sqr(w.y * alpha_y);
        Float absWz = FMath.Abs(w.z);
        return (FMath.Sqrt(cos2Theta + num) - absWz) * ((Float)0.5 * invAbsWz);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float G(Vector3f wo, Vector3f wi) => 1 / (1 + Lambda(wo) + Lambda(wi));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float D(Vector3f w, Vector3f wm) => G1(w) / AbsCosTheta(w) * D(wm) * AbsDot(w, wm);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f w, Vector3f wm) => D(w, wm);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Vector3f Sample_wm(Vector3f w, Point2f u)
    {
        // Transform _w_ to hemispherical configuration
        Vector3f wh = Normalize(new Vector3f(alpha_x * w.x, alpha_y * w.y, w.z));
        if (wh.z < 0)
            wh = -wh;

        // Dupuy & Benyoub (HPG 2023): Sampling Visible GGX Normals with Spherical Caps
        Float phi = 2 * Pi * u.y;
#if PBRT_FLOAT_AS_DOUBLE
        (double sinPhi, double cosPhi) = Math.SinCos(phi);
#else
        (float sinPhi, float cosPhi) = MathF.SinCos(phi);
#endif
        Float z = FMA(1 - u.x, 1 + wh.z, -wh.z);
        Float sinTheta = FMath.Sqrt(Clamp(1 - Sqr(z), (Float)0, (Float)1));
        Vector3f nh = new(sinTheta * cosPhi + wh.x, sinTheta * sinPhi + wh.y, z + wh.z);
        return Normalize(new Vector3f(alpha_x * nh.x, alpha_y * nh.y, Max<Float>(1e-6f, nh.z)));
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
