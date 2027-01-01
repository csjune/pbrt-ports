// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/lights_test.cpp, plus a few checks of Light.Create().

namespace Pbrt.Tests;

[Collection("Options")]
public class LightsTests
{
    [Fact]
    public void SpotLight_Power()
    {
        ConstantSpectrum I = new(10);
        Transform id = new();
        SpotLight light = new(id, new MediumInterface(), I, 1f /* scale */, 60 /* total width */,
                              40 /* falloff start */);

        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        SampledSpectrum phi = light.Phi(lambda);

        int nSamples = 1024 * 1024;
        double phiSampled = 0;
        for (int i = 0; i < nSamples; ++i)
        {
            Vector3f w = SampleUniformSphere(new Point2f(RadicalInverse(0, (ulong)i), RadicalInverse(1, (ulong)i)));
            phiSampled += light.I(w, lambda)[0];
        }
        phiSampled /= nSamples * UniformSpherePDF();

        Assert.True(Math.Abs(phiSampled - phi[0]) < 1e-3, $" qmc: {phiSampled}, closed-form: {phi[0]}");
    }

    [Fact]
    public void SpotLight_Sampling()
    {
        ConstantSpectrum I = new(10);
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);

        int[][] widthStart = [[50, 0], [40, 10], [60, 5], [70, 70]];
        Transform id = new();
        foreach (int[] ws in widthStart)
        {
            SpotLight light = new(id, new MediumInterface(), I, 1f /* scale */, ws[0] /* total width */,
                                  ws[1] /* falloff start */);

            RNG rng = new();
            for (int i = 0; i < 100; ++i)
            {
                Point2f u1 = new(rng.Uniform<Float>(), rng.Uniform<Float>());
                Point2f u2 = new(rng.Uniform<Float>(), rng.Uniform<Float>());
                LightLeSample? lso = light.SampleLe(u1, u2, ref lambda, 0 /* time */);
                Assert.True(lso.HasValue);
                LightLeSample ls = lso.Value;
                Assert.True(ls.ray.o == new Point3f(0, 0, 0));
                Assert.Equal(1, ls.pdfPos);
                // Importance should be perfect, so a single sample should
                // compute power with zero variance.
                Assert.True(FMath.Abs(light.Phi(lambda)[0] - (ls.L / ls.pdfDir)[0]) < 1e-3f);
            }
        }
    }

    private static Image MakeLightImage(Point2i res)
    {
        Image image = new(PixelFormat.Float, res, ["R", "G", "B"]);
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
            {
                Float val = 0;
                if (((x >= 30 && x <= 200) || x > 400) && y >= 40 && y <= 220)
                {
                    val = (Float)(.2 + FMath.Sin(100 * x * y / (Float)(res[0] * res[1])));
                    val = FMath.Max(0, val);
                }
                image.SetChannels(new Point2i(x, y), [val, val, val]);
            }
        return image;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void GoniometricFilePowerAndRelativeIntensity(bool rgb)
    {
        string file = ImageTests.InTestDir($"gonio-{Guid.NewGuid():N}.exr");
        try
        {
            // Both maps give cell weights 1, 2, 3, 4. Change the RGB
            // proportions per cell to catch selecting a single channel.
            Image map = rgb ? new Image([3f, 0, 0, 0, 6, 0, 0, 0, 9, 4, 4, 4], new(2, 2), ["R", "G", "B"])
                            : new Image([1f, 2, 3, 4], new(2, 2), ["Y"]);
            Assert.True(map.Write(file));
            ParameterDictionary parameters = Dict(
                new ParsedParameter(new()) { type = "string", name = "filename", strings = [file] },
                P("spectrum", "I", 300, 1, 830, 1), P("float", "power", 10));
            GoniometricLight light = GoniometricLight.Create(new Transform(), null, parameters, RGBColorSpace.sRGB, null);
            SampledWavelengths lambda = SampledWavelengths.SampleUniform(.5f);
            Float phi = light.Phi(lambda)[0];
            Float power = phi * SpectrumToPhotometric(new ConstantSpectrum(1));
            Assert.InRange(FMath.Abs(power / 10 - 1), 0, 32 * MachineEpsilon);
            for (int i = 0; i < 4; ++i)
            {
                Point2f uv = new((i % 2 + .5f) / 2, (i / 2 + .5f) / 2);
                Float intensity = light.I(EqualAreaSquareToSphere(uv), lambda)[0];
                // Each of the four equal-area cells covers pi steradians.
                Assert.InRange(FMath.Abs(intensity * Pi / phi - (Float)(i + 1) / 10), 0, 32 * MachineEpsilon);
            }
        }
        finally
        {
            File.Delete(file);
        }
    }

    [Fact]
    public void GoniometricLight_Power()
    {
        Image image = MakeLightImage(new Point2i(256, 256));
        image = image.SelectChannels(image.GetChannelDesc(["R"]));

        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        ConstantSpectrum I = new(10);
        GoniometricLight light = new(new Transform(), new MediumInterface(), I, 1f, image);

        SampledSpectrum phi = light.Phi(lambda);

        int sqrtSamples = 1024;
        int nSamples = sqrtSamples * sqrtSamples;
        double phiSampled = 0;
        foreach (Point2f u in Hammersley2D(nSamples))
        {
            Vector3f w = SampleUniformSphere(u);
            phiSampled += light.I(w, lambda).Average();
        }
        phiSampled /= nSamples * UniformSpherePDF();

        Assert.True(Math.Abs(phiSampled - phi[0]) < 3e-3, $" qmc: {phiSampled}, closed-form: {phi[0]}");
    }

    private static void TestPhiVsSampled(Light light, ref SampledWavelengths lambda)
    {
        double sum = 0;
        int count = 100000;
        for (int i = 0; i < count; ++i)
        {
            Point2f u1 = new(RadicalInverse(0, (ulong)i), RadicalInverse(1, (ulong)i));
            Point2f u2 = new(RadicalInverse(2, (ulong)i), RadicalInverse(3, (ulong)i));
            if (light.SampleLe(u1, u2, ref lambda, 0 /* time */) is not LightLeSample ls)
                continue;

            Assert.True(ls.ray.o == new Point3f(0, 0, 0));
            Assert.Equal(1, ls.pdfPos);
            sum += ls.L[0] / ls.pdfDir;
        }
        SampledSpectrum Phi = light.Phi(lambda);
        Assert.True(Math.Abs(sum / count - Phi[0]) / Phi[0] < 1e-2, $"{Phi[0]}, sampled {sum / count}");
    }

    [Fact]
    public void GoniometricLight_Sampling()
    {
        Image image = MakeLightImage(new Point2i(256, 256));
        image = image.SelectChannels(image.GetChannelDesc(["R"]));

        ConstantSpectrum I = new(10);
        GoniometricLight light = new(new Transform(), new MediumInterface(), I, 1f, image);
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        TestPhiVsSampled(light, ref lambda);
    }

    [Fact]
    public void ProjectionLight_Power()
    {
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        foreach (Point2i res in (Point2i[])[new(512, 256), new(300, 900)])
        {
            Image image = MakeLightImage(res);

            ProjectionLight light = new(new Transform(), new MediumInterface(), image, RGBColorSpace.sRGB,
                                        10 /* scale */, 30 /* fov */);

            SampledSpectrum phi = light.Phi(lambda);

            int nSamples = 1024 * 1024;
            double phiSampled = 0;
            foreach (Point2f u in Hammersley2D(nSamples))
            {
                Vector3f w = SampleUniformSphere(u);
                phiSampled += light.I(w, lambda)[0];
            }
            phiSampled /= nSamples * UniformSpherePDF();

            Assert.True(Math.Abs(phiSampled - phi[0]) < 1e-3, $"res: {res} qmc: {phiSampled}, closed-form: {phi[0]}");
        }
    }

    [Fact]
    public void ProjectionLight_Sampling()
    {
        foreach (Point2i res in (Point2i[])[new(512, 256), new(300, 900)])
        {
            Image image = MakeLightImage(res);

            SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
            ProjectionLight light = new(new Transform(), new MediumInterface(), image, RGBColorSpace.sRGB,
                                        10 /* scale */, 30 /* fov */);

            TestPhiVsSampled(light, ref lambda);
        }
    }

    [Fact]
    public void LightBounds_Basics()
    {
        LightBounds bounds = new(new Bounds3f(new Point3f(0, 0, 0), new Point3f(.1f, .1f, .01f)),
                                 new Vector3f(0, 0, 1), 1f /* phi */,
                                 MathF.Cos(0f) /* theta_o: normal spread */,
                                 FMath.Cos(Pi / 2) /* theta_e: falloff given visible normal */,
                                 false /* two-sided */);

        // Positive importance for point on the emissive side
        {
            Interaction intr = new(new Point3f(1, 1, 1), 0f /* time */, (MediumInterface?)null);
            Assert.True(bounds.Importance(intr.p(), intr.n) > 0);
        }

        // Zero importance for point on the non-emissive side
        {
            Interaction intr = new(new Point3f(1, 1, -1), 0f /* time */, (MediumInterface?)null);
            Assert.Equal(0, bounds.Importance(intr.p(), intr.n));
        }

        // Low importance when close to the emitter's plane (since cos theta)
        {
            Interaction intrHigh = new(new Point3f(1, 1, 1), 0f /* time */, (MediumInterface?)null);
            Float impHigh = bounds.Importance(intrHigh.p(), intrHigh.n);

            Interaction intrLow = new(new Point3f(1, 1, .02f), 0f /* time */, (MediumInterface?)null);
            Float impLow = bounds.Importance(intrLow.p(), intrLow.n);

            Assert.True(impLow / impHigh < .2f);
        }
    }

    private static ParameterDictionary Dict(params ParsedParameter[] ps) => new(ps, RGBColorSpace.sRGB);

    private static ParsedParameter P(string type, string name, params Float[] v)
    {
        ParsedParameter p = new(new FileLoc()) { type = type, name = name };
        p.floats.AddRange(v);
        return p;
    }

    [Fact]
    public void Create()
    {
        CameraTransform camT = new(new AnimatedTransform(new Transform()));
        Assert.IsType<PointLight>(Light.Create("point", Dict(), new Transform(), camT, null, null));
        Assert.IsType<SpotLight>(Light.Create("spot", Dict(), new Transform(), camT, null, null));
        Assert.IsType<DistantLight>(Light.Create("distant", Dict(), new Transform(), camT, null, null));
        Assert.IsType<UniformInfiniteLight>(Light.Create("infinite", Dict(), new Transform(), camT, null, null));
        Assert.IsType<UniformInfiniteLight>(Light.Create("infinite", Dict(P("rgb", "L", 1, 2, 3)), new Transform(),
                                                         camT, null, null));
        // A portal with "L" makes a one-pixel image.
        Light portal = Light.Create("infinite",
                                    Dict(P("rgb", "L", 1, 2, 3),
                                         P("point3", "portal", 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0)),
                                    new Transform(), camT, null, null);
        Assert.IsType<PortalImageInfiniteLight>(portal);
        Assert.Equal(LightType.Infinite, portal.Type());
        Assert.Throws<FatalErrorException>(() => Light.Create("sun", Dict(), new Transform(), camT, null, null));
        Assert.Throws<FatalErrorException>(() => Light.Create("projection", Dict(), new Transform(), camT, null,
                                                              null));
    }

    [Fact]
    public void PortalUsesCurrentColorSpaceIlluminantByDefault()
    {
        CameraTransform camera = new(new AnimatedTransform(new Transform()));
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        SampledSpectrum Power(RGBColorSpace space, string? name = null)
        {
            List<ParsedParameter> parameters =
                [P("point3", "portal", 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0), P("float", "scale", 2)];
            if (name != null)
            {
                ParsedParameter emission = P("spectrum", "L");
                emission.strings.Add(name);
                parameters.Add(emission);
            }
            var light = Light.Create("infinite", new ParameterDictionary(parameters, space),
                                     new Transform(), camera, null, null);
            return Assert.IsType<PortalImageInfiniteLight>(light).Phi(lambda);
        }

        SampledSpectrum d65 = Power(RGBColorSpace.sRGB, "stdillum-D65");
        SampledSpectrum d60 = Power(RGBColorSpace.ACES2065_1, "illum-acesD60");
        Assert.True(d65[0] > 0 && d60[0] > 0);
        Assert.NotEqual(d65, d60);
        Assert.Equal(d65, Power(RGBColorSpace.sRGB));
        Assert.Equal(d60, Power(RGBColorSpace.ACES2065_1));
        Assert.Equal(d65, Power(RGBColorSpace.ACES2065_1, "stdillum-D65"));
    }

    [Fact]
    public void AreaLight()
    {
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2],
                                [new(-1, -1, 0), new(1, -1, 0), new(0, 1, 0)], null, null, null, null);
        Shape tri = Triangle.CreateTriangles(mesh)[0];
        Light light = Light.CreateArea("diffuse", Dict(P("rgb", "L", 1, 1, 1)), new Transform(),
                                       new MediumInterface(), tri, null, null);
        Assert.Equal(LightType.Area, light.Type());
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        // Emits on the side the normal faces only.
        SampledSpectrum front = light.L(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Point2f(),
                                        new Vector3f(0, 0, 1), lambda);
        SampledSpectrum back = light.L(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Point2f(),
                                       new Vector3f(0, 0, -1), lambda);
        Assert.True(front[0] > 0);
        Assert.Equal(0, back[0]);

        // A constant zero alpha makes it an invisible DeltaPosition light.
        Light invisible = Light.CreateArea("diffuse", Dict(), new Transform(), new MediumInterface(), tri,
                                           new FloatConstantTexture(0), null);
        Assert.Equal(LightType.DeltaPosition, invisible.Type());
        Assert.Throws<CheckFailedException>(() =>
            invisible.L(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Point2f(), new Vector3f(0, 0, 1), lambda));
    }

#if !PBRT_FLOAT_AS_DOUBLE
    private sealed class FixedSampleShape(Point3f p) : Shape
    {
        public override Bounds3f Bounds() => new(p, p);
        public override DirectionCone NormalBounds() => DirectionCone.EntireSphere();
        public override ShapeIntersection? Intersect(in Ray ray, Float tMax = Infinity) => null;
        public override bool IntersectP(in Ray ray, Float tMax = Infinity) => false;
        public override Float Area() => 1f;
        public override ShapeSample? Sample(Point2f u) =>
            new(new Interaction(new Point3fi(p), new Normal3f(0, -1, 0), 0, new Point2f()), 1f);
        public override Float PDF(in Interaction intr) => 1f;
        public override ShapeSample? Sample(in ShapeSampleContext ctx, Point2f u) => Sample(u);
        public override Float PDF(in ShapeSampleContext ctx, Vector3f wi) => 1f;
    }

    [Fact]
    public void DiffuseAreaLight_TrySampleLi_UsesCpuNormalize()
    {
        Point3f pLight = new(BitConverter.UInt32BitsToSingle(0x3f99a027u),
                             BitConverter.UInt32BitsToSingle(0x401a1965u),
                             BitConverter.UInt32BitsToSingle(0x3fe27bb3u));
        Shape shape = new FixedSampleShape(pLight);
        Light light = Light.CreateArea("diffuse", Dict(P("rgb", "L", 1, 1, 1)), new Transform(),
                                       new MediumInterface(), shape, null, null);
        LightSampleContext ctx = new(new Point3fi(new Point3f(0, 0, 0)), new Normal3f(0, 1, 0), new Normal3f(0, 1, 0));
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(0.5f);
        Assert.True(((DiffuseAreaLight)light).TrySampleLi(ctx, new Point2f(0.5f, 0.5f), lambda, false,
                                                          out LightLiSample sample));
        Assert.Equal(0x3ebed601u, BitConverter.SingleToUInt32Bits(sample.wi.x));
        Assert.Equal(0x3f3f6c9du, BitConverter.SingleToUInt32Bits(sample.wi.y));
        Assert.Equal(0x3f0cab9du, BitConverter.SingleToUInt32Bits(sample.wi.z));
    }
#endif

    private sealed class Iss37UnitShape : Shape
    {
        public override Bounds3f Bounds() => new(new Point3f(0, 0, 0), new Point3f(1, 1, 0));
        public override DirectionCone NormalBounds() => DirectionCone.EntireSphere();
        public override ShapeIntersection? Intersect(in Ray ray, Float tMax = Infinity) => null;
        public override bool IntersectP(in Ray ray, Float tMax = Infinity) => false;
        public override Float Area() => 1;
        public override ShapeSample? Sample(Point2f u) =>
            new(new Interaction(new Point3fi(new Point3f(0, 0, 0)), new Normal3f(0, 0, 1), 0, new Point2f()), 1);
        public override Float PDF(in Interaction intr) => 1;
        public override ShapeSample? Sample(in ShapeSampleContext ctx, Point2f u) => Sample(u);
        public override Float PDF(in ShapeSampleContext ctx, Vector3f wi) => 1;
    }

    [Fact]
    public void ImageInfiniteLight_IlluminanceChannelOrderAndAreaIlluminant()
    {
        static ParsedParameter PS(string name, string v)
        {
            ParsedParameter p = new(new FileLoc()) { type = "string", name = name };
            p.strings.Add(v);
            return p;
        }
        static void WriteExr(string path, int w, int h, string[] ch, float[] vals, RGBColorSpace? cs = null)
        {
            Image img = new(PixelFormat.Float, new Point2i(w, h), ch);
            for (int y = 0; y < h; ++y)
                for (int x = 0; x < w; ++x)
                    for (int c = 0; c < ch.Length; ++c)
                        img.SetChannel(new Point2i(x, y), c, vals[c]);
            ImageMetadata md = new() { colorSpace = cs ?? RGBColorSpace.sRGB };
            Assert.True(img.Write(path, md));
        }

        string pUnif = ImageTests.InTestDir($"iss37_unif_{Guid.NewGuid():N}.exr");
        string pBgr = ImageTests.InTestDir($"iss37_bgr_{Guid.NewGuid():N}.exr");
        string pAbgr = ImageTests.InTestDir($"iss37_abgr_{Guid.NewGuid():N}.exr");
        string pBgrz = ImageTests.InTestDir($"iss37_bgrz_{Guid.NewGuid():N}.exr");
        string pZero = ImageTests.InTestDir($"iss37_zero_{Guid.NewGuid():N}.exr");
        string pAces = ImageTests.InTestDir($"iss37_aces_{Guid.NewGuid():N}.exr");
        try
        {
            WriteExr(pUnif, 64, 64, ["R", "G", "B"], [1f, 1f, 1f]);
            WriteExr(pBgr, 16, 16, ["B", "G", "R"], [0f, 0f, 10f]);
            WriteExr(pAbgr, 16, 16, ["A", "B", "G", "R"], [0f, 0f, 0f, 10f]);
            WriteExr(pBgrz, 16, 16, ["B", "G", "R", "Z"], [0f, 0f, 10f, 0f]);
            WriteExr(pZero, 16, 16, ["R", "G", "B"], [0f, 0f, 0f]);
            WriteExr(pAces, 4, 4, ["R", "G", "B"], [1f, 1f, 1f], RGBColorSpace.ACES2065_1);

            CameraTransform camT = new(new AnimatedTransform(new Transform()));
            SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
            Ray upRay = new(new Point3f(0, 0, 0), new Vector3f(0, 0, 1));

            Light lRef = Light.Create("infinite", Dict(P("float", "illuminance", 10f)), new Transform(), camT, null, null);
            Float leRef = lRef.Le(upRay, lambda)[0];

            Float EvalInf(string fn) =>
                Light.Create("infinite", Dict(PS("filename", fn), P("float", "illuminance", 10f)),
                             new Transform(), camT, null, null).Le(upRay, lambda)[0];

            Float leImg = EvalInf(pUnif);
            Assert.InRange(leImg, leRef * 0.99f, leRef * 1.01f);

            Float leBgr = EvalInf(pBgr);
            Float leAbgr = EvalInf(pAbgr);
            Float leBgrz = EvalInf(pBgrz);
            Assert.True(Float.IsFinite(leBgr) && leBgr > 0);
            Assert.Equal(leBgr, leAbgr, leBgr * 1e-4f);
            Assert.Equal(leBgr, leBgrz, leBgr * 1e-4f);

            Float leZero = EvalInf(pZero);
            Assert.True(Float.IsFinite(leZero));
            Assert.Equal((Float)0, leZero);

            Shape shape = new Iss37UnitShape();
            RGBColorSpace sceneCS = new(RGBColorSpace.sRGB.r, RGBColorSpace.sRGB.g, RGBColorSpace.sRGB.b,
                                        new ConstantSpectrum(5f), RGBToSpectrumTable.sRGB);
            DiffuseAreaLight alAces = DiffuseAreaLight.Create(
                new Transform(), null, Dict(PS("filename", pAces)), sceneCS, null, shape, null);
            SampledSpectrum expectedAces = RGBColorSpace.ACES2065_1.illuminant.Sample(lambda) /
                                           SpectrumToPhotometric(RGBColorSpace.ACES2065_1.illuminant);
            SampledSpectrum gotAces = alAces.L(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Point2f(0.5f, 0.5f),
                                               new Vector3f(0, 0, 1), lambda);
            Assert.Equal(expectedAces[0], gotAces[0], expectedAces[0] * 1e-4f);

            DiffuseAreaLight alZero = DiffuseAreaLight.Create(
                new Transform(), null, Dict(PS("filename", pZero), P("float", "power", 10f)),
                RGBColorSpace.sRGB, null, shape, null);
            SampledSpectrum gotAZero = alZero.L(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Point2f(0.5f, 0.5f),
                                                new Vector3f(0, 0, 1), lambda);
            Assert.True(Float.IsFinite(gotAZero[0]));
            Assert.Equal((Float)0, gotAZero[0]);
        }
        finally
        {
            foreach (string fn in new[] { pUnif, pBgr, pAbgr, pBgrz, pZero, pAces })
                RemoveFile(fn);
        }
    }
}
