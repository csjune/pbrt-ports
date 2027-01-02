// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class SceneAssemblyTests
{
    [Theory]
    [InlineData("trianglemesh", "0 1 2", "0 1", -1)]
    [InlineData("trianglemesh", "0 1 2", "0 1", 4)]
    [InlineData("bilinearmesh", "0 1 2 3", "0 1 2", -1)]
    [InlineData("bilinearmesh", "0 1 2 3", "0 1 2", 4)]
    public void InvalidSecondFaceReportsIndexAtShape(string shape, string first, string prefix, int invalid)
    {
        FileLoc loc = new("piece.pbrt") { line = 11, column = 2 };
        List<Shape> Build(string indices) =>
            Shape.Create(shape, new Transform(), new Transform(), false, ParamDictTests.Dict($"""
                "point3 P" [0 0 2 1 0 2 0 1 2 1 1 2] "integer indices" [{indices}]
                """), new Dictionary<string, FloatTexture>(), loc);
        var error = Assert.Throws<FatalErrorException>(() => Build($"{first} {prefix} {invalid}"));
        Assert.Contains(loc.ToString(), error.Message);
        Assert.Contains($"{shape}: vertex index {invalid} out of bounds", error.Message);
        // An incomplete trailing face is discarded before its vertices are used.
        Assert.Single(Build($"{first} {invalid}"));
    }

    [Theory]
    [InlineData("bezier", 2, "flat")]
    [InlineData("bezier", 3, "ribbon")]
    [InlineData("bspline", 2, "ribbon")]
    [InlineData("bspline", 3, "cylinder")]
    public void CurveBasisAndSubdivisionKeepTaperedWidth(string basis, int degree, string type)
    {
        // Each representation describes two straight unit segments.
        // Bezier segments share one endpoint, B-splines share a whole span.
        ParsedParameter points = new(new()) { type = "point3", name = "P" };
        int count = basis == "bezier" ? 2 * degree + 1 : degree + 2;
        for (int i = 0; i < count; ++i)
        {
            Float x = basis == "bezier" ? (Float)i / degree : i - (degree - 1) * .5f;
            points.floats.AddRange([x, 0, 2]);
        }
        List<ParsedParameter> args = [
            points,
            new(new()) { type = "string", name = "basis", strings = [basis] },
            new(new()) { type = "string", name = "type", strings = [type] },
            new(new()) { type = "integer", name = "degree", ints = [degree] },
            new(new()) { type = "integer", name = "splitdepth", ints = [2] },
            new(new()) { type = "float", name = "width0", floats = [.125f] },
            new(new()) { type = "float", name = "width1", floats = [.375f] }
        ];
        if (type == "ribbon")
            args.Add(new(new()) { type = "normal", name = "N", floats = [0, 0, -1, 0, -.6f, -.8f, 0, 0, -1] });
        Transform id = new();
        List<Shape> parts = Curve.Create(id, id, false, new ParameterDictionary(args, RGBColorSpace.sRGB), null);
        Assert.Equal(8, parts.Count);
        // As in v4, conversion to cubic Bezier rounds 1/3 and 2/3 to
        // binary32 even in a double build. Allow one ulp of 2/3.
        Float tolerance = FMath.Max(32 * MachineEpsilon, Float.ScaleB(1, -24));
        for (int i = 0; i < parts.Count; ++i)
        {
            Float x = (i + .5f) / 4;
            Float width = (1 + x) / 8;
            Assert.InRange(FMath.Abs(parts[i].Area() - width / 4), 0, tolerance);
            Ray ray = new(new Point3f(x, 0, 0), new Vector3f(0, 0, 1));
            Assert.True(parts[i].TryIntersect(ray, Infinity, out ShapeIntersection hit));
            Assert.InRange(FMath.Abs(hit.tHit - 2), 0, 32 * MachineEpsilon);
            Assert.InRange(FMath.Abs(hit.intr.uv.x - (x % 1)), 0, tolerance);
        }
    }

    [Fact]
    public void HalfCylinderSampleMatchesClippedIntersection()
    {
        ParameterDictionary args = new([
            new(new()) { type = "float", name = "radius", floats = [2] },
            new(new()) { type = "float", name = "phimax", floats = [180] },
            new(new()) { type = "float", name = "zmin", floats = [3] },
            new(new()) { type = "float", name = "zmax", floats = [-1] }
        ], RGBColorSpace.sRGB);
        Cylinder cylinder = Cylinder.Create(new(), new(), true, args, null);
        Assert.Equal(8 * Pi, cylinder.Area());
        Point2f u = new(.25f, .5f);
        ShapeSample a = cylinder.Sample(u)!.Value;
        Assert.InRange(Distance(a.intr.p(), new Point3f(0, 2, 0)), 0, 8 * MachineEpsilon);
        Assert.Equal(new Point2f(.5f, .25f), a.intr.uv);
        Assert.Equal(-1, a.intr.n.y);
        Assert.Equal(1 / (8 * Pi), a.pdf);
        Assert.Equal(a.pdf, cylinder.PDF(a.intr));
        // From the axis the distance is two, and the opposite half is clipped.
        Normal3f n = new(0, 1, 0);
        ShapeSampleContext ctx = new(new Point3f(0, 0, 0), n, n, .75f);
        ShapeSample s = cylinder.Sample(ctx, u)!.Value;
        Assert.Equal(ctx.time, s.intr.time);
        Assert.Equal(4 * a.pdf, s.pdf);
        Vector3f wi = new(0, 1, 0);
        Assert.Equal(s.pdf, cylinder.PDF(ctx, wi));
        Assert.Equal(0, cylinder.PDF(ctx, -wi));
    }

    [Theory]
    [InlineData(4)]
    [InlineData(2)]
    public void BilinearPatchAreaAndSolidAngleDensities(int topWidth)
    {
        // A centred rectangle has a known solid angle. The trapezoid's
        // Jacobian varies linearly, so bilinear area sampling is exact.
        ParameterDictionary args = new([
            new(new()) { type = "point3", name = "P", floats = [0, 0, 2, 4, 0, 2, 0, 2, 2, topWidth, 2, 2] },
            new(new()) { type = "point2", name = "uv", floats = [0, 1, .5f, 1, 0, 0, .5f, 0] },
            new(new()) { type = "integer", name = "faceIndices", ints = [42] }
        ], RGBColorSpace.sRGB);
        BilinearPatchMesh mesh = BilinearPatch.CreateMesh(new Transform(), true, args, null)!;
        Shape patch = Assert.Single(BilinearPatch.CreatePatches(mesh));
        Assert.Equal(new Bounds3f(new(0, 0, 2), new(4, 2, 2)), patch.Bounds());
        DirectionCone cone = patch.NormalBounds();
        Assert.Equal(new Vector3f(0, 0, -1), cone.w);
        Assert.Equal(1, cone.cosTheta);
        Normal3f n = new(0, 0, 1);
        ShapeSampleContext ctx = new(new Point3f(2, 1, 0), n, n, .625f);
        Float area = 4 + topWidth;
        Assert.Equal(area, patch.Area(), 1e-5f);
        Float omega = 4 * FMath.Atan((Float)1 / 3);
        const Float tolerance = 128 * MachineEpsilon;
        foreach (Point2f u in new Point2f[] { new(.125f, .75f), new(.75f, .375f) })
        {
            Assert.True(patch.TrySample(u, out var a));
            Assert.Equal(a.pdf, patch.Sample(u)!.Value.pdf);
            Assert.InRange(FMath.Abs(a.pdf * area - 1), 0, tolerance);
            Assert.InRange(FMath.Abs(patch.PDF(a.intr) * area - 1), 0, tolerance);
            Assert.True(patch.TrySample(ctx, u, out var s));
            Assert.Equal(s.intr.p(), patch.Sample(ctx, u)!.Value.intr.p());
            Assert.Equal(ctx.time, s.intr.time);
            Assert.Equal(-n, s.intr.n);
            Vector3f d = s.intr.p() - ctx.p(), wi = Normalize(d);
            Float expected = topWidth == 4 ? 1 / omega : LengthSquared(d) / (area * wi.z);
            Assert.InRange(FMath.Abs(s.pdf / expected - 1), 0, tolerance);
            Assert.InRange(FMath.Abs(patch.PDF(ctx, wi) / expected - 1), 0, tolerance);
            Assert.True(patch.TryIntersect(ctx.SpawnRay(wi), Infinity, out var hit));
            Assert.Equal(42, hit.intr.faceIndex);
            Assert.InRange(Distance(s.intr.uv, hit.intr.uv), 0, tolerance);
        }
    }

    [Fact]
    public void IndexedPatchUsesVertexNormalsAndHonorsTheRayLimit()
    {
        Normal3f n = new(0, 0, -1);
        BilinearPatchMesh mesh = new(new Transform(), false, [1, 3, 4, 2],
            [new Point3f(9, 9, 9), new(0, 0, 2), new(1, 1, 2), new(1, 0, 2), new(0, 1, 2)],
            [new Normal3f(0, 0, 1), n, n, n, n], null, [37], null);
        Shape patch = Assert.Single(BilinearPatch.CreatePatches(mesh));
        Assert.Equal(new Vector3f(n), patch.NormalBounds().w);
        Assert.Equal(n, patch.Sample(new Point2f(.25f, .75f))!.Value.intr.n);
        Ray ray = new(new Point3f(.25f, .75f, 0), new Vector3f(0, 0, 1), .375f);
        Assert.False(patch.IntersectP(ray, 1));
        Assert.Null(patch.Intersect(ray, 1));
        Assert.True(patch.IntersectP(ray, 3));
        var hit = patch.Intersect(ray, 3)!.Value;
        Assert.Equal(2, hit.tHit);
        Assert.Equal(37, hit.intr.faceIndex);
        Assert.Equal(ray.time, hit.intr.time);
        Assert.Equal(n, hit.intr.shading.n);
        Assert.Equal(ray.At(2), hit.intr.p());
    }

    private static MixMaterial MakeMix(string first, string second, bool textured)
    {
        BasicScene scene = new();
        string amount = textured ? """ "texture amount" "half" """ : "";
        ParseString(new BasicSceneBuilder(scene), $$"""
            WorldBegin
            Texture "half" "float" "checkerboard" "float tex1" 0.5 "float tex2" 0.5
            MakeNamedMaterial "{{first}}" "string type" "diffuse"
            MakeNamedMaterial "{{second}}" "string type" "conductor"
            Material "mix" "string materials" ["{{first}}" "{{second}}"] {{amount}}
            """);
        List<Material?> materials = [];
        scene.CreateMaterials(scene.CreateTextures(), [], materials);
        return Assert.IsType<MixMaterial>(materials[^1]);
    }

    // Independent reference: MurmurHash64A on each UTF-8 name and then on
    // the six little-endian coordinates followed by both 64-bit keys.
    // Check the first 64 selections as well as the full sequence's population.
    [Theory]
#if PBRT_FLOAT_AS_DOUBLE
    [InlineData("ab", "c", 0xd80737c7354d5152UL, 2036)]
    [InlineData("a", "bc", 0x801dd101d9544e96UL, 2009)]
    [InlineData("c", "ab", 0x2110de690c1d9571UL, 2013)]
    [InlineData("빨강", "흰색", 0x0c93629d25733642UL, 2037)]
#else
    [InlineData("ab", "c", 0xc928081a0bcaf5e6UL, 2034)]
    [InlineData("a", "bc", 0xbe1f88b9d218f1e3UL, 2042)]
    [InlineData("c", "ab", 0x253c58856749bc9fUL, 2041)]
    [InlineData("빨강", "흰색", 0x79e53f94141e943aUL, 2002)]
#endif
    public void StableNamedPairSampling(string first, string second, ulong expectedMask, int expectedCount)
    {
        MixMaterial a = MakeMix(first, second, false), b = MakeMix(first, second, true);
        Assert.NotSame(a.GetMaterial(0), b.GetMaterial(0));
        Assert.True(a.HasConstAmount);
        Assert.False(b.HasConstAmount);
        MaterialEvalContext ctx = new() { wo = new Vector3f(0, 0, 1) };
        ulong mask = 0;
        int count = 0;
        for (int i = 0; i < 4096; ++i)
        {
            ctx.tex.p = new Point3f(i, 0, 0);
            Material chosen = a.ChooseMaterialConst(ctx.p, ctx.wo);
            Assert.Same(chosen, a.ChooseMaterial(new UniversalTextureEvaluator(), ctx));
            bool firstChosen = ReferenceEquals(chosen, a.GetMaterial(0));
            Assert.Same(b.GetMaterial(firstChosen ? 0 : 1), b.ChooseMaterial(new UniversalTextureEvaluator(), ctx));
            if (firstChosen)
            {
                ++count;
                if (i < 64) mask |= 1UL << i;
            }
        }
        Assert.Equal(expectedMask, mask);
        Assert.Equal(expectedCount, count);
    }

    // The camera may be helping the scheduler while waiting for its medium.
    // If it picks up a light job, that job must not wait for the camera.
    [Theory]
    [InlineData("distant")]
    [InlineData("infinite")]
    public void LightSetupDoesNotWaitForCamera(string light)
    {
        // Leave jobs queued until the caller takes one. The light is the
        // newest job and can finish while the camera is still unconstructed.
        using ThreadPool pool = new(4);
        pool.Disable();
        ThreadPool? saved = ParallelJob.threadPool;
        ParallelJob.threadPool = pool;
        try
        {
            BasicScene scene = new();
            ParseString(new BasicSceneBuilder(scene), $$"""
                MakeNamedMedium "fog" "string type" "homogeneous"
                MediumInterface "fog" "fog"
                Camera "perspective" "float fov" 36
                WorldBegin
                MediumInterface "" ""
                LightSource "{{light}}"
                """);
            ParsedParameter fov = Assert.Single(scene.cameraEntity.parameters.GetParameterVector());
            Assert.False(fov.lookedUp);
            Assert.Single(scene.CreateLights(scene.CreateTextures(), []));
            Assert.False(fov.lookedUp);
            Assert.Same(scene.cameraEntity.cameraTransform, scene.GetCamera().GetCameraTransform());
            Assert.True(fov.lookedUp);
            Assert.Single(scene.CreateMedia());
            Assert.NotNull(scene.GetSampler());
        }
        finally
        {
            ParallelJob.threadPool = saved;
        }
    }

    [Fact]
    public void NestedImportJoinsOnlyItsParent()
    {
        // Reproduce the interleaving where an import finishes its children
        // while the main parser is still adding shapes to the object.
        FileLoc loc = new("main.pbrt");
        BasicScene scene = new();
        BasicSceneBuilder root = new(scene);
        root.WorldBegin(loc);
        root.ObjectBegin("group", loc);
        var layer = root.CopyForImport();
        layer.Shape("layer", [], loc);
        var nested = layer.CopyForImport();
        nested.Shape("nested", [], loc);
        layer.MergeImported(nested);
        root.Shape("main", [], loc);
        root.ObjectEnd(loc);
        root.MergeImported(layer);
        root.EndOfFiles();
        Assert.Equal(["main", "layer", "nested"], scene.instanceDefinitions["group"].shapes.Select(s => s.name));
    }

    [Fact]
    public void MixedDisplacedInstancesRetainTheirGeometryAndMaterials()
    {
        string file = ImageTests.InTestDir("instanced-displacement.ply");
        Point3f[] p = [new(0, 0, 0), new(1, 0, 0), new(0, 1, 0)];
        Point2f[] uv = [new(0, 0), new(1, 0), new(0, 1)];
        Assert.True(WritePLY(file, [0, 1, 2], [], p, [], uv, []));
        try
        {
            BasicScene scene = new();
            ParseString(new BasicSceneBuilder(scene), $$"""
                WorldBegin
                Texture "lift" "float" "constant" "float value" 0.25
                Texture "lower" "float" "constant" "float value" -0.5
                MakeNamedMaterial "a" "string type" "diffuse"
                MakeNamedMaterial "b" "string type" "diffuse"
                ObjectBegin "first"
                    NamedMaterial "a"
                    Shape "plymesh" "string filename" "{{file}}" "texture displacement" "lift"
                          "float edgelength" 0.3
                ObjectEnd
                ObjectBegin "flat"
                    NamedMaterial "b"
                    Shape "plymesh" "string filename" "{{file}}"
                ObjectEnd
                ObjectBegin "last"
                    NamedMaterial "b"
                    Shape "plymesh" "string filename" "{{file}}" "texture displacement" "lower"
                          "float edgelength" 0.3
                ObjectEnd
                ObjectInstance "first"
                Translate 2 0 0
                ObjectInstance "flat"
                Translate 2 0 0
                ObjectInstance "last"
                Translate 2 0 0
                ObjectInstance "first"
                """);
            NamedTextures textures = scene.CreateTextures();
            Dictionary<string, Material?> named = [];
            List<Material?> materials = [];
            scene.CreateMaterials(textures, named, materials);
            Primitive tree = scene.CreateAggregate(textures, [], [], named, materials)!;
            void Check(Float x, Float z, string material)
            {
                Ray ray = new(new Point3f(x + .2f, .3f, -1), new Vector3f(0, 0, 1));
                Assert.True(tree.TryIntersect(ray, Infinity, out var hit));
                Assert.Equal(z + 1, hit.tHit, 5);
                Assert.Same(named[material], hit.intr.material);
            }
            Check(0, .25f, "a");
            Check(2, 0, "b");
            Check(4, -.5f, "b");
            Check(6, .25f, "a");
        }
        finally
        {
            RemoveFile(file);
        }
    }

    // The centers coincide, so both shapes belong to the same BVH leaf.
    // Whichever is visited last must win even when curves and triangle
    // meshes are batched in separate arrays or ingested on different threads.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void CoincidentCurveAndTriangleFollowSceneOrder(bool curveFirst)
    {
        const string curve = """
            NamedMaterial "fiber"
            Shape "curve" "string type" "flat" "integer splitdepth" 0 "float width" .5
                  "point3 P" [0 -1.5 2 0 -.5 2 0 .5 2 0 1.5 2]
            """;
        const string mesh = """
            NamedMaterial "face"
            Shape "trianglemesh" "point3 P" [-1 -1 2 1 -1 2 0 1 2] "integer indices" [0 1 2]
            """;
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            Accelerator "bvh"
            WorldBegin
            MakeNamedMaterial "fiber" "string type" "diffuse"
            MakeNamedMaterial "face" "string type" "diffuse"
            {{(curveFirst ? curve : mesh)}}
            {{(curveFirst ? mesh : curve)}}
            """);
        NamedTextures textures = scene.CreateTextures();
        Dictionary<string, Material?> named = [];
        List<Material?> materials = [];
        scene.CreateMaterials(textures, named, materials);
        Primitive tree = scene.CreateAggregate(textures, [], [], named, materials)!;
        Ray ray = new(new Point3f(), new Vector3f(0, 0, 1));
        Assert.True(tree.TryIntersect(ray, Infinity, out var hit));
        Assert.Equal(2, hit.tHit);
        Assert.Same(named[curveFirst ? "face" : "fiber"], hit.intr.material);
    }
}
