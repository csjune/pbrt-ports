// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/memory.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/rng.h>

#include <cstdint>
#include <map>
#include <set>
#include <string>

using namespace pbrt;

TEST(Optional, Basics) {
    pstd::optional<int> opt;

    EXPECT_FALSE(opt.has_value());

    opt = 1;
    EXPECT_TRUE(opt.has_value());
    EXPECT_TRUE((bool)opt);
    EXPECT_EQ(1, opt.value());
    EXPECT_EQ(1, *opt);

    opt.reset();
    EXPECT_FALSE(opt.has_value());
    EXPECT_FALSE((bool)opt);
    EXPECT_EQ(2, opt.value_or(2));
    opt = 1;
    EXPECT_EQ(1, opt.value_or(2));

    int x = 3;
    opt.reset();
    opt = std::move(x);
    EXPECT_TRUE(opt.has_value());
    EXPECT_EQ(3, opt.value());
}

struct AliveCounter {
    AliveCounter() { ++nAlive; }
    AliveCounter(const AliveCounter &c) { ++nAlive; }
    AliveCounter(AliveCounter &&c) { ++nAlive; }
    AliveCounter &operator=(const AliveCounter &c) {
        ++nAlive;
        return *this;
    }
    AliveCounter &operator=(AliveCounter &&c) {
        ++nAlive;
        return *this;
    }
    ~AliveCounter() { --nAlive; }

    static int nAlive;
};

int AliveCounter::nAlive;

TEST(Optional, RunDestructors) {
    AliveCounter::nAlive = 0;

    pstd::optional<AliveCounter> opt;
    EXPECT_EQ(0, AliveCounter::nAlive);

    opt = AliveCounter();
    EXPECT_EQ(1, AliveCounter::nAlive);

    opt = AliveCounter();
    EXPECT_EQ(1, AliveCounter::nAlive);

    opt.reset();
    EXPECT_EQ(0, AliveCounter::nAlive);

    {
        pstd::optional<AliveCounter> opt2 = AliveCounter();
        EXPECT_EQ(1, AliveCounter::nAlive);
    }
    EXPECT_EQ(0, AliveCounter::nAlive);

    {
        AliveCounter ac2;
        EXPECT_EQ(1, AliveCounter::nAlive);

        opt.reset();
        EXPECT_EQ(1, AliveCounter::nAlive);

        opt = std::move(ac2);
        EXPECT_EQ(2, AliveCounter::nAlive);
    }
    EXPECT_EQ(1, AliveCounter::nAlive);

    opt.reset();
    EXPECT_EQ(0, AliveCounter::nAlive);

    {
        AliveCounter ac2;
        EXPECT_EQ(1, AliveCounter::nAlive);
        pstd::optional<AliveCounter> opt2(std::move(ac2));
        EXPECT_EQ(2, AliveCounter::nAlive);

        opt2.reset();
        EXPECT_EQ(1, AliveCounter::nAlive);
    }
    EXPECT_EQ(0, AliveCounter::nAlive);
}

class TrackingResource : public pstd::pmr::memory_resource {
  public:
    void *do_allocate(size_t bytes, size_t alignment) {
        void *ptr = pstd::pmr::new_delete_resource()->allocate(bytes, alignment);
        allocs[ptr] = Allocation{bytes, alignment};
        return ptr;
    }

    void do_deallocate(void *ptr, size_t bytes, size_t alignment) {
        auto iter = allocs.find(ptr);
        ASSERT_TRUE(iter != allocs.end());
        ASSERT_EQ(iter->second.bytes, bytes);
        ASSERT_EQ(iter->second.alignment, alignment);
        allocs.erase(iter);
        pstd::pmr::new_delete_resource()->deallocate(ptr, bytes, alignment);
    }

    bool do_is_equal(const memory_resource &other) const noexcept {
        return &other == this;
    }

    struct Allocation {
        size_t bytes, alignment;
    };
    std::map<void *, Allocation> allocs;
};

TEST(MonotonicBufferResource, NoOverlap) {
    TrackingResource tr;
    pstd::pmr::monotonic_buffer_resource mb(1024, &tr);
    Allocator alloc(&mb);
    RNG rng;
    struct Span {
        char *ptr;
        size_t size;
    };
    std::vector<Span> spans;

    for (int i = 0; i < 10000; ++i) {
        size_t size;
        if (rng.Uniform<Float>() < .5f)
            size = 1 << rng.Uniform<int>(12);
        else
            size = rng.Uniform<int>(2048);

        char *p = (char *)alloc.allocate_bytes(size);
        if (size == 0) {
            EXPECT_EQ(nullptr, p);
            continue;
        }
        ASSERT_NE(nullptr, p);
        // O(n^2)...
        for (const Span &s : spans)
            EXPECT_TRUE(p >= s.ptr + s.size || p + size <= s.ptr);
        spans.push_back(Span{p, size});
    }
    for (const Span &s : spans)
        alloc.deallocate_bytes(s.ptr, s.size);
    mb.release();
    EXPECT_TRUE(tr.allocs.empty());
}

TEST(MonotonicBufferResource, Alignment) {
    pstd::pmr::monotonic_buffer_resource mb(4096);
    Allocator alloc(&mb);
    const size_t alignments[] = {1, 2, 4, 8, 16, 32, 64, 128, 256};
    for (int iter = 0; iter < 64; ++iter) {
        // Interleave odd-sized allocations to force misalignment without proper address rounding.
        void *pad = alloc.allocate_bytes((iter % 15) + 1, 1);
        ASSERT_NE(pad, nullptr);
        for (size_t align : alignments) {
            size_t sz = align + (iter % 7);
            void *p = alloc.allocate_bytes(sz, align);
            ASSERT_NE(p, nullptr);
            EXPECT_EQ(0u, reinterpret_cast<uintptr_t>(p) % align)
                << "iter=" << iter << " align=" << align << " sz=" << sz;
        }
    }
    // Edge case: bytes == block_size with alignment > alignof(block)
    void *big = alloc.allocate_bytes(4096, 256);
    ASSERT_NE(big, nullptr);
    EXPECT_EQ(0u, reinterpret_cast<uintptr_t>(big) % 256);
}

TEST(MonotonicBufferResource, BlockRolloverAndRelease) {
    TrackingResource upstream;
    {
        pstd::pmr::monotonic_buffer_resource arena(128, &upstream);
        EXPECT_EQ(&upstream, arena.upstream_resource());
        EXPECT_TRUE(arena == arena);
        EXPECT_TRUE(arena != upstream);
        for (int pass = 0; pass < 2; ++pass) {
            // Only 16 bytes remain before the 17-byte request. The next
            // request consumes a full block plus any alignment padding.
            auto a = static_cast<unsigned char *>(arena.allocate(112, 1));
            auto b = static_cast<unsigned char *>(arena.allocate(17, 32));
            auto c = static_cast<unsigned char *>(arena.allocate(128, 256));
            ASSERT_NE(nullptr, a);
            ASSERT_NE(nullptr, b);
            ASSERT_NE(nullptr, c);
            EXPECT_EQ(0u, reinterpret_cast<uintptr_t>(b) % 32);
            EXPECT_EQ(0u, reinterpret_cast<uintptr_t>(c) % 256);
            ASSERT_EQ(3u, upstream.allocs.size());
            for (int i = 0; i < 112; ++i)
                a[i] = 1;
            for (int i = 0; i < 17; ++i)
                b[i] = 2;
            for (int i = 0; i < 128; ++i)
                c[i] = 3;
            // Oversized allocations go directly to the upstream resource.
            void *large = arena.allocate(257, 512);
            ASSERT_NE(nullptr, large);
            EXPECT_EQ(0u, reinterpret_cast<uintptr_t>(large) % 512);
            EXPECT_EQ(4u, upstream.allocs.size());
            arena.deallocate(large, 257, 512);
            EXPECT_EQ(3u, upstream.allocs.size());
            for (int i = 0; i < 112; ++i)
                EXPECT_EQ(1, a[i]);
            for (int i = 0; i < 17; ++i)
                EXPECT_EQ(2, b[i]);
            for (int i = 0; i < 128; ++i)
                EXPECT_EQ(3, c[i]);
            if (pass == 0) {
                arena.release();
                EXPECT_TRUE(upstream.allocs.empty());
                arena.release();
                EXPECT_TRUE(upstream.allocs.empty());
            }
        }
    }
    EXPECT_TRUE(upstream.allocs.empty());
}

TEST(Memory, AllocationHighWaterMarkAndScratchMove) {
    TrackedMemoryResource memory;
    EXPECT_TRUE(memory == memory);
    EXPECT_FALSE(memory == *pstd::pmr::new_delete_resource());
    EXPECT_EQ(0u, memory.CurrentAllocatedBytes());
    void *a = memory.allocate(64, 32);
    void *b = memory.allocate(128, 64);
    EXPECT_EQ(192u, memory.CurrentAllocatedBytes());
    memory.deallocate(b, 128, 64);
    EXPECT_EQ(64u, memory.CurrentAllocatedBytes());
    EXPECT_EQ(192u, memory.MaxAllocatedBytes());
    memory.deallocate(a, 64, 32);
    EXPECT_EQ(0u, memory.CurrentAllocatedBytes());
    EXPECT_EQ(192u, memory.MaxAllocatedBytes());

    ScratchBuffer small(16), other(128);
    auto *first = small.Alloc<int>(17);
    auto *bytes = static_cast<uint8_t *>(small.Alloc(256, 8));
    bytes[255] = 123;
    other = std::move(small);
    auto *next = other.Alloc<int>(23);
    EXPECT_EQ(17, *first);
    EXPECT_EQ(123, bytes[255]);
    EXPECT_EQ(23, *next);
    other.Reset();
    EXPECT_EQ(29, *other.Alloc<int>(29));
}
