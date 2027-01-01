// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt.Tests;

[Collection("Options")]
public class SamplerParityTests
{
    [Fact]
    public void ZSobolReportsAndUsesCompleteSampleBlocks()
    {
        Point2i resolution = new(8, 8), pixel = new(1, 0);
        TextWriter previous = Console.Error;
        using StringWriter output = new();
        try
        {
            Console.SetError(output);
            foreach ((int requested, int count) in new[] { (16, 16), (31, 16), (17, 16), (32, 32), (33, 32) })
            {
                output.GetStringBuilder().Clear();
                ZSobolSampler sampler = new(requested, resolution, RandomizeStrategy.FastOwen, 7);
                Assert.Equal(count, sampler.SamplesPerPixel());
                if (requested == count)
                    Assert.Empty(output.ToString());
                else
                {
                    Assert.Contains(requested.ToString(), output.ToString());
                    Assert.Contains(count.ToString(), output.ToString());
                }
                HashSet<Point2f> samples = [];
                ZSobolSampler reference = new(count, resolution, RandomizeStrategy.FastOwen, 7);
                for (int i = 0; i < count; ++i)
                {
                    sampler.StartPixelSample(pixel, i);
                    reference.StartPixelSample(pixel, i);
                    Point2f point = sampler.GetPixel2D();
                    Assert.Equal(reference.GetPixel2D(), point);
                    Assert.True(samples.Add(point));
                }
            }
        }
        finally
        {
            Console.SetError(previous);
        }
    }

    [Fact]
    public void SampleCountOverridesFollowTheSampler()
    {
        var saved = (Options.pixelSamples, Options.quickRender);
        try
        {
            int Count(string sampler)
            {
                string parameter = sampler == "stratified" ? "xsamples" : "pixelsamples";
                ParsedParameter samples = new(new()) { type = "integer", name = parameter, ints = [17] };
                return Sampler.Create(sampler, new([samples], RGBColorSpace.sRGB), new(8, 8), null)
                    .SamplesPerPixel();
            }

            Options.quickRender = false;
            Options.pixelSamples = null;
            Assert.Equal(16, Count("zsobol"));
            Assert.Equal(17, Count("independent"));
            Assert.Equal(17, Count("sobol"));
            Assert.Equal(17, Count("paddedsobol"));
            Options.pixelSamples = 33;
            Assert.Equal(32, Count("zsobol"));
            Assert.Equal(33, Count("independent"));
            Assert.Equal(33, Count("halton"));
            Options.quickRender = true;
            Assert.Equal(33, Count("independent"));
            foreach (string name in new[] { "zsobol", "sobol", "paddedsobol", "halton", "pmj02bn", "stratified" })
                Assert.Equal(1, Count(name));
            Options.pixelSamples = null;
            Assert.Equal(17, Count("independent"));
            Assert.Equal(1, Count("zsobol"));
        }
        finally
        {
            (Options.pixelSamples, Options.quickRender) = saved;
        }
    }

    [Fact]
    public void OneMinusEpsilonBounds()
    {
        // The first stream starts with 0xffffffff1b406a50. It rounds to one
        // in single precision but still has representable double tail bits.
        RNG single = new(0, 0x2b16c678cd61d75aUL), tail = single;
        Assert.Equal(FloatOneMinusEpsilon, single.Uniform<float>());
        double d = tail.Uniform<double>();
        Assert.True(d > FloatOneMinusEpsilon && d < 1);

        // 0xfffffffffffffec1 rounds to one even in double precision.
        RNG maximum = new(0, 0xadf2bdec1e6a2b31UL);
        Assert.Equal(DoubleOneMinusEpsilon, maximum.Uniform<double>());
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void FixedRaySamples(bool shadow)
    {
        Ray ray = shadow ? new(new Point3f(0, 0, 4), new Vector3f(3, 0, -4)) : new(default, new Vector3f(0, 0, 1));
        Point2i pixel = shadow ? new(-17, 9) : default;
        int index = shadow ? 117 : 0, depth = shadow ? 3 : 0;
        Float Draw(Point2i p, int i, int bounce)
        {
            RNG rng = shadow
                ? WavefrontPathIntegrator.ShadowRng(new ShadowRayWorkItem { ray = ray, depth = bounce }, p, i)
                : WavefrontPathIntegrator.MediumRng(ray, 4, p, i, bounce);
            return rng.Uniform<Float>();
        }

        int oldSeed = Options.seed;
        try
        {
            Options.seed = shadow ? -7 : 11;
            Float first = Draw(pixel, index, depth);
            Assert.Equal(first, Draw(pixel, index, depth));
            Assert.NotEqual(first, Draw(shadow ? new(17, 9) : new(1, 0), index, depth));
            Assert.NotEqual(first, Draw(pixel, index + 1, depth));
            Assert.NotEqual(first, Draw(pixel, index, depth + 1));
            if (shadow)
                Assert.NotEqual(first, WavefrontPathIntegrator.MediumRng(ray, 1, pixel, index, depth).Uniform<Float>());

            // Even without pixel jitter, independent free-flight draws must
            // recover Beer transmittance at unit optical depth.
            const int count = 16384;
            double expected = Math.Exp(-1);
            int transmitted = 0;
            for (int i = 0; i < count; ++i)
                if (Draw(pixel, i, depth) >= 1 - expected)
                    ++transmitted;
            Assert.InRange(Math.Abs((double)transmitted / count - expected), 0, .02);

            Options.seed = shadow ? 7 : 12;
            Assert.NotEqual(first, Draw(pixel, index, depth));
        }
        finally
        {
            Options.seed = oldSeed;
        }
    }

    [Fact]
    public void SobolMixedDimensionsMatchScalar()
    {
        Point2i pixel = new(40, 35);
        foreach (int seed in new[] { 0, -88 })
        {
            SobolSampler sampler = new(64, new Point2i(128, 128), RandomizeStrategy.FastOwen, seed);
            for (int sample = 0; sample < 64; ++sample)
            {
                int dim = 2 + sample % 8;
                sampler.StartPixelSample(pixel, sample, dim);
                long index = (long)SobolIntervalToIndex(7, (ulong)sample, pixel);
                Float Scalar(int d) => SobolSample(index, d, new FastOwenScrambler((uint)Hash(d, seed)));
                for (int i = 0; i < 710; ++i)
                {
                    // Mix 1D and 2D requests across SIMD blocks and dimension wraparound.
                    bool one = i % 3 == 0;
                    if (dim + (one ? 1 : 2) > NSobolDimensions)
                        dim = 2;
                    if (one)
                        Assert.Equal(Scalar(dim++), sampler.Get1D());
                    else
                        Assert.Equal(new Point2f(Scalar(dim++), Scalar(dim++)), sampler.Get2D());
                }
            }
        }
    }

    [Fact]
    public void FastOwenDirectionColumns()
    {
        Span<uint> keys = stackalloc uint[8];
        foreach (int seed in new[] { 0, 12345, -17 })
        for (int d = 0; d < NSobolDimensions; d += 8)
        {
            for (int i = 0; i < 8; ++i)
                keys[i] = (uint)Hash(d + i, seed);
            for (int k = 0; k < SobolMatrixSize; ++k)
            {
                // A one-bit index isolates a column of the transposed SIMD table.
                ulong index = 1UL << k;
                var block = Avx2.IsSupported ? SobolFastOwen8(index, d / 8, Vector256.Create<uint>(keys)) : default;
                for (int i = 0; i < 8; ++i)
                {
                    FastOwenScrambler scrambler = new(keys[i]);
                    uint expected = scrambler.Randomize(SobolMatrices32[(d + i) * SobolMatrixSize + k]);
                    if (Avx2.IsSupported)
                        Assert.Equal(expected, block.GetElement(i));
                    Assert.Equal(Min(expected * OneOver2Pow32Float, OneMinusEpsilon),
                                 SobolSample((long)index, d + i, scrambler));
                }
            }
        }
    }

    [Fact]
    public void SobolIntervalRawPixelBits()
    {
        // Check the upper rows of the interval matrices before rounding the
        // sample to Float would hide errors in the low pixel bits.
        for (int m = 16; m <= NVdCSobolMatrices; ++m)
        {
            int mask = (1 << m) - 1;
            Point2i pixel = new(mask ^ 0x5555, mask ^ 0xaaaa);
            ulong last = (1UL << (SobolMatrixSize - 2 * m)) - 1;
            foreach (ulong frame in new ulong[] { 0, 1, last })
            {
                ulong index = SobolIntervalToIndex((uint)m, frame, pixel);
                Assert.Equal(frame, index >> (2 * m));
                for (int d = 0; d < 2; ++d)
                {
                    uint raw = 0;
                    for (int k = 0; k < SobolMatrixSize; ++k)
                        if ((index & (1UL << k)) != 0)
                            raw ^= SobolMatrices32[d * SobolMatrixSize + k];
                    Assert.Equal((uint)pixel[d], raw >> (32 - m));
                }
            }
        }
    }

    [Fact]
    public void ZSobolPrefixCacheMatchesUncachedDigits()
    {
        foreach (int res in new[] { 1, 10, 64, 1024 })
        foreach (int spp in new[] { 1, 2, 3, 4, 8, 12, 16, 32, 64 })
        {
            ZSobolSampler sampler = new(spp, new Point2i(res, res), RandomizeStrategy.FastOwen);
            int shift = Log2Int(spp), bits = 2 * Log2Int(RoundUpPow2(res)) + shift;
            foreach (Point2i p in new Point2i[] { default, new(0, 1), new(res - 1, res - 1) })
            for (int sample = 0; sample < spp; ++sample)
            {
                ulong morton = (EncodeMorton2((uint)p.x, (uint)p.y) << shift) | (uint)sample;
                for (int dim = 0; dim <= 100; ++dim)
                {
                    sampler.StartPixelSample(p, sample, dim);
                    Assert.Equal(Permute(morton, bits, dim), sampler.GetSampleIndex());
                }
            }
        }

        // v4 permutes all base-four digits together. No packed table or
        // cached prefix, including when a sample bit spills into the pixel.
        static ulong Permute(ulong morton, int bits, int dim)
        {
            ReadOnlySpan<byte> permutations =
            [
                0,1,2,3, 0,1,3,2, 0,2,1,3, 0,2,3,1, 0,3,2,1, 0,3,1,2,
                1,0,2,3, 1,0,3,2, 1,2,0,3, 1,2,3,0, 1,3,2,0, 1,3,0,2,
                2,1,0,3, 2,1,3,0, 2,0,1,3, 2,0,3,1, 2,3,0,1, 2,3,1,0,
                3,1,2,0, 3,1,0,2, 3,2,1,0, 3,2,0,1, 3,0,2,1, 3,0,1,2
            ];
            ulong salt = unchecked(0x55555555u * (uint)dim), index = 0;
            for (int shift = bits - 2; shift >= 0; shift -= 2)
            {
                int digit = (int)((morton >> shift) & 3);
                int row = (int)((MixBits((morton >> (shift + 2)) ^ salt) >> 24) % 24);
                index |= (ulong)permutations[4 * row + digit] << shift;
            }
            if ((bits & 1) != 0)
                index |= (morton ^ MixBits((morton >> 1) ^ salt)) & 1;
            return index;
        }
    }
}
