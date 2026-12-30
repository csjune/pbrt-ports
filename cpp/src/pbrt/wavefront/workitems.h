// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_WAVEFRONT_WORKITEMS_H
#define PBRT_WAVEFRONT_WORKITEMS_H

#include <pbrt/pbrt.h>

#include <pbrt/base/sampler.h>
#include <pbrt/cameras.h>
#include <pbrt/film.h>
#include <pbrt/lightsamplers.h>
#include <pbrt/materials.h>
#include <pbrt/ray.h>
#include <pbrt/util/containers.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/soa.h>
#include <pbrt/wavefront/workqueue.h>

#include <limits>

namespace pbrt {

// RaySamples Definition
struct RaySamples {
    // RaySamples Public Members
    struct {
        Point2f u;
        Float uc;
    } direct;
    struct {
        Float uc, rr;
        Point2f u;
    } indirect;
    bool haveSubsurface;
    struct {
        Float uc;
        Point2f u;
    } subsurface;
};

template <>
struct SOA<RaySamples> {
  public:
    SOA() = default;

    SOA(int size, Allocator alloc) {
        direct = alloc.allocate_object<Float4>(size);
        indirect = alloc.allocate_object<Float4>(size);
        subsurface = alloc.allocate_object<Float4>(size);
        mediaDist = alloc.allocate_object<Float>(size);
        mediaMode = alloc.allocate_object<Float>(size);
    }

    PBRT_CPU_GPU
    RaySamples operator[](int i) const {
        RaySamples rs;
        Float4 dir = Load4(direct + i);
        rs.direct.u = Point2f(dir.v[0], dir.v[1]);
        rs.direct.uc = dir.v[2];

        rs.haveSubsurface = int(dir.v[3]) & 1;

        Float4 ind = Load4(indirect + i);
        rs.indirect.uc = ind.v[0];
        rs.indirect.rr = ind.v[1];
        rs.indirect.u = Point2f(ind.v[2], ind.v[3]);

        if (rs.haveSubsurface) {
            Float4 ss = Load4(subsurface + i);
            rs.subsurface.uc = ss.v[0];
            rs.subsurface.u = Point2f(ss.v[1], ss.v[2]);
        }

        return rs;
    }

    struct GetSetIndirector {
        PBRT_CPU_GPU
        operator RaySamples() const { return (*(const SOA *)soa)[index]; }

        PBRT_CPU_GPU
        void operator=(RaySamples rs) {
            int flags = rs.haveSubsurface ? 1 : 0;
            soa->direct[index] =
                Float4{rs.direct.u[0], rs.direct.u[1], rs.direct.uc, Float(flags)};
            soa->indirect[index] = Float4{rs.indirect.uc, rs.indirect.rr,
                                          rs.indirect.u[0], rs.indirect.u[1]};
            if (rs.haveSubsurface)
                soa->subsurface[index] =
                    Float4{rs.subsurface.uc, rs.subsurface.u.x, rs.subsurface.u.y, 0.f};
        }

        SOA *soa;
        int index;
    };

    PBRT_CPU_GPU
    GetSetIndirector operator[](int i) { return GetSetIndirector{this, i}; }

  private:
    Float4 *PBRT_RESTRICT direct;
    Float4 *PBRT_RESTRICT indirect;
    Float4 *PBRT_RESTRICT subsurface;
    Float *PBRT_RESTRICT mediaDist, *PBRT_RESTRICT mediaMode;
};

// PixelSampleState Definition
struct PixelSampleState {
    // PixelSampleState Public Members
    Point2i pPixel;
    int sampleIndex, depth;
    SampledSpectrum L;
    SampledWavelengths lambda;
    Float filterWeight;
    VisibleSurface visibleSurface;
    SampledSpectrum cameraRayWeight;
    RaySamples samples;
};

// RayWorkItem Definition
struct RayWorkItem {
    // RayWorkItem Public Members
    Ray ray;
    int depth;
    SampledWavelengths lambda;
    int pixelIndex;
    SampledSpectrum beta, r_u, r_l;
    LightSampleContext prevIntrCtx;
    Float etaScale;
    int specularBounce;
    int anyNonSpecularBounces;
};

// EscapedRayWorkItem Definition
struct EscapedRayWorkItem {
    // EscapedRayWorkItem Public Members
    Point3f rayo;
    Vector3f rayd;
    int depth;
    SampledWavelengths lambda;
    int pixelIndex;
    SampledSpectrum beta;
    int specularBounce;
    SampledSpectrum r_u, r_l;
    LightSampleContext prevIntrCtx;
};

// HitAreaLightWorkItem Definition
struct HitAreaLightWorkItem {
    // HitAreaLightWorkItem Public Members
    Light areaLight;
    Point3f p;
    Normal3f n;
    Point2f uv;
    Vector3f wo;
    SampledWavelengths lambda;
    int depth;
    SampledSpectrum beta, r_u, r_l;
    LightSampleContext prevIntrCtx;
    int specularBounce;
    int pixelIndex;
};

// HitAreaLightQueue Definition
using HitAreaLightQueue = WorkQueue<HitAreaLightWorkItem>;

// ShadowRayWorkItem Definition
struct ShadowRayWorkItem {
    Ray ray;
    Float tMax;
    SampledWavelengths lambda;
    SampledSpectrum Ld, r_u, r_l;
    int pixelIndex;
};

// Include the path identity even for fixed endpoints. Omitting tMax from
// the sequence hash separates shadow tracking from free-flight sampling.
PBRT_CPU_GPU inline RNG WavefrontShadowRNG(const Ray &ray, Point2i pixel,
                                         int sampleIndex, int depth, int seed) {
    uint64_t path = Hash(pixel, sampleIndex, depth, seed);
    return RNG(Hash(ray.o), Hash(ray.d) ^ path);
}

// Report the parameter of a transparent boundary along a shadow ray.
// Scale each vector separately when squaring it would lose the length.
PBRT_CPU_GPU inline Float ShadowBoundaryParameter(const Ray &ray, Point3f pHit) {
    Vector3f delta = ray.o - pHit;
    Float p2 = LengthSquared(delta), d2 = LengthSquared(ray.d);
    if (p2 < std::numeric_limits<Float>::min() || d2 < std::numeric_limits<Float>::min() ||
        IsInf(p2) || IsInf(d2)) {
        Float ps = MaxComponentValue(Abs(delta)), ds = MaxComponentValue(Abs(ray.d));
        if (ps == 0 || ds == 0)
            return 0;
        return (ps / ds) * (Length(delta / ps) / Length(ray.d / ds));
    }
    return std::sqrt(p2) / std::sqrt(d2);
}

// GetBSSRDFAndProbeRayWorkItem Definition
struct GetBSSRDFAndProbeRayWorkItem {
    PBRT_CPU_GPU
    MaterialEvalContext GetMaterialEvalContext() const {
        MaterialEvalContext ctx;
        ctx.wo = wo;
        ctx.n = n;
        ctx.ns = ns;
        ctx.dpdus = dpdus;
        ctx.p = p;
        ctx.uv = uv;
        return ctx;
    }

    Material material;
    SampledWavelengths lambda;
    SampledSpectrum beta, r_u;
    Point3f p;
    Vector3f wo;
    Normal3f n, ns;
    Vector3f dpdus;
    Point2f uv;
    Float time;
    int depth;
    MediumInterface mediumInterface;
    Float etaScale;
    int pixelIndex;
};

// SubsurfaceScatterWorkItem Definition
struct SubsurfaceScatterWorkItem {
    Point3f p0, p1;
    Float time;
    int depth;
    Material material;
    TabulatedBSSRDF bssrdf;
    SampledWavelengths lambda;
    SampledSpectrum beta, r_u;
    Float reservoirPDF;
    SubsurfaceInteraction ssi;
    MediumInterface mediumInterface;
    Float etaScale;
    int pixelIndex;
};

// MediumSampleWorkItem Definition
struct MediumSampleWorkItem {
    // Both enqueue types (have mtl and no hit)
    Ray ray;
    int depth;
    Float tMax;
    SampledWavelengths lambda;
    SampledSpectrum beta;
    SampledSpectrum r_u;
    SampledSpectrum r_l;
    int pixelIndex;
    LightSampleContext prevIntrCtx;
    int specularBounce;
    int anyNonSpecularBounces;
    Float etaScale;

    // Have a hit material as well
    Light areaLight;
    Point3fi pi;
    Normal3f n;
    Vector3f dpdu, dpdv;
    Vector3f wo;
    Point2f uv;
    Material material;
    Normal3f ns;
    Vector3f dpdus, dpdvs;
    Normal3f dndus, dndvs;
    int faceIndex;
    MediumInterface mediumInterface;
};

// MediumScatterWorkItem Definition
template <typename PhaseFunction>
struct MediumScatterWorkItem {
    Point3f p;
    int depth;
    SampledWavelengths lambda;
    SampledSpectrum beta, r_u;
    const PhaseFunction *phase;
    Vector3f wo;
    Float time;
    Float etaScale;
    Medium medium;
    int pixelIndex;
};

// MaterialEvalWorkItem Definition
template <typename ConcreteMaterial>
struct MaterialEvalWorkItem {
    // MaterialEvalWorkItem Public Methods
    PBRT_CPU_GPU
    NormalBumpEvalContext GetNormalBumpEvalContext(Vector3f dpdx, Vector3f dpdy, Float dudx,
                                                   Float dudy, Float dvdx, Float dvdy) const {
        NormalBumpEvalContext ctx;
        ctx.p = Point3f(pi);
        ctx.dpdx = dpdx;
        ctx.dpdy = dpdy;
        ctx.uv = uv;
        ctx.dudx = dudx;
        ctx.dudy = dudy;
        ctx.dvdx = dvdx;
        ctx.dvdy = dvdy;
        ctx.n = n;
        ctx.shading.n = ns;
        ctx.shading.dpdu = dpdus;
        ctx.shading.dpdv = dpdvs;
        ctx.shading.dndu = dndus;
        ctx.shading.dndv = dndvs;
        ctx.faceIndex = faceIndex;
        return ctx;
    }

    PBRT_CPU_GPU
    MaterialEvalContext GetMaterialEvalContext(Vector3f dpdx, Vector3f dpdy, Float dudx,
                                               Float dudy, Float dvdx, Float dvdy,
                                               Normal3f ns, Vector3f dpdus) const {
        MaterialEvalContext ctx;
        ctx.wo = wo;
        ctx.n = n;
        ctx.ns = ns;
        ctx.dpdus = dpdus;
        ctx.p = Point3f(pi);
        ctx.dpdx = dpdx;
        ctx.dpdy = dpdy;
        ctx.uv = uv;
        ctx.dudx = dudx;
        ctx.dudy = dudy;
        ctx.dvdx = dvdx;
        ctx.dvdy = dvdy;
        ctx.faceIndex = faceIndex;
        return ctx;
    }

    // MaterialEvalWorkItem Public Members
    const ConcreteMaterial *material;
    Point3fi pi;
    Normal3f n;
    Vector3f dpdu, dpdv;
    Float time;
    int depth;
    Normal3f ns;
    Vector3f dpdus, dpdvs;
    Normal3f dndus, dndvs;
    Point2f uv;
    int faceIndex;
    SampledWavelengths lambda;
    int pixelIndex;
    int anyNonSpecularBounces;
    Vector3f wo;
    SampledSpectrum beta, r_u;
    Float etaScale;
    MediumInterface mediumInterface;
};

#include "wavefront_workitems_soa.h"

// A mix amount is a texture too. Use the geometric tangent frame for the
// footprint both here and when evaluating the selected material.
PBRT_CPU_GPU inline void WavefrontUVDifferentials(
    Vector3f dpdu, Vector3f dpdv, Vector3f dpdx, Vector3f dpdy, Float &dudx,
    Float &dudy, Float &dvdx, Float &dvdy) {
    // Estimate screen-space change in $(u,v)$
    // Compute $\transpose{\XFORM{A}} \XFORM{A}$ and its determinant
    Float ata00 = Dot(dpdu, dpdu), ata01 = Dot(dpdu, dpdv);
    Float ata11 = Dot(dpdv, dpdv);
    Float invDet = 1 / DifferenceOfProducts(ata00, ata11, ata01, ata01);
    invDet = IsFinite(invDet) ? invDet : 0.f;

    // Compute $\transpose{\XFORM{A}} \VEC{b}$ for $x$ and $y$
    Float atb0x = Dot(dpdu, dpdx), atb1x = Dot(dpdv, dpdx);
    Float atb0y = Dot(dpdu, dpdy), atb1y = Dot(dpdv, dpdy);

    // Compute $u$ and $v$ derivatives with respect to $x$ and $y$
    dudx = DifferenceOfProducts(ata11, atb0x, ata01, atb1x) * invDet;
    dvdx = DifferenceOfProducts(ata00, atb1x, ata01, atb0x) * invDet;
    dudy = DifferenceOfProducts(ata11, atb0y, ata01, atb1y) * invDet;
    dvdy = DifferenceOfProducts(ata00, atb1y, ata01, atb0y) * invDet;

    // Clamp derivatives of $u$ and $v$ to reasonable values
    dudx = IsFinite(dudx) ? Clamp(dudx, -1e8f, 1e8f) : 0.f;
    dvdx = IsFinite(dvdx) ? Clamp(dvdx, -1e8f, 1e8f) : 0.f;
    dudy = IsFinite(dudy) ? Clamp(dudy, -1e8f, 1e8f) : 0.f;
    dvdy = IsFinite(dvdy) ? Clamp(dvdy, -1e8f, 1e8f) : 0.f;
}

// Per queue (or tiled runner), not per ray. OptiX closest-hit programs do
// not link the renderer's options, so compute the scale on the host.
struct WavefrontMixFilter {
    WavefrontMixFilter() = default;
    WavefrontMixFilter(Camera camera, int samplesPerPixel) : camera(camera) {
        if (!GetOptions().disableTextureFiltering)
            sppScale = GetOptions().disablePixelJitter
                           ? Float(1)
                           : ComputeRayDiffScale(samplesPerPixel);
    }

    PBRT_CPU_GPU
    Material Resolve(const SurfaceInteraction &si) const {
        if (!si.material.Is<MixMaterial>())
            return si.material;
        return Resolve(si.material, MaterialEvalContext(si), si.dpdu, si.dpdv, si.time);
    }

    PBRT_CPU_GPU
    Material Resolve(const MediumSampleWorkItem &w) const {
        if (!w.material.Is<MixMaterial>())
            return w.material;
        MaterialEvalContext ctx;
        ctx.p = Point3f(w.pi);
        ctx.n = w.n;
        ctx.wo = w.wo;
        ctx.uv = w.uv;
        ctx.ns = w.ns;
        ctx.dpdus = w.dpdus;
        ctx.faceIndex = w.faceIndex;
        return Resolve(w.material, ctx, w.dpdu, w.dpdv, w.ray.time);
    }

    Camera camera;
    Float sppScale = 0;
    Transform movingFromCamera;

  private:
    PBRT_CPU_GPU
    Material Resolve(Material material, MaterialEvalContext ctx, Vector3f dpdu,
                     Vector3f dpdv, Float time) const {
        ctx.dpdx = ctx.dpdy = Vector3f(0, 0, 0);
        ctx.dudx = ctx.dudy = ctx.dvdx = ctx.dvdy = 0;
        bool needFootprint = sppScale > 0;
        while (const MixMaterial *mix = material.CastOrNullptr<MixMaterial>()) {
            if (needFootprint && mix->AmountNeedsDifferentials()) {
                Point3f p = movingFromCamera.ApplyInverse(ctx.p);
                Normal3f n = movingFromCamera.ApplyInverse(ctx.n);
                Approximate_dp_dxy_Scaled(camera, p, n, time, sppScale, &ctx.dpdx,
                                          &ctx.dpdy);
                WavefrontUVDifferentials(dpdu, dpdv, ctx.dpdx, ctx.dpdy, ctx.dudx,
                                         ctx.dudy, ctx.dvdx, ctx.dvdy);
                needFootprint = false;
            }
            material = mix->ChooseMaterial(BasicTextureEvaluator(), ctx);
        }
        return material;
    }
};

// RayQueue Definition
class RayQueue : public WorkQueue<RayWorkItem> {
  public:
    using WorkQueue::WorkQueue;
    WavefrontMixFilter mixFilter;
    // RayQueue Public Methods
    PBRT_CPU_GPU
    int PushCameraRay(const Ray &ray, const SampledWavelengths &lambda, int pixelIndex);

    PBRT_CPU_GPU
    int PushIndirectRay(const Ray &ray, int depth, const LightSampleContext &prevIntrCtx,
                        const SampledSpectrum &beta, const SampledSpectrum &r_u,
                        const SampledSpectrum &r_l, const SampledWavelengths &lambda,
                        Float etaScale, bool specularBounce, bool anyNonSpecularBounces,
                        int pixelIndex);
};

// RayQueue Inline Methods
PBRT_CPU_GPU inline int RayQueue::PushCameraRay(const Ray &ray, const SampledWavelengths &lambda,
                                   int pixelIndex) {
    int index = AllocateEntry();
    DCHECK(!ray.HasNaN());
    this->ray[index] = ray;
    this->depth[index] = 0;
    this->pixelIndex[index] = pixelIndex;
    this->lambda[index] = lambda;
    this->beta[index] = SampledSpectrum(1.f);
    this->etaScale[index] = 1.f;
    this->anyNonSpecularBounces[index] = false;
    this->r_u[index] = SampledSpectrum(1.f);
    this->r_l[index] = SampledSpectrum(1.f);
    this->specularBounce[index] = false;
    return index;
}

PBRT_CPU_GPU
inline int RayQueue::PushIndirectRay(
    const Ray &ray, int depth, const LightSampleContext &prevIntrCtx,
    const SampledSpectrum &beta, const SampledSpectrum &r_u,
    const SampledSpectrum &r_l, const SampledWavelengths &lambda, Float etaScale,
    bool specularBounce, bool anyNonSpecularBounces, int pixelIndex) {
    int index = AllocateEntry();
    DCHECK(!ray.HasNaN());
    this->ray[index] = ray;
    this->depth[index] = depth;
    this->pixelIndex[index] = pixelIndex;
    this->prevIntrCtx[index] = prevIntrCtx;
    this->beta[index] = beta;
    this->r_u[index] = r_u;
    this->r_l[index] = r_l;
    this->lambda[index] = lambda;
    this->anyNonSpecularBounces[index] = anyNonSpecularBounces;
    this->specularBounce[index] = specularBounce;
    this->etaScale[index] = etaScale;
    return index;
}

// ShadowRayQueue Definition
using ShadowRayQueue = WorkQueue<ShadowRayWorkItem>;

// EscapedRayQueue Definition
class EscapedRayQueue : public WorkQueue<EscapedRayWorkItem> {
  public:
    // EscapedRayQueue Public Methods
    PBRT_CPU_GPU
    int Push(RayWorkItem r);

    using WorkQueue::WorkQueue;

    using WorkQueue::Push;
};

PBRT_CPU_GPU inline int EscapedRayQueue::Push(RayWorkItem r) {
    return Push(EscapedRayWorkItem{r.ray.o, r.ray.d, r.depth, r.lambda, r.pixelIndex,
                                   r.beta, (int)r.specularBounce, r.r_u, r.r_l,
                                   r.prevIntrCtx});
}

// GetBSSRDFAndProbeRayQueue Definition
class GetBSSRDFAndProbeRayQueue : public WorkQueue<GetBSSRDFAndProbeRayWorkItem> {
  public:
    using WorkQueue::WorkQueue;

    PBRT_CPU_GPU
    int Push(Material material, SampledWavelengths lambda, SampledSpectrum beta,
             SampledSpectrum r_u, Point3f p, Vector3f wo, Normal3f n, Normal3f ns,
             Vector3f dpdus, Point2f uv, Float time, int depth,
             MediumInterface mediumInterface, Float etaScale, int pixelIndex) {
        int index = AllocateEntry();
        this->material[index] = material;
        this->lambda[index] = lambda;
        this->beta[index] = beta;
        this->r_u[index] = r_u;
        this->p[index] = p;
        this->wo[index] = wo;
        this->n[index] = n;
        this->ns[index] = ns;
        this->dpdus[index] = dpdus;
        this->uv[index] = uv;
        this->time[index] = time;
        this->depth[index] = depth;
        this->mediumInterface[index] = mediumInterface;
        this->etaScale[index] = etaScale;
        this->pixelIndex[index] = pixelIndex;
        return index;
    }
};

// SubsurfaceScatterQueue Definition
class SubsurfaceScatterQueue : public WorkQueue<SubsurfaceScatterWorkItem> {
  public:
    using WorkQueue::WorkQueue;

    PBRT_CPU_GPU
    int Push(Point3f p0, Point3f p1, Float time, int depth, Material material,
             TabulatedBSSRDF bssrdf, SampledWavelengths lambda, SampledSpectrum beta,
             SampledSpectrum r_u, MediumInterface mediumInterface, Float etaScale,
             int pixelIndex) {
        int index = AllocateEntry();
        this->p0[index] = p0;
        this->p1[index] = p1;
        this->time[index] = time;
        this->depth[index] = depth;
        this->material[index] = material;
        this->bssrdf[index] = bssrdf;
        this->lambda[index] = lambda;
        this->beta[index] = beta;
        this->r_u[index] = r_u;
        this->mediumInterface[index] = mediumInterface;
        this->etaScale[index] = etaScale;
        this->pixelIndex[index] = pixelIndex;
        return index;
    }
};

// MediumSampleQueue Definition
class MediumSampleQueue : public WorkQueue<MediumSampleWorkItem> {
  public:
    using WorkQueue::WorkQueue;

    using WorkQueue::Push;

    PBRT_CPU_GPU
    int Push(Ray ray, int depth, Float tMax, SampledWavelengths lambda,
             SampledSpectrum beta, SampledSpectrum r_u, SampledSpectrum r_l,
             int pixelIndex, LightSampleContext prevIntrCtx, int specularBounce,
             int anyNonSpecularBounces, Float etaScale) {
        int index = AllocateEntry();
        this->ray[index] = ray;
        this->depth[index] = depth;
        this->tMax[index] = tMax;
        this->lambda[index] = lambda;
        this->beta[index] = beta;
        this->r_u[index] = r_u;
        this->r_l[index] = r_l;
        this->pixelIndex[index] = pixelIndex;
        this->prevIntrCtx[index] = prevIntrCtx;
        this->specularBounce[index] = specularBounce;
        this->anyNonSpecularBounces[index] = anyNonSpecularBounces;
        this->etaScale[index] = etaScale;
        return index;
    }

    PBRT_CPU_GPU
    int Push(RayWorkItem r, Float tMax) {
        return Push(r.ray, r.depth, tMax, r.lambda, r.beta, r.r_u, r.r_l, r.pixelIndex,
                    r.prevIntrCtx, r.specularBounce, r.anyNonSpecularBounces, r.etaScale);
    }
};

// MediumScatterQueue Definition
using MediumScatterQueue = MultiWorkQueue<
    typename MapType<MediumScatterWorkItem, typename PhaseFunction::Types>::type>;

// MaterialEvalQueue Definition
using MaterialEvalQueue = MultiWorkQueue<
    typename MapType<MaterialEvalWorkItem, typename Material::Types>::type>;

}  // namespace pbrt

#endif  // PBRT_WAVEFRONT_WORKITEMS_H
