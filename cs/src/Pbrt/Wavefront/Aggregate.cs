// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/wavefront/aggregate.h, aggregate.cpp and intersect.h
//
// The OptiX aggregate isn't ported; CPUAggregate uses the CPU renderer's
// aggregate. The maxRays arguments (which size pbrt's GPU kernel launches)
// are dropped.

namespace Pbrt;

// WavefrontAggregate Definition
public abstract class WavefrontAggregate
{
    // WavefrontAggregate Interface
    public abstract Bounds3f Bounds();

    public abstract void IntersectClosest(RayQueue rayQ, EscapedRayQueue? escapedRayQ, HitAreaLightQueue hitAreaLightQ,
                                          MaterialEvalQueue basicMtlQ, MaterialEvalQueue universalMtlQ,
                                          MediumSampleQueue? mediumSampleQ, RayQueue nextRayQ);

    public abstract void IntersectShadow(ShadowRayQueue shadowRayQueue, PixelSampleState pixelSampleState);

    public abstract void IntersectShadowTr(ShadowRayQueue shadowRayQueue, PixelSampleState pixelSampleState);

    public abstract void IntersectOneRandom(SubsurfaceScatterQueue subsurfaceScatterQueue);
}

public sealed class CPUAggregate : WavefrontAggregate
{
    private readonly Primitive? aggregate;

    public CPUAggregate(BasicScene scene, NamedTextures textures,
                        Dictionary<int, List<Light>> shapeIndexToAreaLights, Dictionary<string, Medium> media,
                        Dictionary<string, Material?> namedMaterials, List<Material?> materials)
    {
        aggregate = scene.CreateAggregate(textures, shapeIndexToAreaLights, media, namedMaterials, materials);
    }

    public override Bounds3f Bounds() => aggregate != null ? aggregate.Bounds() : new Bounds3f();

    // CPUAggregate Method Definitions
    public override void IntersectClosest(RayQueue rayQueue, EscapedRayQueue? escapedRayQueue,
                                          HitAreaLightQueue hitAreaLightQueue,
                                          MaterialEvalQueue basicEvalMaterialQueue,
                                          MaterialEvalQueue universalEvalMaterialQueue,
                                          MediumSampleQueue? mediumSampleQueue, RayQueue nextRayQueue)
    {
        // _CPUAggregate::IntersectClosest()_ method implementation
        ParallelFor(0, rayQueue.Size(), (long index) =>
        {
            ref readonly RayWorkItem r = ref rayQueue[(int)index];
            // Intersect _r_'s ray with the scene and enqueue resulting work
            if (aggregate == null)
            {
                EnqueueWorkAfterMiss(r, mediumSampleQueue, escapedRayQueue);
                return;
            }
            ShapeIntersection? si = aggregate.Intersect(r.ray);
            if (si is not ShapeIntersection s)
                EnqueueWorkAfterMiss(r, mediumSampleQueue, escapedRayQueue);
            else
                // FIXME? Second arg r.ray.medium doesn't match OptiX path
                EnqueueWorkAfterIntersection(r, r.ray.medium, s.tHit, s.intr, mediumSampleQueue, nextRayQueue,
                                             hitAreaLightQueue, basicEvalMaterialQueue, universalEvalMaterialQueue);
        });
    }

    public override void IntersectShadow(ShadowRayQueue shadowRayQueue, PixelSampleState pixelSampleState)
    {
        // Intersect shadow rays from _shadowRayQueue_ in parallel
        ParallelFor(0, shadowRayQueue.Size(), (long index) =>
        {
            ref readonly ShadowRayWorkItem w = ref shadowRayQueue[(int)index];
            bool hit = w.ray.d != default && aggregate != null && aggregate.IntersectP(w.ray, w.tMax);
            RecordShadowRayResult(w, pixelSampleState, hit);
        });
    }

    internal struct CpuTransmittanceTracer(Primitive? aggregate) : ITransmittanceTracer
    {
        private readonly Primitive? aggregate = aggregate;
        private ShapeIntersection si;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public TransmittanceTraceResult Trace(in Ray ray, Float tMax)
        {
            if (aggregate == null || !aggregate.TryIntersect(ray, tMax, out si))
                return default;
            return new TransmittanceTraceResult(true, si.intr.p(), si.intr.material);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public Ray SpawnTo(Point3f p) => si.intr.SpawnRayTo(p);
    }

    public override void IntersectShadowTr(ShadowRayQueue shadowRayQueue, PixelSampleState pixelSampleState)
    {
        ParallelFor(0, shadowRayQueue.Size(), (long index) =>
        {
            CpuTransmittanceTracer tracer = new(aggregate);
            TraceTransmittance(shadowRayQueue[(int)index], pixelSampleState, ref tracer);
        });
    }

    public override void IntersectOneRandom(SubsurfaceScatterQueue subsurfaceScatterQueue)
    {
        ParallelFor(0, subsurfaceScatterQueue.Size(), (long index) =>
        {
            ref SubsurfaceScatterWorkItem w = ref subsurfaceScatterQueue[(int)index];
            w.reservoirPDF = SampleSubsurfaceProbe(aggregate, w.p0, w.p1, w.time, w.material, out w.ssi);
        });
    }

    public override string ToString() => $"[ CPUAggregate aggregate: {aggregate} ]";
}

// (pbrt's TransmittanceTraceResult; material is null if the hit surface
// is a medium interface.)
public readonly record struct TransmittanceTraceResult(bool hit, Point3f pHit, Material? material);

public interface ITransmittanceTracer
{
    TransmittanceTraceResult Trace(in Ray ray, Float tMax);
    Ray SpawnTo(Point3f p);
}

public static partial class Util
{
    // Both queue layouts trace the same finite segment at the path's shutter time.
    internal static Float SampleSubsurfaceProbe(Primitive? primitive, Point3f p0, Point3f p1,
                                                Float time, Material material, out SubsurfaceInteraction ssi)
    {
        WeightedReservoirSampler<SubsurfaceInteraction> wrs = new(Hash(p0, p1));
        Interaction origin = new(p0, time, (Medium?)null);
        while (primitive != null)
        {
            Ray ray = origin.SpawnRayTo(p1);
            if (ray.d == default || !primitive.TryIntersect(ray, 1, out ShapeIntersection hit))
                break;
            origin = hit.intr;
            if (hit.intr.material == material)
                wrs.Add(new SubsurfaceInteraction(hit.intr), 1);
        }
        ssi = wrs.HasSample() ? wrs.GetSample() : default;
        return wrs.HasSample() ? wrs.SampleProbability() : 0;
    }

    // Compute a boundary's parameter on a shadow ray even if squaring
    // the segment length would underflow or overflow.
    internal static Float ShadowBoundaryParameter(in Ray ray, Point3f hit)
    {
        Vector3f delta = ray.o - hit;
        Float p2 = LengthSquared(delta), d2 = LengthSquared(ray.d);
        if (p2 >= FloatMin && d2 >= FloatMin && !IsInf(p2) && !IsInf(d2))
            return FMath.Sqrt(p2) / FMath.Sqrt(d2);
        Float ps = MaxComponentValue(Abs(delta)), ds = MaxComponentValue(Abs(ray.d));
        if (ps == 0 || ds == 0)
            return 0;
        return (ps / ds) * (Length(delta / ps) / Length(ray.d / ds));
    }

    // Wavefront Ray Intersection Enqueuing Functions
    public static void EnqueueWorkAfterMiss(in RayWorkItem r, MediumSampleQueue? mediumSampleQueue,
                                            EscapedRayQueue? escapedRayQueue)
    {
        if (r.ray.medium != null)
            mediumSampleQueue!.Push(r, Infinity);
        else
            escapedRayQueue?.Push(r);
    }

    public static void RecordShadowRayResult(in ShadowRayWorkItem w, PixelSampleState pixelSampleState,
                                             bool foundIntersection)
    {
        if (foundIntersection)
            return;
        SampledSpectrum Ld = w.Ld / (w.r_u + w.r_l).Average();

        SampledSpectrum Lpixel = pixelSampleState.L[w.pixelIndex];
        pixelSampleState.L[w.pixelIndex] = Lpixel + Ld;
    }

    public static void EnqueueWorkAfterIntersection(in RayWorkItem r, Medium? rayMedium, Float tMax,
                                                    in SurfaceInteraction intr, MediumSampleQueue? mediumSampleQueue,
                                                    RayQueue nextRayQueue, HitAreaLightQueue hitAreaLightQueue,
                                                    MaterialEvalQueue basicEvalMaterialQueue,
                                                    MaterialEvalQueue universalEvalMaterialQueue)
    {
        MediumInterface mediumInterface = intr.mediumInterface ?? new MediumInterface(rayMedium);

        if (rayMedium != null)
        {
            CHECK(mediumSampleQueue != null);
            mediumSampleQueue!.Push(new MediumSampleWorkItem
            {
                ray = r.ray, depth = r.depth, tMax = tMax, lambda = r.lambda, beta = r.beta, r_u = r.r_u,
                r_l = r.r_l, pixelIndex = r.pixelIndex, prevIntrCtx = r.prevIntrCtx,
                specularBounce = r.specularBounce, anyNonSpecularBounces = r.anyNonSpecularBounces,
                etaScale = r.etaScale, areaLight = intr.areaLight, pi = intr.pi, n = intr.n, dpdu = intr.dpdu,
                dpdv = intr.dpdv, wo = -r.ray.d, uv = intr.uv, material = intr.material, ns = intr.shading.n,
                dpdus = intr.shading.dpdu, dpdvs = intr.shading.dpdv, dndus = intr.shading.dndu,
                dndvs = intr.shading.dndv, faceIndex = intr.faceIndex, mediumInterface = mediumInterface
            });
            return;
        }

        // FIXME: this is all basically duplicate code w/medium.cpp
        Material? material = intr.material;

        MixMaterial? mix = material as MixMaterial;
        while (mix != null)
        {
            MaterialEvalContext ctx = new(intr);
            material = mix.ChooseMaterial(new BasicTextureEvaluator(), ctx);
            mix = material as MixMaterial;
        }

        if (material == null)
        {
            Ray newRay = intr.SpawnRay(r.ray.d);
            nextRayQueue.PushIndirectRay(newRay, r.depth, r.prevIntrCtx, r.beta, r.r_u, r.r_l, r.lambda, r.etaScale,
                                         r.specularBounce, r.anyNonSpecularBounces, r.pixelIndex);
            return;
        }

        if (intr.areaLight != null)
        {
            // TODO: intr.wo == -ray.d?
            hitAreaLightQueue.Push(new HitAreaLightWorkItem
            {
                areaLight = intr.areaLight, p = intr.p(), n = intr.n, uv = intr.uv, wo = intr.wo,
                lambda = r.lambda, depth = r.depth, beta = r.beta, r_u = r.r_u, r_l = r.r_l,
                prevIntrCtx = r.prevIntrCtx, specularBounce = r.specularBounce, pixelIndex = r.pixelIndex
            });
        }

        MaterialEvalQueue q = UsesBasicTextureEvaluator(material) ? basicEvalMaterialQueue
                                                                  : universalEvalMaterialQueue;

        q.Push(new MaterialEvalWorkItem
        {
            material = material, pi = intr.pi, n = intr.n, dpdu = intr.dpdu, dpdv = intr.dpdv, time = intr.time,
            depth = r.depth, ns = intr.shading.n, dpdus = intr.shading.dpdu, dpdvs = intr.shading.dpdv,
            dndus = intr.shading.dndu, dndvs = intr.shading.dndv, uv = intr.uv, faceIndex = intr.faceIndex,
            lambda = r.lambda, pixelIndex = r.pixelIndex, anyNonSpecularBounces = r.anyNonSpecularBounces,
            wo = intr.wo, beta = r.beta, r_u = r.r_u, etaScale = r.etaScale, mediumInterface = mediumInterface
        });
    }

    // Whether _material_'s textures can all be evaluated with the
    // BasicTextureEvaluator (pbrt repeats this expression where it's used)
    internal static bool UsesBasicTextureEvaluator(Material material)
    {
        FloatTexture? displacement = material.GetDisplacement();
        return material.CanEvaluateTextures(new BasicTextureEvaluator()) &&
               (displacement == null || new BasicTextureEvaluator().CanEvaluate([displacement], []));
    }

    private ref struct DelegateTransmittanceTracer(Func<Ray, Float, TransmittanceTraceResult> trace,
                                                   Func<Point3f, Ray> spawnTo) : ITransmittanceTracer
    {
        public TransmittanceTraceResult Trace(in Ray ray, Float tMax) => trace(ray, tMax);
        public Ray SpawnTo(Point3f p) => spawnTo(p);
    }

    private ref struct TraceTransmittanceCallback(ref SampledSpectrum T_ray, ref SampledSpectrum r_l,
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

            // ratio-tracking: only evaluate null scattering
            Float pr = T_maj[0] * sigma_maj[0];
            if (pr == 0)
            {
                T_ray = new SampledSpectrum(0f);
                return false;
            }
            T_ray *= T_maj * sigma_n / pr;
            r_l *= T_maj * sigma_maj / pr;
            r_u *= T_maj * sigma_n / pr;

            // Possibly terminate transmittance computation using Russian roulette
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

    public static void TraceTransmittance(in ShadowRayWorkItem sr, PixelSampleState pixelSampleState,
                                          Func<Ray, Float, TransmittanceTraceResult> trace,
                                          Func<Point3f, Ray> spawnTo)
    {
        DelegateTransmittanceTracer tracer = new(trace, spawnTo);
        TraceTransmittance(sr, pixelSampleState, ref tracer);
    }

    public static void TraceTransmittance<TTracer>(in ShadowRayWorkItem sr, PixelSampleState pixelSampleState,
                                                   ref TTracer tracer)
        where TTracer : ITransmittanceTracer, allows ref struct
    {
        NanoVDBFastAccessor nvdbAcc = default;
        pixelSampleState.L[sr.pixelIndex] += TraceTransmittance(
            sr, pixelSampleState.pPixel[sr.pixelIndex], pixelSampleState.sampleIndex, ref tracer, ref nvdbAcc);
    }

    internal static SampledSpectrum TraceTransmittance<TTracer>(in ShadowRayWorkItem sr, Point2i pixel,
                                                               int sampleIndex, ref TTracer tracer,
                                                               ref NanoVDBFastAccessor nvdbAcc)
        where TTracer : ITransmittanceTracer, allows ref struct
    {
        Ray ray = sr.ray;
        Float tMax = sr.tMax;
        Point3f pLight = ray.At(tMax);
        RNG rng = WavefrontPathIntegrator.ShadowRng(sr, pixel, sampleIndex);
        SampledSpectrum T_ray = new(1f);
        SampledSpectrum r_u = new(1f), r_l = new(1f);

        while (ray.d != new Vector3f(0, 0, 0))
        {
            TransmittanceTraceResult result = tracer.Trace(ray, tMax);

            if (result.hit && result.material != null)
            {
                // Hit opaque surface
                T_ray = new SampledSpectrum(0f);
                break;
            }

            if (ray.medium != null)
            {
                Float tEnd = result.hit ? ShadowBoundaryParameter(ray, result.pHit) : tMax;
                if (ray.medium is NanoVDBMedium nvdb && nvdb.IsAchromatic)
                {
                    nvdb.RatioTrackAchromaticLd(ray, tEnd, ref rng, ref nvdbAcc, ref T_ray, ref r_l, ref r_u);
                }
                else
                {
                    Float u = rng.Uniform<Float>();
                    TraceTransmittanceCallback cb = new(ref T_ray, ref r_l, ref r_u);
                    SampledSpectrum T_maj = SampleT_maj(ray, tEnd, u, ref rng, sr.lambda, ref cb, ref nvdbAcc);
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

            if (!result.hit || !T_ray)
                // done
                break;

            ray = tracer.SpawnTo(pLight);
        }

        if (!T_ray)
            return default;
        return sr.Ld * (T_ray / (sr.r_u * r_u + sr.r_l * r_l).Average());
    }
}
