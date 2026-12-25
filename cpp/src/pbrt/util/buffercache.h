// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_BUFFERCACHE_H
#define PBRT_UTIL_BUFFERCACHE_H

#include <pbrt/pbrt.h>

#include <pbrt/util/check.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/print.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/stats.h>
#include <pbrt/util/vecmath.h>

#include <atomic>
#include <cstring>
#include <mutex>
#include <shared_mutex>
#include <string>
#include <unordered_set>

namespace pbrt {

STAT_MEMORY_COUNTER("Memory/Redundant vertex and index buffers", redundantBufferBytes);
STAT_PERCENT("Geometry/Buffer cache hits", nBufferCacheHits, nBufferCacheLookups);

// BufferCache Definition
template <typename T>
class BufferCache {
  public:
    // BufferCache Public Methods
    const T *LookupOrAdd(pstd::span<const T> buf, Allocator alloc) {
        ++nBufferCacheLookups;
        // Return pointer to data if _buf_ contents are already in the cache
        Buffer lookupBuffer(buf.data(), buf.size());
        int shardIndex = uint32_t(lookupBuffer.hash) >> (32 - logShards);
        DCHECK(shardIndex >= 0 && shardIndex < nShards);
        mutex[shardIndex].lock_shared();
        if (auto iter = cache[shardIndex].find(lookupBuffer);
            iter != cache[shardIndex].end()) {
            iter->Retain();
            const T *ptr = iter->ptr;
            mutex[shardIndex].unlock_shared();
            DCHECK(std::memcmp(buf.data(), ptr, buf.size() * sizeof(T)) == 0);
            ++nBufferCacheHits;
            redundantBufferBytes += buf.size() * sizeof(T);
            return ptr;
        }

        // Add _buf_ contents to cache and return pointer to cached copy
        mutex[shardIndex].unlock_shared();
        T *ptr = alloc.allocate_object<T>(buf.size());
        if constexpr (std::is_trivially_copyable_v<T>) {
            if (!buf.empty())
                std::memcpy(ptr, buf.data(), buf.size() * sizeof(T));
        } else {
            std::copy(buf.begin(), buf.end(), ptr);
        }
        mutex[shardIndex].lock();
        // Handle the case of another thread adding the buffer first
        if (auto iter = cache[shardIndex].find(lookupBuffer);
            iter != cache[shardIndex].end()) {
            iter->Retain();
            const T *cachePtr = iter->ptr;
            mutex[shardIndex].unlock();
            alloc.deallocate_object(ptr, buf.size());
            ++nBufferCacheHits;
            redundantBufferBytes += buf.size() * sizeof(T);
            return cachePtr;
        }

        cache[shardIndex].emplace(ptr, buf.size(), lookupBuffer.hash, alloc);
        bytesUsed += buf.size() * sizeof(T);
        mutex[shardIndex].unlock();
        return ptr;
    }

    size_t BytesUsed() const { return bytesUsed; }

    // Balance a position lookup after the last use by this mesh. Other triangle
    // and bilinear-patch meshes can still own the same allocation. Never leave
    // a freed key in the content-addressed cache, even during parallel BLAS builds.
    void ReleasePositions(const Point3f *ptr, size_t count) {
        static_assert(std::is_same_v<T, Point3f>);
        Buffer key(ptr, count);
        int shard = uint32_t(key.hash) >> (32 - logShards);
        std::unique_lock lock(mutex[shard]);
        auto iter = cache[shard].find(key);
        CHECK(iter != cache[shard].end() && iter->ptr == ptr);
        if (--iter->owners != 0)
            return;
        Allocator alloc = iter->alloc;
        cache[shard].erase(iter);
        bytesUsed -= count * sizeof(T);
        lock.unlock();
        alloc.deallocate_object(const_cast<T *>(ptr), count);
    }

  private:
    // BufferCache::Buffer Definition
    struct PositionOwners {
        explicit PositionOwners(Allocator alloc) : alloc(alloc) {}
        void Retain() const { owners.fetch_add(1, std::memory_order_relaxed); }
        Allocator alloc;
        mutable std::atomic<size_t> owners{1};
    };
    struct Permanent {
        explicit Permanent(Allocator) {}
        void Retain() const {}
    };
    using Owners = std::conditional_t<std::is_same_v<T, Point3f>, PositionOwners, Permanent>;
    struct Buffer : Owners {
        // BufferCache::Buffer Public Methods
        Buffer(const T *ptr, size_t size) : Buffer(ptr, size, HashBuffer(ptr, size), {}) {}
        Buffer(const T *ptr, size_t size, size_t hash, Allocator alloc)
            : Owners(alloc), ptr(ptr), size(size), hash(hash) {}

        bool operator==(const Buffer &b) const {
            return size == b.size && hash == b.hash &&
                   std::memcmp(ptr, b.ptr, size * sizeof(T)) == 0;
        }

        const T *ptr = nullptr;
        size_t size = 0, hash;
    };

    // BufferCache::BufferHasher Definition
    struct BufferHasher {
        size_t operator()(const Buffer &b) const { return b.hash; }
    };

    // BufferCache Private Members
    static constexpr int logShards = 6;
    static constexpr int nShards = 1 << logShards;
    std::shared_mutex mutex[nShards];
    std::unordered_set<Buffer, BufferHasher> cache[nShards];
    std::atomic<size_t> bytesUsed{};
};

// BufferCache Global Declarations
extern BufferCache<int> *intBufferCache;
extern BufferCache<Point2f> *point2BufferCache;
extern BufferCache<Point3f> *point3BufferCache;
extern BufferCache<Vector3f> *vector3BufferCache;
extern BufferCache<Normal3f> *normal3BufferCache;

void InitBufferCaches();

}  // namespace pbrt

#endif  // PBRT_UTIL_BUFFERCACHE_H
