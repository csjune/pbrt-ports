// SPDX-License-Identifier: Apache-2.0
// C# port of the exponentials in data/math/cpu/logexp.h.

namespace Pbrt;

public static partial class CpuMath
{
    // Normalize a positive pair and multiply by 2^e. Subnormals have a
    // fixed spacing of 2^-1074. Round once at that spacing using the low
    // term to resolve an exactly half-integral high term.
    private static DD ExpScale(DD a, int e)
    {
        if (e <= -1022 || e >= 1024)
        {
            int n = (int)(Bits(a.Hi) >> 52) - 1023;
            double f = Pow2(-n);
            a = new DD(a.Hi * f, a.Lo * f);
            e += n;
            if (e > 1023)
                return new DD(double.PositiveInfinity);
            if (e < -1075)
                return default;
            if (e < -1022)
            {
                double v = a.Hi * Pow2(1074 + e);
                double q = Nearest(v);
                if (v - q == 0.5 && a.Lo > 0)
                    q += 1;
                if (v - q == -0.5 && a.Lo < 0)
                    q -= 1;
                return new DD(FromBits((ulong)q));
            }
        }
        double factor = Pow2(e);
        return new DD(a.Hi * factor, a.Lo * factor);
    }

    // Round the small addend to odd first. Its residual can break a tie
    // even when the high part alone lands exactly on a rounding boundary,
    // for example the cubic term of expm1(2^-52).
    private static DD AddSmall(double x, DD delta)
    {
        ulong bits = Bits(delta.Hi);
        if (delta.Lo != 0 && (bits & 1) == 0)
            bits = (delta.Hi > 0) == (delta.Lo > 0) ? bits + 1 : bits - 1;
        double h = x + FromBits(bits);
        return new DD(h, (x - h + delta.Hi) + delta.Lo);
    }

    // exp(r)-1 for |r| <= log(2)/256. Retain the product and addition
    // residuals of the most significant terms.
    private static DD ExpSmall(DD r)
    {
        double x = r.Hi;
        double p = FusedMultiplyAdd(x, 1.0 / 3628800, 1.0 / 362880);
        p = FusedMultiplyAdd(x, p, 1.0 / 40320);
        p = FusedMultiplyAdd(x, p, 1.0 / 5040);
        DD t = new(p);
        for (int i = 3; i >= 0; --i)
            t = ExpSeries[i] + t * x;
        t = new DD(0.5) + t * x;
        DD v = Product(x, x) * t;
        double lo = FusedMultiplyAdd(1 + (x + v.Hi), r.Lo, v.Lo);
        return AddSmall(x, Sum(v.Hi, lo));
    }

    private readonly struct ExpReduction(DD r, int index, int exponent)
    {
        public readonly DD R = r;
        public readonly int Index = index, Exponent = exponent;
    }

    private static ExpReduction ReduceExp(DD x, bool base2)
    {
        double k = Nearest(x.Hi * (base2 ? 128 : LogInvLn2.Hi * 128));
        DD r;
        if (base2)
            r = new DD(x.Hi - k / 128, x.Lo) * LogLn2;
        else
        {
            // The first remainder is exact. Its magnitude is below 2^-8
            // and the grid spacing is at least 2^-61 when k != 0.
            double h = FusedMultiplyAdd(-k, LogLn2.Hi / 128, x.Hi);
            double l = FusedMultiplyAdd(-k, LogLn2.Lo / 128, x.Lo);
            r = Sum(h, l);
        }
        int i = (int)k & 127;
        return new(r, i, ((int)k - i) / 128);
    }

    // A separate scale keeps exp(|x|)/2 representable near sinh/cosh overflow.
    private static DD ExpKernel(DD x, int scale = 0, bool base2 = false, bool minusOne = false)
    {
        if (double.IsNaN(x.Hi))
            return new DD(x.Hi);
        if (x.Hi > (base2 ? 1028 : 714))
            return new DD(double.PositiveInfinity);
        if (x.Hi < (base2 ? -1080 : -750))
            return new DD(minusOne ? -1 : 0);

        ExpReduction z = ReduceExp(x, base2);
        DD tail = ExpSmall(z.R);
        if (minusOne && z.Index == 0 && z.Exponent == 0)
            return tail;
        DD a = ExpAnchor[z.Index];
        DD y = z.Index == 0 ? AddSmall(1, tail) : a + a * tail;
        y = ExpScale(y, scale + z.Exponent);
        return minusOne && y.Hi < double.PositiveInfinity ? y + new DD(-1) : y;
    }

    private static DD CompensatedExp(ExpReduction z, bool minusOne = false)
    {
        // The Taylor remainder beyond degree seven is less than 2^-82.
        double r = z.R.Hi;
        double p = FusedMultiplyAdd(r, 1.0 / 5040, 1.0 / 720);
        p = FusedMultiplyAdd(r, p, 1.0 / 120);
        p = FusedMultiplyAdd(r, p, 1.0 / 24);
        p = FusedMultiplyAdd(r, p, 1.0 / 6);
        p = FusedMultiplyAdd(r, p, 0.5);
        double w = r * r * p;
        w = FusedMultiplyAdd(1 + (r + w), z.R.Lo, w);
        if (minusOne && z.Index == 0 && z.Exponent == 0)
            return FastSum(r, w);

        DD a = ExpAnchor[z.Index];
        DD b = Product(a.Hi, r);
        DD c = FastSum(a.Hi, b.Hi);
        double l = FusedMultiplyAdd(a.Lo, r, (a.Lo + b.Lo) + c.Lo);
        DD u = FastSum(c.Hi, FusedMultiplyAdd(a.Hi, w, l));
        double scale = Pow2(z.Exponent);
        if (!minusOne)
            return new DD(u.Hi * scale, u.Lo * scale);
        DD v = Sum(u.Hi * scale, -1);
        return FastSum(v.Hi, v.Lo + u.Lo * scale);
    }

    private static double Exp64(double x, bool base2 = false, bool minusOne = false)
    {
        if (Math.Abs(x) < Pow2(-54))
            return minusOne ? x : 1;
        if (minusOne && x < -38)
            return -1;
        if (Math.Abs(x) <= (base2 ? 1024 : 710))
        {
            ExpReduction z = ReduceExp(new DD(x), base2);
            if (z.Exponent > -1022 && z.Exponent < 1024)
            {
                DD v = CompensatedExp(z, minusOne);
                // Subtracting one amplifies the polynomial error near zero.
                double guard = minusOne && Math.Abs(x) < 0.25 ? Pow2(-5) : Pow2(-10);
                if (!NearMidpoint(v, guard))
                    return v.Hi;
            }
        }
        return ExpKernel(new DD(x), 0, base2, minusOne).Hi;
    }

    // The fast binary32 path evaluates in binary64. Near a midpoint,
    // including for subnormals, use the full pair before narrowing.
    private static double ShortExp(double x, bool base2 = false, bool minusOne = false)
    {
        if (x > 160)
            return double.PositiveInfinity;
        if (x < -160)
            return minusOne ? -1 : 0;
        double k = Nearest(x * (base2 ? 128 : LogInvLn2.Hi * 128));
        double r = base2 ? (x - k / 128) * LogLn2.Hi
                         : FusedMultiplyAdd(-k, LogLn2.Hi / 128, x) - k * (LogLn2.Lo / 128);
        double p = FusedMultiplyAdd(r, 1.0 / 120, 1.0 / 24);
        p = FusedMultiplyAdd(r, p, 1.0 / 6);
        p = FusedMultiplyAdd(r, p, 0.5);
        double tail = FusedMultiplyAdd(r * r, p, r);
        int i = (int)k & 127;
        int e = ((int)k - i) / 128;
        double a = Pow2(e) * ExpAnchor[i].Hi;
        return FusedMultiplyAdd(a, tail, minusOne ? a - 1 : a);
    }

    private static float Exp32(float x, bool base2 = false, bool minusOne = false)
    {
        if (float.IsNaN(x))
            return x;
        if (Math.Abs(x) < Pow2(-25))
            return minusOne ? x : 1f;
        double y = ShortExp(x, base2, minusOne);
        if (LogMidpoint(y))
            return ToSingle(ExpKernel(new DD(x), 0, base2, minusOne));
        return (float)y;
    }

    public static double Exp(double x) => Exp64(x);
    public static double Exp2(double x) => Exp64(x, base2: true);
    public static double Expm1(double x) => Exp64(x, minusOne: true);
    public static float Exp(float x) => Exp32(x);
    public static float Exp2(float x) => Exp32(x, base2: true);
    public static float Expm1(float x) => Exp32(x, minusOne: true);
}
