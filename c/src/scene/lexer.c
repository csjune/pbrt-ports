// c/src/scene/lexer.c — Zero-CRT C23 PBRT-v4 Streaming/Mmap Lexer & Fast #556 Number Parsers.
#include "scene/parser.h"
#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/mem.h"
#include "sys/syscall.h"

// ============================================================================
// Character Classification Table & Powers of 10 (Clinger Fast Path)
// ============================================================================

enum : u8 {
    CH_WS    = 1u << 0, // ' ', '\t', '\n', '\r'
    CH_DELIM = 1u << 1, // WS | '[' | ']' | '"' | '#'
};

static const u8 g_char_cls[256] = {
    [' ']  = CH_WS | CH_DELIM,
    ['\t'] = CH_WS | CH_DELIM,
    ['\n'] = CH_WS | CH_DELIM,
    ['\r'] = CH_WS | CH_DELIM,
    ['[']  = CH_DELIM,
    [']']  = CH_DELIM,
    ['"']  = CH_DELIM,
    ['#']  = CH_DELIM,
};

PBRT_INLINE bool is_ws_byte(u8 c)    { return (g_char_cls[c] & CH_WS) != 0; }
PBRT_INLINE bool is_delim_byte(u8 c) { return (g_char_cls[c] & CH_DELIM) != 0; }

// Exact IEEE-754 double powers of 10 (10^0 .. 10^22 fit in 53-bit significand with 0 ULP error)
static const f64 g_pow10_exact[23] = {
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,
    1e8,  1e9,  1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
    1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
};

// ============================================================================
// Error Helpers & Scratch Buffer
// ============================================================================

static const char *copy_tok_snippet(char buf[65], const char *s, usize len) {
    usize n = len < 64 ? len : 64;
    if (n > 0 && s)
        memcpy(buf, s, n);
    buf[n] = '\0';
    return buf;
}

static void set_parse_err(PbrtParseError *dst, PbrtFileLoc loc, const char *fmt, ...)
    __attribute__((format(printf, 3, 4)));

static void set_parse_err(PbrtParseError *dst, PbrtFileLoc loc, const char *fmt, ...) {
    if (!dst)
        return;
    dst->has_error = true;
    pbrt_parse_error_set_loc(dst, loc);
    va_list ap;
    va_start(ap, fmt);
    (void)c_vsnprintf(dst->message, sizeof(dst->message), fmt, ap);
    va_end(ap);
}

static bool lex_scratch_ensure(PbrtLexer *lex, usize need) {
    if (need <= lex->scratch_cap)
        return true;
    usize ncap = lex->scratch_cap ? lex->scratch_cap * 2 : 256;
    while (ncap < need)
        ncap *= 2;
    char *nb = (char *)sys_realloc(lex->scratch, ncap);
    if (!nb)
        return false;
    lex->scratch     = nb;
    lex->scratch_cap = ncap;
    return true;
}

PBRT_INLINE PbrtFileLoc lex_loc_at(const PbrtLexer *lex, const char *ptr) {
    return (PbrtFileLoc){
        .filename = lex->filename,
        .line     = lex->line,
        .column   = (u32)((usize)(ptr - lex->line_start) + 1u),
    };
}

// ============================================================================
// Source Opening (Plain File / Mmap / Gzip / Stdin / Memory)
// ============================================================================

static u8 *read_stdin_all(usize *out_len) {
    if (out_len)
        *out_len = 0;
    usize cap = 65536;
    usize got = 0;
    u8 *buf = (u8 *)sys_alloc(cap + 1);
    if (!buf)
        return nullptr;
    for (;;) {
        if (got == cap) {
            usize ncap = cap * 2;
            u8 *nb = (u8 *)sys_realloc(buf, ncap + 1);
            if (!nb) {
                sys_free(buf);
                return nullptr;
            }
            buf = nb;
            cap = ncap;
        }
        isize r = sys_read(0, buf + got, cap - got);
        if (r < 0) {
            if (r == -EINTR)
                continue;
            sys_free(buf);
            return nullptr;
        }
        if (r == 0)
            break;
        got += (usize)r;
    }
    buf[got] = 0;
    if (out_len)
        *out_len = got;
    return buf;
}

static bool lex_check_bom(PbrtLexer *lex, PbrtParseError *out_err) {
    if (lex->len >= 2) {
        u8 b0 = (u8)lex->buf[0];
        u8 b1 = (u8)lex->buf[1];
        if ((b0 == 0xFEu && b1 == 0xFFu) || (b0 == 0xFFu && b1 == 0xFEu)) {
            PbrtFileLoc loc = { lex->filename, 1, 1 };
            set_parse_err(&lex->err, loc,
                          "%s: UTF-16 encoding is not supported by pbrt", lex->filename);
            if (out_err)
                pbrt_parse_error_copy(out_err, &lex->err);
            return false;
        }
        if (lex->len >= 3 && b0 == 0xEFu && b1 == 0xBBu && (u8)lex->buf[2] == 0xBFu) {
            // Skip UTF-8 BOM transparently
            lex->pos        = 3;
            lex->line_start = lex->buf + 3;
        }
    }
    return true;
}

bool pbrt_lexer_init_memory(PbrtLexer *lex, const char *src, usize len, const char *filename,
                            PbrtParseError *out_err) {
    memset(lex, 0, sizeof(*lex));
    lex->buf           = src ? src : "";
    lex->len           = src ? len : 0;
    lex->pos           = 0;
    lex->line_start    = lex->buf;
    lex->line          = 1;
    lex->filename      = filename ? filename : "<string>";
    lex->owns_filename = false;
    lex->src_kind      = PBRT_LEX_SRC_BORROWED;
    return lex_check_bom(lex, out_err);
}

bool pbrt_lexer_open_file(PbrtLexer *lex, const char *path, PbrtParseError *out_err) {
    memset(lex, 0, sizeof(*lex));
    if (!path) {
        set_parse_err(out_err, (PbrtFileLoc){ "<null>", 1, 1 }, "null filename");
        return false;
    }

    if (c_streq(path, "-")) {
        usize sz = 0;
        u8 *data = read_stdin_all(&sz);
        if (!data) {
            set_parse_err(out_err, (PbrtFileLoc){ "<stdin>", 1, 1 }, "failed to read stdin");
            return false;
        }
        lex->buf           = (const char *)data;
        lex->len           = sz;
        lex->line_start    = lex->buf;
        lex->line          = 1;
        lex->filename      = c_strdup("<stdin>");
        lex->owns_filename = true;
        lex->src_kind      = PBRT_LEX_SRC_HEAP;
        if (!lex_check_bom(lex, out_err)) {
            pbrt_lexer_close(lex);
            return false;
        }
        return true;
    }

    usize raw_len = 0;
    bool is_mmap = false;
    u8 *raw = sys_mmap_file(path, &raw_len, &is_mmap);
    if (!raw) {
        set_parse_err(out_err, (PbrtFileLoc){ path, 1, 1 }, "%s: unable to open file", path);
        return false;
    }

    bool is_gz = c_ends_with(path, ".gz") ||
                 (raw_len >= 2 && raw[0] == 0x1Fu && raw[1] == 0x8Bu);
    if (is_gz) {
        usize decomp_len = 0;
        u8 *decomp = c_gzip_decompress(raw, raw_len, &decomp_len);
        sys_munmap_file(raw, raw_len, is_mmap);
        if (!decomp) {
            set_parse_err(out_err, (PbrtFileLoc){ path, 1, 1 },
                          "%s: gzip decompression failed", path);
            return false;
        }
        lex->buf      = (const char *)decomp;
        lex->len      = decomp_len;
        lex->src_kind = PBRT_LEX_SRC_HEAP;
    } else {
        lex->buf      = (const char *)raw;
        lex->len      = raw_len;
        lex->src_kind = is_mmap ? PBRT_LEX_SRC_MMAP : PBRT_LEX_SRC_HEAP;
    }

    lex->pos           = 0;
    lex->line_start    = lex->buf;
    lex->line          = 1;
    lex->filename      = c_strdup(path);
    lex->owns_filename = true;

    if (!lex_check_bom(lex, out_err)) {
        pbrt_lexer_close(lex);
        return false;
    }
    return true;
}

void pbrt_lexer_close(PbrtLexer *lex) {
    if (!lex)
        return;
    if (lex->buf) {
        if (lex->src_kind == PBRT_LEX_SRC_MMAP)
            sys_munmap_file((u8 *)(uintptr_t)lex->buf, lex->len, true);
        else if (lex->src_kind == PBRT_LEX_SRC_HEAP)
            sys_free((void *)(uintptr_t)lex->buf);
    }
    if (lex->owns_filename && lex->filename)
        sys_free((void *)(uintptr_t)lex->filename);
    if (lex->scratch)
        sys_free(lex->scratch);
    memset(lex, 0, sizeof(*lex));
}

// ============================================================================
// Core Token Scanner
// ============================================================================

static bool decode_escape(u8 ch, char *out) {
    switch (ch) {
        case 'b':  *out = '\b'; return true;
        case 'f':  *out = '\f'; return true;
        case 'n':  *out = '\n'; return true;
        case 'r':  *out = '\r'; return true;
        case 't':  *out = '\t'; return true;
        case '\\': *out = '\\'; return true;
        case '\'': *out = '\''; return true;
        case '"':  *out = '"';  return true;
        default:   return false;
    }
}

PbrtToken pbrt_lexer_next(PbrtLexer *lex) {
    if (lex->has_peek) {
        lex->has_peek = false;
        return lex->peek_tok;
    }

    const char *buf = lex->buf;
    const char *p   = buf + lex->pos;
    const char *end = buf + lex->len;

    for (;;) {
        // Fast skip whitespace
        while (p < end) {
            u8 c = (u8)*p;
            if (!is_ws_byte(c))
                break;
            ++p;
            if (c == '\n') {
                ++lex->line;
                lex->line_start = p;
            }
        }

        if (PBRT_UNLIKELY(p >= end)) {
            lex->pos = lex->len;
            return (PbrtToken){
                .kind = PBRT_TOK_EOF,
                .ptr  = end,
                .len  = 0,
                .loc  = lex_loc_at(lex, end),
            };
        }

        const char *tok_start = p;
        PbrtFileLoc loc = lex_loc_at(lex, tok_start);
        u8 ch = (u8)*p++;

        if (ch == '#') {
            while (p < end && *p != '\n' && *p != '\r')
                ++p;
            if (lex->emit_comments) {
                lex->pos = (usize)(p - buf);
                return (PbrtToken){
                    .kind = PBRT_TOK_COMMENT,
                    .ptr  = tok_start,
                    .len  = (usize)(p - tok_start),
                    .loc  = loc,
                };
            }
            continue;
        }

        if (ch == '[') {
            lex->pos = (usize)(p - buf);
            return (PbrtToken){ .kind = PBRT_TOK_LBRACK, .ptr = tok_start, .len = 1, .loc = loc };
        }
        if (ch == ']') {
            lex->pos = (usize)(p - buf);
            return (PbrtToken){ .kind = PBRT_TOK_RBRACK, .ptr = tok_start, .len = 1, .loc = loc };
        }

        if (ch == '"') {
            const char *str_start = p;
            bool has_escape = false;
            while (p < end) {
                u8 c = (u8)*p;
                if (c == '"') {
                    const char *str_end = p;
                    ++p; // consume closing '"'
                    lex->pos = (usize)(p - buf);
                    if (PBRT_LIKELY(!has_escape)) {
                        return (PbrtToken){
                            .kind = PBRT_TOK_STRING,
                            .ptr  = str_start,
                            .len  = (usize)(str_end - str_start),
                            .loc  = loc,
                        };
                    }
                    // Decode escape sequences into lex->scratch
                    usize raw_len = (usize)(str_end - str_start);
                    if (!lex_scratch_ensure(lex, raw_len + 1)) {
                        set_parse_err(&lex->err, loc, "out of memory decoding string");
                        return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
                    }
                    usize out_n = 0;
                    for (const char *q = str_start; q < str_end; ++q) {
                        if (*q != '\\') {
                            lex->scratch[out_n++] = *q;
                        } else {
                            ++q;
                            if (q >= str_end) {
                                set_parse_err(&lex->err, loc, "premature EOF");
                                return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
                            }
                            char decoded = 0;
                            if (!decode_escape((u8)*q, &decoded)) {
                                set_parse_err(&lex->err, loc,
                                              "unexpected escaped character '%c'", *q);
                                return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
                            }
                            lex->scratch[out_n++] = decoded;
                        }
                    }
                    lex->scratch[out_n] = '\0';
                    return (PbrtToken){
                        .kind = PBRT_TOK_STRING,
                        .ptr  = lex->scratch,
                        .len  = out_n,
                        .loc  = loc,
                    };
                }
                if (c == '\n') {
                    lex->pos = (usize)(p - buf);
                    set_parse_err(&lex->err, loc, "unterminated string");
                    return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
                }
                if (c == '\\') {
                    has_escape = true;
                    ++p;
                    if (p >= end) {
                        lex->pos = lex->len;
                        set_parse_err(&lex->err, loc, "premature EOF");
                        return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
                    }
                    if (*p == '\n') {
                        lex->pos = (usize)(p - buf);
                        set_parse_err(&lex->err, loc, "unterminated string");
                        return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
                    }
                    ++p;
                    continue;
                }
                ++p;
            }
            lex->pos = lex->len;
            set_parse_err(&lex->err, loc, "premature EOF");
            return (PbrtToken){ .kind = PBRT_TOK_ERROR, .loc = loc };
        }

        // Regular identifier or numeric token
        while (p < end && !is_delim_byte((u8)*p))
            ++p;
        lex->pos = (usize)(p - buf);
        return (PbrtToken){
            .kind = PBRT_TOK_IDENT,
            .ptr  = tok_start,
            .len  = (usize)(p - tok_start),
            .loc  = loc,
        };
    }
}

PbrtToken pbrt_lexer_peek(PbrtLexer *lex) {
    if (!lex->has_peek) {
        lex->peek_tok = pbrt_lexer_next(lex);
        lex->has_peek = true;
    }
    return lex->peek_tok;
}

void pbrt_lexer_unget(PbrtLexer *lex, PbrtToken tok) {
    lex->peek_tok = tok;
    lex->has_peek = true;
}

// ============================================================================
// Strict #556 Integer & Floating-Point Parsers
// ============================================================================

bool pbrt_lex_parse_i32(const char *s, usize len, i32 *out) {
    if (!s || len == 0)
        return false;
    const char *p   = s;
    const char *end = s + len;
    bool neg = false;
    if (*p == '-') {
        neg = true;
        ++p;
    } else if (*p == '+') {
        ++p;
    }
    // Reject bare '+' or '-'
    if (p >= end)
        return false;

    const u64 max_mag = neg ? 2147483648ull : 2147483647ull;
    u64 val = 0;
    while (p < end) {
        u8 d = (u8)(*p - '0');
        if (PBRT_UNLIKELY(d >= 10u))
            return false;
        if (PBRT_UNLIKELY(val > (max_mag - (u64)d) / 10ull))
            return false;
        val = val * 10ull + (u64)d;
        ++p;
    }
    if (out) {
        if (neg)
            *out = (val == 2147483648ull) ? INT32_MIN : -(i32)val;
        else
            *out = (i32)val;
    }
    return true;
}

bool pbrt_lex_parse_i64(const char *s, usize len, i64 *out) {
    if (!s || len == 0)
        return false;
    const char *p   = s;
    const char *end = s + len;
    bool neg = false;
    if (*p == '-') {
        neg = true;
        ++p;
    } else if (*p == '+') {
        ++p;
    }
    if (p >= end)
        return false;

    const u64 max_mag = neg ? ((u64)INT64_MAX + 1ull) : (u64)INT64_MAX;
    u64 val = 0;
    while (p < end) {
        u8 d = (u8)(*p - '0');
        if (PBRT_UNLIKELY(d >= 10u))
            return false;
        if (PBRT_UNLIKELY(val > (max_mag - (u64)d) / 10ull))
            return false;
        val = val * 10ull + (u64)d;
        ++p;
    }
    if (out) {
        if (neg)
            *out = (val == (u64)INT64_MAX + 1ull) ? INT64_MIN : -(i64)val;
        else
            *out = (i64)val;
    }
    return true;
}

bool pbrt_lex_parse_f64(const char *s, usize len, f64 *out) {
    if (!s || len == 0)
        return false;

    const char *p   = s;
    const char *end = s + len;

    // Fast path for single ASCII digit '0'..'9'
    if (len == 1) {
        u8 d = (u8)(s[0] - '0');
        if (d < 10u) {
            if (out) *out = (f64)d;
            return true;
        }
        return false;
    }

    bool neg = false;
    if (*p == '-') {
        neg = true;
        ++p;
    } else if (*p == '+') {
        ++p;
    }
    if (p >= end)
        return false;

    u64 sig = 0;
    i32 sig_digits = 0;
    i32 exp10 = 0;
    bool any_digit = false;
    bool sig_overflow = false;

    // Integer part
    while (p < end) {
        u8 d = (u8)(*p - '0');
        if (d >= 10u)
            break;
        any_digit = true;
        if (sig == 0 && d == 0) {
            ++p;
            continue;
        }
        if (PBRT_LIKELY(sig_digits < 15)) {
            sig = sig * 10ull + (u64)d;
            ++sig_digits;
        } else {
            sig_overflow = true;
            if (exp10 < 1000000)
                ++exp10;
        }
        ++p;
    }

    // Fractional part
    if (p < end && *p == '.') {
        ++p;
        while (p < end) {
            u8 d = (u8)(*p - '0');
            if (d >= 10u)
                break;
            any_digit = true;
            if (sig == 0 && d == 0) {
                if (exp10 > -1000000)
                    --exp10;
                ++p;
                continue;
            }
            if (PBRT_LIKELY(sig_digits < 15)) {
                sig = sig * 10ull + (u64)d;
                ++sig_digits;
                if (exp10 > -1000000)
                    --exp10;
            } else {
                sig_overflow = true;
            }
            ++p;
        }
    }

    // Reject bare '+', '-', '.', '+.', '-.', or non-digit prefix
    if (PBRT_UNLIKELY(!any_digit))
        return false;

    // Optional exponent (must have >= 1 digit!)
    if (p < end && (*p == 'e' || *p == 'E')) {
        ++p;
        bool eneg = false;
        if (p < end && (*p == '-' || *p == '+')) {
            eneg = (*p == '-');
            ++p;
        }
        if (PBRT_UNLIKELY(p >= end))
            return false; // Reject "1e", "1e+", "1e-"
        i32 ev = 0;
        bool exp_digits = false;
        while (p < end) {
            u8 d = (u8)(*p - '0');
            if (d >= 10u)
                break;
            exp_digits = true;
            if (ev < 100000)
                ev = ev * 10 + (i32)d;
            ++p;
        }
        if (PBRT_UNLIKELY(!exp_digits))
            return false;
        exp10 += eneg ? -ev : ev;
    }

    // Reject trailing junk (e.g. "1.2.3", "12abc", "1e2x")
    if (PBRT_UNLIKELY(p != end))
        return false;

    if (sig == 0) {
        if (out)
            *out = neg ? -0.0 : 0.0;
        return true;
    }

    // Clinger fast exact path (<= 15 sig digits & |exp10| <= 22: single IEEE-754 rounding!)
    if (PBRT_LIKELY(!sig_overflow && exp10 >= -22 && exp10 <= 22)) {
        f64 v = (f64)sig;
        if (exp10 > 0)
            v *= g_pow10_exact[exp10];
        else if (exp10 < 0)
            v /= g_pow10_exact[-exp10];
        if (out)
            *out = neg ? -v : v;
        return true;
    }

    // Fallback to c_strtod for >15 digits or large/small exponents (syntax already strictly validated)
    char stack_buf[128];
    char *tmp = stack_buf;
    if (PBRT_UNLIKELY(len + 1 > sizeof(stack_buf))) {
        tmp = (char *)sys_alloc(len + 1);
        if (!tmp)
            return false;
    }
    memcpy(tmp, s, len);
    tmp[len] = '\0';
    const char *endp = nullptr;
    f64 val = c_strtod(tmp, &endp);
    bool ok = (endp == tmp + len);
    if (tmp != stack_buf)
        sys_free(tmp);
    if (!ok)
        return false;
    if (out)
        *out = val;
    return true;
}

bool pbrt_lex_parse_f32(const char *s, usize len, Float *out) {
    f64 dv = 0.0;
    if (!pbrt_lex_parse_f64(s, len, &dv))
        return false;
    if (out)
        *out = (Float)dv;
    return true;
}

// ============================================================================
// High-Throughput Zero-Copy Direct Numeric Array Scanners
// ============================================================================

bool pbrt_lex_scan_float_array(PbrtLexer *lex, SysArena *arena, Float **out_data, u32 *out_count,
                               PbrtFileLoc start_loc, PbrtParseError *out_err) {
    *out_data  = nullptr;
    *out_count = 0;

    constexpr u32 STACK_CAP = 256;
    Float  stack_buf[STACK_CAP];
    Float *cur_buf = stack_buf;
    u32  cap     = STACK_CAP;
    u32  cnt     = 0;
    bool on_heap = false;

    const char *buf = lex->buf;
    const char *p   = buf + lex->pos;
    const char *end = buf + lex->len;

    for (;;) {
        // Skip whitespace & comments
        while (p < end) {
            u8 c = (u8)*p;
            if (is_ws_byte(c)) {
                ++p;
                if (c == '\n') {
                    ++lex->line;
                    lex->line_start = p;
                }
                continue;
            }
            if (c == '#') {
                ++p;
                while (p < end && *p != '\n' && *p != '\r')
                    ++p;
                continue;
            }
            break;
        }

        if (PBRT_UNLIKELY(p >= end)) {
            lex->pos = lex->len;
            if (on_heap) sys_free(cur_buf);
            set_parse_err(out_err, start_loc, "premature EOF before closing ']'");
            return false;
        }

        if (*p == ']') {
            ++p;
            lex->pos = (usize)(p - buf);
            break;
        }

        PbrtFileLoc tloc = lex_loc_at(lex, p);
        if (PBRT_UNLIKELY(*p == '"' || *p == '[')) {
            lex->pos = (usize)(p - buf);
            if (on_heap) sys_free(cur_buf);
            set_parse_err(out_err, tloc, "expected floating-point value");
            return false;
        }

        const char *ts = p;
        while (p < end && !is_delim_byte((u8)*p))
            ++p;
        usize tlen = (usize)(p - ts);

        Float val = PBRT_F(0.0);
        if (PBRT_UNLIKELY(!pbrt_lex_parse_f32(ts, tlen, &val))) {
            lex->pos = (usize)(p - buf);
            if (on_heap) sys_free(cur_buf);
            char snip[65];
            set_parse_err(out_err, tloc, "\"%s\": expected floating-point value",
                          copy_tok_snippet(snip, ts, tlen));
            return false;
        }

        if (PBRT_UNLIKELY(cnt == cap)) {
            u32 ncap = cap * 2;
            if (ncap <= cap || ncap > (1u << 29)) {
                if (on_heap) sys_free(cur_buf);
                set_parse_err(out_err, tloc, "float array too large");
                return false;
            }
            Float *nb;
            if (!on_heap) {
                nb = (Float *)sys_alloc((usize)ncap * sizeof(Float));
                if (nb)
                    memcpy(nb, stack_buf, (usize)cnt * sizeof(Float));
            } else {
                nb = (Float *)sys_realloc(cur_buf, (usize)ncap * sizeof(Float));
            }
            if (!nb) {
                if (on_heap) sys_free(cur_buf);
                set_parse_err(out_err, tloc, "out of memory growing float array");
                return false;
            }
            cur_buf = nb;
            cap     = ncap;
            on_heap = true;
        }
        cur_buf[cnt++] = val;
    }

    if (PBRT_UNLIKELY(cnt == 0)) {
        if (on_heap) sys_free(cur_buf);
        set_parse_err(out_err, start_loc, "empty floating-point parameter array");
        return false;
    }

    Float *final_arr = (Float *)sys_arena_alloc(arena, (usize)cnt * sizeof(Float), alignof(Float));
    if (!final_arr) {
        if (on_heap) sys_free(cur_buf);
        set_parse_err(out_err, start_loc, "out of memory allocating float array in arena");
        return false;
    }
    memcpy(final_arr, cur_buf, (usize)cnt * sizeof(Float));
    if (on_heap)
        sys_free(cur_buf);

    *out_data  = final_arr;
    *out_count = cnt;
    return true;
}

bool pbrt_lex_scan_int_array(PbrtLexer *lex, SysArena *arena, i32 **out_data, u32 *out_count,
                             PbrtFileLoc start_loc, PbrtParseError *out_err) {
    *out_data  = nullptr;
    *out_count = 0;

    constexpr u32 STACK_CAP = 256;
    i32  stack_buf[STACK_CAP];
    i32 *cur_buf = stack_buf;
    u32  cap     = STACK_CAP;
    u32  cnt     = 0;
    bool on_heap = false;

    const char *buf = lex->buf;
    const char *p   = buf + lex->pos;
    const char *end = buf + lex->len;

    for (;;) {
        while (p < end) {
            u8 c = (u8)*p;
            if (is_ws_byte(c)) {
                ++p;
                if (c == '\n') {
                    ++lex->line;
                    lex->line_start = p;
                }
                continue;
            }
            if (c == '#') {
                ++p;
                while (p < end && *p != '\n' && *p != '\r')
                    ++p;
                continue;
            }
            break;
        }

        if (PBRT_UNLIKELY(p >= end)) {
            lex->pos = lex->len;
            if (on_heap) sys_free(cur_buf);
            set_parse_err(out_err, start_loc, "premature EOF before closing ']'");
            return false;
        }

        if (*p == ']') {
            ++p;
            lex->pos = (usize)(p - buf);
            break;
        }

        PbrtFileLoc tloc = lex_loc_at(lex, p);
        if (PBRT_UNLIKELY(*p == '"' || *p == '[')) {
            lex->pos = (usize)(p - buf);
            if (on_heap) sys_free(cur_buf);
            set_parse_err(out_err, tloc, "expected integer value");
            return false;
        }

        const char *ts = p;
        while (p < end && !is_delim_byte((u8)*p))
            ++p;
        usize tlen = (usize)(p - ts);

        i32 val = 0;
        if (PBRT_UNLIKELY(!pbrt_lex_parse_i32(ts, tlen, &val))) {
            lex->pos = (usize)(p - buf);
            if (on_heap) sys_free(cur_buf);
            char snip[65];
            set_parse_err(out_err, tloc, "\"%s\": expected 32-bit integer value",
                          copy_tok_snippet(snip, ts, tlen));
            return false;
        }

        if (PBRT_UNLIKELY(cnt == cap)) {
            u32 ncap = cap * 2;
            if (ncap <= cap || ncap > (1u << 29)) {
                if (on_heap) sys_free(cur_buf);
                set_parse_err(out_err, tloc, "integer array too large");
                return false;
            }
            i32 *nb;
            if (!on_heap) {
                nb = (i32 *)sys_alloc((usize)ncap * sizeof(i32));
                if (nb)
                    memcpy(nb, stack_buf, (usize)cnt * sizeof(i32));
            } else {
                nb = (i32 *)sys_realloc(cur_buf, (usize)ncap * sizeof(i32));
            }
            if (!nb) {
                if (on_heap) sys_free(cur_buf);
                set_parse_err(out_err, tloc, "out of memory growing integer array");
                return false;
            }
            cur_buf = nb;
            cap     = ncap;
            on_heap = true;
        }
        cur_buf[cnt++] = val;
    }

    if (PBRT_UNLIKELY(cnt == 0)) {
        if (on_heap) sys_free(cur_buf);
        set_parse_err(out_err, start_loc, "empty integer parameter array");
        return false;
    }

    i32 *final_arr = (i32 *)sys_arena_alloc(arena, (usize)cnt * sizeof(i32), alignof(i32));
    if (!final_arr) {
        if (on_heap) sys_free(cur_buf);
        set_parse_err(out_err, start_loc, "out of memory allocating integer array in arena");
        return false;
    }
    memcpy(final_arr, cur_buf, (usize)cnt * sizeof(i32));
    if (on_heap)
        sys_free(cur_buf);

    *out_data  = final_arr;
    *out_count = cnt;
    return true;
}
