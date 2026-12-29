// SPDX-License-Identifier: Apache-2.0
#include <pbrt/util/cpumath.h>

#include <climits>

#define PM_RUNTIME_FMA
#include "../../../../data/math/cpu/scalar.h"

namespace pbrt::math {

float sin(float x) { return pbrt_sin32(x); }
double sin(double x) { return pbrt_sin64(x); }
float cos(float x) { return pbrt_cos32(x); }
double cos(double x) { return pbrt_cos64(x); }
float tan(float x) { return pbrt_tan32(x); }
double tan(double x) { return pbrt_tan64(x); }
float asin(float x) { return pbrt_asin32(x); }
double asin(double x) { return pbrt_asin64(x); }
float acos(float x) { return pbrt_acos32(x); }
double acos(double x) { return pbrt_acos64(x); }
float atan(float x) { return pbrt_atan32(x); }
double atan(double x) { return pbrt_atan64(x); }
float exp(float x) { return pbrt_exp32(x); }
double exp(double x) { return pbrt_exp64(x); }
float exp2(float x) { return pbrt_exp2_32(x); }
double exp2(double x) { return pbrt_exp2_64(x); }
float expm1(float x) { return pbrt_expm1_32(x); }
double expm1(double x) { return pbrt_expm1_64(x); }
float log(float x) { return pbrt_log32(x); }
double log(double x) { return pbrt_log64(x); }
float log2(float x) { return pbrt_log2_32(x); }
double log2(double x) { return pbrt_log2_64(x); }
float log10(float x) { return pbrt_log10_32(x); }
double log10(double x) { return pbrt_log10_64(x); }
float log1p(float x) { return pbrt_log1p32(x); }
double log1p(double x) { return pbrt_log1p64(x); }
float cbrt(float x) { return pbrt_cbrt32(x); }
double cbrt(double x) { return pbrt_cbrt64(x); }
float erf(float x) { return pbrt_erf32(x); }
double erf(double x) { return pbrt_erf64(x); }
float erfc(float x) { return pbrt_erfc32(x); }
double erfc(double x) { return pbrt_erfc64(x); }
float sinh(float x) { return pbrt_sinh32(x); }
double sinh(double x) { return pbrt_sinh64(x); }
float cosh(float x) { return pbrt_cosh32(x); }
double cosh(double x) { return pbrt_cosh64(x); }
float tanh(float x) { return pbrt_tanh32(x); }
double tanh(double x) { return pbrt_tanh64(x); }
float atanh(float x) { return pbrt_atanh32(x); }
double atanh(double x) { return pbrt_atanh64(x); }
float pow(float x, float y) { return pbrt_pow32(x, y); }
double pow(double x, double y) { return pbrt_pow64(x, y); }
float atan2(float y, float x) { return pbrt_atan2_32(y, x); }
double atan2(double y, double x) { return pbrt_atan2_64(y, x); }
float fmod(float x, float y) { return (float)pm_fmod(x, y); }
double fmod(double x, double y) { return pm_fmod(x, y); }
float frexp(float x, int *e) { return (float)pm_frexp(x, e); }
double frexp(double x, int *e) { return pm_frexp(x, e); }
float ldexp(float x, int e) { return (float)pm_ldexp(x, e); }
double ldexp(double x, int e) { return pm_ldexp(x, e); }
float round(float x) { return (float)pm_round(x); }
double round(double x) { return pm_round(x); }

// LONG_MIN is exactly representable on both LLP64 and LP64. Use the
// negative of that value as the exclusive upper bound, since converting
// a 64-bit LONG_MAX to double rounds it up.
long lround(double x) {
    double y = pm_round(x);
    constexpr double lower = double(LONG_MIN);
    return y >= lower && y < -lower ? long(y) : LONG_MIN;
}
long lround(float x) { return math::lround(double(x)); }

float fma(float a, float b, float c) {
    double p = double(a) * b;
    if (!(pm_abs(p) < pm_inf() && pm_abs(c) < pm_inf()))
        return float(p + c);
    return pm_float(pm_sum(p, c));
}

double fma(double a, double b, double c) { return pm_fma(a, b, c); }

}  // namespace pbrt::math
