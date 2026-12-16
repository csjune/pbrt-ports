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
    static constexpr int GuideSize = 256;
    static constexpr int RMaxSubdiv = 4;

    struct SplineIntervalData {
        Float x0, x1;
        Float invWidth;
        Float scale0;
        Float scale1;
    };

    struct CubicSegment {
        Float x0, width, invWidth;
        Float f0, c1, c2, c3;
    };

    // BSSRDFTable Public Members
    pstd::vector<Float> rhoSamples, radiusSamples;
    pstd::vector<Float> profile;
    pstd::vector<Float> rhoEff;
    pstd::vector<Float> profileCDF;

    // Precomputed acceleration tables (populated by ComputeBeamDiffusionBSSRDF)
    bool accelBuilt = false;
    uint32_t rhoMinKey = 0, radiusMinKey = 0;
    uint8_t rhoGuideLo[GuideSize] = {};
    uint8_t rhoGuideHi[GuideSize] = {};
    uint8_t radiusGuideLo[GuideSize] = {};
    uint8_t radiusGuideHi[GuideSize] = {};
    uint8_t rhoEffGuideLo[GuideSize] = {};
    uint8_t rhoEffGuideHi[GuideSize] = {};
    Float rhoEffInvLUT[GuideSize + 1] = {};
    pstd::vector<SplineIntervalData> rhoSpline, radiusSpline;
    pstd::vector<Float> rMaxTable;
    pstd::vector<CubicSegment> rhoEffCubics;

    // BSSRDFTable Public Methods
    BSSRDFTable(int nRhoSamples, int nRadiusSamples, Allocator alloc);

    void BuildAccelTables();

    std::string ToString() const;

    PBRT_CPU_GPU
    Float EvalProfile(int rhoIndex, int radiusIndex) const {
        DCHECK(rhoIndex >= 0 && rhoIndex < rhoSamples.size());
        DCHECK(radiusIndex >= 0 && radiusIndex < radiusSamples.size());
        return profile[rhoIndex * radiusSamples.size() + radiusIndex];
    }

    PBRT_CPU_GPU
    int FindRhoInterval(Float x) const {
        if (accelBuilt) {
            float y = 1.f - float(x) + 1e-4f;
            uint32_t key = FloatToBits(y) >> 19;
            int b = Clamp(int(key) - int(rhoMinKey), 0, GuideSize - 1);
            int lo = rhoGuideLo[b], hi = rhoGuideHi[b];
            if (lo == hi)
                return lo;
            return (int)FindIntervalBranchlessRange(
                (size_t)lo, (size_t)hi,
                [&](size_t idx) { return rhoSamples[idx] <= x; });
        }
        return (int)FindIntervalBranchless(
            rhoSamples.size(), [&](size_t idx) { return rhoSamples[idx] <= x; });
    }

    PBRT_CPU_GPU
    int FindRadiusInterval(Float x) const {
        if (accelBuilt) {
            if (x < radiusSamples[1])
                return 0;
            uint32_t key = FloatToBits(float(x)) >> 20;
            int b = Clamp(int(key) - int(radiusMinKey), 0, GuideSize - 1);
            int lo = radiusGuideLo[b], hi = radiusGuideHi[b];
            if (lo == hi)
                return lo;
            if (hi == lo + 1)
                return (radiusSamples[hi] <= x) ? hi : lo;
            return (int)FindIntervalBranchlessRange(
                (size_t)lo, (size_t)hi,
                [&](size_t idx) { return radiusSamples[idx] <= x; });
        }
        return (int)FindIntervalBranchless(
            radiusSamples.size(), [&](size_t idx) { return radiusSamples[idx] <= x; });
    }

    PBRT_CPU_GPU
    bool CatmullRomWeightsFromIdx(pstd::span<const Float> nodes,
                                  const SplineIntervalData *splineData, int idx, Float x,
                                  int *offset, Float weights[4]) const {
        *offset = idx - 1;
#ifndef PBRT_CONSERVATIVE_FP
        if (splineData) {
            const SplineIntervalData &sd = splineData[idx];
            Float t = (x - sd.x0) * sd.invWidth;
            Float t2 = t * t, t3 = t2 * t;
            weights[1] = 2 * t3 - 3 * t2 + 1;
            weights[2] = -2 * t3 + 3 * t2;
            if (idx > 0) {
                Float w0 = (t3 - 2 * t2 + t) * sd.scale0;
                weights[0] = -w0;
                weights[2] += w0;
            } else {
                Float w0 = t3 - 2 * t2 + t;
                weights[0] = 0;
                weights[1] -= w0;
                weights[2] += w0;
            }
            if (idx + 2 < (int)nodes.size()) {
                Float w3 = (t3 - t2) * sd.scale1;
                weights[1] -= w3;
                weights[3] = w3;
            } else {
                Float w3 = t3 - t2;
                weights[1] -= w3;
                weights[2] += w3;
                weights[3] = 0;
            }
            return true;
        }
#endif
        Float x0 = nodes[idx], x1 = nodes[idx + 1];
        Float t = (x - x0) / (x1 - x0), t2 = t * t, t3 = t2 * t;
        weights[1] = 2 * t3 - 3 * t2 + 1;
        weights[2] = -2 * t3 + 3 * t2;
        if (idx > 0) {
            Float w0 = (t3 - 2 * t2 + t) * (x1 - x0) / (x1 - nodes[idx - 1]);
            weights[0] = -w0;
            weights[2] += w0;
        } else {
            Float w0 = t3 - 2 * t2 + t;
            weights[0] = 0;
            weights[1] -= w0;
            weights[2] += w0;
        }
        if (idx + 2 < (int)nodes.size()) {
            Float w3 = (t3 - t2) * (x1 - x0) / (nodes[idx + 2] - x0);
            weights[1] -= w3;
            weights[3] = w3;
        } else {
            Float w3 = t3 - t2;
            weights[1] -= w3;
            weights[2] += w3;
            weights[3] = 0;
        }
        return true;
    }

    PBRT_CPU_GPU
    bool CatmullRomWeightsRho(Float x, int *offset, Float weights[4]) const {
        if (!(x >= rhoSamples.front() && x <= rhoSamples.back()))
            return false;
        int idx = FindRhoInterval(x);
        return CatmullRomWeightsFromIdx(
            rhoSamples, accelBuilt ? rhoSpline.data() : nullptr, idx, x, offset, weights);
    }

    PBRT_CPU_GPU
    bool CatmullRomWeightsRadius(Float x, int *offset, Float weights[4]) const {
        if (!(x >= radiusSamples.front() && x <= radiusSamples.back()))
            return false;
        int idx = FindRadiusInterval(x);
        return CatmullRomWeightsFromIdx(radiusSamples,
                                        accelBuilt ? radiusSpline.data() : nullptr, idx,
                                        x, offset, weights);
    }

    PBRT_CPU_GPU
    Float EvalTensorProfile(int rhoOffset, const Float rhoWeights[4], int radiusOffset,
                            const Float radiusWeights[4]) const {
        int nRadius = (int)radiusSamples.size();
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__) && \
    !defined(PBRT_CONSERVATIVE_FP)
        if (radiusOffset >= 0 && radiusOffset + 3 < nRadius) {
            __m128 acc = _mm_setzero_ps();
            const Float *prof = profile.data() + radiusOffset;
            for (int j = 0; j < 4; ++j) {
                Float rw = rhoWeights[j];
                if (rw != 0) {
                    __m128 row = _mm_loadu_ps(prof + size_t(rhoOffset + j) * nRadius);
                    acc = _mm_add_ps(acc, _mm_mul_ps(_mm_set1_ps(rw), row));
                }
            }
            __m128 prod = _mm_mul_ps(acc, _mm_loadu_ps(radiusWeights));
            __m128 shuf = _mm_shuffle_ps(prod, prod, _MM_SHUFFLE(3, 3, 1, 1));
            __m128 sums = _mm_add_ps(prod, shuf);
            shuf = _mm_movehl_ps(shuf, sums);
            return _mm_cvtss_f32(_mm_add_ss(sums, shuf));
        }
#endif
        Float sr = 0;
        for (int j = 0; j < 4; ++j)
            if (rhoWeights[j] != 0) {
                for (int k = 0; k < 4; ++k)
                    if (radiusWeights[k] != 0)
                        sr += EvalProfile(rhoOffset + j, radiusOffset + k) *
                              rhoWeights[j] * radiusWeights[k];
            }
        return sr;
    }

    PBRT_CPU_GPU
    Float EvalRMax(Float rho) const {
        if (!(rho >= rhoSamples.front() && rho <= rhoSamples.back()))
            return 0;
        int nRho = (int)rhoSamples.size();
        int idx = FindRhoInterval(rho);
        const SplineIntervalData &sd = rhoSpline[idx];
        Float t = Clamp((rho - sd.x0) * sd.invWidth, Float(0), Float(1));
        Float u = (Float(idx) + t) * Float(RMaxSubdiv);
        int maxK = (nRho - 1) * RMaxSubdiv - 1;
        int k = std::min<int>(int(u), maxK);
        Float frac = u - k;
        return Lerp(frac, rMaxTable[k], rMaxTable[k + 1]);
    }

    PBRT_CPU_GPU
    Float InvertRhoEffFast(Float u) const {
        if (!(u > rhoEff.front()))
            return rhoSamples.front();
        if (!(u < rhoEff.back()))
            return rhoSamples.back();
        if (!accelBuilt)
            return InvertCatmullRom(rhoSamples, rhoEff, u);

        Float scaled = u * GuideSize;
        int b = Clamp(int(scaled), 0, GuideSize - 1);
        Float frac = scaled - b;
        Float rhoGuess = Lerp(frac, rhoEffInvLUT[b], rhoEffInvLUT[b + 1]);

        int lo = rhoEffGuideLo[b], hi = rhoEffGuideHi[b];
        int i = (lo == hi) ? lo
                           : (int)FindIntervalBranchlessRange(
                                 (size_t)lo, (size_t)hi,
                                 [&](size_t idx) { return rhoEff[idx] <= u; });

        const CubicSegment &seg = rhoEffCubics[i];
        Float t = Clamp((rhoGuess - seg.x0) * seg.invWidth, Float(0), Float(1));
        Float fVal = ((seg.c3 * t + seg.c2) * t + seg.c1) * t + seg.f0 - u;
        for (int iter = 0; iter < 4 && std::abs(fVal) >= 1e-7f; ++iter) {
            Float df = (3 * seg.c3 * t + 2 * seg.c2) * t + seg.c1;
            if (df == 0)
                break;
            Float dt = fVal / df;
            t = Clamp(t - dt, Float(0), Float(1));
            fVal = ((seg.c3 * t + seg.c2) * t + seg.c1) * t + seg.f0 - u;
            if (std::abs(dt) < 1e-6f && std::abs(fVal) < 1e-6f)
                break;
        }
        if (std::abs(fVal) < 1e-6f)
            return seg.x0 + t * seg.width;
        return InvertCatmullRom(rhoSamples, rhoEff, u);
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
        RhoCache rc = ComputeRhoCache(false);
        return Sr(r, rc);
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
        RhoCache rc = ComputeRhoCache(true);
        return PDF_Sr(r, rc);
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
#ifndef PBRT_CONSERVATIVE_FP
        pstd::optional<Float> r_max;
        if (sigma_t[0] != 0) {
            if (table->accelBuilt)
                r_max = table->EvalRMax(rho[0]) / sigma_t[0];
            else
                r_max = SampleSr(0.999f);
        }
#else
        pstd::optional<Float> r_max = SampleSr(0.999f);
#endif
        if (!r_max || *r >= *r_max)
            return {};
        Float l = 2 * std::sqrt(Sqr(*r_max) - Sqr(*r));

        // Return BSSRDF sampling ray segment
        Point3f pStart =
            po + *r * (f.x * std::cos(phi) + f.y * std::sin(phi)) - l * f.z / 2;
        Point3f pTarget = pStart + l * f.z;
        return BSSRDFProbeSegment{pStart, pTarget};
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_Sp(Point3f pi, Normal3f ni) const {
        RhoCache rc = ComputeRhoCache(true);
        return PDF_Sp(pi, ni, rc);
    }

    PBRT_CPU_GPU
    BSSRDFSample ProbeIntersectionToSample(const SubsurfaceInteraction &si,
                                           NormalizedFresnelBxDF *bxdf) const {
        *bxdf = NormalizedFresnelBxDF(eta);
        Vector3f wo = Vector3f(si.ns);
        BSDF bsdf(si.ns, si.dpdus, bxdf);
        // Compute rho spline weights & rhoEff ONCE and reuse across Sr and 3x PDF_Sr
        RhoCache rc = ComputeRhoCache(true);
        Point3f pi = si.p();
        return BSSRDFSample{Sr(Distance(po, pi), rc), PDF_Sp(pi, si.n, rc), bsdf, wo};
    }

    std::string ToString() const;

  private:
    struct RhoCache {
        int offset[NSpectrumSamples];
        Float weights[NSpectrumSamples][4];
        Float rhoEff[NSpectrumSamples];
        bool valid[NSpectrumSamples];
    };

    PBRT_CPU_GPU
    RhoCache ComputeRhoCache(bool computeRhoEff) const {
        RhoCache rc;
        for (int i = 0; i < NSpectrumSamples; ++i) {
            rc.valid[i] =
                table->CatmullRomWeightsRho(rho[i], &rc.offset[i], rc.weights[i]);
            if (computeRhoEff && rc.valid[i]) {
                Float re = 0;
                for (int j = 0; j < 4; ++j)
                    if (rc.weights[i][j] != 0)
                        re += table->rhoEff[rc.offset[i] + j] * rc.weights[i][j];
                rc.rhoEff[i] = re;
            } else {
                rc.rhoEff[i] = 0;
            }
        }
        return rc;
    }

    PBRT_CPU_GPU
    SampledSpectrum Sr(Float r, const RhoCache &rc) const {
        SampledSpectrum Sr(0.f);
        for (int i = 0; i < NSpectrumSamples; ++i) {
            if (!rc.valid[i])
                continue;
            // Convert $r$ into unitless optical radius $r_{\roman{optical}}$
            Float rOptical = r * sigma_t[i];

            int radiusOffset;
            Float radiusWeights[4];
            if (!table->CatmullRomWeightsRadius(rOptical, &radiusOffset, radiusWeights))
                continue;

            // Set BSSRDF value _Sr[i]_ using tensor spline interpolation
#ifdef PBRT_CONSERVATIVE_FP
            Float sr = 0;
            for (int j = 0; j < 4; ++j)
                for (int k = 0; k < 4; ++k) {
                    if (Float weight = rc.weights[i][j] * radiusWeights[k]; weight != 0)
                        sr += weight * table->EvalProfile(rc.offset[i] + j,
                                                          radiusOffset + k);
                }
#else
            Float sr = table->EvalTensorProfile(rc.offset[i], rc.weights[i], radiusOffset,
                                                radiusWeights);
#endif
            // Cancel marginal PDF factor from tabulated BSSRDF profile
            if (rOptical != 0)
                sr /= 2 * Pi * rOptical;

            Sr[i] = sr;
        }
        // Transform BSSRDF value into rendering space units
        Sr *= Sqr(sigma_t);

        return ClampZero(Sr);
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_Sr(Float r, const RhoCache &rc) const {
        SampledSpectrum pdf(0.f);
        for (int i = 0; i < NSpectrumSamples; ++i) {
            if (!rc.valid[i])
                continue;
            // Convert $r$ into unitless optical radius $r_{\roman{optical}}$
            Float rOptical = r * sigma_t[i];

            int radiusOffset;
            Float radiusWeights[4];
            if (!table->CatmullRomWeightsRadius(rOptical, &radiusOffset, radiusWeights))
                continue;

            // Set BSSRDF profile probability density for wavelength
            Float sr = table->EvalTensorProfile(rc.offset[i], rc.weights[i], radiusOffset,
                                                radiusWeights);
            // Cancel marginal PDF factor from tabulated BSSRDF profile
            if (rOptical != 0)
                sr /= 2 * Pi * rOptical;

            pdf[i] = sr * Sqr(sigma_t[i]) / rc.rhoEff[i];
        }
        return ClampZero(pdf);
    }

    PBRT_CPU_GPU
    SampledSpectrum PDF_Sp(Point3f pi, Normal3f ni, const RhoCache &rc) const {
        // Express $\pti-\pto$ and $\N{}_\roman{i}$ with respect to local coordinates at
        // $\pto$
        Vector3f d = pi - po;
        Frame f = Frame::FromZ(ns);
        Vector3f dLocal = f.ToLocal(d);
        Normal3f nLocal = f.ToLocal(ni);

        // Compute BSSRDF profile radius under projection along each axis
        Float rProj[3] = {std::sqrt(Sqr(dLocal.y) + Sqr(dLocal.z)),
                          std::sqrt(Sqr(dLocal.z) + Sqr(dLocal.x)),
                          std::sqrt(Sqr(dLocal.x) + Sqr(dLocal.y))};

        // Return combined probability from all BSSRDF sampling strategies
        SampledSpectrum pdf(0.f);
        Float axisProb[3] = {.25f, .25f, .5f};
        for (int axis = 0; axis < 3; ++axis) {
            if (nLocal[axis] == 0)
                continue;
            pdf += PDF_Sr(rProj[axis], rc) * std::abs(nLocal[axis]) * axisProb[axis];
        }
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
#ifndef PBRT_CONSERVATIVE_FP
        Float rho = t.InvertRhoEffFast(rhoEff[c]);
#else
        Float rho = InvertCatmullRom(t.rhoSamples, t.rhoEff, rhoEff[c]);
#endif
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
