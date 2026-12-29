// SPDX-License-Identifier: Apache-2.0
// C# port of powers and cube roots in data/math/cpu/logexp.h.

namespace Pbrt;

public static partial class CpuMath
{
    private static (double Mantissa, int Exponent) PositiveParts(double x)
    {
        int e = -1023;
        if (x < Pow2(-1022))
        {
            x *= Pow2(54);
            e -= 54;
        }
        ulong bits = Bits(x);
        return (FromBits((bits & FractionMask) | 0x3ff0000000000000), e + (int)(bits >> 52));
    }

    private static DD IntegerPower(double m, int e, int n)
    {
        // Keep the exponent separate so the product and residual stay in
        // the normal range even when the final answer is subnormal.
        DD a = new(m), p = new(1);
        int k = Math.Abs(n);
        while (k != 0)
        {
            if ((k & 1) != 0)
                p *= a;
            k >>= 1;
            if (k != 0)
                a *= a;
        }
        if (n < 0)
            p = new DD(1) / p;
        int j = (int)(Bits(p.Hi) >> 52) - 1023;
        double f = Pow2(-j);
        return ExpScale(new DD(p.Hi * f, p.Lo * f), n * e + j);
    }

    private static DD PositivePower(double x, double y)
    {
        if (x == 1 || Math.Abs(y) < Pow2(-65))
            return new DD(1);
        if (Math.Abs(y) >= Pow2(63))
            return new DD((x > 1) == (y > 0) ? double.PositiveInfinity : 0);
        var (m, e) = PositiveParts(x);
        if (m == 1)
            return ExpKernel(Product(y, e), base2: true);

        // Preserve exact halfway results. A nontrivial odd significand
        // raised to 64 exceeds 54 bits. For a dyadic exponent, first
        // remove any exact square roots.
        if (Math.Abs(y) <= 64 && (int)(32 * y) == 32 * y)
        {
            double n = y, rootM = m;
            int rootE = e;
            while ((int)n != n)
            {
                if (rootE % 2 != 0)
                {
                    rootM *= 2;
                    rootE -= 1;
                }
                double root = Math.Sqrt(rootM);
                if (FusedMultiplyAdd(root, root, -rootM) != 0)
                    break;
                rootM = root;
                rootE /= 2;
                n *= 2;
            }
            if ((int)n == n && Math.Abs(n) <= 64)
                return IntegerPower(rootM, rootE, (int)n);
        }

        // Near 2^e with integral e*y, the linear term alone can land on
        // a midpoint. Keep the quadratic correction by working near one.
        if (m > 1.5)
        {
            m *= 0.5;
            ++e;
        }
        double scale = y * e;
        if (Math.Abs(m - 1) < Pow2(-16) && Math.Abs(scale) < 1100 && scale == (int)scale &&
            FusedMultiplyAdd(y, e, -scale) == 0)
            return ExpKernel(LogSmall(m - 1) * y, (int)scale);
        return ExpKernel(LogPositive(x) * y);
    }

    private static DD FullPower(double x, double y)
    {
        if (y == 0 || x == 1)
            return new DD(1);
        if (double.IsNaN(x) || double.IsNaN(y))
            return new DD(NaN);
        if (y == 1)
            return new DD(x);
        if (y == 2)
            return new DD(x * x);
        if (y == 0.5 && x > 0)
            return new DD(Math.Sqrt(x));
        double a = Math.Abs(x), b = Math.Abs(y);
        if (double.IsInfinity(b))
        {
            if (a == 1)
                return new DD(1);
            return new DD((a > 1) == (y > 0) ? double.PositiveInfinity : 0);
        }
        bool odd = false;
        if (double.IsNegative(x) && b < Pow2(53))
        {
            ulong n = (ulong)b;
            if (b != (double)n)
            {
                if (a != 0 && double.IsFinite(a))
                    return new DD(NaN);
            }
            else
                odd = (n & 1) != 0;
        }
        if (a == 0 || double.IsInfinity(a))
        {
            double m = (a == 0) == (y > 0) ? 0 : double.PositiveInfinity;
            return new DD(odd ? -m : m);
        }
        DD v = PositivePower(a, y);
        return odd ? -v : v;
    }

    public static double Pow(double x, double y)
    {
        if (x > 0 && x != 1 && double.IsFinite(x) && Math.Abs(y) <= 4096)
        {
            if (y == 0)
                return 1;
            if (y == 1)
                return x;
            if (y == 2)
                return x * x;
            if (y == 0.5)
                return Math.Sqrt(x);
            if (y == -1)
                return 1 / x;
            DD t = CompensatedLog(ReduceLog(x)) * y;
            if (Math.Abs(t.Hi) < 700)
            {
                DD v = CompensatedExp(ReduceExp(t, base2: false));
                // The exponent amplifies any error in the logarithm.
                double guard = Pow2(-10) + Math.Abs(y) * Pow2(-17);
                if (!NearMidpoint(v, guard))
                    return v.Hi;
            }
        }
        return FullPower(x, y).Hi;
    }

    public static float Pow(float x, float y)
    {
        if (x > 0 && float.IsFinite(x) && float.IsFinite(y))
        {
            if (x == 1 || y == 0)
                return 1;
            if (y == 1)
                return x;
            if (y == 2)
                return x * x;
            if (y == 0.5f)
                return (float)Math.Sqrt(x);
            double z = ShortExp(ShortLog(x) * y);
            if (!LogMidpoint(z))
                return (float)z;
        }
        return ToSingle(FullPower(x, y));
    }

    private static DD CubeRoot(double x)
    {
        if (x == 0 || !double.IsFinite(x))
            return new DD(x);
        var (mantissa, exponent) = PositiveParts(Math.Abs(x));
        int e = (exponent >= 0 ? exponent : exponent - 2) / 3;
        double m = mantissa * (1 << (exponent - 3 * e));

        // Start on the chord through [1, 8] and take three cubic iterations.
        // Use both parts of y^2 in the final Newton residual.
        double y = 1 + (m - 1) / 7;
        for (int i = 0; i < 3; ++i)
        {
            double t = y * y * y;
            y += y * (m - t) / (2 * t + m);
        }
        DD sq = Product(y, y);
        double r = FusedMultiplyAdd(-y, sq.Hi, m) - y * sq.Lo;
        DD v = ExpScale(FastSum(y, r / (3 * sq.Hi)), e);
        return x < 0 ? -v : v;
    }

    public static double Cbrt(double x) => CubeRoot(x).Hi;
    public static float Cbrt(float x) => ToSingle(CubeRoot(x));
}
