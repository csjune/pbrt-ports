// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

// PhysLight code contributed by Anders Langlands and Luca Fascione
// Copyright (c) 2020, Weta Digital, Ltd.
// SPDX-License-Identifier: Apache-2.0
//
// C# port of src/pbrt/util/spectrum.h and spectrum.cpp
//
// Spectrum is an abstract class (pbrt's TaggedPointer) and its function call
// operator s(lambda) is s.Evaluate(lambda). The spectral data tables are
// generated into SpectrumData.g.cs by tools/gen-tables.ps1. pbrt's
// Spectra::Init() becomes the Spectra static constructor.

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;
using System.Text;

namespace Pbrt;

public static partial class Util
{
    // Spectrum Constants
    public const Float Lambda_min = 360, Lambda_max = 830;

    public const int NSpectrumSamples = 4;

    public const Float CIE_Y_integral = (Float)106.856895;

    // Spectrum Function Declarations
    public static Float Blackbody(Float lambda, Float T)
    {
        if (T <= 0)
            return 0;
        const Float c = 299792458f;
        const Float h = 6.62606957e-34f;
        const Float kb = 1.3806488e-23f;
        // Return emitted radiance for blackbody at wavelength _lambda_
        Float l = lambda * 1e-9f;
        Float Le = (2 * h * c * c) / (Pow(l, 5) * (FastExp((float)((h * c) / (l * kb * T))) - 1));
        CHECK(!IsNaN(Le));
        return Le;
    }

    // Spectrum Function Definitions
    public static Float SpectrumToPhotometric(Spectrum s)
    {
        // We have to handle RGBIlluminantSpectrum separately here as it's composed of an
        // illuminant spectrum and an RGB multiplier. We only want to consider the
        // illuminant for the sake of this calculation, and we should consider the
        // RGB separately for the purposes of target power/illuminance computation
        // in the lights themselves (but we currently don't)
        if (s is RGBIlluminantSpectrum rgbIllum)
            s = rgbIllum.Illuminant()!;

        return InnerProduct(Spectra.Y(), s);
    }

    public static XYZ SpectrumToXYZ(Spectrum s) =>
        new XYZ(InnerProduct(Spectra.X(), s), InnerProduct(Spectra.Y(), s),
                InnerProduct(Spectra.Z(), s)) /
        CIE_Y_integral;

    // SampledSpectrum Inline Functions
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector128<float> SimdMin(Vector128<float> a, Vector128<float> b) =>
        Sse.IsSupported ? Sse.Min(b, a) : Vector128.ConditionalSelect(Vector128.LessThan(b, a), b, a);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector128<float> SimdMax(Vector128<float> a, Vector128<float> b) =>
        Sse.IsSupported ? Sse.Max(b, a) : Vector128.ConditionalSelect(Vector128.LessThan(a, b), b, a);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector128<float> SimdFma(Vector128<float> a, Vector128<float> b, Vector128<float> c) =>
        Vector128.FusedMultiplyAdd(a, b, c);

#if PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector256<double> SimdMin(Vector256<double> a, Vector256<double> b) =>
        Avx.IsSupported ? Avx.Min(b, a) : Vector256.ConditionalSelect(Vector256.LessThan(b, a), b, a);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector256<double> SimdMax(Vector256<double> a, Vector256<double> b) =>
        Avx.IsSupported ? Avx.Max(b, a) : Vector256.ConditionalSelect(Vector256.LessThan(a, b), b, a);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector256<double> SimdFma(Vector256<double> a, Vector256<double> b, Vector256<double> c) =>
        Vector256.FusedMultiplyAdd(a, b, c);
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector128<float> SimdExp4(Vector128<float> x)
    {
        // Full-precision (< 1 ULP) float32 exp(x) using Cody-Waite range reduction and degree-6 polynomial.
        Vector128<float> xClamped = SimdMax(Vector128.Create(-103.972077f), SimdMin(Vector128.Create(88.722839f), x));
        Vector128<float> n = Vector128.Round(xClamped * Vector128.Create(1.4426950408889634f));
        Vector128<float> r = SimdFma(n, Vector128.Create(-0.693145751953125f), xClamped);
        r = SimdFma(n, Vector128.Create(-1.428606765330187e-6f), r);

        Vector128<float> p = Vector128.Create(1.3888889e-3f);
        p = SimdFma(r, p, Vector128.Create(8.3333333e-3f));
        p = SimdFma(r, p, Vector128.Create(4.1666667e-2f));
        p = SimdFma(r, p, Vector128.Create(1.6666667e-1f));
        p = SimdFma(r, p, Vector128.Create(0.5f));
        p = SimdFma(r, p, Vector128.Create(1.0f));
        p = SimdFma(r, p, Vector128.Create(1.0f));

        // Split 2^n into 2^n1 * 2^n2 so subnormals (n down to -150) and high exponents (n = 128) stay exact.
        Vector128<int> nInt = Vector128.ConvertToInt32(n);
        Vector128<int> n1 = Vector128.ShiftRightArithmetic(nInt, 1);
        Vector128<int> n2 = nInt - n1;
        Vector128<int> bias = Vector128.Create(127);
        Vector128<float> s1 = Vector128.ShiftLeft(n1 + bias, 23).AsSingle();
        Vector128<float> s2 = Vector128.ShiftLeft(n2 + bias, 23).AsSingle();
        Vector128<float> res = (p * s1) * s2;

        res = Vector128.ConditionalSelect(Vector128.LessThan(x, Vector128.Create(-103.972077f)),
                                          Vector128<float>.Zero, res);
        res = Vector128.ConditionalSelect(Vector128.GreaterThan(x, Vector128.Create(88.722839f)),
                                          Vector128.Create(float.PositiveInfinity), res);
        // Preserve NaN inputs
        res = Vector128.ConditionalSelect(Vector128.Equals(x, x), res, x);
        return res;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector128<float> SimdLog4(Vector128<float> x)
    {
        // Fast < 1 ULP natural log for positive normal float32 values (x == 0 -> -Inf).
        Vector128<int> bits = x.AsInt32();
        Vector128<int> diff = bits - Vector128.Create(0x3f3504f3);
        Vector128<int> eInt = Vector128.ShiftRightArithmetic(diff, 23);
        Vector128<float> m = ((diff & Vector128.Create(0x007fffff)) + Vector128.Create(0x3f3504f3)).AsSingle();
        Vector128<float> e = Vector128.ConvertToSingle(eInt);

        Vector128<float> one = Vector128.Create(1f);
        Vector128<float> u = (m - one) / (m + one);
        Vector128<float> u2 = u * u;
        Vector128<float> p = Vector128.Create(0.22222222f);
        p = SimdFma(u2, p, Vector128.Create(0.28571429f));
        p = SimdFma(u2, p, Vector128.Create(0.40000000f));
        p = SimdFma(u2, p, Vector128.Create(0.66666667f));
        p = SimdFma(u2, p, Vector128.Create(2.0f));
        Vector128<float> res = SimdFma(e, Vector128.Create(0.69314718f), u * p);
        res = Vector128.ConditionalSelect(Vector128.Equals(x, Vector128<float>.Zero),
                                          Vector128.Create(float.NegativeInfinity), res);
        return res;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Vector128<float> SimdFastExp4(Vector128<float> x)
    {
        Vector128<float> xp = x * Vector128.Create(1.442695041f);
        // Clamp xp before Floor/subtraction so extreme inputs (where xp overflows to ±Inf)
        // never form Inf - Inf = NaN and ConvertToInt32 stays in a safe exponent range.
        Vector128<float> xpClamped = SimdMax(Vector128.Create(-200f), SimdMin(Vector128.Create(200f), xp));
        Vector128<float> fxp = Vector128.Floor(xpClamped);
        Vector128<float> f = xpClamped - fxp;
        Vector128<int> i = Vector128.ConvertToInt32(fxp);

        Vector128<float> twoToF = Vector128.Create(0.0781455737f);
        twoToF = Vector128.FusedMultiplyAdd(f, twoToF, Vector128.Create(0.226173572f));
        twoToF = Vector128.FusedMultiplyAdd(f, twoToF, Vector128.Create(0.695556856f));
        twoToF = Vector128.FusedMultiplyAdd(f, twoToF, Vector128.Create(1f));

        Vector128<int> bits = twoToF.AsInt32();
        Vector128<int> expField = Vector128.ShiftRightLogical(bits, 23) & Vector128.Create(0xff);
        Vector128<int> exponent = (expField - Vector128.Create(127)) + i;

        Vector128<int> newExp = Vector128.ShiftLeft(exponent + Vector128.Create(127), 23);
        Vector128<int> scaledBits = (bits & Vector128.Create(unchecked((int)0x807fffffu))) | newExp;
        Vector128<float> result = scaledBits.AsSingle();

        Vector128<float> underflow = Vector128.LessThan(exponent, Vector128.Create(-126)).AsSingle();
        Vector128<float> overflow = Vector128.GreaterThan(exponent, Vector128.Create(127)).AsSingle();
        result = Vector128.ConditionalSelect(underflow, Vector128<float>.Zero, result);
        result = Vector128.ConditionalSelect(overflow, Vector128.Create(float.PositiveInfinity), result);
        // Preserve NaN inputs (SimdMin/SimdMax collapse NaN to the clamp bound above).
        result = Vector128.ConditionalSelect(Vector128.Equals(xp, xp), result, xp);
        return result;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum SafeDiv(SampledSpectrum a, SampledSpectrum b)
    {
#if PBRT_FLOAT_AS_DOUBLE
        return new SampledSpectrum(
            Vector256.ConditionalSelect(Vector256.Equals(b.v, Vector256<double>.Zero), Vector256<double>.Zero, a.v / b.v));
#else
        return new SampledSpectrum(
            Vector128.ConditionalSelect(Vector128.Equals(b.v, Vector128<float>.Zero), Vector128<float>.Zero, a.v / b.v));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Clamp(SampledSpectrum s, Float low, Float high)
    {
#if PBRT_FLOAT_AS_DOUBLE
        SampledSpectrum ret = new(SimdMax(SimdMin(s.v, Vector256.Create(high)), Vector256.Create(low)));
#else
        SampledSpectrum ret = new(SimdMax(SimdMin(s.v, Vector128.Create(high)), Vector128.Create(low)));
#endif
        DCHECK(!ret.HasNaNs());
        return ret;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum ClampZero(SampledSpectrum s)
    {
#if PBRT_FLOAT_AS_DOUBLE
        SampledSpectrum ret = new(SimdMax(Vector256<double>.Zero, s.v));
#else
        SampledSpectrum ret = new(SimdMax(Vector128<float>.Zero, s.v));
#endif
        DCHECK(!ret.HasNaNs());
        return ret;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Sqrt(SampledSpectrum s)
    {
#if PBRT_FLOAT_AS_DOUBLE
        SampledSpectrum ret = new(Vector256.Sqrt(s.v));
#else
        SampledSpectrum ret = new(Vector128.Sqrt(s.v));
#endif
        DCHECK(!ret.HasNaNs());
        return ret;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum SafeSqrt(SampledSpectrum s)
    {
        DCHECK_GE(s[0], -1e-4f);
        DCHECK_GE(s[1], -1e-4f);
        DCHECK_GE(s[2], -1e-4f);
        DCHECK_GE(s[3], -1e-4f);
#if PBRT_FLOAT_AS_DOUBLE
        SampledSpectrum ret = new(Vector256.Sqrt(SimdMax(Vector256<double>.Zero, s.v)));
#else
        SampledSpectrum ret = new(Vector128.Sqrt(SimdMax(Vector128<float>.Zero, s.v)));
#endif
        DCHECK(!ret.HasNaNs());
        return ret;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Pow(SampledSpectrum s, Float e)
    {
#if PBRT_FLOAT_AS_DOUBLE
        return new SampledSpectrum(Vector256.Create(
            FMath.Pow(s.v.GetElement(0), e), FMath.Pow(s.v.GetElement(1), e),
            FMath.Pow(s.v.GetElement(2), e), FMath.Pow(s.v.GetElement(3), e)));
#else
        return new SampledSpectrum(Vector128.Create(
            FMath.Pow(s.v.GetElement(0), e), FMath.Pow(s.v.GetElement(1), e),
            FMath.Pow(s.v.GetElement(2), e), FMath.Pow(s.v.GetElement(3), e)));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Exp(SampledSpectrum s)
    {
#if PBRT_FLOAT_AS_DOUBLE
        SampledSpectrum ret = new(Vector256.Create(
            FMath.Exp(s.v.GetElement(0)), FMath.Exp(s.v.GetElement(1)),
            FMath.Exp(s.v.GetElement(2)), FMath.Exp(s.v.GetElement(3))));
#else
        SampledSpectrum ret = new(SimdExp4(s.v));
#endif
        DCHECK(!ret.HasNaNs());
        return ret;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum FastExp(SampledSpectrum s)
    {
#if PBRT_FLOAT_AS_DOUBLE
        Vector128<float> xf = Vector128.Create(
            (float)s.v.GetElement(0), (float)s.v.GetElement(1),
            (float)s.v.GetElement(2), (float)s.v.GetElement(3));
        Vector128<float> rf = SimdFastExp4(xf);
        SampledSpectrum ret = new(Vector256.Create(
            (double)rf.GetElement(0), (double)rf.GetElement(1),
            (double)rf.GetElement(2), (double)rf.GetElement(3)));
#else
        SampledSpectrum ret = new(SimdFastExp4(s.v));
#endif
        DCHECK(!ret.HasNaNs());
        return ret;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Bilerp(Array2<Float> p, ReadOnlySpan<SampledSpectrum> v) =>
        ((1 - p[0]) * (1 - p[1]) * v[0] + p[0] * (1 - p[1]) * v[1] +
         (1 - p[0]) * p[1] * v[2] + p[0] * p[1] * v[3]);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Lerp(Float t, SampledSpectrum s1, SampledSpectrum s2) =>
        (1 - t) * s1 + t * s2;

    // Spectrum Inline Functions
    public static Float InnerProduct(Spectrum f, Spectrum g)
    {
        Float integral = 0;
        for (Float lambda = Lambda_min; lambda <= Lambda_max; ++lambda)
            integral += f.Evaluate(lambda) * g.Evaluate(lambda);
        return integral;
    }

    // Spectral Function Definitions
    public static Spectrum? GetNamedSpectrum(string name) =>
        Spectra.namedSpectra.TryGetValue(name, out Spectrum? s) ? s : null;

    public static string FindMatchingNamedSpectrum(Spectrum s)
    {
        static bool sampledLambdasMatch(Spectrum a, Spectrum b)
        {
            ReadOnlySpan<Float> wls = [306, (Float)360.932007, 380, 402, 455, 503, 579,
                                       610, 660, 692, 702, 760, 800, 860];
            foreach (Float lambda in wls)
                if (a.Evaluate(lambda) != b.Evaluate(lambda))
                    return false;
            return true;
        }
        foreach (var spd in Spectra.namedSpectra)
        {
            if (sampledLambdasMatch(s, spd.Value))
                return spd.Key;
        }
        return "";
    }
}

// Spectrum Definition
public abstract class Spectrum
{
    // Spectrum Interface
    public abstract Float Evaluate(Float lambda);

    public abstract Float MaxValue();

    public abstract SampledSpectrum Sample(in SampledWavelengths lambda);

    public bool IsConstant => this is ConstantSpectrum;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public virtual bool TryGetConstantValue(out Float value)
    {
        if (this is ConstantSpectrum cs)
        {
            value = cs.Value;
            return true;
        }
        value = 0;
        return false;
    }
}

// SampledSpectrum Definition
//
// NOTE: like pbrt, default(SampledSpectrum) is zero everywhere.
public struct SampledSpectrum : IEquatable<SampledSpectrum>
{
    // SampledSpectrum Internal Members
    // (4-lane SIMD vector because NSpectrumSamples is 4.)
#if PBRT_FLOAT_AS_DOUBLE
    internal Vector256<double> v;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal SampledSpectrum(Vector256<double> v) => this.v = v;
#else
    internal Vector128<float> v;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal SampledSpectrum(Vector128<float> v) => this.v = v;
#endif

    // SampledSpectrum Public Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator +(SampledSpectrum a, SampledSpectrum s) => new(a.v + s.v);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator -(SampledSpectrum a, SampledSpectrum s) => new(a.v - s.v);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator -(Float a, SampledSpectrum s)
    {
        DCHECK(!IsNaN(a));
#if PBRT_FLOAT_AS_DOUBLE
        return new(Vector256.Create(a) - s.v);
#else
        return new(Vector128.Create(a) - s.v);
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator *(SampledSpectrum a, SampledSpectrum s) => new(a.v * s.v);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator *(SampledSpectrum s, Float a)
    {
        DCHECK(!IsNaN(a));
        return new(s.v * a);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator *(Float a, SampledSpectrum s)
    {
        DCHECK(!IsNaN(a));
        return new(s.v * a);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator /(SampledSpectrum a, SampledSpectrum s)
    {
        DCHECK_NE(0, s[0]);
        DCHECK_NE(0, s[1]);
        DCHECK_NE(0, s[2]);
        DCHECK_NE(0, s[3]);
        return new(a.v / s.v);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator /(SampledSpectrum s, Float a)
    {
        DCHECK_NE(a, 0);
        DCHECK(!IsNaN(a));
        return new(s.v / a);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum operator -(SampledSpectrum s) => new(-s.v);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator ==(SampledSpectrum a, SampledSpectrum s) =>
#if PBRT_FLOAT_AS_DOUBLE
        Vector256.EqualsAll(a.v, s.v);
#else
        Vector128.EqualsAll(a.v, s.v);
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator !=(SampledSpectrum a, SampledSpectrum s) => !(a == s);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool Equals(SampledSpectrum other) => this == other;
    public override readonly bool Equals(object? obj) => obj is SampledSpectrum other && this == other;
    public override readonly int GetHashCode() =>
        HashCode.Combine(v.GetElement(0), v.GetElement(1), v.GetElement(2), v.GetElement(3));

    public override readonly string ToString()
    {
        var str = new StringBuilder("[ ");
        for (int i = 0; i < NSpectrumSamples; ++i)
        {
            str.Append(FormattableString.Invariant($"{v.GetElement(i)}"));
            if (i + 1 < NSpectrumSamples)
                str.Append(", ");
        }
        str.Append(" ]");
        return str.ToString();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool HasNaNs() =>
#if PBRT_FLOAT_AS_DOUBLE
        !Vector256.EqualsAll(v, v);
#else
        !Vector128.EqualsAll(v, v);
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool HasLargeOrInf() =>
#if PBRT_FLOAT_AS_DOUBLE
        !Vector256.LessThanOrEqualAll(Vector256.Abs(v), Vector256.Create(1e295));
#else
        !Vector128.LessThanOrEqualAll(Vector128.Abs(v), Vector128.Create(1e30f));
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly XYZ ToXYZ(in SampledWavelengths lambda)
    {
        // Compute weights once, wavelength offsets once, and accumulate interleaved CIE XYZ
        // in exact pairwise sum order ((a + b) + (c + d)).
        SampledSpectrum w = SafeDiv(this, lambda.PDF());
        DenselySampledSpectrum.ComputeOffsets(lambda, (int)Lambda_min, out int o0, out int o1, out int o2, out int o3);
        const uint n = (uint)((int)Lambda_max - (int)Lambda_min + 1);
#if PBRT_FLOAT_AS_DOUBLE
        ref Vector256<double> table = ref MemoryMarshal.GetArrayDataReference(Spectra.cieXYZ);
        Vector256<double> zero = Vector256<double>.Zero;
        Vector256<double> xyz0 = (uint)o0 < n ? Unsafe.Add(ref table, o0) : zero;
        Vector256<double> xyz1 = (uint)o1 < n ? Unsafe.Add(ref table, o1) : zero;
        Vector256<double> xyz2 = (uint)o2 < n ? Unsafe.Add(ref table, o2) : zero;
        Vector256<double> xyz3 = (uint)o3 < n ? Unsafe.Add(ref table, o3) : zero;
        Vector256<double> s01 = SimdFma(xyz1, Vector256.Create(w.v.GetElement(1)), xyz0 * w.v.GetElement(0));
        Vector256<double> s23 = SimdFma(xyz3, Vector256.Create(w.v.GetElement(3)), xyz2 * w.v.GetElement(2));
        Vector256<double> sum = (s01 + s23) * (1.0 / NSpectrumSamples);
        sum /= Vector256.Create(CIE_Y_integral);
        return new XYZ(sum.GetElement(0), sum.GetElement(1), sum.GetElement(2));
#else
        ref Vector128<float> table = ref MemoryMarshal.GetArrayDataReference(Spectra.cieXYZ);
        Vector128<float> zero = Vector128<float>.Zero;
        Vector128<float> xyz0 = (uint)o0 < n ? Unsafe.Add(ref table, o0) : zero;
        Vector128<float> xyz1 = (uint)o1 < n ? Unsafe.Add(ref table, o1) : zero;
        Vector128<float> xyz2 = (uint)o2 < n ? Unsafe.Add(ref table, o2) : zero;
        Vector128<float> xyz3 = (uint)o3 < n ? Unsafe.Add(ref table, o3) : zero;
        Vector128<float> s01 = SimdFma(xyz1, Vector128.Create(w.v.GetElement(1)), xyz0 * w.v.GetElement(0));
        Vector128<float> s23 = SimdFma(xyz3, Vector128.Create(w.v.GetElement(3)), xyz2 * w.v.GetElement(2));
        Vector128<float> sum = (s01 + s23) * (1f / NSpectrumSamples);
        sum /= Vector128.Create(CIE_Y_integral);
        return new XYZ(sum.GetElement(0), sum.GetElement(1), sum.GetElement(2));
#endif
    }

    public readonly RGB ToRGB(in SampledWavelengths lambda, RGBColorSpace cs)
    {
        XYZ xyz = ToXYZ(lambda);
        return cs.ToRGB(xyz);
    }

    public readonly Float y(in SampledWavelengths lambda)
    {
        SampledSpectrum Ys = Spectra.Y().Sample(lambda);
        SampledSpectrum pdf = lambda.PDF();
        return SafeDiv(Ys * this, pdf).Average() / CIE_Y_integral;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public SampledSpectrum(Float c)
    {
#if PBRT_FLOAT_AS_DOUBLE
        v = Vector256.Create(c);
#else
        v = Vector128.Create(c);
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public SampledSpectrum(ReadOnlySpan<Float> values)
    {
        DCHECK_EQ(NSpectrumSamples, values.Length);
#if PBRT_FLOAT_AS_DOUBLE
        v = Vector256.Create(values[0], values[1], values[2], values[3]);
#else
        v = Vector128.Create(values[0], values[1], values[2], values[3]);
#endif
    }

    public Float this[int i]
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        readonly get
        {
            DCHECK(i >= 0 && i < NSpectrumSamples);
            return v.GetElement(i);
        }
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        set
        {
            DCHECK(i >= 0 && i < NSpectrumSamples);
            v = v.WithElement(i, value);
        }
    }

    // pbrt's explicit operator bool: true if any value is nonzero. With
    // operator true/false, `if (s)` works as in C++.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool IsNonZero() =>
#if PBRT_FLOAT_AS_DOUBLE
        !Vector256.EqualsAll(v, Vector256<double>.Zero);
#else
        !Vector128.EqualsAll(v, Vector128<float>.Zero);
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static explicit operator bool(SampledSpectrum s) => s.IsNonZero();
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator true(SampledSpectrum s) => s.IsNonZero();
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator false(SampledSpectrum s) => !s.IsNonZero();
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator !(SampledSpectrum s) => !s.IsNonZero();

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float MinComponentValue()
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Sse3.IsSupported)
        {
            Vector128<float> shuf = Sse3.MoveHighAndDuplicate(v);
            Vector128<float> m = Sse.Min(shuf, v);
            shuf = Sse.MoveHighToLow(shuf, m);
            return Sse.MinScalar(shuf, m).ToScalar();
        }
#endif
        Float m0 = FMath.Min(v.GetElement(0), v.GetElement(1));
        m0 = FMath.Min(m0, v.GetElement(2));
        return FMath.Min(m0, v.GetElement(3));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float MaxComponentValue()
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Sse3.IsSupported)
        {
            Vector128<float> shuf = Sse3.MoveHighAndDuplicate(v);
            Vector128<float> m = Sse.Max(shuf, v);
            shuf = Sse.MoveHighToLow(shuf, m);
            return Sse.MaxScalar(shuf, m).ToScalar();
        }
#endif
        Float m0 = FMath.Max(v.GetElement(0), v.GetElement(1));
        m0 = FMath.Max(m0, v.GetElement(2));
        return FMath.Max(m0, v.GetElement(3));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly Float Average()
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Sse3.IsSupported)
        {
            Vector128<float> shuf = Sse3.MoveHighAndDuplicate(v);
            Vector128<float> sums = v + shuf;
            shuf = Sse.MoveHighToLow(shuf, sums);
            return Sse.AddScalar(sums, shuf).ToScalar() * (1f / NSpectrumSamples);
        }
#endif
        return (((v.GetElement(0) + v.GetElement(1)) + v.GetElement(2)) + v.GetElement(3)) / NSpectrumSamples;
    }
}

// SampledWavelengths Definitions
public struct SampledWavelengths : IEquatable<SampledWavelengths>
{
    // SampledWavelengths Internal Members
#if PBRT_FLOAT_AS_DOUBLE
    internal Vector256<double> lambda, pdf;
#else
    internal Vector128<float> lambda, pdf;
#endif

    // SampledWavelengths Public Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator ==(in SampledWavelengths a, in SampledWavelengths swl) =>
#if PBRT_FLOAT_AS_DOUBLE
        Vector256.EqualsAll(a.lambda, swl.lambda) && Vector256.EqualsAll(a.pdf, swl.pdf);
#else
        Vector128.EqualsAll(a.lambda, swl.lambda) && Vector128.EqualsAll(a.pdf, swl.pdf);
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator !=(in SampledWavelengths a, in SampledWavelengths swl) => !(a == swl);

    public readonly bool Equals(SampledWavelengths other) => this == other;
    public override readonly bool Equals(object? obj) => obj is SampledWavelengths other && this == other;
    public override readonly int GetHashCode() =>
        HashCode.Combine(lambda.GetElement(0), lambda.GetElement(1), lambda.GetElement(2), lambda.GetElement(3),
                         pdf.GetElement(0), pdf.GetElement(1), pdf.GetElement(2), pdf.GetElement(3));

    public override readonly string ToString()
    {
        var r = new StringBuilder("[ SampledWavelengths lambda: [");
        for (int i = 0; i < NSpectrumSamples; ++i)
            r.Append(FormattableString.Invariant($" {lambda.GetElement(i)}{(i != NSpectrumSamples - 1 ? ',' : ' ')}"));
        r.Append("] pdf: [");
        for (int i = 0; i < NSpectrumSamples; ++i)
            r.Append(FormattableString.Invariant($" {pdf.GetElement(i)}{(i != NSpectrumSamples - 1 ? ',' : ' ')}"));
        r.Append("] ]");
        return r.ToString();
    }

    public static SampledWavelengths SampleUniform(Float u, Float lambda_min = Lambda_min,
                                                   Float lambda_max = Lambda_max)
    {
        // Sample first wavelength using _u_
        Float l0 = Lerp(u, lambda_min, lambda_max);

        // Initialize _lambda_ for remaining wavelengths
        Float delta = (lambda_max - lambda_min) / NSpectrumSamples;
        Float l1 = l0 + delta;
        if (l1 > lambda_max) l1 = lambda_min + (l1 - lambda_max);
        Float l2 = l1 + delta;
        if (l2 > lambda_max) l2 = lambda_min + (l2 - lambda_max);
        Float l3 = l2 + delta;
        if (l3 > lambda_max) l3 = lambda_min + (l3 - lambda_max);

        // Compute PDF for sampled wavelengths
        Float p = 1 / (lambda_max - lambda_min);
        SampledWavelengths swl = default;
#if PBRT_FLOAT_AS_DOUBLE
        swl.lambda = Vector256.Create(l0, l1, l2, l3);
        swl.pdf = Vector256.Create(p);
#else
        swl.lambda = Vector128.Create(l0, l1, l2, l3);
        swl.pdf = Vector128.Create(p);
#endif
        return swl;
    }

    public Float this[int i]
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        readonly get => lambda.GetElement(i);
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        set => lambda = lambda.WithElement(i, value);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly SampledSpectrum PDF() => new SampledSpectrum(pdf);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public void TerminateSecondary()
    {
        if (SecondaryTerminated())
            return;
        // Update wavelength probabilities for termination
#if PBRT_FLOAT_AS_DOUBLE
        pdf = Vector256.Create(pdf.GetElement(0) / NSpectrumSamples, 0.0, 0.0, 0.0);
#else
        pdf = Vector128.Create(pdf.GetElement(0) / NSpectrumSamples, 0f, 0f, 0f);
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly bool SecondaryTerminated() =>
#if PBRT_FLOAT_AS_DOUBLE
        (Vector256.ExtractMostSignificantBits(Vector256.Equals(pdf, Vector256<double>.Zero)) & 0b1110u) == 0b1110u;
#else
        (Vector128.ExtractMostSignificantBits(Vector128.Equals(pdf, Vector128<float>.Zero)) & 0b1110u) == 0b1110u;
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledWavelengths SampleVisible(Float u)
    {
        // Exact identity: 1 / cosh^2(-atanh(t)) = sech^2(atanh(t)) = 1 - t^2
        const Float c0 = (Float)0.85691062f;
        const Float c1 = (Float)1.82750197f;
        const Float c2 = (Float)138.888889f;
        const Float c3 = (Float)0.0039398042f;
        Float l0, l1, l2, l3, p0, p1, p2, p3;
        {
            Float up = u;
            if (up > 1) up -= 1;
            Float t = c0 - c1 * up;
            l0 = 538 - c2 * FMath.Atanh(t);
            p0 = (l0 >= 360 && l0 <= 830) ? c3 * (1 - t * t) : 0;
        }
        {
            Float up = u + (Float)0.25f;
            if (up > 1) up -= 1;
            Float t = c0 - c1 * up;
            l1 = 538 - c2 * FMath.Atanh(t);
            p1 = (l1 >= 360 && l1 <= 830) ? c3 * (1 - t * t) : 0;
        }
        {
            Float up = u + (Float)0.5f;
            if (up > 1) up -= 1;
            Float t = c0 - c1 * up;
            l2 = 538 - c2 * FMath.Atanh(t);
            p2 = (l2 >= 360 && l2 <= 830) ? c3 * (1 - t * t) : 0;
        }
        {
            Float up = u + (Float)0.75f;
            if (up > 1) up -= 1;
            Float t = c0 - c1 * up;
            l3 = 538 - c2 * FMath.Atanh(t);
            p3 = (l3 >= 360 && l3 <= 830) ? c3 * (1 - t * t) : 0;
        }
        SampledWavelengths swl = default;
#if PBRT_FLOAT_AS_DOUBLE
        swl.lambda = Vector256.Create(l0, l1, l2, l3);
        swl.pdf = Vector256.Create(p0, p1, p2, p3);
#else
        swl.lambda = Vector128.Create(l0, l1, l2, l3);
        swl.pdf = Vector128.Create(p0, p1, p2, p3);
#endif
        return swl;
    }
}

// Spectrum Definitions
public sealed class ConstantSpectrum : Spectrum
{
    private readonly Float c;

    public ConstantSpectrum(Float c)
    {
        this.c = c;
    }

    public Float Value => c;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override Float Evaluate(Float lambda) => c;

    // ConstantSpectrum Public Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override SampledSpectrum Sample(in SampledWavelengths lambda) => new SampledSpectrum(c);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override Float MaxValue() => c;

    public override string ToString() => FormattableString.Invariant($"[ ConstantSpectrum c: {c} ]");
}

public sealed class DenselySampledSpectrum : Spectrum, IEquatable<DenselySampledSpectrum>
{
    // DenselySampledSpectrum Private Members
    private readonly int lambda_min, lambda_max;
    private readonly Float[] values;

    internal int LambdaMin => lambda_min;
    internal Float[] Values => values;

    // DenselySampledSpectrum Public Methods
    public DenselySampledSpectrum(int lambda_min = (int)Lambda_min, int lambda_max = (int)Lambda_max)
    {
        this.lambda_min = lambda_min;
        this.lambda_max = lambda_max;
        values = new Float[lambda_max - lambda_min + 1];
    }

    public DenselySampledSpectrum(DenselySampledSpectrum s)
    {
        lambda_min = s.lambda_min;
        lambda_max = s.lambda_max;
        values = (Float[])s.values.Clone();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static void ComputeOffsets(in SampledWavelengths lambda, int lambdaMin,
                                        out int o0, out int o1, out int o2, out int o3)
    {
        // Exact ties-away-from-zero rounding matching std::lround for positive wavelengths
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> lv = lambda.lambda;
        Vector256<double> fl = Vector256.Floor(lv);
        Vector256<double> inc = Vector256.ConditionalSelect(
            Vector256.GreaterThanOrEqual(lv - fl, Vector256.Create(0.5)),
            Vector256.Create(1.0), Vector256<double>.Zero);
        Vector256<double> rounded = fl + inc;
        o0 = (int)rounded.GetElement(0) - lambdaMin;
        o1 = (int)rounded.GetElement(1) - lambdaMin;
        o2 = (int)rounded.GetElement(2) - lambdaMin;
        o3 = (int)rounded.GetElement(3) - lambdaMin;
#else
        Vector128<float> lv = lambda.lambda;
        Vector128<float> fl = Vector128.Floor(lv);
        Vector128<float> inc = Vector128.BitwiseAnd(
            Vector128.GreaterThanOrEqual(lv - fl, Vector128.Create(0.5f)),
            Vector128.Create(1.0f));
        Vector128<int> offsets = Vector128.ConvertToInt32(fl + inc) - Vector128.Create(lambdaMin);
        o0 = offsets.GetElement(0);
        o1 = offsets.GetElement(1);
        o2 = offsets.GetElement(2);
        o3 = offsets.GetElement(3);
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal SampledSpectrum GatherAtOffsets(int o0, int o1, int o2, int o3)
    {
        ref Float data = ref MemoryMarshal.GetArrayDataReference(values);
        uint n = (uint)values.Length;
#if PBRT_FLOAT_AS_DOUBLE
        return new SampledSpectrum(Vector256.Create(
            (uint)o0 < n ? Unsafe.Add(ref data, o0) : 0.0,
            (uint)o1 < n ? Unsafe.Add(ref data, o1) : 0.0,
            (uint)o2 < n ? Unsafe.Add(ref data, o2) : 0.0,
            (uint)o3 < n ? Unsafe.Add(ref data, o3) : 0.0));
#else
        return new SampledSpectrum(Vector128.Create(
            (uint)o0 < n ? Unsafe.Add(ref data, o0) : 0f,
            (uint)o1 < n ? Unsafe.Add(ref data, o1) : 0f,
            (uint)o2 < n ? Unsafe.Add(ref data, o2) : 0f,
            (uint)o3 < n ? Unsafe.Add(ref data, o3) : 0f));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override SampledSpectrum Sample(in SampledWavelengths lambda)
    {
        ComputeOffsets(lambda, lambda_min, out int o0, out int o1, out int o2, out int o3);
        return GatherAtOffsets(o0, o1, o2, o3);
    }

    public void Scale(Float s)
    {
        for (int i = 0; i < values.Length; ++i)
            values[i] *= s;
    }

    public override Float MaxValue() => values.Max();

    public override string ToString()
    {
        var s = new StringBuilder(
            $"[ DenselySampledSpectrum lambda_min: {lambda_min} lambda_max: {lambda_max} values: [ ");
        for (int i = 0; i < values.Length; ++i)
            s.Append(FormattableString.Invariant($"{values[i]} "));
        s.Append("] ]");
        return s.ToString();
    }

    public DenselySampledSpectrum(Spectrum? spec, int lambda_min = (int)Lambda_min,
                                  int lambda_max = (int)Lambda_max)
    {
        this.lambda_min = lambda_min;
        this.lambda_max = lambda_max;
        CHECK_GE(lambda_max, lambda_min);
        values = new Float[lambda_max - lambda_min + 1];
        if (spec != null)
            for (int lambda = lambda_min; lambda <= lambda_max; ++lambda)
                values[lambda - lambda_min] = spec.Evaluate(lambda);
    }

    public static DenselySampledSpectrum SampleFunction(Func<Float, Float> func,
                                                        int lambda_min = (int)Lambda_min,
                                                        int lambda_max = (int)Lambda_max)
    {
        var s = new DenselySampledSpectrum(lambda_min, lambda_max);
        for (int lambda = lambda_min; lambda <= lambda_max; ++lambda)
            s.values[lambda - lambda_min] = func(lambda);
        return s;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override Float Evaluate(Float lambda)
    {
        DCHECK_GT(lambda, 0);
        Float fl = FMath.Floor(lambda);
        int offset = (int)fl + ((lambda - fl) >= 0.5f ? 1 : 0) - lambda_min;
        if ((uint)offset >= (uint)values.Length)
            return 0;
        return Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(values), offset);
    }

    public bool Equals(DenselySampledSpectrum? d)
    {
        if (d is null)
            return false;
        if (lambda_min != d.lambda_min || lambda_max != d.lambda_max ||
            values.Length != d.values.Length)
            return false;
        for (int i = 0; i < values.Length; ++i)
            if (values[i] != d.values[i])
                return false;
        return true;
    }

    public override bool Equals(object? obj) => Equals(obj as DenselySampledSpectrum);

    public static bool operator ==(DenselySampledSpectrum? a, DenselySampledSpectrum? b) =>
        a is null ? b is null : a.Equals(b);

    public static bool operator !=(DenselySampledSpectrum? a, DenselySampledSpectrum? b) => !(a == b);

    // std::hash<DenselySampledSpectrum>
    public override int GetHashCode() => (int)HashBuffer<Float>(values);
}

public sealed class PiecewiseLinearSpectrum : Spectrum
{
    // PiecewiseLinearSpectrum Private Members
    private readonly Float[] lambdas, values;

    // PiecewiseLinearSpectrum Public Methods
    public PiecewiseLinearSpectrum()
    {
        lambdas = [];
        values = [];
    }

    public void Scale(Float s)
    {
        for (int i = 0; i < values.Length; ++i)
            values[i] *= s;
    }

    public override Float MaxValue()
    {
        if (values.Length == 0)
            return 0;
        return values.Max();
    }

    public ReadOnlySpan<Float> Lambdas => lambdas;
    public ReadOnlySpan<Float> Values => values;

    public override bool TryGetConstantValue(out Float value)
    {
        int n = values.Length;
        if (n == 0)
        {
            value = 0;
            return true;
        }
        if (n < 2 || lambdas[0] > Lambda_min || lambdas[n - 1] < Lambda_max)
        {
            value = 0;
            return false;
        }
        Float v0 = values[0];
        for (int i = 1; i < n; ++i)
            if (values[i] != v0)
            {
                value = 0;
                return false;
            }
        value = v0;
        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override SampledSpectrum Sample(in SampledWavelengths lambda)
    {
#if PBRT_FLOAT_AS_DOUBLE
        return new SampledSpectrum(Vector256.Create(
            Evaluate(lambda[0]), Evaluate(lambda[1]), Evaluate(lambda[2]), Evaluate(lambda[3])));
#else
        return new SampledSpectrum(Vector128.Create(
            Evaluate(lambda[0]), Evaluate(lambda[1]), Evaluate(lambda[2]), Evaluate(lambda[3])));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override Float Evaluate(Float lambda)
    {
        // Handle _PiecewiseLinearSpectrum_ corner cases
        int n = lambdas.Length;
        if (n == 0)
            return 0;
        ref Float lRef = ref MemoryMarshal.GetArrayDataReference(lambdas);
        if (lambda < lRef || lambda > Unsafe.Add(ref lRef, n - 1))
            return 0;

        // Find offset to largest _lambdas_ below _lambda_ and interpolate
        int size = n - 2, first = 1;
        while (size > 0)
        {
            int half = size >> 1;
            int middle = first + half;
            bool pred = Unsafe.Add(ref lRef, middle) <= lambda;
            first = pred ? middle + 1 : first;
            size = pred ? size - (half + 1) : half;
        }
        int o = n < 2 ? 0 : Clamp(first - 1, 0, n - 2);
        Float l0 = Unsafe.Add(ref lRef, o);
        Float l1 = Unsafe.Add(ref lRef, o + 1);
        DCHECK(lambda >= l0 && lambda <= l1);
        Float t = (lambda - l0) / (l1 - l0);
        ref Float vRef = ref MemoryMarshal.GetArrayDataReference(values);
        return Lerp(t, Unsafe.Add(ref vRef, o), Unsafe.Add(ref vRef, o + 1));
    }

    public override string ToString()
    {
        string name = FindMatchingNamedSpectrum(this);
        if (name.Length != 0)
            return $"\"{name}\"";

        var ret = new StringBuilder("[ PiecewiseLinearSpectrum ");
        for (int i = 0; i < lambdas.Length; ++i)
            ret.Append(FormattableString.Invariant($"{lambdas[i]} {values[i]} "));
        return ret.Append(" ]").ToString();
    }

    public PiecewiseLinearSpectrum(ReadOnlySpan<Float> l, ReadOnlySpan<Float> v)
    {
        lambdas = l.ToArray();
        values = v.ToArray();
        CHECK_EQ(lambdas.Length, values.Length);
        for (int i = 0; i + 1 < lambdas.Length; ++i)
            CHECK_LT(lambdas[i], lambdas[i + 1]);
    }

    public static Spectrum? Read(string fn)
    {
        List<Float> vals = ReadFloatFile(fn);
        if (vals.Count == 0)
        {
            Warning($"{fn}: unable to read spectrum file.");
            return null;
        }
        else
        {
            if (vals.Count % 2 != 0)
            {
                Warning($"{fn}: extra value found in spectrum file.");
                return null;
            }
            var lambda = new List<Float>();
            var v = new List<Float>();
            for (int i = 0; i < vals.Count / 2; ++i)
            {
                if (i > 0 && vals[2 * i] <= lambda[^1])
                {
                    Warning(FormattableString.Invariant(
                        $"{fn}: spectrum file invalid: at {i}'th entry, wavelengths aren't increasing: {lambda[^1]} >= {vals[2 * i]}."));
                    return null;
                }
                lambda.Add(vals[2 * i]);
                v.Add(vals[2 * i + 1]);
            }
            return new PiecewiseLinearSpectrum(lambda.ToArray(), v.ToArray());
        }
    }

    public static PiecewiseLinearSpectrum FromInterleaved(ReadOnlySpan<Float> samples, bool normalize)
    {
        CHECK_EQ(0, samples.Length % 2);
        int n = samples.Length / 2;
        var lambda = new List<Float>();
        var v = new List<Float>();

        // Extend samples to cover range of visible wavelengths if needed.
        if (samples[0] > Lambda_min)
        {
            lambda.Add(Lambda_min - 1);
            v.Add(samples[1]);
        }
        for (int i = 0; i < n; ++i)
        {
            lambda.Add(samples[2 * i]);
            v.Add(samples[2 * i + 1]);
            if (i > 0)
                CHECK_GT(lambda[^1], lambda[^2]);
        }
        if (lambda[^1] < Lambda_max)
        {
            lambda.Add(Lambda_max + 1);
            v.Add(v[^1]);
        }

        var spec = new PiecewiseLinearSpectrum(lambda.ToArray(), v.ToArray());

        if (normalize)
            // Normalize to have luminance of 1.
            spec.Scale(CIE_Y_integral / InnerProduct(spec, Spectra.Y()));

        return spec;
    }
}

public sealed class BlackbodySpectrum : Spectrum
{
    // BlackbodySpectrum Private Members
    private readonly Float T;
    private readonly Float normalizationFactor;

    // BlackbodySpectrum Public Methods
    public BlackbodySpectrum(Float T)
    {
        this.T = T;
        // Compute blackbody normalization constant for given temperature
        Float lambdaMax = 2.8977721e-3f / T;
        normalizationFactor = 1 / Blackbody(lambdaMax * 1e9f, T);
    }

    public override Float Evaluate(Float lambda) => Blackbody(lambda, T) * normalizationFactor;

    public override SampledSpectrum Sample(in SampledWavelengths lambda) => Sample(T, normalizationFactor, lambda);

    public static SampledSpectrum Sample(Float T, in SampledWavelengths lambda)
    {
        Float lambdaMax = 2.8977721e-3f / T;
        Float norm = 1 / Blackbody(lambdaMax * 1e9f, T);
        return Sample(T, norm, lambda);
    }

    private static SampledSpectrum Sample(Float T, Float normalizationFactor, in SampledWavelengths lambda)
    {
        if (T <= 0)
            return new SampledSpectrum(0f);
#if PBRT_FLOAT_AS_DOUBLE
        return new SampledSpectrum(Vector256.Create(
            Blackbody(lambda[0], T) * normalizationFactor,
            Blackbody(lambda[1], T) * normalizationFactor,
            Blackbody(lambda[2], T) * normalizationFactor,
            Blackbody(lambda[3], T) * normalizationFactor));
#else
        // Normalized Planck formula in nanometers:
        // Le(lam)/Le(lamMax) = (lamMax_nm / lam)^5 * (exp(4.96511423) - 1) / (exp(hc/(kb*T*lam*1e-9)) - 1)
        float lamMaxNm = 2.8977721e6f / T;
        float hcOverKbTNm = 1.43877695998e7f / T;
        Vector128<float> lv = lambda.lambda;
        Vector128<float> ratio = Vector128.Create(lamMaxNm) / lv;
        Vector128<float> r2 = ratio * ratio;
        Vector128<float> r5 = (r2 * r2) * ratio;
        Vector128<float> expArg = Vector128.Create(hcOverKbTNm) / lv;
        Vector128<float> denom = SimdFastExp4(expArg) - Vector128.Create(1f);
        Vector128<float> le = (r5 * Vector128.Create(142.324864405f)) / denom;
        Vector128<float> infDenom = Vector128.Equals(denom, Vector128.Create(float.PositiveInfinity));
        le = Vector128.ConditionalSelect(infDenom, Vector128<float>.Zero, le);
        return new SampledSpectrum(le);
#endif
    }

    public override Float MaxValue() => 1f;

    public override string ToString() => FormattableString.Invariant($"[ BlackbodySpectrum T: {T} ]");
}

public sealed class RGBAlbedoSpectrum : Spectrum
{
    // RGBAlbedoSpectrum Private Members
    private readonly RGBSigmoidPolynomial rsp;
    internal RGBSigmoidPolynomial Rsp => rsp;

    // RGBAlbedoSpectrum Public Methods
    public override Float Evaluate(Float lambda) => rsp.Evaluate(lambda);
    public override Float MaxValue() => rsp.MaxValue();

    public RGBAlbedoSpectrum(RGBColorSpace cs, RGB rgb)
    {
        DCHECK_LE(Max(rgb.r, Max(rgb.g, rgb.b)), 1);
        DCHECK_GE(Min(rgb.r, Min(rgb.g, rgb.b)), 0);
        rsp = cs.ToRGBCoeffs(rgb);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override SampledSpectrum Sample(in SampledWavelengths lambda) => rsp.Sample(lambda);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Sample(RGBColorSpace cs, RGB rgb, in SampledWavelengths lambda)
    {
        DCHECK_LE(Max(rgb.r, Max(rgb.g, rgb.b)), 1);
        DCHECK_GE(Min(rgb.r, Min(rgb.g, rgb.b)), 0);
        return cs.ToRGBCoeffs(rgb).Sample(lambda);
    }

    public override string ToString() => $"[ RGBAlbedoSpectrum rsp: {rsp} ]";
}

public sealed class RGBUnboundedSpectrum : Spectrum
{
    // RGBUnboundedSpectrum Private Members
    private readonly Float scale = 1;
    private readonly RGBSigmoidPolynomial rsp;
    internal Float Scale => scale;
    internal RGBSigmoidPolynomial Rsp => rsp;

    // RGBUnboundedSpectrum Public Methods
    public override Float Evaluate(Float lambda) => scale * rsp.Evaluate(lambda);
    public override Float MaxValue() => scale * rsp.MaxValue();

    public RGBUnboundedSpectrum(RGBColorSpace cs, RGB rgb)
    {
        Float m = Max(rgb.r, Max(rgb.g, rgb.b));
        scale = 2 * m;
        rsp = cs.ToRGBCoeffs(scale != 0 ? rgb / scale : new RGB(0, 0, 0));
    }

    public RGBUnboundedSpectrum()
    {
        rsp = new RGBSigmoidPolynomial(0, 0, 0);
        scale = 0;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override SampledSpectrum Sample(in SampledWavelengths lambda) =>
        scale == 0 ? new SampledSpectrum(0f) : scale * rsp.Sample(lambda);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Sample(RGBColorSpace cs, RGB rgb, in SampledWavelengths lambda)
    {
        Float m = Max(rgb.r, Max(rgb.g, rgb.b));
        if (m == 0)
            return new SampledSpectrum(0f);
        Float scale = 2 * m;
        RGBSigmoidPolynomial rsp = cs.ToRGBCoeffs(rgb / scale);
        return scale * rsp.Sample(lambda);
    }

    public override string ToString() => $"[ RGBUnboundedSpectrum rsp: {rsp} ]";
}

public sealed class RGBIlluminantSpectrum : Spectrum
{
    // RGBIlluminantSpectrum Private Members
    private readonly Float scale;
    private readonly RGBSigmoidPolynomial rsp;
    private readonly DenselySampledSpectrum? illuminant;
    internal Float Scale => scale;
    internal RGBSigmoidPolynomial Rsp => rsp;

    // RGBIlluminantSpectrum Public Methods
    public RGBIlluminantSpectrum() { }

    public RGBIlluminantSpectrum(RGBColorSpace cs, RGB rgb)
    {
        illuminant = cs.illuminant;
        Float m = Max(rgb.r, Max(rgb.g, rgb.b));
        scale = 2 * m;
        rsp = cs.ToRGBCoeffs(scale != 0 ? rgb / scale : new RGB(0, 0, 0));
    }

    public override Float Evaluate(Float lambda)
    {
        if (illuminant is null)
            return 0;
        return scale * rsp.Evaluate(lambda) * illuminant.Evaluate(lambda);
    }

    public override Float MaxValue()
    {
        if (illuminant is null)
            return 0;
        return scale * rsp.MaxValue() * illuminant.MaxValue();
    }

    public DenselySampledSpectrum? Illuminant() => illuminant;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public override SampledSpectrum Sample(in SampledWavelengths lambda)
    {
        if (illuminant is null || scale == 0)
            return new SampledSpectrum(0);
        return (scale * rsp.Sample(lambda)) * illuminant.Sample(lambda);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SampledSpectrum Sample(RGBColorSpace cs, RGB rgb, in SampledWavelengths lambda)
    {
        Float m = Max(rgb.r, Max(rgb.g, rgb.b));
        if (m == 0)
            return new SampledSpectrum(0f);
        Float scale = 2 * m;
        RGBSigmoidPolynomial rsp = cs.ToRGBCoeffs(rgb / scale);
        return (scale * rsp.Sample(lambda)) * cs.illuminant.Sample(lambda);
    }

    public override string ToString() =>
        FormattableString.Invariant(
            $"[ RGBIlluminantSpectrum: rsp: {rsp} scale: {scale} illuminant: {illuminant?.ToString() ?? "(nullptr)"} ]");
}

// Spectral Data Definitions
public static partial class Spectra
{
    public static DenselySampledSpectrum D(Float temperature)
    {
        // Convert temperature to CCT
        Float cct = temperature * 1.4388f / 1.4380f;
        if (cct < 4000)
        {
            // CIE D ill-defined, use blackbody
            BlackbodySpectrum bb = new BlackbodySpectrum(cct);
            DenselySampledSpectrum blackbody = DenselySampledSpectrum.SampleFunction(
                lambda => bb.Evaluate(lambda));

            return blackbody;
        }

        // Convert CCT to xy
        Float x;
        if (cct <= 7000)
            x = -4.607f * 1e9f / Pow(cct, 3) + 2.9678f * 1e6f / Sqr(cct) +
                0.09911f * 1e3f / cct + 0.244063f;
        else
            x = -2.0064f * 1e9f / Pow(cct, 3) + 1.9018f * 1e6f / Sqr(cct) +
                0.24748f * 1e3f / cct + 0.23704f;
        Float y = -3 * x * x + 2.870f * x - 0.275f;

        // Interpolate D spectrum
        Float M = 0.0241f + 0.2562f * x - 0.7341f * y;
        Float M1 = (-1.3515f - 1.7703f * x + 5.9114f * y) / M;
        Float M2 = (0.0300f - 31.4424f * x + 30.0717f * y) / M;

        Float[] values = new Float[nCIES];
        for (int i = 0; i < nCIES; ++i)
            values[i] = (Float)((CIE_S0[i] + CIE_S1[i] * M1 + CIE_S2[i] * M2) * 0.01);

        PiecewiseLinearSpectrum dpls = new PiecewiseLinearSpectrum(CIE_S_lambda, values);
        return new DenselySampledSpectrum(dpls);
    }

    private static readonly DenselySampledSpectrum x, y, z;
#if PBRT_FLOAT_AS_DOUBLE
    internal static readonly Vector256<double>[] cieXYZ;
#else
    internal static readonly Vector128<float>[] cieXYZ;
#endif

    // std::map in pbrt: FindMatchingNamedSpectrum() returns the first match in
    // key order.
    internal static readonly SortedDictionary<string, Spectrum> namedSpectra = new(StringComparer.Ordinal);

    public static DenselySampledSpectrum X() => x;
    public static DenselySampledSpectrum Y() => y;
    public static DenselySampledSpectrum Z() => z;

    // Spectra::Init()
    static Spectra()
    {
        PiecewiseLinearSpectrum xpls = new(CIE_lambda, CIE_X);
        x = new DenselySampledSpectrum(xpls);

        PiecewiseLinearSpectrum ypls = new(CIE_lambda, CIE_Y);
        y = new DenselySampledSpectrum(ypls);

        PiecewiseLinearSpectrum zpls = new(CIE_lambda, CIE_Z);
        z = new DenselySampledSpectrum(zpls);

        Float[] xv = x.Values, yv = y.Values, zv = z.Values;
        int nCie = xv.Length;
#if PBRT_FLOAT_AS_DOUBLE
        cieXYZ = new Vector256<double>[nCie];
        for (int i = 0; i < nCie; ++i)
            cieXYZ[i] = Vector256.Create(xv[i], yv[i], zv[i], 0.0);
#else
        cieXYZ = new Vector128<float>[nCie];
        for (int i = 0; i < nCie; ++i)
            cieXYZ[i] = Vector128.Create(xv[i], yv[i], zv[i], 0f);
#endif

        Spectrum illuma = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_A, true);
        Spectrum illumd50 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_D5000, true);
        Spectrum illumacesd60 = PiecewiseLinearSpectrum.FromInterleaved(ACES_Illum_D60, true);
        Spectrum illumd65 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_D6500, true);
        Spectrum illumf1 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F1, true);
        Spectrum illumf2 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F2, true);
        Spectrum illumf3 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F3, true);
        Spectrum illumf4 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F4, true);
        Spectrum illumf5 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F5, true);
        Spectrum illumf6 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F6, true);
        Spectrum illumf7 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F7, true);
        Spectrum illumf8 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F8, true);
        Spectrum illumf9 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F9, true);
        Spectrum illumf10 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F10, true);
        Spectrum illumf11 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F11, true);
        Spectrum illumf12 = PiecewiseLinearSpectrum.FromInterleaved(CIE_Illum_F12, true);

        Spectrum ageta = PiecewiseLinearSpectrum.FromInterleaved(Ag_eta, false);
        Spectrum agk = PiecewiseLinearSpectrum.FromInterleaved(Ag_k, false);
        Spectrum aleta = PiecewiseLinearSpectrum.FromInterleaved(Al_eta, false);
        Spectrum alk = PiecewiseLinearSpectrum.FromInterleaved(Al_k, false);
        Spectrum aueta = PiecewiseLinearSpectrum.FromInterleaved(Au_eta, false);
        Spectrum auk = PiecewiseLinearSpectrum.FromInterleaved(Au_k, false);
        Spectrum cueta = PiecewiseLinearSpectrum.FromInterleaved(Cu_eta, false);
        Spectrum cuk = PiecewiseLinearSpectrum.FromInterleaved(Cu_k, false);
        Spectrum cuzneta = PiecewiseLinearSpectrum.FromInterleaved(CuZn_eta, false);
        Spectrum cuznk = PiecewiseLinearSpectrum.FromInterleaved(CuZn_k, false);
        Spectrum mgoeta = PiecewiseLinearSpectrum.FromInterleaved(MgO_eta, false);
        Spectrum mgok = PiecewiseLinearSpectrum.FromInterleaved(MgO_k, false);
        Spectrum tio2eta = PiecewiseLinearSpectrum.FromInterleaved(TiO2_eta, false);
        Spectrum tio2k = PiecewiseLinearSpectrum.FromInterleaved(TiO2_k, false);
        Spectrum glassbk7eta = PiecewiseLinearSpectrum.FromInterleaved(GlassBK7_eta, false);
        Spectrum glassbaf10eta = PiecewiseLinearSpectrum.FromInterleaved(GlassBAF10_eta, false);
        Spectrum glassfk51aeta = PiecewiseLinearSpectrum.FromInterleaved(GlassFK51A_eta, false);
        Spectrum glasslasf9eta = PiecewiseLinearSpectrum.FromInterleaved(GlassLASF9_eta, false);
        Spectrum glasssf5eta = PiecewiseLinearSpectrum.FromInterleaved(GlassSF5_eta, false);
        Spectrum glasssf10eta = PiecewiseLinearSpectrum.FromInterleaved(GlassSF10_eta, false);
        Spectrum glasssf11eta = PiecewiseLinearSpectrum.FromInterleaved(GlassSF11_eta, false);

        namedSpectra.Add("glass-BK7", glassbk7eta);
        namedSpectra.Add("glass-BAF10", glassbaf10eta);
        namedSpectra.Add("glass-FK51A", glassfk51aeta);
        namedSpectra.Add("glass-LASF9", glasslasf9eta);
        namedSpectra.Add("glass-F5", glasssf5eta);
        namedSpectra.Add("glass-F10", glasssf10eta);
        namedSpectra.Add("glass-F11", glasssf11eta);

        namedSpectra.Add("metal-Ag-eta", ageta);
        namedSpectra.Add("metal-Ag-k", agk);
        namedSpectra.Add("metal-Al-eta", aleta);
        namedSpectra.Add("metal-Al-k", alk);
        namedSpectra.Add("metal-Au-eta", aueta);
        namedSpectra.Add("metal-Au-k", auk);
        namedSpectra.Add("metal-Cu-eta", cueta);
        namedSpectra.Add("metal-Cu-k", cuk);
        namedSpectra.Add("metal-CuZn-eta", cuzneta);
        namedSpectra.Add("metal-CuZn-k", cuznk);
        namedSpectra.Add("metal-MgO-eta", mgoeta);
        namedSpectra.Add("metal-MgO-k", mgok);
        namedSpectra.Add("metal-TiO2-eta", tio2eta);
        namedSpectra.Add("metal-TiO2-k", tio2k);

        namedSpectra.Add("stdillum-A", illuma);
        namedSpectra.Add("stdillum-D50", illumd50);
        namedSpectra.Add("stdillum-D65", illumd65);
        namedSpectra.Add("stdillum-F1", illumf1);
        namedSpectra.Add("stdillum-F2", illumf2);
        namedSpectra.Add("stdillum-F3", illumf3);
        namedSpectra.Add("stdillum-F4", illumf4);
        namedSpectra.Add("stdillum-F5", illumf5);
        namedSpectra.Add("stdillum-F6", illumf6);
        namedSpectra.Add("stdillum-F7", illumf7);
        namedSpectra.Add("stdillum-F8", illumf8);
        namedSpectra.Add("stdillum-F9", illumf9);
        namedSpectra.Add("stdillum-F10", illumf10);
        namedSpectra.Add("stdillum-F11", illumf11);
        namedSpectra.Add("stdillum-F12", illumf12);

        namedSpectra.Add("illum-acesD60", illumacesd60);

        // Camera sensor response curves: (name, table) pairs.
        void addCamera(string name, ReadOnlySpan<Float> r, ReadOnlySpan<Float> g, ReadOnlySpan<Float> b)
        {
            namedSpectra.Add(name + "_r", PiecewiseLinearSpectrum.FromInterleaved(r, false));
            namedSpectra.Add(name + "_g", PiecewiseLinearSpectrum.FromInterleaved(g, false));
            namedSpectra.Add(name + "_b", PiecewiseLinearSpectrum.FromInterleaved(b, false));
        }
        addCamera("canon_eos_100d", canon_eos_100d_r, canon_eos_100d_g, canon_eos_100d_b);
        addCamera("canon_eos_1dx_mkii", canon_eos_1dx_mkii_r, canon_eos_1dx_mkii_g, canon_eos_1dx_mkii_b);
        addCamera("canon_eos_200d", canon_eos_200d_r, canon_eos_200d_g, canon_eos_200d_b);
        addCamera("canon_eos_200d_mkii", canon_eos_200d_mkii_r, canon_eos_200d_mkii_g, canon_eos_200d_mkii_b);
        addCamera("canon_eos_5d", canon_eos_5d_r, canon_eos_5d_g, canon_eos_5d_b);
        addCamera("canon_eos_5d_mkii", canon_eos_5d_mkii_r, canon_eos_5d_mkii_g, canon_eos_5d_mkii_b);
        addCamera("canon_eos_5d_mkiii", canon_eos_5d_mkiii_r, canon_eos_5d_mkiii_g, canon_eos_5d_mkiii_b);
        addCamera("canon_eos_5d_mkiv", canon_eos_5d_mkiv_r, canon_eos_5d_mkiv_g, canon_eos_5d_mkiv_b);
        addCamera("canon_eos_5ds", canon_eos_5ds_r, canon_eos_5ds_g, canon_eos_5ds_b);
        addCamera("canon_eos_m", canon_eos_m_r, canon_eos_m_g, canon_eos_m_b);
        addCamera("hasselblad_l1d_20c", hasselblad_l1d_20c_r, hasselblad_l1d_20c_g, hasselblad_l1d_20c_b);
        addCamera("nikon_d810", nikon_d810_r, nikon_d810_g, nikon_d810_b);
        addCamera("nikon_d850", nikon_d850_r, nikon_d850_g, nikon_d850_b);
        addCamera("sony_ilce_6400", sony_ilce_6400_r, sony_ilce_6400_g, sony_ilce_6400_b);
        addCamera("sony_ilce_7m3", sony_ilce_7m3_r, sony_ilce_7m3_g, sony_ilce_7m3_b);
        addCamera("sony_ilce_7rm3", sony_ilce_7rm3_r, sony_ilce_7rm3_g, sony_ilce_7rm3_b);
        addCamera("sony_ilce_9", sony_ilce_9_r, sony_ilce_9_g, sony_ilce_9_b);
    }
}
