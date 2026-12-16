// c/src/sys/io_fmt.c — Zero-libc file I/O, printf/snprintf, strtoll/strtod, timers, Peak RSS.
#include "io_fmt.h"
#include "math.h"
#include "mem.h"
#include "syscall.h"

bool sys_write_all(i32 fd, const void *buf, usize len) {
    const u8 *p = (const u8 *)buf;
    usize left = len;
    while (left > 0) {
        isize w = sys_write(fd, p, left);
        if (w < 0) {
            if (w == -EINTR) continue;
            return false;
        }
        p += (usize)w;
        left -= (usize)w;
    }
    return true;
}

bool sys_file_exists(const char *path) {
    i32 fd = sys_openat(AT_FDCWD, path, O_RDONLY | O_CLOEXEC, 0);
    if (fd < 0)
        return false;
    (void)sys_close(fd);
    return true;
}

i64 sys_file_size(const char *path) {
    i32 fd = sys_openat(AT_FDCWD, path, O_RDONLY | O_CLOEXEC, 0);
    if (fd < 0)
        return -1;
    SysStat st;
    i32 r = sys_fstat(fd, &st);
    (void)sys_close(fd);
    return r == 0 ? st.st_size : -1;
}

u8 *sys_read_entire_file(const char *path, usize *out_size) {
    if (out_size) *out_size = 0;
    i32 fd = sys_openat(AT_FDCWD, path, O_RDONLY | O_CLOEXEC, 0);
    if (fd < 0)
        return nullptr;
    SysStat st;
    if (sys_fstat(fd, &st) != 0) {
        (void)sys_close(fd);
        return nullptr;
    }
    if (st.st_size > 0) {
        usize sz = (usize)st.st_size;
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
    i32 fd = sys_openat(AT_FDCWD, path, O_RDONLY | O_CLOEXEC, 0);
    if (fd < 0)
        return nullptr;
    SysStat st;
    if (sys_fstat(fd, &st) != 0) {
        (void)sys_close(fd);
        return nullptr;
    }
    usize sz = st.st_size > 0 ? (usize)st.st_size : 0;
    if (sz == 0) {
        (void)sys_close(fd);
        u8 *empty = (u8 *)sys_alloc_zero(1);
        if (out_size) *out_size = 0;
        if (out_is_mmap) *out_is_mmap = false;
        return empty;
    }
    if (sz < 16u * 1024u * 1024u) {
        (void)sys_close(fd);
        u8 *buf = sys_read_entire_file(path, out_size);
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
    i32 fd = sys_openat(AT_FDCWD, path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0)
        return false;
    bool ok = sys_write_all(fd, data, size);
    if (sys_close(fd) != 0)
        ok = false;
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

static void fmt_float(FmtOut *o, f64 val, char spec, i32 width, i32 prec,
                      bool left_align, bool zero_pad, bool plus_sign) {
    char tmp[128];
    usize n = 0;
    bool neg = (f64_to_u64(val) >> 63) != 0;
    if (c_isnan(val)) {
        const char *s = "nan";
        n = 3;
        memcpy(tmp, s, 3);
        neg = false;
    } else if (c_isinf(val)) {
        const char *s = "inf";
        n = 3;
        memcpy(tmp, s, 3);
    } else {
        f64 av = c_fabs(val);
        if (prec < 0) prec = 6;
        if (prec > 15) prec = 15;

        bool use_sci = (spec == 'e' || spec == 'E');
        bool strip_zeros = (spec == 'g' || spec == 'G');
        i32 exp10 = 0;
        if (av > 0.0) {
            f64 lg = c_log10(av);
            exp10 = (i32)c_floor(lg);
        }
        if (strip_zeros) {
            if (prec == 0) prec = 1;
            if (av > 0.0 && (exp10 < -4 || exp10 >= prec)) {
                use_sci = true;
                prec -= 1;
            } else {
                use_sci = false;
                prec = (av > 0.0) ? (prec - 1 - exp10) : (prec - 1);
                if (prec < 0) prec = 0;
            }
        }

        if (use_sci) {
            f64 mant = av;
            if (av > 0.0) {
                mant = av / c_pow(10.0, (f64)exp10);
                // Guard rounding boundary
                if (mant >= 10.0) { mant *= 0.1; ++exp10; }
                else if (mant < 1.0 && mant > 0.0) { mant *= 10.0; --exp10; }
            }
            f64 p10 = c_pow(10.0, (f64)prec);
            u64 scaled = (u64)c_floor(mant * p10 + 0.5);
            u64 lim = (u64)(10.0 * p10 + 0.5);
            if (scaled >= lim) {
                scaled /= 10;
                ++exp10;
            }
            u64 ip = scaled / (u64)(p10 + 0.5);
            u64 fp = scaled % (u64)(p10 + 0.5);
            tmp[n++] = (char)('0' + (ip % 10));
            if (prec > 0) {
                tmp[n++] = '.';
                char fbuf[20];
                for (i32 i = prec - 1; i >= 0; --i) {
                    fbuf[i] = (char)('0' + (fp % 10));
                    fp /= 10;
                }
                usize fn = (usize)prec;
                if (strip_zeros) {
                    while (fn > 0 && fbuf[fn - 1] == '0') --fn;
                    if (fn == 0) --n; // drop '.'
                }
                for (usize i = 0; i < fn; ++i)
                    tmp[n++] = fbuf[i];
            }
            tmp[n++] = (spec == 'E' || spec == 'G') ? 'E' : 'e';
            tmp[n++] = exp10 < 0 ? '-' : '+';
            i32 ae = exp10 < 0 ? -exp10 : exp10;
            if (ae >= 100) {
                tmp[n++] = (char)('0' + (ae / 100));
                tmp[n++] = (char)('0' + ((ae / 10) % 10));
                tmp[n++] = (char)('0' + (ae % 10));
            } else {
                tmp[n++] = (char)('0' + (ae / 10));
                tmp[n++] = (char)('0' + (ae % 10));
            }
        } else {
            if (av >= 1e18) {
                // Fallback to scientific for huge fixed numbers
                fmt_float(o, val, 'e', width, prec, left_align, zero_pad, plus_sign);
                return;
            }
            f64 p10 = c_pow(10.0, (f64)prec);
            f64 rounded = c_floor(av * p10 + 0.5);
            u64 ip = (u64)c_floor(rounded / p10);
            u64 fp = (u64)(rounded - (f64)ip * p10 + 0.5);
            u64 p10i = (u64)(p10 + 0.5);
            if (prec > 0 && fp >= p10i) {
                fp -= p10i;
                ++ip;
            }
            char ibuf[24];
            usize in = 0;
            if (ip == 0) ibuf[in++] = '0';
            else {
                while (ip > 0) { ibuf[in++] = (char)('0' + (ip % 10)); ip /= 10; }
            }
            for (usize i = in; i-- > 0;)
                tmp[n++] = ibuf[i];
            if (prec > 0) {
                tmp[n++] = '.';
                char fbuf[20];
                for (i32 i = prec - 1; i >= 0; --i) {
                    fbuf[i] = (char)('0' + (fp % 10));
                    fp /= 10;
                }
                usize fn = (usize)prec;
                if (strip_zeros) {
                    while (fn > 0 && fbuf[fn - 1] == '0') --fn;
                    if (fn == 0) --n;
                }
                for (usize i = 0; i < fn; ++i)
                    tmp[n++] = fbuf[i];
            }
        }
    }

    char sign = neg ? '-' : (plus_sign ? '+' : 0);
    i32 total = (i32)n + (sign ? 1 : 0);
    i32 pad = width > total ? width - total : 0;
    if (!left_align && !zero_pad) fmt_pad(o, ' ', pad);
    if (sign) fmt_putc(o, sign);
    if (!left_align && zero_pad) fmt_pad(o, '0', pad);
    fmt_puts_n(o, tmp, n);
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
        bool left_align = false, zero_pad = false, plus_sign = false;
        for (;;) {
            if (*p == '-') { left_align = true; ++p; }
            else if (*p == '0') { zero_pad = true; ++p; }
            else if (*p == '+') { plus_sign = true; ++p; }
            else break;
        }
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
        int lmod = 0; // 0=int, 1=long/size, 2=ll
        if (*p == 'l') {
            lmod = 1; ++p;
            if (*p == 'l') { lmod = 2; ++p; }
        } else if (*p == 'z') {
            lmod = 1; ++p;
        }

        char sp = *p;
        if (!sp) break;
        switch (sp) {
            case 'd':
            case 'i': {
                i64 v = (lmod == 0) ? (i64)va_arg(ap, int)
                      : (lmod == 1) ? (i64)va_arg(ap, long)
                                    : (i64)va_arg(ap, long long);
                bool neg = v < 0;
                u64 uv = neg ? (u64)(-(v + 1)) + 1ull : (u64)v;
                fmt_uint(&o, uv, 10, false, neg, plus_sign, width, left_align, zero_pad);
                break;
            }
            case 'u':
            case 'x':
            case 'X': {
                u64 v = (lmod == 0) ? (u64)va_arg(ap, unsigned int)
                      : (lmod == 1) ? (u64)va_arg(ap, unsigned long)
                                    : (u64)va_arg(ap, unsigned long long);
                fmt_uint(&o, v, sp == 'u' ? 10 : 16, sp == 'X', false, false,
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
            if (ckd_mul(&mul, val, (u64)base) || ckd_add(&val, mul, (u64)d)) {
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
    return neg ? (overflow ? UINT64_MAX : (u64)(-(i64)val)) : val;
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
            if (ckd_mul(&mul, val, (u64)base) || ckd_add(&val, mul, (u64)d) || val > max_mag) {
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
    if (overflow) return neg ? INT64_MIN : INT64_MAX;
    if (neg) {
        if (val == (u64)INT64_MAX + 1ull) return INT64_MIN;
        return -(i64)val;
    }
    return (i64)val;
}

static const f64 g_pow10_pos[] = {
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9,
    1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19,
    1e20, 1e21, 1e22
};

f64 c_strtod(const char *s, const char **endptr) {
    const char *p = s;
    while (is_space(*p)) ++p;
    bool neg = false;
    if (*p == '-') { neg = true; ++p; }
    else if (*p == '+') { ++p; }

    // inf / nan
    if ((p[0] == 'i' || p[0] == 'I') && (p[1] == 'n' || p[1] == 'N') && (p[2] == 'f' || p[2] == 'F')) {
        p += 3;
        if ((p[0] == 'i' || p[0] == 'I') && strncmp(p, "inity", 5) == 0) p += 5;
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
    i32 exp10 = 0;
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
    if (*p == 'e' || *p == 'E') {
        const char *ep = p + 1;
        bool eneg = false;
        if (*ep == '-') { eneg = true; ++ep; }
        else if (*ep == '+') { ++ep; }
        if (*ep >= '0' && *ep <= '9') {
            i32 ev = 0;
            while (*ep >= '0' && *ep <= '9') {
                if (ev < 100000) ev = ev * 10 + (*ep - '0');
                ++ep;
            }
            exp10 += eneg ? -ev : ev;
            p = ep;
        }
    }
    if (endptr) *endptr = p;
    if (sig == 0)
        return neg ? -0.0 : 0.0;

    f64 val = (f64)sig;
    if (exp10 >= 0 && exp10 <= 22) {
        val *= g_pow10_pos[exp10];
    } else if (exp10 < 0 && -exp10 <= 22) {
        val /= g_pow10_pos[-exp10];
    } else if (exp10 > 308) {
        val = PBRT_INF_D;
    } else if (exp10 < -340) {
        val = 0.0;
    } else if (exp10 > 0) {
        i32 e = exp10;
        while (e > 22) { val *= 1e22; e -= 22; }
        val *= g_pow10_pos[e];
    } else {
        i32 e = -exp10;
        while (e > 22) { val /= 1e22; e -= 22; }
        val /= g_pow10_pos[e];
    }
    return neg ? -val : val;
}

f32 c_strtof(const char *s, const char **endptr) {
    return (f32)c_strtod(s, endptr);
}

// ============================================================================
// Timing & Peak RSS
// ============================================================================

f64 sys_time_sec(void) {
    return (f64)sys_clock_monotonic_ns() * 1e-9;
}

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
