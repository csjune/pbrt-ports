// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_BSDF_H
#define PBRT_BSDF_H

#include <pbrt/pbrt.h>

#include <pbrt/bxdfs.h>
#include <pbrt/interaction.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/vecmath.h>

namespace pbrt {

// BSDF Definition
class BSDF {
  public:
    // BSDF Public Methods
    BSDF() = default;
    PBRT_CPU_GPU
    BSDF(Normal3f ns, Vector3f dpdus, BxDF bxdf)
        : bxdf(bxdf), shadingFrame(Frame::FromXZ(NormalizeTangent(dpdus), Vector3f(ns))) {}

    PBRT_CPU_GPU
    operator bool() const { return (bool)bxdf; }
    PBRT_CPU_GPU
    BxDFFlags Flags() const { return bxdf.Flags(); }

    // Layered scattering evaluates a separate stochastic estimate for PDF().
    PBRT_CPU_GPU
    bool HasCheapFusedPDF() const {
        return !bxdf.Is<CoatedDiffuseBxDF>() && !bxdf.Is<CoatedConductorBxDF>();
    }

    PBRT_CPU_GPU
    Vector3f RenderToLocal(Vector3f v) const {
        return Vector3f(TangentDot(v, shadingFrame.x), TangentDot(v, shadingFrame.y),
                        NormalDot(v, shadingFrame.z));
    }
    PBRT_CPU_GPU
    Vector3f RenderToLocalF_Wi(Vector3f v) const {
        return Vector3f(TangentDot(v, shadingFrame.x), TangentDot(v, shadingFrame.y),
                        TangentDot(v, shadingFrame.z));
    }
    PBRT_CPU_GPU
    Vector3f RenderToLocalPDF_Wo(Vector3f v) const {
        return Vector3f(NormalDot(v, shadingFrame.x), NormalDot(v, shadingFrame.y),
                        NormalDot(v, shadingFrame.z));
    }
    PBRT_CPU_GPU
    Vector3f RenderToLocalPDF_Wi(Vector3f v) const {
        return Vector3f(NormalDot(v, shadingFrame.x), NormalDot(v, shadingFrame.y),
                        TangentDot(v, shadingFrame.z));
    }
    PBRT_CPU_GPU
    Vector3f LocalToRender(Vector3f v) const {
        // CPU FromLocal rounds the first product before the two FMAs. A
        // single bit in a transmitted direction can change the next hit.
        const Frame &f = shadingFrame;
        return Vector3f(FMA(v.z, f.z.x, FMA(v.y, f.y.x, v.x * f.x.x)),
                        FMA(v.z, f.z.y, FMA(v.y, f.y.y, v.x * f.x.y)),
                        FMA(v.z, f.z.z, FMA(v.y, f.y.z, v.x * f.x.z)));
    }

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f woRender, Vector3f wiRender,
                      TransportMode mode = TransportMode::Radiance) const {
        if (const DiffuseBxDF *diff = bxdf.CastOrNullptr<DiffuseBxDF>()) {
            Float cosO = NormalDot(woRender, shadingFrame.z);
            Float cosI = NormalDot(wiRender, shadingFrame.z);
            if (cosO * cosI <= 0)
                return {};
            return diff->Reflectance() * InvPi;
        }
        Vector3f wi = RenderToLocalF_Wi(wiRender), wo = RenderToLocal(woRender);
        if (wo.z == 0)
            return {};
        return bxdf.f(wo, wi, mode);
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f woRender, Vector3f wiRender, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        if (const DiffuseBxDF *diff = bxdf.CastOrNullptr<DiffuseBxDF>()) {
            Float cosO = NormalDot(woRender, shadingFrame.z);
            Float cosI = NormalDot(wiRender, shadingFrame.z);
            if (cosO * cosI <= 0) {
                *pdf = 0;
                return {};
            }
            *pdf = std::abs(cosI) * InvPi;
            return diff->Reflectance() * InvPi;
        }
        if (bxdf.Is<CoatedDiffuseBxDF>() || bxdf.Is<CoatedConductorBxDF>()) {
            Vector3f wo = RenderToLocal(woRender), wiF = RenderToLocalF_Wi(wiRender);
            Vector3f woPdf = RenderToLocalPDF_Wo(woRender),
                     wiPdf = RenderToLocalPDF_Wi(wiRender);
            *pdf = (woPdf.z == 0) ? 0 : bxdf.PDF(woPdf, wiPdf, mode);
            if (wo.z == 0)
                return {};
            return bxdf.f(wo, wiF, mode);
        }
        Vector3f wi = RenderToLocalF_Wi(wiRender), wo = RenderToLocal(woRender);
        if (wo.z == 0) {
            *pdf = 0;
            return {};
        }
        return bxdf.f_and_PDF(wo, wi, pdf, mode);
    }

    template <typename BxDF>
    PBRT_CPU_GPU SampledSpectrum f(Vector3f woRender, Vector3f wiRender,
                                   TransportMode mode = TransportMode::Radiance) const {
        Vector3f wi = RenderToLocalF_Wi(wiRender), wo = RenderToLocal(woRender);
        if (wo.z == 0)
            return {};
        const BxDF *specificBxDF = bxdf.CastOrNullptr<BxDF>();
        return specificBxDF->f(wo, wi, mode);
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f woRender, Float u, Point2f u2,
        TransportMode mode = TransportMode::Radiance,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        if (const DiffuseBxDF *diff = bxdf.CastOrNullptr<DiffuseBxDF>()) {
            Float cosO = NormalDot(woRender, shadingFrame.z);
            if (cosO == 0 || !(sampleFlags & BxDFReflTransFlags::Reflection))
                return {};
            const SampledSpectrum &R = diff->Reflectance();
            if (!R)
                return {};
            Vector3f wi = SampleCosineHemisphere(u2);
            if (wi.z == 0)
                return {};
            if (cosO < 0)
                wi.z = -wi.z;
            Float pdf = std::abs(wi.z) * InvPi;
            return BSDFSample(R * InvPi, LocalToRender(wi), pdf,
                              BxDFFlags::DiffuseReflection);
        }
        Vector3f wo = RenderToLocal(woRender);
        if (wo.z == 0 ||
            (sampleFlags != BxDFReflTransFlags::All && !(bxdf.Flags() & sampleFlags)))
            return {};
        // Sample _bxdf_ and return _BSDFSample_
        pstd::optional<BSDFSample> bs = bxdf.Sample_f(wo, u, u2, mode, sampleFlags);
        if (bs)
            DCHECK_GE(bs->pdf, 0);
        if (!bs || !bs->f || bs->pdf == 0 || bs->wi.z == 0)
            return {};
        PBRT_DBG("For wo = (%f, %f, %f), ns %f %f %f sampled f = %f %f %f %f, pdf = %f, "
                 "ratio[0] = %f wi = (%f, %f, %f)\n",
                 wo.x, wo.y, wo.z, shadingFrame.z.x, shadingFrame.z.y, shadingFrame.z.z,
                 bs->f[0], bs->f[1], bs->f[2], bs->f[3], bs->pdf,
                 (bs->pdf > 0) ? (bs->f[0] / bs->pdf) : 0, bs->wi.x, bs->wi.y, bs->wi.z);
        bs->wi = LocalToRender(bs->wi);
        return bs;
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f woRender, Vector3f wiRender,
              TransportMode mode = TransportMode::Radiance,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        if (bxdf.Is<DiffuseBxDF>()) {
            if (!(sampleFlags & BxDFReflTransFlags::Reflection))
                return 0;
            Float cosO = NormalDot(woRender, shadingFrame.z);
            Float cosI = NormalDot(wiRender, shadingFrame.z);
            if (cosO * cosI <= 0)
                return 0;
            return std::abs(cosI) * InvPi;
        }
        Vector3f wo = RenderToLocalPDF_Wo(woRender), wi = RenderToLocalPDF_Wi(wiRender);
        if (wo.z == 0)
            return 0;
        return bxdf.PDF(wo, wi, mode, sampleFlags);
    }

    template <typename BxDF>
    PBRT_CPU_GPU pstd::optional<BSDFSample> Sample_f(
        Vector3f woRender, Float u, Point2f u2,
        TransportMode mode = TransportMode::Radiance,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        Vector3f wo = RenderToLocal(woRender);
        if (wo.z == 0)
            return {};

        const BxDF *specificBxDF = bxdf.Cast<BxDF>();
        if (!(specificBxDF->Flags() & sampleFlags))
            return {};

        pstd::optional<BSDFSample> bs =
            specificBxDF->Sample_f(wo, u, u2, mode, sampleFlags);
        if (!bs || !bs->f || bs->pdf == 0 || bs->wi.z == 0)
            return {};
        DCHECK_GT(bs->pdf, 0);

        PBRT_DBG("For wo = (%f, %f, %f) ns %f %f %f sampled f = %f %f %f %f, pdf = %f, "
                 "ratio[0] = %f wi = (%f, %f, %f)\n",
                 wo.x, wo.y, wo.z, shadingFrame.z.x, shadingFrame.z.y, shadingFrame.z.z,
                 bs->f[0], bs->f[1], bs->f[2], bs->f[3], bs->pdf,
                 (bs->pdf > 0) ? (bs->f[0] / bs->pdf) : 0, bs->wi.x, bs->wi.y, bs->wi.z);

        bs->wi = LocalToRender(bs->wi);

        return bs;
    }

    template <typename BxDF>
    PBRT_CPU_GPU Float
    PDF(Vector3f woRender, Vector3f wiRender,
        TransportMode mode = TransportMode::Radiance,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        Vector3f wo = RenderToLocalPDF_Wo(woRender), wi = RenderToLocalPDF_Wi(wiRender);
        if (wo.z == 0)
            return 0;
        const BxDF *specificBxDF = bxdf.Cast<BxDF>();
        return specificBxDF->PDF(wo, wi, mode, sampleFlags);
    }

    std::string ToString() const;

    PBRT_CPU_GPU
    SampledSpectrum rho(pstd::span<const Point2f> u1, pstd::span<const Float> uc,
                        pstd::span<const Point2f> u2) const {
        return bxdf.rho(u1, uc, u2);
    }
    PBRT_CPU_GPU
    SampledSpectrum rho(Vector3f woRender, pstd::span<const Float> uc,
                        pstd::span<const Point2f> u) const {
        Vector3f wo = RenderToLocal(woRender);
        return bxdf.rho(wo, uc, u);
    }

    PBRT_CPU_GPU
    void Regularize() { bxdf.Regularize(); }

  private:
    // Local direction bits seed layered walks. Match the reference CPU's
    // first rounded product (X on the tangents, Y on the normal and length).
    PBRT_CPU_GPU
    static Float TangentDot(Vector3f v, Vector3f t) {
        return FMA(v.z, t.z, FMA(v.y, t.y, v.x * t.x));
    }
    PBRT_CPU_GPU
    static Float NormalDot(Vector3f v, Vector3f n) {
        return FMA(v.z, n.z, FMA(v.x, n.x, v.y * n.y));
    }
    PBRT_CPU_GPU
    static Vector3f NormalizeTangent(Vector3f t) {
        return t / std::sqrt(NormalDot(t, t));
    }

    // BSDF Private Members
    BxDF bxdf;
    Frame shadingFrame;
};

}  // namespace pbrt

#endif  // PBRT_BSDF_H
