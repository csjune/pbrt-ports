// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of SquareMatrix<N> from src/pbrt/util/math.h and math.cpp.
//
// C# has no integer template parameters, so the sizes pbrt actually uses
// are separate structs: SquareMatrix3 and SquareMatrix4. m[i][j] in pbrt is
// m[i, j] here.
//
// NOTE: like pbrt's default constructor, `new SquareMatrix4()` is the
// identity, but `default(SquareMatrix4)` (and zero-initialized fields and
// arrays) is the zero matrix.

using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

[InlineArray(9)]
internal struct FloatBuffer9
{
    private Float e0;
}

[InlineArray(16)]
internal struct FloatBuffer16
{
    private Float e0;
}

// SquareMatrix<3> Definition
public struct SquareMatrix3 : IEquatable<SquareMatrix3>
{
    public const int N = 3;
    private FloatBuffer9 m;

    // SquareMatrix Public Methods
    public static SquareMatrix3 Zero() => default;

    public SquareMatrix3()
    {
        m[0] = m[4] = m[8] = 1;
    }

    public SquareMatrix3(Float m00, Float m01, Float m02,
                         Float m10, Float m11, Float m12,
                         Float m20, Float m21, Float m22)
    {
        m[0] = m00; m[1] = m01; m[2] = m02;
        m[3] = m10; m[4] = m11; m[5] = m12;
        m[6] = m20; m[7] = m21; m[8] = m22;
    }

    public SquareMatrix3(ReadOnlySpan<Float> t)
    {
        CHECK_EQ(N * N, t.Length);
        t.CopyTo(m);
    }

    public SquareMatrix3(Float[,] mat)
    {
        for (int i = 0; i < N; ++i)
            for (int j = 0; j < N; ++j)
                this[i, j] = mat[i, j];
    }

    public static SquareMatrix3 Diag(Float d0, Float d1, Float d2)
    {
        SquareMatrix3 r = Zero();
        r[0, 0] = d0;
        r[1, 1] = d1;
        r[2, 2] = d2;
        return r;
    }

    public Float this[int i, int j]
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        readonly get => m[i * N + j];
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        set => m[i * N + j] = value;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static SquareMatrix3 RotateFromToMatrix(Vector3f from, Vector3f to)
    {
        // Compute intermediate vector for Householder reflection (matches Util.RotateFromToMatrix)
        Vector3f refl;
        if (FMath.Abs(from.x) < 0.72f && FMath.Abs(to.x) < 0.72f)
            refl = new Vector3f(1, 0, 0);
        else if (FMath.Abs(from.y) < 0.72f && FMath.Abs(to.y) < 0.72f)
            refl = new Vector3f(0, 1, 0);
        else
            refl = new Vector3f(0, 0, 1);

        Vector3f u = refl - from, v = refl - to;
        Float uu = Dot(u, u), vv = Dot(v, v);
        Float invUU = 2 / uu, invVV = 2 / vv;
        Float uvScale = 4 * Dot(u, v) / (uu * vv);
        SquareMatrix3 r = default;
        r[0, 0] = 1 - invUU * u.x * u.x - invVV * v.x * v.x + uvScale * v.x * u.x;
        r[0, 1] = -invUU * u.x * u.y - invVV * v.x * v.y + uvScale * v.x * u.y;
        r[0, 2] = -invUU * u.x * u.z - invVV * v.x * v.z + uvScale * v.x * u.z;
        r[1, 0] = -invUU * u.y * u.x - invVV * v.y * v.x + uvScale * v.y * u.x;
        r[1, 1] = 1 - invUU * u.y * u.y - invVV * v.y * v.y + uvScale * v.y * u.y;
        r[1, 2] = -invUU * u.y * u.z - invVV * v.y * v.z + uvScale * v.y * u.z;
        r[2, 0] = -invUU * u.z * u.x - invVV * v.z * v.x + uvScale * v.z * u.x;
        r[2, 1] = -invUU * u.z * u.y - invVV * v.z * v.y + uvScale * v.z * u.y;
        r[2, 2] = 1 - invUU * u.z * u.z - invVV * v.z * v.z + uvScale * v.z * u.z;
        return r;
    }

    public static SquareMatrix3 operator +(in SquareMatrix3 a, in SquareMatrix3 b)
    {
        SquareMatrix3 r = default;
        for (int i = 0; i < N * N; ++i)
            r.m[i] = a.m[i] + b.m[i];
        return r;
    }

    public static SquareMatrix3 operator *(in SquareMatrix3 a, Float s)
    {
        SquareMatrix3 r = default;
        for (int i = 0; i < N * N; ++i)
            r.m[i] = a.m[i] * s;
        return r;
    }

    public static SquareMatrix3 operator *(Float s, in SquareMatrix3 a) => a * s;

    public static SquareMatrix3 operator /(in SquareMatrix3 a, Float s)
    {
        DCHECK_NE(s, 0);
        SquareMatrix3 r = default;
        for (int i = 0; i < N * N; ++i)
            r.m[i] = a.m[i] / s;
        return r;
    }

    // pbrt's 3x3 and 4x4 specializations of operator* that use InnerProduct()
    // actually specialize the matrix-vector operator*(SquareMatrix<N>, T)
    // template, so matrix products use the generic FMA loop.
    public static SquareMatrix3 operator *(in SquareMatrix3 m1, in SquareMatrix3 m2)
    {
        SquareMatrix3 r = default;
        for (int i = 0; i < N; ++i)
            for (int j = 0; j < N; ++j)
            {
                Float v = m1[i, 0] * m2[0, j];
                v = FMA(m1[i, 1], m2[1, j], v);
                r[i, j] = FMA(m1[i, 2], m2[2, j], v);
            }
        return r;
    }

    public static bool operator ==(in SquareMatrix3 a, in SquareMatrix3 b)
    {
        for (int i = 0; i < N * N; ++i)
            if (a.m[i] != b.m[i])
                return false;
        return true;
    }

    public static bool operator !=(in SquareMatrix3 a, in SquareMatrix3 b) => !(a == b);

    // Lexicographic ordering, as in pbrt.
    public static bool operator <(in SquareMatrix3 a, in SquareMatrix3 b)
    {
        for (int i = 0; i < N * N; ++i)
        {
            if (a.m[i] < b.m[i])
                return true;
            if (a.m[i] > b.m[i])
                return false;
        }
        return false;
    }

    public static bool operator >(in SquareMatrix3 a, in SquareMatrix3 b) => b < a;

    public readonly bool Equals(SquareMatrix3 other) => this == other;
    public override readonly bool Equals(object? obj) => obj is SquareMatrix3 other && this == other;
    public override readonly int GetHashCode()
    {
        HashCode h = default;
        for (int i = 0; i < N * N; ++i)
            h.Add(m[i]);
        return h.ToHashCode();
    }

    public readonly bool IsIdentity()
    {
        for (int i = 0; i < N; ++i)
            for (int j = 0; j < N; ++j)
            {
                if (i == j)
                {
                    if (this[i, j] != 1)
                        return false;
                }
                else if (this[i, j] != 0)
                    return false;
            }
        return true;
    }

    public override readonly string ToString() => Util.SquareMatrixToString(m, N);
}

// SquareMatrix<4> Definition
public struct SquareMatrix4 : IEquatable<SquareMatrix4>
{
    public const int N = 4;
    private FloatBuffer16 m;

    // SquareMatrix Public Methods
    public static SquareMatrix4 Zero() => default;

    internal readonly bool IsFinite()
    {
        for (int i = 0; i < N * N; ++i)
            if (!Float.IsFinite(m[i]))
                return false;
        return true;
    }

    public SquareMatrix4()
    {
        m[0] = m[5] = m[10] = m[15] = 1;
    }

    public SquareMatrix4(Float m00, Float m01, Float m02, Float m03,
                         Float m10, Float m11, Float m12, Float m13,
                         Float m20, Float m21, Float m22, Float m23,
                         Float m30, Float m31, Float m32, Float m33)
    {
        m[0] = m00; m[1] = m01; m[2] = m02; m[3] = m03;
        m[4] = m10; m[5] = m11; m[6] = m12; m[7] = m13;
        m[8] = m20; m[9] = m21; m[10] = m22; m[11] = m23;
        m[12] = m30; m[13] = m31; m[14] = m32; m[15] = m33;
    }

    public SquareMatrix4(ReadOnlySpan<Float> t)
    {
        CHECK_EQ(N * N, t.Length);
        t.CopyTo(m);
    }

    public SquareMatrix4(Float[,] mat)
    {
        for (int i = 0; i < N; ++i)
            for (int j = 0; j < N; ++j)
                this[i, j] = mat[i, j];
    }

    public static SquareMatrix4 Diag(Float d0, Float d1, Float d2, Float d3)
    {
        SquareMatrix4 r = Zero();
        r[0, 0] = d0;
        r[1, 1] = d1;
        r[2, 2] = d2;
        r[3, 3] = d3;
        return r;
    }

    public Float this[int i, int j]
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        readonly get => m[i * N + j];
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        set => m[i * N + j] = value;
    }

#if PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal readonly Vector256<double> Row(int i) =>
        Unsafe.Add(ref Unsafe.As<FloatBuffer16, Vector256<double>>(ref Unsafe.AsRef(in m)), i);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal void SetRow(int i, Vector256<double> v) =>
        Unsafe.Add(ref Unsafe.As<FloatBuffer16, Vector256<double>>(ref m), i) = v;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator +(in SquareMatrix4 a, in SquareMatrix4 b)
    {
        SquareMatrix4 r = default;
        r.SetRow(0, a.Row(0) + b.Row(0));
        r.SetRow(1, a.Row(1) + b.Row(1));
        r.SetRow(2, a.Row(2) + b.Row(2));
        r.SetRow(3, a.Row(3) + b.Row(3));
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator *(in SquareMatrix4 a, Float s)
    {
        Vector256<double> vs = Vector256.Create(s);
        SquareMatrix4 r = default;
        r.SetRow(0, a.Row(0) * vs);
        r.SetRow(1, a.Row(1) * vs);
        r.SetRow(2, a.Row(2) * vs);
        r.SetRow(3, a.Row(3) * vs);
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator *(Float s, in SquareMatrix4 a) => a * s;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator /(in SquareMatrix4 a, Float s)
    {
        DCHECK_NE(s, 0);
        Vector256<double> vs = Vector256.Create(s);
        SquareMatrix4 r = default;
        r.SetRow(0, a.Row(0) / vs);
        r.SetRow(1, a.Row(1) / vs);
        r.SetRow(2, a.Row(2) / vs);
        r.SetRow(3, a.Row(3) / vs);
        return r;
    }

    // (See SquareMatrix3's operator*: pbrt multiplies with the generic FMA
    // loop.)
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator *(in SquareMatrix4 m1, in SquareMatrix4 m2)
    {
        Vector256<double> b0 = m2.Row(0), b1 = m2.Row(1), b2 = m2.Row(2), b3 = m2.Row(3);
        SquareMatrix4 r = default;
        Vector256<double> v0 = b0 * m1[0, 0];
        v0 = SimdFma(Vector256.Create(m1[0, 1]), b1, v0);
        v0 = SimdFma(Vector256.Create(m1[0, 2]), b2, v0);
        r.SetRow(0, SimdFma(Vector256.Create(m1[0, 3]), b3, v0));

        Vector256<double> v1 = b0 * m1[1, 0];
        v1 = SimdFma(Vector256.Create(m1[1, 1]), b1, v1);
        v1 = SimdFma(Vector256.Create(m1[1, 2]), b2, v1);
        r.SetRow(1, SimdFma(Vector256.Create(m1[1, 3]), b3, v1));

        Vector256<double> v2 = b0 * m1[2, 0];
        v2 = SimdFma(Vector256.Create(m1[2, 1]), b1, v2);
        v2 = SimdFma(Vector256.Create(m1[2, 2]), b2, v2);
        r.SetRow(2, SimdFma(Vector256.Create(m1[2, 3]), b3, v2));

        Vector256<double> v3 = b0 * m1[3, 0];
        v3 = SimdFma(Vector256.Create(m1[3, 1]), b1, v3);
        v3 = SimdFma(Vector256.Create(m1[3, 2]), b2, v3);
        r.SetRow(3, SimdFma(Vector256.Create(m1[3, 3]), b3, v3));
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator ==(in SquareMatrix4 a, in SquareMatrix4 b) =>
        (Vector256.Equals(a.Row(0), b.Row(0)) &
         Vector256.Equals(a.Row(1), b.Row(1)) &
         Vector256.Equals(a.Row(2), b.Row(2)) &
         Vector256.Equals(a.Row(3), b.Row(3))).ExtractMostSignificantBits() == 0xFu;
#else
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal readonly Vector128<float> Row(int i) =>
        Unsafe.Add(ref Unsafe.As<FloatBuffer16, Vector128<float>>(ref Unsafe.AsRef(in m)), i);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal void SetRow(int i, Vector128<float> v) =>
        Unsafe.Add(ref Unsafe.As<FloatBuffer16, Vector128<float>>(ref m), i) = v;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator +(in SquareMatrix4 a, in SquareMatrix4 b)
    {
        SquareMatrix4 r = default;
        r.SetRow(0, a.Row(0) + b.Row(0));
        r.SetRow(1, a.Row(1) + b.Row(1));
        r.SetRow(2, a.Row(2) + b.Row(2));
        r.SetRow(3, a.Row(3) + b.Row(3));
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator *(in SquareMatrix4 a, Float s)
    {
        Vector128<float> vs = Vector128.Create(s);
        SquareMatrix4 r = default;
        r.SetRow(0, a.Row(0) * vs);
        r.SetRow(1, a.Row(1) * vs);
        r.SetRow(2, a.Row(2) * vs);
        r.SetRow(3, a.Row(3) * vs);
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator *(Float s, in SquareMatrix4 a) => a * s;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator /(in SquareMatrix4 a, Float s)
    {
        DCHECK_NE(s, 0);
        Vector128<float> vs = Vector128.Create(s);
        SquareMatrix4 r = default;
        r.SetRow(0, a.Row(0) / vs);
        r.SetRow(1, a.Row(1) / vs);
        r.SetRow(2, a.Row(2) / vs);
        r.SetRow(3, a.Row(3) / vs);
        return r;
    }

    // (See SquareMatrix3's operator*: pbrt multiplies with the generic FMA
    // loop.)
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 operator *(in SquareMatrix4 m1, in SquareMatrix4 m2)
    {
        Vector128<float> b0 = m2.Row(0), b1 = m2.Row(1), b2 = m2.Row(2), b3 = m2.Row(3);
        SquareMatrix4 r = default;
        Vector128<float> v0 = b0 * m1[0, 0];
        v0 = SimdFma(Vector128.Create(m1[0, 1]), b1, v0);
        v0 = SimdFma(Vector128.Create(m1[0, 2]), b2, v0);
        r.SetRow(0, SimdFma(Vector128.Create(m1[0, 3]), b3, v0));

        Vector128<float> v1 = b0 * m1[1, 0];
        v1 = SimdFma(Vector128.Create(m1[1, 1]), b1, v1);
        v1 = SimdFma(Vector128.Create(m1[1, 2]), b2, v1);
        r.SetRow(1, SimdFma(Vector128.Create(m1[1, 3]), b3, v1));

        Vector128<float> v2 = b0 * m1[2, 0];
        v2 = SimdFma(Vector128.Create(m1[2, 1]), b1, v2);
        v2 = SimdFma(Vector128.Create(m1[2, 2]), b2, v2);
        r.SetRow(2, SimdFma(Vector128.Create(m1[2, 3]), b3, v2));

        Vector128<float> v3 = b0 * m1[3, 0];
        v3 = SimdFma(Vector128.Create(m1[3, 1]), b1, v3);
        v3 = SimdFma(Vector128.Create(m1[3, 2]), b2, v3);
        r.SetRow(3, SimdFma(Vector128.Create(m1[3, 3]), b3, v3));
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool operator ==(in SquareMatrix4 a, in SquareMatrix4 b) =>
        (Vector128.Equals(a.Row(0), b.Row(0)) &
         Vector128.Equals(a.Row(1), b.Row(1)) &
         Vector128.Equals(a.Row(2), b.Row(2)) &
         Vector128.Equals(a.Row(3), b.Row(3))).ExtractMostSignificantBits() == 0xFu;
#endif

    public static bool operator !=(in SquareMatrix4 a, in SquareMatrix4 b) => !(a == b);

    // Lexicographic ordering, as in pbrt.
    public static bool operator <(in SquareMatrix4 a, in SquareMatrix4 b)
    {
        for (int i = 0; i < N * N; ++i)
        {
            if (a.m[i] < b.m[i])
                return true;
            if (a.m[i] > b.m[i])
                return false;
        }
        return false;
    }

    public static bool operator >(in SquareMatrix4 a, in SquareMatrix4 b) => b < a;

    public readonly bool Equals(SquareMatrix4 other) => this == other;
    public override readonly bool Equals(object? obj) => obj is SquareMatrix4 other && this == other;
    public override readonly int GetHashCode()
    {
        HashCode h = default;
        for (int i = 0; i < N * N; ++i)
            h.Add(m[i]);
        return h.ToHashCode();
    }

    public readonly bool IsIdentity()
    {
        for (int i = 0; i < N; ++i)
            for (int j = 0; j < N; ++j)
            {
                if (i == j)
                {
                    if (this[i, j] != 1)
                        return false;
                }
                else if (this[i, j] != 0)
                    return false;
            }
        return true;
    }

    public override readonly string ToString() => Util.SquareMatrixToString(m, N);

}

public static partial class Util
{
    internal static string SquareMatrixToString(ReadOnlySpan<Float> m, int n)
    {
        var s = new System.Text.StringBuilder("[ [");
        for (int i = 0; i < n; ++i)
        {
            for (int j = 0; j < n; ++j)
            {
                s.Append(' ').Append(FloatToString(m[i * n + j]));
                if (j < n - 1)
                    s.Append(',');
                else
                    s.Append(" ]");
            }
            if (i < n - 1)
                s.Append(", [");
        }
        s.Append(" ]");
        return s.ToString();
    }

    // SquareMatrix Inline Functions
    public static SquareMatrix3 Transpose(in SquareMatrix3 m)
    {
        SquareMatrix3 r = default;
        for (int i = 0; i < SquareMatrix3.N; ++i)
            for (int j = 0; j < SquareMatrix3.N; ++j)
                r[i, j] = m[j, i];
        return r;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static SquareMatrix4 Transpose(in SquareMatrix4 m)
    {
        SquareMatrix4 r = default;
#if PBRT_FLOAT_AS_DOUBLE
        if (Avx.IsSupported)
        {
            Vector256<double> r0 = m.Row(0), r1 = m.Row(1), r2 = m.Row(2), r3 = m.Row(3);
            Vector256<double> t0 = Avx.UnpackLow(r0, r1);
            Vector256<double> t1 = Avx.UnpackHigh(r0, r1);
            Vector256<double> t2 = Avx.UnpackLow(r2, r3);
            Vector256<double> t3 = Avx.UnpackHigh(r2, r3);
            r.SetRow(0, Avx.Permute2x128(t0, t2, 0x20));
            r.SetRow(1, Avx.Permute2x128(t1, t3, 0x20));
            r.SetRow(2, Avx.Permute2x128(t0, t2, 0x31));
            r.SetRow(3, Avx.Permute2x128(t1, t3, 0x31));
            return r;
        }
#else
        if (Sse.IsSupported)
        {
            Vector128<float> r0 = m.Row(0), r1 = m.Row(1), r2 = m.Row(2), r3 = m.Row(3);
            Vector128<float> t0 = Sse.UnpackLow(r0, r1);
            Vector128<float> t1 = Sse.UnpackHigh(r0, r1);
            Vector128<float> t2 = Sse.UnpackLow(r2, r3);
            Vector128<float> t3 = Sse.UnpackHigh(r2, r3);
            r.SetRow(0, Sse.MoveLowToHigh(t0, t2));
            r.SetRow(1, Sse.MoveHighToLow(t2, t0));
            r.SetRow(2, Sse.MoveLowToHigh(t1, t3));
            r.SetRow(3, Sse.MoveHighToLow(t3, t1));
            return r;
        }
#endif
        for (int i = 0; i < SquareMatrix4.N; ++i)
            for (int j = 0; j < SquareMatrix4.N; ++j)
                r[i, j] = m[j, i];
        return r;
    }

    public static Float Determinant(in SquareMatrix3 m)
    {
        Float minor12 = DifferenceOfProducts(m[1, 1], m[2, 2], m[1, 2], m[2, 1]);
        Float minor02 = DifferenceOfProducts(m[1, 0], m[2, 2], m[1, 2], m[2, 0]);
        Float minor01 = DifferenceOfProducts(m[1, 0], m[2, 1], m[1, 1], m[2, 0]);
        return FMA(m[0, 2], minor01, DifferenceOfProducts(m[0, 0], minor12, m[0, 1], minor02));
    }

    public static Float Determinant(in SquareMatrix4 m)
    {
        Float s0 = DifferenceOfProducts(m[0, 0], m[1, 1], m[1, 0], m[0, 1]);
        Float s1 = DifferenceOfProducts(m[0, 0], m[1, 2], m[1, 0], m[0, 2]);
        Float s2 = DifferenceOfProducts(m[0, 0], m[1, 3], m[1, 0], m[0, 3]);

        Float s3 = DifferenceOfProducts(m[0, 1], m[1, 2], m[1, 1], m[0, 2]);
        Float s4 = DifferenceOfProducts(m[0, 1], m[1, 3], m[1, 1], m[0, 3]);
        Float s5 = DifferenceOfProducts(m[0, 2], m[1, 3], m[1, 2], m[0, 3]);

        Float c0 = DifferenceOfProducts(m[2, 0], m[3, 1], m[3, 0], m[2, 1]);
        Float c1 = DifferenceOfProducts(m[2, 0], m[3, 2], m[3, 0], m[2, 2]);
        Float c2 = DifferenceOfProducts(m[2, 0], m[3, 3], m[3, 0], m[2, 3]);

        Float c3 = DifferenceOfProducts(m[2, 1], m[3, 2], m[3, 1], m[2, 2]);
        Float c4 = DifferenceOfProducts(m[2, 1], m[3, 3], m[3, 1], m[2, 3]);
        Float c5 = DifferenceOfProducts(m[2, 2], m[3, 3], m[3, 2], m[2, 3]);

        return (DifferenceOfProducts(s0, c5, s1, c4) + DifferenceOfProducts(s2, c3, -s3, c2) +
                DifferenceOfProducts(s5, c0, s4, c1));
    }

    public static SquareMatrix3? Inverse(in SquareMatrix3 m)
    {
        Float det = Determinant(m);
        if (det == 0)
            return null;
        Float invDet = 1 / det;

        SquareMatrix3 r = default;

        r[0, 0] = invDet * DifferenceOfProducts(m[1, 1], m[2, 2], m[1, 2], m[2, 1]);
        r[1, 0] = invDet * DifferenceOfProducts(m[1, 2], m[2, 0], m[1, 0], m[2, 2]);
        r[2, 0] = invDet * DifferenceOfProducts(m[1, 0], m[2, 1], m[1, 1], m[2, 0]);
        r[0, 1] = invDet * DifferenceOfProducts(m[0, 2], m[2, 1], m[0, 1], m[2, 2]);
        r[1, 1] = invDet * DifferenceOfProducts(m[0, 0], m[2, 2], m[0, 2], m[2, 0]);
        r[2, 1] = invDet * DifferenceOfProducts(m[0, 1], m[2, 0], m[0, 0], m[2, 1]);
        r[0, 2] = invDet * DifferenceOfProducts(m[0, 1], m[1, 2], m[0, 2], m[1, 1]);
        r[1, 2] = invDet * DifferenceOfProducts(m[0, 2], m[1, 0], m[0, 0], m[1, 2]);
        r[2, 2] = invDet * DifferenceOfProducts(m[0, 0], m[1, 1], m[0, 1], m[1, 0]);

        return r;
    }

    // Balance columns and rows in one step. Applying the column scale
    // first can underflow entries in a row with a much smaller magnitude.
    internal static bool BalanceLinearPart(ref SquareMatrix3 m, Span<int> row, Span<int> col)
    {
        bool extreme = false;
        for (int i = 0; i < 3; ++i)
        {
            Float r = 0, c = 0;
            for (int j = 0; j < 3; ++j)
            {
                r = FMath.Max(r, FMath.Abs(m[i, j]));
                c = FMath.Max(c, FMath.Abs(m[j, i]));
            }
            extreme |= GeometryScale(r) != 1 || GeometryScale(c) != 1;
        }
        if (!extreme)
            return false;

        Span<int> exponents = stackalloc int[9];
        const int zero = -8192;
        for (int j = 0; j < 3; ++j)
        {
            int max = zero;
            for (int i = 0; i < 3; ++i)
            {
                Float value = m[i, j];
                if (!Float.IsFinite(value))
                    return false;
                if (value == 0)
                    continue;
                int exponent = Float.ILogB(value);
                exponents[i * 3 + j] = exponent;
                max = Math.Max(max, exponent);
            }
            col[j] = max == zero ? 0 : max;
        }
        for (int i = 0; i < 3; ++i)
        {
            int max = zero;
            for (int j = 0; j < 3; ++j)
                if (m[i, j] != 0)
                    max = Math.Max(max, exponents[i * 3 + j] - col[j]);
            row[i] = max == zero ? 0 : max;
            for (int j = 0; j < 3; ++j)
                m[i, j] = CpuMath.ScaleB(m[i, j], -row[i] - col[j]);
        }
        return true;
    }

    public static SquareMatrix4? Inverse(in SquareMatrix4 m)
    {
        if (m[3, 0] == 0 && m[3, 1] == 0 && m[3, 2] == 0 && m[3, 3] == 1)
        {
            SquareMatrix3 linear = new(m[0, 0], m[0, 1], m[0, 2], m[1, 0], m[1, 1], m[1, 2],
                                       m[2, 0], m[2, 1], m[2, 2]);
            Span<int> row = stackalloc int[3], col = stackalloc int[3];
            if (BalanceLinearPart(ref linear, row, col))
            {
                if (Inverse(linear) is not SquareMatrix3 inverse)
                    return null;
                SquareMatrix4 result = new();
                for (int i = 0; i < 3; ++i)
                {
                    for (int j = 0; j < 3; ++j)
                        result[i, j] = CpuMath.ScaleB(inverse[i, j], -col[i] - row[j]);
                    result[i, 3] = -InnerProduct(result[i, 0], m[0, 3], result[i, 1], m[1, 3],
                                                 result[i, 2], m[2, 3]);
                }
                return result;
            }
        }

        // Via: https://github.com/google/ion/blob/master/ion/math/matrixutils.cc,
        // (c) Google, Apache license.

        // For 4x4 do not compute the adjugate as the transpose of the cofactor
        // matrix, because this results in extra work. Several calculations can be
        // shared across the sub-determinants.
        //
        // This approach is explained in David Eberly's Geometric Tools book,
        // excerpted here:
        //   http://www.geometrictools.com/Documentation/LaplaceExpansionTheorem.pdf
        Float s0 = DifferenceOfProducts(m[0, 0], m[1, 1], m[1, 0], m[0, 1]);
        Float s1 = DifferenceOfProducts(m[0, 0], m[1, 2], m[1, 0], m[0, 2]);
        Float s2 = DifferenceOfProducts(m[0, 0], m[1, 3], m[1, 0], m[0, 3]);

        Float s3 = DifferenceOfProducts(m[0, 1], m[1, 2], m[1, 1], m[0, 2]);
        Float s4 = DifferenceOfProducts(m[0, 1], m[1, 3], m[1, 1], m[0, 3]);
        Float s5 = DifferenceOfProducts(m[0, 2], m[1, 3], m[1, 2], m[0, 3]);

        Float c0 = DifferenceOfProducts(m[2, 0], m[3, 1], m[3, 0], m[2, 1]);
        Float c1 = DifferenceOfProducts(m[2, 0], m[3, 2], m[3, 0], m[2, 2]);
        Float c2 = DifferenceOfProducts(m[2, 0], m[3, 3], m[3, 0], m[2, 3]);

        Float c3 = DifferenceOfProducts(m[2, 1], m[3, 2], m[3, 1], m[2, 2]);
        Float c4 = DifferenceOfProducts(m[2, 1], m[3, 3], m[3, 1], m[2, 3]);
        Float c5 = DifferenceOfProducts(m[2, 2], m[3, 3], m[3, 2], m[2, 3]);

        Float determinant = InnerProduct(s0, c5, -s1, c4, s2, c3, s3, c2, s5, c0, -s4, c1);
        if (determinant == 0)
            return null;
        Float s = 1 / determinant;

        return new SquareMatrix4(
            s * InnerProduct(m[1, 1], c5, m[1, 3], c3, -m[1, 2], c4),
            s * InnerProduct(-m[0, 1], c5, m[0, 2], c4, -m[0, 3], c3),
            s * InnerProduct(m[3, 1], s5, m[3, 3], s3, -m[3, 2], s4),
            s * InnerProduct(-m[2, 1], s5, m[2, 2], s4, -m[2, 3], s3),

            s * InnerProduct(-m[1, 0], c5, m[1, 2], c2, -m[1, 3], c1),
            s * InnerProduct(m[0, 0], c5, m[0, 3], c1, -m[0, 2], c2),
            s * InnerProduct(-m[3, 0], s5, m[3, 2], s2, -m[3, 3], s1),
            s * InnerProduct(m[2, 0], s5, m[2, 3], s1, -m[2, 2], s2),

            s * InnerProduct(m[1, 0], c4, m[1, 3], c0, -m[1, 1], c2),
            s * InnerProduct(-m[0, 0], c4, m[0, 1], c2, -m[0, 3], c0),
            s * InnerProduct(m[3, 0], s4, m[3, 3], s0, -m[3, 1], s2),
            s * InnerProduct(-m[2, 0], s4, m[2, 1], s2, -m[2, 3], s0),

            s * InnerProduct(-m[1, 0], c3, m[1, 1], c1, -m[1, 2], c0),
            s * InnerProduct(m[0, 0], c3, m[0, 2], c0, -m[0, 1], c1),
            s * InnerProduct(-m[3, 0], s3, m[3, 1], s1, -m[3, 2], s0),
            s * InnerProduct(m[2, 0], s3, m[2, 2], s0, -m[2, 1], s1));
    }

    public static SquareMatrix3 InvertOrExit(in SquareMatrix3 m)
    {
        SquareMatrix3? inv = Inverse(m);
        CHECK(inv.HasValue);
        return inv.Value;
    }

    public static SquareMatrix4 InvertOrExit(in SquareMatrix4 m)
    {
        SquareMatrix4? inv = Inverse(m);
        CHECK(inv.HasValue);
        return inv.Value;
    }

    // A is rows x 3, B is rows x 3.
    public static SquareMatrix3? LinearLeastSquares(Float[,] A, Float[,] B, int rows)
    {
        const int N = SquareMatrix3.N;
        SquareMatrix3 AtA = SquareMatrix3.Zero();
        SquareMatrix3 AtB = SquareMatrix3.Zero();

        for (int i = 0; i < N; ++i)
            for (int j = 0; j < N; ++j)
                for (int r = 0; r < rows; ++r)
                {
                    AtA[i, j] += A[r, i] * A[r, j];
                    AtB[i, j] += A[r, i] * B[r, j];
                }

        SquareMatrix3? AtAi = Inverse(AtA);
        if (!AtAi.HasValue)
            return null;
        return Transpose(AtAi.Value * AtB);
    }
}
