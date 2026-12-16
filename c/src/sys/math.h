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
    // True 4-wide branchless SIMD fast exp (exact zero below -87.33, +inf above 88.72)
    f32x4 vmin  = { -87.33654475f, -87.33654475f, -87.33654475f, -87.33654475f };
    f32x4 vmax  = {  88.72283905f,  88.72283905f,  88.72283905f,  88.72283905f };
    f32x4 vzero = { 0.0f, 0.0f, 0.0f, 0.0f };
    f32x4 vinf  = { PBRT_INF, PBRT_INF, PBRT_INF, PBRT_INF };
    i32x4 under = (x < vmin);
    i32x4 over  = (x > vmax);
    f32x4 xc    = under ? vmin : (over ? vmax : x);
    f32x4 xp    = xc * 1.44269504088896341f;
    f32x4 fxp   = __builtin_elementwise_floor(xp);
    f32x4 f     = xp - fxp;
    f32x4 c4    = { 0.0096181291f, 0.0096181291f, 0.0096181291f, 0.0096181291f };
    f32x4 c3    = { 0.0555041086f, 0.0555041086f, 0.0555041086f, 0.0555041086f };
    f32x4 c2    = { 0.240226507f,  0.240226507f,  0.240226507f,  0.240226507f  };
    f32x4 c1    = { 0.693147182f,  0.693147182f,  0.693147182f,  0.693147182f  };
    f32x4 c0    = { 1.0f, 1.0f, 1.0f, 1.0f };
    f32x4 two_f = __builtin_elementwise_fma(
        __builtin_elementwise_fma(
            __builtin_elementwise_fma(
                __builtin_elementwise_fma(c4, f, c3), f, c2), f, c1), f, c0);
    i32x4 k     = __builtin_convertvector(fxp, i32x4);
    i32x4 bits  = (k + 127) << 23;
    f32x4 scale;
    __builtin_memcpy(&scale, &bits, sizeof(scale));
    f32x4 res   = two_f * scale;
    res = under ? vzero : res;
    res = over  ? vinf  : res;
    return res;
}

// True 4-wide branchless SIMD logf for positive normal f32x4 (< 1 ULP, zero branches)
PBRT_INLINE f32x4 c_fast_log4f(f32x4 x) {
    i32x4 bits;
    __builtin_memcpy(&bits, &x, sizeof(bits));
    i32x4 e0     = (i32x4)((u32x4)bits >> 23) - 127;
    i32x4 mb0    = (bits & 0x007FFFFF) | 0x3F800000;
    i32x4 ge_sq2 = (i32x4)((u32x4)mb0 >= (u32)0x3FB504F3u);
    i32x4 e      = ge_sq2 ? (e0 + 1) : e0;
    i32x4 mb     = ge_sq2 ? (mb0 - 0x00800000) : mb0;
    f32x4 m;
    __builtin_memcpy(&m, &mb, sizeof(m));
    f32x4 t      = (m - 1.0f) / (m + 1.0f);
    f32x4 t2     = t * t;
    f32x4 c5     = { 1.0f / 11.0f, 1.0f / 11.0f, 1.0f / 11.0f, 1.0f / 11.0f };
    f32x4 c4     = { 1.0f / 9.0f, 1.0f / 9.0f, 1.0f / 9.0f, 1.0f / 9.0f };
    f32x4 c3     = { 1.0f / 7.0f, 1.0f / 7.0f, 1.0f / 7.0f, 1.0f / 7.0f };
    f32x4 c2     = { 0.2f, 0.2f, 0.2f, 0.2f };
    f32x4 c1     = { 1.0f / 3.0f, 1.0f / 3.0f, 1.0f / 3.0f, 1.0f / 3.0f };
    f32x4 c0     = { 1.0f, 1.0f, 1.0f, 1.0f };
    f32x4 p      = __builtin_elementwise_fma(
        __builtin_elementwise_fma(
            __builtin_elementwise_fma(
                __builtin_elementwise_fma(
                    __builtin_elementwise_fma(c5, t2, c4), t2, c3), t2, c2), t2, c1), t2, c0);
    f32x4 ef     = __builtin_convertvector(e, f32x4);
    f32x4 ln2_hi = { 0.693145751953125f, 0.693145751953125f, 0.693145751953125f, 0.693145751953125f };
    f32x4 ln2_lo = { 1.428606765330187e-6f, 1.428606765330187e-6f, 1.428606765330187e-6f, 1.428606765330187e-6f };
    return __builtin_elementwise_fma(ef, ln2_hi, __builtin_elementwise_fma(ef, ln2_lo, (2.0f * t) * p));
}

PBRT_INLINE f32 c_fast_logf(f32 x) {
    if (PBRT_UNLIKELY(x <= 0.0f)) return x == 0.0f ? -PBRT_INF : PBRT_NAN;
    u32 u = f32_to_u32(x);
    i32 e = (i32)((u >> 23) & 0xFFu) - 127;
    if (PBRT_UNLIKELY(e == -127)) {
        u = f32_to_u32(x * 16777216.0f);
        e = (i32)((u >> 23) & 0xFFu) - 127 - 24;
    }
    u32 mb0 = (u & 0x007FFFFFu) | 0x3F800000u;
    bool ge = (mb0 >= 0x3FB504F3u);
    e += (i32)ge;
    f32 m = u32_to_f32(mb0 - (ge ? 0x00800000u : 0u));
    f32 t = (m - 1.0f) / (m + 1.0f);
    f32 t2 = t * t;
    f32 p = c_fmaf(c_fmaf(c_fmaf(c_fmaf(c_fmaf(1.0f / 11.0f, t2, 1.0f / 9.0f), t2, 1.0f / 7.0f),
                                 t2, 0.2f), t2, 1.0f / 3.0f), t2, 1.0f);
    return c_fmaf((f32)e, 0.693145751953125f, c_fmaf((f32)e, 1.428606765330187e-6f, 2.0f * t * p));
}

PBRT_INLINE f32 c_fast_log2f(f32 x) {
    return c_fast_logf(x) * 1.44269504088896341f;
}

// Correctly-rounded (~0.5 ULP) inline Cody-Waite sincos (branchless quadrant, f32-degree in f64)
PBRT_INLINE void c_fast_sincosf(f32 x, f32 *s, f32 *c) {
    if (PBRT_UNLIKELY(!(c_fabsf(x) <= 100000.0f))) {
        c_sincosf(x, s, c);
        return;
    }
    f64 xd = (f64)x;
    f64 kd = c_rint(xd * 0.636619772367581343075535053490057448);
    f64 r  = c_fma(-kd, 1.57079632679489661923132169163975144, xd);
    f64 r2 = r * r;
    f64 ps = c_fma(c_fma(c_fma(c_fma(2.755731922398589e-6, r2, -1.984126984126984e-4), r2,
                               8.333333333333333e-3), r2, -1.6666666666666666e-1), r * r2, r);
    f64 pc = c_fma(c_fma(c_fma(c_fma(-2.755731922398589e-7, r2, 2.480158730158730e-5), r2,
                               -1.388888888888889e-3), r2, 4.1666666666666664e-2),
                   r2 * r2, c_fma(-0.5, r2, 1.0));
    i32 q  = (i32)kd;
    bool sw = (q & 1) != 0;
    f32 s0 = (f32)(sw ? pc : ps);
    f32 c0 = (f32)(sw ? ps : pc);
    u32 sm = (u32)(q & 2) << 30;
    u32 cm = (u32)((q + 1) & 2) << 30;
    *s = u32_to_f32(f32_to_u32(s0) ^ sm);
    *c = u32_to_f32(f32_to_u32(c0) ^ cm);
}

PBRT_INLINE f32 c_fast_sinf(f32 x) { f32 s, c; c_fast_sincosf(x, &s, &c); return s; }
PBRT_INLINE f32 c_fast_cosf(f32 x) { f32 s, c; c_fast_sincosf(x, &s, &c); return c; }
