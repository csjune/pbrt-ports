// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_MESH_H
#define PBRT_UTIL_MESH_H

#include <pbrt/pbrt.h>

#include <pbrt/util/containers.h>
#include <pbrt/util/error.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/transform.h>
#include <pbrt/util/vecmath.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <memory>
#include <new>
#include <string>
#include <type_traits>
#include <vector>

namespace pbrt {

// TriangleMesh Definition
class TriangleMesh {
  public:
    // TriangleMesh Public Methods
    TriangleMesh(const Transform &renderFromObject, bool reverseOrientation,
                 std::vector<int> vertexIndices, std::vector<Point3f> p,
                 std::vector<Vector3f> S, std::vector<Normal3f> N,
                 std::vector<Point2f> uv, std::vector<int> faceIndices, Allocator alloc);

    std::string ToString() const;

    bool WritePLY(std::string filename) const;

    static void Init(Allocator alloc);

    // Render-only: safe once a CPU BVH has packed every reference to this mesh.
    void ReleasePositions() const;

    // TriangleMesh Public Members
    int nTriangles, nVertices;
    const int *vertexIndices = nullptr;
    mutable const Point3f *p = nullptr;
    const Normal3f *n = nullptr;
    const Vector3f *s = nullptr;
    const Point2f *uv = nullptr;
    const int *faceIndices = nullptr;
    bool reverseOrientation, transformSwapsHandedness;
};

// BilinearPatchMesh Definition
class BilinearPatchMesh {
  public:
    // BilinearPatchMesh Public Methods
    BilinearPatchMesh(const Transform &renderFromObject, bool reverseOrientation,
                      std::vector<int> vertexIndices, std::vector<Point3f> p,
                      std::vector<Normal3f> N, std::vector<Point2f> uv,
                      std::vector<int> faceIndices, PiecewiseConstant2D *imageDist,
                      Allocator alloc);

    std::string ToString() const;

    static void Init(Allocator alloc);

    // BilinearPatchMesh Public Members
    bool reverseOrientation, transformSwapsHandedness;
    int nPatches, nVertices;
    const int *vertexIndices = nullptr;
    const Point3f *p = nullptr;
    const Normal3f *n = nullptr;
    const Point2f *uv = nullptr;
    const int *faceIndices = nullptr;
    PiecewiseConstant2D *imageDistribution;
};

// HashIntPair Definition
struct HashIntPair {
    PBRT_CPU_GPU
    size_t operator()(std::pair<int, int> p) const {
        return MixBits(uint64_t(p.first) << 32 | p.second);
    };
};

struct TriQuadMesh {
    // TriQuadMesh Public Methods
    static TriQuadMesh ReadPLY(const std::string &filename);

    void ConvertToOnlyTriangles();
    void ComputeNormals();

    std::string ToString() const;

    template <typename Disp>
    TriQuadMesh DisplaceInRenderSpace(const Transform &renderFromObject, Float maxDist,
                                      Disp &&displace, const FileLoc *loc = nullptr) const {
        // The split decision uses the same rounded endpoints as the final mesh.
        // Transforming a difference can change both the longest edge and ties.
        auto dist = [&](Point3f a, Point3f b) {
            Vector3f d = renderFromObject(b) - renderFromObject(a);
            Float m = std::max(std::abs(d.x), std::max(std::abs(d.y), std::abs(d.z)));
            if (m == 0 || !std::isfinite(m))
                return m;
            // Avoid underflow or overflow when squaring extreme edge lengths.
            constexpr Float lo = sizeof(Float) == sizeof(double) ? Float(1e-150) : Float(1e-18);
            constexpr Float hi = sizeof(Float) == sizeof(double) ? Float(1e150) : Float(1e18);
            return (m >= lo && m <= hi) ? Length(d) : m * Length(d / m);
        };
        return Displace(dist, maxDist, std::forward<Disp>(displace), loc);
    }

    template <typename Dist, typename Disp>
    TriQuadMesh Displace(Dist &&dist, Float maxDist, Disp &&displace,
                         const FileLoc *loc = nullptr) const {
        return DisplaceImpl(
            [&dist](Point3f a, Point3f b) { return dist(a, b); }, maxDist,
            std::forward<Disp>(displace), false, loc);
    }

    template <typename DistSq, typename Disp>
    TriQuadMesh DisplaceSq(DistSq &&distSq, Float maxDist, Disp &&displace,
                           const FileLoc *loc = nullptr) const {
        if (maxDist <= 0 || !std::isfinite(maxDist))
            return DisplaceImpl(
                [&distSq](Point3f a, Point3f b) { return distSq(a, b); }, maxDist,
                std::forward<Disp>(displace), false, loc);
        Float maxDistSq = maxDist * maxDist;
        if (maxDistSq > 0 && std::isfinite(maxDistSq))
            return DisplaceImpl(std::forward<DistSq>(distSq), maxDistSq,
                                std::forward<Disp>(displace), true, loc);
        return DisplaceImpl(
            [&distSq](Point3f a, Point3f b) {
                Float d2 = distSq(a, b);
                return (d2 > 0 && std::isfinite(d2)) ? std::sqrt(d2) : d2;
            },
            maxDist, std::forward<Disp>(displace), false, loc);
    }

    std::vector<Point3f> p;
    std::vector<Normal3f> n;
    std::vector<Point2f> uv;
    std::vector<int> triIndices, quadIndices;
    // Per-face indices from the PLY file's optional "face_indices" property,
    // split to match triIndices (one per triangle) and quadIndices (one per
    // quad). Both are empty if the file doesn't provide them.
    std::vector<int> triFaceIndices, quadFaceIndices;

  private:
    // Flat open-addressed uint64-key single-probe hash map for edge splits
    // Supports both sequential FindOrInsert and lock-free parallel ClaimEdge.
    struct EdgeSplitMap {
        struct Slot {
            std::atomic<uint64_t> key;
            int32_t val;
        };
        static constexpr uint64_t kEmpty = ~uint64_t(0);

        std::unique_ptr<Slot[]> slots;
        size_t cap = 0;
        size_t mask = 0;
        size_t count = 0;

        explicit EdgeSplitMap(size_t initialCap = 1024) {
            size_t c = 64;
            while (c < initialCap)
                c <<= 1;
            InitSlots(c);
        }

        void InitSlots(size_t c) {
            slots = std::make_unique<Slot[]>(c);
            cap = c;
            mask = c - 1;
            Slot *s = slots.get();
            if (c >= 65536 && RunningThreads() > 1) {
                ParallelFor(0, int64_t(c), [s](int64_t start, int64_t end) {
                    for (int64_t i = start; i < end; ++i) {
                        s[i].key.store(kEmpty, std::memory_order_relaxed);
                        s[i].val = 0;
                    }
                });
            } else {
                for (size_t i = 0; i < c; ++i) {
                    s[i].key.store(kEmpty, std::memory_order_relaxed);
                    s[i].val = 0;
                }
            }
        }

        void GrowTo(size_t newCap) {
            std::unique_ptr<Slot[]> newSlots = std::make_unique<Slot[]>(newCap);
            size_t newMask = newCap - 1;
            Slot *ns = newSlots.get();
            Slot *os = slots.get();
            size_t oldCap = cap;
            if (newCap >= 65536 && RunningThreads() > 1) {
                ParallelFor(0, int64_t(newCap), [ns](int64_t start, int64_t end) {
                    for (int64_t i = start; i < end; ++i) {
                        ns[i].key.store(kEmpty, std::memory_order_relaxed);
                        ns[i].val = 0;
                    }
                });
                ParallelFor(0, int64_t(oldCap),
                            [os, ns, newMask](int64_t start, int64_t end) {
                                for (int64_t i = start; i < end; ++i) {
                                    uint64_t k = os[i].key.load(std::memory_order_relaxed);
                                    if (k == kEmpty)
                                        continue;
                                    int32_t v = os[i].val;
                                    size_t idx = MixBits(k) & newMask;
                                    while (true) {
                                        uint64_t cur =
                                            ns[idx].key.load(std::memory_order_relaxed);
                                        // A lookup stops at the first empty slot. A spurious
                                        // failure here would leave a hole before the key.
                                        if (cur == kEmpty &&
                                            ns[idx].key.compare_exchange_strong(
                                                cur, k, std::memory_order_relaxed,
                                                std::memory_order_relaxed)) {
                                            ns[idx].val = v;
                                            break;
                                        }
                                        idx = (idx + 1) & newMask;
                                    }
                                }
                            });
            } else {
                for (size_t i = 0; i < newCap; ++i) {
                    ns[i].key.store(kEmpty, std::memory_order_relaxed);
                    ns[i].val = 0;
                }
                for (size_t i = 0; i < oldCap; ++i) {
                    uint64_t k = os[i].key.load(std::memory_order_relaxed);
                    if (k != kEmpty) {
                        size_t idx = MixBits(k) & newMask;
                        while (ns[idx].key.load(std::memory_order_relaxed) != kEmpty)
                            idx = (idx + 1) & newMask;
                        ns[idx].key.store(k, std::memory_order_relaxed);
                        ns[idx].val = os[i].val;
                    }
                }
            }
            slots = std::move(newSlots);
            cap = newCap;
            mask = newMask;
        }

        void Grow() { GrowTo(cap * 2); }

        void EnsureCapacityFor(size_t extra) {
            size_t newCap = cap;
            while ((count + extra + 1) * 10 >= newCap * 7)
                newCap <<= 1;
            if (newCap > cap)
                GrowTo(newCap);
        }

        inline std::pair<int, bool> FindOrInsert(int v0, int v1, int newVal) {
            if (v0 > v1)
                std::swap(v0, v1);
            uint64_t key = (uint64_t(uint32_t(v0)) << 32) | uint32_t(v1);
            if ((count + 1) * 10 >= cap * 7)
                Grow();
            size_t idx = MixBits(key) & mask;
            Slot *s = slots.get();
            while (true) {
                uint64_t k = s[idx].key.load(std::memory_order_relaxed);
                if (k == key)
                    return {s[idx].val, false};
                if (k == kEmpty) {
                    s[idx].key.store(key, std::memory_order_relaxed);
                    s[idx].val = newVal;
                    ++count;
                    return {newVal, true};
                }
                idx = (idx + 1) & mask;
            }
        }

        // Lock-free parallel edge claim (caller guarantees capacity via EnsureCapacityFor)
        inline bool ClaimEdge(int v0, int v1, size_t *outSlot) {
            if (v0 > v1)
                std::swap(v0, v1);
            uint64_t key = (uint64_t(uint32_t(v0)) << 32) | uint32_t(v1);
            size_t idx = MixBits(key) & mask;
            Slot *s = slots.get();
            while (true) {
                uint64_t cur = s[idx].key.load(std::memory_order_relaxed);
                if (cur == key) {
                    *outSlot = idx;
                    return false;
                }
                if (cur == kEmpty) {
                    if (s[idx].key.compare_exchange_strong(cur, key,
                                                           std::memory_order_relaxed,
                                                           std::memory_order_relaxed)) {
                        *outSlot = idx;
                        return true;
                    }
                    if (cur == key) {
                        *outSlot = idx;
                        return false;
                    }
                }
                idx = (idx + 1) & mask;
            }
        }
    };

    template <typename Metric, typename Disp>
    TriQuadMesh DisplaceImpl(Metric &&metric, Float maxLimit, Disp &&displace,
                             bool isSquared, const FileLoc *loc) const {
        if (uv.empty())
            ErrorExit(loc, "Vertex uvs are currently required by Displace(). Sorry.\n");

        // Prepare the output mesh
        TriQuadMesh outputMesh = *this;
        outputMesh.ConvertToOnlyTriangles();
        if (outputMesh.n.empty())
            outputMesh.ComputeNormals();
        std::vector<int> oldTriIndices(outputMesh.triIndices);
        outputMesh.triIndices.clear();
        std::vector<int> oldTriFaceIndices = std::move(outputMesh.triFaceIndices);
        outputMesh.triFaceIndices.clear();
        const bool hasFaceIndices = !oldTriFaceIndices.empty();

        // Estimate subdivision count to pre-size EdgeSplitMap & output buffers
        static constexpr int kMaxSubdivDepth = 32;
        const bool validLimit = (maxLimit > 0 && std::isfinite(maxLimit));
        size_t nOldTris = oldTriIndices.size() / 3;
        double estTris = 0.0;
        if (validLimit) {
            double invLim = 1.0 / double(maxLimit);
            for (size_t i = 0; i < nOldTris; ++i) {
                Point3f p0 = outputMesh.p[oldTriIndices[3 * i]];
                Point3f p1 = outputMesh.p[oldTriIndices[3 * i + 1]];
                Point3f p2 = outputMesh.p[oldTriIndices[3 * i + 2]];
                Float d01 = metric(p0, p1);
                Float d12 = metric(p1, p2);
                Float d20 = metric(p2, p0);
                Float dMax = std::max(d01, std::max(d12, d20));
                if (std::isfinite(d01) && std::isfinite(d12) && std::isfinite(d20) &&
                    dMax >= maxLimit) {
                    double ratio = double(dMax) * invLim;
                    estTris += isSquared ? ratio : (ratio * ratio);
                } else {
                    estTris += 1.0;
                }
            }
        } else {
            estTris = double(nOldTris);
        }
        double clampedEstEdges =
            std::min(estTris * 0.65, double(size_t(40) << 20));
        size_t estEdges = std::max<size_t>(1024, size_t(clampedEstEdges));
        size_t reserveTris = std::min<size_t>(
            size_t(60) << 20, std::max<size_t>(nOldTris, size_t(estTris * 0.85)));
        outputMesh.triIndices.reserve(reserveTris * 3);
        if (hasFaceIndices)
            outputMesh.triFaceIndices.reserve(reserveTris);
        size_t reserveVerts =
            outputMesh.p.size() +
            std::min<size_t>(size_t(30) << 20, size_t(estTris * 0.55));
        outputMesh.p.reserve(reserveVerts);
        if (!outputMesh.n.empty())
            outputMesh.n.reserve(reserveVerts);
        if (!outputMesh.uv.empty())
            outputMesh.uv.reserve(reserveVerts);

        // Within a breadth-first level the triangles are already in the same
        // relative order as in recursive refinement. Keep the split flags so
        // we can interleave levels before accumulating the vertex normals.
        struct RefinementLevel {
            std::vector<uint8_t> split;
            size_t nextNode, nextFace;
        };
        std::vector<RefinementLevel> levels;

        // Refine: level-synchronous parallel refinement for large meshes, serial DFS for small
        {
            EdgeSplitMap edgeSplit(estEdges);
            if (!validLimit || estTris < 8192.0 || RunningThreads() <= 1) {
                for (size_t i = 0; i < nOldTris; ++i) {
                    outputMesh.Refine(metric, maxLimit, oldTriIndices[3 * i],
                                      oldTriIndices[3 * i + 1], oldTriIndices[3 * i + 2],
                                      edgeSplit, 0);
                    // All triangles generated from this one inherit its face index.
                    if (hasFaceIndices)
                        outputMesh.triFaceIndices.resize(outputMesh.triIndices.size() / 3,
                                                         oldTriFaceIndices[i]);
                }
            } else {
                struct SplitTri {
                    int32_t e0, e1, e2;
                };
                struct NewEdgeRec {
                    int32_t e0, e1;
                    size_t slotIdx;
                };
                std::vector<int> curTris = std::move(oldTriIndices);
                std::vector<int> nextTris;
                std::vector<int> curFaceIndices = std::move(oldTriFaceIndices);
                std::vector<int> nextFaceIndices;
                std::vector<SplitTri> splits;
                std::vector<size_t> splitSlots;

                int level = 0;
                while (!curTris.empty()) {
                    const bool forceStop = (level >= kMaxSubdivDepth);
                    size_t nCur = curTris.size() / 3;
                    levels.push_back({std::vector<uint8_t>(nCur), 0,
                                      outputMesh.triIndices.size() / 3});
                    auto &split = levels.back().split;
                    if (nCur < 4096) {
                        // Advance one breadth-first level serially so small initial meshes
                        // (e.g. a 2-triangle plane) ramp up into parallel levels quickly.
                        nextTris.clear();
                        if (hasFaceIndices)
                            nextFaceIndices.clear();
                        const int *ct = curTris.data();
                        for (size_t i = 0; i < nCur; ++i) {
                            int v0 = ct[3 * i], v1 = ct[3 * i + 1], v2 = ct[3 * i + 2];
                            Float d01 = 0, d12 = 0, d20 = 0;
                            bool doneTri = forceStop;
                            if (!doneTri) {
                                Point3f p0 = outputMesh.p[v0], p1 = outputMesh.p[v1],
                                        p2 = outputMesh.p[v2];
                                d01 = metric(p0, p1);
                                d12 = metric(p1, p2);
                                d20 = metric(p2, p0);
                                doneTri = !std::isfinite(d01) || !std::isfinite(d12) ||
                                          !std::isfinite(d20) ||
                                          (d01 < maxLimit && d12 < maxLimit && d20 < maxLimit);
                            }
                            if (doneTri) {
                                outputMesh.triIndices.push_back(v0);
                                outputMesh.triIndices.push_back(v1);
                                outputMesh.triIndices.push_back(v2);
                                if (hasFaceIndices)
                                    outputMesh.triFaceIndices.push_back(curFaceIndices[i]);
                                continue;
                            }
                            int e0, e1, e2;
                            Float dMax;
                            if (d01 > d12) {
                                if (d01 > d20) {
                                    e0 = v0; e1 = v1; e2 = v2; dMax = d01;
                                } else {
                                    e0 = v2; e1 = v0; e2 = v1; dMax = d20;
                                }
                            } else {
                                if (d12 > d20) {
                                    e0 = v1; e1 = v2; e2 = v0; dMax = d12;
                                } else {
                                    e0 = v2; e1 = v0; e2 = v1; dMax = d20;
                                }
                            }
                            Point3f pMid = (outputMesh.p[e0] + outputMesh.p[e1]) * Float(0.5);
                            Float da = metric(outputMesh.p[e0], pMid),
                                  db = metric(pMid, outputMesh.p[e1]);
                            if (!(da < dMax && db < dMax)) {
                                outputMesh.triIndices.push_back(v0);
                                outputMesh.triIndices.push_back(v1);
                                outputMesh.triIndices.push_back(v2);
                                if (hasFaceIndices)
                                    outputMesh.triFaceIndices.push_back(curFaceIndices[i]);
                                continue;
                            }
                            auto [vmid, inserted] =
                                edgeSplit.FindOrInsert(e0, e1, int(outputMesh.p.size()));
                            if (inserted) {
                                outputMesh.p.push_back(pMid);
                                if (!outputMesh.n.empty()) {
                                    Normal3f nn = outputMesh.n[e0] + outputMesh.n[e1];
                                    Float l2 = LengthSquared(nn);
                                    if (l2 > 0)
                                        nn /= std::sqrt(l2);
                                    outputMesh.n.push_back(nn);
                                }
                                if (!outputMesh.uv.empty())
                                    outputMesh.uv.push_back(
                                        (outputMesh.uv[e0] + outputMesh.uv[e1]) * 0.5f);
                            }
                            split[i] = 1;
                            nextTris.push_back(e0);
                            nextTris.push_back(vmid);
                            nextTris.push_back(e2);
                            nextTris.push_back(vmid);
                            nextTris.push_back(e1);
                            nextTris.push_back(e2);
                            if (hasFaceIndices) {
                                int fi = curFaceIndices[i];
                                nextFaceIndices.push_back(fi);
                                nextFaceIndices.push_back(fi);
                            }
                        }
                        curTris.swap(nextTris);
                        if (hasFaceIndices)
                            curFaceIndices.swap(nextFaceIndices);
                        ++level;
                        continue;
                    }

                    // Parallel level step
                    int nChunks = std::min<int>(
                        256, std::max<int>(RunningThreads() * 4, int(nCur / 4096)));
                    std::vector<size_t> chunkStart(nChunks + 1);
                    for (int c = 0; c <= nChunks; ++c)
                        chunkStart[c] = (nCur * size_t(c)) / size_t(nChunks);

                    splits.resize(nCur);
                    std::vector<size_t> chunkDone(nChunks, 0);
                    std::vector<size_t> chunkSplit(nChunks, 0);
                    const int *ct = curTris.data();
                    const Point3f *pts = outputMesh.p.data();

                    // Step 1: Parallel classify & longest-edge selection
                    ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
                        size_t s = chunkStart[c], e = chunkStart[c + 1];
                        size_t nDone = 0, nSpl = 0;
                        for (size_t i = s; i < e; ++i) {
                            if (forceStop) {
                                splits[i] = {-1, 0, 0};
                                ++nDone;
                                continue;
                            }
                            int v0 = ct[3 * i], v1 = ct[3 * i + 1], v2 = ct[3 * i + 2];
                            Point3f p0 = pts[v0], p1 = pts[v1], p2 = pts[v2];
                            Float d01 = metric(p0, p1), d12 = metric(p1, p2),
                                  d20 = metric(p2, p0);
                            if (!std::isfinite(d01) || !std::isfinite(d12) ||
                                !std::isfinite(d20) ||
                                (d01 < maxLimit && d12 < maxLimit && d20 < maxLimit)) {
                                splits[i] = {-1, 0, 0};
                                ++nDone;
                            } else {
                                int e0, e1, e2;
                                Float dMax;
                                if (d01 > d12) {
                                    if (d01 > d20) {
                                        e0 = v0; e1 = v1; e2 = v2; dMax = d01;
                                    } else {
                                        e0 = v2; e1 = v0; e2 = v1; dMax = d20;
                                    }
                                } else {
                                    if (d12 > d20) {
                                        e0 = v1; e1 = v2; e2 = v0; dMax = d12;
                                    } else {
                                        e0 = v2; e1 = v0; e2 = v1; dMax = d20;
                                    }
                                }
                                Point3f pMid = (pts[e0] + pts[e1]) * Float(0.5);
                                Float da = metric(pts[e0], pMid),
                                      db = metric(pMid, pts[e1]);
                                if (!(da < dMax && db < dMax)) {
                                    splits[i] = {-1, 0, 0};
                                    ++nDone;
                                } else {
                                    splits[i] = {e0, e1, e2};
                                    ++nSpl;
                                }
                            }
                        }
                        chunkDone[c] = nDone;
                        chunkSplit[c] = nSpl;
                    });

                    std::vector<size_t> doneOff(nChunks), splitOff(nChunks);
                    size_t totalDone = 0, totalSplit = 0;
                    for (int c = 0; c < nChunks; ++c) {
                        doneOff[c] = totalDone;
                        splitOff[c] = totalSplit;
                        totalDone += chunkDone[c];
                        totalSplit += chunkSplit[c];
                    }

                    // Step 2: Parallel emit finished triangles
                    if (totalDone > 0) {
                        size_t baseOut = outputMesh.triIndices.size();
                        outputMesh.triIndices.resize(baseOut + 3 * totalDone);
                        int *outIdx = outputMesh.triIndices.data() + baseOut;
                        int *outFaceIdx = nullptr;
                        const int *curFaceData =
                            hasFaceIndices ? curFaceIndices.data() : nullptr;
                        if (hasFaceIndices) {
                            size_t baseFaceOut = outputMesh.triFaceIndices.size();
                            outputMesh.triFaceIndices.resize(baseFaceOut + totalDone);
                            outFaceIdx = outputMesh.triFaceIndices.data() + baseFaceOut;
                        }
                        ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
                            if (chunkDone[c] == 0)
                                return;
                            size_t s = chunkStart[c], e = chunkStart[c + 1];
                            int *dst = outIdx + 3 * doneOff[c];
                            int *fdst = outFaceIdx ? outFaceIdx + doneOff[c] : nullptr;
                            for (size_t i = s; i < e; ++i) {
                                if (splits[i].e0 < 0) {
                                    dst[0] = ct[3 * i];
                                    dst[1] = ct[3 * i + 1];
                                    dst[2] = ct[3 * i + 2];
                                    dst += 3;
                                    if (fdst)
                                        *fdst++ = curFaceData[i];
                                }
                            }
                        });
                    }

                    if (totalSplit == 0)
                        break;

                    // Step 3a: Parallel lock-free edge claim into EdgeSplitMap
                    edgeSplit.EnsureCapacityFor(totalSplit);
                    splitSlots.resize(nCur);
                    std::vector<std::vector<NewEdgeRec>> chunkNewEdges(nChunks);
                    ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
                        if (chunkSplit[c] == 0)
                            return;
                        size_t s = chunkStart[c], e = chunkStart[c + 1];
                        auto &localNew = chunkNewEdges[c];
                        localNew.reserve(chunkSplit[c]);
                        for (size_t i = s; i < e; ++i) {
                            const SplitTri &st = splits[i];
                            if (st.e0 < 0)
                                continue;
                            size_t slotIdx = 0;
                            if (edgeSplit.ClaimEdge(st.e0, st.e1, &slotIdx)) {
                                int a = st.e0, b = st.e1;
                                if (a > b)
                                    std::swap(a, b);
                                localNew.push_back({a, b, slotIdx});
                            }
                            splitSlots[i] = slotIdx;
                        }
                    });

                    // Step 3b: Deterministically sort new edges by canonical endpoint pair
                    // & compute midpoints in parallel
                    size_t totalNewVerts = 0;
                    for (int c = 0; c < nChunks; ++c)
                        totalNewVerts += chunkNewEdges[c].size();
                    std::vector<NewEdgeRec> allNewEdges;
                    allNewEdges.reserve(totalNewVerts);
                    for (int c = 0; c < nChunks; ++c)
                        allNewEdges.insert(allNewEdges.end(), chunkNewEdges[c].begin(),
                                           chunkNewEdges[c].end());
                    std::sort(allNewEdges.begin(), allNewEdges.end(),
                              [](const NewEdgeRec &a, const NewEdgeRec &b) {
                                  if (a.e0 != b.e0)
                                      return a.e0 < b.e0;
                                  return a.e1 < b.e1;
                              });
                    edgeSplit.count += totalNewVerts;
                    size_t baseVert = outputMesh.p.size();
                    const bool hasN = !outputMesh.n.empty();
                    const bool hasUV = !outputMesh.uv.empty();
                    outputMesh.p.resize(baseVert + totalNewVerts);
                    if (hasN)
                        outputMesh.n.resize(baseVert + totalNewVerts);
                    if (hasUV)
                        outputMesh.uv.resize(baseVert + totalNewVerts);

                    if (totalNewVerts > 0) {
                        Point3f *pData = outputMesh.p.data();
                        Normal3f *nData = hasN ? outputMesh.n.data() : nullptr;
                        Point2f *uvData = hasUV ? outputMesh.uv.data() : nullptr;
                        EdgeSplitMap::Slot *mapSlots = edgeSplit.slots.get();
                        const NewEdgeRec *neData = allNewEdges.data();
                        ParallelFor(0, int64_t(totalNewVerts),
                                    [&](int64_t start, int64_t end) {
                                        for (int64_t k = start; k < end; ++k) {
                                            int32_t vmid =
                                                int32_t(baseVert + size_t(k));
                                            const NewEdgeRec &ne = neData[k];
                                            mapSlots[ne.slotIdx].val = vmid;
                                            pData[vmid] =
                                                (pData[ne.e0] + pData[ne.e1]) * 0.5f;
                                            if (hasN) {
                                                Normal3f nn =
                                                    nData[ne.e0] + nData[ne.e1];
                                                Float l2 = LengthSquared(nn);
                                                if (l2 > 0)
                                                    nn /= std::sqrt(l2);
                                                nData[vmid] = nn;
                                            }
                                            if (hasUV)
                                                uvData[vmid] =
                                                    (uvData[ne.e0] + uvData[ne.e1]) *
                                                    0.5f;
                                        }
                                    });
                    }

                    // Step 4: Parallel emit child triangles into nextTris
                    nextTris.resize(6 * totalSplit);
                    int *nextData = nextTris.data();
                    int *nextFaceData = nullptr;
                    const int *curFaceData =
                        hasFaceIndices ? curFaceIndices.data() : nullptr;
                    if (hasFaceIndices) {
                        nextFaceIndices.resize(2 * totalSplit);
                        nextFaceData = nextFaceIndices.data();
                    }
                    const EdgeSplitMap::Slot *mapSlots = edgeSplit.slots.get();
                    ParallelFor(0, int64_t(nChunks), [&](int64_t c) {
                        if (chunkSplit[c] == 0)
                            return;
                        size_t s = chunkStart[c], e = chunkStart[c + 1];
                        int *dst = nextData + 6 * splitOff[c];
                        int *fdst = nextFaceData ? nextFaceData + 2 * splitOff[c] : nullptr;
                        for (size_t i = s; i < e; ++i) {
                            const SplitTri &st = splits[i];
                            if (st.e0 < 0)
                                continue;
                            split[i] = 1;
                            int vmid = mapSlots[splitSlots[i]].val;
                            dst[0] = st.e0;
                            dst[1] = vmid;
                            dst[2] = st.e2;
                            dst[3] = vmid;
                            dst[4] = st.e1;
                            dst[5] = st.e2;
                            dst += 6;
                            if (fdst) {
                                int fi = curFaceData[i];
                                fdst[0] = fi;
                                fdst[1] = fi;
                                fdst += 2;
                            }
                        }
                    });
                    curTris.swap(nextTris);
                    if (hasFaceIndices)
                        curFaceIndices.swap(nextFaceIndices);
                    ++level;
                }
            }
        }
        oldTriIndices.clear();
        oldTriIndices.shrink_to_fit();

        // If all leaves are at the same depth, both orders already agree.
        // Release the edge map and the frontier before allocating the result.
        if (!levels.empty() && levels.back().nextFace != 0) {
            std::vector<int> leaves, faces;
            leaves.swap(outputMesh.triIndices);
            faces.swap(outputMesh.triFaceIndices);
            outputMesh.triIndices.reserve(leaves.size());
            outputMesh.triFaceIndices.reserve(faces.size());
            auto emit = [&](auto &self, size_t depth) -> void {
                RefinementLevel &level = levels[depth];
                if (level.split[level.nextNode++]) {
                    self(self, depth + 1);
                    self(self, depth + 1);
                } else {
                    size_t face = level.nextFace++;
                    for (int k = 0; k < 3; ++k)
                        outputMesh.triIndices.push_back(leaves[3 * face + k]);
                    if (hasFaceIndices)
                        outputMesh.triFaceIndices.push_back(faces[face]);
                }
            };
            for (size_t i = 0; i < nOldTris; ++i)
                emit(emit, 0);
            DCHECK_EQ(outputMesh.triIndices.size(), leaves.size());
        }
        levels.clear();

        // Displace
        displace(outputMesh.p.data(), outputMesh.n.data(), outputMesh.uv.data(),
                 outputMesh.p.size());

        // Deterministic normal recomputation: parallel face normal compute + strict
        // face-index order reduction + parallel vertex normalize.
        {
            size_t nv = outputMesh.p.size();
            const int *idx = outputMesh.triIndices.data();
            const Point3f *pts = outputMesh.p.data();
            size_t nTris = outputMesh.triIndices.size() / 3;
            outputMesh.n.assign(nv, Normal3f(0, 0, 0));
            Normal3f *norms = outputMesh.n.data();
            if (nTris >= 16384 && RunningThreads() > 1) {
                std::vector<Normal3f> faceNormals(nTris, Normal3f(0, 0, 0));
                Normal3f *fnPtr = faceNormals.data();
                ParallelFor(0, int64_t(nTris),
                            [idx, pts, fnPtr](int64_t start, int64_t end) {
                                for (int64_t t = start; t < end; ++t) {
                                    int v0 = idx[3 * t], v1 = idx[3 * t + 1],
                                        v2 = idx[3 * t + 2];
                                    Vector3f v10 = pts[v1] - pts[v0];
                                    Vector3f v21 = pts[v2] - pts[v1];
                                    Normal3f vn(Cross(v10, v21));
                                    Float l2 = LengthSquared(vn);
                                    if (l2 > 0) {
                                        vn /= std::sqrt(l2);
                                        fnPtr[t] = vn;
                                    }
                                }
                            });
                for (size_t t = 0; t < nTris; ++t) {
                    const Normal3f &vn = fnPtr[t];
                    if (vn.x != 0 || vn.y != 0 || vn.z != 0) {
                        norms[idx[3 * t]] += vn;
                        norms[idx[3 * t + 1]] += vn;
                        norms[idx[3 * t + 2]] += vn;
                    }
                }
            } else {
                size_t nIdx = nTris * 3;
                for (size_t i = 0; i < nIdx; i += 3) {
                    int v0 = idx[i], v1 = idx[i + 1], v2 = idx[i + 2];
                    Vector3f v10 = pts[v1] - pts[v0];
                    Vector3f v21 = pts[v2] - pts[v1];
                    Normal3f vn(Cross(v10, v21));
                    Float l2 = LengthSquared(vn);
                    if (l2 > 0) {
                        vn /= std::sqrt(l2);
                        norms[v0] += vn;
                        norms[v1] += vn;
                        norms[v2] += vn;
                    }
                }
            }
            if (nv >= 16384 && RunningThreads() > 1) {
                ParallelFor(0, int64_t(nv), [norms](int64_t start, int64_t end) {
                    for (int64_t i = start; i < end; ++i) {
                        Float l2 = LengthSquared(norms[i]);
                        if (l2 > 0)
                            norms[i] /= std::sqrt(l2);
                    }
                });
            } else {
                for (size_t i = 0; i < nv; ++i) {
                    Float l2 = LengthSquared(norms[i]);
                    if (l2 > 0)
                        norms[i] /= std::sqrt(l2);
                }
            }
        }

        return outputMesh;
    }

    // TriQuadMesh Private Methods
    template <typename Metric>
    void Refine(Metric &&metric, Float maxLimit, int v0, int v1, int v2,
                EdgeSplitMap &edgeSplit, int depth = 0) {
        static constexpr int kMaxSubdivDepth = 32;
        while (true) {
            Point3f p0 = p[v0], p1 = p[v1], p2 = p[v2];
            Float d01 = metric(p0, p1), d12 = metric(p1, p2), d20 = metric(p2, p0);

            if (depth >= kMaxSubdivDepth || maxLimit <= 0 || !std::isfinite(maxLimit) ||
                !std::isfinite(d01) || !std::isfinite(d12) || !std::isfinite(d20) ||
                (d01 < maxLimit && d12 < maxLimit && d20 < maxLimit)) {
                triIndices.push_back(v0);
                triIndices.push_back(v1);
                triIndices.push_back(v2);
                return;
            }

            // order so that the first two vertices have the longest edge
            int e0, e1, e2;
            Float dMax;
            if (d01 > d12) {
                if (d01 > d20) {
                    e0 = v0; e1 = v1; e2 = v2; dMax = d01;
                } else {
                    e0 = v2; e1 = v0; e2 = v1; dMax = d20;
                }
            } else {
                if (d12 > d20) {
                    e0 = v1; e1 = v2; e2 = v0; dMax = d12;
                } else {
                    e0 = v2; e1 = v0; e2 = v1; dMax = d20;
                }
            }

            // Single-probe lookup/insert for split edge
            auto [vmid, inserted] = edgeSplit.FindOrInsert(e0, e1, int(p.size()));
            if (inserted) {
                p.push_back((p[e0] + p[e1]) * 0.5f);
                if (!n.empty()) {
                    Normal3f nn = n[e0] + n[e1];
                    Float l2 = LengthSquared(nn);
                    if (l2 > 0)
                        nn /= std::sqrt(l2);
                    n.push_back(nn);
                }
                if (!uv.empty())
                    uv.push_back((uv[e0] + uv[e1]) * 0.5f);
            }

            // Guard against degenerate non-shortening edges
            Float da = metric(p[e0], p[vmid]);
            Float db = metric(p[vmid], p[e1]);
            if (!(da < dMax && db < dMax)) {
                triIndices.push_back(v0);
                triIndices.push_back(v1);
                triIndices.push_back(v2);
                return;
            }

            Refine(metric, maxLimit, e0, vmid, e2, edgeSplit, depth + 1);
            // Tail-call recurse on second child
            v0 = vmid;
            v1 = e1;
            v2 = e2;
            ++depth;
        }
    }
};

bool WritePLY(std::string filename, pstd::span<const int> triIndices,
              pstd::span<const int> quadIndices, pstd::span<const Point3f> p,
              pstd::span<const Normal3f> n, pstd::span<const Point2f> uv,
              pstd::span<const int> faceIndices);

}  // namespace pbrt

#endif  // PBRT_UTIL_MESH_H
