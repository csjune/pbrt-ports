// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

public class GeometryScaleTests
{
    // A finite value whose square overflows and whose reciprocal square vanishes.
    private static readonly Float Large = Float.ScaleB(1, sizeof(Float) == 4 ? 80 : 560);

    [Fact]
    public void TransformPreservesInteractionDirections()
    {
        Float scale = Float.ScaleB(1, sizeof(Float) == 4 ? 75 : 538);
        SurfaceInteraction si = new() { wo = new(0, -1, 0) };
        si.n = si.shading.n = new(0, 1, 0);
        Transform t = Scale(1, scale, 1);
        foreach (SurfaceInteraction hit in new[] { t.Apply(si), t.ApplyInverse(si) })
        {
            Assert.Equal(si.n, hit.n);
            Assert.Equal(si.n, hit.shading.n);
            Assert.Equal(si.wo, hit.wo);
        }
        Interaction medium = new() { wo = si.wo };
        Assert.Equal(default, t.Apply(medium).n);
        Assert.Equal(si.wo, t.ApplyInverse(medium).wo);
        Float small = 3 / scale;
        Interaction angled = new(default, si.n, default, new Vector3f(small, -small, 0), 0);
        Assert.Equal(Normalize(new Vector3f(1, -1, 0)), angled.wo);
    }

    [Fact]
    public void InverseSurfaceTransformRestoresPositionAndFrame()
    {
        Point3f p = new(1, 2, 3);
        SurfaceInteraction hit = new(new Point3fi(p, new Vector3f(0.125f, 0.0625f, 0.25f)),
            new Point2f(0.25f, 0.5f), new Vector3f(0, 0, 1), new Vector3f(1, 0, 0),
            new Vector3f(0, 1, 0), default, default, 0.375f, false)
        {
            faceIndex = 17, dpdx = new(2, 1, 0), dpdy = new(0, 1, 2)
        };
        Transform t = Translate(new Vector3f(1, -3, 2)) * Scale(2, 0.5f, 4);
        SurfaceInteraction moved = t.Apply(hit);
        Assert.Equal(new Point3f(3, -2, 14), moved.p());
        SurfaceInteraction restored = t.ApplyInverse(moved);
        Assert.Equal(p, restored.p());
        Assert.Equal(Inverse(t).Apply(moved.pi).Error(), restored.pi.Error());
        Assert.Equal(t.ApplyInverse((Interaction)moved).pi, restored.pi);
        Assert.Equal(hit.dpdu, restored.dpdu);
        Assert.Equal(hit.dpdv, restored.dpdv);
        Assert.Equal(hit.dpdx, restored.dpdx);
        Assert.Equal(hit.dpdy, restored.dpdy);
        Assert.Equal(hit.n, restored.n);
        Assert.Equal(hit.shading.n, restored.shading.n);
        Assert.Equal(hit.uv, restored.uv);
        Assert.Equal(hit.faceIndex, restored.faceIndex);
        Assert.Equal(hit.time, restored.time);
    }

    [Fact]
    public void AnimatedInverseSurfaceTransformUsesTheHitTime()
    {
        AnimatedTransform motion = new(Translate(new Vector3f(1, -3, 2)), 2,
                                       Translate(new Vector3f(9, 1, -2)), 6);
        Point3f p = new(1, 2, 3);
        for (int time = 1; time <= 7; ++time)
        {
            int dt = Math.Clamp(time, 2, 6) - 2;
            Vector3f offset = new(1 + 2 * dt, -3 + dt, 2 - dt);
            SurfaceInteraction hit = new(new Point3fi(p), default, new Vector3f(0, 0, 1),
                new Vector3f(1, 0, 0), new Vector3f(0, 1, 0), default, default, time, false);
            var moved = motion.Apply(hit);
            Assert.Equal(p + offset, moved.p());
            Assert.Equal(p, motion.ApplyInverse(moved).p());
            Assert.Equal(p - offset, motion.ApplyInverse(hit).p());
        }
    }

    [Fact]
    public void TransformOffsetsBothEndsOfTheRayInterval()
    {
        for (int a = 0; a < 3; ++a)
        {
            Point3f o = default;
            Vector3f d = default, scale = new(1, 1, 1);
            o[a] = 4;
            d[a] = -4;
            scale[a] = Large;
            foreach (Transform tr in new[] { new Transform(), Scale(scale.x, scale.y, scale.z) })
                foreach (bool inverse in new[] { false, true })
                {
                    Float limit = 1;
                    Ray r = new(o, d, .75f);
                    Ray shifted = inverse ? tr.ApplyInverse(r, ref limit) : tr.Apply(r, ref limit);
                    Assert.True(limit > 0 && limit < 1);
                    Assert.True(shifted.o[a] > 0 && shifted.o[a] < -shifted.d[a]);
                    Assert.InRange(FMath.Abs(shifted.o[a] / -shifted.d[a] - limit), 0, 4 * MachineEpsilon);
                    Assert.Equal(r.time, shifted.time);
                }
        }
        Float root = FMath.Sqrt(Large);
        Assert.Equal(Large, Transform.TransformedRayOffset(new(root, 0, 0), new(Large * root, 0, 0)));
    }

    [Fact]
    public void ReconstructExtremeAffine()
    {
        Transform mix = new(new SquareMatrix4(1, 1, 0, 0, 1, -1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1));
        Transform offset = Translate(new Vector3f(3, -2, 4));
        foreach (Float s in new[] { (Float)1, Large, 1 / Large })
        {
            foreach (Transform scale in new[] { Scale(s, s, s), Scale(-s, s, s), Scale(s, 1 / s, 1 / s) })
            foreach (Transform original in new[] { offset * scale, offset * scale * mix, offset * mix * scale })
            {
                Transform rebuilt = new(original.GetMatrix());
                for (int i = 0; i < 4; ++i)
                    for (int j = 0; j < 4; ++j)
                        Assert.Equal(original.GetInverseMatrix()[i, j], rebuilt.GetInverseMatrix()[i, j]);
            }
            Assert.True(Scale(-s, s, s).SwapsHandedness());
            Assert.False(Scale(s, s, s).SwapsHandedness());
            SquareMatrix4 singular = Scale(s, s, s).GetMatrix();
            singular[1, 1] = 0;
            Assert.Null(Inverse(singular));
        }
    }

    [Fact]
    public void CrossDirectionPreservesTinyResiduals()
    {
        static void Check(Vector3f a, Vector3f b, Vector3f expected) =>
            Assert.Equal(SurfaceInteraction.NormalizeSurfaceVector(expected),
                         SurfaceInteraction.NormalizeSurfaceVector(CrossForDirection(a, b)));

        Float l = Large, q = 1 / l, r = FMath.Sqrt(l), u = Float.ScaleB(1, -20);
        Check(new(l, l, q), new(l, l, 2 * q), new(1, -1, 0));
        Check(new(r, r, 0), new(q / r, 0, q / r), new(1, -1, -1));
        Check(new(l, l, q), new(l, l, q), default);
        Check(default, new(l, q, 0), default);
        Check(new(u, u, u), new(0, Float.Epsilon, 0), new(-1, 0, 1));
    }

    [Fact]
    public void TriangleLightHasFiniteAreaAndDensity()
    {
        int power = sizeof(Float) == 4 ? 40 : 280;
        foreach (int exponent in new[] { -power, power })
        {
            Float s = Float.ScaleB(1, exponent), area = 2 * s * s;
            TriangleMesh mesh = new(new Transform(), false, [0, 1, 2],
                                    [new(-s, -s, 2), new(s, -s, 2), new(0, s, 2)], null, null, null, null);
            Triangle tri = new(mesh, 0, 0);
            Assert.Equal(area, tri.Area());
            Assert.Equal(1, tri.NormalBounds().w.z);
            Assert.True(tri.TrySample(new Point2f(.3f, .4f), out ShapeSample sample));
            Assert.Equal(1 / area, sample.pdf);
            Assert.Equal(1 / area, tri.PDF(sample.intr));
            Assert.Equal(1, sample.intr.n.z);
            Ray ray = new(default, new Vector3f(0, 0, 1));
            Assert.True(tri.TryIntersect(ray, 3, out ShapeIntersection hit));
            Assert.Equal(2, hit.tHit);
            Assert.Equal(1, hit.intr.n.z);
            if (exponent < 0)
            {
                ShapeSampleContext ctx = new(ray.o, default, default, 0);
                Assert.Equal(4 / area, tri.PDF(ctx, ray.d));
                Assert.True(tri.TrySample(ctx, new Point2f(.3f, .4f), out ShapeSample direct));
                Assert.Equal(4 / area, direct.pdf);
            }
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(4)]
    [InlineData(32)]
    public void ObliqueRayFindsTinyTarget(int extra)
    {
        Float h = Float.ScaleB(1, -(sizeof(Float) == 4 ? 22 : 51) - extra);
        Point3f a = new(-h, -h, 2), b = new(h, -h, 2), c = new(0, h, 2);
        Ray ray = new(new Point3f(0, -1, 0), new Vector3f(0, 1, 2));
        TriangleIntersection? hit = Triangle.IntersectTriangle(ray, 1, a, b, c);
        Assert.True(hit.HasValue);
        Assert.Equal(1, hit.Value.t);
        Assert.Equal(.5f, hit.Value.b2);
        Assert.Null(Triangle.IntersectTriangle(ray, NextFloatDown((Float)1), a, b, c));
        Assert.Null(Triangle.IntersectTriangle(new Ray(new(h, -1, 0), ray.d), 1, a, b, c));
        Assert.Null(Triangle.IntersectTriangle(ray, 2, new(-h, h, 2), new(h, h, 2), new(0, 2 * h, 2)));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(2)]
    public void TriangleShearPreservesDepthAndClosedFarEndpoint(int axis)
    {
        Point3f Point(Float u, Float v, Float w)
        {
            Point3f p = default;
            p[(axis + 1) % 3] = u;
            p[(axis + 2) % 3] = v;
            p[axis] = w;
            return p;
        }

        int limit = sizeof(Float) == 4 ? 120 : 950, near = sizeof(Float) == 4 ? 20 : 48;
        foreach (int power in new[] { -limit, -near - 3, -near, 0, near, limit })
        {
            Float h = Float.ScaleB(1, power);
            Point3f a = Point(-h, -h, 2), b = Point(h, -h, 2), c = Point(0, h, 2);
            Vector3f d = new(Point(0, 0, 1));
            Ray ray = new(default, d);
            TriangleIntersection? hit = Triangle.IntersectTriangle(ray, 2, a, b, c);
            Assert.True(hit.HasValue);
            Assert.Equal((2, .25f, .25f, .5f), (hit.Value.t, hit.Value.b0, hit.Value.b1, hit.Value.b2));
            Assert.Null(Triangle.IntersectTriangle(ray, NextFloatDown((Float)2), a, b, c));
            Assert.Null(Triangle.IntersectTriangle(new Ray(Point(h, 0, 0), d), 3, a, b, c));
            foreach (Vector3f dir in new[] { d, -d })
                Assert.Null(Triangle.IntersectTriangle(new Ray(Point(0, 0, 2), dir), 3, a, b, c));
        }
    }

    [Fact]
    public void BoundsReciprocalOverflow()
    {
        Float delta = FloatMin / 16;
        Assert.True(IsInf(1 / delta));
        foreach (Float s in new Float[] { -1, 1 })
        {
            Bounds3f box = new(new(0, 2, -1), new(s, 3, 1));
            Vector3f d = new(s * delta, 1, 0), inv = new(1 / d.x, 1, Infinity);
            Point3f o = new(-d.x, 0, 0);
            int[] neg = [s < 0 ? 1 : 0, 0, 0];
            Assert.True(box.IntersectP(o, d, 4, out Float t0, out Float t1));
            Assert.Equal(2, t0);
            Assert.True(t1 >= 3);
            Assert.True(box.IntersectP(o, d, 4, inv, neg));
            Assert.False(box.IntersectP(o, d, 2, inv, neg));
        }
    }

    [Fact]
    public void BoundsParallelFacesIncludeSignedZero()
    {
        Bounds3f box = new(new(0, 0, 0), new(1, 1, 1));
        for (int axis = 0; axis < 3; ++axis)
            foreach (Float zero in new Float[] { 0f, -0f })
            {
                int travel = (axis + 1) % 3;
                Vector3f d = new(zero, zero, zero);
                d[travel] = 1;
                Vector3f inv = new(1 / d.x, 1 / d.y, 1 / d.z);
                int[] neg = [inv.x < 0 ? 1 : 0, inv.y < 0 ? 1 : 0, inv.z < 0 ? 1 : 0];
                foreach (Float q in new Float[] { -1, 0, 1, 2 })
                {
                    Point3f o = new(.5f, .5f, .5f);
                    o[axis] = q;
                    o[travel] = -1;
                    bool hit = q >= 0 && q <= 1;
                    Assert.Equal(hit, box.IntersectP(o, d, 4, out Float t0, out Float t1));
                    Assert.Equal(hit, box.IntersectP(o, d, 4, inv, neg));
                    Assert.False(box.IntersectP(o, d, 1, inv, neg));
                    if (hit)
                    {
                        Assert.Equal(1, t0);
                        Assert.True(t1 >= 2);
                    }
                    o[travel] = 2;
                    Assert.False(box.IntersectP(o, d, 4, inv, neg));
                }
            }
    }

    [Fact]
    public void ExtremeSphereRadiiPreserveSurfaceAndBoundaryNormals()
    {
        int large = sizeof(Float) == 4 ? 62 : 510, quarter = sizeof(Float) == 4 ? 32 : 256;
        foreach (int exponent in new[] { -large, -quarter - 3, quarter, large })
            foreach (Transform tr in new[] { new Transform(), Scale(-2, .5f, 4) })
                foreach (bool reverse in new[] { false, true })
                {
                    Float r = Float.ScaleB(1, exponent);
                    Sphere sphere = new(tr, Inverse(tr), reverse, r, -r, r, 360);
                    foreach (Vector3f d in new Vector3f[] { new(1, 0, 0), new((Float).6, (Float).8, 0) })
                    {
                        Vector3f outward = tr.Apply(d);
                        Ray ray = new(default, outward, .625f);
                        Assert.True(sphere.TryIntersect(ray, Infinity, out ShapeIntersection hit));
                        SurfaceInteraction si = hit.intr;
                        Normal3f n = Normalize(tr.Apply(new Normal3f(d)));
                        if (reverse ^ tr.SwapsHandedness())
                            n = -n;
                        Assert.True(Length(si.n - n) < Gamma(32));
                        Normal3f du = tr.Apply(2 * Pi * new Normal3f(-d.y, d.x, 0));
                        Normal3f dv = tr.Apply(new Normal3f(0, 0, Pi));
                        Assert.True(Length(si.dndu - du) < Gamma(32) * Length(du));
                        Assert.True(Length(si.dndv - dv) < Gamma(32) * Length(dv));
                        Assert.False(sphere.IntersectP(si.SpawnRay(outward)));
                        Assert.True(sphere.TryIntersect(si.SpawnRay(-outward), Infinity, out ShapeIntersection far));
                        Assert.True(far.tHit > r);
                        Assert.True(sphere.TryIntersectInterface(ray, Infinity, out ShapeIntersection boundary));
                        Assert.Equal(hit.tHit, boundary.tHit);
                        Assert.Equal(si.n, boundary.intr.n);
                        Assert.Equal(si.wo, boundary.intr.wo);
                        Assert.Equal(si.time, boundary.intr.time);
                        Assert.Equal(si.SpawnRay(ray.d).o, boundary.intr.SpawnRay(ray.d).o);
                    }
                }

        Float radius = Float.ScaleB(1, -large);
        Transform id = new();
        Sphere small = new(id, id, false, radius, -radius, radius, 360);
        Assert.True(small.TryIntersect(new Ray(default, new Vector3f(0, 0, 1)), Infinity, out ShapeIntersection pole));
        Assert.Equal(new Normal3f(0, 0, 1), pole.intr.n);
        Assert.True(FMath.Abs(Length(pole.intr.dndv) - Pi) <= Gamma(16));
    }

    // Verify the visibility shortcut against the full intersection, then
    // check the result against an independently known distance.
    private static BilinearIntersection? Patch(Ray ray, Float limit, Point3f a, Point3f b, Point3f c, Point3f d)
    {
        BilinearIntersection? hit = IntersectBilinearPatch(ray, limit, a, b, c, d);
        Assert.Equal(hit.HasValue, BilinearPatch.IntersectBilinearPatchP(ray, limit, a, b, c, d));
        return hit;
    }

    [Fact]
    public void ShadowRaysPreserveSceneDistanceAndOpenEndpoint()
    {
        static void Check(Float size, Float speed)
        {
            Point3f a = new(.5f, -.5f, 3), b = new(1.5f, -.5f, 3);
            Point3f c = new(.5f, .5f, 3), d = new(1.5f, .5f, 3);
            Ray ray = new(new(0, 0, 4 * size), new(speed, 0, -speed));
            Float t = size / speed;
            Assert.Null(Patch(ray, t, size * a, size * b, size * c, size * d));
            var hit = Patch(ray, NextFloatUp(t), size * a, size * b, size * c, size * d);
            Assert.True(hit.HasValue);
            Assert.Equal(t, hit.Value.t);
            Assert.Equal(new Point2f(.5f, .5f), hit.Value.uv);
        }

        foreach (Float speed in new Float[] { 1 / Large, 1, 1024, Large })
        {
            Check(1, speed);
            Check(speed, 1);
            Check(speed, speed);
            Ray r = new(new(.5f, .5f, 2), new(0, 0, -speed));
            Point3f a = new(0, 0, 1), b = new(1, 0, 1), c = new(0, 1, 1), d = new(1, 1, 1);
            var hit = Patch(r, Infinity, a, b, c, d);
            Assert.True(hit.HasValue);
            Assert.Equal(1 / speed, hit.Value.t);
            r.o.z = NextFloatUp((Float)1);
            Assert.Null(Patch(r, Infinity, a, b, c, d));
        }
    }

    [Fact]
    public void SuppressOnlyTheSelfHitOnACurvedPatch()
    {
        // x = y and z = x - 3/16 meets z = xy at x = 1/4 and x = 3/4.
        Point3f a = default, b = new(1, 0, 0), c = new(0, 1, 0), d = new(1, 1, 1);
        foreach (Float speed in new Float[] { 1, 1 << 26, 1f / (1 << 26) })
            foreach (Float sign in new Float[] { -1, 1 })
            {
                Float x = sign > 0 ? 0 : 1, v = speed * sign;
                Ray ray = new(new(x, x, x - 3f / 16), new(v, v, v));
                var first = Patch(ray, 1 / speed, a, b, c, d);
                Assert.True(first.HasValue);
                Assert.Equal(.25f, first.Value.t * speed);
                Assert.Equal(x + sign * .25f, first.Value.uv.x);
                ray.o = ray.At(first.Value.t);
                var second = Patch(ray, 1 / speed, a, b, c, d);
                Assert.True(second.HasValue);
                Assert.Equal(.5f, second.Value.t * speed);
                Assert.Equal(x + sign * .75f, second.Value.uv.x);
            }
    }

    [Fact]
    public void RejectRayLeavingAlmostFoldedPlane()
    {
        Float x0 = -378.592316f, x1 = -93.4702454f, y = -22.5966492f;
        Ray ray = new(new(-244.832916f, -22.5966835f, -157.500732f), new(-248.19342f, -42.0647964f, -138.130966f));
        Assert.Null(Patch(ray, Infinity, new(x0, y, -157.57663f), new(x1, y, -157.57663f),
                          new(x0, y, x1), new(x1, y, -229.491196f)));
    }

    [Fact]
    public void KeepNearOriginAndTangentRoots()
    {
        Float step = Float.ScaleB(1, sizeof(Float) == 4 ? -10 : -26);
        foreach (Float scale in new Float[] { 1, 1 / Large })
            foreach (Float sign in new Float[] { -1, 1 })
                foreach (Float a in new Float[] { .25f, .5f })
                {
                    Float x = (sign > 0 ? a : 1 - a) - sign * step, d = scale * sign;
                    Ray ray = new(scale * new Point3f(x, x, x - a * (1 - a)), new(d, d, d));
                    var hit = Patch(ray, Infinity, default, new(scale, 0, 0), new(0, scale, 0), new(scale, scale, scale));
                    Assert.True(hit.HasValue);
                    Assert.Equal(step, hit.Value.t);
                }
    }

    [Theory]
    [InlineData(CurveType.Flat)]
    [InlineData(CurveType.Cylinder)]
    public void CurveHitMaintainsTheOriginalRayParameter(CurveType type)
    {
        Transform id = new();
        Curve Segment(Float y)
        {
            Point3f[] cp = [new(-3, y, 0), new(-1, y, 0), new(1, y, 0), new(3, y, 0)];
            CurveCommon common = new(cp, .25f, .25f, type, [], id, id, false);
            return new Curve(common, 0, 1);
        }
        foreach (Float d in new Float[] { 1 / Large, 1, Large })
        {
            Ray ray = new(default, new(0, d, 0));
            Curve curve = Segment(2 * d);
            Assert.False(curve.IntersectP(ray, 1));
            Assert.True(curve.IntersectP(ray, 3));
            Assert.True(curve.TryIntersect(ray, 3, out ShapeIntersection hit));
            Assert.Equal(2, hit.tHit);
            Assert.True(InRange(2 * d, hit.intr.pi.y));
            Assert.Equal(new Vector3f(0, -1, 0), hit.intr.wo);
        }
        Curve distant = Segment(0);
        Ray farRay = new(new(0, Large, 0), new(0, -1, 0));
        Assert.False(distant.IntersectP(farRay, Large / 2));
        Assert.True(distant.TryIntersect(farRay, 2 * Large, out ShapeIntersection result));
        Assert.True(FMath.Abs(1 - result.tHit / Large) < 1e-5f);
    }
}
