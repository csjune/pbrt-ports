// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/bxdfs.h and bxdfs.cpp
//
// The BxDFs are classes deriving from BxDF. pbrt's LayeredBxDF template is
// a generic class over the top and bottom BxDF types, and its
// TopOrBottomBxDF helper is a plain BxDF reference. pbrt's LayeredBxDF
// draws several random numbers within single expressions such as
// `Sample_f(wo, r(), Point2f(r(), r()))`, whose order of evaluation C++
// leaves unspecified; the code here draws them into locals in the order the
// reference GCC build evaluates them (right to left for function and
// constructor arguments, left to right within braces).

using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

internal static class BxdfMath
{
    // Delegates to Util.FrComplex (2-sqrt, 3-div cancellation-free 4-wide SIMD Fresnel).
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum FrComplexFast(Float cosTheta_i, in SampledSpectrum eta, in SampledSpectrum k) =>
        FrComplex(cosTheta_i, eta, k);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static (Float Sin, Float Cos) SinCos(Float x)
    {
#if PBRT_FLOAT_AS_DOUBLE
        return Math.SinCos(x);
#else
        return MathF.SinCos(x);
#endif
    }
}

// Value-type BxDF core interface so LayeredBxDF<TTop, TBottom> embeds its layers
// inline (1 heap allocation instead of 3) and devirtualizes inner random-walk calls.
public interface IBxDFCore
{
    BxDFFlags Flags();
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode);
    SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All);
    BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All);
    bool TrySampleDirection(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                            BxDFReflTransFlags sampleFlags, out Vector3f wi, out bool isReflection);
    bool TrySampleDirectionPdf(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                               BxDFReflTransFlags sampleFlags, out Vector3f wi, out Float pdf);
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All);
    void Regularize();
}

// DiffuseBxDFCore / DiffuseBxDF Definition
public struct DiffuseBxDFCore : IBxDFCore
{
    internal readonly SampledSpectrum R;

    public DiffuseBxDFCore() { }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public DiffuseBxDFCore(in SampledSpectrum R) => this.R = R;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode)
    {
        if (!SameHemisphere(wo, wi))
            return new SampledSpectrum(0f);
        return R * InvPi;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (!SameHemisphere(wo, wi))
        {
            pdf = 0;
            return default;
        }
        pdf = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? CosineHemispherePDF(AbsCosTheta(wi)) : 0;
        return R * InvPi;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            return null;
        // Sample cosine-weighted hemisphere to compute _wi_ and _pdf_
        Vector3f wi = SampleCosineHemisphere(u);
        if (wo.z < 0)
            wi.z *= -1;
        Float pdf = CosineHemispherePDF(AbsCosTheta(wi));

        return new BSDFSample(R * InvPi, wi, pdf, BxDFFlags.DiffuseReflection);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TrySampleDirection(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                            BxDFReflTransFlags sampleFlags, out Vector3f wi, out bool isReflection)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0 || !R.IsNonZero())
        {
            wi = default;
            isReflection = false;
            return false;
        }
        wi = SampleCosineHemisphere(u);
        if (wo.z < 0)
            wi.z *= -1;
        isReflection = true;
        return CosineHemispherePDF(AbsCosTheta(wi)) > 0;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TrySampleDirectionPdf(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                               BxDFReflTransFlags sampleFlags, out Vector3f wi, out Float pdf)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0 || !R.IsNonZero())
        {
            wi = default;
            pdf = 0;
            return false;
        }
        wi = SampleCosineHemisphere(u);
        if (wo.z < 0)
            wi.z *= -1;
        pdf = CosineHemispherePDF(AbsCosTheta(wi));
        return pdf > 0;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0 || !SameHemisphere(wo, wi))
            return 0;
        return CosineHemispherePDF(AbsCosTheta(wi));
    }

    public readonly void Regularize() { }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BxDFFlags Flags() => R ? BxDFFlags.DiffuseReflection : BxDFFlags.Unset;

    public override readonly string ToString() => $"[ DiffuseBxDF R: {R} ]";
}

public sealed class DiffuseBxDF : BxDF
{
    internal DiffuseBxDFCore core;

    // DiffuseBxDF Public Methods
    public DiffuseBxDF() { }

    public DiffuseBxDF(in SampledSpectrum R) => core = new DiffuseBxDFCore(in R);

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => core.f(wo, wi, mode);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.f_and_pdf(wo, wi, mode, out pdf, sampleFlags);

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.Sample_f(wo, uc, u, mode, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.PDF(wo, wi, mode, sampleFlags);

    public static string Name() => "DiffuseBxDF";

    public override string ToString() => core.ToString();

    public override void Regularize() => core.Regularize();

    public override BxDFFlags Flags() => core.Flags();
}

// DiffuseTransmissionBxDFCore / DiffuseTransmissionBxDF Definition
internal readonly struct DiffuseTransmissionBxDFCore
{
    internal readonly SampledSpectrum R, T;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public DiffuseTransmissionBxDFCore(in SampledSpectrum R, in SampledSpectrum T)
    {
        this.R = R;
        this.T = T;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) =>
        SameHemisphere(wo, wi) ? (R * InvPi) : (T * InvPi);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, out Float pdf,
                                     BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        bool same = SameHemisphere(wo, wi);
        SampledSpectrum fVal = same ? (R * InvPi) : (T * InvPi);
        Float pr = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? R.MaxComponentValue() : 0;
        Float pt = (sampleFlags & BxDFReflTransFlags.Transmission) != 0 ? T.MaxComponentValue() : 0;
        if (pr == 0 && pt == 0)
            pdf = 0;
        else
            pdf = (same ? pr : pt) / (pr + pt) * CosineHemispherePDF(AbsCosTheta(wi));
        return fVal;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        Float pr = R.MaxComponentValue(), pt = T.MaxComponentValue();
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            pr = 0;
        if ((sampleFlags & BxDFReflTransFlags.Transmission) == 0)
            pt = 0;
        if (pr == 0 && pt == 0)
            return null;

        Float invSum = 1 / (pr + pt);
        if (uc < pr * invSum)
        {
            Vector3f wi = SampleCosineHemisphere(u);
            if (wo.z < 0)
                wi.z *= -1;
            Float pdf = CosineHemispherePDF(AbsCosTheta(wi)) * pr * invSum;
            return new BSDFSample(R * InvPi, wi, pdf, BxDFFlags.DiffuseReflection);
        }
        else
        {
            Vector3f wi = SampleCosineHemisphere(u);
            if (wo.z > 0)
                wi.z *= -1;
            Float pdf = CosineHemispherePDF(AbsCosTheta(wi)) * pt * invSum;
            return new BSDFSample(T * InvPi, wi, pdf, BxDFFlags.DiffuseTransmission);
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                     BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        Float pr = R.MaxComponentValue(), pt = T.MaxComponentValue();
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            pr = 0;
        if ((sampleFlags & BxDFReflTransFlags.Transmission) == 0)
            pt = 0;
        if (pr == 0 && pt == 0)
            return 0;

        if (SameHemisphere(wo, wi))
            return pr / (pr + pt) * CosineHemispherePDF(AbsCosTheta(wi));
        else
            return pt / (pr + pt) * CosineHemispherePDF(AbsCosTheta(wi));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public BxDFFlags Flags() =>
        (R ? BxDFFlags.DiffuseReflection : BxDFFlags.Unset) | (T ? BxDFFlags.DiffuseTransmission : BxDFFlags.Unset);

    public override string ToString() => $"[ DiffuseTransmissionBxDF R: {R} T: {T} ]";
}

// DiffuseTransmissionBxDF Definition
public sealed class DiffuseTransmissionBxDF : BxDF
{
    private readonly DiffuseTransmissionBxDFCore core;

    // DiffuseTransmissionBxDF Public Methods
    public DiffuseTransmissionBxDF() { }

    public DiffuseTransmissionBxDF(in SampledSpectrum R, in SampledSpectrum T) =>
        core = new DiffuseTransmissionBxDFCore(in R, in T);

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => core.f(wo, wi, mode);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.f_and_pdf(wo, wi, out pdf, sampleFlags);

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.Sample_f(wo, uc, u, mode, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.PDF(wo, wi, mode, sampleFlags);

    public static string Name() => "DiffuseTransmissionBxDF";

    public override string ToString() => core.ToString();

    public override void Regularize() { }

    public override BxDFFlags Flags() => core.Flags();
}

// DielectricBxDFCore / DielectricBxDF Definition
public struct DielectricBxDFCore : IBxDFCore
{
    internal readonly Float eta;
    internal readonly Float invEta;
    internal TrowbridgeReitzDistribution mfDistrib;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public DielectricBxDFCore(Float eta, TrowbridgeReitzDistribution mfDistrib)
    {
        this.eta = eta;
        this.invEta = 1 / eta;
        this.mfDistrib = mfDistrib;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal DielectricBxDFCore(Float eta, Float invEta, TrowbridgeReitzDistribution mfDistrib)
    {
        this.eta = eta;
        this.invEta = invEta;
        this.mfDistrib = mfDistrib;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BxDFFlags Flags()
    {
        BxDFFlags flags = (eta == 1) ? BxDFFlags.Transmission : (BxDFFlags.Reflection | BxDFFlags.Transmission);
        return flags | (mfDistrib.EffectivelySmooth() ? BxDFFlags.Specular : BxDFFlags.Glossy);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float ComputeFresnelAndSnell(Float cosTheta_i_clamped, Float etaEff, Float invEtaEff,
                                                out bool tir, out Float cosTheta_t)
    {
        Float sin2Theta_i = 1 - Sqr(cosTheta_i_clamped);
        Float sin2Theta_t = sin2Theta_i * Sqr(invEtaEff);
        if (sin2Theta_t >= 1)
        {
            tir = true;
            cosTheta_t = 0;
            return 1f;
        }
        tir = false;
        cosTheta_t = FMath.Sqrt(1 - sin2Theta_t);
        Float ec = etaEff * cosTheta_i_clamped;
        Float et = etaEff * cosTheta_t;
        Float r_parl = (ec - cosTheta_t) / (ec + cosTheta_t);
        Float r_perp = (cosTheta_i_clamped - et) / (cosTheta_i_clamped + et);
        return (Sqr(r_parl) + Sqr(r_perp)) * (Float)0.5;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool ResolveSamplingProbs(Float R, Float T, BxDFReflTransFlags sampleFlags,
                                             out Float probR, out Float probT)
    {
        if (sampleFlags == BxDFReflTransFlags.All)
        {
            probR = R;
            probT = T;
            return true;
        }
        if (sampleFlags == BxDFReflTransFlags.Reflection)
        {
            probR = 1;
            probT = 0;
            return R != 0;
        }
        if (sampleFlags == BxDFReflTransFlags.Transmission)
        {
            probR = 0;
            probT = 1;
            return T != 0;
        }
        probR = 0;
        probT = 0;
        return false;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (eta == 1 || mfDistrib.EffectivelySmooth())
            return SampleSmooth(wo, uc, mode, sampleFlags);
        return SampleRough(wo, uc, u, mode, sampleFlags);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private readonly BSDFSample? SampleSmooth(Vector3f wo, Float uc, TransportMode mode, BxDFReflTransFlags sampleFlags)
    {
        Float cosTheta_o = CosTheta(wo);
        bool flipped = cosTheta_o < 0;
        Float etaEff = flipped ? invEta : eta;
        Float invEtaEff = flipped ? eta : invEta;
        Float cosTheta_i_abs = flipped ? -cosTheta_o : cosTheta_o;
        Float cosTheta_i_clamped = FMath.Min(cosTheta_i_abs, (Float)1);
        Float R = ComputeFresnelAndSnell(cosTheta_i_clamped, etaEff, invEtaEff, out bool tir, out Float cosTheta_t);
        Float T = 1 - R;
        if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            return null;

        if (uc < probR)
        {
            Vector3f wi = new(-wo.x, -wo.y, wo.z);
            SampledSpectrum fr = new(R / cosTheta_i_abs);
            return new BSDFSample(fr, wi, probR, BxDFFlags.SpecularReflection);
        }
        else
        {
            CHECK_RARE(BxdfRareChecks.DielectricSpecRefract, tir);
            if (tir)
                return null;
            Float nz = flipped ? (Float)(-1) : (Float)1;
            Vector3f wi = new(-wo.x * invEtaEff, -wo.y * invEtaEff,
                              -wo.z * invEtaEff + (cosTheta_i_abs * invEtaEff - cosTheta_t) * nz);

            Float ftScalar = T / AbsCosTheta(wi);
            if (mode == TransportMode.Radiance)
                ftScalar *= Sqr(invEtaEff);

            return new BSDFSample(new SampledSpectrum(ftScalar), wi, probT, BxDFFlags.SpecularTransmission, etaEff);
        }
    }

    private readonly BSDFSample? SampleRough(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                             BxDFReflTransFlags sampleFlags)
    {
        Vector3f wm = mfDistrib.Sample_wm(wo, u);
        Float dotWoWm = Dot(wo, wm);
        bool flipped = dotWoWm < 0;
        Float etaEff = flipped ? invEta : eta;
        Float invEtaEff = flipped ? eta : invEta;
        Float cosTheta_i_abs = flipped ? -dotWoWm : dotWoWm;
        Float cosTheta_i_clamped = FMath.Min(cosTheta_i_abs, (Float)1);
        Float R = ComputeFresnelAndSnell(cosTheta_i_clamped, etaEff, invEtaEff, out bool tir, out Float cosTheta_t);
        Float T = 1 - R;
        if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            return null;

        if (uc < probR)
        {
            // Sample reflection at rough dielectric interface
            Vector3f wi = -wo + 2 * dotWoWm * wm;
            if (!SameHemisphere(wo, wi))
                return null;
            Float invAbsCosO = 1 / AbsCosTheta(wo);
            Float D_wm = mfDistrib.D(wm);
            Float lambda_wo = mfDistrib.LambdaWithInvAbsZ(wo, invAbsCosO);
            Float G1_wo = 1 / (1 + lambda_wo);
            Float invFourCosO = (Float)0.25 * invAbsCosO;
            Float pdf = G1_wo * D_wm * invFourCosO * probR;

            DCHECK(!IsNaN(pdf));
            Float fScalar = (D_wm * R * invFourCosO) / ((1 + lambda_wo + mfDistrib.Lambda(wi)) * AbsCosTheta(wi));
            return new BSDFSample(new SampledSpectrum(fScalar), wi, pdf, BxDFFlags.GlossyReflection);
        }
        else
        {
            // Sample transmission at rough dielectric interface using fused Snell terms
            CHECK_RARE(BxdfRareChecks.DielectricRoughTir, tir);
            if (tir)
                return null;
            Vector3f nf = flipped ? -wm : wm;
            Vector3f wi = -wo * invEtaEff + (cosTheta_i_abs * invEtaEff - cosTheta_t) * nf;
            if (SameHemisphere(wo, wi) || wi.z == 0)
                return null;
            Float dotWiWm = Dot(wi, wm);
            Float denom = Sqr(dotWiWm + dotWoWm * invEtaEff);
            Float invDenom = 1 / denom;
            Float invAbsCosO = 1 / AbsCosTheta(wo);
            Float dwm_dwi = FMath.Abs(dotWiWm) * invDenom;
            Float D_wm = mfDistrib.D(wm);
            Float lambda_wo = mfDistrib.LambdaWithInvAbsZ(wo, invAbsCosO);
            Float G1_wo = 1 / (1 + lambda_wo);
            Float pdf_wm = G1_wo * invAbsCosO * D_wm * cosTheta_i_abs;
            Float pdf = pdf_wm * dwm_dwi * probT;

            CHECK(!IsNaN(pdf));
            Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));
            Float ftScalar = T * D_wm * G * FMath.Abs(dotWiWm * dotWoWm * invDenom * invAbsCosO / CosTheta(wi));
            if (mode == TransportMode.Radiance)
                ftScalar *= Sqr(invEtaEff);

            return new BSDFSample(new SampledSpectrum(ftScalar), wi, pdf, BxDFFlags.GlossyTransmission, etaEff);
        }
    }

    // Lightweight direction-only sampler for LayeredBxDFHelper.PDF (skips D, Lambda, G, and f evaluation).
    public readonly bool TrySampleDirection(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                            BxDFReflTransFlags sampleFlags, out Vector3f wi, out bool isReflection)
    {
        if (eta == 1 || mfDistrib.EffectivelySmooth())
        {
            Float cosTheta_o = CosTheta(wo);
            bool flipped = cosTheta_o < 0;
            Float etaEff = flipped ? invEta : eta;
            Float invEtaEff = flipped ? eta : invEta;
            Float cosTheta_i_abs = flipped ? -cosTheta_o : cosTheta_o;
            Float cosTheta_i_clamped = FMath.Min(cosTheta_i_abs, (Float)1);
            Float R = ComputeFresnelAndSnell(cosTheta_i_clamped, etaEff, invEtaEff, out bool tir, out Float cosTheta_t);
            Float T = 1 - R;
            if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            {
                wi = default;
                isReflection = false;
                return false;
            }
            if (uc < probR)
            {
                isReflection = true;
                wi = new(-wo.x, -wo.y, wo.z);
                return R > 0 && probR > 0;
            }
            isReflection = false;
            if (tir || T == 0 || probT == 0)
            {
                wi = default;
                return false;
            }
            Float nz = flipped ? (Float)(-1) : (Float)1;
            wi = new(-wo.x * invEtaEff, -wo.y * invEtaEff,
                     -wo.z * invEtaEff + (cosTheta_i_abs * invEtaEff - cosTheta_t) * nz);
            return true;
        }
        else
        {
            Vector3f wm = mfDistrib.Sample_wm(wo, u);
            Float dotWoWm = Dot(wo, wm);
            bool flipped = dotWoWm < 0;
            Float etaEff = flipped ? invEta : eta;
            Float invEtaEff = flipped ? eta : invEta;
            Float cosTheta_i_abs = flipped ? -dotWoWm : dotWoWm;
            Float cosTheta_i_clamped = FMath.Min(cosTheta_i_abs, (Float)1);
            Float R = ComputeFresnelAndSnell(cosTheta_i_clamped, etaEff, invEtaEff, out bool tir, out Float cosTheta_t);
            Float T = 1 - R;
            if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            {
                wi = default;
                isReflection = false;
                return false;
            }
            if (uc < probR)
            {
                isReflection = true;
                wi = -wo + 2 * dotWoWm * wm;
                if (!SameHemisphere(wo, wi) || R == 0 || probR == 0)
                    return false;
                return mfDistrib.HasNonZeroD(wm);
            }
            isReflection = false;
            if (tir || T == 0 || probT == 0)
            {
                wi = default;
                return false;
            }
            Vector3f nf = flipped ? -wm : wm;
            wi = -wo * invEtaEff + (cosTheta_i_abs * invEtaEff - cosTheta_t) * nf;
            if (SameHemisphere(wo, wi) || wi.z == 0)
                return false;
            return dotWoWm != 0 && Dot(wi, wm) != 0 && mfDistrib.HasNonZeroD(wm);
        }
    }

    // Lightweight direction+PDF sampler for LayeredBxDFHelper.PDF (skips Lambda(wi), G, and f evaluation).
    public readonly bool TrySampleDirectionPdf(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                               BxDFReflTransFlags sampleFlags, out Vector3f wi, out Float pdf)
    {
        if (eta == 1 || mfDistrib.EffectivelySmooth())
        {
            Float cosTheta_o = CosTheta(wo);
            bool flipped = cosTheta_o < 0;
            Float etaEff = flipped ? invEta : eta;
            Float invEtaEff = flipped ? eta : invEta;
            Float cosTheta_i_abs = flipped ? -cosTheta_o : cosTheta_o;
            Float cosTheta_i_clamped = FMath.Min(cosTheta_i_abs, (Float)1);
            Float R = ComputeFresnelAndSnell(cosTheta_i_clamped, etaEff, invEtaEff, out bool tir, out Float cosTheta_t);
            Float T = 1 - R;
            if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            {
                wi = default;
                pdf = 0;
                return false;
            }
            if (uc < probR)
            {
                wi = new(-wo.x, -wo.y, wo.z);
                pdf = probR;
                return R > 0 && pdf > 0;
            }
            if (tir || T == 0 || probT == 0)
            {
                wi = default;
                pdf = 0;
                return false;
            }
            Float nz = flipped ? (Float)(-1) : (Float)1;
            wi = new(-wo.x * invEtaEff, -wo.y * invEtaEff,
                     -wo.z * invEtaEff + (cosTheta_i_abs * invEtaEff - cosTheta_t) * nz);
            pdf = probT;
            return pdf > 0;
        }
        else
        {
            Vector3f wm = mfDistrib.Sample_wm(wo, u);
            Float dotWoWm = Dot(wo, wm);
            bool flipped = dotWoWm < 0;
            Float etaEff = flipped ? invEta : eta;
            Float invEtaEff = flipped ? eta : invEta;
            Float cosTheta_i_abs = flipped ? -dotWoWm : dotWoWm;
            Float cosTheta_i_clamped = FMath.Min(cosTheta_i_abs, (Float)1);
            Float R = ComputeFresnelAndSnell(cosTheta_i_clamped, etaEff, invEtaEff, out bool tir, out Float cosTheta_t);
            Float T = 1 - R;
            if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            {
                wi = default;
                pdf = 0;
                return false;
            }
            if (uc < probR)
            {
                wi = -wo + 2 * dotWoWm * wm;
                if (!SameHemisphere(wo, wi) || R == 0)
                {
                    pdf = 0;
                    return false;
                }
                Float invAbsCosO = 1 / AbsCosTheta(wo);
                Float D_wm = mfDistrib.D(wm);
                Float lambda_wo = mfDistrib.LambdaWithInvAbsZ(wo, invAbsCosO);
                pdf = (1 / (1 + lambda_wo)) * D_wm * ((Float)0.25 * invAbsCosO) * probR;
                return pdf > 0;
            }
            if (tir || T == 0)
            {
                wi = default;
                pdf = 0;
                return false;
            }
            Vector3f nf = flipped ? -wm : wm;
            wi = -wo * invEtaEff + (cosTheta_i_abs * invEtaEff - cosTheta_t) * nf;
            if (SameHemisphere(wo, wi) || wi.z == 0)
            {
                pdf = 0;
                return false;
            }
            Float dotWiWm = Dot(wi, wm);
            if (dotWiWm == 0 || dotWoWm == 0)
            {
                pdf = 0;
                return false;
            }
            Float denom = Sqr(dotWiWm + dotWoWm * invEtaEff);
            Float invAbsCosO2 = 1 / AbsCosTheta(wo);
            Float D_wm2 = mfDistrib.D(wm);
            Float lambda_wo2 = mfDistrib.LambdaWithInvAbsZ(wo, invAbsCosO2);
            Float pdf_wm = (1 / (1 + lambda_wo2)) * invAbsCosO2 * D_wm2 * cosTheta_i_abs;
            pdf = pdf_wm * (FMath.Abs(dotWiWm) / denom) * probT;
            return pdf > 0;
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode)
    {
        if (eta == 1 || mfDistrib.EffectivelySmooth())
            return new SampledSpectrum(0f);
        Float cosTheta_o = CosTheta(wo), cosTheta_i = CosTheta(wi);
        bool reflect = cosTheta_i * cosTheta_o > 0;
        float etap = 1;
        Float invEtap = 1;
        if (!reflect)
        {
            bool entering = cosTheta_o > 0;
            etap = (float)(entering ? eta : invEta);
            invEtap = entering ? invEta : eta;
        }
        Vector3f wm = wi * etap + wo;
        CHECK_RARE(BxdfRareChecks.DielectricFWmZero, LengthSquared(wm) == 0);
        if (cosTheta_i == 0 || cosTheta_o == 0 || LengthSquared(wm) == 0)
            return default;
        wm = FaceForward(Normalize(wm), new Normal3f(0, 0, 1));

        Float dotWiWm = Dot(wi, wm), dotWoWm = Dot(wo, wm);
        if (dotWiWm * cosTheta_i < 0 || dotWoWm * cosTheta_o < 0)
            return default;

        Float F = FrDielectric(dotWoWm, eta);
        if (reflect)
        {
            return new SampledSpectrum(mfDistrib.D(wm) * mfDistrib.G(wo, wi) * F /
                                       FMath.Abs(4 * cosTheta_i * cosTheta_o));
        }
        else
        {
            Float denom = Sqr(dotWiWm + dotWoWm * invEtap) * cosTheta_i * cosTheta_o;
            Float ft = mfDistrib.D(wm) * (1 - F) * mfDistrib.G(wo, wi) * FMath.Abs(dotWiWm * dotWoWm / denom);
            if (mode == TransportMode.Radiance)
                ft *= Sqr(invEtap);
            return new SampledSpectrum(ft);
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (eta == 1 || mfDistrib.EffectivelySmooth())
        {
            pdf = 0;
            return default;
        }
        Float cosTheta_o = CosTheta(wo), cosTheta_i = CosTheta(wi);
        bool reflect = cosTheta_i * cosTheta_o > 0;
        float etap = 1;
        Float invEtap = 1;
        if (!reflect)
        {
            bool entering = cosTheta_o > 0;
            etap = (float)(entering ? eta : invEta);
            invEtap = entering ? invEta : eta;
        }
        Vector3f wm = wi * etap + wo;
        CHECK_RARE(BxdfRareChecks.DielectricFWmZero, LengthSquared(wm) == 0);
        if (cosTheta_i == 0 || cosTheta_o == 0 || LengthSquared(wm) == 0)
        {
            pdf = 0;
            return default;
        }
        wm = FaceForward(Normalize(wm), new Normal3f(0, 0, 1));

        Float dotWiWm = Dot(wi, wm), dotWoWm = Dot(wo, wm);
        if (dotWiWm * cosTheta_i < 0 || dotWoWm * cosTheta_o < 0)
        {
            pdf = 0;
            return default;
        }

        Float R = FrDielectric(dotWoWm, eta);
        Float T = 1 - R;
        bool hasProb = ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT);

        Float invAbsCosO = 1 / FMath.Abs(cosTheta_o);
        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.LambdaWithInvAbsZ(wo, invAbsCosO);
        Float G1_wo = 1 / (1 + lambda_wo);
        Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));

        if (reflect)
        {
            Float invFourCosO = (Float)0.25 * invAbsCosO;
            pdf = hasProb ? (G1_wo * D_wm * invFourCosO * probR) : 0;
            return new SampledSpectrum(D_wm * G * R * invFourCosO / FMath.Abs(cosTheta_i));
        }
        else
        {
            Float denomBase = Sqr(dotWiWm + dotWoWm * invEtap);
            Float invDenomBase = 1 / denomBase;
            if (!hasProb)
                pdf = 0;
            else
            {
                Float dwm_dwi = FMath.Abs(dotWiWm) * invDenomBase;
                Float pdf_wm = G1_wo * invAbsCosO * D_wm * FMath.Abs(dotWoWm);
                pdf = pdf_wm * dwm_dwi * probT;
            }
            Float ft = D_wm * T * G * FMath.Abs(dotWiWm * dotWoWm * invDenomBase * invAbsCosO / cosTheta_i);
            if (mode == TransportMode.Radiance)
                ft *= Sqr(invEtap);
            return new SampledSpectrum(ft);
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (eta == 1 || mfDistrib.EffectivelySmooth())
            return 0;
        Float cosTheta_o = CosTheta(wo), cosTheta_i = CosTheta(wi);
        bool reflect = cosTheta_i * cosTheta_o > 0;
        float etap = 1;
        Float invEtap = 1;
        if (!reflect)
        {
            bool entering = cosTheta_o > 0;
            etap = (float)(entering ? eta : invEta);
            invEtap = entering ? invEta : eta;
        }
        Vector3f wm = wi * etap + wo;
        CHECK_RARE(BxdfRareChecks.DielectricPdfWmZero, LengthSquared(wm) == 0);
        if (cosTheta_i == 0 || cosTheta_o == 0 || LengthSquared(wm) == 0)
            return 0;
        wm = FaceForward(Normalize(wm), new Normal3f(0, 0, 1));

        Float dotWiWm = Dot(wi, wm), dotWoWm = Dot(wo, wm);
        if (dotWiWm * cosTheta_i < 0 || dotWoWm * cosTheta_o < 0)
            return 0;

        Float R = FrDielectric(dotWoWm, eta);
        Float T = 1 - R;
        if (!ResolveSamplingProbs(R, T, sampleFlags, out Float probR, out Float probT))
            return 0;

        Float invAbsCosO = 1 / FMath.Abs(cosTheta_o);
        Float D_wm = mfDistrib.D(wm);
        Float G1_wo = 1 / (1 + mfDistrib.LambdaWithInvAbsZ(wo, invAbsCosO));
        if (reflect)
            return G1_wo * D_wm * ((Float)0.25 * invAbsCosO) * probR;
        else
        {
            Float denom = Sqr(dotWiWm + dotWoWm * invEtap);
            Float dwm_dwi = FMath.Abs(dotWiWm) / denom;
            return G1_wo * invAbsCosO * D_wm * FMath.Abs(dotWoWm) * dwm_dwi * probT;
        }
    }

    public void Regularize() => mfDistrib.Regularize();

    public override readonly string ToString() => $"[ DielectricBxDF eta: {FloatToString(eta)} mfDistrib: {mfDistrib} ]";
}

public sealed class DielectricBxDF : BxDF
{
    internal DielectricBxDFCore core;

    // DielectricBxDF Public Methods
    public DielectricBxDF(Float eta, TrowbridgeReitzDistribution mfDistrib) =>
        core = new DielectricBxDFCore(eta, mfDistrib);

    public override BxDFFlags Flags() => core.Flags();

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.Sample_f(wo, uc, u, mode, sampleFlags);

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => core.f(wo, wi, mode);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.f_and_pdf(wo, wi, mode, out pdf, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.PDF(wo, wi, mode, sampleFlags);

    public static string Name() => "DielectricBxDF";

    public override string ToString() => core.ToString();

    public override void Regularize() => core.Regularize();
}

// ThinDielectricBxDFCore / ThinDielectricBxDF Definition
internal readonly struct ThinDielectricBxDFCore
{
    internal readonly Float eta;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public ThinDielectricBxDFCore(Float eta) => this.eta = eta;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        Float R = FrDielectric(AbsCosTheta(wo), eta), T = 1 - R;
        if (R < 1)
        {
            R += Sqr(T) * R / (1 - Sqr(R));
            T = 1 - R;
        }

        Float pr = R, pt = T;
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            pr = 0;
        if ((sampleFlags & BxDFReflTransFlags.Transmission) == 0)
            pt = 0;
        if (pr == 0 && pt == 0)
            return null;

        if (uc < pr / (pr + pt))
        {
            Vector3f wi = new(-wo.x, -wo.y, wo.z);
            SampledSpectrum fr = new(R / AbsCosTheta(wi));
            return new BSDFSample(fr, wi, pr / (pr + pt), BxDFFlags.SpecularReflection);
        }
        else
        {
            Vector3f wi = -wo;
            SampledSpectrum ft = new(T / AbsCosTheta(wi));
            return new BSDFSample(ft, wi, pt / (pr + pt), BxDFFlags.SpecularTransmission);
        }
    }

    public override string ToString() => $"[ ThinDielectricBxDF eta: {FloatToString(eta)} ]";
}

// ThinDielectricBxDF Definition
public sealed class ThinDielectricBxDF : BxDF
{
    private readonly ThinDielectricBxDFCore core;

    // ThinDielectricBxDF Public Methods
    public ThinDielectricBxDF(Float eta) => core = new ThinDielectricBxDFCore(eta);

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => new(0f);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        pdf = 0;
        return new SampledSpectrum(0f);
    }

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.Sample_f(wo, uc, u, mode, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) => 0;

    public static string Name() => "ThinDielectricBxDF";

    public override string ToString() => core.ToString();

    public override void Regularize() { /* TODO */ }

    public override BxDFFlags Flags() => BxDFFlags.Reflection | BxDFFlags.Transmission | BxDFFlags.Specular;
}

// ConductorBxDFCore / ConductorBxDF Definition
public struct ConductorBxDFCore : IBxDFCore
{
    internal TrowbridgeReitzDistribution mfDistrib;
    internal readonly SampledSpectrum eta, k;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public ConductorBxDFCore(in TrowbridgeReitzDistribution mfDistrib, in SampledSpectrum eta, in SampledSpectrum k)
    {
        this.mfDistrib = mfDistrib;
        this.eta = eta;
        this.k = k;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BxDFFlags Flags() =>
        mfDistrib.EffectivelySmooth() ? BxDFFlags.SpecularReflection : BxDFFlags.GlossyReflection;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            return null;
        if (mfDistrib.EffectivelySmooth())
        {
            Vector3f wis = new(-wo.x, -wo.y, wo.z);
            Float absCosI = AbsCosTheta(wis);
            SampledSpectrum fs = BxdfMath.FrComplexFast(absCosI, in eta, in k) / absCosI;
            return new BSDFSample(fs, wis, 1, BxDFFlags.SpecularReflection);
        }
        if (wo.z == 0)
            return null;
        Vector3f wm = mfDistrib.Sample_wm(wo, u);
        Float dotWoWm = Dot(wo, wm);
        Vector3f wi = -wo + 2 * dotWoWm * wm;
        if (!SameHemisphere(wo, wi))
            return null;

        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0)
            return null;

        Float invCosO = 1 / cosTheta_o;
        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.LambdaWithInvAbsZ(wo, invCosO);
        Float G1_wo = 1 / (1 + lambda_wo);
        Float invFourCosO = (Float)0.25 * invCosO;
        Float pdf = G1_wo * D_wm * invFourCosO;
        Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));

        SampledSpectrum F = BxdfMath.FrComplexFast(FMath.Abs(dotWoWm), in eta, in k);
        SampledSpectrum f = D_wm * F * (G * invFourCosO / cosTheta_i);
        return new BSDFSample(f, wi, pdf, BxDFFlags.GlossyReflection);
    }

    // Lightweight direction-only sampler for LayeredBxDFHelper.PDF (skips FrComplexFast, Lambda(wi), G).
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TrySampleDirection(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                            BxDFReflTransFlags sampleFlags, out Vector3f wi, out bool isReflection)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
        {
            wi = default;
            isReflection = false;
            return false;
        }
        isReflection = true;
        if (mfDistrib.EffectivelySmooth())
        {
            wi = new(-wo.x, -wo.y, wo.z);
            return k.IsNonZero() || BxdfMath.FrComplexFast(AbsCosTheta(wi), in eta, in k).IsNonZero();
        }
        if (wo.z == 0)
        {
            wi = default;
            return false;
        }
        Vector3f wm = mfDistrib.Sample_wm(wo, u);
        Float dotWoWm = Dot(wo, wm);
        wi = -wo + 2 * dotWoWm * wm;
        if (!SameHemisphere(wo, wi) || wi.z == 0 || !mfDistrib.HasNonZeroD(wm))
            return false;
        return k.IsNonZero() || BxdfMath.FrComplexFast(FMath.Abs(dotWoWm), in eta, in k).IsNonZero();
    }

    // Lightweight direction+PDF sampler for LayeredBxDFHelper.PDF (skips FrComplexFast, Lambda(wi), G).
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TrySampleDirectionPdf(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                               BxDFReflTransFlags sampleFlags, out Vector3f wi, out Float pdf)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
        {
            wi = default;
            pdf = 0;
            return false;
        }
        if (mfDistrib.EffectivelySmooth())
        {
            wi = new(-wo.x, -wo.y, wo.z);
            pdf = 1;
            return k.IsNonZero() || BxdfMath.FrComplexFast(AbsCosTheta(wi), in eta, in k).IsNonZero();
        }
        if (wo.z == 0)
        {
            wi = default;
            pdf = 0;
            return false;
        }
        Vector3f wm = mfDistrib.Sample_wm(wo, u);
        Float dotWoWm = Dot(wo, wm);
        wi = -wo + 2 * dotWoWm * wm;
        if (!SameHemisphere(wo, wi))
        {
            pdf = 0;
            return false;
        }
        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0)
        {
            pdf = 0;
            return false;
        }
        Float invCosO = 1 / cosTheta_o;
        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.LambdaWithInvAbsZ(wo, invCosO);
        pdf = (1 / (1 + lambda_wo)) * D_wm * ((Float)0.25 * invCosO);
        if (pdf <= 0)
            return false;
        return k.IsNonZero() || BxdfMath.FrComplexFast(FMath.Abs(dotWoWm), in eta, in k).IsNonZero();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode)
    {
        if (!SameHemisphere(wo, wi) || mfDistrib.EffectivelySmooth())
            return default;
        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0)
            return default;
        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0)
            return default;
        wm = Normalize(wm);

        SampledSpectrum F = BxdfMath.FrComplexFast(AbsDot(wo, wm), in eta, in k);
        return mfDistrib.D(wm) * F * mfDistrib.G(wo, wi) / (4 * cosTheta_i * cosTheta_o);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (!SameHemisphere(wo, wi) || mfDistrib.EffectivelySmooth())
        {
            pdf = 0;
            return default;
        }
        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0)
        {
            pdf = 0;
            return default;
        }
        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0)
        {
            pdf = 0;
            return default;
        }
        wm = Normalize(wm);

        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.Lambda(wo);
        Float G1_wo = 1 / (1 + lambda_wo);
        Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));
        pdf = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? (G1_wo * D_wm / (4 * cosTheta_o)) : 0;
        SampledSpectrum F = BxdfMath.FrComplexFast(AbsDot(wo, wm), in eta, in k);
        return D_wm * F * G / (4 * cosTheta_i * cosTheta_o);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0 || !SameHemisphere(wo, wi) ||
            mfDistrib.EffectivelySmooth())
            return 0;
        Vector3f wm = wo + wi;
        CHECK_RARE(BxdfRareChecks.ConductorPdfWmZero, LengthSquared(wm) == 0);
        if (LengthSquared(wm) == 0)
            return 0;
        wm = FaceForward(Normalize(wm), new Normal3f(0, 0, 1));
        return mfDistrib.G1(wo) * mfDistrib.D(wm) / (4 * AbsCosTheta(wo));
    }

    public void Regularize() => mfDistrib.Regularize();

    public override readonly string ToString() => $"[ ConductorBxDF mfDistrib: {mfDistrib} eta: {eta} k: {k} ]";
}

public sealed class ConductorBxDF : BxDF
{
    internal ConductorBxDFCore core;

    // ConductorBxDF Public Methods
    public ConductorBxDF(in TrowbridgeReitzDistribution mfDistrib, in SampledSpectrum eta, in SampledSpectrum k) =>
        core = new ConductorBxDFCore(in mfDistrib, in eta, in k);

    public override BxDFFlags Flags() => core.Flags();

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.Sample_f(wo, uc, u, mode, sampleFlags);

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => core.f(wo, wi, mode);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.f_and_pdf(wo, wi, mode, out pdf, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.PDF(wo, wi, mode, sampleFlags);

    public static string Name() => "ConductorBxDF";

    public override string ToString() => core.ToString();

    public override void Regularize() => core.Regularize();
}

// LayeredBxDF Definition
file static class BxdfRareChecks
{
    public static readonly StatRareCheck DielectricSpecRefract = new(1e-5f, "!valid");
    public static readonly StatRareCheck DielectricRoughTir = new(1e-5f, "tir");
    public static readonly StatRareCheck DielectricFWmZero = new(1e-5f, "LengthSquared(wm) == 0");
    public static readonly StatRareCheck DielectricPdfWmZero = new(1e-5f, "LengthSquared(wm) == 0");
    public static readonly StatRareCheck ConductorPdfWmZero = new(1e-5f, "LengthSquared(wm) == 0");
    public static readonly StatRareCheck LayeredZpEqZ = new(1e-5, "zp == z");
}

internal static class LayeredBxDFHelper
{
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float R(ref RNG rng) => FMath.Min(rng.Uniform<Float>(), OneMinusEpsilon);

    // Point2f(r(), r()): GCC evaluates the constructor arguments right to left.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Point2f R2Paren(ref RNG rng)
    {
        Float y = R(ref rng);
        Float x = R(ref rng);
        return new Point2f(x, y);
    }

    // Point2f{r(), r()}: left to right.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Point2f R2Brace(ref RNG rng)
    {
        Float x = R(ref rng);
        Float y = R(ref rng);
        return new Point2f(x, y);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float Tr(Float dz, Vector3f w)
    {
        if (FMath.Abs(dz) <= FloatMin)
            return 1;
        return FastExp((float)-FMath.Abs(dz / w.z));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static BxDFFlags InterfaceFlags<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.Flags() : bottom.Flags();

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static SampledSpectrum InterfaceF<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop,
                                                             Vector3f wo, Vector3f wi, TransportMode mode)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.f(wo, wi, mode) : bottom.f(wo, wi, mode);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static SampledSpectrum InterfaceFAndPDF<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop,
                                                                   Vector3f wo, Vector3f wi, TransportMode mode,
                                                                   out Float pdf,
                                                                   BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.f_and_pdf(wo, wi, mode, out pdf, sampleFlags)
              : bottom.f_and_pdf(wo, wi, mode, out pdf, sampleFlags);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static BSDFSample? InterfaceSampleF<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop,
                                                               Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                                               BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.Sample_f(wo, uc, u, mode, sampleFlags) : bottom.Sample_f(wo, uc, u, mode, sampleFlags);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool InterfaceTrySampleDirection<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop,
                                                                   Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                                                   BxDFReflTransFlags sampleFlags,
                                                                   out Vector3f wi, out bool isReflection)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.TrySampleDirection(wo, uc, u, mode, sampleFlags, out wi, out isReflection)
              : bottom.TrySampleDirection(wo, uc, u, mode, sampleFlags, out wi, out isReflection);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool InterfaceTrySampleDirectionPdf<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop,
                                                                      Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                                                      BxDFReflTransFlags sampleFlags,
                                                                      out Vector3f wi, out Float pdf)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.TrySampleDirectionPdf(wo, uc, u, mode, sampleFlags, out wi, out pdf)
              : bottom.TrySampleDirectionPdf(wo, uc, u, mode, sampleFlags, out wi, out pdf);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float InterfacePDF<TTop, TBottom>(in TTop top, in TBottom bottom, bool isTop,
                                                     Vector3f wo, Vector3f wi, TransportMode mode,
                                                     BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore =>
        isTop ? top.PDF(wo, wi, mode, sampleFlags) : bottom.PDF(wo, wi, mode, sampleFlags);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static BxDFFlags Flags<TTop, TBottom>(in TTop top, in TBottom bottom, in SampledSpectrum albedo)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore
    {
        BxDFFlags topFlags = top.Flags(), bottomFlags = bottom.Flags();
        CHECK(IsTransmissive(topFlags) || IsTransmissive(bottomFlags));  // otherwise, why bother?

        BxDFFlags flags = BxDFFlags.Reflection;
        if (IsSpecular(topFlags))
            flags |= BxDFFlags.Specular;

        if (IsDiffuse(topFlags) || IsDiffuse(bottomFlags) || albedo.IsNonZero())
            flags |= BxDFFlags.Diffuse;
        else if (IsGlossy(topFlags) || IsGlossy(bottomFlags))
            flags |= BxDFFlags.Glossy;

        if (IsTransmissive(topFlags) && IsTransmissive(bottomFlags))
            flags |= BxDFFlags.Transmission;

        return flags;
    }

    public static SampledSpectrum f<TTop, TBottom>(in TTop top, in TBottom bottom, Float thickness,
                                                   in SampledSpectrum albedo, Float g, int maxDepth, int nSamples,
                                                   bool twoSided, Vector3f wo, Vector3f wi, TransportMode mode)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore
    {
        SampledSpectrum f = new(0f);
        // Estimate _LayeredBxDF_ value _f_ using random sampling
        if (twoSided && wo.z < 0)
        {
            wo = -wo;
            wi = -wi;
        }

        // Determine entrance interface for layered BSDF
        bool enteredTop = twoSided || wo.z > 0;
        bool enterIsTop = enteredTop;

        // Determine exit interface and exit $z$ for layered BSDF
        bool sameHemi = SameHemisphere(wo, wi);
        bool exitIsBottom = sameHemi ^ enteredTop;
        bool exitIsTop = !exitIsBottom;
        bool nonExitIsTop = exitIsBottom;
        Float exitZ = exitIsBottom ? 0 : thickness;
        BxDFFlags enterFlags = InterfaceFlags(in top, in bottom, enterIsTop);
        BxDFFlags exitFlags = sameHemi ? enterFlags : InterfaceFlags(in top, in bottom, exitIsTop);
        if (!sameHemi && (!IsTransmissive(enterFlags) || !IsTransmissive(exitFlags)))
            return default;
        bool exitSpecular = IsSpecular(exitFlags);
        bool nonExitSpecular = IsSpecular(InterfaceFlags(in top, in bottom, nonExitIsTop));
        bool hasAlbedo = albedo.IsNonZero();

        // Account for reflection at the entrance interface
        if (sameHemi)
            f = nSamples * InterfaceF(in top, in bottom, enterIsTop, wo, wi, mode);

        // Declare _RNG_ for layered BSDF evaluation
        RNG rng = new(Hash(GetOptions().seed, wo), Hash(wi));

        for (int s = 0; s < nSamples; ++s)
        {
            // Sample transmission direction through entrance interface
            Float uc = R(ref rng);
            BSDFSample? owos = InterfaceSampleF(in top, in bottom, enterIsTop, wo, uc, R2Paren(ref rng), mode,
                                                BxDFReflTransFlags.Transmission);
            if (owos is not { } wos || !wos.f || wos.pdf == 0 || wos.wi.z == 0)
                continue;

            // Sample BSDF for virtual light from _wi_
            uc = R(ref rng);
            BSDFSample? owis = InterfaceSampleF(in top, in bottom, exitIsTop, wi, uc, R2Paren(ref rng), Flip(mode),
                                                BxDFReflTransFlags.Transmission);
            if (owis is not { } wis || !wis.f || wis.pdf == 0 || wis.wi.z == 0)
                continue;

            // Declare state for random walk through BSDF layers
            SampledSpectrum beta = wos.f * AbsCosTheta(wos.wi) / wos.pdf;
            Float z = enteredTop ? thickness : 0;
            Vector3f w = wos.wi;

            for (int depth = 0; depth < maxDepth; ++depth)
            {
                // Possibly terminate layered BSDF random walk with Russian roulette
                if (depth > 3)
                {
                    Float maxBeta = beta.MaxComponentValue();
                    if (maxBeta < 0.25f)
                    {
                        Float q = FMath.Max(0, 1 - maxBeta);
                        if (R(ref rng) < q)
                            break;
                        beta /= 1 - q;
                    }
                }

                // Account for media between layers and possibly scatter
                if (!hasAlbedo)
                {
                    // Advance to next layer boundary and update _beta_ for transmittance
                    z = (z == thickness) ? 0 : thickness;
                    beta *= Tr(thickness, w);
                }
                else
                {
                    // Sample medium scattering for layered BSDF evaluation
                    Float sigma_t = 1;
                    Float dz = SampleExponential(R(ref rng), sigma_t / FMath.Abs(w.z));
                    Float zp = w.z > 0 ? (z + dz) : (z - dz);
                    if (z == zp)
                        continue;
                    if (0 < zp && zp < thickness)
                    {
                        // Handle scattering event in layered BSDF medium
                        Float wt = 1;
                        Float hgVal = HenyeyGreenstein(Dot(-w, -wis.wi), g);
                        if (!exitSpecular)
                            wt = PowerHeuristic(1, wis.pdf, 1, hgVal);
                        f += beta * albedo * hgVal * wt * Tr(zp - exitZ, wis.wi) * wis.f / wis.pdf;

                        // Sample phase function and update layered path state
                        Point2f u = R2Brace(ref rng);
                        Vector3f psWi = SampleHenyeyGreensteinFast(-w, g, u, out Float psPdf);
                        if (psPdf == 0 || psWi.z == 0)
                            continue;
                        beta *= albedo;
                        w = psWi;
                        z = zp;

                        // Possibly account for scattering through _exitInterface_
                        if (((z < exitZ && w.z > 0) || (z > exitZ && w.z < 0)) && !exitSpecular)
                        {
                            SampledSpectrum fExit = InterfaceF(in top, in bottom, exitIsTop, -w, wi, mode);
                            if (fExit)
                            {
                                Float exitPDF = InterfacePDF(in top, in bottom, exitIsTop, wi, -w, Flip(mode),
                                                             BxDFReflTransFlags.Transmission);
                                Float wt2 = PowerHeuristic(1, psPdf, 1, exitPDF);
                                f += beta * Tr(zp - exitZ, psWi) * fExit * wt2;
                            }
                        }

                        continue;
                    }
                    z = Clamp(zp, (Float)0, thickness);
                }

                // Account for scattering at appropriate interface
                if (z == exitZ)
                {
                    // Account for reflection at _exitInterface_
                    Float uc2 = R(ref rng);
                    BSDFSample? obs = InterfaceSampleF(in top, in bottom, exitIsTop, -w, uc2, R2Paren(ref rng), mode,
                                                       BxDFReflTransFlags.Reflection);
                    if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                        break;
                    beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                    w = bs.wi;
                }
                else
                {
                    // Account for scattering at _nonExitInterface_
                    if (!nonExitSpecular)
                    {
                        Float wt = 1;
                        SampledSpectrum fNonExit;
                        if (!exitSpecular)
                        {
                            fNonExit = InterfaceFAndPDF(in top, in bottom, nonExitIsTop, -w, -wis.wi, mode, out Float nonExitPdf);
                            wt = PowerHeuristic(1, wis.pdf, 1, nonExitPdf);
                        }
                        else
                        {
                            fNonExit = InterfaceF(in top, in bottom, nonExitIsTop, -w, -wis.wi, mode);
                        }
                        f += beta * fNonExit * AbsCosTheta(wis.wi) * wt * Tr(thickness, wis.wi) * wis.f / wis.pdf;
                    }
                    // Sample new direction using BSDF at _nonExitInterface_
                    Float uc2 = R(ref rng);
                    Point2f u = R2Paren(ref rng);
                    BSDFSample? obs = InterfaceSampleF(in top, in bottom, nonExitIsTop, -w, uc2, u, mode,
                                                       BxDFReflTransFlags.Reflection);
                    if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                        break;
                    beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                    w = bs.wi;

                    if (!exitSpecular)
                    {
                        SampledSpectrum fExit = InterfaceF(in top, in bottom, exitIsTop, -w, wi, mode);
                        if (fExit)
                        {
                            Float wt = 1;
                            if (!nonExitSpecular)
                            {
                                Float exitPDF = InterfacePDF(in top, in bottom, exitIsTop, wi, -w, Flip(mode),
                                                             BxDFReflTransFlags.Transmission);
                                wt = PowerHeuristic(1, bs.pdf, 1, exitPDF);
                            }
                            f += beta * Tr(thickness, bs.wi) * fExit * wt;
                        }
                    }
                }
            }
        }

        return f / nSamples;
    }

    public static BSDFSample? Sample_f<TTop, TBottom>(in TTop top, in TBottom bottom, Float thickness,
                                                      in SampledSpectrum albedo, Float g, int maxDepth, bool twoSided,
                                                      Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                                      BxDFReflTransFlags sampleFlags)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore
    {
        CHECK(sampleFlags == BxDFReflTransFlags.All);  // for now
        bool flipWi = false;
        if (twoSided && wo.z < 0)
        {
            wo = -wo;
            flipWi = true;
        }

        // Sample BSDF at entrance interface to get initial direction _w_
        bool enteredTop = twoSided || wo.z > 0;
        BSDFSample? obs0 = enteredTop ? top.Sample_f(wo, uc, u, mode) : bottom.Sample_f(wo, uc, u, mode);
        if (obs0 is not { } bs0 || !bs0.f || bs0.pdf == 0 || bs0.wi.z == 0)
            return null;
        if (bs0.IsReflection())
        {
            if (flipWi)
                bs0.wi = -bs0.wi;
            bs0.pdfIsProportional = true;
            return bs0;
        }
        Vector3f w = bs0.wi;
        bool specularPath = bs0.IsSpecular();

        // Declare _RNG_ for layered BSDF sampling
        RNG rng = new(Hash(GetOptions().seed, wo), Hash(uc, u));

        SampledSpectrum f = bs0.f * AbsCosTheta(bs0.wi);
        Float pdf = bs0.pdf;
        Float z = enteredTop ? thickness : 0;
        bool hasAlbedo = albedo.IsNonZero();

        for (int depth = 0; depth < maxDepth; ++depth)
        {
            // Possibly terminate layered BSDF sampling with Russian Roulette
            if (depth > 3)
            {
                Float rrBeta = f.MaxComponentValue() / pdf;
                if (rrBeta < 0.25f)
                {
                    Float q = FMath.Max(0, 1 - rrBeta);
                    if (R(ref rng) < q)
                        return null;
                    pdf *= 1 - q;
                }
            }
            if (w.z == 0)
                return null;

            if (hasAlbedo)
            {
                Float sigma_t = 1;
                Float dz = SampleExponential(R(ref rng), sigma_t / AbsCosTheta(w));
                Float zp = w.z > 0 ? (z + dz) : (z - dz);
                CHECK_RARE(BxdfRareChecks.LayeredZpEqZ, zp == z);
                if (zp == z)
                    return null;
                if (0 < zp && zp < thickness)
                {
                    Vector3f psWi = SampleHenyeyGreensteinFast(-w, g, R2Paren(ref rng), out Float psPdf);
                    if (psPdf == 0 || psWi.z == 0)
                        return null;
                    f *= albedo * psPdf;
                    pdf *= psPdf;
                    specularPath = false;
                    w = psWi;
                    z = zp;
                    continue;
                }
                z = Clamp(zp, (Float)0, thickness);
            }
            else
            {
                z = (z == thickness) ? 0 : thickness;
                f *= Tr(thickness, w);
            }
            bool isTop = (z != 0);

            Float uc2 = R(ref rng);
            Point2f u2 = R2Paren(ref rng);
            BSDFSample? obs = InterfaceSampleF(in top, in bottom, isTop, -w, uc2, u2, mode);
            if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                return null;
            f *= bs.f;
            pdf *= bs.pdf;
            specularPath &= bs.IsSpecular();
            w = bs.wi;

            if (bs.IsTransmission())
            {
                BxDFFlags flags = SameHemisphere(wo, w) ? BxDFFlags.Reflection : BxDFFlags.Transmission;
                flags |= specularPath ? BxDFFlags.Specular : BxDFFlags.Glossy;
                if (flipWi)
                    w = -w;
                return new BSDFSample(f, w, pdf, flags, 1f, true);
            }

            f *= AbsCosTheta(bs.wi);
        }
        return null;
    }

    public static Float PDF<TTop, TBottom>(in TTop top, in TBottom bottom, int nSamples, bool twoSided,
                                           Vector3f wo, Vector3f wi, TransportMode mode,
                                           BxDFReflTransFlags sampleFlags)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore
    {
        CHECK(sampleFlags == BxDFReflTransFlags.All);  // for now
        if (twoSided && wo.z < 0)
        {
            wo = -wo;
            wi = -wi;
        }

        bool enteredTop = twoSided || wo.z > 0;
        bool sameHemi = SameHemisphere(wo, wi);
        BxDFFlags enterFlags = InterfaceFlags(in top, in bottom, enteredTop);
        BxDFFlags otherFlags = InterfaceFlags(in top, in bottom, !enteredTop);
        if (!sameHemi && (!IsTransmissive(enterFlags) || !IsTransmissive(otherFlags)))
            return Lerp(0.9f, Inv4Pi, 0);

        RNG rng = new(Hash(GetOptions().seed, wi), Hash(wo));
        Float pdfSum = 0;
        if (sameHemi)
        {
            BxDFReflTransFlags reflFlag = BxDFReflTransFlags.Reflection;
            pdfSum += enteredTop ? nSamples * top.PDF(wo, wi, mode, reflFlag)
                                 : nSamples * bottom.PDF(wo, wi, mode, reflFlag);
        }

        bool enterNonSpec = IsNonSpecular(enterFlags);
        bool otherNonSpec = IsNonSpecular(otherFlags);
        bool enterSpec = IsSpecular(enterFlags);
        bool otherSpec = IsSpecular(otherFlags);

        for (int s = 0; s < nSamples; ++s)
        {
            if (sameHemi)
            {
                bool tIsTop = enteredTop;
                bool rIsTop = !enteredTop;
                BxDFReflTransFlags trans = BxDFReflTransFlags.Transmission;
                Point2f uo = R2Brace(ref rng);
                Float uco = R(ref rng);
                bool hasWos = InterfaceTrySampleDirection(in top, in bottom, tIsTop, wo, uco, uo, mode, trans,
                                                          out Vector3f wosWi, out _);
                Point2f ui = R2Brace(ref rng);
                Float uci = R(ref rng);
                Float wisPdf = 0;
                bool hasWis = (enterNonSpec && otherNonSpec)
                    ? InterfaceTrySampleDirectionPdf(in top, in bottom, tIsTop, wi, uci, ui, Flip(mode), trans,
                                                     out Vector3f wisWi, out wisPdf)
                    : InterfaceTrySampleDirection(in top, in bottom, tIsTop, wi, uci, ui, Flip(mode), trans,
                                                  out wisWi, out _);

                if (hasWos && hasWis)
                {
                    if (!enterNonSpec)
                        pdfSum += InterfacePDF(in top, in bottom, rIsTop, -wosWi, -wisWi, mode);
                    else
                    {
                        Point2f ur = R2Brace(ref rng);
                        Float ucr = R(ref rng);
                        if (!otherNonSpec)
                        {
                            if (InterfaceTrySampleDirection(in top, in bottom, rIsTop, -wosWi, ucr, ur, mode,
                                                            BxDFReflTransFlags.All, out Vector3f rsWi, out _))
                                pdfSum += InterfacePDF(in top, in bottom, tIsTop, -rsWi, wi, mode);
                        }
                        else
                        {
                            if (InterfaceTrySampleDirectionPdf(in top, in bottom, rIsTop, -wosWi, ucr, ur, mode,
                                                               BxDFReflTransFlags.All, out Vector3f rsWi, out Float rsPdf))
                            {
                                Float rPDF = InterfacePDF(in top, in bottom, rIsTop, -wosWi, -wisWi, mode);
                                Float wt = PowerHeuristic(1, wisPdf, 1, rPDF);
                                pdfSum += wt * rPDF;

                                Float tPDF = InterfacePDF(in top, in bottom, tIsTop, -rsWi, wi, mode);
                                wt = PowerHeuristic(1, rsPdf, 1, tPDF);
                                pdfSum += wt * tPDF;
                            }
                        }
                    }
                }
            }
            else
            {
                bool toIsTop = enteredTop;
                bool tiIsTop = !enteredTop;

                Float uc = R(ref rng);
                Point2f u = R2Paren(ref rng);
                if (!InterfaceTrySampleDirection(in top, in bottom, toIsTop, wo, uc, u, mode,
                                                 BxDFReflTransFlags.All, out Vector3f wosWi, out bool wosRefl) ||
                    wosWi.z == 0 || wosRefl)
                    continue;

                uc = R(ref rng);
                u = R2Paren(ref rng);
                if (!InterfaceTrySampleDirection(in top, in bottom, tiIsTop, wi, uc, u, Flip(mode),
                                                 BxDFReflTransFlags.All, out Vector3f wisWi, out bool wisRefl) ||
                    wisWi.z == 0 || wisRefl)
                    continue;

                if (enterSpec)
                    pdfSum += InterfacePDF(in top, in bottom, tiIsTop, -wosWi, wi, mode);
                else if (otherSpec)
                    pdfSum += InterfacePDF(in top, in bottom, toIsTop, wo, -wisWi, mode);
                else
                    pdfSum += (InterfacePDF(in top, in bottom, toIsTop, wo, -wisWi, mode) +
                               InterfacePDF(in top, in bottom, tiIsTop, -wosWi, wi, mode)) * (Float)0.5;
            }
        }
        return Lerp(0.9f, Inv4Pi, pdfSum / nSamples);
    }

    // Fused f() + PDF() for LayeredBxDF.
    // - Fast-exits opaque-bottom back-side queries (!sameHemi && !transmissive).
    // - Fuses entrance interface reflection (deterministic) via InterfaceFAndPDF.
    // - For smooth dielectric coats (sameHemi && specular entrance), reuses deterministic Snell
    //   refractions wos/wis and fuses depth==0 bottom interface f+PDF with zero PDF RNG overhead.
    // - For rough coats, keeps an independent RNG for the stochastic PDF estimate to avoid MIS correlation bias.
    public static SampledSpectrum f_and_pdf<TTop, TBottom>(
        in TTop top, in TBottom bottom, Float thickness,
        in SampledSpectrum albedo, Float g, int maxDepth, int nSamples,
        bool twoSided, Vector3f wo, Vector3f wi, TransportMode mode,
        out Float pdf, BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
        where TTop : struct, IBxDFCore
        where TBottom : struct, IBxDFCore
    {
        CHECK(sampleFlags == BxDFReflTransFlags.All);
        if (twoSided && wo.z < 0)
        {
            wo = -wo;
            wi = -wi;
        }

        bool enteredTop = twoSided || wo.z > 0;
        bool enterIsTop = enteredTop;
        bool sameHemi = SameHemisphere(wo, wi);
        bool exitIsBottom = sameHemi ^ enteredTop;
        bool exitIsTop = !exitIsBottom;
        bool nonExitIsTop = exitIsBottom;
        Float exitZ = exitIsBottom ? 0 : thickness;
        BxDFFlags enterFlags = InterfaceFlags(in top, in bottom, enterIsTop);
        BxDFFlags exitFlags = sameHemi ? enterFlags : InterfaceFlags(in top, in bottom, exitIsTop);
        if (!sameHemi && (!IsTransmissive(enterFlags) || !IsTransmissive(exitFlags)))
        {
            pdf = Lerp(0.9f, Inv4Pi, 0);
            return default;
        }

        BxDFFlags nonExitFlags = InterfaceFlags(in top, in bottom, nonExitIsTop);
        bool enterPureSpecular = IsSpecular(enterFlags) && !IsNonSpecular(enterFlags);
        bool exitSpecular = IsSpecular(exitFlags);
        bool nonExitSpecular = IsSpecular(nonExitFlags);
        bool hasAlbedo = albedo.IsNonZero();

        // Fast path: smooth specular coat with reflection query (e.g., car paint, varnished wood).
        // Entrance reflection is zero, and transmission through the smooth coat is 100% deterministic.
        if (sameHemi && enterPureSpecular)
        {
            BSDFSample? owos = InterfaceSampleF(in top, in bottom, enterIsTop, wo, 0, default, mode,
                                                BxDFReflTransFlags.Transmission);
            if (owos is not { } wos || !wos.f || wos.pdf == 0 || wos.wi.z == 0)
            {
                pdf = Lerp(0.9f, Inv4Pi, 0);
                return default;
            }
            BSDFSample? owis = InterfaceSampleF(in top, in bottom, exitIsTop, wi, 0, default, Flip(mode),
                                                BxDFReflTransFlags.Transmission);
            if (owis is not { } wis || !wis.f || wis.pdf == 0 || wis.wi.z == 0)
            {
                pdf = Lerp(0.9f, Inv4Pi, 0);
                return default;
            }

            SampledSpectrum fAcc = new(0f);
            SampledSpectrum betaInit = wos.f * AbsCosTheta(wos.wi) / wos.pdf;
            Float trWis = Tr(thickness, wis.wi);
            SampledSpectrum wisTerm = AbsCosTheta(wis.wi) * trWis * wis.f / wis.pdf;
            Float nonExitZ = exitIsBottom ? thickness : 0;

            if (!hasAlbedo && !nonExitSpecular)
            {
                SampledSpectrum fNonExit0 = InterfaceFAndPDF(in top, in bottom, nonExitIsTop, -wos.wi, -wis.wi,
                                                             mode, out Float nonExitPdf);
                pdf = Lerp(0.9f, Inv4Pi, nonExitPdf);

                if (maxDepth <= 0)
                    return default;

                SampledSpectrum beta0 = betaInit * Tr(thickness, wos.wi);
                fAcc = nSamples * (beta0 * fNonExit0 * wisTerm);

                if (maxDepth > 1)
                {
                    RNG rng = new(Hash(GetOptions().seed, wo), Hash(wi));
                    for (int s = 0; s < nSamples; ++s)
                    {
                        Float uc0 = R(ref rng);
                        Point2f u0 = R2Paren(ref rng);
                        BSDFSample? obs0 = InterfaceSampleF(in top, in bottom, nonExitIsTop, -wos.wi, uc0, u0, mode,
                                                            BxDFReflTransFlags.Reflection);
                        if (obs0 is not { } bs0 || !bs0.f || bs0.pdf == 0 || bs0.wi.z == 0)
                            continue;
                        SampledSpectrum beta = beta0 * bs0.f * AbsCosTheta(bs0.wi) / bs0.pdf;
                        Float z = nonExitZ;
                        Vector3f w = bs0.wi;

                        for (int depth = 1; depth < maxDepth; ++depth)
                        {
                            if (depth > 3)
                            {
                                Float maxBeta = beta.MaxComponentValue();
                                if (maxBeta < 0.25f)
                                {
                                    Float q = FMath.Max(0, 1 - maxBeta);
                                    if (R(ref rng) < q)
                                        break;
                                    beta /= 1 - q;
                                }
                            }

                            z = (z == thickness) ? 0 : thickness;
                            beta *= Tr(thickness, w);

                            if (z == exitZ)
                            {
                                Float uc2 = R(ref rng);
                                BSDFSample? obs = InterfaceSampleF(in top, in bottom, exitIsTop, -w, uc2, R2Paren(ref rng),
                                                                   mode, BxDFReflTransFlags.Reflection);
                                if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                                    break;
                                beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                                w = bs.wi;
                            }
                            else
                            {
                                fAcc += beta * InterfaceF(in top, in bottom, nonExitIsTop, -w, -wis.wi, mode) * wisTerm;
                                Float uc2 = R(ref rng);
                                BSDFSample? obs = InterfaceSampleF(in top, in bottom, nonExitIsTop, -w, uc2, R2Paren(ref rng),
                                                                   mode, BxDFReflTransFlags.Reflection);
                                if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                                    break;
                                beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                                w = bs.wi;
                            }
                        }
                    }
                }
                return fAcc / nSamples;
            }

            // Smooth coat with participating medium (hasAlbedo) or specular bottom
            Float bottomPdf = nonExitSpecular ? 0 : InterfacePDF(in top, in bottom, nonExitIsTop, -wos.wi, -wis.wi, mode);
            pdf = Lerp(0.9f, Inv4Pi, bottomPdf);

            RNG rngSmooth = new(Hash(GetOptions().seed, wo), Hash(wi));
            for (int s = 0; s < nSamples; ++s)
            {
                SampledSpectrum beta = betaInit;
                Float z = enteredTop ? thickness : 0;
                Vector3f w = wos.wi;

                for (int depth = 0; depth < maxDepth; ++depth)
                {
                    if (depth > 3)
                    {
                        Float maxBeta = beta.MaxComponentValue();
                        if (maxBeta < 0.25f)
                        {
                            Float q = FMath.Max(0, 1 - maxBeta);
                            if (R(ref rngSmooth) < q)
                                break;
                            beta /= 1 - q;
                        }
                    }

                    if (!hasAlbedo)
                    {
                        z = (z == thickness) ? 0 : thickness;
                        beta *= Tr(thickness, w);
                    }
                    else
                    {
                        Float sigma_t = 1;
                        Float dz = SampleExponential(R(ref rngSmooth), sigma_t / FMath.Abs(w.z));
                        Float zp = w.z > 0 ? (z + dz) : (z - dz);
                        if (z == zp)
                            continue;
                        if (0 < zp && zp < thickness)
                        {
                            Float hgVal = HenyeyGreenstein(Dot(-w, -wis.wi), g);
                            fAcc += beta * albedo * hgVal * Tr(zp - exitZ, wis.wi) * wis.f / wis.pdf;

                            Point2f u = R2Brace(ref rngSmooth);
                            Vector3f psWi = SampleHenyeyGreensteinFast(-w, g, u, out Float psPdf);
                            if (psPdf == 0 || psWi.z == 0)
                                continue;
                            beta *= albedo;
                            w = psWi;
                            z = zp;
                            continue;
                        }
                        z = Clamp(zp, (Float)0, thickness);
                    }

                    if (z == exitZ)
                    {
                        Float uc2 = R(ref rngSmooth);
                        BSDFSample? obs = InterfaceSampleF(in top, in bottom, exitIsTop, -w, uc2, R2Paren(ref rngSmooth),
                                                           mode, BxDFReflTransFlags.Reflection);
                        if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                            break;
                        beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                        w = bs.wi;
                    }
                    else
                    {
                        if (!nonExitSpecular)
                            fAcc += beta * InterfaceF(in top, in bottom, nonExitIsTop, -w, -wis.wi, mode) * wisTerm;
                        Float uc2 = R(ref rngSmooth);
                        BSDFSample? obs = InterfaceSampleF(in top, in bottom, nonExitIsTop, -w, uc2, R2Paren(ref rngSmooth),
                                                           mode, BxDFReflTransFlags.Reflection);
                        if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                            break;
                        beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                        w = bs.wi;
                    }
                }
            }
            return fAcc / nSamples;
        }

        // General path (rough coat or transmission through two-sided transmissive layers):
        // Fuse entrance reflection f+PDF, run f() walk, then run independent-RNG 1-bounce PDF loop.
        SampledSpectrum fVal = new(0f);
        Float pdfSum = 0;
        if (sameHemi)
        {
            SampledSpectrum fEnter = InterfaceFAndPDF(in top, in bottom, enterIsTop, wo, wi, mode,
                                                      out Float enterReflPdf, BxDFReflTransFlags.Reflection);
            fVal = nSamples * fEnter;
            pdfSum = nSamples * enterReflPdf;
        }

        RNG rngF = new(Hash(GetOptions().seed, wo), Hash(wi));
        for (int s = 0; s < nSamples; ++s)
        {
            Float uc = R(ref rngF);
            BSDFSample? owos = InterfaceSampleF(in top, in bottom, enterIsTop, wo, uc, R2Paren(ref rngF), mode,
                                                BxDFReflTransFlags.Transmission);
            if (owos is not { } wos || !wos.f || wos.pdf == 0 || wos.wi.z == 0)
                continue;

            uc = R(ref rngF);
            BSDFSample? owis = InterfaceSampleF(in top, in bottom, exitIsTop, wi, uc, R2Paren(ref rngF), Flip(mode),
                                                BxDFReflTransFlags.Transmission);
            if (owis is not { } wis || !wis.f || wis.pdf == 0 || wis.wi.z == 0)
                continue;

            SampledSpectrum beta = wos.f * AbsCosTheta(wos.wi) / wos.pdf;
            Float z = enteredTop ? thickness : 0;
            Vector3f w = wos.wi;

            for (int depth = 0; depth < maxDepth; ++depth)
            {
                if (depth > 3)
                {
                    Float maxBeta = beta.MaxComponentValue();
                    if (maxBeta < 0.25f)
                    {
                        Float q = FMath.Max(0, 1 - maxBeta);
                        if (R(ref rngF) < q)
                            break;
                        beta /= 1 - q;
                    }
                }

                if (!hasAlbedo)
                {
                    z = (z == thickness) ? 0 : thickness;
                    beta *= Tr(thickness, w);
                }
                else
                {
                    Float sigma_t = 1;
                    Float dz = SampleExponential(R(ref rngF), sigma_t / FMath.Abs(w.z));
                    Float zp = w.z > 0 ? (z + dz) : (z - dz);
                    if (z == zp)
                        continue;
                    if (0 < zp && zp < thickness)
                    {
                        Float wt = 1;
                        Float hgVal = HenyeyGreenstein(Dot(-w, -wis.wi), g);
                        if (!exitSpecular)
                            wt = PowerHeuristic(1, wis.pdf, 1, hgVal);
                        fVal += beta * albedo * hgVal * wt * Tr(zp - exitZ, wis.wi) * wis.f / wis.pdf;

                        Point2f u = R2Brace(ref rngF);
                        Vector3f psWi = SampleHenyeyGreensteinFast(-w, g, u, out Float psPdf);
                        if (psPdf == 0 || psWi.z == 0)
                            continue;
                        beta *= albedo;
                        w = psWi;
                        z = zp;

                        if (((z < exitZ && w.z > 0) || (z > exitZ && w.z < 0)) && !exitSpecular)
                        {
                            SampledSpectrum fExit = InterfaceF(in top, in bottom, exitIsTop, -w, wi, mode);
                            if (fExit)
                            {
                                Float exitPDF = InterfacePDF(in top, in bottom, exitIsTop, wi, -w, Flip(mode),
                                                             BxDFReflTransFlags.Transmission);
                                Float wt2 = PowerHeuristic(1, psPdf, 1, exitPDF);
                                fVal += beta * Tr(zp - exitZ, psWi) * fExit * wt2;
                            }
                        }

                        continue;
                    }
                    z = Clamp(zp, (Float)0, thickness);
                }

                if (z == exitZ)
                {
                    Float uc2 = R(ref rngF);
                    BSDFSample? obs = InterfaceSampleF(in top, in bottom, exitIsTop, -w, uc2, R2Paren(ref rngF), mode,
                                                       BxDFReflTransFlags.Reflection);
                    if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                        break;
                    beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                    w = bs.wi;
                }
                else
                {
                    if (!nonExitSpecular)
                    {
                        Float wt = 1;
                        SampledSpectrum fNonExit;
                        if (!exitSpecular)
                        {
                            fNonExit = InterfaceFAndPDF(in top, in bottom, nonExitIsTop, -w, -wis.wi, mode, out Float nonExitPdf);
                            wt = PowerHeuristic(1, wis.pdf, 1, nonExitPdf);
                        }
                        else
                        {
                            fNonExit = InterfaceF(in top, in bottom, nonExitIsTop, -w, -wis.wi, mode);
                        }
                        fVal += beta * fNonExit * AbsCosTheta(wis.wi) * wt * Tr(thickness, wis.wi) * wis.f / wis.pdf;
                    }

                    Float uc2 = R(ref rngF);
                    Point2f u = R2Paren(ref rngF);
                    BSDFSample? obs = InterfaceSampleF(in top, in bottom, nonExitIsTop, -w, uc2, u, mode,
                                                       BxDFReflTransFlags.Reflection);
                    if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
                        break;
                    beta *= bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                    w = bs.wi;

                    if (!exitSpecular)
                    {
                        SampledSpectrum fExit = InterfaceF(in top, in bottom, exitIsTop, -w, wi, mode);
                        if (fExit)
                        {
                            Float wt = 1;
                            if (!nonExitSpecular)
                            {
                                Float exitPDF = InterfacePDF(in top, in bottom, exitIsTop, wi, -w, Flip(mode),
                                                             BxDFReflTransFlags.Transmission);
                                wt = PowerHeuristic(1, bs.pdf, 1, exitPDF);
                            }
                            fVal += beta * Tr(thickness, bs.wi) * fExit * wt;
                        }
                    }
                }
            }
        }

        // Independent-RNG 1-bounce PDF estimate (matches LayeredBxDFHelper.PDF, avoiding duplicate entrance reflection)
        RNG rngP = new(Hash(GetOptions().seed, wi), Hash(wo));
        bool enterNonSpecP = IsNonSpecular(enterFlags);
        bool nonExitNonSpecP = IsNonSpecular(nonExitFlags);
        bool enterSpecP = IsSpecular(enterFlags);
        for (int s = 0; s < nSamples; ++s)
        {
            if (sameHemi)
            {
                bool tIsTop = enteredTop;
                bool rIsTop = !enteredTop;
                BxDFReflTransFlags trans = BxDFReflTransFlags.Transmission;
                Point2f uo = R2Brace(ref rngP);
                Float uco = R(ref rngP);
                bool hasWos = InterfaceTrySampleDirection(in top, in bottom, tIsTop, wo, uco, uo, mode, trans,
                                                          out Vector3f wosWi, out _);
                Point2f ui = R2Brace(ref rngP);
                Float uci = R(ref rngP);
                Float wisPdf = 0;
                bool hasWis = (enterNonSpecP && nonExitNonSpecP)
                    ? InterfaceTrySampleDirectionPdf(in top, in bottom, tIsTop, wi, uci, ui, Flip(mode), trans,
                                                     out Vector3f wisWi, out wisPdf)
                    : InterfaceTrySampleDirection(in top, in bottom, tIsTop, wi, uci, ui, Flip(mode), trans,
                                                  out wisWi, out _);

                if (hasWos && hasWis)
                {
                    if (!enterNonSpecP)
                        pdfSum += InterfacePDF(in top, in bottom, rIsTop, -wosWi, -wisWi, mode);
                    else
                    {
                        Point2f ur = R2Brace(ref rngP);
                        Float ucr = R(ref rngP);
                        if (!nonExitNonSpecP)
                        {
                            if (InterfaceTrySampleDirection(in top, in bottom, rIsTop, -wosWi, ucr, ur, mode,
                                                            BxDFReflTransFlags.All, out Vector3f rsWi, out _))
                                pdfSum += InterfacePDF(in top, in bottom, tIsTop, -rsWi, wi, mode);
                        }
                        else
                        {
                            if (InterfaceTrySampleDirectionPdf(in top, in bottom, rIsTop, -wosWi, ucr, ur, mode,
                                                               BxDFReflTransFlags.All, out Vector3f rsWi, out Float rsPdf))
                            {
                                Float rPDF = InterfacePDF(in top, in bottom, rIsTop, -wosWi, -wisWi, mode);
                                Float wt = PowerHeuristic(1, wisPdf, 1, rPDF);
                                pdfSum += wt * rPDF;

                                Float tPDF = InterfacePDF(in top, in bottom, tIsTop, -rsWi, wi, mode);
                                wt = PowerHeuristic(1, rsPdf, 1, tPDF);
                                pdfSum += wt * tPDF;
                            }
                        }
                    }
                }
            }
            else
            {
                bool toIsTop = enteredTop;
                bool tiIsTop = !enteredTop;

                Float uc = R(ref rngP);
                Point2f u = R2Paren(ref rngP);
                if (!InterfaceTrySampleDirection(in top, in bottom, toIsTop, wo, uc, u, mode,
                                                 BxDFReflTransFlags.All, out Vector3f wosWi, out bool wosRefl) ||
                    wosWi.z == 0 || wosRefl)
                    continue;

                uc = R(ref rngP);
                u = R2Paren(ref rngP);
                if (!InterfaceTrySampleDirection(in top, in bottom, tiIsTop, wi, uc, u, Flip(mode),
                                                 BxDFReflTransFlags.All, out Vector3f wisWi, out bool wisRefl) ||
                    wisWi.z == 0 || wisRefl)
                    continue;

                if (enterSpecP)
                    pdfSum += InterfacePDF(in top, in bottom, tiIsTop, -wosWi, wi, mode);
                else if (exitSpecular)
                    pdfSum += InterfacePDF(in top, in bottom, toIsTop, wo, -wisWi, mode);
                else
                    pdfSum += (InterfacePDF(in top, in bottom, toIsTop, wo, -wisWi, mode) +
                               InterfacePDF(in top, in bottom, tiIsTop, -wosWi, wi, mode)) * (Float)0.5;
            }
        }
        pdf = Lerp(0.9f, Inv4Pi, pdfSum / nSamples);
        return fVal / nSamples;
    }
}

public abstract class LayeredBxDF<TopBxDF, BottomBxDF> : BxDF
    where TopBxDF : struct, IBxDFCore
    where BottomBxDF : struct, IBxDFCore
{
    // (pbrt's twoSided template parameter)
    private readonly bool twoSided;

    // LayeredBxDF Private Members (value-embedded so LayeredBxDF allocates once and devirtualizes calls)
    private TopBxDF top;
    private BottomBxDF bottom;
    private readonly Float thickness, g;
    private readonly SampledSpectrum albedo;
    private readonly int maxDepth, nSamples;

    // LayeredBxDF Public Methods
    protected LayeredBxDF(in TopBxDF top, in BottomBxDF bottom, Float thickness, in SampledSpectrum albedo, Float g,
                          int maxDepth, int nSamples, bool twoSided)
    {
        this.top = top;
        this.bottom = bottom;
        this.thickness = FMath.Max(thickness, FloatMin);
        this.g = g;
        this.albedo = albedo;
        this.maxDepth = maxDepth;
        this.nSamples = nSamples;
        this.twoSided = twoSided;
    }

    public override string ToString() =>
        $"[ LayeredBxDF top: {top} bottom: {bottom} thickness: {FloatToString(thickness)} albedo: {albedo} " +
        $"g: {FloatToString(g)} ]";

    public override void Regularize()
    {
        top.Regularize();
        bottom.Regularize();
    }

    public override BxDFFlags Flags() => LayeredBxDFHelper.Flags(in top, in bottom, in albedo);

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) =>
        LayeredBxDFHelper.f(in top, in bottom, thickness, in albedo, g, maxDepth, nSamples, twoSided, wo, wi, mode);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        LayeredBxDFHelper.f_and_pdf(in top, in bottom, thickness, in albedo, g, maxDepth, nSamples, twoSided,
                                    wo, wi, mode, out pdf, sampleFlags);

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        LayeredBxDFHelper.Sample_f(in top, in bottom, thickness, in albedo, g, maxDepth, twoSided, wo, uc, u, mode, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        LayeredBxDFHelper.PDF(in top, in bottom, nSamples, twoSided, wo, wi, mode, sampleFlags);
}

// CoatedDiffuseBxDF Definition
public sealed class CoatedDiffuseBxDF : LayeredBxDF<DielectricBxDFCore, DiffuseBxDFCore>
{
    // CoatedDiffuseBxDF Public Methods
    public CoatedDiffuseBxDF(in DielectricBxDFCore top, in DiffuseBxDFCore bottom, Float thickness,
                             in SampledSpectrum albedo, Float g, int maxDepth, int nSamples)
        : base(in top, in bottom, thickness, in albedo, g, maxDepth, nSamples, true) { }

    public CoatedDiffuseBxDF(DielectricBxDF top, DiffuseBxDF bottom, Float thickness, in SampledSpectrum albedo,
                             Float g, int maxDepth, int nSamples)
        : base(in top.core, in bottom.core, thickness, in albedo, g, maxDepth, nSamples, true) { }

    public static string Name() => "CoatedDiffuseBxDF";
}

// CoatedConductorBxDF Definition
public sealed class CoatedConductorBxDF : LayeredBxDF<DielectricBxDFCore, ConductorBxDFCore>
{
    // CoatedConductorBxDF Public Methods
    public static string Name() => "CoatedConductorBxDF";

    public CoatedConductorBxDF(in DielectricBxDFCore top, in ConductorBxDFCore bottom, Float thickness,
                               in SampledSpectrum albedo, Float g, int maxDepth, int nSamples)
        : base(in top, in bottom, thickness, in albedo, g, maxDepth, nSamples, true) { }

    public CoatedConductorBxDF(DielectricBxDF top, ConductorBxDF bottom, Float thickness, in SampledSpectrum albedo,
                               Float g, int maxDepth, int nSamples)
        : base(in top.core, in bottom.core, thickness, in albedo, g, maxDepth, nSamples, true) { }
}

// Precomputed roughness/scale-tilt parameters for HairBxDF (shared across all bounces of a HairMaterial
// when beta_m/beta_n/alpha are constant textures, eliminating per-bounce Pow/Sin/Log/Sinh/Exp).
internal sealed class HairPrecomputedParams
{
    public const int pMax = 3;

    public readonly Float beta_m, beta_n, alpha;
    public readonly Float v0, v1, v2, v3;
    public readonly Float invV0, invV1, invV2, invV3;
    public readonly Float mpConst0, mpConst1, mpConst2, mpConst3;
    public readonly Float expNeg2InvV0, expNeg2InvV1, expNeg2InvV2, expNeg2InvV3;
    public readonly Float s, invS, invSLogisticNorm, cdfNegPi, cdfPosPi;
    public readonly Float sin2kAlpha0, sin2kAlpha1, sin2kAlpha2;
    public readonly Float cos2kAlpha0, cos2kAlpha1, cos2kAlpha2;
    public readonly Float invSigmaADenom;
#if !PBRT_FLOAT_AS_DOUBLE
    private readonly Vector128<float> invVVec, mpConstVec, smallVMask;
    private readonly Vector128<float> cos2kVec, sin2kVec;
    private readonly Vector128<float> invSVec, invSLogisticNormVec;
    private readonly bool allLargeV;
#endif

    public HairPrecomputedParams(Float beta_m, Float beta_n, Float alpha)
    {
        CHECK(beta_m >= 0 && beta_m <= 1);
        CHECK(beta_n >= 0 && beta_n <= 1);
        this.beta_m = beta_m;
        this.beta_n = beta_n;
        this.alpha = alpha;

        v0 = Sqr(0.726f * beta_m + 0.812f * Sqr(beta_m) + 3.7f * Pow(beta_m, 20));
        v1 = (Float)(0.25 * v0);
        v2 = 4 * v0;
        v3 = v2;

        invV0 = 1 / v0;
        invV1 = 1 / v1;
        invV2 = 1 / v2;
        invV3 = invV2;

        mpConst0 = ComputeMpConst(v0, invV0);
        mpConst1 = ComputeMpConst(v1, invV1);
        mpConst2 = ComputeMpConst(v2, invV2);
        mpConst3 = mpConst2;

        expNeg2InvV0 = FastExp((float)(-2 * invV0));
        expNeg2InvV1 = FastExp((float)(-2 * invV1));
        expNeg2InvV2 = FastExp((float)(-2 * invV2));
        expNeg2InvV3 = expNeg2InvV2;

        const Float SqrtPiOver8 = 0.626657069f;
        s = SqrtPiOver8 * (0.265f * beta_n + 1.194f * Sqr(beta_n) + 5.372f * Pow(beta_n, 22));
        DCHECK(!IsNaN(s));
        invS = 1 / s;
        cdfNegPi = LogisticCDF(-Pi, s);
        cdfPosPi = LogisticCDF(Pi, s);
        invSLogisticNorm = invS / (cdfPosPi - cdfNegPi);

        sin2kAlpha0 = FMath.Sin(Radians(alpha));
        cos2kAlpha0 = SafeSqrt(1 - Sqr(sin2kAlpha0));
        sin2kAlpha1 = 2 * cos2kAlpha0 * sin2kAlpha0;
        cos2kAlpha1 = Sqr(cos2kAlpha0) - Sqr(sin2kAlpha0);
        sin2kAlpha2 = 2 * cos2kAlpha1 * sin2kAlpha1;
        cos2kAlpha2 = Sqr(cos2kAlpha1) - Sqr(sin2kAlpha1);

        Float sigmaADenom = 5.969f - 0.215f * beta_n + 2.532f * Sqr(beta_n) -
                            10.73f * Pow(beta_n, 3) + 5.574f * Pow(beta_n, 4) +
                            0.245f * Pow(beta_n, 5);
        invSigmaADenom = 1 / sigmaADenom;

#if !PBRT_FLOAT_AS_DOUBLE
        invVVec = Vector128.Create(invV0, invV1, invV2, invV3);
        mpConstVec = Vector128.Create(mpConst0, mpConst1, mpConst2, mpConst3);
        smallVMask = Vector128.LessThanOrEqual(Vector128.Create(v0, v1, v2, v3), Vector128.Create(0.1f));
        allLargeV = v0 > 0.1f && v1 > 0.1f && v2 > 0.1f && v3 > 0.1f;
        cos2kVec = Vector128.Create(cos2kAlpha1, cos2kAlpha0, cos2kAlpha2, 1f);
        sin2kVec = Vector128.Create(-sin2kAlpha1, sin2kAlpha0, sin2kAlpha2, 0f);
        invSVec = Vector128.Create(invS);
        invSLogisticNormVec = Vector128.Create(invSLogisticNorm);
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public SampledSpectrum SigmaAFromReflectance(in SampledSpectrum c)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> scaled = SimdLog4(c.v) * Vector128.Create(invSigmaADenom);
        return new SampledSpectrum(scaled * scaled);
#else
        SampledSpectrum sigma_a = default;
        for (int i = 0; i < NSpectrumSamples; ++i)
            sigma_a[i] = Sqr(FMath.Log(c[i]) * invSigmaADenom);
        return sigma_a;
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float ComputeMpConst(Float v, Float invV) =>
        (v <= (Float)0.1)
            ? (-invV + 0.6931f + FMath.Log((Float)0.5 * invV))
            : (1 / (FMath.Sinh(invV) * 2 * v));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float ComputeDeltaPhi(Vector3f wo, Vector3f wi)
    {
        Float sinPhi = wi.z * wo.y - wi.y * wo.z;
        Float cosPhi = wi.y * wo.y + wi.z * wo.z;
        return (sinPhi != 0 || cosPhi != 0)
            ? FMath.Atan2(sinPhi, cosPhi)
            : (FMath.Atan2(wi.z, wi.y) - FMath.Atan2(wo.z, wo.y));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float Phi(int p, Float gamma_o, Float gamma_t) => 2 * p * gamma_t - 2 * gamma_o + p * Pi;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float SampleTrimmedLogisticPi(Float u)
    {
        u = Lerp(u, cdfNegPi, cdfPosPi);
        Float x = -s * FMath.Log(1 / u - 1);
        DCHECK(!IsNaN(x));
        return Clamp(x, -Pi, Pi);
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<float> I0_4(Vector128<float> x)
    {
        Vector128<float> x2 = x * x;
        Vector128<float> val = Vector128.Create((float)(1.0 / 34519618525593600.0));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 106542032486400.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 416179814400.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 2123366400.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 14745600.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 147456.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 2304.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 64.0)));
        val = SimdFma(x2, val, Vector128.Create((float)(1.0 / 4.0)));
        val = SimdFma(x2, val, Vector128.Create(1.0f));
        return val;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void ComputeAp4(float cosTheta_o, float eta, float cosGamma_o, Vector128<float> T,
                                   out Vector128<float> ap0, out Vector128<float> ap1,
                                   out Vector128<float> ap2, out Vector128<float> ap3)
    {
        float f = FrDielectric(cosTheta_o * cosGamma_o, eta);
        Vector128<float> fVec = Vector128.Create(f);
        ap0 = fVec;
        float omf = 1f - f;
        ap1 = Vector128.Create(omf * omf) * T;
        Vector128<float> tf = T * fVec;
        ap2 = ap1 * tf;
        Vector128<float> oneMinusTf = Vector128.Create(1f) - tf;
        ap3 = Vector128.ConditionalSelect(
            Vector128.GreaterThan(oneMinusTf, Vector128<float>.Zero),
            (ap2 * tf) / oneMinusTf,
            Vector128<float>.Zero);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Vector128<float> EvalWeights4(float cosTheta_i, float sinTheta_i,
                                          Vector128<float> cVec, Vector128<float> sVec,
                                          float phi, float gamma_o, float gamma_t)
    {
        Vector128<float> a = (Vector128.Create(cosTheta_i) * cVec) * invVVec;
        Vector128<float> b = (Vector128.Create(sinTheta_i) * sVec) * invVVec;
        Vector128<float> mp;
        if (allLargeV)
        {
            mp = SimdFastExp4(-b) * (I0_4(a) * mpConstVec);
        }
        else
        {
            Vector128<float> twelve = Vector128.Create(12f);
            Vector128<float> maskGt12 = Vector128.GreaterThan(a, twelve);
            Vector128<float> aSmall = SimdMin(a, twelve);
            Vector128<float> aLarge = SimdMax(a, twelve);
            Vector128<float> i0Val = I0_4(aSmall);
            Vector128<float> logArg = Vector128.ConditionalSelect(maskGt12, aLarge, i0Val);
            Vector128<float> logVal = SimdLog4(logArg);
            // For a > 12: a + 0.5 * (-ln(2*pi) - ln(a) + 1 / (8*a))
            Vector128<float> largeLogI0 = SimdFma(
                Vector128.Create(0.5f),
                (Vector128.Create(-1.8378770664093453f) - logVal) + Vector128.Create(0.125f) / aLarge,
                aLarge);
            Vector128<float> logI0 = Vector128.ConditionalSelect(maskGt12, largeLogI0, logVal);

            Vector128<float> expArg = Vector128.ConditionalSelect(smallVMask, (logI0 - b) + mpConstVec, -b);
            Vector128<float> mult = Vector128.ConditionalSelect(smallVMask, Vector128.Create(1f), i0Val * mpConstVec);
            mp = SimdFastExp4(expArg) * mult;
        }

        Vector128<float> dphi = Vector128.Create(phi + 2f * gamma_o) -
                                Vector128.Create(0f, 1f, 2f, 0f) * Vector128.Create(2f * gamma_t + Pi);
        dphi = SimdFma(Vector128.Round(dphi * Vector128.Create(Inv2Pi)), Vector128.Create(-2f * Pi), dphi);
        Vector128<float> e = SimdExp4(-Vector128.Abs(dphi) * invSVec);
        Vector128<float> onePlusE = Vector128.Create(1f) + e;
        Vector128<float> np = (e * invSLogisticNormVec) / (onePlusE * onePlusE);
        np = np.WithElement(3, Inv2Pi);

        return mp * np;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<float> CombineAp4(Vector128<float> wVec,
                                               Vector128<float> ap0, Vector128<float> ap1,
                                               Vector128<float> ap2, Vector128<float> ap3)
    {
        Vector128<float> w0, w1, w2, w3;
        if (Sse.IsSupported)
        {
            w0 = Sse.Shuffle(wVec, wVec, 0x00);
            w1 = Sse.Shuffle(wVec, wVec, 0x55);
            w2 = Sse.Shuffle(wVec, wVec, 0xAA);
            w3 = Sse.Shuffle(wVec, wVec, 0xFF);
        }
        else
        {
            w0 = Vector128.Create(wVec.GetElement(0));
            w1 = Vector128.Create(wVec.GetElement(1));
            w2 = Vector128.Create(wVec.GetElement(2));
            w3 = Vector128.Create(wVec.GetElement(3));
        }
        Vector128<float> sum = w0 * ap0;
        sum = SimdFma(w1, ap1, sum);
        sum = SimdFma(w2, ap2, sum);
        sum = SimdFma(w3, ap3, sum);
        return sum;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<float> ComputeApSums4(Vector128<float> ap0, Vector128<float> ap1,
                                                   Vector128<float> ap2, Vector128<float> ap3)
    {
        if (Sse3.IsSupported)
        {
            Vector128<float> s01 = Sse3.HorizontalAdd(ap0, ap1);
            Vector128<float> s23 = Sse3.HorizontalAdd(ap2, ap3);
            return Sse3.HorizontalAdd(s01, s23);
        }
        return Vector128.Create(Vector128.Sum(ap0), Vector128.Sum(ap1),
                                Vector128.Sum(ap2), Vector128.Sum(ap3));
    }
#else
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float MpFast(Float v, Float iv, Float mpC, Float cosTheta_i, Float cosTheta_o,
                                Float sinTheta_i, Float sinTheta_o)
    {
        Float a = cosTheta_i * cosTheta_o * iv;
        Float b = sinTheta_i * sinTheta_o * iv;
        Float mp = (v <= (Float)0.1)
            ? FastExp((float)(LogI0(a) - b + mpC))
            : (FastExp((float)-b) * I0(a) * mpC);
        DCHECK(!IsInf(mp) && !IsNaN(mp));
        return mp;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float NpFast(Float phi, int p, Float gamma_o, Float gamma_t)
    {
        Float dphi = phi - Phi(p, gamma_o, gamma_t);
        while (dphi > Pi)
            dphi -= 2 * Pi;
        while (dphi < -Pi)
            dphi += 2 * Pi;
        Float e = FMath.Exp(-FMath.Abs(dphi) * invS);
        return e * invSLogisticNorm / Sqr(1 + e);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void ComputeAp(Float cosTheta_o, Float eta, Float cosGamma_o, in SampledSpectrum T,
                                  out SampledSpectrum ap0, out SampledSpectrum ap1,
                                  out SampledSpectrum ap2, out SampledSpectrum ap3)
    {
        Float cosTheta = cosTheta_o * cosGamma_o;
        Float f = FrDielectric(cosTheta, eta);
        ap0 = new SampledSpectrum(f);
        ap1 = Sqr(1 - f) * T;
        SampledSpectrum tf = T * f;
        ap2 = ap1 * tf;
        SampledSpectrum oneMinusTf = 1 - tf;
        ap3 = oneMinusTf.IsNonZero() ? (ap2 * tf / oneMinusTf) : default;
    }
#endif

    public SampledSpectrum EvalF(Float h, Float eta, Float gamma_o, Float cosGamma_o, in SampledSpectrum sigma_a,
                                 Vector3f wo, Vector3f wi)
    {
        Float sinTheta_o = wo.x;
        Float cosTheta_o = SafeSqrt(1 - Sqr(sinTheta_o));
        Float sinTheta_i = wi.x;
        Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));
        Float phi = ComputeDeltaPhi(wo, wi);

        Float sinTheta_t = sinTheta_o / eta;
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta_t));

        Float etap = SafeSqrt(Sqr(eta) - Sqr(sinTheta_o)) / cosTheta_o;
        Float sinGamma_t = h / etap;
        Float cosGamma_t = SafeSqrt(1 - Sqr(sinGamma_t));
        Float gamma_t = SafeASin(sinGamma_t);

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> T = SimdExp4(-sigma_a.v * Vector128.Create(2f * cosGamma_t / cosTheta_t));
        ComputeAp4(cosTheta_o, eta, cosGamma_o, T, out Vector128<float> ap0, out Vector128<float> ap1,
                   out Vector128<float> ap2, out Vector128<float> ap3);

        Vector128<float> vSinO = Vector128.Create(sinTheta_o);
        Vector128<float> vCosO = Vector128.Create(cosTheta_o);
        Vector128<float> sVec = SimdFma(vSinO, cos2kVec, vCosO * sin2kVec);
        Vector128<float> cVec = Vector128.Abs(SimdFma(vCosO, cos2kVec, -vSinO * sin2kVec));

        Vector128<float> wVec = EvalWeights4(cosTheta_i, sinTheta_i, cVec, sVec, phi, gamma_o, gamma_t);
        Vector128<float> fsumV = CombineAp4(wVec, ap0, ap1, ap2, ap3);
        float absCosI = AbsCosTheta(wi);
        if (absCosI > 0)
            fsumV /= Vector128.Create(absCosI);
        SampledSpectrum fsum = new(fsumV);
#else
        SampledSpectrum T = Exp(-sigma_a * (2 * cosGamma_t / cosTheta_t));
        ComputeAp(cosTheta_o, eta, cosGamma_o, in T, out SampledSpectrum ap0, out SampledSpectrum ap1,
                  out SampledSpectrum ap2, out SampledSpectrum ap3);

        Float s0 = sinTheta_o * cos2kAlpha1 - cosTheta_o * sin2kAlpha1;
        Float c0 = FMath.Abs(cosTheta_o * cos2kAlpha1 + sinTheta_o * sin2kAlpha1);
        Float s1 = sinTheta_o * cos2kAlpha0 + cosTheta_o * sin2kAlpha0;
        Float c1 = FMath.Abs(cosTheta_o * cos2kAlpha0 - sinTheta_o * sin2kAlpha0);
        Float s2 = sinTheta_o * cos2kAlpha2 + cosTheta_o * sin2kAlpha2;
        Float c2 = FMath.Abs(cosTheta_o * cos2kAlpha2 - sinTheta_o * sin2kAlpha2);

        SampledSpectrum fsum =
            (MpFast(v0, invV0, mpConst0, cosTheta_i, c0, sinTheta_i, s0) * NpFast(phi, 0, gamma_o, gamma_t)) * ap0 +
            (MpFast(v1, invV1, mpConst1, cosTheta_i, c1, sinTheta_i, s1) * NpFast(phi, 1, gamma_o, gamma_t)) * ap1 +
            (MpFast(v2, invV2, mpConst2, cosTheta_i, c2, sinTheta_i, s2) * NpFast(phi, 2, gamma_o, gamma_t)) * ap2 +
            (MpFast(v3, invV3, mpConst3, cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o) * Inv2Pi) * ap3;

        if (AbsCosTheta(wi) > 0)
            fsum /= AbsCosTheta(wi);
#endif
        DCHECK(!IsInf(fsum.Average()) && !IsNaN(fsum.Average()));
        return fsum;
    }

    public SampledSpectrum EvalFAndPDF(Float h, Float eta, Float gamma_o, Float cosGamma_o, in SampledSpectrum sigma_a,
                                       Vector3f wo, Vector3f wi, out Float pdf)
    {
        Float sinTheta_o = wo.x;
        Float cosTheta_o = SafeSqrt(1 - Sqr(sinTheta_o));
        Float sinTheta_i = wi.x;
        Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));
        Float phi = ComputeDeltaPhi(wo, wi);

        Float sinTheta_t = sinTheta_o / eta;
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta_t));

        Float etap = SafeSqrt(Sqr(eta) - Sqr(sinTheta_o)) / cosTheta_o;
        Float sinGamma_t = h / etap;
        Float cosGamma_t = SafeSqrt(1 - Sqr(sinGamma_t));
        Float gamma_t = SafeASin(sinGamma_t);

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> T = SimdExp4(-sigma_a.v * Vector128.Create(2f * cosGamma_t / cosTheta_t));
        ComputeAp4(cosTheta_o, eta, cosGamma_o, T, out Vector128<float> ap0, out Vector128<float> ap1,
                   out Vector128<float> ap2, out Vector128<float> ap3);

        Vector128<float> vSinO = Vector128.Create(sinTheta_o);
        Vector128<float> vCosO = Vector128.Create(cosTheta_o);
        Vector128<float> sVec = SimdFma(vSinO, cos2kVec, vCosO * sin2kVec);
        Vector128<float> cVec = Vector128.Abs(SimdFma(vCosO, cos2kVec, -vSinO * sin2kVec));

        Vector128<float> wVec = EvalWeights4(cosTheta_i, sinTheta_i, cVec, sVec, phi, gamma_o, gamma_t);
        Vector128<float> yVec = ComputeApSums4(ap0, ap1, ap2, ap3);
        pdf = Vector128.Dot(wVec, yVec) / Vector128.Sum(yVec);

        Vector128<float> fsumV = CombineAp4(wVec, ap0, ap1, ap2, ap3);
        float absCosI = AbsCosTheta(wi);
        if (absCosI > 0)
            fsumV /= Vector128.Create(absCosI);
        SampledSpectrum fsum = new(fsumV);
#else
        SampledSpectrum T = Exp(-sigma_a * (2 * cosGamma_t / cosTheta_t));
        ComputeAp(cosTheta_o, eta, cosGamma_o, in T, out SampledSpectrum ap0, out SampledSpectrum ap1,
                  out SampledSpectrum ap2, out SampledSpectrum ap3);

        Float y0 = ap0.Average(), y1 = ap1.Average(), y2 = ap2.Average(), y3 = ap3.Average();
        Float invSumY = 1 / (y0 + y1 + y2 + y3);

        Float s0 = sinTheta_o * cos2kAlpha1 - cosTheta_o * sin2kAlpha1;
        Float c0 = FMath.Abs(cosTheta_o * cos2kAlpha1 + sinTheta_o * sin2kAlpha1);
        Float s1 = sinTheta_o * cos2kAlpha0 + cosTheta_o * sin2kAlpha0;
        Float c1 = FMath.Abs(cosTheta_o * cos2kAlpha0 - sinTheta_o * sin2kAlpha0);
        Float s2 = sinTheta_o * cos2kAlpha2 + cosTheta_o * sin2kAlpha2;
        Float c2 = FMath.Abs(cosTheta_o * cos2kAlpha2 - sinTheta_o * sin2kAlpha2);

        Float w0 = MpFast(v0, invV0, mpConst0, cosTheta_i, c0, sinTheta_i, s0) * NpFast(phi, 0, gamma_o, gamma_t);
        Float w1 = MpFast(v1, invV1, mpConst1, cosTheta_i, c1, sinTheta_i, s1) * NpFast(phi, 1, gamma_o, gamma_t);
        Float w2 = MpFast(v2, invV2, mpConst2, cosTheta_i, c2, sinTheta_i, s2) * NpFast(phi, 2, gamma_o, gamma_t);
        Float w3 = MpFast(v3, invV3, mpConst3, cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o) * Inv2Pi;

        pdf = (w0 * y0 + w1 * y1 + w2 * y2 + w3 * y3) * invSumY;
        SampledSpectrum fsum = w0 * ap0 + w1 * ap1 + w2 * ap2 + w3 * ap3;

        if (AbsCosTheta(wi) > 0)
            fsum /= AbsCosTheta(wi);
#endif
        DCHECK(!IsInf(fsum.Average()) && !IsNaN(fsum.Average()));
        return fsum;
    }

    public BSDFSample EvalSampleF(Float h, Float eta, Float gamma_o, Float cosGamma_o, in SampledSpectrum sigma_a,
                                  Vector3f wo, Float uc, Point2f u)
    {
        Float sinTheta_o = wo.x;
        Float cosTheta_o = SafeSqrt(1 - Sqr(sinTheta_o));
        Float phi_o = FMath.Atan2(wo.z, wo.y);

        // Compute refracted ray terms & Ap/ApPDF ONCE (reused for both sampling and f!)
        Float sinTheta_t = sinTheta_o / eta;
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta_t));
        Float etap = SafeSqrt(Sqr(eta) - Sqr(sinTheta_o)) / cosTheta_o;
        Float sinGamma_t = h / etap;
        Float cosGamma_t = SafeSqrt(1 - Sqr(sinGamma_t));
        Float gamma_t = SafeASin(sinGamma_t);

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> T = SimdExp4(-sigma_a.v * Vector128.Create(2f * cosGamma_t / cosTheta_t));
        ComputeAp4(cosTheta_o, eta, cosGamma_o, T, out Vector128<float> ap0, out Vector128<float> ap1,
                   out Vector128<float> ap2, out Vector128<float> ap3);

        Vector128<float> yVec = ComputeApSums4(ap0, ap1, ap2, ap3);
        Vector128<float> apPdfVec = yVec / Vector128.Create(Vector128.Sum(yVec));
        Array4<Float> apPDF = default;
        apPDF[0] = apPdfVec.GetElement(0);
        apPDF[1] = apPdfVec.GetElement(1);
        apPDF[2] = apPdfVec.GetElement(2);
        apPDF[3] = apPdfVec.GetElement(3);

        int p = SampleDiscrete(apPDF, uc, out _, out uc);

        Vector128<float> vSinO = Vector128.Create(sinTheta_o);
        Vector128<float> vCosO = Vector128.Create(cosTheta_o);
        Vector128<float> sVec = SimdFma(vSinO, cos2kVec, vCosO * sin2kVec);
        Vector128<float> cVec = Vector128.Abs(SimdFma(vCosO, cos2kVec, -vSinO * sin2kVec));

        float sinThetap_o = sVec.GetElement(p);
        float cosThetap_o = cVec.GetElement(p);
        float vp, expP;
        switch (p)
        {
            case 0: vp = v0; expP = expNeg2InvV0; break;
            case 1: vp = v1; expP = expNeg2InvV1; break;
            case 2: vp = v2; expP = expNeg2InvV2; break;
            default: vp = v3; expP = expNeg2InvV3; break;
        }

        // Sample $M_p$ to compute $\theta_i$
        float cosTheta = 1f + vp * MathF.Log(MathF.Max(u[0], 1e-5f) + (1f - u[0]) * expP);
        float sinTheta = SafeSqrt(1f - Sqr(cosTheta));
        float cosPhi = MathF.Cos(2f * Pi * u[1]);
        float sinTheta_i = -cosTheta * sinThetap_o + sinTheta * cosPhi * cosThetap_o;
        float cosTheta_i = SafeSqrt(1f - Sqr(sinTheta_i));

        // Sample $N_p$ to compute $\Delta\phi$
        float dphi = (p < pMax) ? (Phi(p, gamma_o, gamma_t) + SampleTrimmedLogisticPi(uc)) : (2f * Pi * uc);

        // Compute _wi_ from sampled hair scattering angles
        float phi_i = phi_o + dphi;
        (float sinPhi_i, float cosPhi_i) = MathF.SinCos(phi_i);
        Vector3f wi = new(sinTheta_i, cosTheta_i * cosPhi_i, cosTheta_i * sinPhi_i);

        // Single-pass 4-lobe SIMD evaluation of BOTH fsum and pdf
        Vector128<float> wVec = EvalWeights4(cosTheta_i, sinTheta_i, cVec, sVec, dphi, gamma_o, gamma_t);
        float pdf = Vector128.Dot(wVec, apPdfVec);
        Vector128<float> fsumV = CombineAp4(wVec, ap0, ap1, ap2, ap3);
        float absCosI = AbsCosTheta(wi);
        if (absCosI > 0)
            fsumV /= Vector128.Create(absCosI);
        SampledSpectrum fsum = new(fsumV);
#else
        SampledSpectrum T = Exp(-sigma_a * (2 * cosGamma_t / cosTheta_t));
        ComputeAp(cosTheta_o, eta, cosGamma_o, in T, out SampledSpectrum ap0, out SampledSpectrum ap1,
                  out SampledSpectrum ap2, out SampledSpectrum ap3);

        Float y0 = ap0.Average(), y1 = ap1.Average(), y2 = ap2.Average(), y3 = ap3.Average();
        Float invSumY = 1 / (y0 + y1 + y2 + y3);
        Array4<Float> apPDF = default;
        apPDF[0] = y0 * invSumY;
        apPDF[1] = y1 * invSumY;
        apPDF[2] = y2 * invSumY;
        apPDF[3] = y3 * invSumY;

        int p = SampleDiscrete(apPDF, uc, out _, out uc);

        Float s0 = sinTheta_o * cos2kAlpha1 - cosTheta_o * sin2kAlpha1;
        Float c0 = FMath.Abs(cosTheta_o * cos2kAlpha1 + sinTheta_o * sin2kAlpha1);
        Float s1 = sinTheta_o * cos2kAlpha0 + cosTheta_o * sin2kAlpha0;
        Float c1 = FMath.Abs(cosTheta_o * cos2kAlpha0 - sinTheta_o * sin2kAlpha0);
        Float s2 = sinTheta_o * cos2kAlpha2 + cosTheta_o * sin2kAlpha2;
        Float c2 = FMath.Abs(cosTheta_o * cos2kAlpha2 - sinTheta_o * sin2kAlpha2);

        Float sinThetap_o, cosThetap_o, vp, expP;
        switch (p)
        {
            case 0: sinThetap_o = s0; cosThetap_o = c0; vp = v0; expP = expNeg2InvV0; break;
            case 1: sinThetap_o = s1; cosThetap_o = c1; vp = v1; expP = expNeg2InvV1; break;
            case 2: sinThetap_o = s2; cosThetap_o = c2; vp = v2; expP = expNeg2InvV2; break;
            default: sinThetap_o = sinTheta_o; cosThetap_o = cosTheta_o; vp = v3; expP = expNeg2InvV3; break;
        }

        // Sample $M_p$ to compute $\theta_i$
        Float cosTheta = 1 + vp * FMath.Log(FMath.Max(u[0], (Float)1e-5) + (1 - u[0]) * expP);
        Float sinTheta = SafeSqrt(1 - Sqr(cosTheta));
        Float cosPhi = FMath.Cos(2 * Pi * u[1]);
        Float sinTheta_i = -cosTheta * sinThetap_o + sinTheta * cosPhi * cosThetap_o;
        Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));

        // Sample $N_p$ to compute $\Delta\phi$
        Float dphi = (p < pMax) ? (Phi(p, gamma_o, gamma_t) + SampleTrimmedLogisticPi(uc)) : (2 * Pi * uc);

        // Compute _wi_ from sampled hair scattering angles
        Float phi_i = phi_o + dphi;
        (Float sinPhi_i, Float cosPhi_i) = BxdfMath.SinCos(phi_i);
        Vector3f wi = new(sinTheta_i, cosTheta_i * cosPhi_i, cosTheta_i * sinPhi_i);

        // Single-pass evaluation of BOTH fsum and pdf (eliminates redundant f(wo, wi)!)
        Float w0 = MpFast(v0, invV0, mpConst0, cosTheta_i, c0, sinTheta_i, s0) * NpFast(dphi, 0, gamma_o, gamma_t);
        Float w1 = MpFast(v1, invV1, mpConst1, cosTheta_i, c1, sinTheta_i, s1) * NpFast(dphi, 1, gamma_o, gamma_t);
        Float w2 = MpFast(v2, invV2, mpConst2, cosTheta_i, c2, sinTheta_i, s2) * NpFast(dphi, 2, gamma_o, gamma_t);
        Float w3 = MpFast(v3, invV3, mpConst3, cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o) * Inv2Pi;

        Float pdf = w0 * apPDF[0] + w1 * apPDF[1] + w2 * apPDF[2] + w3 * apPDF[3];
        SampledSpectrum fsum = w0 * ap0 + w1 * ap1 + w2 * ap2 + w3 * ap3;

        if (AbsCosTheta(wi) > 0)
            fsum /= AbsCosTheta(wi);
#endif
        DCHECK(!IsInf(fsum.Average()) && !IsNaN(fsum.Average()));
        return new BSDFSample(fsum, wi, pdf, BxDFFlags.GlossyReflection);
    }

    public Float EvalPDF(Float h, Float eta, Float gamma_o, Float cosGamma_o, in SampledSpectrum sigma_a,
                         Vector3f wo, Vector3f wi)
    {
        Float sinTheta_o = wo.x;
        Float cosTheta_o = SafeSqrt(1 - Sqr(sinTheta_o));
        Float sinTheta_i = wi.x;
        Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));
        Float phi = ComputeDeltaPhi(wo, wi);

        Float sinTheta_t = sinTheta_o / eta;
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta_t));
        Float etap = SafeSqrt(eta * eta - Sqr(sinTheta_o)) / cosTheta_o;
        Float sinGamma_t = h / etap;
        Float cosGamma_t = SafeSqrt(1 - Sqr(sinGamma_t));
        Float gamma_t = SafeASin(sinGamma_t);

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> T = SimdExp4(-sigma_a.v * Vector128.Create(2f * cosGamma_t / cosTheta_t));
        ComputeAp4(cosTheta_o, eta, cosGamma_o, T, out Vector128<float> ap0, out Vector128<float> ap1,
                   out Vector128<float> ap2, out Vector128<float> ap3);

        Vector128<float> vSinO = Vector128.Create(sinTheta_o);
        Vector128<float> vCosO = Vector128.Create(cosTheta_o);
        Vector128<float> sVec = SimdFma(vSinO, cos2kVec, vCosO * sin2kVec);
        Vector128<float> cVec = Vector128.Abs(SimdFma(vCosO, cos2kVec, -vSinO * sin2kVec));

        Vector128<float> wVec = EvalWeights4(cosTheta_i, sinTheta_i, cVec, sVec, phi, gamma_o, gamma_t);
        Vector128<float> yVec = ComputeApSums4(ap0, ap1, ap2, ap3);
        return Vector128.Dot(wVec, yVec) / Vector128.Sum(yVec);
#else
        SampledSpectrum T = Exp(-sigma_a * (2 * cosGamma_t / cosTheta_t));
        ComputeAp(cosTheta_o, eta, cosGamma_o, in T, out SampledSpectrum ap0, out SampledSpectrum ap1,
                  out SampledSpectrum ap2, out SampledSpectrum ap3);

        Float y0 = ap0.Average(), y1 = ap1.Average(), y2 = ap2.Average(), y3 = ap3.Average();
        Float invSumY = 1 / (y0 + y1 + y2 + y3);

        Float s0 = sinTheta_o * cos2kAlpha1 - cosTheta_o * sin2kAlpha1;
        Float c0 = FMath.Abs(cosTheta_o * cos2kAlpha1 + sinTheta_o * sin2kAlpha1);
        Float s1 = sinTheta_o * cos2kAlpha0 + cosTheta_o * sin2kAlpha0;
        Float c1 = FMath.Abs(cosTheta_o * cos2kAlpha0 - sinTheta_o * sin2kAlpha0);
        Float s2 = sinTheta_o * cos2kAlpha2 + cosTheta_o * sin2kAlpha2;
        Float c2 = FMath.Abs(cosTheta_o * cos2kAlpha2 - sinTheta_o * sin2kAlpha2);

        Float w0 = MpFast(v0, invV0, mpConst0, cosTheta_i, c0, sinTheta_i, s0) * NpFast(phi, 0, gamma_o, gamma_t);
        Float w1 = MpFast(v1, invV1, mpConst1, cosTheta_i, c1, sinTheta_i, s1) * NpFast(phi, 1, gamma_o, gamma_t);
        Float w2 = MpFast(v2, invV2, mpConst2, cosTheta_i, c2, sinTheta_i, s2) * NpFast(phi, 2, gamma_o, gamma_t);
        Float w3 = MpFast(v3, invV3, mpConst3, cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o) * Inv2Pi;

        return (w0 * y0 + w1 * y1 + w2 * y2 + w3 * y3) * invSumY;
#endif
    }
}

// HairBxDF Definition
public sealed class HairBxDF : BxDF
{
    // HairBxDF Private Members
    private readonly Float h, eta, gamma_o, cosGamma_o;
    private readonly SampledSpectrum sigma_a;
    private readonly HairPrecomputedParams p;

    // HairBxDF Method Definitions
    public HairBxDF(Float h, Float eta, in SampledSpectrum sigma_a, Float beta_m, Float beta_n, Float alpha)
        : this(h, eta, in sigma_a, new HairPrecomputedParams(beta_m, beta_n, alpha))
    { }

    internal HairBxDF(Float h, Float eta, in SampledSpectrum sigma_a, HairPrecomputedParams precomputed)
    {
        CHECK(h >= -1 && h <= 1);
        this.h = h;
        this.eta = eta;
        this.sigma_a = sigma_a;
        this.p = precomputed;
        this.gamma_o = SafeASin(h);
        this.cosGamma_o = SafeSqrt(1 - Sqr(h));
    }

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) =>
        p.EvalF(h, eta, gamma_o, cosGamma_o, in sigma_a, wo, wi);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        p.EvalFAndPDF(h, eta, gamma_o, cosGamma_o, in sigma_a, wo, wi, out pdf);

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        p.EvalSampleF(h, eta, gamma_o, cosGamma_o, in sigma_a, wo, uc, u);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        p.EvalPDF(h, eta, gamma_o, cosGamma_o, in sigma_a, wo, wi);

    public override void Regularize() { }

    public static string Name() => "HairBxDF";

    public override string ToString() =>
        $"[ HairBxDF h: {FloatToString(h)} eta: {FloatToString(eta)} beta_m: {FloatToString(p.beta_m)} " +
        $"beta_n: {FloatToString(p.beta_n)} v[0]: {FloatToString(p.v0)} s: {FloatToString(p.s)} sigma_a: {sigma_a} ]";

    public override BxDFFlags Flags() => BxDFFlags.GlossyReflection;

    public static RGBUnboundedSpectrum SigmaAFromConcentration(Float ce, Float cp)
    {
        RGB eumelaninSigma_a = new(0.419f, 0.697f, 1.37f);
        RGB pheomelaninSigma_a = new(0.187f, 0.4f, 1.05f);
        RGB sigma_a = ce * eumelaninSigma_a + cp * pheomelaninSigma_a;
        return new RGBUnboundedSpectrum(RGBColorSpace.sRGB, sigma_a);
    }

    public static SampledSpectrum SampleSigmaAFromConcentration(Float ce, Float cp, in SampledWavelengths lambda)
    {
        RGB eumelaninSigma_a = new(0.419f, 0.697f, 1.37f);
        RGB pheomelaninSigma_a = new(0.187f, 0.4f, 1.05f);
        RGB sigma_a = ce * eumelaninSigma_a + cp * pheomelaninSigma_a;
        return RGBUnboundedSpectrum.Sample(RGBColorSpace.sRGB, sigma_a, lambda);
    }

    public static SampledSpectrum SigmaAFromReflectance(in SampledSpectrum c, Float beta_n, in SampledWavelengths lambda)
    {
        Float denom = 5.969f - 0.215f * beta_n + 2.532f * Sqr(beta_n) -
                      10.73f * Pow(beta_n, 3) + 5.574f * Pow(beta_n, 4) +
                      0.245f * Pow(beta_n, 5);
        Float invDenom = 1 / denom;
        SampledSpectrum sigma_a = default;
        for (int i = 0; i < NSpectrumSamples; ++i)
            sigma_a[i] = Sqr(FMath.Log(c[i]) * invDenom);
        return sigma_a;
    }
}

// Tensor file I/O
internal sealed class Tensor
{
    // Data type of the tensor's fields
    public enum Type
    {
        /* Invalid/unspecified */
        Invalid = 0,

        /* Signed and unsigned integer values */
        UInt8,
        Int8,
        UInt16,
        Int16,
        UInt32,
        Int32,
        UInt64,
        Int64,

        /* Floating point values */
        Float16,
        Float32,
        Float64,
    }

    public sealed class Field
    {
        // Data type of the tensor's fields
        public Type dtype;

        // Offset in the file
        public ulong offset;

        /// Specifies both rank and size along each dimension
        public ulong[] shape = [];

        // All fields share the file buffer until the interpolants have been built.
        public ReadOnlyMemory<byte> data;
        public ReadOnlySpan<float> AsFloats() => MemoryMarshal.Cast<byte, float>(data.Span);
    }

    private readonly Dictionary<string, Field> m_fields = [];
    private readonly string m_filename;
    private readonly ulong m_size;

    private static string TypeName(Type value) => value switch
    {
        Type.Invalid => "invalid",
        Type.UInt8 => "uint8_t",
        Type.Int8 => "int8_t",
        Type.UInt16 => "uint16_t",
        Type.Int16 => "int16_t",
        Type.UInt32 => "uint32_t",
        Type.Int32 => "int8_t",
        Type.UInt64 => "uint64_t",
        Type.Int64 => "int64_t",
        Type.Float16 => "float16_t",
        Type.Float32 => "float32_t",
        Type.Float64 => "float64_t",
        _ => "unknown",
    };

    private static ulong TypeSize(Type value) => value switch
    {
        Type.UInt8 or Type.Int8 => 1,
        Type.UInt16 or Type.Int16 or Type.Float16 => 2,
        Type.UInt32 or Type.Int32 or Type.Float32 => 4,
        Type.UInt64 or Type.Int64 or Type.Float64 => 8,
        _ => 0,
    };

    /// Load a tensor file into memory
    public Tensor(string filename)
    {
        m_filename = filename;
        byte[] file;
        try
        {
            file = File.ReadAllBytes(filename);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            ErrorExit($"{filename}: unable to open file");
            throw;
        }

        void Assert(bool cond, string msg)
        {
            if (!cond)
                ErrorExit($"{filename}: Tensor: {msg}");
        }

        m_size = (ulong)file.Length;
        Assert(m_size >= 12 + 2 + 4, "Invalid tensor file: too small, truncated?");

        int pos = 0;
        ReadOnlySpan<byte> Read(int n, string what)
        {
            Assert(pos + n <= file.Length, $"Unable to read {what}.");
            ReadOnlySpan<byte> s = file.AsSpan(pos, n);
            pos += n;
            return s;
        }

        ReadOnlySpan<byte> header = Read(12, "header");
        ReadOnlySpan<byte> version = Read(2, "version");
        uint n_fields = BitConverter.ToUInt32(Read(4, "&n_fields"));

        Assert(header.SequenceEqual("tensor_file\0"u8), "Invalid tensor file: invalid header.");
        Assert(version[0] == 1 && version[1] == 0, "Invalid tensor file: unknown file version.");

        for (uint i = 0; i < n_fields; ++i)
        {
            ushort name_length = BitConverter.ToUInt16(Read(2, "&name_length"));
            string name = System.Text.Encoding.Latin1.GetString(Read(name_length, "(char *)name.data()"));
            ushort ndim = BitConverter.ToUInt16(Read(2, "&ndim"));
            byte dtype = Read(1, "&dtype")[0];
            ulong offset = BitConverter.ToUInt64(Read(8, "&offset"));
            Assert(dtype != (byte)Type.Invalid && dtype <= (byte)Type.Float64, "Invalid tensor file: unknown type.");

            ulong[] shape = new ulong[ndim];
            ulong total_size = TypeSize((Type)dtype);  // no need to check here, line 43
                                                       // already removes invalid types
            for (int j = 0; j < ndim; ++j)
            {
                ulong size_value = BitConverter.ToUInt64(Read(8, "&size_value"));
                shape[j] = size_value;
                Assert(size_value == 0 || total_size <= m_size / size_value, "Invalid field size.");
                total_size *= size_value;
            }

            Assert(offset <= m_size && total_size <= m_size - offset, "Unable to read data.get().");
            ReadOnlyMemory<byte> data = file.AsMemory((int)offset, (int)total_size);

            m_fields[name] = new Field { dtype = (Type)dtype, offset = offset, shape = shape, data = data };
        }
    }

    /// Does the file contain a field of the specified name?
    public bool HasField(string name) => m_fields.ContainsKey(name);

    /// Return a data structure with information about the specified field
    public Field GetField(string name)
    {
        CHECK(m_fields.ContainsKey(name));
        return m_fields[name];
    }

    /// Return the total size of the tensor's data
    public ulong Size() => m_size;

    public string Filename() => m_filename;

    /// Return a human-readable summary
    public override string ToString()
    {
        System.Text.StringBuilder oss = new();
        oss.Append("Tensor[\n")
           .Append($"  filename = \"{m_filename}\",\n")
           .Append($"  size = {Size()},\n")
           .Append("  fields = {\n");

        int ctr = 0;
        foreach (var (key, field) in m_fields)
        {
            oss.Append($"    \"{key}\" => [\n")
               .Append($"      dtype = {TypeName(field.dtype)},\n")
               .Append($"      offset = {field.offset},\n")
               .Append("      shape = [")
               .Append(string.Join(", ", field.shape))
               .Append("]\n")
               .Append("    ]");
            if (++ctr < m_fields.Count)
                oss.Append(',');
            oss.Append('\n');
        }

        oss.Append("  }\n]");
        return oss.ToString();
    }
}

// MeasuredBxDFData Definition
public sealed class MeasuredBxDFData
{
    private static readonly StatMemoryCounter measuredBRDFBytes = new("Memory/Measured BRDF data");

    // MeasuredBxDFData Public Members
    public float[] wavelengths = [];
    public PiecewiseLinear2D spectra = null!;
    public PiecewiseLinear2D ndf = null!;
    public PiecewiseLinear2D vndf = null!;
    public PiecewiseLinear2D sigma = null!;
    public bool isotropic;
    public PiecewiseLinear2D luminance = null!;
    public string filename = "";

    public override string ToString() => $"[ MeasuredBxDFData filename: {filename} ]";

    public static MeasuredBxDFData? Create(string filename)
    {
        Tensor tf = new(filename);
        Tensor.Field theta_i = tf.GetField("theta_i");
        Tensor.Field phi_i = tf.GetField("phi_i");
        Tensor.Field ndf = tf.GetField("ndf");
        Tensor.Field sigma = tf.GetField("sigma");
        Tensor.Field vndf = tf.GetField("vndf");
        Tensor.Field spectra = tf.GetField("spectra");
        Tensor.Field luminance = tf.GetField("luminance");
        Tensor.Field wavelengths = tf.GetField("wavelengths");
        Tensor.Field description = tf.GetField("description");
        Tensor.Field jacobian = tf.GetField("jacobian");

        if (!(description.shape.Length == 1 && description.dtype == Tensor.Type.UInt8 &&

              theta_i.shape.Length == 1 && theta_i.dtype == Tensor.Type.Float32 &&

              phi_i.shape.Length == 1 && phi_i.dtype == Tensor.Type.Float32 &&

              wavelengths.shape.Length == 1 && wavelengths.dtype == Tensor.Type.Float32 &&

              ndf.shape.Length == 2 && ndf.dtype == Tensor.Type.Float32 &&

              sigma.shape.Length == 2 && sigma.dtype == Tensor.Type.Float32 &&

              vndf.shape.Length == 4 && vndf.dtype == Tensor.Type.Float32 &&
              vndf.shape[0] == phi_i.shape[0] && vndf.shape[1] == theta_i.shape[0] &&

              luminance.shape.Length == 4 && luminance.dtype == Tensor.Type.Float32 &&
              luminance.shape[0] == phi_i.shape[0] && luminance.shape[1] == theta_i.shape[0] &&
              luminance.shape[2] == luminance.shape[3] &&

              spectra.dtype == Tensor.Type.Float32 && spectra.shape.Length == 5 &&
              spectra.shape[0] == phi_i.shape[0] && spectra.shape[1] == theta_i.shape[0] &&
              spectra.shape[2] == wavelengths.shape[0] && spectra.shape[3] == spectra.shape[4] &&

              luminance.shape[2] == spectra.shape[3] && luminance.shape[3] == spectra.shape[4] &&

              jacobian.shape.Length == 1 && jacobian.shape[0] == 1 && jacobian.dtype == Tensor.Type.UInt8))
        {
            Error($"{filename}: invalid BRDF file structure: {tf}");
            return null;
        }

        MeasuredBxDFData brdf = new() { filename = filename, isotropic = phi_i.shape[0] <= 2 };
        float[] phi_i_data = phi_i.AsFloats().ToArray(), theta_i_data = theta_i.AsFloats().ToArray();

        if (!brdf.isotropic)
        {
            int reduction = (int)FMath.Round((2 * Pi) / (phi_i_data[phi_i.shape[0] - 1] - phi_i_data[0]),
                                             MidpointRounding.ToEven);
            if (reduction != 1)
                ErrorExit($"{filename}: reduction {reduction} (!= 1) not supported");
        }

        /* Construct NDF interpolant data structure */
        brdf.ndf = new PiecewiseLinear2D(ndf.AsFloats(), (int)ndf.shape[1], (int)ndf.shape[0], default, null, false, false);

        /* Construct projected surface area interpolant data structure */
        brdf.sigma = new PiecewiseLinear2D(sigma.AsFloats(), (int)sigma.shape[1], (int)sigma.shape[0], default, null,
                                           false, false);

        /* Construct VNDF warp data structure */
        brdf.vndf = new PiecewiseLinear2D(vndf.AsFloats(), (int)vndf.shape[3], (int)vndf.shape[2],
                                          [(int)phi_i.shape[0], (int)theta_i.shape[0]], [phi_i_data, theta_i_data]);

        /* Construct Luminance warp data structure */
        brdf.luminance = new PiecewiseLinear2D(luminance.AsFloats(), (int)luminance.shape[3], (int)luminance.shape[2],
                                               [(int)phi_i.shape[0], (int)theta_i.shape[0]], [phi_i_data, theta_i_data]);

        /* Copy wavelength information */
        brdf.wavelengths = wavelengths.AsFloats().ToArray();

        /* Construct spectral interpolant */
        brdf.spectra = new PiecewiseLinear2D(spectra.AsFloats(), (int)spectra.shape[4], (int)spectra.shape[3],
                                             [(int)phi_i.shape[0], (int)theta_i.shape[0], (int)wavelengths.shape[0]],
                                             [phi_i_data, theta_i_data, brdf.wavelengths], false, false);

        // (sizeof(MeasuredBxDFData) is 888 in pbrt, 968 with Float = double)
        measuredBRDFBytes.Add((sizeof(Float) == sizeof(float) ? 888 : 968) + 4L * brdf.wavelengths.Length + brdf.ndf.BytesUsed() +
                              brdf.sigma.BytesUsed() + brdf.vndf.BytesUsed() + brdf.luminance.BytesUsed() +
                              brdf.spectra.BytesUsed());

        return brdf;
    }
}

// MeasuredBxDF Definition
public sealed class MeasuredBxDF : BxDF
{
    // MeasuredBxDF Private Members
    private readonly MeasuredBxDFData brdf;
    private readonly SampledWavelengths lambda;

    private static readonly Dictionary<string, Lazy<MeasuredBxDFData?>> loadedData = [];

    // MeasuredBxDF Public Methods
    public MeasuredBxDF(MeasuredBxDFData brdf, in SampledWavelengths lambda)
    {
        this.brdf = brdf;
        this.lambda = lambda;
    }

    public static MeasuredBxDFData? BRDFDataFromFile(string filename)
    {
        Lazy<MeasuredBxDFData?> load;
        lock (loadedData)
        {
            if (!loadedData.TryGetValue(filename, out load!))
                loadedData[filename] = load = new(() => MeasuredBxDFData.Create(filename));
        }
        try
        {
            return load.Value;
        }
        catch
        {
            lock (loadedData)
                if (loadedData.GetValueOrDefault(filename) == load)
                    loadedData.Remove(filename);
            throw;
        }
    }

    // MeasuredBxDF Private Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float theta2u(Float theta) => FMath.Sqrt(theta * (2 * InvPi));
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float phi2u(Float phi) => phi * Inv2Pi + 0.5f;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float u2theta(Float u) => Sqr(u) * PiOver2;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float u2phi(Float u) => (2f * u - 1f) * Pi;

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static SampledSpectrum EvalF(MeasuredBxDFData brdf, in SampledSpectrum lambdaVals,
                                          Vector3f wo, Vector3f wi)
    {
        if (!SameHemisphere(wo, wi))
            return new SampledSpectrum(0f);
        if (wo.z < 0)
        {
            wo = -wo;
            wi = -wi;
        }

        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0)
            return new SampledSpectrum(0f);
        wm = Normalize(wm);

        Float theta_o = SphericalTheta(wo), phi_o = FMath.Atan2(wo.y, wo.x);
        Float theta_m = SphericalTheta(wm), phi_m = FMath.Atan2(wm.y, wm.x);
        Point2f u_wo = new(theta2u(theta_o), phi2u(phi_o));
        Point2f u_wm = new(theta2u(theta_m), phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
        u_wm.y = u_wm.y - FMath.Floor(u_wm.y);

        PiecewiseLinear2DParam2 params2 = brdf.vndf.LookupParams2(phi_o, theta_o);
        PLSample ui = brdf.vndf.InvertWithParams(u_wm, in params2);
        SampledSpectrum fr = brdf.spectra.Evaluate4NonNegative(ui.p, in params2, in lambdaVals);

        Float scale = brdf.ndf.Evaluate0(u_wm) / (4 * brdf.sigma.Evaluate0(u_wo) * CosTheta(wi));
        return fr * scale;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static SampledSpectrum EvalFAndPDF(MeasuredBxDFData brdf, in SampledSpectrum lambdaVals,
                                                Vector3f wo, Vector3f wi, out Float pdf,
                                                BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (!SameHemisphere(wo, wi))
        {
            pdf = 0;
            return new SampledSpectrum(0f);
        }
        if (wo.z < 0)
        {
            wo = -wo;
            wi = -wi;
        }

        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0)
        {
            pdf = 0;
            return new SampledSpectrum(0f);
        }
        wm = Normalize(wm);

        Float theta_o = SphericalTheta(wo), phi_o = FMath.Atan2(wo.y, wo.x);
        Float theta_m = SphericalTheta(wm), phi_m = FMath.Atan2(wm.y, wm.x);
        Point2f u_wo = new(theta2u(theta_o), phi2u(phi_o));
        Point2f u_wm = new(theta2u(theta_m), phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
        u_wm.y = u_wm.y - FMath.Floor(u_wm.y);

        // Shared (phi_o, theta_o) lookup and 2D VNDF inversion across f, spectra, and luminance PDF
        PiecewiseLinear2DParam2 params2 = brdf.vndf.LookupParams2(phi_o, theta_o);
        PLSample ui = brdf.vndf.InvertWithParams(u_wm, in params2);
        SampledSpectrum fr = brdf.spectra.Evaluate4NonNegative(ui.p, in params2, in lambdaVals);

        if ((sampleFlags & BxDFReflTransFlags.Reflection) != 0)
        {
            Float lumPdf = brdf.luminance.EvaluateWithParams(ui.p, in params2);
            Float sinTheta_m = FMath.Sqrt(Sqr(wm.x) + Sqr(wm.y));
            Float jacobian = 4f * Dot(wo, wm) * FMath.Max(2 * Sqr(Pi) * u_wm.x * sinTheta_m, (Float)1e-6f);
            pdf = ui.pdf * lumPdf / jacobian;
        }
        else
            pdf = 0;

        Float scale = brdf.ndf.Evaluate0(u_wm) / (4 * brdf.sigma.Evaluate0(u_wo) * CosTheta(wi));
        return fr * scale;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static BSDFSample? EvalSampleF(MeasuredBxDFData brdf, in SampledSpectrum lambdaVals,
                                            Vector3f wo, Point2f u,
                                            BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            return null;
        bool flipWi = false;
        if (wo.z <= 0)
        {
            wo = -wo;
            flipWi = true;
        }

        Float theta_o = SphericalTheta(wo), phi_o = FMath.Atan2(wo.y, wo.x);
        PiecewiseLinear2DParam2 params2 = brdf.luminance.LookupParams2(phi_o, theta_o);

        PLSample s = brdf.luminance.SampleWithParams(u, in params2);
        u = s.p;
        Float lum_pdf = s.pdf;

        s = brdf.vndf.SampleWithParams(u, in params2);
        Point2f u_wm = s.p;
        Float pdf = s.pdf;

        Float phi_m = u2phi(u_wm.y), theta_m = u2theta(u_wm.x);
        if (brdf.isotropic)
            phi_m += phi_o;
        (Float sinTheta_m, Float cosTheta_m) = BxdfMath.SinCos(theta_m);
        Vector3f wm = SphericalDirection(sinTheta_m, cosTheta_m, phi_m);
        Vector3f wi = Reflect(wo, wm);
        if (wi.z <= 0)
            return null;

        SampledSpectrum fr = brdf.spectra.Evaluate4NonNegative(u, in params2, in lambdaVals);

        Point2f u_wo = new(theta2u(theta_o), phi2u(phi_o));
        fr *= brdf.ndf.Evaluate0(u_wm) / (4 * brdf.sigma.Evaluate0(u_wo) * AbsCosTheta(wi));
        pdf /= 4 * Dot(wo, wm) * FMath.Max(2 * Sqr(Pi) * u_wm.x * sinTheta_m, (Float)1e-6f);

        if (flipWi)
            wi = -wi;

        return new BSDFSample(fr, wi, pdf * lum_pdf, BxDFFlags.GlossyReflection);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Float EvalPDF(MeasuredBxDFData brdf, Vector3f wo, Vector3f wi,
                                  BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0 || !SameHemisphere(wo, wi))
            return 0;
        if (wo.z < 0)
        {
            wo = -wo;
            wi = -wi;
        }

        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0)
            return 0;
        wm = Normalize(wm);

        Float theta_o = SphericalTheta(wo), phi_o = FMath.Atan2(wo.y, wo.x);
        Float theta_m = SphericalTheta(wm), phi_m = FMath.Atan2(wm.y, wm.x);

        Point2f u_wm = new(theta2u(theta_m), phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
        u_wm.y = u_wm.y - FMath.Floor(u_wm.y);

        PiecewiseLinear2DParam2 params2 = brdf.vndf.LookupParams2(phi_o, theta_o);
        PLSample ui = brdf.vndf.InvertWithParams(u_wm, in params2);
        Float pdf = brdf.luminance.EvaluateWithParams(ui.p, in params2);
        Float sinTheta_m = FMath.Sqrt(Sqr(wm.x) + Sqr(wm.y));
        Float jacobian = 4f * Dot(wo, wm) * FMath.Max(2 * Sqr(Pi) * u_wm.x * sinTheta_m, (Float)1e-6f);
        return ui.pdf * pdf / jacobian;
    }

    // MeasuredBxDF Method Definitions
    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) =>
        EvalF(brdf, new SampledSpectrum(lambda.lambda), wo, wi);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        EvalFAndPDF(brdf, new SampledSpectrum(lambda.lambda), wo, wi, out pdf, sampleFlags);

    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        EvalSampleF(brdf, new SampledSpectrum(lambda.lambda), wo, u, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        EvalPDF(brdf, wo, wi, sampleFlags);

    public override void Regularize() { }

    public static string Name() => "MeasuredBxDF";

    public override string ToString() => $"[ MeasuredBxDF brdf: {brdf} ]";

    public override BxDFFlags Flags() => BxDFFlags.Reflection | BxDFFlags.Glossy;
}

// NormalizedFresnelBxDF Value Core (precomputes invCPi = 1 / ((1 - 2 * FresnelMoment1(1/eta)) * Pi))
internal readonly struct NormalizedFresnelBxDFCore
{
    internal readonly Float eta, invCPi;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public NormalizedFresnelBxDFCore(Float eta)
    {
        this.eta = eta;
        Float c = 1 - 2 * FresnelMoment1(1 / eta);
        this.invCPi = 1 / (c * Pi);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal NormalizedFresnelBxDFCore(Float eta, Float invCPi)
    {
        this.eta = eta;
        this.invCPi = invCPi;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BxDFFlags Flags() => BxDFFlags.Reflection | BxDFFlags.Diffuse;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode)
    {
        if (!SameHemisphere(wo, wi))
            return new SampledSpectrum(0f);
        Float val = (1 - FrDielectric(CosTheta(wi), eta)) * invCPi;
        if (mode == TransportMode.Radiance)
            val *= Sqr(eta);
        return new SampledSpectrum(val);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode,
                                              out Float pdf, BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (!SameHemisphere(wo, wi))
        {
            pdf = 0;
            return new SampledSpectrum(0f);
        }
        pdf = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? (AbsCosTheta(wi) * InvPi) : 0;
        Float val = (1 - FrDielectric(CosTheta(wi), eta)) * invCPi;
        if (mode == TransportMode.Radiance)
            val *= Sqr(eta);
        return new SampledSpectrum(val);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BSDFSample Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            return new BSDFSample();

        Vector3f wi = SampleCosineHemisphere(u);
        if (wo.z < 0)
            wi.z *= -1;
        Float val = (1 - FrDielectric(CosTheta(wi), eta)) * invCPi;
        if (mode == TransportMode.Radiance)
            val *= Sqr(eta);
        return new BSDFSample(new SampledSpectrum(val), wi, AbsCosTheta(wi) * InvPi, BxDFFlags.DiffuseReflection);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            return 0;
        return SameHemisphere(wo, wi) ? AbsCosTheta(wi) * InvPi : 0;
    }

    public override readonly string ToString() => $"[ NormalizedFresnelBxDF eta: {FloatToString(eta)} ]";
}

// NormalizedFresnelBxDF Definition
public sealed class NormalizedFresnelBxDF : BxDF
{
    internal readonly NormalizedFresnelBxDFCore core;

    // NormalizedFresnelBxDF Public Methods
    public NormalizedFresnelBxDF(Float eta) => core = new NormalizedFresnelBxDFCore(eta);

    // (pbrt returns a BSDFSample here, not an optional one; an empty one when
    // reflection isn't sampled.)
    public override BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.Sample_f(wo, uc, u, mode, sampleFlags);

    public override Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.PDF(wo, wi, mode, sampleFlags);

    public override void Regularize() { }

    public static string Name() => "NormalizedFresnelBxDF";

    public override string ToString() => core.ToString();

    public override BxDFFlags Flags() => core.Flags();

    public override SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => core.f(wo, wi, mode);

    public override SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode, out Float pdf,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        core.f_and_pdf(wo, wi, mode, out pdf, sampleFlags);
}

// Zero-allocation tagged union of all built-in BxDFs stored inline inside BSDF.
internal enum BxDFKind : byte
{
    Unset = 0,
    Diffuse = 1,
    DiffuseTransmission = 2,
    Dielectric = 3,
    ThinDielectric = 4,
    Conductor = 5,
    CoatedDiffuse = 6,
    CoatedConductor = 7,
    Hair = 8,
    NormalizedFresnel = 9,
    Measured = 10,
    Fallback = 11,
}

internal struct InlineBxDF
{
    private SampledSpectrum s0, s1, s2;
    private TrowbridgeReitzDistribution mf0, mf1;
    private Float f0, f1, f2, f3;
    private object? obj;
    private int i0, i1;
    internal BxDFKind kind;

    public readonly bool IsValid => kind != BxDFKind.Unset;
    internal readonly SampledSpectrum DiffuseR => s0;
    internal readonly SampledSpectrum DiffuseTransT => s1;

    // True when computing PDF alongside f() costs almost nothing (no RNG/inversion),
    // so callers like PathIntegrator.SampleLd can fuse f+PDF before checking occlusion.
    public readonly bool HasCheapFusedPdf => kind switch
    {
        BxDFKind.Diffuse or BxDFKind.DiffuseTransmission or BxDFKind.Dielectric or
        BxDFKind.ThinDielectric or BxDFKind.Conductor or BxDFKind.Hair or BxDFKind.NormalizedFresnel => true,
        BxDFKind.CoatedDiffuse or BxDFKind.CoatedConductor => mf0.EffectivelySmooth(),
        _ => false,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateDiffuse(in SampledSpectrum R) => new()
    {
        kind = BxDFKind.Diffuse,
        s0 = R,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateDiffuseTransmission(in SampledSpectrum R, in SampledSpectrum T) => new()
    {
        kind = BxDFKind.DiffuseTransmission,
        s0 = R,
        s1 = T,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateDielectric(Float eta, in TrowbridgeReitzDistribution mfDistrib) => new()
    {
        kind = BxDFKind.Dielectric,
        f0 = eta,
        f3 = 1 / eta,
        mf0 = mfDistrib,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateThinDielectric(Float eta) => new()
    {
        kind = BxDFKind.ThinDielectric,
        f0 = eta,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateConductor(in TrowbridgeReitzDistribution mfDistrib,
                                             in SampledSpectrum eta, in SampledSpectrum k) => new()
    {
        kind = BxDFKind.Conductor,
        mf0 = mfDistrib,
        s0 = eta,
        s1 = k,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateCoatedDiffuse(in DielectricBxDFCore top, in DiffuseBxDFCore bottom,
                                                 Float thickness, in SampledSpectrum albedo, Float g,
                                                 int maxDepth, int nSamples) => new()
    {
        kind = BxDFKind.CoatedDiffuse,
        mf0 = top.mfDistrib,
        f0 = top.eta,
        s0 = bottom.R,
        s2 = albedo,
        f1 = FMath.Max(thickness, FloatMin),
        f2 = g,
        f3 = top.invEta,
        i0 = maxDepth,
        i1 = nSamples,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateCoatedConductor(in DielectricBxDFCore top, in ConductorBxDFCore bottom,
                                                   Float thickness, in SampledSpectrum albedo, Float g,
                                                   int maxDepth, int nSamples) => new()
    {
        kind = BxDFKind.CoatedConductor,
        mf0 = top.mfDistrib,
        f0 = top.eta,
        mf1 = bottom.mfDistrib,
        s0 = bottom.eta,
        s1 = bottom.k,
        s2 = albedo,
        f1 = FMath.Max(thickness, FloatMin),
        f2 = g,
        f3 = top.invEta,
        i0 = maxDepth,
        i1 = nSamples,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateHair(Float h, Float eta, in SampledSpectrum sigma_a,
                                        HairPrecomputedParams precomputed) => new()
    {
        kind = BxDFKind.Hair,
        obj = precomputed,
        s0 = sigma_a,
        f0 = h,
        f1 = eta,
        f2 = SafeASin(h),
        f3 = SafeSqrt(1 - Sqr(h)),
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateNormalizedFresnel(Float eta)
    {
        Float c = 1 - 2 * FresnelMoment1(1 / eta);
        return new InlineBxDF
        {
            kind = BxDFKind.NormalizedFresnel,
            f0 = eta,
            f1 = 1 / (c * Pi),
        };
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateMeasured(MeasuredBxDFData brdf, in SampledWavelengths lambda) => new()
    {
        kind = BxDFKind.Measured,
        obj = brdf,
        s0 = new SampledSpectrum(lambda.lambda),
        s1 = new SampledSpectrum(lambda.pdf),
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static InlineBxDF CreateFallback(BxDF? bxdf) => bxdf is null
        ? default
        : new InlineBxDF
        {
            kind = BxDFKind.Fallback,
            obj = bxdf,
        };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BxDFFlags Flags() => kind switch
    {
        BxDFKind.Diffuse => s0.IsNonZero() ? BxDFFlags.DiffuseReflection : BxDFFlags.Unset,
        BxDFKind.DiffuseTransmission => (s0.IsNonZero() ? BxDFFlags.DiffuseReflection : BxDFFlags.Unset) |
                                        (s1.IsNonZero() ? BxDFFlags.DiffuseTransmission : BxDFFlags.Unset),
        BxDFKind.Dielectric => (f0 == 1 ? BxDFFlags.Transmission : (BxDFFlags.Reflection | BxDFFlags.Transmission)) |
                               (mf0.EffectivelySmooth() ? BxDFFlags.Specular : BxDFFlags.Glossy),
        BxDFKind.ThinDielectric => BxDFFlags.Reflection | BxDFFlags.Transmission | BxDFFlags.Specular,
        BxDFKind.Conductor => mf0.EffectivelySmooth() ? BxDFFlags.SpecularReflection : BxDFFlags.GlossyReflection,
        BxDFKind.CoatedDiffuse => LayeredBxDFHelper.Flags(new DielectricBxDFCore(f0, f3, mf0), new DiffuseBxDFCore(in s0), in s2),
        BxDFKind.CoatedConductor => LayeredBxDFHelper.Flags(new DielectricBxDFCore(f0, f3, mf0), new ConductorBxDFCore(in mf1, in s0, in s1), in s2),
        BxDFKind.Hair => BxDFFlags.GlossyReflection,
        BxDFKind.NormalizedFresnel => BxDFFlags.Reflection | BxDFFlags.Diffuse,
        BxDFKind.Measured => BxDFFlags.Reflection | BxDFFlags.Glossy,
        BxDFKind.Fallback => ((BxDF)obj!).Flags(),
        _ => BxDFFlags.Unset,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) => kind switch
    {
        BxDFKind.Diffuse => SameHemisphere(wo, wi) ? s0 * InvPi : new SampledSpectrum(0f),
        BxDFKind.DiffuseTransmission => SameHemisphere(wo, wi) ? (InvPi * s0) : (InvPi * s1),
        BxDFKind.Dielectric => new DielectricBxDFCore(f0, f3, mf0).f(wo, wi, mode),
        BxDFKind.ThinDielectric => new SampledSpectrum(0f),
        BxDFKind.Conductor => new ConductorBxDFCore(in mf0, in s0, in s1).f(wo, wi, mode),
        BxDFKind.CoatedDiffuse => LayeredBxDFHelper.f(new DielectricBxDFCore(f0, f3, mf0), new DiffuseBxDFCore(in s0),
                                                      f1, in s2, f2, i0, i1, true, wo, wi, mode),
        BxDFKind.CoatedConductor => LayeredBxDFHelper.f(new DielectricBxDFCore(f0, f3, mf0), new ConductorBxDFCore(in mf1, in s0, in s1),
                                                        f1, in s2, f2, i0, i1, true, wo, wi, mode),
        BxDFKind.Hair => ((HairPrecomputedParams)obj!).EvalF(f0, f1, f2, f3, in s0, wo, wi),
        BxDFKind.NormalizedFresnel => new NormalizedFresnelBxDFCore(f0, f1).f(wo, wi, mode),
        BxDFKind.Measured => MeasuredBxDF.EvalF((MeasuredBxDFData)obj!, in s0, wo, wi),
        BxDFKind.Fallback => ((BxDF)obj!).f(wo, wi, mode),
        _ => new SampledSpectrum(0f),
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f_and_pdf(Vector3f wo, Vector3f wi, TransportMode mode,
                                              out Float pdf, BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        switch (kind)
        {
            case BxDFKind.Diffuse:
                if (!SameHemisphere(wo, wi))
                {
                    pdf = 0;
                    return new SampledSpectrum(0f);
                }
                pdf = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? (AbsCosTheta(wi) * InvPi) : 0;
                return s0 * InvPi;
            case BxDFKind.DiffuseTransmission:
                return new DiffuseTransmissionBxDFCore(in s0, in s1).f_and_pdf(wo, wi, out pdf, sampleFlags);
            case BxDFKind.Dielectric:
                return new DielectricBxDFCore(f0, f3, mf0).f_and_pdf(wo, wi, mode, out pdf, sampleFlags);
            case BxDFKind.ThinDielectric:
                pdf = 0;
                return new SampledSpectrum(0f);
            case BxDFKind.Conductor:
                return new ConductorBxDFCore(in mf0, in s0, in s1).f_and_pdf(wo, wi, mode, out pdf, sampleFlags);
            case BxDFKind.CoatedDiffuse:
            {
                DielectricBxDFCore top = new(f0, f3, mf0);
                DiffuseBxDFCore bot = new(in s0);
                return LayeredBxDFHelper.f_and_pdf(in top, in bot, f1, in s2, f2, i0, i1, true,
                                                   wo, wi, mode, out pdf, sampleFlags);
            }
            case BxDFKind.CoatedConductor:
            {
                DielectricBxDFCore top = new(f0, f3, mf0);
                ConductorBxDFCore bot = new(in mf1, in s0, in s1);
                return LayeredBxDFHelper.f_and_pdf(in top, in bot, f1, in s2, f2, i0, i1, true,
                                                   wo, wi, mode, out pdf, sampleFlags);
            }
            case BxDFKind.Hair:
                return ((HairPrecomputedParams)obj!).EvalFAndPDF(f0, f1, f2, f3, in s0, wo, wi, out pdf);
            case BxDFKind.NormalizedFresnel:
                return new NormalizedFresnelBxDFCore(f0, f1).f_and_pdf(wo, wi, mode, out pdf, sampleFlags);
            case BxDFKind.Measured:
                return MeasuredBxDF.EvalFAndPDF((MeasuredBxDFData)obj!, in s0, wo, wi, out pdf, sampleFlags);
            case BxDFKind.Fallback:
                return ((BxDF)obj!).f_and_pdf(wo, wi, mode, out pdf, sampleFlags);
            default:
                pdf = 0;
                return new SampledSpectrum(0f);
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TrySample_f(Vector3f wo, Float uc, Point2f u, out BSDFSample sample,
                                     TransportMode mode = TransportMode.Radiance,
                                     BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (kind == BxDFKind.Diffuse)
        {
            if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
            {
                sample = default;
                return false;
            }
            Vector3f wi = SampleCosineHemisphere(u);
            if (wo.z < 0)
                wi.z *= -1;
            Float pdf = CosineHemispherePDF(AbsCosTheta(wi));
            sample = new BSDFSample(s0 * InvPi, wi, pdf, BxDFFlags.DiffuseReflection);
            return true;
        }
        if (kind == BxDFKind.Hair)
        {
            sample = ((HairPrecomputedParams)obj!).EvalSampleF(f0, f1, f2, f3, in s0, wo, uc, u);
            return true;
        }
        BSDFSample? obs = Sample_f(wo, uc, u, mode, sampleFlags);
        if (obs is { } bs)
        {
            sample = bs;
            return true;
        }
        sample = default;
        return false;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BSDFSample? Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) => kind switch
    {
        BxDFKind.Diffuse => new DiffuseBxDFCore(in s0).Sample_f(wo, uc, u, mode, sampleFlags),
        BxDFKind.DiffuseTransmission => new DiffuseTransmissionBxDFCore(in s0, in s1).Sample_f(wo, uc, u, mode, sampleFlags),
        BxDFKind.Dielectric => new DielectricBxDFCore(f0, f3, mf0).Sample_f(wo, uc, u, mode, sampleFlags),
        BxDFKind.ThinDielectric => new ThinDielectricBxDFCore(f0).Sample_f(wo, uc, u, mode, sampleFlags),
        BxDFKind.Conductor => new ConductorBxDFCore(in mf0, in s0, in s1).Sample_f(wo, uc, u, mode, sampleFlags),
        BxDFKind.CoatedDiffuse => LayeredBxDFHelper.Sample_f(new DielectricBxDFCore(f0, f3, mf0), new DiffuseBxDFCore(in s0),
                                                             f1, in s2, f2, i0, true, wo, uc, u, mode, sampleFlags),
        BxDFKind.CoatedConductor => LayeredBxDFHelper.Sample_f(new DielectricBxDFCore(f0, f3, mf0), new ConductorBxDFCore(in mf1, in s0, in s1),
                                                               f1, in s2, f2, i0, true, wo, uc, u, mode, sampleFlags),
        BxDFKind.Hair => ((HairPrecomputedParams)obj!).EvalSampleF(f0, f1, f2, f3, in s0, wo, uc, u),
        BxDFKind.NormalizedFresnel => new NormalizedFresnelBxDFCore(f0, f1).Sample_f(wo, uc, u, mode, sampleFlags),
        BxDFKind.Measured => MeasuredBxDF.EvalSampleF((MeasuredBxDFData)obj!, in s0, wo, u, sampleFlags),
        BxDFKind.Fallback => ((BxDF)obj!).Sample_f(wo, uc, u, mode, sampleFlags),
        _ => null,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) => kind switch
    {
        BxDFKind.Diffuse => ((sampleFlags & BxDFReflTransFlags.Reflection) != 0 && SameHemisphere(wo, wi))
                            ? AbsCosTheta(wi) * InvPi : 0,
        BxDFKind.DiffuseTransmission => new DiffuseTransmissionBxDFCore(in s0, in s1).PDF(wo, wi, mode, sampleFlags),
        BxDFKind.Dielectric => new DielectricBxDFCore(f0, f3, mf0).PDF(wo, wi, mode, sampleFlags),
        BxDFKind.ThinDielectric => 0,
        BxDFKind.Conductor => new ConductorBxDFCore(in mf0, in s0, in s1).PDF(wo, wi, mode, sampleFlags),
        BxDFKind.CoatedDiffuse => LayeredBxDFHelper.PDF(new DielectricBxDFCore(f0, f3, mf0), new DiffuseBxDFCore(in s0),
                                                        i1, true, wo, wi, mode, sampleFlags),
        BxDFKind.CoatedConductor => LayeredBxDFHelper.PDF(new DielectricBxDFCore(f0, f3, mf0), new ConductorBxDFCore(in mf1, in s0, in s1),
                                                          i1, true, wo, wi, mode, sampleFlags),
        BxDFKind.Hair => ((HairPrecomputedParams)obj!).EvalPDF(f0, f1, f2, f3, in s0, wo, wi),
        BxDFKind.NormalizedFresnel => new NormalizedFresnelBxDFCore(f0, f1).PDF(wo, wi, mode, sampleFlags),
        BxDFKind.Measured => MeasuredBxDF.EvalPDF((MeasuredBxDFData)obj!, wo, wi, sampleFlags),
        BxDFKind.Fallback => ((BxDF)obj!).PDF(wo, wi, mode, sampleFlags),
        _ => 0,
    };

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public void Regularize()
    {
        switch (kind)
        {
            case BxDFKind.Dielectric:
            case BxDFKind.Conductor:
            case BxDFKind.CoatedDiffuse:
                mf0.Regularize();
                break;
            case BxDFKind.CoatedConductor:
                mf0.Regularize();
                mf1.Regularize();
                break;
            case BxDFKind.Fallback:
                ((BxDF)obj!).Regularize();
                break;
        }
    }

    public readonly SampledSpectrum rho(Vector3f wo, ReadOnlySpan<Float> uc, ReadOnlySpan<Point2f> u2)
    {
        if (wo.z == 0)
            return default;
        SampledSpectrum r = new(0f);
        DCHECK_EQ(uc.Length, u2.Length);
        for (int i = 0; i < uc.Length; ++i)
        {
            BSDFSample? bs = Sample_f(wo, uc[i], u2[i]);
            if (bs is { } b && b.pdf > 0)
                r += b.f * AbsCosTheta(b.wi) / b.pdf;
        }
        return r / uc.Length;
    }

    public readonly SampledSpectrum rho(ReadOnlySpan<Point2f> u1, ReadOnlySpan<Float> uc, ReadOnlySpan<Point2f> u2)
    {
        DCHECK_EQ(uc.Length, u1.Length);
        DCHECK_EQ(u1.Length, u2.Length);
        SampledSpectrum r = new(0f);
        for (int i = 0; i < uc.Length; ++i)
        {
            Vector3f wo = SampleUniformHemisphere(u1[i]);
            if (wo.z == 0)
                continue;
            Float pdfo = UniformHemispherePDF();
            BSDFSample? bs = Sample_f(wo, uc[i], u2[i]);
            if (bs is { } b && b.pdf > 0)
                r += b.f * AbsCosTheta(b.wi) * AbsCosTheta(wo) / (pdfo * b.pdf);
        }
        return r / (Pi * uc.Length);
    }

    // Materializes a heap BxDF instance ONLY when legacy/test callers explicitly ask for GetBxDF().
    public readonly BxDF? ToBxDF() => kind switch
    {
        BxDFKind.Unset => null,
        BxDFKind.Diffuse => new DiffuseBxDF(in s0),
        BxDFKind.DiffuseTransmission => new DiffuseTransmissionBxDF(in s0, in s1),
        BxDFKind.Dielectric => new DielectricBxDF(f0, mf0),
        BxDFKind.ThinDielectric => new ThinDielectricBxDF(f0),
        BxDFKind.Conductor => new ConductorBxDF(in mf0, in s0, in s1),
        BxDFKind.CoatedDiffuse => new CoatedDiffuseBxDF(new DielectricBxDFCore(f0, mf0), new DiffuseBxDFCore(in s0),
                                                        f1, in s2, f2, i0, i1),
        BxDFKind.CoatedConductor => new CoatedConductorBxDF(new DielectricBxDFCore(f0, mf0),
                                                            new ConductorBxDFCore(in mf1, in s0, in s1),
                                                            f1, in s2, f2, i0, i1),
        BxDFKind.Hair => new HairBxDF(f0, f1, in s0, (HairPrecomputedParams)obj!),
        BxDFKind.NormalizedFresnel => new NormalizedFresnelBxDF(f0),
        BxDFKind.Measured => new MeasuredBxDF((MeasuredBxDFData)obj!, new SampledWavelengths { lambda = s0.v, pdf = s1.v }),
        BxDFKind.Fallback => (BxDF?)obj,
        _ => null,
    };

    public override readonly string ToString() => kind switch
    {
        BxDFKind.Unset => "(nullptr)",
        BxDFKind.Diffuse => new DiffuseBxDFCore(in s0).ToString(),
        BxDFKind.DiffuseTransmission => new DiffuseTransmissionBxDFCore(in s0, in s1).ToString(),
        BxDFKind.Dielectric => new DielectricBxDFCore(f0, mf0).ToString(),
        BxDFKind.ThinDielectric => new ThinDielectricBxDFCore(f0).ToString(),
        BxDFKind.Conductor => new ConductorBxDFCore(in mf0, in s0, in s1).ToString(),
        BxDFKind.CoatedDiffuse =>
            $"[ LayeredBxDF top: {new DielectricBxDFCore(f0, mf0)} bottom: {new DiffuseBxDFCore(in s0)} " +
            $"thickness: {FloatToString(f1)} albedo: {s2} g: {FloatToString(f2)} ]",
        BxDFKind.CoatedConductor =>
            $"[ LayeredBxDF top: {new DielectricBxDFCore(f0, mf0)} bottom: {new ConductorBxDFCore(in mf1, in s0, in s1)} " +
            $"thickness: {FloatToString(f1)} albedo: {s2} g: {FloatToString(f2)} ]",
        BxDFKind.Hair =>
            $"[ HairBxDF h: {FloatToString(f0)} eta: {FloatToString(f1)} beta_m: {FloatToString(((HairPrecomputedParams)obj!).beta_m)} " +
            $"beta_n: {FloatToString(((HairPrecomputedParams)obj!).beta_n)} v[0]: {FloatToString(((HairPrecomputedParams)obj!).v0)} " +
            $"s: {FloatToString(((HairPrecomputedParams)obj!).s)} sigma_a: {s0} ]",
        BxDFKind.NormalizedFresnel => new NormalizedFresnelBxDFCore(f0, f1).ToString(),
        BxDFKind.Measured => $"[ MeasuredBxDF brdf: {(MeasuredBxDFData)obj!} ]",
        BxDFKind.Fallback => obj?.ToString() ?? "(nullptr)",
        _ => "(nullptr)",
    };
}
