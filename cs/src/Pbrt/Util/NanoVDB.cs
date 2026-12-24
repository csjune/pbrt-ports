// Copyright Contributors to the OpenVDB Project
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Unlike the rest of pbrt-cs (Apache-2.0), this file is a translation of
// NanoVDB's MPL-2.0 source and so is under the MPL-2.0.
//
// C# port of the parts of NanoVDB (version 32.3, in pbrt's src/ext/openvdb)
// that pbrt's NanoVDBMedium uses: nanovdb::io::readGrid() by grid name,
// GridHandle's metadata, and the float grid's worldToIndexF(), worldBBox(),
// indexBBox(), voxel lookups (with a ReadAccessor-style node cache, which
// gives the same values as the tree's getValue()) and the trilinear
// SampleFromVoxels<..., 1, false> sampler.
//
// A grid is kept as the raw NanoVDB buffer, as in NanoVDB, and its structs
// are read at their byte offsets (the offsets are those of the x86-64 build
// that pbrt uses). As in pbrt (whose media.cpp defines NANOVDB_USE_ZIP),
// uncompressed and ZIP-compressed (zlib) files can be read, but not BLOSC
// ones.

using System.IO.Compression;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;
using System.Text;

namespace Pbrt;

// NanoVDB's std::runtime_error
public sealed class NanoVDBException(string message) : Exception(message);

public enum NanoVDBGridType : uint
{
    Unknown = 0, Float = 1, Double = 2, Int16 = 3, Int32 = 4, Int64 = 5, Vec3f = 6, Vec3d = 7, Mask = 8,
    Half = 9, UInt32 = 10, Boolean = 11, RGBA8 = 12, Fp4 = 13, Fp8 = 14, Fp16 = 15, FpN = 16, Vec4f = 17,
    Vec4d = 18, End = 19
}

public enum NanoVDBGridClass : uint
{
    Unknown = 0, LevelSet = 1, FogVolume = 2, Staggered = 3, PointIndex = 4, PointData = 5, Topology = 6,
    VoxelVolume = 7, End = 8
}

// GridHandle (with a single grid)
public sealed class NanoVDBGridHandle
{
    // GridData offsets
    private const int GridTypeOffset = 636, GridClassOffset = 632;
    internal const int GridDataSize = 672;
    // TreeData offsets (the tree follows the GridData)
    private const int VoxelCountOffset = 56;

    internal readonly byte[] data;
    internal readonly bool isPinned;

    internal NanoVDBGridHandle(byte[] data, bool isPinned = false)
    {
        this.data = data;
        this.isPinned = isPinned;
    }

    // (GridMetaData's accessors)
    public NanoVDBGridType GridType() => (NanoVDBGridType)Unsafe.ReadUnaligned<uint>(ref data[GridTypeOffset]);
    public NanoVDBGridClass GridClass() => (NanoVDBGridClass)Unsafe.ReadUnaligned<uint>(ref data[GridClassOffset]);
    public bool IsFogVolume() => GridClass() == NanoVDBGridClass.FogVolume;
    public bool IsUnknown() => GridClass() == NanoVDBGridClass.Unknown;

    public ulong ActiveVoxelCount() =>
        Unsafe.ReadUnaligned<ulong>(ref data[GridDataSize + VoxelCountOffset]);

    // GridHandle::grid<float>()
    public NanoVDBFloatGrid? FloatGrid() =>
        GridType() == NanoVDBGridType.Float ? new NanoVDBFloatGrid(data, isPinned) : null;
}

public static class NanoVDBIO
{
    private const ulong MagicNumber = 0x304244566f6e614eUL; // "NanoVDB0"
    private const uint MajorVersionNumber = 32;

    // nanovdb::io::stringHash()
    public static ulong StringHash(string str)
    {
        ulong hash = 0;
        foreach (byte c in Encoding.UTF8.GetBytes(str))
        {
            if (c == 0)
                break;
            ulong overflow = hash >> (64 - 8);
            hash *= 67; // Next-ish prime after 26 + 26 + 10
            hash += c + overflow;
        }
        return hash;
    }

    private static ulong ReverseEndianness(ulong val) => System.Buffers.Binary.BinaryPrimitives.ReverseEndianness(val);

    private static string VersionString(uint v) => $"{(v >> 21) & ((1u << 11) - 1)}.{(v >> 10) & ((1u << 11) - 1)}.{v & ((1u << 10) - 1)}";

    // Segment::read(): returns the metadata of the segment's grids
    // (gridSize, fileSize, nameKey, name) and its codec, or null at the end
    // of the file.
    private static (List<(ulong gridSize, ulong fileSize, ulong nameKey, string name)> meta, ushort codec)?
        ReadSegment(Stream s)
    {
        byte[] header = new byte[16];
        int n = s.ReadAtLeast(header, 16, throwOnEndOfStream: false);
        if (n == 0)
            return null;
        ulong magic = BitConverter.ToUInt64(header, 0);
        uint version = BitConverter.ToUInt32(header, 8);
        ushort gridCount = BitConverter.ToUInt16(header, 12);
        ushort codec = BitConverter.ToUInt16(header, 14);
        if (n < 16 || magic != MagicNumber)
        {
            if (magic == ReverseEndianness(MagicNumber))
                throw new NanoVDBException("This nvdb file has reversed endianness");
            throw new NanoVDBException("Magic number error: This is not a valid nvdb file");
        }
        uint major = (version >> 21) & ((1u << 11) - 1);
        if (major != MajorVersionNumber)
        {
            string ss = major < MajorVersionNumber
                ? $"The file contains an older version of NanoVDB: {VersionString(version)}!\n\t" +
                  $"Recommendation: Re-generate this NanoVDB file with this version: {MajorVersionNumber}.X of NanoVDB"
                : $"This tool was compiled against an older version of NanoVDB: {MajorVersionNumber}.X!\n\t" +
                  $"Recommendation: Re-compile this tool against the newer version: {major}.X of NanoVDB";
            throw new NanoVDBException("An unrecoverable error in nanovdb::Segment::read:\n\tIncompatible file format: " +
                                       ss);
        }
        List<(ulong, ulong, ulong, string)> meta = [];
        byte[] md = new byte[176];
        for (int i = 0; i < gridCount; ++i)
        {
            // MetaData followed by the name
            if (s.ReadAtLeast(md, 176, throwOnEndOfStream: false) < 176)
                throw new NanoVDBException("Failed reading GridMetaData");
            ulong gridSize = BitConverter.ToUInt64(md, 0), fileSize = BitConverter.ToUInt64(md, 8);
            ulong nameKey = BitConverter.ToUInt64(md, 16);
            uint nameSize = BitConverter.ToUInt32(md, 136);
            byte[] name = new byte[nameSize];
            if (s.ReadAtLeast(name, (int)nameSize, throwOnEndOfStream: false) < nameSize)
                throw new NanoVDBException("Failed reading GridMetaData");
            int len = Array.IndexOf(name, (byte)0);
            meta.Add((gridSize, fileSize, nameKey, Encoding.UTF8.GetString(name, 0, len < 0 ? name.Length : len)));
        }
        return (meta, codec);
    }

    // Internal::read()
    private static byte[] Read(Stream s, ulong gridSize, ushort codec)
    {
        byte[] data = GC.AllocateUninitializedArray<byte>(checked((int)gridSize), pinned: true);
        switch (codec)
        {
            case 1: // ZIP
            {
                byte[] sizeBytes = new byte[8];
                bool ok = s.ReadAtLeast(sizeBytes, 8, throwOnEndOfStream: false) == 8;
                ulong size = BitConverter.ToUInt64(sizeBytes);
                byte[] tmp = new byte[ok ? size : 0];
                ok &= s.ReadAtLeast(tmp, tmp.Length, throwOnEndOfStream: false) == tmp.Length;
                // (zlib's uncompress(); its errors show up as the wrong
                // number of bytes.)
                int numBytes = 0;
                try
                {
                    using ZLibStream z = new(new MemoryStream(tmp), CompressionMode.Decompress);
                    numBytes = z.ReadAtLeast(data, data.Length, throwOnEndOfStream: false);
                }
                catch (InvalidDataException)
                {
                }
                if ((ulong)numBytes != gridSize)
                    throw new NanoVDBException("UNZIP failed on byte size");
                if (!ok)
                    throw new NanoVDBException("Failed to read Tree from file");
                break;
            }
            case 2: // BLOSC
                throw new NanoVDBException("BLOSC compression codec was disabled during build");
            default:
                if (s.ReadAtLeast(data, data.Length, throwOnEndOfStream: false) < data.Length)
                    throw new NanoVDBException("Failed to read Tree from file");
                break;
        }
        return data;
    }

    // nanovdb::io::readGrid(fileName, gridName); null is the empty handle.
    public static NanoVDBGridHandle? ReadGrid(string fileName, string gridName)
    {
        FileStream s;
        try
        {
            s = new FileStream(fileName, FileMode.Open, FileAccess.Read);
        }
        catch (Exception)
        {
            throw new NanoVDBException($"Unable to open file named \"{fileName}\" for input");
        }
        using (s)
        {
            ulong key = StringHash(gridName);
            while (ReadSegment(s) is var (meta, codec))
            {
                long seek = 0;
                foreach (var m in meta)
                {
                    if (m.nameKey == key && m.name == gridName)
                    {
                        s.Seek(seek, SeekOrigin.Current);
                        return new NanoVDBGridHandle(Read(s, m.gridSize, codec), isPinned: true);
                    }
                    seek += (long)m.fileSize;
                }
                s.Seek(seek, SeekOrigin.Current);
            }
            return null;
        }
    }
}

// NanoGrid<float>
public sealed unsafe class NanoVDBFloatGrid
{
    // GridData offsets
    private const int MapOffset = 296, WorldBBoxOffset = 560;
    private const int InvMatFOffset = MapOffset + 36, VecFOffset = MapOffset + 72;
    private const int InvMatDOffset = MapOffset + 160, VecDOffset = MapOffset + 232;
    // TreeData, RootData and node offsets and sizes
    private const int TreeOffset = NanoVDBGridHandle.GridDataSize;
    private const int RootDataSize = 64, RootTableSizeOffset = 24, RootBackgroundOffset = 28;
    private const int RootMinimumOffset = 32, RootMaximumOffset = 36;
    private const int TileSize = 32, TileChildOffset = 8, TileValueOffset = 20;
    internal const int UpperChildMaskOffset = 4128, UpperTableOffset = 8256;
    internal const int LowerChildMaskOffset = 544, LowerTableOffset = 1088;
    internal const int LeafValuesOffset = 96;

    private static long nextGridId;

    internal readonly long gridId;
    // POH-allocated (pinned: true) raw NanoVDB buffer: never relocated by the GC
    // while this grid is alive, so basePtr remains valid for the grid's lifetime.
    internal readonly byte[] data;
    internal readonly byte* basePtr;
    internal readonly int rootOffset;
    internal readonly float background;

    // Precomputed worldToIndex affine matrix fields (row-major 3x3 + translation)
    // stored directly on the grid for zero-indirection FMA transforms.
    internal readonly float invM00, invM01, invM02;
    internal readonly float invM10, invM11, invM12;
    internal readonly float invM20, invM21, invM22;
    internal readonly float vecFx, vecFy, vecFz;
    internal readonly Vector128<float> invMCol0, invMCol1, invMCol2;
#if PBRT_FLOAT_AS_DOUBLE
    internal readonly double invMD00, invMD01, invMD02;
    internal readonly double invMD10, invMD11, invMD12;
    internal readonly double invMD20, invMD21, invMD22;
    internal readonly double vecDx, vecDy, vecDz;
#endif

    // Open-addressing hash table for the root's tiles (first match wins,
    // matching NanoVDB's linear scan). rootTileIndices stores (tileIndex + 1),
    // with 0 marking an empty slot.
    private readonly ulong[]? rootTileKeys;
    private readonly int[]? rootTileIndices;
    private readonly int rootTileMask;

    internal NanoVDBFloatGrid(byte[] data) : this(data, isPinned: false) { }

    internal NanoVDBFloatGrid(byte[] data, bool isPinned)
    {
        gridId = Interlocked.Increment(ref nextGridId);
        if (!isPinned)
        {
            byte[] pinned = GC.AllocateUninitializedArray<byte>(data.Length, pinned: true);
            Buffer.BlockCopy(data, 0, pinned, 0, data.Length);
            data = pinned;
        }
        this.data = data;
        basePtr = (byte*)Unsafe.AsPointer(ref MemoryMarshal.GetArrayDataReference(data));

        rootOffset = TreeOffset + (int)Unsafe.ReadUnaligned<ulong>(basePtr + TreeOffset + 3 * 8);
        invM00 = F(InvMatFOffset + 0);
        invM01 = F(InvMatFOffset + 4);
        invM02 = F(InvMatFOffset + 8);
        invM10 = F(InvMatFOffset + 12);
        invM11 = F(InvMatFOffset + 16);
        invM12 = F(InvMatFOffset + 20);
        invM20 = F(InvMatFOffset + 24);
        invM21 = F(InvMatFOffset + 28);
        invM22 = F(InvMatFOffset + 32);
        vecFx = F(VecFOffset + 0);
        vecFy = F(VecFOffset + 4);
        vecFz = F(VecFOffset + 8);
        invMCol0 = Vector128.Create(invM00, invM10, invM20, 0f);
        invMCol1 = Vector128.Create(invM01, invM11, invM21, 0f);
        invMCol2 = Vector128.Create(invM02, invM12, invM22, 0f);
#if PBRT_FLOAT_AS_DOUBLE
        double d00 = D(InvMatDOffset + 0),  d01 = D(InvMatDOffset + 8),  d02 = D(InvMatDOffset + 16);
        double d10 = D(InvMatDOffset + 24), d11 = D(InvMatDOffset + 32), d12 = D(InvMatDOffset + 40);
        double d20 = D(InvMatDOffset + 48), d21 = D(InvMatDOffset + 56), d22 = D(InvMatDOffset + 64);
        if (d00 == 0 && d01 == 0 && d02 == 0 &&
            d10 == 0 && d11 == 0 && d12 == 0 &&
            d20 == 0 && d21 == 0 && d22 == 0)
        {
            invMD00 = invM00; invMD01 = invM01; invMD02 = invM02;
            invMD10 = invM10; invMD11 = invM11; invMD12 = invM12;
            invMD20 = invM20; invMD21 = invM21; invMD22 = invM22;
            vecDx = vecFx; vecDy = vecFy; vecDz = vecFz;
        }
        else
        {
            invMD00 = d00; invMD01 = d01; invMD02 = d02;
            invMD10 = d10; invMD11 = d11; invMD12 = d12;
            invMD20 = d20; invMD21 = d21; invMD22 = d22;
            vecDx = D(VecDOffset + 0);
            vecDy = D(VecDOffset + 8);
            vecDz = D(VecDOffset + 16);
        }
#endif
        background = F(rootOffset + RootBackgroundOffset);

        uint tableSize = Unsafe.ReadUnaligned<uint>(basePtr + rootOffset + RootTableSizeOffset);
        if (tableSize > 0)
        {
            int cap = 16;
            ulong need = Math.Max((ulong)tableSize * 2UL, 16UL);
            while ((ulong)cap < need)
                cap <<= 1;
            int mask = cap - 1;
            ulong[] keys = new ulong[cap];
            int[] indices = new int[cap];
            byte* tilesBase = basePtr + rootOffset + RootDataSize;
            for (int i = 0; i < (int)tableSize; ++i)
            {
                ulong key = Unsafe.ReadUnaligned<ulong>(tilesBase + (long)i * TileSize);
                int slot = (int)(HashRootKey(key) & (uint)mask);
                while (true)
                {
                    if (indices[slot] == 0)
                    {
                        keys[slot] = key;
                        indices[slot] = i + 1;
                        break;
                    }
                    if (keys[slot] == key)
                        break; // First match wins.
                    slot = (slot + 1) & mask;
                }
            }
            rootTileKeys = keys;
            rootTileIndices = indices;
            rootTileMask = mask;
        }
        GC.KeepAlive(this.data);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static ulong HashRootKey(ulong key)
    {
        key ^= key >> 33;
        key *= 0xff51afd7ed558ccdUL;
        key ^= key >> 33;
        return key;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private float F(long offset) => Unsafe.ReadUnaligned<float>(basePtr + offset);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private double D(long offset) => Unsafe.ReadUnaligned<double>(basePtr + offset);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static bool MaskIsOnPtr(byte* maskPtr, uint n) =>
        (Unsafe.ReadUnaligned<ulong>(maskPtr + 8 * (n >> 6)) & (1ul << (int)(n & 63))) != 0;

    // CoordToOffset() of the upper and lower internal nodes
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static uint UpperOffset(int i, int j, int k) =>
        (uint)((((i & 4095) >> 7) << 10) | (((j & 4095) >> 7) << 5) | ((k & 4095) >> 7));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static uint LowerOffset(int i, int j, int k) =>
        (uint)((((i & 127) >> 3) << 8) | (((j & 127) >> 3) << 4) | ((k & 127) >> 3));

    // worldBBox(): min and max
    public (double x, double y, double z) WorldBBoxMin()
    {
        var r = (D(WorldBBoxOffset), D(WorldBBoxOffset + 8), D(WorldBBoxOffset + 16));
        GC.KeepAlive(data);
        return r;
    }

    public (double x, double y, double z) WorldBBoxMax()
    {
        var r = (D(WorldBBoxOffset + 24), D(WorldBBoxOffset + 32), D(WorldBBoxOffset + 40));
        GC.KeepAlive(data);
        return r;
    }

    // indexBBox(), the root's bounding box
    public (Point3i min, Point3i max) IndexBBox()
    {
        byte* rp = basePtr + rootOffset;
        var r = (new Point3i(Unsafe.ReadUnaligned<int>(rp),
                             Unsafe.ReadUnaligned<int>(rp + 4),
                             Unsafe.ReadUnaligned<int>(rp + 8)),
                 new Point3i(Unsafe.ReadUnaligned<int>(rp + 12),
                             Unsafe.ReadUnaligned<int>(rp + 16),
                             Unsafe.ReadUnaligned<int>(rp + 20)));
        GC.KeepAlive(data);
        return r;
    }

    // tree().extrema()
    public void Extrema(out float min, out float max)
    {
        min = F(rootOffset + RootMinimumOffset);
        max = F(rootOffset + RootMaximumOffset);
        GC.KeepAlive(data);
    }

    // worldToIndexF() of a Vec3<float> (Map::applyInverseMapF() and
    // matMult() with fmaf())
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public (float x, float y, float z) WorldToIndexF((float x, float y, float z) p)
    {
        float x = p.x - vecFx, y = p.y - vecFy, z = p.z - vecFz;
        return (MathF.FusedMultiplyAdd(x, invM00, MathF.FusedMultiplyAdd(y, invM01, z * invM02)),
                MathF.FusedMultiplyAdd(x, invM10, MathF.FusedMultiplyAdd(y, invM11, z * invM12)),
                MathF.FusedMultiplyAdd(x, invM20, MathF.FusedMultiplyAdd(y, invM21, z * invM22)));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Point3f WorldToIndexF(Point3f p)
    {
#if PBRT_FLOAT_AS_DOUBLE
        double x = p.x - vecDx, y = p.y - vecDy, z = p.z - vecDz;
        return new Point3f(
            Math.FusedMultiplyAdd(x, invMD00, Math.FusedMultiplyAdd(y, invMD01, z * invMD02)),
            Math.FusedMultiplyAdd(x, invMD10, Math.FusedMultiplyAdd(y, invMD11, z * invMD12)),
            Math.FusedMultiplyAdd(x, invMD20, Math.FusedMultiplyAdd(y, invMD21, z * invMD22)));
#else
        float x = (float)p.x - vecFx, y = (float)p.y - vecFy, z = (float)p.z - vecFz;
        return new Point3f(
            MathF.FusedMultiplyAdd(x, invM00, MathF.FusedMultiplyAdd(y, invM01, z * invM02)),
            MathF.FusedMultiplyAdd(x, invM10, MathF.FusedMultiplyAdd(y, invM11, z * invM12)),
            MathF.FusedMultiplyAdd(x, invM20, MathF.FusedMultiplyAdd(y, invM21, z * invM22)));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Vector3f WorldToIndexDirF(Vector3f v)
    {
#if PBRT_FLOAT_AS_DOUBLE
        double x = v.x, y = v.y, z = v.z;
        return new Vector3f(
            Math.FusedMultiplyAdd(x, invMD00, Math.FusedMultiplyAdd(y, invMD01, z * invMD02)),
            Math.FusedMultiplyAdd(x, invMD10, Math.FusedMultiplyAdd(y, invMD11, z * invMD12)),
            Math.FusedMultiplyAdd(x, invMD20, Math.FusedMultiplyAdd(y, invMD21, z * invMD22)));
#else
        float x = (float)v.x, y = (float)v.y, z = (float)v.z;
        return new Vector3f(
            MathF.FusedMultiplyAdd(x, invM00, MathF.FusedMultiplyAdd(y, invM01, z * invM02)),
            MathF.FusedMultiplyAdd(x, invM10, MathF.FusedMultiplyAdd(y, invM11, z * invM12)),
            MathF.FusedMultiplyAdd(x, invM20, MathF.FusedMultiplyAdd(y, invM21, z * invM22)));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal void WorldToIndexPointAndDir(Point3f o, Vector3f d,
                                          out float ox, out float oy, out float oz,
                                          out float dx, out float dy, out float dz)
    {
        float px = (float)o.x - vecFx, py = (float)o.y - vecFy, pz = (float)o.z - vecFz;
        float vx = (float)d.x, vy = (float)d.y, vz = (float)d.z;
        float m00 = invM00, m01 = invM01, m02 = invM02;
        float m10 = invM10, m11 = invM11, m12 = invM12;
        float m20 = invM20, m21 = invM21, m22 = invM22;
        ox = MathF.FusedMultiplyAdd(px, m00, MathF.FusedMultiplyAdd(py, m01, pz * m02));
        oy = MathF.FusedMultiplyAdd(px, m10, MathF.FusedMultiplyAdd(py, m11, pz * m12));
        oz = MathF.FusedMultiplyAdd(px, m20, MathF.FusedMultiplyAdd(py, m21, pz * m22));
        dx = MathF.FusedMultiplyAdd(vx, m00, MathF.FusedMultiplyAdd(vy, m01, vz * m02));
        dy = MathF.FusedMultiplyAdd(vx, m10, MathF.FusedMultiplyAdd(vy, m11, vz * m12));
        dz = MathF.FusedMultiplyAdd(vx, m20, MathF.FusedMultiplyAdd(vy, m21, vz * m22));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal void WorldToIndexPointAndDirVec(Point3f o, Vector3f d,
                                             out Vector128<float> vIro, out Vector128<float> vIrd)
    {
        float px = (float)o.x - vecFx, py = (float)o.y - vecFy, pz = (float)o.z - vecFz;
        float vx = (float)d.x, vy = (float)d.y, vz = (float)d.z;
        Vector128<float> c0 = invMCol0, c1 = invMCol1, c2 = invMCol2;
        vIro = Vector128.FusedMultiplyAdd(Vector128.Create(px), c0,
                   Vector128.FusedMultiplyAdd(Vector128.Create(py), c1, Vector128.Create(pz) * c2));
        vIrd = Vector128.FusedMultiplyAdd(Vector128.Create(vx), c0,
                   Vector128.FusedMultiplyAdd(Vector128.Create(vy), c1, Vector128.Create(vz) * c2));
    }

#if PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal void WorldToIndexPointAndDirDouble(Point3f o, Vector3f d,
                                                out double ox, out double oy, out double oz,
                                                out double dx, out double dy, out double dz)
    {
        double px = o.x - vecDx, py = o.y - vecDy, pz = o.z - vecDz;
        double vx = d.x, vy = d.y, vz = d.z;
        double m00 = invMD00, m01 = invMD01, m02 = invMD02;
        double m10 = invMD10, m11 = invMD11, m12 = invMD12;
        double m20 = invMD20, m21 = invMD21, m22 = invMD22;
        ox = Math.FusedMultiplyAdd(px, m00, Math.FusedMultiplyAdd(py, m01, pz * m02));
        oy = Math.FusedMultiplyAdd(px, m10, Math.FusedMultiplyAdd(py, m11, pz * m12));
        oz = Math.FusedMultiplyAdd(px, m20, Math.FusedMultiplyAdd(py, m21, pz * m22));
        dx = Math.FusedMultiplyAdd(vx, m00, Math.FusedMultiplyAdd(vy, m01, vz * m02));
        dy = Math.FusedMultiplyAdd(vx, m10, Math.FusedMultiplyAdd(vy, m11, vz * m12));
        dz = Math.FusedMultiplyAdd(vx, m20, Math.FusedMultiplyAdd(vy, m21, vz * m22));
    }
#endif

    // worldToIndexF() of a Vec3R: under FP32, the subtraction and the products of z are
    // doubles that fmaf() takes as floats; under FP64, keep full double precision.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public (double x, double y, double z) WorldToIndexF(double px, double py, double pz)
    {
#if PBRT_FLOAT_AS_DOUBLE
        double x = px - vecDx, y = py - vecDy, z = pz - vecDz;
        return (Math.FusedMultiplyAdd(x, invMD00, Math.FusedMultiplyAdd(y, invMD01, z * invMD02)),
                Math.FusedMultiplyAdd(x, invMD10, Math.FusedMultiplyAdd(y, invMD11, z * invMD12)),
                Math.FusedMultiplyAdd(x, invMD20, Math.FusedMultiplyAdd(y, invMD21, z * invMD22)));
#else
        double x = px - vecFx, y = py - vecFy, z = pz - vecFz;
        return (MathF.FusedMultiplyAdd((float)x, invM00, MathF.FusedMultiplyAdd((float)y, invM01, (float)(z * invM02))),
                MathF.FusedMultiplyAdd((float)x, invM10, MathF.FusedMultiplyAdd((float)y, invM11, (float)(z * invM12))),
                MathF.FusedMultiplyAdd((float)x, invM20, MathF.FusedMultiplyAdd((float)y, invM21, (float)(z * invM22))));
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public NanoVDBFastAccessor CreateFastAccessor() => new(this);

    // RootNode::findTile(): returns a direct pointer to the tile's child Upper node,
    // or null with the tile's value or the background.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal byte* FindRootChildPtr(int i, int j, int k, out float value)
    {
        int[]? indices = rootTileIndices;
        if (indices is null)
        {
            value = background;
            return null;
        }
        ulong key = ((ulong)((uint)k >> 12)) | ((ulong)((uint)j >> 12) << 21) | ((ulong)((uint)i >> 12) << 42);
        int mask = rootTileMask;
        int slot = (int)(HashRootKey(key) & (uint)mask);
        ulong[] keys = rootTileKeys!;
        while (true)
        {
            int occ = indices[slot];
            if (occ == 0)
            {
                value = background;
                return null;
            }
            if (keys[slot] == key)
            {
                byte* tile = basePtr + rootOffset + RootDataSize + (long)(occ - 1) * TileSize;
                long child = Unsafe.ReadUnaligned<long>(tile + TileChildOffset);
                if (child == 0)
                {
                    value = Unsafe.ReadUnaligned<float>(tile + TileValueOffset);
                    return null;
                }
                value = 0f;
                return basePtr + rootOffset + child;
            }
            slot = (slot + 1) & mask;
        }
    }

    // Exact hierarchical max over inclusive index-space bbox [x0..x1] x [y0..y1] x [z0..z1],
    // clamped below at 0f (used to build NanoVDBMedium's 64^3 MajorantGrid quickly).
    internal float BBoxMax(int x0, int y0, int z0, int x1, int y1, int z1)
    {
        if (x0 > x1 || y0 > y1 || z0 > z1)
            return 0f;

        float curMax = 0f;
        long bx0 = x0, by0 = y0, bz0 = z0;
        long bx1 = x1, by1 = y1, bz1 = z1;
        long ux0 = bx0 & ~4095L, ux1 = bx1 & ~4095L;
        long uy0 = by0 & ~4095L, uy1 = by1 & ~4095L;
        long uz0 = bz0 & ~4095L, uz1 = bz1 & ~4095L;

        for (long ux = ux0; ux <= ux1; ux += 4096)
        {
            long cx0 = Math.Max(bx0, ux), cx1 = Math.Min(bx1, ux + 4095);
            int ui0 = (int)((cx0 - ux) >> 7), ui1 = (int)((cx1 - ux) >> 7);
            for (long uy = uy0; uy <= uy1; uy += 4096)
            {
                long cy0 = Math.Max(by0, uy), cy1 = Math.Min(by1, uy + 4095);
                int uj0 = (int)((cy0 - uy) >> 7), uj1 = (int)((cy1 - uy) >> 7);
                for (long uz = uz0; uz <= uz1; uz += 4096)
                {
                    byte* upper = FindRootChildPtr((int)ux, (int)uy, (int)uz, out float rootVal);
                    if (upper == null)
                    {
                        if (rootVal > curMax)
                            curMax = rootVal;
                        continue;
                    }

                    long cz0 = Math.Max(bz0, uz), cz1 = Math.Min(bz1, uz + 4095);
                    int uk0 = (int)((cz0 - uz) >> 7), uk1 = (int)((cz1 - uz) >> 7);
                    byte* uMask = upper + UpperChildMaskOffset;
                    byte* uTable = upper + UpperTableOffset;

                    for (int ui = ui0; ui <= ui1; ++ui)
                    {
                        long lx = ux + ((long)ui << 7);
                        long dx0 = Math.Max(bx0, lx), dx1 = Math.Min(bx1, lx + 127);
                        int li0 = (int)((dx0 - lx) >> 3), li1 = (int)((dx1 - lx) >> 3);
                        int uiShift = ui << 10;
                        for (int uj = uj0; uj <= uj1; ++uj)
                        {
                            long ly = uy + ((long)uj << 7);
                            long dy0 = Math.Max(by0, ly), dy1 = Math.Min(by1, ly + 127);
                            int lj0 = (int)((dy0 - ly) >> 3), lj1 = (int)((dy1 - ly) >> 3);
                            int uij = uiShift | (uj << 5);
                            for (int uk = uk0; uk <= uk1; ++uk)
                            {
                                uint un = (uint)(uij | uk);
                                if (!MaskIsOnPtr(uMask, un))
                                {
                                    float uv = Unsafe.ReadUnaligned<float>(uTable + 8 * un);
                                    if (uv > curMax)
                                        curMax = uv;
                                    continue;
                                }

                                byte* lower = upper + Unsafe.ReadUnaligned<long>(uTable + 8 * un);
                                long lz = uz + ((long)uk << 7);
                                long dz0 = Math.Max(bz0, lz), dz1 = Math.Min(bz1, lz + 127);
                                int lk0 = (int)((dz0 - lz) >> 3), lk1 = (int)((dz1 - lz) >> 3);
                                byte* lMask = lower + LowerChildMaskOffset;
                                byte* lTable = lower + LowerTableOffset;

                                for (int li = li0; li <= li1; ++li)
                                {
                                    long fx = lx + ((long)li << 3);
                                    int vx0 = (int)(Math.Max(bx0, fx) - fx);
                                    int vx1 = (int)(Math.Min(bx1, fx + 7) - fx);
                                    int liShift = li << 8;
                                    for (int lj = lj0; lj <= lj1; ++lj)
                                    {
                                        long fy = ly + ((long)lj << 3);
                                        int vy0 = (int)(Math.Max(by0, fy) - fy);
                                        int vy1 = (int)(Math.Min(by1, fy + 7) - fy);
                                        int lij = liShift | (lj << 4);
                                        for (int lk = lk0; lk <= lk1; ++lk)
                                        {
                                            uint ln = (uint)(lij | lk);
                                            if (!MaskIsOnPtr(lMask, ln))
                                            {
                                                float lvTile = Unsafe.ReadUnaligned<float>(lTable + 8 * ln);
                                                if (lvTile > curMax)
                                                    curMax = lvTile;
                                                continue;
                                            }

                                            byte* leaf = lower + Unsafe.ReadUnaligned<long>(lTable + 8 * ln);
                                            float* lv = (float*)(leaf + LeafValuesOffset);
                                            long fz = lz + ((long)lk << 3);
                                            int vz0 = (int)(Math.Max(bz0, fz) - fz);
                                            int vz1 = (int)(Math.Min(bz1, fz + 7) - fz);
                                            for (int vx = vx0; vx <= vx1; ++vx)
                                            {
                                                int vxShift = vx << 6;
                                                for (int vy = vy0; vy <= vy1; ++vy)
                                                {
                                                    float* row = lv + (vxShift | (vy << 3));
                                                    for (int vz = vz0; vz <= vz1; ++vz)
                                                    {
                                                        float val = row[vz];
                                                        if (val > curMax)
                                                            curMax = val;
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        GC.KeepAlive(data);
        return curMax;
    }

    // Cached direct pointers and origin keys for the last leaf, lower, and upper
    // nodes visited. Keyed by gridId (holding NO managed reference to NanoVDBFloatGrid)
    // so thread-local caches never pin dead grid buffers.
    private struct NodeCache
    {
        internal long gridId;
        private int k0x, k0y, k0z;
        private int k1x, k1y, k1z;
        private int k2x, k2y, k2z;
        private byte* node1, node2;
        private float* leafValues;

        internal static NodeCache Empty => new()
        {
            k0x = int.MaxValue,
            k1x = int.MaxValue,
            k2x = int.MaxValue,
        };

        internal void Reset(long newGridId)
        {
            gridId = newGridId;
            k0x = int.MaxValue;
            k1x = int.MaxValue;
            k2x = int.MaxValue;
            node1 = null;
            node2 = null;
            leafValues = null;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        internal float GetValue(NanoVDBFloatGrid grid, int i, int j, int k)
        {
            uint dx = (uint)(i - k0x);
            uint dy = (uint)(j - k0y);
            uint dz = (uint)(k - k0z);
            float* lv = leafValues;
            if (lv != null && ((dx | dy | dz) < 8u))
                return lv[(dx << 6) | (dy << 3) | dz];
            return GetValueSlow(grid, i, j, k);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        internal float* ProbeLeaf(NanoVDBFloatGrid grid, int i, int j, int k, out float constVal)
        {
            uint dx = (uint)(i - k0x);
            uint dy = (uint)(j - k0y);
            uint dz = (uint)(k - k0z);
            float* lv = leafValues;
            if (lv != null && ((dx | dy | dz) < 8u))
            {
                constVal = 0f;
                return lv;
            }
            return ProbeLeafSlow(grid, i, j, k, out constVal);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private float GetValueSlow(NanoVDBFloatGrid grid, int i, int j, int k)
        {
            float* lv = ProbeLeafSlow(grid, i, j, k, out float constVal);
            if (lv == null)
                return constVal;
            return lv[((i & 7) << 6) | ((j & 7) << 3) | (k & 7)];
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        internal float* ProbeLeafSlow(NanoVDBFloatGrid grid, int i, int j, int k, out float constVal)
        {
            int l1x = i & ~127, l1y = j & ~127, l1z = k & ~127;
            byte* n1 = node1;
            if (n1 != null && (((l1x ^ k1x) | (l1y ^ k1y) | (l1z ^ k1z)) == 0))
                return ProbeLower(n1, i, j, k, out constVal);

            int l2x = i & ~4095, l2y = j & ~4095, l2z = k & ~4095;
            byte* n2 = node2;
            if (n2 != null && (((l2x ^ k2x) | (l2y ^ k2y) | (l2z ^ k2z)) == 0))
                return ProbeUpper(n2, i, j, k, l1x, l1y, l1z, out constVal);

            n2 = grid.FindRootChildPtr(i, j, k, out constVal);
            if (n2 == null)
                return null;
            node2 = n2;
            k2x = l2x;
            k2y = l2y;
            k2z = l2z;
            return ProbeUpper(n2, i, j, k, l1x, l1y, l1z, out constVal);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private float* ProbeUpper(byte* upper, int i, int j, int k, int l1x, int l1y, int l1z, out float constVal)
        {
            uint n = UpperOffset(i, j, k);
            if (!MaskIsOnPtr(upper + UpperChildMaskOffset, n))
            {
                constVal = Unsafe.ReadUnaligned<float>(upper + UpperTableOffset + 8 * n);
                return null;
            }
            byte* lower = upper + Unsafe.ReadUnaligned<long>(upper + UpperTableOffset + 8 * n);
            node1 = lower;
            k1x = l1x;
            k1y = l1y;
            k1z = l1z;
            return ProbeLower(lower, i, j, k, out constVal);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private float* ProbeLower(byte* lower, int i, int j, int k, out float constVal)
        {
            uint n = LowerOffset(i, j, k);
            if (!MaskIsOnPtr(lower + LowerChildMaskOffset, n))
            {
                constVal = Unsafe.ReadUnaligned<float>(lower + LowerTableOffset + 8 * n);
                return null;
            }
            byte* leaf = lower + Unsafe.ReadUnaligned<long>(lower + LowerTableOffset + 8 * n);
            float* lv = (float*)(leaf + LeafValuesOffset);
            leafValues = lv;
            k0x = i & ~7;
            k0y = j & ~7;
            k0z = k & ~7;
            constVal = 0f;
            return lv;
        }

        // Exact NanoVDB SampleFromVoxels<FloatTree, 1, false> trilinear interpolation
        // (uses FMA(w, b - a, a) in Z -> Y -> X order matching CPU v4).
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        internal float SampleTrilinearExact(NanoVDBFloatGrid grid, float x, float y, float z)
        {
            Vector128<float> vxyz = Vector128.Create(x, y, z, 0f);
            Vector128<float> vf = Vector128.Floor(vxyz);
            if (!Vector128.LessThanOrEqualAll(Vector128.Abs(vf), Vector128.Create(2147483520f)))
                return grid.background;

            Vector128<float> vu = vxyz - vf;
            Vector128<int> vi = Vector128.ConvertToInt32(vf);
            int ci = vi.GetElement(0), cj = vi.GetElement(1), ck = vi.GetElement(2);
            float ux = vu.GetElement(0), uy = vu.GetElement(1), uz = vu.GetElement(2);

            uint dx = (uint)(ci - k0x);
            uint dy = (uint)(cj - k0y);
            uint dz = (uint)(ck - k0z);
            float* lv = leafValues;
            if (lv != null && ((dx < 7u) & (dy < 7u) & (dz < 7u)))
            {
                float* v = lv + ((dx << 6) | (dy << 3) | dz);
                float c00 = MathF.FusedMultiplyAdd(uz, v[1] - v[0], v[0]);
                float c01 = MathF.FusedMultiplyAdd(uz, v[9] - v[8], v[8]);
                float c10 = MathF.FusedMultiplyAdd(uz, v[65] - v[64], v[64]);
                float c11 = MathF.FusedMultiplyAdd(uz, v[73] - v[72], v[72]);
                float c0 = MathF.FusedMultiplyAdd(uy, c01 - c00, c00);
                float c1 = MathF.FusedMultiplyAdd(uy, c11 - c10, c10);
                return MathF.FusedMultiplyAdd(ux, c1 - c0, c0);
            }

            return SampleTrilinearExactSlow(grid, ci, cj, ck, ux, uy, uz);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private float SampleTrilinearExactSlow(NanoVDBFloatGrid grid, int ci, int cj, int ck,
                                               float ux, float uy, float uz)
        {
            int lx = ci & 7, ly = cj & 7, lz = ck & 7;
            if ((lx < 7) & (ly < 7) & (lz < 7))
            {
                float* lv = ProbeLeafSlow(grid, ci, cj, ck, out float constVal);
                if (lv == null)
                    return constVal;
                float* v = lv + ((lx << 6) | (ly << 3) | lz);
                float c00 = MathF.FusedMultiplyAdd(uz, v[1] - v[0], v[0]);
                float c01 = MathF.FusedMultiplyAdd(uz, v[9] - v[8], v[8]);
                float c10 = MathF.FusedMultiplyAdd(uz, v[65] - v[64], v[64]);
                float c11 = MathF.FusedMultiplyAdd(uz, v[73] - v[72], v[72]);
                float c0 = MathF.FusedMultiplyAdd(uy, c01 - c00, c00);
                float c1 = MathF.FusedMultiplyAdd(uy, c11 - c10, c10);
                return MathF.FusedMultiplyAdd(ux, c1 - c0, c0);
            }

            int bx = lx == 7 ? 1 : 0;
            int by = ly == 7 ? 1 : 0;
            int bz = lz == 7 ? 1 : 0;
            if (bx + by + bz == 1)
            {
                float* lv0 = ProbeLeaf(grid, ci, cj, ck, out float c0Val);
                float* lv1 = ProbeLeaf(grid, ci + bx, cj + by, ck + bz, out float c1Val);
                if (lv0 == null && lv1 == null)
                {
                    float w = bx != 0 ? ux : (by != 0 ? uy : uz);
                    return MathF.FusedMultiplyAdd(w, c1Val - c0Val, c0Val);
                }

                float v000, v001, v010, v011, v100, v101, v110, v111;
                if (bx != 0)
                {
                    int yz = (ly << 3) | lz;
                    if (lv0 != null)
                    {
                        float* p0 = lv0 + (448 | yz);
                        v000 = p0[0]; v001 = p0[1]; v010 = p0[8]; v011 = p0[9];
                    }
                    else
                    {
                        v000 = v001 = v010 = v011 = c0Val;
                    }
                    if (lv1 != null)
                    {
                        float* p1 = lv1 + yz;
                        v100 = p1[0]; v101 = p1[1]; v110 = p1[8]; v111 = p1[9];
                    }
                    else
                    {
                        v100 = v101 = v110 = v111 = c1Val;
                    }
                }
                else if (by != 0)
                {
                    int xz = (lx << 6) | lz;
                    if (lv0 != null)
                    {
                        float* p0 = lv0 + (xz | 56);
                        v000 = p0[0]; v001 = p0[1]; v100 = p0[64]; v101 = p0[65];
                    }
                    else
                    {
                        v000 = v001 = v100 = v101 = c0Val;
                    }
                    if (lv1 != null)
                    {
                        float* p1 = lv1 + xz;
                        v010 = p1[0]; v011 = p1[1]; v110 = p1[64]; v111 = p1[65];
                    }
                    else
                    {
                        v010 = v011 = v110 = v111 = c1Val;
                    }
                }
                else
                {
                    int xy = (lx << 6) | (ly << 3);
                    if (lv0 != null)
                    {
                        float* p0 = lv0 + (xy | 7);
                        v000 = p0[0]; v010 = p0[8]; v100 = p0[64]; v110 = p0[72];
                    }
                    else
                    {
                        v000 = v010 = v100 = v110 = c0Val;
                    }
                    if (lv1 != null)
                    {
                        float* p1 = lv1 + xy;
                        v001 = p1[0]; v011 = p1[8]; v101 = p1[64]; v111 = p1[72];
                    }
                    else
                    {
                        v001 = v011 = v101 = v111 = c1Val;
                    }
                }

                float c00 = MathF.FusedMultiplyAdd(uz, v001 - v000, v000);
                float c01 = MathF.FusedMultiplyAdd(uz, v011 - v010, v010);
                float c10 = MathF.FusedMultiplyAdd(uz, v101 - v100, v100);
                float c11 = MathF.FusedMultiplyAdd(uz, v111 - v110, v110);
                float c0 = MathF.FusedMultiplyAdd(uy, c01 - c00, c00);
                float c1 = MathF.FusedMultiplyAdd(uy, c11 - c10, c10);
                return MathF.FusedMultiplyAdd(ux, c1 - c0, c0);
            }

            static float lerp(float a, float b, float w) => MathF.FusedMultiplyAdd(w, b - a, a);
            float vz = GetValue(grid, ci, cj, ck);
            float vz1 = GetValue(grid, ci, cj, ck + 1);
            float vy = lerp(vz, vz1, uz);

            vz1 = GetValue(grid, ci, cj + 1, ck + 1);
            vz = GetValue(grid, ci, cj + 1, ck);
            float vy1 = lerp(vz, vz1, uz);

            float vx = lerp(vy, vy1, uy);

            vz = GetValue(grid, ci + 1, cj + 1, ck);
            vz1 = GetValue(grid, ci + 1, cj + 1, ck + 1);
            vy1 = lerp(vz, vz1, uz);

            vz1 = GetValue(grid, ci + 1, cj, ck + 1);
            vz = GetValue(grid, ci + 1, cj, ck);
            vy = lerp(vz, vz1, uz);

            float vx1 = lerp(vy, vy1, uy);
            return lerp(vx, vx1, ux);
        }

#if PBRT_FLOAT_AS_DOUBLE
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        internal double SampleTrilinearExact(NanoVDBFloatGrid grid, double x, double y, double z)
        {
            double fx = Math.Floor(x), fy = Math.Floor(y), fz = Math.Floor(z);
            if (!(Math.Abs(fx) <= 2147483520.0 && Math.Abs(fy) <= 2147483520.0 && Math.Abs(fz) <= 2147483520.0))
                return grid.background;

            double ux = x - fx, uy = y - fy, uz = z - fz;
            int ci = (int)fx, cj = (int)fy, ck = (int)fz;

            uint dx = (uint)(ci - k0x);
            uint dy = (uint)(cj - k0y);
            uint dz = (uint)(ck - k0z);
            float* lv = leafValues;
            if (lv != null && ((dx < 7u) & (dy < 7u) & (dz < 7u)))
            {
                float* v = lv + ((dx << 6) | (dy << 3) | dz);
                double c00 = Math.FusedMultiplyAdd(uz, (double)v[1] - v[0], v[0]);
                double c01 = Math.FusedMultiplyAdd(uz, (double)v[9] - v[8], v[8]);
                double c10 = Math.FusedMultiplyAdd(uz, (double)v[65] - v[64], v[64]);
                double c11 = Math.FusedMultiplyAdd(uz, (double)v[73] - v[72], v[72]);
                double c0 = Math.FusedMultiplyAdd(uy, c01 - c00, c00);
                double c1 = Math.FusedMultiplyAdd(uy, c11 - c10, c10);
                return Math.FusedMultiplyAdd(ux, c1 - c0, c0);
            }

            return SampleTrilinearExactSlow(grid, ci, cj, ck, ux, uy, uz);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private double SampleTrilinearExactSlow(NanoVDBFloatGrid grid, int ci, int cj, int ck,
                                                double ux, double uy, double uz)
        {
            int lx = ci & 7, ly = cj & 7, lz = ck & 7;
            if ((lx < 7) & (ly < 7) & (lz < 7))
            {
                float* lv = ProbeLeafSlow(grid, ci, cj, ck, out float constVal);
                if (lv == null)
                    return constVal;
                float* v = lv + ((lx << 6) | (ly << 3) | lz);
                double c00 = Math.FusedMultiplyAdd(uz, (double)v[1] - v[0], v[0]);
                double c01 = Math.FusedMultiplyAdd(uz, (double)v[9] - v[8], v[8]);
                double c10 = Math.FusedMultiplyAdd(uz, (double)v[65] - v[64], v[64]);
                double c11 = Math.FusedMultiplyAdd(uz, (double)v[73] - v[72], v[72]);
                double c0 = Math.FusedMultiplyAdd(uy, c01 - c00, c00);
                double c1 = Math.FusedMultiplyAdd(uy, c11 - c10, c10);
                return Math.FusedMultiplyAdd(ux, c1 - c0, c0);
            }

            int bx = lx == 7 ? 1 : 0;
            int by = ly == 7 ? 1 : 0;
            int bz = lz == 7 ? 1 : 0;
            if (bx + by + bz == 1)
            {
                float* lv0 = ProbeLeaf(grid, ci, cj, ck, out float c0Val);
                float* lv1 = ProbeLeaf(grid, ci + bx, cj + by, ck + bz, out float c1Val);
                if (lv0 == null && lv1 == null)
                {
                    double w = bx != 0 ? ux : (by != 0 ? uy : uz);
                    return Math.FusedMultiplyAdd(w, (double)c1Val - c0Val, c0Val);
                }

                double v000, v001, v010, v011, v100, v101, v110, v111;
                if (bx != 0)
                {
                    int yz = (ly << 3) | lz;
                    if (lv0 != null)
                    {
                        float* p0 = lv0 + (448 | yz);
                        v000 = p0[0]; v001 = p0[1]; v010 = p0[8]; v011 = p0[9];
                    }
                    else
                        v000 = v001 = v010 = v011 = c0Val;
                    if (lv1 != null)
                    {
                        float* p1 = lv1 + yz;
                        v100 = p1[0]; v101 = p1[1]; v110 = p1[8]; v111 = p1[9];
                    }
                    else
                        v100 = v101 = v110 = v111 = c1Val;
                }
                else if (by != 0)
                {
                    int xz = (lx << 6) | lz;
                    if (lv0 != null)
                    {
                        float* p0 = lv0 + (xz | 56);
                        v000 = p0[0]; v001 = p0[1]; v100 = p0[64]; v101 = p0[65];
                    }
                    else
                        v000 = v001 = v100 = v101 = c0Val;
                    if (lv1 != null)
                    {
                        float* p1 = lv1 + xz;
                        v010 = p1[0]; v011 = p1[1]; v110 = p1[64]; v111 = p1[65];
                    }
                    else
                        v010 = v011 = v110 = v111 = c1Val;
                }
                else
                {
                    int xy = (lx << 6) | (ly << 3);
                    if (lv0 != null)
                    {
                        float* p0 = lv0 + (xy | 7);
                        v000 = p0[0]; v010 = p0[8]; v100 = p0[64]; v110 = p0[72];
                    }
                    else
                        v000 = v010 = v100 = v110 = c0Val;
                    if (lv1 != null)
                    {
                        float* p1 = lv1 + xy;
                        v001 = p1[0]; v011 = p1[8]; v101 = p1[64]; v111 = p1[72];
                    }
                    else
                        v001 = v011 = v101 = v111 = c1Val;
                }

                double c00 = Math.FusedMultiplyAdd(uz, v001 - v000, v000);
                double c01 = Math.FusedMultiplyAdd(uz, v011 - v010, v010);
                double c10 = Math.FusedMultiplyAdd(uz, v101 - v100, v100);
                double c11 = Math.FusedMultiplyAdd(uz, v111 - v110, v110);
                double c0 = Math.FusedMultiplyAdd(uy, c01 - c00, c00);
                double c1 = Math.FusedMultiplyAdd(uy, c11 - c10, c10);
                return Math.FusedMultiplyAdd(ux, c1 - c0, c0);
            }

            static double lerp(double a, double b, double w) => Math.FusedMultiplyAdd(w, b - a, a);
            double vz = GetValue(grid, ci, cj, ck);
            double vz1 = GetValue(grid, ci, cj, ck + 1);
            double vy = lerp(vz, vz1, uz);

            vz1 = GetValue(grid, ci, cj + 1, ck + 1);
            vz = GetValue(grid, ci, cj + 1, ck);
            double vy1 = lerp(vz, vz1, uz);

            double vx = lerp(vy, vy1, uy);

            vz = GetValue(grid, ci + 1, cj + 1, ck);
            vz1 = GetValue(grid, ci + 1, cj + 1, ck + 1);
            vy1 = lerp(vz, vz1, uz);

            vz1 = GetValue(grid, ci + 1, cj, ck + 1);
            vz = GetValue(grid, ci + 1, cj, ck);
            vy = lerp(vz, vz1, uz);

            double vx1 = lerp(vy, vy1, uy);
            return lerp(vx, vx1, ux);
        }
#endif
    }

    // ReadAccessor<float, 0, 1, 2>: caches the last leaf, lower and upper
    // nodes visited (their direct pointers into the POH buffer).
    public sealed class Accessor(NanoVDBFloatGrid grid)
    {
        private NodeCache cache = NodeCache.Empty;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public float GetValue(int i, int j, int k)
        {
            float v = cache.GetValue(grid, i, j, k);
            GC.KeepAlive(grid.data);
            return v;
        }
    }

    // tree().getValue()
    public float GetValue(int i, int j, int k)
    {
        NodeCache cache = NodeCache.Empty;
        float v = cache.GetValue(this, i, j, k);
        GC.KeepAlive(data);
        return v;
    }

    // Per-thread node cache: two inline slots cover single-grid and paired
    // density+temperature media with a single TLS load and zero writes or
    // allocations; extra slots handle scenes with multiple NanoVDB media and
    // recycle slots on eviction. Stores only primitive gridId keys and raw
    // pointers so dead NanoVDBFloatGrid buffers are never retained by TLS.
    private const int ExtraCacheSize = 14;

    private sealed class ThreadCache
    {
        internal NodeCache slot0 = NodeCache.Empty;
        internal NodeCache slot1 = NodeCache.Empty;
        internal NodeCache[]? extra;
        internal int extraCount;
        internal int extraNext;
    }

    [ThreadStatic]
    private static ThreadCache? tlsCache;

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static ThreadCache InitThreadCache() => tlsCache = new ThreadCache();

    [MethodImpl(MethodImplOptions.NoInlining)]
    private ref NodeCache GetOrCreateThreadSlot(ThreadCache cache)
    {
        if (cache.slot0.gridId == 0)
        {
            cache.slot0.Reset(gridId);
            return ref cache.slot0;
        }
        if (cache.slot1.gridId == 0)
        {
            cache.slot1.Reset(gridId);
            return ref cache.slot1;
        }
        NodeCache[] extra = cache.extra ??= new NodeCache[ExtraCacheSize];
        int count = cache.extraCount;
        for (int i = 0; i < count; ++i)
        {
            if (extra[i].gridId == gridId)
            {
                NodeCache hit = extra[i];
                extra[i] = cache.slot1;
                cache.slot1 = cache.slot0;
                cache.slot0 = hit;
                return ref cache.slot0;
            }
        }
        int slot;
        if (count < extra.Length)
        {
            slot = count;
            cache.extraCount = count + 1;
        }
        else
        {
            slot = cache.extraNext;
            cache.extraNext = (slot + 1) % extra.Length;
        }
        extra[slot] = cache.slot1;
        cache.slot1 = cache.slot0;
        cache.slot0.Reset(gridId);
        return ref cache.slot0;
    }

    // SampleFromVoxels<FloatTree, 1, false>()(xyz). (NanoVDB looks up the
    // values through the tree; a cached accessor gives the same values.)
    public float SampleTrilinear((float x, float y, float z) xyz)
    {
        ThreadCache cache = tlsCache ?? InitThreadCache();
        ref NodeCache acc = ref cache.slot0;
        if (acc.gridId != gridId)
        {
            acc = ref cache.slot1;
            if (acc.gridId != gridId)
                acc = ref GetOrCreateThreadSlot(cache);
        }

        float result = acc.SampleTrilinearExact(this, xyz.x, xyz.y, xyz.z);
        GC.KeepAlive(data);
        return result;
    }

#if PBRT_FLOAT_AS_DOUBLE
    public double SampleTrilinear(Point3f xyz)
    {
        ThreadCache cache = tlsCache ?? InitThreadCache();
        ref NodeCache acc = ref cache.slot0;
        if (acc.gridId != gridId)
        {
            acc = ref cache.slot1;
            if (acc.gridId != gridId)
                acc = ref GetOrCreateThreadSlot(cache);
        }

        double result = acc.SampleTrilinearExact(this, xyz.x, xyz.y, xyz.z);
        GC.KeepAlive(data);
        return result;
    }
#endif
}

// High-performance value-type NanoVDB ReadAccessor caching direct POH node
// pointers and LeafData::mValues pointer for register-resident volume tracking.
// Safe to store per tile or per thread; automatically rebinds when passed to
// NanoVDBMedium tracking methods.
public unsafe struct NanoVDBFastAccessor
{
    private NanoVDBFloatGrid? grid;
    private int k0x, k0y, k0z;
    private int k1x, k1y, k1z;
    private int k2x, k2y, k2z;
    private byte* node0, node1, node2;
    private float* leafValues;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public NanoVDBFastAccessor(NanoVDBFloatGrid grid)
    {
        this.grid = grid;
        k0x = int.MaxValue;
        k0y = 0;
        k0z = 0;
        k1x = int.MaxValue;
        k1y = 0;
        k1z = 0;
        k2x = int.MaxValue;
        k2y = 0;
        k2z = 0;
        node0 = null;
        node1 = null;
        node2 = null;
        leafValues = null;
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    public void Reset(NanoVDBFloatGrid grid)
    {
        this.grid = grid;
        k0x = int.MaxValue;
        k0y = 0;
        k0z = 0;
        k1x = int.MaxValue;
        k1y = 0;
        k1z = 0;
        k2x = int.MaxValue;
        k2y = 0;
        k2z = 0;
        node0 = null;
        node1 = null;
        node2 = null;
        leafValues = null;
    }

    internal readonly byte* LeafNodePtr => node0;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal void EnsureBound(NanoVDBFloatGrid target)
    {
        if (!ReferenceEquals(grid, target))
            Reset(target);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public float GetValue(int i, int j, int k)
    {
        uint dx = (uint)(i - k0x);
        uint dy = (uint)(j - k0y);
        uint dz = (uint)(k - k0z);
        float* lv = leafValues;
        if (lv != null && ((dx | dy | dz) < 8u))
        {
            float v = lv[(dx << 6) | (dy << 3) | dz];
            GC.KeepAlive(grid);
            return v;
        }
        return GetValueSlow(i, j, k);
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private float GetValueSlow(int i, int j, int k)
    {
        if (grid is null)
            return 0f;
        float* lv = ProbeLeafSlow(i, j, k, out float constVal);
        float result = lv != null ? lv[((i & 7) << 6) | ((j & 7) << 3) | (k & 7)] : constVal;
        GC.KeepAlive(grid);
        return result;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private float* ProbeLeaf(int i, int j, int k, out float constVal)
    {
        uint dx = (uint)(i - k0x);
        uint dy = (uint)(j - k0y);
        uint dz = (uint)(k - k0z);
        float* lv = leafValues;
        if (lv != null && ((dx | dy | dz) < 8u))
        {
            constVal = 0f;
            return lv;
        }
        return ProbeLeafSlow(i, j, k, out constVal);
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private float* ProbeLeafSlow(int i, int j, int k, out float constVal)
    {
        int l1x = i & ~127, l1y = j & ~127, l1z = k & ~127;
        byte* n1 = node1;
        if (n1 != null && (((l1x ^ k1x) | (l1y ^ k1y) | (l1z ^ k1z)) == 0))
            return ProbeLower(n1, i, j, k, out constVal);

        int l2x = i & ~4095, l2y = j & ~4095, l2z = k & ~4095;
        byte* n2 = node2;
        if (n2 != null && (((l2x ^ k2x) | (l2y ^ k2y) | (l2z ^ k2z)) == 0))
            return ProbeUpper(n2, i, j, k, l1x, l1y, l1z, out constVal);

        n2 = grid!.FindRootChildPtr(i, j, k, out constVal);
        if (n2 == null)
            return null;
        node2 = n2;
        k2x = l2x;
        k2y = l2y;
        k2z = l2z;
        return ProbeUpper(n2, i, j, k, l1x, l1y, l1z, out constVal);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private float* ProbeUpper(byte* upper, int i, int j, int k, int l1x, int l1y, int l1z, out float constVal)
    {
        uint n = NanoVDBFloatGrid.UpperOffset(i, j, k);
        if (!NanoVDBFloatGrid.MaskIsOnPtr(upper + NanoVDBFloatGrid.UpperChildMaskOffset, n))
        {
            constVal = Unsafe.ReadUnaligned<float>(upper + NanoVDBFloatGrid.UpperTableOffset + 8 * n);
            return null;
        }
        byte* lower = upper + Unsafe.ReadUnaligned<long>(upper + NanoVDBFloatGrid.UpperTableOffset + 8 * n);
        node1 = lower;
        k1x = l1x;
        k1y = l1y;
        k1z = l1z;
        return ProbeLower(lower, i, j, k, out constVal);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private float* ProbeLower(byte* lower, int i, int j, int k, out float constVal)
    {
        uint n = NanoVDBFloatGrid.LowerOffset(i, j, k);
        if (!NanoVDBFloatGrid.MaskIsOnPtr(lower + NanoVDBFloatGrid.LowerChildMaskOffset, n))
        {
            constVal = Unsafe.ReadUnaligned<float>(lower + NanoVDBFloatGrid.LowerTableOffset + 8 * n);
            return null;
        }
        byte* leaf = lower + Unsafe.ReadUnaligned<long>(lower + NanoVDBFloatGrid.LowerTableOffset + 8 * n);
        float* lv = (float*)(leaf + NanoVDBFloatGrid.LeafValuesOffset);
        node0 = leaf;
        leafValues = lv;
        k0x = i & ~7;
        k0y = j & ~7;
        k0z = k & ~7;
        constVal = 0f;
        return lv;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float TrilinearLeaf(float* v, float ux, float uy, float uz)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> va, vb;
        if (Sse.IsSupported)
        {
            // Each Z-adjacent pair is contiguous in memory: (v[0],v[1]), (v[8],v[9]), (v[64],v[65]), (v[72],v[73]).
            Vector128<float> p0 = Vector128.Create(Vector64.Load(v), Vector64.Load(v + 8));
            Vector128<float> p1 = Vector128.Create(Vector64.Load(v + 64), Vector64.Load(v + 72));
            va = Sse.Shuffle(p0, p1, 0b10_00_10_00);
            vb = Sse.Shuffle(p0, p1, 0b11_01_11_01);
        }
        else
        {
            va = Vector128.Create(v[0], v[8], v[64], v[72]);
            vb = Vector128.Create(v[1], v[9], v[65], v[73]);
        }
        Vector128<float> c = Vector128.FusedMultiplyAdd(Vector128.Create(uz), vb - va, va);
        float c00 = c.GetElement(0), c01 = c.GetElement(1);
        float c10 = c.GetElement(2), c11 = c.GetElement(3);
#else
        float v000 = v[0], v001 = v[1];
        float v010 = v[8], v011 = v[9];
        float v100 = v[64], v101 = v[65];
        float v110 = v[72], v111 = v[73];
        float c00 = MathF.FusedMultiplyAdd(uz, v001 - v000, v000);
        float c01 = MathF.FusedMultiplyAdd(uz, v011 - v010, v010);
        float c10 = MathF.FusedMultiplyAdd(uz, v101 - v100, v100);
        float c11 = MathF.FusedMultiplyAdd(uz, v111 - v110, v110);
#endif
        float c0 = MathF.FusedMultiplyAdd(uy, c01 - c00, c00);
        float c1 = MathF.FusedMultiplyAdd(uy, c11 - c10, c10);
        return MathF.FusedMultiplyAdd(ux, c1 - c0, c0);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float Trilinear8(float v000, float v001, float v010, float v011,
                                    float v100, float v101, float v110, float v111,
                                    float ux, float uy, float uz)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> va = Vector128.Create(v000, v010, v100, v110);
        Vector128<float> vb = Vector128.Create(v001, v011, v101, v111);
        Vector128<float> c = Vector128.FusedMultiplyAdd(Vector128.Create(uz), vb - va, va);
        float c00 = c.GetElement(0), c01 = c.GetElement(1);
        float c10 = c.GetElement(2), c11 = c.GetElement(3);
#else
        float c00 = MathF.FusedMultiplyAdd(uz, v001 - v000, v000);
        float c01 = MathF.FusedMultiplyAdd(uz, v011 - v010, v010);
        float c10 = MathF.FusedMultiplyAdd(uz, v101 - v100, v100);
        float c11 = MathF.FusedMultiplyAdd(uz, v111 - v110, v110);
#endif
        float c0 = MathF.FusedMultiplyAdd(uy, c01 - c00, c00);
        float c1 = MathF.FusedMultiplyAdd(uy, c11 - c10, c10);
        return MathF.FusedMultiplyAdd(ux, c1 - c0, c0);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float SampleTrilinearFast(Point3f pIndex)
    {
#if PBRT_FLOAT_AS_DOUBLE
        double res = SampleTrilinearFastNoKeepAlive(pIndex.x, pIndex.y, pIndex.z);
        GC.KeepAlive(grid);
        return res;
#else
        return SampleTrilinearFast((float)pIndex.x, (float)pIndex.y, (float)pIndex.z);
#endif
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public float SampleTrilinearFast(float x, float y, float z)
    {
        float res = SampleTrilinearFastNoKeepAlive(x, y, z);
        GC.KeepAlive(grid);
        return res;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private float GetValueNoKeepAlive(int i, int j, int k)
    {
        uint dx = (uint)(i - k0x);
        uint dy = (uint)(j - k0y);
        uint dz = (uint)(k - k0z);
        float* lv = leafValues;
        if (lv != null && ((dx | dy | dz) < 8u))
            return lv[(dx << 6) | (dy << 3) | dz];
        float* lvSlow = ProbeLeafSlow(i, j, k, out float constVal);
        return lvSlow != null ? lvSlow[((i & 7) << 6) | ((j & 7) << 3) | (k & 7)] : constVal;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private float* ProbeNeighborLeafNoEvict(int i, int j, int k, out float constVal)
    {
        byte* n1 = node1;
        if (n1 != null && ((((i & ~127) ^ k1x) | ((j & ~127) ^ k1y) | ((k & ~127) ^ k1z)) == 0))
        {
            uint n = NanoVDBFloatGrid.LowerOffset(i, j, k);
            if (!NanoVDBFloatGrid.MaskIsOnPtr(n1 + NanoVDBFloatGrid.LowerChildMaskOffset, n))
            {
                constVal = Unsafe.ReadUnaligned<float>(n1 + NanoVDBFloatGrid.LowerTableOffset + 8 * n);
                return null;
            }
            byte* leaf = n1 + Unsafe.ReadUnaligned<long>(n1 + NanoVDBFloatGrid.LowerTableOffset + 8 * n);
            constVal = 0f;
            return (float*)(leaf + NanoVDBFloatGrid.LeafValuesOffset);
        }
        return ProbeLeafSlow(i, j, k, out constVal);
    }

    // Caller must hoist GC.KeepAlive(grid) outside the stepping loop!
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal float SampleTrilinearFastNoKeepAlive(float x, float y, float z) =>
        SampleTrilinearFastNoKeepAlive(Vector128.Create(x, y, z, 0f));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal float SampleTrilinearFastNoKeepAlive(Vector128<float> vxyz)
    {
        Vector128<float> vf = Vector128.Floor(vxyz);
        if (!Vector128.LessThanOrEqualAll(Vector128.Abs(vf), Vector128.Create(2147483520f)))
            return grid is not null ? grid.background : 0f;

        Vector128<float> vu = vxyz - vf;
        Vector128<int> vi = Vector128.ConvertToInt32(vf);
        int ci = vi.GetElement(0), cj = vi.GetElement(1), ck = vi.GetElement(2);
        float ux = vu.GetElement(0), uy = vu.GetElement(1), uz = vu.GetElement(2);

        // Single combined same-leaf + strictly-interior check:
        // Since k0x/y/z are multiples of 8 when leafValues != null,
        // (uint)(ci - k0x) < 7 holds iff ci and ci+1 are both in [k0x..k0x+7].
        uint dx = (uint)(ci - k0x);
        uint dy = (uint)(cj - k0y);
        uint dz = (uint)(ck - k0z);
        float* lv = leafValues;
        if (lv != null && ((dx < 7u) & (dy < 7u) & (dz < 7u)))
            return TrilinearLeaf(lv + ((dx << 6) | (dy << 3) | dz), ux, uy, uz);

        return SampleTrilinearSlowNoKeepAlive(ci, cj, ck, ux, uy, uz);
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private float SampleTrilinearSlowNoKeepAlive(int ci, int cj, int ck, float ux, float uy, float uz)
    {
        if (grid is null)
            return 0f;

        int lx = ci & 7, ly = cj & 7, lz = ck & 7;
        if ((lx < 7) & (ly < 7) & (lz < 7))
        {
            float* lv = ProbeLeafSlow(ci, cj, ck, out float constVal);
            if (lv == null)
                return constVal;
            return TrilinearLeaf(lv + ((lx << 6) | (ly << 3) | lz), ux, uy, uz);
        }

        int bx = lx == 7 ? 1 : 0;
        int by = ly == 7 ? 1 : 0;
        int bz = lz == 7 ? 1 : 0;
        if (bx + by + bz == 1)
        {
            float* lv0 = ProbeLeaf(ci, cj, ck, out float c0Val);
            float* lv1 = ProbeNeighborLeafNoEvict(ci + bx, cj + by, ck + bz, out float c1Val);
            if (lv0 == null && lv1 == null)
            {
                float w = bx != 0 ? ux : (by != 0 ? uy : uz);
                return MathF.FusedMultiplyAdd(w, c1Val - c0Val, c0Val);
            }

            float v000, v001, v010, v011, v100, v101, v110, v111;
            if (bx != 0)
            {
                int yz = (ly << 3) | lz;
                if (lv0 != null)
                {
                    float* p0 = lv0 + (448 | yz);
                    v000 = p0[0]; v001 = p0[1]; v010 = p0[8]; v011 = p0[9];
                }
                else
                {
                    v000 = v001 = v010 = v011 = c0Val;
                }
                if (lv1 != null)
                {
                    float* p1 = lv1 + yz;
                    v100 = p1[0]; v101 = p1[1]; v110 = p1[8]; v111 = p1[9];
                }
                else
                {
                    v100 = v101 = v110 = v111 = c1Val;
                }
            }
            else if (by != 0)
            {
                int xz = (lx << 6) | lz;
                if (lv0 != null)
                {
                    float* p0 = lv0 + (xz | 56);
                    v000 = p0[0]; v001 = p0[1]; v100 = p0[64]; v101 = p0[65];
                }
                else
                {
                    v000 = v001 = v100 = v101 = c0Val;
                }
                if (lv1 != null)
                {
                    float* p1 = lv1 + xz;
                    v010 = p1[0]; v011 = p1[1]; v110 = p1[64]; v111 = p1[65];
                }
                else
                {
                    v010 = v011 = v110 = v111 = c1Val;
                }
            }
            else
            {
                int xy = (lx << 6) | (ly << 3);
                if (lv0 != null)
                {
                    float* p0 = lv0 + (xy | 7);
                    v000 = p0[0]; v010 = p0[8]; v100 = p0[64]; v110 = p0[72];
                }
                else
                {
                    v000 = v010 = v100 = v110 = c0Val;
                }
                if (lv1 != null)
                {
                    float* p1 = lv1 + xy;
                    v001 = p1[0]; v011 = p1[8]; v101 = p1[64]; v111 = p1[72];
                }
                else
                {
                    v001 = v011 = v101 = v111 = c1Val;
                }
            }

            return Trilinear8(v000, v001, v010, v011, v100, v101, v110, v111, ux, uy, uz);
        }

        // 2-axis / 3-axis corner fallback (~4.3% of lookups)
        static float fmaLerp(float a, float b, float w) => MathF.FusedMultiplyAdd(w, b - a, a);
        float vz = GetValueNoKeepAlive(ci, cj, ck);
        float vz1 = GetValueNoKeepAlive(ci, cj, ck + 1);
        float vy = fmaLerp(vz, vz1, uz);

        vz1 = GetValueNoKeepAlive(ci, cj + 1, ck + 1);
        vz = GetValueNoKeepAlive(ci, cj + 1, ck);
        float vy1 = fmaLerp(vz, vz1, uz);

        float vx = fmaLerp(vy, vy1, uy);

        vz = GetValueNoKeepAlive(ci + 1, cj + 1, ck);
        vz1 = GetValueNoKeepAlive(ci + 1, cj + 1, ck + 1);
        vy1 = fmaLerp(vz, vz1, uz);

        vz1 = GetValueNoKeepAlive(ci + 1, cj, ck + 1);
        vz = GetValueNoKeepAlive(ci + 1, cj, ck);
        vy = fmaLerp(vz, vz1, uz);

        float vx1 = fmaLerp(vy, vy1, uy);
        return fmaLerp(vx, vx1, ux);
    }

#if PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static double TrilinearLeaf(float* v, double ux, double uy, double uz)
    {
        double c00 = Math.FusedMultiplyAdd(uz, (double)v[1] - v[0], v[0]);
        double c01 = Math.FusedMultiplyAdd(uz, (double)v[9] - v[8], v[8]);
        double c10 = Math.FusedMultiplyAdd(uz, (double)v[65] - v[64], v[64]);
        double c11 = Math.FusedMultiplyAdd(uz, (double)v[73] - v[72], v[72]);
        double c0 = Math.FusedMultiplyAdd(uy, c01 - c00, c00);
        double c1 = Math.FusedMultiplyAdd(uy, c11 - c10, c10);
        return Math.FusedMultiplyAdd(ux, c1 - c0, c0);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static double Trilinear8(double v000, double v001, double v010, double v011,
                                     double v100, double v101, double v110, double v111,
                                     double ux, double uy, double uz)
    {
        double c00 = Math.FusedMultiplyAdd(uz, v001 - v000, v000);
        double c01 = Math.FusedMultiplyAdd(uz, v011 - v010, v010);
        double c10 = Math.FusedMultiplyAdd(uz, v101 - v100, v100);
        double c11 = Math.FusedMultiplyAdd(uz, v111 - v110, v110);
        double c0 = Math.FusedMultiplyAdd(uy, c01 - c00, c00);
        double c1 = Math.FusedMultiplyAdd(uy, c11 - c10, c10);
        return Math.FusedMultiplyAdd(ux, c1 - c0, c0);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal double SampleTrilinearFastNoKeepAlive(double x, double y, double z)
    {
        double fx = Math.Floor(x), fy = Math.Floor(y), fz = Math.Floor(z);
        if (!(Math.Abs(fx) <= 2147483520.0 && Math.Abs(fy) <= 2147483520.0 && Math.Abs(fz) <= 2147483520.0))
            return grid is not null ? grid.background : 0.0;

        double ux = x - fx, uy = y - fy, uz = z - fz;
        int ci = (int)fx, cj = (int)fy, ck = (int)fz;

        uint dx = (uint)(ci - k0x);
        uint dy = (uint)(cj - k0y);
        uint dz = (uint)(ck - k0z);
        float* lv = leafValues;
        if (lv != null && ((dx < 7u) & (dy < 7u) & (dz < 7u)))
            return TrilinearLeaf(lv + ((dx << 6) | (dy << 3) | dz), ux, uy, uz);

        return SampleTrilinearSlowNoKeepAlive(ci, cj, ck, ux, uy, uz);
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private double SampleTrilinearSlowNoKeepAlive(int ci, int cj, int ck, double ux, double uy, double uz)
    {
        if (grid is null)
            return 0.0;

        int lx = ci & 7, ly = cj & 7, lz = ck & 7;
        if ((lx < 7) & (ly < 7) & (lz < 7))
        {
            float* lv = ProbeLeafSlow(ci, cj, ck, out float constVal);
            if (lv == null)
                return constVal;
            return TrilinearLeaf(lv + ((lx << 6) | (ly << 3) | lz), ux, uy, uz);
        }

        int bx = lx == 7 ? 1 : 0;
        int by = ly == 7 ? 1 : 0;
        int bz = lz == 7 ? 1 : 0;
        if (bx + by + bz == 1)
        {
            float* lv0 = ProbeLeaf(ci, cj, ck, out float c0Val);
            float* lv1 = ProbeNeighborLeafNoEvict(ci + bx, cj + by, ck + bz, out float c1Val);
            if (lv0 == null && lv1 == null)
            {
                double w = bx != 0 ? ux : (by != 0 ? uy : uz);
                return Math.FusedMultiplyAdd(w, (double)c1Val - c0Val, c0Val);
            }

            double v000, v001, v010, v011, v100, v101, v110, v111;
            if (bx != 0)
            {
                int yz = (ly << 3) | lz;
                if (lv0 != null)
                {
                    float* p0 = lv0 + (448 | yz);
                    v000 = p0[0]; v001 = p0[1]; v010 = p0[8]; v011 = p0[9];
                }
                else
                    v000 = v001 = v010 = v011 = c0Val;
                if (lv1 != null)
                {
                    float* p1 = lv1 + yz;
                    v100 = p1[0]; v101 = p1[1]; v110 = p1[8]; v111 = p1[9];
                }
                else
                    v100 = v101 = v110 = v111 = c1Val;
            }
            else if (by != 0)
            {
                int xz = (lx << 6) | lz;
                if (lv0 != null)
                {
                    float* p0 = lv0 + (xz | 56);
                    v000 = p0[0]; v001 = p0[1]; v100 = p0[64]; v101 = p0[65];
                }
                else
                    v000 = v001 = v100 = v101 = c0Val;
                if (lv1 != null)
                {
                    float* p1 = lv1 + xz;
                    v010 = p1[0]; v011 = p1[1]; v110 = p1[64]; v111 = p1[65];
                }
                else
                    v010 = v011 = v110 = v111 = c1Val;
            }
            else
            {
                int xy = (lx << 6) | (ly << 3);
                if (lv0 != null)
                {
                    float* p0 = lv0 + (xy | 7);
                    v000 = p0[0]; v010 = p0[8]; v100 = p0[64]; v110 = p0[72];
                }
                else
                    v000 = v010 = v100 = v110 = c0Val;
                if (lv1 != null)
                {
                    float* p1 = lv1 + xy;
                    v001 = p1[0]; v011 = p1[8]; v101 = p1[64]; v111 = p1[72];
                }
                else
                    v001 = v011 = v101 = v111 = c1Val;
            }

            return Trilinear8(v000, v001, v010, v011, v100, v101, v110, v111, ux, uy, uz);
        }

        static double fmaLerp(double a, double b, double w) => Math.FusedMultiplyAdd(w, b - a, a);
        double vz = GetValueNoKeepAlive(ci, cj, ck);
        double vz1 = GetValueNoKeepAlive(ci, cj, ck + 1);
        double vy = fmaLerp(vz, vz1, uz);

        vz1 = GetValueNoKeepAlive(ci, cj + 1, ck + 1);
        vz = GetValueNoKeepAlive(ci, cj + 1, ck);
        double vy1 = fmaLerp(vz, vz1, uz);

        double vx = fmaLerp(vy, vy1, uy);

        vz = GetValueNoKeepAlive(ci + 1, cj + 1, ck);
        vz1 = GetValueNoKeepAlive(ci + 1, cj + 1, ck + 1);
        vy1 = fmaLerp(vz, vz1, uz);

        vz1 = GetValueNoKeepAlive(ci + 1, cj, ck + 1);
        vz = GetValueNoKeepAlive(ci + 1, cj, ck);
        vy = fmaLerp(vz, vz1, uz);

        double vx1 = fmaLerp(vy, vy1, uy);
        return fmaLerp(vx, vx1, ux);
    }
#endif
}
