// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Displacement and shared-edge regressions from src/pbrt/shapes_test.cpp.

namespace Pbrt.Tests;

public class MeshParityTests
{
    private static TriQuadMesh Square() => new()
    {
        p = [new(0, 0, 0), new(1, 0, 0), new(1, 1, 0), new(0, 1, 0)],
        uv = [new(0, 0), new(1, 0), new(1, 1), new(0, 1)],
        triIndices = [0, 1, 2, 0, 2, 3],
        triFaceIndices = [11, 29]
    };

    [Fact]
    public void DisplacementEstimateUsesTheRefinementStopRule()
    {
        foreach (Float invalid in new[] { Float.NaN, Float.PositiveInfinity, Float.NegativeInfinity })
        {
            Assert.Equal(1, TriQuadMesh.EstimateRefinedTriangles(invalid, 2, 3, 1));
            Assert.Equal(1, TriQuadMesh.EstimateRefinedTriangles(2, invalid, 3, 1));
            Assert.Equal(1, TriQuadMesh.EstimateRefinedTriangles(2, 3, invalid, 1));
            Assert.Equal(1, TriQuadMesh.EstimateRefinedTriangles(1, 2, 3, invalid));
        }
        Assert.Equal(1, TriQuadMesh.EstimateRefinedTriangles(1, 2, 3, 0));
        Assert.Equal(9, TriQuadMesh.EstimateRefinedTriangles(1, 2, 3, 1));
        // Forming 1 / limit first would overflow for a binary64 subnormal.
        Float s = Float.Epsilon;
        Assert.Equal(4, TriQuadMesh.EstimateRefinedTriangles(s, 2 * s, s, s));
    }

    [Fact]
    public void SharedSplitPoint()
    {
        // The two triangles visit their common diagonal in opposite orders.
        var d = Square().Displace(Distance, 1.25f, (p, n, uv, count) =>
        {
            for (int i = 0; i < count; ++i)
                p[i] = new Point3f(p[i].x, p[i].y, uv[i].x * uv[i].y);
        });
        Assert.Equal(5, d.p.Count);
        Assert.Equal(5, d.uv.Count);
        Assert.Equal(new Point3f(.5f, .5f, .25f), d.p[4]);
        Assert.Equal(new Point2f(.5f, .5f), d.uv[4]);
        Assert.Equal([2, 4, 1, 4, 0, 1, 0, 4, 3, 4, 2, 3], d.triIndices);
        Assert.Equal([11, 11, 29, 29], d.triFaceIndices);
    }

    [Fact]
    public void DisplaceExtremeEdgeLengthGuards()
    {
        // Scale the edge limit with the geometry. The triangle must split
        // exactly as it does at unit scale even when a squared edge is 0 or ∞.
        TriQuadMesh triangle = new()
        {
            p = [new(0, 0, 0), new(1, 0, 0), new(0, 1, 0)],
            uv = [new(0, 0), new(1, 0), new(0, 1)],
            triIndices = [0, 1, 2], triFaceIndices = [17]
        };
        var unit = triangle.RefineToArrays(new Transform(), 1);
        Assert.Equal(6, unit.p.Length);
        Assert.Equal(12, unit.triIndices.Length);
        Assert.NotNull(unit.faceIndices);
        Assert.Equal([17, 17, 17, 17], unit.faceIndices);
        int power = sizeof(Float) == 4 ? 80 : 560;
        foreach (int exponent in new[] { -power, power })
        {
            Float scale = (Float)Math.ScaleB(1, exponent);
            Transform t = Scale(scale, scale, scale);
            var d = triangle.RefineToArrays(t, scale);
            Assert.Equal(unit.triIndices, d.triIndices);
            Assert.NotNull(d.faceIndices);
            Assert.Equal(unit.faceIndices, d.faceIndices);
            Assert.Equal(unit.p, d.p);
            Assert.Equal(unit.uv, d.uv);
            Assert.Equal(unit.n, d.n);
            for (int i = 0; i < d.p.Length; ++i)
            {
                Assert.Equal(d.p[i] * scale, t.Apply(d.p[i]));
                Assert.Equal(new Normal3f(0, 0, 1 / scale), t.Apply(d.n[i]));
            }
            Assert.Equal(3, triangle.RefineToArrays(t, 2 * scale).triIndices.Length);
        }

        // Rounded endpoints can coincide, and a diagonal can exceed the
        // largest finite length even when both coordinates are finite.
        Float large = Float.MaxValue;
        Transform collapsed = Translate(new Vector3f(large, large, 0));
        Transform overflow = Scale(large, large, 1);
        Assert.Equal([0, 1, 2], triangle.RefineToArrays(collapsed, 1).triIndices);
        Assert.Equal([0, 1, 2], triangle.RefineToArrays(overflow, large).triIndices);
    }

    [Fact]
    public void PlyDisplacementKeepsTheSameSplitsAtExtremeScales()
    {
        string path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName() + ".ply");
        try
        {
            Assert.True(WritePLY(path, [0, 1, 2], [], [new(0, 0, 0), new(1, 0, 0), new(0, 1, 0)],
                                 [], [new(0, 0), new(1, 0), new(0, 1)], []));
            Dictionary<string, FloatTexture> textures = new() { ["height"] = new FloatConstantTexture(0) };
            int power = sizeof(Float) == 4 ? 80 : 560;
            foreach (int exponent in new[] { -power, 0, power })
            {
                Float scale = (Float)Math.ScaleB(1, exponent);
                Transform t = Scale(scale, scale, scale);
                ParameterDictionary Parameters() => new(
                    [new ParsedParameter(new()) { type = "string", name = "filename", strings = { path } },
                     new ParsedParameter(new()) { type = "texture", name = "displacement", strings = { "height" } },
                     new ParsedParameter(new()) { type = "float", name = "edgelength", floats = { scale } }],
                    RGBColorSpace.sRGB);
                List<Shape> shapes = Shape.Create("plymesh", t, Inverse(t), false, Parameters(), textures, null);
                Assert.Equal(4, shapes.Count);
                TriangleMesh direct = Assert.IsType<Triangle>(shapes[0]).Mesh;
                Assert.Equal(6, direct.nVertices);
#if !PBRT_FLOAT_AS_DOUBLE
                BVHBatchInput batch = new();
                Shape.CreateBatch("plymesh", t, Inverse(t), false, Parameters(), textures, null,
                                  null, null, default, false, null, batch);
                TriangleMesh packed = Assert.Single(batch.OpaqueTriBatches).Mesh;
                Assert.Equal(direct.vertexIndices, packed.vertexIndices);
                Assert.Equal(direct.p, packed.p);
                Assert.Equal(direct.n, packed.n);
                Assert.Equal(direct.uv, packed.uv);
#endif
            }
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void OrderedNormalsAtSharedVertex()
    {
        TriQuadMesh mesh = new() { p = [new(0, 0, 0), new(1, 0, 0)] };
        for (int i = 0; i < 20003; ++i)
        {
            mesh.p.Add(new Point3f(0, 1 + i % 13, i * 37 % 97 - 48));
            mesh.triIndices.AddRange([0, 1, i + 2]);
        }
        // v4 and v4o add normalized face normals in triangle order.
        // The small, cancellation-sensitive y component detects reordering.
#if PBRT_FLOAT_AS_DOUBLE
        Normal3f expected = new(0, BitsToFloat(0xbeface785de148beUL), BitsToFloat(0x3fefffffffd31690UL));
#else
        Normal3f expected = new(0, BitsToFloat(0xb7d675a4u), 1);
#endif
        for (int pass = 0; pass < 3; ++pass)
        {
            mesh.ComputeNormals();
            Assert.Equal(expected, mesh.n[0]);
            Assert.Equal(expected, mesh.n[1]);
        }
    }

    [Fact]
    public void ParallelDisplacementKeepsFaceOrder()
    {
        // These two faces reach their final lengths at different depths.
        // Compare the fused array path with one independently displaced patch.
        static TriQuadMesh Patches(int count)
        {
            TriQuadMesh mesh = new();
            for (int i = 0; i < count; ++i)
            {
                int v = mesh.p.Count;
                mesh.p.AddRange([new(0, 0, 0), new(1, 0, 0), new(1, 1, 0), new(0, .2f, .1f)]);
                mesh.uv.AddRange([new(0, 0), new(1, 0), new(1, 1), new(0, 1)]);
                mesh.triIndices.AddRange([v, v + 1, v + 2, v, v + 2, v + 3]);
                mesh.triFaceIndices.AddRange([2 * i, 2 * i + 1]);
            }
            return mesh;
        }

        static Float Height(Point2f uv) => uv.x * uv.y + uv.x * uv.x;

        TriQuadMesh patch = Patches(1).Displace(Distance, .55f, (p, n, uv, count) =>
        {
            for (int i = 0; i < count; ++i)
                p[i] = new Point3f(p[i].x, p[i].y, p[i].z + Height(uv[i]));
        });
        Assert.Equal(14, patch.p.Count);
        Assert.Equal(17 * 3, patch.triIndices.Count);
        Assert.Equal(Enumerable.Repeat(0, 8).Concat(Enumerable.Repeat(1, 9)), patch.triFaceIndices);

        const int copies = 2304;
        Transform id = new();
        var d = Patches(copies).RefineToArrays(id, .55f);
        for (int i = 0; i < d.p.Length; ++i)
            d.p[i].z += Height(d.uv[i]);
        TriQuadMesh.AccumulateFaceNormals(d.p, d.n, d.triIndices);
        TriangleMesh many = TriangleMesh.CreateFromDisplacedOwnedArrays(
            id, false, d.triIndices, d.p, d.n, d.uv, d.faceIndices);
        Assert.Equal(copies * patch.p.Count, many.p.Length);
        Assert.Equal(copies * patch.triIndices.Count, many.vertexIndices.Length);
        Assert.Equal(copies * patch.triFaceIndices.Count, many.faceIndices!.Length);
        // Vertex numbers may change when input vertices are stored first.
        // A single midpoint must still serve both sides of each split.
        int[] remap = new int[many.p.Length];
        Array.Fill(remap, -1);
        for (int i = 0; i < many.vertexIndices.Length; ++i)
        {
            int copy = i / patch.triIndices.Count, k = i % patch.triIndices.Count;
            int a = patch.triIndices[k], b = many.vertexIndices[i];
            ref int index = ref remap[copy * patch.p.Count + a];
            if (index < 0)
            {
                index = b;
                Assert.Equal(patch.p[a], many.p[b]);
                Assert.Equal(patch.n[a], many.n![b]);
                Assert.Equal(patch.uv[a], many.uv![b]);
            }
            Assert.Equal(index, b);
            if (i % 3 == 0)
                Assert.Equal(2 * copy + patch.triFaceIndices[k / 3], many.faceIndices[i / 3]);
        }
        Assert.Equal(many.p.Length, remap.Distinct().Count());
    }

    [Fact]
    public void DisplaceDeterministicNormals()
    {
        static TriQuadMesh Displace(TriQuadMesh mesh) => mesh.Displace(Distance, (Float).01,
            (p, n, uv, count) =>
            {
                for (int i = 0; i < count; ++i)
                {
                    Float d = (Float).05 * FMath.Sin(17 * uv[i].x) * FMath.Cos(13 * uv[i].y);
                    p[i] += new Vector3f(d * n[i]);
                }
            });
        TriQuadMesh square = Square();
        TriQuadMesh first = Displace(square), second = Displace(square);
        Assert.Equal(65536 * 3, first.triIndices.Count);
        Assert.Equal(33025, first.n.Count);
        Assert.Equal(first.triIndices, second.triIndices);
        Assert.Equal(first.n, second.n);
    }

    [Fact]
    public void SharedEdgeCoverage()
    {
        foreach (int k in new[] { 0, 1, 2 })
        {
            Point3f Point(Float x, Float y, Float z = 0) =>
                Permute(new Point3f(x, y, z), [k, (k + 1) % 3, (k + 2) % 3]);
            Point3f a = Point(0, 0), b = Point(1, 0), c = Point(1, 1), d = Point(0, 1);
            foreach (int side in new[] { -1, 1 })
                foreach (Float y in new Float[] { 0, NextFloatDown((Float).5), .5f, NextFloatUp((Float).5), 1 })
                {
                    Float x = y == 0 || y == 1 ? y : .5f;
                    Ray ray = new(Point(x, y, side), new Vector3f(Point(0, 0, -side)));
                    void Check(Point3f p, Point3f q, Point3f r, bool expected)
                    {
                        var hit = Triangle.IntersectTriangle(ray, 1, p, q, r);
                        Assert.Equal(expected, hit.HasValue);
                        if (hit.HasValue)
                            Assert.Equal(1, hit.Value.t);
                        Assert.Null(Triangle.IntersectTriangle(ray, NextFloatDown((Float)1), p, q, r));
                    }
                    Check(a, b, c, y <= x);
                    Check(c, b, a, y <= x);
                    Check(a, c, d, y >= x);
                    Check(d, c, a, y >= x);
                }
        }
    }
}
