// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/bsdf.h and bsdf.cpp
//
// pbrt's templated f<BxDF>(), Sample_f<BxDF>() and PDF<BxDF>() take the
// concrete BxDF type as a generic parameter.

namespace Pbrt;

// BSDF Definition
public struct BSDF
{
    // BSDF Private Members (stack-only InlineBxDF eliminates per-bounce GC allocations)
    private InlineBxDF bxdf;
    private readonly Frame shadingFrame;

    // BSDF Public Methods
    public BSDF() { }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public BSDF(Normal3f ns, Vector3f dpdus, BxDF bxdf)
    {
        this.bxdf = InlineBxDF.CreateFallback(bxdf);
        shadingFrame = Frame.FromXZ(Normalize(dpdus), new Vector3f(ns));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal BSDF(Normal3f ns, Vector3f dpdus, in InlineBxDF bxdf)
    {
        this.bxdf = bxdf;
        shadingFrame = Frame.FromXZ(Normalize(dpdus), new Vector3f(ns));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator true(in BSDF b) => b.bxdf.IsValid;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator false(in BSDF b) => !b.bxdf.IsValid;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator !(in BSDF b) => !b.bxdf.IsValid;

    internal readonly bool HasCheapFusedPdf => bxdf.HasCheapFusedPdf;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BxDFFlags Flags() => bxdf.Flags();

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Vector3f RenderToLocal(Vector3f v) => shadingFrame.ToLocal(v);

    // PDF and f must hash the same local inputs, including the low bits.
    public readonly Vector3f RenderToLocalF_Wi(Vector3f v) => RenderToLocal(v);
    public readonly Vector3f RenderToLocalPDF_Wo(Vector3f v) => RenderToLocal(v);
    public readonly Vector3f RenderToLocalPDF_Wi(Vector3f v) => RenderToLocal(v);

    public readonly Vector3f LocalToRender(Vector3f v) =>
        v.x * shadingFrame.x + v.y * shadingFrame.y + v.z * shadingFrame.z;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f(Vector3f woRender, Vector3f wiRender,
                                      TransportMode mode = TransportMode.Radiance)
    {
        if (bxdf.kind == BxDFKind.Diffuse)
        {
            Float cosThetaO = Dot(woRender, shadingFrame.z);
            if (cosThetaO == 0)
                return default;
            Float cosThetaI = Dot(wiRender, shadingFrame.z);
            return cosThetaO * cosThetaI > 0 ? bxdf.DiffuseR * InvPi : default;
        }
        if (bxdf.kind == BxDFKind.DiffuseTransmission)
        {
            Float cosThetaO = Dot(woRender, shadingFrame.z);
            if (cosThetaO == 0)
                return default;
            Float cosThetaI = Dot(wiRender, shadingFrame.z);
            return (cosThetaO * cosThetaI > 0 ? bxdf.DiffuseR : bxdf.DiffuseTransT) * InvPi;
        }
        Vector3f wi = RenderToLocalF_Wi(wiRender), wo = RenderToLocal(woRender);
        if (wo.z == 0)
            return default;
        return bxdf.f(wo, wi, mode);
    }

    // Fused evaluation of both BSDF value and PDF in local coordinates (eliminates redundant
    // frame transforms, half-vector normalization, D/G1/Fresnel, Hair Ap/Mp/Np, and Measured VNDF inversion).
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum f_and_pdf(Vector3f woRender, Vector3f wiRender, out Float pdf,
                                              TransportMode mode = TransportMode.Radiance,
                                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (bxdf.kind == BxDFKind.Diffuse)
        {
            Float cosThetaO = Dot(woRender, shadingFrame.z);
            if (cosThetaO == 0)
            {
                pdf = 0;
                return default;
            }
            Float cosThetaI = Dot(wiRender, shadingFrame.z);
            if (cosThetaO * cosThetaI <= 0)
            {
                pdf = 0;
                return default;
            }
            pdf = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? (FMath.Abs(cosThetaI) * InvPi) : 0;
            return bxdf.DiffuseR * InvPi;
        }
        if (bxdf.kind == BxDFKind.DiffuseTransmission)
        {
            Float cosThetaO = Dot(woRender, shadingFrame.z);
            if (cosThetaO == 0)
            {
                pdf = 0;
                return default;
            }
            Float cosThetaI = Dot(wiRender, shadingFrame.z);
            bool same = cosThetaO * cosThetaI > 0;
            Float pr = (sampleFlags & BxDFReflTransFlags.Reflection) != 0 ? bxdf.DiffuseR.MaxComponentValue() : 0;
            Float pt = (sampleFlags & BxDFReflTransFlags.Transmission) != 0 ? bxdf.DiffuseTransT.MaxComponentValue() : 0;
            pdf = (pr == 0 && pt == 0) ? 0 : ((same ? pr : pt) / (pr + pt) * (FMath.Abs(cosThetaI) * InvPi));
            return (same ? bxdf.DiffuseR : bxdf.DiffuseTransT) * InvPi;
        }
        if (!bxdf.HasCheapFusedPdf)
        {
            Vector3f woF = RenderToLocal(woRender), wiF = RenderToLocalF_Wi(wiRender);
            Vector3f woP = RenderToLocalPDF_Wo(woRender), wiP = RenderToLocalPDF_Wi(wiRender);
            pdf = woP.z == 0 ? 0 : bxdf.PDF(woP, wiP, mode, sampleFlags);
            return woF.z == 0 ? default : bxdf.f(woF, wiF, mode);
        }
        Vector3f wo = RenderToLocal(woRender), wi = RenderToLocalF_Wi(wiRender);
        if (wo.z == 0)
        {
            pdf = 0;
            return default;
        }
        return bxdf.f_and_pdf(wo, wi, mode, out pdf, sampleFlags);
    }

    public readonly SampledSpectrum f<T>(Vector3f woRender, Vector3f wiRender,
                                         TransportMode mode = TransportMode.Radiance) where T : BxDF
    {
        Vector3f wi = RenderToLocalF_Wi(wiRender), wo = RenderToLocal(woRender);
        if (wo.z == 0)
            return default;
        T specificBxDF = (T)bxdf.ToBxDF()!;
        return specificBxDF.f(wo, wi, mode);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool TrySample_f(Vector3f woRender, Float u, Point2f u2, out BSDFSample sample,
                                     TransportMode mode = TransportMode.Radiance,
                                     BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (bxdf.kind == BxDFKind.Diffuse)
        {
            if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0 || !bxdf.DiffuseR.IsNonZero())
            {
                sample = default;
                return false;
            }
            Float cosThetaO = Dot(woRender, shadingFrame.z);
            if (cosThetaO == 0)
            {
                sample = default;
                return false;
            }
            Vector3f wiLocal = SampleCosineHemisphere(u2);
            if (wiLocal.z == 0)
            {
                sample = default;
                return false;
            }
            if (cosThetaO < 0)
                wiLocal.z = -wiLocal.z;
            Float pdf = CosineHemispherePDF(FMath.Abs(wiLocal.z));
            sample = new BSDFSample(bxdf.DiffuseR * InvPi, LocalToRender(wiLocal), pdf, BxDFFlags.DiffuseReflection);
            return true;
        }
        Vector3f wo = RenderToLocal(woRender);
        if (wo.z == 0 || ((int)bxdf.Flags() & (int)sampleFlags) == 0)
        {
            sample = default;
            return false;
        }
        // Sample _bxdf_ and return _BSDFSample_
        if (!bxdf.TrySample_f(wo, u, u2, out sample, mode, sampleFlags))
            return false;
        DCHECK_GE(sample.pdf, 0);
        if (!sample.f || sample.pdf == 0 || sample.wi.z == 0)
        {
            sample = default;
            return false;
        }
        sample.wi = LocalToRender(sample.wi);
        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly BSDFSample? Sample_f(Vector3f woRender, Float u, Point2f u2,
                                         TransportMode mode = TransportMode.Radiance,
                                         BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) =>
        TrySample_f(woRender, u, u2, out BSDFSample bs, mode, sampleFlags) ? bs : null;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float PDF(Vector3f woRender, Vector3f wiRender, TransportMode mode = TransportMode.Radiance,
                              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All)
    {
        if (bxdf.kind == BxDFKind.Diffuse)
        {
            if ((sampleFlags & BxDFReflTransFlags.Reflection) == 0)
                return 0;
            Float cosThetaO = Dot(woRender, shadingFrame.z);
            if (cosThetaO == 0)
                return 0;
            Float cosThetaI = Dot(wiRender, shadingFrame.z);
            return cosThetaO * cosThetaI > 0 ? (FMath.Abs(cosThetaI) * InvPi) : 0;
        }
        Vector3f wo = RenderToLocalPDF_Wo(woRender), wi = RenderToLocalPDF_Wi(wiRender);
        if (wo.z == 0)
            return 0;
        return bxdf.PDF(wo, wi, mode, sampleFlags);
    }

    public readonly BSDFSample? Sample_f<T>(Vector3f woRender, Float u, Point2f u2,
                                            TransportMode mode = TransportMode.Radiance,
                                            BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) where T : BxDF
    {
        Vector3f wo = RenderToLocal(woRender);
        if (wo.z == 0)
            return null;

        T specificBxDF = (T)bxdf.ToBxDF()!;
        if (((int)specificBxDF.Flags() & (int)sampleFlags) == 0)
            return null;

        BSDFSample? obs = specificBxDF.Sample_f(wo, u, u2, mode, sampleFlags);
        if (obs is not { } bs || !bs.f || bs.pdf == 0 || bs.wi.z == 0)
            return null;
        DCHECK_GT(bs.pdf, 0);

        bs.wi = LocalToRender(bs.wi);

        return bs;
    }

    public readonly Float PDF<T>(Vector3f woRender, Vector3f wiRender, TransportMode mode = TransportMode.Radiance,
                                 BxDFReflTransFlags sampleFlags = BxDFReflTransFlags.All) where T : BxDF
    {
        Vector3f wo = RenderToLocalPDF_Wo(woRender), wi = RenderToLocalPDF_Wi(wiRender);
        if (wo.z == 0)
            return 0;
        T specificBxDF = (T)bxdf.ToBxDF()!;
        return specificBxDF.PDF(wo, wi, mode, sampleFlags);
    }

    // BSDF Method Definitions
    public override readonly string ToString() =>
        $"[ BSDF bxdf: {bxdf} shadingFrame: {shadingFrame} ]";

    public readonly SampledSpectrum rho(ReadOnlySpan<Point2f> u1, ReadOnlySpan<Float> uc, ReadOnlySpan<Point2f> u2) =>
        bxdf.rho(u1, uc, u2);

    public readonly SampledSpectrum rho(Vector3f woRender, ReadOnlySpan<Float> uc, ReadOnlySpan<Point2f> u)
    {
        Vector3f wo = RenderToLocal(woRender);
        return bxdf.rho(wo, uc, u);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public void Regularize() => bxdf.Regularize();

    // (for code that needs the BxDF itself)
    public readonly BxDF? GetBxDF() => bxdf.ToBxDF();
}
