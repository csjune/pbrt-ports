// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/pbrt.h>

#include <pbrt/base/bxdf.h>
#include <pbrt/bssrdf.h>
#include <pbrt/bxdfs.h>
#include <pbrt/cameras.h>
#include <pbrt/cpu/aggregates.h>
#include <pbrt/film.h>
#include <pbrt/filters.h>
#include <pbrt/interaction.h>
#include <pbrt/lights.h>
#include <pbrt/lightsamplers.h>
#include <pbrt/materials.h>
#include <pbrt/media.h>
#include <pbrt/options.h>
#include <pbrt/samplers.h>
#include <pbrt/textures.h>
#include <pbrt/util/check.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/progressreporter.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/stats.h>
#include <pbrt/util/vecmath.h>
#include <pbrt/wavefront/aggregate.h>
#include <pbrt/wavefront/integrator.h>

#include <algorithm>
#include <atomic>
#include <mutex>
#include <type_traits>
#include <vector>

namespace pbrt {

namespace {

template <typename T>
struct FlatMultiQueue;

template <typename... Ts>
struct FlatMultiQueue<TypePack<Ts...>> {
    pstd::tuple<std::vector<Ts>...> queues;

    template <typename T>
    std::vector<T> &Get() {
        return pstd::get<std::vector<T>>(queues);
    }

    template <typename T>
    void Push(const T &v) {
        Get<T>().push_back(v);
    }

    template <typename T>
    void Push(T &&v) {
        Get<T>().push_back(std::move(v));
    }

    void Clear() { (Get<Ts>().clear(), ...); }
};

using FlatMaterialEvalQueue = FlatMultiQueue<
    typename MapType<MaterialEvalWorkItem, typename Material::Types>::type>;
using FlatMediumScatterQueue = FlatMultiQueue<
    typename MapType<MediumScatterWorkItem, typename PhaseFunction::Types>::type>;

constexpr int kTileSize = 8;
constexpr int kSamplesPerBatch = 4;
constexpr int kMaxBatchRays = kTileSize * kTileSize * kSamplesPerBatch;

struct TilePixelState {
    Point2i pPixel;
    int sampleIndex, depth;
    SampledSpectrum L;
    SampledWavelengths lambda;
    Float filterWeight;
    SampledSpectrum cameraRayWeight;
};

struct TileWavefrontState {
    TilePixelState pixels[kMaxBatchRays];
    RaySamples samples[kMaxBatchRays];
    std::vector<VisibleSurface> visibleSurface;

    std::vector<RayWorkItem> rayQueues[2];
    std::vector<MediumSampleWorkItem> mediumSampleQueue;
    FlatMediumScatterQueue mediumScatterQueue;
    FlatMaterialEvalQueue basicEvalMaterialQueue;
    FlatMaterialEvalQueue universalEvalMaterialQueue;
    std::vector<ShadowRayWorkItem> shadowRayQueue;
    std::vector<GetBSSRDFAndProbeRayWorkItem> bssrdfEvalQueue;
    std::vector<SubsurfaceScatterWorkItem> subsurfaceScatterQueue;

    uint64_t cameraRays = 0;
    std::vector<uint64_t> indirectRays;
    std::vector<uint64_t> shadowRays;

    TileWavefrontState(int maxDepth, bool initVisSurf, bool haveMedia,
                       bool haveSubsurface)
        : indirectRays(maxDepth + 1, 0), shadowRays(maxDepth, 0) {
        if (initVisSurf)
            visibleSurface.resize(kMaxBatchRays);
        rayQueues[0].reserve(kMaxBatchRays);
        rayQueues[1].reserve(kMaxBatchRays);
        shadowRayQueue.reserve(kMaxBatchRays);
        if (haveMedia)
            mediumSampleQueue.reserve(kMaxBatchRays);
        if (haveSubsurface) {
            bssrdfEvalQueue.reserve(kMaxBatchRays);
            subsurfaceScatterQueue.reserve(kMaxBatchRays);
        }
    }
};

inline int SampleMediumMode(Float pAbsorb, Float pScatter, Float pNull, Float u) {
    Float pAS = pAbsorb + pScatter;
    Float up = u * (pAS + pNull);
    if (up < pAbsorb)
        return 0;
    if (up < pAS)
        return 1;
    if (pNull > 0)
        return 2;
    return pScatter > 0 ? 1 : 0;
}

template <typename ConcreteSampler>
class CPUTiledRunner {
  public:
    CPUTiledRunner(WavefrontPathIntegrator &wf, Primitive prim,
                   const ConcreteSampler &protoSampler)
        : wf(wf),
          prim(prim),
          bvh(prim.CastOrNullptr<BVHAggregate>()),
          rgbFilm(wf.film.CastOrNullptr<RGBFilm>()),
          perspCam(wf.camera.CastOrNullptr<PerspectiveCamera>()),
          protoSampler(protoSampler),
          hasInfiniteLights(!wf.infiniteLights->empty()),
          hasNullMaterial(prim ? prim.HasNullMaterial() : false),
          disableTexFilter(GetOptions().disableTextureFiltering),
          disableWlJitter(GetOptions().disableWavelengthJitter),
          sppScale(GetOptions().disablePixelJitter
                       ? Float(1)
                       : ComputeRayDiffScale(wf.samplesPerPixel)) {
        for (unsigned int tag = 0; tag < Material::NumTags(); ++tag) {
            bool hasBasic = wf.haveBasicEvalMaterial[tag];
            bool hasUniv = wf.haveUniversalEvalMaterial[tag];
            if (hasBasic && !hasUniv)
                materialQueueMode[tag] = 0;
            else if (!hasBasic && hasUniv)
                materialQueueMode[tag] = 1;
            else
                materialQueueMode[tag] = 2;
        }
    }

    void Run(int firstSampleIndex, int lastSampleIndex) {
        Bounds2i pixelBounds = wf.film.PixelBounds();
        Vector2i res = pixelBounds.Diagonal();
        int nTilesX = (res.x + kTileSize - 1) / kTileSize;
        int nTilesY = (res.y + kTileSize - 1) / kTileSize;
        int nTiles = nTilesX * nTilesY;

        ProgressReporter progress(nTiles, "Rendering", Options->quiet);
        std::atomic<int> nextTile{0};
        std::mutex statsMutex;

        int nWorkers = std::max(1, std::min(nTiles, RunningThreads()));
        ParallelFor(0, nWorkers, [&](int64_t) {
            TileWavefrontState st(wf.maxDepth, wf.initializeVisibleSurface,
                                  wf.haveMedia, wf.haveSubsurface);
            ConcreteSampler pixelSampler = protoSampler;

            while (true) {
                int tileIdx = nextTile.fetch_add(1, std::memory_order_relaxed);
                if (tileIdx >= nTiles)
                    break;

                int tx = tileIdx % nTilesX;
                int ty = tileIdx / nTilesX;
                int x0 = pixelBounds.pMin.x + tx * kTileSize;
                int y0 = pixelBounds.pMin.y + ty * kTileSize;
                int x1 = std::min(x0 + kTileSize, pixelBounds.pMax.x);
                int y1 = std::min(y0 + kTileSize, pixelBounds.pMax.y);

                for (int s0 = firstSampleIndex; s0 < lastSampleIndex;
                     s0 += kSamplesPerBatch) {
                    int s1 = std::min(s0 + kSamplesPerBatch, lastSampleIndex);
                    ProcessTileBatch(st, pixelSampler, x0, y0, x1, y1, s0, s1);
                }

                progress.Update();
            }

            std::lock_guard<std::mutex> lock(statsMutex);
            wf.stats->cameraRays += st.cameraRays;
            for (size_t i = 0; i < st.indirectRays.size(); ++i)
                wf.stats->indirectRays[i] += st.indirectRays[i];
            for (size_t i = 0; i < st.shadowRays.size(); ++i)
                wf.stats->shadowRays[i] += st.shadowRays[i];
        });

        progress.Done();
    }

  private:
    pstd::optional<ShapeIntersection> IntersectPrim(const Ray &ray,
                                                    Float tMax = Infinity) const {
        if (bvh)
            return bvh->Intersect(ray, tMax);
        return prim ? prim.Intersect(ray, tMax) : pstd::optional<ShapeIntersection>();
    }

    bool IntersectPPrim(const Ray &ray, Float tMax = Infinity) const {
        if (bvh)
            return bvh->IntersectP(ray, tMax);
        return prim && prim.IntersectP(ray, tMax);
    }

    RaySamples GenerateSamplesFor(ConcreteSampler &pixelSampler, Point2i pPixel,
                                  int sampleIndex, int depth) const {
        int dimension = 6 + 7 * depth;
        if (wf.haveSubsurface)
            dimension += 3 * depth;
        pixelSampler.StartPixelSample(pPixel, sampleIndex, dimension);

        RaySamples rs;
        rs.direct.uc = pixelSampler.Get1D();
        rs.direct.u = pixelSampler.Get2D();
        rs.indirect.uc = pixelSampler.Get1D();
        rs.indirect.u = pixelSampler.Get2D();
        rs.indirect.rr = pixelSampler.Get1D();
        rs.haveSubsurface = wf.haveSubsurface;
        if (wf.haveSubsurface) {
            rs.subsurface.uc = pixelSampler.Get1D();
            rs.subsurface.u = pixelSampler.Get2D();
        }
        return rs;
    }

    void AccumulateEscapedRay(TileWavefrontState &st, const Point3f &rayo,
                              const Vector3f &rayd, int depth,
                              const SampledWavelengths &lambda, int pixelIndex,
                              const SampledSpectrum &beta, bool specularBounce,
                              const SampledSpectrum &r_u, const SampledSpectrum &r_l,
                              const LightSampleContext &prevIntrCtx) const {
        if (!hasInfiniteLights)
            return;
        SampledSpectrum L(0.f);
        Ray r(rayo, rayd);
        for (const auto &light : *wf.infiniteLights) {
            if (SampledSpectrum Le = light.Le(r, lambda); Le) {
                if (depth == 0 || specularBounce) {
                    L += beta * Le / r_u.Average();
                } else {
                    Float lightChoicePDF = wf.lightSampler.PMF(prevIntrCtx, light);
                    SampledSpectrum rl =
                        r_l * lightChoicePDF * light.PDF_Li(prevIntrCtx, rayd, true);
                    L += beta * Le / (r_u + rl).Average();
                }
            }
        }
        if (L)
            st.pixels[pixelIndex].L += L;
    }

    void AccumulateAreaLight(TileWavefrontState &st, Light areaLight, const Point3f &p,
                             const Normal3f &n, const Point2f &uv, const Vector3f &wo,
                             const SampledWavelengths &lambda, int depth,
                             const SampledSpectrum &beta, const SampledSpectrum &r_u,
                             const SampledSpectrum &r_l,
                             const LightSampleContext &prevIntrCtx,
                             bool specularBounce, int pixelIndex) const {
        SampledSpectrum Le = areaLight.L(p, n, uv, wo, lambda);
        if (!Le)
            return;
        SampledSpectrum L;
        if (depth == 0 || specularBounce) {
            L = beta * Le / r_u.Average();
        } else {
            Vector3f wi = -wo;
            Float lightChoicePDF = wf.lightSampler.PMF(prevIntrCtx, areaLight);
            Float lightPDF = lightChoicePDF * areaLight.PDF_Li(prevIntrCtx, wi, true);
            SampledSpectrum rl = r_l * lightPDF;
            L = beta * Le / (r_u + rl).Average();
        }
        st.pixels[pixelIndex].L += L;
    }

    void EnqueueMaterialEval(TileWavefrontState &st, Material material,
                             const Point3fi &pi, const Normal3f &n,
                             const Vector3f &dpdu, const Vector3f &dpdv, Float time,
                             int depth, const Normal3f &ns, const Vector3f &dpdus,
                             const Vector3f &dpdvs, const Normal3f &dndus,
                             const Normal3f &dndvs, const Point2f &uv, int faceIndex,
                             const SampledWavelengths &lambda, int pixelIndex,
                             int anyNonSpecularBounces, const Vector3f &wo,
                             const SampledSpectrum &beta, const SampledSpectrum &r_u,
                             Float etaScale,
                             const MediumInterface &mediumInterface) const {
        uint8_t mode = materialQueueMode[material.Tag()];
        auto enqueue = [&](auto ptr) {
            using ConcreteMaterial = typename std::remove_reference_t<decltype(*ptr)>;
            if constexpr (!std::is_same_v<ConcreteMaterial, MixMaterial>) {
                FlatMaterialEvalQueue *q;
                if (mode == 0) {
                    q = &st.basicEvalMaterialQueue;
                } else if (mode == 1) {
                    q = &st.universalEvalMaterialQueue;
                } else {
                    FloatTexture displacement = ptr->GetDisplacement();
                    q = (ptr->CanEvaluateTextures(BasicTextureEvaluator()) &&
                         (!displacement ||
                          BasicTextureEvaluator().CanEvaluate({displacement}, {})))
                            ? &st.basicEvalMaterialQueue
                            : &st.universalEvalMaterialQueue;
                }
                q->Push(MaterialEvalWorkItem<ConcreteMaterial>{ptr,
                                                               pi,
                                                               n,
                                                               dpdu,
                                                               dpdv,
                                                               time,
                                                               depth,
                                                               ns,
                                                               dpdus,
                                                               dpdvs,
                                                               dndus,
                                                               dndvs,
                                                               uv,
                                                               faceIndex,
                                                               lambda,
                                                               pixelIndex,
                                                               anyNonSpecularBounces,
                                                               wo,
                                                               beta,
                                                               r_u,
                                                               etaScale,
                                                               mediumInterface});
            }
        };
        material.Dispatch(enqueue);
    }

    void ProcessMediumInteraction(TileWavefrontState &st,
                                  std::vector<RayWorkItem> &nextRays) const {
        for (const MediumSampleWorkItem &w : st.mediumSampleQueue) {
            Ray ray = w.ray;
            Float tMax = w.tMax;
            SampledWavelengths lambda = w.lambda;
            SampledSpectrum beta = w.beta;
            SampledSpectrum r_u = w.r_u;
            SampledSpectrum r_l = w.r_l;
            SampledSpectrum L(0.f);
            const TilePixelState &pixel = st.pixels[w.pixelIndex];
            RNG rng = WavefrontMediumRNG(ray, tMax, pixel.pPixel, pixel.sampleIndex,
                                         w.depth, GetOptions().seed);

            bool scattered = false;
            Float uDist = rng.Uniform<Float>();

#ifndef PBRT_IS_GPU_CODE
            if (const NanoVDBMedium *nvdb = ray.medium.CastOrNullptr<NanoVDBMedium>();
                nvdb && nvdb->IsAchromatic()) {
                int depthCopy = w.depth;
                int64_t interactions = 0;
                Point3f scatterP;
                PhaseFunction scatterPhase;
                int rc = nvdb->DeltaTrackAchromatic<true>(ray, tMax, uDist, rng, lambda,
                                                    depthCopy, wf.maxDepth, L, beta, r_u,
                                                    r_l, &scatterP, &scatterPhase,
                                                    &interactions);
                if (rc == 2) {
                    beta = SampledSpectrum(0.f);
                } else if (rc == 1) {
                    auto enqueue = [&](auto ptr) {
                        using PF = typename std::remove_const_t<
                            std::remove_reference_t<decltype(*ptr)>>;
                        st.mediumScatterQueue.Push(
                            MediumScatterWorkItem<PF>{
                                scatterP, w.depth, lambda, beta, r_u, ptr, -ray.d,
                                ray.time, w.etaScale, ray.medium, w.pixelIndex});
                    };
                    if (w.depth < wf.maxDepth && beta && r_u)
                        scatterPhase.Dispatch(enqueue);
                    scattered = true;
                }
            } else
#endif
            {
                Float uMode = rng.Uniform<Float>();
                SampledSpectrum T_maj = SampleT_maj(
                    ray, tMax, uDist, rng, lambda,
                    [&](Point3f p, MediumProperties mp, SampledSpectrum sigma_maj,
                        SampledSpectrum T_maj) {
                        if (w.depth < wf.maxDepth && mp.Le) {
                            Float pr = sigma_maj[0] * T_maj[0];
                            if (pr > 0) {
                                SampledSpectrum r_e = r_u * sigma_maj * T_maj / pr;
                                if (r_e)
                                    L += beta * mp.sigma_a * T_maj * mp.Le /
                                         (pr * r_e.Average());
                            }
                        }

                        Float pAbsorb = mp.sigma_a[0] / sigma_maj[0];
                        Float pScatter = mp.sigma_s[0] / sigma_maj[0];
                        Float pNull = std::max<Float>(0, 1 - pAbsorb - pScatter);

                        int mode = SampleMediumMode(pAbsorb, pScatter, pNull, uMode);
                        if (mode == 0) {
                            beta = SampledSpectrum(0.f);
                            return false;
                        } else if (mode == 1) {
                            Float pr = T_maj[0] * mp.sigma_s[0];
                            if (pr == 0) {
                                beta = SampledSpectrum(0.f);
                                return false;
                            }
                            beta *= T_maj * mp.sigma_s / pr;
                            r_u *= T_maj * mp.sigma_s / pr;

                            auto enqueue = [&](auto ptr) {
                                using PhaseFunction = typename std::remove_const_t<
                                    std::remove_reference_t<decltype(*ptr)>>;
                                st.mediumScatterQueue.Push(
                                    MediumScatterWorkItem<PhaseFunction>{
                                        p, w.depth, lambda, beta, r_u, ptr, -ray.d,
                                        ray.time, w.etaScale, ray.medium, w.pixelIndex});
                            };
                            if (w.depth < wf.maxDepth && beta && r_u)
                                mp.phase.Dispatch(enqueue);

                            scattered = true;
                            return false;
                        } else {
                            SampledSpectrum sigma_n =
                                ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
                            Float pr = T_maj[0] * sigma_n[0];
                            if (pr == 0) {
                                beta = SampledSpectrum(0.f);
                                return false;
                            }
                            beta *= T_maj * sigma_n / pr;
                            r_u *= T_maj * sigma_n / pr;
                            r_l *= T_maj * sigma_maj / pr;
                            uMode = rng.Uniform<Float>();
                            return beta && r_u;
                        }
                    });

                if (!scattered && beta) {
                    if (T_maj[0] == 0)
                        beta = SampledSpectrum(0.f);
                    else {
                        beta *= T_maj / T_maj[0];
                        r_u *= T_maj / T_maj[0];
                        r_l *= T_maj / T_maj[0];
                    }
                }
            }

            if (L)
                st.pixels[w.pixelIndex].L += L;

            if (scattered || !beta || !r_u)
                continue;

            if (w.tMax == Infinity) {
                AccumulateEscapedRay(st, ray.o, ray.d, w.depth, lambda, w.pixelIndex,
                                     beta, w.specularBounce != 0, r_u, r_l,
                                     w.prevIntrCtx);
                continue;
            }

            Material material = w.material;
            const MixMaterial *mix = material.CastOrNullptr<MixMaterial>();
            while (mix) {
                SurfaceInteraction intr(w.pi, w.uv, w.wo, w.dpdus, w.dpdvs, w.dndus,
                                        w.dndvs, ray.time, false);
                intr.faceIndex = w.faceIndex;
                MaterialEvalContext ctx(intr);
                material = mix->ChooseMaterial(BasicTextureEvaluator(), ctx);
                mix = material.CastOrNullptr<MixMaterial>();
            }

            if (!material) {
                Interaction intr(w.pi, w.n, ray.time);
                intr.mediumInterface = &w.mediumInterface;
                Ray newRay = intr.SpawnRay(ray.d);
                nextRays.push_back(RayWorkItem{newRay, w.depth, lambda, w.pixelIndex,
                                               beta, r_u, r_l, w.prevIntrCtx, w.etaScale,
                                               w.specularBounce,
                                               w.anyNonSpecularBounces});
                continue;
            }

            if (w.areaLight)
                AccumulateAreaLight(st, w.areaLight, Point3f(w.pi), w.n, w.uv, -ray.d,
                                    lambda, w.depth, beta, r_u, r_l, w.prevIntrCtx,
                                    w.specularBounce != 0, w.pixelIndex);

            if (w.depth >= wf.maxDepth)
                continue;

            EnqueueMaterialEval(st, material, w.pi, w.n, w.dpdu, w.dpdv, ray.time,
                                w.depth, w.ns, w.dpdus, w.dpdvs, w.dndus, w.dndvs, w.uv,
                                w.faceIndex, lambda, w.pixelIndex,
                                w.anyNonSpecularBounces, -ray.d, beta, r_u, w.etaScale,
                                w.mediumInterface);
        }
        st.mediumSampleQueue.clear();
    }

    template <typename ConcretePhaseFunction>
    void ProcessMediumScatteringType(TileWavefrontState &st,
                                     ConcreteSampler &pixelSampler,
                                     std::vector<RayWorkItem> &nextRays) const {
        auto &q = st.mediumScatterQueue
                      .Get<MediumScatterWorkItem<ConcretePhaseFunction>>();
        if (q.empty())
            return;

        for (const auto &w : q) {
            const TilePixelState &ps = st.pixels[w.pixelIndex];
            RaySamples raySamples =
                GenerateSamplesFor(pixelSampler, ps.pPixel, ps.sampleIndex, w.depth);
            Vector3f wo = w.wo;

            LightSampleContext ctx(Point3fi(w.p), Normal3f(0, 0, 0), Normal3f(0, 0, 0));
            pstd::optional<SampledLight> sampledLight =
                wf.lightSampler.Sample(ctx, raySamples.direct.uc);

            if (sampledLight) {
                Light light = sampledLight->light;
                pstd::optional<LightLiSample> ls =
                    light.SampleLi(ctx, raySamples.direct.u, w.lambda, true);
                if (ls && ls->L && ls->pdf > 0) {
                    Vector3f wi = ls->wi;
                    SampledSpectrum beta = w.beta * w.phase->p(wo, wi);
                    Float lightPDF = ls->pdf * sampledLight->p;
                    Float phasePDF =
                        IsDeltaLight(light.Type()) ? 0.f : w.phase->PDF(wo, wi);
                    SampledSpectrum r_u = w.r_u * phasePDF;
                    SampledSpectrum r_l = w.r_u * lightPDF;
                    SampledSpectrum Ld = beta * ls->L;
                    Ray ray(w.p, ls->pLight.p() - w.p, w.time, w.medium);
                    st.shadowRayQueue.push_back(ShadowRayWorkItem{
                        ray, 1 - ShadowEpsilon, w.lambda, Ld, r_u, r_l, w.pixelIndex});
                }
            }

            pstd::optional<PhaseFunctionSample> phaseSample =
                w.phase->Sample_p(wo, raySamples.indirect.u);
            if (!phaseSample || phaseSample->pdf == 0)
                continue;

            SampledSpectrum beta = w.beta * phaseSample->p / phaseSample->pdf;
            SampledSpectrum r_u = w.r_u;
            SampledSpectrum r_l = w.r_u / phaseSample->pdf;

            SampledSpectrum rrBeta = beta * w.etaScale / r_u.Average();
            if (rrBeta.MaxComponentValue() < 1 && w.depth >= 1) {
                Float qRR = std::max<Float>(0, 1 - rrBeta.MaxComponentValue());
                if (raySamples.indirect.rr < qRR)
                    continue;
                beta /= 1 - qRR;
            }

            Ray ray(w.p, phaseSample->wi, w.time, w.medium);
            nextRays.push_back(RayWorkItem{ray, w.depth + 1, w.lambda, w.pixelIndex,
                                           beta, r_u, r_l, ctx, w.etaScale, 0, 1});
        }
        q.clear();
    }

    template <typename ConcreteMaterial, typename TextureEvaluator>
    void ProcessMaterialType(TileWavefrontState &st, FlatMaterialEvalQueue &evalQ,
                             ConcreteSampler &pixelSampler,
                             std::vector<RayWorkItem> &nextRays) const {
        auto &q = evalQ.Get<MaterialEvalWorkItem<ConcreteMaterial>>();
        if (q.empty())
            return;

        TextureEvaluator texEval;
        for (const auto &w : q) {
            if (w.depth >= wf.maxDepth)
                continue;

            const bool needsDiffs = w.material->NeedsDifferentials();
            Vector3f dpdx{}, dpdy{};
            Float dudx = 0, dudy = 0, dvdx = 0, dvdy = 0;
            if (!disableTexFilter &&
                (needsDiffs || (w.depth == 0 && wf.initializeVisibleSurface))) {
                Approximate_dp_dxy_Scaled(wf.camera, Point3f(w.pi), w.n, w.time, sppScale,
                                          &dpdx, &dpdy);
                if (needsDiffs) {
                    Vector3f dpdu = w.dpdu, dpdv = w.dpdv;
                    Float ata00 = Dot(dpdu, dpdu), ata01 = Dot(dpdu, dpdv);
                    Float ata11 = Dot(dpdv, dpdv);
                    Float invDet = 1 / DifferenceOfProducts(ata00, ata11, ata01, ata01);
                    invDet = IsFinite(invDet) ? invDet : 0.f;

                    Float atb0x = Dot(dpdu, dpdx), atb1x = Dot(dpdv, dpdx);
                    Float atb0y = Dot(dpdu, dpdy), atb1y = Dot(dpdv, dpdy);

                    dudx = DifferenceOfProducts(ata11, atb0x, ata01, atb1x) * invDet;
                    dvdx = DifferenceOfProducts(ata00, atb1x, ata01, atb0x) * invDet;
                    dudy = DifferenceOfProducts(ata11, atb0y, ata01, atb1y) * invDet;
                    dvdy = DifferenceOfProducts(ata00, atb1y, ata01, atb0y) * invDet;

                    dudx = IsFinite(dudx) ? Clamp(dudx, -1e8f, 1e8f) : 0.f;
                    dvdx = IsFinite(dvdx) ? Clamp(dvdx, -1e8f, 1e8f) : 0.f;
                    dudy = IsFinite(dudy) ? Clamp(dudy, -1e8f, 1e8f) : 0.f;
                    dvdy = IsFinite(dvdy) ? Clamp(dvdy, -1e8f, 1e8f) : 0.f;
                }
            }

            Normal3f ns = w.ns;
            Vector3f dpdus = w.dpdus;
            {
                FloatTexture displacement = w.material->GetDisplacement();
                const Image *normalMap = w.material->GetNormalMap();
                if (normalMap) {
                    NormalBumpEvalContext bctx =
                        w.GetNormalBumpEvalContext(dpdx, dpdy, dudx, dudy, dvdx, dvdy);
                    Vector3f dpdvs;
                    NormalMap(*normalMap, bctx, &dpdus, &dpdvs);
                    ns = Normal3f(Normalize(Cross(dpdus, dpdvs)));
                    ns = FaceForward(ns, w.n);
                } else if (displacement) {
                    NormalBumpEvalContext bctx =
                        w.GetNormalBumpEvalContext(dpdx, dpdy, dudx, dudy, dvdx, dvdy);
                    Vector3f dpdvs;
                    BumpMap(texEval, displacement, bctx, &dpdus, &dpdvs);
                    ns = Normal3f(Normalize(Cross(dpdus, dpdvs)));
                    ns = FaceForward(ns, w.n);
                }
            }

            SampledWavelengths lambda = w.lambda;
            MaterialEvalContext ctx =
                w.GetMaterialEvalContext(dpdx, dpdy, dudx, dudy, dvdx, dvdy, ns, dpdus);
            using ConcreteBxDF = typename ConcreteMaterial::BxDF;
            ConcreteBxDF bxdf = w.material->GetBxDF(texEval, ctx, lambda);
            BSDF bsdf(ctx.ns, ctx.dpdus, &bxdf);
            if (lambda.SecondaryTerminated())
                st.pixels[w.pixelIndex].lambda = lambda;

            if (wf.regularize && w.anyNonSpecularBounces)
                bxdf.Regularize();

            if (w.depth == 0 && wf.initializeVisibleSurface) {
                SurfaceInteraction isect;
                isect.pi = w.pi;
                isect.n = w.n;
                isect.shading.n = ns;
                isect.uv = w.uv;
                isect.wo = w.wo;
                isect.time = w.time;
                isect.dpdx = dpdx;
                isect.dpdy = dpdy;

                constexpr int nRhoSamples = 16;
                const Float ucRho[nRhoSamples] = {
                    0.75741637, 0.37870818, 0.7083487,  0.18935409,
                    0.9149363,  0.35417435, 0.5990858,  0.09467703,
                    0.8578725,  0.45746812, 0.686759,   0.17708716,
                    0.9674518,  0.2995429,  0.5083201,  0.047338516};
                const Point2f uRho[nRhoSamples] = {
                    Point2f(0.855985, 0.570367), Point2f(0.381823, 0.851844),
                    Point2f(0.285328, 0.764262), Point2f(0.733380, 0.114073),
                    Point2f(0.542663, 0.344465), Point2f(0.127274, 0.414848),
                    Point2f(0.964700, 0.947162), Point2f(0.594089, 0.643463),
                    Point2f(0.095109, 0.170369), Point2f(0.825444, 0.263359),
                    Point2f(0.429467, 0.454469), Point2f(0.244460, 0.816459),
                    Point2f(0.756135, 0.731258), Point2f(0.516165, 0.152852),
                    Point2f(0.180888, 0.214174), Point2f(0.898579, 0.503897)};
                SampledSpectrum albedo = bsdf.rho(isect.wo, ucRho, uRho);
                st.visibleSurface[w.pixelIndex] = VisibleSurface(isect, albedo, lambda);
            }

            const TilePixelState &ps = st.pixels[w.pixelIndex];
            RaySamples raySamples =
                GenerateSamplesFor(pixelSampler, ps.pPixel, ps.sampleIndex, w.depth);
            if (wf.haveSubsurface)
                st.samples[w.pixelIndex] = raySamples;

            Vector3f wo = w.wo;
            pstd::optional<BSDFSample> bsdfSample = bsdf.Sample_f<ConcreteBxDF>(
                wo, raySamples.indirect.uc, raySamples.indirect.u);
            if (bsdfSample) {
                Vector3f wi = bsdfSample->wi;
                SampledSpectrum beta =
                    w.beta * bsdfSample->f * AbsDot(wi, ns) / bsdfSample->pdf;
                SampledSpectrum r_u = w.r_u, r_l;
                if (bsdfSample->pdfIsProportional)
                    r_l = r_u / bsdf.PDF<ConcreteBxDF>(wo, bsdfSample->wi);
                else
                    r_l = r_u / bsdfSample->pdf;

                Float etaScale = w.etaScale;
                if (bsdfSample->IsTransmission())
                    etaScale *= Sqr(bsdfSample->eta);

                SampledSpectrum rrBeta = beta * etaScale / r_u.Average();
                if (rrBeta.MaxComponentValue() < 1 && w.depth >= 1) {
                    Float qRR = std::max<Float>(0, 1 - rrBeta.MaxComponentValue());
                    if (raySamples.indirect.rr < qRR)
                        beta = SampledSpectrum(0.f);
                    else
                        beta /= 1 - qRR;
                }

                if (beta) {
                    if (bsdfSample->IsTransmission() &&
                        w.material->HasSubsurfaceScattering()) {
                        st.bssrdfEvalQueue.push_back(GetBSSRDFAndProbeRayWorkItem{
                            w.material, lambda, beta, r_u, Point3f(w.pi), wo, w.n, ns,
                            dpdus, w.uv, w.time, w.depth, w.mediumInterface, etaScale,
                            w.pixelIndex});
                    } else {
                        Ray ray = SpawnRay(w.pi, w.n, w.time, wi);
                        if (wf.haveMedia)
                            ray.medium = Dot(ray.d, w.n) > 0 ? w.mediumInterface.outside
                                                             : w.mediumInterface.inside;
                        bool anyNonSpec =
                            !bsdfSample->IsSpecular() || w.anyNonSpecularBounces;
                        LightSampleContext lctx(w.pi, w.n, ns);
                        nextRays.push_back(RayWorkItem{ray, w.depth + 1, lambda,
                                                       w.pixelIndex, beta, r_u, r_l, lctx,
                                                       etaScale,
                                                       int(bsdfSample->IsSpecular()),
                                                       int(anyNonSpec)});
                    }
                }
            }

            BxDFFlags flags = bxdf.Flags();
            if (IsNonSpecular(flags)) {
                LightSampleContext lctx(w.pi, w.n, ns);
                if (IsReflective(flags) && !IsTransmissive(flags))
                    lctx.pi = OffsetRayOrigin(lctx.pi, w.n, wo);
                else if (IsTransmissive(flags) && !IsReflective(flags))
                    lctx.pi = OffsetRayOrigin(lctx.pi, w.n, -wo);

                pstd::optional<SampledLight> sampledLight =
                    wf.lightSampler.Sample(lctx, raySamples.direct.uc);
                if (!sampledLight)
                    continue;
                Light light = sampledLight->light;

                pstd::optional<LightLiSample> ls =
                    light.SampleLi(lctx, raySamples.direct.u, lambda, true);
                if (!ls || !ls->L || ls->pdf == 0)
                    continue;

                Vector3f wi = ls->wi;
                Vector3f woLocal = bsdf.RenderToLocal(wo);
                if (woLocal.z == 0)
                    continue;
                Vector3f wiLocal = bsdf.RenderToLocal(wi);
                Float bsdfPDF = 0.f;
                SampledSpectrum f =
                    IsDeltaLight(light.Type())
                        ? bxdf.f(woLocal, wiLocal, TransportMode::Radiance)
                        : bxdf.f_and_PDF(woLocal, wiLocal, &bsdfPDF,
                                         TransportMode::Radiance);
                if (!f)
                    continue;

                SampledSpectrum beta = w.beta * f * AbsDot(wi, ns);
                Float lightPDF = ls->pdf * sampledLight->p;
                SampledSpectrum r_u = w.r_u * bsdfPDF;
                SampledSpectrum r_l = w.r_u * lightPDF;
                SampledSpectrum Ld = beta * ls->L;

                Ray ray = SpawnRayTo(w.pi, w.n, w.time, ls->pLight.pi, ls->pLight.n);
                if (wf.haveMedia)
                    ray.medium = Dot(ray.d, w.n) > 0 ? w.mediumInterface.outside
                                                     : w.mediumInterface.inside;
                st.shadowRayQueue.push_back(ShadowRayWorkItem{
                    ray, 1 - ShadowEpsilon, lambda, Ld, r_u, r_l, w.pixelIndex});
            }
        }
        q.clear();
    }

    void TraceShadowRaysBatch(TileWavefrontState &st, int iter) const {
        if (st.shadowRayQueue.empty())
            return;
        if (iter < int(st.shadowRays.size()))
            st.shadowRays[iter] += st.shadowRayQueue.size();

        if (!wf.haveMedia) {
            for (const ShadowRayWorkItem &w : st.shadowRayQueue) {
                bool hit = IntersectPPrim(w.ray, w.tMax);
                if (!hit) {
                    SampledSpectrum Ld = w.Ld / (w.r_u + w.r_l).Average();
                    st.pixels[w.pixelIndex].L += Ld;
                }
            }
        } else {
            for (const ShadowRayWorkItem &sr : st.shadowRayQueue) {
                if (!sr.ray.medium && !hasNullMaterial) {
                    bool hit = (sr.ray.d != Vector3f(0, 0, 0)) &&
                               IntersectPPrim(sr.ray, sr.tMax);
                    if (!hit) {
                        // Match TraceTransmittance's normalization of a vacuum
                        // segment in a scene with media, including its rounding.
                        SampledSpectrum Ld =
                            sr.Ld * (SampledSpectrum(1) / (sr.r_u + sr.r_l).Average());
                        st.pixels[sr.pixelIndex].L += Ld;
                    }
                    continue;
                }

                SampledWavelengths lambda = sr.lambda;
                SampledSpectrum Ld = sr.Ld;
                Ray ray = sr.ray;
                Float tMax = sr.tMax;
                Point3f pLight = ray(tMax);
                const TilePixelState &ps = st.pixels[sr.pixelIndex];
                RNG rng = WavefrontShadowRNG(ray, ps.pPixel, ps.sampleIndex, ps.depth,
                                             GetOptions().seed);

                SampledSpectrum T_ray(1.f);
                SampledSpectrum r_u(1.f), r_l(1.f);

                while (ray.d != Vector3f(0, 0, 0)) {
                    pstd::optional<ShapeIntersection> si = IntersectPrim(ray, tMax);
                    if (si && si->intr.material) {
                        T_ray = SampledSpectrum(0.f);
                        break;
                    }

                    if (ray.medium) {
                        Float tEnd =
                            si ? ShadowBoundaryParameter(ray, si->intr.p()) : tMax;
#ifndef PBRT_IS_GPU_CODE
                        if (const NanoVDBMedium *nvdb =
                                ray.medium.CastOrNullptr<NanoVDBMedium>();
                            nvdb && nvdb->IsAchromatic()) {
                            nvdb->RatioTrackAchromatic(ray, tEnd, rng, T_ray, r_l, r_u);
                        } else
#endif
                        {
                            SampledSpectrum T_maj = SampleT_maj<false>(
                                ray, tEnd, rng.Uniform<Float>(), rng, lambda,
                                [&](Point3f p, MediumProperties mp,
                                    SampledSpectrum sigma_maj, SampledSpectrum T_maj) {
                                    SampledSpectrum sigma_n =
                                        ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
                                    Float pr = T_maj[0] * sigma_maj[0];
                                    if (pr == 0) {
                                        T_ray = SampledSpectrum(0.f);
                                        return false;
                                    }
                                    T_ray *= T_maj * sigma_n / pr;
                                    r_l *= T_maj * sigma_maj / pr;
                                    r_u *= T_maj * sigma_n / pr;

                                    SampledSpectrum Tr = T_ray / (r_l + r_u).Average();
                                    if (Tr.MaxComponentValue() < 0.05f) {
                                        Float q = 0.75f;
                                        if (rng.Uniform<Float>() < q)
                                            T_ray = SampledSpectrum(0.f);
                                        else
                                            T_ray /= 1 - q;
                                    }
                                    return bool(T_ray);
                                });
                            if (T_maj[0] == 0)
                                T_ray = SampledSpectrum(0.f);
                            else {
                                T_ray *= T_maj / T_maj[0];
                                r_l *= T_maj / T_maj[0];
                                r_u *= T_maj / T_maj[0];
                            }
                        }
                    }

                    if (!si || !T_ray)
                        break;

                    ray = si->intr.SpawnRayTo(pLight);
                }

                if (T_ray) {
                    Ld *= T_ray / (sr.r_u * r_u + sr.r_l * r_l).Average();
                    st.pixels[sr.pixelIndex].L += Ld;
                }
            }
        }
        st.shadowRayQueue.clear();
    }

    void ProcessSubsurface(TileWavefrontState &st, int iter,
                           std::vector<RayWorkItem> &nextRays) const {
        if (!wf.haveSubsurface || st.bssrdfEvalQueue.empty())
            return;

        for (const auto &w : st.bssrdfEvalQueue) {
            const SubsurfaceMaterial *material = w.material.Cast<SubsurfaceMaterial>();
            MaterialEvalContext ctx = w.GetMaterialEvalContext();
            SampledWavelengths lambda = w.lambda;
            using BSSRDF = typename SubsurfaceMaterial::BSSRDF;
            BSSRDF bssrdf = material->GetBSSRDF(BasicTextureEvaluator(), ctx, lambda);

            const RaySamples &raySamples = st.samples[w.pixelIndex];
            pstd::optional<BSSRDFProbeSegment> probeSeg =
                bssrdf.SampleSp(raySamples.subsurface.uc, raySamples.subsurface.u);
            if (probeSeg) {
                SubsurfaceScatterWorkItem sw{};
                sw.p0 = probeSeg->p0;
                sw.p1 = probeSeg->p1;
                sw.time = w.time;
                sw.depth = w.depth;
                sw.material = material;
                sw.bssrdf = bssrdf;
                sw.lambda = lambda;
                sw.beta = w.beta;
                sw.r_u = w.r_u;
                sw.mediumInterface = w.mediumInterface;
                sw.etaScale = w.etaScale;
                sw.pixelIndex = w.pixelIndex;
                st.subsurfaceScatterQueue.push_back(sw);
            }
        }
        st.bssrdfEvalQueue.clear();

        if (st.subsurfaceScatterQueue.empty())
            return;

        for (auto &w : st.subsurfaceScatterQueue) {
            uint64_t seed = Hash(w.p0, w.p1);
            WeightedReservoirSampler<SubsurfaceInteraction> wrs(seed);
            Interaction base(w.p0, w.time, Medium());
            while (prim) {
                Ray r = base.SpawnRayTo(w.p1);
                if (r.d == Vector3f(0, 0, 0))
                    break;
                pstd::optional<ShapeIntersection> si = IntersectPrim(r, 1);
                if (!si)
                    break;
                base = si->intr;
                if (si->intr.material == w.material)
                    wrs.Add(SubsurfaceInteraction(si->intr), 1.f);
            }
            if (!wrs.HasSample())
                continue;

            Float reservoirPDF = wrs.SampleProbability();
            if (reservoirPDF == 0)
                continue;

            using BSSRDF = TabulatedBSSRDF;
            BSSRDF bssrdf = w.bssrdf;
            using ConcreteBxDF = typename BSSRDF::BxDF;
            ConcreteBxDF bxdf;

            SubsurfaceInteraction intr = wrs.GetSample();
            BSSRDFSample bssrdfSample = bssrdf.ProbeIntersectionToSample(intr, &bxdf);
            if (!bssrdfSample.Sp || !bssrdfSample.pdf)
                continue;

            Float pr = reservoirPDF * bssrdfSample.pdf[0];
            SampledSpectrum betap = w.beta * bssrdfSample.Sp / pr;
            SampledSpectrum r_u = w.r_u * bssrdfSample.pdf / bssrdfSample.pdf[0];
            SampledWavelengths lambda = w.lambda;
            const RaySamples &raySamples = st.samples[w.pixelIndex];
            Vector3f wo = bssrdfSample.wo;
            BSDF &bsdf = bssrdfSample.Sw;

            // Indirect
            {
                pstd::optional<BSDFSample> bsdfSample = bsdf.Sample_f<ConcreteBxDF>(
                    wo, raySamples.indirect.uc, raySamples.indirect.u);
                if (bsdfSample) {
                    Vector3f wi = bsdfSample->wi;
                    SampledSpectrum beta =
                        betap * bsdfSample->f * AbsDot(wi, intr.ns) / bsdfSample->pdf;
                    SampledSpectrum indir_r_u = r_u;
                    SampledSpectrum r_l =
                        bsdfSample->pdfIsProportional
                            ? (r_u / bsdf.PDF<ConcreteBxDF>(wo, bsdfSample->wi))
                            : (r_u / bsdfSample->pdf);
                    Float etaScale = w.etaScale;
                    if (bsdfSample->IsTransmission())
                        etaScale *= Sqr(bsdfSample->eta);

                    SampledSpectrum rrBeta = beta * etaScale / indir_r_u.Average();
                    if (rrBeta.MaxComponentValue() < 1 && w.depth > 1) {
                        Float q = std::max<Float>(0, 1 - rrBeta.MaxComponentValue());
                        if (raySamples.indirect.rr < q)
                            beta = SampledSpectrum(0.f);
                        else
                            beta /= 1 - q;
                    }
                    if (beta) {
                        Ray ray = SpawnRay(intr.pi, intr.n, w.time, wi);
                        if (wf.haveMedia)
                            ray.medium = Dot(ray.d, intr.n) > 0
                                             ? w.mediumInterface.outside
                                             : w.mediumInterface.inside;
                        LightSampleContext lctx(intr.pi, intr.n, intr.ns);
                        nextRays.push_back(RayWorkItem{ray, w.depth + 1, lambda,
                                                       w.pixelIndex, beta, indir_r_u, r_l,
                                                       lctx, etaScale,
                                                       int(bsdfSample->IsSpecular()), 1});
                    }
                }
            }

            // Direct
            if (IsNonSpecular(bsdf.Flags())) {
                LightSampleContext lctx(intr.pi, intr.n, intr.ns);
                pstd::optional<SampledLight> sampledLight =
                    wf.lightSampler.Sample(lctx, raySamples.direct.uc);
                if (!sampledLight)
                    continue;
                Light light = sampledLight->light;
                pstd::optional<LightLiSample> ls =
                    light.SampleLi(lctx, raySamples.direct.u, lambda, true);
                if (!ls || !ls->L || ls->pdf == 0)
                    continue;
                Vector3f wi = ls->wi;
                Vector3f woLocal = bsdf.RenderToLocal(wo);
                if (woLocal.z == 0)
                    continue;
                Vector3f wiLocal = bsdf.RenderToLocal(wi);
                Float bsdfPDF = 0.f;
                SampledSpectrum f =
                    IsDeltaLight(light.Type())
                        ? bxdf.f(woLocal, wiLocal, TransportMode::Radiance)
                        : bxdf.f_and_PDF(woLocal, wiLocal, &bsdfPDF,
                                         TransportMode::Radiance);
                if (!f)
                    continue;
                SampledSpectrum beta = betap * f * AbsDot(wi, intr.ns);
                Float lightPDF = ls->pdf * sampledLight->p;
                SampledSpectrum r_l = r_u * lightPDF;
                SampledSpectrum r_u_dir = r_u * bsdfPDF;
                SampledSpectrum Ld = beta * ls->L;
                Ray ray =
                    SpawnRayTo(intr.pi, intr.n, w.time, ls->pLight.pi, ls->pLight.n);
                if (wf.haveMedia)
                    ray.medium = Dot(ray.d, intr.n) > 0 ? w.mediumInterface.outside
                                                        : w.mediumInterface.inside;
                st.shadowRayQueue.push_back(ShadowRayWorkItem{
                    ray, 1 - ShadowEpsilon, lambda, Ld, r_u_dir, r_l, w.pixelIndex});
            }
        }
        st.subsurfaceScatterQueue.clear();

        TraceShadowRaysBatch(st, iter);
    }

    struct PhaseDispatchCallback {
        const CPUTiledRunner *runner;
        TileWavefrontState *st;
        ConcreteSampler *pixelSampler;
        std::vector<RayWorkItem> *nextRays;
        template <typename ConcretePhaseFunction>
        void operator()() const {
            runner->template ProcessMediumScatteringType<ConcretePhaseFunction>(
                *st, *pixelSampler, *nextRays);
        }
    };

    struct MaterialDispatchCallback {
        const CPUTiledRunner *runner;
        TileWavefrontState *st;
        ConcreteSampler *pixelSampler;
        std::vector<RayWorkItem> *nextRays;
        template <typename ConcreteMaterial>
        void operator()() const {
            if constexpr (!std::is_same_v<ConcreteMaterial, MixMaterial>) {
                int idx = Material::TypeIndex<ConcreteMaterial>();
                if (runner->wf.haveBasicEvalMaterial[idx])
                    runner->template ProcessMaterialType<ConcreteMaterial,
                                                         BasicTextureEvaluator>(
                        *st, st->basicEvalMaterialQueue, *pixelSampler, *nextRays);
                if (runner->wf.haveUniversalEvalMaterial[idx])
                    runner->template ProcessMaterialType<ConcreteMaterial,
                                                         UniversalTextureEvaluator>(
                        *st, st->universalEvalMaterialQueue, *pixelSampler, *nextRays);
            }
        }
    };

    void ProcessTileBatch(TileWavefrontState &st, ConcreteSampler &pixelSampler, int x0,
                          int y0, int x1, int y1, int s0, int s1) const {
        auto &camRays = st.rayQueues[0];
        camRays.clear();

        // 1. Generate camera rays for (x0..x1) x (y0..y1) x (s0..s1)
        // Match GenerateCameraRays even without interactive motion. An
        // identity ray transform still advances the origin by its error bound.
        const Transform movingFromCamera;
        int batchCount = 0;
        for (int y = y0; y < y1; ++y) {
            for (int x = x0; x < x1; ++x) {
                Point2i pPixel(x, y);
                for (int s = s0; s < s1; ++s) {
                    int idx = batchCount++;
                    pixelSampler.StartPixelSample(pPixel, s, 0);

                    Float lu = pixelSampler.Get1D();
                    if (disableWlJitter)
                        lu = 0.5f;
                    SampledWavelengths lambda = rgbFilm ? rgbFilm->SampleWavelengths(lu)
                                                        : wf.film.SampleWavelengths(lu);

                    CameraSample cameraSample =
                        GetCameraSample<ConcreteSampler &>(pixelSampler, pPixel, wf.filter);
                    pstd::optional<CameraRay> cameraRay =
                        perspCam ? perspCam->GenerateRay(cameraSample, lambda)
                                 : wf.camera.GenerateRay(cameraSample, lambda);

                    TilePixelState &ps = st.pixels[idx];
                    ps.pPixel = pPixel;
                    ps.sampleIndex = s;
                    ps.L = SampledSpectrum(0.f);
                    ps.lambda = lambda;
                    ps.filterWeight = cameraSample.filterWeight;
                    if (wf.initializeVisibleSurface)
                        st.visibleSurface[idx] = VisibleSurface();

                    if (cameraRay) {
                        ps.cameraRayWeight = cameraRay->weight;
                        camRays.push_back(RayWorkItem{movingFromCamera(cameraRay->ray), 0,
                                                      lambda, idx,
                                                      SampledSpectrum(1.f),
                                                      SampledSpectrum(1.f),
                                                      SampledSpectrum(1.f),
                                                      LightSampleContext(), 1.f, 0, 0});
                    } else {
                        ps.cameraRayWeight = SampledSpectrum(0.f);
                    }
                }
            }
        }
        st.cameraRays += camRays.size();

        // 2. L2-resident tiled wavefront bounce loop
        int curBuf = 0;
        int maxIters = wf.haveMedia ? wf.maxDepth + 4096 : wf.maxDepth;
        for (int iter = 0; iter <= maxIters; ++iter) {
            auto &curRays = st.rayQueues[curBuf];
            if (curRays.empty())
                break;

            auto &nextRays = st.rayQueues[curBuf ^ 1];
            nextRays.clear();

            if (iter > 0 && iter < int(st.indirectRays.size()))
                st.indirectRays[iter] += curRays.size();

            // 2a. Closest-hit intersection + direct routing
            for (const RayWorkItem &r : curRays) {
                if (wf.haveMedia)
                    st.pixels[r.pixelIndex].depth = r.depth;
                pstd::optional<ShapeIntersection> si = IntersectPrim(r.ray);
                if (!si) {
                    if (r.ray.medium) {
                        MediumSampleWorkItem mw{};
                        mw.ray = r.ray;
                        mw.depth = r.depth;
                        mw.tMax = Infinity;
                        mw.lambda = r.lambda;
                        mw.beta = r.beta;
                        mw.r_u = r.r_u;
                        mw.r_l = r.r_l;
                        mw.pixelIndex = r.pixelIndex;
                        mw.prevIntrCtx = r.prevIntrCtx;
                        mw.specularBounce = r.specularBounce;
                        mw.anyNonSpecularBounces = r.anyNonSpecularBounces;
                        mw.etaScale = r.etaScale;
                        st.mediumSampleQueue.push_back(mw);
                    } else if (hasInfiniteLights) {
                        AccumulateEscapedRay(st, r.ray.o, r.ray.d, r.depth, r.lambda,
                                             r.pixelIndex, r.beta,
                                             r.specularBounce != 0, r.r_u, r.r_l,
                                             r.prevIntrCtx);
                    }
                    continue;
                }

                const SurfaceInteraction &intr = si->intr;
                MediumInterface mi = intr.mediumInterface ? *intr.mediumInterface
                                                          : MediumInterface(r.ray.medium);

                if (r.ray.medium) {
                    st.mediumSampleQueue.push_back(MediumSampleWorkItem{
                        r.ray,
                        r.depth,
                        si->tHit,
                        r.lambda,
                        r.beta,
                        r.r_u,
                        r.r_l,
                        r.pixelIndex,
                        r.prevIntrCtx,
                        r.specularBounce,
                        r.anyNonSpecularBounces,
                        r.etaScale,
                        intr.areaLight,
                        intr.pi,
                        intr.n,
                        intr.dpdu,
                        intr.dpdv,
                        -r.ray.d,
                        intr.uv,
                        intr.material,
                        intr.shading.n,
                        intr.shading.dpdu,
                        intr.shading.dpdv,
                        intr.shading.dndu,
                        intr.shading.dndv,
                        intr.faceIndex,
                        mi});
                    continue;
                }

                Material material = intr.material;
                const MixMaterial *mix = material.CastOrNullptr<MixMaterial>();
                while (mix) {
                    MaterialEvalContext ctx(intr);
                    material = mix->ChooseMaterial(BasicTextureEvaluator(), ctx);
                    mix = material.CastOrNullptr<MixMaterial>();
                }

                if (!material) {
                    Ray newRay = intr.SpawnRay(r.ray.d);
                    nextRays.push_back(RayWorkItem{newRay, r.depth, r.lambda,
                                                   r.pixelIndex, r.beta, r.r_u, r.r_l,
                                                   r.prevIntrCtx, r.etaScale,
                                                   r.specularBounce,
                                                   r.anyNonSpecularBounces});
                    continue;
                }

                if (intr.areaLight)
                    AccumulateAreaLight(st, intr.areaLight, intr.p(), intr.n, intr.uv,
                                        intr.wo, r.lambda, r.depth, r.beta, r.r_u, r.r_l,
                                        r.prevIntrCtx, r.specularBounce != 0,
                                        r.pixelIndex);

                if (r.depth >= wf.maxDepth)
                    continue;

                EnqueueMaterialEval(st, material, intr.pi, intr.n, intr.dpdu, intr.dpdv,
                                    intr.time, r.depth, intr.shading.n, intr.shading.dpdu,
                                    intr.shading.dpdv, intr.shading.dndu,
                                    intr.shading.dndv, intr.uv, intr.faceIndex, r.lambda,
                                    r.pixelIndex, r.anyNonSpecularBounces, intr.wo,
                                    r.beta, r.r_u, r.etaScale, mi);
            }

            // 2b. Medium sampling & scattering
            if (wf.haveMedia && !st.mediumSampleQueue.empty()) {
                ProcessMediumInteraction(st, nextRays);
                ForEachType(PhaseDispatchCallback{this, &st, &pixelSampler, &nextRays},
                            PhaseFunction::Types());
            }

            // 2c. Material-batched BSDF evaluation & sampling
            ForEachType(MaterialDispatchCallback{this, &st, &pixelSampler, &nextRays},
                        Material::Types());

            // 2d. Shadow rays (transmittance or occlusion)
            TraceShadowRaysBatch(st, iter);

            // 2e. Subsurface scattering
            ProcessSubsurface(st, iter, nextRays);

            curBuf ^= 1;
        }

        // 3. Flush tile batch to film
        if (rgbFilm) {
            for (int i = 0; i < batchCount; ++i) {
                const TilePixelState &ps = st.pixels[i];
                SampledSpectrum Lw = ps.L * ps.cameraRayWeight;
                rgbFilm->AddSample(ps.pPixel, Lw, ps.lambda, nullptr, ps.filterWeight);
            }
        } else {
            for (int i = 0; i < batchCount; ++i) {
                const TilePixelState &ps = st.pixels[i];
                SampledSpectrum Lw = ps.L * ps.cameraRayWeight;
                if (wf.initializeVisibleSurface) {
                    VisibleSurface vs = st.visibleSurface[i];
                    wf.film.AddSample(ps.pPixel, Lw, ps.lambda, &vs, ps.filterWeight);
                } else {
                    wf.film.AddSample(ps.pPixel, Lw, ps.lambda, nullptr, ps.filterWeight);
                }
            }
        }
    }

    WavefrontPathIntegrator &wf;
    Primitive prim;
    const BVHAggregate *bvh;
    RGBFilm *rgbFilm;
    const PerspectiveCamera *perspCam;
    ConcreteSampler protoSampler;
    bool hasInfiniteLights;
    bool hasNullMaterial;
    bool disableTexFilter;
    bool disableWlJitter;
    Float sppScale;
    pstd::array<uint8_t, Material::NumTags()> materialQueueMode;
};

}  // namespace

Float WavefrontPathIntegrator::RenderCPUTiled(int firstSampleIndex, int lastSampleIndex) {
    Timer timer;

    auto *cpuAgg = aggregate ? aggregate->AsCPUAggregate() : nullptr;
    CHECK(cpuAgg != nullptr);
    Primitive prim = cpuAgg->GetPrimitive();

    auto dispatchSampler = [&](auto samplerPtr) {
        using ConcreteSampler = std::remove_reference_t<decltype(*samplerPtr)>;
        if constexpr (!std::is_same_v<ConcreteSampler, MLTSampler> &&
                      !std::is_same_v<ConcreteSampler, DebugMLTSampler>) {
            CPUTiledRunner<ConcreteSampler> runner(*this, prim, *samplerPtr);
            runner.Run(firstSampleIndex, lastSampleIndex);
        }
    };
    sampler.DispatchCPU(dispatchSampler);

    return timer.ElapsedSeconds();
}

}  // namespace pbrt
