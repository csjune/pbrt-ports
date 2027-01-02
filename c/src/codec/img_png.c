// c/src/codec/img_png.c — Zero-libc PNG reader & writer (all color types, 1/2/4/8/16-bit, Adam7, linear alpha).

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"

// Exact 256-entry U8 sRGB -> linear float LUT (IEC 61966-2-1, matches pbrt-v4 & lml-ext bit-for-bit).
static const f32 g_srgb_u8_to_linear[256] = {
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

PBRT_INLINE u32 read_be32(const u8 *p) {
    return ((u32)p[0] << 24) | ((u32)p[1] << 16) | ((u32)p[2] << 8) | (u32)p[3];
}

PBRT_INLINE u16 read_be16(const u8 *p) {
    return (u16)(((u16)p[0] << 8) | (u16)p[1]);
}

PBRT_INLINE void write_be32(u8 *p, u32 v) {
    p[0] = (u8)(v >> 24);
    p[1] = (u8)((v >> 16) & 0xFFu);
    p[2] = (u8)((v >> 8) & 0xFFu);
    p[3] = (u8)(v & 0xFFu);
}

PBRT_INLINE u8 linear_to_srgb_u8(f32 x) {
    if (x <= 0.0f || c_isnanf(x))
        return 0;
    if (x >= 1.0f)
        return 255;
    f32 s = (x <= 0.0031308f) ? (12.92f * x) : (1.055f * c_powf(x, 1.0f / 2.4f) - 0.055f);
    i32 q = (i32)(s * 255.0f + 0.5f);
    return (u8)i32_clamp(q, 0, 255);
}

PBRT_INLINE u8 paeth_predictor(u8 a, u8 b, u8 c) {
    i32 ia = (i32)a, ib = (i32)b, ic = (i32)c;
    i32 pa = ib - ic; pa = (pa < 0) ? -pa : pa;
    i32 pb = ia - ic; pb = (pb < 0) ? -pb : pb;
    i32 pc = ia + ib - 2 * ic; pc = (pc < 0) ? -pc : pc;
    u8 res = (pb <= pc) ? b : c;
    return (pa <= pb && pa <= pc) ? a : res;
}

typedef i16 png_i16x8 __attribute__((ext_vector_type(8)));

PBRT_INLINE png_i16x8 png_paeth_vec(png_i16x8 a, png_i16x8 b, png_i16x8 c) {
    png_i16x8 db = b - c;
    png_i16x8 da = a - c;
    png_i16x8 dc = da + db;
    png_i16x8 pa = __builtin_elementwise_abs(db);
    png_i16x8 pb = __builtin_elementwise_abs(da);
    png_i16x8 pc = __builtin_elementwise_abs(dc);
    png_i16x8 m_bc = (pb <= pc);
    png_i16x8 bc   = (b & m_bc) | (c & ~m_bc);
    png_i16x8 m_a  = (pa <= pb) & (pa <= pc);
    return (a & m_a) | (bc & ~m_a);
}

static bool png_unfilter_row(u8 *restrict cur, const u8 *restrict prev,
                             usize row_bytes, usize bpp, u8 ftype) {
    switch (ftype) {
    case 0: // None
        return true;
    case 1: // Sub
        if (bpp == 3 && row_bytes >= 3) {
            u8 a0 = cur[0], a1 = cur[1], a2 = cur[2];
            usize i = 3;
            for (; i + 3 <= row_bytes; i += 3) {
                a0 = (u8)(cur[i + 0] + a0);
                a1 = (u8)(cur[i + 1] + a1);
                a2 = (u8)(cur[i + 2] + a2);
                cur[i + 0] = a0;
                cur[i + 1] = a1;
                cur[i + 2] = a2;
            }
            for (; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + cur[i - 3]);
        } else if (bpp == 4 && row_bytes >= 4) {
            png_i16x8 a = { cur[0], cur[1], cur[2], cur[3], 0, 0, 0, 0 };
            usize i = 4;
            for (; i + 4 <= row_bytes; i += 4) {
                png_i16x8 raw = { cur[i], cur[i + 1], cur[i + 2], cur[i + 3], 0, 0, 0, 0 };
                a = (a + raw) & (png_i16x8){ 255, 255, 255, 255, 0, 0, 0, 0 };
                cur[i + 0] = (u8)a[0];
                cur[i + 1] = (u8)a[1];
                cur[i + 2] = (u8)a[2];
                cur[i + 3] = (u8)a[3];
            }
            for (; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + cur[i - 4]);
        } else {
            for (usize i = bpp; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + cur[i - bpp]);
        }
        return true;
    case 2: // Up
        if (prev) {
            for (usize i = 0; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + prev[i]);
        }
        return true;
    case 3: // Average
        if (!prev) {
            for (usize i = bpp; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + (cur[i - bpp] >> 1));
        } else if (bpp == 3 && row_bytes >= 3) {
            const png_i16x8 mask255 = { 255, 255, 255, 0, 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((cur[0] + (prev[0] >> 1)) & 0xFF),
                (i16)((cur[1] + (prev[1] >> 1)) & 0xFF),
                (i16)((cur[2] + (prev[2] >> 1)) & 0xFF),
                0, 0, 0, 0, 0
            };
            cur[0] = (u8)a[0]; cur[1] = (u8)a[1]; cur[2] = (u8)a[2];
            usize i = 3;
            for (; i + 3 <= row_bytes; i += 3) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], 0, 0, 0, 0, 0 };
                png_i16x8 raw = { cur[i],  cur[i + 1],  cur[i + 2],  0, 0, 0, 0, 0 };
                a = (raw + ((a + b) >> 1)) & mask255;
                cur[i + 0] = (u8)a[0];
                cur[i + 1] = (u8)a[1];
                cur[i + 2] = (u8)a[2];
            }
            for (; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + (((u32)cur[i - 3] + (u32)prev[i]) >> 1));
        } else if (bpp == 4 && row_bytes >= 4) {
            const png_i16x8 mask255 = { 255, 255, 255, 255, 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((cur[0] + (prev[0] >> 1)) & 0xFF),
                (i16)((cur[1] + (prev[1] >> 1)) & 0xFF),
                (i16)((cur[2] + (prev[2] >> 1)) & 0xFF),
                (i16)((cur[3] + (prev[3] >> 1)) & 0xFF),
                0, 0, 0, 0
            };
            cur[0] = (u8)a[0]; cur[1] = (u8)a[1]; cur[2] = (u8)a[2]; cur[3] = (u8)a[3];
            usize i = 4;
            for (; i + 4 <= row_bytes; i += 4) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], prev[i + 3], 0, 0, 0, 0 };
                png_i16x8 raw = { cur[i],  cur[i + 1],  cur[i + 2],  cur[i + 3],  0, 0, 0, 0 };
                a = (raw + ((a + b) >> 1)) & mask255;
                cur[i + 0] = (u8)a[0];
                cur[i + 1] = (u8)a[1];
                cur[i + 2] = (u8)a[2];
                cur[i + 3] = (u8)a[3];
            }
            for (; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + (((u32)cur[i - 4] + (u32)prev[i]) >> 1));
        } else {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + (prev[i] >> 1));
            for (usize i = bpp; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + (((u32)cur[i - bpp] + (u32)prev[i]) >> 1));
        }
        return true;
    case 4: // Paeth
        if (!prev) {
            for (usize i = bpp; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + cur[i - bpp]);
        } else if (bpp == 3 && row_bytes >= 3) {
            const png_i16x8 mask255 = { 255, 255, 255, 0, 0, 0, 0, 0 };
            png_i16x8 c = { prev[0], prev[1], prev[2], 0, 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((cur[0] + prev[0]) & 0xFF),
                (i16)((cur[1] + prev[1]) & 0xFF),
                (i16)((cur[2] + prev[2]) & 0xFF),
                0, 0, 0, 0, 0
            };
            cur[0] = (u8)a[0]; cur[1] = (u8)a[1]; cur[2] = (u8)a[2];
            usize i = 3;
            for (; i + 3 <= row_bytes; i += 3) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], 0, 0, 0, 0, 0 };
                png_i16x8 raw = { cur[i],  cur[i + 1],  cur[i + 2],  0, 0, 0, 0, 0 };
                a = (raw + png_paeth_vec(a, b, c)) & mask255;
                c = b;
                cur[i + 0] = (u8)a[0];
                cur[i + 1] = (u8)a[1];
                cur[i + 2] = (u8)a[2];
            }
            for (; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + paeth_predictor(cur[i - 3], prev[i], prev[i - 3]));
        } else if (bpp == 4 && row_bytes >= 4) {
            const png_i16x8 mask255 = { 255, 255, 255, 255, 0, 0, 0, 0 };
            png_i16x8 c = { prev[0], prev[1], prev[2], prev[3], 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((cur[0] + prev[0]) & 0xFF),
                (i16)((cur[1] + prev[1]) & 0xFF),
                (i16)((cur[2] + prev[2]) & 0xFF),
                (i16)((cur[3] + prev[3]) & 0xFF),
                0, 0, 0, 0
            };
            cur[0] = (u8)a[0]; cur[1] = (u8)a[1]; cur[2] = (u8)a[2]; cur[3] = (u8)a[3];
            usize i = 4;
            for (; i + 4 <= row_bytes; i += 4) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], prev[i + 3], 0, 0, 0, 0 };
                png_i16x8 raw = { cur[i],  cur[i + 1],  cur[i + 2],  cur[i + 3],  0, 0, 0, 0 };
                a = (raw + png_paeth_vec(a, b, c)) & mask255;
                c = b;
                cur[i + 0] = (u8)a[0];
                cur[i + 1] = (u8)a[1];
                cur[i + 2] = (u8)a[2];
                cur[i + 3] = (u8)a[3];
            }
            for (; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + paeth_predictor(cur[i - 4], prev[i], prev[i - 4]));
        } else {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + prev[i]);
            for (usize i = bpp; i < row_bytes; ++i)
                cur[i] = (u8)(cur[i] + paeth_predictor(cur[i - bpp], prev[i], prev[i - bpp]));
        }
        return true;
    default:
        return false;
    }
}

/* Fused unfilter + filter-byte compaction directly from src (= dst + y + 1) into dst.
 * Every read from src[i..] completes before writing dst[i..], so src > dst is 100% overlap-safe. */
typedef u8 png_u8x32 __attribute__((ext_vector_type(32), aligned(1)));

static bool png_unfilter_row_into(u8 *dst, const u8 *src, const u8 *prev,
                                  usize row_bytes, usize bpp, u8 ftype) {
    switch (ftype) {
    case 0: // None
        memmove(dst, src, row_bytes);
        return true;
    case 1: // Sub
        if (bpp == 3 && row_bytes >= 3) {
            u8 a0 = src[0], a1 = src[1], a2 = src[2];
            dst[0] = a0; dst[1] = a1; dst[2] = a2;
            usize i = 3;
            for (; i + 3 <= row_bytes; i += 3) {
                u8 s0 = src[i + 0], s1 = src[i + 1], s2 = src[i + 2];
                a0 = (u8)(s0 + a0);
                a1 = (u8)(s1 + a1);
                a2 = (u8)(s2 + a2);
                dst[i + 0] = a0;
                dst[i + 1] = a1;
                dst[i + 2] = a2;
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + dst[i - 3]);
        } else if (bpp == 4 && row_bytes >= 4) {
            const png_i16x8 mask255 = { 255, 255, 255, 255, 0, 0, 0, 0 };
            png_i16x8 a = { src[0], src[1], src[2], src[3], 0, 0, 0, 0 };
            dst[0] = (u8)a[0]; dst[1] = (u8)a[1]; dst[2] = (u8)a[2]; dst[3] = (u8)a[3];
            usize i = 4;
            for (; i + 4 <= row_bytes; i += 4) {
                png_i16x8 raw = { src[i], src[i + 1], src[i + 2], src[i + 3], 0, 0, 0, 0 };
                a = (a + raw) & mask255;
                dst[i + 0] = (u8)a[0];
                dst[i + 1] = (u8)a[1];
                dst[i + 2] = (u8)a[2];
                dst[i + 3] = (u8)a[3];
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + dst[i - 4]);
        } else {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                dst[i] = src[i];
            for (usize i = bpp; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + dst[i - bpp]);
        }
        return true;
    case 2: // Up
        if (!prev) {
            memmove(dst, src, row_bytes);
        } else {
            usize i = 0;
            for (; i + 32 <= row_bytes; i += 32) {
                png_u8x32 vs, vp;
                __builtin_memcpy(&vs, src + i, 32);
                __builtin_memcpy(&vp, prev + i, 32);
                png_u8x32 vd = vs + vp;
                __builtin_memcpy(dst + i, &vd, 32);
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + prev[i]);
        }
        return true;
    case 3: // Average
        if (!prev) {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                dst[i] = src[i];
            for (usize i = bpp; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + (dst[i - bpp] >> 1));
        } else if (bpp == 3 && row_bytes >= 3) {
            const png_i16x8 mask255 = { 255, 255, 255, 0, 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((src[0] + (prev[0] >> 1)) & 0xFF),
                (i16)((src[1] + (prev[1] >> 1)) & 0xFF),
                (i16)((src[2] + (prev[2] >> 1)) & 0xFF),
                0, 0, 0, 0, 0
            };
            dst[0] = (u8)a[0]; dst[1] = (u8)a[1]; dst[2] = (u8)a[2];
            usize i = 3;
            for (; i + 3 <= row_bytes; i += 3) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], 0, 0, 0, 0, 0 };
                png_i16x8 raw = { src[i],  src[i + 1],  src[i + 2],  0, 0, 0, 0, 0 };
                a = (raw + ((a + b) >> 1)) & mask255;
                dst[i + 0] = (u8)a[0];
                dst[i + 1] = (u8)a[1];
                dst[i + 2] = (u8)a[2];
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + (((u32)dst[i - 3] + (u32)prev[i]) >> 1));
        } else if (bpp == 4 && row_bytes >= 4) {
            const png_i16x8 mask255 = { 255, 255, 255, 255, 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((src[0] + (prev[0] >> 1)) & 0xFF),
                (i16)((src[1] + (prev[1] >> 1)) & 0xFF),
                (i16)((src[2] + (prev[2] >> 1)) & 0xFF),
                (i16)((src[3] + (prev[3] >> 1)) & 0xFF),
                0, 0, 0, 0
            };
            dst[0] = (u8)a[0]; dst[1] = (u8)a[1]; dst[2] = (u8)a[2]; dst[3] = (u8)a[3];
            usize i = 4;
            for (; i + 4 <= row_bytes; i += 4) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], prev[i + 3], 0, 0, 0, 0 };
                png_i16x8 raw = { src[i],  src[i + 1],  src[i + 2],  src[i + 3],  0, 0, 0, 0 };
                a = (raw + ((a + b) >> 1)) & mask255;
                dst[i + 0] = (u8)a[0];
                dst[i + 1] = (u8)a[1];
                dst[i + 2] = (u8)a[2];
                dst[i + 3] = (u8)a[3];
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + (((u32)dst[i - 4] + (u32)prev[i]) >> 1));
        } else {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + (prev[i] >> 1));
            for (usize i = bpp; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + (((u32)dst[i - bpp] + (u32)prev[i]) >> 1));
        }
        return true;
    case 4: // Paeth
        if (!prev) {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                dst[i] = src[i];
            for (usize i = bpp; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + dst[i - bpp]);
        } else if (bpp == 3 && row_bytes >= 3) {
            const png_i16x8 mask255 = { 255, 255, 255, 0, 0, 0, 0, 0 };
            png_i16x8 c = { prev[0], prev[1], prev[2], 0, 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((src[0] + prev[0]) & 0xFF),
                (i16)((src[1] + prev[1]) & 0xFF),
                (i16)((src[2] + prev[2]) & 0xFF),
                0, 0, 0, 0, 0
            };
            dst[0] = (u8)a[0]; dst[1] = (u8)a[1]; dst[2] = (u8)a[2];
            usize i = 3;
            for (; i + 3 <= row_bytes; i += 3) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], 0, 0, 0, 0, 0 };
                png_i16x8 raw = { src[i],  src[i + 1],  src[i + 2],  0, 0, 0, 0, 0 };
                a = (raw + png_paeth_vec(a, b, c)) & mask255;
                c = b;
                dst[i + 0] = (u8)a[0];
                dst[i + 1] = (u8)a[1];
                dst[i + 2] = (u8)a[2];
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + paeth_predictor(dst[i - 3], prev[i], prev[i - 3]));
        } else if (bpp == 4 && row_bytes >= 4) {
            const png_i16x8 mask255 = { 255, 255, 255, 255, 0, 0, 0, 0 };
            png_i16x8 c = { prev[0], prev[1], prev[2], prev[3], 0, 0, 0, 0 };
            png_i16x8 a = {
                (i16)((src[0] + prev[0]) & 0xFF),
                (i16)((src[1] + prev[1]) & 0xFF),
                (i16)((src[2] + prev[2]) & 0xFF),
                (i16)((src[3] + prev[3]) & 0xFF),
                0, 0, 0, 0
            };
            dst[0] = (u8)a[0]; dst[1] = (u8)a[1]; dst[2] = (u8)a[2]; dst[3] = (u8)a[3];
            usize i = 4;
            for (; i + 4 <= row_bytes; i += 4) {
                png_i16x8 b   = { prev[i], prev[i + 1], prev[i + 2], prev[i + 3], 0, 0, 0, 0 };
                png_i16x8 raw = { src[i],  src[i + 1],  src[i + 2],  src[i + 3],  0, 0, 0, 0 };
                a = (raw + png_paeth_vec(a, b, c)) & mask255;
                c = b;
                dst[i + 0] = (u8)a[0];
                dst[i + 1] = (u8)a[1];
                dst[i + 2] = (u8)a[2];
                dst[i + 3] = (u8)a[3];
            }
            for (; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + paeth_predictor(dst[i - 4], prev[i], prev[i - 4]));
        } else {
            for (usize i = 0; i < bpp && i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + prev[i]);
            for (usize i = bpp; i < row_bytes; ++i)
                dst[i] = (u8)(src[i] + paeth_predictor(dst[i - bpp], prev[i], prev[i - bpp]));
        }
        return true;
    default:
        return false;
    }
}

// Match the renderer's single-precision minimax sRGB curve before narrowing
// a 16-bit channel to half. Gamma decoding uses renderer precision.
PBRT_INLINE f32 decode_color_u16(u16 v, CImgEncoding enc, Float gamma) {
    Float u = (Float)v / PBRT_F(65535.0);
    if (enc == CIMG_ENC_LINEAR) return (f32)u;
    if (enc == CIMG_ENC_GAMMA) return v ? (f32)cf_pow(u, gamma) : 0.f;
    f32 x = (f32)u;
    if (x <= 0.04045f) return x * (1.f / 12.92f);
    f32 p = c_fmaf(x, -36.04572663838034f, -47.46726633009393f);
    p = c_fmaf(x, p, -11.199318357635072f);
    p = c_fmaf(x, p, -0.7386328024653209f);
    p = c_fmaf(x, p, -0.0163933279112946f);
    f32 q = x - 18.225745396846637f;
    q = c_fmaf(x, q, -59.096406619244426f);
    q = c_fmaf(x, q, -19.140923959601675f);
    q = c_fmaf(x, q, -0.004261480793199332f);
    return p / q * x;
}

static bool png_decode_pass(const u8 *src, usize src_row_stride, i32 pw, i32 ph,
                            i32 x_start, i32 x_step, i32 y_start, i32 y_step,
                            u8 bit_depth, u8 color_type,
                            const u8 palette[256][3], u32 palette_len,
                            bool has_trns, const u8 trns_alpha[256],
                            u16 trns_gray, u16 trns_r, u16 trns_g, u16 trns_b,
                            CImgEncoding enc, Float gamma,
                            const f32 color_lut8[256],
                            i32 full_w, i32 out_ch, f32 *dst_f32) {
    constexpr f32 INV255   = 1.0f / 255.0f;

    for (i32 py = 0; py < ph; ++py) {
        const u8 *row = src + (usize)py * src_row_stride + 1;
        i32 dy = y_start + py * y_step;
        f32 *dst_row = dst_f32 + (usize)dy * (usize)full_w * (usize)out_ch;

        if (color_type == 3) {
            // Palette (1, 2, 4, 8-bit)
            u32 mask = (1u << bit_depth) - 1u;
            for (i32 px = 0; px < pw; ++px) {
                u32 idx;
                if (bit_depth == 8) {
                    idx = row[px];
                } else {
                    usize bitpos = (usize)px * bit_depth;
                    u32 shift = 8u - bit_depth - (u32)(bitpos & 7u);
                    idx = ((u32)row[bitpos >> 3] >> shift) & mask;
                }
                if (idx >= palette_len)
                    return false;
                f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                dp[0] = color_lut8[palette[idx][0]];
                dp[1] = color_lut8[palette[idx][1]];
                dp[2] = color_lut8[palette[idx][2]];
                if (has_trns)
                    dp[3] = (f32)trns_alpha[idx] * INV255;
            }
        } else if (bit_depth == 8) {
            if (color_type == 0) {
                for (i32 px = 0; px < pw; ++px) {
                    u8 g = row[px];
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = color_lut8[g];
                    if (has_trns)
                        dp[1] = (g == (u8)trns_gray) ? 0.0f : 1.0f;
                }
            } else if (color_type == 2) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 3;
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = color_lut8[s[0]];
                    dp[1] = color_lut8[s[1]];
                    dp[2] = color_lut8[s[2]];
                    if (has_trns)
                        dp[3] = (s[0] == (u8)trns_r && s[1] == (u8)trns_g && s[2] == (u8)trns_b) ? 0.0f : 1.0f;
                }
            } else if (color_type == 4) {
                // GrayA: channel 0 color (sRGB/gamma/linear), channel 1 ALWAYS linear alpha
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 2;
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = color_lut8[s[0]];
                    dp[1] = (f32)s[1] * INV255;
                }
            } else if (color_type == 6) {
                // RGBA: channels 0..2 color (sRGB/gamma/linear), channel 3 ALWAYS linear alpha
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 4;
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = color_lut8[s[0]];
                    dp[1] = color_lut8[s[1]];
                    dp[2] = color_lut8[s[2]];
                    dp[3] = (f32)s[3] * INV255;
                }
            }
        } else if (bit_depth == 16) {
            if (color_type == 0) {
                for (i32 px = 0; px < pw; ++px) {
                    u16 g = read_be16(row + (usize)px * 2);
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = decode_color_u16(g, enc, gamma);
                    if (has_trns)
                        dp[1] = (g == trns_gray) ? 0.0f : 1.0f;
                }
            } else if (color_type == 2) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 6;
                    u16 r = read_be16(s + 0), g = read_be16(s + 2), b = read_be16(s + 4);
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = decode_color_u16(r, enc, gamma);
                    dp[1] = decode_color_u16(g, enc, gamma);
                    dp[2] = decode_color_u16(b, enc, gamma);
                    if (has_trns)
                        dp[3] = (r == trns_r && g == trns_g && b == trns_b) ? 0.0f : 1.0f;
                }
            } else if (color_type == 4) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 4;
                    u16 g = read_be16(s + 0), a = read_be16(s + 2);
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = decode_color_u16(g, enc, gamma);
                    dp[1] = (f32)a / 65535.0f;
                }
            } else if (color_type == 6) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 8;
                    u16 r = read_be16(s + 0), g = read_be16(s + 2);
                    u16 b = read_be16(s + 4), a = read_be16(s + 6);
                    f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = decode_color_u16(r, enc, gamma);
                    dp[1] = decode_color_u16(g, enc, gamma);
                    dp[2] = decode_color_u16(b, enc, gamma);
                    dp[3] = (f32)a / 65535.0f;
                }
            }
        } else {
            // Sub-8-bit grayscale (color_type == 0, bit_depth 1, 2, 4)
            u32 max_v = (1u << bit_depth) - 1u;
            for (i32 px = 0; px < pw; ++px) {
                usize bitpos = (usize)px * bit_depth;
                u32 shift = 8u - bit_depth - (u32)(bitpos & 7u);
                u32 val = ((u32)row[bitpos >> 3] >> shift) & max_v;
                u8 g8 = (u8)((val * 255u) / max_v);
                f32 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                dp[0] = color_lut8[g8];
                if (has_trns)
                    dp[1] = (val == (u32)trns_gray) ? 0.0f : 1.0f;
            }
        }
    }
    return true;
}

static bool png_decode_pass_u8(const u8 *src, usize src_row_stride, i32 pw, i32 ph,
                               i32 x_start, i32 x_step, i32 y_start, i32 y_step,
                               u8 bit_depth, u8 color_type,
                               const u8 palette[256][3], u32 palette_len,
                               bool has_trns, const u8 trns_alpha[256],
                               u16 trns_gray, u16 trns_r, u16 trns_g, u16 trns_b,
                               i32 full_w, i32 out_ch, u8 *dst_u8) {
    if (x_start == 0 && x_step == 1 && y_start == 0 && y_step == 1 &&
        bit_depth == 8 && !has_trns && color_type != 3) {
        usize row_bytes = (usize)pw * (usize)out_ch;
        for (i32 py = 0; py < ph; ++py) {
            memcpy(dst_u8 + (usize)py * row_bytes, src + (usize)py * src_row_stride + 1, row_bytes);
        }
        return true;
    }
    for (i32 py = 0; py < ph; ++py) {
        const u8 *row = src + (usize)py * src_row_stride + 1;
        i32 dy = y_start + py * y_step;
        u8 *dst_row = dst_u8 + (usize)dy * (usize)full_w * (usize)out_ch;
        if (color_type == 3) {
            u32 mask = (1u << bit_depth) - 1u;
            for (i32 px = 0; px < pw; ++px) {
                u32 idx;
                if (bit_depth == 8) {
                    idx = row[px];
                } else {
                    usize bitpos = (usize)px * bit_depth;
                    u32 shift = 8u - bit_depth - (u32)(bitpos & 7u);
                    idx = ((u32)row[bitpos >> 3] >> shift) & mask;
                }
                if (idx >= palette_len) return false;
                u8 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                dp[0] = palette[idx][0];
                dp[1] = palette[idx][1];
                dp[2] = palette[idx][2];
                if (has_trns) dp[3] = trns_alpha[idx];
            }
        } else if (bit_depth == 8) {
            if (color_type == 0) {
                for (i32 px = 0; px < pw; ++px) {
                    u8 g = row[px];
                    u8 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = g;
                    if (has_trns) dp[1] = (g == (u8)trns_gray) ? 0u : 255u;
                }
            } else if (color_type == 2) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 3;
                    u8 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = s[0]; dp[1] = s[1]; dp[2] = s[2];
                    if (has_trns)
                        dp[3] = (s[0] == (u8)trns_r && s[1] == (u8)trns_g && s[2] == (u8)trns_b) ? 0u : 255u;
                }
            } else if (color_type == 4) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 2;
                    u8 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = s[0]; dp[1] = s[1];
                }
            } else if (color_type == 6) {
                for (i32 px = 0; px < pw; ++px) {
                    const u8 *s = row + (usize)px * 4;
                    u8 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                    dp[0] = s[0]; dp[1] = s[1]; dp[2] = s[2]; dp[3] = s[3];
                }
            }
        } else {
            u32 max_v = (1u << bit_depth) - 1u;
            for (i32 px = 0; px < pw; ++px) {
                usize bitpos = (usize)px * bit_depth;
                u32 shift = 8u - bit_depth - (u32)(bitpos & 7u);
                u32 val = ((u32)row[bitpos >> 3] >> shift) & max_v;
                u8 g8 = (u8)((val * 255u) / max_v);
                u8 *dp = dst_row + (usize)(x_start + px * x_step) * (usize)out_ch;
                dp[0] = g8;
                if (has_trns) dp[1] = (val == (u32)trns_gray) ? 0u : 255u;
            }
        }
    }
    return true;
}

static bool png_read_mem_impl(const u8 *data, usize len, CImgEncoding enc, Float gamma,
                              bool keep_u8, CImage *out) {
    if (!out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!data || len < 33)
        return false;

    static const u8 sig[8] = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    if (memcmp(data, sig, 8) != 0)
        return false;

    bool has_ihdr = false;
    bool has_plte = false;
    bool has_trns = false;
    bool has_iend = false;

    u32 width = 0, height = 0;
    u8 bit_depth = 0, color_type = 0, interlace = 0;
    u8 palette[256][3] = {};
    u32 palette_len = 0;
    u8 trns_alpha[256];
    memset(trns_alpha, 0xFF, sizeof(trns_alpha));
    u16 trns_gray = 0, trns_r = 0, trns_g = 0, trns_b = 0;

    // Single-IDAT zero-copy path; promote to heap buffer on 2nd IDAT chunk
    const u8 *single_idat = nullptr;
    usize single_idat_len = 0;
    u8   *multi_idat = nullptr;
    usize multi_idat_len = 0;
    usize multi_idat_cap = 0;
    u32   idat_count = 0;

    usize pos = 8;
    while (pos + 12 <= len) {
        u32 clen = read_be32(data + pos);
        if ((usize)clen > len - pos - 12)
            goto fail;
        const u8 *ctype = data + pos + 4;
        const u8 *cdata = data + pos + 8;
        u32 expected_crc = read_be32(cdata + clen);
        u32 actual_crc = c_crc32(0u, ctype, 4 + (usize)clen);
        if (actual_crc != expected_crc)
            goto fail;
        pos += 12 + (usize)clen;

        if (memcmp(ctype, "IHDR", 4) == 0) {
            if (has_ihdr || clen != 13)
                goto fail;
            width      = read_be32(cdata + 0);
            height     = read_be32(cdata + 4);
            bit_depth  = cdata[8];
            color_type = cdata[9];
            u8 comp    = cdata[10];
            u8 filt    = cdata[11];
            interlace  = cdata[12];
            if (width == 0 || height == 0 || width > (1u << 24) || height > (1u << 24))
                goto fail;
            if (comp != 0 || filt != 0 || (interlace != 0 && interlace != 1))
                goto fail;
            bool valid_fmt = false;
            if (color_type == 0)
                valid_fmt = (bit_depth == 1 || bit_depth == 2 || bit_depth == 4 || bit_depth == 8 || bit_depth == 16);
            else if (color_type == 2 || color_type == 4 || color_type == 6)
                valid_fmt = (bit_depth == 8 || bit_depth == 16);
            else if (color_type == 3)
                valid_fmt = (bit_depth == 1 || bit_depth == 2 || bit_depth == 4 || bit_depth == 8);
            if (!valid_fmt)
                goto fail;
            has_ihdr = true;
        } else if (memcmp(ctype, "PLTE", 4) == 0) {
            if (!has_ihdr || clen == 0 || (clen % 3) != 0 || clen > 768)
                goto fail;
            palette_len = clen / 3;
            for (u32 i = 0; i < palette_len; ++i) {
                palette[i][0] = cdata[i * 3 + 0];
                palette[i][1] = cdata[i * 3 + 1];
                palette[i][2] = cdata[i * 3 + 2];
            }
            has_plte = true;
        } else if (memcmp(ctype, "tRNS", 4) == 0) {
            if (!has_ihdr)
                goto fail;
            if (color_type == 3) {
                if (clen > 256)
                    goto fail;
                memcpy(trns_alpha, cdata, clen);
                has_trns = true;
            } else if (color_type == 0) {
                if (clen != 2)
                    goto fail;
                trns_gray = read_be16(cdata);
                has_trns = true;
            } else if (color_type == 2) {
                if (clen != 6)
                    goto fail;
                trns_r = read_be16(cdata + 0);
                trns_g = read_be16(cdata + 2);
                trns_b = read_be16(cdata + 4);
                has_trns = true;
            }
        } else if (memcmp(ctype, "IDAT", 4) == 0) {
            if (!has_ihdr)
                goto fail;
            if (clen > 0) {
                if (idat_count == 0) {
                    single_idat = cdata;
                    single_idat_len = clen;
                } else {
                    if (idat_count == 1) {
                        usize cap = single_idat_len + clen;
                        if (cap < 4096) cap = 4096;
                        multi_idat = (u8 *)sys_alloc(cap);
                        if (!multi_idat) goto fail;
                        memcpy(multi_idat, single_idat, single_idat_len);
                        multi_idat_len = single_idat_len;
                        multi_idat_cap = cap;
                    }
                    if (multi_idat_len + clen > multi_idat_cap) {
                        usize ncap = multi_idat_cap * 2;
                        while (ncap < multi_idat_len + clen)
                            ncap *= 2;
                        u8 *np = (u8 *)sys_realloc(multi_idat, ncap);
                        if (!np) goto fail;
                        multi_idat = np;
                        multi_idat_cap = ncap;
                    }
                    memcpy(multi_idat + multi_idat_len, cdata, clen);
                    multi_idat_len += clen;
                }
                ++idat_count;
            }
        } else if (memcmp(ctype, "IEND", 4) == 0) {
            has_iend = true;
            break;
        }
    }

    if (!has_ihdr || !has_iend || idat_count == 0)
        goto fail;
    if (color_type == 3 && !has_plte)
        goto fail;

    u32 src_ch = (color_type == 0 || color_type == 3) ? 1u
               : (color_type == 4) ? 2u
               : (color_type == 2) ? 3u : 4u;
    u32 bits_per_pixel = src_ch * (u32)bit_depth;
    usize filter_bpp = (bits_per_pixel + 7u) >> 3;

    static const i32 adam7_x0[7] = { 0, 4, 0, 2, 0, 1, 0 };
    static const i32 adam7_dx[7] = { 8, 8, 4, 4, 2, 2, 1 };
    static const i32 adam7_y0[7] = { 0, 0, 4, 0, 2, 0, 1 };
    static const i32 adam7_dy[7] = { 8, 8, 8, 4, 4, 2, 2 };

    usize expected_raw = 0;
    if (interlace == 0) {
        u64 row_bytes = ((u64)width * bits_per_pixel + 7ull) >> 3;
        u64 total = (u64)height * (1ull + row_bytes);
        if (total > (1ull << 31))
            goto fail;
        expected_raw = (usize)total;
    } else {
        u64 total = 0;
        for (i32 p = 0; p < 7; ++p) {
            if ((i32)width <= adam7_x0[p] || (i32)height <= adam7_y0[p])
                continue;
            u64 pw = (u64)(((i32)width - 1 - adam7_x0[p]) / adam7_dx[p] + 1);
            u64 ph = (u64)(((i32)height - 1 - adam7_y0[p]) / adam7_dy[p] + 1);
            u64 rb = (pw * bits_per_pixel + 7ull) >> 3;
            total += ph * (1ull + rb);
        }
        if (total > (1ull << 31))
            goto fail;
        expected_raw = (usize)total;
    }

    const u8 *idat_ptr = multi_idat ? multi_idat : single_idat;
    usize idat_len = multi_idat ? multi_idat_len : single_idat_len;

    u8 *raw = (u8 *)sys_alloc(expected_raw);
    if (!raw)
        goto fail;
    isize decomp = c_zlib_decompress_into(idat_ptr, idat_len, raw, expected_raw);
    sys_free(multi_idat);
    multi_idat = nullptr;
    if (decomp != (isize)expected_raw) {
        sys_free(raw);
        return false;
    }

    i32 out_ch = 0;
    bool has_alpha = false;
    if (color_type == 0) {
        out_ch = has_trns ? 2 : 1;
        has_alpha = has_trns;
    } else if (color_type == 2 || color_type == 3) {
        out_ch = has_trns ? 4 : 3;
        has_alpha = has_trns;
    } else if (color_type == 4) {
        out_ch = 2;
        has_alpha = true;
    } else { // 6
        out_ch = 4;
        has_alpha = true;
    }

    u64 npix = (u64)width * (u64)height;
    u64 nfloats = npix * (u64)out_ch;
    if (nfloats > (1ull << 30)) {
        sys_free(raw);
        return false;
    }

    bool do_u8 = keep_u8 && (bit_depth <= 8);
    bool direct_u8_inplace = do_u8 && (interlace == 0) && (bit_depth == 8) && !has_trns && (color_type != 3);
    f32 *pixels = nullptr;
    u8  *pixels_u8 = nullptr;
    if (do_u8) {
        if (!direct_u8_inplace) {
            pixels_u8 = (u8 *)sys_alloc((usize)nfloats * sizeof(u8));
            if (!pixels_u8) {
                sys_free(raw);
                return false;
            }
        }
    } else {
        pixels = (f32 *)sys_alloc((usize)nfloats * sizeof(f32));
        if (!pixels) {
            sys_free(raw);
            return false;
        }
    }

    // Build 8-bit color transfer LUT for chosen encoding (only needed for f32 path)
    f32 color_lut8[256];
    if (!do_u8) {
        if (enc == CIMG_ENC_LINEAR) {
            for (i32 i = 0; i < 256; ++i)
                color_lut8[i] = (f32)i * (1.0f / 255.0f);
        } else if (enc == CIMG_ENC_GAMMA) {
            color_lut8[0] = 0.0f;
            for (i32 i = 1; i < 255; ++i)
                color_lut8[i] = c_powf((f32)i * (1.0f / 255.0f), gamma);
            color_lut8[255] = 1.0f;
        } else {
            memcpy(color_lut8, g_srgb_u8_to_linear, sizeof(color_lut8));
        }
    }

    if (direct_u8_inplace) {
        /* Fused single-pass in-place unfilter + filter-byte removal: zero second alloc/copy! */
        usize row_bytes = (usize)width * (usize)out_ch;
        usize stride = 1 + row_bytes;
        const u8 *prev = nullptr;
        for (u32 y = 0; y < height; ++y) {
            const u8 *line = raw + (usize)y * stride;
            u8 *dst = raw + (usize)y * row_bytes;
            if (!png_unfilter_row_into(dst, line + 1, prev, row_bytes, filter_bpp, line[0])) {
                sys_free(raw);
                return false;
            }
            prev = dst;
        }
        pixels_u8 = raw;
        raw = nullptr;
    } else if (interlace == 0) {
        usize row_bytes = (usize)(((u64)width * bits_per_pixel + 7ull) >> 3);
        usize stride = 1 + row_bytes;
        const u8 *prev = nullptr;
        for (u32 y = 0; y < height; ++y) {
            u8 *line = raw + (usize)y * stride;
            if (!png_unfilter_row(line + 1, prev, row_bytes, filter_bpp, line[0])) {
                sys_free(pixels);
                sys_free(pixels_u8);
                sys_free(raw);
                return false;
            }
            prev = line + 1;
        }
        bool dec_ok = do_u8
            ? png_decode_pass_u8(raw, stride, (i32)width, (i32)height,
                                 0, 1, 0, 1,
                                 bit_depth, color_type, palette, palette_len,
                                 has_trns, trns_alpha, trns_gray, trns_r, trns_g, trns_b,
                                 (i32)width, out_ch, pixels_u8)
            : png_decode_pass(raw, stride, (i32)width, (i32)height,
                              0, 1, 0, 1,
                              bit_depth, color_type, palette, palette_len,
                              has_trns, trns_alpha, trns_gray, trns_r, trns_g, trns_b,
                              enc, gamma, color_lut8, (i32)width, out_ch, pixels);
        if (!dec_ok) {
            sys_free(pixels);
            sys_free(pixels_u8);
            sys_free(raw);
            return false;
        }
    } else {
        usize off = 0;
        for (i32 p = 0; p < 7; ++p) {
            if ((i32)width <= adam7_x0[p] || (i32)height <= adam7_y0[p])
                continue;
            i32 pw = ((i32)width - 1 - adam7_x0[p]) / adam7_dx[p] + 1;
            i32 ph = ((i32)height - 1 - adam7_y0[p]) / adam7_dy[p] + 1;
            usize row_bytes = (usize)(((u64)pw * bits_per_pixel + 7ull) >> 3);
            usize stride = 1 + row_bytes;
            const u8 *prev = nullptr;
            for (i32 py = 0; py < ph; ++py) {
                u8 *line = raw + off + (usize)py * stride;
                if (!png_unfilter_row(line + 1, prev, row_bytes, filter_bpp, line[0])) {
                    sys_free(pixels);
                    sys_free(pixels_u8);
                    sys_free(raw);
                    return false;
                }
                prev = line + 1;
            }
            bool dec_ok = do_u8
                ? png_decode_pass_u8(raw + off, stride, pw, ph,
                                     adam7_x0[p], adam7_dx[p], adam7_y0[p], adam7_dy[p],
                                     bit_depth, color_type, palette, palette_len,
                                     has_trns, trns_alpha, trns_gray, trns_r, trns_g, trns_b,
                                     (i32)width, out_ch, pixels_u8)
                : png_decode_pass(raw + off, stride, pw, ph,
                                  adam7_x0[p], adam7_dx[p], adam7_y0[p], adam7_dy[p],
                                  bit_depth, color_type, palette, palette_len,
                                  has_trns, trns_alpha, trns_gray, trns_r, trns_g, trns_b,
                                  enc, gamma, color_lut8, (i32)width, out_ch, pixels);
            if (!dec_ok) {
                sys_free(pixels);
                sys_free(pixels_u8);
                sys_free(raw);
                return false;
            }
            off += (usize)ph * stride;
        }
    }

    sys_free(raw);

    /* Match v4's Half source image before building the texture pyramid.
     * General image reads keep the full decoded values. */
    out->source_nonopaque_alpha = false;
    if (keep_u8 && bit_depth == 16) {
        if (has_alpha) {
            for (usize i = out_ch - 1; i < (usize)nfloats; i += out_ch) {
                if (pixels[i] != 1.f) {
                    out->source_nonopaque_alpha = true;
                    break;
                }
            }
        }
        for (usize i = 0; i < (usize)width * height * out_ch; ++i)
            pixels[i] = half_to_f32(f32_to_half(pixels[i]));
    }

    out->width        = (i32)width;
    out->height       = (i32)height;
    out->n_channels   = out_ch;
    out->fmt          = (bit_depth == 16) ? CIMG_FMT_HALF : CIMG_FMT_U8;
    out->colorspace   = CIMG_CS_SRGB;
    out->has_alpha    = has_alpha;
    out->alpha_linear = has_alpha;
    out->texture_only_alpha = has_alpha && color_type != 6;
    out->u8_encoding  = (enc == CIMG_ENC_AUTO) ? CIMG_ENC_SRGB : enc;
    out->u8_gamma     = gamma;
    out->pixels_f32   = pixels;
    out->pixels_u8    = pixels_u8;
    out->data_x0      = 0;
    out->data_y0      = 0;
    out->data_x1      = (i32)width;
    out->data_y1      = (i32)height;
    out->full_w       = (i32)width;
    out->full_h       = (i32)height;
    return true;

fail:
    sys_free(multi_idat);
    return false;
}

bool c_png_read_mem(const u8 *data, usize len, CImgEncoding enc, f32 gamma, CImage *out) {
    return png_read_mem_impl(data, len, enc, gamma, false, out);
}

bool c_png_read_mem_u8(const u8 *data, usize len, CImgEncoding enc, Float gamma, CImage *out) {
    return png_read_mem_impl(data, len, enc, gamma, true, out);
}

// ============================================================================
// PNG Writer (8-bit sRGB with linear alpha, Sub scanline filter, zlib DEFLATE)
// ============================================================================

static usize png_append_chunk(u8 *dst, const char tag[4], const u8 *payload, usize payload_len) {
    write_be32(dst, (u32)payload_len);
    memcpy(dst + 4, tag, 4);
    if (payload_len > 0)
        memcpy(dst + 8, payload, payload_len);
    u32 crc = c_crc32(0u, dst + 4, 4 + payload_len);
    write_be32(dst + 8 + payload_len, crc);
    return 12 + payload_len;
}

const char *c_png_write_error(const char *path, const CImage *img) {
    if (!path || !img || img->width <= 0 || img->height <= 0)
        return "invalid image dimensions or output path";
    if (!img->pixels_f32 && !img->pixels_u8)
        return "missing image pixels";

    i32 w = img->width;
    i32 h = img->height;
    i32 nc = img->n_channels;
    u8 color_type;
    if (nc == 1)      color_type = 0;
    else if (nc == 2) color_type = 4;
    else if (nc == 3) color_type = 2;
    else if (nc == 4) color_type = 6;
    else              return "unsupported channel count";

    bool has_alpha = (nc == 2 || nc == 4);
    i32 color_ch = has_alpha ? (nc - 1) : nc;

    usize row_bytes = (usize)w * (usize)nc;
    usize raw_size = (usize)h * (1 + row_bytes);
    u8 *raw = (u8 *)sys_alloc(raw_size);
    u8 *row_u8 = (u8 *)sys_alloc(row_bytes);
    if (!raw || !row_u8) {
        sys_free(raw);
        sys_free(row_u8);
        return "out of memory";
    }

    for (i32 y = 0; y < h; ++y) {
        if (img->pixels_f32) {
            const f32 *src = img->pixels_f32 + (usize)y * (usize)w * (usize)nc;
            for (i32 x = 0; x < w; ++x) {
                const f32 *sp = src + (usize)x * (usize)nc;
                u8 *dp = row_u8 + (usize)x * (usize)nc;
                for (i32 c = 0; c < color_ch; ++c)
                    dp[c] = linear_to_srgb_u8(sp[c]);
                if (has_alpha) {
                    f32 a = f32_clamp(sp[color_ch], 0.0f, 1.0f);
                    dp[color_ch] = (u8)i32_clamp((i32)(a * 255.0f + 0.5f), 0, 255);
                }
            }
        } else {
            memcpy(row_u8, img->pixels_u8 + (usize)y * row_bytes, row_bytes);
        }

        // Apply Sub filter (type 1)
        u8 *out_row = raw + (usize)y * (1 + row_bytes);
        out_row[0] = 1;
        usize bpp = (usize)nc;
        for (usize i = 0; i < bpp && i < row_bytes; ++i)
            out_row[1 + i] = row_u8[i];
        for (usize i = bpp; i < row_bytes; ++i)
            out_row[1 + i] = (u8)(row_u8[i] - row_u8[i - bpp]);
    }
    sys_free(row_u8);

    usize zlen = 0;
    u8 *zdata = c_zlib_compress(raw, raw_size, &zlen, 6);
    sys_free(raw);
    if (!zdata)
        return "PNG compression failed";

    // 8 (sig) + 25 (IHDR) + 13 (sRGB) + (12 + zlen) (IDAT) + 12 (IEND)
    usize total_len = 8 + 25 + 13 + (12 + zlen) + 12;
    u8 *png = (u8 *)sys_alloc(total_len);
    if (!png) {
        sys_free(zdata);
        return "out of memory";
    }

    static const u8 sig[8] = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    memcpy(png, sig, 8);
    usize pos = 8;

    u8 ihdr[13];
    write_be32(ihdr + 0, (u32)w);
    write_be32(ihdr + 4, (u32)h);
    ihdr[8]  = 8;
    ihdr[9]  = color_type;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    pos += png_append_chunk(png + pos, "IHDR", ihdr, 13);

    u8 srgb_intent = 0; // Perceptual
    pos += png_append_chunk(png + pos, "sRGB", &srgb_intent, 1);

    pos += png_append_chunk(png + pos, "IDAT", zdata, zlen);
    sys_free(zdata);

    pos += png_append_chunk(png + pos, "IEND", nullptr, 0);

    const char *error = sys_write_entire_file_error(path, png, pos);
    sys_free(png);
    return error;
}

bool c_png_write(const char *path, const CImage *img) {
    return c_png_write_error(path, img) == nullptr;
}
