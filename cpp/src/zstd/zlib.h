#pragma once
#include <stddef.h>
#include <stdint.h>
#include "../codec/codec.h"
#include "../sys/mem.h"
#include "../sys/io_fmt.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef unsigned char Bytef;
typedef unsigned long uLong;
typedef unsigned long uLongf;
typedef unsigned int  uInt;
typedef void *voidp;

#define Z_OK 0
#define Z_STREAM_END 1
#define Z_MEM_ERROR (-4)
#define Z_BUF_ERROR (-5)
#define Z_DATA_ERROR (-3)

static inline uLong crc32(uLong crc, const Bytef *buf, uInt len) {
    if (!buf) return 0;
    return (uLong)c_crc32((u32)crc, (const u8 *)buf, (usize)len);
}
static inline uLong adler32(uLong adler, const Bytef *buf, uInt len) {
    if (!buf) return 1;
    return (uLong)c_adler32((u32)adler, (const u8 *)buf, (usize)len);
}
static inline int uncompress(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen) {
    if (!dest || !destLen || !source) {
        if (destLen) *destLen = 0;
        return Z_DATA_ERROR;
    }
    isize got = c_zlib_decompress_into((const u8 *)source, (usize)sourceLen, (u8 *)dest, (usize)*destLen);
    if (got < 0) {
        *destLen = 0;
        return Z_DATA_ERROR;
    }
    *destLen = (uLongf)got;
    return Z_OK;
}
static inline int compress2(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen, int level) {
    if (!dest || !destLen || !source) return Z_DATA_ERROR;
    usize out_len = 0;
    u8 *tmp = c_zlib_compress((const u8 *)source, (usize)sourceLen, &out_len, level);
    if (!tmp) return Z_MEM_ERROR;
    if (out_len > (usize)*destLen) { sys_free(tmp); return Z_BUF_ERROR; }
    memcpy(dest, tmp, out_len);
    *destLen = (uLongf)out_len;
    sys_free(tmp);
    return Z_OK;
}
static inline uLong compressBound(uLong sourceLen) {
    return sourceLen + (sourceLen >> 12) + (sourceLen >> 14) + (sourceLen >> 25) + 13;
}
static inline int compress(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen) {
    return compress2(dest, destLen, source, sourceLen, 6);
}

typedef struct CppGzFile {
    u8   *buf;
    usize len;
    usize pos;
} *gzFile;

static inline gzFile gzopen(const char *path, const char *mode) {
    (void)mode;
    if (!path) return nullptr;
    usize raw_len = 0;
    u8 *raw = sys_read_entire_file(path, &raw_len);
    if (!raw) return nullptr;
    u8 *data = raw;
    usize data_len = raw_len;
    if (raw_len >= 2 && raw[0] == 0x1fu && raw[1] == 0x8bu) {
        usize dec_len = 0;
        u8 *dec = c_gzip_decompress(raw, raw_len, &dec_len);
        sys_free(raw);
        if (!dec) return nullptr;
        data = dec;
        data_len = dec_len;
    }
    gzFile f = (gzFile)sys_alloc(sizeof(struct CppGzFile));
    if (!f) { sys_free(data); return nullptr; }
    f->buf = data;
    f->len = data_len;
    f->pos = 0;
    return f;
}

static inline int gzread(gzFile f, voidp buf, unsigned len) {
    if (!f || !buf || f->pos >= f->len) return 0;
    usize rem = f->len - f->pos;
    usize take = (usize)len < rem ? (usize)len : rem;
    memcpy(buf, f->buf + f->pos, take);
    f->pos += take;
    return (int)take;
}

static inline int gzclose(gzFile f) {
    if (!f) return Z_OK;
    sys_free(f->buf);
    sys_free(f);
    return Z_OK;
}

#ifdef __cplusplus
}
#endif
