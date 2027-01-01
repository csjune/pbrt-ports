// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

public class NumericBoundaryTests
{
    [Fact]
    public void ReverseBitsCrossesBothWordBoundaries()
    {
        for (int bit = 0; bit < 64; ++bit)
            Assert.Equal(1ul << (63 - bit), ReverseBits64(1ul << bit));
        Assert.Equal(0xf7b3d591e6a2c480ul, ReverseBits64(0x0123456789abcdeful));
    }

    [Fact]
    public void MortonCellsMatchIndependentBitInterleavingAndClampTheUpperFace()
    {
        for (uint x = 0; x < 1024; ++x)
        {
            uint y = 1023 - x, z = (x * 37) % 1024;
            uint expected = 0;
            for (int i = 0; i < 10; ++i)
            {
                uint lane = ((x >> i) & 1) | (((y >> i) & 1) << 1) | (((z >> i) & 1) << 2);
                expected |= lane << (3 * i);
            }
            Assert.Equal(expected, EncodeMorton3(x + .5f, y + .25f, z + .75f));
            Assert.Equal(x, Compact1By2(expected));
            Assert.Equal(y, Compact1By2(expected >> 1));
            Assert.Equal(z, Compact1By2(expected >> 2));
        }
        Assert.Equal(0x3fffffffu, EncodeMorton3(1024, 1024, 1024));
    }

    [Fact]
    public void ScalarAndSpanPolynomialPathsUseAscendingCoefficients()
    {
        Assert.Equal(5, EvaluatePolynomial(2f, 1f, 2f));
        Assert.Equal(17, EvaluatePolynomial(2f, 1f, 2f, 3f));
        Assert.Equal(49, EvaluatePolynomial(2f, 1f, 2f, 3f, 4f));
        Assert.Equal(129, EvaluatePolynomial(2f, 1f, 2f, 3f, 4f, 5f));
        Assert.Equal(5, EvaluatePolynomial(2d, 1d, 2d));
        Assert.Equal(17, EvaluatePolynomial(2d, 1d, 2d, 3d));
        Assert.Equal(49, EvaluatePolynomial(2d, 1d, 2d, 3d, 4d));
        Assert.Equal(129, EvaluatePolynomial(2d, 1d, 2d, 3d, 4d, 5d));
        Assert.Equal(321, EvaluatePolynomial(2f, new float[] { 1, 2, 3, 4, 5, 6 }));
        Assert.Equal(321, EvaluatePolynomial(2d, new double[] { 1, 2, 3, 4, 5, 6 }));
        Assert.Equal(-7, FMA(3, -4, 5));
        Assert.Equal(8_999_999_999L, FMA(3L, 3_000_000_000L, -1L));
    }

    [Fact]
    public void CompensatedAdditionRecoversTwoHalfUlpIncrements()
    {
        const float start32 = 16777216f;
        CompensatedSum<float> s32 = new(start32);
        s32 += 1;
        Assert.Equal(start32, s32.Value);
        s32 += 1;
        Assert.Equal(start32 + 2, (float)s32);

        const double start64 = 9007199254740992d;
        CompensatedSum<double> s64 = new(start64);
        s64 += 1;
        Assert.Equal(start64, s64.Value);
        s64 += 1;
        Assert.Equal(start64 + 2, (double)s64);
    }

    [Fact]
    public void SafeFunctionsClampOneStepPastTheDomain()
    {
        Assert.Equal(0, SafeSqrt(-float.Epsilon));
        Assert.Equal(0, SafeSqrt(-double.Epsilon));
        Assert.Equal(1.5f, SafeSqrt(2.25f));
        Assert.Equal(1.5d, SafeSqrt(2.25d));
        Assert.Equal(MathF.PI / 2, SafeASin(float.BitIncrement(1)));
        Assert.Equal(-MathF.PI / 2, SafeASin(float.BitDecrement(-1)));
        Assert.Equal(0, SafeACos(float.BitIncrement(1)));
        Assert.Equal(MathF.PI, SafeACos(float.BitDecrement(-1)));
        Assert.Equal(Math.PI / 2, SafeASin(double.BitIncrement(1)));
        Assert.Equal(-Math.PI / 2, SafeASin(double.BitDecrement(-1)));
        Assert.Equal(0, SafeACos(double.BitIncrement(1)));
        Assert.Equal(Math.PI, SafeACos(double.BitDecrement(-1)));
    }

    [Fact]
    public void SignedRemaindersAndComplementaryErrorFunction()
    {
        Assert.Equal(-.5f, Mod((Float)(-4.5), (Float)2));
        Assert.Equal(1, Mod(-5, 2));
        Assert.Equal(1, Erfc(0d));
        Assert.Equal(0.15729920705028513, Erfc(1d), 14);
        Assert.Equal(2, Erfc(-2d) + Erfc(2d), 14);
        Assert.Equal(0, Erfc(double.PositiveInfinity));
    }
}
