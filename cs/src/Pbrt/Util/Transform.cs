// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of the Transform class and functions in src/pbrt/util/transform.h
// and transform.cpp. AnimatedTransform is in AnimatedTransform.cs.
//
// Transform is an immutable class: pbrt mostly refers to transforms through
// pointers (shapes, primitives, cameras), and a class avoids both copying
// 128 bytes around and a zero-matrix default(Transform). pbrt's t(x) is
// t.Apply(x); the optional Float *tMax argument is a ref overload.
// Apply/ApplyInverse for Interaction and SurfaceInteraction are in
// Interaction.cs.

using System.Runtime.Intrinsics;

namespace Pbrt;

// Transform Definition
public sealed partial class Transform : IEquatable<Transform>
{
    // Transform Private Members
    private readonly SquareMatrix4 m, mInv;
    // Transposed columns of m and mInv for 4-wide SIMD point/vector transforms.
    private readonly SquareMatrix4 mT, mInvT;
    private readonly bool isIdentity;

    // Transform Public Methods
    public Transform()
    {
        m = new SquareMatrix4();
        mInv = new SquareMatrix4();
        mT = m;
        mInvT = mInv;
        isIdentity = true;
    }

    public Transform(in SquareMatrix4 m)
    {
        this.m = m;
        SquareMatrix4? inv = Inverse(m);
        if (inv.HasValue)
            mInv = inv.Value;
        else
        {
            // Initialize _mInv_ with not-a-number values
            SquareMatrix4 nan = default;
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    nan[i, j] = Float.NaN;
            mInv = nan;
        }
        mT = Transpose(this.m);
        mInvT = Transpose(mInv);
        isIdentity = this.m.IsIdentity();
    }

    public Transform(Float[,] mat) : this(new SquareMatrix4(mat)) { }

    public Transform(in SquareMatrix4 m, in SquareMatrix4 mInv)
    {
        this.m = m;
        this.mInv = mInv;
        mT = Transpose(m);
        mInvT = Transpose(mInv);
        isIdentity = this.m.IsIdentity() && this.mInv.IsIdentity();
    }

    public Transform(in Frame frame)
        : this(new SquareMatrix4(frame.x.x, frame.x.y, frame.x.z, 0, frame.y.x, frame.y.y,
                                 frame.y.z, 0, frame.z.x, frame.z.y, frame.z.z, 0, 0, 0, 0, 1)) { }

    public Transform(Quaternion q)
    {
        Float xx = q.v.x * q.v.x, yy = q.v.y * q.v.y, zz = q.v.z * q.v.z;
        Float xy = q.v.x * q.v.y, xz = q.v.x * q.v.z, yz = q.v.y * q.v.z;
        Float wx = q.v.x * q.w, wy = q.v.y * q.w, wz = q.v.z * q.w;

        SquareMatrix4 mi = new();
        mi[0, 0] = 1 - 2 * (yy + zz);
        mi[0, 1] = 2 * (xy + wz);
        mi[0, 2] = 2 * (xz - wy);
        mi[1, 0] = 2 * (xy - wz);
        mi[1, 1] = 1 - 2 * (xx + zz);
        mi[1, 2] = 2 * (yz + wx);
        mi[2, 0] = 2 * (xz + wy);
        mi[2, 1] = 2 * (yz - wx);
        mi[2, 2] = 1 - 2 * (xx + yy);
        mInv = mi;

        // Transpose since we are left-handed.  Ugh.
        m = Transpose(mInv);
        mT = mInv;
        mInvT = m;
        isIdentity = m.IsIdentity();
    }

    public ref readonly SquareMatrix4 GetMatrix() => ref m;
    public ref readonly SquareMatrix4 GetInverseMatrix() => ref mInv;

    public static bool operator ==(Transform? a, Transform? b) =>
        ReferenceEquals(a, b) || (a is not null && b is not null && a.m == b.m);
    public static bool operator !=(Transform? a, Transform? b) => !(a == b);
    public bool Equals(Transform? other) => this == other;
    public override bool Equals(object? obj) => obj is Transform other && this == other;
    // std::hash<Transform>: hashes the matrix bytes.
    public override int GetHashCode() => (int)Hash(m);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public bool IsIdentity() => isIdentity;

    public bool HasScale(Float tolerance = 1e-3f)
    {
        if (isIdentity)
            return false;
        Float la2 = LengthSquared(Apply(new Vector3f(1, 0, 0)));
        Float lb2 = LengthSquared(Apply(new Vector3f(0, 1, 0)));
        Float lc2 = LengthSquared(Apply(new Vector3f(0, 0, 1)));
        return FMath.Abs(la2 - 1) > tolerance || FMath.Abs(lb2 - 1) > tolerance ||
               FMath.Abs(lc2 - 1) > tolerance;
    }

    // Transform Inline Methods
    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Point3f Apply(Point3f p)
    {
        if (isIdentity)
            return new Point3f(p.x + 0, p.y + 0, p.z + 0);
        return ApplyPointCols(mT, p);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Point3f ApplyPointCols(in SquareMatrix4 mT, Point3f p)
    {
        // v4 adds translation last for forward points. Inverse points and
        // interval transforms intentionally use a different association.
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = mT.Row(0) * p.x + mT.Row(1) * p.y + mT.Row(2) * p.z + mT.Row(3);
#else
        Vector128<float> r = mT.Row(0) * p.x + mT.Row(1) * p.y + mT.Row(2) * p.z + mT.Row(3);
#endif
        Float wp = r.GetElement(3);
        if (wp == 1)
            return new Point3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
        else
            return new Point3f(r.GetElement(0), r.GetElement(1), r.GetElement(2)) / wp;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Vector3f Apply(Vector3f v)
    {
        // Even for identity the other two products can affect the sign of zero.
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = mT.Row(0) * v.x + mT.Row(1) * v.y + mT.Row(2) * v.z;
#else
        Vector128<float> r = mT.Row(0) * v.x + mT.Row(1) * v.y + mT.Row(2) * v.z;
#endif
        return new Vector3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Normal3f Apply(Normal3f n)
    {
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = (mInv.Row(0) * n.x + mInv.Row(1) * n.y) + mInv.Row(2) * n.z;
#else
        Vector128<float> r = (mInv.Row(0) * n.x + mInv.Row(1) * n.y) + mInv.Row(2) * n.z;
#endif
        return new Normal3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal static Point3fi ApplyPoint3fiCols(in SquareMatrix4 cols, Point3fi p)
    {
        Float x = (Float)p.x, y = (Float)p.y, z = (Float)p.z;
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> c0 = cols.Row(0), c1 = cols.Row(1), c2 = cols.Row(2), c3 = cols.Row(3);
        Vector256<double> t0 = c0 * x, t1 = c1 * y, t2 = c2 * z;
        Vector256<double> rp = (t0 + t1) + (t2 + c3);
        Vector256<double> errSum = ((Vector256.Abs(t0) + Vector256.Abs(t1)) + Vector256.Abs(t2)) + Vector256.Abs(c3);
        Vector256<double> ve;
        if (p.IsExact())
            ve = errSum * Gamma(3);
        else
        {
            Vector3f pInError = p.Error();
            Vector256<double> inErr = (Vector256.Abs(c0) * pInError.x + Vector256.Abs(c1) * pInError.y) +
                                      Vector256.Abs(c2) * pInError.z;
            ve = inErr * (Gamma(3) + 1) + errSum * Gamma(3);
        }
#else
        Vector128<float> c0 = cols.Row(0), c1 = cols.Row(1), c2 = cols.Row(2), c3 = cols.Row(3);
        Vector128<float> t0 = c0 * x, t1 = c1 * y, t2 = c2 * z;
        Vector128<float> rp = (t0 + t1) + (t2 + c3);
        Vector128<float> errSum = ((Vector128.Abs(t0) + Vector128.Abs(t1)) + Vector128.Abs(t2)) + Vector128.Abs(c3);
        Vector128<float> ve;
        if (p.IsExact())
            ve = errSum * Gamma(3);
        else
        {
            Vector3f pInError = p.Error();
            Vector128<float> inErr = (Vector128.Abs(c0) * pInError.x + Vector128.Abs(c1) * pInError.y) +
                                     Vector128.Abs(c2) * pInError.z;
            ve = inErr * (Gamma(3) + 1) + errSum * Gamma(3);
        }
#endif
        Float wp = rp.GetElement(3);
        Point3f pt = new(rp.GetElement(0), rp.GetElement(1), rp.GetElement(2));
        Vector3f pError = new(ve.GetElement(0), ve.GetElement(1), ve.GetElement(2));
        if (wp == 1)
            return new Point3fi(pt, pError);
        else
            return new Point3fi(pt, pError) / wp;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Point3fi Apply(Point3fi p) => ApplyPoint3fiCols(in mT, p);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal Point3fi ApplyInverseAsForward(Point3fi p) => ApplyPoint3fiCols(in mInvT, p);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public Vector3fi Apply(Vector3fi v)
    {
        // Even the identity transform adds a Gamma(3) error bound in v4.
        Float x = (Float)v.x, y = (Float)v.y, z = (Float)v.z;
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> c0 = mT.Row(0), c1 = mT.Row(1), c2 = mT.Row(2);
        Vector256<double> t0 = c0 * x, t1 = c1 * y, t2 = c2 * z;
        Vector256<double> errSum = (Vector256.Abs(t0) + Vector256.Abs(t1)) + Vector256.Abs(t2);
        Vector256<double> ve;
        if (v.IsExact())
            ve = errSum * Gamma(3);
        else
        {
            Vector3f vInError = v.Error();
            Vector256<double> inErr = (Vector256.Abs(c0) * vInError.x + Vector256.Abs(c1) * vInError.y) +
                                      Vector256.Abs(c2) * vInError.z;
            ve = inErr * (Gamma(3) + 1) + errSum * Gamma(3);
        }
        Vector256<double> rp = (t0 + t1) + t2;
#else
        Vector128<float> c0 = mT.Row(0), c1 = mT.Row(1), c2 = mT.Row(2);
        Vector128<float> t0 = c0 * x, t1 = c1 * y, t2 = c2 * z;
        Vector128<float> errSum = (Vector128.Abs(t0) + Vector128.Abs(t1)) + Vector128.Abs(t2);
        Vector128<float> ve;
        if (v.IsExact())
            ve = errSum * Gamma(3);
        else
        {
            Vector3f vInError = v.Error();
            Vector128<float> inErr = (Vector128.Abs(c0) * vInError.x + Vector128.Abs(c1) * vInError.y) +
                                     Vector128.Abs(c2) * vInError.z;
            ve = inErr * (Gamma(3) + 1) + errSum * Gamma(3);
        }
        Vector128<float> rp = (t0 + t1) + t2;
#endif
        return new Vector3fi(new Vector3f(rp.GetElement(0), rp.GetElement(1), rp.GetElement(2)),
                             new Vector3f(ve.GetElement(0), ve.GetElement(1), ve.GetElement(2)));
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Ray Apply(in Ray r)
    {
        Float tMax = 0;
        return Apply(r, ref tMax);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Ray ApplyRayCols(in SquareMatrix4 cols, in Ray r, ref Float tMax) =>
        ApplyRayCols(in cols, in r, ref tMax, out _);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Ray ApplyRayCols(in SquareMatrix4 cols, in Ray r, ref Float tMax, out Float offset)
    {
        Point3fi o = ApplyPoint3fiCols(in cols, new Point3fi(r.o));
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> rd = (cols.Row(0) * r.d.x + cols.Row(1) * r.d.y) + cols.Row(2) * r.d.z;
#else
        Vector128<float> rd = (cols.Row(0) * r.d.x + cols.Row(1) * r.d.y) + cols.Row(2) * r.d.z;
#endif
        Vector3f d = new(rd.GetElement(0), rd.GetElement(1), rd.GetElement(2));
        return OffsetRay(o, d, r, ref tMax, out offset);
    }

    // Only geometry queries can remove translation error from the exact
    // incoming origin. Keep ordinary point, camera and medium transforms intact.
    internal Ray ApplyGeometryRay(in Ray r, ref Float tMax, out Float offset) =>
        ApplyGeometryRayCols(in mT, in r, ref tMax, out offset);

    internal Ray ApplyInverseGeometryRay(in Ray r, ref Float tMax, out Float offset) =>
        ApplyGeometryRayCols(in mInvT, in r, ref tMax, out offset);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Ray ApplyGeometryRayCols(in SquareMatrix4 cols, in Ray r,
                                             ref Float tMax, out Float offset)
    {
        var c0 = cols.Row(0);
        var c1 = cols.Row(1);
        var c2 = cols.Row(2);
        var c3 = cols.Row(3);
        var x = c0 * r.o.x;
        var y = c1 * r.o.y;
        var z = c2 * r.o.z;
        var rp = (x + y) + (z + c3);
        var rd = (c0 * r.d.x + c1 * r.d.y) + c2 * r.d.z;
#if PBRT_FLOAT_AS_DOUBLE
        var err = ((Vector256.Abs(x) + Vector256.Abs(y)) + Vector256.Abs(z) + Vector256.Abs(c3)) * Gamma(3);
#else
        var err = ((Vector128.Abs(x) + Vector128.Abs(y)) + Vector128.Abs(z) + Vector128.Abs(c3)) * Gamma(3);
#endif
        Point3f p = new(rp.GetElement(0), rp.GetElement(1), rp.GetElement(2));
        Vector3f d = new(rd.GetElement(0), rd.GetElement(1), rd.GetElement(2));
        Vector3f e = new(err.GetElement(0), err.GetElement(1), err.GetElement(2));
        if (cols[0, 3] == 0 && cols[1, 3] == 0 && cols[2, 3] == 0 && cols[3, 3] == 1)
            for (int i = 0; i < 3; ++i)
            {
                // FastTwoSum recovers the smaller operand for an exact translation.
                Float a = r.o[i], b = cols[3, i];
                if (cols[i, i] == 1 && cols[(i + 1) % 3, i] == 0 && cols[(i + 2) % 3, i] == 0 &&
                    Float.IsFinite(p[i]) && (FMath.Abs(a) >= FMath.Abs(b) ? p[i] - a == b : p[i] - b == a))
                    e[i] = 0;
            }
        Point3fi o = new(p, e);
        if (rp.GetElement(3) != 1)
            o /= rp.GetElement(3);
        return OffsetRay(o, d, r, ref tMax, out offset, geometry: true);
    }

    private static Float GeometryRayMidpoint(Interval x)
    {
        Float mid = x.Midpoint;
        return IsInf(mid) ? x.LowerBound / 2 + x.UpperBound / 2 : mid;
    }

    private static Point3f GeometryRayOrigin(Point3fi o) =>
        new(GeometryRayMidpoint(o.x), GeometryRayMidpoint(o.y), GeometryRayMidpoint(o.z));

    // Keep t in the original ray parameterization even when a squared
    // direction or the projection of the origin error is out of range.
    internal static Float TransformedRayOffset(Vector3f d, Vector3f error) =>
        ProjectRayOffset(Abs(d), error);

    private static Float ProjectRayOffset(Vector3f d, Vector3f delta)
    {
        Float len2 = LengthSquared(d), projection = Dot(d, delta);
        if (len2 >= FloatMin && !IsInf(len2) && !IsInf(projection))
            return projection / len2;

        Float scale = MaxComponentValue(Abs(d));
        if (scale == 0)
            return 0;
        Vector3f q = d / scale;
        return (Dot(q, delta) / LengthSquared(q)) / scale;
    }

    private static Ray OffsetRay(Point3fi o, Vector3f d, in Ray r, ref Float tMax, out Float offset,
                                 bool geometry = false)
    {
        offset = 0;
        Point3f origin = geometry ? GeometryRayOrigin(o) : new Point3f(o);
        if (d != default)
        {
            // The interval midpoint can move by a different amount after rounding.
            Point3f original = origin;
            Vector3f shift = d * TransformedRayOffset(d, o.Error());
            // Adding zero can round the interval outward and move a parallel ray off an edge.
            if (shift.x != 0) o.x += shift.x;
            if (shift.y != 0) o.y += shift.y;
            if (shift.z != 0) o.z += shift.z;
            origin = geometry ? GeometryRayOrigin(o) : new Point3f(o);
            offset = FMath.Max(0, ProjectRayOffset(d, origin - original));
            tMax -= offset;
        }
        return new Ray(origin, d, r.time, r.medium);
    }

    // Invert the rounded subtraction. Return the first representable parent
    // limit that will still admit this hit after the origin shift.
    internal static Float RestoreRayParameter(Float t, Float dt)
    {
        if (dt == 0)
            return t;
        Float parent = t + dt;
        if (parent - dt < t)
            return NextFloatUp(parent);
        Float prev = NextFloatDown(parent);
        return prev - dt >= t ? prev : parent;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Ray Apply(in Ray r, ref Float tMax) => ApplyRayCols(in mT, in r, ref tMax);

    internal Ray Apply(in Ray r, ref Float tMax, out Float offset) =>
        ApplyRayCols(in mT, in r, ref tMax, out offset);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public RayDifferential Apply(in RayDifferential r)
    {
        Float tMax = 0;
        return Apply(r, ref tMax);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public RayDifferential Apply(in RayDifferential r, ref Float tMax)
    {
        Ray tr = Apply((Ray)r, ref tMax);
        RayDifferential ret = new(tr.o, tr.d, tr.time, tr.medium);
        if (r.hasDifferentials)
        {
            ret.hasDifferentials = true;
            ret.rxOrigin = Apply(r.rxOrigin);
            ret.ryOrigin = Apply(r.ryOrigin);
            ret.rxDirection = Apply(r.rxDirection);
            ret.ryDirection = Apply(r.ryDirection);
        }
        return ret;
    }

    public Bounds3f Apply(in Bounds3f b)
    {
        if (isIdentity)
            return b;
        return ApplyBounds(m, b);
    }

    internal static Bounds3f ApplyBounds(in SquareMatrix4 m, in Bounds3f b)
    {
        // Arvo's affine fast path (matches corner transform for finite non-empty bounds).
        if (m[3, 0] == 0 && m[3, 1] == 0 && m[3, 2] == 0 && m[3, 3] == 1)
        {
            if (b.pMin.x > b.pMax.x || b.pMin.y > b.pMax.y || b.pMin.z > b.pMax.z)
                return new Bounds3f();
            if (IsFinite(b.pMin.x) && IsFinite(b.pMin.y) && IsFinite(b.pMin.z) &&
                IsFinite(b.pMax.x) && IsFinite(b.pMax.y) && IsFinite(b.pMax.z))
            {
                Float a, c;
                a = m[0, 0] * b.pMin.x; c = m[0, 0] * b.pMax.x; Float minX = FMath.Min(a, c), maxX = FMath.Max(a, c);
                a = m[0, 1] * b.pMin.y; c = m[0, 1] * b.pMax.y; minX += FMath.Min(a, c); maxX += FMath.Max(a, c);
                a = m[0, 2] * b.pMin.z; c = m[0, 2] * b.pMax.z; minX += FMath.Min(a, c); maxX += FMath.Max(a, c);
                minX += m[0, 3]; maxX += m[0, 3];

                a = m[1, 0] * b.pMin.x; c = m[1, 0] * b.pMax.x; Float minY = FMath.Min(a, c), maxY = FMath.Max(a, c);
                a = m[1, 1] * b.pMin.y; c = m[1, 1] * b.pMax.y; minY += FMath.Min(a, c); maxY += FMath.Max(a, c);
                a = m[1, 2] * b.pMin.z; c = m[1, 2] * b.pMax.z; minY += FMath.Min(a, c); maxY += FMath.Max(a, c);
                minY += m[1, 3]; maxY += m[1, 3];

                a = m[2, 0] * b.pMin.x; c = m[2, 0] * b.pMax.x; Float minZ = FMath.Min(a, c), maxZ = FMath.Max(a, c);
                a = m[2, 1] * b.pMin.y; c = m[2, 1] * b.pMax.y; minZ += FMath.Min(a, c); maxZ += FMath.Max(a, c);
                a = m[2, 2] * b.pMin.z; c = m[2, 2] * b.pMax.z; minZ += FMath.Min(a, c); maxZ += FMath.Max(a, c);
                minZ += m[2, 3]; maxZ += m[2, 3];

                return new Bounds3f(new Point3f(minX, minY, minZ), new Point3f(maxX, maxY, maxZ));
            }
        }
        SquareMatrix4 columns = Transpose(m);
        Bounds3f bt = new();
        for (int i = 0; i < 8; ++i)
            bt = Union(bt, ApplyPointCols(columns, b.Corner(i)));
        return bt;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Point3f ApplyInverse(Point3f p)
    {
        if (isIdentity)
            return new Point3f(p.x + 0, p.y + 0, p.z + 0);
        return ApplyInversePointCols(in mInvT, p);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal static Point3f ApplyInversePointCols(in SquareMatrix4 invCols, Point3f p)
    {
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = (invCols.Row(0) * p.x + invCols.Row(1) * p.y) + (invCols.Row(2) * p.z + invCols.Row(3));
#else
        Vector128<float> r = (invCols.Row(0) * p.x + invCols.Row(1) * p.y) + (invCols.Row(2) * p.z + invCols.Row(3));
#endif
        Float wp = r.GetElement(3);
        CHECK_NE(wp, 0);
        if (wp == 1)
            return new Point3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
        else
            return new Point3f(r.GetElement(0), r.GetElement(1), r.GetElement(2)) / wp;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Vector3f ApplyInverse(Vector3f v)
    {
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = mInvT.Row(0) * v.x + mInvT.Row(1) * v.y + mInvT.Row(2) * v.z;
#else
        Vector128<float> r = mInvT.Row(0) * v.x + mInvT.Row(1) * v.y + mInvT.Row(2) * v.z;
#endif
        return new Vector3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Normal3f ApplyInverse(Normal3f n)
    {
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = (m.Row(0) * n.x + m.Row(1) * n.y) + m.Row(2) * n.z;
#else
        Vector128<float> r = (m.Row(0) * n.x + m.Row(1) * n.y) + m.Row(2) * n.z;
#endif
        return new Normal3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Point3fi ApplyInversePoint3fiCols(in SquareMatrix4 invCols, Point3fi p)
    {
        Float x = (Float)p.x, y = (Float)p.y, z = (Float)p.z;
        // Compute transformed coordinates from point _pt_
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> c0 = invCols.Row(0), c1 = invCols.Row(1), c2 = invCols.Row(2), c3 = invCols.Row(3);
        Vector256<double> t0 = c0 * x, t1 = c1 * y, c2z = c2 * z;
        Vector256<double> rp = (t0 + t1) + (c2z + c3);
        Vector256<double> errSum = ((Vector256.Abs(t0) + Vector256.Abs(t1)) + Vector256.Abs(c2z)) + Vector256.Abs(c3);
        Vector256<double> ve;
        if (p.IsExact())
            ve = errSum * Gamma(3);
        else
        {
            Vector3f pInError = p.Error();
            Vector256<double> inErr = (Vector256.Abs(c0) * pInError.x + Vector256.Abs(c1) * pInError.y) +
                                      Vector256.Abs(c2) * pInError.z;
            ve = inErr * (Gamma(3) + 1) + errSum * Gamma(3);
        }
#else
        Vector128<float> c0 = invCols.Row(0), c1 = invCols.Row(1), c2 = invCols.Row(2), c3 = invCols.Row(3);
        Vector128<float> t0 = c0 * x, t1 = c1 * y, c2z = c2 * z;
        Vector128<float> rp = (t0 + t1) + (c2z + c3);
        Vector128<float> errSum = ((Vector128.Abs(t0) + Vector128.Abs(t1)) + Vector128.Abs(c2z)) + Vector128.Abs(c3);
        Vector128<float> ve;
        if (p.IsExact())
            ve = errSum * Gamma(3);
        else
        {
            Vector3f pInError = p.Error();
            Vector128<float> inErr = (Vector128.Abs(c0) * pInError.x + Vector128.Abs(c1) * pInError.y) +
                                     Vector128.Abs(c2) * pInError.z;
            ve = inErr * (Gamma(3) + 1) + errSum * Gamma(3);
        }
#endif
        Float wp = rp.GetElement(3);
        Point3f pt = new(rp.GetElement(0), rp.GetElement(1), rp.GetElement(2));
        Vector3f pOutError = new(ve.GetElement(0), ve.GetElement(1), ve.GetElement(2));
        if (wp == 1)
            return new Point3fi(pt, pOutError);
        else
            return new Point3fi(pt, pOutError) / wp;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Point3fi ApplyInverse(Point3fi p) => ApplyInversePoint3fiCols(in mInvT, p);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Ray ApplyInverse(in Ray r)
    {
        Float tMax = 0;
        return ApplyInverse(r, ref tMax);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Ray ApplyInverseRayCols(in SquareMatrix4 invCols, in Ray r, ref Float tMax) =>
        ApplyInverseRayCols(in invCols, in r, ref tMax, out _);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static Ray ApplyInverseRayCols(in SquareMatrix4 invCols, in Ray r, ref Float tMax, out Float offset)
    {
        Point3fi o = ApplyInversePoint3fiCols(in invCols, new Point3fi(r.o));
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> xy = invCols.Row(0) * r.d.x + invCols.Row(1) * r.d.y;
        Vector256<double> rd = xy + invCols.Row(2) * r.d.z;
#else
        Vector128<float> xy = invCols.Row(0) * r.d.x + invCols.Row(1) * r.d.y;
        Vector128<float> rd = xy + invCols.Row(2) * r.d.z;
#endif
        Vector3f d = new(rd.GetElement(0), rd.GetElement(1), rd.GetElement(2));
        return OffsetRay(o, d, r, ref tMax, out offset);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public Ray ApplyInverse(in Ray r, ref Float tMax) => ApplyInverseRayCols(in mInvT, in r, ref tMax);

    internal Ray ApplyInverse(in Ray r, ref Float tMax, out Float offset) =>
        ApplyInverseRayCols(in mInvT, in r, ref tMax, out offset);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    public RayDifferential ApplyInverse(in RayDifferential r)
    {
        Float tMax = 0;
        return ApplyInverse(r, ref tMax);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public RayDifferential ApplyInverse(in RayDifferential r, ref Float tMax)
    {
        Ray tr = ApplyInverse((Ray)r, ref tMax);
        RayDifferential ret = new(tr.o, tr.d, tr.time, tr.medium);
        if (r.hasDifferentials)
        {
            ret.hasDifferentials = true;
            ret.rxOrigin = ApplyInverse(r.rxOrigin);
            ret.ryOrigin = ApplyInverse(r.ryOrigin);
            ret.rxDirection = ApplyInverse(r.rxDirection);
            ret.ryDirection = ApplyInverse(r.ryDirection);
        }
        return ret;
    }

    // Transform Method Definitions
    public static Transform operator *(Transform t1, Transform t2) =>
        new(t1.m * t2.m, t2.mInv * t1.mInv);

    public bool SwapsHandedness()
    {
        SquareMatrix3 s = new(m[0, 0], m[0, 1], m[0, 2],
                              m[1, 0], m[1, 1], m[1, 2],
                              m[2, 0], m[2, 1], m[2, 2]);
        BalanceLinearPart(ref s, stackalloc int[3], stackalloc int[3]);
        return Determinant(s) < 0;
    }

    public static explicit operator Quaternion(Transform t)
    {
        ref readonly SquareMatrix4 m = ref t.m;
        Float trace = m[0, 0] + m[1, 1] + m[2, 2];
        Quaternion quat = new();
        if (trace > 0f)
        {
            // Compute w from matrix trace, then xyz
            // 4w^2 = m[0][0] + m[1][1] + m[2][2] + m[3][3] (but m[3][3] == 1)
            Float s = FMath.Sqrt(trace + 1.0f);
            quat.w = s / 2.0f;
            s = 0.5f / s;
            quat.v.x = (m[2, 1] - m[1, 2]) * s;
            quat.v.y = (m[0, 2] - m[2, 0]) * s;
            quat.v.z = (m[1, 0] - m[0, 1]) * s;
        }
        else
        {
            // Compute largest of $x$, $y$, or $z$, then remaining components
            ReadOnlySpan<int> nxt = [1, 2, 0];
            Span<Float> q = stackalloc Float[3];
            int i = 0;
            if (m[1, 1] > m[0, 0])
                i = 1;
            if (m[2, 2] > m[i, i])
                i = 2;
            int j = nxt[i];
            int k = nxt[j];
            Float s = SafeSqrt((m[i, i] - (m[j, j] + m[k, k])) + 1.0f);
            q[i] = s * 0.5f;
            if (s != 0f)
                s = 0.5f / s;
            quat.w = (m[k, j] - m[j, k]) * s;
            q[j] = (m[j, i] + m[i, j]) * s;
            q[k] = (m[k, i] + m[i, k]) * s;
            quat.v.x = q[0];
            quat.v.y = q[1];
            quat.v.z = q[2];
        }
        return quat;
    }

    public void Decompose(out Vector3f T, out SquareMatrix4 R, out SquareMatrix4 S) =>
        CHECK(TryDecompose(out T, out R, out S));

    internal bool TryDecompose(out Vector3f T, out SquareMatrix4 R, out SquareMatrix4 S)
    {
        S = default;
        // Extract translation _T_ from transformation matrix
        T = new Vector3f(m[0, 3], m[1, 3], m[2, 3]);

        // Compute new transformation matrix _M_ without translation
        SquareMatrix4 M = m;
        for (int i = 0; i < 3; ++i)
            M[i, 3] = M[3, i] = 0f;
        M[3, 3] = 1f;

        // Extract rotation _R_ from transformation matrix
        Float norm;
        int count = 0;
        R = M;
        do
        {
            // Compute next matrix _Rnext_ in series
            if (Inverse(Transpose(R)) is not SquareMatrix4 Rit)
                return false;
            SquareMatrix4 Rnext = (R + Rit) / 2;

            // Compute norm of difference between _R_ and _Rnext_
            norm = 0;
            for (int i = 0; i < 3; ++i)
            {
                Float n = FMath.Abs(R[i, 0] - Rnext[i, 0]) +
                          FMath.Abs(R[i, 1] - Rnext[i, 1]) +
                          FMath.Abs(R[i, 2] - Rnext[i, 2]);
                norm = Max(norm, n);
            }

            R = Rnext;
        } while (++count < 100 && norm > .0001);
        // XXX TODO FIXME deal with flip...

        // Compute scale _S_ using rotation and original matrix
        if (Inverse(R) is not SquareMatrix4 invR)
            return false;
        S = invR * M;
        return true;
    }

    public override string ToString() => $"[ m: {m} mInv: {mInv} ]";
}

public static partial class Util
{
    // Transform Function Definitions
    public static Transform Translate(Vector3f delta)
    {
        SquareMatrix4 m = new(1, 0, 0, delta.x,
                              0, 1, 0, delta.y,
                              0, 0, 1, delta.z,
                              0, 0, 0, 1);
        SquareMatrix4 minv = new(1, 0, 0, -delta.x,
                                 0, 1, 0, -delta.y,
                                 0, 0, 1, -delta.z,
                                 0, 0, 0, 1);
        return new Transform(m, minv);
    }

    public static Transform Scale(Float x, Float y, Float z)
    {
        SquareMatrix4 m = new(x, 0, 0, 0,
                              0, y, 0, 0,
                              0, 0, z, 0,
                              0, 0, 0, 1);
        SquareMatrix4 minv = new(1 / x, 0, 0, 0,
                                 0, 1 / y, 0, 0,
                                 0, 0, 1 / z, 0,
                                 0, 0, 0, 1);
        return new Transform(m, minv);
    }

    public static Transform RotateX(Float theta)
    {
        Float sinTheta = FMath.Sin(Radians(theta));
        Float cosTheta = FMath.Cos(Radians(theta));
        SquareMatrix4 m = new(1, 0, 0, 0,
                              0, cosTheta, -sinTheta, 0,
                              0, sinTheta, cosTheta, 0,
                              0, 0, 0, 1);
        return new Transform(m, Transpose(m));
    }

    public static Transform RotateY(Float theta)
    {
        Float sinTheta = FMath.Sin(Radians(theta));
        Float cosTheta = FMath.Cos(Radians(theta));
        SquareMatrix4 m = new(cosTheta, 0, sinTheta, 0,
                              0, 1, 0, 0,
                              -sinTheta, 0, cosTheta, 0,
                              0, 0, 0, 1);
        return new Transform(m, Transpose(m));
    }

    public static Transform RotateZ(Float theta)
    {
        Float sinTheta = FMath.Sin(Radians(theta));
        Float cosTheta = FMath.Cos(Radians(theta));
        SquareMatrix4 m = new(cosTheta, -sinTheta, 0, 0,
                              sinTheta, cosTheta, 0, 0,
                              0, 0, 1, 0,
                              0, 0, 0, 1);
        return new Transform(m, Transpose(m));
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal static Point3f ApplyMatrixPoint(in SquareMatrix4 m, Point3f p)
    {
        Float xp = m[0, 0] * p.x + m[0, 1] * p.y + m[0, 2] * p.z + m[0, 3];
        Float yp = m[1, 0] * p.x + m[1, 1] * p.y + m[1, 2] * p.z + m[1, 3];
        Float zp = m[2, 0] * p.x + m[2, 1] * p.y + m[2, 2] * p.z + m[2, 3];
        Float wp = m[3, 0] * p.x + m[3, 1] * p.y + m[3, 2] * p.z + m[3, 3];
        if (wp == 1)
            return new Point3f(xp, yp, zp);
        else
            return new Point3f(xp, yp, zp) / wp;
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal static Vector3f ApplyMatrixVector(in SquareMatrix4 m, Vector3f v) =>
        new(m[0, 0] * v.x + m[0, 1] * v.y + m[0, 2] * v.z,
            m[1, 0] * v.x + m[1, 1] * v.y + m[1, 2] * v.z,
            m[2, 0] * v.x + m[2, 1] * v.y + m[2, 2] * v.z);

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    internal static Normal3f ApplyMatrixNormal(in SquareMatrix4 mInv, Normal3f n)
    {
#if PBRT_FLOAT_AS_DOUBLE
        Vector256<double> r = (mInv.Row(0) * n.x + mInv.Row(1) * n.y) + mInv.Row(2) * n.z;
#else
        Vector128<float> r = (mInv.Row(0) * n.x + mInv.Row(1) * n.y) + mInv.Row(2) * n.z;
#endif
        return new Normal3f(r.GetElement(0), r.GetElement(1), r.GetElement(2));
    }

    internal static void LookAtMatrices(Point3f pos, Point3f look, Vector3f up,
                                        out SquareMatrix4 cameraFromWorld, out SquareMatrix4 worldFromCamera)
    {
        worldFromCamera = new SquareMatrix4();
        // Initialize fourth column of viewing matrix
        worldFromCamera[0, 3] = pos.x;
        worldFromCamera[1, 3] = pos.y;
        worldFromCamera[2, 3] = pos.z;
        worldFromCamera[3, 3] = 1;

        // Initialize first three columns of viewing matrix
        Vector3f dir = Normalize(look - pos);
        if (Length(Cross(Normalize(up), dir)) == 0)
            LOG_FATAL(FormattableString.Invariant(
                $"LookAt: \"up\" vector ({up.x}, {up.y}, {up.z}) and viewing direction ({dir.x}, {dir.y}, {dir.z}) passed to LookAt are pointing in the same direction."));
        Vector3f right = Normalize(Cross(Normalize(up), dir));
        Vector3f newUp = Cross(dir, right);
        worldFromCamera[0, 0] = right.x;
        worldFromCamera[1, 0] = right.y;
        worldFromCamera[2, 0] = right.z;
        worldFromCamera[3, 0] = 0f;
        worldFromCamera[0, 1] = newUp.x;
        worldFromCamera[1, 1] = newUp.y;
        worldFromCamera[2, 1] = newUp.z;
        worldFromCamera[3, 1] = 0f;
        worldFromCamera[0, 2] = dir.x;
        worldFromCamera[1, 2] = dir.y;
        worldFromCamera[2, 2] = dir.z;
        worldFromCamera[3, 2] = 0f;

        cameraFromWorld = InvertOrExit(worldFromCamera);
    }

    public static Transform LookAt(Point3f pos, Point3f look, Vector3f up)
    {
        LookAtMatrices(pos, look, up, out SquareMatrix4 cameraFromWorld, out SquareMatrix4 worldFromCamera);
        return new Transform(cameraFromWorld, worldFromCamera);
    }

    public static Transform Orthographic(Float zNear, Float zFar) =>
        Scale(1, 1, 1 / (zFar - zNear)) * Translate(new Vector3f(0, 0, -zNear));

    public static Transform Perspective(Float fov, Float n, Float f)
    {
        // Perform projective divide for perspective projection
        SquareMatrix4 persp = new(1, 0, 0, 0,
                                  0, 1, 0, 0,
                                  0, 0, f / (f - n), -f * n / (f - n),
                                  0, 0, 1, 0);

        // Scale canonical perspective view to specified field of view
        Float invTanAng = 1 / FMath.Tan(Radians(fov) / 2);
        return Scale(invTanAng, invTanAng, 1) * new Transform(persp);
    }

    // Transform Inline Functions
    public static Transform Inverse(Transform t) =>
        new(t.GetInverseMatrix(), t.GetMatrix());

    public static Transform Transpose(Transform t) =>
        new(Transpose(t.GetMatrix()), Transpose(t.GetInverseMatrix()));

    internal static SquareMatrix4 RotateMatrix(Float sinTheta, Float cosTheta, Vector3f axis)
    {
        Vector3f a = Normalize(axis);
        SquareMatrix4 m = new();
        // Compute rotation of first basis vector
        m[0, 0] = a.x * a.x + (1 - a.x * a.x) * cosTheta;
        m[0, 1] = a.x * a.y * (1 - cosTheta) - a.z * sinTheta;
        m[0, 2] = a.x * a.z * (1 - cosTheta) + a.y * sinTheta;
        m[0, 3] = 0;

        // Compute rotations of second and third basis vectors
        m[1, 0] = a.x * a.y * (1 - cosTheta) + a.z * sinTheta;
        m[1, 1] = a.y * a.y + (1 - a.y * a.y) * cosTheta;
        m[1, 2] = a.y * a.z * (1 - cosTheta) - a.x * sinTheta;
        m[1, 3] = 0;

        m[2, 0] = a.x * a.z * (1 - cosTheta) - a.y * sinTheta;
        m[2, 1] = a.y * a.z * (1 - cosTheta) + a.x * sinTheta;
        m[2, 2] = a.z * a.z + (1 - a.z * a.z) * cosTheta;
        m[2, 3] = 0;
        return m;
    }

    internal static SquareMatrix4 RotateMatrix(Float theta, Vector3f axis) =>
        RotateMatrix(FMath.Sin(Radians(theta)), FMath.Cos(Radians(theta)), axis);

    public static Transform Rotate(Float sinTheta, Float cosTheta, Vector3f axis)
    {
        SquareMatrix4 m = RotateMatrix(sinTheta, cosTheta, axis);
        return new Transform(m, Transpose(m));
    }

    public static Transform Rotate(Float theta, Vector3f axis)
    {
        Float sinTheta = FMath.Sin(Radians(theta));
        Float cosTheta = FMath.Cos(Radians(theta));
        return Rotate(sinTheta, cosTheta, axis);
    }

    internal static SquareMatrix4 RotateFromToMatrix(Vector3f from, Vector3f to)
    {
        // Compute intermediate vector for vector reflection
        Vector3f refl;
        if (FMath.Abs(from.x) < 0.72f && FMath.Abs(to.x) < 0.72f)
            refl = new Vector3f(1, 0, 0);
        else if (FMath.Abs(from.y) < 0.72f && FMath.Abs(to.y) < 0.72f)
            refl = new Vector3f(0, 1, 0);
        else
            refl = new Vector3f(0, 0, 1);

        // Initialize matrix _r_ for rotation
        Vector3f u = refl - from, v = refl - to;
        SquareMatrix4 r = new();
        for (int i = 0; i < 3; ++i)
            for (int j = 0; j < 3; ++j)
                // Initialize matrix element _r[i][j]_
                r[i, j] = ((i == j) ? 1 : 0) - 2 / Dot(u, u) * u[i] * u[j] -
                          2 / Dot(v, v) * v[i] * v[j] +
                          4 * Dot(u, v) / (Dot(u, u) * Dot(v, v)) * v[i] * u[j];
        return r;
    }

    public static Transform RotateFromTo(Vector3f from, Vector3f to)
    {
        SquareMatrix4 r = RotateFromToMatrix(from, to);
        return new Transform(r, Transpose(r));
    }
}
