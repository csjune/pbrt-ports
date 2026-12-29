// SPDX-License-Identifier: Apache-2.0
// CPU exponentials, logarithms and powers. No host math-library calls.
#ifndef PBRT_PORTABLE_MATH_LOGEXP_H
#define PBRT_PORTABLE_MATH_LOGEXP_H

#include "base.h"
#include "logexp_tables.h"

// Scale a positive, normalized pair by 2^e. A subnormal result has a fixed
// spacing of 2^-1074. Round the pair once at that spacing, using the low
// term to resolve an exactly half-integral high term.
static inline PbrtDD pm_exp_scale(PbrtDD a, int e) {
    if (e <= -1022 || e >= 1024) {
        int n = (int)(pm_bits(a.hi) >> 52) - 1023;
        double f = pm_double((uint64_t)(1023 - n) << 52);
        a = pm_dd(a.hi * f, a.lo * f);
        e += n;
        if (e > 1023)
            return pm_dd(pm_inf(), 0);
        if (e < -1075)
            return pm_dd(0, 0);
        if (e < -1022) {
            double v = a.hi * pm_double((uint64_t)(2097 + e) << 52);
            double q = pm_nearest(v);
            if (v - q == 0.5 && a.lo > 0)
                q += 1;
            if (v - q == -0.5 && a.lo < 0)
                q -= 1;
            return pm_dd(pm_double((uint64_t)q), 0);
        }
    }
    double f = pm_double((uint64_t)(1023 + e) << 52);
    return pm_dd(a.hi * f, a.lo * f);
}

// The small addend can lie exactly on a rounding boundary of the larger
// one. Round it to odd first so its low term can still break a tie, e.g.
// expm1(2^-52) = 2^-52 + 2^-105 + 2^-156/6 + ... .
static inline PbrtDD pm_exp_add_small(double x, PbrtDD delta) {
    uint64_t bits = pm_bits(delta.hi);
    if (delta.lo != 0 && (bits & 1) == 0) {
        if ((delta.hi > 0) == (delta.lo > 0))
            ++bits;
        else
            --bits;
    }
    double h = x + pm_double(bits);
    return pm_dd(h, (x - h + delta.hi) + delta.lo);
}

// exp(r)-1 for |r| <= log(2)/256. Evaluate the less significant terms
// in binary64 and retain the product and addition residuals near zero.
static inline PbrtDD pm_exp_small(PbrtDD r) {
    double x = r.hi;
    double p = pm_fma(x, 1.0 / 3628800, 1.0 / 362880);
    p = pm_fma(x, p, 1.0 / 40320);
    p = pm_fma(x, p, 1.0 / 5040);
    PbrtDD t = pm_dd(p, 0);
    for (int i = 3; i >= 0; --i)
        t = pm_add(pm_exp_series[i], pm_scale(t, x));
    t = pm_add(pm_dd(0.5, 0), pm_scale(t, x));
    PbrtDD v = pm_mul(pm_prod(x, x), t);
    double lo = pm_fma(1 + (x + v.hi), r.lo, v.lo);
    return pm_exp_add_small(x, pm_sum(v.hi, lo));
}

typedef struct {
    PbrtDD r;
    int i, e;
} PmExpReduction;

static inline PmExpReduction pm_exp_reduce(PbrtDD x, int base2) {
    double k = pm_nearest(x.hi * (base2 ? 128 : pm_log_inv_ln2.hi * 128));
    PbrtDD r;
    if (base2) {
        r = pm_mul(pm_dd(x.hi - k / 128, x.lo), pm_log_ln2);
    } else {
        // The first remainder is exact. Its magnitude is below 2^-8
        // and both terms lie on a grid of spacing >= 2^-61 when k != 0.
        double h = pm_fma(-k, pm_log_ln2.hi / 128, x.hi);
        double l = pm_fma(-k, pm_log_ln2.lo / 128, x.lo);
        r = pm_sum(h, l);
    }
    int i = (int)((unsigned)(int)k & 127);
    PmExpReduction z = {r, i, ((int)k - i) / 128};
    return z;
}

// exp(x) or exp2(x), multiplied by 2^scale before rounding. A separate
// scale permits cosh and sinh to use exp(|x|)/2 near overflow.
static inline PbrtDD pm_exp_kernel(PbrtDD x, int scale, int base2, int minus_one) {
    if (x.hi != x.hi)
        return pm_dd(x.hi, 0);
    if (x.hi > (base2 ? 1028 : 714))
        return pm_dd(pm_inf(), 0);
    if (x.hi < (base2 ? -1080 : -750))
        return pm_dd(minus_one ? -1 : 0, 0);

    PmExpReduction z = pm_exp_reduce(x, base2);
    PbrtDD tail = pm_exp_small(z.r);
    if (minus_one && z.i == 0 && z.e == 0)
        return tail;
    int i = z.i;
    PbrtDD a = pm_exp_anchor[i];
    PbrtDD y = i == 0 ? pm_exp_add_small(1, tail) : pm_add(a, pm_mul(a, tail));
    y = pm_exp_scale(y, scale + z.e);
    return minus_one && y.hi < pm_inf() ? pm_add(y, pm_dd(-1, 0)) : y;
}

static inline PbrtDD pm_exp_dd(PbrtDD x, int scale) {
    return pm_exp_kernel(x, scale, 0, 0);
}

static inline PbrtDD pm_expm1_dd(PbrtDD x) {
    if (x.hi == 0 && x.lo == 0)
        return x;
    return pm_exp_kernel(x, 0, 0, 1);
}

static inline PbrtDD pm_exp_compensated(PmExpReduction z, int minus_one) {
    // Correction to the linear term. The Taylor remainder after degree
    // seven is smaller than 2^-82 throughout the reduced interval.
    double r = z.r.hi;
    double p = pm_fma(r, 1.0 / 5040, 1.0 / 720);
    p = pm_fma(r, p, 1.0 / 120);
    p = pm_fma(r, p, 1.0 / 24);
    p = pm_fma(r, p, 1.0 / 6);
    p = pm_fma(r, p, 0.5);
    double w = r * r * p;
    w = pm_fma(1 + (r + w), z.r.lo, w);
    if (minus_one && z.i == 0 && z.e == 0)
        return pm_fast_sum(r, w);

    PbrtDD a = pm_exp_anchor[z.i];
    PbrtDD b = pm_prod(a.hi, r);
    PbrtDD c = pm_fast_sum(a.hi, b.hi);
    double l = pm_fma(a.lo, r, (a.lo + b.lo) + c.lo);
    PbrtDD u = pm_fast_sum(c.hi, pm_fma(a.hi, w, l));
    double scale = pm_double((uint64_t)(1023 + z.e) << 52);
    if (minus_one) {
        PbrtDD v = pm_sum(u.hi * scale, -1);
        return pm_fast_sum(v.hi, v.lo + u.lo * scale);
    }
    return pm_dd(u.hi * scale, u.lo * scale);
}

static inline double pm_exp_binary64(double x, int base2, int minus_one) {
    if (pm_abs(x) < 0x1p-54)
        return minus_one ? x : 1;
    if (minus_one && x < -38)
        return -1;
    if (pm_abs(x) <= (base2 ? 1024 : 710)) {
        PmExpReduction z = pm_exp_reduce(pm_dd(x, 0), base2);
        if (z.e > -1022 && z.e < 1024) {
            PbrtDD v = pm_exp_compensated(z, minus_one);
            // Subtracting one amplifies the polynomial error near zero.
            double guard = minus_one && pm_abs(x) < 0.25 ? 0x1p-5 : 0x1p-10;
            if (!pm_near_midpoint(v, guard))
                return v.hi;
        }
    }
    return pm_exp_kernel(pm_dd(x, 0), 0, base2, minus_one).hi;
}

static inline double pbrt_exp64(double x) { return pm_exp_binary64(x, 0, 0); }
static inline double pbrt_expm1_64(double x) { return pm_exp_binary64(x, 0, 1); }
static inline double pbrt_exp2_64(double x) { return pm_exp_binary64(x, 1, 0); }

typedef struct {
    double r;
    PbrtDD offset;
    int e;
} PmLogReduction;

// x = 2^e m, m in [1,2). A nine-bit reciprocal c/256 makes m*c/256-1
// exactly representable: it is a multiple of 2^-60 smaller than 2^-7.
static inline PmLogReduction pm_log_reduce(double x) {
    int e = -1023;
    if (x < 0x1p-1022) {
        x *= 0x1p54;
        e -= 54;
    }
    uint64_t u = pm_bits(x);
    e += (int)(u >> 52);
    uint64_t bits = u & 0xfffffffffffffULL;
    double m = pm_double(bits | 0x3ff0000000000000ULL);
    int i = (int)((bits + (1ULL << 44)) >> 45);
    PmLogAnchor a = pm_log_anchor[i];
    PmLogReduction z = {pm_fma(m, a.inv, -1), a.offset, e + (i >= 64)};
    return z;
}

// log(1+r), |r| < 2^-7. Keep the linear term separate so log1p(x)
// never loses a small argument to the rounding of 1+x.
static inline PbrtDD pm_log_small(double r) {
    double p = pm_fma(r, 1.0 / 15, -1.0 / 14);
    p = pm_fma(r, p, 1.0 / 13);
    p = pm_fma(r, p, -1.0 / 12);
    p = pm_fma(r, p, 1.0 / 11);
    p = pm_fma(r, p, -1.0 / 10);
    p = pm_fma(r, p, 1.0 / 9);
    p = pm_fma(r, p, -1.0 / 8);
    PbrtDD t = pm_dd(p, 0);
    for (int i = 4; i >= 0; --i)
        t = pm_add(pm_log_series[i], pm_scale(t, r));
    t = pm_add(pm_dd(-0.5, 0), pm_scale(t, r));
    return pm_exp_add_small(r, pm_mul(pm_prod(r, r), t));
}

static inline PbrtDD pm_log_dd(double x) {
    PmLogReduction z = pm_log_reduce(x);
    PbrtDD base = pm_add(pm_scale(pm_log_ln2, z.e), z.offset);
    return pm_add(base, pm_log_small(z.r));
}

static inline PbrtDD pm_log_with_base(double x, int base) {
    if (x == 0)
        return pm_dd(-pm_inf(), 0);
    if (!(x > 0))
        return pm_dd(pm_nan(), 0);
    if (x == pm_inf() || x == 1)
        return pm_dd(x == 1 ? 0 : x, 0);
    PbrtDD v = pm_log_dd(x);
    if (base == 2)
        return pm_mul(v, pm_log_inv_ln2);
    if (base == 10)
        return pm_mul(v, pm_log_inv_ln10);
    return v;
}

static inline PbrtDD pm_log1p_dd(double x) {
    if (x == -1)
        return pm_dd(-pm_inf(), 0);
    if (!(x > -1))
        return pm_dd(pm_nan(), 0);
    if (x == pm_inf() || x == 0)
        return pm_dd(x, 0);
    if (pm_abs(x) < 0x1p-7)
        return pm_log_small(x);
    PbrtDD u = pm_sum(x, 1);
    PbrtDD v = pm_log_dd(u.hi);
    return pm_fast_sum(v.hi, v.lo + u.lo / u.hi);
}

static inline PbrtDD pm_log_compensated(PmLogReduction z) {
    // Separate the exact square. Errors in the remaining coefficient
    // evaluations are now multiplied by r^3, where |r| < 2^-7.
    double r = z.r;
    double p = pm_fma(r, -1.0 / 10, 1.0 / 9);
    p = pm_fma(r, p, -1.0 / 8);
    p = pm_fma(r, p, 1.0 / 7);
    p = pm_fma(r, p, -1.0 / 6);
    p = pm_fma(r, p, 1.0 / 5);
    p = pm_fma(r, p, -1.0 / 4);
    p = pm_fma(r, p, 1.0 / 3);

    PbrtDD a = pm_prod(z.e, pm_log_ln2.hi);
    PbrtDD b = pm_sum(a.hi, z.offset.hi);
    PbrtDD c = pm_sum(b.hi, r);
    PbrtDD q = pm_prod(-0.5 * r, r);
    PbrtDD d = pm_fast_sum(c.hi, q.hi);
    double l = pm_fma(z.e, pm_log_ln2.lo, a.lo) + (z.offset.lo + b.lo);
    l += c.lo + (q.lo + d.lo);
    return pm_fast_sum(d.hi, pm_fma(r * r * r, p, l));
}

static inline double pm_log_binary64(double x, int base) {
    if (x > 0 && x != 1 && x < pm_inf()) {
        PbrtDD v = pm_log_compensated(pm_log_reduce(x));
        if (base == 2)
            v = pm_mul(v, pm_log_inv_ln2);
        if (base == 10)
            v = pm_mul(v, pm_log_inv_ln10);
        if (!pm_near_midpoint(v, 0x1p-9))
            return v.hi;
    }
    return pm_log_with_base(x, base).hi;
}

static inline double pbrt_log64(double x) { return pm_log_binary64(x, 0); }
static inline double pbrt_log2_64(double x) { return pm_log_binary64(x, 2); }
static inline double pbrt_log10_64(double x) { return pm_log_binary64(x, 10); }
static inline double pbrt_log1p64(double x) {
    if (pm_abs(x) < 0x1p-54)
        return x;
    if (x > -1 && x < pm_inf()) {
        PmLogReduction z = {x, {0, 0}, 0};
        double correction = 0;
        if (pm_abs(x) >= 0x1p-7) {
            PbrtDD u = pm_sum(1, x);
            z = pm_log_reduce(u.hi);
            correction = u.lo / u.hi;
        }
        PbrtDD a = pm_log_compensated(z);
        PbrtDD v = pm_fast_sum(a.hi, a.lo + correction);
        if (!pm_near_midpoint(v, 0x1p-9))
            return v.hi;
    }
    return pm_log1p_dd(x).hi;
}

typedef struct {
    double m;
    int e;
} PmPositiveParts;

static inline PmPositiveParts pm_pow_parts(double x) {
    int e = -1023;
    if (x < 0x1p-1022) {
        x *= 0x1p54;
        e -= 54;
    }
    uint64_t bits = pm_bits(x);
    double m = pm_double((bits & 0xfffffffffffffULL) | 0x3ff0000000000000ULL);
    PmPositiveParts p = {m, e + (int)(bits >> 52)};
    return p;
}

static inline PbrtDD pm_pow_integer(PmPositiveParts x, int n) {
    // Separate the power of two. Even when the answer is subnormal the
    // product and its low bits stay in the normal range until the last step.
    PbrtDD a = pm_dd(x.m, 0), p = pm_dd(1, 0);
    unsigned k = (unsigned)(n < 0 ? -n : n);
    while (k) {
        if (k & 1)
            p = pm_mul(p, a);
        k >>= 1;
        if (k)
            a = pm_mul(a, a);
    }
    if (n < 0)
        p = pm_div(pm_dd(1, 0), p);
    int j = (int)(pm_bits(p.hi) >> 52) - 1023;
    double f = pm_double((uint64_t)(1023 - j) << 52);
    return pm_exp_scale(pm_dd(p.hi * f, p.lo * f), n * x.e + j);
}

static inline PbrtDD pm_pow_positive(double x, double y) {
    if (x == 1 || pm_abs(y) < 0x1p-65)
        return pm_dd(1, 0);
    if (pm_abs(y) >= 0x1p63)
        return pm_dd((x > 1) == (y > 0) ? pm_inf() : 0, 0);
    PmPositiveParts p = pm_pow_parts(x);
    if (p.m == 1)
        return pm_exp_kernel(pm_prod(y, p.e), 0, 1, 0);

    // Preserve exact halfway results instead of perturbing a tie with
    // log/exp. A nontrivial odd significand raised to 64 exceeds 54 bits.
    // For a dyadic exponent, first remove any exact square roots.
    if (pm_abs(y) <= 64 && (int)(32 * y) == 32 * y) {
        double n = y;
        while ((int)n != n) {
            if (p.e % 2 != 0) {
                p.m *= 2;
                p.e -= 1;
            }
            double root = pm_sqrt(p.m);
            if (pm_fma(root, root, -p.m) != 0)
                break;
            p.m = root;
            p.e /= 2;
            n *= 2;
        }
        if ((int)n == n && pm_abs(n) <= 64)
            return pm_pow_integer(p, (int)n);
    }
    // Close to 2^e, a dyadic y with integral e*y can leave the linear
    // term exactly at a midpoint. Keep the quadratic correction by working
    // entirely near one and restoring the exponent only after exp.
    p = pm_pow_parts(x);
    if (p.m > 1.5) {
        p.m *= 0.5;
        ++p.e;
    }
    double n = y * p.e;
    if (pm_abs(p.m - 1) < 0x1p-16 && pm_abs(n) < 1100 && n == (int)n &&
        pm_fma(y, p.e, -n) == 0)
        return pm_exp_dd(pm_scale(pm_log_small(p.m - 1), y), (int)n);
    return pm_exp_dd(pm_scale(pm_log_dd(x), y), 0);
}

static inline PbrtDD pm_pow_dd(double x, double y) {
    if (y == 0 || x == 1)
        return pm_dd(1, 0);
    if (x != x || y != y)
        return pm_dd(pm_nan(), 0);
    if (y == 1)
        return pm_dd(x, 0);
    if (y == 2)
        return pm_dd(x * x, 0);
    if (y == 0.5 && x > 0)
        return pm_dd(pm_sqrt(x), 0);
    double a = pm_abs(x), b = pm_abs(y);
    if (b == pm_inf()) {
        if (a == 1)
            return pm_dd(1, 0);
        return pm_dd((a > 1) == (y > 0) ? pm_inf() : 0, 0);
    }
    int odd = 0;
    if ((pm_bits(x) >> 63) && b < 0x1p53) {
        uint64_t n = (uint64_t)b;
        if (b != (double)n) {
            if (a != 0 && a != pm_inf())
                return pm_dd(pm_nan(), 0);
        } else
            odd = (int)(n & 1);
    }
    if (a == 0 || a == pm_inf()) {
        double m = (a == 0) == (y > 0) ? 0 : pm_inf();
        return pm_dd(odd ? -m : m, 0);
    }
    PbrtDD v = pm_pow_positive(a, y);
    return odd ? pm_neg(v) : v;
}

static inline double pbrt_pow64(double x, double y) {
    if (x > 0 && x != 1 && x < pm_inf() && pm_abs(y) <= 4096) {
        if (y == 0)
            return 1;
        if (y == 1)
            return x;
        if (y == 2)
            return x * x;
        if (y == 0.5)
            return pm_sqrt(x);
        if (y == -1)
            return 1 / x;
        PbrtDD t = pm_scale(pm_log_compensated(pm_log_reduce(x)), y);
        if (pm_abs(t.hi) < 700) {
            PbrtDD v = pm_exp_compensated(pm_exp_reduce(t, 0), 0);
            // Error in log is amplified in proportion to the exponent.
            double guard = 0x1p-10 + pm_abs(y) * 0x1p-17;
            if (!pm_near_midpoint(v, guard))
                return v.hi;
        }
    }
    return pm_pow_dd(x, y).hi;
}

static inline PbrtDD pm_cbrt_dd(double x) {
    if (x == 0 || !(pm_abs(x) < pm_inf()))
        return pm_dd(x, 0);
    PmPositiveParts p = pm_pow_parts(pm_abs(x));
    int e = (p.e >= 0 ? p.e : p.e - 2) / 3;
    double m = p.m * (1 << (p.e - 3 * e));

    // Chord on [1,8], then three cubic iterations. Evaluate the final
    // Newton residual with both parts of y^2 to avoid cancellation.
    double y = 1 + (m - 1) / 7;
    for (int i = 0; i < 3; ++i) {
        double t = y * y * y;
        y += y * (m - t) / (2 * t + m);
    }
    PbrtDD sq = pm_prod(y, y);
    double r = pm_fma(-y, sq.hi, m) - y * sq.lo;
    PbrtDD v = pm_exp_scale(pm_fast_sum(y, r / (3 * sq.hi)), e);
    return x < 0 ? pm_neg(v) : v;
}
static inline double pbrt_cbrt64(double x) { return pm_cbrt_dd(x).hi; }
static inline float pbrt_cbrt32(float x) { return pm_float(pm_cbrt_dd(x)); }

// The short binary32 paths evaluate their polynomials in binary64. Check
// a window on both sides of each float midpoint and use the full pair
// there. Translating subnormals by 2^-126 restores a uniform bit layout.
static inline int pm_log_midpoint32(double v) {
    double a = pm_abs(v);
    if (a < 0x1p-126)
        a += 0x1p-126;
    return (((uint32_t)pm_bits(a) - 0x10000000U + 16384U) & 0x1fffffffU) <= 32768U;
}

static inline double pm_exp_short(double x, int base2, int minus_one) {
    if (x > 160)
        return pm_inf();
    if (x < -160)
        return minus_one ? -1 : 0;
    double k = pm_nearest(x * (base2 ? 128 : pm_log_inv_ln2.hi * 128));
    double r = base2 ? (x - k / 128) * pm_log_ln2.hi
                     : pm_fma(-k, pm_log_ln2.hi / 128, x) - k * (pm_log_ln2.lo / 128);
    double p = pm_fma(r, 1.0 / 120, 1.0 / 24);
    p = pm_fma(r, p, 1.0 / 6);
    p = pm_fma(r, p, 0.5);
    double tail = pm_fma(r * r, p, r);
    int i = (int)((unsigned)(int)k & 127);
    int e = ((int)k - i) / 128;
    double a = pm_double((uint64_t)(e + 1023) << 52) * pm_exp_anchor[i].hi;
    return pm_fma(a, tail, minus_one ? a - 1 : a);
}

static inline float pm_exp_binary32(float x, int base2, int minus_one) {
    if (x != x)
        return x;
    if (pm_abs(x) < 0x1p-25)
        return minus_one ? x : 1.0f;
    double y = pm_exp_short(x, base2, minus_one);
    if (pm_log_midpoint32(y))
        return pm_float(pm_exp_kernel(pm_dd(x, 0), 0, base2, minus_one));
    return (float)y;
}

static inline float pbrt_exp32(float x) { return pm_exp_binary32(x, 0, 0); }
static inline float pbrt_expm1_32(float x) { return pm_exp_binary32(x, 0, 1); }
static inline float pbrt_exp2_32(float x) { return pm_exp_binary32(x, 1, 0); }

static inline double pm_log_short(double x) {
    PmLogReduction z = pm_log_reduce(x);
    double r = z.r;
    double p = pm_fma(r, 1.0 / 7, -1.0 / 6);
    p = pm_fma(r, p, 1.0 / 5);
    p = pm_fma(r, p, -1.0 / 4);
    p = pm_fma(r, p, 1.0 / 3);
    p = pm_fma(r, p, -0.5);
    double base = pm_fma(z.e, pm_log_ln2.hi, z.offset.hi);
    return base + pm_fma(r * r, p, r);
}

static inline float pm_log_binary32(float x, int base) {
    if (!(x > 0 && x < pm_inf()))
        return (float)pm_log_with_base(x, base).hi;
    double v = pm_log_short(x);
    if (base == 2)
        v *= pm_log_inv_ln2.hi;
    if (base == 10)
        v *= pm_log_inv_ln10.hi;
    if (pm_log_midpoint32(v))
        return pm_float(pm_log_with_base(x, base));
    return (float)v;
}

static inline float pbrt_log32(float x) { return pm_log_binary32(x, 0); }
static inline float pbrt_log2_32(float x) { return pm_log_binary32(x, 2); }
static inline float pbrt_log10_32(float x) { return pm_log_binary32(x, 10); }
static inline float pbrt_log1p32(float x) {
    if (pm_abs(x) < 0x1p-25)
        return x;
    if (x > -1 && x < pm_inf()) {
        double v = pm_log_short(1.0 + x);
        if (!pm_log_midpoint32(v))
            return (float)v;
    }
    return pm_float(pm_log1p_dd(x));
}

static inline float pbrt_pow32(float x, float y) {
    if (x > 0 && x < pm_inf() && pm_abs(y) < pm_inf()) {
        if (x == 1 || y == 0)
            return 1;
        if (y == 1)
            return x;
        if (y == 2)
            return x * x;
        if (y == 0.5f)
            return (float)pm_sqrt(x);
        double z = pm_exp_short(pm_log_short(x) * y, 0, 0);
        if (!pm_log_midpoint32(z))
            return (float)z;
    }
    return pm_float(pm_pow_dd(x, y));
}

#endif
