// c/src/sys/math.h — Freestanding C23 f32/f64 math library + four-lane wrappers (Zero-libc).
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
f64  c_expm1(f64 x);
f64  c_exp2(f64 x);
f64  c_log(f64 x);
f64  c_log1p(f64 x);
f64  c_log2(f64 x);
f64  c_log10(f64 x);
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
f32  c_expm1f(f32 x);
f32  c_exp2f(f32 x);
f32  c_logf(f32 x);
f32  c_log1pf(f32 x);
f32  c_log2f(f32 x);
f32  c_log10f(f32 x);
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

// Keep the single-precision table reductions and midpoint corrections in
// packed and scalar calls, including the historical "fast" entry points.
PBRT_INLINE f32x4 c_exp4f(f32x4 x) {
    return (f32x4){ c_expf(x[0]), c_expf(x[1]), c_expf(x[2]), c_expf(x[3]) };
}
PBRT_INLINE f32x4 c_fast_log4f(f32x4 x) {
    return (f32x4){ c_logf(x[0]), c_logf(x[1]), c_logf(x[2]), c_logf(x[3]) };
}
PBRT_INLINE f32 c_fast_logf(f32 x) { return c_logf(x); }
PBRT_INLINE f32 c_fast_log2f(f32 x) { return c_log2f(x); }
PBRT_INLINE void c_fast_sincosf(f32 x, f32 *s, f32 *c) { c_sincosf(x, s, c); }
PBRT_INLINE f32 c_fast_sinf(f32 x) { return c_sinf(x); }
PBRT_INLINE f32 c_fast_cosf(f32 x) { return c_cosf(x); }

// Precision-generic inline math wrappers (dispatch to c_* in FP64, c_*f in FP32)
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
PBRT_INLINE Float cf_expm1(Float x)            { return c_expm1(x); }
PBRT_INLINE Float cf_exp2(Float x)             { return c_exp2(x); }
PBRT_INLINE Float cf_log(Float x)              { return c_log(x); }
PBRT_INLINE Float cf_log1p(Float x)            { return c_log1p(x); }
PBRT_INLINE Float cf_log2(Float x)             { return c_log2(x); }
PBRT_INLINE Float cf_log10(Float x)            { return c_log10(x); }
PBRT_INLINE Float cf_pow(Float x, Float y)     { return c_pow(x, y); }
PBRT_INLINE Float cf_cbrt(Float x)             { return c_cbrt(x); }
PBRT_INLINE Float cf_erf(Float x)              { return c_erf(x); }
PBRT_INLINE Float cf_erfc(Float x)             { return c_erfc(x); }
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
PBRT_INLINE Float cf_expm1(Float x)            { return c_expm1f(x); }
PBRT_INLINE Float cf_exp2(Float x)             { return c_exp2f(x); }
PBRT_INLINE Float cf_log(Float x)              { return c_logf(x); }
PBRT_INLINE Float cf_log1p(Float x)            { return c_log1pf(x); }
PBRT_INLINE Float cf_log2(Float x)             { return c_log2f(x); }
PBRT_INLINE Float cf_log10(Float x)            { return c_log10f(x); }
PBRT_INLINE Float cf_pow(Float x, Float y)     { return c_powf(x, y); }
PBRT_INLINE Float cf_cbrt(Float x)             { return c_cbrtf(x); }
PBRT_INLINE Float cf_erf(Float x)              { return c_erff(x); }
PBRT_INLINE Float cf_erfc(Float x)             { return c_erfcf(x); }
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
