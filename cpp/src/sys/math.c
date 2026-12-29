// Freestanding binary64 and binary32 math for pbrt-cpp.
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
        // Keep at least 54 bits of scaling for the last step. Rounding
        // to a subnormal twice can move a restored hit by one ULP.
        x *= 0x1p-969;
        exp += 969;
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
#include "../../../data/math/angles64.h"
#include "asin_f64.inc"
#include "../../../data/math/log64.h"

// For a small residual, evaluate sin(a + b) as a + ((sin(a) - a) +
// b * (1 - a^2/2)). Preserve the CPU rounding of the two products. Even
// the last bit can change a shadow transmittance sample seeded from a ray.
static f64 small_sine(f64 a, f64 b) {
    f64 v = a * a;
    f64 p = -0x1.ade01cca07f23p-26;
    p = c_fma(v, p,  0x1.71de27bb45a58p-19);
    p = c_fma(v, p, -0x1.a01a019db094dp-13);
    p = c_fma(v, p,  0x1.1111111110ecep-7);
    p = c_fma(v, p, -0x1.5555555555555p-3);
    return a + c_fma(v, c_fma(a, p, -0.5 * b), b);
}

// The table holds sin and cos at multiples of 1/128, each split into two
// doubles. Rotate by the residual h + e, where |h| <= 1/256. Linearize
// (sin(h)-h)/h^3 and (1-cos(h)-h^2/2)/h^4 in z = h^2 around z = 3e-6.
static void sampling_sincos(f64 x, f64 *s, f64 *c) {
    const f64 s3 = -1. / 6 + 9e-12 / 5040, s5 = 1. / 120 - 6e-6 / 5040;
    const f64 c4 = -1. / 24 + 9e-12 / 40320, c6 = 1. / 720 - 6e-6 / 40320;
    f64 a = x, b = 0;
    i32 q = 0;
    if (c_fabs(x) >= 0x1.368fdp+1) {
        q = reduce_pi2(x, &a, &b);
    } else if (c_fabs(x) >= 0x1.b6p-1) {
        q = x < 0 ? 3 : 1;
        f64 hi = x - c_copysign(0x1.921fb54442d18p0, x);
        f64 lo = -c_copysign(0x1.1a62633145c07p-54, x);
        a = hi + lo;
        b = (hi - a) + lo;
    }

    f64 u = c_fabs(a), e = a < 0 ? -b : b;
    i32 k = (i32)c_rint(u * 128);
    const f64 *r = phases[k];
    f64 h = u - k * 0x1p-7, z = h * h;
    f64 sn;
    if (u < 0.126) {
        sn = small_sine(u, e);
    } else {
        f64 st = h + c_fma(h * z, c_fma(z, s5, s3), e);
        f64 ct = c_fma(h, e, z * c_fma(z, c_fma(z, c6, c4), 0.5));
        f64 tail = c_fma(-r[0], ct, c_fma(st, r[3], r[1]));
        sn = r[0] + c_fma(st, r[2], tail);
    }
    sn = c_copysign(sn, a);
    h += e;
    z = h * h;
    f64 st = c_fma(h * z, c_fma(z, s5, s3), h);
    f64 ct = z * c_fma(z, c_fma(z, c6, c4), 0.5);
    f64 tail = c_fma(-r[2], ct, c_fma(-st, r[1], r[3]));
    f64 cs = r[2] + c_fma(-st, r[0], tail);
    *s = (q & 2 ? -1 : 1) * (q & 1 ? cs : sn);
    *c = ((q + 1) & 2 ? -1 : 1) * (q & 1 ? sn : cs);
}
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
        sampling_sincos(x, s, c);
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
    if (!c_isfinite(x))
        return PBRT_NAN_D;
    if (c_fabs(x) < 0x1p-27)
        return x;

    f64 a = x, b = 0;
    i32 q = c_fabs(x) > 0x1.921fb54442d18p-1 ? reduce_pi2(x, &a, &b) : 0;
    f64 z = a * a, dz = c_fma(a, a, -z) + 2 * a * b;

    // Lambert's continued fraction a/(1 - z/(3 - ... - z/19)).
    // The numerator and denominator polynomials both follow
    // P(n) = (2n + 1) P(n-1) - z P(n-2). Carry the low parts through
    // division so rounding two independent trig functions cannot move a texel.
    static const f64 num[] = {654729075., -91891800., 2837835., -25740., 55.};
    static const f64 den[] = {654729075., -310134825., 18918900., -315315., 1485.};
    f64 p = num[4], d = den[4] - z, pe = 0, de = 0;
    for (int i = 3; i >= 0; --i) {
        f64 pn = c_fma(z, p, num[i]), dn = c_fma(z, d, den[i]);
        pe = c_fma(z, p, num[i] - pn) + (dz * p + z * pe);
        de = c_fma(z, d, den[i] - dn) + (dz * d + z * de);
        p = pn;
        d = dn;
    }
    f64 n = a * p, ne = c_fma(a, p, -n) + (a * pe + b * p);
    if (q & 1) {
        f64 y = -d / n;
        return y + (c_fma(-y, n, -d) - (de + y * ne)) / n;
    }
    f64 y = n / d;
    return y + (c_fma(-y, d, n) + (ne - y * de)) / d;
}

// High/low parts of atan(k / 16). Compute each entry by five half-angle
// reductions followed by the alternating series, then split at 53 bits.
static const f64 atan_grid[17][2] = {
    {0x0.0p+0, 0x0.0p+0},
    {0x1.ff55bb72cfdeap-5, -0x1.c934d86d23f1dp-60},
    {0x1.fd5ba9aac2f6ep-4, -0x1.cd37686760c17p-59},
    {0x1.7b97b4bce5b02p-3, 0x1.347b0b4f881cap-58},
    {0x1.f5b75f92c80ddp-3, 0x1.8ab6e3cf7afbdp-57},
    {0x1.362773707ebccp-2, -0x1.963a544b672d8p-57},
    {0x1.6f61941e4def1p-2, -0x1.c63aae6f6e918p-56},
    {0x1.a64eec3cc23fdp-2, -0x1.24dec1b50b7ffp-56},
    {0x1.dac670561bb4fp-2, 0x1.a2b7f222f65e2p-56},
    {0x1.0657e94db30d0p-1, -0x1.d5b495f6349e6p-56},
    {0x1.1e00babdefeb4p-1, -0x1.928df287a668fp-58},
    {0x1.345f01cce37bbp-1, 0x1.1021137c71102p-55},
    {0x1.4978fa3269ee1p-1, 0x1.2419a87f2a458p-56},
    {0x1.5d58987169b18p-1, 0x1.0028e4bc5e7cap-57},
    {0x1.700a7c5784634p-1, -0x1.8c34d25aadef6p-56},
    {0x1.819d0b7158a4dp-1, -0x1.bf76229d3b917p-56},
    {0x1.921fb54442d18p-1, 0x1.1a62633145c07p-55},
};

// Return the first- or second-quadrant angle for a nonnegative ordinate.
// Carry a possible correction from the square root in asin or acos.
static f64 positive_angle(f64 y, f64 x, f64 correction) {
    f64 ax = c_fabs(x);
    bool swap = y > ax;
    f64 a = swap ? ax : y, b = swap ? y : ax;
    if (PBRT_UNLIKELY(b < 0x1p-900)) {
        a *= 0x1p900;
        b *= 0x1p900;
    }

    // Keep the quotient residual so rounding y/x does not round the angle.
    f64 q = a / b;
    f64 qlo = c_fma(-q, b, a) / b;
    int k = (int)c_rint(q * 16);
    f64 anchor = k * 0x1p-4;
    f64 den = c_fma(q, anchor, 1);
    f64 denlo = c_fma(q, anchor, 1 - den);
    f64 num = q - anchor;
    f64 t = num / den;
    f64 tail = (c_fma(-t, den, num) - t * denlo) / den;
    tail += qlo / (1 + q * q);

    // atan(q) - atan(anchor) = atan(t), with |t| <= 1/32.
    f64 z = t * t;
    f64 p = c_fma(z, 1. / 13, -1. / 11);
    p = c_fma(z, p, 1. / 9);
    p = c_fma(z, p, -1. / 7);
    p = c_fma(z, p, 1. / 5);
    p = c_fma(z, p, -1. / 3);
    tail = c_fma(z * t, p, tail);

    // Add the quadrant and the table entry without losing the low parts.
    int turns = swap ? 1 : (x < 0 ? 2 : 0);
    f64 hi = turns * 0x1.921fb54442d18p+0;
    f64 lo = turns * 0x1.1a62633145c07p-54;
    f64 base = atan_grid[k][0], base_lo = atan_grid[k][1];
    if (swap != (x < 0)) {
        base = -base;
        base_lo = -base_lo;
        t = -t;
        tail = -tail;
    }
    f64 center = hi + base;
    lo += ((hi - center) + base) + base_lo;
    f64 angle = center + t;
    lo += (center - angle) + t;
    return angle + ((tail + correction) + lo);
}

f64 c_atan(f64 x) {
    if (PBRT_UNLIKELY(c_isnan(x))) return x;
    if (PBRT_UNLIKELY(c_isinf(x))) return c_copysign(.5 * PBRT_PI_D, x);
    return c_copysign(positive_angle(c_fabs(x), 1, 0), x);
}

#ifdef PBRT_FLOAT_AS_DOUBLE
// In double precision, a one-ULP change in azimuth can change the next
// intersection. Match the CPU sampling reduction and its rounding points.
// Each row contains the slope, the aligned angle, and five coefficients.
// See tools/gen_atan2_f64.py for the minimax fit and alignment procedure.
static const f64 azimuth[241][7] = {
#include "atan2_f64.inc"
};

// Finite nonzero arguments, y > 0. Reduce to a slope in [0,1], carrying
// the division residual and the low part of the quadrant offset.
static f64 sampling_atan2(f64 y, f64 x) {
    f64 ax = c_fabs(x);
    bool swap = y > ax;
    f64 a = swap ? ax : y, b = swap ? y : ax;
    if (PBRT_UNLIKELY(b < 0x1p-900)) {
        a *= 0x1p900;
        b *= 0x1p900;
    }
    f64 q = a / b;
    int turns = swap ? 1 : (x < 0 ? 2 : 0);
    if (q < 0x1p-57 && !turns) return q;
    f64 qlo = c_fma(-q, b, a) / b;
    f64 sign = swap != (x < 0) ? -1. : 1.;
    f64 hi = sign * turns * 0x1.921fb54442d18p+0;
    f64 lo = sign * turns * 0x1.1a62633145c07p-54;
    if (q < .0625) {
        // Degree-six minimax fit to atan(sqrt(z))/sqrt(z) on [0, 1/256].
        f64 z = q * q;
        f64 p = 0x1.375f08b31cca2p-4;
        p = c_fma(z, p, -0x1.7458022b13c28p-4);
        p = c_fma(z, p,  0x1.c71c6e5129a3bp-4);
        p = c_fma(z, p, -0x1.24924923f7603p-3);
        p = c_fma(z, p,  0x1.99999999997fdp-3);
        p = c_fma(z, p, -0x1.5555555555555p-2);
        if (!turns) return q + c_fma(q * z, p, qlo);
        f64 center = hi + q, err = (hi - center) + q;
        return sign * (center + (err + ((q * z) * p + (lo + qlo))));
    }

    int k = (int)c_rint(q * 256);
    const f64 *r = azimuth[k - 16];
    f64 d = q - r[0], e = d + qlo;
    f64 p = c_fma(e, c_fma(e, c_fma(e, r[6], r[5]), r[4]), r[3]);
    if (!turns) {
        f64 tail = (d - e) + qlo;
        return r[1] + c_fma(e, r[2], (e * e) * p + tail * r[2]);
    }
    // The aligned angle adds exactly to either high quadrant offset.
    return sign * ((hi + r[1]) + c_fma(e, c_fma(e, p, r[2]), lo));
}
#endif

f64 c_atan2(f64 y, f64 x) {
    if (c_isnan(x) || c_isnan(y)) return PBRT_NAN_D;
    if (y == 0) return f64_to_u64(x) >> 63 ? c_copysign(PBRT_PI_D, y) : y;
    if (x == 0) return c_copysign(.5 * PBRT_PI_D, y);
    if (c_isinf(x)) {
        f64 v = c_isinf(y) ? (x < 0 ? .75 : .25) * PBRT_PI_D
                           : (x < 0 ? PBRT_PI_D : 0);
        return c_copysign(v, y);
    }
    if (c_isinf(y)) return c_copysign(.5 * PBRT_PI_D, y);
#ifdef PBRT_FLOAT_AS_DOUBLE
    return c_copysign(sampling_atan2(c_fabs(y), x), y);
#else
    return c_copysign(positive_angle(c_fabs(y), x, 0), y);
#endif
}

PBRT_INLINE f64 asin_remainder(f64 z) {
    // One-sided minimax fit of asin(x)/x - 1 on [0, 1/8].
    // For z = x^2, asin(x)/x - 1 - z*p(z) touches zero at three
    // interior minima and has four equal maxima before rounding.
    f64 p = 0x1.292d80f453c72p-6;
    p = c_fma(z, p, 0x1.6e442c822d419p-6);
    p = c_fma(z, p, 0x1.f1c7e04f4ad99p-6);
    p = c_fma(z, p, 0x1.6db6dae42c0e4p-5);
    p = c_fma(z, p, 0x1.333333336127dp-4);
    return c_fma(z, p, 0x1.55555555554f9p-3);
}

PBRT_INLINE f64 inverse_chord(f64 x, bool cosine) {
    constexpr f64 half_pi = 0x1.921fb54442d18p+0;
    constexpr f64 low = 0x1.1a62633145c07p-54;
    f64 a = c_fabs(x);
    if (!(a <= 1)) return PBRT_NAN_D;
    if (a == 1)
        return cosine ? (x < 0 ? PBRT_PI_D : 0) : c_copysign(half_pi, x);

    if (a < .125) {
        f64 z = x * x, p = asin_remainder(z);
        if (!cosine) return c_fma(z * x, p, x);
        f64 hi = half_pi - x;
        f64 lo = ((half_pi - hi) - x) + low;
        return hi + c_fma(-z * x, p, lo);
    }
    if (a >= .96875) {
        // Half-angle reduction keeps sqrt(z) at most 1/8. Carry the root
        // residual into the low part before subtracting the angle.
        f64 z = .5 * (1 - a), h = c_sqrt(z);
        f64 w = c_fma(-h, h, z) / (2 * h);
        f64 r = z * asin_remainder(z);
        if (cosine && x > 0) return 2 * (h + (h * r + w));
        f64 t = cosine ? h : 2 * h;
        f64 hi = half_pi - t;
        f64 lo = (half_pi - hi) - t;
        if (cosine) return 2 * (hi + (lo - ((w - low) + h * r)));
        f64 tail = c_fma(h, r, w - .5 * low);
        return c_copysign(hi + (lo - 2 * tail), x);
    }

#ifdef PBRT_FLOAT_AS_DOUBLE
    // Minimax on the sampling grid. Keep the low part of the half-chord
    // angle through the final subtraction from pi/2 for acos.
    int n = (int)(a * 256);
    const f64 *r = chord_fit[n - 32];
    f64 d = a - (n + .5) * 0x1p-8, p = r[11];
    for (int i = 10; i >= 3; --i)
        p = c_fma(p, d, r[i]);
    f64 tail = c_fma(d, r[2], c_fma(d * d, p, r[1]));
    if (!cosine) return c_copysign(r[0] + tail, x);
    f64 center = c_copysign(r[0], x);
    f64 hi = half_pi - center;
    f64 lo = ((half_pi - hi) - center) + low;
    return hi + (lo - (x < 0 ? -tail : tail));
#else
    // The binary32 build omits the large double-precision sampling table.
    f64 z = c_fma(-x, x, 1), u = 1 - z;
    f64 zlo = c_fma(-x, x, u) + ((1 - u) - z);
    f64 s = c_sqrt(z);
    f64 delta = (c_fma(-s, s, z) + zlo) / (2 * s);
    if (cosine) return positive_angle(s, x, x * delta);
    return c_copysign(positive_angle(a, s, -a * delta), x);
#endif
}

f64 c_asin(f64 x) {
    return inverse_chord(x, false);
}

f64 c_acos(f64 x) {
    return inverse_chord(x, true);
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

// Double exponential adapted from Arm optimized-routines v23.01
// (math/exp.c and math/exp_data.c), Copyright (c) 2018-2019 Arm Limited.
// MIT license, see LICENSES/Arm-optimized-routines.txt.
// Each row gives the relative tail and the high bits of 2^(j/128),
// with j/128 subtracted from the high exponent for the scale below.
static constexpr u64 exp_scale[128][2] = {
    {0x0ull, 0x3ff0000000000000ull},
    {0x3c9b3b4f1a88bf6eull, 0x3feff63da9fb3335ull},
    {0xbc7160139cd8dc5dull, 0x3fefec9a3e778061ull},
    {0xbc905e7a108766d1ull, 0x3fefe315e86e7f85ull},
    {0x3c8cd2523567f613ull, 0x3fefd9b0d3158574ull},
    {0xbc8bce8023f98efaull, 0x3fefd06b29ddf6deull},
    {0x3c60f74e61e6c861ull, 0x3fefc74518759bc8ull},
    {0x3c90a3e45b33d399ull, 0x3fefbe3ecac6f383ull},
    {0x3c979aa65d837b6dull, 0x3fefb5586cf9890full},
    {0x3c8eb51a92fdeffcull, 0x3fefac922b7247f7ull},
    {0x3c3ebe3d702f9cd1ull, 0x3fefa3ec32d3d1a2ull},
    {0xbc6a033489906e0bull, 0x3fef9b66affed31bull},
    {0xbc9556522a2fbd0eull, 0x3fef9301d0125b51ull},
    {0xbc5080ef8c4eea55ull, 0x3fef8abdc06c31ccull},
    {0xbc91c923b9d5f416ull, 0x3fef829aaea92de0ull},
    {0x3c80d3e3e95c55afull, 0x3fef7a98c8a58e51ull},
    {0xbc801b15eaa59348ull, 0x3fef72b83c7d517bull},
    {0xbc8f1ff055de323dull, 0x3fef6af9388c8deaull},
    {0x3c8b898c3f1353bfull, 0x3fef635beb6fcb75ull},
    {0xbc96d99c7611eb26ull, 0x3fef5be084045cd4ull},
    {0x3c9aecf73e3a2f60ull, 0x3fef54873168b9aaull},
    {0xbc8fe782cb86389dull, 0x3fef4d5022fcd91dull},
    {0x3c8a6f4144a6c38dull, 0x3fef463b88628cd6ull},
    {0x3c807a05b0e4047dull, 0x3fef3f49917ddc96ull},
    {0x3c968efde3a8a894ull, 0x3fef387a6e756238ull},
    {0x3c875e18f274487dull, 0x3fef31ce4fb2a63full},
    {0x3c80472b981fe7f2ull, 0x3fef2b4565e27cddull},
    {0xbc96b87b3f71085eull, 0x3fef24dfe1f56381ull},
    {0x3c82f7e16d09ab31ull, 0x3fef1e9df51fdee1ull},
    {0xbc3d219b1a6fbffaull, 0x3fef187fd0dad990ull},
    {0x3c8b3782720c0ab4ull, 0x3fef1285a6e4030bull},
    {0x3c6e149289cecb8full, 0x3fef0cafa93e2f56ull},
    {0x3c834d754db0abb6ull, 0x3fef06fe0a31b715ull},
    {0x3c864201e2ac744cull, 0x3fef0170fc4cd831ull},
    {0x3c8fdd395dd3f84aull, 0x3feefc08b26416ffull},
    {0xbc86a3803b8e5b04ull, 0x3feef6c55f929ff1ull},
    {0xbc924aedcc4b5068ull, 0x3feef1a7373aa9cbull},
    {0xbc9907f81b512d8eull, 0x3feeecae6d05d866ull},
    {0xbc71d1e83e9436d2ull, 0x3feee7db34e59ff7ull},
    {0xbc991919b3ce1b15ull, 0x3feee32dc313a8e5ull},
    {0x3c859f48a72a4c6dull, 0x3feedea64c123422ull},
    {0xbc9312607a28698aull, 0x3feeda4504ac801cull},
    {0xbc58a78f4817895bull, 0x3feed60a21f72e2aull},
    {0xbc7c2c9b67499a1bull, 0x3feed1f5d950a897ull},
    {0x3c4363ed60c2ac11ull, 0x3feece086061892dull},
    {0x3c9666093b0664efull, 0x3feeca41ed1d0057ull},
    {0x3c6ecce1daa10379ull, 0x3feec6a2b5c13cd0ull},
    {0x3c93ff8e3f0f1230ull, 0x3feec32af0d7d3deull},
    {0x3c7690cebb7aafb0ull, 0x3feebfdad5362a27ull},
    {0x3c931dbdeb54e077ull, 0x3feebcb299fddd0dull},
    {0xbc8f94340071a38eull, 0x3feeb9b2769d2ca7ull},
    {0xbc87deccdc93a349ull, 0x3feeb6daa2cf6642ull},
    {0xbc78dec6bd0f385full, 0x3feeb42b569d4f82ull},
    {0xbc861246ec7b5cf6ull, 0x3feeb1a4ca5d920full},
    {0x3c93350518fdd78eull, 0x3feeaf4736b527daull},
    {0x3c7b98b72f8a9b05ull, 0x3feead12d497c7fdull},
    {0x3c9063e1e21c5409ull, 0x3feeab07dd485429ull},
    {0x3c34c7855019c6eaull, 0x3feea9268a5946b7ull},
    {0x3c9432e62b64c035ull, 0x3feea76f15ad2148ull},
    {0xbc8ce44a6199769full, 0x3feea5e1b976dc09ull},
    {0xbc8c33c53bef4da8ull, 0x3feea47eb03a5585ull},
    {0xbc845378892be9aeull, 0x3feea34634ccc320ull},
    {0xbc93cedd78565858ull, 0x3feea23882552225ull},
    {0x3c5710aa807e1964ull, 0x3feea155d44ca973ull},
    {0xbc93b3efbf5e2228ull, 0x3feea09e667f3bcdull},
    {0xbc6a12ad8734b982ull, 0x3feea012750bdabfull},
    {0xbc6367efb86da9eeull, 0x3fee9fb23c651a2full},
    {0xbc80dc3d54e08851ull, 0x3fee9f7df9519484ull},
    {0xbc781f647e5a3ecfull, 0x3fee9f75e8ec5f74ull},
    {0xbc86ee4ac08b7db0ull, 0x3fee9f9a48a58174ull},
    {0xbc8619321e55e68aull, 0x3fee9feb564267c9ull},
    {0x3c909ccb5e09d4d3ull, 0x3feea0694fde5d3full},
    {0xbc7b32dcb94da51dull, 0x3feea11473eb0187ull},
    {0x3c94ecfd5467c06bull, 0x3feea1ed0130c132ull},
    {0x3c65ebe1abd66c55ull, 0x3feea2f336cf4e62ull},
    {0xbc88a1c52fb3cf42ull, 0x3feea427543e1a12ull},
    {0xbc9369b6f13b3734ull, 0x3feea589994cce13ull},
    {0xbc805e843a19ff1eull, 0x3feea71a4623c7adull},
    {0xbc94d450d872576eull, 0x3feea8d99b4492edull},
    {0x3c90ad675b0e8a00ull, 0x3feeaac7d98a6699ull},
    {0x3c8db72fc1f0eab4ull, 0x3feeace5422aa0dbull},
    {0xbc65b6609cc5e7ffull, 0x3feeaf3216b5448cull},
    {0x3c7bf68359f35f44ull, 0x3feeb1ae99157736ull},
    {0xbc93091fa71e3d83ull, 0x3feeb45b0b91ffc6ull},
    {0xbc5da9b88b6c1e29ull, 0x3feeb737b0cdc5e5ull},
    {0xbc6c23f97c90b959ull, 0x3feeba44cbc8520full},
    {0xbc92434322f4f9aaull, 0x3feebd829fde4e50ull},
    {0xbc85ca6cd7668e4bull, 0x3feec0f170ca07baull},
    {0x3c71affc2b91ce27ull, 0x3feec49182a3f090ull},
    {0x3c6dd235e10a73bbull, 0x3feec86319e32323ull},
    {0xbc87c50422622263ull, 0x3feecc667b5de565ull},
    {0x3c8b1c86e3e231d5ull, 0x3feed09bec4a2d33ull},
    {0xbc91bbd1d3bcbb15ull, 0x3feed503b23e255dull},
    {0x3c90cc319cee31d2ull, 0x3feed99e1330b358ull},
    {0x3c8469846e735ab3ull, 0x3feede6b5579fdbfull},
    {0xbc82dfcd978e9db4ull, 0x3feee36bbfd3f37aull},
    {0x3c8c1a7792cb3387ull, 0x3feee89f995ad3adull},
    {0xbc907b8f4ad1d9faull, 0x3feeee07298db666ull},
    {0xbc55c3d956dcaebaull, 0x3feef3a2b84f15fbull},
    {0xbc90a40e3da6f640ull, 0x3feef9728de5593aull},
    {0xbc68d6f438ad9334ull, 0x3feeff76f2fb5e47ull},
    {0xbc91eee26b588a35ull, 0x3fef05b030a1064aull},
    {0x3c74ffd70a5fddcdull, 0x3fef0c1e904bc1d2ull},
    {0xbc91bdfbfa9298acull, 0x3fef12c25bd71e09ull},
    {0x3c736eae30af0cb3ull, 0x3fef199bdd85529cull},
    {0x3c8ee3325c9ffd94ull, 0x3fef20ab5fffd07aull},
    {0x3c84e08fd10959acull, 0x3fef27f12e57d14bull},
    {0x3c63cdaf384e1a67ull, 0x3fef2f6d9406e7b5ull},
    {0x3c676b2c6c921968ull, 0x3fef3720dcef9069ull},
    {0xbc808a1883ccb5d2ull, 0x3fef3f0b555dc3faull},
    {0xbc8fad5d3ffffa6full, 0x3fef472d4a07897cull},
    {0xbc900dae3875a949ull, 0x3fef4f87080d89f2ull},
    {0x3c74a385a63d07a7ull, 0x3fef5818dcfba487ull},
    {0xbc82919e2040220full, 0x3fef60e316c98398ull},
    {0x3c8e5a50d5c192acull, 0x3fef69e603db3285ull},
    {0x3c843a59ac016b4bull, 0x3fef7321f301b460ull},
    {0xbc82d52107b43e1full, 0x3fef7c97337b9b5full},
    {0xbc892ab93b470dc9ull, 0x3fef864614f5a129ull},
    {0x3c74b604603a88d3ull, 0x3fef902ee78b3ff6ull},
    {0x3c83c5ec519d7271ull, 0x3fef9a51fbc74c83ull},
    {0xbc8ff7128fd391f0ull, 0x3fefa4afa2a490daull},
    {0xbc8dae98e223747dull, 0x3fefaf482d8e67f1ull},
    {0x3c8ec3bc41aa2008ull, 0x3fefba1bee615a27ull},
    {0x3c842b94c3a9eb32ull, 0x3fefc52b376bba97ull},
    {0x3c8a64a931d185eeull, 0x3fefd0765b6e4540ull},
    {0xbc8e37bae43be3edull, 0x3fefdbfdad9cbe14ull},
    {0x3c77893b4d91cd9dull, 0x3fefe7c1819e90d8ull},
    {0x3c5305c14160cc89ull, 0x3feff3c22b8f71f1ull},
};

f64 c_exp(f64 x) {
    if (PBRT_UNLIKELY(c_isnan(x))) return x;
    if (PBRT_UNLIKELY(x > 710.0)) return PBRT_INF_D;
    if (PBRT_UNLIKELY(x < -746.0)) return 0.0;
    if (c_fabs(x) < 0x1p-54) return 1.0 + x;

    // x = k (log(2) / 128) + r. Keep the low bits of k for the table.
    f64 shifted = c_fma(x, 0x1.71547652b82fep+7, 0x1.8p52);
    f64 k = shifted - 0x1.8p52;
    f64 r = c_fma(k, -0x1.62e42fefa0000p-8, x);
    r = c_fma(k, -0x1.cf79abc9e3b3ap-47, r);
    u64 bits = f64_to_u64(shifted);
    const u64 *row = exp_scale[bits & 127];
    f64 tail = u64_to_f64(row[0]);
    u64 hi = row[1] + (bits << 45);

    // Approximate exp(r) - 1 and include the table residual.
    f64 r2 = r * r;
    f64 a = c_fma(r, 0x1.555555555543cp-3, 0x1.ffffffffffdbdp-2);
    f64 b = c_fma(r, 0x1.1111167a4d017p-7, 0x1.55555cf172b91p-5);
    f64 delta = c_fma(r2 * r2, b, c_fma(r2, a, tail + r));
    if (PBRT_UNLIKELY(x >= 512.0)) {
        f64 scale = u64_to_f64(hi - (1009ull << 52));
        return 0x1p1009 * c_fma(scale, delta, scale);
    }
    if (PBRT_UNLIKELY(x <= -512.0)) {
        f64 scale = u64_to_f64(hi + (1022ull << 52));
        f64 correction = scale * delta;
        f64 y = scale + correction;
        if (y < 1.0) {
            // Round at the subnormal spacing before applying the exponent.
            f64 error = (scale - y) + correction;
            f64 sum = 1.0 + y;
            y = (sum + (((1.0 - sum) + y) + error)) - 1.0;
        }
        return 0x1p-1022 * y;
    }
    f64 scale = u64_to_f64(hi);
    return c_fma(scale, delta, scale);
}

// fdlibm reduction. Evaluate expm1 before forming the hyperbolic functions
// used for hair scattering and visible-wavelength sampling.
static f64 expm1_d(f64 x) {
    f64 ax = c_fabs(x);
    if (ax < 0x1p-54) return x;
    if (ax >= 39.) return c_exp(x) - 1;

    // x = k * log(2) + r + correction, |r| <= log(2)/2.
    i32 k = (i32)c_rint(x * 0x1.71547652b82fep+0);
    f64 hi = x - k * 6.93147180369123816490e-01;
    f64 lo = k * 1.90821492927058770002e-10;
    f64 r = hi - lo, correction = (hi - r) - lo;
    f64 h = r * 0.5, q = r * h, q2 = q * q;
    f64 a = c_fma(q, -3.33333333333331316428e-02, 1);
    f64 b = c_fma(q, -7.93650757867487942473e-05, 1.58730158725481460165e-03);
    f64 c = c_fma(q, -2.01099218183624371326e-07, 4.00821782732936239552e-06);
    f64 p = c_fma(q2 * q2, c, c_fma(q2, b, a));
    f64 t = c_fma(-p, h, 3);
    f64 e = q * ((p - t) / c_fma(-r, t, 6));
    if (k == 0)
        return r - c_fma(r, e, -q);

    // Subtract one at the scale where it retains the significant bits.
    f64 err = c_fma(r, e - correction, -correction) - q;
    if (k == -1) return 0.5 * (r - err) - 0.5;
    if (k == 1) return r < -0.25 ? 2 * ((r + 0.5) - err) : 1 + 2 * (r - err);
    if (k < 0) return c_ldexp(1 + (r - err), k) - 1;
    f64 unit = c_ldexp(1, -k);
    f64 value = k < 20 ? (1 - unit) + (r - err) : 1 + (r - (err + unit));
    return c_ldexp(value, k);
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
    if (x >= 0x1p-1022) {
        // Arm optimized-routines v23.01, MIT (see data/math/Arm-LICENSE.txt).
        // Copyright (c) 2018-2019, Arm Limited.
        // Near one the leading log term is small; split t before subtracting t^2/2.
        if (x >= 0.9375 && x < 0x1.109p0) {
            f64 t = x - 1, r = t * t, q = r * t;
            const f64 *a = log_near_one;
            f64 p = c_fma(q, a[10], c_fma(r, a[9], c_fma(t, a[8], a[7])));
            f64 v = c_fma(q, p, c_fma(r, a[6], c_fma(t, a[5], a[4])));
            f64 y = c_fma(q, v, c_fma(r, a[3], c_fma(t, a[2], a[1])));
            f64 u = 0x1p27 * t, h = t + u - u, l = t - h;
            f64 d = -.5 * h * h, big = t + d, small = t - big + d;
            return big + c_fma(q, y, c_fma(-.5 * l, h + t, small));
        }
        // Split the quadratic term before combining the cubic remainder.
        // The order matters when log(x) is used to sample a free flight.
        u64 diff = f64_to_u64(x) - 0x3fe6000000000000ull;
        i32 k = (i32)((i64)diff >> 52);
        const f64 *row = log_centers[(diff >> 45) & 127];
        f64 m = u64_to_f64(f64_to_u64(x) - (diff & 0xfff0000000000000ull));
        f64 r = c_fma(m, row[0], -1), v = r * r;
        f64 base = c_fma(k, 0x1.62e42fefa3800p-1, row[1]);
        f64 hi = base + r, lo = c_fma(k, 0x1.ef35793c76730p-45, base - hi + r);
        f64 p = c_fma(r, log_poly[4], log_poly[3]);
        f64 q = c_fma(v, p, c_fma(r, log_poly[2], log_poly[1]));
        return hi + c_fma(r * v, q, c_fma(v, log_poly[0], lo));
    }
#endif
    f64 hi, lo;
    log_dd_d(x, &hi, &lo);
    return hi;
}

// fdlibm reduction (see LICENSES/fdlibm.txt). Keep the low bits lost when
// forming 1+x. A one-bit change to atanh can select a different wavelength.
static f64 log1p_d(f64 x) {
    if (c_isnan(x) || x < -1.0) return PBRT_NAN_D;
    if (x == -1.0) return -PBRT_INF_D;
    if (c_isinf(x)) return PBRT_INF_D;
    if (c_fabs(x) < 0x1p-54) return x;
    if (c_fabs(x) < 0x1p-29) return c_fma(-0.5, x * x, x);

    const f64 ln2hi = 6.93147180369123816490e-01, ln2lo = 1.90821492927058770002e-10;
    f64 f = x, err = 0;
    i32 k = 0;
    bool near_power = false;
    if (x >= 0x1.a827ap-2 || x <= -0x1.2bec4p-2) {
        f64 u = x < 0x1p53 ? 1 + x : x;
        u64 bits = f64_to_u64(u);
        k = (i32)(bits >> 52) - 1023;
        if (x < 0x1p53)
            err = (k > 0 ? 1 - (u - x) : x - (u - 1)) / u;
        u64 fraction = bits & 0xfffffffffffffull;
        u32 top = (u32)(fraction >> 32);
        bool shift = top >= 0x6a09e;
        k += shift;
        f = u64_to_f64(fraction | ((u64)(1023 - shift) << 52)) - 1;
        near_power = top == 0 || top > 0xffffc;
    }

    f64 h = 0.5 * f * f;
    f64 low = c_fma(k, ln2lo, err);
    if (near_power) {
        f64 r = h * c_fma(-2. / 3, f, 1);
        return c_fma(k, ln2hi, f - (r - low));
    }

    f64 u = f / (2 + f), z = u * u, z2 = z * z, z4 = z2 * z2;
    f64 p2 = c_fma(z, 2.857142874366239149e-01, 3.999999999940941908e-01);
    f64 p4 = c_fma(z, 1.818357216161805012e-01, 2.222219843214978396e-01);
    f64 p6 = c_fma(z, 1.479819860511658591e-01, 1.531383769920937332e-01);
    f64 r = c_fma(z, 6.666666666666735130e-01, z2 * p2);
    r = c_fma(z2 * z4, p6, c_fma(z4, p4, r));
    f64 tail = u * (h + r);
    return c_fma(k, ln2hi, f - (h - (tail + low)));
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

// fdlibm rational approximations, adapted from the C# port. See
// LICENSES/fdlibm.txt for the Sun Microsystems copyright and permission.
// Small changes to erf affect the inverse CDF used for MLT mutations.
// Keep the double pairwise sums and the float Horner steps distinct.
static constexpr f64 erf_pp[] = {
    1.28379167095512558561e-01, -3.25042107247001499370e-01, -2.84817495755985104766e-02,
    -5.77027029648944159157e-03, -2.37630166566501626084e-05,
};
static constexpr f64 erf_qq[] = {
    1.0, 3.97917223959155352819e-01, 6.50222499887672944485e-02,
    5.08130628187576562776e-03, 1.32494738004321644526e-04, -3.96022827877536812320e-06,
};
static constexpr f64 erf_pa[] = {
    -2.36211856075265944077e-03, 4.14856118683748331666e-01, -3.72207876035701323847e-01,
    3.18346619901161753674e-01, -1.10894694282396677476e-01, 3.54783043256182359371e-02,
    -2.16637559486879084300e-03,
};
static constexpr f64 erf_qa[] = {
    1.0, 1.06420880400844228286e-01, 5.40397917702171048937e-01,
    7.18286544141962662868e-02, 1.26171219808761642112e-01, 1.36370839120290507362e-02,
    1.19844998467991074170e-02,
};
static constexpr f64 erf_ra[] = {
    -9.86494403484714822705e-03, -6.93858572707181764372e-01, -1.05586262253232909814e+01,
    -6.23753324503260060396e+01, -1.62396669462573470355e+02, -1.84605092906711035994e+02,
    -8.12874355063065934246e+01, -9.81432934416914548592e+00,
};
static constexpr f64 erf_sa[] = {
    1.0, 1.96512716674392571292e+01, 1.37657754143519042600e+02,
    4.34565877475229228821e+02, 6.45387271733267880336e+02, 4.29008140027567833386e+02,
    1.08635005541779435134e+02, 6.57024977031928170135e+00, -6.04244152148580987438e-02,
};
static constexpr f64 erf_rb[] = {
    -9.86494292470009928597e-03, -7.99283237680523006574e-01, -1.77579549177547519889e+01,
    -1.60636384855821916062e+02, -6.37566443368389627722e+02, -1.02509513161107724954e+03,
    -4.83519191608651397019e+02,
};
static constexpr f64 erf_sb[] = {
    1.0, 3.03380607434824582924e+01, 3.25792512996573918826e+02,
    1.53672958608443695994e+03, 3.19985821950859553908e+03, 2.55305040643316442583e+03,
    4.74528541206955367215e+02, -2.24409524465858183362e+01,
};

PBRT_INLINE f64 erf_poly_d(f64 x, const f64 *p, int n) {
    f64 x2 = x * x, x4 = x2 * x2;
    f64 r = (p[0] + x * p[1]) + x2 * (p[2] + x * p[3]);
    r += x4 * (n == 5 ? p[4] : p[4] + x * p[5]);
    if (n >= 7)
        r += (x4 * x2) * (n == 7 ? p[6] : p[6] + x * p[7]);
    if (n == 9)
        r += (x4 * x4) * p[8];
    return r;
}

PBRT_INLINE f32 erf_poly_f(f32 x, const f64 *p, int n) {
    f32 r = (f32)p[--n];
    while (n > 0)
        r = (f32)p[--n] + x * r;
    return r;
}

#define ERF_POLY_D(x, p) erf_poly_d(x, erf_##p, ARRAY_LEN(erf_##p))
#define ERF_POLY_F(x, p) erf_poly_f(x, erf_##p, ARRAY_LEN(erf_##p))

// Evaluate erfc directly in the positive tail to avoid cancellation.
static f64 erf_d(f64 x, bool complement) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax < 0.84375) {
        if (ax < 0x1p-28) {
            constexpr f64 efx = 1.28379167095512586316e-01;
            f64 r = ax < 0x1p-1015 ? (16 * x + (16 * efx) * x) * 0.0625 : x + efx * x;
            return complement ? 1.0 - r : r;
        }
        f64 z = x * x;
        f64 corr = x * (ERF_POLY_D(z, pp) / ERF_POLY_D(z, qq));
        if (!complement) return x + corr;
        return x < 0.25 ? 1.0 - (x + corr) : 0.5 - ((x - 0.5) + corr);
    }
    if (ax < 1.25) {
        constexpr f64 erx = 8.45062911510467529297e-01;
        f64 s = ax - 1.0;
        f64 corr = ERF_POLY_D(s, pa) / ERF_POLY_D(s, qa);
        if (!complement) return c_copysign(erx + corr, x);
        return x < 0 ? 1.0 + (erx + corr) : (1.0 - erx) - corr;
    }
    if (ax >= 6 && (!complement || x < 0))
        return complement ? 2.0 : c_copysign(1.0, x);
    if (ax >= 28) return 0;
    f64 s = 1.0 / (ax * ax);
    f64 corr = ax < (complement ? 0x1.6db6dp+1 : 0x1.6db6ep+1)
                   ? ERF_POLY_D(s, ra) / ERF_POLY_D(s, sa)
                   : ERF_POLY_D(s, rb) / ERF_POLY_D(s, sb);
    // Split the square so the first exponent is exact.
    f64 z = u64_to_f64(f64_to_u64(ax) & 0xffffffff00000000ull);
    f64 tail = c_exp(-z * z - 0.5625) * c_exp((z - ax) * (z + ax) + corr) / ax;
    if (!complement) return c_copysign(1.0 - tail, x);
    return x < 0 ? 2.0 - tail : tail;
}

static f32 erf_f(f32 x, bool complement) {
    if (c_isnanf(x)) return x;
    f32 ax = c_fabsf(x);
    if (ax < 0.84375f) {
        if (ax < 0x1p-28f) {
            constexpr f32 efx = 1.2837916613e-01f;
            f32 r = ax < 0x1p-119f ? (16 * x + (16 * efx) * x) * 0.0625f : x + efx * x;
            return complement ? 1.f - r : r;
        }
        f32 z = x * x;
        f32 corr = x * (ERF_POLY_F(z, pp) / ERF_POLY_F(z, qq));
        if (!complement) return x + corr;
        return x < 0.25f ? 1.f - (x + corr) : 0.5f - ((x - 0.5f) + corr);
    }
    if (ax < 1.25f) {
        constexpr f32 erx = 8.4506291151e-01f;
        f32 s = ax - 1.f;
        f32 corr = ERF_POLY_F(s, pa) / ERF_POLY_F(s, qa);
        if (!complement) return c_copysignf(erx + corr, x);
        return x < 0 ? 1.f + (erx + corr) : (1.f - erx) - corr;
    }
    if (ax >= 6 && (!complement || x < 0))
        return complement ? 2.f : c_copysignf(1.f, x);
    if (ax >= 11) return 0;
    f32 s = 1.f / (ax * ax);
    f32 corr = f32_to_u32(ax) < (complement ? 0x4036db6du : 0x4036db6eu)
                   ? ERF_POLY_F(s, ra) / ERF_POLY_F(s, sa)
                   : ERF_POLY_F(s, rb) / ERF_POLY_F(s, sb);
    f32 z = u32_to_f32(f32_to_u32(ax) & (complement ? 0xffffe000u : 0xfffff000u));
    f32 tail = c_expf(-z * z - 0.5625f) * c_expf((z - ax) * (z + ax) + corr) / ax;
    if (!complement) return c_copysignf(1.f - tail, x);
    return x < 0 ? 2.f - tail : tail;
}

#undef ERF_POLY_D
#undef ERF_POLY_F

f64 c_erf(f64 x)   { return erf_d(x, false); }
f64 c_erfc(f64 x)  { return erf_d(x, true); }
f32 c_erff(f32 x)  { return erf_f(x, false); }
f32 c_erfcf(f32 x) { return erf_f(x, true); }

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

// Form exp(|x|)/2 without overflowing exp when sinh and cosh still fit.
static f64 half_exp(f64 ax) {
    if (ax < 709.782712893384)
        return 0.5 * c_exp(ax);
    if (ax <= 710.4758600739439) {
        f64 h = c_exp(0.5 * ax);
        return (0.5 * h) * h;
    }
    return PBRT_INF_D;
}

f64 c_sinh(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax < 0x1p-28) return x;
    if (ax < 22.0) {
        f64 t = expm1_d(ax);
        if (ax < 1)
            return c_copysign(0.5 * (2 * t - t * t / (1 + t)), x);
        return c_copysign(0.5 * (t + t / (t + 1.0)), x);
    }
    return c_copysign(half_exp(ax), x);
}

f64 c_cosh(f64 x) {
    if (c_isnan(x)) return x;
    f64 ax = c_fabs(x);
    if (ax < 0x1.62e43p-2) {
        // Avoid cancellation near lambda=538. The excess above one is
        // (exp(x)-1)^2 / (2 exp(x)), with x = 0.0072 * (lambda - 538).
        f64 m = expm1_d(ax);
        return 1 + m * m / (2 * (1 + m));
    }
    if (ax < 22.0) {
        f64 e = c_exp(ax);
        return 0.5 * (e + 1.0 / e);
    }
    return half_exp(ax);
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
// Single-precision transcendentals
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
    if (PBRT_LIKELY(ax < 120.f)) {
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
    if (PBRT_LIKELY(ax < 120.f)) {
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

// Float adaptation of the fdlibm tangent kernel (see LICENSES/fdlibm.txt).
f32 c_tanf(f32 x) {
    if (!c_isfinitef(x))
        return (f32)PBRT_NAN_D;
    if (c_fabsf(x) < 0x1p-13f)
        return x;

    bool odd = false;
    f32 a = x, b = 0.f;
    if (c_fabsf(x) > 0x1.921fb4p-1f) {
        f64 r, tail;
        odd = (reduce_pi2(x, &r, &tail) & 1) != 0;
        a = (f32)r;
        b = (f32)((r - a) + tail);
    }

    // Near pi/4, approximate the smaller complementary angle instead.
    bool reflect = c_fabsf(a) >= 0x1.59428p-1f;
    bool negative = a < 0;
    if (reflect) {
        a = (0x1.921fb4p-1f - c_fabsf(a)) + (0x1.4442d2p-25f - (negative ? -b : b));
        b = 0;
    }
    static const f32 coeff[] = {
        0.333333333f, 0.133333333f, 0.053968254f, 0.0218694885f,
        0.00886323982f, 0.00359207911f, 0.00145620945f, 0.000588041241f,
        0.000246463135f, 7.81794443e-05f, 7.14072491e-05f, -1.85586375e-05f,
        2.59073052e-05f
    };
    f32 z = a * a, z2 = z * z, cube = a * z;
    f32 u = coeff[11], v = coeff[12];
    for (int i = 9; i >= 1; i -= 2) {
        u = coeff[i] + z2 * u;
        v = coeff[i + 1] + z2 * v;
    }
    f32 correction = (b + z * (cube * (u + z * v) + b)) + coeff[0] * cube;
    f32 t = a + correction;
    if (reflect) {
        f32 k = odd ? -1.f : 1.f;
        f32 y = k - 2 * (a - (t * t / (t + k) - correction));
        return negative ? -y : y;
    }
    if (!odd)
        return t;

    // Odd quadrants use -1/t. Split both operands so their high product is exact.
    f32 hi = u32_to_f32(f32_to_u32(t) & 0xfffff000u);
    f32 lo = correction - (hi - a);
    f32 inv = -1.f / t;
    f32 h = u32_to_f32(f32_to_u32(inv) & 0xfffff000u);
    return h + inv * ((1 + h * hi) + h * lo);
}

// Binary32 inverse angles. Use the CPU reference's single-precision
// reduction and split constants, including the quadrant correction.
// The atan polynomial and half-angle identities follow Sun fdlibm.
// See cpp/LICENSES/fdlibm.txt.
static constexpr f32 half_pi_f = 0x1.921fb6p+0f;
static constexpr f32 half_pi_tail_f = -0x1.777a5cp-25f;

f32 c_atanf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    f32 a = c_fabsf(x);
    if (a < 0x1p-13f) return x;
    if (a >= 0x1p25f) return c_copysignf(half_pi_f, x);

    // Subtract atan(0), atan(1/2), atan(1), atan(3/2), or pi/2.
    f32 t, hi, lo;
    if (a < 7.f / 16) {
        t = a;
        hi = lo = 0;
    } else if (a < 11.f / 16) {
        t = (a - .5f) / (1 + .5f * a);
        hi = 0x1.dac670p-2f;
        lo = 0x1.586ed4p-28f;
    } else if (a < 19.f / 16) {
        t = (a - 1) / (1 + a);
        hi = .5f * half_pi_f;
        lo = .5f * half_pi_tail_f;
    } else if (a < 39.f / 16) {
        t = (a - 1.5f) / (1 + 1.5f * a);
        hi = 0x1.f730bep-1f;
        lo = -0x1.afc12cp-26f;
    } else {
        t = -1 / a;
        hi = half_pi_f;
        lo = half_pi_tail_f;
    }

    f32 z = t * t, w = z * z;
    f32 p = 0x1.0ad3aep-6f;
    p = 0x1.97b4b2p-5f + w * p;
    p = 0x1.10d66ap-4f + w * p;
    p = 0x1.745cdcp-4f + w * p;
    p = 0x1.24924ap-3f + w * p;
    p = 0x1.555556p-2f + w * p;
    f32 q = -0x1.2b4442p-5f;
    q = -0x1.dde2d6p-5f + w * q;
    q = -0x1.3b0f2ap-4f + w * q;
    q = -0x1.c71c70p-4f + w * q;
    q = -0x1.99999ap-3f + w * q;
    f32 correction = t * (z * p + w * q);
    return c_copysignf(hi + (t + (lo - correction)), x);
}

f32 c_atan2f(f32 y, f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || c_isnanf(y))) return PBRT_NAN;
    if (PBRT_UNLIKELY(y == 0))
        return f32_to_u32(x) >> 31 ? c_copysignf(2 * half_pi_f, y) : y;
    if (PBRT_UNLIKELY(x == 0)) return c_copysignf(half_pi_f, y);
    if (PBRT_UNLIKELY(c_isinff(x))) {
        f32 v = c_isinff(y) ? (x < 0 ? 1.5f : .5f) * half_pi_f
                            : (x < 0 ? 2 * half_pi_f : 0);
        return c_copysignf(v, y);
    }
    if (PBRT_UNLIKELY(c_isinff(y))) return c_copysignf(half_pi_f, y);
    f32 angle = c_atanf(c_fabsf(y / x));
    if (x < 0)
        angle = 2 * half_pi_f - (angle - 2 * half_pi_tail_f);
    return c_copysignf(angle, y);
}

// Same binary32 approximation as the half-chord kernel in util/sampling.cpp.
PBRT_INLINE f32 asin_tail_f(f32 z) {
    f32 p = 0x1.596d28p-5f;
    p = 0x1.8c283cp-6f + z * p;
    p = 0x1.747e4ap-5f + z * p;
    p = 0x1.3301e4p-4f + z * p;
    return z * (0x1.5555c8p-3f + z * p);
}

f32 c_asinf(f32 x) {
    f32 a = c_fabsf(x);
    if (PBRT_UNLIKELY(!(a <= 1))) return PBRT_NAN;
    if (a < .5f) return x + x * asin_tail_f(x * x);
    f32 z = .5f * (1 - a), s = c_sqrtf(z);
    f32 tail = s * asin_tail_f(z);
    if (a >= .975f)
        return c_copysignf(half_pi_f - (2 * (s + tail) - half_pi_tail_f), x);
    f32 h = u32_to_f32(f32_to_u32(s) & 0xfffff000u);
    f32 l = (z - h * h) / (s + h);
    f32 residual = 2 * tail - (half_pi_tail_f - 2 * l);
    f32 quarter = .5f * half_pi_f;
    return c_copysignf(quarter + ((quarter - 2 * h) - residual), x);
}

// Binary32 rounding of the fdlibm rational approximation for acos.
PBRT_INLINE f32 acos_tail_f(f32 z) {
    f32 p = 0x1.23de10p-15f;
    p = 0x1.9efe08p-11f + z * p;
    p = -0x1.48228cp-5f + z * p;
    p = 0x1.9c1550p-3f + z * p;
    p = -0x1.4d6120p-2f + z * p;
    p = 0x1.555556p-3f + z * p;
    f32 q = 0x1.3b8c5cp-4f;
    q = -0x1.6066c2p-1f + z * q;
    q = 0x1.02ae5ap+1f + z * q;
    q = -0x1.33a272p+1f + z * q;
    return (z * p) / (1 + z * q);
}

f32 c_acosf(f32 x) {
    f32 a = c_fabsf(x);
    if (PBRT_UNLIKELY(!(a <= 1))) return PBRT_NAN;
    if (a < .5f)
        return half_pi_f - (x + (x * acos_tail_f(x * x) - half_pi_tail_f));
    if (a == 1) return x < 0 ? 2 * half_pi_f : 0;
    f32 z = .5f * (1 - a), s = c_sqrtf(z);
    f32 tail = s * acos_tail_f(z);
    if (x < 0) return 2 * (half_pi_f - (s + (tail - half_pi_tail_f)));
    f32 h = u32_to_f32(f32_to_u32(s) & 0xfffff000u);
    f32 l = (z - h * h) / (s + h);
    return 2 * (h + (l + tail));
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

// Arm optimized-routines range reduction and cubic (see LICENSES).
// The even entries of the 64-way table are the 32 powers needed here.
f32 c_expf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x))) return x;
    if (PBRT_UNLIKELY(x > 88.72283905f)) return PBRT_INF;
    if (PBRT_UNLIKELY(x < -103.972077f)) return 0.0f;
    f64 z = x * 0x1.71547652b82fep+5;
    f64 k = c_rint(z);
    f64 r = (z - k) * 0x1p-5;
    f64 a = c_fma(0x1.c6af84b912394p-5, r, 0x1.ebfce50fac4f3p-3);
    f64 b = c_fma(0x1.62e42ff0c52d6p-1, r, 1.0);
    i32 i = (i32)k;
    u64 scale = f64_to_u64(EXP2F_TAB[2 * (i & 31)]) + ((u64)(i >> 5) << 52);
    return (f32)(u64_to_f64(scale) * c_fma(a, r * r, b));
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

// Arm optimized-routines 16-bin logf (see LICENSES). The same rounding
// matters for distance sampling and for the perturbations in MLT.
f32 c_logf(f32 x) {
    if (PBRT_UNLIKELY(c_isnanf(x) || x < 0.0f)) return PBRT_NAN;
    if (PBRT_UNLIKELY(x == 0.0f)) return -PBRT_INF;
    if (PBRT_UNLIKELY(c_isinff(x))) return PBRT_INF;
    static const struct {
        f64 inv_c, log_c;
    } bins[16] = {
        {0x1.661ec79f8f3bep+0, -0x1.57bf7808caadep-2},
        {0x1.571ed4aaf883dp+0, -0x1.2bef0a7c06ddbp-2},
        {0x1.49539f0f010bp+0, -0x1.01eae7f513a67p-2},
        {0x1.3c995b0b80385p+0, -0x1.b31d8a68224e9p-3},
        {0x1.30d190c8864a5p+0, -0x1.6574f0ac07758p-3},
        {0x1.25e227b0b8eap+0, -0x1.1aa2bc79c81p-3},
        {0x1.1bb4a4a1a343fp+0, -0x1.a4e76ce8c0e5ep-4},
        {0x1.12358f08ae5bap+0, -0x1.1973c5a611cccp-4},
        {0x1.0953f419900a7p+0, -0x1.252f438e10c1ep-5},
        {0x1p+0, 0x0p+0},
        {0x1.e608cfd9a47acp-1, 0x1.aa5aa5df25984p-5},
        {0x1.ca4b31f026aap-1, 0x1.c5e53aa362eb4p-4},
        {0x1.b2036576afce6p-1, 0x1.526e57720db08p-3},
        {0x1.9c2d163a1aa2dp-1, 0x1.bc2860d22477p-3},
        {0x1.886e6037841edp-1, 0x1.1058bc8a07ee1p-2},
        {0x1.767dcf5534862p-1, 0x1.4043057b6ee09p-2},
    };
    i32 bias = 0;
    if (PBRT_UNLIKELY(x < 0x1p-126f)) {
        x *= 0x1p24f;
        bias = -24;
    }
    u32 bits = f32_to_u32(x);
    u32 offset = bits - 0x3f330000u;
    u32 i = (offset >> 19) & 15u;
    i32 k = ((i32)offset >> 23) + bias;
    f64 z = u32_to_f32(bits - (offset & 0xff800000u));
    f64 r = c_fma(z, bins[i].inv_c, -1.0);
    f64 base = c_fma(k, 0x1.62e42fefa39efp-1, bins[i].log_c);
    f64 rr = r * r;
    f64 p = c_fma(0x1.5575b0be00b6ap-2, r, -0x1.ffffef20a4123p-2);
    p = c_fma(-0x1.00ea348b88334p-2, rr, p);
    return (f32)c_fma(p, rr, base + r);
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

// Binary32 fdlibm reduction (see LICENSES). Keep the expm1 rounding used by
// both the hair lobe normalizer and the visible wavelength distribution.
// The error term gives expm1(x + correction) as x - error.
static inline f32 expm1_error_f(f32 x, f32 correction) {
    f32 half = 0.5f * x, q = x * half;
    f32 p = 4.008217729e-6f - q * 2.010992188e-7f;
    p = -7.936508383e-5f + q * p;
    p = 0.001587301609f + q * p;
    p = -0.03333333507f + q * p;
    f32 r = 1.0f + q * p, t = 3.0f - r * half;
    f32 e = q * ((r - t) / (6.0f - x * t));
    return (x * (e - correction) - correction) - q;
}

f32 c_expm1f(f32 x) {
    f32 ax = c_fabsf(x);
    if (ax < 0x1p-25f || c_isnanf(x)) return x;
    if (x <= -18.f) return -1.f;
    if (x >= 89.f) return PBRT_INF;

    // Reduce by k log(2), carrying the subtraction error into the polynomial.
    i32 k = 0;
    f32 correction = 0;
    if (ax > 0.3465735903f) {
        k = (i32)(x * 0x1.715476p+0f + c_copysignf(0.5f, x));
        f32 hi = x - k * 0.69313812256f, lo = k * 9.0580006145e-6f;
        x = hi - lo;
        correction = (hi - x) - lo;
    }

    f32 e = expm1_error_f(x, correction);
    if (k == 0) return x - e;

    // Reconstruct 2^k exp(x) - 1 without losing the low bits near zero.
    if (k == -1) return 0.5f * (x - e) - 0.5f;
    if (k == 1 && x < -0.25f)
        return 2.f * ((x + 0.5f) - e);
    if (k < -1)
        return c_ldexpf(1.f + (x - e), k) - 1.f;
    f32 unit = c_ldexpf(1.f, -k);
    f32 m = k < 23 ? (1.f - unit) + (x - e) : 1.f + (x - (e + unit));
    return c_ldexpf(m, k);
}

// Binary32 fdlibm reduction, including the final rounding before atanhf.
f32 c_log1pf(f32 x) {
    if (c_isnanf(x) || x < -1.f) return PBRT_NAN;
    if (x == -1.f) return -PBRT_INF;
    if (c_isinff(x) || c_fabsf(x) < 0x1p-24f) return x;
    f32 k = 0, err = 0, f = x;
    if (x >= 0.414213568f || x <= -0.29289323f) {
        f32 u = 1.f + x;
        err = (u >= 2.f ? 1.f - (u - x) : x - (u - 1.f)) / u;
        u32 bits = f32_to_u32(u), fraction = bits & 0x7fffffu;
        i32 exponent = fraction >= 0x3504f7u ? 126 : 127;
        k = (f32)((i32)(bits >> 23) - exponent);
        f = u32_to_f32(fraction | ((u32)exponent << 23)) - 1.f;
    }
    f32 s = f / (2.f + f), q = s * s, h = 0.5f * f * f;
    f32 p = 0.15313838422f + q * 0.1479819864f;
    p = 0.1818357259f + q * p;
    p = 0.22222198546f + q * p;
    p = 0.2857142985f + q * p;
    p = 0.400000006f + q * p;
    p = 0.66666668653f + q * p;
    f32 tail = s * (h + q * p) + (k * 9.0580006145e-6f + err);
    return k * 0.69313812256f - ((h - tail) - f);
}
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
f32 c_erfinvf(f32 x)        { return (f32)c_erfinv((f64)x); }

// At |x| >= 22 both hyperbolic functions round like exp(|x|) / 2.
// Split the exponent near overflow so the division happens before squaring.
static f32 large_sinh_cosh_f(f32 a) {
    if (a < 0x1.62e3p+6f) return 0.5f * c_expf(a);
    f32 h = c_expf(0.5f * a);
    return (0.5f * h) * h;
}

// Use the binary32 expm1 result and reciprocal in the CPU hair normalizer.
f32 c_sinhf(f32 x) {
    f32 a = c_fabsf(x);
    if (a < 0x1p-25f) return x;
    if (a < 22.f) {
        f32 t = c_expm1f(a);
        f32 y = a < 1.f ? 2.f * t - t * t / (1.f + t) : t + t / (1.f + t);
        return c_copysignf(0.5f * y, x);
    }
    return c_copysignf(large_sinh_cosh_f(a), x);
}

// Round exp(x) and the reciprocal separately, as the CPU float cosh does.
// The visible-wavelength density is particularly sensitive to this rounding.
// The small-argument expm1 reduction is from fdlibm and the cubic from
// Arm optimized-routines (see LICENSES).
f32 c_coshf(f32 x) {
    x = c_fabsf(x);
    if (x < 0.3465735903f) {
        f32 m = x - expm1_error_f(x, 0.f);
        return 1.0f + m * m / (2.0f * (1.0f + m));
    }
    if (!(x < 22.f))
        return large_sinh_cosh_f(x);
    f32 e = c_expf(x);
    return 0.5f * e + 0.5f / e;
}
f32 c_tanhf(f32 x)          { return (f32)c_tanh((f64)x); }
f32 c_atanhf(f32 x) {
    f32 a = c_fabsf(x);
    if (a < 0x1p-28f) return x;
    if (a > 1.0f) return PBRT_NAN;
    if (a == 1.0f) return c_copysignf(PBRT_INF, x);
    // Compute the argument and log1p in the precision of the wavelength sampler.
    f32 twice = 2.0f * a;
    f32 delta = a < 0.5f ? twice + (twice * a) / (1.0f - a) : twice / (1.0f - a);
    f32 value = 0.5f * c_log1pf(delta);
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
