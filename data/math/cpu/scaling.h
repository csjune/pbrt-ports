// SPDX-License-Identifier: Apache-2.0
#ifndef PBRT_PORTABLE_MATH_SCALING_H
#define PBRT_PORTABLE_MATH_SCALING_H

#include "base.h"

static inline double pm_frexp(double x, int *e) {
    uint64_t u = pm_bits(x);
    int field = (int)((u >> 52) & 2047);
    if (field == 0) {
        if (x == 0) {
            *e = 0;
            return x;
        }
        u = pm_bits(x * 0x1p54);
        field = (int)((u >> 52) & 2047) - 54;
    } else if (field == 2047) {
        *e = 0;
        return x;
    }
    *e = field - 1022;
    return pm_double((u & 0x800fffffffffffffULL) | 0x3fe0000000000000ULL);
}

// Exact binary long division. Each subtraction is between values with
// ratio in [1, 2], and the last rescaling restores a representable remainder.
static inline double pm_fmod(double x, double y) {
    if (!(pm_abs(x) < pm_inf()) || y != y || y == 0)
        return pm_nan();
    if (pm_abs(x) < pm_abs(y))
        return x;
    int a, b;
    double r = pm_frexp(pm_abs(x), &a), d = pm_frexp(pm_abs(y), &b);
    while (a > b) {
        if (r >= d)
            r -= d;
        if (r == 0)
            break;
        r *= 2;
        --a;
    }
    return pm_copysign(pm_ldexp(r >= d ? r - d : r, b), x);
}

// Round halfway cases away from zero without adding 0.5 in floating
// point. The representable number just below 0.5 must still round to zero.
static inline double pm_round(double x) {
    uint64_t u = pm_bits(x);
    int e = (int)((u >> 52) & 2047) - 1023;
    if (e >= 52)
        return x;
    if (e < 0)
        return pm_copysign(e == -1 ? 1 : 0, x);
    uint64_t step = 1ULL << (52 - e);
    return pm_double((u + (step >> 1)) & ~(step - 1));
}

#endif
