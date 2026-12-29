// SPDX-License-Identifier: Apache-2.0
// Independent MPFR vectors from data/math/cpu/cpu_math_tests.inc.
// Always exercise both overloads, regardless of the renderer's Float type.

namespace Pbrt.Tests;

public class CpuMathTests
{
    private static void Same(float expected, float actual) =>
        Assert.Equal(BitConverter.SingleToUInt32Bits(expected), BitConverter.SingleToUInt32Bits(actual));

    private static void Same(double expected, double actual) =>
        Assert.Equal(BitConverter.DoubleToUInt64Bits(expected), BitConverter.DoubleToUInt64Bits(actual));

    [Fact]
    public void ExponentialRounding()
    {
        Same(0.996919811f, CpuMath.Exp(-0.0030849129f));
        Same(1.00206053f, CpuMath.Exp2(0.00296957581f));
        Same(0.648721397f, CpuMath.Expm1(0.50000006f));
        Same(0.9982116066267376, CpuMath.Exp(-0.0017899944578886485));
        Same(1.4142135623730951, CpuMath.Exp2(0.5));
        Same(2.2204460492503136e-16, CpuMath.Expm1(2.220446049250313e-16));
        Same(0.0, CpuMath.Exp2(-1075.0));
        Same(double.Epsilon, CpuMath.Exp2(-1074.0));
    }

    [Fact]
    public void LogarithmRounding()
    {
        Same(-4.44013166f, CpuMath.Log(0.0117943827f));
        Same(0.00998832006f, CpuMath.Log2(1.0069474f));
        Same(0.00319204316f, CpuMath.Log10(1.00737703f));
        Same(7.1525568e-07f, CpuMath.Log1p(7.15255908e-07f));
        Same(0.06062462181643505, CpuMath.Log(1.0625000000000002));
        Same(-1074.0, CpuMath.Log2(double.Epsilon));
        Same(-0.11063896145291909, CpuMath.Log10(0.7751058926029823));
        Same(1.0986122886681098, CpuMath.Log1p(2.0));
    }

    [Fact]
    public void PowerRounding()
    {
        Same(19487172f, CpuMath.Pow(11f, 7f));
        Same(1.1920928955078124e+16, CpuMath.Pow(5.0, 23.0));
        Same(6.03e-322, CpuMath.Pow(5.697340647455879e-65, 5.0));
        Same(0.9999999999999999, CpuMath.Pow(0.9999999999999999, 1.5));
        Same(1.1345038669416685e+279, CpuMath.Pow(1.0877706092887393e+186, 1.5));
        Same(-1.7031839360032603e-108, CpuMath.Cbrt(-double.Epsilon));
    }

    [Fact]
    public void InverseAngles()
    {
        Same(0.56112206f, CpuMath.Asin(0.532136559f));
        Same(MathF.PI / 2, CpuMath.Acos(1.58932547e-08f));
        Same(1.5705477f, CpuMath.Acos(0.000248686469f));
        Same(0.0689425692f, CpuMath.Atan(0.0690520033f));
        Same(1.66580713f, CpuMath.Atan2(139116880f, -13257514f));
        Same(float.Epsilon, CpuMath.Atan2(4.20389539e-45f, 2f));
        Same(0.029543378710076416, CpuMath.Asin(0.029539081265526842));
        Same(0.1230777279880935, CpuMath.Asin(0.12276723040925423));
        Same(1.4901161193847656e-08, CpuMath.Acos(0.9999999999999999));
        Same(3.141592638688632, CpuMath.Acos(-0.9999999999999999));
        Same(0.7853981633974483, CpuMath.Atan(0.9999999999999999));
        Same(0.7670238561682335, CpuMath.Atan2(3514144061762951.0, 3645716343839689.0));
        Same(0.0011711337817182416, CpuMath.Atan2(8039179786345.814, 6864438748543388.0));
        Same(double.Epsilon, CpuMath.Atan2(1.5e-323, 2.0));
        Same(-double.Epsilon, CpuMath.Atan2(-1.5e-323, 2.0));
    }

    [Fact]
    public void LargeAngles()
    {
        Same(-4.37113883e-08f, CpuMath.Cos(MathF.PI / 2));
        Same(-22877332f, CpuMath.Tan(MathF.PI / 2));
        Same(6.123233995736766e-17, CpuMath.Cos(Math.PI / 2));
        Same(1.633123935319537e+16, CpuMath.Tan(Math.PI / 2));
        Same(-0.521876514f, CpuMath.Sin(float.MaxValue));
        Same(0.853021026f, CpuMath.Cos(float.MaxValue));
        Same(-0.611797929f, CpuMath.Tan(float.MaxValue));
        Same(0.004961954789184062, CpuMath.Sin(double.MaxValue));
        Same(-0.9999876894265599, CpuMath.Cos(double.MaxValue));
        Same(-0.004962015874444895, CpuMath.Tan(double.MaxValue));
    }

    [Fact]
    public void WavelengthAndScattering()
    {
        Same(0.125325769f, CpuMath.Sinh(0.125f));
        Same(1.00782263f, CpuMath.Cosh(0.125f));
        Same(0.124352999f, CpuMath.Tanh(0.125f));
        Same(0.125657216f, CpuMath.Atanh(0.125f));
        Same(0.140316203f, CpuMath.Erf(0.125f));
        Same(0.859683812f, CpuMath.Erfc(0.125f));
        Same(0.12532577524111546, CpuMath.Sinh(0.125));
        Same(1.0078226778257109, CpuMath.Cosh(0.125));
        Same(1.0, CpuMath.Cosh(1.4901161193847655e-08));
        Same(1.0000000000000002, CpuMath.Cosh(1.4901161193847656e-08));
        Same(1.0000000000000002, CpuMath.Cosh(-1.4901161193847656e-08));
        Same(1.0000000000000002, CpuMath.Cosh(1.490116119384766e-08));
        Same(0.12435300177159621, CpuMath.Tanh(0.125));
        Same(0.12565721414045303, CpuMath.Atanh(0.125));
        Same(0.1403162048013338, CpuMath.Erf(0.125));
        Same(0.8596837951986662, CpuMath.Erfc(0.125));
        Same(8.66434002f, CpuMath.Atanh(0.99999994f));
        Same(18.714973875118524, CpuMath.Atanh(0.9999999999999999));
        Same(3.76921261e-41f, CpuMath.Erfc(9.5f));
        Same(5.663192408856143e-296, CpuMath.Erfc(26.0));
    }

    [Fact]
    public void FusedRounding()
    {
        Same(-4.930380657631324e-32, CpuMath.FusedMultiplyAdd(1.0000000000000002, 0.9999999999999998, -1.0));
        Same(double.MaxValue, CpuMath.FusedMultiplyAdd(double.MaxValue, 2.0, -double.MaxValue));
        Same(2.220446049250313e-16, CpuMath.FusedMultiplyAdd(double.Epsilon, 8.98846567431158e+307, -2.220446049250313e-16));
        Same(1.5000000000000002, CpuMath.FusedMultiplyAdd(1.0000000000000002, 1.5, -double.Epsilon));
        Same(1.5000000000000004, CpuMath.FusedMultiplyAdd(1.0000000000000002, 1.5, double.Epsilon));
        Same(1e-323, CpuMath.FusedMultiplyAdd(2.2250738585072014e-308, 1.1102230246251565e-16, double.Epsilon));
        Same(1e-323, CpuMath.FusedMultiplyAdd(2.2250738585072014e-308, 1.1102230246251565e-16, 1e-323));
        Same(-0.0, CpuMath.FusedMultiplyAdd(-2.2250738585072014e-308, 1.1102230246251565e-16, -0.0));
        Same(-0.0, CpuMath.FusedMultiplyAdd(-0.0, 1.0, -0.0));
        Same(0.0, CpuMath.FusedMultiplyAdd(-1.0, 1.0, 1.0));
        Same(-1.42108547e-14f, CpuMath.FusedMultiplyAdd(1.00000012f, 0.999999881f, -1f));
        Same(1.50000012f, CpuMath.FusedMultiplyAdd(1.00000012f, 1.5f, -float.Epsilon));
        Same(1.50000024f, CpuMath.FusedMultiplyAdd(1.00000012f, 1.5f, float.Epsilon));
    }

    [Fact]
    public void ScalingAndRemainders()
    {
        Same(-0.5f, CpuMath.Frexp(-float.Epsilon, out int f));
        Assert.Equal(-148, f);
        Same(0.5, CpuMath.Frexp(double.Epsilon, out int d));
        Assert.Equal(-1073, d);
        Same(2 * float.Epsilon, CpuMath.ScaleB(1.5f, -149));
        Same(-2 * double.Epsilon, CpuMath.ScaleB(-1.5, -1074));
        Same(1f, CpuMath.FMod(1.329228e36f, 3f));
        Same(-2.0, CpuMath.FMod(-8.98846567431158e307, 3.0));
        Same(-2.0, CpuMath.Round(-1.5));
        Same(0.0, CpuMath.Round(Math.BitDecrement(0.5)));
        Assert.Equal(3L, CpuMath.LRound(2.5f));
        Assert.Equal(-3L, CpuMath.LRound(-2.5));
        Assert.Equal(long.MinValue, CpuMath.LRound((double)long.MinValue));
        Assert.Equal(long.MinValue, CpuMath.LRound(-(double)long.MinValue));
        Assert.Equal(long.MinValue, CpuMath.LRound(float.NaN));
        Assert.Equal(long.MinValue, CpuMath.LRound(double.PositiveInfinity));
        Assert.Equal(9223372036854774784L, CpuMath.LRound(Math.BitDecrement(-(double)long.MinValue)));
    }

    [Fact]
    public void SignedZeroAndDomains()
    {
        Same(-0f, CpuMath.Sin(-0f));
        Same(-0.0, CpuMath.Log1p(-0.0));
        Same(-0f, CpuMath.FMod(-2f, 1f));
        Same(-0.0, CpuMath.ScaleB(-1.0, -1075));
        Same(-Math.PI, CpuMath.Atan2(-0.0, -0.0));
        Same(MathF.PI, CpuMath.Atan2(0f, -0f));
        Same(double.NegativeInfinity, CpuMath.Pow(-0.0, -3.0));
        Same(0f, CpuMath.Exp(float.NegativeInfinity));
        Same(double.NegativeInfinity, CpuMath.Log(0.0));
        Assert.True(double.IsNaN(CpuMath.Pow(-2.0, 0.5)));
        Assert.True(double.IsNaN(CpuMath.Sin(double.PositiveInfinity)));
        Assert.True(float.IsNaN(CpuMath.Atanh(1.5f)));
    }

    [Fact]
    public void SinCosMatchesSeparateRounding()
    {
        foreach (double x in new[] { -0.0, double.Epsilon, -0.75, Math.PI / 2, 262144.0, -double.MaxValue })
        {
            var (s, c) = CpuMath.SinCos(x);
            Same(CpuMath.Sin(x), s);
            Same(CpuMath.Cos(x), c);
        }
        foreach (float x in new[] { -0f, float.Epsilon, -0.75f, MathF.PI / 2, 262144f, -float.MaxValue })
        {
            var (s, c) = CpuMath.SinCos(x);
            Same(CpuMath.Sin(x), s);
            Same(CpuMath.Cos(x), c);
        }
    }
}
