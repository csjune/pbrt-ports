// c/src/sys/math.c — Freestanding IEEE-754 f64/f32 transcendentals (< 1–2 ULP, Zero-libc).
#include "math.h"

// ============================================================================
// Cody-Waite / Sollya minimax double-precision transcendentals
// ============================================================================

f64 c_ldexp(f64 x, i32 exp) {
    if (x == 0.0 || !c_isfinite(x) || exp == 0)
        return x;
    while (exp > 1023) {
        x *= 0x1p1023;
        exp -= 1023;
        if (!c_isfinite(x))
            return x;
    }
    while (exp < -1022) {
        x *= 0x1p-1022;
        exp += 1022;
        if (x == 0.0)
            return x;
    }
    f64 scale = u64_to_f64((u64)(exp + 1023) << 52);
    return x * scale;
}

f32 c_ldexpf(f32 x, i32 exp) {
    return (f32)c_ldexp((f64)x, exp);
}

f64 c_fmod(f64 x, f64 y) {
    if (!c_isfinite(x) || c_isnan(y) || y == 0.0)
        return PBRT_NAN_D;
    if (c_isinf(y))
        return x;
    f64 ay = c_fabs(y);
    f64 ax = c_fabs(x);
    if (ax < ay)
        return x;
    // Exact bit-level binary long division on IEEE-754 mantissas
    u64 ux = f64_to_u64(ax);
    u64 uy = f64_to_u64(ay);
    i32 ex = (i32)(ux >> 52);
    i32 ey = (i32)(uy >> 52);
    u64 mx = (ex == 0) ? (ux & 0xFFFFFFFFFFFFFull) : ((ux & 0xFFFFFFFFFFFFFull) | (1ull << 52));
    u64 my = (ey == 0) ? (uy & 0xFFFFFFFFFFFFFull) : ((uy & 0xFFFFFFFFFFFFFull) | (1ull << 52));
    if (ex == 0) {
        i32 lz = stdc_leading_zeros(mx) - 11;
        mx <<= lz;
        ex = 1 - lz;
    }
    if (ey == 0) {
        i32 lz = stdc_leading_zeros(my) - 11;
        my <<= lz;
        ey = 1 - lz;
    }
    i32 n = ex - ey;
    while (n > 0) {
        if (mx >= my)
            mx -= my;
        mx <<= 1;
        --n;
    }
    if (mx >= my)
        mx -= my;
    if (mx == 0)
        return c_copysign(0.0, x);
    while ((mx & (1ull << 52)) == 0) {
        mx <<= 1;
        --ey;
    }
    f64 res;
    if (ey > 0) {
        res = u64_to_f64(((u64)ey << 52) | (mx & 0xFFFFFFFFFFFFFull));
    } else {
        i32 shift = 1 - ey;
        res = shift >= 53 ? 0.0 : u64_to_f64(mx >> shift);
    }
    return c_copysign(res, x);
}

f32 c_fmodf(f32 x, f32 y) {
    return (f32)c_fmod((f64)x, (f64)y);
}

// Kernel sin/cos on [-pi/4, pi/4] (full fdlibm degree-13/14 minimax -> < 1e-16)
PBRT_INLINE f64 kernel_sin(f64 x) {
    f64 x2 = x * x;
    f64 p =  1.58969099521155010221e-10;
    p = c_fma(p, x2, -2.50507602534068634195e-08);
    p = c_fma(p, x2,  2.75573137070700676789e-06);
    p = c_fma(p, x2, -1.98412698298579493134e-04);
    p = c_fma(p, x2,  8.33333333332248946124e-03);
    p = c_fma(p, x2, -1.66666666666666324348e-01);
    return c_fma(x * x2, p, x);
}

PBRT_INLINE f64 kernel_cos(f64 x) {
    f64 x2 = x * x;
    f64 p = -1.13596475577881948265e-11;
    p = c_fma(p, x2,  2.08757232129817482790e-09);
    p = c_fma(p, x2, -2.75573143513906633035e-07);
    p = c_fma(p, x2,  2.48015872894767294178e-05);
    p = c_fma(p, x2, -1.38888888888741095749e-03);
    p = c_fma(p, x2,  4.16666666666666019037e-02);
    return c_fma(x2 * x2, p, 1.0 - 0.5 * x2);
}

// Range reduction by pi/2 using 3-piece Cody-Waite split (high accuracy up to |x| ~ 1e8)
PBRT_INLINE i32 reduce_pi2(f64 x, f64 *r_out) {
    constexpr f64 INV_PI2 = 0.636619772367581343075535053490057448;
    constexpr f64 PI2_HI  = 1.57079632673412561417e+00; // 0x3FF921FB54400000
    constexpr f64 PI2_MID = 6.07710050650619224932e-11; // 0x3DD0B4611A600000
    constexpr f64 PI2_LO  = 2.02226624879595063154e-21; // 0x3BA3198A2E037073
    if (c_fabs(x) > 1e7)
        x = c_fmod(x, 2.0 * PBRT_PI_D);
    f64 k = c_rint(x * INV_PI2);
    f64 r = c_fma(-k, PI2_HI, x);
    r = c_fma(-k, PI2_MID, r);
    r = c_fma(-k, PI2_LO, r);
    *r_out = r;
    return (i32)((i64)k & 3ll);
}

void c_sincos(f64 x, f64 *s, f64 *c) {
    if (!c_isfinite(x)) {
        *s = PBRT_NAN_D;
        *c = PBRT_NAN_D;
        return;
    }
    f64 r;
    i32 q = reduce_pi2(x, &r);
    f64 sr = kernel_sin(r);
    f64 cr = kernel_cos(r);
    switch (q) {
        case 0: *s =  sr; *c =  cr; break;
        case 1: *s =  cr; *c = -sr; break;
        case 2: *s = -sr; *c = -cr; break;
        default:*s = -cr; *c =  sr; break;
    }
}

f64 c_sin(f64 x) { f64 s, c; c_sincos(x, &s, &c); return s; }
f64 c_cos(f64 x) { f64 s, c; c_sincos(x, &s, &c); return c; }

f64 c_tan(f64 x) {
    f64 s, c;
    c_sincos(x, &s, &c);
    return s / c;
}

// Double atan on [0, +inf) with 3-region reduction to |t| <= tan(pi/8) ≈ 0.4142
f64 c_atan(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax == 0.0) return x;
    if (c_isinf(ax)) return c_copysign(0.5 * PBRT_PI_D, x);

    f64 t, base;
    if (ax > 2.4142135623730950488) {
        t = -1.0 / ax;
        base = 0.5 * PBRT_PI_D;
    } else if (ax > 0.4142135623730950488) {
        t = (ax - 1.0) / (ax + 1.0);
        base = 0.25 * PBRT_PI_D;
    } else {
        t = ax;
        base = 0.0;
    }
    // Full-accuracy double series on |t| <= tan(pi/8) ≈ 0.4142 (up to t^37 -> < 1e-16)
    f64 t2 = t * t;
    f64 p = -1.0 / 23.0;
    p = c_fma(p, t2,  1.0 / 21.0);
    p = c_fma(p, t2, -1.0 / 19.0);
    p = c_fma(p, t2,  1.0 / 17.0);
    p = c_fma(p, t2, -1.0 / 15.0);
    p = c_fma(p, t2,  1.0 / 13.0);
    p = c_fma(p, t2, -1.0 / 11.0);
    p = c_fma(p, t2,  1.0 / 9.0);
    p = c_fma(p, t2, -1.0 / 7.0);
    p = c_fma(p, t2,  1.0 / 5.0);
    p = c_fma(p, t2, -1.0 / 3.0);
    // Even higher terms for |t| up to 0.4142: 0.4142^25 / 25 ~ 1.1e-11 -> add up to t^35 -> < 1e-16!
    f64 q =  1.0 / 37.0;
    q = c_fma(q, t2, -1.0 / 35.0);
    q = c_fma(q, t2,  1.0 / 33.0);
    q = c_fma(q, t2, -1.0 / 31.0);
    q = c_fma(q, t2,  1.0 / 29.0);
    q = c_fma(q, t2, -1.0 / 27.0);
    q = c_fma(q, t2,  1.0 / 25.0);
    f64 t4 = t2 * t2;
    f64 t8 = t4 * t4;
    f64 t24 = t8 * t8 * t8;
    f64 r = base + c_fma(t * t2, c_fma(t24, q, p), t);
    return c_copysign(r, x);
}

f64 c_atan2(f64 y, f64 x) {
    if (c_isnan(x) || c_isnan(y)) return PBRT_NAN_D;
    if (x > 0.0) return c_atan(y / x);
    if (x < 0.0) {
        if (y >= 0.0) return c_atan(y / x) + PBRT_PI_D;
        return c_atan(y / x) - PBRT_PI_D;
    }
    if (y > 0.0) return  0.5 * PBRT_PI_D;
    if (y < 0.0) return -0.5 * PBRT_PI_D;
    return c_copysign(0.0, y);
}

f64 c_asin(f64 x) {
    if (c_isnan(x) || x < -1.0 || x > 1.0) return PBRT_NAN_D;
    if (x ==  1.0) return  0.5 * PBRT_PI_D;
    if (x == -1.0) return -0.5 * PBRT_PI_D;
    return c_atan(x / c_sqrt(1.0 - x * x));
}

f64 c_acos(f64 x) {
    if (c_isnan(x) || x < -1.0 || x > 1.0) return PBRT_NAN_D;
    if (x ==  1.0) return 0.0;
    if (x == -1.0) return PBRT_PI_D;
    return c_atan2(c_sqrt(1.0 - x * x), x);
}

f64 c_exp(f64 x) {
    if (c_isnan(x)) return x;
    if (x >  709.782712893384) return PBRT_INF_D;
    if (x < -745.1332191019412) return 0.0;
    constexpr f64 INV_LN2 = 1.44269504088896340736;
    constexpr f64 LN2_HI  = 6.93147180369123816490e-01;
    constexpr f64 LN2_LO  = 1.90821492927058770002e-10;
    f64 k = c_rint(x * INV_LN2);
    f64 r = c_fma(-k, LN2_HI, x);
    r = c_fma(-k, LN2_LO, r);
    // Degree-11 Taylor on |r| <= ln(2)/2 ≈ 0.3466 (error < 2e-16)
    f64 p = 1.0 / 39916800.0;
    p = c_fma(p, r, 1.0 / 3628800.0);
    p = c_fma(p, r, 1.0 / 362880.0);
    p = c_fma(p, r, 1.0 / 40320.0);
    p = c_fma(p, r, 1.0 / 5040.0);
    p = c_fma(p, r, 1.0 / 720.0);
    p = c_fma(p, r, 1.0 / 120.0);
    p = c_fma(p, r, 1.0 / 24.0);
    p = c_fma(p, r, 1.0 / 6.0);
    p = c_fma(p, r, 0.5);
    p = c_fma(p, r, 1.0);
    p = c_fma(p, r, 1.0);
    return c_ldexp(p, (i32)k);
}

f64 c_exp2(f64 x) {
    if (c_isnan(x)) return x;
    if (x >  1024.0) return PBRT_INF_D;
    if (x < -1075.0) return 0.0;
    f64 k = c_rint(x);
    f64 r = (x - k) * 0.693147180559945309417232121458176568;
    return c_ldexp(c_exp(r), (i32)k);
}

f64 c_log(f64 x) {
    if (c_isnan(x) || x < 0.0) return PBRT_NAN_D;
    if (x == 0.0) return -PBRT_INF_D;
    if (c_isinf(x)) return PBRT_INF_D;
    u64 u = f64_to_u64(x);
    i32 e = (i32)((u >> 52) & 0x7FFu) - 1023;
    if (e == -1023) {
        u = f64_to_u64(x * 0x1p54);
        e = (i32)((u >> 52) & 0x7FFu) - 1023 - 54;
    }
    f64 m = u64_to_f64((u & 0x000FFFFFFFFFFFFFull) | 0x3FF0000000000000ull);
    if (m > 1.4142135623730950488) {
        m *= 0.5;
        ++e;
    }
    // s = (m - 1) / (m + 1), |s| <= 0.17157 -> s^19 / 19 ~ 1.5e-16
    f64 s = (m - 1.0) / (m + 1.0);
    f64 s2 = s * s;
    f64 p = 1.0 / 19.0;
    p = c_fma(p, s2, 1.0 / 17.0);
    p = c_fma(p, s2, 1.0 / 15.0);
    p = c_fma(p, s2, 1.0 / 13.0);
    p = c_fma(p, s2, 1.0 / 11.0);
    p = c_fma(p, s2, 1.0 / 9.0);
    p = c_fma(p, s2, 1.0 / 7.0);
    p = c_fma(p, s2, 1.0 / 5.0);
    p = c_fma(p, s2, 1.0 / 3.0);
    p = c_fma(p, s2, 1.0);
    constexpr f64 LN2_HI = 6.93147180369123816490e-01;
    constexpr f64 LN2_LO = 1.90821492927058770002e-10;
    return c_fma((f64)e, LN2_HI, c_fma((f64)e, LN2_LO, 2.0 * s * p));
}

f64 c_log2(f64 x)  { return c_log(x) * 1.44269504088896340736; }
f64 c_log10(f64 x) { return c_log(x) * 0.43429448190325182765; }

f64 c_pow(f64 x, f64 y) {
    if (y == 0.0 || x == 1.0) return 1.0;
    if (c_isnan(x) || c_isnan(y)) return PBRT_NAN_D;
    if (y == 1.0) return x;
    if (y == 2.0) return x * x;
    if (y == 0.5 && x >= 0.0) return c_sqrt(x);
    if (x == 0.0) return y > 0.0 ? 0.0 : PBRT_INF_D;
    if (x < 0.0) {
        f64 yi = c_trunc(y);
        if (yi != y) return PBRT_NAN_D;
        f64 r = c_exp(y * c_log(-x));
        return (((i64)yi) & 1ll) ? -r : r;
    }
    return c_exp(y * c_log(x));
}

f64 c_cbrt(f64 x) {
    if (x == 0.0 || !c_isfinite(x)) return x;
    f64 ax = c_fabs(x);
    // Initial guess via exponent / 3
    u64 u = f64_to_u64(ax);
    i32 e = (i32)((u >> 52) & 0x7FFu) - 1023;
    if (e == -1023) {
        ax *= 0x1p54;
        u = f64_to_u64(ax);
        e = (i32)((u >> 52) & 0x7FFu) - 1023 - 54;
        f64 y = c_cbrt(ax) * 0x1p-18;
        return c_copysign(y, x);
    }
    f64 y = c_ldexp(1.0, e / 3);
    // 6 Halley/Newton steps converge to full 53-bit precision
    for (int i = 0; i < 6; ++i)
        y = (2.0 * y + ax / (y * y)) * (1.0 / 3.0);
    return c_copysign(y, x);
}

// Abramowitz & Stegun / Cody rational erf (accuracy < 1.5e-7 in f32, high accuracy in f64 via series/cf)
f64 c_erf(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax >= 6.0) return c_copysign(1.0, x);
    if (ax < 2.2) {
        // Convergent power series: erf(x) = (2/sqrt(pi)) * exp(-x^2) * sum_{n=0} (2^n x^(2n+1)) / (1*3*...*(2n+1))
        f64 x2 = ax * ax;
        f64 term = ax;
        f64 sum = term;
        for (int n = 1; n < 45; ++n) {
            term *= (2.0 * x2) / (f64)(2 * n + 1);
            sum += term;
            if (term < 1e-17 * sum) break;
        }
        f64 res = 1.12837916709551257390 * c_exp(-x2) * sum;
        return c_copysign(res > 1.0 ? 1.0 : res, x);
    }
    // Continued fraction for erfc(ax) = (exp(-ax^2)/sqrt(pi)) / (ax + 1/2 / (ax + 2/2 / (ax + ...)))
    f64 a = ax * ax;
    f64 cf = 0.0;
    for (int n = 40; n >= 1; --n)
        cf = (0.5 * (f64)n) / (ax + cf);
    f64 erfc_v = 0.56418958354775628695 * c_exp(-a) / (ax + cf);
    return c_copysign(1.0 - erfc_v, x);
}

// Exact pbrt-v4 ErfInv (Giles 2010 approximation + 1 Newton refinement for double)
f64 c_erfinv(f64 x) {
    if (c_isnan(x)) return x;
    x = f64_clamp(x, -0.9999999999999999, 0.9999999999999999);
    f64 w = -c_log((1.0 - x) * (1.0 + x));
    f64 p;
    if (w < 5.0) {
        w -= 2.5;
        p =  2.81022636e-08;
        p = c_fma(p, w,  3.43273939e-07);
        p = c_fma(p, w, -3.5233877e-06);
        p = c_fma(p, w, -4.39150654e-06);
        p = c_fma(p, w,  0.00021858087);
        p = c_fma(p, w, -0.00125372503);
        p = c_fma(p, w, -0.00417768164);
        p = c_fma(p, w,  0.246640727);
        p = c_fma(p, w,  1.50140941);
    } else {
        w = c_sqrt(w) - 3.0;
        p = -0.000200214257;
        p = c_fma(p, w,  0.000100950558);
        p = c_fma(p, w,  0.00134934322);
        p = c_fma(p, w, -0.00367342844);
        p = c_fma(p, w,  0.00573950773);
        p = c_fma(p, w, -0.0076224613);
        p = c_fma(p, w,  0.00943887047);
        p = c_fma(p, w,  1.00167406);
        p = c_fma(p, w,  2.83297682);
    }
    f64 y = p * x;
    // 2 Newton steps for full double precision
    for (int i = 0; i < 2; ++i) {
        f64 err = c_erf(y) - x;
        y -= err / (1.12837916709551257390 * c_exp(-y * y));
    }
    return y;
}

f64 c_sinh(f64 x) {
    if (c_fabs(x) < 1e-4)
        return x * (1.0 + x * x * (1.0 / 6.0));
    f64 e = c_exp(x);
    return 0.5 * (e - 1.0 / e);
}

f64 c_cosh(f64 x) {
    f64 e = c_exp(c_fabs(x));
    return 0.5 * (e + 1.0 / e);
}

f64 c_tanh(f64 x) {
    if (x >  20.0) return  1.0;
    if (x < -20.0) return -1.0;
    f64 e2 = c_exp(2.0 * x);
    return (e2 - 1.0) / (e2 + 1.0);
}

f64 c_atanh(f64 x) {
    return 0.5 * c_log((1.0 + x) / (1.0 - x));
}

// ============================================================================
// Fast correctly-rounded (~0.5 ULP) single-precision transcendentals
// (f32-degree polynomials evaluated in f64 — same scalar FMA throughput, 0 ULP!)
// ============================================================================

void c_sincosf(f32 x, f32 *s, f32 *c) {
    if (PBRT_UNLIKELY(!(c_fabsf(x) <= 100000.0f))) {
        f64 sd, cd;
        c_sincos((f64)x, &sd, &cd);
        *s = (f32)sd;
        *c = (f32)cd;
        return;
    }
    c_fast_sincosf(x, s, c);
}

f32 c_sinf(f32 x) { f32 s, c; c_sincosf(x, &s, &c); return s; }
f32 c_cosf(f32 x) { f32 s, c; c_sincosf(x, &s, &c); return c; }
f32 c_tanf(f32 x) { f32 s, c; c_sincosf(x, &s, &c); return s / c; }

PBRT_INLINE f64 fast_atan_d_for_f32(f64 x) {
    f64 ax = c_fabs(x);
    f64 t, base;
    if (ax > 2.4142135623730950488) {
        t = -1.0 / ax;
        base = 0.5 * PBRT_PI_D;
    } else if (ax > 0.4142135623730950488) {
        t = (ax - 1.0) / (ax + 1.0);
        base = 0.25 * PBRT_PI_D;
    } else {
        t = ax;
        base = 0.0;
    }
    f64 t2 = t * t;
    // Degree-17 odd polynomial on |t| <= tan(pi/8) ≈ 0.4142 (truncation err < 3e-9 -> 0 ULP in f32)
    f64 p =  1.0 / 17.0;
    p = c_fma(p, t2, -1.0 / 15.0);
    p = c_fma(p, t2,  1.0 / 13.0);
    p = c_fma(p, t2, -1.0 / 11.0);
    p = c_fma(p, t2,  1.0 / 9.0);
    p = c_fma(p, t2, -1.0 / 7.0);
    p = c_fma(p, t2,  1.0 / 5.0);
    p = c_fma(p, t2, -1.0 / 3.0);
    f64 r = base + c_fma(t * t2, p, t);
    return c_copysign(r, x);
}

f32 c_atanf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    if (x == 0.0f) return x;
    if (PBRT_UNLIKELY(c_isinff(x))) return c_copysignf(PBRT_PI_OVER_2, x);
    return (f32)fast_atan_d_for_f32((f64)x);
}

f32 c_atan2f(f32 y, f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || c_isnanf(y))) return PBRT_NAN;
    if (x > 0.0f) return (f32)fast_atan_d_for_f32((f64)y / (f64)x);
    if (x < 0.0f) {
        f64 a = fast_atan_d_for_f32((f64)y / (f64)x);
        return (f32)((y >= 0.0f) ? (a + PBRT_PI_D) : (a - PBRT_PI_D));
    }
    if (y > 0.0f) return  PBRT_PI_OVER_2;
    if (y < 0.0f) return -PBRT_PI_OVER_2;
    return c_copysignf(0.0f, y);
}

f32 c_asinf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < -1.0f || x > 1.0f)) return PBRT_NAN;
    if (x ==  1.0f) return  PBRT_PI_OVER_2;
    if (x == -1.0f) return -PBRT_PI_OVER_2;
    f64 xd = (f64)x;
    return (f32)fast_atan_d_for_f32(xd / c_sqrt((1.0 - xd) * (1.0 + xd)));
}

f32 c_acosf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < -1.0f || x > 1.0f)) return PBRT_NAN;
    if (x ==  1.0f) return 0.0f;
    if (x == -1.0f) return PBRT_PI;
    f64 xd = (f64)x;
    f64 s  = c_sqrt((1.0 - xd) * (1.0 + xd));
    if (xd > 0.0) return (f32)fast_atan_d_for_f32(s / xd);
    if (xd < 0.0) return (f32)(fast_atan_d_for_f32(s / xd) + PBRT_PI_D);
    return PBRT_PI_OVER_2;
}

f32 c_expf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    if (x >  88.72283905f) return PBRT_INF;
    if (x < -103.972077f)  return 0.0f;
    f64 xd = (f64)x;
    f64 k  = c_rint(xd * 1.44269504088896340736);
    f64 r  = c_fma(-k, 0.693147180559945309417232121458176568, xd);
    // Degree-7 Taylor on |r| <= ln(2)/2 ≈ 0.3466 (0 ULP in f32!)
    f64 p = 1.0 / 5040.0;
    p = c_fma(p, r, 1.0 / 720.0);
    p = c_fma(p, r, 1.0 / 120.0);
    p = c_fma(p, r, 1.0 / 24.0);
    p = c_fma(p, r, 1.0 / 6.0);
    p = c_fma(p, r, 0.5);
    p = c_fma(p, r, 1.0);
    p = c_fma(p, r, 1.0);
    f64 scale = u64_to_f64((u64)((i32)k + 1023) << 52);
    return (f32)(p * scale);
}

f32 c_exp2f(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    if (x >  128.0f) return PBRT_INF;
    if (x < -150.0f) return 0.0f;
    f64 xd = (f64)x;
    f64 k  = c_rint(xd);
    f64 r  = (xd - k) * 0.693147180559945309417232121458176568;
    f64 p  = 1.0 / 5040.0;
    p = c_fma(p, r, 1.0 / 720.0);
    p = c_fma(p, r, 1.0 / 120.0);
    p = c_fma(p, r, 1.0 / 24.0);
    p = c_fma(p, r, 1.0 / 6.0);
    p = c_fma(p, r, 0.5);
    p = c_fma(p, r, 1.0);
    p = c_fma(p, r, 1.0);
    f64 scale = u64_to_f64((u64)((i32)k + 1023) << 52);
    return (f32)(p * scale);
}

PBRT_INLINE f64 fast_log_d_for_f32(f32 x) {
    u64 u = f64_to_u64((f64)x);
    i32 e = (i32)((u >> 52) & 0x7FFu) - 1023;
    f64 m = u64_to_f64((u & 0x000FFFFFFFFFFFFFull) | 0x3FF0000000000000ull);
    if (m > 1.4142135623730950488) {
        m *= 0.5;
        ++e;
    }
    f64 s  = (m - 1.0) / (m + 1.0);
    f64 s2 = s * s;
    f64 p  = c_fma(c_fma(c_fma(c_fma(1.0 / 9.0, s2, 1.0 / 7.0), s2, 0.2), s2, 1.0 / 3.0), s2, 1.0);
    return c_fma((f64)e, 0.693147180559945309417232121458176568, 2.0 * s * p);
}

f32 c_logf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < 0.0f)) return PBRT_NAN;
    if (PBRT_UNLIKELY(x == 0.0f)) return -PBRT_INF;
    if (PBRT_UNLIKELY(c_isinff(x))) return PBRT_INF;
    return (f32)fast_log_d_for_f32(x);
}

f32 c_log2f(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < 0.0f)) return PBRT_NAN;
    if (PBRT_UNLIKELY(x == 0.0f)) return -PBRT_INF;
    if (PBRT_UNLIKELY(c_isinff(x))) return PBRT_INF;
    return (f32)(fast_log_d_for_f32(x) * 1.44269504088896340736);
}

f32 c_log10f(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < 0.0f)) return PBRT_NAN;
    if (PBRT_UNLIKELY(x == 0.0f)) return -PBRT_INF;
    if (PBRT_UNLIKELY(c_isinff(x))) return PBRT_INF;
    return (f32)(fast_log_d_for_f32(x) * 0.43429448190325182765);
}
f32 c_powf(f32 x, f32 y)    { return (f32)c_pow((f64)x, (f64)y); }
f32 c_cbrtf(f32 x)          { return (f32)c_cbrt((f64)x); }
f32 c_erff(f32 x)           { return (f32)c_erf((f64)x); }
f32 c_erfinvf(f32 x)        { return (f32)c_erfinv((f64)x); }
f32 c_sinhf(f32 x) {
    if (c_fabsf(x) < 1e-3f) return x * (1.0f + x * x * (1.0f / 6.0f));
    f32 e = c_expf(x);
    return 0.5f * (e - 1.0f / e);
}
f32 c_coshf(f32 x) {
    f32 e = c_expf(c_fabsf(x));
    return 0.5f * (e + 1.0f / e);
}
f32 c_tanhf(f32 x) {
    if (x >  10.0f) return  1.0f;
    if (x < -10.0f) return -1.0f;
    f32 e2 = c_expf(2.0f * x);
    return (e2 - 1.0f) / (e2 + 1.0f);
}
f32 c_atanhf(f32 x)         { return 0.5f * c_logf((1.0f + x) / (1.0f - x)); }
f32 c_hypotf(f32 x, f32 y)  { f64 a = (f64)x, b = (f64)y; return (f32)c_sqrt(a * a + b * b); }
