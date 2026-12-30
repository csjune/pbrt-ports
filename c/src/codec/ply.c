// c/src/codec/ply.c — Zero-libc PLY TriQuadMesh reader/writer, triangulation, normals & parallel Displace.
// Supports ASCII, fast Binary Little-Endian, Binary Big-Endian, transparent .ply.gz,
// exact #556 tri/quad face_indices splitting, BLP quad order [0,1,3,2], and v4o-style parallel BFS Displace.

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"
#include "sys/types.h"

// ============================================================================
// Dynamic Array Helpers & Memory Management
// ============================================================================

typedef struct {
    i32  *data;
    usize len;
    usize cap;
} I32Vec;

static bool i32vec_reserve(I32Vec *v, usize need) {
    if (need <= v->cap)
        return true;
    usize ncap = v->cap ? v->cap * 2 : 64;
    while (ncap < need)
        ncap *= 2;
    i32 *p = (i32 *)sys_realloc(v->data, ncap * sizeof(i32));
    if (!p)
        return false;
    v->data = p;
    v->cap  = ncap;
    return true;
}

PBRT_INLINE bool i32vec_push(I32Vec *v, i32 x) {
    if (PBRT_UNLIKELY(v->len == v->cap)) {
        if (!i32vec_reserve(v, v->len + 1))
            return false;
    }
    v->data[v->len++] = x;
    return true;
}

PBRT_INLINE bool i32vec_push3(I32Vec *v, i32 a, i32 b, i32 c) {
    if (PBRT_UNLIKELY(v->len + 3 > v->cap)) {
        if (!i32vec_reserve(v, v->len + 3))
            return false;
    }
    v->data[v->len + 0] = a;
    v->data[v->len + 1] = b;
    v->data[v->len + 2] = c;
    v->len += 3;
    return true;
}

PBRT_INLINE bool i32vec_push4(I32Vec *v, i32 a, i32 b, i32 c, i32 d) {
    if (PBRT_UNLIKELY(v->len + 4 > v->cap)) {
        if (!i32vec_reserve(v, v->len + 4))
            return false;
    }
    v->data[v->len + 0] = a;
    v->data[v->len + 1] = b;
    v->data[v->len + 2] = c;
    v->data[v->len + 3] = d;
    v->len += 4;
    return true;
}

void c_triquad_free(CTriQuadMesh *m) {
    if (!m)
        return;
    sys_free(m->p);
    sys_free(m->n);
    sys_free(m->uv);
    sys_free(m->tri_indices);
    sys_free(m->quad_indices);
    sys_free(m->tri_face_indices);
    sys_free(m->quad_face_indices);
    memset(m, 0, sizeof(*m));
}

// ============================================================================
// PLY Header Parsing Types & Utilities
// ============================================================================

typedef enum : i32 {
    PLY_FMT_INVALID = -1,
    PLY_FMT_ASCII   = 0,
    PLY_FMT_BIN_LE  = 1,
    PLY_FMT_BIN_BE  = 2,
} PlyFormat;

typedef enum : i32 {
    PLY_T_INVALID = -1,
    PLY_T_I8      = 0,
    PLY_T_U8      = 1,
    PLY_T_I16     = 2,
    PLY_T_U16     = 3,
    PLY_T_I32     = 4,
    PLY_T_U32     = 5,
    PLY_T_F32     = 6,
    PLY_T_F64     = 7,
} PlyScalarType;

typedef enum : i32 {
    VROLE_NONE = 0,
    VROLE_X    = 1,
    VROLE_Y    = 2,
    VROLE_Z    = 3,
    VROLE_NX   = 4,
    VROLE_NY   = 5,
    VROLE_NZ   = 6,
    VROLE_U    = 7,
    VROLE_V    = 8,
    VROLE_S    = 9,
    VROLE_T    = 10,
    VROLE_TU   = 11,
    VROLE_TV   = 12,
    VROLE_TS   = 13,
    VROLE_TT   = 14,
    FROLE_VIDX = 20,
    FROLE_FIDX = 21,
} PlyPropRole;

typedef struct {
    bool          is_list;
    PlyScalarType cnt_type;
    PlyScalarType val_type;
    i32           role;
} PlyProp;

typedef struct {
    i32   kind; // 0=other, 1=vertex, 2=face
    usize count;
    i32   prop_start;
    i32   n_props;
} PlyElem;

static PlyScalarType ply_parse_type(const char *s) {
    if (c_streq(s, "char") || c_streq(s, "int8"))       return PLY_T_I8;
    if (c_streq(s, "uchar") || c_streq(s, "uint8"))     return PLY_T_U8;
    if (c_streq(s, "short") || c_streq(s, "int16"))     return PLY_T_I16;
    if (c_streq(s, "ushort") || c_streq(s, "uint16"))   return PLY_T_U16;
    if (c_streq(s, "int") || c_streq(s, "int32"))       return PLY_T_I32;
    if (c_streq(s, "uint") || c_streq(s, "uint32"))     return PLY_T_U32;
    if (c_streq(s, "float") || c_streq(s, "float32"))   return PLY_T_F32;
    if (c_streq(s, "double") || c_streq(s, "float64"))  return PLY_T_F64;
    return PLY_T_INVALID;
}

static usize ply_type_size(PlyScalarType t) {
    switch (t) {
        case PLY_T_I8:
        case PLY_T_U8:  return 1;
        case PLY_T_I16:
        case PLY_T_U16: return 2;
        case PLY_T_I32:
        case PLY_T_U32:
        case PLY_T_F32: return 4;
        case PLY_T_F64: return 8;
        default:        return 0;
    }
}

static i32 ply_vert_role(const char *s) {
    if (c_streq(s, "x"))         return VROLE_X;
    if (c_streq(s, "y"))         return VROLE_Y;
    if (c_streq(s, "z"))         return VROLE_Z;
    if (c_streq(s, "nx"))        return VROLE_NX;
    if (c_streq(s, "ny"))        return VROLE_NY;
    if (c_streq(s, "nz"))        return VROLE_NZ;
    if (c_streq(s, "u"))         return VROLE_U;
    if (c_streq(s, "v"))         return VROLE_V;
    if (c_streq(s, "s"))         return VROLE_S;
    if (c_streq(s, "t"))         return VROLE_T;
    if (c_streq(s, "texture_u")) return VROLE_TU;
    if (c_streq(s, "texture_v")) return VROLE_TV;
    if (c_streq(s, "texture_s")) return VROLE_TS;
    if (c_streq(s, "texture_t")) return VROLE_TT;
    return VROLE_NONE;
}

// Read next header line token (does not cross '\n'). Returns length (0 if EOL/EOF).
static usize ply_hdr_tok(const u8 *buf, usize len, usize *pos_p, char dst[64]) {
    usize p = *pos_p;
    while (p < len && (buf[p] == ' ' || buf[p] == '\t' || buf[p] == '\r'))
        ++p;
    if (p >= len || buf[p] == '\n') {
        *pos_p = p;
        dst[0] = '\0';
        return 0;
    }
    usize k = 0;
    while (p < len && buf[p] != ' ' && buf[p] != '\t' && buf[p] != '\r' && buf[p] != '\n') {
        if (k < 63)
            dst[k++] = (char)buf[p];
        ++p;
    }
    dst[k] = '\0';
    *pos_p = p;
    return k;
}

static void ply_skip_line(const u8 *buf, usize len, usize *pos_p) {
    usize p = *pos_p;
    while (p < len && buf[p] != '\n')
        ++p;
    if (p < len && buf[p] == '\n')
        ++p;
    *pos_p = p;
}

// Bounds-safe ASCII token extraction into stack buffer (safe on non-NUL mmap buffers)
static bool ply_ascii_tok(const u8 *buf, usize len, usize *pos_p, char dst[128]) {
    usize p = *pos_p;
    while (p < len && (buf[p] == ' ' || buf[p] == '\t' || buf[p] == '\n' || buf[p] == '\r'))
        ++p;
    if (p >= len) {
        *pos_p = p;
        return false;
    }
    usize k = 0;
    while (p < len && buf[p] != ' ' && buf[p] != '\t' && buf[p] != '\n' && buf[p] != '\r') {
        if (k < 127)
            dst[k++] = (char)buf[p];
        ++p;
    }
    dst[k] = '\0';
    *pos_p = p;
    return k > 0;
}

static bool ply_read_scalar_f64(const u8 *buf, usize len, usize *pos_p,
                                PlyFormat fmt, PlyScalarType tid, f64 *out_val) {
    if (fmt == PLY_FMT_ASCII) {
        char tok[128];
        if (!ply_ascii_tok(buf, len, pos_p, tok))
            return false;
        const char *end = nullptr;
        f64 v = c_strtod(tok, &end);
        if (!end || *end != '\0')
            return false;
        // Match binary float properties even when the render uses doubles.
        // Leave values outside the declared range to the existing conversion.
        if (tid == PLY_T_F32 && c_fabs(v) <= 0x1.fffffep127)
            v = (f32)v;
        *out_val = v;
        return true;
    }
    usize p   = *pos_p;
    usize rem = len - p;
    bool  be  = (fmt == PLY_FMT_BIN_BE);
    switch (tid) {
        case PLY_T_I8: {
            if (rem < 1) return false;
            *out_val = (f64)(i8)buf[p];
            *pos_p   = p + 1;
            return true;
        }
        case PLY_T_U8: {
            if (rem < 1) return false;
            *out_val = (f64)buf[p];
            *pos_p   = p + 1;
            return true;
        }
        case PLY_T_I16: {
            if (rem < 2) return false;
            u16 raw;
            memcpy(&raw, buf + p, 2);
            if (be) raw = __builtin_bswap16(raw);
            *out_val = (f64)(i16)raw;
            *pos_p   = p + 2;
            return true;
        }
        case PLY_T_U16: {
            if (rem < 2) return false;
            u16 raw;
            memcpy(&raw, buf + p, 2);
            if (be) raw = __builtin_bswap16(raw);
            *out_val = (f64)raw;
            *pos_p   = p + 2;
            return true;
        }
        case PLY_T_I32: {
            if (rem < 4) return false;
            u32 raw;
            memcpy(&raw, buf + p, 4);
            if (be) raw = __builtin_bswap32(raw);
            *out_val = (f64)(i32)raw;
            *pos_p   = p + 4;
            return true;
        }
        case PLY_T_U32: {
            if (rem < 4) return false;
            u32 raw;
            memcpy(&raw, buf + p, 4);
            if (be) raw = __builtin_bswap32(raw);
            *out_val = (f64)raw;
            *pos_p   = p + 4;
            return true;
        }
        case PLY_T_F32: {
            if (rem < 4) return false;
            u32 raw;
            memcpy(&raw, buf + p, 4);
            if (be) raw = __builtin_bswap32(raw);
            *out_val = (f64)u32_to_f32(raw);
            *pos_p   = p + 4;
            return true;
        }
        case PLY_T_F64: {
            if (rem < 8) return false;
            u64 raw;
            memcpy(&raw, buf + p, 8);
            if (be) raw = __builtin_bswap64(raw);
            *out_val = u64_to_f64(raw);
            *pos_p   = p + 8;
            return true;
        }
        default:
            return false;
    }
}

static bool ply_read_scalar_i64(const u8 *buf, usize len, usize *pos_p,
                                PlyFormat fmt, PlyScalarType tid, i64 *out_val) {
    if (fmt == PLY_FMT_ASCII) {
        char tok[128];
        if (!ply_ascii_tok(buf, len, pos_p, tok))
            return false;
        const char *end = nullptr;
        if (tid == PLY_T_F32 || tid == PLY_T_F64) {
            f64 d = c_strtod(tok, &end);
            if (!end || *end != '\0' || !c_isfinite(d) || d < -2147483648.0 || d > 2147483647.0)
                return false;
            *out_val = (i64)d;
            return true;
        }
        i64 v = c_strtoll(tok, &end, 10);
        if (!end || *end != '\0')
            return false;
        *out_val = v;
        return true;
    }
    usize p   = *pos_p;
    usize rem = len - p;
    bool  be  = (fmt == PLY_FMT_BIN_BE);
    switch (tid) {
        case PLY_T_I8: {
            if (rem < 1) return false;
            *out_val = (i64)(i8)buf[p];
            *pos_p   = p + 1;
            return true;
        }
        case PLY_T_U8: {
            if (rem < 1) return false;
            *out_val = (i64)buf[p];
            *pos_p   = p + 1;
            return true;
        }
        case PLY_T_I16: {
            if (rem < 2) return false;
            u16 raw;
            memcpy(&raw, buf + p, 2);
            if (be) raw = __builtin_bswap16(raw);
            *out_val = (i64)(i16)raw;
            *pos_p   = p + 2;
            return true;
        }
        case PLY_T_U16: {
            if (rem < 2) return false;
            u16 raw;
            memcpy(&raw, buf + p, 2);
            if (be) raw = __builtin_bswap16(raw);
            *out_val = (i64)raw;
            *pos_p   = p + 2;
            return true;
        }
        case PLY_T_I32: {
            if (rem < 4) return false;
            u32 raw;
            memcpy(&raw, buf + p, 4);
            if (be) raw = __builtin_bswap32(raw);
            *out_val = (i64)(i32)raw;
            *pos_p   = p + 4;
            return true;
        }
        case PLY_T_U32: {
            if (rem < 4) return false;
            u32 raw;
            memcpy(&raw, buf + p, 4);
            if (be) raw = __builtin_bswap32(raw);
            *out_val = (i64)raw;
            *pos_p   = p + 4;
            return true;
        }
        case PLY_T_F32: {
            if (rem < 4) return false;
            u32 raw;
            memcpy(&raw, buf + p, 4);
            if (be) raw = __builtin_bswap32(raw);
            f64 d = (f64)u32_to_f32(raw);
            if (!c_isfinite(d) || d < -2147483648.0 || d > 2147483647.0)
                return false;
            *out_val = (i64)d;
            *pos_p   = p + 4;
            return true;
        }
        case PLY_T_F64: {
            if (rem < 8) return false;
            u64 raw;
            memcpy(&raw, buf + p, 8);
            if (be) raw = __builtin_bswap64(raw);
            f64 d = u64_to_f64(raw);
            if (!c_isfinite(d) || d < -2147483648.0 || d > 2147483647.0)
                return false;
            *out_val = (i64)d;
            *pos_p   = p + 8;
            return true;
        }
        default:
            return false;
    }
}

// ============================================================================
// Fast Binary Little-Endian Parallel Unpack Workers (matching v4o TryReadPLYBinaryLE)
// ============================================================================

typedef struct {
    const u8 *vp;
    usize     stride;
    Float    *p_out;
    Float    *n_out;
    Float    *uv_out;
    i32       off_x, off_y, off_z;
    i32       off_nx, off_ny, off_nz;
    i32       off_u, off_v;
    bool      has_n, has_uv;
} PlyUnpackVertCtx;

PBRT_INLINE Float ply_load_f32_as_float(const u8 *p) {
    f32 v;
    memcpy(&v, p, 4);
    return (Float)v;
}

static void ply_unpack_verts_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    const PlyUnpackVertCtx *c = (const PlyUnpackVertCtx *)raw;
    for (i64 i = s; i < e; ++i) {
        const u8 *rec = c->vp + (usize)i * c->stride;
        c->p_out[(usize)i * 3 + 0] = ply_load_f32_as_float(rec + c->off_x);
        c->p_out[(usize)i * 3 + 1] = ply_load_f32_as_float(rec + c->off_y);
        c->p_out[(usize)i * 3 + 2] = ply_load_f32_as_float(rec + c->off_z);
        if (c->has_n) {
            c->n_out[(usize)i * 3 + 0] = ply_load_f32_as_float(rec + c->off_nx);
            c->n_out[(usize)i * 3 + 1] = ply_load_f32_as_float(rec + c->off_ny);
            c->n_out[(usize)i * 3 + 2] = ply_load_f32_as_float(rec + c->off_nz);
        }
        if (c->has_uv) {
            c->uv_out[(usize)i * 2 + 0] = ply_load_f32_as_float(rec + c->off_u);
            c->uv_out[(usize)i * 2 + 1] = ply_load_f32_as_float(rec + c->off_v);
        }
    }
}

typedef struct {
    const u8    *fp;
    i32         *tri_out;
    _Atomic bool all_tri;
} PlyUnpackTri13Ctx;

static void ply_unpack_tri13_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    PlyUnpackTri13Ctx *c = (PlyUnpackTri13Ctx *)raw;
    for (i64 i = s; i < e; ++i) {
        const u8 *rec = c->fp + (usize)i * 13;
        if (PBRT_UNLIKELY(rec[0] != 3)) {
            atomic_store_explicit(&c->all_tri, false, memory_order_relaxed);
            return;
        }
        memcpy(c->tri_out + (usize)i * 3, rec + 1, 12);
    }
}

typedef struct {
    const i32   *indices;
    i32          n_verts;
    _Atomic bool bad;
} PlyValidateIdxCtx;

static void ply_validate_idx_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    PlyValidateIdxCtx *c = (PlyValidateIdxCtx *)raw;
    const i32 nv = c->n_verts;
    for (i64 i = s; i < e; ++i) {
        i32 idx = c->indices[i];
        if (PBRT_UNLIKELY(idx < 0 || idx >= nv)) {
            atomic_store_explicit(&c->bad, true, memory_order_relaxed);
            return;
        }
    }
}

static bool ply_validate_indices(const i32 *indices, usize count, i32 n_verts) {
    if (!indices || count == 0)
        return true;
    if (count >= 65536 && sys_parallel_nthreads() > 1) {
        PlyValidateIdxCtx ctx = {indices, n_verts, false};
        sys_parallel_for(0, (i64)count, 16384, ply_validate_idx_worker, &ctx);
        if (!atomic_load_explicit(&ctx.bad, memory_order_relaxed))
            return true;
    }
    for (usize i = 0; i < count; ++i) {
        if (indices[i] < 0 || indices[i] >= n_verts) {
            c_eprintf("ply: vertex index %d out of bounds [0..%d)\n", indices[i], n_verts);
            return false;
        }
    }
    return true;
}

// ============================================================================
// Unified PLY Reader (ASCII + Fast Binary-LE + Binary-BE + Gzip + #556)
// ============================================================================

static bool ply_parse_mem(const u8 *buf, usize len, const char *path_label, CTriQuadMesh *out) {
    memset(out, 0, sizeof(*out));
    if (!buf || len < 4)
        return false;

    usize pos = 0;
    char tok[64];
    if (ply_hdr_tok(buf, len, &pos, tok) == 0 || !c_streq(tok, "ply"))
        return false;
    ply_skip_line(buf, len, &pos);

    PlyFormat fmt        = PLY_FMT_INVALID;
    bool      saw_end    = false;
    PlyElem  *elems      = (PlyElem *)sys_alloc_zero(16 * sizeof(PlyElem));
    PlyProp  *props      = (PlyProp *)sys_alloc_zero(64 * sizeof(PlyProp));
    i32       n_elems    = 0, cap_elems = 16;
    i32       n_props    = 0, cap_props = 64;
    i32       v_el       = -1;
    i32       f_el       = -1;

    if (!elems || !props) {
        sys_free(elems);
        sys_free(props);
        return false;
    }

    for (i32 line_no = 0; line_no < 4096 && pos < len; ++line_no) {
        if (ply_hdr_tok(buf, len, &pos, tok) == 0) {
            ply_skip_line(buf, len, &pos);
            continue;
        }
        if (c_streq(tok, "comment") || c_streq(tok, "obj_info")) {
            ply_skip_line(buf, len, &pos);
            continue;
        }
        if (c_streq(tok, "end_header")) {
            ply_skip_line(buf, len, &pos);
            saw_end = true;
            break;
        }
        if (c_streq(tok, "format")) {
            char t1[64];
            if (ply_hdr_tok(buf, len, &pos, t1) == 0) goto hdr_fail;
            if (c_streq(t1, "ascii"))                     fmt = PLY_FMT_ASCII;
            else if (c_streq(t1, "binary_little_endian")) fmt = PLY_FMT_BIN_LE;
            else if (c_streq(t1, "binary_big_endian"))    fmt = PLY_FMT_BIN_BE;
            else goto hdr_fail;
            ply_skip_line(buf, len, &pos);
            continue;
        }
        if (c_streq(tok, "element")) {
            char name[64], cnt_s[64];
            if (ply_hdr_tok(buf, len, &pos, name) == 0 ||
                ply_hdr_tok(buf, len, &pos, cnt_s) == 0)
                goto hdr_fail;
            const char *ep = nullptr;
            i64 cnt = c_strtoll(cnt_s, &ep, 10);
            if (!ep || *ep != '\0' || cnt < 0)
                goto hdr_fail;
            if (n_elems >= cap_elems) {
                cap_elems *= 2;
                PlyElem *ne = (PlyElem *)sys_realloc(elems, (usize)cap_elems * sizeof(PlyElem));
                if (!ne) goto hdr_fail;
                elems = ne;
            }
            i32 kind = 0;
            if (c_streq(name, "vertex") && v_el < 0) {
                kind = 1;
                v_el = n_elems;
            } else if (c_streq(name, "face") && f_el < 0) {
                kind = 2;
                f_el = n_elems;
            }
            elems[n_elems++] = (PlyElem){kind, (usize)cnt, n_props, 0};
            ply_skip_line(buf, len, &pos);
            continue;
        }
        if (c_streq(tok, "property")) {
            if (n_elems <= 0)
                goto hdr_fail;
            char t1[64], t2[64], t3[64], t4[64];
            if (ply_hdr_tok(buf, len, &pos, t1) == 0) goto hdr_fail;
            PlyProp pr = {false, PLY_T_INVALID, PLY_T_INVALID, VROLE_NONE};
            i32 cur_kind = elems[n_elems - 1].kind;
            if (c_streq(t1, "list")) {
                if (ply_hdr_tok(buf, len, &pos, t2) == 0 ||
                    ply_hdr_tok(buf, len, &pos, t3) == 0 ||
                    ply_hdr_tok(buf, len, &pos, t4) == 0)
                    goto hdr_fail;
                pr.is_list  = true;
                pr.cnt_type = ply_parse_type(t2);
                pr.val_type = ply_parse_type(t3);
                if (pr.cnt_type == PLY_T_INVALID || pr.val_type == PLY_T_INVALID)
                    goto hdr_fail;
                if (cur_kind == 2 && (c_streq(t4, "vertex_indices") || c_streq(t4, "vertex_index")))
                    pr.role = FROLE_VIDX;
            } else {
                if (ply_hdr_tok(buf, len, &pos, t2) == 0)
                    goto hdr_fail;
                pr.is_list  = false;
                pr.val_type = ply_parse_type(t1);
                if (pr.val_type == PLY_T_INVALID)
                    goto hdr_fail;
                if (cur_kind == 1)
                    pr.role = ply_vert_role(t2);
                else if (cur_kind == 2 && c_streq(t2, "face_indices"))
                    pr.role = FROLE_FIDX;
            }
            if (n_props >= cap_props) {
                cap_props *= 2;
                PlyProp *np = (PlyProp *)sys_realloc(props, (usize)cap_props * sizeof(PlyProp));
                if (!np) goto hdr_fail;
                props = np;
            }
            props[n_props++] = pr;
            elems[n_elems - 1].n_props++;
            ply_skip_line(buf, len, &pos);
            continue;
        }
        goto hdr_fail;
    }

    if (!saw_end || fmt == PLY_FMT_INVALID || v_el < 0 || f_el < 0)
        goto hdr_fail;

    usize v_cnt = elems[v_el].count;
    usize f_cnt = elems[f_el].count;
    if (v_cnt == 0 || v_cnt > (usize)INT32_MAX / 3 || f_cnt > (usize)INT32_MAX / 4)
        goto hdr_fail;

    // Inspect vertex properties (exact pbrt-v4 UV priority: u/v > s/t > texture_u/v > texture_s/t)
    bool has_x = false, has_y = false, has_z = false;
    bool has_nx = false, has_ny = false, has_nz = false;
    bool uv_pair[4][2] = {{false, false}, {false, false}, {false, false}, {false, false}};
    i32  v_ps = elems[v_el].prop_start;
    i32  v_np = elems[v_el].n_props;
    for (i32 i = 0; i < v_np; ++i) {
        PlyProp *pr = &props[v_ps + i];
        if (pr->is_list) continue;
        switch (pr->role) {
            case VROLE_X:  has_x = true; break;
            case VROLE_Y:  has_y = true; break;
            case VROLE_Z:  has_z = true; break;
            case VROLE_NX: has_nx = true; break;
            case VROLE_NY: has_ny = true; break;
            case VROLE_NZ: has_nz = true; break;
            case VROLE_U:  uv_pair[0][0] = true; break;
            case VROLE_V:  uv_pair[0][1] = true; break;
            case VROLE_S:  uv_pair[1][0] = true; break;
            case VROLE_T:  uv_pair[1][1] = true; break;
            case VROLE_TU: uv_pair[2][0] = true; break;
            case VROLE_TV: uv_pair[2][1] = true; break;
            case VROLE_TS: uv_pair[3][0] = true; break;
            case VROLE_TT: uv_pair[3][1] = true; break;
            default: break;
        }
    }
    if (!has_x || !has_y || !has_z)
        goto hdr_fail;

    bool has_n  = has_nx && has_ny && has_nz;
    i32  u_role = 0, v_role = 0;
    for (i32 k = 0; k < 4; ++k) {
        if (uv_pair[k][0] && uv_pair[k][1]) {
            u_role = VROLE_U + k * 2;
            v_role = u_role + 1;
            break;
        }
    }
    bool has_uv = (u_role != 0);

    // Normalize vertex roles to 1..3 (xyz), 4..6 (nx/ny/nz), 7..8 (u/v)
    for (i32 i = 0; i < v_np; ++i) {
        PlyProp *pr = &props[v_ps + i];
        if (pr->is_list) { pr->role = VROLE_NONE; continue; }
        i32 r = pr->role;
        if (r >= VROLE_X && r <= VROLE_Z)
            continue;
        if (r >= VROLE_NX && r <= VROLE_NZ)
            pr->role = has_n ? r : VROLE_NONE;
        else if (has_uv && r == u_role)
            pr->role = VROLE_U;
        else if (has_uv && r == v_role)
            pr->role = VROLE_V;
        else
            pr->role = VROLE_NONE;
    }

    // Check face properties
    bool has_vidx = false;
    bool has_fidx = false;
    i32  f_ps = elems[f_el].prop_start;
    i32  f_np = elems[f_el].n_props;
    for (i32 i = 0; i < f_np; ++i) {
        if (props[f_ps + i].role == FROLE_VIDX) has_vidx = true;
        if (props[f_ps + i].role == FROLE_FIDX) has_fidx = true;
    }
    if (!has_vidx)
        goto hdr_fail;

    // Allocate vertex buffers
    out->p = (Float *)sys_alloc(v_cnt * 3 * sizeof(Float));
    if (!out->p) goto hdr_fail;
    if (has_n) {
        out->n = (Float *)sys_alloc(v_cnt * 3 * sizeof(Float));
        if (!out->n) goto read_fail;
    }
    if (has_uv) {
        out->uv = (Float *)sys_alloc(v_cnt * 2 * sizeof(Float));
        if (!out->uv) goto read_fail;
    }
    out->n_verts = (i32)v_cnt;

    // ------------------------------------------------------------------------
    // Fast Binary Little-Endian Path (v4o TryReadPLYBinaryLE equivalent)
    // ------------------------------------------------------------------------
    bool try_fast_le = (fmt == PLY_FMT_BIN_LE && n_elems == 2 && v_el == 0 && f_el == 1);
    usize v_stride = 0;
    i32 off_x = -1, off_y = -1, off_z = -1;
    i32 off_nx = -1, off_ny = -1, off_nz = -1;
    i32 off_u = -1, off_v = -1;
    if (try_fast_le) {
        for (i32 i = 0; i < v_np; ++i) {
            PlyProp *pr = &props[v_ps + i];
            if (pr->is_list) { try_fast_le = false; break; }
            usize sz = ply_type_size(pr->val_type);
            if (pr->role != VROLE_NONE && pr->val_type != PLY_T_F32) {
                try_fast_le = false;
                break;
            }
            i32 off = (i32)v_stride;
            switch (pr->role) {
                case VROLE_X:  off_x  = off; break;
                case VROLE_Y:  off_y  = off; break;
                case VROLE_Z:  off_z  = off; break;
                case VROLE_NX: off_nx = off; break;
                case VROLE_NY: off_ny = off; break;
                case VROLE_NZ: off_nz = off; break;
                case VROLE_U:  off_u  = off; break;
                case VROLE_V:  off_v  = off; break;
                default: break;
            }
            v_stride += sz;
        }
    }
    bool fast_fidx_after = false;
    PlyScalarType fast_cnt_t = PLY_T_INVALID;
    if (try_fast_le) {
        if (f_np == 1 && props[f_ps].role == FROLE_VIDX) {
            PlyProp *vp = &props[f_ps];
            if ((vp->cnt_type == PLY_T_I8 || vp->cnt_type == PLY_T_U8 ||
                 vp->cnt_type == PLY_T_I16 || vp->cnt_type == PLY_T_U16 ||
                 vp->cnt_type == PLY_T_I32 || vp->cnt_type == PLY_T_U32) &&
                (vp->val_type == PLY_T_I32 || vp->val_type == PLY_T_U32)) {
                fast_cnt_t = vp->cnt_type;
            } else {
                try_fast_le = false;
            }
        } else if (f_np == 2 && props[f_ps].role == FROLE_VIDX && props[f_ps + 1].role == FROLE_FIDX) {
            PlyProp *vp = &props[f_ps];
            PlyProp *fp = &props[f_ps + 1];
            if ((vp->cnt_type == PLY_T_I8 || vp->cnt_type == PLY_T_U8 ||
                 vp->cnt_type == PLY_T_I16 || vp->cnt_type == PLY_T_U16 ||
                 vp->cnt_type == PLY_T_I32 || vp->cnt_type == PLY_T_U32) &&
                (vp->val_type == PLY_T_I32 || vp->val_type == PLY_T_U32) &&
                (fp->val_type == PLY_T_I32 || fp->val_type == PLY_T_U32)) {
                fast_cnt_t      = vp->cnt_type;
                fast_fidx_after = true;
            } else {
                try_fast_le = false;
            }
        } else {
            try_fast_le = false;
        }
    }

    if (try_fast_le) {
        usize payload_bytes = len - pos;
        if (v_stride == 0 || v_cnt > payload_bytes / v_stride)
            goto read_fail;
        usize v_bytes = v_cnt * v_stride;
        const u8 *vptr = buf + pos;
        const u8 *fptr = vptr + v_bytes;
        usize f_bytes  = payload_bytes - v_bytes;

        // Direct memcpy (FP32) or parallel unpack vertices
#ifndef PBRT_FLOAT_AS_DOUBLE
        if (v_stride == 12 && off_x == 0 && off_y == 4 && off_z == 8 && !has_n && !has_uv) {
            memcpy(out->p, vptr, v_bytes);
        } else
#endif
        {
            PlyUnpackVertCtx vctx = {
                vptr, v_stride, out->p, out->n, out->uv,
                off_x, off_y, off_z, off_nx, off_ny, off_nz, off_u, off_v,
                has_n, has_uv,
            };
            if (v_cnt >= 32768 && sys_parallel_nthreads() > 1)
                sys_parallel_for(0, (i64)v_cnt, 8192, ply_unpack_verts_worker, &vctx);
            else
                ply_unpack_verts_worker(0, (i64)v_cnt, 0, &vctx);
        }

        // Pure-triangle parallel fast path (count_type = u8/i8, no face_indices, 13B/face)
        bool done_faces = false;
        if (!fast_fidx_after && (fast_cnt_t == PLY_T_U8 || fast_cnt_t == PLY_T_I8) &&
            f_cnt > 0 && f_bytes == f_cnt * 13) {
            i32 *tris = (i32 *)sys_alloc(f_cnt * 3 * sizeof(i32));
            if (!tris) goto read_fail;
            PlyUnpackTri13Ctx tctx = {fptr, tris, true};
            if (f_cnt >= 32768 && sys_parallel_nthreads() > 1)
                sys_parallel_for(0, (i64)f_cnt, 8192, ply_unpack_tri13_worker, &tctx);
            else
                ply_unpack_tri13_worker(0, (i64)f_cnt, 0, &tctx);
            if (atomic_load_explicit(&tctx.all_tri, memory_order_relaxed)) {
                out->tri_indices = tris;
                out->n_tris      = (i32)f_cnt;
                done_faces       = true;
            } else {
                sys_free(tris);
            }
        }

        if (!done_faces) {
            I32Vec tris  = {};
            I32Vec quads = {};
            I32Vec tfi   = {};
            I32Vec qfi   = {};
            if (f_cnt > 0) {
                if (!i32vec_reserve(&tris, f_cnt * 3)) goto fast_face_fail;
                if (fast_fidx_after && !i32vec_reserve(&tfi, f_cnt)) goto fast_face_fail;
            }
            const u8 *cur = fptr;
            const u8 *end = fptr + f_bytes;
            usize csz     = ply_type_size(fast_cnt_t);
            i32   warned  = 0;

            for (usize fi = 0; fi < f_cnt; ++fi) {
                if ((usize)(end - cur) < csz) goto fast_face_fail;
                i64 nfv = 0;
                switch (fast_cnt_t) {
                    case PLY_T_I8:  nfv = (i64)(i8)cur[0]; break;
                    case PLY_T_U8:  nfv = (i64)cur[0]; break;
                    case PLY_T_I16: { i16 v; memcpy(&v, cur, 2); nfv = (i64)v; break; }
                    case PLY_T_U16: { u16 v; memcpy(&v, cur, 2); nfv = (i64)v; break; }
                    case PLY_T_I32: { i32 v; memcpy(&v, cur, 4); nfv = (i64)v; break; }
                    case PLY_T_U32: { u32 v; memcpy(&v, cur, 4); nfv = (i64)v; break; }
                    default: goto fast_face_fail;
                }
                cur += csz;
                if (nfv < 0 || (usize)nfv > (usize)(end - cur) / 4)
                    goto fast_face_fail;
                if (nfv == 3) {
                    i32 v0, v1, v2;
                    memcpy(&v0, cur + 0, 4);
                    memcpy(&v1, cur + 4, 4);
                    memcpy(&v2, cur + 8, 4);
                    if (!i32vec_push3(&tris, v0, v1, v2)) goto fast_face_fail;
                } else if (nfv == 4) {
                    i32 v0, v1, v2, v3;
                    memcpy(&v0, cur + 0, 4);
                    memcpy(&v1, cur + 4, 4);
                    memcpy(&v2, cur + 8, 4);
                    memcpy(&v3, cur + 12, 4);
                    // BLP order: [0, 1, 3, 2] matching pbrt-v4
                    if (!i32vec_push4(&quads, v0, v1, v3, v2)) goto fast_face_fail;
                } else {
                    if (warned < 5) {
                        c_eprintf("ply: %s: ignoring face with %lld vertices (only tris/quads supported)\n",
                                  path_label ? path_label : "<mem>", (long long)nfv);
                        ++warned;
                    }
                }
                cur += (usize)nfv * 4;
                if (fast_fidx_after) {
                    if ((usize)(end - cur) < 4) goto fast_face_fail;
                    i32 fidx;
                    memcpy(&fidx, cur, 4);
                    cur += 4;
                    if (nfv == 3) {
                        if (!i32vec_push(&tfi, fidx)) goto fast_face_fail;
                    } else if (nfv == 4) {
                        if (!i32vec_push(&qfi, fidx)) goto fast_face_fail;
                    }
                }
            }

            if (tris.len > 0) {
                out->tri_indices = tris.data;
                out->n_tris      = (i32)(tris.len / 3);
            } else {
                sys_free(tris.data);
            }
            if (quads.len > 0) {
                out->quad_indices = quads.data;
                out->n_quads      = (i32)(quads.len / 4);
            } else {
                sys_free(quads.data);
            }
            if (tfi.len > 0) out->tri_face_indices = tfi.data;
            else             sys_free(tfi.data);
            if (qfi.len > 0) out->quad_face_indices = qfi.data;
            else             sys_free(qfi.data);
            goto validate_done;

        fast_face_fail:
            sys_free(tris.data);
            sys_free(quads.data);
            sys_free(tfi.data);
            sys_free(qfi.data);
            goto read_fail;
        }
        goto validate_done;
    }

    // ------------------------------------------------------------------------
    // General Path (ASCII, Binary-BE, arbitrary element order & scalar types)
    // ------------------------------------------------------------------------
    I32Vec tris   = {};
    I32Vec quads  = {};
    I32Vec raw_fi = {};
    u8    *face_kinds = nullptr;
    if (f_cnt > 0) {
        face_kinds = (u8 *)sys_alloc_zero(f_cnt);
        if (!face_kinds) goto gen_fail;
        if (!i32vec_reserve(&tris, f_cnt * 3)) goto gen_fail;
        if (has_fidx && !i32vec_reserve(&raw_fi, f_cnt)) goto gen_fail;
    }

    i32 warned = 0;
    for (i32 ei = 0; ei < n_elems; ++ei) {
        usize ec = elems[ei].count;
        i32   ps = elems[ei].prop_start;
        i32   np = elems[ei].n_props;

        for (usize ii = 0; ii < ec; ++ii) {
            for (i32 pi = 0; pi < np; ++pi) {
                PlyProp pr = props[ps + pi];
                if (pr.is_list) {
                    i64 lc = 0;
                    if (!ply_read_scalar_i64(buf, len, &pos, fmt, pr.cnt_type, &lc) ||
                        lc < 0 || lc > INT32_MAX)
                        goto gen_fail;

                    if (ei == f_el && pr.role == FROLE_VIDX) {
                        i32 fv[4] = {0, 0, 0, 0};
                        for (i64 k = 0; k < lc; ++k) {
                            i64 vid = 0;
                            if (!ply_read_scalar_i64(buf, len, &pos, fmt, pr.val_type, &vid))
                                goto gen_fail;
                            if (k < 4) {
                                if (vid < 0 || (usize)vid >= v_cnt)
                                    goto gen_fail;
                                fv[k] = (i32)vid;
                            }
                        }
                        if (lc == 3) {
                            face_kinds[ii] = 3;
                            if (!i32vec_push3(&tris, fv[0], fv[1], fv[2])) goto gen_fail;
                        } else if (lc == 4) {
                            face_kinds[ii] = 4;
                            // BLP order: [0, 1, 3, 2] matching pbrt-v4
                            if (!i32vec_push4(&quads, fv[0], fv[1], fv[3], fv[2])) goto gen_fail;
                        } else {
                            face_kinds[ii] = 0;
                            if (warned < 5) {
                                c_eprintf("ply: %s: ignoring face with %lld vertices (only tris/quads supported)\n",
                                          path_label ? path_label : "<mem>", (long long)lc);
                                ++warned;
                            }
                        }
                    } else {
                        for (i64 k = 0; k < lc; ++k) {
                            f64 dummy = 0.0;
                            if (!ply_read_scalar_f64(buf, len, &pos, fmt, pr.val_type, &dummy))
                                goto gen_fail;
                        }
                    }
                } else {
                    if (ei == f_el && pr.role == FROLE_FIDX) {
                        i64 fiv = 0;
                        if (!ply_read_scalar_i64(buf, len, &pos, fmt, pr.val_type, &fiv) ||
                            fiv < INT32_MIN || fiv > INT32_MAX)
                            goto gen_fail;
                        if (!i32vec_push(&raw_fi, (i32)fiv)) goto gen_fail;
                    } else {
                        f64 sv = 0.0;
                        if (!ply_read_scalar_f64(buf, len, &pos, fmt, pr.val_type, &sv))
                            goto gen_fail;
                        if (ei == v_el && pr.role != VROLE_NONE) {
                            Float fv = (Float)sv;
                            switch (pr.role) {
                                case VROLE_X:  out->p[ii * 3 + 0] = fv; break;
                                case VROLE_Y:  out->p[ii * 3 + 1] = fv; break;
                                case VROLE_Z:  out->p[ii * 3 + 2] = fv; break;
                                case VROLE_NX: out->n[ii * 3 + 0] = fv; break;
                                case VROLE_NY: out->n[ii * 3 + 1] = fv; break;
                                case VROLE_NZ: out->n[ii * 3 + 2] = fv; break;
                                case VROLE_U:  out->uv[ii * 2 + 0] = fv; break;
                                case VROLE_V:  out->uv[ii * 2 + 1] = fv; break;
                                default: break;
                            }
                        }
                    }
                }
            }
        }
    }

    if (tris.len > 0) {
        out->tri_indices = tris.data;
        out->n_tris      = (i32)(tris.len / 3);
    } else {
        sys_free(tris.data);
    }
    if (quads.len > 0) {
        out->quad_indices = quads.data;
        out->n_quads      = (i32)(quads.len / 4);
    } else {
        sys_free(quads.data);
    }

    // Exact #556 semantics: split raw_fi into tri_face_indices and quad_face_indices
    // using face_kinds in file order, dropping skipped non-3/4-gon faces.
    if (raw_fi.len > 0) {
        if (raw_fi.len != f_cnt) {
            c_eprintf("ply: %s: warning: face_indices count (%zu) != face count (%zu); discarding.\n",
                      path_label ? path_label : "<mem>", raw_fi.len, f_cnt);
        } else {
            i32 *tfi = out->n_tris > 0 ? (i32 *)sys_alloc((usize)out->n_tris * sizeof(i32)) : nullptr;
            i32 *qfi = out->n_quads > 0 ? (i32 *)sys_alloc((usize)out->n_quads * sizeof(i32)) : nullptr;
            if ((out->n_tris > 0 && !tfi) || (out->n_quads > 0 && !qfi)) {
                sys_free(tfi);
                sys_free(qfi);
                sys_free(raw_fi.data);
                sys_free(face_kinds);
                goto read_fail;
            }
            i32 ti = 0, qi = 0;
            for (usize i = 0; i < f_cnt; ++i) {
                if (face_kinds[i] == 3 && ti < out->n_tris)
                    tfi[ti++] = raw_fi.data[i];
                else if (face_kinds[i] == 4 && qi < out->n_quads)
                    qfi[qi++] = raw_fi.data[i];
            }
            out->tri_face_indices  = tfi;
            out->quad_face_indices = qfi;
        }
    }
    sys_free(raw_fi.data);
    sys_free(face_kinds);
    goto validate_done;

gen_fail:
    sys_free(tris.data);
    sys_free(quads.data);
    sys_free(raw_fi.data);
    sys_free(face_kinds);
    goto read_fail;

validate_done:
    sys_free(elems);
    sys_free(props);
    if (!ply_validate_indices(out->tri_indices, (usize)out->n_tris * 3, out->n_verts) ||
        !ply_validate_indices(out->quad_indices, (usize)out->n_quads * 4, out->n_verts)) {
        c_triquad_free(out);
        return false;
    }
    return true;

read_fail:
    c_triquad_free(out);
hdr_fail:
    sys_free(elems);
    sys_free(props);
    return false;
}

bool c_ply_read(const char *path, CTriQuadMesh *out) {
    if (!path || !out)
        return false;
    memset(out, 0, sizeof(*out));

    usize raw_len = 0;
    bool  is_mmap = false;
    u8   *raw     = sys_mmap_file(path, &raw_len, &is_mmap);
    if (!raw)
        return false;

    const u8 *buf     = raw;
    usize     len     = raw_len;
    u8       *dec_buf = nullptr;

    // Transparent .ply.gz detection via RFC 1952 magic 0x1F 0x8B
    if (raw_len >= 18 && raw[0] == 0x1Fu && raw[1] == 0x8Bu) {
        usize dec_len = 0;
        dec_buf = c_gzip_decompress(raw, raw_len, &dec_len);
        sys_munmap_file(raw, raw_len, is_mmap);
        raw = nullptr;
        if (!dec_buf)
            return false;
        buf = dec_buf;
        len = dec_len;
    }

    bool ok = ply_parse_mem(buf, len, path, out);
    if (dec_buf)
        sys_free(dec_buf);
    if (raw)
        sys_munmap_file(raw, raw_len, is_mmap);
    return ok;
}

// ============================================================================
// Streaming 64 KiB Buffered Binary Little-Endian PLY Writer
// ============================================================================

typedef struct {
    i32   fd;
    u8   *buf;
    usize pos;
    bool  err;
} PlyOutStream;

static bool ply_stream_flush(PlyOutStream *st) {
    if (st->err) return false;
    if (st->pos == 0) return true;
    if (!sys_write_all(st->fd, st->buf, st->pos)) {
        st->err = true;
        st->pos = 0;
        return false;
    }
    st->pos = 0;
    return true;
}

static bool ply_stream_write(PlyOutStream *st, const void *src, usize n) {
    if (st->err) return false;
    if (n == 0) return true;
    constexpr usize CAP = 65536;
    if (n <= CAP - st->pos) {
        memcpy(st->buf + st->pos, src, n);
        st->pos += n;
        return true;
    }
    if (!ply_stream_flush(st))
        return false;
    if (n >= CAP) {
        if (!sys_write_all(st->fd, src, n)) {
            st->err = true;
            return false;
        }
        return true;
    }
    memcpy(st->buf, src, n);
    st->pos = n;
    return true;
}

bool c_ply_write(const char *path, const CTriQuadMesh *m) {
    if (!path || !m || m->n_verts < 0 || m->n_tris < 0 || m->n_quads < 0)
        return false;
    if (m->n_verts > 0 && !m->p) return false;
    if (m->n_tris > 0 && !m->tri_indices) return false;
    if (m->n_quads > 0 && !m->quad_indices) return false;

    bool has_n  = (m->n != nullptr);
    bool has_uv = (m->uv != nullptr);
    bool has_fi = (m->tri_face_indices != nullptr || m->quad_face_indices != nullptr) &&
                  (m->n_tris == 0 || m->tri_face_indices != nullptr) &&
                  (m->n_quads == 0 || m->quad_face_indices != nullptr);

    i64 n_faces = (i64)m->n_tris + (i64)m->n_quads;

    char hdr[512];
    usize hlen = 0;
    hlen += c_snprintf(hdr + hlen, sizeof(hdr) - hlen,
                       "ply\nformat binary_little_endian 1.0\n"
                       "element vertex %d\n"
                       "property float x\nproperty float y\nproperty float z\n",
                       m->n_verts);
    if (has_n)
        hlen += c_snprintf(hdr + hlen, sizeof(hdr) - hlen,
                           "property float nx\nproperty float ny\nproperty float nz\n");
    if (has_uv)
        hlen += c_snprintf(hdr + hlen, sizeof(hdr) - hlen,
                           "property float u\nproperty float v\n");
    hlen += c_snprintf(hdr + hlen, sizeof(hdr) - hlen,
                       "element face %lld\n"
                       "property list uchar int vertex_indices\n",
                       (long long)n_faces);
    if (has_fi)
        hlen += c_snprintf(hdr + hlen, sizeof(hdr) - hlen, "property int face_indices\n");
    hlen += c_snprintf(hdr + hlen, sizeof(hdr) - hlen, "end_header\n");

    u8 *stage = (u8 *)sys_alloc(65536);
    if (!stage)
        return false;
    i32 fd = sys_open_wo_trunc(path);
    if (fd < 0) {
        sys_free(stage);
        return false;
    }

    PlyOutStream st = {fd, stage, 0, false};
    bool ok = ply_stream_write(&st, hdr, hlen);

    for (i32 i = 0; ok && i < m->n_verts; ++i) {
#ifdef PBRT_FLOAT_AS_DOUBLE
        f32 p3[3] = { (f32)m->p[(usize)i * 3 + 0], (f32)m->p[(usize)i * 3 + 1], (f32)m->p[(usize)i * 3 + 2] };
        ok = ply_stream_write(&st, p3, 12);
        if (ok && has_n) {
            f32 n3[3] = { (f32)m->n[(usize)i * 3 + 0], (f32)m->n[(usize)i * 3 + 1], (f32)m->n[(usize)i * 3 + 2] };
            ok = ply_stream_write(&st, n3, 12);
        }
        if (ok && has_uv) {
            f32 u2[2] = { (f32)m->uv[(usize)i * 2 + 0], (f32)m->uv[(usize)i * 2 + 1] };
            ok = ply_stream_write(&st, u2, 8);
        }
#else
        ok = ply_stream_write(&st, m->p + (usize)i * 3, 12);
        if (ok && has_n)  ok = ply_stream_write(&st, m->n + (usize)i * 3, 12);
        if (ok && has_uv) ok = ply_stream_write(&st, m->uv + (usize)i * 2, 8);
#endif
    }

    for (i32 i = 0; ok && i < m->n_tris; ++i) {
        u8 rec[13];
        rec[0] = 3;
        memcpy(rec + 1, m->tri_indices + (usize)i * 3, 12);
        ok = ply_stream_write(&st, rec, 13);
        if (ok && has_fi)
            ok = ply_stream_write(&st, &m->tri_face_indices[i], 4);
    }

    for (i32 i = 0; ok && i < m->n_quads; ++i) {
        // Un-swap BLP order [0, 1, 3, 2] back to cyclic PLY quad order [0, 1, 2, 3]
        // so c_ply_write -> c_ply_read roundtrips losslessly and produces valid PLY quads.
        const i32 *q = m->quad_indices + (usize)i * 4;
        i32 cyclic[4] = {q[0], q[1], q[3], q[2]};
        u8 rec[17];
        rec[0] = 4;
        memcpy(rec + 1, cyclic, 16);
        ok = ply_stream_write(&st, rec, 17);
        if (ok && has_fi)
            ok = ply_stream_write(&st, &m->quad_face_indices[i], 4);
    }

    if (ok)
        ok = ply_stream_flush(&st);
    if (sys_close(fd) != 0)
        ok = false;
    sys_free(stage);
    return ok;
}

// ============================================================================
// ConvertToOnlyTriangles (#556 face_indices duplication)
// ============================================================================

void c_triquad_convert_to_only_triangles(CTriQuadMesh *m) {
    if (!m || m->n_quads <= 0 || !m->quad_indices)
        return;

    i32 nq       = m->n_quads;
    i32 old_nt   = m->n_tris;
    i32 new_nt   = old_nt + 2 * nq;

    i32 *new_ti = (i32 *)sys_realloc(m->tri_indices, (usize)new_nt * 3 * sizeof(i32));
    if (!new_ti)
        return;
    m->tri_indices = new_ti;

    for (i32 i = 0; i < nq; ++i) {
        i32 q0 = m->quad_indices[4 * i + 0];
        i32 q1 = m->quad_indices[4 * i + 1];
        i32 q2 = m->quad_indices[4 * i + 2];
        i32 q3 = m->quad_indices[4 * i + 3];
        // BLP order (0, 1, 3_orig, 2_orig) -> tris (0, 1, 2_orig) and (0, 2_orig, 3_orig)
        usize base = (usize)(old_nt + 2 * i) * 3;
        m->tri_indices[base + 0] = q0;
        m->tri_indices[base + 1] = q1;
        m->tri_indices[base + 2] = q3;
        m->tri_indices[base + 3] = q0;
        m->tri_indices[base + 4] = q3;
        m->tri_indices[base + 5] = q2;
    }

    if (m->quad_face_indices && (old_nt == 0 || m->tri_face_indices != nullptr)) {
        i32 *new_tfi = (i32 *)sys_realloc(m->tri_face_indices, (usize)new_nt * sizeof(i32));
        if (new_tfi) {
            m->tri_face_indices = new_tfi;
            for (i32 i = 0; i < nq; ++i) {
                i32 fi = m->quad_face_indices[i];
                m->tri_face_indices[old_nt + 2 * i + 0] = fi;
                m->tri_face_indices[old_nt + 2 * i + 1] = fi;
            }
        }
    }

    sys_free(m->quad_indices);
    sys_free(m->quad_face_indices);
    m->quad_indices      = nullptr;
    m->quad_face_indices = nullptr;
    m->n_quads           = 0;
    m->n_tris            = new_nt;
}

// ============================================================================
// ComputeNormals (matching pbrt-v4 unit face normal accumulation)
// ============================================================================

PBRT_INLINE Float diff_of_products_F(Float a, Float b, Float c, Float d) {
    Float cd  = c * d;
    Float dop = cf_fma(a, b, -cd);
    Float err = cf_fma(-c, d, cd);
    return dop + err;
}

// v4 divides each component by the length. A rounded reciprocal changes
// both displaced midpoints and the final face and vertex normals.
PBRT_INLINE void accum_tri_normal_serial(const Float *p, Float *n, i32 nv, i32 v0, i32 v1, i32 v2) {
    if ((u32)v0 >= (u32)nv || (u32)v1 >= (u32)nv || (u32)v2 >= (u32)nv)
        return;
    const Float *p0 = p + (usize)v0 * 3;
    const Float *p1 = p + (usize)v1 * 3;
    const Float *p2 = p + (usize)v2 * 3;
    Float ax = p1[0] - p0[0], ay = p1[1] - p0[1], az = p1[2] - p0[2];
    Float bx = p2[0] - p1[0], by = p2[1] - p1[1], bz = p2[2] - p1[2];
    Float cx = diff_of_products_F(ay, bz, az, by);
    Float cy = diff_of_products_F(az, bx, ax, bz);
    Float cz = diff_of_products_F(ax, by, ay, bx);
    Float l2 = cx * cx + cy * cy + cz * cz;
    if (l2 > PBRT_F(0.0)) {
        Float len = cf_sqrt(l2);
        Float nx = cx / len, ny = cy / len, nz = cz / len;
        n[(usize)v0 * 3 + 0] += nx; n[(usize)v0 * 3 + 1] += ny; n[(usize)v0 * 3 + 2] += nz;
        n[(usize)v1 * 3 + 0] += nx; n[(usize)v1 * 3 + 1] += ny; n[(usize)v1 * 3 + 2] += nz;
        n[(usize)v2 * 3 + 0] += nx; n[(usize)v2 * 3 + 1] += ny; n[(usize)v2 * 3 + 2] += nz;
    }
}

static void normalize_vertex_normals(i64 start, i64 end, i32 tid, void *raw) {
    (void)tid;
    Float *norms = raw;
    for (i64 i = start; i < end; ++i) {
        Float *vn = norms + (usize)i * 3;
        Float l2 = vn[0] * vn[0] + vn[1] * vn[1] + vn[2] * vn[2];
        if (l2 > PBRT_F(0.0)) {
            Float len = cf_sqrt(l2);
            vn[0] /= len;
            vn[1] /= len;
            vn[2] /= len;
        }
    }
}

void c_triquad_compute_normals(CTriQuadMesh *m) {
    if (!m || m->n_verts <= 0 || !m->p)
        return;

    i32 nv = m->n_verts;
    Float *norms = (Float *)sys_alloc_zero((usize)nv * 3 * sizeof(Float));
    if (!norms)
        return;

    // Atomic FP additions are race-free but not order-independent. Accumulate
    // faces in mesh order, then normalize disjoint vertex ranges in parallel.
    if (m->tri_indices) {
        for (i32 i = 0; i < m->n_tris; ++i) {
            accum_tri_normal_serial(m->p, norms, nv,
                                    m->tri_indices[3 * i + 0],
                                    m->tri_indices[3 * i + 1],
                                    m->tri_indices[3 * i + 2]);
        }
    }
    if (m->quad_indices) {
        for (i32 i = 0; i < m->n_quads; ++i) {
            i32 q0 = m->quad_indices[4 * i + 0];
            i32 q1 = m->quad_indices[4 * i + 1];
            i32 q2 = m->quad_indices[4 * i + 2];
            i32 q3 = m->quad_indices[4 * i + 3];
            accum_tri_normal_serial(m->p, norms, nv, q0, q1, q3);
            accum_tri_normal_serial(m->p, norms, nv, q0, q3, q2);
        }
    }
    sys_parallel_for(0, nv, 4096, normalize_vertex_normals, norms);

    sys_free(m->n);
    m->n = norms;
}

// ============================================================================
// EdgeSplitMap (Lock-Free Open-Addressed Hash Map for Serial DFS & Parallel BFS)
// ============================================================================

constexpr u64 EDGE_KEY_EMPTY = UINT64_MAX;

typedef struct {
    _Atomic u64 key;
    i32         val;
    i32         _pad;
} EdgeSlot;

typedef struct {
    EdgeSlot *slots;
    usize     cap;
    usize     mask;
    usize     count;
} EdgeSplitMap;

PBRT_INLINE u64 mix_bits_64(u64 v) {
    v ^= (v >> 31);
    v *= 0x7fb5d329728ea185ull;
    v ^= (v >> 27);
    v *= 0x81dadef4bc2dd44dull;
    v ^= (v >> 33);
    return v;
}

PBRT_INLINE u64 make_edge_key(i32 v0, i32 v1) {
    if (v0 > v1) { i32 t = v0; v0 = v1; v1 = t; }
    return ((u64)(u32)v0 << 32) | (u64)(u32)v1;
}

static void emap_init_slots_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    EdgeSlot *slots = (EdgeSlot *)raw;
    for (i64 i = s; i < e; ++i) {
        atomic_store_explicit(&slots[i].key, EDGE_KEY_EMPTY, memory_order_relaxed);
        slots[i].val = 0;
    }
}

typedef struct {
    const EdgeSlot *os;
    EdgeSlot       *ns;
    usize           new_mask;
} EmapRehashCtx;

static void emap_rehash_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    const EmapRehashCtx *c = (const EmapRehashCtx *)raw;
    for (i64 i = s; i < e; ++i) {
        u64 k = atomic_load_explicit(&c->os[i].key, memory_order_relaxed);
        if (k == EDGE_KEY_EMPTY)
            continue;
        i32 v = c->os[i].val;
        usize idx = (usize)mix_bits_64(k) & c->new_mask;
        for (;;) {
            u64 cur = atomic_load_explicit(&c->ns[idx].key, memory_order_relaxed);
            if (cur == EDGE_KEY_EMPTY &&
                atomic_compare_exchange_weak_explicit(&c->ns[idx].key, &cur, k,
                                                      memory_order_relaxed, memory_order_relaxed)) {
                c->ns[idx].val = v;
                break;
            }
            idx = (idx + 1) & c->new_mask;
        }
    }
}

static bool emap_init(EdgeSplitMap *m, usize initial_cap) {
    usize c = 64;
    while (c < initial_cap)
        c <<= 1;
    EdgeSlot *s = (EdgeSlot *)sys_alloc(c * sizeof(EdgeSlot));
    if (!s)
        return false;
    if (c >= 65536 && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, (i64)c, 16384, emap_init_slots_worker, s);
    else
        emap_init_slots_worker(0, (i64)c, 0, s);
    m->slots = s;
    m->cap   = c;
    m->mask  = c - 1;
    m->count = 0;
    return true;
}

static void emap_free(EdgeSplitMap *m) {
    sys_free(m->slots);
    memset(m, 0, sizeof(*m));
}

static bool emap_grow_to(EdgeSplitMap *m, usize new_cap) {
    EdgeSlot *ns = (EdgeSlot *)sys_alloc(new_cap * sizeof(EdgeSlot));
    if (!ns)
        return false;
    usize new_mask = new_cap - 1;
    if (new_cap >= 65536 && sys_parallel_nthreads() > 1) {
        sys_parallel_for(0, (i64)new_cap, 16384, emap_init_slots_worker, ns);
        EmapRehashCtx rctx = {m->slots, ns, new_mask};
        sys_parallel_for(0, (i64)m->cap, 16384, emap_rehash_worker, &rctx);
    } else {
        emap_init_slots_worker(0, (i64)new_cap, 0, ns);
        for (usize i = 0; i < m->cap; ++i) {
            u64 k = atomic_load_explicit(&m->slots[i].key, memory_order_relaxed);
            if (k != EDGE_KEY_EMPTY) {
                usize idx = (usize)mix_bits_64(k) & new_mask;
                while (atomic_load_explicit(&ns[idx].key, memory_order_relaxed) != EDGE_KEY_EMPTY)
                    idx = (idx + 1) & new_mask;
                atomic_store_explicit(&ns[idx].key, k, memory_order_relaxed);
                ns[idx].val = m->slots[i].val;
            }
        }
    }
    sys_free(m->slots);
    m->slots = ns;
    m->cap   = new_cap;
    m->mask  = new_mask;
    return true;
}

static bool emap_ensure_capacity(EdgeSplitMap *m, usize extra) {
    usize nc = m->cap;
    while ((m->count + extra + 1) * 10 >= nc * 7)
        nc <<= 1;
    if (nc > m->cap)
        return emap_grow_to(m, nc);
    return true;
}

static bool emap_find_or_insert(EdgeSplitMap *m, i32 v0, i32 v1, i32 new_val,
                                i32 *out_val, bool *out_inserted) {
    if ((m->count + 1) * 10 >= m->cap * 7) {
        if (!emap_grow_to(m, m->cap * 2))
            return false;
    }
    u64 key = make_edge_key(v0, v1);
    usize idx = (usize)mix_bits_64(key) & m->mask;
    EdgeSlot *s = m->slots;
    for (;;) {
        u64 k = atomic_load_explicit(&s[idx].key, memory_order_relaxed);
        if (k == key) {
            *out_val      = s[idx].val;
            *out_inserted = false;
            return true;
        }
        if (k == EDGE_KEY_EMPTY) {
            atomic_store_explicit(&s[idx].key, key, memory_order_relaxed);
            s[idx].val    = new_val;
            m->count++;
            *out_val      = new_val;
            *out_inserted = true;
            return true;
        }
        idx = (idx + 1) & m->mask;
    }
}

PBRT_INLINE bool emap_claim_edge(EdgeSplitMap *m, i32 v0, i32 v1, usize *out_slot) {
    u64 key = make_edge_key(v0, v1);
    usize idx = (usize)mix_bits_64(key) & m->mask;
    EdgeSlot *s = m->slots;
    for (;;) {
        u64 cur = atomic_load_explicit(&s[idx].key, memory_order_relaxed);
        if (cur == key) {
            *out_slot = idx;
            return false;
        }
        if (cur == EDGE_KEY_EMPTY) {
            if (atomic_compare_exchange_strong_explicit(&s[idx].key, &cur, key,
                                                        memory_order_relaxed, memory_order_relaxed)) {
                *out_slot = idx;
                return true;
            }
            if (cur == key) {
                *out_slot = idx;
                return false;
            }
        }
        idx = (idx + 1) & m->mask;
    }
}

// ============================================================================
// Displace (Serial DFS + v4o-Style Level-Synchronous Parallel BFS Refinement)
// ============================================================================

static Float default_dist_fn(const Float p0[3], const Float p1[3], void *ctx) {
    (void)ctx;
    Float dx = p1[0] - p0[0], dy = p1[1] - p0[1], dz = p1[2] - p0[2];
    Float m = cf_fabs(dx);
    Float ay = cf_fabs(dy), az = cf_fabs(dz);
    if (ay > m) m = ay;
    if (az > m) m = az;
    if (m == PBRT_F(0.0) || !cf_isfinite(m))
        return m;
#ifdef PBRT_FLOAT_AS_DOUBLE
    if (m >= 1e-150 && m <= 1e150)
        return cf_sqrt(dx * dx + dy * dy + dz * dz);
#else
    if (m >= 1e-18f && m <= 1e18f)
        return cf_sqrt(dx * dx + dy * dy + dz * dz);
#endif
    Float sx = dx / m, sy = dy / m, sz = dz / m;
    return m * cf_sqrt(sx * sx + sy * sy + sz * sz);
}

typedef struct {
    Float *p;
    Float *n;
    Float *uv;
    usize  v_len;
    usize  v_cap;
    I32Vec tris;
    I32Vec tfi;
    bool   has_fi;
    bool   oom;
} DispBuildMesh;

static bool disp_reserve_verts(DispBuildMesh *bm, usize need) {
    if (need <= bm->v_cap)
        return true;
    usize nc = bm->v_cap ? bm->v_cap * 2 : 64;
    while (nc < need)
        nc *= 2;
    Float *np = (Float *)sys_realloc(bm->p, nc * 3 * sizeof(Float));
    if (!np) return false;
    bm->p = np;
    if (bm->n) {
        Float *nn = (Float *)sys_realloc(bm->n, nc * 3 * sizeof(Float));
        if (!nn) return false;
        bm->n = nn;
    }
    if (bm->uv) {
        Float *nu = (Float *)sys_realloc(bm->uv, nc * 2 * sizeof(Float));
        if (!nu) return false;
        bm->uv = nu;
    }
    bm->v_cap = nc;
    return true;
}

static i32 disp_add_midpoint(DispBuildMesh *bm, i32 e0, i32 e1) {
    if (bm->v_len == bm->v_cap) {
        if (!disp_reserve_verts(bm, bm->v_len + 1)) {
            bm->oom = true;
            return -1;
        }
    }
    usize vmid = bm->v_len++;
    const Float *p0 = bm->p + (usize)e0 * 3;
    const Float *p1 = bm->p + (usize)e1 * 3;
    bm->p[vmid * 3 + 0] = PBRT_F(0.5) * (p0[0] + p1[0]);
    bm->p[vmid * 3 + 1] = PBRT_F(0.5) * (p0[1] + p1[1]);
    bm->p[vmid * 3 + 2] = PBRT_F(0.5) * (p0[2] + p1[2]);
    if (bm->n) {
        const Float *n0 = bm->n + (usize)e0 * 3;
        const Float *n1 = bm->n + (usize)e1 * 3;
        Float nx = n0[0] + n1[0], ny = n0[1] + n1[1], nz = n0[2] + n1[2];
        Float l2 = nx * nx + ny * ny + nz * nz;
        if (l2 > PBRT_F(0.0)) {
            Float len = cf_sqrt(l2);
            nx /= len; ny /= len; nz /= len;
        }
        bm->n[vmid * 3 + 0] = nx;
        bm->n[vmid * 3 + 1] = ny;
        bm->n[vmid * 3 + 2] = nz;
    }
    if (bm->uv) {
        const Float *u0 = bm->uv + (usize)e0 * 2;
        const Float *u1 = bm->uv + (usize)e1 * 2;
        bm->uv[vmid * 2 + 0] = PBRT_F(0.5) * (u0[0] + u1[0]);
        bm->uv[vmid * 2 + 1] = PBRT_F(0.5) * (u0[1] + u1[1]);
    }
    return (i32)vmid;
}

// A transformed midpoint may round to an endpoint even when the object
// coordinates differ. Test it before allocating or caching a vertex.
static bool disp_shortens(const Float *pe0, const Float *pe1, Float dmax,
                          CDisplaceDistFn dist_fn, void *ctx) {
    Float mid[3] = {
        PBRT_F(0.5) * (pe0[0] + pe1[0]),
        PBRT_F(0.5) * (pe0[1] + pe1[1]),
        PBRT_F(0.5) * (pe0[2] + pe1[2]),
    };
    return dist_fn(pe0, mid, ctx) < dmax && dist_fn(mid, pe1, ctx) < dmax;
}

static constexpr i32 DISP_MAX_DEPTH = 32;

static void disp_refine_dfs(DispBuildMesh *bm, EdgeSplitMap *emap,
                            CDisplaceDistFn dist_fn, void *ctx, Float max_dist,
                            i32 v0, i32 v1, i32 v2, i32 depth) {
    while (!bm->oom) {
        Float d01 = dist_fn(bm->p + (usize)v0 * 3, bm->p + (usize)v1 * 3, ctx);
        Float d12 = dist_fn(bm->p + (usize)v1 * 3, bm->p + (usize)v2 * 3, ctx);
        Float d20 = dist_fn(bm->p + (usize)v2 * 3, bm->p + (usize)v0 * 3, ctx);

        if (depth >= DISP_MAX_DEPTH || max_dist <= PBRT_F(0.0) || !cf_isfinite(max_dist) ||
            !cf_isfinite(d01) || !cf_isfinite(d12) || !cf_isfinite(d20) ||
            (d01 < max_dist && d12 < max_dist && d20 < max_dist)) {
            if (!i32vec_push3(&bm->tris, v0, v1, v2))
                bm->oom = true;
            return;
        }

        i32 e0, e1, e2;
        Float dmax;
        if (d01 > d12) {
            if (d01 > d20) { e0 = v0; e1 = v1; e2 = v2; dmax = d01; }
            else           { e0 = v2; e1 = v0; e2 = v1; dmax = d20; }
        } else {
            if (d12 > d20) { e0 = v1; e1 = v2; e2 = v0; dmax = d12; }
            else           { e0 = v2; e1 = v0; e2 = v1; dmax = d20; }
        }

        const Float *pe0 = bm->p + (usize)e0 * 3;
        const Float *pe1 = bm->p + (usize)e1 * 3;
        if (!disp_shortens(pe0, pe1, dmax, dist_fn, ctx)) {
            if (!i32vec_push3(&bm->tris, v0, v1, v2))
                bm->oom = true;
            return;
        }

        i32  vmid     = -1;
        bool inserted = false;
        if (!emap_find_or_insert(emap, e0, e1, (i32)bm->v_len, &vmid, &inserted)) {
            bm->oom = true;
            return;
        }
        if (inserted) {
            i32 added = disp_add_midpoint(bm, e0, e1);
            if (added < 0) return;
            vmid = added;
        }

        disp_refine_dfs(bm, emap, dist_fn, ctx, max_dist, e0, vmid, e2, depth + 1);
        // Tail-call recurse on second child
        v0 = vmid;
        v1 = e1;
        v2 = e2;
        ++depth;
    }
}

// A level keeps the recursive order among its own triangles. Replay its
// split decisions to interleave leaves at different depths before summing
// adjacent face normals. The depth limit also bounds the traversal stack.
typedef struct {
    bool *split;
    usize next_node, next_face;
} BfsOrder;

static usize bfs_emit_leaves(BfsOrder *level, const DispBuildMesh *bm, i32 *tris, i32 *faces, usize dst) {
    if (level->split[level->next_node++]) {
        dst = bfs_emit_leaves(level + 1, bm, tris, faces, dst);
        return bfs_emit_leaves(level + 1, bm, tris, faces, dst);
    }
    usize src = level->next_face++;
    memcpy(tris + 3 * dst, bm->tris.data + 3 * src, 3 * sizeof(i32));
    if (faces) faces[dst] = bm->tfi.data[src];
    return dst + 1;
}

static bool bfs_order_leaves(BfsOrder *levels, DispBuildMesh *bm, usize roots) {
    i32 *tris = sys_alloc(bm->tris.len * sizeof(i32));
    i32 *faces = bm->has_fi ? sys_alloc(bm->tfi.len * sizeof(i32)) : nullptr;
    if (!tris || (bm->has_fi && !faces)) {
        sys_free(tris);
        sys_free(faces);
        return false;
    }
    usize dst = 0;
    for (usize i = 0; i < roots; ++i)
        dst = bfs_emit_leaves(levels, bm, tris, faces, dst);
    sys_free(bm->tris.data);
    sys_free(bm->tfi.data);
    bm->tris = (I32Vec){tris, bm->tris.len, bm->tris.len};
    bm->tfi = (I32Vec){faces, bm->tfi.len, bm->tfi.len};
    return true;
}

// Parallel BFS data structures (matching v4o/src/pbrt/util/mesh.h)
typedef struct {
    i32 e0, e1, e2;
} BfsSplitTri;

typedef struct {
    i32   e0, e1;
    usize slot_idx;
} BfsNewEdge;

typedef struct {
    BfsNewEdge *data;
    usize       len;
    usize       cap;
} BfsNewEdgeVec;

static bool bfs_new_edge_push(BfsNewEdgeVec *v, BfsNewEdge rec) {
    if (v->len == v->cap) {
        usize nc = v->cap ? v->cap * 2 : 64;
        BfsNewEdge *p = (BfsNewEdge *)sys_realloc(v->data, nc * sizeof(BfsNewEdge));
        if (!p) return false;
        v->data = p;
        v->cap  = nc;
    }
    v->data[v->len++] = rec;
    return true;
}

typedef struct {
    const usize    *chunk_start;
    const i32      *cur_tris;
    const i32      *cur_fi;
    const Float    *pts;
    bool           *split_flags;
    BfsSplitTri    *splits;
    usize          *chunk_done;
    usize          *chunk_split;
    CDisplaceDistFn dist_fn;
    void           *user_ctx;
    Float           max_dist;
    bool            force_stop;
    // Emit finished
    i32            *out_tris;
    i32            *out_fi;
    const usize    *done_off;
    // Claim edges
    EdgeSplitMap   *emap;
    usize          *split_slots;
    BfsNewEdgeVec  *chunk_new_edges;
    _Atomic bool    oom;
    // Midpoints
    Float          *p_data;
    Float          *n_data;
    Float          *uv_data;
    usize           base_vert;
    const usize    *new_vert_off;
    // Emit children
    i32            *next_tris;
    i32            *next_fi;
    const usize    *split_off;
} BfsLevelCtx;

static void bfs_classify_worker(i64 cs, i64 ce, i32 tid, void *raw) {
    (void)tid;
    BfsLevelCtx *c = (BfsLevelCtx *)raw;
    for (i64 ch = cs; ch < ce; ++ch) {
        usize s = c->chunk_start[ch], e = c->chunk_start[ch + 1];
        usize nd = 0, ns = 0;
        for (usize i = s; i < e; ++i) {
            i32 v0 = c->cur_tris[3 * i + 0];
            i32 v1 = c->cur_tris[3 * i + 1];
            i32 v2 = c->cur_tris[3 * i + 2];
            c->split_flags[i] = false;
            if (c->force_stop) {
                c->splits[i] = (BfsSplitTri){-1, 0, 0};
                ++nd;
                continue;
            }
            const Float *p0 = c->pts + (usize)v0 * 3;
            const Float *p1 = c->pts + (usize)v1 * 3;
            const Float *p2 = c->pts + (usize)v2 * 3;
            Float d01 = c->dist_fn(p0, p1, c->user_ctx);
            Float d12 = c->dist_fn(p1, p2, c->user_ctx);
            Float d20 = c->dist_fn(p2, p0, c->user_ctx);
            if (!cf_isfinite(d01) || !cf_isfinite(d12) || !cf_isfinite(d20) ||
                (d01 < c->max_dist && d12 < c->max_dist && d20 < c->max_dist)) {
                c->splits[i] = (BfsSplitTri){-1, 0, 0};
                ++nd;
            } else {
                i32 e0, e1, e2;
                Float dmax;
                if (d01 > d12) {
                    if (d01 > d20) { e0 = v0; e1 = v1; e2 = v2; dmax = d01; }
                    else           { e0 = v2; e1 = v0; e2 = v1; dmax = d20; }
                } else {
                    if (d12 > d20) { e0 = v1; e1 = v2; e2 = v0; dmax = d12; }
                    else           { e0 = v2; e1 = v0; e2 = v1; dmax = d20; }
                }
                const Float *pe0 = c->pts + (usize)e0 * 3;
                const Float *pe1 = c->pts + (usize)e1 * 3;
                if (!disp_shortens(pe0, pe1, dmax, c->dist_fn, c->user_ctx)) {
                    c->splits[i] = (BfsSplitTri){-1, 0, 0};
                    ++nd;
                } else {
                    c->split_flags[i] = true;
                    c->splits[i] = (BfsSplitTri){e0, e1, e2};
                    ++ns;
                }
            }
        }
        c->chunk_done[ch]  = nd;
        c->chunk_split[ch] = ns;
    }
}

static void bfs_emit_done_worker(i64 cs, i64 ce, i32 tid, void *raw) {
    (void)tid;
    BfsLevelCtx *c = (BfsLevelCtx *)raw;
    for (i64 ch = cs; ch < ce; ++ch) {
        if (c->chunk_done[ch] == 0)
            continue;
        usize s = c->chunk_start[ch], e = c->chunk_start[ch + 1];
        i32 *dst  = c->out_tris + 3 * c->done_off[ch];
        i32 *fdst = c->out_fi ? c->out_fi + c->done_off[ch] : nullptr;
        for (usize i = s; i < e; ++i) {
            if (c->splits[i].e0 < 0) {
                dst[0] = c->cur_tris[3 * i + 0];
                dst[1] = c->cur_tris[3 * i + 1];
                dst[2] = c->cur_tris[3 * i + 2];
                dst += 3;
                if (fdst)
                    *fdst++ = c->cur_fi[i];
            }
        }
    }
}

static void bfs_claim_worker(i64 cs, i64 ce, i32 tid, void *raw) {
    (void)tid;
    BfsLevelCtx *c = (BfsLevelCtx *)raw;
    for (i64 ch = cs; ch < ce; ++ch) {
        if (c->chunk_split[ch] == 0)
            continue;
        usize s = c->chunk_start[ch], e = c->chunk_start[ch + 1];
        BfsNewEdgeVec *local = &c->chunk_new_edges[ch];
        for (usize i = s; i < e; ++i) {
            BfsSplitTri st = c->splits[i];
            if (st.e0 < 0) continue;
            usize slot_idx = 0;
            if (emap_claim_edge(c->emap, st.e0, st.e1, &slot_idx)) {
                if (!bfs_new_edge_push(local, (BfsNewEdge){st.e0, st.e1, slot_idx})) {
                    atomic_store_explicit(&c->oom, true, memory_order_relaxed);
                    return;
                }
            }
            c->split_slots[i] = slot_idx;
        }
    }
}

static void bfs_midpoint_worker(i64 cs, i64 ce, i32 tid, void *raw) {
    (void)tid;
    BfsLevelCtx *c = (BfsLevelCtx *)raw;
    EdgeSlot *slots = c->emap->slots;
    for (i64 ch = cs; ch < ce; ++ch) {
        const BfsNewEdgeVec *local = &c->chunk_new_edges[ch];
        usize vbase = c->base_vert + c->new_vert_off[ch];
        for (usize k = 0; k < local->len; ++k) {
            i32 vmid = (i32)(vbase + k);
            BfsNewEdge ne = local->data[k];
            slots[ne.slot_idx].val = vmid;
            const Float *p0 = c->p_data + (usize)ne.e0 * 3;
            const Float *p1 = c->p_data + (usize)ne.e1 * 3;
            c->p_data[(usize)vmid * 3 + 0] = PBRT_F(0.5) * (p0[0] + p1[0]);
            c->p_data[(usize)vmid * 3 + 1] = PBRT_F(0.5) * (p0[1] + p1[1]);
            c->p_data[(usize)vmid * 3 + 2] = PBRT_F(0.5) * (p0[2] + p1[2]);
            if (c->n_data) {
                const Float *n0 = c->n_data + (usize)ne.e0 * 3;
                const Float *n1 = c->n_data + (usize)ne.e1 * 3;
                Float nx = n0[0] + n1[0], ny = n0[1] + n1[1], nz = n0[2] + n1[2];
                Float l2 = nx * nx + ny * ny + nz * nz;
                if (l2 > PBRT_F(0.0)) {
                    Float len = cf_sqrt(l2);
                    nx /= len; ny /= len; nz /= len;
                }
                c->n_data[(usize)vmid * 3 + 0] = nx;
                c->n_data[(usize)vmid * 3 + 1] = ny;
                c->n_data[(usize)vmid * 3 + 2] = nz;
            }
            if (c->uv_data) {
                const Float *u0 = c->uv_data + (usize)ne.e0 * 2;
                const Float *u1 = c->uv_data + (usize)ne.e1 * 2;
                c->uv_data[(usize)vmid * 2 + 0] = PBRT_F(0.5) * (u0[0] + u1[0]);
                c->uv_data[(usize)vmid * 2 + 1] = PBRT_F(0.5) * (u0[1] + u1[1]);
            }
        }
    }
}

static void bfs_emit_children_worker(i64 cs, i64 ce, i32 tid, void *raw) {
    (void)tid;
    BfsLevelCtx *c = (BfsLevelCtx *)raw;
    const EdgeSlot *slots = c->emap->slots;
    for (i64 ch = cs; ch < ce; ++ch) {
        if (c->chunk_split[ch] == 0)
            continue;
        usize s = c->chunk_start[ch], e = c->chunk_start[ch + 1];
        i32 *dst  = c->next_tris + 6 * c->split_off[ch];
        i32 *fdst = c->next_fi ? c->next_fi + 2 * c->split_off[ch] : nullptr;
        for (usize i = s; i < e; ++i) {
            BfsSplitTri st = c->splits[i];
            if (st.e0 < 0) continue;
            i32 vmid = slots[c->split_slots[i]].val;
            dst[0] = st.e0; dst[1] = vmid;  dst[2] = st.e2;
            dst[3] = vmid;  dst[4] = st.e1; dst[5] = st.e2;
            dst += 6;
            if (fdst) {
                i32 fi = c->cur_fi[i];
                fdst[0] = fi;
                fdst[1] = fi;
                fdst += 2;
            }
        }
    }
}

bool c_triquad_displace(const CTriQuadMesh *in, CDisplaceDistFn dist_fn, Float max_dist,
                        CDisplaceEvalFn disp_fn, void *ctx, CTriQuadMesh *out) {
    if (!in || !out)
        return false;
    memset(out, 0, sizeof(*out));
    if (!in->uv) {
        c_eprintf("Vertex uvs are currently required by Displace(). Sorry.\n");
        return false;
    }
    if (in->n_verts <= 0 || !in->p)
        return false;
    if (!dist_fn)
        dist_fn = default_dist_fn;

    // Deep-copy input mesh into temporary CTriQuadMesh, triangulate, and ensure normals
    CTriQuadMesh base = {};
    base.n_verts = in->n_verts;
    base.p = (Float *)sys_alloc((usize)in->n_verts * 3 * sizeof(Float));
    base.uv = (Float *)sys_alloc((usize)in->n_verts * 2 * sizeof(Float));
    if (!base.p || !base.uv) { c_triquad_free(&base); return false; }
    memcpy(base.p, in->p, (usize)in->n_verts * 3 * sizeof(Float));
    memcpy(base.uv, in->uv, (usize)in->n_verts * 2 * sizeof(Float));
    if (in->n) {
        base.n = (Float *)sys_alloc((usize)in->n_verts * 3 * sizeof(Float));
        if (!base.n) { c_triquad_free(&base); return false; }
        memcpy(base.n, in->n, (usize)in->n_verts * 3 * sizeof(Float));
    }
    if (in->n_tris > 0 && in->tri_indices) {
        base.n_tris = in->n_tris;
        base.tri_indices = (i32 *)sys_alloc((usize)in->n_tris * 3 * sizeof(i32));
        if (!base.tri_indices) { c_triquad_free(&base); return false; }
        memcpy(base.tri_indices, in->tri_indices, (usize)in->n_tris * 3 * sizeof(i32));
    }
    if (in->n_quads > 0 && in->quad_indices) {
        base.n_quads = in->n_quads;
        base.quad_indices = (i32 *)sys_alloc((usize)in->n_quads * 4 * sizeof(i32));
        if (!base.quad_indices) { c_triquad_free(&base); return false; }
        memcpy(base.quad_indices, in->quad_indices, (usize)in->n_quads * 4 * sizeof(i32));
    }
    if (in->n_tris > 0 && in->tri_face_indices) {
        base.tri_face_indices = (i32 *)sys_alloc((usize)in->n_tris * sizeof(i32));
        if (!base.tri_face_indices) { c_triquad_free(&base); return false; }
        memcpy(base.tri_face_indices, in->tri_face_indices, (usize)in->n_tris * sizeof(i32));
    }
    if (in->n_quads > 0 && in->quad_face_indices) {
        base.quad_face_indices = (i32 *)sys_alloc((usize)in->n_quads * sizeof(i32));
        if (!base.quad_face_indices) { c_triquad_free(&base); return false; }
        memcpy(base.quad_face_indices, in->quad_face_indices, (usize)in->n_quads * sizeof(i32));
    }

    c_triquad_convert_to_only_triangles(&base);
    if (!base.n)
        c_triquad_compute_normals(&base);
    if (!base.n) {
        c_triquad_free(&base);
        return false;
    }

    usize n_old_tris = (usize)base.n_tris;
    i32  *old_tris   = base.tri_indices;
    i32  *old_fi     = base.tri_face_indices;
    bool  has_fi     = (old_fi != nullptr && n_old_tris > 0);
    base.tri_indices      = nullptr;
    base.tri_face_indices = nullptr;
    base.n_tris           = 0;

    // Estimate final triangle & edge counts to pre-size buffers (matching v4o)
    f64 est_tris = 0.0;
    if (max_dist > PBRT_F(0.0) && cf_isfinite(max_dist)) {
        f64 inv_lim = 1.0 / (f64)max_dist;
        for (usize i = 0; i < n_old_tris; ++i) {
            const Float *p0 = base.p + (usize)old_tris[3 * i + 0] * 3;
            const Float *p1 = base.p + (usize)old_tris[3 * i + 1] * 3;
            const Float *p2 = base.p + (usize)old_tris[3 * i + 2] * 3;
            Float d01 = dist_fn(p0, p1, ctx);
            Float d12 = dist_fn(p1, p2, ctx);
            Float d20 = dist_fn(p2, p0, ctx);
            Float dmax = d01 > d12 ? (d01 > d20 ? d01 : d20) : (d12 > d20 ? d12 : d20);
            if (cf_isfinite(dmax) && dmax >= max_dist) {
                f64 ratio = (f64)dmax * inv_lim;
                est_tris += ratio * ratio;
            } else {
                est_tris += 1.0;
            }
        }
    } else {
        est_tris = (f64)n_old_tris;
    }

    usize est_edges = (usize)f64_min(est_tris * 0.65, (f64)((usize)40 << 20));
    if (est_edges < 1024) est_edges = 1024;
    usize reserve_tris = (usize)f64_min((f64)((usize)60 << 20), f64_max((f64)n_old_tris, est_tris * 0.85));
    usize reserve_verts = (usize)base.n_verts +
                          (usize)f64_min((f64)((usize)30 << 20), est_tris * 0.55);

    DispBuildMesh bm = {};
    bm.p      = base.p;
    bm.n      = base.n;
    bm.uv     = base.uv;
    bm.v_len  = (usize)base.n_verts;
    bm.v_cap  = (usize)base.n_verts;
    bm.has_fi = has_fi;
    base.p = base.n = base.uv = nullptr;

    EdgeSplitMap emap = {};
    if (!emap_init(&emap, est_edges) ||
        !disp_reserve_verts(&bm, reserve_verts) ||
        !i32vec_reserve(&bm.tris, reserve_tris * 3) ||
        (has_fi && !i32vec_reserve(&bm.tfi, reserve_tris))) {
        bm.oom = true;
    }

    BfsOrder levels[DISP_MAX_DEPTH + 1] = {};
    bool mixed_depths = false;
    if (!bm.oom) {
        if (est_tris < 8192.0 || max_dist <= PBRT_F(0.0) || !cf_isfinite(max_dist) ||
            sys_parallel_nthreads() <= 1) {
            for (usize i = 0; i < n_old_tris && !bm.oom; ++i) {
                disp_refine_dfs(&bm, &emap, dist_fn, ctx, max_dist,
                                old_tris[3 * i + 0], old_tris[3 * i + 1], old_tris[3 * i + 2], 0);
                if (has_fi && !bm.oom) {
                    usize target = bm.tris.len / 3;
                    if (!i32vec_reserve(&bm.tfi, target)) {
                        bm.oom = true;
                        break;
                    }
                    i32 fi = old_fi[i];
                    while (bm.tfi.len < target)
                        bm.tfi.data[bm.tfi.len++] = fi;
                }
            }
            sys_free(old_tris);
            sys_free(old_fi);
            old_tris = nullptr;
            old_fi   = nullptr;
        } else {
            // Level-synchronous parallel BFS refinement (matching v4o/src/pbrt/util/mesh.h)
            I32Vec cur_tris = {old_tris, n_old_tris * 3, n_old_tris * 3};
            I32Vec cur_fi   = {old_fi, has_fi ? n_old_tris : 0, has_fi ? n_old_tris : 0};
            old_tris = nullptr;
            old_fi   = nullptr;

            I32Vec next_tris = {};
            I32Vec next_fi   = {};
            BfsSplitTri *splits     = nullptr;
            usize        splits_cap = 0;
            usize       *split_slots     = nullptr;
            usize        split_slots_cap = 0;

            i32 level = 0;
            while (cur_tris.len > 0 && !bm.oom) {
                usize n_cur = cur_tris.len / 3;
                BfsOrder *order = &levels[level];
                order->split = sys_alloc(n_cur * sizeof(bool));
                if (!order->split) { bm.oom = true; break; }
                order->next_face = bm.tris.len / 3;
                mixed_depths = order->next_face != 0;
                bool force_stop = (level >= DISP_MAX_DEPTH);

                if (n_cur < 4096) {
                    // Advance small ramp-up levels serially so tiny meshes quickly reach parallel width
                    next_tris.len = 0;
                    next_fi.len   = 0;
                    const i32 *ct = cur_tris.data;
                    for (usize i = 0; i < n_cur; ++i) {
                        i32 v0 = ct[3 * i + 0], v1 = ct[3 * i + 1], v2 = ct[3 * i + 2];
                        Float d01 = PBRT_F(0.0), d12 = PBRT_F(0.0), d20 = PBRT_F(0.0);
                        order->split[i] = false;
                        bool done_tri = force_stop;
                        if (!done_tri) {
                            d01 = dist_fn(bm.p + (usize)v0 * 3, bm.p + (usize)v1 * 3, ctx);
                            d12 = dist_fn(bm.p + (usize)v1 * 3, bm.p + (usize)v2 * 3, ctx);
                            d20 = dist_fn(bm.p + (usize)v2 * 3, bm.p + (usize)v0 * 3, ctx);
                            done_tri = (!cf_isfinite(d01) || !cf_isfinite(d12) || !cf_isfinite(d20) ||
                                        (d01 < max_dist && d12 < max_dist && d20 < max_dist));
                        }
                        if (done_tri) {
                            if (!i32vec_push3(&bm.tris, v0, v1, v2) ||
                                (has_fi && !i32vec_push(&bm.tfi, cur_fi.data[i]))) {
                                bm.oom = true;
                                break;
                            }
                            continue;
                        }
                        i32 e0, e1, e2;
                        Float dmax;
                        if (d01 > d12) {
                            if (d01 > d20) { e0 = v0; e1 = v1; e2 = v2; dmax = d01; }
                            else           { e0 = v2; e1 = v0; e2 = v1; dmax = d20; }
                        } else {
                            if (d12 > d20) { e0 = v1; e1 = v2; e2 = v0; dmax = d12; }
                            else           { e0 = v2; e1 = v0; e2 = v1; dmax = d20; }
                        }
                        const Float *pe0 = bm.p + (usize)e0 * 3;
                        const Float *pe1 = bm.p + (usize)e1 * 3;
                        if (!disp_shortens(pe0, pe1, dmax, dist_fn, ctx)) {
                            if (!i32vec_push3(&bm.tris, v0, v1, v2) ||
                                (has_fi && !i32vec_push(&bm.tfi, cur_fi.data[i]))) {
                                bm.oom = true;
                                break;
                            }
                            continue;
                        }
                        order->split[i] = true;
                        i32 vmid = -1;
                        bool inserted = false;
                        if (!emap_find_or_insert(&emap, e0, e1, (i32)bm.v_len, &vmid, &inserted)) {
                            bm.oom = true;
                            break;
                        }
                        if (inserted) {
                            vmid = disp_add_midpoint(&bm, e0, e1);
                            if (vmid < 0) break;
                        }
                        if (!i32vec_push3(&next_tris, e0, vmid, e2) ||
                            !i32vec_push3(&next_tris, vmid, e1, e2)) {
                            bm.oom = true;
                            break;
                        }
                        if (has_fi) {
                            i32 fi = cur_fi.data[i];
                            if (!i32vec_push(&next_fi, fi) || !i32vec_push(&next_fi, fi)) {
                                bm.oom = true;
                                break;
                            }
                        }
                    }
                    I32Vec tmp_t = cur_tris; cur_tris = next_tris; next_tris = tmp_t;
                    if (has_fi) { I32Vec tmp_f = cur_fi; cur_fi = next_fi; next_fi = tmp_f; }
                    ++level;
                    continue;
                }

                // Parallel BFS level step
                i32 n_chunks = i32_min(256, i32_max(sys_parallel_nthreads() * 4, (i32)(n_cur / 4096)));
                usize chunk_start[257];
                usize chunk_done[256];
                usize chunk_split[256];
                usize done_off[256];
                usize split_off[256];
                usize new_vert_off[256];
                BfsNewEdgeVec chunk_new_edges[256];
                memset(chunk_new_edges, 0, (usize)n_chunks * sizeof(BfsNewEdgeVec));

                for (i32 ch = 0; ch <= n_chunks; ++ch)
                    chunk_start[ch] = (n_cur * (usize)ch) / (usize)n_chunks;

                if (n_cur > splits_cap) {
                    BfsSplitTri *ns = (BfsSplitTri *)sys_realloc(splits, n_cur * sizeof(BfsSplitTri));
                    if (!ns) { bm.oom = true; break; }
                    splits     = ns;
                    splits_cap = n_cur;
                }

                BfsLevelCtx lctx = {};
                lctx.chunk_start     = chunk_start;
                lctx.cur_tris        = cur_tris.data;
                lctx.cur_fi          = has_fi ? cur_fi.data : nullptr;
                lctx.pts             = bm.p;
                lctx.split_flags     = order->split;
                lctx.splits          = splits;
                lctx.chunk_done      = chunk_done;
                lctx.chunk_split     = chunk_split;
                lctx.dist_fn         = dist_fn;
                lctx.user_ctx        = ctx;
                lctx.max_dist        = max_dist;
                lctx.force_stop      = force_stop;
                lctx.done_off        = done_off;
                lctx.emap            = &emap;
                lctx.chunk_new_edges = chunk_new_edges;
                lctx.new_vert_off    = new_vert_off;
                lctx.split_off       = split_off;

                // Step 1: Parallel classify & longest-edge selection
                sys_parallel_for(0, n_chunks, 1, bfs_classify_worker, &lctx);

                usize total_done = 0, total_split = 0;
                for (i32 ch = 0; ch < n_chunks; ++ch) {
                    done_off[ch]  = total_done;
                    split_off[ch] = total_split;
                    total_done  += chunk_done[ch];
                    total_split += chunk_split[ch];
                }

                // Step 2: Parallel emit finished triangles
                if (total_done > 0) {
                    usize base_out = bm.tris.len;
                    if (!i32vec_reserve(&bm.tris, base_out + 3 * total_done)) {
                        bm.oom = true;
                        break;
                    }
                    bm.tris.len  = base_out + 3 * total_done;
                    lctx.out_tris = bm.tris.data + base_out;
                    if (has_fi) {
                        usize base_fi = bm.tfi.len;
                        if (!i32vec_reserve(&bm.tfi, base_fi + total_done)) {
                            bm.oom = true;
                            break;
                        }
                        bm.tfi.len  = base_fi + total_done;
                        lctx.out_fi = bm.tfi.data + base_fi;
                    }
                    sys_parallel_for(0, n_chunks, 1, bfs_emit_done_worker, &lctx);
                }

                if (total_split == 0)
                    break;

                // Step 3a: Lock-free parallel edge claim
                if (!emap_ensure_capacity(&emap, total_split)) {
                    bm.oom = true;
                    break;
                }
                if (n_cur > split_slots_cap) {
                    usize *nss = (usize *)sys_realloc(split_slots, n_cur * sizeof(usize));
                    if (!nss) { bm.oom = true; break; }
                    split_slots     = nss;
                    split_slots_cap = n_cur;
                }
                lctx.split_slots = split_slots;
                atomic_store_explicit(&lctx.oom, false, memory_order_relaxed);
                sys_parallel_for(0, n_chunks, 1, bfs_claim_worker, &lctx);

                if (atomic_load_explicit(&lctx.oom, memory_order_relaxed)) {
                    for (i32 ch = 0; ch < n_chunks; ++ch) sys_free(chunk_new_edges[ch].data);
                    bm.oom = true;
                    break;
                }

                // Step 3b: Prefix sum new vertices & compute midpoints in parallel
                usize total_new_verts = 0;
                for (i32 ch = 0; ch < n_chunks; ++ch) {
                    new_vert_off[ch] = total_new_verts;
                    total_new_verts += chunk_new_edges[ch].len;
                }
                emap.count += total_new_verts;
                usize base_vert = bm.v_len;
                if (!disp_reserve_verts(&bm, base_vert + total_new_verts)) {
                    for (i32 ch = 0; ch < n_chunks; ++ch) sys_free(chunk_new_edges[ch].data);
                    bm.oom = true;
                    break;
                }
                bm.v_len       = base_vert + total_new_verts;
                lctx.base_vert = base_vert;
                lctx.p_data    = bm.p;
                lctx.n_data    = bm.n;
                lctx.uv_data   = bm.uv;
                if (total_new_verts > 0)
                    sys_parallel_for(0, n_chunks, 1, bfs_midpoint_worker, &lctx);
                for (i32 ch = 0; ch < n_chunks; ++ch)
                    sys_free(chunk_new_edges[ch].data);

                // Step 4: Parallel emit child triangles into next_tris
                if (!i32vec_reserve(&next_tris, 6 * total_split) ||
                    (has_fi && !i32vec_reserve(&next_fi, 2 * total_split))) {
                    bm.oom = true;
                    break;
                }
                next_tris.len  = 6 * total_split;
                lctx.next_tris = next_tris.data;
                if (has_fi) {
                    next_fi.len  = 2 * total_split;
                    lctx.next_fi = next_fi.data;
                } else {
                    lctx.next_fi = nullptr;
                }
                sys_parallel_for(0, n_chunks, 1, bfs_emit_children_worker, &lctx);

                I32Vec tmp_t = cur_tris; cur_tris = next_tris; next_tris = tmp_t;
                if (has_fi) { I32Vec tmp_f = cur_fi; cur_fi = next_fi; next_fi = tmp_f; }
                ++level;
            }

            sys_free(splits);
            sys_free(split_slots);
            sys_free(cur_tris.data);
            sys_free(next_tris.data);
            sys_free(cur_fi.data);
            sys_free(next_fi.data);
        }
    }

    sys_free(old_tris);
    sys_free(old_fi);
    emap_free(&emap);

    if (!bm.oom && mixed_depths)
        bm.oom = !bfs_order_leaves(levels, &bm, n_old_tris);
    for (usize i = 0; i < ARRAY_LEN(levels); ++i)
        sys_free(levels[i].split);

    if (bm.oom) {
        sys_free(bm.p);
        sys_free(bm.n);
        sys_free(bm.uv);
        sys_free(bm.tris.data);
        sys_free(bm.tfi.data);
        return false;
    }

    out->p                = bm.p;
    out->n                = bm.n;
    out->uv               = bm.uv;
    out->n_verts          = (i32)bm.v_len;
    out->tri_indices      = bm.tris.len > 0 ? bm.tris.data : nullptr;
    out->n_tris           = (i32)(bm.tris.len / 3);
    out->tri_face_indices = (has_fi && bm.tfi.len > 0) ? bm.tfi.data : nullptr;
    if (!out->tri_indices)      sys_free(bm.tris.data);
    if (!out->tri_face_indices) sys_free(bm.tfi.data);

    // Apply user displacement callback
    if (disp_fn)
        disp_fn(out->p, out->n, out->uv, out->n_verts, ctx);

    // Recompute smooth vertex normals on displaced surface
    c_triquad_compute_normals(out);
    return true;
}
