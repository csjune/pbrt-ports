// Binary32 values in PLY and the two EXR camera transforms use the
// shortest round-trip spelling from pbrt-v4 FloatToString.
#pragma once

#include "sys/math.h"
#include "sys/mem.h"

static const f64 g_pow10_d[23] = {
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
};

static const i64 g_pow10_i[10] = {
    1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000
};

static f64 mul_pow10_d(f64 x, i32 p) {
    if (p == 0)
        return x;
    if (p > 0) {
        while (p > 22) {
            x *= 1e22;
            p -= 22;
        }
        return x * g_pow10_d[p];
    }
    i32 np = -p;
    while (np > 22) {
        x /= 1e22;
        np -= 22;
    }
    return x / g_pow10_d[np];
}

// Nine significant digits and the fixed/scientific cutoffs below need
// at most 17 bytes including sign and NUL.
static inline const char *compact_f32(char buffer[32], f32 v) {
    u32 bits  = f32_to_u32(v);
    bool neg  = (bits >> 31) != 0;
    u32 abs_b = bits & 0x7FFFFFFFu;
    u32 exp_b = abs_b >> 23;

    if (exp_b == 255u)
        return (abs_b & 0x7FFFFFu) ? "NaN" : (neg ? "-Inf" : "Inf");
    if (abs_b == 0)
        return neg ? "-0" : "0";

    f32 abs_f = u32_to_f32(abs_b);
    f64 d     = (f64)abs_f;
    i32 e10   = 0;
    static const i32 steps[6] = { 32, 16, 8, 4, 2, 1 };
    if (d >= 10.0) {
        for (i32 i = 0; i < 6; ++i) {
            i32 cand = e10 + steps[i];
            if (d >= mul_pow10_d(1.0, cand))
                e10 = cand;
        }
    } else if (d < 1.0) {
        for (i32 i = 0; i < 6; ++i) {
            i32 cand = e10 - steps[i];
            if (d < mul_pow10_d(1.0, cand + 1))
                e10 = cand;
        }
    }
    while (d >= mul_pow10_d(1.0, e10 + 1))
        ++e10;
    while (d < mul_pow10_d(1.0, e10))
        --e10;

    i64 best_m  = 0;
    i32 best_ep = e10;
    bool found  = false;
    i64 m0_last = 0;

    for (i32 k = 1; k <= 9; ++k) {
        i32 p = e10 - (k - 1);
        f64 scaled = mul_pow10_d(d, -p);
        i64 m0 = (i64)c_floor(scaled + 0.5);
        m0_last = m0;
        i64 p10k   = g_pow10_i[k];
        i64 p10km1 = g_pow10_i[k - 1];

        f64 best_err = DBL_MAX;
        i64 best_odd = 2;
        static const i64 dm[3] = { 0, -1, 1 };
        for (i32 j = 0; j < 3; ++j) {
            i64 m_raw = m0 + dm[j];
            if (m_raw <= 0)
                continue;
            i64 m_cur   = m_raw;
            i32 ep_cur  = e10;
            i32 peff    = p;
            if (m_raw >= p10k) {
                m_cur  = m_raw / 10;
                ep_cur = e10 + 1;
                peff   = p + 1;
            } else if (m_raw < p10km1) {
                continue;
            }
            f64 cand_d = mul_pow10_d((f64)m_cur, peff);
            f32 cand_f = (f32)cand_d;
            if (f32_to_u32(cand_f) != abs_b)
                continue;
            f64 err = c_fabs(cand_d - d);
            i64 odd = m_cur & 1;
            if (!found || err < best_err || (err == best_err && odd < best_odd)) {
                found    = true;
                best_err = err;
                best_odd = odd;
                best_m   = m_cur;
                best_ep  = ep_cur;
            }
        }
        if (found)
            break;
    }

    i64 tm = found ? best_m : m0_last;
    i32 ep = found ? best_ep : e10;
    while (tm >= 10 && (tm % 10) == 0)
        tm /= 10;

    char rev[16], digs[16];
    i32 nd = 0;
    do {
        rev[nd++] = (char)('0' + (tm % 10));
        tm /= 10;
    } while (tm > 0);
    for (i32 i = 0; i < nd; ++i)
        digs[i] = rev[nd - 1 - i];

    char *p = buffer;
    if (neg)
        *p++ = '-';

    if (ep >= -6 && ep <= 8) {
        if (ep >= nd - 1) {
            memcpy(p, digs, (usize)nd);
            p += nd;
            for (i32 i = 0; i < ep - (nd - 1); ++i)
                *p++ = '0';
        } else if (ep >= 0) {
            i32 n_pre = ep + 1;
            memcpy(p, digs, (usize)n_pre);
            p += n_pre;
            *p++ = '.';
            memcpy(p, digs + n_pre, (usize)(nd - n_pre));
            p += nd - n_pre;
        } else {
            *p++ = '0';
            *p++ = '.';
            for (i32 i = 0; i < -ep - 1; ++i)
                *p++ = '0';
            memcpy(p, digs, (usize)nd);
            p += nd;
        }
    } else {
        *p++ = digs[0];
        if (nd > 1) {
            *p++ = '.';
            memcpy(p, digs + 1, (usize)(nd - 1));
            p += nd - 1;
        }
        *p++ = 'e';
        if (ep < 0) {
            *p++ = '-';
            ep = -ep;
        }
        if (ep >= 10)
            *p++ = (char)('0' + ep / 10);
        *p++ = (char)('0' + ep % 10);
    }
    *p = '\0';
    return buffer;
}
