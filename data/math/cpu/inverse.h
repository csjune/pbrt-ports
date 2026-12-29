// SPDX-License-Identifier: Apache-2.0
#ifndef PBRT_PORTABLE_MATH_INVERSE_H
#define PBRT_PORTABLE_MATH_INVERSE_H

#include "base.h"
#include "inverse_tables.inc"

// After folding the angle, 0 <= a <= b. Let s be the nearest multiple
// of 1/16 to a/b. Then atan(a/b) = atan(s) + atan((a-s*b)/(b+s*a)).
// The table includes the quadrant offset, so even pi/2 - atan(s) only
// requires one final addition. Rows 1 and 2 subtract the reduced angle.
static inline int pm_angle_row(double y, double x) {
    return 2 * (y > pm_abs(x)) + (x < 0);
}

static inline int pm_angle_index(double a, double b) {
    return (int)pm_nearest(16 * (a / b));
}

// A slow path for an ambiguous rounding. On |t| <= 1/32 the omitted
// terms after t^23 have magnitude less than |t| * 2^-124. The derivative
// correction accounts for the low part of a square root in asin or acos.
static inline PbrtDD pm_precise_angle(double a, double b, int row, int k,
                                      double correction) {
    double s = k * 0x1p-4;
    PbrtDD num = pm_add(pm_dd(a, 0), pm_prod(-s, b));
    PbrtDD den = pm_add(pm_dd(b, 0), pm_prod(s, a));
    PbrtDD t = pm_div(num, den);
    if (row == 1 || row == 2)
        t = pm_neg(t);
    PbrtDD z = pm_mul(t, t), p = pm_atan_coeff[10];
    for (int i = 9; i >= 0; --i)
        p = pm_add(pm_atan_coeff[i], pm_mul(z, p));
    PbrtDD r = pm_add(t, pm_mul(pm_mul(z, t), p));
    return pm_add(pm_quadrant[row][k], pm_add(r, pm_dd(correction, 0)));
}

// All binary32 inputs divide without overflow or underflow in binary64.
// A degree-nine polynomial suffices for the usual case. Only a narrow
// band around a binary32 midpoint needs the compensated evaluation.
static inline int pm_float_ambiguous(double angle) {
    uint64_t low = pm_bits(angle) & 0x1fffffffULL;
    return angle < 0x1p-126 || (low >= 0x0fffff00 && low <= 0x10000100);
}

static inline double pm_small_angle(double a, double b, int row, int k) {
    double s = k * 0x1p-4;
    double t = pm_fma(-s, b, a) / pm_fma(s, a, b);
    double z = t * t;
    double p = pm_fma(z, 1. / 9, -1. / 7);
    p = pm_fma(z, p, 1. / 5);
    p = pm_fma(z, p, -1. / 3);
    double r = pm_fma(z * t, p, t);
    return pm_quadrant[row][k].hi + ((row == 1 || row == 2) ? -r : r);
}

// An angle can be closer to a midpoint than the error of the double-double
// evaluation. Instead of evaluating atan to yet more digits, determine the
// side of the midpoint from y*cos(m) - x*sin(m). The same test for asin and
// acos uses y - sin(m) and cos(m) - x. The midpoint m is a sum of two
// doubles. Expand its sine and cosine through degree 72 (< 2^-228 tail for
// |m| <= pi) in four-component arithmetic, only for these very rare ties.
typedef struct {
    double v[4];
} PmAngleSum;

static inline void pm_angle_accumulate(PmAngleSum *a, int first, double x) {
    for (int i = first; i < 4; ++i) {
        PbrtDD s = pm_sum(a->v[i], x);
        a->v[i] = s.hi;
        x = s.lo;
    }
}

// Horner step for the factorial series, multiplying by m/n. Propagate
// the product and division residuals to the remaining components.
static inline PmAngleSum pm_angle_step(PmAngleSum a, PbrtDD m, int n) {
    PmAngleSum z = {{0, 0, 0, 0}};
    for (int i = 0; i < 4; ++i) {
        PbrtDD p = pm_prod(a.v[i], m.hi);
        PbrtDD q = pm_prod(a.v[i], m.lo);
        pm_angle_accumulate(&z, 0, p.hi);
        pm_angle_accumulate(&z, 1, p.lo);
        pm_angle_accumulate(&z, 1, q.hi);
        pm_angle_accumulate(&z, 2, q.lo);
    }
    for (int i = 0; i < 4; ++i) {
        double v = z.v[i];
        z.v[i] = v / n;
        pm_angle_accumulate(&z, i + 1, pm_fma(-z.v[i], n, v));
    }
    return z;
}

enum PmAngleKind { PM_ATAN, PM_ASIN, PM_ACOS };

static inline double pm_angle_tie(PbrtDD angle, double a, double b, int row,
                                  enum PmAngleKind kind) {
    double other = pm_double(pm_bits(angle.hi) + (angle.lo > 0 ? 1 : -1));
    double low = angle.lo > 0 ? angle.hi : other;
    double high = angle.lo > 0 ? other : angle.hi;
    PbrtDD mid = pm_dd(low, (high - low) * 0.5);
    double x = row >= 2 ? a : b, y = row >= 2 ? b : a;
    if (row & 1)
        x = -x;
    double c = kind == PM_ATAN ? y : (kind == PM_ACOS ? 1 : 0);
    double s = kind == PM_ATAN ? -x : (kind == PM_ASIN ? -1 : 0);
    double coeff[4] = {c, s, -c, -s};
    PmAngleSum result = {{0, 0, 0, 0}};
    for (int n = 72; n >= 1; --n) {
        pm_angle_accumulate(&result, 0, coeff[n & 3]);
        result = pm_angle_step(result, mid, n);
    }
    pm_angle_accumulate(&result, 0, kind == PM_ASIN ? y : c);
    if (kind == PM_ACOS)
        pm_angle_accumulate(&result, 0, -x);
    double v = result.v[0] + result.v[1] + result.v[2] + result.v[3];
    return v > 0 ? high : low;
}

// Compute an angle with a nonnegative ordinate. For a nonzero anchor
// the cancellation in a-s*b makes the numerator exact. Keep the low
// part of b+s*a and the division residual through the final rounding.
static inline double pm_angle64(double a, double b, int row, double correction,
                                enum PmAngleKind kind) {
    int k = pm_angle_index(a, b);
    double s = k * 0x1p-4;
    double num = pm_fma(-s, b, a), den = pm_fma(s, a, b);
    double dl = pm_fma(s, a, b - den);
    double t = num / den;
    double residual = pm_fma(-t, den, num) - t * dl;

    double z = t * t;
    double p = pm_fma(z, 1. / 13, -1. / 11);
    p = pm_fma(z, p, 1. / 9);
    p = pm_fma(z, p, -1. / 7);
    p = pm_fma(z, p, 1. / 5);
    p = pm_fma(z, p, -1. / 3);
    double tail = pm_fma(z * t, p, residual / (den * (1 + z)));
    if (row == 1 || row == 2) {
        t = -t;
        tail = -tail;
    }
    PbrtDD center = pm_quadrant[row][k];
    // The center dominates t, except at zero where the sum is exact.
    PbrtDD sum = pm_fast_sum(center.hi, t);
    double lo = sum.lo + ((center.lo + correction) + tail);

    // The first pass is accurate to much better than 1/128 ulp before
    // rounding. Enlarge the residual so a near tie takes the slow path.
    PbrtDD result = pm_fast_sum(sum.hi, lo);
    if (result.hi + 1.015625 * result.lo == result.hi)
        return result.hi;
    result = pm_precise_angle(a, b, row, k, correction);
    if (result.hi + 0x1.00000000004p+0 * result.lo != result.hi)
        return pm_angle_tie(result, a, b, row, kind);
    return result.hi;
}

// When the exact quotient is a subnormal midpoint, atan(q) is strictly
// smaller than q. Recover that tie from a scaled quotient and exact FMA.
static inline double pm_tiny_ratio(double a, double b, int row) {
    if (row != 0)
        return pm_quadrant[row][0].hi;
    double q = a / b;
    if (q > 0 && q <= 0x1p-1022) {
        double scaled = a * 0x1p100, r = scaled / b;
        if (q * 0x1p100 - r == 0x1p-975 && pm_fma(-r, b, scaled) == 0)
            q = pm_double(pm_bits(q) - 1);
    }
    return q;
}

static inline double pbrt_atan2_64(double y, double x) {
    double ay = pm_abs(y), ax = pm_abs(x);
    if (x != x || y != y)
        return pm_nan();
    if (ay == 0)
        return pm_bits(x) >> 63 ? pm_copysign(0x1.921fb54442d18p+1, y) : y;
    if (ax == 0 || (ay == pm_inf() && ax != pm_inf()))
        return pm_copysign(0x1.921fb54442d18p+0, y);
    if (ax == pm_inf()) {
        double v = ay == pm_inf() ? (x < 0 ? 0x1.2d97c7f3321d2p+1 : 0x1.921fb54442d18p-1)
                                  : (x < 0 ? 0x1.921fb54442d18p+1 : 0);
        return pm_copysign(v, y);
    }

    int row = pm_angle_row(ay, x);
    double a = row >= 2 ? ax : ay, b = row >= 2 ? ay : ax;
    if (b < 0x1p-500) {
        a *= 0x1p600;
        b *= 0x1p600;
    } else if (b > 0x1p500) {
        if (a < b * 0x1p-60)
            return pm_copysign(pm_tiny_ratio(a, b, row), y);
        a *= 0x1p-600;
        b *= 0x1p-600;
    }
    if (a < b * 0x1p-60)
        return pm_copysign(pm_tiny_ratio(a, b, row), y);
    return pm_copysign(pm_angle64(a, b, row, 0, PM_ATAN), y);
}

static inline float pbrt_atan2_32(float y, float x) {
    double ay = pm_abs(y), ax = pm_abs(x);
    if (ay == 0 || ax == 0 || !(ay < pm_inf() && ax < pm_inf()))
        return (float)pbrt_atan2_64(y, x);
    int row = pm_angle_row(ay, x);
    double a = row >= 2 ? ax : ay, b = row >= 2 ? ay : ax;
    int k = pm_angle_index(a, b);
    double angle = pm_small_angle(a, b, row, k);
    if (pm_float_ambiguous(angle))
        angle = pm_float(pm_precise_angle(a, b, row, k, 0));
    return (float)pm_copysign(angle, y);
}

static inline double pbrt_atan64(double x) {
    if (pm_abs(x) < 0x1p-27)
        return x;
    return pbrt_atan2_64(x, 1);
}

static inline float pbrt_atan32(float x) {
    if (pm_abs(x) < 0x1p-13)
        return x;
    return pbrt_atan2_32(x, 1);
}

// If s = sqrt(1-x*x), recover its low part from the residual of the
// unit-circle equation. The angular correction is +/- x times that part.
static inline double pm_root_correction(double x, double z, double s) {
    double u = 1 - z;
    double zl = pm_fma(-x, x, u) + ((1 - u) - z);
    return x * ((pm_fma(-s, s, z) + zl) / (2 * s));
}

static inline double pm_inverse_chord64(double x, int cosine) {
    double a = pm_abs(x);
    if (!(a <= 1))
        return pm_nan();
    if (a == 1)
        return cosine ? (x < 0 ? 0x1.921fb54442d18p+1 : 0)
                      : pm_copysign(0x1.921fb54442d18p+0, x);
    if (!cosine && a < 0x1p-27)
        return x;
    if (cosine && a < 0x1p-58)
        return 0x1.921fb54442d18p+0;

    double z = pm_fma(-a, a, 1), s = pm_sqrt(z);
    double corr = pm_root_correction(a, z, s);
    int row = cosine ? pm_angle_row(s, x) : pm_angle_row(a, s);
    double angle =
        pm_angle64(a < s ? a : s, a < s ? s : a, row,
                   cosine ? pm_copysign(1, x) * corr : -corr, cosine ? PM_ACOS : PM_ASIN);
    return cosine ? angle : pm_copysign(angle, x);
}

// Degree 11 in z = t^2. The Chebyshev interpolation remainder is below
// 2^-48 on [0, 1/4]. The midpoint test allows 256 binary64 ulps
// for polynomial evaluation, argument reduction and reconstruction.
static inline double pm_chord_poly(double z) {
    const double *p = pm_chord_fast;
    double z2 = z * z, z4 = z2 * z2;
    double a = pm_fma(z2, pm_fma(z, p[3], p[2]), pm_fma(z, p[1], p[0]));
    double b = pm_fma(z2, pm_fma(z, p[7], p[6]), pm_fma(z, p[5], p[4]));
    double c = pm_fma(z2, pm_fma(z, p[11], p[10]), pm_fma(z, p[9], p[8]));
    return pm_fma(z4, pm_fma(z4, c, b), a);
}

static inline float pm_inverse_chord32(float x, int cosine) {
    double a = pm_abs(x);
    if (!(a < 1) || a == 0)
        return (float)pm_inverse_chord64(x, cosine);
    // For a > 1/2, acos(a) = 2 asin(sqrt((1-a)/2)).
    int reflect = a > 0.5;
    double z = reflect ? (1 - a) * 0.5 : a * a;
    double t = reflect ? pm_sqrt(z) : a;
    double r = t * pm_chord_poly(z);
    double angle;
    if (cosine)
        angle = reflect ? (x < 0 ? 0x1.921fb54442d18p+1 - 2 * r : 2 * r)
                        : 0x1.921fb54442d18p+0 - pm_copysign(r, x);
    else
        angle = reflect ? 0x1.921fb54442d18p+0 - 2 * r : r;

    if (pm_float_ambiguous(angle)) {
        z = pm_fma(-a, a, 1);
        double s = pm_sqrt(z);
        int row = cosine ? pm_angle_row(s, x) : pm_angle_row(a, s);
        double u = a < s ? a : s, v = a < s ? s : a;
        double corr = pm_root_correction(a, z, s);
        double delta = cosine ? pm_copysign(1, x) * corr : -corr;
        angle = pm_float(pm_precise_angle(u, v, row, pm_angle_index(u, v), delta));
    }
    return (float)(cosine ? angle : pm_copysign(angle, x));
}

static inline double pbrt_asin64(double x) {
    return pm_inverse_chord64(x, 0);
}
static inline double pbrt_acos64(double x) {
    return pm_inverse_chord64(x, 1);
}
static inline float pbrt_asin32(float x) {
    return pm_inverse_chord32(x, 0);
}
static inline float pbrt_acos32(float x) {
    return pm_inverse_chord32(x, 1);
}

#endif
