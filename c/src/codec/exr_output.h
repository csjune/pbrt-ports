// Shared output buffer for RGB and multi-channel scanline EXR files.
#pragma once

#include "sys/io_fmt.h"
#include "sys/mem.h"

typedef struct {
    u8   *data;
    usize len;
    usize cap;
    bool  failed;
} ExrOutBuf;

static inline bool eb_reserve(ExrOutBuf *b, usize extra) {
    // Fail the whole image even if a later, smaller append would fit.
    if (b->failed) return false;
    if (extra <= b->cap - b->len) return true;
    constexpr usize limit = (usize)-1;
    if (extra > limit - b->len) {
        b->failed = true;
        return false;
    }
    usize needed = b->len + extra;
    usize ncap = b->cap ? b->cap : 4096;
    while (ncap < needed)
        ncap = ncap > limit / 2 ? needed : ncap * 2;
    u8 *np = (u8 *)sys_realloc(b->data, ncap);
    if (!np) {
        b->failed = true;
        return false;
    }
    b->data = np;
    b->cap = ncap;
    return true;
}

static inline bool eb_push(ExrOutBuf *b, const void *src, usize n) {
    if (!eb_reserve(b, n)) return false;
    memcpy(b->data + b->len, src, n);
    b->len += n;
    return true;
}

static inline bool eb_push_u8(ExrOutBuf *b, u8 v)  { return eb_push(b, &v, 1); }
static inline bool eb_push_i32(ExrOutBuf *b, i32 v) { return eb_push(b, &v, 4); }
static inline bool eb_push_u32(ExrOutBuf *b, u32 v) { return eb_push(b, &v, 4); }

static inline bool eb_push_attr(ExrOutBuf *b, const char *name, const char *type, const void *val, u32 sz) {
    if (!eb_push(b, name, strlen(name) + 1)) return false;
    if (!eb_push(b, type, strlen(type) + 1)) return false;
    if (!eb_push_u32(b, sz)) return false;
    if (sz > 0 && !eb_push(b, val, sz)) return false;
    return true;
}

static inline const char *eb_write(const ExrOutBuf *b, const char *path) {
    if (b->failed) return "out of memory";
    return sys_write_entire_file_error(path, b->data, b->len);
}
