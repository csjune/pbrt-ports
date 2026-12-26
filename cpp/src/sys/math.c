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

// Kernel sin/cos on [-pi/4, pi/4] with range-reduction tail y (fdlibm -> <= 1 ULP)
PBRT_INLINE f64 kernel_sin(f64 x, f64 y) {
    f64 x2 = x * x;
    f64 p =  1.58969099521155010221e-10;
    p = c_fma(p, x2, -2.50507602534068634195e-08);
    p = c_fma(p, x2,  2.75573137070700676789e-06);
    p = c_fma(p, x2, -1.98412698298579493134e-04);
    p = c_fma(p, x2,  8.33333333332248946124e-03);
    p = c_fma(p, x2, -1.66666666666666324348e-01);
    return x + c_fma(x * x2, p, y * (1.0 - 0.5 * x2));
}

PBRT_INLINE f64 kernel_cos(f64 x, f64 y) {
    f64 x2 = x * x;
    f64 p = -1.13596475577881948265e-11;
    p = c_fma(p, x2,  2.08757232129817482790e-09);
    p = c_fma(p, x2, -2.75573143513906633035e-07);
    p = c_fma(p, x2,  2.48015872894767294178e-05);
    p = c_fma(p, x2, -1.38888888888741095749e-03);
    p = c_fma(p, x2,  4.16666666666666019037e-02);
    f64 hz = 0.5 * x2;
    f64 w = 1.0 - hz;
    f64 t = (1.0 - w) - hz;
    return w + c_fma(x2 * x2, p, t - x * y);
}

// 1344-bit 2/pi table (42 x 32-bit big-endian fractional words) for Payne-Hanek range reduction.
static const u32 TWO_OVER_PI[42] = {
    0xa2f9836eu, 0x4e441529u, 0xfc2757d1u, 0xf534ddc0u, 0xdb629599u, 0x3c439041u,
    0xfe5163abu, 0xdebbc561u, 0xb7246e3au, 0x424dd2e0u, 0x06492eeau, 0x09d1921cu,
    0xfe1deb1cu, 0xb129a73eu, 0xe88235f5u, 0x2ebb4484u, 0xe99c7026u, 0xb45f7e41u,
    0x3991d639u, 0x835339f4u, 0x9c845f8bu, 0xbdf9283bu, 0x1ff897ffu, 0xde05980fu,
    0xef2f118bu, 0x5a0a6d1fu, 0x6d367ecfu, 0x27cb09b7u, 0x4f463f66u, 0x9e5fea2du,
    0x7527bac7u, 0xebe5f17bu, 0x3d0739f7u, 0x8a5292eau, 0x6bfb5fb1u, 0x1f8d5d08u,
    0x56033046u, 0xfc7b6babu, 0xf0cfbc20u, 0x9af4361du, 0xa9e39161u, 0x5ee61b08u,
};

PBRT_INLINE u64 ph_get_u64_below(const u32 p[9], i32 bit_pos) {
    i32 w = bit_pos >> 5;
    i32 r = bit_pos & 31;
    if (r == 0)
        return ((u64)p[w - 1] << 32) | (u64)p[w - 2];
    return ((u64)p[w] << (64 - r)) | ((u64)p[w - 1] << (32 - r)) | ((u64)p[w - 2] >> r);
}

// Exact Payne-Hanek range reduction by pi/2 for large |x| > 1e7 (<= 1 ULP across all finite f64).
static i32 reduce_pi2_large(f64 x, f64 *r_hi_out, f64 *r_lo_out) {
    u64 ux = f64_to_u64(x);
    bool neg_x = (ux >> 63) != 0;
    i32 e = (i32)((ux >> 52) & 0x7FFu) - 1023;
    u64 m = (ux & 0x000FFFFFFFFFFFFFull) | (1ull << 52);

    // Words i < k contribute exact integer multiples of 4 to |x| * (2/pi).
    i32 k = (e >= 54) ? ((e - 54) >> 5) : 0;
    u32 p[9] = {0};
    u64 m_lo = m & 0xFFFFFFFFull;
    u64 m_hi = m >> 32;
    for (i32 j = 0; j < 7; ++j) {
        u64 w = (u64)TWO_OVER_PI[k + 6 - j];
        u64 lo = m_lo * w;
        u64 hi = m_hi * w;
        u64 s0 = (u64)p[j] + (lo & 0xFFFFFFFFull);
        p[j] = (u32)s0;
        u64 s1 = (u64)p[j + 1] + (lo >> 32) + (hi & 0xFFFFFFFFull) + (s0 >> 32);
        p[j + 1] = (u32)s1;
        u64 s2 = (u64)p[j + 2] + (hi >> 32) + (s1 >> 32);
        p[j + 2] = (u32)s2;
    }

    // Binary point bit index in little-endian p[0..8]: bp in [191, 253].
    i32 bp = 32 * (k + 7) + 52 - e;
    i32 qw = bp >> 5;
    i32 qb = bp & 31;
    u64 top = ((u64)p[qw + 1] << 32) | (u64)p[qw];
    i32 q = (i32)((top >> qb) & 3ull);

    u64 f_hi = ph_get_u64_below(p, bp);
    u64 f_lo = ph_get_u64_below(p, bp - 64);

    bool neg_frac = false;
    if ((f_hi >> 63) != 0) {
        q = (q + 1) & 3;
        f_lo = ~f_lo + 1ull;
        f_hi = ~f_hi + (f_lo == 0ull ? 1ull : 0ull);
        neg_frac = true;
    }

    i32 exp_f;
    if (f_hi == 0) {
        if (f_lo == 0) {
            *r_hi_out = 0.0;
            *r_lo_out = 0.0;
            return neg_x ? ((-q) & 3) : q;
        }
        i32 lz = stdc_leading_zeros(f_lo);
        f_hi = f_lo << lz;
        f_lo = 0;
        exp_f = -(64 + lz);
    } else {
        i32 lz = stdc_leading_zeros(f_hi);
        if (lz > 0) {
            f_hi = (f_hi << lz) | (f_lo >> (64 - lz));
            f_lo <<= lz;
        }
        exp_f = -lz;
    }

    f64 fh = (f64)(f_hi >> 11) * 0x1p-53;
    f64 fl = (f64)(((f_hi & 0x7FFull) << 42) | (f_lo >> 22)) * 0x1p-106;

    constexpr f64 PI2_HI = 0x1.921fb54442d18p+0;
    constexpr f64 PI2_LO = 0x1.1a62633145c07p-54;
    f64 rh = fh * PI2_HI;
    f64 rl = c_fma(fh, PI2_HI, -rh) + fh * PI2_LO + fl * PI2_HI;
    f64 r_hi = rh + rl;
    f64 r_lo = (rh - r_hi) + rl;
    r_hi = c_ldexp(r_hi, exp_f);
    r_lo = c_ldexp(r_lo, exp_f);

    if (neg_frac) {
        r_hi = -r_hi;
        r_lo = -r_lo;
    }
    if (neg_x) {
        q = (-q) & 3;
        r_hi = -r_hi;
        r_lo = -r_lo;
    }
    *r_hi_out = r_hi;
    *r_lo_out = r_lo;
    return q;
}

// Range reduction by pi/2 using 4-piece 29-bit Cody-Waite split + TwoSum (|x| <= 1e7) and Payne-Hanek (|x| > 1e7).
PBRT_INLINE i32 reduce_pi2(f64 x, f64 *r_hi_out, f64 *r_lo_out) {
    if (PBRT_UNLIKELY(c_fabs(x) > 1e7))
        return reduce_pi2_large(x, r_hi_out, r_lo_out);
    constexpr f64 INV_PI2 = 0.636619772367581343075535053490057448;
    constexpr f64 PI2_0 = 0x1.921fb54000000p+0;    // 29-bit exact limb 0
    constexpr f64 PI2_1 = 0x1.10b4611000000p-30;   // 29-bit exact limb 1
    constexpr f64 PI2_2 = 0x1.4c4c662000000p-59;   // 29-bit exact limb 2
    constexpr f64 PI2_3 = 0x1.1701b839a2520p-88;   // 53-bit tail limb 3
    f64 k = c_rint(x * INV_PI2);
    f64 t1 = c_fma(-k, PI2_0, x);
    f64 w1 = -k * PI2_1;
    f64 s1 = t1 + w1;
    f64 v1 = s1 - t1;
    f64 e1 = (t1 - (s1 - v1)) + (w1 - v1);
    f64 w2 = -k * PI2_2;
    f64 s2 = s1 + w2;
    f64 v2 = s2 - s1;
    f64 e2 = (s1 - (s2 - v2)) + (w2 - v2) + e1;
    f64 w3 = -k * PI2_3;
    f64 s3 = s2 + w3;
    f64 v3 = s3 - s2;
    f64 e3 = (s2 - (s3 - v3)) + (w3 - v3) + e2;
    f64 r_hi = s3 + e3;
    *r_hi_out = r_hi;
    *r_lo_out = (s3 - r_hi) + e3;
    return (i32)((i64)k & 3ll);
}

#ifdef PBRT_FLOAT_AS_DOUBLE
#include "../../../data/math/kernels64.h"
#endif

void c_sincos(f64 x, f64 *s, f64 *c) {
    if (!c_isfinite(x)) {
        *s = PBRT_NAN_D;
        *c = PBRT_NAN_D;
        return;
    }
    if (x == 0.0) {
        *s = x;
        *c = 1.0;
        return;
    }
#ifdef PBRT_FLOAT_AS_DOUBLE
    // A spherical triangle's partial-area phase can reach 3 pi.
    if (c_fabs(x) <= 3 * PBRT_PI_D) {
        sample_phase(x, s, c);
        return;
    }
#endif
    f64 r_hi, r_lo;
    i32 q = reduce_pi2(x, &r_hi, &r_lo);
    f64 sr = kernel_sin(r_hi, r_lo);
    f64 cr = kernel_cos(r_hi, r_lo);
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

    f64 t, t_lo, base, base_lo;
    if (ax > 2.4142135623730950488) {
        t = -1.0 / ax;
        t_lo = c_fma(-t, ax, -1.0) / ax;
        base = 0x1.921fb54442d18p+0;
        base_lo = 0x1.1a62633145c07p-54;
    } else if (ax > 0.4142135623730950488) {
        f64 num = ax - 1.0;
        f64 den = ax + 1.0;
        t = num / den;
        t_lo = c_fma(-t, den, num) / den;
        base = 0x1.921fb54442d18p-1;
        base_lo = 0x1.1a62633145c07p-55;
    } else {
        t = ax;
        t_lo = 0.0;
        base = 0.0;
        base_lo = 0.0;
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
    // p ends at -t^20/23, so q (starting at +1/25) multiplies t^22 (= t2 * t4 * t8 * t8).
    f64 q =  1.0 / 37.0;
    q = c_fma(q, t2, -1.0 / 35.0);
    q = c_fma(q, t2,  1.0 / 33.0);
    q = c_fma(q, t2, -1.0 / 31.0);
    q = c_fma(q, t2,  1.0 / 29.0);
    q = c_fma(q, t2, -1.0 / 27.0);
    q = c_fma(q, t2,  1.0 / 25.0);
    f64 t4 = t2 * t2;
    f64 t8 = t4 * t4;
    f64 t22 = t2 * t4 * t8 * t8;
    f64 poly_lo = c_fma(t * t2, c_fma(t22, q, p), base_lo) + t_lo / (1.0 + t2);
    f64 r = base + (t + poly_lo);
    return c_copysign(r, x);
}

f64 c_atan2(f64 y, f64 x) {
    if (c_isnan(x) || c_isnan(y)) return PBRT_NAN_D;
    if (y == 0.0) {
        if ((f64_to_u64(x) >> 63) != 0)
            return c_copysign(PBRT_PI_D, y);
        return y;
    }
    if (x == 0.0)
        return c_copysign(0.5 * PBRT_PI_D, y);
    if (c_isinf(x) && c_isinf(y))
        return c_copysign((x < 0.0) ? (0.75 * PBRT_PI_D) : (0.25 * PBRT_PI_D), y);
    if (c_isinf(x))
        return (x < 0.0) ? c_copysign(PBRT_PI_D, y) : c_copysign(0.0, y);
    if (c_isinf(y))
        return c_copysign(0.5 * PBRT_PI_D, y);
    if (x > 0.0) return c_atan(y / x);
    if (y > 0.0) return c_atan(y / x) + PBRT_PI_D;
    return c_atan(y / x) - PBRT_PI_D;
}

f64 c_asin(f64 x) {
    if (c_isnan(x) || x < -1.0 || x > 1.0) return PBRT_NAN_D;
    if (x ==  1.0) return  0.5 * PBRT_PI_D;
    if (x == -1.0) return -0.5 * PBRT_PI_D;
#ifdef PBRT_FLOAT_AS_DOUBLE
    return chord_asin(x);
#else
    f64 ax = c_fabs(x);
    return c_copysign(c_atan2(ax, c_sqrt((1.0 - ax) * (1.0 + ax))), x);
#endif
}

f64 c_acos(f64 x) {
    if (c_isnan(x) || x < -1.0 || x > 1.0) return PBRT_NAN_D;
    if (x ==  1.0) return 0.0;
    if (x == -1.0) return PBRT_PI_D;
    return c_atan2(c_sqrt((1.0 - x) * (1.0 + x)), x);
}

static f64 exp_dd_d(f64 x_hi, f64 x_lo) {
    if (x_hi >  710.0) return PBRT_INF_D;
    if (x_hi < -746.0) return 0.0;
    constexpr f64 INV_LN2 = 1.44269504088896340736;
    constexpr f64 LN2_HI  = 0x1.62e42fefa0000p-1; // exact top 33 bits of ln(2)
    constexpr f64 LN2_LO  = 0x1.cf79abc9e3b3ap-40;
    f64 k = c_rint(x_hi * INV_LN2);
    f64 t1 = c_fma(-k, LN2_HI, x_hi);
    f64 w = -k * LN2_LO;
    f64 s = t1 + w;
    f64 v = s - t1;
    f64 e = (t1 - (s - v)) + (w - v) + x_lo;
    f64 r_hi = s + e;
    f64 r_lo = (s - r_hi) + e;
    // Degree-14 Taylor on |r| <= ln(2)/2 (|r|^15/15! < 1e-19) + r_lo correction
    f64 q = 1.0 / 87178291200.0; // 1/14!
    q = c_fma(q, r_hi, 1.0 / 6227020800.0);
    q = c_fma(q, r_hi, 1.0 / 479001600.0);
    q = c_fma(q, r_hi, 1.0 / 39916800.0);
    q = c_fma(q, r_hi, 1.0 / 3628800.0);
    q = c_fma(q, r_hi, 1.0 / 362880.0);
    q = c_fma(q, r_hi, 1.0 / 40320.0);
    q = c_fma(q, r_hi, 1.0 / 5040.0);
    q = c_fma(q, r_hi, 1.0 / 720.0);
    q = c_fma(q, r_hi, 1.0 / 120.0);
    q = c_fma(q, r_hi, 1.0 / 24.0);
    q = c_fma(q, r_hi, 1.0 / 6.0);
    q = c_fma(q, r_hi, 0.5);
    f64 poly = c_fma(r_hi * r_hi, q, r_hi) + r_lo * (1.0 + r_hi);
    return c_ldexp(1.0 + poly, (i32)k);
}

f64 c_exp(f64 x) {
    if (c_isnan(x)) return x;
    return exp_dd_d(x, 0.0);
}

static f64 expm1_d(f64 x) {
    f64 ax = c_fabs(x);
    if (ax < 1e-16) return x;
    if (ax < 0.5) {
        f64 p = 1.0 / 20922789888000.0; // 1/16!
        p = c_fma(p, x, 1.0 / 1307674368000.0); // 1/15!
        p = c_fma(p, x, 1.0 / 87178291200.0); // 1/14!
        p = c_fma(p, x, 1.0 / 6227020800.0);
        p = c_fma(p, x, 1.0 / 479001600.0);
        p = c_fma(p, x, 1.0 / 39916800.0);
        p = c_fma(p, x, 1.0 / 3628800.0);
        p = c_fma(p, x, 1.0 / 362880.0);
        p = c_fma(p, x, 1.0 / 40320.0);
        p = c_fma(p, x, 1.0 / 5040.0);
        p = c_fma(p, x, 1.0 / 720.0);
        p = c_fma(p, x, 1.0 / 120.0);
        p = c_fma(p, x, 1.0 / 24.0);
        p = c_fma(p, x, 1.0 / 6.0);
        p = c_fma(p, x, 0.5);
        return c_fma(x * x, p, x);
    }
    return c_exp(x) - 1.0;
}

f64 c_expm1(f64 x) {
    if (c_isnan(x)) return x;
    if (c_isinf(x)) return (x > 0.0) ? PBRT_INF_D : -1.0;
    return expm1_d(x);
}

f64 c_exp2(f64 x) {
    if (c_isnan(x)) return x;
    if (x >  1024.0) return PBRT_INF_D;
    if (x < -1075.0) return 0.0;
    f64 k = c_rint(x);
    f64 f = x - k;
    constexpr f64 LN2_HI = 0x1.62e42fefa0000p-1;
    constexpr f64 LN2_LO = 0x1.cf79abc9e3b3ap-40;
    return c_ldexp(exp_dd_d(f * LN2_HI, f * LN2_LO), (i32)k);
}

// Decompose x > 0 into x = 2^e * m (m in [sqrt(2)/2, sqrt(2)]) and return ln(m) as double-double (< 1e-20).
static void log_m_dd(f64 x, i32 *e_out, f64 *lm_hi_out, f64 *lm_lo_out) {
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
    *e_out = e;
    // Compensated s = (m - 1) / (m + 1): num = m - 1 is exact (Sterbenz), den = m + 1 needs TwoSum.
    f64 num = m - 1.0;
    f64 den = m + 1.0;
    f64 dv = den - 1.0;
    f64 den_lo = (1.0 - (den - dv)) + (m - dv);
    f64 s = num / den;
    f64 s_err = (c_fma(-s, den, num) - s * den_lo) / den;
    f64 s2_hi = s * s;
    f64 s2_lo = c_fma(s, s, -s2_hi) + 2.0 * s * s_err;
    f64 s3_hi = s * s2_hi;
    f64 s3_lo = c_fma(s, s2_hi, -s3_hi) + s * s2_lo + s_err * s2_hi;
    f64 p = 1.0 / 23.0;
    p = c_fma(p, s2_hi, 1.0 / 21.0);
    p = c_fma(p, s2_hi, 1.0 / 19.0);
    p = c_fma(p, s2_hi, 1.0 / 17.0);
    p = c_fma(p, s2_hi, 1.0 / 15.0);
    p = c_fma(p, s2_hi, 1.0 / 13.0);
    p = c_fma(p, s2_hi, 1.0 / 11.0);
    p = c_fma(p, s2_hi, 1.0 / 9.0);
    p = c_fma(p, s2_hi, 1.0 / 7.0);
    p = c_fma(p, s2_hi, 1.0 / 5.0);
    constexpr f64 T23_HI = 0x1.5555555555555p-1;
    constexpr f64 T23_LO = 0x1.5555555555555p-55;
    f64 c3_hi = T23_HI * s3_hi;
    f64 c3_lo = c_fma(T23_HI, s3_hi, -c3_hi) + T23_HI * s3_lo + T23_LO * s3_hi;
    f64 tail = (2.0 * s3_hi * s2_hi) * p;
    // FastTwoSum hierarchy: |a_hi| >= |v_hi| and |c3_hi| >= |tail|, preserving full double-double tail.
    f64 v_hi = c3_hi + tail;
    f64 v_lo = (c3_hi - v_hi) + tail + c3_lo;
    f64 a_hi = 2.0 * s;
    f64 u_hi = a_hi + v_hi;
    f64 u_lo = (a_hi - u_hi) + v_hi + (2.0 * s_err + v_lo);
    f64 r_hi = u_hi + u_lo;
    *lm_hi_out = r_hi;
    *lm_lo_out = (u_hi - r_hi) + u_lo;
}

static void log_dd_d(f64 x, f64 *out_hi, f64 *out_lo) {
    i32 e;
    f64 t_hi, t_lo;
    log_m_dd(x, &e, &t_hi, &t_lo);
    constexpr f64 LN2_HI = 0x1.62e42fefa0000p-1; // exact top 33 bits -> e * LN2_HI is exact
    constexpr f64 LN2_LO = 0x1.cf79abc9e3b3ap-40;
    f64 e_hi = (f64)e * LN2_HI;
    f64 e_lo = (f64)e * LN2_LO;
    // TwoSum(e_hi, t_hi)
    f64 sum_hi = e_hi + t_hi;
    f64 v = sum_hi - e_hi;
    f64 sum_lo = (e_hi - (sum_hi - v)) + (t_hi - v) + e_lo + t_lo;
    f64 res_hi = sum_hi + sum_lo;
    f64 res_lo = (sum_hi - res_hi) + sum_lo;
    *out_hi = res_hi;
    *out_lo = res_lo;
}

f64 c_log(f64 x) {
    if (c_isnan(x) || x < 0.0) return PBRT_NAN_D;
    if (x == 0.0) return -PBRT_INF_D;
    if (c_isinf(x)) return PBRT_INF_D;
#ifdef PBRT_FLOAT_AS_DOUBLE
    if (x >= 0x1p-1022) return normal_log(x);
#endif
    f64 hi, lo;
    log_dd_d(x, &hi, &lo);
    return hi;
}

static f64 log1p_d(f64 x) {
    if (c_isnan(x) || x < -1.0) return PBRT_NAN_D;
    if (x == -1.0) return -PBRT_INF_D;
    if (c_isinf(x)) return PBRT_INF_D;
    f64 ax = c_fabs(x);
    if (ax < 1e-16) return x;
    if (ax < 0.2928932188134524) {
        f64 s = x / (2.0 + x);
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
        return x + s * c_fma(2.0 * s2, p, -x);
    }
    f64 u = 1.0 + x;
    f64 err = (u >= 2.0) ? (1.0 - (u - x)) : (x - (u - 1.0));
    f64 hi, lo;
    log_dd_d(u, &hi, &lo);
    return hi + (lo + err / u);
}

f64 c_log1p(f64 x) {
    return log1p_d(x);
}

f64 c_log2(f64 x) {
    if (c_isnan(x) || x < 0.0) return PBRT_NAN_D;
    if (x == 0.0) return -PBRT_INF_D;
    if (c_isinf(x)) return PBRT_INF_D;
    i32 e;
    f64 lm_hi, lm_lo;
    log_m_dd(x, &e, &lm_hi, &lm_lo);
    constexpr f64 LOG2E_HI = 0x1.71547652b82fep+0;
    constexpr f64 LOG2E_LO = 0x1.777d0ffda0d24p-56;
    f64 f_hi = lm_hi * LOG2E_HI;
    f64 f_lo = c_fma(lm_hi, LOG2E_HI, -f_hi) + lm_hi * LOG2E_LO + lm_lo * LOG2E_HI;
    f64 ef = (f64)e;
    f64 sum_hi = ef + f_hi;
    f64 v = sum_hi - ef;
    f64 sum_lo = (ef - (sum_hi - v)) + (f_hi - v) + f_lo;
    return sum_hi + sum_lo;
}

f64 c_log10(f64 x) {
    if (c_isnan(x) || x < 0.0) return PBRT_NAN_D;
    if (x == 0.0) return -PBRT_INF_D;
    if (c_isinf(x)) return PBRT_INF_D;
    i32 e;
    f64 lm_hi, lm_lo;
    log_m_dd(x, &e, &lm_hi, &lm_lo);
    constexpr f64 LOG10E_HI = 0x1.bcb7b1526e50ep-2;
    constexpr f64 LOG10E_LO = 0x1.95355baaafad3p-57;
    constexpr f64 LOG10_2_HI = 0x1.34413509f79ffp-2;
    constexpr f64 LOG10_2_LO = -0x1.9dc1da994fd21p-59;
    f64 ef = (f64)e;
    f64 e_hi = ef * LOG10_2_HI;
    f64 e_lo = c_fma(ef, LOG10_2_HI, -e_hi) + ef * LOG10_2_LO;
    f64 f_hi = lm_hi * LOG10E_HI;
    f64 f_lo = c_fma(lm_hi, LOG10E_HI, -f_hi) + lm_hi * LOG10E_LO + lm_lo * LOG10E_HI;
    f64 sum_hi = e_hi + f_hi;
    f64 v = sum_hi - e_hi;
    f64 sum_lo = (e_hi - (sum_hi - v)) + (f_hi - v) + e_lo + f_lo;
    return sum_hi + sum_lo;
}

f64 c_pow(f64 x, f64 y) {
    if (y == 0.0 || x == 1.0) return 1.0;
    if (c_isnan(x) || c_isnan(y)) return PBRT_NAN_D;
    if (y == 1.0) return x;
    if (y == 2.0) return x * x;
    if (y == 0.5 && x > 0.0) return c_sqrt(x);
    if (x == 0.0) {
        bool neg_zero = (f64_to_u64(x) >> 63) != 0;
        bool odd_int = neg_zero && c_isfinite(y) && (c_trunc(y) == y) &&
                       (c_fabs(y) < 0x1p53) && ((((i64)y) & 1ll) != 0);
        f64 r = (y > 0.0) ? 0.0 : PBRT_INF_D;
        return odd_int ? -r : r;
    }
    if (c_isinf(x)) {
        bool odd_int = (x < 0.0) && c_isfinite(y) && (c_trunc(y) == y) &&
                       (c_fabs(y) < 0x1p53) && ((((i64)y) & 1ll) != 0);
        f64 r = (y > 0.0) ? PBRT_INF_D : 0.0;
        return odd_int ? -r : r;
    }
    bool neg_res = false;
    if (x < 0.0) {
        if (c_isinf(y)) {
            f64 ax = -x;
            if (ax == 1.0) return 1.0;
            return ((ax > 1.0) == (y > 0.0)) ? PBRT_INF_D : 0.0;
        }
        f64 yi = c_trunc(y);
        if (yi != y) return PBRT_NAN_D;
        // All IEEE-754 doubles with |yi| >= 2^53 are even integers; avoids UB in (i64)yi.
        if (c_fabs(yi) < 0x1p53 && (((i64)yi) & 1ll))
            neg_res = true;
        x = -x;
    }
    if (c_isinf(y))
        return ((x > 1.0) == (y > 0.0)) ? PBRT_INF_D : 0.0;
    f64 lh, ll;
    log_dd_d(x, &lh, &ll);
    f64 ph = y * lh;
    f64 pl = c_fma(y, lh, -ph) + y * ll;
    f64 r = exp_dd_d(ph, pl);
    return neg_res ? -r : r;
}

f64 c_cbrt(f64 x) {
    if (x == 0.0 || !c_isfinite(x)) return x;
    f64 ax = c_fabs(x);
    u64 u = f64_to_u64(ax);
    i32 e = (i32)((u >> 52) & 0x7FFu) - 1023;
    if (e == -1023) {
        ax *= 0x1p54;
        u = f64_to_u64(ax);
        e = (i32)((u >> 52) & 0x7FFu) - 1023 - 54;
    }
    // Floor division by 3 so m = ax * 2^(-3*q) is strictly in [1, 8) (overflow-free!)
    i32 q = e / 3;
    i32 r = e - 3 * q;
    if (r < 0) { r += 3; --q; }
    f64 m = u64_to_f64((u & 0x000FFFFFFFFFFFFFull) | ((u64)(1023 + r) << 52));
    // Kahan bit-level initial guess on [1, 8) + 3 Halley steps + compensated Newton polish -> <= 1 ULP
    f64 y = u64_to_f64(f64_to_u64(m) / 3ull + 0x2a9f7893e0000000ull);
    for (int i = 0; i < 3; ++i) {
        f64 y3 = y * y * y;
        y *= (y3 + 2.0 * m) / (2.0 * y3 + m);
    }
    f64 y2_hi = y * y;
    f64 y2_lo = c_fma(y, y, -y2_hi);
    f64 err = c_fma(y, y2_hi, -m) + y * y2_lo;
    y -= err / (3.0 * y2_hi);
    y2_hi = y * y;
    y2_lo = c_fma(y, y, -y2_hi);
    err = c_fma(y, y2_hi, -m) + y * y2_lo;
    y -= err / (3.0 * y2_hi);
    return c_copysign(c_ldexp(y, q), x);
}

static f64 c_erfc_denom(f64 ax) {
    // Continued fraction denominator (ax + cf) for erfc(ax) = (1/sqrt(pi)) * exp(-ax^2) / (ax + cf).
    int steps = (ax < 1.5) ? 160 : ((ax < 2.2) ? 100 : 60);
    f64 cf = 0.0;
    for (int n = steps; n >= 1; --n)
        cf = (0.5 * (f64)n) / (ax + cf);
    return ax + cf;
}

static f64 c_erfc_pos(f64 ax) {
    f64 x2_hi = ax * ax;
    f64 x2_lo = c_fma(ax, ax, -x2_hi);
    return 0.56418958354775628695 * exp_dd_d(-x2_hi, -x2_lo) / c_erfc_denom(ax);
}

// High-accuracy freestanding f64 erf via power series (ax < 1.5) and erfc continued fraction (ax >= 1.5)
f64 c_erf(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax >= 6.0) return c_copysign(1.0, x);
    if (ax < 1.5) {
        // Reverse Horner evaluation on ax < 1.5: (2*1.5^2)^28 / 57!! < 6e-21, damping rounding error!
        f64 x2_hi = ax * ax;
        f64 x2_lo = c_fma(ax, ax, -x2_hi);
        f64 two_x2 = 2.0 * x2_hi;
        f64 s_val = 1.0;
        for (int n = 28; n >= 1; --n)
            s_val = c_fma(s_val, two_x2 / (f64)(2 * n + 1), 1.0);
        f64 ax_s = ax * s_val;
        f64 corr = (ax > 0.0) ? ((x2_lo / (2.0 * ax)) * (1.0 - s_val)) : 0.0;
        f64 res = 1.12837916709551257390 * exp_dd_d(-x2_hi, 0.0) * (ax_s + corr);
        return c_copysign(res > 1.0 ? 1.0 : res, x);
    }
    return c_copysign(1.0 - c_erfc_pos(ax), x);
}

f64 c_erfc(f64 x) {
    if (c_isnan(x)) return x;
    if (x < -6.0) return 2.0;
    if (x > 27.5) return 0.0;
    if (c_fabs(x) < 1.5) return 1.0 - c_erf(x);
    if (x >= 1.5) return c_erfc_pos(x);
    return 2.0 - c_erfc_pos(-x);
}

// Full-precision f64 ErfInv (<= 1-2 ULP across full double domain including extreme tails)
f64 c_erfinv(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax == 0.0) return x;
    if (ax > 0x1.fffffffffffffp-1) ax = 0x1.fffffffffffffp-1;
    f64 one_minus_ax = 1.0 - ax;
    if (one_minus_ax <= 0.1) {
        // Tail (y >= 1.163): solve ln(erfc(y)) = ln(1 - ax) directly with compensated y^2 and log_dd_d.
        // ln(erfc(y)) = -y^2 - ln(sqrt(pi) * (y + cf(y))), derivative = -2 * (y + cf(y)).
        f64 lt_hi, lt_lo;
        log_dd_d(one_minus_ax, &lt_hi, &lt_lo);
        f64 y = c_sqrt(-lt_hi);
        constexpr f64 SQRT_PI_HI = 0x1.c5bf891b4ef6bp+0;
        constexpr f64 SQRT_PI_LO = -0x1.618f13eb7ca89p-54;
        for (int i = 0; i < 5; ++i) {
            f64 d = c_erfc_denom(y);
            f64 sd_hi = SQRT_PI_HI * d;
            f64 sd_lo = c_fma(SQRT_PI_HI, d, -sd_hi) + SQRT_PI_LO * d;
            f64 ld_hi, ld_lo;
            log_dd_d(sd_hi, &ld_hi, &ld_lo);
            ld_lo += sd_lo / sd_hi;
            f64 y2_hi = y * y;
            f64 y2_lo = c_fma(y, y, -y2_hi);
            // f = -(y2_hi + y2_lo) - (ld_hi + ld_lo) - (lt_hi + lt_lo)
            f64 s1 = -y2_hi - lt_hi;
            f64 v1 = s1 + y2_hi;
            f64 e1 = (-y2_hi - (s1 - v1)) + (-lt_hi - v1) - y2_lo - lt_lo;
            f64 f = (s1 - ld_hi) + (e1 - ld_lo);
            y += f / (2.0 * d);
        }
        return c_copysign(y, x);
    }
    f64 w = -c_log(one_minus_ax * (1.0 + ax));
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
    f64 y = p * ax;
    for (int i = 0; i < 3; ++i) {
        f64 err = c_erf(y) - ax;
        f64 deriv = 1.12837916709551257390 * c_exp(-y * y);
        y -= err / deriv;
    }
    return c_copysign(y, x);
}

f64 c_sinh(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax == 0.0) return x;
    if (ax < 22.0) {
        f64 t = expm1_d(ax);
        return c_copysign(0.5 * (t + t / (t + 1.0)), x);
    }
    if (ax < 709.782712893384)
        return c_copysign(0.5 * c_exp(ax), x);
    if (ax <= 710.4758600739439) {
        f64 h = c_exp(0.5 * ax);
        return c_copysign((0.5 * h) * h, x);
    }
    return c_copysign(PBRT_INF_D, x);
}

f64 c_cosh(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax < 22.0) {
        f64 e = c_exp(ax);
        return 0.5 * (e + 1.0 / e);
    }
    if (ax < 709.782712893384)
        return 0.5 * c_exp(ax);
    if (ax <= 710.4758600739439) {
        f64 h = c_exp(0.5 * ax);
        return (0.5 * h) * h;
    }
    return PBRT_INF_D;
}

f64 c_tanh(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax == 0.0) return x;
    if (ax > 20.0) return c_copysign(1.0, x);
    f64 t = expm1_d(2.0 * ax);
    return c_copysign(t / (t + 2.0), x);
}

f64 c_atanh(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax == 0.0) return x;
    if (ax == 1.0) return c_copysign(PBRT_INF_D, x);
    if (ax > 1.0) return PBRT_NAN_D;
    f64 arg = (ax < 0.5) ? (2.0 * ax + (2.0 * ax * ax) / (1.0 - ax))
                         : (2.0 * ax / (1.0 - ax));
    return c_copysign(0.5 * log1p_d(arg), x);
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

static const f64 LOGF_INVC[128] = {
    0x1.6d1a62681c861p+0, 0x1.6b1490aa31a3dp+0, 0x1.691473a88d0c0p+0, 0x1.6719f3601671ap+0,
    0x1.6524f853b4aa3p+0, 0x1.63356b88ac0dep+0, 0x1.614b36831ae94p+0, 0x1.5f66434292dfcp+0,
    0x1.5d867c3ece2a5p+0, 0x1.5babcc647fa91p+0, 0x1.59d61f123ccaap+0, 0x1.5805601580560p+0,
    0x1.56397ba7c52e2p+0, 0x1.54725e6bb82fep+0, 0x1.52aff56a8054bp+0, 0x1.50f22e111c4c5p+0,
    0x1.4f38f62dd4c9bp+0, 0x1.4d843bedc2c4cp+0, 0x1.4bd3edda68fe1p+0, 0x1.4a27fad76014ap+0,
    0x1.4880522014880p+0, 0x1.46dce34596066p+0, 0x1.453d9e2c776cap+0, 0x1.43a2730abee4dp+0,
    0x1.420b5265e5951p+0, 0x1.40782d10e6566p+0, 0x1.3ee8f42a5af07p+0, 0x1.3d5d991aa75c6p+0,
    0x1.3bd60d9232955p+0, 0x1.3a524387ac822p+0, 0x1.38d22d366088ep+0, 0x1.3755bd1c945eep+0,
    0x1.35dce5f9f2af8p+0, 0x1.34679ace01346p+0, 0x1.32f5ced6a1dfap+0, 0x1.3187758e9ebb6p+0,
    0x1.301c82ac40260p+0, 0x1.2eb4ea1fed14bp+0, 0x1.2d50a012d50a0p+0, 0x1.2bef98e5a3711p+0,
    0x1.2a91c92f3c105p+0, 0x1.293725bb804a5p+0, 0x1.27dfa38a1ce4dp+0, 0x1.268b37cd60127p+0,
    0x1.2539d7e9177b2p+0, 0x1.23eb79717605bp+0, 0x1.22a0122a0122ap+0, 0x1.21579804855e6p+0,
    0x1.2012012012012p+0, 0x1.1ecf43c7fb84cp+0, 0x1.1d8f5672e4abdp+0, 0x1.1c522fc1ce059p+0,
    0x1.1b17c67f2bae3p+0, 0x1.19e0119e0119ep+0, 0x1.18ab083902bdbp+0, 0x1.1778a191bd684p+0,
    0x1.1648d50fc3201p+0, 0x1.151b9a3fdd5c9p+0, 0x1.13f0e8d344724p+0, 0x1.12c8b89edc0acp+0,
    0x1.11a3019a74826p+0, 0x1.107fbbe011080p+0, 0x1.0f5edfab325a2p+0, 0x1.0e40655826011p+0,
    0x1.0d24456359e3ap+0, 0x1.0c0a7868b4171p+0, 0x1.0af2f722eecb5p+0, 0x1.09ddba6af8360p+0,
    0x1.08cabb37565e2p+0, 0x1.07b9f29b8eae2p+0, 0x1.06ab59c7912fbp+0, 0x1.059eea0727586p+0,
    0x1.04949cc1664c5p+0, 0x1.038c6b78247fcp+0, 0x1.02864fc7729e9p+0, 0x1.0182436517a37p+0,
    0x1.0080402010080p+0, 0x1.0000000000000p+0, 0x1.fa11caa01fa12p-1, 0x1.f6310aca0dbb5p-1,
    0x1.f25f644230ab5p-1, 0x1.ee9c7f8458e02p-1, 0x1.eae807aba01ebp-1, 0x1.e741aa59750e4p-1,
    0x1.e3a9179dc1a73p-1, 0x1.e01e01e01e01ep-1, 0x1.dca01dca01dcap-1, 0x1.d92f2231e7f8ap-1,
    0x1.d5cac807572b2p-1, 0x1.d272ca3fc5b1ap-1, 0x1.cf26e5c44bfc6p-1, 0x1.cbe6d9601cbe7p-1,
    0x1.c8b265afb8a42p-1, 0x1.c5894d10d4986p-1, 0x1.c26b5392ea01cp-1, 0x1.bf583ee868d8bp-1,
    0x1.bc4fd65883e7bp-1, 0x1.b951e2b18ff23p-1, 0x1.b65e2e3beee05p-1, 0x1.b37484ad806cep-1,
    0x1.b094b31d922a4p-1, 0x1.adbe87f94905ep-1, 0x1.aaf1d2f87ebfdp-1, 0x1.a82e65130e159p-1,
    0x1.a574107688a4ap-1, 0x1.a2c2a87c51ca0p-1, 0x1.a01a01a01a01ap-1, 0x1.9d79f176b682dp-1,
    0x1.9ae24ea5510dap-1, 0x1.9852f0d8ec0ffp-1, 0x1.95cbb0be377aep-1, 0x1.934c67f9b2ce6p-1,
    0x1.90d4f120190d5p-1, 0x1.8e6527af1373fp-1, 0x1.8bfce8062ff3ap-1, 0x1.899c0f601899cp-1,
    0x1.87427bcc092b9p-1, 0x1.84f00c2780614p-1, 0x1.82a4a0182a4a0p-1, 0x1.8060180601806p-1,
    0x1.7e225515a4f1dp-1, 0x1.7beb3922e017cp-1, 0x1.79baa6bb6398bp-1, 0x1.77908119ac60dp-1,
    0x1.756cac201756dp-1, 0x1.734f0c541fe8dp-1, 0x1.713786d9c7c09p-1, 0x1.6f26016f26017p-1,
};
static const f64 LOGF_LOGC[128] = {
    -0x1.6b85b4cffa3fdp-2, -0x1.65d558d4ce00bp-2, -0x1.602d08af091ecp-2, -0x1.5a8cadbbedfa1p-2,
    -0x1.54f431b7be1a8p-2, -0x1.4f637ebba9810p-2, -0x1.49da7f3bcc420p-2, -0x1.44591e0539f49p-2,
    -0x1.3edf463c1683ep-2, -0x1.396ce359bbf53p-2, -0x1.3401e12aecba0p-2, -0x1.2e9e2bce12286p-2,
    -0x1.2941afb186b7cp-2, -0x1.23ec5991eba49p-2, -0x1.1e9e1678899f5p-2, -0x1.1956d3b9bc2f9p-2,
    -0x1.14167ef367784p-2, -0x1.0edd060b78082p-2, -0x1.09aa572e6c6d4p-2, -0x1.047e60cde83b7p-2,
    -0x1.feb2233ea07cbp-3, -0x1.f474b134df228p-3, -0x1.ea4449f04aaf5p-3, -0x1.e020cc6235ab5p-3,
    -0x1.d60a17f903514p-3, -0x1.cc000c9db3c52p-3, -0x1.c2028ab17f9b5p-3, -0x1.b811730b823d4p-3,
    -0x1.ae2ca6f672bd8p-3, -0x1.a454082e6ab03p-3, -0x1.9a8778debaa3ap-3, -0x1.90c6db9fcbcdbp-3,
    -0x1.871213750e994p-3, -0x1.7d6903caf5acdp-3, -0x1.73cb9074fd14dp-3, -0x1.6a399dabbd383p-3,
    -0x1.60b3100b09474p-3, -0x1.5737cc9018cddp-3, -0x1.4dc7b897bc1c7p-3, -0x1.4462b9dc9b3dcp-3,
    -0x1.3b08b6757f2a7p-3, -0x1.31b994d3a4f86p-3, -0x1.28753bc11aba2p-3, -0x1.1f3b925f25d44p-3,
    -0x1.160c8024b27b0p-3, -0x1.0ce7ecdccc28bp-3, -0x1.03cdc0a51ec0dp-3, -0x1.f57bc7d9005dbp-4,
    -0x1.e3707ee30487bp-4, -0x1.d179788219362p-4, -0x1.bf968769fca18p-4, -0x1.adc77ee5aea8ep-4,
    -0x1.9c0c32d4d254dp-4, -0x1.8a6477a91dc29p-4, -0x1.78d02263d82d7p-4, -0x1.674f089365a78p-4,
    -0x1.55e10050e0382p-4, -0x1.4485e03dbdfb0p-4, -0x1.333d7f8183f4ap-4, -0x1.2207b5c7854a1p-4,
    -0x1.10e45b3cae829p-4, -0x1.ffa6911ab9309p-5, -0x1.dda8adc67ee59p-5, -0x1.bbcebfc68f424p-5,
    -0x1.9a187b573de81p-5, -0x1.788595a3577c8p-5, -0x1.5715c4c03cee1p-5, -0x1.35c8bfaa13069p-5,
    -0x1.149e3e4005a8dp-5, -0x1.e72bf2813ce6ap-6, -0x1.a55f548c5c427p-6, -0x1.63d6178690bbep-6,
    -0x1.228fb1fea2e0ap-6, -0x1.c317384c75f0dp-7, -0x1.41929f968330cp-7, -0x1.8121214586b02p-8,
    -0x1.0040155d5881ep-9, 0x0.0p+0, 0x1.7dc475f810a69p-7, 0x1.3cea44346a584p-6,
    0x1.b9fc027af919ap-6, 0x1.1b0d98923d97fp-5, 0x1.58a5bafc8e4d3p-5, 0x1.95c830ec8e3f2p-5,
    0x1.d276b8adb0b56p-5, 0x1.075983598e471p-4, 0x1.253f62f0a1417p-4, 0x1.42edcbea646eep-4,
    0x1.60658a93750c4p-4, 0x1.7da766d7b12d0p-4, 0x1.9ab42462033aep-4, 0x1.b78c82bb0eda0p-4,
    0x1.d4313d66cb35dp-4, 0x1.f0a30c01162a4p-4, 0x1.0671512ca596fp-3, 0x1.14785846742acp-3,
    0x1.2266f190a5acdp-3, 0x1.303d718e47fd5p-3, 0x1.3dfc2b0ecc62ap-3, 0x1.4ba36f39a55e5p-3,
    0x1.59338d9982085p-3, 0x1.66acd4272ad51p-3, 0x1.740f8f54037a3p-3, 0x1.815c0a14357e9p-3,
    0x1.8e928de886d41p-3, 0x1.9bb362e7dfb85p-3, 0x1.a8becfc882f19p-3, 0x1.b5b519e8fb5a6p-3,
    0x1.c2968558c18c2p-3, 0x1.cf6354e09c5ddp-3, 0x1.dc1bca0abec7bp-3, 0x1.e8c0252aa5a60p-3,
    0x1.f550a564b7b37p-3, 0x1.00e6c45ad501dp-2, 0x1.071b85fcd590dp-2, 0x1.0d46b579ab74bp-2,
    0x1.136870293a8b0p-2, 0x1.1980d2dd4236fp-2, 0x1.1f8ff9e48a2f3p-2, 0x1.2596010df763ap-2,
    0x1.2b9303ab89d25p-2, 0x1.31871c9544185p-2, 0x1.3772662bfd85cp-2, 0x1.3d54fa5c1f710p-2,
    0x1.432ef2a04e813p-2, 0x1.49006804009d0p-2, 0x1.4ec9732600269p-2, 0x1.548a2c3add263p-2,
};
static const f64 EXP2F_TAB[64] = {
    0x1.0000000000000p+0, 0x1.02c9a3e778061p+0, 0x1.059b0d3158574p+0, 0x1.0874518759bc8p+0,
    0x1.0b5586cf9890fp+0, 0x1.0e3ec32d3d1a2p+0, 0x1.11301d0125b51p+0, 0x1.1429aaea92de0p+0,
    0x1.172b83c7d517bp+0, 0x1.1a35beb6fcb75p+0, 0x1.1d4873168b9aap+0, 0x1.2063b88628cd6p+0,
    0x1.2387a6e756238p+0, 0x1.26b4565e27cddp+0, 0x1.29e9df51fdee1p+0, 0x1.2d285a6e4030bp+0,
    0x1.306fe0a31b715p+0, 0x1.33c08b26416ffp+0, 0x1.371a7373aa9cbp+0, 0x1.3a7db34e59ff7p+0,
    0x1.3dea64c123422p+0, 0x1.4160a21f72e2ap+0, 0x1.44e086061892dp+0, 0x1.486a2b5c13cd0p+0,
    0x1.4bfdad5362a27p+0, 0x1.4f9b2769d2ca7p+0, 0x1.5342b569d4f82p+0, 0x1.56f4736b527dap+0,
    0x1.5ab07dd485429p+0, 0x1.5e76f15ad2148p+0, 0x1.6247eb03a5585p+0, 0x1.6623882552225p+0,
    0x1.6a09e667f3bcdp+0, 0x1.6dfb23c651a2fp+0, 0x1.71f75e8ec5f74p+0, 0x1.75feb564267c9p+0,
    0x1.7a11473eb0187p+0, 0x1.7e2f336cf4e62p+0, 0x1.82589994cce13p+0, 0x1.868d99b4492edp+0,
    0x1.8ace5422aa0dbp+0, 0x1.8f1ae99157736p+0, 0x1.93737b0cdc5e5p+0, 0x1.97d829fde4e50p+0,
    0x1.9c49182a3f090p+0, 0x1.a0c667b5de565p+0, 0x1.a5503b23e255dp+0, 0x1.a9e6b5579fdbfp+0,
    0x1.ae89f995ad3adp+0, 0x1.b33a2b84f15fbp+0, 0x1.b7f76f2fb5e47p+0, 0x1.bcc1e904bc1d2p+0,
    0x1.c199bdd85529cp+0, 0x1.c67f12e57d14bp+0, 0x1.cb720dcef9069p+0, 0x1.d072d4a07897cp+0,
    0x1.d5818dcfba487p+0, 0x1.da9e603db3285p+0, 0x1.dfc97337b9b5fp+0, 0x1.e502ee78b3ff6p+0,
    0x1.ea4afa2a490dap+0, 0x1.efa1bee615a27p+0, 0x1.f50765b6e4540p+0, 0x1.fa7c1819e90d8p+0,
};

PBRT_INLINE f32 fast_sin_reduced_f32(f64 t, f64 t2) {
    f64 t3 = t2 * t;
    f64 t5 = t3 * t2;
    f64 s0 = c_fma(t3, -0x1.555545995a603p-3, t);
    f64 s1 = c_fma(t2, -0x1.994eb3774cf24p-13, 0x1.1107605230bc4p-7);
    return (f32)c_fma(t5, s1, s0);
}

PBRT_INLINE f32 fast_cos_reduced_f32(f64 t2) {
    f64 t4 = t2 * t2;
    f64 t6 = t4 * t2;
    f64 c0 = c_fma(t2, -0x1.ffffffd0c621cp-2, 1.0);
    f64 c1 = c_fma(t4,  0x1.55553e1068f19p-5, c0);
    f64 c2 = c_fma(t2,  0x1.99343027bf8c3p-16, -0x1.6c087e89a359dp-10);
    return (f32)c_fma(t6, c2, c1);
}

f32 c_sinf(f32 x) {
    if (x == 0.0f) return x;
    f32 ax = c_fabsf(x);
    if (PBRT_LIKELY(ax <= 0x1.921fb6p+2f)) {
        f64 a = (f64)x;
        f64 q = c_rint(a * 0x1.45f306dc9c883p-1);
        f64 t = c_fma(q, -0x1.921fb54442d18p+0, a);
        f64 t2 = t * t;
        i32 qi = (i32)q;
        f32 v = (qi & 1) ? fast_cos_reduced_f32(t2) : fast_sin_reduced_f32(t, t2);
        return (qi & 2) ? -v : v;
    }
    if (PBRT_UNLIKELY(!(ax <= 100000.0f))) {
        f64 sd, cd;
        c_sincos((f64)x, &sd, &cd);
        return (f32)sd;
    }
    f32 s, c;
    c_fast_sincosf(x, &s, &c);
    return s;
}

f32 c_cosf(f32 x) {
    f32 ax = c_fabsf(x);
    if (PBRT_LIKELY(ax <= 0x1.921fb6p+2f)) {
        f64 a = (f64)x;
        f64 q = c_rint(a * 0x1.45f306dc9c883p-1);
        f64 t = c_fma(q, -0x1.921fb54442d18p+0, a);
        f64 t2 = t * t;
        i32 qi = (i32)q + 1;
        f32 v = (qi & 1) ? fast_cos_reduced_f32(t2) : fast_sin_reduced_f32(t, t2);
        return (qi & 2) ? -v : v;
    }
    if (PBRT_UNLIKELY(!(ax <= 100000.0f))) {
        f64 sd, cd;
        c_sincos((f64)x, &sd, &cd);
        return (f32)cd;
    }
    f32 s, c;
    c_fast_sincosf(x, &s, &c);
    return c;
}

f32 c_tanf(f32 x) { f64 s, c; c_sincos((f64)x, &s, &c); return (f32)(s / c); }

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
    f64 u = t * t;
    f64 u2 = u * u;
    f64 u4 = u2 * u2;
    // Degree-23 odd polynomial via Estrin's scheme on |t| <= tan(pi/8) ≈ 0.4142 (~0 ULP in f32)
    f64 p01 = c_fma( 1.0 / 5.0,  u, -1.0 / 3.0);
    f64 p23 = c_fma( 1.0 / 9.0,  u, -1.0 / 7.0);
    f64 p45 = c_fma( 1.0 / 13.0, u, -1.0 / 11.0);
    f64 p67 = c_fma( 1.0 / 17.0, u, -1.0 / 15.0);
    f64 p89 = c_fma( 1.0 / 21.0, u, -1.0 / 19.0);
    f64 p03 = c_fma(p23, u2, p01);
    f64 p47 = c_fma(p67, u2, p45);
    f64 p8a = c_fma(-1.0 / 23.0, u2, p89);
    f64 p   = c_fma(u4, c_fma(u4, p8a, p47), p03);
    f64 r   = base + c_fma(t * u, p, t);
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
    if (PBRT_UNLIKELY(y == 0.0f)) {
        if ((f32_to_u32(x) >> 31) != 0)
            return c_copysignf(PBRT_PI, y);
        return y;
    }
    if (PBRT_UNLIKELY(x == 0.0f))
        return c_copysignf(PBRT_PI_OVER_2, y);
    if (PBRT_UNLIKELY(c_isinff(x) || c_isinff(y))) {
        if (c_isinff(x) && c_isinff(y))
            return c_copysignf((x < 0.0f) ? (0.75f * PBRT_PI) : (0.25f * PBRT_PI), y);
        if (c_isinff(x))
            return (x < 0.0f) ? c_copysignf(PBRT_PI, y) : c_copysignf(0.0f, y);
        return c_copysignf(PBRT_PI_OVER_2, y);
    }
    if (x > 0.0f) return (f32)fast_atan_d_for_f32((f64)y / (f64)x);
    f64 a = fast_atan_d_for_f32((f64)y / (f64)x);
    return (f32)((y > 0.0f) ? (a + PBRT_PI_D) : (a - PBRT_PI_D));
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

PBRT_INLINE f32 fast_exp2_from_f64(f64 xd) {
    f64 kf = c_rint(xd * 64.0);
    i64 k  = (i64)kf;
    f64 r  = (xd - kf * 0.015625) * 0x1.62e42fefa39efp-1;
    u64 j  = (u64)k & 63u;
    i64 m  = k >> 6;
    f64 scale = u64_to_f64(f64_to_u64(EXP2F_TAB[j]) + ((u64)m << 52));
    f64 r2 = r * r;
    f64 p  = c_fma(r2, c_fma(r2, 1.0 / 24.0, c_fma(r, 1.0 / 6.0, 0.5)), 1.0 + r);
    return (f32)(scale * p);
}

f32 c_expf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    if (PBRT_UNLIKELY(x >  88.72283905f)) return PBRT_INF;
    if (PBRT_UNLIKELY(x < -103.972077f)) return 0.0f;
    f64 xd = (f64)x;
    f64 kf = c_rint(xd * 0x1.71547652b82fep+6);
    i64 k  = (i64)kf;
    f64 r  = c_fma(-kf, 0x1.62e42fefa39efp-7, xd);
    u64 j  = (u64)k & 63u;
    i64 m  = k >> 6;
    f64 scale = u64_to_f64(f64_to_u64(EXP2F_TAB[j]) + ((u64)m << 52));
    f64 r2 = r * r;
    f64 p  = c_fma(r2, c_fma(r2, 1.0 / 24.0, c_fma(r, 1.0 / 6.0, 0.5)), 1.0 + r);
    return (f32)(scale * p);
}

f32 c_exp2f(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    if (PBRT_UNLIKELY(x >  128.0f)) return PBRT_INF;
    if (PBRT_UNLIKELY(x < -150.0f)) return 0.0f;
    return fast_exp2_from_f64((f64)x);
}

PBRT_INLINE f64 fast_log_d_for_f32(f32 x) {
    i32 e_bias = 0;
    if (PBRT_UNLIKELY(x < 0x1p-126f)) {
        x *= 0x1p24f;
        e_bias = -24;
    }
    u32 u = f32_to_u32(x);
    u32 tmp = u - 0x3f330000u;
    i32 e = ((i32)tmp >> 23) + e_bias;
    u32 i = (tmp >> 16) & 0x7Fu;
    f64 m = (f64)u32_to_f32((tmp & 0x007FFFFFu) + 0x3f330000u);
    f64 r = c_fma(m, LOGF_INVC[i], -1.0);
    f64 r2 = r * r;
    f64 p = c_fma(r2, c_fma(r, 0.2, -0.25), c_fma(r, 1.0 / 3.0, -0.5));
    f64 log1pr = c_fma(r2, p, r);
    return c_fma((f64)e, 0x1.62e42fefa39efp-1, LOGF_LOGC[i] + log1pr);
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
    return (f32)(fast_log_d_for_f32(x) * 0x1.71547652b82fep+0);
}

f32 c_log10f(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < 0.0f)) return PBRT_NAN;
    if (PBRT_UNLIKELY(x == 0.0f)) return -PBRT_INF;
    if (PBRT_UNLIKELY(c_isinff(x))) return PBRT_INF;
    return (f32)(fast_log_d_for_f32(x) * 0.43429448190325182765);
}
f32 c_expm1f(f32 x)         { return (f32)c_expm1((f64)x); }
f32 c_log1pf(f32 x)         { return (f32)c_log1p((f64)x); }
f32 c_powf(f32 x, f32 y) {
    if (PBRT_LIKELY(x > 0.0f && c_isfinitef(x) && c_isfinitef(y))) {
        if (y == 0.0f || x == 1.0f) return 1.0f;
        if (y == 1.0f) return x;
        if (y == 2.0f) return x * x;
        if (y == 0.5f) return c_sqrtf(x);
        f64 p = (f64)y * (fast_log_d_for_f32(x) * 0x1.71547652b82fep+0);
        if (PBRT_UNLIKELY(p > 128.0)) return PBRT_INF;
        if (PBRT_UNLIKELY(p < -150.0)) return 0.0f;
        return fast_exp2_from_f64(p);
    }
    return (f32)c_pow((f64)x, (f64)y);
}
f32 c_cbrtf(f32 x)          { return (f32)c_cbrt((f64)x); }
f32 c_erff(f32 x)           { return (f32)c_erf((f64)x); }
f32 c_erfcf(f32 x)          { return (f32)c_erfc((f64)x); }
f32 c_erfinvf(f32 x)        { return (f32)c_erfinv((f64)x); }
f32 c_sinhf(f32 x)          { return (f32)c_sinh((f64)x); }
f32 c_coshf(f32 x)          { return (f32)c_cosh((f64)x); }
f32 c_tanhf(f32 x)          { return (f32)c_tanh((f64)x); }
f32 c_atanhf(f32 x) {
    f32 a = c_fabsf(x);
    if (a < 0x1p-12f) return x;  // The cubic correction rounds away, including signed zero.
    if (a > 1.0f) return PBRT_NAN;
    if (a == 1.0f) return c_copysignf(PBRT_INF, x);
    // Form the log1p argument in float without subtracting two nearly equal
    // numbers. As in the other f32 libm wrappers only the log kernel is wide.
    f32 twice = 2.0f * a;
    f32 delta = a < 0.5f ? twice + (twice * a) / (1.0f - a) : twice / (1.0f - a);
    f32 value = 0.5f * (f32)c_log(1.0 + (f64)delta);
    return c_copysignf(value, x);
}
f32 c_hypotf(f32 x, f32 y) {
    if (PBRT_UNLIKELY(c_isinff(x) || c_isinff(y))) return PBRT_INF;
    if (PBRT_UNLIKELY(c_isnanf(x) || c_isnanf(y))) return PBRT_NAN;
    f64 a = (f64)x, b = (f64)y;
    return (f32)c_sqrt(a * a + b * b);
}
f64 c_hypot(f64 x, f64 y) {
    f64 a = c_fabs(x), b = c_fabs(y);
    if (c_isinf(a) || c_isinf(b)) return PBRT_INF_D;
    if (c_isnan(a) || c_isnan(b)) return PBRT_NAN_D;
    if (a < b) { f64 t = a; a = b; b = t; }
    if (a == 0.0) return 0.0;
    f64 r = b / a;
    return a * c_sqrt(1.0 + r * r);
}
