// c/src/sys/math.h — Freestanding C23 f32/f64 math library + fast SIMD math (Zero-libc).
#pragma once

#include "types.h"

CPP_EXTERN_C_BEGIN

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
f64  c_expm1(f64 x);
f64  c_log(f64 x);
f64  c_log2(f64 x);
f64  c_log10(f64 x);
f64  c_log1p(f64 x);
f64  c_pow(f64 x, f64 y);
f64  c_cbrt(f64 x);
f64  c_erf(f64 x);
f64  c_erfc(f64 x);
f64  c_erfinv(f64 x);
f64  c_sinh(f64 x);
f64  c_cosh(f64 x);
f64  c_tanh(f64 x);
f64  c_atanh(f64 x);
f64  c_fmod(f64 x, f64 y);
f64  c_ldexp(f64 x, i32 exp);
f64  c_hypot(f64 x, f64 y);

PBRT_INLINE f64 c_safe_acos(f64 x) { return c_acos(f64_clamp(x, -1.0, 1.0)); }
PBRT_INLINE f64 c_safe_asin(f64 x) { return c_asin(f64_clamp(x, -1.0, 1.0)); }
PBRT_INLINE f64x4 c_exp4(f64x4 x) {
    return (f64x4){ c_exp(x[0]), c_exp(x[1]), c_exp(x[2]), c_exp(x[3]) };
}
PBRT_INLINE f64x4 c_fast_log4(f64x4 x) {
    return (f64x4){ c_log(x[0]), c_log(x[1]), c_log(x[2]), c_log(x[3]) };
}
PBRT_INLINE f64 c_fast_log(f64 x) { return c_log(x); }
PBRT_INLINE f64 c_fast_log2(f64 x) { return c_log2(x); }
PBRT_INLINE void c_fast_sincos(f64 x, f64 *s, f64 *c) { c_sincos(x, s, c); }
PBRT_INLINE f64 c_fast_sin(f64 x) { return c_sin(x); }
PBRT_INLINE f64 c_fast_cos(f64 x) { return c_cos(x); }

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
f32  c_expm1f(f32 x);
f32  c_logf(f32 x);
f32  c_log2f(f32 x);
f32  c_log10f(f32 x);
f32  c_log1pf(f32 x);
f32  c_powf(f32 x, f32 y);
f32  c_cbrtf(f32 x);
f32  c_erff(f32 x);
f32  c_erfcf(f32 x);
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

// Same reduction, binary64 FMA chain and final rounding as c_expf. Do not
// convert NaNs or out-of-range exponents to integers, even in unused lanes.
PBRT_INLINE f32x4 c_exp4f(f32x4 x) {
    i32x4 in_range = (x >= -103.972077f) & (x <= 88.72283905f);
    if (PBRT_UNLIKELY(!__builtin_reduce_and(in_range)))
        return (f32x4){ c_expf(x[0]), c_expf(x[1]), c_expf(x[2]), c_expf(x[3]) };

    f64x4 xd = __builtin_convertvector(x, f64x4);
    f64x4 k = __builtin_elementwise_rint(xd * 1.44269504088896340736);
    f64x4 r = __builtin_elementwise_fma(-k, (f64x4)0.693147180559945309417232121458176568, xd);
    f64x4 p = (f64x4)(1.0 / 3628800.0);
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 362880.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 40320.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 5040.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 720.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 120.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 24.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)(1.0 / 6.0));
    p = __builtin_elementwise_fma(p, r, (f64x4)0.5);
    p = __builtin_elementwise_fma(p, r, (f64x4)1.0);
    p = __builtin_elementwise_fma(p, r, (f64x4)1.0);
    typedef u64 u64x4 __attribute__((ext_vector_type(4)));
    i32x4 biased = __builtin_convertvector(k, i32x4) + 1023;
    u64x4 scale_bits = __builtin_convertvector(biased, u64x4) << 52;
    return __builtin_convertvector(p * __builtin_bit_cast(f64x4, scale_bits), f32x4);
}

// True 4-wide branchless SIMD logf (subnormal-safe and IEEE-754 special-value compliant)
PBRT_INLINE f32x4 c_fast_log4f(f32x4 x) {
    i32x4 is_sub = (x > 0.0f) & (x < 0x1p-126f);
    f32x4 xn     = is_sub ? (x * 0x1p24f) : x;
    i32x4 bits;
    __builtin_memcpy(&bits, &xn, sizeof(bits));
    i32x4 e_bias = is_sub ? (i32x4){ -151, -151, -151, -151 } : (i32x4){ -127, -127, -127, -127 };
    i32x4 e0     = (i32x4)((u32x4)bits >> 23) + e_bias;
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
    f32x4 res    = __builtin_elementwise_fma(ef, ln2_hi, __builtin_elementwise_fma(ef, ln2_lo, (2.0f * t) * p));
    res = (x == 0.0f)              ? (f32x4){ -__builtin_inff(), -__builtin_inff(), -__builtin_inff(), -__builtin_inff() } : res;
    res = (x == __builtin_inff())  ? (f32x4){  __builtin_inff(),  __builtin_inff(),  __builtin_inff(),  __builtin_inff() } : res;
    i32x4 bad = (x < 0.0f) | (x != x);
    res = bad                      ? (f32x4){  __builtin_nanf(""),  __builtin_nanf(""),  __builtin_nanf(""),  __builtin_nanf("") } : res;
    return res;
}

PBRT_INLINE f32 c_fast_logf(f32 x) {
    if (PBRT_UNLIKELY(!(x > 0.0f) || c_isinff(x))) {
        if (x == 0.0f) return -__builtin_inff();
        if (x > 0.0f)  return __builtin_inff();
        return __builtin_nanf("");
    }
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

// Correctly-rounded (~0.5 ULP) inline sincos. For |x| <= 2*pi, use the
// Arm optimized-routines (MIT) polynomial matching glibc sincosf bit-for-bit.
PBRT_INLINE void c_fast_sincosf(f32 x, f32 *s, f32 *c) {
    if (PBRT_UNLIKELY(x == 0.0f)) {
        *s = x;
        *c = 1.0f;
        return;
    }
    f32 ax = c_fabsf(x);
    if (PBRT_UNLIKELY(!(ax <= 100000.0f))) {
        c_sincosf(x, s, c);
        return;
    }
    if (PBRT_LIKELY(ax <= 0x1.921fb6p+2f)) {
        f64 a  = (f64)x;
        f64 q  = c_rint(a * 0x1.45f306dc9c883p-1);
        f64 t  = c_fma(q, -0x1.921fb54442d18p+0, a);
        f64 t2 = t * t;
        f64 t3 = t2 * t;
        f64 t4 = t2 * t2;
        f64 t5 = t3 * t2;
        f64 t6 = t4 * t2;
        f64 s0 = c_fma(t3, -0x1.555545995a603p-3, t);
        f64 s1 = c_fma(t2, -0x1.994eb3774cf24p-13, 0x1.1107605230bc4p-7);
        f64 sv = c_fma(t5, s1, s0);
        f64 c0 = c_fma(t2, -0x1.ffffffd0c621cp-2, 1.0);
        f64 c1 = c_fma(t4,  0x1.55553e1068f19p-5, c0);
        f64 c2 = c_fma(t2,  0x1.99343027bf8c3p-16, -0x1.6c087e89a359dp-10);
        f64 cv = c_fma(t6, c2, c1);
        f32 sf = (f32)sv;
        f32 cf = (f32)cv;
        switch ((i32)q & 3) {
            case 0: *s =  sf; *c =  cf; return;
            case 1: *s =  cf; *c = -sf; return;
            case 2: *s = -sf; *c = -cf; return;
            default:*s = -cf; *c =  sf; return;
        }
    }
    f64 xd = (f64)x;
    f64 kd = c_rint(xd * 0.636619772367581343075535053490057448);
    constexpr f64 PI2_HI = 0x1.921fb54442d18p+0;
    constexpr f64 PI2_LO = 0x1.1a62633145c07p-54;
    f64 r  = c_fma(-kd, PI2_LO, c_fma(-kd, PI2_HI, xd));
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

// Precision-generic inline math wrappers (dispatch to c_* in FP64, c_*f in FP32)
#ifndef __cplusplus
#ifdef PBRT_FLOAT_AS_DOUBLE
PBRT_INLINE Float cf_fabs(Float x)             { return c_fabs(x); }
PBRT_INLINE Float cf_sqrt(Float x)             { return c_sqrt(x); }
PBRT_INLINE Float cf_safe_sqrt(Float x)        { return c_safe_sqrt(x); }
PBRT_INLINE Float cf_fma(Float a, Float b, Float c) { return c_fma(a, b, c); }
PBRT_INLINE Float cf_floor(Float x)            { return c_floor(x); }
PBRT_INLINE Float cf_ceil(Float x)             { return c_ceil(x); }
PBRT_INLINE Float cf_trunc(Float x)            { return c_trunc(x); }
PBRT_INLINE Float cf_rint(Float x)             { return c_rint(x); }
PBRT_INLINE Float cf_copysign(Float x, Float y){ return c_copysign(x, y); }
PBRT_INLINE bool  cf_isnan(Float x)            { return c_isnan(x); }
PBRT_INLINE bool  cf_isinf(Float x)            { return c_isinf(x); }
PBRT_INLINE bool  cf_isfinite(Float x)         { return c_isfinite(x); }
PBRT_INLINE Float cf_sin(Float x)              { return c_sin(x); }
PBRT_INLINE Float cf_cos(Float x)              { return c_cos(x); }
PBRT_INLINE void  cf_sincos(Float x, Float *s, Float *c) { c_sincos(x, s, c); }
PBRT_INLINE Float cf_tan(Float x)              { return c_tan(x); }
PBRT_INLINE Float cf_atan(Float x)             { return c_atan(x); }
PBRT_INLINE Float cf_atan2(Float y, Float x)   { return c_atan2(y, x); }
PBRT_INLINE Float cf_asin(Float x)             { return c_asin(x); }
PBRT_INLINE Float cf_acos(Float x)             { return c_acos(x); }
PBRT_INLINE Float cf_safe_acos(Float x)        { return c_safe_acos(x); }
PBRT_INLINE Float cf_safe_asin(Float x)        { return c_safe_asin(x); }
PBRT_INLINE Float cf_exp(Float x)              { return c_exp(x); }
PBRT_INLINE Float cf_exp2(Float x)             { return c_exp2(x); }
PBRT_INLINE Float cf_log(Float x)              { return c_log(x); }
PBRT_INLINE Float cf_log2(Float x)             { return c_log2(x); }
PBRT_INLINE Float cf_log10(Float x)            { return c_log10(x); }
PBRT_INLINE Float cf_pow(Float x, Float y)     { return c_pow(x, y); }
PBRT_INLINE Float cf_cbrt(Float x)             { return c_cbrt(x); }
PBRT_INLINE Float cf_erf(Float x)              { return c_erf(x); }
PBRT_INLINE Float cf_erfinv(Float x)           { return c_erfinv(x); }
PBRT_INLINE Float cf_sinh(Float x)             { return c_sinh(x); }
PBRT_INLINE Float cf_cosh(Float x)             { return c_cosh(x); }
PBRT_INLINE Float cf_tanh(Float x)             { return c_tanh(x); }
PBRT_INLINE Float cf_atanh(Float x)            { return c_atanh(x); }
PBRT_INLINE Float cf_hypot(Float x, Float y)   { return c_hypot(x, y); }
PBRT_INLINE Float cf_fmod(Float x, Float y)    { return c_fmod(x, y); }
PBRT_INLINE Float cf_ldexp(Float x, i32 exp)   { return c_ldexp(x, exp); }
PBRT_INLINE Float4 cf_exp4(Float4 x)           { return c_exp4(x); }
PBRT_INLINE Float4 cf_fast_log4(Float4 x)      { return c_fast_log4(x); }
PBRT_INLINE Float cf_fast_log(Float x)         { return c_fast_log(x); }
PBRT_INLINE Float cf_fast_log2(Float x)        { return c_fast_log2(x); }
PBRT_INLINE void  cf_fast_sincos(Float x, Float *s, Float *c) { c_fast_sincos(x, s, c); }
PBRT_INLINE Float cf_fast_sin(Float x)         { return c_fast_sin(x); }
PBRT_INLINE Float cf_fast_cos(Float x)         { return c_fast_cos(x); }
#else
PBRT_INLINE Float cf_fabs(Float x)             { return c_fabsf(x); }
PBRT_INLINE Float cf_sqrt(Float x)             { return c_sqrtf(x); }
PBRT_INLINE Float cf_safe_sqrt(Float x)        { return c_safe_sqrtf(x); }
PBRT_INLINE Float cf_fma(Float a, Float b, Float c) { return c_fmaf(a, b, c); }
PBRT_INLINE Float cf_floor(Float x)            { return c_floorf(x); }
PBRT_INLINE Float cf_ceil(Float x)             { return c_ceilf(x); }
PBRT_INLINE Float cf_trunc(Float x)            { return c_truncf(x); }
PBRT_INLINE Float cf_rint(Float x)             { return c_rintf(x); }
PBRT_INLINE Float cf_copysign(Float x, Float y){ return c_copysignf(x, y); }
PBRT_INLINE bool  cf_isnan(Float x)            { return c_isnanf(x); }
PBRT_INLINE bool  cf_isinf(Float x)            { return c_isinff(x); }
PBRT_INLINE bool  cf_isfinite(Float x)         { return c_isfinitef(x); }
PBRT_INLINE Float cf_sin(Float x)              { return c_sinf(x); }
PBRT_INLINE Float cf_cos(Float x)              { return c_cosf(x); }
PBRT_INLINE void  cf_sincos(Float x, Float *s, Float *c) { c_sincosf(x, s, c); }
PBRT_INLINE Float cf_tan(Float x)              { return c_tanf(x); }
PBRT_INLINE Float cf_atan(Float x)             { return c_atanf(x); }
PBRT_INLINE Float cf_atan2(Float y, Float x)   { return c_atan2f(y, x); }
PBRT_INLINE Float cf_asin(Float x)             { return c_asinf(x); }
PBRT_INLINE Float cf_acos(Float x)             { return c_acosf(x); }
PBRT_INLINE Float cf_safe_acos(Float x)        { return c_safe_acosf(x); }
PBRT_INLINE Float cf_safe_asin(Float x)        { return c_safe_asinf(x); }
PBRT_INLINE Float cf_exp(Float x)              { return c_expf(x); }
PBRT_INLINE Float cf_exp2(Float x)             { return c_exp2f(x); }
PBRT_INLINE Float cf_log(Float x)              { return c_logf(x); }
PBRT_INLINE Float cf_log2(Float x)             { return c_log2f(x); }
PBRT_INLINE Float cf_log10(Float x)            { return c_log10f(x); }
PBRT_INLINE Float cf_pow(Float x, Float y)     { return c_powf(x, y); }
PBRT_INLINE Float cf_cbrt(Float x)             { return c_cbrtf(x); }
PBRT_INLINE Float cf_erf(Float x)              { return c_erff(x); }
PBRT_INLINE Float cf_erfinv(Float x)           { return c_erfinvf(x); }
PBRT_INLINE Float cf_sinh(Float x)             { return c_sinhf(x); }
PBRT_INLINE Float cf_cosh(Float x)             { return c_coshf(x); }
PBRT_INLINE Float cf_tanh(Float x)             { return c_tanhf(x); }
PBRT_INLINE Float cf_atanh(Float x)            { return c_atanhf(x); }
PBRT_INLINE Float cf_hypot(Float x, Float y)   { return c_hypotf(x, y); }
PBRT_INLINE Float cf_fmod(Float x, Float y)    { return c_fmodf(x, y); }
PBRT_INLINE Float cf_ldexp(Float x, i32 exp)   { return c_ldexpf(x, exp); }
PBRT_INLINE Float4 cf_exp4(Float4 x)           { return c_exp4f(x); }
PBRT_INLINE Float4 cf_fast_log4(Float4 x)      { return c_fast_log4f(x); }
PBRT_INLINE Float cf_fast_log(Float x)         { return c_fast_logf(x); }
PBRT_INLINE Float cf_fast_log2(Float x)        { return c_fast_log2f(x); }
PBRT_INLINE void  cf_fast_sincos(Float x, Float *s, Float *c) { c_fast_sincosf(x, s, c); }
PBRT_INLINE Float cf_fast_sin(Float x)         { return c_fast_sinf(x); }
PBRT_INLINE Float cf_fast_cos(Float x)         { return c_fast_cosf(x); }
#endif
#endif // !__cplusplus

CPP_EXTERN_C_END
