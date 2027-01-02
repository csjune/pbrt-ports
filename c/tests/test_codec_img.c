// c/tests/test_codec_img.c — Zero-CRT unit + real-asset test suite for deflate/PNG/PFM/QOI/TGA/HDR/EXR/Ptex.

#include "codec/codec.h"
#include "codec/exr_output.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/test_harness.h"
#include "sys/thread.h"

static bool g_keep_tmp = false;

static void compute_channel_avgs(const CImage *img, f64 avgs[4]) {
    for (i32 c = 0; c < 4; ++c) avgs[c] = 0.0;
    usize npix = (usize)img->width * (usize)img->height;
    i32 nc = img->n_channels < 4 ? img->n_channels : 4;
    for (usize i = 0; i < npix; ++i) {
        const f32 *p = img->pixels_f32 + i * (usize)img->n_channels;
        for (i32 c = 0; c < nc; ++c)
            avgs[c] += (f64)p[c];
    }
    for (i32 c = 0; c < nc; ++c)
        avgs[c] /= (f64)npix;
}

static void be32_put(u8 *p, u32 v) {
    p[0] = (u8)(v >> 24); p[1] = (u8)(v >> 16); p[2] = (u8)(v >> 8); p[3] = (u8)v;
}

// ============================================================================
// 1. CRC32 & Adler32
// ============================================================================

static void test_crc_adler(void) {
    const u8 *s1 = (const u8 *)"123456789";
    u32 crc = c_crc32(0u, s1, 9);
    EXPECT_EQ_I64(crc, 0xCBF43926u);
    // Incremental streaming CRC
    u32 crc_part = c_crc32(0u, s1, 4);
    crc_part = c_crc32(crc_part, s1 + 4, 5);
    EXPECT_EQ_I64(crc_part, 0xCBF43926u);

    const u8 *s2 = (const u8 *)"Wikipedia";
    u32 ad = c_adler32(1u, s2, 9);
    EXPECT_EQ_I64(ad, 0x11E60398u);
    u32 ad_part = c_adler32(1u, s2, 4);
    ad_part = c_adler32(ad_part, s2 + 4, 5);
    EXPECT_EQ_I64(ad_part, 0x11E60398u);
    EXPECT_EQ_I64(c_adler32(1u, s2, 0), 1u);
}

// ============================================================================
// 2. Deflate / Zlib / Gzip
// ============================================================================

static void test_deflate_zlib_gzip(void) {
    // Empty input
    usize clen = 0, dlen = 0;
    u8 *z0 = c_zlib_compress((const u8 *)"", 0, &clen, 6);
    EXPECT_TRUE(z0 != nullptr && clen >= 6);
    u8 *u0 = c_zlib_decompress(z0, clen, &dlen);
    EXPECT_TRUE(u0 != nullptr && dlen == 0);
    sys_free(z0);
    sys_free(u0);

    // Repetitive text (>64 KiB, tests multi-block & LZ77 backreferences)
    usize n1 = 80000;
    u8 *pat = (u8 *)sys_alloc(n1);
    const char *phrase = "The quick brown fox jumps over the lazy dog! 0123456789 ";
    usize plen = strlen(phrase);
    for (usize i = 0; i < n1; ++i)
        pat[i] = (u8)phrase[i % plen];

    for (i32 lvl = 0; lvl <= 6; lvl += 6) {
        u8 *raw_c = c_deflate_raw(pat, n1, &clen, lvl);
        EXPECT_TRUE(raw_c != nullptr);
        if (lvl == 6) EXPECT_TRUE(clen < n1 / 5);
        u8 *raw_d = c_inflate_raw(raw_c, clen, &dlen, 0);
        EXPECT_TRUE(raw_d != nullptr && dlen == n1 && memcmp(raw_d, pat, n1) == 0);
        // _into fast path
        u8 *into_buf = (u8 *)sys_alloc(n1);
        isize r = c_inflate_raw_into(raw_c, clen, into_buf, n1);
        EXPECT_EQ_I64(r, (i64)n1);
        EXPECT_TRUE(memcmp(into_buf, pat, n1) == 0);
        // Buffer too small -> error
        EXPECT_EQ_I64(c_inflate_raw_into(raw_c, clen, into_buf, n1 - 1), -1);
        sys_free(into_buf);
        sys_free(raw_c);
        sys_free(raw_d);
    }

    // Zlib roundtrip + corrupt Adler32 rejection
    u8 *zc = c_zlib_compress(pat, n1, &clen, 6);
    EXPECT_TRUE(zc != nullptr);
    u8 *zd = c_zlib_decompress(zc, clen, &dlen);
    EXPECT_TRUE(zd != nullptr && dlen == n1 && memcmp(zd, pat, n1) == 0);
    zc[clen - 1] ^= 0xFFu; // corrupt Adler32
    EXPECT_TRUE(c_zlib_decompress(zc, clen, &dlen) == nullptr);
    sys_free(zc);
    sys_free(zd);

    // Zlib FDICT=1 preset dictionary rejection (valid header FCHECK: (0x78<<8 | 0xBB) % 31 == 0)
    const u8 fdict_stream[10] = { 0x78u, 0xBBu, 0, 0, 0, 0, 0x03u, 0x00u, 0, 1 };
    u8 fdict_out[8] = {};
    EXPECT_TRUE(c_zlib_decompress(fdict_stream, sizeof(fdict_stream), &dlen) == nullptr);
    EXPECT_EQ_I64(c_zlib_decompress_into(fdict_stream, sizeof(fdict_stream), fdict_out, sizeof(fdict_out)), -1);

    // Pseudo-random incompressible buffer (tests stored fallback)
    usize n2 = 70000;
    u8 *rnd = (u8 *)sys_alloc(n2);
    u64 state = 0x123456789ABCDEF0ull;
    for (usize i = 0; i < n2; ++i) {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        rnd[i] = (u8)(state >> 56);
    }
    u8 *rz = c_zlib_compress(rnd, n2, &clen, 6);
    EXPECT_TRUE(rz != nullptr);
    u8 *rd = (u8 *)sys_alloc(n2);
    EXPECT_EQ_I64(c_zlib_decompress_into(rz, clen, rd, n2), (i64)n2);
    EXPECT_TRUE(memcmp(rd, rnd, n2) == 0);
    sys_free(rz);
    sys_free(rd);

    // Gzip single + concatenated multi-member stream
    usize g1len = 0, g2len = 0;
    u8 *g1 = c_gzip_compress((const u8 *)"Hello ", 6, &g1len, 6);
    u8 *g2 = c_gzip_compress((const u8 *)"Gzip World!", 11, &g2len, 6);
    EXPECT_TRUE(g1 != nullptr && g2 != nullptr);
    u8 *gcat = (u8 *)sys_alloc(g1len + g2len);
    memcpy(gcat, g1, g1len);
    memcpy(gcat + g1len, g2, g2len);
    u8 *gout = c_gzip_decompress(gcat, g1len + g2len, &dlen);
    EXPECT_TRUE(gout != nullptr && dlen == 17 && memcmp(gout, "Hello Gzip World!", 17) == 0);
    gcat[g1len + g2len - 5] ^= 0x01u; // corrupt CRC32
    EXPECT_TRUE(c_gzip_decompress(gcat, g1len + g2len, &dlen) == nullptr);

    sys_free(g1);
    sys_free(g2);
    sys_free(gcat);
    sys_free(gout);
    sys_free(rnd);
    sys_free(pat);
}

// ============================================================================
// 3. Synthetic PNG Builder (all color types, bit depths, filters, Adam7)
// ============================================================================

static u8 *build_test_png(u32 w, u32 h, u8 bd, u8 ct, u8 interlace,
                          const u8 *raw_scanlines, usize raw_len,
                          const u8 *plte, usize plte_len,
                          const u8 *trns, usize trns_len,
                          usize *out_len) {
    usize zlen = 0;
    u8 *z = c_zlib_compress(raw_scanlines, raw_len, &zlen, 6);
    if (!z) return nullptr;

    usize cap = 8 + 25 + (plte ? 12 + plte_len : 0) + (trns ? 12 + trns_len : 0) + (12 + zlen) + 12;
    u8 *buf = (u8 *)sys_alloc(cap);
    static const u8 sig[8] = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    memcpy(buf, sig, 8);
    usize pos = 8;

    u8 ihdr[13];
    be32_put(ihdr + 0, w);
    be32_put(ihdr + 4, h);
    ihdr[8] = bd; ihdr[9] = ct; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = interlace;

    // IHDR
    be32_put(buf + pos, 13); memcpy(buf + pos + 4, "IHDR", 4); memcpy(buf + pos + 8, ihdr, 13);
    be32_put(buf + pos + 21, c_crc32(0u, buf + pos + 4, 17)); pos += 25;
    if (plte) {
        be32_put(buf + pos, (u32)plte_len); memcpy(buf + pos + 4, "PLTE", 4); memcpy(buf + pos + 8, plte, plte_len);
        be32_put(buf + pos + 8 + plte_len, c_crc32(0u, buf + pos + 4, 4 + plte_len)); pos += 12 + plte_len;
    }
    if (trns) {
        be32_put(buf + pos, (u32)trns_len); memcpy(buf + pos + 4, "tRNS", 4); memcpy(buf + pos + 8, trns, trns_len);
        be32_put(buf + pos + 8 + trns_len, c_crc32(0u, buf + pos + 4, 4 + trns_len)); pos += 12 + trns_len;
    }
    be32_put(buf + pos, (u32)zlen); memcpy(buf + pos + 4, "IDAT", 4); memcpy(buf + pos + 8, z, zlen);
    be32_put(buf + pos + 8 + zlen, c_crc32(0u, buf + pos + 4, 4 + zlen)); pos += 12 + zlen;
    be32_put(buf + pos, 0); memcpy(buf + pos + 4, "IEND", 4);
    be32_put(buf + pos + 8, c_crc32(0u, buf + pos + 4, 4)); pos += 12;

    sys_free(z);
    *out_len = pos;
    return buf;
}

static void test_png_synthetic_and_encodings(void) {
    // A. 8-bit RGBA linear alpha check: (128, 128, 128, 128)
    u8 raw_rgba[1 + 4] = { 0, 128, 128, 128, 128 };
    usize plen = 0;
    u8 *png = build_test_png(1, 1, 8, 6, 0, raw_rgba, sizeof(raw_rgba), nullptr, 0, nullptr, 0, &plen);
    CImage img = {};
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_AUTO, 0.0f, &img));
    EXPECT_EQ_I64(img.n_channels, 4);
    EXPECT_TRUE(img.has_alpha && img.alpha_linear && !img.texture_only_alpha);
    EXPECT_NEAR_F32(img.pixels_f32[0], 0.2158605f, 1e-5f); // sRGB 128/255 -> linear
    EXPECT_NEAR_F32(img.pixels_f32[3], 128.0f / 255.0f, 1e-6f); // alpha ALWAYS linear!
    c_image_free(&img);

    // Linear encoding
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    EXPECT_NEAR_F32(img.pixels_f32[0], 128.0f / 255.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[3], 128.0f / 255.0f, 1e-6f);
    c_image_free(&img);

    // Gamma encoding (gamma=2.0 -> color=(128/255)^2, alpha linear)
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_GAMMA, 2.0f, &img));
    f32 g_exp = (128.0f / 255.0f) * (128.0f / 255.0f);
    EXPECT_NEAR_F32(img.pixels_f32[0], g_exp, 1e-5f);
    EXPECT_NEAR_F32(img.pixels_f32[3], 128.0f / 255.0f, 1e-6f);
    c_image_free(&img);
    sys_free(png);

    // A 16-bit PNG becomes a Half source image before texture filtering.
    // The general-purpose decoder still exposes its full linear values.
    u8 raw_rgb16[] = { 0, 128, 0, 64, 0, 255, 255 };
    png = build_test_png(1, 1, 16, 2, 0, raw_rgb16, sizeof(raw_rgb16), nullptr, 0, nullptr, 0, &plen);
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    EXPECT_NEAR_F32(img.pixels_f32[0], 32768.f / 65535.f, 1e-7f);
    c_image_free(&img);
    EXPECT_TRUE(c_png_read_mem_u8(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    EXPECT_TRUE(img.fmt == CIMG_FMT_HALF && img.pixels_f32[0] == 0.5f);
    EXPECT_TRUE(img.pixels_f32[1] == 0.25f && img.pixels_f32[2] == 1.0f);
    c_image_free(&img);
    sys_free(png);

    // Source alpha 65534 rounds to one in binary16. Keep its original meaning.
    u8 raw_ya16[] = {0, 0x0f, 0xbd, 0xff, 0xfe};
    png = build_test_png(1, 1, 16, 4, 0, raw_ya16, sizeof(raw_ya16), nullptr, 0, nullptr, 0, &plen);
    EXPECT_TRUE(c_png_read_mem_u8(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    EXPECT_TRUE(img.source_nonopaque_alpha && img.pixels_f32[1] == 1.f);
    c_image_free(&img);
    // The f32 minimax sRGB curve puts 4029 on the low side of a half-ULP tie.
    EXPECT_TRUE(c_png_read_mem_u8(png, plen, CIMG_ENC_SRGB, 0.f, &img));
    EXPECT_TRUE(img.pixels_f32[0] == 0.005046844482421875f);
    c_image_free(&img);
    sys_free(png);

    // B. 8-bit GrayA (ct=4) linear alpha check: (128, 64)
    u8 raw_ga[1 + 2] = { 0, 128, 64 };
    png = build_test_png(1, 1, 8, 4, 0, raw_ga, sizeof(raw_ga), nullptr, 0, nullptr, 0, &plen);
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_SRGB, 0.0f, &img));
    EXPECT_EQ_I64(img.n_channels, 2);
    EXPECT_TRUE(img.has_alpha && img.alpha_linear && img.texture_only_alpha);
    EXPECT_NEAR_F32(img.pixels_f32[0], 0.2158605f, 1e-5f);
    EXPECT_NEAR_F32(img.pixels_f32[1], 64.0f / 255.0f, 1e-6f);
    c_image_free(&img);
    sys_free(png);

    // C. 4-bit Palette + tRNS (ct=3)
    u8 plte[12] = { 255, 0, 0,  0, 255, 0,  0, 0, 255,  128, 128, 128 };
    u8 trns[4]  = { 255, 128, 0, 64 };
    u8 raw_pal[1 + 2] = { 0, 0x01, 0x23 }; // 4 pixels: idx 0, 1, 2, 3
    png = build_test_png(4, 1, 4, 3, 0, raw_pal, sizeof(raw_pal), plte, 12, trns, 4, &plen);
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_AUTO, 0.0f, &img));
    EXPECT_EQ_I64(img.n_channels, 4);
    EXPECT_TRUE(img.texture_only_alpha);
    EXPECT_NEAR_F32(img.pixels_f32[0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[3], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[4 + 1], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[4 + 3], 128.0f / 255.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[8 + 2], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[8 + 3], 0.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[12 + 0], 0.2158605f, 1e-5f);
    EXPECT_NEAR_F32(img.pixels_f32[12 + 3], 64.0f / 255.0f, 1e-6f);
    c_image_free(&img);
    const u8 rgba[] = { 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 128, 128, 128, 64 };
    EXPECT_TRUE(c_png_read_mem_u8(png, plen, CIMG_ENC_SRGB, 0, &img));
    EXPECT_TRUE(img.n_channels == 4 && img.texture_only_alpha && img.pixels_u8 &&
                !memcmp(img.pixels_u8, rgba, sizeof(rgba)));
    c_image_free(&img);
    sys_free(png);

    // D. 1-bit Gray (ct=0): 8 pixels 10101100
    u8 raw_g1[1 + 1] = { 0, 0xAC };
    png = build_test_png(8, 1, 1, 0, 0, raw_g1, sizeof(raw_g1), nullptr, 0, nullptr, 0, &plen);
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    EXPECT_EQ_I64(img.n_channels, 1);
    EXPECT_NEAR_F32(img.pixels_f32[0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[1], 0.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[2], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[4], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[5], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(img.pixels_f32[7], 0.0f, 1e-6f);
    c_image_free(&img);
    sys_free(png);

    // E. All 5 scanline filters (None, Sub, Up, Avg, Paeth) on 5x5 RGB
    u8 orig[5][15];
    for (i32 y = 0; y < 5; ++y)
        for (i32 i = 0; i < 15; ++i)
            orig[y][i] = (u8)((y * 37 + i * 19 + 11) & 0xFF);
    u8 filt[5 * (1 + 15)];
    for (i32 y = 0; y < 5; ++y) {
        u8 ft = (u8)y; // 0, 1, 2, 3, 4
        u8 *dst = filt + y * 16;
        dst[0] = ft;
        for (i32 i = 0; i < 15; ++i) {
            u8 a = (i >= 3) ? orig[y][i - 3] : 0;
            u8 b = (y > 0) ? orig[y - 1][i] : 0;
            u8 c = (y > 0 && i >= 3) ? orig[y - 1][i - 3] : 0;
            u8 pred = 0;
            if (ft == 1) pred = a;
            else if (ft == 2) pred = b;
            else if (ft == 3) pred = (u8)(((u32)a + (u32)b) >> 1);
            else if (ft == 4) {
                i32 p = (i32)a + (i32)b - (i32)c;
                i32 pa = p - a; if (pa < 0) pa = -pa;
                i32 pb = p - b; if (pb < 0) pb = -pb;
                i32 pc = p - c; if (pc < 0) pc = -pc;
                pred = (pa <= pb && pa <= pc) ? a : ((pb <= pc) ? b : c);
            }
            dst[1 + i] = (u8)(orig[y][i] - pred);
        }
    }
    png = build_test_png(5, 5, 8, 2, 0, filt, sizeof(filt), nullptr, 0, nullptr, 0, &plen);
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    for (i32 y = 0; y < 5; ++y)
        for (i32 i = 0; i < 15; ++i)
            EXPECT_NEAR_F32(img.pixels_f32[y * 15 + i], (f32)orig[y][i] / 255.0f, 1e-6f);
    c_image_free(&img);
    sys_free(png);

    // F. Adam7 interlaced 11x9 RGBA
    constexpr i32 AW = 11, AH = 9;
    static const i32 ax0[7] = {0,4,0,2,0,1,0}, adx[7] = {8,8,4,4,2,2,1};
    static const i32 ay0[7] = {0,0,4,0,2,0,1}, ady[7] = {8,8,8,4,4,2,2};
    u8 a_raw[2048];
    usize a_pos = 0;
    for (i32 p = 0; p < 7; ++p) {
        if (AW <= ax0[p] || AH <= ay0[p]) continue;
        i32 pw = (AW - 1 - ax0[p]) / adx[p] + 1;
        i32 ph = (AH - 1 - ay0[p]) / ady[p] + 1;
        for (i32 py = 0; py < ph; ++py) {
            a_raw[a_pos++] = 0; // None filter
            for (i32 px = 0; px < pw; ++px) {
                i32 x = ax0[p] + px * adx[p];
                i32 y = ay0[p] + py * ady[p];
                a_raw[a_pos++] = (u8)(x * 20);
                a_raw[a_pos++] = (u8)(y * 25);
                a_raw[a_pos++] = (u8)((x + y) * 10);
                a_raw[a_pos++] = (u8)(100 + x * 10);
            }
        }
    }
    png = build_test_png(AW, AH, 8, 6, 1, a_raw, a_pos, nullptr, 0, nullptr, 0, &plen);
    EXPECT_TRUE(c_png_read_mem(png, plen, CIMG_ENC_LINEAR, 0.0f, &img));
    EXPECT_EQ_I64(img.width, AW);
    EXPECT_EQ_I64(img.height, AH);
    for (i32 y = 0; y < AH; ++y) {
        for (i32 x = 0; x < AW; ++x) {
            const f32 *p = img.pixels_f32 + (y * AW + x) * 4;
            EXPECT_NEAR_F32(p[0], (f32)(x * 20) / 255.0f, 1e-6f);
            EXPECT_NEAR_F32(p[1], (f32)(y * 25) / 255.0f, 1e-6f);
            EXPECT_NEAR_F32(p[2], (f32)((x + y) * 10) / 255.0f, 1e-6f);
            EXPECT_NEAR_F32(p[3], (f32)(100 + x * 10) / 255.0f, 1e-6f);
        }
    }

    // G. c_png_write -> c_image_read roundtrip (also leave in /tmp if --keep-tmp)
    const char *tmp_png = "build/test_tmp/pbrt_c_test_out.png";
    // Convert to clean sRGB-roundtrippable gradient
    for (i32 y = 0; y < AH; ++y) {
        for (i32 x = 0; x < AW; ++x) {
            f32 *p = img.pixels_f32 + (y * AW + x) * 4;
            p[0] = (f32)x / (f32)(AW - 1);
            p[1] = (f32)y / (f32)(AH - 1);
            p[2] = 0.25f;
            p[3] = 0.5f;
        }
    }
    EXPECT_TRUE(c_png_write(tmp_png, &img));
    CImage img2 = {};
    EXPECT_TRUE(c_image_read(tmp_png, CIMG_ENC_AUTO, 0.0f, &img2));
    EXPECT_EQ_I64(img2.width, AW);
    EXPECT_EQ_I64(img2.height, AH);
    EXPECT_EQ_I64(img2.n_channels, 4);
    for (i32 i = 0; i < AW * AH; ++i) {
        EXPECT_NEAR_F32(img2.pixels_f32[i * 4 + 0], img.pixels_f32[i * 4 + 0], 5e-3f);
        EXPECT_NEAR_F32(img2.pixels_f32[i * 4 + 1], img.pixels_f32[i * 4 + 1], 5e-3f);
        EXPECT_NEAR_F32(img2.pixels_f32[i * 4 + 2], img.pixels_f32[i * 4 + 2], 5e-3f);
        EXPECT_NEAR_F32(img2.pixels_f32[i * 4 + 3], 0.5f, 3e-3f);
    }
    if (!g_keep_tmp)
        sys_unlink(tmp_png);
    c_image_free(&img2);
    c_image_free(&img);
    sys_free(png);
}

static void test_png_compact_adam7_transparency(void) {
    // A 3x3 image skips two Adam7 passes. Each two-bit gray sample is
    // (x+y) mod 4. The second row of pass 6 uses Paeth with an upper pixel.
    const u8 raw[] = { 0, 0x00, 0, 0x80, 0, 0x80, 0, 0x40, 4, 0x80, 0, 0x6c };
    const u8 trns[] = { 0, 2 };
    usize size = 0;
    u8 *png = build_test_png(3, 3, 2, 0, 1, raw, sizeof(raw), nullptr, 0, trns, sizeof(trns), &size);
    CImage img = {};
    EXPECT_TRUE(png && c_png_read_mem_u8(png, size, CIMG_ENC_LINEAR, 0, &img));
    sys_free(png);
    EXPECT_TRUE(img.width == 3 && img.height == 3 && img.n_channels == 2);
    EXPECT_TRUE(img.pixels_u8 && img.has_alpha && img.texture_only_alpha);
    if (img.pixels_u8 && img.width == 3 && img.height == 3 && img.n_channels == 2) {
        for (i32 i = 0; i < 9; ++i) {
            i32 level = (i / 3 + i % 3) % 4;
            EXPECT_EQ_I64(img.pixels_u8[2 * i], 85 * level);
            EXPECT_EQ_I64(img.pixels_u8[2 * i + 1], level == 2 ? 0 : 255);
        }
    }
    c_image_free(&img);
}

// ============================================================================
// 4. Real Scene PNGs (compared against upstream imgtool info)
// ============================================================================

static void test_png_real_scenes(void) {
    struct { const char *rel; i32 w, h, nc; f64 avg[4]; } cases[] = {
        { "barcelona-pavilion/textures/tree_leafs.png",
          1000, 710, 4, { 0.0552122, 0.108995, 0.016023, 0.420964 } },
        { "villa/textures/BeoCom.png",
          640, 640, 2, { 0.0153882, -1.0, 0.0, 0.0 } },
        { "zero-day/textures/clean-tech_03_2.png",
          1974, 1984, 3, { 0.0630175, 0.065887, 0.0695944, 0.0 } },
    };
    char path[512];
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        if (!test_scene_asset(path, sizeof(path), cases[i].rel))
            continue;
        CImage img = {};
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
        EXPECT_EQ_I64(img.width, cases[i].w);
        EXPECT_EQ_I64(img.height, cases[i].h);
        EXPECT_EQ_I64(img.n_channels, cases[i].nc);
        f64 avgs[4];
        compute_channel_avgs(&img, avgs);
        c_printf("    PNG %s: (%dx%d ch=%d) avg=(%.6f, %.6f, %.6f, %.6f)\n",
                 c_strrchr(cases[i].rel, '/') + 1, img.width, img.height, img.n_channels,
                 avgs[0], avgs[1], avgs[2], avgs[3]);
        for (i32 c = 0; c < cases[i].nc; ++c) {
            if (cases[i].avg[c] >= 0.0)
                EXPECT_NEAR_F64(avgs[c], cases[i].avg[c], 1e-4);
        }
        c_image_free(&img);
    }
}

// ============================================================================
// 5. PFM / QOI / TGA / HDR
// ============================================================================

static void test_pfm_qoi_tga_hdr(void) {
    // PFM roundtrip (RGB LE)
    CImage src = {};
    src.width = 4; src.height = 3; src.n_channels = 3; src.fmt = CIMG_FMT_FLOAT;
    src.pixels_f32 = (f32 *)sys_alloc(4 * 3 * 3 * sizeof(f32));
    for (i32 i = 0; i < 36; ++i) src.pixels_f32[i] = (f32)i * 0.25f;
    const char *tmp_pfm = "build/test_tmp/pbrt_c_test_out.pfm";
    EXPECT_TRUE(c_image_write(tmp_pfm, &src));
    CImage dst = {};
    EXPECT_TRUE(c_image_read(tmp_pfm, CIMG_ENC_AUTO, 0.0f, &dst));
    EXPECT_EQ_I64(dst.width, 4);
    EXPECT_EQ_I64(dst.height, 3);
    EXPECT_EQ_I64(dst.n_channels, 3);
    for (i32 i = 0; i < 36; ++i)
        EXPECT_NEAR_F32(dst.pixels_f32[i], src.pixels_f32[i], 1e-6f);
    sys_unlink(tmp_pfm);
    c_image_free(&dst);
    c_image_free(&src);

    // PFM Big-Endian grayscale with scale = 2.0
    u8 pfm_be[64];
    usize hlen = c_snprintf((char *)pfm_be, sizeof(pfm_be), "Pf\n2 1\n2.0\n");
    be32_put(pfm_be + hlen + 0, f32_to_u32(1.5f));
    be32_put(pfm_be + hlen + 4, f32_to_u32(3.0f));
    EXPECT_TRUE(c_pfm_read_mem(pfm_be, hlen + 8, &dst));
    EXPECT_EQ_I64(dst.n_channels, 1);
    EXPECT_NEAR_F32(dst.pixels_f32[0], 3.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[1], 6.0f, 1e-6f);
    c_image_free(&dst);

    // QOI RGBA roundtrip
    CImage qsrc = {};
    qsrc.width = 8; qsrc.height = 4; qsrc.n_channels = 4; qsrc.fmt = CIMG_FMT_U8;
    qsrc.pixels_f32 = (f32 *)sys_alloc(8 * 4 * 4 * sizeof(f32));
    for (i32 i = 0; i < 32; ++i) {
        qsrc.pixels_f32[i * 4 + 0] = (f32)(i % 8) / 7.0f;
        qsrc.pixels_f32[i * 4 + 1] = (f32)(i / 8) / 3.0f;
        qsrc.pixels_f32[i * 4 + 2] = 0.5f;
        qsrc.pixels_f32[i * 4 + 3] = (i & 1) ? 0.5f : 1.0f;
    }
    const char *tmp_qoi = "build/test_tmp/pbrt_c_test_out.qoi";
    EXPECT_TRUE(c_image_write(tmp_qoi, &qsrc));
    EXPECT_TRUE(c_image_read(tmp_qoi, CIMG_ENC_AUTO, 0.0f, &dst));
    EXPECT_EQ_I64(dst.width, 8);
    EXPECT_EQ_I64(dst.height, 4);
    EXPECT_EQ_I64(dst.n_channels, 4);
    for (i32 i = 0; i < 32; ++i) {
        EXPECT_NEAR_F32(dst.pixels_f32[i * 4 + 0], qsrc.pixels_f32[i * 4 + 0], 5e-3f);
        EXPECT_NEAR_F32(dst.pixels_f32[i * 4 + 3], qsrc.pixels_f32[i * 4 + 3], 3e-3f);
    }
    c_image_free(&dst);
    EXPECT_TRUE(c_image_read_compact(tmp_qoi, CIMG_ENC_AUTO, 0, &dst));
    EXPECT_TRUE(dst.pixels_u8 && !dst.pixels_f32 && dst.pixels_u8[7] == 128);
    c_image_free(&dst);
    sys_unlink(tmp_qoi);
    c_image_free(&qsrc);

    // TGA RLE 32-bit top-down (2x2)
    u8 tga[18 + 1 + 4 + 1 + 8] = {};
    tga[2] = 10; // RLE true-color
    tga[12] = 2; tga[14] = 2; // 2x2
    tga[16] = 32; tga[17] = 0x28; // top-down + 8 alpha bits
    // Packet 1: RLE run of 2 pixels BGRA = (0, 0, 255, 128) -> red with 0.5 linear alpha
    tga[18] = 0x81; tga[19] = 0; tga[20] = 0; tga[21] = 255; tga[22] = 128;
    // Packet 2: raw 2 pixels
    tga[23] = 0x01;
    tga[24] = 255; tga[25] = 0; tga[26] = 0; tga[27] = 255; // blue
    tga[28] = 0; tga[29] = 255; tga[30] = 0; tga[31] = 64;  // green
    EXPECT_TRUE(c_tga_read_mem(tga, sizeof(tga), CIMG_ENC_SRGB, &dst));
    EXPECT_EQ_I64(dst.n_channels, 4);
    EXPECT_NEAR_F32(dst.pixels_f32[0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[3], 128.0f / 255.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[8 + 2], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[12 + 1], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[12 + 3], 64.0f / 255.0f, 1e-6f);
    c_image_free(&dst);

    const char *tmp_tga = "build/test_tmp/pbrt_c_test_out.tga";
    EXPECT_TRUE(sys_write_entire_file(tmp_tga, tga, sizeof(tga)));
    EXPECT_TRUE(c_image_read_compact(tmp_tga, CIMG_ENC_AUTO, 0, &dst));
    EXPECT_TRUE(dst.texture_only_alpha);
    EXPECT_TRUE(dst.pixels_u8 && !dst.pixels_f32 && dst.pixels_u8[3] == 128 && dst.pixels_u8[15] == 64);
    c_image_free(&dst);
    sys_unlink(tmp_tga);

    // Radiance HDR (new-style RLE, 8x1 with EXPOSURE=2.0)
    u8 hdr[256];
    usize hp = c_snprintf((char *)hdr, sizeof(hdr),
                          "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\nEXPOSURE=2.0\n\n-Y 1 +X 8\n");
    hdr[hp++] = 2; hdr[hp++] = 2; hdr[hp++] = 0; hdr[hp++] = 8;
    // 4 channels R=128, G=64, B=32, E=130 -> 2^(130-136) = 1/64; / exposure(2) = 1/128
    hdr[hp++] = 128 + 8; hdr[hp++] = 128;
    hdr[hp++] = 128 + 8; hdr[hp++] = 64;
    hdr[hp++] = 128 + 8; hdr[hp++] = 32;
    hdr[hp++] = 128 + 8; hdr[hp++] = 130;
    EXPECT_TRUE(c_hdr_read_mem(hdr, hp, &dst));
    EXPECT_EQ_I64(dst.width, 8);
    EXPECT_EQ_I64(dst.height, 1);
    EXPECT_NEAR_F32(dst.pixels_f32[0], 128.0f / 128.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[1], 64.0f / 128.0f, 1e-6f);
    EXPECT_NEAR_F32(dst.pixels_f32[2], 32.0f / 128.0f, 1e-6f);
    c_image_free(&dst);
}

// ============================================================================
// 6. OpenEXR All Compressions, Tiled, B44/YCA, PXR24, Negative Tests
// ============================================================================

static void test_exr_dwa_idct_order(void) {
    // The two inverse DCT passes round differently before the half lookup.
    // The CRCs cover all interleaved little-endian float samples decoded by
    // OpenEXR, including differences too small to affect a channel mean.
    const struct {
        const char *path;
        i32 w, h, x, y;
        f32 expected;
        u32 crc;
    } cases[] = {
        { "../cs/tests/Pbrt.Tests/Data/dwaa-idct.exr", 8, 8, 5, 6, 0.845703125f, 0xb59a8329u },
        { "../cs/tests/Pbrt.Tests/Data/dwab-y.exr", 70, 40, 29, 1, 44.25f, 0x595554d7u },
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        CImage img = {};
        bool ok = c_image_read(cases[i].path, CIMG_ENC_AUTO, 0.0f, &img);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        EXPECT_EQ_I64(img.width, cases[i].w);
        EXPECT_EQ_I64(img.height, cases[i].h);
        EXPECT_EQ_I64(img.n_channels, 1);
        EXPECT_TRUE(img.pixels_f32 != nullptr);
        if (img.width == cases[i].w && img.height == cases[i].h &&
            img.n_channels == 1 && img.pixels_f32) {
            EXPECT_NEAR_F32(img.pixels_f32[cases[i].y * img.width + cases[i].x],
                            cases[i].expected, 0.0f);
            EXPECT_EQ_I64(c_crc32(0, (const u8 *)img.pixels_f32,
                                  (usize)img.width * (usize)img.height * sizeof(f32)),
                          cases[i].crc);
        }
        c_image_free(&img);
    }
}

static void test_exr_piz_16_bit_wavelet(void) {
    // 18,000 distinct half words put the largest PIZ table index above 2^14.
    CImage img = {};
    EXPECT_TRUE(c_image_read("../cs/tests/Pbrt.Tests/Data/piz16.exr", CIMG_ENC_AUTO, 0, &img));
    bool valid = img.width == 1024 && img.height == 32 && img.n_channels == 1 && img.pixels_f32;
    EXPECT_TRUE(valid);
    if (valid) {
        i32 mismatches = 0;
        for (i32 i = 0; i < 1024 * 32; ++i)
            mismatches += img.pixels_f32[i] != half_to_f32((u16)(i % 18000));
        EXPECT_EQ_I64(mismatches, 0);
        EXPECT_EQ_I64(c_crc32(0, (const u8 *)img.pixels_f32, 1024 * 32 * sizeof(f32)),
                      0xac20d95au);
    }
    c_image_free(&img);
}

static void test_exr_all_compressions_and_tiled(void) {
    const char *exr_dir = "../v4o/src/ext/openexr/src/test/OpenEXRTest";
    const char *ll_dir  = "../ll/tests/data";

    // Lossless & DWA reference test EXRs (587x675 RGBA Half)
    struct { const char *dir; const char *name; f64 r, g, b, a; f64 tol; } tests[] = {
        { exr_dir, "comp_none.exr",    7.65408, 7.52633, 6.90476, 1.0, 1e-4 },
        { exr_dir, "comp_rle.exr",     7.65408, 7.52633, 6.90476, 1.0, 1e-4 },
        { exr_dir, "comp_zips.exr",    7.65408, 7.52633, 6.90476, 1.0, 1e-4 },
        { exr_dir, "comp_zip.exr",     7.65408, 7.52633, 6.90476, 1.0, 1e-4 },
        { ll_dir,  "comp_piz.exr",     7.65408, 7.52633, 6.90476, 1.0, 1e-4 },
        { ll_dir,  "comp_dwaa_v1.exr", 7.65408, 7.52546, 6.90264, 1.0, 1e-4 },
        { ll_dir,  "comp_dwaa_v2.exr", 7.65408, 7.52546, 6.90264, 1.0, 1e-4 },
        { exr_dir, "comp_dwab_v1.exr", 7.65408, 7.52546, 6.90264, 1.0, 2e-3 },
        { exr_dir, "comp_dwab_v2.exr", 7.65408, 7.52546, 6.90264, 1.0, 2e-3 },
    };

    char path[512];
    for (usize i = 0; i < ARRAY_LEN(tests); ++i) {
        c_snprintf(path, sizeof(path), "%s/%s", tests[i].dir, tests[i].name);
        if (tests[i].dir == exr_dir && !sys_file_exists(path))
            continue;
        CImage img = {};
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
        EXPECT_EQ_I64(img.width, 587);
        EXPECT_EQ_I64(img.height, 675);
        EXPECT_EQ_I64(img.n_channels, 4);
        EXPECT_TRUE(img.pixels_f32 != nullptr);
        if (img.width != 587 || img.height != 675 || img.n_channels != 4 || !img.pixels_f32) {
            c_image_free(&img);
            continue;
        }
        if (c_streq(tests[i].name, "comp_dwaa_v1.exr") ||
            c_streq(tests[i].name, "comp_dwaa_v2.exr")) {
            // Both DWAA versions contain the same RGBA data. The old IDCT
            // produced 346.5 instead of 348 here and still passed the means.
            EXPECT_NEAR_F32(img.pixels_f32[(89 * 587 + 107) * 4 + 2], 348.0f, 0.0f);
            EXPECT_EQ_I64(c_crc32(0, (const u8 *)img.pixels_f32, 587 * 675 * 4 * sizeof(f32)),
                          0xf22315adu);
        }
        f64 avgs[4];
        compute_channel_avgs(&img, avgs);
        c_printf("    EXR %-18s avg=(%.5f, %.5f, %.5f, %.5f)\n",
                 tests[i].name, avgs[0], avgs[1], avgs[2], avgs[3]);
        EXPECT_NEAR_F64(avgs[0], tests[i].r, tests[i].tol);
        EXPECT_NEAR_F64(avgs[1], tests[i].g, tests[i].tol);
        EXPECT_NEAR_F64(avgs[2], tests[i].b, tests[i].tol);
        EXPECT_NEAR_F64(avgs[3], tests[i].a, tests[i].tol);
        if (c_streq(tests[i].name, "comp_piz.exr"))
            EXPECT_EQ_I64(c_crc32(0, (const u8 *)img.pixels_f32, 587 * 675 * 4 * sizeof(f32)),
                          0x3026f5e9u);
        c_image_free(&img);
    }

    // Perceptually linear R and B, unmodified G, and partial blocks at both edges.
    {
        CImage img = {};
        EXPECT_TRUE(c_image_read("../cs/tests/Pbrt.Tests/Data/b44-plinear.exr", CIMG_ENC_AUTO, 0, &img));
        bool valid = img.width == 17 && img.height == 9 && img.n_channels == 3 && img.pixels_f32;
        EXPECT_TRUE(valid);
        if (valid) {
            EXPECT_TRUE(img.pixels_f32[0] == 9.3515625f && img.pixels_f32[1] == 10.953125f);
            EXPECT_TRUE(img.pixels_f32[17 * 9 * 3 - 1] == 72.125f);
            EXPECT_EQ_I64(c_crc32(0, (const u8 *)img.pixels_f32, 17 * 9 * 3 * sizeof(f32)),
                          0x271c0df5u);
        }
        c_image_free(&img);
    }

    // B44 + Y/RY/BY (2x2 chroma subsampled!) & B44 reference
    {
        c_snprintf(path, sizeof(path), "%s/comp_b44.exr", exr_dir);
        if (sys_file_exists(path)) {
            CImage img = {};
            EXPECT_TRUE(c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
            EXPECT_EQ_I64(img.width, 586);
            EXPECT_EQ_I64(img.height, 674);
            EXPECT_EQ_I64(img.n_channels, 3);
            f64 avgs[4];
            compute_channel_avgs(&img, avgs);
            c_printf("    EXR %-18s avg=(%.5f, %.5f, %.5f) [B44 + 2x2 Y/RY/BY]\n",
                     "comp_b44.exr", avgs[0], avgs[1], avgs[2]);
            EXPECT_NEAR_F64(avgs[0], 7.70426, 0.05);
            EXPECT_NEAR_F64(avgs[1], 7.53947, 0.05);
            EXPECT_NEAR_F64(avgs[2], 6.91057, 0.05);
            c_image_free(&img);
        }
    }

    // Tiled EXR (mixed HALF+FLOAT channels) & decreasing/increasing lineOrder EXRs
    {
        c_snprintf(path, sizeof(path), "%s/v1.7.test.tiled.exr", exr_dir);
        if (sys_file_exists(path)) {
            CImage img = {};
            EXPECT_TRUE(c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
            EXPECT_EQ_I64(img.width, 217);
            EXPECT_EQ_I64(img.height, 197);
            EXPECT_EQ_I64(img.n_channels, 2);
            f64 avgs[4];
            compute_channel_avgs(&img, avgs);
            c_printf("    EXR %-18s (%dx%d ch=%d) avg=(%.5f, %.5f)\n",
                     "v1.7.test.tiled.exr", img.width, img.height, img.n_channels, avgs[0], avgs[1]);
            EXPECT_NEAR_F64(avgs[0], 0.49999, 1e-3);
            EXPECT_NEAR_F64(avgs[1], 0.49999, 1e-3);
            c_image_free(&img);
        }
    }

    const char *lo_files[] = { "lineOrder_increasing.exr", "lineOrder_decreasing.exr" };
    for (usize i = 0; i < ARRAY_LEN(lo_files); ++i) {
        c_snprintf(path, sizeof(path), "%s/%s", exr_dir, lo_files[i]);
        if (!sys_file_exists(path))
            continue;
        CImage img = {};
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
        EXPECT_EQ_I64(img.width, 237);
        EXPECT_EQ_I64(img.height, 119);
        EXPECT_EQ_I64(img.n_channels, 4);
        // Check R, G, B averages match imgtool info (A has infs, skip A)
        f64 sr = 0.0, sg = 0.0, sb = 0.0;
        usize npix = (usize)img.width * (usize)img.height;
        for (usize k = 0; k < npix; ++k) {
            sr += img.pixels_f32[k * 4 + 0];
            sg += img.pixels_f32[k * 4 + 1];
            sb += img.pixels_f32[k * 4 + 2];
        }
        EXPECT_NEAR_F64(sr / (f64)npix, 4347.61, 0.05);
        EXPECT_NEAR_F64(sg / (f64)npix, 0.488562, 1e-4);
        EXPECT_NEAR_F64(sb / (f64)npix, 0.488771, 1e-4);
        c_image_free(&img);
    }

    // Synthetic B44A EXR (3-byte 0xfc flat-field block + p_linear=1 logTable)
    {
        u8 exr[512];
        usize p = 0;
        u32 magic = 0x01312F76u, ver = 2u;
        memcpy(exr + p, &magic, 4); p += 4;
        memcpy(exr + p, &ver, 4); p += 4;
        memcpy(exr + p, "channels", 9); p += 9; memcpy(exr + p, "chlist", 7); p += 7;
        u32 chsz = (2 + 16) + 1; memcpy(exr + p, &chsz, 4); p += 4;
        exr[p++] = 'Y'; exr[p++] = 0;
        i32 pt = 1; memcpy(exr + p, &pt, 4); p += 4; // HALF
        exr[p++] = 1; exr[p++] = 0; exr[p++] = 0; exr[p++] = 0; // p_linear = 1
        i32 one = 1; memcpy(exr + p, &one, 4); p += 4; memcpy(exr + p, &one, 4); p += 4;
        exr[p++] = 0;
        memcpy(exr + p, "compression", 12); p += 12; memcpy(exr + p, "compression", 12); p += 12;
        u32 u1 = 1; memcpy(exr + p, &u1, 4); p += 4; exr[p++] = 7; // B44A
        memcpy(exr + p, "dataWindow", 11); p += 11; memcpy(exr + p, "box2i", 6); p += 6;
        u32 bsz = 16; memcpy(exr + p, &bsz, 4); p += 4;
        i32 dw[4] = { 0, 0, 3, 3 }; memcpy(exr + p, dw, 16); p += 16; // 4x4
        exr[p++] = 0;
        u64 off = (u64)(p + 8); memcpy(exr + p, &off, 8); p += 8;
        // Flat 4x4 block: encoded value = exp(1.0 / 8.0) in half, sign-encoded for B44
        u16 h_exp = f32_to_half((f32)c_exp(1.0 / 8.0));
        u16 t0 = (h_exp & 0x8000u) ? (u16)~h_exp : (u16)(h_exp | 0x8000u);
        i32 yc = 0, psz = 3;
        memcpy(exr + p, &yc, 4); p += 4; memcpy(exr + p, &psz, 4); p += 4;
        exr[p++] = (u8)(t0 >> 8); exr[p++] = (u8)(t0 & 0xFFu); exr[p++] = 0xFCu;

        CImage img = {};
        EXPECT_TRUE(c_exr_read_mem(exr, p, &img));
        EXPECT_EQ_I64(img.width, 4);
        EXPECT_EQ_I64(img.height, 4);
        EXPECT_EQ_I64(img.n_channels, 1);
        for (i32 k = 0; k < 16; ++k)
            EXPECT_NEAR_F32(img.pixels_f32[k], 1.0f, 5e-3f);
        c_image_free(&img);
    }

    // Synthetic PXR24 EXR (UINT + HALF + FLOAT channels)
    {
        // Build minimal valid PXR24 EXR in memory (4x2, channels B=HALF, G=FLOAT, R=UINT)
        u8 exr[2048];
        usize p = 0;
        u32 magic = 0x01312F76u, ver = 2u;
        memcpy(exr + p, &magic, 4); p += 4;
        memcpy(exr + p, &ver, 4); p += 4;
        // channels
        const char *cn = "channels"; const char *ct = "chlist";
        memcpy(exr + p, cn, 9); p += 9; memcpy(exr + p, ct, 7); p += 7;
        u32 chsz = (2 + 16) * 3 + 1; memcpy(exr + p, &chsz, 4); p += 4;
        struct { char nm; i32 pt; } chs[3] = { {'B', 1}, {'G', 2}, {'R', 0} };
        for (i32 c = 0; c < 3; ++c) {
            exr[p++] = (u8)chs[c].nm; exr[p++] = 0;
            memcpy(exr + p, &chs[c].pt, 4); p += 4;
            memset(exr + p, 0, 4); p += 4;
            i32 one = 1; memcpy(exr + p, &one, 4); p += 4; memcpy(exr + p, &one, 4); p += 4;
        }
        exr[p++] = 0;
        // compression = PXR24 (5)
        memcpy(exr + p, "compression", 12); p += 12; memcpy(exr + p, "compression", 12); p += 12;
        u32 one_u = 1; memcpy(exr + p, &one_u, 4); p += 4; exr[p++] = 5;
        // dataWindow 4x2
        memcpy(exr + p, "dataWindow", 11); p += 11; memcpy(exr + p, "box2i", 6); p += 6;
        u32 bsz = 16; memcpy(exr + p, &bsz, 4); p += 4;
        i32 dw[4] = { 0, 0, 3, 1 }; memcpy(exr + p, dw, 16); p += 16;
        exr[p++] = 0; // end header

        u64 chunk_off = (u64)(p + 8);
        memcpy(exr + p, &chunk_off, 8); p += 8;
        // Encode 4x2 PXR24 payload: per scanline: B (2*4), G (3*4), R (4*4)
        u8 raw_pxr[2 * (8 + 12 + 16)];
        usize rp = 0;
        for (i32 y = 0; y < 2; ++y) {
            // B (HALF): values 1.0, 2.0, 3.0, 4.0
            u32 prev = 0;
            u8 b0[4], b1[4];
            for (i32 x = 0; x < 4; ++x) {
                u32 v = f32_to_half((f32)(x + 1 + y));
                u32 d = v - prev; prev = v;
                b0[x] = (u8)((d >> 8) & 0xFFu); b1[x] = (u8)(d & 0xFFu);
            }
            memcpy(raw_pxr + rp, b0, 4); rp += 4; memcpy(raw_pxr + rp, b1, 4); rp += 4;
            // G (FLOAT 24-bit): 0.5, 1.5, 2.5, 3.5
            prev = 0;
            u8 f0[4], f1[4], f2[4];
            for (i32 x = 0; x < 4; ++x) {
                u32 v = f32_to_u32((f32)x + 0.5f + (f32)y) & 0xFFFFFF00u;
                u32 d = v - prev; prev = v;
                f0[x] = (u8)(d >> 24); f1[x] = (u8)(d >> 16); f2[x] = (u8)(d >> 8);
            }
            memcpy(raw_pxr + rp, f0, 4); rp += 4; memcpy(raw_pxr + rp, f1, 4); rp += 4; memcpy(raw_pxr + rp, f2, 4); rp += 4;
            // R (UINT): 10, 20, 30, 40
            prev = 0;
            u8 u0[4], u1[4], u2[4], u3[4];
            for (i32 x = 0; x < 4; ++x) {
                u32 v = (u32)((x + 1) * 10 + y);
                u32 d = v - prev; prev = v;
                u0[x] = (u8)(d >> 24); u1[x] = (u8)(d >> 16); u2[x] = (u8)(d >> 8); u3[x] = (u8)d;
            }
            memcpy(raw_pxr + rp, u0, 4); rp += 4; memcpy(raw_pxr + rp, u1, 4); rp += 4;
            memcpy(raw_pxr + rp, u2, 4); rp += 4; memcpy(raw_pxr + rp, u3, 4); rp += 4;
        }
        usize zlen = 0;
        u8 *zb = c_zlib_compress(raw_pxr, rp, &zlen, 6);
        i32 yc = 0, psz = (i32)zlen;
        memcpy(exr + p, &yc, 4); p += 4;
        memcpy(exr + p, &psz, 4); p += 4;
        memcpy(exr + p, zb, zlen); p += zlen;
        sys_free(zb);

        CImage img = {};
        EXPECT_TRUE(c_exr_read_mem(exr, p, &img));
        EXPECT_EQ_I64(img.width, 4);
        EXPECT_EQ_I64(img.height, 2);
        EXPECT_EQ_I64(img.n_channels, 3);
        EXPECT_NEAR_F32(img.pixels_f32[0], 10.0f, 1e-5f); // R
        EXPECT_NEAR_F32(img.pixels_f32[1], 0.5f, 1e-5f);  // G
        EXPECT_NEAR_F32(img.pixels_f32[2], 1.0f, 1e-5f);  // B
        EXPECT_NEAR_F32(img.pixels_f32[7 * 3 + 0], 41.0f, 1e-5f);
        EXPECT_NEAR_F32(img.pixels_f32[7 * 3 + 1], 4.5f, 1e-5f);
        EXPECT_NEAR_F32(img.pixels_f32[7 * 3 + 2], 5.0f, 1e-5f);
        c_image_free(&img);
    }

    // Negative / corrupt EXR safety checks
    struct { const char *dir; const char *name; } bad_files[] = {
        { ll_dir,  "invalid.exr" },
        { ll_dir,  "comp_bad_bounds_piz.exr" },
        { ll_dir,  "comp_bad_pos_bounds_pxr24.exr" },
        { ll_dir,  "comp_early_eof_piz.exr" },
        { exr_dir, "tiled.exr" },
        { exr_dir, "scanline_with_tiledimage_type.exr" },
        { exr_dir, "tiled_with_scanlineimage_type.exr" },
    };
    for (usize i = 0; i < ARRAY_LEN(bad_files); ++i) {
        c_snprintf(path, sizeof(path), "%s/%s", bad_files[i].dir, bad_files[i].name);
        CImage img = {};
        EXPECT_TRUE(!c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
        c_image_free(&img);
    }
}

// ============================================================================
// 7. Real Scene EXRs (verified against upstream imgtool info < 1e-4)
// ============================================================================

static void test_exr_real_scenes(void) {
    struct {
        const char    *rel;
        i32            w, h, nc;
        CImgColorSpace cs;
        f64            avg[4];
    } cases[] = {
        { "hair/textures/sunflowers_equiarea_blurred.exr",      2048, 2048, 3, CIMG_CS_SRGB,       { 0.724426,  0.642499,  0.450786,  0.0 } },
        { "bistro/textures/sky.exr",                            1024, 1024, 3, CIMG_CS_ACES2065_1, { 0.134196,  0.136489,  0.160550,  0.0 } },
        { "barcelona-pavilion/textures/night.exr",              2048, 2048, 4, CIMG_CS_SRGB,       { 0.0304063, 0.0185145, 0.0149347, 1.0 } },
        { "barcelona-pavilion/textures/sky.exr",                2048, 2048, 4, CIMG_CS_SRGB,       { 0.109835,  0.147592,  0.165003,  1.0 } },
        { "bmw-m6/textures/sunflowers_equiarea.exr",            2048, 2048, 3, CIMG_CS_SRGB,       { 0.724443,  0.642517,  0.450795,  0.0 } },
        { "sanmiguel/textures/sky.exr",                          512,  512, 3, CIMG_CS_ACES2065_1, { 0.145118,  0.144471,  0.158984,  0.0 } },
        { "sssdragon/textures/small_rural_road_equiarea.exr",   2048, 2048, 3, CIMG_CS_SRGB,       { 0.412332,  0.427778,  0.489850,  0.0 } },
        { "explosion/textures/sky.exr",                         2048, 2048, 3, CIMG_CS_ACES2065_1, { 0.157516,  0.158707,  0.177492,  0.0 } },
        { "landscape/textures/qwantani_puresky_4k_equiarea.exr",4096, 4096, 4, CIMG_CS_SRGB,       { 0.408305,  0.470462,  0.574029,  1.0 } },
        { "landscape/textures/environment_Reflection.exr",       512,  512, 3, CIMG_CS_SRGB,       { 0.213051,  0.220140,  0.254233,  0.0 } },
        { "ganesha/textures/ganesha.exr",                       3280, 3458, 3, CIMG_CS_SRGB,       { 0.077087,  0.039664,  0.0375484, 0.0 } },
        { "kroken/textures/Wall_Plaster_Bump-scaled0.1.exr",    2000, 2000, 3, CIMG_CS_SRGB,       { 0.472500,  0.472246,  0.998316,  0.0 } },
        { "bunny-fur/textures/abandoned_tank_farm_03_4k.exr",   4096, 4096, 3, CIMG_CS_SRGB,       { 0.613408,  0.600315,  0.573926,  0.0 } },
        { "villa/textures/sky.exr",                             2048, 2048, 3, CIMG_CS_ACES2065_1, { 0.0901758, 0.0869173, 0.0736398, 0.0 } },
        { "villa/textures/skylight-day.exr",                    2048, 1024, 3, CIMG_CS_SRGB,       { 0.236627,  0.436443,  0.686278,  0.0 } },
        { "sportscar/textures/sky.exr",                          512,  512, 3, CIMG_CS_ACES2065_1, { 0.145118,  0.144471,  0.158984,  0.0 } },
        { "transparent-machines/textures/sky.exr",              2048, 2048, 4, CIMG_CS_SRGB,       { 0.109973,  0.157610,  0.183329,  1.0 } },
    };

    char path[512];
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        if (!test_scene_asset(path, sizeof(path), cases[i].rel))
            continue;
        CImage img = {};
        f64 t0 = sys_time_sec();
        EXPECT_TRUE(c_image_read(path, CIMG_ENC_AUTO, 0.0f, &img));
        f64 dt_ms = (sys_time_sec() - t0) * 1000.0;
        EXPECT_EQ_I64(img.width, cases[i].w);
        EXPECT_EQ_I64(img.height, cases[i].h);
        EXPECT_EQ_I64(img.n_channels, cases[i].nc);
        EXPECT_EQ_I64(img.colorspace, cases[i].cs);
        f64 avgs[4];
        compute_channel_avgs(&img, avgs);
        c_printf("    EXR %-46s cs=%d (%.1fms) avg=(%.6f, %.6f, %.6f%s%.6f)\n",
                 cases[i].rel, (i32)img.colorspace, dt_ms,
                 avgs[0], avgs[1], avgs[2], img.n_channels == 4 ? ", " : " | ",
                 img.n_channels == 4 ? avgs[3] : 0.0);
        for (i32 c = 0; c < cases[i].nc; ++c)
            EXPECT_NEAR_F64(avgs[c], cases[i].avg[c], 1e-4);
        c_image_free(&img);
    }

    // Write Half & Float EXR (with ACES2065_1 + metadata) and roundtrip read
    CImage wimg = {};
    wimg.width = 64; wimg.height = 48; wimg.n_channels = 4;
    wimg.fmt = CIMG_FMT_FLOAT; wimg.colorspace = CIMG_CS_ACES2065_1;
    wimg.has_alpha = true; wimg.alpha_linear = true;
    wimg.render_time_sec = 12.5f; wimg.spp = 64;
    wimg.pixels_f32 = (f32 *)sys_alloc(64 * 48 * 4 * sizeof(f32));
    for (i32 y = 0; y < 48; ++y) {
        for (i32 x = 0; x < 64; ++x) {
            f32 *p = wimg.pixels_f32 + (y * 64 + x) * 4;
            p[0] = (f32)x * 0.125f;
            p[1] = (f32)y * 0.25f;
            p[2] = 0.5f + (f32)(x + y) * 0.01f;
            p[3] = 1.0f;
        }
    }

    const char *tmp_exr_f = "build/test_tmp/pbrt_c_test_out_float.exr";
    const char *tmp_exr_h = "build/test_tmp/pbrt_c_test_out_half.exr";
    EXPECT_TRUE(c_exr_write(tmp_exr_f, &wimg, false));
    EXPECT_TRUE(c_exr_write(tmp_exr_h, &wimg, true));

    CImage rf = {}, rh = {};
    EXPECT_TRUE(c_image_read(tmp_exr_f, CIMG_ENC_AUTO, 0.0f, &rf));
    EXPECT_EQ_I64(rf.width, 64); EXPECT_EQ_I64(rf.height, 48); EXPECT_EQ_I64(rf.n_channels, 4);
    EXPECT_EQ_I64(rf.colorspace, CIMG_CS_ACES2065_1);
    EXPECT_NEAR_F32(rf.render_time_sec, 12.5f, 1e-6f);
    EXPECT_EQ_I64(rf.spp, 64);
    for (i32 i = 0; i < 64 * 48 * 4; ++i)
        EXPECT_NEAR_F32(rf.pixels_f32[i], wimg.pixels_f32[i], 1e-6f);

    EXPECT_TRUE(c_image_read(tmp_exr_h, CIMG_ENC_AUTO, 0.0f, &rh));
    EXPECT_EQ_I64(rh.fmt, CIMG_FMT_HALF);
    EXPECT_EQ_I64(rh.colorspace, CIMG_CS_ACES2065_1);
    for (i32 i = 0; i < 64 * 48 * 4; ++i)
        EXPECT_NEAR_F32(rh.pixels_f32[i], wimg.pixels_f32[i], 1e-2f);

    if (!g_keep_tmp) {
        sys_unlink(tmp_exr_f);
        sys_unlink(tmp_exr_h);
    }
    c_image_free(&rf);
    c_image_free(&rh);
    c_image_free(&wimg);
}

// ============================================================================
// 8. Ptex Real Asset + Filtering Verification
// ============================================================================

// Single-channel reference samples from v4 PtexFilter::f_bspline, without mip interpolation.
static void expect_ptex_gray(CPtexTexture *ptx, i32 face, f32 u, f32 v,
                             f32 dudx, f32 dvdx, f32 dudy, f32 dvdy, f32 expected) {
    f32 rgba[4];
    c_ptex_eval(ptx, face, u, v, dudx, dvdx, dudy, dvdy, rgba);
    EXPECT_NEAR_F32(rgba[0], expected, 2e-7f);
    EXPECT_TRUE(rgba[1] == rgba[0] && rgba[2] == rgba[0] && rgba[3] == 1);
}

static void test_ptex(void) {
    const char *ptx_path = "../ll/tests/data/test.ptx";
    CPtexTexture *ptx = c_ptex_open(ptx_path);
    EXPECT_TRUE(ptx != nullptr);
    EXPECT_EQ_I64(c_ptex_num_faces(ptx), 4);
    EXPECT_EQ_I64(c_ptex_num_channels(ptx), 3);

    f32 rgba[4];
    // Exact upstream libPtex.a f_bspline (lerp=false, sharpness=0) references on test.ptx
    // Exact texel centers (16x16 face 0): (0,0) and (8,8)
    c_ptex_eval(ptx, 0, 0.5f / 16.0f, 0.5f / 16.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.11579859f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.30995369f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.57598805f, 1e-5f);

    c_ptex_eval(ptx, 0, 8.5f / 16.0f, 8.5f / 16.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.25000000f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.53333336f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.86410499f, 1e-5f);

    // Face 3 texel (15, 15)
    c_ptex_eval(ptx, 3, 15.5f / 16.0f, 15.5f / 16.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.95295143f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.71504629f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.37316090f, 1e-5f);

    // Filtered footprints (iso 0.25, aniso, full, edge, corner, face 1, full 0.5)
    c_ptex_eval(ptx, 0, 0.5f, 0.5f, 0.25f, 0.0f, 0.0f, 0.25f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.23437499f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51250005f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.56160372f, 1e-5f);

    c_ptex_eval(ptx, 0, 0.5f, 0.5f, 0.25f, 0.0f, 0.0f, 0.0625f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.23437499f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51249999f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.64580292f, 1e-5f);

    c_ptex_eval(ptx, 0, 0.5f, 0.5f, 1.0f, 0.0f, 0.0f, 1.0f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.23437500f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51249975f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.51371461f, 1e-5f);
    EXPECT_NEAR_F32(rgba[3], 1.0f, 1e-6f);

    c_ptex_eval(ptx, 0, 0.0f, 0.5f, 0.05f, 0.0f, 0.0f, 0.05f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.00065104f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51249999f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.27815783f, 1e-5f);

    c_ptex_eval(ptx, 0, 1.0f, 1.0f, 0.05f, 0.0f, 0.0f, 0.05f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.53404945f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51293403f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.83193338f, 1e-5f);

    c_ptex_eval(ptx, 1, 0.5f, 0.5f, 0.25f, 0.0f, 0.0f, 0.25f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.43437499f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51250005f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.56497675f, 1e-5f);

    c_ptex_eval(ptx, 0, 0.5f, 0.5f, 0.5f, 0.0f, 0.0f, 0.5f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.23437500f, 1e-5f);
    EXPECT_NEAR_F32(rgba[1], 0.51249999f, 1e-5f);
    EXPECT_NEAR_F32(rgba[2], 0.51371437f, 1e-5f);

    // A quarter-turn connects face 0's bottom edge to face 1's right edge.
    const f32 seam[3] = {0.4196614623f, 0.3987847269f, 0.6003676653f};
    for (i32 side = 0; side < 2; ++side) {
        c_ptex_eval(ptx, side, side ? 1 : .375f, side ? .625f : 0, 0, 0, 0, 0, rgba);
        for (i32 i = 0; i < 3; ++i) EXPECT_NEAR_F32(rgba[i], seam[i], 2e-7f);
    }
    // A skewed footprint covers all four incident faces.
    c_ptex_eval(ptx, 0, .9375f, .0625f, .125f, -.0625f, -.0625f, .125f, rgba);
    EXPECT_NEAR_F32(rgba[0], .6234924197f, 2e-7f);
    EXPECT_NEAR_F32(rgba[1], .2495218068f, 2e-7f);
    EXPECT_NEAR_F32(rgba[2], .7468634844f, 2e-7f);

    // Invalid face safety
    c_ptex_eval(ptx, 99, 0.5f, 0.5f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
    EXPECT_NEAR_F32(rgba[0], 0.0f, 1e-6f);

    c_ptex_close(ptx);

    // Synthetic Ptex: 2 adjacent Quad faces (Face 0 = 4x4 UInt8 DiffZipped, Face 1 = 4x4 Tiled 2x2 UInt8)
    {
        u8 fi_raw[40] = {};
        // Face 0: 4x4 (log2=2,2), adjface[1]=1 (right edge connects to face 1 left edge=3)
        fi_raw[0] = 2; fi_raw[1] = 2; fi_raw[2] = (u8)(3u << 2); fi_raw[3] = 0;
        i32 af0[4] = { -1, 1, -1, -1 }; memcpy(fi_raw + 4, af0, 16);
        // Face 1: 4x4 (log2=2,2), adjface[3]=0 (left edge connects to face 0 right edge=1)
        fi_raw[20] = 2; fi_raw[21] = 2; fi_raw[22] = (u8)(1u << 6); fi_raw[23] = 0;
        i32 af1[4] = { -1, -1, -1, 0 }; memcpy(fi_raw + 24, af1, 16);

        u8 cd_raw[2] = { 100, 200 }; // 1-channel UInt8 constdata

        // Face 0: DiffZipped 4x4 = 16 bytes, values 0, 10, 20, ..., 150 -> diffs: 0, 10, 10, ...
        u8 f0_diff[16];
        f0_diff[0] = 0;
        for (i32 i = 1; i < 16; ++i) f0_diff[i] = 10;
        usize f0_zlen = 0;
        u8 *f0_z = c_zlib_compress(f0_diff, 16, &f0_zlen, 6);

        // Face 1: Tiled 2x2 tiles (tile log2 = 1,1 -> 4 tiles of 2x2)
        // Tile 0: constant 51, Tile 1: constant 102, Tile 2: constant 153, Tile 3: constant 204
        u32 tfdh[4] = { 1u, 1u, 1u, 1u }; // enc=0 (Constant), bsz=1 byte each
        usize tfdh_zlen = 0;
        u8 *tfdh_z = c_zlib_compress((const u8 *)tfdh, sizeof(tfdh), &tfdh_zlen, 6);
        u8 f1_blk[6 + 128];
        f1_blk[0] = 1; f1_blk[1] = 1; // tul=1, tvl=1
        u32 ths32 = (u32)tfdh_zlen; memcpy(f1_blk + 2, &ths32, 4);
        memcpy(f1_blk + 6, tfdh_z, tfdh_zlen);
        usize f1_len = 6 + tfdh_zlen;
        f1_blk[f1_len++] = 51; f1_blk[f1_len++] = 102; f1_blk[f1_len++] = 153; f1_blk[f1_len++] = 204;

        u32 l0_fdh[2] = { (2u << 30) | (u32)f0_zlen, (3u << 30) | (u32)f1_len };
        usize l0_fdh_zlen = 0, fi_zlen = 0, cd_zlen = 0;
        u8 *fi_z  = c_zlib_compress(fi_raw, 40, &fi_zlen, 6);
        u8 *cd_z  = c_zlib_compress(cd_raw, 2, &cd_zlen, 6);
        u8 *fdh_z = c_zlib_compress((const u8 *)l0_fdh, sizeof(l0_fdh), &l0_fdh_zlen, 6);

        u64 l0_datasize = (u64)(l0_fdh_zlen + f0_zlen + f1_len);
        u8 pfile[4096] = {};
        u32 magic = 0x78657450u, ver = 1u, mt = 1u, dt = 0u;
        i32 ac = -1; u16 nc = 1, nl = 1; u32 nf = 2, ehs = 40;
        u32 fis = (u32)fi_zlen, cds = (u32)cd_zlen, lis = 16;
        memcpy(pfile + 0,  &magic, 4); memcpy(pfile + 4,  &ver, 4);
        memcpy(pfile + 8,  &mt, 4);    memcpy(pfile + 12, &dt, 4);
        memcpy(pfile + 16, &ac, 4);    memcpy(pfile + 20, &nc, 2);
        memcpy(pfile + 22, &nl, 2);    memcpy(pfile + 24, &nf, 4);
        memcpy(pfile + 28, &ehs, 4);   memcpy(pfile + 32, &fis, 4);
        memcpy(pfile + 36, &cds, 4);   memcpy(pfile + 40, &lis, 4);
        memcpy(pfile + 48, &l0_datasize, 8);
        // ExtHeader at 64..104: ubordermode=0, vbordermode=0
        usize pos = 64 + 40;
        memcpy(pfile + pos, fi_z, fi_zlen); pos += fi_zlen;
        memcpy(pfile + pos, cd_z, cd_zlen); pos += cd_zlen;
        // LevelInfo (16 bytes)
        memcpy(pfile + pos, &l0_datasize, 8);
        u32 l0_lhs32 = (u32)l0_fdh_zlen; memcpy(pfile + pos + 8, &l0_lhs32, 4);
        memcpy(pfile + pos + 12, &nf, 4); pos += 16;
        // Level 0 data
        memcpy(pfile + pos, fdh_z, l0_fdh_zlen); pos += l0_fdh_zlen;
        memcpy(pfile + pos, f0_z, f0_zlen); pos += f0_zlen;
        memcpy(pfile + pos, f1_blk, f1_len); pos += f1_len;

        const char *tmp_ptx = "build/test_tmp/pbrt_c_test_synth.ptx";
        EXPECT_TRUE(sys_write_entire_file(tmp_ptx, pfile, pos));
        CPtexTexture *sp = c_ptex_open(tmp_ptx);
        EXPECT_TRUE(sp != nullptr);
        EXPECT_EQ_I64(c_ptex_num_faces(sp), 2);
        EXPECT_EQ_I64(c_ptex_num_channels(sp), 1);

        // Exact upstream libPtex.a f_bspline (lerp=false, sharpness=0) references on synthetic 2-face Ptex
        c_ptex_eval(sp, 0, 3.5f / 4.0f, 0.5f / 4.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
        EXPECT_NEAR_F32(rgba[0], 0.14662310f, 1e-5f);
        EXPECT_NEAR_F32(rgba[1], 0.14662310f, 1e-5f); // 1-ch replicated to RGB
        EXPECT_NEAR_F32(rgba[3], 1.0f, 1e-6f);

        // Face 1 tiled (0,0) and (3,3)
        c_ptex_eval(sp, 1, 0.5f / 4.0f, 0.5f / 4.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
        EXPECT_NEAR_F32(rgba[0], 0.19063182f, 1e-5f);
        c_ptex_eval(sp, 1, 3.5f / 4.0f, 3.5f / 4.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
        EXPECT_NEAR_F32(rgba[0], 0.80000007f, 1e-5f);

        // Cross-edge seam between face 0 right edge (u=1.0, v=0.5/4) and face 1 left edge
        c_ptex_eval(sp, 0, 1.0f, 0.5f / 4.0f, 0.0f, 0.0f, 0.0f, 0.0f, rgba);
        EXPECT_NEAR_F32(rgba[0], 0.17107844f, 1e-5f);

        // Full-face MIP reduction on face 0 (average of 16 values 0..150 = 75 -> 75/255? libPtex f_bspline full = 0.39215690)
        c_ptex_eval(sp, 0, 0.5f, 0.5f, 1.0f, 0.0f, 0.0f, 1.0f, rgba);
        EXPECT_NEAR_F32(rgba[0], 0.39215690f, 1e-5f);

        c_ptex_close(sp);
        sys_unlink(tmp_ptx);
        sys_free(f0_z); sys_free(tfdh_z); sys_free(fi_z); sys_free(cd_z); sys_free(fdh_z);
    }

    // Two triangles share a sloping edge. The second face is constant but
    // samples near its edge still receive a contribution from the first.
    CPtexTexture *tri = c_ptex_open("../ll/tests/data/triangle-filter.ptx");
    EXPECT_TRUE(tri != nullptr);
    if (tri) {
        expect_ptex_gray(tri, 0, .375f, .375f, 0, 0, 0, 0, .3948425651f);
        expect_ptex_gray(tri, 0, .375f, .375f, 1, 0, 0, 1, .5765912533f);
        expect_ptex_gray(tri, 0, .625f, .25f, .7f, .2f, -.25f, .15f, .5567013025f);
        expect_ptex_gray(tri, 0, .625f, .25f, .7f, -.2f, .25f, .15f, .5260953307f);
        expect_ptex_gray(tri, 0, .1875f, .1875f, 0, 0, 0, 0, .4043916464f);
        expect_ptex_gray(tri, 1, .125f, .25f, 0, 0, 0, 0, .8173469901f);
        expect_ptex_gray(tri, 1, .75f, .125f, 0, 0, 0, 0, 231.f / 255);
        c_ptex_close(tri);
    }

    CPtexTexture *quad = c_ptex_open("../ll/tests/data/quad-filter.ptx");
    EXPECT_TRUE(quad != nullptr);
    if (quad) {
        // Clamped 4x4 ramp. Compare reductions in one and both directions.
        expect_ptex_gray(quad, 0, 0, 0, 0, 0, 0, 0, .0029632931f);
        expect_ptex_gray(quad, 0, 1, 1, 0, 0, 0, 0, .8730614781f);
        expect_ptex_gray(quad, 0, .375f, .375f, .5f, 0, 0, .5f, .2069716752f);
        expect_ptex_gray(quad, 0, .375f, .375f, .7f, 0, 0, .85f, .2370379716f);
        expect_ptex_gray(quad, 0, .875f, .375f, .5f, 0, 0, 0, .4385620356f);
        expect_ptex_gray(quad, 0, .875f, .375f, 0, 0, 0, .5f, .5048097968f);
        // Stored 8x8 and 4x4 mip levels of face 1, then its split right edge.
        expect_ptex_gray(quad, 1, .375f, .375f, .125f, 0, 0, .125f, .1903611869f);
        expect_ptex_gray(quad, 1, .375f, .375f, .25f, 0, 0, .25f, .1882352978f);
        expect_ptex_gray(quad, 1, 1, .25f, 0, 0, 0, 0, .3548611403f);
        expect_ptex_gray(quad, 1, 1, .75f, 0, 0, 0, 0, .5589376092f);
        expect_ptex_gray(quad, 1, 1, .5f, 1, 0, 0, 1, .4333333671f);
        // Match all three sides at the same physical filter width.
        expect_ptex_gray(quad, 1, 1, .5f, .125f, 0, 0, .125f, .4567368329f);
        expect_ptex_gray(quad, 2, 0, 1, 0, 0, 0, 0, .4567368329f);
        expect_ptex_gray(quad, 3, 0, 0, 0, 0, 0, 0, .4567368329f);
        expect_ptex_gray(quad, 3, 0, .75f, 2, 0, 0, 2, .5265318751f);
        // A corner shared by five quads needs a symmetric corner kernel.
        expect_ptex_gray(quad, 4, 1, 0, 0, 0, 0, 0, .3962418139f);
        expect_ptex_gray(quad, 4, .9375f, .09375f, .25f, 0, 0, .5f, .3100119531f);
        c_ptex_close(quad);
    }

    // As in cpp ImageIO.QuadPtex, two constant tiles meet two whose rows
    // average to the midpoint between the half values 0x3800 and 0x3801.
    CPtexTexture *tiled = c_ptex_open("../ll/tests/data/quad-tiled.ptx");
    EXPECT_TRUE(tiled != nullptr);
    if (tiled) {
        expect_ptex_gray(tiled, 0, .25f, .25f, 0, 0, 0, 0, 0x1.7d55fcp-1f);
        expect_ptex_gray(tiled, 0, .75f, .75f, .5f, 0, 0, 0, 0x1.02e954p-1f);
        expect_ptex_gray(tiled, 0, .75f, .625f, 0, 0, 0, .5f, 0x1.243232p-1f);
        expect_ptex_gray(tiled, 0, .75f, .75f, .5f, 0, 0, .5f, 0x1.0b3f92p-1f);
        expect_ptex_gray(tiled, 0, .75f, .625f, .5f, 0, 0, 1, 0x1.404p-1f);
        expect_ptex_gray(tiled, 0, .75f, .625f, 1, 0, 0, .5f, 0x1.244834p-1f);
        c_ptex_close(tiled);
    }
}

// ============================================================================
// 9. ISS-51: QOI/TGA custom gamma & EXR pixels_u8 sRGB linearization
// ============================================================================

static void test_iss51_codec_gamma_and_exr_u8(void) {
    // 1x1 QOI RGBA (128, 128, 128, 128) with custom gamma 1.8
    u8 qoi_hdr[14 + 5 + 8] = {
        'q','o','i','f', 0,0,0,1, 0,0,0,1, 4, 0,
        0xFF, 128, 128, 128, 128,
        0,0,0,0,0,0,0,1
    };
    const char *tmp_qoi = "build/test_tmp/pbrt_c_iss51_g18.qoi";
    EXPECT_TRUE(sys_write_entire_file(tmp_qoi, qoi_hdr, sizeof(qoi_hdr)));
    CImage img = {};
    EXPECT_TRUE(c_image_read(tmp_qoi, CIMG_ENC_GAMMA, 1.8f, &img));
    f32 exp18 = c_powf(128.0f / 255.0f, 1.8f);
    EXPECT_NEAR_F32(img.pixels_f32[0], exp18, 1e-5f);
    EXPECT_NEAR_F32(img.pixels_f32[3], 128.0f / 255.0f, 1e-5f);
    c_image_free(&img);
    sys_unlink(tmp_qoi);

    // 1x1 TGA 32-bit BGRA (128, 128, 128, 128) with custom gamma 1.8
    u8 tga_buf[18 + 4] = {};
    tga_buf[2] = 2; tga_buf[12] = 1; tga_buf[14] = 1; tga_buf[16] = 32; tga_buf[17] = 0x28;
    tga_buf[18] = 128; tga_buf[19] = 128; tga_buf[20] = 128; tga_buf[21] = 128;
    const char *tmp_tga = "build/test_tmp/pbrt_c_iss51_g18.tga";
    EXPECT_TRUE(sys_write_entire_file(tmp_tga, tga_buf, sizeof(tga_buf)));
    EXPECT_TRUE(c_image_read(tmp_tga, CIMG_ENC_GAMMA, 1.8f, &img));
    EXPECT_NEAR_F32(img.pixels_f32[0], exp18, 1e-5f);
    EXPECT_NEAR_F32(img.pixels_f32[3], 128.0f / 255.0f, 1e-5f);
    c_image_free(&img);
    sys_unlink(tmp_tga);

    // EXR write from sRGB pixels_u8 RGBA (must linearize RGB, keep alpha linear)
    u8 rgba_u8[4] = { 128, 128, 128, 128 };
    CImage w4 = {};
    w4.width = 1; w4.height = 1; w4.n_channels = 4; w4.fmt = CIMG_FMT_U8;
    w4.has_alpha = true; w4.alpha_linear = true;
    w4.u8_encoding = CIMG_ENC_SRGB; w4.u8_gamma = 1.0f;
    w4.pixels_u8 = rgba_u8;
    const char *tmp_exr4 = "build/test_tmp/pbrt_c_iss51_u8_rgba.exr";
    EXPECT_TRUE(c_exr_write(tmp_exr4, &w4, false));
    EXPECT_TRUE(c_image_read(tmp_exr4, CIMG_ENC_AUTO, 0.0f, &img));
    f32 srgb128 = c_powf((128.0f / 255.0f + 0.055f) / 1.055f, 2.4f);
    EXPECT_NEAR_F32(img.pixels_f32[0], srgb128, 1e-4f);
    EXPECT_NEAR_F32(img.pixels_f32[3], 128.0f / 255.0f, 1e-4f);
    c_image_free(&img);
    sys_unlink(tmp_exr4);

    // EXR write from sRGB pixels_u8 2-ch GA (must linearize Y, keep alpha at ch=1 linear)
    u8 ga_u8[2] = { 128, 128 };
    CImage w2 = {};
    w2.width = 1; w2.height = 1; w2.n_channels = 2; w2.fmt = CIMG_FMT_U8;
    w2.has_alpha = true; w2.alpha_linear = true;
    w2.u8_encoding = CIMG_ENC_SRGB; w2.u8_gamma = 1.0f;
    w2.pixels_u8 = ga_u8;
    const char *tmp_exr2 = "build/test_tmp/pbrt_c_iss51_u8_ga.exr";
    EXPECT_TRUE(c_exr_write(tmp_exr2, &w2, false));
    EXPECT_TRUE(c_image_read(tmp_exr2, CIMG_ENC_AUTO, 0.0f, &img));
    // EXR stores 2-ch alphabetically ("A"=0, "Y"=1)
    EXPECT_NEAR_F32(img.pixels_f32[0], 128.0f / 255.0f, 1e-4f);
    EXPECT_NEAR_F32(img.pixels_f32[1], srgb128, 1e-4f);
    c_image_free(&img);
    sys_unlink(tmp_exr2);
}

// ============================================================================
// Entry Point (Zero-CRT c_main)
// ============================================================================

static void test_qoi_opcodes_and_gamma(void) {
    // RGBA, DIFF (including wraparound), LUMA, RGB, two repeated pixels and INDEX.
    static const u8 data[] = {
        'q', 'o', 'i', 'f', 0, 0, 0, 7, 0, 0, 0, 1, 4, 1,
        0xff, 255, 0, 128, 64, 0x76, 0xa3, 0x94, 0xfe, 10, 20, 30, 0xc1, 61,
        0, 0, 0, 0, 0, 0, 0, 1
    };
    static const u8 expected[][4] = {
        {255, 0, 128, 64}, {0, 255, 128, 64}, {4, 2, 127, 64}, {10, 20, 30, 64},
        {10, 20, 30, 64}, {10, 20, 30, 64}, {255, 0, 128, 64}
    };
    for (int gamma = 0; gamma <= 1; ++gamma) {
        CImage img = {};
        bool ok = gamma ? c_qoi_read_mem_gamma(data, sizeof(data), CIMG_ENC_GAMMA, 2, &img)
                        : c_qoi_read_mem(data, sizeof(data), CIMG_ENC_AUTO, &img);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        EXPECT_TRUE(img.width == 7 && img.height == 1 && img.n_channels == 4 && img.has_alpha);
        for (usize i = 0; i < ARRAY_LEN(expected); ++i) {
            for (int c = 0; c < 4; ++c) {
                f32 x = expected[i][c] / 255.f;
                EXPECT_NEAR_F32(img.pixels_f32[4 * i + c], gamma && c < 3 ? x * x : x, 1e-7f);
            }
        }
        c_image_free(&img);
    }
    CImage truncated = {};
    EXPECT_TRUE(!c_qoi_read_mem(data, sizeof(data) - 1, CIMG_ENC_AUTO, &truncated));
    EXPECT_TRUE(truncated.pixels_f32 == nullptr);
}

static void exr_test_attr(u8 *dst, usize *pos, const char *name, const char *type,
                          const void *bytes, u32 size) {
    usize n = strlen(name) + 1, t = strlen(type) + 1;
    memcpy(dst + *pos, name, n); *pos += n;
    memcpy(dst + *pos, type, t); *pos += t;
    memcpy(dst + *pos, &size, 4); *pos += 4;
    memcpy(dst + *pos, bytes, size); *pos += size;
}

// A 32x32 uncompressed scanline image. Only the central chroma sample is nonzero.
static usize make_yca_image(u8 *dst, const f32 *xy) {
    const u32 prefix[] = { 0x01312f76u, 2 };
    memcpy(dst, prefix, sizeof(prefix));
    usize pos = sizeof(prefix);
    const char *names[] = { "A", "BY", "RY", "Y" };
    u8 channels[80];
    usize count = 0;
    for (int c = 0; c < 4; ++c) {
        usize n = strlen(names[c]) + 1;
        memcpy(channels + count, names[c], n); count += n;
        i32 stride = (c == 1 || c == 2) ? 2 : 1;
        const i32 desc[] = { 2, 0, stride, stride }; // FLOAT
        memcpy(channels + count, desc, sizeof(desc)); count += sizeof(desc);
    }
    channels[count++] = 0;
    const i32 bounds[] = { 0, 0, 31, 31 };
    exr_test_attr(dst, &pos, "channels", "chlist", channels, (u32)count);
    exr_test_attr(dst, &pos, "compression", "compression", "", 1);
    exr_test_attr(dst, &pos, "dataWindow", "box2i", bounds, sizeof(bounds));
    exr_test_attr(dst, &pos, "displayWindow", "box2i", bounds, sizeof(bounds));
    if (xy) exr_test_attr(dst, &pos, "chromaticities", "chromaticities", xy, 32);
    dst[pos++] = 0;
    usize table = pos;
    pos += 32 * 8;
    for (i32 y = 0; y < 32; ++y) {
        u64 offset = pos;
        memcpy(dst + table + y * 8, &offset, 8);
        f32 row[96];
        i32 n = 0;
        for (i32 x = 0; x < 32; ++x) row[n++] = (f32)x / 32;
        if (!(y & 1)) {
            for (i32 x = 0; x < 32; x += 2) row[n++] = x == 16 && y == 16 ? -0.25f : 0;
            for (i32 x = 0; x < 32; x += 2) row[n++] = x == 16 && y == 16 ? 0.5f : 0;
        }
        for (i32 x = 0; x < 32; ++x) row[n++] = 1;
        const i32 header[] = { y, 4 * n };
        memcpy(dst + pos, header, 8); pos += 8;
        memcpy(dst + pos, row, 4 * n); pos += 4 * n;
    }
    return pos;
}

static void test_exr_yca_chromaticities_and_upsampling(void) {
    // OpenEXR's separable 14-tap impulse response at distances 0 through 16.
    static const f32 response[17] = {
        1, 0.627123f, 0, -0.186077f, 0, 0.087929f, 0, -0.043159f,
        0, 0.019597f, 0, -0.007540f, 0, 0.002128f, 0, 0, 0
    };
    static const f32 rec2020[] = { 0.708f, 0.292f, 0.170f, 0.797f, 0.131f, 0.046f, 0.3127f, 0.3290f };
    static const f32 zero_white[8] = {};
    static const f32 singular[8] = { 0, 0, 0, 0, 0, 0, 0.3127f, 0.3290f };
    const f32 *xy[] = { nullptr, rec2020, zero_white, singular };
    u8 data[12288];
    for (usize i = 0; i < ARRAY_LEN(xy); ++i) {
        usize len = make_yca_image(data, xy[i]);
        CImage img = {};
        bool ok = c_exr_read_mem(data, len, &img);
        EXPECT_TRUE(ok);
        if (!ok) continue;
        EXPECT_EQ_I64(img.colorspace, i == 1 ? CIMG_CS_REC2020 : CIMG_CS_SRGB);
        EXPECT_TRUE(img.width == 32 && img.height == 32 && img.n_channels == 4 && img.has_alpha);
        const f32 kr = i == 1 ? 0.2627002f : 0.212639f;
        const f32 kb = i == 1 ? 0.0593017f : 0.072192f;
        for (i32 y = 0; y < 32; ++y) {
            for (i32 x = 0; x < 32; ++x) {
                f32 t = response[x < 16 ? 16 - x : x - 16] * response[y < 16 ? 16 - y : y - 16];
                const f32 *p = img.pixels_f32 + (y * 32 + x) * 4;
                EXPECT_NEAR_F32(p[0], 1 + 0.5f * t, 1e-7f);
                EXPECT_NEAR_F32(p[2], 1 - 0.25f * t, 1e-7f);
                EXPECT_NEAR_F32(p[0] * kr + p[1] * (1 - kr - kb) + p[2] * kb, 1, 5e-7f);
                EXPECT_NEAR_F32(p[3], (f32)x / 32, 0);
            }
        }
        c_image_free(&img);
        EXPECT_TRUE(!c_exr_read_mem(data, len - 1, &img));
    }
}

static void test_ptex_constant_face_channels(void) {
    // One constant quad with no varying neighbors, so every footprint reads constdata.
    u8 face[20] = {0, 0, 0, 5};
    memset(face + 4, 255, 16);
    const u8 fdh[4] = {};
    const struct { u32 type; u16 channels; i32 alpha; u8 bytes[12]; f32 expected[4]; } cases[] = {
        {0, 1, -1, {85}, {1.f / 3, 1.f / 3, 1.f / 3, 1}},
        {0, 2, -1, {51, 204}, {0.2f, 0.8f, 0, 1}},
        {1, 2, 1, {0x34, 0x12, 0xcd, 0xab},
         {4660.f / 65535, 4660.f / 65535, 4660.f / 65535, 43981.f / 65535}},
        {2, 4, 3, {0, 0xb4, 0, 0x3e, 0, 0x3a, 0, 0x34}, {-0.25f, 1.5f, 0.75f, 0.25f}},
        {3, 3, -1, {0, 0, 0, 0x40, 0, 0, 0, 0xbf, 0, 0, 0x80, 0x3e}, {2, -0.5f, 0.25f, 1}},
    };
    char name[64], path[128];
    c_snprintf(name, sizeof(name), "constant_face-%llu.ptx", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    usize fi_size, level_size;
    u8 *fi = c_zlib_compress(face, sizeof(face), &fi_size, 6);
    u8 *level = c_zlib_compress(fdh, sizeof(fdh), &level_size, 6);
    EXPECT_TRUE(fi && level);
    for (usize i = 0; fi && level && i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const usize widths[] = {1, 2, 2, 4};
        usize n = widths[cases[i].type] * cases[i].channels, cd_size;
        u8 *cd = c_zlib_compress(cases[i].bytes, n, &cd_size, 6);
        EXPECT_TRUE(cd != nullptr);
        if (!cd) continue;
        // Ptex v1 header followed by compressed face info, constants and a single level.
        const u32 header[16] = {
            0x78657450, 1, 1, cases[i].type, (u32)cases[i].alpha, 0x10000u | cases[i].channels, 1, 0,
            (u32)fi_size, (u32)cd_size, 16, 0, (u32)level_size,
        };
        const u32 info[4] = {(u32)level_size, 0, (u32)level_size, 1};
        usize size = sizeof(header) + fi_size + cd_size + sizeof(info) + level_size;
        u8 *file = sys_alloc(size);
        memcpy(file, header, sizeof(header));
        memcpy(file + sizeof(header), fi, fi_size);
        memcpy(file + sizeof(header) + fi_size, cd, cd_size);
        memcpy(file + sizeof(header) + fi_size + cd_size, info, sizeof(info));
        memcpy(file + size - level_size, level, level_size);
        EXPECT_TRUE(sys_write_entire_file(path, file, size));
        sys_free(file);
        sys_free(cd);
        CPtexTexture *ptx = c_ptex_open(path);
        EXPECT_TRUE(ptx != nullptr);
        if (!ptx) continue;
        for (i32 width = 0; width <= 1; ++width) {
            f32 rgba[4];
            c_ptex_eval(ptx, 0, 0.25f, 0.75f, (f32)width, 0, 0, (f32)width, rgba);
            for (usize ch = 0; ch < 4; ++ch)
                EXPECT_NEAR_F32(rgba[ch], cases[i].expected[ch], 1e-7f);
        }
        c_ptex_close(ptx);
    }
    sys_free(fi);
    sys_free(level);
    (void)sys_unlink(path);
}

static void test_png_gray_paeth_ties(void) {
    // Columns 1 and 3 tie with the upper-left predictor. PNG chooses left
    // and above, respectively. Column 5 chooses upper-left outright.
    u8 raw[] = {0, 2, 3, 2, 0, 4, 8, 18, 4, 254, 7, 252, 6, 250, 195, 70};
    const u8 pixels[] = {2, 3, 2, 0, 4, 8, 18, 0, 7, 3, 6, 0, 199, 13};
    for (i32 bad = 0; bad < 2; ++bad) {
        raw[8] = bad ? 5 : 4;
        usize size = 0;
        u8 *data = build_test_png(7, 2, 8, 0, 0, raw, sizeof(raw), nullptr, 0, nullptr, 0, &size);
        EXPECT_TRUE(data != nullptr);
        if (!data) continue;
        CImage full = {}, compact = {};
        bool a = c_png_read_mem(data, size, CIMG_ENC_LINEAR, 1, &full);
        bool b = c_png_read_mem_u8(data, size, CIMG_ENC_LINEAR, 1, &compact);
        EXPECT_TRUE(a == !bad && b == !bad);
        if (a) {
            EXPECT_TRUE(full.n_channels == 1 && full.width == 7 && full.height == 2);
            for (usize i = 0; i < sizeof(pixels); ++i)
                EXPECT_NEAR_F32(full.pixels_f32[i], (f32)pixels[i] / 255, 1e-7f);
            c_image_free(&full);
        }
        if (b) {
            EXPECT_TRUE(compact.n_channels == 1 && compact.width == 7 && compact.height == 2);
            EXPECT_TRUE(compact.pixels_u8 && !memcmp(compact.pixels_u8, pixels, sizeof(pixels)));
            c_image_free(&compact);
        }
        sys_free(data);
    }
}

static void expect_gzip_failure(const u8 *src, usize size) {
    usize n = 1;
    u8 *data = c_gzip_decompress(src, size, &n);
    EXPECT_TRUE(!data && n == 0);
    sys_free(data);
}

static void test_gzip_member_boundaries(void) {
    /* Independent stored block with FEXTRA, FNAME, FCOMMENT and FHCRC.
       Header CRC32 ends in f00a. The CRC32 of "pbrt-zig" is f3344780. */
    static const u8 member[] = {
        0x1f, 0x8b, 8, 0x1e, 0, 0, 0, 0, 0, 0xff, 2, 0, 'X', 'Y',
        't', 'e', 's', 't', '.', 'b', 'i', 'n', 0, 'c', 'o', 'm', 'm', 'e', 'n', 't', 0,
        0x0a, 0xf0, 1, 8, 0, 0xf7, 0xff, 'p', 'b', 'r', 't', '-', 'z', 'i', 'g',
        0x80, 0x47, 0x34, 0xf3, 8, 0, 0, 0,
    };
    static const u8 empty[] = {
        0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    };
    u8 bytes[sizeof(empty) + sizeof(member) + sizeof(empty)];
    memcpy(bytes, empty, sizeof(empty));
    memcpy(bytes + sizeof(empty), member, sizeof(member));
    memcpy(bytes + sizeof(empty) + sizeof(member), empty, sizeof(empty));
    usize n;
    u8 *data = c_gzip_decompress(bytes, sizeof(bytes), &n);
    EXPECT_TRUE(data && n == 8 && !memcmp(data, "pbrt-zig", 8));
    sys_free(data);
    data = c_gzip_decompress(empty, sizeof(empty), &n);
    EXPECT_TRUE(data && n == 0);
    sys_free(data);

    /* Check each optional field, the header CRC itself, the data CRC and ISIZE. */
    const usize flips[] = { 0, 2, 12, 14, 23, 31, 32, sizeof(member) - 8, sizeof(member) - 4 };
    for (usize i = 0; i < sizeof(flips) / sizeof(flips[0]); ++i) {
        u8 *field = bytes + sizeof(empty) + flips[i];
        *field ^= 1;
        expect_gzip_failure(bytes, sizeof(bytes));
        *field ^= 1;
    }
    for (usize cut = 1; cut < sizeof(member); ++cut)
        expect_gzip_failure(bytes, sizeof(empty) + cut);

    /* The next raw stream was compressed with a preset dictionary "pbrt-zig".
       No gzip member may use the preceding member as its dictionary. */
    static const u8 dependent[] = {
        0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff, 0x2b, 0x80, 0xd2, 0,
        0x80, 0x47, 0x34, 0xf3, 8, 0, 0, 0,
    };
    u8 joined[sizeof(member) + sizeof(dependent) + sizeof(empty)];
    memcpy(joined, member, sizeof(member));
    memcpy(joined + sizeof(member), dependent, sizeof(dependent));
    memcpy(joined + sizeof(member) + sizeof(dependent), empty, sizeof(empty));
    expect_gzip_failure(joined, sizeof(joined) - sizeof(empty));
    expect_gzip_failure(joined, sizeof(joined));
}

// The same off-origin 3x9 crop, as nine scanlines or ten 2x2 tiles.
// The bottom-right tile has only one pixel; all other chunks can succeed
// before the decoder notices a malformed final entry.
static void test_exr_chunk_errors_and_recovery(void) {
    for (int tiled = 0; tiled < 2; ++tiled) {
        u8 data[1024] = {};
        const u32 prefix[] = {0x01312f76, tiled ? 0x202u : 2u};
        const u8 y_channel[19] = {'Y', 0, 2, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0};
        const i32 crop[] = {-2, -3, 0, 5}, display[] = {-4, -4, 7, 7};
        const u8 tile_desc[9] = {2, 0, 0, 0, 2};
        memcpy(data, prefix, sizeof(prefix));
        usize pos = sizeof(prefix);
        exr_test_attr(data, &pos, "channels", "chlist", y_channel, sizeof(y_channel));
        exr_test_attr(data, &pos, "compression", "compression", "", 1);
        exr_test_attr(data, &pos, "dataWindow", "box2i", crop, sizeof(crop));
        exr_test_attr(data, &pos, "displayWindow", "box2i", display, sizeof(display));
        if (tiled) exr_test_attr(data, &pos, "tiles", "tiledesc", tile_desc, sizeof(tile_desc));
        data[pos++] = 0;
        const usize table = pos;
        const i32 chunks = tiled ? 10 : 9;
        pos += 8 * chunks;
        u64 offset = 0;
        for (i32 i = 0; i < chunks; ++i) {
            offset = pos;
            memcpy(data + table + i * 8, &offset, 8);
            i32 x = tiled ? 2 * (i % 2) : 0, y = tiled ? 2 * (i / 2) : i;
            i32 w = tiled ? i32_min(2, 3 - x) : 3, h = tiled ? i32_min(2, 9 - y) : 1;
            const i32 tile[] = {x / 2, y / 2, 0, 0, 4 * w * h};
            const i32 line[] = {y - 3, 4 * w * h};
            usize header_size = tiled ? sizeof(tile) : sizeof(line);
            memcpy(data + pos, tiled ? tile : line, header_size);
            pos += header_size;
            for (i32 dy = 0; dy < h; ++dy) {
                for (i32 dx = 0; dx < w; ++dx) {
                    f32 v = (f32)(3 * (y + dy) + x + dx - 4);
                    memcpy(data + pos, &v, sizeof(v));
                    pos += sizeof(v);
                }
            }
        }
        const usize size_field = offset + (tiled ? 16 : 4);
        const usize last_entry = table + (chunks - 1) * 8;
        const struct { usize at; u32 value; } damaged[] = {
            {last_entry, (u32)pos}, {last_entry, (u32)pos - 1},
            {offset, tiled ? 2u : 6u}, {offset, tiled ? (u32)-1 : (u32)-4},
            {size_field, (u32)-1}, {size_field, 1}, {size_field, 13}
        };
        CImage img = {};
        for (usize i = 0; i < ARRAY_LEN(damaged); ++i) {
            u8 *field = data + damaged[i].at;
            u32 saved;
            memcpy(&saved, field, 4);
            memcpy(field, &damaged[i].value, 4);
            EXPECT_TRUE(!c_exr_read_mem(data, pos, &img));
            EXPECT_TRUE(!img.pixels_f32 && !img.pixels_u8 && !img.width && !img.height);
            c_image_free(&img);
            memcpy(field, &saved, 4);
        }
        EXPECT_TRUE(c_exr_read_mem(data, pos, &img));
        EXPECT_TRUE(img.data_x0 == -2 && img.data_x1 == 1 && img.data_y0 == -3 && img.data_y1 == 6);
        EXPECT_TRUE(img.full_w == 12 && img.full_h == 12);
        bool valid = img.width == 3 && img.height == 9 && img.n_channels == 1 && img.pixels_f32;
        EXPECT_TRUE(valid);
        if (valid) {
            for (i32 i = 0; i < 27; ++i) EXPECT_TRUE(img.pixels_f32[i] == (f32)(i - 4));
        }
        c_image_free(&img);
    }
}

static void test_exr_output_allocation_failure(void) {
    char name[80], path[128];
    c_snprintf(name, sizeof(name), "exr-buffer-%llu.exr", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    const char marker[] = "previous output";
    EXPECT_TRUE(sys_write_entire_file(path, marker, sizeof(marker)));

    ExrOutBuf buf = {};
    EXPECT_TRUE(eb_push_u32(&buf, 0x01312f76));
    // Force sys_realloc to reject a capacity of SIZE_MAX. Even a small
    // subsequent append must not let the incomplete image reach the file.
    EXPECT_TRUE(!eb_reserve(&buf, (usize)-1 - buf.len));
    EXPECT_TRUE(!eb_push_u32(&buf, 2));
    EXPECT_TRUE(c_streq(eb_write(&buf, path), "out of memory"));
    sys_free(buf.data);

    usize len = 0;
    u8 *bytes = sys_read_entire_file(path, &len);
    EXPECT_TRUE(bytes && len == sizeof(marker) && memcmp(bytes, marker, len) == 0);
    sys_free(bytes);
    f32 value = .25f;
    CImage src = {.width = 1, .height = 1, .n_channels = 1, .fmt = CIMG_FMT_FLOAT, .pixels_f32 = &value};
    EXPECT_TRUE(c_exr_write_error(path, &src, false, nullptr) == nullptr);
    CImage out = {};
    EXPECT_TRUE(c_image_read(path, CIMG_ENC_LINEAR, 0, &out));
    EXPECT_TRUE(out.pixels_f32 && out.pixels_f32[0] == value);
    c_image_free(&out);
    EXPECT_TRUE(sys_unlink(path) == 0);
}

static void test_pfm_exr_write_failure_and_retry(void) {
    const char marker[] = "previous output";
    const f32 expected[] = {-2, 0, 0.25f, 4, 0.5f, 131072};
    f32 pixels[ARRAY_LEN(expected)];
    for (int exr = 0; exr < 2; ++exr) {
        char name[80], path[128];
        c_snprintf(name, sizeof(name), "codec-retry-%llu.%s",
                   (unsigned long long)sys_current_tid(), exr ? "exr" : "pfm");
        test_tmp_path(path, sizeof(path), name);
        CImage src = {.width = 1, .height = 2, .n_channels = 3, .fmt = CIMG_FMT_FLOAT};

        // Reject a missing pixel buffer before truncating the old output.
        EXPECT_TRUE(sys_write_entire_file(path, marker, sizeof(marker)));
        EXPECT_TRUE(!c_image_write(path, &src));
        EXPECT_TRUE(c_streq(c_image_write_error(path, &src), "missing image pixels"));
        usize len = 0;
        u8 *bytes = sys_read_entire_file(path, &len);
        EXPECT_TRUE(bytes && len == sizeof(marker) && memcmp(bytes, marker, len) == 0);
        sys_free(bytes);

        memcpy(pixels, expected, sizeof(pixels));
        src.pixels_f32 = pixels;
#if defined(__linux__)
        // /dev/full opens successfully but rejects writes. Use the specific
        // encoder here since the device name has no file extension.
        if (sys_file_exists("/dev/full")) {
            i32 fd = sys_open_wo_trunc("/dev/full");
            EXPECT_TRUE(fd >= 0);
            if (fd >= 0) {
                EXPECT_TRUE(sys_write(fd, marker, 1) < 0);
                EXPECT_EQ_I64(sys_close(fd), 0);
            }
            bool wrote = exr ? c_exr_write("/dev/full", &src, false) : c_pfm_write("/dev/full", &src);
            EXPECT_TRUE(!wrote);
            if (exr)
                EXPECT_TRUE(c_streq(c_exr_write_error("/dev/full", &src, false, nullptr), "No space left on device"));
            EXPECT_TRUE(memcmp(pixels, expected, sizeof(pixels)) == 0);
        }
#endif
        CImage out = {};
        bool read = c_image_write(path, &src) && c_image_read(path, CIMG_ENC_LINEAR, 0, &out);
        EXPECT_TRUE(sys_unlink(path) == 0);
        EXPECT_TRUE(read && out.width == 1 && out.height == 2 && out.n_channels == 3 &&
                    out.pixels_f32 && memcmp(out.pixels_f32, expected, sizeof(expected)) == 0);
        c_image_free(&out);
    }
}

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    for (int i = 1; i < argc; ++i) {
        if (c_streq(argv[i], "--keep-tmp"))
            g_keep_tmp = true;
    }

    sys_parallel_init(4);

    c_printf("=== C23 Zero-CRT Codec & Image Test Suite ===\n");
    TEST_RUN(exr_output_allocation_failure);
    TEST_RUN(pfm_exr_write_failure_and_retry);
    TEST_RUN(exr_chunk_errors_and_recovery);
    TEST_RUN(gzip_member_boundaries);
    TEST_RUN(png_gray_paeth_ties);
    TEST_RUN(ptex_constant_face_channels);
    TEST_RUN(qoi_opcodes_and_gamma);
    TEST_RUN(exr_yca_chromaticities_and_upsampling);
    TEST_RUN(crc_adler);
    TEST_RUN(deflate_zlib_gzip);
    TEST_RUN(png_synthetic_and_encodings);
    TEST_RUN(png_compact_adam7_transparency);
    TEST_RUN(png_real_scenes);
    TEST_RUN(pfm_qoi_tga_hdr);
    TEST_RUN(exr_dwa_idct_order);
    TEST_RUN(exr_piz_16_bit_wavelet);
    TEST_RUN(exr_all_compressions_and_tiled);
    TEST_RUN(exr_real_scenes);
    TEST_RUN(ptex);
    TEST_RUN(iss51_codec_gamma_and_exr_u8);

    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    sys_parallel_cleanup();
    return g_test_failed == 0 ? 0 : 1;
}
