// c/src/codec/img_exr.c — Zero-libc OpenEXR 2.0 Scanline + Tiled + Multipart Reader & Writer.
// Supports: NONE, RLE, ZIPS, ZIP, PIZ (Huffman + 2D Haar), PXR24, B44/B44A, DWAA/DWAB;
//           Half/Float/Uint, RGB/RGBA/Y/RY/BY (with chroma upsampling), chromaticities->colorspace.

#include "codec/codec.h"
#include "codec/cpp_exr.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"

// ============================================================================
// Little-Endian & String Helpers
// ============================================================================

PBRT_INLINE u16 rd_u16(const u8 *p) {
    u16 v; __builtin_memcpy(&v, p, 2); return v;
}
PBRT_INLINE u32 rd_u32(const u8 *p) {
    u32 v; __builtin_memcpy(&v, p, 4); return v;
}
PBRT_INLINE i32 rd_i32(const u8 *p) {
    i32 v; __builtin_memcpy(&v, p, 4); return v;
}
PBRT_INLINE u64 rd_u64(const u8 *p) {
    u64 v; __builtin_memcpy(&v, p, 8); return v;
}
PBRT_INLINE i64 rd_i64(const u8 *p) {
    i64 v; __builtin_memcpy(&v, p, 8); return v;
}
PBRT_INLINE f32 rd_f32(const u8 *p) {
    f32 v; __builtin_memcpy(&v, p, 4); return v;
}
PBRT_INLINE void wr_u32(u8 *p, u32 v) { __builtin_memcpy(p, &v, 4); }
PBRT_INLINE void wr_i32(u8 *p, i32 v) { __builtin_memcpy(p, &v, 4); }
PBRT_INLINE void wr_u64(u8 *p, u64 v) { __builtin_memcpy(p, &v, 8); }
PBRT_INLINE void wr_f32(u8 *p, f32 v) { __builtin_memcpy(p, &v, 4); }

PBRT_INLINE char exr_lower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static bool exr_streq_icase(const char *a, const char *b) {
    while (*a && *b) {
        if (exr_lower(*a) != exr_lower(*b))
            return false;
        ++a; ++b;
    }
    return *a == '\0' && *b == '\0';
}

static isize exr_strnlen_bounded(const u8 *p, usize max_len) {
    for (usize i = 0; i < max_len; ++i) {
        if (p[i] == 0)
            return (isize)i;
    }
    return -1;
}

// ============================================================================
// OpenEXR Header & Channel Types
// ============================================================================

enum : i32 {
    EXR_PT_UINT  = 0,
    EXR_PT_HALF  = 1,
    EXR_PT_FLOAT = 2,
};

enum : i32 {
    EXR_COMP_NONE  = 0,
    EXR_COMP_RLE   = 1,
    EXR_COMP_ZIPS  = 2,
    EXR_COMP_ZIP   = 3,
    EXR_COMP_PIZ   = 4,
    EXR_COMP_PXR24 = 5,
    EXR_COMP_B44   = 6,
    EXR_COMP_B44A  = 7,
    EXR_COMP_DWAA  = 8,
    EXR_COMP_DWAB  = 9,
};

constexpr i32 EXR_MAX_CHANNELS = 300;

typedef struct {
    char name[256];
    i32  pixel_type; // 0=UINT, 1=HALF, 2=FLOAT
    u8   p_linear;
    i32  x_sampling;
    i32  y_sampling;
} ExrChannel;

typedef struct {
    i32        dw_min_x, dw_min_y, dw_max_x, dw_max_y;
    i32        disp_min_x, disp_min_y, disp_max_x, disp_max_y;
    bool       has_dw, has_disp;
    i32        compression;
    bool       has_compression;
    bool       is_tiled;
    bool       is_multipart;
    bool       has_tiles;
    i32        tile_x, tile_y;
    u8         tile_level_mode;
    u8         tile_round_mode;
    i32        chunk_count;
    bool       has_chunk_count;
    ExrChannel channels[EXR_MAX_CHANNELS];
    i32        n_channels;
    bool       has_chromaticities;
    f32        chroma[8]; // rx, ry, gx, gy, bx, by, wx, wy
    bool       has_render_time;
    f32        render_time_sec;
    bool       has_spp;
    i32        spp;
    bool       has_mse;
    f32        mse;
    bool       has_world_to_camera;
    f32        world_to_camera[16];
    bool       has_world_to_ndc;
    f32        world_to_ndc[16];
    bool       collect_extra;
    CppExrStrAttr    *strings;
    i32               n_strings;
    CppExrStrVecAttr *string_vectors;
    i32               n_string_vectors;
} ExrHeader;

PBRT_INLINE i32 exr_pt_bytes(i32 pt) {
    return (pt == EXR_PT_HALF) ? 2 : 4;
}

static i32 exr_lines_per_block(i32 comp) {
    switch (comp) {
    case EXR_COMP_NONE:
    case EXR_COMP_RLE:
    case EXR_COMP_ZIPS:  return 1;
    case EXR_COMP_ZIP:
    case EXR_COMP_PXR24: return 16;
    case EXR_COMP_PIZ:
    case EXR_COMP_B44:
    case EXR_COMP_B44A:
    case EXR_COMP_DWAA:  return 32;
    case EXR_COMP_DWAB:  return 256;
    default:             return 0;
    }
}

// Number of samples in inclusive coordinate range [a, b] with sampling stride s >= 1.
static i32 exr_num_samples(i32 s, i32 a, i32 b) {
    if (b < a)
        return 0;
    if (s <= 1)
        return b - a + 1;
    // Smallest multiple of s >= a
    i32 rem = a % s;
    i32 first = (rem == 0) ? a : (rem > 0 ? a + (s - rem) : a - rem);
    if (first > b)
        return 0;
    return (b - first) / s + 1;
}

PBRT_INLINE bool exr_coord_sampled(i32 coord, i32 s) {
    if (s <= 1)
        return true;
    i32 rem = coord % s;
    return rem == 0;
}

// ============================================================================
// Chromaticities -> CImgColorSpace & Luminance Weights (matching OpenEXR & pbrt-v4)
// ============================================================================

static bool chroma_match_f32(f32 a, f32 b) {
    if (a == b)
        return true;
    f32 ab = c_fabsf(b);
    if (ab < 1e-6f)
        return c_fabsf(a - b) < 1e-3f;
    return c_fabsf((a - b) / b) < 1e-3f;
}

static bool chroma_match_all(const f32 c[8], const f32 ref[8]) {
    for (i32 i = 0; i < 8; ++i) {
        if (!chroma_match_f32(c[i], ref[i]))
            return false;
    }
    return true;
}

static CImgColorSpace exr_detect_colorspace(const f32 c[8]) {
    static const f32 cs_srgb[8] = {
        0.64f, 0.33f, 0.30f, 0.60f, 0.15f, 0.06f, 0.3127f, 0.3290f
    };
    static const f32 cs_dcip3[8] = {
        0.68f, 0.32f, 0.265f, 0.690f, 0.15f, 0.06f, 0.3127f, 0.3290f
    };
    static const f32 cs_rec2020[8] = {
        0.708f, 0.292f, 0.170f, 0.797f, 0.131f, 0.046f, 0.3127f, 0.3290f
    };
    static const f32 cs_aces[8] = {
        0.7347f, 0.2653f, 0.0f, 1.0f, 0.0001f, -0.077f, 0.32168f, 0.33767f
    };
    if (chroma_match_all(c, cs_srgb))    return CIMG_CS_SRGB;
    if (chroma_match_all(c, cs_dcip3))   return CIMG_CS_DCI_P3;
    if (chroma_match_all(c, cs_rec2020)) return CIMG_CS_REC2020;
    if (chroma_match_all(c, cs_aces))    return CIMG_CS_ACES2065_1;
    return CIMG_CS_SRGB;
}

static void exr_get_cs_chromaticities(CImgColorSpace cs, f32 out[8]) {
    static const f32 tbl[4][8] = {
        { 0.64f,   0.33f,   0.30f,  0.60f,  0.15f,   0.06f,   0.3127f,  0.3290f  }, // SRGB
        { 0.68f,   0.32f,   0.265f, 0.690f, 0.15f,   0.06f,   0.3127f,  0.3290f  }, // DCI_P3
        { 0.708f,  0.292f,  0.170f, 0.797f, 0.131f,  0.046f,  0.3127f,  0.3290f  }, // REC2020
        { 0.7347f, 0.2653f, 0.0f,   1.0f,   0.0001f, -0.077f, 0.32168f, 0.33767f }, // ACES2065_1
    };
    u32 idx = (u32)cs < 4u ? (u32)cs : 0u;
    memcpy(out, tbl[idx], 8 * sizeof(f32));
}

// Compute RGB->Y luminance weights from chromaticities (OpenEXR RgbaYca::computeYw)
static void exr_compute_yw(const ExrHeader *hdr, f32 yw[3]) {
    if (!hdr->has_chromaticities) {
        // Default Rec.709 / sRGB luminance weights
        yw[0] = 0.2126390059f;
        yw[1] = 0.7151686788f;
        yw[2] = 0.0721923154f;
        return;
    }
    f64 rx = hdr->chroma[0], ry = hdr->chroma[1];
    f64 gx = hdr->chroma[2], gy = hdr->chroma[3];
    f64 bx = hdr->chroma[4], by = hdr->chroma[5];
    f64 wx = hdr->chroma[6], wy = hdr->chroma[7];
    if (wy == 0.0) {
        yw[0] = 0.212639f; yw[1] = 0.715169f; yw[2] = 0.072192f;
        return;
    }
    f64 rz = 1.0 - rx - ry;
    f64 gz = 1.0 - gx - gy;
    f64 bz = 1.0 - bx - by;
    f64 Xw = wx / wy, Yw = 1.0, Zw = (1.0 - wx - wy) / wy;
    // Solve M * [Sr, Sg, Sb]^T = [Xw, Yw, Zw]^T where M columns are (r, g, b)
    f64 det = rx * (gy * bz - gz * by) - gx * (ry * bz - rz * by) + bx * (ry * gz - rz * gy);
    if (c_fabs(det) < 1e-12) {
        yw[0] = 0.212639f; yw[1] = 0.715169f; yw[2] = 0.072192f;
        return;
    }
    f64 sr = (Xw * (gy * bz - gz * by) - gx * (Yw * bz - Zw * by) + bx * (Yw * gz - Zw * gy)) / det;
    f64 sg = (rx * (Yw * bz - Zw * by) - Xw * (ry * bz - rz * by) + bx * (ry * Zw - rz * Yw)) / det;
    f64 sb = (rx * (gy * Zw - gz * Yw) - gx * (ry * Zw - rz * Yw) + Xw * (ry * gz - rz * gy)) / det;
    yw[0] = (f32)(sr * ry);
    yw[1] = (f32)(sg * gy);
    yw[2] = (f32)(sb * by);
}

// ============================================================================
// Shared EXR Decompression Primitives: RLE, Predictor + Reorder
// ============================================================================

static bool exr_rle_decompress(const u8 *src, usize src_len, u8 *dst, usize dst_len) {
    usize sp = 0, dp = 0;
    while (sp < src_len) {
        i8 n = (i8)src[sp++];
        if (n < 0) {
            usize cnt = (usize)(-(i32)n);
            if (cnt > src_len - sp || cnt > dst_len - dp)
                return false;
            memcpy(dst + dp, src + sp, cnt);
            sp += cnt;
            dp += cnt;
        } else {
            usize cnt = (usize)n + 1;
            if (sp >= src_len || cnt > dst_len - dp)
                return false;
            memset(dst + dp, src[sp++], cnt);
            dp += cnt;
        }
    }
    return dp == dst_len;
}

static void exr_unpredict_and_reorder(u8 *tmp, u8 *dst, usize n) {
    for (usize i = 1; i < n; ++i)
        tmp[i] = (u8)((u32)tmp[i] + (u32)tmp[i - 1] - 128u);
    usize t1 = 0;
    usize t2 = (n + 1) >> 1;
    usize o = 0;
    while (o < n) {
        dst[o++] = tmp[t1++];
        if (o < n)
            dst[o++] = tmp[t2++];
    }
}

static void exr_deinterleave_and_predict(const u8 *src, u8 *tmp, usize n) {
    usize t1 = 0;
    usize t2 = (n + 1) >> 1;
    usize i = 0;
    while (i < n) {
        tmp[t1++] = src[i++];
        if (i < n)
            tmp[t2++] = src[i++];
    }
    for (usize j = n; j > 1; --j)
        tmp[j - 1] = (u8)((u32)tmp[j - 1] - (u32)tmp[j - 2] + 128u);
}

// ============================================================================
// OpenEXR Canonical Huffman Decoder (used by PIZ and DWAA/DWAB)
// ============================================================================

typedef struct {
    const u8 *data;
    usize     len;
    usize     pos;
    unsigned __int128 c;
    i32       lc;
    bool      err;
} ExrHufBR;

PBRT_INLINE u64 huf_get_bits(ExrHufBR *br, i32 nbits) {
    while (br->lc < nbits) {
        if (br->pos >= br->len) {
            br->err = true;
            return 0;
        }
        br->c = (br->c << 8) | (unsigned __int128)br->data[br->pos++];
        br->lc += 8;
    }
    br->lc -= nbits;
    u64 sh = (u64)(br->c >> br->lc);
    return sh & ((1ull << nbits) - 1ull);
}

typedef struct {
    i32 len;      // 1..14 for short codes, 0 for long-code bucket or empty
    i32 lit;      // symbol for short codes, or count of long codes in bucket
    u32 long_off; // start offset in long_syms
    u32 long_cur; // build cursor
} ExrHufDec;

static bool huf_emit(i32 sym, i32 rlc, ExrHufBR *br, u16 *dst, usize dst_count, usize *o_ptr) {
    usize o = *o_ptr;
    if (sym == rlc) {
        if (br->lc < 8) {
            if (br->pos >= br->len)
                return false;
            br->c = (br->c << 8) | (unsigned __int128)br->data[br->pos++];
            br->lc += 8;
        }
        br->lc -= 8;
        usize cs = (usize)((u64)(br->c >> br->lc) & 0xFFu);
        if (o == 0 || cs > dst_count - o)
            return false;
        u16 prev = dst[o - 1];
        for (usize k = 0; k < cs; ++k)
            dst[o + k] = prev;
        *o_ptr = o + cs;
        return true;
    }
    if (o >= dst_count)
        return false;
    dst[o] = (u16)sym;
    *o_ptr = o + 1;
    return true;
}

static bool exr_huf_decompress(const u8 *src, usize src_len, u16 *dst, usize dst_count) {
    if (src_len < 20)
        return dst_count == 0;
    if (!src || (dst_count > 0 && !dst))
        return false;

    u32 im    = rd_u32(src + 0);
    u32 iM    = rd_u32(src + 4);
    u32 nbits = rd_u32(src + 12);
    if (im >= 65537u || iM >= 65537u || im > iM)
        return false;
    usize nbytes = ((usize)nbits + 7u) >> 3;
    if (20 + nbytes > src_len)
        return false;

    u64 *hcode = (u64 *)sys_alloc_zero(65537 * sizeof(u64));
    ExrHufDec *hdec = (ExrHufDec *)sys_alloc_zero(16384 * sizeof(ExrHufDec));
    u32 *long_syms = nullptr;
    if (!hcode || !hdec) {
        sys_free(hcode);
        sys_free(hdec);
        return false;
    }

    // 1. Unpack code lengths (6-bit RLE)
    ExrHufBR br = { .data = src + 20, .len = src_len - 20, .pos = 0, .c = 0, .lc = 0, .err = false };
    for (u32 cur = im; cur <= iM; ) {
        u64 lv = huf_get_bits(&br, 6);
        if (br.err) goto fail;
        if (lv == 63u) { // LONG_ZEROCODE_RUN
            u64 zb = huf_get_bits(&br, 8);
            if (br.err) goto fail;
            u32 zrun = (u32)zb + 6u;
            if (cur + zrun > iM + 1u) goto fail;
            cur += zrun;
        } else if (lv >= 59u) { // SHORT_ZEROCODE_RUN
            u32 zrun = (u32)(lv - 57u);
            if (cur + zrun > iM + 1u) goto fail;
            cur += zrun;
        } else {
            hcode[cur++] = lv;
        }
    }

    usize tbl_bytes = br.pos;
    if (tbl_bytes > src_len - 20) goto fail;
    if (nbits > (src_len - 20 - tbl_bytes) * 8) goto fail;

    // 2. Canonical code table
    u64 ncnt[59] = {};
    for (u32 i = 0; i < 65537u; ++i)
        ++ncnt[hcode[i]];
    u64 cc = 0;
    for (i32 i = 58; i > 0; --i) {
        u64 nc = (cc + ncnt[i]) >> 1;
        ncnt[i] = cc;
        cc = nc;
    }
    for (u32 i = 0; i < 65537u; ++i) {
        u64 l = hcode[i];
        if (l > 0)
            hcode[i] = l | (ncnt[l]++ << 6);
    }

    // 3. Build 14-bit decode table + flat long-code buckets
    usize tot_long = 0;
    for (u32 i = im; i <= iM; ++i) {
        u64 v = hcode[i];
        u64 c = v >> 6;
        u32 l = (u32)(v & 63u);
        if (l == 0) continue;
        if ((c >> l) != 0) goto fail;
        if (l > 14u) {
            u32 buck = (u32)(c >> (l - 14u));
            if (hdec[buck].len != 0) goto fail;
            ++hdec[buck].lit;
            ++tot_long;
        } else {
            u32 sh = 14u - l;
            u32 p0 = (u32)(c << sh);
            u32 cnt = 1u << sh;
            for (u32 k = 0; k < cnt; ++k) {
                if (hdec[p0 + k].len != 0 || hdec[p0 + k].lit != 0)
                    goto fail;
                hdec[p0 + k].len = (i32)l;
                hdec[p0 + k].lit = (i32)i;
            }
        }
    }

    if (tot_long > 0) {
        long_syms = (u32 *)sys_alloc(tot_long * sizeof(u32));
        if (!long_syms) goto fail;
        u32 off = 0;
        for (u32 k = 0; k < 16384u; ++k) {
            if (hdec[k].len == 0 && hdec[k].lit > 0) {
                hdec[k].long_off = off;
                hdec[k].long_cur = off;
                off += (u32)hdec[k].lit;
            }
        }
        for (u32 i = im; i <= iM; ++i) {
            u64 v = hcode[i];
            u32 l = (u32)(v & 63u);
            if (l > 14u) {
                u32 buck = (u32)((v >> 6) >> (l - 14u));
                long_syms[hdec[buck].long_cur++] = i;
            }
        }
    }

    // 4. Decode bitstream
    const u8 *in_buf = src + 20 + tbl_bytes;
    br.data = in_buf;
    br.len  = nbytes;
    br.pos  = 0;
    br.c    = 0;
    br.lc   = 0;
    br.err  = false;
    usize o = 0;

    while (br.pos < nbytes) {
        br.c = (br.c << 8) | (unsigned __int128)in_buf[br.pos++];
        br.lc += 8;
        while (br.lc >= 14) {
            u32 idx = (u32)((u64)(br.c >> (br.lc - 14)) & 16383u);
            ExrHufDec e = hdec[idx];
            if (e.len != 0) {
                if (e.len > br.lc) goto fail;
                br.lc -= e.len;
                if (!huf_emit(e.lit, (i32)iM, &br, dst, dst_count, &o)) goto fail;
            } else {
                if (e.lit <= 0) goto fail;
                bool found = false;
                for (i32 j = 0; j < e.lit; ++j) {
                    u32 sym = long_syms[e.long_off + (u32)j];
                    u64 hv = hcode[sym];
                    i32 ll = (i32)(hv & 63u);
                    u64 lcode = hv >> 6;
                    while (br.lc < ll && br.pos < nbytes) {
                        br.c = (br.c << 8) | (unsigned __int128)in_buf[br.pos++];
                        br.lc += 8;
                    }
                    if (br.lc >= ll) {
                        u64 mb = (u64)(br.c >> (br.lc - ll)) & ((1ull << ll) - 1ull);
                        if (mb == lcode) {
                            br.lc -= ll;
                            if (!huf_emit((i32)sym, (i32)iM, &br, dst, dst_count, &o)) goto fail;
                            found = true;
                            break;
                        }
                    }
                }
                if (!found) goto fail;
            }
        }
    }

    // Trailing bits
    i32 pad = (i32)((8u - (nbits & 7u)) & 7u);
    if (br.lc < pad) goto fail;
    br.c >>= pad;
    br.lc -= pad;
    while (br.lc > 0) {
        if (br.lc >= 14) goto fail;
        u32 idx = (u32)((u64)(br.c << (14 - br.lc)) & 16383u);
        ExrHufDec e = hdec[idx];
        if (e.len == 0 || e.len > br.lc) goto fail;
        br.lc -= e.len;
        if (!huf_emit(e.lit, (i32)iM, &br, dst, dst_count, &o)) goto fail;
    }

    bool ok = (o == dst_count);
    sys_free(long_syms);
    sys_free(hdec);
    sys_free(hcode);
    return ok;

fail:
    sys_free(long_syms);
    sys_free(hdec);
    sys_free(hcode);
    return false;
}

// ============================================================================
// PIZ Decompressor (2D Haar Wavelet + Bitmap LUT + Huffman)
// ============================================================================

PBRT_INLINE void piz_wdec14(u16 l, u16 h, u16 *a, u16 *b) {
    i32 ls = (i16)l;
    i32 hs = (i16)h;
    i32 ai = ls + (hs & 1) + (hs >> 1);
    i32 bi = ai - hs;
    *a = (u16)ai;
    *b = (u16)bi;
}

PBRT_INLINE void piz_wdec16(u16 l, u16 h, u16 *a, u16 *b) {
    u32 m = l, d = h;
    u32 bb = (m - (d >> 1)) & 0xFFFFu;
    u32 aa = (d + bb - 32768u) & 0xFFFFu;
    *a = (u16)aa;
    *b = (u16)bb;
}

static void exr_wav2d_decode(u16 *buf, usize base, i32 nx, usize ox, i32 ny, usize oy, u16 max_val) {
    bool w14 = (max_val < 16384u);
    i32 n = (nx > ny) ? ny : nx;
    if (n <= 1)
        return;

    u32 p2 = 1;
    while ((i32)p2 <= n)
        p2 <<= 1;
    p2 >>= 1;
    u32 p = p2 >> 1;

    while (p >= 1) {
        usize oy1 = oy * p, oy2 = oy * p2;
        usize ox1 = ox * p, ox2 = ox * p2;
        usize ey = base + oy * (usize)(ny - (i32)p2);
        usize ex_span = ox * (usize)(nx - (i32)p2);

        usize py = base;
        for (; py <= ey; py += oy2) {
            usize ex = py + ex_span;
            usize px = py;
            for (; px <= ex; px += ox2) {
                u16 *q00 = buf + px;
                u16 *q01 = buf + px + ox1;
                u16 *q10 = buf + px + oy1;
                u16 *q11 = buf + px + oy1 + ox1;
                u16 t00, t01, t10, t11;
                if (w14) {
                    piz_wdec14(*q00, *q10, &t00, &t10);
                    piz_wdec14(*q01, *q11, &t01, &t11);
                    piz_wdec14(t00, t01, q00, q01);
                    piz_wdec14(t10, t11, q10, q11);
                } else {
                    piz_wdec16(*q00, *q10, &t00, &t10);
                    piz_wdec16(*q01, *q11, &t01, &t11);
                    piz_wdec16(t00, t01, q00, q01);
                    piz_wdec16(t10, t11, q10, q11);
                }
            }
            if (nx & (i32)p) {
                u16 *q0 = buf + px;
                u16 *q1 = buf + px + oy1;
                if (w14) piz_wdec14(*q0, *q1, q0, q1);
                else     piz_wdec16(*q0, *q1, q0, q1);
            }
        }
        if (ny & (i32)p) {
            usize ex = py + ex_span;
            for (usize px = py; px <= ex; px += ox2) {
                u16 *q0 = buf + px;
                u16 *q1 = buf + px + ox1;
                if (w14) piz_wdec14(*q0, *q1, q0, q1);
                else     piz_wdec16(*q0, *q1, q0, q1);
            }
        }
        p2 = p;
        p >>= 1;
    }
}

static bool exr_piz_decompress(const u8 *src, usize src_len, u8 *dst, usize dst_len,
                               const ExrChannel *chs, i32 n_ch,
                               i32 chunk_x0, i32 chunk_w, i32 chunk_y0, i32 chunk_h) {
    if (src_len < 4 || (dst_len & 1u) != 0)
        return false;

    u8 bitmap[8192];
    memset(bitmap, 0, sizeof(bitmap));
    u16 min_nz = rd_u16(src + 0);
    u16 max_nz = rd_u16(src + 2);
    if (max_nz >= 8192u)
        return false;
    usize pos = 4;
    if (min_nz <= max_nz) {
        usize cnt = (usize)(max_nz - min_nz) + 1;
        if (pos + cnt > src_len)
            return false;
        memcpy(bitmap + min_nz, src + pos, cnt);
        pos += cnt;
    }
    if (pos + 4 > src_len)
        return false;
    u32 huf_bytes = rd_u32(src + pos);
    pos += 4;
    if ((usize)huf_bytes > src_len - pos)
        return false;

    u16 *lut = (u16 *)sys_alloc_zero(65536 * sizeof(u16));
    u16 *wav = (u16 *)sys_alloc_zero(dst_len);
    if (!lut || !wav) {
        sys_free(lut);
        sys_free(wav);
        return false;
    }

    u32 lk = 0;
    for (u32 i = 0; i < 65536u; ++i) {
        if (i == 0 || ((bitmap[i >> 3] >> (i & 7u)) & 1u))
            lut[lk++] = (u16)i;
    }
    u16 max_val = (u16)(lk > 0 ? lk - 1u : 0u);

    usize n_u16 = dst_len >> 1;
    if (!exr_huf_decompress(src + pos, huf_bytes, wav, n_u16)) {
        sys_free(lut);
        sys_free(wav);
        return false;
    }

    // Per-channel 2D Haar decode (subsampling aware)
    usize ch_base[EXR_MAX_CHANNELS];
    i32   ch_nx[EXR_MAX_CHANNELS];
    i32   ch_ny[EXR_MAX_CHANNELS];
    i32   ch_sz[EXR_MAX_CHANNELS];
    usize wpos = 0;
    for (i32 c = 0; c < n_ch; ++c) {
        i32 nx = exr_num_samples(chs[c].x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
        i32 ny = exr_num_samples(chs[c].y_sampling, chunk_y0, chunk_y0 + chunk_h - 1);
        i32 sz = (chs[c].pixel_type == EXR_PT_HALF) ? 1 : 2;
        ch_base[c] = wpos;
        ch_nx[c] = nx;
        ch_ny[c] = ny;
        ch_sz[c] = sz;
        if (nx > 0 && ny > 0) {
            for (i32 j = 0; j < sz; ++j)
                exr_wav2d_decode(wav, wpos + (usize)j, nx, (usize)sz, ny, (usize)nx * (usize)sz, max_val);
            wpos += (usize)nx * (usize)ny * (usize)sz;
        }
    }
    if (wpos != n_u16) {
        sys_free(lut);
        sys_free(wav);
        return false;
    }

    // Apply reverse LUT
    for (usize i = 0; i < n_u16; ++i)
        wav[i] = lut[wav[i]];

    // Rearrange channel-planar -> scanline-major channel-planar
    usize ch_row_idx[EXR_MAX_CHANNELS] = {};
    usize doff = 0;
    for (i32 y = 0; y < chunk_h; ++y) {
        i32 abs_y = chunk_y0 + y;
        for (i32 c = 0; c < n_ch; ++c) {
            if (!exr_coord_sampled(abs_y, chs[c].y_sampling) || ch_nx[c] == 0)
                continue;
            usize row_u16 = (usize)ch_nx[c] * (usize)ch_sz[c];
            usize row_b = row_u16 * 2;
            memcpy(dst + doff, wav + ch_base[c] + ch_row_idx[c] * row_u16, row_b);
            doff += row_b;
            ++ch_row_idx[c];
        }
    }

    sys_free(lut);
    sys_free(wav);
    return doff == dst_len;
}

// ============================================================================
// PXR24 Decompressor (24-bit float / half / uint delta + zlib)
// ============================================================================

static bool exr_pxr24_decompress(const u8 *src, usize src_len, u8 *dst, usize dst_len,
                                 const ExrChannel *chs, i32 n_ch,
                                 i32 chunk_x0, i32 chunk_w, i32 chunk_y0, i32 chunk_h) {
    usize dec_sz = 0;
    for (i32 y = 0; y < chunk_h; ++y) {
        i32 abs_y = chunk_y0 + y;
        for (i32 c = 0; c < n_ch; ++c) {
            if (!exr_coord_sampled(abs_y, chs[c].y_sampling))
                continue;
            i32 nx = exr_num_samples(chs[c].x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
            usize pb = (chs[c].pixel_type == EXR_PT_HALF) ? 2 : (chs[c].pixel_type == EXR_PT_FLOAT ? 3 : 4);
            dec_sz += (usize)nx * pb;
        }
    }
    u8 *scr = (u8 *)sys_alloc(dec_sz ? dec_sz : 1);
    if (!scr)
        return false;
    isize zgot = c_zlib_decompress_into(src, src_len, scr, dec_sz);
    if (zgot != (isize)dec_sz) {
        sys_free(scr);
        return false;
    }

    usize si = 0, oi = 0;
    for (i32 y = 0; y < chunk_h; ++y) {
        i32 abs_y = chunk_y0 + y;
        for (i32 c = 0; c < n_ch; ++c) {
            if (!exr_coord_sampled(abs_y, chs[c].y_sampling))
                continue;
            i32 nx = exr_num_samples(chs[c].x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
            i32 pt = chs[c].pixel_type;
            u32 pixel = 0;
            if (pt == EXR_PT_UINT) {
                const u8 *p0 = scr + si;
                const u8 *p1 = p0 + nx;
                const u8 *p2 = p1 + nx;
                const u8 *p3 = p2 + nx;
                si += (usize)nx * 4;
                for (i32 x = 0; x < nx; ++x) {
                    u32 diff = ((u32)p0[x] << 24) | ((u32)p1[x] << 16) | ((u32)p2[x] << 8) | (u32)p3[x];
                    pixel += diff;
                    wr_u32(dst + oi, pixel);
                    oi += 4;
                }
            } else if (pt == EXR_PT_HALF) {
                const u8 *p0 = scr + si;
                const u8 *p1 = p0 + nx;
                si += (usize)nx * 2;
                for (i32 x = 0; x < nx; ++x) {
                    u32 diff = ((u32)p0[x] << 8) | (u32)p1[x];
                    pixel += diff;
                    u16 h16 = (u16)pixel;
                    __builtin_memcpy(dst + oi, &h16, 2);
                    oi += 2;
                }
            } else { // FLOAT (24-bit)
                const u8 *p0 = scr + si;
                const u8 *p1 = p0 + nx;
                const u8 *p2 = p1 + nx;
                si += (usize)nx * 3;
                for (i32 x = 0; x < nx; ++x) {
                    u32 diff = ((u32)p0[x] << 24) | ((u32)p1[x] << 16) | ((u32)p2[x] << 8);
                    pixel += diff;
                    wr_u32(dst + oi, pixel);
                    oi += 4;
                }
            }
        }
    }

    sys_free(scr);
    return oi == dst_len;
}

// ============================================================================
// B44 / B44A Decompressor (4x4 Half blocks + logTable + subsampling support)
// ============================================================================

static u16 g_b44_log_table[65536];
static _Atomic i32 g_b44_log_ready = 0;

static void b44_init_log_table(void) {
    for (;;) {
        i32 st = atomic_load_explicit(&g_b44_log_ready, memory_order_acquire);
        if (st == 2)
            return;
        if (st == 1) {
            sys_sched_yield();
            continue;
        }
        i32 expected = 0;
        if (atomic_compare_exchange_strong_explicit(&g_b44_log_ready, &expected, 1,
                                                    memory_order_acq_rel, memory_order_acquire)) {
            for (u32 i = 0; i < 65536u; ++i) {
                f32 hf = half_to_f32((u16)i);
                if (!c_isfinitef(hf) || hf < 0.0f) {
                    g_b44_log_table[i] = 0;
                } else if (hf == 0.0f) {
                    g_b44_log_table[i] = 0xFC00u; // -inf in half (8 * log(0))
                } else {
                    f64 lv = 8.0 * c_log((f64)hf);
                    g_b44_log_table[i] = f32_to_half((f32)lv);
                }
            }
            atomic_store_explicit(&g_b44_log_ready, 2, memory_order_release);
            return;
        }
    }
}

static inline void b44_unpack14(const u8 b[14], u16 s[16]) {
    s[0] = (u16)(((u16)b[0] << 8) | (u16)b[1]);
    u32 shift = (u32)(b[2] >> 2);
    u32 bias  = 0x20u << shift;

    s[4]  = (u16)((u32)s[0]  + (((((u32)b[2] << 4) | ((u32)b[3] >> 4)) & 0x3Fu) << shift) - bias);
    s[8]  = (u16)((u32)s[4]  + (((((u32)b[3] << 2) | ((u32)b[4] >> 6)) & 0x3Fu) << shift) - bias);
    s[12] = (u16)((u32)s[8]  + (((u32)b[4] & 0x3Fu) << shift) - bias);

    s[1]  = (u16)((u32)s[0]  + (((u32)(b[5] >> 2)) << shift) - bias);
    s[5]  = (u16)((u32)s[4]  + (((((u32)b[5] << 4) | ((u32)b[6] >> 4)) & 0x3Fu) << shift) - bias);
    s[9]  = (u16)((u32)s[8]  + (((((u32)b[6] << 2) | ((u32)b[7] >> 6)) & 0x3Fu) << shift) - bias);
    s[13] = (u16)((u32)s[12] + (((u32)b[7] & 0x3Fu) << shift) - bias);

    s[2]  = (u16)((u32)s[1]  + (((u32)(b[8] >> 2)) << shift) - bias);
    s[6]  = (u16)((u32)s[5]  + (((((u32)b[8] << 4) | ((u32)b[9] >> 4)) & 0x3Fu) << shift) - bias);
    s[10] = (u16)((u32)s[9]  + (((((u32)b[9] << 2) | ((u32)b[10] >> 6)) & 0x3Fu) << shift) - bias);
    s[14] = (u16)((u32)s[13] + (((u32)b[10] & 0x3Fu) << shift) - bias);

    s[3]  = (u16)((u32)s[2]  + (((u32)(b[11] >> 2)) << shift) - bias);
    s[7]  = (u16)((u32)s[6]  + (((((u32)b[11] << 4) | ((u32)b[12] >> 4)) & 0x3Fu) << shift) - bias);
    s[11] = (u16)((u32)s[10] + (((((u32)b[12] << 2) | ((u32)b[13] >> 6)) & 0x3Fu) << shift) - bias);
    s[15] = (u16)((u32)s[14] + (((u32)b[13] & 0x3Fu) << shift) - bias);

    for (i32 i = 0; i < 16; ++i)
        s[i] = (s[i] & 0x8000u) ? (u16)(s[i] & 0x7FFFu) : (u16)~s[i];
}

static inline void b44_unpack3(const u8 b[3], u16 s[16]) {
    u16 v = (u16)(((u16)b[0] << 8) | (u16)b[1]);
    v = (v & 0x8000u) ? (u16)(v & 0x7FFFu) : (u16)~v;
    for (i32 i = 0; i < 16; ++i)
        s[i] = v;
}

static bool exr_b44_decompress(const u8 *src, usize src_len, u8 *dst, usize dst_len,
                               const ExrChannel *chs, i32 n_ch,
                               i32 chunk_x0, i32 chunk_w, i32 chunk_y0, i32 chunk_h) {
    b44_init_log_table();

    usize ch_off[EXR_MAX_CHANNELS];
    i32   ch_nx[EXR_MAX_CHANNELS];
    i32   ch_ny[EXR_MAX_CHANNELS];
    usize scr_total = 0;
    for (i32 c = 0; c < n_ch; ++c) {
        i32 nx = exr_num_samples(chs[c].x_sampling, chunk_x0, chunk_x0 + chunk_w - 1);
        i32 ny = exr_num_samples(chs[c].y_sampling, chunk_y0, chunk_y0 + chunk_h - 1);
        ch_off[c] = scr_total;
        ch_nx[c]  = nx;
        ch_ny[c]  = ny;
        scr_total += (usize)nx * (usize)ny * (usize)exr_pt_bytes(chs[c].pixel_type);
    }
    if (scr_total != dst_len)
        return false;

    u8 *scr = (u8 *)sys_alloc(scr_total ? scr_total : 1);
    if (!scr)
        return false;

    usize in_pos = 0;
    for (i32 c = 0; c < n_ch; ++c) {
        i32 nx = ch_nx[c], ny = ch_ny[c];
        usize bpe = (usize)exr_pt_bytes(chs[c].pixel_type);
        usize nbytes = (usize)nx * (usize)ny * bpe;
        if (nbytes == 0)
            continue;

        if (chs[c].pixel_type != EXR_PT_HALF) {
            if (nbytes > src_len - in_pos) { sys_free(scr); return false; }
            memcpy(scr + ch_off[c], src + in_pos, nbytes);
            in_pos += nbytes;
            continue;
        }

        u16 *base = (u16 *)(scr + ch_off[c]);
        for (i32 y = 0; y < ny; y += 4) {
            u16 *row0 = base + (usize)y * (usize)nx;
            u16 *row1 = row0 + nx;
            u16 *row2 = row1 + nx;
            u16 *row3 = row2 + nx;
            for (i32 x = 0; x < nx; x += 4) {
                if (in_pos + 3 > src_len) { sys_free(scr); return false; }
                u16 s[16];
                if (src[in_pos + 2] >= (13u << 2)) {
                    b44_unpack3(src + in_pos, s);
                    in_pos += 3;
                } else {
                    if (in_pos + 14 > src_len) { sys_free(scr); return false; }
                    b44_unpack14(src + in_pos, s);
                    in_pos += 14;
                }
                if (chs[c].p_linear) {
                    for (i32 k = 0; k < 16; ++k)
                        s[k] = g_b44_log_table[s[k]];
                }
                i32 nw = (x + 4 <= nx) ? 4 : (nx - x);
                memcpy(row0 + x, &s[0], (usize)nw * 2);
                if (y + 1 < ny) memcpy(row1 + x, &s[4],  (usize)nw * 2);
                if (y + 2 < ny) memcpy(row2 + x, &s[8],  (usize)nw * 2);
                if (y + 3 < ny) memcpy(row3 + x, &s[12], (usize)nw * 2);
            }
        }
    }

    // Rearrange channel-planar -> scanline-major channel-planar
    usize ch_row_idx[EXR_MAX_CHANNELS] = {};
    usize out_pos = 0;
    for (i32 y = 0; y < chunk_h; ++y) {
        i32 abs_y = chunk_y0 + y;
        for (i32 c = 0; c < n_ch; ++c) {
            if (!exr_coord_sampled(abs_y, chs[c].y_sampling) || ch_nx[c] == 0)
                continue;
            usize bpl = (usize)ch_nx[c] * (usize)exr_pt_bytes(chs[c].pixel_type);
            memcpy(dst + out_pos, scr + ch_off[c] + ch_row_idx[c] * bpl, bpl);
            out_pos += bpl;
            ++ch_row_idx[c];
        }
    }

    sys_free(scr);
    return out_pos == dst_len;
}

// ============================================================================
// DWAA / DWAB Decompressor (DwaToLinear LUT, 8x8 iDCT, CSC709, v0/v1/v2 rules)
// ============================================================================

static u16 g_dwa_to_linear[65536];
static _Atomic i32 g_dwa_lut_ready = 0;

static void dwa_init_lut(void) {
    for (;;) {
        i32 st = atomic_load_explicit(&g_dwa_lut_ready, memory_order_acquire);
        if (st == 2)
            return;
        if (st == 1) {
            sys_sched_yield();
            continue;
        }
        i32 expected = 0;
        if (atomic_compare_exchange_strong_explicit(&g_dwa_lut_ready, &expected, 1,
                                                    memory_order_acq_rel, memory_order_acquire)) {
            g_dwa_to_linear[0] = 0;
            for (u32 i = 1; i < 65536u; ++i) {
                if ((i & 0x7C00u) == 0x7C00u) {
                    g_dwa_to_linear[i] = 0;
                    continue;
                }
                f32 hf = half_to_f32((u16)i);
                f32 sgn = hf < 0.0f ? -1.0f : 1.0f;
                f32 ah = c_fabsf(hf);
                f32 val;
                if (ah <= 1.0f) {
                    val = sgn * c_powf(ah, 2.2f);
                } else {
                    f32 ex = ah - 1.0f;
                    if (ex > 45.0f)
                        val = sgn * PBRT_INF;
                    else
                        val = sgn * c_powf(0x1.20cce8p+3f, ex); // pow(2.7182818, 2.2) in f32
                }
                g_dwa_to_linear[i] = f32_to_half(val);
            }
            atomic_store_explicit(&g_dwa_lut_ready, 2, memory_order_release);
            return;
        }
    }
}

static const u8 g_dwa_zigzag[64] = {
     0,  1,  5,  6, 14, 15, 27, 28,
     2,  4,  7, 13, 16, 26, 29, 42,
     3,  8, 12, 17, 25, 30, 41, 43,
     9, 11, 18, 24, 31, 40, 44, 53,
    10, 19, 23, 32, 39, 45, 52, 54,
    20, 22, 33, 38, 46, 51, 55, 60,
    21, 34, 37, 47, 50, 56, 59, 61,
    35, 36, 48, 49, 57, 58, 62, 63,
};

// Exact OpenEXR DWA DCT constants
constexpr f32 DWA_A = 0x1.6a09f4p-2f;
constexpr f32 DWA_B = 0x1.f62982p-2f;
constexpr f32 DWA_C = 0x1.d906cp-2f;
constexpr f32 DWA_D = 0x1.a9b668p-2f;
constexpr f32 DWA_E = 0x1.1c73cep-2f;
constexpr f32 DWA_F = 0x1.87de6cp-3f;
constexpr f32 DWA_G = 0x1.8f8c1cp-4f;

static inline void dwa_idct_1d(f32 r[8], bool column) {
    f32 x0 = r[0], x1 = r[1], x2 = r[2], x3 = r[3];
    f32 x4 = r[4], x5 = r[5], x6 = r[6], x7 = r[7];

    // Match the OpenEXR AVX inverse DCT on both passes. The two addition
    // trees round differently before conversion to half and the nonlinear lookup.
    f32 e0, e1, e2, e3, o1, o2, o3;
    f32 o0 = (x1 * DWA_B + x3 * DWA_D) + (x5 * DWA_E + x7 * DWA_G);
    if (column) {
        f32 sum = x0 * DWA_A + x4 * DWA_A, diff = x0 * DWA_A - x4 * DWA_A;
        f32 p = x2 * DWA_C + x6 * DWA_F, q = x2 * DWA_F - x6 * DWA_C;
        e0 = sum + p;
        e1 = diff + q;
        e2 = diff - q;
        e3 = sum - p;
        o1 = x1 * DWA_D - (x3 * DWA_G + x5 * DWA_B) - x7 * DWA_E;
        o2 = x1 * DWA_E - x3 * DWA_B + x5 * DWA_G + x7 * DWA_D;
        o3 = (x1 * DWA_G + x5 * DWA_D) - (x3 * DWA_E + x7 * DWA_B);
    } else {
        e0 = (x0 * DWA_A + x2 * DWA_C) + (x4 * DWA_A + x6 * DWA_F);
        e1 = (x0 * DWA_A + x2 * DWA_F) - (x4 * DWA_A + x6 * DWA_C);
        e2 = (x0 * DWA_A - x2 * DWA_F) - (x4 * DWA_A - x6 * DWA_C);
        e3 = (x0 * DWA_A - x2 * DWA_C) + (x4 * DWA_A - x6 * DWA_F);
        o1 = (x1 * DWA_D - x3 * DWA_G) - (x5 * DWA_B + x7 * DWA_E);
        o2 = (x1 * DWA_E - x3 * DWA_B) + (x5 * DWA_G + x7 * DWA_D);
        o3 = (x1 * DWA_G - x3 * DWA_E) + (x5 * DWA_D - x7 * DWA_B);
    }

    r[0] = e0 + o0; r[7] = e0 - o0;
    r[1] = e1 + o1; r[6] = e1 - o1;
    r[2] = e2 + o2; r[5] = e2 - o2;
    r[3] = e3 + o3; r[4] = e3 - o3;
}

static void dwa_idct8x8(f32 data[64], i32 zeroed_rows) {
    if (zeroed_rows == 7) {
        dwa_idct_1d(data, false);
        for (i32 x = 0; x < 8; ++x) {
            f32 v = data[x] * DWA_A;
            for (i32 y = 0; y < 8; ++y)
                data[y * 8 + x] = v;
        }
        return;
    }
    i32 nz = 8 - zeroed_rows;
    for (i32 y = 0; y < nz; ++y)
        dwa_idct_1d(data + y * 8, false);
    for (i32 x = 0; x < 8; ++x) {
        f32 col[8];
        for (i32 y = 0; y < 8; ++y)
            col[y] = (y < nz) ? data[y * 8 + x] : 0.0f;
        dwa_idct_1d(col, true);
        for (i32 y = 0; y < 8; ++y)
            data[y * 8 + x] = col[y];
    }
}

typedef struct {
    const char *suffix;
    i32         scheme; // 0=UNKNOWN, 1=LOSSY_DCT, 2=RLE
    i32         pt;
    i32         csc;    // -1, 0, 1, 2
    bool        ci;     // case-insensitive
} DwaRule;

typedef struct {
    const char *prefix;
    i32         prefix_len;
    i32         idx[3];
} DwaPrefixSlot;

static bool dwa_lossy_dct_decode(i32 num_comp, const i32 ch_idx[3],
                                 const ExrChannel *chs, const usize *row_offs,
                                 const u16 *packed_ac, usize ac_lim, usize *ac_pos_p,
                                 const u16 *packed_dc, usize *dc_pos_p, usize *rem_dc_p,
                                 bool use_to_linear, i32 width, i32 height, u8 *dst) {
    i32 nbx = (width + 7) >> 3;
    i32 nby = (height + 7) >> 3;
    usize nb_xy = (usize)nbx * (usize)nby;
    usize need_dc = (usize)num_comp * nb_xy;
    if (*rem_dc_p < need_dc)
        return false;

    u16 *row_blk[3] = { nullptr, nullptr, nullptr };
    usize curr_dc[3];
    usize dc_start = *dc_pos_p;
    for (i32 c = 0; c < num_comp; ++c) {
        row_blk[c] = (u16 *)sys_alloc_zero((usize)nbx * 64 * sizeof(u16));
        if (!row_blk[c]) {
            for (i32 k = 0; k < c; ++k) sys_free(row_blk[k]);
            return false;
        }
        curr_dc[c] = dc_start + (usize)c * nb_xy;
    }

    usize ac_pos = *ac_pos_p;
    f32 dct_data[3][64];
    u16 half_zig[64];

    for (i32 by = 0; by < nby; ++by) {
        i32 max_y = (by == nby - 1) ? (height - by * 8) : 8;
        for (i32 bx = 0; bx < nbx; ++bx) {
            bool blk_const = true;
            for (i32 comp = 0; comp < num_comp; ++comp) {
                memset(half_zig, 0, sizeof(half_zig));
                u16 dc_val = packed_dc[curr_dc[comp]++];
                half_zig[0] = dc_val;

                i32 dcomp = 1;
                i32 last_nz = 0;
                while (dcomp < 64) {
                    if (ac_pos >= ac_lim) {
                        for (i32 k = 0; k < num_comp; ++k) sys_free(row_blk[k]);
                        return false;
                    }
                    u16 av = packed_ac[ac_pos++];
                    if (av == 0xFF00u) {
                        dcomp = 64;
                    } else if ((av >> 8) == 0xFFu) {
                        dcomp += (i32)(av & 0xFFu);
                    } else {
                        half_zig[dcomp] = av;
                        last_nz = dcomp;
                        ++dcomp;
                    }
                }

                if (last_nz == 0) {
                    f32 v = half_to_f32(dc_val) * DWA_A * DWA_A;
                    for (i32 k = 0; k < 64; ++k)
                        dct_data[comp][k] = v;
                } else {
                    blk_const = false;
                    for (i32 zi = 0; zi < 64; ++zi)
                        dct_data[comp][zi] = half_to_f32(half_zig[g_dwa_zigzag[zi]]);
                    i32 zrows = 0;
                    if (last_nz < 2)       zrows = 7;
                    else if (last_nz < 3)  zrows = 6;
                    else if (last_nz < 9)  zrows = 5;
                    else if (last_nz < 10) zrows = 4;
                    else if (last_nz < 20) zrows = 3;
                    else if (last_nz < 21) zrows = 2;
                    else if (last_nz < 35) zrows = 1;
                    dwa_idct8x8(dct_data[comp], zrows);
                }
            }

            if (num_comp == 3) {
                // Inverse CSC709: Y, Cb, Cr -> R, G, B
                i32 cnt = blk_const ? 1 : 64;
                for (i32 k = 0; k < cnt; ++k) {
                    f32 s0 = dct_data[0][k];
                    f32 s1 = dct_data[1][k];
                    f32 s2 = dct_data[2][k];
                    dct_data[0][k] = s0 + 1.5747f * s2;
                    dct_data[1][k] = s0 - 0.1873f * s1 - 0.4682f * s2;
                    dct_data[2][k] = s0 + 1.8556f * s1;
                }
            }

            for (i32 comp = 0; comp < num_comp; ++comp) {
                u16 *bdst = row_blk[comp] + (usize)bx * 64;
                if (blk_const) {
                    u16 hv = f32_to_half(dct_data[comp][0]);
                    for (i32 k = 0; k < 64; ++k)
                        bdst[k] = hv;
                } else {
                    for (i32 k = 0; k < 64; ++k)
                        bdst[k] = f32_to_half(dct_data[comp][k]);
                }
            }
        }

        // Unblock 8 rows into dst
        i32 y0 = by * 8;
        for (i32 comp = 0; comp < num_comp; ++comp) {
            i32 ch = ch_idx[comp];
            const u16 *rb = row_blk[comp];
            for (i32 dy = 0; dy < max_y; ++dy) {
                i32 uy = y0 + dy;
                u8 *drow = dst + row_offs[(usize)ch * (usize)height + (usize)uy];
                for (i32 ux = 0; ux < width; ++ux) {
                    u16 hv = rb[((usize)(ux >> 3) << 6) + (usize)(dy * 8 + (ux & 7))];
                    if (use_to_linear)
                        hv = g_dwa_to_linear[hv];
                    __builtin_memcpy(drow + (usize)ux * 2, &hv, 2);
                }
            }
        }
    }

    // Expand FLOAT channels in-place (reverse x order)
    for (i32 comp = 0; comp < num_comp; ++comp) {
        i32 ch = ch_idx[comp];
        if (chs[ch].pixel_type == EXR_PT_FLOAT) {
            for (i32 uy = 0; uy < height; ++uy) {
                u8 *drow = dst + row_offs[(usize)ch * (usize)height + (usize)uy];
                for (i32 ux = width - 1; ux >= 0; --ux) {
                    u16 hv = rd_u16(drow + (usize)ux * 2);
                    f32 fv = half_to_f32(hv);
                    wr_f32(drow + (usize)ux * 4, fv);
                }
            }
        }
    }

    *ac_pos_p = ac_pos;
    *dc_pos_p = dc_start + need_dc;
    *rem_dc_p -= need_dc;
    for (i32 k = 0; k < num_comp; ++k)
        sys_free(row_blk[k]);
    return true;
}

static bool exr_dwa_decompress(const u8 *src, usize src_len, u8 *dst, usize dst_len,
                               const ExrChannel *chs, i32 n_ch, i32 width, i32 height) {
    dwa_init_lut();
    if (src_len < 88 || width <= 0 || height <= 0 || n_ch <= 0 || n_ch > EXR_MAX_CHANNELS)
        return false;

    u64 version    = rd_u64(src + 0);
    i64 unk_uncomp = rd_i64(src + 8);
    i64 unk_comp   = rd_i64(src + 16);
    i64 ac_comp    = rd_i64(src + 24);
    i64 dc_comp    = rd_i64(src + 32);
    i64 rle_comp   = rd_i64(src + 40);
    i64 rle_uncomp = rd_i64(src + 48);
    i64 rle_raw    = rd_i64(src + 56);
    i64 tot_ac     = rd_i64(src + 64);
    i64 tot_dc     = rd_i64(src + 72);
    i64 ac_mode    = rd_i64(src + 80);

    if (version > 2 || unk_uncomp < 0 || unk_comp < 0 || ac_comp < 0 || dc_comp < 0 ||
        rle_comp < 0 || rle_uncomp < 0 || rle_raw < 0 || tot_ac < 0 || tot_dc < 0)
        return false;
    if ((u64)unk_comp > src_len || (u64)ac_comp > src_len ||
        (u64)dc_comp > src_len || (u64)rle_comp > src_len)
        return false;
    u64 comp_sum = (u64)unk_comp + (u64)ac_comp + (u64)dc_comp + (u64)rle_comp;
    if (88 + comp_sum > src_len)
        return false;

    DwaRule stack_rules[64];
    DwaRule *rules = stack_rules;
    DwaRule *rules_heap = nullptr;
    i32 n_rules = 0;
    usize data_ptr = 88;

    if (version < 2) {
        static const struct { const char *suf; i32 csc; } legacy_dct[] = {
            {"r", 0}, {"red", 0}, {"g", 1}, {"grn", 1}, {"green", 1},
            {"b", 2}, {"blu", 2}, {"blue", 2}, {"y", -1}, {"by", -1}, {"ry", -1},
        };
        for (usize i = 0; i < ARRAY_LEN(legacy_dct); ++i) {
            rules[n_rules++] = (DwaRule){ legacy_dct[i].suf, 1, EXR_PT_HALF,  legacy_dct[i].csc, true };
            rules[n_rules++] = (DwaRule){ legacy_dct[i].suf, 1, EXR_PT_FLOAT, legacy_dct[i].csc, true };
        }
        rules[n_rules++] = (DwaRule){ "a", 2, EXR_PT_UINT,  -1, true };
        rules[n_rules++] = (DwaRule){ "a", 2, EXR_PT_HALF,  -1, true };
        rules[n_rules++] = (DwaRule){ "a", 2, EXR_PT_FLOAT, -1, true };
    } else {
        if (src_len - 88 < 2)
            return false;
        u16 rsz = rd_u16(src + 88);
        if (rsz < 2 || (usize)rsz > src_len - 88)
            return false;
        data_ptr = 88 + (usize)rsz;
        // Pass 1: count & validate
        usize rp = 90, rem = (usize)rsz - 2;
        i32 cnt = 0;
        while (rem > 0) {
            if (rem < 3) return false;
            isize sl = exr_strnlen_bounded(src + rp, rem - 2);
            if (sl < 0 || sl > 128) return false;
            usize need = (usize)sl + 3;
            if (rem < need) return false;
            u8 val = src[rp + (usize)sl + 1];
            u8 typ = src[rp + (usize)sl + 2];
            i32 csc = (i32)(val >> 4) - 1;
            i32 sch = (i32)((val >> 2) & 3u);
            if (csc < -1 || csc >= 3 || sch >= 3 || typ >= 3) return false;
            if (sch == 1 && typ == EXR_PT_UINT) return false;
            ++cnt;
            rp += need;
            rem -= need;
        }
        if (cnt > 64) {
            rules_heap = (DwaRule *)sys_alloc((usize)cnt * sizeof(DwaRule));
            if (!rules_heap) return false;
            rules = rules_heap;
        }
        rp = 90; rem = (usize)rsz - 2;
        while (rem > 0) {
            const char *suf = (const char *)(src + rp);
            usize sl = strlen(suf);
            u8 val = src[rp + sl + 1];
            u8 typ = src[rp + sl + 2];
            rules[n_rules++] = (DwaRule){
                .suffix = suf,
                .scheme = (i32)((val >> 2) & 3u),
                .pt     = (i32)typ,
                .csc    = (i32)(val >> 4) - 1,
                .ci     = (val & 1u) != 0,
            };
            rp += sl + 3;
            rem -= sl + 3;
        }
    }

    usize off_unk = data_ptr;
    usize off_ac  = off_unk + (usize)unk_comp;
    usize off_dc  = off_ac  + (usize)ac_comp;
    usize off_rle = off_dc  + (usize)dc_comp;
    if (off_rle + (usize)rle_comp > src_len) {
        sys_free(rules_heap);
        return false;
    }

    // Classify channels & build CSC prefix slots
    i32 ch_scheme[EXR_MAX_CHANNELS] = {};
    bool ch_proc[EXR_MAX_CHANNELS] = {};
    DwaPrefixSlot pfx_slots[EXR_MAX_CHANNELS];
    i32 n_pfx = 0;

    for (i32 c = 0; c < n_ch; ++c) {
        const char *name = chs[c].name;
        const char *dot = c_strrchr(name, '.');
        i32 pfx_len = dot ? (i32)(dot - name + 1) : 0;
        const char *suf = name + pfx_len;

        i32 slot = -1;
        for (i32 m = 0; m < n_pfx; ++m) {
            if (pfx_slots[m].prefix_len == pfx_len &&
                (pfx_len == 0 || memcmp(pfx_slots[m].prefix, name, (usize)pfx_len) == 0)) {
                slot = m;
                break;
            }
        }
        if (slot < 0) {
            slot = n_pfx++;
            pfx_slots[slot].prefix = name;
            pfx_slots[slot].prefix_len = pfx_len;
            pfx_slots[slot].idx[0] = pfx_slots[slot].idx[1] = pfx_slots[slot].idx[2] = -1;
        }

        for (i32 r = 0; r < n_rules; ++r) {
            if (rules[r].pt != chs[c].pixel_type)
                continue;
            bool m = rules[r].ci ? exr_streq_icase(suf, rules[r].suffix) : c_streq(suf, rules[r].suffix);
            if (m) {
                ch_scheme[c] = rules[r].scheme;
                if (rules[r].csc >= 0 && rules[r].csc < 3)
                    pfx_slots[slot].idx[rules[r].csc] = c;
            }
        }
    }
    sys_free(rules_heap);
    rules_heap = nullptr;

    usize pix_cnt = (usize)width * (usize)height;
    usize blocks = (usize)((width + 7) >> 3) * (usize)((height + 7) >> 3);
    usize n_dct = 0, rle_bsz = 0, unk_bsz = 0, exp_row = 0;
    for (i32 c = 0; c < n_ch; ++c) {
        usize bps = (usize)exr_pt_bytes(chs[c].pixel_type);
        exp_row += (usize)width * bps;
        usize pix_b = pix_cnt * bps;
        if (ch_scheme[c] == 1)      ++n_dct;
        else if (ch_scheme[c] == 2) rle_bsz += pix_b * 2;
        else                        unk_bsz += pix_b;
    }
    if (exp_row * (usize)height != dst_len)
        return false;

    usize planar_unk_sz = 0;
    if (unk_bsz > 0) {
        usize q = (unk_bsz + 9999) / 10000;
        if (q < 1) q = 1;
        planar_unk_sz = unk_bsz + q * 5 + 24;
    }
    usize packed_ac_len = blocks * 63 * n_dct;
    usize packed_dc_len = blocks * n_dct;

    u8  *planar_unk = nullptr;
    u16 *packed_ac  = nullptr;
    u16 *packed_dc  = nullptr;
    u8  *planar_rle = nullptr;
    usize *row_offs = nullptr;
    bool ok = false;

    // 1. UNKNOWN stream
    if (unk_comp > 0) {
        if ((usize)unk_uncomp > planar_unk_sz) goto cleanup;
        planar_unk = (u8 *)sys_alloc(planar_unk_sz);
        if (!planar_unk) goto cleanup;
        if (c_zlib_decompress_into(src + off_unk, (usize)unk_comp, planar_unk, (usize)unk_uncomp) != (isize)unk_uncomp)
            goto cleanup;
    } else if (unk_uncomp != 0) {
        goto cleanup;
    }

    // 2. AC stream
    if (ac_comp > 0) {
        if (packed_ac_len == 0 || (u64)tot_ac > packed_ac_len) goto cleanup;
        packed_ac = (u16 *)sys_alloc_zero(packed_ac_len * sizeof(u16));
        if (!packed_ac) goto cleanup;
        if (ac_mode == 0) {
            if (!exr_huf_decompress(src + off_ac, (usize)ac_comp, packed_ac, (usize)tot_ac))
                goto cleanup;
        } else if (ac_mode == 1) {
            usize ac_b = (usize)tot_ac * 2;
            if (c_zlib_decompress_into(src + off_ac, (usize)ac_comp, (u8 *)packed_ac, ac_b) != (isize)ac_b)
                goto cleanup;
        } else {
            goto cleanup;
        }
    } else if (tot_ac != 0) {
        goto cleanup;
    }

    // 3. DC stream
    if (dc_comp > 0) {
        if (tot_dc <= 0 || (u64)tot_dc > packed_dc_len) goto cleanup;
        usize dc_b = (usize)tot_dc * 2;
        packed_dc = (u16 *)sys_alloc_zero(packed_dc_len * sizeof(u16));
        u8 *dc_tmp = (u8 *)sys_alloc(dc_b);
        if (!packed_dc || !dc_tmp) { sys_free(dc_tmp); goto cleanup; }
        isize zdc = c_zlib_decompress_into(src + off_dc, (usize)dc_comp, dc_tmp, dc_b);
        if (zdc != (isize)dc_b) { sys_free(dc_tmp); goto cleanup; }
        exr_unpredict_and_reorder(dc_tmp, (u8 *)packed_dc, dc_b);
        sys_free(dc_tmp);
    } else if (tot_dc != 0) {
        goto cleanup;
    }

    // 4. RLE stream
    if (rle_raw > 0) {
        if (rle_uncomp <= 0 || rle_comp <= 0 || (usize)rle_uncomp > rle_bsz || (usize)rle_raw > rle_bsz)
            goto cleanup;
        planar_rle = (u8 *)sys_alloc_zero(rle_bsz);
        u8 *rle_tmp = (u8 *)sys_alloc((usize)rle_uncomp);
        if (!planar_rle || !rle_tmp) { sys_free(rle_tmp); goto cleanup; }
        isize zr = c_zlib_decompress_into(src + off_rle, (usize)rle_comp, rle_tmp, (usize)rle_uncomp);
        bool rok = (zr == (isize)rle_uncomp) && exr_rle_decompress(rle_tmp, (usize)rle_uncomp, planar_rle, (usize)rle_raw);
        sys_free(rle_tmp);
        if (!rok) goto cleanup;
    }

    // Compute row_offs[c * height + y] in dst
    row_offs = (usize *)sys_alloc((usize)n_ch * (usize)height * sizeof(usize));
    if (!row_offs) goto cleanup;
    usize opos = 0;
    for (i32 y = 0; y < height; ++y) {
        for (i32 c = 0; c < n_ch; ++c) {
            row_offs[(usize)c * (usize)height + (usize)y] = opos;
            opos += (usize)width * (usize)exr_pt_bytes(chs[c].pixel_type);
        }
    }

    // Decode 3-channel CSC709 groups
    usize ac_pos = 0, dc_pos = 0, rem_dc = (usize)tot_dc;
    usize ac_lim = (usize)tot_ac < packed_ac_len ? (usize)tot_ac : packed_ac_len;
    for (i32 p = 0; p < n_pfx; ++p) {
        i32 c0 = pfx_slots[p].idx[0], c1 = pfx_slots[p].idx[1], c2 = pfx_slots[p].idx[2];
        if (c0 >= 0 && c1 >= 0 && c2 >= 0) {
            if (ch_scheme[c0] != 1 || ch_scheme[c1] != 1 || ch_scheme[c2] != 1)
                goto cleanup;
            if (!dwa_lossy_dct_decode(3, pfx_slots[p].idx, chs, row_offs,
                                      packed_ac, ac_lim, &ac_pos,
                                      packed_dc, &dc_pos, &rem_dc,
                                      true, width, height, dst))
                goto cleanup;
            ch_proc[c0] = ch_proc[c1] = ch_proc[c2] = true;
        }
    }

    // Decode remaining individual channels
    usize rle_pl = 0, unk_pos = 0;
    for (i32 c = 0; c < n_ch; ++c) {
        usize bps = (usize)exr_pt_bytes(chs[c].pixel_type);
        usize unc_sz = pix_cnt * bps;
        i32 sch = ch_scheme[c];
        usize cur_rle_pl = rle_pl;
        if (sch == 2)
            rle_pl += unc_sz;
        if (ch_proc[c])
            continue;

        if (sch == 1) {
            i32 one[3] = { c, 0, 0 };
            bool use_lin = (chs[c].p_linear == 0);
            if (!dwa_lossy_dct_decode(1, one, chs, row_offs,
                                      packed_ac, ac_lim, &ac_pos,
                                      packed_dc, &dc_pos, &rem_dc,
                                      use_lin, width, height, dst))
                goto cleanup;
        } else if (sch == 2) {
            if (cur_rle_pl + unc_sz > rle_bsz || cur_rle_pl + unc_sz > (usize)rle_raw)
                goto cleanup;
            usize planes[4];
            for (usize b = 0; b < bps; ++b)
                planes[b] = cur_rle_pl + b * pix_cnt;
            for (i32 y = 0; y < height; ++y) {
                u8 *drow = dst + row_offs[(usize)c * (usize)height + (usize)y];
                for (i32 x = 0; x < width; ++x) {
                    for (usize b = 0; b < bps; ++b)
                        *drow++ = planar_rle[planes[b]++];
                }
            }
        } else {
            usize scan_b = (usize)width * bps;
            for (i32 y = 0; y < height; ++y) {
                if (unk_pos + scan_b > (usize)unk_uncomp)
                    goto cleanup;
                u8 *drow = dst + row_offs[(usize)c * (usize)height + (usize)y];
                memcpy(drow, planar_unk + unk_pos, scan_b);
                unk_pos += scan_b;
            }
        }
    }

    ok = true;

cleanup:
    sys_free(row_offs);
    sys_free(planar_rle);
    sys_free(packed_dc);
    sys_free(packed_ac);
    sys_free(planar_unk);
    return ok;
}

// ============================================================================
// Unified Block Decompressor
// ============================================================================

static bool exr_decompress_block(i32 comp, const u8 *src, usize src_len,
                                 u8 *dst, usize dst_len,
                                 const ExrChannel *chs, i32 n_ch,
                                 i32 chunk_x0, i32 chunk_w, i32 chunk_y0, i32 chunk_h) {
    if (dst_len == 0)
        return true;

    // OpenEXR stores raw bytes if compression did not shrink the chunk, even for DWA.
    if (comp == EXR_COMP_NONE || src_len == dst_len) {
        if (src_len != dst_len)
            return false;
        memcpy(dst, src, dst_len);
        return true;
    }

    if (comp == EXR_COMP_RLE) {
        u8 *tmp = (u8 *)sys_alloc(dst_len);
        if (!tmp) return false;
        bool ok = exr_rle_decompress(src, src_len, tmp, dst_len);
        if (ok) exr_unpredict_and_reorder(tmp, dst, dst_len);
        sys_free(tmp);
        return ok;
    }

    if (comp == EXR_COMP_ZIPS || comp == EXR_COMP_ZIP) {
        u8 *tmp = (u8 *)sys_alloc(dst_len);
        if (!tmp) return false;
        isize z = c_zlib_decompress_into(src, src_len, tmp, dst_len);
        bool ok = (z == (isize)dst_len);
        if (ok) exr_unpredict_and_reorder(tmp, dst, dst_len);
        sys_free(tmp);
        return ok;
    }

    if (comp == EXR_COMP_PIZ)
        return exr_piz_decompress(src, src_len, dst, dst_len, chs, n_ch, chunk_x0, chunk_w, chunk_y0, chunk_h);

    if (comp == EXR_COMP_PXR24)
        return exr_pxr24_decompress(src, src_len, dst, dst_len, chs, n_ch, chunk_x0, chunk_w, chunk_y0, chunk_h);

    if (comp == EXR_COMP_B44 || comp == EXR_COMP_B44A)
        return exr_b44_decompress(src, src_len, dst, dst_len, chs, n_ch, chunk_x0, chunk_w, chunk_y0, chunk_h);

    if (comp == EXR_COMP_DWAA || comp == EXR_COMP_DWAB)
        return exr_dwa_decompress(src, src_len, dst, dst_len, chs, n_ch, chunk_w, chunk_h);

    return false;
}

// ============================================================================
// Header Parsing
// ============================================================================

static bool exr_parse_one_header(const u8 *data, usize len, usize *pos_p, ExrHeader *hdr, bool store) {
    usize pos = *pos_p;
    for (;;) {
        if (pos >= len)
            return false;
        if (data[pos] == 0) {
            ++pos;
            *pos_p = pos;
            return true;
        }
        isize nlen = exr_strnlen_bounded(data + pos, len - pos);
        if (nlen <= 0 || nlen > 255)
            return false;
        const char *aname = (const char *)(data + pos);
        pos += (usize)nlen + 1;

        if (pos >= len) return false;
        isize tlen = exr_strnlen_bounded(data + pos, len - pos);
        if (tlen <= 0 || tlen > 255)
            return false;
        const char *atype = (const char *)(data + pos);
        pos += (usize)tlen + 1;

        if (pos + 4 > len) return false;
        u32 asize = rd_u32(data + pos);
        pos += 4;
        if ((usize)asize > len - pos)
            return false;
        const u8 *aval = data + pos;
        pos += (usize)asize;

        if (!store)
            continue;

        if (c_streq(aname, "channels") && c_streq(atype, "chlist")) {
            usize cp = 0;
            hdr->n_channels = 0;
            while (cp < asize) {
                if (aval[cp] == 0) { ++cp; break; }
                isize clen = exr_strnlen_bounded(aval + cp, asize - cp);
                if (clen <= 0 || clen >= 256) return false;
                if (cp + (usize)clen + 1 + 16 > asize) return false;
                if (hdr->n_channels >= EXR_MAX_CHANNELS) return false;
                ExrChannel *ch = &hdr->channels[hdr->n_channels++];
                memcpy(ch->name, aval + cp, (usize)clen + 1);
                cp += (usize)clen + 1;
                ch->pixel_type = rd_i32(aval + cp + 0);
                ch->p_linear   = aval[cp + 4];
                ch->x_sampling = rd_i32(aval + cp + 8);
                ch->y_sampling = rd_i32(aval + cp + 12);
                cp += 16;
                if (ch->pixel_type < 0 || ch->pixel_type > 2) return false;
                if (ch->x_sampling <= 0 || ch->y_sampling <= 0) return false;
            }
        } else if (c_streq(aname, "compression") && asize == 1) {
            hdr->compression = aval[0];
            hdr->has_compression = true;
        } else if (c_streq(aname, "dataWindow") && c_streq(atype, "box2i") && asize == 16) {
            hdr->dw_min_x = rd_i32(aval + 0);
            hdr->dw_min_y = rd_i32(aval + 4);
            hdr->dw_max_x = rd_i32(aval + 8);
            hdr->dw_max_y = rd_i32(aval + 12);
            hdr->has_dw = true;
        } else if (c_streq(aname, "displayWindow") && c_streq(atype, "box2i") && asize == 16) {
            hdr->disp_min_x = rd_i32(aval + 0);
            hdr->disp_min_y = rd_i32(aval + 4);
            hdr->disp_max_x = rd_i32(aval + 8);
            hdr->disp_max_y = rd_i32(aval + 12);
            hdr->has_disp = true;
        } else if (c_streq(aname, "tiles") && c_streq(atype, "tiledesc") && asize == 9) {
            hdr->tile_x = (i32)rd_u32(aval + 0);
            hdr->tile_y = (i32)rd_u32(aval + 4);
            hdr->tile_level_mode = (u8)(aval[8] & 0x0Fu);
            hdr->tile_round_mode = (u8)((aval[8] >> 4) & 0x0Fu);
            hdr->has_tiles = true;
        } else if (c_streq(aname, "type") && c_streq(atype, "string")) {
            if (asize == 10 && memcmp(aval, "tiledimage", 10) == 0) {
                if (!hdr->is_tiled && !hdr->is_multipart) return false;
                hdr->is_tiled = true;
            } else if (asize == 13 && memcmp(aval, "scanlineimage", 13) == 0) {
                if (hdr->is_tiled && !hdr->is_multipart) return false;
                hdr->is_tiled = false;
            } else if ((asize == 12 && memcmp(aval, "deepscanline", 12) == 0) ||
                       (asize == 8  && memcmp(aval, "deeptile", 8) == 0)) {
                return false;
            }
            if (hdr->collect_extra) {
                usize nlen = strlen(aname);
                char *k = (char *)sys_alloc(nlen + 1);
                char *v = (char *)sys_alloc((usize)asize + 1);
                CppExrStrAttr *arr = (CppExrStrAttr *)sys_realloc(
                    hdr->strings, (usize)(hdr->n_strings + 1) * sizeof(CppExrStrAttr));
                if (!k || !v || !arr) {
                    sys_free(k); sys_free(v);
                    if (arr) hdr->strings = arr;
                    return false;
                }
                memcpy(k, aname, nlen + 1);
                if (asize > 0) memcpy(v, aval, asize);
                v[asize] = '\0';
                hdr->strings = arr;
                hdr->strings[hdr->n_strings].name = k;
                hdr->strings[hdr->n_strings].value = v;
                hdr->n_strings++;
            }
        } else if (c_streq(aname, "chunkCount") && c_streq(atype, "int") && asize == 4) {
            hdr->chunk_count = rd_i32(aval);
            hdr->has_chunk_count = true;
        } else if (c_streq(aname, "chromaticities") && asize == 32) {
            for (i32 i = 0; i < 8; ++i)
                hdr->chroma[i] = rd_f32(aval + i * 4);
            hdr->has_chromaticities = true;
        } else if (c_streq(aname, "renderTimeSeconds") && c_streq(atype, "float") && asize == 4) {
            hdr->render_time_sec = rd_f32(aval);
            hdr->has_render_time = true;
        } else if (c_streq(aname, "samplesPerPixel") && c_streq(atype, "int") && asize == 4) {
            hdr->spp = rd_i32(aval);
            hdr->has_spp = true;
        } else if (c_streq(aname, "MSE") && c_streq(atype, "float") && asize == 4) {
            hdr->mse = rd_f32(aval);
            hdr->has_mse = true;
        } else if (c_streq(aname, "worldToCamera") && c_streq(atype, "m44f") && asize == 64) {
            for (i32 i = 0; i < 16; ++i)
                hdr->world_to_camera[i] = rd_f32(aval + i * 4);
            hdr->has_world_to_camera = true;
        } else if (c_streq(aname, "worldToNDC") && c_streq(atype, "m44f") && asize == 64) {
            for (i32 i = 0; i < 16; ++i)
                hdr->world_to_ndc[i] = rd_f32(aval + i * 4);
            hdr->has_world_to_ndc = true;
        } else if (hdr->collect_extra && c_streq(atype, "string")) {
            usize nlen = strlen(aname);
            char *k = (char *)sys_alloc(nlen + 1);
            char *v = (char *)sys_alloc((usize)asize + 1);
            CppExrStrAttr *arr = (CppExrStrAttr *)sys_realloc(
                hdr->strings, (usize)(hdr->n_strings + 1) * sizeof(CppExrStrAttr));
            if (!k || !v || !arr) {
                sys_free(k); sys_free(v);
                if (arr) hdr->strings = arr;
                return false;
            }
            memcpy(k, aname, nlen + 1);
            if (asize > 0) memcpy(v, aval, asize);
            v[asize] = '\0';
            hdr->strings = arr;
            hdr->strings[hdr->n_strings].name = k;
            hdr->strings[hdr->n_strings].value = v;
            hdr->n_strings++;
        } else if (hdr->collect_extra && c_streq(atype, "stringvector")) {
            usize nlen = strlen(aname);
            char *k = (char *)sys_alloc(nlen + 1);
            if (!k) return false;
            memcpy(k, aname, nlen + 1);
            char **vals = nullptr;
            i32 cnt = 0;
            usize sp = 0;
            bool sv_ok = true;
            while (sp < asize) {
                if (sp + 4 > asize) { sv_ok = false; break; }
                u32 slen = rd_u32(aval + sp);
                sp += 4;
                if ((usize)slen > asize - sp) { sv_ok = false; break; }
                char *sv = (char *)sys_alloc((usize)slen + 1);
                char **nvals = (char **)sys_realloc(vals, (usize)(cnt + 1) * sizeof(char *));
                if (!sv || !nvals) {
                    sys_free(sv);
                    if (nvals) vals = nvals;
                    sv_ok = false;
                    break;
                }
                if (slen > 0) memcpy(sv, aval + sp, slen);
                sv[slen] = '\0';
                sp += slen;
                vals = nvals;
                vals[cnt++] = sv;
            }
            if (!sv_ok) {
                for (i32 j = 0; j < cnt; ++j) sys_free(vals[j]);
                sys_free(vals);
                sys_free(k);
                return false;
            }
            CppExrStrVecAttr *arr = (CppExrStrVecAttr *)sys_realloc(
                hdr->string_vectors, (usize)(hdr->n_string_vectors + 1) * sizeof(CppExrStrVecAttr));
            if (!arr) {
                for (i32 j = 0; j < cnt; ++j) sys_free(vals[j]);
                sys_free(vals);
                sys_free(k);
                return false;
            }
            hdr->string_vectors = arr;
            hdr->string_vectors[hdr->n_string_vectors].name = k;
            hdr->string_vectors[hdr->n_string_vectors].values = vals;
            hdr->string_vectors[hdr->n_string_vectors].count = cnt;
            hdr->n_string_vectors++;
        }
    }
}

static i32 exr_calc_tile_chunks(const ExrHeader *hdr, i32 w, i32 h) {
    if (hdr->tile_x <= 0 || hdr->tile_y <= 0)
        return 0;
    if (hdr->tile_level_mode == 0) { // ONE_LEVEL
        i64 nx = ((i64)w + hdr->tile_x - 1) / hdr->tile_x;
        i64 ny = ((i64)h + hdr->tile_y - 1) / hdr->tile_y;
        i64 tot = nx * ny;
        return (tot > 0 && tot < (1ll << 24)) ? (i32)tot : 0;
    }
    // MIPMAP (1) or RIPMAP (2)
    i32 max_d = w > h ? w : h;
    i32 n_lx = 1, n_ly = 1;
    if (hdr->tile_level_mode == 1) {
        i32 d = max_d;
        i32 nl = 1;
        while (d > 1) { d = hdr->tile_round_mode ? ((d + 1) >> 1) : (d >> 1); ++nl; }
        i64 tot = 0;
        i32 lw = w, lh = h;
        for (i32 l = 0; l < nl; ++l) {
            tot += (((i64)lw + hdr->tile_x - 1) / hdr->tile_x) *
                   (((i64)lh + hdr->tile_y - 1) / hdr->tile_y);
            if (lw > 1) lw = hdr->tile_round_mode ? ((lw + 1) >> 1) : (lw >> 1);
            if (lh > 1) lh = hdr->tile_round_mode ? ((lh + 1) >> 1) : (lh >> 1);
        }
        return (tot > 0 && tot < (1ll << 24)) ? (i32)tot : 0;
    }
    if (hdr->tile_level_mode == 2) {
        i32 d = w; while (d > 1) { d = hdr->tile_round_mode ? ((d + 1) >> 1) : (d >> 1); ++n_lx; }
        d = h;     while (d > 1) { d = hdr->tile_round_mode ? ((d + 1) >> 1) : (d >> 1); ++n_ly; }
        i64 tot = 0;
        i32 lh = h;
        for (i32 ly = 0; ly < n_ly; ++ly) {
            i32 lw = w;
            for (i32 lx = 0; lx < n_lx; ++lx) {
                tot += (((i64)lw + hdr->tile_x - 1) / hdr->tile_x) *
                       (((i64)lh + hdr->tile_y - 1) / hdr->tile_y);
                if (lw > 1) lw = hdr->tile_round_mode ? ((lw + 1) >> 1) : (lw >> 1);
            }
            if (lh > 1) lh = hdr->tile_round_mode ? ((lh + 1) >> 1) : (lh >> 1);
        }
        return (tot > 0 && tot < (1ll << 24)) ? (i32)tot : 0;
    }
    return 0;
}

// ============================================================================
// Y/RY/BY -> RGB Reconstruction (exact OpenEXR 14-tap chroma filter + YCAtoRGBA)
// ============================================================================

static void exr_upsample_chroma_plane(const f32 *sub, i32 sw, i32 sh,
                                      i32 full_w, i32 full_h, i32 sx, i32 sy,
                                      i32 min_x, i32 min_y, f32 *full_out) {
    // Place known samples and reconstruct missing odd samples (nearest/linear/OpenEXR 14-tap for 2x2)
    if (sx == 1 && sy == 1) {
        memcpy(full_out, sub, (usize)full_w * (usize)full_h * sizeof(f32));
        return;
    }
    if (sw <= 0 || sh <= 0 || !sub) {
        memset(full_out, 0, (usize)full_w * (usize)full_h * sizeof(f32));
        return;
    }
    // Horizontal reconstruction per sampled row into temp [sh * full_w]
    f32 *h_buf = (f32 *)sys_alloc((usize)sh * (usize)full_w * sizeof(f32));
    if (!h_buf) return;

    static const f32 w7[7] = {
        0.627123f, -0.186077f, 0.087929f, -0.043159f, 0.019597f, -0.007540f, 0.002128f
    };

    for (i32 ry = 0; ry < sh; ++ry) {
        const f32 *srow = sub + (usize)ry * (usize)sw;
        f32 *drow = h_buf + (usize)ry * (usize)full_w;
        for (i32 x = 0; x < full_w; ++x) {
            i32 abs_x = min_x + x;
            if (sx == 2) {
                i32 first_x = (min_x & 1) ? (min_x + 1) : min_x;
                if ((abs_x & 1) == 0) {
                    i32 ix = i32_clamp((abs_x - first_x) >> 1, 0, sw - 1);
                    drow[x] = srow[ix];
                } else {
                    i32 i_lo = (abs_x - 1 - first_x) >> 1;
                    f32 acc = 0.0f;
                    for (i32 k = 0; k < 7; ++k) {
                        i32 il = i32_clamp(i_lo - k, 0, sw - 1);
                        i32 ir = i32_clamp(i_lo + 1 + k, 0, sw - 1);
                        acc += (srow[il] + srow[ir]) * w7[k];
                    }
                    drow[x] = acc;
                }
            } else {
                i32 ix = i32_clamp(x / sx, 0, sw - 1);
                drow[x] = srow[ix];
            }
        }
    }

    // Vertical reconstruction into full_out [full_h * full_w]
    i32 first_y = (sy == 2 && (min_y & 1)) ? (min_y + 1) : min_y;
    for (i32 y = 0; y < full_h; ++y) {
        i32 abs_y = min_y + y;
        f32 *drow = full_out + (usize)y * (usize)full_w;
        if (sy == 1) {
            memcpy(drow, h_buf + (usize)y * (usize)full_w, (usize)full_w * sizeof(f32));
        } else if (sy == 2) {
            if ((abs_y & 1) == 0) {
                i32 iy = i32_clamp((abs_y - first_y) >> 1, 0, sh - 1);
                memcpy(drow, h_buf + (usize)iy * (usize)full_w, (usize)full_w * sizeof(f32));
            } else {
                i32 i_lo = (abs_y - 1 - first_y) >> 1;
                for (i32 x = 0; x < full_w; ++x) {
                    f32 acc = 0.0f;
                    for (i32 k = 0; k < 7; ++k) {
                        i32 il = i32_clamp(i_lo - k, 0, sh - 1);
                        i32 ir = i32_clamp(i_lo + 1 + k, 0, sh - 1);
                        acc += (h_buf[(usize)il * (usize)full_w + (usize)x] +
                                h_buf[(usize)ir * (usize)full_w + (usize)x]) * w7[k];
                    }
                    drow[x] = acc;
                }
            }
        } else {
            i32 iy = i32_clamp(y / sy, 0, sh - 1);
            memcpy(drow, h_buf + (usize)iy * (usize)full_w, (usize)full_w * sizeof(f32));
        }
    }
    sys_free(h_buf);
}

// ============================================================================
// Parallel Chunk Decode Context
// ============================================================================

typedef struct {
    u8   *block_buf;
    usize block_cap;
} ExrDecodeScratch;

typedef struct {
    const u8         *data;
    usize             len;
    const ExrHeader  *hdr;
    const u64        *offsets;
    i32               width;
    i32               height;
    i32               lines_per_block;
    f32              *ch_planes[EXR_MAX_CHANNELS];
    u16              *ch_planes_half[EXR_MAX_CHANNELS];
    bool              keep_half_raw;
    i32               ch_sw[EXR_MAX_CHANNELS];
    i32               ch_sh[EXR_MAX_CHANNELS];
    ExrDecodeScratch *scratches;
    i32               n_scratches;
    _Atomic i32       had_error;
} ExrDecodeCtx;

static void exr_store_block_pixels(const ExrDecodeCtx *ctx, const u8 *raw,
                                   i32 x0, i32 bw, i32 y0, i32 bh) {
    const ExrHeader *hdr = ctx->hdr;
    usize roff = 0;
    for (i32 ly = 0; ly < bh; ++ly) {
        i32 abs_y = y0 + ly;
        for (i32 c = 0; c < hdr->n_channels; ++c) {
            const ExrChannel *ch = &hdr->channels[c];
            if (!exr_coord_sampled(abs_y, ch->y_sampling))
                continue;
            i32 nx = exr_num_samples(ch->x_sampling, x0, x0 + bw - 1);
            if (nx == 0)
                continue;

            // Destination coordinates in channel plane
            i32 dst_y = exr_num_samples(ch->y_sampling, hdr->dw_min_y, abs_y) - 1;
            i32 dst_x0 = exr_num_samples(ch->x_sampling, hdr->dw_min_x, x0 - 1);
            if (dst_y < 0 || dst_y >= ctx->ch_sh[c] || dst_x0 < 0 || dst_x0 + nx > ctx->ch_sw[c]) {
                roff += (usize)nx * (usize)exr_pt_bytes(ch->pixel_type);
                continue;
            }

            if (ctx->keep_half_raw && ch->pixel_type == EXR_PT_HALF) {
                u16 *hp = ctx->ch_planes_half[c] + (usize)dst_y * (usize)ctx->ch_sw[c] + (usize)dst_x0;
                memcpy(hp, raw + roff, (usize)nx * 2);
                roff += (usize)nx * 2;
                continue;
            }

            f32 *dp = ctx->ch_planes[c] + (usize)dst_y * (usize)ctx->ch_sw[c] + (usize)dst_x0;
            if (ch->pixel_type == EXR_PT_HALF) {
                for (i32 x = 0; x < nx; ++x)
                    dp[x] = half_to_f32(rd_u16(raw + roff + (usize)x * 2));
                roff += (usize)nx * 2;
            } else if (ch->pixel_type == EXR_PT_FLOAT) {
                memcpy(dp, raw + roff, (usize)nx * 4);
                roff += (usize)nx * 4;
            } else { // UINT
                for (i32 x = 0; x < nx; ++x)
                    dp[x] = (f32)rd_u32(raw + roff + (usize)x * 4);
                roff += (usize)nx * 4;
            }
        }
    }
}

static void exr_decode_chunk_range(i64 start, i64 end, i32 tid, void *vctx) {
    ExrDecodeCtx *ctx = (ExrDecodeCtx *)vctx;
    const ExrHeader *hdr = ctx->hdr;
    const u8 *data = ctx->data;
    usize len = ctx->len;

    i32 slot = (tid >= 0 && tid < ctx->n_scratches) ? tid : 0;
    ExrDecodeScratch *sc = &ctx->scratches[slot];
    u8 *block_buf = sc->block_buf;
    usize block_cap = sc->block_cap;

    for (i64 ci = start; ci < end; ++ci) {
        if (atomic_load_explicit(&ctx->had_error, memory_order_relaxed) != 0)
            break;

        u64 off = ctx->offsets[ci];
        if (off >= len) {
            atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
            break;
        }
        usize pos = (usize)off;

        if (hdr->is_multipart) {
            if (pos + 4 > len) { atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed); break; }
            i32 part = rd_i32(data + pos);
            pos += 4;
            if (part != 0)
                continue;
        }

        i32 x0, y0, bw, bh;
        if (hdr->is_tiled) {
            if (pos + 20 > len) { atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed); break; }
            i32 tx = rd_i32(data + pos + 0);
            i32 ty = rd_i32(data + pos + 4);
            i32 lx = rd_i32(data + pos + 8);
            i32 ly = rd_i32(data + pos + 12);
            i32 packed_sz = rd_i32(data + pos + 16);
            pos += 20;
            if (packed_sz < 0 || (usize)packed_sz > len - pos) {
                atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
                break;
            }
            if (lx != 0 || ly != 0)
                continue; // Only level 0
            i64 rx0 = (i64)tx * hdr->tile_x;
            i64 ry0 = (i64)ty * hdr->tile_y;
            if (tx < 0 || ty < 0 || rx0 >= ctx->width || ry0 >= ctx->height) {
                atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
                break;
            }
            bw = (i32)((rx0 + hdr->tile_x <= ctx->width) ? hdr->tile_x : (ctx->width - rx0));
            bh = (i32)((ry0 + hdr->tile_y <= ctx->height) ? hdr->tile_y : (ctx->height - ry0));
            x0 = hdr->dw_min_x + (i32)rx0;
            y0 = hdr->dw_min_y + (i32)ry0;

            usize raw_sz = 0;
            for (i32 lyi = 0; lyi < bh; ++lyi) {
                for (i32 c = 0; c < hdr->n_channels; ++c) {
                    if (!exr_coord_sampled(y0 + lyi, hdr->channels[c].y_sampling)) continue;
                    i32 nx = exr_num_samples(hdr->channels[c].x_sampling, x0, x0 + bw - 1);
                    raw_sz += (usize)nx * (usize)exr_pt_bytes(hdr->channels[c].pixel_type);
                }
            }
            if (raw_sz > block_cap) {
                u8 *nb = (u8 *)sys_realloc(block_buf, raw_sz);
                if (!nb) { atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed); break; }
                block_buf = nb;
                block_cap = raw_sz;
            }
            if (!exr_decompress_block(hdr->compression, data + pos, (usize)packed_sz,
                                      block_buf, raw_sz, hdr->channels, hdr->n_channels,
                                      x0, bw, y0, bh)) {
                atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
                break;
            }
            exr_store_block_pixels(ctx, block_buf, x0, bw, y0, bh);
        } else {
            if (pos + 8 > len) { atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed); break; }
            i32 y_coord = rd_i32(data + pos + 0);
            i32 packed_sz = rd_i32(data + pos + 4);
            pos += 8;
            if (packed_sz < 0 || (usize)packed_sz > len - pos) {
                atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
                break;
            }
            if (y_coord < hdr->dw_min_y || y_coord > hdr->dw_max_y) {
                atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
                break;
            }
            x0 = hdr->dw_min_x;
            y0 = y_coord;
            bw = ctx->width;
            i32 rem_h = hdr->dw_max_y - y_coord + 1;
            bh = rem_h < ctx->lines_per_block ? rem_h : ctx->lines_per_block;

            usize raw_sz = 0;
            for (i32 lyi = 0; lyi < bh; ++lyi) {
                for (i32 c = 0; c < hdr->n_channels; ++c) {
                    if (!exr_coord_sampled(y0 + lyi, hdr->channels[c].y_sampling)) continue;
                    i32 nx = exr_num_samples(hdr->channels[c].x_sampling, x0, x0 + bw - 1);
                    raw_sz += (usize)nx * (usize)exr_pt_bytes(hdr->channels[c].pixel_type);
                }
            }
            if (raw_sz > block_cap) {
                u8 *nb = (u8 *)sys_realloc(block_buf, raw_sz);
                if (!nb) { atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed); break; }
                block_buf = nb;
                block_cap = raw_sz;
            }
            if (!exr_decompress_block(hdr->compression, data + pos, (usize)packed_sz,
                                      block_buf, raw_sz, hdr->channels, hdr->n_channels,
                                      x0, bw, y0, bh)) {
                atomic_store_explicit(&ctx->had_error, 1, memory_order_relaxed);
                break;
            }
            exr_store_block_pixels(ctx, block_buf, x0, bw, y0, bh);
        }
    }

    sc->block_buf = block_buf;
    sc->block_cap = block_cap;
}

// ============================================================================
// Public OpenEXR Reader: c_exr_read_mem
// ============================================================================

static i32 exr_find_channel(const ExrHeader *hdr, const char *name) {
    for (i32 i = 0; i < hdr->n_channels; ++i) {
        if (c_streq(hdr->channels[i].name, name))
            return i;
    }
    return -1;
}

bool c_exr_read_mem(const u8 *data, usize len, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!data || len < 16)
        return false;

    if (rd_u32(data) != 0x01312F76u)
        return false;
    u32 ver_flags = rd_u32(data + 4);
    if ((ver_flags & 0xFFu) != 2u)
        return false;
    if ((ver_flags & 0x800u) != 0) // Deep data unsupported
        return false;

    ExrHeader *hdr_p = (ExrHeader *)sys_alloc_zero(sizeof(ExrHeader));
    ExrDecodeCtx *ctx_p = (ExrDecodeCtx *)sys_alloc_zero(sizeof(ExrDecodeCtx));
    if (!hdr_p || !ctx_p) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }
    hdr_p->is_tiled     = (ver_flags & 0x200u) != 0;
    hdr_p->is_multipart = (ver_flags & 0x1000u) != 0;

    usize pos = 8;
    if (!exr_parse_one_header(data, len, &pos, hdr_p, true)) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }

    if (hdr_p->is_multipart) {
        // Skip remaining part headers until empty header (NUL byte)
        for (;;) {
            if (pos >= len) { sys_free(hdr_p); sys_free(ctx_p); return false; }
            if (data[pos] == 0) { ++pos; break; }
            if (!exr_parse_one_header(data, len, &pos, hdr_p, false)) {
                sys_free(hdr_p); sys_free(ctx_p);
                return false;
            }
        }
    }

    if (!hdr_p->has_dw || !hdr_p->has_compression || hdr_p->n_channels <= 0 ||
        hdr_p->dw_max_x < hdr_p->dw_min_x || hdr_p->dw_max_y < hdr_p->dw_min_y) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }
    i64 w64 = (i64)hdr_p->dw_max_x - (i64)hdr_p->dw_min_x + 1;
    i64 h64 = (i64)hdr_p->dw_max_y - (i64)hdr_p->dw_min_y + 1;
    if (w64 <= 0 || h64 <= 0 || w64 > (1 << 20) || h64 > (1 << 20)) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }
    i32 width = (i32)w64, height = (i32)h64;
    if ((u64)width * (u64)height > (1ull << 28)) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }

    i32 lpb = exr_lines_per_block(hdr_p->compression);
    if (lpb <= 0) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }

    i32 n_chunks = 0;
    if (hdr_p->is_tiled) {
        if (!hdr_p->has_tiles || hdr_p->tile_x <= 0 || hdr_p->tile_y <= 0) {
            sys_free(hdr_p); sys_free(ctx_p);
            return false;
        }
        n_chunks = hdr_p->has_chunk_count ? hdr_p->chunk_count : exr_calc_tile_chunks(hdr_p, width, height);
    } else {
        i32 scan_chunks = (height + lpb - 1) / lpb;
        n_chunks = hdr_p->has_chunk_count ? hdr_p->chunk_count : scan_chunks;
    }
    if (n_chunks <= 0 || (u64)n_chunks * 8ull > len - pos) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }

    u64 *offsets = (u64 *)sys_alloc((usize)n_chunks * sizeof(u64));
    if (!offsets) {
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }
    for (i32 i = 0; i < n_chunks; ++i)
        offsets[i] = rd_u64(data + pos + (usize)i * 8);

    // Allocate per-channel planar float buffers
    ctx_p->data = data;
    ctx_p->len  = len;
    ctx_p->hdr  = hdr_p;
    ctx_p->offsets = offsets;
    ctx_p->width = width;
    ctx_p->height = height;
    ctx_p->lines_per_block = lpb;
    atomic_init(&ctx_p->had_error, 0);

    bool alloc_ok = true;
    for (i32 c = 0; c < hdr_p->n_channels; ++c) {
        ctx_p->ch_sw[c] = exr_num_samples(hdr_p->channels[c].x_sampling, hdr_p->dw_min_x, hdr_p->dw_max_x);
        ctx_p->ch_sh[c] = exr_num_samples(hdr_p->channels[c].y_sampling, hdr_p->dw_min_y, hdr_p->dw_max_y);
        usize cnt = (usize)ctx_p->ch_sw[c] * (usize)ctx_p->ch_sh[c];
        ctx_p->ch_planes[c] = (f32 *)sys_alloc_zero((cnt ? cnt : 1) * sizeof(f32));
        if (!ctx_p->ch_planes[c]) { alloc_ok = false; break; }
    }
    if (!alloc_ok) {
        for (i32 c = 0; c < hdr_p->n_channels; ++c) sys_free(ctx_p->ch_planes[c]);
        sys_free(offsets);
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }

    bool use_par = (sys_parallel_nthreads() > 1 && n_chunks >= 8);
    i32 n_slots = use_par ? sys_parallel_nthreads() : 1;
    if (n_slots < 1) n_slots = 1;
    ExrDecodeScratch *scratches = (ExrDecodeScratch *)sys_alloc_zero((usize)n_slots * sizeof(ExrDecodeScratch));
    if (!scratches) {
        for (i32 c = 0; c < hdr_p->n_channels; ++c) sys_free(ctx_p->ch_planes[c]);
        sys_free(offsets);
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }
    ctx_p->scratches = scratches;
    ctx_p->n_scratches = n_slots;

    if (use_par) {
        sys_parallel_for(0, n_chunks, 1, exr_decode_chunk_range, ctx_p);
    } else {
        exr_decode_chunk_range(0, n_chunks, 0, ctx_p);
    }
    for (i32 i = 0; i < n_slots; ++i)
        sys_free(scratches[i].block_buf);
    sys_free(scratches);
    sys_free(offsets);

    if (atomic_load_explicit(&ctx_p->had_error, memory_order_acquire) != 0) {
        for (i32 c = 0; c < hdr_p->n_channels; ++c) sys_free(ctx_p->ch_planes[c]);
        sys_free(hdr_p); sys_free(ctx_p);
        return false;
    }

    // Determine output channel mapping & pixel format
    i32 idx_r  = exr_find_channel(hdr_p, "R");
    i32 idx_g  = exr_find_channel(hdr_p, "G");
    i32 idx_b  = exr_find_channel(hdr_p, "B");
    i32 idx_a  = exr_find_channel(hdr_p, "A");
    i32 idx_y  = exr_find_channel(hdr_p, "Y");
    i32 idx_ry = exr_find_channel(hdr_p, "RY");
    i32 idx_by = exr_find_channel(hdr_p, "BY");

    bool all_half = true;
    for (i32 c = 0; c < hdr_p->n_channels; ++c) {
        if (hdr_p->channels[c].pixel_type != EXR_PT_HALF)
            all_half = false;
    }

    i32 out_ch = 0;
    bool has_alpha = false;
    f32 *pixels = nullptr;
    usize npix = (usize)width * (usize)height;

    if (idx_r >= 0 && idx_g >= 0 && idx_b >= 0) {
        // RGB or RGBA (+ any extra channels if present)
        i32 order[EXR_MAX_CHANNELS];
        order[0] = idx_r;
        order[1] = idx_g;
        order[2] = idx_b;
        out_ch = 3;
        if (idx_a >= 0) {
            order[out_ch++] = idx_a;
            has_alpha = true;
        }
        for (i32 c = 0; c < hdr_p->n_channels; ++c) {
            if (c != idx_r && c != idx_g && c != idx_b && c != idx_a)
                order[out_ch++] = c;
        }

        pixels = (f32 *)sys_alloc(npix * (usize)out_ch * sizeof(f32));
        if (!pixels) goto fail_planes;

        // Upsample any subsampled channels if needed
        f32 **full_ch = (f32 **)sys_alloc_zero((usize)out_ch * sizeof(f32 *));
        if (!full_ch) { sys_free(pixels); goto fail_planes; }
        for (i32 k = 0; k < out_ch; ++k) {
            i32 c = order[k];
            if (hdr_p->channels[c].x_sampling == 1 && hdr_p->channels[c].y_sampling == 1) {
                full_ch[k] = ctx_p->ch_planes[c];
            } else {
                full_ch[k] = (f32 *)sys_alloc(npix * sizeof(f32));
                if (!full_ch[k]) {
                    for (i32 j = 0; j < k; ++j)
                        if (full_ch[j] != ctx_p->ch_planes[order[j]]) sys_free(full_ch[j]);
                    sys_free(full_ch);
                    sys_free(pixels);
                    goto fail_planes;
                }
                exr_upsample_chroma_plane(ctx_p->ch_planes[c], ctx_p->ch_sw[c], ctx_p->ch_sh[c],
                                          width, height, hdr_p->channels[c].x_sampling, hdr_p->channels[c].y_sampling,
                                          hdr_p->dw_min_x, hdr_p->dw_min_y, full_ch[k]);
            }
        }

        for (usize i = 0; i < npix; ++i) {
            f32 *dp = pixels + i * (usize)out_ch;
            for (i32 k = 0; k < out_ch; ++k)
                dp[k] = full_ch[k][i];
        }

        for (i32 k = 0; k < out_ch; ++k) {
            if (full_ch[k] != ctx_p->ch_planes[order[k]])
                sys_free(full_ch[k]);
        }
        sys_free(full_ch);
    } else if (idx_y >= 0 && idx_ry >= 0 && idx_by >= 0) {
        // Luminance/Chroma (Y, RY, BY [, A]) -> RGB(A) via YCAtoRGBA
        has_alpha = (idx_a >= 0);
        out_ch = has_alpha ? 4 : 3;
        pixels = (f32 *)sys_alloc(npix * (usize)out_ch * sizeof(f32));
        f32 *full_ry = (f32 *)sys_alloc(npix * sizeof(f32));
        f32 *full_by = (f32 *)sys_alloc(npix * sizeof(f32));
        if (!pixels || !full_ry || !full_by) {
            sys_free(pixels); sys_free(full_ry); sys_free(full_by);
            goto fail_planes;
        }
        exr_upsample_chroma_plane(ctx_p->ch_planes[idx_ry], ctx_p->ch_sw[idx_ry], ctx_p->ch_sh[idx_ry],
                                  width, height, hdr_p->channels[idx_ry].x_sampling, hdr_p->channels[idx_ry].y_sampling,
                                  hdr_p->dw_min_x, hdr_p->dw_min_y, full_ry);
        exr_upsample_chroma_plane(ctx_p->ch_planes[idx_by], ctx_p->ch_sw[idx_by], ctx_p->ch_sh[idx_by],
                                  width, height, hdr_p->channels[idx_by].x_sampling, hdr_p->channels[idx_by].y_sampling,
                                  hdr_p->dw_min_x, hdr_p->dw_min_y, full_by);

        f32 yw[3];
        exr_compute_yw(hdr_p, yw);
        const f32 *y_p = ctx_p->ch_planes[idx_y];
        const f32 *a_p = has_alpha ? ctx_p->ch_planes[idx_a] : nullptr;
        for (usize i = 0; i < npix; ++i) {
            f32 Y  = y_p[i];
            f32 ry = full_ry[i];
            f32 by = full_by[i];
            f32 r, g, b;
            if (ry == 0.0f && by == 0.0f) {
                r = g = b = Y;
            } else {
                r = (ry + 1.0f) * Y;
                b = (by + 1.0f) * Y;
                g = (Y - r * yw[0] - b * yw[2]) / yw[1];
            }
            f32 *dp = pixels + i * (usize)out_ch;
            dp[0] = r; dp[1] = g; dp[2] = b;
            if (has_alpha)
                dp[3] = a_p[i];
        }
        sys_free(full_ry);
        sys_free(full_by);
    } else {
        // Generic N-channel (including single-channel Y)
        out_ch = hdr_p->n_channels;
        has_alpha = (idx_a >= 0);
        pixels = (f32 *)sys_alloc(npix * (usize)out_ch * sizeof(f32));
        if (!pixels) goto fail_planes;
        for (usize i = 0; i < npix; ++i) {
            f32 *dp = pixels + i * (usize)out_ch;
            for (i32 c = 0; c < out_ch; ++c)
                dp[c] = ctx_p->ch_planes[c][i];
        }
    }

    for (i32 c = 0; c < hdr_p->n_channels; ++c)
        sys_free(ctx_p->ch_planes[c]);

    out->width           = width;
    out->height          = height;
    out->n_channels      = out_ch;
    out->fmt             = all_half ? CIMG_FMT_HALF : CIMG_FMT_FLOAT;
    out->colorspace      = hdr_p->has_chromaticities ? exr_detect_colorspace(hdr_p->chroma) : CIMG_CS_SRGB;
    out->has_alpha       = has_alpha;
    out->alpha_linear    = has_alpha;
    out->pixels_f32      = pixels;
    out->pixels_u8       = nullptr;
    out->data_x0         = hdr_p->dw_min_x;
    out->data_y0         = hdr_p->dw_min_y;
    out->data_x1         = hdr_p->dw_max_x + 1;
    out->data_y1         = hdr_p->dw_max_y + 1;
    out->full_w          = hdr_p->has_disp ? (hdr_p->disp_max_x - hdr_p->disp_min_x + 1) : width;
    out->full_h          = hdr_p->has_disp ? (hdr_p->disp_max_y - hdr_p->disp_min_y + 1) : height;
    out->render_time_sec = hdr_p->render_time_sec;
    out->spp             = hdr_p->spp;
    sys_free(hdr_p);
    sys_free(ctx_p);
    return true;

fail_planes:
    for (i32 c = 0; c < hdr_p->n_channels; ++c)
        sys_free(ctx_p->ch_planes[c]);
    sys_free(hdr_p);
    sys_free(ctx_p);
    return false;
}

// ============================================================================
// Public OpenEXR Writer: c_exr_write (ZIP-compressed Half or Float scanline EXR)
// ============================================================================

typedef struct {
    u8   *data;
    usize len;
    usize cap;
    bool  oom;
} ExrOutBuf;

static bool eb_reserve(ExrOutBuf *b, usize extra) {
    if (b->oom) return false;
    if (extra <= b->cap - b->len)
        return true;
    if (extra > SIZE_MAX - b->len) { b->oom = true; return false; }
    usize need = b->len + extra;
    usize ncap = b->cap ? b->cap : 4096;
    while (ncap < need) {
        if (ncap > SIZE_MAX / 2) { ncap = need; break; }
        ncap *= 2;
    }
    u8 *np = (u8 *)sys_realloc(b->data, ncap);
    if (!np) { b->oom = true; return false; }
    b->data = np;
    b->cap = ncap;
    return true;
}

static bool eb_push(ExrOutBuf *b, const void *src, usize n) {
    if (!eb_reserve(b, n)) return false;
    memcpy(b->data + b->len, src, n);
    b->len += n;
    return true;
}

static bool eb_push_u8(ExrOutBuf *b, u8 v)  { return eb_push(b, &v, 1); }
static bool eb_push_i32(ExrOutBuf *b, i32 v) { return eb_push(b, &v, 4); }
static bool eb_push_u32(ExrOutBuf *b, u32 v) { return eb_push(b, &v, 4); }
static bool eb_push_f32(ExrOutBuf *b, f32 v) { return eb_push(b, &v, 4); }

static bool eb_push_attr(ExrOutBuf *b, const char *name, const char *type, const void *val, u32 sz) {
    if (!eb_push(b, name, strlen(name) + 1)) return false;
    if (!eb_push(b, type, strlen(type) + 1)) return false;
    if (!eb_push_u32(b, sz)) return false;
    if (sz > 0 && !eb_push(b, val, sz)) return false;
    return true;
}

typedef struct {
    u8 *raw_blk;
    u8 *tmp_blk;
} ExrWriteScratch;

typedef struct {
    const CImage    *img;
    i32              w, h, nc, lpb;
    usize            bps;
    bool             write_half;
    i32              ch_src[4];
    u8             **chunk_bufs;
    usize           *chunk_lens;
    ExrWriteScratch *scratches;
    i32              n_scratches;
    bool             failed;
} ExrSimpleWriteCtx;

static void exr_simple_write_chunk_range(i64 begin, i64 end, i32 tid, void *raw) {
    ExrSimpleWriteCtx *ctx = (ExrSimpleWriteCtx *)raw;
    usize max_raw = (usize)ctx->lpb * (usize)ctx->w * (usize)ctx->nc * ctx->bps;
    i32 slot = (tid >= 0 && tid < ctx->n_scratches) ? tid : 0;
    ExrWriteScratch *sc = &ctx->scratches[slot];
    if (!sc->raw_blk) sc->raw_blk = (u8 *)sys_alloc(max_raw);
    if (!sc->tmp_blk) sc->tmp_blk = (u8 *)sys_alloc(max_raw);
    if (!sc->raw_blk || !sc->tmp_blk) {
        __atomic_store_n(&ctx->failed, true, __ATOMIC_RELEASE);
        return;
    }
    u8 *raw_blk = sc->raw_blk;
    u8 *tmp_blk = sc->tmp_blk;
    const CImage *im = ctx->img;
    i32 iw = ctx->w, ih = ctx->h, inc = ctx->nc;
    for (i32 ci = (i32)begin; ci < (i32)end; ++ci) {
        if (__atomic_load_n(&ctx->failed, __ATOMIC_RELAXED))
            break;
        i32 y0 = ci * ctx->lpb;
        i32 bh = (y0 + ctx->lpb <= ih) ? ctx->lpb : (ih - y0);
        usize raw_sz = (usize)bh * (usize)iw * (usize)inc * ctx->bps;

        usize rpos = 0;
        for (i32 ly = 0; ly < bh; ++ly) {
            i32 y = y0 + ly;
            for (i32 c = 0; c < inc; ++c) {
                i32 sc = ctx->ch_src[c];
                if (im->pixels_f32) {
                    const f32 *srow = im->pixels_f32 + (usize)y * (usize)iw * (usize)inc;
                    if (ctx->write_half) {
                        for (i32 x = 0; x < iw; ++x) {
                            u16 hv = f32_to_half(srow[(usize)x * (usize)inc + (usize)sc]);
                            __builtin_memcpy(raw_blk + rpos, &hv, 2);
                            rpos += 2;
                        }
                    } else {
                        for (i32 x = 0; x < iw; ++x) {
                            f32 fv = srow[(usize)x * (usize)inc + (usize)sc];
                            wr_f32(raw_blk + rpos, fv);
                            rpos += 4;
                        }
                    }
                } else {
                    const u8 *srow = im->pixels_u8 + (usize)y * (usize)iw * (usize)inc;
                    const bool is_alpha_ch = (im->alpha_linear && im->has_alpha && sc == inc - 1);
                    const CImgEncoding u8_enc = is_alpha_ch
                        ? CIMG_ENC_LINEAR
                        : ((im->u8_encoding == CIMG_ENC_AUTO) ? CIMG_ENC_SRGB : im->u8_encoding);
                    const f32 u8_gam = (im->u8_gamma > 0.0f) ? im->u8_gamma : 2.2f;
                    for (i32 x = 0; x < iw; ++x) {
                        f32 fv = (f32)srow[(usize)x * (usize)inc + (usize)sc] * (1.0f / 255.0f);
                        if (u8_enc == CIMG_ENC_SRGB) {
                            fv = (fv <= 0.04045f)
                                ? (fv * (1.0f / 12.92f))
                                : c_powf((fv + 0.055f) * (1.0f / 1.055f), 2.4f);
                        } else if (u8_enc == CIMG_ENC_GAMMA) {
                            fv = (fv > 0.0f) ? c_powf(fv, u8_gam) : 0.0f;
                        }
                        if (ctx->write_half) {
                            u16 hv = f32_to_half(fv);
                            __builtin_memcpy(raw_blk + rpos, &hv, 2);
                            rpos += 2;
                        } else {
                            wr_f32(raw_blk + rpos, fv);
                            rpos += 4;
                        }
                    }
                }
            }
        }

        exr_deinterleave_and_predict(raw_blk, tmp_blk, raw_sz);
        usize zlen = 0;
        u8 *zbuf = c_zlib_compress(tmp_blk, raw_sz, &zlen, 6);
        if (zbuf && zlen < raw_sz) {
            ctx->chunk_bufs[ci] = zbuf;
            ctx->chunk_lens[ci] = zlen;
        } else {
            sys_free(zbuf);
            u8 *copy = (u8 *)sys_alloc(raw_sz);
            if (!copy) {
                __atomic_store_n(&ctx->failed, true, __ATOMIC_RELEASE);
                break;
            }
            memcpy(copy, raw_blk, raw_sz);
            ctx->chunk_bufs[ci] = copy;
            ctx->chunk_lens[ci] = raw_sz;
        }
    }
}

bool c_exr_write(const char *path, const CImage *img, bool write_half) {
    return c_exr_write_chromaticities(path, img, write_half, nullptr);
}

bool c_exr_write_chromaticities(const char *path, const CImage *img, bool write_half,
                                const f32 xy[8]) {
    if (!path || !img || img->width <= 0 || img->height <= 0 || img->n_channels <= 0)
        return false;
    if (!img->pixels_f32 && !img->pixels_u8)
        return false;

    i32 w = img->width, h = img->height, nc = img->n_channels;
    if (nc > 4)
        return false;

    // Alphabetical channel names & source channel index mapping
    const char *ch_names[4];
    i32 ch_src[4];
    if (nc == 1) {
        ch_names[0] = "Y"; ch_src[0] = 0;
    } else if (nc == 2) {
        ch_names[0] = "A"; ch_src[0] = 1;
        ch_names[1] = "Y"; ch_src[1] = 0;
    } else if (nc == 3) {
        ch_names[0] = "B"; ch_src[0] = 2;
        ch_names[1] = "G"; ch_src[1] = 1;
        ch_names[2] = "R"; ch_src[2] = 0;
    } else {
        ch_names[0] = "A"; ch_src[0] = 3;
        ch_names[1] = "B"; ch_src[1] = 2;
        ch_names[2] = "G"; ch_src[2] = 1;
        ch_names[3] = "R"; ch_src[3] = 0;
    }

    i32 pt = write_half ? EXR_PT_HALF : EXR_PT_FLOAT;
    usize bps = write_half ? 2 : 4;

    ExrOutBuf ob = {};
    if (!eb_reserve(&ob, 4096))
        return false;

    // Magic + Version 2 (scanline)
    eb_push_u32(&ob, 0x01312F76u);
    eb_push_u32(&ob, 2u);

    // channels (chlist)
    ExrOutBuf chlist = {};
    for (i32 c = 0; c < nc; ++c) {
        eb_push(&chlist, ch_names[c], strlen(ch_names[c]) + 1);
        eb_push_i32(&chlist, pt);
        u8 plin_pad[4] = { 0, 0, 0, 0 };
        eb_push(&chlist, plin_pad, 4);
        eb_push_i32(&chlist, 1); // xSampling
        eb_push_i32(&chlist, 1); // ySampling
    }
    eb_push_u8(&chlist, 0);
    if (chlist.oom) ob.oom = true;
    else eb_push_attr(&ob, "channels", "chlist", chlist.data, (u32)chlist.len);
    sys_free(chlist.data);

    // compression = ZIP (3)
    u8 comp_val = EXR_COMP_ZIP;
    eb_push_attr(&ob, "compression", "compression", &comp_val, 1);

    // dataWindow & displayWindow
    i32 dw[4] = { 0, 0, w - 1, h - 1 };
    if (img->data_x1 > img->data_x0 && img->data_y1 > img->data_y0 &&
        (img->data_x1 - img->data_x0) == w && (img->data_y1 - img->data_y0) == h) {
        dw[0] = img->data_x0; dw[1] = img->data_y0;
        dw[2] = img->data_x1 - 1; dw[3] = img->data_y1 - 1;
    }
    i32 disp[4] = { 0, 0, w - 1, h - 1 };
    if (img->full_w > 0 && img->full_h > 0) {
        disp[2] = img->full_w - 1;
        disp[3] = img->full_h - 1;
    }
    eb_push_attr(&ob, "dataWindow", "box2i", dw, 16);
    eb_push_attr(&ob, "displayWindow", "box2i", disp, 16);

    u8 line_order = 0; // INCREASING_Y
    eb_push_attr(&ob, "lineOrder", "lineOrder", &line_order, 1);

    f32 aspect = 1.0f;
    eb_push_attr(&ob, "pixelAspectRatio", "float", &aspect, 4);

    f32 swc[2] = { 0.0f, 0.0f };
    eb_push_attr(&ob, "screenWindowCenter", "v2f", swc, 8);

    f32 sww = 1.0f;
    eb_push_attr(&ob, "screenWindowWidth", "float", &sww, 4);

    if (xy || img->colorspace != CIMG_CS_SRGB) {
        f32 chr[8];
        if (!xy) exr_get_cs_chromaticities(img->colorspace, chr);
        eb_push_attr(&ob, "chromaticities", "chromaticities", xy ? xy : chr, 32);
    }
    if (img->render_time_sec > 0.0f)
        eb_push_attr(&ob, "renderTimeSeconds", "float", &img->render_time_sec, 4);
    if (img->spp > 0)
        eb_push_attr(&ob, "samplesPerPixel", "int", &img->spp, 4);

    // End of header
    eb_push_u8(&ob, 0);

    // Reserve chunk offset table
    constexpr i32 LPB = 16;
    i32 n_chunks = (h + LPB - 1) / LPB;
    usize tbl_off = ob.len;
    if (!eb_reserve(&ob, (usize)n_chunks * 8)) {
        sys_free(ob.data);
        return false;
    }
    memset(ob.data + tbl_off, 0, (usize)n_chunks * 8);
    ob.len += (usize)n_chunks * 8;

    u8 **chunk_bufs = (u8 **)sys_alloc_zero((usize)n_chunks * sizeof(u8 *));
    usize *chunk_lens = (usize *)sys_alloc_zero((usize)n_chunks * sizeof(usize));
    bool use_par = (sys_parallel_nthreads() > 1 && n_chunks > 1);
    i32 n_slots = use_par ? sys_parallel_nthreads() : 1;
    if (n_slots < 1) n_slots = 1;
    ExrWriteScratch *scratches = (ExrWriteScratch *)sys_alloc_zero((usize)n_slots * sizeof(ExrWriteScratch));
    if (!chunk_bufs || !chunk_lens || !scratches) {
        sys_free(chunk_bufs); sys_free(chunk_lens); sys_free(scratches); sys_free(ob.data);
        return false;
    }

    ExrSimpleWriteCtx wctx = {};
    wctx.img = img;
    wctx.w = w; wctx.h = h; wctx.nc = nc; wctx.lpb = LPB;
    wctx.bps = bps; wctx.write_half = write_half;
    for (i32 i = 0; i < 4; ++i) wctx.ch_src[i] = ch_src[i];
    wctx.chunk_bufs = chunk_bufs;
    wctx.chunk_lens = chunk_lens;
    wctx.scratches = scratches;
    wctx.n_scratches = n_slots;

    if (use_par)
        sys_parallel_for(0, n_chunks, 1, exr_simple_write_chunk_range, &wctx);
    else
        exr_simple_write_chunk_range(0, n_chunks, 0, &wctx);

    for (i32 i = 0; i < n_slots; ++i) {
        sys_free(scratches[i].raw_blk);
        sys_free(scratches[i].tmp_blk);
    }
    sys_free(scratches);

    bool ok = !wctx.failed;
    if (ok) {
        for (i32 ci = 0; ci < n_chunks; ++ci) {
            i32 y0 = ci * LPB;
            u64 chunk_off = (u64)ob.len;
            wr_u64(ob.data + tbl_off + (usize)ci * 8, chunk_off);
            eb_push_i32(&ob, dw[1] + y0);
            eb_push_i32(&ob, (i32)chunk_lens[ci]);
            eb_push(&ob, chunk_bufs[ci], chunk_lens[ci]);
        }
    }
    for (i32 ci = 0; ci < n_chunks; ++ci)
        sys_free(chunk_bufs[ci]);
    sys_free(chunk_bufs);
    sys_free(chunk_lens);

    if (ok && !ob.oom)
        ok = sys_write_entire_file(path, ob.data, ob.len);
    else
        ok = false;
    sys_free(ob.data);
    return ok;
}

// ============================================================================
// Full-Metadata Zero-CRT OpenEXR API (cpp_exr.h)
// ============================================================================

static void exr_set_err(char *buf, usize cap, const char *msg) {
    if (!buf || cap == 0 || !msg) return;
    usize n = strlen(msg);
    if (n >= cap) n = cap - 1;
    memcpy(buf, msg, n);
    buf[n] = '\0';
}

static void exr_free_header_extras(ExrHeader *hdr) {
    if (!hdr) return;
    for (i32 i = 0; i < hdr->n_strings; ++i) {
        sys_free(hdr->strings[i].name);
        sys_free(hdr->strings[i].value);
    }
    sys_free(hdr->strings);
    hdr->strings = nullptr;
    hdr->n_strings = 0;
    for (i32 i = 0; i < hdr->n_string_vectors; ++i) {
        sys_free(hdr->string_vectors[i].name);
        for (i32 j = 0; j < hdr->string_vectors[i].count; ++j)
            sys_free(hdr->string_vectors[i].values[j]);
        sys_free(hdr->string_vectors[i].values);
    }
    sys_free(hdr->string_vectors);
    hdr->string_vectors = nullptr;
    hdr->n_string_vectors = 0;
}

void cpp_exr_image_free(CppExrImage *img) {
    if (!img) return;
    if (img->channel_names) {
        for (i32 i = 0; i < img->n_channels; ++i)
            sys_free(img->channel_names[i]);
        sys_free(img->channel_names);
    }
    sys_free(img->pixels_half);
    sys_free(img->pixels_float);
    for (i32 i = 0; i < img->n_strings; ++i) {
        sys_free(img->strings[i].name);
        sys_free(img->strings[i].value);
    }
    sys_free(img->strings);
    for (i32 i = 0; i < img->n_string_vectors; ++i) {
        sys_free(img->string_vectors[i].name);
        for (i32 j = 0; j < img->string_vectors[i].count; ++j)
            sys_free(img->string_vectors[i].values[j]);
        sys_free(img->string_vectors[i].values);
    }
    sys_free(img->string_vectors);
    memset(img, 0, sizeof(*img));
}

bool cpp_exr_read_full(const char *path, CppExrImage *out, char *err_buf, usize err_cap) {
    if (!out) { exr_set_err(err_buf, err_cap, "null output"); return false; }
    memset(out, 0, sizeof(*out));
    if (err_buf && err_cap > 0) err_buf[0] = '\0';
    if (!path) { exr_set_err(err_buf, err_cap, "null path"); return false; }

    usize len = 0;
    u8 *data = sys_read_entire_file(path, &len);
    if (!data) { exr_set_err(err_buf, err_cap, "cannot read file"); return false; }
    if (len < 16 || rd_u32(data) != 0x01312F76u) {
        sys_free(data);
        exr_set_err(err_buf, err_cap, "not a valid OpenEXR file");
        return false;
    }
    u32 ver_flags = rd_u32(data + 4);
    if ((ver_flags & 0xFFu) != 2u || (ver_flags & 0x800u) != 0) {
        sys_free(data);
        exr_set_err(err_buf, err_cap, "unsupported OpenEXR version or deep data");
        return false;
    }

    ExrHeader *hdr = (ExrHeader *)sys_alloc_zero(sizeof(ExrHeader));
    ExrDecodeCtx *ctx = (ExrDecodeCtx *)sys_alloc_zero(sizeof(ExrDecodeCtx));
    if (!hdr || !ctx) {
        sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }
    hdr->is_tiled     = (ver_flags & 0x200u) != 0;
    hdr->is_multipart = (ver_flags & 0x1000u) != 0;
    hdr->collect_extra = true;

    usize pos = 8;
    bool ok = exr_parse_one_header(data, len, &pos, hdr, true);
    if (ok && hdr->is_multipart) {
        hdr->collect_extra = false;
        for (;;) {
            if (pos >= len) { ok = false; break; }
            if (data[pos] == 0) { ++pos; break; }
            if (!exr_parse_one_header(data, len, &pos, hdr, false)) { ok = false; break; }
        }
    }
    if (!ok || !hdr->has_dw || !hdr->has_compression || hdr->n_channels <= 0 ||
        hdr->dw_max_x < hdr->dw_min_x || hdr->dw_max_y < hdr->dw_min_y) {
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "invalid OpenEXR header");
        return false;
    }

    i32 pt = hdr->channels[0].pixel_type;
    if (pt != EXR_PT_HALF && pt != EXR_PT_FLOAT) {
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "unsupported EXR channel pixel type (UINT)");
        return false;
    }
    for (i32 c = 1; c < hdr->n_channels; ++c) {
        if (hdr->channels[c].pixel_type != pt) {
            exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
            exr_set_err(err_buf, err_cap, "ReadEXR() doesn't currently support images with multiple channel types.");
            return false;
        }
    }

    i64 w64 = (i64)hdr->dw_max_x - (i64)hdr->dw_min_x + 1;
    i64 h64 = (i64)hdr->dw_max_y - (i64)hdr->dw_min_y + 1;
    if (w64 <= 0 || h64 <= 0 || w64 > (1 << 20) || h64 > (1 << 20) || (u64)w64 * (u64)h64 > (1ull << 28)) {
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "invalid EXR dimensions");
        return false;
    }
    i32 width = (i32)w64, height = (i32)h64;
    i32 lpb = exr_lines_per_block(hdr->compression);
    if (lpb <= 0) {
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "unsupported EXR compression");
        return false;
    }

    i32 n_chunks = hdr->is_tiled
        ? (hdr->has_chunk_count ? hdr->chunk_count : exr_calc_tile_chunks(hdr, width, height))
        : (hdr->has_chunk_count ? hdr->chunk_count : (height + lpb - 1) / lpb);
    if (n_chunks <= 0 || (u64)n_chunks * 8ull > len - pos) {
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "invalid EXR chunk offset table");
        return false;
    }

    u64 *offsets = (u64 *)sys_alloc((usize)n_chunks * sizeof(u64));
    if (!offsets) {
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }
    for (i32 i = 0; i < n_chunks; ++i)
        offsets[i] = rd_u64(data + pos + (usize)i * 8);

    bool any_subsampled = false;
    for (i32 c = 0; c < hdr->n_channels; ++c) {
        if (hdr->channels[c].x_sampling != 1 || hdr->channels[c].y_sampling != 1)
            any_subsampled = true;
    }

    ctx->data = data;
    ctx->len = len;
    ctx->hdr = hdr;
    ctx->offsets = offsets;
    ctx->width = width;
    ctx->height = height;
    ctx->lines_per_block = lpb;
    ctx->keep_half_raw = (pt == EXR_PT_HALF && !any_subsampled);
    atomic_init(&ctx->had_error, 0);

    bool alloc_ok = true;
    for (i32 c = 0; c < hdr->n_channels; ++c) {
        ctx->ch_sw[c] = exr_num_samples(hdr->channels[c].x_sampling, hdr->dw_min_x, hdr->dw_max_x);
        ctx->ch_sh[c] = exr_num_samples(hdr->channels[c].y_sampling, hdr->dw_min_y, hdr->dw_max_y);
        usize cnt = (usize)ctx->ch_sw[c] * (usize)ctx->ch_sh[c];
        if (ctx->keep_half_raw) {
            ctx->ch_planes_half[c] = (u16 *)sys_alloc_zero((cnt ? cnt : 1) * sizeof(u16));
            if (!ctx->ch_planes_half[c]) { alloc_ok = false; break; }
        } else {
            ctx->ch_planes[c] = (f32 *)sys_alloc_zero((cnt ? cnt : 1) * sizeof(f32));
            if (!ctx->ch_planes[c]) { alloc_ok = false; break; }
        }
    }

    if (!alloc_ok) {
        for (i32 c = 0; c < hdr->n_channels; ++c) {
            sys_free(ctx->ch_planes[c]);
            sys_free(ctx->ch_planes_half[c]);
        }
        sys_free(offsets); exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }

    bool use_par = (sys_parallel_nthreads() > 1 && n_chunks >= 8);
    i32 n_slots = use_par ? sys_parallel_nthreads() : 1;
    if (n_slots < 1) n_slots = 1;
    ExrDecodeScratch *scratches = (ExrDecodeScratch *)sys_alloc_zero((usize)n_slots * sizeof(ExrDecodeScratch));
    if (!scratches) {
        for (i32 c = 0; c < hdr->n_channels; ++c) {
            sys_free(ctx->ch_planes[c]);
            sys_free(ctx->ch_planes_half[c]);
        }
        sys_free(offsets); exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx); sys_free(data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }
    ctx->scratches = scratches;
    ctx->n_scratches = n_slots;

    if (use_par)
        sys_parallel_for(0, n_chunks, 1, exr_decode_chunk_range, ctx);
    else
        exr_decode_chunk_range(0, n_chunks, 0, ctx);

    for (i32 i = 0; i < n_slots; ++i)
        sys_free(scratches[i].block_buf);
    sys_free(scratches);
    sys_free(offsets);
    sys_free(data);

    if (atomic_load_explicit(&ctx->had_error, memory_order_acquire) != 0) {
        for (i32 c = 0; c < hdr->n_channels; ++c) {
            sys_free(ctx->ch_planes[c]);
            sys_free(ctx->ch_planes_half[c]);
        }
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
        exr_set_err(err_buf, err_cap, "error decompressing OpenEXR pixel data");
        return false;
    }

    i32 nc = hdr->n_channels;
    usize npix = (usize)width * (usize)height;
    char **names = (char **)sys_alloc_zero((usize)nc * sizeof(char *));
    if (!names) {
        for (i32 c = 0; c < nc; ++c) { sys_free(ctx->ch_planes[c]); sys_free(ctx->ch_planes_half[c]); }
        exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }
    for (i32 c = 0; c < nc; ++c) {
        usize nl = strlen(hdr->channels[c].name);
        names[c] = (char *)sys_alloc(nl + 1);
        if (!names[c]) {
            for (i32 j = 0; j < c; ++j) sys_free(names[j]);
            sys_free(names);
            for (i32 j = 0; j < nc; ++j) { sys_free(ctx->ch_planes[j]); sys_free(ctx->ch_planes_half[j]); }
            exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
            exr_set_err(err_buf, err_cap, "out of memory");
            return false;
        }
        memcpy(names[c], hdr->channels[c].name, nl + 1);
    }

    if (pt == EXR_PT_HALF) {
        u16 *pixels = (u16 *)sys_alloc(npix * (usize)nc * sizeof(u16));
        if (!pixels) {
            for (i32 c = 0; c < nc; ++c) { sys_free(names[c]); sys_free(ctx->ch_planes[c]); sys_free(ctx->ch_planes_half[c]); }
            sys_free(names); exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
            exr_set_err(err_buf, err_cap, "out of memory");
            return false;
        }
        if (ctx->keep_half_raw) {
            for (usize i = 0; i < npix; ++i) {
                u16 *dp = pixels + i * (usize)nc;
                for (i32 c = 0; c < nc; ++c)
                    dp[c] = ctx->ch_planes_half[c][i];
            }
        } else {
            f32 **full_ch = (f32 **)sys_alloc_zero((usize)nc * sizeof(f32 *));
            bool alloc_ok = (full_ch != nullptr);
            for (i32 c = 0; alloc_ok && c < nc; ++c) {
                if (hdr->channels[c].x_sampling == 1 && hdr->channels[c].y_sampling == 1)
                    full_ch[c] = ctx->ch_planes[c];
                else {
                    full_ch[c] = (f32 *)sys_alloc(npix * sizeof(f32));
                    if (!full_ch[c]) { alloc_ok = false; break; }
                    exr_upsample_chroma_plane(ctx->ch_planes[c], ctx->ch_sw[c], ctx->ch_sh[c],
                                              width, height, hdr->channels[c].x_sampling,
                                              hdr->channels[c].y_sampling,
                                              hdr->dw_min_x, hdr->dw_min_y, full_ch[c]);
                }
            }
            if (!alloc_ok) {
                if (full_ch) {
                    for (i32 c = 0; c < nc; ++c)
                        if (full_ch[c] && full_ch[c] != ctx->ch_planes[c]) sys_free(full_ch[c]);
                    sys_free(full_ch);
                }
                sys_free(pixels);
                for (i32 c = 0; c < nc; ++c) { sys_free(names[c]); sys_free(ctx->ch_planes[c]); sys_free(ctx->ch_planes_half[c]); }
                sys_free(names); exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
                exr_set_err(err_buf, err_cap, "out of memory");
                return false;
            }
            for (usize i = 0; i < npix; ++i) {
                u16 *dp = pixels + i * (usize)nc;
                for (i32 c = 0; c < nc; ++c)
                    dp[c] = f32_to_half(full_ch[c][i]);
            }
            for (i32 c = 0; c < nc; ++c)
                if (full_ch[c] != ctx->ch_planes[c]) sys_free(full_ch[c]);
            sys_free(full_ch);
        }
        out->pixels_half = pixels;
    } else {
        f32 *pixels = (f32 *)sys_alloc(npix * (usize)nc * sizeof(f32));
        if (!pixels) {
            for (i32 c = 0; c < nc; ++c) { sys_free(names[c]); sys_free(ctx->ch_planes[c]); }
            sys_free(names); exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
            exr_set_err(err_buf, err_cap, "out of memory");
            return false;
        }
        f32 **full_ch = (f32 **)sys_alloc_zero((usize)nc * sizeof(f32 *));
        bool alloc_ok = (full_ch != nullptr);
        for (i32 c = 0; alloc_ok && c < nc; ++c) {
            if (hdr->channels[c].x_sampling == 1 && hdr->channels[c].y_sampling == 1)
                full_ch[c] = ctx->ch_planes[c];
            else {
                full_ch[c] = (f32 *)sys_alloc(npix * sizeof(f32));
                if (!full_ch[c]) { alloc_ok = false; break; }
                exr_upsample_chroma_plane(ctx->ch_planes[c], ctx->ch_sw[c], ctx->ch_sh[c],
                                          width, height, hdr->channels[c].x_sampling,
                                          hdr->channels[c].y_sampling,
                                          hdr->dw_min_x, hdr->dw_min_y, full_ch[c]);
            }
        }
        if (!alloc_ok) {
            if (full_ch) {
                for (i32 c = 0; c < nc; ++c)
                    if (full_ch[c] && full_ch[c] != ctx->ch_planes[c]) sys_free(full_ch[c]);
                sys_free(full_ch);
            }
            sys_free(pixels);
            for (i32 c = 0; c < nc; ++c) { sys_free(names[c]); sys_free(ctx->ch_planes[c]); }
            sys_free(names); exr_free_header_extras(hdr); sys_free(hdr); sys_free(ctx);
            exr_set_err(err_buf, err_cap, "out of memory");
            return false;
        }
        for (usize i = 0; i < npix; ++i) {
            f32 *dp = pixels + i * (usize)nc;
            for (i32 c = 0; c < nc; ++c)
                dp[c] = full_ch[c][i];
        }
        for (i32 c = 0; c < nc; ++c)
            if (full_ch[c] != ctx->ch_planes[c]) sys_free(full_ch[c]);
        sys_free(full_ch);
        out->pixels_float = pixels;
    }

    for (i32 c = 0; c < nc; ++c) {
        sys_free(ctx->ch_planes[c]);
        sys_free(ctx->ch_planes_half[c]);
    }

    out->width = width;
    out->height = height;
    out->n_channels = nc;
    out->pixel_type = pt;
    out->channel_names = names;
    out->dw_min_x = hdr->dw_min_x;
    out->dw_min_y = hdr->dw_min_y;
    out->dw_max_x = hdr->dw_max_x;
    out->dw_max_y = hdr->dw_max_y;
    if (hdr->has_disp) {
        out->disp_min_x = hdr->disp_min_x;
        out->disp_min_y = hdr->disp_min_y;
        out->disp_max_x = hdr->disp_max_x;
        out->disp_max_y = hdr->disp_max_y;
    } else {
        out->disp_min_x = hdr->dw_min_x;
        out->disp_min_y = hdr->dw_min_y;
        out->disp_max_x = hdr->dw_max_x;
        out->disp_max_y = hdr->dw_max_y;
    }
    out->has_render_time = hdr->has_render_time;
    out->render_time_sec = hdr->render_time_sec;
    out->has_spp = hdr->has_spp;
    out->spp = hdr->spp;
    out->has_mse = hdr->has_mse;
    out->mse = hdr->mse;
    out->has_world_to_camera = hdr->has_world_to_camera;
    memcpy(out->world_to_camera, hdr->world_to_camera, sizeof(out->world_to_camera));
    out->has_world_to_ndc = hdr->has_world_to_ndc;
    memcpy(out->world_to_ndc, hdr->world_to_ndc, sizeof(out->world_to_ndc));
    out->has_chromaticities = hdr->has_chromaticities;
    memcpy(out->chroma, hdr->chroma, sizeof(out->chroma));
    out->strings = hdr->strings;
    out->n_strings = hdr->n_strings;
    out->string_vectors = hdr->string_vectors;
    out->n_string_vectors = hdr->n_string_vectors;
    hdr->strings = nullptr;
    hdr->n_strings = 0;
    hdr->string_vectors = nullptr;
    hdr->n_string_vectors = 0;

    sys_free(hdr);
    sys_free(ctx);
    return true;
}

typedef struct {
    const CppExrWriteSpec *spec;
    const i32 *order;
    i32 w, h, nc, lpb;
    usize bps;
    u8 **chunk_bufs;
    usize *chunk_lens;
    ExrWriteScratch *scratches;
    i32 n_scratches;
    bool failed;
} ExrFullWriteCtx;

static void exr_full_write_chunk_range(i64 begin, i64 end, i32 tid, void *raw) {
    ExrFullWriteCtx *ctx = (ExrFullWriteCtx *)raw;
    usize max_raw = (usize)ctx->lpb * (usize)ctx->w * (usize)ctx->nc * ctx->bps;
    i32 slot = (tid >= 0 && tid < ctx->n_scratches) ? tid : 0;
    ExrWriteScratch *sc = &ctx->scratches[slot];
    if (!sc->raw_blk) sc->raw_blk = (u8 *)sys_alloc(max_raw);
    if (!sc->tmp_blk) sc->tmp_blk = (u8 *)sys_alloc(max_raw);
    if (!sc->raw_blk || !sc->tmp_blk) {
        __atomic_store_n(&ctx->failed, true, __ATOMIC_RELEASE);
        return;
    }
    u8 *raw_blk = sc->raw_blk;
    u8 *tmp_blk = sc->tmp_blk;
    const CppExrWriteSpec *sp = ctx->spec;
    i32 iw = ctx->w, ih = ctx->h, inc = ctx->nc;
    for (i32 ci = (i32)begin; ci < (i32)end; ++ci) {
        if (__atomic_load_n(&ctx->failed, __ATOMIC_RELAXED))
            break;
        i32 y0 = ci * ctx->lpb;
        i32 bh = (y0 + ctx->lpb <= ih) ? ctx->lpb : (ih - y0);
        usize raw_sz = (usize)bh * (usize)iw * (usize)inc * ctx->bps;

        usize rpos = 0;
        for (i32 ly = 0; ly < bh; ++ly) {
            i32 y = y0 + ly;
            for (i32 c = 0; c < inc; ++c) {
                i32 sc = ctx->order[c];
                if (sp->is_half) {
                    const u16 *srow = sp->pixels_half + (usize)y * (usize)iw * (usize)inc;
                    for (i32 x = 0; x < iw; ++x) {
                        u16 hv = srow[(usize)x * (usize)inc + (usize)sc];
                        __builtin_memcpy(raw_blk + rpos, &hv, 2);
                        rpos += 2;
                    }
                } else {
                    const f32 *srow = sp->pixels_float + (usize)y * (usize)iw * (usize)inc;
                    for (i32 x = 0; x < iw; ++x) {
                        f32 fv = srow[(usize)x * (usize)inc + (usize)sc];
                        wr_f32(raw_blk + rpos, fv);
                        rpos += 4;
                    }
                }
            }
        }

        exr_deinterleave_and_predict(raw_blk, tmp_blk, raw_sz);
        usize zlen = 0;
        u8 *zbuf = c_zlib_compress(tmp_blk, raw_sz, &zlen, 6);
        if (zbuf && zlen < raw_sz) {
            ctx->chunk_bufs[ci] = zbuf;
            ctx->chunk_lens[ci] = zlen;
        } else {
            sys_free(zbuf);
            u8 *copy = (u8 *)sys_alloc(raw_sz);
            if (!copy) {
                __atomic_store_n(&ctx->failed, true, __ATOMIC_RELEASE);
                break;
            }
            memcpy(copy, raw_blk, raw_sz);
            ctx->chunk_bufs[ci] = copy;
            ctx->chunk_lens[ci] = raw_sz;
        }
    }
}

bool cpp_exr_write_full(const char *path, const CppExrWriteSpec *spec, char *err_buf, usize err_cap) {
    if (err_buf && err_cap > 0) err_buf[0] = '\0';
    if (!path || !spec || spec->width <= 0 || spec->height <= 0 || spec->n_channels <= 0) {
        exr_set_err(err_buf, err_cap, "invalid EXR write parameters");
        return false;
    }
    if (spec->is_half ? !spec->pixels_half : !spec->pixels_float) {
        exr_set_err(err_buf, err_cap, "null EXR pixel buffer");
        return false;
    }

    i32 w = spec->width, h = spec->height, nc = spec->n_channels;
    // Sort channel indices alphabetically by strcmp (OpenEXR specification requirement).
    i32 *order = (i32 *)sys_alloc((usize)nc * sizeof(i32));
    if (!order) { exr_set_err(err_buf, err_cap, "out of memory"); return false; }
    for (i32 i = 0; i < nc; ++i) order[i] = i;
    for (i32 i = 1; i < nc; ++i) {
        i32 key = order[i];
        i32 j = i - 1;
        while (j >= 0 && strcmp(spec->channel_names[order[j]], spec->channel_names[key]) > 0) {
            order[j + 1] = order[j];
            --j;
        }
        order[j + 1] = key;
    }

    i32 pt = spec->is_half ? EXR_PT_HALF : EXR_PT_FLOAT;
    usize bps = spec->is_half ? 2 : 4;

    ExrOutBuf ob = {};
    if (!eb_reserve(&ob, 4096)) {
        sys_free(order);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }

    eb_push_u32(&ob, 0x01312F76u);
    eb_push_u32(&ob, 2u);

    ExrOutBuf chlist = {};
    for (i32 c = 0; c < nc; ++c) {
        const char *cname = spec->channel_names[order[c]];
        eb_push(&chlist, cname, strlen(cname) + 1);
        eb_push_i32(&chlist, pt);
        u8 plin_pad[4] = { 0, 0, 0, 0 };
        eb_push(&chlist, plin_pad, 4);
        eb_push_i32(&chlist, 1);
        eb_push_i32(&chlist, 1);
    }
    eb_push_u8(&chlist, 0);
    if (chlist.oom) ob.oom = true;
    else eb_push_attr(&ob, "channels", "chlist", chlist.data, (u32)chlist.len);
    sys_free(chlist.data);

    u8 comp_val = EXR_COMP_ZIP;
    eb_push_attr(&ob, "compression", "compression", &comp_val, 1);
    eb_push_attr(&ob, "dataWindow", "box2i", spec->dw, 16);
    eb_push_attr(&ob, "displayWindow", "box2i", spec->disp, 16);

    u8 line_order = 0;
    eb_push_attr(&ob, "lineOrder", "lineOrder", &line_order, 1);
    f32 aspect = 1.0f;
    eb_push_attr(&ob, "pixelAspectRatio", "float", &aspect, 4);
    f32 swc[2] = { 0.0f, 0.0f };
    eb_push_attr(&ob, "screenWindowCenter", "v2f", swc, 8);
    f32 sww = 1.0f;
    eb_push_attr(&ob, "screenWindowWidth", "float", &sww, 4);

    if (spec->has_chromaticities)
        eb_push_attr(&ob, "chromaticities", "chromaticities", spec->chroma, 32);
    if (spec->has_render_time)
        eb_push_attr(&ob, "renderTimeSeconds", "float", &spec->render_time_sec, 4);
    if (spec->has_spp)
        eb_push_attr(&ob, "samplesPerPixel", "int", &spec->spp, 4);
    if (spec->has_mse)
        eb_push_attr(&ob, "MSE", "float", &spec->mse, 4);
    if (spec->has_world_to_camera)
        eb_push_attr(&ob, "worldToCamera", "m44f", spec->world_to_camera, 64);
    if (spec->has_world_to_ndc)
        eb_push_attr(&ob, "worldToNDC", "m44f", spec->world_to_ndc, 64);

    for (i32 i = 0; i < spec->n_strings; ++i) {
        const char *val = spec->strings[i].value ? spec->strings[i].value : "";
        eb_push_attr(&ob, spec->strings[i].name, "string", val, (u32)strlen(val));
    }
    for (i32 i = 0; i < spec->n_string_vectors; ++i) {
        ExrOutBuf sv = {};
        for (i32 j = 0; j < spec->string_vectors[i].count; ++j) {
            const char *s = spec->string_vectors[i].values[j] ? spec->string_vectors[i].values[j] : "";
            u32 slen = (u32)strlen(s);
            eb_push_u32(&sv, slen);
            if (slen > 0) eb_push(&sv, s, slen);
        }
        if (sv.oom) ob.oom = true;
        else eb_push_attr(&ob, spec->string_vectors[i].name, "stringvector", sv.data, (u32)sv.len);
        sys_free(sv.data);
    }

    eb_push_u8(&ob, 0);

    constexpr i32 LPB = 16;
    i32 n_chunks = (h + LPB - 1) / LPB;
    usize tbl_off = ob.len;
    if (!eb_reserve(&ob, (usize)n_chunks * 8)) {
        sys_free(order); sys_free(ob.data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }
    memset(ob.data + tbl_off, 0, (usize)n_chunks * 8);
    ob.len += (usize)n_chunks * 8;

    u8 **chunk_bufs = (u8 **)sys_alloc_zero((usize)n_chunks * sizeof(u8 *));
    usize *chunk_lens = (usize *)sys_alloc_zero((usize)n_chunks * sizeof(usize));
    bool use_par = (sys_parallel_nthreads() > 1 && n_chunks > 1);
    i32 n_slots = use_par ? sys_parallel_nthreads() : 1;
    if (n_slots < 1) n_slots = 1;
    ExrWriteScratch *scratches = (ExrWriteScratch *)sys_alloc_zero((usize)n_slots * sizeof(ExrWriteScratch));
    if (!chunk_bufs || !chunk_lens || !scratches) {
        sys_free(chunk_bufs); sys_free(chunk_lens); sys_free(scratches); sys_free(order); sys_free(ob.data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }

    ExrFullWriteCtx wctx = {};
    wctx.spec = spec;
    wctx.order = order;
    wctx.w = w; wctx.h = h; wctx.nc = nc; wctx.lpb = LPB;
    wctx.bps = bps;
    wctx.chunk_bufs = chunk_bufs;
    wctx.chunk_lens = chunk_lens;
    wctx.scratches = scratches;
    wctx.n_scratches = n_slots;

    if (use_par)
        sys_parallel_for(0, n_chunks, 1, exr_full_write_chunk_range, &wctx);
    else
        exr_full_write_chunk_range(0, n_chunks, 0, &wctx);

    for (i32 i = 0; i < n_slots; ++i) {
        sys_free(scratches[i].raw_blk);
        sys_free(scratches[i].tmp_blk);
    }
    sys_free(scratches);

    bool ok = !wctx.failed;
    if (ok) {
        for (i32 ci = 0; ci < n_chunks; ++ci) {
            i32 y0 = ci * LPB;
            u64 chunk_off = (u64)ob.len;
            wr_u64(ob.data + tbl_off + (usize)ci * 8, chunk_off);
            eb_push_i32(&ob, spec->dw[1] + y0);
            eb_push_i32(&ob, (i32)chunk_lens[ci]);
            eb_push(&ob, chunk_bufs[ci], chunk_lens[ci]);
        }
    }
    for (i32 ci = 0; ci < n_chunks; ++ci)
        sys_free(chunk_bufs[ci]);
    sys_free(chunk_bufs);
    sys_free(chunk_lens);
    sys_free(order);

    if (!ok || ob.oom) {
        sys_free(ob.data);
        exr_set_err(err_buf, err_cap, "out of memory");
        return false;
    }
    ok = sys_write_entire_file(path, ob.data, ob.len);
    sys_free(ob.data);
    if (!ok)
        exr_set_err(err_buf, err_cap, "failed writing OpenEXR file");
    return ok;
}
