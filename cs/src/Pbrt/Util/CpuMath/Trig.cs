// SPDX-License-Identifier: Apache-2.0
// C# port of data/math/cpu/trig.h.

namespace Pbrt;

public static partial class CpuMath
{
    private const double TwoDivPi = 0.6366197723675814;

    private static uint TrigWord(ReadOnlySpan<uint> words, int bit)
    {
        int i = bit >> 5;
        ulong pair = words[i] | ((ulong)words[i + 1] << 32);
        return (uint)(pair >> (bit & 31));
    }

    // Payne-Hanek reduction for large x and values close to multiples of pi/2.
    // Multiplying the 53-bit significand by floor(2^1280 * 2/pi) retains the
    // quadrant and 192 fractional bits even at double.MaxValue.
    private static DD ReduceLarge(double x, out int quadrant)
    {
        ulong u = Bits(x);
        int exponent = (int)(u >> 52) - 1023;
        ulong m = (u & FractionMask) | (1UL << 52);
        Span<uint> words = stackalloc uint[43];
        words.Clear();
        for (int j = 0; j < 2; ++j)
        {
            ulong carry = 0, limb = (uint)(m >> (32 * j));
            for (int i = 0; i < 40; ++i)
            {
                ulong t = limb * TwoOverPi[i] + words[i + j] + carry;
                words[i + j] = (uint)t;
                carry = t >> 32;
            }
            words[40 + j] = (uint)carry;
        }
        int point = 1280 + 52 - exponent;
        uint up = TrigWord(words, point - 32) >> 31;
        quadrant = (int)((TrigWord(words, point) + up) & 3);

        // Complement before conversion to retain the leading significant
        // digits of a fraction just below one.
        DD r = default;
        for (int i = 6; i > 0; --i)
        {
            uint z = TrigWord(words, point - 32 * i);
            r += new DD(up != 0 ? ~z : z);
            r = new DD(r.Hi * Pow2(-32), r.Lo * Pow2(-32));
        }
        return (up != 0 ? -r : r) * HalfPi;
    }

    private static DD ReducePhase(double x, out int quadrant)
    {
        if (x <= Math.PI / 4)
        {
            quadrant = 0;
            return new DD(x);
        }
        if (x >= Pow2(18))
            return ReduceLarge(x, out quadrant);

        // The first two products and the first subtraction are exact.
        double k = Nearest(x * TwoDivPi);
        quadrant = (int)k & 3;
        DD r = Sum(x - k * SplitPi[0], -k * SplitPi[1]);
        if (Math.Abs(r.Hi) < Pow2(-15))
            return ReduceLarge(x, out quadrant);
        return FastSum(r.Hi, r.Lo - k * SplitPi[2]);
    }

    private static (DD Sin, DD Cos) Rotate(DD s, DD c, int q)
    {
        if ((q & 1) != 0)
            (s, c) = (c, -s);
        return (q & 2) != 0 ? (-s, -c) : (s, c);
    }

    private static (DD Sin, DD Cos) PhaseAt(int k)
    {
        int i = Math.Abs(k) * 2;
        return (k < 0 ? -Phases[i] : Phases[i], Phases[i + 1]);
    }

    // Rotate the nearest tabulated phase by h, |h| <= 1/256. The sine
    // and cosine tails start at h^3 and h^2 respectively.
    private static (DD Sin, DD Cos) Phase64(double x)
    {
        DD a = ReducePhase(x, out int q);
        int k = (int)Nearest(a.Hi * 128);
        var (s, c) = PhaseAt(k);
        double h = a.Hi - k / 128.0, z = h * h;
        double ds = SinCoeff[3].Hi, dc = CosCoeff[3].Hi;
        for (int i = 2; i >= 0; --i)
        {
            ds = SinCoeff[i].Hi + z * ds;
            dc = CosCoeff[i].Hi + z * dc;
        }
        ds = (h * z) * ds + (a.Lo - (0.5 * z) * a.Lo);
        dc = z * dc - a.Lo * h;

        DD u = Product(c.Hi, h), v = Product(-s.Hi, h);
        DD sn = Sum(s.Hi, u.Hi), cs = Sum(c.Hi, v.Hi);
        double se = (s.Lo + u.Lo) + (c.Lo * h + (c.Hi * ds + s.Hi * dc));
        double ce = (c.Lo + v.Lo) + (-s.Lo * h + (c.Hi * dc - s.Hi * ds));
        return Rotate(FastSum(sn.Hi, sn.Lo + se), FastSum(cs.Hi, cs.Lo + ce), q);
    }

    // Reevaluate near a midpoint, retaining both parts of the series tails.
    private static (DD Sin, DD Cos) PrecisePhase(double x)
    {
        int q = 0;
        DD a = x <= Math.PI / 4 ? new DD(x) : ReduceLarge(x, out q);
        int k = (int)Nearest(a.Hi * 128);
        var (s, c) = PhaseAt(k);
        DD h = Sum(a.Hi - k / 128.0, a.Lo), z = h * h;
        DD ds = SinCoeff[5], dc = CosCoeff[5];
        for (int i = 4; i >= 0; --i)
        {
            ds = SinCoeff[i] + ds * z;
            dc = CosCoeff[i] + dc * z;
        }
        ds = h + h * (z * ds);
        dc = z * dc;
        return Rotate(s + (c * ds + s * dc), c + (s * -ds + c * dc), q);
    }

    private static (double Sin, double Cos) Phase32(double x)
    {
        int q;
        double r;
        if (x < Pow2(18))
        {
            double k = Nearest(x * TwoDivPi);
            q = (int)k & 3;
            r = FusedMultiplyAdd(-k, HalfPi.Hi, x);
            r = FusedMultiplyAdd(-k, HalfPi.Lo, r);
        }
        else
            r = ReduceLarge(x, out q).Hi;

        int i = (int)Nearest(r * 128);
        var (s, c) = PhaseAt(i);
        double h = r - i / 128.0, z = h * h;
        double ds = h + (h * z) * (SinCoeff[0].Hi + z * SinCoeff[1].Hi);
        double dc = z * (CosCoeff[0].Hi + z * (CosCoeff[1].Hi + z * CosCoeff[2].Hi));
        double sn = s.Hi + (c.Hi * ds + s.Hi * dc);
        double cs = c.Hi + (c.Hi * dc - s.Hi * ds);
        if ((q & 1) != 0)
            (sn, cs) = (cs, -sn);
        return (q & 2) != 0 ? (-sn, -cs) : (sn, cs);
    }

    // A binary32 midpoint ends with bits 100...0 in the low 29 places of
    // the binary64 significand. Recompute a narrow window before narrowing.
    private static bool NearFloatMidpoint(double y, uint radius)
    {
        uint bits = (uint)Bits(y) & 0x1fffffff;
        return bits - (0x10000000u - radius) <= 2 * radius;
    }

    public static (double Sin, double Cos) SinCos(double x)
    {
        double a = Math.Abs(x);
        if (!double.IsFinite(a))
            return (NaN, NaN);
        if (a < Pow2(-27))
            return (x, 1);
        var (s, c) = Phase64(a);
        bool refineSin = NearMidpoint(s, Pow2(-9)), refineCos = NearMidpoint(c, Pow2(-9));
        if (refineSin || refineCos)
        {
            var precise = PrecisePhase(a);
            if (refineSin)
                s = precise.Sin;
            if (refineCos)
                c = precise.Cos;
        }
        return (x < 0 ? -s.Hi : s.Hi, c.Hi);
    }

    public static (float Sin, float Cos) SinCos(float x)
    {
        double a = Math.Abs(x);
        if (!double.IsFinite(a))
            return ((float)NaN, (float)NaN);
        if (a < Pow2(-13))
            return (x, 1);
        var (s, c) = Phase32(a);
        bool refineSin = NearFloatMidpoint(s, 128), refineCos = NearFloatMidpoint(c, 128);
        if (refineSin || refineCos)
        {
            var precise = PrecisePhase(a);
            if (refineSin)
                s = ToSingle(precise.Sin);
            if (refineCos)
                c = ToSingle(precise.Cos);
        }
        return (x < 0 ? -(float)s : (float)s, (float)c);
    }

    private enum TrigFunction { Sin, Cos, Tan }

    private static DD TrigValue((DD Sin, DD Cos) phase, TrigFunction function) => function switch
    {
        TrigFunction.Sin => phase.Sin,
        TrigFunction.Cos => phase.Cos,
        _ => phase.Sin / phase.Cos
    };

    private static double Trig(double x, TrigFunction function)
    {
        double a = Math.Abs(x);
        if (!double.IsFinite(a))
            return NaN;
        if (a < Pow2(-27))
            return function == TrigFunction.Cos ? 1 : x;
        DD y = TrigValue(Phase64(a), function);
        if (NearMidpoint(y, Pow2(-9)))
            y = TrigValue(PrecisePhase(a), function);
        return function != TrigFunction.Cos && x < 0 ? -y.Hi : y.Hi;
    }

    private static float Trig(float x, TrigFunction function)
    {
        double a = Math.Abs(x);
        if (!double.IsFinite(a))
            return (float)NaN;
        if (a < Pow2(-13))
            return function == TrigFunction.Cos ? 1 : x;
        var (s, c) = Phase32(a);
        double y = function switch
        {
            TrigFunction.Sin => s,
            TrigFunction.Cos => c,
            _ => s / c
        };
        float f = NearFloatMidpoint(y, 128) ? ToSingle(TrigValue(PrecisePhase(a), function)) : (float)y;
        return function != TrigFunction.Cos && x < 0 ? -f : f;
    }

    public static double Sin(double x) => Trig(x, TrigFunction.Sin);
    public static double Cos(double x) => Trig(x, TrigFunction.Cos);
    public static double Tan(double x) => Trig(x, TrigFunction.Tan);
    public static float Sin(float x) => Trig(x, TrigFunction.Sin);
    public static float Cos(float x) => Trig(x, TrigFunction.Cos);
    public static float Tan(float x) => Trig(x, TrigFunction.Tan);
}
