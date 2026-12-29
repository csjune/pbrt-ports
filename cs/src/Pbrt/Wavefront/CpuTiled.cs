// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// L2-resident 8x8 tiled CPU wavefront execution path + DirectCPUAggregate.
// Mirrors v4o/src/pbrt/wavefront/cpu_tiled.cpp while using zero-allocation
// InlineBxDF, TabulatedBSSRDFCore, TryIntersect, and fused achromatic NanoVDB
// delta/ratio tracking.

namespace Pbrt;

// DirectCPUAggregate exposes the underlying Primitive for L2-resident tiled CPU
// wavefront while implementing the full WavefrontAggregate interface (using
// TryIntersect + achromatic NanoVDB shadow ratio tracking) for fallback paths.
internal sealed class DirectCPUAggregate : WavefrontAggregate
{
    internal readonly Primitive? primitive;

    public DirectCPUAggregate(BasicScene scene, NamedTextures textures,
                              Dictionary<int, List<Light>> shapeIndexToAreaLights, Dictionary<string, Medium> media,
                              Dictionary<string, Material?> namedMaterials, List<Material?> materials)
    {
        primitive = scene.CreateAggregate(textures, shapeIndexToAreaLights, media, namedMaterials, materials);
    }

    public override Bounds3f Bounds() => primitive != null ? primitive.Bounds() : new Bounds3f();

    public override void IntersectClosest(RayQueue rayQueue, EscapedRayQueue? escapedRayQueue,
                                          HitAreaLightQueue hitAreaLightQueue,
                                          MaterialEvalQueue basicEvalMaterialQueue,
                                          MaterialEvalQueue universalEvalMaterialQueue,
                                          MediumSampleQueue? mediumSampleQueue, RayQueue nextRayQueue)
    {
        ParallelFor(0, rayQueue.Size(), (long start, long end) =>
        {
            for (long index = start; index < end; ++index)
            {
                ref readonly RayWorkItem r = ref rayQueue[(int)index];
                ShapeIntersection s = default;
                if (primitive == null || !primitive.TryIntersect(r.ray, Infinity, out s))
                    EnqueueWorkAfterMiss(r, mediumSampleQueue, escapedRayQueue);
                else
                    EnqueueWorkAfterIntersection(r, r.ray.medium, s.tHit, s.intr, mediumSampleQueue,
                                                 nextRayQueue, hitAreaLightQueue, basicEvalMaterialQueue,
                                                 universalEvalMaterialQueue);
            }
        });
    }

    public override void IntersectShadow(ShadowRayQueue shadowRayQueue, PixelSampleState pixelSampleState)
    {
        ParallelFor(0, shadowRayQueue.Size(), (long start, long end) =>
        {
            for (long index = start; index < end; ++index)
            {
                ref readonly ShadowRayWorkItem w = ref shadowRayQueue[(int)index];
                bool hit = primitive != null && primitive.IntersectP(w.ray, w.tMax);
                RecordShadowRayResult(w, pixelSampleState, hit);
            }
        });
    }

    private ref struct DirectShadowTrCallback(ref SampledSpectrum T_ray, ref SampledSpectrum r_l,
                                              ref SampledSpectrum r_u) : IMajorantCallback
    {
        private ref SampledSpectrum T_ray = ref T_ray;
        private ref SampledSpectrum r_l = ref r_l;
        private ref SampledSpectrum r_u = ref r_u;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            SampledSpectrum sigma_n = ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
            Float pr = T_maj[0] * sigma_maj[0];
            if (pr == 0)
            {
                T_ray = new SampledSpectrum(0f);
                return false;
            }
            T_ray *= T_maj * sigma_n / pr;
            r_l *= T_maj * sigma_maj / pr;
            r_u *= T_maj * sigma_n / pr;

            SampledSpectrum Tr = T_ray / (r_l + r_u).Average();
            if (Tr.MaxComponentValue() < 0.05f)
            {
                Float q = 0.75f;
                if (rng.Uniform<Float>() < q)
                    T_ray = new SampledSpectrum(0f);
                else
                    T_ray /= 1 - q;
            }
            return T_ray.IsNonZero();
        }
    }

    public override void IntersectShadowTr(ShadowRayQueue shadowRayQueue, PixelSampleState pixelSampleState)
    {
        ParallelFor(0, shadowRayQueue.Size(), (long start, long end) =>
        {
            NanoVDBFastAccessor nvdbAcc = default;
            for (long index = start; index < end; ++index)
            {
                ref readonly ShadowRayWorkItem sr = ref shadowRayQueue[(int)index];
                SampledWavelengths lambda = sr.lambda;
                SampledSpectrum Ld = sr.Ld;
                Ray ray = sr.ray;
                Float tMax = sr.tMax;
                Point3f pLight = ray.At(tMax);
                RNG rng = WavefrontPathIntegrator.ShadowRng(sr, pixelSampleState.pPixel[sr.pixelIndex],
                                                           pixelSampleState.sampleIndex);

                SampledSpectrum T_ray = new(1f), r_u = new(1f), r_l = new(1f);

                while (ray.d != new Vector3f(0, 0, 0))
                {
                    ShapeIntersection si = default;
                    bool hit = primitive != null && primitive.TryIntersect(ray, tMax, out si);
                    if (hit && si.intr.material != null)
                    {
                        T_ray = new SampledSpectrum(0f);
                        break;
                    }

                    if (ray.medium != null)
                    {
                        Float tEnd = !hit ? tMax : (Distance(ray.o, si.intr.p()) / Length(ray.d));
                        if (ray.medium is NanoVDBMedium nvdb && nvdb.IsAchromatic)
                        {
                            nvdb.RatioTrackAchromaticLd(ray, tEnd, ref rng, ref nvdbAcc, ref T_ray, ref r_l, ref r_u);
                        }
                        else
                        {
                            Float u = rng.Uniform<Float>();
                            DirectShadowTrCallback cb = new(ref T_ray, ref r_l, ref r_u);
                            SampledSpectrum T_maj = SampleT_maj(ray, tEnd, u, ref rng, lambda, ref cb, ref nvdbAcc);
                            if (T_maj[0] == 0)
                                T_ray = new SampledSpectrum(0f);
                            else
                            {
                                T_ray *= T_maj / T_maj[0];
                                r_l *= T_maj / T_maj[0];
                                r_u *= T_maj / T_maj[0];
                            }
                        }
                    }

                    if (!hit || !T_ray)
                        break;

                    ray = si.intr.SpawnRayTo(pLight);
                }

                if (T_ray)
                {
                    Ld *= T_ray / (sr.r_u * r_u + sr.r_l * r_l).Average();
                    pixelSampleState.L[sr.pixelIndex] += Ld;
                }
            }
        });
    }

    public override void IntersectOneRandom(SubsurfaceScatterQueue subsurfaceScatterQueue)
    {
        ParallelFor(0, subsurfaceScatterQueue.Size(), (long start, long end) =>
        {
            for (long index = start; index < end; ++index)
            {
                ref SubsurfaceScatterWorkItem w = ref subsurfaceScatterQueue[(int)index];
                ulong seed = Hash(w.p0, w.p1);
                WeightedReservoirSampler<SubsurfaceInteraction> wrs = new(seed);
                Interaction @base = new(w.p0, 0f, (Medium?)null);
                while (primitive != null)
                {
                    Ray r = @base.SpawnRayTo(w.p1);
                    if (r.d == new Vector3f(0, 0, 0))
                        break;
                    if (!primitive.TryIntersect(r, 1, out ShapeIntersection s))
                        break;
                    @base = s.intr;
                    if (s.intr.material == w.material)
                        wrs.Add(new SubsurfaceInteraction(s.intr), 1f);
                }

                if (wrs.HasSample())
                {
                    w.reservoirPDF = wrs.SampleProbability();
                    w.ssi = wrs.GetSample();
                }
                else
                    w.reservoirPDF = 0;
            }
        });
    }

    public override string ToString() => $"[ CPUAggregate aggregate: {primitive} ]";
}

public sealed partial class WavefrontPathIntegrator
{
    private const int TileSize = 8;
    private const int SamplesPerBatch = 4;
    private const int MaxBatchRays = TileSize * TileSize * SamplesPerBatch;

    // Lightweight single-threaded per-worker flat queue (zero atomic overhead, fits in L2).
    private sealed class TileQueue<T>(int initialCapacity) where T : struct
    {
        public T[] items = new T[initialCapacity];
        public int count;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void Clear() => count = 0;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void Push(in T item)
        {
            int idx = count;
            if ((uint)idx >= (uint)items.Length)
                Array.Resize(ref items, Math.Max(16, items.Length * 2));
            items[idx] = item;
            count = idx + 1;
        }
    }

    private struct TilePixelState
    {
        public Point2i pPixel;
        public int sampleIndex;
        public SampledSpectrum L;
        public SampledWavelengths lambda;
        public Float filterWeight;
        public SampledSpectrum cameraRayWeight;
    }

    // Stack-only value-type subsurface item (avoids heap TabulatedBSSRDF allocation per hit).
    private struct TileSubsurfaceWorkItem
    {
        public Point3f p0, p1;
        public int depth;
        public Material material;
        public TabulatedBSSRDFCore bssrdf;
        public SampledWavelengths lambda;
        public SampledSpectrum beta, r_u;
        public MediumInterface mediumInterface;
        public Float etaScale;
        public int pixelIndex;
    }

    private sealed class TileWavefrontState
    {
        public readonly TilePixelState[] pixels = new TilePixelState[MaxBatchRays];
        public readonly RaySamples[] samples;
        public readonly VisibleSurface[] visibleSurface;

        public readonly TileQueue<RayWorkItem>[] rayQueues =
            [new TileQueue<RayWorkItem>(MaxBatchRays), new TileQueue<RayWorkItem>(MaxBatchRays)];
        public readonly TileQueue<MediumSampleWorkItem> mediumSampleQueue;
        public readonly TileQueue<MediumScatterWorkItem> mediumScatterQueue;
        public readonly TileQueue<MaterialEvalWorkItem> basicEvalMaterialQueue;
        public readonly TileQueue<MaterialEvalWorkItem> universalEvalMaterialQueue;
        public readonly TileQueue<ShadowRayWorkItem> shadowRayQueue = new(MaxBatchRays);
        public readonly TileQueue<GetBSSRDFAndProbeRayWorkItem> bssrdfEvalQueue;
        public readonly TileQueue<TileSubsurfaceWorkItem> subsurfaceScatterQueue;

        public long cameraRays;
        public readonly long[] indirectRays;
        public readonly long[] shadowRays;
        public Point2i lastSamplePixel = new(int.MinValue, int.MinValue);
        public int lastSampleIdx = int.MinValue;

        public TileWavefrontState(int maxDepth, bool initVisSurf, bool haveMedia, bool haveSubsurface,
                                  bool haveBasic, bool haveUniversal)
        {
            samples = haveSubsurface ? new RaySamples[MaxBatchRays] : [];
            visibleSurface = initVisSurf ? new VisibleSurface[MaxBatchRays] : [];
            mediumSampleQueue = new TileQueue<MediumSampleWorkItem>(haveMedia ? MaxBatchRays : 0);
            mediumScatterQueue = new TileQueue<MediumScatterWorkItem>(haveMedia ? MaxBatchRays : 0);
            basicEvalMaterialQueue = new TileQueue<MaterialEvalWorkItem>(haveBasic ? MaxBatchRays : 0);
            universalEvalMaterialQueue = new TileQueue<MaterialEvalWorkItem>(haveUniversal ? MaxBatchRays : 0);
            bssrdfEvalQueue = new TileQueue<GetBSSRDFAndProbeRayWorkItem>(haveSubsurface ? MaxBatchRays : 0);
            subsurfaceScatterQueue = new TileQueue<TileSubsurfaceWorkItem>(haveSubsurface ? MaxBatchRays : 0);
            indirectRays = new long[maxDepth + 1];
            shadowRays = new long[maxDepth];
        }
    }

    private ref struct TileMediumCallback(int depth, int maxDepth, Float etaScale, int pixelIndex, in Ray ray,
                                          in SampledWavelengths lambda, TileQueue<MediumScatterWorkItem> scatterQ,
                                          ref SampledSpectrum beta, ref SampledSpectrum r_u, ref SampledSpectrum r_l,
                                          ref SampledSpectrum L, ref bool scattered, ref Float uMode) : IMajorantCallback
    {
        private readonly int depth = depth, maxDepth = maxDepth, pixelIndex = pixelIndex;
        private readonly Float etaScale = etaScale;
        private readonly Ray ray = ray;
        private readonly SampledWavelengths lambda = lambda;
        private readonly TileQueue<MediumScatterWorkItem> scatterQ = scatterQ;
        private ref SampledSpectrum beta = ref beta;
        private ref SampledSpectrum r_u = ref r_u;
        private ref SampledSpectrum r_l = ref r_l;
        private ref SampledSpectrum L = ref L;
        private ref bool scattered = ref scattered;
        private ref Float uMode = ref uMode;

        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            if (depth < maxDepth && mp.Le.IsNonZero())
            {
                Float pr = sigma_maj[0] * T_maj[0];
                if (pr > 0)
                {
                    SampledSpectrum r_e = r_u * sigma_maj * T_maj / pr;
                    if (r_e)
                        L += beta * mp.sigma_a * T_maj * mp.Le / (pr * r_e.Average());
                }
            }

            Float pAbsorb = mp.sigma_a[0] / sigma_maj[0];
            Float pScatter = mp.sigma_s[0] / sigma_maj[0];
            Float pNull = FMath.Max((Float)0, 1 - pAbsorb - pScatter);

            int mode = SampleDiscrete([pAbsorb, pScatter, pNull], uMode);
            if (mode == 0)
            {
                beta = new SampledSpectrum(0f);
                return false;
            }
            else if (mode == 1)
            {
                Float pr = T_maj[0] * mp.sigma_s[0];
                if (pr == 0)
                {
                    beta = new SampledSpectrum(0f);
                    return false;
                }
                beta *= T_maj * mp.sigma_s / pr;
                r_u *= T_maj * mp.sigma_s / pr;

                if (depth < maxDepth && beta.IsNonZero() && r_u.IsNonZero())
                {
                    scatterQ.Push(new MediumScatterWorkItem
                    {
                        p = p, depth = depth, lambda = lambda, beta = beta, r_u = r_u, phase = mp.phase!,
                        wo = -ray.d, time = ray.time, etaScale = etaScale, medium = ray.medium!,
                        pixelIndex = pixelIndex
                    });
                }
                scattered = true;
                return false;
            }
            else
            {
                SampledSpectrum sigma_n = ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
                Float pr = T_maj[0] * sigma_n[0];
                if (pr == 0)
                {
                    beta = new SampledSpectrum(0f);
                    return false;
                }
                beta *= T_maj * sigma_n / pr;
                r_u *= T_maj * sigma_n / pr;
                r_l *= T_maj * sigma_maj / pr;
                uMode = rng.Uniform<Float>();
                return beta.IsNonZero() && r_u.IsNonZero();
            }
        }
    }

    private ref struct TileShadowTrCallback(ref SampledSpectrum T_ray, ref SampledSpectrum r_l,
                                            ref SampledSpectrum r_u) : IMajorantCallback
    {
        private ref SampledSpectrum T_ray = ref T_ray;
        private ref SampledSpectrum r_l = ref r_l;
        private ref SampledSpectrum r_u = ref r_u;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            SampledSpectrum sigma_n = ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
            Float pr = T_maj[0] * sigma_maj[0];
            if (pr == 0)
            {
                T_ray = new SampledSpectrum(0f);
                return false;
            }
            T_ray *= T_maj * sigma_n / pr;
            r_l *= T_maj * sigma_maj / pr;
            r_u *= T_maj * sigma_n / pr;

            SampledSpectrum Tr = T_ray / (r_l + r_u).Average();
            if (Tr.MaxComponentValue() < 0.05f)
            {
                Float q = 0.75f;
                if (rng.Uniform<Float>() < q)
                    T_ray = new SampledSpectrum(0f);
                else
                    T_ray /= 1 - q;
            }
            return T_ray.IsNonZero();
        }
    }

    private bool CanUseCPUTiled() =>
        !forceNonTiled &&
        !Options.interactive &&
        Options.displayServer.Length == 0 &&
        Options.mseReferenceImage.Length == 0 &&
        !Options.recordPixelStatistics &&
        !Options.writePartialImages &&
        aggregate is DirectCPUAggregate;

    private Float RenderCPUTiled(int firstSampleIndex, int lastSampleIndex)
    {
        Timer timer = new();

        Primitive? prim = ((DirectCPUAggregate)aggregate).primitive;
        Bounds2i pixelBounds = film.PixelBounds();
        Vector2i res = pixelBounds.Diagonal();
        int nTilesX = (res.x + TileSize - 1) / TileSize;
        int nTilesY = (res.y + TileSize - 1) / TileSize;
        int nTiles = nTilesX * nTilesY;
        if (nTiles <= 0 || firstSampleIndex >= lastSampleIndex)
            return (Float)timer.ElapsedSeconds();

        bool hasInfiniteLights = infiniteLights.Count > 0;
        bool disableTexFilter = Options.disableTextureFiltering;
        bool disableWlJitter = Options.disableWavelengthJitter;

        ProgressReporter progress = new(nTiles, "Rendering", Options.quiet);
        int nextTile = 0;
        object statsLock = new();

        int nWorkers = Math.Max(1, Math.Min(nTiles, RunningThreads()));
        ParallelFor(0, nWorkers, (long _) =>
        {
            TileWavefrontState st = new(maxDepth, initializeVisibleSurface, haveMedia, haveSubsurface,
                                        haveBasicEvalMaterial, haveUniversalEvalMaterial);
            Sampler pixelSampler = sampler.Clone();
            // Worker-local stack NanoVDB accessor (never static/ThreadStatic so dead grids aren't pinned).
            NanoVDBFastAccessor nvdbAcc = default;

            while (true)
            {
                int tileIdx = Interlocked.Increment(ref nextTile) - 1;
                if (tileIdx >= nTiles)
                    break;

                int tx = tileIdx % nTilesX;
                int ty = tileIdx / nTilesX;
                int x0 = pixelBounds.pMin.x + tx * TileSize;
                int y0 = pixelBounds.pMin.y + ty * TileSize;
                int x1 = Math.Min(x0 + TileSize, pixelBounds.pMax.x);
                int y1 = Math.Min(y0 + TileSize, pixelBounds.pMax.y);

                for (int s0 = firstSampleIndex; s0 < lastSampleIndex; s0 += SamplesPerBatch)
                {
                    int s1 = Math.Min(s0 + SamplesPerBatch, lastSampleIndex);
                    ProcessTileBatch(st, pixelSampler, prim, x0, y0, x1, y1, s0, s1,
                                     hasInfiniteLights, disableTexFilter, disableWlJitter, ref nvdbAcc);
                }

                progress.Update();
            }

            lock (statsLock)
            {
                stats.cameraRays += st.cameraRays;
                for (int i = 0; i < st.indirectRays.Length; ++i)
                    stats.indirectRays[i] += st.indirectRays[i];
                for (int i = 0; i < st.shadowRays.Length; ++i)
                    stats.shadowRays[i] += st.shadowRays[i];
            }
        });

        progress.Done();
        return (Float)timer.ElapsedSeconds();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private RaySamples GenerateSamplesFor(TileWavefrontState st, Sampler pixelSampler, Point2i pPixel, int sampleIndex,
                                          int depth)
    {
        int dimension = 6 + 7 * depth;
        if (haveSubsurface)
            dimension += 3 * depth;
        if (st.lastSamplePixel == pPixel && st.lastSampleIdx == sampleIndex)
            pixelSampler.SetDimension(dimension);
        else
        {
            pixelSampler.StartPixelSample(pPixel, sampleIndex, dimension);
            st.lastSamplePixel = pPixel;
            st.lastSampleIdx = sampleIndex;
        }

        RaySamples rs = default;
        rs.direct.uc = pixelSampler.Get1D();
        rs.direct.u = pixelSampler.Get2D();
        rs.indirect.uc = pixelSampler.Get1D();
        rs.indirect.u = pixelSampler.Get2D();
        rs.indirect.rr = pixelSampler.Get1D();
        rs.haveSubsurface = haveSubsurface;
        if (haveSubsurface)
        {
            rs.subsurface.uc = pixelSampler.Get1D();
            rs.subsurface.u = pixelSampler.Get2D();
        }
        return rs;
    }

    private void AccumulateEscapedRay(TileWavefrontState st, Point3f rayo, Vector3f rayd, int depth,
                                      in SampledWavelengths lambda, int pixelIndex, in SampledSpectrum beta,
                                      bool specularBounce, in SampledSpectrum r_u, in SampledSpectrum r_l,
                                      in LightSampleContext prevIntrCtx)
    {
        SampledSpectrum L = new(0f);
        Ray r = new(rayo, rayd);
        foreach (Light light in infiniteLights)
        {
            SampledSpectrum Le = light.Le(r, lambda);
            if (Le)
            {
                if (depth == 0 || specularBounce)
                    L += beta * Le / r_u.Average();
                else
                {
                    Float lightChoicePDF = lightSampler.PMF(prevIntrCtx, light);
                    SampledSpectrum rl = r_l * lightChoicePDF * light.PDF_Li(prevIntrCtx, rayd, true);
                    L += beta * Le / (r_u + rl).Average();
                }
            }
        }
        if (L)
            st.pixels[pixelIndex].L += L;
    }

    private void AccumulateAreaLight(TileWavefrontState st, Light areaLight, Point3f p, Normal3f n, Point2f uv,
                                     Vector3f wo, in SampledWavelengths lambda, int depth, in SampledSpectrum beta,
                                     in SampledSpectrum r_u, in SampledSpectrum r_l, in LightSampleContext prevIntrCtx,
                                     bool specularBounce, int pixelIndex)
    {
        SampledSpectrum Le = areaLight.L(p, n, uv, wo, lambda);
        if (!Le)
            return;
        SampledSpectrum L;
        if (depth == 0 || specularBounce)
            L = beta * Le / r_u.Average();
        else
        {
            Vector3f wi = -wo;
            Float lightChoicePDF = lightSampler.PMF(prevIntrCtx, areaLight);
            Float lightPDF = lightChoicePDF * areaLight.PDF_Li(prevIntrCtx, wi, true);
            SampledSpectrum rl = r_l * lightPDF;
            L = beta * Le / (r_u + rl).Average();
        }
        st.pixels[pixelIndex].L += L;
    }

    private void ProcessTileMediumInteraction(TileWavefrontState st, TileQueue<RayWorkItem> nextRays,
                                              bool hasInfiniteLights, ref NanoVDBFastAccessor nvdbAcc)
    {
        int count = st.mediumSampleQueue.count;
        MediumSampleWorkItem[] items = st.mediumSampleQueue.items;
        for (int i = 0; i < count; ++i)
        {
            ref readonly MediumSampleWorkItem w = ref items[i];
            Ray ray = w.ray;
            Float tMax = w.tMax;
            SampledWavelengths lambda = w.lambda;
            SampledSpectrum beta = w.beta;
            SampledSpectrum r_u = w.r_u;
            SampledSpectrum r_l = w.r_l;
            ref readonly var pixel = ref st.pixels[w.pixelIndex];
            RNG rng = MediumRng(ray, tMax, pixel.pPixel, pixel.sampleIndex, w.depth);
            Float uDist = rng.Uniform<Float>();

            SampledSpectrum L = new(0f);
            bool scattered = false;
            if (ray.medium is NanoVDBMedium nvdb && nvdb.IsAchromatic)
            {
                Float ruAvg = r_u.Average();
                Float invRuAvg = (ruAvg > 0 && IsFinite(ruAvg)) ? (1 / ruAvg) : 0;
                MediumTrackingResult tr = nvdb.DeltaTrackAchromatic(
                    ray, tMax, uDist, ref rng, ref nvdbAcc, lambda,
                    w.depth < maxDepth, beta, invRuAvg, ref L,
                    out _, out Point3f pScat, out Float rlScale, out HGPhaseFunction scatterPhase);
                if (tr == MediumTrackingResult.Absorbed)
                {
                    beta = new SampledSpectrum(0f);
                }
                else if (tr == MediumTrackingResult.Scattered)
                {
                    if (w.depth < maxDepth && beta.IsNonZero() && r_u.IsNonZero())
                    {
                        st.mediumScatterQueue.Push(new MediumScatterWorkItem
                        {
                            p = pScat, depth = w.depth, lambda = lambda, beta = beta, r_u = r_u,
                            phase = scatterPhase, wo = -ray.d, time = ray.time, etaScale = w.etaScale,
                            medium = ray.medium, pixelIndex = w.pixelIndex
                        });
                    }
                    scattered = true;
                }
                else
                {
                    r_l *= rlScale;
                }
            }
            else
            {
                Float uMode = rng.Uniform<Float>();
                TileMediumCallback cb = new(w.depth, maxDepth, w.etaScale, w.pixelIndex, in ray, in lambda,
                                            st.mediumScatterQueue, ref beta, ref r_u, ref r_l, ref L, ref scattered,
                                            ref uMode);
                SampledSpectrum T_maj = SampleT_maj(ray, tMax, uDist, ref rng, lambda, ref cb, ref nvdbAcc);
                if (!scattered && beta.IsNonZero())
                {
                    if (T_maj[0] == 0)
                        beta = new SampledSpectrum(0f);
                    else
                    {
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

            if (w.tMax == Infinity)
            {
                if (hasInfiniteLights)
                    AccumulateEscapedRay(st, ray.o, ray.d, w.depth, in lambda, w.pixelIndex, in beta,
                                         w.specularBounce, in r_u, in r_l, in w.prevIntrCtx);
                continue;
            }

            Material? material = w.material;
            while (material is MixMaterial mix)
            {
                if (mix.HasConstAmount)
                    material = mix.ChooseMaterialConst(new Point3f(w.pi), w.wo);
                else
                {
                    SurfaceInteraction intr = new(w.pi, w.uv, w.wo, w.dpdus, w.dpdvs, w.dndus, w.dndvs, ray.time,
                                                  false)
                    { faceIndex = w.faceIndex };
                    MaterialEvalContext mctx = new(in intr);
                    material = mix.ChooseMaterial(new BasicTextureEvaluator(), in mctx);
                }
            }

            if (material == null)
            {
                Interaction intr = new(w.pi, w.n, ray.time) { mediumInterface = w.mediumInterface };
                Ray newRay = intr.SpawnRay(ray.d);
                nextRays.Push(new RayWorkItem
                {
                    ray = newRay, depth = w.depth, lambda = lambda, pixelIndex = w.pixelIndex,
                    beta = beta, r_u = r_u, r_l = r_l, prevIntrCtx = w.prevIntrCtx, etaScale = w.etaScale,
                    specularBounce = w.specularBounce, anyNonSpecularBounces = w.anyNonSpecularBounces
                });
                continue;
            }

            if (w.areaLight != null)
                AccumulateAreaLight(st, w.areaLight, new Point3f(w.pi), w.n, w.uv, -ray.d, in lambda, w.depth,
                                    in beta, in r_u, in r_l, in w.prevIntrCtx, w.specularBounce, w.pixelIndex);

            if (w.depth >= maxDepth)
                continue;

            TileQueue<MaterialEvalWorkItem> mq = UsesBasicTextureEvaluator(material)
                ? st.basicEvalMaterialQueue : st.universalEvalMaterialQueue;
            mq.Push(new MaterialEvalWorkItem
            {
                material = material, pi = w.pi, n = w.n, dpdu = w.dpdu, dpdv = w.dpdv, time = ray.time,
                depth = w.depth, ns = w.ns, dpdus = w.dpdus, dpdvs = w.dpdvs, dndus = w.dndus, dndvs = w.dndvs,
                uv = w.uv, faceIndex = w.faceIndex, lambda = lambda, pixelIndex = w.pixelIndex,
                anyNonSpecularBounces = w.anyNonSpecularBounces, wo = -ray.d, beta = beta, r_u = r_u,
                etaScale = w.etaScale, mediumInterface = w.mediumInterface
            });
        }
        st.mediumSampleQueue.Clear();
    }

    private void ProcessTileMediumScattering(TileWavefrontState st, Sampler pixelSampler,
                                             TileQueue<RayWorkItem> nextRays)
    {
        int count = st.mediumScatterQueue.count;
        if (count == 0)
            return;
        MediumScatterWorkItem[] items = st.mediumScatterQueue.items;
        for (int i = 0; i < count; ++i)
        {
            ref readonly MediumScatterWorkItem w = ref items[i];
            ref readonly TilePixelState ps = ref st.pixels[w.pixelIndex];
            RaySamples raySamples = GenerateSamplesFor(st, pixelSampler, ps.pPixel, ps.sampleIndex, w.depth);
            Vector3f wo = w.wo;

            LightSampleContext ctx = new(new Point3fi(w.p), new Normal3f(0, 0, 0), new Normal3f(0, 0, 0));
            if (lightSampler.TrySample(in ctx, raySamples.direct.uc, out SampledLight sampledLight))
            {
                Light light = sampledLight.light;
                if (light.TrySampleLi(in ctx, raySamples.direct.u, in w.lambda, true, out LightLiSample ls) &&
                    ls.L.IsNonZero() && ls.pdf > 0)
                {
                    Vector3f wi = ls.wi;
                    Float pVal = w.phase.p(wo, wi);
                    SampledSpectrum beta = w.beta * pVal;
                    Float lightPDF = ls.pdf * sampledLight.p;
                    Float phasePDF = IsDeltaLight(light.Type()) ? 0f
                                   : (w.phase is HGPhaseFunction ? pVal : w.phase.PDF(wo, wi));
                    SampledSpectrum r_u = w.r_u * phasePDF;
                    SampledSpectrum r_l = w.r_u * lightPDF;
                    SampledSpectrum Ld = beta * ls.L;
                    Ray shadowRay = new(w.p, ls.pLight.p() - w.p, w.time, w.medium);
                    st.shadowRayQueue.Push(new ShadowRayWorkItem
                    {
                        ray = shadowRay, tMax = 1 - ShadowEpsilon, lambda = w.lambda,
                        Ld = Ld, r_u = r_u, r_l = r_l, pixelIndex = w.pixelIndex, depth = w.depth
                    });
                }
            }

            PhaseFunctionSample? phaseSampleO = w.phase.Sample_p(wo, raySamples.indirect.u);
            if (phaseSampleO is not PhaseFunctionSample phaseSample || phaseSample.pdf == 0)
                continue;

            SampledSpectrum betaI = w.beta * phaseSample.p / phaseSample.pdf;
            SampledSpectrum r_uI = w.r_u;
            SampledSpectrum r_lI = w.r_u / phaseSample.pdf;

            if (w.depth >= 1)
            {
                SampledSpectrum rrBeta = betaI * w.etaScale / r_uI.Average();
                Float rrMax = rrBeta.MaxComponentValue();
                if (rrMax < 1)
                {
                    Float qRR = FMath.Max((Float)0, 1 - rrMax);
                    if (raySamples.indirect.rr < qRR)
                        continue;
                    betaI /= 1 - qRR;
                }
            }

            Ray rayI = new(w.p, phaseSample.wi, w.time, w.medium);
            nextRays.Push(new RayWorkItem
            {
                ray = rayI, depth = w.depth + 1, lambda = w.lambda, pixelIndex = w.pixelIndex,
                beta = betaI, r_u = r_uI, r_l = r_lI, prevIntrCtx = ctx, etaScale = w.etaScale,
                specularBounce = false, anyNonSpecularBounces = true
            });
        }
        st.mediumScatterQueue.Clear();
    }

    private void ProcessTileMaterials<TextureEvaluator>(TileWavefrontState st, TileQueue<MaterialEvalWorkItem> evalQ,
                                                        Sampler pixelSampler, TileQueue<RayWorkItem> nextRays,
                                                        bool disableTexFilter)
        where TextureEvaluator : struct, ITextureEvaluator
    {
        int count = evalQ.count;
        if (count == 0)
            return;

        TextureEvaluator texEval = new();
        MaterialEvalWorkItem[] items = evalQ.items;
        for (int i = 0; i < count; ++i)
        {
            ref readonly MaterialEvalWorkItem w = ref items[i];
            if (w.depth >= maxDepth)
                continue;

            Vector3f dpdx = default, dpdy = default;
            Float dudx = 0, dudy = 0, dvdx = 0, dvdy = 0;
            bool needDiffs = !disableTexFilter &&
                             (w.material.NeedsDifferentials || (w.depth == 0 && initializeVisibleSurface));
            if (needDiffs)
            {
                camera.Approximate_dp_dxy(new Point3f(w.pi), w.n, w.time, samplesPerPixel, out dpdx, out dpdy);
                Vector3f dpdu = w.dpdu, dpdv = w.dpdv;
                Float ata00 = Dot(dpdu, dpdu), ata01 = Dot(dpdu, dpdv);
                Float ata11 = Dot(dpdv, dpdv);
                Float invDet = 1 / DifferenceOfProducts(ata00, ata11, ata01, ata01);
                invDet = IsFinite(invDet) ? invDet : 0f;

                Float atb0x = Dot(dpdu, dpdx), atb1x = Dot(dpdv, dpdx);
                Float atb0y = Dot(dpdu, dpdy), atb1y = Dot(dpdv, dpdy);

                dudx = DifferenceOfProducts(ata11, atb0x, ata01, atb1x) * invDet;
                dvdx = DifferenceOfProducts(ata00, atb1x, ata01, atb0x) * invDet;
                dudy = DifferenceOfProducts(ata11, atb0y, ata01, atb1y) * invDet;
                dvdy = DifferenceOfProducts(ata00, atb1y, ata01, atb0y) * invDet;

                dudx = IsFinite(dudx) ? Clamp(dudx, (Float)(-1e8), (Float)1e8) : 0f;
                dvdx = IsFinite(dvdx) ? Clamp(dvdx, (Float)(-1e8), (Float)1e8) : 0f;
                dudy = IsFinite(dudy) ? Clamp(dudy, (Float)(-1e8), (Float)1e8) : 0f;
                dvdy = IsFinite(dvdy) ? Clamp(dvdy, (Float)(-1e8), (Float)1e8) : 0f;
            }

            Normal3f ns = w.ns;
            Vector3f dpdus = w.dpdus;
            FloatTexture? displacement = w.material.GetDisplacement();
            Image? normalMap = w.material.GetNormalMap();
            if (normalMap != null)
            {
                NormalBumpEvalContext bctx = w.GetNormalBumpEvalContext(dudx, dudy, dvdx, dvdy);
                NormalMap(normalMap, bctx, out dpdus, out Vector3f dpdvs);
                ns = FaceForward(new Normal3f(Normalize(Cross(dpdus, dpdvs))), w.n);
            }
            else if (displacement != null)
            {
                NormalBumpEvalContext bctx = w.GetNormalBumpEvalContext(dudx, dudy, dvdx, dvdy);
                BumpMap(texEval, displacement, bctx, out dpdus, out Vector3f dpdvs);
                ns = FaceForward(new Normal3f(Normalize(Cross(dpdus, dpdvs))), w.n);
            }

            SampledWavelengths lambda = w.lambda;
            MaterialEvalContext ctx;
            if (w.material.NeedsTextureEvalContext)
                ctx = w.GetMaterialEvalContext(dudx, dudy, dvdx, dvdy, ns, dpdus);
            else
            {
                ctx = default;
                ctx.tex.uv = w.uv;
                ctx.wo = w.wo;
                ctx.ns = ns;
                ctx.dpdus = dpdus;
            }

            if (!w.material.TryGetInlineBxDF(texEval, in ctx, ref lambda, out InlineBxDF inlineBxdf))
                continue;
            BSDF bsdf = new(ctx.ns, ctx.dpdus, in inlineBxdf);
            if (lambda.SecondaryTerminated())
                st.pixels[w.pixelIndex].lambda = lambda;

            if (regularize && w.anyNonSpecularBounces)
                bsdf.Regularize();

            if (w.depth == 0 && initializeVisibleSurface)
            {
                SurfaceInteraction isect = new()
                {
                    pi = w.pi, n = w.n, uv = w.uv, wo = w.wo, time = w.time, dpdx = dpdx, dpdy = dpdy
                };
                isect.shading.n = ns;
                SampledSpectrum albedo = bsdf.rho(isect.wo, PathIntegrator.ucRho, PathIntegrator.uRho);
                st.visibleSurface[w.pixelIndex] = new VisibleSurface(isect, albedo, lambda);
            }

            ref readonly TilePixelState ps = ref st.pixels[w.pixelIndex];
            RaySamples raySamples = GenerateSamplesFor(st, pixelSampler, ps.pPixel, ps.sampleIndex, w.depth);
            if (haveSubsurface)
                st.samples[w.pixelIndex] = raySamples;

            // Indirect BSDF sampling
            Vector3f wo = w.wo;
            if (bsdf.TrySample_f(wo, raySamples.indirect.uc, raySamples.indirect.u, out BSDFSample bsdfSample))
            {
                Vector3f wi = bsdfSample.wi;
                SampledSpectrum beta = w.beta * bsdfSample.f * AbsDot(wi, ns) / bsdfSample.pdf;
                SampledSpectrum r_u = w.r_u;
                SampledSpectrum r_l = bsdfSample.pdfIsProportional ? (r_u / bsdf.PDF(wo, wi)) : (r_u / bsdfSample.pdf);

                Float etaScale = w.etaScale;
                if (bsdfSample.IsTransmission())
                    etaScale *= Sqr(bsdfSample.eta);

                if (w.depth >= 1)
                {
                    SampledSpectrum rrBeta = beta * etaScale / r_u.Average();
                    Float rrMax = rrBeta.MaxComponentValue();
                    if (rrMax < 1)
                    {
                        Float qRR = FMath.Max((Float)0, 1 - rrMax);
                        if (raySamples.indirect.rr < qRR)
                            beta = new SampledSpectrum(0f);
                        else
                            beta /= 1 - qRR;
                    }
                }

                if (beta)
                {
                    if (bsdfSample.IsTransmission() && w.material.HasSubsurfaceScattering())
                    {
                        st.bssrdfEvalQueue.Push(new GetBSSRDFAndProbeRayWorkItem
                        {
                            material = w.material, lambda = lambda, beta = beta, r_u = r_u,
                            p = new Point3f(w.pi), wo = wo, n = w.n, ns = ns, dpdus = dpdus, uv = w.uv,
                            depth = w.depth, mediumInterface = w.mediumInterface, etaScale = etaScale,
                            pixelIndex = w.pixelIndex
                        });
                    }
                    else
                    {
                        Ray ray = SpawnRay(w.pi, w.n, w.time, wi);
                        if (haveMedia)
                            ray.medium = Dot(ray.d, w.n) > 0 ? w.mediumInterface.outside : w.mediumInterface.inside;
                        bool anyNonSpec = !bsdfSample.IsSpecular() || w.anyNonSpecularBounces;
                        LightSampleContext lctx = new(w.pi, w.n, ns);
                        nextRays.Push(new RayWorkItem
                        {
                            ray = ray, depth = w.depth + 1, lambda = lambda, pixelIndex = w.pixelIndex,
                            beta = beta, r_u = r_u, r_l = r_l, prevIntrCtx = lctx, etaScale = etaScale,
                            specularBounce = bsdfSample.IsSpecular(), anyNonSpecularBounces = anyNonSpec
                        });
                    }
                }
            }

            // Direct lighting NEE
            BxDFFlags flags = bsdf.Flags();
            if (IsNonSpecular(flags))
            {
                LightSampleContext lctx = new(w.pi, w.n, ns);
                if (IsReflective(flags) && !IsTransmissive(flags))
                    lctx.pi = new Point3fi(OffsetRayOrigin(lctx.pi, w.n, wo));
                else if (IsTransmissive(flags) && !IsReflective(flags))
                    lctx.pi = new Point3fi(OffsetRayOrigin(lctx.pi, w.n, -wo));

                if (!lightSampler.TrySample(in lctx, raySamples.direct.uc, out SampledLight sampledLight))
                    continue;
                Light light = sampledLight.light;

                if (!light.TrySampleLi(in lctx, raySamples.direct.u, in lambda, true, out LightLiSample ls) ||
                    !ls.L || ls.pdf == 0)
                    continue;

                Vector3f wi = ls.wi;
                bool isDelta = IsDeltaLight(light.Type());
                SampledSpectrum f;
                Float bsdfPDF;
                if (isDelta)
                {
                    f = bsdf.f(wo, wi);
                    bsdfPDF = 0f;
                }
                else
                    f = bsdf.f_and_pdf(wo, wi, out bsdfPDF);
                if (!f)
                    continue;

                SampledSpectrum beta = w.beta * f * AbsDot(wi, ns);
                Float lightPDF = ls.pdf * sampledLight.p;
                SampledSpectrum r_u = w.r_u * bsdfPDF;
                SampledSpectrum r_l = w.r_u * lightPDF;
                SampledSpectrum Ld = beta * ls.L;

                Ray shadowRay = SpawnRayTo(w.pi, w.n, w.time, ls.pLight.pi, ls.pLight.n);
                if (haveMedia)
                    shadowRay.medium = Dot(shadowRay.d, w.n) > 0 ? w.mediumInterface.outside : w.mediumInterface.inside;
                st.shadowRayQueue.Push(new ShadowRayWorkItem
                {
                    ray = shadowRay, tMax = 1 - ShadowEpsilon, lambda = lambda,
                    Ld = Ld, r_u = r_u, r_l = r_l, pixelIndex = w.pixelIndex, depth = w.depth
                });
            }
        }
        evalQ.Clear();
    }

    private void TraceTileShadowRays(TileWavefrontState st, Primitive? prim, int iter, ref NanoVDBFastAccessor nvdbAcc)
    {
        int count = st.shadowRayQueue.count;
        if (count == 0)
            return;
        if (iter < st.shadowRays.Length)
            st.shadowRays[iter] += count;

        ShadowRayWorkItem[] items = st.shadowRayQueue.items;
        if (!haveMedia)
        {
            for (int i = 0; i < count; ++i)
            {
                ref readonly ShadowRayWorkItem w = ref items[i];
                bool hit = prim != null && prim.IntersectP(w.ray, w.tMax);
                if (!hit)
                {
                    SampledSpectrum Ld = w.Ld / (w.r_u + w.r_l).Average();
                    st.pixels[w.pixelIndex].L += Ld;
                }
            }
        }
        else
        {
            for (int i = 0; i < count; ++i)
            {
                ref readonly ShadowRayWorkItem sr = ref items[i];
                SampledWavelengths lambda = sr.lambda;
                SampledSpectrum Ld = sr.Ld;
                Ray ray = sr.ray;
                Float tMax = sr.tMax;
                Point3f pLight = ray.At(tMax);
                ref readonly TilePixelState pixel = ref st.pixels[sr.pixelIndex];
                RNG rng = ShadowRng(sr, pixel.pPixel, pixel.sampleIndex);

                SampledSpectrum T_ray = new(1f), r_u = new(1f), r_l = new(1f);

                while (ray.d != new Vector3f(0, 0, 0))
                {
                    ShapeIntersection si = default;
                    bool hit = prim != null && prim.TryIntersect(ray, tMax, out si);
                    if (hit && si.intr.material != null)
                    {
                        T_ray = new SampledSpectrum(0f);
                        break;
                    }

                    if (ray.medium != null)
                    {
                        Float tEnd = !hit ? tMax : (Distance(ray.o, si.intr.p()) / Length(ray.d));
                        if (ray.medium is NanoVDBMedium nvdb && nvdb.IsAchromatic)
                        {
                            nvdb.RatioTrackAchromaticLd(ray, tEnd, ref rng, ref nvdbAcc, ref T_ray, ref r_l, ref r_u);
                        }
                        else
                        {
                            Float u = rng.Uniform<Float>();
                            TileShadowTrCallback cb = new(ref T_ray, ref r_l, ref r_u);
                            SampledSpectrum T_maj = SampleT_maj(ray, tEnd, u, ref rng, lambda, ref cb, ref nvdbAcc);
                            if (T_maj[0] == 0)
                                T_ray = new SampledSpectrum(0f);
                            else
                            {
                                T_ray *= T_maj / T_maj[0];
                                r_l *= T_maj / T_maj[0];
                                r_u *= T_maj / T_maj[0];
                            }
                        }
                    }

                    if (!hit || !T_ray)
                        break;

                    ray = si.intr.SpawnRayTo(pLight);
                }

                if (T_ray)
                {
                    Ld *= T_ray / (sr.r_u * r_u + sr.r_l * r_l).Average();
                    st.pixels[sr.pixelIndex].L += Ld;
                }
            }
        }
        st.shadowRayQueue.Clear();
    }

    private void ProcessTileSubsurface(TileWavefrontState st, Primitive? prim, int iter,
                                       TileQueue<RayWorkItem> nextRays, ref NanoVDBFastAccessor nvdbAcc)
    {
        if (!haveSubsurface || st.bssrdfEvalQueue.count == 0)
            return;

        int evalCount = st.bssrdfEvalQueue.count;
        GetBSSRDFAndProbeRayWorkItem[] evalItems = st.bssrdfEvalQueue.items;
        for (int i = 0; i < evalCount; ++i)
        {
            ref readonly GetBSSRDFAndProbeRayWorkItem w = ref evalItems[i];
            SubsurfaceMaterial material = (SubsurfaceMaterial)w.material;
            MaterialEvalContext ctx = w.GetMaterialEvalContext();
            SampledWavelengths lambda = w.lambda;
            if (!material.TryGetInlineBSSRDF(new BasicTextureEvaluator(), in ctx, ref lambda,
                                             out TabulatedBSSRDFCore bssrdf))
                continue;

            ref readonly RaySamples raySamples = ref st.samples[w.pixelIndex];
            BSSRDFProbeSegment? probeSegO = bssrdf.SampleSp(raySamples.subsurface.uc, raySamples.subsurface.u);
            if (probeSegO is BSSRDFProbeSegment probeSeg)
            {
                st.subsurfaceScatterQueue.Push(new TileSubsurfaceWorkItem
                {
                    p0 = probeSeg.p0, p1 = probeSeg.p1, depth = w.depth, material = material,
                    bssrdf = bssrdf, lambda = lambda, beta = w.beta, r_u = w.r_u,
                    mediumInterface = w.mediumInterface, etaScale = w.etaScale, pixelIndex = w.pixelIndex
                });
            }
        }
        st.bssrdfEvalQueue.Clear();

        int scatCount = st.subsurfaceScatterQueue.count;
        if (scatCount == 0)
            return;

        TileSubsurfaceWorkItem[] scatItems = st.subsurfaceScatterQueue.items;
        for (int i = 0; i < scatCount; ++i)
        {
            ref readonly TileSubsurfaceWorkItem w = ref scatItems[i];
            ulong seed = Hash(w.p0, w.p1);
            WeightedReservoirSampler<SubsurfaceInteraction> wrs = new(seed);
            Interaction @base = new(w.p0, 0f, (Medium?)null);
            while (prim != null)
            {
                Ray r = @base.SpawnRayTo(w.p1);
                if (r.d == new Vector3f(0, 0, 0))
                    break;
                if (!prim.TryIntersect(r, 1, out ShapeIntersection si))
                    break;
                @base = si.intr;
                if (si.intr.material == w.material)
                    wrs.Add(new SubsurfaceInteraction(si.intr), 1f);
            }
            if (!wrs.HasSample())
                continue;

            Float reservoirPDF = wrs.SampleProbability();
            if (reservoirPDF == 0)
                continue;

            SubsurfaceInteraction intr = wrs.GetSample();
            BSSRDFSample bssrdfSample = w.bssrdf.ProbeIntersectionToSample(in intr);
            if (!bssrdfSample.Sp || !bssrdfSample.pdf)
                continue;

            Float pr = reservoirPDF * bssrdfSample.pdf[0];
            SampledSpectrum betap = w.beta * bssrdfSample.Sp / pr;
            SampledSpectrum r_u = w.r_u * bssrdfSample.pdf / bssrdfSample.pdf[0];
            SampledWavelengths lambda = w.lambda;
            ref readonly RaySamples raySamples = ref st.samples[w.pixelIndex];
            Vector3f wo = bssrdfSample.wo;
            BSDF bsdf = bssrdfSample.Sw;
            Float time = 0;

            // Indirect
            if (bsdf.TrySample_f(wo, raySamples.indirect.uc, raySamples.indirect.u, out BSDFSample bsdfSample))
            {
                Vector3f wi = bsdfSample.wi;
                SampledSpectrum beta = betap * bsdfSample.f * AbsDot(wi, intr.ns) / bsdfSample.pdf;
                SampledSpectrum indir_r_u = r_u;
                SampledSpectrum r_l = bsdfSample.pdfIsProportional ? (r_u / bsdf.PDF(wo, wi)) : (r_u / bsdfSample.pdf);
                Float etaScale = w.etaScale;
                if (bsdfSample.IsTransmission())
                    etaScale *= Sqr(bsdfSample.eta);

                if (w.depth > 1)
                {
                    SampledSpectrum rrBeta = beta * etaScale / indir_r_u.Average();
                    Float rrMax = rrBeta.MaxComponentValue();
                    if (rrMax < 1)
                    {
                        Float q = FMath.Max((Float)0, 1 - rrMax);
                        if (raySamples.indirect.rr < q)
                            beta = new SampledSpectrum(0f);
                        else
                            beta /= 1 - q;
                    }
                }

                if (beta)
                {
                    Ray ray = SpawnRay(intr.pi, intr.n, time, wi);
                    if (haveMedia)
                        ray.medium = Dot(ray.d, intr.n) > 0 ? w.mediumInterface.outside : w.mediumInterface.inside;
                    LightSampleContext lctx = new(intr.pi, intr.n, intr.ns);
                    nextRays.Push(new RayWorkItem
                    {
                        ray = ray, depth = w.depth + 1, lambda = lambda, pixelIndex = w.pixelIndex,
                        beta = beta, r_u = indir_r_u, r_l = r_l, prevIntrCtx = lctx, etaScale = etaScale,
                        specularBounce = bsdfSample.IsSpecular(), anyNonSpecularBounces = true
                    });
                }
            }

            // Direct
            if (IsNonSpecular(bsdf.Flags()))
            {
                LightSampleContext lctx = new(intr.pi, intr.n, intr.ns);
                if (!lightSampler.TrySample(in lctx, raySamples.direct.uc, out SampledLight sampledLight))
                    continue;
                Light light = sampledLight.light;

                if (!light.TrySampleLi(in lctx, raySamples.direct.u, in lambda, true, out LightLiSample ls) ||
                    !ls.L || ls.pdf == 0)
                    continue;

                Vector3f wi = ls.wi;
                bool isDelta = IsDeltaLight(light.Type());
                SampledSpectrum f;
                Float bsdfPDF;
                if (isDelta)
                {
                    f = bsdf.f(wo, wi);
                    bsdfPDF = 0f;
                }
                else
                    f = bsdf.f_and_pdf(wo, wi, out bsdfPDF);
                if (!f)
                    continue;

                SampledSpectrum beta = betap * f * AbsDot(wi, intr.ns);
                Float lightPDF = ls.pdf * sampledLight.p;
                SampledSpectrum r_l = r_u * lightPDF;
                SampledSpectrum r_u_dir = r_u * bsdfPDF;
                SampledSpectrum Ld = beta * ls.L;

                Ray ray = SpawnRayTo(intr.pi, intr.n, time, ls.pLight.pi, ls.pLight.n);
                if (haveMedia)
                    ray.medium = Dot(ray.d, intr.n) > 0 ? w.mediumInterface.outside : w.mediumInterface.inside;
                st.shadowRayQueue.Push(new ShadowRayWorkItem
                {
                    ray = ray, tMax = 1 - ShadowEpsilon, lambda = lambda,
                    Ld = Ld, r_u = r_u_dir, r_l = r_l, pixelIndex = w.pixelIndex, depth = w.depth
                });
            }
        }
        st.subsurfaceScatterQueue.Clear();

        TraceTileShadowRays(st, prim, iter, ref nvdbAcc);
    }

    private void ProcessTileBatch(TileWavefrontState st, Sampler pixelSampler, Primitive? prim,
                                  int x0, int y0, int x1, int y1, int s0, int s1,
                                  bool hasInfiniteLights, bool disableTexFilter, bool disableWlJitter,
                                  ref NanoVDBFastAccessor nvdbAcc)
    {
        TileQueue<RayWorkItem> camRays = st.rayQueues[0];
        camRays.Clear();

        // 1. Generate camera rays for (x0..x1) x (y0..y1) x (s0..s1)
        int batchCount = 0;
        for (int y = y0; y < y1; ++y)
        {
            for (int x = x0; x < x1; ++x)
            {
                Point2i pPixel = new(x, y);
                for (int s = s0; s < s1; ++s)
                {
                    int idx = batchCount++;
                    pixelSampler.StartPixelSample(pPixel, s, 0);
                    st.lastSamplePixel = pPixel;
                    st.lastSampleIdx = s;

                    Float lu = pixelSampler.Get1D();
                    if (disableWlJitter)
                        lu = 0.5f;
                    SampledWavelengths lambda = film.SampleWavelengths(lu);

                    CameraSample cameraSample = GetCameraSample(pixelSampler, pPixel, filter);
                    bool hasCameraRay = camera.TryGenerateRay(in cameraSample, ref lambda, out CameraRay cr);

                    ref TilePixelState ps = ref st.pixels[idx];
                    ps.pPixel = pPixel;
                    ps.sampleIndex = s;
                    ps.L = new SampledSpectrum(0f);
                    ps.lambda = lambda;
                    ps.filterWeight = cameraSample.filterWeight;
                    if (initializeVisibleSurface)
                        st.visibleSurface[idx] = new VisibleSurface();

                    if (hasCameraRay)
                    {
                        ps.cameraRayWeight = cr.weight;
                        camRays.Push(new RayWorkItem
                        {
                            ray = cr.ray, depth = 0, lambda = lambda, pixelIndex = idx,
                            beta = new SampledSpectrum(1f), r_u = new SampledSpectrum(1f),
                            r_l = new SampledSpectrum(1f), prevIntrCtx = new LightSampleContext(),
                            etaScale = 1f, specularBounce = false, anyNonSpecularBounces = false
                        });
                    }
                    else
                        ps.cameraRayWeight = new SampledSpectrum(0f);
                }
            }
        }
        st.cameraRays += camRays.count;

        // 2. L2-resident tiled wavefront bounce loop
        int curBuf = 0;
        int maxIters = haveMedia ? maxDepth + 4096 : maxDepth;
        for (int iter = 0; iter <= maxIters; ++iter)
        {
            TileQueue<RayWorkItem> curRays = st.rayQueues[curBuf];
            if (curRays.count == 0)
                break;

            TileQueue<RayWorkItem> nextRays = st.rayQueues[curBuf ^ 1];
            nextRays.Clear();

            if (iter > 0 && iter < st.indirectRays.Length)
                st.indirectRays[iter] += curRays.count;

            // 2a. Closest-hit intersection + direct routing
            int nCur = curRays.count;
            RayWorkItem[] rayItems = curRays.items;
            for (int i = 0; i < nCur; ++i)
            {
                ref readonly RayWorkItem r = ref rayItems[i];
                ShapeIntersection si = default;
                bool hit = prim != null && prim.TryIntersect(r.ray, Infinity, out si);
                if (!hit)
                {
                    if (r.ray.medium != null)
                    {
                        st.mediumSampleQueue.Push(new MediumSampleWorkItem
                        {
                            ray = r.ray, depth = r.depth, tMax = Infinity, lambda = r.lambda, beta = r.beta,
                            r_u = r.r_u, r_l = r.r_l, pixelIndex = r.pixelIndex, prevIntrCtx = r.prevIntrCtx,
                            specularBounce = r.specularBounce, anyNonSpecularBounces = r.anyNonSpecularBounces,
                            etaScale = r.etaScale
                        });
                    }
                    else if (hasInfiniteLights)
                    {
                        AccumulateEscapedRay(st, r.ray.o, r.ray.d, r.depth, in r.lambda, r.pixelIndex,
                                             in r.beta, r.specularBounce, in r.r_u, in r.r_l, in r.prevIntrCtx);
                    }
                    continue;
                }

                ref readonly SurfaceInteraction intr = ref si.intr;
                MediumInterface mi = intr.mediumInterface ?? new MediumInterface(r.ray.medium);

                if (r.ray.medium != null)
                {
                    st.mediumSampleQueue.Push(new MediumSampleWorkItem
                    {
                        ray = r.ray, depth = r.depth, tMax = si.tHit, lambda = r.lambda, beta = r.beta,
                        r_u = r.r_u, r_l = r.r_l, pixelIndex = r.pixelIndex, prevIntrCtx = r.prevIntrCtx,
                        specularBounce = r.specularBounce, anyNonSpecularBounces = r.anyNonSpecularBounces,
                        etaScale = r.etaScale, areaLight = intr.areaLight, pi = intr.pi, n = intr.n,
                        dpdu = intr.dpdu, dpdv = intr.dpdv, wo = -r.ray.d, uv = intr.uv, material = intr.material,
                        ns = intr.shading.n, dpdus = intr.shading.dpdu, dpdvs = intr.shading.dpdv,
                        dndus = intr.shading.dndu, dndvs = intr.shading.dndv, faceIndex = intr.faceIndex,
                        mediumInterface = mi
                    });
                    continue;
                }

                Material? material = intr.material;
                while (material is MixMaterial mix)
                {
                    if (mix.HasConstAmount)
                        material = mix.ChooseMaterialConst(intr.p(), intr.wo);
                    else
                    {
                        MaterialEvalContext mctx = new(in intr);
                        material = mix.ChooseMaterial(new BasicTextureEvaluator(), in mctx);
                    }
                }

                if (material == null)
                {
                    Ray newRay = intr.SpawnRay(r.ray.d);
                    nextRays.Push(new RayWorkItem
                    {
                        ray = newRay, depth = r.depth, lambda = r.lambda, pixelIndex = r.pixelIndex,
                        beta = r.beta, r_u = r.r_u, r_l = r.r_l, prevIntrCtx = r.prevIntrCtx,
                        etaScale = r.etaScale, specularBounce = r.specularBounce,
                        anyNonSpecularBounces = r.anyNonSpecularBounces
                    });
                    continue;
                }

                if (intr.areaLight != null)
                    AccumulateAreaLight(st, intr.areaLight, intr.p(), intr.n, intr.uv, intr.wo, in r.lambda,
                                        r.depth, in r.beta, in r.r_u, in r.r_l, in r.prevIntrCtx,
                                        r.specularBounce, r.pixelIndex);

                if (r.depth >= maxDepth)
                    continue;

                TileQueue<MaterialEvalWorkItem> mq = UsesBasicTextureEvaluator(material)
                    ? st.basicEvalMaterialQueue : st.universalEvalMaterialQueue;
                mq.Push(new MaterialEvalWorkItem
                {
                    material = material, pi = intr.pi, n = intr.n, dpdu = intr.dpdu, dpdv = intr.dpdv,
                    time = intr.time, depth = r.depth, ns = intr.shading.n, dpdus = intr.shading.dpdu,
                    dpdvs = intr.shading.dpdv, dndus = intr.shading.dndu, dndvs = intr.shading.dndv,
                    uv = intr.uv, faceIndex = intr.faceIndex, lambda = r.lambda, pixelIndex = r.pixelIndex,
                    anyNonSpecularBounces = r.anyNonSpecularBounces, wo = intr.wo, beta = r.beta, r_u = r.r_u,
                    etaScale = r.etaScale, mediumInterface = mi
                });
            }

            // 2b. Medium sampling & scattering
            if (haveMedia && st.mediumSampleQueue.count > 0)
            {
                ProcessTileMediumInteraction(st, nextRays, hasInfiniteLights, ref nvdbAcc);
                ProcessTileMediumScattering(st, pixelSampler, nextRays);
            }

            // 2c. Material evaluation & BSDF sampling
            if (haveBasicEvalMaterial)
                ProcessTileMaterials<BasicTextureEvaluator>(st, st.basicEvalMaterialQueue, pixelSampler, nextRays,
                                                            disableTexFilter);
            if (haveUniversalEvalMaterial)
                ProcessTileMaterials<UniversalTextureEvaluator>(st, st.universalEvalMaterialQueue, pixelSampler,
                                                                nextRays, disableTexFilter);

            // 2d. Shadow rays
            TraceTileShadowRays(st, prim, iter, ref nvdbAcc);

            // 2e. Subsurface scattering
            ProcessTileSubsurface(st, prim, iter, nextRays, ref nvdbAcc);

            curBuf ^= 1;
        }

        // 3. Flush tile batch to film
        for (int i = 0; i < batchCount; ++i)
        {
            ref readonly TilePixelState ps = ref st.pixels[i];
            SampledSpectrum Lw = ps.L * ps.cameraRayWeight;
            if (initializeVisibleSurface)
                film.AddSample(ps.pPixel, Lw, ps.lambda, in st.visibleSurface[i], ps.filterWeight);
            else
                film.AddSample(ps.pPixel, Lw, ps.lambda, in VisibleSurface.Empty, ps.filterWeight);
        }
    }
}
