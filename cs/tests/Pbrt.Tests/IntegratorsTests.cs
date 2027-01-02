// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Checks of the integrators and RenderCPU(). The furnace tests render a
// diffuse sphere lit by a uniform infinite light. Since the sphere is convex,
// the expected radiance is its reflectance times the incident radiance.

namespace Pbrt.Tests;

[Collection("Options")]
public class IntegratorsTests
{
    private static Image Render(string integrator, string material, int spp = 64, bool wavefront = false,
                                bool centerOnly = false)
    {
        string fn = ImageTests.InTestDir($"render-{Guid.NewGuid():N}.pfm");
        string bounds = centerOnly ? "\"integer pixelbounds\" [7 9 7 9]" : "";
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" {{spp}}
            Integrator {{integrator}}
            Film "rgb" "integer xresolution" 16 "integer yresolution" 16 "string filename" "{{fn}}"
              "string sensor" "cie1931" {{bounds}}
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            {{material}}
            Shape "sphere" "float radius" 1
            """);
        if (wavefront)
            RenderWavefront(scene);
        else
            RenderCPU(scene);
        Image image = Image.Read(fn).image;
        Assert.True(RemoveFile(fn));
        return image;
    }

    // Average of the green channel over the center 2r x 2r pixels of the
    // image, which are covered by the sphere (it spans about 2.8 pixels from
    // the center).
    private static Float CenterAverage(Image image, int r = 2)
    {
        double sum = 0;
        int n = 0;
        int cx = image.Resolution().x / 2, cy = image.Resolution().y / 2;
        for (int y = cy - r; y < cy + r; ++y)
            for (int x = cx - r; x < cx + r; ++x)
            {
                sum += image.GetChannel(new Point2i(x, y), 1);
                ++n;
            }
        return (Float)(sum / n);
    }

    [Theory]
    [InlineData("\"path\" \"integer maxdepth\" 5")]
    [InlineData("\"path\" \"string lightsampler\" \"uniform\"")]
    [InlineData("\"simplepath\"")]
    [InlineData("\"simplepath\" \"bool samplelights\" false")]
    [InlineData("\"simplepath\" \"bool samplebsdf\" false")]
    [InlineData("\"randomwalk\"")]
    [InlineData("\"volpath\"")]
    [InlineData("\"volpath\" \"bool regularize\" true")]
    [InlineData("\"bdpt\"")]
    [InlineData("\"bdpt\" \"integer maxdepth\" 2")]
    public void Furnace(string integrator)
    {
        Image image = Render(integrator, "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]");
        // The background is the light itself.
        Float background = image.GetChannel(new Point2i(0, 0), 1);
        Assert.True(background > 0);
        Assert.Equal(0.5f, CenterAverage(image) / background, 0.04f);
    }

    // A medium that only scatters inside a uniformly lit sphere leaves the
    // radiance unchanged, so the image matches the one without the medium.
    // (It's compared with that image rather than the background since
    // simplevolpath's single-wavelength estimates are noisy; they're the same
    // wavelengths in both images.)
    [Theory]
    [InlineData("\"volpath\" \"integer maxdepth\" 100", "homogeneous")]
    [InlineData("\"simplevolpath\" \"integer maxdepth\" 100", "homogeneous")]
    [InlineData("\"volpath\" \"integer maxdepth\" 100", "cloud")]
    [InlineData("\"simplevolpath\" \"integer maxdepth\" 100", "uniformgrid")]
    public void VolumeFurnace(string integrator, string medium)
    {
        string mediumParams = medium switch
        {
            "homogeneous" => "",
            "cloud" => "\"point3 p0\" [-1 -1 -1] \"point3 p1\" [1 1 1] \"float g\" 0.5",
            _ => "\"float density\" [0.2 1 0.5 0.8] \"integer nx\" 2 \"integer ny\" 2 \"point3 p0\" [-1 -1 -1] " +
                 "\"point3 p1\" [1 1 1] \"float g\" -0.3"
        };
        Image image = Render(integrator,
            $"MakeNamedMedium \"m\" \"string type\" \"{medium}\" \"spectrum sigma_a\" [300 0 800 0] " +
            $"\"spectrum sigma_s\" [300 2 800 2] {mediumParams}\n" +
            "MediumInterface \"m\" \"\"\nMaterial \"interface\"");
        Image reference = Render(integrator, "Material \"interface\"");
        Assert.True(CenterAverage(reference) > 0);
        Assert.Equal(1f, CenterAverage(image) / CenterAverage(reference), 0.04f);
    }

    // The wavefront integrator always uses volpath's algorithm; its images
    // were compared with pbrt --wavefront's separately.
    [Theory]
    [InlineData("Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]", 0.5f)]
    [InlineData("Material \"coateddiffuse\" \"spectrum reflectance\" [300 0.5 800 0.5] \"float roughness\" 0.3", 0f)]
    [InlineData("MakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] " +
                "\"spectrum sigma_s\" [300 2 800 2] \"float g\" 0.5\nMediumInterface \"m\" \"\"\nMaterial \"interface\"",
                1f)]
    [InlineData("Material \"subsurface\" \"spectrum reflectance\" [300 0.5 800 0.5] \"float eta\" 1", 0f)]
    public void WavefrontFurnace(string material, Float expected)
    {
        // At 64 spp the reference itself differs by 0.023 between the two
        // double-precision coating estimates. Keep the same tolerance and
        // sample more paths for this high-variance material in both modes.
        int spp = material.Contains("coateddiffuse") ? 256 : 64;
        Image image = Render("\"volpath\" \"integer maxdepth\" 100", material, spp, true);
        Float background = image.GetChannel(new Point2i(0, 0), 1);
        Assert.True(background > 0);
        Float ratio = CenterAverage(image) / background;
        if (expected > 0)
            Assert.Equal(expected, ratio, 0.04f);
        else
            Assert.True(ratio > 0.1f && ratio < 1.04f, $"ratio {ratio}");

        // Volpath estimates the same radiance.
        if (!material.Contains("subsurface"))
        {
            Image volpath = Render("\"volpath\" \"integer maxdepth\" 100", material, spp);
            Assert.Equal(CenterAverage(volpath), CenterAverage(image), 0.02f);
        }
    }

    [Fact]
    public void VolumeAbsorption()
    {
        // With an absorbing medium, the radiance is the light's attenuated by
        // the transmittance along the ray's chord through the sphere.
        Image image = Render("\"volpath\"",
            "MakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0.5 800 0.5] " +
            "\"spectrum sigma_s\" [300 0 800 0]\nMediumInterface \"m\" \"\"\nMaterial \"interface\"",
            16384, centerOnly: true);
        Image reference = Render("\"volpath\"", "Material \"interface\"", 16384, centerOnly: true);
        Assert.Equal(new Point2i(2, 2), image.Resolution());
        Assert.Equal(new Point2i(2, 2), reference.Resolution());

        // Average the transmittance over the center pixels (the screen window
        // is [-1,1] for the 90 degree fov, and the camera is 3 from the
        // sphere's center).
        double expected = 0;
        const int n = 200;
        for (int i = 0; i < n; ++i)
            for (int j = 0; j < n; ++j)
            {
                double sx = -0.125 + 0.25 * (i + 0.5) / n, sy = -0.125 + 0.25 * (j + 0.5) / n;
                double d = 3 * Math.Sqrt(sx * sx + sy * sy) / Math.Sqrt(1 + sx * sx + sy * sy);
                expected += Math.Exp(-0.5 * 2 * Math.Sqrt(1 - d * d));
            }
        expected /= n * n;
        Assert.Equal((Float)expected, CenterAverage(image, 1) / CenterAverage(reference, 1), 0.02f);
    }

    [Fact]
    public void AmbientOcclusion()
    {
        // Nothing occludes a convex sphere, so AO is one everywhere it's hit
        // and zero on the background.
        Image image = Render("\"ambientocclusion\"", "Material \"diffuse\"", 16);
        // (The illuminant is normalized to 1 nit; the remaining variation is
        // from the wavelength samples.)
        Assert.Equal(1f, CenterAverage(image), 0.05f);
        Assert.Equal(0f, image.GetChannel(new Point2i(0, 0), 1));
    }

    [Fact]
    public void LightPath()
    {
        // Light tracing estimates the reflected component on the sphere.
        Image image = Render("\"lightpath\"", "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]");
        Image reference = Render("\"path\"", "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]");
        Assert.Equal(1f, CenterAverage(image) / CenterAverage(reference), 0.1f);
        // Rays that miss the sphere see the environment directly. LightPath
        // samples it with the same camera dimensions as Path.
        foreach (int x in new[] { 0, 15 })
            foreach (int y in new[] { 0, 15 })
            {
                Point2i p = new(x, y);
                Assert.True(reference.GetChannel(p, 1) > 0);
                for (int c = 0; c < 3; ++c)
                    Assert.Equal(reference.GetChannel(p, c), image.GetChannel(p, c));
            }
    }

    [Fact]
    public void SPPM()
    {
        // SPPM is biased at this sample count, so it's compared loosely with
        // the path tracer.
        const string material = "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]";
        Image image = Render("\"sppm\" \"integer photonsperiteration\" 20000 \"float radius\" 0.1", material, 16);
        Image reference = Render("\"path\"", material);
        Assert.Equal(1f, CenterAverage(image) / CenterAverage(reference), 0.15f);
        Assert.Equal(1f, image.GetChannel(new Point2i(0, 0), 1) / reference.GetChannel(new Point2i(0, 0), 1),
                     0.15f);
    }

    private static Float ImageAverage(Image image)
    {
        double sum = 0;
        for (int y = 0; y < image.Resolution().y; ++y)
            for (int x = 0; x < image.Resolution().x; ++x)
                sum += image.GetChannel(new Point2i(x, y), 1);
        return (Float)(sum / (image.Resolution().x * image.Resolution().y));
    }

    [Fact]
    public void MltZeroWeightDepthsAndChainRemainders()
    {
        // A non-reflecting emitter covers the cropped pixel. At fixed wavelengths
        // only depth zero has nonzero weight and all its paths have equal radiance.
        static Image Emitter(string integrator) => RenderScene($$"""
            Film "rgb" "integer xresolution" 5 "integer yresolution" 3
                "integer pixelbounds" [3 4 1 2] "string filename" "$OUT$" "bool savefp16" false
            PixelFilter "box"
            Camera "perspective" "float fov" 30
            Sampler "independent" "integer pixelsamples" 1
            Integrator {{integrator}}
            WorldBegin
            AreaLightSource "diffuse" "rgb L" [3 2 1]
            Material "diffuse" "spectrum reflectance" [360 0 830 0]
            Shape "trianglemesh" "point3 P" [-5 -5 1  5 -5 1  0 5 1] "integer indices" [0 2 1]
            """, wavefront: false);

        bool saved = Options.disableWavelengthJitter;
        try
        {
            Options.disableWavelengthJitter = true;
            Image direct = Emitter("\"path\" \"integer maxdepth\" 0");
            Assert.Equal(new Point2i(1, 1), direct.Resolution());
            Assert.Equal(3, direct.NChannels());
            // Five mutations leave a remainder on three chains and idle chains on eight.
            foreach (int depth in new[] { 0, 4 })
                foreach (int chains in new[] { 3, 8 })
                {
                    Image mlt = Emitter($$"""
                        "mlt" "integer maxdepth" {{depth}} "integer chains" {{chains}}
                            "integer bootstrapsamples" 7 "integer mutationsperpixel" 5
                        """);
                    Assert.Equal(direct.Resolution(), mlt.Resolution());
                    Assert.Equal(3, mlt.NChannels());
                    for (int c = 0; c < 3; ++c)
                    {
                        Float expected = direct.GetChannel(new Point2i(0, 0), c);
                        Float actual = mlt.GetChannel(new Point2i(0, 0), c);
                        Assert.True(expected > 0);
                        Assert.True(FMath.Abs(actual - expected) <= expected * 1e-5f,
                            $"depth={depth}, chains={chains}, channel={c}, expected={expected}, actual={actual}");
                    }
                }
        }
        finally
        {
            Options.disableWavelengthJitter = saved;
        }
    }

    [Fact]
    public void MLT()
    {
        // MLT's normalization makes the image's average match the path
        // tracer's. (Its distribution among the pixels converges slowly in
        // this scene; the rendered images are the same as pbrt's.)
        const string material = "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]";
        Image image = Render("\"mlt\" \"integer bootstrapsamples\" 10000 \"integer chains\" 64 " +
                             "\"integer mutationsperpixel\" 64", material, 16);
        Image reference = Render("\"path\"", material);
        Assert.Equal(1f, ImageAverage(image) / ImageAverage(reference), 0.05f);
    }

    [Fact]
    public void DebugStartReplaysOneSample()
    {
        string path = ImageTests.InTestDir($"replay-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            Camera "perspective"
            Sampler "independent" "integer pixelsamples" 8
            Film "rgb" "integer xresolution" 16 "integer yresolution" 8
                 "integer pixelbounds" [6 10 3 5] "string filename" "{{path}}"
            PixelFilter "box"
            WorldBegin
            """);
        Camera camera = scene.GetCamera();
        UniformInfiniteLight sky = new(new Transform(), new ConstantSpectrum(1), 1);
        RandomWalkIntegrator integrator = new(0, camera, scene.GetSampler(), null, [sky]);
        Film film = camera.GetFilm();
        Point2i pixel = new(8, 4);
        Sampler reference = scene.GetSampler().Clone();
        reference.StartPixelSample(pixel, 5);
        SampledWavelengths lambda = film.SampleWavelengths(reference.Get1D());
        RGB unit = film.ToOutputRGB(new SampledSpectrum(1), lambda);
        Assert.NotEqual(default, unit);
        // A black sample of equal weight distinguishes one replay from two.
        film.AddSample(pixel, new SampledSpectrum(0), lambda, in VisibleSurface.Empty, 1);
        string debug = Options.debugStart;
        bool disable = Options.disableWavelengthJitter;
        try
        {
            Options.debugStart = "8,4,5";
            Options.disableWavelengthJitter = false;
            integrator.Render();
            Assert.False(File.Exists(path));
            for (int y = 3; y < 5; ++y)
                for (int x = 6; x < 10; ++x)
                {
                    Point2i p = new(x, y);
                    Assert.Equal(p == pixel ? unit / 2 : default, film.GetPixelRGB(p));
                }
        }
        finally
        {
            Options.debugStart = debug;
            Options.disableWavelengthJitter = disable;
            File.Delete(path);
        }
    }

    [Fact]
    public void FunctionHaltonErrorCurves()
    {
        // The first six unscrambled Halton points are (0,0), (1/2,1/3),
        // (1/4,2/3), (3/4,1/9), (1/8,4/9), (5/8,7/9).
        const double d = 4 / Math.PI, r = 2 / 1.00006866455078125;
        (string name, double[] values)[] cases =
        [
            ("step", [2, 0, 2, 0, 2, 0]),
            ("diagonal", [2, 2, 2, 2, 2, 0]),
            ("disk", [0, d, d, d, d, d]),
            ("checkerboard", [0, 0, 0, 0, 2, 2]),
            ("rotatedcheckerboard", [0, 0, r, 0, r, r]),
            // Two independent normal densities with mean 1/2 and standard
            // deviation 1/4, each normalized over the unit interval.
            ("gaussian", [.051192997719288, 2.23809544893805, 1.35747350914424,
                          .505590076865581, .88528657076984, 1.33051159983164])
        ];
        foreach (var (name, values) in cases)
        {
            string path = ImageTests.InTestDir($"curve-{Guid.NewGuid():N}.txt");
            string preview = Path.ChangeExtension(path, ".exr");
            string output = name == "step" ? $"\"string imagefilename\" \"{preview}\"" : "";
            try
            {
                BasicScene scene = new();
                ParseString(new BasicSceneBuilder(scene), $$"""
                    Camera "perspective"
                    Sampler "halton" "integer pixelsamples" 6 "string randomization" "none"
                    Integrator "function" "string function" "{{name}}" "string filename" "{{path}}"
                               "bool skipbad" false {{output}}
                    Film "rgb" "integer xresolution" 16 "integer yresolution" 8
                         "integer pixelbounds" [6 10 3 5]
                    WorldBegin
                    """);
                RenderCPU(scene);
                string[] lines = File.ReadAllLines(path);
                Assert.Equal(values.Length, lines.Length);
                double sum = 0;
                for (int i = 0; i < values.Length; ++i)
                {
                    string[] fields = lines[i].Split(' ', StringSplitOptions.RemoveEmptyEntries);
                    Assert.Equal(2, fields.Length);
                    Assert.Equal((i + 1).ToString(), fields[0]);
                    sum += values[i];
                    double error = sum / (i + 1) - 1;
                    double actual = double.Parse(fields[1], System.Globalization.CultureInfo.InvariantCulture);
                    Assert.InRange(Math.Abs(actual - error * error), 0, 2e-6);
                }
                if (name == "step")
                {
                    Image image = Image.Read(preview).image;
                    Assert.Equal(new Point2i(4, 2), image.Resolution());
                    Assert.Equal(1, image.NChannels());
                    for (int y = 0; y < 2; ++y)
                        for (int x = 0; x < 4; ++x)
                            Assert.Equal(x < 2 ? 2f : 0f, image.GetChannel(new Point2i(x, y), 0));
                }
            }
            finally
            {
                File.Delete(path);
                File.Delete(preview);
            }
        }
    }

    [Theory]
    [InlineData("step", "\"stratified\" \"integer xsamples\" 4 \"integer ysamples\" 4")]
    [InlineData("disk", "\"halton\" \"integer pixelsamples\" 16")]
    [InlineData("gaussian", "\"paddedsobol\" \"integer pixelsamples\" 16")]
    [InlineData("checkerboard", "\"independent\" \"integer pixelsamples\" 16")]
    public void Function(string function, string sampler)
    {
        // The function integrator writes the MSE of each pixel's estimate of
        // the function's integral (one) after each sample.
        string fn = ImageTests.InTestDir($"function-{Guid.NewGuid():N}.txt");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            Camera "perspective"
            Sampler {{sampler}}
            Integrator "function" "string function" "{{function}}" "string filename" "{{fn}}" "bool skipbad" false
            Film "rgb" "integer xresolution" 16 "integer yresolution" 16
            WorldBegin
            """);
        RenderCPU(scene);
        string[] lines = File.ReadAllLines(fn);
        Assert.True(RemoveFile(fn));
        Assert.Equal(16, lines.Length);
        Float[] mse = lines.Select(l => Float.Parse(l.Split(' ')[1], System.Globalization.CultureInfo.InvariantCulture))
                           .ToArray();
        Assert.Equal("16", lines[^1].Split(' ')[0]);
        Assert.True(mse.All(v => v >= 0));
        Assert.True(mse[^1] < mse[0]);
    }

    [Fact]
    public void Create()
    {
        Assert.Throws<FatalErrorException>(() => Render("\"nope\"", ""));
    }

    [Fact]
    public void BdptAndMltBufferReuseDeterminism()
    {
        // Repeated renders with BDPT (including media + maxDepth=0) and MLT must produce
        // identical results with per-thread Vertex[] reuse and no stale vertex leakage.
        const string material = "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]";
        Image bdpt1 = Render("\"bdpt\" \"integer maxdepth\" 4", material, 32);
        Image bdpt2 = Render("\"bdpt\" \"integer maxdepth\" 4", material, 32);
        for (int y = 0; y < bdpt1.Resolution().y; ++y)
            for (int x = 0; x < bdpt1.Resolution().x; ++x)
                for (int c = 0; c < bdpt1.NChannels(); ++c)
                    Assert.Equal(bdpt1.GetChannel(new Point2i(x, y), c), bdpt2.GetChannel(new Point2i(x, y), c));

        // maxDepth = 0 exercises minimal Vertex[] buffer sizes (2 camera, 1 light).
        Image bdpt0 = Render("\"bdpt\" \"integer maxdepth\" 0", material, 16);
        Assert.True(bdpt0.GetChannel(new Point2i(0, 0), 1) > 0);

        // Participating medium exercises medium vertices in reused buffers.
        Image bdptMed = Render("\"bdpt\" \"integer maxdepth\" 5",
            "MakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] " +
            "\"spectrum sigma_s\" [300 1 800 1]\nMediumInterface \"m\" \"\"\nMaterial \"interface\"", 16);
        Assert.True(CenterAverage(bdptMed) > 0);

        Image mlt1 = Render("\"mlt\" \"integer maxdepth\" 3 \"integer bootstrapsamples\" 500 \"integer chains\" 16 " +
                            "\"integer mutationsperpixel\" 16", material, 8);
        Image mlt2 = Render("\"mlt\" \"integer maxdepth\" 3 \"integer bootstrapsamples\" 500 \"integer chains\" 16 " +
                            "\"integer mutationsperpixel\" 16", material, 8);
        Assert.Equal(ImageAverage(mlt1), ImageAverage(mlt2), 1e-4f);

        Image mlt0 = Render("\"mlt\" \"integer maxdepth\" 0 \"integer bootstrapsamples\" 200 \"integer chains\" 8 " +
                            "\"integer mutationsperpixel\" 8", material, 8);
        Assert.True(ImageAverage(mlt0) > 0);

        // Direct BDPTIntegrator.Li() call outside Render() exercises the non-Render fallback allocation path.
        BasicScene directScene = new();
        ParseString(new BasicSceneBuilder(directScene), """
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" 1
            Integrator "bdpt" "integer maxdepth" 3
            Film "rgb" "integer xresolution" 4 "integer yresolution" 4
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "diffuse" "spectrum reflectance" [300 0.5 800 0.5]
            Shape "sphere" "float radius" 1
            """);
        Dictionary<string, Medium> directMedia = directScene.CreateMedia();
        NamedTextures directTextures = directScene.CreateTextures();
        Dictionary<int, List<Light>> directAreaLights = [];
        List<Light> directLights = directScene.CreateLights(directTextures, directAreaLights);
        Dictionary<string, Material?> directNamedMaterials = [];
        List<Material?> directMaterials = [];
        directScene.CreateMaterials(directTextures, directNamedMaterials, directMaterials);
        Primitive? directAccel = directScene.CreateAggregate(directTextures, directAreaLights, directMedia,
                                                             directNamedMaterials, directMaterials);
        Camera directCamera = directScene.GetCamera();
        Sampler directSampler = directScene.GetSampler().Clone();
        BDPTIntegrator bdptDirect = Assert.IsType<BDPTIntegrator>(
            directScene.CreateIntegrator(directCamera, directSampler, directAccel, directLights));
        directSampler.StartPixelSample(new Point2i(2, 2), 0, 0);
        SampledWavelengths directLambda = directCamera.GetFilm().SampleWavelengths(0.5f);
        RayDifferential directRay = new(new Point3f(0, 0, -3), new Vector3f(0, 0, 1));
        VisibleSurface vs = new();
        SampledSpectrum directL = bdptDirect.Li(directRay, ref directLambda, directSampler, false, ref vs);
        Assert.True(directL.IsNonZero());
    }

    [Fact]
    public void WavefrontRepeatedRenderDisposesSamplersCleanly()
    {
        string fn = ImageTests.InTestDir($"wf-repeat-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" 4
            Integrator "volpath" "integer maxdepth" 3
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "{{fn}}"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "diffuse" "spectrum reflectance" [300 0.5 800 0.5]
            Shape "sphere" "float radius" 1
            """);
        WavefrontPathIntegrator integrator = new(scene);
        _ = integrator.Render();
        _ = integrator.Render();
        Assert.True(integrator.camera.GetFilm().GetPixelRGB(new Point2i(4, 4)).Average() > 0);
    }

    [Fact]
    public void MaterialWorkItemCarriesPositionDifferentialsAndGeometricNormal()
    {
        MaterialEvalWorkItem w = new() { n = new Normal3f(0, 0, 1), ns = new Normal3f(0, 1, 0), faceIndex = 7 };
        Vector3f dx = new(1, 2, 3), dy = new(-4, 5, 6);
        var bump = w.GetNormalBumpEvalContext(dx, dy, 1, 2, 3, 4);
        var material = w.GetMaterialEvalContext(dx, dy, 1, 2, 3, 4, w.ns, w.dpdus);
        Assert.Equal(w.ns, bump.shading.n);
        Assert.Equal(w.ns, material.ns);
        void Check(TextureEvalContext ctx)
        {
            Assert.Equal(dx, ctx.dpdx);
            Assert.Equal(dy, ctx.dpdy);
            Assert.Equal(w.n, ctx.n);
            Assert.Equal(7, ctx.faceIndex);
            Assert.Equal(1, ctx.dudx);
            Assert.Equal(2, ctx.dudy);
            Assert.Equal(3, ctx.dvdx);
            Assert.Equal(4, ctx.dvdy);
        }
        Check(bump);
        Check(material.tex);
    }

    [Fact]
    public void MediumSampleQueuePushRayWorkItemPreservesDepth()
    {
        MediumSampleQueue queue = new(4);

        MediumSampleWorkItem sentinel = new() { depth = 999, pixelIndex = 12345, tMax = 42f };
        queue.Push(sentinel);
        queue.Reset();

        RayWorkItem r = new()
        {
            ray = new Ray(new Point3f(1, 2, 3), new Vector3f(0, 0, 1)),
            depth = 3,
            lambda = SampledWavelengths.SampleUniform(0.5f),
            pixelIndex = 7,
            beta = new SampledSpectrum(0.5f),
            r_u = new SampledSpectrum(1f),
            r_l = new SampledSpectrum(0.25f),
            specularBounce = true,
            anyNonSpecularBounces = true,
            etaScale = 1.5f
        };

        int idx = queue.Push(r, Infinity);
        Assert.Equal(0, idx);
        MediumSampleWorkItem @out = queue[idx];
        Assert.Equal(3, @out.depth);
        Assert.Equal(7, @out.pixelIndex);
        Assert.Equal(Infinity, @out.tMax);
        Assert.True(@out.specularBounce);
        Assert.True(@out.anyNonSpecularBounces);
        Assert.Equal((Float)1.5f, @out.etaScale);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void WavefrontMediumMaxDepthEmitsRadiance(bool disableTiled)
    {
        // With maxdepth=0 inside a participating medium, camera rays at depth == maxDepth
        // must still accumulate emission from both hit area lights and escaped infinite lights.
        string fn = ImageTests.InTestDir($"wf-maxdepth-{disableTiled}-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            LookAt 0 0 -3  0 0 0  0 1 0
            MakeNamedMedium "m" "string type" "homogeneous"
              "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 0 800 0]
            MediumInterface "" "m"
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" 8
            Integrator "volpath" "integer maxdepth" 0
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "{{fn}}"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            AttributeBegin
              MediumInterface "" "m"
              AreaLightSource "diffuse" "spectrum L" [300 1 800 1] "float scale" 2
              Material "diffuse" "spectrum reflectance" [300 0.5 800 0.5]
              Shape "sphere" "float radius" 1
            AttributeEnd
            """);
        bool oldPartial = Options.writePartialImages;
        try
        {
            if (disableTiled)
                Options.writePartialImages = true;
            RenderWavefront(scene);
        }
        finally
        {
            Options.writePartialImages = oldPartial;
        }
        Image img = Image.Read(fn).image;
        Assert.True(RemoveFile(fn));

        // Center hits emissive sphere (scale=2 -> ~2.0), corners escape to infinite light (L=1 -> ~1.0).
        Assert.True(img.GetChannel(new Point2i(4, 4), 1) > 1.5f);
        Assert.True(img.GetChannel(new Point2i(0, 0), 1) > 0.5f);
    }

    [Fact]
    public void BdptCropWindowMatchesFullRender()
    {
        Image renderBdpt(string crop)
        {
            string fn = ImageTests.InTestDir($"bdpt-crop-{Guid.NewGuid():N}.pfm");
            BasicScene scene = new();
            ParseString(new BasicSceneBuilder(scene), $$"""
                LookAt 0 0 -3  0 0 0  0 1 0
                Camera "perspective" "float fov" 90
                Sampler "independent" "integer pixelsamples" 64
                Integrator "bdpt" "integer maxdepth" 3
                Film "rgb" "integer xresolution" 16 "integer yresolution" 16 {{crop}}
                  "string filename" "{{fn}}" "string sensor" "cie1931"
                PixelFilter "box"
                WorldBegin
                LightSource "point" "point3 from" [0 0 -2.5] "float power" 500
                Material "diffuse" "spectrum reflectance" [300 0.5 800 0.5]
                Shape "sphere" "float radius" 1
                """);
            RenderCPU(scene);
            Image img = Image.Read(fn).image;
            Assert.True(RemoveFile(fn));
            return img;
        }

        Image full = renderBdpt("");
        Image crop = renderBdpt("\"float cropwindow\" [0.25 0.75 0.25 0.75]");

        double fullSum = 0, cropSum = 0;
        for (int y = 0; y < 8; ++y)
            for (int x = 0; x < 8; ++x)
            {
                fullSum += full.GetChannel(new Point2i(x + 4, y + 4), 1);
                cropSum += crop.GetChannel(new Point2i(x, y), 1);
            }
        double fullMean = fullSum / 64.0;
        double cropMean = cropSum / 64.0;
        Assert.True(fullMean > 0.1);
        Assert.True(Math.Abs(cropMean - fullMean) / fullMean < 0.08,
                    $"BDPT crop mean {cropMean} diverged from full mean {fullMean}");
    }

    [Fact]
    public void VolPathMultipleInfiniteLightsMIS()
    {
        // Two uniform infinite lights of radiance 1 each over a diffuse sphere of reflectance 0.5:
        // expected reflected radiance is 0.5 * (1 + 1) = 1.0.
        // Previously VolPathIntegrator mutated r_l *= p_l inside the infiniteLights loop,
        // corrupting the MIS weight of the second infinite light.
        string fn = ImageTests.InTestDir($"volpath-2inf-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "integer maxdepth" 3
            Film "rgb" "integer xresolution" 16 "integer yresolution" 16 "string filename" "{{fn}}"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "diffuse" "spectrum reflectance" [300 0.5 800 0.5]
            Shape "sphere" "float radius" 1
            """);
        RenderCPU(scene);
        Image img = Image.Read(fn).image;
        Assert.True(RemoveFile(fn));
        Float avg = CenterAverage(img);
        Assert.InRange(avg, (Float)0.92f, (Float)1.08f);
    }

    [Theory]
    [InlineData("volpath", false, false)]
    [InlineData("bdpt", false, false)]
    [InlineData("volpath", true, false)]
    [InlineData("volpath", true, true)]
    public void MediumSamplingZeroPdfNoNaN(string integratorName, bool wavefront, bool disableTiled)
    {
        // Extreme optical depth causes T_maj[0] and null/scattering PDFs to underflow to 0;
        // every pixel must remain finite with no NaNs.
        string fn = ImageTests.InTestDir($"med-zero-{integratorName}-{wavefront}-{disableTiled}-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            LookAt 0 0 -3  0 0 0  0 1 0
            MakeNamedMedium "dense" "string type" "homogeneous"
              "rgb sigma_a" [1e4 0.1 0.1] "rgb sigma_s" [1e4 1.0 1.0]
              "rgb Le" [0.1 0.1 0.1]
            MediumInterface "" "dense"
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" 8
            Integrator "{{integratorName}}" "integer maxdepth" 3
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "{{fn}}"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "diffuse" "spectrum reflectance" [300 0.5 800 0.5]
            Shape "sphere" "float radius" 1
            """);
        bool oldPartial = Options.writePartialImages;
        try
        {
            if (disableTiled)
                Options.writePartialImages = true;
            if (wavefront)
                RenderWavefront(scene);
            else
                RenderCPU(scene);
        }
        finally
        {
            Options.writePartialImages = oldPartial;
        }
        Image img = Image.Read(fn).image;
        Assert.True(RemoveFile(fn));

        for (int y = 0; y < img.Resolution().y; ++y)
            for (int x = 0; x < img.Resolution().x; ++x)
                for (int c = 0; c < img.NChannels(); ++c)
                {
                    Float v = img.GetChannel(new Point2i(x, y), c);
                    Assert.False(IsNaN(v), $"NaN at ({x},{y}) ch {c}");
                    Assert.False(IsInf(v), $"Inf at ({x},{y}) ch {c}");
                }
    }

    [Fact]
    public void ShadingNormalAdjointBdptAndLightPathMatchPath()
    {
        // Regression test for mmp/pbrt-v4#385: Veach's adjoint shading-normal correction
        // must make BDPT and LightPath match PathIntegrator on both 1-bounce (t == 1)
        // and 2-bounce (RandomWalk + ConnectBDPT s >= 2, t >= 2) tilted-normal scenes.
        static Float renderAvg(string sceneBody, string integrator, int spp = 256)
        {
            string fn = ImageTests.InTestDir($"shading-normal-{Guid.NewGuid():N}.pfm");
            BasicScene scene = new();
            ParseString(new BasicSceneBuilder(scene), $$"""
                Sampler "independent" "integer pixelsamples" {{spp}}
                Integrator {{integrator}}
                Film "rgb" "integer xresolution" 16 "integer yresolution" 16
                  "string filename" "{{fn}}" "string sensor" "cie1931"
                PixelFilter "box"
                {{sceneBody}}
                """);
            RenderCPU(scene);
            Image img = Image.Read(fn).image;
            Assert.True(RemoveFile(fn));
            return ImageAverage(img);
        }

        // 1. Grazing tilted-normal floor (tests t == 1 camera connection)
        const string scene1B = """
            LookAt 0 0.5 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 35
            WorldBegin
            LightSource "point" "point3 from" [0 4 0.5] "float power" 500
            Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
            Shape "trianglemesh"
              "integer indices" [0 1 2 0 2 3]
              "point3 P" [-4 0 -4  -4 0 4  4 0 4  4 0 -4]
              "normal N" [0 0.5 -0.8660254  0 0.5 -0.8660254  0 0.5 -0.8660254  0 0.5 -0.8660254]
            """;
        Float path1 = renderAvg(scene1B, "\"path\" \"integer maxdepth\" 2");
        Float bdpt1 = renderAvg(scene1B, "\"bdpt\" \"integer maxdepth\" 2");
        Float lp1 = renderAvg(scene1B, "\"lightpath\" \"integer maxdepth\" 2");
        Assert.True(path1 > 0.01f, $"path1={path1}");
        Assert.InRange(bdpt1 / path1, (Float)0.97f, (Float)1.03f);
        Assert.InRange(lp1 / path1, (Float)0.95f, (Float)1.05f);

        // 2. Pure 2-bounce indirect lighting via tilted-normal wall onto flat diffuse floor
        //    (tests RandomWalk Importance bounce and ConnectBDPT s >= 2, t >= 2)
        const string scene2B = """
            LookAt 0 1.6 -2.2  0 0 -0.8  0 1 0
            Camera "perspective" "float fov" 35
            WorldBegin
            Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
            Shape "trianglemesh"
              "integer indices" [0 1 2 0 2 3]
              "point3 P" [-1.5 0 -1.5  -1.5 0 -0.05  1.5 0 -0.05  1.5 0 -1.5]
            Shape "trianglemesh"
              "integer indices" [0 1 2 0 2 3]
              "point3 P" [-1.5 0 1  -1.5 2.5 1  2.5 2.5 1  2.5 0 1]
              "normal N" [0.642788 0 -0.766044  0.642788 0 -0.766044  0.642788 0 -0.766044  0.642788 0 -0.766044]
            AttributeBegin
              Material "diffuse" "rgb reflectance" [0 0 0]
              AreaLightSource "diffuse" "spectrum L" [300 1 800 1] "float scale" 20
              Shape "trianglemesh"
                "integer indices" [0 1 2 0 2 3]
                "point3 P" [0.5 0.5 0  2 0.5 0  2 2 0  0.5 2 0]
            AttributeEnd
            """;
        Float path2 = renderAvg(scene2B, "\"path\" \"integer maxdepth\" 2");
        Float bdpt2 = renderAvg(scene2B, "\"bdpt\" \"integer maxdepth\" 2");
        Float lp2 = renderAvg(scene2B, "\"lightpath\" \"integer maxdepth\" 2");
        Assert.True(path2 > 0.01f, $"path2={path2}");
        Assert.InRange(bdpt2 / path2, (Float)0.96f, (Float)1.04f);
        Assert.InRange(lp2 / path2, (Float)0.94f, (Float)1.06f);
    }

    private static Image RenderScene(string sceneBody, bool wavefront, bool forceNonTiled = false)
    {
        string fn = ImageTests.InTestDir($"reg-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), sceneBody.Replace("$OUT$", fn));
        if (wavefront)
            RenderWavefront(scene, forceNonTiled);
        else
            RenderCPU(scene);
        Image img = Image.Read(fn).image;
        Assert.True(RemoveFile(fn));
        for (int y = 0; y < img.Resolution().y; ++y)
            for (int x = 0; x < img.Resolution().x; ++x)
                for (int c = 0; c < img.NChannels(); ++c)
                {
                    Float v = img.GetChannel(new Point2i(x, y), c);
                    Assert.False(IsNaN(v), $"NaN at ({x},{y}) ch {c}");
                    Assert.False(IsInf(v), $"Inf at ({x},{y}) ch {c}");
                }
        return img;
    }

    [Fact]
    public void BdptIsolatesSingleScatteringInFogSphere()
    {
        // Keep extinction fixed while replacing scattering with pure absorption.
        foreach (bool scatter in new[] { false, true })
        {
            string coefficients = scatter
                ? "\"spectrum sigma_a\" [360 .2 830 .2] \"spectrum sigma_s\" [360 .8 830 .8]"
                : "\"spectrum sigma_a\" [360 1 830 1] \"spectrum sigma_s\" [360 0 830 0]";
            Image image = RenderScene($$"""
                LookAt 0 0 -3 0 0 0 0 1 0
                Camera "perspective" "float fov" 90
                Film "rgb" "integer xresolution" 16 "integer yresolution" 16
                    "bool savefp16" false "string sensor" "cie1931" "string filename" "$OUT$"
                PixelFilter "box"
                Sampler "independent" "integer pixelsamples" 128
                Integrator "bdpt" "integer maxdepth" 1
                WorldBegin
                LightSource "point" "point3 from" [0 3 0] "spectrum I" [360 16 830 16]
                MakeNamedMedium "fog" "string type" "homogeneous" {{coefficients}}
                MediumInterface "fog" ""
                Material "interface"
                Shape "sphere" "float radius" 1
                """, false);
            double upper = 0, lower = 0;
            for (int y = 0; y < 16; ++y)
                for (int x = 0; x < 16; ++x)
                {
                    Point2i p = new(x, y);
                    if (!scatter || ((x is 0 or 15) && (y is 0 or 15)))
                        for (int c = 0; c < 3; ++c)
                            Assert.Equal((Float)0, image.GetChannel(p, c));
                    if (x >= 5 && x < 11 && y >= 5 && y < 11)
                    {
                        if (y < 8) upper += image.GetChannel(p, 1);
                        else lower += image.GetChannel(p, 1);
                    }
                }
            if (scatter)
            {
                Assert.True(CenterAverage(image) > 0);
                // With the light above the sphere, attenuation raises the ratio from 1.6 to 3.8.
                Assert.True(lower > 0 && upper > 2.2 * lower, $"upper={upper}, lower={lower}");
            }
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void WavefrontTracksCameraOnlyMedium(bool forceNonTiled)
    {
        // Four units of pure absorption without any shape in a medium.
        const string source = """
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
            PixelFilter "box"
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "integer maxdepth" 2
            MakeNamedMedium "fog" "string type" "homogeneous"
                "spectrum sigma_s" [360 0 830 0] "spectrum sigma_a" [360 0.25 830 0.25]
            MediumInterface "" "fog"
            Camera "perspective" "float fov" 1
            MediumInterface "" ""
            WorldBegin
            AreaLightSource "diffuse" "rgb L" [1 1 1]
            Translate 1 0 0
            ReverseOrientation
            Shape "disk" "float height" 4 "float radius" 6
            """;
        Float mean = ImageAverage(RenderScene(source, true, forceNonTiled));
        Assert.InRange(Math.Abs(mean - Math.Exp(-1)), 0, .04);
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public void FixedShadowRaySamplesTransmittance(bool wavefront, bool forceNonTiled)
    {
        // Only the five-unit connection to the point light crosses the absorber.
        // Seeding by the ray alone makes all samples either black or unattenuated.
        static string Scene(int spp, string medium) => $$"""
            Film "rgb" "integer xresolution" 1 "integer yresolution" 1 "string filename" "$OUT$"
            PixelFilter "box"
            Sampler "independent" "integer pixelsamples" {{spp}}
            Integrator "volpath" "integer maxdepth" 1
            MakeNamedMedium "fog" "string type" "homogeneous"
                "spectrum sigma_s" [360 0 830 0] "spectrum sigma_a" [360 0.2 830 0.2]
            Camera "perspective" "float fov" 20
            WorldBegin
            LightSource "point" "point3 from" [3 0 0] "rgb I" [75 75 75]
            Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
            MediumInterface "" "{{medium}}"
            Translate 1 0 0
            ReverseOrientation
            Shape "disk" "float height" 4 "float radius" 6
            """;
        PBRTOptions saved = Options;
        try
        {
            Options = new PBRTOptions { disablePixelJitter = true, disableWavelengthJitter = true, seed = 11 };
            Float reference = ImageAverage(RenderScene(Scene(1, ""), wavefront, forceNonTiled));
            Float attenuated = ImageAverage(RenderScene(Scene(2048, "fog"), wavefront, forceNonTiled));
            Assert.True(reference > 0);
            Assert.InRange(attenuated / reference, Math.Exp(-1) - .05, Math.Exp(-1) + .05);
        }
        finally
        {
            Options = saved;
        }
    }

    [Fact]
    public void WavefrontShadowUsesFilmSampleAndScatteringDepth()
    {
        ConstantSpectrum zero = new(0);
        HomogeneousMedium fog = new(new ConstantSpectrum(1), zero, 1, zero, 0, 0);
        ShadowRayWorkItem sr = new()
        {
            ray = new Ray(new Point3f(2, 3, 4), new Vector3f(1, 0, 0), medium: fog),
            tMax = 1, Ld = new SampledSpectrum(1), r_l = new SampledSpectrum(1),
            lambda = SampledWavelengths.SampleVisible(.5f), depth = 4, pixelIndex = 1
        };
        PixelSampleState pixels = new(2);
        pixels.pPixel[1] = new Point2i(57, 31);
        int savedSeed = Options.seed;
        try
        {
            Options.seed = 37;
            for (int i = 0; i < 64; ++i)
            {
                pixels.sampleIndex = i;
                pixels.L[1] = default;
                TraceTransmittance(sr, pixels, static (_, _) => default,
                                   static _ => throw new InvalidOperationException());
                // Five packed i32s, independent of the pixel's position in the queue.
                RNG rng = new(Hash(sr.ray.o), Hash(sr.ray.d) ^ Hash(57, 31, i, 4, 37));
                Float expected = SampleExponential(rng.Uniform<Float>(), 1) < 1 ? 0 : 1;
                Assert.Equal(expected, pixels.L[1][0]);
            }
        }
        finally
        {
            Options.seed = savedSeed;
        }
    }

    private static Camera MediumTestCamera()
    {
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), """
            Film "rgb" "integer xresolution" 1 "integer yresolution" 1
            Camera "perspective"
            WorldBegin
            """);
        return scene.GetCamera();
    }

    [Fact]
    public void BdptDirectConnectionUsesActualEmitterSideBeforeTracking()
    {
        Camera camera = MediumTestCamera();
        Transform id = new();
        Disk disk = new(id, id, false, 0, 1, 0, 360);
        ConstantSpectrum white = new(1), zero = new(0);
        HomogeneousMedium clear = new(zero, zero, 1, zero, 0, 0);
        DiffuseAreaLight single = new(id, default, white, 1, disk, null, new Image(), null, false);
        DiffuseAreaLight both = new(id, default, white, 1, disk, null, new Image(), null, true);
        const Float dz = 1f / 1024;

        void Check(Light light, Float z, bool connects)
        {
            // Offsetting the tilted receiver puts the sampling point above the disk
            // even when the true endpoint lies on or below its plane.
            Point3fi p = new(new Point3f(-1, 0, z), new Vector3f(0, 0, 4 * dz));
            SurfaceInteraction si = new(p, default, new Vector3f(1, 0, 1), new Vector3f(0, 1, 0),
                                        new Vector3f(-1, 0, 1), default, default, 0, false) { medium = clear };
            Assert.True(si.OffsetRayOrigin(si.wo).z > 0);
            SampledSpectrum one = new(1);
            BSDF bsdf = new(si.n, si.dpdu, new DiffuseBxDF(one));
            Interaction lens = new(si.p() + si.wo, 0, (Medium?)null);
            Vertex eye = Vertex.CreateCamera(camera, lens, one);
            Vertex receiver = Vertex.CreateSurface(si, bsdf, one, 1, eye);
            DebugMLTSampler replay = DebugMLTSampler.Create(["0.5", "0.5", "0.5", "0.125", "0.25"], 1);
            BDPTIntegrator bdpt = new(camera, replay, null, [light], 2, false, false);
            SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
            SampledSpectrum L = Bdpt.ConnectBDPT(bdpt, ref lambda, [default], [eye, receiver], 1, 2,
                new UniformLightSampler([light]), camera, replay, out _, out Float weight);
            if (connects)
            {
                Assert.True(L[0] > 0);
                Assert.True(weight > 0);
            }
            else
            {
                Assert.Equal(default(SampledSpectrum), L);
                Assert.Equal(0, weight);
            }
            // The clear medium uses two extra dimensions only if Tr is called.
            Assert.Equal(connects ? 5 : 3, replay.GetNextIndex());
        }

        Check(single, -dz, false);
        Check(single, 0, true);
        Check(single, dz, true);
        Check(both, -dz, true);
        Check(new PointLight(id, default, white, 1), -dz, true);
    }

    [Fact]
    public void BdptConnectionSeedsOnlyOnceAndOnlyInMedia()
    {
        Camera camera = MediumTestCamera();
        IndependentSampler sampler = new(64, 17);
        BDPTIntegrator bdpt = new(camera, sampler, null, [], 2, false, false);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
        ConstantSpectrum zero = new(0);
        HomogeneousMedium clear = new(zero, zero, 1, zero, 0, 0);
        HomogeneousMedium fog = new(new ConstantSpectrum(1), zero, 1, zero, 0, 0);
        Interaction from = new(new Point3f(), 0, (Medium?)null);
        Interaction to = new(new Point3f(2, 0, 0), 0, (Medium?)null);
        Sphere sphere = new(new Transform(), new Transform(), false, 1, -1, 1, 360);
        SampledSpectrum one = new(1);

        // Neither the vacuum nor an immediately blocked ray consumes an MLT dimension.
        DebugMLTSampler replay = DebugMLTSampler.Create([], 3);
        replay.StartStream(2);
        Assert.Equal(1, bdpt.Tr(from, to, lambda, replay)[0]);
        from.medium = clear;
        DiffuseMaterial opaque = new(new SpectrumConstantTexture(zero), null, null);
        bdpt.aggregate = new GeometricPrimitive(sphere, opaque, null, default, null);
        Assert.Equal(0, bdpt.Tr(from, to, lambda, replay)[0]);
        Assert.Equal(2, replay.GetNextIndex());

        // The clear inner segment consumes the first tracking variate. The outer
        // absorber continues the same stream, without a second pair of seeds.
        bdpt.aggregate = new GeometricPrimitive(sphere, null, null, new MediumInterface(clear, fog), null);
        Vertex a = Vertex.CreateCamera(camera, from, one), b = Vertex.CreateCamera(camera, to, one);
        for (int i = 0; i < 64; ++i)
        {
            sampler.StartPixelSample(new Point2i(3, 5), i);
            Sampler reference = sampler.Clone();
            RNG rng = new(Hash(reference.Get1D()), Hash(reference.Get1D()));
            _ = rng.Uniform<Float>();
            Float expected = SampleExponential(rng.Uniform<Float>(), 1) < 1 - ShadowEpsilon ? 0 : .25f;
            Assert.Equal(expected, Bdpt.G(bdpt, sampler, a, b, lambda)[0]);
            Assert.Equal(reference.Get1D(), sampler.Get1D());
        }
    }

    // A loose majorant lets the replay force a null collision before scattering.
    private sealed class LooseMajorantMedium : Medium
    {
        public override bool IsEmissive() => false;
        public override MediumProperties SamplePoint(Point3f p, in SampledWavelengths lambda) =>
            new(default, new SampledSpectrum(.5f), new HGPhaseFunction(0), default);
        public override RayMajorantIterator SampleRay(Ray ray, Float tMax, in SampledWavelengths lambda) =>
            new HomogeneousMajorantIterator(0, tMax, new SampledSpectrum(1));
    }

    [Fact]
    public void BdptRandomWalkReplaysFreeFlightAfterNullCollision()
    {
        Camera camera = MediumTestCamera();
        // Two RNG seeds, the initial distance, then null and scatter events.
        DebugMLTSampler sampler = DebugMLTSampler.Create(["0.125", "0.25", "0.5", "0.75", "0.25"], 1);
        BDPTIntegrator bdpt = new(camera, sampler, null, [], 2, false, false);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
        RayDifferential ray = new(new Point3f(), new Vector3f(0, 0, 1), medium: new LooseMajorantMedium());
        SampledSpectrum one = new(1);
        Vertex[] path = [Vertex.CreateCamera(camera, ray, one), default];
        int count = Bdpt.RandomWalk(bdpt, ref lambda, ray, sampler, camera, one, 1, 1,
                                    TransportMode.Radiance, path, 1, false);
        RNG rng = new(Hash((Float).125f), Hash((Float).25f));
        Assert.Equal(1, count);
        Assert.Equal(5, sampler.GetNextIndex());
        Assert.Equal(SampleExponential(.5f, 1) + SampleExponential(rng.Uniform<Float>(), 1), path[1].p().z);
    }

    [Fact]
    public void InterfaceCycleRequiresRepeatedRayState()
    {
        Ray ray = new(new Point3f(0, 0, 1), new Vector3f(0, 0, 1));
        RayWorkItem[] paths = [new() { ray = ray }, new() { ray = ray, pixelIndex = 1 }];
        InterfaceCycleDetector detector = new();
        Assert.False(detector.Repeated([]));
        Assert.False(detector.Repeated(paths));
        paths[0].depth = 1;
        Assert.False(detector.Repeated(paths));
        (paths[0], paths[1]) = (paths[1], paths[0]);
        paths[1].ray.o.z = 2;
        Assert.False(detector.Repeated(paths));
        paths[1].ray.o.z = 1;
        Assert.True(detector.Repeated(paths));

        InterfaceCycleDetector advancing = new();
        int pass = 0;
        for (int i = 0; i < 10000; ++i)
        {
            paths[0].ray.o.z = i;
            Assert.False(advancing.Repeated(paths.AsSpan(0, 1)));
            Assert.Equal(i & 1, pass & 1);
            Assert.Equal(i <= 3, pass <= 3);
            Assert.Equal(i > 3 && (i - 3) % 8 == 1, pass == 4);
            pass = InterfaceCycleDetector.NextPass(pass, 3);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void WavefrontLongInterfaceChainKeepsEnvironment(bool forceNonTiled)
    {
        const string environment = """
            Camera "perspective" "float fov" 0.1
            Sampler "independent" "integer pixelsamples" 1
            Film "rgb" "integer xresolution" 1 "integer yresolution" 1 "string filename" "$OUT$"
            PixelFilter "box"
            Integrator "volpath" "integer maxdepth" 1
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "interface"
            """;
        var scene = new System.Text.StringBuilder(environment);
        scene.Append("\nShape \"trianglemesh\" \"integer indices\" [");
        for (int i = 0; i < 3 * 4098; ++i)
            scene.Append(' ').Append(i);
        scene.Append("] \"point3 P\" [");
        for (int z = 1; z <= 4098; ++z)
            scene.Append($" -20 -16 {z} 20 -16 {z} 0 32 {z}");
        scene.Append("]\n");
        Image reference = RenderScene(environment, true, forceNonTiled);
        Image actual = RenderScene(scene.ToString(), true, forceNonTiled);
        Assert.True(reference.GetChannel(default, 0) > 0);
        for (int c = 0; c < 3; ++c)
            Assert.Equal(reference.GetChannel(default, c), actual.GetChannel(default, c));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void WavefrontNullBoundaryPreservesBounces(bool forceNonTiled)
    {
        // ISS-39: 4 stacked null interface planes with maxdepth 2 must not steal bounces.
        const string wallScene = """
            LookAt 0 0 -6  0 0 0  0 1 0
            Camera "perspective" "float fov" 30
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "integer maxdepth" 2
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "interface"
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -4  10 -10 -4  10 10 -4  -10 10 -4]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -3  10 -10 -3  10 10 -3  -10 10 -3]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -2  10 -10 -2  10 10 -2  -10 10 -2]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -1  10 -10 -1  10 10 -1  -10 10 -1]
            Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 0  10 -10 0  10 10 0  -10 10 0]
            """;
        Float refAvg = ImageAverage(RenderScene(wallScene, false));
        Float wfAvg = ImageAverage(RenderScene(wallScene, true, forceNonTiled));
        Assert.True(refAvg > 0.1f, $"refAvg={refAvg}");
        Assert.InRange(wfAvg / refAvg, (Float)0.95f, (Float)1.05f);

        // 3 null planes in front of a scattering homogeneous medium sphere with maxdepth 2.
        const string mediaScene = """
            LookAt 0 0 -8  0 0 0  0 1 0
            Camera "perspective" "float fov" 20
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "integer maxdepth" 2
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "interface"
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -6  10 -10 -6  10 10 -6  -10 10 -6]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -5  10 -10 -5  10 10 -5  -10 10 -5]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -4  10 -10 -4  10 10 -4  -10 10 -4]
            MakeNamedMedium "m" "string type" "homogeneous" "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 1 800 1]
            MediumInterface "m" ""
            Shape "sphere" "float radius" 1.5
            """;
        Float refMed = ImageAverage(RenderScene(mediaScene, false));
        Float wfMed = ImageAverage(RenderScene(mediaScene, true, forceNonTiled));
        Assert.True(refMed > 0.2f, $"refMed={refMed}");
        Assert.InRange(wfMed / refMed, (Float)0.95f, (Float)1.05f);

        // maxdepth 1 with 2 null planes must match VolPath maxdepth 1 (no extra bounce leak).
        const string depth1Scene = """
            LookAt 0 0 -5  0 0 0  0 1 0
            Camera "perspective" "float fov" 30
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "integer maxdepth" 1
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "interface"
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -3  10 -10 -3  10 10 -3  -10 10 -3]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -2  10 -10 -2  10 10 -2  -10 10 -2]
            Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 0  10 -10 0  10 10 0  -10 10 0]
            """;
        Float refD1 = ImageAverage(RenderScene(depth1Scene, false));
        Float wfD1 = ImageAverage(RenderScene(depth1Scene, true, forceNonTiled));
        Assert.True(refD1 > 0.1f, $"refD1={refD1}");
        Assert.InRange(wfD1 / refD1, (Float)0.95f, (Float)1.05f);

        // 70 stacked null interface planes (> legacy +64 cap) with maxdepth 2.
        var p70 = new System.Text.StringBuilder("""
            LookAt 0 0 -80  0 0 0  0 1 0
            Camera "perspective" "float fov" 20
            Sampler "independent" "integer pixelsamples" 16
            Integrator "volpath" "integer maxdepth" 2
            Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "string filename" "$OUT$"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            LightSource "infinite" "spectrum L" [300 1 800 1]
            Material "interface"
            """);
        p70.AppendLine();
        for (int i = 0; i < 70; ++i)
        {
            Float z = -71f + i;
            p70.AppendLine($"Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 {z:F1}  50 -50 {z:F1}  50 50 {z:F1}  -50 50 {z:F1}]");
        }
        p70.AppendLine("Material \"diffuse\" \"spectrum reflectance\" [300 0.8 800 0.8]");
        p70.AppendLine("Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 0  50 -50 0  50 50 0  -50 50 0]");
        string planes70 = p70.ToString();
        Float ref70 = ImageAverage(RenderScene(planes70, false));
        Float wf70 = ImageAverage(RenderScene(planes70, true, forceNonTiled));
        Assert.True(ref70 > 0.1f, $"ref70={ref70}");
        Assert.InRange(wf70 / ref70, (Float)0.95f, (Float)1.05f);

        // 64 null planes + scattering medium sphere + pure red light (maxdepth 1):
        // catches shadowRayQueue leak / wavelength corruption at wavefrontDepth == maxIters.
        static Float AvgCh(Image im, int ch)
        {
            double s = 0;
            int n = im.Resolution().x * im.Resolution().y;
            for (int y = 0; y < im.Resolution().y; ++y)
                for (int x = 0; x < im.Resolution().x; ++x)
                    s += im.GetChannel(new Point2i(x, y), ch);
            return n > 0 ? (Float)(s / n) : (Float)0;
        }
        foreach (int spp in new[] { 1, 2 })
        {
            var ls = new System.Text.StringBuilder($$"""
                LookAt 0 0 -75  0 0 0  0 1 0
                Camera "perspective" "float fov" 1.5
                Sampler "independent" "integer pixelsamples" {{spp}}
                Integrator "volpath" "integer maxdepth" 1
                Film "rgb" "integer xresolution" 16 "integer yresolution" 16 "string filename" "$OUT$"
                  "string sensor" "cie1931"
                PixelFilter "box"
                WorldBegin
                LightSource "point" "point3 from" [0 0 -2] "rgb I" [50 0 0]
                Material "interface"
                """);
            ls.AppendLine();
            for (int i = 0; i < 64; ++i)
            {
                Float z = -66f + i;
                ls.AppendLine($"Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 {z:F1}  50 -50 {z:F1}  50 50 {z:F1}  -50 50 {z:F1}]");
            }
            ls.AppendLine("MakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] \"spectrum sigma_s\" [300 0.5 800 0.5]");
            ls.AppendLine("MediumInterface \"m\" \"\"");
            ls.AppendLine("Shape \"sphere\" \"float radius\" 1.5");
            string leakScene = ls.ToString();
            Image refImg = RenderScene(leakScene, false);
            Image wfImg = RenderScene(leakScene, true, forceNonTiled);
            Float refR = AvgCh(refImg, 0), wfR = AvgCh(wfImg, 0);
            Float wfG = AvgCh(wfImg, 1), wfB = AvgCh(wfImg, 2);
            Assert.True(refR > 0.3f, $"spp={spp} refR={refR}");
            Assert.True(wfR > 0.3f, $"spp={spp} wfR={wfR}");
            Assert.True(FMath.Abs(wfG) < (Float)0.05f * wfR, $"spp={spp} wfG={wfG} wfR={wfR}");
            Assert.True(FMath.Abs(wfB) < (Float)0.05f * wfR, $"spp={spp} wfB={wfB} wfR={wfR}");
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void WavefrontDiffuseTransmissionMatchesVolPath(bool forceNonTiled)
    {
        // Purely transmissive sheet lit from behind.
        const string pureTrans = """
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 40
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "string lightsampler" "bvh" "integer maxdepth" 3
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            AttributeBegin
              Material "diffuse" "rgb reflectance" [0 0 0]
              AreaLightSource "diffuse" "spectrum L" [300 10 800 10] "bool twosided" true
              Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-2 -2 2  2 -2 2  2 2 2  -2 2 2]
            AttributeEnd
            Material "diffusetransmission" "spectrum reflectance" [300 0 800 0] "spectrum transmittance" [300 0.8 800 0.8]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-4 -4 0  4 -4 0  4 4 0  -4 4 0]
            """;
        Float refT = ImageAverage(RenderScene(pureTrans, false));
        Float wfT = ImageAverage(RenderScene(pureTrans, true, forceNonTiled));
        Assert.True(refT > 0.1f, $"refT={refT}");
        Assert.InRange(wfT / refT, (Float)0.95f, (Float)1.05f);

        // Both reflective and transmissive sheet lit from both sides.
        const string bothRT = """
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 40
            Sampler "independent" "integer pixelsamples" 64
            Integrator "volpath" "string lightsampler" "bvh" "integer maxdepth" 3
            Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
              "string sensor" "cie1931"
            PixelFilter "box"
            WorldBegin
            AttributeBegin
              Material "diffuse" "rgb reflectance" [0 0 0]
              AreaLightSource "diffuse" "spectrum L" [300 8 800 8] "bool twosided" true
              Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-1.5 -1.5 2  1.5 -1.5 2  1.5 1.5 2  -1.5 1.5 2]
              Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-1.5 -1.5 -1.5  1.5 -1.5 -1.5  1.5 1.5 -1.5  -1.5 1.5 -1.5]
            AttributeEnd
            Material "diffusetransmission" "spectrum reflectance" [300 0.4 800 0.4] "spectrum transmittance" [300 0.4 800 0.4]
            Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-4 -4 0  4 -4 0  4 4 0  -4 4 0]
            """;
        Float refB = ImageAverage(RenderScene(bothRT, false));
        Float wfB = ImageAverage(RenderScene(bothRT, true, forceNonTiled));
        Assert.True(refB > 0.1f, $"refB={refB}");
        Assert.InRange(wfB / refB, (Float)0.95f, (Float)1.05f);

        // High-coordinate offset-sign discriminator (fails if IsTransmissive && IsReflective bug returns).
        Float d = Gamma(7) * (Float)100;
        Float zLight = (Float)100 + (Float)0.5 * d;
        Float emitI = (Float)2 / d;
        string MakeOffsetScene(string refl, string trans) =>
            string.Create(System.Globalization.CultureInfo.InvariantCulture, $"""
                LookAt 0 0 0  0 0 100  0 1 0
                Camera "perspective" "float fov" 0.2
                Sampler "independent" "integer pixelsamples" 16
                Integrator "volpath" "string lightsampler" "uniform" "integer maxdepth" 1
                Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "string filename" "$OUT$"
                  "string sensor" "cie1931"
                PixelFilter "box"
                WorldBegin
                LightSource "point" "point3 from" [0.5 0 {zLight:R}] "spectrum I" [300 1 800 1] "float scale" {emitI:R}
                Material "diffusetransmission" "spectrum reflectance" [300 {refl} 800 {refl}] "spectrum transmittance" [300 {trans} 800 {trans}]
                Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
                  "point3 P" [-0.2 -0.2 100  0.2 -0.2 100  0.2 0.2 100  -0.2 0.2 100]
                """);
        string offPure = MakeOffsetScene("0", "0.8");
        string offBoth = MakeOffsetScene("0.05", "0.8");
        Float refOP = ImageAverage(RenderScene(offPure, false));
        Float wfOP = ImageAverage(RenderScene(offPure, true, forceNonTiled));
        Assert.True(refOP < 1e-6f, $"refOP={refOP}");
        Assert.True(wfOP < 1e-6f, $"wfOP={wfOP}");

        Float refOB = ImageAverage(RenderScene(offBoth, false));
        Float wfOB = ImageAverage(RenderScene(offBoth, true, forceNonTiled));
        Assert.True(refOB > 0.2f, $"refOB={refOB}");
        Assert.InRange(wfOB / refOB, (Float)0.95f, (Float)1.05f);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void VolPathTransparentAreaLightMIS(bool withMedium)
    {
        // ISS-40: Transparent emitting sphere around a diffuse disk, with a bright
        // opaque sphere light behind it. With the in-place `r_l *= p_l` bug,
        // evaluating the transparent emitter corrupts `r_l` for the second light
        // and inflates the disk radiance from ~1.00x to ~1.61x of the reference.
        static Float RenderCase(bool withMed, bool transEmits)
        {
            Transform identity = new();
            Transform outerXf = Util.Translate(new Vector3f(0, 0, 0.5f));
            Transform outerInv = Util.Inverse(outerXf);
            Transform light2Xf = Util.Translate(new Vector3f(0, 0, -2.3f));
            Transform light2Inv = Util.Inverse(light2Xf);

            ConstantSpectrum zeroSpec = new(0);
            ConstantSpectrum halfSpec = new(0.5f);
            ConstantSpectrum oneSpec = new(1);
            ConstantSpectrum sigSSpec = new(0.05f);
            Float photoInv = (Float)1 / SpectrumToPhotometric(oneSpec);

            Medium? med = withMed
                ? new HomogeneousMedium(zeroSpec, sigSSpec, 1, zeroSpec, 0, 0)
                : null;
            MediumInterface diskMI = new(med, med);
            MediumInterface outerMI = new(med, null);
            MediumInterface vacMI = new(null, null);

            Shape disk = new Disk(identity, identity, true, 0.5f, 0.5f, 0, 360);
            Shape outerSphere = new Sphere(outerXf, outerInv, false, 2, -2, 2, 360);
            Shape light2Sphere = new Sphere(light2Xf, light2Inv, false, 0.6f, -0.6f, 0.6f, 360);

            Material diffuseMat = new DiffuseMaterial(new SpectrumConstantTexture(halfSpec), null, null);
            Material blackMat = new DiffuseMaterial(new SpectrumConstantTexture(zeroSpec), null, null);

            List<Light> lights = [];
            Light? transLight = null;
            if (transEmits)
            {
                transLight = new DiffuseAreaLight(outerXf, outerMI, oneSpec, (Float)0.01 * photoInv,
                    outerSphere, null, new Image(), null, true);
                lights.Add(transLight);
            }
            Light brightLight = new DiffuseAreaLight(light2Xf, vacMI, oneSpec, (Float)100 * photoInv,
                light2Sphere, null, new Image(), null, true);
            lights.Add(brightLight);

            Primitive[] prims =
            [
                new GeometricPrimitive(disk, diffuseMat, null, diskMI, null),
                new GeometricPrimitive(outerSphere, null, transLight, outerMI, null),
                new GeometricPrimitive(light2Sphere, blackMat, brightLight, vacMI, null),
            ];
            Primitive bvh = new BVHAggregate(prims);

            Point2i res = new(4, 4);
            Filter filter = new BoxFilter(new Vector2f(0.5f, 0.5f));
            FilmBaseParameters fp = new(res, new Bounds2i(new Point2i(0, 0), res), filter, 1,
                PixelSensor.CreateDefault(), ImageTests.InTestDir("iss40_mis.pfm"));
            RGBFilm film = new(fp, RGBColorSpace.sRGB);
            CameraBaseParameters cbp = new(new CameraTransform(new AnimatedTransform(identity)), film, med, new ParameterDictionary(), null);
            PerspectiveCamera camera = new(cbp, 40, new Bounds2f(new Point2f(-1, -1), new Point2f(1, 1)), 0, 1e6f);
            IndependentSampler sampler = new(64);
            VolPathIntegrator integrator = new(2, camera, sampler, bvh, lights, "uniform");
            integrator.Render();

            Image img = film.GetImage(new ImageMetadata(), 1);
            for (int y = 0; y < res.y; ++y)
                for (int x = 0; x < res.x; ++x)
                    for (int c = 0; c < 3; ++c)
                        Assert.True(Float.IsFinite(img.GetChannel(new Point2i(x, y), c)));
            return ImageAverage(img);
        }

        Float meanRef = RenderCase(withMedium, false);
        Float meanTrans = RenderCase(withMedium, true);
        Assert.True(meanRef > 0.5f, $"withMedium={withMedium} meanRef={meanRef}");
        Assert.InRange(meanTrans / meanRef, (Float)0.92f, (Float)1.08f);
    }
}
