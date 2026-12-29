// SPDX-License-Identifier: Apache-2.0
#ifndef PBRT_PORTABLE_MATH_HYPERBOLIC_H
#define PBRT_PORTABLE_MATH_HYPERBOLIC_H

#include "base.h"
#include "logexp.h"
#include "hyperbolic_tables.inc"

// Keep exp(|x|)/2 representable all the way to the true overflow threshold.
// For tiny arguments recover sinh and tanh from expm1, not from exp(x)-1.
static inline PbrtDD pm_hyper_precise(double x, int which) {
    if (which == 2) {
        if (x >= 20)
            return pm_dd(1, 0);
        PbrtDD t = pm_expm1_dd(pm_dd(2 * x, 0));
        return pm_div(t, pm_add(pm_dd(2, 0), t));
    }
    if (x < 0.5) {
        PbrtDD t = pm_expm1_dd(pm_dd(x, 0));
        PbrtDD h = pm_div(pm_scale(t, 0.5), pm_add(pm_dd(1, 0), t));
        return which == 0 ? pm_add(pm_scale(t, 0.5), h)
                          : pm_add(pm_dd(1, 0), pm_mul(h, t));
    }
    PbrtDD a = pm_exp_dd(pm_dd(x, 0), -1);
    if (x >= 40)
        return a;
    PbrtDD b = pm_exp_dd(pm_dd(-x, 0), -1);
    return pm_add(a, which == 0 ? pm_neg(b) : b);
}

// The visible-wavelength and hair samplers repeatedly evaluate cosh and
// sinh on a short interval. Rotate by |h| <= 1/32 about the nearest knot.
static inline PbrtDD pm_hyper_local(double x, int which) {
    int i = (int)pm_nearest(x * 16);
    double h = x - i * 0x1p-4, z = h * h;
    double ds = (h * z) * (1. / 6 + z * (1. / 120 + z * (1. / 5040 +
                z * (1. / 362880 + z / 39916800))));
    double dc = z * (.5 + z * (1. / 24 + z * (1. / 720 +
                z * (1. / 40320 + z / 3628800))));
    PbrtDD a = pm_hyper_knots[i][which], b = pm_hyper_knots[i][1 - which];
    PbrtDD d = pm_prod(b.hi, h);
    PbrtDD v = pm_sum(a.hi, d.hi);
    double e = (a.lo + d.lo) + (b.lo * h + (b.hi * ds + a.hi * dc));
    return pm_fast_sum(v.hi, v.lo + e);
}

static inline double pm_hyper64(double x, int which) {
    double a = pm_abs(x);
    // At 2^-26 the term x^2/2 is exactly half an ulp above 1. The
    // positive x^4/24 breaks the tie but is lost even in a two-term sum.
    // The preceding binary64 input is already below that midpoint.
    if (which == 1 && a <= 0x1p-26)
        return a == 0x1p-26 ? 0x1.0000000000001p+0 : 1;
    if (a < 0x1p-27)
        return x;
    double y;
    if (a <= 3 && which != 2) {
        PbrtDD t = pm_hyper_local(a, which);
        y = pm_near_midpoint(t, 0x1p-6) ? pm_hyper_precise(a, which).hi : t.hi;
    } else
        y = pm_hyper_precise(a, which).hi;
    return which == 1 ? y : pm_copysign(y, x);
}

static inline float pm_hyper32(float x, int which) {
    double a = pm_abs(x);
    if (a < 0x1p-13)
        return which == 1 ? 1 : x;
    if (a != a)
        return x;
    if (which == 2 && a >= 10)
        return x < 0 ? -1 : 1;
    double y;
    if (a <= 3 && which != 2) {
        int i = (int)pm_nearest(a * 16);
        double h = a - i * 0x1p-4, z = h * h;
        double s = pm_hyper_knots[i][which].hi, c = pm_hyper_knots[i][1 - which].hi;
        double ds = h + (h * z) * (1. / 6 + z * (1. / 120 + z / 5040));
        double dc = z * (.5 + z * (1. / 24 + z * (1. / 720 + z / 40320)));
        y = s + (c * ds + s * dc);
    } else if (which == 2) {
        double t = pbrt_expm1_64(2 * a);
        y = t / (t + 2);
    } else if (a > 90)
        y = pm_inf();
    else {
        double e = pbrt_exp64(a);
        y = .5 * e + (which == 0 ? -.5 : .5) / e;
    }
    uint32_t bits = (uint32_t)pm_bits(y) & 0x1fffffffu;
    float f = bits - (0x10000000u - 64) <= 128 ? pm_float(pm_hyper_precise(a, which))
                                                : (float)y;
    return which != 1 && x < 0 ? -f : f;
}

static inline double pbrt_sinh64(double x) { return pm_hyper64(x, 0); }
static inline double pbrt_cosh64(double x) { return pm_hyper64(x, 1); }
static inline double pbrt_tanh64(double x) { return pm_hyper64(x, 2); }
static inline float pbrt_sinh32(float x) { return pm_hyper32(x, 0); }
static inline float pbrt_cosh32(float x) { return pm_hyper32(x, 1); }
static inline float pbrt_tanh32(float x) { return pm_hyper32(x, 2); }

#endif
