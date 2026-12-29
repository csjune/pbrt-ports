// SPDX-License-Identifier: Apache-2.0
// Binary32 and binary64 trigonometry for the CPU renderer.
#ifndef PBRT_PORTABLE_MATH_TRIG_H
#define PBRT_PORTABLE_MATH_TRIG_H

#include "base.h"
#include "trig_tables.inc"

typedef struct {
    PbrtDD s, c;
} PmPhase;

static inline uint32_t pm_trig_word(const uint32_t *words, int bit) {
    int i = bit >> 5;
    uint64_t pair = words[i] | ((uint64_t)words[i + 1] << 32);
    return (uint32_t)(pair >> (bit & 31));
}

// Payne-Hanek reduction for large positive x and near multiples of pi/2.
// Multiply the 53-bit significand by floor(2^1280 * 2/pi). The quadrant
// and 192 fractional bits are well inside the product even at DBL_MAX.
static PbrtDD pm_reduce_large(double x, int *q) {
    uint64_t u = pm_bits(x);
    int exp = (int)(u >> 52) - 1023;
    uint64_t m = (u & 0xfffffffffffffULL) | (1ULL << 52);
    uint32_t words[43] = {0};
    for (int j = 0; j < 2; ++j) {
        uint64_t carry = 0, limb = (uint32_t)(m >> (32 * j));
        for (int i = 0; i < 40; ++i) {
            uint64_t t = limb * pm_two_over_pi[i] + words[i + j] + carry;
            words[i + j] = (uint32_t)t;
            carry = t >> 32;
        }
        words[40 + j] = (uint32_t)carry;
    }
    int point = 1280 + 52 - exp;
    int up = (int)(pm_trig_word(words, point - 32) >> 31);
    *q = (int)((pm_trig_word(words, point) + up) & 3);
    // Complement before conversion to avoid losing the leading digits
    // when the fraction is just below one.
    PbrtDD r = pm_dd(0, 0);
    for (int i = 6; i > 0; --i) {
        uint32_t z = pm_trig_word(words, point - 32 * i);
        r = pm_add(r, pm_dd(up ? ~z : z, 0));
        r = pm_dd(r.hi * 0x1p-32, r.lo * 0x1p-32);
    }
    return pm_mul(up ? pm_neg(r) : r, pm_half_pi);
}

static inline PbrtDD pm_reduce_phase(double x, int *q) {
    if (x <= 0x1.921fb54442d18p-1) {
        *q = 0;
        return pm_dd(x, 0);
    }
    if (x >= 0x1p18)
        return pm_reduce_large(x, q);
    // The first two products are exact, including the first subtraction.
    double k = pm_nearest(x * 0x1.45f306dc9c883p-1);
    *q = (int)k & 3;
    PbrtDD r = pm_sum(x - k * pm_split_pi[0], -k * pm_split_pi[1]);
    if (pm_abs(r.hi) < 0x1p-15)
        return pm_reduce_large(x, q);
    return pm_fast_sum(r.hi, r.lo - k * pm_split_pi[2]);
}

static inline PmPhase pm_rotate(PmPhase p, int q) {
    if (q & 1) {
        PbrtDD t = p.s;
        p.s = p.c;
        p.c = pm_neg(t);
    }
    if (q & 2) {
        p.s = pm_neg(p.s);
        p.c = pm_neg(p.c);
    }
    return p;
}

// For the reduced argument a, rotate the nearest tabulated phase by h.
// |h| <= 1/256; the tails start at h^3 and h^2, respectively.
static inline PmPhase pm_phase64(PbrtDD a, int q) {
    int k = (int)pm_nearest(a.hi * 128);
    const PbrtDD *t = pm_phases[k < 0 ? -k : k];
    PbrtDD s = k < 0 ? pm_neg(t[0]) : t[0], c = t[1];
    double h = a.hi - k * 0x1p-7, z = h * h;
    double ds = pm_sin_coeff[3].hi, dc = pm_cos_coeff[3].hi;
    for (int i = 2; i >= 0; --i) {
        ds = pm_sin_coeff[i].hi + z * ds;
        dc = pm_cos_coeff[i].hi + z * dc;
    }
    ds = (h * z) * ds + (a.lo - (0.5 * z) * a.lo);
    dc = z * dc - a.lo * h;

    PbrtDD u = pm_prod(c.hi, h), v = pm_prod(-s.hi, h);
    PbrtDD sn = pm_sum(s.hi, u.hi), cs = pm_sum(c.hi, v.hi);
    double se = (s.lo + u.lo) + (c.lo * h + (c.hi * ds + s.hi * dc));
    double ce = (c.lo + v.lo) + (-s.lo * h + (c.hi * dc - s.hi * ds));
    PmPhase result = {pm_fast_sum(sn.hi, sn.lo + se), pm_fast_sum(cs.hi, cs.lo + ce)};
    return pm_rotate(result, q);
}

// Reevaluate near a rounding boundary, including the series tails and
// the angle addition in extended precision.
static PmPhase pm_phase_precise(double x) {
    int q = 0;
    PbrtDD a = x <= 0x1.921fb54442d18p-1 ? pm_dd(x, 0) : pm_reduce_large(x, &q);
    int k = (int)pm_nearest(a.hi * 128);
    const PbrtDD *t = pm_phases[k < 0 ? -k : k];
    PbrtDD s = k < 0 ? pm_neg(t[0]) : t[0], c = t[1];
    PbrtDD h = pm_sum(a.hi - k * 0x1p-7, a.lo), z = pm_mul(h, h);
    PbrtDD ds = pm_sin_coeff[5], dc = pm_cos_coeff[5];
    for (int i = 4; i >= 0; --i) {
        ds = pm_add(pm_sin_coeff[i], pm_mul(ds, z));
        dc = pm_add(pm_cos_coeff[i], pm_mul(dc, z));
    }
    ds = pm_add(h, pm_mul(h, pm_mul(z, ds)));
    dc = pm_mul(z, dc);
    PmPhase result = {
        pm_add(s, pm_add(pm_mul(c, ds), pm_mul(s, dc))),
        pm_add(c, pm_add(pm_mul(s, pm_neg(ds)), pm_mul(c, dc)))};
    return pm_rotate(result, q);
}

static inline double pm_trig64(double x, int which) {
    double ax = pm_abs(x);
    if (!(ax < pm_inf()))
        return pm_nan();
    if (ax < 0x1p-27)
        return which == 1 ? 1 : x;
    int q;
    PbrtDD a = pm_reduce_phase(ax, &q);
    PmPhase p = pm_phase64(a, q);
    PbrtDD y = which == 0 ? p.s : (which == 1 ? p.c : pm_div(p.s, p.c));
    // Revisit the last 1/512 ULP on either side of a rounding boundary.
    if (pm_near_midpoint(y, 0x1p-9)) {
        p = pm_phase_precise(ax);
        y = which == 0 ? p.s : (which == 1 ? p.c : pm_div(p.s, p.c));
    }
    return which != 1 && x < 0 ? -y.hi : y.hi;
}

static inline double pbrt_sin64(double x) { return pm_trig64(x, 0); }
static inline double pbrt_cos64(double x) { return pm_trig64(x, 1); }
static inline double pbrt_tan64(double x) { return pm_trig64(x, 2); }

static inline float pm_trig32(float x, int which) {
    double ax = pm_abs(x);
    if (!(ax < pm_inf()))
        return (float)pm_nan();
    if (ax < 0x1p-13)
        return which == 1 ? 1 : x;
    int q;
    double r;
    if (ax < 0x1p18) {
        double k = pm_nearest(ax * 0x1.45f306dc9c883p-1);
        q = (int)k & 3;
        r = pm_fma(-k, pm_half_pi.hi, ax);
        r = pm_fma(-k, pm_half_pi.lo, r);
    } else
        r = pm_reduce_large(ax, &q).hi;

    int i = (int)pm_nearest(r * 128);
    const PbrtDD *t = pm_phases[i < 0 ? -i : i];
    double h = r - i * 0x1p-7, z = h * h;
    double ds = h + (h * z) * (pm_sin_coeff[0].hi + z * pm_sin_coeff[1].hi);
    double dc = z * (pm_cos_coeff[0].hi + z * (pm_cos_coeff[1].hi + z * pm_cos_coeff[2].hi));
    double s = i < 0 ? -t[0].hi : t[0].hi, c = t[1].hi;
    double sn = s + (c * ds + s * dc), cs = c + (c * dc - s * ds);
    double sy = (q & 1) ? cs : sn, cy = (q & 1) ? -sn : cs;
    if (q & 2) {
        sy = -sy;
        cy = -cy;
    }
    double y = which == 0 ? sy : (which == 1 ? cy : sy / cy);
    // A binary32 midpoint has the low 29 significand bits 100...0.
    // Recompute a conservative window near it before narrowing.
    uint32_t bits = (uint32_t)pm_bits(y) & 0x1fffffff;
    float f;
    if (bits - (0x10000000u - 128) <= 256) {
        PmPhase p = pm_phase_precise(ax);
        f = pm_float(which == 0 ? p.s : (which == 1 ? p.c : pm_div(p.s, p.c)));
    } else
        f = (float)y;
    return which != 1 && x < 0 ? -f : f;
}

static inline float pbrt_sin32(float x) { return pm_trig32(x, 0); }
static inline float pbrt_cos32(float x) { return pm_trig32(x, 1); }
static inline float pbrt_tan32(float x) { return pm_trig32(x, 2); }

#endif
