// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Checks of the integrators and RenderCPU() (pbrt has no integrator tests;
// rendered images were compared with pbrt's separately). The furnace tests
// render a diffuse sphere lit by a uniform infinite light: since the sphere
// is convex, the expected radiance from it is its reflectance times the
// light's.

namespace Pbrt.Tests;

[Collection("Options")]
public class IntegratorsTests
{
    private static Image Render(string integrator, string material, int spp = 64, bool wavefront = false)
    {
        string fn = ImageTests.InTestDir($"render-{Guid.NewGuid():N}.pfm");
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" {{spp}}
            Integrator {{integrator}}
            Film "rgb" "integer xresolution" 16 "integer yresolution" 16 "string filename" "{{fn}}"
              "string sensor" "cie1931"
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
        for (int y = 8 - r; y < 8 + r; ++y)
            for (int x = 8 - r; x < 8 + r; ++x)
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
        Image image = Render("\"volpath\" \"integer maxdepth\" 100", material, 64, true);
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
            Image volpath = Render("\"volpath\" \"integer maxdepth\" 100", material, 64);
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
            "\"spectrum sigma_s\" [300 0 800 0]\nMediumInterface \"m\" \"\"\nMaterial \"interface\"", 64);
        Image reference = Render("\"volpath\"", "Material \"interface\"", 64);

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
        // Light paths only reach the camera via the diffuse sphere.
        Image image = Render("\"lightpath\"", "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]");
        Image reference = Render("\"path\"", "Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]");
        Assert.Equal(1f, CenterAverage(image) / CenterAverage(reference), 0.1f);
        // Light paths never reach the camera directly from the light.
        Assert.Equal(0f, image.GetChannel(new Point2i(0, 0), 1));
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
}
