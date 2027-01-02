// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// CPU intersection and tie-order regressions, including the scenes in
// src/pbrt/cpu/aggregates_test.cpp. No image or integrator is involved.

namespace Pbrt.Tests;

public class AcceleratorParityTests
{
    private static Primitive[] Triangles(Point3f[] points, int[]? indices = null, bool masked = false)
    {
        indices ??= Enumerable.Range(0, points.Length).ToArray();
        TriangleMesh mesh = new(new Transform(), false, indices, points, null, null, null,
                                Enumerable.Range(1, indices.Length / 3).ToArray());
        return Triangle.CreateTriangles(mesh).Select<Shape, Primitive>(shape => masked
            ? new GeometricPrimitive(shape, null, null, default, new FloatConstantTexture(1))
            : new SimplePrimitive(shape, null)).ToArray();
    }

    private static ShapeIntersection Hit(Primitive tree, Ray ray, Float distance, Float limit = Infinity)
    {
        Assert.True(tree.IntersectP(ray, limit));
        Assert.True(tree.TryIntersect(ray, limit, out var hit));
        Assert.Equal(distance, hit.tHit);
        return hit;
    }

    private static void Miss(Primitive tree, Ray ray, Float limit)
    {
        Assert.False(tree.IntersectP(ray, limit));
        Assert.False(tree.TryIntersect(ray, limit, out _));
    }

    // The bounds are deliberately conservative: the ray first descends the
    // thin end of the tree, while the nearest plane stays on the stack.
    private sealed class BoundedPlane(Float extent, Float x) : Primitive
    {
        public override Bounds3f Bounds() => new(new Point3f(1, -1, -1), new Point3f(extent, 1, 1));

        public override ShapeIntersection? Intersect(in Ray r, Float tMax)
        {
            if (r.d.x == 0)
                return null;
            Float t = (x - r.o.x) / r.d.x;
            Point3f p = r.At(t);
            if (t <= 0 || t > tMax || FMath.Abs(p.y) > 1 || FMath.Abs(p.z) > 1)
                return null;
            return new ShapeIntersection(new SurfaceInteraction { pi = p, n = new Normal3f(1, 0, 0) }, t);
        }

        public override bool IntersectP(in Ray r, Float tMax) => Intersect(r, tMax).HasValue;
    }

    [Fact]
    public void DeepMiddleSplitsRetainTheOldestPendingHit()
    {
        // A ratio greater than two isolates the widest remaining box on
        // each split. The binary walk must keep more than 64 siblings.
        Primitive[] planes = new Primitive[71];
        Float extent = 4;
        for (int i = 0; i < planes.Length; ++i, extent *= 2.25f)
            planes[i] = new BoundedPlane(extent, i == planes.Length - 1 ? 1.5f : 3);
        BVHAggregate tree = new(planes, 1, BVHAggregate.SplitMethod.Middle);
#if !PBRT_FLOAT_AS_DOUBLE
        if (tree.MBVH == null)
#endif
        {
            Assert.Equal(2 * planes.Length - 1, tree.NodeCount);
            for (int depth = 0; depth < planes.Length - 1; ++depth)
            {
                var node = tree.GetNode(depth);
                Assert.Equal(0, node.nPrimitives);
                Assert.Equal(0, node.axis);
                Assert.Equal(1, tree.GetNode(node.offset).nPrimitives);
            }
            Assert.Same(planes[^1], tree.GetPrimitive(tree.GetNode(tree.GetNode(0).offset).offset));
        }
        foreach (Vector3f d in new Vector3f[] { new(1, 0, 0), new(1, .125f, -.125f) })
        {
            Ray ray = new(default, d);
            Miss(tree, ray, NextFloatDown((Float)1.5));
            // No early shadow hit on a nearer-in-traversal, more distant plane.
            Hit(tree, ray, 1.5f, 2);
            Assert.Equal(ray.At(1.5f), Hit(tree, ray, 1.5f).intr.p());
        }
    }

    [Theory]
    [InlineData(64)]
    [InlineData(65)]
    [InlineData(75)]
    public void DeepKdTraversalPreservesDeferredIntervals(int depth)
    {
        const int count = 80;
        List<Point3f> points = [];
        for (int z = 1; z <= count; ++z)
        {
            points.Add(z == 1 ? new Point3f(1, 1, z) : new Point3f(-1, -1, z));
            points.Add(new Point3f(1, -1, z));
            points.Add(new Point3f(-1, 1, z));
        }
        // Equal costs pick the first interior z plane. From above, the
        // root's deferred child is the only hit in the positive quadrant.
        KdTreeAggregate tree = new(Triangles([.. points]), 0, 0, maxDepth: depth);
        int index = 0;
        for (int i = 0; i < depth; ++i)
        {
            var node = tree.GetNode(index);
            Assert.False(node.isLeaf);
            Assert.Equal(2, node.axis);
            index = node.aboveChild;
        }
        Assert.True(tree.GetNode(index).isLeaf);
        Ray ray = new(new Point3f(.5f, .5f, count + 1), new Vector3f(0, 0, -1));
        Miss(tree, ray, count - 1);
        Assert.Equal(1, Hit(tree, ray, count, count + 1).intr.faceIndex);
        ray.o = new Point3f(-.5f, -.5f, count + 1);
        Assert.Equal(count, Hit(tree, ray, 1, 2).intr.faceIndex);
    }

    [Fact]
    public void InitialTriangleEndpoint()
    {
        Primitive[] faces = Triangles([new(-1, -1, 4), new(1, -1, 4), new(0, 1, 4)]);
        foreach (Primitive tree in new Primitive[] { new BVHAggregate(faces), new KdTreeAggregate(faces) })
            foreach (Vector3f dir in new Vector3f[] { new(0, 0, 1), new(.25f, .5f, 1) })
            {
                Ray ray = new(new Point3f(-4 * dir.x, -4 * dir.y, 0), dir);
                Miss(tree, ray, NextFloatDown((Float)4));
                Hit(tree, ray, 4, 4);
                Hit(tree, ray, 4, NextFloatUp((Float)4));
            }
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(false, true)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public void CoincidentTriangleOrder(bool tilted, bool masked)
    {
        // Both triangles hit at 4. For a plane the second leaf's strict
        // box excludes the tie. Tilted leaves overlap and the last hit wins.
        Float slope = tilted ? .5f : 0;
        Point3f[] points = [new(-3, -1, 4 - 3 * slope), new(1, -1, 4 + slope), new(0, 2, 4),
                            new(-1, -1, 4 - slope), new(3, -1, 4 + 3 * slope), new(0, 2, 4)];
        Primitive[] faces = Triangles(points);
        if (masked)
            faces[0] = Triangles(points, masked: true)[0];
        BVHAggregate tree = new(faces);
        foreach (int sign in new[] { -1, 1 })
        {
            Ray ray = new(new Point3f(-sign, 0, 0), new Vector3f(.25f * sign, 0, 1));
            int first = sign < 0 ? 2 : 1;
            int expected = tilted ? 3 - first : first;
            Miss(tree, ray, (Float)3.99);
            Assert.Equal(expected, Hit(tree, ray, 4).intr.faceIndex);
            Assert.Equal(expected, Hit(tree, ray, 4, 4).intr.faceIndex);
        }
    }

    [Fact]
    public void DegenerateSiblingContributesToLeafBounds()
    {
        Primitive[] faces = Triangles([new(-1, -1, 4), new(1, -1, 4), new(0, 1, 4),
                                       new(0, 0, 3), new(0, 0, 4), new(0, 0, 5)]);
        BVHAggregate bvh = new(faces);
        Ray ray = new(new Point3f(.1f, 0, 0), new Vector3f(0, 0, 1));
        Assert.Equal(3, bvh.Bounds().pMin.z);
        Assert.Equal(1, Hit(bvh, ray, 4, 4).intr.faceIndex);
    }

    [Theory]
    [InlineData(65535)]
    [InlineData(65536)]
    [InlineData(65537)]
    public void LargeCoincidentLeafKeepsLastFace(int count)
    {
        Primitive[] pair = Triangles([new(-1, -1, 4), new(1, -1, 4), new(0, 2, 4)], [0, 1, 2, 0, 1, 2]);
        Primitive[] faces = Enumerable.Repeat(pair[0], count).ToArray();
        faces[^1] = pair[1];
        foreach (var method in new[] { BVHAggregate.SplitMethod.SAH, BVHAggregate.SplitMethod.HLBVH })
        {
            BVHAggregate tree = new(faces, 1, method);
            foreach (Float dx in new Float[] { 0, -.25f })
            {
                Ray ray = new(new Point3f(-4 * dx, 0, 0), new Vector3f(dx, 0, 1));
                Miss(tree, ray, NextFloatDown((Float)4));
                Assert.Equal(2, Hit(tree, ray, 4, 4).intr.faceIndex);
            }
        }
    }

    [Fact]
    public void ParallelPartitionKeepsTieOrder()
    {
        Primitive[] tris = Triangles([new(-1, -1, 4), new(1, -1, 4), new(0, 2, 4),
                                      new(9, -1, 4), new(11, -1, 4), new(10, 2, 4)],
                                     [0, 1, 2, 0, 1, 2, 3, 4, 5]);
        Primitive[] prims = Enumerable.Repeat(tris[2], 65536).ToArray();
        prims[1] = tris[0];
        prims[^1] = tris[1];
        Ray ray = new(new Point3f(), new Vector3f(0, 0, 1));
        // The global front/back swap puts face 2 ahead of 1.
        Assert.Equal(1, Hit(new BVHAggregate(prims), ray, 4).intr.faceIndex);
    }

    [Fact]
    public void SharedEdgeSplitOrder()
    {
        List<Point3f> points = [new(-1, -1, 4), new(1, -1, 4), new(1, 1, 4), new(-1, 1, 4)];
        List<int> indices = [0, 1, 2, 0, 2, 3];
        for (int x = 4; x <= 10; ++x)
            for (int d = -1; d <= 1; ++d)
            {
                indices.Add(points.Count);
                points.Add(new Point3f(x + d, d == 0 ? 1 : -1, 4));
            }
        Primitive[] faces = Triangles([.. points], [.. indices]);
        Primitive[] trees = [new BVHAggregate(faces[..4], 1, BVHAggregate.SplitMethod.EqualCounts),
                             new KdTreeAggregate(faces)];
        foreach (Primitive tree in trees)
            foreach (Float x in new Float[] { -.25f, 0, .25f })
            {
                Ray ray = new(new Point3f(x, 0, 0), new Vector3f(0, 0, 1));
                Assert.Equal(x < 0 ? 2 : 1, Hit(tree, ray, 4).intr.faceIndex);
            }
    }

    [Fact]
    public void NodeAllocationRetryUsesFullArraySize()
    {
        // The FP64 hair scene has a 2,926,666,904-byte final array. Check
        // the allocation decision without reserving a multi-GiB test heap.
        const int count = 52_261_909;
        long bytes = count * (sizeof(Float) == 8 ? 56L : 32L);
        Assert.True(BVHAggregate.CanRetryNodeAllocation(count, 12L << 30));
        Assert.False(BVHAggregate.CanRetryNodeAllocation(count, bytes));
        Assert.True(BVHAggregate.CanRetryNodeAllocation(count, bytes + 1));
        Assert.False(BVHAggregate.CanRetryNodeAllocation(int.MaxValue, long.MaxValue));
        Assert.False(BVHAggregate.CanRetryNodeAllocation(-1, long.MaxValue));
    }

    [Theory]
    [InlineData(BVHAggregate.SplitMethod.SAH)]
    [InlineData(BVHAggregate.SplitMethod.Middle)]
    [InlineData(BVHAggregate.SplitMethod.EqualCounts)]
    public void ParallelBuildKeepsBothChildrenAfterLargeLeaves(BVHAggregate.SplitMethod method)
    {
        // Force a parallel split with unsplit coincident leaves. A packed
        // traversal must skip unused build slots before the next subtree.
        Primitive[] faces = Triangles([new(-1, -1, 4), new(1, -1, 4), new(0, 1, 4),
                                       new(7, -1, 4), new(9, -1, 4), new(8, 1, 4),
                                       new(15, -1, 4), new(17, -1, 4), new(16, 1, 4)]);
        Primitive[] prims = Enumerable.Repeat(faces[0], 128 * 1024 + 3).ToArray();
        prims[1] = faces[2];
        prims[^2] = faces[1];
        BVHAggregate tree = new(prims, 1, method);
        for (int i = 0; i < faces.Length; ++i)
        {
            Ray ray = new(new Point3f(8 * i, 0, 0), new Vector3f(0, 0, 1));
            Assert.Equal(i + 1, Hit(tree, ray, 4, 4).intr.faceIndex);
        }
        Miss(tree, new Ray(new Point3f(4, 0, 0), new Vector3f(0, 0, 1)), Infinity);
    }

    [Theory]
    [InlineData(1)]
    [InlineData(128)]
    public void SubnormalRayCrossesSlab(int count)
    {
        Float dx = FloatMin / 16;
        Ray ray = new(new Point3f(-dx, 0, 0), new Vector3f(dx, 1, 0));
        List<Point3f> points = [];
        for (int i = 0; i < count; ++i)
        {
            Float y = 2 + 4 * i;
            points.AddRange([new Point3f(0, y, -1), new Point3f(1, y, 0), new Point3f(0, y, 1)]);
        }
        BVHAggregate bvh = new(Triangles([.. points]));
        Miss(bvh, ray, 1);
        Hit(bvh, ray, 2, 4);
    }

    [Fact]
    public void CrossingAndParallelSplitPlane()
    {
        foreach (Float sign in new Float[] { -1, 1 })
        {
            Primitive[] faces = Triangles([new(-8 * sign, 2, 2), new(0, 2, 2), new(0, 2, 3),
                                           new(0, 2, -1), new(sign, 2, 0), new(0, 2, 1)]);
            KdTreeAggregate tree = new(faces);
            foreach (Float dx in new Float[] { 0, -0f, sign * FloatMin / 16 })
            {
                Ray ray = new(new Point3f(-dx, 0, 0), new Vector3f(dx, 1, 0));
                Miss(tree, ray, 1);
                Hit(tree, ray, 2, 4);
            }
        }
    }

    [Fact]
    public void CoplanarRayFindsCloserSibling()
    {
        List<Point3f> points = [];
        foreach (int y in new[] { 2, 3, 5, 7 })
            points.AddRange([new Point3f(0, y, -1), new Point3f(y == 2 ? 1 : -8, y, 0), new Point3f(0, y, 1)]);
        KdTreeAggregate tree = new(Triangles([.. points]));
        foreach (Float dx in new Float[] { 0, -0f })
            Hit(tree, new Ray(new Point3f(), new Vector3f(dx, 1, 0)), 2, 10);
    }

    [Fact]
    public void BilinearPatchTieOrder()
    {
        foreach (Float offset in new Float[] { 0, .5f })
        {
            BilinearPatchMesh mesh = new(new Transform(), false, [0, 1, 2, 3, 4, 5, 6, 7],
                [new(-1 - offset, -1, 0), new(1 - offset, -1, 0), new(-1 - offset, 1, 0), new(1 - offset, 1, 0),
                 new(-1 + offset, -1, 0), new(1 + offset, -1, 0), new(-1 + offset, 1, 0), new(1 + offset, 1, 0)],
                null, null, [13, 19], null);
            BVHAggregate bvh = new(BilinearPatch.CreatePatches(mesh).Select(p => new SimplePrimitive(p, null)).ToArray());
            foreach (Float dx in new Float[] { -.5f, .5f, 0, -0f })
            {
                Ray ray = new(new Point3f(-2 * dx, 0, -2), new Vector3f(dx, 0, 1));
                Assert.Equal(offset > 0 && Float.IsNegative(dx) ? 19 : 13, Hit(bvh, ray, 2).intr.faceIndex);
            }
        }
    }

    [Fact]
    public void CurveTieOrder()
    {
        Transform id = new();
        Material[] materials = [new DiffuseMaterial(null!, null, null), new DiffuseMaterial(null!, null, null)];
        foreach (Float offset in new Float[] { 0, .0625f })
            foreach (Float dx in new Float[] { -.5f, .5f, 0, -0f })
            {
                List<Primitive> curves = [];
                for (int i = 0; i < 2; ++i)
                {
                    Float x = i == 0 ? -offset : offset, z = -dx * x;
                    CurveCommon common = new([new(x, -1.5f, z), new(x, -.5f, z), new(x, .5f, z), new(x, 1.5f, z)],
                                             .5f, .5f, CurveType.Flat, [], id, id, false);
                    curves.Add(new SimplePrimitive(new Curve(common, 0, 1), materials[i]));
                }
                Ray ray = new(new Point3f(-2 * dx, 0, -2), Normalize(new Vector3f(dx, 0, 1)));
                Assert.True(new BVHAggregate(curves).TryIntersect(ray, Infinity, out var hit));
                Assert.Same(materials[offset > 0 && Float.IsNegative(dx) ? 0 : 1], hit.intr.material);
            }
    }

    private static readonly Float large = (Float)Math.ScaleB(1.0, sizeof(Float) == 4 ? 80 : 560);

    [Theory]
    [InlineData(CurveType.Flat)]
    [InlineData(CurveType.Cylinder)]
    [InlineData(CurveType.Ribbon)]
    public void DistantLightShadowThroughScaledInstance(CurveType type)
    {
        // The curve lies at (0, 1, 2) in world space. Its local width
        // enlarges the instance bounds along z until the squared radius
        // overflows, but both the endpoint and the shadow ray stay finite.
        Float z = 2 / large;
        Transform id = new();
        CurveCommon common = new([new(-.3f, 1, z), new(-.1f, 1, z), new(.1f, 1, z), new(.3f, 1, z)],
            .15f, .15f, type, type == CurveType.Ribbon ? [new(0, 0, -1), new(0, 0, -1)] : [], id, id, false);
        Primitive curve = new SimplePrimitive(new Curve(common, 0, 1), null);
        Primitive blocker = new TransformedPrimitive(curve, Scale(1, 1, large));
        Primitive[] receiver = Triangles([new(-3, -3, 4), new(3, -3, 4), new(3, 3, 4), new(-3, 3, 4)],
                                          [0, 1, 2, 0, 2, 3]);
        Primitive[] shapes = [.. receiver, blocker];
        Transform frame = Inverse(LookAt(new Point3f(), new Point3f(0, 1, -2), new Vector3f(1, 0, 0)));
        DistantLight light = new(frame, new ConstantSpectrum(1), 1);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Primitive tree in new Primitive[] { new BVHAggregate(shapes), new KdTreeAggregate(shapes) })
        {
            light.Preprocess(tree.Bounds());
            foreach (int x in new[] { -2, 0, 2 })
            {
                Ray primary = new(new Point3f(x, 0, 0), new Vector3f(0, 0, 1));
                SurfaceInteraction si = Hit(tree, primary, 4).intr;
                LightSampleContext ctx = new(si) { pi = new Point3fi(si.OffsetRayOrigin(si.wo)) };
                Assert.True(light.TrySampleLi(ctx, new Point2f(.5f, .5f), lambda, true, out var sample));
                Ray shadow = si.SpawnRayTo(sample.pLight);
                Assert.True(Float.IsFinite(shadow.d.x) && Float.IsFinite(shadow.d.y) && Float.IsFinite(shadow.d.z));
                Assert.Equal(x == 0, tree.IntersectP(shadow, 1 - ShadowEpsilon));
                Assert.Equal(x == 0, tree.TryIntersect(shadow, 1 - ShadowEpsilon, out _));
            }
        }
    }

    [Fact]
    public void OverflowingSplitCosts()
    {
        Float s = large;
        Primitive[] tris = Triangles([new(-1, -1, 2), new(1, -1, 2), new(0, 1, 2),
                                      new(s, 0, 2), new(2 * s, 0, 2), new(s, s, 2),
                                      new(3 * s, 0, 2), new(4 * s, 0, 2), new(3 * s, s, 2),
                                      new(5 * s, 0, 2), new(6 * s, 0, 2), new(5 * s, s, 2)]);
        foreach (var method in new[] { BVHAggregate.SplitMethod.SAH, BVHAggregate.SplitMethod.HLBVH })
        {
            BVHAggregate tree = new(tris, 1, method);
            Ray ray = new(new Point3f(), new Vector3f(0, 0, 1));
            Hit(tree, ray, 2, 3);
            Miss(tree, ray, 1);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ExtremeTriangleCoordinates(bool masked)
    {
        foreach (Float s in new Float[] { 1, large, 1 / large })
            foreach (Float z in new Float[] { 1, s })
            {
                BVHAggregate bvh = new(Triangles([new(-s, 2 * s, -z), new(s, 2 * s, -z), new(0, 2 * s, z)], masked: masked));
                Ray ray = new(new Point3f(), new Vector3f(0, s, 0));
                Miss(bvh, ray, 1);
                Miss(bvh, new Ray(new Point3f(2 * s, 0, 0), ray.d), 3);
                var hit = Hit(bvh, ray, 2, 3);
                Assert.Equal(new Normal3f(0, -1, 0), hit.intr.n);
                Assert.Equal(hit.intr.n, hit.intr.shading.n);
            }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void TinyObliqueTarget(bool masked)
    {
        int power = sizeof(Float) == 4 ? 22 : 51;
        foreach (int extra in new[] { 0, 4, 32 })
        {
            Float h = (Float)Math.ScaleB(1.0, -power - extra);
            BVHAggregate bvh = new(Triangles([new(-h, -h, 2), new(h, -h, 2), new(0, h, 2)], masked: masked));
            Ray ray = new(new Point3f(0, -1, 0), new Vector3f(0, 1, 2));
            Miss(bvh, ray, NextFloatDown((Float)1));
            Miss(bvh, new Ray(new Point3f(h, -1, 0), ray.d), 1);
            Hit(bvh, ray, 1, 1);
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void SmallAdjacentTriangles(bool masked)
    {
        Float h = (Float)Math.ScaleB(1.0, sizeof(Float) == 4 ? -21 : -51);
        BVHAggregate bvh = new(Triangles([new(-h, -h, 1), new(h, -h, 1), new(h, h, 1), new(-h, h, 1)],
                                         [0, 1, 2, 0, 2, 3], masked));
        foreach (Float x in new Float[] { -h / 2, 0, h / 2 })
        {
            Ray ray = new(new Point3f(x, 0, 0), new Vector3f(0, 0, 1));
            Miss(bvh, ray, .5f);
            var hit = Hit(bvh, ray, 1, 2);
            foreach (Float z in new Float[] { -1, 1 })
            {
                Vector3f d = new(0, 0, z);
                Miss(bvh, new Ray(new Point3f(x, 0, 1), d), 2);
                Miss(bvh, hit.intr.SpawnRay(d), 2);
            }
        }
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [Fact]
    public void GrazingShadowAtGenericLeaf()
    {
        Transform d = Translate(new Vector3f(0, 2.4f, 5)) * RotateX(-90);
        Disk disk = new(d, Inverse(d), false, 0, 2, 0, 360);
        Transform s = Translate(new Vector3f(0, -1.6f, 5));
        Sphere sphere = new(s, Inverse(s), false, 1.5f, -1.5f, 1.5f, 360);
        BVHAggregate bvh = new([new SimplePrimitive(disk, null), new SimplePrimitive(sphere, null)]);
        Ray ray = new(new Point3f(-3.21307278f, 2.39995337f, .159076929f),
                      new Vector3f(1.85490906f, 4.67300415e-5f, 4.53416443f));
        Float limit = 1 - ShadowEpsilon;
        Assert.True(disk.IntersectP(ray, limit));
        Assert.False(disk.Bounds().IntersectP(ray.o, ray.d, limit));
        Miss(bvh, ray, limit);
    }

    [Fact]
    public void SplitAxisOrderAtMediumBoundary()
    {
        Transform d = Translate(new Vector3f(0, -170, -50));
        Disk disk = new(d, Inverse(d), false, 0, 1000, 0, 360);
        Transform s = Translate(new Vector3f(0, -120, -50));
        Sphere sphere = new(s, Inverse(s), false, 45, -45, 45, 360);
        Ray ray = new(new Point3f(.566702724f, -104.801994f, -37.4023094f),
                      new Vector3f(-.728201091f, .591733336f, -.34579578f));
        var plane = disk.Intersect(ray)!.Value;
        Assert.True(sphere.Intersect(ray)!.Value.tHit < plane.tHit);
        Assert.False(sphere.IntersectP(ray, plane.tHit));
        BVHAggregate bvh = new([new SimplePrimitive(sphere, null), new SimplePrimitive(disk, null)]);
        Assert.Equal(plane.intr.n, Hit(bvh, ray, plane.tHit).intr.n);
    }
#endif
}
