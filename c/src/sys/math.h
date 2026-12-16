// c/src/sys/math.h — Freestanding C23 f32/f64 math library + fast SIMD math (Zero-libc).
#pragma once

#include "types.h"

// Hardware-lowered single-instruction intrinsics (with -fno-math-errno)
PBRT_INLINE f32 c_fabsf(f32 x)        { return __builtin_fabsf(x); }
PBRT_INLINE f64 c_fabs(f64 x)         { return __builtin_fabs(x); }
PBRT_INLINE f32 c_sqrtf(f32 x)        { return __builtin_sqrtf(x); }
PBRT_INLINE f64 c_sqrt(f64 x)         { return __builtin_sqrt(x); }
PBRT_INLINE f32 c_fmaf(f32 a, f32 b, f32 c) { return __builtin_fmaf(a, b, c); }
PBRT_INLINE f64 c_fma(f64 a, f64 b, f64 c)  { return __builtin_fma(a, b, c); }
PBRT_INLINE f32 c_floorf(f32 x)       { return __builtin_floorf(x); }
PBRT_INLINE f64 c_floor(f64 x)        { return __builtin_floor(x); }
PBRT_INLINE f32 c_ceilf(f32 x)        { return __builtin_ceilf(x); }
PBRT_INLINE f64 c_ceil(f64 x)         { return __builtin_ceil(x); }
PBRT_INLINE f32 c_truncf(f32 x)       { return __builtin_truncf(x); }
PBRT_INLINE f64 c_trunc(f64 x)        { return __builtin_trunc(x); }
PBRT_INLINE f32 c_rintf(f32 x)        { return __builtin_rintf(x); }
PBRT_INLINE f64 c_rint(f64 x)         { return __builtin_rint(x); }
PBRT_INLINE f32 c_copysignf(f32 x, f32 y) { return __builtin_copysignf(x, y); }
PBRT_INLINE f64 c_copysign(f64 x, f64 y)  { return __builtin_copysign(x, y); }

PBRT_INLINE bool c_isnanf(f32 x)    { return x != x; }
PBRT_INLINE bool c_isnan(f64 x)     { return x != x; }
PBRT_INLINE bool c_isinff(f32 x)    { return (f32_to_u32(x) & 0x7FFFFFFFu) == 0x7F800000u; }
PBRT_INLINE bool c_isinf(f64 x)     { return (f64_to_u64(x) & 0x7FFFFFFFFFFFFFFFull) == 0x7FF0000000000000ull; }
PBRT_INLINE bool c_isfinitef(f32 x) { return (f32_to_u32(x) & 0x7F800000u) != 0x7F800000u; }
PBRT_INLINE bool c_isfinite(f64 x)  { return (f64_to_u64(x) & 0x7FF0000000000000ull) != 0x7FF0000000000000ull; }

PBRT_INLINE f32 c_safe_sqrtf(f32 x) { return x <= 0.0f ? 0.0f : c_sqrtf(x); }
PBRT_INLINE f64 c_safe_sqrt(f64 x)  { return x <= 0.0 ? 0.0 : c_sqrt(x); }

// Accurate f64 transcendentals
f64  c_sin(f64 x);
f64  c_cos(f64 x);
void c_sincos(f64 x, f64 *s, f64 *c);
f64  c_tan(f64 x);
f64  c_atan(f64 x);
f64  c_atan2(f64 y, f64 x);
f64  c_asin(f64 x);
f64  c_acos(f64 x);
f64  c_exp(f64 x);
f64  c_exp2(f64 x);
f64  c_log(f64 x);
f64  c_log2(f64 x);
f64  c_log10(f64 x);
f64  c_pow(f64 x, f64 y);
f64  c_cbrt(f64 x);
f64  c_erf(f64 x);
f64  c_erfinv(f64 x);
f64  c_sinh(f64 x);
f64  c_cosh(f64 x);
f64  c_tanh(f64 x);
f64  c_atanh(f64 x);
f64  c_fmod(f64 x, f64 y);
f64  c_ldexp(f64 x, i32 exp);

// Accurate f32 transcendentals
f32  c_sinf(f32 x);
f32  c_cosf(f32 x);
void c_sincosf(f32 x, f32 *s, f32 *c);
f32  c_tanf(f32 x);
f32  c_atanf(f32 x);
f32  c_atan2f(f32 y, f32 x);
f32  c_asinf(f32 x);
f32  c_acosf(f32 x);
f32  c_expf(f32 x);
f32  c_exp2f(f32 x);
f32  c_logf(f32 x);
f32  c_log2f(f32 x);
f32  c_log10f(f32 x);
f32  c_powf(f32 x, f32 y);
f32  c_cbrtf(f32 x);
f32  c_erff(f32 x);
f32  c_erfinvf(f32 x);
f32  c_sinhf(f32 x);
f32  c_coshf(f32 x);
f32  c_tanhf(f32 x);
f32  c_atanhf(f32 x);
f32  c_hypotf(f32 x, f32 y);
f32  c_fmodf(f32 x, f32 y);
f32  c_ldexpf(f32 x, i32 exp);

PBRT_INLINE f32 c_safe_acosf(f32 x) { return c_acosf(f32_clamp(x, -1.0f, 1.0f)); }
PBRT_INLINE f32 c_safe_asinf(f32 x) { return c_asinf(f32_clamp(x, -1.0f, 1.0f)); }

// Fast inline approximations for hot rendering loops (matching pbrt-v4 FastExp / fast sincos / fast log)
PBRT_INLINE f32 c_fast_expf(f32 x) {
    if (x < -88.0f) return 0.0f;
    if (x > 88.0f)  return PBRT_INF;
    f32 xp = x * 1.44269504088896341f;
    f32 fxp = c_floorf(xp);
    f32 f = xp - fxp;
    f32 two_to_f = c_fmaf(c_fmaf(c_fmaf(c_fmaf(0.0096181291f, f, 0.0555041086f), f,
                                        0.240226507f), f, 0.693147182f), f, 1.0f);
    i32 k = (i32)fxp;
    if (k < -126) {
        // Subnormal scale via two multiplies
        f32 s1 = u32_to_f32((u32)(k + 64 + 127) << 23);
        f32 s2 = u32_to_f32((u32)(-64 + 127) << 23);
        return two_to_f * s1 * s2;
    }
    f32 scale = u32_to_f32((u32)(k + 127) << 23);
    return two_to_f * scale;
}

PBRT_INLINE f32x4 c_fast_exp4f(f32x4 x) {
    // Lane-wise fast exp matching v4 FastExp (exact zero below -88, no NaN on subnormals)
    f32x4 r;
    r.x = c_fast_expf(x.x);
    r.y = c_fast_expf(x.y);
    r.z = c_fast_expf(x.z);
    r.w = c_fast_expf(x.w);
    return r;
}

PBRT_INLINE f32 c_fast_logf(f32 x) {
    if (x <= 0.0f) return x == 0.0f ? -PBRT_INF : PBRT_NAN;
    u32 u = f32_to_u32(x);
    i32 e = (i32)((u >> 23) & 0xFFu) - 127;
    if (e == -127) {
        // Subnormal: normalize by multiplying by 2^24
        u = f32_to_u32(x * 16777216.0f);
        e = (i32)((u >> 23) & 0xFFu) - 127 - 24;
    }
    f32 m = u32_to_f32((u & 0x007FFFFFu) | 0x3F800000u);
    // Reduce m into [sqrt(0.5), sqrt(2)]
    if (m > 1.41421356237f) {
        m *= 0.5f;
        ++e;
    }
    f32 t = (m - 1.0f) / (m + 1.0f);
    f32 t2 = t * t;
    f32 p = c_fmaf(c_fmaf(c_fmaf(0.142857143f, t2, 0.2f), t2, 0.333333333f), t2, 1.0f);
    return c_fmaf((f32)e, 0.69314718056f, 2.0f * t * p);
}

PBRT_INLINE f32 c_fast_sinf(f32 x) { return c_sinf(x); }
PBRT_INLINE f32 c_fast_cosf(f32 x) { return c_cosf(x); }
PBRT_INLINE void c_fast_sincosf(f32 x, f32 *s, f32 *c) { c_sincosf(x, s, c); }
