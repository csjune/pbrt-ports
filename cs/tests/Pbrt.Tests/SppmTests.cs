// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class SppmTests
{
    [Fact]
    public void InvalidRadiusReportsSceneLocation()
    {
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), """
            Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            Camera "perspective"
            Sampler "independent"
            WorldBegin
            """);
        FileLoc loc = new("radius.pbrt") { line = 17, column = 3 };
        foreach (Float r in new Float[] { 0, -0f, -1, Float.NaN, Infinity, -Infinity })
        {
            ParsedParameter radius = new(loc) { type = "float", name = "radius", floats = [r] };
            ParameterDictionary parameters = new([radius], RGBColorSpace.sRGB);
            var error = Assert.Throws<FatalErrorException>(() =>
                SPPMIntegrator.Create(parameters, RGBColorSpace.sRGB, scene.GetCamera(), scene.GetSampler(),
                                      null, [], loc));
            Assert.Contains("radius.pbrt:17:3", error.Message);
            Assert.Contains("SPPM radius must be finite and positive", error.Message);
        }
    }

    [Fact]
    public void GridIncludesRoundedBoundaryWithoutIncreasingRadius()
    {
        SPPMPixel p = new() { radius = 1 };
        p.vp.p = new Point3f(0, 0, -1);
        Bounds3f bounds = p.GridBounds();
        Point3i res = SPPMIntegrator.GridResolution(bounds, p.radius);
        Float ulp = NextFloatUp((Float)1) - 1;
        // The distance rounds to one for a quarter ULP beyond the face.
        Point3f rounded = new(0, 0, ulp / 4);
        Assert.True(Inside(rounded, bounds));
        Assert.True(p.InRadius(rounded));
        Assert.False(p.InRadius(new Point3f(0, 0, ulp)));
        Assert.Equal(new Point3i(0, 0, 0), SPPMIntegrator.ToGrid(bounds.pMin, bounds, res));
        Assert.Equal(new Point3i(res.x - 1, res.y - 1, res.z - 1),
                     SPPMIntegrator.ToGrid(bounds.pMax, bounds, res));
    }

    [Fact]
    public void GridResolutionSurvivesOverflowAndCollapsedAxes()
    {
        Bounds3f box = new(default, new Point3f(Float.MaxValue, Float.MaxValue / 2, 0));
        Point3i res = SPPMIntegrator.GridResolution(box, Float.Epsilon);
        Assert.Equal(int.MaxValue, res.x);
        Assert.InRange(res.y, int.MaxValue / 2, int.MaxValue / 2 + 1);
        Assert.Equal(1, res.z);
        Assert.Equal(new Point3i(int.MaxValue - 1, res.y - 1, 0),
                     SPPMIntegrator.ToGrid(box.pMax, box, res));

        Point3i single = new(1, 1, 1);
        Assert.Equal(single, SPPMIntegrator.GridResolution(new Bounds3f(default(Point3f)), 1));
        box.pMin.x = -Float.MaxValue;
        Assert.Equal(single, SPPMIntegrator.GridResolution(box, 1));
        Assert.Equal(new Point3i(), SPPMIntegrator.ToGrid(box.pMax, box, single));
    }

    [Fact]
    public void ExtremeRadiiPreserveCameraLightAndFlux()
    {
        Float small = FloatMin, large = Float.MaxValue / 2;
        foreach (Float r in new[] { small, large, 2 * FMath.Sqrt(small), FMath.Sqrt(large) / 2 })
        {
            SPPMPixel p = new() { radius = r, Ld = new RGB(2, 4, 6) };
            Assert.True(p.InRadius(new Point3f(r, 0, 0)));
            Assert.False(p.InRadius(new Point3f(.75f * r, .75f * r, 0)));
            Assert.Equal(new RGB(1, 2, 3), p.Radiance(2, 258));

            // The small red and large green values also exercise a lost
            // intermediate product when the area itself is representable.
            RGB flux = new(.03125f, 32, 0);
            p.AddPhoton(flux);
            p.FinishPass();
            for (int c = 0; c < 2; ++c)
                Assert.InRange(FMath.Abs(p.tau[c] / flux[c] - (Float)2 / 3), 0, 16 * MachineEpsilon);
            Assert.Equal(0, p.tau.b);
            Assert.Equal(0L, p.m);
            Assert.Equal(default, p.Phi_i);
        }
    }

    private static Image Render(string text, bool forceDiffuse = false, Action<BasicScene>? render = null)
    {
        string filename = ImageTests.InTestDir($"sppm-{Guid.NewGuid():N}.pfm");
        PBRTOptions saved = Options;
        try
        {
            Options = new PBRTOptions
            {
                quiet = true, disablePixelJitter = true, disableWavelengthJitter = true,
                forceDiffuse = forceDiffuse
            };
            BasicScene scene = new();
            ParseString(new BasicSceneBuilder(scene), text.Replace("$OUT$", filename));
            if (render == null)
                RenderCPU(scene);
            else
                render(scene);
            Image image = Image.Read(filename).image;
            Assert.All(image.P32Array, v => Assert.True(float.IsFinite(v)));
            return image;
        }
        finally
        {
            Options = saved;
            File.Delete(filename);
        }
    }

    private sealed class EmptyAggregate : Primitive
    {
        public int Rays;
        public override Bounds3f Bounds() => new(new Point3f(-1, -1, -1), new Point3f(1, 1, 1));
        public override bool IntersectP(in Ray r, Float tMax) => false;
        public override ShapeIntersection? Intersect(in Ray r, Float tMax)
        {
            Interlocked.Increment(ref Rays);
            return null;
        }
    }

    [Fact]
    public void EmptyPassKeepsCameraLightAndSkipsPhotons()
    {
        EmptyAggregate empty = new();
        RGB expected = default;
        Image sky = Render("""
            Film "rgb" "string filename" "$OUT$" "integer xresolution" 1 "integer yresolution" 1
            PixelFilter "box"
            Camera "perspective"
            Sampler "independent" "integer pixelsamples" 4
            WorldBegin
            """, render: scene =>
        {
            Camera camera = scene.GetCamera();
            Film film = camera.GetFilm();
            expected = film.ToOutputRGB(new SampledSpectrum(1), film.SampleWavelengths(.5f));
            UniformInfiniteLight light = new(new Transform(), new ConstantSpectrum(1), 1);
            new SPPMIntegrator(camera, scene.GetSampler(), empty, [light], 129, 2, FloatMin, 7,
                               RGBColorSpace.sRGB).Render();
        });
        Assert.Equal(4, empty.Rays);
        Assert.True(expected.g > 0);
        for (int c = 0; c < 3; ++c)
            Assert.Equal((float)expected[c], sky.GetChannel(default, c));
    }

    [Fact]
    public void ReflectedSpotFlux()
    {
        // The mirror covers the beam throughout the shutter but misses
        // photons fired at time zero. All grid cells share one bucket.
        static Image Spot(int passes, int photons, int depth, Float radius, int targetZ) => Render($$"""
            Film "rgb" "string filename" "$OUT$" "integer xresolution" 1 "integer yresolution" 1
            PixelFilter "box"
            LookAt 0 0 1  0 0 0  0 1 0
            Camera "perspective" "float fov" 15 "float shutteropen" 0.75 "float shutterclose" 1
            Sampler "halton" "integer pixelsamples" {{passes}}
            Integrator "sppm" "integer photonsperiteration" {{photons}} "integer maxdepth" {{depth}}
                "float radius" {{FloatToString(radius)}}
            WorldBegin
            LightSource "spot" "point3 from" [0 0 1] "point3 to" [0 0 {{targetZ}}]
                "rgb I" [200 150 100] "float coneangle" 5 "float conedeltaangle" 1
            Material "diffuse" "rgb reflectance" [0.5 0.6 0.7]
            Shape "trianglemesh" "point3 P" [-5 -5 0  5 -5 0  0 5 0] "integer indices" [0 1 2]
            AttributeBegin
                ActiveTransform StartTime
                Translate 8 0 0
                ActiveTransform All
                Material "conductor" "rgb eta" [0 0 0] "rgb k" [3 3 3] "float roughness" 0
                Shape "trianglemesh" "point3 P" [-6 -6 2  6 -6 2  0 6 2] "integer indices" [0 2 1]
            AttributeEnd
            """);
        Image direct = Spot(1, 1, 1, 1, 0);
        // The smooth falloff averages 1/2 in cos(theta). All reflected
        // photons land within 3*tan(5 degrees) of the receiver.
        Float cone = 2 - FMath.Cos(Radians(4)) - FMath.Cos(Radians(5));
        void Check(int passes, int photons, int depth, Float radius, Float weight)
        {
            Image result = Spot(passes, photons, depth, radius, 2);
            for (int c = 0; c < 3; ++c)
            {
                Float reference = direct.GetChannel(default, c);
                Assert.True(reference > 0);
                Float expected = reference * cone * weight / Sqr(radius);
                Assert.InRange(FMath.Abs(result.GetChannel(default, c) - expected), 0, expected * 5e-5f);
            }
        }
        Check(1, 1, 1, 1, 0);
        Check(1, 1, 2, 1, 1);
        Check(1, 257, 2, .5f, 1);
        // Inverse areas at equal hit counts scale as 1, 3/2, 15/8, 35/16.
        Check(4, 257, 2, .5f, 105f / 64);
    }

    [Fact]
    public void ForcedDiffusePhotonStreamIsIndependentOfCropAndReplay()
    {
        // The full sphere generates more than 4096 deposits per block,
        // while the crop fits in the log. A camera sample cannot provide
        // the random stream for the material at a photon intersection.
        static Image Sphere(string crop, int depth) => Render($$"""
            Film "rgb" "string filename" "$OUT$" "integer xresolution" 16 "integer yresolution" 8 {{crop}}
            PixelFilter "box"
            Camera "perspective" "float fov" 36
            Sampler "independent" "integer pixelsamples" 2 "integer seed" 11
            Integrator "sppm" "integer photonsperiteration" 129 "integer maxdepth" {{depth}}
                "float radius" 8 "integer seed" 7
            WorldBegin
            LightSource "point" "point3 from" [0 0 0] "rgb I" [6 5 4]
            Material "conductor" "float roughness" 0.43
            ReverseOrientation
            Shape "sphere" "float radius" 1
            """, forceDiffuse: true);
        // A single conductor sample can have zero reflectance. Include
        // several pixels while bounding the log at 9 * 5 * 64 entries.
        const string crop = "\"integer pixelbounds\" [6 9 2 5]";
        Image full = Sphere("", 6), pixel = Sphere(crop, 6), direct = Sphere(crop, 1);
        Assert.Equal(new Point2i(3, 3), pixel.Resolution());
        bool hasIndirect = false;
        foreach (Point2i p in new Bounds2i(default, pixel.Resolution()))
        {
            for (int c = 0; c < 3; ++c)
                Assert.Equal(full.GetChannel(p + new Vector2i(6, 2), c), pixel.GetChannel(p, c));
            hasIndirect |= pixel.GetChannel(p, 1) > direct.GetChannel(p, 1);
        }
        Assert.True(hasIndirect);
    }
}
