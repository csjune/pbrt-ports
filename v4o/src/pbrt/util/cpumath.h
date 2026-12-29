// SPDX-License-Identifier: Apache-2.0
#ifndef PBRT_UTIL_CPUMATH_H
#define PBRT_UTIL_CPUMATH_H

#include <pbrt/pbrt.h>

#include <cmath>

#ifdef PBRT_IS_GPU_CODE
// Device code keeps the CUDA math overloads.
namespace pbrt {
namespace math = std;
}
#else
namespace pbrt::math {

float sin(float x);
double sin(double x);
float cos(float x);
double cos(double x);
float tan(float x);
double tan(double x);
float asin(float x);
double asin(double x);
float acos(float x);
double acos(double x);
float atan(float x);
double atan(double x);
float exp(float x);
double exp(double x);
float exp2(float x);
double exp2(double x);
float expm1(float x);
double expm1(double x);
float log(float x);
double log(double x);
float log2(float x);
double log2(double x);
float log10(float x);
double log10(double x);
float log1p(float x);
double log1p(double x);
float cbrt(float x);
double cbrt(double x);
float erf(float x);
double erf(double x);
float erfc(float x);
double erfc(double x);
float sinh(float x);
double sinh(double x);
float cosh(float x);
double cosh(double x);
float tanh(float x);
double tanh(double x);
float atanh(float x);
double atanh(double x);
float pow(float x, float y);
double pow(double x, double y);
float atan2(float y, float x);
double atan2(double y, double x);
float fmod(float x, float y);
double fmod(double x, double y);
float frexp(float x, int *e);
double frexp(double x, int *e);
float ldexp(float x, int e);
double ldexp(double x, int e);
float round(float x);
double round(double x);
long lround(float x);
long lround(double x);

// Mixed arithmetic arguments have the same promotion as the <cmath> overloads.
template <typename A, typename B>
inline auto pow(A x, B y) -> decltype(std::pow(x, y)) {
    return math::pow(double(x), double(y));
}

template <typename A, typename B>
inline auto atan2(A y, B x) -> decltype(std::atan2(y, x)) {
    return math::atan2(double(y), double(x));
}

// Hosts without a hardware FMA use a single-rounded integer fallback.
float fma(float a, float b, float c);
double fma(double a, double b, double c);

}  // namespace pbrt::math
#endif

#endif
