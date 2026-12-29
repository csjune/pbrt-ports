// SPDX-License-Identifier: Apache-2.0
// Scalar error functions and inverse hyperbolic tangent. The coefficients
// come directly from convergent series (see gen_erf_atanh.py).
#ifndef PBRT_PORTABLE_MATH_ERF_ATANH_H
#define PBRT_PORTABLE_MATH_ERF_ATANH_H

#include "base.h"
#include "erf_atanh_coeffs.inc"

// High-order terms have negligible impact on the low bits. Only the
// beginning of each series needs compensated operations.
static inline double pm_erf_plain(double x, const PbrtDD *c, int count) {
    double p = c[count - 1].hi;
    for (int i = count - 2; i >= 0; --i)
        p = p * x + c[i].hi;
    return p;
}

static inline PbrtDD pm_erf_poly(PbrtDD x, const PbrtDD *c, int degree, int cutoff) {
    double t = pm_erf_plain(x.hi, c + cutoff, degree - cutoff + 1);
    PbrtDD p = pm_dd(t, 0);
    for (int i = cutoff - 1; i >= 0; --i) {
        PbrtDD m = pm_prod(x.hi, p.hi);
        double residue = (m.lo + p.lo * x.hi) + (p.hi * x.lo + c[i].lo);
        // |c[i]| >= |m| for all four series on their reduced domains.
        p = pm_fast_sum(c[i].hi, m.hi);
        p.lo += residue;
    }
    return pm_fast_sum(p.hi, p.lo);
}

// Apply an exact power of two to a positive normalized pair. If the result
// is subnormal, the low component decides which way a halfway significand
// rounds. Scaling the rounded high component alone would round twice.
static inline PbrtDD pm_erf_rescale(PbrtDD a, int power) {
    uint64_t bits = pm_bits(a.hi);
    int exponent = (int)(bits >> 52) + power;
    uint64_t fraction = bits & 0x000fffffffffffffULL;
    if (exponent > 0) {
        // Below 2^-153 the full series is already in use, and a binary32
        // result rounds to zero. Avoid an unnecessary underflow in lo.
        double lo = exponent >= 870 ? pm_ldexp(a.lo, power) : 0;
        return pm_dd(pm_double(((uint64_t)exponent << 52) | fraction), lo);
    }
    int shift = 1 - exponent;
    if (shift > 53)
        return pm_dd(0, 0);
    uint64_t significand = (1ULL << 52) | fraction;
    uint64_t half = 1ULL << (shift - 1);
    uint64_t remainder = significand & (2 * half - 1);
    uint64_t result = significand >> shift;
    if (remainder > half ||
        (remainder == half && (a.lo > 0 || (a.lo == 0 && (result & 1)))))
        ++result;
    return pm_dd(pm_double(result), 0);
}

// Select the midpoint of the lower or upper half of the binade.
static inline double pm_erf_tail_center(int i) {
    return pm_double(((uint64_t)(1023 + (i >> 1)) << 52) |
                     ((uint64_t)(1 + 2 * (i & 1)) << 50));
}

// For 1 <= x < 28 the Taylor coefficients of exp(x*x) erfc(x) at c are bounded by
// 1/(sqrt(pi)*c^(n+1)), by integrating exp(-t*t-2*c*t). Since |x-c|/c
// is at most 1/5, terms above degree 48 contribute less than 2^-112 / c.
static inline PbrtDD pm_erf_tail(double x, int quick) {
    int i = (int)(pm_bits(x) >> 51) - 2 * 1023;
    double center = pm_erf_tail_center(i);
    PbrtDD scaled = pm_erf_poly(pm_dd(x - center, 0), pm_erf_tail_coeff[i],
                                quick ? 31 : 48, quick ? 9 : 25);

    // Keep -x*x = -k*ln(2) + r in two parts. |r| <= ln(2)/2 up to
    // rounding in the index choice. Degree 17 is used in the quick pass,
    // degree 24 for the wider precision pass and extremely small results.
    PbrtDD square = pm_prod(x, x);
    int k = (int)(square.hi / pm_erf_ln2.hi + 0.5);
    PbrtDD r = pm_add(pm_scale(pm_erf_ln2, k), pm_neg(square));
    PbrtDD e = pm_erf_poly(r, pm_erf_exp_coeff, quick ? 17 : 24, quick ? 7 : 14);
    return pm_erf_rescale(pm_mul(scaled, e), -k);
}

static inline PbrtDD pm_erf_from_tail(double x, int complement, PbrtDD tail) {
    if (complement)
        return x < 0 ? pm_add(pm_dd(2, 0), pm_neg(tail)) : tail;
    PbrtDD y = pm_add(pm_dd(1, 0), pm_neg(tail));
    return x < 0 ? pm_neg(y) : y;
}

static inline PbrtDD pm_erf_core(double x, int complement, int quick) {
    double a = pm_abs(x);
    if (x != x)
        return pm_dd(x + x, 0);
    if (a == 0)
        return pm_dd(complement ? 1 : x, 0);
    if (a < 1) {
        PbrtDD y;
        if (a < 0x1p-60) {
            // The relative cubic correction is below 2^-120. Scale before
            // multiplying so even the smallest input retains its residue.
            y = pm_erf_rescale(pm_scale(pm_erf_coeff[0], a * 0x1p128), -128);
        } else {
            // Integrate the series for exp(-t*t) between 0 and a.
            // The quick pass uses this series only below 1/8.
            int degree = quick ? 10 : (a <= .25 ? 15 : (a <= .5 ? 21 : 30));
            int cutoff = quick ? 4 : (a <= .25 ? 9 : (a <= .5 ? 12 : 18));
            y = pm_scale(pm_erf_poly(pm_prod(a, a), pm_erf_coeff, degree, cutoff), a);
        }
        if (x < 0)
            y = pm_neg(y);
        return complement ? pm_add(pm_dd(1, 0), pm_neg(y)) : y;
    }
    if (a >= 6 && (!complement || x < 0))
        return pm_dd(complement ? 2 : pm_copysign(1, x), 0);
    if (a >= 28)
        return pm_dd(0, 0);
    PbrtDD tail = pm_erf_tail(a, quick && a < 10);
    return pm_erf_from_tail(x, complement, tail);
}

// Round log2((1+a)/(1-a)) to an integer by comparing the normalized
// significand to sqrt(2). The exact index is not required at a tie.
static inline int pm_erf_log_index(double a) {
    uint64_t ratio = pm_bits((1 + a) / (1 - a));
    int k = (int)(ratio >> 52) - 1023;
    return k + ((ratio & 0x000fffffffffffffULL) >= 0x6a09e667f3bcdULL);
}

static inline PbrtDD pm_erf_atanh(double x, int quick) {
    double a = pm_abs(x);
    if (x != x)
        return pm_dd(x + x, 0);
    if (a > 1)
        return pm_dd(pm_nan(), 0);
    if (a == 1)
        return pm_dd(pm_copysign(pm_inf(), x), 0);
    if (a < 0x1p-27)
        return pm_dd(x, 0);

    // (1+a)/(1-a) = 2^k (1+s)/(1-s). Choosing the nearest power in
    // log space bounds |s| by 3-2*sqrt(2) up to rounding in the index.
    PbrtDD s = pm_dd(a, 0);
    int k = 0;
    if (a > .17) {
        k = pm_erf_log_index(a);
        PbrtDD p = pm_sum(1, a);
        PbrtDD q = pm_scale(pm_sum(1, -a), pm_double((uint64_t)(1023 + k) << 52));
        s = pm_div(pm_add(p, pm_neg(q)), pm_add(p, q));
    }
    PbrtDD p =
        pm_erf_poly(pm_mul(s, s), pm_erf_atanh_coeff, quick ? 13 : 20, quick ? 3 : 10);
    PbrtDD y = pm_add(pm_mul(s, p), pm_scale(pm_erf_ln2, .5 * k));
    return x < 0 ? pm_neg(y) : y;
}

// Taylor series for erfc at midpoints on [1/8, 3). Terms from degree
// five on contribute less than 2^-19 relative to either final result.
// The generator checks this bound and the degree-16 truncation error.
static inline PbrtDD pm_erf_window(double x, int complement) {
    double a = pm_abs(x);
    int i = (int)(a * 16);
    double d = a - (i + .5) * 0x1p-4;
    const PmErfWindow *w = &pm_erf_windows[i - 2];
    double d2 = d * d;
    double even = w->high[10], odd = w->high[11];
    for (int j = 8; j >= 0; j -= 2) {
        even = even * d2 + w->high[j];
        odd = odd * d2 + w->high[j + 1];
    }
    PbrtDD poly = pm_dd(even + d * odd, 0);
    for (int j = 4; j >= 0; --j) {
        PbrtDD t = pm_prod(poly.hi, d);
        double rem = (poly.lo * d + t.lo) + w->low[j].lo;
        poly = pm_sum(w->low[j].hi, t.hi);
        poly.lo += rem;
    }
    PbrtDD tail = pm_fast_sum(poly.hi, poly.lo);
    return pm_erf_from_tail(x, complement, tail);
}

// Recompute near a rounding boundary. Measure the spacing toward the
// residual, since upward and downward spacing differ at powers of two.
static inline int pm_erf_doubt(PbrtDD y) {
    if (y.lo == 0)
        return 0;
    uint64_t bits = pm_bits(y.hi);
    uint64_t adj = ((y.hi > 0) == (y.lo > 0)) ? bits + 1 : bits - 1;
    return pm_abs(y.lo) >= .499 * pm_abs(pm_double(adj) - y.hi);
}

static inline double pm_erf_rounded(double x, int complement) {
    double a = pm_abs(x);
    PbrtDD y =
        a >= .125 && a < 3 ? pm_erf_window(x, complement) : pm_erf_core(x, complement, 1);
    return pm_erf_doubt(y) ? pm_erf_core(x, complement, 0).hi : y.hi;
}

static inline double pbrt_erf64(double x) { return pm_erf_rounded(x, 0); }
static inline double pbrt_erfc64(double x) { return pm_erf_rounded(x, 1); }

// atanh(a) = atanh(c) + atanh((a-c)/(1-ac)). Pick c from the
// binade of 1-a, making a-c exact and |(a-c)/(1-ac)| at most 1/32.
static inline double pbrt_atanh64(double x) {
    double a = pm_abs(x);
    PbrtDD y;
    if (a >= .125 && a < .984375) {
        uint64_t u = pm_bits(1 - a);
        int i = 1023 * 16 - 1 - (int)(u >> 48);
        double c = 1 - pm_double((u & 0xffff000000000000ULL) | 0x0000800000000000ULL);
        PbrtDD product = pm_prod(a, c);
        PbrtDD denominator = pm_sum(1, -product.hi);
        denominator.lo -= product.lo;
        PbrtDD s = pm_div(pm_dd(a - c, 0), denominator);
        double z = s.hi * s.hi;
        double correction = s.hi * z * pm_erf_plain(z, pm_erf_atanh_coeff + 1, 6);
        PbrtDD base = pm_erf_atanh_centers[i];
        PbrtDD t = pm_fast_sum(base.hi, s.hi);
        y = pm_fast_sum(t.hi, (t.lo + base.lo) + (s.lo + correction));
        if (x < 0)
            y = pm_neg(y);
    } else
        y = pm_erf_atanh(x, 1);
    return pm_erf_doubt(y) ? pm_erf_atanh(x, 0).hi : y.hi;
}

// The binary32 paths evaluate shorter series in binary64. When the
// error window straddles a binary32 midpoint, narrow the full pair once.
static inline float pm_erf_single(float x, int complement) {
    double a = pm_abs(x), y;
    if (a < 1) {
        y = x * pm_erf_plain(a * a, pm_erf_coeff, 17);
        if (complement)
            y = 1 - y;
    } else if (a < 11) {
        if (a >= 4 && (!complement || x < 0))
            return complement ? 2.f : (x < 0 ? -1.f : 1.f);
        int i = (int)(pm_bits(a) >> 51) - 2 * 1023;
        double center = pm_erf_tail_center(i);
        int k = (int)(a * a / pm_erf_ln2.hi + 0.5);
        double rem = k * pm_erf_ln2.hi - a * a;
        double scaled = pm_erf_plain(a - center, pm_erf_tail_coeff[i], 21);
        double tail = scaled * pm_erf_plain(rem, pm_erf_exp_coeff, 13) *
                      pm_double((uint64_t)(1023 - k) << 52);
        if (complement)
            y = x < 0 ? 2 - tail : tail;
        else
            y = pm_copysign(1 - tail, x);
    } else
        return pm_float(pm_erf_core(x, complement, 0));
    double err = y * 0x1p-41;
    float lo = (float)(y - err), hi = (float)(y + err);
    return lo == hi ? lo : pm_float(pm_erf_core(x, complement, 0));
}

static inline float pbrt_erf32(float x) { return x == 0 ? x : pm_erf_single(x, 0); }
static inline float pbrt_erfc32(float x) { return pm_erf_single(x, 1); }

static inline float pbrt_atanh32(float x) {
    double a = pm_abs(x);
    if (!(a < 1))
        return pm_float(pm_erf_atanh(x, 0));
    if (a < 0x1p-13)
        return x;
    double s = a;
    int k = 0;
    if (a > .17) {
        k = pm_erf_log_index(a);
        double p = 1 + a;
        double q = (1 - a) * pm_double((uint64_t)(1023 + k) << 52);
        s = (p - q) / (p + q);
    }
    double y = s * pm_erf_plain(s * s, pm_erf_atanh_coeff, 11) + .5 * k * pm_erf_ln2.hi;
    double err = y * 0x1p-44;
    float lo = (float)(y - err), hi = (float)(y + err);
    return lo == hi ? (x < 0 ? -lo : lo) : pm_float(pm_erf_atanh(x, 0));
}

#endif
