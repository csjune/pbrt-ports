// c/src/codec/img_pfm.c — Zero-libc PFM, QOI, TGA, HDR codecs + unified c_image_read/write/free.

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"

// Exact 256-entry U8 sRGB -> linear float LUT (IEC 61966-2-1).
static const f32 g_srgb_lut[256] = {
    0.0f,           0x1.3e4568p-12f, 0x1.3e4568p-11f, 0x1.dd681cp-11f,
    0x1.3e4568p-10f, 0x1.8dd6c2p-10f, 0x1.dd681cp-10f, 0x1.167cbap-9f,
    0x1.3e4568p-9f,  0x1.660e16p-9f,  0x1.8dd6c2p-9f,  0x1.b6a314p-9f,
    0x1.e1e314p-9f,  0x1.07c386p-8f,  0x1.1fcc26p-8f,  0x1.390ff6p-8f,
    0x1.53936ap-8f,  0x1.6f5adap-8f,  0x1.8c6a8ep-8f,  0x1.aac6bap-8f,
    0x1.ca737ap-8f,  0x1.eb74d6p-8f,  0x1.06e76ap-7f,  0x1.18c2a4p-7f,
    0x1.2b4e06p-7f,  0x1.3e8b78p-7f,  0x1.527cdp-7f,   0x1.6723e8p-7f,
    0x1.7c828cp-7f,  0x1.929a8p-7f,   0x1.a96d8ep-7f,  0x1.c0fd62p-7f,
    0x1.d94bb8p-7f,  0x1.f25a3ep-7f,  0x1.06154ep-6f,  0x1.135f3ap-6f,
    0x1.210bb2p-6f,  0x1.2f1b8ap-6f,  0x1.3d8f8p-6f,   0x1.4c6862p-6f,
    0x1.5ba6f6p-6f,  0x1.6b4bfep-6f,  0x1.7b583cp-6f,  0x1.8bcc6ep-6f,
    0x1.9ca956p-6f,  0x1.adefa6p-6f,  0x1.bfa01cp-6f,  0x1.d1bb6ep-6f,
    0x1.e44252p-6f,  0x1.f7357ep-6f,  0x1.054adp-5f,   0x1.0f31b6p-5f,
    0x1.194fc8p-5f,  0x1.23a55cp-5f,  0x1.2e32c6p-5f,  0x1.38f85cp-5f,
    0x1.43f672p-5f,  0x1.4f2d5ep-5f,  0x1.5a9d7p-5f,   0x1.6646fap-5f,
    0x1.722a56p-5f,  0x1.7e47c6p-5f,  0x1.8a9fa2p-5f,  0x1.973238p-5f,
    0x1.a3ffd6p-5f,  0x1.b108ccp-5f,  0x1.be4d68p-5f,  0x1.cbcdf6p-5f,
    0x1.d98ac2p-5f,  0x1.e78418p-5f,  0x1.f5ba42p-5f,  0x1.0216c8p-4f,
    0x1.096f22p-4f,  0x1.10e65cp-4f,  0x1.187c9p-4f,   0x1.2031e8p-4f,
    0x1.280686p-4f,  0x1.2ffa9p-4f,   0x1.380e28p-4f,  0x1.404172p-4f,
    0x1.489492p-4f,  0x1.5107aap-4f,  0x1.599adcp-4f,  0x1.624e4cp-4f,
    0x1.6b221ap-4f,  0x1.74166cp-4f,  0x1.7d2b6p-4f,   0x1.86611ap-4f,
    0x1.8fb7cp-4f,   0x1.992f68p-4f,  0x1.a2c838p-4f,  0x1.ac8254p-4f,
    0x1.b65ddap-4f,  0x1.c05aeap-4f,  0x1.ca79a6p-4f,  0x1.d4ba2cp-4f,
    0x1.df1c9ep-4f,  0x1.e9a11cp-4f,  0x1.f447c4p-4f,  0x1.ff10b6p-4f,
    0x1.04fe08p-3f,  0x1.0a84fap-3f,  0x1.101d4p-3f,   0x1.15c6eap-3f,
    0x1.1b8208p-3f,  0x1.214ea4p-3f,  0x1.272cd2p-3f,  0x1.2d1cap-3f,
    0x1.331e1cp-3f,  0x1.393156p-3f,  0x1.3f565ep-3f,  0x1.458d4p-3f,
    0x1.4bd60cp-3f,  0x1.5230dp-3f,   0x1.589d9cp-3f,  0x1.5f1c8p-3f,
    0x1.65ad86p-3f,  0x1.6c50bep-3f,  0x1.730638p-3f,  0x1.79ce02p-3f,
    0x1.80a82cp-3f,  0x1.8794bep-3f,  0x1.8e93c8p-3f,  0x1.95a55cp-3f,
    0x1.9cc984p-3f,  0x1.a4004ep-3f,  0x1.ab49ccp-3f,  0x1.b2a606p-3f,
    0x1.ba1516p-3f,  0x1.c196f8p-3f,  0x1.c92bcp-3f,   0x1.d0d37ep-3f,
    0x1.d88e4p-3f,   0x1.e05c1p-3f,   0x1.e83cfep-3f,  0x1.f03118p-3f,
    0x1.f83868p-3f,  0x1.00297ep-2f,  0x1.044072p-2f,  0x1.086116p-2f,
    0x1.0c8b7p-2f,   0x1.10bf86p-2f,  0x1.14fd6p-2f,   0x1.194502p-2f,
    0x1.1d9674p-2f,  0x1.21f1c2p-2f,  0x1.2656e8p-2f,  0x1.2ac5fp-2f,
    0x1.2f3ee2p-2f,  0x1.33c1c4p-2f,  0x1.384e9cp-2f,  0x1.3ce56ep-2f,
    0x1.418644p-2f,  0x1.463124p-2f,  0x1.4ae61p-2f,   0x1.4fa512p-2f,
    0x1.546e3p-2f,   0x1.59416ep-2f,  0x1.5e1ed2p-2f,  0x1.630666p-2f,
    0x1.67f82cp-2f,  0x1.6cf42ap-2f,  0x1.71fa68p-2f,  0x1.770aecp-2f,
    0x1.7c25bcp-2f,  0x1.814adcp-2f,  0x1.867a54p-2f,  0x1.8bb428p-2f,
    0x1.90f86p-2f,   0x1.9647p-2f,    0x1.9ba01p-2f,   0x1.a10394p-2f,
    0x1.a67192p-2f,  0x1.abea1p-2f,   0x1.b16d14p-2f,  0x1.b6faa2p-2f,
    0x1.bc92cap-2f,  0x1.c23582p-2f,  0x1.c7e2d6p-2f,  0x1.cd9acep-2f,
    0x1.d35d6cp-2f,  0x1.d92abap-2f,  0x1.df02bap-2f,  0x1.e4e574p-2f,
    0x1.ead2ecp-2f,  0x1.f0cb28p-2f,  0x1.f6ce2ep-2f,  0x1.fcdc04p-2f,
    0x1.017a56p-1f,  0x1.048c18p-1f,  0x1.07a34ap-1f,  0x1.0abffp-1f,
    0x1.0de20ap-1f,  0x1.11099cp-1f,  0x1.1436a8p-1f,  0x1.176932p-1f,
    0x1.1aa13ep-1f,  0x1.1ddecap-1f,  0x1.2121dep-1f,  0x1.246a7ap-1f,
    0x1.27b8ap-1f,   0x1.2b0c54p-1f,  0x1.2e6598p-1f,  0x1.31c46ep-1f,
    0x1.3528dap-1f,  0x1.3892ep-1f,   0x1.3c027ep-1f,  0x1.3f77bcp-1f,
    0x1.42f29cp-1f,  0x1.46731cp-1f,  0x1.49f94p-1f,   0x1.4d850cp-1f,
    0x1.511682p-1f,  0x1.54ada6p-1f,  0x1.584a7ap-1f,  0x1.5bedp-1f,
    0x1.5f9538p-1f,  0x1.63432ap-1f,  0x1.66f6d4p-1f,  0x1.6ab03cp-1f,
    0x1.6e6f62p-1f,  0x1.723448p-1f,  0x1.75fef4p-1f,  0x1.79cf66p-1f,
    0x1.7da5ap-1f,   0x1.8181a4p-1f,  0x1.856378p-1f,  0x1.894b1cp-1f,
    0x1.8d3892p-1f,  0x1.912bdep-1f,  0x1.9525p-1f,    0x1.9923fep-1f,
    0x1.9d28d8p-1f,  0x1.a1339p-1f,   0x1.a5442cp-1f,  0x1.a95aaap-1f,
    0x1.ad770ep-1f,  0x1.b1995cp-1f,  0x1.b5c196p-1f,  0x1.b9efbcp-1f,
    0x1.be23d8p-1f,  0x1.c25dep-1f,   0x1.c69ddep-1f,  0x1.cae3d2p-1f,
    0x1.cf2fc2p-1f,  0x1.d381acp-1f,  0x1.d7d996p-1f,  0x1.dc377ep-1f,
    0x1.e09b6cp-1f,  0x1.e5055ep-1f,  0x1.e97558p-1f,  0x1.edeb5cp-1f,
    0x1.f2676cp-1f,  0x1.f6e98cp-1f,  0x1.fb71bcp-1f,  1.0f,
};

PBRT_INLINE u8 lin_to_srgb_u8(f32 x) {
    if (x <= 0.0f || c_isnanf(x))
        return 0;
    if (x >= 1.0f)
        return 255;
    f32 s = (x <= 0.0031308f) ? (12.92f * x) : (1.055f * c_powf(x, 1.0f / 2.4f) - 0.055f);
    return (u8)i32_clamp((i32)(s * 255.0f + 0.5f), 0, 255);
}

PBRT_INLINE u16 rd_le16(const u8 *p) {
    return (u16)((u16)p[0] | ((u16)p[1] << 8));
}

PBRT_INLINE u32 rd_be32(const u8 *p) {
    return ((u32)p[0] << 24) | ((u32)p[1] << 16) | ((u32)p[2] << 8) | (u32)p[3];
}

PBRT_INLINE void wr_be32(u8 *p, u32 v) {
    p[0] = (u8)(v >> 24);
    p[1] = (u8)((v >> 16) & 0xFFu);
    p[2] = (u8)((v >> 8) & 0xFFu);
    p[3] = (u8)(v & 0xFFu);
}

PBRT_INLINE bool is_ws(u8 c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

PBRT_INLINE char ascii_lower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static bool ends_with_ci(const char *s, const char *suffix) {
    if (!s || !suffix)
        return false;
    usize sl = strlen(s), xl = strlen(suffix);
    if (xl > sl)
        return false;
    const char *p = s + sl - xl;
    for (usize i = 0; i < xl; ++i) {
        if (ascii_lower(p[i]) != ascii_lower(suffix[i]))
            return false;
    }
    return true;
}

// ============================================================================
// c_image_free
// ============================================================================

void c_image_free(CImage *img) {
    if (!img)
        return;
    sys_free(img->pixels_f32);
    sys_free(img->pixels_u8);
    memset(img, 0, sizeof(*img));
}

// ============================================================================
// PFM (Portable FloatMap) Reader & Writer
// ============================================================================

static usize pfm_skip_ws_comments(const u8 *data, usize len, usize pos) {
    while (pos < len) {
        if (is_ws(data[pos])) {
            ++pos;
        } else if (data[pos] == '#') {
            while (pos < len && data[pos] != '\n')
                ++pos;
        } else {
            break;
        }
    }
    return pos;
}

static bool pfm_read_token(const u8 *data, usize len, usize *pos, char out_tok[64]) {
    usize p = pfm_skip_ws_comments(data, len, *pos);
    usize start = p;
    usize k = 0;
    while (p < len && !is_ws(data[p])) {
        if (k < 63)
            out_tok[k++] = (char)data[p];
        ++p;
    }
    if (p == start)
        return false;
    out_tok[k] = '\0';
    *pos = p;
    return true;
}

bool c_pfm_read_mem(const u8 *data, usize len, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!data || len < 8)
        return false;

    if (data[0] != 'P' || (data[1] != 'F' && data[1] != 'f'))
        return false;
    i32 nch = (data[1] == 'F') ? 3 : 1;
    if (!is_ws(data[2]))
        return false;

    usize pos = 2;
    char tok[64];
    if (!pfm_read_token(data, len, &pos, tok))
        return false;
    const char *ep = nullptr;
    i64 w64 = c_strtoll(tok, &ep, 10);
    if (!ep || *ep != '\0' || w64 <= 0 || w64 > (1 << 24))
        return false;

    if (!pfm_read_token(data, len, &pos, tok))
        return false;
    i64 h64 = c_strtoll(tok, &ep, 10);
    if (!ep || *ep != '\0' || h64 <= 0 || h64 > (1 << 24))
        return false;

    if (!pfm_read_token(data, len, &pos, tok))
        return false;
    f64 sc64 = c_strtod(tok, &ep);
    if (!ep || *ep != '\0' || !c_isfinite(sc64) || sc64 == 0.0)
        return false;

    // Single whitespace terminator (or CRLF)
    if (pos >= len || !is_ws(data[pos]))
        return false;
    if (data[pos] == '\r' && pos + 1 < len && data[pos + 1] == '\n')
        pos += 2;
    else
        pos += 1;

    u64 row_floats = (u64)w64 * (u64)nch;
    u64 tot_floats = row_floats * (u64)h64;
    u64 tot_bytes  = tot_floats * 4ull;
    if (tot_floats > (1ull << 30) || tot_bytes > len - pos)
        return false;

    f32 *pixels = (f32 *)sys_alloc((usize)tot_bytes);
    if (!pixels)
        return false;

    bool is_be = (sc64 > 0.0);
    f32 abs_scale = c_fabsf((f32)sc64);
    bool need_scale = (abs_scale != 1.0f);
    const u8 *src = data + pos;
    usize row_bytes = (usize)(row_floats * 4ull);

    for (i64 y = 0; y < h64; ++y) {
        const u8 *srow = src + (usize)(h64 - 1 - y) * row_bytes;
        f32 *drow = pixels + (usize)y * (usize)row_floats;
        if (!is_be && !need_scale) {
            memcpy(drow, srow, row_bytes);
        } else {
            for (usize i = 0; i < (usize)row_floats; ++i) {
                u32 u;
                if (is_be) {
                    u = rd_be32(srow + i * 4);
                } else {
                    __builtin_memcpy(&u, srow + i * 4, 4);
                }
                f32 v = u32_to_f32(u);
                if (need_scale)
                    v *= abs_scale;
                drow[i] = v;
            }
        }
    }

    out->width      = (i32)w64;
    out->height     = (i32)h64;
    out->n_channels = nch;
    out->fmt        = CIMG_FMT_FLOAT;
    out->colorspace = CIMG_CS_SRGB;
    out->has_alpha  = false;
    out->pixels_f32 = pixels;
    out->data_x0    = 0;
    out->data_y0    = 0;
    out->data_x1    = (i32)w64;
    out->data_y1    = (i32)h64;
    out->full_w     = (i32)w64;
    out->full_h     = (i32)h64;
    return true;
}

bool c_pfm_write(const char *path, const CImage *img) {
    if (!path || !img || img->width <= 0 || img->height <= 0)
        return false;
    if (!img->pixels_f32 && !img->pixels_u8)
        return false;

    i32 w = img->width, h = img->height;
    i32 src_ch = img->n_channels;
    i32 dst_ch = (src_ch == 1) ? 1 : 3;

    char hdr[64];
    usize hdr_len = c_snprintf(hdr, sizeof(hdr), "%s\n%d %d\n-1\n",
                               dst_ch == 1 ? "Pf" : "PF", w, h);

    usize row_floats = (usize)w * (usize)dst_ch;
    usize body_bytes = (usize)h * row_floats * sizeof(f32);
    u8 *buf = (u8 *)sys_alloc(hdr_len + body_bytes);
    if (!buf)
        return false;
    memcpy(buf, hdr, hdr_len);

    f32 *dst = (f32 *)(buf + hdr_len);
    for (i32 y = 0; y < h; ++y) {
        i32 sy = h - 1 - y; // bottom-to-top
        f32 *drow = dst + (usize)y * row_floats;
        if (img->pixels_f32) {
            const f32 *srow = img->pixels_f32 + (usize)sy * (usize)w * (usize)src_ch;
            if (src_ch == dst_ch) {
                memcpy(drow, srow, row_floats * sizeof(f32));
            } else {
                for (i32 x = 0; x < w; ++x) {
                    const f32 *sp = srow + (usize)x * (usize)src_ch;
                    f32 *dp = drow + (usize)x * (usize)dst_ch;
                    dp[0] = sp[0];
                    if (dst_ch == 3) {
                        dp[1] = src_ch >= 2 ? sp[1] : sp[0];
                        dp[2] = src_ch >= 3 ? sp[2] : sp[0];
                    }
                }
            }
        } else {
            const u8 *srow = img->pixels_u8 + (usize)sy * (usize)w * (usize)src_ch;
            for (i32 x = 0; x < w; ++x) {
                const u8 *sp = srow + (usize)x * (usize)src_ch;
                f32 *dp = drow + (usize)x * (usize)dst_ch;
                dp[0] = g_srgb_lut[sp[0]];
                if (dst_ch == 3) {
                    dp[1] = g_srgb_lut[src_ch >= 2 ? sp[1] : sp[0]];
                    dp[2] = g_srgb_lut[src_ch >= 3 ? sp[2] : sp[0]];
                }
            }
        }
    }

    bool ok = sys_write_entire_file(path, buf, hdr_len + body_bytes);
    sys_free(buf);
    return ok;
}

// ============================================================================
// QOI (Quite OK Image) Reader & Writer
// ============================================================================

PBRT_INLINE u32 qoi_hash(u8 r, u8 g, u8 b, u8 a) {
    return ((u32)r * 3u + (u32)g * 5u + (u32)b * 7u + (u32)a * 11u) & 63u;
}

bool c_qoi_read_mem(const u8 *data, usize len, CImgEncoding enc, CImage *out) {
    return c_qoi_read_mem_gamma(data, len, enc, 2.2f, out);
}

bool c_qoi_read_mem_gamma(const u8 *data, usize len, CImgEncoding enc, f32 gamma, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!data || len < 22)
        return false;
    if (memcmp(data, "qoif", 4) != 0)
        return false;

    u32 w = rd_be32(data + 4);
    u32 h = rd_be32(data + 8);
    u8 ch = data[12];
    u8 cs = data[13];
    if (w == 0 || h == 0 || w > (1u << 24) || h > (1u << 24))
        return false;
    if ((ch != 3 && ch != 4) || cs > 1)
        return false;

    u64 npix = (u64)w * (u64)h;
    u64 nfloats = npix * (u64)ch;
    if (nfloats > (1ull << 30))
        return false;

    f32 *pixels = (f32 *)sys_alloc((usize)nfloats * sizeof(f32));
    if (!pixels)
        return false;

    bool use_linear = (enc == CIMG_ENC_LINEAR) || (enc == CIMG_ENC_AUTO && cs == 1);
    f32 lut[256];
    if (use_linear) {
        for (i32 i = 0; i < 256; ++i)
            lut[i] = (f32)i * (1.0f / 255.0f);
    } else if (enc == CIMG_ENC_GAMMA) {
        f32 gval = (gamma > 0.0f) ? gamma : 2.2f;
        lut[0] = 0.0f;
        for (i32 i = 1; i < 255; ++i)
            lut[i] = c_powf((f32)i * (1.0f / 255.0f), gval);
        lut[255] = 1.0f;
    } else {
        memcpy(lut, g_srgb_lut, sizeof(lut));
    }

    u8 index[64][4] = {};
    u8 r = 0, g = 0, b = 0, a = 255;
    u32 run = 0;
    usize pos = 14;
    usize chunks_end = len - 8;
    constexpr f32 INV255 = 1.0f / 255.0f;

    for (u64 px = 0; px < npix; ++px) {
        if (run > 0) {
            --run;
        } else if (pos < chunks_end) {
            u8 b1 = data[pos++];
            if (b1 == 0xFEu) { // QOI_OP_RGB
                if (pos + 3 > chunks_end) { sys_free(pixels); return false; }
                r = data[pos++];
                g = data[pos++];
                b = data[pos++];
            } else if (b1 == 0xFFu) { // QOI_OP_RGBA
                if (pos + 4 > chunks_end) { sys_free(pixels); return false; }
                r = data[pos++];
                g = data[pos++];
                b = data[pos++];
                a = data[pos++];
            } else if ((b1 & 0xC0u) == 0x00u) { // QOI_OP_INDEX
                u32 idx = b1 & 0x3Fu;
                r = index[idx][0];
                g = index[idx][1];
                b = index[idx][2];
                a = index[idx][3];
            } else if ((b1 & 0xC0u) == 0x40u) { // QOI_OP_DIFF
                r = (u8)(r + ((b1 >> 4) & 3u) - 2u);
                g = (u8)(g + ((b1 >> 2) & 3u) - 2u);
                b = (u8)(b + (b1 & 3u) - 2u);
            } else if ((b1 & 0xC0u) == 0x80u) { // QOI_OP_LUMA
                if (pos >= chunks_end) { sys_free(pixels); return false; }
                u8 b2 = data[pos++];
                i32 vg = (i32)(b1 & 0x3Fu) - 32;
                r = (u8)((i32)r + vg - 8 + (i32)((b2 >> 4) & 0x0Fu));
                g = (u8)((i32)g + vg);
                b = (u8)((i32)b + vg - 8 + (i32)(b2 & 0x0Fu));
            } else { // QOI_OP_RUN
                run = (u32)(b1 & 0x3Fu);
            }
            u32 hidx = qoi_hash(r, g, b, a);
            index[hidx][0] = r;
            index[hidx][1] = g;
            index[hidx][2] = b;
            index[hidx][3] = a;
        } else {
            sys_free(pixels);
            return false;
        }

        f32 *dp = pixels + px * (u64)ch;
        dp[0] = lut[r];
        dp[1] = lut[g];
        dp[2] = lut[b];
        if (ch == 4)
            dp[3] = (f32)a * INV255;
    }

    out->width        = (i32)w;
    out->height       = (i32)h;
    out->n_channels   = (i32)ch;
    out->fmt          = CIMG_FMT_U8;
    out->colorspace   = CIMG_CS_SRGB;
    out->has_alpha    = (ch == 4);
    out->alpha_linear = (ch == 4);
    out->pixels_f32   = pixels;
    out->data_x0      = 0;
    out->data_y0      = 0;
    out->data_x1      = (i32)w;
    out->data_y1      = (i32)h;
    out->full_w       = (i32)w;
    out->full_h       = (i32)h;
    return true;
}

bool c_qoi_write(const char *path, const CImage *img) {
    if (!path || !img || img->width <= 0 || img->height <= 0)
        return false;
    if (!img->pixels_f32 && !img->pixels_u8)
        return false;

    i32 w = img->width, h = img->height;
    i32 src_ch = img->n_channels;
    u8 ch = (src_ch == 4 || src_ch == 2) ? 4 : 3;
    u64 npix = (u64)w * (u64)h;
    usize max_size = 14 + (usize)npix * (ch + 1) + 8;

    u8 *buf = (u8 *)sys_alloc(max_size);
    if (!buf)
        return false;

    memcpy(buf, "qoif", 4);
    wr_be32(buf + 4, (u32)w);
    wr_be32(buf + 8, (u32)h);
    buf[12] = ch;
    buf[13] = 0; // sRGB with linear alpha
    usize pos = 14;

    u8 index[64][4] = {};
    u8 pr = 0, pg = 0, pb = 0, pa = 255;
    u32 run = 0;

    for (u64 i = 0; i < npix; ++i) {
        u8 r, g, b, a = 255;
        if (img->pixels_f32) {
            const f32 *sp = img->pixels_f32 + i * (u64)src_ch;
            if (src_ch == 1) {
                r = g = b = lin_to_srgb_u8(sp[0]);
            } else if (src_ch == 2) {
                r = g = b = lin_to_srgb_u8(sp[0]);
                a = (u8)i32_clamp((i32)(f32_clamp(sp[1], 0.0f, 1.0f) * 255.0f + 0.5f), 0, 255);
            } else {
                r = lin_to_srgb_u8(sp[0]);
                g = lin_to_srgb_u8(sp[1]);
                b = lin_to_srgb_u8(sp[2]);
                if (src_ch >= 4)
                    a = (u8)i32_clamp((i32)(f32_clamp(sp[3], 0.0f, 1.0f) * 255.0f + 0.5f), 0, 255);
            }
        } else {
            const u8 *sp = img->pixels_u8 + i * (u64)src_ch;
            if (src_ch == 1) {
                r = g = b = sp[0];
            } else if (src_ch == 2) {
                r = g = b = sp[0];
                a = sp[1];
            } else {
                r = sp[0]; g = sp[1]; b = sp[2];
                if (src_ch >= 4) a = sp[3];
            }
        }

        if (r == pr && g == pg && b == pb && a == pa) {
            ++run;
            if (run == 62 || i + 1 == npix) {
                buf[pos++] = (u8)(0xC0u | (run - 1u));
                run = 0;
            }
        } else {
            if (run > 0) {
                buf[pos++] = (u8)(0xC0u | (run - 1u));
                run = 0;
            }
            u32 hidx = qoi_hash(r, g, b, a);
            if (index[hidx][0] == r && index[hidx][1] == g &&
                index[hidx][2] == b && index[hidx][3] == a) {
                buf[pos++] = (u8)hidx;
            } else {
                index[hidx][0] = r; index[hidx][1] = g;
                index[hidx][2] = b; index[hidx][3] = a;
                if (a == pa) {
                    i8 vr = (i8)(r - pr);
                    i8 vg = (i8)(g - pg);
                    i8 vb = (i8)(b - pb);
                    i8 vg_r = (i8)(vr - vg);
                    i8 vg_b = (i8)(vb - vg);
                    if (vr > -3 && vr < 2 && vg > -3 && vg < 2 && vb > -3 && vb < 2) {
                        buf[pos++] = (u8)(0x40u | ((vr + 2) << 4) | ((vg + 2) << 2) | (vb + 2));
                    } else if (vg_r > -9 && vg_r < 8 && vg > -33 && vg < 32 && vg_b > -9 && vg_b < 8) {
                        buf[pos++] = (u8)(0x80u | (vg + 32));
                        buf[pos++] = (u8)(((vg_r + 8) << 4) | (vg_b + 8));
                    } else {
                        buf[pos++] = 0xFEu;
                        buf[pos++] = r; buf[pos++] = g; buf[pos++] = b;
                    }
                } else {
                    buf[pos++] = 0xFFu;
                    buf[pos++] = r; buf[pos++] = g; buf[pos++] = b; buf[pos++] = a;
                }
            }
        }
        pr = r; pg = g; pb = b; pa = a;
    }

    static const u8 qoi_end[8] = { 0, 0, 0, 0, 0, 0, 0, 1 };
    memcpy(buf + pos, qoi_end, 8);
    pos += 8;

    bool ok = sys_write_entire_file(path, buf, pos);
    sys_free(buf);
    return ok;
}

// ============================================================================
// TGA (Truevision Targa) Reader
// ============================================================================

static void tga_unpack_pixel(const u8 *p, u8 bpp, u8 img_type,
                             const u8 *cmap, u32 cmap_first, u32 cmap_len, u8 cmap_bpp,
                             u8 rgba[4]) {
    rgba[0] = rgba[1] = rgba[2] = 0;
    rgba[3] = 255;

    u8 base_type = (u8)(img_type & 7u); // 1=cmap, 2=truecolor, 3=gray
    if (base_type == 1) {
        u32 idx = (bpp == 8) ? p[0] : (u32)rd_le16(p);
        if (idx < cmap_first || idx - cmap_first >= cmap_len)
            return;
        u32 entry_bytes = (u32)(cmap_bpp + 7u) >> 3;
        const u8 *cp = cmap + (usize)(idx - cmap_first) * entry_bytes;
        tga_unpack_pixel(cp, cmap_bpp, 2, nullptr, 0, 0, 0, rgba);
        return;
    }
    if (base_type == 3) {
        rgba[0] = rgba[1] = rgba[2] = p[0];
        if (bpp == 16)
            rgba[3] = p[1];
        return;
    }
    // True-color (base_type == 2)
    if (bpp == 15 || bpp == 16) {
        u16 v = rd_le16(p);
        u8 r5 = (u8)((v >> 10) & 0x1Fu);
        u8 g5 = (u8)((v >> 5) & 0x1Fu);
        u8 b5 = (u8)(v & 0x1Fu);
        rgba[0] = (u8)((r5 << 3) | (r5 >> 2));
        rgba[1] = (u8)((g5 << 3) | (g5 >> 2));
        rgba[2] = (u8)((b5 << 3) | (b5 >> 2));
        rgba[3] = (bpp == 16 && (v & 0x8000u) == 0) ? 0 : 255;
    } else if (bpp == 24) {
        rgba[2] = p[0];
        rgba[1] = p[1];
        rgba[0] = p[2];
    } else if (bpp == 32) {
        rgba[2] = p[0];
        rgba[1] = p[1];
        rgba[0] = p[2];
        rgba[3] = p[3];
    }
}

bool c_tga_read_mem(const u8 *data, usize len, CImgEncoding enc, CImage *out) {
    return c_tga_read_mem_gamma(data, len, enc, 2.2f, out);
}

bool c_tga_read_mem_gamma(const u8 *data, usize len, CImgEncoding enc, f32 gamma, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!data || len < 18)
        return false;

    u8 id_len    = data[0];
    u8 cmap_type = data[1];
    u8 img_type  = data[2];
    u16 cmap_first = rd_le16(data + 3);
    u16 cmap_len   = rd_le16(data + 5);
    u8 cmap_bpp    = data[7];
    u16 w          = rd_le16(data + 12);
    u16 h          = rd_le16(data + 14);
    u8 bpp         = data[16];
    u8 desc        = data[17];

    if (w == 0 || h == 0)
        return false;
    bool is_rle = (img_type == 9 || img_type == 10 || img_type == 11);
    u8 base_type = (u8)(img_type & 7u);
    if (img_type != 1 && img_type != 2 && img_type != 3 && !is_rle)
        return false;
    if (cmap_type > 1)
        return false;
    if (base_type == 1 && (cmap_type != 1 || cmap_len == 0 || (bpp != 8 && bpp != 16)))
        return false;
    if (base_type == 2 && (bpp != 15 && bpp != 16 && bpp != 24 && bpp != 32))
        return false;
    if (base_type == 3 && (bpp != 8 && bpp != 16))
        return false;

    usize pos = 18 + (usize)id_len;
    if (pos > len)
        return false;

    const u8 *cmap = nullptr;
    if (cmap_type == 1) {
        usize cmap_entry_bytes = (usize)(cmap_bpp + 7u) >> 3;
        usize cmap_bytes = (usize)cmap_len * cmap_entry_bytes;
        if (cmap_entry_bytes < 2 || cmap_entry_bytes > 4 || cmap_bytes > len - pos)
            return false;
        cmap = data + pos;
        pos += cmap_bytes;
    }

    usize src_bpp_bytes = (usize)(bpp + 7u) >> 3;
    u8 effective_bpp = (base_type == 1) ? cmap_bpp : bpp;
    i32 out_ch;
    bool has_alpha = false;
    if (base_type == 3) {
        if (bpp == 16 && (desc & 0x0Fu) > 0) {
            out_ch = 2;
            has_alpha = true;
        } else {
            out_ch = 1;
        }
    } else if (effective_bpp == 32) {
        out_ch = 4;
        has_alpha = true;
    } else {
        out_ch = 3;
    }

    u64 npix = (u64)w * (u64)h;
    f32 *pixels = (f32 *)sys_alloc((usize)(npix * (u64)out_ch) * sizeof(f32));
    if (!pixels)
        return false;

    f32 lut[256];
    if (enc == CIMG_ENC_LINEAR) {
        for (i32 i = 0; i < 256; ++i) lut[i] = (f32)i * (1.0f / 255.0f);
    } else if (enc == CIMG_ENC_GAMMA) {
        f32 gval = (gamma > 0.0f) ? gamma : 2.2f;
        lut[0] = 0.0f;
        for (i32 i = 1; i < 255; ++i) lut[i] = c_powf((f32)i * (1.0f / 255.0f), gval);
        lut[255] = 1.0f;
    } else {
        memcpy(lut, g_srgb_lut, sizeof(lut));
    }

    bool top_down = (desc & 0x20u) != 0;
    bool right_to_left = (desc & 0x10u) != 0;
    constexpr f32 INV255 = 1.0f / 255.0f;

    u64 idx = 0;
    while (idx < npix) {
        if (is_rle) {
            if (pos >= len) { sys_free(pixels); return false; }
            u8 hdr = data[pos++];
            u32 count = (u32)(hdr & 0x7Fu) + 1u;
            if (idx + count > npix) { sys_free(pixels); return false; }
            if (hdr & 0x80u) {
                if (src_bpp_bytes > len - pos) { sys_free(pixels); return false; }
                u8 rgba[4];
                tga_unpack_pixel(data + pos, bpp, img_type, cmap, cmap_first, cmap_len, cmap_bpp, rgba);
                pos += src_bpp_bytes;
                for (u32 k = 0; k < count; ++k, ++idx) {
                    u32 sx = (u32)(idx % w), sy = (u32)(idx / w);
                    u32 dx = right_to_left ? (w - 1 - sx) : sx;
                    u32 dy = top_down ? sy : (h - 1 - sy);
                    f32 *dp = pixels + ((usize)dy * w + dx) * (usize)out_ch;
                    if (out_ch == 1)      { dp[0] = lut[rgba[0]]; }
                    else if (out_ch == 2) { dp[0] = lut[rgba[0]]; dp[1] = (f32)rgba[3] * INV255; }
                    else if (out_ch == 3) { dp[0] = lut[rgba[0]]; dp[1] = lut[rgba[1]]; dp[2] = lut[rgba[2]]; }
                    else                  { dp[0] = lut[rgba[0]]; dp[1] = lut[rgba[1]]; dp[2] = lut[rgba[2]]; dp[3] = (f32)rgba[3] * INV255; }
                }
            } else {
                if ((usize)count * src_bpp_bytes > len - pos) { sys_free(pixels); return false; }
                for (u32 k = 0; k < count; ++k, ++idx) {
                    u8 rgba[4];
                    tga_unpack_pixel(data + pos, bpp, img_type, cmap, cmap_first, cmap_len, cmap_bpp, rgba);
                    pos += src_bpp_bytes;
                    u32 sx = (u32)(idx % w), sy = (u32)(idx / w);
                    u32 dx = right_to_left ? (w - 1 - sx) : sx;
                    u32 dy = top_down ? sy : (h - 1 - sy);
                    f32 *dp = pixels + ((usize)dy * w + dx) * (usize)out_ch;
                    if (out_ch == 1)      { dp[0] = lut[rgba[0]]; }
                    else if (out_ch == 2) { dp[0] = lut[rgba[0]]; dp[1] = (f32)rgba[3] * INV255; }
                    else if (out_ch == 3) { dp[0] = lut[rgba[0]]; dp[1] = lut[rgba[1]]; dp[2] = lut[rgba[2]]; }
                    else                  { dp[0] = lut[rgba[0]]; dp[1] = lut[rgba[1]]; dp[2] = lut[rgba[2]]; dp[3] = (f32)rgba[3] * INV255; }
                }
            }
        } else {
            if (src_bpp_bytes > len - pos) { sys_free(pixels); return false; }
            u8 rgba[4];
            tga_unpack_pixel(data + pos, bpp, img_type, cmap, cmap_first, cmap_len, cmap_bpp, rgba);
            pos += src_bpp_bytes;
            u32 sx = (u32)(idx % w), sy = (u32)(idx / w);
            u32 dx = right_to_left ? (w - 1 - sx) : sx;
            u32 dy = top_down ? sy : (h - 1 - sy);
            f32 *dp = pixels + ((usize)dy * w + dx) * (usize)out_ch;
            if (out_ch == 1)      { dp[0] = lut[rgba[0]]; }
            else if (out_ch == 2) { dp[0] = lut[rgba[0]]; dp[1] = (f32)rgba[3] * INV255; }
            else if (out_ch == 3) { dp[0] = lut[rgba[0]]; dp[1] = lut[rgba[1]]; dp[2] = lut[rgba[2]]; }
            else                  { dp[0] = lut[rgba[0]]; dp[1] = lut[rgba[1]]; dp[2] = lut[rgba[2]]; dp[3] = (f32)rgba[3] * INV255; }
            ++idx;
        }
    }

    out->width        = (i32)w;
    out->height       = (i32)h;
    out->n_channels   = out_ch;
    out->fmt          = CIMG_FMT_U8;
    out->colorspace   = CIMG_CS_SRGB;
    out->has_alpha    = has_alpha;
    out->alpha_linear = has_alpha;
    out->pixels_f32   = pixels;
    out->data_x0      = 0;
    out->data_y0      = 0;
    out->data_x1      = (i32)w;
    out->data_y1      = (i32)h;
    out->full_w       = (i32)w;
    out->full_h       = (i32)h;
    return true;
}

// ============================================================================
// Radiance RGBE (.hdr) Reader
// ============================================================================

static bool hdr_read_line(const u8 *data, usize len, usize *pos, char *line, usize cap) {
    if (*pos >= len)
        return false;
    usize k = 0;
    while (*pos < len) {
        u8 c = data[(*pos)++];
        if (c == '\n')
            break;
        if (c != '\r' && k + 1 < cap)
            line[k++] = (char)c;
    }
    line[k] = '\0';
    return true;
}

bool c_hdr_read_mem(const u8 *data, usize len, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!data || len < 16)
        return false;

    usize pos = 0;
    char line[256];
    if (!hdr_read_line(data, len, &pos, line, sizeof(line)))
        return false;
    if (strncmp(line, "#?RADIANCE", 10) != 0 && strncmp(line, "#?RGBE", 6) != 0)
        return false;

    f64 exposure = 1.0;
    for (;;) {
        if (!hdr_read_line(data, len, &pos, line, sizeof(line)))
            return false;
        if (line[0] == '\0')
            break;
        if (strncmp(line, "FORMAT=", 7) == 0) {
            if (strcmp(line + 7, "32-bit_rle_rgbe") != 0)
                return false;
        } else if (strncmp(line, "EXPOSURE=", 9) == 0) {
            const char *ep = nullptr;
            f64 ev = c_strtod(line + 9, &ep);
            if (ep != line + 9 && c_isfinite(ev) && ev > 0.0)
                exposure *= ev;
        }
    }

    // Resolution string, e.g. "-Y 512 +X 1024"
    if (!hdr_read_line(data, len, &pos, line, sizeof(line)))
        return false;
    const char *p = line;
    while (*p == ' ' || *p == '\t') ++p;
    bool flip_y = false, flip_x = false;
    if (p[0] == '-' && p[1] == 'Y')      { flip_y = false; p += 2; }
    else if (p[0] == '+' && p[1] == 'Y') { flip_y = true;  p += 2; }
    else return false;

    while (*p == ' ' || *p == '\t') ++p;
    const char *ep = nullptr;
    i64 h64 = c_strtoll(p, &ep, 10);
    if (!ep || ep == p || h64 <= 0 || h64 > (1 << 20))
        return false;
    p = ep;
    while (*p == ' ' || *p == '\t') ++p;
    if (p[0] == '+' && p[1] == 'X')      { flip_x = false; p += 2; }
    else if (p[0] == '-' && p[1] == 'X') { flip_x = true;  p += 2; }
    else return false;

    while (*p == ' ' || *p == '\t') ++p;
    i64 w64 = c_strtoll(p, &ep, 10);
    if (!ep || ep == p || w64 <= 0 || w64 > (1 << 20))
        return false;

    i32 w = (i32)w64, h = (i32)h64;
    u64 nfloats = (u64)w * (u64)h * 3ull;
    if (nfloats > (1ull << 30))
        return false;

    f32 *pixels = (f32 *)sys_alloc((usize)nfloats * sizeof(f32));
    u8 *scan = (u8 *)sys_alloc((usize)w * 4);
    if (!pixels || !scan) {
        sys_free(pixels);
        sys_free(scan);
        return false;
    }

    f32 exp_lut[256];
    exp_lut[0] = 0.0f;
    f32 inv_exp = (f32)(1.0 / exposure);
    for (i32 e = 1; e < 256; ++e)
        exp_lut[e] = c_ldexpf(1.0f, e - 136) * inv_exp;

    for (i32 y = 0; y < h; ++y) {
        if (pos + 4 > len) { sys_free(scan); sys_free(pixels); return false; }

        bool new_rle = (w >= 8 && w <= 32767 &&
                        data[pos] == 2 && data[pos + 1] == 2 &&
                        (((i32)data[pos + 2] << 8) | (i32)data[pos + 3]) == w);
        if (new_rle) {
            pos += 4;
            for (i32 ch = 0; ch < 4; ++ch) {
                u8 *dst_ch = scan + (usize)ch * (usize)w;
                i32 x = 0;
                while (x < w) {
                    if (pos >= len) { sys_free(scan); sys_free(pixels); return false; }
                    u8 code = data[pos++];
                    if (code > 128) {
                        i32 count = (i32)(code - 128);
                        if (pos >= len || x + count > w) { sys_free(scan); sys_free(pixels); return false; }
                        u8 val = data[pos++];
                        memset(dst_ch + x, val, (usize)count);
                        x += count;
                    } else {
                        i32 count = (i32)code;
                        if (count == 0 || (usize)count > len - pos || x + count > w) {
                            sys_free(scan); sys_free(pixels); return false;
                        }
                        memcpy(dst_ch + x, data + pos, (usize)count);
                        pos += (usize)count;
                        x += count;
                    }
                }
            }
        } else {
            // Flat RGBE or old-style RLE (1, 1, 1, count)
            i32 x = 0;
            u32 rshift = 0;
            while (x < w) {
                if (pos + 4 > len) { sys_free(scan); sys_free(pixels); return false; }
                u8 r = data[pos], g = data[pos + 1], b = data[pos + 2], e = data[pos + 3];
                pos += 4;
                if (r == 1 && g == 1 && b == 1 && x > 0) {
                    i32 count = (i32)((u32)e << rshift);
                    if (count <= 0 || x + count > w) { sys_free(scan); sys_free(pixels); return false; }
                    u8 pr = scan[x - 1];
                    u8 pg = scan[w + x - 1];
                    u8 pb = scan[2 * w + x - 1];
                    u8 pe = scan[3 * w + x - 1];
                    for (i32 k = 0; k < count; ++k, ++x) {
                        scan[x]         = pr;
                        scan[w + x]     = pg;
                        scan[2 * w + x] = pb;
                        scan[3 * w + x] = pe;
                    }
                    rshift += 8;
                } else {
                    scan[x]         = r;
                    scan[w + x]     = g;
                    scan[2 * w + x] = b;
                    scan[3 * w + x] = e;
                    ++x;
                    rshift = 0;
                }
            }
        }

        i32 dy = flip_y ? (h - 1 - y) : y;
        f32 *drow = pixels + (usize)dy * (usize)w * 3;
        for (i32 x = 0; x < w; ++x) {
            i32 dx = flip_x ? (w - 1 - x) : x;
            f32 sc = exp_lut[scan[3 * w + x]];
            drow[dx * 3 + 0] = (f32)scan[x] * sc;
            drow[dx * 3 + 1] = (f32)scan[w + x] * sc;
            drow[dx * 3 + 2] = (f32)scan[2 * w + x] * sc;
        }
    }

    sys_free(scan);

    out->width      = w;
    out->height     = h;
    out->n_channels = 3;
    out->fmt        = CIMG_FMT_FLOAT;
    out->colorspace = CIMG_CS_SRGB;
    out->has_alpha  = false;
    out->pixels_f32 = pixels;
    out->data_x0    = 0;
    out->data_y0    = 0;
    out->data_x1    = w;
    out->data_y1    = h;
    out->full_w     = w;
    out->full_h     = h;
    return true;
}

// ============================================================================
// Unified Auto-Dispatcher: c_image_read / c_image_write
// ============================================================================

static bool image_read_impl(const char *path, CImgEncoding enc, f32 gamma, bool compact, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!path)
        return false;

    usize sz = 0;
    bool is_mmap = false;
    u8 *data = sys_mmap_file(path, &sz, &is_mmap);
    if (!data || sz == 0) {
        if (data)
            sys_munmap_file(data, sz, is_mmap);
        return false;
    }

    bool ok = false;
    // Dispatch by magic bytes first
    if (sz >= 8 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47 &&
        data[4] == 0x0D && data[5] == 0x0A && data[6] == 0x1A && data[7] == 0x0A) {
        ok = compact ? c_png_read_mem_u8(data, sz, enc, gamma, out)
                     : c_png_read_mem(data, sz, enc, gamma, out);
    } else if (sz >= 4 && data[0] == 0x76 && data[1] == 0x2F && data[2] == 0x31 && data[3] == 0x01) {
        ok = c_exr_read_mem(data, sz, out);
    } else if (sz >= 4 && memcmp(data, "qoif", 4) == 0) {
        ok = c_qoi_read_mem_gamma(data, sz, enc, gamma, out);
    } else if (sz >= 3 && data[0] == 'P' && (data[1] == 'F' || data[1] == 'f') && is_ws(data[2])) {
        ok = c_pfm_read_mem(data, sz, out);
    } else if ((sz >= 10 && memcmp(data, "#?RADIANCE", 10) == 0) ||
               (sz >= 6 && memcmp(data, "#?RGBE", 6) == 0)) {
        ok = c_hdr_read_mem(data, sz, out);
    } else if (ends_with_ci(path, ".tga")) {
        ok = c_tga_read_mem_gamma(data, sz, enc, gamma, out);
    } else if (ends_with_ci(path, ".png")) {
        ok = compact ? c_png_read_mem_u8(data, sz, enc, gamma, out)
                     : c_png_read_mem(data, sz, enc, gamma, out);
    } else if (ends_with_ci(path, ".exr")) {
        ok = c_exr_read_mem(data, sz, out);
    } else if (ends_with_ci(path, ".pfm")) {
        ok = c_pfm_read_mem(data, sz, out);
    } else if (ends_with_ci(path, ".qoi")) {
        ok = c_qoi_read_mem_gamma(data, sz, enc, gamma, out);
    } else if (ends_with_ci(path, ".hdr") || ends_with_ci(path, ".pic")) {
        ok = c_hdr_read_mem(data, sz, out);
    } else {
        // Last resort: try TGA
        ok = c_tga_read_mem_gamma(data, sz, enc, gamma, out);
    }

    sys_munmap_file(data, sz, is_mmap);
    return ok;
}

bool c_image_read(const char *path, CImgEncoding enc, f32 gamma, CImage *out) {
    return image_read_impl(path, enc, gamma, false, out);
}

bool c_image_read_compact(const char *path, CImgEncoding enc, f32 gamma, CImage *out) {
    return image_read_impl(path, enc, gamma, true, out);
}

bool c_image_write(const char *path, const CImage *img) {
    if (!path || !img)
        return false;
    if (ends_with_ci(path, ".exr"))
        return c_exr_write(path, img, img->fmt == CIMG_FMT_HALF);
    if (ends_with_ci(path, ".png"))
        return c_png_write(path, img);
    if (ends_with_ci(path, ".pfm"))
        return c_pfm_write(path, img);
    if (ends_with_ci(path, ".qoi"))
        return c_qoi_write(path, img);
    return false;
}
