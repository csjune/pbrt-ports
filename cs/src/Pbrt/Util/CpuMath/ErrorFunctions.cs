// SPDX-License-Identifier: Apache-2.0
// C# port of data/math/cpu/erf_atanh.h.

namespace Pbrt;

public static partial class CpuMath
{
    // Only the low-degree terms of each series require compensation.
    private static double PlainPolynomial(double x, ReadOnlySpan<DD> c)
    {
        double p = c[^1].Hi;
        for (int i = c.Length - 2; i >= 0; --i)
            p = p * x + c[i].Hi;
        return p;
    }

    private static DD ErfPolynomial(DD x, ReadOnlySpan<DD> c, int degree, int cutoff)
    {
        double t = PlainPolynomial(x.Hi, c.Slice(cutoff, degree - cutoff + 1));
        DD p = new(t);
        for (int i = cutoff - 1; i >= 0; --i)
        {
            DD m = Product(x.Hi, p.Hi);
            double residue = (m.Lo + p.Lo * x.Hi) + (p.Hi * x.Lo + c[i].Lo);
            // |c[i]| >= |m| for all four series on their reduced domains.
            DD sum = FastSum(c[i].Hi, m.Hi);
            p = new DD(sum.Hi, sum.Lo + residue);
        }
        return FastSum(p.Hi, p.Lo);
    }

    // Rescale without double rounding. The residual breaks any tie when
    // the high component becomes subnormal.
    private static DD ErfRescale(DD a, int power)
    {
        ulong bits = Bits(a.Hi);
        int exponent = (int)(bits >> 52) + power;
        ulong fraction = bits & FractionMask;
        if (exponent > 0)
        {
            // Below 2^-153 we already have the full series. A binary32
            // result rounds to zero, so avoid underflow in the low term.
            double lo = exponent >= 870 ? ScaleB(a.Lo, power) : 0;
            return new DD(FromBits(((ulong)exponent << 52) | fraction), lo);
        }
        int shift = 1 - exponent;
        if (shift > 53)
            return default;
        ulong significand = (1UL << 52) | fraction;
        ulong half = 1UL << (shift - 1);
        ulong remainder = significand & (2 * half - 1);
        ulong result = significand >> shift;
        if (remainder > half ||
            (remainder == half && (a.Lo > 0 || (a.Lo == 0 && (result & 1) != 0))))
            ++result;
        return new DD(FromBits(result));
    }

    // Select the midpoint of the lower or upper half of the binade.
    private static double TailCenter(int i) =>
        FromBits(((ulong)(1023 + (i >> 1)) << 52) | ((ulong)(1 + 2 * (i & 1)) << 50));

    private static ReadOnlySpan<DD> TailCoefficients(int i) => ErfTailCoeff.Slice(i * 49, 49);

    // For 1 <= x < 28, expand exp(x*x) erfc(x) about c. Since |x-c|/c
    // is at most 1/5, terms beyond degree 48 contribute < 2^-112 / c.
    private static DD ErfTail(double x, bool quick)
    {
        int i = (int)(Bits(x) >> 51) - 2 * 1023;
        DD scaled = ErfPolynomial(new DD(x - TailCenter(i)), TailCoefficients(i),
                                  quick ? 31 : 48, quick ? 9 : 25);

        // Keep -x*x = -k*ln(2) + r in two parts. Use degree 24 on the
        // wider precision pass and for extremely small results.
        DD square = Product(x, x);
        int k = (int)(square.Hi / ErfLn2.Hi + 0.5);
        DD r = ErfLn2 * k - square;
        DD e = ErfPolynomial(r, ErfExpCoeff, quick ? 17 : 24, quick ? 7 : 14);
        return ErfRescale(scaled * e, -k);
    }

    private static DD FromErfTail(double x, bool complement, DD tail)
    {
        if (complement)
            return x < 0 ? new DD(2) - tail : tail;
        DD y = new DD(1) - tail;
        return x < 0 ? -y : y;
    }

    private static DD ErfCore(double x, bool complement, bool quick)
    {
        double a = Math.Abs(x);
        if (double.IsNaN(x))
            return new DD(x + x);
        if (a == 0)
            return new DD(complement ? 1 : x);
        if (a < 1)
        {
            DD y;
            if (a < Pow2(-60))
            {
                // Scale before multiplying so even the smallest input retains
                // its residue. The relative cubic correction is below 2^-120.
                y = ErfRescale(ErfCoeff[0] * (a * Pow2(128)), -128);
            }
            else
            {
                // Integrate the series for exp(-t*t) between 0 and a.
                // The quick pass uses this series only below 1/8.
                int degree = quick ? 10 : (a <= 0.25 ? 15 : (a <= 0.5 ? 21 : 30));
                int cutoff = quick ? 4 : (a <= 0.25 ? 9 : (a <= 0.5 ? 12 : 18));
                y = ErfPolynomial(Product(a, a), ErfCoeff, degree, cutoff) * a;
            }
            if (x < 0)
                y = -y;
            return complement ? new DD(1) - y : y;
        }
        if (a >= 6 && (!complement || x < 0))
            return new DD(complement ? 2 : Math.CopySign(1, x));
        if (a >= 28)
            return default;
        return FromErfTail(x, complement, ErfTail(a, quick && a < 10));
    }

    // Round log2((1+a)/(1-a)) to an integer by comparing the normalized
    // significand to sqrt(2). A tie can use either index.
    private static int AtanhIndex(double a)
    {
        ulong ratio = Bits((1 + a) / (1 - a));
        int k = (int)(ratio >> 52) - 1023;
        return k + ((ratio & FractionMask) >= 0x6a09e667f3bcd ? 1 : 0);
    }

    private static DD AtanhCore(double x, bool quick)
    {
        double a = Math.Abs(x);
        if (double.IsNaN(x))
            return new DD(x + x);
        if (a > 1)
            return new DD(NaN);
        if (a == 1)
            return new DD(Math.CopySign(double.PositiveInfinity, x));
        if (a < Pow2(-27))
            return new DD(x);

        // (1+a)/(1-a) = 2^k (1+s)/(1-s). Choosing the nearest power of
        // two in log space bounds |s| by 3-2*sqrt(2), up to index rounding.
        DD s = new(a);
        int k = 0;
        if (a > 0.17)
        {
            k = AtanhIndex(a);
            DD p = Sum(1, a), q = Sum(1, -a) * Pow2(k);
            s = (p - q) / (p + q);
        }
        DD poly = ErfPolynomial(s * s, ErfAtanhCoeff, quick ? 13 : 20, quick ? 3 : 10);
        DD y = s * poly + ErfLn2 * (0.5 * k);
        return x < 0 ? -y : y;
    }

    // Taylor series for erfc at midpoints on [1/8, 3). The first five
    // coefficients use pairs. The remaining 12 contribute < 2^-19 relative
    // to either result and need only one double each.
    private static DD ErfWindow(double x, bool complement)
    {
        double a = Math.Abs(x);
        int i = (int)(a * 16);
        double d = a - (i + 0.5) / 16;
        ReadOnlySpan<double> row = ErfWindows.Slice((i - 2) * 22, 22);
        ReadOnlySpan<DD> low = Pairs(row[..10]);
        ReadOnlySpan<double> high = row[10..];
        double d2 = d * d;
        double even = high[10], odd = high[11];
        for (int j = 8; j >= 0; j -= 2)
        {
            even = even * d2 + high[j];
            odd = odd * d2 + high[j + 1];
        }
        DD poly = new(even + d * odd);
        for (int j = 4; j >= 0; --j)
        {
            DD t = Product(poly.Hi, d);
            double rem = (poly.Lo * d + t.Lo) + low[j].Lo;
            DD sum = Sum(low[j].Hi, t.Hi);
            poly = new DD(sum.Hi, sum.Lo + rem);
        }
        return FromErfTail(x, complement, FastSum(poly.Hi, poly.Lo));
    }

    private static bool ErfDoubt(DD y) => y.Lo != 0 && NearMidpoint(y, 0.001);

    private static double Erf64(double x, bool complement)
    {
        double a = Math.Abs(x);
        DD y = a >= 0.125 && a < 3 ? ErfWindow(x, complement) : ErfCore(x, complement, quick: true);
        return ErfDoubt(y) ? ErfCore(x, complement, quick: false).Hi : y.Hi;
    }

    // atanh(a) = atanh(c) + atanh((a-c)/(1-ac)). Pick c from the
    // binade of 1-a so a-c is exact and |(a-c)/(1-ac)| <= 1/32.
    public static double Atanh(double x)
    {
        double a = Math.Abs(x);
        DD y;
        if (a >= 0.125 && a < 0.984375)
        {
            ulong u = Bits(1 - a);
            int i = 1023 * 16 - 1 - (int)(u >> 48);
            double c = 1 - FromBits((u & 0xffff000000000000) | 0x0000800000000000);
            DD product = Product(a, c);
            DD den = Sum(1, -product.Hi);
            DD s = new DD(a - c) / new DD(den.Hi, den.Lo - product.Lo);
            double z = s.Hi * s.Hi;
            double correction = s.Hi * z * PlainPolynomial(z, ErfAtanhCoeff.Slice(1, 6));
            DD center = ErfAtanhCenters[i];
            DD t = FastSum(center.Hi, s.Hi);
            y = FastSum(t.Hi, (t.Lo + center.Lo) + (s.Lo + correction));
            if (x < 0)
                y = -y;
        }
        else
            y = AtanhCore(x, quick: true);
        return ErfDoubt(y) ? AtanhCore(x, quick: false).Hi : y.Hi;
    }

    // For binary32 use shorter series in binary64. When the error window
    // straddles a binary32 midpoint, narrow the full pair once.
    private static float Erf32(float x, bool complement)
    {
        double a = Math.Abs(x), y;
        if (a < 1)
        {
            y = x * PlainPolynomial(a * a, ErfCoeff[..17]);
            if (complement)
                y = 1 - y;
        }
        else if (a < 11)
        {
            if (a >= 4 && (!complement || x < 0))
                return complement ? 2f : (x < 0 ? -1f : 1f);
            int i = (int)(Bits(a) >> 51) - 2 * 1023;
            int k = (int)(a * a / ErfLn2.Hi + 0.5);
            double rem = k * ErfLn2.Hi - a * a;
            double scaled = PlainPolynomial(a - TailCenter(i), TailCoefficients(i)[..21]);
            double tail = scaled * PlainPolynomial(rem, ErfExpCoeff[..13]) * Pow2(-k);
            y = complement ? (x < 0 ? 2 - tail : tail) : Math.CopySign(1 - tail, x);
        }
        else
            return ToSingle(ErfCore(x, complement, quick: false));
        double err = y * Pow2(-41);
        float lo = (float)(y - err), hi = (float)(y + err);
        return lo == hi ? lo : ToSingle(ErfCore(x, complement, quick: false));
    }

    public static float Atanh(float x)
    {
        double a = Math.Abs(x);
        if (!(a < 1))
            return ToSingle(AtanhCore(x, quick: false));
        if (a < Pow2(-13))
            return x;
        double s = a;
        int k = 0;
        if (a > 0.17)
        {
            k = AtanhIndex(a);
            double p = 1 + a, q = (1 - a) * Pow2(k);
            s = (p - q) / (p + q);
        }
        double y = s * PlainPolynomial(s * s, ErfAtanhCoeff[..11]) + 0.5 * k * ErfLn2.Hi;
        double err = y * Pow2(-44);
        float lo = (float)(y - err), hi = (float)(y + err);
        return lo == hi ? (x < 0 ? -lo : lo) : ToSingle(AtanhCore(x, quick: false));
    }

    public static double Erf(double x) => Erf64(x, complement: false);
    public static double Erfc(double x) => Erf64(x, complement: true);
    public static float Erf(float x) => x == 0 ? x : Erf32(x, complement: false);
    public static float Erfc(float x) => Erf32(x, complement: true);
}
