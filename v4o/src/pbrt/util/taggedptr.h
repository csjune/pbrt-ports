// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_TAGGEDPTR_H
#define PBRT_UTIL_TAGGEDPTR_H

#include <pbrt/pbrt.h>
#include <pbrt/util/check.h>
#include <pbrt/util/containers.h>
#include <pbrt/util/print.h>

#include <algorithm>
#include <string>
#include <type_traits>

namespace pbrt {

namespace detail {

#if defined(_MSC_VER) && !defined(__clang__) && !defined(PBRT_IS_GPU_CODE)
#define PBRT_TAGGEDPTR_UNREACHABLE() __assume(0)
#elif defined(__GNUC__) || defined(__clang__) || defined(PBRT_IS_GPU_CODE)
#define PBRT_TAGGEDPTR_UNREACHABLE() __builtin_unreachable()
#else
#define PBRT_TAGGEDPTR_UNREACHABLE() LOG_FATAL("Invalid TaggedPointer tag")
#endif

template <size_t I, typename... Ts>
struct NthType {
    using type = void;
};

template <typename T, typename... Ts>
struct NthType<0, T, Ts...> {
    using type = T;
};

template <size_t I, typename T, typename... Ts>
struct NthType<I, T, Ts...> : NthType<I - 1, Ts...> {};

template <size_t I, typename... Ts>
using NthType_t = typename NthType<I, Ts...>::type;

// TaggedPointer Helper Templates
template <typename F, typename R, typename T>
PBRT_CPU_GPU R Dispatch(F &&func, const void *ptr, int index) {
    DCHECK_EQ(0, index);
    return func((const T *)ptr);
}

template <typename F, typename R, typename T>
PBRT_CPU_GPU R Dispatch(F &&func, void *ptr, int index) {
    DCHECK_EQ(0, index);
    return func((T *)ptr);
}

template <typename F, typename R, typename T0, typename T1>
PBRT_CPU_GPU R Dispatch(F &&func, const void *ptr, int index) {
    DCHECK_GE(index, 0);
    DCHECK_LT(index, 2);

    if (index == 0)
        return func((const T0 *)ptr);
    else
        return func((const T1 *)ptr);
}

template <typename F, typename R, typename T0, typename T1>
PBRT_CPU_GPU R Dispatch(F &&func, void *ptr, int index) {
    DCHECK_GE(index, 0);
    DCHECK_LT(index, 2);

    if (index == 0)
        return func((T0 *)ptr);
    else
        return func((T1 *)ptr);
}

template <typename F, typename R, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) >= 3 &&
                                                sizeof...(Ts) <= 16)>>
PBRT_CPU_GPU R Dispatch(F &&func, const void *ptr, int index) {
    constexpr size_t N = sizeof...(Ts);
    DCHECK_GE(index, 0);
    DCHECK_LT(index, static_cast<int>(N));

    switch (index) {
    case 0:
        return func((const NthType_t<0, Ts...> *)ptr);
    case 1:
        return func((const NthType_t<1, Ts...> *)ptr);
    case 2:
        return func((const NthType_t<2, Ts...> *)ptr);
    case 3:
        if constexpr (3 < N)
            return func((const NthType_t<3, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 4:
        if constexpr (4 < N)
            return func((const NthType_t<4, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 5:
        if constexpr (5 < N)
            return func((const NthType_t<5, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 6:
        if constexpr (6 < N)
            return func((const NthType_t<6, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 7:
        if constexpr (7 < N)
            return func((const NthType_t<7, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 8:
        if constexpr (8 < N)
            return func((const NthType_t<8, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 9:
        if constexpr (9 < N)
            return func((const NthType_t<9, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 10:
        if constexpr (10 < N)
            return func((const NthType_t<10, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 11:
        if constexpr (11 < N)
            return func((const NthType_t<11, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 12:
        if constexpr (12 < N)
            return func((const NthType_t<12, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 13:
        if constexpr (13 < N)
            return func((const NthType_t<13, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 14:
        if constexpr (14 < N)
            return func((const NthType_t<14, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 15:
        if constexpr (15 < N)
            return func((const NthType_t<15, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    default:
        PBRT_TAGGEDPTR_UNREACHABLE();
    }
}

template <typename F, typename R, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) >= 3 &&
                                                sizeof...(Ts) <= 16)>>
PBRT_CPU_GPU R Dispatch(F &&func, void *ptr, int index) {
    constexpr size_t N = sizeof...(Ts);
    DCHECK_GE(index, 0);
    DCHECK_LT(index, static_cast<int>(N));

    switch (index) {
    case 0:
        return func((NthType_t<0, Ts...> *)ptr);
    case 1:
        return func((NthType_t<1, Ts...> *)ptr);
    case 2:
        return func((NthType_t<2, Ts...> *)ptr);
    case 3:
        if constexpr (3 < N)
            return func((NthType_t<3, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 4:
        if constexpr (4 < N)
            return func((NthType_t<4, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 5:
        if constexpr (5 < N)
            return func((NthType_t<5, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 6:
        if constexpr (6 < N)
            return func((NthType_t<6, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 7:
        if constexpr (7 < N)
            return func((NthType_t<7, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 8:
        if constexpr (8 < N)
            return func((NthType_t<8, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 9:
        if constexpr (9 < N)
            return func((NthType_t<9, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 10:
        if constexpr (10 < N)
            return func((NthType_t<10, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 11:
        if constexpr (11 < N)
            return func((NthType_t<11, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 12:
        if constexpr (12 < N)
            return func((NthType_t<12, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 13:
        if constexpr (13 < N)
            return func((NthType_t<13, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 14:
        if constexpr (14 < N)
            return func((NthType_t<14, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 15:
        if constexpr (15 < N)
            return func((NthType_t<15, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    default:
        PBRT_TAGGEDPTR_UNREACHABLE();
    }
}

template <typename F, typename R, typename T0, typename T1, typename T2, typename T3,
          typename T4, typename T5, typename T6, typename T7, typename T8, typename T9,
          typename T10, typename T11, typename T12, typename T13, typename T14,
          typename T15, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) > 0)>>
PBRT_CPU_GPU R Dispatch(F &&func, const void *ptr, int index) {
    DCHECK_GE(index, 0);

    switch (index) {
    case 0:
        return func((const T0 *)ptr);
    case 1:
        return func((const T1 *)ptr);
    case 2:
        return func((const T2 *)ptr);
    case 3:
        return func((const T3 *)ptr);
    case 4:
        return func((const T4 *)ptr);
    case 5:
        return func((const T5 *)ptr);
    case 6:
        return func((const T6 *)ptr);
    case 7:
        return func((const T7 *)ptr);
    case 8:
        return func((const T8 *)ptr);
    case 9:
        return func((const T9 *)ptr);
    case 10:
        return func((const T10 *)ptr);
    case 11:
        return func((const T11 *)ptr);
    case 12:
        return func((const T12 *)ptr);
    case 13:
        return func((const T13 *)ptr);
    case 14:
        return func((const T14 *)ptr);
    case 15:
        return func((const T15 *)ptr);
    default:
        return Dispatch<F, R, Ts...>(std::forward<F>(func), ptr, index - 16);
    }
}

template <typename F, typename R, typename T0, typename T1, typename T2, typename T3,
          typename T4, typename T5, typename T6, typename T7, typename T8, typename T9,
          typename T10, typename T11, typename T12, typename T13, typename T14,
          typename T15, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) > 0)>>
PBRT_CPU_GPU R Dispatch(F &&func, void *ptr, int index) {
    DCHECK_GE(index, 0);

    switch (index) {
    case 0:
        return func((T0 *)ptr);
    case 1:
        return func((T1 *)ptr);
    case 2:
        return func((T2 *)ptr);
    case 3:
        return func((T3 *)ptr);
    case 4:
        return func((T4 *)ptr);
    case 5:
        return func((T5 *)ptr);
    case 6:
        return func((T6 *)ptr);
    case 7:
        return func((T7 *)ptr);
    case 8:
        return func((T8 *)ptr);
    case 9:
        return func((T9 *)ptr);
    case 10:
        return func((T10 *)ptr);
    case 11:
        return func((T11 *)ptr);
    case 12:
        return func((T12 *)ptr);
    case 13:
        return func((T13 *)ptr);
    case 14:
        return func((T14 *)ptr);
    case 15:
        return func((T15 *)ptr);
    default:
        return Dispatch<F, R, Ts...>(std::forward<F>(func), ptr, index - 16);
    }
}

template <typename F, typename R, typename T>
auto DispatchCPU(F &&func, const void *ptr, int index) {
    DCHECK_EQ(0, index);
    return func((const T *)ptr);
}

template <typename F, typename R, typename T>
auto DispatchCPU(F &&func, void *ptr, int index) {
    DCHECK_EQ(0, index);
    return func((T *)ptr);
}

template <typename F, typename R, typename T0, typename T1>
auto DispatchCPU(F &&func, const void *ptr, int index) {
    DCHECK_GE(index, 0);
    DCHECK_LT(index, 2);

    if (index == 0)
        return func((const T0 *)ptr);
    else
        return func((const T1 *)ptr);
}

template <typename F, typename R, typename T0, typename T1>
auto DispatchCPU(F &&func, void *ptr, int index) {
    DCHECK_GE(index, 0);
    DCHECK_LT(index, 2);

    if (index == 0)
        return func((T0 *)ptr);
    else
        return func((T1 *)ptr);
}

template <typename F, typename R, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) >= 3 &&
                                                sizeof...(Ts) <= 16)>>
auto DispatchCPU(F &&func, const void *ptr, int index) {
    constexpr size_t N = sizeof...(Ts);
    DCHECK_GE(index, 0);
    DCHECK_LT(index, static_cast<int>(N));

    switch (index) {
    case 0:
        return func((const NthType_t<0, Ts...> *)ptr);
    case 1:
        return func((const NthType_t<1, Ts...> *)ptr);
    case 2:
        return func((const NthType_t<2, Ts...> *)ptr);
    case 3:
        if constexpr (3 < N)
            return func((const NthType_t<3, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 4:
        if constexpr (4 < N)
            return func((const NthType_t<4, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 5:
        if constexpr (5 < N)
            return func((const NthType_t<5, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 6:
        if constexpr (6 < N)
            return func((const NthType_t<6, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 7:
        if constexpr (7 < N)
            return func((const NthType_t<7, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 8:
        if constexpr (8 < N)
            return func((const NthType_t<8, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 9:
        if constexpr (9 < N)
            return func((const NthType_t<9, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 10:
        if constexpr (10 < N)
            return func((const NthType_t<10, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 11:
        if constexpr (11 < N)
            return func((const NthType_t<11, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 12:
        if constexpr (12 < N)
            return func((const NthType_t<12, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 13:
        if constexpr (13 < N)
            return func((const NthType_t<13, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 14:
        if constexpr (14 < N)
            return func((const NthType_t<14, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 15:
        if constexpr (15 < N)
            return func((const NthType_t<15, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    default:
        PBRT_TAGGEDPTR_UNREACHABLE();
    }
}

template <typename F, typename R, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) >= 3 &&
                                                sizeof...(Ts) <= 16)>>
auto DispatchCPU(F &&func, void *ptr, int index) {
    constexpr size_t N = sizeof...(Ts);
    DCHECK_GE(index, 0);
    DCHECK_LT(index, static_cast<int>(N));

    switch (index) {
    case 0:
        return func((NthType_t<0, Ts...> *)ptr);
    case 1:
        return func((NthType_t<1, Ts...> *)ptr);
    case 2:
        return func((NthType_t<2, Ts...> *)ptr);
    case 3:
        if constexpr (3 < N)
            return func((NthType_t<3, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 4:
        if constexpr (4 < N)
            return func((NthType_t<4, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 5:
        if constexpr (5 < N)
            return func((NthType_t<5, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 6:
        if constexpr (6 < N)
            return func((NthType_t<6, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 7:
        if constexpr (7 < N)
            return func((NthType_t<7, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 8:
        if constexpr (8 < N)
            return func((NthType_t<8, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 9:
        if constexpr (9 < N)
            return func((NthType_t<9, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 10:
        if constexpr (10 < N)
            return func((NthType_t<10, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 11:
        if constexpr (11 < N)
            return func((NthType_t<11, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 12:
        if constexpr (12 < N)
            return func((NthType_t<12, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 13:
        if constexpr (13 < N)
            return func((NthType_t<13, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 14:
        if constexpr (14 < N)
            return func((NthType_t<14, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    case 15:
        if constexpr (15 < N)
            return func((NthType_t<15, Ts...> *)ptr);
        else
            PBRT_TAGGEDPTR_UNREACHABLE();
    default:
        PBRT_TAGGEDPTR_UNREACHABLE();
    }
}

template <typename F, typename R, typename T0, typename T1, typename T2, typename T3,
          typename T4, typename T5, typename T6, typename T7, typename T8, typename T9,
          typename T10, typename T11, typename T12, typename T13, typename T14,
          typename T15, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) > 0)>>
auto DispatchCPU(F &&func, const void *ptr, int index) {
    DCHECK_GE(index, 0);

    switch (index) {
    case 0:
        return func((const T0 *)ptr);
    case 1:
        return func((const T1 *)ptr);
    case 2:
        return func((const T2 *)ptr);
    case 3:
        return func((const T3 *)ptr);
    case 4:
        return func((const T4 *)ptr);
    case 5:
        return func((const T5 *)ptr);
    case 6:
        return func((const T6 *)ptr);
    case 7:
        return func((const T7 *)ptr);
    case 8:
        return func((const T8 *)ptr);
    case 9:
        return func((const T9 *)ptr);
    case 10:
        return func((const T10 *)ptr);
    case 11:
        return func((const T11 *)ptr);
    case 12:
        return func((const T12 *)ptr);
    case 13:
        return func((const T13 *)ptr);
    case 14:
        return func((const T14 *)ptr);
    case 15:
        return func((const T15 *)ptr);
    default:
        return DispatchCPU<F, R, Ts...>(std::forward<F>(func), ptr, index - 16);
    }
}

template <typename F, typename R, typename T0, typename T1, typename T2, typename T3,
          typename T4, typename T5, typename T6, typename T7, typename T8, typename T9,
          typename T10, typename T11, typename T12, typename T13, typename T14,
          typename T15, typename... Ts,
          typename = typename std::enable_if_t<(sizeof...(Ts) > 0)>>
auto DispatchCPU(F &&func, void *ptr, int index) {
    DCHECK_GE(index, 0);

    switch (index) {
    case 0:
        return func((T0 *)ptr);
    case 1:
        return func((T1 *)ptr);
    case 2:
        return func((T2 *)ptr);
    case 3:
        return func((T3 *)ptr);
    case 4:
        return func((T4 *)ptr);
    case 5:
        return func((T5 *)ptr);
    case 6:
        return func((T6 *)ptr);
    case 7:
        return func((T7 *)ptr);
    case 8:
        return func((T8 *)ptr);
    case 9:
        return func((T9 *)ptr);
    case 10:
        return func((T10 *)ptr);
    case 11:
        return func((T11 *)ptr);
    case 12:
        return func((T12 *)ptr);
    case 13:
        return func((T13 *)ptr);
    case 14:
        return func((T14 *)ptr);
    case 15:
        return func((T15 *)ptr);
    default:
        return DispatchCPU<F, R, Ts...>(std::forward<F>(func), ptr, index - 16);
    }
}

#undef PBRT_TAGGEDPTR_UNREACHABLE

template <typename... Ts>
struct IsSameType;
template <>
struct IsSameType<> {
    static constexpr bool value = true;
};
template <typename T>
struct IsSameType<T> {
    static constexpr bool value = true;
};

template <typename T, typename U, typename... Ts>
struct IsSameType<T, U, Ts...> {
    static constexpr bool value = (std::is_same_v<T, U> && IsSameType<U, Ts...>::value);
};

template <typename... Ts>
struct SameType;
template <typename T, typename... Ts>
struct SameType<T, Ts...> {
    using type = T;
    static_assert(IsSameType<T, Ts...>::value, "Not all types in pack are the same");
};

template <typename F, typename... Ts>
struct ReturnType {
    using type = typename SameType<typename std::invoke_result_t<F, Ts *>...>::type;
};

template <typename F, typename... Ts>
struct ReturnTypeConst {
    using type = typename SameType<typename std::invoke_result_t<F, const Ts *>...>::type;
};

}  // namespace detail

// TaggedPointer Definition
template <typename... Ts>
class TaggedPointer {
  public:
    // TaggedPointer Public Types
    using Types = TypePack<Ts...>;

    // TaggedPointer Public Methods
    TaggedPointer() = default;
    template <typename T>
    PBRT_CPU_GPU TaggedPointer(T *ptr) {
        uint64_t iptr = reinterpret_cast<uint64_t>(ptr);
        DCHECK_EQ(iptr & ptrMask, iptr);
        constexpr unsigned int type = TypeIndex<T>();
        bits = iptr | ((uint64_t)type << tagShift);
    }

    PBRT_CPU_GPU
    TaggedPointer(std::nullptr_t np) {}

    PBRT_CPU_GPU
    TaggedPointer(const TaggedPointer &t) { bits = t.bits; }
    PBRT_CPU_GPU
    TaggedPointer &operator=(const TaggedPointer &t) {
        bits = t.bits;
        return *this;
    }

    template <typename T>
    PBRT_CPU_GPU static constexpr unsigned int TypeIndex() {
        using Tp = typename std::remove_cv_t<T>;
        if constexpr (std::is_same_v<Tp, std::nullptr_t>)
            return 0;
        else
            return 1 + pbrt::IndexOf<Tp, Types>::count;
    }

    PBRT_CPU_GPU
    unsigned int Tag() const { return ((bits & tagMask) >> tagShift); }

    template <typename T>
    PBRT_CPU_GPU bool Is() const {
        return Tag() == TypeIndex<T>();
    }

    PBRT_CPU_GPU
    static constexpr unsigned int MaxTag() { return sizeof...(Ts); }
    PBRT_CPU_GPU
    static constexpr unsigned int NumTags() { return MaxTag() + 1; }

    PBRT_CPU_GPU
    explicit operator bool() const { return (bits & ptrMask) != 0; }

    PBRT_CPU_GPU
    bool operator<(const TaggedPointer &tp) const { return bits < tp.bits; }

    template <typename T>
    PBRT_CPU_GPU T *Cast() {
        DCHECK(Is<T>());
        return reinterpret_cast<T *>(ptr());
    }

    template <typename T>
    PBRT_CPU_GPU const T *Cast() const {
        DCHECK(Is<T>());
        return reinterpret_cast<const T *>(ptr());
    }

    template <typename T>
    PBRT_CPU_GPU T *CastOrNullptr() {
        if (Is<T>())
            return reinterpret_cast<T *>(ptr());
        else
            return nullptr;
    }

    template <typename T>
    PBRT_CPU_GPU const T *CastOrNullptr() const {
        if (Is<T>())
            return reinterpret_cast<const T *>(ptr());
        else
            return nullptr;
    }

    std::string ToString() const {
        return StringPrintf("[ TaggedPointer ptr: 0x%p tag: %d ]", ptr(), Tag());
    }

    PBRT_CPU_GPU
    bool operator==(const TaggedPointer &tp) const { return bits == tp.bits; }
    PBRT_CPU_GPU
    bool operator!=(const TaggedPointer &tp) const { return bits != tp.bits; }

    PBRT_CPU_GPU
    void *ptr() { return reinterpret_cast<void *>(bits & ptrMask); }

    PBRT_CPU_GPU
    const void *ptr() const { return reinterpret_cast<const void *>(bits & ptrMask); }

    template <typename F>
    PBRT_CPU_GPU decltype(auto) Dispatch(F &&func) {
        DCHECK(ptr());
        using R = typename detail::ReturnType<F, Ts...>::type;
        return detail::Dispatch<F, R, Ts...>(std::forward<F>(func), ptr(), Tag() - 1);
    }

    template <typename F>
    PBRT_CPU_GPU decltype(auto) Dispatch(F &&func) const {
        DCHECK(ptr());
        using R = typename detail::ReturnType<F, Ts...>::type;
        return detail::Dispatch<F, R, Ts...>(std::forward<F>(func), ptr(), Tag() - 1);
    }

    template <typename F>
    decltype(auto) DispatchCPU(F &&func) {
        DCHECK(ptr());
        using R = typename detail::ReturnType<F, Ts...>::type;
        return detail::DispatchCPU<F, R, Ts...>(std::forward<F>(func), ptr(), Tag() - 1);
    }

    template <typename F>
    decltype(auto) DispatchCPU(F &&func) const {
        DCHECK(ptr());
        using R = typename detail::ReturnTypeConst<F, Ts...>::type;
        return detail::DispatchCPU<F, R, Ts...>(std::forward<F>(func), ptr(), Tag() - 1);
    }

  private:
    static_assert(sizeof(uintptr_t) <= sizeof(uint64_t),
                  "Expected pointer size to be <= 64 bits");
    // TaggedPointer Private Members
    static constexpr int tagShift = 57;
    static constexpr int tagBits = 64 - tagShift;
    static constexpr uint64_t tagMask = ((1ull << tagBits) - 1) << tagShift;
    static constexpr uint64_t ptrMask = ~tagMask;
    uint64_t bits = 0;
};

}  // namespace pbrt

#endif  // PBRT_UTIL_TAGGEDPTR_H
