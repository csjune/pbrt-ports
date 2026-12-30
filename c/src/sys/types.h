// c/src/sys/types.h — Freestanding C23 primitive types, SIMD vectors, bit casts, half-float.
#pragma once

#include <float.h>
#include <limits.h>
#include <stdarg.h>
#include <stdatomic.h>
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
typedef f64 f64x8 __attribute__((ext_vector_type(8), aligned(64)));
typedef i64 i64x4 __attribute__((ext_vector_type(4), aligned(32)));
typedef i64 i64x8 __attribute__((ext_vector_type(8), aligned(64)));
typedef u64 u64x4 __attribute__((ext_vector_type(4), aligned(32)));
typedef u64 u64x8 __attribute__((ext_vector_type(8), aligned(64)));

#ifdef PBRT_FLOAT_AS_DOUBLE
typedef f64   Float;
typedef u64   FloatBits;
typedef f64x4 Float4;
typedef f64x8 Float8;
#define PBRT_F(x) x
#else
typedef f32   Float;
typedef u32   FloatBits;
typedef f32x4 Float4;
typedef f32x8 Float8;
#define PBRT_F(x) x##f
#endif
// Clang's vector comparison type need not use int64_t. On Darwin,
// double comparisons produce long lanes while int64_t is long long.
typedef typeof((Float4){} == (Float4){}) FloatMask4;
typedef typeof((Float8){} == (Float8){}) FloatMask8;

static_assert(sizeof(Float) == sizeof(FloatBits), "Float and FloatBits must have the same size");

#define PBRT_INLINE   static inline __attribute__((always_inline))
#define PBRT_NOINLINE __attribute__((noinline))
#define PBRT_COLD     __attribute__((cold))
/* LLVM's x86 X86VZeroUpper pass emits vzeroupper before ret in preserve_all
 * functions when AVX is enabled, zeroing upper 128 bits of caller-live YMM
 * registers (corrupting lanes 2..3 of FP64 SampledSpectrum / f64x4 / f32x8).
 * Use preserve_most (GPR-only) under AVX so callers preserve YMM registers. */
#if defined(__clang__) && defined(__x86_64__)
#ifdef __AVX__
#define PBRT_PRESERVE_ALL __attribute__((preserve_most))
#else
#define PBRT_PRESERVE_ALL __attribute__((preserve_all))
#endif
#else
#define PBRT_PRESERVE_ALL
#endif
#define PBRT_NORETURN [[noreturn]]
#define PBRT_LIKELY(x)   __builtin_expect(!!(x), 1)
#define PBRT_UNLIKELY(x) __builtin_expect(!!(x), 0)

#define ARRAY_LEN(a) (sizeof(a) / sizeof((a)[0]))

/* Freestanding replacements for C23 <stdbit.h> so cross-compiles without libc headers work cleanly. */
PBRT_INLINE unsigned int pbrt_clz32(u32 x) { return x ? (unsigned int)__builtin_clz(x) : 32u; }
PBRT_INLINE unsigned int pbrt_clz64(u64 x) { return x ? (unsigned int)__builtin_clzll(x) : 64u; }
PBRT_INLINE unsigned int pbrt_pop32(u32 x) { return (unsigned int)__builtin_popcount(x); }
PBRT_INLINE unsigned int pbrt_pop64(u64 x) { return (unsigned int)__builtin_popcountll(x); }
#define stdc_leading_zeros(x) _Generic((x), \
    u32: pbrt_clz32((u32)(x)), \
    i32: pbrt_clz32((u32)(x)), \
    u64: pbrt_clz64((u64)(x)), \
    i64: pbrt_clz64((u64)(x)), \
    default: pbrt_clz64((u64)(x)))
#define stdc_count_ones(x) _Generic((x), \
    u32: pbrt_pop32((u32)(x)), \
    i32: pbrt_pop32((u32)(x)), \
    u64: pbrt_pop64((u64)(x)), \
    i64: pbrt_pop64((u64)(x)), \
    default: pbrt_pop64((u64)(x)))

PBRT_INLINE void sys_cpu_relax(void) {
#if defined(__x86_64__) || defined(_M_X64)
    __asm__ volatile("pause" ::: "memory");
#elif defined(__aarch64__) || defined(_M_ARM64)
    __asm__ volatile("yield" ::: "memory");
#else
    __asm__ volatile("" ::: "memory");
#endif
}

/* v4 rounds ShadowEpsilon to binary32, then subtracts it in Float. */
constexpr Float PBRT_SHADOW_EPS = 1e-4f;
constexpr Float PBRT_PI        = PBRT_F(3.14159265358979323846);
constexpr Float PBRT_INV_PI    = PBRT_F(0.31830988618379067154);
constexpr Float PBRT_INV_2PI   = PBRT_F(0.15915494309189533577);
constexpr Float PBRT_INV_4PI   = PBRT_F(0.07957747154594766788);
constexpr Float PBRT_PI_OVER_2 = PBRT_F(1.57079632679489661923);
constexpr Float PBRT_PI_OVER_4 = PBRT_F(0.78539816339744830961);
constexpr Float PBRT_SQRT2     = PBRT_F(1.41421356237309504880);
#ifdef PBRT_FLOAT_AS_DOUBLE
constexpr Float PBRT_ONE_MINUS_EPS = 0x1.fffffffffffffp-1;
constexpr Float PBRT_INF           = __builtin_inf();
constexpr Float PBRT_NAN           = __builtin_nan("");
#else
constexpr Float PBRT_ONE_MINUS_EPS = 0x1.fffffep-1f;
constexpr Float PBRT_INF           = __builtin_inff();
constexpr Float PBRT_NAN           = __builtin_nanf("");
#endif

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

#ifdef PBRT_FLOAT_AS_DOUBLE
PBRT_INLINE FloatBits Float_to_bits(Float x) { return f64_to_u64(x); }
PBRT_INLINE Float     bits_to_Float(FloatBits u) { return u64_to_f64(u); }
PBRT_INLINE Float     cf_min(Float a, Float b) { return f64_min(a, b); }
PBRT_INLINE Float     cf_max(Float a, Float b) { return f64_max(a, b); }
PBRT_INLINE Float     cf_clamp(Float x, Float lo, Float hi) { return f64_clamp(x, lo, hi); }
PBRT_INLINE Float     cf_lerp(Float t, Float a, Float b) { return f64_lerp(t, a, b); }
PBRT_INLINE Float     cf_sqr(Float x) { return f64_sqr(x); }
#else
PBRT_INLINE FloatBits Float_to_bits(Float x) { return f32_to_u32(x); }
PBRT_INLINE Float     bits_to_Float(FloatBits u) { return u32_to_f32(u); }
PBRT_INLINE Float     cf_min(Float a, Float b) { return f32_min(a, b); }
PBRT_INLINE Float     cf_max(Float a, Float b) { return f32_max(a, b); }
PBRT_INLINE Float     cf_clamp(Float x, Float lo, Float hi) { return f32_clamp(x, lo, hi); }
PBRT_INLINE Float     cf_lerp(Float t, Float a, Float b) { return f32_lerp(t, a, b); }
PBRT_INLINE Float     cf_sqr(Float x) { return f32_sqr(x); }
#endif
