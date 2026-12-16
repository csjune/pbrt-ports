// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_BXDFS_H
#define PBRT_BXDFS_H

#include <pbrt/pbrt.h>

#include <pbrt/base/bxdf.h>
#include <pbrt/interaction.h>
#include <pbrt/media.h>
#include <pbrt/options.h>
#include <pbrt/util/math.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/scattering.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/taggedptr.h>
#include <pbrt/util/vecmath.h>

#include <algorithm>
#include <cmath>
#include <limits>
#include <string>

namespace pbrt {

// DiffuseBxDF Definition
class DiffuseBxDF {
  public:
    // DiffuseBxDF Public Methods
    DiffuseBxDF() = default;
    PBRT_CPU_GPU
    DiffuseBxDF(SampledSpectrum R) : R(R) {}

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        if (!SameHemisphere(wo, wi))
            return SampledSpectrum(0.f);
        return R * InvPi;
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        if (!SameHemisphere(wo, wi)) {
            *pdf = 0;
            return SampledSpectrum(0.f);
        }
        *pdf = CosineHemispherePDF(AbsCosTheta(wi));
        return R * InvPi;
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f wo, Float uc, Point2f u, TransportMode mode,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            return {};
        // Sample cosine-weighted hemisphere to compute _wi_ and _pdf_
        Vector3f wi = SampleCosineHemisphere(u);
        if (wo.z < 0)
            wi.z *= -1;
        Float pdf = CosineHemispherePDF(AbsCosTheta(wi));

        return BSDFSample(R * InvPi, wi, pdf, BxDFFlags::DiffuseReflection);
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        if (!(sampleFlags & BxDFReflTransFlags::Reflection) || !SameHemisphere(wo, wi))
            return 0;
        return CosineHemispherePDF(AbsCosTheta(wi));
    }

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "DiffuseBxDF"; }

    std::string ToString() const;

    PBRT_CPU_GPU
    void Regularize() {}

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        return R ? BxDFFlags::DiffuseReflection : BxDFFlags::Unset;
    }

    PBRT_CPU_GPU
    const SampledSpectrum &Reflectance() const { return R; }

  private:
    SampledSpectrum R;
};

// DiffuseTransmissionBxDF Definition
class DiffuseTransmissionBxDF {
  public:
    // DiffuseTransmissionBxDF Public Methods
    DiffuseTransmissionBxDF() = default;
    PBRT_CPU_GPU
    DiffuseTransmissionBxDF(SampledSpectrum R, SampledSpectrum T) : R(R), T(T) {}

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        return SameHemisphere(wo, wi) ? (R * InvPi) : (T * InvPi);
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        Float pr = R.MaxComponentValue(), pt = T.MaxComponentValue();
        Float sum = pr + pt;
        if (sum == 0) {
            *pdf = 0;
            return SampledSpectrum(0.f);
        }
        if (SameHemisphere(wo, wi)) {
            *pdf = pr / sum * CosineHemispherePDF(AbsCosTheta(wi));
            return R * InvPi;
        } else {
            *pdf = pt / sum * CosineHemispherePDF(AbsCosTheta(wi));
            return T * InvPi;
        }
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f wo, Float uc, Point2f u, TransportMode mode,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        // Compute reflection and transmission probabilities for diffuse BSDF
        Float pr = R.MaxComponentValue(), pt = T.MaxComponentValue();
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            pr = 0;
        if (!(sampleFlags & BxDFReflTransFlags::Transmission))
            pt = 0;
        if (pr == 0 && pt == 0)
            return {};

        // Randomly sample diffuse BSDF reflection or transmission
        if (uc < pr / (pr + pt)) {
            // Sample diffuse BSDF reflection
            Vector3f wi = SampleCosineHemisphere(u);
            if (wo.z < 0)
                wi.z *= -1;
            Float pdf = CosineHemispherePDF(AbsCosTheta(wi)) * pr / (pr + pt);
            return BSDFSample(f(wo, wi, mode), wi, pdf, BxDFFlags::DiffuseReflection);

        } else {
            // Sample diffuse BSDF transmission
            Vector3f wi = SampleCosineHemisphere(u);
            if (wo.z > 0)
                wi.z *= -1;
            Float pdf = CosineHemispherePDF(AbsCosTheta(wi)) * pt / (pr + pt);
            return BSDFSample(f(wo, wi, mode), wi, pdf, BxDFFlags::DiffuseTransmission);
        }
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        // Compute reflection and transmission probabilities for diffuse BSDF
        Float pr = R.MaxComponentValue(), pt = T.MaxComponentValue();
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            pr = 0;
        if (!(sampleFlags & BxDFReflTransFlags::Transmission))
            pt = 0;
        if (pr == 0 && pt == 0)
            return {};

        if (SameHemisphere(wo, wi))
            return pr / (pr + pt) * CosineHemispherePDF(AbsCosTheta(wi));
        else
            return pt / (pr + pt) * CosineHemispherePDF(AbsCosTheta(wi));
    }

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "DiffuseTransmissionBxDF"; }

    std::string ToString() const;

    PBRT_CPU_GPU
    void Regularize() {}

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        return ((R ? BxDFFlags::DiffuseReflection : BxDFFlags::Unset) |
                (T ? BxDFFlags::DiffuseTransmission : BxDFFlags::Unset));
    }

  private:
    // DiffuseTransmissionBxDF Private Members
    SampledSpectrum R, T;
};

// TRT only consumes the transmitted direction and density. A zero density
// also represents a rejected or zero-throughput transmission.
struct TransmissionSample {
    Vector3f wi;
    Float pdf = 0;
};

// DielectricBxDF Definition
class DielectricBxDF {
  public:
    // DielectricBxDF Public Methods
    DielectricBxDF() = default;
    PBRT_CPU_GPU
    DielectricBxDF(Float eta, TrowbridgeReitzDistribution mfDistrib)
        : eta(eta), mfDistrib(mfDistrib) {}

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        BxDFFlags flags = (eta == 1) ? BxDFFlags::Transmission
                                     : (BxDFFlags::Reflection | BxDFFlags::Transmission);
        return flags |
               (mfDistrib.EffectivelySmooth() ? BxDFFlags::Specular : BxDFFlags::Glossy);
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f wo, Float uc, Point2f u, TransportMode mode,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const;

    PBRT_CPU_GPU
    TransmissionSample SampleTransmission(Vector3f wo, Point2f u, TransportMode mode) const;

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const;
    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const;

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        if (eta == 1 || mfDistrib.EffectivelySmooth()) {
            *pdf = 0;
            return SampledSpectrum(0.f);
        }
        Float cosTheta_o = CosTheta(wo), cosTheta_i = CosTheta(wi);
        bool reflect = cosTheta_i * cosTheta_o > 0;
        Float etap = 1;
        if (!reflect)
            etap = cosTheta_o > 0 ? eta : (1 / eta);
        Vector3f wm = wi * etap + wo;
        CHECK_RARE(1e-5f, LengthSquared(wm) == 0);
        if (cosTheta_i == 0 || cosTheta_o == 0 || LengthSquared(wm) == 0) {
            *pdf = 0;
            return {};
        }
        wm = FaceForward(Normalize(wm), Normal3f(0, 0, 1));

        Float dotWiWm = Dot(wi, wm), dotWoWm = Dot(wo, wm);
        if (dotWiWm * cosTheta_i < 0 || dotWoWm * cosTheta_o < 0) {
            *pdf = 0;
            return {};
        }

        Float F = FrDielectric(dotWoWm, eta);
        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.Lambda(wo);
        Float G1_wo = 1 / (1 + lambda_wo);
        Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));
        Float absCosTheta_o = std::abs(cosTheta_o);
        Float absDotWoWm = std::abs(dotWoWm);

        if (reflect) {
#ifndef PBRT_CONSERVATIVE_FP
            *pdf = (G1_wo * D_wm * F) / (4 * absCosTheta_o);
#else
            Float pdf_wm = G1_wo / absCosTheta_o * D_wm * absDotWoWm;
            *pdf = pdf_wm / (4 * absDotWoWm) * F;
#endif
            return SampledSpectrum(D_wm * G * F / std::abs(4 * cosTheta_i * cosTheta_o));
        } else {
            Float denomBase = Sqr(dotWiWm + dotWoWm / etap);
            Float dwm_dwi = std::abs(dotWiWm) / denomBase;
            Float pdf_wm = G1_wo / absCosTheta_o * D_wm * absDotWoWm;
            *pdf = pdf_wm * dwm_dwi * (1 - F);

            Float ft = D_wm * (1 - F) * G *
                       std::abs(dotWiWm * dotWoWm / (denomBase * cosTheta_i * cosTheta_o));
            if (mode == TransportMode::Radiance)
                ft /= Sqr(etap);
            return SampledSpectrum(ft);
        }
    }

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "DielectricBxDF"; }

    std::string ToString() const;

    PBRT_CPU_GPU
    void Regularize() { mfDistrib.Regularize(); }

  private:
    template <typename Result>
    PBRT_CPU_GPU Result SampleImpl(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                                   BxDFReflTransFlags sampleFlags) const;

    // DielectricBxDF Private Members
    Float eta;
    TrowbridgeReitzDistribution mfDistrib;
};

// ThinDielectricBxDF Definition
class ThinDielectricBxDF {
  public:
    // ThinDielectricBxDF Public Methods
    ThinDielectricBxDF() = default;
    PBRT_CPU_GPU
    ThinDielectricBxDF(Float eta) : eta(eta) {}

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        return SampledSpectrum(0);
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        *pdf = 0;
        return SampledSpectrum(0);
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(Vector3f wo, Float uc, Point2f u,
                                        TransportMode mode,
                                        BxDFReflTransFlags sampleFlags) const {
        Float R = FrDielectric(AbsCosTheta(wo), eta), T = 1 - R;
        // Compute _R_ and _T_ accounting for scattering between interfaces
        if (R < 1) {
            R += Sqr(T) * R / (1 - Sqr(R));
            T = 1 - R;
        }

        // Compute probabilities _pr_ and _pt_ for sampling reflection and transmission
        Float pr = R, pt = T;
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            pr = 0;
        if (!(sampleFlags & BxDFReflTransFlags::Transmission))
            pt = 0;
        if (pr == 0 && pt == 0)
            return {};

        if (uc < pr / (pr + pt)) {
            // Sample perfect specular dielectric BRDF
            Vector3f wi(-wo.x, -wo.y, wo.z);
            SampledSpectrum fr(R / AbsCosTheta(wi));
            return BSDFSample(fr, wi, pr / (pr + pt), BxDFFlags::SpecularReflection);

        } else {
            // Sample perfect specular transmission at thin dielectric interface
            Vector3f wi = -wo;
            SampledSpectrum ft(T / AbsCosTheta(wi));
            return BSDFSample(ft, wi, pt / (pr + pt), BxDFFlags::SpecularTransmission);
        }
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags) const {
        return 0;
    }

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "ThinDielectricBxDF"; }

    std::string ToString() const;

    PBRT_CPU_GPU
    void Regularize() { /* TODO */
    }

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        return (BxDFFlags::Reflection | BxDFFlags::Transmission | BxDFFlags::Specular);
    }

  private:
    Float eta;
};

// ConductorBxDF Definition
class ConductorBxDF {
  public:
    // ConductorBxDF Public Methods
    ConductorBxDF() = default;
    PBRT_CPU_GPU
    ConductorBxDF(const TrowbridgeReitzDistribution &mfDistrib, SampledSpectrum eta,
                  SampledSpectrum k)
        : mfDistrib(mfDistrib), eta(eta), k(k) {}

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        return mfDistrib.EffectivelySmooth() ? BxDFFlags::SpecularReflection
                                             : BxDFFlags::GlossyReflection;
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f wo, Float uc, Point2f u, TransportMode mode,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            return {};
        if (mfDistrib.EffectivelySmooth()) {
            // Sample perfect specular conductor BRDF
            Vector3f wi(-wo.x, -wo.y, wo.z);
            SampledSpectrum f = FrComplex(AbsCosTheta(wi), eta, k) / AbsCosTheta(wi);
            return BSDFSample(f, wi, 1, BxDFFlags::SpecularReflection);
        }
        // Sample rough conductor BRDF
        // Sample microfacet normal $\wm$ and reflected direction $\wi$
        if (wo.z == 0)
            return {};
        Vector3f wm = mfDistrib.Sample_wm(wo, u);
        Vector3f wi = Reflect(wo, wm);
        if (!SameHemisphere(wo, wi))
            return {};

        // Compute PDF & f of _wi_ for microfacet reflection (CSE D(wm) and Lambda(wo))
        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0)
            return {};
        Float absDotWoWm = AbsDot(wo, wm);
        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.Lambda(wo);
        Float G1_wo = 1 / (1 + lambda_wo);
#ifndef PBRT_CONSERVATIVE_FP
        Float pdf = (G1_wo * D_wm) / (4 * cosTheta_o);
#else
        Float pdf = (G1_wo / cosTheta_o * D_wm * absDotWoWm) / (4 * absDotWoWm);
#endif
        // Evaluate Fresnel factor _F_ for conductor BRDF
        SampledSpectrum F = FrComplex(absDotWoWm, eta, k);
        Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));

        SampledSpectrum f = D_wm * F * G / (4 * cosTheta_i * cosTheta_o);
        return BSDFSample(f, wi, pdf, BxDFFlags::GlossyReflection);
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        if (!SameHemisphere(wo, wi) || mfDistrib.EffectivelySmooth()) {
            *pdf = 0;
            return {};
        }
        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0) {
            *pdf = 0;
            return {};
        }
        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0) {
            *pdf = 0;
            return {};
        }
        wm = FaceForward(Normalize(wm), Normal3f(0, 0, 1));
        Float absDotWoWm = AbsDot(wo, wm);
        Float D_wm = mfDistrib.D(wm);
        Float lambda_wo = mfDistrib.Lambda(wo);
        Float G1_wo = 1 / (1 + lambda_wo);
        Float G = 1 / (1 + lambda_wo + mfDistrib.Lambda(wi));
#ifndef PBRT_CONSERVATIVE_FP
        *pdf = (G1_wo * D_wm) / (4 * cosTheta_o);
#else
        *pdf = (G1_wo / cosTheta_o * D_wm * absDotWoWm) / (4 * absDotWoWm);
#endif
        SampledSpectrum F = FrComplex(absDotWoWm, eta, k);
        return D_wm * F * G / (4 * cosTheta_i * cosTheta_o);
    }

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        if (!SameHemisphere(wo, wi))
            return {};
        if (mfDistrib.EffectivelySmooth())
            return {};
        // Evaluate rough conductor BRDF
        // Compute cosines and $\wm$ for conductor BRDF
        Float cosTheta_o = AbsCosTheta(wo), cosTheta_i = AbsCosTheta(wi);
        if (cosTheta_i == 0 || cosTheta_o == 0)
            return {};
        Vector3f wm = wi + wo;
        if (LengthSquared(wm) == 0)
            return {};
        wm = Normalize(wm);

        // Evaluate Fresnel factor _F_ for conductor BRDF
        SampledSpectrum F = FrComplex(AbsDot(wo, wm), eta, k);

        return mfDistrib.D(wm) * F * mfDistrib.G(wo, wi) / (4 * cosTheta_i * cosTheta_o);
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags) const {
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            return 0;
        if (!SameHemisphere(wo, wi))
            return 0;
        if (mfDistrib.EffectivelySmooth())
            return 0;
        // Evaluate sampling PDF of rough conductor BRDF
        Vector3f wm = wo + wi;
        CHECK_RARE(1e-5f, LengthSquared(wm) == 0);
        if (LengthSquared(wm) == 0)
            return 0;
        wm = FaceForward(Normalize(wm), Normal3f(0, 0, 1));
        return mfDistrib.PDF(wo, wm) / (4 * AbsDot(wo, wm));
    }

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "ConductorBxDF"; }
    std::string ToString() const;

    PBRT_CPU_GPU
    void Regularize() { mfDistrib.Regularize(); }

  private:
    // ConductorBxDF Private Members
    TrowbridgeReitzDistribution mfDistrib;
    SampledSpectrum eta, k;
};

// TopOrBottomBxDF Definition
template <typename TopBxDF, typename BottomBxDF>
class TopOrBottomBxDF {
  public:
    // TopOrBottomBxDF Public Methods
    TopOrBottomBxDF() = default;
    PBRT_CPU_GPU
    TopOrBottomBxDF &operator=(const TopBxDF *t) {
        top = t;
        bottom = nullptr;
        return *this;
    }
    PBRT_CPU_GPU
    TopOrBottomBxDF &operator=(const BottomBxDF *b) {
        bottom = b;
        top = nullptr;
        return *this;
    }

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        return top ? top->f(wo, wi, mode) : bottom->f(wo, wi, mode);
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f wo, Float uc, Point2f u, TransportMode mode,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        return top ? top->Sample_f(wo, uc, u, mode, sampleFlags)
                   : bottom->Sample_f(wo, uc, u, mode, sampleFlags);
    }

    PBRT_CPU_GPU
    TransmissionSample SampleTransmission(Vector3f wo, Float uc, Point2f u,
                                           TransportMode mode) const {
        if constexpr (std::is_same_v<TopBxDF, DielectricBxDF>)
            if (top)
                return top->SampleTransmission(wo, u, mode);
        auto bs = Sample_f(wo, uc, u, mode, BxDFReflTransFlags::Transmission);
        if (!bs || !bs->f)
            return {};
        return {bs->wi, bs->pdf};
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        return top ? top->PDF(wo, wi, mode, sampleFlags)
                   : bottom->PDF(wo, wi, mode, sampleFlags);
    }

    PBRT_CPU_GPU
    BxDFFlags Flags() const { return top ? top->Flags() : bottom->Flags(); }

  private:
    const TopBxDF *top = nullptr;
    const BottomBxDF *bottom = nullptr;
};

// LayeredBxDF Definition
template <typename TopBxDF, typename BottomBxDF, bool twoSided>
class LayeredBxDF {
  public:
    // LayeredBxDF Public Methods
    LayeredBxDF() = default;
    PBRT_CPU_GPU
    LayeredBxDF(TopBxDF top, BottomBxDF bottom, Float thickness,
                const SampledSpectrum &albedo, Float g, int maxDepth, int nSamples)
        : top(top),
          bottom(bottom),
          thickness(std::max(thickness, std::numeric_limits<Float>::min())),
          g(g),
          albedo(albedo),
          maxDepth(maxDepth),
          nSamples(nSamples) {}

    std::string ToString() const;

    PBRT_CPU_GPU
    void Regularize() {
        top.Regularize();
        bottom.Regularize();
    }

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        BxDFFlags topFlags = top.Flags(), bottomFlags = bottom.Flags();
        CHECK(IsTransmissive(topFlags) ||
              IsTransmissive(bottomFlags));  // otherwise, why bother?

        BxDFFlags flags = BxDFFlags::Reflection;
        if (IsSpecular(topFlags))
            flags = flags | BxDFFlags::Specular;

        if (IsDiffuse(topFlags) || IsDiffuse(bottomFlags) || albedo)
            flags = flags | BxDFFlags::Diffuse;
        else if (IsGlossy(topFlags) || IsGlossy(bottomFlags))
            flags = flags | BxDFFlags::Glossy;

        if (IsTransmissive(topFlags) && IsTransmissive(bottomFlags))
            flags = flags | BxDFFlags::Transmission;

        return flags;
    }

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        // Early reject opposite-hemisphere pairs when bottom interface cannot transmit
        if (!IsTransmissive(bottom.Flags()) && !SameHemisphere(wo, wi))
            return SampledSpectrum(0.f);

        SampledSpectrum f(0.);
        // Estimate _LayeredBxDF_ value _f_ using random sampling
        // Set _wo_ and _wi_ for layered BSDF evaluation
        if constexpr (twoSided) {
            if (wo.z < 0) {
                wo = -wo;
                wi = -wi;
            }
        }

        // Determine entrance interface for layered BSDF
        TopOrBottomBxDF<TopBxDF, BottomBxDF> enterInterface;
        const bool enteredTop = twoSided ? true : (wo.z > 0);
        if constexpr (twoSided) {
            enterInterface = &top;
        } else {
            if (enteredTop)
                enterInterface = &top;
            else
                enterInterface = &bottom;
        }

        // Determine exit interface and exit $z$ for layered BSDF
        const bool sameHemi = SameHemisphere(wo, wi);
        TopOrBottomBxDF<TopBxDF, BottomBxDF> exitInterface, nonExitInterface;
        if (sameHemi ^ enteredTop) {
            exitInterface = &bottom;
            nonExitInterface = &top;
        } else {
            exitInterface = &top;
            nonExitInterface = &bottom;
        }
        Float exitZ = (sameHemi ^ enteredTop) ? 0 : thickness;

        // Account for reflection at the entrance interface
        if (sameHemi) {
            SampledSpectrum fEnter = enterInterface.f(wo, wi, mode);
            f = (nSamples > 1) ? (nSamples * fEnter) : fEnter;
        }

        const bool exitSpecular = IsSpecular(exitInterface.Flags());
        const bool nonExitSpecular = IsSpecular(nonExitInterface.Flags());

        // Declare _RNG_ for layered BSDF evaluation
        RNG rng(Hash(GetOptions().seed, wo), Hash(wi));
        auto r = [&rng]() {
            return std::min<Float>(rng.Uniform<Float>(), OneMinusEpsilon);
        };

        for (int s = 0; s < nSamples; ++s) {
            // Sample random walk through layers to estimate BSDF value
            // Sample transmission direction through entrance interface
            Float uc = r();
            pstd::optional<BSDFSample> wos = enterInterface.Sample_f(
                wo, uc, Point2f(r(), r()), mode, BxDFReflTransFlags::Transmission);
            if (!wos || !wos->f || wos->pdf == 0 || wos->wi.z == 0)
                continue;

            // Sample BSDF for virtual light from _wi_
            uc = r();
            pstd::optional<BSDFSample> wis = exitInterface.Sample_f(
                wi, uc, Point2f(r(), r()), !mode, BxDFReflTransFlags::Transmission);
            if (!wis || !wis->f || wis->pdf == 0 || wis->wi.z == 0)
                continue;

            // Declare state for random walk through BSDF layers
            SampledSpectrum beta = wos->f * AbsCosTheta(wos->wi) / wos->pdf;
            Float z = enteredTop ? thickness : 0;
            Vector3f w = wos->wi;
            HGPhaseFunction phase(g);

            for (int depth = 0; depth < maxDepth; ++depth) {
                // Sample next event for layered BSDF evaluation random walk
                PBRT_DBG("beta: %f %f %f %f, w: %f %f %f, f: %f %f %f %f\n", beta[0],
                         beta[1], beta[2], beta[3], w.x, w.y, w.z, f[0], f[1], f[2],
                         f[3]);
                // Possibly terminate layered BSDF random walk with Russian roulette
                if (depth > 3 && beta.MaxComponentValue() < 0.25f) {
                    Float q = std::max<Float>(0, 1 - beta.MaxComponentValue());
                    if (r() < q)
                        break;
                    beta /= 1 - q;
                    PBRT_DBG("After RR with q = %f, beta: %f %f %f %f\n", q, beta[0],
                             beta[1], beta[2], beta[3]);
                }

                // Account for media between layers and possibly scatter
                if (!albedo) {
                    // Advance to next layer boundary and update _beta_ for transmittance
                    z = (z == thickness) ? 0 : thickness;
                    beta *= Tr(thickness, w);

                } else {
                    // Sample medium scattering for layered BSDF evaluation
                    Float sigma_t = 1;
                    Float dz = SampleExponential(r(), sigma_t / std::abs(w.z));
                    Float zp = w.z > 0 ? (z + dz) : (z - dz);
                    DCHECK_RARE(1e-5, z == zp);
                    if (z == zp)
                        continue;
                    if (0 < zp && zp < thickness) {
                        // Handle scattering event in layered BSDF medium
                        // Account for scattering through _exitInterface_ using _wis_
                        Float wt = 1;
                        if (!exitSpecular)
                            wt = PowerHeuristic(1, wis->pdf, 1, phase.PDF(-w, -wis->wi));
                        f += beta * albedo * phase.p(-w, -wis->wi) * wt *
                             Tr(zp - exitZ, wis->wi) * wis->f / wis->pdf;

                        // Sample phase function and update layered path state
                        Point2f u{r(), r()};
                        pstd::optional<PhaseFunctionSample> ps = phase.Sample_p(-w, u);
                        if (!ps || ps->pdf == 0 || ps->wi.z == 0)
                            continue;
                        beta *= albedo * ps->p / ps->pdf;
                        w = ps->wi;
                        z = zp;

                        // Possibly account for scattering through _exitInterface_
                        if (((z < exitZ && w.z > 0) || (z > exitZ && w.z < 0)) &&
                            !exitSpecular) {
                            // Account for scattering through _exitInterface_
                            SampledSpectrum fExit = exitInterface.f(-w, wi, mode);
                            if (fExit) {
                                Float exitPDF = exitInterface.PDF(
                                    wi, -w, !mode, BxDFReflTransFlags::Transmission);
                                Float wt = PowerHeuristic(1, ps->pdf, 1, exitPDF);
                                f += beta * Tr(zp - exitZ, ps->wi) * fExit * wt;
                            }
                        }

                        continue;
                    }
                    z = Clamp(zp, 0, thickness);
                }

                // Account for scattering at appropriate interface
                if (z == exitZ) {
                    // Account for reflection at _exitInterface_
                    Float uc = r();
                    pstd::optional<BSDFSample> bs = exitInterface.Sample_f(
                        -w, uc, Point2f(r(), r()), mode, BxDFReflTransFlags::Reflection);
                    if (!bs || !bs->f || bs->pdf == 0 || bs->wi.z == 0)
                        break;
                    beta *= bs->f * AbsCosTheta(bs->wi) / bs->pdf;
                    w = bs->wi;

                } else {
                    // Account for scattering at _nonExitInterface_
                    if (!nonExitSpecular) {
                        // Add NEE contribution along presampled _wis_ direction
                        Float wt = 1;
                        if (!exitSpecular)
                            wt = PowerHeuristic(1, wis->pdf, 1,
                                                nonExitInterface.PDF(-w, -wis->wi, mode));
                        f += beta * nonExitInterface.f(-w, -wis->wi, mode) *
                             AbsCosTheta(wis->wi) * wt * Tr(thickness, wis->wi) * wis->f /
                             wis->pdf;
                    }
                    // Sample new direction using BSDF at _nonExitInterface_
                    Float uc = r();
                    Point2f u(r(), r());
                    pstd::optional<BSDFSample> bs = nonExitInterface.Sample_f(
                        -w, uc, u, mode, BxDFReflTransFlags::Reflection);
                    if (!bs || !bs->f || bs->pdf == 0 || bs->wi.z == 0)
                        break;
                    beta *= bs->f * AbsCosTheta(bs->wi) / bs->pdf;
                    w = bs->wi;

                    if (!exitSpecular) {
                        // Add NEE contribution along direction from BSDF sample
                        SampledSpectrum fExit = exitInterface.f(-w, wi, mode);
                        if (fExit) {
                            Float wt = 1;
                            if (!nonExitSpecular) {
                                Float exitPDF = exitInterface.PDF(
                                    wi, -w, !mode, BxDFReflTransFlags::Transmission);
                                wt = PowerHeuristic(1, bs->pdf, 1, exitPDF);
                            }
                            f += beta * Tr(thickness, bs->wi) * fExit * wt;
                        }
                    }
                }
            }
        }

        return (nSamples > 1) ? (f / nSamples) : f;
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        if (!IsTransmissive(bottom.Flags()) && !SameHemisphere(wo, wi)) {
            *pdf = 0;
            return SampledSpectrum(0.f);
        }
        SampledSpectrum val = f(wo, wi, mode);
        *pdf = val ? PDF(wo, wi, mode, BxDFReflTransFlags::All) : Float(0);
        return val;
    }

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(
        Vector3f wo, Float uc, Point2f u, TransportMode mode,
        BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        CHECK(sampleFlags == BxDFReflTransFlags::All);  // for now
        // Set _wo_ for layered BSDF sampling
        bool flipWi = false;
        if constexpr (twoSided) {
            if (wo.z < 0) {
                wo = -wo;
                flipWi = true;
            }
        }

        // Sample BSDF at entrance interface to get initial direction _w_
        const bool enteredTop = twoSided ? true : (wo.z > 0);
        pstd::optional<BSDFSample> bs;
        if constexpr (twoSided) {
            bs = top.Sample_f(wo, uc, u, mode);
        } else {
            bs = enteredTop ? top.Sample_f(wo, uc, u, mode)
                            : bottom.Sample_f(wo, uc, u, mode);
        }
        if (!bs || !bs->f || bs->pdf == 0 || bs->wi.z == 0)
            return {};
        if (bs->IsReflection()) {
            if (flipWi)
                bs->wi = -bs->wi;
            bs->pdfIsProportional = true;
            return bs;
        }
        Vector3f w = bs->wi;
        bool specularPath = bs->IsSpecular();

        // Declare _RNG_ for layered BSDF sampling
        RNG rng(Hash(GetOptions().seed, wo), Hash(uc, u));
        auto r = [&rng]() {
            return std::min<Float>(rng.Uniform<Float>(), OneMinusEpsilon);
        };

        // Declare common variables for layered BSDF sampling
        SampledSpectrum f = bs->f * AbsCosTheta(bs->wi);
        Float pdf = bs->pdf;
        Float z = enteredTop ? thickness : 0;
        HGPhaseFunction phase(g);

        for (int depth = 0; depth < maxDepth; ++depth) {
            // Follow random walk through layers to sample layered BSDF
            // Possibly terminate layered BSDF sampling with Russian Roulette
            Float rrBeta = f.MaxComponentValue() / pdf;
            if (depth > 3 && rrBeta < 0.25f) {
                Float q = std::max<Float>(0, 1 - rrBeta);
                if (r() < q)
                    return {};
                pdf *= 1 - q;
            }
            if (w.z == 0)
                return {};

            if (albedo) {
                // Sample potential scattering event in layered medium
                Float sigma_t = 1;
                Float dz = SampleExponential(r(), sigma_t / AbsCosTheta(w));
                Float zp = w.z > 0 ? (z + dz) : (z - dz);
                CHECK_RARE(1e-5, zp == z);
                if (zp == z)
                    return {};
                if (0 < zp && zp < thickness) {
                    // Update path state for valid scattering event between interfaces
                    pstd::optional<PhaseFunctionSample> ps =
                        phase.Sample_p(-w, Point2f(r(), r()));
                    if (!ps || ps->pdf == 0 || ps->wi.z == 0)
                        return {};
                    f *= albedo * ps->p;
                    pdf *= ps->pdf;
                    specularPath = false;
                    w = ps->wi;
                    z = zp;

                    continue;
                }
                z = Clamp(zp, 0, thickness);
                if (z == 0)
                    DCHECK_LT(w.z, 0);
                else
                    DCHECK_GT(w.z, 0);

            } else {
                // Advance to the other layer interface
                z = (z == thickness) ? 0 : thickness;
                f *= Tr(thickness, w);
            }
            // Initialize _interface_ for current interface surface
#ifdef interface  // That's enough out of you, Windows.
#undef interface
#endif
            TopOrBottomBxDF<TopBxDF, BottomBxDF> interface;
            if (z == 0)
                interface = &bottom;
            else
                interface = &top;

            // Sample interface BSDF to determine new path direction
            Float uc = r();
            Point2f u(r(), r());
            pstd::optional<BSDFSample> bs = interface.Sample_f(-w, uc, u, mode);
            if (!bs || !bs->f || bs->pdf == 0 || bs->wi.z == 0)
                return {};
            f *= bs->f;
            pdf *= bs->pdf;
            specularPath &= bs->IsSpecular();
            w = bs->wi;

            // Return _BSDFSample_ if path has left the layers
            if (bs->IsTransmission()) {
                BxDFFlags flags = SameHemisphere(wo, w) ? BxDFFlags::Reflection
                                                        : BxDFFlags::Transmission;
                flags |= specularPath ? BxDFFlags::Specular : BxDFFlags::Glossy;
                if (flipWi)
                    w = -w;
                return BSDFSample(f, w, pdf, flags, 1.f, true);
            }

            // Scale _f_ by cosine term after scattering at the interface
            f *= AbsCosTheta(bs->wi);
        }
        return {};
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags = BxDFReflTransFlags::All) const {
        CHECK(sampleFlags == BxDFReflTransFlags::All);  // for now
        // Set _wo_ and _wi_ for layered BSDF evaluation
        if constexpr (twoSided) {
            if (wo.z < 0) {
                wo = -wo;
                wi = -wi;
            }
        }

        // Declare _RNG_ for layered PDF evaluation
        RNG rng(Hash(GetOptions().seed, wi), Hash(wo));
        auto r = [&rng]() {
            return std::min<Float>(rng.Uniform<Float>(), OneMinusEpsilon);
        };

        // Update _pdfSum_ for reflection at the entrance layer
        const bool enteredTop = twoSided ? true : (wo.z > 0);
        const bool sameHemi = SameHemisphere(wo, wi);
        Float pdfSum = 0;
        if (sameHemi) {
            auto reflFlag = BxDFReflTransFlags::Reflection;
            Float enterPDF = enteredTop ? top.PDF(wo, wi, mode, reflFlag)
                                        : bottom.PDF(wo, wi, mode, reflFlag);
            pdfSum += (nSamples > 1) ? (nSamples * enterPDF) : enterPDF;
        }

        for (int s = 0; s < nSamples; ++s) {
            // Evaluate layered BSDF PDF sample
            if (sameHemi) {
                // Evaluate TRT term for PDF estimate
                TopOrBottomBxDF<TopBxDF, BottomBxDF> rInterface, tInterface;
                if (enteredTop) {
                    rInterface = &bottom;
                    tInterface = &top;
                } else {
                    rInterface = &top;
                    tInterface = &bottom;
                }
                // Sample _tInterface_ to get direction into the layers
                // Keep the component draws and argument order even for forced
                // transmission. Later MIS samples depend on this RNG position.
                auto wos = tInterface.SampleTransmission(wo, r(), {r(), r()}, mode);
                auto wis = tInterface.SampleTransmission(wi, r(), {r(), r()}, !mode);

                // Update _pdfSum_ accounting for TRT scattering events
                if (wos.pdf > 0 && wis.pdf > 0) {
                    if (!IsNonSpecular(tInterface.Flags()))
                        pdfSum += rInterface.PDF(-wos.wi, -wis.wi, mode);
                    else {
                        // Use multiple importance sampling to estimate PDF product
                        pstd::optional<BSDFSample> rs =
                            rInterface.Sample_f(-wos.wi, r(), {r(), r()}, mode);
                        if (rs && rs->f && rs->pdf > 0) {
                            if (!IsNonSpecular(rInterface.Flags()))
                                pdfSum += tInterface.PDF(-rs->wi, wi, mode);
                            else {
                                // Compute MIS-weighted estimate of Equation
                                // (\ref{eq:pdf-triple-canceled-one})
                                Float rPDF = rInterface.PDF(-wos.wi, -wis.wi, mode);
                                Float wt = PowerHeuristic(1, wis.pdf, 1, rPDF);
                                pdfSum += wt * rPDF;

                                Float tPDF = tInterface.PDF(-rs->wi, wi, mode);
                                wt = PowerHeuristic(1, rs->pdf, 1, tPDF);
                                pdfSum += wt * tPDF;
                            }
                        }
                    }
                }

            } else {
                // Evaluate TT term for PDF estimate
                TopOrBottomBxDF<TopBxDF, BottomBxDF> toInterface, tiInterface;
                if (enteredTop) {
                    toInterface = &top;
                    tiInterface = &bottom;
                } else {
                    toInterface = &bottom;
                    tiInterface = &top;
                }

                Float uc = r();
                Point2f u(r(), r());
                pstd::optional<BSDFSample> wos = toInterface.Sample_f(wo, uc, u, mode);
                if (!wos || !wos->f || wos->pdf == 0 || wos->wi.z == 0 ||
                    wos->IsReflection())
                    continue;

                uc = r();
                u = Point2f(r(), r());
                pstd::optional<BSDFSample> wis = tiInterface.Sample_f(wi, uc, u, !mode);
                if (!wis || !wis->f || wis->pdf == 0 || wis->wi.z == 0 ||
                    wis->IsReflection())
                    continue;

                if (IsSpecular(toInterface.Flags()))
                    pdfSum += tiInterface.PDF(-wos->wi, wi, mode);
                else if (IsSpecular(tiInterface.Flags()))
                    pdfSum += toInterface.PDF(wo, -wis->wi, mode);
                else
                    pdfSum += (toInterface.PDF(wo, -wis->wi, mode) +
                               tiInterface.PDF(-wos->wi, wi, mode)) /
                              2;
            }
        }
        // Return mixture of PDF estimate and constant PDF
        Float avgPDF = (nSamples > 1) ? (pdfSum / nSamples) : pdfSum;
        return Lerp(0.9f, 1 / (4 * Pi), avgPDF);
    }

  private:
    // LayeredBxDF Private Methods
    PBRT_CPU_GPU
    static Float Tr(Float dz, Vector3f w) {
        if (std::abs(dz) <= std::numeric_limits<Float>::min())
            return 1;
        return FastExp(-std::abs(dz / w.z));
    }

    // LayeredBxDF Private Members
    TopBxDF top;
    BottomBxDF bottom;
    Float thickness, g;
    SampledSpectrum albedo;
    int maxDepth, nSamples;
};

// CoatedDiffuseBxDF Definition
class CoatedDiffuseBxDF : public LayeredBxDF<DielectricBxDF, DiffuseBxDF, true> {
  public:
    // CoatedDiffuseBxDF Public Methods
    using LayeredBxDF::LayeredBxDF;
    PBRT_CPU_GPU
    static constexpr const char *Name() { return "CoatedDiffuseBxDF"; }
};

// CoatedConductorBxDF Definition
class CoatedConductorBxDF : public LayeredBxDF<DielectricBxDF, ConductorBxDF, true> {
  public:
    // CoatedConductorBxDF Public Methods
    PBRT_CPU_GPU
    static constexpr const char *Name() { return "CoatedConductorBxDF"; }
    using LayeredBxDF::LayeredBxDF;
};

// Precomputed constant hair parameters shared across intersections
struct HairBxDFPrecomputed {
    Float eta = 1.55f, invEta = 1.f / 1.55f, beta_m = 0.3f, beta_n = 0.3f;
    alignas(16) Float v[4] = {};
    alignas(16) Float invV[4] = {};
    alignas(16) Float mpConst[4] = {};
    alignas(16) Float expNeg2InvV[4] = {};
    Float s = 0, invS = 0, invSLogisticNorm = 0;
    Float sin2kAlpha[3] = {}, cos2kAlpha[3] = {};
    uint8_t smallVMaskBits = 0;

    PBRT_CPU_GPU
    void Init(Float etaIn, Float betaM, Float betaN, Float alpha);
};

// HairBxDF Definition
class alignas(16) HairBxDF {
  public:
    // HairBxDF Public Methods
    HairBxDF() = default;
    PBRT_CPU_GPU
    HairBxDF(Float h, Float eta, const SampledSpectrum &sigma_a, Float beta_m,
             Float beta_n, Float alpha);
    PBRT_CPU_GPU
    HairBxDF(Float h, const HairBxDFPrecomputed &pre, const SampledSpectrum &sigma_a);
    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const;
    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(Vector3f wo, Float uc, Point2f u,
                                        TransportMode mode,
                                        BxDFReflTransFlags sampleFlags) const;
    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags) const;

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && \
    defined(__SSE2__) && !defined(PBRT_CONSERVATIVE_FP)
        Float sinTheta_o = wo.x;
        Float cosTheta_o = SafeSqrt(1 - Sqr(sinTheta_o));
        Float sinTheta_i = wi.x;
        Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));
        Float cphi = wo.y * wi.y + wo.z * wi.z;
        Float sphi = wo.y * wi.z - wo.z * wi.y;
        Float phi = (cphi != 0 || sphi != 0)
                        ? std::atan2(sphi, cphi)
                        : (std::atan2(wi.z, wi.y) - std::atan2(wo.z, wo.y));

        Float sinTheta_t = sinTheta_o * invEta;
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta_t));
        Float etap = SafeSqrt(Sqr(eta) - Sqr(sinTheta_o)) / cosTheta_o;
        Float sinGamma_t = h / etap;
        Float cosGamma_t = SafeSqrt(1 - Sqr(sinGamma_t));
        Float gamma_t = SafeASin(sinGamma_t);

        __m128 ap0, ap1, ap2, ap3, apPDF4;
        ComputeAp4AndPDF(cosTheta_o, cosTheta_t, cosGamma_t, ap0, ap1, ap2, ap3, apPDF4);

        __m128 mpnp = EvalMpNp4(sinTheta_o, cosTheta_o, sinTheta_i, cosTheta_i, phi,
                                gamma_t);
        *pdf = HSum4(_mm_mul_ps(mpnp, apPDF4));

        __m128 fvec = CombineApMpNp4(mpnp, ap0, ap1, ap2, ap3);
        Float absCosWi = AbsCosTheta(wi);
        if (absCosWi > 0)
            fvec = _mm_div_ps(fvec, _mm_set1_ps(absCosWi));
        SampledSpectrum fsum;
        _mm_storeu_ps(&fsum[0], fvec);
        DCHECK(!IsInf(fsum.Average()) && !IsNaN(fsum.Average()));
        return fsum;
#else
        Float sinTheta_o = wo.x;
        Float cosTheta_o = SafeSqrt(1 - Sqr(sinTheta_o));
        Float phi_o = std::atan2(wo.z, wo.y);

        Float sinTheta_i = wi.x;
        Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));
        Float phi_i = std::atan2(wi.z, wi.y);

        Float sinTheta_t = sinTheta_o * invEta;
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta_t));
        Float etap = SafeSqrt(Sqr(eta) - Sqr(sinTheta_o)) / cosTheta_o;
        Float sinGamma_t = h / etap;
        Float cosGamma_t = SafeSqrt(1 - Sqr(sinGamma_t));
        Float gamma_t = SafeASin(sinGamma_t);

        SampledSpectrum T = Exp(-sigma_a * (2 * cosGamma_t / cosTheta_t));
        pstd::array<SampledSpectrum, pMax + 1> ap = Ap(cosTheta_o, eta, h, T);
        pstd::array<Float, pMax + 1> apPDF;
        Float sumY = 0;
        for (int i = 0; i <= pMax; ++i) {
            apPDF[i] = ap[i].Average();
            sumY += apPDF[i];
        }
        Float invSumY = 1 / sumY;
        for (int i = 0; i <= pMax; ++i)
            apPDF[i] *= invSumY;

        Float phi = phi_i - phi_o;
        SampledSpectrum fsum(0.);
        Float pdfSum = 0;
        for (int p = 0; p < pMax; ++p) {
            Float sinThetap_o, cosThetap_o;
            if (p == 0) {
                sinThetap_o = sinTheta_o * cos2kAlpha[1] - cosTheta_o * sin2kAlpha[1];
                cosThetap_o = cosTheta_o * cos2kAlpha[1] + sinTheta_o * sin2kAlpha[1];
            } else if (p == 1) {
                sinThetap_o = sinTheta_o * cos2kAlpha[0] + cosTheta_o * sin2kAlpha[0];
                cosThetap_o = cosTheta_o * cos2kAlpha[0] - sinTheta_o * sin2kAlpha[0];
            } else if (p == 2) {
                sinThetap_o = sinTheta_o * cos2kAlpha[2] + cosTheta_o * sin2kAlpha[2];
                cosThetap_o = cosTheta_o * cos2kAlpha[2] - sinTheta_o * sin2kAlpha[2];
            } else {
                sinThetap_o = sinTheta_o;
                cosThetap_o = cosTheta_o;
            }
            cosThetap_o = std::abs(cosThetap_o);
            Float mpnp =
                MpFast(p, cosTheta_i, cosThetap_o, sinTheta_i, sinThetap_o) *
                NpFast(phi, p, gamma_t);
            fsum += mpnp * ap[p];
            pdfSum += mpnp * apPDF[p];
        }
        Float mpMax =
            MpFast(pMax, cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o) * Inv2Pi;
        fsum += mpMax * ap[pMax];
        pdfSum += mpMax * apPDF[pMax];

        if (AbsCosTheta(wi) > 0)
            fsum /= AbsCosTheta(wi);
        DCHECK(!IsInf(fsum.Average()) && !IsNaN(fsum.Average()));
        *pdf = pdfSum;
        return fsum;
#endif
    }

    PBRT_CPU_GPU
    void Regularize() {}

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "HairBxDF"; }
    std::string ToString() const;

    PBRT_CPU_GPU
    BxDFFlags Flags() const { return BxDFFlags::GlossyReflection; }

    PBRT_CPU_GPU
    static RGBUnboundedSpectrum SigmaAFromConcentration(Float ce, Float cp);
    PBRT_CPU_GPU
    static SampledSpectrum SigmaAFromReflectance(const SampledSpectrum &c, Float beta_n,
                                                 const SampledWavelengths &lambda);

  private:
    // HairBxDF Constants
    static constexpr int pMax = 3;

    // HairBxDF Private Methods
    PBRT_CPU_GPU static Float Mp(Float cosTheta_i, Float cosTheta_o, Float sinTheta_i,
                                 Float sinTheta_o, Float v) {
        Float a = cosTheta_i * cosTheta_o / v, b = sinTheta_i * sinTheta_o / v;
        Float mp = (v <= .1)
                       ? (FastExp(LogI0(a) - b - 1 / v + 0.6931f + std::log(1 / (2 * v))))
                       : (FastExp(-b) * I0(a)) / (std::sinh(1 / v) * 2 * v);
        DCHECK(!IsInf(mp) && !IsNaN(mp));
        return mp;
    }

    PBRT_CPU_GPU Float MpFast(int p, Float cosTheta_i, Float cosTheta_o, Float sinTheta_i,
                              Float sinTheta_o) const {
        Float iv = invV[p];
        Float a = cosTheta_i * cosTheta_o * iv, b = sinTheta_i * sinTheta_o * iv;
        Float mp = (v[p] <= .1f) ? FastExp(LogI0(a) - b + mpConst[p])
                                 : (FastExp(-b) * I0(a) * mpConst[p]);
        DCHECK(!IsInf(mp) && !IsNaN(mp));
        return mp;
    }

    PBRT_CPU_GPU static pstd::array<SampledSpectrum, pMax + 1> Ap(Float cosTheta_o,
                                                                  Float eta, Float h,
                                                                  SampledSpectrum T) {
        pstd::array<SampledSpectrum, pMax + 1> ap;
        // Compute $p=0$ attenuation at initial cylinder intersection
        Float cosGamma_o = SafeSqrt(1 - Sqr(h));
        Float cosTheta = cosTheta_o * cosGamma_o;
        Float f = FrDielectric(cosTheta, eta);
        ap[0] = SampledSpectrum(f);

        // Compute $p=1$ attenuation term
        ap[1] = Sqr(1 - f) * T;

        // Compute attenuation terms up to $p=_pMax_$
        for (int p = 2; p < pMax; ++p)
            ap[p] = ap[p - 1] * T * f;

        // Compute attenuation term accounting for remaining orders of scattering
        if (1 - T * f)
            ap[pMax] = ap[pMax - 1] * f * T / (1 - T * f);

        return ap;
    }

    PBRT_CPU_GPU static inline Float Phi(int p, Float gamma_o, Float gamma_t) {
        return 2 * p * gamma_t - 2 * gamma_o + p * Pi;
    }

    PBRT_CPU_GPU static inline Float Np(Float phi, int p, Float s, Float gamma_o,
                                        Float gamma_t) {
        Float dphi = phi - Phi(p, gamma_o, gamma_t);
        // Remap _dphi_ to $[-\pi,\pi]$
        while (dphi > Pi)
            dphi -= 2 * Pi;
        while (dphi < -Pi)
            dphi += 2 * Pi;

        return TrimmedLogistic(dphi, s, -Pi, Pi);
    }

    PBRT_CPU_GPU inline Float NpFast(Float phi, int p, Float gamma_t) const {
        Float dphi = phi - Phi(p, gamma_o, gamma_t);
        while (dphi > Pi)
            dphi -= 2 * Pi;
        while (dphi < -Pi)
            dphi += 2 * Pi;
        Float e = std::exp(-std::abs(dphi) * invS);
        return e * invSLogisticNorm / Sqr(1 + e);
    }

    PBRT_CPU_GPU
    pstd::array<Float, pMax + 1> ApPDF(Float cosTheta_o) const;

#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && \
    defined(__SSE2__) && !defined(PBRT_CONSERVATIVE_FP)
    static inline float HSum4(__m128 x) {
        __m128 shuf = _mm_shuffle_ps(x, x, _MM_SHUFFLE(2, 3, 0, 1));
        __m128 sums = _mm_add_ps(x, shuf);
        shuf = _mm_movehl_ps(shuf, sums);
        return _mm_cvtss_f32(_mm_add_ss(sums, shuf));
    }

    inline void ComputeAp4(float cosTheta_o, float cosTheta_t, float cosGamma_t,
                           __m128 &ap0, __m128 &ap1, __m128 &ap2, __m128 &ap3) const {
        static_assert(NSpectrumSamples == 4 && pMax == 3,
                      "SIMD HairBxDF requires 4 spectrum samples and pMax == 3");
        float scale = -2.f * cosGamma_t / cosTheta_t;
        __m128 sig = _mm_setr_ps(sigma_a[0], sigma_a[1], sigma_a[2], sigma_a[3]);
        __m128 T = Exp4(_mm_mul_ps(sig, _mm_set1_ps(scale)));

        float f = FrDielectric(cosTheta_o * cosGamma_o, eta);
        ap0 = _mm_set1_ps(f);
        ap1 = _mm_mul_ps(_mm_set1_ps(Sqr(1.f - f)), T);
        __m128 Tf = _mm_mul_ps(T, ap0);
        ap2 = _mm_mul_ps(ap1, Tf);
        __m128 denom = _mm_sub_ps(_mm_set1_ps(1.f), Tf);
        __m128 posMask = _mm_cmpgt_ps(denom, _mm_setzero_ps());
        __m128 safeDenom = Select4(posMask, denom, _mm_set1_ps(1.f));
        ap3 = _mm_and_ps(posMask, _mm_div_ps(_mm_mul_ps(ap2, Tf), safeDenom));
    }

    inline void ComputeAp4AndPDF(float cosTheta_o, float cosTheta_t, float cosGamma_t,
                                 __m128 &ap0, __m128 &ap1, __m128 &ap2, __m128 &ap3,
                                 __m128 &apPDF4) const {
        ComputeAp4(cosTheta_o, cosTheta_t, cosGamma_t, ap0, ap1, ap2, ap3);
        __m128 t0 = ap0, t1 = ap1, t2 = ap2, t3 = ap3;
        _MM_TRANSPOSE4_PS(t0, t1, t2, t3);
        __m128 sum4 = _mm_add_ps(_mm_add_ps(t0, t1), _mm_add_ps(t2, t3));
        float total = HSum4(sum4);
        apPDF4 = _mm_mul_ps(sum4, _mm_set1_ps(1.f / total));
    }

    inline __m128 EvalMp4(float sinTheta_i, float cosTheta_i, __m128 sinThetap_o,
                          __m128 cosThetap_o) const {
        __m128 iv = _mm_loadu_ps(invV);
        __m128 a = _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(cosTheta_i), cosThetap_o), iv);
        __m128 b = _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(sinTheta_i), sinThetap_o), iv);
        __m128 negB = _mm_sub_ps(_mm_setzero_ps(), b);
        __m128 mc = _mm_loadu_ps(mpConst);

        if (smallVMaskBits == 0) {
            return _mm_mul_ps(_mm_mul_ps(FastExp4(negB), I0_4(a)), mc);
        }
        if (smallVMaskBits == 0xFu) {
            return FastExp4(_mm_add_ps(_mm_sub_ps(LogI0_4(a), b), mc));
        }

        // Mixed v <= 0.1 and v > 0.1 lobes: single I0_4, single Log4, single FastExp4!
        __m128 smallMask =
            _mm_cmple_ps(_mm_loadu_ps(v), _mm_set1_ps(0.1f));
        __m128 gt12 = _mm_cmpgt_ps(a, _mm_set1_ps(12.f));
        __m128 i0 = I0_4(_mm_min_ps(a, _mm_set1_ps(12.f)));
        __m128 aSafe = _mm_max_ps(a, _mm_set1_ps(12.f));
        __m128 logVal = Log4(Select4(gt12, aSafe, i0));
        __m128 largeLog = _mm_add_ps(
            aSafe,
            _mm_mul_ps(_mm_set1_ps(0.5f),
                       _mm_add_ps(_mm_sub_ps(_mm_set1_ps(-1.8378770664093453f), logVal),
                                  _mm_div_ps(_mm_set1_ps(0.125f), aSafe))));
        __m128 logI0 = Select4(gt12, largeLog, logVal);

        __m128 expArg = Select4(smallMask, _mm_add_ps(_mm_sub_ps(logI0, b), mc), negB);
        __m128 expVal = FastExp4(expArg);
        return Select4(smallMask, expVal, _mm_mul_ps(_mm_mul_ps(expVal, i0), mc));
    }

    inline __m128 EvalNp4(float phi, float gamma_t) const {
        float twoGo = 2.f * gamma_o;
        float step = 2.f * gamma_t + Pi;
        // dphi for p = 0, 1, 2 (lane 3 overwritten with Inv2Pi below)
        __m128 base = _mm_setr_ps(-twoGo, step - twoGo, 2.f * step - twoGo, 0.f);
        __m128 dphi = _mm_sub_ps(_mm_set1_ps(phi), base);
        // Branchless range reduction into [-Pi, Pi]
        __m128 k = Round4(_mm_mul_ps(dphi, _mm_set1_ps(Inv2Pi)));
        dphi = _mm_sub_ps(dphi, _mm_mul_ps(k, _mm_set1_ps(2.f * Pi)));
        __m128 absDphi = _mm_andnot_ps(_mm_set1_ps(-0.0f), dphi);
        __m128 e = Exp4(_mm_mul_ps(_mm_sub_ps(_mm_setzero_ps(), absDphi),
                                   _mm_set1_ps(invS)));
        __m128 onePlusE = _mm_add_ps(_mm_set1_ps(1.f), e);
        __m128 np = _mm_div_ps(_mm_mul_ps(e, _mm_set1_ps(invSLogisticNorm)),
                               _mm_mul_ps(onePlusE, onePlusE));
        // Overwrite lane 3 with Inv2Pi
        __m128 lane3Mask =
            _mm_castsi128_ps(_mm_setr_epi32(0, 0, 0, -1));
        return Select4(lane3Mask, _mm_set1_ps(Inv2Pi), np);
    }

    inline __m128 EvalMpNp4(float sinTheta_o, float cosTheta_o, float sinTheta_i,
                            float cosTheta_i, float phi, float gamma_t) const {
        float s0 = sinTheta_o * cos2kAlpha[1] - cosTheta_o * sin2kAlpha[1];
        float c0 = cosTheta_o * cos2kAlpha[1] + sinTheta_o * sin2kAlpha[1];
        float s1 = sinTheta_o * cos2kAlpha[0] + cosTheta_o * sin2kAlpha[0];
        float c1 = cosTheta_o * cos2kAlpha[0] - sinTheta_o * sin2kAlpha[0];
        float s2 = sinTheta_o * cos2kAlpha[2] + cosTheta_o * sin2kAlpha[2];
        float c2 = cosTheta_o * cos2kAlpha[2] - sinTheta_o * sin2kAlpha[2];
        __m128 sinThetap_o = _mm_setr_ps(s0, s1, s2, sinTheta_o);
        __m128 cosThetap_o =
            _mm_andnot_ps(_mm_set1_ps(-0.0f), _mm_setr_ps(c0, c1, c2, cosTheta_o));
        return _mm_mul_ps(EvalMp4(sinTheta_i, cosTheta_i, sinThetap_o, cosThetap_o),
                          EvalNp4(phi, gamma_t));
    }

    static inline __m128 CombineApMpNp4(__m128 mpnp, __m128 ap0, __m128 ap1, __m128 ap2,
                                        __m128 ap3) {
        __m128 w0 = _mm_shuffle_ps(mpnp, mpnp, _MM_SHUFFLE(0, 0, 0, 0));
        __m128 w1 = _mm_shuffle_ps(mpnp, mpnp, _MM_SHUFFLE(1, 1, 1, 1));
        __m128 w2 = _mm_shuffle_ps(mpnp, mpnp, _MM_SHUFFLE(2, 2, 2, 2));
        __m128 w3 = _mm_shuffle_ps(mpnp, mpnp, _MM_SHUFFLE(3, 3, 3, 3));
        return _mm_add_ps(_mm_add_ps(_mm_mul_ps(w0, ap0), _mm_mul_ps(w1, ap1)),
                          _mm_add_ps(_mm_mul_ps(w2, ap2), _mm_mul_ps(w3, ap3)));
    }
#endif

    // HairBxDF Private Members
    Float v[pMax + 1];
    Float invV[pMax + 1];
    Float mpConst[pMax + 1];
    Float expNeg2InvV[pMax + 1];
    Float h, eta, invEta;
    SampledSpectrum sigma_a;
    Float beta_m, beta_n;
    Float s, invS, invSLogisticNorm;
    Float gamma_o, cosGamma_o;
    Float sin2kAlpha[pMax], cos2kAlpha[pMax];
    uint8_t smallVMaskBits = 0;
};

// MeasuredBxDF Definition
class MeasuredBxDF {
  public:
    // MeasuredBxDF Public Methods
    MeasuredBxDF() = default;
    PBRT_CPU_GPU
    MeasuredBxDF(const MeasuredBxDFData *brdf, const SampledWavelengths &lambda)
        : brdf(brdf), lambda(lambda) {}

    static MeasuredBxDFData *BRDFDataFromFile(const std::string &filename,
                                              Allocator alloc);

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const;

    PBRT_CPU_GPU
    pstd::optional<BSDFSample> Sample_f(Vector3f wo, Float uc, Point2f u,
                                        TransportMode mode,
                                        BxDFReflTransFlags sampleFlags) const;
    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags) const;

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        SampledSpectrum val = f(wo, wi, mode);
        *pdf = val ? PDF(wo, wi, mode, BxDFReflTransFlags::All) : Float(0);
        return val;
    }

    PBRT_CPU_GPU
    void Regularize() {}

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "MeasuredBxDF"; }

    std::string ToString() const;

    PBRT_CPU_GPU
    BxDFFlags Flags() const { return (BxDFFlags::Reflection | BxDFFlags::Glossy); }

  private:
    // MeasuredBxDF Private Methods
    PBRT_CPU_GPU
    static Float theta2u(Float theta) { return std::sqrt(theta * (2 / Pi)); }
    PBRT_CPU_GPU
    static Float phi2u(Float phi) { return phi * (1 / (2 * Pi)) + .5f; }

    PBRT_CPU_GPU
    static Float u2theta(Float u) { return Sqr(u) * (Pi / 2.f); }
    PBRT_CPU_GPU
    static Float u2phi(Float u) { return (2.f * u - 1.f) * Pi; }

    // MeasuredBxDF Private Members
    const MeasuredBxDFData *brdf;
    SampledWavelengths lambda;
};

// NormalizedFresnelBxDF Definition
class NormalizedFresnelBxDF {
  public:
    // NormalizedFresnelBxDF Public Methods
    NormalizedFresnelBxDF() = default;
    PBRT_CPU_GPU
    NormalizedFresnelBxDF(Float eta) : eta(eta) {}

    PBRT_CPU_GPU
    BSDFSample Sample_f(Vector3f wo, Float uc, Point2f u, TransportMode mode,
                        BxDFReflTransFlags sampleFlags) const {
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            return {};

        // Cosine-sample the hemisphere, flipping the direction if necessary
        Vector3f wi = SampleCosineHemisphere(u);
        if (wo.z < 0)
            wi.z *= -1;
        return BSDFSample(f(wo, wi, mode), wi, PDF(wo, wi, mode, sampleFlags),
                          BxDFFlags::DiffuseReflection);
    }

    PBRT_CPU_GPU
    Float PDF(Vector3f wo, Vector3f wi, TransportMode mode,
              BxDFReflTransFlags sampleFlags) const {
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            return 0;
        return SameHemisphere(wo, wi) ? AbsCosTheta(wi) * InvPi : 0;
    }

    PBRT_CPU_GPU
    void Regularize() {}

    PBRT_CPU_GPU
    static constexpr const char *Name() { return "NormalizedFresnelBxDF"; }

    std::string ToString() const;

    PBRT_CPU_GPU
    BxDFFlags Flags() const {
        return BxDFFlags(BxDFFlags::Reflection | BxDFFlags::Diffuse);
    }

    PBRT_CPU_GPU
    SampledSpectrum f(Vector3f wo, Vector3f wi, TransportMode mode) const {
        if (!SameHemisphere(wo, wi))
            return SampledSpectrum(0.f);
        // Compute $\Sw$ factor for BSSRDF value
        Float c = 1 - 2 * FresnelMoment1(1 / eta);
        SampledSpectrum f((1 - FrDielectric(CosTheta(wi), eta)) / (c * Pi));

        // Update BSSRDF transmission term to account for adjoint light transport
        if (mode == TransportMode::Radiance)
            f *= Sqr(eta);

        return f;
    }

    PBRT_CPU_GPU
    SampledSpectrum f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                              TransportMode mode = TransportMode::Radiance) const {
        if (!SameHemisphere(wo, wi)) {
            *pdf = 0;
            return SampledSpectrum(0.f);
        }
        *pdf = AbsCosTheta(wi) * InvPi;
        Float c = 1 - 2 * FresnelMoment1(1 / eta);
        SampledSpectrum val((1 - FrDielectric(CosTheta(wi), eta)) / (c * Pi));
        if (mode == TransportMode::Radiance)
            val *= Sqr(eta);
        return val;
    }

  private:
    Float eta;
};

PBRT_CPU_GPU inline SampledSpectrum BxDF::f(Vector3f wo, Vector3f wi, TransportMode mode) const {
    auto f = [&](auto ptr) -> SampledSpectrum { return ptr->f(wo, wi, mode); };
    return Dispatch(f);
}

PBRT_CPU_GPU inline SampledSpectrum BxDF::f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                                                    TransportMode mode) const {
    auto fn = [&](auto ptr) -> SampledSpectrum {
        return ptr->f_and_PDF(wo, wi, pdf, mode);
    };
    return Dispatch(fn);
}

PBRT_CPU_GPU inline pstd::optional<BSDFSample> BxDF::Sample_f(Vector3f wo, Float uc, Point2f u,
                                                 TransportMode mode,
                                                 BxDFReflTransFlags sampleFlags) const {
    auto sample_f = [&](auto ptr) -> pstd::optional<BSDFSample> {
        return ptr->Sample_f(wo, uc, u, mode, sampleFlags);
    };
    return Dispatch(sample_f);
}

PBRT_CPU_GPU inline Float BxDF::PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                       BxDFReflTransFlags sampleFlags) const {
    auto pdf = [&](auto ptr) { return ptr->PDF(wo, wi, mode, sampleFlags); };
    return Dispatch(pdf);
}

PBRT_CPU_GPU inline BxDFFlags BxDF::Flags() const {
    auto flags = [&](auto ptr) { return ptr->Flags(); };
    return Dispatch(flags);
}

PBRT_CPU_GPU inline void BxDF::Regularize() {
    auto regularize = [&](auto ptr) { ptr->Regularize(); };
    return Dispatch(regularize);
}

extern template class LayeredBxDF<DielectricBxDF, DiffuseBxDF, true>;
extern template class LayeredBxDF<DielectricBxDF, ConductorBxDF, true>;

}  // namespace pbrt

#endif  // PBRT_BXDFS_H
