// SPDX-License-Identifier: Apache-2.0
// C# port of data/math/cpu/inverse.h.

namespace Pbrt;

public static partial class CpuMath
{
    // After folding the angle, 0 <= a <= b. For s near a/b we have
    // atan(a/b) = atan(s) + atan((a-s*b)/(b+s*a)). The table includes
    // the quadrant offset. Rows 1 and 2 subtract the reduced angle.
    private static int AngleRow(double y, double x) => (y > Math.Abs(x) ? 2 : 0) + (x < 0 ? 1 : 0);
    private static int AngleIndex(double a, double b) => (int)Nearest(16 * (a / b));
    private static DD AngleCenter(int row, int k) => Quadrant[17 * row + k];

    // For |t| <= 1/32 the terms beyond t^23 have magnitude < |t| * 2^-124.
    // The correction accounts for the low part of a square root in asin/acos.
    private static DD PreciseAngle(double a, double b, int row, int k, double correction)
    {
        double s = k / 16.0;
        DD num = new DD(a) + Product(-s, b);
        DD den = new DD(b) + Product(s, a);
        DD t = num / den;
        if (row == 1 || row == 2)
            t = -t;
        DD z = t * t, p = AtanCoeff[10];
        for (int i = 9; i >= 0; --i)
            p = AtanCoeff[i] + z * p;
        DD r = t + (z * t) * p;
        return AngleCenter(row, k) + (r + new DD(correction));
    }

    // Binary32 inputs divide without overflow or underflow in binary64.
    // Only a narrow band around a midpoint needs the compensated path.
    private static bool AmbiguousAngle(double angle) =>
        angle < Pow2(-126) || NearFloatMidpoint(angle, 256);

    private static double SmallAngle(double a, double b, int row, int k)
    {
        double s = k / 16.0;
        double t = FusedMultiplyAdd(-s, b, a) / FusedMultiplyAdd(s, a, b);
        double z = t * t;
        double p = FusedMultiplyAdd(z, 1.0 / 9, -1.0 / 7);
        p = FusedMultiplyAdd(z, p, 1.0 / 5);
        p = FusedMultiplyAdd(z, p, -1.0 / 3);
        double r = FusedMultiplyAdd(z * t, p, t);
        return AngleCenter(row, k).Hi + (row == 1 || row == 2 ? -r : r);
    }

    // Very rare ties need more precision than two doubles provide. Determine
    // the side of a midpoint m from y*cos(m)-x*sin(m), y-sin(m) or cos(m)-x,
    // using four-component arithmetic through degree 72 (tail < 2^-228).
    [InlineArray(4)]
    private struct AngleSum
    {
        private double _first;
    }

    private static void Accumulate(ref AngleSum a, int first, double x)
    {
        for (int i = first; i < 4; ++i)
        {
            DD s = Sum(a[i], x);
            a[i] = s.Hi;
            x = s.Lo;
        }
    }

    // Horner step for the factorial series, multiplying by m/n. Propagate
    // product and division residuals to the remaining components.
    private static AngleSum AngleStep(AngleSum a, DD m, int n)
    {
        AngleSum z = default;
        for (int i = 0; i < 4; ++i)
        {
            DD p = Product(a[i], m.Hi), q = Product(a[i], m.Lo);
            Accumulate(ref z, 0, p.Hi);
            Accumulate(ref z, 1, p.Lo);
            Accumulate(ref z, 1, q.Hi);
            Accumulate(ref z, 2, q.Lo);
        }
        for (int i = 0; i < 4; ++i)
        {
            double v = z[i];
            z[i] = v / n;
            Accumulate(ref z, i + 1, FusedMultiplyAdd(-z[i], n, v));
        }
        return z;
    }

    private enum AngleKind { Atan, Asin, Acos }

    private static double AngleTie(DD angle, double a, double b, int row, AngleKind kind)
    {
        double other = FromBits(angle.Lo > 0 ? Bits(angle.Hi) + 1 : Bits(angle.Hi) - 1);
        double low = angle.Lo > 0 ? angle.Hi : other;
        double high = angle.Lo > 0 ? other : angle.Hi;
        DD mid = new(low, (high - low) * 0.5);
        double x = row >= 2 ? a : b, y = row >= 2 ? b : a;
        if ((row & 1) != 0)
            x = -x;
        double c = kind == AngleKind.Atan ? y : (kind == AngleKind.Acos ? 1 : 0);
        double s = kind == AngleKind.Atan ? -x : (kind == AngleKind.Asin ? -1 : 0);
        ReadOnlySpan<double> coeff = [c, s, -c, -s];
        AngleSum result = default;
        for (int n = 72; n >= 1; --n)
        {
            Accumulate(ref result, 0, coeff[n & 3]);
            result = AngleStep(result, mid, n);
        }
        Accumulate(ref result, 0, kind == AngleKind.Asin ? y : c);
        if (kind == AngleKind.Acos)
            Accumulate(ref result, 0, -x);
        double v = result[0] + result[1] + result[2] + result[3];
        return v > 0 ? high : low;
    }

    // Cancellation in a-s*b makes the numerator exact. Carry the low
    // part of b+s*a and the division residual through the final rounding.
    private static double Angle64(double a, double b, int row, double correction, AngleKind kind)
    {
        int k = AngleIndex(a, b);
        double s = k / 16.0;
        double num = FusedMultiplyAdd(-s, b, a), den = FusedMultiplyAdd(s, a, b);
        double dl = FusedMultiplyAdd(s, a, b - den);
        double t = num / den;
        double residual = FusedMultiplyAdd(-t, den, num) - t * dl;
        double z = t * t;
        double p = FusedMultiplyAdd(z, 1.0 / 13, -1.0 / 11);
        p = FusedMultiplyAdd(z, p, 1.0 / 9);
        p = FusedMultiplyAdd(z, p, -1.0 / 7);
        p = FusedMultiplyAdd(z, p, 1.0 / 5);
        p = FusedMultiplyAdd(z, p, -1.0 / 3);
        double tail = FusedMultiplyAdd(z * t, p, residual / (den * (1 + z)));
        if (row == 1 || row == 2)
        {
            t = -t;
            tail = -tail;
        }
        DD center = AngleCenter(row, k);
        DD sum = FastSum(center.Hi, t);
        double lo = sum.Lo + ((center.Lo + correction) + tail);

        // Enlarge the residual to catch results within 1/128 ulp of a tie.
        DD result = FastSum(sum.Hi, lo);
        if (result.Hi + 1.015625 * result.Lo == result.Hi)
            return result.Hi;
        result = PreciseAngle(a, b, row, k, correction);
        if (result.Hi + (1 + Pow2(-42)) * result.Lo != result.Hi)
            return AngleTie(result, a, b, row, kind);
        return result.Hi;
    }

    // At an exact subnormal midpoint atan(q) is strictly smaller than q.
    // Recover that tie from a scaled quotient and an exact FMA.
    private static double TinyRatio(double a, double b, int row)
    {
        if (row != 0)
            return AngleCenter(row, 0).Hi;
        double q = a / b;
        if (q > 0 && q <= Pow2(-1022))
        {
            double scaled = a * Pow2(100), r = scaled / b;
            if (q * Pow2(100) - r == Pow2(-975) && FusedMultiplyAdd(-r, b, scaled) == 0)
                q = FromBits(Bits(q) - 1);
        }
        return q;
    }

    public static double Atan2(double y, double x)
    {
        double ay = Math.Abs(y), ax = Math.Abs(x);
        if (double.IsNaN(x) || double.IsNaN(y))
            return NaN;
        if (ay == 0)
            return double.IsNegative(x) ? Math.CopySign(Math.PI, y) : y;
        if (ax == 0 || (double.IsInfinity(ay) && double.IsFinite(ax)))
            return Math.CopySign(Math.PI / 2, y);
        if (double.IsInfinity(ax))
        {
            double v = double.IsInfinity(ay) ? (x < 0 ? 3 * Math.PI / 4 : Math.PI / 4)
                                             : (x < 0 ? Math.PI : 0);
            return Math.CopySign(v, y);
        }

        int row = AngleRow(ay, x);
        double a = row >= 2 ? ax : ay, b = row >= 2 ? ay : ax;
        if (b < Pow2(-500))
        {
            a *= Pow2(600);
            b *= Pow2(600);
        }
        else if (b > Pow2(500))
        {
            if (a < b * Pow2(-60))
                return Math.CopySign(TinyRatio(a, b, row), y);
            a *= Pow2(-600);
            b *= Pow2(-600);
        }
        if (a < b * Pow2(-60))
            return Math.CopySign(TinyRatio(a, b, row), y);
        return Math.CopySign(Angle64(a, b, row, 0, AngleKind.Atan), y);
    }

    public static float Atan2(float y, float x)
    {
        double ay = Math.Abs(y), ax = Math.Abs(x);
        if (ay == 0 || ax == 0 || !double.IsFinite(ay) || !double.IsFinite(ax))
            return (float)Atan2((double)y, x);
        int row = AngleRow(ay, x);
        double a = row >= 2 ? ax : ay, b = row >= 2 ? ay : ax;
        int k = AngleIndex(a, b);
        double angle = SmallAngle(a, b, row, k);
        if (AmbiguousAngle(angle))
            angle = ToSingle(PreciseAngle(a, b, row, k, 0));
        return (float)Math.CopySign(angle, y);
    }

    public static double Atan(double x) => Math.Abs(x) < Pow2(-27) ? x : Atan2(x, 1);
    public static float Atan(float x) => Math.Abs(x) < Pow2(-13) ? x : Atan2(x, 1f);

    // Recover the low part of sqrt(1-x*x) from the unit-circle residual.
    // Multiplying it by +/-x yields the angular correction.
    private static double RootCorrection(double x, double z, double s)
    {
        double u = 1 - z;
        double zl = FusedMultiplyAdd(-x, x, u) + ((1 - u) - z);
        return x * ((FusedMultiplyAdd(-s, s, z) + zl) / (2 * s));
    }

    private static double InverseChord(double x, bool cosine)
    {
        double a = Math.Abs(x);
        if (!(a <= 1))
            return NaN;
        if (a == 1)
            return cosine ? (x < 0 ? Math.PI : 0) : Math.CopySign(Math.PI / 2, x);
        if (!cosine && a < Pow2(-27))
            return x;
        if (cosine && a < Pow2(-58))
            return Math.PI / 2;

        double z = FusedMultiplyAdd(-a, a, 1), s = Math.Sqrt(z);
        double corr = RootCorrection(a, z, s);
        int row = cosine ? AngleRow(s, x) : AngleRow(a, s);
        double angle = Angle64(Math.Min(a, s), Math.Max(a, s), row,
                               cosine ? Math.CopySign(1, x) * corr : -corr,
                               cosine ? AngleKind.Acos : AngleKind.Asin);
        return cosine ? angle : Math.CopySign(angle, x);
    }

    // Degree 11 in z = t^2. The Chebyshev interpolation remainder is
    // below 2^-48 on [0, 1/4]. Allow 256 binary64 ulps around a midpoint.
    private static double ChordPolynomial(double z)
    {
        ReadOnlySpan<double> p = ChordFast;
        double z2 = z * z, z4 = z2 * z2;
        double a = FusedMultiplyAdd(z2, FusedMultiplyAdd(z, p[3], p[2]), FusedMultiplyAdd(z, p[1], p[0]));
        double b = FusedMultiplyAdd(z2, FusedMultiplyAdd(z, p[7], p[6]), FusedMultiplyAdd(z, p[5], p[4]));
        double c = FusedMultiplyAdd(z2, FusedMultiplyAdd(z, p[11], p[10]), FusedMultiplyAdd(z, p[9], p[8]));
        return FusedMultiplyAdd(z4, FusedMultiplyAdd(z4, c, b), a);
    }

    private static float InverseChord(float x, bool cosine)
    {
        double a = Math.Abs(x);
        if (!(a < 1) || a == 0)
            return (float)InverseChord((double)x, cosine);
        // For a > 1/2 use acos(a) = 2 asin(sqrt((1-a)/2)).
        bool reflect = a > 0.5;
        double z = reflect ? (1 - a) * 0.5 : a * a;
        double t = reflect ? Math.Sqrt(z) : a;
        double r = t * ChordPolynomial(z);
        double angle;
        if (cosine)
            angle = reflect ? (x < 0 ? Math.PI - 2 * r : 2 * r)
                            : Math.PI / 2 - Math.CopySign(r, x);
        else
            angle = reflect ? Math.PI / 2 - 2 * r : r;

        if (AmbiguousAngle(angle))
        {
            z = FusedMultiplyAdd(-a, a, 1);
            double s = Math.Sqrt(z);
            int row = cosine ? AngleRow(s, x) : AngleRow(a, s);
            double u = Math.Min(a, s), v = Math.Max(a, s);
            double corr = RootCorrection(a, z, s);
            double delta = cosine ? Math.CopySign(1, x) * corr : -corr;
            angle = ToSingle(PreciseAngle(u, v, row, AngleIndex(u, v), delta));
        }
        return (float)(cosine ? angle : Math.CopySign(angle, x));
    }

    public static double Asin(double x) => InverseChord(x, cosine: false);
    public static double Acos(double x) => InverseChord(x, cosine: true);
    public static float Asin(float x) => InverseChord(x, cosine: false);
    public static float Acos(float x) => InverseChord(x, cosine: true);
}
