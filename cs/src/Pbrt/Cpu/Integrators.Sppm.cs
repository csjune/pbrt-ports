// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of the SPPM parts of src/pbrt/cpu/integrators.h and
// integrators.cpp
//
// SPPMPixel is a struct stored in a flat array; the grid's list nodes are
// value types in a reusable per-iteration bump-allocated array indexed by
// int, and the grid's atomic list heads are an int[] updated with
// Interlocked.CompareExchange().

namespace Pbrt;

// SPPMPixel Definition
internal struct SPPMPixel
{
    // SPPMPixel Public Members
    public Float radius;
    public RGB Ld;

    public struct VisiblePoint
    {
        // VisiblePoint Public Methods
        public VisiblePoint() { }

        public VisiblePoint(Point3f p, Vector3f wo, in BSDF bsdf, in SampledSpectrum beta,
                            bool secondaryLambdaTerminated)
        {
            this.p = p;
            this.wo = wo;
            this.bsdf = bsdf;
            this.beta = beta;
            this.secondaryLambdaTerminated = secondaryLambdaTerminated;
        }

        // VisiblePoint Public Members
        public Point3f p;
        public Vector3f wo;
        public BSDF bsdf;
        public SampledSpectrum beta;
        public bool secondaryLambdaTerminated;
    }

    public VisiblePoint vp;
    public RGB Phi_i;
    public long m;
    public RGB tau;
    public Float n;

    // The serial path and the ordered replay are the only writers.
    public void AddPhoton(RGB phi)
    {
        Phi_i += phi;
        ++m;
    }

    // A rounded coordinate difference can equal the radius even if the
    // exact difference is slightly larger. Widen only the lookup bounds.
    public readonly Bounds3f GridBounds() => Expand(new Bounds3f(vp.p), NextFloatUp(radius));

    public readonly bool InRadius(Point3f p)
    {
        Float r2 = Sqr(radius);
        if (Float.IsNormal(r2))
            return DistanceSquared(vp.p, p) <= r2;

        // A very small or very large radius can square to zero or infinity.
        Vector3f d = Abs(vp.p - p);
        Float scale = MaxComponentValue(d);
        if (scale == 0)
            return true;
        if (!Float.IsFinite(scale))
            return false;
        Float norm = FMath.Sqrt(Sqr(d.x / scale) + Sqr(d.y / scale) + Sqr(d.z / scale));
        return scale * norm <= radius;
    }

    public void FinishPass()
    {
        if (m > 0)
        {
            Float gamma = (Float)2 / 3;
            Float nNew = n + gamma * m;
            Float rNew = radius * FMath.Sqrt(nNew / (n + m));
            Float newArea = Sqr(rNew), oldArea = Sqr(radius);
            RGB flux = tau + Phi_i;
            // Preserve the normal operation order unless an intermediate
            // area or product would lose the flux.
            if (Float.IsNormal(newArea) && Float.IsFinite(oldArea))
            {
                for (int c = 0; c < 3; ++c)
                {
                    Float scaled = flux[c] * newArea;
                    tau[c] = Float.IsNormal(scaled) ? scaled / oldArea : flux[c] * Sqr(rNew / radius);
                }
            }
            else
                tau = flux * Sqr(rNew / radius);
            n = nNew;
            radius = rNew;
            m = 0;
            Phi_i = default;
        }
        vp.beta = default;
        vp.bsdf = default;
    }

    public readonly RGB Radiance(int pass, ulong photons)
    {
        RGB direct = Ld / pass;
        Float r2 = Sqr(radius), area = photons * Pi * r2;
        if (Float.IsNormal(r2) && Float.IsFinite(area))
            return direct + tau / area;
        return direct + tau / (photons * Pi * radius) / radius;
    }
}

// SPPMPixelListNode Definition
internal struct SPPMPixelListNode
{
    public Point3i cell;
    public int pixelIndex;
    public int next;
}

// SPPMIntegrator Definition
public sealed class SPPMIntegrator : Integrator
{
    private static readonly StatRatio visiblePointsChecked =
        new("Stochastic Progressive Photon Mapping/Visible points checked per photon intersection");
    private static readonly StatCounter photonPaths =
        new("Stochastic Progressive Photon Mapping/Photon paths followed");
    private static readonly StatIntDistribution gridCellsPerVisiblePoint =
        new("Stochastic Progressive Photon Mapping/Grid cells per visible point");
    private static readonly StatMemoryCounter pixelMemoryBytes = new("Memory/SPPM Pixels");

    // SPPMIntegrator Private Members
    private readonly Camera camera;
    private readonly Float initialSearchRadius;
    private readonly Sampler samplerPrototype;
    private readonly int digitPermutationsSeed;
    private readonly int maxDepth;
    private readonly int photonsPerIteration;
    private readonly RGBColorSpace colorSpace;

    // SPPMIntegrator Public Methods
    public SPPMIntegrator(Camera camera, Sampler sampler, Primitive? aggregate, List<Light> lights,
                          int photonsPerIteration, int maxDepth, Float initialSearchRadius, int seed,
                          RGBColorSpace colorSpace)
        : base(aggregate, lights)
    {
        this.camera = camera;
        samplerPrototype = sampler;
        this.initialSearchRadius = initialSearchRadius;
        this.maxDepth = maxDepth;
        this.photonsPerIteration = photonsPerIteration > 0 ? photonsPerIteration
                                                           : camera.GetFilm().PixelBounds().Area();
        this.colorSpace = colorSpace;
        digitPermutationsSeed = seed;
    }

    // SPPM Utility Functions
    internal static Point3i GridResolution(in Bounds3f bounds, Float maxRadius)
    {
        Vector3f diag = bounds.Diagonal();
        Float maxDiag = MaxComponentValue(diag);
        Point3i res = new(1, 1, 1);
        if (maxDiag > 0 && Float.IsFinite(maxDiag))
        {
            // Limit the lookup resolution, never the physical search radius.
            static int Resolution(Float cells) =>
                (double)cells < int.MaxValue ? Math.Max(1, (int)cells) : int.MaxValue;
            int baseRes = Resolution(maxDiag / maxRadius);
            for (int i = 0; i < 3; ++i)
            {
                Float scaled = baseRes * diag[i];
                res[i] = Resolution(Float.IsFinite(scaled) ? scaled / maxDiag : baseRes * (diag[i] / maxDiag));
            }
        }
        return res;
    }

    internal static Point3i ToGrid(Point3f p, in Bounds3f bounds, Point3i gridRes)
    {
        Point3i index = default;
        for (int i = 0; i < 3; ++i)
        {
            if (gridRes[i] == 1)
                continue;
            Float offset = (p[i] - bounds.pMin[i]) / (bounds.pMax[i] - bounds.pMin[i]);
            Float cell = gridRes[i] * offset;
            // The upper face is included. Clamp before converting to int,
            // since even an interior point can round up to gridRes.
            if (cell > 0)
                index[i] = (double)cell >= gridRes[i] ? gridRes[i] - 1 : (int)cell;
        }
        return index;
    }

    private const long PhotonsPerBlock = 64;
    private const long BlocksPerBatch = 128;
    private const int DepositsPerBlock = 4096;

    private struct SppmDeposit
    {
        public int PixelIndex;
        public RGB Phi;
    }

    private sealed class SppmBlockLog
    {
        public readonly SppmDeposit[] Hits = new SppmDeposit[DepositsPerBlock];
        public int Count;
        public bool Overflow;
    }

    // SPPM Method Definitions
    public override void Render()
    {
        // Initialize local variables for _SPPMIntegrator::Render()_
        if (Options.recordPixelStatistics)
            Stats.StatsEnablePixelStats(camera.GetFilm().PixelBounds(),
                                        RemoveExtension(camera.GetFilm().GetFilename()));
        // Define variables for commonly used values in SPPM rendering
        int nIterations = samplerPrototype.SamplesPerPixel();
        ProgressReporter progress = new(2 * nIterations, "Rendering", Options.quiet);
        // (std::sqrt() of an int is a double.)
        Float invSqrtSPP = (Float)(1.0 / Math.Sqrt(nIterations));
        Film film = camera.GetFilm();
        if (film is SpectralFilm)
        {
            Console.Error.WriteLine("pbrt: SPPM does not support spectral film");
            Environment.Exit(1);
        }
        Bounds2i pixelBounds = film.PixelBounds();
        int nPixels = pixelBounds.Area();

        // Initialize _pixels_ array for SPPM
        CHECK(!pixelBounds.IsEmpty());
        int xMin = pixelBounds.pMin.x, yMin = pixelBounds.pMin.y;
        int xRes = pixelBounds.pMax.x - xMin;
        SPPMPixel[] pixels = new SPPMPixel[nPixels];
        for (int i = 0; i < nPixels; ++i)
            pixels[i].radius = initialSearchRadius;
        pixelMemoryBytes.Add((long)nPixels * Unsafe.SizeOf<SPPMPixel>());

        // Create light samplers for SPPM rendering
        BVHLightSampler lightSampler = new(lights.ToArray());
        PowerLightSampler shootLightSampler = new(lights.ToArray());

        // Allocate samplers and reusable hash grid storage for SPPM rendering
        using FastThreadLocal<Sampler> threadSamplers = new(() => samplerPrototype.Clone());
        using FastThreadLocal<IndependentSampler> materialSamplers =
            new(() => new IndependentSampler(nIterations, digitPermutationsSeed));
        // Light selection and emission use five Halton dimensions. Each
        // scattering event consumes at most four more, including roulette.
        int dimensions = (int)Math.Min(PrimeTableSize, 5L + 4L * Math.Max(0, maxDepth));
        DigitPermutation[] digitPermutations = new DigitPermutation[dimensions];
        for (int i = 0; i < dimensions; ++i)
            digitPermutations[i] = new DigitPermutation(Primes[i], (uint)digitPermutationsSeed);

        int[] grid = [];
        SPPMPixelListNode[] gridNodes = [];
        SppmBlockLog[]? depositLogs = null;
        long batchSize = Math.Min(BlocksPerBatch, (photonsPerIteration + PhotonsPerBlock - 1) / PhotonsPerBlock);

        // Publish immutable, completed passes. Display tiles use image-local
        // coordinates even if the film has a nonzero crop origin.
        bool display = Options.displayServer.Length > 0;
        Image? preview = null;
        if (display)
            DisplayDynamic(film.GetFilename(), new Point2i(pixelBounds.Diagonal()), ["R", "G", "B"],
                           (Bounds2i b, float[][] displayValue) =>
            {
                Image? image = Volatile.Read(ref preview);
                int index = 0;
                foreach (Point2i p in b)
                {
                    for (int c = 0; c < 3; ++c)
                        displayValue[c][index] = image == null ? 0 : (float)image.GetChannel(p, c);
                    ++index;
                }
            });

        for (int iter = 0; iter < nIterations; ++iter)
        {
            // Generate SPPM visible points
            // Sample wavelengths for SPPM pass
            Float uLambda = Options.disableWavelengthJitter ? (Float)0.5 : RadicalInverse(1, (ulong)iter);
            SampledWavelengths passLambda = film.SampleWavelengths(uLambda);

            Float timeSample = RadicalInverse(2, (ulong)iter);

            int it = iter;
            ParallelFor2D(pixelBounds, (Bounds2i tileBounds) =>
            {
                // Follow camera paths for _tileBounds_ in image for SPPM
                Sampler sampler = threadSamplers.Value!;
                foreach (Point2i pPixel in tileBounds)
                {
                    sampler.StartPixelSample(pPixel, it);
                    // Generate camera ray for pixel for SPPM
                    SampledWavelengths lambda = passLambda;
                    CameraSample cs = GetCameraSample(sampler, pPixel, film.GetFilter());
                    cs.time = timeSample;
                    if (!camera.TryGenerateRayDifferential(in cs, ref lambda, out CameraRayDifferential crd) ||
                        !crd.weight)
                        continue;
                    SampledSpectrum beta = crd.weight;
                    RayDifferential ray = crd.ray;
                    if (!Options.disablePixelJitter)
                        ray.ScaleDifferentials(invSqrtSPP);

                    // Follow camera ray path until a visible point is created
                    ref SPPMPixel pixel = ref pixels[(pPixel.x - xMin) + xRes * (pPixel.y - yMin)];
                    Float etaScale = 1, p_b = 0;
                    bool specularBounce = true, haveSetVisiblePoint = false;
                    LightSampleContext prevIntrCtx = new();
                    int depth = 0;
                    while (true)
                    {
                        visiblePointsChecked.Denom();
                        // Accumulate light contributions for ray with no intersection
                        if (!TryIntersect(ray, Infinity, out ShapeIntersection s))
                        {
                            SampledSpectrum L0 = new(0f);
                            // Incorporate emission from infinite lights for escaped ray
                            foreach (Light light in infiniteLights)
                            {
                                SampledSpectrum Le0 = light.Le(ray, lambda);
                                if (depth == 0 || specularBounce)
                                    L0 += beta * Le0;
                                else
                                {
                                    // Compute MIS weight for infinite light
                                    Float p_l = lightSampler.PMF(prevIntrCtx, light) *
                                                light.PDF_Li(prevIntrCtx, ray.d, true);
                                    Float w_b = PowerHeuristic(1, p_b, 1, p_l);

                                    L0 += beta * w_b * Le0;
                                }
                            }

                            pixel.Ld += film.ToOutputRGB(L0, lambda);
                            break;
                        }

                        // Process SPPM camera ray intersection
                        // Compute BSDF at SPPM camera ray intersection
                        ref SurfaceInteraction isect = ref s.intr;
                        BSDF bsdf = isect.GetBSDF(ray, ref lambda, camera, sampler);
                        if (!bsdf)
                        {
                            isect.SkipIntersection(ref ray, s.tHit);
                            continue;
                        }

                        PathIntegrator.regularizedBSDFs.Denom();
                        // Add emission from directly visible emissive surfaces to _pixel.Ld_
                        Vector3f wo = -ray.d;
                        SampledSpectrum L = new(0f);
                        // Incorporate emission from surface hit by ray
                        SampledSpectrum Le = isect.Le(-ray.d, lambda);
                        if (Le)
                        {
                            if (depth == 0 || specularBounce)
                                L += beta * Le;
                            else
                            {
                                // Compute MIS weight for area light
                                Light areaLight = isect.areaLight!;
                                Float p_l = lightSampler.PMF(prevIntrCtx, areaLight) *
                                            areaLight.PDF_Li(prevIntrCtx, ray.d, true);
                                Float w_l = PowerHeuristic(1, p_b, 1, p_l);

                                L += beta * w_l * Le;
                            }
                        }

                        pixel.Ld += film.ToOutputRGB(L, lambda);

                        // Terminate path at maximum depth or if visible point has been set
                        if (depth++ == maxDepth || haveSetVisiblePoint)
                            break;

                        // Accumulate direct illumination at SPPM camera ray intersection
                        SampledSpectrum Ld = SampleLd(in isect, in bsdf, ref lambda, sampler, lightSampler);
                        if (Ld)
                            pixel.Ld += film.ToOutputRGB(beta * Ld, lambda);

                        // Possibly create visible point and end camera path
                        BxDFFlags flags = bsdf.Flags();
                        if (IsDiffuse(flags) || (IsGlossy(flags) && depth == maxDepth))
                        {
                            pixel.vp = new SPPMPixel.VisiblePoint(isect.p(), wo, bsdf, beta,
                                                                  lambda.SecondaryTerminated());
                            haveSetVisiblePoint = true;
                        }

                        // Spawn ray from SPPM camera path vertex
                        Float u = sampler.Get1D();
                        if (!bsdf.TrySample_f(wo, u, sampler.Get2D(), out BSDFSample bs))
                            break;
                        specularBounce = bs.IsSpecular();
                        if (bs.IsTransmission())
                            etaScale *= Sqr(bs.eta);

                        beta *= bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;
                        p_b = bs.pdfIsProportional ? bsdf.PDF(wo, bs.wi) : bs.pdf;

                        SampledSpectrum rrBeta = beta * etaScale;
                        if (rrBeta.MaxComponentValue() < 1)
                        {
                            Float q = FMath.Max(.05f, 1 - rrBeta.MaxComponentValue());
                            if (sampler.Get1D() < q)
                                break;
                            beta /= 1 - q;
                        }
                        ray = isect.SpawnRay(ray, bsdf, bs.wi, bs.flags, bs.eta);
                        prevIntrCtx = new LightSampleContext(isect);
                    }
                }
            });
            progress.Update();

            // Compute grid bounds for SPPM visible points
            Bounds3f gridBounds = new();
            Float maxRadius = 0;
            for (int i = 0; i < nPixels; ++i)
            {
                ref readonly SPPMPixel pixel = ref pixels[i];
                if (!pixel.vp.beta)
                    continue;
                gridBounds = Union(gridBounds, pixel.GridBounds());
                maxRadius = FMath.Max(maxRadius, pixel.radius);
            }

            // A pass without a receiver still contributes its camera radiance
            // and counts toward the total number of passes.
            bool hasReceivers = maxRadius > 0;
            Point3i gridRes = default;
            if (hasReceivers)
            {
                if (grid.Length == 0)
                    grid = new int[NextPrime(nPixels)];
                Array.Fill(grid, -1);
                gridRes = GridResolution(gridBounds, maxRadius);

                long CellRange(in SPPMPixel pixel, out Point3i pMin, out Point3i pMax)
                {
                    Bounds3f b = pixel.GridBounds();
                    pMin = ToGrid(b.pMin, gridBounds, gridRes);
                    pMax = ToGrid(b.pMax, gridBounds, gridRes);
                    return (long)(1 + pMax.x - pMin.x) * (1 + pMax.y - pMin.y) * (1 + pMax.z - pMin.z);
                }

                // Reuse the node buffer and count its exact capacity. If all
                // entries cannot be indexed, a single cell still tests the
                // physical radius of every receiver exactly once.
                long totalNodes = 0;
                ParallelFor(0, nPixels, (long start, long end) =>
                {
                    long localCount = 0;
                    for (long i = start; i < end; ++i)
                        if (pixels[i].vp.beta)
                            localCount += CellRange(in pixels[i], out _, out _);
                    if (localCount > 0)
                        Interlocked.Add(ref totalNodes, localCount);
                });
                if (totalNodes > Array.MaxLength)
                {
                    gridRes = new Point3i(1, 1, 1);
                    totalNodes = nPixels;
                }
                if (totalNodes > gridNodes.Length)
                    gridNodes = new SPPMPixelListNode[(int)totalNodes];

                // Add visible points to SPPM grid
                int nextNode = 0;
                ParallelFor(0, nPixels, (long start, long end) =>
                {
                    for (long i = start; i < end; ++i)
                    {
                        ref readonly SPPMPixel pixel = ref pixels[i];
                        if (pixel.vp.beta)
                        {
                            int cellCount = (int)CellRange(in pixel, out Point3i pMin, out Point3i pMax);
                            int nodeIdx = Interlocked.Add(ref nextNode, cellCount) - cellCount;
                            int pixelIdx = (int)i;

                            for (int z = pMin.z; z <= pMax.z; ++z)
                                for (int y = pMin.y; y <= pMax.y; ++y)
                                    for (int x = pMin.x; x <= pMax.x; ++x)
                                    {
                                        // Add visible point to grid cell $(x, y, z)$
                                        Point3i cell = new(x, y, z);
                                        int h = (int)(Hash(cell) % (ulong)grid.Length);
                                        CHECK_GE(h, 0);
                                        int idx = nodeIdx++;
                                        gridNodes[idx].cell = cell;
                                        gridNodes[idx].pixelIndex = pixelIdx;

                                        // Atomically add node _idx_ to the start of _grid[h]_'s linked list
                                        int head = Volatile.Read(ref grid[h]);
                                        while (true)
                                        {
                                            gridNodes[idx].next = head;
                                            int seen = Interlocked.CompareExchange(ref grid[h], idx, head);
                                            if (seen == head)
                                                break;
                                            head = seen;
                                        }
                                    }
                            gridCellsPerVisiblePoint.Add(cellCount);
                        }
                    }
                });
            }

            // Trace photons and accumulate contributions with deterministic chunked replay
            void TracePhotonBlock(long start, long end, SppmBlockLog? log)
            {
                IndependentSampler materialSampler = materialSamplers.Value;
                for (long photonIndex = start; photonIndex < end; ++photonIndex)
                {
                    // GetBSDF samples reflectance for --force-diffuse. Restart
                    // the stream even when replaying an overflowing block.
                    // Negative rows keep it separate from camera pixels.
                    if (Options.forceDiffuse)
                        materialSampler.StartPixelSample(new Point2i((int)photonIndex, -1 - it), 0);

                    // Follow photon path for _photonIndex_
                    // Define sampling lambda functions for photon shooting
                    ulong haltonIndex = (ulong)it * (ulong)photonsPerIteration + (ulong)photonIndex;
                    int haltonDim = 0;
                    Float Sample1D()
                    {
                        Float u = ScrambledRadicalInverse(haltonDim, haltonIndex, digitPermutations[haltonDim]);
                        ++haltonDim;
                        return u;
                    }

                    Point2f Sample2D()
                    {
                        Point2f u = new(
                            ScrambledRadicalInverse(haltonDim, haltonIndex, digitPermutations[haltonDim]),
                            ScrambledRadicalInverse(haltonDim + 1, haltonIndex, digitPermutations[haltonDim + 1]));
                        haltonDim += 2;
                        return u;
                    }

                    // Choose light to shoot photon from
                    Float ul = Sample1D();
                    if (!shootLightSampler.TrySample(ul, out SampledLight sl))
                        continue;
                    Light light = sl.light;
                    Float p_l = sl.p;

                    // Compute sample values for photon ray leaving light source
                    Point2f uLight0 = Sample2D();
                    Point2f uLight1 = Sample2D();
                    Float uLightTime = camera.SampleTime(timeSample);

                    // Generate _photonRay_ from light source and initialize _beta_
                    SampledWavelengths lambda = passLambda;
                    LightLeSample? leso = light.SampleLe(uLight0, uLight1, ref lambda, uLightTime);
                    if (leso is not LightLeSample les || les.pdfPos == 0 || les.pdfDir == 0 || !les.L)
                        continue;
                    RayDifferential photonRay = new(les.ray);
                    SampledSpectrum beta = (les.AbsCosTheta(photonRay.d) * les.L) / (p_l * les.pdfPos * les.pdfDir);
                    if (!beta)
                        continue;

                    // Follow photon path through scene and record intersections
                    for (int depth = 0; depth < maxDepth; ++depth)
                    {
                        // Intersect photon ray with scene and return if ray escapes
                        if (!TryIntersect(photonRay, Infinity, out ShapeIntersection s))
                            break;
                        ref SurfaceInteraction isect = ref s.intr;

                        visiblePointsChecked.Denom();
                        if (depth > 0)
                        {
                            // Add photon contribution to nearby visible points
                            if (Inside(isect.p(), gridBounds))
                            {
                                Point3i photonGridIndex = ToGrid(isect.p(), gridBounds, gridRes);
                                int h = (int)(Hash(photonGridIndex) % (ulong)grid.Length);
                                CHECK_GE(h, 0);
                                // Add photon contribution to visible points in _grid[h]_
                                for (int nodeIdx = grid[h]; nodeIdx >= 0; nodeIdx = gridNodes[nodeIdx].next)
                                {
                                    // Different cells of one receiver can hash to
                                    // the same bucket. Only this hit's cell counts.
                                    if (gridNodes[nodeIdx].cell != photonGridIndex)
                                        continue;
                                    visiblePointsChecked.Num();
                                    int pidx = gridNodes[nodeIdx].pixelIndex;
                                    ref SPPMPixel pixel = ref pixels[pidx];
                                    if (!pixel.InRadius(isect.p()))
                                        continue;
                                    // Update _pixel_ $\Phi$ and $m$ for nearby photon
                                    Vector3f wi = -photonRay.d;
                                    SampledSpectrum Phi = beta * pixel.vp.bsdf.f(pixel.vp.wo, wi);
                                    // Update _Phi_i_ for photon contribution
                                    SampledWavelengths photonLambda = lambda;
                                    if (pixel.vp.secondaryLambdaTerminated)
                                        photonLambda.TerminateSecondary();
                                    RGB Phi_i = film.ToOutputRGB(pixel.vp.beta * Phi, photonLambda);
                                    if (log is null)
                                        pixel.AddPhoton(Phi_i);
                                    else if (log.Count < DepositsPerBlock)
                                        log.Hits[log.Count++] = new SppmDeposit { PixelIndex = pidx, Phi = Phi_i };
                                    else
                                    {
                                        log.Overflow = true;
                                        return;
                                    }
                                }
                            }
                        }
                        // Sample new photon ray direction
                        // Compute BSDF at photon intersection point
                        BSDF photonBSDF = isect.GetBSDF(photonRay, ref lambda, camera, materialSampler);
                        if (!photonBSDF)
                        {
                            isect.SkipIntersection(ref photonRay, s.tHit);
                            --depth;
                            continue;
                        }

                        if (depth == 0 && light is PortalImageInfiniteLight portal &&
                            !portal.OnReceiverSide(isect.p()))
                            break;

                        // Sample BSDF _fr_ and direction _wi_ for reflected photon
                        Vector3f wo = -photonRay.d;
                        // Sequence Sample1D before Sample2D explicitly (left-to-right).
                        Float u1 = Sample1D();
                        Point2f u2 = Sample2D();
                        if (!photonBSDF.TrySample_f(wo, u1, u2, out BSDFSample bs, TransportMode.Importance))
                            break;
                        SampledSpectrum bnew = beta * bs.f * AbsDot(bs.wi, isect.shading.n) / bs.pdf;

                        // Possibly terminate photon path with Russian roulette
                        Float betaRatio = bnew.MaxComponentValue() / beta.MaxComponentValue();
                        Float q = FMath.Max(0, 1 - betaRatio);
                        if (Sample1D() < q)
                            break;
                        beta = bnew / (1 - q);

                        photonRay = new RayDifferential(isect.SpawnRay(bs.wi));
                    }
                }
            }

            if (hasReceivers && (RunningThreads() == 1 || batchSize <= 1))
            {
                TracePhotonBlock(0, photonsPerIteration, null);
            }
            else if (hasReceivers)
            {
                if (depositLogs is null)
                {
                    depositLogs = new SppmBlockLog[batchSize];
                    for (int i = 0; i < depositLogs.Length; ++i)
                        depositLogs[i] = new SppmBlockLog();
                }
                long photonsPerBatch = batchSize * PhotonsPerBlock;
                for (long first = 0; first < photonsPerIteration; first += photonsPerBatch)
                {
                    long rem = photonsPerIteration - first;
                    long nBlocks = Math.Min(batchSize, (rem + PhotonsPerBlock - 1) / PhotonsPerBlock);
                    ParallelFor(0, nBlocks, (long bStart, long bEnd) =>
                    {
                        for (long b = bStart; b < bEnd; ++b)
                        {
                            long lo = first + b * PhotonsPerBlock;
                            long hi = Math.Min(lo + PhotonsPerBlock, photonsPerIteration);
                            SppmBlockLog log = depositLogs[b];
                            log.Count = 0;
                            log.Overflow = false;
                            TracePhotonBlock(lo, hi, log);
                        }
                    });
                    for (long b = 0; b < nBlocks; ++b)
                    {
                        SppmBlockLog log = depositLogs[b];
                        if (log.Overflow)
                        {
                            long lo = first + b * PhotonsPerBlock;
                            long hi = Math.Min(lo + PhotonsPerBlock, photonsPerIteration);
                            TracePhotonBlock(lo, hi, null);
                        }
                        else
                        {
                            SppmDeposit[] hits = log.Hits;
                            int cnt = log.Count;
                            for (int j = 0; j < cnt; ++j)
                            {
                                ref readonly SppmDeposit hit = ref hits[j];
                                pixels[hit.PixelIndex].AddPhoton(hit.Phi);
                            }
                        }
                    }
                }
            }

            progress.Update();
            if (hasReceivers)
                photonPaths.Add(photonsPerIteration);

            // Update pixel values from this pass's photons
            ParallelFor(0, nPixels, (long start, long end) =>
            {
                for (long i = start; i < end; ++i)
                    pixels[i].FinishPass();
            });

            // Refresh the preview each pass, retaining the file write schedule.
            bool writeImage = iter + 1 == nIterations || (iter + 1 <= 64 && IsPowerOf2(iter + 1)) ||
                              (iter + 1) % 64 == 0;
            if (writeImage || display)
            {
                ulong np = (ulong)(iter + 1) * (ulong)photonsPerIteration;
                Image rgbImage = new(PixelFormat.Float, new Point2i(pixelBounds.Diagonal()), ["R", "G", "B"]);

                ParallelFor2D(pixelBounds, (Bounds2i tileBounds) =>
                {
                    Span<Float> rgbVals = stackalloc Float[3];
                    foreach (Point2i pPixel in tileBounds)
                    {
                        // Compute radiance _L_ for SPPM pixel _pPixel_
                        ref readonly SPPMPixel pixel = ref pixels[(pPixel.x - xMin) + xRes * (pPixel.y - yMin)];
                        RGB L = pixel.Radiance(it + 1, np);

                        Point2i pImage = new(pPixel - pixelBounds.pMin);
                        rgbVals[0] = L.r;
                        rgbVals[1] = L.g;
                        rgbVals[2] = L.b;
                        rgbImage.SetChannels(pImage, rgbVals);
                    }
                });

                if (writeImage)
                {
                    ImageMetadata metadata = new()
                    {
                        renderTimeSeconds = (float)progress.ElapsedSeconds(),
                        samplesPerPixel = iter + 1,
                        pixelBounds = pixelBounds,
                        fullResolution = camera.GetFilm().FullResolution(),
                        colorSpace = colorSpace
                    };
                    camera.InitMetadata(metadata);
                    rgbImage.Write(camera.GetFilm().GetFilename(), metadata, final: iter + 1 == nIterations);
                }
                if (display)
                    Volatile.Write(ref preview, rgbImage);

                // Write SPPM radius image, if requested
                if (writeImage && Environment.GetEnvironmentVariable("SPPM_RADIUS") != null)
                {
                    Image rimg = new(PixelFormat.Float, new Point2i(pixelBounds.Diagonal()), ["Radius"]);
                    Float minrad = Infinity, maxrad = 0;
                    for (int i = 0; i < nPixels; ++i)
                    {
                        minrad = FMath.Min(minrad, pixels[i].radius);
                        maxrad = FMath.Max(maxrad, pixels[i].radius);
                    }
                    Console.Error.Write(FormattableString.Invariant(
                        $"iterations: {iter + 1} ({progress.ElapsedSeconds():F2} s) radius range: {minrad:F6} - {maxrad:F6}\n"));
                    foreach (Point2i pPixel in pixelBounds)
                    {
                        ref readonly SPPMPixel p = ref pixels[(pPixel.x - xMin) + xRes * (pPixel.y - yMin)];
                        Float v = minrad == maxrad ? 1 : 1 - (p.radius - minrad) / (maxrad - minrad);
                        Point2i pImage = new(pPixel - pixelBounds.pMin);
                        rimg.SetChannel(pImage, 0, v);
                    }
                    ImageMetadata rmetadata = new()
                    {
                        pixelBounds = pixelBounds,
                        fullResolution = camera.GetFilm().FullResolution()
                    };
                    rimg.Write("sppm_radius.png", rmetadata, final: iter + 1 == nIterations);
                }
            }
        }
        progress.Done();
        DisconnectFromDisplayServer();
    }

    private SampledSpectrum SampleLd(in SurfaceInteraction intr, in BSDF bsdf, ref SampledWavelengths lambda,
                                     Sampler sampler, LightSampler lightSampler)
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
            if (!f || !Unoccluded(in intr, in ls.pLight))
                return new SampledSpectrum();
            return ls.L * f / p_l;
        }
        else if (bsdf.HasCheapFusedPdf)
        {
            SampledSpectrum f = bsdf.f_and_pdf(wo, wi, out Float p_b) * absDot;
            if (!f || !Unoccluded(in intr, in ls.pLight))
                return new SampledSpectrum();
            Float w_l = PowerHeuristic(1, p_l, 1, p_b);
            return w_l * ls.L * f / p_l;
        }
        else
        {
            SampledSpectrum f = bsdf.f(wo, wi) * absDot;
            if (!f || !Unoccluded(in intr, in ls.pLight))
                return new SampledSpectrum();
            Float p_b = bsdf.PDF(wo, wi);
            Float w_l = PowerHeuristic(1, p_l, 1, p_b);
            return w_l * ls.L * f / p_l;
        }
    }

    public override string ToString() =>
        $"[ SPPMIntegrator camera: {camera} initialSearchRadius: {FloatToString(initialSearchRadius)} " +
        $"maxDepth: {maxDepth} photonsPerIteration: {photonsPerIteration} colorSpace: {colorSpace} " +
        "digitPermutations: (elided) ]";

    public static SPPMIntegrator Create(ParameterDictionary parameters, RGBColorSpace colorSpace, Camera camera,
                                        Sampler sampler, Primitive? aggregate, List<Light> lights, FileLoc? loc)
    {
        int maxDepth = parameters.GetOneInt("maxdepth", 5);
        int photonsPerIter = parameters.GetOneInt("photonsperiteration", -1);
        Float radius = parameters.GetOneFloat("radius", 1f);
        if (!(radius > 0) || !Float.IsFinite(radius))
            ErrorExit(loc, $"SPPM radius must be finite and positive (got {FloatToString(radius)}).");
        int seed = parameters.GetOneInt("seed", Options.seed);
        return new SPPMIntegrator(camera, sampler, aggregate, lights, photonsPerIter, maxDepth, radius, seed,
                                  colorSpace);
    }
}
