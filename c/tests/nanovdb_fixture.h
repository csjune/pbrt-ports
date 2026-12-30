// Shared single-leaf NanoVDB test grid and little-endian field writers.
#pragma once

#include "sys/mem.h"
#include "sys/types.h"

static u64 test_nvdb_strhash(const char *s) {
    u64 h = 0;
    for (const u8 *p = (const u8 *)s; *p; ++p)
        h = h * 67ull + (u64)(*p) + (h >> 56);
    return h;
}

static void wr_u16(u8 *p, u16 v) { memcpy(p, &v, 2); }
static void wr_u32(u8 *p, u32 v) { memcpy(p, &v, 4); }
static void wr_i32(u8 *p, i32 v) { memcpy(p, &v, 4); }
static void wr_u64(u8 *p, u64 v) { memcpy(p, &v, 8); }
static void wr_i64(u8 *p, i64 v) { memcpy(p, &v, 8); }
static void wr_f32(u8 *p, f32 v) { memcpy(p, &v, 4); }
static void wr_f64(u8 *p, f64 v) { memcpy(p, &v, 8); }

// Offsets for the float variant below.
enum {
    TEST_NVDB_UPPER = 736 + 64 + 32,
    TEST_NVDB_LOWER = TEST_NVDB_UPPER + 270400,
    TEST_NVDB_LEAF = TEST_NVDB_LOWER + 33856,
    TEST_NVDB_VALUES = TEST_NVDB_LEAF + 96,
};

static void test_nvdb_map(u8 *g, f64 scale, f64 tx, f64 ty, f64 tz, f64 extent) {
    const f64 origin[3] = {tx, ty, tz};
    for (int a = 0; a < 3; ++a) {
        wr_f32(g + 296 + 16*a, (f32)scale);
        wr_f32(g + 332 + 16*a, (f32)(1 / scale));
        wr_f32(g + 368 + 4*a, (f32)origin[a]);
        wr_f64(g + 384 + 32*a, scale);
        wr_f64(g + 456 + 32*a, 1 / scale);
        wr_f64(g + 528 + 8*a, origin[a]);
        wr_f64(g + 560 + 8*a, origin[a]);
        wr_f64(g + 584 + 8*a, origin[a] + extent);
    }
}

// Build a minimal valid single-leaf NanoVDB grid buffer at origin (0,0,0) for any supported grid_type
static u8 *make_synth_nvdb_grid(u32 grid_type, u8 fpn_bits_code, f32 v000, f32 v123, f32 v777, usize *out_sz) {
    bool is_dbl = (grid_type == 2);
    usize root_hdr = is_dbl ? 96u : 64u;
    usize leaf_sz = 2144u;
    if (grid_type == 2) leaf_sz = 4224u;
    else if (grid_type == 9 || grid_type == 15) leaf_sz = 1120u;
    else if (grid_type == 13) leaf_sz = 352u;
    else if (grid_type == 14) leaf_sz = 608u;
    else if (grid_type == 16) leaf_sz = 96u + ((usize)1u << fpn_bits_code) * 64u;

    usize root_off  = 672u + 64u;
    usize upper_off = root_off + root_hdr + 32u; // 1 root tile
    usize lower_off = upper_off + 270400u;
    usize leaf_off  = lower_off + 33856u;
    usize tot       = leaf_off + leaf_sz;

    u8 *g = (u8 *)sys_alloc_zero(tot);
    // GridData (672B)
    wr_u64(g + 0, 0x304244566f6e614eull);
    wr_u32(g + 16, 32u << 21); // version 32.0.0
    wr_u32(g + 20, 2u | 4u);   // HasBBox | HasMinMax
    wr_u64(g + 32, (u64)tot);
    test_nvdb_map(g, 0.5, 1, 2, 3, 3.5);
    wr_u32(g + 632, 2u); // FogVolume
    wr_u32(g + 636, grid_type);

    // TreeData (at 672)
    wr_u64(g + 672 + 24, (u64)(root_off - 672u));
    wr_u64(g + 672 + 56, 3ull);

    // RootData
    wr_i32(g + root_off + 0, 0); wr_i32(g + root_off + 4, 0); wr_i32(g + root_off + 8, 0);
    wr_i32(g + root_off + 12, 7); wr_i32(g + root_off + 16, 7); wr_i32(g + root_off + 20, 7);
    wr_u32(g + root_off + 24, 1u); // table_size = 1
    f32 maxv = f32_max(v000, f32_max(v123, v777));
    if (is_dbl) {
        wr_f64(g + root_off + 32, 0.0);
        wr_f64(g + root_off + 40, 0.0);
        wr_f64(g + root_off + 48, (f64)maxv);
    } else {
        wr_f32(g + root_off + 28, 0.0f);
        wr_f32(g + root_off + 32, 0.0f);
        wr_f32(g + root_off + 36, maxv);
    }
    // Root tile 0 -> key 0 (covers [0..4095]^3), child = upper_off - root_off
    u8 *rt0 = g + root_off + root_hdr;
    wr_u64(rt0 + 0, 0ull);
    wr_i64(rt0 + 8, (i64)(upper_off - root_off));

    // Upper node -> slot 0 points to lower
    wr_u64(g + upper_off + 24, 2ull);
    wr_u64(g + upper_off + 4128, 1ull); // child mask bit 0
    if (is_dbl) wr_f64(g + upper_off + 8232, (f64)maxv);
    else        wr_f32(g + upper_off + 8228, maxv);
    wr_i64(g + upper_off + 8256, (i64)(lower_off - upper_off));

    // Lower node -> slot 0 points to leaf
    wr_u64(g + lower_off + 24, 2ull);
    wr_u64(g + lower_off + 544, 1ull); // child mask bit 0
    if (is_dbl) wr_f64(g + lower_off + 1064, (f64)maxv);
    else        wr_f32(g + lower_off + 1060, maxv);
    wr_i64(g + lower_off + 1088, (i64)(leaf_off - lower_off));

    // LeafData
    u8 *lf = g + leaf_off;
    lf[15] = (u8)(2u | (grid_type == 16 ? (fpn_bits_code << 5) : 0u));
    u32 idx0 = 0u;
    u32 idx1 = (1u << 6) | (2u << 3) | 3u;
    u32 idx2 = (7u << 6) | (7u << 3) | 7u;

    if (grid_type == 1) {
        wr_f32(lf + 84, maxv);
        wr_f32(lf + 96 + idx0 * 4u, v000);
        wr_f32(lf + 96 + idx1 * 4u, v123);
        wr_f32(lf + 96 + idx2 * 4u, v777);
    } else if (grid_type == 2) {
        wr_f64(lf + 88, (f64)maxv);
        wr_f64(lf + 128 + idx0 * 8u, (f64)v000);
        wr_f64(lf + 128 + idx1 * 8u, (f64)v123);
        wr_f64(lf + 128 + idx2 * 8u, (f64)v777);
    } else if (grid_type == 9) {
        wr_f32(lf + 84, maxv);
        wr_u16(lf + 96 + idx0 * 2u, f32_to_half(v000));
        wr_u16(lf + 96 + idx1 * 2u, f32_to_half(v123));
        wr_u16(lf + 96 + idx2 * 2u, f32_to_half(v777));
    } else {
        // Quantized Fp4 / Fp8 / Fp16 / FpN: mn = 0.0, q = maxv / max_code
        u32 bits = (grid_type == 13) ? 4u : (grid_type == 14) ? 8u : (grid_type == 15) ? 16u : (1u << fpn_bits_code);
        u32 max_code = (1u << bits) - 1u;
        f32 q = maxv / (f32)max_code;
        wr_f32(lf + 80, 0.0f);
        wr_f32(lf + 84, q);
        wr_u16(lf + 90, (u16)max_code);
        u32 idxs[3] = {idx0, idx1, idx2};
        f32 vals[3] = {v000, v123, v777};
        for (int m = 0; m < 3; ++m) {
            u32 code = (u32)(vals[m] / q + 0.5f);
            if (code > max_code) code = max_code;
            u32 vi = idxs[m];
            if (bits == 1u)      lf[96 + (vi >> 3)] |= (u8)((code & 1u) << (vi & 7u));
            else if (bits == 2u) lf[96 + (vi >> 2)] |= (u8)((code & 3u) << ((vi & 3u) << 1));
            else if (bits == 4u) lf[96 + (vi >> 1)] |= (u8)((code & 15u) << ((vi & 1u) << 2));
            else if (bits == 8u) lf[96 + vi] = (u8)code;
            else                 wr_u16(lf + 96 + vi * 2u, (u16)code);
        }
    }

    *out_sz = tot;
    return g;
}
