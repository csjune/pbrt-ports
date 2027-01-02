// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/image_test.cpp
//
// The tests write their files to a temporary directory rather than the
// current one.

using System.Buffers.Binary;

namespace Pbrt.Tests;

public class ImageTests
{
    // (With forward slashes, since tests put these paths in scene
    // descriptions, where backslashes start escape sequences.)
    internal static readonly string TestDir =
        Directory.CreateTempSubdirectory("pbrt-image-test").FullName.Replace('\\', '/');

    internal static string InTestDir(string path) => TestDir + "/" + path;

    [Fact]
    public void Basics()
    {
        ColorEncoding encoding = ColorEncoding.Linear;
        Image y8 = new(PixelFormat.U256, new Point2i(4, 8), ["Y"], encoding);
        Assert.Equal(1, y8.NChannels());
        Assert.Equal(y8.Resolution()[0] * y8.Resolution()[1], y8.BytesUsed());

        Image y16 = new(PixelFormat.Half, new Point2i(4, 8), ["Y"]);
        Assert.Equal(1, y16.NChannels());
        Assert.Equal(2 * y16.Resolution()[0] * y16.Resolution()[1], y16.BytesUsed());

        Image y32 = new(PixelFormat.Float, new Point2i(4, 8), ["Y"]);
        Assert.Equal(1, y32.NChannels());
        Assert.Equal(4 * y32.Resolution()[0] * y32.Resolution()[1], y32.BytesUsed());

        Image rgb8 = new(PixelFormat.U256, new Point2i(4, 8), ["R", "G", "B"], encoding);
        Assert.Equal(3, rgb8.NChannels());
        Assert.Equal(3 * rgb8.Resolution()[0] * rgb8.Resolution()[1], rgb8.BytesUsed());

        Image rgb16 = new(PixelFormat.Half, new Point2i(4, 16), ["R", "G", "B"]);
        Assert.Equal(3, rgb16.NChannels());
        Assert.Equal(2 * 3 * rgb16.Resolution()[0] * rgb16.Resolution()[1], rgb16.BytesUsed());

        Image rgb32 = new(PixelFormat.Float, new Point2i(4, 32), ["R", "G", "B"]);
        Assert.Equal(3, rgb32.NChannels());
        Assert.Equal(4 * 3 * rgb32.Resolution()[0] * rgb32.Resolution()[1], rgb32.BytesUsed());
    }

    internal static float[] GetFloatPixels(Point2i res, int nc)
    {
        List<float> p = [];
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < nc; ++c)
                    if (c == 0)
                        p.Add((float)(Math.Sin(x / 4.0) * Math.Cos(y / 8.0)));
                    else
                        p.Add((float)(-.25 + 2.0 * (c + 3 * x + 3 * y * res[0]) / (res[0] * res[1])));
        return p.ToArray();
    }

    internal static byte[] GetU8Pixels(Point2i res, int nc)
    {
        List<byte> p = [];
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < nc; ++c)
                    if (c == 0)
                        p.Add((byte)(x + res[0] * y));
                    else
                        p.Add((byte)(x * y + c * (x - y)));
        return p.ToArray();
    }

    private static Float modelQuantization(Float value, PixelFormat format)
    {
        switch (format)
        {
            case PixelFormat.U256:
                return Clamp((value * 255f) + 0.5f, 0, 255) * (1f / 255f);
            case PixelFormat.Half:
                return (Float)(Half)(float)value;
            case PixelFormat.Float:
                return value;
            default:
                LOG_FATAL("Unhandled pixel format");
                return 0;
        }
    }

    private static readonly PixelFormat[] AllFormats = [PixelFormat.U256, PixelFormat.Half, PixelFormat.Float];

    [Fact]
    public void GetSetY()
    {
        Point2i res = new(9, 3);
        float[] yPixels = GetFloatPixels(res, 1);

        foreach (PixelFormat format in AllFormats)
        {
            Image image = new(format, res, ["Y"], ColorEncoding.Linear);
            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                    image.SetChannel(new Point2i(x, y), 0, yPixels[y * res[0] + x]);

            ImageChannelDesc yDesc = image.GetChannelDesc(["Y"]);
            Assert.True((bool)yDesc);
            Assert.False((bool)image.GetChannelDesc(["Y0L0"]));

            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                {
                    Float v = image.GetChannel(new Point2i(x, y), 0);
                    ImageChannelValues cv = image.GetChannels(new Point2i(x, y));
                    Assert.Equal(1, cv.Size);
                    Assert.Equal(v, cv[0]);

                    cv = image.GetChannels(new Point2i(x, y), yDesc);
                    Assert.Equal(1, cv.Size);
                    Assert.Equal(v, cv[0]);

                    if (format == PixelFormat.U256)
                        Assert.True(FMath.Abs(v - Clamp(yPixels[y * res[0] + x], 0, 1)) < 0.501f / 255f,
                                    $"{v} vs {Clamp(yPixels[y * res[0] + x], 0, 1)}");
                    else
                        Assert.Equal(modelQuantization(yPixels[y * res[0] + x], format), v);
                }
        }
    }

    [Fact]
    public void GetSetRGB()
    {
        Point2i res = new(7, 32);
        float[] rgbPixels = GetFloatPixels(res, 3);

        foreach (PixelFormat format in AllFormats)
        {
            Image image = new(format, res, ["R", "G", "B"], ColorEncoding.Linear);
            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                    for (int c = 0; c < 3; ++c)
                        image.SetChannel(new Point2i(x, y), c, rgbPixels[3 * y * res[0] + 3 * x + c]);

            ImageChannelDesc rgbDesc = image.GetChannelDesc(["R", "G", "B"]);
            Assert.True((bool)rgbDesc);
            Assert.False((bool)image.GetChannelDesc(["R", "Gxxx", "B"]));

            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                {
                    ImageChannelValues rgb = image.GetChannels(new Point2i(x, y));
                    Assert.Equal(3, rgb.Size);

                    ImageChannelValues rgb2 = image.GetChannels(new Point2i(x, y), rgbDesc);
                    Assert.Equal(rgb[0], rgb2[0]);
                    Assert.Equal(rgb[1], rgb2[1]);
                    Assert.Equal(rgb[2], rgb2[2]);

                    for (int c = 0; c < 3; ++c)
                    {
                        Assert.Equal(rgb[c], image.GetChannel(new Point2i(x, y), c));
                        int offset = 3 * y * res[0] + 3 * x + c;
                        if (format == PixelFormat.U256)
                            Assert.True(FMath.Abs(rgb[c] - Clamp(rgbPixels[offset], 0, 1)) < 0.501f / 255f);
                        else
                            Assert.Equal(modelQuantization(rgbPixels[offset], format), rgb[c]);
                    }
                }
        }
    }

    [Fact]
    public void GetSetBGR()
    {
        Point2i res = new(7, 32);
        float[] rgbPixels = GetFloatPixels(res, 3);

        foreach (PixelFormat format in AllFormats)
        {
            Image image = new(format, res, ["R", "G", "B"], ColorEncoding.Linear);
            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                    for (int c = 0; c < 3; ++c)
                        image.SetChannel(new Point2i(x, y), c, rgbPixels[3 * y * res[0] + 3 * x + c]);

            ImageChannelDesc bgrDesc = image.GetChannelDesc(["B", "G", "R"]);
            Assert.True((bool)bgrDesc);

            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                {
                    ImageChannelValues rgb = image.GetChannels(new Point2i(x, y));
                    Assert.Equal(3, rgb.Size);

                    ImageChannelValues bgr = image.GetChannels(new Point2i(x, y), bgrDesc);
                    Assert.Equal(rgb[0], bgr[2]);
                    Assert.Equal(rgb[1], bgr[1]);
                    Assert.Equal(rgb[2], bgr[0]);

                    for (int c = 0; c < 3; ++c)
                    {
                        Assert.Equal(rgb[c], image.GetChannel(new Point2i(x, y), c));
                        int offset = 3 * y * res[0] + 3 * x + c;
                        if (format == PixelFormat.U256)
                            Assert.True(FMath.Abs(rgb[c] - Clamp(rgbPixels[offset], 0, 1)) < 0.501f / 255f);
                        else
                            Assert.Equal(modelQuantization(rgbPixels[offset], format), rgb[c]);
                    }
                }
        }
    }

    [Fact]
    public void LookupAndFilteringPreserveSelectedChannelOrder()
    {
        foreach (PixelFormat format in AllFormats)
        {
            Image image = new(format, new Point2i(2, 1), ["B", "A", "R"], ColorEncoding.Linear);
            image.SetChannels(new Point2i(0, 0), [1, 1, 0]);
            image.SetChannels(new Point2i(1, 0), [0, 1, 1]);
            ImageChannelDesc rb = image.GetChannelDesc(["R", "B"]);
            Point2f p = new(.375f, .5f);
            Assert.Equal(1, image.LookupNearest(p)[0]);
            Assert.Equal(0, image.LookupNearest(p, rb)[0]);
            Assert.Equal(.75f, image.BilerpChannel(p, 0));
            Assert.Equal(.75f, image.Bilerp(p)[0]);
            Assert.Equal(.25f, image.Bilerp(p, rb)[0]);
            Assert.Equal(.75f, image.Bilerp(p, rb)[1]);
            Point2f edge = new(0, .5f);
            Assert.Equal(1, image.Bilerp(edge, rb)[1]);
            Assert.Equal(.5f, image.Bilerp(edge, rb, WrapMode.Black)[1]);
            Assert.Equal(0, image.Bilerp(edge, rb, WrapMode.Black)[0]);
            Assert.Equal(.5f, image.Bilerp(edge, rb, WrapMode.Repeat)[0]);
            Assert.Equal(1, image.LookupNearest(new Point2f(-.5f, .5f), rb, WrapMode.Repeat)[0]);
        }
    }

    [Fact]
    public void ImageErrorsMatchChannelNamesAcrossDifferentLayouts()
    {
        Image image = new(PixelFormat.Float, new Point2i(2, 1), ["R", "G", "B"]);
        Image reference = new(PixelFormat.Float, new Point2i(2, 1), ["B", "R"]);
        image.SetChannels(new Point2i(0, 0), [3, 99, 2]);
        image.SetChannels(new Point2i(1, 0), [1, 99, 2]);
        reference.SetChannels(new Point2i(0, 0), [2, 1]);
        reference.SetChannels(new Point2i(1, 0), [1, 4]);
        ImageChannelDesc rb = image.GetChannelDesc(["R", "B"]);
        var mae = image.MAE(rb, reference);
        var mse = image.MSE(rb, reference);
        var mrse = image.MRSE(rb, reference);
        Assert.Equal(2.5f, mae[0]);
        Assert.Equal(.5f, mae[1]);
        Assert.Equal(6.5f, mse[0]);
        Assert.Equal(.5f, mse[1]);
        Assert.Equal((4 / (1.01 * 1.01) + 9 / (4.01 * 4.01)) / 2, mrse[0], 1e-6);
        Assert.Equal(.5 / (1.01 * 1.01), mrse[1], 1e-6);
        var error = Assert.Throws<FatalErrorException>(() => image.MSE(image.GetChannelDesc(["G"]), reference));
        Assert.Contains("Channels not found", error.Message);
        Assert.Contains("G", error.Message);
    }

    [Fact]
    public void CopyRectOut()
    {
        Point2i res = new(29, 14);

        foreach (PixelFormat format in AllFormats)
        {
            // for (int nc : { 1, 3 }) {
            for (int nc = 1; nc < 4; ++nc)
            {
                float[] orig = GetFloatPixels(res, nc);

                List<string> channelNames = ["A"];
                for (int i = 1; i < nc; ++i)
                    channelNames.Add(new string((char)('A' + 1), 1));

                Image image = new(format, res, channelNames.ToArray(), ColorEncoding.Linear);

                int origIter = 0;
                for (int y = 0; y < res[1]; ++y)
                    for (int x = 0; x < res[0]; ++x)
                        for (int c = 0; c < nc; ++c, ++origIter)
                            image.SetChannel(new Point2i(x, y), c, orig[origIter]);

                Bounds2i extent = new(new Point2i(2, 3), new Point2i(5, 10));
                float[] buf = new float[extent.Area() * nc];

                image.CopyRectOut(extent, buf);

                // Iterate through the points in the extent and the buffer
                // together.
                int bufIter = 0;
                foreach (Point2i p in extent)
                {
                    for (int c = 0; c < nc; ++c)
                    {
                        Assert.True(bufIter < buf.Length);
                        Assert.Equal((float)image.GetChannel(p, c), buf[bufIter]);
                        ++bufIter;
                    }
                }
            }
        }
    }

    [Fact]
    public void CopyRectIn()
    {
        Point2i res = new(17, 32);
        RNG rng = new();

        foreach (PixelFormat format in AllFormats)
        {
            for (int nc = 1; nc < 4; ++nc)
            {
                float[] orig = GetFloatPixels(res, nc);

                List<string> channelNames = ["A"];
                for (int i = 1; i < nc; ++i)
                    channelNames.Add(new string((char)('A' + 1), 1));

                Image image = new(format, res, channelNames.ToArray(), ColorEncoding.Linear);
                int origIter = 0;
                for (int y = 0; y < res[1]; ++y)
                    for (int x = 0; x < res[0]; ++x)
                        for (int c = 0; c < nc; ++c, ++origIter)
                            image.SetChannel(new Point2i(x, y), c, orig[origIter]);

                Bounds2i extent = new(new Point2i(10, 23), new Point2i(17, 28));
                float[] buf = new float[extent.Area() * nc];
                for (int i = 0; i < buf.Length; ++i)
                    buf[i] = rng.Uniform<float>();

                image.CopyRectIn(extent, buf);

                // Iterate through the points in the extent and the buffer
                // together.
                int bufIter = 0;
                foreach (Point2i p in extent)
                {
                    for (int c = 0; c < nc; ++c)
                    {
                        Assert.True(bufIter < buf.Length);
                        if (format == PixelFormat.U256)
                        {
                            Float err = FMath.Abs(image.GetChannel(p, c) - Clamp(buf[bufIter], 0, 1));
                            Assert.True(err < 0.501f / 255f);
                        }
                        else
                        {
                            Float qv = modelQuantization(buf[bufIter], format);
                            Assert.Equal(qv, image.GetChannel(p, c));
                        }
                        ++bufIter;
                    }
                }
            }
        }
    }

    [Fact]
    public void PfmIO()
    {
        Point2i res = new(16, 49);
        float[] rgbPixels = GetFloatPixels(res, 3);

        Image image = new(rgbPixels, res, ["R", "G", "B"]);
        string fn = InTestDir("test.pfm");
        Assert.True(image.Write(fn));
        ImageAndMetadata read = Image.Read(fn);
        Assert.True(RGBColorSpace.sRGB == read.metadata.GetColorSpace());

        Assert.Equal(image.Resolution(), read.image.Resolution());
        Assert.Equal(PixelFormat.Float, read.image.Format());
        Assert.Equal(3, read.image.NChannels());

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < 3; ++c)
                    Assert.Equal(image.GetChannel(new Point2i(x, y), c), read.image.GetChannel(new Point2i(x, y), c));

        Assert.True(RemoveFile(fn));
    }

    [Fact]
    public void ExrIO()
    {
        Point2i res = new(16, 49);
        float[] rgbPixels = GetFloatPixels(res, 3);

        foreach (PixelFormat format in AllFormats)
        {
            Image image = new(format, res, ["R", "G", "B"], ColorEncoding.Linear);
            image.CopyRectIn(new Bounds2i(new Point2i(0, 0), res), rgbPixels);

            // Check CopyRectIn()
            int offset = 0;
            for (int y = 0; y < res.y; ++y)
                for (int x = 0; x < res.x; ++x)
                    for (int c = 0; c < 3; ++c, ++offset)
                    {
                        if (format == PixelFormat.U256)
                        {
                        }
                        else if (format == PixelFormat.Half)
                            Assert.Equal((Float)(Half)(float)rgbPixels[offset], image.GetChannel(new Point2i(x, y), c));
                        else if (format == PixelFormat.Float)
                            Assert.Equal(rgbPixels[offset], image.GetChannel(new Point2i(x, y), c));
                    }

            ImageMetadata metadata = new();
            metadata.colorSpace = RGBColorSpace.ACES2065_1;
            string fn = InTestDir("test.exr");
            Assert.True(image.Write(fn, metadata));

            ImageAndMetadata read = Image.Read(fn);

            Assert.Equal(image.Resolution(), read.image.Resolution());
            Assert.True(RGBColorSpace.ACES2065_1 == read.metadata.GetColorSpace());
            if (!Is8Bit(format))
                Assert.Equal(format, read.image.Format());

            ImageChannelDesc rgbDesc = read.image.GetChannelDesc(["R", "G", "B"]);
            Assert.True((bool)rgbDesc);

            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                {
                    ImageChannelValues v = read.image.GetChannels(new Point2i(x, y), rgbDesc);
                    for (int c = 0; c < 3; ++c)
                        if (Is8Bit(format))
                            Assert.Equal((Float)(Half)(float)image.GetChannel(new Point2i(x, y), c), v[c]);
                        else if (Is16Bit(format))
                            Assert.Equal((Float)(Half)(float)image.GetChannel(new Point2i(x, y), c), v[c]);
                        else
                            Assert.Equal(image.GetChannel(new Point2i(x, y), c), v[c]);
                }

            Assert.True(RemoveFile(fn));
        }
    }

    [Fact]
    public void ExrNoMetadata()
    {
        Point2i res = new(16, 32);
        float[] rgbPixels = GetFloatPixels(res, 3);
        Image image = new(rgbPixels, res, ["R", "G", "B"]);

        string filename = InTestDir("nometadata.exr");
        ImageMetadata writeMetadata = new();
        writeMetadata.colorSpace = RGBColorSpace.ACES2065_1;
        Assert.True(image.Write(filename, writeMetadata));

        ImageAndMetadata read = Image.Read(filename);
        ImageMetadata metadata = read.metadata;
        Assert.True(RGBColorSpace.ACES2065_1 == metadata.GetColorSpace());

        // All of the metadata should be unset
        Assert.False(metadata.renderTimeSeconds.HasValue);
        Assert.False(metadata.cameraFromWorld.HasValue);
        Assert.False(metadata.NDCFromWorld.HasValue);
        Assert.True(metadata.pixelBounds.HasValue);
        Assert.Equal(new Bounds2i(new Point2i(0, 0), res), metadata.pixelBounds!.Value);
        Assert.True(metadata.fullResolution.HasValue);
        Assert.Equal(res, metadata.fullResolution!.Value);
        Assert.Empty(metadata.strings);
        Assert.Empty(metadata.stringVectors);

        Assert.True(RemoveFile(filename));
    }

    [Fact]
    public void ExrMetadata()
    {
        Point2i res = new(16, 32);
        float[] rgbPixels = GetFloatPixels(res, 3);
        Image image = new(rgbPixels, res, ["R", "G", "B"]);

        string filename = InTestDir("metadata.exr");
        ImageMetadata outMetadata = new();
        outMetadata.colorSpace = RGBColorSpace.Rec2020;
        outMetadata.renderTimeSeconds = 1234;
        SquareMatrix4 w2c = new(3, 1, 4, 1, 5, 9, 2, Pi, 2, 7, 1, 8, 2, 8, 1, MathF.Exp(1f));
        SquareMatrix4 w2n = new(1.5f, 2.5f, 3.5f, 4.75f, 5.333f, 6.2135f, -351.2f, -552f, 63.2f, 47.2f, Pi,
                                MathF.Cos(1f), 0, -14, 6, 1e-10f);
        // Must be the same area as image resolution.
        Bounds2i pb = new(new Point2i(2, 10), new Point2i(18, 42));
        Point2i fullRes = new(1000, 200);
        SortedDictionary<string, List<string>> stringVectors = new(StringComparer.Ordinal);
        stringVectors["yolo"] = ["foo", "bar"];

        outMetadata.cameraFromWorld = w2c;
        outMetadata.NDCFromWorld = w2n;
        outMetadata.pixelBounds = pb;
        outMetadata.fullResolution = fullRes;
        outMetadata.strings["pbrt"] = "v4";
        outMetadata.stringVectors = stringVectors;
        Assert.True(image.Write(filename, outMetadata));

        ImageAndMetadata read = Image.Read(filename);
        ImageMetadata inMetadata = read.metadata;

        Assert.True(RGBColorSpace.Rec2020 == inMetadata.GetColorSpace());

        Assert.True(inMetadata.renderTimeSeconds.HasValue);
        Assert.Equal(1234, inMetadata.renderTimeSeconds!.Value);

        Assert.True(inMetadata.cameraFromWorld.HasValue);
        // The OpenEXR M44f attributes store binary32 even when Float is double.
        for (int i = 0; i < 4; ++i)
            for (int j = 0; j < 4; ++j)
            {
                w2c[i, j] = (float)w2c[i, j];
                w2n[i, j] = (float)w2n[i, j];
            }
        Assert.Equal(w2c, inMetadata.cameraFromWorld!.Value);

        Assert.True(inMetadata.NDCFromWorld.HasValue);
        Assert.Equal(w2n, inMetadata.NDCFromWorld!.Value);

        Assert.True(inMetadata.pixelBounds.HasValue);
        Assert.Equal(pb, inMetadata.pixelBounds!.Value);

        Assert.True(inMetadata.fullResolution.HasValue);
        Assert.Equal(fullRes, inMetadata.fullResolution!.Value);

        Assert.Single(inMetadata.strings);
        Assert.Equal("v4", inMetadata.strings["pbrt"]);

        Assert.Single(inMetadata.stringVectors);
        // (pbrt checks the written stringVectors here; this checks what was read.)
        Assert.True(inMetadata.stringVectors.TryGetValue("yolo", out List<string>? sv));
        Assert.Equal("foo", sv![0]);
        Assert.Equal("bar", sv[1]);

        Assert.True(RemoveFile(filename));
    }

    [Fact]
    public void PngYIO()
    {
        Point2i res = new(11, 50);
        byte[] rgbPixels = GetU8Pixels(res, 1);

        Image image = new(rgbPixels, res, ["Y"], ColorEncoding.sRGB);
        string fn = InTestDir("test.png");
        Assert.True(image.Write(fn));
        ImageAndMetadata read = Image.Read(fn);

        Assert.Equal(image.Resolution(), read.image.Resolution());
        Assert.Equal(PixelFormat.U256, read.image.Format());
        Assert.NotNull(read.image.Encoding());

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                Assert.Equal(SRGB8ToLinear(rgbPixels[y * res[0] + x]), read.image.GetChannel(new Point2i(x, y), 0));

        Assert.True(RemoveFile(fn));
    }

    private static void CheckPngRgb(string fn)
    {
        Point2i res = new(11, 50);
        byte[] rgbPixels = GetU8Pixels(res, 3);

        Image image = new(rgbPixels, res, ["R", "G", "B"], ColorEncoding.sRGB);
        Assert.True(image.Write(fn));
        ImageAndMetadata read = Image.Read(fn);

        Assert.Equal(image.Resolution(), read.image.Resolution());
        Assert.Equal(PixelFormat.U256, read.image.Format());
        Assert.NotNull(read.image.Encoding());
        // EXPECT_EQ(*read.image.Encoding(), *ColorEncoding::sRGB);
        Assert.NotNull(read.metadata.colorSpace);
        Assert.True(RGBColorSpace.sRGB == read.metadata.GetColorSpace());

        // (pbrt compares against _image_ here; this checks _read.image_.)
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < 3; ++c)
                    Assert.Equal(SRGB8ToLinear(rgbPixels[c + 3 * (y * res[0] + x)]),
                                 read.image.GetChannel(new Point2i(x, y), c));

        Assert.True(RemoveFile(fn));
    }

    [Fact]
    public void PngRgbIO() => CheckPngRgb(InTestDir("test-rgb.png"));

    [Fact]
    public void PngEmojiIO() =>
        // trex.png
        CheckPngRgb(InTestDir("\U0001F996.png"));

    [Fact]
    public void QoiRgbIO()
    {
        Point2i res = new(11, 50);
        byte[] rgbPixels = GetU8Pixels(res, 3);

        Image image = new(rgbPixels, res, ["R", "G", "B"], ColorEncoding.sRGB);
        string fn = InTestDir("test.qoi");
        Assert.True(image.Write(fn));
        ImageAndMetadata read = Image.Read(fn);

        Assert.Equal(image.Resolution(), read.image.Resolution());
        Assert.Equal(PixelFormat.U256, read.image.Format());
        Assert.NotNull(read.image.Encoding());
        Assert.NotNull(read.metadata.colorSpace);
        Assert.True(RGBColorSpace.sRGB == read.metadata.GetColorSpace());

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < 3; ++c)
                    Assert.Equal(SRGB8ToLinear(rgbPixels[c + 3 * (y * res[0] + x)]),
                                 read.image.GetChannel(new Point2i(x, y), c));

        Assert.True(RemoveFile(fn));
    }

    [Fact]
    public void QoiRgbaIO()
    {
        Point2i res = new(11, 50);
        byte[] rgbPixels = GetU8Pixels(res, 4);

        // Intentionally out of normal order...
        Image image = new(rgbPixels, res, ["A", "R", "G", "B"], ColorEncoding.sRGB);
        string fn = InTestDir("test-rgba.qoi");
        Assert.True(image.Write(fn));
        ImageAndMetadata read = Image.Read(fn);

        Assert.Equal(image.Resolution(), read.image.Resolution());
        Assert.Equal(PixelFormat.U256, read.image.Format());
        Assert.NotNull(read.image.Encoding());
        Assert.NotNull(read.metadata.colorSpace);
        Assert.True(RGBColorSpace.sRGB == read.metadata.GetColorSpace());

        ImageChannelDesc desc = image.GetChannelDesc(["A", "R", "G", "B"]);
        Assert.True((bool)desc);

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
            {
                ImageChannelValues v = image.GetChannels(new Point2i(x, y), desc);
                for (int c = 0; c < 4; ++c)
                {
                    byte raw = rgbPixels[c + 4 * (y * res[0] + x)];
                    Float expected = (c == 0) ? (raw / (Float)255) : SRGB8ToLinear(raw);
                    Assert.Equal(expected, v[c]);
                }
            }

        // Not in image_test.cpp: the file has the channels in RGBA order.
        ImageChannelDesc readDesc = read.image.GetChannelDesc(["A", "R", "G", "B"]);
        Assert.True((bool)readDesc);
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
            {
                ImageChannelValues v = read.image.GetChannels(new Point2i(x, y), readDesc);
                for (int c = 0; c < 4; ++c)
                {
                    byte raw = rgbPixels[c + 4 * (y * res[0] + x)];
                    Float expected = (c == 0) ? (raw / (Float)255) : SRGB8ToLinear(raw);
                    Assert.Equal(expected, v[c]);
                }
            }

        Assert.True(RemoveFile(fn));
    }

    [Fact]
    public void SampleSimple()
    {
        float[] texels = [0, 1, 0, 0];
        Image zeroOne = new(texels, new Point2i(2, 2), ["Y"]);
        PiecewiseConstant2D distrib = new(zeroOne.GetSamplingDistribution());
        RNG rng = new();
        for (int i = 0; i < 1000; ++i)
        {
            Point2f u = new(rng.Uniform<Float>(), rng.Uniform<Float>());
            Point2f p = distrib.Sample(u, out Float pdf, out _);
            // Due to bilerp on lookup, the non-zero range goes out a bit.
            Assert.True(p.x >= 0.5);
            Assert.True(p.y <= 0.5);
        }
    }

    [Fact]
    public void SampleLinear()
    {
        int w = 500, h = 500;
        List<float> v = [];
        for (int y = 0; y < h; ++y)
        {
            Float fy = (y + .5f) / h;
            for (int x = 0; x < w; ++x)
            {
                Float fx = (x + .5f) / w;
                // This integrates to 1 over [0,1]^2
                Float f = fx + fy;
                v.Add((float)f);
            }
        }

        Image image = new(v.ToArray(), new Point2i(w, h), ["Y"]);
        PiecewiseConstant2D distrib = new(image.GetSamplingDistribution());
        RNG rng = new();
        for (int i = 0; i < 1000; ++i)
        {
            Point2f u = new(rng.Uniform<Float>(), rng.Uniform<Float>());
            Point2f p = distrib.Sample(u, out Float pdf, out _);
            Float f = p.x + p.y;
            // Allow some error since PiecewiseConstant2D uses a piecewise constant
            // sampling distribution.
            Assert.True(FMath.Abs(f - pdf) <= 3e-3, $"{u}, f: {f}, pdf: {pdf}");
        }
    }

    [Fact]
    public void SampleSinCos()
    {
        int w = 500, h = 500;
        static Float f(Point2f p) => (Float)Math.Abs(Math.Sin(3.0 * p.x) * Sqr(Math.Cos(4.0 * p.y)));
        // Integral of f over [0,1]^2
        Float integral = (Float)(1.0 / 24.0 * Sqr(Math.Sin(1.5)) * (8 + Math.Sin(8.0)));

        List<float> v = [];
        for (int y = 0; y < h; ++y)
        {
            Float fy = (y + .5f) / h;
            for (int x = 0; x < w; ++x)
            {
                Float fx = (x + .5f) / w;
                v.Add((float)f(new Point2f(fx, fy)));
            }
        }

        Image image = new(v.ToArray(), new Point2i(w, h), ["Y"]);
        PiecewiseConstant2D distrib = new(image.GetSamplingDistribution());
        RNG rng = new();
        for (int i = 0; i < 1000; ++i)
        {
            Point2f u = new(rng.Uniform<Float>(), rng.Uniform<Float>());
            Point2f p = distrib.Sample(u, out Float pdf, out _);
            Float fp = f(p);
            // Allow some error since PiecewiseConstant2D uses a piecewise constant
            // sampling distribution.
            Assert.True(FMath.Abs(fp - pdf * integral) <= .02f, $"{u}, fp: {fp}, pdf: {pdf}");
        }
    }

    [Fact]
    public void Wrap2D()
    {
        float[] texels = [0, 1, 0, 0, 0, 0, 0, 0, 0];
        Image zeroOne = new(texels, new Point2i(3, 3), ["Y"]);

        Assert.Equal(1, zeroOne.GetChannel(new Point2i(1, -1), 0, new WrapMode2D(WrapMode.Clamp, WrapMode.Clamp)));
        Assert.Equal(1, zeroOne.GetChannel(new Point2i(1, -1), 0, new WrapMode2D(WrapMode.Black, WrapMode.Clamp)));
        Assert.Equal(0, zeroOne.GetChannel(new Point2i(1, -1), 0, new WrapMode2D(WrapMode.Black, WrapMode.Repeat)));
        Assert.Equal(0, zeroOne.GetChannel(new Point2i(1, -1), 0, new WrapMode2D(WrapMode.Clamp, WrapMode.Black)));

        Assert.Equal(0, zeroOne.GetChannel(new Point2i(1, 3), 0, new WrapMode2D(WrapMode.Clamp, WrapMode.Clamp)));
        Assert.Equal(0, zeroOne.GetChannel(new Point2i(1, 3), 0, new WrapMode2D(WrapMode.Repeat, WrapMode.Clamp)));
        Assert.Equal(1, zeroOne.GetChannel(new Point2i(1, 3), 0, new WrapMode2D(WrapMode.Black, WrapMode.Repeat)));
        Assert.Equal(0, zeroOne.GetChannel(new Point2i(1, 3), 0, new WrapMode2D(WrapMode.Clamp, WrapMode.Black)));

        Assert.Equal(0.5f, zeroOne.BilerpChannel(new Point2f(0.5f, 0f), 0, WrapMode.Repeat));
        Assert.Equal(0.5f, zeroOne.BilerpChannel(new Point2f(0.5f, 0f), 0, WrapMode.Black));
        Assert.Equal(1, zeroOne.BilerpChannel(new Point2f(0.5f, 0f), 0, WrapMode.Clamp));
    }

    [Fact]
    public void Select()
    {
        Point2i res = new(4, 9);
        float[] pix = GetFloatPixels(res, 4);
        Image image = new(pix, res, ["A", "B", "G", "R"]);

        ImageChannelDesc aDesc = image.GetChannelDesc(["A"]);
        Assert.True((bool)aDesc);
        Image aImage = image.SelectChannels(aDesc);

        Assert.Equal(aImage.Resolution(), image.Resolution());
        Assert.Equal(1, aImage.NChannels());
        Assert.Single(aImage.ChannelNames());
        Assert.Equal("A", aImage.ChannelNames()[0]);
        for (int y = 0; y < res.y; ++y)
            for (int x = 0; x < res.x; ++x)
                Assert.Equal(aImage.GetChannel(new Point2i(x, y), 0), image.GetChannel(new Point2i(x, y), 0));

        ImageChannelDesc rgDesc = image.GetChannelDesc(["R", "G"]);
        Assert.True((bool)rgDesc);
        Image rgImage = image.SelectChannels(rgDesc);
        Assert.Equal(rgImage.Resolution(), image.Resolution());
        Assert.Equal(2, rgImage.NChannels());
        Assert.Equal(2, rgImage.ChannelNames().Count);
        Assert.Equal("R", rgImage.ChannelNames()[0]);
        Assert.Equal("G", rgImage.ChannelNames()[1]);
        for (int y = 0; y < res.y; ++y)
            for (int x = 0; x < res.x; ++x)
            {
                Assert.Equal(rgImage.GetChannel(new Point2i(x, y), 0), image.GetChannel(new Point2i(x, y), 3));
                Assert.Equal(rgImage.GetChannel(new Point2i(x, y), 1), image.GetChannel(new Point2i(x, y), 2));
            }
    }
}

public class ImageIOTests
{
    private static void TestRoundTrip(string fn)
    {
        Point2i res = new(16, 29);
        Image image = new(PixelFormat.Float, res, ["R", "G", "B"]);
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                image.SetChannels(new Point2i(x, y),
                                  [(Float)x / (Float)(res[0] - 1), (Float)y / (Float)(res[1] - 1), -1.5f]);

        string filename = ImageTests.InTestDir(fn);
        Assert.True(image.Write(filename));

        ImageAndMetadata readImage = Image.Read(filename);
        Assert.Equal(res, readImage.image.Resolution());

        ImageChannelDesc rgbDesc = readImage.image.GetChannelDesc(["R", "G", "B"]);
        Assert.True((bool)rgbDesc);

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
            {
                ImageChannelValues rgb = readImage.image.GetChannels(new Point2i(x, y), rgbDesc);

                for (int c = 0; c < 3; ++c)
                {
                    float wrote = (float)image.GetChannel(new Point2i(x, y), c);
                    float delta = (float)(wrote - rgb[c]);
                    string where = $"{filename}:({x}, {y}) c = {c} wrote {wrote}, read {rgb[c]}, delta = {delta}";
                    if (HasExtension(filename, "pfm"))
                        // Everything should come out exact.
                        Assert.True(delta == 0, where);
                    else if (HasExtension(filename, "exr"))
                    {
                        if (c == 2)
                            // -1.5 is exactly representable as a float.
                            Assert.True(delta == 0, where);
                        else
                            Assert.True(MathF.Abs(delta) < .001, where);
                    }
                    else
                    {
                        // 8 bit format...
                        if (c == 2)
                            // -1.5 should be clamped to zero.
                            Assert.True(rgb[c] == 0, where + " (expected 0 back)");
                        else
                            // Allow a fair amount of slop, since there's an sRGB
                            // conversion before quantization to 8-bits...
                            Assert.True(MathF.Abs(delta) < .02, where);
                    }
                }
            }

        // Clean up
        Assert.True(RemoveFile(filename));
    }

    [Fact]
    public void RoundTripEXR() => TestRoundTrip("out.exr");

    [Fact]
    public void RoundTripPFM() => TestRoundTrip("out.pfm");

    [Fact]
    public void RoundTripPNG() => TestRoundTrip("out.png");

    [Fact]
    public void RoundTripQOI() => TestRoundTrip("out.qoi");

    [Fact]
    public void RGBAAlphaLinear()
    {
        Point2i res = new(4, 4);
        byte[] raw = new byte[4 * res.x * res.y];
        Array.Fill(raw, (byte)128);
        Image img = new(raw, res, ["R", "G", "B", "A"], ColorEncoding.sRGB);

        Float expectedRGB = SRGB8ToLinear(128);
        Float expectedA = 128f / 255f;
        Assert.True(FMath.Abs(img.GetChannel(new Point2i(0, 0), 0) - expectedRGB) < 1e-5f);
        Assert.True(FMath.Abs(img.GetChannel(new Point2i(0, 0), 3) - expectedA) < 1e-5f);
        Assert.True(FMath.Abs(img.BilerpChannel(new Point2f(0.5f, 0.5f), 0, WrapMode.Repeat) - expectedRGB) < 1e-5f);
        Assert.True(FMath.Abs(img.BilerpChannel(new Point2f(0.5f, 0.5f), 3, WrapMode.Repeat) - expectedA) < 1e-5f);

        ImageChannelValues all = img.GetChannels(new Point2i(1, 2));
        Assert.True(FMath.Abs(all[0] - expectedRGB) < 1e-5f);
        Assert.True(FMath.Abs(all[3] - expectedA) < 1e-5f);

        ImageChannelDesc aDesc = img.GetChannelDesc(["A"]);
        Assert.True((bool)aDesc);
        Assert.True(FMath.Abs(img.GetChannels(new Point2i(1, 2), aDesc)[0] - expectedA) < 1e-5f);

        Image aOnly = img.SelectChannels(aDesc);
        Assert.True(FMath.Abs(aOnly.GetChannel(new Point2i(1, 2), 0) - expectedA) < 1e-5f);

        Image flt = img.ConvertToFormat(PixelFormat.Float);
        Assert.True(FMath.Abs(flt.GetChannel(new Point2i(1, 2), 0) - expectedRGB) < 1e-5f);
        Assert.True(FMath.Abs(flt.GetChannel(new Point2i(1, 2), 3) - expectedA) < 1e-5f);

        Image rt8 = flt.ConvertToFormat(PixelFormat.U256, ColorEncoding.sRGB);
        Assert.True(FMath.Abs(rt8.GetChannel(new Point2i(1, 2), 0) - expectedRGB) < 1e-2f);
        Assert.True(FMath.Abs(rt8.GetChannel(new Point2i(1, 2), 3) - expectedA) < 1e-2f);

        float[] rect = new float[4 * res.x * res.y];
        img.CopyRectOut(new Bounds2i(new Point2i(0, 0), res), rect);
        Assert.True(FMath.Abs(rect[0] - expectedRGB) < 1e-5f);
        Assert.True(FMath.Abs(rect[3] - expectedA) < 1e-5f);

        List<Image> pyr = Image.GeneratePyramid(img, WrapMode.Repeat);
        Assert.True(pyr.Count >= 2);
        Assert.True(FMath.Abs(pyr[^1].GetChannel(new Point2i(0, 0), 0) - expectedRGB) < 1e-2f);
        Assert.True(FMath.Abs(pyr[^1].GetChannel(new Point2i(0, 0), 3) - expectedA) < 1e-2f);

        Point2i rtRes = new(20, 20);
        Image fimg = new(PixelFormat.Float, rtRes, ["R", "G", "B", "A"]);
        for (int y = 0; y < rtRes.y; ++y)
            for (int x = 0; x < rtRes.x; ++x)
                fimg.SetChannels(new Point2i(x, y),
                                 [(Float)x / (rtRes.x - 1), (Float)y / (rtRes.y - 1), 0.75f, 0.5f]);

        foreach (string fn in new[] { "rgba_alpha_linear.png", "rgba_alpha_linear.qoi" })
        {
            string path = ImageTests.InTestDir(fn);
            Assert.True(fimg.Write(path));
            ImageAndMetadata rd = Image.Read(path);
            Assert.Equal(4, rd.image.NChannels());
            Assert.True(FMath.Abs(rd.image.GetChannel(new Point2i(10, 10), 0) - 10f / 19f) < 0.02f);
            Assert.True(FMath.Abs(rd.image.GetChannel(new Point2i(10, 10), 3) - 0.5f) < 0.01f);
            Assert.True(RemoveFile(path));
        }
    }

    // Not in image_test.cpp: checks for the port.

    [Fact]
    public void ReadHDR()
    {
        // A tiny uncompressed Radiance RGBE file (widths < 8 aren't RLE
        // encoded): pixel (x, y) = (x + 1, y + 1, 0.5) * 2^e.
        int w = 3, h = 2;
        using MemoryStream m = new();
        m.Write(System.Text.Encoding.ASCII.GetBytes($"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y {h} +X {w}\n"));
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x)
                m.Write([(byte)(64 * (x + 1)), (byte)(64 * (y + 1)), 32, 128 + 1]);
        string fn = ImageTests.InTestDir("test.hdr");
        File.WriteAllBytes(fn, m.ToArray());

        ImageAndMetadata read = Image.Read(fn);
        Assert.Equal(new Point2i(w, h), read.image.Resolution());
        Assert.Equal(PixelFormat.Float, read.image.Format());
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x)
            {
                // stb_image decodes m * 2^(e - (128 + 8)).
                ImageChannelValues v = read.image.GetChannels(new Point2i(x, y));
                Assert.Equal(64 * (x + 1) / 256f * 2, v[0]);
                Assert.Equal(64 * (y + 1) / 256f * 2, v[1]);
                Assert.Equal(32 / 256f * 2, v[2]);
            }
        Assert.True(RemoveFile(fn));
    }

    [Fact]
    public void ReadOtherFormats()
    {
        // Other formats go through stb_image (StbImageSharp); a 24-bit BMP.
        int w = 5, h = 3, stride = (3 * w + 3) & ~3;
        using MemoryStream m = new();
        using BinaryWriter b = new(m);
        b.Write((byte)'B');
        b.Write((byte)'M');
        b.Write(54 + stride * h);
        b.Write(0);
        b.Write(54);
        b.Write(40);
        b.Write(w);
        b.Write(h);
        b.Write((short)1);
        b.Write((short)24);
        b.Write(0);
        b.Write(stride * h);
        b.Write(2835);
        b.Write(2835);
        b.Write(0);
        b.Write(0);
        for (int y = h - 1; y >= 0; --y)  // bottom-up
        {
            for (int x = 0; x < w; ++x)
            {
                b.Write((byte)(10 * y));      // B
                b.Write((byte)(20 * x));      // G
                b.Write((byte)(x + 7 * y));   // R
            }
            for (int i = 3 * w; i < stride; ++i)
                b.Write((byte)0);
        }
        b.Flush();
        string fn = ImageTests.InTestDir("test.bmp");
        File.WriteAllBytes(fn, m.ToArray());

        ImageAndMetadata read = Image.Read(fn);
        Assert.Equal(new Point2i(w, h), read.image.Resolution());
        Assert.Equal(PixelFormat.U256, read.image.Format());
        ImageChannelDesc rgb = read.image.GetChannelDesc(["R", "G", "B"]);
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x)
            {
                ImageChannelValues v = read.image.GetChannels(new Point2i(x, y), rgb);
                Assert.Equal(SRGB8ToLinear((byte)(x + 7 * y)), v[0]);
                Assert.Equal(SRGB8ToLinear((byte)(20 * x)), v[1]);
                Assert.Equal(SRGB8ToLinear((byte)(10 * y)), v[2]);
            }
        Assert.True(RemoveFile(fn));

        File.WriteAllText(fn, "not an image");
        Assert.Throws<FatalErrorException>(() => Image.Read(fn));
        Assert.True(RemoveFile(fn));
    }

    // Ordinary reads keep the grey channel. Texture reads can retain alpha.
    [Theory]
    [InlineData(0, 8, false)]
    [InlineData(0, 16, false)]
    [InlineData(0, 8, true)]
    [InlineData(0, 16, true)]
    [InlineData(4, 8, false)]
    [InlineData(4, 16, false)]
    public void PngGrey(int colorType, int bitDepth, bool trns)
    {
        static uint Crc32(ReadOnlySpan<byte> data)
        {
            uint crc = 0xffffffff;
            foreach (byte b in data)
            {
                crc ^= b;
                for (int k = 0; k < 8; ++k)
                    crc = (crc & 1) != 0 ? 0xedb88320 ^ (crc >> 1) : crc >> 1;
            }
            return ~crc;
        }
        static byte[] Chunk(string type, byte[] data)
        {
            byte[] c = new byte[12 + data.Length];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(c, data.Length);
            System.Text.Encoding.ASCII.GetBytes(type).CopyTo(c, 4);
            data.CopyTo(c, 8);
            System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(
                c.AsSpan(8 + data.Length), Crc32(c.AsSpan(4, 4 + data.Length)));
            return c;
        }
        int w = 5, h = 3, bytesPerPixel = (colorType == 4 ? 2 : 1) * bitDepth / 8;
        MemoryStream raw = new();
        using (System.IO.Compression.ZLibStream z = new(raw, System.IO.Compression.CompressionLevel.Optimal, true))
            for (int y = 0; y < h; ++y)
            {
                z.WriteByte(0);
                for (int i = 0; i < w * bytesPerPixel; ++i)
                    z.WriteByte((byte)(37 * i + 11 * y));
            }
        byte[] ihdr = [0, 0, 0, (byte)w, 0, 0, 0, (byte)h, (byte)bitDepth, (byte)colorType, 0, 0, 0];
        byte[] png = [0x89, (byte)'P', (byte)'N', (byte)'G', 13, 10, 26, 10, .. Chunk("IHDR", ihdr),
                      .. (trns ? Chunk("tRNS", [0, 37]) : []), .. Chunk("IDAT", raw.ToArray()), .. Chunk("IEND", [])];
        string fn = ImageTests.InTestDir($"grey-{colorType}-{bitDepth}-{trns}.png");
        File.WriteAllBytes(fn, png);
        Image image = Image.Read(fn).image;
        Assert.Equal(new Point2i(w, h), image.Resolution());
        Assert.Equal(["Y"], image.ChannelNames());
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x)
            {
                // The grey sample is the first of each pixel's samples.
                int i = x * bytesPerPixel;
                byte hi = (byte)(37 * i + 11 * y), lo = (byte)(37 * (i + 1) + 11 * y);
                Float v = image.GetChannel(new Point2i(x, y), 0);
                if (bitDepth == 16)
                    Assert.Equal(ColorEncoding.sRGB.ToFloatLinear(((hi << 8) + lo) / 65535f), v, 1e-3f);
                else
                    Assert.Equal(SRGB8ToLinear(hi), v);
            }
        Assert.True(RemoveFile(fn));
    }

    [Fact]
    public void PyramidAndResize()
    {
        // Non-power-of-2 images are resized up; each level averages the
        // previous one.
        Point2i res = new(5, 3);
        float[] pix = ImageTests.GetFloatPixels(res, 1);
        for (int i = 0; i < pix.Length; ++i)
            pix[i] = MathF.Abs(pix[i]);
        Image image = new(pix, res, ["Y"]);
        List<Image> pyramid = Image.GeneratePyramid(image, WrapMode.Clamp);
        Assert.Equal(4, pyramid.Count);
        Assert.Equal(new Point2i(8, 4), pyramid[0].Resolution());
        Assert.Equal(new Point2i(1, 1), pyramid[^1].Resolution());
        for (int l = 1; l < pyramid.Count; ++l)
        {
            Image prev = pyramid[l - 1], cur = pyramid[l];
            for (int y = 0; y < cur.Resolution().y; ++y)
                for (int x = 0; x < cur.Resolution().x; ++x)
                {
                    Float avg = 0;
                    int n = 0;
                    for (int dy = 0; dy < 2; ++dy)
                        for (int dx = 0; dx < 2; ++dx)
                        {
                            Point2i p = new(Math.Min(2 * x + dx, prev.Resolution().x - 1),
                                            Math.Min(2 * y + dy, prev.Resolution().y - 1));
                            avg += prev.GetChannel(p, 0);
                            ++n;
                        }
                    Assert.Equal(avg / n, cur.GetChannel(new Point2i(x, y), 0), 1e-5f);
                }
        }
    }

    [Fact]
    public void U256MultiChannelGetChannels()
    {
        // Exercises the heap fallback in Image.GetChannels when U256 NChannels() > 16.
        const int nc = 32;
        string[] names = Enumerable.Range(0, nc).Select(i => $"c{i}").ToArray();
        byte[] pixels = new byte[2 * 2 * nc];
        for (int p = 0; p < 4; ++p)
            for (int c = 0; c < nc; ++c)
                pixels[p * nc + c] = (byte)((p * 37 + c * 7) & 0xff);
        Image img = new(pixels, new Point2i(2, 2), names, ColorEncoding.sRGB);

        for (int y = 0; y < 2; ++y)
            for (int x = 0; x < 2; ++x)
            {
                ImageChannelValues cv = img.GetChannels(new Point2i(x, y), WrapMode.Clamp);
                Assert.Equal(nc, cv.Size);
                int p = y * 2 + x;
                for (int c = 0; c < nc; ++c)
                    Assert.Equal(SRGB8ToLinear(pixels[p * nc + c]), cv[c]);
            }
    }

    internal static byte[] MakePngChunk(string type, byte[] data, int? overrideLength = null)
    {
        static uint Crc32(ReadOnlySpan<byte> buf)
        {
            uint crc = 0xffffffff;
            foreach (byte b in buf)
            {
                crc ^= b;
                for (int k = 0; k < 8; ++k)
                    crc = (crc & 1) != 0 ? 0xedb88320 ^ (crc >> 1) : crc >> 1;
            }
            return ~crc;
        }
        byte[] c = new byte[12 + data.Length];
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(c, overrideLength ?? data.Length);
        System.Text.Encoding.ASCII.GetBytes(type).CopyTo(c, 4);
        data.CopyTo(c, 8);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(
            c.AsSpan(8 + data.Length), Crc32(c.AsSpan(4, 4 + data.Length)));
        return c;
    }

    internal static byte[] MakeZlib(byte[] payload)
    {
        using MemoryStream ms = new();
        using (System.IO.Compression.ZLibStream z = new(ms, System.IO.Compression.CompressionLevel.Optimal, true))
            z.Write(payload);
        return ms.ToArray();
    }

    [Theory]
    [InlineData(1, 3, 8)]
    [InlineData(18, 3, 8)]
    [InlineData(18, 4, 8)]
    [InlineData(18, 4, 16)]
    public void PngAverageFilterRestoresEveryByte(int width, int channels, int bits)
    {
        // Include a scalar tail after the SIMD groups. Average rounds down
        // on odd sums and uses the corresponding byte of the preceding pixel.
        PngColorType type = channels == 3 ? PngColorType.RGB : PngColorType.RGBA;
        const int height = 4;
        int bpp = channels * bits / 8, stride = width * bpp;
        byte[] pixels = new byte[stride * height], rows = new byte[(stride + 1) * height];
        for (int y = 0; y < height; ++y)
        {
            int row = y * (stride + 1);
            rows[row] = 3;
            for (int x = 0; x < stride; ++x)
            {
                int i = y * stride + x;
                pixels[i] = (byte)(113 * x + 197 * y + 31 * x * y);
                int left = x >= bpp ? pixels[i - bpp] : 0, above = y > 0 ? pixels[i - stride] : 0;
                rows[row + 1 + x] = (byte)(pixels[i] - (left + above) / 2);
            }
        }
        byte[] png = [
            137, 80, 78, 71, 13, 10, 26, 10,
            .. MakePngChunk("IHDR", [0, 0, 0, (byte)width, 0, 0, 0, height, (byte)bits, (byte)type, 0, 0, 0]),
            .. MakePngChunk("IDAT", MakeZlib(rows)),
            .. MakePngChunk("IEND", [])
        ];
        Assert.Equal(pixels, Png.Decode(png, type, bits));
    }

    [Fact]
    public void PngCorruptOverflowThrowsPngException()
    {
        byte[] sig = [0x89, (byte)'P', (byte)'N', (byte)'G', 13, 10, 26, 10];
        byte[] ihdr1x1 = [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0];

        // 1. Chunk length == int.MaxValue / uint.MaxValue (signed int32 overflow in pos + 12 + length).
        foreach (int badLen in (int[])[int.MaxValue, unchecked((int)uint.MaxValue), int.MaxValue - 10])
        {
            byte[] png = [.. sig, .. MakePngChunk("IHDR", ihdr1x1), .. MakePngChunk("IDAT", [0], badLen), .. MakePngChunk("IEND", [])];
            Assert.Throws<PngException>(() => Png.Decode(png, PngColorType.RGB, 8));
        }

        // 2. Pixel buffer size overflow in 4 * w * h (e.g. 65536 x 16384 wraps to 0; 65536 x 8192 wraps negative).
        byte[] tinyIdat = MakeZlib([0, 0, 0, 0]);
        foreach (var (w, h, colorType, bitDepth, interlace, outType, outBits) in
                 ((int, int, byte, byte, byte, PngColorType, int)[])[
                     (65536, 16384, 2, 8, 0, PngColorType.RGB, 8),
                     (65536, 8192, 2, 8, 0, PngColorType.RGB, 8),
                     (300_000_000, 1, 6, 16, 0, PngColorType.RGBA, 16),
                     // pw * bpp signed int32 overflow in DecodePass (260_000_000 * 64 > int.MaxValue)
                     (260_000_000, 1, 6, 16, 0, PngColorType.RGB, 8),
                     // Large Adam7 interlaced PNG with truncated IDAT must reject before allocating rgba
                     (20000, 20000, 2, 8, 1, PngColorType.RGB, 8),
                 ])
        {
            byte[] ihdr = new byte[13];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(ihdr, w);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(ihdr.AsSpan(4), h);
            ihdr[8] = bitDepth;
            ihdr[9] = colorType;
            ihdr[12] = interlace;
            byte[] png = [.. sig, .. MakePngChunk("IHDR", ihdr), .. MakePngChunk("IDAT", tinyIdat), .. MakePngChunk("IEND", [])];
            Assert.Throws<PngException>(() => Png.Decode(png, outType, outBits));

            string fn = ImageTests.InTestDir($"corrupt-{w}x{h}-{Guid.NewGuid():N}.png");
            File.WriteAllBytes(fn, png);
            try
            {
                Assert.Throws<FatalErrorException>(() => Image.Read(fn));
            }
            finally
            {
                Assert.True(RemoveFile(fn));
            }
        }

        // 3. Corrupt zlib bytes (including FDICT header triggering ZLibException) must throw PngException.
        foreach (byte[] badZlib in (byte[][])[
                     [0xff, 0xff, 0xff, 0xff],
                     [0x78, 0x20, 0x00, 0x00, 0x00, 0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01],
                 ])
        {
            byte[] corruptZlibPng = [.. sig, .. MakePngChunk("IHDR", ihdr1x1), .. MakePngChunk("IDAT", badZlib), .. MakePngChunk("IEND", [])];
            Assert.Throws<PngException>(() => Png.Decode(corruptZlibPng, PngColorType.RGB, 8));
            string fn = ImageTests.InTestDir($"corrupt-zlib-{Guid.NewGuid():N}.png");
            File.WriteAllBytes(fn, corruptZlibPng);
            try
            {
                Assert.Throws<FatalErrorException>(() => Image.Read(fn));
            }
            finally
            {
                Assert.True(RemoveFile(fn));
            }
        }

        // 4. Zlib bomb (1x1 RGB PNG whose IDAT expands far beyond requiredRaw = 4 bytes) must be rejected
        // immediately without unbounded inflation.
        {
            using MemoryStream bombMs = new();
            using (System.IO.Compression.ZLibStream z = new(bombMs, System.IO.Compression.CompressionLevel.Optimal, true))
            {
                byte[] zeros = new byte[65536];
                for (int i = 0; i < 128; ++i) // 8 MB of zeros
                    z.Write(zeros);
            }
            byte[] bombPng = [.. sig, .. MakePngChunk("IHDR", ihdr1x1), .. MakePngChunk("IDAT", bombMs.ToArray()), .. MakePngChunk("IEND", [])];
            long allocBefore = GC.GetAllocatedBytesForCurrentThread();
            Assert.Throws<PngException>(() => Png.Decode(bombPng, PngColorType.RGB, 8));
            long allocAfter = GC.GetAllocatedBytesForCurrentThread();
            Assert.True(allocAfter - allocBefore < 1_000_000, $"PNG zlib bomb allocated {allocAfter - allocBefore} bytes");
        }
    }

    private static byte[] MakeRawExr(int versionFlags, (string name, string type, byte[] value)[] attrs,
                                     byte[]? trailing = null)
    {
        using MemoryStream ms = new();
        static void WriteInt(Stream s, int v)
        {
            Span<byte> b = stackalloc byte[4];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(b, v);
            s.Write(b);
        }
        WriteInt(ms, 20000630);
        WriteInt(ms, 2 | versionFlags);
        foreach (var (name, type, value) in attrs)
        {
            ms.Write(System.Text.Encoding.UTF8.GetBytes(name));
            ms.WriteByte(0);
            ms.Write(System.Text.Encoding.UTF8.GetBytes(type));
            ms.WriteByte(0);
            WriteInt(ms, value.Length);
            ms.Write(value);
        }
        ms.WriteByte(0);
        if (trailing != null)
            ms.Write(trailing);
        return ms.ToArray();
    }

    private static byte[] ExrBox2i(int x0, int y0, int x1, int y1)
    {
        byte[] b = new byte[16];
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(b, x0);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(b.AsSpan(4), y0);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(b.AsSpan(8), x1);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(b.AsSpan(12), y1);
        return b;
    }

    private static byte[] ExrSingleHalfChannel() => ExrChannels(("Y", Exr.PixelType.Half));

    private static byte[] ExrChannels(params (string name, Exr.PixelType type)[] channels)
    {
        using MemoryStream ms = new();
        Span<byte> b = stackalloc byte[16];
        b.Clear();
        BinaryPrimitives.WriteInt32LittleEndian(b[8..], 1);
        BinaryPrimitives.WriteInt32LittleEndian(b[12..], 1);
        foreach (var (name, type) in channels)
        {
            ms.Write(System.Text.Encoding.UTF8.GetBytes(name));
            ms.WriteByte(0);
            BinaryPrimitives.WriteInt32LittleEndian(b, (int)type);
            ms.Write(b);
        }
        ms.WriteByte(0);
        return ms.ToArray();
    }

    private static Exr.File SingleExrBlock(int width, int height, byte[] channels, Exr.Compression compression,
                                            byte[] data)
    {
        byte[] window = ExrBox2i(0, 0, width - 1, height - 1);
        byte[] header = MakeRawExr(0, [
            ("channels", "chlist", channels),
            ("compression", "compression", [(byte)compression]),
            ("dataWindow", "box2i", window),
            ("displayWindow", "box2i", window)
        ]);
        byte[] chunk = new byte[16];
        BinaryPrimitives.WriteInt64LittleEndian(chunk, header.Length + 8);
        BinaryPrimitives.WriteInt32LittleEndian(chunk.AsSpan(12), data.Length);
        return Exr.Read([.. header, .. chunk, .. data]);
    }

    [Fact]
    public void ExrPxr24MixedChannels()
    {
        // Byte planes of four successive deltas, most significant first.
        // The predictor restarts on each row and on each channel.
        byte[] row = [
            0x3f, 0x80, 0x7f, 0, 0x80, 0, 0x80, 0xff, 0, 0, 0x80, 0x80,
            0x3c, 0x80, 0x80, 0xfb, 0, 0, 1, 0xff,
            1, 1, 0xfd, 1, 2, 2, 0xfb, 2, 3, 3, 0xf9, 3, 4, 4, 0xf8, 4
        ];
        byte[] channels = ExrChannels(("F", Exr.PixelType.Float), ("H", Exr.PixelType.Half), ("U", Exr.PixelType.UInt));
        Exr.File f = SingleExrBlock(4, 2, channels, Exr.Compression.PXR24, MakeZlib([.. row, .. row]));
        byte[] pixels = new byte[8 * 10];
        f.ReadPixels(pixels);
        float[] floats = [1, -1, .501953125f, 2];
        ushort[] halves = [0x3c00, 0xbc00, 0x3c01, 0x3800];
        uint[] integers = [0x01020304, 0x02040608, 0, 0x01020304];
        for (int i = 0; i < 8; ++i)
        {
            Span<byte> pixel = pixels.AsSpan(10 * i);
            Assert.Equal(floats[i % 4], BinaryPrimitives.ReadSingleLittleEndian(pixel));
            Assert.Equal(halves[i % 4], BinaryPrimitives.ReadUInt16LittleEndian(pixel[4..]));
            Assert.Equal(integers[i % 4], BinaryPrimitives.ReadUInt32LittleEndian(pixel[6..]));
        }
    }

    [Fact]
    public void ExrB44AClipsFlatBlocksToScanlines()
    {
        // Two flat blocks encode +1 and -1, both clipped at the bottom.
        Exr.File f = SingleExrBlock(5, 3, ExrSingleHalfChannel(), Exr.Compression.B44A,
                                    [0xbc, 0, 0xfc, 0x43, 0xff, 0xfc]);
        byte[] pixels = new byte[5 * 3 * 2];
        f.ReadPixels(pixels);
        for (int i = 0; i < 15; ++i)
            Assert.Equal(i % 5 < 4 ? 0x3c00 : 0xbc00, BinaryPrimitives.ReadUInt16LittleEndian(pixels.AsSpan(2 * i)));
    }

    [Fact]
    public void ExrHalfConversionRoundsTiesAndPreservesSignedZero()
    {
        // Halfway above 1 and above its successor, then the smallest
        // subnormal, the largest finite half and the overflow threshold.
        float[] values = [-0f, 1 + 1f / 2048, 1 + 3f / 2048, float.ScaleB(1, -24), 65504, 65520];
        ushort[] bits = new ushort[values.Length];
        Exr.ConvertFloatToHalf(values, bits);
        Assert.Equal<ushort>([0x8000, 0x3c00, 0x3c02, 1, 0x7bff, 0x7c00], bits);
        Exr.ConvertHalfToFloat(bits, values);
        Assert.True(float.IsNegative(values[0]));
        Assert.Equal<float>([-0f, 1, 1 + 2f / 1024, float.ScaleB(1, -24), 65504, float.PositiveInfinity], values);
    }

    [Fact]
    public void ExrCorruptHardeningThrowsExrException()
    {
        // 1. FindFloat / FindInt with invalid attribute sizes (!= 4) must throw ExrException, not ArgumentOutOfRangeException.
        foreach (int badSize in (int[])[0, 2, 3, 5, 8])
        {
            byte[] exr = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
                ("renderTimeSeconds", "float", new byte[badSize]),
                ("samplesPerPixel", "int", new byte[badSize]),
            ]);
            Exr.File f = Exr.Read(exr);
            Assert.Throws<Exr.ExrException>(() => f.FindFloat("renderTimeSeconds"));
            Assert.Throws<Exr.ExrException>(() => f.FindInt("samplesPerPixel"));

            string fn = ImageTests.InTestDir($"bad-attr-{badSize}-{Guid.NewGuid():N}.exr");
            File.WriteAllBytes(fn, exr);
            try
            {
                Assert.Throws<FatalErrorException>(() => Image.Read(fn));
            }
            finally
            {
                Assert.True(RemoveFile(fn));
            }
        }

        // 2. Attribute size int32 overflow in header (pos + size overflows signed int32).
        {
            using MemoryStream ms = new();
            Span<byte> w = stackalloc byte[4];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(w, 20000630);
            ms.Write(w);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(w, 2);
            ms.Write(w);
            ms.Write("foo\0string\0"u8);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(w, int.MaxValue);
            ms.Write(w);
            ms.WriteByte(0);
            Assert.Throws<Exr.ExrException>(() => Exr.Read(ms.ToArray()));
        }

        // 3. Chunk offset int64 overflow (offset + 8 overflows signed int64).
        foreach (long badOffset in (long[])[long.MaxValue, long.MaxValue - 3])
        {
            byte[] table = new byte[8];
            System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(table, badOffset);
            byte[] exr = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
            ], table);
            Exr.File f = Exr.Read(exr);
            Assert.Throws<Exr.ExrException>(() => f.ReadPixels(new byte[2]));
        }

        // 4. Scanline chunk size int32 overflow (pos + size overflows signed int32) and chunkY underflow.
        {
            byte[] headerOnly = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 10, 0, 10)),
                ("displayWindow", "box2i", ExrBox2i(0, 10, 0, 10)),
            ]);
            int chunkOffset = headerOnly.Length + 8;
            byte[] tail = new byte[16];
            System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(tail, chunkOffset);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(8), 10);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(12), int.MaxValue);
            Exr.File f1 = Exr.Read([.. headerOnly, .. tail]);
            Assert.Throws<Exr.ExrException>(() => f1.ReadPixels(new byte[2]));

            // chunkY = int.MinValue with pMin.y = 10 -> signed underflow if computed in int32.
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(8), int.MinValue);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(12), 2);
            Exr.File f2 = Exr.Read([.. headerOnly, .. tail]);
            Assert.Throws<Exr.ExrException>(() => f2.ReadPixels(new byte[2]));
        }

        // 5. Tiled EXR: ty >= ny and ty * blockH signed int32 overflow.
        foreach (int badTy in (int[])[1, 0x20000000])
        {
            byte[] tilesDesc = new byte[9];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tilesDesc, 4);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tilesDesc.AsSpan(4), 4);
            byte[] headerOnly = MakeRawExr(0x200, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 3, 3)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 3, 3)),
                ("tiles", "tiledesc", tilesDesc),
            ]);
            int chunkOffset = headerOnly.Length + 8;
            byte[] tail = new byte[8 + 20 + 32];
            System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(tail, chunkOffset);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(8), 0);       // tx
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(12), badTy);  // ty
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(16), 0);      // lx
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(20), 0);      // ly
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(24), 32);     // size
            Exr.File f = Exr.Read([.. headerOnly, .. tail]);
            Assert.Throws<Exr.ExrException>(() => f.ReadPixels(new byte[4 * 4 * 2]));
        }

        // 5b. Tiled EXR with huge tileXSize/tileYSize (w + blockW - 1 signed int32 overflow).
        {
            byte[] tilesDesc = new byte[9];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tilesDesc, int.MaxValue);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tilesDesc.AsSpan(4), int.MaxValue);
            byte[] headerOnly = MakeRawExr(0x200, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 1, 1)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 1, 1)),
                ("tiles", "tiledesc", tilesDesc),
            ]);
            // Valid 1-tile offset pointing to tx=0, ty=0, lx=0, ly=0, size=8, followed by 8 zero bytes.
            int chunkOffset = headerOnly.Length + 8;
            byte[] tail = new byte[8 + 20 + 8];
            System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(tail, chunkOffset);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(24), 8);
            Exr.File f = Exr.Read([.. headerOnly, .. tail]);
            byte[] dst = new byte[2 * 2 * 2];
            f.ReadPixels(dst);
            Assert.All(dst, b => Assert.Equal((byte)0, b));
        }

        // 6. DecodeStringVector int32 overflow (pos + n overflows signed int32).
        {
            byte[] sv = new byte[8];
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(sv, int.MaxValue);
            Assert.Throws<Exr.ExrException>(() => Exr.DecodeStringVector(sv));
        }

        // 7. UndoPiz hufbytes int32 overflow (nBytes + hufbytes overflows signed int32).
        // Use 4x4 (outSize=32 != chunk size 8) so Decompress does not treat the chunk as raw uncompressed.
        {
            byte[] headerOnly = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [(byte)Exr.Compression.PIZ]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 3, 3)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 3, 3)),
            ]);
            int chunkOffset = headerOnly.Length + 8;
            // Chunk: y(4), size(4), minNonZero=1(2), maxNonZero=0(2), hufbytes=int.MaxValue(4)
            byte[] tail = new byte[8 + 8 + 8];
            System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(tail, chunkOffset);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(8), 0);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(12), 8);
            System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(tail.AsSpan(16), 1);
            System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(tail.AsSpan(18), 0);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(20), int.MaxValue);
            Exr.File f = Exr.Read([.. headerOnly, .. tail]);
            Assert.Throws<Exr.ExrException>(() => f.ReadPixels(new byte[4 * 4 * 2]));
        }

        // 8. Huge dataWindow / box2i overflow must throw ExrException (and FatalErrorException via Image.Read).
        {
            byte[] exrOverflowBox = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, int.MaxValue, 0)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
            ]);
            Assert.Throws<Exr.ExrException>(() => Exr.Read(exrOverflowBox));

            byte[] exrHugeImage = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 65535, 32767)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 65535, 32767)),
            ]);
            string fn = ImageTests.InTestDir($"huge-{Guid.NewGuid():N}.exr");
            File.WriteAllBytes(fn, exrHugeImage);
            try
            {
                Assert.Throws<FatalErrorException>(() => Image.Read(fn));
            }
            finally
            {
                Assert.True(RemoveFile(fn));
            }
        }

        // 9. Inverted dataWindow, inverted/overflowing displayWindow, and invalid m44f/chromaticities sizes.
        {
            byte[] exrInvertedDw = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(10, 0, 5, 0)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
            ]);
            Assert.Throws<Exr.ExrException>(() => Exr.Read(exrInvertedDw));

            byte[] exrOverflowDisp = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
                ("displayWindow", "box2i", ExrBox2i(int.MinValue, 0, 0, 0)),
            ]);
            Assert.Throws<Exr.ExrException>(() => Exr.Read(exrOverflowDisp));

            byte[] exrBadM44 = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 0, 0)),
                ("worldToCamera", "m44f", new byte[68]),
                ("chromaticities", "chromaticities", new byte[28]),
            ]);
            Exr.File fBad = Exr.Read(exrBadM44);
            Assert.Throws<Exr.ExrException>(() => fBad.FindM44f("worldToCamera"));
            Assert.Throws<Exr.ExrException>(() => fBad.FindChromaticities());
        }

        // 10. Truncated EXR claiming huge valid dimensions (30000x30000 Half) must fail before allocating Image.
        {
            byte[] exrTruncatedHuge = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [0]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 29999, 29999)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 29999, 29999)),
            ]);
            string fn = ImageTests.InTestDir($"trunc-huge-{Guid.NewGuid():N}.exr");
            File.WriteAllBytes(fn, exrTruncatedHuge);
            try
            {
                long allocBefore = GC.GetAllocatedBytesForCurrentThread();
                Assert.Throws<FatalErrorException>(() => Image.Read(fn));
                long allocAfter = GC.GetAllocatedBytesForCurrentThread();
                Assert.True(allocAfter - allocBefore < 10_000_000,
                    $"Truncated huge EXR allocated {allocAfter - allocBefore} bytes before rejecting");
            }
            finally
            {
                Assert.True(RemoveFile(fn));
            }
        }

        // 11. UndoDwa buffer size overflow (packedAcBufferSize > Array.MaxLength) and inconsistent AC count.
        {
            byte[] dwaHdr = new byte[11 * 8];
            System.Buffers.Binary.BinaryPrimitives.WriteUInt64LittleEndian(dwaHdr, 1); // version = 1
            List<Exr.Channel> chans = [new Exr.Channel("R", Exr.PixelType.Half, false, 1, 1)];
            Assert.Throws<Exr.ExrException>(() => Exr.UndoDwa(dwaHdr, 16, chans, 280_000_000, 1));

            // acCompressedSize == 0 with nonzero totalAcUncompressedCount must fail as corrupt.
            System.Buffers.Binary.BinaryPrimitives.WriteUInt64LittleEndian(dwaHdr.AsSpan(8 * 8), 10);
            Assert.Throws<Exr.ExrException>(() => Exr.UndoDwa(dwaHdr, 16, chans, 4, 4));
        }

        // 12. ZIP chunk with FDICT zlib header (ZLibException) must throw ExrException, not raw ZLibException.
        {
            byte[] headerOnly = MakeRawExr(0, [
                ("channels", "chlist", ExrSingleHalfChannel()),
                ("compression", "compression", [(byte)Exr.Compression.ZIP]),
                ("dataWindow", "box2i", ExrBox2i(0, 0, 3, 3)),
                ("displayWindow", "box2i", ExrBox2i(0, 0, 3, 3)),
            ]);
            byte[] fdict = [0x78, 0x20, 0x00, 0x00, 0x00, 0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01];
            int chunkOffset = headerOnly.Length + 8;
            byte[] tail = new byte[8 + 8 + fdict.Length];
            System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(tail, chunkOffset);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(8), 0);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(tail.AsSpan(12), fdict.Length);
            fdict.CopyTo(tail, 16);
            Exr.File f = Exr.Read([.. headerOnly, .. tail]);
            Assert.Throws<Exr.ExrException>(() => f.ReadPixels(new byte[4 * 4 * 2]));
        }
    }

    [Fact]
    public void ExrWriterDeduplicatesRequiredAttributes()
    {
        Bounds2i win = new(new Point2i(0, 0), new Point2i(2, 2));
        Exr.Writer writer = new(win, win, Exr.PixelType.Float, ["R", "G", "B"]);
        // Insert colliding attributes for all 8 required OpenEXR header attributes plus a custom one.
        writer.InsertString("channels", "bogus");
        writer.InsertString("compression", "bogus");
        writer.InsertString("dataWindow", "bogus");
        writer.InsertString("displayWindow", "bogus");
        writer.InsertString("lineOrder", "bogus");
        writer.InsertFloat("pixelAspectRatio", 99f);
        writer.InsertString("screenWindowCenter", "bogus");
        writer.InsertFloat("screenWindowWidth", 99f);
        writer.InsertString("customAttr", "kept");

        float[] srcPixels = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
        byte[] bytes = writer.Write(System.Runtime.InteropServices.MemoryMarshal.AsBytes(srcPixels.AsSpan()));

        Exr.File file = Exr.Read(bytes);
        List<string> names = file.attributes.Select(a => a.name).ToList();
        Assert.Equal(names.Count, names.Distinct(StringComparer.Ordinal).Count());
        Assert.Equal(Exr.Compression.ZIP, file.compression);
        Assert.Equal(win, file.dataWindow);
        Assert.Equal(win, file.displayWindow);
        Assert.Equal(1f, file.FindFloat("pixelAspectRatio"));
        Assert.Equal(1f, file.FindFloat("screenWindowWidth"));
        Assert.Equal("kept", Exr.DecodeString(file.Find("customAttr", "string")!));

        // Verify pixels decode accurately (channels sorted B, G, R).
        float[] decoded = new float[srcPixels.Length];
        file.ReadPixels(System.Runtime.InteropServices.MemoryMarshal.AsBytes(decoded.AsSpan()));
        Assert.Equal(["B", "G", "R"], file.channels.Select(c => c.name).ToArray());
        for (int p = 0; p < 4; ++p)
        {
            Assert.Equal(srcPixels[3 * p + 2], decoded[3 * p + 0]);
            Assert.Equal(srcPixels[3 * p + 1], decoded[3 * p + 1]);
            Assert.Equal(srcPixels[3 * p + 0], decoded[3 * p + 2]);
        }
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [Fact]
    public void BilerpV4Order()
    {
        static float Bf(uint h) => BitConverter.UInt32BitsToSingle(h);
        static uint Fb(float f) => BitConverter.SingleToUInt32Bits(f);

        Point2f uv = new(Bf(0x3f1c84a8u), Bf(0x3ef70e00u));
        float[] px = [Bf(0x3f7b74c6u), Bf(0x3f7b74c6u), Bf(0x3f3ce7b5u), Bf(0x3f391a26u)];
        Image im = new(px, new Point2i(2, 2), ["Y"]);
        Assert.Equal(0x3f5d1686u, Fb(im.BilerpChannel(uv, 0, WrapMode.Clamp)));

        float[] px3 =
        [
            Bf(0x3f7b74c6u), Bf(0x3f3ce7b5u), Bf(0x3f391a26u),
            Bf(0x3f7b74c6u), Bf(0x3f391a26u), Bf(0x3f7b74c6u),
            Bf(0x3f3ce7b5u), Bf(0x3f7b74c6u), Bf(0x3f391a26u),
            Bf(0x3f391a26u), Bf(0x3f3ce7b5u), Bf(0x3f7b74c6u),
        ];
        Image im3 = new(px3, new Point2i(2, 2), ["R", "G", "B"]);
        RGB rgb = im3.BilerpRGB(uv, WrapMode.Clamp);
        Assert.Equal(0x3f5d1686u, Fb(rgb.r));
        Assert.Equal(0x3f437f98u, Fb(rgb.g));
        Assert.Equal(0x3f69100eu, Fb(rgb.b));
        for (int c = 0; c < 3; ++c)
            Assert.Equal(rgb[c], im3.BilerpChannel(uv, c, WrapMode.Clamp));
    }
#endif

    [Theory]
    [InlineData("exr")]
    [InlineData("pfm")]
    [InlineData("png")]
    [InlineData("qoi")]
    public void FailedWriteCanBeRetriedAtTheSamePath(string format)
    {
        string dir = Directory.CreateTempSubdirectory("pbrt-write-").FullName;
        string path = Path.Combine(dir, $"image.{format}");
        try
        {
            Image image = new(PixelFormat.Float, new Point2i(2, 1), ["R", "G", "B"]);
            image.SetChannels(new Point2i(0, 0), [1, 0, 0]);
            image.SetChannels(new Point2i(1, 0), [0, 1, 1]);

            // A path rejected by File.Create must follow the same error contract.
            string invalidPath = Path.Combine(dir, $"bad\0name.{format}");
            Assert.False(image.Write(invalidPath));
            var invalidName = Assert.Throws<FatalErrorException>(() => image.Write(invalidPath, new(), final: true));
            Assert.Contains($"bad\\0name.{format}", invalidName.Message);

            // Opening a directory as a file must fail even for privileged test runs.
            Directory.CreateDirectory(path);
            string marker = Path.Combine(path, "marker");
            File.WriteAllText(marker, "keep");
            Assert.False(image.Write(path));
            var error = Assert.Throws<FatalErrorException>(() => image.Write(path, new(), final: true));
            Assert.Contains(path, error.Message);
            Assert.Equal("keep", File.ReadAllText(marker));
            File.Delete(marker);
            Directory.Delete(path);

            // The tiny image fits in the stream buffer. The error may be delayed
            // until the stream is disposed, after the encoder returned successfully.
            if (OperatingSystem.IsLinux() && File.Exists("/dev/full"))
            {
                File.CreateSymbolicLink(path, "/dev/full");
                Assert.False(image.Write(path));
                var full = Assert.Throws<FatalErrorException>(() => image.Write(path, new(), final: true));
                Assert.Contains(path, full.Message);
                Assert.NotEqual(error.Message, full.Message);
                File.Delete(path);
            }

            Assert.True(image.Write(path));
            if (format == "qoi")
            {
                // An encoding failure must leave the completed image intact.
                Image empty = new(PixelFormat.Float, new Point2i(1, 0), ["R", "G", "B"]);
                Assert.False(empty.Write(path));
                var invalid = Assert.Throws<FatalErrorException>(() => empty.Write(path, new(), final: true));
                Assert.Contains(path, invalid.Message);
                Assert.Contains("QOI encoding failed", invalid.Message);
            }
            Image stored = Image.Read(path).image;
            Assert.Equal(image.Resolution(), stored.Resolution());
            ImageChannelDesc rgb = stored.GetChannelDesc(["R", "G", "B"]);
            for (int x = 0; x < 2; ++x)
            {
                Point2i p = new(x, 0);
                ImageChannelValues values = stored.GetChannels(p, rgb);
                for (int c = 0; c < 3; ++c)
                    Assert.Equal(image.GetChannel(p, c), values[c]);
            }
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void WritePFMNonRGBFailsCleanly()
    {
        foreach (string[] channels in new[] { new[] { "Y" }, new[] { "R", "G", "B", "A" } })
        {
            string path = ImageTests.InTestDir(channels.Length == 1 ? "nonrgb_1ch.pfm" : "nonrgb_4ch.pfm");
            if (File.Exists(path))
                File.Delete(path);
            Image img = new(PixelFormat.Float, new Point2i(2, 2), channels);
            Assert.False(img.Write(path));
            Assert.False(File.Exists(path));
        }
    }

    [Fact]
    public void JointBilateralFilterExact()
    {
        Image img = new(PixelFormat.Float, new Point2i(5, 1), ["Y", "G"]);
        Float[] gVals = [0, 0, 0, 10, 10];
        for (int x = 0; x < 5; ++x)
            img.SetChannels(new Point2i(x, 0), [x, gVals[x]]);
        ImageChannelDesc toFilter = img.GetChannelDesc(["Y"]);
        ImageChannelDesc joint = img.GetChannelDesc(["G"]);
        Float[] xySigma = [1f, 1f];
        ImageChannelValues jointSigma = new(1, 1f);
        Image filtered = img.JointBilateralFilter(toFilter, 2, xySigma, joint, jointSigma);
        Assert.Equal(new Point2i(5, 1), filtered.Resolution());
        Assert.Equal(1, filtered.NChannels());
        double wSum = 0, vSum = 0;
        for (int dx = -1; dx < 2; ++dx)
        {
            int xx = 2 + dx;
            double w = (double)Gaussian(Math.Abs(dx), 0, 1) * (double)Gaussian(0, 0, 1) *
                       (double)Gaussian(gVals[xx], 0, 1);
            wSum += w;
            vSum += w * xx;
        }
        Assert.InRange(filtered.GetChannel(new Point2i(2, 0), 0),
                       (Float)(vSum / wSum) - 1e-5f, (Float)(vSum / wSum) + 1e-5f);

        Image constImg = new(PixelFormat.Float, new Point2i(5, 3), ["Y", "G"]);
        for (int y = 0; y < 3; ++y)
            for (int x = 0; x < 5; ++x)
                constImg.SetChannels(new Point2i(x, y), [3.5f, x * 2 + y]);
        Image constFiltered = constImg.JointBilateralFilter(toFilter, 2, xySigma, joint, jointSigma);
        for (int y = 0; y < 3; ++y)
            for (int x = 0; x < 5; ++x)
                Assert.InRange(constFiltered.GetChannel(new Point2i(x, y), 0),
                               3.5f - 1e-5f, 3.5f + 1e-5f);
    }
}


