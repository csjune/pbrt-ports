/*
 * scene/scene.c — Zero-CRT C23 PBRT-v4 Scene Builder, Parallel Asset Loader,
 * Parallel BFS Displace, 2-Level TLAS/BLAS Instancing & Integrator Query Helpers.
 *
 * Implements full PBRT-v4 scene semantics matching pbrt-v4 & pbrt-ll parity across
 * all 19 benchmark scenes (CameraWorld precision shift, all 13 textures & 13 materials,
 * all 9 lights + LightBVH, all 5 media, all shapes + parallel BFS Displace + curves +
 * LoopSubdiv + TLAS/BLAS instancing, deduplicated parallel asset preloading).
 */
#include "scene/scene.h"
#include "scene/number.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Small Containers, Arena Helpers, String Hash Map & Deadlock-Free Parallel Runner
 * ============================================================================ */

#define SCENE_VEC_GROW(ptr, len, cap, add, T)                                     \
    do {                                                                          \
        usize _need = (usize)(len) + (usize)(add);                                \
        if (_need > (usize)(cap)) {                                               \
            usize _nc = (cap) ? (usize)(cap) * 2u : 16u;                          \
            while (_nc < _need) _nc *= 2u;                                        \
            T *_np = (T *)sys_realloc((ptr), _nc * sizeof(T));                    \
            if (!_np) return false;                                               \
            (ptr) = _np;                                                          \
            (cap) = (i32)_nc;                                                     \
        }                                                                         \
    } while (0)

#define SCENE_VEC_GROW_VOID(ptr, len, cap, add, T)                                \
    do {                                                                          \
        usize _need = (usize)(len) + (usize)(add);                                \
        if (_need > (usize)(cap)) {                                               \
            usize _nc = (cap) ? (usize)(cap) * 2u : 16u;                          \
            while (_nc < _need) _nc *= 2u;                                        \
            T *_np = (T *)sys_realloc((ptr), _nc * sizeof(T));                    \
            if (!_np) return;                                                     \
            (ptr) = _np;                                                          \
            (cap) = (i32)_nc;                                                     \
        }                                                                         \
    } while (0)

static u64 str_fnv1a64(const char *s) {
    u64 h = 14695981039346656037ULL;
    if (!s) return h;
    for (const u8 *p = (const u8 *)s; *p; ++p) {
        h ^= (u64)(*p);
        h *= 1099511628211ULL;
    }
    return h;
}

static bool ascii_streq_ci(const char *a, const char *b) {
    if (!a || !b) return false;
    while (*a && *b) {
        char ca = *a++, cb = *b++;
        if (ca >= 'A' && ca <= 'Z') ca = (char)(ca + ('a' - 'A'));
        if (cb >= 'A' && cb <= 'Z') cb = (char)(cb + ('a' - 'A'));
        if (ca != cb) return false;
    }
    return *a == '\0' && *b == '\0';
}

static char *arena_strdup(SysArena *a, const char *s) {
    if (!s) return nullptr;
    usize n = strlen(s);
    char *dst = (char *)sys_arena_alloc(a, n + 1u, 1u);
    if (!dst) return nullptr;
    memcpy(dst, s, n + 1u);
    return dst;
}

/* Open-addressing string -> i32 hash map (keys owned by caller / arena). */
typedef struct StrIntEntry {
    const char *key;
    u64         hash;
    i32         val;
} StrIntEntry;

typedef struct StrIntMap {
    StrIntEntry *slots;
    u32          cap;
    u32          count;
} StrIntMap;

static void simap_init(StrIntMap *m, u32 initial_cap) {
    memset(m, 0, sizeof(*m));
    u32 c = initial_cap >= 16u ? pbrt_round_up_pow2(initial_cap) : 32u;
    m->slots = (StrIntEntry *)sys_alloc_zero((usize)c * sizeof(StrIntEntry));
    m->cap   = m->slots ? c : 0u;
}

static void simap_destroy(StrIntMap *m) {
    sys_free(m->slots);
    memset(m, 0, sizeof(*m));
}

static bool simap_rehash(StrIntMap *m, u32 new_cap) {
    StrIntEntry *ns = (StrIntEntry *)sys_alloc_zero((usize)new_cap * sizeof(StrIntEntry));
    if (!ns) return false;
    u32 mask = new_cap - 1u;
    for (u32 i = 0; i < m->cap; ++i) {
        if (!m->slots[i].key) continue;
        u32 pos = (u32)m->slots[i].hash & mask;
        while (ns[pos].key) pos = (pos + 1u) & mask;
        ns[pos] = m->slots[i];
    }
    sys_free(m->slots);
    m->slots = ns;
    m->cap   = new_cap;
    return true;
}

static i32 simap_find(const StrIntMap *m, const char *key) {
    if (!m || !m->slots || m->cap == 0u || !key) return -1;
    u64 h = str_fnv1a64(key);
    u32 mask = m->cap - 1u;
    u32 pos = (u32)h & mask;
    for (;;) {
        const StrIntEntry *e = &m->slots[pos];
        if (!e->key) return -1;
        if (e->hash == h && strcmp(e->key, key) == 0) return e->val;
        pos = (pos + 1u) & mask;
    }
}

static bool simap_upsert(StrIntMap *m, const char *key, i32 val) {
    if (!m || !key) return false;
    if (m->cap == 0u) {
        simap_init(m, 32u);
        if (m->cap == 0u) return false;
    }
    if ((m->count + 1u) * 2u > m->cap) {
        if (!simap_rehash(m, m->cap * 2u)) return false;
    }
    u64 h = str_fnv1a64(key);
    u32 mask = m->cap - 1u;
    u32 pos = (u32)h & mask;
    for (;;) {
        StrIntEntry *e = &m->slots[pos];
        if (!e->key) {
            e->key  = key;
            e->hash = h;
            e->val  = val;
            ++m->count;
            return true;
        }
        if (e->hash == h && strcmp(e->key, key) == 0) {
            e->val = val;
            return true;
        }
        pos = (pos + 1u) & mask;
    }
}

/*
 * Bounded outer parallel runner reusing the persistent worker pool via sys_parallel_for.
 * Inner sys_parallel_for calls (mipmap downsample, PLY decode, BLAS build) detect that the
 * pool is already active and execute serially without spawning extra threads or oversubscribing.
 */
typedef struct OuterParPoolCtx {
    void (*fn)(i64 idx, void *user);
    void  *user;
} OuterParPoolCtx;

static void outer_par_pool_trampoline(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    OuterParPoolCtx *c = (OuterParPoolCtx *)raw;
    for (i64 idx = s; idx < e; ++idx)
        c->fn(idx, c->user);
}

static void run_outer_parallel(i64 count, void (*fn)(i64 idx, void *user), void *user) {
    if (count <= 0 || !fn) return;
    if (count == 1 || sys_parallel_nthreads() <= 1) {
        for (i64 i = 0; i < count; ++i) fn(i, user);
        return;
    }
    OuterParPoolCtx ctx = { fn, user };
    sys_parallel_for(0, count, 1, outer_par_pool_trampoline, &ctx);
}

/* ============================================================================
 * 2. Parameter List Deep-Copy & Path / Encoding / SPD Helpers
 * ============================================================================ */

static bool copy_parsed_param_into(SysArena *a, const PbrtParsedParam *src,
                                   PbrtParsedParam *dst, bool force_may_be_unused) {
    *dst = *src;
    dst->used = false;
    if (force_may_be_unused) dst->may_be_unused = true;
    dst->name     = arena_strdup(a, src->name);
    dst->raw_type = arena_strdup(a, src->raw_type);
    if (!dst->name) return false;
    dst->values.raw = nullptr;

    if (src->count == 0u || !src->values.raw) return true;

    switch (src->val_kind) {
    case PBRT_VAL_FLOAT: {
        usize bytes = (usize)src->count * sizeof(Float);
        Float *buf = (Float *)sys_arena_alloc(a, bytes, alignof(Float));
        if (!buf) return false;
        memcpy(buf, src->values.floats, bytes);
        dst->values.floats = buf;
        break;
    }
    case PBRT_VAL_INT: {
        usize bytes = (usize)src->count * sizeof(i32);
        i32 *buf = (i32 *)sys_arena_alloc(a, bytes, alignof(i32));
        if (!buf) return false;
        memcpy(buf, src->values.ints, bytes);
        dst->values.ints = buf;
        break;
    }
    case PBRT_VAL_BOOL: {
        usize bytes = (usize)src->count * sizeof(u8);
        u8 *buf = (u8 *)sys_arena_alloc(a, bytes, 1u);
        if (!buf) return false;
        memcpy(buf, src->values.bools, bytes);
        dst->values.bools = buf;
        break;
    }
    case PBRT_VAL_STRING: {
        usize bytes = (usize)src->count * sizeof(const char *);
        const char **buf = (const char **)sys_arena_alloc(a, bytes, alignof(const char *));
        if (!buf) return false;
        for (u32 i = 0; i < src->count; ++i) {
            buf[i] = src->values.strings[i] ? arena_strdup(a, src->values.strings[i]) : "";
        }
        dst->values.strings = buf;
        break;
    }
    default:
        break;
    }
    return true;
}

static bool clone_merged_param_list(SysArena *a, const PbrtParamList *attr_pl,
                                    const PbrtParamList *pl, PbrtParamList *out) {
    memset(out, 0, sizeof(*out));
    u32 n_attr = (attr_pl && attr_pl->params) ? attr_pl->count : 0u;
    u32 n_pl   = (pl && pl->params) ? pl->count : 0u;
    u32 total  = n_attr + n_pl;
    if (total == 0u) return true;

    PbrtParsedParam *arr = (PbrtParsedParam *)sys_arena_alloc(
        a, (usize)total * sizeof(PbrtParsedParam), alignof(PbrtParsedParam));
    if (!arr) return false;

    for (u32 i = 0; i < n_attr; ++i) {
        if (!copy_parsed_param_into(a, &attr_pl->params[i], &arr[i], true))
            return false;
    }
    for (u32 i = 0; i < n_pl; ++i) {
        if (!copy_parsed_param_into(a, &pl->params[i], &arr[n_attr + i], false))
            return false;
    }
    out->params = arr;
    out->count  = total;
    out->cap    = total;
    return true;
}

static bool append_attr_params(SysArena *a, PbrtParamList *dst, const PbrtParamList *src) {
    if (!src || src->count == 0u) return true;
    u32 total = dst->count + src->count;
    PbrtParsedParam *arr = (PbrtParsedParam *)sys_arena_alloc(
        a, (usize)total * sizeof(PbrtParsedParam), alignof(PbrtParsedParam));
    if (!arr) return false;
    if (dst->count > 0u && dst->params)
        memcpy(arr, dst->params, (usize)dst->count * sizeof(PbrtParsedParam));
    for (u32 i = 0; i < src->count; ++i) {
        if (!copy_parsed_param_into(a, &src->params[i], &arr[dst->count + i], true))
            return false;
    }
    dst->params = arr;
    dst->count  = total;
    dst->cap    = total;
    return true;
}

/* Resolve relative asset path against root scene dir (pbrt-v4 convention) with fallback to loc dir.
 * Avoids redundant stat/open probes when loc.filename shares root_dir (zero fallback possible). */
static char *resolve_asset_path(const char *root_dir, PbrtFileLoc loc, const char *raw) {
    if (!raw || raw[0] == '\0') return nullptr;
#if !defined(_WIN32)
    char *dir = loc.filename && loc.filename[0] && loc.filename[0] != '<'
                    ? c_path_dirname(loc.filename) : nullptr;
    char *path = c_resolve_scene_path(root_dir, dir, raw);
    sys_free(dir);
    return path;
#else
    if (raw[0] == '/') return c_path_normalize(raw);

    const char *base = (root_dir && root_dir[0]) ? root_dir : ".";
    char *j1 = c_path_join(base, raw);
    if (!j1) return nullptr;
    char *n1 = c_path_normalize(j1);
    sys_free(j1);
    if (!n1) return nullptr;

    if (loc.filename && loc.filename[0] && loc.filename[0] != '<') {
        char *fdir = c_path_dirname(loc.filename);
        if (fdir && !c_streq(fdir, base)) {
            if (!sys_file_exists(n1)) {
                char *j2 = c_path_join(fdir, raw);
                sys_free(fdir);
                if (j2) {
                    char *n2 = c_path_normalize(j2);
                    sys_free(j2);
                    if (n2 && sys_file_exists(n2)) {
                        sys_free(n1);
                        return n2;
                    }
                    sys_free(n2);
                }
                return n1;
            }
        }
        sys_free(fdir);
    }
    return n1;
#endif
}

static bool path_is_exr(const char *path) {
    if (!path) return false;
    usize n = strlen(path);
    if (n < 4u) return false;
    return ascii_streq_ci(path + n - 4u, ".exr");
}

static void parse_encoding_str(const char *s, CImgEncoding *out_enc, Float *out_gamma) {
    *out_enc   = CIMG_ENC_AUTO;
    *out_gamma = PBRT_F(1.0);
    if (!s || s[0] == '\0') return;
    if (ascii_streq_ci(s, "srgb")) {
        *out_enc = CIMG_ENC_SRGB;
    } else if (ascii_streq_ci(s, "linear")) {
        *out_enc = CIMG_ENC_LINEAR;
    } else if (strncmp(s, "gamma ", 6) == 0 || strncmp(s, "Gamma ", 6) == 0) {
        f64 value;
        if (!pbrt_parse_number(s + 6, strlen(s + 6), false, true, &value))
            value = c_strtod(s + 6, nullptr);
        Float g = (Float)value;
        if (cf_isfinite(g) && g > PBRT_F(0.0)) {
            *out_enc   = CIMG_ENC_GAMMA;
            *out_gamma = g;
        }
    }
}

static PbrtFilterMode parse_tex_filter_mode(const char *s, bool disable_filtering) {
    if (s && (ascii_streq_ci(s, "point") || ascii_streq_ci(s, "nearest")))
        return PBRT_FILTER_POINT;
    if (disable_filtering) return PBRT_FILTER_BILINEAR;
    if (!s || s[0] == '\0' || ascii_streq_ci(s, "bilinear")) return PBRT_FILTER_BILINEAR;
    if (ascii_streq_ci(s, "trilinear")) return PBRT_FILTER_TRILINEAR;
    if (ascii_streq_ci(s, "ewa"))       return PBRT_FILTER_EWA;
    return PBRT_FILTER_BILINEAR;
}

static PbrtWrapMode parse_tex_wrap_mode(const char *s) {
    if (!s || s[0] == '\0' || ascii_streq_ci(s, "repeat")) return PBRT_WRAP_REPEAT;
    if (ascii_streq_ci(s, "black"))      return PBRT_WRAP_BLACK;
    if (ascii_streq_ci(s, "clamp"))      return PBRT_WRAP_CLAMP;
    if (ascii_streq_ci(s, "octahedral")) return PBRT_WRAP_OCTAHEDRAL;
    return PBRT_WRAP_REPEAT;
}

static bool parse_spd_file(const char *resolved_path, Float **out_pairs, i32 *out_nfloats) {
    *out_pairs   = nullptr;
    *out_nfloats = 0;
    if (!resolved_path) return false;
    usize sz = 0;
    u8 *buf = sys_read_entire_file(resolved_path, &sz);
    if (!buf || sz == 0) {
        sys_free(buf);
        return false;
    }

    Float *vals = nullptr;
    usize n = 0, cap = 0;
    usize pos = 0;
    while (pos < sz) {
        while (pos < sz && (buf[pos] == ' ' || buf[pos] == '\t' || buf[pos] == '\r' || buf[pos] == '\n'))
            ++pos;
        if (pos >= sz) break;
        if (buf[pos] == '#') {
            while (pos < sz && buf[pos] != '\n') ++pos;
            continue;
        }
        usize start = pos;
        while (pos < sz && buf[pos] != ' ' && buf[pos] != '\t' && buf[pos] != '\r' &&
               buf[pos] != '\n' && buf[pos] != '#')
            ++pos;
        Float fv = PBRT_F(0.0);
        if (pbrt_lex_parse_f32((const char *)(buf + start), pos - start, &fv)) {
            if (n >= INT32_MAX) { sys_free(vals); sys_free(buf); return false; }
            if (n >= cap) {
                usize nc = cap ? cap * 2 : 64;
                Float *nv = (Float *)sys_realloc(vals, nc * sizeof(Float));
                if (!nv) { sys_free(vals); sys_free(buf); return false; }
                vals = nv;
                cap  = nc;
            }
            vals[n++] = fv;
        }
    }
    sys_free(buf);
    if (n < 2 || (n & 1) != 0) {
        sys_free(vals);
        return false;
    }
    *out_pairs   = vals;
    *out_nfloats = (i32)n;
    return true;
}

/* v4 constructs the Transform before transposing the input. Inverting
 * the transposed matrix instead rounds camera origins differently. */
static Transform xf_from_pbrt_m16(const Float tr[16], bool in_world) {
    Mat4 raw;
    memcpy(raw.m, tr, sizeof(raw.m));
    Mat4 inv;
    if (!mat4_inverse(raw, &inv)) {
        if (!in_world) return (Transform){};
        inv = mat4_identity();
    }
    return xf_from_pair(mat4_transpose(raw), mat4_transpose(inv));
}

static bool xf_equal(const Transform *a, const Transform *b) {
    return memcmp(&a->m, &b->m, sizeof(Mat4)) == 0;
}

static bool cimage_has_bad_pixels(const CImage *img) {
    if (!img || img->width <= 0 || img->height <= 0 || !img->pixels_f32) return false;
    usize n = (usize)img->width * (usize)img->height * (usize)img->n_channels;
    for (usize i = 0; i < n; ++i) {
        if (!cf_isfinite(img->pixels_f32[i])) return true;
    }
    return false;
}

/* ============================================================================
 * 3. Deferred Asset Caches & Builder Data Structures
 * ============================================================================ */

typedef struct RawImgEntry {
    char        *path;
    CImgEncoding enc;
    Float          gamma;
    bool         is_exr;
    bool         keep_for_light;
    PbrtFileLoc  emission_loc; /* first Shape requiring this image as a distribution */
    CImage       img;
    bool         loaded;
    i32          scene_img_idx; /* index in PbrtScene::owned_light_images, or -1 */
} RawImgEntry;

typedef struct MipmapCacheEntry {
    i32            raw_img_id;
    PbrtFilterMode filter;
    PbrtWrapMode   wrap;
    Float            max_aniso;
    PbrtMIPMap     mm;
    bool           normal_map;
    bool           ok;
    i32            store_mm_id;
} MipmapCacheEntry;

typedef struct PtexCacheEntry {
    char         *path;
    CPtexTexture *ptx;
    i32           store_ptex_id;
} PtexCacheEntry;

typedef struct PlyCacheEntry {
    char        *path;
    PbrtFileLoc  loc; /* first Shape using this mesh */
    CTriQuadMesh mesh;
    bool         loaded;
    i32          refcount;
} PlyCacheEntry;

typedef struct NvdbCacheEntry {
    char         *path;
    char         *grid_name;
    CNanoVdbGrid *grid;
} NvdbCacheEntry;

typedef struct BsdfCacheEntry {
    char             *path;
    MeasuredBxDFData *data;
    bool              ownership_taken;
} BsdfCacheEntry;

typedef struct NamedSpecTexIds {
    i32 id[3]; /* indexed by PbrtRGBSpecType: ALBEDO, UNBOUNDED, ILLUMINANT */
} NamedSpecTexIds;

typedef struct PendingTex {
    const char          *name;
    bool                 is_spectrum;
    i32                  float_id;
    const char          *texname;
    PbrtParamList        params;
    Transform            render_from_tex;
    const RGBColorSpace *cs;
    PbrtFileLoc          loc;
    i32                  mm_cache_id;
    i32                  ptex_cache_id;
} PendingTex;

typedef struct PendingMat {
    const char          *named_key; /* nullptr for anonymous Material */
    const char          *type_name;
    PbrtParamList        params;
    const RGBColorSpace *cs;
    PbrtFileLoc          loc;
    i32                  normal_mm_cache_id;
    i32                  bsdf_cache_id;
} PendingMat;

typedef struct PendingMed {
    const char          *name;
    const char          *type_name;
    PbrtParamList        params;
    Transform            render_from_med;
    const RGBColorSpace *cs;
    PbrtFileLoc          loc;
    i32                  nvdb_dens_id;
    i32                  nvdb_temp_id;
} PendingMed;

typedef struct PendingLight {
    const char          *name;
    PbrtParamList        params;
    Transform            render_from_light;
    const RGBColorSpace *cs;
    const char          *outside_med;
    PbrtFileLoc          loc;
    i32                  raw_img_id;
} PendingLight;

typedef struct PendingAreaLight {
    const char          *name;
    PbrtParamList        params;
    const RGBColorSpace *cs;
    PbrtFileLoc          loc;
    i32                  raw_img_id;
} PendingAreaLight;

typedef enum PendingShapeKind : u8 {
    PSHAPE_PLYMESH  = 0,
    PSHAPE_TRIMESH  = 1,
    PSHAPE_BLPMESH  = 2,
    PSHAPE_SPHERE   = 3,
    PSHAPE_CYLINDER = 4,
    PSHAPE_DISK     = 5,
    PSHAPE_CURVE    = 6,
} PendingShapeKind;

typedef struct PendingShape {
    PendingShapeKind       kind;
    bool                   reverse_orientation;
    bool                   has_const_alpha;
    i32                    mat_pending_idx; /* >= 0 for anonymous Material, -1 for NamedMaterial */
    const char            *named_mat;
    i32                    area_light_idx;  /* -1 if none */
    const char            *inside_med;
    const char            *outside_med;
    const char            *alpha_tex_name;
    Float                    const_alpha;
    PbrtFileLoc            loc;
    Transform              render_from_obj;

    /* Kind-specific payload (union avoids carrying all analytic/mesh structs per shape) */
    union {
        struct {
            i32         ply_cache_id;
            const char *disp_tex_name;
            Float         edge_length;
        } ply;
        PbrtTriangleMesh *trimesh;
        struct {
            PbrtBilinearPatchMesh *mesh;
            i32                    emiss_raw_img_id;
        } blp;
        PbrtSphere   sphere;
        PbrtCylinder cylinder;
        PbrtDisk     disk;
        struct {
            u32 offset;
            u32 count;
        } curve;
    } u;
} PendingShape;

typedef struct PendingProto {
    const char   *name;
    PendingShape *shapes;
    i32           n_shapes;
    i32           cap_shapes;
    struct PendingInstance *children;
    i32           n_children, cap_children;
    PbrtBVH      *blas;
} PendingProto;

typedef struct PendingInstance {
    i32                   proto_idx;
    Transform             render_from_obj;
    PbrtAnimatedTransform anim_render_from_obj;
    bool                  is_animated;
} PendingInstance;

typedef struct CoordSysEntry {
    Transform ctm[2];
} CoordSysEntry;

typedef struct GraphicsState {
    Transform            ctm[2];
    u8                   active_xform_bits;
    Float                  xform_start_time;
    Float                  xform_end_time;
    bool                 reverse_orientation;
    const RGBColorSpace *color_space;
    i32                  current_mat_idx;
    const char          *current_mat_name;
    const char          *current_inside_med;
    const char          *current_outside_med;
    const char          *area_light_name;
    PbrtParamList        area_light_params;
    const RGBColorSpace *area_light_cs;
    PbrtFileLoc          area_light_loc;
    PbrtParamList        attr_shape;
    PbrtParamList        attr_light;
    PbrtParamList        attr_material;
    PbrtParamList        attr_medium;
    PbrtParamList        attr_texture;
} GraphicsState;

typedef struct StateStackEntry {
    GraphicsState state;
    i32           active_proto;
    char          kind; /* 'a' = AttributeBegin, 't' = TransformBegin, 'o' = ObjectBegin, 'i' = Import */
} StateStackEntry;

typedef struct SceneBuilder {
    SysArena         arena;
    char            *root_dir;
    PbrtSceneOptions opts;
    bool             had_error;
    PbrtParseError   err;
    PbrtParserTarget target;

    /* Runtime option overrides (set from opts & Option directives) */
    PbrtRenderCoordSys render_cs;
    Float              displacement_edge_scale;
    bool             disable_pixel_jitter;
    bool             disable_wavelength_jitter;
    bool             disable_texture_filtering;
    bool             disable_image_textures;
    bool             force_diffuse;
    bool             use_wavefront;
    i32              seed;
    bool             has_option_seed;

    /* Coordinate system & GraphicsState stack */
    GraphicsState    gs;
    StateStackEntry *stack;
    i32              n_stack;
    i32              cap_stack;

    Transform        render_from_world;
    Transform        world_from_render;

    StrIntMap        coord_sys_map;
    CoordSysEntry   *coord_sys_list;
    i32              n_coord_sys;
    i32              cap_coord_sys;

    /* Options-block entities */
    const char          *filter_name;
    PbrtParamList        filter_params;
    const char          *film_name;
    PbrtParamList        film_params;
    PbrtFileLoc          film_loc;
    const RGBColorSpace *film_cs;
    const char          *camera_name;
    PbrtParamList        camera_params;
    const RGBColorSpace *camera_cs;
    Transform            cam_world_from_cam[2];
    Float                  cam_t0, cam_t1;
    const char          *cam_medium_name;
    PbrtFileLoc          cam_loc;
    const char          *camera_transform_error;
    bool                 in_world;
    PbrtAccelOptions     accelerator;
    const char          *sampler_name;
    PbrtFileLoc          sampler_loc;
    PbrtParamList        sampler_params;
    const char          *integrator_name;
    PbrtParamList        integrator_params;
    PbrtFileLoc          integrator_loc;

    /* Deduplicated asset caches */
    StrIntMap         raw_img_map;
    RawImgEntry      *raw_imgs;
    i32               n_raw_imgs, cap_raw_imgs;

    StrIntMap         mm_cache_map;
    MipmapCacheEntry *mm_cache;
    i32               n_mm_cache, cap_mm_cache;

    StrIntMap         ptex_cache_map;
    PtexCacheEntry   *ptex_cache;
    i32               n_ptex_cache, cap_ptex_cache;

    StrIntMap         ply_cache_map;
    PlyCacheEntry    *ply_cache;
    i32               n_ply_cache, cap_ply_cache;

    StrIntMap         nvdb_cache_map;
    NvdbCacheEntry   *nvdb_cache;
    i32               n_nvdb_cache, cap_nvdb_cache;

    StrIntMap         bsdf_cache_map;
    BsdfCacheEntry   *bsdf_cache;
    i32               n_bsdf_cache, cap_bsdf_cache;

    /* Pending world entities */
    PendingTex       *texs;
    i32               n_texs, cap_texs;

    PendingMat       *mats;
    i32               n_mats, cap_mats;

    PendingMed       *meds;
    i32               n_meds, cap_meds;

    PendingLight     *lights;
    i32               n_lights, cap_lights;

    PendingAreaLight *area_lights;
    i32               n_area_lights, cap_area_lights;

    PendingShape     *world_shapes;
    i32               n_world_shapes, cap_world_shapes;

    /* Flat mmap-backed curve pool (eliminates millions of small slab allocs on hair/fur) */
    PbrtCurve        *pending_curves;
    u32               n_pending_curves, cap_pending_curves;

    StrIntMap         proto_map;
    PendingProto     *protos;
    i32               n_protos, cap_protos;
    i32               active_proto; /* -1 when outside ObjectBegin */

    PendingInstance  *instances;
    i32               n_instances, cap_instances;

    /* Phase 2 lookup maps */
    StrIntMap         float_tex_map;
    u8               *area_alpha;
    StrIntMap         spec_tex_map;
    NamedSpecTexIds  *spec_tex_ids;
    i32               n_spec_tex_ids, cap_spec_tex_ids;
    StrIntMap         named_mat_map;
    i32              *pending_mat_to_id;
    StrIntMap         named_med_map;

    /* Intern cache for PbrtFileLoc.filename so Phase 2 never dereferences freed parser paths */
    const char       *last_loc_interned;
} SceneBuilder;

static PbrtFileLoc builder_intern_loc(SceneBuilder *b, PbrtFileLoc loc) {
    if (!loc.filename || !loc.filename[0]) return loc;
    if (b->last_loc_interned &&
        (loc.filename == b->last_loc_interned || c_streq(loc.filename, b->last_loc_interned))) {
        loc.filename = b->last_loc_interned;
        return loc;
    }
    const char *dup = arena_strdup(&b->arena, loc.filename);
    if (dup) {
        b->last_loc_interned = dup;
        loc.filename         = dup;
    } else {
        loc.filename = nullptr;
    }
    return loc;
}

static void builder_set_err(SceneBuilder *b, PbrtFileLoc loc, const char *fmt, ...)
    __attribute__((format(printf, 3, 4)));

static void builder_set_err(SceneBuilder *b, PbrtFileLoc loc, const char *fmt, ...) {
    b->had_error = true;
    if (b->err.has_error) return;
    b->err.has_error = true;
    pbrt_parse_error_set_loc(&b->err, loc);
    va_list ap;
    va_start(ap, fmt);
    (void)c_vsnprintf(b->err.message, sizeof(b->err.message), fmt, ap);
    va_end(ap);
}

static void builder_warn(const SceneBuilder *b, PbrtFileLoc loc, const char *fmt, ...)
    __attribute__((format(printf, 3, 4)));

static void builder_warn(const SceneBuilder *b, PbrtFileLoc loc, const char *fmt, ...) {
    if (b->opts.quiet) return;
    char msg[512];
    va_list ap;
    va_start(ap, fmt);
    (void)c_vsnprintf(msg, sizeof(msg), fmt, ap);
    va_end(ap);
    if (loc.filename)
        c_eprintf("warning: %s:%u:%u: %s\n", loc.filename, loc.line, loc.column, msg);
    else
        c_eprintf("warning: %s\n", msg);
}

/* ============================================================================
 * 4. Asset Cache Registration (Phase 1 Deduplication)
 * ============================================================================ */

static i32 cache_reg_raw_img(SceneBuilder *b, const char *raw_path, PbrtFileLoc loc,
                             CImgEncoding enc, Float gamma, bool keep_for_light) {
    char *resolved = resolve_asset_path(b->root_dir, loc, raw_path);
    if (!resolved) return -1;

    char key[4200];
    FloatBits g = enc == CIMG_ENC_GAMMA ? Float_to_bits(gamma) : 0;
    (void)c_snprintf(key, sizeof(key), "%s|%d|%llx", resolved, (i32)enc, (unsigned long long)g);

    i32 existing = simap_find(&b->raw_img_map, key);
    if (existing >= 0) {
        sys_free(resolved);
        if (keep_for_light) b->raw_imgs[existing].keep_for_light = true;
        return existing;
    }

    if (b->n_raw_imgs >= b->cap_raw_imgs) {
        i32 nc = b->cap_raw_imgs ? b->cap_raw_imgs * 2 : 32;
        RawImgEntry *np = (RawImgEntry *)sys_realloc(b->raw_imgs, (usize)nc * sizeof(RawImgEntry));
        if (!np) { sys_free(resolved); return -1; }
        b->raw_imgs     = np;
        b->cap_raw_imgs = nc;
    }
    i32 id = b->n_raw_imgs++;
    b->raw_imgs[id] = (RawImgEntry){
        .path           = resolved,
        .enc            = enc,
        .gamma          = gamma,
        .is_exr         = path_is_exr(resolved),
        .keep_for_light = keep_for_light,
        .loaded         = false,
        .scene_img_idx  = -1,
    };
    (void)simap_upsert(&b->raw_img_map, arena_strdup(&b->arena, key), id);
    return id;
}

static i32 cache_reg_mipmap(SceneBuilder *b, const char *raw_path, PbrtFileLoc loc,
                            CImgEncoding enc, Float gamma, PbrtFilterMode filter,
                            PbrtWrapMode wrap, Float max_aniso, bool normal_map) {
    i32 raw_id = cache_reg_raw_img(b, raw_path, loc, enc, gamma, false);
    if (raw_id < 0) return -1;

    char key[128];
    (void)c_snprintf(key, sizeof(key), "%d|%d|%d|%llx|%d", raw_id, (i32)filter,
                     (i32)wrap, (unsigned long long)Float_to_bits(max_aniso), (i32)normal_map);

    i32 existing = simap_find(&b->mm_cache_map, key);
    if (existing >= 0) return existing;

    if (b->n_mm_cache >= b->cap_mm_cache) {
        i32 nc = b->cap_mm_cache ? b->cap_mm_cache * 2 : 32;
        MipmapCacheEntry *np = (MipmapCacheEntry *)sys_realloc(
            b->mm_cache, (usize)nc * sizeof(MipmapCacheEntry));
        if (!np) return -1;
        b->mm_cache     = np;
        b->cap_mm_cache = nc;
    }
    i32 id = b->n_mm_cache++;
    b->mm_cache[id] = (MipmapCacheEntry){
        .raw_img_id  = raw_id,
        .filter      = filter,
        .wrap        = wrap,
        .max_aniso   = max_aniso,
        .normal_map  = normal_map,
        .ok          = false,
        .store_mm_id = -1,
    };
    (void)simap_upsert(&b->mm_cache_map, arena_strdup(&b->arena, key), id);
    return id;
}

static i32 cache_reg_ptex(SceneBuilder *b, const char *raw_path, PbrtFileLoc loc) {
    char *resolved = resolve_asset_path(b->root_dir, loc, raw_path);
    if (!resolved) return -1;
    i32 existing = simap_find(&b->ptex_cache_map, resolved);
    if (existing >= 0) { sys_free(resolved); return existing; }

    if (b->n_ptex_cache >= b->cap_ptex_cache) {
        i32 nc = b->cap_ptex_cache ? b->cap_ptex_cache * 2 : 16;
        PtexCacheEntry *np = (PtexCacheEntry *)sys_realloc(
            b->ptex_cache, (usize)nc * sizeof(PtexCacheEntry));
        if (!np) { sys_free(resolved); return -1; }
        b->ptex_cache     = np;
        b->cap_ptex_cache = nc;
    }
    i32 id = b->n_ptex_cache++;
    b->ptex_cache[id] = (PtexCacheEntry){ .path = resolved, .ptx = nullptr, .store_ptex_id = -1 };
    (void)simap_upsert(&b->ptex_cache_map, resolved, id);
    return id;
}

static i32 cache_reg_ply(SceneBuilder *b, const char *raw_path, PbrtFileLoc loc) {
    char *resolved = resolve_asset_path(b->root_dir, loc, raw_path);
    if (!resolved) return -1;
    i32 existing = simap_find(&b->ply_cache_map, resolved);
    if (existing >= 0) {
        sys_free(resolved);
        b->ply_cache[existing].refcount++;
        return existing;
    }

    if (b->n_ply_cache >= b->cap_ply_cache) {
        i32 nc = b->cap_ply_cache ? b->cap_ply_cache * 2 : 64;
        PlyCacheEntry *np = (PlyCacheEntry *)sys_realloc(
            b->ply_cache, (usize)nc * sizeof(PlyCacheEntry));
        if (!np) { sys_free(resolved); return -1; }
        b->ply_cache     = np;
        b->cap_ply_cache = nc;
    }
    i32 id = b->n_ply_cache;
    if (!simap_upsert(&b->ply_cache_map, resolved, id)) {
        sys_free(resolved);
        return -1;
    }
    b->ply_cache[b->n_ply_cache++] = (PlyCacheEntry){ .path = resolved, .loc = loc, .refcount = 1 };
    return id;
}

static i32 cache_reg_nvdb(SceneBuilder *b, const char *raw_path, const char *grid_name,
                          PbrtFileLoc loc) {
    char *resolved = resolve_asset_path(b->root_dir, loc, raw_path);
    if (!resolved) return -1;
    const char *gn = (grid_name && grid_name[0]) ? grid_name : "density";

    char key[4200];
    (void)c_snprintf(key, sizeof(key), "%s|%s", resolved, gn);
    i32 existing = simap_find(&b->nvdb_cache_map, key);
    if (existing >= 0) { sys_free(resolved); return existing; }

    if (b->n_nvdb_cache >= b->cap_nvdb_cache) {
        i32 nc = b->cap_nvdb_cache ? b->cap_nvdb_cache * 2 : 8;
        NvdbCacheEntry *np = (NvdbCacheEntry *)sys_realloc(
            b->nvdb_cache, (usize)nc * sizeof(NvdbCacheEntry));
        if (!np) { sys_free(resolved); return -1; }
        b->nvdb_cache     = np;
        b->cap_nvdb_cache = nc;
    }
    i32 id = b->n_nvdb_cache++;
    b->nvdb_cache[id] = (NvdbCacheEntry){
        .path      = resolved,
        .grid_name = c_strdup(gn),
        .grid      = nullptr,
    };
    (void)simap_upsert(&b->nvdb_cache_map, arena_strdup(&b->arena, key), id);
    return id;
}

static i32 cache_reg_bsdf(SceneBuilder *b, const char *raw_path, PbrtFileLoc loc) {
    char *resolved = resolve_asset_path(b->root_dir, loc, raw_path);
    if (!resolved) return -1;
    i32 existing = simap_find(&b->bsdf_cache_map, resolved);
    if (existing >= 0) { sys_free(resolved); return existing; }

    if (b->n_bsdf_cache >= b->cap_bsdf_cache) {
        i32 nc = b->cap_bsdf_cache ? b->cap_bsdf_cache * 2 : 8;
        BsdfCacheEntry *np = (BsdfCacheEntry *)sys_realloc(
            b->bsdf_cache, (usize)nc * sizeof(BsdfCacheEntry));
        if (!np) { sys_free(resolved); return -1; }
        b->bsdf_cache     = np;
        b->cap_bsdf_cache = nc;
    }
    i32 id = b->n_bsdf_cache++;
    b->bsdf_cache[id] = (BsdfCacheEntry){ .path = resolved, .data = nullptr, .ownership_taken = false };
    (void)simap_upsert(&b->bsdf_cache_map, resolved, id);
    return id;
}

/* ============================================================================
 * 5. Graphics State Stack & Phase 1 Parser Callbacks
 * ============================================================================ */

static void gs_apply_xform(GraphicsState *gs, Transform t, bool replace) {
    if (gs->active_xform_bits & 1u)
        gs->ctm[0] = replace ? t : scene_compose(gs->ctm[0], t);
    if (gs->active_xform_bits & 2u)
        gs->ctm[1] = replace ? t : scene_compose(gs->ctm[1], t);
}

static Transform builder_render_from_obj(const SceneBuilder *b, i32 idx) {
    return xf_from_mat4(scene_matrix_product(b->render_from_world.m, b->gs.ctm[idx].m));
}

static bool builder_gs_is_animated(const SceneBuilder *b) {
    if (b->gs.xform_start_time == b->gs.xform_end_time) return false;
    for (i32 r = 0; r < 4; ++r)
        for (i32 c = 0; c < 4; ++c)
            if (b->gs.ctm[0].m.m[r][c] != b->gs.ctm[1].m.m[r][c])
                return true;
    return false;
}

static void builder_save_coord_sys(SceneBuilder *b, const char *name, const Transform ctm[2]) {
    i32 idx = simap_find(&b->coord_sys_map, name);
    if (idx >= 0) {
        b->coord_sys_list[idx].ctm[0] = ctm[0];
        b->coord_sys_list[idx].ctm[1] = ctm[1];
        return;
    }
    SCENE_VEC_GROW_VOID(b->coord_sys_list, b->n_coord_sys, b->cap_coord_sys, 1, CoordSysEntry);
    idx = b->n_coord_sys++;
    b->coord_sys_list[idx].ctm[0] = ctm[0];
    b->coord_sys_list[idx].ctm[1] = ctm[1];
    (void)simap_upsert(&b->coord_sys_map, arena_strdup(&b->arena, name), idx);
}

static bool builder_push_state(SceneBuilder *b, char kind) {
    SCENE_VEC_GROW(b->stack, b->n_stack, b->cap_stack, 1, StateStackEntry);
    b->stack[b->n_stack++] = (StateStackEntry){ .state = b->gs, .active_proto = b->active_proto, .kind = kind };
    return true;
}

static void builder_pop_state(SceneBuilder *b, char expected_kind, PbrtFileLoc loc) {
    if (b->n_stack <= 0 || b->stack[b->n_stack - 1].kind == 'i') {
        builder_warn(b, loc, "unmatched End directive");
        return;
    }
    StateStackEntry top = b->stack[--b->n_stack];
    if (expected_kind == 't' && top.kind == 't') {
        b->gs.ctm[0]            = top.state.ctm[0];
        b->gs.ctm[1]            = top.state.ctm[1];
        b->gs.active_xform_bits = top.state.active_xform_bits;
    } else {
        b->gs = top.state;
    }
}

static bool camera_endpoint_valid(const Transform *wfc) {
    for (i32 i = 0; i < 4; ++i)
        for (i32 j = 0; j < 4; ++j)
            if (!cf_isfinite(wfc->m.m[i][j]) || !cf_isfinite(wfc->m_inv.m[i][j]))
                return false;

    /* Check the original camera-from-world matrix. Re-inverting its
       rounded reciprocal may overflow for valid large scales. */
    Mat4 inverse;
    if (!mat4_inverse(wfc->m_inv, &inverse)) return false;
    Float w = wfc->m.m[3][3];
    if (w == 0) return false;
    for (i32 i = 0; i < 3; ++i)
        if (!cf_isfinite(wfc->m.m[i][3] / w)) return false;
    return true;
}

static void builder_compute_render_xform(SceneBuilder *b) {
    /* A later Camera can replace this declaration before finalization. */
    b->world_from_render = b->render_from_world = xf_identity();
    if (!camera_endpoint_valid(&b->cam_world_from_cam[0]) ||
        !camera_endpoint_valid(&b->cam_world_from_cam[1])) {
        b->camera_transform_error = "Camera transform must be finite and invertible with a finite camera origin.";
        return;
    }
    PbrtAnimatedTransform wfc = pbrt_anim_xf_make(
        b->cam_world_from_cam[0], b->cam_t0, b->cam_world_from_cam[1], b->cam_t1);
    if (wfc.decomposition_failed) {
        b->camera_transform_error = "Animated camera transform cannot be decomposed.";
        return;
    }
    b->camera_transform_error = nullptr;
    Float t_mid = PBRT_F(0.5) * (b->cam_t0 + b->cam_t1);

    switch (b->render_cs) {
    case PBRT_RENDER_CS_CAMERA:
        b->world_from_render = pbrt_anim_xf_interpolate(&wfc, t_mid);
        break;
    case PBRT_RENDER_CS_CAMERA_WORLD: {
        Vec3f p_cam = pbrt_anim_xf_point(&wfc, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), t_mid);
        b->world_from_render = xf_translate(p_cam);
        break;
    }
    case PBRT_RENDER_CS_WORLD:
        b->world_from_render = xf_identity();
        break;
    }
    b->render_from_world = xf_invert(b->world_from_render);
}

static void strip_quotes(const char *s, char *dst, usize cap) {
    if (!s || cap == 0u) return;
    usize n = strlen(s);
    if (n >= 2u && s[0] == '"' && s[n - 1u] == '"') {
        s += 1;
        n -= 2u;
    }
    if (n >= cap) n = cap - 1u;
    memcpy(dst, s, n);
    dst[n] = '\0';
}

static void cb_option(void *user, const char *name, const char *value, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !value) return;
    char unq[256];
    strip_quotes(value, unq, sizeof(unq));

    if (ascii_streq_ci(name, "disablepixeljitter")) {
        b->disable_pixel_jitter = ascii_streq_ci(unq, "true");
    } else if (ascii_streq_ci(name, "disabletexturefiltering")) {
        b->disable_texture_filtering = ascii_streq_ci(unq, "true");
    } else if (ascii_streq_ci(name, "disableimagetextures")) {
        b->disable_image_textures = ascii_streq_ci(unq, "true");
    } else if (ascii_streq_ci(name, "disablewavelengthjitter")) {
        b->disable_wavelength_jitter = ascii_streq_ci(unq, "true");
    } else if (ascii_streq_ci(name, "displacementedgescale")) {
        Float v = PBRT_F(1.0);
        if (pbrt_lex_parse_f32(unq, strlen(unq), &v) && v > PBRT_F(0.0))
            b->displacement_edge_scale = v;
    } else if (ascii_streq_ci(name, "rendercoordsys")) {
        if (ascii_streq_ci(unq, "camera"))           b->render_cs = PBRT_RENDER_CS_CAMERA;
        else if (ascii_streq_ci(unq, "cameraworld")) b->render_cs = PBRT_RENDER_CS_CAMERA_WORLD;
        else if (ascii_streq_ci(unq, "world"))       b->render_cs = PBRT_RENDER_CS_WORLD;
        else builder_warn(b, loc, "unknown rendercoordsys \"%s\"", unq);
    } else if (ascii_streq_ci(name, "seed")) {
        i32 sv = 0;
        if (pbrt_lex_parse_i32(unq, strlen(unq), &sv)) {
            b->seed = sv;
            b->has_option_seed = true;
        }
    } else if (ascii_streq_ci(name, "forcediffuse")) {
        b->force_diffuse = ascii_streq_ci(unq, "true");
    } else if (ascii_streq_ci(name, "wavefront")) {
        b->use_wavefront = ascii_streq_ci(unq, "true");
    }
}

static void cb_color_space(void *user, const char *name, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    const RGBColorSpace *cs = pbrt_colorspace_find(name);
    if (cs) b->gs.color_space = cs;
    else    builder_warn(b, loc, "unknown ColorSpace \"%s\", keeping current", name ? name : "");
}

static void cb_film(void *user, const char *type, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    b->film_loc = builder_intern_loc(b, loc);
    b->film_name = arena_strdup(&b->arena, type ? type : "rgb");
    b->film_cs   = b->gs.color_space;
    (void)clone_merged_param_list(&b->arena, nullptr, params, &b->film_params);
}

static void cb_pixel_filter(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    (void)loc;
    b->filter_name = arena_strdup(&b->arena, name ? name : "gaussian");
    (void)clone_merged_param_list(&b->arena, nullptr, params, &b->filter_params);
}

static void cb_sampler(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    b->sampler_loc = builder_intern_loc(b, loc);
    b->sampler_name = arena_strdup(&b->arena, name ? name : "zsobol");
    (void)clone_merged_param_list(&b->arena, nullptr, params, &b->sampler_params);
}

static void cb_accelerator(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    (void)loc;
    if (c_streq(name, "kdtree")) {
        i32 n = pbrt_param_get_one_int(params, "maxprims", 1);
        b->accelerator = (PbrtAccelOptions){
            .method = PBRT_ACCEL_KDTREE,
            .max_node_prims = n > 0 ? (u32)n : 1u,
            .isect_cost = pbrt_param_get_one_int(params, "intersectcost", 5),
            .traversal_cost = pbrt_param_get_one_int(params, "traversalcost", 1),
            .max_depth = pbrt_param_get_one_int(params, "maxdepth", -1),
            .empty_bonus = pbrt_param_get_one_float(params, "emptybonus", PBRT_F(0.5)),
        };
    } else {
        const char *sm = pbrt_param_get_one_string(params, "splitmethod", "sah");
        i32 n = pbrt_param_get_one_int(params, "maxnodeprims", 4);
        b->accelerator = (PbrtAccelOptions){
            .method = c_streq(sm, "equal") ? PBRT_ACCEL_EQUAL :
                      c_streq(sm, "middle") ? PBRT_ACCEL_MIDDLE :
                      c_streq(sm, "hlbvh") ? PBRT_ACCEL_HLBVH : PBRT_ACCEL_SAH,
            .max_node_prims = n > 0 ? (u32)(n < 255 ? n : 255) : 4u,
        };
    }
}

static void cb_integrator(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    b->integrator_loc = builder_intern_loc(b, loc);
    b->integrator_name = arena_strdup(&b->arena, name ? name : "volpath");
    (void)clone_merged_param_list(&b->arena, nullptr, params, &b->integrator_params);
}

static void cb_camera(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    Transform wfc[2] = { xf_invert(b->gs.ctm[0]), xf_invert(b->gs.ctm[1]) };
    builder_save_coord_sys(b, "camera", wfc);

    b->camera_name           = arena_strdup(&b->arena, name ? name : "perspective");
    b->camera_cs             = b->gs.color_space;
    b->cam_world_from_cam[0] = wfc[0];
    b->cam_world_from_cam[1] = wfc[1];
    b->cam_t0                = b->gs.xform_start_time;
    b->cam_t1                = b->gs.xform_end_time;
    b->cam_medium_name       = b->gs.current_outside_med;
    b->cam_loc               = builder_intern_loc(b, loc);
    (void)clone_merged_param_list(&b->arena, nullptr, params, &b->camera_params);
    // Camera captures the current frame. Later options affect only a new Camera.
    builder_compute_render_xform(b);
}

static void cb_world_begin(void *user, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    (void)loc;
    b->in_world = true;
    b->gs.ctm[0] = xf_identity();
    b->gs.ctm[1] = xf_identity();
    b->gs.active_xform_bits = 3u;
    builder_save_coord_sys(b, "world", b->gs.ctm);
}

static void cb_identity(void *user, PbrtFileLoc loc) {
    (void)loc;
    gs_apply_xform(&((SceneBuilder *)user)->gs, xf_identity(), true);
}

static void cb_translate(void *user, Float dx, Float dy, Float dz, PbrtFileLoc loc) {
    (void)loc;
    gs_apply_xform(&((SceneBuilder *)user)->gs, xf_translate(vec3(dx, dy, dz)), false);
}

static void cb_scale(void *user, Float sx, Float sy, Float sz, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    /* Preserve singular inputs through further products; rounding a
       rotated zero scale can otherwise give it a nonzero determinant. */
    Transform t = !b->in_world && (sx == 0 || sy == 0 || sz == 0)
                      ? (Transform){} : xf_scale(sx, sy, sz);
    gs_apply_xform(&b->gs, t, false);
}

static void cb_rotate(void *user, Float angle, Float ax, Float ay, Float az, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    Vec3f axis = vec3(ax, ay, az);
    Transform t = !b->in_world && v3_len_sq(axis) == 0 ? (Transform){} : xf_rotate(angle, axis);
    gs_apply_xform(&b->gs, t, false);
}

static void cb_look_at(void *user, Float ex, Float ey, Float ez, Float lx, Float ly, Float lz,
                       Float ux, Float uy, Float uz, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    Vec3f eye = vec3(ex, ey, ez), target = vec3(lx, ly, lz), up = vec3(ux, uy, uz);
    Transform t = xf_look_at(eye, target, up);
    /* Normalization can round parallel vectors apart, and LookAt can
       substitute identity when the viewing frame is singular. */
    Mat4 inv;
    if (!b->in_world && (v3_len_sq(v3_direction_cross(up, v3_sub(target, eye))) == 0 ||
                         !mat4_inverse(t.m_inv, &inv)))
        t = (Transform){};
    gs_apply_xform(&b->gs, t, false);
}

static void cb_transform(void *user, const Float m[16], PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    gs_apply_xform(&b->gs, xf_from_pbrt_m16(m, b->in_world), true);
}

static void cb_concat_transform(void *user, const Float m[16], PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    gs_apply_xform(&b->gs, xf_from_pbrt_m16(m, b->in_world), false);
}

static void cb_coordinate_system(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    if (name && name[0]) builder_save_coord_sys(b, name, b->gs.ctm);
}

static void cb_coord_sys_transform(void *user, const char *name, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !name[0]) return;
    i32 idx = simap_find(&b->coord_sys_map, name);
    if (idx >= 0) {
        b->gs.ctm[0] = b->coord_sys_list[idx].ctm[0];
        b->gs.ctm[1] = b->coord_sys_list[idx].ctm[1];
    } else {
        builder_warn(b, loc, "couldn't find named coordinate system \"%s\"", name);
    }
}

static void cb_transform_times(void *user, Float start, Float end, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    b->gs.xform_start_time = start;
    b->gs.xform_end_time   = end;
}

static void cb_active_transform(void *user, PbrtActiveTransform mode, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    if (mode == PBRT_ACTIVE_XFORM_START_TIME)      b->gs.active_xform_bits = 1u;
    else if (mode == PBRT_ACTIVE_XFORM_END_TIME)   b->gs.active_xform_bits = 2u;
    else                                           b->gs.active_xform_bits = 3u;
}

static void cb_attribute_begin(void *user, PbrtFileLoc loc) {
    (void)loc;
    (void)builder_push_state((SceneBuilder *)user, 'a');
}

static void cb_attribute_end(void *user, PbrtFileLoc loc) {
    builder_pop_state((SceneBuilder *)user, 'a', loc);
}

static void cb_transform_begin(void *user, PbrtFileLoc loc) {
    (void)loc;
    (void)builder_push_state((SceneBuilder *)user, 't');
}

static void cb_transform_end(void *user, PbrtFileLoc loc) {
    builder_pop_state((SceneBuilder *)user, 't', loc);
}

static void cb_reverse_orientation(void *user, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    b->gs.reverse_orientation = !b->gs.reverse_orientation;
}

static void cb_attribute(void *user, const char *target_name, const PbrtParamList *params,
                         PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!target_name) return;
    PbrtParamList *dst = nullptr;
    if (c_streq(target_name, "shape"))         dst = &b->gs.attr_shape;
    else if (c_streq(target_name, "light"))    dst = &b->gs.attr_light;
    else if (c_streq(target_name, "material")) dst = &b->gs.attr_material;
    else if (c_streq(target_name, "medium"))   dst = &b->gs.attr_medium;
    else if (c_streq(target_name, "texture"))  dst = &b->gs.attr_texture;
    else {
        builder_warn(b, loc, "unknown Attribute target \"%s\"", target_name);
        return;
    }
    (void)append_attr_params(&b->arena, dst, params);
}

static void cb_texture(void *user, const char *name, const char *type, const char *texname,
                       const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !type || !texname) return;
    if (builder_gs_is_animated(b))
        builder_warn(b, loc, "animated transformation for texture \"%s\" is ignored", name);
    bool is_spec = false;
    if (c_streq(type, "spectrum") || c_streq(type, "color")) is_spec = true;
    else if (!c_streq(type, "float")) {
        builder_warn(b, loc, "unknown texture type \"%s\"", type);
        return;
    }

    PbrtParamList merged = {};
    if (!clone_merged_param_list(&b->arena, &b->gs.attr_texture, params, &merged)) return;

    i32 mm_id = -1, ptex_id = -1;
    if (c_streq(texname, "imagemap")) {
        const char *fn = pbrt_param_get_one_string(&merged, "filename", "");
        if (fn && fn[0]) {
            CImgEncoding enc = CIMG_ENC_AUTO;
            Float gamma = PBRT_F(1.0);
            parse_encoding_str(pbrt_param_get_one_string(&merged, "encoding", ""), &enc, &gamma);
            PbrtFilterMode fm = parse_tex_filter_mode(
                pbrt_param_get_one_string(&merged, "filter", "bilinear"),
                b->disable_texture_filtering);
            PbrtWrapMode wm = parse_tex_wrap_mode(
                pbrt_param_get_one_string(&merged, "wrap", "repeat"));
            Float max_aniso = pbrt_param_get_one_float(&merged, "maxanisotropy", PBRT_F(8.0));
            mm_id = cache_reg_mipmap(b, fn, loc, enc, gamma, fm, wm, max_aniso, false);
        }
    } else if (c_streq(texname, "ptex")) {
        const char *fn = pbrt_param_get_one_string(&merged, "filename", "");
        if (fn && fn[0]) ptex_id = cache_reg_ptex(b, fn, loc);
    }

    SCENE_VEC_GROW_VOID(b->texs, b->n_texs, b->cap_texs, 1, PendingTex);
    b->texs[b->n_texs++] = (PendingTex){
        .name            = arena_strdup(&b->arena, name),
        .is_spectrum     = is_spec,
        .texname         = arena_strdup(&b->arena, texname),
        .params          = merged,
        .render_from_tex = builder_render_from_obj(b, 0),
        .cs              = b->gs.color_space,
        .loc             = builder_intern_loc(b, loc),
        .mm_cache_id     = mm_id,
        .ptex_cache_id   = ptex_id,
    };
}

static i32 add_pending_material(SceneBuilder *b, const char *named_key, const char *type_name,
                                const PbrtParamList *params, PbrtFileLoc loc) {
    PbrtParamList merged = {};
    if (!clone_merged_param_list(&b->arena, &b->gs.attr_material, params, &merged)) return 0;

    const char *eff_type = type_name;
    if (!eff_type || eff_type[0] == '\0')
        eff_type = pbrt_param_get_one_string(&merged, "type", "");

    i32 normal_mm_id = -1;
    const char *nmap_fn = pbrt_param_get_one_string(&merged, "normalmap", "");
    if (nmap_fn && nmap_fn[0]) {
        normal_mm_id = cache_reg_mipmap(b, nmap_fn, loc, CIMG_ENC_LINEAR, PBRT_F(1.0),
                                        PBRT_FILTER_BILINEAR, PBRT_WRAP_REPEAT, PBRT_F(1.0), true);
    }

    i32 bsdf_id = -1;
    if (eff_type && c_streq(eff_type, "measured")) {
        const char *bfn = pbrt_param_get_one_string(&merged, "filename", "");
        if (bfn && bfn[0]) bsdf_id = cache_reg_bsdf(b, bfn, loc);
    }

    if (b->n_mats >= b->cap_mats) {
        i32 nc = b->cap_mats ? b->cap_mats * 2 : 32;
        PendingMat *np = (PendingMat *)sys_realloc(b->mats, (usize)nc * sizeof(PendingMat));
        if (!np) return 0;
        b->mats     = np;
        b->cap_mats = nc;
    }
    i32 idx = b->n_mats++;
    b->mats[idx] = (PendingMat){
        .named_key          = named_key ? arena_strdup(&b->arena, named_key) : nullptr,
        .type_name          = arena_strdup(&b->arena, eff_type ? eff_type : ""),
        .params             = merged,
        .cs                 = b->gs.color_space,
        .loc                = builder_intern_loc(b, loc),
        .normal_mm_cache_id = normal_mm_id,
        .bsdf_cache_id      = bsdf_id,
    };
    return idx;
}

static void cb_material(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    i32 idx = add_pending_material(b, nullptr, name ? name : "", params, loc);
    b->gs.current_mat_idx  = idx;
    b->gs.current_mat_name = nullptr;
}

static void cb_make_named_material(void *user, const char *name, const PbrtParamList *params,
                                   PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !name[0]) return;
    (void)add_pending_material(b, name, nullptr, params, loc);
}

static void cb_named_material(void *user, const char *name, PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    b->gs.current_mat_name = (name && name[0]) ? arena_strdup(&b->arena, name) : nullptr;
    b->gs.current_mat_idx  = -1;
}

static void cb_make_named_medium(void *user, const char *name, const PbrtParamList *params,
                                 PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !name[0]) return;
    if (builder_gs_is_animated(b))
        builder_warn(b, loc, "animated transformation for medium \"%s\" is ignored", name);

    PbrtParamList merged = {};
    if (!clone_merged_param_list(&b->arena, &b->gs.attr_medium, params, &merged)) return;

    const char *type = pbrt_param_get_one_string(&merged, "type", "");
    i32 dens_id = -1, temp_id = -1;
    if (c_streq(type, "cloud")) {
        // ReportUnused runs after the parser's filename storage is released.
        for (u32 i = b->gs.attr_medium.count; i < merged.count; ++i)
            merged.params[i].loc = builder_intern_loc(b, merged.params[i].loc);
    } else if (c_streq(type, "nanovdb")) {
        const char *fn = pbrt_param_get_one_string(&merged, "filename", "");
        const char *gname = pbrt_param_get_one_string(&merged, "gridname", "density");
        const char *tname = pbrt_param_get_one_string(&merged, "temperaturename", "temperature");
        if (fn && fn[0]) {
            dens_id = cache_reg_nvdb(b, fn, gname, loc);
            temp_id = cache_reg_nvdb(b, fn, tname, loc);
        }
    }

    /* Camera updates render_from_world. Freeze the current transform
       here, as v4 does at MakeNamedMedium, not when the grid is built. */
    Transform rfm = builder_render_from_obj(b, 0);
    SCENE_VEC_GROW_VOID(b->meds, b->n_meds, b->cap_meds, 1, PendingMed);
    b->meds[b->n_meds++] = (PendingMed){
        .name            = arena_strdup(&b->arena, name),
        .type_name       = arena_strdup(&b->arena, type),
        .params          = merged,
        .render_from_med = rfm,
        .cs              = b->gs.color_space,
        .loc             = builder_intern_loc(b, loc),
        .nvdb_dens_id    = dens_id,
        .nvdb_temp_id    = temp_id,
    };
}

static void cb_medium_interface(void *user, const char *inside, const char *outside,
                                PbrtFileLoc loc) {
    (void)loc;
    SceneBuilder *b = (SceneBuilder *)user;
    b->gs.current_inside_med  = (inside && inside[0]) ? arena_strdup(&b->arena, inside) : nullptr;
    b->gs.current_outside_med = (outside && outside[0]) ? arena_strdup(&b->arena, outside) : nullptr;
}

static void cb_light_source(void *user, const char *name, const PbrtParamList *params,
                            PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !name[0]) return;
    if (builder_gs_is_animated(b))
        builder_warn(b, loc, "animated transformation for light \"%s\" is ignored", name);
    PbrtParamList merged = {};
    if (!clone_merged_param_list(&b->arena, &b->gs.attr_light, params, &merged)) return;

    i32 raw_img_id = -1;
    const char *fn = pbrt_param_get_one_string(&merged, "filename", "");
    if (fn && fn[0]) {
        raw_img_id = cache_reg_raw_img(b, fn, loc, CIMG_ENC_AUTO, PBRT_F(1.0), true);
    }

    SCENE_VEC_GROW_VOID(b->lights, b->n_lights, b->cap_lights, 1, PendingLight);
    b->lights[b->n_lights++] = (PendingLight){
        .name              = arena_strdup(&b->arena, name),
        .params            = merged,
        .render_from_light = builder_render_from_obj(b, 0),
        .cs                = b->gs.color_space,
        .outside_med       = b->gs.current_outside_med,
        .loc               = builder_intern_loc(b, loc),
        .raw_img_id        = raw_img_id,
    };
}

static void cb_area_light_source(void *user, const char *name, const PbrtParamList *params,
                                 PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || name[0] == '\0' || c_streq(name, "none")) {
        b->gs.area_light_name = nullptr;
        memset(&b->gs.area_light_params, 0, sizeof(b->gs.area_light_params));
        return;
    }
    b->gs.area_light_name = arena_strdup(&b->arena, name);
    b->gs.area_light_cs   = b->gs.color_space;
    b->gs.area_light_loc  = builder_intern_loc(b, loc);
    (void)clone_merged_param_list(&b->arena, &b->gs.attr_light, params, &b->gs.area_light_params);
}

/* Helpers to build inline shapes immediately during parse (avoids duplicating huge vertex/curve arrays). */
static bool valid_mesh_indices(PbrtParserTarget *target, const char *kind, const i32 *indices,
                               u32 count, u32 n_verts) {
    for (u32 i = 0; i < count; ++i) {
        if (indices[i] < 0 || (u32)indices[i] >= n_verts) {
            target->abort_parse = true;
            c_snprintf(target->abort_msg, sizeof(target->abort_msg),
                       "%s: vertex index %d out of bounds for %u vertices", kind, indices[i], n_verts);
            return false;
        }
    }
    return true;
}

static PbrtTriangleMesh *build_inline_trimesh(PbrtParserTarget *target, const char *name,
                                              const PbrtParamList *pl, const Transform *xf,
                                              bool reverse_orientation) {
    u32 n_p = 0, n_idx = 0;
    const Vec3f *P = pbrt_param_get_point3s(pl, "P", &n_p);
    if (!P || n_p == 0u) return nullptr;

    const i32 *idx_in = pbrt_param_get_ints(pl, "indices", &n_idx);
    i32 default_idx[3] = { 0, 1, 2 };
    if (!idx_in || n_idx == 0u) {
        if (n_p == 3u) {
            idx_in = default_idx;
            n_idx  = 3u;
        } else {
            return nullptr;
        }
    }
    u32 n_tris = n_idx / 3u;
    if (n_tris == 0u) return nullptr;

    if (!valid_mesh_indices(target, name, idx_in, n_tris * 3u, n_p)) return nullptr;

    PbrtTriangleMesh *m = (PbrtTriangleMesh *)sys_alloc_zero(sizeof(PbrtTriangleMesh));
    if (!m) return nullptr;
    m->n_verts                    = (i32)n_p;
    m->n_tris                     = (i32)n_tris;
    m->reverse_orientation        = reverse_orientation;
    m->transform_swaps_handedness = xf->swaps_handedness;

    m->p       = (Vec3f *)sys_alloc((usize)n_p * sizeof(Vec3f));
    m->indices = (i32 *)sys_alloc((usize)n_tris * 3u * sizeof(i32));
    if (!m->p || !m->indices) { pbrt_trimesh_destroy(m); sys_free(m); return nullptr; }

    for (u32 i = 0; i < n_p; ++i) m->p[i] = xf_point(xf, P[i]);
    memcpy(m->indices, idx_in, (usize)n_tris * 3u * sizeof(i32));

    u32 n_n = 0;
    const Vec3f *N = pbrt_param_get_normal3s(pl, "N", &n_n);
    if (N && n_n == n_p) {
        m->n = (Vec3f *)sys_alloc((usize)n_p * sizeof(Vec3f));
        if (m->n) {
            for (u32 i = 0; i < n_p; ++i) {
                // As for PLY, lengths affect interpolation and dN/du,v.
                // Normalize only the interpolated shading normal at the hit.
                Vec3f nw = xf_normal(xf, N[i]);
                if (reverse_orientation) nw = v3_neg(nw);
                m->n[i] = nw;
            }
        }
    }

    u32 n_s = 0;
    const Vec3f *S = pbrt_param_get_vector3s(pl, "S", &n_s);
    if (S && n_s == n_p) {
        m->s = (Vec3f *)sys_alloc((usize)n_p * sizeof(Vec3f));
        if (m->s) {
            for (u32 i = 0; i < n_p; ++i) m->s[i] = xf_vec(xf, S[i]);
        }
    }

    u32 n_uv = 0;
    const Vec2f *uv = pbrt_param_get_point2s(pl, "uv", &n_uv);
    if (!uv) uv = pbrt_param_get_point2s(pl, "st", &n_uv);
    if (uv && n_uv == n_p) {
        m->uv = (Vec2f *)sys_alloc((usize)n_p * sizeof(Vec2f));
        if (m->uv) memcpy(m->uv, uv, (usize)n_p * sizeof(Vec2f));
    } else {
        u32 n_fuv = 0;
        const Float *fuv = pbrt_param_get_floats(pl, "uv", &n_fuv);
        if (!fuv) fuv = pbrt_param_get_floats(pl, "st", &n_fuv);
        if (fuv && n_fuv == 2u * n_p) {
            m->uv = (Vec2f *)sys_alloc((usize)n_p * sizeof(Vec2f));
            if (m->uv) {
                for (u32 i = 0; i < n_p; ++i) m->uv[i] = vec2(fuv[2u * i], fuv[2u * i + 1u]);
            }
        }
    }

    u32 n_fi = 0;
    const i32 *fi = pbrt_param_get_ints(pl, "faceIndices", &n_fi);
    if (fi && n_fi == n_tris) {
        m->face_indices = (i32 *)sys_alloc((usize)n_tris * sizeof(i32));
        if (m->face_indices) memcpy(m->face_indices, fi, (usize)n_tris * sizeof(i32));
    }
    return m;
}

static PbrtBilinearPatchMesh *build_inline_blpmesh(PbrtParserTarget *target, const char *name,
                                                   const PbrtParamList *pl, const Transform *xf,
                                                   bool reverse_orientation) {
    u32 n_p = 0, n_idx = 0;
    const Vec3f *P = pbrt_param_get_point3s(pl, "P", &n_p);
    if (!P || n_p == 0u) return nullptr;

    const i32 *idx_in = pbrt_param_get_ints(pl, "indices", &n_idx);
    i32 default_idx[4] = { 0, 1, 2, 3 };
    if (!idx_in || n_idx == 0u) {
        if (n_p == 4u) {
            idx_in = default_idx;
            n_idx  = 4u;
        } else {
            return nullptr;
        }
    }
    u32 n_patches = n_idx / 4u;
    if (n_patches == 0u) return nullptr;
    if (!valid_mesh_indices(target, name, idx_in, n_patches * 4u, n_p)) return nullptr;

    PbrtBilinearPatchMesh *m = (PbrtBilinearPatchMesh *)sys_alloc_zero(sizeof(PbrtBilinearPatchMesh));
    if (!m) return nullptr;
    m->n_verts                    = (i32)n_p;
    m->n_patches                  = (i32)n_patches;
    m->reverse_orientation        = reverse_orientation;
    m->transform_swaps_handedness = xf->swaps_handedness;

    m->p       = (Vec3f *)sys_alloc((usize)n_p * sizeof(Vec3f));
    m->indices = (i32 *)sys_alloc((usize)n_patches * 4u * sizeof(i32));
    if (!m->p || !m->indices) { pbrt_blpmesh_destroy(m); sys_free(m); return nullptr; }

    for (u32 i = 0; i < n_p; ++i) m->p[i] = xf_point(xf, P[i]);
    memcpy(m->indices, idx_in, (usize)n_patches * 4u * sizeof(i32));

    u32 n_n = 0;
    const Vec3f *N = pbrt_param_get_normal3s(pl, "N", &n_n);
    if (N && n_n == n_p) {
        m->n = (Vec3f *)sys_alloc((usize)n_p * sizeof(Vec3f));
        if (m->n) {
            for (u32 i = 0; i < n_p; ++i) {
                // As for PLY, lengths affect interpolation and dN/du,v.
                // Normalize only the interpolated shading normal at the hit.
                Vec3f nw = xf_normal(xf, N[i]);
                if (reverse_orientation) nw = v3_neg(nw);
                m->n[i] = nw;
            }
        }
    }

    u32 n_uv = 0;
    const Vec2f *uv = pbrt_param_get_point2s(pl, "uv", &n_uv);
    if (uv && n_uv == n_p) {
        m->uv = (Vec2f *)sys_alloc((usize)n_p * sizeof(Vec2f));
        if (m->uv) memcpy(m->uv, uv, (usize)n_p * sizeof(Vec2f));
    }

    u32 n_fi = 0;
    const i32 *fi = pbrt_param_get_ints(pl, "faceIndices", &n_fi);
    if (fi && n_fi == n_patches) {
        m->face_indices = (i32 *)sys_alloc((usize)n_patches * sizeof(i32));
        if (m->face_indices) memcpy(m->face_indices, fi, (usize)n_patches * sizeof(i32));
    }
    return m;
}

static bool build_inline_curves_into(SceneBuilder *b, const PbrtParamList *pl, const Transform *xf,
                                     bool reverse_orientation, u32 *out_offset, u32 *out_count) {
    *out_offset = 0u;
    *out_count  = 0u;
    u32 n_cp = 0;
    const Vec3f *cp_in = pbrt_param_get_point3s(pl, "P", &n_cp);
    if (!cp_in || n_cp < 3u) return false;

    Float width  = pbrt_param_get_one_float(pl, "width", PBRT_F(1.0));
    Float width0 = pbrt_param_get_one_float(pl, "width0", width);
    Float width1 = pbrt_param_get_one_float(pl, "width1", width);
    i32 degree = pbrt_param_get_one_int(pl, "degree", 3);
    if (degree != 2 && degree != 3) return false;

    const char *basis = pbrt_param_get_one_string(pl, "basis", "bezier");
    bool is_bspline = c_streq(basis, "bspline");
    if (!is_bspline && !c_streq(basis, "bezier")) return false;

    i32 n_segs = 0;
    if (!is_bspline) {
        if (n_cp < (u32)(degree + 1) || ((n_cp - 1u) % (u32)degree) != 0u) return false;
        n_segs = (i32)((n_cp - 1u) / (u32)degree);
    } else {
        if (n_cp < (u32)(degree + 1)) return false;
        n_segs = (i32)n_cp - degree;
    }
    if (n_segs <= 0) return false;

    const char *type_str = pbrt_param_get_one_string(pl, "type", "flat");
    PbrtCurveType ctype = PBRT_CURVE_FLAT;
    if (c_streq(type_str, "cylinder"))    ctype = PBRT_CURVE_CYLINDER;
    else if (c_streq(type_str, "ribbon")) ctype = PBRT_CURVE_RIBBON;

    u32 n_norm = 0;
    const Vec3f *N = pbrt_param_get_normal3s(pl, "N", &n_norm);
    if (ctype == PBRT_CURVE_RIBBON && (!N || (i32)n_norm < n_segs + 1))
        ctype = PBRT_CURVE_FLAT;

    i32 sd = pbrt_param_get_one_int(pl, "splitdepth", 3);
    sd = i32_clamp(sd, 0, 6);

    usize need = (usize)b->n_pending_curves + (usize)n_segs;
    if (need > (usize)b->cap_pending_curves) {
        usize nc = b->cap_pending_curves
            ? (usize)b->cap_pending_curves + ((usize)b->cap_pending_curves >> 1)
            : 4096u;
        if (nc < (usize)b->cap_pending_curves + 64u) nc = (usize)b->cap_pending_curves + 64u;
        if (nc < need) nc = need;
        PbrtCurve *np = (PbrtCurve *)sys_realloc(b->pending_curves, nc * sizeof(PbrtCurve));
        if (!np) return false;
        b->pending_curves     = np;
        b->cap_pending_curves = (u32)nc;
    }

    u32 base = b->n_pending_curves;
    PbrtCurve *curves = &b->pending_curves[base];

    for (i32 seg = 0; seg < n_segs; ++seg) {
        Vec3f seg_cp[4];
        if (!is_bspline) {
            if (degree == 2) {
                Vec3f q[3] = {
                    cp_in[seg * 2 + 0],
                    cp_in[seg * 2 + 1],
                    cp_in[seg * 2 + 2],
                };
                pbrt_curve_elevate_quad_to_cubic(q, seg_cp);
            } else {
                for (i32 k = 0; k < 4; ++k)
                    seg_cp[k] = cp_in[seg * 3 + k];
            }
        } else {
            if (degree == 2) {
                Vec3f p0 = cp_in[seg + 0];
                Vec3f p1 = cp_in[seg + 1];
                Vec3f p2 = cp_in[seg + 2];
                Vec3f q[3] = {
                    v3_scale(v3_add(p0, p1), PBRT_F(0.5)),
                    p1,
                    v3_scale(v3_add(p1, p2), PBRT_F(0.5)),
                };
                pbrt_curve_elevate_quad_to_cubic(q, seg_cp);
            } else {
                Vec3f bs[4] = {
                    cp_in[seg + 0],
                    cp_in[seg + 1],
                    cp_in[seg + 2],
                    cp_in[seg + 3],
                };
                pbrt_curve_bspline_to_bezier(bs, seg_cp);
            }
        }

        Float t0 = (Float)seg / (Float)n_segs;
        Float t1 = (Float)(seg + 1) / (Float)n_segs;
        Float sw0 = cf_lerp(t0, width0, width1);
        Float sw1 = cf_lerp(t1, width0, width1);

        Vec3f rib_n[2] = { { 0, 0, 1 }, { 0, 0, 1 } };
        const Vec3f *rib_ptr = nullptr;
        if (ctype == PBRT_CURVE_RIBBON && N) {
            rib_n[0] = N[seg];
            rib_n[1] = N[seg + 1];
            rib_ptr  = rib_n;
        }
        curves[seg] = pbrt_curve_make(seg_cp, sw0, sw1, ctype, rib_ptr,
                                      PBRT_F(0.0), PBRT_F(1.0), (u8)sd,
                                      reverse_orientation, xf->swaps_handedness);
    }
    b->n_pending_curves = base + (u32)n_segs;
    *out_offset = base;
    *out_count  = (u32)n_segs;
    return true;
}

static bool opt_streq(const char *a, const char *b) {
    if (a == b) return true;
    if (!a || !b) return false;
    return c_streq(a, b);
}

static bool push_pending_shape(SceneBuilder *b, PendingShape sh) {
    PendingShape *arr = nullptr;
    i32 n = 0;
    if (b->active_proto >= 0) {
        PendingProto *pr = &b->protos[b->active_proto];
        arr = pr->shapes;
        n   = pr->n_shapes;
    } else {
        arr = b->world_shapes;
        n   = b->n_world_shapes;
    }
    /* Coalesce consecutive curve batches with identical state (slashes millions of PendingShapes on hair!) */
    if (sh.kind == PSHAPE_CURVE && n > 0) {
        PendingShape *prev = &arr[n - 1];
        if (prev->kind == PSHAPE_CURVE &&
            memcmp(&prev->render_from_obj.m, &sh.render_from_obj.m, sizeof(Mat4)) == 0 &&
            memcmp(&prev->render_from_obj.m_inv, &sh.render_from_obj.m_inv, sizeof(Mat4)) == 0 &&
            prev->u.curve.offset + prev->u.curve.count == sh.u.curve.offset &&
            prev->mat_pending_idx == sh.mat_pending_idx &&
            prev->area_light_idx == sh.area_light_idx &&
            prev->has_const_alpha == sh.has_const_alpha &&
            (!sh.has_const_alpha || prev->const_alpha == sh.const_alpha) &&
            opt_streq(prev->named_mat, sh.named_mat) &&
            opt_streq(prev->inside_med, sh.inside_med) &&
            opt_streq(prev->outside_med, sh.outside_med) &&
            opt_streq(prev->alpha_tex_name, sh.alpha_tex_name)) {
            prev->u.curve.count += sh.u.curve.count;
            return true;
        }
    }

    if (b->active_proto >= 0) {
        PendingProto *pr = &b->protos[b->active_proto];
        SCENE_VEC_GROW(pr->shapes, pr->n_shapes, pr->cap_shapes, 1, PendingShape);
        pr->shapes[pr->n_shapes++] = sh;
    } else {
        SCENE_VEC_GROW(b->world_shapes, b->n_world_shapes, b->cap_world_shapes, 1, PendingShape);
        b->world_shapes[b->n_world_shapes++] = sh;
    }
    return true;
}

static bool push_animated_shape(SceneBuilder *b, PendingShape sh, Transform start) {
    /* A moving primitive needs its own transform even if an enclosing
       ObjectInstance also moves. Do not combine the two interpolations. */
    SCENE_VEC_GROW(b->protos, b->n_protos, b->cap_protos, 1, PendingProto);
    i32 pid = b->n_protos++;
    b->protos[pid] = (PendingProto){ .name = nullptr };
    PendingProto *pr = &b->protos[pid];
    SCENE_VEC_GROW(pr->shapes, pr->n_shapes, pr->cap_shapes, 1, PendingShape);
    pr->shapes[pr->n_shapes++] = sh;

    PendingInstance instance = {
        .proto_idx            = pid,
        .render_from_obj      = start,
        .anim_render_from_obj = pbrt_anim_xf_make(start, b->gs.xform_start_time,
                                                  builder_render_from_obj(b, 1), b->gs.xform_end_time),
        .is_animated          = true,
    };
    if (b->active_proto >= 0) {
        PendingProto *parent = &b->protos[b->active_proto];
        SCENE_VEC_GROW(parent->children, parent->n_children, parent->cap_children, 1, PendingInstance);
        parent->children[parent->n_children++] = instance;
    } else {
        SCENE_VEC_GROW(b->instances, b->n_instances, b->cap_instances, 1, PendingInstance);
        b->instances[b->n_instances++] = instance;
    }
    return true;
}

static void cb_shape(void *user, const char *name, const PbrtParamList *params, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !name[0]) return;

    /* Fast merge only when attr_shape is non-empty; otherwise read directly from params! */
    PbrtParamList merged_storage = {};
    const PbrtParamList *pl = params;
    if (b->gs.attr_shape.count > 0u) {
        if (!clone_merged_param_list(&b->arena, &b->gs.attr_shape, params, &merged_storage))
            return;
        pl = &merged_storage;
    }

    const bool animated = builder_gs_is_animated(b);
    /* v4 stores the prototype in render space, just like a top-level shape. */
    Transform world_xf = builder_render_from_obj(b, 0);
    Transform xf = animated ? xf_identity() : world_xf;
    bool rev = b->gs.reverse_orientation;

    i32 area_idx = -1;
    if (b->gs.area_light_name && b->gs.area_light_name[0]) {
        if (b->active_proto >= 0) {
            builder_warn(b, loc, "area lights inside ObjectBegin are ignored (matching pbrt-v4)");
        } else if (animated) {
            builder_warn(b, loc, "area lights on animated shapes are ignored");
        } else {
            if (b->n_area_lights >= b->cap_area_lights) {
                i32 nc = b->cap_area_lights ? b->cap_area_lights * 2 : 16;
                PendingAreaLight *np = (PendingAreaLight *)sys_realloc(
                    b->area_lights, (usize)nc * sizeof(PendingAreaLight));
                if (np) {
                    b->area_lights     = np;
                    b->cap_area_lights = nc;
                }
            }
            if (b->n_area_lights < b->cap_area_lights) {
                const char *afn = pbrt_param_get_one_string(&b->gs.area_light_params, "filename", "");
                i32 raw_id = (afn && afn[0])
                             ? cache_reg_raw_img(b, afn, b->gs.area_light_loc, CIMG_ENC_AUTO, PBRT_F(1.0), true)
                             : -1;
                area_idx = b->n_area_lights++;
                b->area_lights[area_idx] = (PendingAreaLight){
                    .name       = b->gs.area_light_name,
                    .params     = b->gs.area_light_params,
                    .cs         = b->gs.area_light_cs,
                    .loc        = b->gs.area_light_loc,
                    .raw_img_id = raw_id,
                };
            }
        }
    }

    PendingShape sh = {};
    sh.render_from_obj     = xf;
    sh.reverse_orientation = rev;
    sh.mat_pending_idx     = b->gs.current_mat_idx;
    sh.named_mat           = b->gs.current_mat_name;
    sh.area_light_idx      = area_idx;
    sh.inside_med          = b->gs.current_inside_med;
    sh.outside_med         = b->gs.current_outside_med;
    sh.loc                 = builder_intern_loc(b, loc);

    /* Shape-level alpha mask */
    const char *atex = pbrt_param_get_texture(pl, "alpha");
    if (atex && atex[0]) {
        sh.alpha_tex_name = arena_strdup(&b->arena, atex);
    } else {
        PbrtParsedParam *ap = pbrt_param_find_typed(pl, "alpha", PBRT_PARAM_FLOAT);
        if (ap && ap->count >= 1u) {
            Float av = ap->values.floats[0];
            if (av < PBRT_F(1.0)) {
                sh.has_const_alpha = true;
                sh.const_alpha     = av;
            }
        }
    }

    bool pushed = false;
    if (c_streq(name, "plymesh")) {
        const char *fn = pbrt_param_get_one_string(pl, "filename", "");
        if (!fn || !fn[0]) {
            builder_set_err(b, loc, "plymesh requires a non-empty \"filename\".");
            return;
        }
        sh.kind               = PSHAPE_PLYMESH;
        sh.u.ply.ply_cache_id = cache_reg_ply(b, fn, sh.loc);
        if (sh.u.ply.ply_cache_id < 0) {
            builder_set_err(b, loc, "Could not register PLY file \"%s\".", fn);
            return;
        }
        sh.u.ply.disp_tex_name = nullptr;
        sh.u.ply.edge_length   = PBRT_F(1.0);
        const char *dtex = pbrt_param_get_texture(pl, "displacement");
        if (dtex && dtex[0]) {
            sh.u.ply.disp_tex_name = arena_strdup(&b->arena, dtex);
            sh.u.ply.edge_length   = pbrt_param_get_one_float(pl, "edgelength", PBRT_F(1.0)) *
                                     b->displacement_edge_scale;
        }
        pushed = true;
    } else if (c_streq(name, "trianglemesh")) {
        PbrtTriangleMesh *m = build_inline_trimesh(&b->target, name, pl, &xf, rev);
        if (!m) return;
        sh.kind      = PSHAPE_TRIMESH;
        sh.u.trimesh = m;
        pushed = true;
    } else if (c_streq(name, "bilinearmesh") || c_streq(name, "bilinearpatch")) {
        PbrtBilinearPatchMesh *m = build_inline_blpmesh(&b->target, name, pl, &xf, rev);
        if (!m) return;
        sh.kind                   = PSHAPE_BLPMESH;
        sh.u.blp.mesh             = m;
        sh.u.blp.emiss_raw_img_id = -1;
        const char *efn = pbrt_param_get_one_string(pl, "emissionfilename", "");
        if (efn && efn[0] && !m->uv) {
            sh.u.blp.emiss_raw_img_id = cache_reg_raw_img(b, efn, loc, CIMG_ENC_AUTO, PBRT_F(1.0), true);
            if (sh.u.blp.emiss_raw_img_id < 0) {
                builder_set_err(b, loc, "Could not register emissionfilename \"%s\".", efn);
            } else {
                RawImgEntry *img = &b->raw_imgs[sh.u.blp.emiss_raw_img_id];
                if (!img->emission_loc.line) img->emission_loc = sh.loc;
            }
        }
        pushed = true;
    } else if (c_streq(name, "loopsubdiv")) {
        i32 levels = pbrt_param_get_one_int(pl, "levels",
                     pbrt_param_get_one_int(pl, "nlevels", 3));
        u32 n_idx = 0, n_p = 0;
        const i32   *indices = pbrt_param_get_ints(pl, "indices", &n_idx);
        const Vec3f *P       = pbrt_param_get_point3s(pl, "P", &n_p);
        if (!indices || !P || n_idx == 0u || n_p == 0u) return;
        PbrtTriangleMesh *m = (PbrtTriangleMesh *)sys_alloc_zero(sizeof(PbrtTriangleMesh));
        if (!m) return;
        if (!pbrt_loop_subdiv(&xf, rev, levels, indices, (i32)n_idx, P, (i32)n_p, m)) {
            sys_free(m);
            return;
        }
        sh.kind      = PSHAPE_TRIMESH;
        sh.u.trimesh = m;
        pushed = true;
    } else if (c_streq(name, "sphere")) {
        Float radius  = pbrt_param_get_one_float(pl, "radius", PBRT_F(1.0));
        Float zmin    = pbrt_param_get_one_float(pl, "zmin", -radius);
        Float zmax    = pbrt_param_get_one_float(pl, "zmax",  radius);
        Float phimax  = pbrt_param_get_one_float(pl, "phimax", PBRT_F(360.0));
        sh.kind     = PSHAPE_SPHERE;
        sh.u.sphere = pbrt_sphere_make(xf, rev, radius, zmin, zmax, phimax);
        pushed = true;
    } else if (c_streq(name, "cylinder")) {
        Float radius    = pbrt_param_get_one_float(pl, "radius", PBRT_F(1.0));
        Float zmin      = pbrt_param_get_one_float(pl, "zmin", -PBRT_F(1.0));
        Float zmax      = pbrt_param_get_one_float(pl, "zmax",  PBRT_F(1.0));
        Float phimax    = pbrt_param_get_one_float(pl, "phimax", PBRT_F(360.0));
        sh.kind       = PSHAPE_CYLINDER;
        sh.u.cylinder = pbrt_cylinder_make(xf, rev, radius, zmin, zmax, phimax);
        pushed = true;
    } else if (c_streq(name, "disk")) {
        Float height = pbrt_param_get_one_float(pl, "height", PBRT_F(0.0));
        Float radius = pbrt_param_get_one_float(pl, "radius", PBRT_F(1.0));
        Float inner  = pbrt_param_get_one_float(pl, "innerradius", PBRT_F(0.0));
        Float phimax = pbrt_param_get_one_float(pl, "phimax", PBRT_F(360.0));
        sh.kind    = PSHAPE_DISK;
        sh.u.disk  = pbrt_disk_make(xf, rev, height, radius, inner, phimax);
        pushed = true;
    } else if (c_streq(name, "curve")) {
        u32 c_off = 0u, c_cnt = 0u;
        if (!build_inline_curves_into(b, pl, &xf, rev, &c_off, &c_cnt) || c_cnt == 0u) return;
        sh.kind           = PSHAPE_CURVE;
        sh.u.curve.offset = c_off;
        sh.u.curve.count  = c_cnt;
        pushed = true;
    } else {
        builder_warn(b, loc, "unknown Shape type \"%s\"", name);
    }
    if (pushed) {
        if (animated) {
            if (!push_animated_shape(b, sh, world_xf))
                builder_set_err(b, loc, "out of memory adding animated shape");
        } else {
            (void)push_pending_shape(b, sh);
        }
    }
}

static void cb_object_begin(void *user, const char *name, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    (void)builder_push_state(b, 'o');
    if (b->active_proto >= 0) {
        builder_warn(b, loc, "nested ObjectBegin \"%s\" ignored", name ? name : "");
        return;
    }
    if (!name || !name[0]) return;
    SCENE_VEC_GROW_VOID(b->protos, b->n_protos, b->cap_protos, 1, PendingProto);
    i32 pid = b->n_protos++;
    const char *dup_name = arena_strdup(&b->arena, name);
    b->protos[pid] = (PendingProto){ .name = dup_name };
    (void)simap_upsert(&b->proto_map, dup_name, pid);
    b->active_proto = pid;
}

static void cb_object_end(void *user, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    b->active_proto = -1;
    builder_pop_state(b, 'o', loc);
}

static void cb_object_instance(void *user, const char *name, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (!name || !name[0]) return;
    if (b->active_proto >= 0) {
        builder_set_err(b, loc, "ObjectInstance can't be called inside instance definition");
        return;
    }
    i32 pid = simap_find(&b->proto_map, name);
    if (pid < 0) {
        builder_warn(b, loc, "ObjectInstance \"%s\" not defined", name);
        return;
    }
    /* RenderFromObject includes render_from_world. Undo the prototype's
       change of basis on the right, including both animation endpoints. */
    Transform start = scene_compose(builder_render_from_obj(b, 0), b->world_from_render);
    PbrtAnimatedTransform axf = {};
    if (builder_gs_is_animated(b)) {
        Transform end = scene_compose(builder_render_from_obj(b, 1), b->world_from_render);
        axf = pbrt_anim_xf_make(start, b->gs.xform_start_time, end, b->gs.xform_end_time);
    }
    SCENE_VEC_GROW_VOID(b->instances, b->n_instances, b->cap_instances, 1, PendingInstance);
    b->instances[b->n_instances++] = (PendingInstance){
        .proto_idx            = pid,
        .render_from_obj      = start,
        .anim_render_from_obj = axf,
        .is_animated          = axf.is_animated,
    };
}

static void cb_import_scope(void *user, bool enter, PbrtFileLoc loc) {
    SceneBuilder *b = (SceneBuilder *)user;
    if (enter) {
        if (!builder_push_state(b, 'i')) builder_set_err(b, loc, "out of memory in Import");
        return;
    }
    while (b->n_stack > 0) {
        const StateStackEntry *saved = &b->stack[--b->n_stack];
        if (saved->kind == 'i') {
            b->gs = saved->state;
            b->active_proto = saved->active_proto;
            return;
        }
    }
}

static void setup_parser_target(SceneBuilder *b) {
    PbrtParserTarget *t = &b->target;
    memset(t, 0, sizeof(*t));
    t->user                   = b;
    t->on_option              = cb_option;
    t->on_color_space         = cb_color_space;
    t->on_film                = cb_film;
    t->on_camera              = cb_camera;
    t->on_sampler             = cb_sampler;
    t->on_accelerator         = cb_accelerator;
    t->on_integrator          = cb_integrator;
    t->on_pixel_filter        = cb_pixel_filter;
    t->on_world_begin         = cb_world_begin;
    t->on_identity            = cb_identity;
    t->on_translate           = cb_translate;
    t->on_scale               = cb_scale;
    t->on_rotate              = cb_rotate;
    t->on_look_at             = cb_look_at;
    t->on_coordinate_system   = cb_coordinate_system;
    t->on_coord_sys_transform = cb_coord_sys_transform;
    t->on_transform           = cb_transform;
    t->on_concat_transform    = cb_concat_transform;
    t->on_transform_times     = cb_transform_times;
    t->on_active_transform    = cb_active_transform;
    t->on_attribute_begin     = cb_attribute_begin;
    t->on_attribute_end       = cb_attribute_end;
    t->on_transform_begin     = cb_transform_begin;
    t->on_transform_end       = cb_transform_end;
    t->on_attribute           = cb_attribute;
    t->on_reverse_orientation = cb_reverse_orientation;
    t->on_texture             = cb_texture;
    t->on_material            = cb_material;
    t->on_make_named_material = cb_make_named_material;
    t->on_named_material      = cb_named_material;
    t->on_make_named_medium   = cb_make_named_medium;
    t->on_medium_interface    = cb_medium_interface;
    t->on_light_source        = cb_light_source;
    t->on_area_light_source   = cb_area_light_source;
    t->on_shape               = cb_shape;
    t->on_object_begin        = cb_object_begin;
    t->on_object_end          = cb_object_end;
    t->on_object_instance     = cb_object_instance;
    t->on_import_scope        = cb_import_scope;
}

/* ============================================================================
 * 6. Phase 2: Parallel Asset Loading Workers
 * ============================================================================ */

typedef struct StreamImgMipCtx {
    RawImgEntry      *raw_imgs;
    MipmapCacheEntry *mm_cache;
    const i32        *mm_head; /* CSR offsets per raw_img (len n_raw_imgs + 1) */
    const i32        *mm_list; /* mm_cache indices grouped by raw_img */
    const i32        *order;   /* optional indirect index list (nullptr => identity) */
    bool              quiet;
    bool              disable_image_textures;
} StreamImgMipCtx;

static void stream_img_mip_one(i64 idx, StreamImgMipCtx *c) {
    RawImgEntry *ent = &c->raw_imgs[idx];
    ent->loaded = c_image_read_compact(ent->path, ent->enc, ent->gamma, &ent->img);
    if (!ent->loaded) {
        if (!c->quiet && !ent->emission_loc.line)
            c_eprintf("warning: failed to load image \"%s\"\n", ent->path);
        return;
    }

    i32 m0 = c->mm_head[idx];
    i32 m1 = c->mm_head[idx + 1];
    for (i32 k = m0; k < m1; ++k) {
        MipmapCacheEntry *me = &c->mm_cache[c->mm_list[k]];
        PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
        opt.filter_mode    = me->filter;
        opt.wrap_x         = me->wrap;
        opt.wrap_y         = me->wrap;
        opt.max_anisotropy = me->max_aniso;
        opt.normal_map     = me->normal_map;
        opt.encoding       = ent->enc;
        opt.gamma          = ent->gamma;
        /* CRITICAL: keep scale=1, invert=false on shared MIPMap; per-tex scale/invert runs in eval! */
        opt.scale          = PBRT_F(1.0);
        opt.invert         = false;
        opt.disable_image_textures = c->disable_image_textures;
        /* Transfer compatible level-0 buffer ownership directly on last dependent MIPMap! */
        if (!ent->keep_for_light && k == m1 - 1)
            me->ok = pbrt_mipmap_init_from_image_consume(&me->mm, &ent->img, opt);
        else
            me->ok = pbrt_mipmap_init_from_image(&me->mm, &ent->img, opt);
    }

    /* Immediately free decoded CImage once all dependent MIPMaps are built (slashes peak RSS!) */
    if (!ent->keep_for_light) {
        c_image_free(&ent->img);
        ent->loaded = false;
    }
}

static void stream_img_mip_worker(i64 idx, void *raw) {
    StreamImgMipCtx *c = (StreamImgMipCtx *)raw;
    i64 rid = c->order ? (i64)c->order[idx] : idx;
    stream_img_mip_one(rid, c);
}

typedef struct PtexLoadCtx {
    PtexCacheEntry *entries;
    bool            quiet;
} PtexLoadCtx;

static void load_ptex_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    PtexLoadCtx *c = (PtexLoadCtx *)raw;
    for (i64 i = s; i < e; ++i) {
        c->entries[i].ptx = c_ptex_open(c->entries[i].path);
        if (!c->entries[i].ptx && !c->quiet)
            c_eprintf("warning: failed to open Ptex \"%s\"\n", c->entries[i].path);
    }
}

typedef struct NvdbLoadCtx {
    NvdbCacheEntry *entries;
} NvdbLoadCtx;

static void load_nvdb_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    NvdbLoadCtx *c = (NvdbLoadCtx *)raw;
    for (i64 i = s; i < e; ++i) {
        c->entries[i].grid = c_nanovdb_load(c->entries[i].path, c->entries[i].grid_name);
    }
}

typedef struct BsdfLoadCtx {
    BsdfCacheEntry *entries;
    bool            quiet;
} BsdfLoadCtx;

static void load_bsdf_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    BsdfLoadCtx *c = (BsdfLoadCtx *)raw;
    for (i64 i = s; i < e; ++i) {
        c->entries[i].data = pbrt_measured_brdf_load_file(c->entries[i].path);
        if (!c->entries[i].data && !c->quiet)
            c_eprintf("warning: failed to load measured BRDF \"%s\"\n", c->entries[i].path);
    }
}

static void load_ply_outer_worker(i64 idx, void *raw) {
    PlyCacheEntry *pe = &((PlyCacheEntry *)raw)[idx];
    pe->loaded = c_ply_read(pe->path, &pe->mesh);
}

static void load_all_assets_parallel(SceneBuilder *b, PbrtScene *s) {
    /* 1 & 2. Stream-load raw images, build compact MIPMaps immediately, and free non-light
     * decoded f32 buffers per image so peak RSS stays proportional to active workers, not N_imgs. */
    if (b->n_raw_imgs > 0) {
        i32 *mm_head = (i32 *)sys_alloc_zero((usize)(b->n_raw_imgs + 1) * sizeof(i32));
        i32 *mm_list = (b->n_mm_cache > 0)
                           ? (i32 *)sys_alloc((usize)b->n_mm_cache * sizeof(i32))
                           : nullptr;
        if (mm_head) {
            for (i32 i = 0; i < b->n_mm_cache; ++i) {
                i32 rid = b->mm_cache[i].raw_img_id;
                if (rid >= 0 && rid < b->n_raw_imgs)
                    ++mm_head[rid + 1];
            }
            for (i32 i = 0; i < b->n_raw_imgs; ++i)
                mm_head[i + 1] += mm_head[i];
            i32 *cursor = (i32 *)sys_alloc((usize)b->n_raw_imgs * sizeof(i32));
            if (cursor && mm_list) {
                memcpy(cursor, mm_head, (usize)b->n_raw_imgs * sizeof(i32));
                for (i32 i = 0; i < b->n_mm_cache; ++i) {
                    i32 rid = b->mm_cache[i].raw_img_id;
                    if (rid >= 0 && rid < b->n_raw_imgs)
                        mm_list[cursor[rid]++] = i;
                }
            }
            sys_free(cursor);

            StreamImgMipCtx sctx = {
                b->raw_imgs, b->mm_cache, mm_head, mm_list, nullptr, b->opts.quiet,
                b->disable_image_textures
            };
            i32 nthreads = sys_parallel_nthreads();
            if (b->n_raw_imgs == 1 || nthreads <= 1) {
                for (i32 i = 0; i < b->n_raw_imgs; ++i)
                    stream_img_mip_one(i, &sctx);
            } else if (b->n_raw_imgs < nthreads) {
                /* Few images: decode EXRs directly first (full pool parallelism per EXR),
                 * then run remaining images concurrently on the bounded persistent pool. */
                i32 *rem = (i32 *)sys_alloc((usize)b->n_raw_imgs * sizeof(i32));
                i32 n_rem = 0;
                for (i32 i = 0; i < b->n_raw_imgs; ++i) {
                    if (b->raw_imgs[i].is_exr)
                        stream_img_mip_one(i, &sctx);
                    else if (rem)
                        rem[n_rem++] = i;
                }
                if (rem && n_rem > 0) {
                    sctx.order = rem;
                    run_outer_parallel(n_rem, stream_img_mip_worker, &sctx);
                } else if (!rem) {
                    for (i32 i = 0; i < b->n_raw_imgs; ++i)
                        if (!b->raw_imgs[i].is_exr) stream_img_mip_one(i, &sctx);
                }
                sys_free(rem);
            } else {
                /* Many images: schedule EXRs first on bounded persistent pool to prevent tail stragglers. */
                i32 *order = (i32 *)sys_alloc((usize)b->n_raw_imgs * sizeof(i32));
                if (order) {
                    i32 k = 0;
                    for (i32 i = 0; i < b->n_raw_imgs; ++i)
                        if (b->raw_imgs[i].is_exr) order[k++] = i;
                    for (i32 i = 0; i < b->n_raw_imgs; ++i)
                        if (!b->raw_imgs[i].is_exr) order[k++] = i;
                    sctx.order = order;
                }
                run_outer_parallel(b->n_raw_imgs, stream_img_mip_worker, &sctx);
                sys_free(order);
            }

            for (i32 i = 0; i < b->n_mm_cache; ++i) {
                if (b->mm_cache[i].ok) {
                    b->mm_cache[i].store_mm_id =
                        pbrt_tex_store_add_mipmap(&s->textures, b->mm_cache[i].mm);
                    memset(&b->mm_cache[i].mm, 0, sizeof(PbrtMIPMap));
                }
            }
        }
        sys_free(mm_list);
        sys_free(mm_head);
    }

    /* 3. Ptex textures */
    if (b->n_ptex_cache > 0) {
        PtexLoadCtx pctx = { b->ptex_cache, b->opts.quiet };
        sys_parallel_for(0, b->n_ptex_cache, 1, load_ptex_worker, &pctx);
        for (i32 i = 0; i < b->n_ptex_cache; ++i) {
            if (b->ptex_cache[i].ptx) {
                if (s->textures.n_ptexs >= s->textures.cap_ptexs) {
                    i32 nc = s->textures.cap_ptexs ? s->textures.cap_ptexs * 2 : 8;
                    CPtexTexture **np = (CPtexTexture **)sys_realloc(
                        s->textures.ptexs, (usize)nc * sizeof(CPtexTexture *));
                    if (np) {
                        s->textures.ptexs     = np;
                        s->textures.cap_ptexs = nc;
                    }
                }
                if (s->textures.n_ptexs < s->textures.cap_ptexs) {
                    i32 pid = s->textures.n_ptexs++;
                    s->textures.ptexs[pid] = b->ptex_cache[i].ptx;
                    b->ptex_cache[i].store_ptex_id = pid;
                    b->ptex_cache[i].ptx = nullptr;
                }
            }
        }
    }

    /* 4. NanoVDB grids */
    if (b->n_nvdb_cache > 0) {
        NvdbLoadCtx nctx = { b->nvdb_cache };
        sys_parallel_for(0, b->n_nvdb_cache, 1, load_nvdb_worker, &nctx);
        i32 n_ok = 0;
        for (i32 i = 0; i < b->n_nvdb_cache; ++i)
            if (b->nvdb_cache[i].grid) ++n_ok;
        if (n_ok > 0) {
            s->owned_nvdb_grids = (CNanoVdbGrid **)sys_alloc((usize)n_ok * sizeof(CNanoVdbGrid *));
            s->n_owned_nvdb_grids = 0;
            if (s->owned_nvdb_grids) {
                for (i32 i = 0; i < b->n_nvdb_cache; ++i)
                    if (b->nvdb_cache[i].grid)
                        s->owned_nvdb_grids[s->n_owned_nvdb_grids++] = b->nvdb_cache[i].grid;
            }
        }
    }

    /* 5. Measured .bsdf files */
    if (b->n_bsdf_cache > 0) {
        BsdfLoadCtx bctx = { b->bsdf_cache, b->opts.quiet };
        sys_parallel_for(0, b->n_bsdf_cache, 1, load_bsdf_worker, &bctx);
    }

    /* 6. PLY meshes (outer-parallel so large binary PLYs can still use pool safely) */
    run_outer_parallel(b->n_ply_cache, load_ply_outer_worker, b->ply_cache);
}

/* ============================================================================
 * 7. Spectrum & Texture Parameter Extraction Helpers
 * ============================================================================ */

static bool extract_spectrum(const SceneBuilder *b, const PbrtParamList *pl, const char *name,
                             PbrtRGBSpecType stype, const RGBColorSpace *cs, PbrtFileLoc loc,
                             PbrtSpectrum *out) {
    if (!cs) cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtParsedSpecKind sk = PBRT_SPEC_NONE;
    PbrtParsedParam *p = pbrt_param_find_spectrum(pl, name, &sk);
    if (!p || sk == PBRT_SPEC_TEXTURE) {
        /* Also allow float fallback (e.g. "float eta" or "float mfp") */
        PbrtParsedParam *fp = pbrt_param_find_typed(pl, name, PBRT_PARAM_FLOAT);
        if (fp && fp->count >= 1u) {
            fp->used = true;
            *out = pbrt_spec_constant(fp->values.floats[0]);
            return true;
        }
        return false;
    }

    switch (sk) {
    case PBRT_SPEC_RGB: {
        Vec3f rgb = vec3(p->values.floats[0], p->values.floats[1], p->values.floats[2]);
        if (stype == PBRT_RGB_SPEC_ALBEDO)
            *out = pbrt_spec_rgb_albedo(rgb, cs->id);
        else if (stype == PBRT_RGB_SPEC_ILLUMINANT)
            *out = pbrt_spec_rgb_illuminant(rgb, cs->id);
        else
            *out = pbrt_spec_rgb_unbounded(rgb, cs->id);
        return true;
    }
    case PBRT_PSPEC_BLACKBODY: {
        Float temp = p->values.floats[0];
        *out = pbrt_spec_blackbody(temp, true);
        if (p->count >= 2u) out->scale = p->values.floats[1];
        return true;
    }
    case PBRT_SPEC_INLINE_PAIRS: {
        *out = pbrt_spec_pwl(p->values.floats, (i32)p->count, PBRT_F(1.0), true);
        return true;
    }
    case PBRT_PSPEC_NAMED:
    case PBRT_SPEC_FILENAME: {
        // A file name need not contain a slash or extension.
        i32 nid = pbrt_find_named_spectrum_id(p->values.strings[0]);
        if (nid >= 0) {
            *out = pbrt_spec_named(nid);
            return true;
        }
        char *resolved = resolve_asset_path(b->root_dir, loc, p->values.strings[0]);
        Float *pairs = nullptr;
        i32 nf = 0;
        bool ok = resolved && parse_spd_file(resolved, &pairs, &nf);
        sys_free(resolved);
        if (ok) {
            *out = pbrt_spec_pwl(pairs, nf, PBRT_F(1.0), false);
            out->pwl.owns_data = true;
        } else {
            builder_warn(b, loc, "failed to load spectrum file \"%s\"", p->values.strings[0]);
            *out = pbrt_spec_constant(PBRT_F(0.0));
        }
        return true;
    }
    default:
        return false;
    }
}

static bool extract_spec_param(const SceneBuilder *b, const PbrtParamList *pl, const char *name,
                               PbrtRGBSpecType stype, const RGBColorSpace *cs, PbrtFileLoc loc,
                               PbrtSpecParam *out, Float *out_extra_scale) {
    if (out_extra_scale) *out_extra_scale = PBRT_F(1.0);
    if (!cs) cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    PbrtParsedSpecKind sk = PBRT_SPEC_NONE;
    PbrtParsedParam *p = pbrt_param_find_spectrum(pl, name, &sk);
    if (!p || sk == PBRT_SPEC_TEXTURE) {
        PbrtParsedParam *fp = pbrt_param_find_typed(pl, name, PBRT_PARAM_FLOAT);
        if (fp && fp->count >= 1u) {
            fp->used = true;
            *out = pbrt_spec_param_const(fp->values.floats[0]);
            return true;
        }
        return false;
    }

    switch (sk) {
    case PBRT_SPEC_RGB: {
        Vec3f rgb = vec3(p->values.floats[0], p->values.floats[1], p->values.floats[2]);
        if (stype == PBRT_RGB_SPEC_ALBEDO)
            *out = pbrt_spec_param_rgb_albedo(cs, rgb);
        else if (stype == PBRT_RGB_SPEC_ILLUMINANT)
            *out = pbrt_spec_param_rgb_illuminant(cs, rgb);
        else
            *out = pbrt_spec_param_rgb_unbounded(cs, rgb);
        return true;
    }
    case PBRT_PSPEC_BLACKBODY: {
        *out = pbrt_spec_param_blackbody(p->values.floats[0]);
        if (p->count >= 2u && out_extra_scale) *out_extra_scale = p->values.floats[1];
        return true;
    }
    case PBRT_SPEC_INLINE_PAIRS: {
        *out = pbrt_spec_param_piecewise(p->values.floats, (i32)p->count, true);
        return true;
    }
    case PBRT_PSPEC_NAMED:
    case PBRT_SPEC_FILENAME: {
        // A file name need not contain a slash or extension.
        i32 nid = pbrt_find_named_spectrum_id(p->values.strings[0]);
        if (nid >= 0) {
            *out = pbrt_spec_param_named(nid);
            return true;
        }
        char *resolved = resolve_asset_path(b->root_dir, loc, p->values.strings[0]);
        Float *pairs = nullptr;
        i32 nf = 0;
        bool ok = resolved && parse_spd_file(resolved, &pairs, &nf);
        sys_free(resolved);
        if (ok) {
            *out = pbrt_spec_param_piecewise(pairs, nf, false);
            out->owns_data = true;
        } else {
            builder_warn(b, loc, "failed to load spectrum file \"%s\"", p->values.strings[0]);
            *out = pbrt_spec_param_const(PBRT_F(0.0));
        }
        return true;
    }
    default:
        return false;
    }
}

static i32 get_float_tex_param(const SceneBuilder *b, PbrtTextureStore *ts,
                               const PbrtParamList *pl, const char *name,
                               Float def_val, bool create_default, PbrtFileLoc loc) {
    const char *tname = pbrt_param_get_texture(pl, name);
    if (tname && tname[0]) {
        i32 tid = simap_find(&b->float_tex_map, tname);
        if (tid >= 0) return tid;
        builder_warn(b, loc, "float texture \"%s\" not found for param \"%s\"", tname, name);
        return create_default ? pbrt_tex_add_float_constant(ts, def_val) : -1;
    }
    PbrtParsedParam *fp = pbrt_param_find_typed(pl, name, PBRT_PARAM_FLOAT);
    if (fp && fp->count >= 1u) {
        fp->used = true;
        return pbrt_tex_add_float_constant(ts, fp->values.floats[0]);
    }
    return create_default ? pbrt_tex_add_float_constant(ts, def_val) : -1;
}

static i32 get_spec_tex_param(const SceneBuilder *b, PbrtTextureStore *ts,
                              const PbrtParamList *pl, const char *name,
                              PbrtRGBSpecType stype, const RGBColorSpace *cs,
                              Float def_val, bool create_default, PbrtFileLoc loc) {
    const char *tname = pbrt_param_get_texture(pl, name);
    if (tname && tname[0]) {
        i32 slot = simap_find(&b->spec_tex_map, tname);
        if (slot >= 0) return b->spec_tex_ids[slot].id[(i32)stype];
        builder_warn(b, loc, "spectrum texture \"%s\" not found for param \"%s\"", tname, name);
        return create_default ? pbrt_tex_add_spec_constant(ts, pbrt_spec_constant(def_val)) : -1;
    }
    PbrtSpectrum sp;
    if (extract_spectrum(b, pl, name, stype, cs, loc, &sp)) {
        return pbrt_tex_add_spec_constant(ts, sp);
    }
    return create_default ? pbrt_tex_add_spec_constant(ts, pbrt_spec_constant(def_val)) : -1;
}

/* ============================================================================
 * 8. Phase 2: Build Textures (All 13 Float & 13 Spectrum Textures)
 * ============================================================================ */

static PbrtTexMapping2D build_map2d(const PbrtParamList *pl, const Transform *render_from_tex) {
    const char *mapping = pbrt_param_get_one_string(pl, "mapping", "uv");
    if (c_streq(mapping, "spherical")) {
        return pbrt_map2d_spherical(xf_invert(*render_from_tex));
    }
    if (c_streq(mapping, "cylindrical")) {
        return pbrt_map2d_cylindrical(xf_invert(*render_from_tex));
    }
    if (c_streq(mapping, "planar")) {
        Vec3f v1 = pbrt_param_get_one_vector3(pl, "v1", vec3(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f v2 = pbrt_param_get_one_vector3(pl, "v2", vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)));
        Float du   = pbrt_param_get_one_float(pl, "udelta", PBRT_F(0.0));
        Float dv   = pbrt_param_get_one_float(pl, "vdelta", PBRT_F(0.0));
        PbrtTexMapping2D map = pbrt_map2d_planar(v1, v2, du, dv);
        map.texture_from_render = xf_invert(*render_from_tex);
        return map;
    }
    Float su = pbrt_param_get_one_float(pl, "uscale", PBRT_F(1.0));
    Float sv = pbrt_param_get_one_float(pl, "vscale", PBRT_F(1.0));
    Float du = pbrt_param_get_one_float(pl, "udelta", PBRT_F(0.0));
    Float dv = pbrt_param_get_one_float(pl, "vdelta", PBRT_F(0.0));
    return pbrt_map2d_uv(su, sv, du, dv);
}

static PbrtTexMapping3D build_map3d(const Transform *render_from_tex) {
    Transform id = xf_identity();
    if (xf_equal(render_from_tex, &id)) return pbrt_map3d_identity();
    return pbrt_map3d_transform(xf_invert(*render_from_tex));
}

static PbrtTexChannel parse_tex_channel(const char *s) {
    if (!s || s[0] == '\0') return PBRT_TEX_CH_AUTO;
    if (ascii_streq_ci(s, "r")) return PBRT_TEX_CH_R;
    if (ascii_streq_ci(s, "g")) return PBRT_TEX_CH_G;
    if (ascii_streq_ci(s, "b")) return PBRT_TEX_CH_B;
    if (ascii_streq_ci(s, "a")) return PBRT_TEX_CH_A;
    if (ascii_streq_ci(s, "y")) return PBRT_TEX_CH_Y;
    return PBRT_TEX_CH_AUTO;
}

static i32 build_one_float_tex(const SceneBuilder *b, PbrtTextureStore *ts, const PendingTex *pt) {
    const PbrtParamList *pl = &pt->params;
    const char *tn = pt->texname;

    if (c_streq(tn, "constant")) {
        return pbrt_tex_add_float_constant(ts, pbrt_param_get_one_float(pl, "value", PBRT_F(1.0)));
    }
    if (c_streq(tn, "scale")) {
        bool has_tex   = pbrt_param_find(pl, "tex") != nullptr;
        bool has_scale = pbrt_param_find(pl, "scale") != nullptr;
        i32 ta = get_float_tex_param(b, ts, pl, has_tex ? "tex" : "tex1", PBRT_F(1.0), true, pt->loc);
        i32 tb = get_float_tex_param(b, ts, pl, has_scale ? "scale" : "tex2", PBRT_F(1.0), true, pt->loc);
        return pbrt_tex_add_float_scale(ts, ta, tb);
    }
    if (c_streq(tn, "mix")) {
        i32 t1  = get_float_tex_param(b, ts, pl, "tex1", PBRT_F(0.0), true, pt->loc);
        i32 t2  = get_float_tex_param(b, ts, pl, "tex2", PBRT_F(1.0), true, pt->loc);
        i32 amt = get_float_tex_param(b, ts, pl, "amount", PBRT_F(0.5), true, pt->loc);
        return pbrt_tex_add_float_mix(ts, t1, t2, amt);
    }
    if (c_streq(tn, "directionmix")) {
        i32 t1 = get_float_tex_param(b, ts, pl, "tex1", PBRT_F(0.0), true, pt->loc);
        i32 t2 = get_float_tex_param(b, ts, pl, "tex2", PBRT_F(1.0), true, pt->loc);
        Vec3f dir = pbrt_param_get_one_vector3(pl, "dir", vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)));
        dir = xf_vec(&pt->render_from_tex, dir);
        return pbrt_tex_add_float_directionmix(ts, t1, t2, dir);
    }
    if (c_streq(tn, "bilerp")) {
        PbrtTexMapping2D m2 = build_map2d(pl, &pt->render_from_tex);
        Float v00 = pbrt_param_get_one_float(pl, "v00", PBRT_F(0.0));
        Float v01 = pbrt_param_get_one_float(pl, "v01", PBRT_F(1.0));
        Float v10 = pbrt_param_get_one_float(pl, "v10", PBRT_F(0.0));
        Float v11 = pbrt_param_get_one_float(pl, "v11", PBRT_F(1.0));
        return pbrt_tex_add_float_bilerp(ts, m2, v00, v01, v10, v11);
    }
    if (c_streq(tn, "checkerboard")) {
        i32 dim = pbrt_param_get_one_int(pl, "dimension", 2);
        i32 t1  = get_float_tex_param(b, ts, pl, "tex1", PBRT_F(1.0), true, pt->loc);
        i32 t2  = get_float_tex_param(b, ts, pl, "tex2", PBRT_F(0.0), true, pt->loc);
        if (dim == 3) {
            return pbrt_tex_add_float_checkerboard3d(ts, build_map3d(&pt->render_from_tex), t1, t2);
        }
        const char *aa_s = pbrt_param_get_one_string(pl, "aamode", "closedform");
        PbrtCheckerAA aa = c_streq(aa_s, "none") ? PBRT_CHECKER_AA_NONE : PBRT_CHECKER_AA_CLOSED_FORM;
        return pbrt_tex_add_float_checkerboard2d(ts, build_map2d(pl, &pt->render_from_tex), t1, t2, aa);
    }
    if (c_streq(tn, "dots")) {
        i32 in_t  = get_float_tex_param(b, ts, pl, "inside", PBRT_F(1.0), true, pt->loc);
        i32 out_t = get_float_tex_param(b, ts, pl, "outside", PBRT_F(0.0), true, pt->loc);
        return pbrt_tex_add_float_dots(ts, build_map2d(pl, &pt->render_from_tex), in_t, out_t);
    }
    if (c_streq(tn, "fbm")) {
        i32 oct   = pbrt_param_get_one_int(pl, "octaves", 8);
        Float omega = pbrt_param_get_one_float(pl, "roughness", PBRT_F(0.5));
        return pbrt_tex_add_float_fbm(ts, build_map3d(&pt->render_from_tex), oct, omega);
    }
    if (c_streq(tn, "wrinkled")) {
        i32 oct   = pbrt_param_get_one_int(pl, "octaves", 8);
        Float omega = pbrt_param_get_one_float(pl, "roughness", PBRT_F(0.5));
        return pbrt_tex_add_float_wrinkled(ts, build_map3d(&pt->render_from_tex), oct, omega);
    }
    if (c_streq(tn, "windy")) {
        return pbrt_tex_add_float_windy(ts, build_map3d(&pt->render_from_tex));
    }
    if (c_streq(tn, "marble")) {
        i32 oct   = pbrt_param_get_one_int(pl, "octaves", 8);
        Float omega = pbrt_param_get_one_float(pl, "roughness", PBRT_F(0.5));
        Float sc    = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
        Float var   = pbrt_param_get_one_float(pl, "variation", 0.2f);
        return pbrt_tex_add_float_marble(ts, build_map3d(&pt->render_from_tex), oct, omega, sc, var);
    }
    if (c_streq(tn, "imagemap")) {
        PbrtTexMapping2D m2 = build_map2d(pl, &pt->render_from_tex);
        Float  sc  = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
        bool inv = pbrt_param_get_one_bool(pl, "invert", false);
        PbrtTexChannel ch = parse_tex_channel(pbrt_param_get_one_string(pl, "channel", ""));
        i32 mm_id = (pt->mm_cache_id >= 0) ? b->mm_cache[pt->mm_cache_id].store_mm_id : -1;
        if (mm_id < 0) return pbrt_tex_add_float_constant(ts, PBRT_F(0.0));
        return pbrt_tex_add_float_imagemap(ts, m2, mm_id, ch, sc, inv);
    }
    if (c_streq(tn, "ptex")) {
        Float sc = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
        i32 pid = (pt->ptex_cache_id >= 0) ? b->ptex_cache[pt->ptex_cache_id].store_ptex_id : -1;
        if (pid < 0) return pbrt_tex_add_float_constant(ts, PBRT_F(0.0));
        return pbrt_tex_add_float_ptex(ts, pid, sc);
    }
    builder_warn(b, pt->loc, "unknown float texture \"%s\"", tn);
    return pbrt_tex_add_float_constant(ts, PBRT_F(0.0));
}

static i32 build_one_spec_tex(const SceneBuilder *b, PbrtTextureStore *ts, const PendingTex *pt,
                              PbrtRGBSpecType stype) {
    const PbrtParamList *pl = &pt->params;
    const char *tn = pt->texname;
    const RGBColorSpace *cs = pt->cs ? pt->cs : pbrt_colorspace_get(PBRT_CS_SRGB);

    if (c_streq(tn, "constant")) {
        PbrtSpectrum sp;
        if (!extract_spectrum(b, pl, "value", stype, cs, pt->loc, &sp))
            sp = pbrt_spec_constant(PBRT_F(1.0));
        return pbrt_tex_add_spec_constant(ts, sp);
    }
    if (c_streq(tn, "scale")) {
        bool has_tex   = pbrt_param_find(pl, "tex") != nullptr;
        bool has_scale = pbrt_param_find(pl, "scale") != nullptr;
        i32 st = get_spec_tex_param(b, ts, pl, has_tex ? "tex" : "tex1", stype, cs, PBRT_F(1.0), true, pt->loc);
        i32 ft = get_float_tex_param(b, ts, pl, has_scale ? "scale" : "tex2", PBRT_F(1.0), true, pt->loc);
        return pbrt_tex_add_spec_scale(ts, ft, st);
    }
    if (c_streq(tn, "mix")) {
        i32 t1  = get_spec_tex_param(b, ts, pl, "tex1", stype, cs, PBRT_F(0.0), true, pt->loc);
        i32 t2  = get_spec_tex_param(b, ts, pl, "tex2", stype, cs, PBRT_F(1.0), true, pt->loc);
        i32 amt = get_float_tex_param(b, ts, pl, "amount", PBRT_F(0.5), true, pt->loc);
        return pbrt_tex_add_spec_mix(ts, t1, t2, amt);
    }
    if (c_streq(tn, "directionmix")) {
        i32 t1 = get_spec_tex_param(b, ts, pl, "tex1", stype, cs, PBRT_F(0.0), true, pt->loc);
        i32 t2 = get_spec_tex_param(b, ts, pl, "tex2", stype, cs, PBRT_F(1.0), true, pt->loc);
        Vec3f dir = pbrt_param_get_one_vector3(pl, "dir", vec3(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)));
        dir = xf_vec(&pt->render_from_tex, dir);
        return pbrt_tex_add_spec_directionmix(ts, t1, t2, dir);
    }
    if (c_streq(tn, "bilerp")) {
        PbrtTexMapping2D m2 = build_map2d(pl, &pt->render_from_tex);
        i32 t00 = get_spec_tex_param(b, ts, pl, "v00", stype, cs, PBRT_F(0.0), true, pt->loc);
        i32 t01 = get_spec_tex_param(b, ts, pl, "v01", stype, cs, PBRT_F(1.0), true, pt->loc);
        i32 t10 = get_spec_tex_param(b, ts, pl, "v10", stype, cs, PBRT_F(0.0), true, pt->loc);
        i32 t11 = get_spec_tex_param(b, ts, pl, "v11", stype, cs, PBRT_F(1.0), true, pt->loc);
        return pbrt_tex_add_spec_bilerp(ts, m2, t00, t01, t10, t11);
    }
    if (c_streq(tn, "checkerboard")) {
        i32 dim = pbrt_param_get_one_int(pl, "dimension", 2);
        i32 t1  = get_spec_tex_param(b, ts, pl, "tex1", stype, cs, PBRT_F(1.0), true, pt->loc);
        i32 t2  = get_spec_tex_param(b, ts, pl, "tex2", stype, cs, PBRT_F(0.0), true, pt->loc);
        if (dim == 3) {
            return pbrt_tex_add_spec_checkerboard3d(ts, build_map3d(&pt->render_from_tex), t1, t2);
        }
        const char *aa_s = pbrt_param_get_one_string(pl, "aamode", "closedform");
        PbrtCheckerAA aa = c_streq(aa_s, "none") ? PBRT_CHECKER_AA_NONE : PBRT_CHECKER_AA_CLOSED_FORM;
        return pbrt_tex_add_spec_checkerboard2d(ts, build_map2d(pl, &pt->render_from_tex), t1, t2, aa);
    }
    if (c_streq(tn, "dots")) {
        i32 in_t  = get_spec_tex_param(b, ts, pl, "inside", stype, cs, PBRT_F(1.0), true, pt->loc);
        i32 out_t = get_spec_tex_param(b, ts, pl, "outside", stype, cs, PBRT_F(0.0), true, pt->loc);
        return pbrt_tex_add_spec_dots(ts, build_map2d(pl, &pt->render_from_tex), in_t, out_t);
    }
    if (c_streq(tn, "fbm")) {
        i32 oct   = pbrt_param_get_one_int(pl, "octaves", 8);
        Float omega = pbrt_param_get_one_float(pl, "roughness", PBRT_F(0.5));
        return pbrt_tex_add_spec_fbm(ts, build_map3d(&pt->render_from_tex), oct, omega);
    }
    if (c_streq(tn, "wrinkled")) {
        i32 oct   = pbrt_param_get_one_int(pl, "octaves", 8);
        Float omega = pbrt_param_get_one_float(pl, "roughness", PBRT_F(0.5));
        return pbrt_tex_add_spec_wrinkled(ts, build_map3d(&pt->render_from_tex), oct, omega);
    }
    if (c_streq(tn, "windy")) {
        return pbrt_tex_add_spec_windy(ts, build_map3d(&pt->render_from_tex));
    }
    if (c_streq(tn, "marble")) {
        i32 oct   = pbrt_param_get_one_int(pl, "octaves", 8);
        Float omega = pbrt_param_get_one_float(pl, "roughness", PBRT_F(0.5));
        Float sc    = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
        Float var   = pbrt_param_get_one_float(pl, "variation", 0.2f);
        return pbrt_tex_add_spec_marble(ts, build_map3d(&pt->render_from_tex), oct, omega, sc, var);
    }
    if (c_streq(tn, "imagemap")) {
        PbrtTexMapping2D m2 = build_map2d(pl, &pt->render_from_tex);
        Float  sc  = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
        bool inv = pbrt_param_get_one_bool(pl, "invert", false);
        i32 mm_id = (pt->mm_cache_id >= 0) ? b->mm_cache[pt->mm_cache_id].store_mm_id : -1;
        if (mm_id < 0) return pbrt_tex_add_spec_constant(ts, pbrt_spec_constant(PBRT_F(0.0)));
        return pbrt_tex_add_spec_imagemap(ts, m2, mm_id, stype, sc, inv);
    }
    if (c_streq(tn, "ptex")) {
        Float sc = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
        i32 pid = (pt->ptex_cache_id >= 0) ? b->ptex_cache[pt->ptex_cache_id].store_ptex_id : -1;
        if (pid < 0) return pbrt_tex_add_spec_constant(ts, pbrt_spec_constant(PBRT_F(0.0)));
        return pbrt_tex_add_spec_ptex(ts, pid, stype, cs->id, sc);
    }
    builder_warn(b, pt->loc, "unknown spectrum texture \"%s\"", tn);
    return pbrt_tex_add_spec_constant(ts, pbrt_spec_constant(PBRT_F(0.0)));
}

static void build_all_textures(SceneBuilder *b, PbrtScene *s) {
    for (i32 i = 0; i < b->n_texs; ++i) {
        const PendingTex *pt = &b->texs[i];
        if (!pt->is_spectrum) {
            i32 tid = build_one_float_tex(b, &s->textures, pt);
            b->texs[i].float_id = tid;
            (void)simap_upsert(&b->float_tex_map, pt->name, tid);
        } else {
            NamedSpecTexIds ids;
            ids.id[PBRT_RGB_SPEC_ALBEDO]     = build_one_spec_tex(b, &s->textures, pt, PBRT_RGB_SPEC_ALBEDO);
            ids.id[PBRT_RGB_SPEC_UNBOUNDED]  = build_one_spec_tex(b, &s->textures, pt, PBRT_RGB_SPEC_UNBOUNDED);
            ids.id[PBRT_RGB_SPEC_ILLUMINANT] = build_one_spec_tex(b, &s->textures, pt, PBRT_RGB_SPEC_ILLUMINANT);
            SCENE_VEC_GROW_VOID(b->spec_tex_ids, b->n_spec_tex_ids, b->cap_spec_tex_ids, 1, NamedSpecTexIds);
            i32 slot = b->n_spec_tex_ids++;
            b->spec_tex_ids[slot] = ids;
            (void)simap_upsert(&b->spec_tex_map, pt->name, slot);
        }
    }
}

/* ============================================================================
 * 9. Phase 2: Build All 13 Materials
 * ============================================================================ */

static PbrtSpectrum get_eta_spec(const SceneBuilder *b, const PbrtParamList *pl, const char *name,
                                 const RGBColorSpace *cs, PbrtFileLoc loc, Float def_val) {
    PbrtParsedParam *fp = pbrt_param_find_typed(pl, name, PBRT_PARAM_FLOAT);
    if (fp && fp->count >= 1u) {
        fp->used = true;
        return pbrt_spec_constant(fp->values.floats[0]);
    }
    PbrtSpectrum sp;
    if (extract_spectrum(b, pl, name, PBRT_RGB_SPEC_UNBOUNDED, cs, loc, &sp))
        return sp;
    return pbrt_spec_constant(def_val);
}

static void get_uv_roughness(const SceneBuilder *b, PbrtTextureStore *ts, const PbrtParamList *pl,
                             const char *uname, const char *vname, const char *rname,
                             PbrtFileLoc loc, i32 *out_u, i32 *out_v) {
    *out_u = get_float_tex_param(b, ts, pl, uname, PBRT_F(0.0), false, loc);
    *out_v = get_float_tex_param(b, ts, pl, vname, PBRT_F(0.0), false, loc);
    if (*out_u < 0 || *out_v < 0) {
        i32 r = get_float_tex_param(b, ts, pl, rname, PBRT_F(0.0), false, loc);
        if (*out_u < 0) *out_u = r;
        if (*out_v < 0) *out_v = r;
    }
}

static void build_all_materials(SceneBuilder *b, PbrtScene *s) {
    b->pending_mat_to_id = (i32 *)sys_alloc((usize)b->n_mats * sizeof(i32));
    if (!b->pending_mat_to_id) return;

    PbrtTextureStore *ts = &s->textures;
    PbrtMaterialStore *ms = &s->materials;

    for (i32 i = 0; i < b->n_mats; ++i) {
        const PendingMat *pm = &b->mats[i];
        const PbrtParamList *pl = &pm->params;
        const RGBColorSpace *cs = pm->cs ? pm->cs : pbrt_colorspace_get(PBRT_CS_SRGB);

        PbrtMaterialKind kind = PBRT_MAT_DIFFUSE;
        if (!pbrt_material_kind_from_name(pm->type_name, &kind)) {
            builder_warn(b, pm->loc, "unknown material \"%s\", defaulting to diffuse", pm->type_name);
            kind = PBRT_MAT_DIFFUSE;
        }

        i32 mat_id = -1;
        switch (kind) {
        case PBRT_MAT_NONE:
            mat_id = pbrt_mat_add_interface(ms);
            break;

        case PBRT_MAT_DIFFUSE: {
            i32 refl = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                          cs, PBRT_F(0.5), false, pm->loc);
            mat_id = pbrt_mat_add_diffuse(ms, refl);
            break;
        }

        case PBRT_MAT_DIFFUSE_TRANSMISSION: {
            i32 refl  = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                           cs, PBRT_F(0.25), false, pm->loc);
            i32 trans = get_spec_tex_param(b, ts, pl, "transmittance", PBRT_RGB_SPEC_ALBEDO,
                                           cs, PBRT_F(0.25), false, pm->loc);
            Float scale = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            mat_id = pbrt_mat_add_diffuse_transmission(ms, refl, trans, scale);
            break;
        }

        case PBRT_MAT_CONDUCTOR: {
            i32 eta_t  = get_spec_tex_param(b, ts, pl, "eta", PBRT_RGB_SPEC_UNBOUNDED,
                                            cs, PBRT_F(0.0), false, pm->loc);
            i32 k_t    = get_spec_tex_param(b, ts, pl, "k", PBRT_RGB_SPEC_UNBOUNDED,
                                            cs, PBRT_F(0.0), false, pm->loc);
            i32 refl_t = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                            cs, PBRT_F(0.5), false, pm->loc);
            if (refl_t >= 0) { eta_t = -1; k_t = -1; }
            i32 ur = -1, vr = -1;
            get_uv_roughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm->loc, &ur, &vr);
            bool remap = pbrt_param_get_one_bool(pl, "remaproughness", true);
            mat_id = pbrt_mat_add_conductor(ms, eta_t, k_t, refl_t, ur, vr, remap);
            break;
        }

        case PBRT_MAT_DIELECTRIC: {
            PbrtSpectrum eta = get_eta_spec(b, pl, "eta", cs, pm->loc, PBRT_F(1.5));
            i32 ur = -1, vr = -1;
            get_uv_roughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm->loc, &ur, &vr);
            bool remap = pbrt_param_get_one_bool(pl, "remaproughness", true);
            mat_id = pbrt_mat_add_dielectric(ms, eta, ur, vr, remap);
            break;
        }

        case PBRT_MAT_THIN_DIELECTRIC: {
            PbrtSpectrum eta = get_eta_spec(b, pl, "eta", cs, pm->loc, PBRT_F(1.5));
            mat_id = pbrt_mat_add_thin_dielectric(ms, eta);
            break;
        }

        case PBRT_MAT_COATED_DIFFUSE: {
            i32 refl = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                          cs, PBRT_F(0.5), false, pm->loc);
            i32 ur = -1, vr = -1;
            get_uv_roughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm->loc, &ur, &vr);
            bool remap = pbrt_param_get_one_bool(pl, "remaproughness", true);
            PbrtSpectrum eta = get_eta_spec(b, pl, "eta", cs, pm->loc, PBRT_F(1.5));
            i32 thick  = get_float_tex_param(b, ts, pl, "thickness", PBRT_F(0.01), false, pm->loc);
            i32 albedo = get_spec_tex_param(b, ts, pl, "albedo", PBRT_RGB_SPEC_ALBEDO,
                                            cs, PBRT_F(0.0), false, pm->loc);
            i32 g      = get_float_tex_param(b, ts, pl, "g", PBRT_F(0.0), false, pm->loc);
            i32 mdepth = pbrt_param_get_one_int(pl, "maxdepth", 10);
            i32 nsamp  = pbrt_param_get_one_int(pl, "nsamples", 1);
            bool two   = pbrt_param_get_one_bool(pl, "twosided", true);
            mat_id = pbrt_mat_add_coated_diffuse(ms, refl, ur, vr, remap, eta,
                                                 thick, albedo, g, mdepth, nsamp, two);
            break;
        }

        case PBRT_MAT_COATED_CONDUCTOR: {
            i32 iur = -1, ivr = -1, cur = -1, cvr = -1;
            get_uv_roughness(b, ts, pl, "interface.uroughness", "interface.vroughness",
                             "interface.roughness", pm->loc, &iur, &ivr);
            get_uv_roughness(b, ts, pl, "conductor.uroughness", "conductor.vroughness",
                             "conductor.roughness", pm->loc, &cur, &cvr);
            PbrtSpectrum ieta = get_eta_spec(b, pl, "interface.eta", cs, pm->loc, PBRT_F(1.5));
            i32 ceta = get_spec_tex_param(b, ts, pl, "conductor.eta", PBRT_RGB_SPEC_UNBOUNDED,
                                          cs, PBRT_F(0.0), false, pm->loc);
            i32 ck   = get_spec_tex_param(b, ts, pl, "conductor.k", PBRT_RGB_SPEC_UNBOUNDED,
                                          cs, PBRT_F(0.0), false, pm->loc);
            i32 refl = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                          cs, PBRT_F(0.5), false, pm->loc);
            if (refl >= 0) { ceta = -1; ck = -1; }
            bool remap = pbrt_param_get_one_bool(pl, "remaproughness", true);
            i32 thick  = get_float_tex_param(b, ts, pl, "thickness", PBRT_F(0.01), false, pm->loc);
            i32 albedo = get_spec_tex_param(b, ts, pl, "albedo", PBRT_RGB_SPEC_ALBEDO,
                                            cs, PBRT_F(0.0), false, pm->loc);
            i32 g      = get_float_tex_param(b, ts, pl, "g", PBRT_F(0.0), false, pm->loc);
            i32 mdepth = pbrt_param_get_one_int(pl, "maxdepth", 10);
            i32 nsamp  = pbrt_param_get_one_int(pl, "nsamples", 1);
            bool two   = pbrt_param_get_one_bool(pl, "twosided", true);
            mat_id = pbrt_mat_add_coated_conductor(ms, iur, ivr, ieta, cur, cvr, ceta, ck, refl,
                                                   remap, thick, albedo, g, mdepth, nsamp, two);
            break;
        }

        case PBRT_MAT_HAIR: {
            i32 sa = get_spec_tex_param(b, ts, pl, "sigma_a", PBRT_RGB_SPEC_UNBOUNDED,
                                        cs, PBRT_F(0.0), false, pm->loc);
            i32 co = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                        cs, PBRT_F(0.0), false, pm->loc);
            if (co < 0)
                co = get_spec_tex_param(b, ts, pl, "color", PBRT_RGB_SPEC_ALBEDO,
                                        cs, PBRT_F(0.0), false, pm->loc);
            i32 eu = get_float_tex_param(b, ts, pl, "eumelanin", PBRT_F(0.0), false, pm->loc);
            i32 ph = get_float_tex_param(b, ts, pl, "pheomelanin", PBRT_F(0.0), false, pm->loc);
            if (sa >= 0)      { co = -1; eu = -1; ph = -1; }
            else if (co >= 0) { eu = -1; ph = -1; }
            i32 eta = get_float_tex_param(b, ts, pl, "eta", PBRT_HAIR_DEFAULT_ETA, false, pm->loc);
            i32 bm  = get_float_tex_param(b, ts, pl, "beta_m", PBRT_HAIR_DEFAULT_BETA, false, pm->loc);
            i32 bn  = get_float_tex_param(b, ts, pl, "beta_n", PBRT_HAIR_DEFAULT_BETA, false, pm->loc);
            i32 al  = get_float_tex_param(b, ts, pl, "alpha", PBRT_F(2.0), false, pm->loc);
            mat_id = pbrt_mat_add_hair(ms, sa, co, eu, ph, eta, bm, bn, al);
            break;
        }

        case PBRT_MAT_MEASURED: {
            MeasuredBxDFData *data = nullptr;
            bool owns = false;
            if (pm->bsdf_cache_id >= 0) {
                BsdfCacheEntry *be = &b->bsdf_cache[pm->bsdf_cache_id];
                data = be->data;
                if (data && !be->ownership_taken) {
                    owns = true;
                    be->ownership_taken = true;
                }
            }
            if (data) mat_id = pbrt_mat_add_measured(ms, data, owns);
            else      mat_id = pbrt_mat_add_diffuse(ms, -1);
            break;
        }

        case PBRT_MAT_SUBSURFACE: {
            Float scale = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            Float eta   = pbrt_param_get_one_float(pl, "eta", PBRT_SUBSURFACE_DEFAULT_ETA);
            Float g     = pbrt_param_get_one_float(pl, "g", PBRT_F(0.0));
            i32 ur = -1, vr = -1;
            get_uv_roughness(b, ts, pl, "uroughness", "vroughness", "roughness", pm->loc, &ur, &vr);
            bool remap = pbrt_param_get_one_bool(pl, "remaproughness", true);

            const char *preset = pbrt_param_get_one_string(pl, "name", "");
            if (preset && preset[0]) {
                mat_id = pbrt_mat_add_subsurface_preset(ms, preset, scale, eta, ur, vr, remap);
            } else {
                i32 sa = get_spec_tex_param(b, ts, pl, "sigma_a", PBRT_RGB_SPEC_UNBOUNDED,
                                            cs, PBRT_F(0.0), false, pm->loc);
                i32 ss = get_spec_tex_param(b, ts, pl, "sigma_s", PBRT_RGB_SPEC_UNBOUNDED,
                                            cs, PBRT_F(0.0), false, pm->loc);
                if (sa >= 0 && ss >= 0) {
                    mat_id = pbrt_mat_add_subsurface_sigma(ms, sa, ss, scale, g, eta, ur, vr, remap);
                } else {
                    i32 refl = get_spec_tex_param(b, ts, pl, "reflectance", PBRT_RGB_SPEC_ALBEDO,
                                                  cs, PBRT_F(0.5), false, pm->loc);
                    if (refl >= 0) {
                        i32 mfp = get_spec_tex_param(b, ts, pl, "mfp", PBRT_RGB_SPEC_UNBOUNDED,
                                                     cs, PBRT_F(1.0), false, pm->loc);
                        mat_id = pbrt_mat_add_subsurface_diffuse(ms, refl, mfp, scale, g, eta,
                                                                 ur, vr, remap);
                    } else {
                        mat_id = pbrt_mat_add_subsurface_sigma(ms, -1, -1, scale, g, eta, ur, vr, remap);
                    }
                }
            }
            break;
        }

        case PBRT_MAT_MIX: {
            u32 n_m = 0;
            const char *const *mnames = pbrt_param_get_strings(pl, "materials", &n_m);
            i32 id0 = 0, id1 = 0;
            if (mnames && n_m >= 2u) {
                id0 = simap_find(&b->named_mat_map, mnames[0]);
                id1 = simap_find(&b->named_mat_map, mnames[1]);
                if (id0 < 0) { builder_warn(b, pm->loc, "mix material \"%s\" not found", mnames[0]); id0 = 0; }
                if (id1 < 0) { builder_warn(b, pm->loc, "mix material \"%s\" not found", mnames[1]); id1 = 0; }
            }
            i32 amt = get_float_tex_param(b, ts, pl, "amount", PBRT_F(0.5), false, pm->loc);
            mat_id = pbrt_mat_add_mix(ms, id0, id1, amt);
            PbrtMaterial *mix = pbrt_mat_store_get_mut(ms, mat_id);
            if (mix && mnames && n_m >= 2u) {
                for (i32 i = 0; i < 2; ++i)
                    mix->mix.keys[i] = pbrt_murmur_hash64a(mnames[i], strlen(mnames[i]), 0);
            }
            break;
        }
        }

        if (mat_id >= 0 && kind != PBRT_MAT_NONE && kind != PBRT_MAT_MIX) {
            i32 norm_mm = (pm->normal_mm_cache_id >= 0)
                          ? b->mm_cache[pm->normal_mm_cache_id].store_mm_id
                          : -1;
            i32 bump_id = get_float_tex_param(b, ts, pl, "bumpmap", PBRT_F(0.0), false, pm->loc);
            i32 disp_id = get_float_tex_param(b, ts, pl, "displacement", PBRT_F(0.0), false, pm->loc);
            pbrt_mat_set_maps(ms, mat_id, norm_mm, bump_id, disp_id);
        }

        b->pending_mat_to_id[i] = mat_id;
        if (pm->named_key && pm->named_key[0]) {
            (void)simap_upsert(&b->named_mat_map, pm->named_key, mat_id);
        }
    }
}

/* ============================================================================
 * 10. Phase 2: Build Participating Media
 * ============================================================================ */

// CloudMedium requests a spectrum value. The generic extractor also
// accepts scalar coefficients and looks up textures, which would mark
// those parameters used and hide invalid declarations from ReportUnused.
static PbrtSpecParam cloud_spectrum(const SceneBuilder *b, const PbrtParamList *pl,
                                     const char *name, const RGBColorSpace *cs, PbrtFileLoc loc) {
    for (u32 i = pl->count; i-- > 0;) {
        PbrtParsedParam *p = &pl->params[i];
        if (p->type != PBRT_PARAM_RGB && p->type != PBRT_PARAM_BLACKBODY &&
            p->type != PBRT_PARAM_SPECTRUM) continue;
        if (!c_streq(p->name, name)) continue;
        PbrtParamList one = {.params = p, .count = 1};
        PbrtSpecParam result;
        if (extract_spec_param(b, &one, name, PBRT_RGB_SPEC_UNBOUNDED, cs, loc, &result, nullptr))
            return result;
    }
    return pbrt_spec_param_const(1);
}

static bool build_all_media(SceneBuilder *b, PbrtScene *s) {
    for (i32 i = 0; i < b->n_meds; ++i) {
        const PendingMed *pm = &b->meds[i];
        const PbrtParamList *pl = &pm->params;
        const RGBColorSpace *cs = pm->cs ? pm->cs : pbrt_colorspace_get(PBRT_CS_SRGB);

        Transform rfm = pm->render_from_med;

        PbrtMedium med = {};
        bool ok = false;

        if (c_streq(pm->type_name, "homogeneous")) {
            PbrtSpecParam sa = {}, ss = {};
            bool has_sa = false, has_ss = false;
            const char *preset = pbrt_param_get_one_string(pl, "preset", "");
            if (preset && preset[0]) {
                if (pbrt_medium_get_scattering_preset(preset, &sa, &ss)) {
                    has_sa = has_ss = true;
                } else {
                    builder_warn(b, pm->loc, "medium preset \"%s\" not found", preset);
                }
            }
            if (!has_sa) {
                if (!extract_spec_param(b, pl, "sigma_a", PBRT_RGB_SPEC_UNBOUNDED, cs, pm->loc, &sa, nullptr))
                    sa = pbrt_spec_param_const(PBRT_F(1.0));
            }
            if (!has_ss) {
                if (!extract_spec_param(b, pl, "sigma_s", PBRT_RGB_SPEC_UNBOUNDED, cs, pm->loc, &ss, nullptr))
                    ss = pbrt_spec_param_const(PBRT_F(1.0));
            }
            PbrtSpecParam le = pbrt_spec_param_const(PBRT_F(0.0));
            Float le_extra = PBRT_F(1.0);
            bool has_le = extract_spec_param(b, pl, "Le", PBRT_RGB_SPEC_ILLUMINANT, cs, pm->loc, &le, &le_extra);
            Float le_scale = pbrt_param_get_one_float(pl, "Lescale", PBRT_F(1.0)) * le_extra;
            if (!has_le || pbrt_spec_param_max_value(&le) <= PBRT_F(0.0)) {
                pbrt_spec_param_destroy(&le);
                le = pbrt_spec_param_const(PBRT_F(0.0));
                le_scale = PBRT_F(0.0);
            } else {
                Float phot = pbrt_spec_param_to_photometric(&le);
                if (phot > PBRT_F(0.0)) le_scale /= phot;
            }
            Float scale = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            Float g     = pbrt_param_get_one_float(pl, "g", PBRT_F(0.0));
            pbrt_medium_init_homogeneous(&med, sa, ss, scale, le, le_scale, g);
            ok = true;
        } else if (c_streq(pm->type_name, "cloud")) {
            PbrtSpecParam sa = cloud_spectrum(b, pl, "sigma_a", cs, pm->loc);
            PbrtSpecParam ss = cloud_spectrum(b, pl, "sigma_s", cs, pm->loc);
            Vec3f p0 = pbrt_param_get_one_point3(pl, "p0", vec3(0, 0, 0));
            Vec3f p1 = pbrt_param_get_one_point3(pl, "p1", vec3(1, 1, 1));
            /* CloudMedium has no separate extinction scale or emission. */
            pbrt_medium_init_cloud(&med, rfm, bounds3f_make(p0, p1), sa, ss,
                                   pbrt_param_get_one_float(pl, "g", 0),
                                   pbrt_param_get_one_float(pl, "density", 1),
                                   pbrt_param_get_one_float(pl, "wispiness", 1),
                                   pbrt_param_get_one_float(pl, "frequency", 5));
            const PbrtParsedParam *unused;
            if (pbrt_param_has_unused(pl, &unused)) {
                builder_set_err(b, unused->loc, "\"%s\": unused parameter.", unused->name);
                pbrt_medium_destroy(&med);
                return false;
            }
            ok = true;
        } else if (c_streq(pm->type_name, "uniformgrid")) {
            i32 nx = pbrt_param_get_one_int(pl, "nx", 1);
            i32 ny = pbrt_param_get_one_int(pl, "ny", 1);
            i32 nz = pbrt_param_get_one_int(pl, "nz", 1);
            u32 n_dens = 0, n_temp = 0, n_les = 0;
            const Float *dens = pbrt_param_get_floats(pl, "density", &n_dens);
            const Float *temp = pbrt_param_get_floats(pl, "temperature", &n_temp);
            const Float *les  = pbrt_param_get_floats(pl, "Lescale", &n_les);
            Float one = PBRT_F(1.0);
            if (!dens || (i64)n_dens != (i64)nx * ny * nz) {
                dens = &one; nx = ny = nz = 1;
            }
            if (temp && (i64)n_temp != (i64)nx * ny * nz) temp = nullptr;

            PbrtSpecParam sa, ss;
            if (!extract_spec_param(b, pl, "sigma_a", PBRT_RGB_SPEC_UNBOUNDED, cs, pm->loc, &sa, nullptr))
                sa = pbrt_spec_param_const(PBRT_F(1.0));
            if (!extract_spec_param(b, pl, "sigma_s", PBRT_RGB_SPEC_UNBOUNDED, cs, pm->loc, &ss, nullptr))
                ss = pbrt_spec_param_const(PBRT_F(1.0));

            PbrtSpecParam le = pbrt_spec_param_const(PBRT_F(0.0));
            Float le_extra = PBRT_F(1.0);
            bool has_le = extract_spec_param(b, pl, "Le", PBRT_RGB_SPEC_ILLUMINANT, cs, pm->loc, &le, &le_extra);
            Float le_norm = le_extra;
            if (!has_le || pbrt_spec_param_max_value(&le) <= PBRT_F(0.0)) {
                pbrt_spec_param_destroy(&le);
                le = pbrt_spec_param_const(PBRT_F(0.0));
                le_norm = PBRT_F(1.0);
            } else {
                Float phot = pbrt_spec_param_to_photometric(&le);
                if (phot > PBRT_F(0.0)) le_norm /= phot;
            }
            Float le_scalar = (les && n_les == 1u) ? (les[0] * le_norm) : le_norm;
            const Float *le_grid = (les && (i64)n_les == (i64)nx * ny * nz && n_les > 1u) ? les : nullptr;
            Float t_off   = pbrt_param_get_one_float(pl, "temperatureoffset",
                          pbrt_param_get_one_float(pl, "temperaturecutoff", PBRT_F(0.0)));
            Float t_scale = pbrt_param_get_one_float(pl, "temperaturescale", PBRT_F(1.0));
            Vec3f p0    = pbrt_param_get_one_point3(pl, "p0", vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
            Vec3f p1    = pbrt_param_get_one_point3(pl, "p1", vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)));
            Float scale   = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            Float g       = pbrt_param_get_one_float(pl, "g", PBRT_F(0.0));

            pbrt_medium_init_uniform_grid(&med, rfm, bounds3f_make(p0, p1), sa, ss, scale, g,
                                          nx, ny, nz, dens, temp, t_off, t_scale,
                                          le, le_grid, le_grid ? nx : 0, le_grid ? ny : 0,
                                          le_grid ? nz : 0, le_scalar, 0);
            ok = true;
        } else if (c_streq(pm->type_name, "nanovdb")) {
            CNanoVdbGrid *dg = (pm->nvdb_dens_id >= 0) ? b->nvdb_cache[pm->nvdb_dens_id].grid : nullptr;
            CNanoVdbGrid *tg = (pm->nvdb_temp_id >= 0) ? b->nvdb_cache[pm->nvdb_temp_id].grid : nullptr;
            PbrtSpecParam sa, ss;
            if (!extract_spec_param(b, pl, "sigma_a", PBRT_RGB_SPEC_UNBOUNDED, cs, pm->loc, &sa, nullptr))
                sa = pbrt_spec_param_const(PBRT_F(1.0));
            if (!extract_spec_param(b, pl, "sigma_s", PBRT_RGB_SPEC_UNBOUNDED, cs, pm->loc, &ss, nullptr))
                ss = pbrt_spec_param_const(PBRT_F(1.0));
            Float scale   = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            Float g       = pbrt_param_get_one_float(pl, "g", PBRT_F(0.0));
            Float le_sc   = pbrt_param_get_one_float(pl, "Lescale", PBRT_F(1.0));
            Float t_off   = pbrt_param_get_one_float(pl, "temperatureoffset",
                          pbrt_param_get_one_float(pl, "temperaturecutoff", PBRT_F(0.0)));
            Float t_scale = pbrt_param_get_one_float(pl, "temperaturescale", PBRT_F(1.0));

            if (dg) {
                /* Scene owns CNanoVdbGrid* handles in s->owned_nvdb_grids -> owns_* = false. */
                ok = pbrt_medium_init_nanovdb(&med, rfm, dg, false, tg, false,
                                              sa, ss, scale, g, le_sc, t_off, t_scale);
            } else {
                pbrt_spec_param_destroy(&sa);
                pbrt_spec_param_destroy(&ss);
                builder_warn(b, pm->loc, "nanovdb medium \"%s\": failed to load density grid", pm->name);
            }
        } else if (c_streq(pm->type_name, "rgbgrid")) {
            i32 nx = pbrt_param_get_one_int(pl, "nx", 1);
            i32 ny = pbrt_param_get_one_int(pl, "ny", 1);
            i32 nz = pbrt_param_get_one_int(pl, "nz", 1);
            i64 nv = (i64)nx * ny * nz;
            PbrtParsedParam *pa = pbrt_param_find_typed(pl, "sigma_a", PBRT_PARAM_RGB);
            PbrtParsedParam *ps = pbrt_param_find_typed(pl, "sigma_s", PBRT_PARAM_RGB);
            PbrtParsedParam *pl_e = pbrt_param_find_typed(pl, "Le", PBRT_PARAM_RGB);
            const Vec3f *sa_rgb = (pa && (i64)(pa->count / 3u) == nv) ? (const Vec3f *)pa->values.floats : nullptr;
            const Vec3f *ss_rgb = (ps && (i64)(ps->count / 3u) == nv) ? (const Vec3f *)ps->values.floats : nullptr;
            const Vec3f *le_rgb = (pl_e && (i64)(pl_e->count / 3u) == nv) ? (const Vec3f *)pl_e->values.floats : nullptr;
            if (sa_rgb || ss_rgb) {
                Vec3f p0  = pbrt_param_get_one_point3(pl, "p0", vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
                Vec3f p1  = pbrt_param_get_one_point3(pl, "p1", vec3(PBRT_F(1.0), PBRT_F(1.0), PBRT_F(1.0)));
                Float scale = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
                Float le_sc = pbrt_param_get_one_float(pl, "Lescale", PBRT_F(1.0));
                Float g     = pbrt_param_get_one_float(pl, "g", PBRT_F(0.0));
                pbrt_medium_init_rgb_grid(&med, rfm, bounds3f_make(p0, p1), cs, nx, ny, nz,
                                          sa_rgb, ss_rgb, scale, le_rgb, le_sc, g, 0);
                ok = true;
            }
        } else {
            builder_warn(b, pm->loc, "unknown medium type \"%s\"", pm->type_name);
        }

        if (ok) {
            i32 mid = pbrt_medium_store_add(&s->media, med);
            (void)simap_upsert(&b->named_med_map, pm->name, mid);
        }
    }
    return true;
}

/* ============================================================================
 * 11. Phase 2: Film, Filter, Sampler, Camera & Integrator Config
 * ============================================================================ */

static void build_filter(const SceneBuilder *b, PbrtFilter *out) {
    const char *name = (b->filter_name && b->filter_name[0]) ? b->filter_name : "gaussian";
    const PbrtParamList *pl = &b->filter_params;

    if (c_streq(name, "box")) {
        Float xr = pbrt_param_get_one_float(pl, "xradius", PBRT_F(0.5));
        Float yr = pbrt_param_get_one_float(pl, "yradius", PBRT_F(0.5));
        pbrt_filter_init_box(out, vec2(xr, yr));
    } else if (c_streq(name, "triangle")) {
        Float xr = pbrt_param_get_one_float(pl, "xradius", PBRT_F(2.0));
        Float yr = pbrt_param_get_one_float(pl, "yradius", PBRT_F(2.0));
        pbrt_filter_init_triangle(out, vec2(xr, yr));
    } else if (c_streq(name, "mitchell")) {
        Float xr = pbrt_param_get_one_float(pl, "xradius", PBRT_F(2.0));
        Float yr = pbrt_param_get_one_float(pl, "yradius", PBRT_F(2.0));
        Float B  = pbrt_param_get_one_float(pl, "B", PBRT_F(1.0) / PBRT_F(3.0));
        Float C  = pbrt_param_get_one_float(pl, "C", PBRT_F(1.0) / PBRT_F(3.0));
        pbrt_filter_init_mitchell(out, vec2(xr, yr), B, C);
    } else if (c_streq(name, "sinc") || c_streq(name, "lanczos")) {
        Float xr  = pbrt_param_get_one_float(pl, "xradius", PBRT_F(4.0));
        Float yr  = pbrt_param_get_one_float(pl, "yradius", PBRT_F(4.0));
        Float tau = pbrt_param_get_one_float(pl, "tau", PBRT_F(3.0));
        pbrt_filter_init_lanczos(out, vec2(xr, yr), tau);
    } else {
        Float xr    = pbrt_param_get_one_float(pl, "xradius", PBRT_F(1.5));
        Float yr    = pbrt_param_get_one_float(pl, "yradius", PBRT_F(1.5));
        Float sigma = pbrt_param_get_one_float(pl, "sigma", PBRT_F(0.5));
        pbrt_filter_init_gaussian(out, vec2(xr, yr), sigma);
    }
}

static bool build_film_sampler_integrator(SceneBuilder *b, PbrtScene *s) {
    const char *fname = (b->film_name && b->film_name[0]) ? b->film_name : "rgb";
    const PbrtParamList *fpl = &b->film_params;
    const RGBColorSpace *fcs = b->film_cs ? b->film_cs : pbrt_colorspace_get(PBRT_CS_SRGB);

    i32 xres = pbrt_param_get_one_int(fpl, "xresolution", 1280);
    i32 yres = pbrt_param_get_one_int(fpl, "yresolution", 720);
    if (xres < 1) xres = 1;
    if (yres < 1) yres = 1;
    if (b->opts.quick_render) {
        xres = i32_max(1, xres / 4);
        yres = i32_max(1, yres / 4);
    }

    PbrtFilmConfig fcfg = pbrt_film_config_default(xres, yres);
    if (c_streq(fname, "gbuffer"))       fcfg.kind = PBRT_FILM_GBUFFER;
    else if (c_streq(fname, "spectral")) fcfg.kind = PBRT_FILM_SPECTRAL;
    else                                 fcfg.kind = PBRT_FILM_RGB;

    /* Pixel bounds / crop window precedence matching pbrt-v4 */
    Bounds2i full_b = { { 0, 0 }, { xres, yres } };
    Bounds2i pb = full_b;

    u32 n_pb = 0;
    const i32 *pb_arr = pbrt_param_get_ints(fpl, "pixelbounds", &n_pb);
    if (b->opts.has_pixel_bounds) {
        pb = bounds2i_intersect(b->opts.pixel_bounds, full_b);
    } else if (pb_arr && n_pb == 4u) {
        pb = bounds2i_intersect(bounds2i_make(pt2i(pb_arr[0], pb_arr[2]),
                                              pt2i(pb_arr[1], pb_arr[3])), full_b);
    }

    u32 n_cr = 0;
    const Float *cr_arr = pbrt_param_get_floats(fpl, "cropwindow", &n_cr);
    if (b->opts.has_crop_window) {
        Bounds2f cr = b->opts.crop_window;
        Float x0 = cf_clamp(cf_min(cr.pmin.x, cr.pmax.x), PBRT_F(0.0), PBRT_F(1.0));
        Float x1 = cf_clamp(cf_max(cr.pmin.x, cr.pmax.x), PBRT_F(0.0), PBRT_F(1.0));
        Float y0 = cf_clamp(cf_min(cr.pmin.y, cr.pmax.y), PBRT_F(0.0), PBRT_F(1.0));
        Float y1 = cf_clamp(cf_max(cr.pmin.y, cr.pmax.y), PBRT_F(0.0), PBRT_F(1.0));
        pb = (Bounds2i){
            { (i32)cf_ceil((Float)xres * x0), (i32)cf_ceil((Float)yres * y0) },
            { (i32)cf_ceil((Float)xres * x1), (i32)cf_ceil((Float)yres * y1) }
        };
    } else if (!b->opts.has_pixel_bounds && cr_arr && n_cr == 4u) {
        Float x0 = cf_clamp(cf_min(cr_arr[0], cr_arr[1]), PBRT_F(0.0), PBRT_F(1.0));
        Float x1 = cf_clamp(cf_max(cr_arr[0], cr_arr[1]), PBRT_F(0.0), PBRT_F(1.0));
        Float y0 = cf_clamp(cf_min(cr_arr[2], cr_arr[3]), PBRT_F(0.0), PBRT_F(1.0));
        Float y1 = cf_clamp(cf_max(cr_arr[2], cr_arr[3]), PBRT_F(0.0), PBRT_F(1.0));
        pb = (Bounds2i){
            { (i32)cf_ceil((Float)xres * x0), (i32)cf_ceil((Float)yres * y0) },
            { (i32)cf_ceil((Float)xres * x1), (i32)cf_ceil((Float)yres * y1) }
        };
    }
    pb = bounds2i_intersect(pb, full_b);
    if (bounds2i_area(pb) <= 0) {
        if (b->opts.has_crop_window || (!b->opts.has_pixel_bounds && cr_arr && n_cr == 4u)) {
            builder_set_err(b, b->film_loc, "Empty pixel bounds after applying cropwindow.");
            return false;
        }
        pb = full_b;
    }
    fcfg.pixel_bounds = pb;

    Float shutter_open  = pbrt_param_get_one_float(&b->camera_params, "shutteropen", PBRT_F(0.0));
    Float shutter_close = pbrt_param_get_one_float(&b->camera_params, "shutterclose", PBRT_F(1.0));
    Float exp_time = shutter_close - shutter_open;
    if (!(exp_time > PBRT_F(0.0))) {
        builder_set_err(b, b->cam_loc, "Camera shutterclose must exceed shutteropen.");
        return false;
    }
    if (b->camera_transform_error) {
        builder_set_err(b, b->cam_loc, "%s", b->camera_transform_error);
        return false;
    }

    fcfg.diagonal_mm         = pbrt_param_get_one_float(fpl, "diagonal", PBRT_F(35.0));
    fcfg.sensor_name         = pbrt_param_get_one_string(fpl, "sensor", "cie1931");
    fcfg.colorspace_id       = fcs->id;
    fcfg.whitebalance        = pbrt_param_get_one_float(fpl, "whitebalance", PBRT_F(0.0));
    fcfg.iso                 = pbrt_param_get_one_float(fpl, "iso", PBRT_F(100.0));
    fcfg.exposure_time       = exp_time;
    fcfg.scale               = pbrt_param_get_one_float(fpl, "scale", PBRT_F(1.0));
    fcfg.max_component_value = pbrt_param_get_one_float(fpl, "maxcomponentvalue", PBRT_INF);
    fcfg.write_fp16          = pbrt_param_get_one_bool(fpl, "savefp16", true);

    if (fcfg.kind == PBRT_FILM_GBUFFER) {
        const char *csys = pbrt_param_get_one_string(fpl, "coordinatesystem", "camera");
        if (c_streq(csys, "world")) {
            fcfg.output_from_render = pbrt_anim_xf_static(b->world_from_render);
            fcfg.apply_inverse      = false;
        } else {
            Transform rfc0 = scene_compose(b->render_from_world, b->cam_world_from_cam[0]);
            Transform rfc1 = scene_compose(b->render_from_world, b->cam_world_from_cam[1]);
            fcfg.output_from_render = pbrt_anim_xf_make(rfc0, b->cam_t0, rfc1, b->cam_t1);
            fcfg.apply_inverse      = true;
        }
    } else if (fcfg.kind == PBRT_FILM_SPECTRAL) {
        fcfg.lambda_min = pbrt_param_get_one_float(fpl, "lambdamin", PBRT_LAMBDA_MIN);
        fcfg.lambda_max = pbrt_param_get_one_float(fpl, "lambdamax", PBRT_LAMBDA_MAX);
        fcfg.n_buckets  = pbrt_param_get_one_int(fpl, "nbuckets", 16);
    }

    const char *scene_out = pbrt_param_get_one_string(fpl, "filename", "pbrt.exr");
    const char *eff_out   = (b->opts.outfile_override && b->opts.outfile_override[0])
                            ? b->opts.outfile_override
                            : (scene_out && scene_out[0] ? scene_out : "pbrt.exr");
    s->out_filename = c_strdup(eff_out);
    s->color_space  = fcs;

    PbrtFilter filt = {};
    build_filter(b, &filt);
    bool film_ok = pbrt_film_init(&s->film, &fcfg, &filt);
    pbrt_filter_destroy(&filt);
    if (!film_ok) return false;

    /* Sampler */
    const char *sname = (b->sampler_name && b->sampler_name[0]) ? b->sampler_name : "zsobol";
    const PbrtParamList *spl = &b->sampler_params;
    bool independent = c_streq(sname, "independent") || c_streq(sname, "random");
    i32 spp = pbrt_param_get_one_int(spl, "pixelsamples", independent ? 4 : 16);
    if (b->opts.spp_override > 0) spp = b->opts.spp_override;
    if (b->opts.quick_render && !independent) spp = 1;
    if (spp < 1) spp = 1;

    const char *rand_s = pbrt_param_get_one_string(spl, "randomization",
                         c_streq(sname, "halton") ? "permutedigits" : "fastowen");
    PbrtRandomizeStrategy rstrat = PBRT_RAND_FAST_OWEN;
    if (c_streq(rand_s, "none"))               rstrat = PBRT_RAND_NONE;
    else if (c_streq(rand_s, "permutedigits")) rstrat = PBRT_RAND_PERMUTE_DIGITS;
    else if (c_streq(rand_s, "owen"))          rstrat = PBRT_RAND_OWEN;
    else                                       rstrat = PBRT_RAND_FAST_OWEN;

    s->materials.render_seed = (u32)b->seed;
    s->has_option_seed = b->has_option_seed;
    s->has_sampler_seed = pbrt_param_find_typed(spl, "seed", PBRT_PARAM_INTEGER) != nullptr;
    i32 samp_seed = pbrt_param_get_one_int(spl, "seed", b->seed);
    if (c_streq(sname, "stratified")) {
        i32 xs = pbrt_param_get_one_int(spl, "xsamples", 4);
        i32 ys = pbrt_param_get_one_int(spl, "ysamples", 4);
        bool jit = pbrt_param_get_one_bool(spl, "jitter", true);
        if (b->opts.spp_override > 0) {
            i32 n = b->opts.spp_override;
            i32 d = (i32)cf_sqrt((Float)n);
            while (d > 1 && (n % d) != 0) --d;
            xs = n / d;
            ys = d;
        }
        if (b->opts.quick_render) xs = ys = 1;
        pbrt_sampler_init_stratified(&s->sampler, xs, ys, jit, samp_seed);
    } else {
        PbrtSamplerKind sk = PBRT_SAMPLER_ZSOBOL;
        if (c_streq(sname, "halton"))           sk = PBRT_SAMPLER_HALTON;
        else if (c_streq(sname, "sobol"))       sk = PBRT_SAMPLER_SOBOL;
        else if (c_streq(sname, "paddedsobol")) sk = PBRT_SAMPLER_PADDED_SOBOL;
        else if (c_streq(sname, "pmj02bn"))     sk = PBRT_SAMPLER_PMJ02BN;
        else if (independent)
            sk = PBRT_SAMPLER_INDEPENDENT;
        pbrt_sampler_init(&s->sampler, sk, spp, pt2i(xres, yres), rstrat, samp_seed);
    }

    /* Integrator configuration */
    const char *iname = b->integrator_name ? b->integrator_name : "volpath";
    const PbrtParamList *ipl = &b->integrator_params;

    PbrtIntegratorConfig ic = {
        .kind                 = PBRT_INTEGRATOR_VOLPATH,
        .max_depth            = pbrt_param_get_one_int(ipl, "maxdepth", 5),
        .regularize           = pbrt_param_get_one_bool(ipl, "regularize", false),
        .light_sampler_kind   = PBRT_LSAMPLER_BVH,
        .cos_sample           = pbrt_param_get_one_bool(ipl, "cossample", true),
        .max_distance         = pbrt_param_get_one_float(ipl, "maxdistance", PBRT_INF),
        .visualize_strategies = pbrt_param_get_one_bool(ipl, "visualizestrategies", false),
        .visualize_weights    = pbrt_param_get_one_bool(ipl, "visualizeweights", false),
        .chains               = pbrt_param_get_one_int(ipl, "chains", 1000),
        .mutations_per_pixel  = pbrt_param_get_one_int(ipl, "mutationsperpixel", 100),
        // CPU v4 promotes the float defaults, even in double builds.
        .sigma                = pbrt_param_get_one_float(ipl, "sigma", 0.01f),
        .large_step_prob      = pbrt_param_get_one_float(ipl, "largestepprobability", 0.3f),
        .bootstrap_samples    = pbrt_param_get_one_int(ipl, "bootstrapsamples", 100000),
        .photons_per_iter     = pbrt_param_get_one_int(ipl, "photonsperiteration", -1),
        .radius               = pbrt_param_get_one_float(ipl, "radius", PBRT_F(1.0)),
        .seed                 = pbrt_param_get_one_int(ipl, "seed", b->seed),
        .sample_lights        = pbrt_param_get_one_bool(ipl, "samplelights", true),
        .sample_bsdf          = pbrt_param_get_one_bool(ipl, "samplebsdf", true),
    };

    if (c_streq(iname, "volpath"))               ic.kind = PBRT_INTEGRATOR_VOLPATH;
    else if (c_streq(iname, "path"))             ic.kind = PBRT_INTEGRATOR_PATH;
    else if (c_streq(iname, "bdpt"))             ic.kind = PBRT_INTEGRATOR_BDPT;
    else if (c_streq(iname, "lightpath"))        ic.kind = PBRT_INTEGRATOR_LIGHTPATH;
    else if (c_streq(iname, "mlt"))              ic.kind = PBRT_INTEGRATOR_MLT;
    else if (c_streq(iname, "sppm"))             ic.kind = PBRT_INTEGRATOR_SPPM;
    else if (c_streq(iname, "ambientocclusion") || c_streq(iname, "ao"))
        ic.kind = PBRT_INTEGRATOR_AO;
    else if (c_streq(iname, "simplepath"))       ic.kind = PBRT_INTEGRATOR_SIMPLE_PATH;
    else if (c_streq(iname, "simplevolpath"))    ic.kind = PBRT_INTEGRATOR_SIMPLE_VOLPATH;
    else if (c_streq(iname, "randomwalk"))       ic.kind = PBRT_INTEGRATOR_RANDOM_WALK;
    else if (c_streq(iname, "function")) {
        ic.kind = PBRT_INTEGRATOR_FUNCTION;
        const char *name = pbrt_param_get_one_string(ipl, "function", "step");
        if (c_streq(name, "step")) ic.function_kind = PBRT_FUNCTION_STEP;
        else if (c_streq(name, "diagonal")) ic.function_kind = PBRT_FUNCTION_DIAGONAL;
        else if (c_streq(name, "disk")) ic.function_kind = PBRT_FUNCTION_DISK;
        else if (c_streq(name, "checkerboard")) ic.function_kind = PBRT_FUNCTION_CHECKERBOARD;
        else if (c_streq(name, "rotatedcheckerboard")) ic.function_kind = PBRT_FUNCTION_ROTATED_CHECKERBOARD;
        else if (c_streq(name, "gaussian")) ic.function_kind = PBRT_FUNCTION_GAUSSIAN;
        else {
            builder_set_err(b, b->integrator_loc, "%s: function for FunctionIntegrator unknown", name);
            return false;
        }
        if (s->sampler.kind == PBRT_SAMPLER_SOBOL) {
            builder_set_err(b, b->integrator_loc, "\"sobol\" sampler should be replaced with \"paddedsobol\" for the \"function\" integrator.");
            return false;
        }
        ic.function_skip_bad = pbrt_param_get_one_bool(ipl, "skipbad", true);
        char fallback[40];
        c_snprintf(fallback, sizeof(fallback), "%s-mse.txt", name);
        const char *path = b->opts.outfile_override;
        if (!path || !path[0]) path = fallback;
        ic.function_output = c_strdup(pbrt_param_get_one_string(ipl, "filename", path));
        const char *preview = pbrt_param_get_one_string(ipl, "imagefilename", "");
        if (preview[0]) ic.function_image = c_strdup(preview);
        if (!ic.function_output || (preview[0] && !ic.function_image)) {
            sys_free(ic.function_output);
            sys_free(ic.function_image);
            return false;
        }
    } else if (!b->use_wavefront && !b->opts.use_wavefront) {
        builder_set_err(b, b->integrator_loc, "%s: integrator type unknown.", iname);
        return false;
    }

    const char *ls_s = pbrt_param_get_one_string(ipl, "lightsampler", "bvh");
    if (c_streq(ls_s, "uniform"))    ic.light_sampler_kind = PBRT_LSAMPLER_UNIFORM;
    else if (c_streq(ls_s, "power")) ic.light_sampler_kind = PBRT_LSAMPLER_POWER;
    else if (c_streq(ls_s, "exhaustive")) ic.light_sampler_kind = PBRT_LSAMPLER_EXHAUSTIVE;
    else                             ic.light_sampler_kind = PBRT_LSAMPLER_BVH;

    // Check the scene values before --spp or --quick can mask an invalid budget.
    if (ic.kind == PBRT_INTEGRATOR_SPPM && (!(ic.radius > 0) || !cf_isfinite(ic.radius))) {
        builder_set_err(b, b->integrator_loc, "SPPM radius must be finite and positive (got %g).",
                        (double)ic.radius);
        return false;
    }
    if (ic.kind == PBRT_INTEGRATOR_MLT) {
        if (ic.max_depth < 0)
            builder_set_err(b, b->integrator_loc, "MLT maxdepth must be nonnegative (got %d).", ic.max_depth);
        else if (ic.bootstrap_samples <= 0)
            builder_set_err(b, b->integrator_loc, "MLT bootstrapsamples must be positive (got %d).", ic.bootstrap_samples);
        else if (ic.chains <= 0)
            builder_set_err(b, b->integrator_loc, "MLT chains must be positive (got %d).", ic.chains);
        else if (ic.mutations_per_pixel <= 0)
            builder_set_err(b, b->integrator_loc, "MLT mutationsperpixel must be positive (got %d).", ic.mutations_per_pixel);
        if (b->had_error) return false;
    }
    if (b->opts.spp_override > 0) ic.mutations_per_pixel = b->opts.spp_override;
    if (b->opts.quick_render) {
        ic.mutations_per_pixel = i32_max(1, ic.mutations_per_pixel / 16);
        ic.bootstrap_samples   = i32_max(1, ic.bootstrap_samples / 16);
    }
    if ((ic.visualize_strategies || ic.visualize_weights) && ic.max_depth > 5)
        ic.max_depth = 5;

    if (s->sampler.kind == PBRT_SAMPLER_ZSOBOL && spp != s->sampler.spp &&
        (ic.kind != PBRT_INTEGRATOR_MLT || b->use_wavefront || b->opts.use_wavefront))
        builder_warn(b, b->sampler_loc,
                     "ZSobolSampler requires a power-of-two sample count. "
                     "Requested %d samples per pixel, using %d.", spp, s->sampler.spp);
    s->integrator = ic;
    return true;
}

static bool build_camera(SceneBuilder *b, PbrtScene *s) {
    const char *cname = (b->camera_name && b->camera_name[0]) ? b->camera_name : "perspective";
    const PbrtParamList *cpl = &b->camera_params;

    Transform rfc0 = scene_compose(b->render_from_world, b->cam_world_from_cam[0]);
    Transform rfc1 = scene_compose(b->render_from_world, b->cam_world_from_cam[1]);
    PbrtAnimatedTransform rfc = pbrt_anim_xf_make(rfc0, b->cam_t0, rfc1, b->cam_t1);

    Float sopen  = pbrt_param_get_one_float(cpl, "shutteropen", PBRT_F(0.0));
    Float sclose = pbrt_param_get_one_float(cpl, "shutterclose", PBRT_F(1.0));
    if (rfc.decomposition_failed) {
        builder_set_err(b, b->cam_loc, "Animated camera transform cannot be decomposed.");
        return false;
    }

    i32 cam_med = -1;
    if (b->cam_medium_name && b->cam_medium_name[0]) {
        cam_med = simap_find(&b->named_med_map, b->cam_medium_name);
    }

    Point2i full_res = s->film.full_resolution;
    Float default_aspect = (Float)full_res.x / (Float)full_res.y;
    Float aspect = pbrt_param_get_one_float(cpl, "frameaspectratio", default_aspect);
    Bounds2f screen = pbrt_camera_default_screen_window(full_res, aspect);
    u32 n_sw = 0;
    const Float *sw = pbrt_param_get_floats(cpl, "screenwindow", &n_sw);
    if (sw && n_sw == 4u) {
        screen = (Bounds2f){ { sw[0], sw[2] }, { sw[1], sw[3] } };
    }

    Float lens_r = pbrt_param_get_one_float(cpl, "lensradius", PBRT_F(0.0));
    Float focal  = pbrt_param_get_one_float(cpl, "focaldistance", PBRT_F(1e6));

    if (c_streq(cname, "orthographic")) {
        return pbrt_camera_init_orthographic(&s->camera, &rfc, &s->film, sopen, sclose,
                                             cam_med, screen, lens_r, focal);
    }
    if (c_streq(cname, "spherical")) {
        const char *ms = pbrt_param_get_one_string(cpl, "mapping", "equalarea");
        PbrtSphericalMapping sm = c_streq(ms, "equirectangular")
                                  ? PBRT_SPHERICAL_EQUIRECTANGULAR
                                  : PBRT_SPHERICAL_EQUAL_AREA;
        return pbrt_camera_init_spherical(&s->camera, &rfc, &s->film, sopen, sclose, cam_med, sm);
    }
    if (c_streq(cname, "realistic")) {
        const char *lfile = pbrt_param_get_one_string(cpl, "lensfile", "");
        Float ap_diam  = pbrt_param_get_one_float(cpl, "aperturediameter", PBRT_F(1.0));
        Float foc_dist = pbrt_param_get_one_float(cpl, "focusdistance", PBRT_F(10.0));
        if (!*lfile) {
            builder_set_err(b, b->cam_loc, "Realistic camera requires a lensfile.");
            return false;
        }
        char *resolved = resolve_asset_path(b->root_dir, b->cam_loc, lfile);
        bool ok = false;
        if (resolved) {
            const char *aperture = pbrt_param_get_one_string(cpl, "aperture", "");
            char *mask = (*aperture && !pbrt_realistic_builtin_aperture(aperture))
                             ? resolve_asset_path(b->root_dir, b->cam_loc, aperture) : nullptr;
            ok = pbrt_camera_init_realistic_with_aperture(&s->camera, &rfc, &s->film, sopen, sclose,
                                                        cam_med, resolved, foc_dist, ap_diam,
                                                        mask ? mask : aperture);
            sys_free(mask);
            sys_free(resolved);
        }
        if (!ok)
            builder_set_err(b, b->cam_loc, "Could not read realistic camera lensfile \"%s\".", lfile);
        return ok;
    }

    Float fov = pbrt_param_get_one_float(cpl, "fov", PBRT_F(90.0));
    return pbrt_camera_init_perspective(&s->camera, &rfc, &s->film, sopen, sclose,
                                        cam_med, fov, screen, lens_r, focal);
}

/* ============================================================================
 * 12. Phase 2: Scene Light Storage, Area Lights & Non-Area Lights
 * ============================================================================ */

/* Prepare explicit guides while the builder still owns the images and meshes.
 * A failure then follows normal scene cleanup, before any BVH is built. */
static bool prepare_blp_distributions(SceneBuilder *b, const PendingShape *shapes, i32 n) {
    for (i32 i = 0; i < n; ++i) {
        const PendingShape *sh = &shapes[i];
        if (sh->kind != PSHAPE_BLPMESH || sh->u.blp.emiss_raw_img_id < 0) continue;
        const RawImgEntry *img = &b->raw_imgs[sh->u.blp.emiss_raw_img_id];
        PbrtBilinearPatchMesh *mesh = sh->u.blp.mesh;
        mesh->image_dist = pbrt_blp_emission_distribution(&img->img);
        if (!mesh->image_dist) {
            builder_set_err(b, sh->loc, "Could not build distribution for emissionfilename \"%s\".", img->path);
            return false;
        }
    }
    return true;
}

static void transfer_light_images_to_scene(SceneBuilder *b, PbrtScene *s) {
    i32 n_keep = 0;
    for (i32 i = 0; i < b->n_raw_imgs; ++i)
        if (b->raw_imgs[i].keep_for_light && b->raw_imgs[i].loaded) ++n_keep;
    if (n_keep <= 0) return;

    s->owned_light_images = (CImage *)sys_alloc_zero((usize)n_keep * sizeof(CImage));
    if (!s->owned_light_images) return;
    s->n_owned_light_images = 0;
    for (i32 i = 0; i < b->n_raw_imgs; ++i) {
        if (b->raw_imgs[i].keep_for_light && b->raw_imgs[i].loaded) {
            i32 sid = s->n_owned_light_images++;
            s->owned_light_images[sid]  = b->raw_imgs[i].img;
            b->raw_imgs[i].scene_img_idx = sid;
            memset(&b->raw_imgs[i].img, 0, sizeof(CImage));
            b->raw_imgs[i].loaded = false;
        }
    }
}

static const CImage *get_scene_light_image(const SceneBuilder *b, const PbrtScene *s, i32 raw_id) {
    if (raw_id < 0 || raw_id >= b->n_raw_imgs) return nullptr;
    i32 sid = b->raw_imgs[raw_id].scene_img_idx;
    if (sid < 0 || sid >= s->n_owned_light_images) return nullptr;
    return &s->owned_light_images[sid];
}

typedef struct LightVec {
    PbrtLight *items;
    i32        count;
    i32        cap;
} LightVec;

static i32 light_vec_push(LightVec *lv, PbrtLight l) {
    if (lv->count >= lv->cap) {
        i32 nc = lv->cap ? lv->cap * 2 : 32;
        PbrtLight *np = (PbrtLight *)sys_realloc(lv->items, (usize)nc * sizeof(PbrtLight));
        if (!np) return -1;
        lv->items = np;
        lv->cap   = nc;
    }
    i32 idx = lv->count++;
    lv->items[idx] = l;
    return idx;
}

static Float compute_area_light_scale(const PendingAreaLight *pal, const CImage *img,
                                    const RGBColorSpace *img_cs, const PbrtSpecParam *L_spec,
                                    Float extra_scale, bool two_sided, Float area) {
    const PbrtParamList *pl = &pal->params;
    const RGBColorSpace *cs = pal->cs ? pal->cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    Float scale = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0)) * extra_scale;

    const RGBColorSpace *use_img_cs = img_cs ? img_cs : cs;
    PbrtSpecParam phot_spec = img ? pbrt_spec_param_named(use_img_cs->illuminant_id) : *L_spec;
    Float phot = pbrt_spec_param_to_photometric(&phot_spec);
    if (phot > PBRT_F(0.0)) scale /= phot;

    Float phi_v = pbrt_param_get_one_float(pl, "power", -PBRT_F(1.0));
    if (phi_v > PBRT_F(0.0) && area > PBRT_F(0.0)) {
        Float k_e = PBRT_F(1.0);
        if (img && img->width > 0 && img->height > 0 && (img->pixels_f32 || img->pixels_u8))
            k_e = pbrt_light_image_mean_luminance(img, use_img_cs);
        k_e *= (two_sided ? PBRT_F(2.0) : PBRT_F(1.0)) * area * PBRT_PI;
        if (k_e > PBRT_F(0.0)) scale *= phi_v / k_e;
    }
    return scale;
}

static i32 emit_diffuse_area_light(const SceneBuilder *b, const PbrtScene *s, LightVec *lv,
                                   const PendingAreaLight *pal, Transform render_from_light,
                                   PbrtLightShape lshape, i32 alpha_tex_id, bool alpha_const_zero,
                                   i32 outside_med) {
    if (lshape.area <= PBRT_F(0.0)) return -1;
    const PbrtParamList *pl = &pal->params;
    const RGBColorSpace *cs = pal->cs ? pal->cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    bool two_sided = pbrt_param_get_one_bool(pl, "twosided", false);

    const CImage *img = get_scene_light_image(b, s, pal->raw_img_id);
    const RGBColorSpace *img_cs = img ? pbrt_colorspace_get((PbrtColorSpaceId)img->colorspace) : cs;

    PbrtSpecParam L_spec = {};
    Float extra_scale = PBRT_F(1.0);
    if (!img) {
        if (!extract_spec_param(b, pl, "L", PBRT_RGB_SPEC_ILLUMINANT, cs, pal->loc,
                                &L_spec, &extra_scale)) {
            L_spec = pbrt_spec_param_named(cs->illuminant_id);
        }
    } else {
        L_spec = pbrt_spec_param_const(PBRT_F(1.0));
    }

    Float scale = compute_area_light_scale(pal, img, img_cs, &L_spec, extra_scale, two_sided, lshape.area);

    PbrtLight l;
    pbrt_light_init_diffuse_area(&l, render_from_light, lshape, L_spec, img, false, img_cs,
                                 scale, two_sided, alpha_tex_id, alpha_const_zero, outside_med);
    return light_vec_push(lv, l);
}

static void build_non_area_lights(const SceneBuilder *b, const PbrtScene *s, LightVec *lv) {
    for (i32 i = 0; i < b->n_lights; ++i) {
        const PendingLight *pl_ent = &b->lights[i];
        const PbrtParamList *pl = &pl_ent->params;
        const RGBColorSpace *cs = pl_ent->cs ? pl_ent->cs : pbrt_colorspace_get(PBRT_CS_SRGB);
        i32 med_id = (pl_ent->outside_med && pl_ent->outside_med[0])
                     ? simap_find(&b->named_med_map, pl_ent->outside_med)
                     : -1;

        PbrtLight light = {};
        if (c_streq(pl_ent->name, "point")) {
            PbrtSpecParam I;
            Float extra = PBRT_F(1.0);
            if (!extract_spec_param(b, pl, "I", PBRT_RGB_SPEC_ILLUMINANT, cs, pl_ent->loc, &I, &extra))
                I = pbrt_spec_param_named(cs->illuminant_id);
            Float sc = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0)) * extra;
            Float phot = pbrt_spec_param_to_photometric(&I);
            if (phot > PBRT_F(0.0)) sc /= phot;
            Float phi_v = pbrt_param_get_one_float(pl, "power", -PBRT_F(1.0));
            if (phi_v > PBRT_F(0.0)) sc *= phi_v / (PBRT_F(4.0) * PBRT_PI);
            Vec3f from = pbrt_param_get_one_point3(pl, "from", vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
            Transform rfl = xf_compose(pl_ent->render_from_light, xf_translate(from));
            pbrt_light_init_point(&light, rfl, I, sc, med_id);
            (void)light_vec_push(lv, light);
        } else if (c_streq(pl_ent->name, "distant")) {
            PbrtSpecParam L;
            Float extra = PBRT_F(1.0);
            if (!extract_spec_param(b, pl, "L", PBRT_RGB_SPEC_ILLUMINANT, cs, pl_ent->loc, &L, &extra))
                L = pbrt_spec_param_named(cs->illuminant_id);
            Float sc = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0)) * extra;
            Float phot = pbrt_spec_param_to_photometric(&L);
            if (phot > PBRT_F(0.0)) sc /= phot;
            Float E_v = pbrt_param_get_one_float(pl, "illuminance", -PBRT_F(1.0));
            if (E_v > PBRT_F(0.0)) sc *= E_v;

            Vec3f from = pbrt_param_get_one_point3(pl, "from", vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
            Vec3f to   = pbrt_param_get_one_point3(pl, "to",   vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
            Vec3f w = v3_norm(v3_sub(from, to));
            if (v3_len_sq(w) == PBRT_F(0.0)) w = vec3(PBRT_F(0.0), PBRT_F(0.0), -PBRT_F(1.0));
            Vec3f v1, v2;
            pbrt_coordinate_system(w, &v1, &v2);
            Mat4 m = {{
                { v1.x, v2.x, w.x, PBRT_F(0.0) },
                { v1.y, v2.y, w.y, PBRT_F(0.0) },
                { v1.z, v2.z, w.z, PBRT_F(0.0) },
                { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0) }
            }};
            Transform rfl = xf_compose(pl_ent->render_from_light, xf_from_mat4(m));
            pbrt_light_init_distant(&light, rfl, L, sc);
            (void)light_vec_push(lv, light);
        } else if (c_streq(pl_ent->name, "spot")) {
            PbrtSpecParam I;
            Float extra = PBRT_F(1.0);
            if (!extract_spec_param(b, pl, "I", PBRT_RGB_SPEC_ILLUMINANT, cs, pl_ent->loc, &I, &extra))
                I = pbrt_spec_param_named(cs->illuminant_id);
            Float sc = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0)) * extra;
            Float cone = pbrt_param_get_one_float(pl, "coneangle", PBRT_F(30.0));
            Float delta = pbrt_param_get_one_float(pl, "conedeltaangle", PBRT_F(5.0));
            Float falloff_start = cf_max(PBRT_F(0.0), cone - delta);
            Vec3f from = pbrt_param_get_one_point3(pl, "from", vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
            Vec3f to   = pbrt_param_get_one_point3(pl, "to",   vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
            Vec3f dir  = v3_norm(v3_sub(to, from));
            if (v3_len_sq(dir) == PBRT_F(0.0)) dir = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0));
            Frame fr = frame_from_z(dir);
            /* The computed inverse of the rounded frame differs from its
               transpose in the spot falloff region. */
            Mat4 to_z = {{
                { fr.x.x, fr.x.y, fr.x.z, 0 },
                { fr.y.x, fr.y.y, fr.y.z, 0 },
                { fr.z.x, fr.z.y, fr.z.z, 0 },
                { 0, 0, 0, 1 }
            }};
            Transform oriented = scene_compose(xf_translate(from), xf_invert(xf_from_mat4(to_z)));
            Transform rfl = scene_compose(pl_ent->render_from_light, oriented);
            Float phot = pbrt_spec_param_to_photometric(&I);
            if (phot > PBRT_F(0.0)) sc /= phot;
            Float phi_v = pbrt_param_get_one_float(pl, "power", -PBRT_F(1.0));
            if (phi_v > PBRT_F(0.0)) {
                Float ce = cf_cos(pbrt_radians(cone));
                Float cs_a = cf_cos(pbrt_radians(falloff_start));
                Float k_e = PBRT_F(2.0) * PBRT_PI * ((PBRT_F(1.0) - cs_a) + PBRT_F(0.5) * (cs_a - ce));
                if (k_e > PBRT_F(0.0)) sc *= phi_v / k_e;
            }
            pbrt_light_init_spot(&light, rfl, I, sc, cone, falloff_start, med_id);
            (void)light_vec_push(lv, light);
        } else if (c_streq(pl_ent->name, "projection")) {
            const CImage *img = get_scene_light_image(b, s, pl_ent->raw_img_id);
            if (!img || cimage_has_bad_pixels(img)) {
                builder_warn(b, pl_ent->loc, "projection light missing or invalid image");
                continue;
            }
            const RGBColorSpace *ics = pbrt_colorspace_get((PbrtColorSpaceId)img->colorspace);
            Float sc    = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            Float power = pbrt_param_get_one_float(pl, "power", -PBRT_F(1.0));
            Float fov   = pbrt_param_get_one_float(pl, "fov", PBRT_F(90.0));
            PbrtSpecParam ill = pbrt_spec_param_named(ics->illuminant_id);
            Float phot = pbrt_spec_param_to_photometric(&ill);
            if (phot > PBRT_F(0.0)) sc /= phot;

            Transform rfl = xf_compose(pl_ent->render_from_light, xf_scale(PBRT_F(1.0), -PBRT_F(1.0), PBRT_F(1.0)));
            if (pbrt_light_init_projection(&light, rfl, *img, false, ics, sc, fov, med_id)) {
                if (power > 0) {
                    Float k_e = pbrt_light_projection_power(&light);
                    if (k_e > 0) light.scale *= power / k_e;
                }
                (void)light_vec_push(lv, light);
            }
        } else if (c_streq(pl_ent->name, "goniometric")) {
            PbrtSpecParam I;
            Float extra = PBRT_F(1.0);
            if (!extract_spec_param(b, pl, "I", PBRT_RGB_SPEC_ILLUMINANT, cs, pl_ent->loc, &I, &extra))
                I = pbrt_spec_param_named(cs->illuminant_id);
            Float sc = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0)) * extra;
            Float phot = pbrt_spec_param_to_photometric(&I);
            if (phot > PBRT_F(0.0)) sc /= phot;
            const CImage *src_img = get_scene_light_image(b, s, pl_ent->raw_img_id);
            if (!src_img || (!src_img->pixels_f32 && !src_img->pixels_u8)) {
                /* Fallback to point light if no goniometric map provided */
                Float phi_v = pbrt_param_get_one_float(pl, "power", -PBRT_F(1.0));
                if (phi_v > PBRT_F(0.0)) sc *= phi_v / (PBRT_F(4.0) * PBRT_PI);
                pbrt_light_init_point(&light, pl_ent->render_from_light, I, sc, med_id);
                (void)light_vec_push(lv, light);
                continue;
            }
            CImage yimg;
            Float sum_y;
            if (!pbrt_light_goniometric_image(src_img, &yimg, &sum_y)) {
                pbrt_spec_param_destroy(&I);
                continue;
            }
            Float phi_v = pbrt_param_get_one_float(pl, "power", -PBRT_F(1.0));
            if (phi_v > 0 && sum_y > 0) {
                Float k_e = 4 * PBRT_PI * sum_y / (Float)((usize)yimg.width * yimg.height);
                sc *= phi_v / k_e;
            }
            Mat4 swap_yz = { .m = {{1,0,0,0}, {0,0,1,0}, {0,1,0,0}, {0,0,0,1}} };
            Transform rfl = xf_compose(pl_ent->render_from_light, xf_from_pair(swap_yz, swap_yz));
            if (pbrt_light_init_goniometric(&light, rfl, I, sc,
                                            yimg, true, med_id)) {
                (void)light_vec_push(lv, light);
            } else {
                c_image_free(&yimg);
                pbrt_spec_param_destroy(&I);
            }
        } else if (c_streq(pl_ent->name, "infinite")) {
            Float sc  = pbrt_param_get_one_float(pl, "scale", PBRT_F(1.0));
            Float E_v = pbrt_param_get_one_float(pl, "illuminance", -PBRT_F(1.0));
            u32 n_portal = 0;
            const Vec3f *portal_pts = pbrt_param_get_point3s(pl, "portal", &n_portal);
            bool has_portal = (portal_pts && n_portal == 4u);
            const CImage *img = get_scene_light_image(b, s, pl_ent->raw_img_id);

            PbrtSpecParam L_spec = {};
            Float extra = PBRT_F(1.0);
            bool has_L = extract_spec_param(b, pl, "L", PBRT_RGB_SPEC_ILLUMINANT, cs,
                                            pl_ent->loc, &L_spec, &extra);
            sc *= extra;

            if (!img && !has_portal) {
                if (!has_L) L_spec = pbrt_spec_param_named(cs->illuminant_id);
                Float phot = pbrt_spec_param_to_photometric(&L_spec);
                if (phot > PBRT_F(0.0)) sc /= phot;
                if (E_v > PBRT_F(0.0)) sc *= E_v / PBRT_PI;
                pbrt_light_init_uniform_infinite(&light, pl_ent->render_from_light, L_spec, sc);
                (void)light_vec_push(lv, light);
            } else {
                CImage synth_img = {};
                bool used_synth = false;
                const CImage *use_img = img;
                const RGBColorSpace *ics = nullptr;

                if (!use_img) {
                    /* Portal infinite light with uniform/blackbody L (e.g. kroken/lights.pbrt) */
                    if (!has_L) L_spec = pbrt_spec_param_named(cs->illuminant_id);
                    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
                    Vec3f xyz = pbrt_spec_param_to_xyz(&L_spec);
                    Vec3f rgb = mat3_mul_vec(srgb->rgb_from_xyz, xyz);
                    pbrt_spec_param_destroy(&L_spec);
                    synth_img.width = 1;
                    synth_img.height = 1;
                    synth_img.n_channels = 3;
                    synth_img.fmt = CIMG_FMT_FLOAT;
                    synth_img.colorspace = CIMG_CS_SRGB;
                    synth_img.pixels_f32 = (f32 *)sys_alloc(3u * sizeof(f32));
                    if (synth_img.pixels_f32) {
                        synth_img.pixels_f32[0] = (f32)rgb.x;
                        synth_img.pixels_f32[1] = (f32)rgb.y;
                        synth_img.pixels_f32[2] = (f32)rgb.z;
                    }
                    use_img    = &synth_img;
                    ics        = srgb;
                    used_synth = true;
                } else {
                    if (has_L) pbrt_spec_param_destroy(&L_spec);
                    ics = pbrt_colorspace_get((PbrtColorSpaceId)use_img->colorspace);
                }

                if (!use_img || (!use_img->pixels_f32 && !use_img->pixels_u8) || cimage_has_bad_pixels(use_img)) {
                    if (used_synth) c_image_free(&synth_img);
                    builder_warn(b, pl_ent->loc, "infinite light has invalid image");
                    continue;
                }

                PbrtSpecParam ill = pbrt_spec_param_named(ics->illuminant_id);
                Float phot = pbrt_spec_param_to_photometric(&ill);
                if (phot > PBRT_F(0.0)) sc /= phot;

                if (E_v > PBRT_F(0.0)) {
                    Float k_e = pbrt_light_image_illuminance(use_img, ics);
                    if (k_e > 0) sc *= E_v / k_e;
                }

                if (has_portal) {
                    Vec3f portal_render[4];
                    for (i32 k = 0; k < 4; ++k)
                        portal_render[k] = xf_point(&b->render_from_world, portal_pts[k]);
                    if (pbrt_light_init_portal_infinite(&light, pl_ent->render_from_light,
                                                        use_img, ics, sc, portal_render)) {
                        (void)light_vec_push(lv, light);
                    }
                    if (used_synth) c_image_free(&synth_img);
                } else {
                    if (pbrt_light_init_image_infinite(&light, pl_ent->render_from_light,
                                                       *use_img, used_synth, ics, sc)) {
                        (void)light_vec_push(lv, light);
                    } else if (used_synth) {
                        c_image_free(&synth_img);
                    }
                }
            }
        } else {
            builder_warn(b, pl_ent->loc, "unknown LightSource \"%s\"", pl_ent->name);
        }
    }
}

/* ============================================================================
 * 13. Phase 2: Geometry Materialization, Parallel BFS Displace, BLAS & TLAS
 * ============================================================================ */

typedef struct MeshStoreVec {
    PbrtTriangleMesh      **tris;
    i32                     n_tris, cap_tris;
    PbrtBilinearPatchMesh **blps;
    i32                     n_blps, cap_blps;
} MeshStoreVec;

static void mesh_store_add_tri(MeshStoreVec *ms, PbrtTriangleMesh *m) {
    if (!m) return;
    SCENE_VEC_GROW_VOID(ms->tris, ms->n_tris, ms->cap_tris, 1, PbrtTriangleMesh *);
    ms->tris[ms->n_tris++] = m;
}

static void mesh_store_add_blp(MeshStoreVec *ms, PbrtBilinearPatchMesh *m) {
    if (!m) return;
    SCENE_VEC_GROW_VOID(ms->blps, ms->n_blps, ms->cap_blps, 1, PbrtBilinearPatchMesh *);
    ms->blps[ms->n_blps++] = m;
}

typedef struct DispCbCtx {
    Transform               render_from_obj;
    const PbrtTextureStore *tex_store;
    i32                     disp_tex_id;
} DispCbCtx;

static Float scene_disp_dist_fn(const Float p0[3], const Float p1[3], void *raw) {
    const DispCbCtx *c = (const DispCbCtx *)raw;
    Vec3f v0 = xf_point(&c->render_from_obj, vec3(p0[0], p0[1], p0[2]));
    Vec3f v1 = xf_point(&c->render_from_obj, vec3(p1[0], p1[1], p1[2]));
    Vec3f d = v3_sub(v1, v0);
    Float scale = v3_max_comp(v3_abs(d));
    if (scale == 0 || !cf_isfinite(scale)) return scale;
    constexpr Float lo = sizeof(Float) == 4 ? 1e-18f : 1e-150;
    constexpr Float hi = sizeof(Float) == 4 ? 1e18f : 1e150;
    return scale >= lo && scale <= hi ? v3_len(d) : scale * v3_len(v3_div(d, scale));
}

typedef struct DispVertParCtx {
    Float                  *p;
    const Float            *n;
    const Float            *uv;
    const PbrtTextureStore *tex_store;
    i32                     disp_tex_id;
} DispVertParCtx;

static void disp_vert_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    DispVertParCtx *c = (DispVertParCtx *)raw;
    for (i64 i = s; i < e; ++i) {
        PbrtTexEvalCtx tctx = {};
        tctx.p  = vec3(c->p[3 * i + 0], c->p[3 * i + 1], c->p[3 * i + 2]);
        tctx.uv = vec2(c->uv[2 * i + 0], c->uv[2 * i + 1]);
        Float d = pbrt_tex_eval_float(c->tex_store, c->disp_tex_id, &tctx);
        c->p[3 * i + 0] += d * c->n[3 * i + 0];
        c->p[3 * i + 1] += d * c->n[3 * i + 1];
        c->p[3 * i + 2] += d * c->n[3 * i + 2];
    }
}

static void scene_disp_eval_fn(Float *p, const Float *n, const Float *uv, i32 n_verts, void *raw) {
    const DispCbCtx *c = (const DispCbCtx *)raw;
    if (!p || !n || !uv || n_verts <= 0 || c->disp_tex_id < 0) return;
    DispVertParCtx pctx = { p, n, uv, c->tex_store, c->disp_tex_id };
    if (n_verts >= 1024 && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, n_verts, 256, disp_vert_worker, &pctx);
    else
        disp_vert_worker(0, n_verts, 0, &pctx);
}

static i32 resolve_shape_material(const SceneBuilder *b, const PendingShape *sh) {
    if (sh->named_mat && sh->named_mat[0]) {
        i32 mid = simap_find(&b->named_mat_map, sh->named_mat);
        if (mid >= 0) return mid;
        builder_warn(b, sh->loc, "named material \"%s\" not found, using default", sh->named_mat);
        return 0;
    }
    if (sh->mat_pending_idx >= 0 && sh->mat_pending_idx < b->n_mats && b->pending_mat_to_id)
        return b->pending_mat_to_id[sh->mat_pending_idx];
    return 0;
}

static i32 resolve_shape_medium(const SceneBuilder *b, const char *name) {
    if (!name || !name[0]) return -1;
    return simap_find(&b->named_med_map, name);
}

/* v4's FloatScaledTexture::Create strips unit factors. Classify in creation
   order without rewriting textures shared with materials or other masks. */
enum { ALPHA_OTHER, ALPHA_ZERO, ALPHA_ONE };

static bool classify_area_alpha(SceneBuilder *b, const PbrtTextureStore *ts) {
    if (!b->n_area_lights || !b->float_tex_map.count) return true;
    u8 *kinds = (u8 *)sys_arena_alloc(&b->arena, (usize)ts->n_float, 1u);
    if (!kinds) return false;
    for (i32 i = 0; i < ts->n_float; ++i) {
        const PbrtFloatTex *t = &ts->float_texs[i];
        kinds[i] = ALPHA_OTHER;
        if (t->kind == PBRT_TEX_CONSTANT) {
            if (t->constant == 0) kinds[i] = ALPHA_ZERO;
            if (t->constant == 1) kinds[i] = ALPHA_ONE;
        }
    }
    for (i32 i = 0; i < b->n_texs; ++i) {
        const PendingTex *pt = &b->texs[i];
        if (pt->is_spectrum || pt->float_id < 0) continue;
        const PbrtFloatTex *t = &ts->float_texs[pt->float_id];
        if (t->kind == PBRT_TEX_CONSTANT && !c_streq(pt->texname, "constant")) {
            /* Missing images and unsupported textures use a black fallback. */
            kinds[pt->float_id] = ALPHA_OTHER;
        } else if (t->kind == PBRT_TEX_SCALE && t->scale.tex_a >= 0 && t->scale.tex_b >= 0) {
            u8 left = kinds[t->scale.tex_a], right = kinds[t->scale.tex_b];
            if (left == ALPHA_ONE) kinds[pt->float_id] = right;
            else if (right == ALPHA_ONE) kinds[pt->float_id] = left;
        }
    }
    b->area_alpha = kinds;
    return true;
}

static i32 resolve_shape_alpha(const SceneBuilder *b, PbrtTextureStore *ts, const PendingShape *sh,
                               bool *out_const_zero) {
    *out_const_zero = false;
    if (sh->alpha_tex_name && sh->alpha_tex_name[0]) {
        i32 tid = simap_find(&b->float_tex_map, sh->alpha_tex_name);
        if (tid >= 0) {
            *out_const_zero = b->area_alpha && b->area_alpha[tid] == ALPHA_ZERO;
            return tid;
        }
        builder_warn(b, sh->loc, "alpha texture \"%s\" not found", sh->alpha_tex_name);
        return -1;
    }
    if (sh->has_const_alpha) {
        *out_const_zero = sh->const_alpha == PBRT_F(0.0);
        return pbrt_tex_add_float_constant(ts, sh->const_alpha);
    }
    return -1;
}

static void materialize_trimesh_into_bvh(const SceneBuilder *b, PbrtScene *s,
                                         PbrtBVHBuilder *bvh_b, MeshStoreVec *ms,
                                         LightVec *lv, PbrtTriangleMesh *mesh,
                                         i32 mat_id, i32 area_light_idx,
                                         i32 med_in, i32 med_out, i32 alpha_id,
                                         bool alpha_const_zero, Transform xf,
                                         bool is_in_proto) {
    if (!mesh || mesh->n_tris <= 0) {
        if (mesh) { pbrt_trimesh_destroy(mesh); sys_free(mesh); }
        return;
    }
    mesh_store_add_tri(ms, mesh);
    u32 first_prim = bvh_b->n_prims;
    (void)pbrt_bvh_builder_add_trimesh(bvh_b, mesh, mat_id, -1, med_in, med_out, alpha_id);

    if (!is_in_proto && area_light_idx >= 0 && lv &&
        !pbrt_material_is_transparent(&s->materials, mat_id)) {
        const PendingAreaLight *pal = &b->area_lights[area_light_idx];
        bool flip = mesh->reverse_orientation ^ mesh->transform_swaps_handedness;
        for (i32 t = 0; t < mesh->n_tris; ++t) {
            i32 i0 = mesh->indices[3 * t + 0];
            i32 i1 = mesh->indices[3 * t + 1];
            i32 i2 = mesh->indices[3 * t + 2];
            Vec2f uv3[3];
            Vec3f n3[3];
            const Vec2f *uvp = nullptr;
            const Vec3f *np  = nullptr;
            if (mesh->uv) { uv3[0] = mesh->uv[i0]; uv3[1] = mesh->uv[i1]; uv3[2] = mesh->uv[i2]; uvp = uv3; }
            if (mesh->n)  { n3[0]  = mesh->n[i0];  n3[1]  = mesh->n[i1];  n3[2]  = mesh->n[i2];  np  = n3;  }
            i32 fi = mesh->face_indices ? mesh->face_indices[t] : 0;
            PbrtLightShape ls = pbrt_lshape_triangle(mesh->p[i0], mesh->p[i1], mesh->p[i2],
                                                     uvp, np, fi, flip);
            i32 lid = emit_diffuse_area_light(b, s, lv, pal, xf, ls, alpha_id,
                                              alpha_const_zero, med_out);
            if (lid >= 0) pbrt_bvh_builder_set_prim_area_light(bvh_b, first_prim + (u32)t, lid);
        }
    }
}

static void materialize_blpmesh_into_bvh(const SceneBuilder *b, PbrtScene *s,
                                         PbrtBVHBuilder *bvh_b, MeshStoreVec *ms,
                                         LightVec *lv, PbrtBilinearPatchMesh *mesh,
                                         i32 mat_id, i32 area_light_idx,
                                         i32 med_in, i32 med_out, i32 alpha_id,
                                         bool alpha_const_zero, Transform xf,
                                         bool is_in_proto) {
    if (!mesh || mesh->n_patches <= 0) {
        if (mesh) { pbrt_blpmesh_destroy(mesh); sys_free(mesh); }
        return;
    }
    mesh_store_add_blp(ms, mesh);
    u32 first_prim = bvh_b->n_prims;
    (void)pbrt_bvh_builder_add_blpmesh(bvh_b, mesh, mat_id, -1, med_in, med_out, alpha_id);

    if (!is_in_proto && area_light_idx >= 0 && lv &&
        !pbrt_material_is_transparent(&s->materials, mat_id)) {
        const PendingAreaLight *pal = &b->area_lights[area_light_idx];
        bool flip = mesh->reverse_orientation ^ mesh->transform_swaps_handedness;
        for (i32 p = 0; p < mesh->n_patches; ++p) {
            i32 i00 = mesh->indices[4 * p + 0];
            i32 i10 = mesh->indices[4 * p + 1];
            i32 i01 = mesh->indices[4 * p + 2];
            i32 i11 = mesh->indices[4 * p + 3];
            Vec2f uv4[4];
            Vec3f n4[4];
            const Vec2f *uvp = nullptr;
            const Vec3f *np  = nullptr;
            if (mesh->uv) {
                uv4[0] = mesh->uv[i00]; uv4[1] = mesh->uv[i10];
                uv4[2] = mesh->uv[i01]; uv4[3] = mesh->uv[i11];
                uvp = uv4;
            }
            if (mesh->n) {
                n4[0] = mesh->n[i00]; n4[1] = mesh->n[i10];
                n4[2] = mesh->n[i01]; n4[3] = mesh->n[i11];
                np = n4;
            }
            i32 fi = mesh->face_indices ? mesh->face_indices[p] : 0;
            PbrtLightShape ls = pbrt_lshape_blp(mesh->p[i00], mesh->p[i10],
                                                mesh->p[i01], mesh->p[i11],
                                                uvp, np, fi, flip);
            ls.blp.emission_distrib = mesh->image_dist;
            i32 lid = emit_diffuse_area_light(b, s, lv, pal, xf, ls, alpha_id,
                                              alpha_const_zero, med_out);
            if (lid >= 0) pbrt_bvh_builder_set_prim_area_light(bvh_b, first_prim + (u32)p, lid);
        }
    }
}

typedef struct TriXformParCtx {
    const Float     *src_p;
    const Float     *src_n;
    Vec3f           *dst_p;
    Vec3f           *dst_n;
    Transform        xf;
    bool             reverse_orientation;
} TriXformParCtx;

static void tri_xform_worker(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    TriXformParCtx *c = (TriXformParCtx *)raw;
    const Transform *xf = &c->xf;
    bool rev = c->reverse_orientation;
    if (c->src_p) {
        for (i64 i = s; i < e; ++i) {
            Vec3f po = vec3(c->src_p[3 * i + 0], c->src_p[3 * i + 1], c->src_p[3 * i + 2]);
            c->dst_p[i] = xf_point(xf, po);
        }
    } else {
        for (i64 i = s; i < e; ++i) {
            c->dst_p[i] = xf_point(xf, c->dst_p[i]);
        }
    }
    if (c->dst_n) {
        if (c->src_n) {
            for (i64 i = s; i < e; ++i) {
                Vec3f no = vec3(c->src_n[3 * i + 0], c->src_n[3 * i + 1], c->src_n[3 * i + 2]);
                Vec3f nw = xf_normal(xf, no);
                if (rev) nw = v3_neg(nw);
                c->dst_n[i] = nw;
            }
        } else {
            for (i64 i = s; i < e; ++i) {
                Vec3f nw = xf_normal(xf, c->dst_n[i]);
                if (rev) nw = v3_neg(nw);
                c->dst_n[i] = nw;
            }
        }
    }
}

/*
 * Fast TriQuadMesh -> PbrtTriangleMesh conversion:
 *  - When steal == true and tq has no quads, zero-copy steals p/n/uv/tri_indices/tri_face_indices
 *    and transforms vertices/normals in-place in parallel (saves GBs of copy & peak RSS on kroken!).
 *  - Otherwise copies and transforms in parallel when n_verts >= 16384.
 */
static bool trimesh_from_triquad_fast(CTriQuadMesh *tq, bool steal, const Transform *xf,
                                      bool reverse_orientation, PbrtTriangleMesh *out) {
    memset(out, 0, sizeof(*out));
    if (!tq || tq->n_verts <= 0 || tq->n_tris <= 0 || !tq->p || !tq->tri_indices)
        return false;

    out->n_verts                    = tq->n_verts;
    out->n_tris                     = tq->n_tris;
    out->reverse_orientation        = reverse_orientation;
    out->transform_swaps_handedness = xf->swaps_handedness;

    if (steal && tq->n_quads == 0) {
        static_assert(sizeof(Vec3f) == 3 * sizeof(Float), "Vec3f layout must match 3*Float");
        static_assert(sizeof(Vec2f) == 2 * sizeof(Float), "Vec2f layout must match 2*Float");
        out->p            = (Vec3f *)tq->p;            tq->p = nullptr;
        out->n            = (Vec3f *)tq->n;            tq->n = nullptr;
        out->uv           = (Vec2f *)tq->uv;           tq->uv = nullptr;
        out->indices      = tq->tri_indices;           tq->tri_indices = nullptr;
        out->face_indices = tq->tri_face_indices;      tq->tri_face_indices = nullptr;
        tq->n_verts = 0;
        tq->n_tris  = 0;

        TriXformParCtx pctx = { nullptr, nullptr, out->p, out->n, *xf, reverse_orientation };
        if (out->n_verts >= 16384 && sys_parallel_nthreads() > 1)
            sys_parallel_for(0, out->n_verts, 4096, tri_xform_worker, &pctx);
        else
            tri_xform_worker(0, out->n_verts, 0, &pctx);
        return true;
    }

    if (tq->n_verts < 16384)
        return pbrt_trimesh_from_triquad(tq, xf, reverse_orientation, out);

    out->p       = (Vec3f *)sys_alloc((usize)tq->n_verts * sizeof(Vec3f));
    out->indices = (i32 *)sys_alloc((usize)tq->n_tris * 3u * sizeof(i32));
    if (!out->p || !out->indices) { pbrt_trimesh_destroy(out); return false; }
    memcpy(out->indices, tq->tri_indices, (usize)tq->n_tris * 3u * sizeof(i32));

    if (tq->n) {
        out->n = (Vec3f *)sys_alloc((usize)tq->n_verts * sizeof(Vec3f));
        if (!out->n) { pbrt_trimesh_destroy(out); return false; }
    }
    if (tq->uv) {
        out->uv = (Vec2f *)sys_alloc((usize)tq->n_verts * sizeof(Vec2f));
        if (!out->uv) { pbrt_trimesh_destroy(out); return false; }
        memcpy(out->uv, tq->uv, (usize)tq->n_verts * sizeof(Vec2f));
    }
    if (tq->tri_face_indices) {
        out->face_indices = (i32 *)sys_alloc((usize)tq->n_tris * sizeof(i32));
        if (!out->face_indices) { pbrt_trimesh_destroy(out); return false; }
        memcpy(out->face_indices, tq->tri_face_indices, (usize)tq->n_tris * sizeof(i32));
    }

    TriXformParCtx pctx = { tq->p, tq->n, out->p, out->n, *xf, reverse_orientation };
    if (sys_parallel_nthreads() > 1)
        sys_parallel_for(0, tq->n_verts, 4096, tri_xform_worker, &pctx);
    else
        tri_xform_worker(0, tq->n_verts, 0, &pctx);
    return true;
}

static void materialize_shape(SceneBuilder *b, PbrtScene *s, PendingShape *sh,
                              PbrtBVHBuilder *bvh_b, MeshStoreVec *ms, LightVec *lv,
                              bool is_in_proto) {
    i32 mat_id  = resolve_shape_material(b, sh);
    i32 med_in  = resolve_shape_medium(b, sh->inside_med);
    i32 med_out = resolve_shape_medium(b, sh->outside_med);
    bool alpha_zero = false;
    i32 alpha_id = resolve_shape_alpha(b, &s->textures, sh, &alpha_zero);
    bool want_area = (!is_in_proto && sh->area_light_idx >= 0 && lv &&
                      !pbrt_material_is_transparent(&s->materials, mat_id));

    switch (sh->kind) {
    case PSHAPE_PLYMESH: {
        if (sh->u.ply.ply_cache_id < 0 || sh->u.ply.ply_cache_id >= b->n_ply_cache ||
            !b->ply_cache[sh->u.ply.ply_cache_id].loaded)
            return;
        PlyCacheEntry *pe = &b->ply_cache[sh->u.ply.ply_cache_id];
        pe->refcount--;
        bool last_ply_use = (pe->refcount <= 0);
        CTriQuadMesh disp_mesh = {};
        CTriQuadMesh *use_tq = &pe->mesh;
        bool is_disp = false;

        if (sh->u.ply.disp_tex_name && sh->u.ply.disp_tex_name[0]) {
            i32 disp_tid = simap_find(&b->float_tex_map, sh->u.ply.disp_tex_name);
            if (disp_tid >= 0) {
                DispCbCtx dctx = { sh->render_from_obj, &s->textures, disp_tid };
                if (c_triquad_displace(&pe->mesh, scene_disp_dist_fn, sh->u.ply.edge_length,
                                       scene_disp_eval_fn, &dctx, &disp_mesh)) {
                    use_tq  = &disp_mesh;
                    is_disp = true;
                    if (last_ply_use) {
                        c_triquad_free(&pe->mesh);
                        pe->loaded = false;
                    }
                } else {
                    builder_warn(b, sh->loc, "displacement failed on PLY \"%s\", using base mesh",
                                 pe->path);
                }
            } else {
                builder_warn(b, sh->loc, "displacement texture \"%s\" not found", sh->u.ply.disp_tex_name);
            }
        }

        bool can_steal_tri = (use_tq->n_quads == 0) && (is_disp || last_ply_use);
        if (use_tq->n_tris > 0 && use_tq->tri_indices) {
            PbrtTriangleMesh *tm = (PbrtTriangleMesh *)sys_alloc_zero(sizeof(PbrtTriangleMesh));
            if (tm && trimesh_from_triquad_fast(use_tq, can_steal_tri, &sh->render_from_obj,
                                                sh->reverse_orientation, tm)) {
                if (!is_disp && can_steal_tri) {
                    c_triquad_free(&pe->mesh);
                    pe->loaded = false;
                }
                materialize_trimesh_into_bvh(b, s, bvh_b, ms, lv, tm, mat_id, sh->area_light_idx,
                                             med_in, med_out, alpha_id, alpha_zero,
                                             sh->render_from_obj, is_in_proto);
            } else if (tm) {
                sys_free(tm);
            }
        }
        if (use_tq->n_quads > 0 && use_tq->quad_indices) {
            PbrtBilinearPatchMesh *bm =
                (PbrtBilinearPatchMesh *)sys_alloc_zero(sizeof(PbrtBilinearPatchMesh));
            if (bm && pbrt_blpmesh_from_triquad(use_tq, &sh->render_from_obj,
                                                sh->reverse_orientation, bm)) {
                materialize_blpmesh_into_bvh(b, s, bvh_b, ms, lv, bm, mat_id, sh->area_light_idx,
                                             med_in, med_out, alpha_id, alpha_zero,
                                             sh->render_from_obj, is_in_proto);
            } else if (bm) {
                sys_free(bm);
            }
        }
        if (is_disp) c_triquad_free(&disp_mesh);
        if (last_ply_use && pe->loaded) {
            c_triquad_free(&pe->mesh);
            pe->loaded = false;
        }
        break;
    }

    case PSHAPE_TRIMESH: {
        PbrtTriangleMesh *tm = sh->u.trimesh;
        sh->u.trimesh = nullptr; /* transfer ownership to scene */
        materialize_trimesh_into_bvh(b, s, bvh_b, ms, lv, tm, mat_id, sh->area_light_idx,
                                     med_in, med_out, alpha_id, alpha_zero,
                                     sh->render_from_obj, is_in_proto);
        break;
    }

    case PSHAPE_BLPMESH: {
        PbrtBilinearPatchMesh *bm = sh->u.blp.mesh;
        sh->u.blp.mesh = nullptr; /* transfer ownership to scene */
        materialize_blpmesh_into_bvh(b, s, bvh_b, ms, lv, bm, mat_id, sh->area_light_idx,
                                     med_in, med_out, alpha_id, alpha_zero,
                                     sh->render_from_obj, is_in_proto);
        break;
    }

    case PSHAPE_SPHERE: {
        i32 lid = -1;
        if (want_area) {
            const PendingAreaLight *pal = &b->area_lights[sh->area_light_idx];
            PbrtLightShape ls = pbrt_lshape_sphere(
                sh->u.sphere.render_from_obj, sh->u.sphere.radius, sh->u.sphere.z_min,
                sh->u.sphere.z_max, pbrt_degrees(sh->u.sphere.phi_max),
                sh->u.sphere.reverse_orientation ^ sh->u.sphere.render_from_obj.swaps_handedness);
            lid = emit_diffuse_area_light(b, s, lv, pal, sh->u.sphere.render_from_obj, ls,
                                          alpha_id, alpha_zero, med_out);
        }
        (void)pbrt_bvh_builder_add_sphere(bvh_b, &sh->u.sphere, mat_id, lid,
                                          med_in, med_out, alpha_id);
        break;
    }

    case PSHAPE_CYLINDER: {
        i32 lid = -1;
        if (want_area) {
            const PendingAreaLight *pal = &b->area_lights[sh->area_light_idx];
            PbrtLightShape ls = pbrt_lshape_cylinder(
                sh->u.cylinder.render_from_obj, sh->u.cylinder.radius, sh->u.cylinder.z_min,
                sh->u.cylinder.z_max, pbrt_degrees(sh->u.cylinder.phi_max),
                sh->u.cylinder.reverse_orientation ^ sh->u.cylinder.render_from_obj.swaps_handedness);
            lid = emit_diffuse_area_light(b, s, lv, pal, sh->u.cylinder.render_from_obj, ls,
                                          alpha_id, alpha_zero, med_out);
        }
        (void)pbrt_bvh_builder_add_cylinder(bvh_b, &sh->u.cylinder, mat_id, lid,
                                            med_in, med_out, alpha_id);
        break;
    }

    case PSHAPE_DISK: {
        i32 lid = -1;
        if (want_area) {
            const PendingAreaLight *pal = &b->area_lights[sh->area_light_idx];
            PbrtLightShape ls = pbrt_lshape_disk(
                sh->u.disk.render_from_obj, sh->u.disk.height, sh->u.disk.radius,
                sh->u.disk.inner_radius, pbrt_degrees(sh->u.disk.phi_max),
                sh->u.disk.reverse_orientation ^ sh->u.disk.render_from_obj.swaps_handedness);
            lid = emit_diffuse_area_light(b, s, lv, pal, sh->u.disk.render_from_obj, ls,
                                          alpha_id, alpha_zero, med_out);
        }
        (void)pbrt_bvh_builder_add_disk(bvh_b, &sh->u.disk, mat_id, lid,
                                        med_in, med_out, alpha_id);
        break;
    }

    case PSHAPE_CURVE: {
        if (b->pending_curves && sh->u.curve.count > 0u) {
            (void)pbrt_bvh_builder_add_curves_xf(bvh_b, &b->pending_curves[sh->u.curve.offset],
                                              (i32)sh->u.curve.count, &sh->render_from_obj,
                                              mat_id, -1, med_in, med_out, alpha_id);
            sh->u.curve.count = 0u;
        }
        break;
    }
    }
}

static void free_unclaimed_shapes(PendingShape *arr, i32 n);

typedef struct BlasBuildJob {
    PbrtBVHBuilder builder;
    PbrtBVH       *bvh;
    i32            proto_idx;
} BlasBuildJob;

static void build_blas_outer_worker(i64 idx, void *raw) {
    BlasBuildJob *jobs = (BlasBuildJob *)raw;
    BlasBuildJob *j = &jobs[idx];
    if (j->builder.n_prims > 0u) {
        j->bvh = (PbrtBVH *)sys_alloc_zero(sizeof(PbrtBVH));
        if (j->bvh && !pbrt_bvh_build_consume(&j->builder, j->bvh)) {
            pbrt_bvh_destroy(j->bvh);
            sys_free(j->bvh);
            j->bvh = nullptr;
        }
    }
    pbrt_bvh_builder_destroy(&j->builder);
}

/* Only call on the scene builder's own BVHs. Each materialized triangle
 * mesh belongs to one BVH, even when a prototype has many instances.
 * A mesh can span several groups, and one generic primitive is enough to
 * require all its original positions. Ordinary users of the BVH API may
 * supply borrowed meshes and must never have their buffers released. */
static void release_packed_positions(const PbrtBVH *bvh) {
    if (!bvh->n_trimeshes) return;
    bool *keep = sys_alloc_zero((usize)bvh->n_trimeshes * sizeof(bool));
    if (!keep) return;
    for (u32 i = 0; i < bvh->n_groups; ++i) {
        const PbrtShapeGroup *g = &bvh->groups[i];
        if (g->shape_kind == PBRT_SHAPE_TRIANGLE && g->area_light_id >= 0)
            keep[g->shape_id] = true;
    }
    for (u32 i = 0; i < bvh->n_generic_prims; ++i) {
        const PbrtShapeGroup *g = &bvh->groups[bvh->generic_refs[i].group_id];
        if (g->shape_kind == PBRT_SHAPE_TRIANGLE) keep[g->shape_id] = true;
    }
    for (u32 i = 0; i < bvh->n_trimeshes; ++i) {
        if (keep[i]) continue;
        PbrtTriangleMesh *mesh = (PbrtTriangleMesh *)bvh->trimeshes[i];
        sys_free(mesh->p);
        mesh->p = nullptr;
    }
    sys_free(keep);
}

static i64 add_instances(const SceneBuilder *b, PbrtBVHBuilder *builder,
                         const PendingInstance *instances, i32 n_instances) {
    i64 valid_instances = 0;
    for (i32 i = 0; i < n_instances; ++i) {
        const PendingInstance *pi = &instances[i];
        if (pi->proto_idx < 0 || pi->proto_idx >= b->n_protos) continue;
        const PbrtBVH *blas = b->protos[pi->proto_idx].blas;
        if (!blas || blas->n_nodes == 0u) continue;
        PbrtBVHInstance inst = {
            .blas                 = blas,
            .render_from_obj      = pi->render_from_obj,
            .anim_render_from_obj = pi->anim_render_from_obj,
            .material_override    = -1,
            .area_light_override  = -1,
            .medium_inside        = -1,
            .medium_outside       = -1,
            .has_medium_override  = false,
            .is_animated          = pi->is_animated,
        };
        if (pbrt_bvh_builder_add_instance(builder, &inst) != UINT32_MAX) ++valid_instances;
    }
    return valid_instances;
}

// Object definitions and animated shapes use the BVHAggregate constructor
// defaults. Accelerator parameters only control the top-level hierarchy.
// Keeping binary leaves separate determines which coincident hit survives.
static void init_prototype_builder(PbrtBVHBuilder *builder) {
    pbrt_bvh_builder_init(builder);
    builder->options.max_node_prims = 1;
}

static bool build_geometry_and_lights(SceneBuilder *b, PbrtScene *s) {
    if (!classify_area_alpha(b, &s->textures)) return false;
    MeshStoreVec ms = {};
    LightVec     lv = {};

    /*
     * 1. Prototype BLAS builds:
     *    - Giant prototypes (displaced or >= 32k est prims) are materialized and built
     *      one-by-one with pbrt_bvh_build_consume (full internal parallelism across all cores,
     *      zero concurrent BVH2 build-memory overlap -> slashes Peak RSS on kroken!).
     *    - Small prototypes are built concurrently via run_outer_parallel with consume build.
     */
    f64 blas_bvh_sec = 0.0;
    if (b->n_protos > 0) {
        s->blas_list = (PbrtBVH **)sys_alloc((usize)b->n_protos * sizeof(PbrtBVH *));
        if (!s->blas_list) return false;
        s->n_blas = 0;
    }

    /* Build leaf prototypes first. Only definitions with animated shapes
       depend on these BLASes and require a second pass. */
    i32 levels = b->n_protos > 0 ? 1 : 0;
    for (i32 level = 0; level < levels; ++level) {
        i32 n_small_jobs = 0;
        BlasBuildJob *small_jobs = (BlasBuildJob *)sys_alloc_zero((usize)b->n_protos * sizeof(BlasBuildJob));
        if (!small_jobs) return false;

        for (i32 p = 0; p < b->n_protos; ++p) {
            PendingProto *pr = &b->protos[p];
            if (pr->n_children > 0) {
                if (level == 0) {
                    levels = 2;
                    continue;
                }
            } else if (level != 0 || pr->n_shapes <= 0) continue;

            bool is_giant = false;
            u64 est_prims = 0;
            for (i32 k = 0; k < pr->n_shapes; ++k) {
                const PendingShape *sh = &pr->shapes[k];
                if (sh->kind == PSHAPE_PLYMESH) {
                    if (sh->u.ply.disp_tex_name && sh->u.ply.disp_tex_name[0]) {
                        is_giant = true;
                        break;
                    }
                    i32 pid = sh->u.ply.ply_cache_id;
                    if (pid >= 0 && pid < b->n_ply_cache && b->ply_cache[pid].loaded)
                        est_prims += (u64)b->ply_cache[pid].mesh.n_tris + (u64)b->ply_cache[pid].mesh.n_quads;
                } else if (sh->kind == PSHAPE_TRIMESH && sh->u.trimesh) {
                    est_prims += (u64)sh->u.trimesh->n_tris;
                } else if (sh->kind == PSHAPE_BLPMESH && sh->u.blp.mesh) {
                    est_prims += (u64)sh->u.blp.mesh->n_patches;
                } else if (sh->kind == PSHAPE_CURVE) {
                    est_prims += (u64)sh->u.curve.count * 8u;
                } else {
                    est_prims += 1u;
                }
                if (est_prims >= 32768u) {
                    is_giant = true;
                    break;
                }
            }

            if (is_giant) {
                PbrtBVHBuilder gb;
                init_prototype_builder(&gb);
                for (i32 k = 0; k < pr->n_shapes; ++k)
                    materialize_shape(b, s, &pr->shapes[k], &gb, &ms, nullptr, true);
                add_instances(b, &gb, pr->children, pr->n_children);
                free_unclaimed_shapes(pr->shapes, pr->n_shapes);
                pr->shapes = nullptr; pr->n_shapes = pr->cap_shapes = 0;

                if (gb.n_prims > 0u) {
                    f64 tg0 = sys_time_sec();
                    PbrtBVH *blas = (PbrtBVH *)sys_alloc_zero(sizeof(PbrtBVH));
                    bool ok = blas && pbrt_bvh_build_consume(&gb, blas);
                    blas_bvh_sec += sys_time_sec() - tg0;
                    if (ok && blas->n_nodes > 0u) {
                        if (b->opts.compact_meshes) release_packed_positions(blas);
                        pr->blas = blas;
                        if (s->blas_list) s->blas_list[s->n_blas++] = blas;
                    } else {
                        if (blas) { pbrt_bvh_destroy(blas); sys_free(blas); }
                        pbrt_bvh_builder_destroy(&gb);
                    }
                } else {
                    pbrt_bvh_builder_destroy(&gb);
                }
            } else {
                BlasBuildJob *j = &small_jobs[n_small_jobs++];
                j->proto_idx = p;
                init_prototype_builder(&j->builder);
                for (i32 k = 0; k < pr->n_shapes; ++k)
                    materialize_shape(b, s, &pr->shapes[k], &j->builder, &ms, nullptr, true);
                add_instances(b, &j->builder, pr->children, pr->n_children);
                free_unclaimed_shapes(pr->shapes, pr->n_shapes);
                pr->shapes = nullptr; pr->n_shapes = pr->cap_shapes = 0;
            }
        }

        if (n_small_jobs > 0) {
            f64 ts0 = sys_time_sec();
            run_outer_parallel(n_small_jobs, build_blas_outer_worker, small_jobs);
            blas_bvh_sec += sys_time_sec() - ts0;
            for (i32 i = 0; i < n_small_jobs; ++i) {
                if (small_jobs[i].bvh && small_jobs[i].bvh->n_nodes > 0u) {
                    if (b->opts.compact_meshes) release_packed_positions(small_jobs[i].bvh);
                    b->protos[small_jobs[i].proto_idx].blas = small_jobs[i].bvh;
                    if (s->blas_list) s->blas_list[s->n_blas++] = small_jobs[i].bvh;
                } else if (small_jobs[i].bvh) {
                    pbrt_bvh_destroy(small_jobs[i].bvh);
                    sys_free(small_jobs[i].bvh);
                }
            }
        }
        sys_free(small_jobs);
    }

    /* 2. Materialize all world shapes + area lights into TLAS builder. */
    PbrtBVHBuilder tlas_b;
    pbrt_bvh_builder_init(&tlas_b);
    tlas_b.options = b->accelerator;
    i64 n_world_shapes_saved = (i64)b->n_world_shapes;
    for (i32 i = 0; i < b->n_world_shapes; ++i) {
        materialize_shape(b, s, &b->world_shapes[i], &tlas_b, &ms, &lv, false);
    }

    /* 3. Add all ObjectInstances referencing non-empty BLASes to TLAS. */
    i64 valid_instances = add_instances(b, &tlas_b, b->instances, b->n_instances);

    /* Free temporary geometry/parse buffers immediately BEFORE TLAS build to minimize peak RSS */
    free_unclaimed_shapes(b->world_shapes, b->n_world_shapes);
    b->world_shapes = nullptr; b->n_world_shapes = b->cap_world_shapes = 0;
    sys_free(b->pending_curves);
    b->pending_curves = nullptr; b->n_pending_curves = b->cap_pending_curves = 0;
    for (i32 i = 0; i < b->n_ply_cache; ++i) {
        c_triquad_free(&b->ply_cache[i].mesh);
        b->ply_cache[i].loaded = false;
    }

    /* 4. Build top-level CWBVH8 (TLAS) */
    f64 t_tlas0 = sys_time_sec();
    s->bvh = (PbrtBVH *)sys_alloc_zero(sizeof(PbrtBVH));
    if (!s->bvh || !pbrt_bvh_build_consume(&tlas_b, s->bvh)) {
        pbrt_bvh_builder_destroy(&tlas_b);
        return false;
    }
    if (b->opts.compact_meshes) release_packed_positions(s->bvh);
    f64 t_tlas1 = sys_time_sec();

    s->bvh_time_sec = blas_bvh_sec + (t_tlas1 - t_tlas0);
    s->bounds       = pbrt_bvh_bounds(s->bvh);
    s->tri_meshes   = ms.tris;
    s->n_tri_meshes = ms.n_tris;
    s->blp_meshes   = ms.blps;
    s->n_blp_meshes = ms.n_blps;
    s->n_shapes     = n_world_shapes_saved;
    s->n_instances  = valid_instances;

    /* 5. Build non-area lights, preprocess all lights with final scene bounds & build LightSampler */
    build_non_area_lights(b, s, &lv);

    s->lights   = lv.items;
    s->n_lights = lv.count;

    if (s->n_lights > 0) {
        s->infinite_lights = (i32 *)sys_alloc((usize)s->n_lights * sizeof(i32));
        s->n_infinite_lights = 0;
        for (i32 i = 0; i < s->n_lights; ++i) {
            pbrt_light_preprocess(&s->lights[i], s->bounds);
            if (s->lights[i].type == PBRT_LTYPE_INFINITE && s->infinite_lights)
                s->infinite_lights[s->n_infinite_lights++] = i;
        }
        pbrt_light_sampler_init(&s->light_sampler, s->integrator.light_sampler_kind,
                                s->lights, s->n_lights);
    }

    return true;
}

/* ============================================================================
 * 14. Builder Lifecycle & Public Build / Destroy Entrypoints
 * ============================================================================ */

PbrtSceneOptions pbrt_scene_options_default(void) {
    return (PbrtSceneOptions){
        .spp_override            = 0,
        .has_crop_window         = false,
        .has_pixel_bounds        = false,
        .outfile_override        = nullptr,
        .seed                      = 0,
        .render_coord_sys          = PBRT_RENDER_CS_CAMERA_WORLD,
        .disable_pixel_jitter      = false,
        .disable_wavelength_jitter = false,
        .disable_texture_filtering = false,
        .disable_image_textures    = false,
        .force_diffuse             = false,
        .use_wavefront           = false,
        .n_threads               = 0,
        .quick_render            = false,
        .quiet                   = false,
        .displacement_edge_scale = PBRT_F(1.0),
        .compact_meshes          = false,
    };
}

static void builder_init(SceneBuilder *b, const char *root_dir, const PbrtSceneOptions *opts) {
    memset(b, 0, sizeof(*b));
    sys_arena_init(&b->arena, 256u * 1024u);
#if defined(_WIN32)
    b->root_dir = (root_dir && root_dir[0]) ? c_path_normalize(root_dir) : c_strdup(".");
#else
    b->root_dir = c_strdup((root_dir && root_dir[0]) ? root_dir : ".");
#endif
    b->opts     = opts ? *opts : pbrt_scene_options_default();
    if (!(b->opts.displacement_edge_scale > PBRT_F(0.0)))
        b->opts.displacement_edge_scale = PBRT_F(1.0);

    b->render_cs                 = b->opts.render_coord_sys;
    b->displacement_edge_scale   = b->opts.displacement_edge_scale;
    b->disable_pixel_jitter      = b->opts.disable_pixel_jitter;
    b->disable_wavelength_jitter = b->opts.disable_wavelength_jitter;
    b->disable_texture_filtering = b->opts.disable_texture_filtering;
    b->disable_image_textures    = b->opts.disable_image_textures;
    b->force_diffuse             = b->opts.force_diffuse;
    b->use_wavefront             = b->opts.use_wavefront;
    b->seed                      = b->opts.seed;

    b->render_from_world = xf_identity();
    b->world_from_render = xf_identity();
    b->cam_world_from_cam[0] = xf_identity();
    b->cam_world_from_cam[1] = xf_identity();
    b->cam_t0 = PBRT_F(0.0);
    b->cam_t1 = PBRT_F(1.0);
    b->active_proto      = -1;

    b->gs.ctm[0]            = xf_identity();
    b->gs.ctm[1]            = xf_identity();
    b->gs.active_xform_bits = 3u;
    b->gs.xform_start_time  = PBRT_F(0.0);
    b->gs.xform_end_time    = PBRT_F(1.0);
    b->gs.color_space       = pbrt_colorspace_get(PBRT_CS_SRGB);
    b->gs.current_mat_idx   = 0;

    b->filter_name     = "gaussian";
    b->film_name       = "rgb";
    b->film_cs         = pbrt_colorspace_get(PBRT_CS_SRGB);
    b->camera_name     = "perspective";
    b->camera_cs       = pbrt_colorspace_get(PBRT_CS_SRGB);
    b->sampler_name    = "zsobol";
    b->integrator_name = "volpath";

    simap_init(&b->coord_sys_map, 16u);
    simap_init(&b->raw_img_map, 64u);
    simap_init(&b->mm_cache_map, 64u);
    simap_init(&b->ptex_cache_map, 16u);
    simap_init(&b->ply_cache_map, 128u);
    simap_init(&b->nvdb_cache_map, 16u);
    simap_init(&b->bsdf_cache_map, 16u);
    simap_init(&b->proto_map, 64u);
    simap_init(&b->float_tex_map, 64u);
    simap_init(&b->spec_tex_map, 64u);
    simap_init(&b->named_mat_map, 64u);
    simap_init(&b->named_med_map, 16u);

    /* Material 0: default diffuse (0.5, 0.5, 0.5), matching pbrt-v4 */
    PbrtParamList empty = {};
    (void)add_pending_material(b, nullptr, "diffuse", &empty, (PbrtFileLoc){});
}

static void free_unclaimed_shapes(PendingShape *arr, i32 n) {
    if (!arr) return;
    for (i32 i = 0; i < n; ++i) {
        if (arr[i].kind == PSHAPE_TRIMESH && arr[i].u.trimesh) {
            pbrt_trimesh_destroy(arr[i].u.trimesh);
            sys_free(arr[i].u.trimesh);
        } else if (arr[i].kind == PSHAPE_BLPMESH && arr[i].u.blp.mesh) {
            if (arr[i].u.blp.mesh->image_dist) {
                pbrt_pc2d_destroy((PiecewiseConstant2D *)arr[i].u.blp.mesh->image_dist);
                sys_free((void *)arr[i].u.blp.mesh->image_dist);
            }
            pbrt_blpmesh_destroy(arr[i].u.blp.mesh);
            sys_free(arr[i].u.blp.mesh);
        }
    }
    sys_free(arr);
}

static void builder_destroy(SceneBuilder *b) {
    sys_free(b->root_dir);
    sys_free(b->stack);
    sys_free(b->coord_sys_list);

    for (i32 i = 0; i < b->n_raw_imgs; ++i) {
        if (b->raw_imgs[i].loaded) c_image_free(&b->raw_imgs[i].img);
        sys_free(b->raw_imgs[i].path);
    }
    sys_free(b->raw_imgs);

    for (i32 i = 0; i < b->n_mm_cache; ++i) {
        if (b->mm_cache[i].mm.levels) pbrt_mipmap_destroy(&b->mm_cache[i].mm);
    }
    sys_free(b->mm_cache);

    for (i32 i = 0; i < b->n_ptex_cache; ++i) {
        if (b->ptex_cache[i].ptx) c_ptex_close(b->ptex_cache[i].ptx);
        sys_free(b->ptex_cache[i].path);
    }
    sys_free(b->ptex_cache);

    for (i32 i = 0; i < b->n_ply_cache; ++i) {
        c_triquad_free(&b->ply_cache[i].mesh);
        sys_free(b->ply_cache[i].path);
    }
    sys_free(b->ply_cache);

    for (i32 i = 0; i < b->n_nvdb_cache; ++i) {
        sys_free(b->nvdb_cache[i].path);
        sys_free(b->nvdb_cache[i].grid_name);
    }
    sys_free(b->nvdb_cache);

    for (i32 i = 0; i < b->n_bsdf_cache; ++i) {
        if (b->bsdf_cache[i].data && !b->bsdf_cache[i].ownership_taken)
            pbrt_measured_brdf_destroy(b->bsdf_cache[i].data);
        sys_free(b->bsdf_cache[i].path);
    }
    sys_free(b->bsdf_cache);

    sys_free(b->texs);
    sys_free(b->mats);
    sys_free(b->meds);
    sys_free(b->lights);
    sys_free(b->area_lights);
    free_unclaimed_shapes(b->world_shapes, b->n_world_shapes);
    sys_free(b->pending_curves);
    for (i32 i = 0; i < b->n_protos; ++i) {
        free_unclaimed_shapes(b->protos[i].shapes, b->protos[i].n_shapes);
        sys_free(b->protos[i].children);
    }
    sys_free(b->protos);
    sys_free(b->instances);

    sys_free(b->spec_tex_ids);
    sys_free(b->pending_mat_to_id);

    simap_destroy(&b->coord_sys_map);
    simap_destroy(&b->raw_img_map);
    simap_destroy(&b->mm_cache_map);
    simap_destroy(&b->ptex_cache_map);
    simap_destroy(&b->ply_cache_map);
    simap_destroy(&b->nvdb_cache_map);
    simap_destroy(&b->bsdf_cache_map);
    simap_destroy(&b->proto_map);
    simap_destroy(&b->float_tex_map);
    simap_destroy(&b->spec_tex_map);
    simap_destroy(&b->named_mat_map);
    simap_destroy(&b->named_med_map);

    sys_arena_destroy(&b->arena);
    memset(b, 0, sizeof(*b));
}

static void ensure_thread_pool(const PbrtSceneOptions *opts) {
    if (opts && opts->n_threads > 0) {
        if (sys_parallel_nthreads() != opts->n_threads)
            sys_parallel_init(opts->n_threads);
    } else if (sys_parallel_nthreads() <= 1 && sys_num_cpus() > 1) {
        sys_parallel_init(0);
    }
}

static bool finalize_builder_into_scene(SceneBuilder *b, f64 parse_sec,
                                        PbrtScene *s, PbrtParseError *out_err) {
    f64 t_build0 = sys_time_sec();
    memset(s, 0, sizeof(*s));
    pbrt_tex_store_init(&s->textures);
    pbrt_mat_store_init(&s->materials);
    pbrt_medium_store_init(&s->media);

    s->render_from_world         = b->render_from_world;
    s->world_from_render         = b->world_from_render;
    s->disable_pixel_jitter      = b->disable_pixel_jitter;
    s->disable_wavelength_jitter = b->disable_wavelength_jitter;
    s->disable_texture_filtering = b->disable_texture_filtering;
    s->force_diffuse             = b->force_diffuse;
    s->use_wavefront             = b->use_wavefront;
    s->parse_time_sec            = parse_sec;

    if (!build_film_sampler_integrator(b, s)) {
        builder_set_err(b, (PbrtFileLoc){}, "failed to initialize film/sampler/integrator");
        goto fail;
    }

    load_all_assets_parallel(b, s);
    /* Report failures in scene order after all mesh workers have joined. */
    for (i32 i = 0; i < b->n_ply_cache; ++i) {
        const PlyCacheEntry *pe = &b->ply_cache[i];
        if (!pe->loaded) {
            builder_set_err(b, pe->loc, "Could not read PLY file \"%s\".", pe->path);
            goto fail;
        }
        if (pe->mesh.n_tris == 0 && pe->mesh.n_quads == 0) {
            builder_set_err(b, pe->loc, "PLY file \"%s\" contains no triangles or quads.", pe->path);
            goto fail;
        }
    }
    bool has_emission_maps = false;
    for (i32 i = 0; i < b->n_raw_imgs; ++i) {
        const RawImgEntry *img = &b->raw_imgs[i];
        if (!img->emission_loc.line) continue;
        has_emission_maps = true;
        if (!img->loaded) {
            builder_set_err(b, img->emission_loc, "Could not read emissionfilename \"%s\".", img->path);
            goto fail;
        }
    }
    if (has_emission_maps) {
        if (!prepare_blp_distributions(b, b->world_shapes, b->n_world_shapes)) goto fail;
        for (i32 i = 0; i < b->n_protos; ++i)
            if (!prepare_blp_distributions(b, b->protos[i].shapes, b->protos[i].n_shapes)) goto fail;
    }
    transfer_light_images_to_scene(b, s);
    build_all_textures(b, s);
    build_all_materials(b, s);
    if (!build_all_media(b, s)) goto fail;

    if (!build_camera(b, s)) {
        builder_set_err(b, b->cam_loc, "failed to initialize camera");
        goto fail;
    }

    s->film.camera_metadata = pbrt_camera_metadata(&s->camera, &s->render_from_world);

    if (!build_geometry_and_lights(b, s)) {
        builder_set_err(b, (PbrtFileLoc){}, "failed to build scene geometry / BVH");
        goto fail;
    }

    pbrt_mat_store_bake(&s->materials, &s->textures);
    if (s->bvh) {
        for (u32 gi = 0; gi < s->bvh->n_groups; ++gi) {
            PbrtShapeGroup *g = &s->bvh->groups[gi];
            if (g->shape_kind != PBRT_SHAPE_INSTANCE &&
                g->area_light_id < 0 && g->alpha_tex_id < 0 &&
                (g->material_id < 0 ||
                 (g->material_id < s->materials.n_materials &&
                  s->materials.materials[g->material_id].kind == PBRT_MAT_NONE))) {
                g->flags |= 1u;
            }
        }
    }
    s->build_time_sec = sys_time_sec() - t_build0;
    return true;

fail:
    if (out_err && b->err.has_error) pbrt_parse_error_copy(out_err, &b->err);
    pbrt_scene_destroy(s);
    return false;
}

bool pbrt_scene_build_file(const char *path, const PbrtSceneOptions *opts,
                           PbrtScene *out_scene, PbrtParseError *out_err) {
    if (out_err) memset(out_err, 0, sizeof(*out_err));
    if (!path || !out_scene) return false;
    memset(out_scene, 0, sizeof(*out_scene));

    ensure_thread_pool(opts);

    char *dir = c_streq(path, "-") ? c_strdup(".") : c_path_dirname(path);
    SceneBuilder b;
    builder_init(&b, dir, opts);
    sys_free(dir);

    setup_parser_target(&b);

    f64 t0 = sys_time_sec();
    PbrtParseError perr = {};
    bool parsed = pbrt_parse_file(path, &b.target, &perr);
    f64 parse_sec = sys_time_sec() - t0;

    if (!parsed || b.had_error) {
        if (out_err) {
            if (perr.has_error) pbrt_parse_error_copy(out_err, &perr);
            else if (b.err.has_error) pbrt_parse_error_copy(out_err, &b.err);
        }
        builder_destroy(&b);
        return false;
    }

    bool ok = finalize_builder_into_scene(&b, parse_sec, out_scene, out_err);
    builder_destroy(&b);
    return ok;
}

bool pbrt_scene_build_string(const char *src, usize len, const char *filename,
                             const PbrtSceneOptions *opts,
                             PbrtScene *out_scene, PbrtParseError *out_err) {
    if (out_err) memset(out_err, 0, sizeof(*out_err));
    if (!src || !out_scene) return false;
    memset(out_scene, 0, sizeof(*out_scene));

    ensure_thread_pool(opts);

    char *dir = (filename && filename[0] && filename[0] != '<')
                ? c_path_dirname(filename)
                : c_strdup(".");
    SceneBuilder b;
    builder_init(&b, dir, opts);
    sys_free(dir);

    setup_parser_target(&b);

    f64 t0 = sys_time_sec();
    PbrtParseError perr = {};
    bool parsed = pbrt_parse_string(src, len, filename ? filename : "<string>", &b.target, &perr);
    f64 parse_sec = sys_time_sec() - t0;

    if (!parsed || b.had_error) {
        if (out_err) {
            if (perr.has_error) pbrt_parse_error_copy(out_err, &perr);
            else if (b.err.has_error) pbrt_parse_error_copy(out_err, &b.err);
        }
        builder_destroy(&b);
        return false;
    }

    bool ok = finalize_builder_into_scene(&b, parse_sec, out_scene, out_err);
    builder_destroy(&b);
    return ok;
}

void pbrt_scene_destroy(PbrtScene *s) {
    if (!s) return;

    pbrt_light_sampler_destroy(&s->light_sampler);
    if (s->lights) {
        for (i32 i = 0; i < s->n_lights; ++i)
            pbrt_light_destroy(&s->lights[i]);
        sys_free(s->lights);
    }
    sys_free(s->infinite_lights);

    if (s->bvh) {
        pbrt_bvh_destroy(s->bvh);
        sys_free(s->bvh);
    }
    if (s->blas_list) {
        for (i32 i = 0; i < s->n_blas; ++i) {
            if (s->blas_list[i]) {
                pbrt_bvh_destroy(s->blas_list[i]);
                sys_free(s->blas_list[i]);
            }
        }
        sys_free(s->blas_list);
    }
    if (s->tri_meshes) {
        for (i32 i = 0; i < s->n_tri_meshes; ++i) {
            if (s->tri_meshes[i]) {
                pbrt_trimesh_destroy(s->tri_meshes[i]);
                sys_free(s->tri_meshes[i]);
            }
        }
        sys_free(s->tri_meshes);
    }
    if (s->blp_meshes) {
        for (i32 i = 0; i < s->n_blp_meshes; ++i) {
            if (s->blp_meshes[i]) {
                if (s->blp_meshes[i]->image_dist) {
                    pbrt_pc2d_destroy((PiecewiseConstant2D *)s->blp_meshes[i]->image_dist);
                    sys_free((void *)s->blp_meshes[i]->image_dist);
                }
                pbrt_blpmesh_destroy(s->blp_meshes[i]);
                sys_free(s->blp_meshes[i]);
            }
        }
        sys_free(s->blp_meshes);
    }

    pbrt_medium_store_destroy(&s->media);
    pbrt_mat_store_destroy(&s->materials);
    pbrt_tex_store_destroy(&s->textures);

    if (s->owned_light_images) {
        for (i32 i = 0; i < s->n_owned_light_images; ++i)
            c_image_free(&s->owned_light_images[i]);
        sys_free(s->owned_light_images);
    }
    if (s->owned_nvdb_grids) {
        for (i32 i = 0; i < s->n_owned_nvdb_grids; ++i)
            c_nanovdb_free(s->owned_nvdb_grids[i]);
        sys_free(s->owned_nvdb_grids);
    }

    pbrt_camera_destroy(&s->camera);
    pbrt_sampler_destroy(&s->sampler);
    pbrt_film_destroy(&s->film);
    sys_free(s->integrator.function_output);
    sys_free(s->integrator.function_image);
    sys_free(s->out_filename);

    memset(s, 0, sizeof(*s));
}

/* ============================================================================
 * 15. Runtime Integrator Query Helpers (Intersect, IntersectTr, Visibility, BSDF, BSSRDF)
 * ============================================================================ */

bool pbrt_scene_intersect(const PbrtScene *s, Ray ray, Float t_max, Float alpha_u,
                          SurfaceInteraction *out_si, Float *out_t_hit) {
    if (!s || !s->bvh) return false;
    return pbrt_bvh_intersect(s->bvh, ray, t_max, pbrt_tex_eval_alpha,
                              (void *)&s->textures, alpha_u, out_si, out_t_hit);
}

bool pbrt_scene_intersect_p(const PbrtScene *s, Ray ray, Float t_max, Float alpha_u) {
    if (!s || !s->bvh) return false;
    return pbrt_bvh_intersect_p(s->bvh, ray, t_max, pbrt_tex_eval_alpha,
                                (void *)&s->textures, alpha_u);
}

bool pbrt_scene_intersect_tr(const PbrtScene *s, Ray ray, Float t_max,
                             const SampledWavelengths *swl, PbrtRNG *rng, Float alpha_u,
                             SurfaceInteraction *out_si, Float *out_t_hit,
                             SampledSpectrum *out_tr) {
    SampledSpectrum tr = spec_splat(PBRT_F(1.0));
    if (!s || !s->bvh) {
        if (out_tr) *out_tr = tr;
        return false;
    }

    Float total_t = PBRT_F(0.0);
    Float rem_t   = t_max;

    for (i32 step = 0; step < 1024; ++step) {
        SurfaceInteraction si;
        Float t_hit = rem_t;
        bool hit = pbrt_bvh_intersect(s->bvh, ray, rem_t, pbrt_tex_eval_alpha,
                                      (void *)&s->textures, alpha_u, &si, &t_hit);

        if (ray.medium_id >= 0 && swl && rng && !spec_is_zero(tr)) {
            Float seg_t = hit ? t_hit : rem_t;
            if (seg_t > PBRT_F(0.0) && cf_isfinite(seg_t)) {
                const PbrtMedium *med = pbrt_medium_store_get_const(&s->media, ray.medium_id);
                if (med) tr = tr * pbrt_medium_tr_ratio(med, ray, seg_t, rng, swl);
            }
        }

        if (!hit) {
            if (out_tr) *out_tr = tr;
            return false;
        }

        total_t += t_hit;

        if (!pbrt_material_is_transparent(&s->materials, si.material_id)) {
            if (out_si) *out_si = si;
            if (out_t_hit) *out_t_hit = total_t;
            if (out_tr) *out_tr = tr;
            return true;
        }

        if (cf_isfinite(rem_t)) {
            rem_t -= t_hit;
            if (!(rem_t > PBRT_F(0.0))) {
                if (out_tr) *out_tr = tr;
                return false;
            }
        }

        i32 next_med = si_get_medium(&si, ray.d, ray.medium_id);
        Vec3f next_o = pbrt_offset_ray_origin(si.p, si.p_err, si.n, ray.d);
        ray = ray_make(next_o, ray.d, ray.time, next_med);
    }

    if (out_tr) *out_tr = tr;
    return false;
}

static SampledSpectrum scene_tr_visibility(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 inside, i32 outside,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         PbrtRNG *rng, Float (*get_1d)(void *),
                                         void *ctx, Float alpha_u) {
    if (!s) return spec_splat(PBRT_F(1.0));
    PbrtRNG tracking_rng;

    Vec3f cur_o  = pbrt_offset_ray_origin(p0, err0, n0, v3_sub(p1, p0));
    SampledSpectrum tr = spec_splat(PBRT_F(1.0)), inv_w = spec_splat(PBRT_F(1.0));
    const Float t_max = PBRT_F(1.0) - PBRT_SHADOW_EPS;

    Vec3f target = pbrt_offset_ray_origin(p1, err1, n1, v3_sub(cur_o, p1));
    i32 cur_med = pbrt_boundary_medium(n0, v3_sub(target, cur_o), inside, outside);
    for (i32 step = 0; step < 1024; ++step) {
        Vec3f dir = v3_sub(target, cur_o);
        if (dir.x == 0 && dir.y == 0 && dir.z == 0) break;
        Ray ray = ray_make(cur_o, dir, time, cur_med);
        SurfaceInteraction si;
        Float t_hit = t_max;
        bool hit = s->bvh && pbrt_bvh_intersect(s->bvh, ray, t_max, pbrt_tex_eval_alpha,
                                                 (void *)&s->textures, alpha_u, &si, &t_hit);

        if (hit && !pbrt_material_is_transparent(&s->materials, si.material_id))
            return spec_zero();

        if (cur_med >= 0 && swl && (rng || get_1d)) {
            Float seg_t = hit ? t_hit : t_max;
            const PbrtMedium *med = pbrt_medium_store_get_const(&s->media, cur_med);
            if (med && seg_t > PBRT_F(0.0)) {
                if (!rng) {
                    Float seq = get_1d(ctx);
                    Float offset = get_1d(ctx);
                    tracking_rng = pbrt_rng_from_samples(seq, offset);
                    rng = &tracking_rng;
                }
                // Match the rounded exit point of the unnormalized shadow ray.
                ray.d = v3_sub(ray_at(ray, seg_t), cur_o);
                if (!pbrt_medium_accumulate_tr(med, ray, rng, swl, &tr, &inv_w))
                    return spec_zero();
            }
        }
        if (!hit) break;

        cur_o = pbrt_offset_ray_origin(si.p, si.p_err, si.n, v3_sub(p1, si.p));
        if (v3_dot(v3_sub(target, cur_o), dir) <= PBRT_F(0.0)) break;
        target = pbrt_offset_ray_origin(p1, err1, n1, v3_sub(cur_o, p1));
        cur_med = si_get_medium(&si, v3_sub(target, cur_o), cur_med);
    }

    Float avg = spec_avg(inv_w);
    return avg > 0 ? tr / spec_splat(avg) : spec_zero();
}

SampledSpectrum pbrt_scene_tr_visibility(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 med0,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         PbrtRNG *rng, Float alpha_u) {
    return scene_tr_visibility(s, p0, err0, n0, med0, med0, p1, err1, n1, time, swl,
                               rng, nullptr, nullptr, alpha_u);
}

SampledSpectrum pbrt_scene_tr_visibility_sampled(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 med0,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         Float (*get_1d)(void *), void *ctx, Float alpha_u) {
    return scene_tr_visibility(s, p0, err0, n0, med0, med0, p1, err1, n1, time, swl,
                               nullptr, get_1d, ctx, alpha_u);
}

SampledSpectrum pbrt_scene_tr_visibility_boundary(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 inside, i32 outside,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         Float (*get_1d)(void *), void *ctx, Float alpha_u) {
    return scene_tr_visibility(s, p0, err0, n0, inside, outside, p1, err1, n1, time, swl,
                               nullptr, get_1d, ctx, alpha_u);
}

bool pbrt_scene_eval_bsdf(const PbrtScene *s, SurfaceInteraction *si,
                          SampledWavelengths *swl, bool allow_multi, Float u_mix,
                          PbrtBSDF *out_bsdf, TabulatedBSSRDF *out_bssrdf,
                          bool *out_has_bssrdf) {
    if (out_has_bssrdf) *out_has_bssrdf = false;
    if (!s || !si || !swl) return false;
    return pbrt_material_eval_bsdf(&s->materials, &s->textures, si->material_id, si, swl,
                                   allow_multi, u_mix, out_bsdf, out_bssrdf, out_has_bssrdf);
}

bool pbrt_scene_sample_bssrdf_sp(const PbrtScene *s, i32 material_id,
                                 const TabulatedBSSRDF *bssrdf, Float time,
                                 Float u1, Vec2f u2, PbrtSampler *sampler, BSSRDFSample *out_sample) {
    if (!s || !s->bvh || !bssrdf || !out_sample) return false;
    PbrtBVHBSSRDFProbeCtx probe_ctx = {
        .bvh                = s->bvh,
        .target_material_id = material_id,
        .time               = time,
        .alpha_fn           = pbrt_tex_eval_alpha,
        .alpha_ctx          = (void *)&s->textures,
        .alpha_u            = PBRT_ALPHA_U_HASH,
    };
    return pbrt_bssrdf_sample_sp(bssrdf, u1, u2, sampler, pbrt_bvh_probe_bssrdf, &probe_ctx, out_sample);
}
