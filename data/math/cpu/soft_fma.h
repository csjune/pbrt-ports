// SPDX-License-Identifier: Apache-2.0
// Software multiply-add for CPU targets without a hardware FMA. Keep the
// full product until the addend has been combined, then round just once.
#ifndef PBRT_PORTABLE_MATH_SOFT_FMA_H
#define PBRT_PORTABLE_MATH_SOFT_FMA_H

typedef struct {
    uint64_t hi, lo;
} PmWide;

static inline PmWide pm_shift_sticky(PmWide a, int n) {
    if (n >= 128) {
        a.lo = (a.hi | a.lo) != 0;
        a.hi = 0;
    } else if (n >= 64) {
        int k = n - 64;
        a.lo = (a.hi >> k) | ((a.lo | (a.hi & ((1ULL << k) - 1))) != 0);
        a.hi = 0;
    } else if (n != 0) {
        a.lo = (a.hi << (64 - n)) | (a.lo >> n) | ((a.lo << (64 - n)) != 0);
        a.hi >>= n;
    }
    return a;
}

static inline uint64_t pm_mantissa(double x, int *e) {
    uint64_t bits = pm_bits(x);
    *e = (int)((bits >> 52) & 2047) - 1023;
    if (*e == -1023) {
        bits = pm_bits(x * 0x1p54);
        *e = (int)((bits >> 52) & 2047) - 1023 - 54;
    }
    return (bits & 0xfffffffffffffULL) | (1ULL << 52);
}

static inline double pm_soft_fma(double x, double y, double z) {
    if (!(pm_abs(x) < pm_inf() && pm_abs(y) < pm_inf()) || x == 0 || y == 0)
        return x * y + z;
    if (z == 0)
        return x * y;
    if (!(pm_abs(z) < pm_inf()))
        return z;

    int ex, ey, ez;
    uint64_t a = pm_mantissa(x, &ex), b = pm_mantissa(y, &ey);
    uint64_t c = pm_mantissa(z, &ez);
    // Split each 53-bit mantissa into 32 low bits and 21 high bits.
    uint64_t low = (uint32_t)a * (uint64_t)(uint32_t)b;
    uint64_t mid = (a >> 32) * (uint32_t)b + (b >> 32) * (uint32_t)a + (low >> 32);
    uint64_t high = (a >> 32) * (b >> 32) + (mid >> 32);
    low = (mid << 32) | (uint32_t)low;

    // The leading bit is at 124 or 125. Keep room for a carry and
    // enough trailing bits to distinguish midpoint ties after subtraction.
    PmWide p = {(high << 20) | (low >> 44), low << 20};
    PmWide q = {c << 8, 0};
    int e = ex + ey;
    if (e < ez) {
        p = pm_shift_sticky(p, ez - e);
        e = ez;
    } else
        q = pm_shift_sticky(q, e - ez);
    uint64_t sign = (pm_bits(x) ^ pm_bits(y)) >> 63;
    if (sign == (pm_bits(z) >> 63)) {
        p.lo += q.lo;
        p.hi += q.hi + (p.lo < q.lo);
    } else {
        if (p.hi < q.hi || (p.hi == q.hi && p.lo < q.lo)) {
            PmWide t = p;
            p = q;
            q = t;
            sign ^= 1;
        }
        p.hi -= q.hi + (p.lo < q.lo);
        p.lo -= q.lo;
        if ((p.hi | p.lo) == 0)
            return 0;
    }
    while (p.hi >> 61) {
        p = pm_shift_sticky(p, 1);
        ++e;
    }
    while (!(p.hi >> 60)) {
        p.hi = (p.hi << 1) | (p.lo >> 63);
        p.lo <<= 1;
        --e;
    }
    if (e > 1023)
        return sign ? -pm_inf() : pm_inf();
    if (e < -1022) {
        p = pm_shift_sticky(p, -1022 - e);
        e = -1022;
    }
    uint64_t m = p.hi >> 8, rem = p.hi & 255;
    m += rem > 128 || (rem == 128 && (p.lo || (m & 1)));
    return pm_double((sign << 63) | (((uint64_t)(e + 1022) << 52) + m));
}

#endif
