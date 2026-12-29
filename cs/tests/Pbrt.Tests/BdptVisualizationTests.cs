// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

// BDPT writes fixed filenames. The non-parallel Options collection lets each
// case use a private working directory without disturbing other tests.
[Collection("Options")]
public sealed class BdptVisualizationTests : IDisposable
{
    private readonly string previous = Environment.CurrentDirectory;
    private readonly DirectoryInfo directory = Directory.CreateTempSubdirectory("pbrt-bdpt-");

    public BdptVisualizationTests() => Environment.CurrentDirectory = directory.FullName;

    public void Dispose()
    {
        Environment.CurrentDirectory = previous;
        directory.Delete(recursive: true);
    }

    private static Image Render(string source)
    {
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), source);
        RenderCPU(scene);
        Image main = Image.Read("main.exr").image;
        Assert.Equal(new Point2i(4, 1), main.Resolution());
        return main;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void VisualizationMatchesFilm(bool half)
    {
        // At depth zero only (s=0,t=2) contributes, with unit MIS weight.
        // The partially visible emitter checks that misses count as samples.
        int edge = half ? 0 : 10;
        string option = half ? "visualizestrategies" : "visualizeweights";
        string filter = half ? "gaussian" : "box";
        Image main = Render($$"""
            Film "rgb" "integer xresolution" 6 "integer yresolution" 6
                "integer pixelbounds" [1 5 2 3] "string filename" "main.exr"
            PixelFilter "{{filter}}" "float xradius" 1.25 "float yradius" 1.25
            Camera "orthographic"
            Sampler "sobol" "integer pixelsamples" 128
            Integrator "bdpt" "integer maxdepth" 0 "bool {{option}}" true
            WorldBegin
            AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
            Shape "trianglemesh" "point3 P" [-10 -10 2  {{edge}} -10 2  {{edge}} 10 2  -10 10 2]
                "integer indices" [0 2 1 0 3 2]
            """);
        var viz = Image.Read("bdpt_d00_s00_t02.exr");
        Assert.Equal(main.Resolution(), viz.image.Resolution());
        Assert.Equal(new Bounds2i(new Point2i(1, 2), new Point2i(5, 3)), viz.metadata.pixelBounds);
        Float white = main.GetChannel(new Point2i(0, 0), 1);
        Assert.True(white > 0);
        if (half)
        {
            Float gray = main.GetChannel(new Point2i(2, 0), 1);
            Assert.True(gray > 0 && gray < white);
            Assert.Equal(0, main.GetChannel(new Point2i(3, 0), 1));
        }
        for (int x = 0; x < 4; ++x)
        for (int c = 0; c < 3; ++c)
            Assert.Equal(main.GetChannel(new Point2i(x, 0), c), viz.image.GetChannel(new Point2i(x, 0), c));
    }

    [Fact]
    public void WeightedSamplesAndSplatsReconstructFilm()
    {
        Image main = Render("""
            ColorSpace "rec2020"
            Film "rgb" "integer xresolution" 6 "integer yresolution" 6
                "integer pixelbounds" [1 5 2 3] "string filename" "main.exr"
                "bool savefp16" false "float iso" 240
            PixelFilter "gaussian"
            Camera "orthographic"
            Sampler "sobol" "integer pixelsamples" 256
            Integrator "bdpt" "integer maxdepth" 1 "bool visualizeweights" true
            WorldBegin
            LightSource "point" "point3 from" [0 0 0.5] "rgb I" [1 0.7 0.4]
            Material "diffuse"
            Shape "trianglemesh" "point3 P" [-1 -1 1  1 -1 1  1 1 1  -1 1 1]
                "integer indices" [0 2 1 0 3 2]
            """);
        Image direct = Image.Read("bdpt_d01_s01_t02.exr").image;
        Image splats = Image.Read("bdpt_d01_s02_t01.exr").image;
        foreach (Image image in new[] { direct, splats })
        {
            Assert.Equal(main.Resolution(), image.Resolution());
            Assert.Equal(PixelFormat.Float, image.Format());
            Assert.True(image.GetChannel(new Point2i(1, 0), 1) > 0);
        }
        for (int x = 0; x < 4; ++x)
        for (int c = 0; c < 3; ++c)
        {
            Point2i p = new(x, 0);
            Float sum = direct.GetChannel(p, c) + splats.GetChannel(p, c);
            Float value = main.GetChannel(p, c);
            Assert.InRange(FMath.Abs(sum - value), 0, 1e-6f * Max(1, FMath.Abs(value)));
        }
    }
}
