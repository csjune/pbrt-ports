// Helpers for .pbrt.gz and .ply.gz file tests.
#pragma once

#include "codec/codec.h"
#include "sys/mem.h"

static bool append_gzip_member(u8 *buf, usize cap, usize *size, const char *text, i32 level) {
    usize n;
    u8 *gz = c_gzip_compress((const u8 *)text, strlen(text), &n, level);
    if (!gz) return false;
    bool fits = *size <= cap && n <= cap - *size;
    if (fits) {
        memcpy(buf + *size, gz, n);
        *size += n;
    }
    sys_free(gz);
    return fits;
}
