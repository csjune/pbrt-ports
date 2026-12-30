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
    // Map (identity scale 0.5, translation (1, 2, 3) -> world = 0.5*idx + (1,2,3), inv = 2*(world - (1,2,3)))
    f32 mat[9]  = {0.5f,0,0, 0,0.5f,0, 0,0,0.5f};
    f32 imat[9] = {2.0f,0,0, 0,2.0f,0, 0,0,2.0f};
    f32 vec[3]  = {1.0f, 2.0f, 3.0f};
    memcpy(g + 296, mat, 36);
    memcpy(g + 332, imat, 36);
    memcpy(g + 368, vec, 12);
    for (int i = 0; i < 9; ++i) {
        wr_f64(g + 384 + 8*i, mat[i]);
        wr_f64(g + 456 + 8*i, imat[i]);
    }
    for (int i = 0; i < 3; ++i)
        wr_f64(g + 528 + 8*i, vec[i]);
    // World bbox: [1, 4.5] x [2, 5.5] x [3, 6.5]
    wr_f64(g + 560, 1.0); wr_f64(g + 568, 2.0); wr_f64(g + 576, 3.0);
    wr_f64(g + 584, 4.5); wr_f64(g + 592, 5.5); wr_f64(g + 600, 6.5);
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
