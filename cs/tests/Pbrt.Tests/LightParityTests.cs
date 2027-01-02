// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class LightParityTests
{
    private static Image White(PixelFormat format = PixelFormat.Float, int size = 1)
    {
        Image image = new(format, new Point2i(size, size), ["R", "G", "B"]);
        for (int y = 0; y < size; ++y)
            for (int x = 0; x < size; ++x)
                for (int c = 0; c < 3; ++c)
                    image.SetChannel(new Point2i(x, y), c, 1);
        return image;
    }

    [Fact]
    public void AlphaRejectionKeepsUnconditionalEmissionDensity()
    {
        Transform id = new();
        TriangleMesh mesh = new(id, false, [0, 1, 2], [new(0, 0, 2), new(2, 0, 2), new(0, 2, 2)],
                                null, null, null, null);
        Shape triangle = Assert.Single(Triangle.CreateTriangles(mesh));
        Vector3f w = new(0, 0, 1);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        void Check(FloatTexture alpha, LightType type, bool first, bool second)
        {
            DiffuseAreaLight light = new(id, default, new ConstantSpectrum(1), 3, triangle, alpha,
                                         new Image(), null, false);
            Assert.Equal(type, light.Type());
            for (int i = 0; i < 2; ++i)
            {
                Point2f u = i == 0 ? new(.375f, .375f) : new(.5f, .875f);
                Point3f p = i == 0 ? new(.375f, 1.25f, 2) : new(1.25f, .25f, 2);
                bool accepted = i == 0 ? first : second;
                var candidate = triangle.Sample(u);
                Assert.True(candidate.HasValue);
                Interaction intr = candidate.Value.intr;
                Assert.Equal(p, intr.p());
                // Only area lights can be evaluated at a surface hit.
                if (type == LightType.Area)
                    Assert.Equal(new SampledSpectrum(accepted ? 3 : 0), light.L(p, intr.n, intr.uv, w, lambda));
                var emitted = light.SampleLe(u, new Point2f(.5f, .5f), ref lambda, .25f);
                Assert.Equal(accepted, emitted.HasValue);
                light.PDF_Le(intr, w, out Float pdfPos, out Float pdfDir);
                Assert.Equal(.5f, pdfPos);
                Assert.Equal(InvPi, pdfDir);
                if (emitted is LightLeSample sample)
                {
                    Assert.True(sample.intr.HasValue);
                    Assert.Equal(p, sample.intr.Value.p());
                    Assert.Equal(.25f, sample.ray.time);
                    Assert.Equal(w, sample.ray.d);
                    Assert.Equal(pdfPos, sample.pdfPos);
                    Assert.Equal(pdfDir, sample.pdfDir);
                    Assert.Equal(new SampledSpectrum(3), sample.L);
                }
            }
        }

        Check(new FloatConstantTexture(.5f), LightType.Area, true, false);
        Check(new FloatConstantTexture(1), LightType.Area, true, true);
        // A constant zero denotes an invisible emitter. A varying mask
        // that evaluates to zero instead suppresses emission.
        Check(new FloatConstantTexture(0), LightType.DeltaPosition, true, true);
        Check(new FloatBilerpTexture(new UVMapping(), 0, 0, 0, 0), LightType.Area, false, false);

        // v4 hashes the position bits, including the sign of zero. A sample
        // exactly on the threshold belongs to the emitting side.
        SampledSpectrum Emission(Float x, Float alpha)
        {
            DiffuseAreaLight light = new(id, default, new ConstantSpectrum(1), 3, triangle,
                                         new FloatConstantTexture(alpha), new Image(), null, false);
            return light.L(new Point3f(x, 0, 2), new Normal3f(0, 0, 1), default, w, lambda);
        }
        Assert.Equal(new SampledSpectrum(0), Emission(0f, .5f));
        Assert.Equal(new SampledSpectrum(3), Emission(-0f, .5f));
        Assert.Equal(new SampledSpectrum(3), Emission(0f, HashFloat(new Point3f(0, 0, 2))));
    }

    [Fact]
    public void InfiniteImageIlluminanceAccumulatesChannelsInOrder()
    {
        // The upper hemisphere of this map distinguishes double per-channel
        // accumulation from rounding the sum once per pixel in both precisions.
        Image map = new(PixelFormat.Float, new Point2i(7, 7), ["R", "G", "B"]);
        for (int y = 0; y < 7; ++y)
            for (int x = 0; x < 7; ++x)
                for (int c = 0; c < 3; ++c)
                    map.SetChannel(new Point2i(x, y), c, (1 + (1 + 3 * x + 5 * y + 11 * c) % 32) / 32f);
        string path = ImageTests.InTestDir($"illuminance-{Guid.NewGuid():N}.pfm");
        try
        {
            Assert.True(map.Write(path));
            ParsedParameter filename = new(new FileLoc()) { name = "filename", type = "string" };
            filename.strings.Add(path);
            ParsedParameter target = new(new FileLoc()) { name = "illuminance", type = "float" };
            target.floats.Add(23);
            ParameterDictionary parameters = new([filename, target], RGBColorSpace.sRGB);
            Transform id = new();
            CameraTransform camera = new(new AnimatedTransform(id));
            Light light = Light.Create("infinite", parameters, id, camera, null, null);

            // Reference scales from CPU v4 Light::Create for the 23 lux target.
#if PBRT_FLOAT_AS_DOUBLE
            const Float scale = .12473756609268845;
#else
            const Float scale = .1247376874089241f;
#endif
            ImageInfiniteLight reference = new(id, map, RGBColorSpace.sRGB, scale, path);
            var lambda = SampledWavelengths.SampleVisible(.37f);
            Ray ray = new(default, new Vector3f(0, 0, 1));
            Assert.Equal(reference.Le(ray, lambda), light.Le(ray, lambda));
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AreaEmissionDensityRespectsSidedness(bool twoSided)
    {
        Transform id = new();
        Sphere sphere = new(id, id, false, 1, -1, 1, 360);
        DiffuseAreaLight light = new(id, default, new ConstantSpectrum(1), 1, sphere,
                                     null, new Image(), null, twoSided);
        Interaction intr = new(new Point3fi(new Point3f(0, 0, 1)), new Normal3f(0, 0, 1));
        // Near a grazing connection, BDPT can query the back of a one-sided emitter.
        foreach (Float z in new Float[] { 1, .5f, 0, -1f / 1024, -1 })
        {
            Vector3f w = new(FMath.Sqrt(1 - z * z), 0, z);
            light.PDF_Le(intr, w, out Float pos, out Float dir);
            Assert.Equal(1 / sphere.Area(), pos);
            Float expected = twoSided ? FMath.Abs(z) * InvPi / 2 : z > 0 ? z * InvPi : 0;
            Assert.Equal(expected, dir);
        }
    }

    [Fact]
    public void AreaImageBoundAccumulatesChannelsInOrder()
    {
        // Each channel in the second pixel is half an ULP at 1. Adding the
        // three together first would change the BVH light selection weight.
        const float halfUlp = (float)MachineEpsilon;
        Image map = new(new float[] { 1, 0, 0, halfUlp, halfUlp, halfUlp },
                        new Point2i(2, 1), ["R", "G", "B"]);
        Transform id = new();
        Sphere sphere = new(id, id, false, 1, -1, 1, 360);
        DiffuseAreaLight light = new(id, default, null, 1, sphere, null, map, RGBColorSpace.sRGB, false);
        Assert.Equal(((Float)1 / 6) * (sphere.Area() * Pi), light.Bounds()!.Value.phi);
    }

    [Fact]
    public void AreaImagePowerAccumulatesChannelsInOrder()
    {
        // The non-square sRGB map and two-sided sphere from the image-light
        // fixture distinguish a rounded per-pixel sum from a running sum.
        byte[] pixels = new byte[13 * 7 * 3];
        for (int y = 0; y < 7; ++y)
            for (int x = 0; x < 13; ++x)
                for (int c = 0; c < 3; ++c)
                    pixels[3 * (13 * y + x) + c] =
                        (byte)(10 + (13 + 53 * x + 87 * y + 43 * c + 19 * y * x + 17 * y * c + 29 * x * c) % 244);
        string path = ImageTests.InTestDir($"power-{Guid.NewGuid():N}.png");
        try
        {
            Image map = new(pixels, new Point2i(13, 7), ["R", "G", "B"], ColorEncoding.sRGB);
            Assert.True(map.Write(path));
            ParsedParameter filename = new(new FileLoc()) { name = "filename", type = "string" };
            filename.strings.Add(path);
            ParsedParameter sided = new(new FileLoc()) { name = "twosided", type = "bool" };
            sided.bools.Add(true);
            ParsedParameter power = new(new FileLoc()) { name = "power", type = "float" };
            power.floats.Add(23);
            ParameterDictionary parameters = new([filename, sided, power], RGBColorSpace.sRGB);
            Transform id = new();
            const Float r = (Float).7;
            Sphere sphere = new(id, id, false, r, -r, r, 360);
            var light = DiffuseAreaLight.Create(id, null, parameters, RGBColorSpace.sRGB, null, sphere, null);
            // Independent reference scale from v4 for 23 lm, including the
            // photometric conversion and the two-sided emitting area.
#if PBRT_FLOAT_AS_DOUBLE
            const Float scale = .018753395283143345;
#else
            const Float scale = .018753424286842346f;
#endif
            DiffuseAreaLight reference = new(id, default, null, scale, sphere, null, map, RGBColorSpace.sRGB, true);
            var lambda = SampledWavelengths.SampleVisible(.37f);
            Point2f uv = new(.2f, .24f);
            Normal3f n = new(0, 0, 1);
            Vector3f w = new(0, 0, 1);
            Assert.Equal(reference.L(default, n, uv, w, lambda), light.L(default, n, uv, w, lambda));
            Assert.Equal(reference.Phi(lambda), light.Phi(lambda));
        }
        finally
        {
            File.Delete(path);
        }
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [Fact]
    public void TriangleIncidentDirectionAndAreaFallback()
    {
        Transform id = new();
        TriangleMesh mesh = new(id, false, [0, 1, 2], [new(-2, 2.4f, 4), new(1, 2.4f, 4), new(1, 2.4f, 6)],
                                null, null, null, null);
        DiffuseAreaLight light = new(id, default, new ConstantSpectrum(1), 1, Triangle.CreateTriangles(mesh)[0],
                                      null, new Image(), null, true);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        LightSampleContext near = new(new Point3fi(new Point3f(-1.99531925f, .763685286f, 4.49036169f)),
                                      default, default);
        Assert.True(light.TrySampleLi(near, new Point2f(.830098391f, .356813461f), lambda, true, out var sample));
        Assert.Equal(new Vector3f(.806542516f, .578554571f, .121506713f), sample.wi);

        // The triangle's solid angle is small enough to use area sampling.
        LightSampleContext far = new(new Point3fi(new Point3f(2.11287785f, 2.38192511f, 16.9384594f)),
                                     default, default);
        Assert.True(light.TrySampleLi(far, new Point2f(.832102418f, .547049284f), lambda, true, out var area));
        Assert.Equal(39657.75f, area.pdf);
    }
#endif

    [Fact]
    public void PointSourcesScaleIntensityBeforeInverseSquareFalloff()
    {
        ConstantSpectrum intensity = new(1.237f);
        Float scale = 1.357f;
        Image map = new(PixelFormat.Float, new Point2i(1, 1), ["Y"]);
        map.SetChannel(default, 0, .713f);
        PointLight point = new(new Transform(), default, intensity, scale);
        SpotLight spot = new(new Transform(), default, intensity, scale, 45, 30);
        GoniometricLight gonio = new(new Transform(), default, intensity, scale, map);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        Float emitted = scale * intensity.Sample(lambda)[0];
        Float measured = emitted * map.GetChannel(default, 0);
        for (int i = 1; i < 16; ++i)
        {
            Point3f p = new(.125f, .25f, .65f + i * .17f);
            LightSampleContext ctx = new(new Point3fi(p), default, default);
            Float d2 = DistanceSquared(p, default);
            foreach (Light light in new Light[] { point, spot, gonio })
            {
                Assert.True(light.TrySampleLi(ctx, default, lambda, false, out LightLiSample li));
                Assert.Equal((light == gonio ? measured : emitted) / d2, li.L[0]);
            }
        }
        var le = gonio.SampleLe(new Point2f(.23f, .35f), default, ref lambda, 0);
        Assert.True(le.HasValue);
        Assert.Equal(measured, le.Value.L[0]);
    }

    [Fact]
    public void EmittedRaysKeepDeltaMassSeparateFromDirectionalDensity()
    {
        Transform t = Translate(new Vector3f(2, -1, 3)) * RotateY(90);
        ConstantSpectrum white = new(1);
        Image map = new(PixelFormat.Float, new Point2i(1, 1), ["Y"]);
        map.SetChannel(default, 0, 1);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        Bounds3f bounds = new(new Point3f(-1, -2, -3), new Point3f(1, 2, 3));
        Light[] lights = [
            new SpotLight(t, default, white, 1, 60, 30),
            new GoniometricLight(t, default, white, 1, map),
            new ProjectionLight(t, default, White(), RGBColorSpace.sRGB, 1, 45),
            new DistantLight(t, white, 3),
            new ImageInfiniteLight(t, White(), RGBColorSpace.sRGB, 1, "unit")
        ];
        foreach (Light light in lights)
        {
            light.Preprocess(bounds);
            // Exercise both the spotlight core and its smooth falloff.
            foreach (Float u in new Float[] { .125f, .875f })
            {
                var s = light.SampleLe(new Point2f(.375f, .625f), new Point2f(u, .5f), ref lambda, .375f);
                Assert.True(s.HasValue);
                var sample = s.Value;
                Assert.Equal(.375f, sample.ray.time);
                Assert.True(sample.L.IsNonZero());
                light.PDF_Le(sample.ray, out Float pos, out Float dir);
                if (light.Type() == LightType.DeltaPosition)
                {
                    Assert.Equal(1, sample.pdfPos);
                    Assert.Equal(0, pos);
                    // Transforming the ray advances its origin past the rounding error.
                    Assert.InRange(Distance(new Point3f(2, -1, 3), sample.ray.o), 0, 64 * MachineEpsilon);
                }
                else
                {
                    Assert.Equal(sample.pdfPos, pos);
                    Assert.Equal(1, pos * Pi * 14, 1e-5f);
                }
                if (light.Type() == LightType.DeltaDirection)
                {
                    Assert.Equal(1, sample.pdfDir);
                    Assert.Equal(0, dir);
                    Assert.Equal(1, light.Phi(lambda)[0] * pos / 3, 1e-5f);
                }
                else
                {
                    Assert.True(dir > 0);
                    Assert.Equal(1, dir / sample.pdfDir, 1e-5f);
                }
            }
        }
    }

    [Fact]
    public void InfiniteLightEndpointsUseRoundedOffset()
    {
        Transform t = RotateX(6.125f) * RotateY(13.5f);
        Light[] lights = [new DistantLight(t, new ConstantSpectrum(1), 1),
                          new UniformInfiniteLight(t, new ConstantSpectrum(1), 1),
                          new ImageInfiniteLight(t, White(), RGBColorSpace.sRGB, 1, "unit"),
                          new PortalImageInfiniteLight(t, White(), RGBColorSpace.sRGB, 1, "unit",
                              [new(-2, -2, 3), new(-2, 2, 3), new(2, 2, 3), new(2, -2, 3)])];
        Bounds3f bounds = new(new Point3f(-3.21f, -4.62f, -5.06f), new Point3f(2.91f, 3.12f, 4.87f));
        bounds.BoundingSphere(out _, out Float radius);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        foreach (Light light in lights)
        {
            light.Preprocess(bounds);
            for (int i = 1; i < 16; ++i)
            {
                Point3f p = new(.131f * i, .147f, .053f * i);
                LightSampleContext ctx = new(new Point3fi(p), default, default);
                Assert.True(light.TrySampleLi(ctx, new Point2f(i / 16f, .43f), lambda, false, out LightLiSample li));
                Vector3f offset = li.wi * (2 * radius);
                Assert.Equal(p + offset, li.pLight.p());
            }
        }
    }

    [Fact]
    public void ImageLightKeepsDecodedBytePrecisionAndSpectralScale()
    {
        foreach (ColorEncoding encoding in new[] { ColorEncoding.Linear, ColorEncoding.sRGB })
        {
            Image image = new(new byte[] { 17, 98, 143 }, new Point2i(1, 1), ["R", "G", "B"], encoding);
            RGB rgb = new(image.GetChannel(default, 0), image.GetChannel(default, 1), image.GetChannel(default, 2));
            var lambda = SampledWavelengths.SampleUniform(.25f);
            var spectrum = new RGBIlluminantSpectrum(RGBColorSpace.sRGB, rgb).Sample(lambda);
            foreach (Float scale in new Float[] { 1, 1.357f })
            {
                ImageInfiniteLight light = new(new Transform(), image, RGBColorSpace.sRGB, scale, "unit");
                light.Preprocess(new Bounds3f(new Point3f(-1, 0, 0), new Point3f(1, 0, 0)));
                Point2f uv = new(.23f, .35f);
                Assert.True(light.TrySampleLi(default, uv, lambda, false, out LightLiSample li));
                var le = light.SampleLe(uv, new Point2f(.5f, .5f), ref lambda, .375f);
                Assert.True(le.HasValue);
                SampledSpectrum expected = scale * spectrum;
                Assert.Equal(expected, li.L);
                Assert.Equal(expected, le.Value.L);
                Assert.Equal(expected, light.Le(new Ray(default, new Vector3f(0, 0, 1)), lambda));
                Assert.Equal(4 * Pi * Pi * scale * spectrum, light.Phi(lambda));
            }
        }
    }

    [Fact]
    public void ConstantHalfImageKeepsUniformCompensatedDensity()
    {
        ImageInfiniteLight light = new(new Transform(), White(PixelFormat.Half, 8), RGBColorSpace.sRGB, 1, "unit");
        var lambda = SampledWavelengths.SampleUniform(.25f);
        foreach (bool compensated in new[] { false, true })
        {
            Assert.True(light.TrySampleLi(default, new Point2f(.23f, .35f), lambda, compensated, out LightLiSample li));
            Assert.Equal(1 / (4 * Pi), li.pdf);
            Assert.Equal(li.pdf, light.PDF_Li(default, li.wi, compensated));
        }
    }

    [Fact]
    public void ProjectionAreaAndDensity()
    {
        // MPFR reference for 4 tan^2(Radians(fov) / 2), rounded after each Float operation.
        (Float fov, Float area)[] cases =
#if PBRT_FLOAT_AS_DOUBLE
            [(87.05493421739538, 3.6090582781471054), (144, 37.8885438199983)];
#else
            [(144, 37.888553619384766f), (90.012f, 4.001676559448242f)];
#endif
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (var (fov, area) in cases)
        {
            ProjectionLight light = new(new Transform(), default, White(), RGBColorSpace.sRGB, 1, fov);
            var le = light.SampleLe(new Point2f(.5f, .5f), default, ref lambda, 0);
            Assert.True(le.HasValue);
            Assert.Equal(new Vector3f(0, 0, 1), le.Value.ray.d);
            Assert.Equal(1 / area, le.Value.pdfDir);
            light.PDF_Le(le.Value.ray, out _, out Float density);
            Assert.Equal(1 / area, density);
            Assert.Equal(area * le.Value.L[0], light.Phi(lambda)[0]);
        }
    }

    [Fact]
    public void PortalSampledEdgesKeepTheirSupport()
    {
        PortalImageInfiniteLight portal = new(new Transform(), White(), RGBColorSpace.sRGB, 1, "unit",
            [new(-1, -1, 1), new(-1, 1, 1), new(1, 1, 1), new(1, -1, 1)]);
        Bounds3f scene = new(new Point3f(-2, -2, -2), new Point3f(2, 2, 2));
        portal.Preprocess(scene);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        LightSampleContext ctx = new(new Point3f(0, -1, -.5f), default, default);
        Assert.True(portal.TrySampleLi(ctx, new Point2f(0, 5f / 16), lambda, false, out var li));
        Assert.True(li.pdf > 0);
        Assert.True(FMath.Abs(li.pdf - portal.PDF_Li(ctx, li.wi, false)) <= 1e-5f * li.pdf);
        Assert.True(portal.Le(new Ray(ctx.p(), li.wi), lambda)[0] > 0);

        Float z = sizeof(Float) == 4 ? (Float)1 / (1 << 15) : (Float)1 / (1 << 30);
        Vector3f grazing = Normalize(new Vector3f(1, 0, z));
        portal.PDF_Le(new Ray(default, -grazing), out _, out Float pdfDir);
        Assert.True(FMath.Abs(pdfDir * Sqr(Pi) * grazing.z - 1) <= 1e-5f);
        foreach (Point2f u in new Point2f[] { new(0, 0), new(0, 1), new(1, 0),
                                                new(0, .5f), new(OneMinusEpsilon, .5f) })
        {
            var le = portal.SampleLe(u, new Point2f(.5f, .5f), ref lambda, 0);
            Assert.True(le.HasValue);
            Assert.True(le.Value.ray.d.x * (u.x == 0 ? 1 : -1) > 0);
            if (u.y != .5f)
                Assert.Equal(FMath.Abs(le.Value.ray.d.x), FMath.Abs(le.Value.ray.d.y));
            Assert.True(le.Value.pdfDir > 0);
            portal.PDF_Le(le.Value.ray, out _, out pdfDir);
            Assert.True(FMath.Abs(le.Value.pdfDir - pdfDir) <= 1e-5f * le.Value.pdfDir);
        }
    }

    [Fact]
    public void PortalResolvesDistantApertureEdges()
    {
        Float large = sizeof(Float) == 4 ? 1L << 30 : 1L << 59;
        var lambda = SampledWavelengths.SampleUniform(.25f);
        foreach (Float radius in new Float[] { 1, large })
        foreach (bool rotated in new[] { false, true })
        {
            Point3f Corner(Float x, Float y) => rotated ? new(3 * x, 4 * x, y) : new(x, y, 0);
            Float h = radius / large;
            for (int side = -2; side <= 1; ++side)
            {
                Float lo = h * side, hi = h * (side + 1);
                PortalImageInfiniteLight portal = new(new Transform(), White(), RGBColorSpace.sRGB, 1, "unit",
                    [Corner(lo, -h), Corner(lo, h), Corner(hi, h), Corner(hi, -h)]);
                portal.Preprocess(new Bounds3f(new Point3f(0, 0, -radius), new Point3f(0, 0, radius)));
                var sample = portal.SampleLe(new(.625f, .5f), new(.5f, .5f), ref lambda, 0);
                Assert.True(sample.HasValue);
                Assert.Equal(new Point3f(), sample.Value.ray.o + radius * sample.Value.ray.d);
                Assert.True(sample.Value.pdfPos > 0 && sample.Value.pdfDir > 0);
                Assert.Equal(lo <= 0 && hi >= 0, sample.Value.L[0] > 0);
            }
        }
    }

    [Theory]
    [InlineData(1)]
    [InlineData(5)]
    public void PortalEmissionCrossesApertureBeforeScattering(int z)
    {
        PortalImageInfiniteLight portal = new(new Transform(), White(), RGBColorSpace.sRGB, 1, "unit",
            [new(-1, -1, z), new(-1, 1, z), new(1, 1, z), new(1, -1, z)]);
        portal.Preprocess(new Bounds3f(new Point3f(-2, -2, -2), new Point3f(2, 2, 2)));
        var lambda = SampledWavelengths.SampleUniform(.25f);
        Point2f center = new(.5f, .5f);
        var hit = portal.SampleLe(center, center, ref lambda, 0);
        Assert.True(hit.HasValue);
        Assert.True(hit.Value.L[0] > 0 && hit.Value.pdfDir > 0 && hit.Value.pdfPos > 0);
        Assert.Equal(z == 5, portal.OnReceiverSide(hit.Value.ray.o));
        Assert.True(portal.OnReceiverSide(default));
        Assert.False(portal.OnReceiverSide(new Point3f(0, 0, z)));
        Assert.False(portal.OnReceiverSide(new Point3f(0, 0, z + 1)));
        Assert.True(portal.Le(new Ray(default, -hit.Value.ray.d), lambda)[0] > 0);

        // Disk points outside the opening retain their proposal density.
        foreach (Point2f disk in new Point2f[] { new(.125f, .5f), new(.875f, .5f),
                                                 new(.5f, .125f), new(.5f, .875f) })
        {
            var miss = portal.SampleLe(center, disk, ref lambda, 0);
            Assert.True(miss.HasValue);
            Assert.Equal(0, miss.Value.L[0]);
            Assert.Equal(hit.Value.pdfPos, miss.Value.pdfPos);
            Assert.Equal(hit.Value.pdfDir, miss.Value.pdfDir);
            portal.PDF_Le(miss.Value.ray, out Float pos, out Float dir);
            Assert.Equal(pos, miss.Value.pdfPos);
            Assert.Equal(dir, miss.Value.pdfDir);
        }
        var tilted = portal.SampleLe(new Point2f(.625f, .5f), center, ref lambda, 0);
        Assert.True(tilted.HasValue);
        Assert.Equal(z == 1, tilted.Value.L[0] > 0);
        Assert.Equal(portal.Le(new Ray(default, -tilted.Value.ray.d), lambda)[0], tilted.Value.L[0]);
    }

    [Fact]
    public void PortalDirectAndEmissionDensitiesUseDifferentWindows()
    {
        PortalImageInfiniteLight portal = new(new Transform(), White(), RGBColorSpace.sRGB, 1, "unit",
            [new(-1, -1, 1), new(-1, 1, 1), new(1, 1, 1), new(1, -1, 1)]);
        Bounds3f scene = new(new Point3f(-2, -2, -2), new Point3f(2, 2, 2));
        portal.Preprocess(scene);
        LightSampleContext shifted = new(new Point3f(-2, 0, 0), default, default);
        Vector3f axis = new(0, 0, 1), outside = Normalize(new Vector3f(2, 0, 1));

        // Only one quarter of the map is visible from the origin.
        Assert.True(FMath.Abs(portal.PDF_Li(default, axis, false) - 4 / Sqr(Pi)) < 1e-7f);
        Assert.Equal(0, portal.PDF_Li(default, outside, false));
        Assert.Equal(0, portal.PDF_Li(default, outside, true));
        Assert.True(portal.PDF_Li(shifted, outside, false) > 0);
        Assert.Equal(0, portal.PDF_Li(shifted, axis, false));

        // The light subpath samples the entire map independently of the receiver.
        var lambda = SampledWavelengths.SampleUniform(.25f);
        var le = portal.SampleLe(new(.5f, .5f), new(.5f, .5f), ref lambda, 0);
        Assert.True(le.HasValue);
        Assert.True(FMath.Abs(le.Value.pdfDir - 1 / Sqr(Pi)) < 1e-7f);
        List<Light> lights = [portal];
        Assert.Equal(le.Value.pdfDir, Bdpt.InfiniteLightDensity(lights, new UniformLightSampler([portal]), le.Value.ray.d));

        UniformInfiniteLight sky = new(new Transform(), new ConstantSpectrum(1), 1);
        sky.Preprocess(scene);
        lights.Add(sky);
        portal.PDF_Le(new Ray(default, -outside), out _, out Float pdfDir);
        Assert.True(pdfDir > 0);
        UniformLightSampler both = new([portal, sky]);
        Assert.Equal((pdfDir + UniformSpherePDF()) / 2, Bdpt.InfiniteLightDensity(lights, both, -outside));
        Assert.Equal(UniformSpherePDF() / 2, Bdpt.InfiniteLightIncidentDensity(lights, both, default, outside));
        Float shiftedPDF = portal.PDF_Li(shifted, outside, false);
        Assert.Equal((shiftedPDF + UniformSpherePDF()) / 2,
            Bdpt.InfiniteLightIncidentDensity(lights, both, shifted, outside));
        Assert.Equal((shiftedPDF + UniformSpherePDF()) / 2,
            Bdpt.InfiniteLightIncidentDensity(lights, both, default, outside, portal, shiftedPDF));
    }

    [Fact]
    public void PortalSlopesAndDensity()
    {
        PortalImageInfiniteLight light = new(new Transform(), White(), RGBColorSpace.sRGB, 1, "unit",
            [new(-2, -2, 1), new(-2, 2, 1), new(2, 2, 1), new(2, -2, 1)]);
        light.Preprocess(new Bounds3f(new Point3f(-2, -2, -2), new Point3f(2, 2, 2)));
        var lambda = SampledWavelengths.SampleUniform(.25f);
        // MPFR slopes after rounding u * Pi and the subtraction in Float.
        (Float u, Float slope)[] cases =
#if PBRT_FLOAT_AS_DOUBLE
            [(.5, 0), (.4806804656982422, -.06076874481848371), (.5116128921508789, .036499171663359704),
             (.40949153900146484, -.2922598678001966), (.720001220703125, .8272784055050442),
             (.16610336303710938, -1.739151261179941), (.9722042083740234, 11.422606980130448),
             (.01731586456298828, -18.36442137922555), (.9826841354370117, 18.36442137922555),
             (1.0 / 4096, -1303.7970381450907), (1 - 1.0 / 4096, 1303.7970381450907)];
#else
            [(.5f, 0), (.25f, -1), (.75f, .99999994f), (.249965637922287f, -1.000216007232666f),
             (.7500388026237488f, 1.000244140625f), (.24996116757392883f, -1.000244140625f),
             (.24996115267276764f, -1.0002442598342896f), (1f / 32, -10.153170585632324f),
             (1 - 1f / 32, 10.153170585632324f)];
#endif
        foreach (var (u, slope) in cases)
        {
            Assert.Equal(slope, FMath.Tan(-Pi / 2 + u * Pi));
            foreach (bool vertical in new[] { false, true })
            {
                Point2f uv = vertical ? new(.5f, u) : new(u, .5f);
                var le = light.SampleLe(uv, new Point2f(.5f, .5f), ref lambda, .375f);
                Assert.True(le.HasValue);
                Vector3f dir = vertical ? new(0, slope, 1) : new(slope, 0, 1);
                Assert.Equal(-Normalize(dir), le.Value.ray.d);
                light.PDF_Le(le.Value.ray, out Float pos, out Float pdf);
                Assert.Equal(le.Value.pdfPos, pos);
                Assert.True(pdf > 0 && FMath.Abs(pdf - le.Value.pdfDir) < 1e-6f);
                Assert.True(light.TrySampleLi(default, uv, lambda, true, out LightLiSample li));
                Assert.True(li.pdf > 0 && FMath.Abs(li.pdf - light.PDF_Li(default, li.wi, true)) < 1e-6f);
            }
        }
#if PBRT_FLOAT_AS_DOUBLE
        // At the horizon a single direction cosine can round to one.
        // Corner directions keep both terms of the Jacobian nonzero.
        foreach (Float v in new Float[] { 0, 1 })
        {
            var le = light.SampleLe(new Point2f(0, v), new Point2f(.5f, .5f), ref lambda, .375f);
            Assert.True(le.HasValue);
            const Float slope = 1.633123935319537e16;
            Assert.Equal(-Normalize(new Vector3f(-slope, v == 1 ? slope : -slope, 1)), le.Value.ray.d);
            Assert.True(Float.IsFinite(le.Value.pdfDir) && le.Value.pdfDir > 0);
            light.PDF_Le(le.Value.ray, out Float pos, out Float pdf);
            Assert.Equal(le.Value.pdfPos, pos);
            Assert.True(FMath.Abs(pdf / le.Value.pdfDir - 1) < 1e-12);
        }
#endif
    }
}
