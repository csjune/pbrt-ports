// SPDX-License-Identifier: Apache-2.0
// C# port of data/math/cpu/scaling.h.

namespace Pbrt;

public static partial class CpuMath
{
    public static double ScaleB(double x, int exponent) => Math.ScaleB(x, exponent);
    public static float ScaleB(float x, int exponent) => (float)Math.ScaleB(x, exponent);

    public static double Frexp(double x, out int exponent)
    {
        ulong u = Bits(x);
        int field = (int)(u >> 52) & 2047;
        if (x == 0 || field == 2047)
        {
            exponent = 0;
            return x;
        }
        if (field == 0)
        {
            u = Bits(x * Pow2(54));
            field = ((int)(u >> 52) & 2047) - 54;
        }
        exponent = field - 1022;
        return FromBits((u & 0x800fffffffffffff) | 0x3fe0000000000000);
    }

    public static float Frexp(float x, out int exponent)
    {
        // Returning nonfinite inputs directly also preserves signaling NaNs.
        if (!float.IsFinite(x))
        {
            exponent = 0;
            return x;
        }
        return (float)Frexp((double)x, out exponent);
    }

    // Exact binary long division. Each subtraction is between values with
    // ratio in [1, 2]. Rescaling restores an exactly representable remainder.
    public static double FMod(double x, double y)
    {
        if (!double.IsFinite(x) || double.IsNaN(y) || y == 0)
            return NaN;
        if (Math.Abs(x) < Math.Abs(y))
            return x;
        double r = Frexp(Math.Abs(x), out int a), d = Frexp(Math.Abs(y), out int b);
        while (a > b)
        {
            if (r >= d)
                r -= d;
            if (r == 0)
                break;
            r *= 2;
            --a;
        }
        return Math.CopySign(ScaleB(r >= d ? r - d : r, b), x);
    }

    public static float FMod(float x, float y) => (float)FMod((double)x, y);

    // C++ round rounds midpoint ties away from zero. The predecessor of
    // 0.5 must still round to zero, so add half a step in integer arithmetic.
    public static double Round(double x)
    {
        ulong u = Bits(x);
        int e = ((int)(u >> 52) & 2047) - 1023;
        if (e >= 52)
            return x;
        if (e < 0)
            return Math.CopySign(e == -1 ? 1 : 0, x);
        ulong step = 1UL << (52 - e);
        return FromBits((u + (step >> 1)) & ~(step - 1));
    }

    public static float Round(float x) => (float)Round((double)x);

    public static long LRound(double x)
    {
        double y = Round(x);
        return y >= long.MinValue && y < -(double)long.MinValue ? (long)y : long.MinValue;
    }

    public static long LRound(float x) => LRound((double)x);
}
