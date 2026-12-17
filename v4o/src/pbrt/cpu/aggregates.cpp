// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/cpu/aggregates.h>

#include <pbrt/cpu/bvh_internal.h>
#include <pbrt/interaction.h>
#include <pbrt/paramdict.h>
#include <pbrt/shapes.h>
#include <pbrt/textures.h>
#include <pbrt/util/error.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/log.h>
#include <pbrt/util/math.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/splines.h>
#include <pbrt/util/stats.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstring>
#include <limits>
#include <numeric>
#include <tuple>
#include <unordered_map>

#if defined(__GLIBC__)
#include <malloc.h>
#endif
#if defined(__linux__)
#include <sys/mman.h>
#endif

#if defined(PBRT_BVH_MBVH8) || (!defined(PBRT_FLOAT_AS_DOUBLE) && defined(__SSE2__))
#include <immintrin.h>
#endif

namespace pbrt {

#if defined(PBRT_BVH_MBVH8_STATIC)
static constexpr bool HasRuntimeAvx2Fma() { return true; }
#elif defined(PBRT_BVH_MBVH8_RUNTIME)
static inline bool HasRuntimeAvx2Fma() {
    static const bool kHasAvx2Fma =
        __builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma");
    return kHasAvx2Fma;
}
#else
static constexpr bool HasRuntimeAvx2Fma() { return false; }
#endif

STAT_MEMORY_COUNTER("Memory/BVH", treeBytes);
STAT_RATIO("BVH/Primitives per leaf node", totalPrimitives, totalLeafNodes);
STAT_COUNTER("BVH/Interior nodes", interiorNodes);
STAT_COUNTER("BVH/Leaf nodes", leafNodes);
STAT_PIXEL_COUNTER("BVH/Nodes visited", bvhNodesVisited);

// MortonPrimitive Definition
struct MortonPrimitive {
    int primitiveIndex;
    uint32_t mortonCode;
};

// LBVHTreelet Definition
struct LBVHTreelet {
    size_t startIndex, nPrimitives;
    uint32_t rootIdx = 0;
};

// BVHAggregate Utility Functions
static void RadixSort(std::vector<MortonPrimitive> *v) {
    std::vector<MortonPrimitive> tempVector(v->size());
    constexpr int bitsPerPass = 6;
    constexpr int nBits = 30;
    static_assert((nBits % bitsPerPass) == 0,
                  "Radix sort bitsPerPass must evenly divide nBits");
    constexpr int nPasses = nBits / bitsPerPass;
    for (int pass = 0; pass < nPasses; ++pass) {
        // Perform one pass of radix sort, sorting _bitsPerPass_ bits
        int lowBit = pass * bitsPerPass;
        // Set in and out vector references for radix sort pass
        std::vector<MortonPrimitive> &in = (pass & 1) ? tempVector : *v;
        std::vector<MortonPrimitive> &out = (pass & 1) ? *v : tempVector;

        // Count number of zero bits in array for current radix sort bit
        constexpr int nBuckets = 1 << bitsPerPass;
        int bucketCount[nBuckets] = {0};
        constexpr int bitMask = (1 << bitsPerPass) - 1;
        for (const MortonPrimitive &mp : in) {
            int bucket = (mp.mortonCode >> lowBit) & bitMask;
            CHECK_GE(bucket, 0);
            CHECK_LT(bucket, nBuckets);
            ++bucketCount[bucket];
        }

        // Compute starting index in output array for each bucket
        int outIndex[nBuckets];
        outIndex[0] = 0;
        for (int i = 1; i < nBuckets; ++i)
            outIndex[i] = outIndex[i - 1] + bucketCount[i - 1];

        // Store sorted values in output array
        for (const MortonPrimitive &mp : in) {
            int bucket = (mp.mortonCode >> lowBit) & bitMask;
            out[outIndex[bucket]++] = mp;
        }
    }
    // Copy final result from _tempVector_, if needed
    if (nPasses & 1)
        std::swap(*v, tempVector);
}

// BVHSplitBucket Definition
struct BVHSplitBucket {
    int count = 0;
    Bounds3f bounds;
};

// BVHPrimitive Definition (32B alignas(16) for SSE2 4-wide bounds/SAH binning)
#if !defined(PBRT_FLOAT_AS_DOUBLE)
struct alignas(16) BVHPrimitive {
    float pMin[3];
    int32_t primitiveIndex;
    float pMax[3];
    float _pad;
    BVHPrimitive() = default;
    BVHPrimitive(int32_t primitiveIndex, const Bounds3f &b)
        : pMin{b.pMin.x, b.pMin.y, b.pMin.z},
          primitiveIndex(primitiveIndex),
          pMax{b.pMax.x, b.pMax.y, b.pMax.z},
          _pad(0.f) {}
    Bounds3f Bounds() const {
        return Bounds3f(Point3f(pMin[0], pMin[1], pMin[2]),
                        Point3f(pMax[0], pMax[1], pMax[2]));
    }
    Point3f Centroid() const {
        return Point3f(.5f * pMin[0] + .5f * pMax[0], .5f * pMin[1] + .5f * pMax[1],
                       .5f * pMin[2] + .5f * pMax[2]);
    }
};
static_assert(sizeof(BVHPrimitive) == 32, "BVHPrimitive must be 32 bytes");
static_assert(alignof(BVHPrimitive) == 16, "BVHPrimitive must be 16-byte aligned");
#else
struct BVHPrimitive {
    double pMin[3];
    double pMax[3];
    int32_t primitiveIndex;
    BVHPrimitive() = default;
    BVHPrimitive(int32_t primitiveIndex, const Bounds3f &b)
        : pMin{b.pMin.x, b.pMin.y, b.pMin.z},
          pMax{b.pMax.x, b.pMax.y, b.pMax.z},
          primitiveIndex(primitiveIndex) {}
    Bounds3f Bounds() const {
        return Bounds3f(Point3f(pMin[0], pMin[1], pMin[2]),
                        Point3f(pMax[0], pMax[1], pMax[2]));
    }
    Point3f Centroid() const {
        return Point3f(.5 * pMin[0] + .5 * pMax[0], .5 * pMin[1] + .5 * pMax[1],
                       .5 * pMin[2] + .5 * pMax[2]);
    }
};
#endif
static_assert(std::is_trivially_default_constructible_v<BVHPrimitive>,
              "BVHPrimitive must be trivially default-constructible");

#if !defined(PBRT_FLOAT_AS_DOUBLE) && defined(__SSE2__)
struct alignas(16) SimdBounds {
    __m128 bMin;
    __m128 bMax;
    SimdBounds()
        : bMin(_mm_set1_ps(std::numeric_limits<float>::max())),
          bMax(_mm_set1_ps(std::numeric_limits<float>::lowest())) {}
    explicit SimdBounds(const Bounds3f &b)
        : bMin(_mm_setr_ps(b.pMin.x, b.pMin.y, b.pMin.z, 0.f)),
          bMax(_mm_setr_ps(b.pMax.x, b.pMax.y, b.pMax.z, 0.f)) {}
    inline void Union(const BVHPrimitive &bp) {
        bMin = _mm_min_ps(bMin, _mm_load_ps(bp.pMin));
        bMax = _mm_max_ps(bMax, _mm_load_ps(bp.pMax));
    }
    inline void Union(const SimdBounds &o) {
        bMin = _mm_min_ps(bMin, o.bMin);
        bMax = _mm_max_ps(bMax, o.bMax);
    }
    inline Bounds3f ToBounds3f() const {
        alignas(16) float lo[4], hi[4];
        _mm_store_ps(lo, bMin);
        _mm_store_ps(hi, bMax);
        return Bounds3f(Point3f(lo[0], lo[1], lo[2]), Point3f(hi[0], hi[1], hi[2]));
    }
    inline float SurfaceArea() const {
        __m128 d = _mm_sub_ps(bMax, bMin);
        __m128 dSwiz = _mm_shuffle_ps(d, d, _MM_SHUFFLE(3, 0, 2, 1));
        __m128 p = _mm_mul_ps(d, dSwiz);
        __m128 p1 = _mm_shuffle_ps(p, p, _MM_SHUFFLE(1, 1, 1, 1));
        __m128 p2 = _mm_movehl_ps(p, p);
        __m128 s = _mm_add_ss(_mm_add_ss(p, p1), p2);
        return 2.f * _mm_cvtss_f32(s);
    }
};
struct alignas(16) SimdSplitBucket {
    SimdBounds bounds;
    int count = 0;
};
#else
struct SimdBounds {
    Bounds3f b;
    SimdBounds() = default;
    explicit SimdBounds(const Bounds3f &bounds) : b(bounds) {}
    inline void Union(const BVHPrimitive &bp) { b = pbrt::Union(b, bp.Bounds()); }
    inline void Union(const SimdBounds &o) { b = pbrt::Union(b, o.b); }
    inline Bounds3f ToBounds3f() const { return b; }
    inline Float SurfaceArea() const { return b.SurfaceArea(); }
};
struct SimdSplitBucket {
    SimdBounds bounds;
    int count = 0;
};
#endif

// Compact 32-byte indexed BVHBuildNode (2 nodes per cache line; uint32 child indices)
struct alignas(32) BVHBuildNode {
    static constexpr uint32_t kLeafBit      = 0x80000000u;  // data1 bit 31: 1 = binary leaf
    static constexpr uint32_t kCollapseBit  = 0x80000000u;  // data0 bit 31 (interior): 1 = MBVH8 collapsed leaf
    static constexpr uint32_t kIndexMask    = bvh::kIndexMask;
    static constexpr uint32_t kKindShift    = 28;
    static constexpr uint32_t kKindMask     = 7u << kKindShift;
    static constexpr uint32_t kAuxShift     = 28;
    static constexpr uint32_t kAuxMask      = 7u << kAuxShift;

    Float pMin[3];
    uint32_t data0;
    Float pMax[3];
    uint32_t data1;

    inline Bounds3f Bounds() const {
        return Bounds3f(Point3f(pMin[0], pMin[1], pMin[2]),
                        Point3f(pMax[0], pMax[1], pMax[2]));
    }
    inline void SetBounds(const Bounds3f &b) {
        pMin[0] = b.pMin.x;
        pMin[1] = b.pMin.y;
        pMin[2] = b.pMin.z;
        pMax[0] = b.pMax.x;
        pMax[1] = b.pMax.y;
        pMax[2] = b.pMax.z;
    }

    inline void InitLeaf(int first, size_t n, const Bounds3f &b) {
        CHECK_GE(first, 0);
        SetBounds(b);
        data0 = uint32_t(first);
        data1 = kLeafBit | bvh::CheckedLeafCount(n);
        ++leafNodes;
        ++totalLeafNodes;
        totalPrimitives += n;
    }

    inline void InitInterior(int axis, uint32_t c0, uint32_t c1, const Bounds3f &b) {
        SetBounds(b);
        data0 = bvh::CheckedNodeIndex(c0) | (uint32_t(axis & 3) << kAuxShift);
        data1 = bvh::CheckedNodeIndex(c1);
        ++interiorNodes;
    }

    inline void InitInteriorPlaceholder(int axis, const Bounds3f &b) {
        SetBounds(b);
        data0 = uint32_t(axis & 3) << kAuxShift;
        data1 = 0u;
        ++interiorNodes;
    }

    inline void SetChild0(uint32_t c0) {
        data0 = (data0 & ~kIndexMask) | bvh::CheckedNodeIndex(c0);
    }
    inline void SetChild1(uint32_t c1) {
        data1 = (data1 & ~kIndexMask) | bvh::CheckedNodeIndex(c1);
    }

    inline bool IsBinaryLeaf() const { return (data1 & kLeafBit) != 0u; }
    inline int FirstPrimOffset() const { return int(data0); }
    inline int NPrimitives() const {
        return IsBinaryLeaf() ? int(data1 & kIndexMask) : 0;
    }
    inline uint32_t Child0() const { return data0 & kIndexMask; }
    inline uint32_t Child1() const { return data1 & kIndexMask; }
    inline int SplitAxis() const { return int((data0 >> kAuxShift) & 3u); }

    inline uint8_t NodeKind() const { return uint8_t((data1 >> kKindShift) & 7u); }
    inline void SetLeafKind(uint8_t kind) {
        data1 = (data1 & ~kKindMask) | (uint32_t(kind & 7u) << kKindShift);
    }
    inline void SetInteriorMeta(int subtreePrims, uint8_t kind, bool collapse) {
        uint32_t aux;
        if (collapse) {
            DCHECK_GE(subtreePrims, 1);
            DCHECK_LE(subtreePrims, 8);
            aux = uint32_t(subtreePrims - 1);
        } else {
            int bucket = (subtreePrims > 0) ? (Log2Int(subtreePrims) >> 1) : 0;
            if (bucket > 7)
                bucket = 7;
            aux = uint32_t(bucket);
        }
        data0 = (data0 & kIndexMask) | (aux << kAuxShift) |
                (collapse ? kCollapseBit : 0u);
        data1 = (data1 & kIndexMask) | (uint32_t(kind & 7u) << kKindShift);
    }
    inline bool IsMBVHLeaf() const {
        return IsBinaryLeaf() || (data0 & kCollapseBit) != 0u;
    }
    inline int LeafPrims() const {
        return IsBinaryLeaf() ? int(data1 & kIndexMask)
                              : int(((data0 >> kAuxShift) & 7u) + 1u);
    }
    inline int SubtreeSizeBucket() const {
        return IsBinaryLeaf()
                   ? ((data1 & kIndexMask) > 0 ? (Log2Int(int(data1 & kIndexMask)) >> 1)
                                               : 0)
                   : int((data0 >> kAuxShift) & 7u);
    }
    inline bool HasAtLeast1024Prims() const {
        return IsBinaryLeaf() ? (int(data1 & kIndexMask) >= 1024)
                              : (((data0 >> kAuxShift) & 7u) >= 5u);
    }
};
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(BVHBuildNode) == 32, "BVHBuildNode must be 32 bytes");
#endif
static_assert(std::is_trivially_default_constructible_v<BVHBuildNode>,
              "BVHBuildNode must be trivially default-constructible");

// Segmented lock-free indexed arena for 32B BVHBuildNodes (2 MiB demand-paged chunks)
struct BVHBuildArena {
    static constexpr uint32_t kChunkShift = 16;  // 65,536 nodes/chunk = 2 MiB
    static constexpr uint32_t kChunkSize = 1u << kChunkShift;
    static constexpr uint32_t kChunkMask = kChunkSize - 1u;
    static constexpr uint32_t kMaxChunks = 4096;  // final slot is reserved

    std::unique_ptr<BVHBuildNode *[]> chunks;
    std::unique_ptr<BVHBuildNode[]> smallChunk;
    uint32_t smallChunkCap = 0;
    std::atomic<uint32_t> numChunks{0};
    bool useSmall = false;

    BVHBuildArena(size_t estPrims, bool forceChunked) {
        if (!forceChunked && estPrims <= 1024) {
            useSmall = true;
            smallChunkCap = uint32_t(std::max<size_t>(2 * estPrims + 4, 8));
            smallChunk = std::make_unique<BVHBuildNode[]>(smallChunkCap);
        } else {
            chunks = std::make_unique<BVHBuildNode *[]>(kMaxChunks);
            std::memset(chunks.get(), 0, sizeof(BVHBuildNode *) * kMaxChunks);
        }
    }

    ~BVHBuildArena() { Release(); }
    BVHBuildArena(const BVHBuildArena &) = delete;
    BVHBuildArena &operator=(const BVHBuildArena &) = delete;

    void Release() {
        if (chunks) {
            uint32_t n = numChunks.load(std::memory_order_relaxed);
            for (uint32_t i = 0; i < n; ++i)
                delete[] chunks[i];
            chunks.reset();
            numChunks.store(0, std::memory_order_relaxed);
        }
        smallChunk.reset();
        smallChunkCap = 0;
    }

    uint32_t AllocChunk(BVHBuildNode **outPtr) {
        uint32_t ci = numChunks.fetch_add(1, std::memory_order_relaxed);
        CHECK_LT(ci, kMaxChunks);
        BVHBuildNode *blk = new BVHBuildNode[kChunkSize];
        chunks[ci] = blk;
        *outPtr = blk;
        return ci;
    }

    inline BVHBuildNode &operator[](uint32_t idx) {
        if (useSmall)
            return smallChunk[idx];
        return chunks[idx >> kChunkShift][idx & kChunkMask];
    }
    inline const BVHBuildNode &operator[](uint32_t idx) const {
        if (useSmall)
            return smallChunk[idx];
        return chunks[idx >> kChunkShift][idx & kChunkMask];
    }
};

struct BVHBuildArenaCursor {
    uint32_t cur = 0;
    uint32_t end = 0;
    BVHBuildNode *chunk = nullptr;

    inline uint32_t Alloc(BVHBuildArena &arena, BVHBuildNode **outPtr) {
        if (cur == end) [[unlikely]] {
            if (arena.useSmall) {
                CHECK_EQ(cur, 0u);
                chunk = arena.smallChunk.get();
                cur = 0;
                end = arena.smallChunkCap;
            } else {
                uint32_t ci = arena.AllocChunk(&chunk);
                cur = ci << BVHBuildArena::kChunkShift;
                end = cur + BVHBuildArena::kChunkSize;
            }
        }
        uint32_t id = bvh::CheckedNodeIndex(cur++);
        *outPtr = arena.useSmall ? &chunk[id] : &chunk[id & BVHBuildArena::kChunkMask];
        return id;
    }
};

// LinearBVHNode Definition
struct alignas(32) LinearBVHNode {
    Bounds3f bounds;
    union {
        int primitivesOffset;   // leaf
        int secondChildOffset;  // interior
    };
    uint16_t nPrimitives;  // 0 -> interior node
    uint8_t axis;          // interior node: xyz
};

// Child type tags for MBVH8Node (low 4 bits = tag, upper 4 bits = inline count 1..15)
enum : uint8_t {
    MBVH8_EMPTY            = 0,
    MBVH8_INTERIOR         = 1,
    MBVH8_TRI8_SINGLE      = 2,  // upper 4 bits = count (1..8)
    MBVH8_TRI8_MULTI       = 3,
    MBVH8_TRI8_ALPHA       = 4,  // upper 4 bits = count (1..8)
    MBVH8_TRI8_ALPHA_MULTI = 5,
    MBVH8_CURVE_LEAF       = 6,  // upper 4 bits = count (1..15), or 0 -> multi
    MBVH8_BLP_LEAF         = 7,  // upper 4 bits = count (1..15), or 0 -> multi
    MBVH8_GENERIC_LEAF     = 8,
    MBVH8_INSTANCE_LEAF    = 9,  // upper 4 bits = count (1..15), or 0 -> multi
};

static constexpr uint8_t MakeChildType(uint8_t tag, int count = 0) {
    return uint8_t((tag & 0x0Fu) | ((count & 0x0Fu) << 4));
}

// 8-wide conservatively quantized BVH node (128 bytes = 2 cache lines)
struct alignas(64) MBVH8Node {
    float origin[3];
    float scale[3];
    uint8_t qMin[3][8];
    uint8_t qMax[3][8];
    int32_t child[8];
    uint8_t childType[8];
    uint8_t validMask;
    uint8_t _pad[15];
};
static_assert(sizeof(MBVH8Node) == 128, "MBVH8Node must be 128 bytes");

// Hot 8-wide SoA triangle vertices (288 bytes = 9 x 32B AVX2 loads; count lives in parent childType)
struct alignas(32) Tri8Verts {
    float p0[3][8];
    float p1[3][8];
    float p2[3][8];
};
static_assert(sizeof(Tri8Verts) == 288, "Tri8Verts must be 288 bytes");

// Compact triangle group palette entry (16 bytes; up to 16 groups -> 4B/tri packed index!)
struct Tri8Group {
    const TriangleMesh *mesh = nullptr;
    Material material = nullptr;
};

// Cold flat post-hit triangle metadata (16 bytes; eliminates 4-chase LLC miss on hit)
struct Tri8HitMeta {
    int32_t triIndex = 0;
    uint32_t meshIndexAndFlags = 0;  // bits 0..30 = meshIndex; bit 31 = hasExtra (areaLight/medium)
    uint64_t payload = 0;            // Material bits (bit 31 == 0) or const GeometricPrimitive* (bit 31 == 1)

    Material GetMaterial() const {
        Material m;
        std::memcpy(static_cast<void *>(&m), &payload, sizeof(Material));
        return m;
    }
    const GeometricPrimitive *GetExtraGP() const {
        return reinterpret_cast<const GeometricPrimitive *>(uintptr_t(payload));
    }
};
static_assert(sizeof(Material) == sizeof(uint64_t), "Material must be 8 bytes");
static_assert(sizeof(Tri8HitMeta) == 16, "Tri8HitMeta must be 16 bytes");

struct Tri8MultiLeaf {
    int32_t firstBlock;
    int32_t numBlocks;
    uint8_t lastBlockCount;  // 1..8 (all preceding blocks have count 8)
};

// Warm metadata for 8-wide alpha-tested triangle block (loaded only on candidate hits)
struct alignas(32) Tri8AlphaMeta {
    Point2f uv0[8];
    Point2f uv1[8];
    Point2f uv2[8];
    FloatTexture alpha[8];
    Tri8HitMeta hitMeta[8];
};

struct Tri8AlphaMultiLeaf {
    int32_t firstBlock;
    int32_t numBlocks;
    uint8_t lastBlockCount;
};

// Pre-transformed render-space curve segment (64B SoA = 1 cache line, SSE2-ready)
struct alignas(64) HotCurve {
    alignas(16) float cpx[4];
    alignas(16) float cpy[4];
    alignas(16) float cpz[4];
    float w0, w1;
    float maxWidthEps;
    uint32_t primAndFlags;  // bits 0..30 = primIndex; bit 31 = isCylinder
};
static_assert(sizeof(HotCurve) == 64, "HotCurve must be 64 bytes");

struct HotCurveMultiLeaf {
    int32_t firstCurve;
    int32_t numCurves;
};

// Inline bilinear patch vertices + mesh/index (64 bytes = 1 cache line)
struct alignas(64) HotQuad {
    Point3f p00, p10, p01, p11;
    const BilinearPatchMesh *mesh;
    int32_t primIndex;
    int32_t blpIndex;
};
#ifndef PBRT_FLOAT_AS_DOUBLE
static_assert(sizeof(HotQuad) == 64, "HotQuad must be 64 bytes");
#endif

// Cold post-hit metadata for bilinear patch (eliminates primitives[] dependency)
struct HotQuadMeta {
    uint64_t payload = 0;  // Material bits (!hasExtra) or const GeometricPrimitive* (hasExtra)
    bool hasExtra = false;

    Material GetMaterial() const {
        Material m;
        std::memcpy(static_cast<void *>(&m), &payload, sizeof(Material));
        return m;
    }
    const GeometricPrimitive *GetExtraGP() const {
        return reinterpret_cast<const GeometricPrimitive *>(uintptr_t(payload));
    }
};

struct HotQuadMultiLeaf {
    int32_t firstQuad;
    int32_t numQuads;
};

enum : uint32_t {
    HOT_INST_IDENTITY     = 1u << 0,
    HOT_INST_HAS_SCALE    = 1u << 1,
    HOT_INST_SWAPS_HANDED = 1u << 2,
};

// Direct TLAS->BLAS affine instance (128B: cache line 0 = ray xform + BLAS ptr, line 1 = post-hit SI xform)
struct alignas(64) HotInstance {
    const BVHAggregate *blas;
    uint32_t flags;
    uint32_t _pad0;
    float objFromRender[3][4];  // mInv rows 0..2 (hot cache line 0 = 64B)
    float renderFromObj[3][4];  // m rows 0..2 (cold cache line 1, hit-only)
    const Transform *renderFromObjPtr;
    uint64_t _pad1;
};
static_assert(sizeof(HotInstance) == 128, "HotInstance must be 128 bytes");

struct HotInstanceMultiLeaf {
    int32_t firstInstance;
    int32_t numInstances;
};

struct RayTriPrecomp {
    int kx, ky, kz;
    float ox, oy, oz;
    float sx, sy, sz;
};

struct GenericLeaf {
    int32_t firstPrim;
    int32_t numPrims;
};

struct CompactTriRun {
    int32_t startPrim;
    int32_t endPrim;
    int32_t startTriIdx;
    uint32_t groupIdx;
    const TriangleMesh *mesh;
};

static inline bool IsSupportedAlphaTexture(FloatTexture alpha) {
    return alpha.Is<FloatImageTexture>() || alpha.Is<FloatConstantTexture>() ||
           alpha.Is<FloatBilerpTexture>() || alpha.Is<FloatCheckerboardTexture>() ||
           alpha.Is<FloatDotsTexture>() || alpha.Is<FBmTexture>() ||
           alpha.Is<WindyTexture>() || alpha.Is<WrinkledTexture>();
}

static inline bool ExtractOpaqueTriangle(const Primitive &prim,
                                         const Triangle **outTri,
                                         Material *outMat,
                                         const GeometricPrimitive **outExtraGp) {
    if (const SimplePrimitive *sp = prim.CastOrNullptr<SimplePrimitive>()) {
        if (const Triangle *tri = sp->GetShape().CastOrNullptr<Triangle>()) {
            *outTri = tri;
            *outMat = sp->GetMaterial();
            *outExtraGp = nullptr;
            return true;
        }
    } else if (const GeometricPrimitive *gp = prim.CastOrNullptr<GeometricPrimitive>()) {
        if (!gp->GetAlpha()) {
            if (const Triangle *tri = gp->GetShape().CastOrNullptr<Triangle>()) {
                *outTri = tri;
                *outMat = gp->GetMaterial();
                bool hasExtra = bool(gp->GetAreaLight()) ||
                                gp->GetMediumInterface().IsMediumTransition();
                *outExtraGp = hasExtra ? gp : nullptr;
                return true;
            }
        }
    }
    return false;
}

static inline bool ExtractAlphaTriangle(const Primitive &prim,
                                        const Triangle **outTri,
                                        FloatTexture *outAlpha,
                                        Material *outMat,
                                        const GeometricPrimitive **outExtraGp) {
    if (const GeometricPrimitive *gp = prim.CastOrNullptr<GeometricPrimitive>()) {
        FloatTexture a = gp->GetAlpha();
        if (a && IsSupportedAlphaTexture(a)) {
            if (const Triangle *tri = gp->GetShape().CastOrNullptr<Triangle>()) {
                *outTri = tri;
                *outAlpha = a;
                *outMat = gp->GetMaterial();
                bool hasExtra = bool(gp->GetAreaLight()) ||
                                gp->GetMediumInterface().IsMediumTransition();
                *outExtraGp = hasExtra ? gp : nullptr;
                return true;
            }
        }
    }
    return false;
}

#ifndef PBRT_CONSERVATIVE_FP
static inline bool ExtractEligibleCurve(const Primitive &prim, const Curve **outCurve,
                                        float *outScale, Material *outMat = nullptr,
                                        int *outSplitDepth = nullptr,
                                        int *outSegIdx = nullptr) {
    const Curve *curve = nullptr;
    Material mat = nullptr;
    if (const SimplePrimitive *sp = prim.CastOrNullptr<SimplePrimitive>()) {
        curve = sp->GetShape().CastOrNullptr<Curve>();
        mat = sp->GetMaterial();
    } else if (const GeometricPrimitive *gp = prim.CastOrNullptr<GeometricPrimitive>()) {
        if (!gp->GetAlpha() && !gp->GetAreaLight() &&
            !gp->GetMediumInterface().IsMediumTransition()) {
            curve = gp->GetShape().CastOrNullptr<Curve>();
            mat = gp->GetMaterial();
        }
    }
    if (!curve)
        return false;
    const CurveCommon *common = curve->GetCommon();
    if (common->type == CurveType::Ribbon || common->transformSwapsHandedness)
        return false;
    float scale = 1.f;
    if (!common->isIdentityTransform &&
        !IsRigidUniformScale(*common->renderFromObject, &scale))
        return false;
    // Verify power-of-2 uniform segment parameterization (sd in 0..7, segIdx in 0..127)
    Float span = curve->UMax() - curve->UMin();
    if (!(span > 0.f))
        return false;
    int nSub = int(std::round(Float(1) / span));
    if (nSub < 1 || nSub > 128 || (nSub & (nSub - 1)) != 0)
        return false;
    int segIdx = int(std::round(curve->UMin() * Float(nSub)));
    if (segIdx < 0 || segIdx >= nSub)
        return false;
    Float invNSub = Float(1) / Float(nSub);
    if (std::abs(curve->UMin() - Float(segIdx) * invNSub) > 1e-6f ||
        std::abs(curve->UMax() - Float(segIdx + 1) * invNSub) > 1e-6f)
        return false;
    int sd = 0;
    while ((1 << sd) < nSub)
        ++sd;
    *outCurve = curve;
    *outScale = scale;
    if (outMat)
        *outMat = mat;
    if (outSplitDepth)
        *outSplitDepth = sd;
    if (outSegIdx)
        *outSegIdx = segIdx;
    return true;
}
#endif

static inline bool ExtractEligibleBLP(const Primitive &prim,
                                      const BilinearPatch **outBlp) {
    if (const SimplePrimitive *sp = prim.CastOrNullptr<SimplePrimitive>()) {
        if (const BilinearPatch *blp = sp->GetShape().CastOrNullptr<BilinearPatch>()) {
            *outBlp = blp;
            return true;
        }
    } else if (const GeometricPrimitive *gp = prim.CastOrNullptr<GeometricPrimitive>()) {
        if (!gp->GetAlpha()) {
            if (const BilinearPatch *blp = gp->GetShape().CastOrNullptr<BilinearPatch>()) {
                *outBlp = blp;
                return true;
            }
        }
    }
    return false;
}

static inline bool ExtractHotInstance(const Primitive &prim,
                                      const BVHAggregate **outBlas,
                                      const Transform **outRenderFromObj) {
    const TransformedPrimitive *tp = prim.CastOrNullptr<TransformedPrimitive>();
    if (!tp)
        return false;
    const BVHAggregate *blas = tp->GetPrimitive().CastOrNullptr<BVHAggregate>();
    if (!blas || !blas->HasMBVH8())
        return false;
    const Transform *rfp = tp->GetRenderFromPrimitive();
    if (!rfp)
        return false;
    const SquareMatrix<4> &m = rfp->GetMatrix();
    const SquareMatrix<4> &mInv = rfp->GetInverseMatrix();
    if (m[3][0] != 0 || m[3][1] != 0 || m[3][2] != 0 || m[3][3] != 1 ||
        mInv[3][0] != 0 || mInv[3][1] != 0 || mInv[3][2] != 0 || mInv[3][3] != 1)
        return false;
    *outBlas = blas;
    *outRenderFromObj = rfp;
    return true;
}

static inline void AccumPrimBounds(SimdBounds &b, SimdBounds &cb,
                                   const BVHPrimitive &bp) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && defined(__SSE2__)
    __m128 pMin = _mm_load_ps(bp.pMin);
    __m128 pMax = _mm_load_ps(bp.pMax);
    b.bMin = _mm_min_ps(b.bMin, pMin);
    b.bMax = _mm_max_ps(b.bMax, pMax);
    __m128 c = _mm_mul_ps(_mm_set1_ps(0.5f), _mm_add_ps(pMin, pMax));
    cb.bMin = _mm_min_ps(cb.bMin, c);
    cb.bMax = _mm_max_ps(cb.bMax, c);
#else
    b.Union(bp);
    Point3f c = bp.Centroid();
    cb.b = Union(cb.b, c);
#endif
}

static void ComputeRangeBounds(pstd::span<const BVHPrimitive> span, Bounds3f &outB,
                               Bounds3f &outCB) {
    SimdBounds b, cb;
    const size_t n = span.size();
    if (n >= 65536 && RunningThreads() > 1) {
        int nChunks = std::min<int>(64, int(n / 16384));
        std::vector<SimdBounds> cB(nChunks), cCB(nChunks);
        ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
            size_t s = (n * size_t(c)) / size_t(nChunks);
            size_t e = (n * size_t(c + 1)) / size_t(nChunks);
            SimdBounds lb, lcb;
            for (size_t i = s; i < e; ++i)
                AccumPrimBounds(lb, lcb, span[i]);
            cB[c] = lb;
            cCB[c] = lcb;
        });
        for (int c = 0; c < nChunks; ++c) {
            b.Union(cB[c]);
            cb.Union(cCB[c]);
        }
    } else {
        for (size_t i = 0; i < n; ++i)
            AccumPrimBounds(b, cb, span[i]);
    }
    outB = b.ToBounds3f();
    outCB = cb.ToBounds3f();
}

// O(1)-scratch parallel in-place Hoare block partition that also computes both child bounds
// in the exact same pass (eliminating Pass 1 bounds/centroidBounds scans at every level!).
template <typename Pred>
static size_t ParallelPartitionWithBounds(pstd::span<BVHPrimitive> span,
                                          size_t innerParThreshold, Pred &&pred,
                                          Bounds3f &outLB, Bounds3f &outLCB,
                                          Bounds3f &outRB, Bounds3f &outRCB) {
    size_t n = span.size();
    if (n < innerParThreshold || RunningThreads() <= 1) {
        SimdBounds lB, lCB, rB, rCB;
        BVHPrimitive *data = span.data();
        size_t i = 0, j = n;
        while (true) {
            while (i < j && pred(data[i])) {
                AccumPrimBounds(lB, lCB, data[i]);
                ++i;
            }
            while (i < j && !pred(data[j - 1])) {
                --j;
                AccumPrimBounds(rB, rCB, data[j]);
            }
            if (i >= j)
                break;
            --j;
            std::swap(data[i], data[j]);
            AccumPrimBounds(lB, lCB, data[i]);
            AccumPrimBounds(rB, rCB, data[j]);
            ++i;
        }
        outLB = lB.ToBounds3f();
        outLCB = lCB.ToBounds3f();
        outRB = rB.ToBounds3f();
        outRCB = rCB.ToBounds3f();
        return i;
    }

    int nChunks = std::min<int>(128, std::max<int>(16, int(n / 16384)));
    std::vector<size_t> chunkStart(nChunks + 1);
    std::vector<size_t> leftCount(nChunks);
    std::vector<SimdBounds> cLB(nChunks), cLCB(nChunks), cRB(nChunks), cRCB(nChunks);
    for (int c = 0; c <= nChunks; ++c)
        chunkStart[c] = (n * size_t(c)) / size_t(nChunks);

    ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
        BVHPrimitive *data = span.data() + chunkStart[c];
        size_t len = chunkStart[c + 1] - chunkStart[c];
        SimdBounds lB, lCB, rB, rCB;
        size_t i = 0, j = len;
        while (true) {
            while (i < j && pred(data[i])) {
                AccumPrimBounds(lB, lCB, data[i]);
                ++i;
            }
            while (i < j && !pred(data[j - 1])) {
                --j;
                AccumPrimBounds(rB, rCB, data[j]);
            }
            if (i >= j)
                break;
            --j;
            std::swap(data[i], data[j]);
            AccumPrimBounds(lB, lCB, data[i]);
            AccumPrimBounds(rB, rCB, data[j]);
            ++i;
        }
        leftCount[c] = i;
        cLB[c] = lB;
        cLCB[c] = lCB;
        cRB[c] = rB;
        cRCB[c] = rCB;
    });

    size_t mid = 0;
    SimdBounds lB, lCB, rB, rCB;
    for (int c = 0; c < nChunks; ++c) {
        mid += leftCount[c];
        lB.Union(cLB[c]);
        lCB.Union(cLCB[c]);
        rB.Union(cRB[c]);
        rCB.Union(cRCB[c]);
    }
    outLB = lB.ToBounds3f();
    outLCB = lCB.ToBounds3f();
    outRB = rB.ToBounds3f();
    outRCB = rCB.ToBounds3f();
    if (mid == 0 || mid == n)
        return mid;

    struct Range {
        size_t start, len;
    };
    std::vector<Range> misR, misL;
    misR.reserve(nChunks);
    misL.reserve(nChunks);
    for (int c = 0; c < nChunks; ++c) {
        size_t s = chunkStart[c];
        size_t e = chunkStart[c + 1];
        size_t m = s + leftCount[c];
        if (m < mid) {
            size_t rEnd = std::min(e, mid);
            if (rEnd > m)
                misR.push_back({m, rEnd - m});
        }
        if (m > mid) {
            size_t lStart = std::max(s, mid);
            if (m > lStart)
                misL.push_back({lStart, m - lStart});
        }
    }

    struct SwapJob {
        size_t a, b, len;
    };
    std::vector<SwapJob> jobs;
    jobs.reserve(misR.size() + misL.size() + 32);
    size_t ir = 0, il = 0, rOff = 0, lOff = 0;
    constexpr size_t kMaxJob = 32768;
    while (ir < misR.size() && il < misL.size()) {
        size_t rRem = misR[ir].len - rOff;
        size_t lRem = misL[il].len - lOff;
        size_t take = std::min(std::min(rRem, lRem), kMaxJob);
        jobs.push_back({misR[ir].start + rOff, misL[il].start + lOff, take});
        rOff += take;
        lOff += take;
        if (rOff == misR[ir].len) {
            ++ir;
            rOff = 0;
        }
        if (lOff == misL[il].len) {
            ++il;
            lOff = 0;
        }
    }
    DCHECK(ir == misR.size() && il == misL.size());

    ParallelFor(0, int64_t(jobs.size()), [&](int64_t j) {
        const SwapJob &job = jobs[j];
        std::swap_ranges(span.begin() + job.a, span.begin() + job.a + job.len,
                         span.begin() + job.b);
    });
    return mid;
}

// Deadlock-free work-stealing guard serializing concurrent multi-million-prim BVH builds
namespace {
thread_local int gInLargeBVH = 0;

struct LargeBVHGuard {
    static std::mutex &Mutex() {
        static std::mutex m;
        return m;
    }
    bool locked = false;
    explicit LargeBVHGuard(bool enable) {
        if (!enable || gInLargeBVH > 0)
            return;
        std::mutex &m = Mutex();
        while (!m.try_lock()) {
            if (ParallelJob::threadPool) {
                if (!DoParallelWork())
                    std::this_thread::sleep_for(std::chrono::microseconds(200));
            } else {
                std::this_thread::sleep_for(std::chrono::microseconds(200));
            }
        }
        locked = true;
        ++gInLargeBVH;
    }
    ~LargeBVHGuard() {
        if (locked) {
            --gInLargeBVH;
            Mutex().unlock();
        }
    }
};
}  // namespace

// Primitive and Shape are non-owning handles. Reserve before publishing any
// pointers so that all three arrays stay stable for the aggregate's lifetime.
struct DirectCurveStorage {
    DirectCurveStorage(size_t maxParents, size_t nSegments) {
        commons.reserve(maxParents);
        curves.reserve(nSegments);
        primitives.reserve(nSegments);
    }

    CurveCommon *AddParent(const DirectCurveParent &parent, const DirectCurveState &st) {
        DCHECK_LT(commons.size(), commons.capacity());
        CurveType type = parent.isCylinder ? CurveType::Cylinder : CurveType::Flat;
        return &commons.emplace_back(
            pstd::span<const Point3f>(parent.cpObj, 4), parent.width0, parent.width1,
            type, pstd::span<const Normal3f>(), st.renderFromObject, st.objectFromRender,
            st.reverseOrientation);
    }

    Primitive AddSegment(const CurveCommon *common, int seg, int nSub, Material mat) {
        DCHECK_LT(curves.size(), curves.capacity());
        DCHECK_LT(primitives.size(), primitives.capacity());
        Curve &curve = curves.emplace_back(common, seg / Float(nSub), (seg + 1) / Float(nSub));
        return &primitives.emplace_back(Shape(&curve), mat);
    }

  private:
    std::vector<CurveCommon> commons;
    std::vector<Curve> curves;
    std::vector<SimplePrimitive> primitives;
};

static std::unique_ptr<DirectCurveStorage> MaterializeDirectCurves(
    DirectCurveBatch &&batch, const std::vector<Material> &mats,
    std::vector<Primitive> &outPrims) {
    if (batch.Empty())
        return nullptr;
    auto storage = std::make_unique<DirectCurveStorage>(batch.Size(), batch.TotalSegments());
    outPrims.reserve(outPrims.size() + batch.TotalSegments());
    for (size_t pIdx = 0; pIdx < batch.Size(); ++pIdx) {
        const DirectCurveParent &parent = batch[pIdx];
        CurveCommon *common = storage->AddParent(parent, batch.states[parent.stateIdx]);
        int nSub = 1 << int(parent.splitDepth);
        for (int s = 0; s < nSub; ++s)
            outPrims.push_back(storage->AddSegment(common, s, nSub, mats[parent.stateIdx]));
    }
    batch.ClearAndFree();
    return storage;
}

// BVHAggregate Method Definitions
BVHAggregate::BVHAggregate(std::vector<Primitive> prims, int maxPrimsInNode,
                           SplitMethod splitMethod, DirectCurveBatch directCurves,
                           std::vector<Material> directCurveMaterials)
    : maxPrimsInNode(std::min(255, maxPrimsInNode)),
      primitives(std::move(prims)),
      splitMethod(splitMethod) {
    CHECK(!primitives.empty() || !directCurves.Empty());

    const bool useMBVH8 = HasRuntimeAvx2Fma();
    bool useDirectCurves = false;
#if defined(PBRT_BVH_MBVH8) && !defined(PBRT_CONSERVATIVE_FP)
    if (!directCurves.Empty() && useMBVH8 && splitMethod != SplitMethod::HLBVH &&
        directCurveMaterials.size() < (1u << 19) &&
        primitives.size() + directCurves.TotalSegments() <= size_t(INT32_MAX)) {
        useDirectCurves = true;
    }
#endif
    if (!directCurves.Empty() && !useDirectCurves) {
        directCurveStorage = MaterializeDirectCurves(
            std::move(directCurves), directCurveMaterials, primitives);
        directCurveMaterials.clear();
    }

    const size_t origPrimsCount = primitives.size();
    const size_t directSegCount = useDirectCurves ? directCurves.TotalSegments() : 0;
    const size_t origNumPrims = origPrimsCount + directSegCount;

    // Allow at most 1 giant (>=30M prim) BVH at a time to cap Peak RSS at ~41 GiB on kroken
    // while keeping smaller BVHs fully parallel.
    LargeBVHGuard largeGuard(origNumPrims >= 30000000);

    // Initialize _bvhPrimitives_ array for primitives (zero-fill-free parallel init)
    // and compute root bounds + centroidBounds + pure-triangle / compact-run metadata
    // in the SAME single zero-mutex pass!
    std::vector<BVHPrimitive, DefaultInitAllocator<BVHPrimitive>> bvhPrimitives(
        origNumPrims);

    struct LocalRun {
        int32_t startPrim;
        int32_t endPrim;
        int32_t startTriIdx;
        const TriangleMesh *mesh;
        Material mat;
    };
    struct InitChunkResult {
        Bounds3f bounds;
        Bounds3f centroidBounds;
        bool allTri = true;
        bool allOpaqueTri = true;
        bool anyNullMat = false;
        bool compactGroupsOk = true;
        bool compactRunsOk = true;
        int nGroups = 0;
        Tri8Group groups[16];
        int nRuns = 0;
        LocalRun runs[16];
        std::vector<Material> curveMats;
    };

    int nInitChunks = (origPrimsCount >= 4096)
                          ? std::min<int>(64, std::max<int>(1, int(origPrimsCount / 4096)))
                          : (origPrimsCount > 0 ? 1 : 0);
    std::vector<InitChunkResult> chunkRes(nInitChunks);

    auto runInitChunk = [&](int64_t c) {
        int64_t start = int64_t((origPrimsCount * size_t(c)) / size_t(nInitChunks));
        int64_t end = int64_t((origPrimsCount * size_t(c + 1)) / size_t(nInitChunks));
        InitChunkResult &cr = chunkRes[c];
        SimdBounds lb, lcb;
        const TriangleMesh *lastMesh = nullptr;
        Material lastMat = nullptr;
        bool hasLast = false;

        auto recordOpaqueTri = [&](int64_t i, const TriangleMesh *mesh, Material mat,
                                   int triIdx, bool hasExtra) {
            if (cr.compactGroupsOk) {
                if (hasExtra || triIdx >= (1 << 28)) {
                    cr.compactGroupsOk = false;
                    cr.compactRunsOk = false;
                } else {
                    if (!hasLast || mesh != lastMesh || mat != lastMat) {
                        lastMesh = mesh;
                        lastMat = mat;
                        hasLast = true;
                        bool found = false;
                        for (int g = 0; g < cr.nGroups; ++g) {
                            if (cr.groups[g].mesh == mesh &&
                                cr.groups[g].material == mat) {
                                found = true;
                                break;
                            }
                        }
                        if (!found) {
                            if (cr.nGroups < 16)
                                cr.groups[cr.nGroups++] = Tri8Group{mesh, mat};
                            else
                                cr.compactGroupsOk = false;
                        }
                    }
                    if (cr.compactRunsOk) {
                        if (cr.nRuns > 0) {
                            LocalRun &lr = cr.runs[cr.nRuns - 1];
                            if (lr.mesh == mesh && lr.mat == mat &&
                                lr.endPrim == int32_t(i) &&
                                lr.startTriIdx + (lr.endPrim - lr.startPrim) == triIdx) {
                                lr.endPrim = int32_t(i + 1);
                                return;
                            }
                        }
                        if (cr.nRuns < 16) {
                            cr.runs[cr.nRuns++] = LocalRun{int32_t(i), int32_t(i + 1),
                                                           int32_t(triIdx), mesh, mat};
                        } else {
                            cr.compactRunsOk = false;
                        }
                    }
                }
            }
        };

        for (int64_t i = start; i < end; ++i) {
            const int32_t bvhIdx = int32_t(directSegCount + size_t(i));
            const Primitive &p = primitives[i];
            if (const SimplePrimitive *sp = p.CastOrNullptr<SimplePrimitive>()) {
                Material mat = sp->GetMaterial();
                if (!mat)
                    cr.anyNullMat = true;
                if (const Triangle *tri = sp->GetShape().CastOrNullptr<Triangle>()) {
                    const TriangleMesh *mesh = tri->GetMesh();
                    int triIdx = tri->TriIndex();
                    const int *v = &mesh->vertexIndices[3 * triIdx];
                    Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
                    BVHPrimitive bp(bvhIdx, Union(Bounds3f(p0, p1), p2));
                    bvhPrimitives[bvhIdx] = bp;
                    AccumPrimBounds(lb, lcb, bp);
                    recordOpaqueTri(i, mesh, mat, triIdx, false);
                    continue;
                }
                cr.allTri = false;
                cr.allOpaqueTri = false;
                cr.compactRunsOk = false;
#if defined(PBRT_BVH_MBVH8) && !defined(PBRT_CONSERVATIVE_FP)
                if (sp->GetShape().Is<Curve>()) {
                    bool foundMat = false;
                    for (Material cm : cr.curveMats) {
                        if (cm == mat) {
                            foundMat = true;
                            break;
                        }
                    }
                    if (!foundMat)
                        cr.curveMats.push_back(mat);
                }
#endif
                BVHPrimitive bp(bvhIdx, sp->Bounds());
                bvhPrimitives[bvhIdx] = bp;
                AccumPrimBounds(lb, lcb, bp);
            } else if (const GeometricPrimitive *gp =
                           p.CastOrNullptr<GeometricPrimitive>()) {
                Material mat = gp->GetMaterial();
                if (!mat)
                    cr.anyNullMat = true;
                FloatTexture a = gp->GetAlpha();
                if (!a) {
                    if (const Triangle *tri = gp->GetShape().CastOrNullptr<Triangle>()) {
                        const TriangleMesh *mesh = tri->GetMesh();
                        int triIdx = tri->TriIndex();
                        const int *v = &mesh->vertexIndices[3 * triIdx];
                        Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
                        BVHPrimitive bp(bvhIdx, Union(Bounds3f(p0, p1), p2));
                        bvhPrimitives[bvhIdx] = bp;
                        AccumPrimBounds(lb, lcb, bp);
                        bool hasExtra = bool(gp->GetAreaLight()) ||
                                        gp->GetMediumInterface().IsMediumTransition();
                        recordOpaqueTri(i, mesh, mat, triIdx, hasExtra);
                        continue;
                    }
#if defined(PBRT_BVH_MBVH8) && !defined(PBRT_CONSERVATIVE_FP)
                    if (!gp->GetAreaLight() &&
                        !gp->GetMediumInterface().IsMediumTransition() &&
                        gp->GetShape().Is<Curve>()) {
                        bool foundMat = false;
                        for (Material cm : cr.curveMats) {
                            if (cm == mat) {
                                foundMat = true;
                                break;
                            }
                        }
                        if (!foundMat)
                            cr.curveMats.push_back(mat);
                    }
#endif
                    cr.allTri = false;
                    cr.allOpaqueTri = false;
                    cr.compactRunsOk = false;
                } else {
                    cr.allOpaqueTri = false;
                    cr.compactRunsOk = false;
                    if (!(IsSupportedAlphaTexture(a) && gp->GetShape().Is<Triangle>()))
                        cr.allTri = false;
                }
                BVHPrimitive bp(bvhIdx, gp->Bounds());
                bvhPrimitives[bvhIdx] = bp;
                AccumPrimBounds(lb, lcb, bp);
            } else {
                cr.allTri = false;
                cr.allOpaqueTri = false;
                cr.compactRunsOk = false;
                if (const TransformedPrimitive *tp =
                        p.CastOrNullptr<TransformedPrimitive>()) {
                    Primitive sub = tp->GetPrimitive();
                    if (const BVHAggregate *blas = sub.CastOrNullptr<BVHAggregate>();
                        blas && blas->HasCachedNullMaterial()) {
                        if (blas->CachedNullMaterial())
                            cr.anyNullMat = true;
                    } else if (sub.HasNullMaterial()) {
                        cr.anyNullMat = true;
                    }
                } else if (p.HasNullMaterial()) {
                    cr.anyNullMat = true;
                }
                BVHPrimitive bp(bvhIdx, p.Bounds());
                bvhPrimitives[bvhIdx] = bp;
                AccumPrimBounds(lb, lcb, bp);
            }
        }
        cr.bounds = lb.ToBounds3f();
        cr.centroidBounds = lcb.ToBounds3f();
    };

    if (nInitChunks > 1)
        ParallelFor(0, int64_t(nInitChunks), runInitChunk);
    else if (nInitChunks == 1)
        runInitChunk(0);

    Bounds3f rootBoundsInit, rootCentroidBoundsInit;
    bool isAllPureTri = (origPrimsCount > 0) && !useDirectCurves;
    bool isAllOpaqueTri = (origPrimsCount > 0) && !useDirectCurves;
    bool anyNullMaterial = false;
    bool compactGroupsOk = (origPrimsCount > 0);
    bool compactRunsOk = (origPrimsCount > 0) && !useDirectCurves;
    std::vector<Tri8Group> initGroups;
    std::vector<CompactTriRun> compactRuns;

    for (int c = 0; c < nInitChunks; ++c) {
        const InitChunkResult &cr = chunkRes[c];
        rootBoundsInit = Union(rootBoundsInit, cr.bounds);
        rootCentroidBoundsInit = Union(rootCentroidBoundsInit, cr.centroidBounds);
        if (!cr.allTri)
            isAllPureTri = false;
        if (!cr.allOpaqueTri)
            isAllOpaqueTri = false;
        if (cr.anyNullMat)
            anyNullMaterial = true;
        if (!cr.compactGroupsOk)
            compactGroupsOk = false;
        if (!cr.compactRunsOk)
            compactRunsOk = false;
        if (compactGroupsOk) {
            for (int g = 0; g < cr.nGroups; ++g) {
                bool found = false;
                for (const Tri8Group &eg : initGroups) {
                    if (eg.mesh == cr.groups[g].mesh &&
                        eg.material == cr.groups[g].material) {
                        found = true;
                        break;
                    }
                }
                if (!found) {
                    if (initGroups.size() < 16)
                        initGroups.push_back(cr.groups[g]);
                    else {
                        compactGroupsOk = false;
                        break;
                    }
                }
            }
        }
    }
    if (compactGroupsOk && !initGroups.empty()) {
        tri8Groups = std::move(initGroups);
        if (isAllOpaqueTri && compactRunsOk) {
            for (int c = 0; c < nInitChunks && compactRunsOk; ++c) {
                const InitChunkResult &cr = chunkRes[c];
                for (int r = 0; r < cr.nRuns; ++r) {
                    const LocalRun &lr = cr.runs[r];
                    uint32_t gIdx = 0;
                    for (uint32_t g = 0; g < uint32_t(tri8Groups.size()); ++g) {
                        if (tri8Groups[g].mesh == lr.mesh &&
                            tri8Groups[g].material == lr.mat) {
                            gIdx = g;
                            break;
                        }
                    }
                    if (!compactRuns.empty()) {
                        CompactTriRun &prev = compactRuns.back();
                        if (prev.groupIdx == gIdx && prev.endPrim == lr.startPrim &&
                            prev.startTriIdx + (prev.endPrim - prev.startPrim) ==
                                lr.startTriIdx) {
                            prev.endPrim = lr.endPrim;
                            continue;
                        }
                    }
                    if (compactRuns.size() < 16) {
                        compactRuns.push_back(CompactTriRun{
                            lr.startPrim, lr.endPrim, lr.startTriIdx, gIdx, lr.mesh});
                    } else {
                        compactRunsOk = false;
                        compactRuns.clear();
                        break;
                    }
                }
            }
            if (!compactRunsOk || compactRuns.empty() ||
                compactRuns.front().startPrim != 0 ||
                compactRuns.back().endPrim != int32_t(origNumPrims)) {
                compactRunsOk = false;
                compactRuns.clear();
            }
        } else {
            compactRunsOk = false;
        }
    } else {
        compactRunsOk = false;
    }

    // Direct typed parent-curve parallel bounds init (zero Curve/CurveCommon/SimplePrimitive!)
    std::vector<uint32_t> parentSegPrefix;
    std::vector<uint32_t> directStateMatIdx;
#if defined(PBRT_BVH_MBVH8) && !defined(PBRT_CONSERVATIVE_FP)
    if (useDirectCurves) {
        for (Material m : directCurveMaterials)
            if (!m)
                anyNullMaterial = true;

        const size_t nParents = directCurves.Size();
        if (directCurves.uniformSplitDepth == -2) {
            parentSegPrefix.resize(nParents + 1);
            uint32_t acc = 0;
            for (size_t i = 0; i < nParents; ++i) {
                parentSegPrefix[i] = acc;
                acc += (1u << uint32_t(directCurves[i].splitDepth));
            }
            parentSegPrefix[nParents] = acc;
        }

        int nCurveChunks =
            (nParents >= 1024)
                ? std::min<int>(128, std::max<int>(1, int(nParents / 1024)))
                : 1;
        std::vector<Bounds3f> cBounds(nCurveChunks);
        std::vector<Bounds3f> cCentBounds(nCurveChunks);

        auto runCurveInitChunk = [&](int64_t c) {
            size_t pStart = (nParents * size_t(c)) / size_t(nCurveChunks);
            size_t pEnd = (nParents * size_t(c + 1)) / size_t(nCurveChunks);
            SimdBounds lb, lcb;
            const int8_t uSD = directCurves.uniformSplitDepth;
            for (size_t pIdx = pStart; pIdx < pEnd; ++pIdx) {
                const DirectCurveParent &parent = directCurves[pIdx];
                const DirectCurveState &st = directCurves.states[parent.stateIdx];
                const int sd = int(parent.splitDepth);
                const int nSub = 1 << sd;
                const size_t baseSeg =
                    (uSD >= 0) ? (pIdx << uint32_t(uSD)) : size_t(parentSegPrefix[pIdx]);
                for (int s = 0; s < nSub; ++s) {
                    Float uMin = s / Float(nSub);
                    Float uMax = (s + 1) / Float(nSub);
                    pstd::array<Point3f, 4> cpSeg =
                        (uMin == 0.f && uMax == 1.f)
                            ? pstd::array<Point3f, 4>{parent.cpObj[0], parent.cpObj[1],
                                                      parent.cpObj[2], parent.cpObj[3]}
                            : CubicBezierControlPoints(
                                  pstd::span<const Point3f>(parent.cpObj, 4), uMin, uMax);
                    Bounds3f objBounds = Union(Bounds3f(cpSeg[0], cpSeg[1]),
                                               Bounds3f(cpSeg[2], cpSeg[3]));
                    Float w0 = Lerp(uMin, parent.width0, parent.width1);
                    Float w1 = Lerp(uMax, parent.width0, parent.width1);
                    objBounds = Expand(objBounds, std::max(w0, w1) * 0.5f);
                    Bounds3f b = st.isIdentityTransform
                                     ? objBounds
                                     : (*st.renderFromObject)(objBounds);
                    size_t segGlobal = baseSeg + size_t(s);
                    BVHPrimitive bp(int32_t(segGlobal), b);
                    bvhPrimitives[segGlobal] = bp;
                    AccumPrimBounds(lb, lcb, bp);
                }
            }
            cBounds[c] = lb.ToBounds3f();
            cCentBounds[c] = lcb.ToBounds3f();
        };

        if (nCurveChunks > 1)
            ParallelFor(0, int64_t(nCurveChunks), runCurveInitChunk);
        else
            runCurveInitChunk(0);

        for (int c = 0; c < nCurveChunks; ++c) {
            rootBoundsInit = Union(rootBoundsInit, cBounds[c]);
            rootCentroidBoundsInit = Union(rootCentroidBoundsInit, cCentBounds[c]);
        }
    }

    {
        std::unordered_map<uint64_t, uint32_t> seenCurveMats;
        if (useDirectCurves) {
            directStateMatIdx.resize(directCurveMaterials.size());
            for (size_t i = 0; i < directCurveMaterials.size(); ++i) {
                Material m = directCurveMaterials[i];
                uint64_t bits = 0;
                std::memcpy(&bits, static_cast<const void *>(&m), sizeof(Material));
                auto [it, inserted] =
                    seenCurveMats.emplace(bits, uint32_t(curveMaterials.size()));
                if (inserted)
                    curveMaterials.push_back(m);
                directStateMatIdx[i] = it->second;
            }
        }
        for (int c = 0; c < nInitChunks; ++c) {
            for (Material m : chunkRes[c].curveMats) {
                uint64_t bits = 0;
                std::memcpy(&bits, static_cast<const void *>(&m), sizeof(Material));
                if (seenCurveMats.emplace(bits, uint32_t(curveMaterials.size())).second)
                    curveMaterials.push_back(m);
            }
        }
        if (curveMaterials.size() >= (1u << 19) && !useDirectCurves)
            curveMaterials.clear();
    }
#endif
    cachedNullMaterial = anyNullMaterial;
    (void)isAllPureTri;

    // Build BVH for primitives using _bvhPrimitives_
    BVHBuildArena arena(origNumPrims, splitMethod == SplitMethod::HLBVH);

    uint32_t rootIdx = 0;
    int totalNodesCount = 0;
    std::vector<int32_t, DefaultInitAllocator<int32_t>> primPerm;

    if (splitMethod == SplitMethod::HLBVH) {
        compactRuns.clear();
        std::vector<Primitive> orderedPrims(origNumPrims);
        std::atomic<int> totalNodes{0};
        rootIdx = buildHLBVH(
            arena, pstd::span<const BVHPrimitive>(bvhPrimitives.data(), bvhPrimitives.size()),
            &totalNodes, orderedPrims);
        totalNodesCount = totalNodes.load();
        primitives.swap(orderedPrims);
        std::vector<Primitive>().swap(orderedPrims);
        std::vector<BVHPrimitive, DefaultInitAllocator<BVHPrimitive>>().swap(
            bvhPrimitives);
    } else if (useMBVH8) {
#ifdef PBRT_BVH_MBVH8
        // When every primitive is an opaque triangle covered by <=16 contiguous runs,
        // drop primitives[] BEFORE buildTopParallel (saves 817 MB Peak RSS on kroken 102M!).
        if (compactRunsOk && !compactRuns.empty())
            std::vector<Primitive>().swap(primitives);

        // Pure-triangle MBVH8 unconditionally collapses any subtree with <= 4 tris
        // into a single AVX2 Tri8 leaf, so stopping SAH recursion at <= 4 avoids 4x
        // wasted BVHBuildNode allocations while producing the identical MBVH8 tree!
        int leafStopThreshold =
            (isAllPureTri && splitMethod == SplitMethod::SAH) ? 4 : 1;
        size_t parThreshold =
            std::max<size_t>(2048, origNumPrims / size_t(std::max(16, 16 * RunningThreads())));
        size_t innerParThreshold = std::max<size_t>(65536, origNumPrims / 32);
        rootIdx = buildTopParallel(
            arena,
            pstd::span<BVHPrimitive>(bvhPrimitives.data(), bvhPrimitives.size()),
            rootBoundsInit, rootCentroidBoundsInit, leafStopThreshold, parThreshold,
            innerParThreshold, &totalNodesCount, nullptr);

        // Extract compact 4B/prim permutation and drop 32B/prim bvhPrimitives immediately!
        primPerm.resize(origNumPrims);
        if (origNumPrims >= 4096) {
            ParallelFor(0, int64_t(origNumPrims), [&](int64_t s, int64_t e) {
                for (int64_t i = s; i < e; ++i)
                    primPerm[i] = bvhPrimitives[i].primitiveIndex;
            });
        } else {
            for (size_t i = 0; i < origNumPrims; ++i)
                primPerm[i] = bvhPrimitives[i].primitiveIndex;
        }
        std::vector<BVHPrimitive, DefaultInitAllocator<BVHPrimitive>>().swap(
            bvhPrimitives);
#endif
    } else {
        std::vector<Primitive> orderedPrims(origNumPrims);
        size_t parThreshold =
            std::max<size_t>(2048, origNumPrims / size_t(std::max(16, 16 * RunningThreads())));
        size_t innerParThreshold = std::max<size_t>(65536, origNumPrims / 32);
        rootIdx = buildTopParallel(
            arena,
            pstd::span<BVHPrimitive>(bvhPrimitives.data(), bvhPrimitives.size()),
            rootBoundsInit, rootCentroidBoundsInit, 1, parThreshold, innerParThreshold,
            &totalNodesCount, &orderedPrims);
        primitives.swap(orderedPrims);
        std::vector<Primitive>().swap(orderedPrims);
        std::vector<BVHPrimitive, DefaultInitAllocator<BVHPrimitive>>().swap(
            bvhPrimitives);
    }

    rootBounds = arena[rootIdx].Bounds();
    if (useMBVH8) {
#ifdef PBRT_BVH_MBVH8
        hasCachedNullMaterial = isAllPureTri;
        hasTri8 = isAllOpaqueTri;
        buildMBVH8(
            arena, rootIdx, origNumPrims,
            primPerm.empty() ? nullptr : primPerm.data(),
            pstd::span<const CompactTriRun>(compactRuns.data(), compactRuns.size()),
            useDirectCurves ? &directCurves : nullptr, directSegCount,
            pstd::span<const uint32_t>(parentSegPrefix.data(), parentSegPrefix.size()),
            pstd::span<const uint32_t>(directStateMatIdx.data(),
                                       directStateMatIdx.size()));
        std::vector<int32_t, DefaultInitAllocator<int32_t>>().swap(primPerm);
        // Free temporary BVH build arena & direct curve parents immediately
        directCurves.ClearAndFree();
        std::vector<uint32_t>().swap(parentSegPrefix);
        arena.Release();
#if defined(__GLIBC__)
        if (origNumPrims >= 65536)
            malloc_trim(0);
#endif
        LOG_VERBOSE("MBVH8 created with %d nodes, %d Tri8 blocks, %d Alpha blocks, "
                    "%d HotCurves, %d HotQuads, %d HotInstances for %d primitives (%.2f MB)",
                    (int)mbvhNodes.size(), (int)tri8Verts.size(), (int)tri8AlphaVerts.size(),
                    (int)hotCurves.size(), (int)hotQuads.size(), (int)hotInstances.size(),
                    (int)origNumPrims,
                    float(mbvhNodes.size() * sizeof(MBVH8Node) +
                          tri8Verts.size() * sizeof(Tri8Verts) +
                          tri8AlphaVerts.size() * sizeof(Tri8Verts) +
                          hotCurves.size() * sizeof(HotCurve) +
                          hotQuads.size() * sizeof(HotQuad) +
                          hotInstances.size() * sizeof(HotInstance)) /
                        (1024.f * 1024.f));
        treeBytes += mbvhNodes.size() * sizeof(MBVH8Node) +
                     tri8Verts.size() * sizeof(Tri8Verts) +
                     tri8BlockMetaBase.size() * sizeof(uint32_t) +
                     tri8Groups.size() * sizeof(Tri8Group) +
                     tri8TriIndices.size() * sizeof(uint32_t) +
                     tri8HitMeta.size() * sizeof(Tri8HitMeta) +
                     tri8MultiLeaves.size() * sizeof(Tri8MultiLeaf) +
                     tri8AlphaVerts.size() * sizeof(Tri8Verts) +
                     tri8AlphaMeta.size() * sizeof(Tri8AlphaMeta) +
                     tri8AlphaMultiLeaves.size() * sizeof(Tri8AlphaMultiLeaf) +
                     hotCurves.size() * sizeof(HotCurve) +
                     hotCurveMultiLeaves.size() * sizeof(HotCurveMultiLeaf) +
                     curveMaterials.size() * sizeof(Material) +
                     hotQuads.size() * sizeof(HotQuad) +
                     hotQuadMeta.size() * sizeof(HotQuadMeta) +
                     hotQuadMultiLeaves.size() * sizeof(HotQuadMultiLeaf) +
                     hotInstances.size() * sizeof(HotInstance) +
                     hotInstanceMultiLeaves.size() * sizeof(HotInstanceMultiLeaf) +
                     genericLeaves.size() * sizeof(GenericLeaf) +
                     genericPrimIndices.size() * sizeof(int) + sizeof(*this) +
                     primitives.size() * sizeof(primitives[0]);
#endif
    } else {
        LOG_VERBOSE("BVH created with %d nodes for %d primitives (%.2f MB)",
                    totalNodesCount, (int)primitives.size(),
                    float(totalNodesCount * sizeof(LinearBVHNode)) / (1024.f * 1024.f));
        treeBytes += totalNodesCount * sizeof(LinearBVHNode) + sizeof(*this) +
                     primitives.size() * sizeof(primitives[0]);
        nodes = new LinearBVHNode[totalNodesCount];
        int offset = 0;
        flattenBVH(arena, rootIdx, &offset);
        CHECK_EQ(totalNodesCount, offset);
        arena.Release();
    }
}

namespace {

[[gnu::noinline]] static void ComputeRangeBoundsSerial(
    pstd::span<const BVHPrimitive> span, Bounds3f &outB, Bounds3f &outCB) {
    SimdBounds b, cb;
    for (const BVHPrimitive &bp : span)
        AccumPrimBounds(b, cb, bp);
    outB = b.ToBounds3f();
    outCB = cb.ToBounds3f();
}

// Compact serial SAH split kernel (99.99% of all BVH splits: zero parallel/non-SAH bloat)
static bool ComputeBVHSplitSAHSerial(int maxPrimsInNode,
                                     pstd::span<BVHPrimitive> bvhPrimitives,
                                     const Bounds3f &bounds,
                                     const Bounds3f &centroidBounds,
                                     int leafStopThreshold, int &outDim, int &outMid,
                                     Bounds3f &leftBounds, Bounds3f &leftCentBounds,
                                     Bounds3f &rightBounds, Bounds3f &rightCentBounds) {
    const size_t nPrims = bvhPrimitives.size();
    if (bounds.SurfaceArea() == 0 || int(nPrims) <= leafStopThreshold)
        return false;

    const int dim = centroidBounds.MaxDimension();
    if (centroidBounds.pMax[dim] == centroidBounds.pMin[dim])
        return false;

    outDim = dim;
    if (nPrims <= 2) {
        if (bvhPrimitives[1].Centroid()[dim] < bvhPrimitives[0].Centroid()[dim])
            std::swap(bvhPrimitives[0], bvhPrimitives[1]);
        leftBounds = bvhPrimitives[0].Bounds();
        leftCentBounds = Bounds3f(bvhPrimitives[0].Centroid());
        rightBounds = bvhPrimitives[1].Bounds();
        rightCentBounds = Bounds3f(bvhPrimitives[1].Centroid());
        outMid = 1;
        return true;
    }

    constexpr int nBuckets = 12;
    SimdSplitBucket buckets[nBuckets];
    const Float cMinDim = centroidBounds.pMin[dim];
    const Float cExtentDim = centroidBounds.pMax[dim] - cMinDim;
    const Float twoCMinDim = Float(2) * cMinDim;
    const Float halfInvScale = (Float(0.5) * Float(nBuckets)) / cExtentDim;

    for (const BVHPrimitive &prim : bvhPrimitives) {
#ifndef PBRT_CONSERVATIVE_FP
        int b = int(((prim.pMin[dim] + prim.pMax[dim]) - twoCMinDim) * halfInvScale);
        if (b >= nBuckets)
            b = nBuckets - 1;
        else if (b < 0)
            b = 0;
#else
        int b = nBuckets * centroidBounds.Offset(prim.Centroid())[dim];
        if (b == nBuckets)
            b = nBuckets - 1;
#endif
        DCHECK_GE(b, 0);
        DCHECK_LT(b, nBuckets);
        buckets[b].count++;
        buckets[b].bounds.Union(prim);
    }

    constexpr int nSplits = nBuckets - 1;
    Float costs[nSplits];
    int countBelow = 0;
    SimdBounds boundBelow;
    for (int i = 0; i < nSplits; ++i) {
        if (buckets[i].count > 0) {
            boundBelow.Union(buckets[i].bounds);
            countBelow += buckets[i].count;
        }
        costs[i] = countBelow > 0 ? (countBelow * boundBelow.SurfaceArea()) : Infinity;
    }

    int countAbove = 0;
    SimdBounds boundAbove;
    for (int i = nSplits; i >= 1; --i) {
        if (buckets[i].count > 0) {
            boundAbove.Union(buckets[i].bounds);
            countAbove += buckets[i].count;
        }
        if (countAbove > 0)
            costs[i - 1] += countAbove * boundAbove.SurfaceArea();
        else
            costs[i - 1] = Infinity;
    }

    int minCostSplitBucket = -1;
    Float minCost = Infinity;
    for (int i = 0; i < nSplits; ++i) {
        if (costs[i] < minCost) {
            minCost = costs[i];
            minCostSplitBucket = i;
        }
    }
    const Float leafCost = Float(nPrims);
    minCost = 1.f / 2.f + minCost / bounds.SurfaceArea();

    if (!(int(nPrims) > maxPrimsInNode || minCost < leafCost))
        return false;

    SimdBounds lB, lCB, rB, rCB;
    BVHPrimitive *data = bvhPrimitives.data();
    size_t i = 0, j = nPrims;
#ifndef PBRT_CONSERVATIVE_FP
    const Float splitThreshold2 =
        twoCMinDim +
        Float(minCostSplitBucket + 1) * (Float(2) * cExtentDim / Float(nBuckets));
    while (true) {
        while (i < j && (data[i].pMin[dim] + data[i].pMax[dim]) < splitThreshold2) {
            AccumPrimBounds(lB, lCB, data[i]);
            ++i;
        }
        while (i < j &&
               !((data[j - 1].pMin[dim] + data[j - 1].pMax[dim]) < splitThreshold2)) {
            --j;
            AccumPrimBounds(rB, rCB, data[j]);
        }
        if (i >= j)
            break;
        --j;
        std::swap(data[i], data[j]);
        AccumPrimBounds(lB, lCB, data[i]);
        AccumPrimBounds(rB, rCB, data[j]);
        ++i;
    }
#else
    auto goLeft = [dim, centroidBounds, minCostSplitBucket](const BVHPrimitive &bp) {
        int b = nBuckets * centroidBounds.Offset(bp.Centroid())[dim];
        if (b == nBuckets)
            b = nBuckets - 1;
        return b <= minCostSplitBucket;
    };
    while (true) {
        while (i < j && goLeft(data[i])) {
            AccumPrimBounds(lB, lCB, data[i]);
            ++i;
        }
        while (i < j && !goLeft(data[j - 1])) {
            --j;
            AccumPrimBounds(rB, rCB, data[j]);
        }
        if (i >= j)
            break;
        --j;
        std::swap(data[i], data[j]);
        AccumPrimBounds(lB, lCB, data[i]);
        AccumPrimBounds(rB, rCB, data[j]);
        ++i;
    }
#endif

    int mid = int(i);
    if (mid == 0 || mid == int(nPrims)) [[unlikely]] {
        mid = int(nPrims / 2);
        ComputeRangeBoundsSerial(bvhPrimitives.subspan(0, mid), leftBounds,
                                 leftCentBounds);
        ComputeRangeBoundsSerial(bvhPrimitives.subspan(mid), rightBounds,
                                 rightCentBounds);
    } else {
        leftBounds = lB.ToBounds3f();
        leftCentBounds = lCB.ToBounds3f();
        rightBounds = rB.ToBounds3f();
        rightCentBounds = rCB.ToBounds3f();
    }
    outMid = mid;
    return true;
}

// Outlined parallel SAH split kernel (used only for top-level bigTasks >= innerParThreshold)
[[gnu::noinline]] static bool ComputeBVHSplitSAHParallel(
    int maxPrimsInNode, pstd::span<BVHPrimitive> bvhPrimitives, const Bounds3f &bounds,
    const Bounds3f &centroidBounds, int leafStopThreshold, size_t innerParThreshold,
    int &outDim, int &outMid, Bounds3f &leftBounds, Bounds3f &leftCentBounds,
    Bounds3f &rightBounds, Bounds3f &rightCentBounds) {
    const size_t nPrims = bvhPrimitives.size();
    if (nPrims < innerParThreshold || RunningThreads() <= 1)
        return ComputeBVHSplitSAHSerial(maxPrimsInNode, bvhPrimitives, bounds,
                                        centroidBounds, leafStopThreshold, outDim, outMid,
                                        leftBounds, leftCentBounds, rightBounds,
                                        rightCentBounds);
    if (bounds.SurfaceArea() == 0 || int(nPrims) <= leafStopThreshold)
        return false;

    const int dim = centroidBounds.MaxDimension();
    if (centroidBounds.pMax[dim] == centroidBounds.pMin[dim])
        return false;

    outDim = dim;
    constexpr int nBuckets = 12;
    SimdSplitBucket buckets[nBuckets];
    const Float cMinDim = centroidBounds.pMin[dim];
    const Float cExtentDim = centroidBounds.pMax[dim] - cMinDim;
    const Float twoCMinDim = Float(2) * cMinDim;
    const Float halfInvScale = (Float(0.5) * Float(nBuckets)) / cExtentDim;

    int nChunks = std::min<int>(64, int(nPrims / 16384));
    std::vector<std::array<SimdSplitBucket, nBuckets>> chunkBuckets(nChunks);
    ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
        size_t s = (nPrims * size_t(c)) / size_t(nChunks);
        size_t e = (nPrims * size_t(c + 1)) / size_t(nChunks);
        auto &lb = chunkBuckets[c];
        for (size_t i = s; i < e; ++i) {
            const BVHPrimitive &bp = bvhPrimitives[i];
#ifndef PBRT_CONSERVATIVE_FP
            int b = int(((bp.pMin[dim] + bp.pMax[dim]) - twoCMinDim) * halfInvScale);
            if (b >= nBuckets)
                b = nBuckets - 1;
            else if (b < 0)
                b = 0;
#else
            int b = nBuckets * centroidBounds.Offset(bp.Centroid())[dim];
            if (b == nBuckets)
                b = nBuckets - 1;
#endif
            DCHECK_GE(b, 0);
            DCHECK_LT(b, nBuckets);
            lb[b].count++;
            lb[b].bounds.Union(bp);
        }
    });
    for (int c = 0; c < nChunks; ++c) {
        for (int b = 0; b < nBuckets; ++b) {
            buckets[b].count += chunkBuckets[c][b].count;
            buckets[b].bounds.Union(chunkBuckets[c][b].bounds);
        }
    }

    constexpr int nSplits = nBuckets - 1;
    Float costs[nSplits] = {};
    int countBelow = 0;
    SimdBounds boundBelow;
    for (int i = 0; i < nSplits; ++i) {
        if (buckets[i].count > 0) {
            boundBelow.Union(buckets[i].bounds);
            countBelow += buckets[i].count;
        }
        costs[i] = countBelow > 0 ? (countBelow * boundBelow.SurfaceArea()) : Infinity;
    }

    int countAbove = 0;
    SimdBounds boundAbove;
    for (int i = nSplits; i >= 1; --i) {
        if (buckets[i].count > 0) {
            boundAbove.Union(buckets[i].bounds);
            countAbove += buckets[i].count;
        }
        if (countAbove > 0)
            costs[i - 1] += countAbove * boundAbove.SurfaceArea();
        else
            costs[i - 1] = Infinity;
    }

    int minCostSplitBucket = -1;
    Float minCost = Infinity;
    for (int i = 0; i < nSplits; ++i) {
        if (costs[i] < minCost) {
            minCost = costs[i];
            minCostSplitBucket = i;
        }
    }
    Float leafCost = Float(nPrims);
    minCost = 1.f / 2.f + minCost / bounds.SurfaceArea();

    if (!(int(nPrims) > maxPrimsInNode || minCost < leafCost))
        return false;

#ifndef PBRT_CONSERVATIVE_FP
    const Float splitThreshold2 =
        twoCMinDim +
        Float(minCostSplitBucket + 1) * (Float(2) * cExtentDim / Float(nBuckets));
    int mid = int(ParallelPartitionWithBounds(
        bvhPrimitives, innerParThreshold,
        [dim, splitThreshold2](const BVHPrimitive &bp) {
            return (bp.pMin[dim] + bp.pMax[dim]) < splitThreshold2;
        },
        leftBounds, leftCentBounds, rightBounds, rightCentBounds));
#else
    int mid = int(ParallelPartitionWithBounds(
        bvhPrimitives, innerParThreshold,
        [dim, centroidBounds, minCostSplitBucket](const BVHPrimitive &bp) {
            int b = nBuckets * centroidBounds.Offset(bp.Centroid())[dim];
            if (b == nBuckets)
                b = nBuckets - 1;
            return b <= minCostSplitBucket;
        },
        leftBounds, leftCentBounds, rightBounds, rightCentBounds));
#endif
    if (mid == 0 || mid == int(nPrims)) {
        mid = int(nPrims / 2);
        ComputeRangeBounds(bvhPrimitives.subspan(0, mid), leftBounds, leftCentBounds);
        ComputeRangeBounds(bvhPrimitives.subspan(mid), rightBounds, rightCentBounds);
    }
    outMid = mid;
    return true;
}

// Outlined cold split kernel for uncommon non-SAH split methods (Middle / EqualCounts)
[[gnu::noinline, gnu::cold]] static bool ComputeBVHSplitNonSAH(
    BVHAggregate::SplitMethod splitMethod, pstd::span<BVHPrimitive> bvhPrimitives,
    const Bounds3f &bounds, const Bounds3f &centroidBounds, int leafStopThreshold,
    size_t innerParThreshold, int &outDim, int &outMid, Bounds3f &leftBounds,
    Bounds3f &leftCentBounds, Bounds3f &rightBounds, Bounds3f &rightCentBounds) {
    const size_t nPrims = bvhPrimitives.size();
    if (bounds.SurfaceArea() == 0 || int(nPrims) <= leafStopThreshold)
        return false;

    const int dim = centroidBounds.MaxDimension();
    if (centroidBounds.pMax[dim] == centroidBounds.pMin[dim])
        return false;

    outDim = dim;
    int mid = int(nPrims / 2);
    bool hasChildBounds = false;

    if (splitMethod == BVHAggregate::SplitMethod::Middle) {
        Float pmid = (centroidBounds.pMin[dim] + centroidBounds.pMax[dim]) / 2;
        mid = int(ParallelPartitionWithBounds(
            bvhPrimitives, innerParThreshold,
            [dim, pmid](const BVHPrimitive &pi) { return pi.Centroid()[dim] < pmid; },
            leftBounds, leftCentBounds, rightBounds, rightCentBounds));
        if (mid != 0 && mid != int(nPrims))
            hasChildBounds = true;
    }
    if (!hasChildBounds) {
        mid = int(nPrims / 2);
        std::nth_element(bvhPrimitives.begin(), bvhPrimitives.begin() + mid,
                         bvhPrimitives.end(),
                         [dim](const BVHPrimitive &a, const BVHPrimitive &b) {
                             return a.Centroid()[dim] < b.Centroid()[dim];
                         });
        ComputeRangeBounds(bvhPrimitives.subspan(0, mid), leftBounds, leftCentBounds);
        ComputeRangeBounds(bvhPrimitives.subspan(mid), rightBounds, rightCentBounds);
    }
    outMid = mid;
    return true;
}

}  // namespace

uint32_t BVHAggregate::buildRecursiveSerial(BVHBuildArena &arena,
                                            BVHBuildArenaCursor &cursor,
                                            pstd::span<BVHPrimitive> bvhPrimitives,
                                            int rangeStart, const Bounds3f &bounds,
                                            const Bounds3f &centroidBounds,
                                            int leafStopThreshold, int *totalNodes,
                                            std::vector<Primitive> *orderedPrims) {
    DCHECK_NE(bvhPrimitives.size(), 0);
    BVHBuildNode *node = nullptr;
    uint32_t nodeIdx = cursor.Alloc(arena, &node);
    ++(*totalNodes);

    const size_t nPrims = bvhPrimitives.size();
    int dim = 0, mid = 0;
    Bounds3f leftBounds, leftCentBounds, rightBounds, rightCentBounds;
    bool didSplit =
        (splitMethod == SplitMethod::SAH)
            ? ComputeBVHSplitSAHSerial(maxPrimsInNode, bvhPrimitives, bounds,
                                       centroidBounds, leafStopThreshold, dim, mid,
                                       leftBounds, leftCentBounds, rightBounds,
                                       rightCentBounds)
            : ComputeBVHSplitNonSAH(splitMethod, bvhPrimitives, bounds, centroidBounds,
                                    leafStopThreshold,
                                    std::numeric_limits<size_t>::max(), dim, mid,
                                    leftBounds, leftCentBounds, rightBounds,
                                    rightCentBounds);
    if (!didSplit) {
        if (orderedPrims) {
            for (size_t i = 0; i < nPrims; ++i)
                (*orderedPrims)[rangeStart + i] =
                    primitives[bvhPrimitives[i].primitiveIndex];
        }
        node->InitLeaf(rangeStart, nPrims, bounds);
        return nodeIdx;
    }

    uint32_t c0 = buildRecursiveSerial(
        arena, cursor, bvhPrimitives.subspan(0, mid), rangeStart, leftBounds,
        leftCentBounds, leafStopThreshold, totalNodes, orderedPrims);
    uint32_t c1 = buildRecursiveSerial(
        arena, cursor, bvhPrimitives.subspan(mid), rangeStart + mid, rightBounds,
        rightCentBounds, leafStopThreshold, totalNodes, orderedPrims);
    node->InitInterior(dim, c0, c1, Union(arena[c0].Bounds(), arena[c1].Bounds()));
    return nodeIdx;
}

uint32_t BVHAggregate::buildTopParallel(BVHBuildArena &arena,
                                        pstd::span<BVHPrimitive> bvhPrimitives,
                                        const Bounds3f &bounds,
                                        const Bounds3f &centroidBounds,
                                        int leafStopThreshold, size_t parThreshold,
                                        size_t innerParThreshold, int *totalNodes,
                                        std::vector<Primitive> *orderedPrims) {
    if (bvhPrimitives.size() <= parThreshold || RunningThreads() <= 1) {
        BVHBuildArenaCursor cursor;
        return buildRecursiveSerial(arena, cursor, bvhPrimitives, 0, bounds,
                                    centroidBounds, leafStopThreshold, totalNodes,
                                    orderedPrims);
    }

    struct FrontierTask {
        uint32_t parentIdx;
        uint8_t childSlot;
        pstd::span<BVHPrimitive> span;
        int rangeStart;
        Bounds3f bounds;
        Bounds3f centroidBounds;
    };

    ThreadLocal<BVHBuildArenaCursor> threadCursors;
    uint32_t rootIdx = bvh::kInvalidIndex;
    auto bindChild = [&](const FrontierTask &t, uint32_t childIdx) {
        if (t.parentIdx == bvh::kInvalidIndex)
            rootIdx = childIdx;
        else if (t.childSlot == 0)
            arena[t.parentIdx].SetChild0(childIdx);
        else
            arena[t.parentIdx].SetChild1(childIdx);
    };

    std::vector<FrontierTask> curLevel, nextLevel, leafFrontier;
    curLevel.push_back(FrontierTask{bvh::kInvalidIndex, 0, bvhPrimitives, 0,
                                    bounds, centroidBounds});
    std::atomic<int> atomicTotalNodes{0};

    // Zero-copy ping-pong level-synchronous parallel top-split
    while (!curLevel.empty()) {
        std::vector<FrontierTask> bigTasks, medTasks;
        for (const FrontierTask &t : curLevel) {
            if (t.span.size() >= innerParThreshold)
                bigTasks.push_back(t);
            else if (t.span.size() > parThreshold)
                medTasks.push_back(t);
            else
                leafFrontier.push_back(t);
        }

        // Huge tasks: split one by one with all cores cooperating inside binning & partition
        if (!bigTasks.empty()) {
            BVHBuildArenaCursor &mainCursor = threadCursors.Get();
            int localNodes = 0;
            for (FrontierTask &t : bigTasks) {
                BVHBuildNode *node = nullptr;
                uint32_t nodeIdx = mainCursor.Alloc(arena, &node);
                ++localNodes;
                int dim = 0, mid = 0;
                Bounds3f lB, lCB, rB, rCB;
                bool didSplit =
                    (splitMethod == SplitMethod::SAH)
                        ? ComputeBVHSplitSAHParallel(maxPrimsInNode, t.span, t.bounds,
                                                     t.centroidBounds, leafStopThreshold,
                                                     innerParThreshold, dim, mid, lB, lCB,
                                                     rB, rCB)
                        : ComputeBVHSplitNonSAH(splitMethod, t.span, t.bounds,
                                                t.centroidBounds, leafStopThreshold,
                                                innerParThreshold, dim, mid, lB, lCB, rB,
                                                rCB);
                if (!didSplit) {
                    if (orderedPrims) {
                        for (size_t i = 0; i < t.span.size(); ++i)
                            (*orderedPrims)[t.rangeStart + i] =
                                primitives[t.span[i].primitiveIndex];
                    }
                    node->InitLeaf(t.rangeStart, t.span.size(), t.bounds);
                    bindChild(t, nodeIdx);
                } else {
                    node->InitInteriorPlaceholder(dim, t.bounds);
                    bindChild(t, nodeIdx);
                    nextLevel.push_back(FrontierTask{nodeIdx, 0, t.span.subspan(0, mid),
                                                     t.rangeStart, lB, lCB});
                    nextLevel.push_back(FrontierTask{nodeIdx, 1, t.span.subspan(mid),
                                                     t.rangeStart + mid, rB, rCB});
                }
            }
            atomicTotalNodes.fetch_add(localNodes, std::memory_order_relaxed);
        }

        // Medium tasks: split all in one flat ParallelFor (disjoint subspans, zero nested barriers)
        if (!medTasks.empty()) {
            std::vector<std::array<FrontierTask, 2>> medChildren(medTasks.size());
            std::vector<uint8_t> medSplit(medTasks.size(), 0);
            ParallelFor(0, int64_t(medTasks.size()), [&](int64_t s, int64_t e) {
                BVHBuildArenaCursor &tCursor = threadCursors.Get();
                int localNodes = 0;
                for (int64_t idx = s; idx < e; ++idx) {
                    FrontierTask &t = medTasks[idx];
                    BVHBuildNode *node = nullptr;
                    uint32_t nodeIdx = tCursor.Alloc(arena, &node);
                    ++localNodes;
                    int dim = 0, mid = 0;
                    Bounds3f lB, lCB, rB, rCB;
                    bool didSplit =
                        (splitMethod == SplitMethod::SAH)
                            ? ComputeBVHSplitSAHSerial(maxPrimsInNode, t.span, t.bounds,
                                                       t.centroidBounds,
                                                       leafStopThreshold, dim, mid, lB,
                                                       lCB, rB, rCB)
                            : ComputeBVHSplitNonSAH(splitMethod, t.span, t.bounds,
                                                    t.centroidBounds, leafStopThreshold,
                                                    std::numeric_limits<size_t>::max(),
                                                    dim, mid, lB, lCB, rB, rCB);
                    if (!didSplit) {
                        if (orderedPrims) {
                            for (size_t i = 0; i < t.span.size(); ++i)
                                (*orderedPrims)[t.rangeStart + i] =
                                    primitives[t.span[i].primitiveIndex];
                        }
                        node->InitLeaf(t.rangeStart, t.span.size(), t.bounds);
                        bindChild(t, nodeIdx);
                    } else {
                        node->InitInteriorPlaceholder(dim, t.bounds);
                        bindChild(t, nodeIdx);
                        medChildren[idx][0] = FrontierTask{nodeIdx, 0,
                                                           t.span.subspan(0, mid),
                                                           t.rangeStart, lB, lCB};
                        medChildren[idx][1] = FrontierTask{nodeIdx, 1,
                                                           t.span.subspan(mid),
                                                           t.rangeStart + mid, rB, rCB};
                        medSplit[idx] = 1;
                    }
                }
                atomicTotalNodes.fetch_add(localNodes, std::memory_order_relaxed);
            });
            for (size_t i = 0; i < medTasks.size(); ++i) {
                if (medSplit[i]) {
                    nextLevel.push_back(medChildren[i][0]);
                    nextLevel.push_back(medChildren[i][1]);
                }
            }
        }

        curLevel.swap(nextLevel);
        nextLevel.clear();
    }

    // LPT-sorted dynamic 1-task-at-a-time parallel build over frontier subtrees
    if (!leafFrontier.empty()) {
        std::sort(leafFrontier.begin(), leafFrontier.end(),
                  [](const FrontierTask &a, const FrontierTask &b) {
                      return a.span.size() > b.span.size();
                  });
        std::atomic<size_t> nextTask{0};
        size_t nWorkers = std::min<size_t>(leafFrontier.size(), size_t(RunningThreads()));
        ParallelFor(0, int64_t(nWorkers), [&](int64_t) {
            BVHBuildArenaCursor &tCursor = threadCursors.Get();
            int localNodes = 0;
            while (true) {
                size_t idx = nextTask.fetch_add(1, std::memory_order_relaxed);
                if (idx >= leafFrontier.size())
                    break;
                const FrontierTask &ft = leafFrontier[idx];
                uint32_t childIdx = buildRecursiveSerial(
                    arena, tCursor, ft.span, ft.rangeStart, ft.bounds, ft.centroidBounds,
                    leafStopThreshold, &localNodes, orderedPrims);
                bindChild(ft, childIdx);
            }
            atomicTotalNodes.fetch_add(localNodes, std::memory_order_relaxed);
        });
    }

    *totalNodes += atomicTotalNodes.load(std::memory_order_relaxed);
    return bvh::CheckedNodeIndex(rootIdx);
}

uint32_t BVHAggregate::buildHLBVH(BVHBuildArena &arena,
                                  pstd::span<const BVHPrimitive> bvhPrimitives,
                                  std::atomic<int> *totalNodes,
                                  std::vector<Primitive> &orderedPrims) {
    // Compute bounding box of all primitive centroids
    Bounds3f bounds;
    for (const BVHPrimitive &prim : bvhPrimitives)
        bounds = Union(bounds, prim.Centroid());

    // Compute Morton indices of primitives
    std::vector<MortonPrimitive> mortonPrims(bvhPrimitives.size());
    ParallelFor(0, bvhPrimitives.size(), [&](int64_t i) {
        // Initialize _mortonPrims[i]_ for _i_th primitive
        constexpr int mortonBits = 10;
        constexpr int mortonScale = 1 << mortonBits;
        mortonPrims[i].primitiveIndex = bvhPrimitives[i].primitiveIndex;
        Vector3f centroidOffset = bounds.Offset(bvhPrimitives[i].Centroid());
        Vector3f offset = centroidOffset * mortonScale;
        mortonPrims[i].mortonCode = EncodeMorton3(offset.x, offset.y, offset.z);
    });

    // Radix sort primitive Morton indices
    RadixSort(&mortonPrims);

    // Create LBVH treelets at bottom of BVH
    // Find intervals of primitives for each treelet
    std::vector<LBVHTreelet> treeletsToBuild;
    for (size_t start = 0, end = 1; end <= mortonPrims.size(); ++end) {
        uint32_t mask = 0b00111111111111000000000000000000;
        if (end == (int)mortonPrims.size() || ((mortonPrims[start].mortonCode & mask) !=
                                               (mortonPrims[end].mortonCode & mask))) {
            // Add entry to _treeletsToBuild_ for this treelet
            size_t nPrimitives = end - start;
            treeletsToBuild.push_back({start, nPrimitives, 0});

            start = end;
        }
    }

    // Create LBVHs for treelets in parallel
    std::atomic<int> orderedPrimsOffset(0);
    ThreadLocal<BVHBuildArenaCursor> threadCursors;
    ParallelFor(0, treeletsToBuild.size(), [&](int i) {
        // Generate _i_th LBVH treelet
        BVHBuildArenaCursor &cursor = threadCursors.Get();
        int nodesCreated = 0;
        const int firstBitIndex = 29 - 12;
        LBVHTreelet &tr = treeletsToBuild[i];
        tr.rootIdx = emitLBVH(
            arena, cursor, bvhPrimitives, &mortonPrims[tr.startIndex], tr.nPrimitives,
            &nodesCreated, orderedPrims, &orderedPrimsOffset, firstBitIndex);
        *totalNodes += nodesCreated;
    });

    // Create and return SAH BVH from LBVH treelets
    std::vector<uint32_t> finishedTreelets;
    finishedTreelets.reserve(treeletsToBuild.size());
    for (LBVHTreelet &treelet : treeletsToBuild)
        finishedTreelets.push_back(treelet.rootIdx);
    BVHBuildArenaCursor &upperCursor = threadCursors.Get();
    return buildUpperSAH(arena, upperCursor, finishedTreelets, 0,
                         int(finishedTreelets.size()), totalNodes);
}

uint32_t BVHAggregate::emitLBVH(BVHBuildArena &arena, BVHBuildArenaCursor &cursor,
                                pstd::span<const BVHPrimitive> bvhPrimitives,
                                MortonPrimitive *mortonPrims, int nPrimitives,
                                int *totalNodes, std::vector<Primitive> &orderedPrims,
                                std::atomic<int> *orderedPrimsOffset, int bitIndex) {
    CHECK_GT(nPrimitives, 0);
    if (bitIndex == -1 || nPrimitives < maxPrimsInNode) {
        // Create and return leaf node of LBVH treelet
        ++*totalNodes;
        BVHBuildNode *node = nullptr;
        uint32_t nodeIdx = cursor.Alloc(arena, &node);
        Bounds3f bounds;
        int firstPrimOffset = orderedPrimsOffset->fetch_add(nPrimitives);
        for (int i = 0; i < nPrimitives; ++i) {
            int primitiveIndex = mortonPrims[i].primitiveIndex;
            orderedPrims[firstPrimOffset + i] = primitives[primitiveIndex];
            bounds = Union(bounds, bvhPrimitives[primitiveIndex].Bounds());
        }
        node->InitLeaf(firstPrimOffset, nPrimitives, bounds);
        return nodeIdx;

    } else {
        int mask = 1 << bitIndex;
        // Advance to next subtree level if there is no LBVH split for this bit
        if ((mortonPrims[0].mortonCode & mask) ==
            (mortonPrims[nPrimitives - 1].mortonCode & mask))
            return emitLBVH(arena, cursor, bvhPrimitives, mortonPrims, nPrimitives,
                            totalNodes, orderedPrims, orderedPrimsOffset, bitIndex - 1);

        // Find LBVH split point for this dimension
        int splitOffset = FindInterval(nPrimitives, [&](int index) {
            return ((mortonPrims[0].mortonCode & mask) ==
                    (mortonPrims[index].mortonCode & mask));
        });
        ++splitOffset;
        CHECK_LE(splitOffset, nPrimitives - 1);
        CHECK_NE(mortonPrims[splitOffset - 1].mortonCode & mask,
                 mortonPrims[splitOffset].mortonCode & mask);

        // Create and return interior LBVH node
        (*totalNodes)++;
        BVHBuildNode *node = nullptr;
        uint32_t nodeIdx = cursor.Alloc(arena, &node);
        uint32_t lbvh[2] = {
            emitLBVH(arena, cursor, bvhPrimitives, mortonPrims, splitOffset, totalNodes,
                     orderedPrims, orderedPrimsOffset, bitIndex - 1),
            emitLBVH(arena, cursor, bvhPrimitives, &mortonPrims[splitOffset],
                     nPrimitives - splitOffset, totalNodes, orderedPrims,
                     orderedPrimsOffset, bitIndex - 1)};
        int axis = bitIndex % 3;
        node->InitInterior(axis, lbvh[0], lbvh[1],
                           Union(arena[lbvh[0]].Bounds(), arena[lbvh[1]].Bounds()));
        return nodeIdx;
    }
}

int BVHAggregate::flattenBVH(const BVHBuildArena &arena, uint32_t nodeIdx, int *offset) {
    const BVHBuildNode &node = arena[nodeIdx];
    LinearBVHNode *linearNode = &nodes[*offset];
    linearNode->bounds = node.Bounds();
    int nodeOffset = (*offset)++;
    if (node.IsBinaryLeaf()) {
        int nPrims = node.NPrimitives();
        CHECK_LT(nPrims, 65536);
        linearNode->primitivesOffset = node.FirstPrimOffset();
        linearNode->nPrimitives = uint16_t(nPrims);
    } else {
        // Create interior flattened BVH node
        linearNode->axis = uint8_t(node.SplitAxis());
        linearNode->nPrimitives = 0;
        flattenBVH(arena, node.Child0(), offset);
        linearNode->secondChildOffset = flattenBVH(arena, node.Child1(), offset);
    }
    return nodeOffset;
}

Bounds3f BVHAggregate::Bounds() const {
    return rootBounds;
}

BVHAggregate::~BVHAggregate() = default;

#ifdef PBRT_BVH_MBVH8
namespace {

enum : uint8_t {
    NODE_KIND_GENERIC   = 0,
    NODE_KIND_TRI       = 1,
    NODE_KIND_TRI_ALPHA = 2,
    NODE_KIND_CURVE     = 3,
    NODE_KIND_BLP       = 4,
    NODE_KIND_INSTANCE  = 5,
};

static void CollectSubtreePrimsToVec(const BVHBuildArena &arena, uint32_t nodeIdx,
                                     std::vector<int> &outPrims) {
    const BVHBuildNode &node = arena[nodeIdx];
    if (node.IsBinaryLeaf()) {
        int first = node.FirstPrimOffset();
        int n = node.NPrimitives();
        for (int i = 0; i < n; ++i)
            outPrims.push_back(first + i);
        return;
    }
    CollectSubtreePrimsToVec(arena, node.Child0(), outPrims);
    CollectSubtreePrimsToVec(arena, node.Child1(), outPrims);
}

static void CollectSubtreePrimsToBuf(const BVHBuildArena &arena, uint32_t nodeIdx,
                                     int *buf, int &n) {
    const BVHBuildNode &node = arena[nodeIdx];
    if (node.IsBinaryLeaf()) {
        int first = node.FirstPrimOffset();
        int np = node.NPrimitives();
        for (int i = 0; i < np; ++i)
            buf[n++] = first + i;
        return;
    }
    CollectSubtreePrimsToBuf(arena, node.Child0(), buf, n);
    CollectSubtreePrimsToBuf(arena, node.Child1(), buf, n);
}

static int ExpandMBVHChildren(const BVHBuildArena &arena, uint32_t nodeIdx,
                              uint32_t outChildren[8]) {
    const BVHBuildNode &n = arena[nodeIdx];
    if (n.IsMBVHLeaf()) {
        outChildren[0] = nodeIdx;
        return 1;
    }
    outChildren[0] = n.Child0();
    outChildren[1] = n.Child1();
    int nChildren = 2;
    while (nChildren < 8) {
        int bestSlot = -1;
        float bestSA = -1.f;
        for (int i = 0; i < nChildren; ++i) {
            const BVHBuildNode &cn = arena[outChildren[i]];
            if (!cn.IsMBVHLeaf()) {
                float sa = cn.Bounds().SurfaceArea();
                if (sa > bestSA) {
                    bestSA = sa;
                    bestSlot = i;
                }
            }
        }
        if (bestSlot < 0)
            break;
        const BVHBuildNode &exp = arena[outChildren[bestSlot]];
        outChildren[bestSlot] = exp.Child0();
        outChildren[nChildren++] = exp.Child1();
    }
    return nChildren;
}

static inline Tri8HitMeta MakeHitMeta(const Triangle *tri, Material mat,
                                      const GeometricPrimitive *extraGp) {
    Tri8HitMeta hm;
    hm.triIndex = tri->TriIndex();
    if (extraGp) {
        hm.meshIndexAndFlags = uint32_t(tri->MeshIndex()) | 0x80000000u;
        hm.payload = uint64_t(reinterpret_cast<uintptr_t>(extraGp));
    } else {
        hm.meshIndexAndFlags = uint32_t(tri->MeshIndex());
        std::memcpy(&hm.payload, static_cast<const void *>(&mat), sizeof(Material));
    }
    return hm;
}

// Conservative outward-rounded 8-bit quantization into 128B MBVH8Node
static inline void PackQuantizedNode(MBVH8Node &dst, int outSlot,
                                     const Bounds3f childBounds[8],
                                     const int32_t childIdx[8],
                                     const uint8_t childTypes[8]) {
    std::memset(&dst, 0, sizeof(dst));
    if (outSlot == 0)
        return;

    Bounds3f parentBounds = childBounds[0];
    for (int i = 1; i < outSlot; ++i)
        parentBounds = Union(parentBounds, childBounds[i]);

    for (int a = 0; a < 3; ++a) {
        float orig = parentBounds.pMin[a];
        float hi = parentBounds.pMax[a];
        double extentD = double(hi) - double(orig);
        dst.origin[a] = orig;
        if (!(extentD > 0.0) || !std::isfinite(extentD)) {
            dst.scale[a] = 0.f;
            for (int i = 0; i < outSlot; ++i) {
                dst.qMin[a][i] = 0;
                dst.qMax[a][i] = 0;
            }
        } else {
            float s = float(extentD / 255.0);
            if (!(s > 0.f))
                s = std::numeric_limits<float>::min();
            while (std::isfinite(s) &&
                   (orig + 255.f * s < hi || std::fma(255.f, s, orig) < hi))
                s = NextFloatUp(s);
            dst.scale[a] = s;
            double invS = 1.0 / double(s);
            for (int i = 0; i < outSlot; ++i) {
                float cMin = childBounds[i].pMin[a];
                float cMax = childBounds[i].pMax[a];
                int qiMin =
                    Clamp(int(std::floor((double(cMin) - double(orig)) * invS)), 0, 255);
                while (qiMin > 0 &&
                       (orig + float(qiMin) * s > cMin ||
                        std::fma(float(qiMin), s, orig) > cMin))
                    --qiMin;
                int qiMax =
                    Clamp(int(std::ceil((double(cMax) - double(orig)) * invS)), 0, 255);
                while (qiMax < 255 &&
                       (orig + float(qiMax) * s < cMax ||
                        std::fma(float(qiMax), s, orig) < cMax))
                    ++qiMax;
                dst.qMin[a][i] = uint8_t(qiMin);
                dst.qMax[a][i] = uint8_t(qiMax);
            }
        }
        for (int i = outSlot; i < 8; ++i) {
            dst.qMin[a][i] = 255;
            dst.qMax[a][i] = 0;
        }
    }

    for (int i = 0; i < outSlot; ++i) {
        dst.child[i] = childIdx[i];
        dst.childType[i] = childTypes[i];
    }
    for (int i = outSlot; i < 8; ++i) {
        dst.child[i] = 0;
        dst.childType[i] = MBVH8_EMPTY;
    }
    dst.validMask = uint8_t((1u << outSlot) - 1u);
}

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline __m256 DiffOfProd8(
    __m256 a, __m256 b, __m256 c, __m256 d) {
    __m256 cd = _mm256_mul_ps(c, d);
    __m256 dop = _mm256_fmsub_ps(a, b, cd);   // FMA(a, b, -cd)
    __m256 err = _mm256_fnmadd_ps(c, d, cd);  // FMA(-c, d, cd)
    return _mm256_add_ps(dop, err);
}

static inline RayTriPrecomp MakeRayTriPrecomp(const Ray &ray) {
    RayTriPrecomp rp;
    rp.kz = MaxComponentIndex(Abs(ray.d));
    rp.kx = (rp.kz == 2) ? 0 : rp.kz + 1;
    rp.ky = (rp.kx == 2) ? 0 : rp.kx + 1;
    Vector3f d = Permute(ray.d, {rp.kx, rp.ky, rp.kz});
    rp.ox = ray.o[rp.kx];
    rp.oy = ray.o[rp.ky];
    rp.oz = ray.o[rp.kz];
    rp.sx = -d.x / d.z;
    rp.sy = -d.y / d.z;
    rp.sz = 1.f / d.z;
    return rp;
}

// Zero-spill 8-triangle edge computation (v1 -> v2 -> e0 -> v0 -> e1,e2; peak live YMM <= 11)
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline void ComputeTri8Edges(
    const Tri8Verts &blk, const RayTriPrecomp &rp, __m256 &e0, __m256 &e1, __m256 &e2) {
    __m256 vOx = _mm256_broadcast_ss(&rp.ox);
    __m256 vOy = _mm256_broadcast_ss(&rp.oy);
    __m256 vOz = _mm256_broadcast_ss(&rp.oz);
    __m256 vSx = _mm256_broadcast_ss(&rp.sx);
    __m256 vSy = _mm256_broadcast_ss(&rp.sy);

    // v1 -> p1tx, p1ty (p1tz dies immediately)
    __m256 p1tz = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kz]), vOz);
    __m256 p1tx = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kx]), vOx);
    __m256 p1ty = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.ky]), vOy);
#ifndef PBRT_CONSERVATIVE_FP
    p1tx = _mm256_fmadd_ps(vSx, p1tz, p1tx);
    p1ty = _mm256_fmadd_ps(vSy, p1tz, p1ty);
#else
    p1tx = _mm256_add_ps(p1tx, _mm256_mul_ps(vSx, p1tz));
    p1ty = _mm256_add_ps(p1ty, _mm256_mul_ps(vSy, p1tz));
#endif

    // v2 -> p2tx, p2ty (p2tz dies immediately)
    __m256 p2tz = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kz]), vOz);
    __m256 p2tx = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kx]), vOx);
    __m256 p2ty = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.ky]), vOy);
#ifndef PBRT_CONSERVATIVE_FP
    p2tx = _mm256_fmadd_ps(vSx, p2tz, p2tx);
    p2ty = _mm256_fmadd_ps(vSy, p2tz, p2ty);
#else
    p2tx = _mm256_add_ps(p2tx, _mm256_mul_ps(vSx, p2tz));
    p2ty = _mm256_add_ps(p2ty, _mm256_mul_ps(vSy, p2tz));
#endif

    // Compute e0 before loading v0 so peak live YMMs stay <= 11
    e0 = DiffOfProd8(p1tx, p2ty, p1ty, p2tx);

    // v0 -> p0tx, p0ty (p0tz dies immediately)
    __m256 p0tz = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kz]), vOz);
    __m256 p0tx = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kx]), vOx);
    __m256 p0ty = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.ky]), vOy);
#ifndef PBRT_CONSERVATIVE_FP
    p0tx = _mm256_fmadd_ps(vSx, p0tz, p0tx);
    p0ty = _mm256_fmadd_ps(vSy, p0tz, p0ty);
#else
    p0tx = _mm256_add_ps(p0tx, _mm256_mul_ps(vSx, p0tz));
    p0ty = _mm256_add_ps(p0ty, _mm256_mul_ps(vSy, p0tz));
#endif

    // Compute e1 (p2tx, p2ty die right after) and e2 (p0tx..p1ty die right after)
    e1 = DiffOfProd8(p2tx, p0ty, p2ty, p0tx);
    e2 = DiffOfProd8(p0tx, p1ty, p0ty, p1tx);
}

// Cold outlined exact-edge double-precision fallback for opaque triangles
[[gnu::noinline]] static bool IntersectTri8ClosestFallback(
    const Tri8Verts &blk, uint32_t fbMask, const Ray &ray, float &tMax,
    TriangleIntersection &bestTi, int &bestLane) {
    bool hitAny = false;
    while (fbMask) {
        int lane = __builtin_ctz(fbMask);
        fbMask &= fbMask - 1;
        Point3f p0(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        Point3f p1(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        Point3f p2(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        if (auto ti = IntersectTriangle(ray, tMax, p0, p1, p2)) {
            tMax = ti->t;
            bestTi = *ti;
            bestLane = lane;
            hitAny = true;
        }
    }
    return hitAny;
}

[[gnu::noinline]] static bool IntersectTri8AnyFallback(const Tri8Verts &blk,
                                                       uint32_t fbMask, const Ray &ray,
                                                       float tMax) {
    while (fbMask) {
        int lane = __builtin_ctz(fbMask);
        fbMask &= fbMask - 1;
        Point3f p0(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        Point3f p1(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        Point3f p2(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        if (IntersectTriangle(ray, tMax, p0, p1, p2).has_value())
            return true;
    }
    return false;
}

// Outlined hit verification tail for closest-hit Tri8 (keeps 0 stack spills on 95% miss path)
PBRT_MBVH8_TARGET [[gnu::noinline]] static bool IntersectTri8ClosestHitTail(
    const Tri8Verts &blk, uint32_t candMask, __m256 e0, __m256 e1, __m256 e2,
    const Ray &ray, const RayTriPrecomp &rp, float &tMax, TriangleIntersection &bestTi,
    int &bestLane) {
    __m256 vZero = _mm256_setzero_ps();
    bool hitAny = false;

    __m256 zeroEdge = _mm256_or_ps(_mm256_cmp_ps(e0, vZero, _CMP_EQ_OQ),
                      _mm256_or_ps(_mm256_cmp_ps(e1, vZero, _CMP_EQ_OQ),
                                   _mm256_cmp_ps(e2, vZero, _CMP_EQ_OQ)));
    uint32_t fbMask = uint32_t(_mm256_movemask_ps(zeroEdge)) & candMask;
    if (fbMask) [[unlikely]] {
        candMask &= ~fbMask;
        hitAny = IntersectTri8ClosestFallback(blk, fbMask, ray, tMax, bestTi, bestLane);
        if (!candMask)
            return hitAny;
    }

    __m256 det = _mm256_add_ps(_mm256_add_ps(e0, e1), e2);
    __m256 vOz = _mm256_broadcast_ss(&rp.oz);
    __m256 vSz = _mm256_broadcast_ss(&rp.sz);
    __m256 p0tz = _mm256_mul_ps(_mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kz]), vOz), vSz);
    __m256 p1tz = _mm256_mul_ps(_mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kz]), vOz), vSz);
    __m256 p2tz = _mm256_mul_ps(_mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kz]), vOz), vSz);
#ifndef PBRT_CONSERVATIVE_FP
    __m256 tScaled =
        _mm256_fmadd_ps(e0, p0tz, _mm256_fmadd_ps(e1, p1tz, _mm256_mul_ps(e2, p2tz)));
#else
    __m256 tScaled = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(e0, p0tz),
                                                 _mm256_mul_ps(e1, p1tz)),
                                   _mm256_mul_ps(e2, p2tz));
#endif

    __m256 tMaxDet = _mm256_mul_ps(_mm256_set1_ps(tMax), det);
    __m256 detPos = _mm256_cmp_ps(det, vZero, _CMP_GT_OQ);
    __m256 okPos = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_GT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_LE_OQ));
    __m256 okNeg = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_LT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_GE_OQ));
    __m256 okT = _mm256_blendv_ps(okNeg, okPos, detPos);
    candMask &= uint32_t(_mm256_movemask_ps(okT));
    if (!candMask)
        return hitAny;

    alignas(32) float e0a[8], e1a[8], e2a[8], deta[8], tsa[8];
    _mm256_store_ps(e0a, e0);
    _mm256_store_ps(e1a, e1);
    _mm256_store_ps(e2a, e2);
    _mm256_store_ps(deta, det);
    _mm256_store_ps(tsa, tScaled);

    while (candMask) {
        int lane = __builtin_ctz(candMask);
        candMask &= candMask - 1;
        float dL = deta[lane];
        float tsL = tsa[lane];
        if (dL < 0.f) {
            if (tsL >= 0.f || tsL < tMax * dL)
                continue;
        } else {
            if (tsL <= 0.f || tsL > tMax * dL)
                continue;
        }
        float invDet = 1.f / dL;
        float b0 = e0a[lane] * invDet;
        float b1 = e1a[lane] * invDet;
        float b2 = e2a[lane] * invDet;
        float t = tsL * invDet;

        float p0zRaw = blk.p0[rp.kz][lane] - rp.oz;
        float p1zRaw = blk.p1[rp.kz][lane] - rp.oz;
        float p2zRaw = blk.p2[rp.kz][lane] - rp.oz;
#ifndef PBRT_CONSERVATIVE_FP
        float p0x = std::fma(rp.sx, p0zRaw, blk.p0[rp.kx][lane] - rp.ox);
        float p0y = std::fma(rp.sy, p0zRaw, blk.p0[rp.ky][lane] - rp.oy);
        float p1x = std::fma(rp.sx, p1zRaw, blk.p1[rp.kx][lane] - rp.ox);
        float p1y = std::fma(rp.sy, p1zRaw, blk.p1[rp.ky][lane] - rp.oy);
        float p2x = std::fma(rp.sx, p2zRaw, blk.p2[rp.kx][lane] - rp.ox);
        float p2y = std::fma(rp.sy, p2zRaw, blk.p2[rp.ky][lane] - rp.oy);
#else
        float p0x = (blk.p0[rp.kx][lane] - rp.ox) + rp.sx * p0zRaw;
        float p0y = (blk.p0[rp.ky][lane] - rp.oy) + rp.sy * p0zRaw;
        float p1x = (blk.p1[rp.kx][lane] - rp.ox) + rp.sx * p1zRaw;
        float p1y = (blk.p1[rp.ky][lane] - rp.oy) + rp.sy * p1zRaw;
        float p2x = (blk.p2[rp.kx][lane] - rp.ox) + rp.sx * p2zRaw;
        float p2y = (blk.p2[rp.ky][lane] - rp.oy) + rp.sy * p2zRaw;
#endif
        float p0z = p0zRaw * rp.sz;
        float p1z = p1zRaw * rp.sz;
        float p2z = p2zRaw * rp.sz;

        float maxZt = std::max(std::abs(p0z), std::max(std::abs(p1z), std::abs(p2z)));
        float deltaZ = gamma(3) * maxZt;
        float maxXt = std::max(std::abs(p0x), std::max(std::abs(p1x), std::abs(p2x)));
        float maxYt = std::max(std::abs(p0y), std::max(std::abs(p1y), std::abs(p2y)));
        float deltaX = gamma(5) * (maxXt + maxZt);
        float deltaY = gamma(5) * (maxYt + maxZt);
        float deltaE = 2.f * (gamma(2) * maxXt * maxYt + deltaY * maxXt + deltaX * maxYt);
        float maxE = std::max(std::abs(e0a[lane]),
                              std::max(std::abs(e1a[lane]), std::abs(e2a[lane])));
        float deltaT =
            3.f * (gamma(3) * maxE * maxZt + deltaE * maxZt + deltaZ * maxE) *
            std::abs(invDet);
        if (t <= deltaT)
            continue;

        tMax = t;
        bestTi = TriangleIntersection{b0, b1, b2, t};
        bestLane = lane;
        hitAny = true;
    }
    return hitAny;
}

// Bit-exact AVX2 Woop-Benthin-Wald 8-triangle intersection (closest hit, 0 spills on miss)
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline bool IntersectTri8Closest(
    const Tri8Verts &blk, int count, const Ray &ray, const RayTriPrecomp &rp,
    float &tMax, TriangleIntersection &bestTi, int &bestLane) {
    uint32_t validMask = (1u << count) - 1u;
    __m256 e0, e1, e2;
    ComputeTri8Edges(blk, rp, e0, e1, e2);

    __m256 vZero = _mm256_setzero_ps();
    __m256 minE = _mm256_min_ps(e0, _mm256_min_ps(e1, e2));
    __m256 maxE = _mm256_max_ps(e0, _mm256_max_ps(e1, e2));
    __m256 candV = _mm256_or_ps(_mm256_cmp_ps(minE, vZero, _CMP_GE_OQ),
                                _mm256_cmp_ps(maxE, vZero, _CMP_LE_OQ));
    uint32_t candMask = uint32_t(_mm256_movemask_ps(candV)) & validMask;
    if (!candMask) [[likely]]
        return false;

    return IntersectTri8ClosestHitTail(blk, candMask, e0, e1, e2, ray, rp, tMax, bestTi,
                                       bestLane);
}

// Outlined any-hit shadow tail: computes deltaT entirely in AVX2 registers (ZERO stack spill!)
PBRT_MBVH8_TARGET [[gnu::noinline]] static bool IntersectTri8AnyHitTail(
    const Tri8Verts &blk, uint32_t candMask, __m256 e0, __m256 e1, __m256 e2,
    const Ray &ray, const RayTriPrecomp &rp, float tMax) {
    __m256 vZero = _mm256_setzero_ps();
    __m256 zeroEdge = _mm256_or_ps(_mm256_cmp_ps(e0, vZero, _CMP_EQ_OQ),
                      _mm256_or_ps(_mm256_cmp_ps(e1, vZero, _CMP_EQ_OQ),
                                   _mm256_cmp_ps(e2, vZero, _CMP_EQ_OQ)));
    uint32_t fbMask = uint32_t(_mm256_movemask_ps(zeroEdge)) & candMask;
    if (fbMask) [[unlikely]] {
        candMask &= ~fbMask;
        if (IntersectTri8AnyFallback(blk, fbMask, ray, tMax))
            return true;
        if (!candMask)
            return false;
    }

    __m256 det = _mm256_add_ps(_mm256_add_ps(e0, e1), e2);
    __m256 vOz = _mm256_broadcast_ss(&rp.oz);
    __m256 vSz = _mm256_broadcast_ss(&rp.sz);
    __m256 p0tzRaw = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kz]), vOz);
    __m256 p1tzRaw = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kz]), vOz);
    __m256 p2tzRaw = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kz]), vOz);
    __m256 p0tz = _mm256_mul_ps(p0tzRaw, vSz);
    __m256 p1tz = _mm256_mul_ps(p1tzRaw, vSz);
    __m256 p2tz = _mm256_mul_ps(p2tzRaw, vSz);
#ifndef PBRT_CONSERVATIVE_FP
    __m256 tScaled =
        _mm256_fmadd_ps(e0, p0tz, _mm256_fmadd_ps(e1, p1tz, _mm256_mul_ps(e2, p2tz)));
#else
    __m256 tScaled = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(e0, p0tz),
                                                 _mm256_mul_ps(e1, p1tz)),
                                   _mm256_mul_ps(e2, p2tz));
#endif

    __m256 tMaxDet = _mm256_mul_ps(_mm256_set1_ps(tMax), det);
    __m256 detPos = _mm256_cmp_ps(det, vZero, _CMP_GT_OQ);
    __m256 okPos = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_GT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_LE_OQ));
    __m256 okNeg = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_LT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_GE_OQ));
    __m256 okT = _mm256_blendv_ps(okNeg, okPos, detPos);
    candMask &= uint32_t(_mm256_movemask_ps(okT));
    if (!candMask)
        return false;

    // Exact watertight deltaT check fully in AVX2 registers (zero stack spill!)
    __m256 vSignMask = _mm256_set1_ps(-0.0f);
    __m256 maxZt = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, p0tz),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, p1tz),
                      _mm256_andnot_ps(vSignMask, p2tz)));
    __m256 maxE = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, e0),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, e1),
                      _mm256_andnot_ps(vSignMask, e2)));

    __m256 vOx = _mm256_broadcast_ss(&rp.ox);
    __m256 vSx = _mm256_broadcast_ss(&rp.sx);
    __m256 p0x = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kx]), vOx);
    __m256 p1x = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kx]), vOx);
    __m256 p2x = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kx]), vOx);
#ifndef PBRT_CONSERVATIVE_FP
    p0x = _mm256_fmadd_ps(vSx, p0tzRaw, p0x);
    p1x = _mm256_fmadd_ps(vSx, p1tzRaw, p1x);
    p2x = _mm256_fmadd_ps(vSx, p2tzRaw, p2x);
#else
    p0x = _mm256_add_ps(p0x, _mm256_mul_ps(vSx, p0tzRaw));
    p1x = _mm256_add_ps(p1x, _mm256_mul_ps(vSx, p1tzRaw));
    p2x = _mm256_add_ps(p2x, _mm256_mul_ps(vSx, p2tzRaw));
#endif
    __m256 maxXt = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, p0x),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, p1x),
                      _mm256_andnot_ps(vSignMask, p2x)));

    __m256 vOy = _mm256_broadcast_ss(&rp.oy);
    __m256 vSy = _mm256_broadcast_ss(&rp.sy);
    __m256 p0y = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.ky]), vOy);
    __m256 p1y = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.ky]), vOy);
    __m256 p2y = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.ky]), vOy);
#ifndef PBRT_CONSERVATIVE_FP
    p0y = _mm256_fmadd_ps(vSy, p0tzRaw, p0y);
    p1y = _mm256_fmadd_ps(vSy, p1tzRaw, p1y);
    p2y = _mm256_fmadd_ps(vSy, p2tzRaw, p2y);
#else
    p0y = _mm256_add_ps(p0y, _mm256_mul_ps(vSy, p0tzRaw));
    p1y = _mm256_add_ps(p1y, _mm256_mul_ps(vSy, p1tzRaw));
    p2y = _mm256_add_ps(p2y, _mm256_mul_ps(vSy, p2tzRaw));
#endif
    __m256 maxYt = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, p0y),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, p1y),
                      _mm256_andnot_ps(vSignMask, p2y)));

    __m256 vG2 = _mm256_set1_ps(gamma(2));
    __m256 vG3 = _mm256_set1_ps(gamma(3));
    __m256 vG5 = _mm256_set1_ps(gamma(5));
    __m256 deltaZ = _mm256_mul_ps(vG3, maxZt);
    __m256 deltaX = _mm256_mul_ps(vG5, _mm256_add_ps(maxXt, maxZt));
    __m256 deltaY = _mm256_mul_ps(vG5, _mm256_add_ps(maxYt, maxZt));
    __m256 deltaE = _mm256_mul_ps(
        _mm256_set1_ps(2.f),
        _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(_mm256_mul_ps(vG2, maxXt), maxYt),
                                    _mm256_mul_ps(deltaY, maxXt)),
                      _mm256_mul_ps(deltaX, maxYt)));
    __m256 invDet = _mm256_div_ps(_mm256_set1_ps(1.f), det);
    __m256 t = _mm256_mul_ps(tScaled, invDet);
    __m256 deltaT = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_set1_ps(3.f),
            _mm256_add_ps(
                _mm256_add_ps(_mm256_mul_ps(_mm256_mul_ps(vG3, maxE), maxZt),
                              _mm256_mul_ps(deltaE, maxZt)),
                _mm256_mul_ps(deltaZ, maxE))),
        _mm256_andnot_ps(vSignMask, invDet));
    uint32_t hitMask =
        uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(t, deltaT, _CMP_GT_OQ))) & candMask;
    return hitMask != 0;
}

// Bit-exact AVX2 Woop-Benthin-Wald 8-triangle any-hit shadow intersection
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline bool IntersectTri8Any(
    const Tri8Verts &blk, int count, const Ray &ray, const RayTriPrecomp &rp,
    float tMax) {
    uint32_t validMask = (1u << count) - 1u;
    __m256 e0, e1, e2;
    ComputeTri8Edges(blk, rp, e0, e1, e2);

    __m256 vZero = _mm256_setzero_ps();
    __m256 minE = _mm256_min_ps(e0, _mm256_min_ps(e1, e2));
    __m256 maxE = _mm256_max_ps(e0, _mm256_max_ps(e1, e2));
    __m256 candV = _mm256_or_ps(_mm256_cmp_ps(minE, vZero, _CMP_GE_OQ),
                                _mm256_cmp_ps(maxE, vZero, _CMP_LE_OQ));
    uint32_t candMask = uint32_t(_mm256_movemask_ps(candV)) & validMask;
    if (!candMask) [[likely]]
        return false;

    return IntersectTri8AnyHitTail(blk, candMask, e0, e1, e2, ray, rp, tMax);
}

// Fast alpha evaluation on a candidate triangle hit without building SurfaceInteraction
static inline bool PassTriAlpha(const Tri8Verts &blk, const Tri8AlphaMeta &am, int lane,
                                float b0, float b1, float b2, float t, const Ray &ray) {
    FloatTexture alphaTex = am.alpha[lane];
    if (!alphaTex)
        return true;
    Point2f uvHit = b0 * am.uv0[lane] + b1 * am.uv1[lane] + b2 * am.uv2[lane];
    Point3f p0(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
    Point3f p1(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
    Point3f p2(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
    Point3f pHit = b0 * p0 + b1 * p1 + b2 * p2;
    TextureEvalContext ctx;
    ctx.p = pHit;
    ctx.uv = uvHit;
    Float a;
    if (const FloatImageTexture *fit = alphaTex.CastOrNullptr<FloatImageTexture>())
        a = fit->Evaluate(ctx);
    else if (const FloatConstantTexture *fct =
                 alphaTex.CastOrNullptr<FloatConstantTexture>())
        a = fct->Evaluate(ctx);
    else
        a = alphaTex.Evaluate(ctx);
    if (a < 1.f) {
        Float u = (a <= 0.f) ? 1.f : HashFloat(ray.o, ray.d, t);
        if (u > a)
            return false;
    }
    return true;
}

[[gnu::noinline]] static bool IntersectTri8AlphaClosestFallback(
    const Tri8Verts &blk, const Tri8AlphaMeta &am, uint32_t fbMask, const Ray &ray,
    float &tMax, TriangleIntersection &bestTi, int &bestLane) {
    bool hitAny = false;
    while (fbMask) {
        int lane = __builtin_ctz(fbMask);
        fbMask &= fbMask - 1;
        Point3f p0(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        Point3f p1(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        Point3f p2(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        if (auto ti = IntersectTriangle(ray, tMax, p0, p1, p2)) {
            if (!PassTriAlpha(blk, am, lane, ti->b0, ti->b1, ti->b2, ti->t, ray))
                continue;
            tMax = ti->t;
            bestTi = *ti;
            bestLane = lane;
            hitAny = true;
        }
    }
    return hitAny;
}

[[gnu::noinline]] static bool IntersectTri8AlphaAnyFallback(
    const Tri8Verts &blk, const Tri8AlphaMeta &am, uint32_t fbMask, const Ray &ray,
    float tMax) {
    while (fbMask) {
        int lane = __builtin_ctz(fbMask);
        fbMask &= fbMask - 1;
        Point3f p0(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
        Point3f p1(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
        Point3f p2(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
        if (auto ti = IntersectTriangle(ray, tMax, p0, p1, p2)) {
            if (PassTriAlpha(blk, am, lane, ti->b0, ti->b1, ti->b2, ti->t, ray))
                return true;
        }
    }
    return false;
}

PBRT_MBVH8_TARGET [[gnu::noinline]] static bool IntersectTri8AlphaClosestHitTail(
    const Tri8Verts &blk, const Tri8AlphaMeta &am, uint32_t candMask, __m256 e0,
    __m256 e1, __m256 e2, const Ray &ray, const RayTriPrecomp &rp, float &tMax,
    TriangleIntersection &bestTi, int &bestLane) {
    __m256 vZero = _mm256_setzero_ps();
    bool hitAny = false;

    __m256 zeroEdge = _mm256_or_ps(_mm256_cmp_ps(e0, vZero, _CMP_EQ_OQ),
                      _mm256_or_ps(_mm256_cmp_ps(e1, vZero, _CMP_EQ_OQ),
                                   _mm256_cmp_ps(e2, vZero, _CMP_EQ_OQ)));
    uint32_t fbMask = uint32_t(_mm256_movemask_ps(zeroEdge)) & candMask;
    if (fbMask) [[unlikely]] {
        candMask &= ~fbMask;
        hitAny = IntersectTri8AlphaClosestFallback(blk, am, fbMask, ray, tMax, bestTi,
                                                   bestLane);
        if (!candMask)
            return hitAny;
    }

    __m256 det = _mm256_add_ps(_mm256_add_ps(e0, e1), e2);
    __m256 vOz = _mm256_broadcast_ss(&rp.oz);
    __m256 vSz = _mm256_broadcast_ss(&rp.sz);
    __m256 p0tz = _mm256_mul_ps(_mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kz]), vOz), vSz);
    __m256 p1tz = _mm256_mul_ps(_mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kz]), vOz), vSz);
    __m256 p2tz = _mm256_mul_ps(_mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kz]), vOz), vSz);
#ifndef PBRT_CONSERVATIVE_FP
    __m256 tScaled =
        _mm256_fmadd_ps(e0, p0tz, _mm256_fmadd_ps(e1, p1tz, _mm256_mul_ps(e2, p2tz)));
#else
    __m256 tScaled = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(e0, p0tz),
                                                 _mm256_mul_ps(e1, p1tz)),
                                   _mm256_mul_ps(e2, p2tz));
#endif

    __m256 tMaxDet = _mm256_mul_ps(_mm256_set1_ps(tMax), det);
    __m256 detPos = _mm256_cmp_ps(det, vZero, _CMP_GT_OQ);
    __m256 okPos = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_GT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_LE_OQ));
    __m256 okNeg = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_LT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_GE_OQ));
    __m256 okT = _mm256_blendv_ps(okNeg, okPos, detPos);
    candMask &= uint32_t(_mm256_movemask_ps(okT));
    if (!candMask)
        return hitAny;

    alignas(32) float e0a[8], e1a[8], e2a[8], deta[8], tsa[8];
    _mm256_store_ps(e0a, e0);
    _mm256_store_ps(e1a, e1);
    _mm256_store_ps(e2a, e2);
    _mm256_store_ps(deta, det);
    _mm256_store_ps(tsa, tScaled);

    while (candMask) {
        int lane = __builtin_ctz(candMask);
        candMask &= candMask - 1;
        float dL = deta[lane];
        float tsL = tsa[lane];
        if (dL < 0.f) {
            if (tsL >= 0.f || tsL < tMax * dL)
                continue;
        } else {
            if (tsL <= 0.f || tsL > tMax * dL)
                continue;
        }
        float invDet = 1.f / dL;
        float b0 = e0a[lane] * invDet;
        float b1 = e1a[lane] * invDet;
        float b2 = e2a[lane] * invDet;
        float t = tsL * invDet;

        float p0zRaw = blk.p0[rp.kz][lane] - rp.oz;
        float p1zRaw = blk.p1[rp.kz][lane] - rp.oz;
        float p2zRaw = blk.p2[rp.kz][lane] - rp.oz;
#ifndef PBRT_CONSERVATIVE_FP
        float p0x = std::fma(rp.sx, p0zRaw, blk.p0[rp.kx][lane] - rp.ox);
        float p0y = std::fma(rp.sy, p0zRaw, blk.p0[rp.ky][lane] - rp.oy);
        float p1x = std::fma(rp.sx, p1zRaw, blk.p1[rp.kx][lane] - rp.ox);
        float p1y = std::fma(rp.sy, p1zRaw, blk.p1[rp.ky][lane] - rp.oy);
        float p2x = std::fma(rp.sx, p2zRaw, blk.p2[rp.kx][lane] - rp.ox);
        float p2y = std::fma(rp.sy, p2zRaw, blk.p2[rp.ky][lane] - rp.oy);
#else
        float p0x = (blk.p0[rp.kx][lane] - rp.ox) + rp.sx * p0zRaw;
        float p0y = (blk.p0[rp.ky][lane] - rp.oy) + rp.sy * p0zRaw;
        float p1x = (blk.p1[rp.kx][lane] - rp.ox) + rp.sx * p1zRaw;
        float p1y = (blk.p1[rp.ky][lane] - rp.oy) + rp.sy * p1zRaw;
        float p2x = (blk.p2[rp.kx][lane] - rp.ox) + rp.sx * p2zRaw;
        float p2y = (blk.p2[rp.ky][lane] - rp.oy) + rp.sy * p2zRaw;
#endif
        float p0z = p0zRaw * rp.sz;
        float p1z = p1zRaw * rp.sz;
        float p2z = p2zRaw * rp.sz;

        float maxZt = std::max(std::abs(p0z), std::max(std::abs(p1z), std::abs(p2z)));
        float deltaZ = gamma(3) * maxZt;
        float maxXt = std::max(std::abs(p0x), std::max(std::abs(p1x), std::abs(p2x)));
        float maxYt = std::max(std::abs(p0y), std::max(std::abs(p1y), std::abs(p2y)));
        float deltaX = gamma(5) * (maxXt + maxZt);
        float deltaY = gamma(5) * (maxYt + maxZt);
        float deltaE = 2.f * (gamma(2) * maxXt * maxYt + deltaY * maxXt + deltaX * maxYt);
        float maxE = std::max(std::abs(e0a[lane]),
                              std::max(std::abs(e1a[lane]), std::abs(e2a[lane])));
        float deltaT =
            3.f * (gamma(3) * maxE * maxZt + deltaE * maxZt + deltaZ * maxE) *
            std::abs(invDet);
        if (t <= deltaT)
            continue;

        if (!PassTriAlpha(blk, am, lane, b0, b1, b2, t, ray))
            continue;

        tMax = t;
        bestTi = TriangleIntersection{b0, b1, b2, t};
        bestLane = lane;
        hitAny = true;
    }
    return hitAny;
}

// 8-wide AVX2 alpha-tested triangle block (closest hit, deferred SI, 0 spills on miss)
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline bool IntersectTri8AlphaClosest(
    const Tri8Verts &blk, const Tri8AlphaMeta &am, int count, const Ray &ray,
    const RayTriPrecomp &rp, float &tMax, TriangleIntersection &bestTi,
    int &bestLane) {
    uint32_t validMask = (1u << count) - 1u;
    __m256 e0, e1, e2;
    ComputeTri8Edges(blk, rp, e0, e1, e2);

    __m256 vZero = _mm256_setzero_ps();
    __m256 minE = _mm256_min_ps(e0, _mm256_min_ps(e1, e2));
    __m256 maxE = _mm256_max_ps(e0, _mm256_max_ps(e1, e2));
    __m256 candV = _mm256_or_ps(_mm256_cmp_ps(minE, vZero, _CMP_GE_OQ),
                                _mm256_cmp_ps(maxE, vZero, _CMP_LE_OQ));
    uint32_t candMask = uint32_t(_mm256_movemask_ps(candV)) & validMask;
    if (!candMask) [[likely]]
        return false;

    return IntersectTri8AlphaClosestHitTail(blk, am, candMask, e0, e1, e2, ray, rp, tMax,
                                            bestTi, bestLane);
}

PBRT_MBVH8_TARGET [[gnu::noinline]] static bool IntersectTri8AlphaAnyHitTail(
    const Tri8Verts &blk, const Tri8AlphaMeta &am, uint32_t candMask, __m256 e0,
    __m256 e1, __m256 e2, const Ray &ray, const RayTriPrecomp &rp, float tMax) {
    __m256 vZero = _mm256_setzero_ps();
    __m256 zeroEdge = _mm256_or_ps(_mm256_cmp_ps(e0, vZero, _CMP_EQ_OQ),
                      _mm256_or_ps(_mm256_cmp_ps(e1, vZero, _CMP_EQ_OQ),
                                   _mm256_cmp_ps(e2, vZero, _CMP_EQ_OQ)));
    uint32_t fbMask = uint32_t(_mm256_movemask_ps(zeroEdge)) & candMask;
    if (fbMask) [[unlikely]] {
        candMask &= ~fbMask;
        if (IntersectTri8AlphaAnyFallback(blk, am, fbMask, ray, tMax))
            return true;
        if (!candMask)
            return false;
    }

    __m256 det = _mm256_add_ps(_mm256_add_ps(e0, e1), e2);
    __m256 vOz = _mm256_broadcast_ss(&rp.oz);
    __m256 vSz = _mm256_broadcast_ss(&rp.sz);
    __m256 p0tzRaw = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kz]), vOz);
    __m256 p1tzRaw = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kz]), vOz);
    __m256 p2tzRaw = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kz]), vOz);
    __m256 p0tz = _mm256_mul_ps(p0tzRaw, vSz);
    __m256 p1tz = _mm256_mul_ps(p1tzRaw, vSz);
    __m256 p2tz = _mm256_mul_ps(p2tzRaw, vSz);
#ifndef PBRT_CONSERVATIVE_FP
    __m256 tScaled =
        _mm256_fmadd_ps(e0, p0tz, _mm256_fmadd_ps(e1, p1tz, _mm256_mul_ps(e2, p2tz)));
#else
    __m256 tScaled = _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(e0, p0tz),
                                                 _mm256_mul_ps(e1, p1tz)),
                                   _mm256_mul_ps(e2, p2tz));
#endif

    __m256 tMaxDet = _mm256_mul_ps(_mm256_set1_ps(tMax), det);
    __m256 detPos = _mm256_cmp_ps(det, vZero, _CMP_GT_OQ);
    __m256 okPos = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_GT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_LE_OQ));
    __m256 okNeg = _mm256_and_ps(_mm256_cmp_ps(tScaled, vZero, _CMP_LT_OQ),
                                 _mm256_cmp_ps(tScaled, tMaxDet, _CMP_GE_OQ));
    __m256 okT = _mm256_blendv_ps(okNeg, okPos, detPos);
    candMask &= uint32_t(_mm256_movemask_ps(okT));
    if (!candMask)
        return false;

    // Exact watertight deltaT filter in AVX2 registers before scalar alpha evaluation
    __m256 vSignMask = _mm256_set1_ps(-0.0f);
    __m256 maxZt = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, p0tz),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, p1tz),
                      _mm256_andnot_ps(vSignMask, p2tz)));
    __m256 maxE = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, e0),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, e1),
                      _mm256_andnot_ps(vSignMask, e2)));

    __m256 vOx = _mm256_broadcast_ss(&rp.ox);
    __m256 vSx = _mm256_broadcast_ss(&rp.sx);
    __m256 p0x = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.kx]), vOx);
    __m256 p1x = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.kx]), vOx);
    __m256 p2x = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.kx]), vOx);
#ifndef PBRT_CONSERVATIVE_FP
    p0x = _mm256_fmadd_ps(vSx, p0tzRaw, p0x);
    p1x = _mm256_fmadd_ps(vSx, p1tzRaw, p1x);
    p2x = _mm256_fmadd_ps(vSx, p2tzRaw, p2x);
#else
    p0x = _mm256_add_ps(p0x, _mm256_mul_ps(vSx, p0tzRaw));
    p1x = _mm256_add_ps(p1x, _mm256_mul_ps(vSx, p1tzRaw));
    p2x = _mm256_add_ps(p2x, _mm256_mul_ps(vSx, p2tzRaw));
#endif
    __m256 maxXt = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, p0x),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, p1x),
                      _mm256_andnot_ps(vSignMask, p2x)));

    __m256 vOy = _mm256_broadcast_ss(&rp.oy);
    __m256 vSy = _mm256_broadcast_ss(&rp.sy);
    __m256 p0y = _mm256_sub_ps(_mm256_load_ps(blk.p0[rp.ky]), vOy);
    __m256 p1y = _mm256_sub_ps(_mm256_load_ps(blk.p1[rp.ky]), vOy);
    __m256 p2y = _mm256_sub_ps(_mm256_load_ps(blk.p2[rp.ky]), vOy);
#ifndef PBRT_CONSERVATIVE_FP
    p0y = _mm256_fmadd_ps(vSy, p0tzRaw, p0y);
    p1y = _mm256_fmadd_ps(vSy, p1tzRaw, p1y);
    p2y = _mm256_fmadd_ps(vSy, p2tzRaw, p2y);
#else
    p0y = _mm256_add_ps(p0y, _mm256_mul_ps(vSy, p0tzRaw));
    p1y = _mm256_add_ps(p1y, _mm256_mul_ps(vSy, p1tzRaw));
    p2y = _mm256_add_ps(p2y, _mm256_mul_ps(vSy, p2tzRaw));
#endif
    __m256 maxYt = _mm256_max_ps(
        _mm256_andnot_ps(vSignMask, p0y),
        _mm256_max_ps(_mm256_andnot_ps(vSignMask, p1y),
                      _mm256_andnot_ps(vSignMask, p2y)));

    __m256 vG2 = _mm256_set1_ps(gamma(2));
    __m256 vG3 = _mm256_set1_ps(gamma(3));
    __m256 vG5 = _mm256_set1_ps(gamma(5));
    __m256 deltaZ = _mm256_mul_ps(vG3, maxZt);
    __m256 deltaX = _mm256_mul_ps(vG5, _mm256_add_ps(maxXt, maxZt));
    __m256 deltaY = _mm256_mul_ps(vG5, _mm256_add_ps(maxYt, maxZt));
    __m256 deltaE = _mm256_mul_ps(
        _mm256_set1_ps(2.f),
        _mm256_add_ps(_mm256_add_ps(_mm256_mul_ps(_mm256_mul_ps(vG2, maxXt), maxYt),
                                    _mm256_mul_ps(deltaY, maxXt)),
                      _mm256_mul_ps(deltaX, maxYt)));
    __m256 invDet = _mm256_div_ps(_mm256_set1_ps(1.f), det);
    __m256 t = _mm256_mul_ps(tScaled, invDet);
    __m256 deltaT = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_set1_ps(3.f),
            _mm256_add_ps(
                _mm256_add_ps(_mm256_mul_ps(_mm256_mul_ps(vG3, maxE), maxZt),
                              _mm256_mul_ps(deltaE, maxZt)),
                _mm256_mul_ps(deltaZ, maxE))),
        _mm256_andnot_ps(vSignMask, invDet));
    candMask &= uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(t, deltaT, _CMP_GT_OQ)));
    if (!candMask)
        return false;

    alignas(32) float b0a[8], b1a[8], b2a[8], ta[8];
    _mm256_store_ps(b0a, _mm256_mul_ps(e0, invDet));
    _mm256_store_ps(b1a, _mm256_mul_ps(e1, invDet));
    _mm256_store_ps(b2a, _mm256_mul_ps(e2, invDet));
    _mm256_store_ps(ta, t);

    while (candMask) {
        int lane = __builtin_ctz(candMask);
        candMask &= candMask - 1;
        if (PassTriAlpha(blk, am, lane, b0a[lane], b1a[lane], b2a[lane], ta[lane], ray))
            return true;
    }
    return false;
}

// 8-wide AVX2 alpha-tested triangle block (any-hit shadow ray, 0 spills on miss)
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline bool IntersectTri8AlphaAny(
    const Tri8Verts &blk, const Tri8AlphaMeta &am, int count, const Ray &ray,
    const RayTriPrecomp &rp, float tMax) {
    uint32_t validMask = (1u << count) - 1u;
    __m256 e0, e1, e2;
    ComputeTri8Edges(blk, rp, e0, e1, e2);

    __m256 vZero = _mm256_setzero_ps();
    __m256 minE = _mm256_min_ps(e0, _mm256_min_ps(e1, e2));
    __m256 maxE = _mm256_max_ps(e0, _mm256_max_ps(e1, e2));
    __m256 candV = _mm256_or_ps(_mm256_cmp_ps(minE, vZero, _CMP_GE_OQ),
                                _mm256_cmp_ps(maxE, vZero, _CMP_LE_OQ));
    uint32_t candMask = uint32_t(_mm256_movemask_ps(candV)) & validMask;
    if (!candMask) [[likely]]
        return false;

    return IntersectTri8AlphaAnyHitTail(blk, am, candMask, e0, e1, e2, ray, rp, tMax);
}

#ifndef PBRT_CONSERVATIVE_FP
struct HotCurveHit {
    uint32_t primAndFlags;
    float tHit;
    float segS;
    float hitWidth;
    float ptCurveDist2;
    Point3f pc;
    Vector3f dpcdw;
    Vector3f ex, ey, ez;
};

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline float HMin4(__m128 v) {
    __m128 shuf = _mm_shuffle_ps(v, v, _MM_SHUFFLE(2, 3, 0, 1));
    __m128 m = _mm_min_ps(v, shuf);
    shuf = _mm_movehl_ps(shuf, m);
    return _mm_cvtss_f32(_mm_min_ss(m, shuf));
}

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline float HMax4(__m128 v) {
    __m128 shuf = _mm_shuffle_ps(v, v, _MM_SHUFFLE(2, 3, 0, 1));
    __m128 m = _mm_max_ps(v, shuf);
    shuf = _mm_movehl_ps(shuf, m);
    return _mm_cvtss_f32(_mm_max_ss(m, shuf));
}

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline bool OverlapsCurveRay4(
    __m128 px, __m128 py, __m128 pz, float hw, float zm, float *outMinZ) {
    if (HMin4(py) > hw || HMax4(py) < -hw)
        return false;
    if (HMin4(px) > hw || HMax4(px) < -hw)
        return false;
    float minZ = HMin4(pz);
    if (minZ > zm + hw || HMax4(pz) < -hw)
        return false;
    *outMinZ = minZ;
    return true;
}

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline __m128 SecondDiffAbs4(
    __m128 p, __m128 vNeg2, __m128 vSignMask) {
    __m128 p1 = _mm_shuffle_ps(p, p, _MM_SHUFFLE(3, 3, 2, 1));
    __m128 p2 = _mm_shuffle_ps(p, p, _MM_SHUFFLE(3, 3, 3, 2));
    __m128 d2 = _mm_add_ps(_mm_fmadd_ps(vNeg2, p1, p), p2);
    return _mm_andnot_ps(vSignMask, d2);
}

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline void SubdivideBezier4(
    __m128 p, __m128 &left, __m128 &right) {
    const __m128 half = _mm_set1_ps(0.5f);
    __m128 pSh1 = _mm_shuffle_ps(p, p, _MM_SHUFFLE(3, 3, 2, 1));  // [p1, p2, p3, p3]
    __m128 q = _mm_mul_ps(_mm_add_ps(p, pSh1), half);             // [p01, p12, p23, p3]
    __m128 qSh1 = _mm_shuffle_ps(q, q, _MM_SHUFFLE(3, 3, 2, 1));  // [p12, p23, p3, p3]
    __m128 r = _mm_mul_ps(_mm_add_ps(q, qSh1), half);             // [p012, p123, ...]
    __m128 rSh1 = _mm_shuffle_ps(r, r, _MM_SHUFFLE(1, 1, 1, 1));
    __m128 mid = _mm_mul_ps(_mm_add_ps(r, rSh1), half);           // [pMid, ...]

    __m128 l01 = _mm_unpacklo_ps(p, q);     // [p0, p01, p1, p12]
    __m128 l23 = _mm_unpacklo_ps(r, mid);   // [p012, pMid, p123, pMid]
    left = _mm_movelh_ps(l01, l23);         // [p0, p01, p012, pMid]
    right = _mm_shuffle_ps(l23, q, _MM_SHUFFLE(3, 2, 2, 1));  // [pMid, p123, p23, p3]
}

// Outlined curve subdivision kernel (~1 KiB stack kept out of the 80% early-reject path!)
PBRT_MBVH8_TARGET [[gnu::noinline]] static bool IntersectHotCurveSubdiv(
    __m128 px0, __m128 py0, __m128 pz0, float w0, float w1, float maxWidthEps,
    uint32_t primAndFlags, const Vector3f &ex, const Vector3f &ey, const Vector3f &rayEz,
    float invRayLen, float zMax, float &tMax, HotCurveHit *bestHit) {
    __m128 vSignMask = _mm_set1_ps(-0.0f);
    __m128 vNeg2 = _mm_set1_ps(-2.f);
    __m128 d2Max = _mm_max_ps(
        SecondDiffAbs4(px0, vNeg2, vSignMask),
        _mm_max_ps(SecondDiffAbs4(py0, vNeg2, vSignMask),
                   SecondDiffAbs4(pz0, vNeg2, vSignMask)));
    float L0 = _mm_cvtss_f32(
        _mm_max_ss(d2Max, _mm_shuffle_ps(d2Max, d2Max, _MM_SHUFFLE(1, 1, 1, 1))));
    int maxDepth = 0;
    if (L0 > 0.f && maxWidthEps > 0.f) {
        int r0 = Log2Int(1.41421356237f * 6.f * L0 / (8.f * maxWidthEps)) / 2;
        maxDepth = Clamp(r0, 0, 10);
    }

    struct alignas(16) CurveStackItem {
        __m128 px, py, pz;
        float s0, s1;
        float wa, wb;
        int depth;
    };
    CurveStackItem stack[16];
    stack[0] = {px0, py0, pz0, 0.f, 1.f, w0, w1, maxDepth};
    int sp = 1;
    bool hitAny = false;

    while (sp > 0) {
        CurveStackItem cur = stack[--sp];

        if (cur.depth > 0) {
            __m128 lx, rx, ly, ry, lz, rz;
            SubdivideBezier4(cur.px, lx, rx);
            SubdivideBezier4(cur.py, ly, ry);
            SubdivideBezier4(cur.pz, lz, rz);

            float sMid = 0.5f * (cur.s0 + cur.s1);
            float wMid = 0.5f * (cur.wa + cur.wb);
            float hw0 = 0.5f * std::max(cur.wa, wMid);
            float hw1 = 0.5f * std::max(wMid, cur.wb);

            float minZ0 = 0.f, minZ1 = 0.f;
            bool ok0 = OverlapsCurveRay4(lx, ly, lz, hw0, zMax, &minZ0);
            bool ok1 = OverlapsCurveRay4(rx, ry, rz, hw1, zMax, &minZ1);

            if (ok0 && ok1) {
                if (minZ0 <= minZ1) {
                    stack[sp++] = {rx, ry, rz, sMid, cur.s1, wMid, cur.wb, cur.depth - 1};
                    stack[sp++] = {lx, ly, lz, cur.s0, sMid, cur.wa, wMid, cur.depth - 1};
                } else {
                    stack[sp++] = {lx, ly, lz, cur.s0, sMid, cur.wa, wMid, cur.depth - 1};
                    stack[sp++] = {rx, ry, rz, sMid, cur.s1, wMid, cur.wb, cur.depth - 1};
                }
            } else if (ok0) {
                stack[sp++] = {lx, ly, lz, cur.s0, sMid, cur.wa, wMid, cur.depth - 1};
            } else if (ok1) {
                stack[sp++] = {rx, ry, rz, sMid, cur.s1, wMid, cur.wb, cur.depth - 1};
            }
            continue;
        }

        alignas(16) float cx[4], cy[4];
        _mm_store_ps(cx, cur.px);
        _mm_store_ps(cy, cur.py);

        float edge = (cy[1] - cy[0]) * -cy[0] + cx[0] * (cx[0] - cx[1]);
        if (edge < 0.f)
            continue;
        edge = (cy[2] - cy[3]) * -cy[3] + cx[3] * (cx[3] - cx[2]);
        if (edge < 0.f)
            continue;

        float segDx = cx[3] - cx[0];
        float segDy = cy[3] - cy[0];
        float denom = segDx * segDx + segDy * segDy;
        if (denom == 0.f)
            continue;
        float w = (-cx[0] * segDx - cy[0] * segDy) / denom;

        float s = Clamp(Lerp(w, cur.s0, cur.s1), cur.s0, cur.s1);
        float hitWidth = Lerp(s, w0, w1);

        float wc = Clamp(w, 0.f, 1.f);
        float iw = 1.f - wc;
        // Defer pc.z and dpcdw until x^2 + y^2 <= 0.25 * hitWidth^2
        float q0x = iw * cx[0] + wc * cx[1];
        float q1x = iw * cx[1] + wc * cx[2];
        float q2x = iw * cx[2] + wc * cx[3];
        float r0x = iw * q0x + wc * q1x;
        float r1x = iw * q1x + wc * q2x;
        float pcx = iw * r0x + wc * r1x;

        float q0y = iw * cy[0] + wc * cy[1];
        float q1y = iw * cy[1] + wc * cy[2];
        float q2y = iw * cy[2] + wc * cy[3];
        float r0y = iw * q0y + wc * q1y;
        float r1y = iw * q1y + wc * q2y;
        float pcy = iw * r0y + wc * r1y;

        float ptCurveDist2 = Sqr(pcx) + Sqr(pcy);
        if (ptCurveDist2 > Sqr(hitWidth) * 0.25f)
            continue;

        alignas(16) float cz[4];
        _mm_store_ps(cz, cur.pz);
        float q0z = iw * cz[0] + wc * cz[1];
        float q1z = iw * cz[1] + wc * cz[2];
        float q2z = iw * cz[2] + wc * cz[3];
        float r0z = iw * q0z + wc * q1z;
        float r1z = iw * q1z + wc * q2z;
        float pcz = iw * r0z + wc * r1z;

        if (pcz < 0.f || pcz > zMax)
            continue;

        if (!bestHit)
            return true;

        float tHit = pcz * invRayLen;
        if (tHit >= tMax)
            continue;

        tMax = tHit;
        zMax = pcz;
        Vector3f dpcdw(3.f * (r1x - r0x), 3.f * (r1y - r0y), 3.f * (r1z - r0z));
        if (LengthSquared(dpcdw) == 0.f)
            dpcdw = Vector3f(cx[3] - cx[0], cy[3] - cy[0], cz[3] - cz[0]);
        bestHit->primAndFlags = primAndFlags;
        bestHit->tHit = tHit;
        bestHit->segS = s;
        bestHit->hitWidth = hitWidth;
        bestHit->ptCurveDist2 = ptCurveDist2;
        bestHit->pc = Point3f(pcx, pcy, pcz);
        bestHit->dpcdw = dpcdw;
        bestHit->ex = ex;
        bestHit->ey = ey;
        bestHit->ez = rayEz;
        hitAny = true;
    }
    return hitAny;
}

// Single-cache-line 64B SoA render-space HotCurve intersection (Y-first SSE2 early reject)
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline bool IntersectHotCurve(
    const HotCurve &hc, const Ray &ray, float rayLen, float invRayLen,
    const Vector3f &rayEz, float &tMax, HotCurveHit *bestHit) {
    Vector3f c03(hc.cpx[3] - hc.cpx[0], hc.cpy[3] - hc.cpy[0], hc.cpz[3] - hc.cpz[0]);
    Vector3f dyRaw = Cross(rayEz, c03);
    float dyLen2 = LengthSquared(dyRaw);
    Vector3f ex, ey;
    if (dyLen2 > 0.f) [[likely]] {
        ey = dyRaw * (1.f / std::sqrt(dyLen2));
        ex = Cross(ey, rayEz);
    } else {
        Vector3f dx;
        CoordinateSystem(rayEz, &dx, &ey);
        ex = Cross(dx, rayEz);
        ey = Cross(rayEz, ex);
    }

    __m128 vx = _mm_sub_ps(_mm_load_ps(hc.cpx), _mm_set1_ps(ray.o.x));
    __m128 vy = _mm_sub_ps(_mm_load_ps(hc.cpy), _mm_set1_ps(ray.o.y));
    __m128 vz = _mm_sub_ps(_mm_load_ps(hc.cpz), _mm_set1_ps(ray.o.z));

    float hw0 = std::max(hc.w0, hc.w1) * 0.5f;

    // Y-first projection (perpendicular to curve chord -> rejects majority immediately)
    __m128 py = _mm_fmadd_ps(
        _mm_set1_ps(ey.z), vz,
        _mm_fmadd_ps(_mm_set1_ps(ey.y), vy, _mm_mul_ps(_mm_set1_ps(ey.x), vx)));
    if (HMin4(py) > hw0 || HMax4(py) < -hw0)
        return false;

    __m128 px = _mm_fmadd_ps(
        _mm_set1_ps(ex.z), vz,
        _mm_fmadd_ps(_mm_set1_ps(ex.y), vy, _mm_mul_ps(_mm_set1_ps(ex.x), vx)));
    if (HMin4(px) > hw0 || HMax4(px) < -hw0)
        return false;

    __m128 pz = _mm_fmadd_ps(
        _mm_set1_ps(rayEz.z), vz,
        _mm_fmadd_ps(_mm_set1_ps(rayEz.y), vy, _mm_mul_ps(_mm_set1_ps(rayEz.x), vx)));
    float zMax = rayLen * tMax;
    if (HMin4(pz) > zMax + hw0 || HMax4(pz) < -hw0)
        return false;

    return IntersectHotCurveSubdiv(px, py, pz, hc.w0, hc.w1, hc.maxWidthEps,
                                   hc.primAndFlags, ex, ey, rayEz, invRayLen, zMax, tMax,
                                   bestHit);
}
#endif

// HotInstance ray transform (uses hot cache line 0 objFromRender[3][4])
PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline Ray TransformHotInstanceRay(
    const HotInstance &inst, const Ray &r, float &tMaxObj) {
    if (inst.flags & HOT_INST_IDENTITY)
        return r;
#ifndef PBRT_CONSERVATIVE_FP
    const float (&mInv)[3][4] = inst.objFromRender;
    float x = r.o.x, y = r.o.y, z = r.o.z;
    float xp = (mInv[0][0] * x + mInv[0][1] * y) + (mInv[0][2] * z + mInv[0][3]);
    float yp = (mInv[1][0] * x + mInv[1][1] * y) + (mInv[1][2] * z + mInv[1][3]);
    float zp = (mInv[2][0] * x + mInv[2][1] * y) + (mInv[2][2] * z + mInv[2][3]);
    Point3f o(xp, yp, zp);
    Vector3f oError(
        gamma(3) * (std::abs(mInv[0][0] * x) + std::abs(mInv[0][1] * y) +
                    std::abs(mInv[0][2] * z) + std::abs(mInv[0][3])),
        gamma(3) * (std::abs(mInv[1][0] * x) + std::abs(mInv[1][1] * y) +
                    std::abs(mInv[1][2] * z) + std::abs(mInv[1][3])),
        gamma(3) * (std::abs(mInv[2][0] * x) + std::abs(mInv[2][1] * y) +
                    std::abs(mInv[2][2] * z) + std::abs(mInv[2][3])));
    float dx = r.d.x, dy = r.d.y, dz = r.d.z;
    Vector3f d(mInv[0][0] * dx + mInv[0][1] * dy + mInv[0][2] * dz,
               mInv[1][0] * dx + mInv[1][1] * dy + mInv[1][2] * dz,
               mInv[2][0] * dx + mInv[2][1] * dy + mInv[2][2] * dz);
    float lengthSquared = LengthSquared(d);
    if (lengthSquared > 0.f) {
        float dt = Dot(Abs(d), oError) / lengthSquared;
        o += d * dt;
        tMaxObj -= dt;
    }
    return Ray(o, d, r.time, r.medium);
#else
    Float tMaxF = tMaxObj;
    Ray tr = inst.renderFromObjPtr->ApplyInverse(r, &tMaxF);
    tMaxObj = float(tMaxF);
    return tr;
#endif
}

// Cold post-hit SurfaceInteraction transform for winning HotInstance hit
[[gnu::noinline]] static void TransformHotInstanceSI(const HotInstance &inst,
                                                     SurfaceInteraction &si) {
    if (inst.flags & HOT_INST_IDENTITY) {
        si.n = Normalize(si.n);
        if (LengthSquared(si.wo) > 0)
            si.wo = Normalize(si.wo);
        si.shading.n = FaceForward(Normalize(si.shading.n), si.n);
        return;
    }
#ifndef PBRT_CONSERVATIVE_FP
    const float (&m)[3][4] = inst.renderFromObj;
    const float (&mInv)[3][4] = inst.objFromRender;
    auto xformVec = [&m](const Vector3f &v) -> Vector3f {
        return Vector3f(m[0][0] * v.x + m[0][1] * v.y + m[0][2] * v.z,
                        m[1][0] * v.x + m[1][1] * v.y + m[1][2] * v.z,
                        m[2][0] * v.x + m[2][1] * v.y + m[2][2] * v.z);
    };
    auto xformNorm = [&mInv](const Normal3f &n) -> Normal3f {
        return Normal3f(mInv[0][0] * n.x + mInv[1][0] * n.y + mInv[2][0] * n.z,
                        mInv[0][1] * n.x + mInv[1][1] * n.y + mInv[2][1] * n.z,
                        mInv[0][2] * n.x + mInv[1][2] * n.y + mInv[2][2] * n.z);
    };

    Float x = Float(si.pi.x), y = Float(si.pi.y), z = Float(si.pi.z);
    Float xp = (m[0][0] * x + m[0][1] * y) + (m[0][2] * z + m[0][3]);
    Float yp = (m[1][0] * x + m[1][1] * y) + (m[1][2] * z + m[1][3]);
    Float zp = (m[2][0] * x + m[2][1] * y) + (m[2][2] * z + m[2][3]);
    Vector3f pOutError;
    if (si.pi.IsExact()) {
        pOutError.x = gamma(3) * (std::abs(m[0][0] * x) + std::abs(m[0][1] * y) +
                                  std::abs(m[0][2] * z));
        pOutError.y = gamma(3) * (std::abs(m[1][0] * x) + std::abs(m[1][1] * y) +
                                  std::abs(m[1][2] * z));
        pOutError.z = gamma(3) * (std::abs(m[2][0] * x) + std::abs(m[2][1] * y) +
                                  std::abs(m[2][2] * z));
    } else {
        Vector3f pInError = si.pi.Error();
        pOutError.x = (gamma(3) + 1) * (std::abs(m[0][0]) * pInError.x +
                                        std::abs(m[0][1]) * pInError.y +
                                        std::abs(m[0][2]) * pInError.z) +
                      gamma(3) * (std::abs(m[0][0] * x) + std::abs(m[0][1] * y) +
                                  std::abs(m[0][2] * z) + std::abs(m[0][3]));
        pOutError.y = (gamma(3) + 1) * (std::abs(m[1][0]) * pInError.x +
                                        std::abs(m[1][1]) * pInError.y +
                                        std::abs(m[1][2]) * pInError.z) +
                      gamma(3) * (std::abs(m[1][0] * x) + std::abs(m[1][1] * y) +
                                  std::abs(m[1][2] * z) + std::abs(m[1][3]));
        pOutError.z = (gamma(3) + 1) * (std::abs(m[2][0]) * pInError.x +
                                        std::abs(m[2][1]) * pInError.y +
                                        std::abs(m[2][2]) * pInError.z) +
                      gamma(3) * (std::abs(m[2][0] * x) + std::abs(m[2][1] * y) +
                                  std::abs(m[2][2] * z) + std::abs(m[2][3]));
    }
    si.pi = Point3fi(Point3f(xp, yp, zp), pOutError);
    si.n = Normalize(xformNorm(si.n));
    si.wo = Normalize(xformVec(si.wo));
    si.dpdu = xformVec(si.dpdu);
    si.dpdv = xformVec(si.dpdv);
    si.dndu = xformNorm(si.dndu);
    si.dndv = xformNorm(si.dndv);
    si.shading.n = FaceForward(Normalize(xformNorm(si.shading.n)), si.n);
    si.shading.dpdu = xformVec(si.shading.dpdu);
    si.shading.dpdv = xformVec(si.shading.dpdv);
    si.shading.dndu = xformNorm(si.shading.dndu);
    si.shading.dndv = xformNorm(si.shading.dndv);
    si.dpdx = xformVec(si.dpdx);
    si.dpdy = xformVec(si.dpdy);
#else
    si = (*inst.renderFromObjPtr)(si);
#endif
}

struct MBVHCounts {
    size_t nNodes = 0;
    size_t nTri8Blocks = 0;
    size_t nTri8Meta = 0;
    size_t nTri8Multi = 0;
    size_t nAlphaBlocks = 0;
    size_t nAlphaMulti = 0;
    size_t nHotCurves = 0;
    size_t nHotCurveMulti = 0;
    size_t nHotQuads = 0;
    size_t nHotQuadMulti = 0;
    size_t nHotInstances = 0;
    size_t nHotInstanceMulti = 0;
    size_t nGenericLeaves = 0;
    size_t nGenericPrims = 0;

    void Add(const MBVHCounts &o) {
        nNodes += o.nNodes;
        nTri8Blocks += o.nTri8Blocks;
        nTri8Meta += o.nTri8Meta;
        nTri8Multi += o.nTri8Multi;
        nAlphaBlocks += o.nAlphaBlocks;
        nAlphaMulti += o.nAlphaMulti;
        nHotCurves += o.nHotCurves;
        nHotCurveMulti += o.nHotCurveMulti;
        nHotQuads += o.nHotQuads;
        nHotQuadMulti += o.nHotQuadMulti;
        nHotInstances += o.nHotInstances;
        nHotInstanceMulti += o.nHotInstanceMulti;
        nGenericLeaves += o.nGenericLeaves;
        nGenericPrims += o.nGenericPrims;
    }
};

static void CountLeaf(const BVHBuildNode &leaf, MBVHCounts &c) {
    uint8_t kind = leaf.NodeKind();
    int np = leaf.LeafPrims();
    switch (kind) {
    case NODE_KIND_TRI: {
        int nBlks = (np + 7) / 8;
        c.nTri8Blocks += size_t(nBlks);
        c.nTri8Meta += size_t(np);
        if (nBlks > 1)
            c.nTri8Multi += 1;
        break;
    }
    case NODE_KIND_TRI_ALPHA: {
        int nBlks = (np + 7) / 8;
        c.nAlphaBlocks += size_t(nBlks);
        if (nBlks > 1)
            c.nAlphaMulti += 1;
        break;
    }
    case NODE_KIND_CURVE: {
        c.nHotCurves += size_t(np);
        if (np > 15)
            c.nHotCurveMulti += 1;
        break;
    }
    case NODE_KIND_BLP: {
        c.nHotQuads += size_t(np);
        if (np > 15)
            c.nHotQuadMulti += 1;
        break;
    }
    case NODE_KIND_INSTANCE: {
        c.nHotInstances += size_t(np);
        if (np > 15)
            c.nHotInstanceMulti += 1;
        break;
    }
    default: {
        c.nGenericLeaves += 1;
        c.nGenericPrims += size_t(np);
        break;
    }
    }
}

PBRT_MBVH8_TARGET [[gnu::always_inline]] static inline __m256 LoadQ8(const uint8_t *p) {
    return _mm256_cvtepi32_ps(
        _mm256_cvtepu8_epi32(_mm_loadl_epi64(reinterpret_cast<const __m128i *>(p))));
}

#ifndef PBRT_CONSERVATIVE_FP
// Outlined rare slow quantized-slab path for |invDir| >= 1e18 (frees 6 YMMs in hot loop!)
PBRT_MBVH8_TARGET [[gnu::noinline, gnu::cold]] static uint32_t EvalMBVH8NodeSlow(
    const MBVH8Node *node, const Ray &ray, const Vector3f &invDir,
    const ptrdiff_t nearOff[3], const ptrdiff_t farOff[3], float curTMax,
    float *outTMins) {
    const char *nb = reinterpret_cast<const char *>(node);
    __m256 vOrgX = _mm256_set1_ps(ray.o.x);
    __m256 vOrgY = _mm256_set1_ps(ray.o.y);
    __m256 vOrgZ = _mm256_set1_ps(ray.o.z);
    __m256 vInvX = _mm256_set1_ps(invDir.x);
    __m256 vInvY = _mm256_set1_ps(invDir.y);
    __m256 vInvZ = _mm256_set1_ps(invDir.z);
    __m256 vOrigX = _mm256_set1_ps(node->origin[0]);
    __m256 vSclX = _mm256_set1_ps(node->scale[0]);
    __m256 vOrigY = _mm256_set1_ps(node->origin[1]);
    __m256 vSclY = _mm256_set1_ps(node->scale[1]);
    __m256 vOrigZ = _mm256_set1_ps(node->origin[2]);
    __m256 vSclZ = _mm256_set1_ps(node->scale[2]);
    __m256 vZero = _mm256_setzero_ps();
    __m256 vInf = _mm256_set1_ps(Infinity);
    __m256 vPad = _mm256_set1_ps(1.f + 2.f * gamma(3));

    __m256 t0x = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_fmadd_ps(LoadQ8(reinterpret_cast<const uint8_t *>(nb + nearOff[0])),
                            vSclX, vOrigX),
            vOrgX),
        vInvX);
    __m256 t1x = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_fmadd_ps(LoadQ8(reinterpret_cast<const uint8_t *>(nb + farOff[0])),
                            vSclX, vOrigX),
            vOrgX),
        vInvX);
    __m256 t0y = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_fmadd_ps(LoadQ8(reinterpret_cast<const uint8_t *>(nb + nearOff[1])),
                            vSclY, vOrigY),
            vOrgY),
        vInvY);
    __m256 t1y = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_fmadd_ps(LoadQ8(reinterpret_cast<const uint8_t *>(nb + farOff[1])),
                            vSclY, vOrigY),
            vOrgY),
        vInvY);
    __m256 t0z = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_fmadd_ps(LoadQ8(reinterpret_cast<const uint8_t *>(nb + nearOff[2])),
                            vSclZ, vOrigZ),
            vOrgZ),
        vInvZ);
    __m256 t1z = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_fmadd_ps(LoadQ8(reinterpret_cast<const uint8_t *>(nb + farOff[2])),
                            vSclZ, vOrigZ),
            vOrgZ),
        vInvZ);
    __m256 tMinV = _mm256_max_ps(t0z, _mm256_max_ps(t0y, _mm256_max_ps(t0x, vZero)));
    __m256 tMaxV = _mm256_mul_ps(
        _mm256_min_ps(t1z, _mm256_min_ps(t1y, _mm256_min_ps(t1x, vInf))), vPad);
    __m256 vCurTMax = _mm256_set1_ps(curTMax);
    __m256 hitV = _mm256_and_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ),
                                _mm256_cmp_ps(tMinV, vCurTMax, _CMP_LT_OQ));
    if (outTMins)
        _mm256_store_ps(outTMins, tMinV);
    return uint32_t(_mm256_movemask_ps(hitV)) & uint32_t(node->validMask);
}
#endif

static void CountMBVHSubtree(const BVHBuildArena &arena, uint32_t nodeIdx,
                             MBVHCounts &c) {
    c.nNodes += 1;
    uint32_t children[8];
    int nChildren = ExpandMBVHChildren(arena, nodeIdx, children);
    for (int i = 0; i < nChildren; ++i) {
        const BVHBuildNode &cn = arena[children[i]];
        if (cn.IsMBVHLeaf())
            CountLeaf(cn, c);
        else
            CountMBVHSubtree(arena, children[i], c);
    }
}

}  // namespace

void BVHAggregate::buildMBVH8(BVHBuildArena &arena, uint32_t rootIdx, size_t origNumPrims,
                              const int32_t *primPerm,
                              pstd::span<const CompactTriRun> compactRuns,
                              const DirectCurveBatch *directCurves, size_t directSegCount,
                              pstd::span<const uint32_t> parentSegPrefix,
                              pstd::span<const uint32_t> directStateMatIdx) {
    // Fast hints precomputed in single-pass parallel bvhPrimitives init (zero mutex contention!)
    const bool isAllOpaqueTri = hasTri8;
    const bool isAllPureTri = hasCachedNullMaterial;
    hasCachedNullMaterial = false;
    const bool useCompactGroups = !tri8Groups.empty();
    const bool useCompactRuns = !compactRuns.empty();
    const bool hasDirectCurves = (directCurves != nullptr && directSegCount > 0);
    const bool isAllDirectCurves = hasDirectCurves && primitives.empty();
#ifndef PBRT_CONSERVATIVE_FP
    const bool allowHotCurves = !curveMaterials.empty();
    const bool allowGenericHotCurves =
        allowHotCurves && (curveMaterials.size() < (1u << 19));
    std::unordered_map<uint64_t, uint32_t> curveMatLookup;
    if (curveMaterials.size() > 16) {
        curveMatLookup.reserve(curveMaterials.size());
        for (uint32_t idx = 0; idx < uint32_t(curveMaterials.size()); ++idx) {
            uint64_t bits = 0;
            std::memcpy(&bits, static_cast<const void *>(&curveMaterials[idx]),
                        sizeof(Material));
            curveMatLookup[bits] = idx;
        }
    }
    auto findCurveMatIdx = [&](Material mat) -> uint32_t {
        if (curveMaterials.size() <= 16) {
            for (uint32_t idx = 0; idx < uint32_t(curveMaterials.size()); ++idx)
                if (curveMaterials[idx] == mat)
                    return idx;
            return 0;
        }
        uint64_t bits = 0;
        std::memcpy(&bits, static_cast<const void *>(&mat), sizeof(Material));
        auto it = curveMatLookup.find(bits);
        return it != curveMatLookup.end() ? it->second : 0u;
    };
#else
    (void)directCurves;
    (void)directSegCount;
    (void)parentSegPrefix;
    (void)directStateMatIdx;
#endif

    // Pass 1: Parallel bottom-up classification directly into 32B BVHBuildNode (ZERO NodeMeta, ZERO locks!)
    auto analyze = [&](auto &self, uint32_t nIdx, int depth) -> int {
        BVHBuildNode &n = arena[nIdx];
        if (n.IsBinaryLeaf()) {
            int nPrims = n.NPrimitives();
            if (isAllOpaqueTri) {
                n.SetLeafKind(NODE_KIND_TRI);
                return nPrims;
            }
            if (isAllDirectCurves) {
                n.SetLeafKind(NODE_KIND_CURVE);
                return nPrims;
            }
            bool hasOpaqueTri = false, hasAlphaTri = false;
            bool hasCurve = false, hasBlp = false, hasInstance = false, hasOther = false;
            int firstPrim = n.FirstPrimOffset();
            for (int i = 0; i < nPrims; ++i) {
                int pi = primPerm ? primPerm[firstPrim + i] : (firstPrim + i);
#ifndef PBRT_CONSERVATIVE_FP
                if (size_t(pi) < directSegCount) {
                    hasCurve = true;
                    continue;
                }
#endif
                const Primitive &p = primitives[size_t(pi) - directSegCount];
                const Triangle *tri = nullptr;
                Material mat = nullptr;
                const GeometricPrimitive *extraGp = nullptr;
                FloatTexture alphaTex = nullptr;
                const BilinearPatch *blp = nullptr;
                const BVHAggregate *instBlas = nullptr;
                const Transform *instRfo = nullptr;
                if (ExtractOpaqueTriangle(p, &tri, &mat, &extraGp)) {
                    hasOpaqueTri = true;
                } else if (ExtractAlphaTriangle(p, &tri, &alphaTex, &mat, &extraGp)) {
                    hasAlphaTri = true;
                }
#ifndef PBRT_CONSERVATIVE_FP
                else if (const Curve *curve = nullptr;
                         allowGenericHotCurves && [&]() {
                             float sc = 1.f;
                             return ExtractEligibleCurve(p, &curve, &sc);
                         }()) {
                    hasCurve = true;
                }
#endif
                else if (ExtractEligibleBLP(p, &blp)) {
                    hasBlp = true;
                } else if (ExtractHotInstance(p, &instBlas, &instRfo)) {
                    hasInstance = true;
                } else {
                    hasOther = true;
                }
            }

            uint8_t kind = NODE_KIND_GENERIC;
            if (!hasOther && !hasCurve && !hasBlp && !hasInstance) {
                if (hasAlphaTri)
                    kind = NODE_KIND_TRI_ALPHA;
                else if (hasOpaqueTri)
                    kind = NODE_KIND_TRI;
            } else if (hasCurve && !hasOther && !hasOpaqueTri && !hasAlphaTri &&
                       !hasBlp && !hasInstance) {
                kind = NODE_KIND_CURVE;
            } else if (hasBlp && !hasOther && !hasOpaqueTri && !hasAlphaTri &&
                       !hasCurve && !hasInstance) {
                kind = NODE_KIND_BLP;
            } else if (hasInstance && !hasOther && !hasOpaqueTri && !hasAlphaTri &&
                       !hasCurve && !hasBlp) {
                kind = NODE_KIND_INSTANCE;
            }
            n.SetLeafKind(kind);
            return nPrims;
        }

        uint32_t c0Idx = n.Child0();
        uint32_t c1Idx = n.Child1();
        int p0 = 0, p1 = 0;
        if (depth < 8 && origNumPrims >= 4096) {
            int childPrims[2] = {0, 0};
            uint32_t cIdx[2] = {c0Idx, c1Idx};
            ParallelFor(0, 2, [&](int i) {
                childPrims[i] = self(self, cIdx[i], depth + 1);
            });
            p0 = childPrims[0];
            p1 = childPrims[1];
        } else {
            p0 = self(self, c0Idx, depth + 1);
            p1 = self(self, c1Idx, depth + 1);
        }

        const BVHBuildNode &c0 = arena[c0Idx];
        const BVHBuildNode &c1 = arena[c1Idx];
        int tp = p0 + p1;
        uint8_t k0 = c0.NodeKind();
        uint8_t k1 = c1.NodeKind();
        uint8_t kind = NODE_KIND_GENERIC;
        if (k0 == k1) {
            kind = k0;
        } else if ((k0 == NODE_KIND_TRI && k1 == NODE_KIND_TRI_ALPHA) ||
                   (k0 == NODE_KIND_TRI_ALPHA && k1 == NODE_KIND_TRI)) {
            kind = NODE_KIND_TRI_ALPHA;
        }

        bool collapse = false;
        if (kind == NODE_KIND_TRI && tp <= 8) {
            float saP = n.Bounds().SurfaceArea();
            float saC = c0.Bounds().SurfaceArea() + c1.Bounds().SurfaceArea();
            if (tp <= 6 || saP == 0.f || saC >= 0.45f * saP)
                collapse = true;
        } else if (kind == NODE_KIND_TRI_ALPHA && tp <= 8) {
            float saP = n.Bounds().SurfaceArea();
            float saC = c0.Bounds().SurfaceArea() + c1.Bounds().SurfaceArea();
            if (tp <= 4 || saP == 0.f || saC >= 0.55f * saP)
                collapse = true;
        } else if ((kind == NODE_KIND_CURVE || kind == NODE_KIND_BLP) && tp <= 4) {
            float saP = n.Bounds().SurfaceArea();
            float saC = c0.Bounds().SurfaceArea() + c1.Bounds().SurfaceArea();
            if (saP == 0.f || saC >= 0.85f * saP)
                collapse = true;
        }
        n.SetInteriorMeta(tp, kind, collapse);
        return tp;
    };
    analyze(analyze, rootIdx, 0);

    // Helper to emit a leaf directly into a pre-allocated disjoint slice (lock-free!)
    auto emitLeaf = [&](uint32_t leafIdx, MBVHCounts &cur, int32_t &outChild,
                        uint8_t &outType) {
        const BVHBuildNode &leaf = arena[leafIdx];
        int np = leaf.LeafPrims();
        uint8_t kind = leaf.NodeKind();

        int stackPrims[16];
        std::vector<int> heapPrims;
        const int *primPtr = nullptr;
        int nPrims = 0;
        if (np <= 16) {
            CollectSubtreePrimsToBuf(arena, leafIdx, stackPrims, nPrims);
            primPtr = stackPrims;
        } else {
            heapPrims.reserve(np);
            CollectSubtreePrimsToVec(arena, leafIdx, heapPrims);
            primPtr = heapPrims.data();
            nPrims = int(heapPrims.size());
        }

        if (kind == NODE_KIND_TRI) {
            // Extract vertices ONCE per triangle and pack non-degenerate tris directly
            int firstBlk = int(cur.nTri8Blocks);
            int curBlk = firstBlk;
            int lane = 0;
            int totalValid = 0;
            uint32_t blkMetaStart = uint32_t(cur.nTri8Meta);

            for (int i = 0; i < nPrims; ++i) {
                int pi = primPerm ? primPerm[primPtr[i]] : primPtr[i];
                const TriangleMesh *mesh = nullptr;
                int triIdx = 0;
                uint32_t gIdx = 0;
                const Triangle *tri = nullptr;
                Material mat = nullptr;
                const GeometricPrimitive *extraGp = nullptr;
                if (useCompactRuns) {
                    for (const CompactTriRun &r : compactRuns) {
                        if (pi < r.endPrim) {
                            gIdx = r.groupIdx;
                            mesh = r.mesh;
                            triIdx = r.startTriIdx + (pi - r.startPrim);
                            break;
                        }
                    }
                } else {
                    ExtractOpaqueTriangle(primitives[size_t(pi) - directSegCount], &tri,
                                          &mat, &extraGp);
                    mesh = tri->GetMesh();
                    triIdx = tri->TriIndex();
                }
                const int *v = &mesh->vertexIndices[3 * triIdx];
                Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
                if (LengthSquared(Cross(p2 - p0, p1 - p0)) == 0.f)
                    continue;

                if (lane == 0)
                    blkMetaStart = uint32_t(cur.nTri8Meta);

                Tri8Verts &blk = tri8Verts[curBlk];
                blk.p0[0][lane] = p0.x; blk.p0[1][lane] = p0.y; blk.p0[2][lane] = p0.z;
                blk.p1[0][lane] = p1.x; blk.p1[1][lane] = p1.y; blk.p1[2][lane] = p1.z;
                blk.p2[0][lane] = p2.x; blk.p2[1][lane] = p2.y; blk.p2[2][lane] = p2.z;

                if (useCompactGroups) {
                    if (!useCompactRuns && tri8Groups.size() > 1) {
                        for (uint32_t g = 0; g < uint32_t(tri8Groups.size()); ++g) {
                            if (tri8Groups[g].mesh == mesh &&
                                tri8Groups[g].material == mat) {
                                gIdx = g;
                                break;
                            }
                        }
                    }
                    tri8TriIndices[cur.nTri8Meta++] = (gIdx << 28) | uint32_t(triIdx);
                } else {
                    tri8HitMeta[cur.nTri8Meta++] = MakeHitMeta(tri, mat, extraGp);
                }

                ++totalValid;
                ++lane;
                if (lane == 8) {
                    tri8BlockMetaBase[curBlk] = blkMetaStart;
                    ++curBlk;
                    lane = 0;
                }
            }
            if (totalValid == 0) {
                outChild = 0;
                outType = MBVH8_EMPTY;
                return;
            }
            int lastCount = 8;
            if (lane > 0) {
                Tri8Verts &blk = tri8Verts[curBlk];
                for (int k = lane; k < 8; ++k) {
                    blk.p0[0][k] = blk.p0[1][k] = blk.p0[2][k] = 0.f;
                    blk.p1[0][k] = blk.p1[1][k] = blk.p1[2][k] = 0.f;
                    blk.p2[0][k] = blk.p2[1][k] = blk.p2[2][k] = 0.f;
                }
                tri8BlockMetaBase[curBlk] = blkMetaStart;
                lastCount = lane;
                ++curBlk;
            }
            int nBlks = curBlk - firstBlk;
            cur.nTri8Blocks = size_t(curBlk);
            if (nBlks == 1) {
                outChild = firstBlk;
                outType = MakeChildType(MBVH8_TRI8_SINGLE, lastCount);
            } else {
                outChild = int32_t(cur.nTri8Multi);
                tri8MultiLeaves[cur.nTri8Multi++] =
                    Tri8MultiLeaf{firstBlk, nBlks, uint8_t(lastCount)};
                outType = MakeChildType(MBVH8_TRI8_MULTI, 0);
            }
            return;
        }

        if (kind == NODE_KIND_TRI_ALPHA) {
            int firstBlk = int(cur.nAlphaBlocks);
            int curBlk = firstBlk;
            int lane = 0;
            int totalValid = 0;

            for (int i = 0; i < nPrims; ++i) {
                int pi = primPerm ? primPerm[primPtr[i]] : primPtr[i];
                const Triangle *tri = nullptr;
                FloatTexture alphaTex = nullptr;
                Material mat = nullptr;
                const GeometricPrimitive *extraGp = nullptr;
                if (!ExtractAlphaTriangle(primitives[size_t(pi) - directSegCount], &tri,
                                          &alphaTex, &mat, &extraGp)) {
                    ExtractOpaqueTriangle(primitives[size_t(pi) - directSegCount], &tri,
                                          &mat, &extraGp);
                    alphaTex = nullptr;
                }
                const TriangleMesh *mesh = tri->GetMesh();
                const int *v = &mesh->vertexIndices[3 * tri->TriIndex()];
                Point3f p0 = mesh->p[v[0]], p1 = mesh->p[v[1]], p2 = mesh->p[v[2]];
                if (LengthSquared(Cross(p2 - p0, p1 - p0)) == 0.f)
                    continue;

                Tri8Verts &blk = tri8AlphaVerts[curBlk];
                blk.p0[0][lane] = p0.x; blk.p0[1][lane] = p0.y; blk.p0[2][lane] = p0.z;
                blk.p1[0][lane] = p1.x; blk.p1[1][lane] = p1.y; blk.p1[2][lane] = p1.z;
                blk.p2[0][lane] = p2.x; blk.p2[1][lane] = p2.y; blk.p2[2][lane] = p2.z;

                Tri8AlphaMeta &am = tri8AlphaMeta[curBlk];
                if (mesh->uv) {
                    am.uv0[lane] = mesh->uv[v[0]];
                    am.uv1[lane] = mesh->uv[v[1]];
                    am.uv2[lane] = mesh->uv[v[2]];
                } else {
                    am.uv0[lane] = Point2f(0, 0);
                    am.uv1[lane] = Point2f(1, 0);
                    am.uv2[lane] = Point2f(1, 1);
                }
                am.alpha[lane] = alphaTex;
                am.hitMeta[lane] = MakeHitMeta(tri, mat, extraGp);

                ++totalValid;
                ++lane;
                if (lane == 8) {
                    ++curBlk;
                    lane = 0;
                }
            }
            if (totalValid == 0) {
                outChild = 0;
                outType = MBVH8_EMPTY;
                return;
            }
            int lastCount = 8;
            if (lane > 0) {
                Tri8Verts &blk = tri8AlphaVerts[curBlk];
                Tri8AlphaMeta &am = tri8AlphaMeta[curBlk];
                for (int k = lane; k < 8; ++k) {
                    blk.p0[0][k] = blk.p0[1][k] = blk.p0[2][k] = 0.f;
                    blk.p1[0][k] = blk.p1[1][k] = blk.p1[2][k] = 0.f;
                    blk.p2[0][k] = blk.p2[1][k] = blk.p2[2][k] = 0.f;
                    am.alpha[k] = nullptr;
                }
                lastCount = lane;
                ++curBlk;
            }
            int nBlks = curBlk - firstBlk;
            cur.nAlphaBlocks = size_t(curBlk);
            if (nBlks == 1) {
                outChild = firstBlk;
                outType = MakeChildType(MBVH8_TRI8_ALPHA, lastCount);
            } else {
                outChild = int32_t(cur.nAlphaMulti);
                tri8AlphaMultiLeaves[cur.nAlphaMulti++] =
                    Tri8AlphaMultiLeaf{firstBlk, nBlks, uint8_t(lastCount)};
                outType = MakeChildType(MBVH8_TRI8_ALPHA_MULTI, 0);
            }
            return;
        }

#ifndef PBRT_CONSERVATIVE_FP
        if (kind == NODE_KIND_CURVE) {
            int firstCurve = int(cur.nHotCurves);
            for (int i = 0; i < nPrims; ++i) {
                int pi = primPerm ? primPerm[primPtr[i]] : primPtr[i];
                if (size_t(pi) < directSegCount) {
                    size_t k = size_t(pi);
                    size_t parentIdx = 0;
                    int segIdx = 0;
                    if (directCurves->uniformSplitDepth >= 0) {
                        uint32_t uSD = uint32_t(directCurves->uniformSplitDepth);
                        parentIdx = k >> uSD;
                        segIdx = int(k & ((size_t(1) << uSD) - 1));
                    } else {
                        auto it = std::upper_bound(parentSegPrefix.begin(),
                                                   parentSegPrefix.end(), uint32_t(k));
                        parentIdx = size_t(it - parentSegPrefix.begin()) - 1;
                        segIdx = int(k - size_t(parentSegPrefix[parentIdx]));
                    }
                    const DirectCurveParent &parent = (*directCurves)[parentIdx];
                    const DirectCurveState &st = directCurves->states[parent.stateIdx];
                    const int sd = int(parent.splitDepth);
                    const int nSub = 1 << sd;
                    const Float uMin = segIdx / Float(nSub);
                    const Float uMax = (segIdx + 1) / Float(nSub);
                    pstd::array<Point3f, 4> seg =
                        (uMin == 0.f && uMax == 1.f)
                            ? pstd::array<Point3f, 4>{parent.cpObj[0], parent.cpObj[1],
                                                      parent.cpObj[2], parent.cpObj[3]}
                            : CubicBezierControlPoints(
                                  pstd::span<const Point3f>(parent.cpObj, 4), uMin, uMax);
                    HotCurve hc{};
                    if (st.isIdentityTransform) {
                        for (int j = 0; j < 4; ++j) {
                            hc.cpx[j] = seg[j].x;
                            hc.cpy[j] = seg[j].y;
                            hc.cpz[j] = seg[j].z;
                        }
                    } else {
                        for (int j = 0; j < 4; ++j) {
                            Point3f p = (*st.renderFromObject)(seg[j]);
                            hc.cpx[j] = p.x;
                            hc.cpy[j] = p.y;
                            hc.cpz[j] = p.z;
                        }
                    }
                    hc.w0 = st.uniformScale * Lerp(uMin, parent.width0, parent.width1);
                    hc.w1 = st.uniformScale * Lerp(uMax, parent.width0, parent.width1);
                    hc.maxWidthEps =
                        st.uniformScale * std::max(parent.width0, parent.width1) * 0.05f;
                    uint32_t matIdx = directStateMatIdx[parent.stateIdx];
                    hc.primAndFlags =
                        (matIdx & 0x7FFFFu) |
                        (uint32_t(segIdx & 0x7Fu) << 19) |
                        (uint32_t(sd & 7) << 26) |
                        (!st.isIdentityTransform ? 0x20000000u : 0u) |
                        (st.reverseOrientation ? 0x40000000u : 0u) |
                        (parent.isCylinder ? 0x80000000u : 0u);
                    hotCurves[cur.nHotCurves++] = hc;
                    continue;
                }
                const Curve *curve = nullptr;
                float scale = 1.f;
                Material mat = nullptr;
                int sd = 0, segIdx = 0;
                ExtractEligibleCurve(primitives[size_t(pi) - directSegCount], &curve,
                                     &scale, &mat, &sd, &segIdx);
                const CurveCommon *common = curve->GetCommon();
                pstd::array<Point3f, 4> seg =
                    (curve->UMin() == 0.f && curve->UMax() == 1.f)
                        ? pstd::array<Point3f, 4>{common->cpObj[0], common->cpObj[1],
                                                  common->cpObj[2], common->cpObj[3]}
                        : CubicBezierControlPoints(pstd::span<const Point3f>(common->cpObj),
                                                   curve->UMin(), curve->UMax());
                HotCurve hc{};
                if (common->isIdentityTransform) {
                    for (int j = 0; j < 4; ++j) {
                        hc.cpx[j] = seg[j].x;
                        hc.cpy[j] = seg[j].y;
                        hc.cpz[j] = seg[j].z;
                    }
                } else {
                    for (int j = 0; j < 4; ++j) {
                        Point3f p = (*common->renderFromObject)(seg[j]);
                        hc.cpx[j] = p.x;
                        hc.cpy[j] = p.y;
                        hc.cpz[j] = p.z;
                    }
                }
                hc.w0 = scale * Lerp(curve->UMin(), common->width[0], common->width[1]);
                hc.w1 = scale * Lerp(curve->UMax(), common->width[0], common->width[1]);
                hc.maxWidthEps = scale * common->maxWidth * 0.05f;
                uint32_t matIdx = findCurveMatIdx(mat);
                hc.primAndFlags =
                    (matIdx & 0x7FFFFu) |
                    (uint32_t(segIdx & 0x7Fu) << 19) |
                    (uint32_t(sd & 7) << 26) |
                    (!common->isIdentityTransform ? 0x20000000u : 0u) |
                    (common->reverseOrientation ? 0x40000000u : 0u) |
                    (common->type == CurveType::Cylinder ? 0x80000000u : 0u);
                hotCurves[cur.nHotCurves++] = hc;
            }
            if (nPrims <= 15) {
                outChild = firstCurve;
                outType = MakeChildType(MBVH8_CURVE_LEAF, nPrims);
            } else {
                outChild = int32_t(cur.nHotCurveMulti);
                hotCurveMultiLeaves[cur.nHotCurveMulti++] =
                    HotCurveMultiLeaf{firstCurve, nPrims};
                outType = MakeChildType(MBVH8_CURVE_LEAF, 0);
            }
            return;
        }
#endif

        if (kind == NODE_KIND_BLP) {
            int firstQuad = int(cur.nHotQuads);
            for (int i = 0; i < nPrims; ++i) {
                int pi = primPerm ? primPerm[primPtr[i]] : primPtr[i];
                int genIdx = int(size_t(pi) - directSegCount);
                const BilinearPatch *blp = nullptr;
                ExtractEligibleBLP(primitives[genIdx], &blp);
                const BilinearPatchMesh *mesh = blp->GetMesh();
                int blpIdx = blp->BlpIndex();
                const int *v = &mesh->vertexIndices[4 * blpIdx];
                HotQuadMeta qm;
                const Primitive &p = primitives[genIdx];
                if (const SimplePrimitive *sp = p.CastOrNullptr<SimplePrimitive>()) {
                    Material m = sp->GetMaterial();
                    std::memcpy(&qm.payload, static_cast<const void *>(&m),
                                sizeof(Material));
                    qm.hasExtra = false;
                } else {
                    const GeometricPrimitive *gp = p.Cast<GeometricPrimitive>();
                    bool hasExtra = bool(gp->GetAreaLight()) ||
                                    gp->GetMediumInterface().IsMediumTransition();
                    if (hasExtra) {
                        qm.payload = uint64_t(reinterpret_cast<uintptr_t>(gp));
                        qm.hasExtra = true;
                    } else {
                        Material m = gp->GetMaterial();
                        std::memcpy(&qm.payload, static_cast<const void *>(&m),
                                    sizeof(Material));
                        qm.hasExtra = false;
                    }
                }
                hotQuadMeta[cur.nHotQuads] = qm;
                hotQuads[cur.nHotQuads++] = HotQuad{
                    mesh->p[v[0]], mesh->p[v[1]], mesh->p[v[2]], mesh->p[v[3]],
                    mesh, pi, blpIdx};
            }
            if (nPrims <= 15) {
                outChild = firstQuad;
                outType = MakeChildType(MBVH8_BLP_LEAF, nPrims);
            } else {
                outChild = int32_t(cur.nHotQuadMulti);
                hotQuadMultiLeaves[cur.nHotQuadMulti++] =
                    HotQuadMultiLeaf{firstQuad, nPrims};
                outType = MakeChildType(MBVH8_BLP_LEAF, 0);
            }
            return;
        }

        if (kind == NODE_KIND_INSTANCE) {
            int firstInst = int(cur.nHotInstances);
            for (int i = 0; i < nPrims; ++i) {
                int pi = primPerm ? primPerm[primPtr[i]] : primPtr[i];
                const BVHAggregate *blas = nullptr;
                const Transform *rfo = nullptr;
                ExtractHotInstance(primitives[size_t(pi) - directSegCount], &blas, &rfo);
                HotInstance hi{};
                hi.blas = blas;
                hi.flags = 0;
                if (rfo->IsIdentity())
                    hi.flags |= HOT_INST_IDENTITY;
                if (rfo->HasScale())
                    hi.flags |= HOT_INST_HAS_SCALE;
                if (rfo->SwapsHandedness())
                    hi.flags |= HOT_INST_SWAPS_HANDED;
                const SquareMatrix<4> &mInv = rfo->GetInverseMatrix();
                const SquareMatrix<4> &m = rfo->GetMatrix();
                for (int r = 0; r < 3; ++r) {
                    for (int c = 0; c < 4; ++c) {
                        hi.objFromRender[r][c] = float(mInv[r][c]);
                        hi.renderFromObj[r][c] = float(m[r][c]);
                    }
                }
                hi.renderFromObjPtr = rfo;
                hotInstances[cur.nHotInstances++] = hi;
            }
            if (nPrims <= 15) {
                outChild = firstInst;
                outType = MakeChildType(MBVH8_INSTANCE_LEAF, nPrims);
            } else {
                outChild = int32_t(cur.nHotInstanceMulti);
                hotInstanceMultiLeaves[cur.nHotInstanceMulti++] =
                    HotInstanceMultiLeaf{firstInst, nPrims};
                outType = MakeChildType(MBVH8_INSTANCE_LEAF, 0);
            }
            return;
        }

        // Generic fallback leaf (store raw BVH index; direct curves < directSegCount
        // are materialized below during generic leaf compaction)
        int firstPrim = int(cur.nGenericPrims);
        for (int i = 0; i < nPrims; ++i) {
            int pi = primPerm ? primPerm[primPtr[i]] : primPtr[i];
            genericPrimIndices[cur.nGenericPrims++] = pi;
        }
        outChild = int32_t(cur.nGenericLeaves);
        genericLeaves[cur.nGenericLeaves++] = GenericLeaf{firstPrim, nPrims};
        outType = MakeChildType(MBVH8_GENERIC_LEAF, 0);
    };

    auto emitSubtree = [&](auto &self, uint32_t nodeIdx, MBVHCounts &cur) -> int32_t {
        int32_t myIdx = int32_t(cur.nNodes++);
        uint32_t children[8];
        int nChildren = ExpandMBVHChildren(arena, nodeIdx, children);

        Bounds3f cBounds[8];
        int32_t cIdx[8];
        uint8_t cType[8];
        int outSlot = 0;
        for (int i = 0; i < nChildren; ++i) {
            int32_t idx = 0;
            uint8_t ct = MBVH8_EMPTY;
            const BVHBuildNode &cn = arena[children[i]];
            if (cn.IsMBVHLeaf()) {
                emitLeaf(children[i], cur, idx, ct);
            } else {
                idx = self(self, children[i], cur);
                ct = MakeChildType(MBVH8_INTERIOR, 0);
            }
            if (ct != MBVH8_EMPTY) {
                cBounds[outSlot] = cn.Bounds();
                cIdx[outSlot] = idx;
                cType[outSlot] = ct;
                ++outSlot;
            }
        }
        PackQuantizedNode(mbvhNodes[myIdx], outSlot, cBounds, cIdx, cType);
        return myIdx;
    };

    // Advise Transparent Huge Pages (MADV_HUGEPAGE) on large (>= 2 MiB) MBVH8 arrays on Linux
    auto adviseHuge = [](const auto &vec) {
#if defined(__linux__) && defined(MADV_HUGEPAGE)
        using ElemT = typename std::decay_t<decltype(vec)>::value_type;
        size_t bytes = vec.size() * sizeof(ElemT);
        if (bytes >= (2u << 20)) {
            uintptr_t start = reinterpret_cast<uintptr_t>(vec.data()) & ~uintptr_t(4095);
            uintptr_t end = reinterpret_cast<uintptr_t>(vec.data()) + bytes;
            (void)::madvise(reinterpret_cast<void *>(start), end - start, MADV_HUGEPAGE);
        }
#else
        (void)vec;
#endif
    };

    // Pass 2 & Pass 3: Exact count -> exact single allocation -> parallel lock-free emit!
    auto allocateAll = [&](const MBVHCounts &tot) {
        mbvhNodes.resize(tot.nNodes);
        tri8Verts.resize(tot.nTri8Blocks);
        tri8BlockMetaBase.resize(tot.nTri8Blocks);
        if (useCompactGroups)
            tri8TriIndices.resize(tot.nTri8Meta);
        else
            tri8HitMeta.resize(tot.nTri8Meta);
        tri8MultiLeaves.resize(tot.nTri8Multi);
        tri8AlphaVerts.resize(tot.nAlphaBlocks);
        tri8AlphaMeta.resize(tot.nAlphaBlocks);
        tri8AlphaMultiLeaves.resize(tot.nAlphaMulti);
        hotCurves.resize(tot.nHotCurves);
        hotCurveMultiLeaves.resize(tot.nHotCurveMulti);
        hotQuads.resize(tot.nHotQuads);
        hotQuadMeta.resize(tot.nHotQuads);
        hotQuadMultiLeaves.resize(tot.nHotQuadMulti);
        hotInstances.resize(tot.nHotInstances);
        hotInstanceMultiLeaves.resize(tot.nHotInstanceMulti);
        genericLeaves.resize(tot.nGenericLeaves);
        genericPrimIndices.resize(tot.nGenericPrims);
        adviseHuge(mbvhNodes);
        adviseHuge(tri8Verts);
        adviseHuge(tri8BlockMetaBase);
        adviseHuge(tri8TriIndices);
        adviseHuge(tri8HitMeta);
        adviseHuge(tri8AlphaVerts);
        adviseHuge(tri8AlphaMeta);
        adviseHuge(hotCurves);
        adviseHuge(hotQuads);
        adviseHuge(hotQuadMeta);
        adviseHuge(hotInstances);
    };

    if (origNumPrims < 4096) {
        MBVHCounts total;
        CountMBVHSubtree(arena, rootIdx, total);
        allocateAll(total);
        MBVHCounts cursor;
        emitSubtree(emitSubtree, rootIdx, cursor);
    } else {
        // Collect top-level MBVH8 skeleton down to depth 2..3 (parallel frontier subtrees)
        struct TopNodeSpec {
            int32_t myNodeIdx;
            int nChildren;
            uint32_t children[8];
            int childTopIdx[8];
            int childFrontierIdx[8];
        };
        std::vector<TopNodeSpec> topNodes;
        std::vector<uint32_t> frontierRoots;
        MBVHCounts topLeafCounts;

        const int maxTopDepth = (origNumPrims >= 4000000) ? 3 : 2;
        auto collectTop = [&](auto &self, uint32_t nodeIdx, int depth) -> int {
            int tIdx = int(topNodes.size());
            topNodes.emplace_back();
            topNodes[tIdx].myNodeIdx = int32_t(tIdx);
            uint32_t children[8];
            int nChildren = ExpandMBVHChildren(arena, nodeIdx, children);
            topNodes[tIdx].nChildren = nChildren;
            for (int i = 0; i < nChildren; ++i) {
                topNodes[tIdx].children[i] = children[i];
                topNodes[tIdx].childTopIdx[i] = -1;
                topNodes[tIdx].childFrontierIdx[i] = -1;
                const BVHBuildNode &cn = arena[children[i]];
                if (cn.IsMBVHLeaf()) {
                    CountLeaf(cn, topLeafCounts);
                } else if (depth < maxTopDepth && cn.HasAtLeast1024Prims()) {
                    int childTop = self(self, children[i], depth + 1);
                    topNodes[tIdx].childTopIdx[i] = childTop;
                } else {
                    int fIdx = int(frontierRoots.size());
                    frontierRoots.push_back(children[i]);
                    topNodes[tIdx].childFrontierIdx[i] = fIdx;
                }
            }
            return tIdx;
        };
        collectTop(collectTop, rootIdx, 0);

        const size_t nFrontier = frontierRoots.size();
        std::vector<size_t> lptOrder(nFrontier);
        std::iota(lptOrder.begin(), lptOrder.end(), 0);
        std::sort(lptOrder.begin(), lptOrder.end(), [&](size_t a, size_t b) {
            const BVHBuildNode &na = arena[frontierRoots[a]];
            const BVHBuildNode &nb = arena[frontierRoots[b]];
            int pa = na.SubtreeSizeBucket();
            int pb = nb.SubtreeSizeBucket();
            if (pa != pb)
                return pa > pb;
            return na.Bounds().SurfaceArea() > nb.Bounds().SurfaceArea();
        });

        // Pass 2: Parallel LPT count over frontier subtrees (1 task at a time)
        std::vector<MBVHCounts> subCounts(nFrontier);
        if (nFrontier > 1 && RunningThreads() > 1) {
            std::atomic<size_t> nextTask{0};
            int nWorkers = std::min<int>(RunningThreads(), int(nFrontier));
            ParallelFor(0, int64_t(nWorkers), [&](int64_t) {
                while (true) {
                    size_t k = nextTask.fetch_add(1, std::memory_order_relaxed);
                    if (k >= nFrontier)
                        break;
                    size_t idx = lptOrder[k];
                    CountMBVHSubtree(arena, frontierRoots[idx], subCounts[idx]);
                }
            });
        } else {
            for (size_t i = 0; i < nFrontier; ++i)
                CountMBVHSubtree(arena, frontierRoots[i], subCounts[i]);
        }

        // Prefix sum exact offsets in spatial DFS order
        MBVHCounts total;
        total.nNodes = topNodes.size();
        MBVHCounts topCursor;
        topCursor.nNodes = 0;
        total.Add(topLeafCounts);

        std::vector<MBVHCounts> subCursors(nFrontier);
        for (size_t i = 0; i < nFrontier; ++i) {
            subCursors[i] = total;
            total.Add(subCounts[i]);
        }

        // Exact single resize (zero vector doubling peak!)
        allocateAll(total);

        // Re-sort execution order by exact unclamped node count for Pass 3 LPT scheduling
        std::sort(lptOrder.begin(), lptOrder.end(), [&](size_t a, size_t b) {
            return subCounts[a].nNodes > subCounts[b].nNodes;
        });

        // Pass 3: Parallel LPT lock-free emit over frontier subtrees (1 task at a time)
        std::vector<int32_t> frontierNodeIdx(nFrontier);
        if (nFrontier > 1 && RunningThreads() > 1) {
            std::atomic<size_t> nextTask{0};
            int nWorkers = std::min<int>(RunningThreads(), int(nFrontier));
            ParallelFor(0, int64_t(nWorkers), [&](int64_t) {
                while (true) {
                    size_t k = nextTask.fetch_add(1, std::memory_order_relaxed);
                    if (k >= nFrontier)
                        break;
                    size_t idx = lptOrder[k];
                    frontierNodeIdx[idx] =
                        emitSubtree(emitSubtree, frontierRoots[idx], subCursors[idx]);
                }
            });
        } else {
            for (size_t i = 0; i < nFrontier; ++i)
                frontierNodeIdx[i] =
                    emitSubtree(emitSubtree, frontierRoots[i], subCursors[i]);
        }

        // Fill top-level MBVH8 nodes serially
        for (const TopNodeSpec &spec : topNodes) {
            Bounds3f cBounds[8];
            int32_t cIdx[8];
            uint8_t cType[8];
            int outSlot = 0;
            for (int i = 0; i < spec.nChildren; ++i) {
                int32_t idx = 0;
                uint8_t ct = MBVH8_EMPTY;
                if (spec.childTopIdx[i] >= 0) {
                    idx = topNodes[spec.childTopIdx[i]].myNodeIdx;
                    ct = MakeChildType(MBVH8_INTERIOR, 0);
                } else if (spec.childFrontierIdx[i] >= 0) {
                    idx = frontierNodeIdx[spec.childFrontierIdx[i]];
                    ct = MakeChildType(MBVH8_INTERIOR, 0);
                } else {
                    emitLeaf(spec.children[i], topCursor, idx, ct);
                }
                if (ct != MBVH8_EMPTY) {
                    cBounds[outSlot] = arena[spec.children[i]].Bounds();
                    cIdx[outSlot] = idx;
                    cType[outSlot] = ct;
                    ++outSlot;
                }
            }
            PackQuantizedNode(mbvhNodes[spec.myNodeIdx], outSlot, cBounds, cIdx, cType);
        }
    }

    hasTri8 = !tri8Verts.empty() || !tri8AlphaVerts.empty();
    hasHotCurves = !hotCurves.empty();
    hasCachedNullMaterial = true;
    rootIsLeafOnly = false;
    if (mbvhNodes.size() == 1) {
        const MBVH8Node &r0 = mbvhNodes[0];
        bool allLeaves = true;
        for (int i = 0; i < 8; ++i) {
            if ((r0.validMask & (1u << i)) &&
                (r0.childType[i] & 0x0Fu) == MBVH8_INTERIOR) {
                allLeaves = false;
                break;
            }
        }
        rootIsLeafOnly = allLeaves;
    }
    // Every non-generic leaf (Tri8, Tri8Alpha, HotCurve, HotQuad, HotInstance) is now
    // 100% self-contained! Drop primitives[] completely when genericLeaves is empty,
    // or compact it to ONLY the primitives referenced by genericLeaves.
    (void)isAllPureTri;
    retainsSimpleTriangles = false;
    retainsAlphaOnlyTriangles = false;
    retainsSimpleCurves = false;
    retainsStaticInstances = false;
    if (genericLeaves.empty()) {
        std::vector<Primitive>().swap(primitives);
        std::vector<int>().swap(genericPrimIndices);
    } else {
        std::vector<Primitive> compactPrims;
        compactPrims.reserve(genericPrimIndices.size());
#ifndef PBRT_CONSERVATIVE_FP
        size_t nDirectGeneric = 0;
        if (hasDirectCurves) {
            for (int pi : genericPrimIndices)
                if (size_t(pi) < directSegCount)
                    ++nDirectGeneric;
        }
        if (nDirectGeneric > 0)
            directCurveStorage = std::make_unique<DirectCurveStorage>(
                std::min(nDirectGeneric, directCurves->Size()), nDirectGeneric);
        std::unordered_map<size_t, CurveCommon *> directParentCommons;
#endif
        for (int &pi : genericPrimIndices) {
            int newIdx = int(compactPrims.size());
            Primitive gp;
#ifndef PBRT_CONSERVATIVE_FP
            if (hasDirectCurves && size_t(pi) < directSegCount) {
                size_t k = size_t(pi);
                size_t parentIdx = 0;
                int segIdx = 0;
                if (directCurves->uniformSplitDepth >= 0) {
                    uint32_t uSD = uint32_t(directCurves->uniformSplitDepth);
                    parentIdx = k >> uSD;
                    segIdx = int(k & ((size_t(1) << uSD) - 1));
                } else {
                    auto it = std::upper_bound(parentSegPrefix.begin(),
                                               parentSegPrefix.end(), uint32_t(k));
                    parentIdx = size_t(it - parentSegPrefix.begin()) - 1;
                    segIdx = int(k - size_t(parentSegPrefix[parentIdx]));
                }
                const DirectCurveParent &parent = (*directCurves)[parentIdx];
                const DirectCurveState &st = directCurves->states[parent.stateIdx];
                auto [it, inserted] = directParentCommons.emplace(parentIdx, nullptr);
                if (inserted)
                    it->second = directCurveStorage->AddParent(parent, st);
                int nSub = 1 << int(parent.splitDepth);
                Material mat = curveMaterials[directStateMatIdx[parent.stateIdx]];
                gp = directCurveStorage->AddSegment(it->second, segIdx, nSub, mat);
            } else {
                gp = primitives[size_t(pi) - directSegCount];
            }
#else
            gp = primitives[pi];
#endif
            compactPrims.push_back(gp);
            pi = newIdx;
            if (const SimplePrimitive *sp = gp.CastOrNullptr<SimplePrimitive>()) {
                if (sp->GetShape().Is<Triangle>())
                    retainsSimpleTriangles = true;
                else if (sp->GetShape().Is<Curve>())
                    retainsSimpleCurves = true;
            } else if (const GeometricPrimitive *geo =
                           gp.CastOrNullptr<GeometricPrimitive>()) {
                if (geo->GetShape().Is<Triangle>()) {
                    retainsSimpleTriangles = true;
                    if (geo->GetAlpha())
                        retainsAlphaOnlyTriangles = true;
                } else if (geo->GetShape().Is<Curve>()) {
                    retainsSimpleCurves = true;
                }
            } else if (gp.Is<TransformedPrimitive>()) {
                retainsStaticInstances = true;
            }
        }
        primitives.swap(compactPrims);
    }
    if (hotCurves.empty())
        std::vector<Material>().swap(curveMaterials);
}
#else
void BVHAggregate::buildMBVH8(BVHBuildArena &, uint32_t, size_t, const int32_t *,
                              pstd::span<const CompactTriRun>, const DirectCurveBatch *,
                              size_t, pstd::span<const uint32_t>,
                              pstd::span<const uint32_t>) {}
#endif

#ifdef PBRT_BVH_MBVH8
PBRT_MBVH8_TARGET void BVHAggregate::prefetchChildMBVH8(int32_t idx,
                                                        uint8_t packedType) const {
    uint8_t tag = packedType & 0x0Fu;
    if (tag == MBVH8_INTERIOR) {
        const char *p = reinterpret_cast<const char *>(&mbvhNodes[idx]);
        __builtin_prefetch(p, 0, 3);
        __builtin_prefetch(p + 64, 0, 3);
    } else if (tag == MBVH8_TRI8_SINGLE) {
        const char *p = reinterpret_cast<const char *>(&tri8Verts[idx]);
        __builtin_prefetch(p, 0, 2);
        __builtin_prefetch(p + 64, 0, 2);
        __builtin_prefetch(p + 128, 0, 2);
        __builtin_prefetch(p + 192, 0, 2);
        __builtin_prefetch(p + 256, 0, 2);
    } else if (tag == MBVH8_TRI8_ALPHA) {
        const char *p = reinterpret_cast<const char *>(&tri8AlphaVerts[idx]);
        __builtin_prefetch(p, 0, 2);
        __builtin_prefetch(p + 64, 0, 2);
        __builtin_prefetch(p + 128, 0, 2);
        __builtin_prefetch(p + 192, 0, 2);
        __builtin_prefetch(p + 256, 0, 2);
    } else if (tag == MBVH8_CURVE_LEAF && (packedType >> 4) != 0) {
        __builtin_prefetch(&hotCurves[idx], 0, 2);
    } else if (tag == MBVH8_BLP_LEAF && (packedType >> 4) != 0) {
        __builtin_prefetch(&hotQuads[idx], 0, 2);
    } else if (tag == MBVH8_INSTANCE_LEAF && (packedType >> 4) != 0) {
        __builtin_prefetch(&hotInstances[idx], 0, 2);
    }
}

PBRT_MBVH8_TARGET bool BVHAggregate::testLeafAnyMBVH8(
    int32_t idx, uint8_t packedType, const Ray &ray, Float tMax,
    const RayTriPrecomp &triPrecomp, float rayLen, float invRayLen,
    const Vector3f &rayEz) const {
#ifdef PBRT_CONSERVATIVE_FP
    (void)rayLen;
    (void)invRayLen;
    (void)rayEz;
#endif
    uint8_t tag = packedType & 0x0Fu;
    if (tag == MBVH8_TRI8_SINGLE) {
        return IntersectTri8Any(tri8Verts[idx], packedType >> 4, ray, triPrecomp, tMax);
    } else if (tag == MBVH8_TRI8_MULTI) {
        const Tri8MultiLeaf &ml = tri8MultiLeaves[idx];
        for (int b = 0; b < ml.numBlocks; ++b) {
            if (b + 1 < ml.numBlocks) {
                const char *np =
                    reinterpret_cast<const char *>(&tri8Verts[ml.firstBlock + b + 1]);
                __builtin_prefetch(np, 0, 2);
                __builtin_prefetch(np + 64, 0, 2);
                __builtin_prefetch(np + 128, 0, 2);
                __builtin_prefetch(np + 192, 0, 2);
                __builtin_prefetch(np + 256, 0, 2);
            }
            int cnt = (b + 1 == ml.numBlocks) ? int(ml.lastBlockCount) : 8;
            if (IntersectTri8Any(tri8Verts[ml.firstBlock + b], cnt, ray, triPrecomp,
                                 tMax))
                return true;
        }
        return false;
    } else if (tag == MBVH8_TRI8_ALPHA) {
        return IntersectTri8AlphaAny(tri8AlphaVerts[idx], tri8AlphaMeta[idx],
                                     packedType >> 4, ray, triPrecomp, tMax);
    } else if (tag == MBVH8_TRI8_ALPHA_MULTI) {
        const Tri8AlphaMultiLeaf &ml = tri8AlphaMultiLeaves[idx];
        for (int b = 0; b < ml.numBlocks; ++b) {
            int cnt = (b + 1 == ml.numBlocks) ? int(ml.lastBlockCount) : 8;
            if (IntersectTri8AlphaAny(tri8AlphaVerts[ml.firstBlock + b],
                                      tri8AlphaMeta[ml.firstBlock + b], cnt, ray,
                                      triPrecomp, tMax))
                return true;
        }
        return false;
    }
#ifndef PBRT_CONSERVATIVE_FP
    else if (tag == MBVH8_CURVE_LEAF) {
        int cnt = packedType >> 4;
        int first = idx;
        if (cnt == 0) {
            const HotCurveMultiLeaf &cl = hotCurveMultiLeaves[idx];
            first = cl.firstCurve;
            cnt = cl.numCurves;
        }
        float tLim = tMax;
        for (int i = 0; i < cnt; ++i) {
            if (IntersectHotCurve(hotCurves[first + i], ray, rayLen, invRayLen, rayEz,
                                  tLim, nullptr))
                return true;
        }
        return false;
    }
#endif
    else if (tag == MBVH8_BLP_LEAF) {
        int cnt = packedType >> 4;
        int first = idx;
        if (cnt == 0) {
            const HotQuadMultiLeaf &ql = hotQuadMultiLeaves[idx];
            first = ql.firstQuad;
            cnt = ql.numQuads;
        }
        for (int i = 0; i < cnt; ++i) {
            const HotQuad &q = hotQuads[first + i];
            if (IntersectBilinearPatch(ray, tMax, q.p00, q.p10, q.p01, q.p11).has_value())
                return true;
        }
        return false;
    } else if (tag == MBVH8_INSTANCE_LEAF) {
        int cnt = packedType >> 4;
        int first = idx;
        if (cnt == 0) {
            const HotInstanceMultiLeaf &il = hotInstanceMultiLeaves[idx];
            first = il.firstInstance;
            cnt = il.numInstances;
        }
        for (int i = 0; i < cnt; ++i) {
            const HotInstance &inst = hotInstances[first + i];
            float tMaxObj = tMax;
            Ray objRay = TransformHotInstanceRay(inst, ray, tMaxObj);
            if (tMaxObj > 0.f && inst.blas->intersectPMBVH8(objRay, tMaxObj))
                return true;
        }
        return false;
    } else if (tag == MBVH8_GENERIC_LEAF) {
        const GenericLeaf &gl = genericLeaves[idx];
        for (int i = 0; i < gl.numPrims; ++i) {
            if (primitives[genericPrimIndices[gl.firstPrim + i]].IntersectP(ray, tMax))
                return true;
        }
        return false;
    }
    return false;
}

enum : uint8_t {
    MBVH8_HIT_NONE      = 0,
    MBVH8_HIT_TRI       = 1,
    MBVH8_HIT_TRI_ALPHA = 2,
    MBVH8_HIT_CURVE     = 3,
    MBVH8_HIT_BLP       = 4,
    MBVH8_HIT_GENERIC   = 5,
};

// Trivially copyable compact raw-hit result carried across TLAS->BLAS recursion
// (defers SurfaceInteraction & instance transforms until final top-level winner is known)
struct MBVH8RawHit {
    static constexpr int kMaxInstDepth = 4;

    const BVHAggregate *owner;
    float t;
    uint8_t kind;
    uint8_t instDepth;
    uint16_t _pad;
    float hitRayO[3];
    float hitRayD[3];
    const HotInstance *instChain[kMaxInstDepth];

    union {
        struct {
            float b0, b1, b2, t;
            int32_t blockIdx;
            int32_t lane;
        } tri;
#ifndef PBRT_CONSERVATIVE_FP
        struct {
            int32_t curveIdx;
            uint32_t primAndFlags;
            float tHit;
            float segS;
            float hitWidth;
            float ptCurveDist2;
            float pc[3];
            float dpcdw[3];
            float ex[3];
            float ey[3];
            float ez[3];
        } curve;
#endif
        struct {
            float u, v, t;
            int32_t quadIdx;
        } blp;
    } u;
};
static_assert(std::is_trivially_copyable_v<MBVH8RawHit>,
              "MBVH8RawHit must be trivially copyable");
static_assert(std::is_trivially_default_constructible_v<MBVH8RawHit>,
              "MBVH8RawHit must be trivially default-constructible");

#ifndef PBRT_CONSERVATIVE_FP
static inline void StoreHotCurveRawHit(MBVH8RawHit &hit, const BVHAggregate *owner,
                                       int curveIdx, float curTMax,
                                       const HotCurveHit &ch) {
    hit.owner = owner;
    hit.t = curTMax;
    hit.kind = MBVH8_HIT_CURVE;
    hit.instDepth = 0;
    hit.u.curve.curveIdx = curveIdx;
    hit.u.curve.primAndFlags = ch.primAndFlags;
    hit.u.curve.tHit = ch.tHit;
    hit.u.curve.segS = ch.segS;
    hit.u.curve.hitWidth = ch.hitWidth;
    hit.u.curve.ptCurveDist2 = ch.ptCurveDist2;
    hit.u.curve.pc[0] = ch.pc.x;
    hit.u.curve.pc[1] = ch.pc.y;
    hit.u.curve.pc[2] = ch.pc.z;
    hit.u.curve.dpcdw[0] = ch.dpcdw.x;
    hit.u.curve.dpcdw[1] = ch.dpcdw.y;
    hit.u.curve.dpcdw[2] = ch.dpcdw.z;
    hit.u.curve.ex[0] = ch.ex.x;
    hit.u.curve.ex[1] = ch.ex.y;
    hit.u.curve.ex[2] = ch.ex.z;
    hit.u.curve.ey[0] = ch.ey.x;
    hit.u.curve.ey[1] = ch.ey.y;
    hit.u.curve.ey[2] = ch.ey.z;
    hit.u.curve.ez[0] = ch.ez.x;
    hit.u.curve.ez[1] = ch.ez.y;
    hit.u.curve.ez[2] = ch.ez.z;
}
#endif

// Use the original, unquantized positions of the winning lane. The indexed
// mesh still supplies the UVs, normals, tangents and face index.
static inline SurfaceInteraction MaterializeTriangle(const TriangleMesh *mesh,
        int index, TriangleIntersection ti, const Ray &ray, const Tri8Verts &blk, int lane) {
    if (mesh->p)
        return Triangle::InteractionFromIntersection(mesh, index, ti, ray.time, -ray.d);
    Point3f p0(blk.p0[0][lane], blk.p0[1][lane], blk.p0[2][lane]);
    Point3f p1(blk.p1[0][lane], blk.p1[1][lane], blk.p1[2][lane]);
    Point3f p2(blk.p2[0][lane], blk.p2[1][lane], blk.p2[2][lane]);
    return Triangle::InteractionFromVertices(mesh, index, ti, ray.time, -ray.d, p0, p1, p2);
}

[[gnu::noinline]] pstd::optional<ShapeIntersection> BVHAggregate::materializeMBVH8Hit(
    const Ray &topRay, const MBVH8RawHit &hit,
    pstd::optional<ShapeIntersection> &genericSi) {
    if (hit.kind == MBVH8_HIT_NONE)
        return {};

    Ray localRay = (hit.instDepth == 0)
                       ? topRay
                       : Ray(Point3f(hit.hitRayO[0], hit.hitRayO[1], hit.hitRayO[2]),
                             Vector3f(hit.hitRayD[0], hit.hitRayD[1], hit.hitRayD[2]),
                             topRay.time, topRay.medium);

    const BVHAggregate *owner = hit.owner;
    ShapeIntersection si;

    if (hit.kind == MBVH8_HIT_TRI) {
        TriangleIntersection ti{hit.u.tri.b0, hit.u.tri.b1, hit.u.tri.b2, hit.u.tri.t};
        uint32_t metaIdx =
            owner->tri8BlockMetaBase[hit.u.tri.blockIdx] + uint32_t(hit.u.tri.lane);
        if (!owner->tri8Groups.empty()) {
            uint32_t packed = owner->tri8TriIndices[metaIdx];
            const Tri8Group &g = owner->tri8Groups[packed >> 28];
            SurfaceInteraction intr = MaterializeTriangle(
                g.mesh, int(packed & 0x0FFFFFFFu), ti, localRay,
                owner->tri8Verts[hit.u.tri.blockIdx], hit.u.tri.lane);
            intr.SetIntersectionProperties(g.material, nullptr, nullptr, localRay.medium);
            si = ShapeIntersection{intr, ti.t};
        } else {
            const Tri8HitMeta &meta = owner->tri8HitMeta[metaIdx];
            const TriangleMesh *mesh =
                Triangle::GetMeshByIndex(int(meta.meshIndexAndFlags & 0x7FFFFFFFu));
            SurfaceInteraction intr = MaterializeTriangle(
                mesh, meta.triIndex, ti, localRay,
                owner->tri8Verts[hit.u.tri.blockIdx], hit.u.tri.lane);
            if (meta.meshIndexAndFlags & 0x80000000u) [[unlikely]] {
                const GeometricPrimitive *gp = meta.GetExtraGP();
                intr.SetIntersectionProperties(gp->GetMaterial(), gp->GetAreaLight(),
                                               &gp->GetMediumInterface(),
                                               localRay.medium);
            } else {
                intr.SetIntersectionProperties(meta.GetMaterial(), nullptr, nullptr,
                                               localRay.medium);
            }
            si = ShapeIntersection{intr, ti.t};
        }
    } else if (hit.kind == MBVH8_HIT_TRI_ALPHA) {
        TriangleIntersection ti{hit.u.tri.b0, hit.u.tri.b1, hit.u.tri.b2, hit.u.tri.t};
        const Tri8HitMeta &meta =
            owner->tri8AlphaMeta[hit.u.tri.blockIdx].hitMeta[hit.u.tri.lane];
        const TriangleMesh *mesh =
            Triangle::GetMeshByIndex(int(meta.meshIndexAndFlags & 0x7FFFFFFFu));
        SurfaceInteraction intr = MaterializeTriangle(
            mesh, meta.triIndex, ti, localRay,
            owner->tri8AlphaVerts[hit.u.tri.blockIdx], hit.u.tri.lane);
        if (meta.meshIndexAndFlags & 0x80000000u) [[unlikely]] {
            const GeometricPrimitive *gp = meta.GetExtraGP();
            intr.SetIntersectionProperties(gp->GetMaterial(), gp->GetAreaLight(),
                                           &gp->GetMediumInterface(), localRay.medium);
        } else {
            intr.SetIntersectionProperties(meta.GetMaterial(), nullptr, nullptr,
                                           localRay.medium);
        }
        si = ShapeIntersection{intr, ti.t};
    }
#ifndef PBRT_CONSERVATIVE_FP
    else if (hit.kind == MBVH8_HIT_CURVE) {
        const auto &c = hit.u.curve;
        const HotCurve &hc = owner->hotCurves[c.curveIdx];
        uint32_t meta = hc.primAndFlags;
        bool isCyl = (meta & 0x80000000u) != 0;
        bool revOrient = (meta & 0x40000000u) != 0;
        bool hasXform = (meta & 0x20000000u) != 0;
        int sd = int((meta >> 26) & 7u);
        int segIdx = int((meta >> 19) & 0x7Fu);
        uint32_t matIdx = meta & 0x7FFFFu;
        Material mat = owner->curveMaterials[matIdx];

        int nSub = 1 << sd;
        Float invNSub = Float(1) / Float(nSub);
        Float uMin = Float(segIdx) * invNSub;
        Float uMax = Float(segIdx + 1) * invNSub;
        Float u = Clamp(Lerp(c.segS, uMin, uMax), uMin, uMax);
        Float ptCurveDist = std::sqrt(c.ptCurveDist2);
        Float edgeFunc = c.dpcdw[0] * -c.pc[1] + c.pc[0] * c.dpcdw[1];
        Float v = (edgeFunc > 0) ? 0.5f + ptCurveDist / c.hitWidth
                                 : 0.5f - ptCurveDist / c.hitWidth;

        Point3f segCp[4] = {
            Point3f(hc.cpx[0], hc.cpy[0], hc.cpz[0]),
            Point3f(hc.cpx[1], hc.cpy[1], hc.cpz[1]),
            Point3f(hc.cpx[2], hc.cpy[2], hc.cpz[2]),
            Point3f(hc.cpx[3], hc.cpy[3], hc.cpz[3]),
        };
        Vector3f dpdu;
        EvaluateCubicBezier(pstd::MakeConstSpan(segCp), c.segS, &dpdu);
        dpdu *= Float(nSub);
        DCHECK_NE(Vector3f(0, 0, 0), dpdu);

        Vector3f ex(c.ex[0], c.ex[1], c.ex[2]);
        Vector3f ey(c.ey[0], c.ey[1], c.ey[2]);
        Vector3f ez(c.ez[0], c.ez[1], c.ez[2]);
        Vector3f dpduPlane(Dot(ex, dpdu), Dot(ey, dpdu), Dot(ez, dpdu));
        Vector3f dpdvPlane =
            Normalize(Vector3f(-dpduPlane.y, dpduPlane.x, 0)) * c.hitWidth;
        if (isCyl) {
            Float rad = Radians(Lerp(v, Float(-90), Float(90)));
            Vector3f axis = Normalize(dpduPlane);
            dpdvPlane =
                dpdvPlane * std::cos(rad) + Cross(axis, dpdvPlane) * std::sin(rad);
        }
        Vector3f dpdv = ex * dpdvPlane.x + ey * dpdvPlane.y + ez * dpdvPlane.z;

        Point3f pHit = localRay(c.tHit);
        Vector3f pError(c.hitWidth, c.hitWidth, c.hitWidth);
        if (hasXform)
            pError += gamma(3) * Abs(Vector3f(pHit));
        Point3fi pi(pHit, pError);
        SurfaceInteraction intr(pi, {u, v}, -ez, dpdu, dpdv, Normal3f(), Normal3f(),
                                localRay.time, revOrient);
        intr.SetIntersectionProperties(mat, nullptr, nullptr, localRay.medium);
        si = ShapeIntersection{intr, c.tHit};
    }
#endif
    else if (hit.kind == MBVH8_HIT_BLP) {
        const HotQuad &q = owner->hotQuads[hit.u.blp.quadIdx];
        SurfaceInteraction intr = BilinearPatch::InteractionFromIntersection(
            q.mesh, q.blpIndex, Point2f(hit.u.blp.u, hit.u.blp.v), localRay.time,
            -localRay.d);
        const HotQuadMeta &qm = owner->hotQuadMeta[hit.u.blp.quadIdx];
        if (qm.hasExtra) {
            const GeometricPrimitive *gp = qm.GetExtraGP();
            intr.SetIntersectionProperties(gp->GetMaterial(), gp->GetAreaLight(),
                                           &gp->GetMediumInterface(), localRay.medium);
        } else {
            intr.SetIntersectionProperties(qm.GetMaterial(), nullptr, nullptr,
                                           localRay.medium);
        }
        si = ShapeIntersection{intr, hit.u.blp.t};
    } else {
        si = *genericSi;
    }

    for (int i = 0; i < int(hit.instDepth); ++i)
        TransformHotInstanceSI(*hit.instChain[i], si.intr);
    return si;
}

// Outlined uncommon-leaf dispatcher (keeps main traversal loop tiny and low-spill!)
PBRT_MBVH8_TARGET [[gnu::noinline]] bool BVHAggregate::intersectExtendedLeafMBVH8(
    int32_t idx, uint8_t packedType, const Ray &ray, float &curTMax,
    const RayTriPrecomp &triPrecomp, MBVH8RawHit &hit,
    pstd::optional<ShapeIntersection> *genericSi) const {
    uint8_t tag = packedType & 0x0Fu;
    bool hitAny = false;

    if (tag == MBVH8_TRI8_MULTI) {
        const Tri8MultiLeaf &ml = tri8MultiLeaves[idx];
        for (int b = 0; b < ml.numBlocks; ++b) {
            if (b + 1 < ml.numBlocks) {
                const char *np =
                    reinterpret_cast<const char *>(&tri8Verts[ml.firstBlock + b + 1]);
                __builtin_prefetch(np, 0, 2);
                __builtin_prefetch(np + 64, 0, 2);
                __builtin_prefetch(np + 128, 0, 2);
                __builtin_prefetch(np + 192, 0, 2);
                __builtin_prefetch(np + 256, 0, 2);
            }
            int cnt = (b + 1 == ml.numBlocks) ? int(ml.lastBlockCount) : 8;
            TriangleIntersection ti;
            int lane = -1;
            if (IntersectTri8Closest(tri8Verts[ml.firstBlock + b], cnt, ray, triPrecomp,
                                     curTMax, ti, lane)) {
                hit.owner = this;
                hit.t = curTMax;
                hit.kind = MBVH8_HIT_TRI;
                hit.instDepth = 0;
                hit.u.tri.b0 = ti.b0;
                hit.u.tri.b1 = ti.b1;
                hit.u.tri.b2 = ti.b2;
                hit.u.tri.t = ti.t;
                hit.u.tri.blockIdx = ml.firstBlock + b;
                hit.u.tri.lane = lane;
                hitAny = true;
            }
        }
    } else if (tag == MBVH8_TRI8_ALPHA_MULTI) {
        const Tri8AlphaMultiLeaf &ml = tri8AlphaMultiLeaves[idx];
        for (int b = 0; b < ml.numBlocks; ++b) {
            int cnt = (b + 1 == ml.numBlocks) ? int(ml.lastBlockCount) : 8;
            TriangleIntersection ti;
            int alphaLane = -1;
            if (IntersectTri8AlphaClosest(tri8AlphaVerts[ml.firstBlock + b],
                                          tri8AlphaMeta[ml.firstBlock + b], cnt, ray,
                                          triPrecomp, curTMax, ti, alphaLane)) {
                hit.owner = this;
                hit.t = curTMax;
                hit.kind = MBVH8_HIT_TRI_ALPHA;
                hit.instDepth = 0;
                hit.u.tri.b0 = ti.b0;
                hit.u.tri.b1 = ti.b1;
                hit.u.tri.b2 = ti.b2;
                hit.u.tri.t = ti.t;
                hit.u.tri.blockIdx = ml.firstBlock + b;
                hit.u.tri.lane = alphaLane;
                hitAny = true;
            }
        }
    }
#ifndef PBRT_CONSERVATIVE_FP
    else if (tag == MBVH8_CURVE_LEAF) {
        float rayLen = Length(ray.d);
        float invRayLen = 1.f / rayLen;
        Vector3f rayEz = ray.d * invRayLen;
        int cnt = packedType >> 4;
        int first = idx;
        if (cnt == 0) {
            const HotCurveMultiLeaf &cl = hotCurveMultiLeaves[idx];
            first = cl.firstCurve;
            cnt = cl.numCurves;
        }
        HotCurveHit ch;
        for (int i = 0; i < cnt; ++i) {
            if (IntersectHotCurve(hotCurves[first + i], ray, rayLen, invRayLen, rayEz,
                                  curTMax, &ch)) {
                StoreHotCurveRawHit(hit, this, first + i, curTMax, ch);
                hitAny = true;
            }
        }
    }
#endif
    else if (tag == MBVH8_BLP_LEAF) {
        int cnt = packedType >> 4;
        int first = idx;
        if (cnt == 0) {
            const HotQuadMultiLeaf &ql = hotQuadMultiLeaves[idx];
            first = ql.firstQuad;
            cnt = ql.numQuads;
        }
        for (int i = 0; i < cnt; ++i) {
            const HotQuad &q = hotQuads[first + i];
            if (auto blpIsect = IntersectBilinearPatch(ray, curTMax, q.p00, q.p10, q.p01,
                                                       q.p11)) {
                curTMax = blpIsect->t;
                hit.owner = this;
                hit.t = blpIsect->t;
                hit.kind = MBVH8_HIT_BLP;
                hit.instDepth = 0;
                hit.u.blp.u = blpIsect->uv.x;
                hit.u.blp.v = blpIsect->uv.y;
                hit.u.blp.t = blpIsect->t;
                hit.u.blp.quadIdx = first + i;
                hitAny = true;
            }
        }
    } else if (tag == MBVH8_INSTANCE_LEAF) {
        int cnt = packedType >> 4;
        int first = idx;
        if (cnt == 0) {
            const HotInstanceMultiLeaf &il = hotInstanceMultiLeaves[idx];
            first = il.firstInstance;
            cnt = il.numInstances;
        }
        for (int i = 0; i < cnt; ++i) {
            const HotInstance &inst = hotInstances[first + i];
            float tMaxObj = curTMax;
            Ray objRay = TransformHotInstanceRay(inst, ray, tMaxObj);
            if (tMaxObj <= 0.f)
                continue;
            MBVH8RawHit subHit;
            subHit.kind = MBVH8_HIT_NONE;
            bool blasHit =
                inst.blas->rootIsLeafOnly
                    ? inst.blas->intersectMBVH8LeafOnlyRoot(objRay, tMaxObj, subHit,
                                                            genericSi)
                    : inst.blas->intersectMBVH8Raw(objRay, tMaxObj, subHit, genericSi);
            if (blasHit) {
                if (subHit.instDepth == 0) {
                    subHit.hitRayO[0] = objRay.o.x;
                    subHit.hitRayO[1] = objRay.o.y;
                    subHit.hitRayO[2] = objRay.o.z;
                    subHit.hitRayD[0] = objRay.d.x;
                    subHit.hitRayD[1] = objRay.d.y;
                    subHit.hitRayD[2] = objRay.d.z;
                }
                if (subHit.instDepth < MBVH8RawHit::kMaxInstDepth) [[likely]] {
                    subHit.instChain[subHit.instDepth++] = &inst;
                } else {
                    *genericSi = materializeMBVH8Hit(objRay, subHit, *genericSi);
                    TransformHotInstanceSI(inst, (*genericSi)->intr);
                    subHit.owner = this;
                    subHit.kind = MBVH8_HIT_GENERIC;
                    subHit.instDepth = 0;
                }
                hit = subHit;
                curTMax = subHit.t;
                hitAny = true;
            }
        }
    } else if (tag == MBVH8_GENERIC_LEAF) {
        const GenericLeaf &gl = genericLeaves[idx];
        for (int i = 0; i < gl.numPrims; ++i) {
            int pi = genericPrimIndices[gl.firstPrim + i];
            pstd::optional<ShapeIntersection> primSi =
                primitives[pi].Intersect(ray, curTMax);
            if (primSi) {
                *genericSi = primSi;
                curTMax = primSi->tHit;
                hit.owner = this;
                hit.t = primSi->tHit;
                hit.kind = MBVH8_HIT_GENERIC;
                hit.instDepth = 0;
                hitAny = true;
            }
        }
    }
    return hitAny;
}

// Stackless closest-hit fast path when wide root contains only leaf children
// (preserves exact conservative quantized slab bounds & closest-first tie order)
PBRT_MBVH8_TARGET [[gnu::noinline]] bool BVHAggregate::intersectMBVH8LeafOnlyRoot(
    const Ray &ray, Float tMax, MBVH8RawHit &hit,
    pstd::optional<ShapeIntersection> *genericSi) const {
    const MBVH8Node *node = &mbvhNodes[0];
    const char *nb = reinterpret_cast<const char *>(node);

    Vector3f invDir(1.f / ray.d.x, 1.f / ray.d.y, 1.f / ray.d.z);
    int dirIsNeg[3] = {int(invDir.x < 0), int(invDir.y < 0), int(invDir.z < 0)};

    constexpr ptrdiff_t kQMinOff = ptrdiff_t(offsetof(MBVH8Node, qMin));
    constexpr ptrdiff_t kQMaxOff = ptrdiff_t(offsetof(MBVH8Node, qMax));
    const ptrdiff_t nxOff = dirIsNeg[0] ? (kQMaxOff + 0) : (kQMinOff + 0);
    const ptrdiff_t fxOff = dirIsNeg[0] ? (kQMinOff + 0) : (kQMaxOff + 0);
    const ptrdiff_t nyOff = dirIsNeg[1] ? (kQMaxOff + 8) : (kQMinOff + 8);
    const ptrdiff_t fyOff = dirIsNeg[1] ? (kQMinOff + 8) : (kQMaxOff + 8);
    const ptrdiff_t nzOff = dirIsNeg[2] ? (kQMaxOff + 16) : (kQMinOff + 16);
    const ptrdiff_t fzOff = dirIsNeg[2] ? (kQMinOff + 16) : (kQMaxOff + 16);

    const __m256 vZero = _mm256_setzero_ps();
    const __m256 vPad = _mm256_set1_ps(1.f + 2.f * gamma(3));
    float curTMax = tMax;
    __m256 tMinV;
    uint32_t hitMask;
#ifndef PBRT_CONSERVATIVE_FP
    const bool useFastQuantSlab = std::abs(invDir.x) < 1e18f &&
                                  std::abs(invDir.y) < 1e18f &&
                                  std::abs(invDir.z) < 1e18f;
    if (useFastQuantSlab) [[likely]] {
        __m128 vRayO128 = _mm_setr_ps(ray.o.x, ray.o.y, ray.o.z, 0.f);
        __m128 vInv128 = _mm_setr_ps(invDir.x, invDir.y, invDir.z, 0.f);
        __m128 vInvScl128 = _mm_setr_ps(0.f, invDir.x, invDir.y, invDir.z);
        __m128 vO = _mm_load_ps(node->origin);
        __m128 vS = _mm_loadu_ps(&node->origin[2]);
        __m128 vTOrg = _mm_mul_ps(_mm_sub_ps(vO, vRayO128), vInv128);
        __m128 vTScl = _mm_mul_ps(vS, vInvScl128);

        __m256 vTOrgX = _mm256_broadcastss_ps(vTOrg);
        __m256 vTSclX = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(1, 1, 1, 1)));
        __m256 t0x = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)), vTSclX, vTOrgX);
        __m256 t1x = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)), vTSclX, vTOrgX);
        tMinV = _mm256_max_ps(t0x, vZero);
        __m256 tMaxV = t1x;

        __m256 vTOrgY = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(1, 1, 1, 1)));
        __m256 vTSclY = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(2, 2, 2, 2)));
        __m256 t0y = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)), vTSclY, vTOrgY);
        __m256 t1y = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)), vTSclY, vTOrgY);
        tMinV = _mm256_max_ps(t0y, tMinV);
        tMaxV = _mm256_min_ps(t1y, tMaxV);

        __m256 vTOrgZ = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(2, 2, 2, 2)));
        __m256 vTSclZ = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(3, 3, 3, 3)));
        __m256 t0z = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)), vTSclZ, vTOrgZ);
        __m256 t1z = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)), vTSclZ, vTOrgZ);
        tMinV = _mm256_max_ps(t0z, tMinV);
        tMaxV = _mm256_min_ps(t1z, tMaxV);

        __m256 vCurTMax = _mm256_set1_ps(curTMax);
        tMaxV = _mm256_min_ps(vCurTMax, _mm256_mul_ps(tMaxV, vPad));
        hitMask =
            uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ))) &
            uint32_t(node->validMask);
    } else {
        const ptrdiff_t nearOff[3] = {nxOff, nyOff, nzOff};
        const ptrdiff_t farOff[3] = {fxOff, fyOff, fzOff};
        alignas(32) float slowTMins[8];
        hitMask = EvalMBVH8NodeSlow(node, ray, invDir, nearOff, farOff, curTMax,
                                    slowTMins);
        tMinV = _mm256_load_ps(slowTMins);
    }
#else
    __m256 vOrgX = _mm256_set1_ps(ray.o.x);
    __m256 vOrgY = _mm256_set1_ps(ray.o.y);
    __m256 vOrgZ = _mm256_set1_ps(ray.o.z);
    __m256 vInvX = _mm256_set1_ps(invDir.x);
    __m256 vInvY = _mm256_set1_ps(invDir.y);
    __m256 vInvZ = _mm256_set1_ps(invDir.z);
    __m256 vInf = _mm256_set1_ps(Infinity);
    __m256 vOrigX = _mm256_set1_ps(node->origin[0]);
    __m256 vSclX = _mm256_set1_ps(node->scale[0]);
    __m256 vOrigY = _mm256_set1_ps(node->origin[1]);
    __m256 vSclY = _mm256_set1_ps(node->scale[1]);
    __m256 vOrigZ = _mm256_set1_ps(node->origin[2]);
    __m256 vSclZ = _mm256_set1_ps(node->scale[2]);
    __m256 t0x = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_add_ps(vOrigX,
                          _mm256_mul_ps(
                              LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)),
                              vSclX)),
            vOrgX),
        vInvX);
    __m256 t1x = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_sub_ps(
                _mm256_add_ps(vOrigX,
                              _mm256_mul_ps(
                                  LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)),
                                  vSclX)),
                vOrgX),
            vInvX),
        vPad);
    __m256 t0y = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_add_ps(vOrigY,
                          _mm256_mul_ps(
                              LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)),
                              vSclY)),
            vOrgY),
        vInvY);
    __m256 t1y = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_sub_ps(
                _mm256_add_ps(vOrigY,
                              _mm256_mul_ps(
                                  LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)),
                                  vSclY)),
                vOrgY),
            vInvY),
        vPad);
    __m256 t0z = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_add_ps(vOrigZ,
                          _mm256_mul_ps(
                              LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)),
                              vSclZ)),
            vOrgZ),
        vInvZ);
    __m256 t1z = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_sub_ps(
                _mm256_add_ps(vOrigZ,
                              _mm256_mul_ps(
                                  LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)),
                                  vSclZ)),
                vOrgZ),
            vInvZ),
        vPad);
    tMinV = _mm256_max_ps(t0z, _mm256_max_ps(t0y, _mm256_max_ps(t0x, vZero)));
    __m256 tMaxV = _mm256_min_ps(t1z, _mm256_min_ps(t1y, _mm256_min_ps(t1x, vInf)));
    __m256 vCurTMax = _mm256_set1_ps(curTMax);
    __m256 hitV = _mm256_and_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ),
                                _mm256_cmp_ps(tMinV, vCurTMax, _CMP_LT_OQ));
    hitMask = uint32_t(_mm256_movemask_ps(hitV)) & uint32_t(node->validMask);
#endif

    bvhNodesVisited += 1;
    if (!hitMask)
        return false;

    RayTriPrecomp triPrecomp;
    if (hasTri8)
        triPrecomp = MakeRayTriPrecomp(ray);

    struct LeafTester {
        const BVHAggregate *self;
        const MBVH8Node *node;
        const Ray &ray;
        const RayTriPrecomp &triPrecomp;
        __m256 vZero;
        float &curTMax;
        MBVH8RawHit &hit;
        pstd::optional<ShapeIntersection> *genericSi;

        PBRT_MBVH8_TARGET [[gnu::always_inline]] void operator()(int lane) const {
            int32_t cIdx = node->child[lane];
            uint8_t cType = node->childType[lane];
            uint8_t tag = cType & 0x0Fu;
            if (tag == MBVH8_TRI8_SINGLE || tag == MBVH8_TRI8_ALPHA) {
                int cnt = cType >> 4;
                const Tri8Verts &blk = (tag == MBVH8_TRI8_SINGLE)
                                           ? self->tri8Verts[cIdx]
                                           : self->tri8AlphaVerts[cIdx];
                uint32_t validMask = (1u << cnt) - 1u;
                __m256 e0, e1, e2;
                ComputeTri8Edges(blk, triPrecomp, e0, e1, e2);
                __m256 minE = _mm256_min_ps(e0, _mm256_min_ps(e1, e2));
                __m256 maxE = _mm256_max_ps(e0, _mm256_max_ps(e1, e2));
                __m256 candV = _mm256_or_ps(_mm256_cmp_ps(minE, vZero, _CMP_GE_OQ),
                                            _mm256_cmp_ps(maxE, vZero, _CMP_LE_OQ));
                uint32_t candMask = uint32_t(_mm256_movemask_ps(candV)) & validMask;
                if (candMask) [[unlikely]] {
                    TriangleIntersection ti;
                    if (tag == MBVH8_TRI8_SINGLE) {
                        int hitLane = -1;
                        if (IntersectTri8ClosestHitTail(blk, candMask, e0, e1, e2, ray,
                                                        triPrecomp, curTMax, ti, hitLane)) {
                            hit.owner = self;
                            hit.t = curTMax;
                            hit.kind = MBVH8_HIT_TRI;
                            hit.instDepth = 0;
                            hit.u.tri.b0 = ti.b0;
                            hit.u.tri.b1 = ti.b1;
                            hit.u.tri.b2 = ti.b2;
                            hit.u.tri.t = ti.t;
                            hit.u.tri.blockIdx = cIdx;
                            hit.u.tri.lane = hitLane;
                        }
                    } else {
                        int alphaLane = -1;
                        if (IntersectTri8AlphaClosestHitTail(
                                blk, self->tri8AlphaMeta[cIdx], candMask, e0, e1, e2, ray,
                                triPrecomp, curTMax, ti, alphaLane)) {
                            hit.owner = self;
                            hit.t = curTMax;
                            hit.kind = MBVH8_HIT_TRI_ALPHA;
                            hit.instDepth = 0;
                            hit.u.tri.b0 = ti.b0;
                            hit.u.tri.b1 = ti.b1;
                            hit.u.tri.b2 = ti.b2;
                            hit.u.tri.t = ti.t;
                            hit.u.tri.blockIdx = cIdx;
                            hit.u.tri.lane = alphaLane;
                        }
                    }
                }
            } else {
                self->intersectExtendedLeafMBVH8(cIdx, cType, ray, curTMax, triPrecomp,
                                                 hit, genericSi);
            }
        }
    };
    const LeafTester testLeaf{this, node, ray, triPrecomp, vZero, curTMax, hit, genericSi};

    int i0 = __builtin_ctz(hitMask);
    hitMask &= hitMask - 1;
    if (!hitMask) {
        testLeaf(i0);
        return hit.kind != MBVH8_HIT_NONE;
    }

    alignas(32) float tMins[8];
    _mm256_store_ps(tMins, tMinV);

    int i1 = __builtin_ctz(hitMask);
    hitMask &= hitMask - 1;
    if (!hitMask) {
        if (tMins[i0] <= tMins[i1]) {
            testLeaf(i0);
            if (tMins[i1] < curTMax)
                testLeaf(i1);
        } else {
            testLeaf(i1);
            if (tMins[i0] < curTMax)
                testLeaf(i0);
        }
        return hit.kind != MBVH8_HIT_NONE;
    }

    struct Cand {
        int lane;
        float tMin;
    };
    Cand cands[8];
    int nCand = 0;
    cands[nCand++] = {i0, tMins[i0]};
    cands[nCand++] = {i1, tMins[i1]};
    while (hitMask) {
        int lane = __builtin_ctz(hitMask);
        hitMask &= hitMask - 1;
        cands[nCand++] = {lane, tMins[lane]};
    }
    for (int a = 1; a < nCand; ++a) {
        Cand key = cands[a];
        int b = a - 1;
        while (b >= 0 && cands[b].tMin < key.tMin) {
            cands[b + 1] = cands[b];
            --b;
        }
        cands[b + 1] = key;
    }
    testLeaf(cands[nCand - 1].lane);
    for (int k = nCand - 2; k >= 0; --k) {
        if (cands[k].tMin < curTMax)
            testLeaf(cands[k].lane);
    }
    return hit.kind != MBVH8_HIT_NONE;
}

// Compact raw closest-hit traversal loop (zero ShapeIntersection, shared Tri8/Alpha edges,
// outlined uncommon leaves & post-hit materialization)
PBRT_MBVH8_TARGET [[gnu::noinline]] bool BVHAggregate::intersectMBVH8Raw(
    const Ray &ray, Float tMax, MBVH8RawHit &hit,
    pstd::optional<ShapeIntersection> *genericSi) const {
    static_assert(offsetof(MBVH8Node, origin) == 0 && offsetof(MBVH8Node, scale) == 12,
                  "MBVH8Node origin/scale layout required for 128-bit SSE load");

    Vector3f invDir(1.f / ray.d.x, 1.f / ray.d.y, 1.f / ray.d.z);
    int dirIsNeg[3] = {int(invDir.x < 0), int(invDir.y < 0), int(invDir.z < 0)};

    constexpr ptrdiff_t kQMinOff = ptrdiff_t(offsetof(MBVH8Node, qMin));
    constexpr ptrdiff_t kQMaxOff = ptrdiff_t(offsetof(MBVH8Node, qMax));
    const ptrdiff_t nxOff = dirIsNeg[0] ? (kQMaxOff + 0) : (kQMinOff + 0);
    const ptrdiff_t fxOff = dirIsNeg[0] ? (kQMinOff + 0) : (kQMaxOff + 0);
    const ptrdiff_t nyOff = dirIsNeg[1] ? (kQMaxOff + 8) : (kQMinOff + 8);
    const ptrdiff_t fyOff = dirIsNeg[1] ? (kQMinOff + 8) : (kQMaxOff + 8);
    const ptrdiff_t nzOff = dirIsNeg[2] ? (kQMaxOff + 16) : (kQMinOff + 16);
    const ptrdiff_t fzOff = dirIsNeg[2] ? (kQMinOff + 16) : (kQMaxOff + 16);

    const __m256 vZero = _mm256_setzero_ps();
    const __m256 vPad = _mm256_set1_ps(1.f + 2.f * gamma(3));
#ifndef PBRT_CONSERVATIVE_FP
    const __m128 vRayO128 = _mm_setr_ps(ray.o.x, ray.o.y, ray.o.z, 0.f);
    const __m128 vInv128 = _mm_setr_ps(invDir.x, invDir.y, invDir.z, 0.f);
    const __m128 vInvScl128 = _mm_setr_ps(0.f, invDir.x, invDir.y, invDir.z);
    const bool useFastQuantSlab = std::abs(invDir.x) < 1e18f &&
                                  std::abs(invDir.y) < 1e18f &&
                                  std::abs(invDir.z) < 1e18f;
#else
    const __m256 vOrgX = _mm256_set1_ps(ray.o.x);
    const __m256 vOrgY = _mm256_set1_ps(ray.o.y);
    const __m256 vOrgZ = _mm256_set1_ps(ray.o.z);
    const __m256 vInvX = _mm256_set1_ps(invDir.x);
    const __m256 vInvY = _mm256_set1_ps(invDir.y);
    const __m256 vInvZ = _mm256_set1_ps(invDir.z);
    const __m256 vInf = _mm256_set1_ps(Infinity);
#endif

    RayTriPrecomp triPrecomp;
    if (hasTri8)
        triPrecomp = MakeRayTriPrecomp(ray);

#ifndef PBRT_CONSERVATIVE_FP
    float rayLen = 0.f, invRayLen = 0.f;
    Vector3f rayEz;
    if (hasHotCurves) {
        rayLen = Length(ray.d);
        invRayLen = 1.f / rayLen;
        rayEz = ray.d * invRayLen;
    }
#endif

    struct StackItem {
        int32_t index;
        uint8_t type;
        float tMin;
    };
    bvh::TraversalStack<StackItem> stack;
    int sp = 0;

    float curTMax = tMax;
    int nodesVisited = 0;

    int32_t curIdx = 0;
    uint8_t curType = MakeChildType(MBVH8_INTERIOR, 0);

    while (true) {
        uint8_t curTag = curType & 0x0Fu;
        if (curTag == MBVH8_INTERIOR) {
            ++nodesVisited;
            const MBVH8Node *node = &mbvhNodes[curIdx];
            const char *nb = reinterpret_cast<const char *>(node);

            __m256 tMinV;
            uint32_t hitMask;
#ifndef PBRT_CONSERVATIVE_FP
            if (useFastQuantSlab) [[likely]] {
                __m128 vO = _mm_load_ps(node->origin);
                __m128 vS = _mm_loadu_ps(&node->origin[2]);
                __m128 vTOrg = _mm_mul_ps(_mm_sub_ps(vO, vRayO128), vInv128);
                __m128 vTScl = _mm_mul_ps(vS, vInvScl128);

                __m256 vTOrgX = _mm256_broadcastss_ps(vTOrg);
                __m256 vTSclX = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(1, 1, 1, 1)));
                __m256 t0x = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)), vTSclX,
                    vTOrgX);
                __m256 t1x = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)), vTSclX,
                    vTOrgX);
                tMinV = _mm256_max_ps(t0x, vZero);
                __m256 tMaxV = t1x;

                __m256 vTOrgY = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(1, 1, 1, 1)));
                __m256 vTSclY = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(2, 2, 2, 2)));
                __m256 t0y = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)), vTSclY,
                    vTOrgY);
                __m256 t1y = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)), vTSclY,
                    vTOrgY);
                tMinV = _mm256_max_ps(t0y, tMinV);
                tMaxV = _mm256_min_ps(t1y, tMaxV);

                __m256 vTOrgZ = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(2, 2, 2, 2)));
                __m256 vTSclZ = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(3, 3, 3, 3)));
                __m256 t0z = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)), vTSclZ,
                    vTOrgZ);
                __m256 t1z = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)), vTSclZ,
                    vTOrgZ);
                tMinV = _mm256_max_ps(t0z, tMinV);
                tMaxV = _mm256_min_ps(t1z, tMaxV);

                __m256 vCurTMax = _mm256_set1_ps(curTMax);
                tMaxV = _mm256_min_ps(vCurTMax, _mm256_mul_ps(tMaxV, vPad));
                hitMask =
                    uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ))) &
                    uint32_t(node->validMask);
            } else {
                const ptrdiff_t nearOff[3] = {nxOff, nyOff, nzOff};
                const ptrdiff_t farOff[3] = {fxOff, fyOff, fzOff};
                alignas(32) float slowTMins[8];
                hitMask = EvalMBVH8NodeSlow(node, ray, invDir, nearOff, farOff, curTMax,
                                            slowTMins);
                tMinV = _mm256_load_ps(slowTMins);
            }
#else
            __m256 vOrigX = _mm256_set1_ps(node->origin[0]);
            __m256 vSclX = _mm256_set1_ps(node->scale[0]);
            __m256 vOrigY = _mm256_set1_ps(node->origin[1]);
            __m256 vSclY = _mm256_set1_ps(node->scale[1]);
            __m256 vOrigZ = _mm256_set1_ps(node->origin[2]);
            __m256 vSclZ = _mm256_set1_ps(node->scale[2]);
            __m256 t0x = _mm256_mul_ps(
                _mm256_sub_ps(
                    _mm256_add_ps(
                        vOrigX,
                        _mm256_mul_ps(
                            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)), vSclX)),
                    vOrgX),
                vInvX);
            __m256 t1x = _mm256_mul_ps(
                _mm256_mul_ps(
                    _mm256_sub_ps(
                        _mm256_add_ps(
                            vOrigX,
                            _mm256_mul_ps(
                                LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)),
                                vSclX)),
                        vOrgX),
                    vInvX),
                vPad);
            __m256 t0y = _mm256_mul_ps(
                _mm256_sub_ps(
                    _mm256_add_ps(
                        vOrigY,
                        _mm256_mul_ps(
                            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)), vSclY)),
                    vOrgY),
                vInvY);
            __m256 t1y = _mm256_mul_ps(
                _mm256_mul_ps(
                    _mm256_sub_ps(
                        _mm256_add_ps(
                            vOrigY,
                            _mm256_mul_ps(
                                LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)),
                                vSclY)),
                        vOrgY),
                    vInvY),
                vPad);
            __m256 t0z = _mm256_mul_ps(
                _mm256_sub_ps(
                    _mm256_add_ps(
                        vOrigZ,
                        _mm256_mul_ps(
                            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)), vSclZ)),
                    vOrgZ),
                vInvZ);
            __m256 t1z = _mm256_mul_ps(
                _mm256_mul_ps(
                    _mm256_sub_ps(
                        _mm256_add_ps(
                            vOrigZ,
                            _mm256_mul_ps(
                                LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)),
                                vSclZ)),
                        vOrgZ),
                    vInvZ),
                vPad);
            tMinV = _mm256_max_ps(t0z, _mm256_max_ps(t0y, _mm256_max_ps(t0x, vZero)));
            __m256 tMaxV =
                _mm256_min_ps(t1z, _mm256_min_ps(t1y, _mm256_min_ps(t1x, vInf)));
            __m256 vCurTMax = _mm256_set1_ps(curTMax);
            __m256 hitV = _mm256_and_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ),
                                        _mm256_cmp_ps(tMinV, vCurTMax, _CMP_LT_OQ));
            hitMask = uint32_t(_mm256_movemask_ps(hitV)) & uint32_t(node->validMask);
#endif

            if (hitMask) {
                int i0 = __builtin_ctz(hitMask);
                hitMask &= hitMask - 1;
                if (!hitMask) {
                    curIdx = node->child[i0];
                    curType = node->childType[i0];
                    continue;
                }
                stack.ReserveChildren(sp);
                alignas(32) float tMins[8];
                _mm256_store_ps(tMins, tMinV);

                int i1 = __builtin_ctz(hitMask);
                hitMask &= hitMask - 1;
                if (!hitMask) {
                    if (tMins[i0] <= tMins[i1]) {
                        curIdx = node->child[i0];
                        curType = node->childType[i0];
                        prefetchChildMBVH8(curIdx, curType);
                        stack[sp++] = {node->child[i1], node->childType[i1], tMins[i1]};
                    } else {
                        curIdx = node->child[i1];
                        curType = node->childType[i1];
                        prefetchChildMBVH8(curIdx, curType);
                        stack[sp++] = {node->child[i0], node->childType[i0], tMins[i0]};
                    }
                    continue;
                }

                int baseSp = sp;
                stack[sp++] = {node->child[i0], node->childType[i0], tMins[i0]};
                stack[sp++] = {node->child[i1], node->childType[i1], tMins[i1]};
                while (hitMask) {
                    int lane = __builtin_ctz(hitMask);
                    hitMask &= hitMask - 1;
                    stack[sp++] = {node->child[lane], node->childType[lane], tMins[lane]};
                }
                for (int a = baseSp + 1; a < sp; ++a) {
                    StackItem key = stack[a];
                    int b = a - 1;
                    while (b >= baseSp && stack[b].tMin < key.tMin) {
                        stack[b + 1] = stack[b];
                        --b;
                    }
                    stack[b + 1] = key;
                }
                StackItem top = stack[--sp];
                curIdx = top.index;
                curType = top.type;
                prefetchChildMBVH8(curIdx, curType);
                continue;
            }
        } else {
            // Prefetch top of stack while intersecting leaf
            if (sp > 0)
                prefetchChildMBVH8(stack[sp - 1].index, stack[sp - 1].type);

            if (curTag == MBVH8_TRI8_SINGLE || curTag == MBVH8_TRI8_ALPHA) {
                int cnt = curType >> 4;
                const Tri8Verts &blk = (curTag == MBVH8_TRI8_SINGLE)
                                           ? tri8Verts[curIdx]
                                           : tri8AlphaVerts[curIdx];
                uint32_t validMask = (1u << cnt) - 1u;
                __m256 e0, e1, e2;
                ComputeTri8Edges(blk, triPrecomp, e0, e1, e2);
                __m256 minE = _mm256_min_ps(e0, _mm256_min_ps(e1, e2));
                __m256 maxE = _mm256_max_ps(e0, _mm256_max_ps(e1, e2));
                __m256 candV = _mm256_or_ps(_mm256_cmp_ps(minE, vZero, _CMP_GE_OQ),
                                            _mm256_cmp_ps(maxE, vZero, _CMP_LE_OQ));
                uint32_t candMask = uint32_t(_mm256_movemask_ps(candV)) & validMask;
                if (candMask) [[unlikely]] {
                    TriangleIntersection ti;
                    if (curTag == MBVH8_TRI8_SINGLE) {
                        int lane = -1;
                        if (IntersectTri8ClosestHitTail(blk, candMask, e0, e1, e2, ray,
                                                        triPrecomp, curTMax, ti, lane)) {
                            hit.owner = this;
                            hit.t = curTMax;
                            hit.kind = MBVH8_HIT_TRI;
                            hit.instDepth = 0;
                            hit.u.tri.b0 = ti.b0;
                            hit.u.tri.b1 = ti.b1;
                            hit.u.tri.b2 = ti.b2;
                            hit.u.tri.t = ti.t;
                            hit.u.tri.blockIdx = curIdx;
                            hit.u.tri.lane = lane;
                        }
                    } else {
                        int alphaLane = -1;
                        if (IntersectTri8AlphaClosestHitTail(blk, tri8AlphaMeta[curIdx],
                                                             candMask, e0, e1, e2, ray,
                                                             triPrecomp, curTMax, ti,
                                                             alphaLane)) {
                            hit.owner = this;
                            hit.t = curTMax;
                            hit.kind = MBVH8_HIT_TRI_ALPHA;
                            hit.instDepth = 0;
                            hit.u.tri.b0 = ti.b0;
                            hit.u.tri.b1 = ti.b1;
                            hit.u.tri.b2 = ti.b2;
                            hit.u.tri.t = ti.t;
                            hit.u.tri.blockIdx = curIdx;
                            hit.u.tri.lane = alphaLane;
                        }
                    }
                }
            }
#ifndef PBRT_CONSERVATIVE_FP
            else if (curTag == MBVH8_CURVE_LEAF) {
                int cnt = curType >> 4;
                int first = curIdx;
                if (cnt == 0) {
                    const HotCurveMultiLeaf &cl = hotCurveMultiLeaves[curIdx];
                    first = cl.firstCurve;
                    cnt = cl.numCurves;
                }
                HotCurveHit ch;
                for (int i = 0; i < cnt; ++i) {
                    if (IntersectHotCurve(hotCurves[first + i], ray, rayLen, invRayLen,
                                          rayEz, curTMax, &ch)) {
                        StoreHotCurveRawHit(hit, this, first + i, curTMax, ch);
                    }
                }
            }
#endif
            else {
                intersectExtendedLeafMBVH8(curIdx, curType, ray, curTMax, triPrecomp,
                                           hit, genericSi);
            }
        }

        // Pop next unpruned node from stack
        bool found = false;
        while (sp > 0) {
            StackItem next = stack[--sp];
            if (next.tMin < curTMax) {
                curIdx = next.index;
                curType = next.type;
                found = true;
                break;
            }
        }
        if (!found)
            break;
    }

    bvhNodesVisited += nodesVisited;
    return hit.kind != MBVH8_HIT_NONE;
}

PBRT_MBVH8_TARGET pstd::optional<ShapeIntersection> BVHAggregate::intersectMBVH8(
    const Ray &ray, Float tMax) const {
    if (mbvhNodes.empty())
        return {};
    MBVH8RawHit hit;
    hit.kind = MBVH8_HIT_NONE;
    pstd::optional<ShapeIntersection> genericSi;
    bool anyHit = rootIsLeafOnly
                      ? intersectMBVH8LeafOnlyRoot(ray, tMax, hit, &genericSi)
                      : intersectMBVH8Raw(ray, tMax, hit, &genericSi);
    if (!anyHit)
        return {};
    return materializeMBVH8Hit(ray, hit, genericSi);
}

// Stackless any-hit fast path when wide root contains only leaf children
PBRT_MBVH8_TARGET [[gnu::noinline]] bool BVHAggregate::intersectPMBVH8LeafOnlyRoot(
    const Ray &ray, Float tMax) const {
    const MBVH8Node *node = &mbvhNodes[0];
    const char *nb = reinterpret_cast<const char *>(node);

    Vector3f invDir(1.f / ray.d.x, 1.f / ray.d.y, 1.f / ray.d.z);
    int dirIsNeg[3] = {int(invDir.x < 0), int(invDir.y < 0), int(invDir.z < 0)};

    constexpr ptrdiff_t kQMinOff = ptrdiff_t(offsetof(MBVH8Node, qMin));
    constexpr ptrdiff_t kQMaxOff = ptrdiff_t(offsetof(MBVH8Node, qMax));
    const ptrdiff_t nxOff = dirIsNeg[0] ? (kQMaxOff + 0) : (kQMinOff + 0);
    const ptrdiff_t fxOff = dirIsNeg[0] ? (kQMinOff + 0) : (kQMaxOff + 0);
    const ptrdiff_t nyOff = dirIsNeg[1] ? (kQMaxOff + 8) : (kQMinOff + 8);
    const ptrdiff_t fyOff = dirIsNeg[1] ? (kQMinOff + 8) : (kQMaxOff + 8);
    const ptrdiff_t nzOff = dirIsNeg[2] ? (kQMaxOff + 16) : (kQMinOff + 16);
    const ptrdiff_t fzOff = dirIsNeg[2] ? (kQMinOff + 16) : (kQMaxOff + 16);

    const __m256 vZero = _mm256_setzero_ps();
    const __m256 vPad = _mm256_set1_ps(1.f + 2.f * gamma(3));
    const __m256 vRayTMax = _mm256_set1_ps(tMax);
    uint32_t hitMask;
#ifndef PBRT_CONSERVATIVE_FP
    const bool useFastQuantSlab = std::abs(invDir.x) < 1e18f &&
                                  std::abs(invDir.y) < 1e18f &&
                                  std::abs(invDir.z) < 1e18f;
    if (useFastQuantSlab) [[likely]] {
        __m128 vRayO128 = _mm_setr_ps(ray.o.x, ray.o.y, ray.o.z, 0.f);
        __m128 vInv128 = _mm_setr_ps(invDir.x, invDir.y, invDir.z, 0.f);
        __m128 vInvScl128 = _mm_setr_ps(0.f, invDir.x, invDir.y, invDir.z);
        __m128 vO = _mm_load_ps(node->origin);
        __m128 vS = _mm_loadu_ps(&node->origin[2]);
        __m128 vTOrg = _mm_mul_ps(_mm_sub_ps(vO, vRayO128), vInv128);
        __m128 vTScl = _mm_mul_ps(vS, vInvScl128);

        __m256 vTOrgX = _mm256_broadcastss_ps(vTOrg);
        __m256 vTSclX = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(1, 1, 1, 1)));
        __m256 t0x = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)), vTSclX, vTOrgX);
        __m256 t1x = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)), vTSclX, vTOrgX);
        __m256 tMinV = _mm256_max_ps(t0x, vZero);
        __m256 tMaxV = t1x;

        __m256 vTOrgY = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(1, 1, 1, 1)));
        __m256 vTSclY = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(2, 2, 2, 2)));
        __m256 t0y = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)), vTSclY, vTOrgY);
        __m256 t1y = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)), vTSclY, vTOrgY);
        tMinV = _mm256_max_ps(t0y, tMinV);
        tMaxV = _mm256_min_ps(t1y, tMaxV);

        __m256 vTOrgZ = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(2, 2, 2, 2)));
        __m256 vTSclZ = _mm256_broadcastss_ps(
            _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(3, 3, 3, 3)));
        __m256 t0z = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)), vTSclZ, vTOrgZ);
        __m256 t1z = _mm256_fmadd_ps(
            LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)), vTSclZ, vTOrgZ);
        tMinV = _mm256_max_ps(t0z, tMinV);
        tMaxV = _mm256_min_ps(t1z, tMaxV);

        tMaxV = _mm256_min_ps(vRayTMax, _mm256_mul_ps(tMaxV, vPad));
        hitMask =
            uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ))) &
            uint32_t(node->validMask);
    } else {
        const ptrdiff_t nearOff[3] = {nxOff, nyOff, nzOff};
        const ptrdiff_t farOff[3] = {fxOff, fyOff, fzOff};
        hitMask = EvalMBVH8NodeSlow(node, ray, invDir, nearOff, farOff, tMax, nullptr);
    }
#else
    __m256 vOrgX = _mm256_set1_ps(ray.o.x);
    __m256 vOrgY = _mm256_set1_ps(ray.o.y);
    __m256 vOrgZ = _mm256_set1_ps(ray.o.z);
    __m256 vInvX = _mm256_set1_ps(invDir.x);
    __m256 vInvY = _mm256_set1_ps(invDir.y);
    __m256 vInvZ = _mm256_set1_ps(invDir.z);
    __m256 vInf = _mm256_set1_ps(Infinity);
    __m256 vOrigX = _mm256_set1_ps(node->origin[0]);
    __m256 vSclX = _mm256_set1_ps(node->scale[0]);
    __m256 vOrigY = _mm256_set1_ps(node->origin[1]);
    __m256 vSclY = _mm256_set1_ps(node->scale[1]);
    __m256 vOrigZ = _mm256_set1_ps(node->origin[2]);
    __m256 vSclZ = _mm256_set1_ps(node->scale[2]);
    __m256 t0x = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_add_ps(vOrigX,
                          _mm256_mul_ps(
                              LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)),
                              vSclX)),
            vOrgX),
        vInvX);
    __m256 t1x = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_sub_ps(
                _mm256_add_ps(vOrigX,
                              _mm256_mul_ps(
                                  LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)),
                                  vSclX)),
                vOrgX),
            vInvX),
        vPad);
    __m256 t0y = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_add_ps(vOrigY,
                          _mm256_mul_ps(
                              LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)),
                              vSclY)),
            vOrgY),
        vInvY);
    __m256 t1y = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_sub_ps(
                _mm256_add_ps(vOrigY,
                              _mm256_mul_ps(
                                  LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)),
                                  vSclY)),
                vOrgY),
            vInvY),
        vPad);
    __m256 t0z = _mm256_mul_ps(
        _mm256_sub_ps(
            _mm256_add_ps(vOrigZ,
                          _mm256_mul_ps(
                              LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)),
                              vSclZ)),
            vOrgZ),
        vInvZ);
    __m256 t1z = _mm256_mul_ps(
        _mm256_mul_ps(
            _mm256_sub_ps(
                _mm256_add_ps(vOrigZ,
                              _mm256_mul_ps(
                                  LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)),
                                  vSclZ)),
                vOrgZ),
            vInvZ),
        vPad);
    __m256 tMinV = _mm256_max_ps(t0z, _mm256_max_ps(t0y, _mm256_max_ps(t0x, vZero)));
    __m256 tMaxV = _mm256_min_ps(t1z, _mm256_min_ps(t1y, _mm256_min_ps(t1x, vInf)));
    __m256 hitV = _mm256_and_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ),
                                _mm256_cmp_ps(tMinV, vRayTMax, _CMP_LT_OQ));
    hitMask = uint32_t(_mm256_movemask_ps(hitV)) & uint32_t(node->validMask);
#endif

    bvhNodesVisited += 1;
    if (!hitMask)
        return false;

    RayTriPrecomp triPrecomp;
    if (hasTri8)
        triPrecomp = MakeRayTriPrecomp(ray);

    float rayLen = 0.f, invRayLen = 0.f;
    Vector3f rayEz;
#ifndef PBRT_CONSERVATIVE_FP
    if (hasHotCurves) {
        rayLen = Length(ray.d);
        invRayLen = 1.f / rayLen;
        rayEz = ray.d * invRayLen;
    }
#endif

    while (hitMask) {
        int lane = __builtin_ctz(hitMask);
        hitMask &= hitMask - 1;
        if (testLeafAnyMBVH8(node->child[lane], node->childType[lane], ray, tMax,
                             triPrecomp, rayLen, invRayLen, rayEz))
            return true;
    }
    return false;
}

PBRT_MBVH8_TARGET bool BVHAggregate::intersectPMBVH8(const Ray &ray, Float tMax) const {
    if (mbvhNodes.empty())
        return false;
    if (rootIsLeafOnly)
        return intersectPMBVH8LeafOnlyRoot(ray, tMax);
    Vector3f invDir(1.f / ray.d.x, 1.f / ray.d.y, 1.f / ray.d.z);
    int dirIsNeg[3] = {int(invDir.x < 0), int(invDir.y < 0), int(invDir.z < 0)};

    constexpr ptrdiff_t kQMinOff = ptrdiff_t(offsetof(MBVH8Node, qMin));
    constexpr ptrdiff_t kQMaxOff = ptrdiff_t(offsetof(MBVH8Node, qMax));
    const ptrdiff_t nxOff = dirIsNeg[0] ? (kQMaxOff + 0) : (kQMinOff + 0);
    const ptrdiff_t fxOff = dirIsNeg[0] ? (kQMinOff + 0) : (kQMaxOff + 0);
    const ptrdiff_t nyOff = dirIsNeg[1] ? (kQMaxOff + 8) : (kQMinOff + 8);
    const ptrdiff_t fyOff = dirIsNeg[1] ? (kQMinOff + 8) : (kQMaxOff + 8);
    const ptrdiff_t nzOff = dirIsNeg[2] ? (kQMaxOff + 16) : (kQMinOff + 16);
    const ptrdiff_t fzOff = dirIsNeg[2] ? (kQMinOff + 16) : (kQMaxOff + 16);

    const __m256 vZero = _mm256_setzero_ps();
    const __m256 vPad = _mm256_set1_ps(1.f + 2.f * gamma(3));
    const __m256 vRayTMax = _mm256_set1_ps(tMax);
#ifndef PBRT_CONSERVATIVE_FP
    const __m128 vRayO128 = _mm_setr_ps(ray.o.x, ray.o.y, ray.o.z, 0.f);
    const __m128 vInv128 = _mm_setr_ps(invDir.x, invDir.y, invDir.z, 0.f);
    const __m128 vInvScl128 = _mm_setr_ps(0.f, invDir.x, invDir.y, invDir.z);
    const bool useFastQuantSlab = std::abs(invDir.x) < 1e18f &&
                                  std::abs(invDir.y) < 1e18f &&
                                  std::abs(invDir.z) < 1e18f;
#else
    const __m256 vOrgX = _mm256_set1_ps(ray.o.x);
    const __m256 vOrgY = _mm256_set1_ps(ray.o.y);
    const __m256 vOrgZ = _mm256_set1_ps(ray.o.z);
    const __m256 vInvX = _mm256_set1_ps(invDir.x);
    const __m256 vInvY = _mm256_set1_ps(invDir.y);
    const __m256 vInvZ = _mm256_set1_ps(invDir.z);
    const __m256 vInf = _mm256_set1_ps(Infinity);
#endif

    RayTriPrecomp triPrecomp;
    if (hasTri8)
        triPrecomp = MakeRayTriPrecomp(ray);

    float rayLen = 0.f, invRayLen = 0.f;
    Vector3f rayEz;
#ifndef PBRT_CONSERVATIVE_FP
    if (hasHotCurves) {
        rayLen = Length(ray.d);
        invRayLen = 1.f / rayLen;
        rayEz = ray.d * invRayLen;
    }
#endif

    struct StackItem {
        int32_t index;
        uint8_t type;
    };
    bvh::TraversalStack<StackItem> stack;
    int sp = 0;
    int nodesVisited = 0;

    int32_t curIdx = 0;
    uint8_t curType = MakeChildType(MBVH8_INTERIOR, 0);

    while (true) {
        if ((curType & 0x0Fu) == MBVH8_INTERIOR) {
            ++nodesVisited;
            const MBVH8Node *node = &mbvhNodes[curIdx];
            const char *nb = reinterpret_cast<const char *>(node);

            uint32_t hitMask;
#ifndef PBRT_CONSERVATIVE_FP
            if (useFastQuantSlab) [[likely]] {
                __m128 vO = _mm_load_ps(node->origin);
                __m128 vS = _mm_loadu_ps(&node->origin[2]);
                __m128 vTOrg = _mm_mul_ps(_mm_sub_ps(vO, vRayO128), vInv128);
                __m128 vTScl = _mm_mul_ps(vS, vInvScl128);

                __m256 vTOrgX = _mm256_broadcastss_ps(vTOrg);
                __m256 vTSclX = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(1, 1, 1, 1)));
                __m256 t0x = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)), vTSclX,
                    vTOrgX);
                __m256 t1x = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)), vTSclX,
                    vTOrgX);
                __m256 tMinV = _mm256_max_ps(t0x, vZero);
                __m256 tMaxV = t1x;

                __m256 vTOrgY = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(1, 1, 1, 1)));
                __m256 vTSclY = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(2, 2, 2, 2)));
                __m256 t0y = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)), vTSclY,
                    vTOrgY);
                __m256 t1y = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)), vTSclY,
                    vTOrgY);
                tMinV = _mm256_max_ps(t0y, tMinV);
                tMaxV = _mm256_min_ps(t1y, tMaxV);

                __m256 vTOrgZ = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTOrg, vTOrg, _MM_SHUFFLE(2, 2, 2, 2)));
                __m256 vTSclZ = _mm256_broadcastss_ps(
                    _mm_shuffle_ps(vTScl, vTScl, _MM_SHUFFLE(3, 3, 3, 3)));
                __m256 t0z = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)), vTSclZ,
                    vTOrgZ);
                __m256 t1z = _mm256_fmadd_ps(
                    LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)), vTSclZ,
                    vTOrgZ);
                tMinV = _mm256_max_ps(t0z, tMinV);
                tMaxV = _mm256_min_ps(t1z, tMaxV);

                tMaxV = _mm256_min_ps(vRayTMax, _mm256_mul_ps(tMaxV, vPad));
                hitMask =
                    uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ))) &
                    uint32_t(node->validMask);
            } else {
                const ptrdiff_t nearOff[3] = {nxOff, nyOff, nzOff};
                const ptrdiff_t farOff[3] = {fxOff, fyOff, fzOff};
                hitMask = EvalMBVH8NodeSlow(node, ray, invDir, nearOff, farOff, tMax,
                                            nullptr);
            }
#else
            __m256 vOrigX = _mm256_set1_ps(node->origin[0]);
            __m256 vSclX = _mm256_set1_ps(node->scale[0]);
            __m256 vOrigY = _mm256_set1_ps(node->origin[1]);
            __m256 vSclY = _mm256_set1_ps(node->scale[1]);
            __m256 vOrigZ = _mm256_set1_ps(node->origin[2]);
            __m256 vSclZ = _mm256_set1_ps(node->scale[2]);
            __m256 t0x = _mm256_mul_ps(
                _mm256_sub_ps(
                    _mm256_add_ps(
                        vOrigX,
                        _mm256_mul_ps(
                            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nxOff)), vSclX)),
                    vOrgX),
                vInvX);
            __m256 t1x = _mm256_mul_ps(
                _mm256_mul_ps(
                    _mm256_sub_ps(
                        _mm256_add_ps(
                            vOrigX,
                            _mm256_mul_ps(
                                LoadQ8(reinterpret_cast<const uint8_t *>(nb + fxOff)),
                                vSclX)),
                        vOrgX),
                    vInvX),
                vPad);
            __m256 t0y = _mm256_mul_ps(
                _mm256_sub_ps(
                    _mm256_add_ps(
                        vOrigY,
                        _mm256_mul_ps(
                            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nyOff)), vSclY)),
                    vOrgY),
                vInvY);
            __m256 t1y = _mm256_mul_ps(
                _mm256_mul_ps(
                    _mm256_sub_ps(
                        _mm256_add_ps(
                            vOrigY,
                            _mm256_mul_ps(
                                LoadQ8(reinterpret_cast<const uint8_t *>(nb + fyOff)),
                                vSclY)),
                        vOrgY),
                    vInvY),
                vPad);
            __m256 t0z = _mm256_mul_ps(
                _mm256_sub_ps(
                    _mm256_add_ps(
                        vOrigZ,
                        _mm256_mul_ps(
                            LoadQ8(reinterpret_cast<const uint8_t *>(nb + nzOff)), vSclZ)),
                    vOrgZ),
                vInvZ);
            __m256 t1z = _mm256_mul_ps(
                _mm256_mul_ps(
                    _mm256_sub_ps(
                        _mm256_add_ps(
                            vOrigZ,
                            _mm256_mul_ps(
                                LoadQ8(reinterpret_cast<const uint8_t *>(nb + fzOff)),
                                vSclZ)),
                        vOrgZ),
                    vInvZ),
                vPad);
            __m256 tMinV =
                _mm256_max_ps(t0z, _mm256_max_ps(t0y, _mm256_max_ps(t0x, vZero)));
            __m256 tMaxV =
                _mm256_min_ps(t1z, _mm256_min_ps(t1y, _mm256_min_ps(t1x, vInf)));
            __m256 hitV = _mm256_and_ps(_mm256_cmp_ps(tMinV, tMaxV, _CMP_LE_OQ),
                                        _mm256_cmp_ps(tMinV, vRayTMax, _CMP_LT_OQ));
            hitMask = uint32_t(_mm256_movemask_ps(hitV)) & uint32_t(node->validMask);
#endif

            if (hitMask) {
                int i0 = __builtin_ctz(hitMask);
                hitMask &= hitMask - 1;
                if (!hitMask) {
                    curIdx = node->child[i0];
                    curType = node->childType[i0];
                    continue;
                }
                stack.ReserveChildren(sp);
                // For any-hit, test leaves immediately before descending interior nodes;
                // prefetch the first interior node as soon as it is seen to hide latency.
                int firstIntIdx = -1;
                while (true) {
                    uint8_t ct = node->childType[i0];
                    if ((ct & 0x0Fu) == MBVH8_INTERIOR) {
                        if (firstIntIdx < 0) {
                            firstIntIdx = node->child[i0];
                            const char *p =
                                reinterpret_cast<const char *>(&mbvhNodes[firstIntIdx]);
                            __builtin_prefetch(p, 0, 3);
                            __builtin_prefetch(p + 64, 0, 3);
                        } else {
                            stack[sp++] = {node->child[i0], ct};
                        }
                    } else if (testLeafAnyMBVH8(node->child[i0], ct, ray, tMax,
                                                triPrecomp, rayLen, invRayLen, rayEz)) {
                        bvhNodesVisited += nodesVisited;
                        return true;
                    }
                    if (!hitMask)
                        break;
                    i0 = __builtin_ctz(hitMask);
                    hitMask &= hitMask - 1;
                }
                if (firstIntIdx >= 0) {
                    curIdx = firstIntIdx;
                    curType = MakeChildType(MBVH8_INTERIOR, 0);
                    continue;
                }
            }
        } else {
            if (sp > 0)
                prefetchChildMBVH8(stack[sp - 1].index, stack[sp - 1].type);
            if (testLeafAnyMBVH8(curIdx, curType, ray, tMax, triPrecomp, rayLen,
                                 invRayLen, rayEz)) {
                bvhNodesVisited += nodesVisited;
                return true;
            }
        }

        if (sp == 0)
            break;
        StackItem next = stack[--sp];
        curIdx = next.index;
        curType = next.type;
    }

    bvhNodesVisited += nodesVisited;
    return false;
}
#endif

#ifndef PBRT_BVH_MBVH8_STATIC
pstd::optional<ShapeIntersection> BVHAggregate::intersectLinear(const Ray &ray,
                                                                Float tMax) const {
    if (!nodes)
        return {};
    pstd::optional<ShapeIntersection> si;
    Vector3f invDir(1 / ray.d.x, 1 / ray.d.y, 1 / ray.d.z);
    int dirIsNeg[3] = {int(invDir.x < 0), int(invDir.y < 0), int(invDir.z < 0)};
    // Follow ray through BVH nodes to find primitive intersections
    int toVisitOffset = 0, currentNodeIndex = 0;
    int nodesToVisit[64];
    int nodesVisited = 0;
    while (true) {
        ++nodesVisited;
        const LinearBVHNode *node = &nodes[currentNodeIndex];
        // Check ray against BVH node
        if (node->bounds.IntersectP(ray.o, ray.d, tMax, invDir, dirIsNeg)) {
            if (node->nPrimitives > 0) {
                // Intersect ray with primitives in leaf BVH node
                for (int i = 0; i < node->nPrimitives; ++i) {
                    // Check for intersection with primitive in BVH node
                    pstd::optional<ShapeIntersection> primSi =
                        primitives[node->primitivesOffset + i].Intersect(ray, tMax);
                    if (primSi) {
                        si = primSi;
                        tMax = si->tHit;
                    }
                }
                if (toVisitOffset == 0)
                    break;
                currentNodeIndex = nodesToVisit[--toVisitOffset];

            } else {
                // Put far BVH node on _nodesToVisit_ stack, advance to near node
                if (dirIsNeg[node->axis]) {
                    nodesToVisit[toVisitOffset++] = currentNodeIndex + 1;
                    currentNodeIndex = node->secondChildOffset;
                } else {
                    nodesToVisit[toVisitOffset++] = node->secondChildOffset;
                    currentNodeIndex = currentNodeIndex + 1;
                }
            }
        } else {
            if (toVisitOffset == 0)
                break;
            currentNodeIndex = nodesToVisit[--toVisitOffset];
        }
    }

    bvhNodesVisited += nodesVisited;
    return si;
}

bool BVHAggregate::intersectPLinear(const Ray &ray, Float tMax) const {
    if (!nodes)
        return false;
    Vector3f invDir(1.f / ray.d.x, 1.f / ray.d.y, 1.f / ray.d.z);
    int dirIsNeg[3] = {static_cast<int>(invDir.x < 0), static_cast<int>(invDir.y < 0),
                       static_cast<int>(invDir.z < 0)};
    int nodesToVisit[64];
    int toVisitOffset = 0, currentNodeIndex = 0;
    int nodesVisited = 0;

    while (true) {
        ++nodesVisited;
        const LinearBVHNode *node = &nodes[currentNodeIndex];
        if (node->bounds.IntersectP(ray.o, ray.d, tMax, invDir, dirIsNeg)) {
            // Process BVH node _node_ for traversal
            if (node->nPrimitives > 0) {
                for (int i = 0; i < node->nPrimitives; ++i) {
                    if (primitives[node->primitivesOffset + i].IntersectP(ray, tMax)) {
                        bvhNodesVisited += nodesVisited;
                        return true;
                    }
                }
                if (toVisitOffset == 0)
                    break;
                currentNodeIndex = nodesToVisit[--toVisitOffset];
            } else {
                if (dirIsNeg[node->axis] != 0) {
                    /// second child first
                    nodesToVisit[toVisitOffset++] = currentNodeIndex + 1;
                    currentNodeIndex = node->secondChildOffset;
                } else {
                    nodesToVisit[toVisitOffset++] = node->secondChildOffset;
                    currentNodeIndex = currentNodeIndex + 1;
                }
            }
        } else {
            if (toVisitOffset == 0)
                break;
            currentNodeIndex = nodesToVisit[--toVisitOffset];
        }
    }
    bvhNodesVisited += nodesVisited;
    return false;
}
#endif

pstd::optional<ShapeIntersection> BVHAggregate::Intersect(const Ray &ray,
                                                          Float tMax) const {
#if defined(PBRT_BVH_MBVH8_STATIC)
    return intersectMBVH8(ray, tMax);
#elif defined(PBRT_BVH_MBVH8_RUNTIME)
    if (HasRuntimeAvx2Fma()) [[likely]]
        return intersectMBVH8(ray, tMax);
    return intersectLinear(ray, tMax);
#else
    return intersectLinear(ray, tMax);
#endif
}

bool BVHAggregate::IntersectP(const Ray &ray, Float tMax) const {
#if defined(PBRT_BVH_MBVH8_STATIC)
    return intersectPMBVH8(ray, tMax);
#elif defined(PBRT_BVH_MBVH8_RUNTIME)
    if (HasRuntimeAvx2Fma()) [[likely]]
        return intersectPMBVH8(ray, tMax);
    return intersectPLinear(ray, tMax);
#else
    return intersectPLinear(ray, tMax);
#endif
}

uint32_t BVHAggregate::buildUpperSAH(BVHBuildArena &arena, BVHBuildArenaCursor &cursor,
                                     std::vector<uint32_t> &treeletRoots, int start,
                                     int end, std::atomic<int> *totalNodes) const {
    CHECK_LT(start, end);
    int nNodes = end - start;
    if (nNodes == 1)
        return treeletRoots[start];
    (*totalNodes)++;
    BVHBuildNode *node = nullptr;
    uint32_t nodeIdx = cursor.Alloc(arena, &node);

    // Compute bounds of all nodes under this HLBVH node
    Bounds3f bounds;
    for (int i = start; i < end; ++i)
        bounds = Union(bounds, arena[treeletRoots[i]].Bounds());

    // Compute bound of HLBVH node centroids, choose split dimension _dim_
    Bounds3f centroidBounds;
    for (int i = start; i < end; ++i) {
        Bounds3f nb = arena[treeletRoots[i]].Bounds();
        Point3f centroid = (nb.pMin + nb.pMax) * 0.5f;
        centroidBounds = Union(centroidBounds, centroid);
    }
    int dim = centroidBounds.MaxDimension();
    // FIXME: if this hits, what do we need to do?
    // Make sure the SAH split below does something... ?
    CHECK_NE(centroidBounds.pMax[dim], centroidBounds.pMin[dim]);

    // Allocate _BVHSplitBucket_ for SAH partition buckets
    constexpr int nBuckets = 12;
    struct BVHSplitBucket {
        int count = 0;
        Bounds3f bounds;
    };
    BVHSplitBucket buckets[nBuckets];

    // Initialize _BVHSplitBucket_ for HLBVH SAH partition buckets
    for (int i = start; i < end; ++i) {
        Bounds3f nb = arena[treeletRoots[i]].Bounds();
        Float centroid = (nb.pMin[dim] + nb.pMax[dim]) * 0.5f;
        int b = nBuckets * ((centroid - centroidBounds.pMin[dim]) /
                            (centroidBounds.pMax[dim] - centroidBounds.pMin[dim]));
        if (b == nBuckets)
            b = nBuckets - 1;
        CHECK_GE(b, 0);
        CHECK_LT(b, nBuckets);
        buckets[b].count++;
        buckets[b].bounds = Union(buckets[b].bounds, nb);
    }

    // Compute costs for splitting after each bucket
    Float cost[nBuckets - 1];
    for (int i = 0; i < nBuckets - 1; ++i) {
        Bounds3f b0, b1;
        int count0 = 0, count1 = 0;
        for (int j = 0; j <= i; ++j) {
            b0 = Union(b0, buckets[j].bounds);
            count0 += buckets[j].count;
        }
        for (int j = i + 1; j < nBuckets; ++j) {
            b1 = Union(b1, buckets[j].bounds);
            count1 += buckets[j].count;
        }
        cost[i] = .125f + (count0 * b0.SurfaceArea() + count1 * b1.SurfaceArea()) /
                              bounds.SurfaceArea();
    }

    // Find bucket to split at that minimizes SAH metric
    Float minCost = cost[0];
    int minCostSplitBucket = 0;
    for (int i = 1; i < nBuckets - 1; ++i) {
        if (cost[i] < minCost) {
            minCost = cost[i];
            minCostSplitBucket = i;
        }
    }

    // Split nodes and create interior HLBVH SAH node
    uint32_t *pmid = std::partition(
        &treeletRoots[start], &treeletRoots[end - 1] + 1, [&](uint32_t idx) {
            Bounds3f nb = arena[idx].Bounds();
            Float centroid = (nb.pMin[dim] + nb.pMax[dim]) * 0.5f;
            int b = nBuckets * ((centroid - centroidBounds.pMin[dim]) /
                                (centroidBounds.pMax[dim] - centroidBounds.pMin[dim]));
            if (b == nBuckets)
                b = nBuckets - 1;
            CHECK_GE(b, 0);
            CHECK_LT(b, nBuckets);
            return b <= minCostSplitBucket;
        });
    int mid = int(pmid - &treeletRoots[0]);
    CHECK_GT(mid, start);
    CHECK_LT(mid, end);
    uint32_t c0 = this->buildUpperSAH(arena, cursor, treeletRoots, start, mid, totalNodes);
    uint32_t c1 = this->buildUpperSAH(arena, cursor, treeletRoots, mid, end, totalNodes);
    node->InitInterior(dim, c0, c1, Union(arena[c0].Bounds(), arena[c1].Bounds()));
    return nodeIdx;
}

BVHAggregate *BVHAggregate::Create(std::vector<Primitive> prims,
                                   const ParameterDictionary &parameters,
                                   DirectCurveBatch directCurves,
                                   std::vector<Material> directCurveMaterials) {
    std::string splitMethodName = parameters.GetOneString("splitmethod", "sah");
    BVHAggregate::SplitMethod splitMethod;
    if (splitMethodName == "sah")
        splitMethod = BVHAggregate::SplitMethod::SAH;
    else if (splitMethodName == "hlbvh")
        splitMethod = BVHAggregate::SplitMethod::HLBVH;
    else if (splitMethodName == "middle")
        splitMethod = BVHAggregate::SplitMethod::Middle;
    else if (splitMethodName == "equal")
        splitMethod = BVHAggregate::SplitMethod::EqualCounts;
    else {
        Warning(R"(BVH split method "%s" unknown.  Using "sah".)", splitMethodName);
        splitMethod = BVHAggregate::SplitMethod::SAH;
    }

    int maxPrimsInNode = parameters.GetOneInt("maxnodeprims", 4);
    return new BVHAggregate(std::move(prims), maxPrimsInNode, splitMethod,
                            std::move(directCurves), std::move(directCurveMaterials));
}

// KdNodeToVisit Definition
struct KdNodeToVisit {
    const KdTreeNode *node;
    Float tMin, tMax;
};

// KdTreeNode Definition
struct alignas(8) KdTreeNode {
    // KdTreeNode Methods
    void InitLeaf(pstd::span<const int> primNums, std::vector<int> *primitiveIndices);

    void InitInterior(int axis, int aboveChild, Float s) {
        split = s;
        flags = axis | (aboveChild << 2);
    }

    Float SplitPos() const { return split; }
    int nPrimitives() const { return flags >> 2; }
    int SplitAxis() const { return flags & 3; }
    bool IsLeaf() const { return (flags & 3) == 3; }
    int AboveChild() const { return flags >> 2; }

    union {
        Float split;                 // Interior
        int onePrimitiveIndex;       // Leaf
        int primitiveIndicesOffset;  // Leaf
    };

  private:
    uint32_t flags;
};

// EdgeType Definition
enum class EdgeType { Start, End };

// BoundEdge Definition
struct BoundEdge {
    // BoundEdge Public Methods
    BoundEdge() {}

    BoundEdge(Float t, int primNum, bool starting) : t(t), primNum(primNum) {
        type = starting ? EdgeType::Start : EdgeType::End;
    }

    Float t;
    int primNum;
    EdgeType type;
};

STAT_PIXEL_COUNTER("Kd-Tree/Nodes visited", kdNodesVisited);

// KdTreeAggregate Method Definitions
KdTreeAggregate::KdTreeAggregate(std::vector<Primitive> p, int isectCost,
                                 int traversalCost, Float emptyBonus, int maxPrims,
                                 int maxDepth)
    : isectCost(isectCost),
      traversalCost(traversalCost),
      maxPrims(maxPrims),
      emptyBonus(emptyBonus),
      primitives(std::move(p)) {
    // Build kd-tree aggregate
    nextFreeNode = nAllocedNodes = 0;
    if (maxDepth <= 0)
        maxDepth = std::round(8 + 1.3f * Log2Int(int64_t(primitives.size())));
    // Compute bounds for kd-tree construction
    std::vector<Bounds3f> primBounds;
    primBounds.reserve(primitives.size());
    for (Primitive &prim : primitives) {
        Bounds3f b = prim.Bounds();
        bounds = Union(bounds, b);
        primBounds.push_back(b);
    }

    // Allocate working memory for kd-tree construction
    std::vector<BoundEdge> edges[3];
    for (int i = 0; i < 3; ++i)
        edges[i].resize(2 * primitives.size());

    std::vector<int> prims0(primitives.size());
    std::vector<int> prims1((maxDepth + 1) * primitives.size());

    // Initialize _primNums_ for kd-tree construction
    std::vector<int> primNums(primitives.size());
    for (size_t i = 0; i < primitives.size(); ++i)
        primNums[i] = i;

    // Start recursive construction of kd-tree
    buildTree(0, bounds, primBounds, primNums, maxDepth, edges, pstd::span<int>(prims0),
              pstd::span<int>(prims1), 0);
}

void KdTreeNode::InitLeaf(pstd::span<const int> primNums,
                          std::vector<int> *primitiveIndices) {
    flags = 3 | (primNums.size() << 2);
    // Store primitive ids for leaf node
    if (primNums.size() == 0)
        onePrimitiveIndex = 0;
    else if (primNums.size() == 1)
        onePrimitiveIndex = primNums[0];
    else {
        primitiveIndicesOffset = primitiveIndices->size();
        for (int pn : primNums)
            primitiveIndices->push_back(pn);
    }
}

void KdTreeAggregate::buildTree(int nodeNum, const Bounds3f &nodeBounds,
                                const std::vector<Bounds3f> &allPrimBounds,
                                pstd::span<const int> primNums, int depth,
                                std::vector<BoundEdge> edges[3], pstd::span<int> prims0,
                                pstd::span<int> prims1, int badRefines) {
    CHECK_EQ(nodeNum, nextFreeNode);
    // Get next free node from _nodes_ array
    if (nextFreeNode == nAllocedNodes) {
        int nNewAllocNodes = std::max(2 * nAllocedNodes, 512);
        KdTreeNode *n = new KdTreeNode[nNewAllocNodes];
        if (nAllocedNodes > 0) {
            std::memcpy(n, nodes, nAllocedNodes * sizeof(KdTreeNode));
            delete[] nodes;
        }
        nodes = n;
        nAllocedNodes = nNewAllocNodes;
    }
    ++nextFreeNode;

    // Initialize leaf node if termination criteria met
    if (primNums.size() <= maxPrims || depth == 0) {
        nodes[nodeNum].InitLeaf(primNums, &primitiveIndices);
        return;
    }

    // Initialize interior node and continue recursion
    // Choose split axis position for interior node
    int bestAxis = -1, bestOffset = -1;
    Float bestCost = Infinity, leafCost = isectCost * primNums.size();
    Float invTotalSA = 1 / nodeBounds.SurfaceArea();
    // Choose which axis to split along
    int axis = nodeBounds.MaxDimension();

    // Choose split along axis and attempt to partition primitives
    int retries = 0;
    size_t nPrimitives = primNums.size();
retrySplit:
    // Initialize edges for _axis_
    for (size_t i = 0; i < nPrimitives; ++i) {
        int pn = primNums[i];
        const Bounds3f &bounds = allPrimBounds[pn];
        edges[axis][2 * i] = BoundEdge(bounds.pMin[axis], pn, true);
        edges[axis][2 * i + 1] = BoundEdge(bounds.pMax[axis], pn, false);
    }
    // Sort _edges_ for _axis_
    std::sort(edges[axis].begin(), edges[axis].begin() + 2 * nPrimitives,
              [](const BoundEdge &e0, const BoundEdge &e1) -> bool {
                  return std::tie(e0.t, e0.type) < std::tie(e1.t, e1.type);
              });

    // Compute cost of all splits for _axis_ to find best
    int nBelow = 0, nAbove = primNums.size();
    for (size_t i = 0; i < 2 * primNums.size(); ++i) {
        if (edges[axis][i].type == EdgeType::End)
            --nAbove;
        Float edgeT = edges[axis][i].t;
        if (edgeT > nodeBounds.pMin[axis] && edgeT < nodeBounds.pMax[axis]) {
            // Compute child surface areas for split at _edgeT_
            Vector3f d = nodeBounds.pMax - nodeBounds.pMin;
            int otherAxis0 = (axis + 1) % 3, otherAxis1 = (axis + 2) % 3;
            Float belowSA =
                2 * (d[otherAxis0] * d[otherAxis1] +
                     (edgeT - nodeBounds.pMin[axis]) * (d[otherAxis0] + d[otherAxis1]));
            Float aboveSA =
                2 * (d[otherAxis0] * d[otherAxis1] +
                     (nodeBounds.pMax[axis] - edgeT) * (d[otherAxis0] + d[otherAxis1]));

            // Compute cost for split at _i_th edge
            Float pBelow = belowSA * invTotalSA, pAbove = aboveSA * invTotalSA;
            Float eb = (nAbove == 0 || nBelow == 0) ? emptyBonus : 0;
            Float cost = traversalCost +
                         isectCost * (1 - eb) * (pBelow * nBelow + pAbove * nAbove);
            // Update best split if this is lowest cost so far
            if (cost < bestCost) {
                bestCost = cost;
                bestAxis = axis;
                bestOffset = i;
            }
        }
        if (edges[axis][i].type == EdgeType::Start)
            ++nBelow;
    }
    CHECK(nBelow == nPrimitives && nAbove == 0);

    // Try to split along another axis if no good splits were found
    if (bestAxis == -1 && retries < 2) {
        ++retries;
        axis = (axis + 1) % 3;
        goto retrySplit;
    }

    // Create leaf if no good splits were found
    if (bestCost > leafCost)
        ++badRefines;
    if ((bestCost > 4 * leafCost && nPrimitives < 16) || bestAxis == -1 ||
        badRefines == 3) {
        nodes[nodeNum].InitLeaf(primNums, &primitiveIndices);
        return;
    }

    // Classify primitives with respect to split
    int n0 = 0, n1 = 0;
    for (int i = 0; i < bestOffset; ++i)
        if (edges[bestAxis][i].type == EdgeType::Start)
            prims0[n0++] = edges[bestAxis][i].primNum;
    for (int i = bestOffset + 1; i < 2 * nPrimitives; ++i)
        if (edges[bestAxis][i].type == EdgeType::End)
            prims1[n1++] = edges[bestAxis][i].primNum;

    // Recursively initialize kd-tree node's children
    Float tSplit = edges[bestAxis][bestOffset].t;
    Bounds3f bounds0 = nodeBounds, bounds1 = nodeBounds;
    bounds0.pMax[bestAxis] = bounds1.pMin[bestAxis] = tSplit;
    buildTree(nodeNum + 1, bounds0, allPrimBounds, prims0.subspan(0, n0), depth - 1,
              edges, prims0, prims1.subspan(n1), badRefines);
    int aboveChild = nextFreeNode;
    nodes[nodeNum].InitInterior(bestAxis, aboveChild, tSplit);
    buildTree(aboveChild, bounds1, allPrimBounds, prims1.subspan(0, n1), depth - 1, edges,
              prims0, prims1.subspan(n1), badRefines);
}

pstd::optional<ShapeIntersection> KdTreeAggregate::Intersect(const Ray &ray,
                                                             Float rayTMax) const {
    // Compute initial parametric range of ray inside kd-tree extent
    Float tMin, tMax;
    if (!bounds.IntersectP(ray.o, ray.d, rayTMax, &tMin, &tMax))
        return {};

    // Prepare to traverse kd-tree for ray
    Vector3f invDir(1 / ray.d.x, 1 / ray.d.y, 1 / ray.d.z);
    constexpr int maxToVisit = 64;
    KdNodeToVisit toVisit[maxToVisit];
    int toVisitIndex = 0;
    int nodesVisited = 0;

    // Traverse kd-tree nodes in order for ray
    pstd::optional<ShapeIntersection> si;
    const KdTreeNode *node = &nodes[0];
    while (node) {
        // Bail out if we found a hit closer than the current node
        if (rayTMax < tMin)
            break;

        ++nodesVisited;
        if (!node->IsLeaf()) {
            // Visit kd-tree interior node
            // Compute parametric distance along ray to split plane
            int axis = node->SplitAxis();
            Float tSplit = (node->SplitPos() - ray.o[axis]) * invDir[axis];

            // Get node child pointers for ray
            const KdTreeNode *firstChild, *secondChild;
            int belowFirst = (ray.o[axis] < node->SplitPos()) ||
                             (ray.o[axis] == node->SplitPos() && ray.d[axis] <= 0);
            if (belowFirst) {
                firstChild = node + 1;
                secondChild = &nodes[node->AboveChild()];
            } else {
                firstChild = &nodes[node->AboveChild()];
                secondChild = node + 1;
            }

            // Advance to next child node, possibly enqueue other child
            if (tSplit > tMax || tSplit <= 0)
                node = firstChild;
            else if (tSplit < tMin)
                node = secondChild;
            else {
                // Enqueue _secondChild_ in todo list
                toVisit[toVisitIndex].node = secondChild;
                toVisit[toVisitIndex].tMin = tSplit;
                toVisit[toVisitIndex].tMax = tMax;
                ++toVisitIndex;

                node = firstChild;
                tMax = tSplit;
            }

        } else {
            // Check for intersections inside leaf node
            int nPrimitives = node->nPrimitives();
            if (nPrimitives == 1) {
                const Primitive &p = primitives[node->onePrimitiveIndex];
                // Check one primitive inside leaf node
                pstd::optional<ShapeIntersection> primSi = p.Intersect(ray, rayTMax);
                if (primSi) {
                    si = primSi;
                    rayTMax = si->tHit;
                }

            } else {
                for (int i = 0; i < nPrimitives; ++i) {
                    int index = primitiveIndices[node->primitiveIndicesOffset + i];
                    const Primitive &p = primitives[index];
                    // Check one primitive inside leaf node
                    pstd::optional<ShapeIntersection> primSi = p.Intersect(ray, rayTMax);
                    if (primSi) {
                        si = primSi;
                        rayTMax = si->tHit;
                    }
                }
            }

            // Grab next node to visit from todo list
            if (toVisitIndex > 0) {
                --toVisitIndex;
                node = toVisit[toVisitIndex].node;
                tMin = toVisit[toVisitIndex].tMin;
                tMax = toVisit[toVisitIndex].tMax;
            } else
                break;
        }
    }
    kdNodesVisited += nodesVisited;
    return si;
}

bool KdTreeAggregate::IntersectP(const Ray &ray, Float raytMax) const {
    // Compute initial parametric range of ray inside kd-tree extent
    Float tMin, tMax;
    if (!bounds.IntersectP(ray.o, ray.d, raytMax, &tMin, &tMax))
        return false;

    // Prepare to traverse kd-tree for ray
    Vector3f invDir(1 / ray.d.x, 1 / ray.d.y, 1 / ray.d.z);
    constexpr int maxTodo = 64;
    KdNodeToVisit toVisit[maxTodo];
    int toVisitIndex = 0;
    int nodesVisited = 0;
    const KdTreeNode *node = &nodes[0];
    while (node) {
        ++nodesVisited;
        if (node->IsLeaf()) {
            // Check for shadow ray intersections inside leaf node
            int nPrimitives = node->nPrimitives();
            if (nPrimitives == 1) {
                const Primitive &p = primitives[node->onePrimitiveIndex];
                if (p.IntersectP(ray, raytMax)) {
                    kdNodesVisited += nodesVisited;
                    return true;
                }
            } else {
                for (int i = 0; i < nPrimitives; ++i) {
                    int primitiveIndex =
                        primitiveIndices[node->primitiveIndicesOffset + i];
                    const Primitive &prim = primitives[primitiveIndex];
                    if (prim.IntersectP(ray, raytMax)) {
                        kdNodesVisited += nodesVisited;
                        return true;
                    }
                }
            }

            // Grab next node to process from todo list
            if (toVisitIndex > 0) {
                --toVisitIndex;
                node = toVisit[toVisitIndex].node;
                tMin = toVisit[toVisitIndex].tMin;
                tMax = toVisit[toVisitIndex].tMax;
            } else
                break;
        } else {
            // Process kd-tree interior node

            // Compute parametric distance along ray to split plane
            int axis = node->SplitAxis();
            Float tSplit = (node->SplitPos() - ray.o[axis]) * invDir[axis];

            // Get node children pointers for ray
            const KdTreeNode *firstChild, *secondChild;
            int belowFirst = (ray.o[axis] < node->SplitPos()) ||
                             (ray.o[axis] == node->SplitPos() && ray.d[axis] <= 0);
            if (belowFirst != 0) {
                firstChild = node + 1;
                secondChild = &nodes[node->AboveChild()];
            } else {
                firstChild = &nodes[node->AboveChild()];
                secondChild = node + 1;
            }

            // Advance to next child node, possibly enqueue other child
            if (tSplit > tMax || tSplit <= 0)
                node = firstChild;
            else if (tSplit < tMin)
                node = secondChild;
            else {
                // Enqueue _secondChild_ in todo list
                toVisit[toVisitIndex].node = secondChild;
                toVisit[toVisitIndex].tMin = tSplit;
                toVisit[toVisitIndex].tMax = tMax;
                ++toVisitIndex;
                node = firstChild;
                tMax = tSplit;
            }
        }
    }
    kdNodesVisited += nodesVisited;
    return false;
}

KdTreeAggregate::~KdTreeAggregate() = default;

KdTreeAggregate *KdTreeAggregate::Create(std::vector<Primitive> prims,
                                         const ParameterDictionary &parameters,
                                         DirectCurveBatch directCurves,
                                         std::vector<Material> directCurveMaterials) {
    auto storage = MaterializeDirectCurves(std::move(directCurves), directCurveMaterials,
                                            prims);
    int isectCost = parameters.GetOneInt("intersectcost", 5);
    int travCost = parameters.GetOneInt("traversalcost", 1);
    Float emptyBonus = parameters.GetOneFloat("emptybonus", 0.5f);
    int maxPrims = parameters.GetOneInt("maxprims", 1);
    int maxDepth = parameters.GetOneInt("maxdepth", -1);
    auto *tree = new KdTreeAggregate(std::move(prims), isectCost, travCost, emptyBonus,
                                     maxPrims, maxDepth);
    tree->directCurveStorage = std::move(storage);
    return tree;
}

Primitive CreateAccelerator(const std::string &name, std::vector<Primitive> prims,
                            const ParameterDictionary &parameters,
                            DirectCurveBatch directCurves,
                            std::vector<Material> directCurveMaterials) {
    Primitive accel = nullptr;
    if (name == "bvh")
        accel = BVHAggregate::Create(std::move(prims), parameters,
                                     std::move(directCurves),
                                     std::move(directCurveMaterials));
    else if (name == "kdtree")
        accel = KdTreeAggregate::Create(std::move(prims), parameters,
                                        std::move(directCurves),
                                        std::move(directCurveMaterials));
    else
        ErrorExit("%s: accelerator type unknown.", name);

    if (!accel)
        ErrorExit("%s: unable to create accelerator.", name);

    parameters.ReportUnused();
    return accel;
}

}  // namespace pbrt
