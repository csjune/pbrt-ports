// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/pstd.h>

#include <pbrt/util/check.h>
#include <pbrt/util/memory.h>

#include <cstdint>

namespace pstd {

namespace pmr {

memory_resource::~memory_resource() {}

class NewDeleteResource : public memory_resource {
    void *do_allocate(size_t size, size_t alignment) {
#if defined(PBRT_HAVE__ALIGNED_MALLOC)
        return _aligned_malloc(size, alignment);
#elif defined(PBRT_HAVE_POSIX_MEMALIGN)
        void *ptr;
        if (alignment < sizeof(void *))
            return malloc(size);
        if (posix_memalign(&ptr, alignment, size) != 0)
            ptr = nullptr;
        return ptr;
#else
        return memalign(alignment, size);
#endif
    }

    void do_deallocate(void *ptr, size_t bytes, size_t alignment) {
        if (!ptr)
            return;
#if defined(PBRT_HAVE__ALIGNED_MALLOC)
        _aligned_free(ptr);
#else
        free(ptr);
#endif
    }

    bool do_is_equal(const memory_resource &other) const noexcept {
        return this == &other;
    }
};

static NewDeleteResource *ndr;

memory_resource *new_delete_resource() noexcept {
    if (!ndr)
        ndr = new NewDeleteResource;
    return ndr;
}

static memory_resource *defaultMemoryResource = new_delete_resource();

memory_resource *set_default_resource(memory_resource *r) noexcept {
    memory_resource *orig = defaultMemoryResource;
    defaultMemoryResource = r;
    return orig;
}

memory_resource *get_default_resource() noexcept {
    return defaultMemoryResource;
}

void *monotonic_buffer_resource::do_allocate(size_t bytes, size_t align) {
#ifndef NDEBUG
    // Ensures that the monotonic_buffer_resource is used in the same
    // thread that originally created it. This is an attempt to catch race
    // conditions, since the class is, by design, not thread safe. Note
    // that this CHECK effectively assumes that these are being allocated
    // via something like ThreadLocal; there are perfectly reasonably ways
    // of allocating these in one thread and using them in another thread,
    // so this is tied to pbrt's current usage of them...
    //
    // (... and commented out since InternCache uses a single
    // monotonic_buffer_resource across multiple threads but protects its
    // use with a mutex.)
    //
    //CHECK(constructTID == std::this_thread::get_id());
#endif

    if (bytes > block_size)
        // We've got a big allocation; let the current block be so that
        // smaller allocations have a chance at using up more of it.
        return upstream->allocate(bytes, align);

    if (align == 0)
        align = 1;

    auto alignPos = [align](const block *b, size_t pos) -> size_t {
        uintptr_t addr = reinterpret_cast<uintptr_t>(b->ptr) + pos;
        size_t rem = addr % align;
        return rem ? pos + (align - rem) : pos;
    };

    size_t alignedPos = current ? alignPos(current, current_pos) : 0;
    if (!current || alignedPos + bytes > current->size) {
        size_t allocSize = block_size;
        if (bytes + align - 1 > allocSize)
            allocSize = bytes + align - 1;
        current = allocate_block(allocSize);
        alignedPos = alignPos(current, 0);
    }

    void *ptr = static_cast<char *>(current->ptr) + alignedPos;
    DCHECK_EQ(0u, reinterpret_cast<uintptr_t>(ptr) % align);
    current_pos = alignedPos + bytes;
    return ptr;
}

}  // namespace pmr

}  // namespace pstd
