// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Checks of the media (pbrt has no media tests beyond the phase function's;
// rendered images were compared with pbrt's separately).

namespace Pbrt.Tests;

[Collection("Options")]
public class MediaTests
{
    [Fact]
    public void ParallelSlabIncludesBothFacesForEitherSignedZero()
    {
        Bounds3f box = new(new Point3f(0, 0, 0), new Point3f(1, 1, 1));
        foreach (Float zero in new Float[] { 0f, -0f })
        foreach (Float face in new Float[] { 0, 1 })
        {
            Vector3f d = new(zero, 1, zero);
            Assert.True(DDAMajorantIterator.IntersectBoundsFast(box, new Point3f(face, -1, 1 - face),
                        d, 10, out Float near, out Float far));
            Assert.Equal(1, near);
            Assert.InRange(far, 2, (Float)2.00001);
            Assert.False(DDAMajorantIterator.IntersectBoundsFast(box, new Point3f(face * 3 - 1, -1, face),
                         d, 10, out _, out _));
        }
    }

    private static Medium MakeMedium(string type, string parameters, Transform? renderFromMedium = null) =>
        Medium.Create(type, ParamDictTests.Dict(parameters), renderFromMedium ?? new Transform(), null);

    private static readonly SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);

    // Ratio-tracking estimate of the transmittance along the ray to tMax.
    private static Float RatioTrackingTr(Ray ray, Float tMax, int n)
    {
        RNG rng = new(1234);
        double sum = 0;
        for (int i = 0; i < n; ++i)
        {
            Float Tr = 1;
            SampleT_maj(ray, tMax, rng.Uniform<Float>(), ref rng, lambda,
                (Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum T_maj, ref RNG rng) =>
                {
                    Float sigma_n = sigma_maj[0] - mp.sigma_a[0] - mp.sigma_s[0];
                    Assert.True(sigma_n >= -1e-4f);
                    Tr *= FMath.Max(0, sigma_n) / sigma_maj[0];
                    return Tr > 0;
                });
            // (The final T_maj over its pdf is one for the first wavelength.)
            sum += Tr;
        }
        return (Float)(sum / n);
    }

    [Fact]
    public void Create()
    {
        Assert.IsType<HomogeneousMedium>(MakeMedium("homogeneous", ""));
        Assert.IsType<GridMedium>(MakeMedium("uniformgrid", "\"float density\" [1]"));
        Assert.IsType<RGBGridMedium>(MakeMedium("rgbgrid", "\"rgb sigma_s\" [1 1 1]"));
        Assert.IsType<CloudMedium>(MakeMedium("cloud", ""));
        Assert.Throws<FatalErrorException>(() => MakeMedium("nope", ""));
        Assert.Throws<FatalErrorException>(() => MakeMedium("uniformgrid", "\"float density\" [1 2] \"integer nx\" 3"));

        Assert.False(MakeMedium("homogeneous", "").IsEmissive());
        Assert.True(MakeMedium("homogeneous", "\"rgb Le\" [1 1 1]").IsEmissive());
        Assert.True(MakeMedium("uniformgrid", "\"float density\" [1] \"float temperature\" [1000]").IsEmissive());
        Assert.True(MakeMedium("rgbgrid", "\"rgb sigma_a\" [1 1 1] \"rgb Le\" [1 1 1]").IsEmissive());
        Assert.False(MakeMedium("cloud", "").IsEmissive());
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [Theory]
    [InlineData(-.17148483f, -.4331907f, .8848382f, .89239603f, -1.5291632f, -3.8628447f, 7.8902726f)]
    [InlineData(-.4130139f, -.38155666f, .82694256f, .90060216f, -3.81397676468f, -3.5234849453f, 7.63640117645f)]
    [InlineData(-.35857248f, -.36075738f, .8609761f, .8189316f, -2.45103001595f, -2.46596503258f, 5.88522100449f)]
    public void MajorantScatterPosition(float x, float y, float z, float u, float px, float py, float pz)
    {
        CheckFogPoint(new Point3f(), new Vector3f(x, y, z), u, new Point3f(px, py, pz));
    }

    [Fact]
    public void SecondMajorantScatterPosition()
    {
        // A fused multiply-add changes all three v4 CPU coordinates.
        CheckFogPoint(new Point3f(-.4865855f, -.61537629f, 1.5193783f),
                      new Vector3f(-.89092582f, -.24332856f, -.38346118f), .61387312f,
                      new Point3f(-3.87776756f, -1.54157162f, .059788108f));
    }

    private void CheckFogPoint(Point3f origin, Vector3f direction, float u, Point3f expected)
    {
        // Wavefront fog_neutral collisions feed the shadow RNG without rounding.
        Medium fog = MakeMedium("homogeneous", "\"rgb sigma_a\" [.1 .1 .1] \"rgb sigma_s\" [.15 .15 .15]");
        Ray ray = new(origin, direction, 0, fog);
        RNG rng = new(535);
        bool hit = false;
        SampleT_maj(ray, Float.PositiveInfinity, u, ref rng, lambda,
            (Point3f p, in MediumProperties mp, SampledSpectrum majorant, SampledSpectrum tr, ref RNG r) =>
            {
                hit = true;
                Assert.Equal(expected, p);
                return false;
            });
        Assert.True(hit);
    }

    [Fact]
    public void GridBoundaryAndRayInverse()
    {
        Transform renderFromMedium = Translate(new Vector3f(0f, -1.6f, 5f));
        Vector3f rd = new(-0.421390265f, 0.343649507f, 0.839246869f);
        Float tMax = 100f;
        Ray rayMed = renderFromMedium.ApplyInverse(new Ray(new Point3f(0, 0, 0), rd), ref tMax);
#if !PBRT_FLOAT_AS_DOUBLE
        Assert.Equal(-5.57689305e-7f, rayMed.o.x, 1e-12f);
        Assert.Equal(1.60000050f, rayMed.o.y, 1e-7f);
        Assert.Equal(-4.99999905f, rayMed.o.z, 1e-6f);
        Assert.Equal(100f, tMax);
#else
        Assert.Equal(0.0, rayMed.o.x, 1e-12);
        Assert.Equal(1.6, rayMed.o.y, 1e-12);
        Assert.Equal(-5.0, rayMed.o.z, 1e-12);
        Assert.Equal(100.0, tMax, 1e-12);
#endif

        Medium grid = MakeMedium(
            "uniformgrid",
            "\"rgb sigma_a\" [0.1 0.1 0.1] \"rgb sigma_s\" [0.15 0.15 0.15] " +
            "\"integer nx\" 2 \"integer ny\" 2 \"integer nz\" 2 " +
            "\"float density\" [1 1 1 1 1 1 1 1] " +
            "\"point3 p0\" [-5 -1 -6] \"point3 p1\" [5 5 3]",
            renderFromMedium);

        RayMajorantIterator iter = grid.SampleRay(new Ray(new Point3f(0, 0, 0), rd), 100f, lambda);
        RayMajorantSegment? s0 = iter.Next();
        RayMajorantSegment? s1 = iter.Next();
        RayMajorantSegment? s2 = iter.Next();
        Assert.True(s0.HasValue && s1.HasValue && s2.HasValue);
#if !PBRT_FLOAT_AS_DOUBLE
        Assert.Equal(0f, s0.Value.tMin);
        Assert.Equal(0.0727474317f, s0.Value.tMax);
        Assert.Equal(0.0727474317f, s1.Value.tMin);
        Assert.Equal(0.148941949f, s1.Value.tMax);
        Assert.Equal(0.148941949f, s2.Value.tMin);
        Assert.Equal(0.819185734f, s2.Value.tMax);
#else
        Assert.Equal(0.0, s0.Value.tMin);
        Assert.Equal(0.0727489889, s0.Value.tMax, 1e-5);
        Assert.Equal(s0.Value.tMax, s1.Value.tMin);
        Assert.Equal(0.148943067, s1.Value.tMax, 1e-5);
        Assert.Equal(s1.Value.tMax, s2.Value.tMin);
        Assert.Equal(0.819187, s2.Value.tMax, 1e-4);
#endif

        RNG rng = new(0, 1);
        Float hitT = -1f;
        SampleT_maj(new Ray(new Point3f(0, 0, 0), rd, 0, grid), 100f, 0.01f, ref rng, lambda,
            (Point3f p, in MediumProperties mp, SampledSpectrum maj, SampledSpectrum tr, ref RNG r) =>
            {
                hitT = Length(new Vector3f(p));
                return false;
            });
#if !PBRT_FLOAT_AS_DOUBLE
        Assert.InRange(hitT, 0.039f, 0.042f);
#else
        Assert.InRange(hitT, 0.0, 100.0);
#endif
    }

    [Fact]
    public void NanoVDBDiskEqualAreaTransformAndTriangleParity()
    {
        // 1. The reference rounds the product before translating the disk hit.
        Transform id = new();
        Disk disk = new(id, id, false, 0f, 1000f, 0f, 360f);
        Ray diskRay = new(new Point3f(0f, 170f, 50f),
                          new Vector3f(BitConverter.UInt32BitsToSingle(0x3e54e296u),
                                       BitConverter.UInt32BitsToSingle(0xbf63e0b8u),
                                       BitConverter.UInt32BitsToSingle(0xbecf9b7cu)));
        QuadricIntersection? di = disk.BasicIntersect(diskRay, Float.PositiveInfinity);
        Assert.True(di.HasValue);
        Assert.Equal(0x42f69e90u, BitConverter.SingleToUInt32Bits(di.Value.tHit));
        Assert.Equal(0x4270f1d4u, BitConverter.SingleToUInt32Bits(di.Value.pObj.y));
        SurfaceInteraction dsi = disk.InteractionFromIntersection(di.Value, -diskRay.d, 0f);
        Assert.Equal(0xc3bd3cccu, BitConverter.SingleToUInt32Bits(dsi.dpdu.x));

        // 2. The reference rounds the square before subtracting it from 1 or 2.
        Vector3f ea0 = EqualAreaSquareToSphere(new Point2f(BitConverter.UInt32BitsToSingle(0x3b808000u),
                                                           BitConverter.UInt32BitsToSingle(0x3f101000u)));
        Assert.Equal(0xbf799e9fu, BitConverter.SingleToUInt32Bits(ea0.x));
        Assert.Equal(0x3c5f1292u, BitConverter.SingleToUInt32Bits(ea0.y));
        Assert.Equal(0xbe62c3d0u, BitConverter.SingleToUInt32Bits(ea0.z));
        Vector3f ea1 = EqualAreaSquareToSphere(new Point2f(BitConverter.UInt32BitsToSingle(0x3effb535u),
                                                           BitConverter.UInt32BitsToSingle(0x3f0faf57u)));
        Assert.Equal(0x3f7c1584u, BitConverter.SingleToUInt32Bits(ea1.z));

        // 3. Transform.Apply(Vector3f) and ApplyInverse(Vector3f) must match v4 separately rounded products.
        Transform rot = RotateX(10f);
        Vector3f rv = rot.Apply(new Vector3f(0.125f, 0.25f, 0.875f));
        Assert.Equal(0x3dc10b44u, BitConverter.SingleToUInt32Bits(rv.y));
        Assert.Equal(0x3f67b5ddu, BitConverter.SingleToUInt32Bits(rv.z));
        Transform rotNeg = RotateX(-10f);
        Vector3f rvi = rotNeg.ApplyInverse(new Vector3f(0.125f, 0.25f, 0.875f));
        Assert.Equal(0x3dc10b44u, BitConverter.SingleToUInt32Bits(rvi.y));
        Assert.Equal(0x3f67b5ddu, BitConverter.SingleToUInt32Bits(rvi.z));

        // 4. Triangle.InteractionFromVertices must normalize wo with separate rounding.
        TriangleMesh mesh = new(id, false, [0, 1, 2],
                                [new Point3f(-2, -2, 0), new Point3f(2, -2, 0), new Point3f(0, 2, 0)],
                                null, null, null, null);
        Triangle tri = new(mesh, 0, 0);
        Vector3f woRaw = new(1f / 13f, 1f / 17f, 8f / 19f);
        Ray triRay = new(new Point3f(woRaw.x, woRaw.y, woRaw.z), -woRaw);
        ShapeIntersection? tsi = tri.Intersect(triRay);
        Assert.True(tsi.HasValue);
        Assert.Equal(0x3e365139u, BitConverter.SingleToUInt32Bits(tsi.Value.intr.wo.x));
        Assert.Equal(0x3e0b6b4au, BitConverter.SingleToUInt32Bits(tsi.Value.intr.wo.y));
        Assert.Equal(0x3f797c9fu, BitConverter.SingleToUInt32Bits(tsi.Value.intr.wo.z));

        // 5. NanoVDBMedium.SampleT_maj must match SamplePoint(ray(t)) without affine index-ray drift.
        string fn = NanoVDBTests.WriteFile(0, ("density", NanoVDBTests.MakeGrid("density")));
        try
        {
            Transform rfm = Translate(new Vector3f(100.3f, -50.7f, 25.1f)) * RotateY(17f);
            Medium m = Medium.Create("nanovdb",
                                     ParamDictTests.Dict($"\"string filename\" \"{fn}\" \"rgb sigma_a\" [1 1 1] \"rgb sigma_s\" [1 1 1]"),
                                     rfm, null);
            Point3f pStart = rfm.Apply(new Point3f(-500f, 3.1f, 3.2f));
            Vector3f dir = Normalize(rfm.Apply(new Point3f(4.5f, 3.3f, 3.4f)) - pStart);
            Ray ray = new(pStart, dir, 0f, m);
            RNG rng = new(7, 11);
            int checkedCount = 0;
            SampleT_maj(ray, 1000f, 0.25f, ref rng, lambda,
                (Point3f p, in MediumProperties mp, SampledSpectrum maj, SampledSpectrum tr, ref RNG r) =>
                {
                    MediumProperties exact = m.SamplePoint(p, lambda);
                    Assert.Equal(BitConverter.SingleToUInt32Bits(exact.sigma_a[0]),
                                 BitConverter.SingleToUInt32Bits(mp.sigma_a[0]));
                    ++checkedCount;
                    return checkedCount < 8;
                });
            Assert.True(checkedCount > 0);
        }
        finally
        {
            RemoveFile(fn);
        }

        // 6. The reference rounds wi * (2 * sceneRadius) before adding ctx.p().
        UniformInfiniteLight uinf = new(id, new ConstantSpectrum(1f), 1f);
        uinf.Preprocess(new Bounds3f(new Point3f(-1000.5f, 0f, 0f), new Point3f(1000.5f, 0f, 0f)));
        LightLiSample? uls = uinf.SampleLi(
            new LightSampleContext(new Point3fi(new Point3f(3f / 16384f, 0f, 0f)), default, default),
            new Point2f(0.25f, 0.125f), lambda, false);
        Assert.True(uls.HasValue);
        Assert.Equal(0x44992b70u, BitConverter.SingleToUInt32Bits(uls.Value.pLight.p().x));
    }
#endif

    [Fact]
    public void HomogeneousProperties()
    {
        Medium m = MakeMedium("homogeneous", "\"spectrum sigma_a\" [300 0.5 800 0.5] " +
                                         "\"spectrum sigma_s\" [300 2 800 2] \"float scale\" 2");
        MediumProperties mp = m.SamplePoint(new Point3f(1, 2, 3), lambda);
        Assert.Equal(1f, mp.sigma_a[0], 1e-6f);
        Assert.Equal(4f, mp.sigma_s[0], 1e-6f);
        Assert.False(mp.Le.IsNonZero());

        // A single segment with the majorant sigma_t.
        RayMajorantIterator iter = m.SampleRay(new Ray(new Point3f(), new Vector3f(1, 0, 0)), 3, lambda);
        RayMajorantSegment seg = iter.Next()!.Value;
        Assert.Equal(0f, seg.tMin);
        Assert.Equal(3f, seg.tMax);
        Assert.Equal(5f, seg.sigma_maj[0], 1e-6f);
        Assert.Null(iter.Next());
    }

    [Fact]
    public void DDASegments()
    {
        RNG rng = new(7);
        Float[] density = new Float[5 * 4 * 3];
        for (int i = 0; i < density.Length; ++i)
            density[i] = rng.Uniform<Float>();
        Medium m = MakeMedium("uniformgrid", $"\"float density\" [{string.Join(" ", density)}] \"integer nx\" 5 " +
                                         "\"integer ny\" 4 \"integer nz\" 3 \"point3 p0\" [-1 -1 -1] " +
                                         "\"point3 p1\" [1 1 1]");
        for (int i = 0; i < 100; ++i)
        {
            Point3f o = new(-3 + rng.Uniform<Float>(), -3 + rng.Uniform<Float>(), -3 + rng.Uniform<Float>());
            Point3f target = new(rng.Uniform<Float>() - 0.5f, rng.Uniform<Float>() - 0.5f, rng.Uniform<Float>() - 0.5f);
            Ray ray = new(o, Normalize(target - o));
            RayMajorantIterator iter = m.SampleRay(ray, 10, lambda);
            // The segments are contiguous, and each one's majorant bounds the
            // density at its midpoint.
            Float? prevEnd = null;
            int n = 0;
            while (iter.Next() is RayMajorantSegment seg)
            {
                if (prevEnd is Float pe)
                    Assert.Equal(pe, seg.tMin, 1e-5f);
                Assert.True(seg.tMax >= seg.tMin);
                MediumProperties mp = m.SamplePoint(ray.At((seg.tMin + seg.tMax) / 2), lambda);
                Assert.True(mp.sigma_a[0] + mp.sigma_s[0] <= seg.sigma_maj[0] + 1e-5f);
                prevEnd = seg.tMax;
                ++n;
            }
            Assert.True(n >= 1);
        }

        // A ray that misses the bounds has no segments.
        Assert.Null(m.SampleRay(new Ray(new Point3f(5, 5, 5), new Vector3f(1, 0, 0)), 10, lambda).Next());
    }

    [Theory]
    [InlineData("homogeneous", "\"rgb sigma_a\" [0.2 0.2 0.2] \"rgb sigma_s\" [0.5 0.5 0.5]")]
    [InlineData("uniformgrid", "\"float density\" [0.1 0.9 0.4 0.3 0.7 0.2 1 0.5] \"integer nx\" 2 " +
                               "\"integer ny\" 2 \"integer nz\" 2 \"point3 p0\" [-1 -1 -1] \"point3 p1\" [1 1 1]")]
    [InlineData("rgbgrid", "\"rgb sigma_a\" [0.1 0.2 0.3 0.5 0.5 0.5] \"rgb sigma_s\" [1 0.5 0.2 0.1 0.1 0.1] " +
                           "\"integer nx\" 2 \"point3 p0\" [-1 -1 -1] \"point3 p1\" [1 1 1]")]
    [InlineData("cloud", "\"float density\" 2 \"point3 p0\" [-1 -1 -1] \"point3 p1\" [1 1 1]")]
    public void RatioTrackingTransmittance(string type, string parameters)
    {
        Transform renderFromMedium = Translate(new Vector3f(0.1f, 0.2f, 0.3f)) * RotateY(30);
        Medium m = MakeMedium(type, parameters, renderFromMedium);
        Point3f o = new(-2, 0.2f, 0.4f), p1 = new(2, 0.4f, 0.1f);
        Ray ray = new(o, p1 - o, 0, m);

        // Numerically integrate sigma_t along the ray for the reference. The
        // media are only sampled inside their bounds (the homogeneous one is
        // everywhere).
        const int nSteps = 20000;
        double tau = 0;
        Bounds3f bounds = new(new Point3f(-1, -1, -1), new Point3f(1, 1, 1));
        for (int i = 0; i < nSteps; ++i)
        {
            Float t = (i + 0.5f) / nSteps;
            if (type != "homogeneous" && !Inside(renderFromMedium.ApplyInverse(ray.At(t)), bounds))
                continue;
            MediumProperties mp = m.SamplePoint(ray.At(t), lambda);
            tau += (mp.sigma_a[0] + mp.sigma_s[0]) * Length(p1 - o) / nSteps;
        }
        Float expected = (Float)Math.Exp(-tau);
        Assert.True(expected < 0.95f);
        Assert.Equal(expected, RatioTrackingTr(ray, 1, 20000), 0.01f);
    }

    [Fact]
    public void GridEmission()
    {
        Medium m = MakeMedium("uniformgrid", "\"float density\" [1 1] \"integer nx\" 2 \"rgb Le\" [1 1 1] " +
                                         "\"float Lescale\" [0 2]");
        Assert.False(m.SamplePoint(new Point3f(0.1f, 0.5f, 0.5f), lambda).Le.IsNonZero());
        Assert.True(m.SamplePoint(new Point3f(0.9f, 0.5f, 0.5f), lambda).Le.IsNonZero());
    }

    [Fact]
    public void TransparentFirstWavelength()
    {
        // The first wavelength cannot scatter. The others still attenuate
        // along the physical distance travelled inside the reflected grid.
        SampledWavelengths wavelengths = SampledWavelengths.SampleUniform(0, 400, 800);
        PiecewiseLinearSpectrum coefficient = new([400, 800], [0, 1]);
        Transform transform = Translate(new Vector3f(3, 0, 0)) * Scale(-2, 1, 1);
        GridMedium grid = new(new Bounds3f(new Point3f(0, 0, 0), new Point3f(1, 1, 1)), transform,
            coefficient, coefficient, 1, 0, new SampledGrid<Float>([1, 1, 1, 1, 1, 1, 1, 1], 2, 2, 2),
            null, 1, 0, new ConstantSpectrum(0), new SampledGrid<Float>([1], 1, 1, 1));
        foreach (int sign in new[] { -1, 1 })
        {
            Ray ray = new(new Point3f(2 - 2 * sign, .5f, .5f), new Vector3f(4 * sign, 0, 0), 0, grid);
            foreach ((Float limit, Float distance) in new (Float, Float)[] { (.125f, 0), (.6f, 1.4f), (1, 2) })
            {
                RNG rng = new(42), initial = rng;
                SampledSpectrum tr = SampleT_maj(ray, limit, .25f, ref rng, wavelengths,
                    (Point3f p, in MediumProperties mp, SampledSpectrum sigma, SampledSpectrum t, ref RNG r)
                        => throw new InvalidOperationException("Unexpected collision at a transparent wavelength"));
                Assert.Equal(0, rng - initial);
                Assert.Equal(1, tr[0]);
                for (int i = 1; i < NSpectrumSamples; ++i)
                {
                    Float expected = FMath.Exp(-distance * (2 * i) / NSpectrumSamples);
                    // The reference accumulates FastExp across up to 16 cells.
                    Assert.InRange(FMath.Abs(tr[i] - expected), 0, expected * .005f);
                }
            }
        }
    }

    [Fact]
    public void InfiniteDistanceZeroLeadingMajorantTransmittance()
    {
        // Wavelengths [400, 500, 600, 700]: sigma_maj[0] == 0 triggers the dt = Float.MaxValue
        // FastExp(-dt * seg.sigma_maj) path in SampleT_maj.
        Medium m = MakeMedium("homogeneous",
            "\"spectrum sigma_a\" [400 0 500 1e-10 600 1e-5 700 1] \"spectrum sigma_s\" [400 0 800 0]");
        SampledWavelengths swl = SampledWavelengths.SampleUniform(0, 400, 800);
        Ray ray = new(new Point3f(0, 0, 0), new Vector3f(1, 0, 0), 0, m);
        RNG rng = new(42);
        SampledSpectrum T_maj = SampleT_maj(ray, Float.PositiveInfinity, 0.5f, ref rng, swl,
            (Point3f p, in MediumProperties mp, SampledSpectrum sigma_maj, SampledSpectrum tMaj, ref RNG r) => true);
        Assert.Equal((Float)1, T_maj[0]);
        Assert.Equal((Float)0, T_maj[1]);
        Assert.Equal((Float)0, T_maj[2]);
        Assert.Equal((Float)0, T_maj[3]);
    }
}
