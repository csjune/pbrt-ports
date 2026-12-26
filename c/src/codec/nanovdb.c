// c/src/codec/nanovdb.c — Zero-libc NanoVDB 32.x (.nvdb) grid reader, trilinear sampler & MajorantGrid builder.
// Supports uncompressed (codec 0) & ZIP-compressed (codec 1) multi-segment / multi-grid .nvdb files,
// Float, Double, Half, Fp4, Fp8, Fp16, and FpN leaf encodings, 3-level cached ReadAccessor,
// and hierarchical parallel MajorantGrid construction.

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"
#include "sys/types.h"

constexpr u64 NVDB_MAGIC = 0x304244566f6e614eull; // "NanoVDB0"

typedef enum : u32 {
    NVDB_TYPE_UNKNOWN = 0,
    NVDB_TYPE_FLOAT   = 1,
    NVDB_TYPE_DOUBLE  = 2,
    NVDB_TYPE_HALF    = 9,
    NVDB_TYPE_FP4     = 13,
    NVDB_TYPE_FP8     = 14,
    NVDB_TYPE_FP16    = 15,
    NVDB_TYPE_FPN     = 16,
} NvdbGridType;

typedef struct {
    u64 key;
    u32 tile_idx;
    u32 occupied;
} NvdbRootSlot;

struct CNanoVdbGrid {
    u8           *data;
    usize         data_size;
    usize         root_off;
    u32           grid_type;
    u32           grid_class;
    u32           grid_flags;
    u32           root_table_size;
    f32           background;
    f32           min_val;
    f32           max_val;
    f32           inv_mat_f[9]; // row-major 3x3 world -> index
    f32           vec_f[3];     // world -> index translation
    Float         wmin[3];
    Float         wmax[3];
    i32           imin[3];
    i32           imax[3];
    u64           active_voxel_count;
    NvdbRootSlot *root_hash;
    u32           hash_mask;
    // Cached layout offsets (depend on Float vs Double value type in root/internal nodes)
    usize         root_hdr_size;
    usize         tile_val_off;
    usize         upper_max_off;
    usize         lower_max_off;
    bool          is_double_tree;
};

// Alias internal name to public CNanoVdbAccessor from codec.h
typedef CNanoVdbAccessor NvdbAccessor;

PBRT_INLINE u16 rd_u16(const u8 *p) { u16 v; memcpy(&v, p, 2); return v; }
PBRT_INLINE u32 rd_u32(const u8 *p) { u32 v; memcpy(&v, p, 4); return v; }
PBRT_INLINE i32 rd_i32(const u8 *p) { i32 v; memcpy(&v, p, 4); return v; }
PBRT_INLINE u64 rd_u64(const u8 *p) { u64 v; memcpy(&v, p, 8); return v; }
PBRT_INLINE i64 rd_i64(const u8 *p) { i64 v; memcpy(&v, p, 8); return v; }
PBRT_INLINE f32 rd_f32(const u8 *p) { f32 v; memcpy(&v, p, 4); return v; }
PBRT_INLINE f64 rd_f64(const u8 *p) { f64 v; memcpy(&v, p, 8); return v; }

PBRT_INLINE u64 nvdb_string_hash(const char *s) {
    if (!s) return 0;
    u64 h = 0;
    for (const u8 *p = (const u8 *)s; *p; ++p)
        h = h * 67ull + (u64)(*p) + (h >> 56);
    return h;
}

static bool nvdb_name_eq(const u8 *raw, usize raw_len, const char *want, usize want_len) {
    usize k = 0;
    while (k < raw_len && raw[k] != 0)
        ++k;
    if (k != want_len)
        return false;
    return k == 0 || memcmp(raw, want, k) == 0;
}

PBRT_INLINE u64 nvdb_hash_key(u64 key) {
    key ^= key >> 33;
    key *= 0xff51afd7ed558ccdull;
    key ^= key >> 33;
    return key;
}

PBRT_INLINE u64 nvdb_coord_to_root_key(i32 i, i32 j, i32 k) {
    u64 ku = (u64)((u32)k >> 12);
    u64 ju = (u64)((u32)j >> 12);
    u64 iu = (u64)((u32)i >> 12);
    return ku | (ju << 21) | (iu << 42);
}

static bool nvdb_grid_type_supported(u32 gt) {
    return gt == NVDB_TYPE_FLOAT || gt == NVDB_TYPE_DOUBLE || gt == NVDB_TYPE_HALF ||
           gt == NVDB_TYPE_FP4 || gt == NVDB_TYPE_FP8 || gt == NVDB_TYPE_FP16 ||
           gt == NVDB_TYPE_FPN;
}

PBRT_INLINE usize nvdb_leaf_min_bytes(u32 gt) {
    switch (gt) {
        case NVDB_TYPE_FLOAT:  return 2144; // 96 + 512*4
        case NVDB_TYPE_DOUBLE: return 4224; // 128 + 512*8
        case NVDB_TYPE_HALF:   return 1120; // 96 + 512*2
        case NVDB_TYPE_FP4:    return 352;  // 96 + 256
        case NVDB_TYPE_FP8:    return 608;  // 96 + 512
        case NVDB_TYPE_FP16:   return 1120; // 96 + 1024
        case NVDB_TYPE_FPN:    return 96;   // variable: 96 + bitWidth*64 (checked per leaf)
        default:               return 2144;
    }
}

PBRT_INLINE bool nvdb_leaf_in_bounds(const CNanoVdbGrid *g, usize lf_off) {
    if (lf_off < 672 || lf_off >= g->data_size)
        return false;
    usize rem = g->data_size - lf_off;
    if (g->grid_type == NVDB_TYPE_FPN) {
        if (rem < 96) return false;
        u8 flags = g->data[lf_off + 15];
        u32 b = (u32)(flags >> 5);
        if (b > 4u) b = 4u;
        usize need = 96u + ((usize)1u << b) * 64u;
        return rem >= need;
    }
    return rem >= nvdb_leaf_min_bytes(g->grid_type);
}

PBRT_INLINE f32 nvdb_leaf_decode_voxel(const CNanoVdbGrid *g, usize lf_off, u32 vidx) {
    const u8 *leaf = g->data + lf_off;
    switch (g->grid_type) {
        case NVDB_TYPE_FLOAT:
            return rd_f32(leaf + 96 + (usize)vidx * 4);
        case NVDB_TYPE_DOUBLE:
            return (f32)rd_f64(leaf + 128 + (usize)vidx * 8);
        case NVDB_TYPE_HALF:
            return half_to_f32(rd_u16(leaf + 96 + (usize)vidx * 2));
        case NVDB_TYPE_FP4: {
            f32 mn = rd_f32(leaf + 80);
            f32 q  = rd_f32(leaf + 84);
            u8  b  = leaf[96 + (vidx >> 1)];
            u32 c  = (u32)((b >> ((vidx & 1u) << 2)) & 15u);
            return c_fmaf((f32)c, q, mn);
        }
        case NVDB_TYPE_FP8: {
            f32 mn = rd_f32(leaf + 80);
            f32 q  = rd_f32(leaf + 84);
            u32 c  = (u32)leaf[96 + vidx];
            return c_fmaf((f32)c, q, mn);
        }
        case NVDB_TYPE_FP16: {
            f32 mn = rd_f32(leaf + 80);
            f32 q  = rd_f32(leaf + 84);
            u32 c  = (u32)rd_u16(leaf + 96 + (usize)vidx * 2);
            return c_fmaf((f32)c, q, mn);
        }
        case NVDB_TYPE_FPN: {
            f32 mn = rd_f32(leaf + 80);
            f32 q  = rd_f32(leaf + 84);
            u32 b  = (u32)(leaf[15] >> 5);
            const u8 *codes = leaf + 96;
            u32 c = 0;
            switch (b) {
                case 0u: c = (u32)((codes[vidx >> 3] >> (vidx & 7u)) & 1u); break;
                case 1u: c = (u32)((codes[vidx >> 2] >> ((vidx & 3u) << 1)) & 3u); break;
                case 2u: c = (u32)((codes[vidx >> 1] >> ((vidx & 1u) << 2)) & 15u); break;
                case 3u: c = (u32)codes[vidx]; break;
                default: c = (u32)rd_u16(codes + (usize)vidx * 2); break;
            }
            return c_fmaf((f32)c, q, mn);
        }
        default:
            return 0.0f;
    }
}

PBRT_INLINE f32 nvdb_leaf_max_meta(const CNanoVdbGrid *g, usize lf_off) {
    const u8 *leaf = g->data + lf_off;
    switch (g->grid_type) {
        case NVDB_TYPE_FLOAT:
        case NVDB_TYPE_HALF:
            return rd_f32(leaf + 84);
        case NVDB_TYPE_DOUBLE:
            return (f32)rd_f64(leaf + 88);
        case NVDB_TYPE_FP4:
        case NVDB_TYPE_FP8:
        case NVDB_TYPE_FP16:
        case NVDB_TYPE_FPN: {
            f32 mn   = rd_f32(leaf + 80);
            f32 q    = rd_f32(leaf + 84);
            u16 qmax = rd_u16(leaf + 90);
            return c_fmaf((f32)qmax, q, mn);
        }
        default:
            return 0.0f;
    }
}

PBRT_INLINE f32 nvdb_read_tree_val(const CNanoVdbGrid *g, const u8 *p) {
    return g->is_double_tree ? (f32)rd_f64(p) : rd_f32(p);
}

// ============================================================================
// ReadAccessor & Tree Traversal
// ============================================================================

PBRT_INLINE void nvdb_acc_init(NvdbAccessor *acc, const CNanoVdbGrid *g) {
    acc->grid          = g;
    acc->leaf_vals     = nullptr;
    acc->leaf_kx       = INT32_MAX;
    acc->leaf_ky       = 0;
    acc->leaf_kz       = 0;
    acc->lower_kx      = INT32_MAX;
    acc->lower_ky      = 0;
    acc->lower_kz      = 0;
    acc->upper_kx      = INT32_MAX;
    acc->upper_ky      = 0;
    acc->upper_kz      = 0;
    acc->leaf_off      = 0;
    acc->lower_off     = 0;
    acc->upper_off     = 0;
    acc->is_float_grid = (g != nullptr && g->grid_type == NVDB_TYPE_FLOAT);
}

typedef struct {
    usize leaf_off; // != 0 => LeafData byte offset; == 0 => constant tile/background value
    f32   const_val;
} NvdbLeafProbe;

static PBRT_COLD PBRT_NOINLINE PBRT_PRESERVE_ALL NvdbLeafProbe nvdb_probe_leaf_slow(
    NvdbAccessor *acc, const CNanoVdbGrid *g, i32 i, i32 j, i32 k, i32 lkx, i32 lky, i32 lkz) {
    const u8   *data = g->data;
    const usize dsz  = g->data_size;

    i32 mkx = i & ~127;
    i32 mky = j & ~127;
    i32 mkz = k & ~127;
    usize l_node = 0;

    if (((mkx ^ acc->lower_kx) | (mky ^ acc->lower_ky) | (mkz ^ acc->lower_kz)) == 0) {
        l_node = acc->lower_off;
    } else {
        i32 ukx = i & ~4095;
        i32 uky = j & ~4095;
        i32 ukz = k & ~4095;
        usize u_node = 0;

        if (((ukx ^ acc->upper_kx) | (uky ^ acc->upper_ky) | (ukz ^ acc->upper_kz)) == 0) {
            u_node = acc->upper_off;
        } else {
            if (!g->root_hash)
                return (NvdbLeafProbe){0, g->background};
            u64 rkey = nvdb_coord_to_root_key(i, j, k);
            u32 mask = g->hash_mask;
            u32 sl   = (u32)nvdb_hash_key(rkey) & mask;
            u32 tidx = 0;
            bool hit = false;
            for (;;) {
                const NvdbRootSlot *s = &g->root_hash[sl];
                if (!s->occupied)
                    break;
                if (s->key == rkey) {
                    tidx = s->tile_idx;
                    hit  = true;
                    break;
                }
                sl = (sl + 1u) & mask;
            }
            if (!hit)
                return (NvdbLeafProbe){0, g->background};

            usize t_off = g->root_off + g->root_hdr_size + (usize)tidx * 32u;
            i64 child = rd_i64(data + t_off + 8);
            if (child == 0)
                return (NvdbLeafProbe){0, nvdb_read_tree_val(g, data + t_off + g->tile_val_off)};

            isize u_signed = (isize)g->root_off + (isize)child;
            if (u_signed < 672 || dsz < 270400 || (usize)u_signed > dsz - 270400)
                return (NvdbLeafProbe){0, g->background};
            u_node        = (usize)u_signed;
            acc->upper_off = u_node;
            acc->upper_kx  = ukx;
            acc->upper_ky  = uky;
            acc->upper_kz  = ukz;
        }

        u32 un = (((u32)(i & 4095) >> 7) << 10) |
                 (((u32)(j & 4095) >> 7) << 5) |
                 ((u32)(k & 4095) >> 7);
        u64 cm_word = rd_u64(data + u_node + 4128 + ((usize)un >> 6) * 8u);
        const u8 *ut_p = data + u_node + 8256 + (usize)un * 8u;
        if (((cm_word >> (un & 63u)) & 1ull) == 0)
            return (NvdbLeafProbe){0, nvdb_read_tree_val(g, ut_p)};

        i64 l_rel = rd_i64(ut_p);
        isize l_signed = (isize)u_node + (isize)l_rel;
        if (l_signed < 672 || dsz < 33856 || (usize)l_signed > dsz - 33856)
            return (NvdbLeafProbe){0, g->background};
        l_node         = (usize)l_signed;
        acc->lower_off = l_node;
        acc->lower_kx  = mkx;
        acc->lower_ky  = mky;
        acc->lower_kz  = mkz;
    }

    u32 ln = (((u32)(i & 127) >> 3) << 8) |
             (((u32)(j & 127) >> 3) << 4) |
             ((u32)(k & 127) >> 3);
    u64 lm_word = rd_u64(data + l_node + 544 + ((usize)ln >> 6) * 8u);
    const u8 *lt_p = data + l_node + 1088 + (usize)ln * 8u;
    if (((lm_word >> (ln & 63u)) & 1ull) == 0)
        return (NvdbLeafProbe){0, nvdb_read_tree_val(g, lt_p)};

    i64 lf_rel = rd_i64(lt_p);
    isize lf_signed = (isize)l_node + (isize)lf_rel;
    if (lf_signed < 672 || !nvdb_leaf_in_bounds(g, (usize)lf_signed))
        return (NvdbLeafProbe){0, g->background};

    usize lf_off   = (usize)lf_signed;
    acc->leaf_off  = lf_off;
    acc->leaf_vals = (g->grid_type == NVDB_TYPE_FLOAT) ? (const f32 *)(data + lf_off + 96) : nullptr;
    acc->leaf_kx   = lkx;
    acc->leaf_ky   = lky;
    acc->leaf_kz   = lkz;
    return (NvdbLeafProbe){lf_off, 0.0f};
}

PBRT_INLINE NvdbLeafProbe nvdb_probe_leaf(NvdbAccessor *acc, const CNanoVdbGrid *g,
                                          i32 i, i32 j, i32 k) {
    i32 lkx = i & ~7;
    i32 lky = j & ~7;
    i32 lkz = k & ~7;
    if (PBRT_LIKELY(((lkx ^ acc->leaf_kx) | (lky ^ acc->leaf_ky) | (lkz ^ acc->leaf_kz)) == 0))
        return (NvdbLeafProbe){acc->leaf_off, 0.0f};
    return nvdb_probe_leaf_slow(acc, g, i, j, k, lkx, lky, lkz);
}

PBRT_INLINE f32 nvdb_acc_get_voxel(NvdbAccessor *acc, i32 i, i32 j, i32 k) {
    const CNanoVdbGrid *g = acc->grid;
    NvdbLeafProbe pr = nvdb_probe_leaf(acc, g, i, j, k);
    if (pr.leaf_off == 0)
        return pr.const_val;
    u32 vidx = (((u32)i & 7u) << 6) | (((u32)j & 7u) << 3) | ((u32)k & 7u);
    return nvdb_leaf_decode_voxel(g, pr.leaf_off, vidx);
}

// ============================================================================
// Hierarchical Index-Space BBox Max (for Fast MajorantGrid & Extrema Fallback)
// ============================================================================

static f32 nvdb_leaf_box_max(const CNanoVdbGrid *g, usize lf_off,
                             i64 vx0, i64 vx1, i64 vy0, i64 vy1, i64 vz0, i64 vz1,
                             bool has_minmax, f32 bg_pos, f32 cur_max) {
    if (has_minmax && (g->data[lf_off + 15] & 2u)) {
        f32 lf_mx = nvdb_leaf_max_meta(g, lf_off);
        f32 lf_hi = f32_max(lf_mx, bg_pos);
        if (lf_hi <= cur_max)
            return cur_max;
        if (vx0 == 0 && vx1 == 7 && vy0 == 0 && vy1 == 7 && vz0 == 0 && vz1 == 7)
            return f32_max(cur_max, lf_hi);
    }

    f32 mx = cur_max;
    if (g->grid_type == NVDB_TYPE_FLOAT) {
        const u8 *vbase = g->data + lf_off + 96;
        for (i64 vx = vx0; vx <= vx1; ++vx) {
            usize ox = (usize)vx << 6;
            for (i64 vy = vy0; vy <= vy1; ++vy) {
                usize oxy = ox | ((usize)vy << 3);
                for (i64 vz = vz0; vz <= vz1; ++vz) {
                    f32 v = rd_f32(vbase + (oxy | (usize)vz) * 4u);
                    if (v > mx) mx = v;
                }
            }
        }
    } else {
        for (i64 vx = vx0; vx <= vx1; ++vx) {
            u32 ox = (u32)vx << 6;
            for (i64 vy = vy0; vy <= vy1; ++vy) {
                u32 oxy = ox | ((u32)vy << 3);
                for (i64 vz = vz0; vz <= vz1; ++vz) {
                    f32 v = nvdb_leaf_decode_voxel(g, lf_off, oxy | (u32)vz);
                    if (v > mx) mx = v;
                }
            }
        }
    }
    return mx;
}

static f32 nvdb_lower_box_max(const CNanoVdbGrid *g, usize l_node,
                              i64 lx_base, i64 ly_base, i64 lz_base,
                              i64 bx0, i64 by0, i64 bz0, i64 bx1, i64 by1, i64 bz1,
                              bool has_minmax, f32 bg_pos, f32 cur_max) {
    i64 lx_hi = lx_base + 127, ly_hi = ly_base + 127, lz_hi = lz_base + 127;
    i64 dx0 = bx0 > lx_base ? bx0 : lx_base;
    i64 dx1 = bx1 < lx_hi   ? bx1 : lx_hi;
    i64 dy0 = by0 > ly_base ? by0 : ly_base;
    i64 dy1 = by1 < ly_hi   ? by1 : ly_hi;
    i64 dz0 = bz0 > lz_base ? bz0 : lz_base;
    i64 dz1 = bz1 < lz_hi   ? bz1 : lz_hi;

    const u8 *data = g->data;
    if (has_minmax && (rd_u64(data + l_node + 24) & 2ull)) {
        f32 l_mx = nvdb_read_tree_val(g, data + l_node + g->lower_max_off);
        f32 l_hi = f32_max(l_mx, bg_pos);
        if (l_hi <= cur_max)
            return cur_max;
        if (dx0 == lx_base && dx1 == lx_hi && dy0 == ly_base && dy1 == ly_hi &&
            dz0 == lz_base && dz1 == lz_hi)
            return f32_max(cur_max, l_hi);
    }

    i64 li0 = (dx0 - lx_base) >> 3, li1 = (dx1 - lx_base) >> 3;
    i64 lj0 = (dy0 - ly_base) >> 3, lj1 = (dy1 - ly_base) >> 3;
    i64 lk0 = (dz0 - lz_base) >> 3, lk1 = (dz1 - lz_base) >> 3;
    usize cm_base = l_node + 544;
    usize tb_base = l_node + 1088;

    f32 mx = cur_max;
    for (i64 li = li0; li <= li1; ++li) {
        i64 fx_base = lx_base + (li << 3);
        i64 vx0 = (bx0 > fx_base ? bx0 : fx_base) - fx_base;
        i64 vx1 = (bx1 < fx_base + 7 ? bx1 : fx_base + 7) - fx_base;
        for (i64 lj = lj0; lj <= lj1; ++lj) {
            i64 fy_base = ly_base + (lj << 3);
            i64 vy0 = (by0 > fy_base ? by0 : fy_base) - fy_base;
            i64 vy1 = (by1 < fy_base + 7 ? by1 : fy_base + 7) - fy_base;
            u32 lij = ((u32)li << 8) | ((u32)lj << 4);
            for (i64 lk = lk0; lk <= lk1; ++lk) {
                u32 ln = lij | (u32)lk;
                u64 cm = rd_u64(data + cm_base + ((usize)ln >> 6) * 8u);
                const u8 *lt_p = data + tb_base + (usize)ln * 8u;
                if (((cm >> (ln & 63u)) & 1ull) == 0) {
                    f32 lv = nvdb_read_tree_val(g, lt_p);
                    if (lv > mx) mx = lv;
                } else {
                    i64 lf_rel = rd_i64(lt_p);
                    isize lf_signed = (isize)l_node + (isize)lf_rel;
                    if (lf_signed >= 672 && nvdb_leaf_in_bounds(g, (usize)lf_signed)) {
                        i64 fz_base = lz_base + (lk << 3);
                        i64 vz0 = (bz0 > fz_base ? bz0 : fz_base) - fz_base;
                        i64 vz1 = (bz1 < fz_base + 7 ? bz1 : fz_base + 7) - fz_base;
                        mx = nvdb_leaf_box_max(g, (usize)lf_signed, vx0, vx1, vy0, vy1, vz0, vz1,
                                               has_minmax, bg_pos, mx);
                    } else if (bg_pos > mx) {
                        mx = bg_pos;
                    }
                }
            }
        }
    }
    return mx;
}

static f32 nvdb_upper_box_max(const CNanoVdbGrid *g, usize u_node,
                              i64 ux, i64 uy, i64 uz,
                              i64 bx0, i64 by0, i64 bz0, i64 bx1, i64 by1, i64 bz1,
                              bool has_minmax, f32 bg_pos, f32 cur_max) {
    i64 ux_hi = ux + 4095, uy_hi = uy + 4095, uz_hi = uz + 4095;
    i64 cx0 = bx0 > ux ? bx0 : ux;
    i64 cx1 = bx1 < ux_hi ? bx1 : ux_hi;
    i64 cy0 = by0 > uy ? by0 : uy;
    i64 cy1 = by1 < uy_hi ? by1 : uy_hi;
    i64 cz0 = bz0 > uz ? bz0 : uz;
    i64 cz1 = bz1 < uz_hi ? bz1 : uz_hi;

    const u8 *data = g->data;
    const usize dsz = g->data_size;
    if (has_minmax && (rd_u64(data + u_node + 24) & 2ull)) {
        f32 u_mx = nvdb_read_tree_val(g, data + u_node + g->upper_max_off);
        f32 u_hi = f32_max(u_mx, bg_pos);
        if (u_hi <= cur_max)
            return cur_max;
        if (cx0 == ux && cx1 == ux_hi && cy0 == uy && cy1 == uy_hi &&
            cz0 == uz && cz1 == uz_hi)
            return f32_max(cur_max, u_hi);
    }

    i64 ui0 = (cx0 - ux) >> 7, ui1 = (cx1 - ux) >> 7;
    i64 uj0 = (cy0 - uy) >> 7, uj1 = (cy1 - uy) >> 7;
    i64 uk0 = (cz0 - uz) >> 7, uk1 = (cz1 - uz) >> 7;
    usize cm_base = u_node + 4128;
    usize tb_base = u_node + 8256;

    f32 mx = cur_max;
    for (i64 ui = ui0; ui <= ui1; ++ui) {
        i64 lx_base = ux + (ui << 7);
        for (i64 uj = uj0; uj <= uj1; ++uj) {
            i64 ly_base = uy + (uj << 7);
            u32 uij = ((u32)ui << 10) | ((u32)uj << 5);
            for (i64 uk = uk0; uk <= uk1; ++uk) {
                u32 un = uij | (u32)uk;
                u64 cm = rd_u64(data + cm_base + ((usize)un >> 6) * 8u);
                const u8 *ut_p = data + tb_base + (usize)un * 8u;
                if (((cm >> (un & 63u)) & 1ull) == 0) {
                    f32 uv = nvdb_read_tree_val(g, ut_p);
                    if (uv > mx) mx = uv;
                } else {
                    i64 l_rel = rd_i64(ut_p);
                    isize l_signed = (isize)u_node + (isize)l_rel;
                    if (l_signed >= 672 && dsz >= 33856 && (usize)l_signed <= dsz - 33856) {
                        i64 lz_base = uz + (uk << 7);
                        mx = nvdb_lower_box_max(g, (usize)l_signed, lx_base, ly_base, lz_base,
                                                bx0, by0, bz0, bx1, by1, bz1,
                                                has_minmax, bg_pos, mx);
                    } else if (bg_pos > mx) {
                        mx = bg_pos;
                    }
                }
            }
        }
    }
    return mx;
}

static f32 nvdb_bbox_max(const CNanoVdbGrid *g, NvdbAccessor *acc,
                         i32 x0, i32 y0, i32 z0, i32 x1, i32 y1, i32 z1) {
    if (!g || !g->data || x0 > x1 || y0 > y1 || z0 > z1)
        return 0.0f;
    f32 bg_pos = f32_max(0.0f, g->background);
    if (!g->root_hash)
        return bg_pos;

    bool has_minmax = (g->grid_flags & 4u) != 0;
    i64 bx0 = (i64)x0, by0 = (i64)y0, bz0 = (i64)z0;
    i64 bx1 = (i64)x1, by1 = (i64)y1, bz1 = (i64)z1;
    i64 ux0 = bx0 & ~4095ll, ux1 = bx1 & ~4095ll;
    i64 uy0 = by0 & ~4095ll, uy1 = by1 & ~4095ll;
    i64 uz0 = bz0 & ~4095ll, uz1 = bz1 & ~4095ll;
    const u8 *data = g->data;
    usize dsz      = g->data_size;
    u32   hmask    = g->hash_mask;

    f32 mx = 0.0f;
    for (i64 ux = ux0; ux <= ux1; ux += 4096) {
        i32 ux32 = (i32)ux;
        for (i64 uy = uy0; uy <= uy1; uy += 4096) {
            i32 uy32 = (i32)uy;
            for (i64 uz = uz0; uz <= uz1; uz += 4096) {
                i32 uz32 = (i32)uz;
                usize u_node = 0;
                if (acc && ((ux32 ^ acc->upper_kx) | (uy32 ^ acc->upper_ky) | (uz32 ^ acc->upper_kz)) == 0) {
                    u_node = acc->upper_off;
                } else {
                    u64 rkey = nvdb_coord_to_root_key(ux32, uy32, uz32);
                    u32 sl   = (u32)nvdb_hash_key(rkey) & hmask;
                    bool hit = false;
                    u32 tidx = 0;
                    for (;;) {
                        const NvdbRootSlot *s = &g->root_hash[sl];
                        if (!s->occupied) break;
                        if (s->key == rkey) { tidx = s->tile_idx; hit = true; break; }
                        sl = (sl + 1u) & hmask;
                    }
                    if (!hit) {
                        if (bg_pos > mx) mx = bg_pos;
                        continue;
                    }
                    usize t_off = g->root_off + g->root_hdr_size + (usize)tidx * 32u;
                    i64 child = rd_i64(data + t_off + 8);
                    if (child == 0) {
                        f32 tv = nvdb_read_tree_val(g, data + t_off + g->tile_val_off);
                        if (tv > mx) mx = tv;
                        continue;
                    }
                    isize u_signed = (isize)g->root_off + (isize)child;
                    if (u_signed < 672 || dsz < 270400 || (usize)u_signed > dsz - 270400) {
                        if (bg_pos > mx) mx = bg_pos;
                        continue;
                    }
                    u_node = (usize)u_signed;
                    if (acc) {
                        acc->upper_off = u_node;
                        acc->upper_kx  = ux32;
                        acc->upper_ky  = uy32;
                        acc->upper_kz  = uz32;
                    }
                }
                mx = nvdb_upper_box_max(g, u_node, ux, uy, uz,
                                        bx0, by0, bz0, bx1, by1, bz1,
                                        has_minmax, bg_pos, mx);
            }
        }
    }
    return mx;
}

// ============================================================================
// Grid Initialization & Loading
// ============================================================================

static CNanoVdbGrid *nvdb_init_from_buffer(u8 *data, usize data_size) {
    if (!data || data_size < 736) // GridData(672) + TreeData(64)
        return nullptr;
    if (rd_u64(data) != NVDB_MAGIC)
        return nullptr;

    u32 gflags = rd_u32(data + 20);
    u32 gclass = rd_u32(data + 632);
    u32 gtype  = rd_u32(data + 636);
    if (!nvdb_grid_type_supported(gtype))
        return nullptr;

    u64 rrel = rd_u64(data + 696); // TreeData::mNodeOffset[3]
    u64 avc  = rd_u64(data + 728); // TreeData::mVoxelCount
    if (rrel < 64 || rrel > data_size - 672)
        return nullptr;
    usize root_off = 672u + (usize)rrel;

    bool  is_dbl = (gtype == NVDB_TYPE_DOUBLE);
    usize rhdr   = is_dbl ? 96u : 64u;
    if (data_size - root_off < rhdr)
        return nullptr;

    u32 ts32 = rd_u32(data + root_off + 24);
    usize rem_tiles = data_size - (root_off + rhdr);
    if ((usize)ts32 > rem_tiles / 32u || ts32 > 536870911u)
        return nullptr;

    CNanoVdbGrid *g = (CNanoVdbGrid *)sys_alloc_zero(sizeof(CNanoVdbGrid));
    if (!g)
        return nullptr;

    g->data               = data;
    g->data_size          = data_size;
    g->root_off           = root_off;
    g->grid_type          = gtype;
    g->grid_class         = gclass;
    g->grid_flags         = gflags;
    g->root_table_size    = ts32;
    g->active_voxel_count = avc;
    g->is_double_tree     = is_dbl;
    g->root_hdr_size      = rhdr;
    g->tile_val_off       = is_dbl ? 24u : 20u;
    g->upper_max_off      = is_dbl ? 8232u : 8228u;
    g->lower_max_off      = is_dbl ? 1064u : 1060u;

    if (is_dbl) {
        g->background = (f32)rd_f64(data + root_off + 32);
        g->min_val    = (f32)rd_f64(data + root_off + 40);
        g->max_val    = (f32)rd_f64(data + root_off + 48);
    } else {
        g->background = rd_f32(data + root_off + 28);
        g->min_val    = rd_f32(data + root_off + 32);
        g->max_val    = rd_f32(data + root_off + 36);
    }

    // Copy world->index transform (GridData::mMap at +296: mInvMatF at +332, mVecF at +368)
    memcpy(g->inv_mat_f, data + 332, 36);
    memcpy(g->vec_f, data + 368, 12);

    // World bounds (GridData::mWorldBBox at +560: 6 doubles)
    for (i32 c = 0; c < 3; ++c) {
        g->wmin[c] = (Float)rd_f64(data + 560 + (usize)c * 8u);
        g->wmax[c] = (Float)rd_f64(data + 584 + (usize)c * 8u);
    }
    // Index bounds (RootData::mBBox at root_off + 0: 6 i32)
    for (i32 c = 0; c < 3; ++c) {
        g->imin[c] = rd_i32(data + root_off + (usize)c * 4u);
        g->imax[c] = rd_i32(data + root_off + 12u + (usize)c * 4u);
    }

    // Build open-addressing root-tile hash table
    usize need = (usize)ts32 * 2u;
    if (need < 16u) need = 16u;
    usize cap = 16u;
    while (cap < need)
        cap <<= 1;
    NvdbRootSlot *htbl = (NvdbRootSlot *)sys_alloc_zero(cap * sizeof(NvdbRootSlot));
    if (!htbl) {
        sys_free(g);
        return nullptr;
    }
    u32 mask = (u32)(cap - 1u);
    usize tiles_base = root_off + rhdr;
    for (u32 ti = 0; ti < ts32; ++ti) {
        u64 tkey = rd_u64(data + tiles_base + (usize)ti * 32u);
        u32 sl   = (u32)nvdb_hash_key(tkey) & mask;
        for (;;) {
            if (!htbl[sl].occupied) {
                htbl[sl].key      = tkey;
                htbl[sl].tile_idx = ti;
                htbl[sl].occupied = 1;
                break;
            }
            if (htbl[sl].key == tkey)
                break;
            sl = (sl + 1u) & mask;
        }
    }
    g->root_hash = htbl;
    g->hash_mask = mask;

    // Fallback max_val calculation if GridFlags::HasMinMax is not set
    if ((gflags & 4u) == 0 && g->imin[0] <= g->imax[0] &&
        g->imin[1] <= g->imax[1] && g->imin[2] <= g->imax[2]) {
        g->max_val = nvdb_bbox_max(g, nullptr, g->imin[0], g->imin[1], g->imin[2],
                                   g->imax[0], g->imax[1], g->imax[2]);
    }
    return g;
}

static CNanoVdbGrid *nvdb_load_mem(const u8 *buf, usize len, const char *grid_name) {
    if (!buf || len < 16)
        return nullptr;

    bool want_any  = (!grid_name || grid_name[0] == '\0');
    usize want_len = want_any ? 0 : strlen(grid_name);
    u64   want_key = want_any ? 0 : nvdb_string_hash(grid_name);

    // Check if this is a raw single-grid buffer (no io::Header):
    // GridData has magic at +0 and Version(major=32) at +16, whereas io::Header has Version at +8.
    if (rd_u64(buf) == NVDB_MAGIC && ((rd_u32(buf + 8) >> 21) & 0x7FFu) != 32u &&
        len >= 736 && ((rd_u32(buf + 16) >> 21) & 0x7FFu) == 32u) {
        if (!want_any && !nvdb_name_eq(buf + 40, 256, grid_name, want_len))
            return nullptr;
        u8 *gbuf = (u8 *)sys_alloc(len);
        if (!gbuf) return nullptr;
        memcpy(gbuf, buf, len);
        CNanoVdbGrid *g = nvdb_init_from_buffer(gbuf, len);
        if (!g) sys_free(gbuf);
        return g;
    }

    // Standard multi-segment NanoVDB file (nanovdb::io::Header + FileMetaData[] + payloads[])
    usize pos = 0;
    while (pos < len) {
        if (len - pos < 16)
            return nullptr;
        u64 magic = rd_u64(buf + pos);
        u32 ver   = rd_u32(buf + pos + 8);
        u16 gcnt  = rd_u16(buf + pos + 12);
        u16 codec = rd_u16(buf + pos + 14);
        if (magic != NVDB_MAGIC || ((ver >> 21) & 0x7FFu) != 32u)
            return nullptr;

        usize mpos    = pos + 16;
        usize tot_pay = 0;
        bool  found   = false;
        usize f_gsz   = 0, f_fsz = 0, f_rel = 0;

        for (u32 gi = 0; gi < (u32)gcnt; ++gi) {
            if (len - mpos < 176)
                return nullptr;
            u64 gsz  = rd_u64(buf + mpos + 0);
            u64 fsz  = rd_u64(buf + mpos + 8);
            u64 nkey = rd_u64(buf + mpos + 16);
            u32 nsz  = rd_u32(buf + mpos + 136);
            usize md_end = mpos + 176;
            if ((usize)nsz > len - md_end)
                return nullptr;
            if (fsz > len - tot_pay)
                return nullptr;

            if (!found) {
                bool match = want_any ||
                             (nkey == want_key && nvdb_name_eq(buf + md_end, (usize)nsz, grid_name, want_len));
                if (match) {
                    found = true;
                    f_gsz = (usize)gsz;
                    f_fsz = (usize)fsz;
                    f_rel = tot_pay;
                }
            }
            tot_pay += (usize)fsz;
            mpos = md_end + (usize)nsz;
        }

        if (tot_pay > len - mpos)
            return nullptr;

        if (found) {
            // Only codec 0 (NONE) and 1 (ZIP) are supported (reject BLOSC=2)
            if (codec > 1u)
                return nullptr;
            if (f_gsz < 672 || f_gsz > (usize)2147483648ull)
                return nullptr;
            usize pay_off = mpos + f_rel;
            if (f_fsz > len - pay_off)
                return nullptr;
            const u8 *pay = buf + pay_off;

            u64 zsz = 0;
            if (codec == 0u) {
                if (f_fsz < f_gsz) return nullptr;
            } else {
                if (f_fsz < 8) return nullptr;
                zsz = rd_u64(pay);
                if (zsz > (u64)(f_fsz - 8)) return nullptr;
            }

            u8 *gbuf = (u8 *)sys_alloc(f_gsz);
            if (!gbuf)
                return nullptr;

            if (codec == 0u) {
                memcpy(gbuf, pay, f_gsz);
            } else {
                isize dec = c_zlib_decompress_into(pay + 8, (usize)zsz, gbuf, f_gsz);
                if (dec != (isize)f_gsz) {
                    sys_free(gbuf);
                    return nullptr;
                }
            }

            CNanoVdbGrid *g = nvdb_init_from_buffer(gbuf, f_gsz);
            if (!g)
                sys_free(gbuf);
            return g;
        }

        pos = mpos + tot_pay;
    }
    return nullptr;
}

CNanoVdbGrid *c_nanovdb_load(const char *path, const char *grid_name) {
    if (!path)
        return nullptr;
    usize flen = 0;
    bool  is_mmap = false;
    u8   *raw = sys_mmap_file(path, &flen, &is_mmap);
    if (!raw)
        return nullptr;
    CNanoVdbGrid *g = nvdb_load_mem(raw, flen, grid_name);
    sys_munmap_file(raw, flen, is_mmap);
    return g;
}

void c_nanovdb_free(CNanoVdbGrid *g) {
    if (!g)
        return;
    sys_free(g->data);
    sys_free(g->root_hash);
    sys_free(g);
}

// ============================================================================
// Public Bounds, Transform, Lookup & Trilinear Sampling APIs
// ============================================================================

void c_nanovdb_render_bounds(const CNanoVdbGrid *g, Float lo[3], Float hi[3]) {
    for (int i = 0; i < 3; ++i) {
        lo[i] = g->wmin[i];
        hi[i] = g->wmax[i];
    }
}

void c_nanovdb_world_bounds(const CNanoVdbGrid *g, f32 bmin[3], f32 bmax[3]) {
    if (!g) {
        if (bmin) { bmin[0] = bmin[1] = bmin[2] = 0.0f; }
        if (bmax) { bmax[0] = bmax[1] = bmax[2] = 0.0f; }
        return;
    }
    if (bmin) { bmin[0] = (f32)g->wmin[0]; bmin[1] = (f32)g->wmin[1]; bmin[2] = (f32)g->wmin[2]; }
    if (bmax) { bmax[0] = (f32)g->wmax[0]; bmax[1] = (f32)g->wmax[1]; bmax[2] = (f32)g->wmax[2]; }
}

void c_nanovdb_index_bounds(const CNanoVdbGrid *g, i32 imin[3], i32 imax[3]) {
    if (!g) {
        if (imin) { imin[0] = imin[1] = imin[2] = 0; }
        if (imax) { imax[0] = imax[1] = imax[2] = 0; }
        return;
    }
    if (imin) { imin[0] = g->imin[0]; imin[1] = g->imin[1]; imin[2] = g->imin[2]; }
    if (imax) { imax[0] = g->imax[0]; imax[1] = g->imax[1]; imax[2] = g->imax[2]; }
}

void c_nanovdb_world_to_index(const CNanoVdbGrid *g, const f32 pw[3], f32 pi[3]) {
    if (!g || !pw || !pi) {
        if (pi) { pi[0] = pi[1] = pi[2] = 0.0f; }
        return;
    }
    f32 x = pw[0] - g->vec_f[0];
    f32 y = pw[1] - g->vec_f[1];
    f32 z = pw[2] - g->vec_f[2];
    const f32 *m = g->inv_mat_f;
    pi[0] = c_fmaf(x, m[0], c_fmaf(y, m[1], z * m[2]));
    pi[1] = c_fmaf(x, m[3], c_fmaf(y, m[4], z * m[5]));
    pi[2] = c_fmaf(x, m[6], c_fmaf(y, m[7], z * m[8]));
}

void c_nanovdb_world_to_index_dir(const CNanoVdbGrid *g, const f32 dw[3], f32 di[3]) {
    if (!g || !dw || !di)
        return;
    f32 x = dw[0], y = dw[1], z = dw[2];
    const f32 *m = g->inv_mat_f;
    di[0] = c_fmaf(x, m[0], c_fmaf(y, m[1], z * m[2]));
    di[1] = c_fmaf(x, m[3], c_fmaf(y, m[4], z * m[5]));
    di[2] = c_fmaf(x, m[6], c_fmaf(y, m[7], z * m[8]));
}

void c_nanovdb_accessor_init(CNanoVdbAccessor *acc, const CNanoVdbGrid *g) {
    if (!acc)
        return;
    nvdb_acc_init(acc, g);
}

f32 c_nanovdb_max_value(const CNanoVdbGrid *g) {
    return g ? g->max_val : 0.0f;
}

f32 c_nanovdb_get_voxel(const CNanoVdbGrid *g, i32 ix, i32 iy, i32 iz) {
    if (!g || !g->data)
        return 0.0f;
    NvdbAccessor acc;
    nvdb_acc_init(&acc, g);
    return nvdb_acc_get_voxel(&acc, ix, iy, iz);
}

PBRT_INLINE f32 nvdb_lerp(f32 a, f32 b, f32 w) {
    return c_fmaf(w, b - a, a);
}

static PBRT_COLD PBRT_NOINLINE PBRT_PRESERVE_ALL f32 nvdb_sample_index_slow(
    NvdbAccessor *acc, i32 ci, i32 cj, i32 ck, f32 ux, f32 uy, f32 uz) {
    // General trilinear fallback (leaf boundaries & quantized/Double/Half grids)
    f32 v000 = nvdb_acc_get_voxel(acc, ci,     cj,     ck);
    f32 v001 = nvdb_acc_get_voxel(acc, ci,     cj,     ck + 1);
    f32 vy0  = nvdb_lerp(v000, v001, uz);

    f32 v011 = nvdb_acc_get_voxel(acc, ci,     cj + 1, ck + 1);
    f32 v010 = nvdb_acc_get_voxel(acc, ci,     cj + 1, ck);
    f32 vy1  = nvdb_lerp(v010, v011, uz);
    f32 vx0  = nvdb_lerp(vy0, vy1, uy);

    f32 v110 = nvdb_acc_get_voxel(acc, ci + 1, cj + 1, ck);
    f32 v111 = nvdb_acc_get_voxel(acc, ci + 1, cj + 1, ck + 1);
    f32 vy1b = nvdb_lerp(v110, v111, uz);

    f32 v101 = nvdb_acc_get_voxel(acc, ci + 1, cj,     ck + 1);
    f32 v100 = nvdb_acc_get_voxel(acc, ci + 1, cj,     ck);
    f32 vy0b = nvdb_lerp(v100, v101, uz);
    f32 vx1  = nvdb_lerp(vy0b, vy1b, uy);

    return nvdb_lerp(vx0, vx1, ux);
}

PBRT_INLINE f32 nvdb_trilerp4(f32x4 v0, f32x4 v1, f32 ux, f32 uy, f32 uz) {
    /* NanoVDB SampleFromVoxels<FloatTree, 1, false> order: Z -> Y -> X. */
    f32x4 vz0 = { v0[0], v0[2], v1[0], v1[2] };
    f32x4 vz1 = { v0[1], v0[3], v1[1], v1[3] };
    f32x4 fz4 = __builtin_elementwise_fma((f32x4){ uz, uz, uz, uz }, vz1 - vz0, vz0);
    f32 c0 = c_fmaf(uy, fz4[1] - fz4[0], fz4[0]);
    f32 c1 = c_fmaf(uy, fz4[3] - fz4[2], fz4[2]);
    return c_fmaf(ux, c1 - c0, c0);
}

static f32 nvdb_sample_index_acc(NvdbAccessor *acc, f32 ix, f32 iy, f32 iz) {
    const CNanoVdbGrid *g = acc->grid;
    f32 fx = c_floorf(ix), fy = c_floorf(iy), fz = c_floorf(iz);
    constexpr f32 LIM = 2147483520.0f;
    if (PBRT_UNLIKELY(!(c_fabsf(fx) <= LIM && c_fabsf(fy) <= LIM && c_fabsf(fz) <= LIM)))
        return g->background;

    f32 ux = ix - fx, uy = iy - fy, uz = iz - fz;
    i32 ci = (i32)fx, cj = (i32)fy, ck = (i32)fz;
    u32 lx = (u32)ci & 7u, ly = (u32)cj & 7u, lz = (u32)ck & 7u;

    if (PBRT_LIKELY(g->grid_type == NVDB_TYPE_FLOAT)) {
        u32 bx = (lx == 7u), by = (ly == 7u), bz = (lz == 7u);
        u32 bsum = bx + by + bz;
        if (PBRT_LIKELY(bsum == 0u)) {
            NvdbLeafProbe pr = nvdb_probe_leaf(acc, g, ci, cj, ck);
            if (pr.leaf_off == 0)
                return pr.const_val;
            const f32 *vp = (const f32 *)(g->data + pr.leaf_off + 96) +
                            (((usize)lx << 6) | ((usize)ly << 3) | (usize)lz);
            f32x4 v0 = { vp[0],  vp[1],  vp[8],  vp[9]  };
            f32x4 v1 = { vp[64], vp[65], vp[72], vp[73] };
            return nvdb_trilerp4(v0, v1, ux, uy, uz);
        }
        // Single-axis boundary fast path (~28.7% of samples): only 2 leaf probes instead of 8!
        if (PBRT_LIKELY(bsum == 1u)) {
            NvdbLeafProbe p0 = nvdb_probe_leaf(acc, g, ci, cj, ck);
            const f32 *b0 = p0.leaf_off ? (const f32 *)(g->data + p0.leaf_off + 96) : nullptr;
            if (bx) {
                f32x4 v0;
                if (b0) {
                    const f32 *vp = b0 + ((7u << 6) | ((usize)ly << 3) | (usize)lz);
                    v0 = (f32x4){ vp[0], vp[1], vp[8], vp[9] };
                } else {
                    v0 = (f32x4){ p0.const_val, p0.const_val, p0.const_val, p0.const_val };
                }
                NvdbLeafProbe p1 = nvdb_probe_leaf(acc, g, ci + 1, cj, ck);
                f32x4 v1;
                if (p1.leaf_off) {
                    const f32 *vp = (const f32 *)(g->data + p1.leaf_off + 96) +
                                    (((usize)ly << 3) | (usize)lz);
                    v1 = (f32x4){ vp[0], vp[1], vp[8], vp[9] };
                } else {
                    v1 = (f32x4){ p1.const_val, p1.const_val, p1.const_val, p1.const_val };
                }
                return nvdb_trilerp4(v0, v1, ux, uy, uz);
            } else if (by) {
                f32x4 a0, a1; // [v000, v001, v100, v101] and [v010, v011, v110, v111]
                if (b0) {
                    const f32 *vp = b0 + (((usize)lx << 6) | (7u << 3) | (usize)lz);
                    a0 = (f32x4){ vp[0], vp[1], vp[64], vp[65] };
                } else {
                    a0 = (f32x4){ p0.const_val, p0.const_val, p0.const_val, p0.const_val };
                }
                NvdbLeafProbe p1 = nvdb_probe_leaf(acc, g, ci, cj + 1, ck);
                if (p1.leaf_off) {
                    const f32 *vp = (const f32 *)(g->data + p1.leaf_off + 96) +
                                    (((usize)lx << 6) | (usize)lz);
                    a1 = (f32x4){ vp[0], vp[1], vp[64], vp[65] };
                } else {
                    a1 = (f32x4){ p1.const_val, p1.const_val, p1.const_val, p1.const_val };
                }
                f32x4 vz0 = { a0[0], a1[0], a0[2], a1[2] };
                f32x4 vz1 = { a0[1], a1[1], a0[3], a1[3] };
                f32x4 fz4 = __builtin_elementwise_fma((f32x4){ uz, uz, uz, uz }, vz1 - vz0, vz0);
                f32 c0 = c_fmaf(uy, fz4[1] - fz4[0], fz4[0]);
                f32 c1 = c_fmaf(uy, fz4[3] - fz4[2], fz4[2]);
                return c_fmaf(ux, c1 - c0, c0);
            } else {
                // bz == 1: [v000, v010, v100, v110] and [v001, v011, v101, v111]
                f32x4 a0, a1;
                if (b0) {
                    const f32 *vp = b0 + (((usize)lx << 6) | ((usize)ly << 3) | 7u);
                    a0 = (f32x4){ vp[0], vp[8], vp[64], vp[72] };
                } else {
                    a0 = (f32x4){ p0.const_val, p0.const_val, p0.const_val, p0.const_val };
                }
                NvdbLeafProbe p1 = nvdb_probe_leaf(acc, g, ci, cj, ck + 1);
                if (p1.leaf_off) {
                    const f32 *vp = (const f32 *)(g->data + p1.leaf_off + 96) +
                                    (((usize)lx << 6) | ((usize)ly << 3));
                    a1 = (f32x4){ vp[0], vp[8], vp[64], vp[72] };
                } else {
                    a1 = (f32x4){ p1.const_val, p1.const_val, p1.const_val, p1.const_val };
                }
                f32x4 c = __builtin_elementwise_fma((f32x4){ uz, uz, uz, uz }, a1 - a0, a0);
                f32 d0 = c_fmaf(uy, c[1] - c[0], c[0]);
                f32 d1 = c_fmaf(uy, c[3] - c[2], c[2]);
                return c_fmaf(ux, d1 - d0, d0);
            }
        }
    }

    return nvdb_sample_index_slow(acc, ci, cj, ck, ux, uy, uz);
}

PBRT_COLD PBRT_NOINLINE PBRT_PRESERVE_ALL f32
c_nanovdb_sample_index_acc_miss(CNanoVdbAccessor *acc, f32 ix, f32 iy, f32 iz) {
    if (PBRT_UNLIKELY(!acc || !acc->grid || !acc->grid->data))
        return 0.0f;
    return nvdb_sample_index_acc(acc, ix, iy, iz);
}

f32 c_nanovdb_sample_index_acc(CNanoVdbAccessor *acc, f32 ix, f32 iy, f32 iz) {
    if (PBRT_UNLIKELY(!acc || !acc->grid || !acc->grid->data))
        return 0.0f;
    return c_nanovdb_sample_index_acc_fast(acc, ix, iy, iz);
}

f32 c_nanovdb_sample_world_acc(CNanoVdbAccessor *acc, const f32 pw[3]) {
    if (PBRT_UNLIKELY(!acc || !acc->grid || !acc->grid->data || !pw))
        return 0.0f;
    f32 pi[3];
    c_nanovdb_world_to_index(acc->grid, pw, pi);
    return nvdb_sample_index_acc(acc, pi[0], pi[1], pi[2]);
}

f32 c_nanovdb_sample_index(const CNanoVdbGrid *g, f32 ix, f32 iy, f32 iz) {
    if (!g || !g->data)
        return 0.0f;
    NvdbAccessor acc;
    nvdb_acc_init(&acc, g);
    return nvdb_sample_index_acc(&acc, ix, iy, iz);
}

f32 c_nanovdb_sample_world(const CNanoVdbGrid *g, const f32 pw[3]) {
    if (!g || !g->data || !pw)
        return 0.0f;
    f32 pi[3];
    c_nanovdb_world_to_index(g, pw, pi);
    NvdbAccessor acc;
    nvdb_acc_init(&acc, g);
    return nvdb_sample_index_acc(&acc, pi[0], pi[1], pi[2]);
}

// ============================================================================
// Parallel Hierarchical MajorantGrid Construction
// ============================================================================

typedef struct {
    const CNanoVdbGrid *g;
    i32                 rx, ry, rz;
    f32                *out_max;
    const Float        *lo, *hi;
} NvdbMajorantCtx;

PBRT_INLINE i32 safe_floor_to_i32(f32 x) {
    if (!c_isfinitef(x)) return 0;
    f32 fl = c_floorf(x);
    if (fl < -1073741824.0f) return -1073741824;
    if (fl >  1073741824.0f) return  1073741824;
    return (i32)fl;
}

PBRT_INLINE i32 safe_trunc_f64_to_i32(f64 v) {
    if (!(v > -2147483648.0)) return -2147483647 - 1;
    if (!(v <  2147483647.0)) return  2147483647;
    return (i32)v;
}

/* Match NanoVDB Map::applyInverseMapF(Vec3R): double subtraction & z-product
 * narrowed to float for fmaf(), returned as double. */
PBRT_INLINE void nvdb_world_to_index_vec3r(const CNanoVdbGrid *g,
                                           Float px, Float py, Float pz,
                                           f64 out[3]) {
    f64 dx = (f64)px - (f64)g->vec_f[0];
    f64 dy = (f64)py - (f64)g->vec_f[1];
    f64 dz = (f64)pz - (f64)g->vec_f[2];
    const f32 *m = g->inv_mat_f;
    out[0] = (f64)c_fmaf((f32)dx, m[0], c_fmaf((f32)dy, m[1], (f32)(dz * (f64)m[2])));
    out[1] = (f64)c_fmaf((f32)dx, m[3], c_fmaf((f32)dy, m[4], (f32)(dz * (f64)m[5])));
    out[2] = (f64)c_fmaf((f32)dx, m[6], c_fmaf((f32)dy, m[7], (f32)(dz * (f64)m[8])));
}

PBRT_INLINE Float nvdb_bounds_lerp(Float t, Float a, Float b) {
    return (1 - t) * a + t * b;
}

static void nvdb_majorant_z_worker(i64 z_start, i64 z_end, i32 tid, void *raw) {
    (void)tid;
    const NvdbMajorantCtx *c = (const NvdbMajorantCtx *)raw;
    const CNanoVdbGrid *g = c->g;
    const i32 rx = c->rx, ry = c->ry, rz = c->rz;

    NvdbAccessor acc;
    nvdb_acc_init(&acc, g);

    for (i32 z = (i32)z_start; z < (i32)z_end; ++z) {
        Float wz0 = nvdb_bounds_lerp((Float)z / (Float)rz, c->lo[2], c->hi[2]);
        Float wz1 = nvdb_bounds_lerp((Float)(z + 1) / (Float)rz, c->lo[2], c->hi[2]);
        for (i32 y = 0; y < ry; ++y) {
            Float wy0 = nvdb_bounds_lerp((Float)y / (Float)ry, c->lo[1], c->hi[1]);
            Float wy1 = nvdb_bounds_lerp((Float)(y + 1) / (Float)ry, c->lo[1], c->hi[1]);
            usize zy_base = (usize)rx * ((usize)y + (usize)ry * (usize)z);
            for (i32 x = 0; x < rx; ++x) {
                Float wx0 = nvdb_bounds_lerp((Float)x / (Float)rx, c->lo[0], c->hi[0]);
                Float wx1 = nvdb_bounds_lerp((Float)(x + 1) / (Float)rx, c->lo[0], c->hi[0]);

                f64 imin[3] = { 1e300,  1e300,  1e300};
                f64 imax[3] = {-1e300, -1e300, -1e300};
                Float bx[2] = {wx0, wx1};
                Float by[2] = {wy0, wy1};
                Float bz[2] = {wz0, wz1};
                for (int corner = 0; corner < 8; ++corner) {
                    f64 ic[3];
                    nvdb_world_to_index_vec3r(g, bx[corner & 1], by[(corner >> 1) & 1],
                                              bz[(corner >> 2) & 1], ic);
                    if (ic[0] < imin[0]) imin[0] = ic[0];
                    if (ic[0] > imax[0]) imax[0] = ic[0];
                    if (ic[1] < imin[1]) imin[1] = ic[1];
                    if (ic[1] > imax[1]) imax[1] = ic[1];
                    if (ic[2] < imin[2]) imin[2] = ic[2];
                    if (ic[2] > imax[2]) imax[2] = ic[2];
                }

                i32 ix0 = i32_max(safe_trunc_f64_to_i32(c_floor(imin[0] - 1.0)), g->imin[0]);
                i32 ix1 = i32_min(safe_trunc_f64_to_i32(c_ceil(imax[0] + 1.0)),  g->imax[0]);
                i32 iy0 = i32_max(safe_trunc_f64_to_i32(c_floor(imin[1] - 1.0)), g->imin[1]);
                i32 iy1 = i32_min(safe_trunc_f64_to_i32(c_ceil(imax[1] + 1.0)),  g->imax[1]);
                i32 iz0 = i32_max(safe_trunc_f64_to_i32(c_floor(imin[2] - 1.0)), g->imin[2]);
                i32 iz1 = i32_min(safe_trunc_f64_to_i32(c_ceil(imax[2] + 1.0)),  g->imax[2]);

                f32 cell_max = 0.0f;
                if (ix0 <= ix1 && iy0 <= iy1 && iz0 <= iz1)
                    cell_max = nvdb_bbox_max(g, &acc, ix0, iy0, iz0, ix1, iy1, iz1);

                c->out_max[zy_base + (usize)x] = cell_max;
            }
        }
    }
}

void c_nanovdb_build_majorant(const CNanoVdbGrid *g, i32 rx, i32 ry, i32 rz, f32 *out_max) {
    if (g) c_nanovdb_build_majorant_in_bounds(g, rx, ry, rz, g->wmin, g->wmax, out_max);
}

void c_nanovdb_build_majorant_in_bounds(const CNanoVdbGrid *g, i32 rx, i32 ry, i32 rz,
                                        const Float lo[3], const Float hi[3], f32 *out_max) {
    if (!g || !out_max || rx <= 0 || ry <= 0 || rz <= 0)
        return;
    NvdbMajorantCtx ctx = {g, rx, ry, rz, out_max, lo, hi};
    if (rz > 1 && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, rz, 1, nvdb_majorant_z_worker, &ctx);
    else
        nvdb_majorant_z_worker(0, rz, 0, &ctx);
}
