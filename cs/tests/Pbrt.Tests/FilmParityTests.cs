// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class FilmParityTests
{
    [Theory]
    [InlineData("rgb")]
    [InlineData("gbuffer")]
    [InlineData("spectral")]
    public void OnlyFinalOutputFailureIsFatal(string type)
    {
        string path = ImageTests.InTestDir($"film-{Guid.NewGuid():N}.exr");
        var parameters = ParamDictTests.Dict($"""
            "integer xresolution" 1 "integer yresolution" 1 "string filename" "{path}"
            """);
        Film film = Film.Create(type, parameters, 1, new CameraTransform(new AnimatedTransform(new Transform())),
                                new BoxFilter(new Vector2f(.5f, .5f)), null);
        ImageMetadata metadata = new();
        Directory.CreateDirectory(path);
        try
        {
            film.WritePreview(metadata, 1);
            var error = Assert.Throws<FatalErrorException>(() => film.WriteImage(metadata));
            Assert.Contains(path, error.Message);
            Assert.Contains("Failed to write image", error.Message);
            Assert.True(Directory.Exists(path));
            Directory.Delete(path);
            film.WriteImage(metadata);
            Assert.Equal(new Point2i(1, 1), Image.Read(path).image.Resolution());
        }
        finally
        {
            if (Directory.Exists(path))
                Directory.Delete(path);
            else
                File.Delete(path);
        }
    }

    [Fact]
    public void DefaultSensorExactResponse()
    {
        var lambda = SampledWavelengths.SampleVisible(.37f);
        SampledSpectrum L = new([.13f, .71f, 1.37f, .43f]);
        RGB response = PixelSensor.CreateDefault().ToSensorRGB(L, lambda);
#if PBRT_FLOAT_AS_DOUBLE
        Assert.Equal(new RGB(75.905904411335214, 56.177383900408678, 72.091185259757651), response);
#else
        Assert.Equal(0x4297cfd3u, BitConverter.SingleToUInt32Bits(response.r));
        Assert.Equal(0x4260b5a3u, BitConverter.SingleToUInt32Bits(response.g));
        Assert.Equal(0x42902eb0u, BitConverter.SingleToUInt32Bits(response.b));
#endif
    }

    [Fact]
    public void NamedSensorCalibrationAndResponse()
    {
        ParsedParameter sensor = new(new FileLoc()) { name = "sensor", type = "string" };
        sensor.strings.Add("nikon_d850");
        ParameterDictionary parameters = new([sensor], RGBColorSpace.sRGB);
        PixelSensor nikon = PixelSensor.Create(parameters, RGBColorSpace.sRGB, 1, null);

        // v4 calibration for the default 6500 K white balance and unit exposure.
        // The swatch fit and the uncalibrated sensor response are independent.
        SquareMatrix3 expected = new(1.618578f, .262282f, .164286f,
                                      .701496f, 1.065577f, -.254194f,
                                      .190852f, -.437623f, 1.994711f);
        for (int i = 0; i < 3; ++i)
            for (int j = 0; j < 3; ++j)
                Assert.True(FMath.Abs(nikon.XYZFromSensorRGB[i, j] - expected[i, j]) < 1e-5f);
        RGB response = nikon.ToSensorRGB(new SampledSpectrum(1), SampledWavelengths.SampleVisible(.37f));
#if PBRT_FLOAT_AS_DOUBLE
        Assert.Equal(new RGB(39.891336801674449, 95.990926543426113, 78.585068849926813), response);
#else
        Assert.Equal(new RGB(39.891331f, 95.990929f, 78.585068f), response);
#endif
    }

    [Fact]
    public void WeightedSamplesAndFilteredSplatsAtCropEdge()
    {
        Point2i res = new(8, 6), p = new(3, 2), q = new(4, 2);
        Bounds2i crop = new(p, new Point2i(6, 4));
        TriangleFilter filter = new(new Vector2f(2, 1));
        FilmBaseParameters fp = new(res, crop, filter, 35, PixelSensor.CreateDefault(), "test.exr");
        RGBFilm film = new(fp, RGBColorSpace.sRGB, writeFP16: false);
        var lambda = film.SampleWavelengths(.5f);
        RGB unit = film.ToOutputRGB(new SampledSpectrum(1), lambda);
        film.AddSample(p, new SampledSpectrum(1), lambda, default, 1);
        film.AddSample(p, new SampledSpectrum(3), lambda, default, 3);
        // The tent reaches the first two pixels from outside the crop.
        // Its integral stays 4 even though part of its support is clipped.
        film.AddSplat(new Point2f(2.75f, 2.25f), new SampledSpectrum(8), lambda);
        void Check(Point2i pixel, Float scale, Float radiance)
        {
            RGB rgb = film.GetPixelRGB(pixel, scale);
            for (int c = 0; c < 3; ++c)
                AssertClose(rgb[c], radiance * unit[c], unit[c]);
        }
        Check(p, 0, 2.5f);
        Check(p, .5f, 2.5f + 15f / 16);
        Check(q, .5f, 3f / 16);
        Check(new Point2i(5, 2), .5f, 0);
        Check(new Point2i(3, 3), .5f, 0);
        film.ResetPixel(p);
        Check(p, 1, 0);
        Check(q, 1, 3f / 8);

        ImageMetadata metadata = new();
        Image image = film.GetImage(metadata, .5f);
        Assert.Equal(crop, metadata.pixelBounds);
        Assert.Equal(res, metadata.fullResolution);
        Assert.Equal(new Point2i(3, 2), image.Resolution());
        for (int c = 0; c < 3; ++c)
            AssertClose(image.GetChannel(new Point2i(1, 0), c), 3f / 16 * unit[c], unit[c]);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void GBufferPositionUsesTheSelectedTransformOrder(bool inverse)
    {
        Point2i pixel = new(0, 0), res = new(1, 1);
        FilmBaseParameters fp = new(res, new Bounds2i(pixel, res), new BoxFilter(), 35,
                                    PixelSensor.CreateDefault(), "test.exr");
        Transform shear = new(new Float[,] {
            { 1, 0, 0, 0 },
            { 0, 1, 1, 1 },
            { 0, 0, 1, 0 },
            { 0, 0, 0, 1 }
        });
        AnimatedTransform transform = new(inverse ? Inverse(shear) : shear);
        GBufferFilm film = new(fp, transform, inverse, RGBColorSpace.sRGB, writeFP16: false);
        // Both matrices give y + z + 1. In the inverse path z + 1 rounds to z
        // before cancellation. The forward path cancels y and z first.
        Float far = typeof(Float) == typeof(double) ? (Float)(1L << 53) : 1 << 24;
        VisibleSurface hit = new() { set = true, p = new(0, -far, far) };
        film.AddSample(pixel, new SampledSpectrum(1), film.SampleWavelengths(.5f), hit, 1);
        Image image = film.GetImage(new ImageMetadata());
        Assert.Equal(inverse ? (Float)0 : 1, image.GetChannels(pixel, image.GetChannelDesc(["P.Y"]))[0]);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void MovingSurfaceAndBackgroundWeights(bool inverse)
    {
        Point2i p = new(0, 0), res = new(1, 1);
        FilmBaseParameters fp = new(res, new Bounds2i(p, res), new BoxFilter(), 35, PixelSensor.CreateDefault(),
                                    "test.exr");
        Transform rotation = RotateY(90);
        AnimatedTransform motion = new(rotation, 0, Translate(new Vector3f(4, -4, 8)) * rotation, 1);
        GBufferFilm film = new(fp, motion, inverse, RGBColorSpace.sRGB, writeFP16: false);
        VisibleSurface a = new()
        {
            set = true, albedo = new SampledSpectrum(.5f), time = .25f, p = new(2, 4, 6),
            n = new(1, 0, 0), ns = new(0, 1, 0), dpdx = new(1, 2, 3), dpdy = new(-2, 4, 6), uv = new(0, 1)
        };
        VisibleSurface b = a;
        b.time = .75f;
        b.p = new(6, 8, 10);
        b.n = new(0, 0, 1);
        b.uv = new(1, 0);
        var lambda = film.SampleWavelengths(.5f);
        film.AddSample(p, new SampledSpectrum(1), lambda, a, 1);
        film.AddSample(p, new SampledSpectrum(1), lambda, b, 3);
        film.AddSample(p, new SampledSpectrum(3), lambda, default, 4);

        // The hits average to (5, 7, 9) at t=5/8. Their transform maps
        // (x,y,z) to (z+4t, y-4t, -x+8t). Translation only affects position.
        Image image = film.GetImage(new ImageMetadata());
        var desc = image.GetChannelDesc(["P.X", "P.Y", "P.Z", "dzdx", "dzdy", "N.X", "N.Y", "N.Z",
                                         "Ns.X", "Ns.Y", "Ns.Z", "u", "v"]);
        Assert.True((bool)desc);
        var values = image.GetChannels(p, desc);
        Point3f pt = inverse ? new(-4, 9.5f, 2.5f) : new(11.5f, 4.5f, 0);
        Float n = (inverse ? -1 : 1) / FMath.Sqrt((Float)10);
        Float[] expected = [pt.x, pt.y, pt.z, 1, 2, 3 * n, 0, -n, 0, 1, 0, .75f, .25f];
        for (int i = 0; i < expected.Length; ++i)
            AssertClose(values[i], expected[i], 1);
        // The background contributes its full weight to radiance.
        RGB rgb = film.ToOutputRGB(new SampledSpectrum(2), lambda);
        for (int c = 0; c < 3; ++c)
            AssertClose(image.GetChannel(p, c), rgb[c], rgb[c]);
    }

    [Theory]
    [InlineData("gbuffer")]
    [InlineData("spectral")]
    public void ResetClearsOnePixelIncludingItsSplatsAndOutputChannels(string type)
    {
        string filename = ImageTests.InTestDir($"reset-{Guid.NewGuid():N}.exr");
        string parameters = type == "gbuffer" ? "\"string coordinatesystem\" \"world\"" : "\"integer nbuckets\" 4";
        var dict = ParamDictTests.Dict($"""
            "integer xresolution" 2 "integer yresolution" 1 "string filename" "{filename}"
            "bool savefp16" false {parameters}
            """);
        Film film = Film.Create(type, dict, 1, new CameraTransform(new AnimatedTransform(new Transform())),
                                new BoxFilter(new Vector2f(.5f, .5f)), null);
        Assert.Equal(type == "gbuffer", film.UsesVisibleSurface());
        SampledWavelengths lambda = film.SampleWavelengths(.375f);
        VisibleSurface hit = new()
        {
            set = true, p = new(2, 4, 8), n = new(0, 1, 0), ns = new(0, 1, 0),
            albedo = new SampledSpectrum(.25f), uv = new(.25f, .75f)
        };
        Point2i left = new(0, 0), right = new(1, 0);
        foreach (Point2i p in new[] { left, right })
        {
            film.AddSample(p, new SampledSpectrum(1), lambda, hit, 3);
            film.AddSplat(new Point2f(p.x + .5f, .5f), new SampledSpectrum(2), lambda);
        }
        const Float scale = .25f;
        RGB expected = film.GetPixelRGB(right, scale);
        Assert.True(expected.g > 0);
        AssertClose(expected.g, 1.5f * film.GetPixelRGB(left, 0).g, expected.g);
        Image before = film.GetImage(new ImageMetadata(), scale);
        film.ResetPixel(left);
        Assert.Equal(default, film.GetPixelRGB(left, scale));
        Assert.Equal(expected, film.GetPixelRGB(right, scale));
        Image decoded;
        try
        {
            film.WriteImage(new ImageMetadata(), scale);
            decoded = Image.Read(filename).image;
        }
        finally
        {
            File.Delete(filename);
        }
        string[] names = [.. before.ChannelNames()];
        ImageChannelDesc channels = decoded.GetChannelDesc(names);
        Assert.True((bool)channels);
        var empty = decoded.GetChannels(left, channels);
        var retained = decoded.GetChannels(right, channels);
        Assert.True(names.Length > 3);
        Assert.Contains(Enumerable.Range(3, names.Length - 3), c => retained[c] > 0);
        for (int c = 0; c < names.Length; ++c)
        {
            Assert.Equal(0, empty[c]);
            Assert.Equal(before.GetChannel(right, c), retained[c]);
            if (c < 3)
                AssertClose(retained[c], expected[c], expected[c]);
        }
    }

    [Theory]
    [InlineData("gbuffer", "pfm", "", "EXR")]
    [InlineData("spectral", "png", "", "EXR")]
    [InlineData("gbuffer", "exr", "\"string coordinatesystem\" \"invalid\"", "invalid")]
    public void InvalidFilmSettingsPreserveTheExistingFile(string type, string extension, string option, string reason)
    {
        string filename = ImageTests.InTestDir($"invalid-{Guid.NewGuid():N}.{extension}");
        FileLoc loc = new("output.pbrt") { line = 27, column = 4 };
        var dict = ParamDictTests.Dict($"""
            "integer xresolution" 1 "integer yresolution" 1 "string filename" "{filename}" {option}
            """);
        try
        {
            File.WriteAllText(filename, "keep");
            var error = Assert.Throws<FatalErrorException>(() =>
                Film.Create(type, dict, 1, new CameraTransform(), new BoxFilter(), loc));
            Assert.Contains("output.pbrt:27:4", error.Message);
            Assert.Contains(reason, error.Message);
            Assert.Equal("keep", File.ReadAllText(filename));
        }
        finally
        {
            File.Delete(filename);
        }
    }

    private static void AssertClose(Float actual, Float expected, Float scale) =>
        Assert.True(FMath.Abs(actual - expected) <= 1e-5f * FMath.Max(1, FMath.Abs(scale)),
                    $"Expected {expected:R}, got {actual:R}");
}
