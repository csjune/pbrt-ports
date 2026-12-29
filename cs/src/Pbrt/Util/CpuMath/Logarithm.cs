// SPDX-License-Identifier: Apache-2.0
// C# port of the logarithms in data/math/cpu/logexp.h.

namespace Pbrt;

public static partial class CpuMath
{
    private readonly struct LogReduction(double r, DD offset, int exponent)
    {
        public readonly double R = r;
        public readonly DD Offset = offset;
        public readonly int Exponent = exponent;
    }

    // x = 2^e m, m in [1, 2). A nine-bit reciprocal c/256 makes
    // m*c/256 - 1 an exact multiple of 2^-60 smaller than 2^-7.
    private static LogReduction ReduceLog(double x)
    {
        var (m, e) = PositiveParts(x);
        ulong bits = Bits(m) & FractionMask;
        int i = (int)((bits + (1UL << 44)) >> 45);
        // Each row contains the reciprocal and two parts of the offset.
        ReadOnlySpan<double> row = LogAnchor.Slice(3 * i, 3);
        return new(FusedMultiplyAdd(m, row[0], -1), new DD(row[1], row[2]), e + (i >= 64 ? 1 : 0));
    }

    // log(1+r) for |r| < 2^-7. Separating the linear term prevents
    // rounding away a small argument in the addition 1+x.
    private static DD LogSmall(double r)
    {
        double p = FusedMultiplyAdd(r, 1.0 / 15, -1.0 / 14);
        p = FusedMultiplyAdd(r, p, 1.0 / 13);
        p = FusedMultiplyAdd(r, p, -1.0 / 12);
        p = FusedMultiplyAdd(r, p, 1.0 / 11);
        p = FusedMultiplyAdd(r, p, -1.0 / 10);
        p = FusedMultiplyAdd(r, p, 1.0 / 9);
        p = FusedMultiplyAdd(r, p, -1.0 / 8);
        DD t = new(p);
        for (int i = 4; i >= 0; --i)
            t = LogSeries[i] + t * r;
        t = new DD(-0.5) + t * r;
        return AddSmall(r, Product(r, r) * t);
    }

    private static DD LogPositive(double x)
    {
        LogReduction z = ReduceLog(x);
        return (LogLn2 * z.Exponent + z.Offset) + LogSmall(z.R);
    }

    private static DD ConvertLogBase(DD v, int radix) => radix switch
    {
        2 => v * LogInvLn2,
        10 => v * LogInvLn10,
        _ => v
    };

    private static DD FullLog(double x, int radix)
    {
        if (x == 0)
            return new DD(double.NegativeInfinity);
        if (!(x > 0))
            return new DD(NaN);
        if (double.IsInfinity(x) || x == 1)
            return new DD(x == 1 ? 0 : x);
        return ConvertLogBase(LogPositive(x), radix);
    }

    private static DD FullLog1p(double x)
    {
        if (x == -1)
            return new DD(double.NegativeInfinity);
        if (!(x > -1))
            return new DD(NaN);
        if (double.IsInfinity(x) || x == 0)
            return new DD(x);
        if (Math.Abs(x) < Pow2(-7))
            return LogSmall(x);
        DD u = Sum(x, 1);
        DD v = LogPositive(u.Hi);
        return FastSum(v.Hi, v.Lo + u.Lo / u.Hi);
    }

    private static DD CompensatedLog(LogReduction z)
    {
        // Separating the exact square multiplies the remaining coefficient
        // errors by r^3, where |r| < 2^-7.
        double r = z.R;
        double p = FusedMultiplyAdd(r, -1.0 / 10, 1.0 / 9);
        p = FusedMultiplyAdd(r, p, -1.0 / 8);
        p = FusedMultiplyAdd(r, p, 1.0 / 7);
        p = FusedMultiplyAdd(r, p, -1.0 / 6);
        p = FusedMultiplyAdd(r, p, 1.0 / 5);
        p = FusedMultiplyAdd(r, p, -1.0 / 4);
        p = FusedMultiplyAdd(r, p, 1.0 / 3);

        DD a = Product(z.Exponent, LogLn2.Hi);
        DD b = Sum(a.Hi, z.Offset.Hi);
        DD c = Sum(b.Hi, r);
        DD q = Product(-0.5 * r, r);
        DD d = FastSum(c.Hi, q.Hi);
        double l = FusedMultiplyAdd(z.Exponent, LogLn2.Lo, a.Lo) + (z.Offset.Lo + b.Lo);
        l += c.Lo + (q.Lo + d.Lo);
        return FastSum(d.Hi, FusedMultiplyAdd(r * r * r, p, l));
    }

    private static double Log64(double x, int radix)
    {
        if (x > 0 && x != 1 && double.IsFinite(x))
        {
            DD v = ConvertLogBase(CompensatedLog(ReduceLog(x)), radix);
            if (!NearMidpoint(v, Pow2(-9)))
                return v.Hi;
        }
        return FullLog(x, radix).Hi;
    }

    public static double Log1p(double x)
    {
        if (Math.Abs(x) < Pow2(-54))
            return x;
        if (x > -1 && double.IsFinite(x))
        {
            LogReduction z = new(x, default, 0);
            double correction = 0;
            if (Math.Abs(x) >= Pow2(-7))
            {
                DD u = Sum(1, x);
                z = ReduceLog(u.Hi);
                correction = u.Lo / u.Hi;
            }
            DD a = CompensatedLog(z);
            DD v = FastSum(a.Hi, a.Lo + correction);
            if (!NearMidpoint(v, Pow2(-9)))
                return v.Hi;
        }
        return FullLog1p(x).Hi;
    }

    // Translate subnormals by 2^-126 to restore a uniform bit layout.
    private static bool LogMidpoint(double v)
    {
        double a = Math.Abs(v);
        if (a < Pow2(-126))
            a += Pow2(-126);
        return (((uint)Bits(a) - 0x10000000u + 16384u) & 0x1fffffffu) <= 32768u;
    }

    private static double ShortLog(double x)
    {
        LogReduction z = ReduceLog(x);
        double r = z.R;
        double p = FusedMultiplyAdd(r, 1.0 / 7, -1.0 / 6);
        p = FusedMultiplyAdd(r, p, 1.0 / 5);
        p = FusedMultiplyAdd(r, p, -1.0 / 4);
        p = FusedMultiplyAdd(r, p, 1.0 / 3);
        p = FusedMultiplyAdd(r, p, -0.5);
        double offset = FusedMultiplyAdd(z.Exponent, LogLn2.Hi, z.Offset.Hi);
        return offset + FusedMultiplyAdd(r * r, p, r);
    }

    private static float Log32(float x, int radix)
    {
        if (!(x > 0 && float.IsFinite(x)))
            return (float)FullLog(x, radix).Hi;
        double v = ShortLog(x);
        if (radix == 2)
            v *= LogInvLn2.Hi;
        if (radix == 10)
            v *= LogInvLn10.Hi;
        return LogMidpoint(v) ? ToSingle(FullLog(x, radix)) : (float)v;
    }

    public static float Log1p(float x)
    {
        if (Math.Abs(x) < Pow2(-25))
            return x;
        if (x > -1 && float.IsFinite(x))
        {
            double v = ShortLog(1.0 + x);
            if (!LogMidpoint(v))
                return (float)v;
        }
        return ToSingle(FullLog1p(x));
    }

    public static double Log(double x) => Log64(x, 0);
    public static double Log2(double x) => Log64(x, 2);
    public static double Log10(double x) => Log64(x, 10);
    public static float Log(float x) => Log32(x, 0);
    public static float Log2(float x) => Log32(x, 2);
    public static float Log10(float x) => Log32(x, 10);
}
