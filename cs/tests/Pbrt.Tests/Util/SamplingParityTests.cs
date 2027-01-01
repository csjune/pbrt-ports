// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

public class SamplingParityTests
{
    private static readonly double Tolerance = sizeof(Float) == 4 ? 3e-6 : 4e-14;
    private static void Near(double expected, Float actual) =>
        Assert.InRange(Math.Abs(expected - actual), 0, Tolerance);

    [Fact]
    public void MultipleImportanceWeightsAccountForSampleCounts()
    {
        // Weighted densities of 1 and 3.
        Assert.Equal((Float)0.25, BalanceHeuristic(4, 0.25f, 2, 1.5f));
        Near(0.1, PowerHeuristic(4, 0.25f, 2, 1.5f));
        Assert.Equal(0, BalanceHeuristic(0, 1, 1, 2));
        Assert.Equal(1, PowerHeuristic(1, Float.MaxValue, 1, 1));
    }

    [Fact]
    public void ExponentialKeepsTheTailsOfTheCdf()
    {
        foreach (Float u in new Float[] { 0, (Float)1e-12, 0.125f, 0.5f, 0.9375f, Float.BitDecrement(1) })
        {
            Float x = SampleExponential(u, 2);
            Assert.True(x >= 0 && Float.IsFinite(x));
            Near(2 * (1 - (double)u), ExponentialPDF(x, 2));
            if (u == 0)
                Assert.Equal(0, InvertExponentialSample(x, 2));
            else
                Near(1, InvertExponentialSample(x, 2) / u);
        }
    }

    [Fact]
    public void BoxMullerRadiusAngleAndLocation()
    {
        Assert.Equal(new Point2f(3, 3), SampleTwoNormal(new Point2f(0, 0.375f), 3, 2));
        double r = 2 * Math.Sqrt(2 * Math.Log(4));
        foreach ((Float angle, int x, int y) in new (Float, int, int)[]
                 { (0, 1, 0), (0.25f, 0, 1), (0.5f, -1, 0), (0.75f, 0, -1) })
        {
            Point2f p = SampleTwoNormal(new Point2f(0.75f, angle), 3, 2);
            Near(3 + r * x, p.x);
            Near(3 + r * y, p.y);
        }
    }

    [Fact]
    public void LogisticDensityAndConditionalTail()
    {
        const Float s = 2;
        foreach (Float u in new Float[] { 0.03125f, 0.25f, 0.5f, 0.875f, 0.96875f })
        {
            Float x = SampleLogistic(u, s);
            Near(u, InvertLogisticSample(x, s));
            Near(u * (1 - u) / s, LogisticPDF(x, s));
            Assert.Equal(LogisticPDF(x, s), LogisticPDF(-x, s));

            // The probability in [0, 2 log(3)] is 1/4.
            Float end = (Float)(2 * Math.Log(3));
            Float t = SampleTrimmedLogistic(u, s, 0, end);
            Assert.InRange(t, 0, end);
            Near(u, InvertTrimmedLogisticSample(t, s, 0, end));
            Near(4 * LogisticPDF(t, s), TrimmedLogisticPDF(t, s, 0, end));
            Assert.Equal(0, TrimmedLogisticPDF(-1, s, 0, end));
        }
    }

    [Fact]
    public void HemisphereConcentricMapsSquareRingsToLatitudes()
    {
        foreach (Float u in new Float[] { 0, 0.25f, 0.5f, 0.75f, 1 })
            foreach (Float v in new Float[] { 0, 0.375f, 0.5f, 0.625f, 1 })
            {
                Vector3f w = SampleUniformHemisphereConcentric(new Point2f(u, v));
                double radius = Math.Max(Math.Abs(2 * u - 1), Math.Abs(2 * v - 1));
                Near(1, LengthSquared(w));
                Near(1 - radius * radius, w.z);
                Near(0, u == 0.5f ? w.x : Math.Min(0, (2 * u - 1) * w.x));
                Near(0, v == 0.5f ? w.y : Math.Min(0, (2 * v - 1) * w.y));
            }
    }

    [Fact]
    public void UniformSolidAngleOctantAndCubeFace()
    {
        Point3f[] octant = [new(1, 0, 0), new(0, 1, 0), new(0, 0, 1)];
        Point3f corner = new(-1, -1, 1);
        Vector3f dx = new(2, 0, 0), dy = new(0, 2, 0);
        foreach (Point2f u in new Point2f[] { new(0.125f, 0.375f), new(0.5f, 0.5f), new(0.875f, 0.625f) })
        {
            var b = SampleSphericalTriangle(octant, default, u);
            var other = SampleSphericalTriangle(octant, default, u, out Float pdf);
            for (int i = 0; i < 3; ++i)
            {
                Assert.Equal(other[i], b[i]);
                Assert.InRange(b[i], 0, 1);
            }
            Near(1, b[0] + b[1] + b[2]);
            Near(2 / Math.PI, pdf);

            Point3f p = SampleSphericalRectangle(default, corner, dx, dy, u);
            Assert.Equal(SampleSphericalRectangle(default, corner, dx, dy, u, out pdf), p);
            Near(3 / (2 * Math.PI), pdf);
            Assert.InRange(p.x, -1, 1);
            Assert.InRange(p.y, -1, 1);
            Near(1, p.z);
            if (u.x == 0.5f)
            {
                Near(0, p.x);
                Near(0, p.y);
            }
        }
    }

    [Fact]
    public void PhaseSamplingUsesTheOutgoingDirectionConvention()
    {
        Vector3f wo = new(0, 1, 0);
        Point2f u = new(0.375f, 0.75f);
        foreach (Float g in new Float[] { -0.5f, 0, 0.5f })
        {
            Vector3f wi = SampleHenyeyGreenstein(wo, g, u);
            Assert.Equal(SampleHenyeyGreenstein(wo, g, u, out Float pdf), wi);
            Near(1, LengthSquared(wi));
            double d = 1 + g * g + 2 * (double)g * wi.y;
            Near((1 - g * g) / (4 * Math.PI * Math.Pow(d, 1.5)), pdf);
        }
    }

    [Fact]
    public void DiskRejectionConsumesPairsUntilInside()
    {
        RNG rng = new(47), reference = rng;
        int rejected = 0;
        for (int i = 0; i < 64; ++i)
        {
            Point2f p;
            while (true)
            {
                p = new(1 - 2 * reference.Uniform<Float>(), 1 - 2 * reference.Uniform<Float>());
                if (p.x * p.x + p.y * p.y <= 1)
                    break;
                ++rejected;
            }
            Assert.Equal(p, RejectionSampleDisk(ref rng));
        }
        Assert.True(rejected > 0);
        Assert.Equal(reference.UniformUInt64(), rng.UniformUInt64());
    }

    [Fact]
    public void LinearCatmullRomDensityAndCubicBezier()
    {
        Float[] x = [0, 0.25f, 0.75f, 1], density = [0, 0.5f, 1.5f, 2], cdf = [0, 0.0625f, 0.5625f, 1];
        Float[] cubic = [0, 0, 0, 1];
        foreach (Float t in new Float[] { 0.125f, 0.25f, 0.5f, 0.875f })
        {
            Assert.InRange(Math.Abs(SampleCatmullRom(x, density, cdf, t * t) - t), 0, 1e-5);
            Assert.Equal(t * t * t, EvaluateCubicBezier(cubic, t));
            Assert.Equal(t * 0.125f, BlossomCubicBezier(cubic, t, 0.5f, 0.25f));
        }
    }

    [Fact]
    public void TwoDimensionalBoundsIncludeNegativeCornerExtrema()
    {
        var values = Sample2DFunction((x, y) => -x - 2 * y, 2, 2, 5);
        var distribution = new PiecewiseConstant2D(values);
        Assert.Equal(new Point2i(2, 2), distribution.Resolution());
        Assert.Equal(2.25f, distribution.Integral());
        for (int y = 0; y < 2; ++y)
            for (int x = 0; x < 2; ++x)
            {
                Float bound = (x + 1) * 0.5f + y + 1;
                Assert.Equal(bound, values[x, y]);
                Near(bound / 2.25, distribution.PDF(new Point2f(0.25f + x * 0.5f, 0.25f + y * 0.5f)));
            }
    }

    [Fact]
    public void LazyReservoirCopyAndMergePreserveIndividualWeight()
    {
        WeightedReservoirSampler<int> source = new(), copy = new(), merged = new();
        source.Seed(31);
        int calls = 0;
        Assert.True(source.Add(() => ++calls, 5));
        Assert.False(source.Add(() => ++calls, 0));
        Assert.Equal(1, calls);
        source.Add(9, 3);
        copy.Copy(source);
        source.Reset();
        Assert.False(source.HasSample());
        Assert.Equal(0, source.WeightSum());
        merged.Merge(copy);
        merged.Merge(source);
        Assert.Equal(copy.GetSample(), merged.GetSample());
        Assert.Equal(8, merged.WeightSum());
        Assert.Equal((merged.GetSample() == 1 ? 5 : 3) / (Float)8, merged.SampleProbability());
    }

    [Fact]
    public void MergedVarianceRetainsDegreesOfFreedom()
    {
        VarianceEstimator<Float> a = new(), b = new();
        a.Add(1);
        a.Add(3);
        b.Add(5);
        b.Add(7);
        a.Merge(b);
        Assert.Equal(4, a.Count());
        Assert.Equal(4, a.Mean());
        Near(20.0 / 3, a.Variance());
        Near(5.0 / 3, a.RelativeVariance());
    }

    [Fact]
    public void SignedAndBounded64BitSamplesPreserveTheStream()
    {
        RNG rng = new(35), reference = rng;
        const ulong bound = (1ul << 63) + 1;
        int rejected = 0;
        for (int i = 0; i < 64; ++i)
        {
            Assert.Equal(unchecked((long)reference.UniformUInt64()), rng.UniformInt64());
            ulong bits = reference.UniformUInt64();
            while (bits < (1ul << 63) - 1)
            {
                ++rejected;
                bits = reference.UniformUInt64();
            }
            Assert.Equal(bits % bound, rng.Uniform(bound));
        }
        Assert.True(rejected > 0);
        Assert.Equal(reference.UniformUInt64(), rng.UniformUInt64());
    }

    [Fact]
    public void GeneratorColumnsAndIndependentDigitPermutations()
    {
        uint[] columns = [0x80000000, 0x60000000, 0x18000000, 0x0c000000];
        Assert.Equal(0u, MultiplyGenerator(columns, 0));
        Assert.Equal(0x94000000u, MultiplyGenerator(columns, 0b1101));
        foreach (int radix in new[] { 2, 5, 17 })
        {
            DigitPermutation p = new(radix, 19);
            Assert.Equal(radix, p.Base);
            Assert.Equal(1 / (Float)radix, p.InvBase);
            Assert.Equal(ulong.MaxValue / (ulong)radix - (ulong)radix, p.Limit);
            Assert.True(p.NDigits > 0);
            for (int plane = 0; plane < p.NDigits; ++plane)
                Assert.Equal(Enumerable.Range(0, radix), Enumerable.Range(0, radix).Select(i => (int)p.Permute(plane, i)).Order());
        }
    }
}
