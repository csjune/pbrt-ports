// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/wavefront/media.cpp
//
// pbrt runs the medium scattering kernel for each concrete phase function
// type; here there's one kernel and PhaseFunction's virtual methods.

namespace Pbrt;

public sealed partial class WavefrontPathIntegrator
{
    private ref struct WavefrontMediumCallback(int depth, int maxDepth, Float etaScale, int pixelIndex, in Ray ray,
                                               in SampledWavelengths lambda, MediumScatterQueue mediumScatterQueue,
                                               ref SampledSpectrum beta, ref SampledSpectrum r_u,
                                               ref SampledSpectrum r_l, ref SampledSpectrum L, ref bool scattered,
                                               ref Float uMode) : IMajorantCallback
    {
        private readonly int depth = depth, maxDepth = maxDepth, pixelIndex = pixelIndex;
        private readonly Float etaScale = etaScale;
        private readonly Ray ray = ray;
        private readonly SampledWavelengths lambda = lambda;
        private readonly MediumScatterQueue mediumScatterQueue = mediumScatterQueue;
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
            Float pNull = FMath.Max(0, 1 - pAbsorb - pScatter);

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
                    mediumScatterQueue.Push(new MediumScatterWorkItem
                    {
                        p = p, depth = depth, lambda = lambda, beta = beta, r_u = r_u, phase = mp.phase!,
                        wo = -ray.d, time = ray.time, etaScale = etaScale, medium = ray.medium!,
                        pixelIndex = pixelIndex
                    });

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

    // WavefrontPathIntegrator Participating Media Methods
    // Use the film sample and scattering depth for both tracking streams.
    // Queue indices depend on scheduling and empty boundaries don't bounce.
    private static ulong MediumRngOffset(in Ray ray, Point2i pixel, int sampleIndex, int depth) =>
        HashVector3f(ray.d) ^ Hash(pixel, sampleIndex, depth, Options.seed);

    private static RNG MediumRng(in Ray ray, Float tMax, Point2i pixel, int sampleIndex, int depth) =>
        new(HashPoint3fFloat(ray.o, tMax), MediumRngOffset(ray, pixel, sampleIndex, depth));

    internal static RNG ShadowRng(in ShadowRayWorkItem sr, Point2i pixel, int sampleIndex) =>
        new(HashPoint3f(sr.ray.o), MediumRngOffset(sr.ray, pixel, sampleIndex, sr.depth));

    private void SampleMediumInteraction(int wavefrontDepth, int sampleIndex)
    {
        if (!haveMedia)
            return;

        RayQueue nextRayQueue = NextRayQueue(wavefrontDepth);
        MediumSampleQueue sampleQueue = mediumSampleQueue!;
        ParallelFor(0, sampleQueue.Size(), (long start, long end) =>
        {
            NanoVDBFastAccessor nvdbAcc = default;
            for (long idx = start; idx < end; ++idx)
            {
                ref readonly MediumSampleWorkItem w = ref sampleQueue[(int)idx];
                Ray ray = w.ray;
                Float tMax = w.tMax;

                SampledWavelengths lambda = w.lambda;
                SampledSpectrum beta = w.beta;
                SampledSpectrum r_u = w.r_u;
                SampledSpectrum r_l = w.r_l;
                RNG rng = MediumRng(ray, tMax, pixelSampleState.pPixel[w.pixelIndex],
                                    sampleIndex, w.depth);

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
                            mediumScatterQueue!.Push(new MediumScatterWorkItem
                            {
                                p = pScat, depth = w.depth, lambda = lambda, beta = beta, r_u = r_u,
                                phase = scatterPhase, wo = -ray.d, time = ray.time, etaScale = w.etaScale,
                                medium = ray.medium, pixelIndex = w.pixelIndex
                            });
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

                    WavefrontMediumCallback cb = new(w.depth, maxDepth, w.etaScale, w.pixelIndex, in ray, in lambda,
                                                     mediumScatterQueue!, ref beta, ref r_u, ref r_l, ref L, ref scattered,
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

                // Add any emission found to its pixel sample's L value.
                if (L)
                {
                    SampledSpectrum Lp = pixelSampleState.L[w.pixelIndex];
                    pixelSampleState.L[w.pixelIndex] = Lp + L;
                }

                // There's no more work to do if there was a scattering event in
                // the medium.
                if (scattered || !beta || !r_u)
                    continue;

                // Otherwise, enqueue bump and medium stuff...
                if (w.tMax == Infinity)
                {
                    // no intersection
                    escapedRayQueue?.Push(new EscapedRayWorkItem
                    {
                        rayo = ray.o, rayd = ray.d, depth = w.depth, lambda = lambda, pixelIndex = w.pixelIndex,
                        beta = beta, specularBounce = w.specularBounce, r_u = r_u, r_l = r_l,
                        prevIntrCtx = w.prevIntrCtx
                    });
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
                                                      false /* flip normal */)
                        {
                            faceIndex = w.faceIndex
                        };
                        MaterialEvalContext ctx = new(intr);
                        material = mix.ChooseMaterial(new BasicTextureEvaluator(), ctx);
                    }
                }

                if (material == null)
                {
                    Interaction intr = new(w.pi, w.n, ray.time) { mediumInterface = w.mediumInterface };
                    Ray newRay = intr.SpawnRay(ray.d);
                    nextRayQueue.PushIndirectRay(newRay, w.depth, w.prevIntrCtx, beta, r_u, r_l, lambda, w.etaScale,
                                                 w.specularBounce, w.anyNonSpecularBounces, w.pixelIndex);
                    continue;
                }

                if (w.areaLight != null)
                {
                    hitAreaLightQueue.Push(new HitAreaLightWorkItem
                    {
                        areaLight = w.areaLight, p = new Point3f(w.pi), n = w.n, uv = w.uv, wo = -ray.d,
                        lambda = lambda, depth = w.depth, beta = beta, r_u = r_u, r_l = r_l,
                        prevIntrCtx = w.prevIntrCtx, specularBounce = w.specularBounce, pixelIndex = w.pixelIndex
                    });
                }

                if (w.depth >= maxDepth)
                    continue;

                MaterialEvalQueue q = UsesBasicTextureEvaluator(material) ? basicEvalMaterialQueue
                                                                          : universalEvalMaterialQueue;

                q.Push(new MaterialEvalWorkItem
                {
                    material = material, pi = w.pi, n = w.n, dpdu = w.dpdu, dpdv = w.dpdv, time = ray.time,
                    depth = w.depth, ns = w.ns, dpdus = w.dpdus, dpdvs = w.dpdvs, dndus = w.dndus, dndvs = w.dndvs,
                    uv = w.uv, faceIndex = w.faceIndex, lambda = lambda, pixelIndex = w.pixelIndex,
                    anyNonSpecularBounces = w.anyNonSpecularBounces, wo = -ray.d, beta = beta, r_u = r_u,
                    etaScale = w.etaScale, mediumInterface = w.mediumInterface
                });
            }
        });

        SampleMediumScattering(wavefrontDepth);
    }

    private void SampleMediumScattering(int wavefrontDepth)
    {
        RayQueue nextRayQueue = NextRayQueue(wavefrontDepth);

        ForAllQueued(mediumScatterQueue!, (in MediumScatterWorkItem w) =>
        {
            RaySamples raySamples = pixelSampleState.samples[w.pixelIndex];
            Vector3f wo = w.wo;

            // Sample direct lighting at medium scattering event.  First,
            // choose a light source.
            LightSampleContext ctx = new(new Point3fi(w.p), new Normal3f(0, 0, 0), new Normal3f(0, 0, 0));
            if (lightSampler.TrySample(ctx, raySamples.direct.uc, out SampledLight sampledLight))
            {
                Light light = sampledLight.light;
                // And now sample a point on the light.
                if (light.TrySampleLi(ctx, raySamples.direct.u, w.lambda, true, out LightLiSample ls) &&
                    ls.L.IsNonZero() && ls.pdf > 0)
                {
                    Vector3f wi = ls.wi;
                    Float pVal = w.phase.p(wo, wi);
                    SampledSpectrum beta = w.beta * pVal;

                    // Compute PDFs for direct lighting MIS calculation.
                    Float lightPDF = ls.pdf * sampledLight.p;
                    Float phasePDF = IsDeltaLight(light.Type()) ? 0f
                                   : (w.phase is HGPhaseFunction ? pVal : w.phase.PDF(wo, wi));
                    SampledSpectrum r_u = w.r_u * phasePDF;
                    SampledSpectrum r_l = w.r_u * lightPDF;

                    SampledSpectrum Ld = beta * ls.L;
                    Ray ray = new(w.p, ls.pLight.p() - w.p, w.time, w.medium);

                    // Enqueue shadow ray
                    shadowRayQueue.Push(new ShadowRayWorkItem
                    {
                        ray = ray, tMax = 1 - ShadowEpsilon, lambda = w.lambda, Ld = Ld, r_u = r_u, r_l = r_l,
                        pixelIndex = w.pixelIndex, depth = w.depth
                    });
                }
            }

            // Sample indirect lighting.
            PhaseFunctionSample? phaseSampleO = w.phase.Sample_p(wo, raySamples.indirect.u);
            if (phaseSampleO is not PhaseFunctionSample phaseSample || phaseSample.pdf == 0)
                return;

            SampledSpectrum betaI = w.beta * phaseSample.p / phaseSample.pdf;
            SampledSpectrum r_uI = w.r_u;
            SampledSpectrum r_lI = w.r_u / phaseSample.pdf;

            // Russian roulette
            // TODO: should we even bother? Generally beta is one here,
            // due to the way scattering events are scattered and because we're
            // sampling exactly from the phase function's distribution...
            if (w.depth >= 1)
            {
                SampledSpectrum rrBeta = betaI * w.etaScale / r_uI.Average();
                Float rrMax = rrBeta.MaxComponentValue();
                if (rrMax < 1)
                {
                    Float q = FMath.Max((Float)0, 1 - rrMax);
                    if (raySamples.indirect.rr < q)
                        return;
                    betaI /= 1 - q;
                }
            }

            Ray rayI = new(w.p, phaseSample.wi, w.time, w.medium);
            bool specularBounce = false;
            bool anyNonSpecularBounces = true;

            // Spawn indirect ray.
            nextRayQueue.PushIndirectRay(rayI, w.depth + 1, ctx, betaI, r_uI, r_lI, w.lambda, w.etaScale,
                                         specularBounce, anyNonSpecularBounces, w.pixelIndex);
        });
    }
}
