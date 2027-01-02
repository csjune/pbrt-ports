// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/cpu/integrators.h and integrators.cpp
//
// pbrt's ScratchBuffer allocations are ordinary allocations here, so the
// integrators don't take one. Li()'s VisibleSurface pointer is a ref
// parameter plus a flag that says whether pbrt's pointer would be non-null.
// The SampleT_maj() callbacks are C# lambdas; they capture copies of ref
// parameters (lambda) where pbrt captures them by reference, which is the
// same since the callbacks don't modify them.

namespace Pbrt;

// Integrator Definition
public abstract partial class Integrator
{
    private static readonly StatCounter nIntersectionTests = new("Intersections/Regular ray intersection tests");
    private static readonly StatCounter nShadowTests = new("Intersections/Shadow ray intersection tests");

    // Integrator Public Members
    public Primitive? aggregate;
    public List<Light> lights;
    public List<Light> infiniteLights = [];
    internal readonly bool hasPortalLight;

    // Integrator Protected Methods
    protected Integrator(Primitive? aggregate, List<Light> lights)
    {
        this.aggregate = aggregate;
        this.lights = lights;
        // Integrator constructor implementation
        Bounds3f sceneBounds = aggregate != null ? aggregate.Bounds() : new Bounds3f();
        LOG_VERBOSE($"Scene bounds {sceneBounds}");
        foreach (Light light in lights)
        {
            light.Preprocess(sceneBounds);
            if (light.Type() == LightType.Infinite)
            {
                infiniteLights.Add(light);
                hasPortalLight |= light is PortalImageInfiniteLight;
            }
        }
    }

    // Integrator Public Methods
    public abstract override string ToString();

    public abstract void Render();

    public ShapeIntersection? Intersect(in Ray ray, Float tMax = Infinity)
    {
        nIntersectionTests.Inc();
        DCHECK(ray.d != new Vector3f(0, 0, 0));
        if (aggregate != null)
            return aggregate.Intersect(ray, tMax);
        else
            return null;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public bool TryIntersect(in Ray ray, Float tMax, out ShapeIntersection si)
    {
        nIntersectionTests.Inc();
        DCHECK(ray.d != new Vector3f(0, 0, 0));
        if (aggregate != null)
            return aggregate.TryIntersect(ray, tMax, out si);
        si = default;
        return false;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public bool TryIntersect(in Ray ray, out ShapeIntersection si) => TryIntersect(in ray, Infinity, out si);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public bool IntersectP(in Ray ray, Float tMax = Infinity)
    {
        nShadowTests.Inc();
        DCHECK(ray.d != new Vector3f(0, 0, 0));
        if (aggregate != null)
            return aggregate.IntersectP(ray, tMax);
        else
            return false;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public bool Unoccluded(in Interaction p0, in Interaction p1) => !IntersectP(p0.SpawnRayTo(p1), 1 - ShadowEpsilon);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public bool Unoccluded(in SurfaceInteraction p0, in Interaction p1) => !IntersectP(p0.SpawnRayTo(p1), 1 - ShadowEpsilon);

    private ref struct TrCallback(ref SampledSpectrum Tr, ref SampledSpectrum inv_w) : IMajorantCallback
    {
        private ref SampledSpectrum Tr = ref Tr;
        private ref SampledSpectrum inv_w = ref inv_w;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            SampledSpectrum sigma_n = ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);

            // ratio-tracking: only evaluate null scattering
            Float pr = T_maj[0] * sigma_maj[0];
            if (pr == 0)
            {
                Tr = new SampledSpectrum(0f);
                return false;
            }
            Tr *= T_maj * sigma_n / pr;
            inv_w *= T_maj * sigma_maj / pr;

            if (!Tr || !inv_w)
                return false;

            return true;
        }
    }

    // A fixed ray can be sampled many times. Draw the stream and offset from
    // the current path, including the active primary sample stream in MLT.
    internal static RNG SampleMediumRng(Sampler sampler)
    {
        ulong sequence = Hash(sampler.Get1D());
        ulong offset = Hash(sampler.Get1D());
        return new RNG(sequence, offset);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public SampledSpectrum Tr(in Interaction p0, in Interaction p1, in SampledWavelengths lambda, Sampler sampler)
    {
        RNG rng = default;
        bool rngInit = false;

        // (pbrt calls SurfaceInteraction::SpawnRayTo() for a surface
        // interaction, which is the same as Interaction's.)
        Ray ray = p0.SpawnRayTo(p1);
        SampledSpectrum Tr = new(1f), inv_w = new(1f);
        if (ray.d == default)
            return Tr;

        while (true)
        {
            bool hit = TryIntersect(ray, 1 - ShadowEpsilon, out ShapeIntersection si);
            // Handle opaque surface along ray's path
            if (hit && si.intr.material != null)
                return new SampledSpectrum(0.0f);

            // Update transmittance for current ray segment
            if (ray.medium != null)
            {
                // Reserve dimensions only once, when a segment needs tracking.
                if (!rngInit)
                {
                    rng = SampleMediumRng(sampler);
                    rngInit = true;
                }
                Point3f pExit = ray.At(hit ? si.tHit : (1 - ShadowEpsilon));
                ray.d = pExit - ray.o;

                TrCallback cb = new(ref Tr, ref inv_w);
                SampledSpectrum T_maj = SampleT_maj(ray, 1f, rng.Uniform<Float>(), ref rng, lambda, ref cb);
                if (T_maj[0] == 0)
                    Tr = new SampledSpectrum(0f);
                else
                {
                    Tr *= T_maj / T_maj[0];
                    inv_w *= T_maj / T_maj[0];
                }
                if (!Tr || !inv_w)
                    return new SampledSpectrum(0.0f);
            }

            // Generate next ray segment or return final transmittance
            if (!hit)
                break;
            ray = si.intr.SpawnRayTo(p1);
        }
        return Tr / inv_w.Average();
    }

    protected string BaseToString()
    {
        string s = $"[ Integrator aggregate: {aggregate} lights[{lights.Count}]: [ ";
        foreach (Light l in lights)
            s += $"{l}, ";
        s += $"] infiniteLights[{infiniteLights.Count}]: [ ";
        foreach (Light l in infiniteLights)
            s += $"{l}, ";
        return s + " ]";
    }
}

// ImageTileIntegrator Definition
public abstract class ImageTileIntegrator(Camera camera, Sampler sampler, Primitive? aggregate, List<Light> lights)
    : Integrator(aggregate, lights)
{
    // ImageTileIntegrator Protected Members
    protected readonly Camera camera = camera;
    protected readonly Sampler samplerPrototype = sampler;

    // (pbrt's thread_local variables in Render())
    [ThreadStatic] private static Point2i threadPixel;
    [ThreadStatic] private static int threadSampleIndex;

    // ImageTileIntegrator Public Methods
    public abstract void EvaluatePixelSample(Point2i pPixel, int sampleIndex, Sampler sampler);

    internal virtual void EvaluatePixelSample(Point2i pPixel, int sampleIndex, Sampler sampler,
                                              ref NanoVDBFastAccessor nvdbAcc) =>
        EvaluatePixelSample(pPixel, sampleIndex, sampler);

    // ImageTileIntegrator Method Definitions
    public override void Render()
    {
        // Handle debugStart, if set
        if (Options.debugStart.Length > 0)
        {
            List<int> c = SplitStringToInts(Options.debugStart, ',');
            if (c.Count == 0)
                ErrorExit($"Didn't find integer values after --debugstart: {Options.debugStart}");
            if (c.Count != 3)
                ErrorExit($"Didn't find three integer values after --debugstart: {Options.debugStart}");

            Point2i pPixel0 = new(c[0], c[1]);
            int sampleIndex0 = c[2];

            Sampler tileSampler = samplerPrototype.Clone();
            tileSampler.StartPixelSample(pPixel0, sampleIndex0);

            EvaluatePixelSample(pPixel0, sampleIndex0, tileSampler);

            return;
        }

        using CheckCallbackScope checkCallback = new(() =>
            $"Rendering failed at pixel ({threadPixel.x}, {threadPixel.y}) sample {threadSampleIndex}. Debug with " +
            $"\"--debugstart {threadPixel.x},{threadPixel.y},{threadSampleIndex}\"\n");

        // Declare common variables for rendering image in tiles
        using FastThreadLocal<Sampler> samplers = new(() => samplerPrototype.Clone());

        Bounds2i pixelBounds = camera.GetFilm().PixelBounds();
        int spp = samplerPrototype.SamplesPerPixel();
        ProgressReporter progress = new((long)spp * pixelBounds.Area(), "Rendering", Options.quiet);

        int waveStart = 0, waveEnd = 1, nextWaveSize = 1;

        if (Options.recordPixelStatistics)
            Stats.StatsEnablePixelStats(pixelBounds, RemoveExtension(camera.GetFilm().GetFilename()));
        // Handle MSE reference image, if provided
        Image? referenceImage = null;
        StreamWriter? mseOutFile = null;
        if (Options.mseReferenceImage.Length > 0)
        {
            ImageAndMetadata mse = Image.Read(Options.mseReferenceImage);
            referenceImage = mse.image;

            Bounds2i msePixelBounds = mse.metadata.pixelBounds ??
                                      new Bounds2i(new Point2i(0, 0), referenceImage.Resolution());
            if (!Inside(pixelBounds, msePixelBounds))
                ErrorExit($"Output image pixel bounds {pixelBounds} aren't inside the MSE image's pixel bounds " +
                          $"{msePixelBounds}.");

            // Transform the pixelBounds of the image we're rendering to the
            // coordinate system with msePixelBounds.pMin at the origin, which
            // in turn gives us the section of the MSE image to crop. (This is
            // complicated by the fact that Image doesn't support pixel
            // bounds...)
            Bounds2i cropBounds = new(new Point2i(pixelBounds.pMin - msePixelBounds.pMin),
                                      new Point2i(pixelBounds.pMax - msePixelBounds.pMin));
            referenceImage = referenceImage.Crop(cropBounds);
            CHECK(referenceImage.Resolution() == new Point2i(pixelBounds.Diagonal()));

            try
            {
                mseOutFile = new StreamWriter(Options.mseReferenceOutput);
            }
            catch (Exception e)
            {
                ErrorExit($"{Options.mseReferenceOutput}: {e.Message}");
            }
        }

        // Connect to display server if needed
        if (Options.displayServer.Length > 0)
        {
            Film film = camera.GetFilm();
            DisplayDynamic(film.GetFilename(), new Point2i(pixelBounds.Diagonal()), ["R", "G", "B"],
                           (Bounds2i b, float[][] displayValue) =>
                           {
                               int index = 0;
                               foreach (Point2i p in b)
                               {
                                   RGB rgb = film.GetPixelRGB(pixelBounds.pMin + p, 2f / (waveStart + waveEnd));
                                   for (int c = 0; c < 3; ++c)
                                       displayValue[c][index] = (float)rgb[c];
                                   ++index;
                               }
                           });
        }

        // Render image in waves
        while (waveStart < spp)
        {
            // Render current wave's image tiles in parallel
            int ws = waveStart, we = waveEnd;
            ParallelFor2D(pixelBounds, (Bounds2i tileBounds) => RenderTile(tileBounds, samplers, ws, we, progress));

            // Update start and end wave
            waveStart = waveEnd;
            waveEnd = Math.Min(spp, waveEnd + nextWaveSize);
            if (referenceImage == null)
                nextWaveSize = Math.Min(2 * nextWaveSize, 64);
            if (waveStart == spp)
                progress.Done();

            // Optionally write current image to disk
            if (waveStart == spp || Options.writePartialImages || referenceImage != null)
            {
                LOG_VERBOSE($"Writing image with spp = {waveStart}");
                ImageMetadata metadata = new()
                {
                    renderTimeSeconds = (float)progress.ElapsedSeconds(),
                    samplesPerPixel = waveStart
                };
                if (referenceImage != null)
                {
                    ImageMetadata filmMetadata = new();
                    Image filmImage = camera.GetFilm().GetImage(filmMetadata, 1f / waveStart);
                    ImageChannelValues mse = filmImage.MSE(filmImage.AllChannelsDesc(), referenceImage);
                    mseOutFile!.Write($"{waveStart}, {CFormatG(mse.Average(), 9)}\n");
                    metadata.MSE = (float)mse.Average();
                    mseOutFile.Flush();
                }
                if (waveStart == spp || Options.writePartialImages)
                {
                    camera.InitMetadata(metadata);
                    if (waveStart == spp)
                        camera.GetFilm().WriteImage(metadata, 1.0f / waveStart);
                    else
                        camera.GetFilm().WritePreview(metadata, 1.0f / waveStart);
                }
            }
        }

        mseOutFile?.Close();
        DisconnectFromDisplayServer();
        LOG_VERBOSE($"Rendering finished");
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void RenderTile(Bounds2i tileBounds, FastThreadLocal<Sampler> samplers, int ws, int we,
                            ProgressReporter progress)
    {
        // Render image tile given by _tileBounds_
        Sampler sampler = samplers.Value!;
        // Tile-persistent stack NanoVDB accessor (never static/ThreadStatic so dead grids aren't pinned)
        NanoVDBFastAccessor nvdbAcc = default;
        foreach (Point2i pPixel in tileBounds)
        {
            Stats.StatsReportPixelStart(pPixel);
            threadPixel = pPixel;
            // Render samples in pixel _pPixel_
            for (int sampleIndex = ws; sampleIndex < we; ++sampleIndex)
            {
                threadSampleIndex = sampleIndex;
                sampler.StartPixelSample(pPixel, sampleIndex);
                EvaluatePixelSample(pPixel, sampleIndex, sampler, ref nvdbAcc);
            }

            Stats.StatsReportPixelEnd(pPixel);
        }
        progress.Update((we - ws) * tileBounds.Area());
    }
}

// RayIntegrator Definition
public abstract class RayIntegrator(Camera camera, Sampler sampler, Primitive? aggregate, List<Light> lights)
    : ImageTileIntegrator(camera, sampler, aggregate, lights)
{
    private static readonly StatCounter nCameraRays = new("Integrator/Camera rays traced");
    private readonly Float rayDiffScale = FMath.Max((Float).125f, 1 / FMath.Sqrt((Float)sampler.SamplesPerPixel()));

    // RayIntegrator Public Methods
    // (_initializeVisibleSurface_ is true where pbrt passes a non-null
    // VisibleSurface pointer.)
    public abstract SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurface);

    internal virtual SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                        bool initializeVisibleSurface, ref VisibleSurface visibleSurface,
                                        ref NanoVDBFastAccessor nvdbAcc) =>
        Li(ray, ref lambda, sampler, initializeVisibleSurface, ref visibleSurface);

    // A rejected lens sample still counts towards the BDPT strategy films.
    // Ordinary ray integrators only evaluate radiance when a ray exists.
    internal virtual SampledSpectrum EvaluateCameraSample(
        Point2i pPixel, in CameraSample sample, bool hasRay, in CameraRayDifferential cr,
        ref SampledWavelengths lambda, Sampler sampler, bool initializeVisibleSurface,
        ref VisibleSurface visibleSurface, ref NanoVDBFastAccessor nvdbAcc) =>
        hasRay ? Li(cr.ray, ref lambda, sampler, initializeVisibleSurface, ref visibleSurface, ref nvdbAcc)
               : default;

    // RayIntegrator Method Definitions
    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public sealed override void EvaluatePixelSample(Point2i pPixel, int sampleIndex, Sampler sampler)
    {
        NanoVDBFastAccessor nvdbAcc = default;
        EvaluatePixelSample(pPixel, sampleIndex, sampler, ref nvdbAcc);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal sealed override void EvaluatePixelSample(Point2i pPixel, int sampleIndex, Sampler sampler,
                                                      ref NanoVDBFastAccessor nvdbAcc)
    {
        Film film = camera.GetFilm();
        // Sample wavelengths for the ray
        Float lu = sampler.Get1D();
        if (Options.disableWavelengthJitter)
            lu = 0.5f;
        SampledWavelengths lambda = film.SampleWavelengths(lu);

        // Initialize _CameraSample_ for current sample
        Filter filter = film.GetFilter();
        CameraSample cameraSample = GetCameraSample(sampler, pPixel, filter);

        // Generate camera ray for current sample
        bool hasCameraRay = camera.TryGenerateRayDifferential(in cameraSample, ref lambda, out CameraRayDifferential cr);

        // Trace _cameraRay_ if valid
        SampledSpectrum L = new(0f);
        bool initializeVisibleSurface = film.UsesVisibleSurface();
        Unsafe.SkipInit(out VisibleSurface visibleSurface);
        if (initializeVisibleSurface)
            visibleSurface = new VisibleSurface();
        if (hasCameraRay)
        {
            // Double check that the ray's direction is normalized.
            DCHECK_GT(Length(cr.ray.d), .999f);
            DCHECK_LT(Length(cr.ray.d), 1.001f);
            // Scale camera ray differentials based on image sampling rate
            if (!Options.disablePixelJitter)
                cr.ray.ScaleDifferentials(rayDiffScale);

            nCameraRays.Inc();
            // Evaluate radiance along camera ray
            L = cr.weight * EvaluateCameraSample(pPixel, in cameraSample, true, in cr, ref lambda,
                                                 sampler, initializeVisibleSurface, ref visibleSurface, ref nvdbAcc);

            // Issue warning if unexpected radiance value is returned
            if (L.HasNaNs())
            {
                LOG_ERROR($"Not-a-number radiance value returned for pixel ({pPixel.x}, {pPixel.y}), " +
                          $"sample {sampleIndex}. Setting to black.");
                L = new SampledSpectrum(0f);
            }
            else if (L.HasLargeOrInf() && IsInf(L.y(lambda)))
            {
                LOG_ERROR($"Infinite radiance value returned for pixel ({pPixel.x}, {pPixel.y}), " +
                          $"sample {sampleIndex}. Setting to black.");
                L = new SampledSpectrum(0f);
            }
        }
        else
            EvaluateCameraSample(pPixel, in cameraSample, false, in cr, ref lambda, sampler,
                                 false, ref visibleSurface, ref nvdbAcc);
        // Add camera ray's contribution to image
        if (initializeVisibleSurface)
            film.AddSample(pPixel, L, lambda, in visibleSurface, cameraSample.filterWeight);
        else
            film.AddSample(pPixel, L, lambda, in VisibleSurface.Empty, cameraSample.filterWeight);
    }
}

// RandomWalkIntegrator Definition
public sealed class RandomWalkIntegrator(int maxDepth, Camera camera, Sampler sampler, Primitive? aggregate,
                                         List<Light> lights) : RayIntegrator(camera, sampler, aggregate, lights)
{
    // RandomWalkIntegrator Public Methods
    public static RandomWalkIntegrator Create(ParameterDictionary parameters, Camera camera, Sampler sampler,
                                              Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        return new RandomWalkIntegrator(maxDepth, camera, sampler, aggregate, lights);
    }

    public override string ToString() => $"[ RandomWalkIntegrator maxDepth: {maxDepth} ]";

    public override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurface) =>
        LiRandomWalk(ray, ref lambda, sampler, 0);

    // RandomWalkIntegrator Private Methods
    private SampledSpectrum LiRandomWalk(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                         int depth)
    {
        // Intersect ray with scene and return if no intersection
        if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
        {
            // Return emitted light from infinite light sources
            SampledSpectrum Le0 = new(0f);
            foreach (Light light in infiniteLights)
                Le0 += light.Le(ray, lambda);
            return Le0;
        }
        ref SurfaceInteraction isect = ref s.intr;

        // Get emitted radiance at surface intersection
        Vector3f wo = -ray.d;
        SampledSpectrum Le = isect.Le(wo, lambda);

        // Terminate random walk if maximum depth has been reached
        if (depth == maxDepth)
            return Le;

        // Compute BSDF at random walk intersection point
        BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler, forceDifferentials: false);
        if (!bsdf)
            return Le;

        // Randomly sample direction leaving surface for random walk
        Point2f u = sampler.Get2D();
        Vector3f wp = SampleUniformSphere(u);

        // Evaluate BSDF at surface for sampled direction
        SampledSpectrum fcos = bsdf.f(wo, wp) * AbsDot(wp, isect.shading.n);
        if (!fcos)
            return Le;

        // Recursively trace ray to estimate incident radiance at surface
        ray = isect.SpawnRay(wp);
        return Le + fcos * LiRandomWalk(ray, ref lambda, sampler, depth + 1) / (1 / (4 * Pi));
    }
}

// SimplePathIntegrator Definition
public sealed class SimplePathIntegrator : RayIntegrator
{
    // SimplePathIntegrator Private Members
    private readonly int maxDepth;
    private readonly bool sampleLights, sampleBSDF;
    private readonly UniformLightSampler lightSampler;

    // SimplePathIntegrator Method Definitions
    public SimplePathIntegrator(int maxDepth, bool sampleLights, bool sampleBSDF, Camera camera, Sampler sampler,
                                Primitive? aggregate, List<Light> lights)
        : base(camera, sampler, aggregate, lights)
    {
        this.maxDepth = maxDepth;
        this.sampleLights = sampleLights;
        this.sampleBSDF = sampleBSDF;
        lightSampler = new UniformLightSampler(lights.ToArray());
    }

    public override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurface)
    {
        // Estimate radiance along ray using simple path tracing
        SampledSpectrum L = new(0f), beta = new(1f);
        bool specularBounce = true;
        int depth = 0;
        while (beta.IsNonZero())
        {
            // Find next _SimplePathIntegrator_ vertex and accumulate contribution
            // Intersect _ray_ with scene
            if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
            {
                if (!sampleLights || specularBounce)
                    foreach (Light light in infiniteLights)
                        L += beta * light.Le(ray, lambda);
                break;
            }

            // Account for emissive surface if light was not sampled
            ref SurfaceInteraction isect = ref s.intr;
            if (!sampleLights || specularBounce)
                L += beta * isect.Le(-ray.d, lambda);

            // End path if maximum depth reached
            if (depth++ == maxDepth)
                break;

            // Get BSDF and skip over medium boundaries
            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler, forceDifferentials: false);
            if (!bsdf)
            {
                specularBounce = true;
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            // Sample direct illumination if _sampleLights_ is true
            Vector3f wo = -ray.d;
            if (sampleLights)
            {
                if (lightSampler.TrySample(sampler.Get1D(), out SampledLight sl))
                {
                    // Sample point on _sampledLight_ to estimate direct illumination
                    Point2f uLight = sampler.Get2D();
                    LightSampleContext lctx = new(isect);
                    if (sl.light.TrySampleLi(in lctx, uLight, in lambda, false, out LightLiSample ls) &&
                        ls.L.IsNonZero() && ls.pdf > 0)
                    {
                        // Evaluate BSDF for light and possibly add scattered radiance
                        Vector3f wi = ls.wi;
                        SampledSpectrum f = bsdf.f(wo, wi) * AbsDot(wi, isect.shading.n);
                        if (f.IsNonZero() && Unoccluded(in isect, in ls.pLight))
                            L += beta * f * ls.L / (sl.p * ls.pdf);
                    }
                }
            }

            // Sample outgoing direction at intersection to continue path
            if (sampleBSDF)
            {
                // Sample BSDF for new path direction
                Float u = sampler.Get1D();
                if (!bsdf.TrySample_f(wo, u, sampler.Get2D(), out BSDFSample bs))
                    break;
                beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;
                specularBounce = bs.IsSpecular();
                ray = isect.SpawnRay(bs.wi);
            }
            else
            {
                // Uniformly sample sphere or hemisphere to get new path direction
                Float pdf;
                Vector3f wi;
                BxDFFlags flags = bsdf.Flags();
                if (IsReflective(flags) && IsTransmissive(flags))
                {
                    wi = SampleUniformSphere(sampler.Get2D());
                    pdf = UniformSpherePDF();
                }
                else
                {
                    wi = SampleUniformHemisphere(sampler.Get2D());
                    pdf = UniformHemispherePDF();
                    if (IsReflective(flags) && Dot(wo, isect.n) * Dot(wi, isect.n) < 0)
                        wi = -wi;
                    else if (IsTransmissive(flags) && Dot(wo, isect.n) * Dot(wi, isect.n) > 0)
                        wi = -wi;
                }
                beta *= bsdf.f(wo, wi) * AbsDot(wi, isect.shading.n) / pdf;
                specularBounce = false;
                ray = isect.SpawnRay(wi);
            }

            CHECK_GE(beta.y(lambda), 0f);
            DCHECK(!IsInf(beta.y(lambda)));
        }
        return L;
    }

    public override string ToString() =>
        $"[ SimplePathIntegrator maxDepth: {maxDepth} sampleLights: {(sampleLights ? "true" : "false")} " +
        $"sampleBSDF: {(sampleBSDF ? "true" : "false")} ]";

    public static SimplePathIntegrator Create(ParameterDictionary parameters, Camera camera, Sampler sampler,
                                              Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        bool sampleLights = parameters.GetOneBool("samplelights", true);
        bool sampleBSDF = parameters.GetOneBool("samplebsdf", true);
        return new SimplePathIntegrator(maxDepth, sampleLights, sampleBSDF, camera, sampler, aggregate, lights);
    }
}

// LightPathIntegrator Definition
public sealed class LightPathIntegrator : ImageTileIntegrator
{
    // LightPathIntegrator Private Members
    private readonly int maxDepth;
    private readonly PowerLightSampler lightSampler;

    // LightPathIntegrator Method Definitions
    public LightPathIntegrator(int maxDepth, Camera camera, Sampler sampler, Primitive? aggregate,
                               List<Light> lights)
        : base(camera, sampler, aggregate, lights)
    {
        this.maxDepth = maxDepth;
        lightSampler = new PowerLightSampler(lights.ToArray());
    }

    public override void EvaluatePixelSample(Point2i pPixel, int sampleIndex, Sampler sampler)
    {
        // Infinite lights have no area endpoint. Sample the unscattered sky
        // on the film, then restart the original emission dimensions.
        Film film = camera.GetFilm();
        if (infiniteLights.Count != 0)
        {
            Float uSky = sampler.Get1D();
            SampledWavelengths skyLambda = film.SampleWavelengths(Options.disableWavelengthJitter ? 0.5f : uSky);
            CameraSample sample = GetCameraSample(sampler, pPixel, film.GetFilter());
            SampledSpectrum sky = default;
            if (camera.TryGenerateRay(in sample, ref skyLambda, out CameraRay cr))
            {
                RayDifferential skyRay = new(cr.ray);
                while (true)
                {
                    if (!TryIntersect(skyRay, Infinity, out ShapeIntersection hit))
                    {
                        foreach (Light source in infiniteLights)
                            sky += cr.weight * source.Le(skyRay, skyLambda);
                        break;
                    }
                    if (hit.intr.material != null)
                        break;
                    hit.intr.SkipIntersection(ref skyRay, hit.tHit);
                }
            }
            film.AddSample(pPixel, sky, skyLambda, in VisibleSurface.Empty, sample.filterWeight);
            sampler.StartPixelSample(pPixel, sampleIndex);
        }

        // Sample wavelengths for the ray
        Float lu = sampler.Get1D();
        if (Options.disableWavelengthJitter)
            lu = 0.5f;
        SampledWavelengths lambda = film.SampleWavelengths(lu);

        // Sample light to start light path
        Float ul = sampler.Get1D();
        if (!lightSampler.TrySample(ul, out SampledLight sl))
            return;
        Light light = sl.light;
        Float p_l = sl.p;

        // Sample point on light source for light path
        Float time = camera.SampleTime(sampler.Get1D());
        Point2f ul0 = sampler.Get2D();
        Point2f ul1 = sampler.Get2D();
        LightLeSample? leso = light.SampleLe(ul0, ul1, ref lambda, time);
        if (leso is not LightLeSample les || les.pdfPos == 0 || les.pdfDir == 0 || !les.L)
            return;

        Float splatScale = Bdpt.CameraSplatScale(film, film.PixelBounds().Area());
        // SampleLe chose a point on the emitter. Use that area density
        // even if SampleLi would use a different distribution at the lens.
        if (les.intr is Interaction lintr && light.Type() == LightType.Area)
        {
            CameraWiSample? cso = camera.SampleWi(lintr, sampler.Get2D(), ref lambda);
            if (cso is CameraWiSample cs && cs.pdf != 0)
            {
                SampledSpectrum Le = light.L(lintr.p(), lintr.n, lintr.uv, cs.wi, lambda);
                if (Le.IsNonZero() && Unoccluded(cs.pRef, cs.pLens))
                {
                    SampledSpectrum L = Le * AbsDot(lintr.n, cs.wi) * cs.Wi / (p_l * les.pdfPos * cs.pdf);
                    film.AddSplat(cs.pRaster, L * splatScale, lambda);
                }
            }
        }

        // Follow light path and accumulate contributions to image
        int depth = 0;
        // Initialize light path ray and weighted path throughput _beta_
        RayDifferential ray = new(les.ray);
        SampledSpectrum beta = les.L * les.AbsCosTheta(ray.d) / (p_l * les.pdfPos * les.pdfDir);

        while (true)
        {
            // Intersect light path ray with scene
            if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
                break;
            ref SurfaceInteraction isect = ref s.intr;

            // Get BSDF and skip over medium boundaries
            if (isect.material == null)
            {
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }
            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler, forceDifferentials: false,
                                      out bool diffsComputed);
            if (!bsdf)
            {
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            // End path if maximum depth reached
            if (depth == 0 && light is PortalImageInfiniteLight portal && !portal.OnReceiverSide(isect.p()))
                break;

            if (depth++ == maxDepth)
                break;

            // Splat contribution into film if intersection point is visible to camera
            Point2f u = sampler.Get2D();
            CameraWiSample? cso = camera.SampleWi(isect, u, ref lambda);
            if (cso is CameraWiSample cs && cs.pdf != 0)
            {
                SampledSpectrum L = beta * bsdf.f(isect.wo, cs.wi, TransportMode.Importance) *
                                    AbsDot(cs.wi, isect.shading.n) *
                                    Bdpt.CorrectShadingNormal(in isect, isect.wo, cs.wi, TransportMode.Importance) *
                                    cs.Wi / cs.pdf;
                if (L.IsNonZero() && Unoccluded(cs.pRef, cs.pLens))
                    film.AddSplat(cs.pRaster, L * splatScale, lambda);
            }

            // Sample BSDF and update light path state
            Float uc = sampler.Get1D();
            if (!bsdf.TrySample_f(isect.wo, uc, sampler.Get2D(), out BSDFSample bs, TransportMode.Importance))
                break;
            beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf *
                    Bdpt.CorrectShadingNormal(in isect, isect.wo, bs.wi, TransportMode.Importance);
            if (ray.hasDifferentials && !diffsComputed &&
                (bs.flags == BxDFFlags.SpecularReflection || bs.flags == BxDFFlags.SpecularTransmission))
                isect.ComputeDifferentials(ray, camera, sampler.SamplesPerPixel());
            ray = isect.SpawnRay(ray, bsdf, bs.wi, bs.flags, bs.eta);
        }
    }

    public override string ToString() =>
        $"[ LightPathIntegrator maxDepth: {maxDepth} lightSampler: {lightSampler} ]";

    public static LightPathIntegrator Create(ParameterDictionary parameters, Camera camera, Sampler sampler,
                                             Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        return new LightPathIntegrator(maxDepth, camera, sampler, aggregate, lights);
    }
}

// PathIntegrator Definition
public sealed class PathIntegrator : RayIntegrator
{
    internal static readonly StatPercent zeroRadiancePaths = new("Integrator/Zero-radiance paths");
    internal static readonly StatPercent regularizedBSDFs = new("Integrator/Regularized BSDFs");
    internal static readonly StatIntDistribution pathLength = new("Integrator/Path length");

    // PathIntegrator Private Members
    private readonly int maxDepth;
    private readonly LightSampler lightSampler;
    private readonly bool regularize;

    // PathIntegrator Method Definitions
    public PathIntegrator(int maxDepth, Camera camera, Sampler sampler, Primitive? aggregate, List<Light> lights,
                          string lightSampleStrategy = "bvh", bool regularize = false)
        : base(camera, sampler, aggregate, lights)
    {
        this.maxDepth = maxDepth;
        lightSampler = LightSampler.Create(lightSampleStrategy, lights.ToArray());
        this.regularize = regularize;
    }

    // Sample arrays _ucRho_ and _uRho_ for the reflectance estimate (pbrt's
    // double literals converted to Float)
    internal static readonly Float[] ucRho =
    [
        (Float)0.75741637, (Float)0.37870818, (Float)0.7083487, (Float)0.18935409, (Float)0.9149363,
        (Float)0.35417435, (Float)0.5990858, (Float)0.09467703, (Float)0.8578725, (Float)0.45746812,
        (Float)0.686759, (Float)0.17708716, (Float)0.9674518, (Float)0.2995429, (Float)0.5083201,
        (Float)0.047338516
    ];

    internal static readonly Point2f[] uRho =
    [
        P(0.855985, 0.570367), P(0.381823, 0.851844), P(0.285328, 0.764262), P(0.733380, 0.114073),
        P(0.542663, 0.344465), P(0.127274, 0.414848), P(0.964700, 0.947162), P(0.594089, 0.643463),
        P(0.095109, 0.170369), P(0.825444, 0.263359), P(0.429467, 0.454469), P(0.244460, 0.816459),
        P(0.756135, 0.731258), P(0.516165, 0.152852), P(0.180888, 0.214174), P(0.898579, 0.503897)
    ];

    private static Point2f P(double x, double y) => new((Float)x, (Float)y);

    [SkipLocalsInit]
    public override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurf)
    {
        // Declare local variables for _PathIntegrator::Li()_
        SampledSpectrum L = new(0f), beta = new(1f);
        int depth = 0;

        Float p_b = 0, etaScale = 1;
        bool specularBounce = false, anyNonSpecularBounces = false;
        LightSampleContext prevIntrCtx = new();

        // Sample path from camera and accumulate radiance estimate
        while (true)
        {
            // Trace ray and find closest path vertex and its BSDF
            if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
            {
                // Incorporate emission from infinite lights for escaped ray
                foreach (Light light in infiniteLights)
                {
                    SampledSpectrum Le0 = light.Le(ray, lambda);
                    if (depth == 0 || specularBounce)
                        L += beta * Le0;
                    else
                    {
                        // Compute MIS weight for infinite light
                        Float p_l = lightSampler.PMF(prevIntrCtx, light) * light.PDF_Li(prevIntrCtx, ray.d, true);
                        Float w_b = PowerHeuristic(1, p_b, 1, p_l);

                        L += beta * w_b * Le0;
                    }
                }

                break;
            }
            // Fast-skip non-emissive medium boundary interfaces without copying SurfaceInteraction or calling GetBSDF
            if (s.intr.areaLight == null && s.intr.material == null)
            {
                specularBounce = true; // disable MIS if the indirect ray hits a light
                s.intr.SkipIntersection(ref ray, s.tHit);
                continue;
            }
            // Incorporate emission from surface hit by ray
            if (s.intr.areaLight != null)
            {
                SampledSpectrum Le = s.intr.Le(-ray.d, lambda);
                if (Le.IsNonZero())
                {
                    if (depth == 0 || specularBounce)
                        L += beta * Le;
                    else
                    {
                        // Compute MIS weight for area light
                        Light areaLight = s.intr.areaLight;
                        Float p_l = lightSampler.PMF(prevIntrCtx, areaLight) * areaLight.PDF_Li(prevIntrCtx, ray.d, true);
                        Float w_l = PowerHeuristic(1, p_b, 1, p_l);

                        L += beta * w_l * Le;
                    }
                }
            }

            ref SurfaceInteraction isect = ref s.intr;
            // Get BSDF and skip over medium boundaries
            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler,
                                      forceDifferentials: depth == 0 && initializeVisibleSurface,
                                      out bool diffsComputed);
            if (!bsdf)
            {
                specularBounce = true; // disable MIS if the indirect ray hits a light
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            // Initialize _visibleSurf_ at first intersection
            if (depth == 0 && initializeVisibleSurface)
            {
                // Estimate BSDF's albedo
                SampledSpectrum albedo = bsdf.rho(isect.wo, ucRho, uRho);

                visibleSurf = new VisibleSurface(isect, albedo, lambda);
            }

            // Possibly regularize the BSDF
            if (regularize && anyNonSpecularBounces)
            {
                regularizedBSDFs.Num();
                bsdf.Regularize();
            }

            regularizedBSDFs.Denom();

            // End path if maximum depth reached
            if (depth++ == maxDepth)
                break;

            // Sample direct illumination from the light sources
            if (IsNonSpecular(bsdf.Flags()))
            {
                zeroRadiancePaths.Denom();
                SampledSpectrum Ld = SampleLd(in isect, in bsdf, ref lambda, sampler);
                if (!Ld)
                    zeroRadiancePaths.Num();
                L += beta * Ld;
            }

            // Sample BSDF to get new path direction
            Vector3f wo = -ray.d;
            Float u = sampler.Get1D();
            if (!bsdf.TrySample_f(wo, u, sampler.Get2D(), out BSDFSample bs))
                break;
            // Update path state variables after surface scattering
            beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;
            p_b = bs.pdfIsProportional ? bsdf.PDF(wo, bs.wi) : bs.pdf;
            DCHECK(!IsInf(beta.y(lambda)));
            specularBounce = bs.IsSpecular();
            anyNonSpecularBounces |= !bs.IsSpecular();
            if (bs.IsTransmission())
                etaScale *= Sqr(bs.eta);
            prevIntrCtx = isect;

            if (ray.hasDifferentials && !diffsComputed &&
                (bs.flags == BxDFFlags.SpecularReflection || bs.flags == BxDFFlags.SpecularTransmission))
                isect.ComputeDifferentials(ray, camera, sampler.SamplesPerPixel());
            ray = isect.SpawnRay(ray, bsdf, bs.wi, bs.flags, bs.eta);

            // Possibly terminate the path with Russian roulette
            if (depth > 1)
            {
                SampledSpectrum rrBeta = beta * etaScale;
                Float rrMax = rrBeta.MaxComponentValue();
                if (rrMax < 1)
                {
                    Float q = FMath.Max(0, 1 - rrMax);
                    if (sampler.Get1D() < q)
                        break;
                    beta /= 1 - q;
                    DCHECK(!IsInf(beta.y(lambda)));
                }
            }
        }
        pathLength.Add(depth);
        return L;
    }

    [SkipLocalsInit]
    private SampledSpectrum SampleLd(in SurfaceInteraction intr, in BSDF bsdf, ref SampledWavelengths lambda,
                                     Sampler sampler)
    {
        // Initialize _LightSampleContext_ for light sampling
        LightSampleContext ctx = new(intr);
        // Try to nudge the light sampling position to correct side of the surface
        BxDFFlags flags = bsdf.Flags();
        if (IsReflective(flags) && !IsTransmissive(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(intr.wo));
        else if (IsTransmissive(flags) && !IsReflective(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(-intr.wo));

        // Choose a light source for the direct lighting calculation
        Float u = sampler.Get1D();
        bool hasLight = lightSampler.TrySample(in ctx, u, out SampledLight sl);
        Point2f uLight = sampler.Get2D();
        if (!hasLight)
            return new SampledSpectrum();

        // Sample a point on the light source for direct lighting
        Light light = sl.light;
        DCHECK(light != null && sl.p > 0);
        if (!light!.TrySampleLi(in ctx, uLight, in lambda, true, out LightLiSample ls) || !ls.L || ls.pdf == 0)
            return new SampledSpectrum();

        // Evaluate BSDF for light sample and check light visibility
        Vector3f wo = intr.wo, wi = ls.wi;
        Float absDot = AbsDot(wi, intr.shading.n);
        Float p_l = sl.p * ls.pdf;
        if (IsDeltaLight(light.Type()))
        {
            SampledSpectrum f = bsdf.f(wo, wi) * absDot;
            if (!f || !Unoccluded(intr, ls.pLight))
                return new SampledSpectrum();
            return ls.L * f / p_l;
        }
        else if (bsdf.HasCheapFusedPdf)
        {
            SampledSpectrum f = bsdf.f_and_pdf(wo, wi, out Float p_b) * absDot;
            if (!f || !Unoccluded(intr, ls.pLight))
                return new SampledSpectrum();
            Float w_l = PowerHeuristic(1, p_l, 1, p_b);
            return w_l * ls.L * f / p_l;
        }
        else
        {
            SampledSpectrum f = bsdf.f(wo, wi) * absDot;
            if (!f || !Unoccluded(intr, ls.pLight))
                return new SampledSpectrum();
            Float p_b = bsdf.PDF(wo, wi);
            Float w_l = PowerHeuristic(1, p_l, 1, p_b);
            return w_l * ls.L * f / p_l;
        }
    }

    public override string ToString() =>
        $"[ PathIntegrator maxDepth: {maxDepth} lightSampler: {lightSampler} " +
        $"regularize: {(regularize ? "true" : "false")} ]";

    public static PathIntegrator Create(ParameterDictionary parameters, Camera camera, Sampler sampler,
                                        Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        string lightStrategy = parameters.GetOneString("lightsampler", "bvh");
        bool regularize = parameters.GetOneBool("regularize", false);
        return new PathIntegrator(maxDepth, camera, sampler, aggregate, lights, lightStrategy, regularize);
    }
}

// SimpleVolPathIntegrator Definition
public sealed class SimpleVolPathIntegrator : RayIntegrator
{
    // SimpleVolPathIntegrator Private Members
    private readonly int maxDepth;

    // SimpleVolPathIntegrator Method Definitions
    public SimpleVolPathIntegrator(int maxDepth, Camera camera, Sampler sampler, Primitive? aggregate,
                                   List<Light> lights)
        : base(camera, sampler, aggregate, lights)
    {
        this.maxDepth = maxDepth;
        foreach (Light light in lights)
        {
            if (IsDeltaLight(light.Type()))
                ErrorExit("SimpleVolPathIntegrator only supports area and infinite light sources");
        }
    }

    public override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurface)
    {
        // Declare local variables for delta tracking integration
        SampledSpectrum L = new(0f);
        Float beta = 1f;
        int depth = 0;

        // Terminate secondary wavelengths before starting random walk
        lambda.TerminateSecondary();
        SampledWavelengths lam = lambda;

        while (true)
        {
            // Estimate radiance for ray path using delta tracking
            bool hit = TryIntersect(ray, Infinity, out ShapeIntersection s);
            bool scattered = false, terminated = false;
            if (ray.medium != null)
            {
                // Initialize _RNG_ for sampling the majorant transmittance
                RNG rng = SampleMediumRng(sampler);

                // Sample medium using delta tracking
                Float tMax = hit ? s.tHit : Infinity;
                Float u = sampler.Get1D();
                Float uMode = sampler.Get1D();
                SimpleVolCallback cb = new(maxDepth, ref L, ref beta, ref depth, ref ray, ref terminated,
                                           ref scattered, ref uMode);
                SampleT_maj(ray, tMax, u, ref rng, lam, ref cb);
            }
            // Handle terminated and unscattered rays after medium sampling
            if (terminated)
                return L;
            if (scattered)
                continue;
            // Add emission to surviving ray
            if (hit)
                L += beta * s.intr.Le(-ray.d, lambda);
            else
            {
                foreach (Light light in infiniteLights)
                    L += beta * light.Le(ray, lambda);
                return L;
            }

            // Handle surface intersection along ray path
            ref SurfaceInteraction isect = ref s.intr;
            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler, forceDifferentials: false);
            if (!bsdf)
                isect.SkipIntersection(ref ray, s.tHit);
            else
            {
                // Report error if BSDF returns a valid sample
                Float uc = sampler.Get1D();
                Point2f u = sampler.Get2D();
                if (bsdf.TrySample_f(-ray.d, uc, u, out _))
                    ErrorExit("SimpleVolPathIntegrator doesn't support surface scattering.");
                else
                    break;
            }
        }
        return L;
    }

    public override string ToString() => $"[ SimpleVolPathIntegrator maxDepth: {maxDepth} ] ";

    private ref struct SimpleVolCallback(int maxDepth, ref SampledSpectrum L, ref Float beta, ref int depth,
                                         ref RayDifferential ray, ref bool terminated, ref bool scattered,
                                         ref Float uMode) : IMajorantCallback
    {
        private readonly int maxDepth = maxDepth;
        private ref SampledSpectrum L = ref L;
        private ref Float beta = ref beta;
        private ref int depth = ref depth;
        private ref RayDifferential ray = ref ray;
        private ref bool terminated = ref terminated;
        private ref bool scattered = ref scattered;
        private ref Float uMode = ref uMode;

        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            Float pAbsorb = mp.sigma_a[0] / sigma_maj[0];
            Float pScatter = mp.sigma_s[0] / sigma_maj[0];
            Float pNull = FMath.Max(0, 1 - pAbsorb - pScatter);

            int mode = SampleDiscrete([pAbsorb, pScatter, pNull], uMode);
            if (mode == 0)
            {
                L += beta * mp.Le;
                terminated = true;
                return false;
            }
            else if (mode == 1)
            {
                if (depth++ >= maxDepth)
                {
                    terminated = true;
                    return false;
                }
                Float u0 = rng.Uniform<Float>();
                Point2f u = new(u0, rng.Uniform<Float>());
                PhaseFunctionSample? pso = mp.phase.Sample_p(-ray.d, u);
                if (pso is not PhaseFunctionSample ps)
                {
                    terminated = true;
                    return false;
                }
                beta *= ps.p / ps.pdf;
                // A phase event breaks the incoming ray differentials.
                ray = new RayDifferential(p, ps.wi, ray.time, ray.medium);
                scattered = true;
                return false;
            }
            else
            {
                uMode = rng.Uniform<Float>();
                return true;
            }
        }
    }

    public static SimpleVolPathIntegrator Create(ParameterDictionary parameters, Camera camera, Sampler sampler,
                                                 Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        return new SimpleVolPathIntegrator(maxDepth, camera, sampler, aggregate, lights);
    }
}

// VolPathIntegrator Definition
public sealed class VolPathIntegrator : RayIntegrator
{
    private static readonly StatCounter volumeInteractions = new("Integrator/Volume interactions");
    private static readonly StatCounter surfaceInteractions = new("Integrator/Surface interactions");

    // VolPathIntegrator Private Members
    private readonly int maxDepth;
    private readonly LightSampler lightSampler;
    private readonly bool regularize;
    private bool hasMedia = true;
    private bool hasInterface = true;
    private bool hasSubsurface = true;

    internal void SetSceneFlags(bool hasMedia, bool hasInterface, bool hasSubsurface)
    {
        this.hasMedia = hasMedia;
        this.hasInterface = hasInterface;
        this.hasSubsurface = hasSubsurface;
    }

    // VolPathIntegrator Public Methods
    public VolPathIntegrator(int maxDepth, Camera camera, Sampler sampler, Primitive? aggregate,
                             List<Light> lights, string lightSampleStrategy = "bvh", bool regularize = false)
        : base(camera, sampler, aggregate, lights)
    {
        this.maxDepth = maxDepth;
        lightSampler = LightSampler.Create(lightSampleStrategy, lights.ToArray());
        this.regularize = regularize;
    }

    private static readonly BSDF EmptyBSDF = default;

    // VolPathIntegrator Method Definitions
    [SkipLocalsInit]
    public override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurf)
    {
        NanoVDBFastAccessor nvdbAcc = default;
        return Li(ray, ref lambda, sampler, initializeVisibleSurface, ref visibleSurf, ref nvdbAcc);
    }

    [SkipLocalsInit]
    internal override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                         bool initializeVisibleSurface, ref VisibleSurface visibleSurf,
                                         ref NanoVDBFastAccessor nvdbAcc)
    {
        if (!hasMedia)
            return hasSubsurface
                ? LiNoMediaSubsurface(ray, ref lambda, sampler, initializeVisibleSurface, ref visibleSurf)
                : LiNoMediaNoSubsurface(ray, ref lambda, sampler, initializeVisibleSurface, ref visibleSurf);

        // Declare state variables for volumetric path sampling
        SampledSpectrum L = new(0f), beta = new(1f), r_u = new(1f), r_l = new(1f);
        bool specularBounce = false, anyNonSpecularBounces = false;
        int depth = 0;
        Float etaScale = 1;

        LightSampleContext prevIntrContext = new();

        while (true)
        {
            // Sample segment of volumetric scattering path
            bool hit = TryIntersect(ray, Infinity, out ShapeIntersection s);
            if (ray.medium != null)
            {
                Float tMax = hit ? s.tHit : Infinity;
                // Initialize _RNG_ for sampling the majorant transmittance
                RNG rng = SampleMediumRng(sampler);
                Float uDist = sampler.Get1D();

                // Sample the participating medium (achromatic NanoVDB fast path or generic SampleT_maj)
                if (ray.medium is NanoVDBMedium nvdb && nvdb.IsAchromatic)
                {
                    MediumTrackingResult tr = nvdb.DeltaTrackAchromatic(
                        ray, tMax, uDist, ref rng, ref nvdbAcc, lambda, wavefront: false,
                        depth < maxDepth, beta, r_u, ref r_l, ref L,
                        out _, out Point3f pScat, out long interactions);
                    volumeInteractions.Add(interactions);
                    HGPhaseFunction scatterPhase = nvdb.Phase;
                    if (tr == MediumTrackingResult.Absorbed || !beta || !r_u)
                        return L;
                    if (tr == MediumTrackingResult.Scattered)
                    {
                        if (depth++ >= maxDepth)
                            return L;
                        MediumInteraction intr = new(pScat, -ray.d, ray.time, ray.medium, scatterPhase);
                        L += SampleLd(in intr, ref lambda, sampler, beta, r_u, ref nvdbAcc);

                        Point2f uPh = sampler.Get2D();
                        PhaseFunctionSample? pso = scatterPhase.Sample_p(-ray.d, uPh);
                        if (pso is not PhaseFunctionSample ps || ps.pdf == 0)
                            return L;
                        beta *= ps.p / ps.pdf;
                        r_l = r_u / ps.pdf;
                        prevIntrContext = new LightSampleContext((Interaction)intr);
                        // A phase event breaks the incoming ray differentials.
                        ray = new RayDifferential(pScat, ps.wi, ray.time, ray.medium);
                        specularBounce = false;
                        anyNonSpecularBounces = true;
                        continue;
                    }
                }
                else
                {
                    bool scattered = false, terminated = false;
                    SampledWavelengths lam = lambda;
                    VolPathMediumCallback cb = new(this, sampler, ref L, ref beta, ref r_u, ref r_l, ref lam, ref depth,
                                                   ref ray, ref prevIntrContext, ref scattered, ref terminated,
                                                   ref specularBounce, ref anyNonSpecularBounces, ref nvdbAcc);
                    SampledSpectrum T_maj = SampleT_maj(ray, tMax, uDist, ref rng, lam, ref cb, ref nvdbAcc);
                    // Handle terminated, scattered, and unscattered medium rays
                    if (terminated || !beta || !r_u)
                        return L;
                    if (scattered)
                        continue;

                    if (T_maj[0] == 0)
                        return L;
                    beta *= T_maj / T_maj[0];
                    r_u *= T_maj / T_maj[0];
                    r_l *= T_maj / T_maj[0];
                }
            }
            // Handle surviving unscattered rays
            // Add emitted light at volume path vertex or from the environment
            if (!hit)
            {
                // Accumulate contributions from infinite light sources
                foreach (Light light in infiniteLights)
                {
                    SampledSpectrum Le0 = light.Le(ray, lambda);
                    if (Le0)
                    {
                        if (depth == 0 || specularBounce)
                            L += beta * Le0 / r_u.Average();
                        else
                        {
                            // Add infinite light contribution using both PDFs with MIS
                            Float p_l = lightSampler.PMF(prevIntrContext, light) *
                                        light.PDF_Li(prevIntrContext, ray.d, true);
                            L += beta * Le0 / (r_u + r_l * p_l).Average();
                        }
                    }
                }

                break;
            }
            // Fast-skip non-emissive medium boundary interfaces without copying SurfaceInteraction or calling GetBSDF
            if (s.intr.areaLight == null && s.intr.material == null)
            {
                s.intr.SkipIntersection(ref ray, s.tHit);
                continue;
            }
            ref SurfaceInteraction isect = ref s.intr;
            if (isect.areaLight != null)
            {
                SampledSpectrum Le = isect.Le(-ray.d, lambda);
                if (Le)
                {
                    // Add contribution of emission from intersected surface
                    if (depth == 0 || specularBounce)
                        L += beta * Le / r_u.Average();
                    else
                    {
                        // Add surface light contribution using both PDFs with MIS
                        Light areaLight = isect.areaLight;
                        Float p_l = lightSampler.PMF(prevIntrContext, areaLight) *
                                    areaLight.PDF_Li(prevIntrContext, ray.d, true);
                        L += beta * Le / (r_u + r_l * p_l).Average();
                    }
                }
            }

            // Get BSDF and skip over medium boundaries
            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler,
                                      forceDifferentials: depth == 0 && initializeVisibleSurface,
                                      out bool diffsComputed);
            if (!bsdf)
            {
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            // Initialize _visibleSurf_ at first intersection
            if (depth == 0 && initializeVisibleSurface)
            {
                // Estimate BSDF's albedo
                SampledSpectrum albedo = bsdf.rho(isect.wo, PathIntegrator.ucRho, PathIntegrator.uRho);

                visibleSurf = new VisibleSurface(isect, albedo, lambda);
            }

            // Terminate path if maximum depth reached
            if (depth++ >= maxDepth)
                return L;

            surfaceInteractions.Inc();
            // Possibly regularize the BSDF
            if (regularize && anyNonSpecularBounces)
            {
                PathIntegrator.regularizedBSDFs.Num();
                bsdf.Regularize();
            }

            // Sample illumination from lights to find attenuated path contribution
            if (IsNonSpecular(bsdf.Flags()))
            {
                L += SampleLd(in isect, in bsdf, ref lambda, sampler, beta, r_u, ref nvdbAcc);
                DCHECK(IsInf(L.y(lambda)) == false);
            }
            prevIntrContext = new LightSampleContext(isect);

            // Sample BSDF to get new volumetric path direction
            Vector3f wo = isect.wo;
            Float u = sampler.Get1D();
            if (!bsdf.TrySample_f(wo, u, sampler.Get2D(), out BSDFSample bs))
                break;
            // Update _beta_ and rescaled path probabilities for BSDF scattering
            beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;
            if (bs.pdfIsProportional)
                r_l = r_u / bsdf.PDF(wo, bs.wi);
            else
                r_l = r_u / bs.pdf;

            DCHECK(IsInf(beta.y(lambda)) == false);
            // Update volumetric integrator path state after surface scattering
            specularBounce = bs.IsSpecular();
            anyNonSpecularBounces |= !bs.IsSpecular();
            if (bs.IsTransmission())
                etaScale *= Sqr(bs.eta);
            if (ray.hasDifferentials && !diffsComputed &&
                (bs.flags == BxDFFlags.SpecularReflection || bs.flags == BxDFFlags.SpecularTransmission))
                isect.ComputeDifferentials(ray, camera, sampler.SamplesPerPixel());
            ray = isect.SpawnRay(ray, bsdf, bs.wi, bs.flags, bs.eta);

            // Account for attenuated subsurface scattering, if applicable
            if (bs.IsTransmission() && isect.material != null && isect.material.HasSubsurfaceScattering())
            {
                BSSRDFProbeSegment? probeSegO;
                bool useInlineBssrdf = isect.TryGetInlineBSSRDF(ray, ref lambda, camera, out TabulatedBSSRDFCore inlineBssrdf);
                BSSRDF? fallbackBssrdf = null;
                if (useInlineBssrdf)
                {
                    Float uc = sampler.Get1D();
                    Point2f up = sampler.Get2D();
                    probeSegO = inlineBssrdf.SampleSp(uc, up);
                }
                else
                {
                    fallbackBssrdf = isect.GetBSSRDF(ray, ref lambda, camera);
                    if (fallbackBssrdf == null)
                        goto AfterSubsurface;
                    Float uc = sampler.Get1D();
                    Point2f up = sampler.Get2D();
                    probeSegO = fallbackBssrdf.SampleSp(uc, up);
                }

                if (probeSegO is not BSSRDFProbeSegment probeSeg)
                    break;

                // Sample random intersection along BSSRDF probe segment
                ulong seed = MixBits(FloatToBits(sampler.Get1D()));
                WeightedReservoirSampler<SubsurfaceInteraction> interactionSampler = new(seed);
                // Intersect BSSRDF sampling ray against the scene geometry
                Interaction @base = new(probeSeg.p0, ray.time, (Medium?)null);
                while (true)
                {
                    Ray r = @base.SpawnRayTo(probeSeg.p1);
                    if (r.d == new Vector3f(0, 0, 0))
                        break;
                    if (!TryIntersect(r, 1, out ShapeIntersection ps))
                        break;
                    @base = ps.intr;
                    if (ps.intr.material == isect.material)
                        interactionSampler.Add(new SubsurfaceInteraction(ps.intr), 1f);
                }

                if (!interactionSampler.HasSample())
                    break;

                // Convert probe intersection to _BSSRDFSample_
                SubsurfaceInteraction ssi = interactionSampler.GetSample();
                BSSRDFSample bssrdfSample = useInlineBssrdf
                    ? inlineBssrdf.ProbeIntersectionToSample(in ssi)
                    : fallbackBssrdf!.ProbeIntersectionToSample(in ssi);
                if (!bssrdfSample.Sp || !bssrdfSample.pdf)
                    break;

                // Update path state for subsurface scattering
                Float pdf = interactionSampler.SampleProbability() * bssrdfSample.pdf[0];
                beta *= bssrdfSample.Sp / pdf;
                r_u *= bssrdfSample.pdf / bssrdfSample.pdf[0];
                SurfaceInteraction pi = SubsurfaceExit(ssi, bssrdfSample.wo, ray.time);
                prevIntrContext = new LightSampleContext(pi);
                // Possibly regularize subsurface BSDF
                BSDF Sw = bssrdfSample.Sw;
                anyNonSpecularBounces = true;
                if (regularize)
                {
                    PathIntegrator.regularizedBSDFs.Num();
                    Sw.Regularize();
                }
                else
                    PathIntegrator.regularizedBSDFs.Denom();

                // Account for attenuated direct illumination subsurface scattering
                L += SampleLd(in pi, in Sw, ref lambda, sampler, beta, r_u, ref nvdbAcc);

                // Sample ray for indirect subsurface scattering
                Float u2 = sampler.Get1D();
                if (!Sw.TrySample_f(pi.wo, u2, sampler.Get2D(), out BSDFSample bs2))
                    break;
                beta *= bs2.f * AbsDot(bs2.wi, pi.shading.n) / bs2.pdf;
                r_l = r_u / bs2.pdf;
                // Don't increment depth this time...
                DCHECK(!IsInf(beta.y(lambda)));
                specularBounce = bs2.IsSpecular();
                ray = pi.SpawnRay(bs2.wi);
            }
            AfterSubsurface:

            // Possibly terminate volumetric path with Russian roulette
            if (!beta)
                break;
            SampledSpectrum rrBeta = beta * etaScale / r_u.Average();
            Float uRR = sampler.Get1D();
            Float rrMax = rrBeta.MaxComponentValue();
            if (rrMax < 1 && depth > 1)
            {
                Float q = FMath.Max(0, 1 - rrMax);
                if (uRR < q)
                    break;
                beta /= 1 - q;
            }
        }
        return L;
    }

    // (pbrt's Interaction argument is a SurfaceInteraction when bsdf is
    // non-null and a MediumInteraction otherwise; the two overloads take
    // them and call the third with the light sample context and the BSDF or
    // the phase function.)
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private SampledSpectrum SampleLd(in SurfaceInteraction intr, in BSDF bsdf, ref SampledWavelengths lambda,
                                     Sampler sampler, SampledSpectrum beta, SampledSpectrum r_p,
                                     ref NanoVDBFastAccessor nvdbAcc)
    {
        // Estimate light-sampled direct illumination at _intr_
        // Initialize _LightSampleContext_ for volumetric light sampling
        LightSampleContext ctx = new(intr);
        // Try to nudge the light sampling position to correct side of the surface
        BxDFFlags flags = bsdf.Flags();
        if (IsReflective(flags) && !IsTransmissive(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(intr.wo));
        else if (IsTransmissive(flags) && !IsReflective(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(-intr.wo));

        return SampleLd(in ctx, intr, intr.shading.n, in bsdf, true, null, ref lambda, sampler, beta, r_p, ref nvdbAcc);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private SampledSpectrum SampleLd(in MediumInteraction intr, ref SampledWavelengths lambda, Sampler sampler,
                                     SampledSpectrum beta, SampledSpectrum r_p, ref NanoVDBFastAccessor nvdbAcc)
    {
        LightSampleContext ctx = new((Interaction)intr);
        return SampleLd(in ctx, intr, new Normal3f(), in EmptyBSDF, false, intr.phase, ref lambda, sampler, beta, r_p,
                        ref nvdbAcc);
    }

    [SkipLocalsInit]
    private SampledSpectrum SampleLd(in LightSampleContext ctx, in Interaction intr, Normal3f shadingN,
                                     in BSDF bsdf, bool hasBsdf, PhaseFunction? phase,
                                     ref SampledWavelengths lambda, Sampler sampler,
                                     SampledSpectrum beta, SampledSpectrum r_p, ref NanoVDBFastAccessor nvdbAcc)
    {
        // Sample a light source using _lightSampler_
        Float u = sampler.Get1D();
        bool hasLight = lightSampler.TrySample(in ctx, u, out SampledLight sl);
        Point2f uLight = sampler.Get2D();
        if (!hasLight)
            return new SampledSpectrum(0f);
        Light light = sl.light;
        DCHECK(light != null && sl.p != 0);

        // Sample a point on the light source
        if (!light!.TrySampleLi(in ctx, uLight, in lambda, true, out LightLiSample ls) || !ls.L || ls.pdf == 0)
            return new SampledSpectrum(0f);
        Float p_l = sl.p * ls.pdf;
        bool isDelta = IsDeltaLight(light.Type());

        // Evaluate BSDF or phase function for light sample direction
        Float scatterPDF;
        SampledSpectrum f_hat;
        Vector3f wo = intr.wo, wi = ls.wi;
        if (hasBsdf)
        {
            Float absDot = AbsDot(wi, shadingN);
            if (isDelta)
            {
                f_hat = bsdf.f(wo, wi) * absDot;
                scatterPDF = 0;
            }
            else if (bsdf.HasCheapFusedPdf)
                f_hat = bsdf.f_and_pdf(wo, wi, out scatterPDF) * absDot;
            else
            {
                f_hat = bsdf.f(wo, wi) * absDot;
                scatterPDF = -1;
            }
        }
        else
        {
            CHECK(intr.IsMediumInteraction());
            Float pVal;
            if (phase is HGPhaseFunction hg)
            {
                pVal = HenyeyGreenstein(Dot(wo, wi), hg.G);
                scatterPDF = isDelta ? 0 : pVal;
            }
            else
            {
                pVal = phase!.p(wo, wi);
                scatterPDF = isDelta ? 0 : phase.PDF(wo, wi);
            }
            f_hat = new SampledSpectrum(pVal);
        }
        if (!f_hat)
            return new SampledSpectrum(0f);

        // Declare path state variables for ray to light source
        Ray lightRay = intr.SpawnRayTo(ls.pLight);
        if (lightRay.medium == null && !hasInterface)
        {
            if (lightRay.d != new Vector3f(0, 0, 0) && IntersectP(in lightRay, 1 - ShadowEpsilon))
                return new SampledSpectrum(0f);
            SampledSpectrum rlFast = r_p * p_l;
            if (isDelta)
                return beta * f_hat * ls.L / rlFast.Average();
            if (scatterPDF < 0)
                scatterPDF = bsdf.PDF(wo, wi);
            return beta * f_hat * ls.L / (rlFast + r_p * scatterPDF).Average();
        }

        SampledSpectrum T_ray = new(1f), r_l = new(1f), r_u = new(1f);
        bool rngInit = false;
        RNG rng = default;

        while (lightRay.d != new Vector3f(0, 0, 0))
        {
            // Trace ray through media to estimate transmittance
            bool hit = TryIntersect(lightRay, 1 - ShadowEpsilon, out ShapeIntersection s);
            // Handle opaque surface along ray's path
            if (hit && s.intr.material != null)
                return new SampledSpectrum(0f);

            // Update transmittance for current ray segment
            if (lightRay.medium != null)
            {
                if (!rngInit)
                {
                    rng = SampleMediumRng(sampler);
                    rngInit = true;
                }
                Float tMax = hit ? s.tHit : (1 - ShadowEpsilon);
                if (lightRay.medium is NanoVDBMedium nvdb && nvdb.IsAchromatic)
                {
                    nvdb.RatioTrackAchromaticLd(lightRay, tMax, ref rng, ref nvdbAcc, ref T_ray, ref r_l, ref r_u);
                }
                else
                {
                    Float u1 = rng.Uniform<Float>();
                    SampleLdTrCallback cb = new(ref T_ray, ref r_l, ref r_u);
                    SampledSpectrum T_maj = SampleT_maj(lightRay, tMax, u1, ref rng, lambda, ref cb, ref nvdbAcc);
                    // Update transmittance estimate for final segment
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

            // Generate next ray segment or return final transmittance
            if (!T_ray)
                return new SampledSpectrum(0f);
            if (!hit)
                break;
            lightRay = s.intr.SpawnRayTo(ls.pLight);
        }
        // Return path contribution function estimate for direct lighting
        r_l *= r_p * p_l;
        if (isDelta)
            return beta * f_hat * T_ray * ls.L / r_l.Average();
        else
        {
            if (scatterPDF < 0)
                scatterPDF = bsdf.PDF(wo, wi);
            r_u *= r_p * scatterPDF;
            return beta * f_hat * T_ray * ls.L / (r_l + r_u).Average();
        }
    }

    // Media-free, subsurface-free fast path for VolPathIntegrator:
    // r_u is identically (1,1,1,1), r_l is scalar invPb, no medium tracking, and
    // shadow rays use fast IntersectP when !hasInterface.
    [SkipLocalsInit]
    private SampledSpectrum LiNoMediaNoSubsurface(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                                  bool initializeVisibleSurface, ref VisibleSurface visibleSurf)
    {
        SampledSpectrum L = new(0f), beta = new(1f);
        Float invPb = 1;
        bool specularBounce = false, anyNonSpecularBounces = false;
        int depth = 0;
        Float etaScale = 1;
        LightSampleContext prevIntrContext = new();

        while (true)
        {
            if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
            {
                foreach (Light light in infiniteLights)
                {
                    SampledSpectrum Le0 = light.Le(ray, lambda);
                    if (Le0)
                    {
                        if (depth == 0 || specularBounce)
                            L += beta * Le0;
                        else
                        {
                            Float p_l = lightSampler.PMF(prevIntrContext, light) *
                                        light.PDF_Li(prevIntrContext, ray.d, true);
                            L += beta * Le0 / (1 + invPb * p_l);
                        }
                    }
                }
                break;
            }
            if (hasInterface && s.intr.areaLight == null && s.intr.material == null)
            {
                s.intr.SkipIntersection(ref ray, s.tHit);
                continue;
            }
            ref SurfaceInteraction isect = ref s.intr;
            if (isect.areaLight != null)
            {
                SampledSpectrum Le = isect.Le(-ray.d, lambda);
                if (Le)
                {
                    if (depth == 0 || specularBounce)
                        L += beta * Le;
                    else
                    {
                        Light areaLight = isect.areaLight;
                        Float p_l = lightSampler.PMF(prevIntrContext, areaLight) *
                                    areaLight.PDF_Li(prevIntrContext, ray.d, true);
                        L += beta * Le / (1 + invPb * p_l);
                    }
                }
            }

            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler,
                                      forceDifferentials: depth == 0 && initializeVisibleSurface,
                                      out bool diffsComputed);
            if (!bsdf)
            {
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            if (depth == 0 && initializeVisibleSurface)
            {
                SampledSpectrum albedo = bsdf.rho(isect.wo, PathIntegrator.ucRho, PathIntegrator.uRho);
                visibleSurf = new VisibleSurface(isect, albedo, lambda);
            }

            if (depth++ >= maxDepth)
                return L;

            surfaceInteractions.Inc();
            if (regularize && anyNonSpecularBounces)
            {
                PathIntegrator.regularizedBSDFs.Num();
                bsdf.Regularize();
            }

            if (IsNonSpecular(bsdf.Flags()))
            {
                L += SampleLdNoMediaScalar(in isect, in bsdf, ref lambda, sampler, beta);
                DCHECK(IsInf(L.y(lambda)) == false);
            }
            prevIntrContext = new LightSampleContext(isect);

            Vector3f wo = isect.wo;
            Float u = sampler.Get1D();
            if (!bsdf.TrySample_f(wo, u, sampler.Get2D(), out BSDFSample bs))
                break;
            beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;
            invPb = bs.pdfIsProportional ? (1 / bsdf.PDF(wo, bs.wi)) : (1 / bs.pdf);

            DCHECK(IsInf(beta.y(lambda)) == false);
            specularBounce = bs.IsSpecular();
            anyNonSpecularBounces |= !bs.IsSpecular();
            if (bs.IsTransmission())
                etaScale *= Sqr(bs.eta);
            if (ray.hasDifferentials && !diffsComputed &&
                (bs.flags == BxDFFlags.SpecularReflection || bs.flags == BxDFFlags.SpecularTransmission))
                isect.ComputeDifferentials(ray, camera, sampler.SamplesPerPixel());
            ray = isect.SpawnRay(ray, bsdf, bs.wi, bs.flags, bs.eta);

            if (!beta)
                break;
            SampledSpectrum rrBeta = beta * etaScale;
            Float uRR = sampler.Get1D();
            Float rrMax = rrBeta.MaxComponentValue();
            if (rrMax < 1 && depth > 1)
            {
                Float q = FMath.Max(0, 1 - rrMax);
                if (uRR < q)
                    break;
                beta /= 1 - q;
            }
        }
        return L;
    }

    // Media-free fast path for scenes with SubsurfaceMaterial (keeps r_u/r_l for chromatic BSSRDF MIS,
    // skips all medium checks and uses fast IntersectP shadow rays when !hasInterface).
    [SkipLocalsInit]
    private SampledSpectrum LiNoMediaSubsurface(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                                bool initializeVisibleSurface, ref VisibleSurface visibleSurf)
    {
        SampledSpectrum L = new(0f), beta = new(1f), r_u = new(1f), r_l = new(1f);
        bool specularBounce = false, anyNonSpecularBounces = false;
        int depth = 0;
        Float etaScale = 1;
        LightSampleContext prevIntrContext = new();

        while (true)
        {
            if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
            {
                foreach (Light light in infiniteLights)
                {
                    SampledSpectrum Le0 = light.Le(ray, lambda);
                    if (Le0)
                    {
                        if (depth == 0 || specularBounce)
                            L += beta * Le0 / r_u.Average();
                        else
                        {
                            Float p_l = lightSampler.PMF(prevIntrContext, light) *
                                        light.PDF_Li(prevIntrContext, ray.d, true);
                            L += beta * Le0 / (r_u + r_l * p_l).Average();
                        }
                    }
                }
                break;
            }
            if (hasInterface && s.intr.areaLight == null && s.intr.material == null)
            {
                s.intr.SkipIntersection(ref ray, s.tHit);
                continue;
            }
            ref SurfaceInteraction isect = ref s.intr;
            if (isect.areaLight != null)
            {
                SampledSpectrum Le = isect.Le(-ray.d, lambda);
                if (Le)
                {
                    if (depth == 0 || specularBounce)
                        L += beta * Le / r_u.Average();
                    else
                    {
                        Light areaLight = isect.areaLight;
                        Float p_l = lightSampler.PMF(prevIntrContext, areaLight) *
                                    areaLight.PDF_Li(prevIntrContext, ray.d, true);
                        L += beta * Le / (r_u + r_l * p_l).Average();
                    }
                }
            }

            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler,
                                      forceDifferentials: depth == 0 && initializeVisibleSurface,
                                      out bool diffsComputed);
            if (!bsdf)
            {
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            if (depth == 0 && initializeVisibleSurface)
            {
                SampledSpectrum albedo = bsdf.rho(isect.wo, PathIntegrator.ucRho, PathIntegrator.uRho);
                visibleSurf = new VisibleSurface(isect, albedo, lambda);
            }

            if (depth++ >= maxDepth)
                return L;

            surfaceInteractions.Inc();
            if (regularize && anyNonSpecularBounces)
            {
                PathIntegrator.regularizedBSDFs.Num();
                bsdf.Regularize();
            }

            if (IsNonSpecular(bsdf.Flags()))
            {
                L += SampleLdNoMediaSpectral(in isect, in bsdf, ref lambda, sampler, beta, r_u);
                DCHECK(IsInf(L.y(lambda)) == false);
            }
            prevIntrContext = new LightSampleContext(isect);

            Vector3f wo = isect.wo;
            Float u = sampler.Get1D();
            if (!bsdf.TrySample_f(wo, u, sampler.Get2D(), out BSDFSample bs))
                break;
            beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;
            if (bs.pdfIsProportional)
                r_l = r_u / bsdf.PDF(wo, bs.wi);
            else
                r_l = r_u / bs.pdf;

            DCHECK(IsInf(beta.y(lambda)) == false);
            specularBounce = bs.IsSpecular();
            anyNonSpecularBounces |= !bs.IsSpecular();
            if (bs.IsTransmission())
                etaScale *= Sqr(bs.eta);
            if (ray.hasDifferentials && !diffsComputed &&
                (bs.flags == BxDFFlags.SpecularReflection || bs.flags == BxDFFlags.SpecularTransmission))
                isect.ComputeDifferentials(ray, camera, sampler.SamplesPerPixel());
            ray = isect.SpawnRay(ray, bsdf, bs.wi, bs.flags, bs.eta);

            if (bs.IsTransmission() && isect.material != null && isect.material.HasSubsurfaceScattering())
            {
                if (!HandleSubsurfaceNoMedia(ref isect, ref ray, ref lambda, sampler,
                                             ref L, ref beta, ref r_u, ref r_l,
                                             ref prevIntrContext, ref specularBounce, ref anyNonSpecularBounces))
                    break;
            }

            if (!beta)
                break;
            SampledSpectrum rrBeta = beta * etaScale / r_u.Average();
            Float uRR = sampler.Get1D();
            Float rrMax = rrBeta.MaxComponentValue();
            if (rrMax < 1 && depth > 1)
            {
                Float q = FMath.Max(0, 1 - rrMax);
                if (uRR < q)
                    break;
                beta /= 1 - q;
            }
        }
        return L;
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    // The compact probe interaction has no shutter time. Restore it before
    // spawning either a shadow ray or an indirect ray from the exit point.
    internal static SurfaceInteraction SubsurfaceExit(in SubsurfaceInteraction ssi, Vector3f wo, Float time)
    {
        SurfaceInteraction pi = (SurfaceInteraction)ssi;
        pi.time = time;
        pi.wo = wo;
        return pi;
    }

    private bool HandleSubsurfaceNoMedia(ref SurfaceInteraction isect, ref RayDifferential ray,
                                         ref SampledWavelengths lambda, Sampler sampler,
                                         ref SampledSpectrum L, ref SampledSpectrum beta,
                                         ref SampledSpectrum r_u, ref SampledSpectrum r_l,
                                         ref LightSampleContext prevIntrContext,
                                         ref bool specularBounce, ref bool anyNonSpecularBounces)
    {
        BSSRDFProbeSegment? probeSegO;
        bool useInlineBssrdf = isect.TryGetInlineBSSRDF(ray, ref lambda, camera, out TabulatedBSSRDFCore inlineBssrdf);
        BSSRDF? fallbackBssrdf = null;
        if (useInlineBssrdf)
        {
            Float uc = sampler.Get1D();
            Point2f up = sampler.Get2D();
            probeSegO = inlineBssrdf.SampleSp(uc, up);
        }
        else
        {
            fallbackBssrdf = isect.GetBSSRDF(ray, ref lambda, camera);
            if (fallbackBssrdf == null)
                return true;
            Float uc = sampler.Get1D();
            Point2f up = sampler.Get2D();
            probeSegO = fallbackBssrdf.SampleSp(uc, up);
        }

        if (probeSegO is not BSSRDFProbeSegment probeSeg)
            return false;

        ulong seed = MixBits(FloatToBits(sampler.Get1D()));
        WeightedReservoirSampler<SubsurfaceInteraction> interactionSampler = new(seed);
        Interaction @base = new(probeSeg.p0, ray.time, (Medium?)null);
        while (true)
        {
            Ray r = @base.SpawnRayTo(probeSeg.p1);
            if (r.d == new Vector3f(0, 0, 0))
                break;
            if (!TryIntersect(r, 1, out ShapeIntersection ps))
                break;
            @base = ps.intr;
            if (ps.intr.material == isect.material)
                interactionSampler.Add(new SubsurfaceInteraction(ps.intr), 1f);
        }

        if (!interactionSampler.HasSample())
            return false;

        SubsurfaceInteraction ssi = interactionSampler.GetSample();
        BSSRDFSample bssrdfSample = useInlineBssrdf
            ? inlineBssrdf.ProbeIntersectionToSample(in ssi)
            : fallbackBssrdf!.ProbeIntersectionToSample(in ssi);
        if (!bssrdfSample.Sp || !bssrdfSample.pdf)
            return false;

        Float pdf = interactionSampler.SampleProbability() * bssrdfSample.pdf[0];
        beta *= bssrdfSample.Sp / pdf;
        r_u *= bssrdfSample.pdf / bssrdfSample.pdf[0];
        SurfaceInteraction pi = SubsurfaceExit(ssi, bssrdfSample.wo, ray.time);
        prevIntrContext = new LightSampleContext(pi);
        BSDF Sw = bssrdfSample.Sw;
        anyNonSpecularBounces = true;
        if (regularize)
        {
            PathIntegrator.regularizedBSDFs.Num();
            Sw.Regularize();
        }
        else
            PathIntegrator.regularizedBSDFs.Denom();

        L += SampleLdNoMediaSpectral(in pi, in Sw, ref lambda, sampler, beta, r_u);

        Float u2 = sampler.Get1D();
        if (!Sw.TrySample_f(pi.wo, u2, sampler.Get2D(), out BSDFSample bs2))
            return false;
        beta *= bs2.f * AbsDot(bs2.wi, pi.shading.n) / bs2.pdf;
        r_l = r_u / bs2.pdf;
        DCHECK(!IsInf(beta.y(lambda)));
        specularBounce = bs2.IsSpecular();
        ray = pi.SpawnRay(bs2.wi);
        return true;
    }

    [SkipLocalsInit]
    private SampledSpectrum SampleLdNoMediaScalar(in SurfaceInteraction intr, in BSDF bsdf,
                                                  ref SampledWavelengths lambda, Sampler sampler,
                                                  SampledSpectrum beta)
    {
        LightSampleContext ctx = new(intr);
        BxDFFlags flags = bsdf.Flags();
        if (IsReflective(flags) && !IsTransmissive(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(intr.wo));
        else if (IsTransmissive(flags) && !IsReflective(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(-intr.wo));

        Float u = sampler.Get1D();
        bool hasLight = lightSampler.TrySample(in ctx, u, out SampledLight sl);
        Point2f uLight = sampler.Get2D();
        if (!hasLight)
            return default;
        Light light = sl.light;
        DCHECK(light != null && sl.p != 0);

        if (!light!.TrySampleLi(in ctx, uLight, in lambda, true, out LightLiSample ls) || !ls.L || ls.pdf == 0)
            return default;
        Float p_l = sl.p * ls.pdf;
        bool isDelta = IsDeltaLight(light.Type());

        Vector3f wo = intr.wo, wi = ls.wi;
        Float absDot = AbsDot(wi, intr.shading.n);
        Float scatterPDF;
        SampledSpectrum f_hat;
        if (isDelta)
        {
            f_hat = bsdf.f(wo, wi) * absDot;
            scatterPDF = 0;
        }
        else if (bsdf.HasCheapFusedPdf)
            f_hat = bsdf.f_and_pdf(wo, wi, out scatterPDF) * absDot;
        else
        {
            f_hat = bsdf.f(wo, wi) * absDot;
            scatterPDF = -1;
        }
        if (!f_hat)
            return default;

        Ray lightRay = intr.SpawnRayTo(ls.pLight);
        if (!hasInterface)
        {
            if (lightRay.d != new Vector3f(0, 0, 0) && IntersectP(in lightRay, 1 - ShadowEpsilon))
                return default;
        }
        else
        {
            while (lightRay.d != new Vector3f(0, 0, 0))
            {
                if (!TryIntersect(lightRay, 1 - ShadowEpsilon, out ShapeIntersection s))
                    break;
                if (s.intr.material != null)
                    return default;
                lightRay = s.intr.SpawnRayTo(ls.pLight);
            }
        }

        if (isDelta)
            return beta * f_hat * ls.L / p_l;
        if (scatterPDF < 0)
            scatterPDF = bsdf.PDF(wo, wi);
        return beta * f_hat * ls.L / (p_l + scatterPDF);
    }

    [SkipLocalsInit]
    private SampledSpectrum SampleLdNoMediaSpectral(in SurfaceInteraction intr, in BSDF bsdf,
                                                    ref SampledWavelengths lambda, Sampler sampler,
                                                    SampledSpectrum beta, SampledSpectrum r_p)
    {
        LightSampleContext ctx = new(intr);
        BxDFFlags flags = bsdf.Flags();
        if (IsReflective(flags) && !IsTransmissive(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(intr.wo));
        else if (IsTransmissive(flags) && !IsReflective(flags))
            ctx.pi = new Point3fi(intr.OffsetRayOrigin(-intr.wo));

        Float u = sampler.Get1D();
        bool hasLight = lightSampler.TrySample(in ctx, u, out SampledLight sl);
        Point2f uLight = sampler.Get2D();
        if (!hasLight)
            return default;
        Light light = sl.light;
        DCHECK(light != null && sl.p != 0);

        if (!light!.TrySampleLi(in ctx, uLight, in lambda, true, out LightLiSample ls) || !ls.L || ls.pdf == 0)
            return default;
        Float p_l = sl.p * ls.pdf;
        bool isDelta = IsDeltaLight(light.Type());

        Vector3f wo = intr.wo, wi = ls.wi;
        Float absDot = AbsDot(wi, intr.shading.n);
        Float scatterPDF;
        SampledSpectrum f_hat;
        if (isDelta)
        {
            f_hat = bsdf.f(wo, wi) * absDot;
            scatterPDF = 0;
        }
        else if (bsdf.HasCheapFusedPdf)
            f_hat = bsdf.f_and_pdf(wo, wi, out scatterPDF) * absDot;
        else
        {
            f_hat = bsdf.f(wo, wi) * absDot;
            scatterPDF = -1;
        }
        if (!f_hat)
            return default;

        Ray lightRay = intr.SpawnRayTo(ls.pLight);
        if (!hasInterface)
        {
            if (lightRay.d != new Vector3f(0, 0, 0) && IntersectP(in lightRay, 1 - ShadowEpsilon))
                return default;
        }
        else
        {
            while (lightRay.d != new Vector3f(0, 0, 0))
            {
                if (!TryIntersect(lightRay, 1 - ShadowEpsilon, out ShapeIntersection s))
                    break;
                if (s.intr.material != null)
                    return default;
                lightRay = s.intr.SpawnRayTo(ls.pLight);
            }
        }

        SampledSpectrum r_l = r_p * p_l;
        if (isDelta)
            return beta * f_hat * ls.L / r_l.Average();
        if (scatterPDF < 0)
            scatterPDF = bsdf.PDF(wo, wi);
        return beta * f_hat * ls.L / (r_l + r_p * scatterPDF).Average();
    }

    public override string ToString() =>
        $"[ VolPathIntegrator maxDepth: {maxDepth} lightSampler: {lightSampler} " +
        $"regularize: {(regularize ? "true" : "false")} ]";

    private ref struct VolPathMediumCallback(VolPathIntegrator self, Sampler sampler, ref SampledSpectrum L,
                                             ref SampledSpectrum beta, ref SampledSpectrum r_u, ref SampledSpectrum r_l,
                                             ref SampledWavelengths lam, ref int depth, ref RayDifferential ray,
                                             ref LightSampleContext prevIntrContext, ref bool scattered,
                                             ref bool terminated, ref bool specularBounce,
                                             ref bool anyNonSpecularBounces, ref NanoVDBFastAccessor nvdbAcc) : IMajorantCallback
    {
        private readonly VolPathIntegrator self = self;
        private readonly Sampler sampler = sampler;
        private ref SampledSpectrum L = ref L;
        private ref SampledSpectrum beta = ref beta;
        private ref SampledSpectrum r_u = ref r_u;
        private ref SampledSpectrum r_l = ref r_l;
        private ref SampledWavelengths lam = ref lam;
        private ref int depth = ref depth;
        private ref RayDifferential ray = ref ray;
        private ref LightSampleContext prevIntrContext = ref prevIntrContext;
        private ref bool scattered = ref scattered;
        private ref bool terminated = ref terminated;
        private ref bool specularBounce = ref specularBounce;
        private ref bool anyNonSpecularBounces = ref anyNonSpecularBounces;
        private ref NanoVDBFastAccessor nvdbAcc = ref nvdbAcc;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private static int SampleMediumMode(Float pAbsorb, Float pScatter, Float pNull, Float u)
        {
            Float sumWeights = pAbsorb + pScatter + pNull;
            Float up = u * sumWeights;
            if (up == sumWeights)
                up = NextFloatDown(up);
            if (pAbsorb <= up)
                return (pAbsorb + pScatter <= up) ? 2 : 1;
            return 0;
        }

        [SkipLocalsInit, MethodImpl(MethodImplOptions.NoInlining)]
        private bool HandleScatter(Point3f p, in MediumProperties mp, SampledSpectrum T_maj)
        {
            if (depth++ >= self.maxDepth)
            {
                terminated = true;
                return false;
            }

            Float pdf = T_maj[0] * mp.sigma_s[0];
            if (pdf == 0)
            {
                terminated = true;
                return false;
            }
            beta *= T_maj * mp.sigma_s / pdf;
            r_u *= T_maj * mp.sigma_s / pdf;

            if (beta.IsNonZero() && r_u.IsNonZero())
            {
                MediumInteraction intr = new(p, -ray.d, ray.time, ray.medium, mp.phase);
                L += self.SampleLd(in intr, ref lam, sampler, beta, r_u, ref nvdbAcc);

                Point2f u = sampler.Get2D();
                PhaseFunctionSample? pso = intr.phase!.Sample_p(-ray.d, u);
                if (pso is not PhaseFunctionSample ps || ps.pdf == 0)
                    terminated = true;
                else
                {
                    beta *= ps.p / ps.pdf;
                    r_l = r_u / ps.pdf;
                    prevIntrContext = new LightSampleContext((Interaction)intr);
                    scattered = true;
                    // A phase event breaks the incoming ray differentials.
                    ray = new RayDifferential(p, ps.wi, ray.time, ray.medium);
                    specularBounce = false;
                    anyNonSpecularBounces = true;
                }
            }
            return false;
        }

        [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            if (!beta)
            {
                terminated = true;
                return false;
            }
            volumeInteractions.Inc();
            if (depth < self.maxDepth && mp.Le.IsNonZero())
            {
                Float pdf = sigma_maj[0] * T_maj[0];
                if (pdf > 0)
                {
                    SampledSpectrum betap = beta * T_maj / pdf;
                    SampledSpectrum r_e = r_u * sigma_maj * T_maj / pdf;
                    if (r_e)
                        L += betap * mp.sigma_a * mp.Le / r_e.Average();
                }
            }

            Float pAbsorb = mp.sigma_a[0] / sigma_maj[0];
            Float pScatter = mp.sigma_s[0] / sigma_maj[0];
            Float pNull = FMath.Max(0, 1 - pAbsorb - pScatter);

            CHECK_GE(1 - pAbsorb - pScatter, -(Float)1e-6);
            Float um = rng.Uniform<Float>();
            int mode = SampleMediumMode(pAbsorb, pScatter, pNull, um);
            if (mode == 0)
            {
                terminated = true;
                return false;
            }
            else if (mode == 1)
            {
                return HandleScatter(p, in mp, T_maj);
            }
            else
            {
                SampledSpectrum sigma_n = ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
                Float pdf = T_maj[0] * sigma_n[0];
                if (pdf == 0)
                {
                    beta = new SampledSpectrum(0f);
                    return false;
                }
                beta *= T_maj * sigma_n / pdf;
                r_u *= T_maj * sigma_n / pdf;
                r_l *= T_maj * sigma_maj / pdf;
                return beta.IsNonZero() && r_u.IsNonZero();
            }
        }
    }

    private ref struct SampleLdTrCallback(ref SampledSpectrum T_ray, ref SampledSpectrum r_l, ref SampledSpectrum r_u)
        : IMajorantCallback
    {
        private ref SampledSpectrum T_ray = ref T_ray;
        private ref SampledSpectrum r_l = ref r_l;
        private ref SampledSpectrum r_u = ref r_u;

        [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
        public bool Invoke(Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           ref RNG rng)
        {
            SampledSpectrum sigma_n = ClampZero(sigma_maj - mp.sigma_a - mp.sigma_s);
            Float pdf = T_maj[0] * sigma_maj[0];
            if (pdf == 0)
            {
                T_ray = new SampledSpectrum(0f);
                return false;
            }
            T_ray *= T_maj * sigma_n / pdf;
            r_l *= T_maj * sigma_maj / pdf;
            r_u *= T_maj * sigma_n / pdf;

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

    public static VolPathIntegrator Create(ParameterDictionary parameters, Camera camera, Sampler sampler,
                                           Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        string lightStrategy = parameters.GetOneString("lightsampler", "bvh");
        bool regularize = parameters.GetOneBool("regularize", false);
        return new VolPathIntegrator(maxDepth, camera, sampler, aggregate, lights, lightStrategy, regularize);
    }
}

// AOIntegrator Definition
public sealed class AOIntegrator(bool cosSample, Float maxDist, Camera camera, Sampler sampler,
                                 Primitive? aggregate, List<Light> lights, Spectrum illuminant)
    : RayIntegrator(camera, sampler, aggregate, lights)
{
    private readonly Float illumScale = 1f / SpectrumToPhotometric(illuminant);

    // AOIntegrator Method Definitions
    public override SampledSpectrum Li(RayDifferential ray, ref SampledWavelengths lambda, Sampler sampler,
                                       bool initializeVisibleSurface, ref VisibleSurface visibleSurface)
    {
        // Intersect _ray_ with scene and store intersection in _isect_
        while (true)
        {
            if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
                break;
            ref SurfaceInteraction isect = ref s.intr;
            BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler, forceDifferentials: false);
            if (!bsdf)
            {
                isect.SkipIntersection(ref ray, s.tHit);
                continue;
            }

            // Compute coordinate frame based on true geometry, not shading
            // geometry.
            Normal3f n = FaceForward(isect.n, -ray.d);

            Vector3f wi;
            Float pdf;
            Point2f u = sampler.Get2D();
            if (cosSample)
            {
                wi = SampleCosineHemisphere(u);
                pdf = CosineHemispherePDF(FMath.Abs(wi.z));
            }
            else
            {
                wi = SampleUniformHemisphere(u);
                pdf = UniformHemispherePDF();
            }
            if (pdf == 0)
                return new SampledSpectrum(0f);

            Frame f = Frame.FromZ(n);
            wi = f.FromLocal(wi);

            // Divide by pi so that fully visible is one.
            Ray r = isect.SpawnRay(wi);
            if (!IntersectP(r, maxDist))
                return illumScale * illuminant.Sample(lambda) * Dot(wi, n) / (Pi * pdf);
            break;
        }
        return new SampledSpectrum(0f);
    }

    public override string ToString() =>
        $"[ AOIntegrator cosSample: {(cosSample ? "true" : "false")} maxDist: {FloatToString(maxDist)} " +
        $"illuminant: {illuminant} ]";

    public static AOIntegrator Create(ParameterDictionary parameters, Spectrum illuminant, Camera camera,
                                      Sampler sampler, Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        bool cosSample = parameters.GetOneBool("cossample", true);
        Float maxDist = parameters.GetOneFloat("maxdistance", Infinity);
        return new AOIntegrator(cosSample, maxDist, camera, sampler, aggregate, lights, illuminant);
    }
}

public abstract partial class Integrator
{
    public static Integrator Create(string name, ParameterDictionary parameters, Camera camera, Sampler sampler,
                                    Primitive? aggregate, List<Light> lights, RGBColorSpace colorSpace, FileLoc? loc)
    {
        Integrator? integrator = null;
        if (name == "path")
            integrator = PathIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "simplepath")
            integrator = SimplePathIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "lightpath")
            integrator = LightPathIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "ambientocclusion")
            integrator = AOIntegrator.Create(parameters, colorSpace.illuminant, camera, sampler, aggregate, lights,
                                             loc);
        else if (name == "randomwalk")
            integrator = RandomWalkIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "simplevolpath")
            integrator = SimpleVolPathIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "volpath")
            integrator = VolPathIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "bdpt")
            integrator = BDPTIntegrator.Create(parameters, camera, sampler, aggregate, lights, loc);
        else if (name == "mlt")
            integrator = MLTIntegrator.Create(parameters, camera, aggregate, lights, loc);
        else if (name == "sppm")
            integrator = SPPMIntegrator.Create(parameters, colorSpace, camera, sampler, aggregate, lights, loc);
        else if (name == "function")
            integrator = FunctionIntegrator.Create(parameters, camera, sampler, loc);
        else
            ErrorExit(loc, $"{name}: integrator type unknown.");

        if (integrator == null)
            ErrorExit(loc, $"{name}: unable to create integrator.");

        parameters.ReportUnused();
        return integrator!;
    }
}
