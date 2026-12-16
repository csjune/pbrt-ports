// c/src/codec/img_ptex.c — Zero-libc Disney Ptex v1 reader & adjacency/footprint filter.
// Supports Quad & Triangle meshes, UInt8/UInt16/Half/Float texels, Constant/Zipped/DiffZipped/Tiled
// faces, EditData face edits, border modes (Clamp/Black/Periodic), cross-edge adjacent face lookups
// & exact corner valence handling, and thread-safe lazy face decoding.

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"

// ============================================================================
// On-Disk Ptex Structures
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

typedef struct {
    u8          *data;
    i32          data_bytes;
    u8           ulog2;
    u8           vlog2;
    u8           is_constant;
    _Atomic u8   state;
} PtexFaceData;

struct CPtexTexture {
    u8            *file_buf;
    usize          file_len;
    i32            meshtype;       // 0=Tri, 1=Quad
    i32            datatype;       // 0=U8, 1=U16, 2=Half, 3=Float
    i32            alphachan;
    i32            nchannels;
    i32            nlevels;
    i32            nfaces;
    i32            pixelsize;
    i32            ubordermode;    // 0=Clamp, 1=Black, 2=Periodic
    i32            vbordermode;
    i32            edgefiltermode;
    PtexFaceInfo  *faceinfos;      // [nfaces]
    u8            *constdata;      // [nfaces * pixelsize]
    PtexLevelInfo *levelinfos;     // [nlevels]
    u64           *level_offsets;  // [nlevels]
    u32           *l0_fdh;         // [nfaces]
    u64           *l0_offsets;     // [nfaces]
    PtexFaceData  *l0_faces;       // [nfaces]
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

PBRT_INLINE f32 ptex_load_chan(const u8 *px, i32 dt, i32 ch) {
    constexpr f32 INV255   = 1.0f / 255.0f;
    constexpr f32 INV65535 = 1.0f / 65535.0f;
    if (dt == 0) return (f32)px[ch] * INV255;
    if (dt == 1) return (f32)ptex_rd16(px + (usize)ch * 2) * INV65535;
    if (dt == 2) return half_to_f32(ptex_rd16(px + (usize)ch * 2));
    return ptex_rdf32(px + (usize)ch * 4);
}

static void ptex_convert_pixel(const u8 *px, i32 dt, i32 total_ch, i32 first_ch, i32 n_out, f32 *out) {
    for (i32 i = 0; i < n_out; ++i)
        out[i] = 0.0f;
    if (first_ch < 0 || first_ch >= total_ch)
        return;
    i32 cnt = i32_min(n_out, total_ch - first_ch);
    for (i32 i = 0; i < cnt; ++i)
        out[i] = ptex_load_chan(px, dt, first_ch + i);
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

// ============================================================================
// Thread-Safe Lazy Level-0 Face Loader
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
        entry->data_bytes  = (i32)pxsz;
        entry->ulog2       = 0;
        entry->vlog2       = 0;
        entry->is_constant = 1;
        atomic_store_explicit(&entry->state, PTEX_FACE_READY_BORROWED, memory_order_release);
        return entry;
    }

    if (fi->ulog2 > 20 || fi->vlog2 > 20 || (u32)fi->ulog2 + (u32)fi->vlog2 > 24u)
        goto fail;

    i32 uw = 1 << fi->ulog2;
    i32 vw = 1 << fi->vlog2;
    usize stride = (usize)uw * pxsz;
    usize tot_bytes = stride * (usize)vw;
    if (tot_bytes > (256ull * 1024ull * 1024ull))
        goto fail;

    u32 fdh = ptx->l0_fdh[face_id];
    u64 foff = ptx->l0_offsets[face_id];
    u32 enc = fdh >> 30;

    if (enc == 0) { // Constant encoding in level 0
        u64 bsz = (u64)(fdh & 0x3FFFFFFFu);
        if (foff > ptx->file_len || bsz < pxsz || bsz > ptx->file_len - foff)
            goto fail;
        u8 *cbuf = (u8 *)sys_alloc(pxsz);
        if (!cbuf) goto fail;
        memcpy(cbuf, ptx->file_buf + foff, pxsz);
        entry->data        = cbuf;
        entry->data_bytes  = (i32)pxsz;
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
        if (tul > fi->ulog2 || tvl > fi->vlog2)
            goto fail;
        u64 hdr_end = foff + 6;
        if ((u64)ths > ptx->file_len - hdr_end)
            goto fail;

        i32 ntu = 1 << (fi->ulog2 - tul);
        i32 ntv = 1 << (fi->vlog2 - tvl);
        i32 ntiles = ntu * ntv;
        i32 tw = 1 << tul;
        i32 th = 1 << tvl;
        usize tfdh_bytes = (usize)ntiles * 4;
        u32 *tfdh = (u32 *)sys_alloc(tfdh_bytes);
        u8  *tbuf = (u8 *)sys_alloc_zero(tot_bytes);
        if (!tfdh || !tbuf) {
            sys_free(tfdh); sys_free(tbuf);
            goto fail;
        }
        isize td = c_zlib_decompress_into(ptx->file_buf + hdr_end, ths, (u8 *)tfdh, tfdh_bytes);
        if (td != (isize)tfdh_bytes) {
            sys_free(tfdh); sys_free(tbuf);
            goto fail;
        }
        u64 toff = hdr_end + ths;
        for (i32 ti = 0; ti < ntiles; ++ti) {
            u32 tfv = tfdh[ti];
            u64 tbsz = (u64)(tfv & 0x3FFFFFFFu);
            i32 tv_i = ti / ntu;
            i32 tu_i = ti % ntu;
            u8 *tdst = tbuf + (usize)(tv_i * th) * stride + (usize)(tu_i * tw) * pxsz;
            if (!ptex_decode_block_into(ptx, toff, tfv, tw, th, tdst, stride)) {
                sys_free(tfdh); sys_free(tbuf);
                goto fail;
            }
            toff += tbsz;
        }
        sys_free(tfdh);
        entry->data        = tbuf;
        entry->data_bytes  = (i32)tot_bytes;
        entry->ulog2       = fi->ulog2;
        entry->vlog2       = fi->vlog2;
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
    entry->data_bytes  = (i32)tot_bytes;
    entry->ulog2       = fi->ulog2;
    entry->vlog2       = fi->vlog2;
    entry->is_constant = 0;
    atomic_store_explicit(&entry->state, PTEX_FACE_READY_OWNED, memory_order_release);
    return entry;

fail:
    atomic_store_explicit(&entry->state, PTEX_FACE_ERROR, memory_order_release);
    return nullptr;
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

    return ptx;

fail:
    c_ptex_close(ptx);
    return nullptr;
}

void c_ptex_close(CPtexTexture *ptx) {
    if (!ptx)
        return;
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
// Pixel Lookup, Adjacency Rotation, Corner Valence, Bilinear & Filtered Eval
// ============================================================================

static bool ptex_face_res(const CPtexTexture *ptx, i32 face_id, i32 *out_u, i32 *out_v) {
    if (!ptx || face_id < 0 || face_id >= ptx->nfaces)
        return false;
    u8 ul = ptx->faceinfos[face_id].ulog2;
    u8 vl = ptx->faceinfos[face_id].vlog2;
    if (ul > 20 || vl > 20)
        return false;
    *out_u = 1 << ul;
    *out_v = 1 << vl;
    return true;
}

static bool ptex_get_const(const CPtexTexture *ptx, i32 face_id, i32 n_chans, f32 *out) {
    if (!ptx || face_id < 0 || face_id >= ptx->nfaces)
        return false;
    const u8 *px = ptx->constdata + (usize)face_id * (usize)ptx->pixelsize;
    ptex_convert_pixel(px, ptx->datatype, ptx->nchannels, 0, n_chans, out);
    return true;
}

static bool ptex_get_pixel(const CPtexTexture *ptx, i32 face_id, i32 u, i32 v, i32 n_chans, f32 *out) {
    const PtexFaceData *fd = ptex_load_face(ptx, face_id);
    if (!fd)
        return false;
    if (fd->is_constant) {
        ptex_convert_pixel(fd->data, ptx->datatype, ptx->nchannels, 0, n_chans, out);
        return true;
    }
    i32 resu = 1 << fd->ulog2;
    i32 resv = 1 << fd->vlog2;
    i32 uc = i32_clamp(u, 0, resu - 1);
    i32 vc = i32_clamp(v, 0, resv - 1);
    const u8 *px = fd->data + ((usize)vc * (usize)resu + (usize)uc) * (usize)ptx->pixelsize;
    ptex_convert_pixel(px, ptx->datatype, ptx->nchannels, 0, n_chans, out);
    return true;
}

static void ptex_get_adj(const CPtexTexture *ptx, i32 face_id, i32 eid, i32 *out_af, i32 *out_ae) {
    const PtexFaceInfo *fi = &ptx->faceinfos[face_id];
    *out_af = fi->adjface[eid & 3];
    *out_ae = (i32)((fi->adjedges >> ((eid & 3) * 2)) & 3u);
}

static bool ptex_fetch_rotated_tap(const CPtexTexture *ptx, i32 afid, i32 wx, i32 wy,
                                   i32 resu, i32 resv, i32 rot_in, i32 n_chans, f32 *out) {
    i32 af_ru, af_rv;
    if (!ptex_face_res(ptx, afid, &af_ru, &af_rv))
        return false;
    if ((ptx->faceinfos[afid].flags & 1u) != 0)
        return ptex_get_const(ptx, afid, n_chans, out);

    i32 rot = rot_in & 3;
    i32 fx = (resu - 1) - wx;
    i32 fy = (resv - 1) - wy;
    i32 rx, ry, src_ru, src_rv;
    if (rot == 0)      { rx = wx; ry = wy; src_ru = resu; src_rv = resv; }
    else if (rot == 1) { rx = wy; ry = fx; src_ru = resv; src_rv = resu; }
    else if (rot == 2) { rx = fx; ry = fy; src_ru = resu; src_rv = resv; }
    else               { rx = fy; ry = wx; src_ru = resv; src_rv = resu; }

    bool hi_u = (af_ru > src_ru);
    bool hi_v = (af_rv > src_rv);
    if (!hi_u && !hi_v) {
        i32 tx = (i32)(((i64)rx * (i64)af_ru) / (i64)src_ru);
        i32 ty = (i32)(((i64)ry * (i64)af_rv) / (i64)src_rv);
        return ptex_get_pixel(ptx, afid, tx, ty, n_chans, out);
    }

    i32 du = hi_u ? (af_ru / src_ru) : 1;
    i32 dv = hi_v ? (af_rv / src_rv) : 1;
    i32 tx0 = hi_u ? (i32)((i64)rx * du) : (i32)(((i64)rx * af_ru) / src_ru);
    i32 ty0 = hi_v ? (i32)((i64)ry * dv) : (i32)(((i64)ry * af_rv) / src_rv);
    i32 step_u = du > 16 ? (du >> 4) : 1;
    i32 su_cnt = du > 16 ? 16 : du;
    i32 step_v = dv > 16 ? (dv >> 4) : 1;
    i32 sv_cnt = dv > 16 ? 16 : dv;

    f32 acc[4] = {}, tmp[4] = {};
    for (i32 sy = 0; sy < sv_cnt; ++sy) {
        for (i32 sx = 0; sx < su_cnt; ++sx) {
            if (!ptex_get_pixel(ptx, afid, tx0 + sx * step_u, ty0 + sy * step_v, n_chans, tmp))
                return false;
            for (i32 c = 0; c < n_chans; ++c)
                acc[c] += tmp[c];
        }
    }
    f32 inv = 1.0f / (f32)(su_cnt * sv_cnt);
    for (i32 c = 0; c < n_chans; ++c)
        out[c] = acc[c] * inv;
    return true;
}

// Returns tap weight multiplier (0=excluded, 1=normal, >=2=sum of valence-5+ corner taps in out[]).
static i32 ptex_fetch_quad_tap(const CPtexTexture *ptx, i32 face_id, i32 resu, i32 resv,
                               i32 ix, i32 iy, i32 n_chans, f32 *out) {
    bool x_lo = ix < 0, x_hi = ix >= resu;
    bool y_lo = iy < 0, y_hi = iy >= resv;
    bool x_oob = x_lo || x_hi;
    bool y_oob = y_lo || y_hi;
    if (!x_oob && !y_oob)
        return ptex_get_pixel(ptx, face_id, ix, iy, n_chans, out) ? 1 : 0;

    i32 ub = ptx->ubordermode;
    i32 vb = ptx->vbordermode;

    if (ix >= -1 && ix <= resu && iy >= -1 && iy <= resv) {
        if (x_oob && y_oob) {
            i32 u_eid = x_hi ? 1 : 3;
            i32 v_eid = y_hi ? 2 : 0;
            i32 afu, aeu, afv, aev;
            ptex_get_adj(ptx, face_id, u_eid, &afu, &aeu);
            ptex_get_adj(ptx, face_id, v_eid, &afv, &aev);
            if (afu >= 0 && afv >= 0) {
                // Walk corner ring to determine valence
                i32 c_eid = x_hi ? (y_hi ? 2 : 1) : (y_hi ? 3 : 0);
                i32 c_wx = x_lo ? (resu - 1) : 0;
                i32 c_wy = y_lo ? (resv - 1) : 0;
                i32 cfaces[10], cedges[10];
                i32 cur_f = face_id, cur_e = c_eid;
                i32 num_c = 0;
                for (i32 wi = 0; wi < 10; ++wi) {
                    i32 nxt_f, nxt_ae;
                    ptex_get_adj(ptx, cur_f, cur_e, &nxt_f, &nxt_ae);
                    i32 nxt_e = (nxt_ae + 1) & 3;
                    if (nxt_f < 0 || nxt_f >= ptx->nfaces || (nxt_f == face_id && nxt_e == c_eid)) {
                        num_c = wi - 2;
                        break;
                    }
                    cfaces[wi] = nxt_f;
                    cedges[wi] = nxt_e;
                    cur_f = nxt_f;
                    cur_e = nxt_e;
                }
                if (num_c == 1) { // Valence 4 regular corner
                    i32 crot = c_eid - cedges[1] + 2;
                    return ptex_fetch_rotated_tap(ptx, cfaces[1], c_wx, c_wy, resu, resv, crot, n_chans, out) ? 1 : 0;
                }
                if (num_c > 1) { // Valence 5+ corner: sum corner taps, return count
                    f32 acc[4] = {}, tmp[4] = {};
                    i32 cnt = 0;
                    for (i32 vk = 1; vk <= num_c; ++vk) {
                        i32 vrot = c_eid - cedges[vk] + 2;
                        if (ptex_fetch_rotated_tap(ptx, cfaces[vk], c_wx, c_wy, resu, resv, vrot, n_chans, tmp)) {
                            for (i32 c = 0; c < n_chans; ++c) acc[c] += tmp[c];
                            ++cnt;
                        }
                    }
                    if (cnt > 0) {
                        for (i32 c = 0; c < n_chans; ++c) out[c] = acc[c];
                        return cnt;
                    }
                }
                return 0; // Valence 2/3 excluded
            }
            if (afu >= 0) {
                if (vb == 1) { for (i32 c = 0; c < n_chans; ++c) out[c] = 0.0f; return 1; }
                i32 wx = x_lo ? (resu - 1) : 0;
                i32 wy = y_lo ? 0 : (resv - 1);
                if (ptex_fetch_rotated_tap(ptx, afu, wx, wy, resu, resv, u_eid - aeu + 2, n_chans, out))
                    return 1;
            } else if (afv >= 0) {
                if (ub == 1) { for (i32 c = 0; c < n_chans; ++c) out[c] = 0.0f; return 1; }
                i32 wx = x_lo ? 0 : (resu - 1);
                i32 wy = y_lo ? (resv - 1) : 0;
                if (ptex_fetch_rotated_tap(ptx, afv, wx, wy, resu, resv, v_eid - aev + 2, n_chans, out))
                    return 1;
            }
        } else {
            i32 eid = x_lo ? 3 : (x_hi ? 1 : (y_lo ? 0 : 2));
            i32 afid, aeid;
            ptex_get_adj(ptx, face_id, eid, &afid, &aeid);
            if (afid >= 0) {
                i32 wx = x_lo ? (ix + resu) : (x_hi ? (ix - resu) : ix);
                i32 wy = y_lo ? (iy + resv) : (y_hi ? (iy - resv) : iy);
                if (ptex_fetch_rotated_tap(ptx, afid, wx, wy, resu, resv, eid - aeid + 2, n_chans, out))
                    return 1;
            }
        }
    }

    // Border fallback
    if ((x_oob && ub == 1) || (y_oob && vb == 1)) {
        for (i32 c = 0; c < n_chans; ++c)
            out[c] = 0.0f;
        return 1;
    }
    i32 fx = i32_clamp(ix, 0, resu - 1);
    i32 fy = i32_clamp(iy, 0, resv - 1);
    return ptex_get_pixel(ptx, face_id, fx, fy, n_chans, out) ? 1 : 0;
}

static bool ptex_eval_point(const CPtexTexture *ptx, i32 face_id, f32 u, f32 v, i32 n_chans, f32 *out) {
    if (!c_isfinitef(u) || !c_isfinitef(v))
        return false;
    i32 resu, resv;
    if (!ptex_face_res(ptx, face_id, &resu, &resv))
        return false;
    f32 ut = u * (f32)resu;
    f32 vt = v * (f32)resv;
    i32 ui = (i32)f32_clamp(c_floorf(ut), 0.0f, (f32)(resu - 1));
    i32 vi = (i32)f32_clamp(c_floorf(vt), 0.0f, (f32)(resv - 1));
    if (ptx->meshtype == 0) { // Triangle
        f32 uf = ut - (f32)ui;
        f32 vf = vt - (f32)vi;
        if (uf + vf > 1.0f) {
            i32 fu = (resu - 1) - vi;
            i32 fv = (resu - 1) - ui;
            return ptex_get_pixel(ptx, face_id, fu, fv, n_chans, out);
        }
    }
    return ptex_get_pixel(ptx, face_id, ui, vi, n_chans, out);
}

static bool ptex_eval_bilinear(const CPtexTexture *ptx, i32 face_id, f32 u_in, f32 v_in, i32 n_chans, f32 *out) {
    if (!c_isfinitef(u_in) || !c_isfinitef(v_in))
        return false;
    i32 resu, resv;
    if (!ptex_face_res(ptx, face_id, &resu, &resv))
        return false;

    i32 ub = ptx->ubordermode;
    i32 vb = ptx->vbordermode;
    f32 u = (ub == 0) ? f32_clamp(u_in, 0.0f, 1.0f) : ((ub == 2) ? (u_in - c_floorf(u_in)) : u_in);
    f32 v = (vb == 0) ? f32_clamp(v_in, 0.0f, 1.0f) : ((vb == 2) ? (v_in - c_floorf(v_in)) : v_in);

    if ((ub == 1 && (u <= -1.0f || u >= 2.0f)) || (vb == 1 && (v <= -1.0f || v >= 2.0f))) {
        for (i32 c = 0; c < n_chans; ++c) out[c] = 0.0f;
        return true;
    }

    if ((ptx->faceinfos[face_id].flags & 4u) != 0 && ub != 1 && vb != 1)
        return ptex_get_const(ptx, face_id, n_chans, out);

    if (ptx->meshtype == 0)
        return ptex_eval_point(ptx, face_id, u, v, n_chans, out);

    f32 fu = c_fmaf(u, (f32)resu, -0.5f);
    f32 fv = c_fmaf(v, (f32)resv, -0.5f);
    f32 fu_fl = c_floorf(fu);
    f32 fv_fl = c_floorf(fv);
    if (fu_fl < -1073741824.0f || fu_fl > 1073741824.0f ||
        fv_fl < -1073741824.0f || fv_fl > 1073741824.0f)
        return false;

    i32 iu0 = (i32)fu_fl, iv0 = (i32)fv_fl;
    i32 iu1 = iu0 + 1,    iv1 = iv0 + 1;
    f32 du = fu - fu_fl,  dv = fv - fv_fl;
    f32 omdu = 1.0f - du, omdv = 1.0f - dv;
    f32 w00 = omdu * omdv, w10 = du * omdv, w01 = omdu * dv, w11 = du * dv;

    // Fast path: interior taps strictly inside [0, resu) x [0, resv)
    if (PBRT_LIKELY(iu0 >= 0 && iu1 < resu && iv0 >= 0 && iv1 < resv)) {
        const PtexFaceData *fd = ptex_load_face(ptx, face_id);
        if (!fd) return false;
        if (fd->is_constant) {
            ptex_convert_pixel(fd->data, ptx->datatype, ptx->nchannels, 0, n_chans, out);
            return true;
        }
        usize pxsz = (usize)ptx->pixelsize;
        usize row_b = (usize)resu * pxsz;
        const u8 *p00 = fd->data + (usize)iv0 * row_b + (usize)iu0 * pxsz;
        const u8 *p10 = p00 + pxsz;
        const u8 *p01 = p00 + row_b;
        const u8 *p11 = p01 + pxsz;
        i32 cnt = i32_min(n_chans, ptx->nchannels);
        for (i32 c = 0; c < cnt; ++c) {
            f32 v00 = ptex_load_chan(p00, ptx->datatype, c);
            f32 v10 = ptex_load_chan(p10, ptx->datatype, c);
            f32 v01 = ptex_load_chan(p01, ptx->datatype, c);
            f32 v11 = ptex_load_chan(p11, ptx->datatype, c);
            out[c] = w00 * v00 + w10 * v10 + w01 * v01 + w11 * v11;
        }
        for (i32 c = cnt; c < n_chans; ++c)
            out[c] = 0.0f;
        return true;
    }

    // Border / cross-edge / corner taps
    f32 t00[4] = {}, t10[4] = {}, t01[4] = {}, t11[4] = {};
    i32 ok00 = ptex_fetch_quad_tap(ptx, face_id, resu, resv, iu0, iv0, n_chans, t00);
    i32 ok10 = ptex_fetch_quad_tap(ptx, face_id, resu, resv, iu1, iv0, n_chans, t10);
    i32 ok01 = ptex_fetch_quad_tap(ptx, face_id, resu, resv, iu0, iv1, n_chans, t01);
    i32 ok11 = ptex_fetch_quad_tap(ptx, face_id, resu, resv, iu1, iv1, n_chans, t11);

    f32 fw00 = ok00 ? w00 : 0.0f;
    f32 fw10 = ok10 ? w10 : 0.0f;
    f32 fw01 = ok01 ? w01 : 0.0f;
    f32 fw11 = ok11 ? w11 : 0.0f;
    f32 wsum = w00 * (f32)ok00 + w10 * (f32)ok10 + w01 * (f32)ok01 + w11 * (f32)ok11;
    if (!(wsum > 0.0f))
        return false;
    f32 inv_w = 1.0f / wsum;
    for (i32 c = 0; c < n_chans; ++c)
        out[c] = (fw00 * t00[c] + fw10 * t10[c] + fw01 * t01[c] + fw11 * t11[c]) * inv_w;
    return true;
}

void c_ptex_eval(const CPtexTexture *ptx, i32 face_id, f32 u, f32 v,
                 f32 dudx, f32 dvdx, f32 dudy, f32 dvdy, f32 out_rgba[4]) {
    if (!out_rgba)
        return;
    out_rgba[0] = 0.0f; out_rgba[1] = 0.0f; out_rgba[2] = 0.0f; out_rgba[3] = 1.0f;
    if (!ptx || face_id < 0 || face_id >= ptx->nfaces)
        return;

    i32 resu, resv;
    if (!ptex_face_res(ptx, face_id, &resu, &resv))
        return;

    i32 nc = i32_min(ptx->nchannels, 4);
    f32 res[4] = {};
    bool ok = false;

    if (c_isnanf(dudx) || c_isnanf(dvdx) || c_isnanf(dudy) || c_isnanf(dvdy)) {
        ok = ptex_eval_bilinear(ptx, face_id, u, v, nc, res);
    } else {
        f32 uw = c_fabsf(dudx) + c_fabsf(dudy);
        f32 vw = c_fabsf(dvdx) + c_fabsf(dvdy);
        if (uw >= 1.0f && vw >= 1.0f) {
            ok = ptex_get_const(ptx, face_id, nc, res);
        } else if (uw * (f32)resu <= 1.0f && vw * (f32)resv <= 1.0f) {
            ok = ptex_eval_bilinear(ptx, face_id, u, v, nc, res);
        } else {
            // 4x4 stratified box integration over [u - 0.5*uw, u + 0.5*uw] x [v - 0.5*vw, v + 0.5*vw]
            f32 acc[4] = {}, tap[4] = {};
            f32 u0 = u - 0.5f * uw;
            f32 v0 = v - 0.5f * vw;
            f32 du = uw * 0.25f;
            f32 dv = vw * 0.25f;
            i32 cnt = 0;
            for (i32 sy = 0; sy < 4; ++sy) {
                f32 sv = v0 + ((f32)sy + 0.5f) * dv;
                for (i32 sx = 0; sx < 4; ++sx) {
                    f32 su = u0 + ((f32)sx + 0.5f) * du;
                    if (ptex_eval_bilinear(ptx, face_id, su, sv, nc, tap)) {
                        for (i32 c = 0; c < nc; ++c) acc[c] += tap[c];
                        ++cnt;
                    }
                }
            }
            if (cnt > 0) {
                f32 inv = 1.0f / (f32)cnt;
                for (i32 c = 0; c < nc; ++c) res[c] = acc[c] * inv;
                ok = true;
            }
        }
    }

    if (!ok) {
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
