// SPDX-License-Identifier: Apache-2.0
// Locale-independent decimal scene tokens and decimal/hex CLI arguments.
// The destination precision determines the single rounding operation.
#pragma once

#include "sys/types.h"

// Any binary64 boundary (including the quarter-step at the first normal)
// has at most 769 significant decimal digits. Keep 800 and a sticky bit.
// After rejecting orders outside [-323,309], the largest denominator is
// 10^1123. Even doubled during division it fits in 128 binary32 limbs.
typedef struct {
    u32 limb[128];
    i32 n;
} PbrtNumberInt;

static inline void number_mul_add(PbrtNumberInt *a, u32 factor, u32 carry) {
    for (i32 i = 0; i < a->n; ++i) {
        u64 v = (u64)a->limb[i] * factor + carry;
        a->limb[i] = (u32)v;
        carry = (u32)(v >> 32);
    }
    if (carry) a->limb[a->n++] = carry;
}

static inline bool number_ge(const PbrtNumberInt *a, const PbrtNumberInt *b) {
    if (a->n != b->n) return a->n > b->n;
    for (i32 i = a->n - 1; i >= 0; --i)
        if (a->limb[i] != b->limb[i]) return a->limb[i] > b->limb[i];
    return true;
}

static inline void number_subtract(PbrtNumberInt *a, const PbrtNumberInt *b) {
    u64 borrow = 0;
    for (i32 i = 0; i < a->n; ++i) {
        u64 v = (u64)a->limb[i] - (i < b->n ? b->limb[i] : 0) - borrow;
        a->limb[i] = (u32)v;
        borrow = v >> 63;
    }
    while (a->n && !a->limb[a->n - 1]) --a->n;
}

// Round a nonzero significand times 2^scale, preserving discarded bits
// until the final exponent is known. Scene tokens permit underflow to zero.
static inline bool number_pack(u64 sig, i64 scale, bool sticky, bool single,
                               bool cli, f64 *out) {
    const int fraction = single ? 23 : 52;
    const int bias = single ? 127 : 1023;
    const int min_bit = 1 - bias - fraction;
    const u64 inf = (u64)(2 * bias + 1) << fraction;
    int left = __builtin_clzll(sig);
    sig <<= left;
    scale -= left;
    i64 leading = scale + 63;
    if (leading < min_bit - 1 || leading > bias) {
        if (cli) return false;
        *out = leading > bias ? __builtin_inf() : 0.0;
        return true;
    }
    int shift = 63 - fraction;
    if (min_bit - scale > shift) shift = (int)(min_bit - scale);
    u64 half = 1ull << (shift - 1);
    u64 kept = shift == 64 ? 0 : sig >> shift;
    bool tail = sticky || (sig & (half - 1));
    if ((sig & half) && (tail || (kept & 1))) ++kept;

    // An inexact tiny result is a CLI error unless full-precision rounding
    // already reaches the first normal (within one quarter subnormal step).
    if (cli && leading < 1 - bias && (tail || (sig & half)) &&
        !(kept == (1ull << fraction) && (sig & (half >> 1))))
        return false;
    u64 field = leading < 1 - bias ? 0 : (u64)(leading + bias - 1);
    u64 bits = (field << fraction) + kept;
    if (cli && bits >= inf) return false;
    *out = single ? (f64)u32_to_f32((u32)bits) : u64_to_f64(bits);
    return true;
}

// Long division of the exact decimal rational supplies up to 64 bits and
// whether any remainder survives. This path needs no input-sized allocation.
static PBRT_NOINLINE bool number_decimal(const char *first, i32 digits, i64 e,
                                        bool sticky, bool single, bool cli, f64 *out) {
    if (e + digits < -323 || e + digits > 309) {
        if (cli) return false;
        *out = e + digits > 309 ? __builtin_inf() : 0.0;
        return true;
    }
    PbrtNumberInt a, b;
    a.n = 0;
    b.n = 1;
    b.limb[0] = 1;
    while (digits) {
        char c = *first++;
        if (c == '.') continue;
        number_mul_add(&a, 10, (u32)(c - '0'));
        --digits;
    }
    PbrtNumberInt *scaled = e < 0 ? &b : &a;
    int k = (int)(e < 0 ? -e : e);
    while (k >= 9) {
        number_mul_add(scaled, 1000000000, 0);
        k -= 9;
    }
    while (k-- > 0) number_mul_add(scaled, 10, 0);

    int scale = 0;
    while (number_ge(&a, &b)) {
        int step = b.n + 1 < a.n ? 31 : 1;
        number_mul_add(&b, 1u << step, 0);
        scale += step;
    }
    while (a.n + 1 < b.n) {
        number_mul_add(&a, 1u << 31, 0);
        scale -= 31;
    }
    u64 sig = 0;
    while (sig < (1ull << 63) && a.n) {
        number_mul_add(&a, 2, 0);
        --scale;
        sig <<= 1;
        if (number_ge(&a, &b)) {
            number_subtract(&a, &b);
            sig |= 1;
        }
    }
    return number_pack(sig, scale, sticky || a.n != 0, single, cli, out);
}

static inline bool pbrt_parse_number(const char *s, usize len, bool single, bool cli,
                                     f64 *out) {
    if (!s || !len) return false;
    const char *p = s, *end = s + len;
    if (cli)
        while (p < end && (*p == ' ' || (*p >= '\t' && *p <= '\r'))) ++p;
    if (p == end) return false;
    bool neg = *p == '-';
    if (neg || *p == '+') ++p;
    bool hex = cli && end - p >= 2 && p[0] == '0' && (p[1] == 'x' || p[1] == 'X');
    if (hex) p += 2;

    const char *first = nullptr;
    bool any = false, point = false, sticky = false;
    i32 digits = 0;
    i64 e = 0;
    u64 sig = 0;
    for (; p < end; ++p) {
        if (*p == '.' && !point) {
            point = true;
            continue;
        }
        u32 d = (u32)(*p - '0');
        if (d >= 10) {
            if (!hex || (u32)((*p | 32) - 'a') >= 6) break;
            d = (u32)((*p | 32) - 'a') + 10;
        }
        any = true;
        if (point) e -= hex ? 4 : 1;
        if (!first) {
            if (!d) continue;
            first = p;
        }
        if (hex && sig < (1ull << 60))
            sig = (sig << 4) | d;
        else if (!hex && digits < 800) {
            if (digits < 15) sig = sig * 10 + d;
            ++digits;
        } else {
            e += hex ? 4 : 1;
            sticky |= d != 0;
        }
    }
    if (!any) return false;
    if (p < end && (*p | 32) == (hex ? 'p' : 'e')) {
        ++p;
        bool eneg = p < end && *p == '-';
        if (p < end && (eneg || *p == '+')) ++p;
        if (p == end || (u32)(*p - '0') >= 10) return false;
        i64 exp = 0;
        while (p < end && (u32)(*p - '0') < 10) {
            if (exp < (1ll << 55)) exp = exp * 10 + (*p - '0');
            ++p;
        }
        e += eneg ? -exp : exp;
    }
    if (p != end) return false;

    f64 value = 0;
    if (sig && hex) {
        if (!number_pack(sig, e, sticky, single, cli, &value)) return false;
    } else if (sig) {
        // Clinger fast path. A binary64 midpoint could still double-round
        // when narrowing to binary32. Recompute just those cases exactly.
        bool fast = digits <= 15 && e >= -22 && e <= 22;
        if (fast) {
            static const f64 powers[23] = {
                1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
                1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
            };
            value = e < 0 ? (f64)sig / powers[-e] : (f64)sig * powers[e];
            if (single) {
                fast = (f64_to_u64(value) & 0x1fffffffull) != 0x10000000ull;
                value = (f32)value;
            }
        }
        if (!fast && !number_decimal(first, digits, e, sticky, single, cli, &value))
            return false;
    }
    if (out) *out = neg ? -value : value;
    return true;
}

static inline bool pbrt_parse_cli_float(const char *s, usize len, Float *out) {
    f64 v;
    if (!pbrt_parse_number(s, len, sizeof(Float) == 4, true, &v)) return false;
    *out = (Float)v;
    return true;
}
