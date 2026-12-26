// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Quantized 128-byte 8-wide AVX2 MBVH8 with inline SoA leaf blocks (Tri8Verts,
// Tri8Alpha, HotCurve, HotQuad, direct BLAS/TLAS HotInstance, GenericLeaf fallback)
// in NativeMemory, built via flat unmanaged O(1)-scratch in-place parallel Hoare
// SAH + LPT task scheduling and 3-pass lock-free parallel collapse.

#if !PBRT_FLOAT_AS_DOUBLE

using System.Numerics;
using System.Runtime;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// Batch descriptors for zero-object scene ingestion (eliminates per-triangle /
// per-curve / per-quad Shape + Primitive GC allocations).
internal sealed class TriMeshBatch
{
    public readonly TriangleMesh Mesh;
    public readonly Material? Material;
    public readonly Light?[]? AreaLights;
    public readonly MediumInterface MediumInterface;
    public readonly bool HasMediumInterface;
    public readonly FloatTexture? Alpha;
    public readonly int[]? TriSubset;

    public TriMeshBatch(TriangleMesh mesh, Material? material, Light?[]? areaLights,
                        in MediumInterface mediumInterface, bool hasMediumInterface,
                        FloatTexture? alpha, int[]? triSubset = null)
    {
        Mesh = mesh;
        Material = material;
        AreaLights = areaLights;
        MediumInterface = mediumInterface;
        HasMediumInterface = hasMediumInterface;
        Alpha = alpha;
        TriSubset = triSubset;
    }

    public int Count => TriSubset != null ? TriSubset.Length : Mesh.nTriangles;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public int GetTriIndex(int elemIdx) => TriSubset != null ? TriSubset[elemIdx] : elemIdx;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Light? GetAreaLight(int elemIdx) => AreaLights != null ? AreaLights[elemIdx] : null;
}

internal sealed class QuadMeshBatch
{
    public readonly BilinearPatchMesh Mesh;
    public readonly Material? Material;
    public readonly Light?[]? AreaLights;
    public readonly MediumInterface MediumInterface;
    public readonly bool HasMediumInterface;
    public readonly int[]? QuadSubset;

    public QuadMeshBatch(BilinearPatchMesh mesh, Material? material, Light?[]? areaLights,
                         in MediumInterface mediumInterface, bool hasMediumInterface,
                         int[]? quadSubset = null)
    {
        Mesh = mesh;
        Material = material;
        AreaLights = areaLights;
        MediumInterface = mediumInterface;
        HasMediumInterface = hasMediumInterface;
        QuadSubset = quadSubset;
    }

    public int Count => QuadSubset != null ? QuadSubset.Length : Mesh.nPatches;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public int GetBlpIndex(int elemIdx) => QuadSubset != null ? QuadSubset[elemIdx] : elemIdx;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Light? GetAreaLight(int elemIdx) => AreaLights != null ? AreaLights[elemIdx] : null;
}

internal sealed class CurveStyle
{
    public readonly CurveType Type;
    public readonly bool ReverseOrientation;
    public readonly bool IsIdentityTransform;
    public readonly Material? Material;
    public readonly MediumInterface MediumInterface;
    public readonly bool HasMediumInterface;

    public CurveStyle(CurveType type, bool reverseOrientation, bool isIdentityTransform,
                      Material? material, in MediumInterface mediumInterface, bool hasMediumInterface)
    {
        Type = type;
        ReverseOrientation = reverseOrientation;
        IsIdentityTransform = isIdentityTransform;
        Material = material;
        MediumInterface = mediumInterface;
        HasMediumInterface = hasMediumInterface;
    }
}

internal struct CurveParentSegment
{
    public Point3f Cp0, Cp1, Cp2, Cp3;
    public float W0, W1, MaxWidthEps;
    public int SplitDepth; // >= 0: (1 << SplitDepth) uniform sub-segments over [0,1]; -1: single explicit [UMin,UMax]
    public int StyleIdx;
    public float ExplicitUMin, ExplicitUMax;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly int SubCount() => SplitDepth >= 0 ? (1 << SplitDepth) : 1;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public readonly void GetURange(int subIdx, out float uMin, out float uMax)
    {
        if (SplitDepth >= 0)
        {
            float inv = 1f / (1 << SplitDepth);
            uMin = subIdx * inv;
            uMax = (subIdx + 1) * inv;
        }
        else
        {
            uMin = ExplicitUMin;
            uMax = ExplicitUMax;
        }
    }
}

// Static instances need the inverse columns for rays and the forward
// matrix for bounds and winning hits. Keep both at full precision, including
// the homogeneous row, without retaining the other two matrix copies.
internal sealed class StaticInstanceTransform(Transform transform)
{
    private readonly SquareMatrix4 inverseColumns = Transpose(transform.GetInverseMatrix());
    private readonly SquareMatrix4 forward = transform.GetMatrix();
    private readonly bool identity = transform.IsIdentity();

    public Transform Expand() => new(forward, Transpose(inverseColumns));

    public Bounds3f Apply(in Bounds3f bounds) => identity ? bounds : Transform.ApplyBounds(forward, bounds);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Ray ApplyInverse(in Ray ray, ref float tMax) =>
        identity ? ray : Transform.ApplyInverseRayCols(inverseColumns, ray, ref tMax);

    public SurfaceInteraction Apply(in SurfaceInteraction si) =>
        identity ? si : Transform.ApplySurfaceInteractionMatrices(forward, Transpose(inverseColumns), si);
}

internal readonly struct HotInstanceEntry
{
    public readonly MBVH8Tree ChildTree;
    public readonly StaticInstanceTransform RenderFromPrimitive;
    public readonly Bounds3f WorldBounds;

    public HotInstanceEntry(MBVH8Tree childTree, StaticInstanceTransform renderFromPrimitive, Bounds3f worldBounds)
    {
        ChildTree = childTree;
        RenderFromPrimitive = renderFromPrimitive;
        WorldBounds = worldBounds;
    }
}

internal sealed class BVHBatchInput
{
    public readonly List<TriMeshBatch> OpaqueTriBatches = [];
    public readonly List<TriMeshBatch> AlphaTriBatches = [];
    public readonly List<QuadMeshBatch> QuadBatches = [];
    public readonly List<CurveStyle> CurveStyles = [];
    public readonly List<CurveParentSegment> CurveParents = [];
    public readonly List<HotInstanceEntry> Instances = [];
    public readonly List<Primitive> GenericPrimitives = [];
    private Dictionary<CurveStyleKey, int>? curveStyleMap;

    public long TotalPrimitives { get; private set; }

    public void AddTriMesh(TriangleMesh mesh, Material? material, Light?[]? areaLights,
                           in MediumInterface mediumInterface, bool hasMediumInterface,
                           FloatTexture? alpha, int[]? triSubset = null)
    {
        TriMeshBatch b = new(mesh, material, areaLights, in mediumInterface, hasMediumInterface, alpha, triSubset);
        int count = b.Count;
        if (count <= 0)
            return;
        if (alpha == null)
            OpaqueTriBatches.Add(b);
        else
            AlphaTriBatches.Add(b);
        TotalPrimitives += count;
    }

    public void AddQuadMesh(BilinearPatchMesh mesh, Material? material, Light?[]? areaLights,
                            in MediumInterface mediumInterface, bool hasMediumInterface,
                            int[]? quadSubset = null)
    {
        QuadMeshBatch b = new(mesh, material, areaLights, in mediumInterface, hasMediumInterface, quadSubset);
        int count = b.Count;
        if (count <= 0)
            return;
        QuadBatches.Add(b);
        TotalPrimitives += count;
    }

    public int AddCurveStyle(CurveType type, bool reverseOrientation, bool isIdentityTransform,
                             Material? material, in MediumInterface mediumInterface, bool hasMediumInterface)
    {
        CurveStyleKey key = new(type, reverseOrientation, isIdentityTransform,
                                material, mediumInterface, hasMediumInterface);
        curveStyleMap ??= new();
        if (curveStyleMap.TryGetValue(key, out int existing))
            return existing;
        int idx = CurveStyles.Count;
        CurveStyles.Add(new CurveStyle(type, reverseOrientation, isIdentityTransform,
                                       material, in mediumInterface, hasMediumInterface));
        curveStyleMap[key] = idx;
        return idx;
    }

    public void AddCurveParents(ReadOnlySpan<CurveParentSegment> parents, int depth)
    {
        CurveParents.AddRange(parents);
        TotalPrimitives += parents.Length * (1 << depth);
    }

    public void AddCurveParent(Point3f cp0, Point3f cp1, Point3f cp2, Point3f cp3,
                               float w0, float w1, float maxWidthEps, int splitDepth, int styleIdx,
                               float explicitUMin = 0f, float explicitUMax = 1f)
    {
        CurveParentSegment seg = new()
        {
            Cp0 = cp0, Cp1 = cp1, Cp2 = cp2, Cp3 = cp3,
            W0 = w0, W1 = w1, MaxWidthEps = maxWidthEps,
            SplitDepth = splitDepth, StyleIdx = styleIdx,
            ExplicitUMin = explicitUMin, ExplicitUMax = explicitUMax
        };
        CurveParents.Add(seg);
        TotalPrimitives += seg.SubCount();
    }

    public void AddInstance(MBVH8Tree childTree, StaticInstanceTransform renderFromPrimitive, Bounds3f worldBounds)
    {
        Instances.Add(new HotInstanceEntry(childTree, renderFromPrimitive, worldBounds));
        TotalPrimitives += 1;
    }

    public void AddGeneric(Primitive prim)
    {
        GenericPrimitives.Add(prim);
        TotalPrimitives += 1;
    }

    public void MergeFrom(BVHBatchInput other)
    {
        if (other.TotalPrimitives == 0)
            return;
        OpaqueTriBatches.AddRange(other.OpaqueTriBatches);
        AlphaTriBatches.AddRange(other.AlphaTriBatches);
        QuadBatches.AddRange(other.QuadBatches);
        int[]? styleRemap = null;
        if (other.CurveStyles.Count > 0)
        {
            styleRemap = new int[other.CurveStyles.Count];
            for (int i = 0; i < other.CurveStyles.Count; ++i)
            {
                CurveStyle cs = other.CurveStyles[i];
                styleRemap[i] = AddCurveStyle(cs.Type, cs.ReverseOrientation, cs.IsIdentityTransform,
                                              cs.Material, in cs.MediumInterface, cs.HasMediumInterface);
            }
        }
        if (other.CurveParents.Count > 0)
        {
            CurveParents.EnsureCapacity(CurveParents.Count + other.CurveParents.Count);
            bool identityMap = true;
            if (styleRemap != null)
            {
                for (int i = 0; i < styleRemap.Length; ++i)
                    if (styleRemap[i] != i) { identityMap = false; break; }
            }
            if (identityMap)
            {
                CurveParents.AddRange(other.CurveParents);
            }
            else
            {
                foreach (CurveParentSegment seg in CollectionsMarshal.AsSpan(other.CurveParents))
                {
                    CurveParentSegment s = seg;
                    s.StyleIdx = styleRemap![s.StyleIdx];
                    CurveParents.Add(s);
                }
            }
        }
        Instances.AddRange(other.Instances);
        GenericPrimitives.AddRange(other.GenericPrimitives);
        TotalPrimitives += other.TotalPrimitives;
    }

    public void Clear()
    {
        OpaqueTriBatches.Clear();
        OpaqueTriBatches.TrimExcess();
        AlphaTriBatches.Clear();
        AlphaTriBatches.TrimExcess();
        QuadBatches.Clear();
        QuadBatches.TrimExcess();
        CurveStyles.Clear();
        CurveStyles.TrimExcess();
        CurveParents.Clear();
        CurveParents.TrimExcess();
        Instances.Clear();
        Instances.TrimExcess();
        GenericPrimitives.Clear();
        GenericPrimitives.TrimExcess();
        curveStyleMap = null;
        TotalPrimitives = 0;
    }

    private readonly struct TriGroupKey(TriangleMesh mesh, Material? mat, MediumInterface mi,
                                        bool hasMi, FloatTexture? alpha) : IEquatable<TriGroupKey>
    {
        public readonly TriangleMesh Mesh = mesh;
        public readonly Material? Mat = mat;
        public readonly MediumInterface Mi = mi;
        public readonly bool HasMi = hasMi;
        public readonly FloatTexture? Alpha = alpha;

        public bool Equals(TriGroupKey o) =>
            ReferenceEquals(Mesh, o.Mesh) && ReferenceEquals(Mat, o.Mat) &&
            HasMi == o.HasMi && ReferenceEquals(Mi.inside, o.Mi.inside) && ReferenceEquals(Mi.outside, o.Mi.outside) &&
            ReferenceEquals(Alpha, o.Alpha);

        public override bool Equals(object? obj) => obj is TriGroupKey o && Equals(o);
        public override int GetHashCode() =>
            HashCode.Combine(RuntimeHelpers.GetHashCode(Mesh), RuntimeHelpers.GetHashCode(Mat),
                             HasMi, RuntimeHelpers.GetHashCode(Alpha));
    }

    private readonly struct QuadGroupKey(BilinearPatchMesh mesh, Material? mat, MediumInterface mi,
                                         bool hasMi) : IEquatable<QuadGroupKey>
    {
        public readonly BilinearPatchMesh Mesh = mesh;
        public readonly Material? Mat = mat;
        public readonly MediumInterface Mi = mi;
        public readonly bool HasMi = hasMi;

        public bool Equals(QuadGroupKey o) =>
            ReferenceEquals(Mesh, o.Mesh) && ReferenceEquals(Mat, o.Mat) &&
            HasMi == o.HasMi && ReferenceEquals(Mi.inside, o.Mi.inside) && ReferenceEquals(Mi.outside, o.Mi.outside);

        public override bool Equals(object? obj) => obj is QuadGroupKey o && Equals(o);
        public override int GetHashCode() =>
            HashCode.Combine(RuntimeHelpers.GetHashCode(Mesh), RuntimeHelpers.GetHashCode(Mat), HasMi);
    }

    private readonly struct CurveStyleKey(CurveType type, bool rev, bool isId, Material? mat,
                                          MediumInterface mi, bool hasMi) : IEquatable<CurveStyleKey>
    {
        public readonly CurveType Type = type;
        public readonly bool Rev = rev;
        public readonly bool IsId = isId;
        public readonly Material? Mat = mat;
        public readonly MediumInterface Mi = mi;
        public readonly bool HasMi = hasMi;

        public bool Equals(CurveStyleKey o) =>
            Type == o.Type && Rev == o.Rev && IsId == o.IsId && ReferenceEquals(Mat, o.Mat) &&
            HasMi == o.HasMi && ReferenceEquals(Mi.inside, o.Mi.inside) && ReferenceEquals(Mi.outside, o.Mi.outside);

        public override bool Equals(object? obj) => obj is CurveStyleKey o && Equals(o);
        public override int GetHashCode() =>
            HashCode.Combine((int)Type, Rev, IsId, RuntimeHelpers.GetHashCode(Mat), HasMi);
    }

    private sealed class TriGroupAcc
    {
        public readonly List<int> Indices = [];
        public List<Light?>? Lights;
    }

    private sealed class QuadGroupAcc
    {
        public readonly List<int> Indices = [];
        public List<Light?>? Lights;
    }

    // Converts a flat IReadOnlyList<Primitive> (e.g. from unit tests or non-batch callers)
    // into compact batches so new BVHAggregate(prims) also runs on the full AVX2 MBVH8 fast path.
    public static BVHBatchInput FromPrimitives(IReadOnlyList<Primitive> prims)
    {
        BVHBatchInput batch = new();
        int n = prims.Count;
        if (n == 0)
            return batch;

        Dictionary<TriGroupKey, TriGroupAcc>? triGroups = null;
        Dictionary<QuadGroupKey, QuadGroupAcc>? quadGroups = null;
        Dictionary<CurveStyleKey, int>? curveStyleMap = null;

        for (int i = 0; i < n; ++i)
        {
            Primitive p = prims[i];
            if (p is SimplePrimitive sp)
            {
                Shape sh = sp.Shape;
                if (sh is Triangle tri)
                {
                    triGroups ??= new();
                    TriGroupKey key = new(tri.Mesh, sp.Material, default, false, null);
                    if (!triGroups.TryGetValue(key, out TriGroupAcc? acc))
                    {
                        acc = new TriGroupAcc();
                        triGroups[key] = acc;
                    }
                    acc.Indices.Add(tri.TriIndex);
                    if (acc.Lights != null)
                        acc.Lights.Add(null);
                    continue;
                }
                if (sh is BilinearPatch blp)
                {
                    quadGroups ??= new();
                    QuadGroupKey key = new(blp.Mesh, sp.Material, default, false);
                    if (!quadGroups.TryGetValue(key, out QuadGroupAcc? acc))
                    {
                        acc = new QuadGroupAcc();
                        quadGroups[key] = acc;
                    }
                    acc.Indices.Add(blp.BlpIndex);
                    if (acc.Lights != null)
                        acc.Lights.Add(null);
                    continue;
                }
                if (sh is Curve curve && TryAddHotCurve(batch, curve, sp.Material, default, false, ref curveStyleMap))
                    continue;
            }
            else if (p is GeometricPrimitive gp)
            {
                Shape sh = gp.Shape;
                MediumInterface mi = gp.MediumInterface;
                bool hasMi = mi.IsMediumTransition();
                if (sh is Triangle tri)
                {
                    triGroups ??= new();
                    TriGroupKey key = new(tri.Mesh, gp.Material, mi, hasMi, gp.Alpha);
                    if (!triGroups.TryGetValue(key, out TriGroupAcc? acc))
                    {
                        acc = new TriGroupAcc();
                        triGroups[key] = acc;
                    }
                    if (gp.AreaLight != null && acc.Lights == null)
                    {
                        acc.Lights = new List<Light?>(acc.Indices.Count + 1);
                        for (int k = 0; k < acc.Indices.Count; ++k)
                            acc.Lights.Add(null);
                    }
                    acc.Indices.Add(tri.TriIndex);
                    if (acc.Lights != null)
                        acc.Lights.Add(gp.AreaLight);
                    continue;
                }
                if (sh is BilinearPatch blp && gp.Alpha == null)
                {
                    quadGroups ??= new();
                    QuadGroupKey key = new(blp.Mesh, gp.Material, mi, hasMi);
                    if (!quadGroups.TryGetValue(key, out QuadGroupAcc? acc))
                    {
                        acc = new QuadGroupAcc();
                        quadGroups[key] = acc;
                    }
                    if (gp.AreaLight != null && acc.Lights == null)
                    {
                        acc.Lights = new List<Light?>(acc.Indices.Count + 1);
                        for (int k = 0; k < acc.Indices.Count; ++k)
                            acc.Lights.Add(null);
                    }
                    acc.Indices.Add(blp.BlpIndex);
                    if (acc.Lights != null)
                        acc.Lights.Add(gp.AreaLight);
                    continue;
                }
                if (sh is Curve curve && gp.Alpha == null && gp.AreaLight == null &&
                    TryAddHotCurve(batch, curve, gp.Material, mi, hasMi, ref curveStyleMap))
                    continue;
            }
            else if (p is TransformedPrimitive tp &&
                     tp.InnerPrimitive is BVHAggregate childBvh &&
                     childBvh.MBVH is { IsEmpty: false } childTree)
            {
                batch.AddInstance(childTree, new StaticInstanceTransform(tp.RenderFromPrimitive), tp.Bounds());
                continue;
            }

            batch.AddGeneric(p);
        }

        if (triGroups != null)
        {
            foreach (var (key, acc) in triGroups)
            {
                int[]? subset = IsFullIdentityRange(acc.Indices, key.Mesh.nTriangles) ? null : acc.Indices.ToArray();
                Light?[]? lights = acc.Lights != null ? acc.Lights.ToArray() : null;
                batch.AddTriMesh(key.Mesh, key.Mat, lights, in key.Mi, key.HasMi, key.Alpha, subset);
            }
        }
        if (quadGroups != null)
        {
            foreach (var (key, acc) in quadGroups)
            {
                int[]? subset = IsFullIdentityRange(acc.Indices, key.Mesh.nPatches) ? null : acc.Indices.ToArray();
                Light?[]? lights = acc.Lights != null ? acc.Lights.ToArray() : null;
                batch.AddQuadMesh(key.Mesh, key.Mat, lights, in key.Mi, key.HasMi, subset);
            }
        }

        return batch;
    }

    private static bool IsFullIdentityRange(List<int> indices, int fullCount)
    {
        if (indices.Count != fullCount)
            return false;
        ReadOnlySpan<int> span = CollectionsMarshal.AsSpan(indices);
        for (int i = 0; i < fullCount; ++i)
            if (span[i] != i)
                return false;
        return true;
    }

    private static bool TryAddHotCurve(BVHBatchInput batch, Curve curve, Material? mat,
                                       in MediumInterface mi, bool hasMi,
                                       ref Dictionary<CurveStyleKey, int>? styleMap)
    {
        CurveCommon common = curve.Common;
        if (common.type == CurveType.Ribbon || common.transformSwapsHandedness)
            return false;
        if (!MBVH8Tree.IsRigidUniformScale(common.renderFromObject, out float scale))
            return false;

        styleMap ??= new();
        CurveStyleKey key = new(common.type, common.reverseOrientation, common.isIdentityTransform, mat, mi, hasMi);
        if (!styleMap.TryGetValue(key, out int styleIdx))
        {
            styleIdx = batch.AddCurveStyle(common.type, common.reverseOrientation, common.isIdentityTransform,
                                           mat, in mi, hasMi);
            styleMap[key] = styleIdx;
        }

        Point3f p0, p1, p2, p3;
        if (common.isIdentityTransform)
        {
            p0 = common.cpObj[0];
            p1 = common.cpObj[1];
            p2 = common.cpObj[2];
            p3 = common.cpObj[3];
        }
        else
        {
            p0 = common.renderFromObject.Apply(common.cpObj[0]);
            p1 = common.renderFromObject.Apply(common.cpObj[1]);
            p2 = common.renderFromObject.Apply(common.cpObj[2]);
            p3 = common.renderFromObject.Apply(common.cpObj[3]);
        }

        float w0 = common.width[0] * scale;
        float w1 = common.width[1] * scale;
        float maxWidthEps = common.maxWidth * scale * 0.05f;
        batch.AddCurveParent(p0, p1, p2, p3, w0, w1, maxWidthEps, -1, styleIdx, curve.UMin, curve.UMax);
        return true;
    }
}

internal sealed unsafe class MBVH8Tree : IDisposable
{
    // Primitive kinds encoded in top 3 bits of BVHBuildPrim.SourceId / PrimRef.SourceId
    private const byte KIND_GENERIC = 0;
    private const byte KIND_TRI = 1;
    private const byte KIND_TRI_ALPHA = 2;
    private const byte KIND_CURVE = 3;
    private const byte KIND_QUAD = 4;
    private const byte KIND_INSTANCE = 5;

    private const uint SOURCE_MASK = 0x1FFFFFFFu;

    // MBVH8Node ChildType tags (low 4 bits); high 4 bits encode inline primitive count when applicable
    private const byte TAG_EMPTY = 0;
    private const byte TAG_INTERIOR = 1;
    private const byte TAG_TRI8_SINGLE = 2;
    private const byte TAG_TRI8_MULTI = 3;
    private const byte TAG_TRI8_ALPHA_SINGLE = 4;
    private const byte TAG_TRI8_ALPHA_MULTI = 5;
    private const byte TAG_CURVE_SINGLE = 6;
    private const byte TAG_CURVE_MULTI = 7;
    private const byte TAG_QUAD_SINGLE = 8;
    private const byte TAG_QUAD_MULTI = 9;
    private const byte TAG_INSTANCE_SINGLE = 10;
    private const byte TAG_INSTANCE_MULTI = 11;
    private const byte TAG_GENERIC_LEAF = 12;

    // Hit kind tags for deferred SurfaceInteraction materialization
    private const byte HIT_NONE = 0;
    private const byte HIT_TRI = 1;
    private const byte HIT_TRI_ALPHA = 2;
    private const byte HIT_CURVE = 3;
    private const byte HIT_QUAD = 4;
    private const byte HIT_GENERIC = 5;
    private const byte HIT_MIXED_TRI = 6;
    private const byte HIT_MIXED_QUAD = 7;
    private const byte HIT_MIXED_CURVE = 8;

    // FlatBVHNode.Meta flags
    private const uint FLAT_LEAF_BIT = 0x80000000u;
    private const uint FLAT_COLLAPSE_BIT = 1u << 19;

    // ---- Unmanaged Build & Traversal Structs ----

    [StructLayout(LayoutKind.Sequential, Size = 32)]
    internal struct BVHBuildPrim
    {
        public float MinX, MinY, MinZ;
        public uint SourceId;
        public float MaxX, MaxY, MaxZ;
        public int ElemIndex;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static float CentroidAxis(BVHBuildPrim* bp, nint dim)
        {
            float* f = (float*)bp;
            return 0.5f * (f[dim] + f[dim + 4]);
        }
    }

    [StructLayout(LayoutKind.Sequential, Size = 8)]
    internal struct PrimRef
    {
        public uint SourceId;
        public int ElemIndex;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly byte Kind() => (byte)(SourceId >> 29);

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly int SrcIdx() => (int)(SourceId & SOURCE_MASK);
    }

    [StructLayout(LayoutKind.Sequential, Size = 32)]
    private struct FlatBVHNode
    {
        public float MinX, MinY, MinZ;
        public int RightOrFirst; // interior: right child local idx (left == self + 1); leaf: firstPrimOffset in ordered[]
        public float MaxX, MaxY, MaxZ;
        public uint Meta;
    }

    // 128-byte (2 cache lines, 64B-aligned) quantized 8-wide BVH node
    [StructLayout(LayoutKind.Sequential, Size = 128)]
    private struct MBVH8Node
    {
        public fixed float Origin[3];
        public fixed float Scale[3];
        public fixed byte QMinX[8];
        public fixed byte QMinY[8];
        public fixed byte QMinZ[8];
        public fixed byte QMaxX[8];
        public fixed byte QMaxY[8];
        public fixed byte QMaxZ[8];
        public fixed int Child[8];
        public fixed byte ChildType[8];
        public byte ValidMask;
        private fixed byte _pad[15];
    }

    // 288-byte (9 × 32B AVX2 vectors, 64B-aligned array) SoA 8-triangle vertex block
    [StructLayout(LayoutKind.Sequential, Size = 288)]
    private struct Tri8Verts
    {
        public fixed float P0X[8];
        public fixed float P0Y[8];
        public fixed float P0Z[8];
        public fixed float P1X[8];
        public fixed float P1Y[8];
        public fixed float P1Z[8];
        public fixed float P2X[8];
        public fixed float P2Y[8];
        public fixed float P2Z[8];
    }

    [StructLayout(LayoutKind.Sequential, Size = 8)]
    private struct TriHitMeta
    {
        public int BatchIdx;
        public int ElemIndex;
    }

    [StructLayout(LayoutKind.Sequential, Size = 12)]
    private struct Tri8MultiLeaf
    {
        public int FirstBlock;
        public int NumBlocks;
        public int LastBlockCount;
    }

    [StructLayout(LayoutKind.Sequential, Size = 32)]
    private struct Tri8AlphaLane
    {
        public float U0, V0, U1, V1, U2, V2;
        public int BatchIdx; // >= 0: alphaTriBatches[BatchIdx]; < 0: opaqueTriBatches[~BatchIdx] (no alpha test)
        public int ElemIndex;
    }

    // 64-byte (1 cache line, 64B-aligned) SoA pre-blossomed render-space cubic Bezier curve segment
    [StructLayout(LayoutKind.Sequential, Size = 64)]
    private struct HotCurve
    {
        public float X0, X1, X2, X3;
        public float Y0, Y1, Y2, Y3;
        public float Z0, Z1, Z2, Z3;
        public float W0;
        public float W1;
        public float MaxWidthEps;
        public int MetaIdx;
    }

    [StructLayout(LayoutKind.Sequential, Size = 16)]
    private struct HotCurveMeta
    {
        public int ParentIdx;
        public int StyleIdx;
        public float UMin;
        public float UMax;
    }

    [StructLayout(LayoutKind.Sequential, Size = 48)]
    private struct HotCurveParent
    {
        public Point3f Cp0, Cp1, Cp2, Cp3;
    }

    // 64-byte (1 cache line, 64B-aligned) bilinear patch
    [StructLayout(LayoutKind.Sequential, Size = 64)]
    private struct HotQuad
    {
        public Point3f P00;
        public Point3f P10;
        public Point3f P01;
        public Point3f P11;
        public int BatchIdx;
        public int ElemIndex;
        public int BlpIndex;
        private int _pad;
    }

    [StructLayout(LayoutKind.Sequential, Size = 8)]
    private struct HotRangeLeaf
    {
        public int First;
        public int Count;
    }

    [StructLayout(LayoutKind.Sequential, Size = 32)]
    private struct SimdBounds
    {
        public Vector128<float> Min;
        public Vector128<float> Max;

        public static readonly SimdBounds Empty = new()
        {
            Min = Vector128.Create(float.PositiveInfinity),
            Max = Vector128.Create(float.NegativeInfinity)
        };

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void UnionPoint(Vector128<float> p)
        {
            Min = Sse.IsSupported ? Sse.Min(Min, p) : Vector128.Min(Min, p);
            Max = Sse.IsSupported ? Sse.Max(Max, p) : Vector128.Max(Max, p);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void UnionBox(Vector128<float> bMin, Vector128<float> bMax)
        {
            Min = Sse.IsSupported ? Sse.Min(Min, bMin) : Vector128.Min(Min, bMin);
            Max = Sse.IsSupported ? Sse.Max(Max, bMax) : Vector128.Max(Max, bMax);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void UnionWith(in SimdBounds o)
        {
            Min = Sse.IsSupported ? Sse.Min(Min, o.Min) : Vector128.Min(Min, o.Min);
            Max = Sse.IsSupported ? Sse.Max(Max, o.Max) : Vector128.Max(Max, o.Max);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly float SurfaceArea()
        {
            Vector128<float> d = Max - Min;
            float dx = d.GetElement(0), dy = d.GetElement(1), dz = d.GetElement(2);
            return 2f * (dx * dy + dx * dz + dy * dz);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly int MaximumExtent()
        {
            Vector128<float> d = Max - Min;
            float dx = d.GetElement(0), dy = d.GetElement(1), dz = d.GetElement(2);
            return dx > dy ? (dx > dz ? 0 : 2) : (dy > dz ? 1 : 2);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public readonly Bounds3f ToBounds3f() =>
            new(new Point3f(Min.GetElement(0), Min.GetElement(1), Min.GetElement(2)),
                new Point3f(Max.GetElement(0), Max.GetElement(1), Max.GetElement(2)));

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static SimdBounds FromBounds3f(in Bounds3f b) => new()
        {
            Min = Vector128.Create(b.pMin.x, b.pMin.y, b.pMin.z, 0f),
            Max = Vector128.Create(b.pMax.x, b.pMax.y, b.pMax.z, 0f)
        };
    }

    private struct TopNode
    {
        public float MinX, MinY, MinZ, MaxX, MaxY, MaxZ;
        public int Left;  // >= 0: left TopNode idx; < 0: -(taskIdx + 1) pointing to taskTrees[taskIdx]
        public int Right; // right TopNode idx when Left >= 0
        public int SubtreePrims;
        public byte NodeKind;
        public bool IsCollapseLeaf;
    }

    private struct TaskSpec
    {
        public int Start;
        public int Count;
        public int TopNodeIdx;
        public SimdBounds Bounds;
        public SimdBounds CentroidBounds;
    }

    private struct TaskTree
    {
        public FlatBVHNode* Nodes;
        public int Count;
        public int Capacity;
    }

    private readonly struct NodeRef(int taskIdx, int nodeIdx)
    {
        public readonly int TaskIdx = taskIdx; // -1 => TopNode[NodeIdx]; >= 0 => taskTrees[TaskIdx].Nodes[NodeIdx]
        public readonly int NodeIdx = nodeIdx;
    }

    private struct MBVHCounts
    {
        public long NNodes;
        public long NTri8Blocks;
        public long NTri8Meta;
        public long NTri8Multi;
        public long NAlphaBlocks;
        public long NAlphaMulti;
        public long NHotCurves;
        public long NHotCurveMulti;
        public long NHotQuads;
        public long NHotQuadMulti;
        public long NHotInsts;
        public long NHotInstMulti;
        public long NGenericLeaves;
        public long NGenericPrims;

        public void Add(in MBVHCounts o)
        {
            NNodes += o.NNodes;
            NTri8Blocks += o.NTri8Blocks;
            NTri8Meta += o.NTri8Meta;
            NTri8Multi += o.NTri8Multi;
            NAlphaBlocks += o.NAlphaBlocks;
            NAlphaMulti += o.NAlphaMulti;
            NHotCurves += o.NHotCurves;
            NHotCurveMulti += o.NHotCurveMulti;
            NHotQuads += o.NHotQuads;
            NHotQuadMulti += o.NHotQuadMulti;
            NHotInsts += o.NHotInsts;
            NHotInstMulti += o.NHotInstMulti;
            NGenericLeaves += o.NGenericLeaves;
            NGenericPrims += o.NGenericPrims;
        }
    }

    private struct TopSpec
    {
        public int MyNodeIdx;
        public int NChildren;
        public NodeRef C0, C1, C2, C3, C4, C5, C6, C7;
        public int Top0, Top1, Top2, Top3, Top4, Top5, Top6, Top7;
        public int Fr0, Fr1, Fr2, Fr3, Fr4, Fr5, Fr6, Fr7;

        public NodeRef GetChild(int i) => i switch
        {
            0 => C0, 1 => C1, 2 => C2, 3 => C3, 4 => C4, 5 => C5, 6 => C6, _ => C7
        };
        public void SetChild(int i, NodeRef v)
        {
            switch (i)
            {
                case 0: C0 = v; break; case 1: C1 = v; break; case 2: C2 = v; break; case 3: C3 = v; break;
                case 4: C4 = v; break; case 5: C5 = v; break; case 6: C6 = v; break; default: C7 = v; break;
            }
        }
        public int GetTop(int i) => i switch
        {
            0 => Top0, 1 => Top1, 2 => Top2, 3 => Top3, 4 => Top4, 5 => Top5, 6 => Top6, _ => Top7
        };
        public void SetTop(int i, int v)
        {
            switch (i)
            {
                case 0: Top0 = v; break; case 1: Top1 = v; break; case 2: Top2 = v; break; case 3: Top3 = v; break;
                case 4: Top4 = v; break; case 5: Top5 = v; break; case 6: Top6 = v; break; default: Top7 = v; break;
            }
        }
        public int GetFrontier(int i) => i switch
        {
            0 => Fr0, 1 => Fr1, 2 => Fr2, 3 => Fr3, 4 => Fr4, 5 => Fr5, 6 => Fr6, _ => Fr7
        };
        public void SetFrontier(int i, int v)
        {
            switch (i)
            {
                case 0: Fr0 = v; break; case 1: Fr1 = v; break; case 2: Fr2 = v; break; case 3: Fr3 = v; break;
                case 4: Fr4 = v; break; case 5: Fr5 = v; break; case 6: Fr6 = v; break; default: Fr7 = v; break;
            }
        }
    }

    private struct RayTriPrecomp
    {
        public Vector256<float> VOx, VOy, VOz;
        public Vector256<float> VSx, VSy, VSz;
        public Vector256<float> VZero;
        public int Kx, Ky, Kz;
    }

    private struct CurveRayPrecomp
    {
        public Vector128<float> VOx, VOy, VOz;
        public Vector128<float> VEzX, VEzY, VEzZ;
        public float EzX, EzY, EzZ;
        public float RayLen, InvRayLen;
    }

    internal struct HotCurveHit
    {
        public int MetaIdx;
        public float THit;
        public float SegS;
        public float HitWidth;
        public float PtCurveDist2;
        public Point3f Pc;
        public Vector3f Dpcdw;
        public Vector3f Ex, Ey, Ez;
    }

    // Reserve a full fan-out once per branching node. The closest-hit sort
    // temporarily pushes all eight, including the next child to visit.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Span<T> ReserveChildren<T>(Span<T> stack, int count) where T : unmanaged =>
        count <= stack.Length - 8 ? stack : Grow(stack, count);

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static Span<T> Grow<T>(Span<T> stack, int count) where T : unmanaged
    {
        T[] larger = GC.AllocateUninitializedArray<T>(checked(stack.Length * 2));
        stack[..count].CopyTo(larger);
        return larger;
    }

    private struct StackItem
    {
        public int Index;
        public byte Type;
        public float TMin;
    }

    // Pure unmanaged raw hit winner (ZERO managed references -> zero GC write barriers
    // in traversal). Managed tree/transform references are resolved once from instances[InstIndex].
    internal struct RawHit
    {
        public byte HitKind;
        public float THit;
        public int InstIndex; // -1 = hit directly in target tree; >= 0 = index into instances[]
        public Point3f LocalOrigin;
        public Vector3f LocalDir;
        public TriangleIntersection BestTriTi;
        public int BestTriBlockIdx;
        public int BestTriLane;
        public long BestAlphaLaneIdx;
        public HotCurveHit BestCurveHit;
        public BilinearIntersection BestBlpIsect;
        public int BestQuadIdx;
        public PrimRef BestMixedRef;
    }

    private struct SourceSpan
    {
        public byte Kind;
        public int SrcIdx;
        public int BaseOffset;
        public int Count;
    }

    // ---- Instance State (Owned Unmanaged Buffers + Compact Managed Metadata) ----

    public readonly Bounds3f RootBounds;
    public bool IsEmpty => nNodes == 0;
    public int NodeCount => (int)Math.Min(nNodes, int.MaxValue);

    private long nNodes;
    private MBVH8Node* mbvhNodes;

    private Tri8Verts* tri8Verts;
    private uint* tri8BlockMetaBase;
    private uint* tri8TriIndices;     // used when triMetaMode == 0 (single batch, full 32-bit elemIdx) or 1 (<=16 batches, 4+28 bit)
    private TriHitMeta* tri8HitMeta;  // used when triMetaMode == 2 (>16 batches)
    private Tri8MultiLeaf* tri8MultiLeaves;
    private byte triMetaMode;

    private Tri8Verts* tri8AlphaVerts;
    private Tri8AlphaLane* tri8AlphaLanes;
    private Tri8MultiLeaf* tri8AlphaMultiLeaves;

    private HotCurve* hotCurves;
    private HotCurveMeta* hotCurveMeta;
    private HotCurveParent* hotCurveParents;
    private HotRangeLeaf* hotCurveMultiLeaves;

    private HotQuad* hotQuads;
    private HotRangeLeaf* hotQuadMultiLeaves;

    private int* hotInstIndices;
    private HotRangeLeaf* hotInstMultiLeaves;

    private HotRangeLeaf* genericLeaves;
    private PrimRef* genericPrimRefs;
    private long nGenericPrims;

    private readonly TriMeshBatch[] opaqueTriBatches;
    private readonly TriMeshBatch[] alphaTriBatches;
    private readonly QuadMeshBatch[] quadBatches;
    private readonly CurveStyle[] curveStyles;
    private readonly CurveParentSegment[]? mixedCurveParents; // non-null only if a mixed GenericLeaf references KIND_CURVE
    private readonly HotInstanceEntry[] instances;
    private readonly Primitive[] genericPrimitives;

    private readonly bool hasTri8;
    private readonly bool rootIsLeafOnly;
    private readonly int smallAlphaCount;

    private struct FastSlab { }
    private struct SlowSlab { }

    private int disposed;

    // ---- Public / Internal Factory & Cleanup ----

    public static MBVH8Tree Build(BVHBatchInput batch, int maxPrimsInNode, BVHAggregate.SplitMethod splitMethod,
                                  bool allowParallel = true) =>
        new(batch, maxPrimsInNode, splitMethod, allowParallel);

    public static MBVH8Tree BuildFromPrimitives(IReadOnlyList<Primitive> prims, int maxPrimsInNode,
                                                BVHAggregate.SplitMethod splitMethod, bool allowParallel = true) =>
        new(BVHBatchInput.FromPrimitives(prims), maxPrimsInNode, splitMethod, allowParallel);

    public void Dispose()
    {
        ReleaseUnmanaged();
        GC.SuppressFinalize(this);
    }

    ~MBVH8Tree() => ReleaseUnmanaged();

    private void ReleaseUnmanaged()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0)
            return;

        FreeAligned(ref mbvhNodes);
        FreeAligned(ref tri8Verts);
        FreeAligned(ref tri8BlockMetaBase);
        FreeAligned(ref tri8TriIndices);
        FreeAligned(ref tri8HitMeta);
        FreeAligned(ref tri8MultiLeaves);
        FreeAligned(ref tri8AlphaVerts);
        FreeAligned(ref tri8AlphaLanes);
        FreeAligned(ref tri8AlphaMultiLeaves);
        FreeAligned(ref hotCurves);
        FreeAligned(ref hotCurveMeta);
        FreeAligned(ref hotCurveParents);
        FreeAligned(ref hotCurveMultiLeaves);
        FreeAligned(ref hotQuads);
        FreeAligned(ref hotQuadMultiLeaves);
        FreeAligned(ref hotInstIndices);
        FreeAligned(ref hotInstMultiLeaves);
        FreeAligned(ref genericLeaves);
        FreeAligned(ref genericPrimRefs);
    }

    private static void FreeAligned<T>(ref T* ptr) where T : unmanaged
    {
        if (ptr != null)
        {
            NativeMemory.AlignedFree(ptr);
            ptr = null;
        }
    }

    [DllImport("libc", EntryPoint = "madvise")]
    private static extern int LinuxMadvise(void* addr, nuint length, int advice);

    private static void AdviseHugePages(void* ptr, nuint bytes)
    {
        // Linux MADV_HUGEPAGE = 14 on x86-64/ARM64; reduces dTLB misses on multi-GB MBVH8 arrays.
        if (ptr == null || bytes < (2u << 20) || !OperatingSystem.IsLinux())
            return;
        nuint pageSize = (nuint)Math.Max(Environment.SystemPageSize, 4096);
        nuint start = (nuint)ptr & ~(pageSize - 1);
        nuint end = (nuint)ptr + bytes;
        try { _ = LinuxMadvise((void*)start, end - start, 14); } catch { }
    }

    private static T* AllocAligned<T>(long count) where T : unmanaged
    {
        if (count <= 0)
            return null;
        nuint bytes = checked((nuint)count * (nuint)sizeof(T));
        T* ptr = (T*)NativeMemory.AlignedAlloc(bytes, 64);
        AdviseHugePages(ptr, bytes);
        return ptr;
    }

    private static T* AllocAlignedZeroed<T>(long count) where T : unmanaged
    {
        if (count <= 0)
            return null;
        nuint bytes = checked((nuint)count * (nuint)sizeof(T));
        T* ptr = (T*)NativeMemory.AlignedAlloc(bytes, 64);
        AdviseHugePages(ptr, bytes);
        NativeMemory.Clear(ptr, bytes);
        return ptr;
    }

    internal static bool IsRigidUniformScale(Transform xf, out float scale)
    {
        if (xf.IsIdentity())
        {
            scale = 1f;
            return true;
        }
        ref readonly SquareMatrix4 m = ref xf.GetMatrix();
        if (m[3, 0] != 0f || m[3, 1] != 0f || m[3, 2] != 0f || m[3, 3] != 1f)
        {
            scale = 1f;
            return false;
        }
        Vector3f c0 = new(m[0, 0], m[1, 0], m[2, 0]);
        Vector3f c1 = new(m[0, 1], m[1, 1], m[2, 1]);
        Vector3f c2 = new(m[0, 2], m[1, 2], m[2, 2]);
        float s0 = LengthSquared(c0), s1 = LengthSquared(c1), s2 = LengthSquared(c2);
        if (s0 <= 0f || !float.IsFinite(s0))
        {
            scale = 1f;
            return false;
        }
        float tol = 1e-4f * s0;
        if (MathF.Abs(s1 - s0) > tol || MathF.Abs(s2 - s0) > tol ||
            MathF.Abs(Dot(c0, c1)) > tol || MathF.Abs(Dot(c0, c2)) > tol || MathF.Abs(Dot(c1, c2)) > tol)
        {
            scale = 1f;
            return false;
        }
        scale = MathF.Sqrt(s0);
        return true;
    }

    // ---- Constructor: Flat Native In-Place Parallel Hoare BVH Build + 3-Pass MBVH8 Collapse ----

    private MBVH8Tree(BVHBatchInput batch, int maxPrimsInNode, BVHAggregate.SplitMethod splitMethod, bool allowParallel)
    {
        opaqueTriBatches = batch.OpaqueTriBatches.Count > 0 ? batch.OpaqueTriBatches.ToArray() : [];
        alphaTriBatches = batch.AlphaTriBatches.Count > 0 ? batch.AlphaTriBatches.ToArray() : [];
        quadBatches = batch.QuadBatches.Count > 0 ? batch.QuadBatches.ToArray() : [];
        curveStyles = batch.CurveStyles.Count > 0 ? batch.CurveStyles.ToArray() : [];
        instances = batch.Instances.Count > 0 ? batch.Instances.ToArray() : [];
        genericPrimitives = batch.GenericPrimitives.Count > 0 ? batch.GenericPrimitives.ToArray() : [];

        // Select compact 4B vs 8B opaque triangle metadata encoding (handles kroken 288M > 2^28 cleanly!)
        if (opaqueTriBatches.Length == 1)
        {
            triMetaMode = 0; // full 32-bit elemIdx
        }
        else if (opaqueTriBatches.Length > 1 && opaqueTriBatches.Length <= 16)
        {
            int maxCnt = 0;
            for (int i = 0; i < opaqueTriBatches.Length; ++i)
                if (opaqueTriBatches[i].Count > maxCnt) maxCnt = opaqueTriBatches[i].Count;
            triMetaMode = maxCnt < (1 << 28) ? (byte)1 : (byte)2;
        }
        else
        {
            triMetaMode = 2;
        }

        // Build source-span prefix table for parallel lock-free primitive bounds initialization
        List<SourceSpan> spanList = new(
            opaqueTriBatches.Length + alphaTriBatches.Length + quadBatches.Length +
            batch.CurveParents.Count + (instances.Length > 0 ? 1 : 0) + (genericPrimitives.Length > 0 ? 1 : 0));

        long totalPrimsLong = 0;
        for (int i = 0; i < opaqueTriBatches.Length; ++i)
        {
            int c = opaqueTriBatches[i].Count;
            if (c > 0)
            {
                spanList.Add(new SourceSpan { Kind = KIND_TRI, SrcIdx = i, BaseOffset = (int)totalPrimsLong, Count = c });
                totalPrimsLong += c;
            }
        }
        for (int i = 0; i < alphaTriBatches.Length; ++i)
        {
            int c = alphaTriBatches[i].Count;
            if (c > 0)
            {
                spanList.Add(new SourceSpan { Kind = KIND_TRI_ALPHA, SrcIdx = i, BaseOffset = (int)totalPrimsLong, Count = c });
                totalPrimsLong += c;
            }
        }
        for (int i = 0; i < quadBatches.Length; ++i)
        {
            int c = quadBatches[i].Count;
            if (c > 0)
            {
                spanList.Add(new SourceSpan { Kind = KIND_QUAD, SrcIdx = i, BaseOffset = (int)totalPrimsLong, Count = c });
                totalPrimsLong += c;
            }
        }
        CurveParentSegment[] curveParentSegs = batch.CurveParents.Count > 0 ? batch.CurveParents.ToArray() : [];
        for (int i = 0; i < curveParentSegs.Length; ++i)
        {
            int c = curveParentSegs[i].SubCount();
            if (c > 0)
            {
                spanList.Add(new SourceSpan { Kind = KIND_CURVE, SrcIdx = i, BaseOffset = (int)totalPrimsLong, Count = c });
                totalPrimsLong += c;
            }
        }
        if (instances.Length > 0)
        {
            spanList.Add(new SourceSpan { Kind = KIND_INSTANCE, SrcIdx = 0, BaseOffset = (int)totalPrimsLong, Count = instances.Length });
            totalPrimsLong += instances.Length;
        }
        if (genericPrimitives.Length > 0)
        {
            spanList.Add(new SourceSpan { Kind = KIND_GENERIC, SrcIdx = 0, BaseOffset = (int)totalPrimsLong, Count = genericPrimitives.Length });
            totalPrimsLong += genericPrimitives.Length;
        }

        // Release batch lists immediately before allocating large NativeMemory BVH buffers
        batch.Clear();

        if (totalPrimsLong == 0)
        {
            RootBounds = new Bounds3f();
            return;
        }
        CHECK_LE(totalPrimsLong, int.MaxValue);
        int totalPrims = (int)totalPrimsLong;

        // Reclaim dead managed parsing/ingestion/batch arrays before allocating multi-GiB NativeMemory BVH buffers
        if (totalPrims >= 262_144)
        {
            GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
            GC.Collect(2, GCCollectionMode.Aggressive, blocking: true, compacting: true);
        }

        // Copy parent curve control points into unmanaged memory for deferred curve shading
        if (curveParentSegs.Length > 0)
        {
            hotCurveParents = AllocAligned<HotCurveParent>(curveParentSegs.Length);
            for (int i = 0; i < curveParentSegs.Length; ++i)
            {
                hotCurveParents[i] = new HotCurveParent
                {
                    Cp0 = curveParentSegs[i].Cp0,
                    Cp1 = curveParentSegs[i].Cp1,
                    Cp2 = curveParentSegs[i].Cp2,
                    Cp3 = curveParentSegs[i].Cp3
                };
            }
        }

        int nThreads = (allowParallel && ParallelJob.threadPool != null) ? RunningThreads() : 1;
        bool isAllOpaqueTri = alphaTriBatches.Length == 0 && quadBatches.Length == 0 &&
                              curveParentSegs.Length == 0 && instances.Length == 0 && genericPrimitives.Length == 0;
        bool isAllPureTri = quadBatches.Length == 0 && curveParentSegs.Length == 0 &&
                            instances.Length == 0 && genericPrimitives.Length == 0;

        int leafStopThreshold = splitMethod == BVHAggregate.SplitMethod.SAH
            ? (isAllPureTri ? 4 : 1)
            : Math.Max(1, maxPrimsInNode);
        int sahLeafMax = isAllPureTri ? Math.Max(maxPrimsInNode, 8) : Math.Max(1, maxPrimsInNode);

        BVHBuildPrim* bprims = null;
        PrimRef* ordered = null;
        TaskTree[]? taskTrees = null;

        try
        {
            // ---- Step 1: Parallel Bounds Initialization into Flat Unmanaged BVHBuildPrim[] ----
            bprims = AllocAligned<BVHBuildPrim>(totalPrims);
            SourceSpan[]? spans = spanList.ToArray();
            spanList.Clear();
            spanList.TrimExcess();
            SimdBounds rootSimdBounds, rootCentBounds;
            InitBuildPrims(bprims, totalPrims, spans, curveParentSegs, nThreads, out rootSimdBounds, out rootCentBounds);
            spans = null;
            RootBounds = rootSimdBounds.ToBounds3f();

            // ---- Step 2: Binary BVH Construction (O(1)-Scratch In-Place Parallel Hoare SAH / HLBVH / Middle / EqualCounts) ----
            ordered = AllocAligned<PrimRef>(totalPrims);
            TopNode[] topNodes = [];
            NodeRef rootRef;

            if (splitMethod == BVHAggregate.SplitMethod.HLBVH)
            {
                BuildHLBVHFlat(bprims, totalPrims, rootCentBounds, leafStopThreshold, nThreads, ordered,
                               out topNodes, out taskTrees, out rootRef);
                FreeAligned(ref bprims);
            }
            else if (splitMethod == BVHAggregate.SplitMethod.SAH && totalPrims >= 8192 && nThreads > 1)
            {
                // O(1)-scratch in-place parallel Hoare top-split (zero full-size scratch buffer or copy-back)
                List<TopNode> topNodeList = new(256);
                List<TaskSpec> taskList = new(128);
                int maxTopDepth = nThreads >= 24 ? 8 : 6;
                int targetTasks = Math.Clamp(nThreads * 4, 64, 128);

                BuildInPlaceParallelTopSplit(bprims, totalPrims, rootSimdBounds, rootCentBounds,
                                             leafStopThreshold, maxTopDepth, targetTasks, nThreads,
                                             topNodeList, taskList);

                int nTasks = taskList.Count;

                topNodes = topNodeList.ToArray();
                taskTrees = new TaskTree[nTasks];
                TaskSpec[] tasks = taskList.ToArray();

                // LPT descending task sorting (longest/largest subtrees scheduled first)
                int[] lptOrder = new int[nTasks];
                for (int i = 0; i < nTasks; ++i)
                    lptOrder[i] = i;
                Array.Sort(lptOrder, (a, b) => tasks[b].Count.CompareTo(tasks[a].Count));

                nint bprimsAddr = (nint)bprims;
                nint orderedAddr = (nint)ordered;
                ParallelFor(0, nTasks, (long i) =>
                    RunSAHBuildTask((BVHBuildPrim*)bprimsAddr, (PrimRef*)orderedAddr,
                                    tasks, lptOrder[(int)i], leafStopThreshold, sahLeafMax,
                                    isAllOpaqueTri, taskTrees));

                // FREE bprims (9.2 GiB on kroken) IMMEDIATELY before allocating MBVH8!
                FreeAligned(ref bprims);

                if (topNodes.Length > 0)
                {
                    AnalyzeTopTree(topNodes, 0, taskTrees);
                    rootRef = new NodeRef(-1, 0);
                }
                else
                {
                    rootRef = new NodeRef(0, 0);
                }
            }
            else
            {
                // Single-task build (small trees, single-threaded tests, Middle, or EqualCounts)
                taskTrees = new TaskTree[1];
                int initCap = Math.Max(64, (int)(totalPrims * (leafStopThreshold >= 4 ? 0.85 : 2.05)));
                TaskTree tree = new()
                {
                    Nodes = AllocAligned<FlatBVHNode>(initCap),
                    Count = 0,
                    Capacity = initCap
                };
                if (splitMethod == BVHAggregate.SplitMethod.SAH)
                {
                    int* bCounts = stackalloc int[NBuckets];
                    SimdBounds* bBounds = stackalloc SimdBounds[NBuckets];
                    float* costs = stackalloc float[NBuckets - 1];
                    BuildSubtreeSAH(bprims, ordered, 0, totalPrims, rootSimdBounds, rootCentBounds,
                                    leafStopThreshold, sahLeafMax, bCounts, bBounds, costs, ref tree);
                }
                else
                {
                    BuildSubtreeNonSAH(bprims, ordered, 0, totalPrims, rootSimdBounds, rootCentBounds,
                                       leafStopThreshold, splitMethod, ref tree);
                }
                AnalyzeFlatSubtree(tree.Nodes, 0, ordered, isAllOpaqueTri);
                taskTrees[0] = tree;
                FreeAligned(ref bprims);
                rootRef = new NodeRef(0, 0);
            }

            // ---- Step 3: 3-Pass Parallel Lock-Free Collapse into 128B Quantized MBVH8 ----
            BuildMBVH8FromFlat(topNodes, taskTrees, ordered, rootRef, curveParentSegs, totalPrims, nThreads);

            if (genericLeaves != null && curveParentSegs.Length > 0)
                mixedCurveParents = curveParentSegs;
            hasTri8 = tri8Verts != null || tri8AlphaVerts != null;
            bool leafOnly = nNodes == 1;
            if (leafOnly)
            {
                MBVH8Node* root = mbvhNodes;
                byte vm = root->ValidMask;
                for (int i = 0; i < 8; ++i)
                {
                    if ((vm & (1 << i)) != 0 && (root->ChildType[i] & 0x0F) == TAG_INTERIOR)
                    {
                        leafOnly = false;
                        break;
                    }
                }
            }
            rootIsLeafOnly = leafOnly;
            if (leafOnly && mbvhNodes->ValidMask == 1 && mbvhNodes->Child[0] == 0 &&
                (mbvhNodes->ChildType[0] & 0x0F) == TAG_TRI8_ALPHA_SINGLE && totalPrims <= 4)
                smallAlphaCount = mbvhNodes->ChildType[0] >> 4;
        }
        finally
        {
            FreeAligned(ref bprims);
            FreeAligned(ref ordered);
            if (taskTrees != null)
            {
                for (int i = 0; i < taskTrees.Length; ++i)
                    if (taskTrees[i].Nodes != null)
                        NativeMemory.AlignedFree(taskTrees[i].Nodes);
            }
        }
    }

    // Run once, after collapse and before publishing the tree. A batch may
    // have both packed leaves and a mixed leaf that still uses indexed points.
    internal int CompactMeshes()
    {
        HashSet<TriMeshBatch> keep = [];
        for (long i = 0; i < nGenericPrims; ++i)
        {
            PrimRef pr = genericPrimRefs[(nint)i];
            if (pr.Kind() == KIND_TRI)
                keep.Add(opaqueTriBatches[pr.SrcIdx()]);
            else if (pr.Kind() == KIND_TRI_ALPHA)
                keep.Add(alphaTriBatches[pr.SrcIdx()]);
        }
        return Compact(opaqueTriBatches) + Compact(alphaTriBatches);

        int Compact(TriMeshBatch[] batches)
        {
            int count = 0;
            for (int i = 0; i < batches.Length; ++i)
            {
                TriMeshBatch b = batches[i];
                if (b.AreaLights != null || b.Mesh.p.Length == 0 || keep.Contains(b))
                    continue;
                batches[i] = new TriMeshBatch(new TriangleMesh(b.Mesh), b.Material, null,
                                              in b.MediumInterface, b.HasMediumInterface, b.Alpha, b.TriSubset);
                ++count;
            }
            return count;
        }
    }

    // ---- Step 1: Parallel Bounds Initialization ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void InitBuildPrimsChunk(BVHBuildPrim* dst, int totalPrims, int nChunks, int c,
                                     SourceSpan[] spans, CurveParentSegment[] curveParentSegs,
                                     SimdBounds[] chunkBounds, SimdBounds[] chunkCents)
    {
        int start = (int)((long)c * totalPrims / nChunks);
        int end = (int)((long)(c + 1) * totalPrims / nChunks);
        SimdBounds lb = SimdBounds.Empty;
        SimdBounds lcb = SimdBounds.Empty;
        Vector128<float> vHalf = Vector128.Create(0.5f);

        // Binary-search starting span
        int lo = 0, hi = spans.Length - 1;
        while (lo < hi)
        {
            int mid = (lo + hi + 1) >> 1;
            if (spans[mid].BaseOffset <= start)
                lo = mid;
            else
                hi = mid - 1;
        }

        int pos = start;
        for (int si = lo; si < spans.Length && pos < end; ++si)
        {
            ref readonly SourceSpan sp = ref spans[si];
            int spanEnd = sp.BaseOffset + sp.Count;
            int segEnd = Math.Min(end, spanEnd);
            int elemStart = pos - sp.BaseOffset;
            int elemEnd = segEnd - sp.BaseOffset;
            uint sourceId = ((uint)sp.Kind << 29) | (uint)sp.SrcIdx;

            switch (sp.Kind)
            {
                case KIND_TRI:
                case KIND_TRI_ALPHA:
                {
                    TriMeshBatch batch = sp.Kind == KIND_TRI ? opaqueTriBatches[sp.SrcIdx] : alphaTriBatches[sp.SrcIdx];
                    int[] vi = batch.Mesh.vertexIndices;
                    Point3f[] pts = batch.Mesh.p;
                    int[]? subset = batch.TriSubset;
                    fixed (int* pVi = vi)
                    fixed (Point3f* pPts = pts)
                    {
                        for (int e = elemStart; e < elemEnd; ++e, ++pos)
                        {
                            int triIdx = subset != null ? subset[e] : e;
                            nint baseVi = (nint)triIdx * 3;
                            Point3f p0 = pPts[(nint)pVi[baseVi]];
                            Point3f p1 = pPts[(nint)pVi[baseVi + 1]];
                            Point3f p2 = pPts[(nint)pVi[baseVi + 2]];
                            float minX = MathF.Min(p0.x, MathF.Min(p1.x, p2.x));
                            float minY = MathF.Min(p0.y, MathF.Min(p1.y, p2.y));
                            float minZ = MathF.Min(p0.z, MathF.Min(p1.z, p2.z));
                            float maxX = MathF.Max(p0.x, MathF.Max(p1.x, p2.x));
                            float maxY = MathF.Max(p0.y, MathF.Max(p1.y, p2.y));
                            float maxZ = MathF.Max(p0.z, MathF.Max(p1.z, p2.z));
                            BVHBuildPrim* bp = dst + (nint)pos;
                            bp->MinX = minX; bp->MinY = minY; bp->MinZ = minZ; bp->SourceId = sourceId;
                            bp->MaxX = maxX; bp->MaxY = maxY; bp->MaxZ = maxZ; bp->ElemIndex = e;
                            Vector128<float> vMin = Vector128.Create(minX, minY, minZ, 0f);
                            Vector128<float> vMax = Vector128.Create(maxX, maxY, maxZ, 0f);
                            lb.UnionBox(vMin, vMax);
                            lcb.UnionPoint((vMin + vMax) * vHalf);
                        }
                    }
                    break;
                }
                case KIND_QUAD:
                {
                    QuadMeshBatch batch = quadBatches[sp.SrcIdx];
                    int[] vi = batch.Mesh.vertexIndices;
                    Point3f[] pts = batch.Mesh.p;
                    int[]? subset = batch.QuadSubset;
                    fixed (int* pVi = vi)
                    fixed (Point3f* pPts = pts)
                    {
                        for (int e = elemStart; e < elemEnd; ++e, ++pos)
                        {
                            int blpIdx = subset != null ? subset[e] : e;
                            nint baseVi = (nint)blpIdx * 4;
                            Point3f p00 = pPts[(nint)pVi[baseVi]];
                            Point3f p10 = pPts[(nint)pVi[baseVi + 1]];
                            Point3f p01 = pPts[(nint)pVi[baseVi + 2]];
                            Point3f p11 = pPts[(nint)pVi[baseVi + 3]];
                            float minX = MathF.Min(MathF.Min(p00.x, p10.x), MathF.Min(p01.x, p11.x));
                            float minY = MathF.Min(MathF.Min(p00.y, p10.y), MathF.Min(p01.y, p11.y));
                            float minZ = MathF.Min(MathF.Min(p00.z, p10.z), MathF.Min(p01.z, p11.z));
                            float maxX = MathF.Max(MathF.Max(p00.x, p10.x), MathF.Max(p01.x, p11.x));
                            float maxY = MathF.Max(MathF.Max(p00.y, p10.y), MathF.Max(p01.y, p11.y));
                            float maxZ = MathF.Max(MathF.Max(p00.z, p10.z), MathF.Max(p01.z, p11.z));
                            BVHBuildPrim* bp = dst + (nint)pos;
                            bp->MinX = minX; bp->MinY = minY; bp->MinZ = minZ; bp->SourceId = sourceId;
                            bp->MaxX = maxX; bp->MaxY = maxY; bp->MaxZ = maxZ; bp->ElemIndex = e;
                            Vector128<float> vMin = Vector128.Create(minX, minY, minZ, 0f);
                            Vector128<float> vMax = Vector128.Create(maxX, maxY, maxZ, 0f);
                            lb.UnionBox(vMin, vMax);
                            lcb.UnionPoint((vMin + vMax) * vHalf);
                        }
                    }
                    break;
                }
                case KIND_CURVE:
                {
                    ref readonly CurveParentSegment seg = ref curveParentSegs[sp.SrcIdx];
                    Span<Point3f> parentCp = [seg.Cp0, seg.Cp1, seg.Cp2, seg.Cp3];
                    for (int e = elemStart; e < elemEnd; ++e, ++pos)
                    {
                        seg.GetURange(e, out float uMin, out float uMax);
                        Array4<Point3f> cp = CubicBezierControlPoints(parentCp, uMin, uMax);
                        float hw = 0.5f * MathF.Max(Lerp(uMin, seg.W0, seg.W1), Lerp(uMax, seg.W0, seg.W1));
                        float minX = MathF.Min(MathF.Min(cp[0].x, cp[1].x), MathF.Min(cp[2].x, cp[3].x)) - hw;
                        float minY = MathF.Min(MathF.Min(cp[0].y, cp[1].y), MathF.Min(cp[2].y, cp[3].y)) - hw;
                        float minZ = MathF.Min(MathF.Min(cp[0].z, cp[1].z), MathF.Min(cp[2].z, cp[3].z)) - hw;
                        float maxX = MathF.Max(MathF.Max(cp[0].x, cp[1].x), MathF.Max(cp[2].x, cp[3].x)) + hw;
                        float maxY = MathF.Max(MathF.Max(cp[0].y, cp[1].y), MathF.Max(cp[2].y, cp[3].y)) + hw;
                        float maxZ = MathF.Max(MathF.Max(cp[0].z, cp[1].z), MathF.Max(cp[2].z, cp[3].z)) + hw;
                        BVHBuildPrim* bp = dst + (nint)pos;
                        bp->MinX = minX; bp->MinY = minY; bp->MinZ = minZ; bp->SourceId = sourceId;
                        bp->MaxX = maxX; bp->MaxY = maxY; bp->MaxZ = maxZ; bp->ElemIndex = e;
                        Vector128<float> vMin = Vector128.Create(minX, minY, minZ, 0f);
                        Vector128<float> vMax = Vector128.Create(maxX, maxY, maxZ, 0f);
                        lb.UnionBox(vMin, vMax);
                        lcb.UnionPoint((vMin + vMax) * vHalf);
                    }
                    break;
                }
                case KIND_INSTANCE:
                {
                    for (int e = elemStart; e < elemEnd; ++e, ++pos)
                    {
                        Bounds3f b = instances[e].WorldBounds;
                        BVHBuildPrim* bp = dst + (nint)pos;
                        bp->MinX = b.pMin.x; bp->MinY = b.pMin.y; bp->MinZ = b.pMin.z; bp->SourceId = sourceId;
                        bp->MaxX = b.pMax.x; bp->MaxY = b.pMax.y; bp->MaxZ = b.pMax.z; bp->ElemIndex = e;
                        Vector128<float> vMin = Vector128.Create(b.pMin.x, b.pMin.y, b.pMin.z, 0f);
                        Vector128<float> vMax = Vector128.Create(b.pMax.x, b.pMax.y, b.pMax.z, 0f);
                        lb.UnionBox(vMin, vMax);
                        lcb.UnionPoint((vMin + vMax) * vHalf);
                    }
                    break;
                }
                default: // KIND_GENERIC
                {
                    for (int e = elemStart; e < elemEnd; ++e, ++pos)
                    {
                        Bounds3f b = genericPrimitives[e].Bounds();
                        BVHBuildPrim* bp = dst + (nint)pos;
                        bp->MinX = b.pMin.x; bp->MinY = b.pMin.y; bp->MinZ = b.pMin.z; bp->SourceId = sourceId;
                        bp->MaxX = b.pMax.x; bp->MaxY = b.pMax.y; bp->MaxZ = b.pMax.z; bp->ElemIndex = e;
                        Vector128<float> vMin = Vector128.Create(b.pMin.x, b.pMin.y, b.pMin.z, 0f);
                        Vector128<float> vMax = Vector128.Create(b.pMax.x, b.pMax.y, b.pMax.z, 0f);
                        lb.UnionBox(vMin, vMax);
                        lcb.UnionPoint((vMin + vMax) * vHalf);
                    }
                    break;
                }
            }
        }

        chunkBounds[c] = lb;
        chunkCents[c] = lcb;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void InitBuildPrims(BVHBuildPrim* bprims, int totalPrims, SourceSpan[] spans,
                                CurveParentSegment[] curveParentSegs, int nThreads,
                                out SimdBounds rootBounds, out SimdBounds rootCentBounds)
    {
        int nChunks = (totalPrims >= 4096 && nThreads > 1)
            ? Math.Min(nThreads * 8, (totalPrims + 4095) / 4096)
            : 1;
        SimdBounds[] chunkBounds = new SimdBounds[nChunks];
        SimdBounds[] chunkCents = new SimdBounds[nChunks];
        nint bprimsAddr = (nint)bprims;

        if (nChunks > 1)
            ParallelFor(0, nChunks, (long c) =>
                InitBuildPrimsChunk((BVHBuildPrim*)bprimsAddr, totalPrims, nChunks, (int)c,
                                    spans, curveParentSegs, chunkBounds, chunkCents));
        else
            InitBuildPrimsChunk(bprims, totalPrims, nChunks, 0,
                                spans, curveParentSegs, chunkBounds, chunkCents);

        rootBounds = SimdBounds.Empty;
        rootCentBounds = SimdBounds.Empty;
        for (int c = 0; c < nChunks; ++c)
        {
            rootBounds.UnionWith(in chunkBounds[c]);
            rootCentBounds.UnionWith(in chunkCents[c]);
        }
    }

    // ---- Step 2a: O(1)-Scratch In-Place Parallel Hoare Top-Split ----

    private const int NBuckets = 12;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int ComputeBucket(float cx, float cMin, float scale)
    {
        int b = (int)((cx - cMin) * scale);
        if (b < 0) b = 0;
        else if (b >= NBuckets) b = NBuckets - 1;
        return b;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool IsLeftBucket(BVHBuildPrim* bp, nint axis, float cMin, float scale, float splitLimit)
    {
        float* f = (float*)bp;
        float cx = 0.5f * (f[axis] + f[axis + 4]);
        return (cx - cMin) * scale < splitLimit;
    }

    private struct TopWorkItem
    {
        public int TopNodeIdx;
        public int Start;
        public int Count;
        public SimdBounds Bounds;
        public SimdBounds CentroidBounds;
    }

    private struct TopSplitResult
    {
        public bool DidSplit;
        public int LeftCount;
        public SimdBounds LeftBounds;
        public SimdBounds LeftCentBounds;
        public SimdBounds RightBounds;
        public SimdBounds RightCentBounds;
    }

    private struct ChunkPartOut
    {
        public SimdBounds LeftBounds;
        public SimdBounds LeftCentBounds;
        public SimdBounds RightBounds;
        public SimdBounds RightCentBounds;
    }

    private struct SwapRange
    {
        public int Start;
        public int Len;
    }

    private struct SwapJob
    {
        public int A;
        public int B;
        public int Len;
    }

    private sealed class ParallelSplitScratch
    {
        public const int MaxBinChunks = 64;
        public const int MaxHoareChunks = 128;
        public const int MaxSwapJobs = 384;

        public readonly int[][] BinCounts;
        public readonly SimdBounds[][] BinBounds;
        public readonly int[] ChunkStarts = new int[MaxHoareChunks + 1];
        public readonly int[] ChunkLeftCounts = new int[MaxHoareChunks];
        public readonly ChunkPartOut[] ChunkPartBounds = new ChunkPartOut[MaxHoareChunks];
        public readonly SwapRange[] MisR = new SwapRange[MaxHoareChunks];
        public readonly SwapRange[] MisL = new SwapRange[MaxHoareChunks];
        public readonly SwapJob[] SwapJobs = new SwapJob[MaxSwapJobs];

        public ParallelSplitScratch()
        {
            BinCounts = new int[MaxBinChunks][];
            BinBounds = new SimdBounds[MaxBinChunks][];
            for (int c = 0; c < MaxBinChunks; ++c)
            {
                BinCounts[c] = new int[NBuckets];
                BinBounds[c] = new SimdBounds[NBuckets];
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void BuildInPlaceParallelTopSplit(
        BVHBuildPrim* bprims, int totalPrims,
        SimdBounds rootBounds, SimdBounds rootCentBounds,
        int leafStopThreshold, int maxTopDepth, int targetTasks, int nThreads,
        List<TopNode> topNodes, List<TaskSpec> tasks)
    {
        List<TopWorkItem> curLevel = new(targetTasks)
        {
            new TopWorkItem
            {
                TopNodeIdx = 0,
                Start = 0,
                Count = totalPrims,
                Bounds = rootBounds,
                CentroidBounds = rootCentBounds
            }
        };
        topNodes.Add(new TopNode
        {
            MinX = rootBounds.Min.GetElement(0), MinY = rootBounds.Min.GetElement(1), MinZ = rootBounds.Min.GetElement(2),
            MaxX = rootBounds.Max.GetElement(0), MaxY = rootBounds.Max.GetElement(1), MaxZ = rootBounds.Max.GetElement(2),
            Left = -1, Right = -1
        });

        ParallelSplitScratch splitScratch = new();
        List<TopWorkItem> nextLevel = new(targetTasks * 2);
        List<int> medIndices = new(targetTasks);
        TopSplitResult[] levelResults = new TopSplitResult[targetTasks * 2];
        int minSplitCount = Math.Max(leafStopThreshold * 2, 1024);
        nint bprimsAddr = (nint)bprims;

        for (int depth = 0; depth < maxTopDepth && curLevel.Count > 0; ++depth)
        {
            if ((curLevel.Count + tasks.Count) >= targetTasks)
                break;

            nextLevel.Clear();
            medIndices.Clear();
            int curCount = curLevel.Count;
            if (levelResults.Length < curCount)
                levelResults = new TopSplitResult[curCount];

            // Use intra-node O(1)-scratch parallel Hoare when the frontier is narrower than nThreads
            // (any node >= 32K) or for huge skewed outlier nodes once the frontier is wide.
            int largeThreshold = curCount < nThreads
                ? 32768
                : Math.Max(65536, totalPrims / Math.Max(2, nThreads));

            for (int idx = 0; idx < curCount; ++idx)
            {
                TopWorkItem item = curLevel[idx];
                levelResults[idx] = default;
                if (item.Count <= minSplitCount)
                    continue;

                int dim = item.CentroidBounds.MaximumExtent();
                float cMin = item.CentroidBounds.Min.GetElement(dim);
                float cMax = item.CentroidBounds.Max.GetElement(dim);
                float extent = cMax - cMin;
                if (!(extent > 0f))
                    continue;

                if (item.Count >= largeThreshold && nThreads > 1)
                {
                    if (TryParallelInPlaceSAHSplit(bprims, item.Start, item.Count, dim, cMin, extent,
                                                   nThreads, splitScratch,
                                                   out int leftCount,
                                                   out SimdBounds leftB, out SimdBounds leftCB,
                                                   out SimdBounds rightB, out SimdBounds rightCB))
                    {
                        levelResults[idx] = new TopSplitResult
                        {
                            DidSplit = true,
                            LeftCount = leftCount,
                            LeftBounds = leftB,
                            LeftCentBounds = leftCB,
                            RightBounds = rightB,
                            RightCentBounds = rightCB
                        };
                    }
                }
                else
                {
                    medIndices.Add(idx);
                }
            }

            // Split medium frontier nodes concurrently (1 disjoint node per worker, zero inner barriers)
            int medCount = medIndices.Count;
            if (medCount == 1)
            {
                int idx = medIndices[0];
                SplitMediumTopNode(bprims, curLevel[idx], ref levelResults[idx]);
            }
            else if (medCount > 1)
            {
                int[] medOrder = medIndices.ToArray();
                Array.Sort(medOrder, (a, b) => curLevel[b].Count.CompareTo(curLevel[a].Count));
                TopWorkItem[] curArr = curLevel.ToArray();
                ParallelFor(0, medCount, (long s, long e) =>
                {
                    BVHBuildPrim* bp = (BVHBuildPrim*)bprimsAddr;
                    for (long k = s; k < e; ++k)
                    {
                        int idx = medOrder[(int)k];
                        SplitMediumTopNode(bp, in curArr[idx], ref levelResults[idx]);
                    }
                }, chunkSize: 1);
            }

            for (int idx = 0; idx < curCount; ++idx)
            {
                TopWorkItem item = curLevel[idx];
                ref readonly TopSplitResult res = ref levelResults[idx];
                if (!res.DidSplit)
                {
                    RegisterTask(in item, topNodes, tasks);
                    continue;
                }

                int leftIdx = topNodes.Count;
                int rightIdx = leftIdx + 1;
                topNodes.Add(new TopNode
                {
                    MinX = res.LeftBounds.Min.GetElement(0), MinY = res.LeftBounds.Min.GetElement(1), MinZ = res.LeftBounds.Min.GetElement(2),
                    MaxX = res.LeftBounds.Max.GetElement(0), MaxY = res.LeftBounds.Max.GetElement(1), MaxZ = res.LeftBounds.Max.GetElement(2),
                    Left = -1, Right = -1
                });
                topNodes.Add(new TopNode
                {
                    MinX = res.RightBounds.Min.GetElement(0), MinY = res.RightBounds.Min.GetElement(1), MinZ = res.RightBounds.Min.GetElement(2),
                    MaxX = res.RightBounds.Max.GetElement(0), MaxY = res.RightBounds.Max.GetElement(1), MaxZ = res.RightBounds.Max.GetElement(2),
                    Left = -1, Right = -1
                });

                TopNode parent = topNodes[item.TopNodeIdx];
                parent.Left = leftIdx;
                parent.Right = rightIdx;
                topNodes[item.TopNodeIdx] = parent;

                nextLevel.Add(new TopWorkItem
                {
                    TopNodeIdx = leftIdx,
                    Start = item.Start,
                    Count = res.LeftCount,
                    Bounds = res.LeftBounds,
                    CentroidBounds = res.LeftCentBounds
                });
                nextLevel.Add(new TopWorkItem
                {
                    TopNodeIdx = rightIdx,
                    Start = item.Start + res.LeftCount,
                    Count = item.Count - res.LeftCount,
                    Bounds = res.RightBounds,
                    CentroidBounds = res.RightCentBounds
                });
            }

            (curLevel, nextLevel) = (nextLevel, curLevel);
        }

        foreach (TopWorkItem item in curLevel)
            RegisterTask(in item, topNodes, tasks);

        if (tasks.Count == 1 && topNodes.Count == 1)
            topNodes.Clear();
    }

    private static void RegisterTask(in TopWorkItem item, List<TopNode> topNodes, List<TaskSpec> tasks)
    {
        int tIdx = tasks.Count;
        tasks.Add(new TaskSpec
        {
            Start = item.Start,
            Count = item.Count,
            TopNodeIdx = item.TopNodeIdx,
            Bounds = item.Bounds,
            CentroidBounds = item.CentroidBounds
        });
        TopNode tn = topNodes[item.TopNodeIdx];
        tn.Left = -(tIdx + 1);
        tn.Right = -1;
        topNodes[item.TopNodeIdx] = tn;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void SplitMediumTopNode(BVHBuildPrim* bprims, in TopWorkItem item, ref TopSplitResult res)
    {
        int dim = item.CentroidBounds.MaximumExtent();
        float cMin = item.CentroidBounds.Min.GetElement(dim);
        float cMax = item.CentroidBounds.Max.GetElement(dim);
        float extent = cMax - cMin;
        if (extent > 0f &&
            TrySerialInPlaceSAHSplit(bprims, item.Start, item.Count, dim, cMin, extent,
                                     out int leftCount,
                                     out SimdBounds leftB, out SimdBounds leftCB,
                                     out SimdBounds rightB, out SimdBounds rightCB))
        {
            res = new TopSplitResult
            {
                DidSplit = true,
                LeftCount = leftCount,
                LeftBounds = leftB,
                LeftCentBounds = leftCB,
                RightBounds = rightB,
                RightCentBounds = rightCB
            };
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int FindBestSAHBucket(ReadOnlySpan<int> totalCounts, ReadOnlySpan<SimdBounds> totalBounds,
                                         out int leftCount)
    {
        const int NSplits = NBuckets - 1;
        Span<float> costs = stackalloc float[NSplits];
        int countBelow = 0;
        SimdBounds boundBelow = SimdBounds.Empty;
        for (int i = 0; i < NSplits; ++i)
        {
            countBelow += totalCounts[i];
            if (totalCounts[i] > 0)
                boundBelow.UnionWith(in totalBounds[i]);
            costs[i] = countBelow > 0 ? countBelow * boundBelow.SurfaceArea() : 0f;
        }
        int countAbove = 0;
        SimdBounds boundAbove = SimdBounds.Empty;
        for (int i = NSplits - 1; i >= 0; --i)
        {
            countAbove += totalCounts[i + 1];
            if (totalCounts[i + 1] > 0)
                boundAbove.UnionWith(in totalBounds[i + 1]);
            costs[i] += countAbove > 0 ? countAbove * boundAbove.SurfaceArea() : 0f;
        }

        int bestBucket = -1;
        float minCost = float.PositiveInfinity;
        for (int i = 0; i < NSplits; ++i)
        {
            if (costs[i] < minCost)
            {
                minCost = costs[i];
                bestBucket = i;
            }
        }

        leftCount = 0;
        for (int b = 0; b <= bestBucket; ++b)
            leftCount += totalCounts[b];
        return bestBucket;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int HoarePartitionRangeWithBounds(
        BVHBuildPrim* bprims, int rangeStart, int rangeEnd,
        nint axis, float cMin, float scale, float splitLimit,
        out SimdBounds outLB, out SimdBounds outLCB,
        out SimdBounds outRB, out SimdBounds outRCB)
    {
        nint i = rangeStart;
        nint j = rangeEnd;
        SimdBounds lb = SimdBounds.Empty, lcb = SimdBounds.Empty;
        SimdBounds rb = SimdBounds.Empty, rcb = SimdBounds.Empty;
        Vector128<float> vHalf = Vector128.Create(0.5f);

        while (true)
        {
            while (i < j)
            {
                BVHBuildPrim* bp = bprims + i;
                if (!IsLeftBucket(bp, axis, cMin, scale, splitLimit))
                    break;
                Vector128<float> vMin = Vector128.Load(&bp->MinX);
                Vector128<float> vMax = Vector128.Load(&bp->MaxX);
                lb.UnionBox(vMin, vMax);
                lcb.UnionPoint((vMin + vMax) * vHalf);
                ++i;
            }
            while (i < j)
            {
                BVHBuildPrim* bp = bprims + (j - 1);
                if (IsLeftBucket(bp, axis, cMin, scale, splitLimit))
                    break;
                --j;
                Vector128<float> vMin = Vector128.Load(&bp->MinX);
                Vector128<float> vMax = Vector128.Load(&bp->MaxX);
                rb.UnionBox(vMin, vMax);
                rcb.UnionPoint((vMin + vMax) * vHalf);
            }
            if (i >= j)
                break;
            --j;
            BVHBuildPrim* pi = bprims + i;
            BVHBuildPrim* pj = bprims + j;
            Vector128<float> iMin = Vector128.Load(&pi->MinX);
            Vector128<float> iMax = Vector128.Load(&pi->MaxX);
            Vector128<float> jMin = Vector128.Load(&pj->MinX);
            Vector128<float> jMax = Vector128.Load(&pj->MaxX);
            Vector128.Store(jMin, &pi->MinX);
            Vector128.Store(jMax, &pi->MaxX);
            Vector128.Store(iMin, &pj->MinX);
            Vector128.Store(iMax, &pj->MaxX);
            lb.UnionBox(jMin, jMax);
            lcb.UnionPoint((jMin + jMax) * vHalf);
            rb.UnionBox(iMin, iMax);
            rcb.UnionPoint((iMin + iMax) * vHalf);
            ++i;
        }

        outLB = lb;
        outLCB = lcb;
        outRB = rb;
        outRCB = rcb;
        return (int)(i - rangeStart);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static bool TrySerialInPlaceSAHSplit(
        BVHBuildPrim* bprims, int start, int count,
        int dim, float cMin, float extent,
        out int leftCount,
        out SimdBounds leftBounds, out SimdBounds leftCentBounds,
        out SimdBounds rightBounds, out SimdBounds rightCentBounds)
    {
        Span<int> bCounts = stackalloc int[NBuckets];
        Span<SimdBounds> bBounds = stackalloc SimdBounds[NBuckets];
        bCounts.Clear();
        for (int b = 0; b < NBuckets; ++b)
            bBounds[b] = SimdBounds.Empty;

        float scale = NBuckets / extent;
        nint axis = dim;
        for (nint i = start, e = (nint)start + count; i < e; ++i)
        {
            BVHBuildPrim* bp = bprims + i;
            int b = ComputeBucket(BVHBuildPrim.CentroidAxis(bp, axis), cMin, scale);
            bCounts[b]++;
            bBounds[b].UnionBox(Vector128.Load(&bp->MinX), Vector128.Load(&bp->MaxX));
        }

        int bestBucket = FindBestSAHBucket(bCounts, bBounds, out int expectedLeft);
        if (bestBucket < 0 || expectedLeft == 0 || expectedLeft == count)
        {
            leftCount = 0;
            leftBounds = leftCentBounds = rightBounds = rightCentBounds = SimdBounds.Empty;
            return false;
        }

        float splitLimit = bestBucket + 1;
        leftCount = HoarePartitionRangeWithBounds(
            bprims, start, start + count, axis, cMin, scale, splitLimit,
            out leftBounds, out leftCentBounds, out rightBounds, out rightCentBounds);

        if (leftCount == 0 || leftCount == count)
        {
            leftBounds = leftCentBounds = rightBounds = rightCentBounds = SimdBounds.Empty;
            return false;
        }
        return true;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void BinInPlaceChunk(BVHBuildPrim* bprims, int start, int count, int nChunks, int c,
                                        int dim, float cMin, float scale, ParallelSplitScratch scratch)
    {
        int cStart = start + (int)((long)c * count / nChunks);
        int cEnd = start + (int)((long)(c + 1) * count / nChunks);
        int[] cnt = scratch.BinCounts[c];
        SimdBounds[] bnd = scratch.BinBounds[c];
        Array.Clear(cnt, 0, NBuckets);
        for (int b = 0; b < NBuckets; ++b)
            bnd[b] = SimdBounds.Empty;

        nint axis = dim;
        for (nint i = cStart; i < cEnd; ++i)
        {
            BVHBuildPrim* bp = bprims + i;
            int b = ComputeBucket(BVHBuildPrim.CentroidAxis(bp, axis), cMin, scale);
            cnt[b]++;
            bnd[b].UnionBox(Vector128.Load(&bp->MinX), Vector128.Load(&bp->MaxX));
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void HoarePartitionChunk(BVHBuildPrim* bprims, int c, nint axis,
                                            float cMin, float scale, float splitLimit,
                                            ParallelSplitScratch scratch)
    {
        int cStart = scratch.ChunkStarts[c];
        int cEnd = scratch.ChunkStarts[c + 1];
        scratch.ChunkLeftCounts[c] = HoarePartitionRangeWithBounds(
            bprims, cStart, cEnd, axis, cMin, scale, splitLimit,
            out SimdBounds lb, out SimdBounds lcb, out SimdBounds rb, out SimdBounds rcb);
        scratch.ChunkPartBounds[c] = new ChunkPartOut
        {
            LeftBounds = lb,
            LeftCentBounds = lcb,
            RightBounds = rb,
            RightCentBounds = rcb
        };
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void SwapBuildPrimRange(BVHBuildPrim* bprims, SwapJob job)
    {
        BVHBuildPrim* pa = bprims + (nint)job.A;
        BVHBuildPrim* pb = bprims + (nint)job.B;
        nint len = job.Len;
        if (Avx.IsSupported)
        {
            float* fa = (float*)pa;
            float* fb = (float*)pb;
            nint nFloats = len * 8;
            for (nint k = 0; k < nFloats; k += 8)
            {
                Vector256<float> va = Avx.LoadVector256(fa + k);
                Vector256<float> vb = Avx.LoadVector256(fb + k);
                Avx.Store(fa + k, vb);
                Avx.Store(fb + k, va);
            }
        }
        else
        {
            for (nint k = 0; k < len; ++k)
                (pa[k], pb[k]) = (pb[k], pa[k]);
        }
    }

    internal static int PartitionForTesting(Span<BVHBuildPrim> primitives, float min, float extent)
    {
        fixed (BVHBuildPrim* p = primitives)
        {
            CHECK(TryParallelInPlaceSAHSplit(p, 0, primitives.Length, 0, min, extent, 4,
                  new ParallelSplitScratch(), out int left, out _, out _, out _, out _));
            return left;
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static bool TryParallelInPlaceSAHSplit(
        BVHBuildPrim* bprims, int start, int count,
        int dim, float cMin, float extent, int nThreads,
        ParallelSplitScratch scratch,
        out int leftCount,
        out SimdBounds leftBounds, out SimdBounds leftCentBounds,
        out SimdBounds rightBounds, out SimdBounds rightCentBounds)
    {
        if (count < 32768 || nThreads <= 1)
            return TrySerialInPlaceSAHSplit(bprims, start, count, dim, cMin, extent,
                                            out leftCount, out leftBounds, out leftCentBounds,
                                            out rightBounds, out rightCentBounds);

        float scale = NBuckets / extent;
        nint bprimsAddr = (nint)bprims;

        // Step A: Parallel 12-bucket SAH binning (O(1) scratch)
        int nBinChunks = Math.Clamp(count / 16384, 16, ParallelSplitScratch.MaxBinChunks);
        ParallelFor(0, nBinChunks, (long s, long e) =>
        {
            BVHBuildPrim* bp = (BVHBuildPrim*)bprimsAddr;
            for (long c = s; c < e; ++c)
                BinInPlaceChunk(bp, start, count, nBinChunks, (int)c, dim, cMin, scale, scratch);
        }, chunkSize: 1);

        Span<int> totalCounts = stackalloc int[NBuckets];
        Span<SimdBounds> totalBounds = stackalloc SimdBounds[NBuckets];
        totalCounts.Clear();
        for (int b = 0; b < NBuckets; ++b)
            totalBounds[b] = SimdBounds.Empty;
        for (int c = 0; c < nBinChunks; ++c)
        {
            int[] cc = scratch.BinCounts[c];
            SimdBounds[] cb = scratch.BinBounds[c];
            for (int b = 0; b < NBuckets; ++b)
            {
                totalCounts[b] += cc[b];
                if (cc[b] > 0)
                    totalBounds[b].UnionWith(in cb[b]);
            }
        }

        int bestBucket = FindBestSAHBucket(totalCounts, totalBounds, out int expectedLeft);
        if (bestBucket < 0 || expectedLeft == 0 || expectedLeft == count)
        {
            leftCount = 0;
            leftBounds = leftCentBounds = rightBounds = rightCentBounds = SimdBounds.Empty;
            return false;
        }

        // Pass 1: Parallel chunk-local in-place Hoare partition + simultaneous child bounds
        int nChunks = Math.Clamp(count / 16384, 16, ParallelSplitScratch.MaxHoareChunks);
        int[] chunkStarts = scratch.ChunkStarts;
        for (int c = 0; c <= nChunks; ++c)
            chunkStarts[c] = start + (int)((long)c * count / nChunks);

        nint axis = dim;
        float splitLimit = bestBucket + 1;
        ParallelFor(0, nChunks, (long s, long e) =>
        {
            BVHBuildPrim* bp = (BVHBuildPrim*)bprimsAddr;
            for (long c = s; c < e; ++c)
                HoarePartitionChunk(bp, (int)c, axis, cMin, scale, splitLimit, scratch);
        }, chunkSize: 1);

        // Reduce global left count and child bounds across chunks
        int[] chunkLeftCounts = scratch.ChunkLeftCounts;
        ChunkPartOut[] chunkPartBounds = scratch.ChunkPartBounds;
        int totalLeft = 0;
        leftBounds = SimdBounds.Empty;
        leftCentBounds = SimdBounds.Empty;
        rightBounds = SimdBounds.Empty;
        rightCentBounds = SimdBounds.Empty;
        for (int c = 0; c < nChunks; ++c)
        {
            totalLeft += chunkLeftCounts[c];
            ref readonly ChunkPartOut po = ref chunkPartBounds[c];
            leftBounds.UnionWith(in po.LeftBounds);
            leftCentBounds.UnionWith(in po.LeftCentBounds);
            rightBounds.UnionWith(in po.RightBounds);
            rightCentBounds.UnionWith(in po.RightCentBounds);
        }

        leftCount = totalLeft;
        if (totalLeft == 0 || totalLeft == count)
        {
            leftBounds = leftCentBounds = rightBounds = rightCentBounds = SimdBounds.Empty;
            return false;
        }

        // Collect contiguous misplaced ranges:
        //   misR: right-classified elements in [start, mid) -> [chunkSplit, min(chunkEnd, mid))
        //   misL: left-classified elements in [mid, end)    -> [max(chunkStart, mid), chunkSplit)
        int mid = start + totalLeft;
        SwapRange[] misR = scratch.MisR;
        SwapRange[] misL = scratch.MisL;
        int nMisR = 0, nMisL = 0;
        int totMis = 0;
        for (int c = 0; c < nChunks; ++c)
        {
            int s = chunkStarts[c];
            int e = chunkStarts[c + 1];
            int m = s + chunkLeftCounts[c];
            if (m < mid)
            {
                int rEnd = Math.Min(e, mid);
                if (rEnd > m)
                {
                    int len = rEnd - m;
                    misR[nMisR++] = new SwapRange { Start = m, Len = len };
                    totMis += len;
                }
            }
            if (m > mid)
            {
                int lStart = Math.Max(s, mid);
                if (m > lStart)
                    misL[nMisL++] = new SwapRange { Start = lStart, Len = m - lStart };
            }
        }

        if (totMis == 0)
            return true;

        // Match misplaced ranges into disjoint bounded-size swap jobs (nJobs <= 128 + 128 = 256 < 384)
        SwapJob[] swapJobs = scratch.SwapJobs;
        int nJobs = 0;
        int kMaxJob = Math.Max(4096, (int)(((long)totMis + 127) / 128));
        int ir = 0, il = 0, rOff = 0, lOff = 0;
        while (ir < nMisR && il < nMisL)
        {
            int rRem = misR[ir].Len - rOff;
            int lRem = misL[il].Len - lOff;
            int take = Math.Min(Math.Min(rRem, lRem), kMaxJob);
            swapJobs[nJobs++] = new SwapJob
            {
                A = misR[ir].Start + rOff,
                B = misL[il].Start + lOff,
                Len = take
            };
            rOff += take;
            lOff += take;
            if (rOff == misR[ir].Len)
            {
                ++ir;
                rOff = 0;
            }
            if (lOff == misL[il].Len)
            {
                ++il;
                lOff = 0;
            }
        }
        CHECK(ir == nMisR && il == nMisL);

        // Pass 2: Parallel in-place AVX2 32B disjoint range swaps (zero full-size scratch!)
        if (nJobs == 1)
        {
            SwapBuildPrimRange(bprims, swapJobs[0]);
        }
        else if (nJobs > 1)
        {
            ParallelFor(0, nJobs, (long s, long e) =>
            {
                BVHBuildPrim* bp = (BVHBuildPrim*)bprimsAddr;
                for (long j = s; j < e; ++j)
                    SwapBuildPrimRange(bp, swapJobs[(int)j]);
            }, chunkSize: 1);
        }

        return true;
    }

    // ---- Step 2b: Task-Local Unmanaged SAH Subtree Build (SIMD 12-Bucket + In-Place Hoare) ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void RunSAHBuildTask(BVHBuildPrim* bprims, PrimRef* ordered,
                                        TaskSpec[] tasks, int tIdx, int leafStopThreshold, int sahLeafMax,
                                        bool isAllOpaqueTri, TaskTree[] taskTrees)
    {
        ref readonly TaskSpec ts = ref tasks[tIdx];
        int initCap = Math.Max(64, (int)(ts.Count * (leafStopThreshold >= 4 ? 0.85 : 2.05)));
        TaskTree tree = new()
        {
            Nodes = AllocAligned<FlatBVHNode>(initCap),
            Count = 0,
            Capacity = initCap
        };
        int* bCounts = stackalloc int[NBuckets];
        SimdBounds* bBounds = stackalloc SimdBounds[NBuckets];
        float* costs = stackalloc float[NBuckets - 1];
        BuildSubtreeSAH(bprims, ordered, ts.Start, ts.Count, ts.Bounds, ts.CentroidBounds,
                        leafStopThreshold, sahLeafMax, bCounts, bBounds, costs, ref tree);
        AnalyzeFlatSubtree(tree.Nodes, 0, ordered, isAllOpaqueTri);
        taskTrees[tIdx] = tree;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int AllocFlatNode(ref TaskTree tree)
    {
        int idx = tree.Count;
        if (idx >= tree.Capacity)
        {
            long nextCap = tree.Capacity + Math.Max(64L, tree.Capacity >> 1);
            if (nextCap > int.MaxValue) nextCap = int.MaxValue;
            nuint newBytes = checked((nuint)nextCap * (nuint)sizeof(FlatBVHNode));
            FlatBVHNode* grown = (FlatBVHNode*)NativeMemory.AlignedAlloc(newBytes, 64);
            long copyBytes = (long)tree.Count * sizeof(FlatBVHNode);
            Buffer.MemoryCopy(tree.Nodes, grown, (long)newBytes, copyBytes);
            NativeMemory.AlignedFree(tree.Nodes);
            tree.Nodes = grown;
            tree.Capacity = (int)nextCap;
        }
        tree.Count = idx + 1;
        return idx;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int MakeFlatLeaf(BVHBuildPrim* bprims, PrimRef* ordered,
                                    int start, int count, in SimdBounds bounds, ref TaskTree tree)
    {
        int nodeIdx = AllocFlatNode(ref tree);
        FlatBVHNode* node = tree.Nodes + nodeIdx;
        node->MinX = bounds.Min.GetElement(0);
        node->MinY = bounds.Min.GetElement(1);
        node->MinZ = bounds.Min.GetElement(2);
        node->MaxX = bounds.Max.GetElement(0);
        node->MaxY = bounds.Max.GetElement(1);
        node->MaxZ = bounds.Max.GetElement(2);
        node->RightOrFirst = start;
        node->Meta = FLAT_LEAF_BIT | (uint)count;

        for (nint i = start, e = (nint)start + count; i < e; ++i)
        {
            BVHBuildPrim* bp = bprims + i;
            ordered[i] = new PrimRef { SourceId = bp->SourceId, ElemIndex = bp->ElemIndex };
        }
        return nodeIdx;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int BuildSubtreeSAH(BVHBuildPrim* bprims, PrimRef* ordered,
                                       int start, int count, SimdBounds bounds, SimdBounds centBounds,
                                       int leafStopThreshold, int sahLeafMax,
                                       int* bCounts, SimdBounds* bBounds, float* costs, ref TaskTree tree)
    {
        if (count <= leafStopThreshold)
            return MakeFlatLeaf(bprims, ordered, start, count, in bounds, ref tree);

        int dim = centBounds.MaximumExtent();
        float cMin = centBounds.Min.GetElement(dim);
        float cMax = centBounds.Max.GetElement(dim);
        float extent = cMax - cMin;
        if (!(extent > 0f))
            return MakeFlatLeaf(bprims, ordered, start, count, in bounds, ref tree);

        int mid;
        SimdBounds leftB = SimdBounds.Empty, leftCB = SimdBounds.Empty;
        SimdBounds rightB = SimdBounds.Empty, rightCB = SimdBounds.Empty;
        Vector128<float> vHalf = Vector128.Create(0.5f);

        if (count <= 4)
        {
            mid = count >> 1;
            QuickSelectPrim(bprims + (nint)start, count, mid, dim);
            for (nint i = start, e = (nint)start + mid; i < e; ++i)
            {
                Vector128<float> vMin = Vector128.Load(&bprims[i].MinX);
                Vector128<float> vMax = Vector128.Load(&bprims[i].MaxX);
                leftB.UnionBox(vMin, vMax);
                leftCB.UnionPoint((vMin + vMax) * vHalf);
            }
            for (nint i = (nint)start + mid, e = (nint)start + count; i < e; ++i)
            {
                Vector128<float> vMin = Vector128.Load(&bprims[i].MinX);
                Vector128<float> vMax = Vector128.Load(&bprims[i].MaxX);
                rightB.UnionBox(vMin, vMax);
                rightCB.UnionPoint((vMin + vMax) * vHalf);
            }
        }
        else
        {
            for (int b = 0; b < NBuckets; ++b)
            {
                bCounts[b] = 0;
                bBounds[b] = SimdBounds.Empty;
            }

            float scale = NBuckets / extent;
            nint axis = dim;
            for (nint i = start, e = (nint)start + count; i < e; ++i)
            {
                BVHBuildPrim* bp = bprims + i;
                int b = ComputeBucket(BVHBuildPrim.CentroidAxis(bp, axis), cMin, scale);
                bCounts[b]++;
                bBounds[b].UnionBox(Vector128.Load(&bp->MinX), Vector128.Load(&bp->MaxX));
            }

            const int NSplits = NBuckets - 1;
            int countBelow = 0;
            SimdBounds boundBelow = SimdBounds.Empty;
            for (int i = 0; i < NSplits; ++i)
            {
                countBelow += bCounts[i];
                if (bCounts[i] > 0)
                    boundBelow.UnionWith(in bBounds[i]);
                costs[i] = countBelow > 0 ? countBelow * boundBelow.SurfaceArea() : 0f;
            }
            int countAbove = 0;
            SimdBounds boundAbove = SimdBounds.Empty;
            for (int i = NSplits - 1; i >= 0; --i)
            {
                countAbove += bCounts[i + 1];
                if (bCounts[i + 1] > 0)
                    boundAbove.UnionWith(in bBounds[i + 1]);
                costs[i] += countAbove > 0 ? countAbove * boundAbove.SurfaceArea() : 0f;
            }

            int bestBucket = -1;
            float minCost = float.PositiveInfinity;
            for (int i = 0; i < NSplits; ++i)
            {
                if (costs[i] < minCost)
                {
                    minCost = costs[i];
                    bestBucket = i;
                }
            }

            float leafCost = count;
            float parentArea = bounds.SurfaceArea();
            float sahCost = parentArea > 0f ? (0.5f + minCost / parentArea) : float.PositiveInfinity;
            if (count <= sahLeafMax && !(sahCost < leafCost))
                return MakeFlatLeaf(bprims, ordered, start, count, in bounds, ref tree);

            // In-place Hoare partition + simultaneous left/right bounds accumulation
            nint lo = start;
            nint hi = (nint)start + count - 1;
            while (true)
            {
                while (lo <= hi && ComputeBucket(BVHBuildPrim.CentroidAxis(bprims + lo, axis), cMin, scale) <= bestBucket)
                {
                    Vector128<float> vMin = Vector128.Load(&bprims[lo].MinX);
                    Vector128<float> vMax = Vector128.Load(&bprims[lo].MaxX);
                    leftB.UnionBox(vMin, vMax);
                    leftCB.UnionPoint((vMin + vMax) * vHalf);
                    ++lo;
                }
                while (lo <= hi && ComputeBucket(BVHBuildPrim.CentroidAxis(bprims + hi, axis), cMin, scale) > bestBucket)
                {
                    Vector128<float> vMin = Vector128.Load(&bprims[hi].MinX);
                    Vector128<float> vMax = Vector128.Load(&bprims[hi].MaxX);
                    rightB.UnionBox(vMin, vMax);
                    rightCB.UnionPoint((vMin + vMax) * vHalf);
                    --hi;
                }
                if (lo >= hi)
                    break;
                BVHBuildPrim tmp = bprims[lo];
                bprims[lo] = bprims[hi];
                bprims[hi] = tmp;
                Vector128<float> vMinL = Vector128.Load(&bprims[lo].MinX);
                Vector128<float> vMaxL = Vector128.Load(&bprims[lo].MaxX);
                leftB.UnionBox(vMinL, vMaxL);
                leftCB.UnionPoint((vMinL + vMaxL) * vHalf);
                Vector128<float> vMinR = Vector128.Load(&bprims[hi].MinX);
                Vector128<float> vMaxR = Vector128.Load(&bprims[hi].MaxX);
                rightB.UnionBox(vMinR, vMaxR);
                rightCB.UnionPoint((vMinR + vMaxR) * vHalf);
                ++lo;
                --hi;
            }

            mid = (int)(lo - start);
            if (mid == 0 || mid == count)
            {
                // Degenerate bucket split fallback -> equal split
                mid = count >> 1;
                QuickSelectPrim(bprims + (nint)start, count, mid, dim);
                leftB = leftCB = rightB = rightCB = SimdBounds.Empty;
                for (nint i = start, e = (nint)start + mid; i < e; ++i)
                {
                    Vector128<float> vMin = Vector128.Load(&bprims[i].MinX);
                    Vector128<float> vMax = Vector128.Load(&bprims[i].MaxX);
                    leftB.UnionBox(vMin, vMax);
                    leftCB.UnionPoint((vMin + vMax) * vHalf);
                }
                for (nint i = (nint)start + mid, e = (nint)start + count; i < e; ++i)
                {
                    Vector128<float> vMin = Vector128.Load(&bprims[i].MinX);
                    Vector128<float> vMax = Vector128.Load(&bprims[i].MaxX);
                    rightB.UnionBox(vMin, vMax);
                    rightCB.UnionPoint((vMin + vMax) * vHalf);
                }
            }
        }

        int nodeIdx = AllocFlatNode(ref tree);
        // Left child is placed immediately at nodeIdx + 1!
        BuildSubtreeSAH(bprims, ordered, start, mid, leftB, leftCB, leafStopThreshold, sahLeafMax, bCounts, bBounds, costs, ref tree);
        int rightIdx = BuildSubtreeSAH(bprims, ordered, start + mid, count - mid, rightB, rightCB, leafStopThreshold, sahLeafMax, bCounts, bBounds, costs, ref tree);

        // Re-fetch pointer after recursive AllocFlatNode calls (buffer may have grown!)
        FlatBVHNode* node = tree.Nodes + nodeIdx;
        node->MinX = bounds.Min.GetElement(0);
        node->MinY = bounds.Min.GetElement(1);
        node->MinZ = bounds.Min.GetElement(2);
        node->MaxX = bounds.Max.GetElement(0);
        node->MaxY = bounds.Max.GetElement(1);
        node->MaxZ = bounds.Max.GetElement(2);
        node->RightOrFirst = rightIdx;
        node->Meta = (uint)dim;
        return nodeIdx;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int BuildSubtreeNonSAH(BVHBuildPrim* bprims, PrimRef* ordered,
                                          int start, int count, SimdBounds bounds, SimdBounds centBounds,
                                          int leafStopThreshold, BVHAggregate.SplitMethod method, ref TaskTree tree)
    {
        if (count <= leafStopThreshold)
            return MakeFlatLeaf(bprims, ordered, start, count, in bounds, ref tree);

        int dim = centBounds.MaximumExtent();
        float cMin = centBounds.Min.GetElement(dim);
        float cMax = centBounds.Max.GetElement(dim);
        if (!(cMax > cMin))
            return MakeFlatLeaf(bprims, ordered, start, count, in bounds, ref tree);

        int mid;
        if (method == BVHAggregate.SplitMethod.Middle)
        {
            float pmid = 0.5f * (cMin + cMax);
            nint axis = dim;
            nint lo = start, hi = (nint)start + count - 1;
            while (true)
            {
                while (lo <= hi && BVHBuildPrim.CentroidAxis(bprims + lo, axis) < pmid) ++lo;
                while (lo <= hi && BVHBuildPrim.CentroidAxis(bprims + hi, axis) >= pmid) --hi;
                if (lo >= hi) break;
                (bprims[lo], bprims[hi]) = (bprims[hi], bprims[lo]);
                ++lo;
                --hi;
            }
            mid = (int)(lo - start);
            if (mid == 0 || mid == count)
            {
                mid = count >> 1;
                QuickSelectPrim(bprims + (nint)start, count, mid, dim);
            }
        }
        else // EqualCounts
        {
            mid = count >> 1;
            QuickSelectPrim(bprims + (nint)start, count, mid, dim);
        }

        SimdBounds leftB = SimdBounds.Empty, leftCB = SimdBounds.Empty;
        SimdBounds rightB = SimdBounds.Empty, rightCB = SimdBounds.Empty;
        Vector128<float> vHalf = Vector128.Create(0.5f);
        for (nint i = start, e = (nint)start + mid; i < e; ++i)
        {
            Vector128<float> vMin = Vector128.Load(&bprims[i].MinX);
            Vector128<float> vMax = Vector128.Load(&bprims[i].MaxX);
            leftB.UnionBox(vMin, vMax);
            leftCB.UnionPoint((vMin + vMax) * vHalf);
        }
        for (nint i = (nint)start + mid, e = (nint)start + count; i < e; ++i)
        {
            Vector128<float> vMin = Vector128.Load(&bprims[i].MinX);
            Vector128<float> vMax = Vector128.Load(&bprims[i].MaxX);
            rightB.UnionBox(vMin, vMax);
            rightCB.UnionPoint((vMin + vMax) * vHalf);
        }

        int nodeIdx = AllocFlatNode(ref tree);
        BuildSubtreeNonSAH(bprims, ordered, start, mid, leftB, leftCB, leafStopThreshold, method, ref tree);
        int rightIdx = BuildSubtreeNonSAH(bprims, ordered, start + mid, count - mid, rightB, rightCB, leafStopThreshold, method, ref tree);

        FlatBVHNode* node = tree.Nodes + nodeIdx;
        node->MinX = bounds.Min.GetElement(0);
        node->MinY = bounds.Min.GetElement(1);
        node->MinZ = bounds.Min.GetElement(2);
        node->MaxX = bounds.Max.GetElement(0);
        node->MaxY = bounds.Max.GetElement(1);
        node->MaxZ = bounds.Max.GetElement(2);
        node->RightOrFirst = rightIdx;
        node->Meta = (uint)dim;
        return nodeIdx;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void QuickSelectPrim(BVHBuildPrim* data, int n, int k, int dim)
    {
        int lo = 0, hi = n - 1;
        nint axis = dim;
        while (lo < hi)
        {
            int mid = lo + ((hi - lo) >> 1);
            float a = BVHBuildPrim.CentroidAxis(data + lo, axis),
                  b = BVHBuildPrim.CentroidAxis(data + mid, axis),
                  c = BVHBuildPrim.CentroidAxis(data + hi, axis);
            int pIdx = a < b ? (b < c ? mid : (a < c ? hi : lo)) : (a < c ? lo : (b < c ? hi : mid));
            float pivot = BVHBuildPrim.CentroidAxis(data + pIdx, axis);

            // 3-way Dutch National Flag partition: O(n) even when many centroids are equal
            int lt = lo, i = lo, gt = hi;
            while (i <= gt)
            {
                float v = BVHBuildPrim.CentroidAxis(data + i, axis);
                if (v < pivot)
                {
                    (data[lt], data[i]) = (data[i], data[lt]);
                    ++lt;
                    ++i;
                }
                else if (v > pivot)
                {
                    (data[i], data[gt]) = (data[gt], data[i]);
                    --gt;
                }
                else
                {
                    ++i;
                }
            }

            if (k < lt) hi = lt - 1;
            else if (k > gt) lo = gt + 1;
            else return;
        }
    }

    // ---- Step 2c: Flat Native HLBVH ----

    [StructLayout(LayoutKind.Sequential, Size = 8)]
    private struct MortonPrim
    {
        public uint Code;
        public int PrimIdx;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static uint LeftShift3(uint x)
    {
        if (x == (1u << 10)) --x;
        x = (x | (x << 16)) & 0b00000011000000000000000011111111u;
        x = (x | (x << 8))  & 0b00000011000000001111000000001111u;
        x = (x | (x << 4))  & 0b00000011000011000011000011000011u;
        x = (x | (x << 2))  & 0b00001001001001001001001001001001u;
        return x;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static uint EncodeMorton3(float x, float y, float z) =>
        (LeftShift3((uint)z) << 2) | (LeftShift3((uint)y) << 1) | LeftShift3((uint)x);

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void ComputeMortonChunk(BVHBuildPrim* bp, MortonPrim* mp, long s, long e,
                                           float minX, float minY, float minZ,
                                           float invX, float invY, float invZ)
    {
        for (nint i = (nint)s; i < (nint)e; ++i)
        {
            float ox = Math.Clamp((0.5f * (bp[i].MinX + bp[i].MaxX) - minX) * invX, 0f, 1024f);
            float oy = Math.Clamp((0.5f * (bp[i].MinY + bp[i].MaxY) - minY) * invY, 0f, 1024f);
            float oz = Math.Clamp((0.5f * (bp[i].MinZ + bp[i].MaxZ) - minZ) * invZ, 0f, 1024f);
            mp[i] = new MortonPrim { Code = EncodeMorton3(ox, oy, oz), PrimIdx = (int)i };
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void BuildTreeletTask(BVHBuildPrim* bprims, MortonPrim* sorted, PrimRef* ordered,
                                         List<(int Start, int Count)> treelets, int tIdx, int maxPrimsInNode,
                                         bool isAllOpaqueTri, TaskTree[] localTaskTrees)
    {
        var (st, cnt) = treelets[tIdx];
        TaskTree tree = new()
        {
            Nodes = AllocAligned<FlatBVHNode>(Math.Max(1, 2 * cnt)),
            Count = 0,
            Capacity = Math.Max(1, 2 * cnt)
        };
        int ordCursor = st;
        EmitLBVHFlat(bprims, sorted + st, cnt, ordered, ref ordCursor, 29 - 12, maxPrimsInNode, ref tree);
        AnalyzeFlatSubtree(tree.Nodes, 0, ordered, isAllOpaqueTri);
        localTaskTrees[tIdx] = tree;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void BuildHLBVHFlat(BVHBuildPrim* bprims, int totalPrims, SimdBounds centBounds,
                                int maxPrimsInNode, int nThreads, PrimRef* ordered,
                                out TopNode[] topNodes, out TaskTree[] taskTrees, out NodeRef rootRef)
    {
        MortonPrim* morton = null;
        MortonPrim* mortonTmp = null;
        try
        {
            morton = AllocAligned<MortonPrim>(totalPrims);
            mortonTmp = AllocAligned<MortonPrim>(totalPrims);
            Bounds3f cb = centBounds.ToBounds3f();
            Vector3f diag = cb.pMax - cb.pMin;
            float invX = diag.x > 0f ? 1024f / diag.x : 0f;
            float invY = diag.y > 0f ? 1024f / diag.y : 0f;
            float invZ = diag.z > 0f ? 1024f / diag.z : 0f;

            nint bprimsAddr = (nint)bprims;
            nint mortonAddr = (nint)morton;
            if (totalPrims >= 4096 && nThreads > 1)
                ParallelFor(0, totalPrims, (long s, long e) =>
                    ComputeMortonChunk((BVHBuildPrim*)bprimsAddr, (MortonPrim*)mortonAddr, s, e,
                                       cb.pMin.x, cb.pMin.y, cb.pMin.z, invX, invY, invZ));
            else
                ComputeMortonChunk(bprims, morton, 0, totalPrims,
                                   cb.pMin.x, cb.pMin.y, cb.pMin.z, invX, invY, invZ);

            // 5-pass 6-bit LSD radix sort (30 Morton bits)
            const int BitsPerPass = 6;
            const int NBuck = 1 << BitsPerPass;
            const uint BitMask = NBuck - 1;
            int* bucketCount = stackalloc int[NBuck];
            int* outIndex = stackalloc int[NBuck];
            for (int pass = 0; pass < 5; ++pass)
            {
                int shift = pass * BitsPerPass;
                MortonPrim* src = (pass & 1) == 0 ? morton : mortonTmp;
                MortonPrim* dst = (pass & 1) == 0 ? mortonTmp : morton;
                for (int b = 0; b < NBuck; ++b) bucketCount[b] = 0;
                for (nint i = 0; i < totalPrims; ++i)
                    bucketCount[(src[i].Code >> shift) & BitMask]++;
                outIndex[0] = 0;
                for (int b = 1; b < NBuck; ++b)
                    outIndex[b] = outIndex[b - 1] + bucketCount[b - 1];
                for (nint i = 0; i < totalPrims; ++i)
                {
                    uint b = (src[i].Code >> shift) & BitMask;
                    dst[outIndex[b]++] = src[i];
                }
            }
            // After 5 passes (odd), sorted result is in mortonTmp!
            MortonPrim* sorted = mortonTmp;

            // Partition into LBVH treelets by top 12 bits
            List<(int Start, int Count)> treelets = new(4096);
            const uint TopMask = 0b00111111111111000000000000000000u;
            for (int start = 0, end = 1; end <= totalPrims; ++end)
            {
                if (end == totalPrims || (sorted[start].Code & TopMask) != (sorted[end].Code & TopMask))
                {
                    treelets.Add((start, end - start));
                    start = end;
                }
            }

            int nTreelets = treelets.Count;
            TaskTree[] localTaskTrees = new TaskTree[nTreelets];
            taskTrees = localTaskTrees;
            bool isAllOpaqueTri = alphaTriBatches.Length == 0 && quadBatches.Length == 0 &&
                                  hotCurveParents == null && instances.Length == 0 && genericPrimitives.Length == 0;
            nint sortedAddr = (nint)sorted;
            nint orderedAddr = (nint)ordered;

            if (nTreelets > 1 && nThreads > 1)
                ParallelFor(0, nTreelets, (long t) =>
                    BuildTreeletTask((BVHBuildPrim*)bprimsAddr, (MortonPrim*)sortedAddr, (PrimRef*)orderedAddr,
                                     treelets, (int)t, maxPrimsInNode, isAllOpaqueTri, localTaskTrees));
            else
                for (int t = 0; t < nTreelets; ++t)
                    BuildTreeletTask(bprims, sorted, ordered, treelets, t, maxPrimsInNode, isAllOpaqueTri, localTaskTrees);

            if (nTreelets == 1)
            {
                topNodes = [];
                rootRef = new NodeRef(0, 0);
            }
            else
            {
                List<TopNode> topList = new(2 * nTreelets);
                int[] indices = new int[nTreelets];
                for (int i = 0; i < nTreelets; ++i)
                    indices[i] = i;
                int rootTop = BuildUpperSAHTop(localTaskTrees, indices, 0, nTreelets, topList);
                topNodes = topList.ToArray();
                AnalyzeTopTree(topNodes, rootTop, localTaskTrees);
                rootRef = new NodeRef(-1, rootTop);
            }
        }
        finally
        {
            FreeAligned(ref morton);
            FreeAligned(ref mortonTmp);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int EmitLBVHFlat(BVHBuildPrim* bprims, MortonPrim* morton, int count,
                                    PrimRef* ordered, ref int ordCursor, int bitIndex,
                                    int maxPrimsInNode, ref TaskTree tree)
    {
        if (bitIndex < 0 || count <= maxPrimsInNode)
        {
            int nodeIdx = AllocFlatNode(ref tree);
            int first = ordCursor;
            SimdBounds b = SimdBounds.Empty;
            for (int i = 0; i < count; ++i)
            {
                int pi = morton[i].PrimIdx;
                BVHBuildPrim* bp = bprims + (nint)pi;
                ordered[ordCursor++] = new PrimRef { SourceId = bp->SourceId, ElemIndex = bp->ElemIndex };
                b.UnionBox(Vector128.Load(&bp->MinX), Vector128.Load(&bp->MaxX));
            }
            FlatBVHNode* node = tree.Nodes + nodeIdx;
            node->MinX = b.Min.GetElement(0); node->MinY = b.Min.GetElement(1); node->MinZ = b.Min.GetElement(2);
            node->MaxX = b.Max.GetElement(0); node->MaxY = b.Max.GetElement(1); node->MaxZ = b.Max.GetElement(2);
            node->RightOrFirst = first;
            node->Meta = FLAT_LEAF_BIT | (uint)count;
            return nodeIdx;
        }

        uint mask = 1u << bitIndex;
        if ((morton[0].Code & mask) == (morton[count - 1].Code & mask))
            return EmitLBVHFlat(bprims, morton, count, ordered, ref ordCursor, bitIndex - 1, maxPrimsInNode, ref tree);

        int lo = 0, hi = count - 1;
        uint firstBit = morton[0].Code & mask;
        while (lo < hi)
        {
            int mid = (lo + hi + 1) >> 1;
            if ((morton[mid].Code & mask) == firstBit)
                lo = mid;
            else
                hi = mid - 1;
        }
        int split = lo + 1;

        int nodeIdxInt = AllocFlatNode(ref tree);
        int leftIdx = EmitLBVHFlat(bprims, morton, split, ordered, ref ordCursor, bitIndex - 1, maxPrimsInNode, ref tree);
        int rightIdx = EmitLBVHFlat(bprims, morton + split, count - split, ordered, ref ordCursor, bitIndex - 1, maxPrimsInNode, ref tree);

        FlatBVHNode* l = tree.Nodes + leftIdx;
        FlatBVHNode* r = tree.Nodes + rightIdx;
        FlatBVHNode* cur = tree.Nodes + nodeIdxInt;
        cur->MinX = MathF.Min(l->MinX, r->MinX);
        cur->MinY = MathF.Min(l->MinY, r->MinY);
        cur->MinZ = MathF.Min(l->MinZ, r->MinZ);
        cur->MaxX = MathF.Max(l->MaxX, r->MaxX);
        cur->MaxY = MathF.Max(l->MaxY, r->MaxY);
        cur->MaxZ = MathF.Max(l->MaxZ, r->MaxZ);
        cur->RightOrFirst = rightIdx;
        cur->Meta = (uint)(bitIndex % 3);
        return nodeIdxInt;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int BuildUpperSAHTop(TaskTree[] taskTrees, int[] indices, int start, int end, List<TopNode> topList)
    {
        int n = end - start;
        if (n == 1)
        {
            int tIdx = indices[start];
            FlatBVHNode* r = taskTrees[tIdx].Nodes;
            int idx = topList.Count;
            topList.Add(new TopNode
            {
                MinX = r->MinX, MinY = r->MinY, MinZ = r->MinZ,
                MaxX = r->MaxX, MaxY = r->MaxY, MaxZ = r->MaxZ,
                Left = -(tIdx + 1), Right = -1
            });
            return idx;
        }

        SimdBounds bounds = SimdBounds.Empty;
        SimdBounds centBounds = SimdBounds.Empty;
        Vector128<float> vHalf = Vector128.Create(0.5f);
        for (int i = start; i < end; ++i)
        {
            FlatBVHNode* r = taskTrees[indices[i]].Nodes;
            Vector128<float> vMin = Vector128.Load(&r->MinX);
            Vector128<float> vMax = Vector128.Load(&r->MaxX);
            bounds.UnionBox(vMin, vMax);
            centBounds.UnionPoint((vMin + vMax) * vHalf);
        }

        int dim = centBounds.MaximumExtent();
        float cMin = centBounds.Min.GetElement(dim);
        float cMax = centBounds.Max.GetElement(dim);
        int mid = start + (n >> 1);
        if (cMax > cMin && n > 2)
        {
            int* bCounts = stackalloc int[NBuckets];
            SimdBounds* bBounds = stackalloc SimdBounds[NBuckets];
            for (int b = 0; b < NBuckets; ++b) { bCounts[b] = 0; bBounds[b] = SimdBounds.Empty; }
            float scale = NBuckets / (cMax - cMin);
            for (int i = start; i < end; ++i)
            {
                FlatBVHNode* r = taskTrees[indices[i]].Nodes;
                float c = dim == 0 ? 0.5f * (r->MinX + r->MaxX) : (dim == 1 ? 0.5f * (r->MinY + r->MaxY) : 0.5f * (r->MinZ + r->MaxZ));
                int b = ComputeBucket(c, cMin, scale);
                bCounts[b]++;
                bBounds[b].UnionBox(Vector128.Load(&r->MinX), Vector128.Load(&r->MaxX));
            }
            const int NSplits = NBuckets - 1;
            float* costs = stackalloc float[NSplits];
            int cb = 0; SimdBounds bb = SimdBounds.Empty;
            for (int i = 0; i < NSplits; ++i)
            {
                cb += bCounts[i]; if (bCounts[i] > 0) bb.UnionWith(in bBounds[i]);
                costs[i] = cb > 0 ? cb * bb.SurfaceArea() : 0f;
            }
            int ca = 0; SimdBounds ba = SimdBounds.Empty;
            for (int i = NSplits - 1; i >= 0; --i)
            {
                ca += bCounts[i + 1]; if (bCounts[i + 1] > 0) ba.UnionWith(in bBounds[i + 1]);
                costs[i] += ca > 0 ? ca * ba.SurfaceArea() : 0f;
            }
            int bestBucket = 0; float minC = costs[0];
            for (int i = 1; i < NSplits; ++i)
                if (costs[i] < minC) { minC = costs[i]; bestBucket = i; }

            int lo = start, hi = end - 1;
            while (true)
            {
                while (lo <= hi)
                {
                    FlatBVHNode* r = taskTrees[indices[lo]].Nodes;
                    float c = dim == 0 ? 0.5f * (r->MinX + r->MaxX) : (dim == 1 ? 0.5f * (r->MinY + r->MaxY) : 0.5f * (r->MinZ + r->MaxZ));
                    if (ComputeBucket(c, cMin, scale) > bestBucket) break;
                    ++lo;
                }
                while (lo <= hi)
                {
                    FlatBVHNode* r = taskTrees[indices[hi]].Nodes;
                    float c = dim == 0 ? 0.5f * (r->MinX + r->MaxX) : (dim == 1 ? 0.5f * (r->MinY + r->MaxY) : 0.5f * (r->MinZ + r->MaxZ));
                    if (ComputeBucket(c, cMin, scale) <= bestBucket) break;
                    --hi;
                }
                if (lo >= hi) break;
                (indices[lo], indices[hi]) = (indices[hi], indices[lo]);
                ++lo; --hi;
            }
            if (lo > start && lo < end)
                mid = lo;
        }

        int myIdx = topList.Count;
        topList.Add(default);
        int leftIdx = BuildUpperSAHTop(taskTrees, indices, start, mid, topList);
        int rightIdx = BuildUpperSAHTop(taskTrees, indices, mid, end, topList);
        topList[myIdx] = new TopNode
        {
            MinX = bounds.Min.GetElement(0), MinY = bounds.Min.GetElement(1), MinZ = bounds.Min.GetElement(2),
            MaxX = bounds.Max.GetElement(0), MaxY = bounds.Max.GetElement(1), MaxZ = bounds.Max.GetElement(2),
            Left = leftIdx, Right = rightIdx
        };
        return myIdx;
    }

    // ---- Step 3: Pass 1 (Analyze), Pass 2 (Count), Pass 3 (Parallel Lock-Free Emit) ----

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float FlatSurfaceArea(FlatBVHNode* n)
    {
        float dx = n->MaxX - n->MinX, dy = n->MaxY - n->MinY, dz = n->MaxZ - n->MinZ;
        return 2f * (dx * dy + dx * dz + dy * dz);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float TopSurfaceArea(in TopNode n)
    {
        float dx = n.MaxX - n.MinX, dy = n.MaxY - n.MinY, dz = n.MaxZ - n.MinZ;
        return 2f * (dx * dy + dx * dz + dy * dz);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static byte CombineKinds(byte k0, byte k1)
    {
        if (k0 == k1)
            return k0;
        if ((k0 == KIND_TRI && k1 == KIND_TRI_ALPHA) || (k0 == KIND_TRI_ALPHA && k1 == KIND_TRI))
            return KIND_TRI_ALPHA;
        return KIND_GENERIC;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool ShouldCollapse(byte kind, int tp, float saP, float saC)
    {
        if (kind == KIND_TRI && tp <= 8)
            return tp <= 6 || saP == 0f || saC >= 0.45f * saP;
        if (kind == KIND_TRI_ALPHA && tp <= 8)
            return tp <= 4 || saP == 0f || saC >= 0.55f * saP;
        if ((kind == KIND_CURVE || kind == KIND_QUAD) && tp <= 4)
            return saP == 0f || saC >= 0.85f * saP;
        return false;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void AnalyzeFlatSubtree(FlatBVHNode* nodes, int idx, PrimRef* ordered, bool isAllOpaqueTri)
    {
        FlatBVHNode* n = nodes + idx;
        if ((n->Meta & FLAT_LEAF_BIT) != 0)
        {
            int count = (int)(n->Meta & 0x00FFFFFFu);
            byte leafKind;
            if (isAllOpaqueTri)
            {
                leafKind = KIND_TRI;
            }
            else
            {
                nint first = n->RightOrFirst;
                leafKind = ordered[first].Kind();
                for (nint i = 1; i < count; ++i)
                {
                    leafKind = CombineKinds(leafKind, ordered[first + i].Kind());
                    if (leafKind == KIND_GENERIC)
                        break;
                }
            }
            n->Meta = FLAT_LEAF_BIT | ((uint)leafKind << 24) | (uint)count;
            return;
        }

        int leftIdx = idx + 1;
        int rightIdx = n->RightOrFirst;
        AnalyzeFlatSubtree(nodes, leftIdx, ordered, isAllOpaqueTri);
        AnalyzeFlatSubtree(nodes, rightIdx, ordered, isAllOpaqueTri);

        FlatBVHNode* c0 = nodes + leftIdx;
        FlatBVHNode* c1 = nodes + rightIdx;
        int p0 = (c0->Meta & FLAT_LEAF_BIT) != 0 ? (int)(c0->Meta & 0x00FFFFFFu) : (int)(c0->Meta & 0xFFFFu);
        int p1 = (c1->Meta & FLAT_LEAF_BIT) != 0 ? (int)(c1->Meta & 0x00FFFFFFu) : (int)(c1->Meta & 0xFFFFu);
        int tp = Math.Min(65535, p0 + p1);
        byte k0 = (c0->Meta & FLAT_LEAF_BIT) != 0 ? (byte)((c0->Meta >> 24) & 7u) : (byte)((c0->Meta >> 16) & 7u);
        byte k1 = (c1->Meta & FLAT_LEAF_BIT) != 0 ? (byte)((c1->Meta >> 24) & 7u) : (byte)((c1->Meta >> 16) & 7u);
        byte kind = CombineKinds(k0, k1);
        bool collapse = ShouldCollapse(kind, tp, FlatSurfaceArea(n), FlatSurfaceArea(c0) + FlatSurfaceArea(c1));
        n->Meta = (uint)tp | ((uint)kind << 16) | (collapse ? FLAT_COLLAPSE_BIT : 0u);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void AnalyzeTopTree(TopNode[] topNodes, int idx, TaskTree[] taskTrees)
    {
        ref TopNode tn = ref topNodes[idx];
        if (tn.Left < 0)
        {
            int tIdx = -tn.Left - 1;
            FlatBVHNode* root = taskTrees[tIdx].Nodes;
            bool isLeaf = (root->Meta & FLAT_LEAF_BIT) != 0;
            tn.SubtreePrims = isLeaf ? (int)(root->Meta & 0x00FFFFFFu) : (int)(root->Meta & 0xFFFFu);
            tn.NodeKind = isLeaf ? (byte)((root->Meta >> 24) & 7u) : (byte)((root->Meta >> 16) & 7u);
            tn.IsCollapseLeaf = isLeaf || (root->Meta & FLAT_COLLAPSE_BIT) != 0;
            return;
        }

        AnalyzeTopTree(topNodes, tn.Left, taskTrees);
        AnalyzeTopTree(topNodes, tn.Right, taskTrees);
        ref readonly TopNode c0 = ref topNodes[tn.Left];
        ref readonly TopNode c1 = ref topNodes[tn.Right];
        int tp = Math.Min(65535, c0.SubtreePrims + c1.SubtreePrims);
        byte kind = CombineKinds(c0.NodeKind, c1.NodeKind);
        tn.SubtreePrims = tp;
        tn.NodeKind = kind;
        tn.IsCollapseLeaf = ShouldCollapse(kind, tp, TopSurfaceArea(in tn), TopSurfaceArea(in c0) + TopSurfaceArea(in c1));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool IsMBVHLeaf(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef r)
    {
        if (r.TaskIdx < 0)
            return topNodes[r.NodeIdx].IsCollapseLeaf;
        uint m = taskTrees[r.TaskIdx].Nodes[r.NodeIdx].Meta;
        return (m & FLAT_LEAF_BIT) != 0 || (m & FLAT_COLLAPSE_BIT) != 0;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static byte GetNodeKind(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef r)
    {
        if (r.TaskIdx < 0)
            return topNodes[r.NodeIdx].NodeKind;
        uint m = taskTrees[r.TaskIdx].Nodes[r.NodeIdx].Meta;
        return (m & FLAT_LEAF_BIT) != 0 ? (byte)((m >> 24) & 7u) : (byte)((m >> 16) & 7u);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int GetSubtreePrims(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef r)
    {
        if (r.TaskIdx < 0)
            return topNodes[r.NodeIdx].SubtreePrims;
        uint m = taskTrees[r.TaskIdx].Nodes[r.NodeIdx].Meta;
        return (m & FLAT_LEAF_BIT) != 0 ? (int)(m & 0x00FFFFFFu) : (int)(m & 0xFFFFu);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Bounds3f GetNodeBounds(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef r)
    {
        if (r.TaskIdx < 0)
        {
            ref readonly TopNode tn = ref topNodes[r.NodeIdx];
            return new Bounds3f(new Point3f(tn.MinX, tn.MinY, tn.MinZ), new Point3f(tn.MaxX, tn.MaxY, tn.MaxZ));
        }
        FlatBVHNode* fn = taskTrees[r.TaskIdx].Nodes + r.NodeIdx;
        return new Bounds3f(new Point3f(fn->MinX, fn->MinY, fn->MinZ), new Point3f(fn->MaxX, fn->MaxY, fn->MaxZ));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float GetNodeSurfaceArea(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef r)
    {
        if (r.TaskIdx < 0)
            return TopSurfaceArea(in topNodes[r.NodeIdx]);
        return FlatSurfaceArea(taskTrees[r.TaskIdx].Nodes + r.NodeIdx);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void GetBinaryChildren(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef r,
                                          out NodeRef left, out NodeRef right)
    {
        if (r.TaskIdx < 0)
        {
            ref readonly TopNode tn = ref topNodes[r.NodeIdx];
            if (tn.Left < 0)
            {
                int tIdx = -tn.Left - 1;
                FlatBVHNode* fn = taskTrees[tIdx].Nodes;
                left = new NodeRef(tIdx, 1);
                right = new NodeRef(tIdx, fn->RightOrFirst);
            }
            else
            {
                left = new NodeRef(-1, tn.Left);
                right = new NodeRef(-1, tn.Right);
            }
        }
        else
        {
            FlatBVHNode* fn = taskTrees[r.TaskIdx].Nodes + r.NodeIdx;
            left = new NodeRef(r.TaskIdx, r.NodeIdx + 1);
            right = new NodeRef(r.TaskIdx, fn->RightOrFirst);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int ExpandMBVHChildren(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef root,
                                          Span<NodeRef> outChildren)
    {
        if (IsMBVHLeaf(topNodes, taskTrees, root))
        {
            outChildren[0] = root;
            return 1;
        }
        GetBinaryChildren(topNodes, taskTrees, root, out outChildren[0], out outChildren[1]);
        int nChildren = 2;
        while (nChildren < 8)
        {
            int bestSlot = -1;
            float bestSA = -1f;
            for (int i = 0; i < nChildren; ++i)
            {
                if (!IsMBVHLeaf(topNodes, taskTrees, outChildren[i]))
                {
                    float sa = GetNodeSurfaceArea(topNodes, taskTrees, outChildren[i]);
                    if (sa > bestSA)
                    {
                        bestSA = sa;
                        bestSlot = i;
                    }
                }
            }
            if (bestSlot < 0)
                break;
            GetBinaryChildren(topNodes, taskTrees, outChildren[bestSlot], out NodeRef c0, out NodeRef c1);
            outChildren[bestSlot] = c0;
            outChildren[nChildren++] = c1;
        }
        return nChildren;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void CountLeaf(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef leaf, ref MBVHCounts c)
    {
        byte kind = GetNodeKind(topNodes, taskTrees, leaf);
        int np = GetSubtreePrims(topNodes, taskTrees, leaf);
        switch (kind)
        {
            case KIND_TRI:
            {
                int nBlks = (np + 7) >> 3;
                c.NTri8Blocks += nBlks;
                c.NTri8Meta += np;
                if (nBlks > 1) c.NTri8Multi += 1;
                break;
            }
            case KIND_TRI_ALPHA:
            {
                int nBlks = (np + 7) >> 3;
                c.NAlphaBlocks += nBlks;
                if (nBlks > 1) c.NAlphaMulti += 1;
                break;
            }
            case KIND_CURVE:
            {
                c.NHotCurves += np;
                if (np > 15) c.NHotCurveMulti += 1;
                break;
            }
            case KIND_QUAD:
            {
                c.NHotQuads += np;
                if (np > 15) c.NHotQuadMulti += 1;
                break;
            }
            case KIND_INSTANCE:
            {
                c.NHotInsts += np;
                if (np > 15) c.NHotInstMulti += 1;
                break;
            }
            default:
            {
                c.NGenericLeaves += 1;
                c.NGenericPrims += np;
                break;
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void CountMBVHSubtree(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef node, ref MBVHCounts c)
    {
        c.NNodes += 1;
        Span<NodeRef> children = stackalloc NodeRef[8];
        int nCh = ExpandMBVHChildren(topNodes, taskTrees, node, children);
        for (int i = 0; i < nCh; ++i)
        {
            if (IsMBVHLeaf(topNodes, taskTrees, children[i]))
                CountLeaf(topNodes, taskTrees, children[i], ref c);
            else
                CountMBVHSubtree(topNodes, taskTrees, children[i], ref c);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void CollectSubtreePrimOffsets(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef node,
                                                  int* buf, ref int n)
    {
        if (node.TaskIdx < 0)
        {
            ref readonly TopNode tn = ref topNodes[node.NodeIdx];
            if (tn.Left < 0)
            {
                CollectFlatPrimOffsets(taskTrees[-tn.Left - 1].Nodes, 0, buf, ref n);
            }
            else
            {
                CollectSubtreePrimOffsets(topNodes, taskTrees, new NodeRef(-1, tn.Left), buf, ref n);
                CollectSubtreePrimOffsets(topNodes, taskTrees, new NodeRef(-1, tn.Right), buf, ref n);
            }
            return;
        }
        CollectFlatPrimOffsets(taskTrees[node.TaskIdx].Nodes, node.NodeIdx, buf, ref n);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void CollectFlatPrimOffsets(FlatBVHNode* nodes, int idx, int* buf, ref int n)
    {
        FlatBVHNode* fn = nodes + idx;
        if ((fn->Meta & FLAT_LEAF_BIT) != 0)
        {
            int count = (int)(fn->Meta & 0x00FFFFFFu);
            int first = fn->RightOrFirst;
            for (int i = 0; i < count; ++i)
                buf[n++] = first + i;
            return;
        }
        CollectFlatPrimOffsets(nodes, idx + 1, buf, ref n);
        CollectFlatPrimOffsets(nodes, fn->RightOrFirst, buf, ref n);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void CollectSubtreePrimOffsetsList(TopNode[] topNodes, TaskTree[] taskTrees, NodeRef node,
                                                      List<int> list)
    {
        if (node.TaskIdx < 0)
        {
            ref readonly TopNode tn = ref topNodes[node.NodeIdx];
            if (tn.Left < 0)
            {
                CollectFlatPrimOffsetsList(taskTrees[-tn.Left - 1].Nodes, 0, list);
            }
            else
            {
                CollectSubtreePrimOffsetsList(topNodes, taskTrees, new NodeRef(-1, tn.Left), list);
                CollectSubtreePrimOffsetsList(topNodes, taskTrees, new NodeRef(-1, tn.Right), list);
            }
            return;
        }
        CollectFlatPrimOffsetsList(taskTrees[node.TaskIdx].Nodes, node.NodeIdx, list);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void CollectFlatPrimOffsetsList(FlatBVHNode* nodes, int idx, List<int> list)
    {
        FlatBVHNode* fn = nodes + idx;
        if ((fn->Meta & FLAT_LEAF_BIT) != 0)
        {
            int count = (int)(fn->Meta & 0x00FFFFFFu);
            int first = fn->RightOrFirst;
            for (int i = 0; i < count; ++i)
                list.Add(first + i);
            return;
        }
        CollectFlatPrimOffsetsList(nodes, idx + 1, list);
        CollectFlatPrimOffsetsList(nodes, fn->RightOrFirst, list);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static byte MakeChildType(byte tag, int count) => (byte)((count << 4) | (tag & 0x0F));

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void PackQuantizedNode(MBVH8Node* dst, int outSlot,
                                          ReadOnlySpan<Bounds3f> childBounds,
                                          ReadOnlySpan<int> childIdx,
                                          ReadOnlySpan<byte> childTypes)
    {
        NativeMemory.Clear(dst, (nuint)sizeof(MBVH8Node));
        if (outSlot == 0)
            return;

        Bounds3f parentBounds = childBounds[0];
        for (int i = 1; i < outSlot; ++i)
            parentBounds = Union(parentBounds, childBounds[i]);

        for (int a = 0; a < 3; ++a)
        {
            float orig = parentBounds.pMin[a];
            float hi = parentBounds.pMax[a];
            double extentD = (double)hi - (double)orig;
            dst->Origin[a] = orig;

            byte* qMin = a == 0 ? dst->QMinX : (a == 1 ? dst->QMinY : dst->QMinZ);
            byte* qMax = a == 0 ? dst->QMaxX : (a == 1 ? dst->QMaxY : dst->QMaxZ);

            if (!(extentD > 0.0) || !double.IsFinite(extentD))
            {
                dst->Scale[a] = 0f;
                for (int i = 0; i < outSlot; ++i)
                {
                    qMin[i] = 0;
                    qMax[i] = 0;
                }
            }
            else
            {
                float s = (float)(extentD / 255.0);
                if (!(s > 0f))
                    s = float.Epsilon;
                while (float.IsFinite(s) && (orig + 255f * s < hi || MathF.FusedMultiplyAdd(255f, s, orig) < hi))
                    s = NextFloatUp(s);
                dst->Scale[a] = s;
                double invS = 1.0 / (double)s;
                for (int i = 0; i < outSlot; ++i)
                {
                    float cMin = childBounds[i].pMin[a];
                    float cMax = childBounds[i].pMax[a];
                    int qiMin = Math.Clamp((int)Math.Floor(((double)cMin - (double)orig) * invS), 0, 255);
                    while (qiMin > 0 && (orig + qiMin * s > cMin || MathF.FusedMultiplyAdd(qiMin, s, orig) > cMin))
                        --qiMin;
                    int qiMax = Math.Clamp((int)Math.Ceiling(((double)cMax - (double)orig) * invS), 0, 255);
                    while (qiMax < 255 && (orig + qiMax * s < cMax || MathF.FusedMultiplyAdd(qiMax, s, orig) < cMax))
                        ++qiMax;
                    qMin[i] = (byte)qiMin;
                    qMax[i] = (byte)qiMax;
                }
            }
            for (int i = outSlot; i < 8; ++i)
            {
                qMin[i] = 255;
                qMax[i] = 0;
            }
        }

        for (int i = 0; i < outSlot; ++i)
        {
            dst->Child[i] = childIdx[i];
            dst->ChildType[i] = childTypes[i];
        }
        for (int i = outSlot; i < 8; ++i)
        {
            dst->Child[i] = 0;
            dst->ChildType[i] = TAG_EMPTY;
        }
        dst->ValidMask = (byte)((1 << outSlot) - 1);
    }

    private void AllocateMBVH8(in MBVHCounts t)
    {
        nNodes = t.NNodes;
        mbvhNodes = AllocAligned<MBVH8Node>(t.NNodes);

        tri8Verts = AllocAligned<Tri8Verts>(t.NTri8Blocks);
        tri8BlockMetaBase = AllocAligned<uint>(t.NTri8Blocks);
        if (triMetaMode == 0 || triMetaMode == 1)
            tri8TriIndices = AllocAligned<uint>(t.NTri8Meta);
        else
            tri8HitMeta = AllocAligned<TriHitMeta>(t.NTri8Meta);
        tri8MultiLeaves = AllocAligned<Tri8MultiLeaf>(t.NTri8Multi);

        tri8AlphaVerts = AllocAligned<Tri8Verts>(t.NAlphaBlocks);
        tri8AlphaLanes = AllocAligned<Tri8AlphaLane>(t.NAlphaBlocks * 8);
        tri8AlphaMultiLeaves = AllocAligned<Tri8MultiLeaf>(t.NAlphaMulti);

        hotCurves = AllocAligned<HotCurve>(t.NHotCurves);
        hotCurveMeta = AllocAligned<HotCurveMeta>(t.NHotCurves);
        hotCurveMultiLeaves = AllocAligned<HotRangeLeaf>(t.NHotCurveMulti);

        hotQuads = AllocAligned<HotQuad>(t.NHotQuads);
        hotQuadMultiLeaves = AllocAligned<HotRangeLeaf>(t.NHotQuadMulti);

        hotInstIndices = AllocAligned<int>(t.NHotInsts);
        hotInstMultiLeaves = AllocAligned<HotRangeLeaf>(t.NHotInstMulti);

        genericLeaves = AllocAligned<HotRangeLeaf>(t.NGenericLeaves);
        genericPrimRefs = AllocAligned<PrimRef>(t.NGenericPrims);
        nGenericPrims = t.NGenericPrims;

        long totalBytes =
            t.NNodes * sizeof(MBVH8Node) +
            t.NTri8Blocks * (sizeof(Tri8Verts) + sizeof(uint)) +
            t.NTri8Meta * (triMetaMode == 2 ? sizeof(TriHitMeta) : sizeof(uint)) +
            t.NTri8Multi * sizeof(Tri8MultiLeaf) +
            t.NAlphaBlocks * (sizeof(Tri8Verts) + 8L * sizeof(Tri8AlphaLane)) +
            t.NAlphaMulti * sizeof(Tri8MultiLeaf) +
            t.NHotCurves * (sizeof(HotCurve) + sizeof(HotCurveMeta)) +
            t.NHotCurveMulti * sizeof(HotRangeLeaf) +
            t.NHotQuads * sizeof(HotQuad) +
            t.NHotQuadMulti * sizeof(HotRangeLeaf) +
            t.NHotInsts * sizeof(int) +
            t.NHotInstMulti * sizeof(HotRangeLeaf) +
            t.NGenericLeaves * sizeof(HotRangeLeaf) +
            t.NGenericPrims * sizeof(PrimRef);
        BVHAggregate.treeBytes.Add(totalBytes);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void EmitLeaf(TopNode[] topNodes, TaskTree[] taskTrees, PrimRef* ordered,
                          CurveParentSegment[] curveParentSegs, NodeRef leaf,
                          ref MBVHCounts cur, out int outChild, out byte outType)
    {
        int np = GetSubtreePrims(topNodes, taskTrees, leaf);
        byte kind = GetNodeKind(topNodes, taskTrees, leaf);

        int* stackOffsets = stackalloc int[16];
        List<int>? heapOffsets = null;
        int* offPtr;
        int nPrims = 0;

        if (np <= 16)
        {
            CollectSubtreePrimOffsets(topNodes, taskTrees, leaf, stackOffsets, ref nPrims);
            offPtr = stackOffsets;
            EmitLeafFromOffsets(ordered, curveParentSegs, kind, offPtr, nPrims, ref cur, out outChild, out outType);
        }
        else
        {
            heapOffsets = new List<int>(np);
            CollectSubtreePrimOffsetsList(topNodes, taskTrees, leaf, heapOffsets);
            nPrims = heapOffsets.Count;
            fixed (int* pHeap = CollectionsMarshal.AsSpan(heapOffsets))
                EmitLeafFromOffsets(ordered, curveParentSegs, kind, pHeap, nPrims, ref cur, out outChild, out outType);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void EmitLeafFromOffsets(PrimRef* ordered, CurveParentSegment[] curveParentSegs,
                                     byte kind, int* offsets, int nPrims,
                                     ref MBVHCounts cur, out int outChild, out byte outType)
    {
        switch (kind)
        {
            case KIND_TRI:
            {
                long firstBlock = cur.NTri8Blocks;
                long curBlk = firstBlock;
                int lane = 0;
                int totalValid = 0;
                uint blkMetaStart = 0;

                for (int i = 0; i < nPrims; ++i)
                {
                    PrimRef pr = ordered[offsets[i]];
                    int batchIdx = pr.SrcIdx();
                    int elemIdx = pr.ElemIndex;
                    TriMeshBatch b = opaqueTriBatches[batchIdx];
                    int triIdx = b.GetTriIndex(elemIdx);
                    long vi = (long)triIdx * 3;
                    int[] indices = b.Mesh.vertexIndices;
                    Point3f[] pts = b.Mesh.p;
                    Point3f p0 = pts[indices[vi]];
                    Point3f p1 = pts[indices[vi + 1]];
                    Point3f p2 = pts[indices[vi + 2]];
                    // Filter out zero-area degenerate triangles
                    if (LengthSquared(Cross(p2 - p0, p1 - p0)) == 0f)
                        continue;

                    if (lane == 0)
                        blkMetaStart = (uint)cur.NTri8Meta;

                    Tri8Verts* blk = tri8Verts + (nint)curBlk;
                    blk->P0X[lane] = p0.x; blk->P0Y[lane] = p0.y; blk->P0Z[lane] = p0.z;
                    blk->P1X[lane] = p1.x; blk->P1Y[lane] = p1.y; blk->P1Z[lane] = p1.z;
                    blk->P2X[lane] = p2.x; blk->P2Y[lane] = p2.y; blk->P2Z[lane] = p2.z;

                    nint mIdx = (nint)cur.NTri8Meta++;
                    if (triMetaMode == 0)
                        tri8TriIndices[mIdx] = (uint)elemIdx;
                    else if (triMetaMode == 1)
                        tri8TriIndices[mIdx] = ((uint)batchIdx << 28) | (uint)elemIdx;
                    else
                        tri8HitMeta[mIdx] = new TriHitMeta { BatchIdx = batchIdx, ElemIndex = elemIdx };

                    ++totalValid;
                    ++lane;
                    if (lane == 8)
                    {
                        tri8BlockMetaBase[(nint)curBlk] = blkMetaStart;
                        ++curBlk;
                        lane = 0;
                    }
                }

                if (totalValid == 0)
                {
                    outChild = 0;
                    outType = TAG_EMPTY;
                    return;
                }

                int lastCount = lane == 0 ? 8 : lane;
                if (lane > 0)
                {
                    Tri8Verts* blk = tri8Verts + (nint)curBlk;
                    for (int k = lane; k < 8; ++k)
                    {
                        blk->P0X[k] = blk->P0Y[k] = blk->P0Z[k] = 0f;
                        blk->P1X[k] = blk->P1Y[k] = blk->P1Z[k] = 0f;
                        blk->P2X[k] = blk->P2Y[k] = blk->P2Z[k] = 0f;
                    }
                    tri8BlockMetaBase[(nint)curBlk] = blkMetaStart;
                    ++curBlk;
                }

                int numBlocks = (int)(curBlk - firstBlock);
                cur.NTri8Blocks = curBlk;
                if (numBlocks == 1)
                {
                    outChild = (int)firstBlock;
                    outType = MakeChildType(TAG_TRI8_SINGLE, lastCount);
                }
                else
                {
                    int multiIdx = (int)cur.NTri8Multi++;
                    tri8MultiLeaves[multiIdx] = new Tri8MultiLeaf
                    {
                        FirstBlock = (int)firstBlock,
                        NumBlocks = numBlocks,
                        LastBlockCount = lastCount
                    };
                    outChild = multiIdx;
                    outType = MakeChildType(TAG_TRI8_MULTI, 0);
                }
                return;
            }

            case KIND_TRI_ALPHA:
            {
                long firstBlock = cur.NAlphaBlocks;
                long curBlk = firstBlock;
                int lane = 0;
                int totalValid = 0;

                for (int i = 0; i < nPrims; ++i)
                {
                    PrimRef pr = ordered[offsets[i]];
                    bool isOpaque = pr.Kind() == KIND_TRI;
                    int batchIdx = pr.SrcIdx();
                    int elemIdx = pr.ElemIndex;
                    TriMeshBatch b = isOpaque ? opaqueTriBatches[batchIdx] : alphaTriBatches[batchIdx];
                    int triIdx = b.GetTriIndex(elemIdx);
                    long vi = (long)triIdx * 3;
                    int[] indices = b.Mesh.vertexIndices;
                    Point3f[] pts = b.Mesh.p;
                    int v0 = indices[vi], v1 = indices[vi + 1], v2 = indices[vi + 2];
                    Point3f p0 = pts[v0], p1 = pts[v1], p2 = pts[v2];
                    if (LengthSquared(Cross(p2 - p0, p1 - p0)) == 0f)
                        continue;

                    Tri8Verts* blk = tri8AlphaVerts + (nint)curBlk;
                    blk->P0X[lane] = p0.x; blk->P0Y[lane] = p0.y; blk->P0Z[lane] = p0.z;
                    blk->P1X[lane] = p1.x; blk->P1Y[lane] = p1.y; blk->P1Z[lane] = p1.z;
                    blk->P2X[lane] = p2.x; blk->P2Y[lane] = p2.y; blk->P2Z[lane] = p2.z;

                    Point2f uv0, uv1, uv2;
                    if (b.Mesh.uv != null)
                    {
                        uv0 = b.Mesh.uv[v0];
                        uv1 = b.Mesh.uv[v1];
                        uv2 = b.Mesh.uv[v2];
                    }
                    else
                    {
                        uv0 = new Point2f(0f, 0f);
                        uv1 = new Point2f(1f, 0f);
                        uv2 = new Point2f(1f, 1f);
                    }

                    tri8AlphaLanes[((nint)curBlk << 3) + lane] = new Tri8AlphaLane
                    {
                        U0 = uv0.x, V0 = uv0.y,
                        U1 = uv1.x, V1 = uv1.y,
                        U2 = uv2.x, V2 = uv2.y,
                        BatchIdx = isOpaque ? ~batchIdx : batchIdx,
                        ElemIndex = elemIdx
                    };

                    ++totalValid;
                    ++lane;
                    if (lane == 8)
                    {
                        ++curBlk;
                        lane = 0;
                    }
                }

                if (totalValid == 0)
                {
                    outChild = 0;
                    outType = TAG_EMPTY;
                    return;
                }

                int lastCount = lane == 0 ? 8 : lane;
                if (lane > 0)
                {
                    Tri8Verts* blk = tri8AlphaVerts + (nint)curBlk;
                    for (int k = lane; k < 8; ++k)
                    {
                        blk->P0X[k] = blk->P0Y[k] = blk->P0Z[k] = 0f;
                        blk->P1X[k] = blk->P1Y[k] = blk->P1Z[k] = 0f;
                        blk->P2X[k] = blk->P2Y[k] = blk->P2Z[k] = 0f;
                    }
                    ++curBlk;
                }

                int numBlocks = (int)(curBlk - firstBlock);
                cur.NAlphaBlocks = curBlk;
                if (numBlocks == 1)
                {
                    outChild = (int)firstBlock;
                    outType = MakeChildType(TAG_TRI8_ALPHA_SINGLE, lastCount);
                }
                else
                {
                    int multiIdx = (int)cur.NAlphaMulti++;
                    tri8AlphaMultiLeaves[multiIdx] = new Tri8MultiLeaf
                    {
                        FirstBlock = (int)firstBlock,
                        NumBlocks = numBlocks,
                        LastBlockCount = lastCount
                    };
                    outChild = multiIdx;
                    outType = MakeChildType(TAG_TRI8_ALPHA_MULTI, 0);
                }
                return;
            }

            case KIND_CURVE:
            {
                long first = cur.NHotCurves;
                Span<Point3f> parentCp = stackalloc Point3f[4];
                for (int i = 0; i < nPrims; ++i)
                {
                    PrimRef pr = ordered[offsets[i]];
                    int parentIdx = pr.SrcIdx();
                    ref readonly CurveParentSegment seg = ref curveParentSegs[parentIdx];
                    seg.GetURange(pr.ElemIndex, out float uMin, out float uMax);
                    parentCp[0] = seg.Cp0; parentCp[1] = seg.Cp1; parentCp[2] = seg.Cp2; parentCp[3] = seg.Cp3;
                    Array4<Point3f> cp = CubicBezierControlPoints(parentCp, uMin, uMax);

                    nint idx = (nint)cur.NHotCurves++;
                    hotCurves[idx] = new HotCurve
                    {
                        X0 = cp[0].x, X1 = cp[1].x, X2 = cp[2].x, X3 = cp[3].x,
                        Y0 = cp[0].y, Y1 = cp[1].y, Y2 = cp[2].y, Y3 = cp[3].y,
                        Z0 = cp[0].z, Z1 = cp[1].z, Z2 = cp[2].z, Z3 = cp[3].z,
                        W0 = Lerp(uMin, seg.W0, seg.W1),
                        W1 = Lerp(uMax, seg.W0, seg.W1),
                        MaxWidthEps = seg.MaxWidthEps,
                        MetaIdx = (int)idx
                    };
                    hotCurveMeta[idx] = new HotCurveMeta
                    {
                        ParentIdx = parentIdx,
                        StyleIdx = seg.StyleIdx,
                        UMin = uMin,
                        UMax = uMax
                    };
                }
                if (nPrims <= 15)
                {
                    outChild = (int)first;
                    outType = MakeChildType(TAG_CURVE_SINGLE, nPrims);
                }
                else
                {
                    int multiIdx = (int)cur.NHotCurveMulti++;
                    hotCurveMultiLeaves[multiIdx] = new HotRangeLeaf { First = (int)first, Count = nPrims };
                    outChild = multiIdx;
                    outType = MakeChildType(TAG_CURVE_MULTI, 0);
                }
                return;
            }

            case KIND_QUAD:
            {
                long first = cur.NHotQuads;
                for (int i = 0; i < nPrims; ++i)
                {
                    PrimRef pr = ordered[offsets[i]];
                    int batchIdx = pr.SrcIdx();
                    int elemIdx = pr.ElemIndex;
                    QuadMeshBatch b = quadBatches[batchIdx];
                    int blpIdx = b.GetBlpIndex(elemIdx);
                    long vi = (long)blpIdx * 4;
                    int[] indices = b.Mesh.vertexIndices;
                    Point3f[] pts = b.Mesh.p;
                    nint idx = (nint)cur.NHotQuads++;
                    hotQuads[idx] = new HotQuad
                    {
                        P00 = pts[indices[vi]],
                        P10 = pts[indices[vi + 1]],
                        P01 = pts[indices[vi + 2]],
                        P11 = pts[indices[vi + 3]],
                        BatchIdx = batchIdx,
                        ElemIndex = elemIdx,
                        BlpIndex = blpIdx
                    };
                }
                if (nPrims <= 15)
                {
                    outChild = (int)first;
                    outType = MakeChildType(TAG_QUAD_SINGLE, nPrims);
                }
                else
                {
                    int multiIdx = (int)cur.NHotQuadMulti++;
                    hotQuadMultiLeaves[multiIdx] = new HotRangeLeaf { First = (int)first, Count = nPrims };
                    outChild = multiIdx;
                    outType = MakeChildType(TAG_QUAD_MULTI, 0);
                }
                return;
            }

            case KIND_INSTANCE:
            {
                long first = cur.NHotInsts;
                for (int i = 0; i < nPrims; ++i)
                    hotInstIndices[(nint)cur.NHotInsts++] = ordered[offsets[i]].ElemIndex;
                if (nPrims <= 15)
                {
                    outChild = (int)first;
                    outType = MakeChildType(TAG_INSTANCE_SINGLE, nPrims);
                }
                else
                {
                    int multiIdx = (int)cur.NHotInstMulti++;
                    hotInstMultiLeaves[multiIdx] = new HotRangeLeaf { First = (int)first, Count = nPrims };
                    outChild = multiIdx;
                    outType = MakeChildType(TAG_INSTANCE_MULTI, 0);
                }
                return;
            }

            default:
            {
                long first = cur.NGenericPrims;
                for (int i = 0; i < nPrims; ++i)
                    genericPrimRefs[(nint)cur.NGenericPrims++] = ordered[offsets[i]];
                int leafIdx = (int)cur.NGenericLeaves++;
                genericLeaves[leafIdx] = new HotRangeLeaf { First = (int)first, Count = nPrims };
                outChild = leafIdx;
                outType = MakeChildType(TAG_GENERIC_LEAF, 0);
                return;
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private int EmitMBVHSubtree(TopNode[] topNodes, TaskTree[] taskTrees, PrimRef* ordered,
                                CurveParentSegment[] curveParentSegs, NodeRef node, ref MBVHCounts cur)
    {
        int myIdx = (int)cur.NNodes++;
        Span<NodeRef> children = stackalloc NodeRef[8];
        int nCh = ExpandMBVHChildren(topNodes, taskTrees, node, children);

        Span<Bounds3f> cBounds = stackalloc Bounds3f[8];
        Span<int> cIdx = stackalloc int[8];
        Span<byte> cType = stackalloc byte[8];
        int outSlot = 0;

        for (int i = 0; i < nCh; ++i)
        {
            int idx;
            byte ct;
            if (IsMBVHLeaf(topNodes, taskTrees, children[i]))
            {
                EmitLeaf(topNodes, taskTrees, ordered, curveParentSegs, children[i], ref cur, out idx, out ct);
            }
            else
            {
                idx = EmitMBVHSubtree(topNodes, taskTrees, ordered, curveParentSegs, children[i], ref cur);
                ct = MakeChildType(TAG_INTERIOR, 0);
            }
            if (ct != TAG_EMPTY)
            {
                cBounds[outSlot] = GetNodeBounds(topNodes, taskTrees, children[i]);
                cIdx[outSlot] = idx;
                cType[outSlot] = ct;
                ++outSlot;
            }
        }

        PackQuantizedNode(mbvhNodes + (nint)myIdx, outSlot, cBounds, cIdx, cType);
        return myIdx;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static void RunCountFrontierTask(TopNode[] topNodes, TaskTree[] taskTrees,
                                             List<NodeRef> frontierRoots, MBVHCounts[] subCounts, int fi)
    {
        MBVHCounts c = default;
        CountMBVHSubtree(topNodes, taskTrees, frontierRoots[fi], ref c);
        subCounts[fi] = c;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void RunEmitFrontierTask(TopNode[] topNodes, TaskTree[] taskTrees, PrimRef* ordered,
                                     CurveParentSegment[] curveParentSegs, List<NodeRef> frontierRoots,
                                     MBVHCounts[] subCursors, int[] frontierNodeIdx, int fi)
    {
        MBVHCounts cur = subCursors[fi];
        frontierNodeIdx[fi] = EmitMBVHSubtree(topNodes, taskTrees, ordered,
                                              curveParentSegs, frontierRoots[fi], ref cur);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private void BuildMBVH8FromFlat(TopNode[] topNodes, TaskTree[] taskTrees, PrimRef* ordered,
                                    NodeRef rootRef, CurveParentSegment[] curveParentSegs,
                                    int totalPrims, int nThreads)
    {
        if (totalPrims < 4096 || nThreads <= 1)
        {
            MBVHCounts total = default;
            CountMBVHSubtree(topNodes, taskTrees, rootRef, ref total);
            AllocateMBVH8(in total);
            MBVHCounts cursor = default;
            EmitMBVHSubtree(topNodes, taskTrees, ordered, curveParentSegs, rootRef, ref cursor);
            return;
        }

        // Parallel 3-pass MBVH8 collapse: collect top 3 levels (up to 512 frontier roots),
        // count in parallel, prefix-sum exact offsets, allocate once, emit in parallel lock-free!
        List<TopSpec> topSpecs = new(80);
        List<NodeRef> frontierRoots = new(512);
        MBVHCounts topLeafCounts = default;
        const int MaxTopDepth = 3;

        int CollectTop(NodeRef node, int depth)
        {
            int specIdx = topSpecs.Count;
            TopSpec spec = new() { MyNodeIdx = specIdx };
            topSpecs.Add(spec);

            Span<NodeRef> ch = stackalloc NodeRef[8];
            int nCh = ExpandMBVHChildren(topNodes, taskTrees, node, ch);
            spec.NChildren = nCh;
            for (int i = 0; i < nCh; ++i)
            {
                spec.SetChild(i, ch[i]);
                spec.SetTop(i, -1);
                spec.SetFrontier(i, -1);
                if (IsMBVHLeaf(topNodes, taskTrees, ch[i]))
                {
                    CountLeaf(topNodes, taskTrees, ch[i], ref topLeafCounts);
                }
                else if (depth + 1 < MaxTopDepth)
                {
                    spec.SetTop(i, CollectTop(ch[i], depth + 1));
                }
                else
                {
                    spec.SetFrontier(i, frontierRoots.Count);
                    frontierRoots.Add(ch[i]);
                }
            }
            topSpecs[specIdx] = spec;
            return specIdx;
        }

        CollectTop(rootRef, 0);

        int nFrontier = frontierRoots.Count;
        MBVHCounts[] subCounts = new MBVHCounts[nFrontier];
        if (nFrontier > 1)
        {
            ParallelFor(0, nFrontier, (long i) =>
                RunCountFrontierTask(topNodes, taskTrees, frontierRoots, subCounts, (int)i));
        }
        else if (nFrontier == 1)
        {
            RunCountFrontierTask(topNodes, taskTrees, frontierRoots, subCounts, 0);
        }

        MBVHCounts totalCounts = default;
        totalCounts.NNodes = topSpecs.Count;
        MBVHCounts topCursor = default;
        totalCounts.Add(in topLeafCounts);

        MBVHCounts[] subCursors = new MBVHCounts[nFrontier];
        for (int i = 0; i < nFrontier; ++i)
        {
            subCursors[i] = totalCounts;
            totalCounts.Add(in subCounts[i]);
        }

        AllocateMBVH8(in totalCounts);

        int[] frontierNodeIdx = new int[nFrontier];
        nint orderedAddr = (nint)ordered;
        if (nFrontier > 1)
        {
            ParallelFor(0, nFrontier, (long i) =>
                RunEmitFrontierTask(topNodes, taskTrees, (PrimRef*)orderedAddr, curveParentSegs,
                                    frontierRoots, subCursors, frontierNodeIdx, (int)i));
        }
        else if (nFrontier == 1)
        {
            RunEmitFrontierTask(topNodes, taskTrees, ordered, curveParentSegs,
                                frontierRoots, subCursors, frontierNodeIdx, 0);
        }

        Span<Bounds3f> cBounds = stackalloc Bounds3f[8];
        Span<int> cIdx = stackalloc int[8];
        Span<byte> cType = stackalloc byte[8];
        for (int s = 0; s < topSpecs.Count; ++s)
        {
            TopSpec spec = topSpecs[s];
            int outSlot = 0;
            for (int i = 0; i < spec.NChildren; ++i)
            {
                int idx;
                byte ct;
                int topCh = spec.GetTop(i);
                int frCh = spec.GetFrontier(i);
                NodeRef childRef = spec.GetChild(i);
                if (topCh >= 0)
                {
                    idx = topSpecs[topCh].MyNodeIdx;
                    ct = MakeChildType(TAG_INTERIOR, 0);
                }
                else if (frCh >= 0)
                {
                    idx = frontierNodeIdx[frCh];
                    ct = MakeChildType(TAG_INTERIOR, 0);
                }
                else
                {
                    EmitLeaf(topNodes, taskTrees, ordered, curveParentSegs, childRef, ref topCursor, out idx, out ct);
                }

                if (ct != TAG_EMPTY)
                {
                    cBounds[outSlot] = GetNodeBounds(topNodes, taskTrees, childRef);
                    cIdx[outSlot] = idx;
                    cType[outSlot] = ct;
                    ++outSlot;
                }
            }
            PackQuantizedNode(mbvhNodes + (nint)spec.MyNodeIdx, outSlot, cBounds, cIdx, cType);
        }
    }

    // ---- AVX2 + FMA Traversal Helpers ----

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector256<float> LoadQ8(byte* p) =>
        Avx.ConvertToVector256Single(Avx2.ConvertToVector256Int32(p));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector256<float> DiffOfProd8(Vector256<float> a, Vector256<float> b,
                                                Vector256<float> c, Vector256<float> d)
    {
        Vector256<float> cd = Avx.Multiply(c, d);
        Vector256<float> dop = Fma.MultiplySubtract(a, b, cd);
        Vector256<float> err = Fma.MultiplyAddNegated(c, d, cd);
        return Avx.Add(dop, err);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static RayTriPrecomp MakeRayTriPrecomp(in Ray ray)
    {
        float ax = MathF.Abs(ray.d.x), ay = MathF.Abs(ray.d.y), az = MathF.Abs(ray.d.z);
        int kz = ax > ay ? (ax > az ? 0 : 2) : (ay > az ? 1 : 2);
        int kx = kz + 1; if (kx == 3) kx = 0;
        int ky = kx + 1; if (ky == 3) ky = 0;

        float ox = ray.o[kx], oy = ray.o[ky], oz = ray.o[kz];
        float dx = ray.d[kx], dy = ray.d[ky], dz = ray.d[kz];
        float invDz = 1f / dz;
        return new RayTriPrecomp
        {
            VOx = Vector256.Create(ox),
            VOy = Vector256.Create(oy),
            VOz = Vector256.Create(oz),
            VSx = Vector256.Create(-dx / dz),
            VSy = Vector256.Create(-dy / dz),
            VSz = Vector256.Create(invDz),
            VZero = Vector256<float>.Zero,
            Kx = kx,
            Ky = ky,
            Kz = kz
        };
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static CurveRayPrecomp MakeCurveRayPrecomp(in Ray ray)
    {
        float rayLen = Length(ray.d);
        float invRayLen = 1f / rayLen;
        float ezx = ray.d.x * invRayLen;
        float ezy = ray.d.y * invRayLen;
        float ezz = ray.d.z * invRayLen;
        return new CurveRayPrecomp
        {
            VOx = Vector128.Create(ray.o.x),
            VOy = Vector128.Create(ray.o.y),
            VOz = Vector128.Create(ray.o.z),
            VEzX = Vector128.Create(ezx),
            VEzY = Vector128.Create(ezy),
            VEzZ = Vector128.Create(ezz),
            EzX = ezx,
            EzY = ezy,
            EzZ = ezz,
            RayLen = rayLen,
            InvRayLen = invRayLen
        };
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static uint TestNodeSlowSlab(MBVH8Node* node, byte* qBase,
                                         nint qxNear, nint qxFar, nint qyNear, nint qyFar, nint qzNear, nint qzFar,
                                         float rayOx, float rayOy, float rayOz, float invX, float invY, float invZ,
                                         Vector256<float> vZero, Vector256<float> vInf, Vector256<float> vPad,
                                         Vector256<float> vSlabTMax, out Vector256<float> tMinV)
    {
        Vector256<float> vOrgX = Vector256.Create(rayOx);
        Vector256<float> vOrgY = Vector256.Create(rayOy);
        Vector256<float> vOrgZ = Vector256.Create(rayOz);
        Vector256<float> vInvX = Vector256.Create(invX);
        Vector256<float> vInvY = Vector256.Create(invY);
        Vector256<float> vInvZ = Vector256.Create(invZ);
        Vector256<float> vOrigX = Vector256.Create(node->Origin[0]);
        Vector256<float> vSclX = Vector256.Create(node->Scale[0]);
        Vector256<float> vOrigY = Vector256.Create(node->Origin[1]);
        Vector256<float> vSclY = Vector256.Create(node->Scale[1]);
        Vector256<float> vOrigZ = Vector256.Create(node->Origin[2]);
        Vector256<float> vSclZ = Vector256.Create(node->Scale[2]);

        Vector256<float> t0x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxNear), vSclX, vOrigX), vOrgX), vInvX);
        Vector256<float> t1x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxFar), vSclX, vOrigX), vOrgX), vInvX);
        Vector256<float> t0y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyNear), vSclY, vOrigY), vOrgY), vInvY);
        Vector256<float> t1y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyFar), vSclY, vOrigY), vOrgY), vInvY);
        Vector256<float> t0z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzNear), vSclZ, vOrigZ), vOrgZ), vInvZ);
        Vector256<float> t1z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzFar), vSclZ, vOrigZ), vOrgZ), vInvZ);

        tMinV = Avx.Max(t0z, Avx.Max(t0y, Avx.Max(t0x, vZero)));
        Vector256<float> tMaxV = Avx.Multiply(Avx.Min(t1z, Avx.Min(t1y, Avx.Min(t1x, vInf))), vPad);
        Vector256<float> hitV = Avx.And(
            Avx.Compare(tMinV, tMaxV, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling),
            Avx.Compare(tMinV, vSlabTMax, FloatComparisonMode.OrderedLessThanNonSignaling));
        return (uint)Avx.MoveMask(hitV) & node->ValidMask;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private void PrefetchChild(int idx, byte packedType)
    {
        if (!Sse.IsSupported)
            return;
        byte tag = (byte)(packedType & 0x0F);
        if (tag == TAG_INTERIOR)
        {
            byte* p = (byte*)(mbvhNodes + (nint)idx);
            Sse.Prefetch0(p);
            Sse.Prefetch0(p + 64);
        }
        else if (tag == TAG_TRI8_SINGLE)
        {
            byte* p = (byte*)(tri8Verts + (nint)idx);
            Sse.Prefetch0(p);
            Sse.Prefetch0(p + 64);
            Sse.Prefetch1(p + 128);
            Sse.Prefetch1(p + 192);
            Sse.Prefetch1(p + 256);
        }
        else if (tag == TAG_CURVE_SINGLE)
        {
            Sse.Prefetch0(hotCurves + (nint)idx);
        }
        else if (tag == TAG_QUAD_SINGLE)
        {
            Sse.Prefetch0(hotQuads + (nint)idx);
        }
        else if (tag == TAG_TRI8_ALPHA_SINGLE)
        {
            byte* p = (byte*)(tri8AlphaVerts + (nint)idx);
            Sse.Prefetch0(p);
            Sse.Prefetch1(p + 64);
            Sse.Prefetch1(p + 128);
        }
    }

    // ---- Bit-Exact Watertight AVX2 8-Triangle Intersection ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectTri8ClosestFallback(Tri8Verts* blk, uint fbMask, in Ray ray,
                                                     ref float tMax, ref TriangleIntersection bestTi, ref int bestLane)
    {
        bool hitAny = false;
        while (fbMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(fbMask);
            fbMask &= fbMask - 1;
            Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
            Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
            Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
            TriangleIntersection? ti = Triangle.IntersectTriangle(in ray, tMax, p0, p1, p2);
            if (ti.HasValue)
            {
                tMax = ti.Value.t;
                bestTi = ti.Value;
                bestLane = lane;
                hitAny = true;
            }
        }
        return hitAny;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectTri8AnyFallback(Tri8Verts* blk, uint fbMask, in Ray ray, float tMax)
    {
        while (fbMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(fbMask);
            fbMask &= fbMask - 1;
            Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
            Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
            Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
            if (Triangle.IntersectTriangle(in ray, tMax, p0, p1, p2).HasValue)
                return true;
        }
        return false;
    }

    // Closest, shadow and alpha traversal must round the shear as in
    // Triangle.IntersectTriangle. Keep the compensated edge test separate.
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectTri8Closest(Tri8Verts* blk, int count, in Ray ray, in RayTriPrecomp rp, float* buf,
                                             ref float tMax, ref TriangleIntersection bestTi, ref int bestLane)
    {
        uint validMask = (1u << count) - 1u;
        int offX = rp.Kx << 3, offY = rp.Ky << 3, offZ = rp.Kz << 3;
        float* p0Base = blk->P0X, p1Base = blk->P1X, p2Base = blk->P2X;

        Vector256<float> p0tx = Avx.Subtract(Avx.LoadVector256(p0Base + offX), rp.VOx);
        Vector256<float> p0ty = Avx.Subtract(Avx.LoadVector256(p0Base + offY), rp.VOy);
        Vector256<float> p0tz = Avx.Subtract(Avx.LoadVector256(p0Base + offZ), rp.VOz);

        Vector256<float> p1tx = Avx.Subtract(Avx.LoadVector256(p1Base + offX), rp.VOx);
        Vector256<float> p1ty = Avx.Subtract(Avx.LoadVector256(p1Base + offY), rp.VOy);
        Vector256<float> p1tz = Avx.Subtract(Avx.LoadVector256(p1Base + offZ), rp.VOz);

        Vector256<float> p2tx = Avx.Subtract(Avx.LoadVector256(p2Base + offX), rp.VOx);
        Vector256<float> p2ty = Avx.Subtract(Avx.LoadVector256(p2Base + offY), rp.VOy);
        Vector256<float> p2tz = Avx.Subtract(Avx.LoadVector256(p2Base + offZ), rp.VOz);

        p0tx = Avx.Add(p0tx, Avx.Multiply(rp.VSx, p0tz));
        p0ty = Avx.Add(p0ty, Avx.Multiply(rp.VSy, p0tz));
        p1tx = Avx.Add(p1tx, Avx.Multiply(rp.VSx, p1tz));
        p1ty = Avx.Add(p1ty, Avx.Multiply(rp.VSy, p1tz));
        p2tx = Avx.Add(p2tx, Avx.Multiply(rp.VSx, p2tz));
        p2ty = Avx.Add(p2ty, Avx.Multiply(rp.VSy, p2tz));

        Vector256<float> e0 = DiffOfProd8(p1tx, p2ty, p1ty, p2tx);
        Vector256<float> e1 = DiffOfProd8(p2tx, p0ty, p2ty, p0tx);
        Vector256<float> e2 = DiffOfProd8(p0tx, p1ty, p0ty, p1tx);

        bool hitAny = false;

        Vector256<float> zeroEdge = Avx.Or(
            Avx.Compare(e0, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
            Avx.Or(Avx.Compare(e1, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
                   Avx.Compare(e2, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling)));
        uint fbMask = (uint)Avx.MoveMask(zeroEdge) & validMask;
        if (fbMask != 0)
        {
            validMask &= ~fbMask;
            hitAny = IntersectTri8ClosestFallback(blk, fbMask, in ray, ref tMax, ref bestTi, ref bestLane);
            if (validMask == 0)
                return hitAny;
        }

        Vector256<float> diffSign = Avx.AndNot(zeroEdge, Avx.Or(Avx.Xor(e0, e1), Avx.Xor(e1, e2)));
        uint candMask = (~(uint)Avx.MoveMask(diffSign)) & validMask;
        if (candMask == 0)
            return hitAny;

        Vector256<float> det = Avx.Add(Avx.Add(e0, e1), e2);

        p0tz = Avx.Multiply(p0tz, rp.VSz);
        p1tz = Avx.Multiply(p1tz, rp.VSz);
        p2tz = Avx.Multiply(p2tz, rp.VSz);
        Vector256<float> tScaled = Fma.MultiplyAdd(e2, p2tz, Fma.MultiplyAdd(e1, p1tz, Avx.Multiply(e0, p0tz)));

        Vector256<float> signBit = Vector256.Create(-0.0f);
        Vector256<float> detSign = Avx.And(det, signBit);
        Vector256<float> tScaledS = Avx.Xor(tScaled, detSign);
        Vector256<float> tMaxDetS = Avx.Xor(Avx.Multiply(Vector256.Create(tMax), det), detSign);
        Vector256<float> okT = Avx.And(
            Avx.Compare(tScaledS, rp.VZero, FloatComparisonMode.OrderedGreaterThanNonSignaling),
            Avx.Compare(tScaledS, tMaxDetS, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling));
        candMask &= (uint)Avx.MoveMask(okT);
        if (candMask == 0)
            return hitAny;

        Vector256<float> vg2 = Vector256.Create(Gamma(2));
        Vector256<float> vg3 = Vector256.Create(Gamma(3));
        Vector256<float> vg5 = Vector256.Create(Gamma(5));
        Vector256<float> maxZt = Avx.Max(Avx.AndNot(signBit, p0tz),
                                 Avx.Max(Avx.AndNot(signBit, p1tz), Avx.AndNot(signBit, p2tz)));
        Vector256<float> deltaZ = Avx.Multiply(vg3, maxZt);
        Vector256<float> maxXt = Avx.Max(Avx.AndNot(signBit, p0tx),
                                 Avx.Max(Avx.AndNot(signBit, p1tx), Avx.AndNot(signBit, p2tx)));
        Vector256<float> maxYt = Avx.Max(Avx.AndNot(signBit, p0ty),
                                 Avx.Max(Avx.AndNot(signBit, p1ty), Avx.AndNot(signBit, p2ty)));
        Vector256<float> deltaX = Avx.Multiply(vg5, Avx.Add(maxXt, maxZt));
        Vector256<float> deltaY = Avx.Multiply(vg5, Avx.Add(maxYt, maxZt));
        Vector256<float> deltaE = Avx.Multiply(Vector256.Create(2f),
            Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg2, maxXt), maxYt),
                            Avx.Multiply(deltaY, maxXt)),
                    Avx.Multiply(deltaX, maxYt)));
        Vector256<float> maxE = Avx.Max(Avx.AndNot(signBit, e0),
                                Avx.Max(Avx.AndNot(signBit, e1), Avx.AndNot(signBit, e2)));
        Vector256<float> invDetV = Avx.Divide(Vector256.Create(1f), det);
        Vector256<float> tV = Avx.Multiply(tScaled, invDetV);
        Vector256<float> deltaT = Avx.Multiply(
            Avx.Multiply(Vector256.Create(3f),
                Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg3, maxE), maxZt),
                                Avx.Multiply(deltaE, maxZt)),
                        Avx.Multiply(deltaZ, maxE))),
            Avx.AndNot(signBit, invDetV));
        candMask &= (uint)Avx.MoveMask(Avx.Compare(tV, deltaT, FloatComparisonMode.OrderedGreaterThanNonSignaling));
        if (candMask == 0)
            return hitAny;

        Avx.Store(buf, e0);
        Avx.Store(buf + 8, e1);
        Avx.Store(buf + 16, e2);
        Avx.Store(buf + 24, det);
        Avx.Store(buf + 32, tScaled);

        while (candMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(candMask);
            candMask &= candMask - 1;
            float dL = buf[24 + lane];
            float tsL = buf[32 + lane];
            if (dL < 0f)
            {
                if (tsL >= 0f || tsL < tMax * dL)
                    continue;
            }
            else
            {
                if (tsL <= 0f || tsL > tMax * dL)
                    continue;
            }

            float invDet = 1f / dL;
            float t = tsL * invDet;
            tMax = t;
            bestTi = new TriangleIntersection(buf[lane] * invDet, buf[8 + lane] * invDet, buf[16 + lane] * invDet, t);
            bestLane = lane;
            hitAny = true;
        }
        return hitAny;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectTri8MultiClosest(Tri8Verts* verts, Tri8MultiLeaf ml, in Ray ray, in RayTriPrecomp rp,
                                                  float* buf, ref float tMax, ref TriangleIntersection bestTi,
                                                  ref int bestBlockIdx, ref int bestLane)
    {
        bool hitAny = false;
        for (int b = 0; b < ml.NumBlocks; ++b)
        {
            int blkIdx = ml.FirstBlock + b;
            int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
            int lane = -1;
            if (IntersectTri8Closest(verts + (nint)blkIdx, cnt, in ray, in rp, buf, ref tMax, ref bestTi, ref lane))
            {
                bestBlockIdx = blkIdx;
                bestLane = lane;
                hitAny = true;
            }
        }
        return hitAny;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectTri8Any(Tri8Verts* blk, int count, in Ray ray, in RayTriPrecomp rp, float tMax)
    {
        uint validMask = (1u << count) - 1u;
        int offX = rp.Kx << 3, offY = rp.Ky << 3, offZ = rp.Kz << 3;
        float* p0Base = blk->P0X, p1Base = blk->P1X, p2Base = blk->P2X;

        Vector256<float> p0tx = Avx.Subtract(Avx.LoadVector256(p0Base + offX), rp.VOx);
        Vector256<float> p0ty = Avx.Subtract(Avx.LoadVector256(p0Base + offY), rp.VOy);
        Vector256<float> p0tz = Avx.Subtract(Avx.LoadVector256(p0Base + offZ), rp.VOz);

        Vector256<float> p1tx = Avx.Subtract(Avx.LoadVector256(p1Base + offX), rp.VOx);
        Vector256<float> p1ty = Avx.Subtract(Avx.LoadVector256(p1Base + offY), rp.VOy);
        Vector256<float> p1tz = Avx.Subtract(Avx.LoadVector256(p1Base + offZ), rp.VOz);

        Vector256<float> p2tx = Avx.Subtract(Avx.LoadVector256(p2Base + offX), rp.VOx);
        Vector256<float> p2ty = Avx.Subtract(Avx.LoadVector256(p2Base + offY), rp.VOy);
        Vector256<float> p2tz = Avx.Subtract(Avx.LoadVector256(p2Base + offZ), rp.VOz);

        p0tx = Avx.Add(p0tx, Avx.Multiply(rp.VSx, p0tz));
        p0ty = Avx.Add(p0ty, Avx.Multiply(rp.VSy, p0tz));
        p1tx = Avx.Add(p1tx, Avx.Multiply(rp.VSx, p1tz));
        p1ty = Avx.Add(p1ty, Avx.Multiply(rp.VSy, p1tz));
        p2tx = Avx.Add(p2tx, Avx.Multiply(rp.VSx, p2tz));
        p2ty = Avx.Add(p2ty, Avx.Multiply(rp.VSy, p2tz));

        Vector256<float> e0 = DiffOfProd8(p1tx, p2ty, p1ty, p2tx);
        Vector256<float> e1 = DiffOfProd8(p2tx, p0ty, p2ty, p0tx);
        Vector256<float> e2 = DiffOfProd8(p0tx, p1ty, p0ty, p1tx);

        Vector256<float> zeroEdge = Avx.Or(
            Avx.Compare(e0, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
            Avx.Or(Avx.Compare(e1, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
                   Avx.Compare(e2, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling)));
        uint fbMask = (uint)Avx.MoveMask(zeroEdge) & validMask;
        if (fbMask != 0)
        {
            validMask &= ~fbMask;
            if (IntersectTri8AnyFallback(blk, fbMask, in ray, tMax))
                return true;
            if (validMask == 0)
                return false;
        }

        Vector256<float> diffSign = Avx.AndNot(zeroEdge, Avx.Or(Avx.Xor(e0, e1), Avx.Xor(e1, e2)));
        uint candMask = (~(uint)Avx.MoveMask(diffSign)) & validMask;
        if (candMask == 0)
            return false;

        Vector256<float> det = Avx.Add(Avx.Add(e0, e1), e2);

        p0tz = Avx.Multiply(p0tz, rp.VSz);
        p1tz = Avx.Multiply(p1tz, rp.VSz);
        p2tz = Avx.Multiply(p2tz, rp.VSz);
        Vector256<float> tScaled = Fma.MultiplyAdd(e2, p2tz, Fma.MultiplyAdd(e1, p1tz, Avx.Multiply(e0, p0tz)));

        Vector256<float> signBit = Vector256.Create(-0.0f);
        Vector256<float> detSign = Avx.And(det, signBit);
        Vector256<float> tScaledS = Avx.Xor(tScaled, detSign);
        Vector256<float> tMaxDetS = Avx.Xor(Avx.Multiply(Vector256.Create(tMax), det), detSign);
        Vector256<float> okT = Avx.And(
            Avx.Compare(tScaledS, rp.VZero, FloatComparisonMode.OrderedGreaterThanNonSignaling),
            Avx.Compare(tScaledS, tMaxDetS, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling));
        candMask &= (uint)Avx.MoveMask(okT);
        if (candMask == 0)
            return false;

        Vector256<float> vg2 = Vector256.Create(Gamma(2));
        Vector256<float> vg3 = Vector256.Create(Gamma(3));
        Vector256<float> vg5 = Vector256.Create(Gamma(5));
        Vector256<float> maxZt = Avx.Max(Avx.AndNot(signBit, p0tz),
                                 Avx.Max(Avx.AndNot(signBit, p1tz), Avx.AndNot(signBit, p2tz)));
        Vector256<float> deltaZ = Avx.Multiply(vg3, maxZt);
        Vector256<float> maxXt = Avx.Max(Avx.AndNot(signBit, p0tx),
                                 Avx.Max(Avx.AndNot(signBit, p1tx), Avx.AndNot(signBit, p2tx)));
        Vector256<float> maxYt = Avx.Max(Avx.AndNot(signBit, p0ty),
                                 Avx.Max(Avx.AndNot(signBit, p1ty), Avx.AndNot(signBit, p2ty)));
        Vector256<float> deltaX = Avx.Multiply(vg5, Avx.Add(maxXt, maxZt));
        Vector256<float> deltaY = Avx.Multiply(vg5, Avx.Add(maxYt, maxZt));
        Vector256<float> deltaE = Avx.Multiply(Vector256.Create(2f),
            Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg2, maxXt), maxYt),
                            Avx.Multiply(deltaY, maxXt)),
                    Avx.Multiply(deltaX, maxYt)));
        Vector256<float> maxE = Avx.Max(Avx.AndNot(signBit, e0),
                                Avx.Max(Avx.AndNot(signBit, e1), Avx.AndNot(signBit, e2)));
        Vector256<float> invDetV = Avx.Divide(Vector256.Create(1f), det);
        Vector256<float> tV = Avx.Multiply(tScaled, invDetV);
        Vector256<float> deltaT = Avx.Multiply(
            Avx.Multiply(Vector256.Create(3f),
                Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg3, maxE), maxZt),
                                Avx.Multiply(deltaE, maxZt)),
                        Avx.Multiply(deltaZ, maxE))),
            Avx.AndNot(signBit, invDetV));
        candMask &= (uint)Avx.MoveMask(Avx.Compare(tV, deltaT, FloatComparisonMode.OrderedGreaterThanNonSignaling));
        return candMask != 0;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectTri8MultiAny(Tri8Verts* verts, Tri8MultiLeaf ml, in Ray ray, in RayTriPrecomp rp,
                                              float tMax)
    {
        for (int b = 0; b < ml.NumBlocks; ++b)
        {
            int blkIdx = ml.FirstBlock + b;
            int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
            if (IntersectTri8Any(verts + (nint)blkIdx, cnt, in ray, in rp, tMax))
                return true;
        }
        return false;
    }

    // ---- Alpha-Tested AVX2 8-Triangle Intersection (Zero SurfaceInteraction on Reject) ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    private bool PassTriAlpha(Tri8Verts* blk, Tri8AlphaLane* laneMeta, int lane,
                              float b0, float b1, float b2, float t, in Ray ray)
    {
        int batchIdx = laneMeta->BatchIdx;
        if (batchIdx < 0)
            return true; // opaque triangle packed in mixed Tri8Alpha block
        TriMeshBatch batch = alphaTriBatches[batchIdx];
        FloatTexture? alphaTex = batch.Alpha;
        if (alphaTex == null)
            return true;

        Point2f uvHit = new(
            b0 * laneMeta->U0 + b1 * laneMeta->U1 + b2 * laneMeta->U2,
            b0 * laneMeta->V0 + b1 * laneMeta->V1 + b2 * laneMeta->V2);
        Point3f pHit = new(
            b0 * blk->P0X[lane] + b1 * blk->P1X[lane] + b2 * blk->P2X[lane],
            b0 * blk->P0Y[lane] + b1 * blk->P1Y[lane] + b2 * blk->P2Y[lane],
            b0 * blk->P0Z[lane] + b1 * blk->P1Z[lane] + b2 * blk->P2Z[lane]);
        TextureEvalContext ctx = new() { p = pHit, uv = uvHit };
        if (batch.Mesh.faceIndices != null)
            ctx.faceIndex = batch.Mesh.faceIndices[batch.GetTriIndex(laneMeta->ElemIndex)];

        float a;
        if (alphaTex is FloatImageTexture fit)
            a = fit.Evaluate(in ctx);
        else if (alphaTex is FloatConstantTexture fct)
            a = fct.Evaluate(in ctx);
        else
        {
            Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
            Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
            Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
            Normal3f gn = new(Normalize(Cross(p0 - p2, p1 - p2)));
            if (batch.Mesh.reverseOrientation ^ batch.Mesh.transformSwapsHandedness)
                gn = -gn;
            ctx.n = gn;
            a = alphaTex.Evaluate(in ctx);
        }

        if (a < 1f)
        {
            Float u = (a <= 0f) ? (Float)1 : HashFloat(ray.o, ray.d, t);
            if (u > a)
                return false;
        }
        return true;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private bool IntersectTri8AlphaClosestFallback(Tri8Verts* blk, Tri8AlphaLane* lanes, uint fbMask, in Ray ray,
                                                   ref float tMax, ref TriangleIntersection bestTi, ref int bestLane)
    {
        bool hitAny = false;
        while (fbMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(fbMask);
            fbMask &= fbMask - 1;
            Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
            Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
            Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
            TriangleIntersection? ti = Triangle.IntersectTriangle(in ray, tMax, p0, p1, p2);
            if (ti.HasValue && PassTriAlpha(blk, lanes + lane, lane, ti.Value.b0, ti.Value.b1, ti.Value.b2, ti.Value.t, in ray))
            {
                tMax = ti.Value.t;
                bestTi = ti.Value;
                bestLane = lane;
                hitAny = true;
            }
        }
        return hitAny;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private bool IntersectTri8AlphaAnyFallback(Tri8Verts* blk, Tri8AlphaLane* lanes, uint fbMask, in Ray ray, float tMax)
    {
        while (fbMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(fbMask);
            fbMask &= fbMask - 1;
            Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
            Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
            Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
            TriangleIntersection? ti = Triangle.IntersectTriangle(in ray, tMax, p0, p1, p2);
            if (ti.HasValue && PassTriAlpha(blk, lanes + lane, lane, ti.Value.b0, ti.Value.b1, ti.Value.b2, ti.Value.t, in ray))
                return true;
        }
        return false;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private bool IntersectTri8AlphaClosest(Tri8Verts* blk, Tri8AlphaLane* lanes, int count, in Ray ray, in RayTriPrecomp rp,
                                           float* buf, ref float tMax, ref TriangleIntersection bestTi, ref int bestLane)
    {
        uint validMask = (1u << count) - 1u;
        int offX = rp.Kx << 3, offY = rp.Ky << 3, offZ = rp.Kz << 3;
        float* p0Base = blk->P0X, p1Base = blk->P1X, p2Base = blk->P2X;

        Vector256<float> p0tx = Avx.Subtract(Avx.LoadVector256(p0Base + offX), rp.VOx);
        Vector256<float> p0ty = Avx.Subtract(Avx.LoadVector256(p0Base + offY), rp.VOy);
        Vector256<float> p0tz = Avx.Subtract(Avx.LoadVector256(p0Base + offZ), rp.VOz);
        Vector256<float> p1tx = Avx.Subtract(Avx.LoadVector256(p1Base + offX), rp.VOx);
        Vector256<float> p1ty = Avx.Subtract(Avx.LoadVector256(p1Base + offY), rp.VOy);
        Vector256<float> p1tz = Avx.Subtract(Avx.LoadVector256(p1Base + offZ), rp.VOz);
        Vector256<float> p2tx = Avx.Subtract(Avx.LoadVector256(p2Base + offX), rp.VOx);
        Vector256<float> p2ty = Avx.Subtract(Avx.LoadVector256(p2Base + offY), rp.VOy);
        Vector256<float> p2tz = Avx.Subtract(Avx.LoadVector256(p2Base + offZ), rp.VOz);

        p0tx = Avx.Add(p0tx, Avx.Multiply(rp.VSx, p0tz));
        p0ty = Avx.Add(p0ty, Avx.Multiply(rp.VSy, p0tz));
        p1tx = Avx.Add(p1tx, Avx.Multiply(rp.VSx, p1tz));
        p1ty = Avx.Add(p1ty, Avx.Multiply(rp.VSy, p1tz));
        p2tx = Avx.Add(p2tx, Avx.Multiply(rp.VSx, p2tz));
        p2ty = Avx.Add(p2ty, Avx.Multiply(rp.VSy, p2tz));

        Vector256<float> e0 = DiffOfProd8(p1tx, p2ty, p1ty, p2tx);
        Vector256<float> e1 = DiffOfProd8(p2tx, p0ty, p2ty, p0tx);
        Vector256<float> e2 = DiffOfProd8(p0tx, p1ty, p0ty, p1tx);

        bool hitAny = false;
        Vector256<float> zeroEdge = Avx.Or(
            Avx.Compare(e0, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
            Avx.Or(Avx.Compare(e1, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
                   Avx.Compare(e2, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling)));
        uint fbMask = (uint)Avx.MoveMask(zeroEdge) & validMask;
        if (fbMask != 0)
        {
            validMask &= ~fbMask;
            hitAny = IntersectTri8AlphaClosestFallback(blk, lanes, fbMask, in ray, ref tMax, ref bestTi, ref bestLane);
            if (validMask == 0)
                return hitAny;
        }

        Vector256<float> diffSign = Avx.AndNot(zeroEdge, Avx.Or(Avx.Xor(e0, e1), Avx.Xor(e1, e2)));
        uint candMask = (~(uint)Avx.MoveMask(diffSign)) & validMask;
        if (candMask == 0)
            return hitAny;

        Vector256<float> det = Avx.Add(Avx.Add(e0, e1), e2);

        p0tz = Avx.Multiply(p0tz, rp.VSz);
        p1tz = Avx.Multiply(p1tz, rp.VSz);
        p2tz = Avx.Multiply(p2tz, rp.VSz);
        Vector256<float> tScaled = Fma.MultiplyAdd(e2, p2tz, Fma.MultiplyAdd(e1, p1tz, Avx.Multiply(e0, p0tz)));

        Vector256<float> signBit = Vector256.Create(-0.0f);
        Vector256<float> detSign = Avx.And(det, signBit);
        Vector256<float> tScaledS = Avx.Xor(tScaled, detSign);
        Vector256<float> tMaxDetS = Avx.Xor(Avx.Multiply(Vector256.Create(tMax), det), detSign);
        Vector256<float> okT = Avx.And(
            Avx.Compare(tScaledS, rp.VZero, FloatComparisonMode.OrderedGreaterThanNonSignaling),
            Avx.Compare(tScaledS, tMaxDetS, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling));
        candMask &= (uint)Avx.MoveMask(okT);
        if (candMask == 0)
            return hitAny;

        Vector256<float> vg2 = Vector256.Create(Gamma(2));
        Vector256<float> vg3 = Vector256.Create(Gamma(3));
        Vector256<float> vg5 = Vector256.Create(Gamma(5));
        Vector256<float> maxZt = Avx.Max(Avx.AndNot(signBit, p0tz),
                                 Avx.Max(Avx.AndNot(signBit, p1tz), Avx.AndNot(signBit, p2tz)));
        Vector256<float> deltaZ = Avx.Multiply(vg3, maxZt);
        Vector256<float> maxXt = Avx.Max(Avx.AndNot(signBit, p0tx),
                                 Avx.Max(Avx.AndNot(signBit, p1tx), Avx.AndNot(signBit, p2tx)));
        Vector256<float> maxYt = Avx.Max(Avx.AndNot(signBit, p0ty),
                                 Avx.Max(Avx.AndNot(signBit, p1ty), Avx.AndNot(signBit, p2ty)));
        Vector256<float> deltaX = Avx.Multiply(vg5, Avx.Add(maxXt, maxZt));
        Vector256<float> deltaY = Avx.Multiply(vg5, Avx.Add(maxYt, maxZt));
        Vector256<float> deltaE = Avx.Multiply(Vector256.Create(2f),
            Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg2, maxXt), maxYt),
                            Avx.Multiply(deltaY, maxXt)),
                    Avx.Multiply(deltaX, maxYt)));
        Vector256<float> maxE = Avx.Max(Avx.AndNot(signBit, e0),
                                Avx.Max(Avx.AndNot(signBit, e1), Avx.AndNot(signBit, e2)));
        Vector256<float> invDetV = Avx.Divide(Vector256.Create(1f), det);
        Vector256<float> tV = Avx.Multiply(tScaled, invDetV);
        Vector256<float> deltaT = Avx.Multiply(
            Avx.Multiply(Vector256.Create(3f),
                Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg3, maxE), maxZt),
                                Avx.Multiply(deltaE, maxZt)),
                        Avx.Multiply(deltaZ, maxE))),
            Avx.AndNot(signBit, invDetV));
        candMask &= (uint)Avx.MoveMask(Avx.Compare(tV, deltaT, FloatComparisonMode.OrderedGreaterThanNonSignaling));
        if (candMask == 0)
            return hitAny;

        Avx.Store(buf, e0);
        Avx.Store(buf + 8, e1);
        Avx.Store(buf + 16, e2);
        Avx.Store(buf + 24, det);
        Avx.Store(buf + 32, tScaled);

        while (candMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(candMask);
            candMask &= candMask - 1;
            float dL = buf[24 + lane];
            float tsL = buf[32 + lane];
            if (dL < 0f)
            {
                if (tsL >= 0f || tsL < tMax * dL) continue;
            }
            else
            {
                if (tsL <= 0f || tsL > tMax * dL) continue;
            }

            float invDet = 1f / dL;
            float t = tsL * invDet;
            float b0 = buf[lane] * invDet, b1 = buf[8 + lane] * invDet, b2 = buf[16 + lane] * invDet;
            if (!PassTriAlpha(blk, lanes + lane, lane, b0, b1, b2, t, in ray))
                continue;

            tMax = t;
            bestTi = new TriangleIntersection(b0, b1, b2, t);
            bestLane = lane;
            hitAny = true;
        }
        return hitAny;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private bool IntersectTri8AlphaAny(Tri8Verts* blk, Tri8AlphaLane* lanes, int count, in Ray ray, in RayTriPrecomp rp,
                                       float tMax)
    {
        uint validMask = (1u << count) - 1u;
        int offX = rp.Kx << 3, offY = rp.Ky << 3, offZ = rp.Kz << 3;
        float* p0Base = blk->P0X, p1Base = blk->P1X, p2Base = blk->P2X;

        Vector256<float> p0tx = Avx.Subtract(Avx.LoadVector256(p0Base + offX), rp.VOx);
        Vector256<float> p0ty = Avx.Subtract(Avx.LoadVector256(p0Base + offY), rp.VOy);
        Vector256<float> p0tz = Avx.Subtract(Avx.LoadVector256(p0Base + offZ), rp.VOz);
        Vector256<float> p1tx = Avx.Subtract(Avx.LoadVector256(p1Base + offX), rp.VOx);
        Vector256<float> p1ty = Avx.Subtract(Avx.LoadVector256(p1Base + offY), rp.VOy);
        Vector256<float> p1tz = Avx.Subtract(Avx.LoadVector256(p1Base + offZ), rp.VOz);
        Vector256<float> p2tx = Avx.Subtract(Avx.LoadVector256(p2Base + offX), rp.VOx);
        Vector256<float> p2ty = Avx.Subtract(Avx.LoadVector256(p2Base + offY), rp.VOy);
        Vector256<float> p2tz = Avx.Subtract(Avx.LoadVector256(p2Base + offZ), rp.VOz);

        p0tx = Avx.Add(p0tx, Avx.Multiply(rp.VSx, p0tz));
        p0ty = Avx.Add(p0ty, Avx.Multiply(rp.VSy, p0tz));
        p1tx = Avx.Add(p1tx, Avx.Multiply(rp.VSx, p1tz));
        p1ty = Avx.Add(p1ty, Avx.Multiply(rp.VSy, p1tz));
        p2tx = Avx.Add(p2tx, Avx.Multiply(rp.VSx, p2tz));
        p2ty = Avx.Add(p2ty, Avx.Multiply(rp.VSy, p2tz));

        Vector256<float> e0 = DiffOfProd8(p1tx, p2ty, p1ty, p2tx);
        Vector256<float> e1 = DiffOfProd8(p2tx, p0ty, p2ty, p0tx);
        Vector256<float> e2 = DiffOfProd8(p0tx, p1ty, p0ty, p1tx);

        Vector256<float> zeroEdge = Avx.Or(
            Avx.Compare(e0, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
            Avx.Or(Avx.Compare(e1, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
                   Avx.Compare(e2, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling)));
        uint fbMask = (uint)Avx.MoveMask(zeroEdge) & validMask;
        if (fbMask != 0)
        {
            validMask &= ~fbMask;
            if (IntersectTri8AlphaAnyFallback(blk, lanes, fbMask, in ray, tMax))
                return true;
            if (validMask == 0)
                return false;
        }

        Vector256<float> diffSign = Avx.AndNot(zeroEdge, Avx.Or(Avx.Xor(e0, e1), Avx.Xor(e1, e2)));
        uint candMask = (~(uint)Avx.MoveMask(diffSign)) & validMask;
        if (candMask == 0)
            return false;

        Vector256<float> det = Avx.Add(Avx.Add(e0, e1), e2);

        p0tz = Avx.Multiply(p0tz, rp.VSz);
        p1tz = Avx.Multiply(p1tz, rp.VSz);
        p2tz = Avx.Multiply(p2tz, rp.VSz);
        Vector256<float> tScaled = Fma.MultiplyAdd(e2, p2tz, Fma.MultiplyAdd(e1, p1tz, Avx.Multiply(e0, p0tz)));

        Vector256<float> signBit = Vector256.Create(-0.0f);
        Vector256<float> detSign = Avx.And(det, signBit);
        Vector256<float> tScaledS = Avx.Xor(tScaled, detSign);
        Vector256<float> tMaxDetS = Avx.Xor(Avx.Multiply(Vector256.Create(tMax), det), detSign);
        Vector256<float> okT = Avx.And(
            Avx.Compare(tScaledS, rp.VZero, FloatComparisonMode.OrderedGreaterThanNonSignaling),
            Avx.Compare(tScaledS, tMaxDetS, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling));
        candMask &= (uint)Avx.MoveMask(okT);
        if (candMask == 0)
            return false;

        Vector256<float> vg2 = Vector256.Create(Gamma(2));
        Vector256<float> vg3 = Vector256.Create(Gamma(3));
        Vector256<float> vg5 = Vector256.Create(Gamma(5));
        Vector256<float> maxZt = Avx.Max(Avx.AndNot(signBit, p0tz),
                                 Avx.Max(Avx.AndNot(signBit, p1tz), Avx.AndNot(signBit, p2tz)));
        Vector256<float> deltaZ = Avx.Multiply(vg3, maxZt);
        Vector256<float> maxXt = Avx.Max(Avx.AndNot(signBit, p0tx),
                                 Avx.Max(Avx.AndNot(signBit, p1tx), Avx.AndNot(signBit, p2tx)));
        Vector256<float> maxYt = Avx.Max(Avx.AndNot(signBit, p0ty),
                                 Avx.Max(Avx.AndNot(signBit, p1ty), Avx.AndNot(signBit, p2ty)));
        Vector256<float> deltaX = Avx.Multiply(vg5, Avx.Add(maxXt, maxZt));
        Vector256<float> deltaY = Avx.Multiply(vg5, Avx.Add(maxYt, maxZt));
        Vector256<float> deltaE = Avx.Multiply(Vector256.Create(2f),
            Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg2, maxXt), maxYt),
                            Avx.Multiply(deltaY, maxXt)),
                    Avx.Multiply(deltaX, maxYt)));
        Vector256<float> maxE = Avx.Max(Avx.AndNot(signBit, e0),
                                Avx.Max(Avx.AndNot(signBit, e1), Avx.AndNot(signBit, e2)));
        Vector256<float> invDetV = Avx.Divide(Vector256.Create(1f), det);
        Vector256<float> tV = Avx.Multiply(tScaled, invDetV);
        Vector256<float> deltaT = Avx.Multiply(
            Avx.Multiply(Vector256.Create(3f),
                Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg3, maxE), maxZt),
                                Avx.Multiply(deltaE, maxZt)),
                        Avx.Multiply(deltaZ, maxE))),
            Avx.AndNot(signBit, invDetV));
        candMask &= (uint)Avx.MoveMask(Avx.Compare(tV, deltaT, FloatComparisonMode.OrderedGreaterThanNonSignaling));
        if (candMask == 0)
            return false;

        float* buf = stackalloc float[4 * 8];
        Avx.Store(buf, Avx.Multiply(e0, invDetV));
        Avx.Store(buf + 8, Avx.Multiply(e1, invDetV));
        Avx.Store(buf + 16, Avx.Multiply(e2, invDetV));
        Avx.Store(buf + 24, tV);

        while (candMask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(candMask);
            candMask &= candMask - 1;
            if (PassTriAlpha(blk, lanes + lane, lane, buf[lane], buf[8 + lane], buf[16 + lane], buf[24 + lane], in ray))
                return true;
        }
        return false;
    }

    // ---- 64B Single-Cache-Line SoA HotCurve SIMD Iterative Subdivision Intersection ----

    [StructLayout(LayoutKind.Sequential, Size = 64)]
    private struct CurveStackItem
    {
        public Vector128<float> Vx, Vy, Vz;
        public float S0, S1;
        public int Depth;
        private int _pad;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float HMin4(Vector128<float> v)
    {
        Vector128<float> m = Sse.Min(v, Sse.MoveHighToLow(v, v));
        return Sse.MinScalar(m, Sse.Shuffle(m, m, 0x55)).ToScalar();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float HMax4(Vector128<float> v)
    {
        Vector128<float> m = Sse.Max(v, Sse.MoveHighToLow(v, v));
        return Sse.MaxScalar(m, Sse.Shuffle(m, m, 0x55)).ToScalar();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<float> SecondDiffAbs2(Vector128<float> v, Vector128<float> vNegTwo, Vector128<float> vSignMask)
    {
        Vector128<float> s1 = Sse.Shuffle(v, v, 0xF9); // [v1, v2, v3, v3]
        Vector128<float> s2 = Sse.Shuffle(v, v, 0xFE); // [v2, v3, v3, v3]
        Vector128<float> dd = Fma.MultiplyAdd(vNegTwo, s1, Sse.Add(v, s2));
        return Sse.AndNot(vSignMask, dd);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void SubdivideBezier4(Vector128<float> v, Vector128<float> vHalf,
                                         out Vector128<float> left, out Vector128<float> right)
    {
        Vector128<float> q = Sse.Multiply(Sse.Add(v, Sse.Shuffle(v, v, 0xF9)), vHalf); // [p01, p12, p23, p3]
        Vector128<float> r = Sse.Multiply(Sse.Add(q, Sse.Shuffle(q, q, 0xF9)), vHalf); // [p012, p123, ..., p3]
        Vector128<float> m = Sse.Multiply(Sse.Add(r, Sse.Shuffle(r, r, 0x55)), vHalf); // [pMid, ...]
        Vector128<float> l01 = Sse.UnpackLow(v, q);                                    // [p0, p01, p1, p12]
        Vector128<float> l23 = Sse.UnpackLow(r, m);                                    // [p012, pMid, p123, ...]
        left = Sse.Shuffle(l01, l23, 0x44);                                            // [p0, p01, p012, pMid]
        right = Sse.Shuffle(l23, q, 0xE9);                                             // [pMid, p123, p23, p3]
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool OverlapsCurveRaySimd(Vector128<float> vx, Vector128<float> vy, Vector128<float> vz,
                                             float hw, float zm)
    {
        Vector128<float> vHw = Vector128.Create(hw);
        Vector128<float> vNegHw = Vector128.Create(-hw);
        if (Sse.MoveMask(Sse.CompareGreaterThan(vy, vHw)) == 0xF) return false;
        if (Sse.MoveMask(Sse.CompareLessThan(vy, vNegHw)) == 0xF) return false;
        if (Sse.MoveMask(Sse.CompareGreaterThan(vx, vHw)) == 0xF) return false;
        if (Sse.MoveMask(Sse.CompareLessThan(vx, vNegHw)) == 0xF) return false;
        if (Sse.MoveMask(Sse.CompareGreaterThan(vz, Vector128.Create(zm + hw))) == 0xF) return false;
        return Sse.MoveMask(Sse.CompareLessThan(vz, vNegHw)) != 0xF;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectHotCurveClosest(HotCurve* hc, in CurveRayPrecomp cp,
                                                 ref float tMax, ref HotCurveHit bestHit)
    {
        float w0 = hc->W0, w1 = hc->W1;
        float hw0 = (w0 > w1 ? w0 : w1) * 0.5f;
        float zMax = cp.RayLen * tMax;

        // 3 SIMD loads + 3 SIMD subtracts translate all 4 control points relative to ray.o
        Vector128<float> vx = Sse.Subtract(Vector128.Load(&hc->X0), cp.VOx);
        Vector128<float> vy = Sse.Subtract(Vector128.Load(&hc->Y0), cp.VOy);
        Vector128<float> vz = Sse.Subtract(Vector128.Load(&hc->Z0), cp.VOz);

        // Chord direction cd = p3 - p0, narrow-axis normal dyRaw = rayEz × cd
        float cdx = hc->X3 - hc->X0;
        float cdy = hc->Y3 - hc->Y0;
        float cdz = hc->Z3 - hc->Z0;
        float dyX = MathF.FusedMultiplyAdd(cp.EzY, cdz, -(cp.EzZ * cdy));
        float dyY = MathF.FusedMultiplyAdd(cp.EzZ, cdx, -(cp.EzX * cdz));
        float dyZ = MathF.FusedMultiplyAdd(cp.EzX, cdy, -(cp.EzY * cdx));
        float dyLen2 = dyX * dyX + dyY * dyY + dyZ * dyZ;
        float hwSq = (hw0 * hw0) * dyLen2;

        Vector128<float> cpX, cpY, cpZ;
        Vector3f ex, ey;
        if (dyLen2 > 1e-16f && (hwSq > 0f || hw0 == 0f))
        {
            // 1. Zero-sqrt narrow-axis Y rejection FIRST (rejects ~85% of hair misses!)
            Vector128<float> vyRaw = Fma.MultiplyAdd(Vector128.Create(dyZ), vz,
                                     Fma.MultiplyAdd(Vector128.Create(dyY), vy,
                                     Sse.Multiply(Vector128.Create(dyX), vx)));
            int ySigns = Sse.MoveMask(vyRaw);
            if (ySigns == 0)
            {
                float yMinR = HMin4(vyRaw);
                if (yMinR * yMinR > hwSq) return false;
            }
            else if (ySigns == 0xF)
            {
                float yMaxR = HMax4(vyRaw);
                if (yMaxR * yMaxR > hwSq) return false;
            }

            // 2. Zero-sqrt Z rejection
            cpZ = Fma.MultiplyAdd(cp.VEzZ, vz,
                  Fma.MultiplyAdd(cp.VEzY, vy,
                  Sse.Multiply(cp.VEzX, vx)));
            if (Sse.MoveMask(Sse.CompareGreaterThan(cpZ, Vector128.Create(zMax + hw0))) == 0xF) return false;
            if (Sse.MoveMask(Sse.CompareLessThan(cpZ, Vector128.Create(-hw0))) == 0xF) return false;

            // 3. Zero-sqrt X rejection BEFORE Sqrt: ||dyRaw × rayEz|| == ||dyRaw|| since dyRaw ⊥ rayEz and |rayEz| == 1!
            float exX = MathF.FusedMultiplyAdd(dyY, cp.EzZ, -(dyZ * cp.EzY));
            float exY = MathF.FusedMultiplyAdd(dyZ, cp.EzX, -(dyX * cp.EzZ));
            float exZ = MathF.FusedMultiplyAdd(dyX, cp.EzY, -(dyY * cp.EzX));
            Vector128<float> vxRaw = Fma.MultiplyAdd(Vector128.Create(exZ), vz,
                                     Fma.MultiplyAdd(Vector128.Create(exY), vy,
                                     Sse.Multiply(Vector128.Create(exX), vx)));
            int xSigns = Sse.MoveMask(vxRaw);
            if (xSigns == 0)
            {
                float xMinR = HMin4(vxRaw);
                if (xMinR * xMinR > hwSq) return false;
            }
            else if (xSigns == 0xF)
            {
                float xMaxR = HMax4(vxRaw);
                if (xMaxR * xMaxR > hwSq) return false;
            }

            // All 3 axes overlap: compute single reciprocal sqrt and finish ray-space projection
            float invDyLen = 1f / MathF.Sqrt(dyLen2);
            Vector128<float> vInv = Vector128.Create(invDyLen);
            cpX = Sse.Multiply(vxRaw, vInv);
            cpY = Sse.Multiply(vyRaw, vInv);
            ex = new Vector3f(exX * invDyLen, exY * invDyLen, exZ * invDyLen);
            ey = new Vector3f(dyX * invDyLen, dyY * invDyLen, dyZ * invDyLen);
        }
        else
        {
            cpZ = Fma.MultiplyAdd(cp.VEzZ, vz,
                  Fma.MultiplyAdd(cp.VEzY, vy,
                  Sse.Multiply(cp.VEzX, vx)));
            if (Sse.MoveMask(Sse.CompareGreaterThan(cpZ, Vector128.Create(zMax + hw0))) == 0xF) return false;
            if (Sse.MoveMask(Sse.CompareLessThan(cpZ, Vector128.Create(-hw0))) == 0xF) return false;

            if (dyLen2 > 0f)
            {
                float invDyLen = 1f / MathF.Sqrt(dyLen2);
                ey = new Vector3f(dyX * invDyLen, dyY * invDyLen, dyZ * invDyLen);
                ex = new Vector3f(
                    MathF.FusedMultiplyAdd(ey.y, cp.EzZ, -(ey.z * cp.EzY)),
                    MathF.FusedMultiplyAdd(ey.z, cp.EzX, -(ey.x * cp.EzZ)),
                    MathF.FusedMultiplyAdd(ey.x, cp.EzY, -(ey.y * cp.EzX)));
            }
            else
            {
                Vector3f ez = new(cp.EzX, cp.EzY, cp.EzZ);
                CoordinateSystem(ez, out Vector3f dx, out ey);
                ex = Cross(dx, ez);
                ey = Cross(ez, ex);
            }
            cpX = Fma.MultiplyAdd(Vector128.Create(ex.z), vz,
                  Fma.MultiplyAdd(Vector128.Create(ex.y), vy,
                  Sse.Multiply(Vector128.Create(ex.x), vx)));
            cpY = Fma.MultiplyAdd(Vector128.Create(ey.z), vz,
                  Fma.MultiplyAdd(Vector128.Create(ey.y), vy,
                  Sse.Multiply(Vector128.Create(ey.x), vx)));
            if (!OverlapsCurveRaySimd(cpX, cpY, cpZ, hw0, zMax))
                return false;
        }

        // SIMD flatness estimation L0
        Vector128<float> vNegTwo = Vector128.Create(-2f);
        Vector128<float> vSignMask = Vector128.Create(-0.0f);
        Vector128<float> vAbsDD = Sse.Max(SecondDiffAbs2(cpX, vNegTwo, vSignMask),
                                  Sse.Max(SecondDiffAbs2(cpY, vNegTwo, vSignMask),
                                          SecondDiffAbs2(cpZ, vNegTwo, vSignMask)));
        float L0 = MathF.Max(vAbsDD.ToScalar(), Sse.Shuffle(vAbsDD, vAbsDD, 0x55).ToScalar());

        int maxDepth = 0;
        if (L0 > 0f && hc->MaxWidthEps > 0f)
        {
            int r0 = Log2Int(1.41421356237f * 6f * L0 / (8f * hc->MaxWidthEps)) >> 1;
            maxDepth = Math.Clamp(r0, 0, 10);
        }

        CurveStackItem* stack = stackalloc CurveStackItem[16];
        stack[0] = new CurveStackItem { Vx = cpX, Vy = cpY, Vz = cpZ, S0 = 0f, S1 = 1f, Depth = maxDepth };
        int sp = 1;

        Vector128<float> vHalf = Vector128.Create(0.5f);
        bool hitAny = false;

        while (sp > 0)
        {
            CurveStackItem cur = stack[--sp];
            if (cur.Depth > 0)
            {
                SubdivideBezier4(cur.Vx, vHalf, out Vector128<float> lx, out Vector128<float> rx);
                SubdivideBezier4(cur.Vy, vHalf, out Vector128<float> ly, out Vector128<float> ry);
                SubdivideBezier4(cur.Vz, vHalf, out Vector128<float> lz, out Vector128<float> rz);

                float sMid = 0.5f * (cur.S0 + cur.S1);
                float wa = Lerp(cur.S0, w0, w1), wm = Lerp(sMid, w0, w1), wb = Lerp(cur.S1, w0, w1);
                float hwa = 0.5f * (wa > wm ? wa : wm);
                float hwb = 0.5f * (wm > wb ? wm : wb);

                bool ok0 = OverlapsCurveRaySimd(lx, ly, lz, hwa, zMax);
                bool ok1 = OverlapsCurveRaySimd(rx, ry, rz, hwb, zMax);
                if (!ok0 && !ok1)
                    continue;
                int nextD = cur.Depth - 1;
                if (ok0 && ok1)
                {
                    if (HMin4(lz) > HMin4(rz))
                    {
                        stack[sp++] = new CurveStackItem { Vx = lx, Vy = ly, Vz = lz, S0 = cur.S0, S1 = sMid, Depth = nextD };
                        stack[sp++] = new CurveStackItem { Vx = rx, Vy = ry, Vz = rz, S0 = sMid, S1 = cur.S1, Depth = nextD };
                    }
                    else
                    {
                        stack[sp++] = new CurveStackItem { Vx = rx, Vy = ry, Vz = rz, S0 = sMid, S1 = cur.S1, Depth = nextD };
                        stack[sp++] = new CurveStackItem { Vx = lx, Vy = ly, Vz = lz, S0 = cur.S0, S1 = sMid, Depth = nextD };
                    }
                }
                else if (ok0)
                {
                    stack[sp++] = new CurveStackItem { Vx = lx, Vy = ly, Vz = lz, S0 = cur.S0, S1 = sMid, Depth = nextD };
                }
                else
                {
                    stack[sp++] = new CurveStackItem { Vx = rx, Vy = ry, Vz = rz, S0 = sMid, S1 = cur.S1, Depth = nextD };
                }
                continue;
            }

            float x0 = cur.Vx.GetElement(0), x1 = cur.Vx.GetElement(1), x2 = cur.Vx.GetElement(2), x3 = cur.Vx.GetElement(3);
            float y0 = cur.Vy.GetElement(0), y1 = cur.Vy.GetElement(1), y2 = cur.Vy.GetElement(2), y3 = cur.Vy.GetElement(3);

            float edge = (y1 - y0) * -y0 + x0 * (x0 - x1);
            if (edge < 0f) continue;
            edge = (y2 - y3) * -y3 + x3 * (x3 - x2);
            if (edge < 0f) continue;

            float segDx = x3 - x0;
            float segDy = y3 - y0;
            float denom = segDx * segDx + segDy * segDy;
            if (denom == 0f) continue;
            float w = (-x0 * segDx - y0 * segDy) / denom;

            float s = Math.Clamp(Lerp(w, cur.S0, cur.S1), cur.S0, cur.S1);
            float hitWidth = Lerp(s, w0, w1);

            float wc = Math.Clamp(w, 0f, 1f);
            float iw = 1f - wc;
            float qx0 = iw * x0 + wc * x1, qx1 = iw * x1 + wc * x2, qx2 = iw * x2 + wc * x3;
            float rx0 = iw * qx0 + wc * qx1, rx1 = iw * qx1 + wc * qx2;
            float pcx = iw * rx0 + wc * rx1;

            float qy0 = iw * y0 + wc * y1, qy1 = iw * y1 + wc * y2, qy2 = iw * y2 + wc * y3;
            float ry0 = iw * qy0 + wc * qy1, ry1 = iw * qy1 + wc * qy2;
            float pcy = iw * ry0 + wc * ry1;

            float ptCurveDist2 = pcx * pcx + pcy * pcy;
            if (ptCurveDist2 > hitWidth * hitWidth * 0.25f) continue;

            // Evaluate Z only after passing radial distance test
            float z0 = cur.Vz.GetElement(0), z1 = cur.Vz.GetElement(1), z2 = cur.Vz.GetElement(2), z3 = cur.Vz.GetElement(3);
            float qz0 = iw * z0 + wc * z1, qz1 = iw * z1 + wc * z2, qz2 = iw * z2 + wc * z3;
            float rz0 = iw * qz0 + wc * qz1, rz1 = iw * qz1 + wc * qz2;
            float pcz = iw * rz0 + wc * rz1;
            if (pcz < 0f || pcz > zMax) continue;

            float tHit = pcz * cp.InvRayLen;
            if (tHit >= tMax) continue;

            tMax = tHit;
            zMax = pcz;
            Vector3f dpcdw = new(3f * (rx1 - rx0), 3f * (ry1 - ry0), 3f * (rz1 - rz0));
            if (LengthSquared(dpcdw) == 0f)
                dpcdw = new Vector3f(x3 - x0, y3 - y0, z3 - z0);

            bestHit.MetaIdx = hc->MetaIdx;
            bestHit.THit = tHit;
            bestHit.SegS = s;
            bestHit.HitWidth = hitWidth;
            bestHit.PtCurveDist2 = ptCurveDist2;
            bestHit.Pc = new Point3f(pcx, pcy, pcz);
            bestHit.Dpcdw = dpcdw;
            bestHit.Ex = ex;
            bestHit.Ey = ey;
            bestHit.Ez = new Vector3f(cp.EzX, cp.EzY, cp.EzZ);
            hitAny = true;
        }
        return hitAny;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining | MethodImplOptions.AggressiveOptimization)]
    private static bool IntersectHotCurveAny(HotCurve* hc, in CurveRayPrecomp cp, float zMax)
    {
        float w0 = hc->W0, w1 = hc->W1;
        float hw0 = (w0 > w1 ? w0 : w1) * 0.5f;

        Vector128<float> vx = Sse.Subtract(Vector128.Load(&hc->X0), cp.VOx);
        Vector128<float> vy = Sse.Subtract(Vector128.Load(&hc->Y0), cp.VOy);
        Vector128<float> vz = Sse.Subtract(Vector128.Load(&hc->Z0), cp.VOz);

        float cdx = hc->X3 - hc->X0;
        float cdy = hc->Y3 - hc->Y0;
        float cdz = hc->Z3 - hc->Z0;
        float dyX = MathF.FusedMultiplyAdd(cp.EzY, cdz, -(cp.EzZ * cdy));
        float dyY = MathF.FusedMultiplyAdd(cp.EzZ, cdx, -(cp.EzX * cdz));
        float dyZ = MathF.FusedMultiplyAdd(cp.EzX, cdy, -(cp.EzY * cdx));
        float dyLen2 = dyX * dyX + dyY * dyY + dyZ * dyZ;
        float hwSq = (hw0 * hw0) * dyLen2;

        Vector128<float> cpX, cpY, cpZ;
        if (dyLen2 > 1e-16f && (hwSq > 0f || hw0 == 0f))
        {
            Vector128<float> vyRaw = Fma.MultiplyAdd(Vector128.Create(dyZ), vz,
                                     Fma.MultiplyAdd(Vector128.Create(dyY), vy,
                                     Sse.Multiply(Vector128.Create(dyX), vx)));
            int ySigns = Sse.MoveMask(vyRaw);
            if (ySigns == 0)
            {
                float yMinR = HMin4(vyRaw);
                if (yMinR * yMinR > hwSq) return false;
            }
            else if (ySigns == 0xF)
            {
                float yMaxR = HMax4(vyRaw);
                if (yMaxR * yMaxR > hwSq) return false;
            }

            cpZ = Fma.MultiplyAdd(cp.VEzZ, vz,
                  Fma.MultiplyAdd(cp.VEzY, vy,
                  Sse.Multiply(cp.VEzX, vx)));
            if (Sse.MoveMask(Sse.CompareGreaterThan(cpZ, Vector128.Create(zMax + hw0))) == 0xF) return false;
            if (Sse.MoveMask(Sse.CompareLessThan(cpZ, Vector128.Create(-hw0))) == 0xF) return false;

            float exX = MathF.FusedMultiplyAdd(dyY, cp.EzZ, -(dyZ * cp.EzY));
            float exY = MathF.FusedMultiplyAdd(dyZ, cp.EzX, -(dyX * cp.EzZ));
            float exZ = MathF.FusedMultiplyAdd(dyX, cp.EzY, -(dyY * cp.EzX));
            Vector128<float> vxRaw = Fma.MultiplyAdd(Vector128.Create(exZ), vz,
                                     Fma.MultiplyAdd(Vector128.Create(exY), vy,
                                     Sse.Multiply(Vector128.Create(exX), vx)));
            int xSigns = Sse.MoveMask(vxRaw);
            if (xSigns == 0)
            {
                float xMinR = HMin4(vxRaw);
                if (xMinR * xMinR > hwSq) return false;
            }
            else if (xSigns == 0xF)
            {
                float xMaxR = HMax4(vxRaw);
                if (xMaxR * xMaxR > hwSq) return false;
            }

            Vector128<float> vInv = Vector128.Create(1f / MathF.Sqrt(dyLen2));
            cpX = Sse.Multiply(vxRaw, vInv);
            cpY = Sse.Multiply(vyRaw, vInv);
        }
        else
        {
            cpZ = Fma.MultiplyAdd(cp.VEzZ, vz,
                  Fma.MultiplyAdd(cp.VEzY, vy,
                  Sse.Multiply(cp.VEzX, vx)));
            if (Sse.MoveMask(Sse.CompareGreaterThan(cpZ, Vector128.Create(zMax + hw0))) == 0xF) return false;
            if (Sse.MoveMask(Sse.CompareLessThan(cpZ, Vector128.Create(-hw0))) == 0xF) return false;

            Vector3f ex, ey;
            if (dyLen2 > 0f)
            {
                float invDyLen = 1f / MathF.Sqrt(dyLen2);
                ey = new Vector3f(dyX * invDyLen, dyY * invDyLen, dyZ * invDyLen);
                ex = new Vector3f(
                    MathF.FusedMultiplyAdd(ey.y, cp.EzZ, -(ey.z * cp.EzY)),
                    MathF.FusedMultiplyAdd(ey.z, cp.EzX, -(ey.x * cp.EzZ)),
                    MathF.FusedMultiplyAdd(ey.x, cp.EzY, -(ey.y * cp.EzX)));
            }
            else
            {
                Vector3f ez = new(cp.EzX, cp.EzY, cp.EzZ);
                CoordinateSystem(ez, out Vector3f dx, out ey);
                ex = Cross(dx, ez);
                ey = Cross(ez, ex);
            }
            cpX = Fma.MultiplyAdd(Vector128.Create(ex.z), vz,
                  Fma.MultiplyAdd(Vector128.Create(ex.y), vy,
                  Sse.Multiply(Vector128.Create(ex.x), vx)));
            cpY = Fma.MultiplyAdd(Vector128.Create(ey.z), vz,
                  Fma.MultiplyAdd(Vector128.Create(ey.y), vy,
                  Sse.Multiply(Vector128.Create(ey.x), vx)));
            if (!OverlapsCurveRaySimd(cpX, cpY, cpZ, hw0, zMax))
                return false;
        }

        Vector128<float> vNegTwo = Vector128.Create(-2f);
        Vector128<float> vSignMask = Vector128.Create(-0.0f);
        Vector128<float> vAbsDD = Sse.Max(SecondDiffAbs2(cpX, vNegTwo, vSignMask),
                                  Sse.Max(SecondDiffAbs2(cpY, vNegTwo, vSignMask),
                                          SecondDiffAbs2(cpZ, vNegTwo, vSignMask)));
        float L0 = MathF.Max(vAbsDD.ToScalar(), Sse.Shuffle(vAbsDD, vAbsDD, 0x55).ToScalar());

        int maxDepth = 0;
        if (L0 > 0f && hc->MaxWidthEps > 0f)
        {
            int r0 = Log2Int(1.41421356237f * 6f * L0 / (8f * hc->MaxWidthEps)) >> 1;
            maxDepth = Math.Clamp(r0, 0, 10);
        }

        CurveStackItem* stack = stackalloc CurveStackItem[16];
        stack[0] = new CurveStackItem { Vx = cpX, Vy = cpY, Vz = cpZ, S0 = 0f, S1 = 1f, Depth = maxDepth };
        int sp = 1;
        Vector128<float> vHalf = Vector128.Create(0.5f);

        while (sp > 0)
        {
            CurveStackItem cur = stack[--sp];
            if (cur.Depth > 0)
            {
                SubdivideBezier4(cur.Vx, vHalf, out Vector128<float> lx, out Vector128<float> rx);
                SubdivideBezier4(cur.Vy, vHalf, out Vector128<float> ly, out Vector128<float> ry);
                SubdivideBezier4(cur.Vz, vHalf, out Vector128<float> lz, out Vector128<float> rz);

                float sMid = 0.5f * (cur.S0 + cur.S1);
                float wa = Lerp(cur.S0, w0, w1), wm = Lerp(sMid, w0, w1), wb = Lerp(cur.S1, w0, w1);
                float hwa = 0.5f * (wa > wm ? wa : wm);
                float hwb = 0.5f * (wm > wb ? wm : wb);

                bool ok0 = OverlapsCurveRaySimd(lx, ly, lz, hwa, zMax);
                bool ok1 = OverlapsCurveRaySimd(rx, ry, rz, hwb, zMax);
                if (!ok0 && !ok1)
                    continue;
                int nextD = cur.Depth - 1;
                if (ok0 && ok1)
                {
                    if (HMin4(lz) > HMin4(rz))
                    {
                        stack[sp++] = new CurveStackItem { Vx = lx, Vy = ly, Vz = lz, S0 = cur.S0, S1 = sMid, Depth = nextD };
                        stack[sp++] = new CurveStackItem { Vx = rx, Vy = ry, Vz = rz, S0 = sMid, S1 = cur.S1, Depth = nextD };
                    }
                    else
                    {
                        stack[sp++] = new CurveStackItem { Vx = rx, Vy = ry, Vz = rz, S0 = sMid, S1 = cur.S1, Depth = nextD };
                        stack[sp++] = new CurveStackItem { Vx = lx, Vy = ly, Vz = lz, S0 = cur.S0, S1 = sMid, Depth = nextD };
                    }
                }
                else if (ok0)
                {
                    stack[sp++] = new CurveStackItem { Vx = lx, Vy = ly, Vz = lz, S0 = cur.S0, S1 = sMid, Depth = nextD };
                }
                else
                {
                    stack[sp++] = new CurveStackItem { Vx = rx, Vy = ry, Vz = rz, S0 = sMid, S1 = cur.S1, Depth = nextD };
                }
                continue;
            }

            float x0 = cur.Vx.GetElement(0), x1 = cur.Vx.GetElement(1), x2 = cur.Vx.GetElement(2), x3 = cur.Vx.GetElement(3);
            float y0 = cur.Vy.GetElement(0), y1 = cur.Vy.GetElement(1), y2 = cur.Vy.GetElement(2), y3 = cur.Vy.GetElement(3);

            float edge = (y1 - y0) * -y0 + x0 * (x0 - x1);
            if (edge < 0f) continue;
            edge = (y2 - y3) * -y3 + x3 * (x3 - x2);
            if (edge < 0f) continue;

            float segDx = x3 - x0;
            float segDy = y3 - y0;
            float denom = segDx * segDx + segDy * segDy;
            if (denom == 0f) continue;
            float w = (-x0 * segDx - y0 * segDy) / denom;

            float s = Math.Clamp(Lerp(w, cur.S0, cur.S1), cur.S0, cur.S1);
            float hitWidth = Lerp(s, w0, w1);

            float wc = Math.Clamp(w, 0f, 1f);
            float iw = 1f - wc;
            float qx0 = iw * x0 + wc * x1, qx1 = iw * x1 + wc * x2, qx2 = iw * x2 + wc * x3;
            float rx0 = iw * qx0 + wc * qx1, rx1 = iw * qx1 + wc * qx2;
            float pcx = iw * rx0 + wc * rx1;

            float qy0 = iw * y0 + wc * y1, qy1 = iw * y1 + wc * y2, qy2 = iw * y2 + wc * y3;
            float ry0 = iw * qy0 + wc * qy1, ry1 = iw * qy1 + wc * qy2;
            float pcy = iw * ry0 + wc * ry1;

            if (pcx * pcx + pcy * pcy > hitWidth * hitWidth * 0.25f) continue;

            float z0 = cur.Vz.GetElement(0), z1 = cur.Vz.GetElement(1), z2 = cur.Vz.GetElement(2), z3 = cur.Vz.GetElement(3);
            float qz0 = iw * z0 + wc * z1, qz1 = iw * z1 + wc * z2, qz2 = iw * z2 + wc * z3;
            float rz0 = iw * qz0 + wc * qz1, rz1 = iw * qz1 + wc * qz2;
            float pcz = iw * rz0 + wc * rz1;
            if (pcz < 0f || pcz > zMax) continue;

            return true;
        }
        return false;
    }

    // ---- Main Closest-Hit Entry Points (Zero-Copy TryIntersect + Unmanaged RawHit) ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public bool TryIntersect(in Ray ray, float tMax, out ShapeIntersection si)
    {
        if (nNodes == 0 || !(tMax > 0f))
        {
            si = default;
            return false;
        }
        Unsafe.SkipInit(out RawHit hit);
        Unsafe.SkipInit(out si);
        if (!IntersectRaw(in ray, tMax, ref hit, ref si))
        {
            si = default;
            return false;
        }
        if (hit.InstIndex < 0)
        {
            if (hit.HitKind != HIT_GENERIC)
                MaterializeHit(in hit, ray.time, ray.medium, out si);
        }
        else
        {
            MaterializeInstanceHit(in hit, ray.time, ray.medium, ref si);
        }
        return true;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private void MaterializeInstanceHit(in RawHit hit, float rayTime, Medium? rayMedium, ref ShapeIntersection si)
    {
        ref readonly HotInstanceEntry inst = ref instances[hit.InstIndex];
        if (hit.HitKind != HIT_GENERIC)
            inst.ChildTree.MaterializeHit(in hit, rayTime, rayMedium, out si);
        si.intr = inst.RenderFromPrimitive.Apply(si.intr);
        CHECK_GE(Dot(si.intr.n, si.intr.shading.n), 0f);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static void MaterializeNestedInstanceHit(in HotInstanceEntry inst, float rayTime, Medium? rayMedium,
                                                     ref RawHit outHit, ref ShapeIntersection outGenericSi)
    {
        ref readonly HotInstanceEntry innerInst = ref inst.ChildTree.instances[outHit.InstIndex];
        if (outHit.HitKind != HIT_GENERIC)
            innerInst.ChildTree.MaterializeHit(in outHit, rayTime, rayMedium, out outGenericSi);
        outGenericSi.intr = innerInst.RenderFromPrimitive.Apply(outGenericSi.intr);
        CHECK_GE(Dot(outGenericSi.intr.n, outGenericSi.intr.shading.n), 0f);
        outGenericSi.intr = inst.RenderFromPrimitive.Apply(outGenericSi.intr);
        CHECK_GE(Dot(outGenericSi.intr.n, outGenericSi.intr.shading.n), 0f);
    }

    // A one-block alpha prototype has no child ordering to resolve. Use
    // the original watertight packet, fallback lanes and stochastic alpha test.
    [SkipLocalsInit]
    private bool IntersectSmallAlpha(in Ray ray, float tMax, ref RawHit hit)
    {
        RayTriPrecomp rp = MakeRayTriPrecomp(in ray);
        float* scratch = stackalloc float[5 * 8];
        Unsafe.SkipInit(out TriangleIntersection ti);
        int lane = -1;
        bool found = IntersectTri8AlphaClosest(tri8AlphaVerts, tri8AlphaLanes, smallAlphaCount,
                                              in ray, in rp, scratch, ref tMax, ref ti, ref lane);
        GC.KeepAlive(this);
        if (!found)
            return false;
        hit.HitKind = HIT_TRI_ALPHA;
        hit.THit = tMax;
        hit.InstIndex = -1;
        hit.LocalOrigin = ray.o;
        hit.LocalDir = ray.d;
        hit.BestTriTi = ti;
        hit.BestAlphaLaneIdx = lane;
        return true;
    }

    private bool IntersectSmallAlphaP(in Ray ray, float tMax)
    {
        RayTriPrecomp rp = MakeRayTriPrecomp(in ray);
        bool found = IntersectTri8AlphaAny(tri8AlphaVerts, tri8AlphaLanes, smallAlphaCount, in ray, in rp, tMax);
        GC.KeepAlive(this);
        return found;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal bool IntersectRaw(in Ray ray, float tMax, ref RawHit outHit, ref ShapeIntersection outGenericSi)
    {
        if (nNodes == 0 || !(tMax > 0f))
            return false;
        if (smallAlphaCount != 0)
            return IntersectSmallAlpha(in ray, tMax, ref outHit);
        float invX = 1f / ray.d.x, invY = 1f / ray.d.y, invZ = 1f / ray.d.z;
        bool fastSlab = MathF.Abs(invX) < 1e18f && MathF.Abs(invY) < 1e18f && MathF.Abs(invZ) < 1e18f;
        if (rootIsLeafOnly)
        {
            return fastSlab
                ? IntersectRootLeafOnly<FastSlab>(in ray, tMax, invX, invY, invZ, ref outHit, ref outGenericSi)
                : IntersectRootLeafOnly<SlowSlab>(in ray, tMax, invX, invY, invZ, ref outHit, ref outGenericSi);
        }
        if (fastSlab)
            return IntersectRawCore<FastSlab>(in ray, tMax, invX, invY, invZ, ref outHit, ref outGenericSi);
        return IntersectRawCore<SlowSlab>(in ray, tMax, invX, invY, invZ, ref outHit, ref outGenericSi);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private bool IntersectTri8AlphaMultiClosest(int curIdx, in Ray ray, in RayTriPrecomp triPrecomp, float* triScratch,
                                                ref float curTMax, ref TriangleIntersection bestTriTi,
                                                ref long bestAlphaLaneIdx)
    {
        bool hit = false;
        Tri8MultiLeaf ml = tri8AlphaMultiLeaves[curIdx];
        for (int b = 0; b < ml.NumBlocks; ++b)
        {
            int blkIdx = ml.FirstBlock + b;
            int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
            int lane = -1;
            if (IntersectTri8AlphaClosest(tri8AlphaVerts + (nint)blkIdx, tri8AlphaLanes + ((nint)blkIdx << 3),
                                          cnt, in ray, in triPrecomp, triScratch,
                                          ref curTMax, ref bestTriTi, ref lane))
            {
                bestAlphaLaneIdx = ((long)blkIdx << 3) + lane;
                hit = true;
            }
        }
        return hit;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private bool IntersectQuadLeafClosest(int curIdx, byte curType, byte curTag, in Ray ray,
                                          ref float curTMax, ref BilinearIntersection bestBlpIsect, ref int bestQuadIdx)
    {
        bool hit = false;
        int first = curIdx;
        int cnt = curTag == TAG_QUAD_SINGLE ? (curType >> 4) : 0;
        if (cnt == 0)
        {
            HotRangeLeaf rl = hotQuadMultiLeaves[curIdx];
            first = rl.First;
            cnt = rl.Count;
        }
        for (int i = 0; i < cnt; ++i)
        {
            HotQuad* q = hotQuads + (nint)(first + i);
            if (i + 1 < cnt)
                Sse.Prefetch0(q + 1);
            if (BilinearPatch.TryIntersectBilinearPatch(in ray, curTMax, q->P00, q->P10, q->P01, q->P11,
                                                        out BilinearIntersection bi))
            {
                curTMax = bi.t;
                bestBlpIsect = bi;
                bestQuadIdx = first + i;
                hit = true;
            }
        }
        return hit;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private bool IntersectInstanceLeafClosest(int curIdx, byte curType, byte curTag, in Ray ray,
                                              ref float curTMax, ref byte bestHitKind,
                                              ref RawHit outHit, ref ShapeIntersection outGenericSi, ref bool hasInstHit)
    {
        bool hit = false;
        int first = curIdx;
        int cnt = curTag == TAG_INSTANCE_SINGLE ? (curType >> 4) : 0;
        if (cnt == 0)
        {
            HotRangeLeaf rl = hotInstMultiLeaves[curIdx];
            first = rl.First;
            cnt = rl.Count;
        }
        for (int i = 0; i < cnt; ++i)
        {
            int instIdx = hotInstIndices[first + i];
            ref readonly HotInstanceEntry inst = ref instances[instIdx];
            float instTMax = curTMax;
            Ray instRay = inst.RenderFromPrimitive.ApplyInverse(in ray, ref instTMax);
            if (inst.ChildTree.IntersectRaw(in instRay, instTMax, ref outHit, ref outGenericSi))
            {
                CHECK_LT((double)outHit.THit, 1.001 * instTMax);
                curTMax = outHit.THit;
                hit = true;
                if (outHit.InstIndex < 0)
                {
                    outHit.InstIndex = instIdx;
                    hasInstHit = true;
                    bestHitKind = HIT_GENERIC; // sentinel so non-empty
                }
                else
                {
                    MaterializeNestedInstanceHit(in inst, ray.time, ray.medium, ref outHit, ref outGenericSi);
                    hasInstHit = false;
                    bestHitKind = HIT_GENERIC;
                }
            }
        }
        return hit;
    }

    // Stackless closest-hit traversal when the 8-wide root has only leaf children
    // (eliminates the 224-entry traversal stack and interior loop while preserving exact closest-first order & ties).
    [SkipLocalsInit]
    private bool IntersectRootLeafOnly<TSlab>(in Ray ray, float tMax, float invX, float invY, float invZ,
                                              ref RawHit outHit, ref ShapeIntersection outGenericSi)
        where TSlab : struct
    {
        float rayOx = ray.o.x, rayOy = ray.o.y, rayOz = ray.o.z;
        nint qxNear = invX < 0f ? 24 : 0, qxFar = 24 - qxNear;
        nint qyNear = invY < 0f ? 32 : 8, qyFar = 40 - qyNear;
        nint qzNear = invZ < 0f ? 40 : 16, qzFar = 56 - qzNear;

        Vector256<float> vZero = Vector256<float>.Zero;
        Vector256<float> vInf = Vector256.Create(float.PositiveInfinity);
        Vector256<float> vPad = Vector256.Create(1f + 2f * Gamma(3));
        float curTMax = tMax;
        float slabTMax = float.IsPositiveInfinity(tMax) ? float.PositiveInfinity : NextFloatUp(tMax);
        Vector256<float> vSlabTMax = Vector256.Create(slabTMax);

        BVHAggregate.bvhNodesVisited.Add(1);
        MBVH8Node* node = mbvhNodes;
        byte* qBase = node->QMinX;

        Vector256<float> tMinV;
        uint hitMask;
        if (typeof(TSlab) == typeof(FastSlab))
        {
            // Watertight direct reconstruction: (fma(q, scale, orig) - rayO) * invDir
            // avoids cancellation error when rayO is far from node->Origin.
            Vector256<float> vOrgX = Vector256.Create(rayOx);
            Vector256<float> vOrgY = Vector256.Create(rayOy);
            Vector256<float> vOrgZ = Vector256.Create(rayOz);
            Vector256<float> vInvX = Vector256.Create(invX);
            Vector256<float> vInvY = Vector256.Create(invY);
            Vector256<float> vInvZ = Vector256.Create(invZ);
            Vector256<float> vOrigX = Vector256.Create(node->Origin[0]);
            Vector256<float> vSclX = Vector256.Create(node->Scale[0]);
            Vector256<float> vOrigY = Vector256.Create(node->Origin[1]);
            Vector256<float> vSclY = Vector256.Create(node->Scale[1]);
            Vector256<float> vOrigZ = Vector256.Create(node->Origin[2]);
            Vector256<float> vSclZ = Vector256.Create(node->Scale[2]);
            Vector256<float> t0x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxNear), vSclX, vOrigX), vOrgX), vInvX);
            Vector256<float> t1x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxFar), vSclX, vOrigX), vOrgX), vInvX);
            Vector256<float> t0y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyNear), vSclY, vOrigY), vOrgY), vInvY);
            Vector256<float> t1y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyFar), vSclY, vOrigY), vOrgY), vInvY);
            Vector256<float> t0z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzNear), vSclZ, vOrigZ), vOrgZ), vInvZ);
            Vector256<float> t1z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzFar), vSclZ, vOrigZ), vOrgZ), vInvZ);

            tMinV = Avx.Max(t0z, Avx.Max(t0y, Avx.Max(t0x, vZero)));
            Vector256<float> tMaxV = Avx.Multiply(Avx.Min(t1z, Avx.Min(t1y, Avx.Min(t1x, vInf))), vPad);
            Vector256<float> hitV = Avx.And(
                Avx.Compare(tMinV, tMaxV, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling),
                Avx.Compare(tMinV, vSlabTMax, FloatComparisonMode.OrderedLessThanNonSignaling));
            hitMask = (uint)Avx.MoveMask(hitV) & node->ValidMask;
        }
        else
        {
            hitMask = TestNodeSlowSlab(node, qBase, qxNear, qxFar, qyNear, qyFar, qzNear, qzFar,
                                       rayOx, rayOy, rayOz, invX, invY, invZ,
                                       vZero, vInf, vPad, vSlabTMax, out tMinV);
        }

        if (hitMask == 0)
        {
            GC.KeepAlive(this);
            return false;
        }

        Unsafe.SkipInit(out RayTriPrecomp triPrecomp);
        if (hasTri8)
            triPrecomp = MakeRayTriPrecomp(in ray);
        Unsafe.SkipInit(out CurveRayPrecomp curvePrecomp);
        bool curvePrecompReady = false;
        float* triScratch = stackalloc float[5 * 8];

        byte bestHitKind = HIT_NONE;
        Unsafe.SkipInit(out TriangleIntersection bestTriTi);
        int bestTriBlockIdx = -1;
        int bestTriLane = -1;
        long bestAlphaLaneIdx = -1;
        Unsafe.SkipInit(out HotCurveHit bestCurveHit);
        Unsafe.SkipInit(out BilinearIntersection bestBlpIsect);
        int bestQuadIdx = -1;
        Unsafe.SkipInit(out PrimRef bestMixedRef);
        bool hasInstHit = false;

        int i0 = BitOperations.TrailingZeroCount(hitMask);
        hitMask &= hitMask - 1;
        if (hitMask == 0)
        {
            IntersectSingleLeafClosest(node->Child[i0], node->ChildType[i0], in ray, in triPrecomp,
                                       ref curvePrecomp, ref curvePrecompReady, triScratch,
                                       ref curTMax, ref slabTMax, ref bestHitKind,
                                       ref bestTriTi, ref bestTriBlockIdx, ref bestTriLane, ref bestAlphaLaneIdx,
                                       ref bestCurveHit, ref bestBlpIsect, ref bestQuadIdx, ref bestMixedRef,
                                       ref outHit, ref outGenericSi, ref hasInstHit);
        }
        else
        {
            float* tMins = stackalloc float[8];
            Avx.Store(tMins, tMinV);
            int i1 = BitOperations.TrailingZeroCount(hitMask);
            hitMask &= hitMask - 1;
            if (hitMask == 0)
            {
                float tm0 = tMins[i0], tm1 = tMins[i1];
                int firstChild, secondChild;
                float secondTMin;
                if (tm0 <= tm1)
                {
                    firstChild = i0;
                    secondChild = i1;
                    secondTMin = tm1;
                }
                else
                {
                    firstChild = i1;
                    secondChild = i0;
                    secondTMin = tm0;
                }
                IntersectSingleLeafClosest(node->Child[firstChild], node->ChildType[firstChild], in ray, in triPrecomp,
                                           ref curvePrecomp, ref curvePrecompReady, triScratch,
                                           ref curTMax, ref slabTMax, ref bestHitKind,
                                           ref bestTriTi, ref bestTriBlockIdx, ref bestTriLane, ref bestAlphaLaneIdx,
                                           ref bestCurveHit, ref bestBlpIsect, ref bestQuadIdx, ref bestMixedRef,
                                           ref outHit, ref outGenericSi, ref hasInstHit);
                if (secondTMin < slabTMax)
                {
                    IntersectSingleLeafClosest(node->Child[secondChild], node->ChildType[secondChild], in ray, in triPrecomp,
                                               ref curvePrecomp, ref curvePrecompReady, triScratch,
                                               ref curTMax, ref slabTMax, ref bestHitKind,
                                               ref bestTriTi, ref bestTriBlockIdx, ref bestTriLane, ref bestAlphaLaneIdx,
                                               ref bestCurveHit, ref bestBlpIsect, ref bestQuadIdx, ref bestMixedRef,
                                               ref outHit, ref outGenericSi, ref hasInstHit);
                }
            }
            else
            {
                StackItem* smallStack = stackalloc StackItem[8];
                int sp = 0;
                smallStack[sp++] = new StackItem { Index = node->Child[i0], Type = node->ChildType[i0], TMin = tMins[i0] };
                smallStack[sp++] = new StackItem { Index = node->Child[i1], Type = node->ChildType[i1], TMin = tMins[i1] };
                while (hitMask != 0)
                {
                    int ii = BitOperations.TrailingZeroCount(hitMask);
                    hitMask &= hitMask - 1;
                    smallStack[sp++] = new StackItem { Index = node->Child[ii], Type = node->ChildType[ii], TMin = tMins[ii] };
                }
                for (int a = 1; a < sp; ++a)
                {
                    StackItem key = smallStack[a];
                    int b = a - 1;
                    while (b >= 0 && smallStack[b].TMin < key.TMin)
                    {
                        smallStack[b + 1] = smallStack[b];
                        --b;
                    }
                    smallStack[b + 1] = key;
                }
                while (sp > 0)
                {
                    StackItem next = smallStack[--sp];
                    if (next.TMin >= slabTMax)
                        break;
                    IntersectSingleLeafClosest(next.Index, next.Type, in ray, in triPrecomp,
                                               ref curvePrecomp, ref curvePrecompReady, triScratch,
                                               ref curTMax, ref slabTMax, ref bestHitKind,
                                               ref bestTriTi, ref bestTriBlockIdx, ref bestTriLane, ref bestAlphaLaneIdx,
                                               ref bestCurveHit, ref bestBlpIsect, ref bestQuadIdx, ref bestMixedRef,
                                               ref outHit, ref outGenericSi, ref hasInstHit);
                }
            }
        }

        GC.KeepAlive(this);
        if (bestHitKind == HIT_NONE)
            return false;
        if (hasInstHit)
            return true;

        WriteRawHitWinner(bestHitKind, curTMax, in ray, in bestTriTi, bestTriBlockIdx, bestTriLane,
                          bestAlphaLaneIdx, in bestCurveHit, in bestBlpIsect, bestQuadIdx, bestMixedRef, ref outHit);
        return true;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private void IntersectSingleLeafClosest(int curIdx, byte curType, in Ray ray, in RayTriPrecomp triPrecomp,
                                            ref CurveRayPrecomp curvePrecomp, ref bool curvePrecompReady,
                                            float* triScratch, ref float curTMax, ref float slabTMax,
                                            ref byte bestHitKind, ref TriangleIntersection bestTriTi,
                                            ref int bestTriBlockIdx, ref int bestTriLane, ref long bestAlphaLaneIdx,
                                            ref HotCurveHit bestCurveHit, ref BilinearIntersection bestBlpIsect,
                                            ref int bestQuadIdx, ref PrimRef bestMixedRef,
                                            ref RawHit outHit, ref ShapeIntersection outGenericSi, ref bool hasInstHit)
    {
        byte curTag = (byte)(curType & 0x0F);
        if (curTag == TAG_TRI8_SINGLE)
        {
            int lane = -1;
            if (IntersectTri8Closest(tri8Verts + (nint)curIdx, curType >> 4, in ray, in triPrecomp, triScratch,
                                     ref curTMax, ref bestTriTi, ref lane))
            {
                slabTMax = NextFloatUp(curTMax);
                bestTriBlockIdx = curIdx;
                bestTriLane = lane;
                bestHitKind = HIT_TRI;
                hasInstHit = false;
            }
        }
        else if (curTag == TAG_TRI8_MULTI)
        {
            if (IntersectTri8MultiClosest(tri8Verts, tri8MultiLeaves[curIdx], in ray, in triPrecomp, triScratch,
                                          ref curTMax, ref bestTriTi, ref bestTriBlockIdx, ref bestTriLane))
            {
                slabTMax = NextFloatUp(curTMax);
                bestHitKind = HIT_TRI;
                hasInstHit = false;
            }
        }
        else if (curTag == TAG_GENERIC_LEAF)
        {
            HotRangeLeaf gl = genericLeaves[curIdx];
            for (int i = 0; i < gl.Count; ++i)
            {
                PrimRef pr = genericPrimRefs[(nint)(gl.First + i)];
                if (IntersectMixedPrimClosest(pr, in ray, ref curTMax, ref bestHitKind,
                                              ref bestTriTi, ref bestBlpIsect, ref bestCurveHit, ref bestMixedRef,
                                              ref outHit, ref outGenericSi, ref hasInstHit))
                {
                    slabTMax = NextFloatUp(curTMax);
                }
            }
        }
        else if (curTag == TAG_TRI8_ALPHA_SINGLE)
        {
            int lane = -1;
            if (IntersectTri8AlphaClosest(tri8AlphaVerts + (nint)curIdx, tri8AlphaLanes + ((nint)curIdx << 3),
                                          curType >> 4, in ray, in triPrecomp, triScratch,
                                          ref curTMax, ref bestTriTi, ref lane))
            {
                slabTMax = NextFloatUp(curTMax);
                bestAlphaLaneIdx = ((long)curIdx << 3) + lane;
                bestHitKind = HIT_TRI_ALPHA;
                hasInstHit = false;
            }
        }
        else if (curTag == TAG_TRI8_ALPHA_MULTI)
        {
            if (IntersectTri8AlphaMultiClosest(curIdx, in ray, in triPrecomp, triScratch,
                                               ref curTMax, ref bestTriTi, ref bestAlphaLaneIdx))
            {
                slabTMax = NextFloatUp(curTMax);
                bestHitKind = HIT_TRI_ALPHA;
                hasInstHit = false;
            }
        }
        else if (curTag == TAG_CURVE_SINGLE || curTag == TAG_CURVE_MULTI)
        {
            if (!curvePrecompReady)
            {
                curvePrecomp = MakeCurveRayPrecomp(in ray);
                curvePrecompReady = true;
            }
            int first = curIdx;
            int cnt = curTag == TAG_CURVE_SINGLE ? (curType >> 4) : 0;
            if (cnt == 0)
            {
                HotRangeLeaf rl = hotCurveMultiLeaves[curIdx];
                first = rl.First;
                cnt = rl.Count;
            }
            HotCurve* hcPtr = hotCurves + (nint)first;
            for (int i = 0; i < cnt; ++i)
            {
                if (i + 1 < cnt)
                    Sse.Prefetch0(hcPtr + i + 1);
                if (IntersectHotCurveClosest(hcPtr + i, in curvePrecomp, ref curTMax, ref bestCurveHit))
                {
                    slabTMax = NextFloatUp(curTMax);
                    bestHitKind = HIT_CURVE;
                    hasInstHit = false;
                }
            }
        }
        else if (curTag == TAG_QUAD_SINGLE || curTag == TAG_QUAD_MULTI)
        {
            if (IntersectQuadLeafClosest(curIdx, curType, curTag, in ray, ref curTMax, ref bestBlpIsect, ref bestQuadIdx))
            {
                slabTMax = NextFloatUp(curTMax);
                bestHitKind = HIT_QUAD;
                hasInstHit = false;
            }
        }
        else if (curTag == TAG_INSTANCE_SINGLE || curTag == TAG_INSTANCE_MULTI)
        {
            if (IntersectInstanceLeafClosest(curIdx, curType, curTag, in ray, ref curTMax, ref bestHitKind,
                                             ref outHit, ref outGenericSi, ref hasInstHit))
            {
                slabTMax = NextFloatUp(curTMax);
            }
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void WriteRawHitWinner(byte bestHitKind, float curTMax, in Ray ray,
                                          in TriangleIntersection bestTriTi, int bestTriBlockIdx, int bestTriLane,
                                          long bestAlphaLaneIdx, in HotCurveHit bestCurveHit,
                                          in BilinearIntersection bestBlpIsect, int bestQuadIdx, PrimRef bestMixedRef,
                                          ref RawHit outHit)
    {
        outHit.HitKind = bestHitKind;
        outHit.THit = curTMax;
        outHit.InstIndex = -1;
        outHit.LocalOrigin = ray.o;
        outHit.LocalDir = ray.d;
        switch (bestHitKind)
        {
            case HIT_TRI:
                outHit.BestTriTi = bestTriTi;
                outHit.BestTriBlockIdx = bestTriBlockIdx;
                outHit.BestTriLane = bestTriLane;
                break;
            case HIT_TRI_ALPHA:
                outHit.BestTriTi = bestTriTi;
                outHit.BestAlphaLaneIdx = bestAlphaLaneIdx;
                break;
            case HIT_CURVE:
                outHit.BestCurveHit = bestCurveHit;
                break;
            case HIT_QUAD:
                outHit.BestBlpIsect = bestBlpIsect;
                outHit.BestQuadIdx = bestQuadIdx;
                break;
            case HIT_MIXED_TRI:
                outHit.BestTriTi = bestTriTi;
                outHit.BestMixedRef = bestMixedRef;
                break;
            case HIT_MIXED_QUAD:
                outHit.BestBlpIsect = bestBlpIsect;
                outHit.BestMixedRef = bestMixedRef;
                break;
            case HIT_MIXED_CURVE:
                outHit.BestCurveHit = bestCurveHit;
                outHit.BestMixedRef = bestMixedRef;
                break;
        }
    }

    [SkipLocalsInit]
    private bool IntersectRawCore<TSlab>(in Ray ray, float tMax, float invX, float invY, float invZ,
                                         ref RawHit outHit, ref ShapeIntersection outGenericSi)
        where TSlab : struct
    {
        float rayOx = ray.o.x, rayOy = ray.o.y, rayOz = ray.o.z;
        nint qxNear = invX < 0f ? 24 : 0, qxFar = 24 - qxNear;
        nint qyNear = invY < 0f ? 32 : 8, qyFar = 40 - qyNear;
        nint qzNear = invZ < 0f ? 40 : 16, qzFar = 56 - qzNear;

        Vector256<float> vZero = Vector256<float>.Zero;
        Vector256<float> vInf = Vector256.Create(float.PositiveInfinity);
        Vector256<float> vPad = Vector256.Create(1f + 2f * Gamma(3));
        Vector256<float> vOrgX = Vector256.Create(rayOx);
        Vector256<float> vOrgY = Vector256.Create(rayOy);
        Vector256<float> vOrgZ = Vector256.Create(rayOz);
        Vector256<float> vInvX = Vector256.Create(invX);
        Vector256<float> vInvY = Vector256.Create(invY);
        Vector256<float> vInvZ = Vector256.Create(invZ);

        Unsafe.SkipInit(out RayTriPrecomp triPrecomp);
        if (hasTri8)
            triPrecomp = MakeRayTriPrecomp(in ray);

        Unsafe.SkipInit(out CurveRayPrecomp curvePrecomp);
        bool curvePrecompReady = false;

        Span<StackItem> stack = stackalloc StackItem[224];
        float* tMins = stackalloc float[8];
        float* triScratch = stackalloc float[5 * 8];
        int sp = 0;

        byte bestHitKind = HIT_NONE;
        Unsafe.SkipInit(out TriangleIntersection bestTriTi);
        int bestTriBlockIdx = -1;
        int bestTriLane = -1;
        long bestAlphaLaneIdx = -1;
        Unsafe.SkipInit(out HotCurveHit bestCurveHit);
        Unsafe.SkipInit(out BilinearIntersection bestBlpIsect);
        int bestQuadIdx = -1;
        Unsafe.SkipInit(out PrimRef bestMixedRef);
        bool hasInstHit = false;

        float curTMax = tMax;
        float slabTMax = float.IsPositiveInfinity(tMax) ? float.PositiveInfinity : NextFloatUp(tMax);
        Vector256<float> vSlabTMax = Vector256.Create(slabTMax);
        int nodesVisited = 0;

        int curIdx = 0;
        byte curType = MakeChildType(TAG_INTERIOR, 0);

        while (true)
        {
            byte curTag = (byte)(curType & 0x0F);
            if (curTag == TAG_INTERIOR)
            {
                ++nodesVisited;
                MBVH8Node* node = mbvhNodes + (nint)curIdx;
                byte* qBase = node->QMinX;

                Vector256<float> tMinV;
                uint hitMask;
                if (typeof(TSlab) == typeof(FastSlab))
                {
                    // Watertight direct reconstruction: (fma(q, scale, orig) - rayO) * invDir
                    Vector256<float> vOrigX = Vector256.Create(node->Origin[0]);
                    Vector256<float> vSclX = Vector256.Create(node->Scale[0]);
                    Vector256<float> vOrigY = Vector256.Create(node->Origin[1]);
                    Vector256<float> vSclY = Vector256.Create(node->Scale[1]);
                    Vector256<float> vOrigZ = Vector256.Create(node->Origin[2]);
                    Vector256<float> vSclZ = Vector256.Create(node->Scale[2]);
                    Vector256<float> t0x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxNear), vSclX, vOrigX), vOrgX), vInvX);
                    Vector256<float> t1x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxFar), vSclX, vOrigX), vOrgX), vInvX);
                    Vector256<float> t0y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyNear), vSclY, vOrigY), vOrgY), vInvY);
                    Vector256<float> t1y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyFar), vSclY, vOrigY), vOrgY), vInvY);
                    Vector256<float> t0z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzNear), vSclZ, vOrigZ), vOrgZ), vInvZ);
                    Vector256<float> t1z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzFar), vSclZ, vOrigZ), vOrgZ), vInvZ);

                    // NaN-safe operand order: non-NaN accumulator (vZero/vInf) MUST be 2nd operand of Avx.Max/Min!
                    tMinV = Avx.Max(t0z, Avx.Max(t0y, Avx.Max(t0x, vZero)));
                    Vector256<float> tMaxV = Avx.Multiply(Avx.Min(t1z, Avx.Min(t1y, Avx.Min(t1x, vInf))), vPad);
                    Vector256<float> hitV = Avx.And(
                        Avx.Compare(tMinV, tMaxV, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling),
                        Avx.Compare(tMinV, vSlabTMax, FloatComparisonMode.OrderedLessThanNonSignaling));
                    hitMask = (uint)Avx.MoveMask(hitV) & node->ValidMask;
                }
                else
                {
                    hitMask = TestNodeSlowSlab(node, qBase, qxNear, qxFar, qyNear, qyFar, qzNear, qzFar,
                                               rayOx, rayOy, rayOz, invX, invY, invZ,
                                               vZero, vInf, vPad, vSlabTMax, out tMinV);
                }

                if (hitMask != 0)
                {
                    int i0 = BitOperations.TrailingZeroCount(hitMask);
                    hitMask &= hitMask - 1;
                    if (hitMask == 0)
                    {
                        curIdx = node->Child[i0];
                        curType = node->ChildType[i0];
                        PrefetchChild(curIdx, curType);
                        continue;
                    }

                    stack = ReserveChildren(stack, sp);
                    Avx.Store(tMins, tMinV);
                    int i1 = BitOperations.TrailingZeroCount(hitMask);
                    hitMask &= hitMask - 1;
                    if (hitMask == 0)
                    {
                        float tm0 = tMins[i0], tm1 = tMins[i1];
                        if (tm0 <= tm1)
                        {
                            stack[sp++] = new StackItem { Index = node->Child[i1], Type = node->ChildType[i1], TMin = tm1 };
                            curIdx = node->Child[i0];
                            curType = node->ChildType[i0];
                        }
                        else
                        {
                            stack[sp++] = new StackItem { Index = node->Child[i0], Type = node->ChildType[i0], TMin = tm0 };
                            curIdx = node->Child[i1];
                            curType = node->ChildType[i1];
                        }
                        PrefetchChild(curIdx, curType);
                        continue;
                    }

                    // 3..8 hits: insertion sort descending so nearest pops last (directly into curIdx)
                    int startSp = sp;
                    stack[sp++] = new StackItem { Index = node->Child[i0], Type = node->ChildType[i0], TMin = tMins[i0] };
                    stack[sp++] = new StackItem { Index = node->Child[i1], Type = node->ChildType[i1], TMin = tMins[i1] };
                    while (hitMask != 0)
                    {
                        int ii = BitOperations.TrailingZeroCount(hitMask);
                        hitMask &= hitMask - 1;
                        stack[sp++] = new StackItem { Index = node->Child[ii], Type = node->ChildType[ii], TMin = tMins[ii] };
                    }
                    for (int a = startSp + 1; a < sp; ++a)
                    {
                        StackItem key = stack[a];
                        int b = a - 1;
                        while (b >= startSp && stack[b].TMin < key.TMin)
                        {
                            stack[b + 1] = stack[b];
                            --b;
                        }
                        stack[b + 1] = key;
                    }
                    StackItem near = stack[--sp];
                    curIdx = near.Index;
                    curType = near.Type;
                    PrefetchChild(curIdx, curType);
                    continue;
                }
            }
            else
            {
                // Prefetch next unpruned stack entry while intersecting this leaf
                if (sp > 0 && stack[sp - 1].TMin < slabTMax)
                    PrefetchChild(stack[sp - 1].Index, stack[sp - 1].Type);

                if (curTag == TAG_TRI8_SINGLE)
                {
                    int lane = -1;
                    if (IntersectTri8Closest(tri8Verts + (nint)curIdx, curType >> 4, in ray, in triPrecomp, triScratch,
                                             ref curTMax, ref bestTriTi, ref lane))
                    {
                        slabTMax = NextFloatUp(curTMax);
                        vSlabTMax = Vector256.Create(slabTMax);
                        bestTriBlockIdx = curIdx;
                        bestTriLane = lane;
                        bestHitKind = HIT_TRI;
                        hasInstHit = false;
                    }
                }
                else if (curTag == TAG_TRI8_MULTI)
                {
                    if (IntersectTri8MultiClosest(tri8Verts, tri8MultiLeaves[curIdx], in ray, in triPrecomp, triScratch,
                                                  ref curTMax, ref bestTriTi, ref bestTriBlockIdx, ref bestTriLane))
                    {
                        slabTMax = NextFloatUp(curTMax);
                        vSlabTMax = Vector256.Create(slabTMax);
                        bestHitKind = HIT_TRI;
                        hasInstHit = false;
                    }
                }
                else if (curTag == TAG_TRI8_ALPHA_SINGLE)
                {
                    int lane = -1;
                    if (IntersectTri8AlphaClosest(tri8AlphaVerts + (nint)curIdx, tri8AlphaLanes + ((nint)curIdx << 3),
                                                  curType >> 4, in ray, in triPrecomp, triScratch,
                                                  ref curTMax, ref bestTriTi, ref lane))
                    {
                        slabTMax = NextFloatUp(curTMax);
                        vSlabTMax = Vector256.Create(slabTMax);
                        bestAlphaLaneIdx = ((long)curIdx << 3) + lane;
                        bestHitKind = HIT_TRI_ALPHA;
                        hasInstHit = false;
                    }
                }
                else if (curTag == TAG_TRI8_ALPHA_MULTI)
                {
                    if (IntersectTri8AlphaMultiClosest(curIdx, in ray, in triPrecomp, triScratch,
                                                       ref curTMax, ref bestTriTi, ref bestAlphaLaneIdx))
                    {
                        slabTMax = NextFloatUp(curTMax);
                        vSlabTMax = Vector256.Create(slabTMax);
                        bestHitKind = HIT_TRI_ALPHA;
                        hasInstHit = false;
                    }
                }
                else if (curTag == TAG_CURVE_SINGLE || curTag == TAG_CURVE_MULTI)
                {
                    if (!curvePrecompReady)
                    {
                        curvePrecomp = MakeCurveRayPrecomp(in ray);
                        curvePrecompReady = true;
                    }
                    int first = curIdx;
                    int cnt = curTag == TAG_CURVE_SINGLE ? (curType >> 4) : 0;
                    if (cnt == 0)
                    {
                        HotRangeLeaf rl = hotCurveMultiLeaves[curIdx];
                        first = rl.First;
                        cnt = rl.Count;
                    }
                    HotCurve* hcPtr = hotCurves + (nint)first;
                    for (int i = 0; i < cnt; ++i)
                    {
                        if (i + 1 < cnt)
                            Sse.Prefetch0(hcPtr + i + 1);
                        if (IntersectHotCurveClosest(hcPtr + i, in curvePrecomp, ref curTMax, ref bestCurveHit))
                        {
                            slabTMax = NextFloatUp(curTMax);
                            vSlabTMax = Vector256.Create(slabTMax);
                            bestHitKind = HIT_CURVE;
                            hasInstHit = false;
                        }
                    }
                }
                else if (curTag == TAG_QUAD_SINGLE || curTag == TAG_QUAD_MULTI)
                {
                    if (IntersectQuadLeafClosest(curIdx, curType, curTag, in ray, ref curTMax, ref bestBlpIsect, ref bestQuadIdx))
                    {
                        slabTMax = NextFloatUp(curTMax);
                        vSlabTMax = Vector256.Create(slabTMax);
                        bestHitKind = HIT_QUAD;
                        hasInstHit = false;
                    }
                }
                else if (curTag == TAG_INSTANCE_SINGLE || curTag == TAG_INSTANCE_MULTI)
                {
                    if (IntersectInstanceLeafClosest(curIdx, curType, curTag, in ray, ref curTMax, ref bestHitKind,
                                                     ref outHit, ref outGenericSi, ref hasInstHit))
                    {
                        slabTMax = NextFloatUp(curTMax);
                        vSlabTMax = Vector256.Create(slabTMax);
                    }
                }
                else if (curTag == TAG_GENERIC_LEAF)
                {
                    HotRangeLeaf gl = genericLeaves[curIdx];
                    for (int i = 0; i < gl.Count; ++i)
                    {
                        PrimRef pr = genericPrimRefs[(nint)(gl.First + i)];
                        if (IntersectMixedPrimClosest(pr, in ray, ref curTMax, ref bestHitKind,
                                                      ref bestTriTi, ref bestBlpIsect, ref bestCurveHit, ref bestMixedRef,
                                                      ref outHit, ref outGenericSi, ref hasInstHit))
                        {
                            slabTMax = NextFloatUp(curTMax);
                            vSlabTMax = Vector256.Create(slabTMax);
                        }
                    }
                }
            }

            // Pop next unpruned node from stack
            bool found = false;
            while (sp > 0)
            {
                StackItem next = stack[--sp];
                if (next.TMin < slabTMax)
                {
                    curIdx = next.Index;
                    curType = next.Type;
                    found = true;
                    break;
                }
            }
            if (!found)
                break;
        }

        BVHAggregate.bvhNodesVisited.Add(nodesVisited);
        GC.KeepAlive(this);

        if (bestHitKind == HIT_NONE)
            return false;

        if (hasInstHit)
            return true;

        WriteRawHitWinner(bestHitKind, curTMax, in ray, in bestTriTi, bestTriBlockIdx, bestTriLane,
                          bestAlphaLaneIdx, in bestCurveHit, in bestBlpIsect, bestQuadIdx, bestMixedRef, ref outHit);
        return true;
    }

    // Handles a mixed-kind GenericLeaf entry without ever requiring managed Triangle/Quad/Curve objects
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private bool IntersectMixedPrimClosest(PrimRef pr, in Ray ray, ref float curTMax, ref byte bestHitKind,
                                           ref TriangleIntersection bestTriTi, ref BilinearIntersection bestBlpIsect,
                                           ref HotCurveHit bestCurveHit, ref PrimRef bestMixedRef,
                                           ref RawHit outHit, ref ShapeIntersection outGenericSi, ref bool hasInstHit)
    {
        byte kind = pr.Kind();
        switch (kind)
        {
            case KIND_GENERIC:
                if (genericPrimitives[pr.ElemIndex].TryIntersect(in ray, curTMax, out ShapeIntersection si))
                {
                    curTMax = si.tHit;
                    outGenericSi = si;
                    bestHitKind = HIT_GENERIC;
                    hasInstHit = false;
                    return true;
                }
                return false;

            case KIND_TRI:
            case KIND_TRI_ALPHA:
            {
                TriMeshBatch b = kind == KIND_TRI ? opaqueTriBatches[pr.SrcIdx()] : alphaTriBatches[pr.SrcIdx()];
                int triIdx = b.GetTriIndex(pr.ElemIndex);
                long vi = (long)triIdx * 3;
                int v0 = b.Mesh.vertexIndices[vi], v1 = b.Mesh.vertexIndices[vi + 1], v2 = b.Mesh.vertexIndices[vi + 2];
                Point3f p0 = b.Mesh.p[v0], p1 = b.Mesh.p[v1], p2 = b.Mesh.p[v2];
                TriangleIntersection? ti = Triangle.IntersectTriangle(in ray, curTMax, p0, p1, p2);
                if (!ti.HasValue) return false;
                if (b.Alpha != null)
                {
                    Point2f uv0 = b.Mesh.uv != null ? b.Mesh.uv[v0] : new Point2f(0f, 0f);
                    Point2f uv1 = b.Mesh.uv != null ? b.Mesh.uv[v1] : new Point2f(1f, 0f);
                    Point2f uv2 = b.Mesh.uv != null ? b.Mesh.uv[v2] : new Point2f(1f, 1f);
                    Point2f uvHit = ti.Value.b0 * uv0 + ti.Value.b1 * uv1 + ti.Value.b2 * uv2;
                    Point3f pHit = ti.Value.b0 * p0 + ti.Value.b1 * p1 + ti.Value.b2 * p2;
                    TextureEvalContext ctx = new() { p = pHit, uv = uvHit };
                    if (b.Mesh.faceIndices != null)
                        ctx.faceIndex = b.Mesh.faceIndices[triIdx];
                    float a = b.Alpha.Evaluate(in ctx);
                    if (a < 1f)
                    {
                        Float u = (a <= 0f) ? (Float)1 : HashFloat(ray.o, ray.d, ti.Value.t);
                        if (u > a) return false;
                    }
                }
                curTMax = ti.Value.t;
                bestTriTi = ti.Value;
                bestMixedRef = pr;
                bestHitKind = HIT_MIXED_TRI;
                hasInstHit = false;
                return true;
            }

            case KIND_QUAD:
            {
                QuadMeshBatch b = quadBatches[pr.SrcIdx()];
                int blpIdx = b.GetBlpIndex(pr.ElemIndex);
                long vi = (long)blpIdx * 4;
                Point3f[] pts = b.Mesh.p;
                int[] indices = b.Mesh.vertexIndices;
                if (!BilinearPatch.TryIntersectBilinearPatch(
                    in ray, curTMax, pts[indices[vi]], pts[indices[vi + 1]], pts[indices[vi + 2]], pts[indices[vi + 3]],
                    out BilinearIntersection bi))
                    return false;
                curTMax = bi.t;
                bestBlpIsect = bi;
                bestMixedRef = pr;
                bestHitKind = HIT_MIXED_QUAD;
                hasInstHit = false;
                return true;
            }

            case KIND_CURVE:
            {
                if (mixedCurveParents == null)
                    return false;
                int parentIdx = pr.SrcIdx();
                ref readonly CurveParentSegment seg = ref mixedCurveParents[parentIdx];
                seg.GetURange(pr.ElemIndex, out float uMin, out float uMax);
                Span<Point3f> parentCp = [seg.Cp0, seg.Cp1, seg.Cp2, seg.Cp3];
                Array4<Point3f> subCp = CubicBezierControlPoints(parentCp, uMin, uMax);
                HotCurve hc = new()
                {
                    X0 = subCp[0].x, X1 = subCp[1].x, X2 = subCp[2].x, X3 = subCp[3].x,
                    Y0 = subCp[0].y, Y1 = subCp[1].y, Y2 = subCp[2].y, Y3 = subCp[3].y,
                    Z0 = subCp[0].z, Z1 = subCp[1].z, Z2 = subCp[2].z, Z3 = subCp[3].z,
                    W0 = Lerp(uMin, seg.W0, seg.W1),
                    W1 = Lerp(uMax, seg.W0, seg.W1),
                    MaxWidthEps = seg.MaxWidthEps,
                    MetaIdx = 0
                };
                CurveRayPrecomp cp = MakeCurveRayPrecomp(in ray);
                Unsafe.SkipInit(out HotCurveHit ch);
                if (!IntersectHotCurveClosest(&hc, in cp, ref curTMax, ref ch))
                    return false;
                bestCurveHit = ch;
                bestMixedRef = pr;
                bestHitKind = HIT_MIXED_CURVE;
                hasInstHit = false;
                return true;
            }

            case KIND_INSTANCE:
            {
                int instIdx = pr.ElemIndex;
                ref readonly HotInstanceEntry inst = ref instances[instIdx];
                float instTMax = curTMax;
                Ray instRay = inst.RenderFromPrimitive.ApplyInverse(in ray, ref instTMax);
                if (!inst.ChildTree.IntersectRaw(in instRay, instTMax, ref outHit, ref outGenericSi))
                    return false;
                CHECK_LT((double)outHit.THit, 1.001 * instTMax);
                curTMax = outHit.THit;
                if (outHit.InstIndex < 0)
                {
                    outHit.InstIndex = instIdx;
                    hasInstHit = true;
                    bestHitKind = HIT_GENERIC;
                }
                else
                {
                    MaterializeNestedInstanceHit(in inst, ray.time, ray.medium, ref outHit, ref outGenericSi);
                    hasInstHit = false;
                    bestHitKind = HIT_GENERIC;
                }
                return true;
            }

            default:
                return false;
        }
    }

    // ---- Deferred SurfaceInteraction Materialization (Called ONCE per winning ray hit) ----

    private SurfaceInteraction MaterializePackedTriangle(TriangleMesh mesh, int triIdx, in RawHit hit,
                                                          float time, Tri8Verts* blocks, long blockIdx, int lane)
    {
        if (mesh.p.Length != 0)
            return Triangle.InteractionFromIntersection(mesh, triIdx, hit.BestTriTi, time, -hit.LocalDir);
        Tri8Verts* blk = blocks + (nint)blockIdx;
        Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
        Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
        Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
        GC.KeepAlive(this);
        return Triangle.InteractionFromVertices(mesh, triIdx, hit.BestTriTi, time, -hit.LocalDir, p0, p1, p2);
    }

    [SkipLocalsInit]
    internal void MaterializeHit(in RawHit hit, float rayTime, Medium? rayMedium, out ShapeIntersection si)
    {
        if (hit.HitKind == HIT_TRI)
        {
            nint metaIdx = (nint)tri8BlockMetaBase[(nint)hit.BestTriBlockIdx] + hit.BestTriLane;
            int batchIdx, elemIdx;
            if (triMetaMode == 0)
            {
                batchIdx = 0;
                elemIdx = (int)tri8TriIndices[metaIdx];
            }
            else if (triMetaMode == 1)
            {
                uint packed = tri8TriIndices[metaIdx];
                batchIdx = (int)(packed >> 28);
                elemIdx = (int)(packed & 0x0FFFFFFFu);
            }
            else
            {
                TriHitMeta hm = tri8HitMeta[metaIdx];
                batchIdx = hm.BatchIdx;
                elemIdx = hm.ElemIndex;
            }
            GC.KeepAlive(this);
            TriMeshBatch b = opaqueTriBatches[batchIdx];
            int triIdx = b.GetTriIndex(elemIdx);
            si.tHit = hit.BestTriTi.t;
            si.intr = MaterializePackedTriangle(b.Mesh, triIdx, in hit, rayTime, tri8Verts,
                                                 hit.BestTriBlockIdx, hit.BestTriLane);
            Light? areaLight = b.GetAreaLight(elemIdx);
            if (b.HasMediumInterface)
            {
                MediumInterface? mi = b.MediumInterface;
                si.intr.SetIntersectionProperties(b.Material, areaLight, in mi, rayMedium);
            }
            else
            {
                MediumInterface? noMi = null;
                si.intr.SetIntersectionProperties(b.Material, areaLight, in noMi, rayMedium);
            }
            return;
        }
        MaterializeHitUncommon(in hit, rayTime, rayMedium, out si);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private void MaterializeHitUncommon(in RawHit hit, float rayTime, Medium? rayMedium, out ShapeIntersection si)
    {
        switch (hit.HitKind)
        {
            case HIT_CURVE:
                MaterializeCurveHit(in hit, rayTime, rayMedium, out si);
                return;
            case HIT_TRI_ALPHA:
                MaterializeTriAlphaHit(in hit, rayTime, rayMedium, out si);
                return;
            case HIT_QUAD:
                MaterializeQuadHit(in hit, rayTime, rayMedium, out si);
                return;
            default:
                MaterializeMixedHit(in hit, rayTime, rayMedium, out si);
                return;
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private void MaterializeTriAlphaHit(in RawHit hit, float rayTime, Medium? rayMedium, out ShapeIntersection si)
    {
        Tri8AlphaLane lane = tri8AlphaLanes[(nint)hit.BestAlphaLaneIdx];
        GC.KeepAlive(this);
        TriMeshBatch b = lane.BatchIdx >= 0 ? alphaTriBatches[lane.BatchIdx] : opaqueTriBatches[~lane.BatchIdx];
        int triIdx = b.GetTriIndex(lane.ElemIndex);
        si.tHit = hit.BestTriTi.t;
        si.intr = MaterializePackedTriangle(b.Mesh, triIdx, in hit, rayTime, tri8AlphaVerts,
                                             hit.BestAlphaLaneIdx >> 3, (int)(hit.BestAlphaLaneIdx & 7));
        Light? areaLight = b.GetAreaLight(lane.ElemIndex);
        if (b.HasMediumInterface)
        {
            MediumInterface? mi = b.MediumInterface;
            si.intr.SetIntersectionProperties(b.Material, areaLight, in mi, rayMedium);
        }
        else
        {
            MediumInterface? noMi = null;
            si.intr.SetIntersectionProperties(b.Material, areaLight, in noMi, rayMedium);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private void MaterializeCurveHit(in RawHit hit, float rayTime, Medium? rayMedium, out ShapeIntersection si)
    {
        ref readonly HotCurveHit ch = ref hit.BestCurveHit;
        HotCurveMeta cm = hotCurveMeta[(nint)ch.MetaIdx];
        HotCurveParent cp = hotCurveParents[(nint)cm.ParentIdx];
        GC.KeepAlive(this);
        CurveStyle style = curveStyles[cm.StyleIdx];

        float u = Math.Clamp(Lerp(ch.SegS, cm.UMin, cm.UMax), cm.UMin, cm.UMax);
        float ptCurveDist = MathF.Sqrt(ch.PtCurveDist2);
        float edgeFunc = ch.Dpcdw.x * -ch.Pc.y + ch.Pc.x * ch.Dpcdw.y;
        float v = (edgeFunc > 0f) ? 0.5f + ptCurveDist / ch.HitWidth : 0.5f - ptCurveDist / ch.HitWidth;

        Span<Point3f> parentCp = [cp.Cp0, cp.Cp1, cp.Cp2, cp.Cp3];
        EvaluateCubicBezier(parentCp, u, out Vector3f dpdu);
        CHECK(new Vector3f(0, 0, 0) != dpdu);

        Vector3f dpduPlane = new(Dot(ch.Ex, dpdu), Dot(ch.Ey, dpdu), Dot(ch.Ez, dpdu));
        Vector3f dpdvPlane = Normalize(new Vector3f(-dpduPlane.y, dpduPlane.x, 0f)) * ch.HitWidth;
        if (style.Type == CurveType.Cylinder)
        {
            float rad = Radians(Lerp(v, -90f, 90f));
            Vector3f axis = Normalize(dpduPlane);
            dpdvPlane = dpdvPlane * MathF.Cos(rad) + Cross(axis, dpdvPlane) * MathF.Sin(rad);
        }
        Vector3f dpdv = ch.Ex * dpdvPlane.x + ch.Ey * dpdvPlane.y + ch.Ez * dpdvPlane.z;

        Point3f pHit = hit.LocalOrigin + hit.LocalDir * ch.THit;
        Vector3f pError = new(ch.HitWidth, ch.HitWidth, ch.HitWidth);
        if (!style.IsIdentityTransform)
            pError += Gamma(3) * Abs(new Vector3f(pHit));
        Point3fi pi = new(pHit, pError);
        si.tHit = ch.THit;
        si.intr = new SurfaceInteraction(pi, new Point2f(u, v), -ch.Ez, dpdu, dpdv,
                                         new Normal3f(), new Normal3f(), rayTime,
                                         style.ReverseOrientation);
        if (style.HasMediumInterface)
        {
            MediumInterface? mi = style.MediumInterface;
            si.intr.SetIntersectionProperties(style.Material, null, in mi, rayMedium);
        }
        else
        {
            MediumInterface? noMi = null;
            si.intr.SetIntersectionProperties(style.Material, null, in noMi, rayMedium);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private void MaterializeQuadHit(in RawHit hit, float rayTime, Medium? rayMedium, out ShapeIntersection si)
    {
        HotQuad* q = hotQuads + (nint)hit.BestQuadIdx;
        int batchIdx = q->BatchIdx;
        int blpIndex = q->BlpIndex;
        int elemIndex = q->ElemIndex;
        GC.KeepAlive(this);
        QuadMeshBatch b = quadBatches[batchIdx];
        si.tHit = hit.BestBlpIsect.t;
        si.intr = BilinearPatch.InteractionFromIntersection(
            b.Mesh, blpIndex, hit.BestBlpIsect.uv, rayTime, -hit.LocalDir);
        Light? areaLight = b.GetAreaLight(elemIndex);
        if (b.HasMediumInterface)
        {
            MediumInterface? mi = b.MediumInterface;
            si.intr.SetIntersectionProperties(b.Material, areaLight, in mi, rayMedium);
        }
        else
        {
            MediumInterface? noMi = null;
            si.intr.SetIntersectionProperties(b.Material, areaLight, in noMi, rayMedium);
        }
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private void MaterializeMixedHit(in RawHit hit, float rayTime, Medium? rayMedium, out ShapeIntersection si)
    {
        switch (hit.HitKind)
        {
            case HIT_MIXED_TRI:
            {
                PrimRef pr = hit.BestMixedRef;
                TriMeshBatch b = pr.Kind() == KIND_TRI ? opaqueTriBatches[pr.SrcIdx()] : alphaTriBatches[pr.SrcIdx()];
                int triIdx = b.GetTriIndex(pr.ElemIndex);
                si.tHit = hit.BestTriTi.t;
                si.intr = Triangle.InteractionFromIntersection(
                    b.Mesh, triIdx, hit.BestTriTi, rayTime, -hit.LocalDir);
                Light? areaLight = b.GetAreaLight(pr.ElemIndex);
                if (b.HasMediumInterface)
                {
                    MediumInterface? mi = b.MediumInterface;
                    si.intr.SetIntersectionProperties(b.Material, areaLight, in mi, rayMedium);
                }
                else
                {
                    MediumInterface? noMi = null;
                    si.intr.SetIntersectionProperties(b.Material, areaLight, in noMi, rayMedium);
                }
                return;
            }

            case HIT_MIXED_QUAD:
            {
                PrimRef pr = hit.BestMixedRef;
                QuadMeshBatch b = quadBatches[pr.SrcIdx()];
                int blpIdx = b.GetBlpIndex(pr.ElemIndex);
                si.tHit = hit.BestBlpIsect.t;
                si.intr = BilinearPatch.InteractionFromIntersection(
                    b.Mesh, blpIdx, hit.BestBlpIsect.uv, rayTime, -hit.LocalDir);
                Light? areaLight = b.GetAreaLight(pr.ElemIndex);
                if (b.HasMediumInterface)
                {
                    MediumInterface? mi = b.MediumInterface;
                    si.intr.SetIntersectionProperties(b.Material, areaLight, in mi, rayMedium);
                }
                else
                {
                    MediumInterface? noMi = null;
                    si.intr.SetIntersectionProperties(b.Material, areaLight, in noMi, rayMedium);
                }
                return;
            }

            case HIT_MIXED_CURVE:
            {
                ref readonly HotCurveHit ch = ref hit.BestCurveHit;
                PrimRef pr = hit.BestMixedRef;
                int parentIdx = pr.SrcIdx();
                ref readonly CurveParentSegment seg = ref mixedCurveParents![parentIdx];
                seg.GetURange(pr.ElemIndex, out float uMin, out float uMax);
                CurveStyle style = curveStyles[seg.StyleIdx];

                float u = Math.Clamp(Lerp(ch.SegS, uMin, uMax), uMin, uMax);
                float ptCurveDist = MathF.Sqrt(ch.PtCurveDist2);
                float edgeFunc = ch.Dpcdw.x * -ch.Pc.y + ch.Pc.x * ch.Dpcdw.y;
                float v = (edgeFunc > 0f) ? 0.5f + ptCurveDist / ch.HitWidth : 0.5f - ptCurveDist / ch.HitWidth;

                Span<Point3f> parentCp = [seg.Cp0, seg.Cp1, seg.Cp2, seg.Cp3];
                EvaluateCubicBezier(parentCp, u, out Vector3f dpdu);
                CHECK(new Vector3f(0, 0, 0) != dpdu);

                Vector3f dpduPlane = new(Dot(ch.Ex, dpdu), Dot(ch.Ey, dpdu), Dot(ch.Ez, dpdu));
                Vector3f dpdvPlane = Normalize(new Vector3f(-dpduPlane.y, dpduPlane.x, 0f)) * ch.HitWidth;
                if (style.Type == CurveType.Cylinder)
                {
                    float rad = Radians(Lerp(v, -90f, 90f));
                    Vector3f axis = Normalize(dpduPlane);
                    dpdvPlane = dpdvPlane * MathF.Cos(rad) + Cross(axis, dpdvPlane) * MathF.Sin(rad);
                }
                Vector3f dpdv = ch.Ex * dpdvPlane.x + ch.Ey * dpdvPlane.y + ch.Ez * dpdvPlane.z;

                Point3f pHit = hit.LocalOrigin + hit.LocalDir * ch.THit;
                Vector3f pError = new(ch.HitWidth, ch.HitWidth, ch.HitWidth);
                if (!style.IsIdentityTransform)
                    pError += Gamma(3) * Abs(new Vector3f(pHit));
                Point3fi pi = new(pHit, pError);
                si.tHit = ch.THit;
                si.intr = new SurfaceInteraction(pi, new Point2f(u, v), -ch.Ez, dpdu, dpdv,
                                                 new Normal3f(), new Normal3f(), rayTime,
                                                 style.ReverseOrientation);
                if (style.HasMediumInterface)
                {
                    MediumInterface? mi = style.MediumInterface;
                    si.intr.SetIntersectionProperties(style.Material, null, in mi, rayMedium);
                }
                else
                {
                    MediumInterface? noMi = null;
                    si.intr.SetIntersectionProperties(style.Material, null, in noMi, rayMedium);
                }
                return;
            }

            default:
                si = default;
                return;
        }
    }

    // ---- Unlocked Any-Hit Shadow Ray IntersectP (Zero SurfaceInteraction, Immediate Early Exit) ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public bool IntersectP(in Ray ray, float tMax)
    {
        if (nNodes == 0 || !(tMax > 0f))
            return false;
        if (smallAlphaCount != 0)
            return IntersectSmallAlphaP(in ray, tMax);
        float invX = 1f / ray.d.x, invY = 1f / ray.d.y, invZ = 1f / ray.d.z;
        bool fastSlab = MathF.Abs(invX) < 1e18f && MathF.Abs(invY) < 1e18f && MathF.Abs(invZ) < 1e18f;
        if (rootIsLeafOnly)
        {
            return fastSlab
                ? IntersectPRootLeafOnly<FastSlab>(in ray, tMax, invX, invY, invZ)
                : IntersectPRootLeafOnly<SlowSlab>(in ray, tMax, invX, invY, invZ);
        }
        if (fastSlab)
            return IntersectPCore<FastSlab>(in ray, tMax, invX, invY, invZ);
        return IntersectPCore<SlowSlab>(in ray, tMax, invX, invY, invZ);
    }

    // Stackless any-hit shadow traversal when the 8-wide root has only leaf children.
    [SkipLocalsInit]
    private bool IntersectPRootLeafOnly<TSlab>(in Ray ray, float tMax, float invX, float invY, float invZ)
        where TSlab : struct
    {
        float rayOx = ray.o.x, rayOy = ray.o.y, rayOz = ray.o.z;
        nint qxNear = invX < 0f ? 24 : 0, qxFar = 24 - qxNear;
        nint qyNear = invY < 0f ? 32 : 8, qyFar = 40 - qyNear;
        nint qzNear = invZ < 0f ? 40 : 16, qzFar = 56 - qzNear;

        Vector256<float> vZero = Vector256<float>.Zero;
        Vector256<float> vInf = Vector256.Create(float.PositiveInfinity);
        Vector256<float> vPad = Vector256.Create(1f + 2f * Gamma(3));
        float slabTMax = float.IsPositiveInfinity(tMax) ? float.PositiveInfinity : NextFloatUp(tMax);
        Vector256<float> vSlabTMax = Vector256.Create(slabTMax);

        MBVH8Node* node = mbvhNodes;
        byte* qBase = node->QMinX;
        uint hitMask;
        if (typeof(TSlab) == typeof(FastSlab))
        {
            // Watertight direct reconstruction: (fma(q, scale, orig) - rayO) * invDir
            Vector256<float> vOrgX = Vector256.Create(rayOx);
            Vector256<float> vOrgY = Vector256.Create(rayOy);
            Vector256<float> vOrgZ = Vector256.Create(rayOz);
            Vector256<float> vInvX = Vector256.Create(invX);
            Vector256<float> vInvY = Vector256.Create(invY);
            Vector256<float> vInvZ = Vector256.Create(invZ);
            Vector256<float> vOrigX = Vector256.Create(node->Origin[0]);
            Vector256<float> vSclX = Vector256.Create(node->Scale[0]);
            Vector256<float> vOrigY = Vector256.Create(node->Origin[1]);
            Vector256<float> vSclY = Vector256.Create(node->Scale[1]);
            Vector256<float> vOrigZ = Vector256.Create(node->Origin[2]);
            Vector256<float> vSclZ = Vector256.Create(node->Scale[2]);
            Vector256<float> t0x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxNear), vSclX, vOrigX), vOrgX), vInvX);
            Vector256<float> t1x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxFar), vSclX, vOrigX), vOrgX), vInvX);
            Vector256<float> t0y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyNear), vSclY, vOrigY), vOrgY), vInvY);
            Vector256<float> t1y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyFar), vSclY, vOrigY), vOrgY), vInvY);
            Vector256<float> t0z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzNear), vSclZ, vOrigZ), vOrgZ), vInvZ);
            Vector256<float> t1z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzFar), vSclZ, vOrigZ), vOrgZ), vInvZ);

            Vector256<float> tMinV = Avx.Max(t0z, Avx.Max(t0y, Avx.Max(t0x, vZero)));
            Vector256<float> tMaxV = Avx.Multiply(Avx.Min(t1z, Avx.Min(t1y, Avx.Min(t1x, vInf))), vPad);
            Vector256<float> hitV = Avx.And(
                Avx.Compare(tMinV, tMaxV, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling),
                Avx.Compare(tMinV, vSlabTMax, FloatComparisonMode.OrderedLessThanNonSignaling));
            hitMask = (uint)Avx.MoveMask(hitV) & node->ValidMask;
        }
        else
        {
            hitMask = TestNodeSlowSlab(node, qBase, qxNear, qxFar, qyNear, qyFar, qzNear, qzFar,
                                       rayOx, rayOy, rayOz, invX, invY, invZ,
                                       vZero, vInf, vPad, vSlabTMax, out _);
        }

        if (hitMask == 0)
        {
            GC.KeepAlive(this);
            return false;
        }

        Unsafe.SkipInit(out RayTriPrecomp triPrecomp);
        if (hasTri8)
            triPrecomp = MakeRayTriPrecomp(in ray);
        Unsafe.SkipInit(out CurveRayPrecomp curvePrecomp);
        float curveZMax = 0f;
        bool curvePrecompReady = false;

        bool hit = false;
        while (hitMask != 0)
        {
            int ii = BitOperations.TrailingZeroCount(hitMask);
            hitMask &= hitMask - 1;
            int curIdx = node->Child[ii];
            byte curType = node->ChildType[ii];
            byte curTag = (byte)(curType & 0x0F);

            if (curTag == TAG_TRI8_SINGLE)
            {
                if (IntersectTri8Any(tri8Verts + (nint)curIdx, curType >> 4, in ray, in triPrecomp, tMax))
                {
                    hit = true;
                    break;
                }
            }
            else if (curTag == TAG_TRI8_MULTI)
            {
                if (IntersectTri8MultiAny(tri8Verts, tri8MultiLeaves[curIdx], in ray, in triPrecomp, tMax))
                {
                    hit = true;
                    break;
                }
            }
            else if (curTag == TAG_GENERIC_LEAF)
            {
                HotRangeLeaf gl = genericLeaves[curIdx];
                for (int i = 0; i < gl.Count; ++i)
                {
                    if (IntersectMixedPrimAny(genericPrimRefs[(nint)(gl.First + i)], in ray, tMax))
                    {
                        hit = true;
                        break;
                    }
                }
                if (hit)
                    break;
            }
            else if (curTag == TAG_TRI8_ALPHA_SINGLE)
            {
                if (IntersectTri8AlphaAny(tri8AlphaVerts + (nint)curIdx, tri8AlphaLanes + ((nint)curIdx << 3),
                                          curType >> 4, in ray, in triPrecomp, tMax))
                {
                    hit = true;
                    break;
                }
            }
            else if (curTag == TAG_TRI8_ALPHA_MULTI)
            {
                Tri8MultiLeaf ml = tri8AlphaMultiLeaves[curIdx];
                for (int b = 0; b < ml.NumBlocks; ++b)
                {
                    int blkIdx = ml.FirstBlock + b;
                    int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
                    if (IntersectTri8AlphaAny(tri8AlphaVerts + (nint)blkIdx, tri8AlphaLanes + ((nint)blkIdx << 3),
                                              cnt, in ray, in triPrecomp, tMax))
                    {
                        hit = true;
                        break;
                    }
                }
                if (hit)
                    break;
            }
            else if (curTag == TAG_CURVE_SINGLE || curTag == TAG_CURVE_MULTI)
            {
                if (!curvePrecompReady)
                {
                    curvePrecomp = MakeCurveRayPrecomp(in ray);
                    curveZMax = curvePrecomp.RayLen * tMax;
                    curvePrecompReady = true;
                }
                int first = curIdx;
                int cnt = curTag == TAG_CURVE_SINGLE ? (curType >> 4) : 0;
                if (cnt == 0)
                {
                    HotRangeLeaf rl = hotCurveMultiLeaves[curIdx];
                    first = rl.First;
                    cnt = rl.Count;
                }
                HotCurve* hcPtr = hotCurves + (nint)first;
                for (int i = 0; i < cnt; ++i)
                {
                    if (i + 1 < cnt)
                        Sse.Prefetch0(hcPtr + i + 1);
                    if (IntersectHotCurveAny(hcPtr + i, in curvePrecomp, curveZMax))
                    {
                        hit = true;
                        break;
                    }
                }
                if (hit)
                    break;
            }
            else if (curTag == TAG_QUAD_SINGLE || curTag == TAG_QUAD_MULTI)
            {
                int first = curIdx;
                int cnt = curTag == TAG_QUAD_SINGLE ? (curType >> 4) : 0;
                if (cnt == 0)
                {
                    HotRangeLeaf rl = hotQuadMultiLeaves[curIdx];
                    first = rl.First;
                    cnt = rl.Count;
                }
                for (int i = 0; i < cnt; ++i)
                {
                    HotQuad* q = hotQuads + (nint)(first + i);
                    if (i + 1 < cnt)
                        Sse.Prefetch0(q + 1);
                    if (BilinearPatch.IntersectBilinearPatchP(in ray, tMax, q->P00, q->P10, q->P01, q->P11))
                    {
                        hit = true;
                        break;
                    }
                }
                if (hit)
                    break;
            }
            else if (curTag == TAG_INSTANCE_SINGLE || curTag == TAG_INSTANCE_MULTI)
            {
                int first = curIdx;
                int cnt = curTag == TAG_INSTANCE_SINGLE ? (curType >> 4) : 0;
                if (cnt == 0)
                {
                    HotRangeLeaf rl = hotInstMultiLeaves[curIdx];
                    first = rl.First;
                    cnt = rl.Count;
                }
                for (int i = 0; i < cnt; ++i)
                {
                    ref readonly HotInstanceEntry inst = ref instances[hotInstIndices[first + i]];
                    float instTMax = tMax;
                    Ray instRay = inst.RenderFromPrimitive.ApplyInverse(in ray, ref instTMax);
                    if (inst.ChildTree.IntersectP(in instRay, instTMax))
                    {
                        hit = true;
                        break;
                    }
                }
                if (hit)
                    break;
            }
        }
        GC.KeepAlive(this);
        return hit;
    }

    [SkipLocalsInit]
    private bool IntersectPCore<TSlab>(in Ray ray, float tMax, float invX, float invY, float invZ)
        where TSlab : struct
    {
        float rayOx = ray.o.x, rayOy = ray.o.y, rayOz = ray.o.z;
        nint qxNear = invX < 0f ? 24 : 0, qxFar = 24 - qxNear;
        nint qyNear = invY < 0f ? 32 : 8, qyFar = 40 - qyNear;
        nint qzNear = invZ < 0f ? 40 : 16, qzFar = 56 - qzNear;

        Vector256<float> vZero = Vector256<float>.Zero;
        Vector256<float> vInf = Vector256.Create(float.PositiveInfinity);
        Vector256<float> vPad = Vector256.Create(1f + 2f * Gamma(3));
        Vector256<float> vOrgX = Vector256.Create(rayOx);
        Vector256<float> vOrgY = Vector256.Create(rayOy);
        Vector256<float> vOrgZ = Vector256.Create(rayOz);
        Vector256<float> vInvX = Vector256.Create(invX);
        Vector256<float> vInvY = Vector256.Create(invY);
        Vector256<float> vInvZ = Vector256.Create(invZ);
        float slabTMax = float.IsPositiveInfinity(tMax) ? float.PositiveInfinity : NextFloatUp(tMax);
        Vector256<float> vSlabTMax = Vector256.Create(slabTMax);

        Unsafe.SkipInit(out RayTriPrecomp triPrecomp);
        if (hasTri8)
            triPrecomp = MakeRayTriPrecomp(in ray);

        Unsafe.SkipInit(out CurveRayPrecomp curvePrecomp);
        float curveZMax = 0f;
        bool curvePrecompReady = false;

        Span<int> stackIdx = stackalloc int[256];
        Span<byte> stackType = stackalloc byte[256];
        int sp = 0;

        int curIdx = 0;
        byte curType = MakeChildType(TAG_INTERIOR, 0);

        while (true)
        {
            byte curTag = (byte)(curType & 0x0F);
            if (curTag == TAG_INTERIOR)
            {
                MBVH8Node* node = mbvhNodes + (nint)curIdx;
                byte* qBase = node->QMinX;

                uint hitMask;
                if (typeof(TSlab) == typeof(FastSlab))
                {
                    // Watertight direct reconstruction: (fma(q, scale, orig) - rayO) * invDir
                    Vector256<float> vOrigX = Vector256.Create(node->Origin[0]);
                    Vector256<float> vSclX = Vector256.Create(node->Scale[0]);
                    Vector256<float> vOrigY = Vector256.Create(node->Origin[1]);
                    Vector256<float> vSclY = Vector256.Create(node->Scale[1]);
                    Vector256<float> vOrigZ = Vector256.Create(node->Origin[2]);
                    Vector256<float> vSclZ = Vector256.Create(node->Scale[2]);
                    Vector256<float> t0x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxNear), vSclX, vOrigX), vOrgX), vInvX);
                    Vector256<float> t1x = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qxFar), vSclX, vOrigX), vOrgX), vInvX);
                    Vector256<float> t0y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyNear), vSclY, vOrigY), vOrgY), vInvY);
                    Vector256<float> t1y = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qyFar), vSclY, vOrigY), vOrgY), vInvY);
                    Vector256<float> t0z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzNear), vSclZ, vOrigZ), vOrgZ), vInvZ);
                    Vector256<float> t1z = Avx.Multiply(Avx.Subtract(Fma.MultiplyAdd(LoadQ8(qBase + qzFar), vSclZ, vOrigZ), vOrgZ), vInvZ);

                    Vector256<float> tMinV = Avx.Max(t0z, Avx.Max(t0y, Avx.Max(t0x, vZero)));
                    Vector256<float> tMaxV = Avx.Multiply(Avx.Min(t1z, Avx.Min(t1y, Avx.Min(t1x, vInf))), vPad);
                    Vector256<float> hitV = Avx.And(
                        Avx.Compare(tMinV, tMaxV, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling),
                        Avx.Compare(tMinV, vSlabTMax, FloatComparisonMode.OrderedLessThanNonSignaling));
                    hitMask = (uint)Avx.MoveMask(hitV) & node->ValidMask;
                }
                else
                {
                    hitMask = TestNodeSlowSlab(node, qBase, qxNear, qxFar, qyNear, qyFar, qzNear, qzFar,
                                               rayOx, rayOy, rayOz, invX, invY, invZ,
                                               vZero, vInf, vPad, vSlabTMax, out _);
                }

                if (hitMask != 0)
                {
                    int i0 = BitOperations.TrailingZeroCount(hitMask);
                    hitMask &= hitMask - 1;
                    if (hitMask == 0)
                    {
                        curIdx = node->Child[i0];
                        curType = node->ChildType[i0];
                        PrefetchChild(curIdx, curType);
                        continue;
                    }

                    stackIdx = ReserveChildren(stackIdx, sp);
                    stackType = ReserveChildren(stackType, sp);
                    // Prioritize leaf children first for faster shadow-ray early exit
                    int chosen = i0;
                    byte chosenType = node->ChildType[i0];
                    bool chosenIsLeaf = (chosenType & 0x0F) != TAG_INTERIOR;
                    while (hitMask != 0)
                    {
                        int ii = BitOperations.TrailingZeroCount(hitMask);
                        hitMask &= hitMask - 1;
                        byte t = node->ChildType[ii];
                        if (!chosenIsLeaf && (t & 0x0F) != TAG_INTERIOR)
                        {
                            stackIdx[sp] = node->Child[chosen];
                            stackType[sp] = chosenType;
                            ++sp;
                            chosen = ii;
                            chosenType = t;
                            chosenIsLeaf = true;
                        }
                        else
                        {
                            stackIdx[sp] = node->Child[ii];
                            stackType[sp] = t;
                            ++sp;
                        }
                    }
                    curIdx = node->Child[chosen];
                    curType = chosenType;
                    PrefetchChild(curIdx, curType);
                    continue;
                }
            }
            else
            {
                if (sp > 0)
                    PrefetchChild(stackIdx[sp - 1], stackType[sp - 1]);

                if (curTag == TAG_TRI8_SINGLE)
                {
                    if (IntersectTri8Any(tri8Verts + (nint)curIdx, curType >> 4, in ray, in triPrecomp, tMax))
                        goto Hit;
                }
                else if (curTag == TAG_TRI8_MULTI)
                {
                    if (IntersectTri8MultiAny(tri8Verts, tri8MultiLeaves[curIdx], in ray, in triPrecomp, tMax))
                        goto Hit;
                }
                else if (curTag == TAG_TRI8_ALPHA_SINGLE)
                {
                    if (IntersectTri8AlphaAny(tri8AlphaVerts + (nint)curIdx, tri8AlphaLanes + ((nint)curIdx << 3),
                                              curType >> 4, in ray, in triPrecomp, tMax))
                        goto Hit;
                }
                else if (curTag == TAG_TRI8_ALPHA_MULTI)
                {
                    Tri8MultiLeaf ml = tri8AlphaMultiLeaves[curIdx];
                    for (int b = 0; b < ml.NumBlocks; ++b)
                    {
                        int blkIdx = ml.FirstBlock + b;
                        int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
                        if (IntersectTri8AlphaAny(tri8AlphaVerts + (nint)blkIdx, tri8AlphaLanes + ((nint)blkIdx << 3),
                                                  cnt, in ray, in triPrecomp, tMax))
                            goto Hit;
                    }
                }
                else if (curTag == TAG_CURVE_SINGLE || curTag == TAG_CURVE_MULTI)
                {
                    if (!curvePrecompReady)
                    {
                        curvePrecomp = MakeCurveRayPrecomp(in ray);
                        curveZMax = curvePrecomp.RayLen * tMax;
                        curvePrecompReady = true;
                    }
                    int first = curIdx;
                    int cnt = curTag == TAG_CURVE_SINGLE ? (curType >> 4) : 0;
                    if (cnt == 0)
                    {
                        HotRangeLeaf rl = hotCurveMultiLeaves[curIdx];
                        first = rl.First;
                        cnt = rl.Count;
                    }
                    HotCurve* hcPtr = hotCurves + (nint)first;
                    for (int i = 0; i < cnt; ++i)
                    {
                        if (i + 1 < cnt)
                            Sse.Prefetch0(hcPtr + i + 1);
                        if (IntersectHotCurveAny(hcPtr + i, in curvePrecomp, curveZMax))
                            goto Hit;
                    }
                }
                else if (curTag == TAG_QUAD_SINGLE || curTag == TAG_QUAD_MULTI)
                {
                    int first = curIdx;
                    int cnt = curTag == TAG_QUAD_SINGLE ? (curType >> 4) : 0;
                    if (cnt == 0)
                    {
                        HotRangeLeaf rl = hotQuadMultiLeaves[curIdx];
                        first = rl.First;
                        cnt = rl.Count;
                    }
                    for (int i = 0; i < cnt; ++i)
                    {
                        HotQuad* q = hotQuads + (nint)(first + i);
                        if (i + 1 < cnt)
                            Sse.Prefetch0(q + 1);
                        if (BilinearPatch.IntersectBilinearPatchP(in ray, tMax, q->P00, q->P10, q->P01, q->P11))
                            goto Hit;
                    }
                }
                else if (curTag == TAG_INSTANCE_SINGLE || curTag == TAG_INSTANCE_MULTI)
                {
                    int first = curIdx;
                    int cnt = curTag == TAG_INSTANCE_SINGLE ? (curType >> 4) : 0;
                    if (cnt == 0)
                    {
                        HotRangeLeaf rl = hotInstMultiLeaves[curIdx];
                        first = rl.First;
                        cnt = rl.Count;
                    }
                    for (int i = 0; i < cnt; ++i)
                    {
                        ref readonly HotInstanceEntry inst = ref instances[hotInstIndices[first + i]];
                        float instTMax = tMax;
                        Ray instRay = inst.RenderFromPrimitive.ApplyInverse(in ray, ref instTMax);
                        if (inst.ChildTree.IntersectP(in instRay, instTMax))
                            goto Hit;
                    }
                }
                else if (curTag == TAG_GENERIC_LEAF)
                {
                    HotRangeLeaf gl = genericLeaves[curIdx];
                    for (int i = 0; i < gl.Count; ++i)
                    {
                        if (IntersectMixedPrimAny(genericPrimRefs[(nint)(gl.First + i)], in ray, tMax))
                            goto Hit;
                    }
                }
            }

            if (sp == 0)
            {
                GC.KeepAlive(this);
                return false;
            }
            --sp;
            curIdx = stackIdx[sp];
            curType = stackType[sp];
        }

    Hit:
        GC.KeepAlive(this);
        return true;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.NoInlining)]
    private bool IntersectMixedPrimAny(PrimRef pr, in Ray ray, float tMax)
    {
        byte kind = pr.Kind();
        switch (kind)
        {
            case KIND_GENERIC:
                return genericPrimitives[pr.ElemIndex].IntersectP(in ray, tMax);

            case KIND_TRI:
            case KIND_TRI_ALPHA:
            {
                TriMeshBatch b = kind == KIND_TRI ? opaqueTriBatches[pr.SrcIdx()] : alphaTriBatches[pr.SrcIdx()];
                int triIdx = b.GetTriIndex(pr.ElemIndex);
                long vi = (long)triIdx * 3;
                int v0 = b.Mesh.vertexIndices[vi], v1 = b.Mesh.vertexIndices[vi + 1], v2 = b.Mesh.vertexIndices[vi + 2];
                Point3f p0 = b.Mesh.p[v0], p1 = b.Mesh.p[v1], p2 = b.Mesh.p[v2];
                TriangleIntersection? ti = Triangle.IntersectTriangle(in ray, tMax, p0, p1, p2);
                if (!ti.HasValue) return false;
                if (b.Alpha != null)
                {
                    Point2f uv0 = b.Mesh.uv != null ? b.Mesh.uv[v0] : new Point2f(0f, 0f);
                    Point2f uv1 = b.Mesh.uv != null ? b.Mesh.uv[v1] : new Point2f(1f, 0f);
                    Point2f uv2 = b.Mesh.uv != null ? b.Mesh.uv[v2] : new Point2f(1f, 1f);
                    Point2f uvHit = ti.Value.b0 * uv0 + ti.Value.b1 * uv1 + ti.Value.b2 * uv2;
                    Point3f pHit = ti.Value.b0 * p0 + ti.Value.b1 * p1 + ti.Value.b2 * p2;
                    TextureEvalContext ctx = new() { p = pHit, uv = uvHit };
                    if (b.Mesh.faceIndices != null)
                        ctx.faceIndex = b.Mesh.faceIndices[triIdx];
                    float a = b.Alpha.Evaluate(in ctx);
                    if (a < 1f)
                    {
                        Float u = (a <= 0f) ? (Float)1 : HashFloat(ray.o, ray.d, ti.Value.t);
                        if (u > a) return false;
                    }
                }
                return true;
            }

            case KIND_QUAD:
            {
                QuadMeshBatch b = quadBatches[pr.SrcIdx()];
                int blpIdx = b.GetBlpIndex(pr.ElemIndex);
                long vi = (long)blpIdx * 4;
                Point3f[] pts = b.Mesh.p;
                int[] indices = b.Mesh.vertexIndices;
                return BilinearPatch.IntersectBilinearPatchP(
                    in ray, tMax, pts[indices[vi]], pts[indices[vi + 1]], pts[indices[vi + 2]], pts[indices[vi + 3]]);
            }

            case KIND_CURVE:
            {
                if (mixedCurveParents == null)
                    return false;
                ref readonly CurveParentSegment seg = ref mixedCurveParents[pr.SrcIdx()];
                seg.GetURange(pr.ElemIndex, out float uMin, out float uMax);
                Span<Point3f> parentCp = [seg.Cp0, seg.Cp1, seg.Cp2, seg.Cp3];
                Array4<Point3f> subCp = CubicBezierControlPoints(parentCp, uMin, uMax);
                HotCurve hc = new()
                {
                    X0 = subCp[0].x, X1 = subCp[1].x, X2 = subCp[2].x, X3 = subCp[3].x,
                    Y0 = subCp[0].y, Y1 = subCp[1].y, Y2 = subCp[2].y, Y3 = subCp[3].y,
                    Z0 = subCp[0].z, Z1 = subCp[1].z, Z2 = subCp[2].z, Z3 = subCp[3].z,
                    W0 = Lerp(uMin, seg.W0, seg.W1),
                    W1 = Lerp(uMax, seg.W0, seg.W1),
                    MaxWidthEps = seg.MaxWidthEps,
                    MetaIdx = 0
                };
                CurveRayPrecomp cp = MakeCurveRayPrecomp(in ray);
                return IntersectHotCurveAny(&hc, in cp, cp.RayLen * tMax);
            }

            case KIND_INSTANCE:
            {
                ref readonly HotInstanceEntry inst = ref instances[pr.ElemIndex];
                float instTMax = tMax;
                Ray instRay = inst.RenderFromPrimitive.ApplyInverse(in ray, ref instTMax);
                return inst.ChildTree.IntersectP(in instRay, instTMax);
            }

            default:
                return false;
        }
    }
}

#endif
