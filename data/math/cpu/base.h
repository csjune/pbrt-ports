// SPDX-License-Identifier: Apache-2.0
// Shared CPU arithmetic. Compile with IEEE round-to-nearest, no contraction,
// and gradual underflow. Only explicit FMA operations may fuse.
#ifndef PBRT_PORTABLE_MATH_BASE_H
#define PBRT_PORTABLE_MATH_BASE_H

#include <stdint.h>

#if defined(_MSC_VER) && !defined(__clang__)
#include <intrin.h>
#include <math.h>
#include <string.h>
#define PM_COPY_BITS memcpy
#else
#define PM_COPY_BITS __builtin_memcpy
#endif

static inline uint64_t pm_bits(double x) {
    uint64_t u;
    PM_COPY_BITS(&u, &x, sizeof(u));
    return u;
}

static inline double pm_double(uint64_t u) {
    double x;
    PM_COPY_BITS(&x, &u, sizeof(x));
    return x;
}

static inline uint32_t pm_bits32(float x) {
    uint32_t u;
    PM_COPY_BITS(&u, &x, sizeof(u));
    return u;
}

static inline float pm_float32(uint32_t u) {
    float x;
    PM_COPY_BITS(&x, &u, sizeof(x));
    return x;
}

#undef PM_COPY_BITS

static inline double pm_inf(void) { return pm_double(0x7ff0000000000000ULL); }
static inline double pm_nan(void) { return pm_double(0x7ff8000000000000ULL); }
static inline double pm_abs(double x) {
    return pm_double(pm_bits(x) & 0x7fffffffffffffffULL);
}
static inline double pm_copysign(double x, double sign) {
    return pm_double((pm_bits(x) & 0x7fffffffffffffffULL) |
                     (pm_bits(sign) & 0x8000000000000000ULL));
}

static inline double pm_sqrt(double x) {
#if defined(_MSC_VER) && !defined(__clang__)
    return sqrt(x);
#else
    return __builtin_sqrt(x);
#endif
}

static inline double pm_ldexp(double x, int e) {
    if (e > 1023) {
        x *= 0x1p1023;
        e -= 1023;
        if (e > 1023) {
            x *= 0x1p1023;
            e -= 1023;
            if (e > 1023)
                e = 1023;
        }
    } else if (e < -1022) {
        // Leave enough scaling for one final rounding into the subnormal range.
        x *= 0x1p-969;
        e += 969;
        if (e < -1022) {
            x *= 0x1p-969;
            e += 969;
            if (e < -1022)
                e = -1022;
        }
    }
    return x * pm_double((uint64_t)(e + 1023) << 52);
}

// Round an exactly represented, bounded index to the nearest integer.
static inline double pm_nearest(double x) {
    double bias = pm_copysign(0x1p52, x);
    return (x + bias) - bias;
}

#if !defined(PM_SOFT_FMA) && (defined(__FMA__) || defined(__aarch64__) || defined(__ARM_FEATURE_FMA)) && (defined(__clang__) || defined(__GNUC__))
static inline double pm_fma(double x, double y, double z) {
    return __builtin_fma(x, y, z);
}
#else
#include "soft_fma.h"

#if defined(PM_RUNTIME_FMA) && !defined(PM_SOFT_FMA) && defined(__x86_64__) && \
    (defined(__GNUC__) || defined(__clang__))
// A generic x86-64 build can still run on an FMA-capable processor.
// Both branches implement a single rounding, including subnormals.
__attribute__((target("fma"))) static double pm_hardware_fma(double x, double y,
                                                            double z) {
    return __builtin_fma(x, y, z);
}

static inline double pm_fma(double x, double y, double z) {
    if (__builtin_cpu_supports("fma"))
        return pm_hardware_fma(x, y, z);
    return pm_soft_fma(x, y, z);
}
#else
static inline double pm_fma(double x, double y, double z) {
    return pm_soft_fma(x, y, z);
}
#endif
#endif

typedef struct {
    double hi, lo;
} PbrtDD;

static inline PbrtDD pm_dd(double hi, double lo) {
    PbrtDD a = {hi, lo};
    return a;
}

static inline PbrtDD pm_neg(PbrtDD x) { return pm_dd(-x.hi, -x.lo); }

// Exact sum. The shorter form requires |a| >= |b|.
static inline PbrtDD pm_sum(double a, double b) {
    double s = a + b, v = s - a;
    return pm_dd(s, (a - (s - v)) + (b - v));
}

static inline PbrtDD pm_fast_sum(double a, double b) {
    double s = a + b;
    return pm_dd(s, b - (s - a));
}

static inline PbrtDD pm_prod(double a, double b) {
    double p = a * b;
    return pm_dd(p, pm_fma(a, b, -p));
}

static inline PbrtDD pm_add(PbrtDD a, PbrtDD b) {
    PbrtDD h = pm_sum(a.hi, b.hi), l = pm_sum(a.lo, b.lo);
    PbrtDD t = pm_fast_sum(h.hi, h.lo + l.hi);
    return pm_fast_sum(t.hi, t.lo + l.lo);
}

static inline PbrtDD pm_mul(PbrtDD a, PbrtDD b) {
    PbrtDD p = pm_prod(a.hi, b.hi);
    return pm_fast_sum(p.hi, p.lo + (a.hi * b.lo + a.lo * b.hi));
}

static inline PbrtDD pm_scale(PbrtDD a, double b) {
    PbrtDD p = pm_prod(a.hi, b);
    return pm_fast_sum(p.hi, pm_fma(a.lo, b, p.lo));
}

static inline PbrtDD pm_div(PbrtDD a, PbrtDD b) {
    double q = a.hi / b.hi;
    double r = pm_fma(-q, b.hi, a.hi) + pm_fma(-q, b.lo, a.lo);
    return pm_fast_sum(q, r / b.hi);
}

// Compare the residual with half the spacing in its direction. Exactly
// at a power of two, the two neighboring representable values can have
// different spacings. Leave a guard band for the short polynomial.
static inline int pm_near_midpoint(PbrtDD v, double guard) {
    double a = pm_abs(v.hi);
    uint64_t u = pm_bits(a);
    double gap = (v.lo > 0) == (v.hi > 0) ? pm_double(u + 1) - a
                                          : a - pm_double(u - 1);
    return pm_abs(v.lo) >= (0.5 - guard) * gap;
}

// Round a normalized pair to binary32. If hi is exactly halfway between
// two floats, its low bit is even. Round to odd first so the cast sees
// which side of that midpoint contains the exact value (also for subnormals).
static inline float pm_float(PbrtDD a) {
    uint64_t bits = pm_bits(a.hi);
    if (a.lo != 0 && (bits & 1) == 0 && a.hi != 0 && pm_abs(a.hi) < pm_inf()) {
        if ((a.hi > 0) == (a.lo > 0))
            ++bits;
        else
            --bits;
    }
    return (float)pm_double(bits);
}

#endif
