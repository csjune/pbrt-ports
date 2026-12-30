/*
 * core/vecmath.h — C23 Vector/Matrix Math, Bounds, Frame, Ray, Interaction, RNG & Hash
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_CORE_VECMATH_H
#define PBRT_CORE_VECMATH_H

#include "sys/types.h"
#include "sys/math.h"
#include "sys/mem.h"

/* ============================================================================
 * Float Bit & Error Helpers
 * ============================================================================ */

#ifdef PBRT_FLOAT_AS_DOUBLE
#define PBRT_MACHINE_EPS (DBL_EPSILON * 0.5)
#define PBRT_FLOAT_MIN   DBL_MIN
#define PBRT_FLOAT_MAX   DBL_MAX
#else
#define PBRT_MACHINE_EPS (FLT_EPSILON * 0.5f)
#define PBRT_FLOAT_MIN   FLT_MIN
#define PBRT_FLOAT_MAX   FLT_MAX
#endif

PBRT_INLINE Float pbrt_gamma(i32 n) {
    return ((Float)n * PBRT_MACHINE_EPS) / (PBRT_F(1.0) - (Float)n * PBRT_MACHINE_EPS);
}

PBRT_INLINE Float pbrt_next_float_up(Float v) {
    if (cf_isinf(v) && v > PBRT_F(0.0)) return v;
    if (v == -PBRT_F(0.0)) v = PBRT_F(0.0);
    FloatBits ui = Float_to_bits(v);
    if (v >= PBRT_F(0.0)) ++ui;
    else                  --ui;
    return bits_to_Float(ui);
}

PBRT_INLINE Float pbrt_next_float_down(Float v) {
    if (cf_isinf(v) && v < PBRT_F(0.0)) return v;
    if (v == PBRT_F(0.0)) v = -PBRT_F(0.0);
    FloatBits ui = Float_to_bits(v);
    if (v > PBRT_F(0.0)) --ui;
    else                 ++ui;
    return bits_to_Float(ui);
}

PBRT_INLINE Float pbrt_safe_div(Float a, Float b) {
    return b == PBRT_F(0.0) ? PBRT_F(0.0) : (a / b);
}

PBRT_INLINE Float pbrt_radians(Float deg) { return deg * (PBRT_PI / PBRT_F(180.0)); }
PBRT_INLINE Float pbrt_degrees(Float rad) { return rad * (PBRT_F(180.0) / PBRT_PI); }

PBRT_INLINE Float pbrt_diff_of_products(Float a, Float b, Float c, Float d) {
    Float cd = c * d;
    Float dop = cf_fma(a, b, -cd);
    Float err = cf_fma(-c, d, cd);
    return dop + err;
}

PBRT_INLINE f64 pbrt_diff_of_products_d(f64 a, f64 b, f64 c, f64 d) {
    f64 cd = c * d;
    f64 dop = c_fma(a, b, -cd);
    f64 err = c_fma(-c, d, cd);
    return dop + err;
}

PBRT_INLINE Float pbrt_sum_of_products(Float a, Float b, Float c, Float d) {
    Float cd = c * d;
    Float sop = cf_fma(a, b, cd);
    Float err = cf_fma(c, d, -cd);
    return sop + err;
}

PBRT_INLINE Float pbrt_poly2(Float t, Float c0, Float c1, Float c2) {
    return cf_fma(t, cf_fma(t, c2, c1), c0);
}

PBRT_INLINE Float pbrt_poly3(Float t, Float c0, Float c1, Float c2, Float c3) {
    return cf_fma(t, cf_fma(t, cf_fma(t, c3, c2), c1), c0);
}

PBRT_INLINE Float pbrt_poly4(Float t, Float c0, Float c1, Float c2, Float c3, Float c4) {
    return cf_fma(t, cf_fma(t, cf_fma(t, cf_fma(t, c4, c3), c2), c1), c0);
}

PBRT_INLINE Float pbrt_i0(Float x) {
    Float val = PBRT_F(0.0);
    Float x2i = PBRT_F(1.0);
    i64 ifact = 1;
    i64 i4 = 1;
    for (i32 i = 0; i < 10; ++i) {
        if (i > 1) ifact *= i;
        val += x2i / (Float)(i4 * ifact * ifact);
        x2i *= x * x;
        i4 *= 4;
    }
    return val;
}

PBRT_INLINE Float pbrt_log_i0(Float x) {
    if (x > PBRT_F(12.0))
        return x + PBRT_F(0.5) * (-cf_log(PBRT_F(2.0) * PBRT_PI) + cf_log(PBRT_F(1.0) / x) + PBRT_F(1.0) / (PBRT_F(8.0) * x));
    return cf_log(pbrt_i0(x));
}

PBRT_INLINE bool pbrt_quadratic_f32(Float a, Float b, Float c, Float *t0, Float *t1) {
    if (a == PBRT_F(0.0)) {
        if (b == PBRT_F(0.0)) return false;
        *t0 = *t1 = -c / b;
        return true;
    }
    Float discrim = pbrt_diff_of_products(b, b, PBRT_F(4.0) * a, c);
    if (!(discrim >= PBRT_F(0.0))) return false;
    Float root = cf_sqrt(discrim);
    Float q = -PBRT_F(0.5) * (b + cf_copysign(root, b));
    Float r0 = q / a;
    Float r1 = (q != PBRT_F(0.0)) ? (c / q) : r0;
    if (r0 > r1) { Float tmp = r0; r0 = r1; r1 = tmp; }
    *t0 = r0;
    *t1 = r1;
    return true;
}

/* ============================================================================
 * Integer / Bit / Morton / Permutation Helpers
 * ============================================================================ */

PBRT_INLINE i32 pbrt_mod(i32 a, i32 b) {
    i32 r = a - (a / b) * b;
    return r < 0 ? r + b : r;
}

PBRT_INLINE i64 pbrt_mod_i64(i64 a, i64 b) {
    i64 r = a - (a / b) * b;
    return r < 0 ? r + b : r;
}

PBRT_INLINE bool pbrt_is_pow2(u32 v) {
    return v != 0 && (v & (v - 1)) == 0;
}

PBRT_INLINE bool pbrt_is_pow4(u32 v) {
    return v != 0 && (v & (v - 1)) == 0 && (v & 0x55555555u) != 0;
}

PBRT_INLINE u32 pbrt_round_up_pow2(u32 v) {
    if (v <= 1u) return 1u;
    --v;
    v |= v >> 1;
    v |= v >> 2;
    v |= v >> 4;
    v |= v >> 8;
    v |= v >> 16;
    return v + 1u;
}

PBRT_INLINE i32 pbrt_log2_int(u32 v) {
    if (v <= 1u) return 0;
    return 31 - __builtin_clz(v);
}

PBRT_INLINE i32 pbrt_log4_int(u32 v) {
    return pbrt_log2_int(v) >> 1;
}

PBRT_INLINE u32 pbrt_round_up_pow4(u32 v) {
    u32 p2 = pbrt_round_up_pow2(v);
    return pbrt_is_pow4(p2) ? p2 : (p2 << 1);
}

PBRT_INLINE u32 pbrt_reverse_bits32(u32 n) {
    return __builtin_bitreverse32(n);
}

PBRT_INLINE u64 pbrt_reverse_bits64(u64 n) {
    return __builtin_bitreverse64(n);
}

PBRT_INLINE u64 pbrt_left_shift2(u64 x) {
    x &= 0xffffffffULL;
    x = (x ^ (x << 16)) & 0x0000ffff0000ffffULL;
    x = (x ^ (x << 8))  & 0x00ff00ff00ff00ffULL;
    x = (x ^ (x << 4))  & 0x0f0f0f0f0f0f0f0fULL;
    x = (x ^ (x << 2))  & 0x3333333333333333ULL;
    x = (x ^ (x << 1))  & 0x5555555555555555ULL;
    return x;
}

PBRT_INLINE u64 pbrt_encode_morton2(u32 x, u32 y) {
    return (pbrt_left_shift2((u64)y) << 1) | pbrt_left_shift2((u64)x);
}

PBRT_INLINE u32 pbrt_left_shift3(u32 x) {
    if (x == (1u << 10)) --x;
    x = (x | (x << 16)) & 0x030000ffu;
    x = (x | (x << 8))  & 0x0300f00fu;
    x = (x | (x << 4))  & 0x030c30c3u;
    x = (x | (x << 2))  & 0x09249249u;
    return x;
}

PBRT_INLINE u32 pbrt_encode_morton3(u32 x, u32 y, u32 z) {
    return (pbrt_left_shift3(z) << 2) | (pbrt_left_shift3(y) << 1) | pbrt_left_shift3(x);
}

/* Andrew Kensler's bijective hash permutation (exact pbrt-v4) */
PBRT_INLINE i32 pbrt_permutation_element(u32 i, u32 l, u32 p) {
    if (l <= 1u) return 0;
    u32 w = l - 1u;
    w |= w >> 1;
    w |= w >> 2;
    w |= w >> 4;
    w |= w >> 8;
    w |= w >> 16;
    do {
        i ^= p;
        i *= 0xe170893du;
        i ^= p >> 16;
        i ^= (i & w) >> 4;
        i ^= p >> 8;
        i *= 0x0929eb3fu;
        i ^= p >> 23;
        i ^= (i & w) >> 1;
        i *= 1u | (p >> 27);
        i *= 0x6935fa69u;
        i ^= (i & w) >> 11;
        i *= 0x74dcb303u;
        i ^= (i & w) >> 2;
        i *= 0x9e501cc3u;
        i ^= (i & w) >> 2;
        i *= 0xc860a3dfu;
        i &= w;
        i ^= i >> 5;
    } while (i >= l);
    return (i32)((i + p) % l);
}

/* Exact pbrt-v4 FindInterval for sorted f32 array: branchless cmov, returns index in [0, sz-2] */
PBRT_INLINE usize pbrt_find_interval_f32(usize sz, const f32 *arr, f32 val) {
    if (PBRT_UNLIKELY(sz < 2)) return 0;
    usize size = sz - 2;
    usize first = 1;
    while (size > 0) {
        usize half = size >> 1;
        usize mid = first + half;
        bool pred = (arr[mid] <= val);
        first = pred ? (mid + 1) : first;
        size  = pred ? (size - (half + 1)) : half;
    }
    usize res = first - 1;
    return res > (sz - 2) ? (sz - 2) : res;
}

PBRT_INLINE usize pbrt_find_interval(usize sz, const Float *arr, Float val) {
    if (PBRT_UNLIKELY(sz < 2)) return 0;
    usize size = sz - 2;
    usize first = 1;
    while (size > 0) {
        usize half = size >> 1;
        usize mid = first + half;
        bool pred = (arr[mid] <= val);
        first = pred ? (mid + 1) : first;
        size  = pred ? (size - (half + 1)) : half;
    }
    usize res = first - 1;
    return res > (sz - 2) ? (sz - 2) : res;
}

/* ============================================================================
 * Hashing (MurmurHash64A + MixBits) & PCG32 RNG (exact pbrt-v4)
 * ============================================================================ */

PBRT_INLINE u64 pbrt_mix_bits(u64 v) {
    v ^= (v >> 31);
    v *= 0x7fb5d329728ea185ULL;
    v ^= (v >> 27);
    v *= 0x81dadef4bc2dd44dULL;
    v ^= (v >> 33);
    return v;
}

PBRT_INLINE u64 pbrt_murmur_hash64a(const void *key, usize len, u64 seed) {
    const u64 m = 0xc6a4a7935bd1e995ULL;
    const i32 r = 47;
    u64 h = seed ^ (len * m);
    const u8 *data = (const u8 *)key;
    const u8 *end = data + (len & ~(usize)7);

    while (data != end) {
        u64 k;
        memcpy(&k, data, 8);
        data += 8;
        k *= m;
        k ^= k >> r;
        k *= m;
        h ^= k;
        h *= m;
    }

    switch (len & 7) {
    case 7: h ^= (u64)data[6] << 48; [[fallthrough]];
    case 6: h ^= (u64)data[5] << 40; [[fallthrough]];
    case 5: h ^= (u64)data[4] << 32; [[fallthrough]];
    case 4: h ^= (u64)data[3] << 24; [[fallthrough]];
    case 3: h ^= (u64)data[2] << 16; [[fallthrough]];
    case 2: h ^= (u64)data[1] << 8;  [[fallthrough]];
    case 1: h ^= (u64)data[0];
            h *= m;
            break;
    default: break;
    }

    h ^= h >> r;
    h *= m;
    h ^= h >> r;
    return h;
}

PBRT_INLINE u64 pbrt_hash_u64(u64 a, u64 b) {
    u64 buf[2] = { a, b };
    return pbrt_murmur_hash64a(buf, sizeof(buf), 0);
}

PBRT_INLINE u64 pbrt_hash_i32_2(i32 a, i32 b) {
    i32 buf[2] = { a, b };
    return pbrt_murmur_hash64a(buf, sizeof(buf), 0);
}

PBRT_INLINE u64 pbrt_hash_i32_3(i32 a, i32 b, i32 c) {
    i32 buf[3] = { a, b, c };
    return pbrt_murmur_hash64a(buf, sizeof(buf), 0);
}

PBRT_INLINE u64 pbrt_hash_i32_4(i32 a, i32 b, i32 c, i32 d) {
    i32 buf[4] = { a, b, c, d };
    return pbrt_murmur_hash64a(buf, sizeof(buf), 0);
}

#define PBRT_PCG32_DEFAULT_STATE  0x853c49e6748fea9bULL
#define PBRT_PCG32_DEFAULT_STREAM 0xda3e39cb94b95bdbULL
#define PBRT_PCG32_MULT           0x5851f42d4c957f2dULL

typedef struct PbrtRNG {
    u64 state;
    u64 inc;
} PbrtRNG;

PBRT_INLINE u32 pbrt_rng_u32(PbrtRNG *rng) {
    u64 oldstate = rng->state;
    rng->state = oldstate * PBRT_PCG32_MULT + rng->inc;
    u32 xorshifted = (u32)(((oldstate >> 18u) ^ oldstate) >> 27u);
    u32 rot = (u32)(oldstate >> 59u);
    return (xorshifted >> rot) | (xorshifted << ((~rot + 1u) & 31u));
}

PBRT_INLINE void pbrt_rng_set_sequence(PbrtRNG *rng, u64 sequence_index, u64 seed) {
    rng->state = 0ULL;
    rng->inc = (sequence_index << 1u) | 1u;
    (void)pbrt_rng_u32(rng);
    rng->state += seed;
    (void)pbrt_rng_u32(rng);
}

PBRT_INLINE PbrtRNG pbrt_rng_make(u64 sequence_index, u64 seed) {
    PbrtRNG rng;
    pbrt_rng_set_sequence(&rng, sequence_index, seed);
    return rng;
}

// Hash two independent Float samples in the active render precision. Draw
// them in separate statements at the call site to preserve the sampler order.
PBRT_INLINE PbrtRNG pbrt_rng_from_samples(Float seq, Float offset) {
    return pbrt_rng_make(pbrt_murmur_hash64a(&seq, sizeof(seq), 0),
                         pbrt_murmur_hash64a(&offset, sizeof(offset), 0));
}

PBRT_INLINE PbrtRNG pbrt_rng_default(void) {
    PbrtRNG rng = { PBRT_PCG32_DEFAULT_STATE, PBRT_PCG32_DEFAULT_STREAM };
    return rng;
}

PBRT_INLINE u32 pbrt_rng_u32_bounded(PbrtRNG *rng, u32 b) {
    u32 threshold = (~b + 1u) % b;
    for (;;) {
        u32 r = pbrt_rng_u32(rng);
        if (r >= threshold) return r % b;
    }
}

PBRT_INLINE f32 pbrt_rng_f32(PbrtRNG *rng) {
    return f32_min((f32)pbrt_rng_u32(rng) * 0x1p-32f, 0x1.fffffep-1f);
}

PBRT_INLINE f64 pbrt_rng_f64(PbrtRNG *rng) {
    u64 hi = (u64)pbrt_rng_u32(rng) << 32;
    u64 lo = (u64)pbrt_rng_u32(rng);
    return f64_min((f64)(hi | lo) * 0x1p-64, 0x1.fffffffffffffp-1);
}

PBRT_INLINE Float pbrt_rng_float(PbrtRNG *rng) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    return pbrt_rng_f64(rng);
#else
    return pbrt_rng_f32(rng);
#endif
}

PBRT_INLINE void pbrt_rng_advance(PbrtRNG *rng, i64 idelta) {
    u64 cur_mult = PBRT_PCG32_MULT;
    u64 cur_plus = rng->inc;
    u64 acc_mult = 1ULL;
    u64 acc_plus = 0ULL;
    u64 delta = (u64)idelta;
    while (delta > 0ULL) {
        if (delta & 1ULL) {
            acc_mult *= cur_mult;
            acc_plus = acc_plus * cur_mult + cur_plus;
        }
        cur_plus = (cur_mult + 1ULL) * cur_plus;
        cur_mult *= cur_mult;
        delta >>= 1;
    }
    rng->state = acc_mult * rng->state + acc_plus;
}

/* ============================================================================
 * Vector, Point, and Bounds Types
 * ============================================================================ */

typedef struct Vec2f { Float x, y; } Vec2f;
typedef struct Vec3f { Float x, y, z; } Vec3f;
typedef struct Vec4f { Float x, y, z, w; } Vec4f;
typedef struct Point2i { i32 x, y; } Point2i;

typedef struct Bounds2i { Point2i pmin, pmax; } Bounds2i;
typedef struct Bounds2f { Vec2f pmin, pmax; } Bounds2f;
typedef struct Bounds3f { Vec3f pmin, pmax; } Bounds3f;

/* Vec2f */
PBRT_INLINE Vec2f vec2(Float x, Float y) { return (Vec2f){ x, y }; }
PBRT_INLINE Vec2f v2_add(Vec2f a, Vec2f b) { return (Vec2f){ a.x + b.x, a.y + b.y }; }
PBRT_INLINE Vec2f v2_sub(Vec2f a, Vec2f b) { return (Vec2f){ a.x - b.x, a.y - b.y }; }
PBRT_INLINE Vec2f v2_mul(Vec2f a, Vec2f b) { return (Vec2f){ a.x * b.x, a.y * b.y }; }
PBRT_INLINE Vec2f v2_scale(Vec2f a, Float s) { return (Vec2f){ a.x * s, a.y * s }; }
PBRT_INLINE Vec2f v2_neg(Vec2f a) { return (Vec2f){ -a.x, -a.y }; }
PBRT_INLINE Vec2f v2_abs(Vec2f a) { return (Vec2f){ cf_fabs(a.x), cf_fabs(a.y) }; }
PBRT_INLINE Vec2f v2_min(Vec2f a, Vec2f b) { return (Vec2f){ cf_min(a.x, b.x), cf_min(a.y, b.y) }; }
PBRT_INLINE Vec2f v2_max(Vec2f a, Vec2f b) { return (Vec2f){ cf_max(a.x, b.x), cf_max(a.y, b.y) }; }
PBRT_INLINE Vec2f v2_lerp(Float t, Vec2f a, Vec2f b) { return (Vec2f){ cf_lerp(t, a.x, b.x), cf_lerp(t, a.y, b.y) }; }
PBRT_INLINE Float   v2_dot(Vec2f a, Vec2f b) { return a.x * b.x + a.y * b.y; }
PBRT_INLINE Float   v2_len_sq(Vec2f a) { return a.x * a.x + a.y * a.y; }
PBRT_INLINE Float   v2_len(Vec2f a) { return cf_sqrt(v2_len_sq(a)); }

/* Vec3f */
PBRT_INLINE Vec3f vec3(Float x, Float y, Float z) { return (Vec3f){ x, y, z }; }
PBRT_INLINE Vec3f vec3_splat(Float v) { return (Vec3f){ v, v, v }; }
PBRT_INLINE Vec3f v3_add(Vec3f a, Vec3f b) { return (Vec3f){ a.x + b.x, a.y + b.y, a.z + b.z }; }
PBRT_INLINE Vec3f v3_sub(Vec3f a, Vec3f b) { return (Vec3f){ a.x - b.x, a.y - b.y, a.z - b.z }; }
PBRT_INLINE Vec3f v3_mul(Vec3f a, Vec3f b) { return (Vec3f){ a.x * b.x, a.y * b.y, a.z * b.z }; }
PBRT_INLINE Vec3f v3_scale(Vec3f a, Float s) { return (Vec3f){ a.x * s, a.y * s, a.z * s }; }
/* v4 Tuple3 divides each component. A rounded reciprocal can change
 * a direction by one ULP or overflow even for finite quotients. */
PBRT_INLINE Vec3f v3_div(Vec3f a, Float s) { return (Vec3f){ a.x / s, a.y / s, a.z / s }; }
PBRT_INLINE Vec3f v3_neg(Vec3f a) { return (Vec3f){ -a.x, -a.y, -a.z }; }
PBRT_INLINE Vec3f v3_abs(Vec3f a) { return (Vec3f){ cf_fabs(a.x), cf_fabs(a.y), cf_fabs(a.z) }; }
PBRT_INLINE Vec3f v3_min(Vec3f a, Vec3f b) { return (Vec3f){ cf_min(a.x, b.x), cf_min(a.y, b.y), cf_min(a.z, b.z) }; }
PBRT_INLINE Vec3f v3_max(Vec3f a, Vec3f b) { return (Vec3f){ cf_max(a.x, b.x), cf_max(a.y, b.y), cf_max(a.z, b.z) }; }
PBRT_INLINE Vec3f v3_lerp(Float t, Vec3f a, Vec3f b) {
    return (Vec3f){ cf_lerp(t, a.x, b.x), cf_lerp(t, a.y, b.y), cf_lerp(t, a.z, b.z) };
}
PBRT_INLINE Float v3_dot(Vec3f a, Vec3f b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
PBRT_INLINE Float v3_abs_dot(Vec3f a, Vec3f b) { return cf_fabs(v3_dot(a, b)); }

/* v4 overloads Dot for Normal3f. Its compensated Y/Z sum is distinct
 * from the plain vector dot used for coordinate frame components. */
PBRT_INLINE Float v3_dot_normal(Vec3f v, Vec3f n) {
    return cf_fma(n.x, v.x, pbrt_sum_of_products(n.y, v.y, n.z, v.z));
}
PBRT_INLINE Float v3_abs_dot_normal(Vec3f v, Vec3f n) {
    return cf_fabs(v3_dot_normal(v, n));
}

PBRT_INLINE Vec3f v3_cross(Vec3f v, Vec3f w) {
    return (Vec3f){
        pbrt_diff_of_products(v.y, w.z, v.z, w.y),
        pbrt_diff_of_products(v.z, w.x, v.x, w.z),
        pbrt_diff_of_products(v.x, w.y, v.y, w.x)
    };
}
PBRT_INLINE Float v3_len_sq(Vec3f a) { return a.x * a.x + a.y * a.y + a.z * a.z; }
PBRT_INLINE Float v3_len(Vec3f a) { return cf_sqrt(v3_len_sq(a)); }
PBRT_INLINE Vec3f v3_norm(Vec3f a) {
    Float l2 = v3_len_sq(a);
    if (l2 == PBRT_F(0.0)) return (Vec3f){ PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
    return v3_div(a, cf_sqrt(l2));
}
/* Fused length reduction for callers that explicitly require this order,
 * not the CPU surface frame or its transformed directions. */
PBRT_INLINE Vec3f v3_norm_y_first(Vec3f a) {
    Float l2 = cf_fma(a.z, a.z, cf_fma(a.x, a.x, a.y * a.y));
    if (l2 == PBRT_F(0.0)) return (Vec3f){ PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
    return v3_div(a, cf_sqrt(l2));
}
/* Match v4o/cs/ll explicit FMA dot product order (y*y first, then x, then z). */
PBRT_INLINE Float v3_dot_y_first(Vec3f a, Vec3f b) {
    return cf_fma(a.z, b.z, cf_fma(a.x, b.x, a.y * b.y));
}
PBRT_INLINE Float v3_dist_sq(Vec3f a, Vec3f b) { return v3_len_sq(v3_sub(a, b)); }
PBRT_INLINE Float v3_dist(Vec3f a, Vec3f b) { return v3_len(v3_sub(a, b)); }
// The first argument is a surface normal. Near grazing incidence the
// compensated dot can retain a negative sign lost by the vector dot.
PBRT_INLINE Vec3f v3_face_forward(Vec3f v, Vec3f ref) {
    return v3_dot_normal(v, ref) < PBRT_F(0.0) ? v3_neg(v) : v;
}
PBRT_INLINE Float v3_comp(Vec3f v, i32 axis) {
    return axis == 0 ? v.x : (axis == 1 ? v.y : v.z);
}
PBRT_INLINE i32 v3_max_dim(Vec3f v) {
    return (v.x > v.y) ? ((v.x > v.z) ? 0 : 2) : ((v.y > v.z) ? 1 : 2);
}
PBRT_INLINE Float v3_max_comp(Vec3f v) {
    return cf_max(v.x, cf_max(v.y, v.z));
}
PBRT_INLINE Float v3_min_comp(Vec3f v) {
    return cf_min(v.x, cf_min(v.y, v.z));
}
PBRT_INLINE bool v3_has_nan(Vec3f v) {
    return cf_isnan(v.x) || cf_isnan(v.y) || cf_isnan(v.z);
}
/* Preserve the standard order on ordinary data. Scaling a length only
 * after squaring may already have discarded the direction. */
#ifdef PBRT_FLOAT_AS_DOUBLE
constexpr Float PBRT_MIN_NORMAL = 0x1p-1022;
constexpr Float PBRT_GEOMETRY_LIMIT = 0x1p98;
#else
constexpr Float PBRT_MIN_NORMAL = 0x1p-126f;
constexpr Float PBRT_GEOMETRY_LIMIT = 0x1p30f;
#endif

PBRT_INLINE Vec3f v3_interaction_norm(Vec3f a) {
    Float len2 = v3_len_sq(a);
    if (len2 < PBRT_MIN_NORMAL || cf_isinf(len2)) {
        Float scale = v3_max_comp(v3_abs(a));
        if (scale == 0) return a;
        a = v3_div(a, scale);
        len2 = v3_len_sq(a);
    }
    return v3_div(a, cf_sqrt(len2));
}

/* Exponent of a finite nonzero number as in frexp, including subnormals. */
PBRT_INLINE i32 pbrt_binary_exponent(Float x) {
    constexpr i32 fraction = sizeof(Float) == 4 ? 23 : 52;
    constexpr i32 bias = sizeof(Float) == 4 ? 127 : 1023;
    FloatBits bits = Float_to_bits(cf_fabs(x));
    i32 exp = (i32)(bits >> fraction);
    if (exp) return exp - bias + 1;
    if (bits == 0) return 0;
    return (i32)(8 * sizeof(Float)) - __builtin_clzg(bits) - fraction - bias + 1;
}

PBRT_INLINE Float pbrt_geometry_scale(Float m) {
    if (m == 0 || (m >= 1 / PBRT_GEOMETRY_LIMIT && m <= PBRT_GEOMETRY_LIMIT)) return 1;
    constexpr i32 fraction = sizeof(Float) == 4 ? 23 : 52;
    return cf_max(PBRT_MIN_NORMAL, bits_to_Float((Float_to_bits(m) >> fraction) << fraction));
}

/* Keep each determinant at its own exponent until all three components
 * are known. Scaling the whole edge could erase its shortest coordinate. */
static inline Float pbrt_scaled_det(Float a, Float b, Float c, Float d, i32 *exp) {
    i32 ea = pbrt_binary_exponent(a), eb = pbrt_binary_exponent(b);
    i32 ec = pbrt_binary_exponent(c), ed = pbrt_binary_exponent(d);
    i32 l = a != 0 && b != 0 ? ea + eb : -8192;
    i32 r = c != 0 && d != 0 ? ec + ed : -8192;
    i32 common = i32_max(l, r);
    Float value = pbrt_diff_of_products(cf_ldexp(a, l - common - ea), cf_ldexp(b, -eb),
                                        cf_ldexp(c, r - common - ec), cf_ldexp(d, -ed));
    i32 e = pbrt_binary_exponent(value);
    *exp = value == 0 ? -8192 : common + e;
    return cf_ldexp(value, -e);
}

static inline Vec3f v3_scaled_cross(Vec3f a, Vec3f b, i32 *exp) {
    *exp = 0;
    Vec3f extent = v3_max(v3_abs(a), v3_abs(b));
    if (pbrt_geometry_scale(extent.x) == 1 && pbrt_geometry_scale(extent.y) == 1 &&
        pbrt_geometry_scale(extent.z) == 1) {
        Vec3f n = v3_cross(a, b);
        if (v3_len_sq(n) >= PBRT_MIN_NORMAL) return n;
    }
    if (!cf_isfinite(extent.x) || !cf_isfinite(extent.y) || !cf_isfinite(extent.z) ||
        v3_has_nan(a) || v3_has_nan(b)) return v3_cross(a, b);
    i32 ex, ey, ez;
    Float x = pbrt_scaled_det(a.y, b.z, a.z, b.y, &ex);
    Float y = pbrt_scaled_det(a.z, b.x, a.x, b.z, &ey);
    Float z = pbrt_scaled_det(a.x, b.y, a.y, b.x, &ez);
    *exp = i32_max(ex, i32_max(ey, ez));
    return vec3(cf_ldexp(x, ex - *exp), cf_ldexp(y, ey - *exp), cf_ldexp(z, ez - *exp));
}

PBRT_INLINE Vec3f v3_direction_cross(Vec3f a, Vec3f b) {
    i32 exp;
    return v3_scaled_cross(a, b, &exp);
}

PBRT_INLINE Vec3f v3_gram_schmidt(Vec3f v, Vec3f w) {
    return v3_sub(v, v3_scale(w, v3_dot(v, w)));
}

/* Vec4f */
PBRT_INLINE Vec4f vec4(Float x, Float y, Float z, Float w) { return (Vec4f){ x, y, z, w }; }
PBRT_INLINE Vec4f v4_add(Vec4f a, Vec4f b) { return (Vec4f){ a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w }; }
PBRT_INLINE Vec4f v4_sub(Vec4f a, Vec4f b) { return (Vec4f){ a.x - b.x, a.y - b.y, a.z - b.z, a.w - b.w }; }
PBRT_INLINE Vec4f v4_scale(Vec4f a, Float s) { return (Vec4f){ a.x * s, a.y * s, a.z * s, a.w * s }; }
PBRT_INLINE Float   v4_dot(Vec4f a, Vec4f b) { return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w; }

/* Point2i & Bounds2i */
PBRT_INLINE Point2i pt2i(i32 x, i32 y) { return (Point2i){ x, y }; }
PBRT_INLINE Bounds2i bounds2i_empty(void) {
    return (Bounds2i){ { INT32_MAX, INT32_MAX }, { INT32_MIN, INT32_MIN } };
}
PBRT_INLINE Bounds2i bounds2i_make(Point2i a, Point2i b) {
    return (Bounds2i){
        { i32_min(a.x, b.x), i32_min(a.y, b.y) },
        { i32_max(a.x, b.x), i32_max(a.y, b.y) }
    };
}
PBRT_INLINE i64 bounds2i_area(Bounds2i b) {
    if (b.pmax.x <= b.pmin.x || b.pmax.y <= b.pmin.y) return 0;
    return (i64)(b.pmax.x - b.pmin.x) * (i64)(b.pmax.y - b.pmin.y);
}
PBRT_INLINE Bounds2i bounds2i_intersect(Bounds2i a, Bounds2i b) {
    return (Bounds2i){
        { i32_max(a.pmin.x, b.pmin.x), i32_max(a.pmin.y, b.pmin.y) },
        { i32_min(a.pmax.x, b.pmax.x), i32_min(a.pmax.y, b.pmax.y) }
    };
}

/* Bounds2f */
PBRT_INLINE Bounds2f bounds2f_empty(void) {
    return (Bounds2f){ { PBRT_INF, PBRT_INF }, { -PBRT_INF, -PBRT_INF } };
}
PBRT_INLINE Bounds2f bounds2f_make(Vec2f a, Vec2f b) {
    return (Bounds2f){ v2_min(a, b), v2_max(a, b) };
}
PBRT_INLINE Vec2f bounds2f_diagonal(Bounds2f b) { return v2_sub(b.pmax, b.pmin); }
PBRT_INLINE Float   bounds2f_area(Bounds2f b) {
    Vec2f d = bounds2f_diagonal(b);
    return (d.x > PBRT_F(0.0) && d.y > PBRT_F(0.0)) ? (d.x * d.y) : PBRT_F(0.0);
}
PBRT_INLINE Vec2f bounds2f_lerp(Bounds2f b, Vec2f t) {
    return (Vec2f){ cf_lerp(t.x, b.pmin.x, b.pmax.x), cf_lerp(t.y, b.pmin.y, b.pmax.y) };
}
PBRT_INLINE Vec2f bounds2f_offset(Bounds2f b, Vec2f p) {
    Vec2f o = v2_sub(p, b.pmin);
    if (b.pmax.x > b.pmin.x) o.x /= (b.pmax.x - b.pmin.x);
    if (b.pmax.y > b.pmin.y) o.y /= (b.pmax.y - b.pmin.y);
    return o;
}

/* Bounds3f */
PBRT_INLINE Bounds3f bounds3f_empty(void) {
    return (Bounds3f){ { PBRT_INF, PBRT_INF, PBRT_INF }, { -PBRT_INF, -PBRT_INF, -PBRT_INF } };
}
PBRT_INLINE Bounds3f bounds3f_make(Vec3f a, Vec3f b) {
    return (Bounds3f){ v3_min(a, b), v3_max(a, b) };
}
PBRT_INLINE Bounds3f bounds3f_union_pt(Bounds3f b, Vec3f p) {
    return (Bounds3f){ v3_min(b.pmin, p), v3_max(b.pmax, p) };
}
PBRT_INLINE Bounds3f bounds3f_union(Bounds3f a, Bounds3f b) {
    return (Bounds3f){ v3_min(a.pmin, b.pmin), v3_max(a.pmax, b.pmax) };
}
PBRT_INLINE Bounds3f bounds3f_intersect(Bounds3f a, Bounds3f b) {
    return (Bounds3f){ v3_max(a.pmin, b.pmin), v3_min(a.pmax, b.pmax) };
}
PBRT_INLINE bool bounds3f_overlaps(Bounds3f a, Bounds3f b) {
    return (a.pmax.x >= b.pmin.x && a.pmin.x <= b.pmax.x) &&
           (a.pmax.y >= b.pmin.y && a.pmin.y <= b.pmax.y) &&
           (a.pmax.z >= b.pmin.z && a.pmin.z <= b.pmax.z);
}
PBRT_INLINE bool bounds3f_inside(Vec3f p, Bounds3f b) {
    return (p.x >= b.pmin.x && p.x <= b.pmax.x) &&
           (p.y >= b.pmin.y && p.y <= b.pmax.y) &&
           (p.z >= b.pmin.z && p.z <= b.pmax.z);
}
PBRT_INLINE Vec3f bounds3f_diagonal(Bounds3f b) { return v3_sub(b.pmax, b.pmin); }
PBRT_INLINE Float bounds3f_surface_area(Bounds3f b) {
    Vec3f d = bounds3f_diagonal(b);
    return PBRT_F(2.0) * (d.x * d.y + d.x * d.z + d.y * d.z);
}
PBRT_INLINE i32 bounds3f_max_dim(Bounds3f b) { return v3_max_dim(bounds3f_diagonal(b)); }
PBRT_INLINE Vec3f bounds3f_corner(Bounds3f b, i32 c) {
    return (Vec3f){
        (c & 1) ? b.pmax.x : b.pmin.x,
        (c & 2) ? b.pmax.y : b.pmin.y,
        (c & 4) ? b.pmax.z : b.pmin.z
    };
}
PBRT_INLINE Vec3f bounds3f_lerp(Bounds3f b, Vec3f t) {
    return (Vec3f){
        cf_lerp(t.x, b.pmin.x, b.pmax.x),
        cf_lerp(t.y, b.pmin.y, b.pmax.y),
        cf_lerp(t.z, b.pmin.z, b.pmax.z)
    };
}
PBRT_INLINE Vec3f bounds3f_offset(Bounds3f b, Vec3f p) {
    Vec3f o = v3_sub(p, b.pmin);
    if (b.pmax.x > b.pmin.x) o.x /= (b.pmax.x - b.pmin.x);
    if (b.pmax.y > b.pmin.y) o.y /= (b.pmax.y - b.pmin.y);
    if (b.pmax.z > b.pmin.z) o.z /= (b.pmax.z - b.pmin.z);
    return o;
}

/* ============================================================================
 * Spherical Coordinates, ONB, Frame, Octahedral Equal-Area Mapping
 * ============================================================================ */

PBRT_INLINE Float  pbrt_cos_theta(Vec3f w)     { return w.z; }
PBRT_INLINE Float  pbrt_cos2_theta(Vec3f w)    { return w.z * w.z; }
PBRT_INLINE Float  pbrt_abs_cos_theta(Vec3f w) { return cf_fabs(w.z); }
PBRT_INLINE Float  pbrt_sin2_theta(Vec3f w)    { return cf_max(PBRT_F(0.0), PBRT_F(1.0) - pbrt_cos2_theta(w)); }
PBRT_INLINE Float  pbrt_sin_theta(Vec3f w)     { return cf_sqrt(pbrt_sin2_theta(w)); }
PBRT_INLINE Float  pbrt_tan_theta(Vec3f w)     { return pbrt_sin_theta(w) / w.z; }
PBRT_INLINE Float  pbrt_tan2_theta(Vec3f w)    { return pbrt_sin2_theta(w) / pbrt_cos2_theta(w); }

PBRT_INLINE Float pbrt_cos_phi(Vec3f w) {
    Float st = pbrt_sin_theta(w);
    return (st == PBRT_F(0.0)) ? PBRT_F(1.0) : cf_clamp(w.x / st, -PBRT_F(1.0), PBRT_F(1.0));
}
PBRT_INLINE Float pbrt_sin_phi(Vec3f w) {
    Float st = pbrt_sin_theta(w);
    return (st == PBRT_F(0.0)) ? PBRT_F(0.0) : cf_clamp(w.y / st, -PBRT_F(1.0), PBRT_F(1.0));
}
PBRT_INLINE Float pbrt_cos2_phi(Vec3f w) { Float c = pbrt_cos_phi(w); return c * c; }
PBRT_INLINE Float pbrt_sin2_phi(Vec3f w) { Float s = pbrt_sin_phi(w); return s * s; }
PBRT_INLINE bool pbrt_same_hemisphere(Vec3f w, Vec3f wp) { return w.z * wp.z > PBRT_F(0.0); }

PBRT_INLINE Float pbrt_spherical_theta(Vec3f v) { return cf_safe_acos(v.z); }
PBRT_INLINE Float pbrt_spherical_phi(Vec3f v) {
    Float p = cf_atan2(v.y, v.x);
    return (p < PBRT_F(0.0)) ? (p + PBRT_F(2.0) * PBRT_PI) : p;
}

PBRT_INLINE Vec3f pbrt_spherical_direction(Float sin_theta, Float cos_theta, Float phi) {
    Float s, c;
    cf_fast_sincos(phi, &s, &c);
    Float st = cf_clamp(sin_theta, -PBRT_F(1.0), PBRT_F(1.0));
    return (Vec3f){
        st * c,
        st * s,
        cf_clamp(cos_theta, -PBRT_F(1.0), PBRT_F(1.0))
    };
}

/* Duff et al. branchless ONB matching pbrt-v4 CoordinateSystem */
PBRT_INLINE void pbrt_coordinate_system(Vec3f v1, Vec3f *v2, Vec3f *v3) {
    Float sign = cf_copysign(PBRT_F(1.0), v1.z);
    Float a = -PBRT_F(1.0) / (sign + v1.z);
    Float b = v1.x * v1.y * a;
    *v2 = (Vec3f){ PBRT_F(1.0) + sign * v1.x * v1.x * a, sign * b, -sign * v1.x };
    *v3 = (Vec3f){ b, sign + v1.y * v1.y * a, -v1.y };
}

typedef struct Frame {
    Vec3f x, y, z;
} Frame;

PBRT_INLINE Frame frame_identity(void) {
    return (Frame){ {1, 0, 0}, {0, 1, 0}, {0, 0, 1} };
}

PBRT_INLINE Frame frame_from_z(Vec3f z) {
    Vec3f x, y;
    pbrt_coordinate_system(z, &x, &y);
    return (Frame){ x, y, z };
}

PBRT_INLINE Frame frame_from_xz(Vec3f x, Vec3f z) {
    return (Frame){ x, v3_cross(z, x), z };
}

PBRT_INLINE Frame frame_from_xy(Vec3f x, Vec3f y) {
    return (Frame){ x, y, v3_cross(x, y) };
}

PBRT_INLINE Vec3f frame_to_local(Frame f, Vec3f v) {
    return (Vec3f){ v3_dot(v, f.x), v3_dot(v, f.y), v3_dot(v, f.z) };
}

PBRT_INLINE Vec3f frame_from_local(Frame f, Vec3f v) {
    /* Frame::FromLocal rounds each product, including for AO and sampled lights. */
    return v3_add(v3_add(v3_scale(f.x, v.x), v3_scale(f.y, v.y)), v3_scale(f.z, v.z));
}

/* Clarberg Equal-Area Octahedral Square <-> Sphere mapping (exact pbrt-v4) */
PBRT_INLINE Vec3f pbrt_equal_area_square_to_sphere(Vec2f p) {
    Float u = PBRT_F(2.0) * p.x - PBRT_F(1.0);
    Float v = PBRT_F(2.0) * p.y - PBRT_F(1.0);
    Float up = cf_fabs(u);
    Float vp = cf_fabs(v);

    Float signed_dist = PBRT_F(1.0) - (up + vp);
    Float d = cf_fabs(signed_dist);
    Float r = PBRT_F(1.0) - d;

    Float phi = ((r == PBRT_F(0.0)) ? PBRT_F(1.0) : ((vp - up) / r + PBRT_F(1.0))) * PBRT_PI_OVER_4;
    // Round the squared radius before both subtractions as in EqualAreaSquareToSphere.
    Float r2 = r * r;
    Float z = cf_copysign(PBRT_F(1.0) - r2, signed_dist);

    Float sp, cp;
    cf_sincos(phi, &sp, &cp);
    Float cos_phi = cf_copysign(cp, u);
    Float sin_phi = cf_copysign(sp, v);
    Float rad = cf_safe_sqrt(PBRT_F(2.0) - r2);
    return (Vec3f){ (cos_phi * r) * rad, (sin_phi * r) * rad, z };
}

PBRT_INLINE Vec2f pbrt_equal_area_sphere_to_square(Vec3f d) {
    Float x = cf_fabs(d.x), y = cf_fabs(d.y), z = cf_fabs(d.z);
    Float r = cf_safe_sqrt(PBRT_F(1.0) - z);

    Float a = cf_max(x, y);
    Float b = cf_min(x, y);
    b = (a == PBRT_F(0.0)) ? PBRT_F(0.0) : (b / a);

    /* 6th-degree minimax polynomial for atan(b) * 2 / pi on [0, 1] */
    const Float t1 =  PBRT_F(0.406758566246788489601959989e-5);
    const Float t2 =  PBRT_F(0.636226545274016134946890922156);
    const Float t3 =  PBRT_F(0.61572017898280213493197203466e-2);
    const Float t4 = -PBRT_F(0.247333733281268944196501420480);
    const Float t5 =  PBRT_F(0.881770664775316294736387951347e-1);
    const Float t6 =  PBRT_F(0.419038818029165735901852432784e-1);
    const Float t7 = -PBRT_F(0.251390972343483509333252996350e-1);
    Float phi = cf_fma(b, cf_fma(b, cf_fma(b, cf_fma(b, cf_fma(b, cf_fma(b, t7, t6), t5), t4), t3), t2), t1);

    if (x < y) phi = PBRT_F(1.0) - phi;
    Float v = phi * r;
    Float u = r - v;

    if (d.z < PBRT_F(0.0)) {
        Float tmp = u;
        u = PBRT_F(1.0) - v;
        v = PBRT_F(1.0) - tmp;
    }

    u = cf_copysign(u, d.x);
    v = cf_copysign(v, d.y);
    return (Vec2f){ PBRT_F(0.5) * (u + PBRT_F(1.0)), PBRT_F(0.5) * (v + PBRT_F(1.0)) };
}

PBRT_INLINE Vec2f pbrt_wrap_equal_area_square(Vec2f uv) {
    if (uv.x < PBRT_F(0.0)) {
        uv.x = -uv.x;
        uv.y = PBRT_F(1.0) - uv.y;
    } else if (uv.x > PBRT_F(1.0)) {
        uv.x = PBRT_F(2.0) - uv.x;
        uv.y = PBRT_F(1.0) - uv.y;
    }
    if (uv.y < PBRT_F(0.0)) {
        uv.x = PBRT_F(1.0) - uv.x;
        uv.y = -uv.y;
    } else if (uv.y > PBRT_F(1.0)) {
        uv.x = PBRT_F(1.0) - uv.x;
        uv.y = PBRT_F(2.0) - uv.y;
    }
    return uv;
}

/* ============================================================================
 * 3x3 & 4x4 Matrices
 * ============================================================================ */

typedef struct Mat3 { Float m[3][3]; } Mat3;
typedef struct Mat4 { Float m[4][4]; } Mat4;

PBRT_INLINE Mat3 mat3_identity(void) {
    return (Mat3){{
        { PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0) }
    }};
}

PBRT_INLINE Mat3 mat3_transpose(Mat3 a) {
    Mat3 r;
    for (i32 i = 0; i < 3; ++i)
        for (i32 j = 0; j < 3; ++j)
            r.m[i][j] = a.m[j][i];
    return r;
}

/* CPU FastExp uses the same scalar kernel for both scalar and packet paths. */
PBRT_INLINE Float pbrt_fast_exp(Float x) { return cf_exp(x); }

PBRT_INLINE Float4 pbrt_fast_exp4(Float4 x) {
    return (Float4){ cf_exp(x[0]), cf_exp(x[1]), cf_exp(x[2]), cf_exp(x[3]) };
}

/* pbrt-v4 util/math.h: evaluate TwoProd and TwoSum from the last pair
 * towards the first, including the grouping of the compensation terms. */
typedef struct { Float value, error; } PbrtProduct;

PBRT_INLINE PbrtProduct pbrt_two_prod(Float a, Float b) {
    Float p = a * b;
    return (PbrtProduct){p, cf_fma(a, b, -p)};
}

PBRT_INLINE PbrtProduct pbrt_dot_prepend(Float a, Float b, PbrtProduct tail) {
    PbrtProduct ab = pbrt_two_prod(a, b);
    Float s = ab.value + tail.value, delta = s - ab.value;
    Float error = (ab.value - (s - delta)) + (tail.value - delta);
    return (PbrtProduct){s, ab.error + (tail.error + error)};
}

PBRT_INLINE Float pbrt_dot3(Float a0, Float b0, Float a1, Float b1, Float a2, Float b2) {
    PbrtProduct p = pbrt_two_prod(a2, b2);
    p = pbrt_dot_prepend(a1, b1, p);
    p = pbrt_dot_prepend(a0, b0, p);
    return p.value + p.error;
}

PBRT_INLINE Float pbrt_dot4(Float a0, Float b0, Float a1, Float b1, Float a2, Float b2,
                          Float a3, Float b3) {
    PbrtProduct p = pbrt_two_prod(a3, b3);
    p = pbrt_dot_prepend(a2, b2, p);
    p = pbrt_dot_prepend(a1, b1, p);
    p = pbrt_dot_prepend(a0, b0, p);
    return p.value + p.error;
}

PBRT_INLINE Float pbrt_dot6(Float a0, Float b0, Float a1, Float b1, Float a2, Float b2,
                          Float a3, Float b3, Float a4, Float b4, Float a5, Float b5) {
    PbrtProduct p = pbrt_two_prod(a5, b5);
    p = pbrt_dot_prepend(a4, b4, p);
    p = pbrt_dot_prepend(a3, b3, p);
    p = pbrt_dot_prepend(a2, b2, p);
    p = pbrt_dot_prepend(a1, b1, p);
    p = pbrt_dot_prepend(a0, b0, p);
    return p.value + p.error;
}

PBRT_INLINE Mat3 mat3_mul(Mat3 a, Mat3 b) {
    Mat3 r;
    // v4's matrix-matrix overload accumulates in increasing k order.
    for (i32 i = 0; i < 3; ++i)
        for (i32 j = 0; j < 3; ++j) {
            Float sum = 0;
            for (i32 k = 0; k < 3; ++k)
                sum = cf_fma(a.m[i][k], b.m[k][j], sum);
            r.m[i][j] = sum;
        }
    return r;
}

PBRT_INLINE Vec3f mat3_mul_vec(Mat3 a, Vec3f v) {
    return (Vec3f){
        a.m[0][0] * v.x + a.m[0][1] * v.y + a.m[0][2] * v.z,
        a.m[1][0] * v.x + a.m[1][1] * v.y + a.m[1][2] * v.z,
        a.m[2][0] * v.x + a.m[2][1] * v.y + a.m[2][2] * v.z
    };
}

PBRT_INLINE Float mat3_det(Mat3 a) {
    Float minor0 = pbrt_diff_of_products(a.m[1][1], a.m[2][2], a.m[1][2], a.m[2][1]);
    Float minor1 = pbrt_diff_of_products(a.m[1][0], a.m[2][2], a.m[1][2], a.m[2][0]);
    Float minor2 = pbrt_diff_of_products(a.m[1][0], a.m[2][1], a.m[1][1], a.m[2][0]);
    return cf_fma(a.m[0][2], minor2,
                  pbrt_diff_of_products(a.m[0][0], minor0, a.m[0][1], minor1));
}

PBRT_INLINE bool mat3_inverse(Mat3 a, Mat3 *out) {
    Float det = mat3_det(a);
    if (det == 0 || !cf_isfinite(det)) return false;
    Float inv = PBRT_F(1.0) / det;
    Mat3 r;
    for (i32 i = 0; i < 3; ++i) {
        i32 x = (i + 1) % 3, y = (i + 2) % 3;
        for (i32 j = 0; j < 3; ++j) {
            i32 u = (j + 1) % 3, v = (j + 2) % 3;
            r.m[i][j] = inv * pbrt_diff_of_products(a.m[u][x], a.m[v][y], a.m[u][y], a.m[v][x]);
            if (!cf_isfinite(r.m[i][j])) return false;
        }
    }
    *out = r;
    return true;
}

PBRT_INLINE Mat4 mat4_identity(void) {
    return (Mat4){{
        { PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0) }
    }};
}

PBRT_INLINE Mat4 mat4_transpose(Mat4 a) {
    Mat4 r;
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            r.m[i][j] = a.m[j][i];
    return r;
}

PBRT_INLINE Mat4 mat4_mul(Mat4 a, Mat4 b) {
    Mat4 r;
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            r.m[i][j] = pbrt_dot4(a.m[i][0], b.m[0][j],
                                    a.m[i][1], b.m[1][j],
                                    a.m[i][2], b.m[2][j],
                                    a.m[i][3], b.m[3][j]);
    return r;
}

PBRT_INLINE Float mat4_det3x3(Mat4 a) {
    Float minor0 = pbrt_diff_of_products(a.m[1][1], a.m[2][2], a.m[1][2], a.m[2][1]);
    Float minor1 = pbrt_diff_of_products(a.m[1][0], a.m[2][2], a.m[1][2], a.m[2][0]);
    Float minor2 = pbrt_diff_of_products(a.m[1][0], a.m[2][1], a.m[1][1], a.m[2][0]);
    return cf_fma(a.m[0][2], minor2,
                  pbrt_diff_of_products(a.m[0][0], minor0, a.m[0][1], minor1));
}

/* Compensated Laplace expansion from pbrt-v4 (via Google Ion, Apache-2.0).
 * The signs and order of the six products in the determinant matter. */
/* A small entry in a column with a very large peak may be essential
 * for its own row. Combine the two exponents before scaling each entry. */
PBRT_INLINE bool mat4_needs_balance(Mat4 a) {
    if (a.m[3][0] != 0 || a.m[3][1] != 0 || a.m[3][2] != 0 || a.m[3][3] != 1)
        return false;
    for (i32 i = 0; i < 3; ++i) {
        Float row = 0, col = 0;
        for (i32 j = 0; j < 3; ++j) {
            row = cf_max(row, cf_fabs(a.m[i][j]));
            col = cf_max(col, cf_fabs(a.m[j][i]));
        }
        if (pbrt_geometry_scale(row) != 1 || pbrt_geometry_scale(col) != 1)
            return true;
    }
    return false;
}

static bool mat4_inverse_balanced(Mat4 a, Mat4 *out) {
    i32 row[3], col[3], exp[3][3];
    for (i32 j = 0; j < 3; ++j) {
        col[j] = -8192;
        for (i32 i = 0; i < 3; ++i) {
            Float x = a.m[i][j];
            if (!cf_isfinite(x)) return false;
            exp[i][j] = pbrt_binary_exponent(x) - 1;
            if (x != 0 && exp[i][j] > col[j]) col[j] = exp[i][j];
        }
        if (col[j] == -8192) return false;
    }

    Mat3 linear;
    for (i32 i = 0; i < 3; ++i) {
        row[i] = -8192;
        for (i32 j = 0; j < 3; ++j)
            if (a.m[i][j] != 0 && exp[i][j] - col[j] > row[i])
                row[i] = exp[i][j] - col[j];
        if (row[i] == -8192) return false;
        for (i32 j = 0; j < 3; ++j)
            linear.m[i][j] = cf_ldexp(a.m[i][j], -row[i] - col[j]);
    }

    Mat3 inverse;
    if (!mat3_inverse(linear, &inverse)) return false;
    Mat4 result = mat4_identity();
    for (i32 i = 0; i < 3; ++i) {
        for (i32 j = 0; j < 3; ++j) {
            result.m[i][j] = cf_ldexp(inverse.m[i][j], -col[i] - row[j]);
            if (!cf_isfinite(result.m[i][j])) return false;
        }
        result.m[i][3] = -pbrt_dot3(result.m[i][0], a.m[0][3], result.m[i][1], a.m[1][3],
                                     result.m[i][2], a.m[2][3]);
        if (!cf_isfinite(result.m[i][3])) return false;
    }
    *out = result;
    return true;
}

PBRT_INLINE bool mat4_inverse(Mat4 a, Mat4 *out) {
    if (mat4_needs_balance(a)) return mat4_inverse_balanced(a, out);
    const Float (*m)[4] = a.m;
    Float s0 = pbrt_diff_of_products(m[0][0], m[1][1], m[1][0], m[0][1]);
    Float s1 = pbrt_diff_of_products(m[0][0], m[1][2], m[1][0], m[0][2]);
    Float s2 = pbrt_diff_of_products(m[0][0], m[1][3], m[1][0], m[0][3]);
    Float s3 = pbrt_diff_of_products(m[0][1], m[1][2], m[1][1], m[0][2]);
    Float s4 = pbrt_diff_of_products(m[0][1], m[1][3], m[1][1], m[0][3]);
    Float s5 = pbrt_diff_of_products(m[0][2], m[1][3], m[1][2], m[0][3]);
    Float c0 = pbrt_diff_of_products(m[2][0], m[3][1], m[3][0], m[2][1]);
    Float c1 = pbrt_diff_of_products(m[2][0], m[3][2], m[3][0], m[2][2]);
    Float c2 = pbrt_diff_of_products(m[2][0], m[3][3], m[3][0], m[2][3]);
    Float c3 = pbrt_diff_of_products(m[2][1], m[3][2], m[3][1], m[2][2]);
    Float c4 = pbrt_diff_of_products(m[2][1], m[3][3], m[3][1], m[2][3]);
    Float c5 = pbrt_diff_of_products(m[2][2], m[3][3], m[3][2], m[2][3]);
    Float det = pbrt_dot6(s0, c5, -s1, c4, s2, c3, s3, c2, s5, c0, -s4, c1);
    if (det == 0 || !cf_isfinite(det)) return false;
    Float inv = PBRT_F(1.0) / det;
    Mat4 r;
    r.m[0][0] = inv * pbrt_dot3(m[1][1], c5, m[1][3], c3, -m[1][2], c4);
    r.m[0][1] = inv * pbrt_dot3(-m[0][1], c5, m[0][2], c4, -m[0][3], c3);
    r.m[0][2] = inv * pbrt_dot3(m[3][1], s5, m[3][3], s3, -m[3][2], s4);
    r.m[0][3] = inv * pbrt_dot3(-m[2][1], s5, m[2][2], s4, -m[2][3], s3);
    r.m[1][0] = inv * pbrt_dot3(-m[1][0], c5, m[1][2], c2, -m[1][3], c1);
    r.m[1][1] = inv * pbrt_dot3(m[0][0], c5, m[0][3], c1, -m[0][2], c2);
    r.m[1][2] = inv * pbrt_dot3(-m[3][0], s5, m[3][2], s2, -m[3][3], s1);
    r.m[1][3] = inv * pbrt_dot3(m[2][0], s5, m[2][3], s1, -m[2][2], s2);
    r.m[2][0] = inv * pbrt_dot3(m[1][0], c4, m[1][3], c0, -m[1][1], c2);
    r.m[2][1] = inv * pbrt_dot3(-m[0][0], c4, m[0][1], c2, -m[0][3], c0);
    r.m[2][2] = inv * pbrt_dot3(m[3][0], s4, m[3][3], s0, -m[3][1], s2);
    r.m[2][3] = inv * pbrt_dot3(-m[2][0], s4, m[2][1], s2, -m[2][3], s0);
    r.m[3][0] = inv * pbrt_dot3(-m[1][0], c3, m[1][1], c1, -m[1][2], c0);
    r.m[3][1] = inv * pbrt_dot3(m[0][0], c3, m[0][2], c0, -m[0][1], c1);
    r.m[3][2] = inv * pbrt_dot3(-m[3][0], s3, m[3][1], s1, -m[3][2], s0);
    r.m[3][3] = inv * pbrt_dot3(m[2][0], s3, m[2][2], s0, -m[2][1], s1);
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            if (!cf_isfinite(r.m[i][j])) return false;
    *out = r;
    return true;
}

/* ============================================================================
 * Ray, RayDiff, OffsetRayOrigin & SurfaceInteraction
 * ============================================================================ */

typedef struct Ray {
    Vec3f o;
    Vec3f d;
    Float   time;
    i32   medium_id;
} Ray;

typedef struct RayDiff {
    Ray   ray;
    bool  has_diffs;
    Vec3f rx_o, rx_d;
    Vec3f ry_o, ry_d;
} RayDiff;

PBRT_INLINE Ray ray_make(Vec3f o, Vec3f d, Float time, i32 medium_id) {
    return (Ray){ o, d, time, medium_id };
}

PBRT_INLINE Vec3f ray_at(Ray r, Float t) {
    return v3_add(r.o, v3_scale(r.d, t));
}

PBRT_INLINE void ray_diff_scale(RayDiff *rd, Float s) {
    rd->rx_o = v3_add(rd->ray.o, v3_scale(v3_sub(rd->rx_o, rd->ray.o), s));
    rd->ry_o = v3_add(rd->ray.o, v3_scale(v3_sub(rd->ry_o, rd->ray.o), s));
    rd->rx_d = v3_add(rd->ray.d, v3_scale(v3_sub(rd->rx_d, rd->ray.d), s));
    rd->ry_d = v3_add(rd->ray.d, v3_scale(v3_sub(rd->ry_d, rd->ray.d), s));
}

/* Exact pbrt-v4 OffsetRayOrigin with ULP rounding away from p */
PBRT_INLINE Vec3f pbrt_offset_ray_origin(Vec3f p, Vec3f p_err, Vec3f n, Vec3f w) {
    Float d = v3_dot_normal(p_err, v3_abs(n));
    Vec3f offset = v3_scale(n, d);
    if (v3_dot_normal(w, n) < PBRT_F(0.0)) offset = v3_neg(offset);
    Vec3f po = v3_add(p, offset);
    if (offset.x > PBRT_F(0.0)) po.x = pbrt_next_float_up(po.x);
    else if (offset.x < PBRT_F(0.0)) po.x = pbrt_next_float_down(po.x);
    if (offset.y > PBRT_F(0.0)) po.y = pbrt_next_float_up(po.y);
    else if (offset.y < PBRT_F(0.0)) po.y = pbrt_next_float_down(po.y);
    if (offset.z > PBRT_F(0.0)) po.z = pbrt_next_float_up(po.z);
    else if (offset.z < PBRT_F(0.0)) po.z = pbrt_next_float_down(po.z);
    return po;
}

PBRT_INLINE Ray pbrt_spawn_ray(Vec3f p, Vec3f p_err, Vec3f n, Float time, Vec3f d, i32 medium_id) {
    return (Ray){ pbrt_offset_ray_origin(p, p_err, n, d), d, time, medium_id };
}

PBRT_INLINE Ray pbrt_spawn_ray_to(Vec3f p_from, Vec3f err_from, Vec3f n_from, Float time,
                                  Vec3f p_to, Vec3f err_to, Vec3f n_to, i32 medium_id) {
    Vec3f pf = pbrt_offset_ray_origin(p_from, err_from, n_from, v3_sub(p_to, p_from));
    Vec3f pt = pbrt_offset_ray_origin(p_to, err_to, n_to, v3_sub(pf, p_to));
    return (Ray){ pf, v3_sub(pt, pf), time, medium_id };
}

typedef struct SurfaceInteraction {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec3f wo;
    Vec2f uv;
    Vec3f dpdu, dpdv;
    Vec3f dndu, dndv;
    struct {
        Vec3f n;
        Vec3f dpdu, dpdv;
        Vec3f dndu, dndv;
    } shading;
    Vec3f dpdx, dpdy;
    Float   dudx, dvdx, dudy, dvdy;
    Float   time;
    i32   material_id;
    i32   area_light_id;
    i32   medium_inside;
    i32   medium_outside;
    i32   face_index;
    u32   shape_id;
    u32   prim_id;
} SurfaceInteraction;

/* Choose the side from the actual direction after both endpoint offsets. */
PBRT_INLINE i32 pbrt_boundary_medium(Vec3f n, Vec3f d, i32 inside, i32 outside) {
    return inside != outside && v3_dot_normal(d, n) > PBRT_F(0.0) ? outside : inside;
}

/* Equal medium IDs mark a surface without a transition. The incoming
 * medium can still differ from both IDs. */
PBRT_INLINE i32 si_get_medium(const SurfaceInteraction *si, Vec3f w, i32 ray_medium_id) {
    if (si->medium_inside != si->medium_outside)
        return pbrt_boundary_medium(si->n, w, si->medium_inside, si->medium_outside);
    return ray_medium_id;
}

/* BSDF::BSDF takes the shading normal as supplied. The shape or normal
 * map has already constructed dpdu; reprojecting it changes the bits of
 * RenderToLocal(wo) used to seed the layered material walk. */
PBRT_INLINE Frame frame_from_shading(Vec3f dpdu, Vec3f ns) {
    Float len = v3_len(dpdu);
    if (!(len > PBRT_F(0.0)) || !cf_isfinite(len))
        return frame_from_z(ns);
    Vec3f x = v3_div(dpdu, len);
    Frame f = frame_from_xz(x, ns);
    return v3_len_sq(f.y) > PBRT_F(0.0) ? f : frame_from_z(ns);
}

/* SetShadingGeometry compares against the float literal even in FP64.
 * A finite double needs at most 38 divisions. Bound the loop in case
 * the input itself is infinite, but allow a finite length to overflow
 * when squared. Keep the geometric derivatives unchanged. */
PBRT_INLINE void si_set_shading_tangents(SurfaceInteraction *si, Vec3f du, Vec3f dv) {
    for (int i = 0; i < 38 && (v3_len_sq(du) > 1e16f || v3_len_sq(dv) > 1e16f); ++i) {
        du = v3_div(du, 1e8f);
        dv = v3_div(dv, 1e8f);
    }
    si->shading.dpdu = du;
    si->shading.dpdv = dv;
}

PBRT_INLINE Frame si_shading_frame(const SurfaceInteraction *si) {
    Vec3f ns = si->shading.n;
    Float ns_l2 = v3_len_sq(ns);
    if (!(ns_l2 > PBRT_F(0.0)) || !cf_isfinite(ns_l2)) {
        ns = si->n;
        ns_l2 = v3_len_sq(ns);
        if (!(ns_l2 > PBRT_F(0.0)) || !cf_isfinite(ns_l2)) return frame_identity();
    }
    return frame_from_shading(si->shading.dpdu, ns);
}

#endif /* PBRT_CORE_VECMATH_H */
