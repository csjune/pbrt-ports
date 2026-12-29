// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

using static Pbrt.Tests.ImageIOTests;

namespace Pbrt.Tests;

[Collection("Options")]
public class TextureParityTests
{
    [Fact]
    public void ScalarChannelsAcrossFilters()
    {
        // Compare the selected channel to an independent single-channel image
        // at the base level, between levels, in an ellipse and past the top.
        string[][] layouts = [["Y"], ["Y", "A"], ["R", "G", "B"], ["R", "G", "B", "A"]];
        foreach (string[] names in layouts)
        {
            bool rgb = names.Length >= 3, alpha = names[^1] == "A";
            Image image = new(PixelFormat.Float, new Point2i(8, 8), names);
            Image scalar = new(PixelFormat.Float, new Point2i(8, 8), ["Y"]);
            for (int y = 0; y < 8; ++y)
                for (int x = 0; x < 8; ++x)
                {
                    Point2i p = new(x, y);
                    Float a = (x + 2 * y) % 3 == 0 ? 1 : .75f;
                    Float r = (x + 3 * y) % 5 * .0625f;
                    image.SetChannel(p, 0, r);
                    if (rgb)
                    {
                        image.SetChannel(p, 1, r + .25f);
                        image.SetChannel(p, 2, r + .5f);
                    }
                    if (alpha)
                        image.SetChannel(p, names.Length - 1, a);
                    scalar.SetChannel(p, 0, alpha ? a : rgb ? r + .25f : r);
                }

            foreach (FilterFunction filter in Enum.GetValues<FilterFunction>())
            {
                MIPMapFilterOptions options = new() { filter = filter };
                MIPMap mip = new(image, RGBColorSpace.sRGB, WrapMode.Repeat, options);
                MIPMap mono = new(scalar, RGBColorSpace.sRGB, WrapMode.Repeat, options);
                foreach (Float d in new Float[] { 0, .0625f, .1875f, .75f, 2 })
                {
                    Vector2f dx = new(d, 0), dy = new(0, d * .5f);
                    Point2f st = new(.3125f, .6875f);
                    Assert.Equal(mono.Filter<Float>(st, dx, dy), mip.Filter<Float>(st, dx, dy), 2e-6f);
                    RGB c = mip.Filter<RGB>(st, dx, dy);
                    Assert.Equal(rgb ? .25f : 0, c.g - c.r, 2e-6f);
                    Assert.Equal(rgb ? .5f : 0, c.b - c.r, 2e-6f);
                }
            }
        }
    }

    [Fact]
    public void EwaLookupPrecision()
    {
        Image image = new(new byte[] { 0, 255, 0, 0 }, new Point2i(2, 2), ["Y"], ColorEncoding.Linear);
        MIPMap mip = new(image, RGBColorSpace.sRGB, WrapMode.Repeat, new MIPMapFilterOptions());
        Float Sample(Float s) => mip.Filter<Float>(new Point2f(s, .25f), new Vector2f(1f / 128, 0),
                                                   new Vector2f(0, 1f / 256));

        // Two taps with indices (0, 124) and (21, 43). MPFR rounded each step
        // of w[i] = exp(-2 * (i / 127)) - exp(-2) and w[b] / (w[a] + w[b]).
#if PBRT_FLOAT_AS_DOUBLE
        Assert.Equal(0.0075150877293976076, Sample(33f / 128));
        Assert.Equal(0.38995629063229104, Sample(117f / 256));
#else
        Assert.Equal(0.00751507981f, Sample(33f / 128));
        Assert.Equal(0.389956325f, Sample(117f / 256));
#endif
    }

    [Fact]
    public void SamplingDistributionUsesV4PixelCenters()
    {
        // A reciprocal multiply rounds the last coordinate of each row up.
        Image image = new(PixelFormat.Float, new Point2i(5, 3), ["Y"]);
        image.RawFloat().Fill(1);
        Array2D<Float> dx = image.GetSamplingDistribution(p => p.x);
        Array2D<Float> dy = image.GetSamplingDistribution(p => p.y);
        Assert.Equal(.9f, dx[4, 0]);
        Assert.Equal(1f / 6, dy[0, 0]);
        Assert.Equal(5f / 6, dy[0, 2]);
    }

    [Fact]
    public void NormalMapUsesUncontractedLinearByteSamples()
    {
        byte[] pixels = [21, 96, 208, 141, 51, 215, 202, 112, 186, 106, 163, 234];
        Image image = new(pixels, new Point2i(2, 2), ["R", "G", "B"], ColorEncoding.Linear);
        NormalBumpEvalContext ctx = new() { uv = new Point2f(1.5f, .546875f) };
        ctx.shading.n = new Normal3f(0, 0, 1);
        ctx.shading.dpdu = new Vector3f(1, 0, 0);
        ctx.shading.dpdv = new Vector3f(0, 1, 0);
        NormalMap(image, ctx, out Vector3f u, out Vector3f v);

        // Repeating s and reversing t gives offsets (.5, .40625).
        Float Channel(int c) => .296875f * (pixels[c] / (Float)255) +
                                .296875f * (pixels[c + 3] / (Float)255) +
                                .203125f * (pixels[c + 6] / (Float)255) +
                                .203125f * (pixels[c + 9] / (Float)255);
        Vector3f n = Normalize(new Vector3f(2 * Channel(0) - 1, 2 * Channel(1) - 1, 2 * Channel(2) - 1));
        Vector3f expected = Normalize(GramSchmidt(ctx.shading.dpdu, n));
        Assert.Equal(expected, u);
        Assert.Equal(Normalize(Cross(n, expected)), v);
    }

    [Fact]
    public void BlackBordersAndNonPowerOfTwoPyramid()
    {
        Point2i res = new(3, 2);
        Bounds2i extent = new(new Point2i(-2, -1), new Point2i(5, 4));
        WrapMode2D[] wraps = [WrapMode.Black, new(WrapMode.Black, WrapMode.Repeat),
                              new(WrapMode.Clamp, WrapMode.Black)];
        foreach (PixelFormat format in Enum.GetValues<PixelFormat>())
        {
            Image image = new(format, res, ["R", "G", "B", "A"], ColorEncoding.sRGB);
            for (int y = 0; y < res.y; ++y)
                for (int x = 0; x < res.x; ++x)
                    for (int c = 0; c < 4; ++c)
                        image.SetChannel(new Point2i(x, y), c, (Float)(1 + 12 * y + 4 * x + c) / 32);

            foreach (WrapMode2D wrap in wraps)
            {
                // Pooled storage can contain arbitrary values at the black pixels.
                float[] buf = new float[extent.Area() * 4 + 1];
                Array.Fill(buf, -1);
                image.CopyRectOut(extent, buf, wrap);
                int i = 0;
                foreach (Point2i p in extent)
                    for (int c = 0; c < 4; ++c)
                        Assert.Equal((float)image.GetChannel(p, c, wrap), buf[i++]);
                Assert.Equal(-1, buf[i]);
            }
            List<Image> black = Image.GeneratePyramid(image, WrapMode.Black);
            Assert.Equal(new Point2i(4, 2), black[0].Resolution());
            Assert.Equal(new Point2i(1, 1), black[^1].Resolution());
            List<Image> clamp = Image.GeneratePyramid(image, WrapMode.Clamp);
            Point2i edge = new(3, 1);
            Assert.True(black[0].GetChannel(edge, 3) < clamp[0].GetChannel(edge, 3));
        }
    }

    [Fact]
    public void GammaCacheAndLinearBytePrecision()
    {
        static ColorEncoding Check(string name, Float gamma)
        {
            ColorEncoding cached = ColorEncoding.Get(name);
            GammaColorEncoding direct = new(gamma);
            Assert.Equal(direct.ToFloatLinear(.5f), cached.ToFloatLinear(.5f));
            Assert.Equal(direct.ToLinear(128), cached.ToLinear(128));
            return cached;
        }
        ColorEncoding a = Check("gamma 2", 2);
        ColorEncoding b = Check("gamma 2.0000001", (Float)2.0000001);
        Assert.Equal(sizeof(Float) == sizeof(float), a == b);
        Assert.Same(a, ColorEncoding.Get("gamma 2.0"));
        Check("gamma 3.0000001", (Float)3.0000001);
        Check("gamma 3", 3);

        byte[] codes = new byte[256];
        for (int i = 0; i < 256; ++i)
            codes[i] = (byte)i;
        foreach (ColorEncoding encoding in new[] { ColorEncoding.Linear, ColorEncoding.sRGB, a, b })
        {
            Image source = new(codes, new Point2i(1, 256), ["Y"], encoding);
            Image level = Image.GeneratePyramid(source, WrapMode.Repeat)[0];
            Assert.True(level.RawU256().SequenceEqual(codes));
            for (int i = 0; i < 256; ++i)
            {
                Float expected = encoding == ColorEncoding.Linear ? (Float)i / 255 : encoding.ToLinear((byte)i);
                Assert.Equal(expected, level.GetChannel(new Point2i(0, i), 0));
            }
        }
    }

    [Fact]
    public void MipRoundingOrder()
    {
        // Normalizing the sum of four alpha bytes instead of each byte
        // separately produces 122 two levels later.
        byte[] alpha = [115, 232, 120, 37, 126, 178, 49, 133, 57, 115, 7, 201, 91, 236, 175, 72];
        foreach (string[] names in new string[][] { ["Y", "A"], ["R", "G", "B", "A"] })
        {
            byte[] pixels = new byte[16 * names.Length];
            for (int i = 0; i < 16; ++i)
                pixels[(i + 1) * names.Length - 1] = alpha[i];
            Image image = new(pixels, new Point2i(4, 4), names, ColorEncoding.sRGB);
            Image top = Image.GeneratePyramid(image, WrapMode.Repeat)[^1];
            Assert.Equal((Float)121 / 255, top.GetChannel(default, names.Length - 1));
        }

        // Two intermediate binary32 ties should round down before quantization.
        Half[] values = [(Half)1, (Half)(1f / 2048), (Half)(1f / 16777216), (Half)(1f / 16777216)];
        Image half = new(values, new Point2i(2, 2), ["Y"]);
        Assert.Equal(.25f, Image.GeneratePyramid(half, WrapMode.Repeat)[1].GetChannel(default, 0));
    }

    [Theory]
    [InlineData("png")]
    [InlineData("qoi")]
    public void QuantizedAlphaRoundsTiesAwayFromZero(string extension)
    {
        Image image = new(PixelFormat.Float, new Point2i(1, 2), ["R", "G", "B", "A"]);
        Point2i p = new(0, 1);
        image.SetChannel(default, 3, 1);
        image.SetChannel(p, 3, .22805553674697876f);
        // The blue-noise code 55432 gives an exact tie in both precisions.
        Float dither = -.5f + BlueNoise(3, p);
        Assert.Equal(58.5f, 255 * image.GetChannel(p, 3) + dither);
        string file = ImageTests.InTestDir($"quantized-alpha.{extension}");
        try
        {
            Assert.True(image.Write(file));
            Image decoded = MIPMap.CreateFromFile(file, new MIPMapFilterOptions(), WrapMode.Clamp, null).GetLevel(0);
            ImageChannelDesc alpha = decoded.GetChannelDesc(["A"]);
            Assert.True((bool)alpha);
            Assert.Equal((Float)59 / 255, decoded.GetChannels(p, alpha)[0]);
        }
        finally
        {
            File.Delete(file);
        }
    }

    [Fact]
    public void ExplicitExrChannelsAndScalarAlpha()
    {
        foreach (bool rgb in new[] { false, true })
            foreach (bool opaque in new[] { false, true })
            {
                string file = ImageTests.InTestDir($"texture-{rgb}-{opaque}.exr");
                Image source = new(PixelFormat.Half, new Point2i(2, 1),
                                   rgb ? ["A", "B", "G", "R"] : ["A", "Y"]);
                for (int x = 0; x < 2; ++x)
                {
                    Point2i p = new(x, 0);
                    source.SetChannel(p, 0, opaque || x == 0 ? 1 : .75f);
                    source.SetChannel(p, 1, rgb ? .625f : .125f);
                    if (rgb)
                    {
                        source.SetChannel(p, 2, .375f);
                        source.SetChannel(p, 3, .125f);
                    }
                }

                try
                {
                    Assert.True(source.Write(file));
                    Image original = Image.Read(file).image;
                    Assert.Equal(source.NChannels(), original.NChannels());
                    Assert.Equal(opaque ? 1 : .75f, original.GetChannels(new Point2i(1, 0),
                                 original.GetChannelDesc(["A"]))[0]);
                    MIPMap mip = MIPMap.CreateFromFile(file, new MIPMapFilterOptions { filter = FilterFunction.Point },
                                                       WrapMode.Clamp, null);
                    Assert.Equal(source.NChannels() - (opaque ? 1 : 0), mip.GetLevel(0).NChannels());
                    Assert.Equal(.125f, mip.GetLevel(0).GetChannel(default, 0));
                    Float mean = rgb ? .375f : .125f;
                    Assert.Equal(opaque ? mean : 1, mip.Filter<Float>(new Point2f(.25f, .5f), default, default));
                    Assert.Equal(opaque ? mean : .75f, mip.Filter<Float>(new Point2f(.75f, .5f), default, default));
                    Assert.Equal(opaque ? mean : .875f, mip.Filter<Float>(default, new Vector2f(2, 0), default));
                }
                finally
                {
                    File.Delete(file);
                }
            }
    }

    // Two pixels in a single scanline. Keep the original sample depth and
    // transparency chunk, which an automatic PNG encoder could change.
    private static byte[] PngRow(PngColorType type, byte depth, byte[] row, byte[]? key = null)
    {
        byte[] header = [0, 0, 0, 2, 0, 0, 0, 1, depth, (byte)type, 0, 0, 0];
        return [137, 80, 78, 71, 13, 10, 26, 10, .. MakePngChunk("IHDR", header),
                .. type == PngColorType.Palette ? MakePngChunk("PLTE", [17, 23, 37, 89, 97, 101]) : [],
                .. key == null ? [] : MakePngChunk("tRNS", key),
                .. MakePngChunk("IDAT", MakeZlib([0, .. row])), .. MakePngChunk("IEND", [])];
    }

    [Fact]
    public void PngSourceAlphaAndTransparencyKeys()
    {
        static void Check(PngColorType type, byte depth, byte[] row, byte[]? key,
                          int firstColor, int firstAlpha, int secondAlpha)
        {
            string file = ImageTests.InTestDir($"texture-{type}-{depth}.png");
            try
            {
                File.WriteAllBytes(file, PngRow(type, depth, row, key));
                int colors = type is PngColorType.Grey or PngColorType.GreyAlpha ? 1 : 3;
                // Ordinary reads keep explicit RGBA but drop grey alpha and color keys.
                Assert.Equal(type == PngColorType.RGBA ? 4 : colors, Image.Read(file).image.NChannels());
                MIPMap mip = MIPMap.CreateFromFile(file, new MIPMapFilterOptions { filter = FilterFunction.Point },
                                                   WrapMode.Clamp, ColorEncoding.sRGB);
                Image level = mip.GetLevel(0);
                int max = depth == 16 ? 65535 : 255;
                bool alpha = firstAlpha != max || secondAlpha != max;
                Assert.Equal(colors + (alpha ? 1 : 0), level.NChannels());
                Float expected = depth == 16
                    ? (Float)(Half)(float)ColorEncoding.sRGB.ToFloatLinear(firstColor / (Float)65535)
                    : SRGB8ToLinear((byte)firstColor);
                Point2f left = new(.25f, .5f), right = new(.75f, .5f);
                RGB rgb = mip.Filter<RGB>(left, default, default);
                Assert.Equal(expected, rgb.r);
                if (colors == 1)
                    Assert.Equal(new RGB(expected, expected, expected), rgb);
                if (alpha)
                {
                    Float Linear(int v) => depth == 16 ? (Float)(Half)(v / 65535f) : v / (Float)255;
                    Assert.Equal(Linear(firstAlpha), mip.Filter<Float>(left, default, default));
                    Assert.Equal(Linear(secondAlpha), mip.Filter<Float>(right, default, default));
                }
                else
                    Assert.Equal(rgb.Average(), mip.Filter<Float>(left, default, default));
            }
            finally
            {
                File.Delete(file);
            }
        }

        Check(PngColorType.Grey, 1, [0x40], [0, 1], 0, 255, 0);
        Check(PngColorType.Grey, 8, [17, 89], [0, 17], 17, 0, 255);
        Check(PngColorType.Grey, 16, [1, 0, 1, 1], [1, 1], 256, 65535, 0);
        Check(PngColorType.GreyAlpha, 8, [17, 255, 89, 128], null, 17, 255, 128);
        Check(PngColorType.GreyAlpha, 8, [17, 255, 89, 255], null, 17, 255, 255);
        Check(PngColorType.Palette, 1, [0x40], [77], 17, 77, 255);
        Check(PngColorType.RGB, 8, [17, 23, 37, 17, 23, 38], [0, 17, 0, 23, 0, 37], 17, 0, 255);
        Check(PngColorType.RGB, 16, [1, 0, 2, 0, 3, 0, 1, 0, 2, 0, 3, 1],
              [1, 0, 2, 0, 3, 1], 256, 65535, 0);
        // 65534 rounds to 1 in half storage, but it still selects the alpha channel.
        Check(PngColorType.GreyAlpha, 16, [1, 0, 255, 255, 1, 1, 255, 254], null, 256, 65535, 65534);
        Check(PngColorType.RGBA, 16, [1, 0, 2, 0, 3, 0, 255, 254, 1, 0, 2, 0, 3, 1, 255, 255],
              null, 256, 65534, 65535);
    }

    private sealed class ConcurrentEncoding(Barrier readers) : ColorEncoding
    {
        public override Float ToFloatLinear(Float v)
        {
            if (!readers.SignalAndWait(TimeSpan.FromSeconds(10)))
                throw new TimeoutException("Two texture reads did not overlap");
            return v;
        }

        public override Float ToLinear(byte v) => Linear.ToLinear(v);
        public override void ToLinear(ReadOnlySpan<byte> vin, Span<Float> vout) => Linear.ToLinear(vin, vout);
        public override void FromLinear(ReadOnlySpan<Float> vin, Span<byte> vout) => Linear.FromLinear(vin, vout);
    }

    [Fact]
    public async Task ConcurrentLoadsShareTheFirstPyramid()
    {
        string file = ImageTests.InTestDir("texture-concurrent.png");
        using Barrier readers = new(2);
        ConcurrentEncoding encoding = new(readers);
        try
        {
            File.WriteAllBytes(file, PngRow(PngColorType.Grey, 16, [1, 0, 1, 1]));
            // Both workers reach decoding before either can insert into the cache.
            MIPMap Load() => ImageTextureBase.GetMIPMap(file, new MIPMapFilterOptions(),
                                                       WrapMode.Clamp, encoding);
            Task<MIPMap> Start() => Task.Factory.StartNew(Load, CancellationToken.None,
                                                         TaskCreationOptions.LongRunning, TaskScheduler.Default);
            MIPMap[] images = await Task.WhenAll(Start(), Start());
            Assert.Same(images[0], images[1]);
            Assert.Same(images[0], Load());
        }
        finally
        {
            File.Delete(file);
        }
    }
}
