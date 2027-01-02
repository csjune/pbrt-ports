// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/lightsamplers_test.cpp, plus a check of
// LightSampler.Create().

namespace Pbrt.Tests;

[Collection("Options")]
public class LightSamplersTests
{
    [Fact]
    public void SpotConeUnionPreservesSamplingOrder()
    {
        // Joining upper buckets in reverse order changes which side of
        // the root is sampled first, even when the per-light PMFs agree.
        static Light Spot(Float x, Float y, Float z, int rx, int ry) =>
            new SpotLight(Translate(new Vector3f(x, y, z)) * RotateX(rx) * RotateY(ry),
                          default, new ConstantSpectrum(1), 1, 80, 65);
        Light[] lights = [Spot(0, 0, -.25f, 16, 31), Spot(.5f, 0, -1.5f, 39, 44),
                          Spot(1, 0, -1, -28, -43), Spot(1.5f, 0, -.5f, -5, -30),
                          Spot(0, .25f, 0, 18, -17)];
        BVHLightSampler sampler = new(lights);
        LightSampleContext ctx = new(new Point3fi(new Point3f(.75f, .5f, 2)), default, default);
        // v4, in ascending order of the sample coordinate.
        int[] order = [0, 4, 1, 3, 2];
        Float[] pmf =
#if PBRT_FLOAT_AS_DOUBLE
            [.23931015945278447, .30398858786575184, .11095002076218148, .1966295185000283, .1491217134192539];
#else
            [.23931015f, .30398858f, .11095001f, .1966295f, .1491217f];
#endif
        Float cdf = 0;
        for (int i = 0; i < order.Length; ++i)
        {
            Light light = lights[order[i]];
            Assert.True(sampler.TrySample(ctx, cdf + pmf[i] / 2, out SampledLight sample));
            Assert.Same(light, sample.light);
            Assert.Equal(pmf[i], sample.p);
            Assert.Equal(pmf[i], sampler.PMF(ctx, light));
            cdf += pmf[i];
        }
        Assert.True(FMath.Abs(1 - cdf) < 1e-6f);
    }

    [Fact]
    public void TiedChildrenAfterPartition()
    {
        // The first partition moves the two coincident lights to the left.
        // Their new order must survive the midpoint split of that subtree.
        static Light Point(Float x) =>
            new PointLight(Translate(new Vector3f(x, x, 0)), default, new ConstantSpectrum(1), 1);
        Light[] lights = [Point(2), Point(2.125f), Point(-2), Point(-2)];
        BVHLightSampler sampler = new(lights);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 4)), default, default);
        Float cdf = 0;
        foreach (int i in new[] { 3, 2, 1, 0 })
        {
            Float pmf = sampler.PMF(ctx, lights[i]);
            Assert.True(pmf > 0);
            Assert.True(sampler.TrySample(ctx, cdf + pmf / 2, out SampledLight sample));
            Assert.Same(lights[i], sample.light);
            Assert.InRange(FMath.Abs(pmf - sample.p), 0, 1e-6f);
            cdf += pmf;
        }
        Assert.InRange(FMath.Abs(cdf - 1), 0, 1e-6f);
    }

    [Fact]
    public void DeepLightTreePreservesRightTurnsBeyondBit31()
    {
        // Geometric spacing isolates the outermost light at each SAH split.
        Light[] lights = new Light[38];
        for (int i = 0; i < lights.Length; ++i)
        {
            Float x = Float.ScaleB(1, 3 * i - 57);
            lights[i] = new PointLight(Translate(new Vector3f(x, x, 0)), default, new ConstantSpectrum(1), i + 1);
        }
        BVHLightSampler sampler = new(lights);
        Assert.True(sampler.MaxDepth >= 33, $"depth {sampler.MaxDepth}");
        Interaction ctx = new(new Point3f(0, 0, Float.ScaleB(1, 53)), 0, (Medium?)null);
        HashSet<Light> sampled = [];
        for (int i = 0; i < 4096; ++i)
        {
            Assert.True(sampler.TrySample(ctx, (i + (Float)0.5) / 4096, out SampledLight sample));
            Assert.Equal(sample.p, sampler.PMF(ctx, sample.light));
            sampled.Add(sample.light);
        }
        Assert.Contains(lights[1], sampled);
        Assert.Contains(lights[2], sampled);
    }

    [Theory]
    [InlineData(35, 51)]
#if PBRT_FLOAT_AS_DOUBLE
    [InlineData(65, 96)]
#endif
    public void DeepLightTreePmfIntervalsSelectEveryLight(int count, int exponent)
    {
        Light[] lights = new Light[count];
        for (int i = 0; i < lights.Length; ++i)
        {
            Float x = Float.ScaleB(1, 3 * i - exponent);
            lights[i] = new PointLight(Translate(new Vector3f(x, x, 0)), default,
                                       new ConstantSpectrum(1), i == 1 ? 2 : 1);
        }
        BVHLightSampler sampler = new(lights);
        Assert.Equal(count - 1, sampler.MaxDepth);
        Interaction ctx = new(new Point3f(0, 0, Float.ScaleB(1, exponent)), 0, (Medium?)null);
        Float sum = 0;
        foreach (Light light in lights)
        {
            Float pmf = sampler.PMF(ctx, light);
            Assert.True(pmf > 0);
            Assert.True(sampler.TrySample(ctx, sum + pmf / 2, out SampledLight sample));
            Assert.Same(light, sample.light);
            Assert.Equal(pmf, sample.p);
            sum += pmf;
        }
        Assert.InRange(Math.Abs(sum - 1), 0, 1e-5);
    }

    [Fact]
    public void ZeroPowerIsNotInfinite()
    {
        ConstantSpectrum white = new(1);
        PointLight active = new(new Transform(), default, white, 1);
        PointLight black = new(new Transform(), default, white, 0);
        DistantLight sun = new(new Transform(), white, 1);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 2)), default, default);
        BVHLightSampler sampler = new([active, black]);
        Assert.True(sampler.TrySample(ctx, 0.5f, out SampledLight sample));
        Assert.Same(active, sample.light);
        Assert.Equal((Float)1, sample.p);
        Assert.Equal(sample.p, sampler.PMF(ctx, active));
        Assert.Equal((Float)0, sampler.PMF(ctx, black));

        // Distant lights also have no bit trail, but keep their unbounded share.
        BVHLightSampler mixed = new([active, black, sun]);
        Assert.Equal((Float)0.5, mixed.PMF(ctx, active));
        Assert.Equal((Float)0, mixed.PMF(ctx, black));
        Assert.Equal((Float)0.5, mixed.PMF(ctx, sun));
    }

    [Fact]
    public void ContextFreeLightSelectionMatchesItsReportedProbability()
    {
        ConstantSpectrum white = new(1);
        Light[] lights = [new PointLight(new Transform(), default, white, 1),
                          new PointLight(Translate(new Vector3f(2, 0, 0)), default, white, 3)];
        foreach (string name in new[] { "uniform", "bvh", "exhaustive", "power" })
        {
            LightSampler empty = LightSampler.Create(name, []);
            Assert.False(empty.TrySample(.5f, out _));
            Assert.Null(empty.Sample(.5f));
            Assert.Equal(0, empty.PMF(lights[0]));
            LightSampler sampler = LightSampler.Create(name, lights);
            int first = 0;
            for (int i = 0; i < 64; ++i)
            {
                Float u = (i + .5f) / 64;
                Assert.True(sampler.TrySample(u, out var s));
                if (s.light == lights[0])
                    ++first;
                else
                    Assert.Same(lights[1], s.light);
                Assert.Equal(s.p, sampler.PMF(s.light));
                Assert.Same(s.light, sampler.Sample(u)!.Value.light);
            }
            Assert.Equal(name == "power" ? 16 : 32, first);
            Assert.Equal((Float)first / 64, sampler.PMF(lights[0]), 1e-6f);
        }
    }

    [Fact]
    public void InfiniteGroupPMFMatchesSample()
    {
        // Five distant lights and one finite group expose both FP32 rounding
        // and an accidental single-precision reciprocal in FP64.
        ConstantSpectrum white = new(1);
        Light[] lights = new Light[6];
        lights[0] = new PointLight(new Transform(), default, white, 1);
        for (int i = 1; i < lights.Length; ++i)
            lights[i] = new DistantLight(new Transform(), white, 1);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 2)), default, default);
        LightSampler[] samplers = [new BVHLightSampler(lights), new ExhaustiveLightSampler(lights)];
        foreach (LightSampler sampler in samplers)
        {
            Assert.True(sampler.TrySample(ctx, 0.25f, out SampledLight sample));
            Assert.Same(lights[2], sample.light);
            Assert.Equal(((Float)5 / 6) / 5, sample.p);
            Assert.Equal(sample.p, sampler.PMF(ctx, sample.light));
        }
    }

    [Fact]
    public void ExhaustiveZeroImportanceHasZeroPMF()
    {
        ConstantSpectrum white = new(1);
        PointLight black = new(new Transform(), default, white, 0);
        DistantLight sun = new(new Transform(), white, 1);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 2)), default, default);
        ExhaustiveLightSampler empty = new([]);
        Assert.False(empty.TrySample(ctx, 0, out _));
        ExhaustiveLightSampler dark = new([black]);
        Assert.False(dark.TrySample(ctx, 0, out _));
        Assert.Equal((Float)0, dark.PMF(ctx, black));

        ExhaustiveLightSampler mixed = new([black, sun]);
        Assert.False(mixed.TrySample(ctx, 0.75f, out _));
        Assert.Equal((Float)0, mixed.PMF(ctx, black));
        Assert.True(mixed.TrySample(ctx, 0.25f, out SampledLight sample));
        Assert.Equal((Float)0.5, sample.p);
        Assert.Equal(sample.p, mixed.PMF(ctx, sun));
    }

    [Fact]
    public void RejectedRootHasZeroPMF()
    {
        PointLight point = new(new Transform(), default, new ConstantSpectrum(1), 1);
        BVHLightSampler sampler = new([point]);
        Normal3f n = new(0, 0, 1);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 0)), n, n);
        Assert.False(sampler.TrySample(ctx, 0, out _));
        Assert.Equal((Float)0, sampler.PMF(ctx, point));
    }

    [Fact]
    public void CoincidentPointLightsHaveFiniteImportanceAndPmf()
    {
        Light[] lights = [new PointLight(new Transform(), default, new ConstantSpectrum(1), 1),
                          new PointLight(new Transform(), default, new ConstantSpectrum(1), 3)];
        LightBounds lb = lights[0].Bounds()!.Value;
        CompactLightBounds b = new(lb, lb.bounds);
        Assert.True(Float.IsFinite(lb.Importance(default, default)));
        Assert.True(Float.IsFinite(b.Importance(default, default, lb.bounds)));
        var decoded = b.Decode(lb.bounds);
        CompactLightBounds.Importance2(decoded, decoded, default, default, false, out Float a, out Float c);
        Assert.True(Float.IsFinite(a) && a > 0 && a == c);
        BVHLightSampler sampler = new(lights);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 0)), default, default);
        AssertFloatEq(0.25f, sampler.PMF(ctx, lights[0]));
        AssertFloatEq(0.75f, sampler.PMF(ctx, lights[1]));
        foreach (Float u in new Float[] { 0, 0.5f })
        {
            Assert.True(sampler.TrySample(ctx, u, out SampledLight sample));
            Assert.Equal(sample.p, sampler.PMF(ctx, sample.light));
        }
    }

    [Fact]
    public void LargeFiniteImportanceSumDoesNotOverflowPmf()
    {
        Float scale = Float.MaxValue / 32;
        Light[] lights = [new PointLight(new Transform(), default, new ConstantSpectrum(1), scale),
                          new PointLight(new Transform(), default, new ConstantSpectrum(1), scale)];
        BVHLightSampler sampler = new(lights);
        Interaction ctx = new(new Point3f(0, 0, 0.75f), 0, (Medium?)null);
        Assert.True(sampler.TrySample(ctx, 0.75f, out SampledLight sample));
        Assert.Equal((Float)0.5, sample.p);
        Assert.Equal(sample.p, sampler.PMF(ctx, sample.light));
    }

    // gtest's EXPECT_FLOAT_EQ: within 4 ULPs.
    private static void AssertFloatEq(Float expected, Float actual) =>
        Assert.True(Math.Abs(BitConverter.SingleToInt32Bits((float)expected) - BitConverter.SingleToInt32Bits((float)actual)) <= 4,
                    $"{expected} != {actual}");

    [Fact]
    public void BVHLightSampling_OneSpot()
    {
        Transform id = new();
        ConstantSpectrum one = new(1f);
        Light[] lights = [new SpotLight(id, new MediumInterface(), one, 1f /* scale */, 45f /* total width */,
                                        44f /* falloff start */)];
        BVHLightSampler distrib = new(lights);

        RNG rng = new();
        for (int i = 0; i < 100; ++i)
        {
            // Random point in [-5, 5]
            Point3f p = new(Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                            Lerp(rng.Uniform<Float>(), -5, 5));

            // Avoid possibly ambiguous cases right at the edge.
            Float angle = Degrees(FMath.Acos(Normalize(new Vector3f(p)).z));
            if (44.75f < angle && angle < 45.25f)
            {
                --i;
                continue;
            }

            Interaction intr = new(p, 0f, (Medium?)null);
            Point2f u = new(rng.Uniform<Float>(), rng.Uniform<Float>());
            SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
            LightLiSample? ls = lights[0].SampleLi(intr, u, lambda);

            SampledLight? sampledLight = distrib.Sample(intr, rng.Uniform<Float>());

            if (sampledLight is not SampledLight sl)
            {
                Assert.False(ls.HasValue);
                continue;
            }
            else
                Assert.True(ls.HasValue);

            Assert.Equal(1, sl.p);
            Assert.Same(lights[0], sl.light);
            Assert.True(!!ls!.Value.L, $"{ls.Value.L} @ {p}");
        }
    }

    // For a random collection of point lights, make sure that they're all sampled
    // with an appropriate ratio of frequency to pdf.
    [Fact]
    public void BVHLightSampling_Point()
    {
        RNG rng = new();
        List<Light> lights = [];
        Dictionary<Light, int> lightToIndex = new(ReferenceEqualityComparer.Instance);
        ConstantSpectrum one = new(1f);
        for (int i = 0; i < 33; ++i)
        {
            // Random point in [-5, 5]
            Vector3f p = new(Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                             Lerp(rng.Uniform<Float>(), -5, 5));
            lights.Add(new PointLight(Translate(p), new MediumInterface(), one, 1f));
            lightToIndex[lights[^1]] = i;
        }
        BVHLightSampler distrib = new(lights.ToArray());

        for (int i = 0; i < 10; ++i)
        {
            // Don't get too close to the light bbox
            Float r() => rng.Uniform<Float>() < .5f ? Lerp(rng.Uniform<Float>(), -15, -7)
                                                    : Lerp(rng.Uniform<Float>(), 7, 16);
            Point3f p = new(r(), r(), r());

            Float[] sumWt = new Float[lights.Count];
            const int nSamples = 10000;
            foreach (Float u in Stratified1D(nSamples))
            {
                Interaction intr = new(p, 0, (Medium?)null);
                SampledLight? sampledLight = distrib.Sample(intr, u);
                // Can assume this because it's all point lights
                Assert.True(sampledLight.HasValue);
                SampledLight sl = sampledLight.Value;

                Assert.True(sl.p > 0);
                sumWt[lightToIndex[sl.light]] += 1 / (sl.p * nSamples);

                AssertFloatEq(sl.p, distrib.PMF(intr, sl.light));
            }

            for (int j = 0; j < lights.Count; ++j)
            {
                Assert.True(sumWt[j] >= .98f);
                Assert.True(sumWt[j] < 1.02f);
            }
        }
    }

    // Similar to BVHLightSampling.Point, but vary light power
    [Fact]
    public void BVHLightSampling_PointVaryPower()
    {
        RNG rng = new(53251);
        List<Light> lights = [];
        List<Float> lightPower = [];
        Float sumPower = 0;
        Dictionary<Light, int> lightToIndex = new(ReferenceEqualityComparer.Instance);
        for (int i = 0; i < 82; ++i)
        {
            // Random point in [-5, 5]
            Vector3f p = new(Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                             Lerp(rng.Uniform<Float>(), -5, 5));
            lightPower.Add(rng.Uniform<Float>());
            sumPower += lightPower[^1];
            lights.Add(new PointLight(Translate(p), new MediumInterface(), new ConstantSpectrum(lightPower[^1]), 1f));
            lightToIndex[lights[^1]] = i;
        }
        BVHLightSampler distrib = new(lights.ToArray());

        Float r() => rng.Uniform<Float>() < .5f ? Lerp(rng.Uniform<Float>(), -15, -7)
                                                : Lerp(rng.Uniform<Float>(), 7, 16);

        for (int i = 0; i < 10; ++i)
        {
            // Don't get too close to the light bbox
            Point3f p = new(r(), r(), r());

            Float[] sumWt = new Float[lights.Count];
            // Double precision draws a different set of powers. Resolve
            // even the least likely lights without widening the bounds.
            const int nSamples = sizeof(Float) == sizeof(double) ? 400000 : 100000;
            Interaction intr = new(new Point3fi(p), new Normal3f(0, 0, 0), new Point2f(0, 0));
            foreach (Float u in Stratified1D(nSamples))
            {
                SampledLight? sampledLight = distrib.Sample(intr, u);
                // Again because it's all point lights...
                Assert.True(sampledLight.HasValue);

                Light light = sampledLight.Value.light;
                Float pdf = sampledLight.Value.p;
                Assert.True(pdf > 0);
                sumWt[lightToIndex[light]] += 1 / (pdf * nSamples);

                Assert.Equal(pdf, distrib.PMF(intr, light));
            }

            for (int j = 0; j < lights.Count; ++j)
            {
                Assert.True(sumWt[j] >= .95f);
                Assert.True(sumWt[j] < 1.05f);
            }
        }

        // Now, for very far away points (so d^2 is about the same for all
        // lights), make sure that sampling frequencies for each light are
        // basically proportional to their power
        for (int i = 0; i < 10; ++i)
        {
            // Don't get too close to the light bbox
            Point3f p = new(10000 * r(), 10000 * r(), 10000 * r());
            Interaction intr = new(new Point3fi(p), new Normal3f(0, 0, 0), new Point2f(0, 0));

            int[] counts = new int[lights.Count];
            const int nSamples = 100000;
            foreach (Float u in Stratified1D(nSamples))
            {
                SampledLight? sampledLight = distrib.Sample(intr, u);
                Assert.True(sampledLight.HasValue);
                Light light = sampledLight.Value.light;
                Float pdf = sampledLight.Value.p;
                Assert.True(pdf > 0);
                ++counts[lightToIndex[light]];

                Assert.Equal(pdf, distrib.PMF(intr, light));
            }

            for (int j = 0; j < lights.Count; ++j)
            {
                Float expected = nSamples * lightPower[j] / sumPower;
                Assert.True(counts[j] >= .97f * expected);
                Assert.True(counts[j] < 1.03f * expected);
            }
        }
    }

    [Fact]
    public void BVHLightSampling_OneTri()
    {
        RNG rng = new(5251);
        Transform id = new();
        // Light is illuminating points with z > 0
        TriangleMesh mesh = new(id, false /* rev orientation */, [0, 1, 2],
                                [new(-1, -1, 0), new(1, -1, 0), new(0, 1, 0)], null, null, null, null);
        List<Shape> tris = Triangle.CreateTriangles(mesh);

        Assert.Single(tris);
        ConstantSpectrum one = new(1f);
        Light[] lights = [new DiffuseAreaLight(id, new MediumInterface(), one, 1f, tris[0], null, new Image(), null,
                                               false /* two sided */)];

        BVHLightSampler distrib = new(lights);

        for (int i = 0; i < 10; ++i)
        {
            // Random point in [-5, 5]
            Point3f p = new(Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                            Lerp(rng.Uniform<Float>(), -5, 5));

            Interaction intr = new(p, 0f, (Medium?)null);
            Point2f u = new(rng.Uniform<Float>(), rng.Uniform<Float>());
            SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
            LightLiSample? ls = lights[0].SampleLi(intr, u, lambda);

            SampledLight? sampledLight = distrib.Sample(intr, rng.Uniform<Float>());

            // Note that the converse (sampledLight ->
            // ls) isn't always true since the light importance
            // metric is conservative.
            if (!sampledLight.HasValue)
                Assert.False(ls.HasValue);
        }
    }

    private static Light[] RandomLights(int n)
    {
        List<Light> lights = [];
        RNG rng = new(6502);
        Float r() => rng.Uniform<Float>();

        Transform id = new();
        for (int i = 0; i < n; ++i)
        {
            // Triangle
            {
                // (GCC evaluates the braced initializers from left to right.)
                Point3f p0 = new(r(), r(), r()), p1 = new(r(), r(), r()), p2 = new(r(), r(), r());
                TriangleMesh mesh = new(id, false /* rev orientation */, [0, 1, 2], [p0, p1, p2], null, null, null,
                                        null);
                List<Shape> tris = Triangle.CreateTriangles(mesh);
                CHECK_EQ(1, tris.Count);
                lights.Add(new DiffuseAreaLight(id, new MediumInterface(), new ConstantSpectrum(r()), 1f, tris[0], null,
                                                new Image(), null, false /* two sided */));
            }

            // Random point light
            {
                Vector3f p = new(Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                                 Lerp(rng.Uniform<Float>(), -5, 5));
                lights.Add(new PointLight(Translate(p), new MediumInterface(), new ConstantSpectrum(r()), 1f));
            }
        }

        return lights.ToArray();
    }

    private static void CheckPdfMethod(LightSampler distrib, bool alwaysSamples)
    {
        RNG rng = new(5251);
        Float r() => rng.Uniform<Float>();
        for (int i = 0; i < 100; ++i)
        {
            Point3f p = new(-1 + 3 * r(), -1 + 3 * r(), -1 + 3 * r());
            Float u = rng.Uniform<Float>();
            Interaction intr = new(new Point3fi(p), new Normal3f(0, 0, 0), new Point2f(0, 0));
            SampledLight? sampledLight = distrib.Sample(intr, u);
            if (alwaysSamples)
                Assert.True(sampledLight.HasValue, $"{i} - {p}");
            // It's actually legit to sometimes get no lights from the BVH; as
            // the bounds tighten up as we get deeper in the tree, it may turn
            // out that the path we followed didn't have any lights after all.
            if (sampledLight is SampledLight sl)
                AssertFloatEq(sl.p, distrib.PMF(intr, sl.light));
        }
    }

    [Fact]
    public void BVHLightSampling_PdfMethod() => CheckPdfMethod(new BVHLightSampler(RandomLights(20)), false);

    [Fact]
    public void ExhaustiveLightSampling_PdfMethod() =>
        CheckPdfMethod(new ExhaustiveLightSampler(RandomLights(20)), true);

    [Fact]
    public void UniformLightSampling_PdfMethod() =>
        CheckPdfMethod(new UniformLightSampler(RandomLights(20)), true);

    [Fact]
    public void PowerLightSampling_PdfMethod() => CheckPdfMethod(new PowerLightSampler(RandomLights(20)), true);

    [Fact]
    public void Create()
    {
        Light[] lights = RandomLights(2);
        Assert.IsType<UniformLightSampler>(LightSampler.Create("uniform", lights));
        Assert.IsType<PowerLightSampler>(LightSampler.Create("power", lights));
        Assert.IsType<BVHLightSampler>(LightSampler.Create("bvh", lights));
        Assert.IsType<ExhaustiveLightSampler>(LightSampler.Create("exhaustive", lights));
        // An unknown name is an error, but a BVH sampler is used.
        Assert.IsType<BVHLightSampler>(LightSampler.Create("other", lights));
        Assert.Null(LightSampler.Create("bvh", []).Sample(new LightSampleContext(), 0.5f));
    }

    [Fact]
    public void BVHLightSampling_CoincidentAndOverflowFinite()
    {
        ConstantSpectrum white = new(1);
        Float huge = Float.MaxValue / (Float)1e4;
        Light[] lights =
        [
            new PointLight(Translate(new Vector3f(0, 0, 0)), default, white, huge),
            new PointLight(Translate(new Vector3f(0, 0, 0)), default, white, huge),
            new PointLight(Translate(new Vector3f(0, 0, (Float)1e-3)), default, white, huge),
        ];

        LightBounds lb = new(new Bounds3f(new Point3f(0, 0, 0), new Point3f(0, 0, 0)),
                             new Vector3f(0, 0, 1), huge, -1, 0, false);
        Assert.True(Float.IsFinite(lb.Importance(new Point3f(0, 0, 0), new Normal3f(0, 0, 0))));
        Assert.True(Float.IsFinite(lb.Importance(new Point3f(0, 0, 0), new Normal3f(0, 0, 1))));

        BVHLightSampler distrib = new(lights);
        RNG rng = new(1337);
        foreach (Normal3f n in new[] { new Normal3f(0, 0, 0), new Normal3f(0, 0, 1) })
        {
            LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 0)), n, n);
            for (int i = 0; i < 64; ++i)
            {
                SampledLight? sl = distrib.Sample(ctx, rng.Uniform<Float>());
                Assert.True(sl.HasValue);
                Assert.True(Float.IsFinite(sl.Value.p));
                Assert.True(sl.Value.p > 0);
                Float pmf = distrib.PMF(ctx, sl.Value.light);
                Assert.True(Float.IsFinite(pmf));
                Assert.Equal(sl.Value.p, pmf, sl.Value.p * (Float)1e-5);
            }
        }
    }
}
