// c/src/codec/deflate.c — Zero-libc RFC 1951/1950/1952 DEFLATE, zlib, gzip, CRC32, Adler32.

#include "codec/codec.h"
#include "sys/mem.h"
#include <stdatomic.h>

// ============================================================================
// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320)
// ============================================================================

static const u32 g_crc32_tbl[256] = {
    0x00000000u, 0x77073096u, 0xEE0E612Cu, 0x990951BAu, 0x076DC419u, 0x706AF48Fu, 0xE963A535u, 0x9E6495A3u,
    0x0EDB8832u, 0x79DCB8A4u, 0xE0D5E91Eu, 0x97D2D988u, 0x09B64C2Bu, 0x7EB17CBDu, 0xE7B82D07u, 0x90BF1D91u,
    0x1DB71064u, 0x6AB020F2u, 0xF3B97148u, 0x84BE41DEu, 0x1ADAD47Du, 0x6DDDE4EBu, 0xF4D4B551u, 0x83D385C7u,
    0x136C9856u, 0x646BA8C0u, 0xFD62F97Au, 0x8A65C9ECu, 0x14015C4Fu, 0x63066CD9u, 0xFA0F3D63u, 0x8D080DF5u,
    0x3B6E20C8u, 0x4C69105Eu, 0xD56041E4u, 0xA2677172u, 0x3C03E4D1u, 0x4B04D447u, 0xD20D85FDu, 0xA50AB56Bu,
    0x35B5A8FAu, 0x42B2986Cu, 0xDBBBC9D6u, 0xACBCF940u, 0x32D86CE3u, 0x45DF5C75u, 0xDCD60DCFu, 0xABD13D59u,
    0x26D930ACu, 0x51DE003Au, 0xC8D75180u, 0xBFD06116u, 0x21B4F4B5u, 0x56B3C423u, 0xCFBA9599u, 0xB8BDA50Fu,
    0x2802B89Eu, 0x5F058808u, 0xC60CD9B2u, 0xB10BE924u, 0x2F6F7C87u, 0x58684C11u, 0xC1611DABu, 0xB6662D3Du,
    0x76DC4190u, 0x01DB7106u, 0x98D220BCu, 0xEFD5102Au, 0x71B18589u, 0x06B6B51Fu, 0x9FBFE4A5u, 0xE8B8D433u,
    0x7807C9A2u, 0x0F00F934u, 0x9609A88Eu, 0xE10E9818u, 0x7F6A0DBBu, 0x086D3D2Du, 0x91646C97u, 0xE6635C01u,
    0x6B6B51F4u, 0x1C6C6162u, 0x856530D8u, 0xF262004Eu, 0x6C0695EDu, 0x1B01A57Bu, 0x8208F4C1u, 0xF50FC457u,
    0x65B0D9C6u, 0x12B7E950u, 0x8BBEB8EAu, 0xFCB9887Cu, 0x62DD1DDFu, 0x15DA2D49u, 0x8CD37CF3u, 0xFBD44C65u,
    0x4DB26158u, 0x3AB551CEu, 0xA3BC0074u, 0xD4BB30E2u, 0x4ADFA541u, 0x3DD895D7u, 0xA4D1C46Du, 0xD3D6F4FBu,
    0x4369E96Au, 0x346ED9FCu, 0xAD678846u, 0xDA60B8D0u, 0x44042D73u, 0x33031DE5u, 0xAA0A4C5Fu, 0xDD0D7CC9u,
    0x5005713Cu, 0x270241AAu, 0xBE0B1010u, 0xC90C2086u, 0x5768B525u, 0x206F85B3u, 0xB966D409u, 0xCE61E49Fu,
    0x5EDEF90Eu, 0x29D9C998u, 0xB0D09822u, 0xC7D7A8B4u, 0x59B33D17u, 0x2EB40D81u, 0xB7BD5C3Bu, 0xC0BA6CADu,
    0xEDB88320u, 0x9ABFB3B6u, 0x03B6E20Cu, 0x74B1D29Au, 0xEAD54739u, 0x9DD277AFu, 0x04DB2615u, 0x73DC1683u,
    0xE3630B12u, 0x94643B84u, 0x0D6D6A3Eu, 0x7A6A5AA8u, 0xE40ECF0Bu, 0x9309FF9Du, 0x0A00AE27u, 0x7D079EB1u,
    0xF00F9344u, 0x8708A3D2u, 0x1E01F268u, 0x6906C2FEu, 0xF762575Du, 0x806567CBu, 0x196C3671u, 0x6E6B06E7u,
    0xFED41B76u, 0x89D32BE0u, 0x10DA7A5Au, 0x67DD4ACCu, 0xF9B9DF6Fu, 0x8EBEEFF9u, 0x17B7BE43u, 0x60B08ED5u,
    0xD6D6A3E8u, 0xA1D1937Eu, 0x38D8C2C4u, 0x4FDFF252u, 0xD1BB67F1u, 0xA6BC5767u, 0x3FB506DDu, 0x48B2364Bu,
    0xD80D2BDAu, 0xAF0A1B4Cu, 0x36034AF6u, 0x41047A60u, 0xDF60EFC3u, 0xA867DF55u, 0x316E8EEFu, 0x4669BE79u,
    0xCB61B38Cu, 0xBC66831Au, 0x256FD2A0u, 0x5268E236u, 0xCC0C7795u, 0xBB0B4703u, 0x220216B9u, 0x5505262Fu,
    0xC5BA3BBEu, 0xB2BD0B28u, 0x2BB45A92u, 0x5CB36A04u, 0xC2D7FFA7u, 0xB5D0CF31u, 0x2CD99E8Bu, 0x5BDEAE1Du,
    0x9B64C2B0u, 0xEC63F226u, 0x756AA39Cu, 0x026D930Au, 0x9C0906A9u, 0xEB0E363Fu, 0x72076785u, 0x05005713u,
    0x95BF4A82u, 0xE2B87A14u, 0x7BB12BAEu, 0x0CB61B38u, 0x92D28E9Bu, 0xE5D5BE0Du, 0x7CDCEFB7u, 0x0BDBDF21u,
    0x86D3D2D4u, 0xF1D4E242u, 0x68DDB3F8u, 0x1FDA836Eu, 0x81BE16CDu, 0xF6B9265Bu, 0x6FB077E1u, 0x18B74777u,
    0x88085AE6u, 0xFF0F6A70u, 0x66063BCAu, 0x11010B5Cu, 0x8F659EFFu, 0xF862AE69u, 0x616BFFD3u, 0x166CCF45u,
    0xA00AE278u, 0xD70DD2EEu, 0x4E048354u, 0x3903B3C2u, 0xA7672661u, 0xD06016F7u, 0x4969474Du, 0x3E6E77DBu,
    0xAED16A4Au, 0xD9D65ADCu, 0x40DF0B66u, 0x37D83BF0u, 0xA9BCAE53u, 0xDEBB9EC5u, 0x47B2CF7Fu, 0x30B5FFE9u,
    0xBDBDF21Cu, 0xCABAC28Au, 0x53B39330u, 0x24B4A3A6u, 0xBAD03605u, 0xCDD70693u, 0x54DE5729u, 0x23D967BFu,
    0xB3667A2Eu, 0xC4614AB8u, 0x5D681B02u, 0x2A6F2B94u, 0xB40BBE37u, 0xC30C8EA1u, 0x5A05DF1Bu, 0x2D02EF8Du,
};

// Slicing-by-8 CRC-32 tables (lazily derived from g_crc32_tbl once, lock-free)
static u32 g_crc32_s8[8][256];
static _Atomic i32 g_crc32_s8_state = 0;

static void crc32_init_s8(void) {
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_crc32_s8_state, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        for (u32 i = 0; i < 256; ++i) {
            u32 c = g_crc32_tbl[i];
            g_crc32_s8[0][i] = c;
            for (u32 k = 1; k < 8; ++k) {
                c = g_crc32_tbl[c & 0xFFu] ^ (c >> 8);
                g_crc32_s8[k][i] = c;
            }
        }
        atomic_store_explicit(&g_crc32_s8_state, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_crc32_s8_state, memory_order_acquire) != 2)
            sys_cpu_relax();
    }
}

u32 c_crc32(u32 crc, const u8 *data, usize len) {
    if (!data || len == 0)
        return crc;
    if (PBRT_UNLIKELY(atomic_load_explicit(&g_crc32_s8_state, memory_order_acquire) != 2))
        crc32_init_s8();
    u32 c = crc ^ 0xFFFFFFFFu;
    usize i = 0;
    while (i + 8 <= len) {
        u32 lo, hi;
        __builtin_memcpy(&lo, data + i, 4);
        __builtin_memcpy(&hi, data + i + 4, 4);
        c ^= lo;
        c = g_crc32_s8[7][(c) & 0xFFu] ^
            g_crc32_s8[6][(c >> 8) & 0xFFu] ^
            g_crc32_s8[5][(c >> 16) & 0xFFu] ^
            g_crc32_s8[4][(c >> 24) & 0xFFu] ^
            g_crc32_s8[3][(hi) & 0xFFu] ^
            g_crc32_s8[2][(hi >> 8) & 0xFFu] ^
            g_crc32_s8[1][(hi >> 16) & 0xFFu] ^
            g_crc32_s8[0][(hi >> 24) & 0xFFu];
        i += 8;
    }
    for (; i < len; ++i)
        c = g_crc32_tbl[(c ^ data[i]) & 0xFFu] ^ (c >> 8);
    return c ^ 0xFFFFFFFFu;
}

// ============================================================================
// Adler-32 (RFC 1950)
// ============================================================================

u32 c_adler32(u32 adler, const u8 *data, usize len) {
    constexpr u32 MOD_ADLER = 65521u;
    constexpr usize NMAX = 5552;
    if (!data)
        return 1u;
    u32 s1 = adler & 0xFFFFu;
    u32 s2 = (adler >> 16) & 0xFFFFu;
    usize pos = 0;
#if defined(__AVX2__)
    typedef char      adler_v32qi __attribute__((vector_size(32)));
    typedef short     adler_v16hi __attribute__((vector_size(32)));
    typedef int       adler_v8si  __attribute__((vector_size(32)));
    typedef long long adler_v4di  __attribute__((vector_size(32)));
    const adler_v32qi vzero = { 0 };
    const adler_v32qi vweights = {
        32, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17,
        16, 15, 14, 13, 12, 11, 10,  9,  8,  7,  6,  5,  4,  3,  2,  1
    };
    const adler_v16hi vones = {
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1
    };
    while (pos < len) {
        usize chunk = len - pos;
        if (chunk > NMAX)
            chunk = NMAX;
        usize nblocks = chunk >> 5;
        if (nblocks > 0) {
            adler_v4di v_ps = { 0, 0, 0, 0 };
            adler_v4di v_s1 = { 0, 0, 0, 0 };
            adler_v8si v_s2 = { 0, 0, 0, 0 };
            for (usize b = 0; b < nblocks; ++b) {
                adler_v32qi bytes;
                __builtin_memcpy(&bytes, data + pos + (b << 5), 32);
                v_ps += v_s1;
                v_s1 += __builtin_ia32_psadbw256(bytes, vzero);
                adler_v16hi prod = __builtin_ia32_pmaddubsw256(bytes, vweights);
                v_s2 += __builtin_ia32_pmaddwd256(prod, vones);
            }
            u64 sum_s1 = (u64)v_s1[0] + (u64)v_s1[1] + (u64)v_s1[2] + (u64)v_s1[3];
            u64 sum_ps = (u64)v_ps[0] + (u64)v_ps[1] + (u64)v_ps[2] + (u64)v_ps[3];
            u64 sum_s2 = (u64)(u32)v_s2[0] + (u64)(u32)v_s2[1] + (u64)(u32)v_s2[2] + (u64)(u32)v_s2[3] +
                         (u64)(u32)v_s2[4] + (u64)(u32)v_s2[5] + (u64)(u32)v_s2[6] + (u64)(u32)v_s2[7];
            u64 ns2 = (u64)s2 + (u64)(nblocks << 5) * (u64)s1 + (sum_ps << 5) + sum_s2;
            u64 ns1 = (u64)s1 + sum_s1;
            s1 = (u32)(ns1 % MOD_ADLER);
            s2 = (u32)(ns2 % MOD_ADLER);
            pos += (nblocks << 5);
            chunk &= 31u;
        }
        usize end = pos + chunk;
        while (pos < end) {
            s1 += data[pos++];
            s2 += s1;
        }
        s1 %= MOD_ADLER;
        s2 %= MOD_ADLER;
    }
#elif defined(__SSE2__)
    typedef char      adler_v16qi __attribute__((vector_size(16)));
    typedef short     adler_v8hi  __attribute__((vector_size(16)));
    typedef int       adler_v4si  __attribute__((vector_size(16)));
    typedef long long adler_v2di  __attribute__((vector_size(16)));
    const adler_v16qi vzero = { 0 };
    const adler_v8hi w_lo = { 16, 15, 14, 13, 12, 11, 10, 9 };
    const adler_v8hi w_hi = {  8,  7,  6,  5,  4,  3,  2, 1 };
    while (pos < len) {
        usize chunk = len - pos;
        if (chunk > NMAX)
            chunk = NMAX;
        usize nblocks = chunk >> 4;
        if (nblocks > 0) {
            adler_v2di v_ps = { 0, 0 };
            adler_v2di v_s1 = { 0, 0 };
            adler_v4si v_s2 = { 0, 0, 0, 0 };
            for (usize b = 0; b < nblocks; ++b) {
                const u8 *p = data + pos + (b << 4);
                adler_v16qi bytes;
                __builtin_memcpy(&bytes, p, 16);
                v_ps += v_s1;
                v_s1 += __builtin_ia32_psadbw128(bytes, vzero);
                adler_v8hi blo = { p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7] };
                adler_v8hi bhi = { p[8], p[9], p[10], p[11], p[12], p[13], p[14], p[15] };
                v_s2 += __builtin_ia32_pmaddwd128(blo, w_lo);
                v_s2 += __builtin_ia32_pmaddwd128(bhi, w_hi);
            }
            u64 sum_s1 = (u64)v_s1[0] + (u64)v_s1[1];
            u64 sum_ps = (u64)v_ps[0] + (u64)v_ps[1];
            u64 sum_s2 = (u64)(u32)v_s2[0] + (u64)(u32)v_s2[1] +
                         (u64)(u32)v_s2[2] + (u64)(u32)v_s2[3];
            u64 ns2 = (u64)s2 + (u64)(nblocks << 4) * (u64)s1 + (sum_ps << 4) + sum_s2;
            u64 ns1 = (u64)s1 + sum_s1;
            s1 = (u32)(ns1 % MOD_ADLER);
            s2 = (u32)(ns2 % MOD_ADLER);
            pos += (nblocks << 4);
            chunk &= 15u;
        }
        usize end = pos + chunk;
        while (pos < end) {
            s1 += data[pos++];
            s2 += s1;
        }
        s1 %= MOD_ADLER;
        s2 %= MOD_ADLER;
    }
#else
    while (pos < len) {
        usize chunk = len - pos;
        if (chunk > NMAX)
            chunk = NMAX;
        usize end = pos + chunk;
        while (pos + 8 <= end) {
            s1 += data[pos + 0]; s2 += s1;
            s1 += data[pos + 1]; s2 += s1;
            s1 += data[pos + 2]; s2 += s1;
            s1 += data[pos + 3]; s2 += s1;
            s1 += data[pos + 4]; s2 += s1;
            s1 += data[pos + 5]; s2 += s1;
            s1 += data[pos + 6]; s2 += s1;
            s1 += data[pos + 7]; s2 += s1;
            pos += 8;
        }
        while (pos < end) {
            s1 += data[pos++];
            s2 += s1;
        }
        s1 %= MOD_ADLER;
        s2 %= MOD_ADLER;
    }
#endif
    return (s2 << 16) | s1;
}

// ============================================================================
// RFC 1951 Tables & Bit Helpers
// ============================================================================

static const u16 g_len_base[29] = {
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
};
static const u8 g_len_extra[29] = {
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
};
static const u16 g_dist_base[30] = {
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
};
static const u8 g_dist_extra[30] = {
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
};
static const u8 g_cl_order[19] = {
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
};

PBRT_INLINE u16 bitrev16(u16 v) {
    v = (u16)(((v & 0xAAAAu) >> 1) | ((v & 0x5555u) << 1));
    v = (u16)(((v & 0xCCCCu) >> 2) | ((v & 0x3333u) << 2));
    v = (u16)(((v & 0xF0F0u) >> 4) | ((v & 0x0F0Fu) << 4));
    return (u16)((v >> 8) | (v << 8));
}

PBRT_INLINE u16 bitrev_n(u16 v, u32 n) {
    return (u16)(bitrev16(v) >> (16u - n));
}

// ============================================================================
// Inflate BitReader & 2-Level Canonical Huffman Table
// ============================================================================

typedef struct {
    const u8 *in;
    const u8 *in_end;
    u64       bitbuf;
    u32       bits;
} InfBitReader;

PBRT_INLINE void inf_refill(InfBitReader *br) {
    // Maintain invariant: br->bits <= 63, and all bits >= br->bits in br->bitbuf are 0.
    if (PBRT_LIKELY(br->in_end - br->in >= 8)) {
        if (br->bits <= 55u) {
            u64 w;
            __builtin_memcpy(&w, br->in, 8);
            br->bitbuf |= w << br->bits;
            u32 consume = (63u - br->bits) >> 3;
            br->in += consume;
            br->bits += consume << 3;
            br->bitbuf &= (1ull << br->bits) - 1ull;
        }
    } else {
        while (br->bits <= 55u && br->in < br->in_end) {
            br->bitbuf |= (u64)(*br->in++) << br->bits;
            br->bits += 8u;
        }
    }
}

PBRT_INLINE bool inf_ensure(InfBitReader *br, u32 n) {
    if (br->bits < n) {
        inf_refill(br);
        if (br->bits < n)
            return false;
    }
    return true;
}

PBRT_INLINE u32 inf_read_bits(InfBitReader *br, u32 n, bool *ok) {
    if (!inf_ensure(br, n)) {
        *ok = false;
        return 0;
    }
    u32 val = (u32)(br->bitbuf & ((1ull << n) - 1ull));
    br->bitbuf >>= n;
    br->bits -= n;
    return val;
}

PBRT_INLINE void inf_align_byte(InfBitReader *br) {
    u32 drop = br->bits & 7u;
    br->bitbuf >>= drop;
    br->bits -= drop;
    // Push whole buffered bytes back onto input stream for exact positioning.
    u32 whole = br->bits >> 3;
    br->in -= whole;
    br->bitbuf = 0;
    br->bits = 0;
}

// Entry encoding:
//   Direct:   bit31 = 0, bits 16..30 = symbol, bits 0..7 = bit_len (1..15)
//   Subtable: bit31 = 1, bits 16..30 = sub_offset, bits 0..7 = sub_bits (1..6)
//   Invalid:  0
constexpr u32 HUFF_LIT_ROOT_BITS  = 10;
constexpr u32 HUFF_DIST_ROOT_BITS = 8;
constexpr u32 HUFF_CL_ROOT_BITS   = 7;

typedef struct {
    u32 entries[1024 + 1024]; // root + subtables (worst-case 288 symbols with 10-bit root fits easily)
    u32 root_bits;
    u32 root_mask;
} HuffTable;

static bool huff_build(HuffTable *ht, const u8 *lengths, u32 num_syms, u32 root_bits,
                       bool allow_empty, bool allow_single) {
    u32 count[16] = {};
    u32 max_len = 0;
    u32 num_used = 0;
    for (u32 i = 0; i < num_syms; ++i) {
        u32 l = lengths[i];
        if (l > 15u)
            return false;
        if (l > 0) {
            ++count[l];
            ++num_used;
            if (l > max_len)
                max_len = l;
        }
    }

    ht->root_bits = root_bits;
    ht->root_mask = (1u << root_bits) - 1u;
    u32 root_size = 1u << root_bits;

    if (num_used == 0) {
        if (!allow_empty)
            return false;
        memset(ht->entries, 0, root_size * sizeof(u32));
        return true;
    }

    // Check Kraft's inequality (over-subscribed / incomplete).
    i32 left = 1;
    for (u32 l = 1; l <= 15; ++l) {
        left <<= 1;
        left -= (i32)count[l];
        if (left < 0)
            return false;
    }
    if (left > 0 && !(allow_single && num_used == 1 && max_len == 1))
        return false;

    u32 next_code[16] = {};
    u32 code = 0;
    for (u32 l = 1; l <= 15; ++l) {
        code = (code + count[l - 1]) << 1;
        next_code[l] = code;
    }

    // Store reversed codes & track max length per root prefix for subtable sizing.
    u16 sym_rev[320];
    u8  prefix_max[1024];
    memset(prefix_max, 0, root_size);
    memset(ht->entries, 0, root_size * sizeof(u32));

    for (u32 s = 0; s < num_syms; ++s) {
        u32 l = lengths[s];
        if (l == 0)
            continue;
        u16 c = (u16)(next_code[l]++);
        u16 r = bitrev_n(c, l);
        sym_rev[s] = r;
        if (l > root_bits) {
            u32 pref = r & ht->root_mask;
            if (l > prefix_max[pref])
                prefix_max[pref] = (u8)l;
        }
    }

    // Allocate subtables.
    u32 sub_pos = root_size;
    u32 total_cap = (u32)ARRAY_LEN(ht->entries);
    for (u32 p = 0; p < root_size; ++p) {
        if (prefix_max[p] > root_bits) {
            u32 sb = (u32)prefix_max[p] - root_bits;
            u32 sz = 1u << sb;
            if (sub_pos + sz > total_cap)
                return false;
            ht->entries[p] = 0x80000000u | (sub_pos << 16) | sb;
            memset(ht->entries + sub_pos, 0, sz * sizeof(u32));
            sub_pos += sz;
        }
    }

    // Fill root & subtable entries.
    for (u32 s = 0; s < num_syms; ++s) {
        u32 l = lengths[s];
        if (l == 0)
            continue;
        u32 r = sym_rev[s];
        if (l <= root_bits) {
            u32 entry = (s << 16) | l;
            u32 step = 1u << l;
            for (u32 idx = r; idx < root_size; idx += step)
                ht->entries[idx] = entry;
        } else {
            u32 pref = r & ht->root_mask;
            u32 pe = ht->entries[pref];
            u32 sub_off = (pe >> 16) & 0x7FFFu;
            u32 sb = pe & 0xFFu;
            u32 sl = l - root_bits;
            u32 entry = (s << 16) | sl;
            u32 step = 1u << sl;
            u32 sub_sz = 1u << sb;
            for (u32 idx = r >> root_bits; idx < sub_sz; idx += step)
                ht->entries[sub_off + idx] = entry;
        }
    }
    return true;
}

PBRT_INLINE i32 huff_decode(InfBitReader *br, const HuffTable *ht) {
    if (PBRT_UNLIKELY(br->bits < 15u))
        inf_refill(br);
    u32 e = ht->entries[br->bitbuf & ht->root_mask];
    if (PBRT_LIKELY((e & 0x80000000u) == 0)) {
        u32 len = e & 0xFFu;
        if (PBRT_UNLIKELY(len == 0 || br->bits < len))
            return -1;
        br->bitbuf >>= len;
        br->bits -= len;
        return (i32)(e >> 16);
    }
    // 2-level subtable lookup
    if (PBRT_UNLIKELY(br->bits < ht->root_bits))
        return -1;
    u32 sub_off = (e >> 16) & 0x7FFFu;
    u32 sb = e & 0xFFu;
    u32 sub_idx = (u32)((br->bitbuf >> ht->root_bits) & ((1u << sb) - 1u));
    u32 se = ht->entries[sub_off + sub_idx];
    u32 slen = se & 0xFFu;
    u32 total = ht->root_bits + slen;
    if (PBRT_UNLIKELY(slen == 0 || br->bits < total))
        return -1;
    br->bitbuf >>= total;
    br->bits -= total;
    return (i32)(se >> 16);
}

// ============================================================================
// Unified Inflate Core (fixed-cap or growable output)
// ============================================================================

typedef struct {
    u8   *data;
    usize len;
    usize cap;
    usize max_out;
    bool  growable;
} InfOutBuf;

static bool inf_out_ensure(InfOutBuf *ob, usize extra) {
    if (extra > ob->cap - ob->len) {
        if (!ob->growable)
            return false;
        usize need = ob->len + extra;
        if (need < ob->len) // overflow
            return false;
        usize limit = ob->max_out ? ob->max_out : (usize)(1024ull * 1024ull * 1024ull);
        if (need > limit)
            return false;
        usize ncap = ob->cap ? ob->cap : 4096;
        while (ncap < need) {
            if (ncap >= limit / 2) {
                ncap = limit;
                break;
            }
            ncap *= 2;
        }
        if (ncap < need)
            ncap = need;
        u8 *np = (u8 *)sys_realloc(ob->data, ncap);
        if (!np)
            return false;
        ob->data = np;
        ob->cap = ncap;
    }
    return true;
}

static bool inflate_core(const u8 *src, usize src_len, InfOutBuf *ob, usize *out_consumed) {
    if (!src && src_len > 0)
        return false;

    /* Concatenated gzip members share output storage, never a DEFLATE dictionary. */
    const usize history_start = ob->len;
    InfBitReader br = {
        .in     = src,
        .in_end = src + src_len,
        .bitbuf = 0,
        .bits   = 0,
    };

    HuffTable lit_tbl;
    HuffTable dist_tbl;
    bool ok = true;

    for (;;) {
        u32 bfinal = inf_read_bits(&br, 1, &ok);
        u32 btype  = inf_read_bits(&br, 2, &ok);
        if (!ok)
            return false;

        if (btype == 0) {
            // Stored (uncompressed) block
            inf_align_byte(&br);
            if ((usize)(br.in_end - br.in) < 4)
                return false;
            u16 len  = (u16)((u16)br.in[0] | ((u16)br.in[1] << 8));
            u16 nlen = (u16)((u16)br.in[2] | ((u16)br.in[3] << 8));
            br.in += 4;
            if ((u16)(len ^ 0xFFFFu) != nlen)
                return false;
            if ((usize)(br.in_end - br.in) < len)
                return false;
            if (!inf_out_ensure(ob, len))
                return false;
            if (len > 0) {
                memcpy(ob->data + ob->len, br.in, len);
                br.in += len;
                ob->len += len;
            }
        } else if (btype == 1 || btype == 2) {
            if (btype == 1) {
                u8 ll[288], dl[32];
                for (u32 i = 0; i <= 143; ++i) ll[i] = 8;
                for (u32 i = 144; i <= 255; ++i) ll[i] = 9;
                for (u32 i = 256; i <= 279; ++i) ll[i] = 7;
                for (u32 i = 280; i <= 287; ++i) ll[i] = 8;
                for (u32 i = 0; i < 32; ++i) dl[i] = 5;
                if (!huff_build(&lit_tbl, ll, 288, HUFF_LIT_ROOT_BITS, false, false))
                    return false;
                if (!huff_build(&dist_tbl, dl, 32, HUFF_DIST_ROOT_BITS, true, true))
                    return false;
            } else {
                u32 hlit  = inf_read_bits(&br, 5, &ok) + 257u;
                u32 hdist = inf_read_bits(&br, 5, &ok) + 1u;
                u32 hclen = inf_read_bits(&br, 4, &ok) + 4u;
                if (!ok || hlit > 286u || hdist > 30u || hclen > 19u)
                    return false;

                u8 cl_lens[19] = {};
                for (u32 i = 0; i < hclen; ++i) {
                    cl_lens[g_cl_order[i]] = (u8)inf_read_bits(&br, 3, &ok);
                    if (!ok)
                        return false;
                }
                HuffTable cl_tbl;
                if (!huff_build(&cl_tbl, cl_lens, 19, HUFF_CL_ROOT_BITS, false, true))
                    return false;

                u8 lens[286 + 32];
                u32 total = hlit + hdist;
                u32 idx = 0;
                while (idx < total) {
                    i32 sym = huff_decode(&br, &cl_tbl);
                    if (sym < 0)
                        return false;
                    if (sym < 16) {
                        lens[idx++] = (u8)sym;
                    } else if (sym == 16) {
                        if (idx == 0)
                            return false;
                        u32 rep = inf_read_bits(&br, 2, &ok) + 3u;
                        if (!ok || idx + rep > total)
                            return false;
                        u8 prev = lens[idx - 1];
                        for (u32 k = 0; k < rep; ++k)
                            lens[idx++] = prev;
                    } else if (sym == 17) {
                        u32 rep = inf_read_bits(&br, 3, &ok) + 3u;
                        if (!ok || idx + rep > total)
                            return false;
                        for (u32 k = 0; k < rep; ++k)
                            lens[idx++] = 0;
                    } else if (sym == 18) {
                        u32 rep = inf_read_bits(&br, 7, &ok) + 11u;
                        if (!ok || idx + rep > total)
                            return false;
                        for (u32 k = 0; k < rep; ++k)
                            lens[idx++] = 0;
                    } else {
                        return false;
                    }
                }
                if (lens[256] == 0) // EOB must have a code
                    return false;
                if (!huff_build(&lit_tbl, lens, hlit, HUFF_LIT_ROOT_BITS, false, true))
                    return false;
                if (!huff_build(&dist_tbl, lens + hlit, hdist, HUFF_DIST_ROOT_BITS, true, true))
                    return false;
            }

            // Decode Huffman block — fast register-cached inner loop when safe slack remains
            {
                const u8 *in      = br.in;
                const u8 *in_end  = br.in_end;
                const u8 *in_fast = (in_end - in >= 16) ? (in_end - 16) : in;
                u64       bitbuf  = br.bitbuf;
                u32       bits    = br.bits;
                u8       *out_ptr = ob->data;
                usize     out_len = ob->len;
                usize     out_cap = ob->cap;
                const u32 *lit_ent  = lit_tbl.entries;
                const u32 *dist_ent = dist_tbl.entries;
                const u32  lit_mask = lit_tbl.root_mask;
                const u32  dist_mask = dist_tbl.root_mask;

                // Fast loop: at least 16 input bytes and 266 output bytes available -> zero bounds checks!
                while (in < in_fast && out_len + 266 <= out_cap) {
                    if (bits < 48u) {
                        u64 w;
                        __builtin_memcpy(&w, in, 8);
                        bitbuf |= w << bits;
                        u32 consume = (63u - bits) >> 3;
                        in += consume;
                        bits += consume << 3;
                        bitbuf &= (1ull << bits) - 1ull;
                    }
                    u32 e = lit_ent[bitbuf & lit_mask];
                    i32 sym;
                    if (PBRT_LIKELY((e & 0x80000000u) == 0)) {
                        u32 len = e & 0xFFu;
                        if (PBRT_UNLIKELY(len == 0)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }
                        bitbuf >>= len;
                        bits -= len;
                        sym = (i32)(e >> 16);
                    } else {
                        u32 sub_off = (e >> 16) & 0x7FFFu;
                        u32 sb = e & 0xFFu;
                        u32 se = lit_ent[sub_off + (u32)((bitbuf >> HUFF_LIT_ROOT_BITS) & ((1u << sb) - 1u))];
                        u32 slen = se & 0xFFu;
                        if (PBRT_UNLIKELY(slen == 0)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }
                        u32 total = HUFF_LIT_ROOT_BITS + slen;
                        bitbuf >>= total;
                        bits -= total;
                        sym = (i32)(se >> 16);
                    }

                    if (sym < 256) {
                        out_ptr[out_len++] = (u8)sym;
                        // Try decoding a second back-to-back literal before refilling (common in PNGs!)
                        u32 e2 = lit_ent[bitbuf & lit_mask];
                        if (PBRT_LIKELY((e2 & 0x80000000u) == 0)) {
                            u32 len2 = e2 & 0xFFu;
                            i32 sym2 = (i32)(e2 >> 16);
                            if (sym2 < 256 && len2 > 0 && bits >= len2) {
                                bitbuf >>= len2;
                                bits -= len2;
                                out_ptr[out_len++] = (u8)sym2;
                            }
                        }
                        continue;
                    }
                    if (sym == 256) {
                        br.in = in;
                        br.bitbuf = bitbuf;
                        br.bits = bits;
                        ob->len = out_len;
                        goto block_done;
                    }

                    u32 li = (u32)(sym - 257);
                    if (PBRT_UNLIKELY(li >= 29u)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }
                    u32 length = g_len_base[li];
                    u32 lextra = g_len_extra[li];
                    if (lextra > 0) {
                        length += (u32)(bitbuf & ((1ull << lextra) - 1ull));
                        bitbuf >>= lextra;
                        bits -= lextra;
                    }

                    // Ensure >= 28 bits for dist huff (max 15) + dist extra (max 13)
                    if (bits < 28u) {
                        u64 w;
                        __builtin_memcpy(&w, in, 8);
                        bitbuf |= w << bits;
                        u32 consume = (63u - bits) >> 3;
                        in += consume;
                        bits += consume << 3;
                        bitbuf &= (1ull << bits) - 1ull;
                    }
                    u32 de = dist_ent[bitbuf & dist_mask];
                    i32 dsym;
                    if (PBRT_LIKELY((de & 0x80000000u) == 0)) {
                        u32 dlen = de & 0xFFu;
                        if (PBRT_UNLIKELY(dlen == 0)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }
                        bitbuf >>= dlen;
                        bits -= dlen;
                        dsym = (i32)(de >> 16);
                    } else {
                        u32 sub_off = (de >> 16) & 0x7FFFu;
                        u32 sb = de & 0xFFu;
                        u32 se = dist_ent[sub_off + (u32)((bitbuf >> HUFF_DIST_ROOT_BITS) & ((1u << sb) - 1u))];
                        u32 slen = se & 0xFFu;
                        if (PBRT_UNLIKELY(slen == 0)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }
                        u32 total = HUFF_DIST_ROOT_BITS + slen;
                        bitbuf >>= total;
                        bits -= total;
                        dsym = (i32)(se >> 16);
                    }
                    if (PBRT_UNLIKELY(dsym >= 30)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }
                    u32 dist = g_dist_base[dsym];
                    u32 dextra = g_dist_extra[dsym];
                    if (dextra > 0) {
                        dist += (u32)(bitbuf & ((1ull << dextra) - 1ull));
                        bitbuf >>= dextra;
                        bits -= dextra;
                    }
                    if (PBRT_UNLIKELY(dist == 0 || dist > out_len - history_start)) { br.in = in; br.bitbuf = bitbuf; br.bits = bits; ob->len = out_len; return false; }

                    u8 *dst = out_ptr + out_len;
                    const u8 *msrc = dst - dist;
                    if (dist >= 8) {
                        usize copied = 0;
                        do {
                            u64 w;
                            __builtin_memcpy(&w, msrc + copied, 8);
                            __builtin_memcpy(dst + copied, &w, 8);
                            copied += 8;
                        } while (copied < length);
                    } else if (dist == 1) {
                        u64 fill = (u64)msrc[0] * 0x0101010101010101ULL;
                        usize copied = 0;
                        do {
                            __builtin_memcpy(dst + copied, &fill, 8);
                            copied += 8;
                        } while (copied < length);
                    } else {
                        for (u32 i = 0; i < length; ++i)
                            dst[i] = msrc[i];
                    }
                    out_len += length;
                }

                // Sync back (re-mask upper bits invariant before tail loop)
                br.in = in;
                br.bits = bits;
                br.bitbuf = (bits < 64u) ? (bitbuf & ((1ull << bits) - 1ull)) : bitbuf;
                ob->len = out_len;
            }

            // Safe tail loop (near end of input or growable output buffer)
            for (;;) {
                i32 sym = huff_decode(&br, &lit_tbl);
                if (PBRT_UNLIKELY(sym < 0))
                    return false;
                if (sym < 256) {
                    if (PBRT_UNLIKELY(ob->len >= ob->cap)) {
                        if (!inf_out_ensure(ob, 1))
                            return false;
                    }
                    ob->data[ob->len++] = (u8)sym;
                } else if (sym == 256) {
                    break;
                } else {
                    u32 li = (u32)(sym - 257);
                    if (PBRT_UNLIKELY(li >= 29u))
                        return false;
                    u32 length = g_len_base[li];
                    u32 lextra = g_len_extra[li];
                    if (lextra > 0) {
                        if (PBRT_UNLIKELY(br.bits < lextra)) {
                            inf_refill(&br);
                            if (br.bits < lextra)
                                return false;
                        }
                        length += (u32)(br.bitbuf & ((1ull << lextra) - 1ull));
                        br.bitbuf >>= lextra;
                        br.bits -= lextra;
                    }

                    i32 dsym = huff_decode(&br, &dist_tbl);
                    if (PBRT_UNLIKELY(dsym < 0 || dsym >= 30))
                        return false;
                    u32 dist = g_dist_base[dsym];
                    u32 dextra = g_dist_extra[dsym];
                    if (dextra > 0) {
                        if (PBRT_UNLIKELY(br.bits < dextra)) {
                            inf_refill(&br);
                            if (br.bits < dextra)
                                return false;
                        }
                        dist += (u32)(br.bitbuf & ((1ull << dextra) - 1ull));
                        br.bitbuf >>= dextra;
                        br.bits -= dextra;
                    }

                    if (PBRT_UNLIKELY(dist == 0 || dist > ob->len - history_start))
                        return false;
                    if (PBRT_UNLIKELY(length > ob->cap - ob->len)) {
                        if (!inf_out_ensure(ob, length))
                            return false;
                    }

                    u8 *dst = ob->data + ob->len;
                    const u8 *msrc = dst - dist;
                    if (dist == 1) {
                        memset(dst, msrc[0], length);
                    } else if (dist >= 8 && ob->len + length + 8 <= ob->cap) {
                        usize copied = 0;
                        while (copied < length) {
                            u64 w;
                            __builtin_memcpy(&w, msrc + copied, 8);
                            __builtin_memcpy(dst + copied, &w, 8);
                            copied += 8;
                        }
                    } else if (dist >= length) {
                        memcpy(dst, msrc, length);
                    } else {
                        for (u32 i = 0; i < length; ++i)
                            dst[i] = msrc[i];
                    }
                    ob->len += length;
                }
            }
            block_done: ;
        } else {
            return false; // btype == 3 reserved
        }

        if (bfinal)
            break;
    }

    inf_align_byte(&br);
    if (out_consumed)
        *out_consumed = (usize)(br.in - src);
    return true;
}

// ============================================================================
// Public Inflate / Zlib / Gzip Decompressors
// ============================================================================

isize c_inflate_raw_into(const u8 *src, usize src_len, u8 *dst, usize dst_cap) {
    if (!src || (!dst && dst_cap > 0))
        return -1;
    InfOutBuf ob = {
        .data     = dst,
        .len      = 0,
        .cap      = dst_cap,
        .max_out  = dst_cap,
        .growable = false,
    };
    if (!inflate_core(src, src_len, &ob, nullptr))
        return -1;
    return (isize)ob.len;
}

u8 *c_inflate_raw(const u8 *src, usize src_len, usize *out_len, usize max_out) {
    if (out_len)
        *out_len = 0;
    if (!src)
        return nullptr;
    usize init_cap = src_len < 1024 ? 4096 : (src_len * 3);
    if (max_out > 0 && init_cap > max_out)
        init_cap = max_out;
    if (init_cap < 64)
        init_cap = 64;
    u8 *buf = (u8 *)sys_alloc(init_cap);
    if (!buf)
        return nullptr;
    InfOutBuf ob = {
        .data     = buf,
        .len      = 0,
        .cap      = init_cap,
        .max_out  = max_out,
        .growable = true,
    };
    if (!inflate_core(src, src_len, &ob, nullptr)) {
        sys_free(ob.data);
        return nullptr;
    }
    if (out_len)
        *out_len = ob.len;
    return ob.data;
}

static bool zlib_check_header(const u8 *src, usize src_len) {
    if (!src || src_len < 6)
        return false;
    u8 cmf = src[0];
    u8 flg = src[1];
    if ((cmf & 0x0Fu) != 8u)
        return false;
    if ((cmf >> 4) > 7u)
        return false;
    if ((((u32)cmf << 8) | (u32)flg) % 31u != 0u)
        return false;
    if ((flg & 0x20u) != 0u) // FDICT not supported
        return false;
    return true;
}

static bool zlib_check_trailer(const u8 *src, usize src_len, usize consumed, const u8 *out, usize out_len) {
    if (2 + consumed + 4 > src_len)
        return false;
    const u8 *t = src + 2 + consumed;
    u32 expected = ((u32)t[0] << 24) | ((u32)t[1] << 16) | ((u32)t[2] << 8) | (u32)t[3];
    u32 actual = c_adler32(1u, out, out_len);
    return actual == expected;
}

isize c_zlib_decompress_into(const u8 *src, usize src_len, u8 *dst, usize dst_cap) {
    if (!zlib_check_header(src, src_len) || (!dst && dst_cap > 0))
        return -1;
    InfOutBuf ob = {
        .data     = dst,
        .len      = 0,
        .cap      = dst_cap,
        .max_out  = dst_cap,
        .growable = false,
    };
    usize consumed = 0;
    if (!inflate_core(src + 2, src_len - 2, &ob, &consumed))
        return -1;
    if (!zlib_check_trailer(src, src_len, consumed, ob.data, ob.len))
        return -1;
    return (isize)ob.len;
}

u8 *c_zlib_decompress(const u8 *src, usize src_len, usize *out_len) {
    if (out_len)
        *out_len = 0;
    if (!zlib_check_header(src, src_len))
        return nullptr;
    usize init_cap = src_len < 1024 ? 4096 : (src_len * 3);
    u8 *buf = (u8 *)sys_alloc(init_cap);
    if (!buf)
        return nullptr;
    InfOutBuf ob = {
        .data     = buf,
        .len      = 0,
        .cap      = init_cap,
        .max_out  = 0,
        .growable = true,
    };
    usize consumed = 0;
    if (!inflate_core(src + 2, src_len - 2, &ob, &consumed)) {
        sys_free(ob.data);
        return nullptr;
    }
    if (!zlib_check_trailer(src, src_len, consumed, ob.data, ob.len)) {
        sys_free(ob.data);
        return nullptr;
    }
    if (out_len)
        *out_len = ob.len;
    return ob.data;
}

u8 *c_gzip_decompress(const u8 *src, usize src_len, usize *out_len) {
    if (out_len)
        *out_len = 0;
    if (!src || src_len < 18)
        return nullptr;

    usize init_cap = src_len < 1024 ? 4096 : (src_len * 3);
    u8 *buf = (u8 *)sys_alloc(init_cap);
    if (!buf)
        return nullptr;
    InfOutBuf ob = {
        .data     = buf,
        .len      = 0,
        .cap      = init_cap,
        .max_out  = 0,
        .growable = true,
    };

    usize pos = 0;
    while (pos < src_len) {
        if (src_len - pos < 18) {
            sys_free(ob.data);
            return nullptr;
        }
        if (src[pos] != 0x1Fu || src[pos + 1] != 0x8Bu || src[pos + 2] != 8u) {
            sys_free(ob.data);
            return nullptr;
        }
        const usize header_start = pos;
        u8 flg = src[pos + 3];
        if ((flg & 0xE0u) != 0) {
            sys_free(ob.data);
            return nullptr;
        }
        pos += 10;
        if (flg & 0x04u) { // FEXTRA
            if (src_len - pos < 2) { sys_free(ob.data); return nullptr; }
            u16 xlen = (u16)((u16)src[pos] | ((u16)src[pos + 1] << 8));
            pos += 2;
            if (src_len - pos < xlen) { sys_free(ob.data); return nullptr; }
            pos += xlen;
        }
        if (flg & 0x08u) { // FNAME
            while (pos < src_len && src[pos] != 0) ++pos;
            if (pos >= src_len) { sys_free(ob.data); return nullptr; }
            ++pos;
        }
        if (flg & 0x10u) { // FCOMMENT
            while (pos < src_len && src[pos] != 0) ++pos;
            if (pos >= src_len) { sys_free(ob.data); return nullptr; }
            ++pos;
        }
        if (flg & 0x02u) { // FHCRC
            if (src_len - pos < 2) { sys_free(ob.data); return nullptr; }
            u16 expected = (u16)((u16)src[pos] | ((u16)src[pos + 1] << 8));
            if ((u16)c_crc32(0u, src + header_start, pos - header_start) != expected) {
                sys_free(ob.data);
                return nullptr;
            }
            pos += 2;
        }

        usize member_start = ob.len;
        usize consumed = 0;
        if (!inflate_core(src + pos, src_len - pos, &ob, &consumed)) {
            sys_free(ob.data);
            return nullptr;
        }
        pos += consumed;
        if (src_len - pos < 8) {
            sys_free(ob.data);
            return nullptr;
        }
        u32 exp_crc = (u32)src[pos] | ((u32)src[pos + 1] << 8) |
                      ((u32)src[pos + 2] << 16) | ((u32)src[pos + 3] << 24);
        u32 exp_sz  = (u32)src[pos + 4] | ((u32)src[pos + 5] << 8) |
                      ((u32)src[pos + 6] << 16) | ((u32)src[pos + 7] << 24);
        pos += 8;

        usize member_len = ob.len - member_start;
        u32 act_crc = c_crc32(0u, ob.data + member_start, member_len);
        if (act_crc != exp_crc || (u32)member_len != exp_sz) {
            sys_free(ob.data);
            return nullptr;
        }
    }

    if (out_len)
        *out_len = ob.len;
    return ob.data;
}

// ============================================================================
// DEFLATE Compressor (Stored blocks for level 0; LZ77 + Fixed Huffman + stored fallback)
// ============================================================================

typedef struct {
    u8   *data;
    usize len;
    usize cap;
    u64   bitbuf;
    u32   bits;
} DefBitWriter;

static bool bw_init(DefBitWriter *bw, usize init_cap) {
    if (init_cap < 64)
        init_cap = 64;
    bw->data = (u8 *)sys_alloc(init_cap);
    if (!bw->data)
        return false;
    bw->len = 0;
    bw->cap = init_cap;
    bw->bitbuf = 0;
    bw->bits = 0;
    return true;
}

static bool bw_grow(DefBitWriter *bw, usize need) {
    if (bw->len + need <= bw->cap)
        return true;
    usize ncap = bw->cap * 2;
    while (ncap < bw->len + need)
        ncap *= 2;
    u8 *np = (u8 *)sys_realloc(bw->data, ncap);
    if (!np)
        return false;
    bw->data = np;
    bw->cap = ncap;
    return true;
}

PBRT_INLINE bool bw_put_bits(DefBitWriter *bw, u32 val, u32 n) {
    bw->bitbuf |= (u64)val << bw->bits;
    bw->bits += n;
    if (bw->bits >= 32u) {
        if (PBRT_UNLIKELY(bw->len + 8 > bw->cap)) {
            if (!bw_grow(bw, 8))
                return false;
        }
        u32 lo = (u32)bw->bitbuf;
        __builtin_memcpy(bw->data + bw->len, &lo, 4);
        bw->len += 4;
        bw->bitbuf >>= 32;
        bw->bits -= 32u;
    }
    return true;
}

static bool bw_flush(DefBitWriter *bw) {
    if (bw->len + 8 > bw->cap && !bw_grow(bw, 8))
        return false;
    while (bw->bits > 0) {
        bw->data[bw->len++] = (u8)(bw->bitbuf & 0xFFu);
        bw->bitbuf >>= 8;
        bw->bits = bw->bits >= 8u ? (bw->bits - 8u) : 0u;
    }
    bw->bitbuf = 0;
    return true;
}

PBRT_INLINE bool bw_put_fixed_lit(DefBitWriter *bw, u32 sym) {
    u32 code, len;
    if (sym <= 143u) {
        code = 0x30u + sym;
        len = 8u;
    } else if (sym <= 255u) {
        code = 0x190u + (sym - 144u);
        len = 9u;
    } else if (sym <= 279u) {
        code = sym - 256u;
        len = 7u;
    } else {
        code = 0xC0u + (sym - 280u);
        len = 8u;
    }
    return bw_put_bits(bw, bitrev_n((u16)code, len), len);
}

PBRT_INLINE bool bw_put_fixed_match(DefBitWriter *bw, u32 length, u32 dist) {
    // Find length code (257..285)
    u32 li = 28u;
    if (length < 258u) {
        u32 lo = 0, hi = 28;
        while (lo < hi) {
            u32 mid = (lo + hi + 1) >> 1;
            if (g_len_base[mid] <= length)
                lo = mid;
            else
                hi = mid - 1;
        }
        li = lo;
    }
    if (!bw_put_fixed_lit(bw, 257u + li))
        return false;
    u32 lextra = g_len_extra[li];
    if (lextra > 0 && !bw_put_bits(bw, length - g_len_base[li], lextra))
        return false;

    // Find distance code (0..29)
    u32 lo = 0, hi = 29;
    while (lo < hi) {
        u32 mid = (lo + hi + 1) >> 1;
        if (g_dist_base[mid] <= dist)
            lo = mid;
        else
            hi = mid - 1;
    }
    u32 di = lo;
    if (!bw_put_bits(bw, bitrev_n((u16)di, 5u), 5u))
        return false;
    u32 dextra = g_dist_extra[di];
    if (dextra > 0 && !bw_put_bits(bw, dist - g_dist_base[di], dextra))
        return false;
    return true;
}

static u8 *deflate_stored(const u8 *src, usize src_len, usize *out_len) {
    usize nblocks = src_len == 0 ? 1 : ((src_len + 65534) / 65535);
    usize total = src_len + nblocks * 5;
    u8 *out = (u8 *)sys_alloc(total);
    if (!out)
        return nullptr;
    usize pos = 0, opos = 0;
    for (usize b = 0; b < nblocks; ++b) {
        usize rem = src_len - pos;
        u16 blen = rem > 65535 ? 65535u : (u16)rem;
        bool last = (b + 1 == nblocks);
        out[opos++] = last ? 0x01u : 0x00u;
        out[opos++] = (u8)(blen & 0xFFu);
        out[opos++] = (u8)(blen >> 8);
        u16 nblen = (u16)~blen;
        out[opos++] = (u8)(nblen & 0xFFu);
        out[opos++] = (u8)(nblen >> 8);
        if (blen > 0) {
            memcpy(out + opos, src + pos, blen);
            opos += blen;
            pos += blen;
        }
    }
    if (out_len)
        *out_len = opos;
    return out;
}

PBRT_INLINE u32 lz_hash3(const u8 *p) {
    u32 v = (u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16);
    return (v * 2654435761u) >> 17; // 15-bit hash (32768 buckets)
}

u8 *c_deflate_raw(const u8 *src, usize src_len, usize *out_len, i32 level) {
    if (out_len)
        *out_len = 0;
    if (!src && src_len > 0)
        return nullptr;
    if (level <= 0 || src_len < 16)
        return deflate_stored(src, src_len, out_len);

    constexpr u32 HASH_SIZE = 32768u;
    constexpr u32 WIN_SIZE  = 32768u;
    constexpr u32 WIN_MASK  = WIN_SIZE - 1u;
    u32 max_chain = level <= 2 ? 4u : (level <= 6 ? 16u : 48u);

    i32 *head = (i32 *)sys_alloc(HASH_SIZE * sizeof(i32));
    i32 *prev = (i32 *)sys_alloc(WIN_SIZE * sizeof(i32));
    if (!head || !prev) {
        sys_free(head);
        sys_free(prev);
        return nullptr;
    }
    memset(head, 0xFF, HASH_SIZE * sizeof(i32)); // -1
    memset(prev, 0xFF, WIN_SIZE * sizeof(i32));

    DefBitWriter bw;
    if (!bw_init(&bw, src_len + 64)) {
        sys_free(head);
        sys_free(prev);
        return nullptr;
    }

    // BFINAL=1, BTYPE=01 (Fixed Huffman) => bits 0b011 = 3
    bool ok = bw_put_bits(&bw, 3u, 3u);

    usize i = 0;
    while (ok && i < src_len) {
        u32 best_len = 0;
        u32 best_dist = 0;
        if (i + 3 <= src_len) {
            u32 h = lz_hash3(src + i);
            i32 cur = head[h];
            prev[i & WIN_MASK] = cur;
            head[h] = (i32)i;

            usize max_len = src_len - i;
            if (max_len > 258)
                max_len = 258;

            u32 chain = max_chain;
            while (cur >= 0 && chain-- > 0) {
                usize dist = i - (usize)cur;
                if (dist == 0 || dist > WIN_SIZE)
                    break;
                const u8 *a = src + cur;
                const u8 *b = src + i;
                if (a[best_len] == b[best_len] && a[0] == b[0] && a[1] == b[1] && a[2] == b[2]) {
                    u32 mlen = 3;
                    while (mlen < max_len && a[mlen] == b[mlen])
                        ++mlen;
                    if (mlen > best_len) {
                        best_len = mlen;
                        best_dist = (u32)dist;
                        if (best_len >= 128 || best_len == max_len)
                            break;
                    }
                }
                i32 nxt = prev[(usize)cur & WIN_MASK];
                if (nxt >= cur)
                    break;
                cur = nxt;
            }
        }

        if (best_len >= 3u) {
            ok = bw_put_fixed_match(&bw, best_len, best_dist);
            // Insert intermediate positions into hash chain for better ratios
            usize end_pos = i + best_len;
            usize step_lim = end_pos;
            if (step_lim + 2 > src_len)
                step_lim = src_len > 2 ? src_len - 2 : 0;
            for (usize p = i + 1; p < step_lim; ++p) {
                u32 h = lz_hash3(src + p);
                prev[p & WIN_MASK] = head[h];
                head[h] = (i32)p;
            }
            i = end_pos;
        } else {
            ok = bw_put_fixed_lit(&bw, src[i]);
            ++i;
        }
    }

    if (ok)
        ok = bw_put_fixed_lit(&bw, 256u); // EOB
    if (ok)
        ok = bw_flush(&bw);

    sys_free(head);
    sys_free(prev);

    if (!ok) {
        sys_free(bw.data);
        return nullptr;
    }

    // Fallback to stored block if fixed Huffman expanded the data
    usize stored_sz = src_len + ((src_len + 65534) / 65535) * 5;
    if (bw.len > stored_sz) {
        sys_free(bw.data);
        return deflate_stored(src, src_len, out_len);
    }
    if (out_len)
        *out_len = bw.len;
    return bw.data;
}

u8 *c_zlib_compress(const u8 *src, usize src_len, usize *out_len, i32 level) {
    if (out_len)
        *out_len = 0;
    usize raw_len = 0;
    u8 *raw = c_deflate_raw(src, src_len, &raw_len, level);
    if (!raw)
        return nullptr;
    usize total = 2 + raw_len + 4;
    u8 *out = (u8 *)sys_alloc(total);
    if (!out) {
        sys_free(raw);
        return nullptr;
    }
    // CMF=0x78 (32K deflate), FLG=0x01 (fastest) or 0x9C (default); both satisfy (CMF*256+FLG)%31==0
    out[0] = 0x78u;
    out[1] = (level <= 0) ? 0x01u : 0x9Cu;
    memcpy(out + 2, raw, raw_len);
    sys_free(raw);
    u32 adler = c_adler32(1u, src, src_len);
    out[2 + raw_len + 0] = (u8)(adler >> 24);
    out[2 + raw_len + 1] = (u8)(adler >> 16);
    out[2 + raw_len + 2] = (u8)(adler >> 8);
    out[2 + raw_len + 3] = (u8)(adler & 0xFFu);
    if (out_len)
        *out_len = total;
    return out;
}

u8 *c_gzip_compress(const u8 *src, usize src_len, usize *out_len, i32 level) {
    if (out_len)
        *out_len = 0;
    usize raw_len = 0;
    u8 *raw = c_deflate_raw(src, src_len, &raw_len, level);
    if (!raw)
        return nullptr;
    usize total = 10 + raw_len + 8;
    u8 *out = (u8 *)sys_alloc(total);
    if (!out) {
        sys_free(raw);
        return nullptr;
    }
    out[0] = 0x1Fu; out[1] = 0x8Bu; out[2] = 0x08u; out[3] = 0x00u;
    out[4] = 0x00u; out[5] = 0x00u; out[6] = 0x00u; out[7] = 0x00u;
    out[8] = 0x00u; out[9] = 0xFFu;
    memcpy(out + 10, raw, raw_len);
    sys_free(raw);
    u32 crc = c_crc32(0u, src, src_len);
    u32 isz = (u32)src_len;
    usize off = 10 + raw_len;
    out[off + 0] = (u8)(crc & 0xFFu);
    out[off + 1] = (u8)((crc >> 8) & 0xFFu);
    out[off + 2] = (u8)((crc >> 16) & 0xFFu);
    out[off + 3] = (u8)(crc >> 24);
    out[off + 4] = (u8)(isz & 0xFFu);
    out[off + 5] = (u8)((isz >> 8) & 0xFFu);
    out[off + 6] = (u8)((isz >> 16) & 0xFFu);
    out[off + 7] = (u8)(isz >> 24);
    if (out_len)
        *out_len = total;
    return out;
}
