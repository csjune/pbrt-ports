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

#define PBRT_MACHINE_EPS (FLT_EPSILON * 0.5f)
#define PBRT_FLOAT_MIN   FLT_MIN
#define PBRT_FLOAT_MAX   FLT_MAX

PBRT_INLINE f32 pbrt_gamma(i32 n) {
    return ((f32)n * PBRT_MACHINE_EPS) / (1.0f - (f32)n * PBRT_MACHINE_EPS);
}

PBRT_INLINE f32 pbrt_next_float_up(f32 v) {
    if (c_isinff(v) && v > 0.0f) return v;
    if (v == -0.0f) v = 0.0f;
    u32 ui = f32_to_u32(v);
    if (v >= 0.0f) ++ui;
    else           --ui;
    return u32_to_f32(ui);
}

PBRT_INLINE f32 pbrt_next_float_down(f32 v) {
    if (c_isinff(v) && v < 0.0f) return v;
    if (v == 0.0f) v = -0.0f;
    u32 ui = f32_to_u32(v);
    if (v > 0.0f) --ui;
    else          ++ui;
    return u32_to_f32(ui);
}

PBRT_INLINE f32 pbrt_safe_div(f32 a, f32 b) {
    return b == 0.0f ? 0.0f : (a / b);
}

PBRT_INLINE f32 pbrt_radians(f32 deg) { return deg * (PBRT_PI / 180.0f); }
PBRT_INLINE f32 pbrt_degrees(f32 rad) { return rad * (180.0f / PBRT_PI); }

PBRT_INLINE f32 pbrt_diff_of_products(f32 a, f32 b, f32 c, f32 d) {
    f32 cd = c * d;
    f32 dop = c_fmaf(a, b, -cd);
    f32 err = c_fmaf(-c, d, cd);
    return dop + err;
}

PBRT_INLINE f64 pbrt_diff_of_products_d(f64 a, f64 b, f64 c, f64 d) {
    f64 cd = c * d;
    f64 dop = c_fma(a, b, -cd);
    f64 err = c_fma(-c, d, cd);
    return dop + err;
}

PBRT_INLINE f32 pbrt_sum_of_products(f32 a, f32 b, f32 c, f32 d) {
    f32 cd = c * d;
    f32 sop = c_fmaf(a, b, cd);
    f32 err = c_fmaf(c, d, -cd);
    return sop + err;
}

PBRT_INLINE f32 pbrt_poly2(f32 t, f32 c0, f32 c1, f32 c2) {
    return c_fmaf(t, c_fmaf(t, c2, c1), c0);
}

PBRT_INLINE f32 pbrt_poly3(f32 t, f32 c0, f32 c1, f32 c2, f32 c3) {
    return c_fmaf(t, c_fmaf(t, c_fmaf(t, c3, c2), c1), c0);
}

PBRT_INLINE f32 pbrt_poly4(f32 t, f32 c0, f32 c1, f32 c2, f32 c3, f32 c4) {
    return c_fmaf(t, c_fmaf(t, c_fmaf(t, c_fmaf(t, c4, c3), c2), c1), c0);
}

PBRT_INLINE f32 pbrt_i0(f32 x) {
    f32 val = 0.0f;
    f32 x2i = 1.0f;
    i64 ifact = 1;
    i64 i4 = 1;
    for (i32 i = 0; i < 10; ++i) {
        if (i > 1) ifact *= i;
        val += x2i / (f32)(i4 * ifact * ifact);
        x2i *= x * x;
        i4 *= 4;
    }
    return val;
}

PBRT_INLINE f32 pbrt_log_i0(f32 x) {
    if (x > 12.0f)
        return x + 0.5f * (-c_logf(2.0f * PBRT_PI) + c_logf(1.0f / x) + 1.0f / (8.0f * x));
    return c_logf(pbrt_i0(x));
}

PBRT_INLINE bool pbrt_quadratic_f32(f32 a, f32 b, f32 c, f32 *t0, f32 *t1) {
    if (a == 0.0f) {
        if (b == 0.0f) return false;
        *t0 = *t1 = -c / b;
        return true;
    }
    f32 discrim = pbrt_diff_of_products(b, b, 4.0f * a, c);
    if (discrim < 0.0f) return false;
    f32 root = c_sqrtf(discrim);
    f32 q = -0.5f * (b + c_copysignf(root, b));
    f32 r0 = q / a;
    f32 r1 = c / q;
    if (r0 > r1) { f32 tmp = r0; r0 = r1; r1 = tmp; }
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
    return f32_min((f32)pbrt_rng_u32(rng) * 0x1p-32f, PBRT_ONE_MINUS_EPS);
}

PBRT_INLINE f64 pbrt_rng_f64(PbrtRNG *rng) {
    u64 hi = (u64)pbrt_rng_u32(rng) << 32;
    u64 lo = (u64)pbrt_rng_u32(rng);
    return f64_min((f64)(hi | lo) * 0x1p-64, 0x1.fffffffffffffp-1);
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

typedef struct Vec2f { f32 x, y; } Vec2f;
typedef struct Vec3f { f32 x, y, z; } Vec3f;
typedef struct Vec4f { f32 x, y, z, w; } Vec4f;
typedef struct Point2i { i32 x, y; } Point2i;

typedef struct Bounds2i { Point2i pmin, pmax; } Bounds2i;
typedef struct Bounds2f { Vec2f pmin, pmax; } Bounds2f;
typedef struct Bounds3f { Vec3f pmin, pmax; } Bounds3f;

/* Vec2f */
PBRT_INLINE Vec2f vec2(f32 x, f32 y) { return (Vec2f){ x, y }; }
PBRT_INLINE Vec2f v2_add(Vec2f a, Vec2f b) { return (Vec2f){ a.x + b.x, a.y + b.y }; }
PBRT_INLINE Vec2f v2_sub(Vec2f a, Vec2f b) { return (Vec2f){ a.x - b.x, a.y - b.y }; }
PBRT_INLINE Vec2f v2_mul(Vec2f a, Vec2f b) { return (Vec2f){ a.x * b.x, a.y * b.y }; }
PBRT_INLINE Vec2f v2_scale(Vec2f a, f32 s) { return (Vec2f){ a.x * s, a.y * s }; }
PBRT_INLINE Vec2f v2_neg(Vec2f a) { return (Vec2f){ -a.x, -a.y }; }
PBRT_INLINE Vec2f v2_abs(Vec2f a) { return (Vec2f){ c_fabsf(a.x), c_fabsf(a.y) }; }
PBRT_INLINE Vec2f v2_min(Vec2f a, Vec2f b) { return (Vec2f){ f32_min(a.x, b.x), f32_min(a.y, b.y) }; }
PBRT_INLINE Vec2f v2_max(Vec2f a, Vec2f b) { return (Vec2f){ f32_max(a.x, b.x), f32_max(a.y, b.y) }; }
PBRT_INLINE Vec2f v2_lerp(f32 t, Vec2f a, Vec2f b) { return (Vec2f){ f32_lerp(t, a.x, b.x), f32_lerp(t, a.y, b.y) }; }
PBRT_INLINE f32   v2_dot(Vec2f a, Vec2f b) { return a.x * b.x + a.y * b.y; }
PBRT_INLINE f32   v2_len_sq(Vec2f a) { return a.x * a.x + a.y * a.y; }
PBRT_INLINE f32   v2_len(Vec2f a) { return c_sqrtf(v2_len_sq(a)); }

/* Vec3f */
PBRT_INLINE Vec3f vec3(f32 x, f32 y, f32 z) { return (Vec3f){ x, y, z }; }
PBRT_INLINE Vec3f vec3_splat(f32 v) { return (Vec3f){ v, v, v }; }
PBRT_INLINE Vec3f v3_add(Vec3f a, Vec3f b) { return (Vec3f){ a.x + b.x, a.y + b.y, a.z + b.z }; }
PBRT_INLINE Vec3f v3_sub(Vec3f a, Vec3f b) { return (Vec3f){ a.x - b.x, a.y - b.y, a.z - b.z }; }
PBRT_INLINE Vec3f v3_mul(Vec3f a, Vec3f b) { return (Vec3f){ a.x * b.x, a.y * b.y, a.z * b.z }; }
PBRT_INLINE Vec3f v3_scale(Vec3f a, f32 s) { return (Vec3f){ a.x * s, a.y * s, a.z * s }; }
PBRT_INLINE Vec3f v3_div(Vec3f a, f32 s) { f32 inv = 1.0f / s; return (Vec3f){ a.x * inv, a.y * inv, a.z * inv }; }
PBRT_INLINE Vec3f v3_neg(Vec3f a) { return (Vec3f){ -a.x, -a.y, -a.z }; }
PBRT_INLINE Vec3f v3_abs(Vec3f a) { return (Vec3f){ c_fabsf(a.x), c_fabsf(a.y), c_fabsf(a.z) }; }
PBRT_INLINE Vec3f v3_min(Vec3f a, Vec3f b) { return (Vec3f){ f32_min(a.x, b.x), f32_min(a.y, b.y), f32_min(a.z, b.z) }; }
PBRT_INLINE Vec3f v3_max(Vec3f a, Vec3f b) { return (Vec3f){ f32_max(a.x, b.x), f32_max(a.y, b.y), f32_max(a.z, b.z) }; }
PBRT_INLINE Vec3f v3_lerp(f32 t, Vec3f a, Vec3f b) {
    return (Vec3f){ f32_lerp(t, a.x, b.x), f32_lerp(t, a.y, b.y), f32_lerp(t, a.z, b.z) };
}
PBRT_INLINE f32 v3_dot(Vec3f a, Vec3f b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
PBRT_INLINE f32 v3_abs_dot(Vec3f a, Vec3f b) { return c_fabsf(v3_dot(a, b)); }
PBRT_INLINE Vec3f v3_cross(Vec3f v, Vec3f w) {
    return (Vec3f){
        pbrt_diff_of_products(v.y, w.z, v.z, w.y),
        pbrt_diff_of_products(v.z, w.x, v.x, w.z),
        pbrt_diff_of_products(v.x, w.y, v.y, w.x)
    };
}
PBRT_INLINE f32 v3_len_sq(Vec3f a) { return a.x * a.x + a.y * a.y + a.z * a.z; }
PBRT_INLINE f32 v3_len(Vec3f a) { return c_sqrtf(v3_len_sq(a)); }
PBRT_INLINE Vec3f v3_norm(Vec3f a) {
    f32 l2 = v3_len_sq(a);
    if (l2 == 0.0f) return (Vec3f){ 0.0f, 0.0f, 0.0f };
    return v3_scale(a, 1.0f / c_sqrtf(l2));
}
PBRT_INLINE f32 v3_dist_sq(Vec3f a, Vec3f b) { return v3_len_sq(v3_sub(a, b)); }
PBRT_INLINE f32 v3_dist(Vec3f a, Vec3f b) { return v3_len(v3_sub(a, b)); }
PBRT_INLINE Vec3f v3_face_forward(Vec3f v, Vec3f ref) {
    return v3_dot(v, ref) < 0.0f ? v3_neg(v) : v;
}
PBRT_INLINE f32 v3_comp(Vec3f v, i32 axis) {
    return axis == 0 ? v.x : (axis == 1 ? v.y : v.z);
}
PBRT_INLINE i32 v3_max_dim(Vec3f v) {
    return (v.x > v.y) ? ((v.x > v.z) ? 0 : 2) : ((v.y > v.z) ? 1 : 2);
}
PBRT_INLINE f32 v3_max_comp(Vec3f v) {
    return f32_max(v.x, f32_max(v.y, v.z));
}
PBRT_INLINE f32 v3_min_comp(Vec3f v) {
    return f32_min(v.x, f32_min(v.y, v.z));
}
PBRT_INLINE bool v3_has_nan(Vec3f v) {
    return c_isnanf(v.x) || c_isnanf(v.y) || c_isnanf(v.z);
}
PBRT_INLINE Vec3f v3_gram_schmidt(Vec3f v, Vec3f w) {
    return v3_sub(v, v3_scale(w, v3_dot(v, w)));
}

/* Vec4f */
PBRT_INLINE Vec4f vec4(f32 x, f32 y, f32 z, f32 w) { return (Vec4f){ x, y, z, w }; }
PBRT_INLINE Vec4f v4_add(Vec4f a, Vec4f b) { return (Vec4f){ a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w }; }
PBRT_INLINE Vec4f v4_sub(Vec4f a, Vec4f b) { return (Vec4f){ a.x - b.x, a.y - b.y, a.z - b.z, a.w - b.w }; }
PBRT_INLINE Vec4f v4_scale(Vec4f a, f32 s) { return (Vec4f){ a.x * s, a.y * s, a.z * s, a.w * s }; }
PBRT_INLINE f32   v4_dot(Vec4f a, Vec4f b) { return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w; }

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
PBRT_INLINE f32   bounds2f_area(Bounds2f b) {
    Vec2f d = bounds2f_diagonal(b);
    return (d.x > 0.0f && d.y > 0.0f) ? (d.x * d.y) : 0.0f;
}
PBRT_INLINE Vec2f bounds2f_lerp(Bounds2f b, Vec2f t) {
    return (Vec2f){ f32_lerp(t.x, b.pmin.x, b.pmax.x), f32_lerp(t.y, b.pmin.y, b.pmax.y) };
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
PBRT_INLINE f32 bounds3f_surface_area(Bounds3f b) {
    Vec3f d = bounds3f_diagonal(b);
    return 2.0f * (d.x * d.y + d.x * d.z + d.y * d.z);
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
        f32_lerp(t.x, b.pmin.x, b.pmax.x),
        f32_lerp(t.y, b.pmin.y, b.pmax.y),
        f32_lerp(t.z, b.pmin.z, b.pmax.z)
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

PBRT_INLINE f32  pbrt_cos_theta(Vec3f w)     { return w.z; }
PBRT_INLINE f32  pbrt_cos2_theta(Vec3f w)    { return w.z * w.z; }
PBRT_INLINE f32  pbrt_abs_cos_theta(Vec3f w) { return c_fabsf(w.z); }
PBRT_INLINE f32  pbrt_sin2_theta(Vec3f w)    { return f32_max(0.0f, 1.0f - pbrt_cos2_theta(w)); }
PBRT_INLINE f32  pbrt_sin_theta(Vec3f w)     { return c_sqrtf(pbrt_sin2_theta(w)); }
PBRT_INLINE f32  pbrt_tan_theta(Vec3f w)     { return pbrt_sin_theta(w) / w.z; }
PBRT_INLINE f32  pbrt_tan2_theta(Vec3f w)    { return pbrt_sin2_theta(w) / pbrt_cos2_theta(w); }

PBRT_INLINE f32 pbrt_cos_phi(Vec3f w) {
    f32 st = pbrt_sin_theta(w);
    return (st == 0.0f) ? 1.0f : f32_clamp(w.x / st, -1.0f, 1.0f);
}
PBRT_INLINE f32 pbrt_sin_phi(Vec3f w) {
    f32 st = pbrt_sin_theta(w);
    return (st == 0.0f) ? 0.0f : f32_clamp(w.y / st, -1.0f, 1.0f);
}
PBRT_INLINE f32 pbrt_cos2_phi(Vec3f w) { f32 c = pbrt_cos_phi(w); return c * c; }
PBRT_INLINE f32 pbrt_sin2_phi(Vec3f w) { f32 s = pbrt_sin_phi(w); return s * s; }
PBRT_INLINE bool pbrt_same_hemisphere(Vec3f w, Vec3f wp) { return w.z * wp.z > 0.0f; }

PBRT_INLINE f32 pbrt_spherical_theta(Vec3f v) { return c_safe_acosf(v.z); }
PBRT_INLINE f32 pbrt_spherical_phi(Vec3f v) {
    f32 p = c_atan2f(v.y, v.x);
    return (p < 0.0f) ? (p + 2.0f * PBRT_PI) : p;
}

PBRT_INLINE Vec3f pbrt_spherical_direction(f32 sin_theta, f32 cos_theta, f32 phi) {
    f32 s, c;
    c_fast_sincosf(phi, &s, &c);
    f32 st = f32_clamp(sin_theta, -1.0f, 1.0f);
    return (Vec3f){
        st * c,
        st * s,
        f32_clamp(cos_theta, -1.0f, 1.0f)
    };
}

/* Duff et al. branchless ONB matching pbrt-v4 CoordinateSystem */
PBRT_INLINE void pbrt_coordinate_system(Vec3f v1, Vec3f *v2, Vec3f *v3) {
    f32 sign = c_copysignf(1.0f, v1.z);
    f32 a = -1.0f / (sign + v1.z);
    f32 b = v1.x * v1.y * a;
    *v2 = (Vec3f){ 1.0f + sign * v1.x * v1.x * a, sign * b, -sign * v1.x };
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
    return (Vec3f){
        v.x * f.x.x + v.y * f.y.x + v.z * f.z.x,
        v.x * f.x.y + v.y * f.y.y + v.z * f.z.y,
        v.x * f.x.z + v.y * f.y.z + v.z * f.z.z
    };
}

/* Clarberg Equal-Area Octahedral Square <-> Sphere mapping (exact pbrt-v4) */
PBRT_INLINE Vec3f pbrt_equal_area_square_to_sphere(Vec2f p) {
    f32 u = 2.0f * p.x - 1.0f;
    f32 v = 2.0f * p.y - 1.0f;
    f32 up = c_fabsf(u);
    f32 vp = c_fabsf(v);

    f32 signed_dist = 1.0f - (up + vp);
    f32 d = c_fabsf(signed_dist);
    f32 r = 1.0f - d;

    f32 phi = ((r == 0.0f) ? 1.0f : ((vp - up) / r + 1.0f)) * PBRT_PI_OVER_4;
    f32 z = c_copysignf(1.0f - r * r, signed_dist);

    f32 sp, cp;
    c_sincosf(phi, &sp, &cp);
    f32 cos_phi = c_copysignf(cp, u);
    f32 sin_phi = c_copysignf(sp, v);
    f32 k = r * c_safe_sqrtf(2.0f - r * r);
    return (Vec3f){ cos_phi * k, sin_phi * k, z };
}

PBRT_INLINE Vec2f pbrt_equal_area_sphere_to_square(Vec3f d) {
    f32 x = c_fabsf(d.x), y = c_fabsf(d.y), z = c_fabsf(d.z);
    f32 r = c_safe_sqrtf(1.0f - z);

    f32 a = f32_max(x, y);
    f32 b = f32_min(x, y);
    b = (a == 0.0f) ? 0.0f : (b / a);

    /* 6th-degree minimax polynomial for atan(b) * 2 / pi on [0, 1] */
    const f32 t1 =  0.406758566246788489601959989e-5f;
    const f32 t2 =  0.636226545274016134946890922156f;
    const f32 t3 =  0.61572017898280213493197203466e-2f;
    const f32 t4 = -0.247333733281268944196501420480f;
    const f32 t5 =  0.881770664775316294736387951347e-1f;
    const f32 t6 =  0.419038818029165735901852432784e-1f;
    const f32 t7 = -0.251390972343483509333252996350e-1f;
    f32 phi = c_fmaf(b, c_fmaf(b, c_fmaf(b, c_fmaf(b, c_fmaf(b, c_fmaf(b, t7, t6), t5), t4), t3), t2), t1);

    if (x < y) phi = 1.0f - phi;
    f32 v = phi * r;
    f32 u = r - v;

    if (d.z < 0.0f) {
        f32 tmp = u;
        u = 1.0f - v;
        v = 1.0f - tmp;
    }

    u = c_copysignf(u, d.x);
    v = c_copysignf(v, d.y);
    return (Vec2f){ 0.5f * (u + 1.0f), 0.5f * (v + 1.0f) };
}

PBRT_INLINE Vec2f pbrt_wrap_equal_area_square(Vec2f uv) {
    if (uv.x < 0.0f) {
        uv.x = -uv.x;
        uv.y = 1.0f - uv.y;
    } else if (uv.x > 1.0f) {
        uv.x = 2.0f - uv.x;
        uv.y = 1.0f - uv.y;
    }
    if (uv.y < 0.0f) {
        uv.x = 1.0f - uv.x;
        uv.y = -uv.y;
    } else if (uv.y > 1.0f) {
        uv.x = 1.0f - uv.x;
        uv.y = 2.0f - uv.y;
    }
    return uv;
}

/* ============================================================================
 * 3x3 & 4x4 Matrices
 * ============================================================================ */

typedef struct Mat3 { f32 m[3][3]; } Mat3;
typedef struct Mat4 { f32 m[4][4]; } Mat4;

PBRT_INLINE Mat3 mat3_identity(void) {
    return (Mat3){{
        { 1.0f, 0.0f, 0.0f },
        { 0.0f, 1.0f, 0.0f },
        { 0.0f, 0.0f, 1.0f }
    }};
}

PBRT_INLINE Mat3 mat3_transpose(Mat3 a) {
    Mat3 r;
    for (i32 i = 0; i < 3; ++i)
        for (i32 j = 0; j < 3; ++j)
            r.m[i][j] = a.m[j][i];
    return r;
}

/* pbrt-v4 FastExp: cubic on the fractional base-2 exponent. Guard the
 * conversion to i32 before flooring very large or non-finite inputs. */
PBRT_INLINE f32 pbrt_fast_exp(f32 x) {
    f32 xp = x * 1.442695041f;
    if (xp != xp) return xp;
    if (xp < -127.0f) return 0.0f;
    if (xp >= 128.0f) return __builtin_inff();
    f32 i = c_floorf(xp), f = xp - i;
    f32 q = c_fmaf(f, 0.0781455737f, 0.226173572f);
    q = c_fmaf(f, q, 0.695556856f);
    u32 bits = __builtin_bit_cast(u32, c_fmaf(f, q, 1.0f));
    i32 e = (i32)(bits >> 23) + (i32)i;
    if (e <= 0) return 0.0f;
    if (e >= 255) return __builtin_inff();
    return __builtin_bit_cast(f32, (bits & 0x7fffffu) | ((u32)e << 23));
}

/* pbrt-v4 util/math.h: evaluate TwoProd and TwoSum from the last pair
 * towards the first, including the grouping of the compensation terms. */
typedef struct { f32 value, error; } PbrtProduct;

PBRT_INLINE PbrtProduct pbrt_two_prod(f32 a, f32 b) {
    f32 p = a * b;
    return (PbrtProduct){p, c_fmaf(a, b, -p)};
}

PBRT_INLINE PbrtProduct pbrt_dot_prepend(f32 a, f32 b, PbrtProduct tail) {
    PbrtProduct ab = pbrt_two_prod(a, b);
    f32 s = ab.value + tail.value, delta = s - ab.value;
    f32 error = (ab.value - (s - delta)) + (tail.value - delta);
    return (PbrtProduct){s, ab.error + (tail.error + error)};
}

PBRT_INLINE f32 pbrt_dot3(f32 a0, f32 b0, f32 a1, f32 b1, f32 a2, f32 b2) {
    PbrtProduct p = pbrt_two_prod(a2, b2);
    p = pbrt_dot_prepend(a1, b1, p);
    p = pbrt_dot_prepend(a0, b0, p);
    return p.value + p.error;
}

PBRT_INLINE f32 pbrt_dot4(f32 a0, f32 b0, f32 a1, f32 b1, f32 a2, f32 b2,
                          f32 a3, f32 b3) {
    PbrtProduct p = pbrt_two_prod(a3, b3);
    p = pbrt_dot_prepend(a2, b2, p);
    p = pbrt_dot_prepend(a1, b1, p);
    p = pbrt_dot_prepend(a0, b0, p);
    return p.value + p.error;
}

PBRT_INLINE f32 pbrt_dot6(f32 a0, f32 b0, f32 a1, f32 b1, f32 a2, f32 b2,
                          f32 a3, f32 b3, f32 a4, f32 b4, f32 a5, f32 b5) {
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
    for (i32 i = 0; i < 3; ++i)
        for (i32 j = 0; j < 3; ++j)
            r.m[i][j] = pbrt_dot3(a.m[i][0], b.m[0][j],
                                    a.m[i][1], b.m[1][j],
                                    a.m[i][2], b.m[2][j]);
    return r;
}

PBRT_INLINE Vec3f mat3_mul_vec(Mat3 a, Vec3f v) {
    return (Vec3f){
        a.m[0][0] * v.x + a.m[0][1] * v.y + a.m[0][2] * v.z,
        a.m[1][0] * v.x + a.m[1][1] * v.y + a.m[1][2] * v.z,
        a.m[2][0] * v.x + a.m[2][1] * v.y + a.m[2][2] * v.z
    };
}

PBRT_INLINE f32 mat3_det(Mat3 a) {
    f32 minor0 = pbrt_diff_of_products(a.m[1][1], a.m[2][2], a.m[1][2], a.m[2][1]);
    f32 minor1 = pbrt_diff_of_products(a.m[1][0], a.m[2][2], a.m[1][2], a.m[2][0]);
    f32 minor2 = pbrt_diff_of_products(a.m[1][0], a.m[2][1], a.m[1][1], a.m[2][0]);
    return c_fmaf(a.m[0][2], minor2,
                  pbrt_diff_of_products(a.m[0][0], minor0, a.m[0][1], minor1));
}

PBRT_INLINE bool mat3_inverse(Mat3 a, Mat3 *out) {
    f32 det = mat3_det(a);
    if (det == 0 || !c_isfinitef(det)) return false;
    f32 inv = 1.0f / det;
    Mat3 r;
    for (i32 i = 0; i < 3; ++i) {
        i32 x = (i + 1) % 3, y = (i + 2) % 3;
        for (i32 j = 0; j < 3; ++j) {
            i32 u = (j + 1) % 3, v = (j + 2) % 3;
            r.m[i][j] = inv * pbrt_diff_of_products(a.m[u][x], a.m[v][y], a.m[u][y], a.m[v][x]);
            if (!c_isfinitef(r.m[i][j])) return false;
        }
    }
    *out = r;
    return true;
}

PBRT_INLINE Mat4 mat4_identity(void) {
    return (Mat4){{
        { 1.0f, 0.0f, 0.0f, 0.0f },
        { 0.0f, 1.0f, 0.0f, 0.0f },
        { 0.0f, 0.0f, 1.0f, 0.0f },
        { 0.0f, 0.0f, 0.0f, 1.0f }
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

PBRT_INLINE f32 mat4_det3x3(Mat4 a) {
    f32 minor0 = pbrt_diff_of_products(a.m[1][1], a.m[2][2], a.m[1][2], a.m[2][1]);
    f32 minor1 = pbrt_diff_of_products(a.m[1][0], a.m[2][2], a.m[1][2], a.m[2][0]);
    f32 minor2 = pbrt_diff_of_products(a.m[1][0], a.m[2][1], a.m[1][1], a.m[2][0]);
    return c_fmaf(a.m[0][2], minor2,
                  pbrt_diff_of_products(a.m[0][0], minor0, a.m[0][1], minor1));
}

/* Compensated Laplace expansion from pbrt-v4 (via Google Ion, Apache-2.0).
 * The signs and order of the six products in the determinant matter. */
PBRT_INLINE bool mat4_inverse(Mat4 a, Mat4 *out) {
    const f32 (*m)[4] = a.m;
    f32 s0 = pbrt_diff_of_products(m[0][0], m[1][1], m[1][0], m[0][1]);
    f32 s1 = pbrt_diff_of_products(m[0][0], m[1][2], m[1][0], m[0][2]);
    f32 s2 = pbrt_diff_of_products(m[0][0], m[1][3], m[1][0], m[0][3]);
    f32 s3 = pbrt_diff_of_products(m[0][1], m[1][2], m[1][1], m[0][2]);
    f32 s4 = pbrt_diff_of_products(m[0][1], m[1][3], m[1][1], m[0][3]);
    f32 s5 = pbrt_diff_of_products(m[0][2], m[1][3], m[1][2], m[0][3]);
    f32 c0 = pbrt_diff_of_products(m[2][0], m[3][1], m[3][0], m[2][1]);
    f32 c1 = pbrt_diff_of_products(m[2][0], m[3][2], m[3][0], m[2][2]);
    f32 c2 = pbrt_diff_of_products(m[2][0], m[3][3], m[3][0], m[2][3]);
    f32 c3 = pbrt_diff_of_products(m[2][1], m[3][2], m[3][1], m[2][2]);
    f32 c4 = pbrt_diff_of_products(m[2][1], m[3][3], m[3][1], m[2][3]);
    f32 c5 = pbrt_diff_of_products(m[2][2], m[3][3], m[3][2], m[2][3]);
    f32 det = pbrt_dot6(s0, c5, -s1, c4, s2, c3, s3, c2, s5, c0, -s4, c1);
    if (det == 0 || !c_isfinitef(det)) return false;
    f32 inv = 1.0f / det;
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
            if (!c_isfinitef(r.m[i][j])) return false;
    *out = r;
    return true;
}

/* ============================================================================
 * Ray, RayDiff, OffsetRayOrigin & SurfaceInteraction
 * ============================================================================ */

typedef struct Ray {
    Vec3f o;
    Vec3f d;
    f32   time;
    i32   medium_id;
} Ray;

typedef struct RayDiff {
    Ray   ray;
    bool  has_diffs;
    Vec3f rx_o, rx_d;
    Vec3f ry_o, ry_d;
} RayDiff;

PBRT_INLINE Ray ray_make(Vec3f o, Vec3f d, f32 time, i32 medium_id) {
    return (Ray){ o, d, time, medium_id };
}

PBRT_INLINE Vec3f ray_at(Ray r, f32 t) {
    return v3_add(r.o, v3_scale(r.d, t));
}

PBRT_INLINE void ray_diff_scale(RayDiff *rd, f32 s) {
    rd->rx_o = v3_add(rd->ray.o, v3_scale(v3_sub(rd->rx_o, rd->ray.o), s));
    rd->ry_o = v3_add(rd->ray.o, v3_scale(v3_sub(rd->ry_o, rd->ray.o), s));
    rd->rx_d = v3_add(rd->ray.d, v3_scale(v3_sub(rd->rx_d, rd->ray.d), s));
    rd->ry_d = v3_add(rd->ray.d, v3_scale(v3_sub(rd->ry_d, rd->ray.d), s));
}

/* Exact pbrt-v4 OffsetRayOrigin with ULP rounding away from p */
PBRT_INLINE Vec3f pbrt_offset_ray_origin(Vec3f p, Vec3f p_err, Vec3f n, Vec3f w) {
    f32 d = v3_dot(v3_abs(n), p_err);
    Vec3f offset = v3_scale(n, d);
    if (v3_dot(w, n) < 0.0f) offset = v3_neg(offset);
    Vec3f po = v3_add(p, offset);
    if (offset.x > 0.0f) po.x = pbrt_next_float_up(po.x);
    else if (offset.x < 0.0f) po.x = pbrt_next_float_down(po.x);
    if (offset.y > 0.0f) po.y = pbrt_next_float_up(po.y);
    else if (offset.y < 0.0f) po.y = pbrt_next_float_down(po.y);
    if (offset.z > 0.0f) po.z = pbrt_next_float_up(po.z);
    else if (offset.z < 0.0f) po.z = pbrt_next_float_down(po.z);
    return po;
}

PBRT_INLINE Ray pbrt_spawn_ray(Vec3f p, Vec3f p_err, Vec3f n, f32 time, Vec3f d, i32 medium_id) {
    return (Ray){ pbrt_offset_ray_origin(p, p_err, n, d), d, time, medium_id };
}

PBRT_INLINE Ray pbrt_spawn_ray_to(Vec3f p_from, Vec3f err_from, Vec3f n_from, f32 time,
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
    f32   dudx, dvdx, dudy, dvdy;
    f32   time;
    i32   material_id;
    i32   area_light_id;
    i32   medium_inside;
    i32   medium_outside;
    i32   face_index;
    u32   shape_id;
    u32   prim_id;
} SurfaceInteraction;

PBRT_INLINE Frame si_shading_frame(const SurfaceInteraction *si) {
    Vec3f ss = v3_norm(si->shading.dpdu);
    Vec3f ns = si->shading.n;
    if (v3_len_sq(ss) < 1e-12f || c_fabsf(v3_dot(ss, ns)) > 0.9999f) {
        return frame_from_z(ns);
    }
    ss = v3_norm(v3_gram_schmidt(ss, ns));
    return frame_from_xz(ss, ns);
}

#endif /* PBRT_CORE_VECMATH_H */
