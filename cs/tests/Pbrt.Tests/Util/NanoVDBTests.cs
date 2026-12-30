// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// These tests write small .nvdb files with one leaf at the origin and
// tiles at each level of the tree.

using System.IO.Compression;
using System.Text;

namespace Pbrt.Tests;

[Collection("Options")]
public class NanoVDBTests
{
    private const float Background = 0.25f, RootTileValue = 3, UpperTileValue = 5, LowerTileValue = 7;

    private static float LeafValue(int i, int j, int k) => 0.01f * (i + 8 * j + 64 * k) + 0.5f;

    // A float grid's buffer: index space is world space scaled by 2 and
    // translated by (1, 0, 0) (so worldToIndex() is (p - (1,0,0)) * 2).
    internal static byte[] MakeGrid(string name, NanoVDBGridClass gridClass = NanoVDBGridClass.FogVolume,
                                   NanoVDBGridType gridType = NanoVDBGridType.Float, float valueOffset = 0,
                                   float? constantLeaf = null)
    {
        const int grid = 0, tree = 672, root = tree + 64, tiles = root + 64, upper = tiles + 3 * 32;
        const int lower = upper + 270400, leaf = lower + 33856, size = leaf + 2144;
        byte[] b = new byte[size];
        void U32(int o, uint v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void U64(int o, ulong v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void I32(int o, int v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void F32(int o, float v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void F64(int o, double v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);

        // GridData
        U64(grid, 0x304244566f6e614eUL);
        U32(grid + 28, 1);  // grid count (C++ NanoVDB's GridHandle needs it)
        U64(grid + 32, (ulong)size);
        Encoding.ASCII.GetBytes(name).CopyTo(b, grid + 40);
        const int map = grid + 296;
        float[] mat = [0.5f, 0, 0, 0, 0.5f, 0, 0, 0, 0.5f], invMat = [2, 0, 0, 0, 2, 0, 0, 0, 2];
        for (int i = 0; i < 9; ++i)
        {
            F32(map + 4 * i, mat[i]);
            F32(map + 36 + 4 * i, invMat[i]);
        }
        F32(map + 72, 1);
        F64(grid + 560, 1);
        F64(grid + 584, 5);
        F64(grid + 592, 4);
        F64(grid + 600, 4);
        U32(grid + 632, (uint)gridClass);
        U32(grid + 636, (uint)gridType);

        // TreeData: the root's offset and the voxel count
        U64(tree + 24, (ulong)(root - tree));
        U64(tree + 56, 512);

        // RootData: bbox, table size, background, min, max
        I32(root + 12, 7);
        I32(root + 16, 7);
        I32(root + 20, 7);
        U32(root + 24, 3);
        F32(root + 28, Background + valueOffset);
        F32(root + 32, valueOffset);
        F32(root + 36, Math.Max(10 + valueOffset, constantLeaf ?? 0));
        // Tiles: (0,0,0) with the upper node, (4096,0,0) with a value and a
        // second tile with the first key (which is ignored: NanoVDB uses the
        // first match).
        U64(tiles, 0);
        U64(tiles + 8, (ulong)(upper - root));
        U64(tiles + 32, 1ul << 42);
        U32(tiles + 32 + 16, 1);
        F32(tiles + 32 + 20, RootTileValue + valueOffset);
        U64(tiles + 64, 0);
        F32(tiles + 64 + 20, 99);

        // Upper node: child 0 is the lower node, and (128,0,0) is a tile.
        U64(upper + 4128, 1);
        U64(upper + 8256, (ulong)(lower - upper));
        F32(upper + 8256 + 8 * 1024, UpperTileValue + valueOffset);
        // Lower node: child 0 is the leaf, and (8,0,0) is a tile.
        U64(lower + 544, 1);
        U64(lower + 1088, (ulong)(leaf - lower));
        F32(lower + 1088 + 8 * 256, LowerTileValue + valueOffset);
        // Leaf values
        for (int i = 0; i < 8; ++i)
            for (int j = 0; j < 8; ++j)
                for (int k = 0; k < 8; ++k)
                    F32(leaf + 96 + 4 * ((i << 6) | (j << 3) | k), constantLeaf ?? (LeafValue(i, j, k) + valueOffset));
        return b;
    }

    // Writes a segment with the grids (codec 0: none, 1: ZIP).
    internal static string WriteFile(ushort codec, params (string name, byte[] grid)[] grids)
    {
        string fn = ImageTests.InTestDir($"grid-{Guid.NewGuid():N}.nvdb");
        using FileStream s = new(fn, FileMode.Create);
        using BinaryWriter w = new(s);
        w.Write(0x304244566f6e614eUL);
        w.Write((32u << 21) | (3u << 10) | 3u);
        w.Write((ushort)grids.Length);
        w.Write(codec);
        List<byte[]> payloads = [];
        foreach (var (name, grid) in grids)
        {
            byte[] payload = grid;
            if (codec == 1)
            {
                MemoryStream ms = new();
                using (ZLibStream z = new(ms, CompressionLevel.Optimal, true))
                    z.Write(grid);
                payload = [.. BitConverter.GetBytes((ulong)ms.Length), .. ms.ToArray()];
            }
            payloads.Add(payload);
            byte[] md = new byte[176];
            BitConverter.TryWriteBytes(md.AsSpan(0), (ulong)grid.Length);
            BitConverter.TryWriteBytes(md.AsSpan(8), (ulong)payload.Length);
            BitConverter.TryWriteBytes(md.AsSpan(16), NanoVDBIO.StringHash(name));
            BitConverter.TryWriteBytes(md.AsSpan(136), (uint)(name.Length + 1));
            w.Write(md);
            w.Write(Encoding.ASCII.GetBytes(name + "\0"));
        }
        foreach (byte[] p in payloads)
            w.Write(p);
        return fn;
    }

    [Fact]
    public void StringHash()
    {
        // The hash of "density" computed by NanoVDB's stringHash().
        ulong expected = 0;
        foreach (char c in "density")
        {
            ulong overflow = expected >> 56;
            expected = expected * 67 + c + overflow;
        }
        Assert.Equal(expected, NanoVDBIO.StringHash("density"));
        Assert.Equal(0ul, NanoVDBIO.StringHash(""));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    public void ReadGrid(ushort codec)
    {
        string fn = WriteFile(codec, ("temperature", MakeGrid("temperature")), ("density", MakeGrid("density")));
        NanoVDBGridHandle? handle = NanoVDBIO.ReadGrid(fn, "density");
        Assert.Null(NanoVDBIO.ReadGrid(fn, "velocity"));
        Assert.NotNull(NanoVDBIO.ReadGrid(fn, "temperature"));
        Assert.True(RemoveFile(fn));

        Assert.NotNull(handle);
        Assert.Equal(NanoVDBGridType.Float, handle!.GridType());
        Assert.True(handle.IsFogVolume());
        Assert.Equal(512ul, handle.ActiveVoxelCount());
        NanoVDBFloatGrid grid = handle.FloatGrid()!;

        // Voxel values at each level of the tree
        Assert.Equal(LeafValue(1, 2, 3), grid.GetValue(1, 2, 3));
        Assert.Equal(LeafValue(7, 7, 7), grid.GetValue(7, 7, 7));
        Assert.Equal(LowerTileValue, grid.GetValue(8, 0, 0));
        Assert.Equal(0, grid.GetValue(16, 0, 0));
        Assert.Equal(UpperTileValue, grid.GetValue(130, 3, 4));
        Assert.Equal(RootTileValue, grid.GetValue(4096 + 17, 5, 9));
        Assert.Equal(Background, grid.GetValue(-1, 0, 0));
        Assert.Equal(Background, grid.GetValue(0, 4096, 0));

        // An accessor gives the same values in any order.
        NanoVDBFloatGrid.Accessor acc = new(grid);
        RNG rng = new(3);
        for (int n = 0; n < 1000; ++n)
        {
            int i = (int)rng.Uniform<uint>() % 300 - 20, j = (int)(rng.Uniform<uint>() % 20) - 4;
            int k = (int)(rng.Uniform<uint>() % 20) - 4;
            Assert.Equal(grid.GetValue(i, j, k), acc.GetValue(i, j, k));
        }

        // Bounds and transformation
        var (min, max) = grid.IndexBBox();
        Assert.Equal(new Point3i(0, 0, 0), min);
        Assert.Equal(new Point3i(7, 7, 7), max);
        Assert.Equal((1.0, 0.0, 0.0), grid.WorldBBoxMin());
        Assert.Equal((5.0, 4.0, 4.0), grid.WorldBBoxMax());
        Assert.Equal((1f, 1f, 3f), grid.WorldToIndexF((1.5f, 0.5f, 1.5f)));
        Assert.Equal((1.0, 1.0, 3.0), grid.WorldToIndexF(1.5, 0.5, 1.5));
        grid.Extrema(out float vmin, out float vmax);
        Assert.Equal((0f, 10f), (vmin, vmax));

        // Trilinear interpolation, as NanoVDB computes it (separate products in Z, Y, X order)
        static float lerp(float a, float b, float w) => a + w * (b - a);
        (float, float, float) p = (2.25f, 3.5f, 4.75f);
        float vy = lerp(LeafValue(2, 3, 4), LeafValue(2, 3, 5), 0.75f);
        float vy1 = lerp(LeafValue(2, 4, 4), LeafValue(2, 4, 5), 0.75f);
        float vx = lerp(vy, vy1, 0.5f);
        vy1 = lerp(LeafValue(3, 4, 4), LeafValue(3, 4, 5), 0.75f);
        vy = lerp(LeafValue(3, 3, 4), LeafValue(3, 3, 5), 0.75f);
        float vx1 = lerp(vy, vy1, 0.5f);
        Assert.Equal(lerp(vx, vx1, 0.25f), grid.SampleTrilinear(p));
        // At a voxel center it's the voxel's value, and across the leaf's
        // edge it blends with the lower node's tile.
        Assert.Equal(LeafValue(5, 6, 1), grid.SampleTrilinear((5, 6, 1)));
        Assert.Equal(lerp(LeafValue(7, 0, 0), LowerTileValue, 0.5f), grid.SampleTrilinear((7.5f, 0, 0)));
    }

    [Fact]
    public void Errors()
    {
        Assert.Equal("Unable to open file named \"nope.nvdb\" for input",
                     Assert.Throws<NanoVDBException>(() => NanoVDBIO.ReadGrid("nope.nvdb", "density")).Message);

        string fn = ImageTests.InTestDir($"bad-{Guid.NewGuid():N}.nvdb");
        File.WriteAllBytes(fn, new byte[32]);
        Assert.Equal("Magic number error: This is not a valid nvdb file",
                     Assert.Throws<NanoVDBException>(() => NanoVDBIO.ReadGrid(fn, "density")).Message);
        Assert.True(RemoveFile(fn));

        fn = WriteFile(2, ("density", MakeGrid("density")));
        Assert.Equal("BLOSC compression codec was disabled during build",
                     Assert.Throws<NanoVDBException>(() => NanoVDBIO.ReadGrid(fn, "density")).Message);
        Assert.True(RemoveFile(fn));

        // An empty file has no grids.
        fn = ImageTests.InTestDir($"empty-{Guid.NewGuid():N}.nvdb");
        File.WriteAllBytes(fn, []);
        Assert.Null(NanoVDBIO.ReadGrid(fn, "density"));
        Assert.True(RemoveFile(fn));

        Assert.Null(new NanoVDBGridHandle_Test(MakeGrid("d", gridType: NanoVDBGridType.Double)).FloatGrid());
    }

    // (Reads a grid buffer through a file to get a handle.)
    private sealed class NanoVDBGridHandle_Test(byte[] grid)
    {
        public NanoVDBFloatGrid? FloatGrid()
        {
            string fn = WriteFile(0, ("g", grid));
            NanoVDBGridHandle h = NanoVDBIO.ReadGrid(fn, "g")!;
            Assert.True(RemoveFile(fn));
            return h.FloatGrid();
        }
    }

    [Fact]
    public void Medium()
    {
        string fn = WriteFile(1, ("density", MakeGrid("density")), ("temperature", MakeGrid("temperature")));
        string nonFog = WriteFile(0, ("density", MakeGrid("density", NanoVDBGridClass.LevelSet)));
        try
        {
            ParameterDictionary Dict(string s) => ParamDictTests.Dict(s);
            Medium m = Pbrt.Medium.Create("nanovdb", Dict($"\"string filename\" \"{fn}\" \"float scale\" 2 " +
                                                          "\"rgb sigma_a\" [1 1 1] \"rgb sigma_s\" [3 3 3]"),
                                          new Transform(), null);
            Assert.IsType<NanoVDBMedium>(m);
            Assert.True(m.IsEmissive());
            Assert.False(Pbrt.Medium.Create("nanovdb", Dict($"\"string filename\" \"{fn}\" \"float Lescale\" 0"),
                                            new Transform(), null).IsEmissive());

            // The density is sampled in index space.
            SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
            NanoVDBFloatGrid grid = NanoVDBIO.ReadGrid(fn, "density")!.FloatGrid()!;
            Point3f p = new(2.1f, 1.7f, 2.3f);
            MediumProperties mp = m.SamplePoint(p, lambda);
            Float d = grid.SampleTrilinear(grid.WorldToIndexF(((float)p.x, (float)p.y, (float)p.z)));
            Assert.Equal(2 * d, mp.sigma_a[0], 1e-5f);
            Assert.Equal(6 * d, mp.sigma_s[0], 1e-5f);

            // The majorants bound the medium's sigma_t along a ray. (pbrt's
            // majorants only account for the voxels in the index bounding
            // box, so this skips the points that interpolate the tiles past
            // the leaf.)
            Ray ray = new(new Point3f(0, 0.3f, 0.2f), Normalize(new Vector3f(1, 0.6f, 0.7f)));
            RayMajorantIterator iter = m.SampleRay(ray, 20, lambda);
            int nSegments = 0;
            while (iter.Next() is RayMajorantSegment seg)
            {
                ++nSegments;
                for (int i = 0; i <= 10; ++i)
                {
                    Point3f pt = ray.At(Lerp(i / 10f, seg.tMin, seg.tMax));
                    var pi = grid.WorldToIndexF(((float)pt.x, (float)pt.y, (float)pt.z));
                    if (pi.x >= 7 || pi.y >= 7 || pi.z >= 7)
                        continue;
                    MediumProperties mpt = m.SamplePoint(pt, lambda);
                    Assert.True(mpt.sigma_a[0] + mpt.sigma_s[0] <= seg.sigma_maj[0] * (1 + 1e-5f));
                }
            }
            Assert.True(nSegments > 1);

            Assert.Throws<FatalErrorException>(() =>
                Pbrt.Medium.Create("nanovdb", Dict($"\"string filename\" \"{nonFog}\""), new Transform(), null));
            Assert.Throws<FatalErrorException>(() =>
                Pbrt.Medium.Create("nanovdb", Dict($"\"string filename\" \"{fn}\" \"string gridname\" \"nope\""),
                                   new Transform(), null));
            Assert.Throws<FatalErrorException>(() => Pbrt.Medium.Create("nanovdb", Dict(""), new Transform(), null));
        }
        finally
        {
            Assert.True(RemoveFile(fn));
            Assert.True(RemoveFile(nonFog));
        }
    }

    private static byte[] MakeTransformedGrid(string name, double[] mat, double[] invMat, double[] vec,
                                              double maxIndex = 7)
    {
        const int grid = 0, tree = 672, root = tree + 64, tiles = root + 64, upper = tiles + 32;
        const int lower = upper + 270400, leaf = lower + 33856, size = leaf + 2144;
        byte[] b = new byte[size];
        void U32(int o, uint v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void U64(int o, ulong v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void I32(int o, int v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void F32(int o, float v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);
        void F64(int o, double v) => BitConverter.TryWriteBytes(b.AsSpan(o), v);

        U64(grid, 0x304244566f6e614eUL);
        U32(grid + 28, 1);
        U64(grid + 32, (ulong)size);
        Encoding.ASCII.GetBytes(name).CopyTo(b, grid + 40);
        const int map = grid + 296;
        for (int i = 0; i < 9; ++i)
        {
            F32(map + 4 * i, (float)mat[i]);
            F32(map + 36 + 4 * i, (float)invMat[i]);
            F64(map + 88 + 8 * i, mat[i]);
            F64(map + 160 + 8 * i, invMat[i]);
        }
        for (int i = 0; i < 3; ++i)
        {
            F32(map + 72 + 4 * i, (float)vec[i]);
            F64(map + 232 + 8 * i, vec[i]);
        }
        F32(map + 84, 1f);
        F64(map + 256, 1.0);

        double wMinX = double.PositiveInfinity, wMinY = double.PositiveInfinity, wMinZ = double.PositiveInfinity;
        double wMaxX = double.NegativeInfinity, wMaxY = double.NegativeInfinity, wMaxZ = double.NegativeInfinity;
        for (int corner = 0; corner < 8; ++corner)
        {
            double ix = (corner & 1) != 0 ? maxIndex : 0.0;
            double iy = (corner & 2) != 0 ? maxIndex : 0.0;
            double iz = (corner & 4) != 0 ? maxIndex : 0.0;
            double wx = mat[0] * ix + mat[1] * iy + mat[2] * iz + vec[0];
            double wy = mat[3] * ix + mat[4] * iy + mat[5] * iz + vec[1];
            double wz = mat[6] * ix + mat[7] * iy + mat[8] * iz + vec[2];
            wMinX = Math.Min(wMinX, wx); wMaxX = Math.Max(wMaxX, wx);
            wMinY = Math.Min(wMinY, wy); wMaxY = Math.Max(wMaxY, wy);
            wMinZ = Math.Min(wMinZ, wz); wMaxZ = Math.Max(wMaxZ, wz);
        }
        F64(grid + 560, wMinX); F64(grid + 568, wMinY); F64(grid + 576, wMinZ);
        F64(grid + 584, wMaxX); F64(grid + 592, wMaxY); F64(grid + 600, wMaxZ);
        U32(grid + 632, (uint)NanoVDBGridClass.FogVolume);
        U32(grid + 636, (uint)NanoVDBGridType.Float);

        U64(tree + 24, (ulong)(root - tree));
        U64(tree + 56, 5);
        I32(root + 12, 7); I32(root + 16, 7); I32(root + 20, 7);
        U32(root + 24, 1);
        F32(root + 28, 0f);
        F32(root + 32, 0f);
        F32(root + 36, 8f);
        U64(tiles, 0);
        U64(tiles + 8, (ulong)(upper - root));

        U64(upper + 4128, 1);
        U64(upper + 8256, (ulong)(lower - upper));
        U64(lower + 544, 1);
        U64(lower + 1088, (ulong)(leaf - lower));

        void SetVoxel(int i, int j, int k, float v) =>
            F32(leaf + 96 + 4 * ((i << 6) | (j << 3) | k), v);
        SetVoxel(0, 0, 0, 0.5f);
        SetVoxel(1, 2, 3, 5.0f);
        SetVoxel(6, 1, 5, 7.0f);
        SetVoxel(0, 7, 0, 3.0f);
        SetVoxel(7, 7, 7, 8.0f);
        return b;
    }

    [Fact]
    public void MajorantIncludesRoundedCellBoundary()
    {
        // The upper face of cell 39 maps just above y=5 in both precisions.
        // After padding and rounding up it includes the value 3 at (0,7,0).
        // Missing this neighbor changes the random draws even in empty space.
        const double s = 1.95, inv = 1 / s;
        byte[] grid = MakeTransformedGrid("density",
            [s, 0, 0, 0, s, 0, 0, 0, s], [inv, 0, 0, 0, inv, 0, 0, 0, inv],
            [0, 0, 0], maxIndex: 8);
        NanoVDBMedium volume = new(new Transform(), new ConstantSpectrum(1), new ConstantSpectrum(1),
                                   1, 0, new NanoVDBGridHandle(grid), null, 0, 0, 1);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        void Check(int y, Float expected)
        {
            // A short ray stays in one cell, so neighboring maxima cannot mask a miss.
            const Float cell = (Float)(s / 8);
            Point3f p = new(cell / 2, (y + .5f) * cell, cell / 2);
            Assert.Equal(new SampledSpectrum(0), volume.SamplePoint(p, lambda).sigma_a);
            Ray ray = new(p, new Vector3f(1, 0, 0), 0, volume);
            Float tMax = cell / 4;
            RayMajorantIterator iter = volume.SampleRay(ray, tMax, lambda);
            RayMajorantSegment? seg = iter.Next();
            Assert.True(seg.HasValue);
            Assert.Equal(new SampledSpectrum(expected), seg.Value.sigma_maj);
            Assert.Null(iter.Next());

            RNG rng = new(1, 2), reference = rng;
            if (expected > 0)
                reference.Uniform<Float>();
            bool sampled = false;
            SampleT_maj(ray, tMax, .001f, ref rng, lambda,
                (Point3f q, in MediumProperties mp, SampledSpectrum maj, SampledSpectrum tr, ref RNG stream) =>
                {
                    sampled = true;
                    Assert.Equal(new SampledSpectrum(expected), maj);
                    return false;
                });
            Assert.Equal(expected > 0, sampled);
            Assert.Equal(0, rng - reference);
        }
        Check(38, 0);
        Check(39, 6);
    }

    [Fact]
    public void MajorantIncludesInactiveValuesAndMissingTiles()
    {
        // MakeGrid stores values even where the leaf's active mask is clear.
        // Compare the hierarchical maximum with independent voxel lookups.
        NanoVDBFloatGrid grid = new(MakeGrid("density"));
        foreach ((int lo, int hi) in new[] { (-2, -1), (-1, 0), (6, 7), (7, 8), (16, 127),
                                             (127, 128), (4095, 4096), (8191, 8192), (8192, 8193) })
        {
            float expected = 0;
            for (int x = lo; x <= hi; ++x)
                for (int y = 0; y < 8; ++y)
                    for (int z = 0; z < 8; ++z)
                        expected = Math.Max(expected, grid.GetValue(x, y, z));
            Assert.Equal(expected, grid.BBoxMax(lo, 0, 0, hi, 7, 7));
        }
    }

    [Fact]
    public void MajorantGridRotatedAndNegativeScale()
    {
        void CheckCase(string label, double[] mat, double[] invMat, double[] vec)
        {
            string fn = WriteFile(0, ("density", MakeTransformedGrid("density", mat, invMat, vec)));
            try
            {
                NanoVDBMedium m = (NanoVDBMedium)Pbrt.Medium.Create(
                    "nanovdb",
                    ParamDictTests.Dict($"\"string filename\" \"{fn}\" \"rgb sigma_a\" [1 1 1] \"rgb sigma_s\" [1 1 1]"),
                    new Transform(), null);
                Bounds3f b = new();
                for (int corner = 0; corner < 8; ++corner)
                {
                    double ix = (corner & 1) != 0 ? 7.0 : 0.0;
                    double iy = (corner & 2) != 0 ? 7.0 : 0.0;
                    double iz = (corner & 4) != 0 ? 7.0 : 0.0;
                    b = Union(b, new Point3f(
                        (Float)(mat[0] * ix + mat[1] * iy + mat[2] * iz + vec[0]),
                        (Float)(mat[3] * ix + mat[4] * iy + mat[5] * iz + vec[1]),
                        (Float)(mat[6] * ix + mat[7] * iy + mat[8] * iz + vec[2])));
                }
                SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
                Float maxMaj = 0;

                void CheckRay(Point3f o, Vector3f d)
                {
                    Ray ray = new(o, Normalize(d));
                    RayMajorantIterator iter = m.SampleRay(ray, 100f, lambda);
                    while (iter.Next() is RayMajorantSegment seg)
                    {
                        maxMaj = Math.Max(maxMaj, seg.sigma_maj[0]);
                        for (int s = 0; s <= 12; ++s)
                        {
                            Point3f p = ray.At(Lerp((Float)s / 12f, seg.tMin, seg.tMax));
                            MediumProperties mp = m.SamplePoint(p, lambda);
                            Float sigmaT = mp.sigma_a[0] + mp.sigma_s[0];
                            Assert.True(sigmaT <= seg.sigma_maj[0] * (1f + 1e-5f) + 1e-6f,
                                $"{label}: sigma_t={sigmaT} > sigma_maj={seg.sigma_maj[0]} at {p}");
                        }
                    }
                }

                const int nGrid = 7;
                for (int i = 0; i < nGrid; ++i)
                {
                    Float u = (i + 0.5f) / nGrid;
                    for (int j = 0; j < nGrid; ++j)
                    {
                        Float v = (j + 0.5f) / nGrid;
                        CheckRay(new Point3f(b.pMin.x - 1, Lerp(u, b.pMin.y, b.pMax.y), Lerp(v, b.pMin.z, b.pMax.z)), new Vector3f(1, 0, 0));
                        CheckRay(new Point3f(Lerp(u, b.pMin.x, b.pMax.x), b.pMin.y - 1, Lerp(v, b.pMin.z, b.pMax.z)), new Vector3f(0, 1, 0));
                        CheckRay(new Point3f(Lerp(u, b.pMin.x, b.pMax.x), Lerp(v, b.pMin.y, b.pMax.y), b.pMin.z - 1), new Vector3f(0, 0, 1));
                    }
                }
                (int x, int y, int z)[] peaks = [(1, 2, 3), (6, 1, 5), (0, 7, 0), (7, 7, 7)];
                foreach (var (px, py, pz) in peaks)
                {
                    Point3f wp = new(
                        (Float)(mat[0] * px + mat[1] * py + mat[2] * pz + vec[0]),
                        (Float)(mat[3] * px + mat[4] * py + mat[5] * pz + vec[1]),
                        (Float)(mat[6] * px + mat[7] * py + mat[8] * pz + vec[2]));
                    CheckRay(wp - new Vector3f(5, 3, 2), new Vector3f(5, 3, 2));
                    CheckRay(wp - new Vector3f(1, 0, 0), new Vector3f(1, 0, 0));
                }
                Assert.True(maxMaj >= 15.9f, $"{label}: maxMaj={maxMaj}");
            }
            finally
            {
                Assert.True(RemoveFile(fn));
            }
        }

        CheckCase("negative-scale",
            [-0.5, 0, 0, 0, -0.5, 0, 0, 0, -0.5],
            [-2, 0, 0, 0, -2, 0, 0, 0, -2],
            [4, 4, 4]);

        double c = Math.Sqrt(0.5), s = c;
        CheckCase("rotated-neg-z",
            [0.5 * c, -0.5 * s, 0, 0.5 * s, 0.5 * c, 0, 0, 0, -0.5],
            [2 * c, 2 * s, 0, -2 * s, 2 * c, 0, 0, 0, -2],
            [1, -2, 5]);
    }

    private static float ReferenceTrilinear(NanoVDBFloatGrid grid, (float x, float y, float z) xyz)
    {
        static float lerp(float a, float b, float w) => a + w * (b - a);
        float fx = MathF.Floor(xyz.x), fy = MathF.Floor(xyz.y), fz = MathF.Floor(xyz.z);
        float ux = xyz.x - fx, uy = xyz.y - fy, uz = xyz.z - fz;
        int ci = (int)fx, cj = (int)fy, ck = (int)fz;
        float vy = lerp(grid.GetValue(ci, cj, ck), grid.GetValue(ci, cj, ck + 1), uz);
        float vy1 = lerp(grid.GetValue(ci, cj + 1, ck), grid.GetValue(ci, cj + 1, ck + 1), uz);
        float vx = lerp(vy, vy1, uy);
        vy1 = lerp(grid.GetValue(ci + 1, cj + 1, ck), grid.GetValue(ci + 1, cj + 1, ck + 1), uz);
        vy = lerp(grid.GetValue(ci + 1, cj, ck), grid.GetValue(ci + 1, cj, ck + 1), uz);
        float vx1 = lerp(vy, vy1, uy);
        return lerp(vx, vx1, ux);
    }

    [Fact]
    public void SampleTrilinearMultiGridCacheAndZeroAlloc()
    {
        // Build 20 distinct grids with different value offsets so any stale/misdirected
        // accessor cache entry immediately produces a mismatched voxel value.
        NanoVDBFloatGrid[] grids = new NanoVDBFloatGrid[20];
        for (int g = 0; g < grids.Length; ++g)
            grids[g] = new NanoVDBFloatGrid(MakeGrid($"grid{g}", valueOffset: g * 100f));

        // Points spanning leaf, leaf/lower boundary, upper tile, root tile, and background.
        (float x, float y, float z)[] pts =
        [
            (2.25f, 3.5f, 4.75f),
            (7.5f, 0f, 0f),
            (130.25f, 3.5f, 4.75f),
            (4113.5f, 5.25f, 9.75f),
            (-2.5f, 0.5f, 0.5f),
        ];

        float[,] expected = new float[grids.Length, pts.Length];
        for (int g = 0; g < grids.Length; ++g)
            for (int p = 0; p < pts.Length; ++p)
                expected[g, p] = ReferenceTrilinear(grids[g], pts[p]);

        // 1) Alternating two grids (the density + temperature hot path) on a fresh thread:
        //    zero allocations after initial warm-up and exact values across all tree levels.
        Exception? threadErr = null;
        Thread twoGridThread = new(() =>
        {
            try
            {
                NanoVDBFloatGrid density = grids[0], temperature = grids[1];
                // Warm up both inline thread-static slots.
                _ = density.SampleTrilinear(pts[0]);
                _ = temperature.SampleTrilinear(pts[0]);

                // Retire warm-up allocation context so concurrent GC cannot charge unused TLAB slack (dotnet/runtime#134724).
                GC.Collect(0, GCCollectionMode.Forced, blocking: true);
                long before = GC.GetAllocatedBytesForCurrentThread();
                bool ok = true;
                for (int i = 0; i < 5000; ++i)
                {
                    int p = i % pts.Length;
                    float d = density.SampleTrilinear(pts[p]);
                    float t = temperature.SampleTrilinear(pts[p]);
                    if (d != expected[0, p] || t != expected[1, p])
                        ok = false;
                }
                long allocated = GC.GetAllocatedBytesForCurrentThread() - before;
                Assert.True(ok);
                Assert.Equal(0L, allocated);
            }
            catch (Exception ex)
            {
                threadErr = ex;
            }
        });
        twoGridThread.Start();
        twoGridThread.Join();
        Assert.Null(threadErr);

        // 2) Cycling through 16 grids (exact cache capacity: 2 inline + 14 extra) on a fresh thread:
        //    exercises the tlsExtra hit + promotion path with zero allocations and exact values.
        Thread exactCacheThread = new(() =>
        {
            try
            {
                const int cacheCapacity = 16;
                for (int g = 0; g < cacheCapacity; ++g)
                    _ = grids[g].SampleTrilinear(pts[0]);

                GC.Collect(0, GCCollectionMode.Forced, blocking: true);
                long before = GC.GetAllocatedBytesForCurrentThread();
                bool ok = true;
                for (int iter = 0; iter < 100; ++iter)
                {
                    int p = iter % pts.Length;
                    for (int g = 0; g < cacheCapacity; ++g)
                    {
                        float v = grids[g].SampleTrilinear(pts[p]);
                        if (v != expected[g, p])
                            ok = false;
                    }
                }
                long allocated = GC.GetAllocatedBytesForCurrentThread() - before;
                Assert.True(ok);
                Assert.Equal(0L, allocated);
            }
            catch (Exception ex)
            {
                threadErr = ex;
            }
        });
        exactCacheThread.Start();
        exactCacheThread.Join();
        Assert.Null(threadErr);

        // 3) Cycling through 20 grids (exceeding the 16-slot thread cache so eviction + Reset runs)
        //    on a fresh thread: zero allocations once the cache is filled and exact values for every grid.
        Thread manyGridThread = new(() =>
        {
            try
            {
                // Warm up all 20 grids so all 16 cache slots (2 inline + 14 extra) are populated and eviction runs.
                for (int g = 0; g < grids.Length; ++g)
                    _ = grids[g].SampleTrilinear(pts[0]);

                GC.Collect(0, GCCollectionMode.Forced, blocking: true);
                long before = GC.GetAllocatedBytesForCurrentThread();
                bool ok = true;
                for (int iter = 0; iter < 100; ++iter)
                {
                    int p = iter % pts.Length;
                    for (int g = 0; g < grids.Length; ++g)
                    {
                        float v = grids[g].SampleTrilinear(pts[p]);
                        if (v != expected[g, p])
                            ok = false;
                    }
                }
                long allocated = GC.GetAllocatedBytesForCurrentThread() - before;
                Assert.True(ok);
                Assert.Equal(0L, allocated);
            }
            catch (Exception ex)
            {
                threadErr = ex;
            }
        });
        manyGridThread.Start();
        manyGridThread.Join();
        Assert.Null(threadErr);

        // 4) NanoVDBMedium.SamplePoint (alternates density + temperature grids per call)
        //    must allocate zero bytes in steady state.
        string fnLowTemp = WriteFile(0, ("density", MakeGrid("density", valueOffset: 1f)),
                                        ("temperature", MakeGrid("temperature", valueOffset: 50f)));
        string fnEmissive = WriteFile(0, ("density", MakeGrid("density", valueOffset: 1f)),
                                         ("temperature", MakeGrid("temperature", valueOffset: 1500f)));
        try
        {
            SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
            Point3f wp = new(2.1f, 1.7f, 2.3f);

            // Both density and temperature grids are sampled on every SamplePoint call;
            // temp <= 100 skips Blackbody so this is zero-alloc in both Debug and Release.
            Medium lowTempMedium = Pbrt.Medium.Create("nanovdb",
                ParamDictTests.Dict($"\"string filename\" \"{fnLowTemp}\" \"rgb sigma_a\" [1 1 1] \"rgb sigma_s\" [2 2 2]"),
                new Transform(), null);
            Assert.True(lowTempMedium.IsEmissive());

            Thread lowTempThread = new(() =>
            {
                try
                {
                    MediumProperties warm = lowTempMedium.SamplePoint(wp, lambda);
                    Assert.False(warm.Le.IsNonZero());

                    GC.Collect(0, GCCollectionMode.Forced, blocking: true);
                    long before = GC.GetAllocatedBytesForCurrentThread();
                    bool ok = true;
                    for (int i = 0; i < 2000; ++i)
                    {
                        MediumProperties mp = lowTempMedium.SamplePoint(wp, lambda);
                        if (mp.sigma_a[0] != warm.sigma_a[0] || mp.sigma_s[0] != warm.sigma_s[0])
                            ok = false;
                    }
                    long allocated = GC.GetAllocatedBytesForCurrentThread() - before;
                    Assert.True(ok);
                    Assert.Equal(0L, allocated);
                }
                catch (Exception ex)
                {
                    threadErr = ex;
                }
            });
            lowTempThread.Start();
            lowTempThread.Join();
            Assert.Null(threadErr);

            // Emissive path (temp > 100 invokes BlackbodySpectrum.Sample): exact values in all
            // builds and zero allocations in Release (Debug params ReadOnlySpan allocates in FastExp).
            Medium emissiveMedium = Pbrt.Medium.Create("nanovdb",
                ParamDictTests.Dict($"\"string filename\" \"{fnEmissive}\" \"rgb sigma_a\" [1 1 1] \"rgb sigma_s\" [2 2 2]"),
                new Transform(), null);
            Assert.True(emissiveMedium.IsEmissive());

            Thread mediumThread = new(() =>
            {
                try
                {
                    MediumProperties warm = emissiveMedium.SamplePoint(wp, lambda);
                    Assert.True(warm.Le.IsNonZero());

                    GC.Collect(0, GCCollectionMode.Forced, blocking: true);
                    long before = GC.GetAllocatedBytesForCurrentThread();
                    bool ok = true;
                    for (int i = 0; i < 2000; ++i)
                    {
                        MediumProperties mp = emissiveMedium.SamplePoint(wp, lambda);
                        if (mp.sigma_a[0] != warm.sigma_a[0] || mp.Le[0] != warm.Le[0])
                            ok = false;
                    }
                    long allocated = GC.GetAllocatedBytesForCurrentThread() - before;
                    Assert.True(ok);
#if !DEBUG
                    Assert.Equal(0L, allocated);
#endif
                }
                catch (Exception ex)
                {
                    threadErr = ex;
                }
            });
            mediumThread.Start();
            mediumThread.Join();
            Assert.Null(threadErr);
        }
        finally
        {
            Assert.True(RemoveFile(fnLowTemp));
            Assert.True(RemoveFile(fnEmissive));
        }

        // 5) Multi-threaded concurrent alternating access across all 20 grids.
        Parallel.For(0, 64, worker =>
        {
            RNG rng = new((ulong)(worker + 1));
            for (int i = 0; i < 500; ++i)
            {
                int g = (int)(rng.Uniform<uint>() % (uint)grids.Length);
                int p = (int)(rng.Uniform<uint>() % (uint)pts.Length);
                Assert.Equal(expected[g, p], grids[g].SampleTrilinear(pts[p]));
            }
        });

        // 6) Hot-pair interleaved with cold-grid evictions + extreme negative coordinates after Reset:
        //    verifies no sentinel collision on int.MinValue/negative coords and steady-state zero alloc.
        Thread hotColdThread = new(() =>
        {
            try
            {
                // Fill cache and trigger evictions across all 20 grids.
                for (int g = 0; g < grids.Length; ++g)
                    _ = grids[g].SampleTrilinear(pts[0]);

                // Immediately query extreme coordinates on a freshly evicted/reset slot and uncached GetValue.
                Assert.Equal(Background, grids[0].GetValue(int.MinValue, int.MinValue, int.MinValue));
                Assert.Equal(Background, grids[0].GetValue(int.MaxValue, int.MaxValue, int.MaxValue));
                Assert.Equal(Background, grids[0].SampleTrilinear((-1e7f, -1e7f, -1e7f)));

                // Warm up hot pair back into inline slots, then alternate with zero alloc.
                _ = grids[0].SampleTrilinear(pts[0]);
                _ = grids[1].SampleTrilinear(pts[0]);
                GC.Collect(0, GCCollectionMode.Forced, blocking: true);
                long before = GC.GetAllocatedBytesForCurrentThread();
                bool ok = true;
                for (int i = 0; i < 1000; ++i)
                {
                    int p = i % pts.Length;
                    if (grids[0].SampleTrilinear(pts[p]) != expected[0, p] ||
                        grids[1].SampleTrilinear(pts[p]) != expected[1, p] ||
                        grids[0].GetValue(1, 2, 3) != LeafValue(1, 2, 3))
                        ok = false;
                }
                long allocated = GC.GetAllocatedBytesForCurrentThread() - before;
                Assert.True(ok);
                Assert.Equal(0L, allocated);
            }
            catch (Exception ex)
            {
                threadErr = ex;
            }
        });
        hotColdThread.Start();
        hotColdThread.Join();
        Assert.Null(threadErr);
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static WeakReference<NanoVDBFloatGrid>[] Sample16TemporaryGrids()
    {
        WeakReference<NanoVDBFloatGrid>[] refs = new WeakReference<NanoVDBFloatGrid>[16];
        for (int i = 0; i < refs.Length; ++i)
        {
            NanoVDBFloatGrid grid = new(MakeGrid($"temp{i}", valueOffset: i));
            Assert.Equal(ReferenceTrilinear(grid, (2.25f, 3.5f, 4.75f)), grid.SampleTrilinear((2.25f, 3.5f, 4.75f)));
            refs[i] = new WeakReference<NanoVDBFloatGrid>(grid);
        }
        return refs;
    }

    [Fact]
    public void SampleTrilinearDoesNotPinDeadGridsInThreadCache()
    {
        Exception? threadErr = null;
        Thread gcThread = new(() =>
        {
            try
            {
                WeakReference<NanoVDBFloatGrid>[] refs = Sample16TemporaryGrids();
                for (int i = 0; i < 3; ++i)
                {
                    GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, blocking: true, compacting: true);
                    GC.WaitForPendingFinalizers();
                }
                int alive = 0;
                foreach (WeakReference<NanoVDBFloatGrid> wr in refs)
                    if (wr.TryGetTarget(out _))
                        ++alive;
                Assert.Equal(0, alive);
            }
            catch (Exception ex)
            {
                threadErr = ex;
            }
        });
        gcThread.Start();
        gcThread.Join();
        Assert.Null(threadErr);
    }

    [Fact]
    public void TrilinearStencilFitsSignedVoxelCoordinates()
    {
        // Move the constant root tile to each end of the signed Coord range.
        // The base voxel and its positive neighbor must both be representable.
        const int secondTile = 672 + 64 + 64 + 32;
        foreach (int end in new[] { int.MinValue, int.MaxValue })
            for (int axis = 0; axis < 3; ++axis)
            {
                byte[] data = MakeGrid("density");
                ulong key = (ulong)((uint)end >> 12) << (42 - 21 * axis);
                BitConverter.TryWriteBytes(data.AsSpan(secondTile), key);
                NanoVDBFloatGrid grid = new(data);
                NanoVDBFastAccessor fast = grid.CreateFastAccessor();
                void Check(Float x, Float expected)
                {
                    Point3f p = new(axis == 0 ? x : 0, axis == 1 ? x : 0, axis == 2 ? x : 0);
                    Assert.Equal(expected, fast.SampleTrilinearFast(p));
#if PBRT_FLOAT_AS_DOUBLE
                    Assert.Equal(expected, grid.SampleTrilinear(p));
#else
                    Assert.Equal(expected, grid.SampleTrilinear((p.x, p.y, p.z)));
#endif
                }
                if (end == int.MinValue)
                {
                    Check(int.MinValue, RootTileValue);
                    Check(Float.BitDecrement(int.MinValue), Background);
                }
                else
                {
                    Check(Float.BitDecrement((Float)int.MaxValue), RootTileValue);
                    Check((Float)int.MaxValue, Background);
                }
                Check(Float.NegativeInfinity, Background);
                Check(Float.PositiveInfinity, Background);
                Check(Float.NaN, Background);
            }
    }

    [Fact]
    public void TrilinearPrecisionAtLeafFacesEdgesAndCorners()
    {
        NanoVDBFloatGrid grid = new(MakeGrid("density"));
        NanoVDBFastAccessor acc = grid.CreateFastAccessor();
        // Use individual voxel lookups so the reference never goes through
        // either of the two cached interpolation paths under test.
        static Float Blend(Float a, Float b, Float w) => a + w * (b - a);
        foreach (int edge in new[] { -1, 7 })
            for (int mask = 0; mask < 8; ++mask)
            {
                int x = (mask & 1) == 0 ? 2 : edge;
                int y = (mask & 2) == 0 ? 3 : edge;
                int z = (mask & 4) == 0 ? 4 : edge;
                Point3f p = new(x + (Float)0.3187, y + (Float)0.4639, z + (Float)0.6191);
                Float Z(int i, int j) => Blend(grid.GetValue(i, j, z), grid.GetValue(i, j, z + 1), p.z - z);
                Float Y(int i) => Blend(Z(i, y), Z(i, y + 1), p.y - y);
                Float expected = Blend(Y(x), Y(x + 1), p.x - x);
                Assert.Equal(expected, acc.SampleTrilinearFast(p));
#if PBRT_FLOAT_AS_DOUBLE
                Assert.Equal(expected, grid.SampleTrilinear(p));
#else
                Assert.Equal(expected, grid.SampleTrilinear((p.x, p.y, p.z)));
#endif
            }
    }

    [Fact]
    public void FarOffsetTransformAndTrilinearPrecision()
    {
        // worldToIndex(p) = (p - (offset, 0, 0)) * 2
        double offset =
#if PBRT_FLOAT_AS_DOUBLE
            100000004.0;
#else
            1.0;
#endif
        byte[] TranslatedGrid(string name, float valueOffset = 0)
        {
            byte[] data = MakeGrid(name, valueOffset: valueOffset);
            const int map = 296;
            for (int i = 0; i < 3; ++i)
            {
                BitConverter.TryWriteBytes(data.AsSpan(map + 88 + 8 * (4 * i)), 0.5);
                BitConverter.TryWriteBytes(data.AsSpan(map + 160 + 8 * (4 * i)), 2.0);
            }
            BitConverter.TryWriteBytes(data.AsSpan(map + 72), (float)offset);
            BitConverter.TryWriteBytes(data.AsSpan(map + 232), offset);
            BitConverter.TryWriteBytes(data.AsSpan(560), offset);
            BitConverter.TryWriteBytes(data.AsSpan(584), offset + 4.0);
            return data;
        }

        byte[] buf = TranslatedGrid("far_density");
        NanoVDBFloatGrid grid = new(buf);
        Point3f p0 = new((Float)(offset + 1.125), (Float)1.0, (Float)1.0);
        Point3f p1 = new((Float)(offset + 1.375), (Float)1.0, (Float)1.0);
        Point3f i0 = grid.WorldToIndexF(p0);
        Point3f i1 = grid.WorldToIndexF(p1);
        Assert.Equal((Float)2.25, i0.x, 6);
        Assert.Equal((Float)2.75, i1.x, 6);
        Assert.Equal((Float)2.0, i0.y, 6);
        Assert.Equal((Float)2.0, i0.z, 6);

        NanoVDBFastAccessor acc = grid.CreateFastAccessor();
        Float s0 = acc.SampleTrilinearFast(i0);
        Float s1 = acc.SampleTrilinearFast(i1);
        Float ref0 = (Float)ReferenceTrilinear(grid, (2.25f, 2f, 2f));
        Float ref1 = (Float)ReferenceTrilinear(grid, (2.75f, 2f, 2f));
        Assert.True(s1 > s0);
        Assert.InRange(Math.Abs(s0 - ref0), 0.0, 1e-6);
        Assert.InRange(Math.Abs(s1 - ref1), 0.0, 1e-6);

#if PBRT_FLOAT_AS_DOUBLE
        // Distinct voxel weights, extinction and blackbody emission at
        // positions that round to the same single-precision coordinate.
        Assert.Equal((float)p0.x, (float)p1.x);
#endif
        byte[] temp = TranslatedGrid("temperature", 1);
        NanoVDBMedium emissive = new(new Transform(), new ConstantSpectrum(1), new ConstantSpectrum(1),
                                     1, 0, new NanoVDBGridHandle(buf), new NanoVDBGridHandle(temp), 1, 0, 1024);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Point3f p in new[] { p0, p1, new Point3f(Float.BitIncrement(p0.x), 1, 1) })
        {
            Float weight = (p.x - (Float)offset) * 2 - 2;
            Float a = LeafValue(2, 2, 2), b = LeafValue(3, 2, 2);
            Float expected = a + weight * (b - a);
            Assert.Equal(expected, acc.SampleTrilinearFast(grid.WorldToIndexF(p)));
            var sample = emissive.SamplePoint(p, lambda);
            Assert.Equal(expected, sample.sigma_a[0]);
            Assert.Equal(expected, sample.sigma_s[0]);
            Float ta = LeafValue(2, 2, 2) + 1, tb = LeafValue(3, 2, 2) + 1;
            Assert.Equal(BlackbodySpectrum.Sample(1024 * (ta + weight * (tb - ta)), lambda), sample.Le);

            RNG eventRng = new(1, 2);
            bool sampled = false;
            SampleT_maj(new Ray(p, new Vector3f(0, 1, 0), 0, emissive), 1, .001f, ref eventRng, lambda,
                (Point3f q, in MediumProperties mp, SampledSpectrum maj, SampledSpectrum tm, ref RNG r) =>
                {
                    MediumProperties direct = emissive.SamplePoint(q, lambda);
                    Assert.Equal(direct.sigma_a, mp.sigma_a);
                    Assert.Equal(direct.sigma_s, mp.sigma_s);
                    Assert.Equal(direct.Le, mp.Le);
                    Assert.True(maj[0] >= mp.sigma_a[0] + mp.sigma_s[0]);
                    sampled = true;
                    return false;
                });
            Assert.True(sampled);
        }

#if PBRT_FLOAT_AS_DOUBLE
        // Exercise NanoVDBMedium.RatioTrackAchromatic along a ray at world X ~ 1e8.
        NanoVDBMedium med = new(new Transform(), new ConstantSpectrum(0.5), new ConstantSpectrum(0.5),
                                1.0, 0.0, new NanoVDBGridHandle(buf), null, 0.0, 0.0, 1.0, "far_density");
        RNG rng = new(42);
        NanoVDBFastAccessor trackAcc = default;
        Float tr = med.RatioTrackAchromatic(
            new Ray(new Point3f(offset + 0.25, 1.0, 1.0), new Vector3f(1, 0, 0)),
            3.0, ref rng, ref trackAcc);
        Assert.True(double.IsFinite(tr) && tr > 0.0 && tr < 1.0);
#endif
    }
}
