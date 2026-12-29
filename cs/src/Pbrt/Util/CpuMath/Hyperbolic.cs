// SPDX-License-Identifier: Apache-2.0
// C# port of data/math/cpu/hyperbolic.h.

namespace Pbrt;

public static partial class CpuMath
{
    private enum HyperbolicFunction { Sinh, Cosh, Tanh }

    // Use expm1 for tiny arguments. Near overflow, keep exp(|x|)/2
    // representable by including the factor of 1/2 in the exponent.
    private static DD PreciseHyperbolic(double x, HyperbolicFunction function)
    {
        if (function == HyperbolicFunction.Tanh)
        {
            if (x >= 20)
                return new DD(1);
            DD t = ExpKernel(new DD(2 * x), minusOne: true);
            return t / (new DD(2) + t);
        }
        if (x < 0.5)
        {
            DD t = ExpKernel(new DD(x), minusOne: true);
            DD h = (t * 0.5) / (new DD(1) + t);
            return function == HyperbolicFunction.Sinh ? t * 0.5 + h : new DD(1) + h * t;
        }
        DD a = ExpKernel(new DD(x), -1);
        if (x >= 40)
            return a;
        DD b = ExpKernel(new DD(-x), -1);
        return a + (function == HyperbolicFunction.Sinh ? -b : b);
    }

    // The visible-wavelength and hair samplers repeatedly evaluate sinh
    // and cosh on a short interval. Rotate by |h| <= 1/32 about a knot.
    private static DD LocalHyperbolic(double x, HyperbolicFunction function)
    {
        int i = (int)Nearest(x * 16);
        double h = x - i / 16.0, z = h * h;
        double ds = (h * z) * (1.0 / 6 + z * (1.0 / 120 + z * (1.0 / 5040 +
                    z * (1.0 / 362880 + z / 39916800))));
        double dc = z * (0.5 + z * (1.0 / 24 + z * (1.0 / 720 +
                    z * (1.0 / 40320 + z / 3628800))));
        int j = 2 * i + (int)function;
        DD a = HyperKnots[j], b = HyperKnots[j ^ 1];
        DD d = Product(b.Hi, h);
        DD v = Sum(a.Hi, d.Hi);
        double e = (a.Lo + d.Lo) + (b.Lo * h + (b.Hi * ds + a.Hi * dc));
        return FastSum(v.Hi, v.Lo + e);
    }

    private static double Hyperbolic(double x, HyperbolicFunction function)
    {
        double a = Math.Abs(x);
        // At 2^-26, x^2/2 is half an ulp above 1. The positive x^4/24
        // breaks the tie but is lost even in a two-term sum.
        if (function == HyperbolicFunction.Cosh && a <= Pow2(-26))
            return a == Pow2(-26) ? Math.BitIncrement(1) : 1;
        if (a < Pow2(-27))
            return x;

        double y;
        if (a <= 3 && function != HyperbolicFunction.Tanh)
        {
            DD t = LocalHyperbolic(a, function);
            y = NearMidpoint(t, Pow2(-6)) ? PreciseHyperbolic(a, function).Hi : t.Hi;
        }
        else
            y = PreciseHyperbolic(a, function).Hi;
        return function == HyperbolicFunction.Cosh ? y : Math.CopySign(y, x);
    }

    private static float Hyperbolic(float x, HyperbolicFunction function)
    {
        double a = Math.Abs(x);
        if (a < Pow2(-13))
            return function == HyperbolicFunction.Cosh ? 1 : x;
        if (float.IsNaN(x))
            return x;
        if (function == HyperbolicFunction.Tanh && a >= 10)
            return x < 0 ? -1 : 1;

        double y;
        if (a <= 3 && function != HyperbolicFunction.Tanh)
        {
            int i = (int)Nearest(a * 16);
            double h = a - i / 16.0, z = h * h;
            int j = 2 * i + (int)function;
            double s = HyperKnots[j].Hi, c = HyperKnots[j ^ 1].Hi;
            double ds = h + (h * z) * (1.0 / 6 + z * (1.0 / 120 + z / 5040));
            double dc = z * (0.5 + z * (1.0 / 24 + z * (1.0 / 720 + z / 40320)));
            y = s + (c * ds + s * dc);
        }
        else if (function == HyperbolicFunction.Tanh)
        {
            double t = Expm1(2 * a);
            y = t / (t + 2);
        }
        else if (a > 90)
            y = double.PositiveInfinity;
        else
        {
            double e = Exp(a);
            y = 0.5 * e + (function == HyperbolicFunction.Sinh ? -0.5 : 0.5) / e;
        }
        float f = NearFloatMidpoint(y, 64) ? ToSingle(PreciseHyperbolic(a, function)) : (float)y;
        return function != HyperbolicFunction.Cosh && x < 0 ? -f : f;
    }

    public static double Sinh(double x) => Hyperbolic(x, HyperbolicFunction.Sinh);
    public static double Cosh(double x) => Hyperbolic(x, HyperbolicFunction.Cosh);
    public static double Tanh(double x) => Hyperbolic(x, HyperbolicFunction.Tanh);
    public static float Sinh(float x) => Hyperbolic(x, HyperbolicFunction.Sinh);
    public static float Cosh(float x) => Hyperbolic(x, HyperbolicFunction.Cosh);
    public static float Tanh(float x) => Hyperbolic(x, HyperbolicFunction.Tanh);
}
