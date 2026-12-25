// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/mesh.h and mesh.cpp
//
// The meshes' vertex data are shared arrays from the buffer caches (pbrt's
// pointers); data a mesh doesn't have is null. PLY files are read and
// written with Ply.cs (pbrt uses RPly).

using System.Numerics;
using System.Runtime.InteropServices;

namespace Pbrt;

// TriangleMesh Definition
public sealed class TriangleMesh
{
    private static readonly StatRatio nTris = new("Geometry/Triangles per mesh");
    private static readonly StatMemoryCounter triangleBytes = new("Memory/Triangles");

    // Bypass BufferCache above 64 MiB: avoids OverflowException in BufferCache's
    // MemoryMarshal.AsBytes (>2 GiB) and avoids single-threaded hashing/copying of
    // multi-gigabyte unique displaced meshes.
    internal const long BufferCacheMaxBytes = 64L * 1024 * 1024;

    // TriangleMesh Public Members
    public readonly int nTriangles, nVertices;
    public readonly int[] vertexIndices;
    public readonly Point3f[] p;
    public readonly Normal3f[]? n;
    public readonly Vector3f[]? s;
    public readonly Point2f[]? uv;
    public readonly int[]? faceIndices;
    public readonly bool reverseOrientation, transformSwapsHandedness;

    // A render-only view for a packed BVH batch. Do not mutate an array (or
    // a mesh) still reachable by an area light, another BVH or a caller.
    internal TriangleMesh(TriangleMesh source)
    {
        nTriangles = source.nTriangles;
        nVertices = source.nVertices;
        vertexIndices = source.vertexIndices;
        p = [];
        n = source.n;
        s = source.s;
        uv = source.uv;
        faceIndices = source.faceIndices;
        reverseOrientation = source.reverseOrientation;
        transformSwapsHandedness = source.transformSwapsHandedness;
    }

    // TriangleMesh Public Methods
    public TriangleMesh(Transform renderFromObject, bool reverseOrientation, IReadOnlyList<int> indices,
                        IReadOnlyList<Point3f> p, IReadOnlyList<Vector3f>? s, IReadOnlyList<Normal3f>? n,
                        IReadOnlyList<Point2f>? uv, IReadOnlyList<int>? faceIndices)
    {
        nTriangles = indices.Count / 3;
        nVertices = p.Count;
        CHECK_EQ(indices.Count % 3, 0);
        nTris.Denom();
        nTris.Num(nTriangles);
        // (sizeof(TriangleMesh) in pbrt)
        triangleBytes.Add(64);
        // Initialize mesh _vertexIndices_
        vertexIndices = UseBufferCache<int>(indices.Count)
            ? BufferCaches.intBufferCache.LookupOrAdd(AsSpanOrCopy(indices))
            : ToArray(indices);

        // Transform mesh vertices to rendering space and initialize mesh _p_
        Point3f[] pt = TransformPoints(renderFromObject, p);
        this.p = UseBufferCache<Point3f>(pt.Length)
            ? BufferCaches.point3BufferCache.LookupOrAdopt(pt)
            : pt;

        // Remainder of _TriangleMesh_ constructor
        this.reverseOrientation = reverseOrientation;
        transformSwapsHandedness = renderFromObject.SwapsHandedness();

        if (uv != null && uv.Count > 0)
        {
            CHECK_EQ(nVertices, uv.Count);
            this.uv = UseBufferCache<Point2f>(uv.Count)
                ? BufferCaches.point2BufferCache.LookupOrAdd(AsSpanOrCopy(uv))
                : ToArray(uv);
        }
        if (n != null && n.Count > 0)
        {
            CHECK_EQ(nVertices, n.Count);
            Normal3f[] nn = TransformNormals(renderFromObject, reverseOrientation, n);
            this.n = UseBufferCache<Normal3f>(nn.Length)
                ? BufferCaches.normal3BufferCache.LookupOrAdopt(nn)
                : nn;
        }
        if (s != null && s.Count > 0)
        {
            CHECK_EQ(nVertices, s.Count);
            Vector3f[] ss = TransformVectors(renderFromObject, s);
            this.s = UseBufferCache<Vector3f>(ss.Length)
                ? BufferCaches.vector3BufferCache.LookupOrAdopt(ss)
                : ss;
        }

        if (faceIndices != null && faceIndices.Count > 0)
        {
            CHECK_EQ(nTriangles, faceIndices.Count);
            this.faceIndices = UseBufferCache<int>(faceIndices.Count)
                ? BufferCaches.intBufferCache.LookupOrAdd(AsSpanOrCopy(faceIndices))
                : ToArray(faceIndices);
        }
    }

    private unsafe TriangleMesh(
        Transform renderFromObject, bool reverseOrientation,
        int[] indices, Point3f[] p, Vector3f[]? s, Normal3f[]? n,
        Point2f[]? uv, int[]? faceIndices, bool owned, bool normalizeNormalsFirst = false)
    {
        _ = owned;
        nTriangles = indices.Length / 3;
        nVertices = p.Length;
        CHECK_EQ(indices.Length % 3, 0);
        nTris.Denom();
        nTris.Num(nTriangles);
        // (sizeof(TriangleMesh) in pbrt)
        triangleBytes.Add(64);

        vertexIndices = UseBufferCache<int>(indices.Length)
            ? BufferCaches.intBufferCache.LookupOrAdopt(indices)
            : indices;

        bool isIdentity = renderFromObject.IsIdentity();
        bool fusedDone = false;
        if (normalizeNormalsFirst && n != null && n.Length == p.Length && p.Length > 0)
        {
            fixed (Point3f* pPtr = p)
            fixed (Normal3f* nPtr = n)
                NormalizeAndTransformDisplacedRaw(renderFromObject, reverseOrientation, isIdentity, pPtr, nPtr, p.Length);
            fusedDone = true;
        }
        else if (!isIdentity && p.Length > 0)
        {
            fixed (Point3f* pPtr = p)
                TransformPointsRaw(renderFromObject, pPtr, pPtr, p.Length);
        }
        this.p = UseBufferCache<Point3f>(p.Length)
            ? BufferCaches.point3BufferCache.LookupOrAdopt(p)
            : p;

        this.reverseOrientation = reverseOrientation;
        transformSwapsHandedness = renderFromObject.SwapsHandedness();

        if (uv != null && uv.Length > 0)
        {
            CHECK_EQ(nVertices, uv.Length);
            this.uv = UseBufferCache<Point2f>(uv.Length)
                ? BufferCaches.point2BufferCache.LookupOrAdopt(uv)
                : uv;
        }
        if (n != null && n.Length > 0)
        {
            CHECK_EQ(nVertices, n.Length);
            if (!fusedDone && (!isIdentity || reverseOrientation))
            {
                fixed (Normal3f* nPtr = n)
                    TransformNormalsRaw(renderFromObject, reverseOrientation, nPtr, nPtr, n.Length);
            }
            this.n = UseBufferCache<Normal3f>(n.Length)
                ? BufferCaches.normal3BufferCache.LookupOrAdopt(n)
                : n;
        }
        if (s != null && s.Length > 0)
        {
            CHECK_EQ(nVertices, s.Length);
            if (!isIdentity)
            {
                fixed (Vector3f* sPtr = s)
                    TransformVectorsRaw(renderFromObject, sPtr, sPtr, s.Length);
            }
            this.s = UseBufferCache<Vector3f>(s.Length)
                ? BufferCaches.vector3BufferCache.LookupOrAdopt(s)
                : s;
        }
        if (faceIndices != null && faceIndices.Length > 0)
        {
            CHECK_EQ(nTriangles, faceIndices.Length);
            this.faceIndices = UseBufferCache<int>(faceIndices.Length)
                ? BufferCaches.intBufferCache.LookupOrAdopt(faceIndices)
                : faceIndices;
        }
    }

    internal static TriangleMesh CreateFromOwnedArrays(
        Transform renderFromObject, bool reverseOrientation,
        int[] indices, Point3f[] p, Vector3f[]? s, Normal3f[]? n,
        Point2f[]? uv, int[]? faceIndices) =>
        new(renderFromObject, reverseOrientation, indices, p, s, n, uv, faceIndices, owned: true);

    internal static TriangleMesh CreateFromDisplacedOwnedArrays(
        Transform renderFromObject, bool reverseOrientation,
        int[] indices, Point3f[] p, Normal3f[] n,
        Point2f[] uv, int[]? faceIndices) =>
        new(renderFromObject, reverseOrientation, indices, p, null, n, uv, faceIndices,
            owned: true, normalizeNormalsFirst: true);

    internal static unsafe bool UseBufferCache<T>(int count) where T : unmanaged =>
        (long)count * sizeof(T) <= BufferCacheMaxBytes;

    internal static bool CanParallelize(int count, int threshold = 4096) =>
        count >= threshold && ParallelJob.threadPool != null && RunningThreads() > 1;

    internal static ReadOnlySpan<T> AsSpanOrCopy<T>(IReadOnlyList<T> list) where T : unmanaged =>
        list switch
        {
            T[] arr => arr,
            List<T> l => CollectionsMarshal.AsSpan(l),
            _ => ToArray(list),
        };

    internal static unsafe T[] ToArray<T>(IReadOnlyList<T> list) where T : unmanaged
    {
        int count = list.Count;
        if (count == 0)
            return [];
        if (list is T[] arr)
            return CopySpan(arr);
        if (list is List<T> l)
            return CopySpan(CollectionsMarshal.AsSpan(l));
        T[] a = GC.AllocateUninitializedArray<T>(count);
        for (int i = 0; i < count; ++i)
            a[i] = list[i];
        return a;
    }

    private static unsafe T[] CopySpan<T>(ReadOnlySpan<T> src) where T : unmanaged
    {
        T[] dst = GC.AllocateUninitializedArray<T>(src.Length);
        long bytes = (long)src.Length * sizeof(T);
        fixed (T* pSrc = src)
        fixed (T* pDst = dst)
            Buffer.MemoryCopy(pSrc, pDst, bytes, bytes);
        return dst;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static unsafe Point3f[] TransformPoints(Transform renderFromObject, IReadOnlyList<Point3f> src)
    {
        int count = src.Count;
        if (count == 0)
            return [];
        Point3f[] dst = GC.AllocateUninitializedArray<Point3f>(count);
        if (src is Point3f[] arr)
        {
            fixed (Point3f* pSrc = arr)
            fixed (Point3f* pDst = dst)
                TransformPointsRaw(renderFromObject, pSrc, pDst, count);
        }
        else if (src is List<Point3f> list)
        {
            fixed (Point3f* pSrc = CollectionsMarshal.AsSpan(list))
            fixed (Point3f* pDst = dst)
                TransformPointsRaw(renderFromObject, pSrc, pDst, count);
        }
        else
        {
            for (int i = 0; i < count; ++i)
                dst[i] = renderFromObject.Apply(src[i]);
        }
        return dst;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void TransformPointsChunk(Transform renderFromObject, Point3f* s, Point3f* d, nint start, nint end)
    {
        for (nint i = start; i < end; ++i)
            d[i] = renderFromObject.Apply(s[i]);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void TransformPointsRaw(Transform renderFromObject, Point3f* pSrc, Point3f* pDst, int count)
    {
        if (CanParallelize(count))
        {
            nint srcAddr = (nint)pSrc, dstAddr = (nint)pDst;
            ParallelFor(0, count, (long start, long end) =>
                TransformPointsChunk(renderFromObject, (Point3f*)srcAddr, (Point3f*)dstAddr, (nint)start, (nint)end));
        }
        else
        {
            TransformPointsChunk(renderFromObject, pSrc, pDst, 0, count);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void NormalizeAndTransformChunk(
        Transform renderFromObject, bool reverseOrientation, bool isIdentity,
        Point3f* p, Normal3f* n, nint start, nint end)
    {
        if (isIdentity)
        {
            if (reverseOrientation)
            {
                for (nint i = start; i < end; ++i)
                {
                    Normal3f ni = n[i];
                    Float l2 = LengthSquared(ni);
                    if (l2 > 0)
                    {
                        Float negInvLen = -(Float)1 / FMath.Sqrt(l2);
                        n[i] = new Normal3f(ni.x * negInvLen, ni.y * negInvLen, ni.z * negInvLen);
                    }
                }
            }
            else
            {
                for (nint i = start; i < end; ++i)
                {
                    Normal3f ni = n[i];
                    Float l2 = LengthSquared(ni);
                    if (l2 > 0)
                    {
                        Float invLen = (Float)1 / FMath.Sqrt(l2);
                        n[i] = new Normal3f(ni.x * invLen, ni.y * invLen, ni.z * invLen);
                    }
                }
            }
        }
        else if (reverseOrientation)
        {
            for (nint i = start; i < end; ++i)
            {
                p[i] = renderFromObject.Apply(p[i]);
                Normal3f ni = n[i];
                Float l2 = LengthSquared(ni);
                if (l2 > 0)
                {
                    Float invLen = (Float)1 / FMath.Sqrt(l2);
                    ni = new Normal3f(ni.x * invLen, ni.y * invLen, ni.z * invLen);
                }
                n[i] = -renderFromObject.Apply(ni);
            }
        }
        else
        {
            for (nint i = start; i < end; ++i)
            {
                p[i] = renderFromObject.Apply(p[i]);
                Normal3f ni = n[i];
                Float l2 = LengthSquared(ni);
                if (l2 > 0)
                {
                    Float invLen = (Float)1 / FMath.Sqrt(l2);
                    ni = new Normal3f(ni.x * invLen, ni.y * invLen, ni.z * invLen);
                }
                n[i] = renderFromObject.Apply(ni);
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void NormalizeAndTransformDisplacedRaw(
        Transform renderFromObject, bool reverseOrientation, bool isIdentity,
        Point3f* pPtr, Normal3f* nPtr, int count)
    {
        if (CanParallelize(count))
        {
            nint pAddr = (nint)pPtr, nAddr = (nint)nPtr;
            ParallelFor(0, count, (long start, long end) =>
                NormalizeAndTransformChunk(renderFromObject, reverseOrientation, isIdentity,
                                           (Point3f*)pAddr, (Normal3f*)nAddr, (nint)start, (nint)end));
        }
        else
        {
            NormalizeAndTransformChunk(renderFromObject, reverseOrientation, isIdentity, pPtr, nPtr, 0, count);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static unsafe Normal3f[] TransformNormals(Transform renderFromObject, bool reverseOrientation,
                                                       IReadOnlyList<Normal3f> src)
    {
        int count = src.Count;
        if (count == 0)
            return [];
        Normal3f[] dst = GC.AllocateUninitializedArray<Normal3f>(count);
        if (src is Normal3f[] arr)
        {
            fixed (Normal3f* pSrc = arr)
            fixed (Normal3f* pDst = dst)
                TransformNormalsRaw(renderFromObject, reverseOrientation, pSrc, pDst, count);
        }
        else if (src is List<Normal3f> list)
        {
            fixed (Normal3f* pSrc = CollectionsMarshal.AsSpan(list))
            fixed (Normal3f* pDst = dst)
                TransformNormalsRaw(renderFromObject, reverseOrientation, pSrc, pDst, count);
        }
        else
        {
            for (int i = 0; i < count; ++i)
            {
                Normal3f nn = renderFromObject.Apply(src[i]);
                dst[i] = reverseOrientation ? -nn : nn;
            }
        }
        return dst;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void TransformNormalsChunk(Transform renderFromObject, bool reverseOrientation,
                                                     Normal3f* s, Normal3f* d, nint start, nint end)
    {
        if (reverseOrientation)
        {
            for (nint i = start; i < end; ++i)
                d[i] = -renderFromObject.Apply(s[i]);
        }
        else
        {
            for (nint i = start; i < end; ++i)
                d[i] = renderFromObject.Apply(s[i]);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void TransformNormalsRaw(Transform renderFromObject, bool reverseOrientation,
                                                   Normal3f* pSrc, Normal3f* pDst, int count)
    {
        if (CanParallelize(count))
        {
            nint srcAddr = (nint)pSrc, dstAddr = (nint)pDst;
            ParallelFor(0, count, (long start, long end) =>
                TransformNormalsChunk(renderFromObject, reverseOrientation,
                                      (Normal3f*)srcAddr, (Normal3f*)dstAddr, (nint)start, (nint)end));
        }
        else
        {
            TransformNormalsChunk(renderFromObject, reverseOrientation, pSrc, pDst, 0, count);
        }
    }

    internal static unsafe Vector3f[] TransformVectors(Transform renderFromObject, IReadOnlyList<Vector3f> src)
    {
        int count = src.Count;
        if (count == 0)
            return [];
        Vector3f[] dst = GC.AllocateUninitializedArray<Vector3f>(count);
        if (src is Vector3f[] arr)
        {
            fixed (Vector3f* pSrc = arr)
            fixed (Vector3f* pDst = dst)
                TransformVectorsRaw(renderFromObject, pSrc, pDst, count);
        }
        else if (src is List<Vector3f> list)
        {
            fixed (Vector3f* pSrc = CollectionsMarshal.AsSpan(list))
            fixed (Vector3f* pDst = dst)
                TransformVectorsRaw(renderFromObject, pSrc, pDst, count);
        }
        else
        {
            for (int i = 0; i < count; ++i)
                dst[i] = renderFromObject.Apply(src[i]);
        }
        return dst;
    }

    private static unsafe void TransformVectorsRaw(Transform renderFromObject, Vector3f* pSrc, Vector3f* pDst, int count)
    {
        if (CanParallelize(count))
        {
            nint srcAddr = (nint)pSrc, dstAddr = (nint)pDst;
            ParallelFor(0, count, (long start, long end) =>
            {
                Vector3f* s = (Vector3f*)srcAddr, d = (Vector3f*)dstAddr;
                for (nint i = (nint)start, e = (nint)end; i < e; ++i)
                    d[i] = renderFromObject.Apply(s[i]);
            });
        }
        else
        {
            for (nint i = 0; i < count; ++i)
                pDst[i] = renderFromObject.Apply(pSrc[i]);
        }
    }

    internal static string Format<T>(T[]? a) => a == null ? "(nullptr)" : $"[ {string.Join(", ", a)} ]";

    public override string ToString() =>
        $"[ TriangleMesh reverseOrientation: {reverseOrientation} transformSwapsHandedness: {transformSwapsHandedness} " +
        $"nTriangles: {nTriangles} nVertices: {nVertices} vertexIndices: {Format(vertexIndices)} p: {Format(p)} " +
        $"n: {Format(n)} s: {Format(s)} uv: {Format(uv)} faceIndices: {Format(faceIndices)} ]";

    public bool WritePLY(string filename)
    {
        if (s != null)
            Warning($"{filename}: PLY mesh will be missing tangent vectors \"S\".");

        return Util.WritePLY(filename, vertexIndices, [], p, n ?? [], uv ?? [], faceIndices ?? []);
    }
}

// BilinearPatchMesh Definition
public sealed class BilinearPatchMesh
{
    private static readonly StatRatio nBlps = new("Geometry/Bilinear patches per mesh");
    private static readonly StatMemoryCounter blpBytes = new("Memory/Bilinear patches");

    // BilinearPatchMesh Public Members
    public readonly bool reverseOrientation, transformSwapsHandedness;
    public readonly int nPatches, nVertices;
    public readonly int[] vertexIndices;
    public readonly Point3f[] p;
    public readonly Normal3f[]? n;
    public readonly Point2f[]? uv;
    public readonly int[]? faceIndices;
    public readonly PiecewiseConstant2D? imageDistribution;

    // BilinearPatchMesh Public Methods
    public BilinearPatchMesh(Transform renderFromObject, bool reverseOrientation, IReadOnlyList<int> indices,
                             IReadOnlyList<Point3f> P, IReadOnlyList<Normal3f>? N, IReadOnlyList<Point2f>? UV,
                             IReadOnlyList<int>? fIndices, PiecewiseConstant2D? imageDist)
    {
        this.reverseOrientation = reverseOrientation;
        transformSwapsHandedness = renderFromObject.SwapsHandedness();
        nPatches = indices.Count / 4;
        nVertices = P.Count;
        imageDistribution = imageDist;
        CHECK_EQ(indices.Count % 4, 0);
        nBlps.Denom();
        nBlps.Num(nPatches);

        vertexIndices = TriangleMesh.UseBufferCache<int>(indices.Count)
            ? BufferCaches.intBufferCache.LookupOrAdd(TriangleMesh.AsSpanOrCopy(indices))
            : TriangleMesh.ToArray(indices);

        // (sizeof(BilinearPatchMesh) in pbrt)
        blpBytes.Add(64);

        // Transform mesh vertices to rendering space
        Point3f[] pt = TriangleMesh.TransformPoints(renderFromObject, P);
        p = TriangleMesh.UseBufferCache<Point3f>(pt.Length)
            ? BufferCaches.point3BufferCache.LookupOrAdopt(pt)
            : pt;

        // Copy _UV_ and _N_ vertex data, if present
        if (UV != null && UV.Count > 0)
        {
            CHECK_EQ(nVertices, UV.Count);
            uv = TriangleMesh.UseBufferCache<Point2f>(UV.Count)
                ? BufferCaches.point2BufferCache.LookupOrAdd(TriangleMesh.AsSpanOrCopy(UV))
                : TriangleMesh.ToArray(UV);
        }
        if (N != null && N.Count > 0)
        {
            CHECK_EQ(nVertices, N.Count);
            Normal3f[] nn = TriangleMesh.TransformNormals(renderFromObject, reverseOrientation, N);
            n = TriangleMesh.UseBufferCache<Normal3f>(nn.Length)
                ? BufferCaches.normal3BufferCache.LookupOrAdopt(nn)
                : nn;
        }

        if (fIndices != null && fIndices.Count > 0)
        {
            CHECK_EQ(nPatches, fIndices.Count);
            faceIndices = TriangleMesh.UseBufferCache<int>(fIndices.Count)
                ? BufferCaches.intBufferCache.LookupOrAdd(TriangleMesh.AsSpanOrCopy(fIndices))
                : TriangleMesh.ToArray(fIndices);
        }
    }

    // (pbrt's string says "BilinearMatchMesh".)
    public override string ToString() =>
        $"[ BilinearMatchMesh reverseOrientation: {reverseOrientation} transformSwapsHandedness: {transformSwapsHandedness} " +
        $"nPatches: {nPatches} nVertices: {nVertices} vertexIndices: {TriangleMesh.Format(vertexIndices)} " +
        $"p: {TriangleMesh.Format(p)} n: {TriangleMesh.Format(n)} uv: {TriangleMesh.Format(uv)} " +
        $"faceIndices: {TriangleMesh.Format(faceIndices)} ]";
}

// HashIntPair Definition
public sealed class HashIntPair : IEqualityComparer<(int, int)>
{
    public static readonly HashIntPair Instance = new();

    public bool Equals((int, int) a, (int, int) b) => a == b;
    public int GetHashCode((int, int) p) => (int)MixBits((ulong)p.Item1 << 32 | (uint)p.Item2);
}

public sealed class TriQuadMesh
{
    public List<Point3f> p = [];
    public List<Normal3f> n = [];
    public List<Point2f> uv = [];
    public List<int> triIndices = [], quadIndices = [];
    // Per-face indices from the PLY file's optional "face_indices" property,
    // split to match triIndices (one per triangle) and quadIndices (one per
    // quad). Both are empty if the file doesn't provide them.
    public List<int> triFaceIndices = [], quadFaceIndices = [];

    // TriQuadMesh Public Methods
    public TriQuadMesh Clone() => new()
    {
        p = [.. p], n = [.. n], uv = [.. uv],
        triIndices = [.. triIndices], quadIndices = [.. quadIndices],
        triFaceIndices = [.. triFaceIndices], quadFaceIndices = [.. quadFaceIndices]
    };

    private struct FaceCallbackContext
    {
        public Array4<int> face;
        public List<int> triIndices, quadIndices;
        // Vertex count of each face in file order (0 for skipped faces), used
        // to route face_indices values to triangles or quads.
        public List<byte> faceKinds;
    }

    public static TriQuadMesh ReadPLY(string filename)
    {
        TriQuadMesh mesh = new();

        PlyFile? ply = PlyFile.Open(filename, message => Warning($"rply: {message}"));
        if (ply == null)
            ErrorExit($"Couldn't open PLY file \"{filename}\"");

        if (!ply!.ReadHeader())
            ErrorExit($"Unable to read the header of PLY file \"{filename}\"");

        long vertexCount = 0, faceCount = 0;

        // Inspect the structure of the PLY file
        foreach (PlyElement element in ply.Elements)
        {
            if (element.name == "vertex")
                vertexCount = element.nInstances;
            else if (element.name == "face")
                faceCount = element.nInstances;
        }

        if (vertexCount == 0 || faceCount == 0)
            ErrorExit($"{filename}: PLY file is invalid! No face/vertex elements found!");

        // Fast binary little-endian reader (W1-A): bypasses per-property callbacks and Float[] scratch buffers.
        if (ply.TryReadBinaryTriQuadMesh(mesh.p, mesh.n, mesh.uv, mesh.triFaceIndices, mesh.quadFaceIndices,
                                         mesh.triIndices, mesh.quadIndices,
                                         message => Warning(message)))
        {
            ply.Close();
        }
        else
        {
            // Vertex data are read into Float buffers, as pbrt's
            // rply_vertex_callback() does with its stride and offset flags.
            Func<PlyArgument, bool> VertexCallback(Float[] buffer, int stride, int offset) => argument =>
            {
                buffer[argument.instanceIndex * stride + offset] = (float)argument.value;
                return true;
            };

            Float[] pBuf = new Float[3 * vertexCount];
            if (ply.SetReadCb("vertex", "x", VertexCallback(pBuf, 3, 0)) == 0 ||
                ply.SetReadCb("vertex", "y", VertexCallback(pBuf, 3, 1)) == 0 ||
                ply.SetReadCb("vertex", "z", VertexCallback(pBuf, 3, 2)) == 0)
                ErrorExit($"{filename}: Vertex coordinate property not found!");

            Float[]? nBuf = new Float[3 * vertexCount];
            if (ply.SetReadCb("vertex", "nx", VertexCallback(nBuf, 3, 0)) == 0 ||
                ply.SetReadCb("vertex", "ny", VertexCallback(nBuf, 3, 1)) == 0 ||
                ply.SetReadCb("vertex", "nz", VertexCallback(nBuf, 3, 2)) == 0)
            {
                ply.SetReadCb("vertex", "nx", null);
                ply.SetReadCb("vertex", "ny", null);
                ply.SetReadCb("vertex", "nz", null);
                nBuf = null;
            }

            // There seem to be lots of different conventions regarding UV
            // coordinate names
            Float[]? uvBuf = new Float[2 * vertexCount];
            bool TryBindUV(string uName, string vName)
            {
                if (ply.SetReadCb("vertex", uName, VertexCallback(uvBuf, 2, 0)) != 0)
                {
                    if (ply.SetReadCb("vertex", vName, VertexCallback(uvBuf, 2, 1)) != 0)
                        return true;
                    ply.SetReadCb("vertex", uName, null);
                }
                return false;
            }
            if (!TryBindUV("u", "v") && !TryBindUV("s", "t") &&
                !TryBindUV("texture_u", "texture_v") && !TryBindUV("texture_s", "texture_t"))
                uvBuf = null;

            FaceCallbackContext context = new()
            {
                triIndices = new List<int>((int)Math.Min(faceCount * 3, int.MaxValue)),
                quadIndices = [],
                faceKinds = new List<byte>((int)Math.Min(faceCount, int.MaxValue))
            };
            if (ply.SetReadCb("face", "vertex_indices", argument =>
                {
                    long length = argument.length, valueIndex = argument.valueIndex;

                    if (valueIndex < 0)
                    {
                        // Called once per face with the list length before its values.
                        if (length == 3 || length == 4)
                            context.faceKinds.Add((byte)length);
                        else
                        {
                            context.faceKinds.Add(0);
                            Warning($"plymesh: Ignoring face with {length} vertices (only triangles and quads " +
                                    "are supported!)");
                        }
                        return true;
                    }
                    else if (length != 3 && length != 4)
                        return true;

                    context.face[(int)valueIndex] = (int)argument.value;

                    if (valueIndex == length - 1)
                    {
                        if (length == 3)
                            for (int i = 0; i < 3; ++i)
                                context.triIndices.Add(context.face[i]);
                        else
                        {
                            CHECK_EQ(length, 4);

                            // Note: modify order since we're specifying it as a blp...
                            context.quadIndices.Add(context.face[0]);
                            context.quadIndices.Add(context.face[1]);
                            context.quadIndices.Add(context.face[3]);
                            context.quadIndices.Add(context.face[2]);
                        }
                    }

                    return true;
                }) == 0)
                ErrorExit($"{filename}: vertex indices not found in PLY file");

            List<int> faceIndices = [];
            if (ply.SetReadCb("face", "face_indices", argument =>
                {
                    faceIndices.Add((int)argument.value);
                    return true;
                }) != 0)
                faceIndices.Capacity = (int)faceCount;

            if (!ply.Read())
                ErrorExit($"{filename}: unable to read the contents of PLY file");

            mesh.triIndices = context.triIndices;
            mesh.quadIndices = context.quadIndices;

            ply.Close();

            // Split the face indices between triangles and quads, dropping those
            // of faces that were skipped.
            if (faceIndices.Count > 0)
            {
                if (faceIndices.Count != context.faceKinds.Count)
                    Warning($"{filename}: number of face indices {faceIndices.Count} doesn't match number of faces " +
                            $"{context.faceKinds.Count}. Discarding face indices.");
                else
                {
                    for (int i = 0; i < faceIndices.Count; ++i)
                    {
                        if (context.faceKinds[i] == 3)
                            mesh.triFaceIndices.Add(faceIndices[i]);
                        else if (context.faceKinds[i] == 4)
                            mesh.quadFaceIndices.Add(faceIndices[i]);
                    }
                }
            }

            mesh.p = new List<Point3f>((int)vertexCount);
            for (int i = 0; i < vertexCount; ++i)
                mesh.p.Add(new Point3f(pBuf[3 * i], pBuf[3 * i + 1], pBuf[3 * i + 2]));
            if (nBuf != null)
            {
                mesh.n = new List<Normal3f>((int)vertexCount);
                for (int i = 0; i < vertexCount; ++i)
                    mesh.n.Add(new Normal3f(nBuf[3 * i], nBuf[3 * i + 1], nBuf[3 * i + 2]));
            }
            if (uvBuf != null)
            {
                mesh.uv = new List<Point2f>((int)vertexCount);
                for (int i = 0; i < vertexCount; ++i)
                    mesh.uv.Add(new Point2f(uvBuf[2 * i], uvBuf[2 * i + 1]));
            }
        }

        int pCount = mesh.p.Count;
        foreach (int idx in CollectionsMarshal.AsSpan(mesh.triIndices))
            if ((uint)idx >= (uint)pCount)
                ErrorExit($"plymesh: Vertex index {idx} is out of bounds! " +
                          $"Valid range is [0..{pCount})");
        foreach (int idx in CollectionsMarshal.AsSpan(mesh.quadIndices))
            if ((uint)idx >= (uint)pCount)
                ErrorExit($"plymesh: Vertex index {idx} is out of bounds! " +
                          $"Valid range is [0..{pCount})");

        return mesh;
    }

    public void ConvertToOnlyTriangles()
    {
        if (quadIndices.Count == 0)
            return;

        triIndices.Capacity = triIndices.Count + 3 * quadIndices.Count / 2;

        for (int i = 0; i < quadIndices.Count; i += 4)
        {
            triIndices.Add(quadIndices[i]); // 0, 1, 2 of original
            triIndices.Add(quadIndices[i + 1]);
            triIndices.Add(quadIndices[i + 3]);

            triIndices.Add(quadIndices[i]); // 0, 2, 3 of original
            triIndices.Add(quadIndices[i + 3]);
            triIndices.Add(quadIndices[i + 2]);
        }

        // Both triangles from a quad get the quad's face index.
        if (quadFaceIndices.Count > 0)
        {
            triFaceIndices.EnsureCapacity(triFaceIndices.Count + 2 * quadFaceIndices.Count);
            foreach (int fi in quadFaceIndices)
            {
                triFaceIndices.Add(fi);
                triFaceIndices.Add(fi);
            }
            quadFaceIndices.Clear();
        }

        quadIndices.Clear();
    }

    public unsafe void ComputeNormals()
    {
        int nv = p.Count;
        n = new List<Normal3f>(nv);
        if (nv > 0)
        {
            CollectionsMarshal.SetCount(n, nv);
            fixed (Point3f* pts = CollectionsMarshal.AsSpan(p))
            fixed (Normal3f* norms = CollectionsMarshal.AsSpan(n))
            fixed (int* idx = CollectionsMarshal.AsSpan(triIndices))
                ComputeNormalsInPlace(pts, norms, nv, idx, triIndices.Count);
        }
        CHECK_EQ(0, quadIndices.Count); // TODO: handle this...
    }

    public override string ToString() =>
        $"[ TriQuadMesh p: [ {string.Join(", ", p)} ] n: [ {string.Join(", ", n)} ] uv: [ {string.Join(", ", uv)} ] " +
        $"triIndices: [ {string.Join(", ", triIndices)} ] quadIndices: [ {string.Join(", ", quadIndices)} ] " +
        $"triFaceIndices: [ {string.Join(", ", triFaceIndices)} ] quadFaceIndices: [ {string.Join(", ", quadFaceIndices)} ] ]";

    // Packed 16-byte open-addressing edge-split hash slot (4 slots per 64B cache line).
    // Key stores (((ulong)(uint)vMin << 32) | (uint)vMax) + 1 so 0 == empty.
    [StructLayout(LayoutKind.Sequential, Size = 16)]
    private struct EdgeSlot
    {
        public ulong Key;
        public int Val;
        public int Pad;
    }

    private struct TriStackEntry
    {
        public int V0, V1, V2, Depth;
    }

    private interface IEdgeDistSq
    {
        Float DistSq(Point3f p0, Point3f p1);
    }

    private readonly struct UniformEdgeDistSq : IEdgeDistSq
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public Float DistSq(Point3f p0, Point3f p1)
        {
            Float dx = p1.x - p0.x, dy = p1.y - p0.y, dz = p1.z - p0.z;
            return dx * dx + dy * dy + dz * dz;
        }
    }

    private readonly struct AffineEdgeDistSq : IEdgeDistSq
    {
        private readonly Float m00, m01, m02, m10, m11, m12, m20, m21, m22;

        public AffineEdgeDistSq(in SquareMatrix4 m)
        {
            m00 = m[0, 0]; m01 = m[0, 1]; m02 = m[0, 2];
            m10 = m[1, 0]; m11 = m[1, 1]; m12 = m[1, 2];
            m20 = m[2, 0]; m21 = m[2, 1]; m22 = m[2, 2];
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public Float DistSq(Point3f p0, Point3f p1)
        {
            Float dx = p1.x - p0.x, dy = p1.y - p0.y, dz = p1.z - p0.z;
            Float tx = m00 * dx + m01 * dy + m02 * dz;
            Float ty = m10 * dx + m11 * dy + m12 * dz;
            Float tz = m20 * dx + m21 * dy + m22 * dz;
            return tx * tx + ty * ty + tz * tz;
        }
    }

    private readonly struct ProjectiveEdgeDistSq(Transform xf) : IEdgeDistSq
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public Float DistSq(Point3f p0, Point3f p1) => DistanceSquared(xf.Apply(p0), xf.Apply(p1));
    }

    private static bool ClassifyTransformForEdgeDist(Transform renderFromObject, out bool isUniformRigid,
                                                     out Float uniformScaleSq, out bool isAffine)
    {
        if (renderFromObject.IsIdentity())
        {
            isUniformRigid = true;
            uniformScaleSq = 1;
            isAffine = true;
            return true;
        }
        ref readonly SquareMatrix4 m = ref renderFromObject.GetMatrix();
        isAffine = m[3, 0] == 0 && m[3, 1] == 0 && m[3, 2] == 0 && m[3, 3] == 1;
        if (!isAffine)
        {
            isUniformRigid = false;
            uniformScaleSq = 1;
            return false;
        }
        Float c0x = m[0, 0], c0y = m[1, 0], c0z = m[2, 0];
        Float c1x = m[0, 1], c1y = m[1, 1], c1z = m[2, 1];
        Float c2x = m[0, 2], c2y = m[1, 2], c2z = m[2, 2];
        Float s0 = c0x * c0x + c0y * c0y + c0z * c0z;
        Float s1 = c1x * c1x + c1y * c1y + c1z * c1z;
        Float s2 = c2x * c2x + c2y * c2y + c2z * c2z;
        if (s0 > 0 && !IsInf(s0))
        {
            Float tol = (Float)1e-6 * s0;
            Float d01 = c0x * c1x + c0y * c1y + c0z * c1z;
            Float d02 = c0x * c2x + c0y * c2y + c0z * c2z;
            Float d12 = c1x * c2x + c1y * c2y + c1z * c2z;
            if (FMath.Abs(s1 - s0) <= tol && FMath.Abs(s2 - s0) <= tol &&
                FMath.Abs(d01) <= tol && FMath.Abs(d02) <= tol && FMath.Abs(d12) <= tol)
            {
                isUniformRigid = true;
                uniformScaleSq = s0;
                return true;
            }
        }
        isUniformRigid = false;
        uniformScaleSq = 1;
        return false;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private double EstimateDisplacedTrisCore<TDist>(TDist distEval, Float maxDistSq) where TDist : struct, IEdgeDistSq
    {
        int nOldTriIndices = triIndices.Count + 3 * quadIndices.Count / 2;
        int nOldTris = nOldTriIndices / 3;
        if (nOldTris == 0)
            return 0.0;
        if (!(maxDistSq > 0) || IsInf(maxDistSq))
            return nOldTris;

        double invMaxSq = 1.0 / (double)maxDistSq;
        double estTris = 0.0;
        ReadOnlySpan<Point3f> pSpan = CollectionsMarshal.AsSpan(p);

        ReadOnlySpan<int> tSpan = CollectionsMarshal.AsSpan(triIndices);
        for (int i = 0; i < tSpan.Length; i += 3)
        {
            Point3f p0 = pSpan[tSpan[i]], p1 = pSpan[tSpan[i + 1]], p2 = pSpan[tSpan[i + 2]];
            Float d01 = distEval.DistSq(p0, p1);
            Float d12 = distEval.DistSq(p1, p2);
            Float d20 = distEval.DistSq(p2, p0);
            Float dMax = d01 > d12 ? (d01 > d20 ? d01 : d20) : (d12 > d20 ? d12 : d20);
            estTris += dMax >= maxDistSq ? (double)dMax * invMaxSq : 1.0;
        }

        ReadOnlySpan<int> qSpan = CollectionsMarshal.AsSpan(quadIndices);
        for (int i = 0; i < qSpan.Length; i += 4)
        {
            Point3f q0 = pSpan[qSpan[i]], q1 = pSpan[qSpan[i + 1]], q2 = pSpan[qSpan[i + 2]], q3 = pSpan[qSpan[i + 3]];
            Float d01 = distEval.DistSq(q0, q1), d13 = distEval.DistSq(q1, q3), d30 = distEval.DistSq(q3, q0);
            Float dm0 = d01 > d13 ? (d01 > d30 ? d01 : d30) : (d13 > d30 ? d13 : d30);
            estTris += dm0 >= maxDistSq ? (double)dm0 * invMaxSq : 1.0;

            Float d32 = distEval.DistSq(q3, q2), d20 = distEval.DistSq(q2, q0);
            Float dm1 = d30 > d32 ? (d30 > d20 ? d30 : d20) : (d32 > d20 ? d32 : d20);
            estTris += dm1 >= maxDistSq ? (double)dm1 * invMaxSq : 1.0;
        }
        return estTris;
    }

    internal double EstimateDisplacedTris(Transform renderFromObject, Float maxDist)
    {
        if (maxDist <= 0)
            return (triIndices.Count + 3 * quadIndices.Count / 2) / 3;
        Float maxDistSq = maxDist * maxDist;
        ClassifyTransformForEdgeDist(renderFromObject, out bool isUniformRigid, out Float uniformScaleSq, out bool isAffine);
        if (isUniformRigid)
        {
            Float threshSq = maxDistSq / uniformScaleSq;
            if (threshSq > 0 && !IsInf(threshSq))
                return EstimateDisplacedTrisCore(new UniformEdgeDistSq(), threshSq);
        }
        if (isAffine)
            return EstimateDisplacedTrisCore(new AffineEdgeDistSq(in renderFromObject.GetMatrix()), maxDistSq);
        return EstimateDisplacedTrisCore(new ProjectiveEdgeDistSq(renderFromObject), maxDistSq);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private unsafe void DisplaceNativeTransform(Transform renderFromObject, Float maxDist, FileLoc? loc,
                                                out Point3f* outPBuf, out Normal3f* outNBuf, out Point2f* outUvBuf,
                                                out int* outTriBuf, out int* outFaceIdxBuf, out int outNv, out int outNt)
    {
        Float maxDistSq = maxDist > 0 ? maxDist * maxDist : (Float)(-1);
        if (maxDist > 0 && maxDistSq > 0 && !IsInf(maxDistSq))
        {
            ClassifyTransformForEdgeDist(renderFromObject, out bool isUniformRigid, out Float uniformScaleSq, out bool isAffine);
            if (isUniformRigid)
            {
                Float threshSq = maxDistSq / uniformScaleSq;
                if (threshSq > 0 && !IsInf(threshSq))
                {
                    DisplaceNativeCore(new UniformEdgeDistSq(), threshSq, loc,
                                       out outPBuf, out outNBuf, out outUvBuf, out outTriBuf, out outFaceIdxBuf,
                                       out outNv, out outNt);
                    return;
                }
            }
            if (isAffine)
            {
                DisplaceNativeCore(new AffineEdgeDistSq(in renderFromObject.GetMatrix()), maxDistSq, loc,
                                   out outPBuf, out outNBuf, out outUvBuf, out outTriBuf, out outFaceIdxBuf,
                                   out outNv, out outNt);
                return;
            }
            DisplaceNativeCore(new ProjectiveEdgeDistSq(renderFromObject), maxDistSq, loc,
                               out outPBuf, out outNBuf, out outUvBuf, out outTriBuf, out outFaceIdxBuf,
                               out outNv, out outNt);
            return;
        }
        DisplaceNative((v0, v1) => Distance(renderFromObject.Apply(v0), renderFromObject.Apply(v1)), maxDist, loc,
                       out outPBuf, out outNBuf, out outUvBuf, out outTriBuf, out outFaceIdxBuf, out outNv, out outNt);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private unsafe void DisplaceNativeCore<TDist>(TDist distEval, Float maxDistSq, FileLoc? loc,
                                                  out Point3f* outPBuf, out Normal3f* outNBuf, out Point2f* outUvBuf,
                                                  out int* outTriBuf, out int* outFaceIdxBuf, out int outNv, out int outNt)
        where TDist : struct, IEdgeDistSq
    {
        if (uv.Count == 0)
            ErrorExit(loc, "Vertex uvs are currently required by Displace(). Sorry.\n");

        int origNv = p.Count;
        int origTriIdxCount = triIndices.Count;
        int origQuadIdxCount = quadIndices.Count;
        int origTriCount = origTriIdxCount / 3;
        int origQuadCount = origQuadIdxCount / 4;
        int nOldTriIndices = origTriIdxCount + 3 * origQuadIdxCount / 2;
        int nOldTris = nOldTriIndices / 3;
        bool hasFaceIndices = (triFaceIndices.Count > 0 || quadFaceIndices.Count > 0) &&
                              triFaceIndices.Count == origTriCount &&
                              quadFaceIndices.Count == origQuadCount;

        int* oldTris = null;
        Point3f* pBuf = null;
        Normal3f* nBuf = null;
        Point2f* uvBuf = null;
        int* triBuf = null;
        int* faceIdxBuf = null;
        EdgeSlot* ht = null;

        int nv = origNv;
        int nt = 0;

        try
        {
            if (nOldTriIndices > 0)
            {
                oldTris = (int*)NativeMemory.Alloc((nuint)nOldTriIndices, (nuint)sizeof(int));
                if (origTriIdxCount > 0)
                {
                    long triBytes = (long)origTriIdxCount * sizeof(int);
                    fixed (int* srcTri = CollectionsMarshal.AsSpan(triIndices))
                        Buffer.MemoryCopy(srcTri, oldTris, triBytes, triBytes);
                }
                if (origQuadIdxCount > 0)
                {
                    ReadOnlySpan<int> qSpan = CollectionsMarshal.AsSpan(quadIndices);
                    nint dst = origTriIdxCount;
                    for (int i = 0; i < origQuadIdxCount; i += 4)
                    {
                        int q0 = qSpan[i], q1 = qSpan[i + 1], q2 = qSpan[i + 2], q3 = qSpan[i + 3];
                        oldTris[dst] = q0;
                        oldTris[dst + 1] = q1;
                        oldTris[dst + 2] = q3;
                        oldTris[dst + 3] = q0;
                        oldTris[dst + 4] = q3;
                        oldTris[dst + 5] = q2;
                        dst += 6;
                    }
                }
            }

            // O(origTris) zero-sqrt pre-sizing estimator
            double estTris = 0.0;
            if (nOldTris > 0)
            {
                double invMaxSq = 1.0 / (double)maxDistSq;
                ReadOnlySpan<Point3f> pSpan = CollectionsMarshal.AsSpan(p);
                for (nint i = 0; i < nOldTris; ++i)
                {
                    nint o = 3 * i;
                    Point3f p0 = pSpan[oldTris[o]];
                    Point3f p1 = pSpan[oldTris[o + 1]];
                    Point3f p2 = pSpan[oldTris[o + 2]];
                    Float d01 = distEval.DistSq(p0, p1);
                    Float d12 = distEval.DistSq(p1, p2);
                    Float d20 = distEval.DistSq(p2, p0);
                    Float dMax = d01 > d12 ? (d01 > d20 ? d01 : d20) : (d12 > d20 ? d12 : d20);
                    estTris += dMax >= maxDistSq ? (double)dMax * invMaxSq : 1.0;
                }
            }

            int maxTris = Array.MaxLength / 3;
            long minTris = Math.Max(16L, nOldTris);
            double estTriWant = estTris * 1.15;
            long triCapLong = estTriWant > 350_000_000.0 ? 350_000_000L
                : (estTriWant > (double)minTris ? (long)estTriWant : minTris);
            if (triCapLong > maxTris) triCapLong = maxTris;
            int triCap = (int)triCapLong;

            double estAddVerts = estTris * 0.65;
            long addVertsLong = estAddVerts > 200_000_000.0 ? 200_000_000L
                : (estAddVerts > 0.0 ? (long)estAddVerts : 0L);
            long vCapLong = (long)origNv + addVertsLong;
            if (vCapLong < 16) vCapLong = 16;
            if (vCapLong > Array.MaxLength) vCapLong = Array.MaxLength;
            int vCap = (int)vCapLong;

            // Size packed 16B edge hash table at ~0.9x expected tris (~0.42 load factor for manifold 0.5*nt splits;
            // halves peak HT footprint from 2 GiB to 1 GiB per 54M-tri mesh while staying resize-free!).
            ulong minHt = Math.Max(64UL, (ulong)(uint)origNv * 2UL);
            double estHt = estTris * 0.9;
            ulong wantHt = estHt > (double)(1UL << 28) ? (1UL << 28)
                : (estHt > (double)minHt ? (ulong)estHt : minHt);
            ulong htCap = BitOperations.RoundUpToPowerOf2(wantHt);
            if (htCap < 64UL) htCap = 64UL;
            ulong htMask = htCap - 1;
            ulong htCount = 0;

            pBuf = (Point3f*)NativeMemory.Alloc((nuint)vCap * (nuint)sizeof(Point3f));
            nBuf = (Normal3f*)NativeMemory.Alloc((nuint)vCap * (nuint)sizeof(Normal3f));
            uvBuf = (Point2f*)NativeMemory.Alloc((nuint)vCap * (nuint)sizeof(Point2f));
            triBuf = (int*)NativeMemory.Alloc((nuint)triCap * 3u, (nuint)sizeof(int));
            if (hasFaceIndices)
                faceIdxBuf = (int*)NativeMemory.Alloc((nuint)triCap, (nuint)sizeof(int));

            if (origNv > 0)
            {
                long pBytes = (long)origNv * sizeof(Point3f);
                fixed (Point3f* srcP = CollectionsMarshal.AsSpan(p))
                    Buffer.MemoryCopy(srcP, pBuf, pBytes, pBytes);

                int copyUv = Math.Min(uv.Count, origNv);
                if (copyUv > 0)
                {
                    long uvBytes = (long)copyUv * sizeof(Point2f);
                    fixed (Point2f* srcUv = CollectionsMarshal.AsSpan(uv))
                        Buffer.MemoryCopy(srcUv, uvBuf, uvBytes, uvBytes);
                }

                if (n.Count > 0)
                {
                    int copyN = Math.Min(n.Count, origNv);
                    long nBytes = (long)copyN * sizeof(Normal3f);
                    fixed (Normal3f* srcN = CollectionsMarshal.AsSpan(n))
                        Buffer.MemoryCopy(srcN, nBuf, nBytes, nBytes);
                    if (copyN < origNv)
                        NativeMemory.Clear(nBuf + copyN, (nuint)(origNv - copyN) * (nuint)sizeof(Normal3f));
                }
                else
                {
                    ComputeNormalsInPlace(pBuf, nBuf, origNv, oldTris, nOldTriIndices);
                }
            }

            if (nOldTris > 0)
            {
                ht = (EdgeSlot*)NativeMemory.AllocZeroed((nuint)htCap, (nuint)sizeof(EdgeSlot));

                const int MaxSubdivDepth = 32;
                TriStackEntry* stack = stackalloc TriStackEntry[MaxSubdivDepth + 1];

                for (nint t = 0; t < nOldTris; ++t)
                {
                    int startNt = nt;
                    nint triBase = 3 * t;
                    int v0 = oldTris[triBase];
                    int v1 = oldTris[triBase + 1];
                    int v2 = oldTris[triBase + 2];
                    int depth = 0;
                    int sp = 0;

                    while (true)
                    {
                        Point3f p0 = pBuf[(nint)v0], p1 = pBuf[(nint)v1], p2 = pBuf[(nint)v2];
                        Float d01 = distEval.DistSq(p0, p1);
                        Float d12 = distEval.DistSq(p1, p2);
                        Float d20 = distEval.DistSq(p2, p0);

                        bool doneTri = depth >= MaxSubdivDepth || !(maxDistSq > 0) || IsInf(maxDistSq) ||
                                       IsNaN(d01) || IsInf(d01) || IsNaN(d12) || IsInf(d12) ||
                                       IsNaN(d20) || IsInf(d20) ||
                                       (d01 < maxDistSq && d12 < maxDistSq && d20 < maxDistSq);
                        int e0 = 0, e1 = 0, e2 = 0;
                        Point3f pMid = default;
                        if (!doneTri)
                        {
                            Float dMax;
                            if (d01 > d12)
                            {
                                if (d01 > d20) { e0 = v0; e1 = v1; e2 = v2; dMax = d01; }
                                else           { e0 = v2; e1 = v0; e2 = v1; dMax = d20; }
                            }
                            else
                            {
                                if (d12 > d20) { e0 = v1; e1 = v2; e2 = v0; dMax = d12; }
                                else           { e0 = v2; e1 = v0; e2 = v1; dMax = d20; }
                            }
                            Point3f ep0 = pBuf[(nint)e0], ep1 = pBuf[(nint)e1];
                            pMid = new Point3f((ep0.x + ep1.x) * (Float)0.5,
                                               (ep0.y + ep1.y) * (Float)0.5,
                                               (ep0.z + ep1.z) * (Float)0.5);
                            Float da = distEval.DistSq(ep0, pMid);
                            Float db = distEval.DistSq(pMid, ep1);
                            if (!(da < dMax && db < dMax))
                                doneTri = true;
                        }

                        if (doneTri)
                        {
                            if (nt >= triCap)
                            {
                                if (triCap >= maxTris)
                                    ErrorExit(loc, "Displace(): mesh exceeded maximum triangle count.");
                                long nextCap = triCap < (1 << 20) ? (long)triCap * 2 : triCap + (long)(triCap >> 1);
                                if (nextCap < 32) nextCap = 32;
                                if (nextCap > maxTris) nextCap = maxTris;
                                int newTriCap = (int)nextCap;
                                triBuf = (int*)NativeMemory.Realloc(triBuf, (nuint)newTriCap * 3u * (nuint)sizeof(int));
                                if (faceIdxBuf != null)
                                    faceIdxBuf = (int*)NativeMemory.Realloc(faceIdxBuf, (nuint)newTriCap * (nuint)sizeof(int));
                                triCap = newTriCap;
                            }
                            nint o = (nint)nt * 3;
                            triBuf[o] = v0;
                            triBuf[o + 1] = v1;
                            triBuf[o + 2] = v2;
                            ++nt;

                            if (sp == 0)
                                break;
                            --sp;
                            v0 = stack[sp].V0;
                            v1 = stack[sp].V1;
                            v2 = stack[sp].V2;
                            depth = stack[sp].Depth;
                            continue;
                        }

                        int vMin = e0 < e1 ? e0 : e1;
                        int vMax = e0 < e1 ? e1 : e0;
                        ulong storedKey = (((ulong)(uint)vMin << 32) | (uint)vMax) + 1;
                        ulong hash = MixBits(storedKey);
                        ulong slot = hash & htMask;
                        int vmid;
                        while (true)
                        {
                            EdgeSlot* slotPtr = ht + slot;
                            ulong k = slotPtr->Key;
                            if (k == storedKey)
                            {
                                vmid = slotPtr->Val;
                                break;
                            }
                            if (k == 0)
                            {
                                if ((htCount + 1) * 20 >= htCap * 13)
                                {
                                    GrowEdgeTable(ref ht, ref htCap, ref htMask);
                                    slot = hash & htMask;
                                    while (ht[slot].Key != 0)
                                        slot = (slot + 1) & htMask;
                                    slotPtr = ht + slot;
                                }

                                if (nv >= vCap)
                                {
                                    if (vCap >= Array.MaxLength)
                                        ErrorExit(loc, "Displace(): mesh exceeded maximum vertex count.");
                                    long nextCap = vCap < (1 << 20) ? (long)vCap * 2 : vCap + (long)(vCap >> 1);
                                    if (nextCap < 32) nextCap = 32;
                                    if (nextCap > Array.MaxLength) nextCap = Array.MaxLength;
                                    int newVCap = (int)nextCap;
                                    pBuf = (Point3f*)NativeMemory.Realloc(pBuf, (nuint)newVCap * (nuint)sizeof(Point3f));
                                    nBuf = (Normal3f*)NativeMemory.Realloc(nBuf, (nuint)newVCap * (nuint)sizeof(Normal3f));
                                    uvBuf = (Point2f*)NativeMemory.Realloc(uvBuf, (nuint)newVCap * (nuint)sizeof(Point2f));
                                    vCap = newVCap;
                                }

                                vmid = nv++;
                                slotPtr->Key = storedKey;
                                slotPtr->Val = vmid;
                                ++htCount;

                                nint idx0 = (nint)e0, idx1 = (nint)e1, idxM = (nint)vmid;
                                pBuf[idxM] = pMid;
                                Normal3f en0 = nBuf[idx0], en1 = nBuf[idx1];
                                Float nx = en0.x + en1.x, ny = en0.y + en1.y, nz = en0.z + en1.z;
                                Float l2 = nx * nx + ny * ny + nz * nz;
                                if (l2 > 0)
                                {
                                    Float invLen = (Float)1 / FMath.Sqrt(l2);
                                    nx *= invLen; ny *= invLen; nz *= invLen;
                                }
                                nBuf[idxM] = new Normal3f(nx, ny, nz);
                                Point2f uv0 = uvBuf[idx0], uv1 = uvBuf[idx1];
                                uvBuf[idxM] = new Point2f((uv0.x + uv1.x) * (Float)0.5,
                                                          (uv0.y + uv1.y) * (Float)0.5);
                                break;
                            }
                            slot = (slot + 1) & htMask;
                        }

                        int nextDepth = depth + 1;
                        stack[sp].V0 = vmid;
                        stack[sp].V1 = e1;
                        stack[sp].V2 = e2;
                        stack[sp].Depth = nextDepth;
                        ++sp;

                        v0 = e0;
                        v1 = vmid;
                        v2 = e2;
                        depth = nextDepth;
                    }

                    if (faceIdxBuf != null)
                    {
                        int fi = (int)t < origTriCount
                            ? triFaceIndices[(int)t]
                            : quadFaceIndices[((int)t - origTriCount) >> 1];
                        new Span<int>(faceIdxBuf + startNt, nt - startNt).Fill(fi);
                    }
                }
            }

            if (ht != null) { NativeMemory.Free(ht); ht = null; }
            if (oldTris != null) { NativeMemory.Free(oldTris); oldTris = null; }
            outPBuf = pBuf;
            outNBuf = nBuf;
            outUvBuf = uvBuf;
            outTriBuf = triBuf;
            outFaceIdxBuf = faceIdxBuf;
            outNv = nv;
            outNt = nt;
        }
        catch
        {
            if (ht != null) NativeMemory.Free(ht);
            if (oldTris != null) NativeMemory.Free(oldTris);
            if (pBuf != null) NativeMemory.Free(pBuf);
            if (nBuf != null) NativeMemory.Free(nBuf);
            if (uvBuf != null) NativeMemory.Free(uvBuf);
            if (triBuf != null) NativeMemory.Free(triBuf);
            if (faceIdxBuf != null) NativeMemory.Free(faceIdxBuf);
            throw;
        }
    }

    // Stage 1 of 4-stage parallel displacement: refine base mesh with zero-delegate inline transform
    // and materialize exact-sized managed arrays (freeing edge hash table & native buffers immediately).
    internal unsafe (Point3f[] p, Normal3f[] n, Point2f[] uv, int[] triIndices, int[]? faceIndices)
        RefineToArrays(Transform renderFromObject, Float maxDist, FileLoc? loc = null)
    {
        DisplaceNativeTransform(renderFromObject, maxDist, loc,
                                out Point3f* pBuf, out Normal3f* nBuf, out Point2f* uvBuf,
                                out int* triBuf, out int* faceIdxBuf, out int nv, out int nt);

        Point3f[] outP;
        Normal3f[] outN;
        Point2f[] outUV;
        int[] outTris;
        int[]? outFaceIndices;
        try
        {
            outP = CopyNativeToExactArray(pBuf, nv);
            NativeMemory.Free(pBuf); pBuf = null;

            outN = CopyNativeToExactArray(nBuf, nv);
            NativeMemory.Free(nBuf); nBuf = null;

            outUV = CopyNativeToExactArray(uvBuf, nv);
            NativeMemory.Free(uvBuf); uvBuf = null;

            outTris = CopyNativeToExactArray(triBuf, nt * 3);
            NativeMemory.Free(triBuf); triBuf = null;

            if (faceIdxBuf != null)
            {
                outFaceIndices = CopyNativeToExactArray(faceIdxBuf, nt);
                NativeMemory.Free(faceIdxBuf); faceIdxBuf = null;
            }
            else
            {
                outFaceIndices = null;
            }
        }
        finally
        {
            if (pBuf != null) NativeMemory.Free(pBuf);
            if (nBuf != null) NativeMemory.Free(nBuf);
            if (uvBuf != null) NativeMemory.Free(uvBuf);
            if (triBuf != null) NativeMemory.Free(triBuf);
            if (faceIdxBuf != null) NativeMemory.Free(faceIdxBuf);
        }

        return (outP, outN, outUV, outTris, outFaceIndices);
    }

    // Stage 2 of 4-stage parallel displacement: chunked 16-core texture evaluation with devirtualized fast paths
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void EvalDispConstChunk(Float d, Point3f* pp, Normal3f* np, nint start, nint end)
    {
        for (nint i = start; i < end; ++i)
        {
            Point3f pi = pp[i];
            Normal3f ni = np[i];
            pp[i] = new Point3f(pi.x + d * ni.x, pi.y + d * ni.y, pi.z + d * ni.z);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void EvalDispImageChunk(FloatImageTexture imgTex, Point3f* pp, Normal3f* np, Point2f* uvp,
                                                  nint start, nint end)
    {
        TextureEvalContext ctx = default;
        for (nint i = start; i < end; ++i)
        {
            Point3f pi = pp[i];
            ctx.p = pi;
            ctx.uv = uvp[i];
            Float d = imgTex.Evaluate(in ctx);
            Normal3f ni = np[i];
            pp[i] = new Point3f(pi.x + d * ni.x, pi.y + d * ni.y, pi.z + d * ni.z);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void EvalDispScaledChunk(FloatScaledTexture scaledTex, Point3f* pp, Normal3f* np, Point2f* uvp,
                                                   nint start, nint end)
    {
        TextureEvalContext ctx = default;
        for (nint i = start; i < end; ++i)
        {
            Point3f pi = pp[i];
            ctx.p = pi;
            ctx.uv = uvp[i];
            Float d = scaledTex.Evaluate(in ctx);
            Normal3f ni = np[i];
            pp[i] = new Point3f(pi.x + d * ni.x, pi.y + d * ni.y, pi.z + d * ni.z);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void EvalDispGenericChunk(FloatTexture tex, Point3f* pp, Normal3f* np, Point2f* uvp,
                                                    nint start, nint end)
    {
        TextureEvalContext ctx = default;
        for (nint i = start; i < end; ++i)
        {
            Point3f pi = pp[i];
            ctx.p = pi;
            ctx.uv = uvp[i];
            Float d = tex.Evaluate(in ctx);
            Normal3f ni = np[i];
            pp[i] = new Point3f(pi.x + d * ni.x, pi.y + d * ni.y, pi.z + d * ni.z);
        }
    }

    internal static unsafe void EvaluateDisplacement(Point3f[] p, Normal3f[] n, Point2f[] uv, FloatTexture displacement)
    {
        int nv = p.Length;
        if (nv <= 0)
            return;

        bool canPar = TriangleMesh.CanParallelize(nv);
        fixed (Point3f* pPtr = p)
        fixed (Normal3f* nPtr = n)
        fixed (Point2f* uvPtr = uv)
        {
            nint pAddr = (nint)pPtr, nAddr = (nint)nPtr, uvAddr = (nint)uvPtr;
            if (displacement is FloatConstantTexture constTex)
            {
                Float d = constTex.Evaluate(default);
                if (d == 0)
                    return;
                if (canPar)
                    ParallelFor(0, nv, (long s, long e) => EvalDispConstChunk(d, (Point3f*)pAddr, (Normal3f*)nAddr, (nint)s, (nint)e));
                else
                    EvalDispConstChunk(d, pPtr, nPtr, 0, nv);
            }
            else if (displacement is FloatImageTexture imgTex)
            {
                if (canPar)
                    ParallelFor(0, nv, (long s, long e) => EvalDispImageChunk(imgTex, (Point3f*)pAddr, (Normal3f*)nAddr, (Point2f*)uvAddr, (nint)s, (nint)e));
                else
                    EvalDispImageChunk(imgTex, pPtr, nPtr, uvPtr, 0, nv);
            }
            else if (displacement is FloatScaledTexture scaledTex)
            {
                if (canPar)
                    ParallelFor(0, nv, (long s, long e) => EvalDispScaledChunk(scaledTex, (Point3f*)pAddr, (Normal3f*)nAddr, (Point2f*)uvAddr, (nint)s, (nint)e));
                else
                    EvalDispScaledChunk(scaledTex, pPtr, nPtr, uvPtr, 0, nv);
            }
            else
            {
                if (canPar)
                    ParallelFor(0, nv, (long s, long e) => EvalDispGenericChunk(displacement, (Point3f*)pAddr, (Normal3f*)nAddr, (Point2f*)uvAddr, (nint)s, (nint)e));
                else
                    EvalDispGenericChunk(displacement, pPtr, nPtr, uvPtr, 0, nv);
            }
        }
    }

    // Stage 3 of 4-stage parallel displacement: face-normal accumulation only (caller runs Stage 4 fused normalize + CTM)
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal static unsafe void AccumulateFaceNormals(Point3f[] p, Normal3f[] n, int[] triIndices)
    {
        int nv = p.Length;
        if (nv <= 0)
            return;
        fixed (Point3f* pts = p)
        fixed (Normal3f* norms = n)
        fixed (int* idx = triIndices)
            AccumulateFaceNormalsRaw(pts, norms, nv, idx, triIndices.Length);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private unsafe void DisplaceNative(Func<Point3f, Point3f, Float> dist, Float maxDist, FileLoc? loc,
                                       out Point3f* outPBuf, out Normal3f* outNBuf, out Point2f* outUvBuf,
                                       out int* outTriBuf, out int* outFaceIdxBuf, out int outNv, out int outNt)
    {
        if (uv.Count == 0)
            ErrorExit(loc, "Vertex uvs are currently required by Displace(). Sorry.\n");

        int origNv = p.Count;
        int origTriIdxCount = triIndices.Count;
        int origQuadIdxCount = quadIndices.Count;
        int origTriCount = origTriIdxCount / 3;
        int origQuadCount = origQuadIdxCount / 4;
        int nOldTriIndices = origTriIdxCount + 3 * origQuadIdxCount / 2;
        int nOldTris = nOldTriIndices / 3;
        bool hasFaceIndices = (triFaceIndices.Count > 0 || quadFaceIndices.Count > 0) &&
                              triFaceIndices.Count == origTriCount &&
                              quadFaceIndices.Count == origQuadCount;

        int* oldTris = null;
        Point3f* pBuf = null;
        Normal3f* nBuf = null;
        Point2f* uvBuf = null;
        int* triBuf = null;
        int* faceIdxBuf = null;
        EdgeSlot* ht = null;

        int nv = origNv;
        int nt = 0;

        try
        {
            // Stage 1a: Build triangulated initial index buffer in NativeMemory (without mutating `this`)
            if (nOldTriIndices > 0)
            {
                oldTris = (int*)NativeMemory.Alloc((nuint)nOldTriIndices, (nuint)sizeof(int));
                if (origTriIdxCount > 0)
                {
                    long triBytes = (long)origTriIdxCount * sizeof(int);
                    fixed (int* srcTri = CollectionsMarshal.AsSpan(triIndices))
                        Buffer.MemoryCopy(srcTri, oldTris, triBytes, triBytes);
                }
                if (origQuadIdxCount > 0)
                {
                    ReadOnlySpan<int> qSpan = CollectionsMarshal.AsSpan(quadIndices);
                    nint dst = origTriIdxCount;
                    for (int i = 0; i < origQuadIdxCount; i += 4)
                    {
                        int q0 = qSpan[i], q1 = qSpan[i + 1], q2 = qSpan[i + 2], q3 = qSpan[i + 3];
                        oldTris[dst] = q0;
                        oldTris[dst + 1] = q1;
                        oldTris[dst + 2] = q3;
                        oldTris[dst + 3] = q0;
                        oldTris[dst + 4] = q3;
                        oldTris[dst + 5] = q2;
                        dst += 6;
                    }
                }
            }

            // Stage 1b: O(origTris) pre-sizing estimator for output triangles, vertices, and edge hash table
            double estTris = 0.0;
            if (nOldTris > 0)
            {
                if (maxDist > 0)
                {
                    double invMax = 1.0 / (double)maxDist;
                    ReadOnlySpan<Point3f> pSpan = CollectionsMarshal.AsSpan(p);
                    for (nint i = 0; i < nOldTris; ++i)
                    {
                        nint o = 3 * i;
                        Point3f p0 = pSpan[oldTris[o]];
                        Point3f p1 = pSpan[oldTris[o + 1]];
                        Point3f p2 = pSpan[oldTris[o + 2]];
                        Float d01 = dist(p0, p1);
                        Float d12 = dist(p1, p2);
                        Float d20 = dist(p2, p0);
                        Float dMax = d01 > d12 ? (d01 > d20 ? d01 : d20) : (d12 > d20 ? d12 : d20);
                        if (dMax >= maxDist)
                        {
                            double ratio = (double)dMax * invMax;
                            estTris += ratio * ratio;
                        }
                        else
                        {
                            estTris += 1.0;
                        }
                    }
                }
                else
                {
                    estTris = nOldTris;
                }
            }

            int maxTris = Array.MaxLength / 3;
            long minTris = Math.Max(16L, nOldTris);
            double estTriWant = estTris * 1.15;
            long triCapLong = estTriWant > 350_000_000.0 ? 350_000_000L
                : (estTriWant > (double)minTris ? (long)estTriWant : minTris);
            if (triCapLong > maxTris) triCapLong = maxTris;
            int triCap = (int)triCapLong;

            double estAddVerts = estTris * 0.65;
            long addVertsLong = estAddVerts > 200_000_000.0 ? 200_000_000L
                : (estAddVerts > 0.0 ? (long)estAddVerts : 0L);
            long vCapLong = (long)origNv + addVertsLong;
            if (vCapLong < 16) vCapLong = 16;
            if (vCapLong > Array.MaxLength) vCapLong = Array.MaxLength;
            int vCap = (int)vCapLong;

            // Size packed 16B edge hash table at ~2x expected splits (capped at 256 Mi slots = 4 GiB up front;
            // dynamically grows 2x if load factor exceeds 0.65).
            ulong minHt = Math.Max(64UL, (ulong)(uint)origNv * 2UL);
            double estHt = estTris * 1.6;
            ulong wantHt = estHt > (double)(1UL << 28) ? (1UL << 28)
                : (estHt > (double)minHt ? (ulong)estHt : minHt);
            ulong htCap = BitOperations.RoundUpToPowerOf2(wantHt);
            if (htCap < 64UL) htCap = 64UL;
            ulong htMask = htCap - 1;
            ulong htCount = 0;

            pBuf = (Point3f*)NativeMemory.Alloc((nuint)vCap * (nuint)sizeof(Point3f));
            nBuf = (Normal3f*)NativeMemory.Alloc((nuint)vCap * (nuint)sizeof(Normal3f));
            uvBuf = (Point2f*)NativeMemory.Alloc((nuint)vCap * (nuint)sizeof(Point2f));
            triBuf = (int*)NativeMemory.Alloc((nuint)triCap * 3u, (nuint)sizeof(int));
            if (hasFaceIndices)
                faceIdxBuf = (int*)NativeMemory.Alloc((nuint)triCap, (nuint)sizeof(int));

            if (origNv > 0)
            {
                long pBytes = (long)origNv * sizeof(Point3f);
                fixed (Point3f* srcP = CollectionsMarshal.AsSpan(p))
                    Buffer.MemoryCopy(srcP, pBuf, pBytes, pBytes);

                int copyUv = Math.Min(uv.Count, origNv);
                if (copyUv > 0)
                {
                    long uvBytes = (long)copyUv * sizeof(Point2f);
                    fixed (Point2f* srcUv = CollectionsMarshal.AsSpan(uv))
                        Buffer.MemoryCopy(srcUv, uvBuf, uvBytes, uvBytes);
                }

                if (n.Count > 0)
                {
                    int copyN = Math.Min(n.Count, origNv);
                    long nBytes = (long)copyN * sizeof(Normal3f);
                    fixed (Normal3f* srcN = CollectionsMarshal.AsSpan(n))
                        Buffer.MemoryCopy(srcN, nBuf, nBytes, nBytes);
                    if (copyN < origNv)
                        NativeMemory.Clear(nBuf + copyN, (nuint)(origNv - copyN) * (nuint)sizeof(Normal3f));
                }
                else
                {
                    ComputeNormalsInPlace(pBuf, nBuf, origNv, oldTris, nOldTriIndices);
                }
            }

            // Stage 1c: Iterative explicit-stack longest-edge bisection with 16B packed edge hash table
            if (nOldTris > 0)
            {
                ht = (EdgeSlot*)NativeMemory.AllocZeroed((nuint)htCap, (nuint)sizeof(EdgeSlot));

                const int MaxSubdivDepth = 32;
                TriStackEntry* stack = stackalloc TriStackEntry[MaxSubdivDepth + 1];

                for (nint t = 0; t < nOldTris; ++t)
                {
                    int startNt = nt;
                    nint triBase = 3 * t;
                    int v0 = oldTris[triBase];
                    int v1 = oldTris[triBase + 1];
                    int v2 = oldTris[triBase + 2];
                    int depth = 0;
                    int sp = 0;

                    while (true)
                    {
                        Point3f p0 = pBuf[(nint)v0], p1 = pBuf[(nint)v1], p2 = pBuf[(nint)v2];
                        Float d01 = dist(p0, p1), d12 = dist(p1, p2), d20 = dist(p2, p0);

                        bool doneTri = depth >= MaxSubdivDepth || !(maxDist > 0) || IsInf(maxDist) ||
                                       IsNaN(d01) || IsInf(d01) || IsNaN(d12) || IsInf(d12) ||
                                       IsNaN(d20) || IsInf(d20) ||
                                       (d01 < maxDist && d12 < maxDist && d20 < maxDist);
                        int e0 = 0, e1 = 0, e2 = 0;
                        Point3f pMid = default;
                        if (!doneTri)
                        {
                            // Order so that (e0, e1) is the longest edge (matches pbrt-v4 tie-breaking)
                            Float dMax;
                            if (d01 > d12)
                            {
                                if (d01 > d20) { e0 = v0; e1 = v1; e2 = v2; dMax = d01; }
                                else           { e0 = v2; e1 = v0; e2 = v1; dMax = d20; }
                            }
                            else
                            {
                                if (d12 > d20) { e0 = v1; e1 = v2; e2 = v0; dMax = d12; }
                                else           { e0 = v2; e1 = v0; e2 = v1; dMax = d20; }
                            }
                            Point3f ep0 = pBuf[(nint)e0], ep1 = pBuf[(nint)e1];
                            pMid = (ep0 + ep1) / 2;
                            Float da = dist(ep0, pMid), db = dist(pMid, ep1);
                            if (!(da < dMax && db < dMax))
                                doneTri = true;
                        }

                        if (doneTri)
                        {
                            if (nt >= triCap)
                            {
                                if (triCap >= maxTris)
                                    ErrorExit(loc, "Displace(): mesh exceeded maximum triangle count.");
                                long nextCap = triCap < (1 << 20) ? (long)triCap * 2 : triCap + (long)(triCap >> 1);
                                if (nextCap < 32) nextCap = 32;
                                if (nextCap > maxTris) nextCap = maxTris;
                                int newTriCap = (int)nextCap;
                                triBuf = (int*)NativeMemory.Realloc(triBuf, (nuint)newTriCap * 3u * (nuint)sizeof(int));
                                if (faceIdxBuf != null)
                                    faceIdxBuf = (int*)NativeMemory.Realloc(faceIdxBuf, (nuint)newTriCap * (nuint)sizeof(int));
                                triCap = newTriCap;
                            }
                            nint o = (nint)nt * 3;
                            triBuf[o] = v0;
                            triBuf[o + 1] = v1;
                            triBuf[o + 2] = v2;
                            ++nt;

                            if (sp == 0)
                                break;
                            --sp;
                            v0 = stack[sp].V0;
                            v1 = stack[sp].V1;
                            v2 = stack[sp].V2;
                            depth = stack[sp].Depth;
                            continue;
                        }

                        int vMin = e0 < e1 ? e0 : e1;
                        int vMax = e0 < e1 ? e1 : e0;
                        ulong storedKey = (((ulong)(uint)vMin << 32) | (uint)vMax) + 1;
                        ulong hash = MixBits(storedKey);
                        ulong slot = hash & htMask;
                        int vmid;
                        while (true)
                        {
                            EdgeSlot* slotPtr = ht + slot;
                            ulong k = slotPtr->Key;
                            if (k == storedKey)
                            {
                                vmid = slotPtr->Val;
                                break;
                            }
                            if (k == 0)
                            {
                                if ((htCount + 1) * 20 >= htCap * 13)
                                {
                                    GrowEdgeTable(ref ht, ref htCap, ref htMask);
                                    slot = hash & htMask;
                                    while (ht[slot].Key != 0)
                                        slot = (slot + 1) & htMask;
                                    slotPtr = ht + slot;
                                }

                                if (nv >= vCap)
                                {
                                    if (vCap >= Array.MaxLength)
                                        ErrorExit(loc, "Displace(): mesh exceeded maximum vertex count.");
                                    long nextCap = vCap < (1 << 20) ? (long)vCap * 2 : vCap + (long)(vCap >> 1);
                                    if (nextCap < 32) nextCap = 32;
                                    if (nextCap > Array.MaxLength) nextCap = Array.MaxLength;
                                    int newVCap = (int)nextCap;
                                    pBuf = (Point3f*)NativeMemory.Realloc(pBuf, (nuint)newVCap * (nuint)sizeof(Point3f));
                                    nBuf = (Normal3f*)NativeMemory.Realloc(nBuf, (nuint)newVCap * (nuint)sizeof(Normal3f));
                                    uvBuf = (Point2f*)NativeMemory.Realloc(uvBuf, (nuint)newVCap * (nuint)sizeof(Point2f));
                                    vCap = newVCap;
                                }

                                vmid = nv++;
                                slotPtr->Key = storedKey;
                                slotPtr->Val = vmid;
                                ++htCount;

                                nint idx0 = (nint)e0, idx1 = (nint)e1, idxM = (nint)vmid;
                                pBuf[idxM] = pMid;
                                Normal3f nn = nBuf[idx0] + nBuf[idx1];
                                Float l2 = LengthSquared(nn);
                                if (l2 > 0)
                                    nn /= FMath.Sqrt(l2);
                                nBuf[idxM] = nn;
                                uvBuf[idxM] = (uvBuf[idx0] + uvBuf[idx1]) / 2;
                                break;
                            }
                            slot = (slot + 1) & htMask;
                        }

                        // Push second child (vmid, e1, e2), iterate directly on first child (e0, vmid, e2)
                        int nextDepth = depth + 1;
                        stack[sp].V0 = vmid;
                        stack[sp].V1 = e1;
                        stack[sp].V2 = e2;
                        stack[sp].Depth = nextDepth;
                        ++sp;

                        v0 = e0;
                        v1 = vmid;
                        v2 = e2;
                        depth = nextDepth;
                    }

                    if (faceIdxBuf != null)
                    {
                        int fi = (int)t < origTriCount
                            ? triFaceIndices[(int)t]
                            : quadFaceIndices[((int)t - origTriCount) >> 1];
                        new Span<int>(faceIdxBuf + startNt, nt - startNt).Fill(fi);
                    }
                }
            }

            if (ht != null) { NativeMemory.Free(ht); ht = null; }
            if (oldTris != null) { NativeMemory.Free(oldTris); oldTris = null; }
            outPBuf = pBuf;
            outNBuf = nBuf;
            outUvBuf = uvBuf;
            outTriBuf = triBuf;
            outFaceIdxBuf = faceIdxBuf;
            outNv = nv;
            outNt = nt;
        }
        catch
        {
            if (ht != null) NativeMemory.Free(ht);
            if (oldTris != null) NativeMemory.Free(oldTris);
            if (pBuf != null) NativeMemory.Free(pBuf);
            if (nBuf != null) NativeMemory.Free(nBuf);
            if (uvBuf != null) NativeMemory.Free(uvBuf);
            if (triBuf != null) NativeMemory.Free(triBuf);
            if (faceIdxBuf != null) NativeMemory.Free(faceIdxBuf);
            throw;
        }
    }

    // _displace_ is given the output mesh's positions, normals and uvs and
    // the number of vertices; it updates the positions.
    public unsafe TriQuadMesh Displace(Func<Point3f, Point3f, Float> dist, Float maxDist,
                                       Action<List<Point3f>, List<Normal3f>, List<Point2f>, int> displace,
                                       FileLoc? loc = null)
    {
        DisplaceNative(dist, maxDist, loc,
                       out Point3f* pBuf, out Normal3f* nBuf, out Point2f* uvBuf,
                       out int* triBuf, out int* faceIdxBuf, out int nv, out int nt);

        List<Point3f> outP;
        List<Normal3f> outN;
        List<Point2f> outUV;
        List<int> outTris;
        List<int> outFaceIndices;
        try
        {
            // Stage 2: Materialize exact-sized managed List<T>s one at a time, freeing each native buffer immediately
            outP = CopyNativeToExactList(pBuf, nv);
            NativeMemory.Free(pBuf); pBuf = null;

            outN = CopyNativeToExactList(nBuf, nv);
            NativeMemory.Free(nBuf); nBuf = null;

            outUV = CopyNativeToExactList(uvBuf, nv);
            NativeMemory.Free(uvBuf); uvBuf = null;

            outTris = CopyNativeToExactList(triBuf, nt * 3);
            NativeMemory.Free(triBuf); triBuf = null;

            if (faceIdxBuf != null)
            {
                outFaceIndices = CopyNativeToExactList(faceIdxBuf, nt);
                NativeMemory.Free(faceIdxBuf); faceIdxBuf = null;
            }
            else
            {
                outFaceIndices = [];
            }
        }
        finally
        {
            if (pBuf != null) NativeMemory.Free(pBuf);
            if (nBuf != null) NativeMemory.Free(nBuf);
            if (uvBuf != null) NativeMemory.Free(uvBuf);
            if (triBuf != null) NativeMemory.Free(triBuf);
            if (faceIdxBuf != null) NativeMemory.Free(faceIdxBuf);
        }

        // Stage 3: Displace vertex positions (caller uses ParallelFor)
        displace(outP, outN, outUV, nv);

        // Stage 4: Fast unsafe face-normal accumulation + parallel vertex normal normalization (in-place in outN)
        int finalNv = outP.Count;
        if (outN.Count != finalNv)
        {
            outN = new List<Normal3f>(finalNv);
            CollectionsMarshal.SetCount(outN, finalNv);
        }
        if (finalNv > 0)
        {
            fixed (Point3f* pts = CollectionsMarshal.AsSpan(outP))
            fixed (Normal3f* norms = CollectionsMarshal.AsSpan(outN))
            fixed (int* idx = CollectionsMarshal.AsSpan(outTris))
                ComputeNormalsInPlace(pts, norms, finalNv, idx, outTris.Count);
        }

        return new TriQuadMesh
        {
            p = outP,
            n = outN,
            uv = outUV,
            triIndices = outTris,
            quadIndices = [],
            triFaceIndices = outFaceIndices,
            quadFaceIndices = []
        };
    }

    // Direct exact-array displacement path used by TriangleMesh.CreateFromOwnedArrays:
    // eliminates the redundant multi-GiB List<T> -> T[] copy on large displaced meshes (e.g. kroken 288M tris).
    internal unsafe (Point3f[] p, Normal3f[] n, Point2f[] uv, int[] triIndices, int[]? faceIndices)
        DisplaceToArrays(Func<Point3f, Point3f, Float> dist, Float maxDist,
                         Action<Point3f[], Normal3f[], Point2f[], int> displace,
                         FileLoc? loc = null)
    {
        DisplaceNative(dist, maxDist, loc,
                       out Point3f* pBuf, out Normal3f* nBuf, out Point2f* uvBuf,
                       out int* triBuf, out int* faceIdxBuf, out int nv, out int nt);

        Point3f[] outP;
        Normal3f[] outN;
        Point2f[] outUV;
        int[] outTris;
        int[]? outFaceIndices;
        try
        {
            outP = CopyNativeToExactArray(pBuf, nv);
            NativeMemory.Free(pBuf); pBuf = null;

            outN = CopyNativeToExactArray(nBuf, nv);
            NativeMemory.Free(nBuf); nBuf = null;

            outUV = CopyNativeToExactArray(uvBuf, nv);
            NativeMemory.Free(uvBuf); uvBuf = null;

            outTris = CopyNativeToExactArray(triBuf, nt * 3);
            NativeMemory.Free(triBuf); triBuf = null;

            if (faceIdxBuf != null)
            {
                outFaceIndices = CopyNativeToExactArray(faceIdxBuf, nt);
                NativeMemory.Free(faceIdxBuf); faceIdxBuf = null;
            }
            else
            {
                outFaceIndices = null;
            }
        }
        finally
        {
            if (pBuf != null) NativeMemory.Free(pBuf);
            if (nBuf != null) NativeMemory.Free(nBuf);
            if (uvBuf != null) NativeMemory.Free(uvBuf);
            if (triBuf != null) NativeMemory.Free(triBuf);
            if (faceIdxBuf != null) NativeMemory.Free(faceIdxBuf);
        }

        displace(outP, outN, outUV, nv);

        int finalNv = outP.Length;
        if (outN.Length != finalNv)
            outN = GC.AllocateUninitializedArray<Normal3f>(finalNv);
        if (finalNv > 0)
        {
            fixed (Point3f* pts = outP)
            fixed (Normal3f* norms = outN)
            fixed (int* idx = outTris)
                ComputeNormalsInPlace(pts, norms, finalNv, idx, outTris.Length);
        }

        return (outP, outN, outUV, outTris, outFaceIndices);
    }

    // TriQuadMesh Private Helpers
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void GrowEdgeTable(ref EdgeSlot* ht, ref ulong htCap, ref ulong htMask)
    {
        ulong oldCap = htCap;
        EdgeSlot* oldHt = ht;
        ulong newCap = oldCap << 1;
        ulong newMask = newCap - 1;
        EdgeSlot* newHt = (EdgeSlot*)NativeMemory.AllocZeroed((nuint)newCap, (nuint)sizeof(EdgeSlot));
        for (ulong s = 0; s < oldCap; ++s)
        {
            EdgeSlot entry = oldHt[s];
            if (entry.Key != 0)
            {
                ulong idx = MixBits(entry.Key) & newMask;
                while (newHt[idx].Key != 0)
                    idx = (idx + 1) & newMask;
                newHt[idx] = entry;
            }
        }
        NativeMemory.Free(oldHt);
        ht = newHt;
        htCap = newCap;
        htMask = newMask;
    }

    private static unsafe List<T> CopyNativeToExactList<T>(T* src, int count) where T : unmanaged
    {
        if (count == 0)
            return [];
        List<T> list = new(count);
        CollectionsMarshal.SetCount(list, count);
        long bytes = (long)count * sizeof(T);
        fixed (T* dst = CollectionsMarshal.AsSpan(list))
            Buffer.MemoryCopy(src, dst, bytes, bytes);
        return list;
    }

    private static unsafe T[] CopyNativeToExactArray<T>(T* src, int count) where T : unmanaged
    {
        if (count == 0)
            return [];
        T[] arr = GC.AllocateUninitializedArray<T>(count);
        long bytes = (long)count * sizeof(T);
        fixed (T* dst = arr)
            Buffer.MemoryCopy(src, dst, bytes, bytes);
        return arr;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void AccumulateFaceNormalsRaw(Point3f* pts, Normal3f* norms, int nv, int* idx, int nIdx)
    {
        if (nv <= 0)
            return;
        NativeMemory.Clear(norms, (nuint)nv * (nuint)sizeof(Normal3f));

        if (nIdx < 65536)
        {
            for (nint i = 0; i < nIdx; i += 3)
            {
                int v0 = idx[i], v1 = idx[i + 1], v2 = idx[i + 2];
                Vector3f v10 = pts[(nint)v1] - pts[(nint)v0];
                Vector3f v21 = pts[(nint)v2] - pts[(nint)v1];
                Normal3f vn = new(Cross(v10, v21));
                Float l2 = LengthSquared(vn);
                if (l2 > 0)
                {
                    Float len = FMath.Sqrt(l2);
                    Float vnx = vn.x / len, vny = vn.y / len, vnz = vn.z / len;
                    Normal3f* n0 = norms + (nint)v0;
                    n0->x += vnx; n0->y += vny; n0->z += vnz;
                    Normal3f* n1 = norms + (nint)v1;
                    n1->x += vnx; n1->y += vny; n1->z += vnz;
                    Normal3f* n2 = norms + (nint)v2;
                    n2->x += vnx; n2->y += vny; n2->z += vnz;
                }
            }
        }
        else
        {
            for (nint i = 0; i < nIdx; i += 3)
            {
                int v0 = idx[i], v1 = idx[i + 1], v2 = idx[i + 2];
                Vector3f v10 = pts[(nint)v1] - pts[(nint)v0];
                Vector3f v21 = pts[(nint)v2] - pts[(nint)v1];
                Normal3f vn = new(Cross(v10, v21));
                Float l2 = LengthSquared(vn);
                if (l2 > 0)
                {
                    Float invLen = (Float)1 / FMath.Sqrt(l2);
                    Float vnx = vn.x * invLen, vny = vn.y * invLen, vnz = vn.z * invLen;
                    Normal3f* n0 = norms + (nint)v0;
                    n0->x += vnx; n0->y += vny; n0->z += vnz;
                    Normal3f* n1 = norms + (nint)v1;
                    n1->x += vnx; n1->y += vny; n1->z += vnz;
                    Normal3f* n2 = norms + (nint)v2;
                    n2->x += vnx; n2->y += vny; n2->z += vnz;
                }
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void NormalizeNormalsChunk(Normal3f* np, nint start, nint end)
    {
        for (nint i = start; i < end; ++i)
        {
            Normal3f ni = np[i];
            Float l2 = LengthSquared(ni);
            if (l2 > 0)
            {
                Float len = FMath.Sqrt(l2);
                np[i] = new Normal3f(ni.x / len, ni.y / len, ni.z / len);
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static unsafe void ComputeNormalsInPlace(Point3f* pts, Normal3f* norms, int nv, int* idx, int nIdx)
    {
        if (nv <= 0)
            return;
        AccumulateFaceNormalsRaw(pts, norms, nv, idx, nIdx);

        if (TriangleMesh.CanParallelize(nv))
        {
            nint normsAddr = (nint)norms;
            ParallelFor(0, nv, (long start, long end) =>
                NormalizeNormalsChunk((Normal3f*)normsAddr, (nint)start, (nint)end));
        }
        else
        {
            NormalizeNormalsChunk(norms, 0, nv);
        }
    }
}

public static partial class Util
{
    public static bool WritePLY(string filename, ReadOnlySpan<int> triIndices, ReadOnlySpan<int> quadIndices,
                                ReadOnlySpan<Point3f> p, ReadOnlySpan<Normal3f> n, ReadOnlySpan<Point2f> uv,
                                ReadOnlySpan<int> faceIndices)
    {
        PlyFile? plyFile = PlyFile.Create(filename, PlyStorageMode.Default,
                                          message => Error($"PLY writing error: {message}"));
        if (plyFile == null)
            return false;

        int nVertices = p.Length;
        plyFile.AddElement("vertex", nVertices);
        plyFile.AddScalarProperty("x", PlyType.Float);
        plyFile.AddScalarProperty("y", PlyType.Float);
        plyFile.AddScalarProperty("z", PlyType.Float);
        if (!n.IsEmpty)
        {
            plyFile.AddScalarProperty("nx", PlyType.Float);
            plyFile.AddScalarProperty("ny", PlyType.Float);
            plyFile.AddScalarProperty("nz", PlyType.Float);
        }
        if (!uv.IsEmpty)
        {
            plyFile.AddScalarProperty("u", PlyType.Float);
            plyFile.AddScalarProperty("v", PlyType.Float);
        }

        int nTriangles = triIndices.Length / 3, nQuads = quadIndices.Length / 4;
        if (!faceIndices.IsEmpty)
            CHECK_EQ(faceIndices.Length, nTriangles + nQuads);
        plyFile.AddElement("face", nTriangles + nQuads);
        plyFile.AddListProperty("vertex_indices", PlyType.UInt8, PlyType.Int);
        if (!faceIndices.IsEmpty)
            plyFile.AddScalarProperty("face_indices", PlyType.Int);

        plyFile.WriteHeader();

        for (int i = 0; i < nVertices; ++i)
        {
            plyFile.Write(p[i].x);
            plyFile.Write(p[i].y);
            plyFile.Write(p[i].z);
            if (!n.IsEmpty)
            {
                plyFile.Write(n[i].x);
                plyFile.Write(n[i].y);
                plyFile.Write(n[i].z);
            }
            if (!uv.IsEmpty)
            {
                plyFile.Write(uv[i].x);
                plyFile.Write(uv[i].y);
            }
        }

        for (int i = 0; i < nTriangles; ++i)
        {
            plyFile.Write(3);
            plyFile.Write(triIndices[3 * i]);
            plyFile.Write(triIndices[3 * i + 1]);
            plyFile.Write(triIndices[3 * i + 2]);
            if (!faceIndices.IsEmpty)
                plyFile.Write(faceIndices[i]);
        }
        for (int i = 0; i < nQuads; ++i)
        {
            plyFile.Write(4);
            // Un-swap bilinear patch order [0, 1, 3, 2] back to cyclic PLY order.
            plyFile.Write(quadIndices[4 * i]);
            plyFile.Write(quadIndices[4 * i + 1]);
            plyFile.Write(quadIndices[4 * i + 3]);
            plyFile.Write(quadIndices[4 * i + 2]);
            if (!faceIndices.IsEmpty)
                plyFile.Write(faceIndices[nTriangles + i]);
        }

        plyFile.Close();
        return true;
    }
}
