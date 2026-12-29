// cpp/src/codec/img_ptex.c — Zero-libc Disney Ptex v1 reader and MIP filters.
// Supports Quad & Triangle meshes, UInt8/UInt16/Half/Float texels, Constant/Zipped/DiffZipped/Tiled
// faces, EditData face edits, border modes (Clamp/Black/Periodic), full separable cubic B-spline
// MIP filtering with cross-edge/corner valence handling, lazy reduction levels, dynamic 1D
// anisotropic reductions, elliptical triangle filtering, and thread-safe lazy face decoding.
// Adapted from Disney Ptex's PtexReader, PtexFilters, PtexSeparableFilter,
// PtexSeparableKernel, PtexTriangleFilter, PtexTriangleKernel, PtexUtils and PtexHalf.
// Copyright 2014 Disney Enterprises, Inc.
// See LICENSES/Ptex.txt for the license and disclaimer.

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"

// ============================================================================
// On-Disk Ptex Structures & Internal MIP Storage
// ============================================================================

typedef struct __attribute__((packed)) {
    u8  ulog2;
    u8  vlog2;
    u8  adjedges;
    u8  flags; // bit 0: constant, bit 1: hasEdits, bit 2: nbConstant, bit 3: subface
    i32 adjface[4];
} PtexFaceInfo;
static_assert(sizeof(PtexFaceInfo) == 20, "PtexFaceInfo must be 20 bytes");

typedef struct __attribute__((packed)) {
    u64 leveldatasize;
    u32 levelheadersize;
    u32 nfaces;
} PtexLevelInfo;
static_assert(sizeof(PtexLevelInfo) == 16, "PtexLevelInfo must be 16 bytes");

enum : u8 {
    PTEX_FACE_UNINIT         = 0,
    PTEX_FACE_LOADING        = 1,
    PTEX_FACE_READY_BORROWED = 2,
    PTEX_FACE_READY_OWNED    = 3,
    PTEX_FACE_ERROR          = 4,
};

enum : u32 {
    PTEX_LVL_UNINIT  = 0,
    PTEX_LVL_LOADING = 1,
    PTEX_LVL_READY   = 2,
    PTEX_LVL_ERROR   = 3,
};

typedef struct {
    u8         *data;
    u8          is_tiled;
    u8          tile_u, tile_v;
    u8          ulog2;
    u8          vlog2;
    u8          is_constant;
    _Atomic u8  state;
} PtexFaceData;

typedef struct {
    _Atomic u32   state;
    i32           nfaces;
    u32          *fdh;
    u64          *offsets;
    PtexFaceData *faces;
} PtexMipLevel;

typedef struct PtexRedEntry {
    struct PtexRedEntry *next;
    i32                  faceid;
    u8                   ulog2;
    u8                   vlog2;
    PtexFaceData         fd;
} PtexRedEntry;

struct CPtexTexture {
    u8                      *file_buf;
    usize                    file_len;
    i32                      meshtype;       // 0=Tri, 1=Quad
    i32                      datatype;       // 0=U8, 1=U16, 2=Half, 3=Float
    i32                      alphachan;
    i32                      nchannels;
    i32                      nlevels;
    i32                      nfaces;
    i32                      pixelsize;
    i32                      ubordermode;    // 0=Clamp, 1=Black, 2=Periodic
    i32                      vbordermode;
    i32                      edgefiltermode; // 0=none, 1=tanvec
    PtexFaceInfo            *faceinfos;      // [nfaces]
    u8                      *constdata;      // [nfaces * pixelsize]
    PtexLevelInfo           *levelinfos;     // [nlevels]
    u64                     *level_offsets;  // [nlevels]
    u32                     *l0_fdh;         // [nfaces]
    u64                     *l0_offsets;     // [nfaces]
    PtexFaceData            *l0_faces;       // [nfaces]
    i32                     *rfaceids;       // [nfaces]
    PtexMipLevel            *mip_levels;     // [nlevels]
    _Atomic(PtexRedEntry *)  red_head;
    _Atomic u32              red_lock;
};

PBRT_INLINE u16 ptex_rd16(const u8 *p) { u16 v; __builtin_memcpy(&v, p, 2); return v; }
PBRT_INLINE u32 ptex_rd32(const u8 *p) { u32 v; __builtin_memcpy(&v, p, 4); return v; }
PBRT_INLINE i32 ptex_rdi32(const u8 *p) { i32 v; __builtin_memcpy(&v, p, 4); return v; }
PBRT_INLINE u64 ptex_rd64(const u8 *p) { u64 v; __builtin_memcpy(&v, p, 8); return v; }
PBRT_INLINE f32 ptex_rdf32(const u8 *p) { f32 v; __builtin_memcpy(&v, p, 4); return v; }

PBRT_INLINE i32 ptex_data_size(i32 dt) {
    if (dt == 0) return 1;
    if (dt == 3) return 4;
    return 2;
}

PBRT_INLINE i32 ptex_fi_adjface(const PtexFaceInfo *fi, i32 eid) {
    return fi->adjface[eid & 3];
}

PBRT_INLINE i32 ptex_fi_adjedge(const PtexFaceInfo *fi, i32 eid) {
    return (i32)((fi->adjedges >> ((eid & 3) * 2)) & 3u);
}

// ============================================================================
// Block Decoding: Diff, Planar->Interleaved, Texel Conversion
// ============================================================================

static void ptex_decode_diff(u8 *data, usize size, i32 dt) {
    if (dt == 0) {
        u8 prev = 0;
        for (usize i = 0; i < size; ++i) {
            prev = (u8)(data[i] + prev);
            data[i] = prev;
        }
    } else if (dt == 1) {
        usize n16 = size >> 1;
        u16 prev = 0;
        for (usize i = 0; i < n16; ++i) {
            u16 cur = ptex_rd16(data + i * 2);
            prev = (u16)(cur + prev);
            __builtin_memcpy(data + i * 2, &prev, 2);
        }
    }
}

static void ptex_interleave(const u8 *src, i32 uw, i32 vw, u8 *dst, usize dstride, i32 dt, i32 nchan) {
    usize dsz = (usize)ptex_data_size(dt);
    usize pxsz = (usize)nchan * dsz;
    usize row_src_bytes = (usize)uw * dsz;
    usize plane_bytes = (usize)vw * row_src_bytes;

    for (i32 c = 0; c < nchan; ++c) {
        const u8 *sc = src + (usize)c * plane_bytes;
        usize dst_c_off = (usize)c * dsz;
        for (i32 y = 0; y < vw; ++y) {
            const u8 *srow = sc + (usize)y * row_src_bytes;
            u8 *drow = dst + (usize)y * dstride + dst_c_off;
            if (dsz == 1) {
                for (i32 x = 0; x < uw; ++x)
                    drow[(usize)x * pxsz] = srow[x];
            } else if (dsz == 2) {
                for (i32 x = 0; x < uw; ++x)
                    __builtin_memcpy(drow + (usize)x * pxsz, srow + (usize)x * 2, 2);
            } else {
                for (i32 x = 0; x < uw; ++x)
                    __builtin_memcpy(drow + (usize)x * pxsz, srow + (usize)x * 4, 4);
            }
        }
    }
}

// Keep integer texels in their native range until the accumulated weight is known.
PBRT_INLINE f32 ptex_raw_chan(const u8 *px, i32 dt, i32 ch) {
    if (dt == 0) return (f32)px[ch];
    if (dt == 1) return (f32)ptex_rd16(px + (usize)ch * 2);
    if (dt == 2) return half_to_f32(ptex_rd16(px + (usize)ch * 2));
    return ptex_rdf32(px + (usize)ch * 4);
}

PBRT_INLINE f32 ptex_one(i32 dt) {
    return dt == 0 ? 255.0f : (dt == 1 ? 65535.0f : 1.0f);
}

// Each decoded tiled image has one constant flag per tile after the texels.
PBRT_INLINE const u8 *ptex_tile_flags(const PtexFaceData *fd, i32 pxsz) {
    return fd->data + ((usize)pxsz << (fd->ulog2 + fd->vlog2));
}

static void ptex_convert_pixel(const u8 *px, i32 dt, i32 total_ch, i32 first_ch, i32 n_out, f32 *out) {
    for (i32 i = 0; i < n_out; ++i)
        out[i] = 0.0f;
    if (first_ch < 0 || first_ch >= total_ch)
        return;
    i32 cnt = i32_min(n_out, total_ch - first_ch);
    f32 scale = 1.0f / ptex_one(dt);
    for (i32 i = 0; i < cnt; ++i)
        out[i] = ptex_raw_chan(px, dt, first_ch + i) * scale;
}

static bool ptex_decode_block_into(const CPtexTexture *ptx, u64 file_off, u32 fdh,
                                   i32 uw, i32 vw, u8 *dst, usize dstride) {
    u32 enc = fdh >> 30;
    u64 bsz = (u64)(fdh & 0x3FFFFFFFu);
    if (file_off > ptx->file_len || bsz > ptx->file_len - file_off)
        return false;

    const u8 *src = ptx->file_buf + file_off;
    usize pxsz = (usize)ptx->pixelsize;

    if (enc == 0) { // Constant
        if (bsz < pxsz)
            return false;
        for (i32 y = 0; y < vw; ++y) {
            u8 *drow = dst + (usize)y * dstride;
            for (i32 x = 0; x < uw; ++x)
                memcpy(drow + (usize)x * pxsz, src, pxsz);
        }
        return true;
    }

    if (enc == 1 || enc == 2) { // Zipped or DiffZipped
        usize unpacked = (usize)uw * (usize)vw * pxsz;
        u8 *tmp = (u8 *)sys_alloc(unpacked);
        if (!tmp)
            return false;
        isize dl = c_zlib_decompress_into(src, (usize)bsz, tmp, unpacked);
        if (dl != (isize)unpacked) {
            sys_free(tmp);
            return false;
        }
        if (enc == 2)
            ptex_decode_diff(tmp, unpacked, ptx->datatype);
        ptex_interleave(tmp, uw, vw, dst, dstride, ptx->datatype, ptx->nchannels);
        sys_free(tmp);
        return true;
    }
    return false;
}

static const PtexFaceData *ptex_decode_face_into_slot(const CPtexTexture *ptx,
                                                      u32 fdh, u64 foff,
                                                      u8 ulog2, u8 vlog2,
                                                      PtexFaceData *entry) {
    usize pxsz = (usize)ptx->pixelsize;
    if (ulog2 > 20 || vlog2 > 20 || (u32)ulog2 + (u32)vlog2 > 24u)
        goto fail;

    i32 uw = 1 << ulog2;
    i32 vw = 1 << vlog2;
    usize stride = (usize)uw * pxsz;
    usize tot_bytes = stride * (usize)vw;
    if (tot_bytes > (256ull * 1024ull * 1024ull))
        goto fail;

    u32 enc = fdh >> 30;
    if (enc == 0) { // Constant
        u64 bsz = (u64)(fdh & 0x3FFFFFFFu);
        if (foff > ptx->file_len || bsz < pxsz || bsz > ptx->file_len - foff)
            goto fail;
        u8 *cbuf = (u8 *)sys_alloc(pxsz);
        if (!cbuf) goto fail;
        memcpy(cbuf, ptx->file_buf + foff, pxsz);
        entry->data        = cbuf;
        entry->ulog2       = 0;
        entry->vlog2       = 0;
        entry->is_constant = 1;
        atomic_store_explicit(&entry->state, PTEX_FACE_READY_OWNED, memory_order_release);
        return entry;
    }

    if (enc == 3) { // Tiled
        if (foff > ptx->file_len || ptx->file_len - foff < 6)
            goto fail;
        u8 tul = ptx->file_buf[foff + 0];
        u8 tvl = ptx->file_buf[foff + 1];
        u32 ths = ptex_rd32(ptx->file_buf + foff + 2);
        if (tul > ulog2 || tvl > vlog2)
            goto fail;
        u64 hdr_end = foff + 6;
        if ((u64)ths > ptx->file_len - hdr_end)
            goto fail;

        i32 ntu = 1 << (ulog2 - tul);
        i32 ntv = 1 << (vlog2 - tvl);
        i32 ntiles = ntu * ntv;
        i32 tw = 1 << tul;
        i32 th = 1 << tvl;
        usize tfdh_bytes = (usize)ntiles * 4;
        u32 *tfdh = (u32 *)sys_alloc(tfdh_bytes);
        // Keep the original tile boundaries and constant flags for filtering.
        u8  *tbuf = (u8 *)sys_alloc_zero(tot_bytes + (usize)ntiles);
        if (!tfdh || !tbuf) {
            sys_free(tfdh);
            sys_free(tbuf);
            goto fail;
        }
        isize td = c_zlib_decompress_into(ptx->file_buf + hdr_end, ths, (u8 *)tfdh, tfdh_bytes);
        if (td != (isize)tfdh_bytes) {
            sys_free(tfdh);
            sys_free(tbuf);
            goto fail;
        }
        u64 toff = hdr_end + ths;
        for (i32 ti = 0; ti < ntiles; ++ti) {
            u32 tfv = tfdh[ti];
            tbuf[tot_bytes + (usize)ti] = ((tfv >> 30) == 0);
            u64 tbsz = (u64)(tfv & 0x3FFFFFFFu);
            i32 tv_i = ti / ntu;
            i32 tu_i = ti % ntu;
            u8 *tdst = tbuf + (usize)(tv_i * th) * stride + (usize)(tu_i * tw) * pxsz;
            if (!ptex_decode_block_into(ptx, toff, tfv, tw, th, tdst, stride)) {
                sys_free(tfdh);
                sys_free(tbuf);
                goto fail;
            }
            toff += tbsz;
        }
        sys_free(tfdh);
        entry->is_tiled    = 1;
        entry->tile_u      = tul;
        entry->tile_v      = tvl;
        entry->data        = tbuf;
        entry->ulog2       = ulog2;
        entry->vlog2       = vlog2;
        entry->is_constant = 0;
        atomic_store_explicit(&entry->state, PTEX_FACE_READY_OWNED, memory_order_release);
        return entry;
    }

    // Zipped (1) or DiffZipped (2)
    u8 *pbuf = (u8 *)sys_alloc(tot_bytes);
    if (!pbuf) goto fail;
    if (!ptex_decode_block_into(ptx, foff, fdh, uw, vw, pbuf, stride)) {
        sys_free(pbuf);
        goto fail;
    }
    entry->data        = pbuf;
    entry->ulog2       = ulog2;
    entry->vlog2       = vlog2;
    entry->is_constant = 0;
    atomic_store_explicit(&entry->state, PTEX_FACE_READY_OWNED, memory_order_release);
    return entry;

fail:
    atomic_store_explicit(&entry->state, PTEX_FACE_ERROR, memory_order_release);
    return nullptr;
}

// ============================================================================
// MIP Storage: rfaceids, Lazy Level Headers, Dynamic Reductions
// ============================================================================

static bool ptex_mip_store_init(CPtexTexture *ptx) {
    i32 nf = ptx->nfaces;
    i32 nl = ptx->nlevels > 0 ? ptx->nlevels : 1;
    ptx->rfaceids   = (i32 *)sys_alloc_zero((usize)nf * sizeof(i32));
    ptx->mip_levels = (PtexMipLevel *)sys_alloc_zero((usize)nl * sizeof(PtexMipLevel));
    if (!ptx->rfaceids || !ptx->mip_levels)
        return false;

    // PtexUtils::genRfaceids: stable descending bucket sort by key = isConst ? 1 : min(ulog2, vlog2)
    i32 counts[32] = {};
    i32 offs[32] = {};
    for (i32 i = 0; i < nf; ++i) {
        const PtexFaceInfo *fi = &ptx->faceinfos[i];
        i32 mn = fi->ulog2 < fi->vlog2 ? (i32)fi->ulog2 : (i32)fi->vlog2;
        i32 key = ((fi->flags & 1u) != 0) ? 1 : mn;
        if (key < 0) key = 0;
        if (key > 31) key = 31;
        counts[key]++;
    }
    i32 acc = 0;
    for (i32 k = 31; k >= 0; --k) {
        offs[k] = acc;
        acc += counts[k];
    }
    for (i32 i = 0; i < nf; ++i) {
        const PtexFaceInfo *fi = &ptx->faceinfos[i];
        i32 mn = fi->ulog2 < fi->vlog2 ? (i32)fi->ulog2 : (i32)fi->vlog2;
        i32 key = ((fi->flags & 1u) != 0) ? 1 : mn;
        if (key < 0) key = 0;
        if (key > 31) key = 31;
        ptx->rfaceids[i] = offs[key]++;
    }
    return true;
}

static void ptex_mip_store_free(CPtexTexture *ptx) {
    if (ptx->rfaceids) {
        sys_free(ptx->rfaceids);
        ptx->rfaceids = nullptr;
    }
    if (ptx->mip_levels) {
        for (i32 li = 1; li < ptx->nlevels; ++li) {
            PtexMipLevel *lv = &ptx->mip_levels[li];
            if (lv->faces && lv->nfaces > 0) {
                for (i32 fi = 0; fi < lv->nfaces; ++fi) {
                    u8 st = atomic_load_explicit(&lv->faces[fi].state, memory_order_relaxed);
                    if (st == PTEX_FACE_READY_OWNED)
                        sys_free(lv->faces[fi].data);
                }
            }
            sys_free(lv->faces);
            sys_free(lv->offsets);
            sys_free(lv->fdh);
        }
        sys_free(ptx->mip_levels);
        ptx->mip_levels = nullptr;
    }
    PtexRedEntry *cur = atomic_load_explicit(&ptx->red_head, memory_order_relaxed);
    while (cur) {
        PtexRedEntry *nxt = cur->next;
        sys_free(cur->fd.data);
        sys_free(cur);
        cur = nxt;
    }
    atomic_store_explicit(&ptx->red_head, nullptr, memory_order_relaxed);
}

static PtexMipLevel *ptex_get_level(const CPtexTexture *ptx, i32 levelid) {
    if (!ptx->mip_levels || levelid <= 0 || levelid >= ptx->nlevels)
        return nullptr;
    PtexMipLevel *lv = &ptx->mip_levels[levelid];
    for (;;) {
        u32 st = atomic_load_explicit(&lv->state, memory_order_acquire);
        if (st == PTEX_LVL_READY) return lv;
        if (st == PTEX_LVL_ERROR) return nullptr;
        if (st == PTEX_LVL_LOADING) {
            sys_sched_yield();
            continue;
        }
        u32 expected = PTEX_LVL_UNINIT;
        if (atomic_compare_exchange_strong_explicit(&lv->state, &expected, PTEX_LVL_LOADING,
                                                    memory_order_acq_rel, memory_order_acquire))
            break;
    }

    const PtexLevelInfo *li = &ptx->levelinfos[levelid];
    u64 lpos = ptx->level_offsets[levelid];
    if (li->nfaces == 0 || li->nfaces > (u32)ptx->nfaces ||
        lpos > ptx->file_len || (u64)li->levelheadersize > ptx->file_len - lpos) {
        atomic_store_explicit(&lv->state, PTEX_LVL_ERROR, memory_order_release);
        return nullptr;
    }

    i32 lnf = (i32)li->nfaces;
    usize fdh_bytes = (usize)lnf * 4;
    u32 *fdh = (u32 *)sys_alloc_zero(fdh_bytes);
    u64 *offs = (u64 *)sys_alloc_zero((usize)lnf * sizeof(u64));
    PtexFaceData *faces = (PtexFaceData *)sys_alloc_zero((usize)lnf * sizeof(PtexFaceData));
    if (!fdh || !offs || !faces ||
        c_zlib_decompress_into(ptx->file_buf + lpos, li->levelheadersize, (u8 *)fdh, fdh_bytes) != (isize)fdh_bytes) {
        sys_free(fdh);
        sys_free(offs);
        sys_free(faces);
        atomic_store_explicit(&lv->state, PTEX_LVL_ERROR, memory_order_release);
        return nullptr;
    }

    u64 cur_off = lpos + (u64)li->levelheadersize;
    for (i32 i = 0; i < lnf; ++i) {
        offs[i] = cur_off;
        cur_off += (u64)(fdh[i] & 0x3FFFFFFFu);
    }

    lv->nfaces  = lnf;
    lv->fdh     = fdh;
    lv->offsets = offs;
    lv->faces   = faces;
    atomic_store_explicit(&lv->state, PTEX_LVL_READY, memory_order_release);
    return lv;
}

// PtexHalf rounds halfway values away from zero (including subnormals).
static u16 ptex_half(f32 x) {
    if (x == 0.0f) return 0;
    u32 bits = f32_to_u32(x);
    u32 sign = (bits >> 16) & 0x8000u;
    u32 e = (bits >> 23) & 0xffu;
    if (e <= 112)
        return (u16)(sign | (u32)((f64)c_fabsf(x) * 0x1p24 + 0.5));
    if (e >= 143)
        return (u16)(sign | 0x7c00u | (e == 255 ? (bits & 0x7fffffu) >> 13 : 0u));
    return (u16)(sign | (((e - 112u) << 10) + (((bits & 0x7fffffu) + 0x1000u) >> 13)));
}

static void ptex_reduce_pair_chan(const u8 *p0, const u8 *p1, i32 dt, i32 ch, u8 *dst) {
    if (dt == 0) {
        dst[ch] = (u8)(((u32)p0[ch] + (u32)p1[ch]) >> 1);
    } else if (dt == 1) {
        u16 v0 = ptex_rd16(p0 + (usize)ch * 2);
        u16 v1 = ptex_rd16(p1 + (usize)ch * 2);
        u16 avg = (u16)(((u32)v0 + (u32)v1) >> 1);
        __builtin_memcpy(dst + (usize)ch * 2, &avg, 2);
    } else if (dt == 2) {
        f32 v0 = half_to_f32(ptex_rd16(p0 + (usize)ch * 2));
        f32 v1 = half_to_f32(ptex_rd16(p1 + (usize)ch * 2));
        u16 avg = ptex_half(0.5f * (v0 + v1));
        __builtin_memcpy(dst + (usize)ch * 2, &avg, 2);
    } else {
        f32 v0 = ptex_rdf32(p0 + (usize)ch * 4);
        f32 v1 = ptex_rdf32(p1 + (usize)ch * 4);
        f32 avg = 0.5f * (v0 + v1);
        __builtin_memcpy(dst + (usize)ch * 4, &avg, 4);
    }
}

static void ptex_reduce_u(const u8 *src, i32 du, i32 dv, i32 dt, i32 nc, i32 pxsz, u8 *dst) {
    usize srow = (usize)(du * 2) * (usize)pxsz;
    usize drow = (usize)du * (usize)pxsz;
    for (i32 y = 0; y < dv; ++y) {
        const u8 *sr = src + (usize)y * srow;
        u8 *dr = dst + (usize)y * drow;
        for (i32 x = 0; x < du; ++x) {
            const u8 *p0 = sr + (usize)(x * 2) * (usize)pxsz;
            const u8 *p1 = p0 + (usize)pxsz;
            u8 *dp = dr + (usize)x * (usize)pxsz;
            for (i32 c = 0; c < nc; ++c)
                ptex_reduce_pair_chan(p0, p1, dt, c, dp);
        }
    }
}

static void ptex_reduce_v(const u8 *src, i32 du, i32 dv, i32 dt, i32 nc, i32 pxsz, u8 *dst) {
    usize row = (usize)du * (usize)pxsz;
    for (i32 y = 0; y < dv; ++y) {
        const u8 *sr0 = src + (usize)(y * 2) * row;
        const u8 *sr1 = sr0 + row;
        u8 *dr = dst + (usize)y * row;
        for (i32 x = 0; x < du; ++x) {
            const u8 *p0 = sr0 + (usize)x * (usize)pxsz;
            const u8 *p1 = sr1 + (usize)x * (usize)pxsz;
            u8 *dp = dr + (usize)x * (usize)pxsz;
            for (i32 c = 0; c < nc; ++c)
                ptex_reduce_pair_chan(p0, p1, dt, c, dp);
        }
    }
}

// A one-axis reduction takes one or two parent tiles. A child tile is
// constant only if both parents are constant and contain the same pixel.
static void ptex_reduce_tile_flags(const PtexFaceData *src, i32 pxsz,
                                    i32 ntu, i32 ntv, u8 *dst) {
    const u8 *flags = ptex_tile_flags(src, pxsz);
    i32 su = 1 << (src->ulog2 - src->tile_u);
    i32 sv = 1 << (src->vlog2 - src->tile_v);
    i32 nu = su / ntu, nv = sv / ntv;
    usize xstride = (usize)pxsz << src->tile_u;
    usize ystride = (usize)pxsz << (src->ulog2 + src->tile_v);
    i32 step = (nv - 1) * su + (nu - 1);
    usize delta = (usize)(nv - 1) * ystride + (usize)(nu - 1) * xstride;
    for (i32 v = 0; v < ntv; ++v) {
        for (i32 u = 0; u < ntu; ++u) {
            i32 index = v * nv * su + u * nu;
            bool constant = flags[index] && flags[index + step];
            if (constant && step != 0) {
                const u8 *p = src->data + (usize)(v * nv) * ystride + (usize)(u * nu) * xstride;
                constant = memcmp(p, p + delta, (usize)pxsz) == 0;
            }
            dst[v * ntu + u] = constant;
        }
    }
}

static void ptex_reduce_triangle(const CPtexTexture *ptx, const u8 *src, i32 width, u8 *dst) {
    const i32 n = 2 * width;
    const usize px = (usize)ptx->pixelsize;
    const i32 dt = ptx->datatype;
    for (i32 y = 0; y < width; ++y) {
        for (i32 x = 0; x < width; ++x, dst += px) {
            // Three children share a corner. The inverted fourth child is
            // stored across the diagonal of the packed square.
            const u8 *a = src + (usize)(2 * y * n + 2 * x) * px;
            const u8 *b = src + (usize)((n - 1 - 2 * x) * n + n - 1 - 2 * y) * px;
            for (i32 c = 0; c < ptx->nchannels; ++c) {
                f32 sum = ptex_raw_chan(a, dt, c) + ptex_raw_chan(a + px, dt, c) +
                          ptex_raw_chan(a + (usize)n * px, dt, c) + ptex_raw_chan(b, dt, c);
                f32 avg = 0.25f * sum;
                if (dt == 0) dst[c] = (u8)avg;
                else if (dt == 3) __builtin_memcpy(dst + (usize)c * 4, &avg, 4);
                else {
                    u16 value = (dt == 1) ? (u16)avg : ptex_half(avg);
                    __builtin_memcpy(dst + (usize)c * 2, &value, 2);
                }
            }
        }
    }
}

// ============================================================================
// Thread-Safe Lazy Level-0 Face Loader & PtexReader::getData(faceid, res)
// ============================================================================

static const PtexFaceData *ptex_load_face(const CPtexTexture *ptx, i32 face_id) {
    if (!ptx || face_id < 0 || face_id >= ptx->nfaces)
        return nullptr;

    PtexFaceData *entry = &ptx->l0_faces[face_id];
    for (;;) {
        u8 st = atomic_load_explicit(&entry->state, memory_order_acquire);
        if (st == PTEX_FACE_READY_BORROWED || st == PTEX_FACE_READY_OWNED)
            return entry;
        if (st == PTEX_FACE_ERROR)
            return nullptr;
        if (st == PTEX_FACE_LOADING) {
            sys_sched_yield();
            continue;
        }
        u8 expected = PTEX_FACE_UNINIT;
        if (atomic_compare_exchange_strong_explicit(&entry->state, &expected, PTEX_FACE_LOADING,
                                                    memory_order_acq_rel, memory_order_acquire))
            break;
    }

    const PtexFaceInfo *fi = &ptx->faceinfos[face_id];
    usize pxsz = (usize)ptx->pixelsize;
    if ((fi->flags & 1u) != 0 || (fi->ulog2 == 0 && fi->vlog2 == 0)) {
        entry->data        = ptx->constdata + (usize)face_id * pxsz;
        entry->ulog2       = 0;
        entry->vlog2       = 0;
        entry->is_constant = 1;
        atomic_store_explicit(&entry->state, PTEX_FACE_READY_BORROWED, memory_order_release);
        return entry;
    }

    return ptex_decode_face_into_slot(ptx, ptx->l0_fdh[face_id], ptx->l0_offsets[face_id],
                                      fi->ulog2, fi->vlog2, entry);
}

static const PtexFaceData *ptex_get_data_res(const CPtexTexture *ptx, i32 face_id,
                                             i32 ulog2, i32 vlog2,
                                             PtexFaceData *const_fallback) {
    if (!ptx || face_id < 0 || face_id >= ptx->nfaces || ulog2 < 0 || vlog2 < 0)
        return nullptr;

    const PtexFaceInfo *fi = &ptx->faceinfos[face_id];
    if ((fi->flags & 1u) != 0 || (ulog2 == 0 && vlog2 == 0)) {
        const_fallback->data        = ptx->constdata + (usize)face_id * (usize)ptx->pixelsize;
        const_fallback->ulog2       = 0;
        const_fallback->vlog2       = 0;
        const_fallback->is_constant = 1;
        atomic_store_explicit(&const_fallback->state, PTEX_FACE_READY_BORROWED, memory_order_relaxed);
        return const_fallback;
    }

    i32 redu = (i32)fi->ulog2 - ulog2;
    i32 redv = (i32)fi->vlog2 - vlog2;
    if (redu < 0 || redv < 0)
        return nullptr;

    if (redu == 0 && redv == 0)
        return ptex_load_face(ptx, face_id);

    if (redu == redv && (fi->flags & 2u) == 0 && redu < ptx->nlevels) {
        PtexMipLevel *lv = ptex_get_level(ptx, redu);
        if (lv) {
            i32 rfid = ptx->rfaceids[face_id];
            if (rfid >= 0 && rfid < lv->nfaces) {
                PtexFaceData *slot = &lv->faces[rfid];
                for (;;) {
                    u8 st = atomic_load_explicit(&slot->state, memory_order_acquire);
                    if (st == PTEX_FACE_READY_BORROWED || st == PTEX_FACE_READY_OWNED)
                        return slot;
                    if (st == PTEX_FACE_ERROR)
                        return nullptr;
                    if (st == PTEX_FACE_LOADING) {
                        sys_sched_yield();
                        continue;
                    }
                    u8 expected = PTEX_FACE_UNINIT;
                    if (atomic_compare_exchange_strong_explicit(&slot->state, &expected, PTEX_FACE_LOADING,
                                                                memory_order_acq_rel, memory_order_acquire))
                        return ptex_decode_face_into_slot(ptx, lv->fdh[rfid], lv->offsets[rfid],
                                                          (u8)ulog2, (u8)vlog2, slot);
                }
            }
        }
    }

    // Dynamic reduction cache (lock-free acquire walk + spinlock prepend)
    CPtexTexture *mut = (CPtexTexture *)ptx;
    PtexRedEntry *head0 = atomic_load_explicit(&mut->red_head, memory_order_acquire);
    for (PtexRedEntry *cur = head0; cur; cur = cur->next) {
        if (cur->faceid == face_id && cur->ulog2 == (u8)ulog2 && cur->vlog2 == (u8)vlog2)
            return &cur->fd;
    }

    bool triangle = ptx->meshtype == 0;
    if (triangle && (redu != redv || ulog2 != vlog2)) return nullptr;
    bool blendu = (redu == redv) ? ((ulog2 & 1) != 0) : (redu > redv);
    i32 rec_u = ulog2 + (triangle || blendu);
    i32 rec_v = vlog2 + (triangle || !blendu);
    PtexFaceData src_cfb;
    const PtexFaceData *src_fd = ptex_get_data_res(ptx, face_id, rec_u, rec_v, &src_cfb);
    if (!src_fd)
        return nullptr;
    if (src_fd->is_constant) {
        const_fallback->data        = ptx->constdata + (usize)face_id * (usize)ptx->pixelsize;
        const_fallback->ulog2       = 0;
        const_fallback->vlog2       = 0;
        const_fallback->is_constant = 1;
        atomic_store_explicit(&const_fallback->state, PTEX_FACE_READY_BORROWED, memory_order_relaxed);
        return const_fallback;
    }

    i32 du = 1 << ulog2;
    i32 dv = 1 << vlog2;
    usize dtot = (usize)du * (usize)dv * (usize)ptx->pixelsize;
    // Quad reductions preserve the parent's tile dimensions where possible.
    bool tiled = !triangle && src_fd->is_tiled;
    i32 tul = tiled ? i32_min(src_fd->tile_u, ulog2) : ulog2;
    i32 tvl = tiled ? i32_min(src_fd->tile_v, vlog2) : vlog2;
    i32 ntu = du >> tul, ntv = dv >> tvl;
    i32 ntiles = ntu * ntv;
    u8 *dbuf = (u8 *)sys_alloc_zero(dtot + (ntiles > 1 ? (usize)ntiles : 0));
    PtexRedEntry *node = (PtexRedEntry *)sys_alloc_zero(sizeof(PtexRedEntry));
    if (!dbuf || !node) {
        sys_free(dbuf);
        sys_free(node);
        return nullptr;
    }
    if (triangle)
        ptex_reduce_triangle(ptx, src_fd->data, du, dbuf);
    else if (blendu)
        ptex_reduce_u(src_fd->data, du, dv, ptx->datatype, ptx->nchannels, ptx->pixelsize, dbuf);
    else
        ptex_reduce_v(src_fd->data, du, dv, ptx->datatype, ptx->nchannels, ptx->pixelsize, dbuf);

    if (ntiles > 1) {
        node->fd.is_tiled = 1;
        node->fd.tile_u = (u8)tul;
        node->fd.tile_v = (u8)tvl;
        ptex_reduce_tile_flags(src_fd, ptx->pixelsize, ntu, ntv, dbuf + dtot);
    }

    node->faceid         = face_id;
    node->ulog2          = (u8)ulog2;
    node->vlog2          = (u8)vlog2;
    node->fd.data        = dbuf;
    node->fd.ulog2       = (u8)ulog2;
    node->fd.vlog2       = (u8)vlog2;
    node->fd.is_constant = 0;
    atomic_store_explicit(&node->fd.state, PTEX_FACE_READY_OWNED, memory_order_relaxed);

    for (;;) {
        u32 expected = 0;
        if (atomic_compare_exchange_strong_explicit(&mut->red_lock, &expected, 1u,
                                                    memory_order_acq_rel, memory_order_acquire))
            break;
        sys_sched_yield();
    }
    PtexRedEntry *head1 = atomic_load_explicit(&mut->red_head, memory_order_relaxed);
    for (PtexRedEntry *cur = head1; cur; cur = cur->next) {
        if (cur->faceid == face_id && cur->ulog2 == (u8)ulog2 && cur->vlog2 == (u8)vlog2) {
            atomic_store_explicit(&mut->red_lock, 0u, memory_order_release);
            sys_free(dbuf);
            sys_free(node);
            return &cur->fd;
        }
    }
    node->next = head1;
    atomic_store_explicit(&mut->red_head, node, memory_order_release);
    atomic_store_explicit(&mut->red_lock, 0u, memory_order_release);
    return &node->fd;
}

// ============================================================================
// Open & Close
// ============================================================================

CPtexTexture *c_ptex_open(const char *path) {
    if (!path)
        return nullptr;
    usize len = 0;
    u8 *fbuf = sys_read_entire_file(path, &len);
    if (!fbuf || len < 64) {
        sys_free(fbuf);
        return nullptr;
    }

    if (ptex_rd32(fbuf + 0) != 0x78657450u) { // "Ptex"
        sys_free(fbuf);
        return nullptr;
    }
    u32 ver = ptex_rd32(fbuf + 4);
    u32 mt  = ptex_rd32(fbuf + 8);
    u32 dt  = ptex_rd32(fbuf + 12);
    i32 ac  = ptex_rdi32(fbuf + 16);
    u16 nc  = ptex_rd16(fbuf + 20);
    u16 nl  = ptex_rd16(fbuf + 22);
    u32 nf  = ptex_rd32(fbuf + 24);
    u32 ehs = ptex_rd32(fbuf + 28);
    u32 fis = ptex_rd32(fbuf + 32);
    u32 cds = ptex_rd32(fbuf + 36);
    u32 lis = ptex_rd32(fbuf + 40);
    u64 lds = ptex_rd64(fbuf + 48);
    u32 mdz = ptex_rd32(fbuf + 56);

    if (ver != 1 || mt > 1 || dt > 3 || nc == 0 || nc > 64 || nl == 0 || nf == 0 || nf > 16777216u) {
        sys_free(fbuf);
        return nullptr;
    }
    if ((u64)ehs > len - 64) {
        sys_free(fbuf);
        return nullptr;
    }

    u8 ext[40] = {};
    usize ext_copy = ehs > 40 ? 40 : ehs;
    if (ext_copy > 0)
        memcpy(ext, fbuf + 64, ext_copy);
    u16 ub = ptex_rd16(ext + 0);
    u16 vb = ptex_rd16(ext + 4);
    u16 ef = ptex_rd16(ext + 6);
    u32 lmdhz = ptex_rd32(ext + 8);
    u64 lmdd  = ptex_rd64(ext + 16);
    u64 eds   = ptex_rd64(ext + 24);
    u64 edp_hdr = ptex_rd64(ext + 32);

    u64 fi_pos = 64 + (u64)ehs;
    if ((u64)fis > len - fi_pos) { sys_free(fbuf); return nullptr; }
    u64 cd_pos = fi_pos + fis;
    if ((u64)cds > len - cd_pos) { sys_free(fbuf); return nullptr; }
    u64 li_pos = cd_pos + cds;
    u64 need_lis = (u64)nl * 16ull;
    if ((u64)lis < need_lis || (u64)lis > len - li_pos) { sys_free(fbuf); return nullptr; }
    u64 ld_pos = li_pos + lis;
    if (lds > len - ld_pos) { sys_free(fbuf); return nullptr; }
    u64 ld_end = ld_pos + lds;

    CPtexTexture *ptx = (CPtexTexture *)sys_alloc_zero(sizeof(CPtexTexture));
    if (!ptx) { sys_free(fbuf); return nullptr; }

    i32 pxsz = ptex_data_size((i32)dt) * (i32)nc;
    ptx->file_buf       = fbuf;
    ptx->file_len       = len;
    ptx->meshtype       = (i32)mt;
    ptx->datatype       = (i32)dt;
    ptx->alphachan      = ac;
    ptx->nchannels      = (i32)nc;
    ptx->nlevels        = (i32)nl;
    ptx->nfaces         = (i32)nf;
    ptx->pixelsize      = pxsz;
    ptx->ubordermode    = (i32)ub;
    ptx->vbordermode    = (i32)vb;
    ptx->edgefiltermode = (i32)ef;

    // 1. Decompress FaceInfo array
    usize fi_bytes = (usize)nf * sizeof(PtexFaceInfo);
    ptx->faceinfos = (PtexFaceInfo *)sys_alloc_zero(fi_bytes);
    if (!ptx->faceinfos ||
        c_zlib_decompress_into(fbuf + fi_pos, fis, (u8 *)ptx->faceinfos, fi_bytes) != (isize)fi_bytes)
        goto fail;

    // 2. Decompress ConstData
    u64 cd_bytes = (u64)nf * (u64)pxsz;
    if (cd_bytes > (256ull * 1024ull * 1024ull))
        goto fail;
    ptx->constdata = (u8 *)sys_alloc_zero((usize)cd_bytes);
    if (!ptx->constdata ||
        c_zlib_decompress_into(fbuf + cd_pos, cds, ptx->constdata, (usize)cd_bytes) != (isize)cd_bytes)
        goto fail;

    // 3. LevelInfo & per-level offsets
    ptx->levelinfos    = (PtexLevelInfo *)sys_alloc((usize)need_lis);
    ptx->level_offsets = (u64 *)sys_alloc((usize)nl * sizeof(u64));
    if (!ptx->levelinfos || !ptx->level_offsets)
        goto fail;
    memcpy(ptx->levelinfos, fbuf + li_pos, (usize)need_lis);
    u64 lpos = ld_pos;
    for (u32 i = 0; i < nl; ++i) {
        ptx->level_offsets[i] = lpos;
        lpos += ptx->levelinfos[i].leveldatasize;
    }

    // 4. Level 0 FaceDataHeaders & offsets
    u32 l0_lhs = ptx->levelinfos[0].levelheadersize;
    u32 l0_nf  = ptx->levelinfos[0].nfaces;
    if (l0_nf != nf || (u64)l0_lhs > len - ld_pos)
        goto fail;

    usize fdh_bytes = (usize)nf * 4;
    ptx->l0_fdh     = (u32 *)sys_alloc_zero(fdh_bytes);
    ptx->l0_offsets = (u64 *)sys_alloc_zero((usize)nf * sizeof(u64));
    ptx->l0_faces   = (PtexFaceData *)sys_alloc_zero((usize)nf * sizeof(PtexFaceData));
    if (!ptx->l0_fdh || !ptx->l0_offsets || !ptx->l0_faces)
        goto fail;
    if (c_zlib_decompress_into(fbuf + ld_pos, l0_lhs, (u8 *)ptx->l0_fdh, fdh_bytes) != (isize)fdh_bytes)
        goto fail;

    u64 cur_off = ld_pos + l0_lhs;
    for (u32 i = 0; i < nf; ++i) {
        ptx->l0_offsets[i] = cur_off;
        cur_off += (u64)(ptx->l0_fdh[i] & 0x3FFFFFFFu);
    }

    // 5. Optional EditData section (face edits)
    u64 p_a3 = len;
    u64 rem = len - ld_end;
    if ((u64)mdz <= rem) {
        rem -= mdz;
        if (rem >= 8) {
            rem -= 8;
            if ((u64)lmdhz <= rem) {
                rem -= lmdhz;
                if (lmdd <= rem) {
                    rem -= lmdd;
                    p_a3 = len - rem;
                }
            }
        }
    }
    if (edp_hdr <= len) {
        u64 ed_start = (edp_hdr > p_a3) ? edp_hdr : p_a3;
        u64 ed_end = len;
        if (edp_hdr > 0 && eds <= len - ed_start)
            ed_end = ed_start + eds;
        u64 ep = ed_start;
        while (ep + 5 <= ed_end) {
            u8 et = fbuf[ep];
            u32 es = ptex_rd32(fbuf + ep + 1);
            if (es == 0 || (u64)es > ed_end - (ep + 5))
                break;
            u64 body = ep + 5;
            u64 ep_next = body + es;
            if (et == 0 && (u64)28 + (u64)pxsz <= es) { // EditType::face
                u32 efid = ptex_rd32(fbuf + body);
                if (efid < nf) {
                    memcpy(&ptx->faceinfos[efid], fbuf + body + 4, 20);
                    ptx->faceinfos[efid].flags |= 2u; // flag_hasedits
                    memcpy(ptx->constdata + (usize)efid * (usize)pxsz, fbuf + body + 28, (usize)pxsz);
                    if ((ptx->faceinfos[efid].flags & 1u) == 0) {
                        ptx->l0_fdh[efid] = ptex_rd32(fbuf + body + 24);
                        ptx->l0_offsets[efid] = body + 28 + (u64)pxsz;
                    }
                }
            }
            ep = ep_next;
        }
    }

    // 6. Initialize MIP store after face edits so rfaceids reflects edited resolutions.
    if (!ptex_mip_store_init(ptx))
        goto fail;

    return ptx;

fail:
    c_ptex_close(ptx);
    return nullptr;
}

void c_ptex_close(CPtexTexture *ptx) {
    if (!ptx)
        return;
    ptex_mip_store_free(ptx);
    if (ptx->l0_faces) {
        for (i32 i = 0; i < ptx->nfaces; ++i) {
            u8 st = atomic_load_explicit(&ptx->l0_faces[i].state, memory_order_relaxed);
            if (st == PTEX_FACE_READY_OWNED)
                sys_free(ptx->l0_faces[i].data);
        }
        sys_free(ptx->l0_faces);
    }
    sys_free(ptx->l0_offsets);
    sys_free(ptx->l0_fdh);
    sys_free(ptx->level_offsets);
    sys_free(ptx->levelinfos);
    sys_free(ptx->constdata);
    sys_free(ptx->faceinfos);
    sys_free(ptx->file_buf);
    sys_free(ptx);
}

i32 c_ptex_num_faces(const CPtexTexture *ptx) {
    return ptx ? ptx->nfaces : 0;
}

i32 c_ptex_num_channels(const CPtexTexture *ptx) {
    return ptx ? ptx->nchannels : 0;
}

// ============================================================================
// Upstream Disney Ptex Separable Cubic B-Spline MIP Filter (f_bspline)
// ============================================================================

typedef struct {
    i32 ulog2, vlog2;
    i32 u, v;
    i32 uw, vw;
    f32 ku[10];
    f32 kv[10];
    i32 kuo, kvo;
    i32 rot;
} PtexKernel;

typedef struct {
    const CPtexTexture *ptx;
    f32                *result;
    f32                *weight;
    i32                 first_chan;
    i32                 nchan;
    i32                 dt;
    i32                 umode;
    i32                 vmode;
    i32                 efm;
    i32                 pxsz;
} PtexFilterCtx;

PBRT_INLINE f32 ptex_bspline_eval(f32 x) {
    x = c_fabsf(x);
    // Match PtexBicubicFilter at sharpness zero, including the rounded
    // coefficients and Horner order near the two-texel support boundary.
    const f32 third = 1.0f / 3.0f;
    if (x < 1.0f) return (0.5f * x - 1.0f) * x * x + (1.0f - third);
    if (x < 2.0f) return (((third - 0.5f) * x + 1.0f) * x - 2.0f) * x + (2.0f - 2.0f * third);
    return 0.0f;
}

PBRT_INLINE f32 ptex_blur_eval(f32 x) {
    x = c_fabsf(x);
    // A one- or two-texel axis uses Ptex's cubic Hermite low-pass kernel.
    return x < 1.0f ? (2.0f * x - 3.0f) * x * x + 1.0f : 0.0f;
}

PBRT_INLINE i32 ptex_calc_res_from_width(f32 w) {
    if (!(w > 0.0f)) return 31;
    i32 e = 0;
    u32 bits;
    __builtin_memcpy(&bits, &w, 4);
    e = (i32)((bits >> 23) & 0xFFu) - 127;
    if (e == -127) return 31;
    return -e;
}

static void ptex_build_kernel_axis(f32 u, f32 uw_in, i32 f_ulog2,
                                   i32 *out_ulog2, i32 *out_u, i32 *out_uw, f32 ku[10]) {
    const f32 max_w = 1.0f / (f32)(1 << f_ulog2);
    f32 uw = uw_in < max_w ? max_w : uw_in;
    if (uw >= 0.25f) {
        if (uw < 0.5f) {
            *out_ulog2 = 2;
            f32 up = u * 4.0f - 0.5f;
            i32 i1 = (i32)c_ceilf(up - 2.0f);
            i32 i2 = (i32)c_ceilf(up + 2.0f);
            i1 = i1 & -2;
            i2 = (i2 + 1) & -2;
            i32 kw = i2 - i1;
            if (kw > 10) kw = 10;
            *out_u = i1;
            *out_uw = kw;
            f32 x1 = (f32)i1 - up;
            for (i32 k = 0; k < kw; k += 2) {
                f32 xa = x1 + (f32)k;
                ku[k] = ptex_bspline_eval(xa);
                ku[k + 1] = ptex_bspline_eval(xa + 1.0f);
            }
        } else if (uw < 1.0f) {
            *out_ulog2 = 1;
            f32 up = u * 2.0f - 0.5f;
            i32 ku1 = (i32)c_floorf(u - 0.5f) * 2;
            *out_u = ku1;
            *out_uw = 4;
            f32 x1 = (f32)ku1 - up;
            f32 s = 1.0f / (uw * 1.5f + 0.5f);
            for (i32 k = 0; k < 4; k += 2) {
                f32 xa = x1 + (f32)k;
                ku[k] = ptex_blur_eval(xa * s);
                ku[k + 1] = ptex_blur_eval((xa + 1.0f) * s);
            }
        } else {
            *out_ulog2 = 0;
            f32 up = u - 0.5f;
            f32 ui0f = c_floorf(up);
            f32 w0 = ptex_blur_eval(up - ui0f);
            *out_u = (i32)ui0f;
            *out_uw = 2;
            ku[0] = w0;
            ku[1] = 1.0f - w0;
        }
        return;
    }

    i32 rl = ptex_calc_res_from_width(uw);
    if (rl < 0) rl = 0;
    if (rl > f_ulog2) rl = f_ulog2;
    *out_ulog2 = rl;
    i32 resu = 1 << rl;
    f32 up = u * (f32)resu - 0.5f;
    f32 uwpix = uw * (f32)resu;
    f32 dupix = uwpix * 2.0f;
    i32 u1 = (i32)c_ceilf(up - dupix);
    i32 u2 = (i32)c_ceilf(up + dupix);
    i32 kw = u2 - u1;
    if (kw > 10) kw = 10;
    if (kw < 1) kw = 1;
    *out_u = u1;
    *out_uw = kw;
    f32 x1 = ((f32)u1 - up) / uwpix;
    f32 step = 1.0f / uwpix;
    for (i32 k = 0; k < kw; ++k)
        ku[k] = ptex_bspline_eval(x1 + (f32)k * step);
}

static f32 ptex_k_accum(const f32 *arr, i32 start, i32 n) {
    f32 s = 0.0f;
    for (i32 i = 0; i < n; ++i) s += arr[start + i];
    return s;
}

static f32 ptex_k_weight(const PtexKernel *k) {
    return ptex_k_accum(k->ku, k->kuo, k->uw) * ptex_k_accum(k->kv, k->kvo, k->vw);
}

static void ptex_k_strip_zeros(PtexKernel *k) {
    while (k->uw > 1 && k->ku[k->kuo] == 0.0f) { k->kuo++; k->u++; k->uw--; }
    while (k->uw > 1 && k->ku[k->kuo + k->uw - 1] == 0.0f) { k->uw--; }
    while (k->vw > 1 && k->kv[k->kvo] == 0.0f) { k->kvo++; k->v++; k->vw--; }
    while (k->vw > 1 && k->kv[k->kvo + k->vw - 1] == 0.0f) { k->vw--; }
}

static void ptex_k_set(PtexKernel *dst, i32 ul, i32 vl, i32 u, i32 v, i32 uw, i32 vw,
                       const f32 *ku_s, i32 kuo_s, const f32 *kv_s, i32 kvo_s, i32 rot) {
    f32 tu[10], tv[10];
    if (uw > 10) uw = 10;
    if (vw > 10) vw = 10;
    for (i32 i = 0; i < uw; ++i) tu[i] = ku_s[kuo_s + i];
    for (i32 i = 0; i < vw; ++i) tv[i] = kv_s[kvo_s + i];
    dst->ulog2 = ul; dst->vlog2 = vl;
    dst->u = u; dst->v = v;
    dst->uw = uw; dst->vw = vw;
    for (i32 i = 0; i < uw; ++i) dst->ku[i] = tu[i];
    for (i32 i = 0; i < vw; ++i) dst->kv[i] = tv[i];
    dst->kuo = 0; dst->kvo = 0;
    dst->rot = rot;
}

static void ptex_k_merge_L(PtexKernel *k, i32 mode) {
    i32 w = -k->u;
    if (mode != 1 && w < k->uw)
        k->ku[k->kuo + w] += ptex_k_accum(k->ku, k->kuo, w);
    k->kuo += w;
    k->uw -= w;
    k->u = 0;
}

static void ptex_k_merge_R(PtexKernel *k, i32 mode) {
    i32 resu = 1 << k->ulog2;
    i32 w = (k->u + k->uw) - resu;
    i32 kpw = k->kuo + k->uw - w;
    if (mode != 1 && w < k->uw)
        k->ku[kpw - 1] += ptex_k_accum(k->ku, kpw, w);
    k->uw -= w;
}

static void ptex_k_merge_B(PtexKernel *k, i32 mode) {
    i32 w = -k->v;
    if (mode != 1 && w < k->vw)
        k->kv[k->kvo + w] += ptex_k_accum(k->kv, k->kvo, w);
    k->kvo += w;
    k->vw -= w;
    k->v = 0;
}

static void ptex_k_merge_T(PtexKernel *k, i32 mode) {
    i32 resv = 1 << k->vlog2;
    i32 w = (k->v + k->vw) - resv;
    i32 kpw = k->kvo + k->vw - w;
    if (mode != 1 && w < k->vw)
        k->kv[kpw - 1] += ptex_k_accum(k->kv, kpw, w);
    k->vw -= w;
}

static void ptex_k_split_L(PtexKernel *k, PtexKernel *out) {
    i32 resu = 1 << k->ulog2;
    i32 w = -k->u;
    if (w < k->uw) {
        ptex_k_set(out, k->ulog2, k->vlog2, resu - w, k->v, w, k->vw, k->ku, k->kuo, k->kv, k->kvo, 0);
        k->u = 0;
        k->uw -= w;
        k->kuo += w;
    } else {
        *out = *k;
        out->u += resu;
        k->u = 0;
        k->uw = 0;
    }
}

static void ptex_k_split_R(PtexKernel *k, PtexKernel *out) {
    i32 resu = 1 << k->ulog2;
    i32 w = (k->u + k->uw) - resu;
    if (w < k->uw) {
        ptex_k_set(out, k->ulog2, k->vlog2, 0, k->v, w, k->vw, k->ku, k->kuo + k->uw - w, k->kv, k->kvo, 0);
        k->uw -= w;
    } else {
        *out = *k;
        out->u -= resu;
        k->u = 0;
        k->uw = 0;
    }
}

static void ptex_k_split_B(PtexKernel *k, PtexKernel *out) {
    i32 resv = 1 << k->vlog2;
    i32 w = -k->v;
    if (w < k->vw) {
        ptex_k_set(out, k->ulog2, k->vlog2, k->u, resv - w, k->uw, w, k->ku, k->kuo, k->kv, k->kvo, 0);
        k->v = 0;
        k->vw -= w;
        k->kvo += w;
    } else {
        *out = *k;
        out->v += resv;
        k->v = 0;
        k->vw = 0;
    }
}

static void ptex_k_split_T(PtexKernel *k, PtexKernel *out) {
    i32 resv = 1 << k->vlog2;
    i32 w = (k->v + k->vw) - resv;
    if (w < k->vw) {
        ptex_k_set(out, k->ulog2, k->vlog2, k->u, 0, k->uw, w, k->ku, k->kuo, k->kv, k->kvo + k->vw - w, 0);
        k->vw -= w;
    } else {
        *out = *k;
        out->v -= resv;
        k->v = 0;
        k->vw = 0;
    }
}

static void ptex_reverse_f32(f32 *arr, i32 start, i32 len) {
    for (i32 lo = start, hi = start + len - 1; lo < hi; ++lo, --hi) {
        f32 t = arr[lo];
        arr[lo] = arr[hi];
        arr[hi] = t;
    }
}

static void ptex_k_flip_u(PtexKernel *k) {
    k->u = (1 << k->ulog2) - k->u - k->uw;
    ptex_reverse_f32(k->ku, k->kuo, k->uw);
}

static void ptex_k_flip_v(PtexKernel *k) {
    k->v = (1 << k->vlog2) - k->v - k->vw;
    ptex_reverse_f32(k->kv, k->kvo, k->vw);
}

static void ptex_k_swap_uv(PtexKernel *k) {
    i32 t;
    t = k->ulog2; k->ulog2 = k->vlog2; k->vlog2 = t;
    t = k->u;     k->u     = k->v;     k->v     = t;
    t = k->uw;    k->uw    = k->vw;    k->vw    = t;
    t = k->kuo;   k->kuo   = k->kvo;   k->kvo   = t;
    f32 tmp[10];
    memcpy(tmp, k->ku, sizeof(tmp));
    memcpy(k->ku, k->kv, sizeof(tmp));
    memcpy(k->kv, tmp, sizeof(tmp));
}

static void ptex_k_rotate(PtexKernel *k, i32 rot_in) {
    i32 r = rot_in & 3;
    if (r == 0) return;
    if (r == 1)      { ptex_k_flip_u(k); ptex_k_swap_uv(k); }
    else if (r == 2) { ptex_k_flip_u(k); ptex_k_flip_v(k); }
    else             { ptex_k_flip_v(k); ptex_k_swap_uv(k); }
    k->rot = (k->rot + rot_in) & 3;
}

static void ptex_k_upres_u(PtexKernel *k) {
    if (k->uw > 5) return;
    i32 uw = k->uw;
    for (i32 i = uw - 1; i >= 0; --i) {
        f32 h = k->ku[k->kuo + i] * 0.5f;
        k->ku[k->kuo + i * 2] = h;
        k->ku[k->kuo + i * 2 + 1] = h;
    }
    k->uw = uw * 2;
    k->u *= 2;
    k->ulog2 += 1;
}

static void ptex_k_upres_v(PtexKernel *k) {
    if (k->vw > 5) return;
    i32 vw = k->vw;
    for (i32 i = vw - 1; i >= 0; --i) {
        f32 h = k->kv[k->kvo + i] * 0.5f;
        k->kv[k->kvo + i * 2] = h;
        k->kv[k->kvo + i * 2 + 1] = h;
    }
    k->vw = vw * 2;
    k->v *= 2;
    k->vlog2 += 1;
}

static void ptex_k_downres_u(PtexKernel *k) {
    i32 sd = k->u & 1;
    i32 sp = k->kuo + sd;
    i32 dp = k->kuo + sd;
    i32 uw = k->uw - sd;
    i32 pairs = uw / 2;
    for (i32 i = 0; i < pairs; ++i) {
        k->ku[dp++] = k->ku[sp] + k->ku[sp + 1];
        sp += 2;
    }
    if (uw & 1) k->ku[dp++] = k->ku[sp];
    k->u /= 2;
    k->uw = dp - k->kuo;
    k->ulog2 -= 1;
}

static void ptex_k_downres_v(PtexKernel *k) {
    i32 sd = k->v & 1;
    i32 sp = k->kvo + sd;
    i32 dp = k->kvo + sd;
    i32 vw = k->vw - sd;
    i32 pairs = vw / 2;
    for (i32 i = 0; i < pairs; ++i) {
        k->kv[dp++] = k->kv[sp] + k->kv[sp + 1];
        sp += 2;
    }
    if (vw & 1) k->kv[dp++] = k->kv[sp];
    k->v /= 2;
    k->vw = dp - k->kvo;
    k->vlog2 -= 1;
}

static bool ptex_k_adjust_main_to_sub(PtexKernel *k, i32 eid) {
    if (k->ulog2 == 0) ptex_k_upres_u(k);
    if (k->vlog2 == 0) ptex_k_upres_v(k);
    k->ulog2 -= 1;
    k->vlog2 -= 1;
    i32 resu = 1 << k->ulog2;
    i32 resv = 1 << k->vlog2;
    switch (eid & 3) {
    case 0: {
        bool primary = (k->u < resu);
        k->v -= resv;
        if (!primary) k->u -= resu;
        return primary;
    }
    case 1: {
        bool primary = (k->v < resv);
        if (!primary) k->v -= resv;
        return primary;
    }
    case 2: {
        bool primary = (k->u >= resu);
        if (primary) k->u -= resu;
        return primary;
    }
    default: {
        bool primary = (k->v >= resv);
        k->u -= resu;
        if (primary) k->v -= resv;
        return primary;
    }
    }
}

static void ptex_k_adjust_sub_to_main(PtexKernel *k, i32 eid) {
    i32 resu = 1 << k->ulog2;
    i32 resv = 1 << k->vlog2;
    switch (eid & 3) {
    case 0: k->v += resv; break;
    case 1: break;
    case 2: k->u += resu; break;
    default: k->u += resu; k->v += resv; break;
    }
    k->ulog2 += 1;
    k->vlog2 += 1;
}

static f32 ptex_k_make_sym(PtexKernel *k, f32 init_w) {
    while (k->ulog2 > k->vlog2) ptex_k_downres_u(k);
    while (k->vlog2 > k->ulog2) ptex_k_downres_v(k);
    i32 w = k->uw < k->vw ? k->uw : k->vw;
    k->uw = w;
    k->vw = w;
    f32 nw0 = 0.0f;
    for (i32 i = 0; i < w; ++i) {
        f32 sm = k->ku[k->kuo + i] + k->kv[k->kvo + i];
        k->ku[k->kuo + i] = sm;
        k->kv[k->kvo + i] = sm;
        nw0 += sm;
    }
    f32 nw = nw0 * nw0;
    f32 sc = (nw == 0.0f) ? 1.0f : (init_w / nw);
    if (sc >= 1.0f) return nw;
    if (sc < -1.0f) {
        sc = -1.0f;
        for (i32 j = 0; j < w; ++j) k->ku[k->kuo + j] *= sc;
        return -nw;
    }
    for (i32 j = 0; j < w; ++j) k->ku[k->kuo + j] *= sc;
    return init_w;
}

static void ptex_k_split_and_apply(const PtexFilterCtx *ctx, PtexKernel *k,
                                   i32 faceid, const PtexFaceInfo *f, i32 depth);

static void ptex_k_apply(const PtexFilterCtx *ctx, PtexKernel *k,
                         i32 faceid, const PtexFaceInfo *f) {
    if (k->uw <= 0 || k->vw <= 0) return;
    while (k->ulog2 > (i32)f->ulog2) ptex_k_downres_u(k);
    while (k->vlog2 > (i32)f->vlog2) ptex_k_downres_v(k);

    PtexFaceData const_fd;
    const PtexFaceData *fd = ptex_get_data_res(ctx->ptx, faceid, k->ulog2, k->vlog2, &const_fd);
    if (!fd) return;

    if (fd->is_constant) {
        f32 kw = ptex_k_weight(k);
        for (i32 c = 0; c < ctx->nchan; ++c)
            ctx->result[c] += ptex_raw_chan(fd->data, ctx->dt, ctx->first_chan + c) * kw;
        return;
    }

    bool tanvec = (ctx->efm == 1) && (ctx->nchan >= 2) && (k->rot > 0);
    f32 tan_res[64];
    f32 *dst = ctx->result;
    if (tanvec) {
        memset(tan_res, 0, (usize)ctx->nchan * sizeof(f32));
        dst = tan_res;
    }

    i32 resu = 1 << k->ulog2;
    i32 resv = 1 << k->vlog2;
    i32 tw = fd->is_tiled ? 1 << fd->tile_u : resu;
    i32 th = fd->is_tiled ? 1 << fd->tile_v : resv;
    const usize pxsz = (usize)ctx->pxsz;
    const u8 *flags = fd->is_tiled ? ptex_tile_flags(fd, ctx->pxsz) : nullptr;
    // Sum one tile at a time, including constant tiles as a single weighted
    // pixel. Splitting only after the horizontal pass changes the rounding.
    i32 u1 = i32_max(k->u, 0), u2 = i32_min(k->u + k->uw, resu);
    i32 v1 = i32_max(k->v, 0), v2 = i32_min(k->v + k->vw, resv);
    for (i32 v = v1; v < v2; ) {
        i32 ve = i32_min(v2, (v & -th) + th);
        for (i32 u = u1; u < u2; ) {
            i32 ue = i32_min(u2, (u & -tw) + tw);
            const f32 *ku = k->ku + (k->kuo + u - k->u);
            const f32 *kv = k->kv + (k->kvo + v - k->v);
            const u8 *data = fd->data + (usize)(v * resu + u) * pxsz;
            if (flags && flags[(v >> fd->tile_v) * (resu >> fd->tile_u) + (u >> fd->tile_u)]) {
                f32 kw = ptex_k_accum(ku, 0, ue - u) * ptex_k_accum(kv, 0, ve - v);
                for (i32 c = 0; c < ctx->nchan; ++c)
                    dst[c] += ptex_raw_chan(data, ctx->dt, ctx->first_chan + c) * kw;
            } else {
                for (i32 y = 0; y < ve - v; ++y) {
                    const u8 *row = data + (usize)y * (usize)resu * pxsz;
                    f32 row_acc[4] = {};
                    for (i32 x = 0; x < ue - u; ++x) {
                        const u8 *px = row + (usize)x * pxsz;
                        for (i32 c = 0; c < ctx->nchan; ++c)
                            row_acc[c] += ptex_raw_chan(px, ctx->dt, ctx->first_chan + c) * ku[x];
                    }
                    for (i32 c = 0; c < ctx->nchan; ++c)
                        dst[c] += row_acc[c] * kv[y];
                }
            }
            u = ue;
        }
        v = ve;
    }

    if (tanvec) {
        if (k->rot == 1) {
            ctx->result[0] -= tan_res[1];
            ctx->result[1] += tan_res[0];
        } else if (k->rot == 2) {
            ctx->result[0] -= tan_res[0];
            ctx->result[1] -= tan_res[1];
        } else if (k->rot == 3) {
            ctx->result[0] += tan_res[1];
            ctx->result[1] -= tan_res[0];
        }
        for (i32 c = 2; c < ctx->nchan; ++c)
            ctx->result[c] += tan_res[c];
    }
}

static void ptex_k_apply_to_corner_face(const PtexFilterCtx *ctx, PtexKernel *k,
                                        const PtexFaceInfo *f, i32 eid,
                                        i32 cfid, const PtexFaceInfo *cf, i32 ceid, i32 depth) {
    bool f_sub = (f->flags & 8u) != 0;
    bool c_sub = (cf->flags & 8u) != 0;
    if (f_sub != c_sub) {
        if (c_sub) (void)ptex_k_adjust_main_to_sub(k, eid + 3);
        else ptex_k_adjust_sub_to_main(k, eid + 3);
    }
    ptex_k_rotate(k, eid - ceid + 2);
    if (c_sub) ptex_k_split_and_apply(ctx, k, cfid, cf, depth);
    else ptex_k_apply(ctx, k, cfid, cf);
}

static void ptex_k_apply_to_corner(const PtexFilterCtx *ctx, PtexKernel *k,
                                   i32 faceid, const PtexFaceInfo *f, i32 eid, i32 depth) {
    const CPtexTexture *ptx = ctx->ptx;
    i32 cfid_a[10], ceid_a[10];
    const PtexFaceInfo *cface_a[10];

    i32 afid = faceid, aeid = eid;
    const PtexFaceInfo *af = f;
    bool prev_sub = (af->flags & 8u) != 0;
    i32 num_c = 0;

    for (i32 i = 0; i < 10; ++i) {
        i32 prev_face = afid;
        afid = ptex_fi_adjface(af, aeid);
        aeid = (ptex_fi_adjedge(af, aeid) + 1) & 3;
        if (afid < 0 || afid >= ptx->nfaces || (afid == faceid && aeid == eid)) {
            num_c = i - 2;
            break;
        }
        af = &ptx->faceinfos[afid];
        cfid_a[i] = afid;
        ceid_a[i] = aeid;
        cface_a[i] = af;
        bool cur_sub = (af->flags & 8u) != 0;
        if (prev_sub && !cur_sub && ptex_fi_adjface(af, (aeid + 3) & 3) == prev_face) {
            i32 primary = (i == 1) ? 1 : 0;
            ptex_k_adjust_sub_to_main(k, eid + primary * 2);
            ptex_k_rotate(k, eid - aeid + 3 - primary);
            ptex_k_split_and_apply(ctx, k, afid, af, depth);
            return;
        }
        prev_sub = cur_sub;
    }

    if (num_c == 1) {
        ptex_k_apply_to_corner_face(ctx, k, f, eid, cfid_a[1], cface_a[1], ceid_a[1], depth);
    } else if (num_c > 1) {
        ptex_k_rotate(k, eid + 2);
        f32 init_w = ptex_k_weight(k);
        f32 new_w = ptex_k_make_sym(k, init_w);
        for (i32 i = 1; i <= num_c; ++i) {
            PtexKernel kc = *k;
            ptex_k_apply_to_corner_face(ctx, &kc, f, 2, cfid_a[i], cface_a[i], ceid_a[i], depth);
        }
        *ctx->weight += new_w * (f32)num_c - init_w;
    } else {
        *ctx->weight -= ptex_k_weight(k);
    }
}

static void ptex_k_apply_across_edge(const PtexFilterCtx *ctx, PtexKernel *k,
                                     i32 faceid, const PtexFaceInfo *f, i32 eid, i32 depth) {
    const CPtexTexture *ptx = ctx->ptx;
    i32 afid = ptex_fi_adjface(f, eid);
    i32 aeid = ptex_fi_adjedge(f, eid);
    if (afid < 0 || afid >= ptx->nfaces) return;
    const PtexFaceInfo *af = &ptx->faceinfos[afid];
    i32 rot = eid - aeid + 2;

    bool f_sub = (f->flags & 8u) != 0;
    bool af_sub = (af->flags & 8u) != 0;
    if (f_sub != af_sub) {
        if (af_sub) {
            bool primary = ptex_k_adjust_main_to_sub(k, eid);
            if (!primary) {
                i32 neid = (aeid + 3) & 3;
                afid = ptex_fi_adjface(af, neid);
                aeid = ptex_fi_adjedge(af, neid);
                if (afid < 0 || afid >= ptx->nfaces) return;
                af = &ptx->faceinfos[afid];
                rot += neid - aeid + 2;
            }
        } else {
            i32 primary = (ptex_fi_adjface(af, aeid) == faceid) ? 1 : 0;
            ptex_k_adjust_sub_to_main(k, eid - primary);
        }
    }

    ptex_k_rotate(k, rot);
    if (af_sub) ptex_k_split_and_apply(ctx, k, afid, af, depth);
    else ptex_k_apply(ctx, k, afid, af);
}

static void ptex_k_split_and_apply(const PtexFilterCtx *ctx, PtexKernel *k,
                                   i32 faceid, const PtexFaceInfo *f, i32 depth) {
    i32 resu = 1 << k->ulog2;
    i32 resv = 1 << k->vlog2;
    bool splitR = (k->u + k->uw) > resu;
    bool splitL = k->u < 0;
    bool splitT = (k->v + k->vw) > resv;
    bool splitB = k->v < 0;

    if (depth >= 16) {
        if (splitR) ptex_k_merge_R(k, ctx->umode);
        if (splitL) ptex_k_merge_L(k, ctx->umode);
        if (splitT) ptex_k_merge_T(k, ctx->vmode);
        if (splitB) ptex_k_merge_B(k, ctx->vmode);
        ptex_k_apply(ctx, k, faceid, f);
        return;
    }

    if (splitR || splitL || splitT || splitB) {
        PtexKernel ka, kc;
        i32 nd = depth + 1;
        if (splitR) {
            if (ptex_fi_adjface(f, 1) >= 0) {
                ptex_k_split_R(k, &ka);
                if (splitT) {
                    if (ptex_fi_adjface(f, 2) >= 0) {
                        ptex_k_split_T(&ka, &kc);
                        ptex_k_apply_to_corner(ctx, &kc, faceid, f, 2, nd);
                    } else {
                        ptex_k_merge_T(&ka, ctx->vmode);
                    }
                }
                if (splitB) {
                    if (ptex_fi_adjface(f, 0) >= 0) {
                        ptex_k_split_B(&ka, &kc);
                        ptex_k_apply_to_corner(ctx, &kc, faceid, f, 1, nd);
                    } else {
                        ptex_k_merge_B(&ka, ctx->vmode);
                    }
                }
                ptex_k_apply_across_edge(ctx, &ka, faceid, f, 1, nd);
            } else {
                ptex_k_merge_R(k, ctx->umode);
            }
        }
        if (splitL) {
            if (ptex_fi_adjface(f, 3) >= 0) {
                ptex_k_split_L(k, &ka);
                if (splitT) {
                    if (ptex_fi_adjface(f, 2) >= 0) {
                        ptex_k_split_T(&ka, &kc);
                        ptex_k_apply_to_corner(ctx, &kc, faceid, f, 3, nd);
                    } else {
                        ptex_k_merge_T(&ka, ctx->vmode);
                    }
                }
                if (splitB) {
                    if (ptex_fi_adjface(f, 0) >= 0) {
                        ptex_k_split_B(&ka, &kc);
                        ptex_k_apply_to_corner(ctx, &kc, faceid, f, 0, nd);
                    } else {
                        ptex_k_merge_B(&ka, ctx->vmode);
                    }
                }
                ptex_k_apply_across_edge(ctx, &ka, faceid, f, 3, nd);
            } else {
                ptex_k_merge_L(k, ctx->umode);
            }
        }
        if (splitT) {
            if (ptex_fi_adjface(f, 2) >= 0) {
                ptex_k_split_T(k, &ka);
                ptex_k_apply_across_edge(ctx, &ka, faceid, f, 2, nd);
            } else {
                ptex_k_merge_T(k, ctx->vmode);
            }
        }
        if (splitB) {
            if (ptex_fi_adjface(f, 0) >= 0) {
                ptex_k_split_B(k, &ka);
                ptex_k_apply_across_edge(ctx, &ka, faceid, f, 0, nd);
            } else {
                ptex_k_merge_B(k, ctx->vmode);
            }
        }
    }

    ptex_k_apply(ctx, k, faceid, f);
}

// Triangle meshes use a Gaussian over a barycentric ellipse for every non-point
// Ptex filter, including the B-spline option requested by the renderer.
static constexpr f32 PTEX_TRI_WIDTH_SQ = 3.5f * 3.5f;

typedef struct {
    f32 u, v;
    f32 lo[3], hi[3]; // barycentric bounds (u, v, 1-u-v)
    f32 a, b, c;      // a*u^2 + b*u*v + c*v^2 = a*c - b^2/4
    i32 log2;
} PtexTriangle;

static PtexTriangle ptex_triangle_kernel(f32 u, f32 v, f32 ux, f32 vx, f32 uy, f32 vy, i32 log2) {
    // A non-finite differential carries no footprint information. Bound very
    // large finite derivatives before squaring the covariance determinant.
    if (!c_isfinitef(ux) || !c_isfinitef(vx) || !c_isfinitef(uy) || !c_isfinitef(vy))
        ux = vx = uy = vy = 0.0f;
    ux = f32_clamp(ux, -1e8f, 1e8f);
    vx = f32_clamp(vx, -1e8f, 1e8f);
    uy = f32_clamp(uy, -1e8f, 1e8f);
    vy = f32_clamp(vy, -1e8f, 1e8f);

    const f32 sqrt3 = 1.7320508075688772f;
    f32 a = (vx * vx + vy * vy) * 0.25f;
    f32 b = (ux * vx + uy * vy) * -0.5f;
    f32 c = (ux * ux + uy * uy) * 0.25f;
    // Work in Cartesian coordinates to limit the axis ratio to 15:1
    // and the minor diameter to at least one texel before selecting a MIP.
    f32 ac = 0.75f * a, bc = 0.5f * sqrt3 * (b - a), cc = 0.25f * a - 0.5f * b + c;
    f32 x = c_sqrtf((ac - cc) * (ac - cc) + bc * bc);
    f32 half_texel = 0.5f / (f32)(1 << log2);
    const f32 ecc_ratio = (15.0f * 15.0f + 1.0f) / (15.0f * 15.0f - 1.0f);
    f32 blur = f32_max(0.5f * (ecc_ratio * x - (ac + cc)), half_texel * half_texel);
    ac += blur;
    cc += blur;
    f32 minor = c_sqrtf(2.0f * (ac * cc - 0.25f * bc * bc) / (ac + cc + x));
    i32 level = i32_max(0, ptex_calc_res_from_width(2.0f * minor));

    // Restore the equilateral coordinates and truncate the Gaussian at 3.5 sigma.
    a = (4.0f / 3.0f) * ac;
    b = (2.0f / sqrt3) * bc + a;
    c = -0.25f * a + 0.5f * b + cc;
    a *= PTEX_TRI_WIDTH_SQ;
    b *= PTEX_TRI_WIDTH_SQ;
    c *= PTEX_TRI_WIDTH_SQ;
    f32 w = 1.0f - u - v;
    f32 du = f32_min(c_sqrtf(c), 1.0f);
    f32 dv = f32_min(c_sqrtf(a), 1.0f);
    f32 dw = f32_min(c_sqrtf(a - b + c), 1.0f);
    return (PtexTriangle){u, v, {u - du, v - dv, w - dw}, {u + du, v + dv, w + dw}, a, b, c, level};
}

// Translate and rotate the portion outside edge e into its neighboring face.
// Edge 0 is opposite v, edge 1 opposite w and edge 2 opposite u.
static PtexTriangle ptex_triangle_across(PtexTriangle *k, i32 e, i32 other_edge) {
    i32 axis = (e + 1) % 3;
    i32 rot = (other_edge + 3 - e) % 3;
    PtexTriangle next = *k;
    f32 center[3] = {k->u, k->v, 1.0f - k->u - k->v};
    for (i32 i = 0; i < 3; ++i) {
        i32 j = (i + rot) % 3;
        f32 base = (i == axis) ? 0.0f : 1.0f;
        next.lo[j] = (i == axis) ? 0.0f : base - k->hi[i];
        next.hi[j] = base - k->lo[i];
        if (j == 0) next.u = base - center[i];
        if (j == 1) next.v = base - center[i];
    }
    k->lo[axis] = 0.0f;
    if (rot == 1) {
        next.a = k->c;
        next.b = 2.0f * k->c - k->b;
        next.c = k->a + k->c - k->b;
    } else if (rot == 2) {
        next.a = k->a + k->c - k->b;
        next.b = 2.0f * k->a - k->b;
        next.c = k->a;
    }
    return next;
}

// The lower half of the packed square stores the upright triangles. The
// inverted triangles occupy the upper half after reflection about u+v=1.
static void ptex_triangle_accumulate(const PtexFilterCtx *ctx, const PtexFaceData *fd,
                                     PtexTriangle k, bool inverted) {
    i32 n = 1 << k.log2;
    f32 scale = (f32)n;
    f32 area = 1.0f / (scale * scale);
    f32 inv = 1.0f / (scale * scale * (k.a * k.c - 0.25f * k.b * k.b));
    f32 a = (inverted ? k.c : k.a) * inv;
    f32 b = k.b * inv;
    f32 c = (inverted ? k.a : k.c) * inv;
    // Texel centers have barycentric coordinates (i+1/3, j+1/3, k+1/3).
    const f32 third = 1.0f / 3.0f;
    f32 u = (inverted ? 1.0f - k.v : k.u) * scale - third;
    f32 v = (inverted ? 1.0f - k.u : k.v) * scale - third;
    i32 lo[3], hi[3];
    for (i32 i = 0; i < 3; ++i) {
        i32 j = i == 2 ? 2 : 1 - i;
        f32 offset = i == 2 ? 0.0f : 1.0f;
        f32 lower = inverted ? offset - k.hi[j] : k.lo[i];
        f32 upper = inverted ? offset - k.lo[j] : k.hi[i];
        lo[i] = (i32)c_ceilf(lower * scale - third);
        hi[i] = (i32)c_ceilf(upper * scale - third);
        if (lo[i] >= hi[i]) return;
    }

    // The decoder flattens tiles in memory. Keep the original summation
    // order, including a single multiplication per constant tile.
    bool tiled = !fd->is_constant && fd->is_tiled;
    i32 tw = tiled ? 1 << fd->tile_u : n;
    i32 th = tiled ? 1 << fd->tile_v : n;
    const u8 *tile_flags = tiled ? ptex_tile_flags(fd, ctx->pxsz) : nullptr;
    for (i32 ty = (lo[1] / th) * th; ty < hi[1]; ty += th) {
        for (i32 tx = (lo[0] / tw) * tw; tx < hi[0]; tx += tw) {
            f32 weight = 0.0f;
            bool constant = fd->is_constant || (tiled && tile_flags[(ty / th) * (n / tw) + tx / tw]);
            i32 yend = i32_min(hi[1], ty + th);
            for (i32 y = i32_max(lo[1], ty); y < yend; ++y) {
                i32 begin = i32_max(i32_max(lo[0], tx), n - y - hi[2]);
                i32 end = i32_min(i32_min(hi[0], tx + tw), n - y - lo[2]);
                f32 du = (f32)(begin - tx) - (u - (f32)tx);
                f32 dv = (f32)(y - ty) - (v - (f32)ty);
                // Finite differences of the quadratic along the scanline.
                f32 dq = a * (2.0f * du + 1.0f) + b * dv;
                f32 q = a * du * du + (b * du + c * dv) * dv;
                for (i32 x = begin; x < end; ++x) {
                    if (q < 1.0f) {
                        f32 w = c_expf((-0.5f * PTEX_TRI_WIDTH_SQ) * q) * area;
                        weight += w;
                        if (!constant) {
                            const u8 *p = fd->data + (usize)(y * n + x) * (usize)ctx->pxsz;
                            for (i32 ch = 0; ch < ctx->nchan; ++ch)
                                ctx->result[ch] += ptex_raw_chan(p, ctx->dt, ch) * w;
                        }
                    }
                    q += dq;
                    dq += 2.0f * a;
                }
            }
            if (constant) {
                const u8 *p = fd->data + (usize)(ty * n + tx) * (usize)ctx->pxsz;
                for (i32 ch = 0; ch < ctx->nchan; ++ch)
                    ctx->result[ch] += ptex_raw_chan(p, ctx->dt, ch) * weight;
            }
            *ctx->weight += weight;
        }
    }
}

static void ptex_triangle_apply(const PtexFilterCtx *ctx, PtexTriangle k, i32 face_id, i32 depth) {
    const CPtexTexture *ptx = ctx->ptx;
    const PtexFaceInfo *fi = &ptx->faceinfos[face_id];
    if (fi->ulog2 != fi->vlog2 || fi->ulog2 > 12) return;

    // Split u, v and w in this order. Clamp each side as it is consumed,
    // so two edges meeting at a vertex never count the same region twice.
    // Extents are capped at one face in each direction. Limit recursion
    // defensively for inconsistent adjacency records.
    for (i32 axis = 0; axis < 3; ++axis) {
        i32 e = (axis + 2) % 3;
        i32 neighbor = ptex_fi_adjface(fi, e);
        i32 other = ptex_fi_adjedge(fi, e);
        if (k.lo[axis] < 0.0f && neighbor >= 0 && neighbor < ptx->nfaces &&
            other < 3 && depth < 8) {
            PtexTriangle next = ptex_triangle_across(&k, e, other);
            ptex_triangle_apply(ctx, next, neighbor, depth + 1);
        }
    }
    k.log2 = i32_min(k.log2, fi->ulog2);
    for (i32 i = 0; i < 3; ++i)
        k.lo[i] = f32_max(k.lo[i], 0.0f);
    for (i32 i = 0; i < 3; ++i) {
        k.hi[i] = f32_min(k.hi[i], 1.0f - (k.lo[(i + 1) % 3] + k.lo[(i + 2) % 3]));
        if (k.hi[i] <= k.lo[i]) return;
    }
    PtexFaceData fallback;
    const PtexFaceData *fd = ptex_get_data_res(ptx, face_id, k.log2, k.log2, &fallback);
    if (!fd) return;
    ptex_triangle_accumulate(ctx, fd, k, false);
    ptex_triangle_accumulate(ctx, fd, k, true);
}

static bool ptex_eval_triangle(const CPtexTexture *ptx, i32 face_id, f32 u, f32 v,
                               f32 ux, f32 vx, f32 uy, f32 vy, i32 nchan, f32 *out) {
    const PtexFaceInfo *fi = &ptx->faceinfos[face_id];
    // The decoder admits at most 2^24 texels per face. Triangles are square-packed.
    if (fi->ulog2 != fi->vlog2 || fi->ulog2 > 12) return false;
    PtexTriangle k = ptex_triangle_kernel(f32_clamp(u, 0.0f, 1.0f), f32_clamp(v, 0.0f, 1.0f),
                                          ux, vx, uy, vy, fi->ulog2);
    f32 weight = 0.0f;
    f32 sum[4] = {};
    PtexFilterCtx ctx = {
        .ptx = ptx, .result = sum, .weight = &weight, .nchan = nchan,
        .dt = ptx->datatype, .pxsz = ptx->pixelsize,
    };
    ptex_triangle_apply(&ctx, k, face_id, 0);
    // Invalid UV pairs outside the triangle can miss every texel.
    if (!(weight > 0.0f)) return false;
    f32 scale = 1.0f / (weight * ptex_one(ptx->datatype));
    for (i32 i = 0; i < nchan; ++i) out[i] = sum[i] * scale;
    return true;
}

static bool ptex_eval_bspline(const CPtexTexture *ptx, i32 face_id, f32 u_in, f32 v_in,
                              f32 du1, f32 dv1, f32 du2, f32 dv2, i32 n_chans, f32 *out) {
    if (!c_isfinitef(u_in) || !c_isfinitef(v_in) || face_id < 0 || face_id >= ptx->nfaces)
        return false;
    const PtexFaceInfo *fi = &ptx->faceinfos[face_id];
    if ((fi->flags & 4u) != 0) { // nbConstant
        const u8 *px = ptx->constdata + (usize)face_id * (usize)ptx->pixelsize;
        ptex_convert_pixel(px, ptx->datatype, ptx->nchannels, 0, n_chans, out);
        return true;
    }
    if (ptx->meshtype == 0)
        return ptex_eval_triangle(ptx, face_id, u_in, v_in, du1, dv1, du2, dv2, n_chans, out);

    i32 ub = ptx->ubordermode;
    i32 vb = ptx->vbordermode;
    f32 u = (ub == 0) ? f32_clamp(u_in, 0.0f, 1.0f) : ((ub == 2) ? (u_in - c_floorf(u_in)) : u_in);
    f32 v = (vb == 0) ? f32_clamp(v_in, 0.0f, 1.0f) : ((vb == 2) ? (v_in - c_floorf(v_in)) : v_in);
    if ((ub == 1 && (u <= -1.0f || u >= 2.0f)) || (vb == 1 && (v <= -1.0f || v >= 2.0f))) {
        for (i32 c = 0; c < n_chans; ++c) out[c] = 0.0f;
        return true;
    }

    bool dnan = c_isnanf(du1) || c_isnanf(dv1) || c_isnanf(du2) || c_isnanf(dv2);
    f32 uw = dnan ? 0.0f : (c_fabsf(du1) + c_fabsf(du2));
    f32 vw = dnan ? 0.0f : (c_fabsf(dv1) + c_fabsf(dv2));

    PtexKernel k = {};
    if ((fi->flags & 8u) != 0) { // subface
        ptex_build_kernel_axis(u * 0.5f, uw * 0.5f, (i32)fi->ulog2 + 1, &k.ulog2, &k.u, &k.uw, k.ku);
        ptex_build_kernel_axis(v * 0.5f, vw * 0.5f, (i32)fi->vlog2 + 1, &k.vlog2, &k.v, &k.vw, k.kv);
        if (k.ulog2 == 0) ptex_k_upres_u(&k);
        if (k.vlog2 == 0) ptex_k_upres_v(&k);
        k.ulog2 -= 1;
        k.vlog2 -= 1;
    } else {
        ptex_build_kernel_axis(u, uw, (i32)fi->ulog2, &k.ulog2, &k.u, &k.uw, k.ku);
        ptex_build_kernel_axis(v, vw, (i32)fi->vlog2, &k.vlog2, &k.v, &k.vw, k.kv);
    }

    ptex_k_strip_zeros(&k);
    f32 weight = ptex_k_weight(&k);
    f32 res_buf[64] = {};
    PtexFilterCtx ctx = {
        .ptx        = ptx,
        .result     = res_buf,
        .weight     = &weight,
        .first_chan = 0,
        .nchan      = n_chans,
        .dt         = ptx->datatype,
        .umode      = ub,
        .vmode      = vb,
        .efm        = ptx->edgefiltermode,
        .pxsz       = ptx->pixelsize,
    };
    ptex_k_split_and_apply(&ctx, &k, face_id, fi, 0);

    // Normalize integer channels once, after combining all faces.
    f32 scale = (weight != 0.0f) ? (1.0f / (weight * ptex_one(ptx->datatype))) : 0.0f;
    for (i32 c = 0; c < n_chans; ++c)
        out[c] = res_buf[c] * scale;
    return true;
}

void c_ptex_eval(const CPtexTexture *ptx, i32 face_id, f32 u, f32 v,
                 f32 dudx, f32 dvdx, f32 dudy, f32 dvdy, f32 out_rgba[4]) {
    if (!out_rgba)
        return;
    out_rgba[0] = 0.0f; out_rgba[1] = 0.0f; out_rgba[2] = 0.0f; out_rgba[3] = 1.0f;
    if (!ptx || face_id < 0 || face_id >= ptx->nfaces)
        return;

    i32 nc = i32_min(ptx->nchannels, 4);
    f32 res[4] = {};
    if (!ptex_eval_bspline(ptx, face_id, u, v, dudx, dvdx, dudy, dvdy, nc, res)) {
        out_rgba[0] = out_rgba[1] = out_rgba[2] = out_rgba[3] = 0.0f;
        return;
    }

    if (ptx->nchannels == 1) {
        out_rgba[0] = out_rgba[1] = out_rgba[2] = res[0];
        out_rgba[3] = 1.0f;
    } else if (ptx->nchannels == 2) {
        if (ptx->alphachan == 1) {
            out_rgba[0] = out_rgba[1] = out_rgba[2] = res[0];
            out_rgba[3] = res[1];
        } else {
            out_rgba[0] = res[0];
            out_rgba[1] = res[1];
            out_rgba[2] = 0.0f;
            out_rgba[3] = 1.0f;
        }
    } else if (ptx->nchannels == 3) {
        out_rgba[0] = res[0];
        out_rgba[1] = res[1];
        out_rgba[2] = res[2];
        out_rgba[3] = 1.0f;
    } else {
        out_rgba[0] = res[0];
        out_rgba[1] = res[1];
        out_rgba[2] = res[2];
        out_rgba[3] = res[3];
    }
}
