// SPDX-License-Identifier: Apache-2.0

#ifndef PBRT_CPU_BVH_INTERNAL_H
#define PBRT_CPU_BVH_INTERNAL_H

#include <pbrt/util/check.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <memory>

namespace pbrt::bvh {

// A leaf can use all 28 bits for its count. Child links reserve the last ID
// for the root task's missing parent.
inline constexpr uint32_t kIndexMask = 0x0fffffffu;
inline constexpr uint32_t kInvalidIndex = kIndexMask;

inline uint32_t CheckedNodeIndex(uint32_t index) {
    CHECK_LT(index, kInvalidIndex);
    return index;
}

inline uint32_t CheckedLeafCount(size_t count) {
    CHECK_GT(count, 0u);
    CHECK_LE(count, kIndexMask);
    return uint32_t(count);
}

// Reserve once per multi-hit node, before pushing up to eight children.
template <typename T>
class TraversalStack {
  public:
    TraversalStack() = default;
    TraversalStack(const TraversalStack &) = delete;
    TraversalStack &operator=(const TraversalStack &) = delete;

    void ReserveChildren(int sp) {
        if (sp + 8 > capacity) [[unlikely]]
            Grow(sp);
    }

    T &operator[](int i) { return items[i]; }

  private:
    [[gnu::cold, gnu::noinline]] void Grow(int sp) {
        std::unique_ptr<T[]> next(new T[2 * capacity]);
        std::copy_n(items, sp, next.get());
        overflow = std::move(next);
        items = overflow.get();
        capacity *= 2;
    }

    T local[256];
    T *items = local;
    int capacity = 256;
    std::unique_ptr<T[]> overflow;
};

}  // namespace pbrt::bvh

#endif  // PBRT_CPU_BVH_INTERNAL_H
