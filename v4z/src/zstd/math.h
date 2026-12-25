#pragma once
#include <float.h>
#ifndef M_PI
#define M_PI 3.14159265358979323846
#define M_PI_2 1.57079632679489661923
#define M_PI_4 0.78539816339744830961
#define M_1_PI 0.31830988618379067154
#define M_2_PI 0.63661977236758134308
#define M_SQRT2 1.41421356237309504880
#define M_LN2 0.69314718055994530942
#endif
#ifndef HUGE_VAL
#define HUGE_VAL (__builtin_huge_val())
#define HUGE_VALF (__builtin_huge_valf())
#define INFINITY (__builtin_inff())
#define NAN (__builtin_nanf(""))
#endif
#define FP_NAN 0
#define FP_INFINITE 1
#define FP_ZERO 2
#define FP_SUBNORMAL 3
#define FP_NORMAL 4
#ifdef __cplusplus
extern "C" {
#endif
double fabs(double);
float  fabsf(float);
double sqrt(double);
float  sqrtf(float);
double floor(double);
float  floorf(float);
double ceil(double);
float  ceilf(float);
double trunc(double);
float  truncf(float);
double rint(double);
float  rintf(float);
double nearbyint(double);
float  nearbyintf(float);
double fma(double, double, double);
float  fmaf(float, float, float);
double copysign(double, double);
float  copysignf(float, float);
double fmin(double, double);
float  fminf(float, float);
double fmax(double, double);
float  fmaxf(float, float);
double round(double);
float  roundf(float);
long   lround(double);
long   lroundf(float);
long long llround(double);
long long llroundf(float);
double sin(double);
float  sinf(float);
double cos(double);
float  cosf(float);
void   sincos(double, double *, double *);
void   sincosf(float, float *, float *);
double tan(double);
float  tanf(float);
double atan(double);
float  atanf(float);
double atan2(double, double);
float  atan2f(float, float);
double asin(double);
float  asinf(float);
double acos(double);
float  acosf(float);
double exp(double);
float  expf(float);
double exp2(double);
float  exp2f(float);
double expm1(double);
float  expm1f(float);
double log(double);
float  logf(float);
double log2(double);
float  log2f(float);
double log10(double);
float  log10f(float);
double log1p(double);
float  log1pf(float);
double pow(double, double);
float  powf(float, float);
double cbrt(double);
float  cbrtf(float);
double erf(double);
float  erff(float);
double erfc(double);
float  erfcf(float);
double sinh(double);
float  sinhf(float);
double cosh(double);
float  coshf(float);
double tanh(double);
float  tanhf(float);
double asinh(double);
float  asinhf(float);
double acosh(double);
float  acoshf(float);
double atanh(double);
float  atanhf(float);
double hypot(double, double);
float  hypotf(float, float);
double fmod(double, double);
float  fmodf(float, float);
double remainder(double, double);
float  remainderf(float, float);
double ldexp(double, int);
float  ldexpf(float, int);
double scalbn(double, int);
float  scalbnf(float, int);
double frexp(double, int *);
float  frexpf(float, int *);
double modf(double, double *);
float  modff(float, float *);
double nextafter(double, double);
float  nextafterf(float, float);
double fdim(double, double);
float  fdimf(float, float);
#ifdef __cplusplus
}
#endif
#ifndef isnan
#define isnan(x) __builtin_isnan(x)
#define isinf(x) __builtin_isinf(x)
#define isfinite(x) __builtin_isfinite(x)
#define signbit(x) __builtin_signbit(x)
#define fpclassify(x) __builtin_fpclassify(FP_NAN, FP_INFINITE, FP_NORMAL, FP_SUBNORMAL, FP_ZERO, x)
#endif
typedef float float_t;
typedef double double_t;
