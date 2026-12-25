/* sys/display.c — Zero-CRT multi-platform TCP DisplayServer (`tev` protocol). */
#include "sys/display.h"

#include "sys/mem.h"
#include "sys/syscall.h"

static bool is_ascii_digit(char c) {
    return c >= '0' && c <= '9';
}

static char to_lower_ascii(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static bool streq_icase_n(const char *a, const char *b, usize n) {
    for (usize i = 0; i < n; ++i) {
        if (to_lower_ascii(a[i]) != to_lower_ascii(b[i]))
            return false;
    }
    return true;
}

static bool parse_u32_range(const char *s, usize len, u32 max_val, u32 *out) {
    if (len == 0 || len > 10) return false;
    u64 v = 0;
    for (usize i = 0; i < len; ++i) {
        if (!is_ascii_digit(s[i])) return false;
        v = v * 10u + (u64)(s[i] - '0');
        if (v > (u64)max_val) return false;
    }
    *out = (u32)v;
    return true;
}

static bool parse_ipv4_dotted(const char *host, usize len, u32 *out_ip_be) {
    u8 oct[4];
    usize start = 0;
    for (int i = 0; i < 4; ++i) {
        usize pos = start;
        while (pos < len && host[pos] != '.') ++pos;
        if (i < 3 && pos >= len) return false;
        if (i == 3 && pos != len) return false;
        u32 v = 0;
        if (!parse_u32_range(host + start, pos - start, 255u, &v)) return false;
        oct[i] = (u8)v;
        start = pos + 1;
    }
    *out_ip_be = (u32)oct[0] | ((u32)oct[1] << 8) | ((u32)oct[2] << 16) | ((u32)oct[3] << 24);
    return true;
}

bool pbrt_display_parse_hostport(const char *hp, u32 *out_ip_be, u16 *out_port) {
    if (!hp || !out_ip_be || !out_port) return false;
    usize len = strlen(hp);
    if (len == 0) return false;
    usize colon = len;
    for (usize i = 0; i < len; ++i) {
        if (hp[i] == ':') {
            if (colon != len) return false; /* reject multiple colons */
            colon = i;
        }
    }
    if (colon == 0 || colon >= len - 1) return false;
    u32 port = 0;
    if (!parse_u32_range(hp + colon + 1, len - colon - 1, 65535u, &port) || port == 0)
        return false;
    u32 ip_be = 0;
    if (colon == 9 && streq_icase_n(hp, "localhost", 9)) {
        ip_be = 127u | (1u << 24); /* 127.0.0.1 in network byte order */
    } else if (!parse_ipv4_dotted(hp, colon, &ip_be)) {
        return false;
    }
    *out_ip_be = ip_be;
    *out_port = (u16)port;
    return true;
}

typedef struct DispBuf {
    u8    *data;
    usize  len;
    usize  cap;
    bool   ok;
} DispBuf;

static void db_init(DispBuf *b, usize initial_cap) {
    b->data = nullptr;
    b->len = 0;
    b->cap = 0;
    b->ok = true;
    if (initial_cap > 0) {
        b->data = (u8 *)sys_alloc(initial_cap);
        if (!b->data) { b->ok = false; return; }
        b->cap = initial_cap;
    }
}

static void db_free(DispBuf *b) {
    if (b->data) sys_free(b->data);
    b->data = nullptr;
    b->len = 0;
    b->cap = 0;
}

static bool db_reserve(DispBuf *b, usize add) {
    if (!b->ok) return false;
    if (add > ((usize)-1) - b->len) { b->ok = false; return false; }
    usize need = b->len + add;
    if (need <= b->cap) return true;
    usize ncap = b->cap ? b->cap : 256u;
    while (ncap < need) {
        if (ncap > ((usize)-1) / 2u) { ncap = need; break; }
        ncap *= 2u;
    }
    u8 *nd = (u8 *)sys_realloc(b->data, ncap);
    if (!nd) { b->ok = false; return false; }
    b->data = nd;
    b->cap = ncap;
    return true;
}

static void db_push_bytes(DispBuf *b, const void *src, usize n) {
    if (!db_reserve(b, n)) return;
    memcpy(b->data + b->len, src, n);
    b->len += n;
}

static void db_push_u8(DispBuf *b, u8 v) {
    db_push_bytes(b, &v, 1);
}

static void db_push_u32_le(DispBuf *b, u32 v) {
    db_push_bytes(b, &v, 4);
}

static void db_push_f32_le(DispBuf *b, f32 v) {
    db_push_bytes(b, &v, 4);
}

static void db_push_cstr_nul(DispBuf *b, const char *s) {
    usize n = strlen(s);
    db_push_bytes(b, s, n + 1);
}

static const char *display_ch_name(i32 nch, i32 ch) {
    if (nch == 1) return "Y";
    switch (ch) {
    case 0: return "R";
    case 1: return "G";
    case 2: return "B";
    default: return "A";
    }
}

bool pbrt_display_send_rgb(const char *host_port, const char *title,
                           const f32 *pixels, i32 w, i32 h, i32 nch) {
    if (!host_port || !title || !pixels || w <= 0 || h <= 0 || nch <= 0)
        return false;

    u32 ip_be = 0;
    u16 port_h = 0;
    if (!pbrt_display_parse_hostport(host_port, &ip_be, &port_h))
        return false;

    i64 fd = sys_tcp_connect(ip_be, port_h, 5);
    if (fd < 0) return false;

    i32 send_ch = nch > 4 ? 4 : nch;
    bool ok = false;
    DispBuf pkt;
    db_init(&pkt, 256u);

    /* tev CreateImage packet (type=4, grab_focus=1) */
    db_push_u32_le(&pkt, 0u);
    db_push_u8(&pkt, 4u);
    db_push_u8(&pkt, 1u);
    db_push_cstr_nul(&pkt, title);
    db_push_u32_le(&pkt, (u32)w);
    db_push_u32_le(&pkt, (u32)h);
    db_push_u32_le(&pkt, (u32)send_ch);
    for (i32 ch = 0; ch < send_ch; ++ch)
        db_push_cstr_nul(&pkt, display_ch_name(send_ch, ch));

    if (!pkt.ok || pkt.len < 4 || pkt.len > 0xFFFFFFFFu) goto cleanup;
    u32 pkt_len = (u32)pkt.len;
    memcpy(pkt.data, &pkt_len, 4);
    if (!sys_tcp_send_all(fd, pkt.data, pkt.len)) goto cleanup;

    /* tev UpdateImage packets (type=3, grab_focus=0) in bounded 128x128 tiles per channel */
    for (i32 ch = 0; ch < send_ch; ++ch) {
        const char *ch_name = display_ch_name(send_ch, ch);
        for (i32 ty = 0; ty < h; ty += 128) {
            i32 th = (h - ty > 128) ? 128 : (h - ty);
            for (i32 tx = 0; tx < w; tx += 128) {
                i32 tw = (w - tx > 128) ? 128 : (w - tx);
                pkt.len = 0;
                db_push_u32_le(&pkt, 0u);
                db_push_u8(&pkt, 3u);
                db_push_u8(&pkt, 0u);
                db_push_cstr_nul(&pkt, title);
                db_push_cstr_nul(&pkt, ch_name);
                db_push_u32_le(&pkt, (u32)tx);
                db_push_u32_le(&pkt, (u32)ty);
                db_push_u32_le(&pkt, (u32)tw);
                db_push_u32_le(&pkt, (u32)th);
                for (i32 ly = 0; ly < th; ++ly) {
                    usize row_off = (usize)(ty + ly) * (usize)w;
                    for (i32 lx = 0; lx < tw; ++lx) {
                        usize idx = (row_off + (usize)(tx + lx)) * (usize)nch + (usize)ch;
                        db_push_f32_le(&pkt, pixels[idx]);
                    }
                }
                if (!pkt.ok || pkt.len < 4 || pkt.len > 0xFFFFFFFFu) goto cleanup;
                pkt_len = (u32)pkt.len;
                memcpy(pkt.data, &pkt_len, 4);
                if (!sys_tcp_send_all(fd, pkt.data, pkt.len)) goto cleanup;
            }
        }
    }

    ok = true;

cleanup:
    db_free(&pkt);
    sys_tcp_close(fd);
    return ok;
}
