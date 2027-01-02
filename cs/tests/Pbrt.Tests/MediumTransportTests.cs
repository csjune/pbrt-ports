// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class MediumTransportTests
{
    private static readonly Float Tiny = FMath.ScaleB((Float)1, sizeof(Float) == 4 ? -80 : -560);
    private static readonly SampledWavelengths Lambda = SampledWavelengths.SampleUniform(.5f);
    private static readonly Material Diffuse = new DiffuseMaterial(new SpectrumConstantTexture(new ConstantSpectrum(1)),
                                                                   null, null);

    private static HomogeneousMedium Fog(Float scale) =>
        new(new ConstantSpectrum(1), new ConstantSpectrum(0), scale, new ConstantSpectrum(0), 0, 0);

    [Fact]
    public void ShadowBoundaryAndFreeFlightUsePhysicalLength()
    {
        foreach (Float distance in new[] { Tiny, 1, 1 / Tiny })
        {
            Ray ray = new(default, new Vector3f(0, distance, 0), .625f, Fog(128 / distance));
            Assert.Equal(.5f, ShadowBoundaryParameter(ray, ray.At(.5f)));
            Assert.Equal(0, ShadowBoundaryParameter(ray, ray.o));
            Ray normalized = ray;
            Float t = .5f;
            NormalizeMajorantRay(ref normalized, ref t);
            Assert.Equal(distance / 2, t);
            Assert.Equal(new Vector3f(0, 1, 0), normalized.d);

            // Optical depth 64 up to a transparent boundary: every
            // representable distance sample terminates before reaching it.
            ShadowRayWorkItem shadow = new()
            {
                ray = ray, tMax = 1, lambda = Lambda, Ld = new(1), r_u = new(1)
            };
            PixelSampleState pixels = new(1);
            int escaped = 0;
            TraceTransmittance(shadow, pixels,
                (r, _) => new TransmittanceTraceResult(true, r.At(.5f), null),
                p => { ++escaped; return new Ray(p, default); });
            Assert.Equal(0, escaped);
            Assert.Equal(default, pixels.L[0]);
        }
        Ray zero = new(default, default);
        Float limit = Infinity;
        NormalizeMajorantRay(ref zero, ref limit);
        Assert.Equal(0, limit);
        Assert.Equal(default, zero.d);
    }

    [Fact]
    public void ShortOpaqueSegmentBlocksTransmittance()
    {
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2],
            [new Point3f(-1, 2 * Tiny, -1), new Point3f(1, 2 * Tiny, -1), new Point3f(0, 2 * Tiny, 1)],
            null, null, null, null);
        SimplePrimitive face = new(new Triangle(mesh, 0, 0), Diffuse);
        VisibilityIntegrator integrator = new(new BVHAggregate([face]));
        Ray ray = new(default, new Vector3f(0, Tiny, 0));
        Assert.True(face.IntersectP(ray, 4));
        var hit = integrator.Intersect(ray, 4)!.Value;
        Assert.Equal(2, hit.tHit);
        Assert.Equal(2 * Tiny, hit.intr.p().y);
        Interaction a = new(ray.o, 0, (Medium?)null), b = new(ray.At(4), 0, (Medium?)null);
        Assert.False(integrator.Unoccluded(a, b));
        Assert.Equal(0, integrator.Tr(a, b, Lambda, null!)[0]);
        Assert.Equal(1, integrator.Tr(a, a, Lambda, null!)[0]);
        Assert.Equal(1, integrator.Tr(a, new Interaction(ray.At(1), 0, (Medium?)null), Lambda, null!)[0]);
    }

    [Fact]
    public void ShadowSegmentOffsetsBothEndpointsAndChoosesTheDepartureMedium()
    {
        Medium inside = Fog(1), outside = Fog(2);
        Point3fi origin = new(new Interval(1), new Interval(2), new Interval(-.125f, .125f));
        SurfaceInteraction surface = new(origin, new Point2f(.25f, .75f), new Vector3f(0, 0, 1),
            new Vector3f(1, 0, 0), new Vector3f(0, 1, 0), default, default, .625f, false, 17)
        {
            mediumInterface = new MediumInterface(inside, outside)
        };
        Interaction start = surface;
        Assert.True(surface.IsSurfaceInteraction());
        Assert.True(start.IsSurfaceInteraction());
        Assert.Equal(17, surface.faceIndex);
        foreach (int sign in new[] { -1, 1 })
        {
            Float z = 4 * sign;
            Point3fi target = new(new Interval(1), new Interval(2), new Interval(z - .25f, z + .25f));
            Interaction end = new(target, new Normal3f(0, 0, -sign), .125f);
            Point3f expected = new(1, 2, sign * NextFloatUp((Float).125f));
            Assert.Equal(expected, start.OffsetRayOrigin(end.p()));
            Assert.Equal(expected, surface.OffsetRayOrigin(end.p()));
            foreach (Ray ray in new[] { start.SpawnRayTo(end), surface.SpawnRayTo(end) })
            {
                Assert.Equal(expected, ray.o);
                Assert.Equal(end.OffsetRayOrigin(expected) - expected, ray.d);
                Assert.InRange(sign * ray.At(1).z, 3.74f, 3.75f);
                Assert.Equal(.625f, ray.time);
                Assert.Same(sign < 0 ? inside : outside, ray.medium);
            }
        }
    }

    [Fact]
    public void ScatteringInOneMediumDoesNotOffsetOrChangeIt()
    {
        Medium fog = Fog(1);
        Vector3f wo = new(0, 0, 1);
        Point3f p = new(1, -2, 3);
        MediumInteraction mi = new(p, wo, .5f, fog, null);
        Assert.Equal(p, mi.p());
        foreach (Interaction scattering in new Interaction[] { mi, new(p, wo, .5f, fog) })
        {
            Assert.True(scattering.IsMediumInteraction());
            Assert.Same(fog, scattering.GetMedium());
            Ray ray = scattering.SpawnRayTo(new Point3f(1, -2, -1));
            Assert.Equal(p, ray.o);
            Assert.Equal(new Vector3f(0, 0, -4), ray.d);
            Assert.Same(fog, ray.medium);
            Assert.Equal(.5f, ray.time);
        }
        SurfaceInteraction boundary = new() { n = new(0, 0, 1), mediumInterface = new MediumInterface(fog, fog) };
        Assert.Same(fog, boundary.GetMedium());
        Assert.Same(fog, ((Interaction)boundary).GetMedium());
    }

    [Fact]
    public void MediumInterfacePreservesTimeAndSelectsTheOutgoingMedium()
    {
        Medium inside = Fog(1), outside = Fog(2);
        MediumSampleWorkItem item = new()
        {
            pi = new Point3f(0, 0, 2), n = new Normal3f(0, 0, 1),
            mediumInterface = new MediumInterface(inside, outside)
        };
        foreach (int sign in new[] { -1, 1 })
        {
            item.ray = new Ray(default, new Vector3f(0, 0, sign), .625f, sign < 0 ? outside : inside);
            Ray next = item.SpawnInterfaceRay();
            Assert.Equal(.625f, next.time);
            Assert.Equal(item.ray.d, next.d);
            Assert.Same(sign < 0 ? inside : outside, next.medium);
        }
    }

    [Fact]
    public void SubsurfaceProbeAndExitRaysShareTheShutterTime()
    {
        Transform id = new();
        SimplePrimitive sphere = new(new Sphere(id, id, false, 1, -1, 1, 360), Diffuse);
        var moved = new AnimatedPrimitive(sphere, new AnimatedTransform(Translate(new Vector3f(8, 0, 0)), 0, id, .25f));
        Point3f start = new(.25f, 0, -2), end = new(.25f, 0, 2);
        Assert.Equal(0, SampleSubsurfaceProbe(moved, start, end, 0, Diffuse, out _));
        Assert.Equal(.5f, SampleSubsurfaceProbe(moved, start, end, .625f, Diffuse, out var hit));
        Vector3f wo = new(hit.ns);
        SurfaceInteraction exit = VolPathIntegrator.SubsurfaceExit(hit, wo, .625f);
        Assert.Equal(wo, exit.wo);
        Assert.Equal(.625f, exit.SpawnRay(wo).time);
        Assert.Equal(.625f, exit.SpawnRayTo(end).time);
    }

    [Fact]
    public void SubsurfaceWithoutMediaMatchesGeneralVolumePath()
    {
        // A smooth dielectric entry and a single planar exit. Only a
        // transmitted path through the BSSRDF can see the point light.
        Transform id = new();
        FloatConstantTexture smooth = new(0);
        SubsurfaceMaterial material = new(1, new SpectrumConstantTexture(new ConstantSpectrum(1)),
            new SpectrumConstantTexture(new PiecewiseLinearSpectrum([360, 830], [2, 8])),
            null, null, 0, 1.33f, smooth, smooth, null, null, false);
        SimplePrimitive plane = new(new Disk(id, id, true, 2, 8, 0, 360), material);
        SimplePrimitive boundary = new(new Disk(id, id, true, 1, 8, 0, 360), null);
        Point2i res = new(4, 4);
        FilmBaseParameters fp = new(res, new Bounds2i(default, res), new BoxFilter(new Vector2f(.5f, .5f)),
                                    1, PixelSensor.CreateDefault(), "subsurface.exr");
        CameraBaseParameters settings = new() { cameraTransform = new(), film = new RGBFilm(fp, RGBColorSpace.sRGB) };
        OrthographicCamera camera = new(settings, new Bounds2f(new(-1, -1), new(1, 1)), 0, 10);
        RayDifferential ray = new(new Point3f(.25f, 0, 0), new Vector3f(0, 0, 1), .625f);

        SampledSpectrum Trace(bool general, bool withBoundary, bool indirect)
        {
            // Select transmission and project the probe along the normal.
            // The final value is a sentinel after the exit and roulette draws.
            var sampler = DebugMLTSampler.Create([
                ".5", ".5", ".5", ".75", ".25", "0", ".25",
                ".5", ".5", ".5", ".5", ".5", ".5", ".75", ".125"
            ], 1);
            Light light = indirect ? new UniformInfiniteLight(id, new ConstantSpectrum(1), 1)
                                   : new PointLight(id, default, new ConstantSpectrum(1), 1);
            BVHAggregate bvh = new(withBoundary ? [plane, boundary] : [plane]);
            VolPathIntegrator integrator = new(1, camera, sampler, bvh, [light], "uniform", regularize: withBoundary);
            integrator.SetSceneFlags(hasMedia: general, hasInterface: withBoundary, hasSubsurface: true);
            SampledWavelengths lambda = Lambda;
            VisibleSurface visible = default;
            SampledSpectrum L = integrator.Li(ray, ref lambda, sampler, true, ref visible);
            Assert.True(visible.set);
            Assert.Equal(ray.At(2), visible.p);
            Assert.Equal(ray.time, visible.time);
            Assert.Equal(.125f, sampler.Get1D());
            return L;
        }

        foreach (bool indirect in new[] { false, true })
        {
            SampledSpectrum reference = Trace(true, false, indirect);
            Assert.NotEqual(reference[0], reference[1]);
            foreach (bool withBoundary in new[] { false, true })
            {
                SampledSpectrum actual = Trace(false, withBoundary, indirect);
                for (int i = 0; i < NSpectrumSamples; ++i)
                {
                    Assert.True(Float.IsFinite(actual[i]) && actual[i] > 0);
                    Assert.InRange(FMath.Abs(actual[i] / reference[i] - 1), 0, 32 * MachineEpsilon);
                }
            }
        }
    }

    [Fact]
    public void HenyeyGreensteinSamplingMatch()
    {
        RNG rng = new();
        for (Float g = -.75f; g <= .75f; g += .25f)
        {
            HGPhaseFunction phase = new(g);
            for (int i = 0; i < 100; ++i)
            {
                Vector3f wo = SampleUniformSphere(new Point2f(rng.Uniform<Float>(), rng.Uniform<Float>()));
                Point2f u = new(rng.Uniform<Float>(), rng.Uniform<Float>());
                var ps = phase.Sample_p(wo, u)!.Value;
                Assert.Equal(ps.p, ps.pdf);
                Assert.Equal(phase.p(wo, ps.wi), phase.PDF(wo, ps.wi));
                Assert.InRange(FMath.Abs(ps.p - phase.p(wo, ps.wi)), 0, 1e-4f);
            }
        }
    }

    [Theory]
    [InlineData(.95f)]
    [InlineData(-.95f)]
    public void HenyeyGreensteinSamplingOrientation(float g)
    {
        HGPhaseFunction phase = new(g);
        int aligned = 0;
        foreach (Point2f u in Uniform2D(100))
            if (phase.Sample_p(new Vector3f(-1, 0, 0), u)!.Value.wi.x * g > 0)
                ++aligned;
        Assert.True(aligned >= 10 * (100 - aligned));
    }

    [Fact]
    public void HenyeyGreensteinNormalizationAndMeanCosine()
    {
        RNG rng = new();
        const int side = 64, count = side * side;
        for (Float g = -.75f; g <= .75f; g += .25f)
        {
            HGPhaseFunction phase = new(g);
            Vector3f wo = SampleUniformSphere(new Point2f(rng.Uniform<Float>(), rng.Uniform<Float>()));
            Float sum = 0, moment = 0;
            foreach (Point2f u in Stratified2D(side, side))
            {
                Vector3f wi = SampleUniformSphere(u);
                Float p = phase.p(wo, wi);
                sum += p;
                // Both directions point away from the scattering event.
                moment += p * -Dot(wo, wi);
            }
            Assert.InRange(FMath.Abs(sum / count - UniformSpherePDF()), 0, 1e-3f);
            Assert.InRange(FMath.Abs(moment / (count * UniformSpherePDF()) - g), 0, .01f);
        }
    }

    [Fact]
    public void MediumRngUsesPathIdentityAndSkipsVacuum()
    {
        Ray ray = new(new Point3f(1, 2, 3), new Vector3f(4, 5, 6), .5f, Fog(1));
        Point2i pixel = new(7, 11);
        const int index = 13, depth = 2;
        ulong offset = Hash(ray.d) ^ Hash(pixel, index, depth, Options.seed);
        RNG path = new(Hash(ray.o, (Float)17), offset), shadow = new(Hash(ray.o), offset);
        foreach (int slot in new[] { 0, 41 })
        {
            RNG expected = path;
            RNG medium = WavefrontPathIntegrator.MediumRng(ray, 17, pixel, index, depth);
            Assert.Equal(expected.Uniform<ulong>(), medium.Uniform<ulong>());
            ShadowRayWorkItem sr = new() { ray = ray, pixelIndex = slot, depth = depth };
            expected = shadow;
            RNG connection = WavefrontPathIntegrator.ShadowRng(sr, pixel, index);
            Assert.Equal(expected.Uniform<ulong>(), connection.Uniform<ulong>());
        }

        VisibilityIntegrator integrator = new(null);
        Interaction a = new(default, ray.time, (Medium?)null), b = new(ray.o, ray.time, (Medium?)null);
        var sampler = DebugMLTSampler.Create(["0.01", "0.02", "0.125", "0.04", "0.05", "0.25", "0.07", "0.08", "0.5"], 3);
        sampler.StartStream(2);
        Assert.Equal(1, integrator.Tr(a, b, Lambda, sampler)[0]);
        a.medium = ray.medium;
        _ = integrator.Tr(a, b, Lambda, sampler);
        Assert.Equal(.5f, sampler.Get1D());
    }

    [Fact]
    public void WavefrontSamplerRestartsAtScatteringDepth()
    {
        Point2i res = new(32, 16), pixel = new(7, 13);
        foreach (Sampler sampler in new Sampler[] {
            new IndependentSampler(16, 11), new StratifiedSampler(4, 4, true, 11),
            new SobolSampler(16, res, RandomizeStrategy.FastOwen, 11),
            new HaltonSampler(16, res, RandomizeStrategy.PermuteDigits, 11) })
        foreach (bool subsurface in new[] { false, true })
        foreach (int depth in new[] { 0, 2, 1 })
        {
            int offset = 6 + depth * (subsurface ? 10 : 7);
            Sampler reference = sampler.Clone();
            reference.StartPixelSample(pixel, 5, offset);
            var rs = RaySamples.Draw(sampler, pixel, 5, depth, subsurface);
            Assert.Equal(reference.Get1D(), rs.direct.uc);
            Assert.Equal(reference.Get2D(), rs.direct.u);
            Assert.Equal(reference.Get1D(), rs.indirect.uc);
            Assert.Equal(reference.Get2D(), rs.indirect.u);
            Assert.Equal(reference.Get1D(), rs.indirect.rr);
            Assert.Equal(subsurface, rs.haveSubsurface);
            if (subsurface)
            {
                Assert.Equal(reference.Get1D(), rs.subsurface.uc);
                Assert.Equal(reference.Get2D(), rs.subsurface.u);
            }
            Assert.Equal(reference.Get1D(), sampler.Get1D());
            Assert.Equal(rs, RaySamples.Draw(sampler, pixel, 5, depth, subsurface, sameSample: true));
        }
    }

    private sealed class VisibilityIntegrator(Primitive? primitive) : Integrator(primitive, [])
    {
        public override void Render() => throw new NotSupportedException();
        public override string ToString() => nameof(VisibilityIntegrator);
    }

    [Fact]
    public void NanoVdbLeafFacesMatchSeparateRounding()
    {
        NanoVDBFloatGrid grid = new(NanoVDBTests.MakeGrid("density"));
        NanoVDBFastAccessor acc = grid.CreateFastAccessor();
        static float Blend(float a, float b, float w) => a + w * (b - a);
        for (int mask = 0; mask < 8; ++mask)
        for (int i = 0; i < 8; ++i)
        {
            int x = (mask & 1) != 0 ? 7 : i, y = (mask & 2) != 0 ? 7 : 7 - i, z = (mask & 4) != 0 ? 7 : i / 2;
            float px = x + .3187f, py = y + .4639f, pz = z + .6191f;
            float AlongZ(int a, int b) => Blend(grid.GetValue(a, b, z), grid.GetValue(a, b, z + 1), pz - z);
            float AlongY(int a) => Blend(AlongZ(a, y), AlongZ(a, y + 1), py - y);
            float expected = Blend(AlongY(x), AlongY(x + 1), px - x);
            Assert.Equal(expected, grid.SampleTrilinear((px, py, pz)));
            Assert.Equal(expected, acc.SampleTrilinearFast(px, py, pz));
        }
    }

    [Fact]
    public void NanoVdbRatioTrackingConsumesCornerDrawsAndPreservesSpectralWeights()
    {
        NanoVDBMedium volume = new(new Transform(), new ConstantSpectrum(.25f), new ConstantSpectrum(.75f),
            1, 0, new NanoVDBGridHandle(NanoVDBTests.MakeGrid("density")), null, 0, 0, 1);
        NanoVDBFastAccessor acc = default;
        bool corner = false, roulette = false;
        foreach (Float scale in new[] { Tiny, 1, 1 / Tiny })
        {
            Ray ray = new(new Point3f(1.25f, .25f, .25f), new Vector3f(scale, scale, scale), .625f, volume);
            Float limit = 8 / scale;
            Ray unit = ray;
            Float length = limit;
            NormalizeMajorantRay(ref unit, ref length);
            var steps = volume.SampleRay(unit, length, Lambda);
            while (steps.Next() is RayMajorantSegment seg)
                corner |= seg.tMin == seg.tMax && seg.sigma_maj[0] > 0;

            for (int i = 0; i < 16; ++i)
            {
                RNG rng = new((ulong)i, 19), expected = rng;
                SampledSpectrum T = new([.75f, 1, 2, 4]), ru = new([1, .5f, 2, 3]), rl = new([1, 2, 3, 5]);
                SampledSpectrum refT = T, refRu = ru, refRl = rl;
                SampledSpectrum tail = SampleT_maj(ray, limit, expected.Uniform<Float>(), ref expected, Lambda,
                    (Point3f p, in MediumProperties mp, SampledSpectrum maj, SampledSpectrum tr, ref RNG stream) =>
                    {
                        var sigmaN = ClampZero(maj - mp.sigma_a - mp.sigma_s);
                        Float pdf = tr[0] * maj[0];
                        refT *= tr * sigmaN / pdf;
                        refRu *= tr * sigmaN / pdf;
                        refRl *= tr * maj / pdf;
                        if ((refT / (refRl + refRu).Average()).MaxComponentValue() < .05f)
                        {
                            roulette = true;
                            if (stream.Uniform<Float>() < .75f)
                                refT = default;
                            else
                                refT /= .25f;
                        }
                        return refT.IsNonZero();
                    });
                Assert.True(tail[0] > 0);
                volume.RatioTrackAchromaticLd(ray, limit, ref rng, ref acc, ref T, ref rl, ref ru);
                Assert.Equal(refT, T);
                Assert.Equal(refRu, ru);
                Assert.Equal(refRl, rl);
                Assert.Equal(0, rng - expected);
            }
        }
        Assert.True(corner);
        Assert.True(roulette);
    }

    [Fact]
    public void MajorantGridStridesAndSingleSegmentLifetime()
    {
        MajorantGrid grid = new(new Bounds3f(default, new Point3f(2, 3, 5)), new Point3i(2, 3, 5));
        for (int i = 0; i < grid.voxels.Length; ++i)
            grid.voxels[i] = i + 1;
        Assert.Equal(1, grid.Lookup(0, 0, 0));
        Assert.Equal(2, grid.Lookup(1, 0, 0));
        Assert.Equal(3, grid.Lookup(0, 1, 0));
        Assert.Equal(7, grid.Lookup(0, 0, 1));
        Assert.Equal(30, grid.Lookup(1, 2, 4));
        grid.Set(0, 1, 3, 41);
        Assert.Equal(41, grid.voxels[20]);
        HomogeneousMajorantIterator empty = new();
        Assert.Null(empty.Next());
        SampledSpectrum density = new([1, 3, 5, 7]);
        HomogeneousMajorantIterator single = new(.25f, 1.5f, density);
        RayMajorantSegment segment = single.Next()!.Value;
        Assert.Equal(.25f, segment.tMin);
        Assert.Equal(1.5f, segment.tMax);
        Assert.Equal(density, segment.sigma_maj);
        Assert.Null(single.Next());
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void NanoVdbAchromaticOverloadsPreserveTheCollisionAndRandomStream(bool scatter)
    {
        const float density = 64;
        NanoVDBMedium volume = new(new Transform(), new ConstantSpectrum(scatter ? 0 : 1),
            new ConstantSpectrum(scatter ? 1 : 0), 1, .25f,
            new NanoVDBGridHandle(NanoVDBTests.MakeGrid("density", constantLeaf: density)), null, 0, 0, 1);
        Assert.True(volume.IsAchromaticNonEmissive);
        Assert.Equal(.25f, volume.G);
        Assert.Equal(volume.G, volume.Phase.G);
        Ray ray = new(new Point3f(2, 2, 2), new Vector3f(1, 0, 0), 0, volume);
        NanoVDBFastAccessor acc = new(volume.DensityGrid);
        RNG a = new(3, 19), b = a, c = a;
        var outcome = volume.DeltaTrackAchromatic(ray, 1, .5f, ref a, ref acc,
            out Float t, out Point3f p, out Float weight, out Float g);
        Assert.Equal(scatter ? MediumTrackingResult.Scattered : MediumTrackingResult.Absorbed, outcome);
        if (scatter)
        {
            Assert.Equal(SampleExponential(.5f, density), t);
            Assert.Equal(ray.At(t), p);
        }
        Assert.Equal(1, weight);
        Assert.Equal(.25f, g);
        Assert.Equal(outcome, volume.DeltaTrackAchromatic(ray.o, ray.d, 1, .5f, ref b, ref acc,
            out Float tb, out Point3f pb, out Float wb, out Float gb));
        Assert.Equal((t, p, weight, g), (tb, pb, wb, gb));
        SampledSpectrum emission = new(.25f);
        Assert.Equal(outcome, volume.DeltaTrackAchromatic(ray, 1, .5f, ref c, ref acc, Lambda,
            true, new SampledSpectrum(1), 1, ref emission, out Float tc, out Point3f pc,
            out Float wc, out HGPhaseFunction phase));
        Assert.Equal((t, p, weight), (tc, pc, wc));
        Assert.Same(volume.Phase, phase);
        Assert.Equal(new SampledSpectrum(.25f), emission);
        Assert.Equal(0, a - b);
        Assert.Equal(0, a - c);

        // Constant density equals the majorant, so the first event has zero null weight.
        RNG r = new(7, 11), s = r;
        Assert.Equal(0, volume.RatioTrackAchromatic(ray, 1, ref r, ref acc));
        Assert.Equal(0, volume.RatioTrackAchromatic(ray.o, ray.d, 1, ref s, ref acc));
        Assert.Equal(0, r - s);
        SampledSpectrum tr = new(1), rl = new(1), ru = new(1);
        volume.RatioTrackAchromaticLd(ray.o, ray.d, 1, ref r, ref acc, ref tr, ref rl, ref ru);
        Assert.Equal(default(SampledSpectrum), tr);
        Assert.Equal(default(SampledSpectrum), ru);
        Assert.Equal(new SampledSpectrum(1), rl);

        // A ray parallel to and outside the box never takes a collision.
        Ray miss = new(new Point3f(2, -1, 2), ray.d);
        Assert.Equal(1, volume.RatioTrackAchromatic(miss, 1, ref r, ref acc));
        RNG start = r;
        Assert.Equal(MediumTrackingResult.Escaped, volume.DeltaTrackAchromatic(miss, 1, .5f, ref r, ref acc,
            out _, out _, out _, out _));
        Assert.Equal(0, r - start);
    }

    [Fact]
    public void NanoVdbNoPhantomNullScatterAtMajorant()
    {
        // A rounded reciprocal makes the scatter probability one ULP too
        // small for these densities. At the majorant it must be exactly one.
        float density = sizeof(Float) == 4 ? 41 : 49;
        Assert.Equal(OneMinusEpsilon, density * ((Float)1 / density));
        NanoVDBMedium volume = new(new Transform(), new ConstantSpectrum(0), new ConstantSpectrum(1),
            1, 0, new NanoVDBGridHandle(NanoVDBTests.MakeGrid("density", constantLeaf: density)), null, 0, 0, 1);
        Ray ray = new(new Point3f(2, 2, 2), new Vector3f(1, 0, 0), 0, volume);
        foreach (bool wavefront in new[] { false, true })
        {
            RNG rng = new(0, 0xadf2bdec1e6a2b31UL), check = rng;
            Assert.Equal(OneMinusEpsilon, check.Uniform<Float>());
            // Volpath draws the next distance before it chooses the event.
            int draws = sizeof(Float) / sizeof(uint);
            if (!wavefront)
                rng.Advance(-draws);
            RNG start = rng;
            NanoVDBFastAccessor acc = default;
            SampledSpectrum one = new(1), rl = one, L = default;
            var result = volume.DeltaTrackAchromatic(ray, 1, .5f, ref rng, ref acc, Lambda,
                wavefront, false, one, one, ref rl, ref L, out Float t, out Point3f p, out long events);
            Assert.Equal(MediumTrackingResult.Scattered, result);
            Assert.Equal(1, events);
            Assert.Equal(2 * draws, rng - start);
            Assert.Equal(one, rl);
            Assert.Equal(SampleExponential(.5f, density), t);
            Assert.Equal(ray.At(t), p);
        }
    }

    [Fact]
    public void NanoVdbTrackingMatchesSpectralEventsAndStream()
    {
        Transform transform = Translate(new Vector3f(100.3f, -50.7f, 25.1f)) * RotateY(17);
        NanoVDBMedium volume = new(transform, new ConstantSpectrum(.25f), new ConstantSpectrum(.75f),
            1, 0, new NanoVDBGridHandle(NanoVDBTests.MakeGrid("density")),
            new NanoVDBGridHandle(NanoVDBTests.MakeGrid("temperature", valueOffset: 1800)), 1, 0, 1);
        Assert.True(volume.IsAchromatic);
        NanoVDBFastAccessor acc = default;
        HashSet<MediumTrackingResult> modes = [];
        foreach (Ray local in new Ray[] {
            new(new Point3f(-1, -2, -2), new Vector3f(1, 1, 1)),
            new(new Point3f(1.25f, .65f, 2.75f), new Vector3f(.73f, .47f, -.27f)),
            new(new Point3f(4.4f, 1.85f, 1.75f), new Vector3f(-1, .1f, .2f)),
            new(new Point3f(-1, -1, -1), new Vector3f(-1, 0, 0)) })
        {
            Ray ray = new(transform.Apply(local.o), transform.Apply(local.d), .625f, volume);
            foreach (bool wavefront in new[] { false, true })
            for (int i = 0; i < 16; ++i)
            {
                RNG rng = new((ulong)i, 19), expected = rng;
                SampledSpectrum beta = new([.75f, 1, 2, 4]), ru = new([1, .5f, 2, 3]), rl = new([1, 2, 3, 5]);
                SampledSpectrum referenceRl = rl, L = default, referenceL = default;
                Point3f expectedPoint = default;
                long expectedEvents = 0;
                MediumTrackingResult expectedMode = MediumTrackingResult.Escaped;
                Float uMode = wavefront ? expected.Uniform<Float>() : 0;
                SampleT_maj(ray, 8, .95f, ref expected, Lambda,
                    (Point3f p, in MediumProperties mp, SampledSpectrum maj, SampledSpectrum tr, ref RNG stream) =>
                    {
                        ++expectedEvents;
                        var exact = volume.SamplePoint(p, Lambda);
                        Assert.Equal(exact.sigma_s, mp.sigma_s);
                        Assert.Equal(exact.Le, mp.Le);
                        Float pdf = maj[0] * tr[0];
                        SampledSpectrum re = ru * maj * tr / pdf;
                        referenceL += wavefront ? beta * mp.sigma_a * tr * mp.Le / (pdf * re.Average())
                                                 : (beta * tr / pdf) * mp.sigma_a * mp.Le / re.Average();
                        Float a = mp.sigma_a[0] / maj[0], s = mp.sigma_s[0] / maj[0];
                        if (!wavefront)
                            uMode = stream.Uniform<Float>();
                        int mode = SampleDiscrete([a, s, FMath.Max(0, 1 - a - s)], uMode);
                        if (mode < 2)
                        {
                            expectedMode = mode == 0 ? MediumTrackingResult.Absorbed : MediumTrackingResult.Scattered;
                            if (mode == 1)
                                expectedPoint = p;
                            return false;
                        }
                        var sigmaN = ClampZero(maj - mp.sigma_a - mp.sigma_s);
                        referenceRl *= tr * maj / (tr[0] * sigmaN[0]);
                        if (wavefront)
                            uMode = stream.Uniform<Float>();
                        return true;
                    });
                var result = volume.DeltaTrackAchromatic(ray, 8, .95f, ref rng, ref acc, Lambda, wavefront, true,
                    beta, ru, ref rl, ref L, out _, out Point3f point, out long events);
                modes.Add(result);
                Assert.Equal(expectedMode, result);
                Assert.Equal(expectedEvents, events);
                Assert.Equal(expectedPoint, point);
                Assert.Equal(referenceRl, rl);
                Assert.Equal(referenceL, L);
                Assert.Equal(0, rng - expected);
            }
        }
        Assert.Equal(3, modes.Count);
    }
}
