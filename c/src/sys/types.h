// c/src/sys/types.h — Freestanding C23 primitive types, SIMD vectors, bit casts, half-float.
#pragma once

#include <float.h>
#include <limits.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbit.h>
#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>

typedef uint8_t   u8;
typedef uint16_t  u16;
typedef uint32_t  u32;
typedef uint64_t  u64;
typedef int8_t    i8;
typedef int16_t   i16;
typedef int32_t   i32;
typedef int64_t   i64;
typedef size_t    usize;
typedef ptrdiff_t isize;
typedef float     f32;
typedef double    f64;

// Freestanding Clang vector types (compile directly to SSE/AVX2/FMA without glibc headers)
typedef f32 f32x4 __attribute__((ext_vector_type(4), aligned(16)));
typedef f32 f32x8 __attribute__((ext_vector_type(8), aligned(32)));
typedef i32 i32x4 __attribute__((ext_vector_type(4), aligned(16)));
typedef i32 i32x8 __attribute__((ext_vector_type(8), aligned(32)));
typedef u32 u32x4 __attribute__((ext_vector_type(4), aligned(16)));
typedef u32 u32x8 __attribute__((ext_vector_type(8), aligned(32)));
typedef f64 f64x4 __attribute__((ext_vector_type(4), aligned(32)));

#define PBRT_INLINE   static inline __attribute__((always_inline))
#define PBRT_NOINLINE __attribute__((noinline))
#define PBRT_COLD     __attribute__((cold))
#if defined(__clang__) && defined(__x86_64__)
#define PBRT_PRESERVE_ALL __attribute__((preserve_all))
#else
#define PBRT_PRESERVE_ALL
#endif
#define PBRT_NORETURN [[noreturn]]
#define PBRT_LIKELY(x)   __builtin_expect(!!(x), 1)
#define PBRT_UNLIKELY(x) __builtin_expect(!!(x), 0)

#define ARRAY_LEN(a) (sizeof(a) / sizeof((a)[0]))

constexpr f32 PBRT_PI        = 3.14159265358979323846f;
constexpr f32 PBRT_INV_PI    = 0.31830988618379067154f;
constexpr f32 PBRT_INV_2PI   = 0.15915494309189533577f;
constexpr f32 PBRT_INV_4PI   = 0.07957747154594766788f;
constexpr f32 PBRT_PI_OVER_2 = 1.57079632679489661923f;
constexpr f32 PBRT_PI_OVER_4 = 0.78539816339744830961f;
constexpr f32 PBRT_SQRT2     = 1.41421356237309504880f;
constexpr f32 PBRT_ONE_MINUS_EPS = 0x1.fffffep-1f;
constexpr f32 PBRT_INF       = __builtin_inff();
constexpr f32 PBRT_NAN       = __builtin_nanf("");

constexpr f64 PBRT_PI_D      = 3.14159265358979323846264338327950288;
constexpr f64 PBRT_INV_PI_D  = 0.31830988618379067153776752674502872;
constexpr f64 PBRT_INF_D     = __builtin_inf();
constexpr f64 PBRT_NAN_D     = __builtin_nan("");

PBRT_INLINE u32 f32_to_u32(f32 x) {
    u32 u;
    __builtin_memcpy(&u, &x, sizeof(u));
    return u;
}

PBRT_INLINE f32 u32_to_f32(u32 u) {
    f32 x;
    __builtin_memcpy(&x, &u, sizeof(x));
    return x;
}

PBRT_INLINE u64 f64_to_u64(f64 x) {
    u64 u;
    __builtin_memcpy(&u, &x, sizeof(u));
    return u;
}

PBRT_INLINE f64 u64_to_f64(u64 u) {
    f64 x;
    __builtin_memcpy(&x, &u, sizeof(x));
    return x;
}

// IEEE-754 binary16 (half) <-> binary32 (float) (F16C hardware fast path when available)
PBRT_INLINE f32 half_to_f32(u16 h) {
#ifdef __F16C__
    _Float16 hf;
    __builtin_memcpy(&hf, &h, sizeof(hf));
    return (f32)hf;
#else
    u32 sign = (u32)(h & 0x8000u) << 16;
    u32 exp  = (u32)((h >> 10) & 0x1Fu);
    u32 mant = (u32)(h & 0x03FFu);
    if (exp == 0) {
        if (mant == 0)
            return u32_to_f32(sign);
        // Subnormal half -> normalized float
        u32 shift = (u32)stdc_leading_zeros(mant) - 21u;
        mant = (mant << shift) & 0x03FFu;
        exp  = 127u - 14u - shift;
        return u32_to_f32(sign | (exp << 23) | (mant << 13));
    }
    if (exp == 31u) {
        return u32_to_f32(sign | 0x7F800000u | (mant << 13));
    }
    return u32_to_f32(sign | ((exp + (127u - 15u)) << 23) | (mant << 13));
#endif
}

PBRT_INLINE u16 f32_to_half(f32 f) {
#ifdef __F16C__
    _Float16 hf = (_Float16)f;
    u16 h;
    __builtin_memcpy(&h, &hf, sizeof(h));
    return h;
#else
    u32 u    = f32_to_u32(f);
    u32 sign = (u >> 16) & 0x8000u;
    i32 exp  = (i32)((u >> 23) & 0xFFu) - 127;
    u32 mant = u & 0x007FFFFFu;
    if (exp == 128) {
        // Inf / NaN
        return (u16)(sign | 0x7C00u | (mant ? (0x0200u | (mant >> 13)) : 0u));
    }
    if (exp > 15) {
        // Overflow to +/- Inf
        return (u16)(sign | 0x7C00u);
    }
    if (exp >= -14) {
        // Normal half with round-to-nearest-even
        u32 h_exp  = (u32)(exp + 15) << 10;
        u32 h_mant = mant >> 13;
        u32 rem    = mant & 0x1FFFu;
        if (rem > 0x1000u || (rem == 0x1000u && (h_mant & 1u))) {
            ++h_mant;
            if (h_mant == 0x0400u) {
                h_mant = 0;
                h_exp += 0x0400u;
            }
        }
        return (u16)(sign | h_exp | h_mant);
    }
    if (exp < -25) {
        return (u16)sign;
    }
    // Subnormal half with round-to-nearest-even
    u32 full  = mant | 0x00800000u;
    u32 shift = (u32)(-14 - exp) + 13u;
    u32 h_mant = full >> shift;
    u32 half_bit = 1u << (shift - 1u);
    u32 rem = full & ((1u << shift) - 1u);
    if (rem > half_bit || (rem == half_bit && (h_mant & 1u))) {
        ++h_mant;
    }
    return (u16)(sign | h_mant);
#endif
}

PBRT_INLINE f32 f32_min(f32 a, f32 b) { return a < b ? a : b; }
PBRT_INLINE f32 f32_max(f32 a, f32 b) { return a > b ? a : b; }
PBRT_INLINE f32 f32_clamp(f32 x, f32 lo, f32 hi) { return x < lo ? lo : (x > hi ? hi : x); }
PBRT_INLINE f64 f64_min(f64 a, f64 b) { return a < b ? a : b; }
PBRT_INLINE f64 f64_max(f64 a, f64 b) { return a > b ? a : b; }
PBRT_INLINE f64 f64_clamp(f64 x, f64 lo, f64 hi) { return x < lo ? lo : (x > hi ? hi : x); }
PBRT_INLINE i32 i32_min(i32 a, i32 b) { return a < b ? a : b; }
PBRT_INLINE i32 i32_max(i32 a, i32 b) { return a > b ? a : b; }
PBRT_INLINE i32 i32_clamp(i32 x, i32 lo, i32 hi) { return x < lo ? lo : (x > hi ? hi : x); }
PBRT_INLINE usize usize_min(usize a, usize b) { return a < b ? a : b; }
PBRT_INLINE usize usize_max(usize a, usize b) { return a > b ? a : b; }

PBRT_INLINE f32 f32_lerp(f32 t, f32 a, f32 b) { return (1.0f - t) * a + t * b; }
PBRT_INLINE f64 f64_lerp(f64 t, f64 a, f64 b) { return (1.0 - t) * a + t * b; }
PBRT_INLINE f32 f32_sqr(f32 x) { return x * x; }
PBRT_INLINE f64 f64_sqr(f64 x) { return x * x; }
