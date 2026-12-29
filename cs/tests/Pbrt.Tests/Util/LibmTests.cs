// SPDX-License-Identifier: Apache-2.0
using System.Security.Cryptography;

namespace Pbrt.Tests;

// Test the renderer-facing overloads against MPFR, on every operating system.
// cs/tools/gen-libm-tests.py regenerates the four digests independently.
public class LibmTests
{
    // Retain the original 200,000 logarithmically distributed test inputs.
    // Hash the little-endian IEEE result bits so even a one-bit change fails
    // without checking several megabytes of reference outputs into the repo.
    private static string Digest(Action<BinaryWriter, double> writeResult)
    {
        const int count = 200000;
        using MemoryStream bytes = new(count * sizeof(double));
        using BinaryWriter writer = new(bytes);
        RNG rng = new(1234);
        for (int i = 0; i < count; ++i)
        {
            double v = CpuMath.Pow(10.0, -12 + 14 * rng.Uniform<double>());
            writeResult(writer, (i & 1) != 0 ? -v : v);
        }
        return Convert.ToHexString(SHA256.HashData(bytes.GetBuffer().AsSpan(0, (int)bytes.Length)));
    }

    private static double LogInput(double x) => x < -1 ? -1 + 1 / -x : x;

    [Fact]
    public void ErfDouble() =>
        Assert.Equal("BB106193B14238548D25C538C9409CBD969A3DA46975FB75C8D370D54A78700A",
                     Digest((w, x) => w.Write(Util.Erf(x))));

    [Fact]
    public void ErfFloat() =>
        Assert.Equal("3A1C9A00A2ABCFF655C7B619E0846A8EEEE77E566B9A36F9D13712E659FD5292",
                     Digest((w, x) => w.Write(Util.Erf((float)x))));

    [Fact]
    public void Log1pDouble() =>
        Assert.Equal("D8FFE95D895AE9D1EE5EAA544EE23A2F9A3A43F1BB7EA79AC1C4EC1039EB7256",
                     Digest((w, x) => w.Write(Util.Log1p(LogInput(x)))));

    [Fact]
    public void Log1pFloat() =>
        Assert.Equal("68E72655B7351564648719888B75B20206F2AE6AD34F1D9D62D2A079C45263A3",
                     Digest((w, x) => w.Write(Util.Log1p((float)LogInput(x)))));

    // Direct MPFR results at branch boundaries and a value for which
    // glibc 2.39 log1p differs by one ulp from the correctly rounded value.
    [Theory]
    [InlineData(1.0, 0.8427007929497149, 0.6931471805599453, 0.842700779f, 0.693147182f)]
    [InlineData(-1.0, -0.8427007929497149, double.NegativeInfinity, -0.842700779f, float.NegativeInfinity)]
    [InlineData(0.84375, 0.7672256612323416, 0.6118015411059929, 0.767225683f, 0.611801565f)]
    [InlineData(1.25, 0.9229001282564583, 0.8109302162163288, 0.92290014f, 0.810930192f)]
    [InlineData(2.857142857142857, 0.9999466876886117, 1.349926716949016, 0.999946713f, 1.34992671f)]
    [InlineData(6.0, 1.0, 1.9459101490553132, 1f, 1.9459101f)]
    [InlineData(28.0, 1.0, 3.367295829986474, 1f, 3.36729574f)]
    [InlineData(-0.15575957162445267, -0.17434480098794128, -0.1693179572097521, -0.174344808f, -0.169317961f)]
    public void ReferenceValues(double x, double erf, double log1p, float erff, float log1pf)
    {
        Assert.Equal(erf, Util.Erf(x));
        Assert.Equal(log1p, Util.Log1p(x));
        Assert.Equal(erff, Util.Erf((float)x));
        Assert.Equal(log1pf, Util.Log1p((float)x));
    }

    [Fact]
    public void SpecialValues()
    {
        foreach (double x in new[] { 0.0, -0.0, double.Epsilon, -double.Epsilon })
        {
            Assert.Equal(FloatToBits(x), FloatToBits(Util.Erf(x)));
            Assert.Equal(FloatToBits(x), FloatToBits(Util.Log1p(x)));
        }
        foreach (float x in new[] { 0f, -0f, float.Epsilon, -float.Epsilon })
        {
            Assert.Equal(FloatToBits(x), FloatToBits(Util.Erf(x)));
            Assert.Equal(FloatToBits(x), FloatToBits(Util.Log1p(x)));
        }
        Assert.Equal(1.1283791670955126e-300, Util.Erf(1e-300));
        Assert.Equal(1e-300, Util.Log1p(1e-300));
        Assert.Equal(1.0, Util.Erf(double.PositiveInfinity));
        Assert.Equal(-1.0, Util.Erf(double.NegativeInfinity));
        Assert.Equal(1f, Util.Erf(float.PositiveInfinity));
        Assert.Equal(-1f, Util.Erf(float.NegativeInfinity));
        Assert.Equal(double.PositiveInfinity, Util.Log1p(double.PositiveInfinity));
        Assert.Equal(float.PositiveInfinity, Util.Log1p(float.PositiveInfinity));
        Assert.True(double.IsNaN(Util.Log1p(double.NegativeInfinity)));
        Assert.True(float.IsNaN(Util.Log1p(float.NegativeInfinity)));
        Assert.True(double.IsNaN(Util.Erf(double.NaN)));
        Assert.True(float.IsNaN(Util.Erf(float.NaN)));
        Assert.True(double.IsNaN(Util.Log1p(double.NaN)));
        Assert.True(float.IsNaN(Util.Log1p(float.NaN)));
    }
}
