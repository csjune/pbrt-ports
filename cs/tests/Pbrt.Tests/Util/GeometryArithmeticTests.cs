// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

public class GeometryArithmeticTests
{
    [Fact]
    public void IntervalEqualityAndContainmentUseDifferentPredicates()
    {
        Interval unit = new(0.75f, 1.25f);
        Interval reversed = new(1.25f, 0.75f);
        Assert.False(unit == 1);
        Assert.False(unit != 1);
        Assert.True(unit != 2);
        Assert.True(new Interval(1).Exactly(1));
        Assert.True(new Interval(1) == 1);
        Assert.True(unit != new Interval(1));
        Assert.True(unit.Equals(reversed));
        Assert.True(unit.Equals((object)reversed));
        Assert.Equal(unit.GetHashCode(), reversed.GetHashCode());
        Assert.True(InRange(new Interval(1.25f, 2), unit));
        Assert.False(InRange(new Interval(1.5f, 2), unit));
        Assert.Equal(0, Floor(unit));
        Assert.Equal(2, Ceil(unit));
        Assert.Equal(-3, Min(unit, new Interval(-3, 2)));
        Assert.Equal(2, Max(unit, new Interval(-3, 2)));
        Assert.False(IsNaN(unit));
        Assert.True(IsNaN(new Interval(Float.NaN)));
    }

    [Fact]
    public void OutwardRoundingContainsTheExtremeScalarResults()
    {
        Interval range = new(2, 4);
        foreach (var (result, lo, hi) in new (Interval, Float, Float)[]
        {
            (5 + range, 7, 9), (5 - range, 1, 3), (range - 5, -3, -1), (8 / range, 2, 4),
        })
        {
            Assert.True(InRange(lo, result) && InRange(hi, result));
            Assert.True(result.Width <= (hi - lo) * (Float)1.00001);
        }
        Interval unbounded = 1 / new Interval(-1, 2);
        Assert.Equal(Float.NegativeInfinity, unbounded.LowerBound);
        Assert.Equal(Float.PositiveInfinity, unbounded.UpperBound);
        Assert.Equal(new Interval(-8, -4), MulPow2(-2, range));
        Assert.Equal(new Interval(1, 2), MulPow2(range, .5f));
        Interval angles = ACos(new Interval(NextFloatDown((Float)(-1)), NextFloatUp((Float)1)));
        Assert.Equal(0, angles.LowerBound);
        Assert.True(InRange(Interval.Pi, angles));
        Assert.True(InRange(PiOver2, ACos(new Interval(0))));
    }

    [Fact]
    public void IntervalQuadraticsKeepBothSignsAndTheSmallerRoot()
    {
        foreach (int sign in new[] { -1, 1 })
        {
            Assert.True(Quadratic(new Interval(1), new Interval(5 * sign), new Interval(6),
                                  out Interval lo, out Interval hi));
            Assert.True(lo.UpperBound < hi.LowerBound);
            Assert.True(InRange(sign < 0 ? 2 : -3, lo));
            Assert.True(InRange(sign < 0 ? 3 : -2, hi));
            Assert.True(lo.Width < .001f && hi.Width < .001f);
        }
        Assert.False(Quadratic(new Interval(1), new Interval(0), new Interval(1), out _, out _));
    }

    [Fact]
    public void DirectionAndNormalConversionsPreserveTheirComponents()
    {
        Point3f p = new(3, 4, 0);
        Vector3fi vec = new(p);
        Point3fi pos = new(vec);
        Assert.True(pos.x.Exactly(3) && pos.y.Exactly(4) && pos.z.Exactly(0));
        Vector3fi n = Normalize(vec);
        Assert.True(InRange((Float).6, n.x) && InRange((Float).8, n.y) && InRange(0, n.z));
        Vector2f v = Normalize(new Vector2f(3, 4));
        Assert.InRange(AbsDot(v, -v), (Float).999999, (Float)1.000001);
        Normal3f normal = new(p);
        Assert.Equal(25, AbsDot(normal, -normal));
        Vector3f w = new(3, 4, 0);
        Assert.Equal(-w, FaceForward(w, -w));
        Assert.Equal(w, FaceForward(w, new Vector3f(4, -3, 0)));
    }

    [Fact]
    public void ScatteringAnglesAtPolesAndAcrossTheHorizon()
    {
        Vector3f up = new(0, 0, 1), tilted = Normalize(new Vector3f(3, 0, 4));
        Assert.Equal(1, CosDPhi(up, tilted));
        Assert.Equal(-1, CosDPhi(tilted, -tilted));
        Assert.Equal(0, CosDPhi(tilted, new Vector3f(0, 1, 0)));
        Assert.InRange(TanTheta(tilted), (Float).749999, (Float).750001);
        Assert.True(SameHemisphere(tilted, new Normal3f(up)));
        Assert.False(SameHemisphere(-tilted, new Normal3f(up)));
        Assert.False(SameHemisphere(up, new Normal3f(1, 0, 0)));
        OctahedralVector south = new(-up);
        Assert.True(Dot((Vector3f)south, -up) > .9999f);
        Assert.Contains("OctahedralVector", south.ToString());
    }

    [Fact]
    public void CoordinateFramesRemainRightHandedNearBothPoles()
    {
        Normal3f n = new(3, -2, 5);
        foreach (Float z in new Float[] { -1, 1 })
        {
            Vector3f axis = Normalize(new Vector3f((Float).001, (Float)(-.002), z));
            Frame fx = Frame.FromX(axis), fy = Frame.FromY(axis);
            Assert.Equal(axis, fx.x);
            Assert.Equal(axis, fy.y);
            foreach (Frame f in new[] { fx, fy })
            {
                Assert.True(Length(Cross(f.x, f.y) - f.z) < 1e-6f);
                Assert.True(Length(f.FromLocal(f.ToLocal(n)) - n) < 2e-6f);
                Assert.Contains(f.z.ToString(), f.ToString());
            }
        }
        Quaternion q = new(new Vector3f(1, 2, 3), 4);
        Quaternion doubled = 2 * q;
        Assert.True(doubled != q && doubled == q + q);
        Assert.True(doubled.Equals(q * 2));
        Assert.True(doubled.Equals((object)(q + q)));
        Assert.Equal(doubled.GetHashCode(), (q + q).GetHashCode());
        Assert.Equal("[ 2, 4, 6, 8 ]", doubled.ToString());
    }

    [Fact]
    public void MatrixConstructionAndMultiplicationUseRows()
    {
        SquareMatrix3 a = new(new Float[,] { { 1, 2, 3 }, { 0, 1, 4 }, { 5, 6, 0 } });
        SquareMatrix3 b = new([1, 2, 3, 0, 1, 4, 5, 6, 0]);
        Assert.Equal(new Vector3f(14, 14, 17), a * new Vector3f(1, 2, 3));
        Assert.Equal(1, Determinant(a));
        Assert.True(a.Equals((object)b));
        Assert.Equal(a.GetHashCode(), b.GetHashCode());
        Assert.Equal(a + b, a * 2);
        Assert.Equal(b, (2 * b) / 2);
        b[2, 2] = 1;
        Assert.True(a != b && a < b && b > a);

        SquareMatrix4 d = SquareMatrix4.Diag(2, -3, 5, 7);
        SquareMatrix4 e = Transpose(d);
        Assert.True(d.Equals((object)e));
        Assert.Equal(d.GetHashCode(), e.GetHashCode());
        Assert.Equal(-210, Determinant(d));
        e[1, 0] = 1;
        Assert.True(d != e && d < e && e > d);
    }

    [Fact]
    public void TwoReflectionsRotateBetweenAxesWithoutChangingHandedness()
    {
        Vector3f[] axes = [new(1, 0, 0), new(0, 1, 0), new(0, 0, 1)];
        foreach (Vector3f from in axes)
            foreach (Vector3f to in axes.Concat(axes.Select(v => -v)))
            {
                SquareMatrix3 rot = SquareMatrix3.RotateFromToMatrix(from, to);
                Assert.Equal(to, rot * from);
                Assert.Equal(new SquareMatrix3(), rot * Transpose(rot));
                Assert.Equal(1, Determinant(rot));
            }
    }
}
