// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

// Exercise integer and interval instantiations of the geometric operations
// in vecmath.h, including component order and both scalar operand orders.
public class TupleParityTests
{
    private static void SameValue<T>(T a, T b) where T : struct, IEquatable<T>
    {
        Assert.True(a.Equals(b));
        Assert.Equal((object)a, (object)b);
        Assert.False(a.Equals((object)false));
        Assert.Equal(a.GetHashCode(), b.GetHashCode());
    }

    [Fact]
    public void IntegerVector2TruncatesBeforeArithmetic()
    {
        Vector2i a = new(new Vector2f(-7.75f, 3.25f)), b = new(new Point2i(2, 4));
        Assert.False(a.HasNaN());
        SameValue(a, new Vector2i(new Point2f(-7.1f, 3.9f)));
        Assert.True(a != b);
        Assert.Equal(new Vector2i(-5, 7), a + b);
        Assert.Equal(new Vector2i(-3, 1), a / 2);
        Assert.Equal(2 * a, a * 2);
        Assert.Equal(Abs(a), Max(a, -a));
        Assert.Equal(new Vector2i(-7, 3), Min(a, b));
        Assert.Equal(-21, HProd(a));
        Assert.Equal(-7, MinComponentValue(a));
        Assert.Equal(3, MaxComponentValue(a));
        Assert.Equal(0, MinComponentIndex(a));
        Assert.Equal(1, MaxComponentIndex(a));
        a[0] = b[1];
        Assert.Equal(new Vector2i(3, 4), Permute(a, [1, 0]));
        Assert.Equal("[ 4, 3 ]", a.ToString());
    }

    [Fact]
    public void IntegerVector3UsesTheLastTiedComponent()
    {
        Vector3i a = new(new Vector3f(-7.75f, 3.25f, 3.5f)), b = new(new Point3i(2, 4, -1));
        Assert.False(a.HasNaN());
        SameValue(a, new Vector3i(new Point3f(-7.1f, 3.1f, 3.9f)));
        Assert.True(a != b);
        Assert.Equal(new Vector3i(-5, 7, 2), a + b);
        Assert.Equal(new Vector3i(9, 1, -4), b - a);
        Assert.Equal(new Vector3i(-3, 1, 1), a / 2);
        Assert.Equal(-2 * a, -a * 2);
        Assert.Equal(Abs(a), Max(a, -a));
        Assert.Equal(new Vector3i(-7, 3, -1), Min(a, b));
        Assert.Equal(-63, HProd(a));
        Assert.Equal(-7, MinComponentValue(a));
        Assert.Equal(3, MaxComponentValue(a));
        Assert.Equal(0, MinComponentIndex(a));
        Assert.Equal(2, MaxComponentIndex(a));
        a[1] = b[2];
        Assert.Equal(new Vector3i(3, -7, -1), Permute(a, [2, 0, 1]));
        Assert.Equal("[ -7, -1, 3 ]", a.ToString());
    }

    [Fact]
    public void RasterPointArithmeticAndConversions()
    {
        Point2i p = new(new Vector2i(7, -3));
        Vector2i v = new(-1, 2);
        SameValue(p, new Point2i(new Vector2f(7.75f, -3.9f)));
        Assert.False(p.HasNaN());
        Assert.Equal(new Point2i(6, -1), p + v);
        Assert.Equal(new Point2i(8, -5), p - v);
        Assert.Equal(p * 2, p + p);
        Assert.Equal(2 * p, p * 2);
        Assert.Equal(new Point2i(-3, 1), -p / 2);
        Assert.Equal(new Point2i(7, 3), Abs(p));
        Assert.Equal(new Point2i(-3, 7), Permute(p, [1, 0]));
        Assert.Equal(-21, HProd(p));
        Assert.Equal((-3, 1), (MinComponentValue(p), MinComponentIndex(p)));
        Assert.Equal((7, 0), (MaxComponentValue(p), MaxComponentIndex(p)));

        Point2f q = new(new Vector2i(7, -3));
        Assert.False(q.HasNaN());
        Assert.True(q != -q);
        Assert.Equal(new Point2f(7, 3), Abs(q));
        Assert.Equal(q, Ceil(new Point2f(6.2f, -3.5f)));
        Assert.Equal(-q, FMA(q, -2, q));
        Assert.Equal(q, FMA(2, q, -q));
        Assert.Equal(new Point2f(-3, 7), Permute(q, [1, 0]));
        Assert.Equal(-21, HProd(q));
        Assert.Equal((-3, 1), (MinComponentValue(q), MinComponentIndex(q)));
        Assert.Equal((7, 0), (MaxComponentValue(q), MaxComponentIndex(q)));
        Assert.Equal(58, DistanceSquared(new Point2f(), q));
    }

    [Fact]
    public void Point3TranslationAndComponentOrder()
    {
        Point3i p = new(new Vector3i(3, -7, 5));
        Vector3i v = new(4, -2, 1);
        SameValue(p, new Point3i(new Vector3f(3.75f, -7.9f, 5.125f)));
        Assert.False(p.HasNaN());
        Assert.Equal(new Point3i(-1, -5, 4), p - v);
        Assert.Equal(v, (p + v) - p);
        Assert.Equal(p * 2, p + p);
        Assert.Equal(2 * p, p * 2);
        Assert.Equal(new Point3i(-1, 3, -2), -p / 2);
        Assert.Equal(new Point3i(3, 7, 5), Abs(p));
        Assert.Equal(new Point3i(5, 3, -7), Permute(p, [2, 0, 1]));
        Assert.Equal(-105, HProd(p));
        Assert.Equal((-7, 1), (MinComponentValue(p), MinComponentIndex(p)));
        Assert.Equal((5, 2), (MaxComponentValue(p), MaxComponentIndex(p)));
        Assert.Equal("[ 3, -7, 5 ]", p.ToString());

        Point3f q = new(new Vector3i(3, -7, 5));
        SameValue(q, new Point3f(p));
        Assert.False(q.HasNaN());
        Assert.True(q != -q);
        Assert.Equal(q, Ceil(new Point3f(2.5f, -7.25f, 4.75f)));
        Assert.Equal(-q, FMA(q, -2, q));
        Assert.Equal(q, FMA(2, q, -q));
        Assert.Equal(-105, HProd(q));
        Assert.Equal((-7, 1), (MinComponentValue(q), MinComponentIndex(q)));
        Assert.Equal(2, MaxComponentIndex(q));
    }

    [Fact]
    public void FusedVectorProductsAndProjection()
    {
        Vector2f v = new(new Point2i(-3, 4));
        Assert.False(v.HasNaN());
        Assert.True(v != -v);
        Assert.Equal(25, AbsDot(v, -v));
        Assert.Equal(1, Length(Normalize(v)), 1e-6f);
        Assert.Equal(new Vector2f(0, 0), Lerp(.5f, v, -v));
        Assert.Equal(-v, FMA(v, -2, v));
        Assert.Equal(v, FMA(2, v, -v));
        v[0] = 2;
        SameValue(v, new Vector2f(2, 4));

        Vector3f d = new(new Point3i(1, 3, -2));
        SameValue(d, new Vector3f(new Vector3i(1, 3, -2)));
        Assert.Equal(new Vector3f(3, 9, -6), FMA(d, 2, d));
        Assert.Equal(-d, FMA(-2, d, d));
        Assert.Equal(-6, HProd(d));
        Assert.Equal(-d, FaceForward(d, -d));
        Assert.Equal(-d, FaceForward(d, new Normal3f(-d)));
        Assert.False(SameHemisphere(d, new Normal3f(-d)));
        Assert.Equal(-1, CosDPhi(d, -d), 1e-6f);
        Assert.Equal((Float).75, TanTheta(new Vector3f(.6f, 0, .8f)), 1e-6f);
    }

    [Fact]
    public void NormalsRoundAndPermuteIndependently()
    {
        Normal3f n = new(new Point3f(-2, 4, -1));
        Assert.False(n.HasNaN());
        SameValue(n, new Normal3f(-2, 4, -1));
        Assert.Equal(n, Ceil(new Normal3f(-2.25f, 3.75f, -1.5f)));
        Assert.Equal(n, Floor(new Normal3f(-1.75f, 4.25f, -.75f)));
        Assert.Equal(new Normal3f(0, 0, 0), Lerp(.5f, n, -n));
        Assert.Equal(-n, FMA(n, -2, n));
        Assert.Equal(n, FMA(2, n, -n));
        Assert.Equal(new Normal3f(-2, -4, -1), Min(n, -n));
        Assert.Equal(new Normal3f(2, 4, 1), Max(n, -n));
        Assert.Equal((-2, 0), (MinComponentValue(n), MinComponentIndex(n)));
        Assert.Equal((4, 1), (MaxComponentValue(n), MaxComponentIndex(n)));
        Assert.Equal(8, HProd(n));
        Assert.Equal(21, AbsDot(n, -n));
        n[2] = n[0];
        Assert.Equal(new Normal3f(4, -2, -2), Permute(n, [1, 2, 0]));
    }
}
