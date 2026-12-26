// Shared by the freestanding C runtimes of c and cpp, only for Float=double.
// The caller handles exceptional arguments and large-angle reduction.
#pragma once
#include "angles64.h"
#include "log64.h"

// Rotate a tabulated phase by a residual with |h| <= 1/256. Retain the
// low part of the reduction separately in sin, especially near the axis.
static void reduced_phase(double a, double b, double *sn, double *cs) {
    double u = c_fabs(a), e = a < 0 ? -b : b;
    int k = (int)c_rint(u * 128.);
    const double *r = phases[k];
    double h = u - k * 0x1p-7, z = h * h;
    double sv;
    if (u < 0.126) {
        double v = u * u;
        double p = sin_tail[4];
        for (int i = 3; i >= 0; i--)
            p = c_fma(p, v, sin_tail[i]);
        sv = u + c_fma(v, c_fma(u, p, -0.5 * e), e);
    } else {
        double st = h + c_fma(h * z, c_fma(z, c_fma(z, -1. / 5040, 1. / 120), -1. / 6), e);
        double ct = c_fma(z, c_fma(z, c_fma(z, 1. / 720, -1. / 24), 0.5), h * e);
        double f = c_fma(-r[0], ct, c_fma(st, r[3], r[1]));
        sv = r[0] + c_fma(st, r[2], f);
    }
    *sn = c_copysign(sv, a);
    h += e;
    z = h * h;
    double st = c_fma(h * z, c_fma(z, c_fma(z, -1. / 5040, 1. / 120), -1. / 6), h);
    double ct = z * c_fma(z, c_fma(z, 1. / 720, -1. / 24), 0.5);
    double f = c_fma(-r[2], ct, c_fma(-st, r[1], r[3]));
    *cs = r[2] + c_fma(-st, r[0], f);
}
static void sample_phase(double x, double *s, double *c) {
    double u = c_fabs(x), v, w;
    if (u < 0x1.b6p-1) {
        reduced_phase(x, 0, s, c);
        return;
    }
    if (u < 0x1.368fdp1) {
        double a = 0x1.921fb54442d18p0 - u, b = 0x1.1a62633145c07p-54;
        double h = a + b;
        reduced_phase(h, (a - h) + b, c, &v);
        *s = c_copysign(v, x);
        return;
    }
    int q = reduce_pi2(x, &v, &w);
    double a, b;
    reduced_phase(v, w, &a, &b);
    *s = (q & 2) ? -((q & 1) ? b : a) : ((q & 1) ? b : a);
    *c = ((q + 1) & 2) ? -((q & 1) ? a : b) : ((q & 1) ? a : b);
}

// Half-chord arcsine. Above 31/32 switch to a half-angle square root and
// carry its residual through the subtraction from pi/2.
static double asin_correction(double u) {
    double p = asin_tail[5];
    for (int i = 4; i >= 0; --i)
        p = c_fma(p, u, asin_tail[i]);
    return p;
}
static double chord_asin(double x) {
    double u = c_fabs(x), v;
    if (u < 0.125) {
        double z = u * u;
        v = c_fma(z * u, asin_correction(z), u);
    } else if (u < 0.96875) {
        int n = (int)(u * 256);
        const double *r = chords[n - 32];
        double d = u - (n + 0.5) * 0x1p-8, p = r[11];
        for (int i = 10; i >= 3; --i)
            p = c_fma(p, d, r[i]);
        v = r[0] + c_fma(d, r[2], c_fma(d * d, p, r[1]));
    } else {
        double z = (1 - u) * .5, h = c_sqrt(z);
        double w = c_fma(-h, h, z) / (h + h);
        double s = 0x1.921fb54442d18p0 - 2 * h;
        double t = (0x1.921fb54442d18p0 - s) - 2 * h;
        double m = c_fma(h * z, asin_correction(z), w);
        v = s + ((t + 0x1.1a62633145c07p-54) - 2 * m);
    }
    return c_copysign(v, x);
}

// Adapted from Arm optimized-routines v23.01 (MIT, Arm-LICENSE.txt).
// Copyright (c) 2018-2019, Arm Limited. For positive normal inputs only.
static double normal_log(double x) {
    // Near one the leading log term is small; split t before subtracting t^2/2.
    if (x >= 0.9375 && x < 0x1.109p0) {
        double t = x - 1, r = t * t, q = r * t;
        const double *a = log_near_one;
        double p = c_fma(q, a[10], c_fma(r, a[9], c_fma(t, a[8], a[7])));
        double v = c_fma(q, p, c_fma(r, a[6], c_fma(t, a[5], a[4])));
        double y = c_fma(q, v, c_fma(r, a[3], c_fma(t, a[2], a[1])));
        double u = 0x1p27 * t, h = t + u - u, l = t - h;
        double d = -.5 * h * h, big = t + d, small = t - big + d;
        return big + c_fma(q, y, c_fma(-.5 * l, h + t, small));
    }
    // x = m * 2^k, m in [11/16, 11/8). Index by the next seven bits.
    u64 diff = f64_to_u64(x) - 0x3fe6000000000000ull;
    int k = (int)((i64)diff >> 52);
    const double *row = log_centers[(diff >> 45) & 127];
    double m = u64_to_f64(f64_to_u64(x) - (diff & 0xfff0000000000000ull));
    double r = c_fma(m, row[0], -1), s = r * r;
    double v = c_fma(k, 0x1.62e42fefa3800p-1, row[1]);
    double y = v + r, z = c_fma(k, 0x1.ef35793c76730p-45, v - y + r);
    double p = c_fma(r, log_poly[4], log_poly[3]);
    double q = c_fma(s, p, c_fma(r, log_poly[2], log_poly[1]));
    return y + c_fma(s, c_fma(r, q, log_poly[0]), z);
}
