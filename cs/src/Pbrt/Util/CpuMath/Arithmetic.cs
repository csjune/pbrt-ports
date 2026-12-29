// SPDX-License-Identifier: Apache-2.0
// C# port of data/math/cpu/base.h. The order of operations is significant.
// Only explicit FusedMultiplyAdd calls may combine a product with a sum.

using System.Runtime.InteropServices;

namespace Pbrt;

public static partial class CpuMath
{
    private const ulong FractionMask = (1UL << 52) - 1;
    private static double NaN => FromBits(0x7ff8000000000000);
    private static ulong Bits(double x) => BitConverter.DoubleToUInt64Bits(x);
    private static double FromBits(ulong bits) => BitConverter.UInt64BitsToDouble(bits);

    // Exact normal power of two, -1022 <= exponent <= 1023.
    private static double Pow2(int exponent) => FromBits((ulong)(exponent + 1023) << 52);

    public static double FusedMultiplyAdd(double x, double y, double z) => Math.FusedMultiplyAdd(x, y, z);

    public static float FusedMultiplyAdd(float x, float y, float z)
    {
        // Match the C++ wrapper's product-then-sum order for NaN propagation
        // when more than one operand is nonfinite.
        float result = MathF.FusedMultiplyAdd(x, y, z);
        return float.IsNaN(result) ? (float)((double)x * y + z) : result;
    }

    // Round a bounded table index to nearest, ties to even.
    private static double Nearest(double x)
    {
        double bias = Math.CopySign(Pow2(52), x);
        return (x + bias) - bias;
    }

    // A nonoverlapping high part and its signed residual. Table entries have
    // this same layout, so all coefficients can live in read-only assembly data.
    [StructLayout(LayoutKind.Sequential)]
    private readonly struct DD(double hi, double lo = 0)
    {
        public readonly double Hi = hi, Lo = lo;

        public static DD operator -(DD a) => new(-a.Hi, -a.Lo);
        public static DD operator -(DD a, DD b) => a + -b;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static DD operator +(DD a, DD b)
        {
            DD h = Sum(a.Hi, b.Hi), l = Sum(a.Lo, b.Lo);
            DD t = FastSum(h.Hi, h.Lo + l.Hi);
            return FastSum(t.Hi, t.Lo + l.Lo);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static DD operator *(DD a, DD b)
        {
            DD p = Product(a.Hi, b.Hi);
            return FastSum(p.Hi, p.Lo + (a.Hi * b.Lo + a.Lo * b.Hi));
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static DD operator *(DD a, double b)
        {
            DD p = Product(a.Hi, b);
            return FastSum(p.Hi, FusedMultiplyAdd(a.Lo, b, p.Lo));
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static DD operator /(DD a, DD b)
        {
            double q = a.Hi / b.Hi;
            double r = FusedMultiplyAdd(-q, b.Hi, a.Hi) + FusedMultiplyAdd(-q, b.Lo, a.Lo);
            return FastSum(q, r / b.Hi);
        }
    }

    private static ReadOnlySpan<DD> Pairs(ReadOnlySpan<double> values) =>
        MemoryMarshal.Cast<double, DD>(values);

    // Exact sum. FastSum requires |a| >= |b|.
    private static DD Sum(double a, double b)
    {
        double s = a + b, v = s - a;
        return new(s, (a - (s - v)) + (b - v));
    }

    private static DD FastSum(double a, double b)
    {
        double s = a + b;
        return new(s, b - (s - a));
    }

    private static DD Product(double a, double b)
    {
        double p = a * b;
        return new(p, FusedMultiplyAdd(a, b, -p));
    }

    // The gaps on the two sides of a power of two differ. Compare the
    // residual to the gap in its own direction, including a guard band
    // for the rounding error in a short polynomial.
    private static bool NearMidpoint(DD v, double guard)
    {
        double a = Math.Abs(v.Hi);
        ulong u = Bits(a);
        double gap = (v.Lo > 0) == (v.Hi > 0) ? FromBits(u + 1) - a : a - FromBits(u - 1);
        return Math.Abs(v.Lo) >= (0.5 - guard) * gap;
    }

    // Round to odd before narrowing. If Hi is a binary32 midpoint this
    // keeps the cast on the correct side, including for subnormals.
    private static float ToSingle(DD a)
    {
        ulong bits = Bits(a.Hi);
        if (a.Lo != 0 && (bits & 1) == 0 && a.Hi != 0 && double.IsFinite(a.Hi))
            bits = (a.Hi > 0) == (a.Lo > 0) ? bits + 1 : bits - 1;
        return (float)FromBits(bits);
    }
}
