// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// pbrt has no tests for the primitives and aggregates, so these check the
// BVH and kd-tree against brute-force intersection of every primitive, and
// the standard library algorithms against their specified postconditions.

namespace Pbrt.Tests;

public class AggregatesTests
{
#if !PBRT_FLOAT_AS_DOUBLE
    // At z=6 these shear products and sums straddle a 3D checker boundary
    // if fused. IntersectTriangle rounds the multiply before the add.
    [Theory]
    [InlineData(false, false)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public void TriangleShearPreservesCheckerCell(bool packed, bool alpha)
    {
        Point3f[] p = [new(-5, -5, 6), new(5, 5, 6), new(5, -5, 6)];
        Ray ray = new(new Point3f(0, 0, 0), new Vector3f(-4, -5, 9));
        if (!packed)
        {
            var h = Triangle.IntersectTriangle(ray, 100, p[0], p[1], p[2]);
            Assert.True(h.HasValue);
            Assert.Equal(0.76666671f, h.Value.b0);
            Assert.Equal(0.16666666f, h.Value.b1);
            Assert.Equal(0.06666668f, h.Value.b2);
            return;
        }
        if (!System.Runtime.Intrinsics.X86.Avx2.IsSupported || !System.Runtime.Intrinsics.X86.Fma.IsSupported)
            return;
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2], p, null, null, null, null);
        BVHBatchInput batch = new();
        batch.AddTriMesh(mesh, null, null, default, false, alpha ? new ConstantAlpha(1) : null);
        using var tree = MBVH8Tree.Build(batch, 1, BVHAggregate.SplitMethod.SAH);
        Assert.True(tree.IntersectP(ray, 100));
        Assert.True(tree.TryIntersect(ray, 100, out var hit));
        Assert.Equal(6.00000048f, hit.intr.p().z);
    }

    [Theory]
    [InlineData(1, 1.9f, 1, 2)] // Equal centers share one leaf.
    [InlineData(3, 1.9f, 1, 1)]
    [InlineData(3, 1.9f, 15, 1)] // Last inline count.
    [InlineData(3, 1.9f, 16, 1)] // Stored range.
    [InlineData(3, 2f, 1, 2)]   // A genuinely closer leaf still wins.
    public void PackedInstanceLeafInterval(float x, float firstZ, int copies, int expected)
    {
        if (!System.Runtime.Intrinsics.X86.Avx2.IsSupported || !System.Runtime.Intrinsics.X86.Fma.IsSupported)
            return;

        static MBVH8Tree Patch(float x, float y, float z, int face)
        {
            BilinearPatchMesh mesh = new(new Transform(), false, [0, 1, 2, 3],
                [new(-1, -y, z), new(x, -y, z), new(-1, y, z), new(x, y, z)], null, null, [face], null);
            BVHBatchInput batch = new();
            batch.AddQuadMesh(mesh, null, null, default, false);
            return MBVH8Tree.Build(batch, 1, BVHAggregate.SplitMethod.SAH);
        }

        // The second patch rounds t below its plane. A translated sibling
        // widens the quantization interval without intersecting the ray.
        const float z = 1.9f;
        using var first = Patch(1, 1, firstZ, 1);
        using var second = Patch(x, 3, z, 2);
        StaticInstanceTransform identity = new(new Transform());
        Transform off = Translate(new Vector3f(20, 0, -1));
        BVHBatchInput instances = new();
        instances.AddInstance(first, identity, first.RootBounds);
        instances.AddInstance(first, new StaticInstanceTransform(off), off.Apply(first.RootBounds));
        for (int i = 0; i < copies; ++i)
            instances.AddInstance(second, identity, second.RootBounds);
        using var tree = MBVH8Tree.Build(instances, 1, BVHAggregate.SplitMethod.SAH);
        Ray ray = new(new Point3f(), new Vector3f(0, 0, 1));
        Assert.True(second.TryIntersect(ray, z, out var local));
        Assert.True(local.tHit < z);
        Assert.True(tree.TryIntersect(ray, Infinity, out var hit));
        Assert.Equal(expected, hit.intr.faceIndex);
        Assert.Equal(expected == 1 ? firstZ : local.tHit, hit.tHit);

        // At the initial distance limit, the second leaf must still be visited.
        Assert.True(tree.TryIntersect(ray, z, out var endpoint));
        Assert.Equal(2, endpoint.intr.faceIndex);
        Assert.Equal(local.tHit, endpoint.tHit);
        Assert.True(tree.IntersectP(ray, z));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void PackedMeshPositions(bool alpha)
    {
        if (!System.Runtime.Intrinsics.X86.Avx2.IsSupported || !System.Runtime.Intrinsics.X86.Fma.IsSupported)
            return;
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2, 2, 1, 3],
            [new(0, 0, 0), new(2, 0, 0), new(0, 2, 0), new(2, 2, 0)], null, null,
            [new(0, 0), new(1, 0), new(0, 1), new(1, 1)], [17, 29]);
        BVHBatchInput batch = new();
        batch.AddTriMesh(mesh, null, null, default, false, null, [0]);
        batch.AddTriMesh(mesh, null, null, default, false, alpha ? new ConstantAlpha(1) : null, [1]);
        using var child = MBVH8Tree.Build(batch, 1, BVHAggregate.SplitMethod.SAH);
        Transform transform = Translate(new Vector3f(1, 2, 3)) * Scale(2, 1, 0.5f);
        BVHBatchInput instances = new();
        instances.AddInstance(child, new StaticInstanceTransform(transform), transform.Apply(child.RootBounds));
        using var tree = MBVH8Tree.Build(instances, 1, BVHAggregate.SplitMethod.SAH);
        Ray[] rays = [new(new Point3f(2, 2.5f, 0), new Vector3f(0, 0, 1)),
                      new(new Point3f(4, 3.5f, 0), new Vector3f(0, 0, 1)),
                      new(new Point3f(3, 3, 0), new Vector3f(0, 0, 1))];
        ShapeIntersection[] expected = new ShapeIntersection[rays.Length];
        for (int i = 0; i < rays.Length; ++i)
            Assert.True(tree.TryIntersect(rays[i], Infinity, out expected[i]));
        Assert.Equal(2, child.CompactMeshes());
        Assert.Equal(0, child.CompactMeshes());
        Assert.Equal(4, mesh.p.Length); // caller-owned mesh is still usable
        for (int i = 0; i < rays.Length; ++i)
        {
            Assert.True(tree.IntersectP(rays[i], Infinity));
            Assert.True(tree.TryIntersect(rays[i], Infinity, out var hit));
            Assert.Equal(expected[i].tHit, hit.tHit);
            Assert.Equal(expected[i].intr.p(), hit.intr.p());
            Assert.Equal(expected[i].intr.n, hit.intr.n);
            Assert.Equal(expected[i].intr.uv, hit.intr.uv);
            Assert.Equal(expected[i].intr.dpdu, hit.intr.dpdu);
            Assert.Equal(expected[i].intr.faceIndex, hit.intr.faceIndex);
        }
    }

    [Fact]
    public void PreserveAreaAndMixedTrianglePositions()
    {
        if (!System.Runtime.Intrinsics.X86.Avx2.IsSupported || !System.Runtime.Intrinsics.X86.Fma.IsSupported)
            return;
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2],
            [new(-1, -1, 0), new(1, -1, 0), new(0, 1, 0)], null, null, null, null);
        BVHBatchInput area = new();
        area.AddTriMesh(mesh, null, new Light?[1], default, false, null);
        using var lightTree = MBVH8Tree.Build(area, 1, BVHAggregate.SplitMethod.SAH);
        Assert.Equal(0, lightTree.CompactMeshes());
        BVHBatchInput mixed = new();
        mixed.AddTriMesh(mesh, null, null, default, false, null);
        Sphere sphere = new(new Transform(), new Transform(), false, 0.1f, -0.1f, 0.1f, 360);
        mixed.AddGeneric(new SimplePrimitive(sphere, null)); // force a shared-centroid mixed leaf
        using var mixedTree = MBVH8Tree.Build(mixed, 1, BVHAggregate.SplitMethod.SAH);
        Assert.Equal(0, mixedTree.CompactMeshes());
        Assert.True(mixedTree.TryIntersect(new Ray(new Point3f(0.25f, 0, -1), new Vector3f(0, 0, 1)),
                                           Infinity, out _));
    }

    [Theory]
    [InlineData(224)]
    [InlineData(256)]
    public void TraversalStackSpillsWithoutLosingPendingChildren(int capacity)
    {
        Span<int> stack = stackalloc int[capacity];
        int sp = 0;
        for (int node = 0; node < 150; ++node)
        {
            stack = MBVH8Tree.ReserveChildren(stack, sp);
            for (int i = 0; i < 8; ++i)
                stack[sp++] = node * 8 + i;
            --sp;
        }
        Assert.True(stack.Length > capacity * 2);
        while (sp > 0)
        {
            --sp;
            Assert.Equal(sp / 7 * 8 + sp % 7, stack[sp]);
        }
    }

    [Fact]
    public void ParallelHoareSplitIsAPermutation()
    {
        var prims = new MBVH8Tree.BVHBuildPrim[65539];
        for (int i = 0; i < prims.Length; ++i)
        {
            float x = i % 5 == 0 ? 0 : 10;
            prims[i] = new() { MinX = x, MaxX = x + 1, MaxY = 1, MaxZ = 1, ElemIndex = i };
        }
        int left = MBVH8Tree.PartitionForTesting(prims, 0.5f, 10);
        Assert.Equal((prims.Length + 4) / 5, left);
        bool[] seen = new bool[prims.Length];
        for (int i = 0; i < prims.Length; ++i)
        {
            int id = prims[i].ElemIndex;
            Assert.False(seen[id]);
            seen[id] = true;
            Assert.Equal(i < left, id % 5 == 0);
        }
    }
#endif

    private static List<Primitive> RandomScene(RNG rng, int nTris, int nSpheres, bool quantize)
    {
        Float Coord() => quantize ? (int)(rng.Uniform<Float>() * 17 - 8) * 0.5f : Lerp(rng.Uniform<Float>(), -10, 10);

        List<Point3f> p = [];
        List<int> indices = [];
        for (int i = 0; i < nTris; ++i)
        {
            Point3f c = new(Coord(), Coord(), Coord());
            for (int v = 0; v < 3; ++v)
            {
                Vector3f offset = quantize
                    ? new Vector3f((int)(rng.Uniform<Float>() * 3) * 0.25f, (int)(rng.Uniform<Float>() * 3) * 0.25f,
                                   (int)(rng.Uniform<Float>() * 3) * 0.25f)
                    : new Vector3f(rng.Uniform<Float>() - 0.5f, rng.Uniform<Float>() - 0.5f, rng.Uniform<Float>() - 0.5f) * 2;
                indices.Add(p.Count);
                p.Add(c + offset);
            }
        }

        List<Primitive> prims = [];
        if (nTris > 0)
        {
            TriangleMesh mesh = new(new Transform(), false, indices, p, null, null, null, null);
            foreach (Shape s in Triangle.CreateTriangles(mesh))
                prims.Add(new SimplePrimitive(s, null));
        }
        for (int i = 0; i < nSpheres; ++i)
        {
            Transform renderFromObject = Translate(new Vector3f(Coord(), Coord(), Coord()));
            Float radius = 0.1f + rng.Uniform<Float>() * 2;
            Sphere sphere = new(renderFromObject, Inverse(renderFromObject), false, radius, -radius, radius, 360);
            prims.Add(new GeometricPrimitive(sphere, null, null, new MediumInterface(), null));
        }
        return prims;
    }

    private static Ray RandomRay(ref RNG rng)
    {
        Point3f o = new(Lerp(rng.Uniform<Float>(), -15, 15), Lerp(rng.Uniform<Float>(), -15, 15),
                        Lerp(rng.Uniform<Float>(), -15, 15));
        Point3f t = new(Lerp(rng.Uniform<Float>(), -8, 8), Lerp(rng.Uniform<Float>(), -8, 8),
                        Lerp(rng.Uniform<Float>(), -8, 8));
        return new Ray(o, t - o);
    }

    private static IEnumerable<Primitive> Accelerators(List<Primitive> prims)
    {
        foreach (BVHAggregate.SplitMethod m in Enum.GetValues<BVHAggregate.SplitMethod>())
        {
            yield return new BVHAggregate(prims, 1, m);
            yield return new BVHAggregate(prims, 4, m);
        }
        yield return new KdTreeAggregate(prims);
        yield return new KdTreeAggregate(prims, 80, 1, 0.5f, 4, -1);
        yield return new KdTreeAggregate(prims, 5, 1, 0.5f, 1, 3);
    }

    [Theory]
    [InlineData(1, 0, false)]
    [InlineData(2, 1, false)]
    [InlineData(500, 20, false)]
    [InlineData(500, 20, true)]
    [InlineData(3000, 0, true)]
    public void MatchesBruteForce(int nTris, int nSpheres, bool quantize)
    {
        RNG rng = new((ulong)(nTris * 31 + nSpheres), 7);
        List<Primitive> prims = RandomScene(rng, nTris, nSpheres, quantize);
        Bounds3f sceneBounds = new();
        foreach (Primitive prim in prims)
            sceneBounds = Union(sceneBounds, prim.Bounds());

        Ray[] rays = new Ray[300];
        Float[] tMax = new Float[rays.Length];
        for (int i = 0; i < rays.Length; ++i)
        {
            rays[i] = RandomRay(ref rng);
            tMax[i] = (i % 3) switch { 0 => Infinity, 1 => 1, _ => 0.5f };
        }

        foreach (Primitive accel in Accelerators(prims))
        {
            Bounds3f b = accel.Bounds();
            Assert.True(Inside(sceneBounds.pMin, b) && Inside(sceneBounds.pMax, b));
            int nHits = 0;
            for (int i = 0; i < rays.Length; ++i)
            {
                // Closest hit over all primitives
                Float t = tMax[i];
                bool any = false;
                foreach (Primitive prim in prims)
                    if (prim.Intersect(rays[i], t) is { } si)
                    {
                        t = si.tHit;
                        any = true;
                    }

                ShapeIntersection? hit = accel.Intersect(rays[i], tMax[i]);
                Assert.Equal(any, hit.HasValue);
                Assert.Equal(any, accel.IntersectP(rays[i], tMax[i]));
                if (any)
                {
                    Assert.Equal(t, hit!.Value.tHit);
                    ++nHits;
                }
            }
            if (prims.Count > 10)
                Assert.True(nHits > 10, $"nHits {nHits}");
        }
    }

    [Fact]
    public void TransformedAndAnimated()
    {
        RNG rng = new(3);
        List<Primitive> prims = RandomScene(rng, 200, 5, false);
        BVHAggregate bvh = new(prims, 4);
        Transform renderFromPrimitive = Translate(new Vector3f(1, 2, 3)) * RotateY(30) * Scale(1, 2, 0.5f);
        TransformedPrimitive tp = new(bvh, renderFromPrimitive);
        Assert.Equal(renderFromPrimitive.Apply(bvh.Bounds()), tp.Bounds());

        AnimatedTransform at = new(new Transform(), 0, Translate(new Vector3f(3, 0, 1)), 1);
        AnimatedPrimitive ap = new(bvh, at);
        Bounds3f ab = ap.Bounds();
        Assert.True(Inside(bvh.Bounds().pMin, ab) && Inside(bvh.Bounds().pMax + new Vector3f(3, 0, 1), ab));

        int nHits = 0;
        for (int i = 0; i < 300; ++i)
        {
            Ray r = RandomRay(ref rng);
            r.time = rng.Uniform<Float>();

            // Transformed: same as intersecting the ray in primitive space
            Float tMax = Infinity;
            Ray rp = renderFromPrimitive.ApplyInverseGeometryRay(r, ref tMax, out Float offset);
            ShapeIntersection? si = tp.Intersect(r);
            ShapeIntersection? sip = bvh.Intersect(rp, tMax);
            Assert.Equal(sip.HasValue, si.HasValue);
            Assert.Equal(sip.HasValue, tp.IntersectP(r));
            if (si.HasValue)
            {
                ++nHits;
                // The parent t is the first limit that includes the local hit
                // after advancing the origin into primitive space.
                Float localT = sip!.Value.tHit;
                Assert.True(si.Value.tHit - offset >= localT);
                Assert.True(NextFloatDown(si.Value.tHit) - offset < localT);
                Point3f p = renderFromPrimitive.Apply(sip.Value.intr.p());
                Assert.True(Distance(p, si.Value.intr.p()) < 1e-3f);
            }

            // Animated: same as the transformed primitive at the ray's time
            Transform interp = at.Interpolate(r.time);
            TransformedPrimitive tpAtTime = new(bvh, interp);
            ShapeIntersection? sia = ap.Intersect(r), sit = tpAtTime.Intersect(r);
            Assert.Equal(sit.HasValue, sia.HasValue);
            Assert.Equal(sit.HasValue, ap.IntersectP(r));
            if (sia.HasValue)
                Assert.Equal(sit!.Value.tHit, sia.Value.tHit);
        }
        Assert.True(nHits > 10);
    }

    private sealed class ConstantAlpha(Float a) : FloatTexture
    {
        public override Float Evaluate(in TextureEvalContext ctx) => a;
    }

    [Fact]
    public void ExactGeometryRayAxes()
    {
        Float large = Float.ScaleB(1, sizeof(Float) == 4 ? 23 : 52);
        Float high = Float.ScaleB(1.5f, sizeof(Float) == 4 ? 127 : 1023);
        foreach (Float sign in new Float[] { -1, 1 })
        {
            Transform tr = Translate(new Vector3f(0, 0, sign * large));
            foreach (Float distance in new Float[] { .5f, .75f, NextFloatDown((Float)1), 1 })
            {
                Ray ray = new(new Point3f(0, 0, sign * distance), new Vector3f(0, 0, sign));
                Float limit = 8, reference = 8;
                Ray q = tr.ApplyGeometryRay(ray, ref limit, out Float offset);
                Ray ordinary = tr.Apply(ray, ref reference);
                Assert.True(reference < 8);
                if (distance == 1)
                {
                    Assert.Equal(sign * (large + 1), q.o.z);
                    Assert.Equal(8, limit);
                    Assert.Equal(0, offset);
                }
                else
                {
                    Assert.Equal(ordinary.o, q.o);
                    Assert.Equal(reference, limit);
                    Assert.True(offset > 0);
                }
            }
            Ray far = new(new Point3f(sign * high, 0, 0), new Vector3f(1, 0, 0));
            Float t = 8;
            Transform id = new(), undo = Translate(new Vector3f(-sign * high, 0, 0));
            Assert.Equal(far.o.x, id.ApplyGeometryRay(far, ref t, out _).o.x);
            Assert.Equal(0, undo.ApplyGeometryRay(far, ref t, out _).o.x);
            Assert.Equal(8, t);
        }
        Transform mixed = Translate(new Vector3f(0, 0, large)) * Scale(2, 1, 1);
        Ray r = new(new Point3f(1, 0, 1), new Vector3f(0, 0, 1));
        Float maximum = 8;
        Assert.Equal(large + 1, mixed.ApplyGeometryRay(r, ref maximum, out _).o.z);
        Assert.Equal(8, maximum);
        r.d = new Vector3f(1, 0, 0);
        mixed.ApplyGeometryRay(r, ref maximum, out _);
        Assert.True(maximum < 8);
    }

    [Fact]
    public void NearTranslatedCurve()
    {
        Float large = Float.ScaleB(1, sizeof(Float) == 4 ? 23 : 52);
        foreach (Float z in new Float[] { large, 2 * large })
        {
            Float h = z + 4;
            Transform id = new(), move = Translate(new Vector3f(0, 0, -z));
            Point3f[] cp = [new(0, -1.5f, h), new(0, -.5f, h), new(0, .5f, h), new(0, 1.5f, h)];
            CurveCommon common = new(cp, .5f, .5f, CurveType.Flat, [], id, id, false);
            BVHAggregate blas = new([new SimplePrimitive(new Curve(common, 0, 1), null)]);
            TransformedPrimitive instance = new(blas, move);
            AnimatedTransform motion = new(Translate(new Vector3f(-1, 0, -z)), 0,
                                           Translate(new Vector3f(1, 0, -z)), 1);
            AnimatedPrimitive animated = new(blas, motion);
            Ray ray = new(new Point3f(0, 0, 0), new Vector3f(0, 0, 1), .5f);
            foreach (Primitive p in new Primitive[] { instance, new BVHAggregate([instance]), animated })
            {
                Assert.True(p.TryIntersect(ray, 4, out var hit));
                Assert.Equal(4, hit.tHit);
                Assert.Equal(NextFloatUp((Float)4), hit.intr.p().z);
                Assert.True(p.IntersectP(ray, 4));
                Assert.False(p.IntersectP(ray, NextFloatDown((Float)4)));
                Assert.False(p.TryIntersect(ray, NextFloatDown((Float)4), out _));
                Assert.False(p.IntersectP(hit.intr.SpawnRay(-ray.d), Infinity));
            }
        }
    }

    [Theory]
    [InlineData(BVHAggregate.SplitMethod.SAH)]
    [InlineData(BVHAggregate.SplitMethod.HLBVH)]
    public void LargeShuffledGridPreservesEveryFace(BVHAggregate.SplitMethod method)
    {
        // Cross the parallel SAH split threshold. The same geometry also
        // spans many Morton treelets, with input order unrelated to either.
        const int width = 128, count = width * 64;
        Point3f[] positions = new Point3f[3 * count];
        int[] faces = new int[count];
        for (int i = 0; i < count; ++i)
        {
            int cell = (i * 4051 + 17) % count;
            int x = cell % width, y = cell / width;
            positions[3 * i] = new(x, y, 4);
            positions[3 * i + 1] = new(x + .5f, y, 4);
            positions[3 * i + 2] = new(x, y + .5f, 4);
            faces[i] = cell + 1;
        }
        TriangleMesh mesh = new(new Transform(), false, Enumerable.Range(0, positions.Length).ToArray(),
                                positions, null, null, null, faces);
        Primitive[] prims = [.. Triangle.CreateTriangles(mesh).Select(s => new SimplePrimitive(s, null))];
        BVHAggregate tree = new(prims, 4, method);
        for (int i = 0; i < count; ++i)
        {
            Ray ray = new(new Point3f(i % width + .125f, i / width + .125f, 0), new Vector3f(0, 0, 1));
            Assert.True(tree.TryIntersect(ray, 4, out var hit));
            Assert.Equal(i + 1, hit.intr.faceIndex);
            Assert.Equal(4, hit.tHit);
            Assert.False(tree.IntersectP(ray, NextFloatDown((Float)4)));
        }
    }

    private static Primitive HLBVHFace(int index, Point3f[] positions)
    {
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2], positions, null, null, null, [index]);
        return new SimplePrimitive(Triangle.CreateTriangles(mesh)[0], null);
    }

    [Theory]
    [InlineData(1)]
    [InlineData(255)]
    public void HLBVHUpperSplitOrdersTwoTreelets(int maxPrimsInNode)
    {
        // The highest differing Morton bit orders these faces by y. The
        // treelet centroids span more in x, so the upper SAH orders by x.
        Primitive left = HLBVHFace(31, [new(-2, -1, 4), new(1, -1, 4), new(-.5f, 1.5f, 4)]);
        Primitive right = HLBVHFace(41, [new(-1, -1.5f, 4), new(2, -1.5f, 4), new(.5f, 1, 4)]);
        foreach (bool reversed in new[] { false, true })
        {
            BVHAggregate tree = new(reversed ? [right, left] : [left, right], maxPrimsInNode,
                                    BVHAggregate.SplitMethod.HLBVH);
            foreach (int dx in new[] { 0, 1, -1 })
            {
                Ray ray = new(new Point3f(-dx, 0, 0), new Vector3f(.25f * dx, 0, 1));
                Assert.True(tree.TryIntersect(ray, Infinity, out var hit));
                Assert.Equal(4, hit.tHit);
                Assert.Equal(dx < 0 ? 41 : 31, hit.intr.faceIndex);
                Assert.False(tree.IntersectP(ray, NextFloatDown((Float)4)));
            }
        }
    }

    [Fact]
    public void HLBVHUpperSplitComparesNormalizedCosts()
    {
        // The raw costs differ by one FP32 ULP. After normalization they
        // tie in FP32 (first split wins), but remain distinct in FP64.
        Primitive a = HLBVHFace(31, [new(-2.375f, -2, 4), new(1.625f, -2, 4), new(-.375f, 2, 4)]);
        Primitive b = HLBVHFace(41, [new(-2, -2.625f, 4), new(2, -2.625f, 4), new(0, 1.375f, 4)]);
        Primitive c = HLBVHFace(51, [new(-1.625f, -2, 4), new(2.3750005f, -2, 4), new(.375f, 2, 4)]);
        BVHAggregate tree = new([a, b, c], 1, BVHAggregate.SplitMethod.HLBVH);
        Ray ray = new(new Point3f(0, 0, 0), new Vector3f(0, 0, 1));
        Assert.True(tree.TryIntersect(ray, Infinity, out var hit));
        Assert.Equal(4, hit.tHit);
        Assert.Equal(sizeof(Float) == 4 ? 31 : 41, hit.intr.faceIndex);
    }

    [Fact]
    public void InstanceParentParameter()
    {
        // The translated face at t=5 is behind the face at t=4.
        Float z = (Float)Math.ScaleB(1.0, sizeof(Float) == 4 ? 23 : 52);
        Transform id = new(), xf = Translate(new Vector3f(0, 0, -z));
        TriangleMesh mesh = new(id, false, [0, 1, 2, 3, 4, 5],
            [new(-2, -2, z), new(2, -2, z), new(0, 2, z), new(-2, -2, 1), new(2, -2, 1), new(0, 2, 1)],
            null, null, null, [17, 31]);
        List<Primitive> faces = [];
        foreach (Shape shape in Triangle.CreateTriangles(mesh))
            faces.Add(new SimplePrimitive(shape, null));
        BVHAggregate blas = new([faces[0]]);
        TransformedPrimitive instance = new(blas, xf);
        AnimatedTransform motion = new(Translate(new Vector3f(-1, 0, -z)), 0, Translate(new Vector3f(1, 0, -z)), 1);
        AnimatedPrimitive moving = new(blas, motion);
        foreach (Primitive prim in new Primitive[] { instance, new BVHAggregate([instance]), moving })
        {
            foreach (Float time in new Float[] { 0, .5f, 1 })
            {
                Ray ray = new(new Point3f(0, 0, 5), new Vector3f(0, 0, -1), time);
                Assert.True(prim.TryIntersect(ray, Infinity, out var hit));
                Assert.Equal(5, hit.tHit);
                Assert.Equal(0, hit.intr.p().z);
                Assert.True(prim.IntersectP(ray, hit.tHit));
                Assert.True(prim.TryIntersect(ray, hit.tHit, out _));
                Assert.False(prim.IntersectP(ray, NextFloatDown(hit.tHit)));
                Assert.False(prim.TryIntersect(ray, NextFloatDown(hit.tHit), out _));
                BVHAggregate scene = new([prim, faces[1]]);
                Assert.True(scene.TryIntersect(ray, Infinity, out hit));
                Assert.Equal(4, hit.tHit);
                Assert.Equal(31, hit.intr.faceIndex);
            }
        }

        // Non-unit scale shifts both origins. Both shifts must be restored.
        foreach (Float s in new Float[] { 1, 2 })
        {
            Transform scale = Scale(1, 1, s);
            TransformedPrimitive inner = new(faces[1], scale);
            BVHAggregate middle = new([inner]);
            BVHAggregate nested = new([new TransformedPrimitive(middle, scale)]);
            Ray shortRay = new(new Point3f(0, 0, 2 * s * s), new Vector3f(0, 0, -s * s));
            Float limit = 1;
            Ray local = scale.ApplyInverseGeometryRay(shortRay, ref limit, out Float first);
            scale.ApplyInverseGeometryRay(local, ref limit, out Float second);
            Assert.Equal(s != 1, first > 0 && second > 0);
            Assert.True(nested.TryIntersect(shortRay, Infinity, out var nestedHit));
            Assert.Equal(1, nestedHit.tHit);
            Assert.True(nested.IntersectP(shortRay, nestedHit.tHit));
            Assert.True(nested.TryIntersect(shortRay, nestedHit.tHit, out _));
            Float before = NextFloatDown(nestedHit.tHit);
            Assert.False(nested.IntersectP(shortRay, before));
            Assert.False(nested.TryIntersect(shortRay, before, out _));
        }
    }

    [Fact]
    public void CurveNonUnitRayEndpoint()
    {
        Transform id = new();
        Point3f[] cp = [new(-1, 0, 0), new(-.4f, .35f, .3f), new(.4f, -.2f, -.1f), new(1, 0, .2f)];
        CurveCommon common = new(cp, .25f, .08f, CurveType.Cylinder, [], id, id, false);
        Curve segment = new(common, .25f, .5f);
        Ray ray = new(new Point3f(-.37f, .14f, -1.5f), new Vector3f(.17f, -.08f, 1.2f));
        Assert.True(segment.TryIntersect(ray, Infinity, out var hit));
        Assert.True(segment.IntersectP(ray, hit.tHit));
        Assert.True(segment.TryIntersect(ray, hit.tHit, out _));
        Assert.False(segment.IntersectP(ray, NextFloatDown(hit.tHit)));

        Float large = (Float)Math.ScaleB(1.0, sizeof(Float) == 4 ? 80 : 560);
        foreach (Float y in new Float[] { 1, 1.015625f, 1.21875f })
        {
            Point3f[] flat = [new(-3, y, 0), new(-1, y, 0), new(1, y, 0), new(3, y, 0)];
            Curve curve = new(new CurveCommon(flat, .25f, .25f, CurveType.Flat, [], id, id, false), 0, 1);
            foreach (Float d in new Float[] { 1.0625f * large, 2.3125f * large, 1 / (1.625f * large) })
            {
                Ray scaled = new(new Point3f(0, 0, 0), new Vector3f(0, d, 0));
                Assert.True(curve.TryIntersect(scaled, Infinity, out hit));
                Assert.Equal(y / d, hit.tHit);
                Assert.True(curve.IntersectP(scaled, hit.tHit));
                Assert.False(curve.IntersectP(scaled, NextFloatDown(hit.tHit)));
            }
        }
    }

    [Fact]
    public void CurveParentParameter()
    {
        Transform id = new();
        Point3f[] cp = [new(-3, 0, 1), new(-1, 0, 1), new(1, 0, 1), new(3, 0, 1)];
        CurveCommon common = new(cp, .25f, .25f, CurveType.Flat, [], id, id, false);
        Curve curve = new(common, 0, 1);
        Ray ray = new(new Point3f(0, 0, 2), new Vector3f(0, 0, -1));
        Assert.True(curve.TryIntersect(ray, Infinity, out var hit));
        Assert.Equal(1, hit.tHit);
        Assert.True(curve.IntersectP(ray, 1));
        Assert.False(curve.IntersectP(ray, NextFloatDown((Float)1)));
    }

    [Fact]
    public void IdentityInstancePropagatesPositionError()
    {
        Transform id = new();
        TriangleMesh mesh = new(id, false, [0, 1, 2, 1, 3, 2],
            [new(0, 0, 1), new(1, 0, 1), new(0, 1, 1), new(1, 1, 1)], null, null, null, null);
        List<Primitive> triangles = [];
        foreach (Shape shape in Triangle.CreateTriangles(mesh))
            triangles.Add(new SimplePrimitive(shape, null));
        TransformedPrimitive instance = new(new BVHAggregate(triangles), id);
        Ray ray = new(new Point3f(.25f, .25f, 2), new Vector3f(0, 0, -1));
        // The identity instance preserves the ray and encloses the transformed hit.
        Float unit = (Float)Math.ScaleB(1.0, sizeof(Float) == 4 ? -21 : -50);
        foreach (Primitive tree in new Primitive[] { instance, new BVHAggregate([instance]) })
        {
            Assert.True(tree.TryIntersect(ray, 8, out var hit));
            Assert.Equal(1, hit.tHit);
            Assert.Equal(1.6875f * unit, hit.intr.pi.Error().z);
            Assert.True(tree.IntersectP(ray, 8));
            Assert.False(tree.IntersectP(ray, .5f));
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    public void TwoTriangleAlphaInstance(int opacity)
    {
        TriangleMesh mesh = new(new Transform(), false, [0, 1, 2, 1, 3, 2],
            [new(0, 0, 0), new(1, 0, 0), new(0, 1, 0), new(1, 1, 0)], null, null, null, null);
        ConstantAlpha alpha = new(opacity);
        List<Primitive> triangles = [];
        foreach (Shape shape in Triangle.CreateTriangles(mesh))
            triangles.Add(new GeometricPrimitive(shape, null, null, default, alpha));
        Transform placement = Translate(new Vector3f(1, 2, 3)) * Scale(2, 1, 0.5f);
        TransformedPrimitive instance = new(new BVHAggregate(triangles), placement);
        BVHAggregate tree = new([instance]);
        foreach (Float x in new Float[] { 0.25f, 0.5f, 0.75f, 1.5f })
        {
            Point3f origin = placement.Apply(new Point3f(x, 0.5f, -2));
            Ray ray = new(origin, new Vector3f(0, 0, 1));
            bool expected = opacity == 1 && x < 1;
            Assert.False(tree.IntersectP(ray, 0.5f));
            Assert.Equal(expected, tree.IntersectP(ray));
            Assert.Equal(expected, tree.TryIntersect(ray, 2, out ShapeIntersection si));
            if (expected)
                Assert.True(Distance(si.intr.p(), new Point3f(origin.x, origin.y, 3)) < 1e-5f);
        }
    }

    [Fact]
    public void AlphaCutout()
    {
        Sphere sphere = new(new Transform(), new Transform(), false, 1, -1, 1, 360);
        Ray r = new(new Point3f(0, 0, -5), new Vector3f(0, 0, 1));

        // Fully transparent: the ray passes through both sides of the sphere.
        GeometricPrimitive transparent = new(sphere, null, null, new MediumInterface(), new ConstantAlpha(0));
        Assert.Null(transparent.Intersect(r));
        Assert.False(transparent.IntersectP(r));

        // Opaque
        GeometricPrimitive opaque = new(sphere, null, null, new MediumInterface(), new ConstantAlpha(1));
        Assert.Equal(4, opaque.Intersect(r)!.Value.tHit, 1e-5f);
        Assert.True(opaque.IntersectP(r));
    }

    [Fact]
    public void CreateAccelerator()
    {
        RNG rng = new(5);
        List<Primitive> prims = RandomScene(rng, 50, 0, false);
        ParameterDictionary empty = new();
        Assert.IsType<BVHAggregate>(Util.CreateAccelerator("bvh", prims, empty));
        Assert.IsType<KdTreeAggregate>(Util.CreateAccelerator("kdtree", prims, empty));
        Assert.Throws<FatalErrorException>(() => Util.CreateAccelerator("octree", prims, empty));
    }

    private struct IntLess : IStdLess<int>
    {
        public readonly bool Less(in int a, in int b) => a < b;
    }

    private struct IsEven : IStdPredicate<int>
    {
        public readonly bool Evaluate(in int v) => (v & 1) == 0;
    }

    [Fact]
    public void StdAlgorithms()
    {
        RNG rng = new(11);
        foreach (int n in (int[])[0, 1, 2, 3, 4, 15, 16, 17, 100, 1000, 10000])
        {
            for (int trial = 0; trial < 5; ++trial)
            {
                int range = trial switch { 0 => 3, 1 => n + 1, _ => 1 << 20 };
                int[] v = new int[n];
                for (int i = 0; i < n; ++i)
                    v[i] = (int)rng.Uniform<uint>() % range;
                if (trial == 3)
                    Array.Sort(v);
                if (trial == 4)
                    Array.Reverse(v);

                int[] sorted = (int[])v.Clone();
                Array.Sort(sorted);

                int[] s = (int[])v.Clone();
                StdSort<int, IntLess>(s, new IntLess());
                Assert.Equal(sorted, s);

                if (n > 0)
                {
                    int nth = (int)(rng.Uniform<uint>() % (uint)n);
                    int[] e = (int[])v.Clone();
                    StdNthElement<int, IntLess>(e, nth, new IntLess());
                    Assert.Equal(sorted[nth], e[nth]);
                    for (int i = 0; i < nth; ++i)
                        Assert.True(e[i] <= e[nth]);
                    for (int i = nth + 1; i < n; ++i)
                        Assert.True(e[i] >= e[nth]);
                    Array.Sort(e);
                    Assert.Equal(sorted, e);
                }

                int[] p = (int[])v.Clone();
                int mid = StdPartition<int, IsEven>(p, new IsEven());
                Assert.Equal(v.Count(x => (x & 1) == 0), mid);
                for (int i = 0; i < n; ++i)
                    Assert.Equal(i < mid, (p[i] & 1) == 0);
                Array.Sort(p);
                Assert.Equal(sorted, p);
            }
        }
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [Fact]
    public void MBVH8SlabCancellationWatertight()
    {
        if (!System.Runtime.Intrinsics.X86.Avx2.IsSupported || !System.Runtime.Intrinsics.X86.Fma.IsSupported)
            return;
        // Target quad on y = 0, x in [-1, 0] paired with far-away filler triangles at x = -10000
        // to stress watertight direct reconstruction in MBVH8 quantized slab tests.
        List<int> indices = [];
        List<Point3f> positions = [];
        void PushTri(Point3f a, Point3f b, Point3f c)
        {
            int bIdx = positions.Count;
            positions.Add(a);
            positions.Add(b);
            positions.Add(c);
            indices.Add(bIdx);
            indices.Add(bIdx + 1);
            indices.Add(bIdx + 2);
        }
        PushTri(new(-1, 0, -1), new(0, 0, -1), new(0, 0, 1));
        PushTri(new(-1, 0, -1), new(0, 0, 1), new(-1, 0, 1));
        for (int i = 0; i < 8; ++i)
        {
            float y = i * 4f;
            PushTri(new(-10000f, y, -1f), new(-9999f, y, -1f), new(-10000f, y + 1f, 1f));
        }

        TriangleMesh mesh = new(new Transform(), false, indices, positions, null, null, null, null);
        BVHBatchInput batch = new();
        batch.AddTriMesh(mesh, null, null, default, false, null);

        using var tree = MBVH8Tree.Build(batch, 1, BVHAggregate.SplitMethod.SAH);
        float[] dxs = [1e-7f, 1e-6f, 1e-5f, 1e-4f, 1e-3f];
        foreach (float dx in dxs)
        {
            Ray ray = new(new(-2.5f * dx, -2f, 0.25f), new(dx, 1f, 0f));
            Assert.True(tree.IntersectP(in ray, float.PositiveInfinity));
            Assert.True(tree.TryIntersect(in ray, float.PositiveInfinity, out _));
        }
        Ray axial = new(new(0f, -2f, 0.25f), new(0f, 1f, 0f));
        Assert.True(tree.IntersectP(in axial, float.PositiveInfinity));
        Assert.True(tree.TryIntersect(in axial, float.PositiveInfinity, out _));
    }
#endif
}
