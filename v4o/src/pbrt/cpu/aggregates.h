// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_CPU_AGGREGATES_H
#define PBRT_CPU_AGGREGATES_H

#include <pbrt/pbrt.h>

#include <pbrt/cpu/primitive.h>
#include <pbrt/util/error.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/transform.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <string>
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

inline bool IsRigidUniformScale(const Transform &t, float *outScale) {
    const SquareMatrix<4> &m = t.GetMatrix();
    if (m[3][0] != 0.f || m[3][1] != 0.f || m[3][2] != 0.f || m[3][3] != 1.f)
        return false;
    Vector3f c0(m[0][0], m[1][0], m[2][0]);
    Vector3f c1(m[0][1], m[1][1], m[2][1]);
    Vector3f c2(m[0][2], m[1][2], m[2][2]);
    float s0 = LengthSquared(c0);
    float s1 = LengthSquared(c1);
    float s2 = LengthSquared(c2);
    if (!(s0 > 0.f))
        return false;
    float tol = 1e-5f * s0;
    if (std::abs(s0 - s1) > tol || std::abs(s0 - s2) > tol)
        return false;
    if (std::abs(Dot(c0, c1)) > tol || std::abs(Dot(c0, c2)) > tol ||
        std::abs(Dot(c1, c2)) > tol)
        return false;
    *outScale = std::sqrt(s0);
    return true;
}

// Interned per-state metadata for directly parsed eligible static curves
struct DirectCurveState {
    const Transform *renderFromObject = nullptr;
    const Transform *objectFromRender = nullptr;
    int materialIndex = -1;
    std::string materialName;
    float uniformScale = 1.f;
    bool reverseOrientation = false;
    bool isIdentityTransform = true;
    FileLoc loc;
};

// Compact 64-byte cubic Bezier parent curve (replaces ParsedParameter/ShapeSceneEntity/CurveCommon/Curve)
struct alignas(64) DirectCurveParent {
    Point3f cpObj[4];
    float width0;
    float width1;
    uint32_t stateIdx;
    uint8_t splitDepth;  // 0..7
    uint8_t isCylinder;  // 0 = Flat, 1 = Cylinder
    uint8_t _pad[2];
};
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(DirectCurveParent) == 64, "DirectCurveParent must be 64 bytes");
#endif

// Segmented growth-copy-free container of DirectCurveParent entries + interned states
struct DirectCurveBatch {
    static constexpr size_t kChunkShift = 16;  // 65,536 parents/chunk = 4 MiB
    static constexpr size_t kChunkSize = size_t(1) << kChunkShift;
    static constexpr size_t kChunkMask = kChunkSize - 1;

    // One record per contiguous group of curves. The parser counts earlier
    // static shapes. Scene construction converts this to a primitive offset.
    struct Run {
        size_t firstSegment, regularOffset;
    };
    std::vector<Run> runs;
    std::vector<DirectCurveState> states;
    std::vector<std::unique_ptr<DirectCurveParent[]>> chunks;
    size_t count = 0;
    size_t totalSegments = 0;
    int8_t uniformSplitDepth = -1;  // -1 = empty, 0..7 = uniform, -2 = mixed

    DirectCurveBatch() = default;
    DirectCurveBatch(const DirectCurveBatch &) = delete;
    DirectCurveBatch &operator=(const DirectCurveBatch &) = delete;
    DirectCurveBatch(DirectCurveBatch &&other) noexcept
        : runs(std::move(other.runs)),
          states(std::move(other.states)),
          chunks(std::move(other.chunks)),
          count(other.count),
          totalSegments(other.totalSegments),
          uniformSplitDepth(other.uniformSplitDepth) {
        other.count = 0;
        other.totalSegments = 0;
        other.uniformSplitDepth = -1;
    }
    DirectCurveBatch &operator=(DirectCurveBatch &&other) noexcept {
        if (this != &other) {
            runs = std::move(other.runs);
            states = std::move(other.states);
            chunks = std::move(other.chunks);
            count = other.count;
            totalSegments = other.totalSegments;
            uniformSplitDepth = other.uniformSplitDepth;
            other.count = 0;
            other.totalSegments = 0;
            other.uniformSplitDepth = -1;
        }
        return *this;
    }

    bool Empty() const { return count == 0; }
    size_t Size() const { return count; }
    size_t TotalSegments() const { return totalSegments; }

    void BeginRun(size_t regularOffset) {
        if (runs.empty() || runs.back().regularOffset != regularOffset)
            runs.push_back({totalSegments, regularOffset});
    }

    // Keep compact curve IDs independent of the order in which the
    // primitives enter the accelerator.
    size_t RegularPosition(size_t i) const {
        auto next = std::upper_bound(runs.begin(), runs.end(), i,
                                     [](size_t i, Run r) { return i < r.regularOffset; });
        return i + (next == runs.end() ? totalSegments : next->firstSegment);
    }

    size_t SegmentPosition(size_t i) const {
        auto next = std::upper_bound(runs.begin(), runs.end(), i,
                                     [](size_t i, Run r) { return i < r.firstSegment; });
        DCHECK(next != runs.begin());
        return i + (next - 1)->regularOffset;
    }

    inline void PushParent(const Point3f cp[4], float w0, float w1, uint32_t stateIdx,
                           uint8_t splitDepth, uint8_t isCylinder) {
        if (runs.empty())
            BeginRun(0);
        size_t idx = count++;
        size_t ci = idx >> kChunkShift;
        if (ci >= chunks.size())
            chunks.push_back(std::make_unique<DirectCurveParent[]>(kChunkSize));
        DirectCurveParent &dst = chunks[ci][idx & kChunkMask];
        dst.cpObj[0] = cp[0];
        dst.cpObj[1] = cp[1];
        dst.cpObj[2] = cp[2];
        dst.cpObj[3] = cp[3];
        dst.width0 = w0;
        dst.width1 = w1;
        dst.stateIdx = stateIdx;
        dst.splitDepth = splitDepth;
        dst.isCylinder = isCylinder;
        dst._pad[0] = dst._pad[1] = 0;
        totalSegments += (size_t(1) << splitDepth);
        if (uniformSplitDepth == -1)
            uniformSplitDepth = int8_t(splitDepth);
        else if (uniformSplitDepth != int8_t(splitDepth))
            uniformSplitDepth = -2;
    }

    inline const DirectCurveParent &operator[](size_t idx) const {
        return chunks[idx >> kChunkShift][idx & kChunkMask];
    }

    uint32_t InternState(const DirectCurveState &st) {
        for (uint32_t i = 0; i < uint32_t(states.size()); ++i) {
            const DirectCurveState &e = states[i];
            if (e.renderFromObject == st.renderFromObject &&
                e.objectFromRender == st.objectFromRender &&
                e.materialIndex == st.materialIndex &&
                e.reverseOrientation == st.reverseOrientation &&
                e.materialName == st.materialName)
                return i;
        }
        uint32_t idx = uint32_t(states.size());
        states.push_back(st);
        return idx;
    }

    void AppendMove(DirectCurveBatch &&other, size_t regularOffset) {
        if (other.Empty())
            return;
        for (Run &r : other.runs) {
            r.firstSegment += totalSegments;
            r.regularOffset += regularOffset;
        }
        if (Empty()) {
            *this = std::move(other);
            return;
        }
        runs.insert(runs.end(), other.runs.begin(), other.runs.end());
        std::vector<uint32_t> remap(other.states.size());
        for (size_t i = 0; i < other.states.size(); ++i)
            remap[i] = InternState(other.states[i]);
        size_t n = other.count;
        for (size_t ci = 0; ci < other.chunks.size(); ++ci) {
            size_t base = ci << kChunkShift;
            size_t len = std::min(kChunkSize, n - base);
            const DirectCurveParent *src = other.chunks[ci].get();
            for (size_t j = 0; j < len; ++j) {
                const DirectCurveParent &p = src[j];
                PushParent(p.cpObj, p.width0, p.width1, remap[p.stateIdx], p.splitDepth,
                           p.isCylinder);
            }
            other.chunks[ci].reset();
        }
        other.ClearAndFree();
    }

    void ClearAndFree() {
        runs.clear();
        runs.shrink_to_fit();
        chunks.clear();
        chunks.shrink_to_fit();
        states.clear();
        states.shrink_to_fit();
        count = 0;
        totalSegments = 0;
        uniformSplitDepth = -1;
    }
};

Primitive CreateAccelerator(const std::string &name, std::vector<Primitive> prims,
                            const ParameterDictionary &parameters,
                            DirectCurveBatch directCurves = {},
                            std::vector<Material> directCurveMaterials = {});

struct DirectCurveStorage;
struct BVHBuildNode;
struct BVHBuildArena;
struct BVHBuildArenaCursor;
struct BVHPrimitive;
struct LinearBVHNode;
struct MortonPrimitive;
struct MBVH8Node;
struct MBVH8RawHit;
struct Tri8Verts;
struct Tri8Group;
struct Tri8BlockMeta;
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
                 SplitMethod splitMethod = SplitMethod::SAH,
                 DirectCurveBatch directCurves = {},
                 std::vector<Material> directCurveMaterials = {});
    ~BVHAggregate();

    static BVHAggregate *Create(std::vector<Primitive> prims,
                                const ParameterDictionary &parameters,
                                DirectCurveBatch directCurves = {},
                                std::vector<Material> directCurveMaterials = {});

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
    uint32_t buildTopParallel(BVHBuildArena &arena,
                              pstd::span<BVHPrimitive> bvhPrimitives,
                              const Bounds3f &bounds, const Bounds3f &centroidBounds,
                              int leafStopThreshold, size_t parThreshold,
                              size_t innerParThreshold, int *totalNodes,
                              std::vector<Primitive> *orderedPrims);
    uint32_t buildRecursiveSerial(BVHBuildArena &arena, BVHBuildArenaCursor &cursor,
                                  pstd::span<BVHPrimitive> bvhPrimitives,
                                  int rangeStart, const Bounds3f &bounds,
                                  const Bounds3f &centroidBounds,
                                  int leafStopThreshold, int *totalNodes,
                                  std::vector<Primitive> *orderedPrims);
    uint32_t buildHLBVH(BVHBuildArena &arena,
                        pstd::span<const BVHPrimitive> primitiveInfo,
                        std::atomic<int> *totalNodes,
                        std::vector<Primitive> &orderedPrims);
    uint32_t emitLBVH(BVHBuildArena &arena, BVHBuildArenaCursor &cursor,
                      pstd::span<const BVHPrimitive> primitiveInfo,
                      MortonPrimitive *mortonPrims, int nPrimitives, int *totalNodes,
                      std::vector<Primitive> &orderedPrims,
                      std::atomic<int> *orderedPrimsOffset, int bitIndex);
    uint32_t buildUpperSAH(BVHBuildArena &arena, BVHBuildArenaCursor &cursor,
                           std::vector<uint32_t> &treeletRoots, int start,
                           int end, std::atomic<int> *totalNodes) const;
    int flattenBVH(const BVHBuildArena &arena, uint32_t nodeIdx, int *offset);
    void buildMBVH8(BVHBuildArena &arena, uint32_t rootIdx, size_t origNumPrims,
                    const int32_t *primPerm,
                    pstd::span<const CompactTriRun> compactRuns,
                    const DirectCurveBatch *directCurves = nullptr,
                    size_t directSegCount = 0,
                    pstd::span<const uint32_t> parentSegPrefix = {},
                    pstd::span<const uint32_t> directStateMatIdx = {});
#ifdef PBRT_BVH_MBVH8
    PBRT_MBVH8_TARGET pstd::optional<ShapeIntersection> intersectMBVH8(
        const Ray &ray, Float tMax) const;
    PBRT_MBVH8_TARGET [[gnu::noinline]] bool intersectMBVH8Raw(
        const Ray &ray, Float tMax, MBVH8RawHit &hit,
        pstd::optional<ShapeIntersection> *genericSi) const;
    PBRT_MBVH8_TARGET [[gnu::noinline]] bool intersectMBVH8LeafOnlyRoot(
        const Ray &ray, Float tMax, MBVH8RawHit &hit,
        pstd::optional<ShapeIntersection> *genericSi) const;
    PBRT_MBVH8_TARGET [[gnu::noinline]] bool intersectExtendedLeafMBVH8(
        int32_t idx, uint8_t packedType, const Ray &ray, float &curTMax,
        const RayTriPrecomp &triPrecomp, MBVH8RawHit &hit,
        pstd::optional<ShapeIntersection> *genericSi) const;
    [[gnu::noinline]] static pstd::optional<ShapeIntersection> materializeMBVH8Hit(
        const Ray &ray, const MBVH8RawHit &hit,
        pstd::optional<ShapeIntersection> &genericSi);
    PBRT_MBVH8_TARGET bool intersectPMBVH8(const Ray &ray, Float tMax) const;
    PBRT_MBVH8_TARGET [[gnu::noinline]] bool intersectPMBVH8LeafOnlyRoot(
        const Ray &ray, Float tMax) const;
    PBRT_MBVH8_TARGET bool testLeafAnyMBVH8(int32_t idx, uint8_t packedType,
                                            const Ray &ray, Float tMax,
                                            const RayTriPrecomp &triPrecomp) const;
    PBRT_MBVH8_TARGET void prefetchChildMBVH8(int32_t idx, uint8_t packedType) const;
#endif
#ifndef PBRT_BVH_MBVH8_STATIC
    pstd::optional<ShapeIntersection> intersectLinear(const Ray &ray, Float tMax) const;
    bool intersectPLinear(const Ray &ray, Float tMax) const;
#endif

    // BVHAggregate Private Members
    int maxPrimsInNode;
    std::unique_ptr<DirectCurveStorage> directCurveStorage;
    std::vector<Primitive> primitives;
    SplitMethod splitMethod;
    Bounds3f rootBounds;
    LinearBVHNode *nodes = nullptr;
    std::vector<MBVH8Node, DefaultInitAllocator<MBVH8Node>> mbvhNodes;
    std::vector<Tri8Verts, DefaultInitAllocator<Tri8Verts>> tri8Verts;
    std::vector<Tri8BlockMeta, DefaultInitAllocator<Tri8BlockMeta>> tri8BlockMeta;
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
    bool rootIsLeafOnly = false;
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
    ~KdTreeAggregate();
    static KdTreeAggregate *Create(std::vector<Primitive> prims,
                                   const ParameterDictionary &parameters,
                                   DirectCurveBatch directCurves = {},
                                   std::vector<Material> directCurveMaterials = {});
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
    std::unique_ptr<DirectCurveStorage> directCurveStorage;
    std::vector<Primitive> primitives;
    std::vector<int> primitiveIndices;
    KdTreeNode *nodes;
    int nAllocedNodes, nextFreeNode;
    Bounds3f bounds;
};

}  // namespace pbrt

#endif  // PBRT_CPU_AGGREGATES_H
