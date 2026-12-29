// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_BSSRDF_H
#define PBRT_BSSRDF_H

#include <pbrt/pbrt.h>

#include <pbrt/base/bssrdf.h>
#include <pbrt/bsdf.h>
#include <pbrt/interaction.h>
#include <pbrt/util/check.h>
#include <pbrt/util/cpumath.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/scattering.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/taggedptr.h>
#include <pbrt/util/vecmath.h>

#include <string>

namespace pbrt {

// BSSRDFSample Definition
struct BSSRDFSample {
    SampledSpectrum Sp, pdf;
    BSDF Sw;
    Vector3f wo;
};

// SubsurfaceInteraction Definition
struct SubsurfaceInteraction {
    // SubsurfaceInteraction Public Methods
    SubsurfaceInteraction() = default;
    PBRT_CPU_GPU
    SubsurfaceInteraction(const SurfaceInteraction &si)
        : pi(si.pi),
          n(si.n),
          dpdu(si.dpdu),
          dpdv(si.dpdv),
          ns(si.shading.n),
          dpdus(si.shading.dpdu),
          dpdvs(si.shading.dpdv) {}

    PBRT_CPU_GPU
    operator SurfaceInteraction() const {
        SurfaceInteraction si;
        si.pi = pi;
        si.n = n;
        si.dpdu = dpdu;
        si.dpdv = dpdv;
        si.shading.n = ns;
        si.shading.dpdu = dpdus;
        si.shading.dpdv = dpdvs;
        return si;
    }

    PBRT_CPU_GPU
    Point3f p() const { return Point3f(pi); }

    // SubsurfaceInteraction Public Members
    Point3fi pi;
    Normal3f n, ns;
    Vector3f dpdu, dpdv, dpdus, dpdvs;
};

// BSSRDF Function Declarations
Float BeamDiffusionSS(Float sigma_s, Float sigma_a, Float g, Float eta, Float r);
Float BeamDiffusionMS(Float sigma_s, Float sigma_a, Float g, Float eta, Float r);

void ComputeBeamDiffusionBSSRDF(Float g, Float eta, BSSRDFTable *t);

// BSSRDFTable Definition
struct BSSRDFTable {
    // BSSRDFTable Public Members
    pstd::vector<Float> rhoSamples, radiusSamples;
    pstd::vector<Float> profile;
    pstd::vector<Float> rhoEff;
    pstd::vector<Float> profileCDF;

    // BSSRDFTable Public Methods
    BSSRDFTable(int nRhoSamples, int nRadiusSamples, Allocator alloc);

    std::string ToString() const;

    PBRT_CPU_GPU
    Float EvalProfile(int rhoIndex, int radiusIndex) const {
        CHECK(rhoIndex >= 0 && rhoIndex < rhoSamples.size());
        CHECK(radiusIndex >= 0 && radiusIndex < radiusSamples.size());
        return profile[rhoIndex * radiusSamples.size() + radiusIndex];
    }
};

// BSSRDFProbeSegment Definition
struct BSSRDFProbeSegment {
    // BSSRDFProbeSegment Public Methods
    BSSRDFProbeSegment() = default;
    PBRT_CPU_GPU
    BSSRDFProbeSegment(Point3f p0, Point3f p1) : p0(p0), p1(p1) {}

    Point3f p0, p1;
};

// TabulatedBSSRDF Definition
class TabulatedBSSRDF {
  public:
    // TabulatedBSSRDF Type Definitions
    using BxDF = NormalizedFresnelBxDF;

    // TabulatedBSSRDF Public Methods
    TabulatedBSSRDF() = default;
    PBRT_CPU_GPU
    TabulatedBSSRDF(Point3f po, Normal3f ns, Vector3f wo, Float eta,
                    const SampledSpectrum &sigma_a, const SampledSpectrum &sigma_s,
                    const BSSRDFTable *table)
        : po(po), wo(wo), eta(eta), ns(ns), table(table) {
        sigma_t = sigma_a + sigma_s;
        rho = SafeDiv(sigma_s, sigma_t);
    }

    PBRT_CPU_GPU
    SampledSpectrum Sp(Point3f pi) const { return Sr(Distance(po, pi)); }

    PBRT_CPU_GPU
    SampledSpectrum Sr(Float r) const {
        int rhoOffset[NSpectrumSamples];
        Float rhoWeights[NSpectrumSamples][4];
        PrecomputeRho(rhoOffset, rhoWeights, nullptr, false);
        return SrWithRho(r, rhoOffset, rhoWeights);
    }

    PBRT_CPU_GPU
    pstd::optional<Float> SampleSr(Float u) const {
        if (sigma_t[0] == 0)
            return {};
        return SampleCatmullRom2D(table->rhoSamples, table->radiusSamples, table->profile,
                                  table->profileCDF, rho[0], u) /
               sigma_t[0];
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_Sr(Float r) const {
        int rhoOffset[NSpectrumSamples];
        Float rhoWeights[NSpectrumSamples][4];
        Float rhoEff[NSpectrumSamples];
        PrecomputeRho(rhoOffset, rhoWeights, rhoEff, true);
        return PDF_SrWithRho(r, rhoOffset, rhoWeights, rhoEff);
    }

    PBRT_CPU_GPU
    pstd::optional<BSSRDFProbeSegment> SampleSp(Float u1, Point2f u2) const {
        // Choose projection axis for BSSRDF sampling
        Frame f;
        if (u1 < 0.25f)
            f = Frame::FromX(ns);
        else if (u1 < 0.5f)
            f = Frame::FromY(ns);
        else
            f = Frame::FromZ(ns);

        // Sample BSSRDF profile in polar coordinates
        pstd::optional<Float> r = SampleSr(u2[0]);
        if (!r)
            return {};
        Float phi = 2 * Pi * u2[1];

        // Compute BSSRDF profile bounds and intersection height
        pstd::optional<Float> r_max = SampleSr(0.999f);
        if (!r_max || *r >= *r_max)
            return {};
        Float l = 2 * std::sqrt(Sqr(*r_max) - Sqr(*r));

        // Return BSSRDF sampling ray segment
        Point3f pStart =
            po + *r * (f.x * math::cos(phi) + f.y * math::sin(phi)) - l * f.z / 2;
        Point3f pTarget = pStart + l * f.z;
        return BSSRDFProbeSegment{pStart, pTarget};
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_Sp(Point3f pi, Normal3f ni) const {
        int rhoOffset[NSpectrumSamples];
        Float rhoWeights[NSpectrumSamples][4];
        Float rhoEff[NSpectrumSamples];
        PrecomputeRho(rhoOffset, rhoWeights, rhoEff, true);
        return PDF_SpWithRho(pi, ni, rhoOffset, rhoWeights, rhoEff);
    }

    PBRT_CPU_GPU
    BSSRDFSample ProbeIntersectionToSample(const SubsurfaceInteraction &si,
                                           NormalizedFresnelBxDF *bxdf) const {
        *bxdf = NormalizedFresnelBxDF(eta);
        Vector3f wo = Vector3f(si.ns);
        BSDF bsdf(si.ns, si.dpdus, bxdf);
        int rhoOffset[NSpectrumSamples];
        Float rhoWeights[NSpectrumSamples][4];
        Float rhoEff[NSpectrumSamples];
        PrecomputeRho(rhoOffset, rhoWeights, rhoEff, true);
        Point3f pi = si.p();
        return BSSRDFSample{SrWithRho(Distance(po, pi), rhoOffset, rhoWeights),
                            PDF_SpWithRho(pi, si.n, rhoOffset, rhoWeights, rhoEff),
                            bsdf, wo};
    }

    std::string ToString() const;

  private:
    PBRT_CPU_GPU
    void PrecomputeRho(int rhoOffset[NSpectrumSamples],
                       Float rhoWeights[NSpectrumSamples][4],
                       Float rhoEff[NSpectrumSamples], bool needRhoEff) const {
        for (int i = 0; i < NSpectrumSamples; ++i) {
            if (!CatmullRomWeights(table->rhoSamples, rho[i], &rhoOffset[i],
                                   rhoWeights[i])) {
                rhoOffset[i] = -2;
                if (needRhoEff)
                    rhoEff[i] = 0;
                continue;
            }
            if (needRhoEff) {
                Float eff = 0;
                for (int j = 0; j < 4; ++j)
                    if (rhoWeights[i][j] != 0)
                        eff += table->rhoEff[rhoOffset[i] + j] * rhoWeights[i][j];
                rhoEff[i] = eff;
            }
        }
    }

    // Preserves the two original multiplication orders: profile evaluation groups
    // the weights first, whereas the PDF weights the table entry by rho first.
    PBRT_CPU_GPU
    Float EvalProfileStencil(int rhoOffset, const Float rhoWeights[4],
                             Float rOptical, bool isPDF) const {
        if (rhoOffset == -2)
            return 0;
        int radiusOffset;
        Float radiusWeights[4];
        if (!CatmullRomWeights(table->radiusSamples, rOptical, &radiusOffset,
                               radiusWeights))
            return 0;
        bool allActive =
            rhoWeights[0] != 0 && rhoWeights[1] != 0 && rhoWeights[2] != 0 &&
            rhoWeights[3] != 0 && radiusWeights[0] != 0 && radiusWeights[1] != 0 &&
            radiusWeights[2] != 0 && radiusWeights[3] != 0;
        Float sr = 0;
        if (allActive) {
            const Float *base = table->profile.data();
            size_t nRadius = table->radiusSamples.size();
            for (int j = 0; j < 4; ++j) {
                const Float *row = base + (rhoOffset + j) * nRadius + radiusOffset;
                for (int k = 0; k < 4; ++k) {
                    if (isPDF)
                        sr += row[k] * rhoWeights[j] * radiusWeights[k];
                    else
                        sr += (rhoWeights[j] * radiusWeights[k]) * row[k];
                }
            }
        } else {
            for (int j = 0; j < 4; ++j) {
                if (rhoWeights[j] == 0)
                    continue;
                for (int k = 0; k < 4; ++k) {
                    if (isPDF) {
                        if (radiusWeights[k] != 0)
                            sr += table->EvalProfile(rhoOffset + j, radiusOffset + k) *
                                  rhoWeights[j] * radiusWeights[k];
                    } else {
                        if (Float weight = rhoWeights[j] * radiusWeights[k]; weight != 0)
                            sr += weight *
                                  table->EvalProfile(rhoOffset + j, radiusOffset + k);
                    }
                }
            }
        }
        if (rOptical != 0)
            sr /= 2 * Pi * rOptical;
        return sr;
    }

    PBRT_CPU_GPU
    SampledSpectrum SrWithRho(Float r, const int rhoOffset[NSpectrumSamples],
                              const Float rhoWeights[NSpectrumSamples][4]) const {
        SampledSpectrum sr(0.f);
        for (int i = 0; i < NSpectrumSamples; ++i)
            sr[i] = EvalProfileStencil(rhoOffset[i], rhoWeights[i], r * sigma_t[i], false);
        sr *= Sqr(sigma_t);
        return ClampZero(sr);
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_SrWithRho(Float r, const int rhoOffset[NSpectrumSamples],
                                  const Float rhoWeights[NSpectrumSamples][4],
                                  const Float rhoEff[NSpectrumSamples]) const {
        SampledSpectrum pdf(0.f);
        for (int i = 0; i < NSpectrumSamples; ++i) {
            if (rhoOffset[i] == -2)
                continue;
            Float sr =
                EvalProfileStencil(rhoOffset[i], rhoWeights[i], r * sigma_t[i], true);
            pdf[i] = sr * Sqr(sigma_t[i]) / rhoEff[i];
        }
        return ClampZero(pdf);
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_SpWithRho(Point3f pi, Normal3f ni,
                                  const int rhoOffset[NSpectrumSamples],
                                  const Float rhoWeights[NSpectrumSamples][4],
                                  const Float rhoEff[NSpectrumSamples]) const {
        Vector3f d = pi - po;
        Frame f = Frame::FromZ(ns);
        Vector3f dLocal = f.ToLocal(d);
        Normal3f nLocal = f.ToLocal(ni);
        Float rProj[3] = {std::sqrt(Sqr(dLocal.y) + Sqr(dLocal.z)),
                          std::sqrt(Sqr(dLocal.z) + Sqr(dLocal.x)),
                          std::sqrt(Sqr(dLocal.x) + Sqr(dLocal.y))};
        SampledSpectrum pdf(0.f);
        Float axisProb[3] = {.25f, .25f, .5f};
        for (int axis = 0; axis < 3; ++axis)
            pdf += PDF_SrWithRho(rProj[axis], rhoOffset, rhoWeights, rhoEff) *
                   std::abs(nLocal[axis]) * axisProb[axis];
        return pdf;
    }
    friend struct SOA<TabulatedBSSRDF>;
    // TabulatedBSSRDF Private Members
    Point3f po;
    Vector3f wo;
    Normal3f ns;
    Float eta;
    SampledSpectrum sigma_t, rho;
    const BSSRDFTable *table;
};

// BSSRDF Inline Functions
PBRT_CPU_GPU inline void SubsurfaceFromDiffuse(const BSSRDFTable &t,
                                               const SampledSpectrum &rhoEff,
                                               const SampledSpectrum &mfp,
                                               SampledSpectrum *sigma_a,
                                               SampledSpectrum *sigma_s) {
    for (int c = 0; c < NSpectrumSamples; ++c) {
        Float rho = InvertCatmullRom(t.rhoSamples, t.rhoEff, rhoEff[c]);
        (*sigma_s)[c] = rho / mfp[c];
        (*sigma_a)[c] = (1 - rho) / mfp[c];
    }
}

PBRT_CPU_GPU inline pstd::optional<BSSRDFProbeSegment> BSSRDF::SampleSp(Float u1, Point2f u2) const {
    auto sample = [&](auto ptr) { return ptr->SampleSp(u1, u2); };
    return Dispatch(sample);
}

inline BSSRDFSample BSSRDF::ProbeIntersectionToSample(
    const SubsurfaceInteraction &si, ScratchBuffer &scratchBuffer) const {
    auto pits = [&](auto ptr) {
        using BxDF = typename std::remove_reference_t<decltype(*ptr)>::BxDF;
        BxDF *bxdf = (BxDF *)scratchBuffer.Alloc(sizeof(BxDF), alignof(BxDF));
        return ptr->ProbeIntersectionToSample(si, bxdf);
    };
    return DispatchCPU(pits);
}

}  // namespace pbrt

#endif  // PBRT_BSSRDF_H
