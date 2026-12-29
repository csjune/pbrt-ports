// SPDX-License-Identifier: Apache-2.0
// Zero-CRT entry points for the same CPU kernels used by the v4 renderer.
#include "math.h"
#include "../../../data/math/cpu/scalar.h"

f64 c_sin(f64 x) { return pbrt_sin64(x); }
f64 c_cos(f64 x) { return pbrt_cos64(x); }
f64 c_tan(f64 x) { return pbrt_tan64(x); }
f64 c_asin(f64 x) { return pbrt_asin64(x); }
f64 c_acos(f64 x) { return pbrt_acos64(x); }
f64 c_atan(f64 x) { return pbrt_atan64(x); }
f64 c_exp(f64 x) { return pbrt_exp64(x); }
f64 c_exp2(f64 x) { return pbrt_exp2_64(x); }
f64 c_expm1(f64 x) { return pbrt_expm1_64(x); }
f64 c_log(f64 x) { return pbrt_log64(x); }
f64 c_log2(f64 x) { return pbrt_log2_64(x); }
f64 c_log10(f64 x) { return pbrt_log10_64(x); }
f64 c_log1p(f64 x) { return pbrt_log1p64(x); }
f64 c_cbrt(f64 x) { return pbrt_cbrt64(x); }
f64 c_erf(f64 x) { return pbrt_erf64(x); }
f64 c_erfc(f64 x) { return pbrt_erfc64(x); }
f64 c_sinh(f64 x) { return pbrt_sinh64(x); }
f64 c_cosh(f64 x) { return pbrt_cosh64(x); }
f64 c_tanh(f64 x) { return pbrt_tanh64(x); }
f64 c_atanh(f64 x) { return pbrt_atanh64(x); }
f64 c_pow(f64 x, f64 y) { return pbrt_pow64(x, y); }
f64 c_atan2(f64 y, f64 x) { return pbrt_atan2_64(y, x); }
f64 c_fmod(f64 x, f64 y) { return pm_fmod(x, y); }
f64 c_ldexp(f64 x, int e) { return pm_ldexp(x, e); }
void c_sincos(f64 x, f64 *s, f64 *c) {
    *s = c_sin(x);
    *c = c_cos(x);
}

f32 c_sinf(f32 x) { return pbrt_sin32(x); }
f32 c_cosf(f32 x) { return pbrt_cos32(x); }
f32 c_tanf(f32 x) { return pbrt_tan32(x); }
f32 c_asinf(f32 x) { return pbrt_asin32(x); }
f32 c_acosf(f32 x) { return pbrt_acos32(x); }
f32 c_atanf(f32 x) { return pbrt_atan32(x); }
f32 c_expf(f32 x) { return pbrt_exp32(x); }
f32 c_exp2f(f32 x) { return pbrt_exp2_32(x); }
f32 c_expm1f(f32 x) { return pbrt_expm1_32(x); }
f32 c_logf(f32 x) { return pbrt_log32(x); }
f32 c_log2f(f32 x) { return pbrt_log2_32(x); }
f32 c_log10f(f32 x) { return pbrt_log10_32(x); }
f32 c_log1pf(f32 x) { return pbrt_log1p32(x); }
f32 c_cbrtf(f32 x) { return pbrt_cbrt32(x); }
f32 c_erff(f32 x) { return pbrt_erf32(x); }
f32 c_erfcf(f32 x) { return pbrt_erfc32(x); }
f32 c_sinhf(f32 x) { return pbrt_sinh32(x); }
f32 c_coshf(f32 x) { return pbrt_cosh32(x); }
f32 c_tanhf(f32 x) { return pbrt_tanh32(x); }
f32 c_atanhf(f32 x) { return pbrt_atanh32(x); }
f32 c_powf(f32 x, f32 y) { return pbrt_pow32(x, y); }
f32 c_atan2f(f32 y, f32 x) { return pbrt_atan2_32(y, x); }
f32 c_fmodf(f32 x, f32 y) { return (float)pm_fmod(x, y); }
f32 c_ldexpf(f32 x, int e) { return (float)pm_ldexp(x, e); }
void c_sincosf(f32 x, f32 *s, f32 *c) {
    *s = c_sinf(x);
    *c = c_cosf(x);
}

static f64 c_erfc_denom(f64 ax) {
    // Continued fraction denominator (ax + cf) for erfc(ax) = (1/sqrt(pi)) * exp(-ax^2) / (ax + cf).
    int steps = (ax < 1.5) ? 160 : ((ax < 2.2) ? 100 : 60);
    f64 cf = 0.0;
    for (int n = steps; n >= 1; --n)
        cf = (0.5 * (f64)n) / (ax + cf);
    return ax + cf;
}

f64 c_erfinv(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax == 0.0) return x;
    if (ax > 0x1.fffffffffffffp-1) ax = 0x1.fffffffffffffp-1;
    f64 one_minus_ax = 1.0 - ax;
    if (one_minus_ax <= 0.1) {
        // Tail (y >= 1.163): solve ln(erfc(y)) = ln(1 - ax) directly with compensated y^2 and pm_log_dd.
        // ln(erfc(y)) = -y^2 - ln(sqrt(pi) * (y + cf(y))), derivative = -2 * (y + cf(y)).
        PbrtDD lt = pm_log_dd(one_minus_ax);
        f64 lt_hi = lt.hi, lt_lo = lt.lo;
        f64 y = c_sqrt(-lt_hi);
        constexpr f64 SQRT_PI_HI = 0x1.c5bf891b4ef6bp+0;
        constexpr f64 SQRT_PI_LO = -0x1.618f13eb7ca89p-54;
        for (int i = 0; i < 5; ++i) {
            f64 d = c_erfc_denom(y);
            f64 sd_hi = SQRT_PI_HI * d;
            f64 sd_lo = c_fma(SQRT_PI_HI, d, -sd_hi) + SQRT_PI_LO * d;
            PbrtDD ld = pm_log_dd(sd_hi);
            f64 ld_hi = ld.hi, ld_lo = ld.lo;
            ld_lo += sd_lo / sd_hi;
            f64 y2_hi = y * y;
            f64 y2_lo = c_fma(y, y, -y2_hi);
            // f = -(y2_hi + y2_lo) - (ld_hi + ld_lo) - (lt_hi + lt_lo)
            f64 s1 = -y2_hi - lt_hi;
            f64 v1 = s1 + y2_hi;
            f64 e1 = (-y2_hi - (s1 - v1)) + (-lt_hi - v1) - y2_lo - lt_lo;
            f64 f = (s1 - ld_hi) + (e1 - ld_lo);
            y += f / (2.0 * d);
        }
        return c_copysign(y, x);
    }
    f64 w = -c_log(one_minus_ax * (1.0 + ax));
    f64 p;
    if (w < 5.0) {
        w -= 2.5;
        p =  2.81022636e-08;
        p = c_fma(p, w,  3.43273939e-07);
        p = c_fma(p, w, -3.5233877e-06);
        p = c_fma(p, w, -4.39150654e-06);
        p = c_fma(p, w,  0.00021858087);
        p = c_fma(p, w, -0.00125372503);
        p = c_fma(p, w, -0.00417768164);
        p = c_fma(p, w,  0.246640727);
        p = c_fma(p, w,  1.50140941);
    } else {
        w = c_sqrt(w) - 3.0;
        p = -0.000200214257;
        p = c_fma(p, w,  0.000100950558);
        p = c_fma(p, w,  0.00134934322);
        p = c_fma(p, w, -0.00367342844);
        p = c_fma(p, w,  0.00573950773);
        p = c_fma(p, w, -0.0076224613);
        p = c_fma(p, w,  0.00943887047);
        p = c_fma(p, w,  1.00167406);
        p = c_fma(p, w,  2.83297682);
    }
    f64 y = p * ax;
    for (int i = 0; i < 3; ++i) {
        f64 err = c_erf(y) - ax;
        f64 deriv = 1.12837916709551257390 * c_exp(-y * y);
        y -= err / deriv;
    }
    return c_copysign(y, x);
}

f32 c_erfinvf(f32 x) { return (f32)c_erfinv(x); }

f32 c_hypotf(f32 x, f32 y) {
    if (PBRT_UNLIKELY(c_isinff(x) || c_isinff(y))) return PBRT_INF;
    if (PBRT_UNLIKELY(c_isnanf(x) || c_isnanf(y))) return PBRT_NAN;
    f64 a = (f64)x, b = (f64)y;
    return (f32)c_sqrt(a * a + b * b);
}
f64 c_hypot(f64 x, f64 y) {
    f64 a = c_fabs(x), b = c_fabs(y);
    if (c_isinf(a) || c_isinf(b)) return PBRT_INF_D;
    if (c_isnan(a) || c_isnan(b)) return PBRT_NAN_D;
    if (a < b) { f64 t = a; a = b; b = t; }
    if (a == 0.0) return 0.0;
    f64 r = b / a;
    return a * c_sqrt(1.0 + r * r);
}
