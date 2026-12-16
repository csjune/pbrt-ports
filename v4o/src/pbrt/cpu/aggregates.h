// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_CPU_AGGREGATES_H
#define PBRT_CPU_AGGREGATES_H

#include <pbrt/pbrt.h>

#include <pbrt/cpu/primitive.h>
#include <pbrt/util/parallel.h>

#include <atomic>
#include <memory>
#include <type_traits>
#include <vector>

#if !defined(PBRT_FLOAT_AS_DOUBLE) && defined(__AVX2__) && defined(__FMA__)
#define PBRT_BVH_MBVH8 1
#define PBRT_BVH_MBVH8_STATIC 1
#define PBRT_MBVH8_TARGET
#elif !defined(PBRT_FLOAT_AS_DOUBLE) && defined(__x86_64__) && \
    (defined(__clang__) || defined(__GNUC__))
#define PBRT_BVH_MBVH8 1
#define PBRT_BVH_MBVH8_RUNTIME 1
#define PBRT_MBVH8_TARGET [[gnu::target("avx2,fma")]]
#endif

namespace pbrt {

// Allocator adapter that performs default-initialization (no zero-fill) on resize()
// for trivially default-constructible POD arrays populated in parallel.
template <typename T>
struct DefaultInitAllocator : std::allocator<T> {
    using Base = std::allocator<T>;
    using Base::Base;
    template <typename U>
    struct rebind {
        using other = DefaultInitAllocator<U>;
    };
    DefaultInitAllocator() noexcept = default;
    template <typename U>
    DefaultInitAllocator(const DefaultInitAllocator<U> &) noexcept {}
    template <typename U>
    void construct(U *p) noexcept(std::is_nothrow_default_constructible_v<U>) {
        ::new (static_cast<void *>(p)) U;
    }
    template <typename U, typename... Args>
    void construct(U *p, Args &&...args) {
        ::new (static_cast<void *>(p)) U(std::forward<Args>(args)...);
    }
};

Primitive CreateAccelerator(const std::string &name, std::vector<Primitive> prims,
                            const ParameterDictionary &parameters);

struct BVHBuildNode;
struct BVHPrimitive;
struct LinearBVHNode;
struct MortonPrimitive;
struct MBVH8Node;
struct Tri8Verts;
struct Tri8Group;
struct Tri8HitMeta;
struct Tri8MultiLeaf;
struct Tri8AlphaMeta;
struct Tri8AlphaMultiLeaf;
struct HotCurve;
struct HotCurveMultiLeaf;
struct HotQuad;
struct HotQuadMeta;
struct HotQuadMultiLeaf;
struct HotInstance;
struct HotInstanceMultiLeaf;
struct GenericLeaf;
struct CompactTriRun;
struct RayTriPrecomp;
class TriangleMesh;

// BVHAggregate Definition
class BVHAggregate {
  public:
    // BVHAggregate Public Types
    enum class SplitMethod { SAH, HLBVH, Middle, EqualCounts };

    // BVHAggregate Public Methods
    BVHAggregate(std::vector<Primitive> p, int maxPrimsInNode = 1,
                 SplitMethod splitMethod = SplitMethod::SAH);
    ~BVHAggregate();

    static BVHAggregate *Create(std::vector<Primitive> prims,
                                const ParameterDictionary &parameters);

    Bounds3f Bounds() const;
    pstd::optional<ShapeIntersection> Intersect(const Ray &ray, Float tMax) const;
    bool IntersectP(const Ray &ray, Float tMax) const;
    const std::vector<Primitive> &Primitives() const { return primitives; }
    bool HasCachedNullMaterial() const { return hasCachedNullMaterial; }
    bool CachedNullMaterial() const { return cachedNullMaterial; }
    bool HasMBVH8() const { return !mbvhNodes.empty(); }
    bool RetainsSimpleTriangles() const { return retainsSimpleTriangles; }
    bool RetainsAlphaOnlyTriangles() const { return retainsAlphaOnlyTriangles; }
    bool RetainsSimpleCurves() const { return retainsSimpleCurves; }
    bool RetainsStaticInstances() const { return retainsStaticInstances; }

  private:
    // BVHAggregate Private Methods
    BVHBuildNode *buildTopParallel(ThreadLocal<Allocator> &threadAllocators,
                                   pstd::span<BVHPrimitive> bvhPrimitives,
                                   const Bounds3f &bounds, const Bounds3f &centroidBounds,
                                   int leafStopThreshold, size_t parThreshold,
                                   size_t innerParThreshold, int *totalNodes,
                                   std::vector<Primitive> *orderedPrims);
    BVHBuildNode *buildRecursiveSerial(Allocator &alloc,
                                       pstd::span<BVHPrimitive> bvhPrimitives,
                                       int rangeStart, const Bounds3f &bounds,
                                       const Bounds3f &centroidBounds,
                                       int leafStopThreshold, int *totalNodes,
                                       std::vector<Primitive> *orderedPrims);
    BVHBuildNode *buildHLBVH(Allocator alloc,
                             pstd::span<const BVHPrimitive> primitiveInfo,
                             std::atomic<int> *totalNodes,
                             std::vector<Primitive> &orderedPrims);
    BVHBuildNode *emitLBVH(BVHBuildNode *&buildNodes,
                           pstd::span<const BVHPrimitive> primitiveInfo,
                           MortonPrimitive *mortonPrims, int nPrimitives, int *totalNodes,
                           std::vector<Primitive> &orderedPrims,
                           std::atomic<int> *orderedPrimsOffset, int bitIndex);
    BVHBuildNode *buildUpperSAH(Allocator alloc,
                                std::vector<BVHBuildNode *> &treeletRoots, int start,
                                int end, std::atomic<int> *totalNodes) const;
    int flattenBVH(BVHBuildNode *node, int *offset);
    void buildMBVH8(BVHBuildNode *root, size_t origNumPrims, const int32_t *primPerm,
                    pstd::span<const CompactTriRun> compactRuns);
#ifdef PBRT_BVH_MBVH8
    PBRT_MBVH8_TARGET pstd::optional<ShapeIntersection> intersectMBVH8(
        const Ray &ray, Float tMax) const;
    PBRT_MBVH8_TARGET bool intersectPMBVH8(const Ray &ray, Float tMax) const;
    PBRT_MBVH8_TARGET bool testLeafAnyMBVH8(int32_t idx, uint8_t packedType,
                                            const Ray &ray, Float tMax,
                                            const RayTriPrecomp &triPrecomp,
                                            float rayLen, float invRayLen,
                                            const Vector3f &rayEz) const;
    PBRT_MBVH8_TARGET void prefetchChildMBVH8(int32_t idx, uint8_t packedType) const;
#endif
#ifndef PBRT_BVH_MBVH8_STATIC
    pstd::optional<ShapeIntersection> intersectLinear(const Ray &ray, Float tMax) const;
    bool intersectPLinear(const Ray &ray, Float tMax) const;
#endif

    // BVHAggregate Private Members
    int maxPrimsInNode;
    std::vector<Primitive> primitives;
    SplitMethod splitMethod;
    Bounds3f rootBounds;
    LinearBVHNode *nodes = nullptr;
    std::vector<MBVH8Node, DefaultInitAllocator<MBVH8Node>> mbvhNodes;
    std::vector<Tri8Verts, DefaultInitAllocator<Tri8Verts>> tri8Verts;
    std::vector<uint32_t, DefaultInitAllocator<uint32_t>> tri8BlockMetaBase;
    std::vector<Tri8Group> tri8Groups;
    std::vector<uint32_t, DefaultInitAllocator<uint32_t>> tri8TriIndices;
    std::vector<Tri8HitMeta> tri8HitMeta;
    std::vector<Tri8MultiLeaf> tri8MultiLeaves;
    std::vector<Tri8Verts, DefaultInitAllocator<Tri8Verts>> tri8AlphaVerts;
    std::vector<Tri8AlphaMeta> tri8AlphaMeta;
    std::vector<Tri8AlphaMultiLeaf> tri8AlphaMultiLeaves;
    std::vector<HotCurve, DefaultInitAllocator<HotCurve>> hotCurves;
    std::vector<HotCurveMultiLeaf> hotCurveMultiLeaves;
    std::vector<Material> curveMaterials;
    std::vector<HotQuad, DefaultInitAllocator<HotQuad>> hotQuads;
    std::vector<HotQuadMeta> hotQuadMeta;
    std::vector<HotQuadMultiLeaf> hotQuadMultiLeaves;
    std::vector<HotInstance, DefaultInitAllocator<HotInstance>> hotInstances;
    std::vector<HotInstanceMultiLeaf> hotInstanceMultiLeaves;
    std::vector<GenericLeaf> genericLeaves;
    std::vector<int> genericPrimIndices;
    bool hasTri8 = false;
    bool hasHotCurves = false;
    bool hasCachedNullMaterial = false;
    bool cachedNullMaterial = false;
    bool retainsSimpleTriangles = true;
    bool retainsAlphaOnlyTriangles = true;
    bool retainsSimpleCurves = true;
    bool retainsStaticInstances = true;
};

struct KdTreeNode;
struct BoundEdge;

// KdTreeAggregate Definition
class KdTreeAggregate {
  public:
    // KdTreeAggregate Public Methods
    KdTreeAggregate(std::vector<Primitive> p, int isectCost = 5, int traversalCost = 1,
                    Float emptyBonus = 0.5, int maxPrims = 1, int maxDepth = -1);
    static KdTreeAggregate *Create(std::vector<Primitive> prims,
                                   const ParameterDictionary &parameters);
    pstd::optional<ShapeIntersection> Intersect(const Ray &ray, Float tMax) const;

    Bounds3f Bounds() const { return bounds; }

    bool IntersectP(const Ray &ray, Float tMax) const;
    const std::vector<Primitive> &Primitives() const { return primitives; }

  private:
    // KdTreeAggregate Private Methods
    void buildTree(int nodeNum, const Bounds3f &bounds,
                   const std::vector<Bounds3f> &primBounds,
                   pstd::span<const int> primNums, int depth,
                   std::vector<BoundEdge> edges[3], pstd::span<int> prims0,
                   pstd::span<int> prims1, int badRefines);

    // KdTreeAggregate Private Members
    int isectCost, traversalCost, maxPrims;
    Float emptyBonus;
    std::vector<Primitive> primitives;
    std::vector<int> primitiveIndices;
    KdTreeNode *nodes;
    int nAllocedNodes, nextFreeNode;
    Bounds3f bounds;
};

}  // namespace pbrt

#endif  // PBRT_CPU_AGGREGATES_H
