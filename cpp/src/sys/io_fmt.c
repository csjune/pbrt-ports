// cpp/src/sys/io_fmt.c — Zero-libc file I/O, printf/snprintf, strtoll/strtod, timers, Peak RSS.
#include <errno.h>

#include "io_fmt.h"
#include "math.h"
#include "mem.h"
#include "syscall.h"
#include "tls.h"

bool sys_write_all(i32 fd, const void *buf, usize len) {
    const u8 *p = (const u8 *)buf;
    usize left = len;
    while (left > 0) {
        isize w = sys_write(fd, p, left);
        if (w <= 0) {
            if (w == -EINTR) continue;
            *cpp_errno_ptr() = w == 0 ? EIO : (i32)-w;
            return false;
        }
        p += (usize)w;
        left -= (usize)w;
    }
    return true;
}

#if defined(__linux__)
bool sys_file_exists(const char *path) {
    if (!path || !path[0])
        return false;
    return sys_faccessat(AT_FDCWD, path, R_OK) == 0;
}
#endif

i64 sys_file_size(const char *path) {
    i32 fd = sys_open_ro(path);
    if (fd < 0)
        return -1;
    i64 sz = sys_fd_size(fd);
    (void)sys_close(fd);
    return sz;
}

static u8 *sys_read_fd_sized(i32 fd, usize sz, usize *out_size) {
    u8 *buf = (u8 *)sys_alloc(sz + 1);
    if (!buf) {
        (void)sys_close(fd);
        return nullptr;
    }
    usize got = 0;
    while (got < sz) {
        isize r = sys_read(fd, buf + got, sz - got);
        if (r < 0) {
            if (r == -EINTR) continue;
            sys_free(buf);
            (void)sys_close(fd);
            return nullptr;
        }
        if (r == 0)
            break;
        got += (usize)r;
    }
    buf[got] = 0;
    (void)sys_close(fd);
    if (out_size) *out_size = got;
    return buf;
}

u8 *sys_read_entire_file(const char *path, usize *out_size) {
    if (out_size) *out_size = 0;
    i32 fd = sys_open_ro(path);
    if (fd < 0)
        return nullptr;
    i64 fsz = sys_fd_size(fd);
    if (fsz < 0) {
        (void)sys_close(fd);
        return nullptr;
    }
    if (fsz > 0)
        return sys_read_fd_sized(fd, (usize)fsz, out_size);
    // Special files (like /proc/self/status) report st_size == 0 -> read dynamically
    usize cap = 4096;
    usize got = 0;
    u8 *buf = (u8 *)sys_alloc(cap + 1);
    if (!buf) {
        (void)sys_close(fd);
        return nullptr;
    }
    for (;;) {
        if (got == cap) {
            cap *= 2;
            u8 *nb = (u8 *)sys_realloc(buf, cap + 1);
            if (!nb) {
                sys_free(buf);
                (void)sys_close(fd);
                return nullptr;
            }
            buf = nb;
        }
        isize r = sys_read(fd, buf + got, cap - got);
        if (r < 0) {
            if (r == -EINTR) continue;
            sys_free(buf);
            (void)sys_close(fd);
            return nullptr;
        }
        if (r == 0)
            break;
        got += (usize)r;
    }
    buf[got] = 0;
    (void)sys_close(fd);
    if (out_size) *out_size = got;
    return buf;
}

u8 *sys_mmap_file(const char *path, usize *out_size, bool *out_is_mmap) {
    if (out_size) *out_size = 0;
    if (out_is_mmap) *out_is_mmap = false;
    i32 fd = sys_open_ro(path);
    if (fd < 0)
        return nullptr;
    i64 fsz = sys_fd_size(fd);
    if (fsz < 0) {
        (void)sys_close(fd);
        return nullptr;
    }
    usize sz = fsz > 0 ? (usize)fsz : 0;
    if (sz == 0) {
        (void)sys_close(fd);
        u8 *empty = (u8 *)sys_alloc_zero(1);
        if (out_size) *out_size = 0;
        if (out_is_mmap) *out_is_mmap = false;
        return empty;
    }
#if defined(_WIN32)
    u8 *buf = sys_read_fd_sized(fd, sz, out_size);
    if (out_is_mmap) *out_is_mmap = false;
    return buf;
#else
    if (sz < 16u * 1024u * 1024u) {
        u8 *buf = sys_read_fd_sized(fd, sz, out_size);
        if (out_is_mmap) *out_is_mmap = false;
        return buf;
    }
    void *ptr = sys_mmap(nullptr, sz, PROT_READ, MAP_PRIVATE | MAP_NORESERVE, fd, 0);
    if (!ptr) {
        (void)sys_close(fd);
        return nullptr;
    }
    if (sys_close(fd) != 0) {
        (void)sys_munmap(ptr, sz);
        return nullptr;
    }
    if (out_size) *out_size = sz;
    if (out_is_mmap) *out_is_mmap = true;
    return (u8 *)ptr;
#endif
}

void sys_munmap_file(u8 *ptr, usize size, bool is_mmap) {
    if (!ptr) return;
    if (is_mmap) {
        if (size > 0)
            (void)sys_munmap(ptr, size);
    } else {
        sys_free(ptr);
    }
}

bool sys_write_entire_file(const char *path, const void *data, usize size) {
    i32 fd = sys_open_wo_trunc(path);
    if (fd < 0) {
        *cpp_errno_ptr() = -fd;
        return false;
    }
    bool ok = sys_write_all(fd, data, size);
    i32 rc = sys_close(fd);
    if (rc != 0 && ok) {
        *cpp_errno_ptr() = -rc;
        ok = false;
    }
    return ok;
}

// ============================================================================
// Freestanding formatting (c_vsnprintf / c_snprintf / c_printf / c_eprintf)
// ============================================================================

typedef struct {
    char *buf;
    usize cap;
    usize len;
} FmtOut;

PBRT_INLINE void fmt_putc(FmtOut *o, char c) {
    if (o->buf && o->len + 1 < o->cap)
        o->buf[o->len] = c;
    ++o->len;
}

static void fmt_puts_n(FmtOut *o, const char *s, usize n) {
    for (usize i = 0; i < n; ++i)
        fmt_putc(o, s[i]);
}

static void fmt_pad(FmtOut *o, char ch, i32 n) {
    for (i32 i = 0; i < n; ++i)
        fmt_putc(o, ch);
}

static void fmt_uint(FmtOut *o, u64 v, u32 base, bool upper, bool neg, bool plus_sign,
                     i32 width, bool left_align, bool zero_pad) {
    const char *digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    char tmp[32];
    usize n = 0;
    if (v == 0) {
        tmp[n++] = '0';
    } else {
        while (v > 0) {
            tmp[n++] = digits[v % base];
            v /= base;
        }
    }
    char sign = neg ? '-' : (plus_sign ? '+' : 0);
    i32 total = (i32)n + (sign ? 1 : 0);
    i32 pad = width > total ? width - total : 0;

    if (!left_align && !zero_pad)
        fmt_pad(o, ' ', pad);
    if (sign)
        fmt_putc(o, sign);
    if (!left_align && zero_pad)
        fmt_pad(o, '0', pad);
    for (usize i = n; i-- > 0;)
        fmt_putc(o, tmp[i]);
    if (left_align)
        fmt_pad(o, ' ', pad);
}

static void fmt_round_digits(char *raw, i32 *n_raw, i32 keep, i32 *exp10) {
    i32 n = *n_raw;
    if (keep >= n) return;
    if (keep < 0) {
        raw[0] = '0';
        *n_raw = 1;
        *exp10 = 0;
        return;
    }
    if (keep == 0) {
        bool tail_nz = false;
        for (i32 i = 1; i < n; ++i) {
            if (raw[i] != '0') { tail_nz = true; break; }
        }
        bool up = (raw[0] > '5') || (raw[0] == '5' && tail_nz);
        if (up) {
            raw[0] = '1';
            *n_raw = 1;
            *exp10 += 1;
        } else {
            raw[0] = '0';
            *n_raw = 1;
            *exp10 = 0;
        }
        return;
    }
    char rd = raw[keep];
    bool tail_nz = false;
    for (i32 i = keep + 1; i < n; ++i) {
        if (raw[i] != '0') { tail_nz = true; break; }
    }
    bool odd_prev = ((raw[keep - 1] - '0') & 1) != 0;
    bool up = (rd > '5') || (rd == '5' && (tail_nz || odd_prev));
    *n_raw = keep;
    if (up) {
        for (i32 i = keep - 1; i >= 0; --i) {
            if (raw[i] < '9') {
                raw[i] = (char)(raw[i] + 1);
                return;
            }
            raw[i] = '0';
        }
        raw[0] = '1';
        *n_raw = 1;
        *exp10 += 1;
    }
}

// Append zero, one, or two low 1 bits to place the comparison point
// at the current value, halfway, or three quarters to its successor.
typedef enum { DEC_EXACT, DEC_MIDPOINT, DEC_THREE_QUARTERS } DecimalOffset;

static void f64_to_exact_decimal(f64 val, DecimalOffset offset, char raw[864],
                                 i32 *out_n_raw, i32 *out_exp10) {
    static constexpr u32 BASE = 1000000000u;
    static const u64 pow5[14] = {
        1ull, 5ull, 25ull, 125ull, 625ull, 3125ull, 15625ull, 78125ull,
        390625ull, 1953125ull, 9765625ull, 48828125ull, 244140625ull, 1220703125ull
    };

    u64 bits = f64_to_u64(val);
    i32 raw_exp = (i32)((bits >> 52) & 0x7FFu);
    u64 mant = bits & 0x000FFFFFFFFFFFFFull;
    if (raw_exp == 0 && mant == 0 && offset == DEC_EXACT) {
        raw[0] = '0';
        *out_n_raw = 1;
        *out_exp10 = 0;
        return;
    }

    i32 e2;
    if (raw_exp == 0) {
        e2 = -1074;
    } else {
        mant |= (1ull << 52);
        e2 = raw_exp - 1075;
    }
    mant = ((mant + 1) << offset) - 1;
    e2 -= (i32)offset;
    u32 d[96];
    i32 nlimbs = 0;
    d[nlimbs++] = (u32)(mant % BASE);
    mant /= BASE;
    if (mant != 0) d[nlimbs++] = (u32)mant;

    if (e2 > 0) {
        i32 rem = e2;
        while (rem > 0) {
            i32 chunk = rem > 29 ? 29 : rem;
            u64 mul = 1ull << chunk;
            u64 carry = 0;
            for (i32 i = 0; i < nlimbs; ++i) {
                u64 prod = (u64)d[i] * mul + carry;
                d[i] = (u32)(prod % BASE);
                carry = prod / BASE;
            }
            while (carry != 0) {
                d[nlimbs++] = (u32)(carry % BASE);
                carry /= BASE;
            }
            rem -= chunk;
        }
    } else if (e2 < 0) {
        i32 rem = -e2;
        while (rem > 0) {
            i32 chunk = rem > 13 ? 13 : rem;
            u64 mul = pow5[chunk];
            u64 carry = 0;
            for (i32 i = 0; i < nlimbs; ++i) {
                u64 prod = (u64)d[i] * mul + carry;
                d[i] = (u32)(prod % BASE);
                carry = prod / BASE;
            }
            while (carry != 0) {
                d[nlimbs++] = (u32)(carry % BASE);
                carry /= BASE;
            }
            rem -= chunk;
        }
    }

    // Unpack limbs MSB-first without leading zeros.
    i32 n_raw = 0;
    u32 top = d[nlimbs - 1];
    char tbuf[12];
    i32 tn = 0;
    do {
        tbuf[tn++] = (char)('0' + (top % 10u));
        top /= 10u;
    } while (top != 0);
    for (i32 i = tn - 1; i >= 0; --i)
        raw[n_raw++] = tbuf[i];
    for (i32 k = nlimbs - 2; k >= 0; --k) {
        u32 v = d[k];
        for (i32 i = 8; i >= 0; --i) {
            tbuf[i] = (char)('0' + (v % 10u));
            v /= 10u;
        }
        for (i32 i = 0; i < 9; ++i)
            raw[n_raw++] = tbuf[i];
    }
    *out_n_raw = n_raw;
    *out_exp10 = (e2 < 0) ? (n_raw - 1 + e2) : (n_raw - 1);
}

static void fmt_float(FmtOut *o, f64 val, char spec, i32 width, i32 prec,
                      bool left_align, bool zero_pad, bool plus_sign) {
    u64 bits = f64_to_u64(val);
    bool neg = (bits >> 63) != 0;
    if (c_isnan(val) || c_isinf(val)) {
        const char *s = c_isnan(val) ? "nan" : "inf";
        if (c_isnan(val)) neg = false;
        char sign = neg ? '-' : (plus_sign ? '+' : 0);
        i32 total = 3 + (sign ? 1 : 0);
        i32 pad = width > total ? width - total : 0;
        if (!left_align) fmt_pad(o, ' ', pad);
        if (sign) fmt_putc(o, sign);
        fmt_puts_n(o, s, 3);
        if (left_align) fmt_pad(o, ' ', pad);
        return;
    }

    if (prec < 0) prec = 6;
    if (prec > 1024) prec = 1024;

    // Exact IEEE-754 double -> decimal digits in base 1e9 (max 767 digits -> 86 limbs).
    char raw[864];
    i32 n_raw = 0;
    i32 exp10 = 0;
    f64_to_exact_decimal(val, DEC_EXACT, raw, &n_raw, &exp10);

    bool use_sci = (spec == 'e' || spec == 'E');
    bool strip_zeros = (spec == 'g' || spec == 'G');
    i32 frac_prec = prec;
    if (strip_zeros) {
        i32 p = (prec == 0) ? 1 : prec;
        fmt_round_digits(raw, &n_raw, p, &exp10);
        if (raw[0] != '0' && (exp10 < -4 || exp10 >= p)) {
            use_sci = true;
            frac_prec = p - 1;
        } else {
            use_sci = false;
            frac_prec = (raw[0] != '0') ? (p - 1 - exp10) : (p - 1);
            if (frac_prec < 0) frac_prec = 0;
        }
    } else if (use_sci) {
        fmt_round_digits(raw, &n_raw, prec + 1, &exp10);
    } else {
        fmt_round_digits(raw, &n_raw, exp10 + 1 + prec, &exp10);
    }

    while (n_raw > 1 && raw[n_raw - 1] == '0')
        --n_raw;

    i32 frac_len = frac_prec;
    if (strip_zeros) {
        if (raw[0] == '0') {
            frac_len = 0;
        } else if (use_sci) {
            i32 needed = n_raw - 1;
            frac_len = needed < frac_prec ? needed : frac_prec;
        } else {
            i32 needed = n_raw - 1 - exp10;
            if (needed < 0) needed = 0;
            frac_len = needed < frac_prec ? needed : frac_prec;
        }
    }

    char ebuf[16];
    i32 elen = 0;
    i32 int_len = 1;
    if (use_sci) {
        ebuf[elen++] = (spec == 'E' || spec == 'G') ? 'E' : 'e';
        ebuf[elen++] = exp10 < 0 ? '-' : '+';
        i32 ae = exp10 < 0 ? -exp10 : exp10;
        if (ae >= 100) {
            ebuf[elen++] = (char)('0' + (ae / 100));
            ebuf[elen++] = (char)('0' + ((ae / 10) % 10));
            ebuf[elen++] = (char)('0' + (ae % 10));
        } else {
            ebuf[elen++] = (char)('0' + (ae / 10));
            ebuf[elen++] = (char)('0' + (ae % 10));
        }
    } else {
        int_len = (exp10 >= 0) ? (exp10 + 1) : 1;
    }

    char sign = neg ? '-' : (plus_sign ? '+' : 0);
    i32 body = int_len + (frac_len > 0 ? 1 + frac_len : 0) + elen;
    i32 total = body + (sign ? 1 : 0);
    i32 pad = width > total ? width - total : 0;

    if (!left_align && !zero_pad) fmt_pad(o, ' ', pad);
    if (sign) fmt_putc(o, sign);
    if (!left_align && zero_pad) fmt_pad(o, '0', pad);

    if (use_sci) {
        fmt_putc(o, raw[0]);
        if (frac_len > 0) {
            fmt_putc(o, '.');
            for (i32 i = 0; i < frac_len; ++i) {
                i32 idx = i + 1;
                fmt_putc(o, idx < n_raw ? raw[idx] : '0');
            }
        }
        fmt_puts_n(o, ebuf, (usize)elen);
    } else {
        if (exp10 >= 0) {
            for (i32 i = 0; i < int_len; ++i)
                fmt_putc(o, i < n_raw ? raw[i] : '0');
        } else {
            fmt_putc(o, '0');
        }
        if (frac_len > 0) {
            fmt_putc(o, '.');
            for (i32 j = 0; j < frac_len; ++j) {
                i32 idx = exp10 + 1 + j;
                fmt_putc(o, (idx >= 0 && idx < n_raw) ? raw[idx] : '0');
            }
        }
    }

    if (left_align) fmt_pad(o, ' ', pad);
}

usize c_vsnprintf(char *buf, usize cap, const char *fmt, va_list ap) {
    FmtOut o = {buf, cap, 0};
    for (const char *p = fmt; *p; ++p) {
        if (*p != '%') {
            fmt_putc(&o, *p);
            continue;
        }
        ++p;
        if (*p == '%') {
            fmt_putc(&o, '%');
            continue;
        }
        bool left_align = false, zero_pad = false, plus_sign = false, space_sign = false, alt_form = false;
        for (;;) {
            if (*p == '-') { left_align = true; ++p; }
            else if (*p == '0') { zero_pad = true; ++p; }
            else if (*p == '+') { plus_sign = true; ++p; }
            else if (*p == ' ') { space_sign = true; ++p; }
            else if (*p == '#') { alt_form = true; ++p; }
            else break;
        }
        (void)space_sign;
        i32 width = 0;
        if (*p == '*') {
            width = va_arg(ap, int);
            if (width < 0) { left_align = true; width = -width; }
            ++p;
        } else {
            while (*p >= '0' && *p <= '9') { width = width * 10 + (*p - '0'); ++p; }
        }
        i32 prec = -1;
        if (*p == '.') {
            ++p;
            prec = 0;
            if (*p == '*') {
                prec = va_arg(ap, int);
                ++p;
            } else {
                while (*p >= '0' && *p <= '9') { prec = prec * 10 + (*p - '0'); ++p; }
            }
        }
        int lmod = 0; // -2=hh, -1=h, 0=int, 1=long, 2=ll/j, 3=z/t
        if (*p == 'l') {
            lmod = 1; ++p;
            if (*p == 'l') { lmod = 2; ++p; }
        } else if (*p == 'h') {
            lmod = -1; ++p;
            if (*p == 'h') { lmod = -2; ++p; }
        } else if (*p == 'z' || *p == 't') {
            lmod = 3; ++p;
        } else if (*p == 'j') {
            lmod = 2; ++p;
        } else if (*p == 'L') {
            ++p;
        }

        char sp = *p;
        if (!sp) break;
        switch (sp) {
            case 'd':
            case 'i': {
                i64 v = (lmod == -2) ? (i64)(signed char)va_arg(ap, int)
                      : (lmod == -1) ? (i64)(short)va_arg(ap, int)
                      : (lmod == 0)  ? (i64)va_arg(ap, int)
                      : (lmod == 1)  ? (i64)va_arg(ap, long)
                      : (lmod == 3)  ? (i64)va_arg(ap, isize)
                                     : (i64)va_arg(ap, long long);
                bool neg = v < 0;
                u64 uv = neg ? (u64)(-(v + 1)) + 1ull : (u64)v;
                fmt_uint(&o, uv, 10, false, neg, plus_sign, width, left_align, zero_pad);
                break;
            }
            case 'u':
            case 'o':
            case 'x':
            case 'X': {
                u64 v = (lmod == -2) ? (u64)(unsigned char)va_arg(ap, unsigned int)
                      : (lmod == -1) ? (u64)(unsigned short)va_arg(ap, unsigned int)
                      : (lmod == 0)  ? (u64)va_arg(ap, unsigned int)
                      : (lmod == 1)  ? (u64)va_arg(ap, unsigned long)
                      : (lmod == 3)  ? (u64)va_arg(ap, usize)
                                     : (u64)va_arg(ap, unsigned long long);
                if (alt_form && v != 0) {
                    if (sp == 'x') fmt_puts_n(&o, "0x", 2);
                    else if (sp == 'X') fmt_puts_n(&o, "0X", 2);
                    else if (sp == 'o') fmt_putc(&o, '0');
                }
                u32 base = (sp == 'u') ? 10u : ((sp == 'o') ? 8u : 16u);
                fmt_uint(&o, v, base, sp == 'X', false, false,
                         width, left_align, zero_pad);
                break;
            }
            case 'p': {
                uintptr_t v = (uintptr_t)va_arg(ap, void *);
                fmt_puts_n(&o, "0x", 2);
                fmt_uint(&o, (u64)v, 16, false, false, false, 0, false, false);
                break;
            }
            case 'c': {
                char c = (char)va_arg(ap, int);
                fmt_putc(&o, c);
                break;
            }
            case 's': {
                const char *s = va_arg(ap, const char *);
                if (!s) s = "(null)";
                usize sl = strlen(s);
                if (prec >= 0 && (usize)prec < sl) sl = (usize)prec;
                i32 pad = width > (i32)sl ? width - (i32)sl : 0;
                if (!left_align) fmt_pad(&o, ' ', pad);
                fmt_puts_n(&o, s, sl);
                if (left_align) fmt_pad(&o, ' ', pad);
                break;
            }
            case 'f':
            case 'F':
            case 'e':
            case 'E':
            case 'g':
            case 'G': {
                f64 v = va_arg(ap, double);
                fmt_float(&o, v, sp, width, prec, left_align, zero_pad, plus_sign);
                break;
            }
            default:
                fmt_putc(&o, '%');
                fmt_putc(&o, sp);
                break;
        }
    }
    if (buf && cap > 0)
        buf[o.len < cap ? o.len : cap - 1] = '\0';
    return o.len;
}

usize c_snprintf(char *buf, usize cap, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    usize r = c_vsnprintf(buf, cap, fmt, ap);
    va_end(ap);
    return r;
}

static void vfprintf_fd(i32 fd, const char *fmt, va_list ap) {
    char stack_buf[2048];
    va_list ap2;
    va_copy(ap2, ap);
    usize n = c_vsnprintf(stack_buf, sizeof(stack_buf), fmt, ap);
    if (n < sizeof(stack_buf)) {
        (void)sys_write_all(fd, stack_buf, n);
    } else {
        char *heap = (char *)sys_alloc(n + 1);
        if (heap) {
            (void)c_vsnprintf(heap, n + 1, fmt, ap2);
            (void)sys_write_all(fd, heap, n);
            sys_free(heap);
        }
    }
    va_end(ap2);
}

void c_fprintf_fd(i32 fd, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf_fd(fd, fmt, ap);
    va_end(ap);
}

void c_printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf_fd(1, fmt, ap);
    va_end(ap);
}

void c_eprintf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf_fd(2, fmt, ap);
    va_end(ap);
}

// ============================================================================
// Number parsing (strtoll, strtoull, strtod, strtof)
// ============================================================================

static bool is_space(char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f';
}

u64 c_strtoull(const char *s, const char **endptr, int base) {
    const char *p = s;
    while (is_space(*p)) ++p;
    bool neg = false;
    if (*p == '-') { neg = true; ++p; }
    else if (*p == '+') { ++p; }

    if (base == 0) {
        if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) { base = 16; p += 2; }
        else if (p[0] == '0') { base = 8; ++p; }
        else { base = 10; }
    } else if (base == 16 && p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
        p += 2;
    }

    const char *digits_start = p;
    u64 val = 0;
    bool overflow = false;
    while (*p) {
        int d = -1;
        if (*p >= '0' && *p <= '9') d = *p - '0';
        else if (*p >= 'a' && *p <= 'z') d = *p - 'a' + 10;
        else if (*p >= 'A' && *p <= 'Z') d = *p - 'A' + 10;
        if (d < 0 || d >= base) break;
        if (!overflow) {
            u64 mul;
            if (__builtin_mul_overflow(val, (u64)base, &mul) || __builtin_add_overflow(mul, (u64)d, &val)) {
                overflow = true;
                val = UINT64_MAX;
            }
        }
        ++p;
    }
    if (p == digits_start) {
        if (endptr) *endptr = s;
        return 0;
    }
    if (endptr) *endptr = p;
    if (overflow) {
        *cpp_errno_ptr() = 34; // ERANGE
        return UINT64_MAX;
    }
    return neg ? (u64)(-(i64)val) : val;
}

i64 c_strtoll(const char *s, const char **endptr, int base) {
    const char *p = s;
    while (is_space(*p)) ++p;
    bool neg = false;
    if (*p == '-') { neg = true; ++p; }
    else if (*p == '+') { ++p; }

    if (base == 0) {
        if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) { base = 16; p += 2; }
        else if (p[0] == '0') { base = 8; ++p; }
        else { base = 10; }
    } else if (base == 16 && p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
        p += 2;
    }

    const char *digits_start = p;
    u64 max_mag = neg ? ((u64)INT64_MAX + 1ull) : (u64)INT64_MAX;
    u64 val = 0;
    bool overflow = false;
    while (*p) {
        int d = -1;
        if (*p >= '0' && *p <= '9') d = *p - '0';
        else if (*p >= 'a' && *p <= 'z') d = *p - 'a' + 10;
        else if (*p >= 'A' && *p <= 'Z') d = *p - 'A' + 10;
        if (d < 0 || d >= base) break;
        if (!overflow) {
            u64 mul;
            if (__builtin_mul_overflow(val, (u64)base, &mul) || __builtin_add_overflow(mul, (u64)d, &val) || val > max_mag) {
                overflow = true;
                val = max_mag;
            }
        }
        ++p;
    }
    if (p == digits_start) {
        if (endptr) *endptr = s;
        return 0;
    }
    if (endptr) *endptr = p;
    if (overflow) {
        *cpp_errno_ptr() = 34; // ERANGE
        return neg ? INT64_MIN : INT64_MAX;
    }
    if (neg) {
        if (val == (u64)INT64_MAX + 1ull) return INT64_MIN;
        return -(i64)val;
    }
    return (i64)val;
}

static int compare_decimal_to_exact_f64(const char *s, f64 mag, DecimalOffset offset);

// Only tiny, inexact results report underflow. The smallest normal is
// special: with full precision and an unbounded exponent the rounding
// threshold is a quarter of a subnormal step below that value.
static bool decimal_underflow(const char *s, f64 mag, bool single) {
    // The hex reader has already checked its discarded bits.
    const char *p = s;
    while (is_space(*p)) ++p;
    if (*p == '+' || *p == '-') ++p;
    if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) return false;
    if (single && mag == 0x1p-126)
        return compare_decimal_to_exact_f64(s, 0x1.ffffffp-127, DEC_EXACT) < 0;
    if (!single && mag == 0x1p-1022)
        return compare_decimal_to_exact_f64(s, 0x0.fffffffffffffp-1022, DEC_THREE_QUARTERS) < 0;
    return compare_decimal_to_exact_f64(s, mag, DEC_EXACT) != 0;
}

// The 19-digit approximation has less than one ULP of error. For values
// near a rounding boundary, compare the original digits to the two exact
// midpoints. At a tie, the low bit of the candidate decides both directions.
static f64 round_decimal(const char *s, f64 v) {
    u64 bits = f64_to_u64(v);
    if (bits > 0) {
        f64 prev = u64_to_f64(bits - 1);
        int cmp = compare_decimal_to_exact_f64(s, prev, DEC_MIDPOINT);
        if (cmp < 0 || (cmp == 0 && (bits & 1))) return prev;
    }
    if (!c_isinf(v)) {
        int cmp = compare_decimal_to_exact_f64(s, v, DEC_MIDPOINT);
        if (cmp > 0 || (cmp == 0 && (bits & 1))) return u64_to_f64(bits + 1);
    }
    return v;
}

static const f64 g_pow10_pos[] = {
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9,
    1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19,
    1e20, 1e21, 1e22
};

// Start at the exponent marker. Leave it unconsumed if no digits follow.
// A long mantissa can cancel a large exponent. Keep enough exponent
// digits to cover the full input on all supported platforms.
static i64 parse_exponent(const char **cursor) {
    const char *p = *cursor + 1;
    bool neg = *p == '-';
    if (neg || *p == '+') ++p;
    if (*p < '0' || *p > '9') return 0;
    i64 e = 0;
    do {
        if (e < (1ll << 55)) e = 10 * e + (*p - '0');
        ++p;
    } while (*p >= '0' && *p <= '9');
    *cursor = p;
    return neg ? -e : e;
}

// strtod and strtof accept 0x-prefixed hexadecimal literals. Keep at least
// 61 significant bits, plus a sticky bit for the discarded tail, and round
// once to the destination format. This also covers subnormal results.
static f64 parse_hex(const char *p, const char **endptr, bool single) {
    const char *start = p;
    p += 2;
    u64 sig = 0;
    i64 exponent = 0;
    bool fraction = false, any = false, sticky = false;
    for (;; ++p) {
        unsigned digit;
        if (*p >= '0' && *p <= '9') digit = *p - '0';
        else if (*p >= 'a' && *p <= 'f') digit = *p - 'a' + 10;
        else if (*p >= 'A' && *p <= 'F') digit = *p - 'A' + 10;
        else if (*p == '.' && !fraction) {
            fraction = true;
            continue;
        } else break;
        any = true;
        if (fraction) exponent -= 4;
        if (sig < (1ull << 60))
            sig = (sig << 4) | digit;
        else {
            exponent += 4;
            sticky |= digit != 0;
        }
    }
    if (!any) {
        // In "0x" alone, the leading decimal zero is the only valid digit.
        if (endptr) *endptr = start + 1;
        return 0;
    }
    if (*p == 'p' || *p == 'P')
        exponent += parse_exponent(&p);
    if (endptr) *endptr = p;
    if (sig == 0) return 0;

    int leading = 63 - (int)pbrt_clz64(sig);
    int minBit = single ? -149 : -1074, maxBit = single ? 127 : 1023;
    if (exponent + leading < minBit - 1 || exponent + leading > maxBit) {
        *cpp_errno_ptr() = 34; // ERANGE
        return exponent + leading > maxBit ? PBRT_INF_D : 0;
    }
    int fractionBits = single ? 23 : 52;
    int shift = leading - fractionBits;
    if (exponent + shift < minBit) shift = minBit - (int)exponent;
    if (shift > 0) {
        u64 half = 1ull << (shift - 1);
        u64 kept = shift == 64 ? 0 : sig >> shift;
        bool tail = sticky || (sig & (half - 1));
        if ((sig & half) && (tail || (kept & 1))) ++kept;
        // An exact subnormal is valid. Report underflow for a tiny,
        // inexact value unless full-precision rounding makes it normal.
        if (exponent + leading < minBit + fractionBits && (tail || (sig & half))) {
            bool normal = kept == (1ull << fractionBits) && (sig & (half >> 1));
            if (!normal) *cpp_errno_ptr() = 34; // ERANGE
        }
        sig = kept;
        exponent += shift;
    }
    f64 result = c_ldexp((f64)sig, (int)exponent);
    if (result == 0 || c_isinf(result)) *cpp_errno_ptr() = 34; // ERANGE
    return result;
}

static f64 parse_float(const char *s, const char **endptr, bool single) {
    const char *p = s;
    while (is_space(*p)) ++p;
    bool neg = false;
    if (*p == '-') { neg = true; ++p; }
    else if (*p == '+') { ++p; }

    if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
        f64 value = parse_hex(p, endptr, single);
        return neg ? -value : value;
    }

    // inf / infinity / nan (case-insensitive)
    if ((p[0] == 'i' || p[0] == 'I') && (p[1] == 'n' || p[1] == 'N') && (p[2] == 'f' || p[2] == 'F')) {
        p += 3;
        if ((p[0] == 'i' || p[0] == 'I') && (p[1] == 'n' || p[1] == 'N') &&
            (p[2] == 'i' || p[2] == 'I') && (p[3] == 't' || p[3] == 'T') &&
            (p[4] == 'y' || p[4] == 'Y'))
            p += 5;
        if (endptr) *endptr = p;
        return neg ? -PBRT_INF_D : PBRT_INF_D;
    }
    if ((p[0] == 'n' || p[0] == 'N') && (p[1] == 'a' || p[1] == 'A') && (p[2] == 'n' || p[2] == 'N')) {
        p += 3;
        if (endptr) *endptr = p;
        return PBRT_NAN_D;
    }

    // Collect up to 19 significant decimal digits in u64 (fits exactly in 64-bit)
    u64 sig = 0;
    i32 sig_digits = 0;
    i64 exp10 = 0;
    bool any_digit = false;

    while (*p >= '0' && *p <= '9') {
        any_digit = true;
        int d = *p - '0';
        if (sig == 0 && d == 0) {
            ++p;
            continue;
        }
        if (sig_digits < 19) {
            sig = sig * 10ull + (u64)d;
            ++sig_digits;
        } else {
            ++exp10;
        }
        ++p;
    }
    if (*p == '.') {
        ++p;
        while (*p >= '0' && *p <= '9') {
            any_digit = true;
            int d = *p - '0';
            if (sig == 0 && d == 0) {
                --exp10;
                ++p;
                continue;
            }
            if (sig_digits < 19) {
                sig = sig * 10ull + (u64)d;
                ++sig_digits;
                --exp10;
            }
            ++p;
        }
    }
    if (!any_digit) {
        if (endptr) *endptr = s;
        return 0.0;
    }
    if (*p == 'e' || *p == 'E')
        exp10 += parse_exponent(&p);
    if (endptr) *endptr = p;
    if (sig == 0)
        return neg ? -0.0 : 0.0;

    // Exact single-rounding Clinger fast path (<= 15 digits, |exp10| <= 22)
    if (sig_digits <= 15 && exp10 >= 0 && exp10 <= 22) {
        f64 val = (f64)sig * g_pow10_pos[exp10];
        return neg ? -val : val;
    }
    if (sig_digits <= 15 && exp10 < 0 && -exp10 <= 22) {
        f64 val = (f64)sig / g_pow10_pos[-exp10];
        return neg ? -val : val;
    }

    // Effective base-10 exponent of the leading digit guarantees overflow/underflow bounds
    i64 eff_exp = exp10 + sig_digits - 1;
    if (eff_exp > 309) {
        *cpp_errno_ptr() = 34; // ERANGE
        return neg ? -PBRT_INF_D : PBRT_INF_D;
    }
    if (eff_exp < -325) {
        *cpp_errno_ptr() = 34; // ERANGE
        return neg ? -0.0 : 0.0;
    }

    static const f64 pow10_pos_dd[9][2] = {
        { 0x1.4000000000000p+3,    0x0.0p+0 },                  // 10^1
        { 0x1.9000000000000p+6,    0x0.0p+0 },                  // 10^2
        { 0x1.3880000000000p+13,   0x0.0p+0 },                  // 10^4
        { 0x1.7d78400000000p+26,   0x0.0p+0 },                  // 10^8
        { 0x1.1c37937e08000p+53,   0x0.0p+0 },                  // 10^16
        { 0x1.3b8b5b5056e17p+106, -0x1.3107f00000000p+52 },     // 10^32
        { 0x1.84f03e93ff9f5p+212, -0x1.2ac340948e389p+157 },    // 10^64
        { 0x1.27748f9301d32p+425, -0x1.901cc86649e4ap+371 },    // 10^128
        { 0x1.54fdd7f73bf3cp+850, -0x1.7222446fe4670p+795 },    // 10^256
    };
    static const f64 pow10_neg_dd[9][2] = {
        { 0x1.999999999999ap-4,   -0x1.999999999999ap-58 },     // 10^-1
        { 0x1.47ae147ae147bp-7,   -0x1.eb851eb851eb8p-63 },     // 10^-2
        { 0x1.a36e2eb1c432dp-14,  -0x1.6a161e4f765fep-68 },     // 10^-4
        { 0x1.5798ee2308c3ap-27,  -0x1.03023df2d4c94p-82 },     // 10^-8
        { 0x1.cd2b297d889bcp-54,   0x1.5b4c2ebe68799p-109 },    // 10^-16
        { 0x1.9f623d5a8a733p-107, -0x1.a2cc10f3892d4p-161 },    // 10^-32
        { 0x1.50ffd44f4a73dp-213,  0x1.a53f2398d747bp-268 },    // 10^-64
        { 0x1.bba08cf8c979dp-426, -0x1.afa9c1a60497dp-480 },    // 10^-128
        { 0x1.8062864ac6f43p-851,  0x1.39fa911155ff0p-906 },    // 10^-256
    };

    // Exact conversion of 64-bit unsigned significand into double-double (vh, vl)
    u64 hi_bits = (sig >> 11) << 11;
    f64 s_hi = (f64)hi_bits;
    f64 s_lo = (f64)(sig - hi_bits);
    f64 vh = s_hi + s_lo;
    f64 vl = (s_hi - vh) + s_lo;

    f64 val;
    if (exp10 >= 0) {
        // Prescale down by 2^-64 so intermediate products never overflow DBL_MAX
        vh = c_ldexp(vh, -64);
        vl = c_ldexp(vl, -64);
        u32 e = (u32)exp10;
        for (i32 i = 0; i < 9 && e; ++i, e >>= 1) {
            if (e & 1u) {
                f64 bh = pow10_pos_dd[i][0], bl = pow10_pos_dd[i][1];
                f64 pr = vh * bh;
                f64 er = c_fma(vh, bh, -pr) + vh * bl + vl * bh;
                f64 nh = pr + er;
                vl = (pr - nh) + er;
                vh = nh;
            }
        }
        val = c_ldexp(vh + vl, 64);
    } else {
        // Prescale up by 2^+256 so intermediate products stay normal down to DBL_TRUE_MIN
        vh = c_ldexp(vh, 256);
        vl = c_ldexp(vl, 256);
        u32 e = (u32)(-exp10);
        for (i32 i = 0; i < 9 && e; ++i, e >>= 1) {
            if (e & 1u) {
                f64 bh = pow10_neg_dd[i][0], bl = pow10_neg_dd[i][1];
                f64 pr = vh * bh;
                f64 er = c_fma(vh, bh, -pr) + vh * bl + vl * bh;
                f64 nh = pr + er;
                vl = (pr - nh) + er;
                vh = nh;
            }
        }
        val = c_ldexp(vh + vl, -256);
    }
    // A significand longer than 19 digits lost its tail, and subnormal
    // conversion may round twice. For shorter normal inputs the low part
    // gives the distance to the rounding boundary in the scaled binade.
    f64 binade = u64_to_f64(f64_to_u64(vh) & 0x7ff0000000000000ull);
    f64 half = binade * 0x1p-53;
    if (vh == binade && vl < 0) half *= .5;
    if (sig_digits == 19 || val <= 0x1p-1022 || c_isinf(val) ||
        c_fabs(vl) >= half - binade * 0x1p-80)
        val = round_decimal(s, val);
    if (c_isinf(val) || val == 0.0 ||
        (!single && val <= 0x1p-1022 && decimal_underflow(s, val, false)))
        *cpp_errno_ptr() = 34; // ERANGE
    return neg ? -val : val;
}

static int compare_decimal_to_exact_f64(const char *s, f64 mag, DecimalOffset offset) {
    char mid_raw[864];
    i32 mid_len = 0, mid_exp10 = 0;
    f64_to_exact_decimal(mag, offset, mid_raw, &mid_len, &mid_exp10);
    while (mid_len > 1 && mid_raw[mid_len - 1] == '0')
        --mid_len;

    const char *p = s;
    while (is_space(*p)) ++p;
    if (*p == '-' || *p == '+') ++p;

    const char *first_nz = nullptr;
    i64 src_exp10 = 0;
    while (*p >= '0' && *p <= '9') {
        if (!first_nz) {
            if (*p != '0') first_nz = p;
        } else {
            ++src_exp10;
        }
        ++p;
    }
    if (*p == '.') {
        ++p;
        while (*p >= '0' && *p <= '9') {
            if (!first_nz) {
                --src_exp10;
                if (*p != '0') first_nz = p;
            }
            ++p;
        }
    }
    const char *sig_end = p;
    if (!first_nz) return -1;
    if (*p == 'e' || *p == 'E')
        src_exp10 += parse_exponent(&p);
    if (src_exp10 != mid_exp10)
        return (src_exp10 > mid_exp10) ? 1 : -1;

    const char *sp = first_nz;
    i32 mi = 0;
    for (;;) {
        while (sp < sig_end && *sp == '.') ++sp;
        bool has_s = (sp < sig_end);
        if (!has_s && mi >= mid_len)
            return 0;
        char sd = has_s ? *sp++ : '0';
        char md = (mi < mid_len) ? mid_raw[mi++] : '0';
        if (sd != md)
            return (sd > md) ? 1 : -1;
    }
}

f64 c_strtod(const char *s, const char **endptr) {
    return parse_float(s, endptr, false);
}

f32 c_strtof(const char *s, const char **endptr) {
    f64 val = parse_float(s, endptr, true);
    if (!c_isfinite(val) || val == 0.0)
        return (f32)val;
    bool neg = val < 0.0;
    f64 mag = neg ? -val : val;
    // Avoid f64 -> f32 double-rounding whenever mag lands exactly on an f32 midpoint.
    bool is_mid = false;
    if (mag >= 0x1.0p-126 && mag < 0x1.0p+128) {
        u64 bits = __builtin_bit_cast(u64, mag);
        is_mid = (bits & 0x1FFFFFFFULL) == 0x10000000ULL;
    } else if (mag >= 0x1.0p-150 && mag < 0x1.0p-126) {
        f64 sc = mag * 0x1.0p+150;
        f64 fl = c_floor(sc);
        if (sc == fl) {
            u64 iv = (u64)fl;
            is_mid = (iv & 1ULL) != 0ULL;
        }
    }
    if (is_mid) {
        int dir = compare_decimal_to_exact_f64(s, mag, DEC_EXACT);
        if (dir != 0) {
            u64 bits = __builtin_bit_cast(u64, mag);
            bits = (dir > 0) ? (bits + 1ULL) : (bits - 1ULL);
            mag = __builtin_bit_cast(f64, bits);
        }
    }
    f32 res = neg ? -(f32)mag : (f32)mag;
    if (c_isinf((f64)res) || res == 0.0f)
        *cpp_errno_ptr() = 34; // ERANGE
    else if (c_fabsf(res) <= 0x1p-126f && decimal_underflow(s, c_fabsf(res), true))
        *cpp_errno_ptr() = 34; // ERANGE
    return res;
}

// ============================================================================
// Environment Variables
// ============================================================================

char **g_sys_envp = nullptr;

#if defined(__linux__)
static usize g_sys_page_size = 0;

void sys_set_page_size(usize ps) {
    if (ps >= 4096u && ps <= (1u << 20) && (ps & (ps - 1u)) == 0)
        __atomic_store_n(&g_sys_page_size, ps, __ATOMIC_RELAXED);
}

usize sys_page_size(void) {
    usize ps = __atomic_load_n(&g_sys_page_size, __ATOMIC_RELAXED);
    if (PBRT_LIKELY(ps != 0))
        return ps;
    ps = 4096u;
    char **p = g_sys_envp;
    if (p) {
        while (*p) ++p;
        const u64 *aux = (const u64 *)(p + 1);
        for (usize i = 0; aux[i] != 0 && i < 256; i += 2) {
            if (aux[i] == 6u) { // AT_PAGESZ
                u64 v = aux[i + 1];
                if (v >= 4096u && v <= (1u << 20) && (v & (v - 1u)) == 0)
                    ps = (usize)v;
                break;
            }
        }
    }
    __atomic_store_n(&g_sys_page_size, ps, __ATOMIC_RELAXED);
    return ps;
}
#elif defined(__APPLE__)
void  sys_set_page_size(usize ps) { (void)ps; }
usize sys_page_size(void) { return 16384u; }
#else
void  sys_set_page_size(usize ps) { (void)ps; }
usize sys_page_size(void) { return 4096u; }
#endif

#ifdef __APPLE__
extern char **sys_macos_environ(void);
#endif

const char *sys_getenv(const char *name) {
    if (!name || !name[0])
        return nullptr;
    char **envp = g_sys_envp;
#ifdef __APPLE__
    if (!envp) {
        envp = sys_macos_environ();
        if (envp) g_sys_envp = envp;
    }
#endif
    if (!envp)
        return nullptr;
    usize nlen = strlen(name);
    for (char **e = envp; *e; ++e) {
        const char *entry = *e;
        if (strncmp(entry, name, nlen) == 0 && entry[nlen] == '=')
            return entry + nlen + 1;
    }
    return nullptr;
}

// ============================================================================
// Timing & Peak RSS
// ============================================================================

f64 sys_time_sec(void) {
    return (f64)sys_clock_monotonic_ns() * 1e-9;
}

#if defined(__linux__)
f64 sys_peak_rss_mb(void) {
    usize sz = 0;
    u8 *buf = sys_read_entire_file("/proc/self/status", &sz);
    if (!buf)
        return 0.0;
    const char *p = c_strstr((const char *)buf, "VmHWM:");
    f64 mb = 0.0;
    if (p) {
        p += 6;
        i64 kb = c_strtoll(p, nullptr, 10);
        mb = (f64)kb / 1000.0; // decimal MB matching project README convention
    }
    sys_free(buf);
    return mb;
}
#endif
