// c/src/apps/imgtool_main.c — Zero-CRT C23 `imgtool` CLI (pbrt-v4 & pbrt-ll parity).
// Supports: info, diff (MAE/MSE/MRSE/RMSE/FLIP), convert/acesfilmic, makesky (Hosek-Wilkie),
//           average/avg, assemble, bloom, falsecolor (Viridis/Inferno/Plasma/Magma),
//           whitebalance (Bradford), cat, error, splitn, scalenormalmap/scalen, pad,
//           makeequiarea, makeemitters, noisybit, help.

#include "codec/codec.h"
#include "core/spectrum.h"
#include "core/vecmath.h"
#include "data/tables.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"

// ============================================================================
// 1. Parallel Pool Lifecycle, Logging & String/Parsing Utilities
// ============================================================================

static bool g_imgtool_par_init = false;

static void ensure_parallel_pool(void) {
    if (!g_imgtool_par_init) {
        sys_parallel_init(0);
        g_imgtool_par_init = true;
    }
}

static void shutdown_parallel_pool(void) {
    if (g_imgtool_par_init) {
        sys_parallel_cleanup();
        g_imgtool_par_init = false;
    }
}

PBRT_INLINE char img_lower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static bool img_streq_ci(const char *a, const char *b) {
    if (!a || !b) return false;
    while (*a && *b) {
        if (img_lower(*a) != img_lower(*b)) return false;
        ++a;
        ++b;
    }
    return *a == '\0' && *b == '\0';
}

static bool img_ends_with_ci(const char *s, const char *suffix) {
    if (!s || !suffix) return false;
    usize sl = strlen(s), xl = strlen(suffix);
    if (xl > sl) return false;
    const char *p = s + sl - xl;
    for (usize i = 0; i < xl; ++i) {
        if (img_lower(p[i]) != img_lower(suffix[i])) return false;
    }
    return true;
}

static bool img_parse_i32(const char *s, i32 *out) {
    if (!s || !*s) return false;
    const char *ep = nullptr;
    i64 v = c_strtoll(s, &ep, 10);
    if (!ep || ep == s || *ep != '\0') return false;
    if (v < INT32_MIN || v > INT32_MAX) return false;
    *out = (i32)v;
    return true;
}

static bool img_parse_f32(const char *s, f32 *out) {
    if (!s || !*s) return false;
    const char *ep = nullptr;
    f64 v = c_strtod(s, &ep);
    if (!ep || ep == s || *ep != '\0') return false;
    *out = (f32)v;
    return true;
}

static bool img_parse_f64(const char *s, f64 *out) {
    if (!s || !*s) return false;
    const char *ep = nullptr;
    f64 v = c_strtod(s, &ep);
    if (!ep || ep == s || *ep != '\0') return false;
    *out = v;
    return true;
}

static bool img_parse_csv_i32(const char *s, i32 *out, i32 expected) {
    if (!s || !*s) return false;
    const char *p = s;
    for (i32 i = 0; i < expected; ++i) {
        const char *comma = c_strchr(p, ',');
        char tok[64];
        usize len = comma ? (usize)(comma - p) : strlen(p);
        if (len == 0 || len >= sizeof(tok)) return false;
        memcpy(tok, p, len);
        tok[len] = '\0';
        if (!img_parse_i32(tok, &out[i])) return false;
        if (i + 1 < expected) {
            if (!comma) return false;
            p = comma + 1;
        } else {
            if (comma) return false;
        }
    }
    return true;
}

static bool img_parse_csv_f32(const char *s, f32 *out, i32 expected) {
    if (!s || !*s) return false;
    const char *p = s;
    for (i32 i = 0; i < expected; ++i) {
        const char *comma = c_strchr(p, ',');
        char tok[64];
        usize len = comma ? (usize)(comma - p) : strlen(p);
        if (len == 0 || len >= sizeof(tok)) return false;
        memcpy(tok, p, len);
        tok[len] = '\0';
        if (!img_parse_f32(tok, &out[i])) return false;
        if (i + 1 < expected) {
            if (!comma) return false;
            p = comma + 1;
        } else {
            if (comma) return false;
        }
    }
    return true;
}

// Generic CLI flag matching: supports -name, --name, -name=val, --name=val (case-insensitive)
static bool match_flag_name(const char *arg, const char *name, const char **eq_val) {
    if (!arg || arg[0] != '-') return false;
    const char *p = arg + 1;
    if (*p == '-') ++p;
    usize nl = strlen(name);
    for (usize i = 0; i < nl; ++i) {
        if (!p[i] || img_lower(p[i]) != img_lower(name[i]))
            return false;
    }
    if (p[nl] == '\0') {
        *eq_val = nullptr;
        return true;
    }
    if (p[nl] == '=') {
        *eq_val = p + nl + 1;
        return true;
    }
    return false;
}

static bool parse_bool_flag(i32 *idx, i32 argc, char **argv, const char *name, bool *out, bool *err) {
    const char *eq = nullptr;
    if (!match_flag_name(argv[*idx], name, &eq))
        return false;
    if (!eq) {
        *out = true;
        return true;
    }
    if (img_streq_ci(eq, "true") || c_streq(eq, "1") || img_streq_ci(eq, "yes")) {
        *out = true;
        return true;
    }
    if (img_streq_ci(eq, "false") || c_streq(eq, "0") || img_streq_ci(eq, "no")) {
        *out = false;
        return true;
    }
    c_eprintf("imgtool: invalid boolean value \"%s\" for --%s\n", eq, name);
    *err = true;
    (void)argc;
    return true;
}

static bool parse_str_flag(i32 *idx, i32 argc, char **argv, const char *name, const char **out, bool *err) {
    const char *eq = nullptr;
    if (!match_flag_name(argv[*idx], name, &eq))
        return false;
    if (eq) {
        *out = eq;
        return true;
    }
    if (*idx + 1 >= argc) {
        c_eprintf("imgtool: missing value after --%s\n", name);
        *err = true;
        return true;
    }
    *out = argv[++(*idx)];
    return true;
}

static bool parse_i32_flag(i32 *idx, i32 argc, char **argv, const char *name, i32 *out, bool *err) {
    const char *val = nullptr;
    if (!parse_str_flag(idx, argc, argv, name, &val, err))
        return false;
    if (*err) return true;
    if (!img_parse_i32(val, out)) {
        c_eprintf("imgtool: invalid integer \"%s\" for --%s\n", val, name);
        *err = true;
    }
    return true;
}

static bool parse_f32_flag(i32 *idx, i32 argc, char **argv, const char *name, f32 *out, bool *err) {
    const char *val = nullptr;
    if (!parse_str_flag(idx, argc, argv, name, &val, err))
        return false;
    if (*err) return true;
    if (!img_parse_f32(val, out)) {
        c_eprintf("imgtool: invalid float \"%s\" for --%s\n", val, name);
        *err = true;
    }
    return true;
}

static bool parse_f64_flag(i32 *idx, i32 argc, char **argv, const char *name, f64 *out, bool *err) {
    const char *val = nullptr;
    if (!parse_str_flag(idx, argc, argv, name, &val, err))
        return false;
    if (*err) return true;
    if (!img_parse_f64(val, out)) {
        c_eprintf("imgtool: invalid float \"%s\" for --%s\n", val, name);
        *err = true;
    }
    return true;
}

// ============================================================================
// 2. Directory Prefix Matching via Raw Linux SYS_GETDENTS64 (217)
// ============================================================================

typedef struct {
    char **items;
    usize  count;
    usize  cap;
} StrList;

static void strlist_free(StrList *sl) {
    if (!sl) return;
    for (usize i = 0; i < sl->count; ++i)
        sys_free(sl->items[i]);
    sys_free(sl->items);
    sl->items = nullptr;
    sl->count = 0;
    sl->cap = 0;
}

static bool strlist_push(StrList *sl, char *owned_str) {
    if (!owned_str) return false;
    if (sl->count == sl->cap) {
        usize ncap = sl->cap ? sl->cap * 2 : 16;
        char **ni = (char **)sys_realloc(sl->items, ncap * sizeof(char *));
        if (!ni) {
            sys_free(owned_str);
            return false;
        }
        sl->items = ni;
        sl->cap = ncap;
    }
    sl->items[sl->count++] = owned_str;
    return true;
}

static void strlist_sort(StrList *sl) {
    // Shell sort (deterministic, zero-allocation, fast for thousands of filenames)
    usize n = sl->count;
    for (usize gap = n / 2; gap > 0; gap /= 2) {
        for (usize i = gap; i < n; ++i) {
            char *tmp = sl->items[i];
            usize j = i;
            while (j >= gap && strcmp(sl->items[j - gap], tmp) > 0) {
                sl->items[j] = sl->items[j - gap];
                j -= gap;
            }
            sl->items[j] = tmp;
        }
    }
}

typedef struct {
    StrList    *out;
    const char *dir_path;
    const char *file_prefix;
    usize       pfx_len;
    bool        has_dir;
    bool        ok;
} ImgMatchCtx;

static bool img_match_cb(const char *dname, bool is_dir, void *raw) {
    if (is_dir) return true;
    ImgMatchCtx *c = (ImgMatchCtx *)raw;
    if (strncmp(dname, c->file_prefix, c->pfx_len) != 0)
        return true;
    char *full = nullptr;
    if (c->has_dir) {
        usize dl = strlen(c->dir_path);
        usize fl = strlen(dname);
        bool need_slash = (dl > 0 && c->dir_path[dl - 1] != '/' && c->dir_path[dl - 1] != '\\');
        full = (char *)sys_alloc(dl + (need_slash ? 1 : 0) + fl + 1);
        if (full) {
            memcpy(full, c->dir_path, dl);
            usize o = dl;
            if (need_slash) full[o++] = '/';
            memcpy(full + o, dname, fl + 1);
        }
    } else {
        full = c_strdup(dname);
    }
    if (!strlist_push(c->out, full)) {
        c->ok = false;
        return false;
    }
    return true;
}

static bool img_matching_filenames(const char *base_prefix, StrList *out) {
    memset(out, 0, sizeof(*out));
    if (!base_prefix || !*base_prefix) return false;

    const char *slash = nullptr;
    for (const char *p = base_prefix; *p; ++p) {
        if (*p == '/' || *p == '\\')
            slash = p;
    }
    char *dir_path = nullptr;
    const char *file_prefix = base_prefix;
    bool has_dir = false;
    if (slash) {
        has_dir = true;
        usize dlen = (usize)(slash - base_prefix);
        if (dlen == 0) {
            dir_path = c_strdup("/");
        } else {
            dir_path = c_strndup(base_prefix, dlen);
        }
        file_prefix = slash + 1;
    } else {
        dir_path = c_strdup(".");
    }
    if (!dir_path) return false;

    ImgMatchCtx ctx = {
        .out = out,
        .dir_path = dir_path,
        .file_prefix = file_prefix,
        .pfx_len = strlen(file_prefix),
        .has_dir = has_dir,
        .ok = true,
    };
    if (!sys_list_dir(dir_path, img_match_cb, &ctx) || !ctx.ok) {
        sys_free(dir_path);
        strlist_free(out);
        return false;
    }

    sys_free(dir_path);
    strlist_sort(out);
    return true;
}

// ============================================================================
// 3. Lightweight ColorSpace Registry & Spectral Math (no 38MB rgb2spec blobs!)
// ============================================================================

static bool          g_img_cs_ready = false;
static RGBColorSpace g_img_cs[4];

static void img_cs_build_from_primaries(RGBColorSpace *cs, PbrtColorSpaceId id, const char *name,
                                        Vec2f r, Vec2f g, Vec2f b, Vec2f w) {
    cs->id = id;
    cs->name = name;
    cs->r = r;
    cs->g = g;
    cs->b = b;
    cs->w = w;
    cs->illuminant_id = -1;
    cs->rgb2spec_blob = nullptr;

    Vec3f W = pbrt_xy_to_xyz(w, 1.0f);
    Vec3f R = pbrt_xy_to_xyz(r, 1.0f);
    Vec3f G = pbrt_xy_to_xyz(g, 1.0f);
    Vec3f B = pbrt_xy_to_xyz(b, 1.0f);

    Mat3 rgb_mat = {{
        { R.x, G.x, B.x },
        { R.y, G.y, B.y },
        { R.z, G.z, B.z }
    }};
    Mat3 rgb_inv;
    if (!mat3_inverse(rgb_mat, &rgb_inv)) {
        cs->xyz_from_rgb = mat3_identity();
        cs->rgb_from_xyz = mat3_identity();
        return;
    }
    Vec3f C = mat3_mul_vec(rgb_inv, W);
    Mat3 diag = {{
        { C.x, 0.0f, 0.0f },
        { 0.0f, C.y, 0.0f },
        { 0.0f, 0.0f, C.z }
    }};
    cs->xyz_from_rgb = mat3_mul(rgb_mat, diag);
    if (!mat3_inverse(cs->xyz_from_rgb, &cs->rgb_from_xyz))
        cs->rgb_from_xyz = mat3_identity();
}

static void img_cs_init_named(RGBColorSpace *cs, PbrtColorSpaceId id, const char *name,
                              Vec2f r, Vec2f g, Vec2f b, const char *illum_name) {
    i32 iid = pbrt_find_named_spectrum_id(illum_name);
    f64 wx = 0.0, wy = 0.0, wz = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        f64 iv = (f64)pbrt_named_spectrum_eval(iid, lam);
        wx += iv * (f64)g_spec_CIE_X[k];
        wy += iv * (f64)g_spec_CIE_Y[k];
        wz += iv * (f64)g_spec_CIE_Z[k];
    }
    Vec3f W = { (Float)(wx / PBRT_CIE_Y_INTEGRAL),
                (Float)(wy / PBRT_CIE_Y_INTEGRAL),
                (Float)(wz / PBRT_CIE_Y_INTEGRAL) };
    img_cs_build_from_primaries(cs, id, name, r, g, b, pbrt_xyz_to_xy(W));
    cs->illuminant_id = iid;
}

static void img_ensure_colorspaces(void) {
    if (g_img_cs_ready) return;
    img_cs_init_named(&g_img_cs[PBRT_CS_SRGB], PBRT_CS_SRGB, "sRGB",
                      vec2(PBRT_F(0.64), PBRT_F(0.33)), vec2(PBRT_F(0.30), PBRT_F(0.60)), vec2(PBRT_F(0.15), PBRT_F(0.06)), "stdillum-D65");
    img_cs_init_named(&g_img_cs[PBRT_CS_DCI_P3], PBRT_CS_DCI_P3, "DCI-P3",
                      vec2(PBRT_F(0.68), PBRT_F(0.32)), vec2(PBRT_F(0.265), PBRT_F(0.690)), vec2(PBRT_F(0.15), PBRT_F(0.06)), "stdillum-D65");
    img_cs_init_named(&g_img_cs[PBRT_CS_REC2020], PBRT_CS_REC2020, "rec2020",
                      vec2(PBRT_F(0.708), PBRT_F(0.292)), vec2(PBRT_F(0.170), PBRT_F(0.797)), vec2(PBRT_F(0.131), PBRT_F(0.046)), "stdillum-D65");
    img_cs_init_named(&g_img_cs[PBRT_CS_ACES2065_1], PBRT_CS_ACES2065_1, "ACES",
                      vec2(PBRT_F(0.7347), PBRT_F(0.2653)), vec2(PBRT_F(0.0), PBRT_F(1.0)), vec2(PBRT_F(0.0001), PBRT_F(-0.077)), "illum-acesD60");
    g_img_cs_ready = true;
}

static const RGBColorSpace *img_cs_get(CImgColorSpace id) {
    img_ensure_colorspaces();
    u32 u = (u32)id;
    return &g_img_cs[u < 4u ? u : 0u];
}

static const RGBColorSpace *img_cs_find_strict(const char *name, CImgColorSpace *out_id) {
    img_ensure_colorspaces();
    if (!name) return nullptr;
    if (img_streq_ci(name, "srgb")) {
        if (out_id) *out_id = CIMG_CS_SRGB;
        return &g_img_cs[PBRT_CS_SRGB];
    }
    if (img_streq_ci(name, "dci-p3") || img_streq_ci(name, "dcip3")) {
        if (out_id) *out_id = CIMG_CS_DCI_P3;
        return &g_img_cs[PBRT_CS_DCI_P3];
    }
    if (img_streq_ci(name, "rec2020")) {
        if (out_id) *out_id = CIMG_CS_REC2020;
        return &g_img_cs[PBRT_CS_REC2020];
    }
    if (img_streq_ci(name, "aces2065-1") || img_streq_ci(name, "aces")) {
        if (out_id) *out_id = CIMG_CS_ACES2065_1;
        return &g_img_cs[PBRT_CS_ACES2065_1];
    }
    return nullptr;
}

static void img_cs_to_chroma8(const RGBColorSpace *cs, f32 out[8]) {
    out[0] = cs->r.x; out[1] = cs->r.y;
    out[2] = cs->g.x; out[3] = cs->g.y;
    out[4] = cs->b.x; out[5] = cs->b.y;
    out[6] = cs->w.x; out[7] = cs->w.y;
}

static bool img_chroma_near(f32 a, f32 b) {
    if (a == b) return true;
    f32 ab = c_fabsf(b);
    if (ab < 1e-6f) return c_fabsf(a - b) < 1e-3f;
    return c_fabsf((a - b) / b) < 1e-3f;
}

static bool img_chroma8_match(const f32 a[8], const f32 b[8]) {
    for (i32 i = 0; i < 8; ++i)
        if (!img_chroma_near(a[i], b[i])) return false;
    return true;
}

static bool img_detect_std_colorspace(const f32 c[8], CImgColorSpace *out_id) {
    img_ensure_colorspaces();
    for (i32 k = 0; k < 4; ++k) {
        f32 ref[8];
        img_cs_to_chroma8(&g_img_cs[k], ref);
        if (img_chroma8_match(c, ref)) {
            *out_id = (CImgColorSpace)k;
            return true;
        }
    }
    return false;
}

// Exact pbrt-v4 ConvertRGBColorSpace (NO Bradford adaptation!)
static Mat3 img_convert_cs_mat(const RGBColorSpace *from, const RGBColorSpace *to) {
    if (from == to) return mat3_identity();
    f32 ca[8], cb[8];
    img_cs_to_chroma8(from, ca);
    img_cs_to_chroma8(to, cb);
    if (img_chroma8_match(ca, cb)) return mat3_identity();
    return mat3_mul(to->rgb_from_xyz, from->xyz_from_rgb);
}

static i32 img_find_named_spectrum_ci(const char *name) {
    if (!name) return -1;
    for (i32 i = 0; i < g_named_spectra_count; ++i) {
        if (img_streq_ci(name, g_named_spectra[i].name))
            return i;
    }
    return -1;
}

static Vec3f img_named_spectrum_to_xyz(i32 spec_id) {
    f64 sx = 0.0, sy = 0.0, sz = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        f64 v = (f64)pbrt_named_spectrum_eval(spec_id, lam);
        sx += v * (f64)g_spec_CIE_X[k];
        sy += v * (f64)g_spec_CIE_Y[k];
        sz += v * (f64)g_spec_CIE_Z[k];
    }
    return vec3((Float)(sx / PBRT_CIE_Y_INTEGRAL),
                (Float)(sy / PBRT_CIE_Y_INTEGRAL),
                (Float)(sz / PBRT_CIE_Y_INTEGRAL));
}

static Vec3f img_daylight_d_to_xyz(f32 temperature) {
    f64 sx = 0.0, sy = 0.0, sz = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        f64 v = (f64)pbrt_cie_d_spectrum(temperature, lam);
        sx += v * (f64)g_spec_CIE_X[k];
        sy += v * (f64)g_spec_CIE_Y[k];
        sz += v * (f64)g_spec_CIE_Z[k];
    }
    return vec3((Float)(sx / PBRT_CIE_Y_INTEGRAL),
                (Float)(sy / PBRT_CIE_Y_INTEGRAL),
                (Float)(sz / PBRT_CIE_Y_INTEGRAL));
}

// Exact pbrt-v4 PiecewiseLinearSpectrum::operator()(lambda) (returns 0 outside [lam[0], lam[n-1]]!)
static Vec3f img_pwl_to_xyz_zero_outside(const f32 *lam, const f32 *val, i32 n) {
    f64 sx = 0.0, sy = 0.0, sz = 0.0;
    f32 lmin = lam[0], lmax = lam[n - 1];
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 w = PBRT_LAMBDA_MIN + (f32)k;
        if (w < lmin || w > lmax) continue;
        usize o = pbrt_find_interval_f32((usize)n, lam, w);
        f32 t = (w - lam[o]) / (lam[o + 1] - lam[o]);
        f64 v = (f64)f32_lerp(t, val[o], val[o + 1]);
        sx += v * (f64)g_spec_CIE_X[k];
        sy += v * (f64)g_spec_CIE_Y[k];
        sz += v * (f64)g_spec_CIE_Z[k];
    }
    return vec3((Float)(sx / PBRT_CIE_Y_INTEGRAL),
                (Float)(sy / PBRT_CIE_Y_INTEGRAL),
                (Float)(sz / PBRT_CIE_Y_INTEGRAL));
}

// ============================================================================
// 4. Unified Image + Rich Metadata (ImgDoc), EXR Peek/Write & Radiance HDR Writer
// ============================================================================

enum : i32 {
    IMG_MAX_CH     = 64,
    IMG_MAX_STRS   = 32,
    IMG_MAX_SVEC   = 32,
    IMG_MAX_SV_ELE = 16,
};

typedef struct {
    char key[64];
    char val[256];
} ImgStrKV;

typedef struct {
    char key[64];
    char vals[IMG_MAX_SV_ELE][128];
    i32  count;
} ImgStrVecKV;

typedef struct {
    bool           has_colorspace;
    bool           custom_colorspace;
    CImgColorSpace cs_id;
    f32            chroma[8];
    bool           has_full_res;
    i32            full_w, full_h;
    bool           has_pixel_bounds;
    i32            pb_x0, pb_y0, pb_x1, pb_y1;
    bool           has_render_time;
    f32            render_time_sec;
    bool           has_spp;
    i32            spp;
    bool           has_mse;
    f32            mse;
    bool           has_cam_from_world;
    f32            cam_from_world[16];
    bool           has_ndc_from_world;
    f32            ndc_from_world[16];
    char           ch_names[IMG_MAX_CH][64];
    i32            n_ch_names;
    ImgStrKV       strings[IMG_MAX_STRS];
    i32            n_strings;
    ImgStrVecKV    strvecs[IMG_MAX_SVEC];
    i32            n_strvecs;
} ImgMeta;

typedef struct {
    CImage  img;
    ImgMeta meta;
} ImgDoc;

static void imgdoc_free(ImgDoc *doc) {
    if (!doc) return;
    c_image_free(&doc->img);
    memset(&doc->meta, 0, sizeof(doc->meta));
}

static void imgmeta_set_default_channels(ImgMeta *m, i32 nc) {
    m->n_ch_names = nc > IMG_MAX_CH ? IMG_MAX_CH : nc;
    if (nc == 1) {
        c_snprintf(m->ch_names[0], 64, "Y");
    } else if (nc == 2) {
        c_snprintf(m->ch_names[0], 64, "Y");
        c_snprintf(m->ch_names[1], 64, "A");
    } else if (nc == 3) {
        c_snprintf(m->ch_names[0], 64, "R");
        c_snprintf(m->ch_names[1], 64, "G");
        c_snprintf(m->ch_names[2], 64, "B");
    } else if (nc == 4) {
        c_snprintf(m->ch_names[0], 64, "R");
        c_snprintf(m->ch_names[1], 64, "G");
        c_snprintf(m->ch_names[2], 64, "B");
        c_snprintf(m->ch_names[3], 64, "A");
    } else {
        for (i32 c = 0; c < m->n_ch_names; ++c)
            c_snprintf(m->ch_names[c], 64, "ch%d", c);
    }
}

static void imgmeta_resolve_cs(const ImgMeta *m, RGBColorSpace *out) {
    if (m && m->has_colorspace) {
        if (m->custom_colorspace) {
            img_cs_build_from_primaries(out, PBRT_CS_SRGB, "custom",
                                        vec2(m->chroma[0], m->chroma[1]),
                                        vec2(m->chroma[2], m->chroma[3]),
                                        vec2(m->chroma[4], m->chroma[5]),
                                        vec2(m->chroma[6], m->chroma[7]));
            return;
        }
        *out = *img_cs_get(m->cs_id);
        return;
    }
    *out = *img_cs_get(CIMG_CS_SRGB);
}

static void imgmeta_set_std_cs(ImgMeta *m, CImgColorSpace id) {
    m->has_colorspace = true;
    m->custom_colorspace = false;
    m->cs_id = id;
    img_cs_to_chroma8(img_cs_get(id), m->chroma);
}

static void imgmeta_add_strvec1(ImgMeta *m, const char *key, const char *val) {
    if (m->n_strvecs >= IMG_MAX_SVEC) return;
    ImgStrVecKV *kv = &m->strvecs[m->n_strvecs++];
    c_snprintf(kv->key, sizeof(kv->key), "%s", key);
    c_snprintf(kv->vals[0], sizeof(kv->vals[0]), "%s", val);
    kv->count = 1;
}

PBRT_INLINE u32 img_rd_u32(const u8 *p) { u32 v; memcpy(&v, p, 4); return v; }
PBRT_INLINE i32 img_rd_i32(const u8 *p) { i32 v; memcpy(&v, p, 4); return v; }
PBRT_INLINE f32 img_rd_f32(const u8 *p) { f32 v; memcpy(&v, p, 4); return v; }

static isize img_strnlen_z(const u8 *p, usize max_len) {
    for (usize i = 0; i < max_len; ++i)
        if (p[i] == 0) return (isize)i;
    return -1;
}

static void img_peek_exr_meta(const u8 *data, usize sz, i32 img_nc, ImgMeta *m) {
    if (sz < 10) return;
    usize pos = 8;
    char raw_names[IMG_MAX_CH][64];
    i32 n_raw = 0;

    while (pos < sz) {
        if (data[pos] == 0) {
            ++pos;
            break;
        }
        isize nlen = img_strnlen_z(data + pos, sz - pos);
        if (nlen <= 0) break;
        const char *aname = (const char *)(data + pos);
        pos += (usize)nlen + 1;
        if (pos >= sz) break;

        isize tlen = img_strnlen_z(data + pos, sz - pos);
        if (tlen <= 0) break;
        const char *atype = (const char *)(data + pos);
        pos += (usize)tlen + 1;
        if (pos + 4 > sz) break;

        u32 asz = img_rd_u32(data + pos);
        pos += 4;
        if ((usize)asz > sz - pos) break;
        const u8 *aval = data + pos;

        if (c_streq(aname, "channels") && c_streq(atype, "chlist")) {
            usize cp = 0;
            while (cp < asz && aval[cp] != 0) {
                isize cl = img_strnlen_z(aval + cp, asz - cp);
                if (cl <= 0 || cp + (usize)cl + 1 + 16 > asz) break;
                if (n_raw < IMG_MAX_CH) {
                    usize copy_l = (usize)cl < 63 ? (usize)cl : 63;
                    memcpy(raw_names[n_raw], aval + cp, copy_l);
                    raw_names[n_raw][copy_l] = '\0';
                    ++n_raw;
                }
                cp += (usize)cl + 1 + 16;
            }
        } else if (c_streq(aname, "dataWindow") && asz == 16) {
            m->has_pixel_bounds = true;
            m->pb_x0 = img_rd_i32(aval + 0);
            m->pb_y0 = img_rd_i32(aval + 4);
            m->pb_x1 = img_rd_i32(aval + 8) + 1;
            m->pb_y1 = img_rd_i32(aval + 12) + 1;
        } else if (c_streq(aname, "displayWindow") && asz == 16) {
            m->has_full_res = true;
            i32 x0 = img_rd_i32(aval + 0), y0 = img_rd_i32(aval + 4);
            i32 x1 = img_rd_i32(aval + 8), y1 = img_rd_i32(aval + 12);
            m->full_w = x1 - x0 + 1;
            m->full_h = y1 - y0 + 1;
        } else if (c_streq(aname, "chromaticities") && asz == 32) {
            m->has_colorspace = true;
            for (i32 k = 0; k < 8; ++k)
                m->chroma[k] = img_rd_f32(aval + (usize)k * 4);
            CImgColorSpace det = CIMG_CS_SRGB;
            if (img_detect_std_colorspace(m->chroma, &det)) {
                m->custom_colorspace = false;
                m->cs_id = det;
            } else {
                m->custom_colorspace = true;
                m->cs_id = CIMG_CS_SRGB;
            }
        } else if (c_streq(aname, "renderTimeSeconds") && asz == 4) {
            m->has_render_time = true;
            m->render_time_sec = img_rd_f32(aval);
        } else if (c_streq(aname, "samplesPerPixel") && asz == 4) {
            m->has_spp = true;
            m->spp = img_rd_i32(aval);
        } else if (c_streq(aname, "MSE") && asz == 4) {
            m->has_mse = true;
            m->mse = img_rd_f32(aval);
        } else if (c_streq(aname, "worldToCamera") && asz == 64) {
            m->has_cam_from_world = true;
            for (i32 k = 0; k < 16; ++k) m->cam_from_world[k] = img_rd_f32(aval + (usize)k * 4);
        } else if (c_streq(aname, "worldToNDC") && asz == 64) {
            m->has_ndc_from_world = true;
            for (i32 k = 0; k < 16; ++k) m->ndc_from_world[k] = img_rd_f32(aval + (usize)k * 4);
        } else if (c_streq(atype, "string") && m->n_strings < IMG_MAX_STRS) {
            // Skip standard OpenEXR internal strings if any, capture user metadata strings
            if (!c_streq(aname, "name") && !c_streq(aname, "type")) {
                ImgStrKV *kv = &m->strings[m->n_strings++];
                c_snprintf(kv->key, sizeof(kv->key), "%s", aname);
                usize cl = asz < sizeof(kv->val) - 1 ? asz : sizeof(kv->val) - 1;
                memcpy(kv->val, aval, cl);
                kv->val[cl] = '\0';
            }
        } else if (c_streq(atype, "stringvector") && m->n_strvecs < IMG_MAX_SVEC) {
            ImgStrVecKV *kv = &m->strvecs[m->n_strvecs++];
            c_snprintf(kv->key, sizeof(kv->key), "%s", aname);
            kv->count = 0;
            usize sp = 0;
            while (sp + 4 <= asz && kv->count < IMG_MAX_SV_ELE) {
                u32 slen = img_rd_u32(aval + sp);
                sp += 4;
                if (slen > asz - sp) break;
                usize cl = slen < 127 ? slen : 127;
                memcpy(kv->vals[kv->count], aval + sp, cl);
                kv->vals[kv->count][cl] = '\0';
                ++kv->count;
                sp += slen;
            }
        }

        pos += asz;
    }

    // Reconstruct exact channel name ordering matching c_exr_read_mem() in img_exr.c (case-sensitive!)
    i32 idx_r = -1, idx_g = -1, idx_b = -1, idx_a = -1;
    i32 idx_y = -1, idx_ry = -1, idx_by = -1;
    for (i32 i = 0; i < n_raw; ++i) {
        if (c_streq(raw_names[i], "R")) idx_r = i;
        else if (c_streq(raw_names[i], "G")) idx_g = i;
        else if (c_streq(raw_names[i], "B")) idx_b = i;
        else if (c_streq(raw_names[i], "A")) idx_a = i;
        else if (c_streq(raw_names[i], "Y")) idx_y = i;
        else if (c_streq(raw_names[i], "RY")) idx_ry = i;
        else if (c_streq(raw_names[i], "BY")) idx_by = i;
    }

    if (idx_r >= 0 && idx_g >= 0 && idx_b >= 0) {
        i32 out = 0;
        c_snprintf(m->ch_names[out++], 64, "R");
        c_snprintf(m->ch_names[out++], 64, "G");
        c_snprintf(m->ch_names[out++], 64, "B");
        if (idx_a >= 0 && out < IMG_MAX_CH)
            c_snprintf(m->ch_names[out++], 64, "A");
        for (i32 i = 0; i < n_raw && out < IMG_MAX_CH; ++i) {
            if (i == idx_r || i == idx_g || i == idx_b || i == idx_a) continue;
            c_snprintf(m->ch_names[out++], 64, "%s", raw_names[i]);
        }
        m->n_ch_names = out;
    } else if (idx_y >= 0 && idx_ry >= 0 && idx_by >= 0) {
        i32 out = 0;
        c_snprintf(m->ch_names[out++], 64, "R");
        c_snprintf(m->ch_names[out++], 64, "G");
        c_snprintf(m->ch_names[out++], 64, "B");
        if (idx_a >= 0) c_snprintf(m->ch_names[out++], 64, "A");
        m->n_ch_names = out;
    } else if (n_raw == img_nc) {
        for (i32 i = 0; i < n_raw; ++i)
            c_snprintf(m->ch_names[i], 64, "%s", raw_names[i]);
        m->n_ch_names = n_raw;
    }
}

static bool imgdoc_read(const char *path, ImgDoc *doc) {
    memset(doc, 0, sizeof(*doc));
    if (!c_image_read(path, CIMG_ENC_AUTO, 1.0f, &doc->img))
        return false;

    imgmeta_set_default_channels(&doc->meta, doc->img.n_channels);

    usize sz = 0;
    bool is_mmap = false;
    u8 *data = sys_mmap_file(path, &sz, &is_mmap);
    if (data && sz >= 4) {
        if (data[0] == 0x76 && data[1] == 0x2F && data[2] == 0x31 && data[3] == 0x01) {
            img_peek_exr_meta(data, sz, doc->img.n_channels, &doc->meta);
        } else if ((sz >= 8 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G') ||
                   (memcmp(data, "qoif", 4) == 0) ||
                   img_ends_with_ci(path, ".tga")) {
            imgmeta_set_std_cs(&doc->meta, CIMG_CS_SRGB);
        }
        sys_munmap_file(data, sz, is_mmap);
    }
    if (doc->meta.n_ch_names != doc->img.n_channels)
        imgmeta_set_default_channels(&doc->meta, doc->img.n_channels);
    return true;
}

// ============================================================================
// General OpenEXR Writer (1..64 channels, arbitrary names & full metadata)
// ============================================================================

typedef struct {
    u8   *data;
    usize len;
    usize cap;
    bool  oom;
} ImgBuf;

static bool ib_reserve(ImgBuf *b, usize extra) {
    if (b->oom) return false;
    if (extra <= b->cap - b->len) return true;
    if (extra > SIZE_MAX - b->len) { b->oom = true; return false; }
    usize need = b->len + extra;
    usize ncap = b->cap ? b->cap : 4096;
    while (ncap < need) {
        if (ncap > SIZE_MAX / 2) { ncap = need; break; }
        ncap *= 2;
    }
    u8 *np = (u8 *)sys_realloc(b->data, ncap);
    if (!np) { b->oom = true; return false; }
    b->data = np;
    b->cap = ncap;
    return true;
}

static bool ib_push(ImgBuf *b, const void *src, usize n) {
    if (!ib_reserve(b, n)) return false;
    memcpy(b->data + b->len, src, n);
    b->len += n;
    return true;
}

static bool ib_u8(ImgBuf *b, u8 v)   { return ib_push(b, &v, 1); }
static bool ib_i32(ImgBuf *b, i32 v) { return ib_push(b, &v, 4); }
static bool ib_u32(ImgBuf *b, u32 v) { return ib_push(b, &v, 4); }
static bool ib_f32(ImgBuf *b, f32 v) { return ib_push(b, &v, 4); }

static bool ib_exr_attr(ImgBuf *b, const char *name, const char *type, const void *val, u32 sz) {
    if (!ib_push(b, name, strlen(name) + 1)) return false;
    if (!ib_push(b, type, strlen(type) + 1)) return false;
    if (!ib_u32(b, sz)) return false;
    if (sz > 0 && !ib_push(b, val, sz)) return false;
    return true;
}

static void img_exr_deinterleave_predict(const u8 *src, u8 *tmp, usize n) {
    usize t1 = 0;
    usize t2 = (n + 1) >> 1;
    usize i = 0;
    while (i < n) {
        tmp[t1++] = src[i++];
        if (i < n) tmp[t2++] = src[i++];
    }
    for (usize j = n; j > 1; --j)
        tmp[j - 1] = (u8)((u32)tmp[j - 1] - (u32)tmp[j - 2] + 128u);
}

static bool img_exr_write_full(const char *path, const CImage *img, const ImgMeta *meta, bool write_half) {
    if (!path || !img || img->width <= 0 || img->height <= 0 ||
        img->n_channels <= 0 || img->n_channels > IMG_MAX_CH || !img->pixels_f32)
        return false;

    i32 w = img->width, h = img->height, nc = img->n_channels;

    // Gather channel names & sort alphabetically (OpenEXR requirement)
    char names[IMG_MAX_CH][64];
    i32 order[IMG_MAX_CH];
    ImgMeta def_meta;
    memset(&def_meta, 0, sizeof(def_meta));
    imgmeta_set_default_channels(&def_meta, nc);
    for (i32 c = 0; c < nc; ++c) {
        const char *nm = (meta && meta->n_ch_names == nc && meta->ch_names[c][0])
                             ? meta->ch_names[c]
                             : def_meta.ch_names[c];
        c_snprintf(names[c], 64, "%s", nm);
        order[c] = c;
    }
    for (i32 i = 1; i < nc; ++i) {
        i32 key = order[i];
        i32 j = i - 1;
        while (j >= 0 && strcmp(names[order[j]], names[key]) > 0) {
            order[j + 1] = order[j];
            --j;
        }
        order[j + 1] = key;
    }

    i32 pt = write_half ? 1 : 2; // 1=HALF, 2=FLOAT
    usize bps = write_half ? 2 : 4;

    ImgBuf ob = {};
    if (!ib_reserve(&ob, 4096)) return false;

    ib_u32(&ob, 0x01312F76u);
    ib_u32(&ob, 2u);

    // channels
    ImgBuf chl = {};
    for (i32 c = 0; c < nc; ++c) {
        const char *nm = names[order[c]];
        ib_push(&chl, nm, strlen(nm) + 1);
        ib_i32(&chl, pt);
        u8 pad4[4] = { 0, 0, 0, 0 };
        ib_push(&chl, pad4, 4);
        ib_i32(&chl, 1);
        ib_i32(&chl, 1);
    }
    ib_u8(&chl, 0);
    ib_exr_attr(&ob, "channels", "chlist", chl.data, (u32)chl.len);
    sys_free(chl.data);

    u8 comp = 3; // ZIP
    ib_exr_attr(&ob, "compression", "compression", &comp, 1);

    i32 dw[4] = { 0, 0, w - 1, h - 1 };
    if (meta && meta->has_pixel_bounds &&
        (meta->pb_x1 - meta->pb_x0) == w && (meta->pb_y1 - meta->pb_y0) == h) {
        dw[0] = meta->pb_x0; dw[1] = meta->pb_y0;
        dw[2] = meta->pb_x1 - 1; dw[3] = meta->pb_y1 - 1;
    } else if (img->data_x1 > img->data_x0 && img->data_y1 > img->data_y0 &&
               (img->data_x1 - img->data_x0) == w && (img->data_y1 - img->data_y0) == h) {
        dw[0] = img->data_x0; dw[1] = img->data_y0;
        dw[2] = img->data_x1 - 1; dw[3] = img->data_y1 - 1;
    }
    i32 disp[4] = { 0, 0, w - 1, h - 1 };
    if (meta && meta->has_full_res && meta->full_w > 0 && meta->full_h > 0) {
        disp[2] = meta->full_w - 1;
        disp[3] = meta->full_h - 1;
    } else if (img->full_w > 0 && img->full_h > 0) {
        disp[2] = img->full_w - 1;
        disp[3] = img->full_h - 1;
    }
    ib_exr_attr(&ob, "dataWindow", "box2i", dw, 16);
    ib_exr_attr(&ob, "displayWindow", "box2i", disp, 16);

    u8 line_order = 0;
    ib_exr_attr(&ob, "lineOrder", "lineOrder", &line_order, 1);
    f32 aspect = 1.0f;
    ib_exr_attr(&ob, "pixelAspectRatio", "float", &aspect, 4);
    f32 swc[2] = { 0.0f, 0.0f };
    ib_exr_attr(&ob, "screenWindowCenter", "v2f", swc, 8);
    f32 sww = 1.0f;
    ib_exr_attr(&ob, "screenWindowWidth", "float", &sww, 4);

    if (meta && meta->has_colorspace) {
        f32 chr[8];
        if (meta->custom_colorspace) {
            memcpy(chr, meta->chroma, sizeof(chr));
        } else {
            img_cs_to_chroma8(img_cs_get(meta->cs_id), chr);
        }
        ib_exr_attr(&ob, "chromaticities", "chromaticities", chr, 32);
    }
    if (meta && meta->has_render_time)
        ib_exr_attr(&ob, "renderTimeSeconds", "float", &meta->render_time_sec, 4);
    if (meta && meta->has_spp)
        ib_exr_attr(&ob, "samplesPerPixel", "int", &meta->spp, 4);
    if (meta && meta->has_mse)
        ib_exr_attr(&ob, "MSE", "float", &meta->mse, 4);
    if (meta && meta->has_cam_from_world)
        ib_exr_attr(&ob, "worldToCamera", "m44f", meta->cam_from_world, 64);
    if (meta && meta->has_ndc_from_world)
        ib_exr_attr(&ob, "worldToNDC", "m44f", meta->ndc_from_world, 64);
    if (meta) {
        for (i32 i = 0; i < meta->n_strings; ++i) {
            const ImgStrKV *kv = &meta->strings[i];
            ib_exr_attr(&ob, kv->key, "string", kv->val, (u32)strlen(kv->val));
        }
        for (i32 i = 0; i < meta->n_strvecs; ++i) {
            const ImgStrVecKV *kv = &meta->strvecs[i];
            ImgBuf svb = {};
            for (i32 j = 0; j < kv->count; ++j) {
                u32 sl = (u32)strlen(kv->vals[j]);
                ib_u32(&svb, sl);
                ib_push(&svb, kv->vals[j], sl);
            }
            ib_exr_attr(&ob, kv->key, "stringvector", svb.data, (u32)svb.len);
            sys_free(svb.data);
        }
    }

    ib_u8(&ob, 0); // end of header

    constexpr i32 LPB = 16;
    i32 n_chunks = (h + LPB - 1) / LPB;
    usize tbl_off = ob.len;
    if (!ib_reserve(&ob, (usize)n_chunks * 8)) {
        sys_free(ob.data);
        return false;
    }
    memset(ob.data + tbl_off, 0, (usize)n_chunks * 8);
    ob.len += (usize)n_chunks * 8;

    usize max_raw = (usize)LPB * (usize)w * (usize)nc * bps;
    u8 *raw_blk = (u8 *)sys_alloc(max_raw);
    u8 *tmp_blk = (u8 *)sys_alloc(max_raw);
    if (!raw_blk || !tmp_blk) {
        sys_free(raw_blk);
        sys_free(tmp_blk);
        sys_free(ob.data);
        return false;
    }

    for (i32 ci = 0; ci < n_chunks; ++ci) {
        i32 y0 = ci * LPB;
        i32 bh = (y0 + LPB <= h) ? LPB : (h - y0);
        usize raw_sz = (usize)bh * (usize)w * (usize)nc * bps;

        usize rpos = 0;
        for (i32 ly = 0; ly < bh; ++ly) {
            const f32 *srow = img->pixels_f32 + (usize)(y0 + ly) * (usize)w * (usize)nc;
            for (i32 c = 0; c < nc; ++c) {
                i32 sc = order[c];
                if (write_half) {
                    for (i32 x = 0; x < w; ++x) {
                        u16 hv = f32_to_half(srow[(usize)x * (usize)nc + (usize)sc]);
                        memcpy(raw_blk + rpos, &hv, 2);
                        rpos += 2;
                    }
                } else {
                    for (i32 x = 0; x < w; ++x) {
                        f32 fv = srow[(usize)x * (usize)nc + (usize)sc];
                        memcpy(raw_blk + rpos, &fv, 4);
                        rpos += 4;
                    }
                }
            }
        }

        img_exr_deinterleave_predict(raw_blk, tmp_blk, raw_sz);
        usize zlen = 0;
        u8 *zbuf = c_zlib_compress(tmp_blk, raw_sz, &zlen, 6);

        u64 chunk_off = (u64)ob.len;
        memcpy(ob.data + tbl_off + (usize)ci * 8, &chunk_off, 8);
        ib_i32(&ob, dw[1] + y0);
        if (zbuf && zlen < raw_sz) {
            ib_i32(&ob, (i32)zlen);
            ib_push(&ob, zbuf, zlen);
        } else {
            ib_i32(&ob, (i32)raw_sz);
            ib_push(&ob, raw_blk, raw_sz);
        }
        sys_free(zbuf);
    }

    sys_free(raw_blk);
    sys_free(tmp_blk);
    bool ok = !ob.oom && sys_write_entire_file(path, ob.data, ob.len);
    sys_free(ob.data);
    return ok;
}

// Radiance RGBE (.hdr / .pic) writer (new-style RLE for 8<=w<=32767, raw otherwise)
static void f32_rgb_to_rgbe(f32 r, f32 g, f32 b, u8 out[4]) {
    if (r < 0.0f || c_isnanf(r)) r = 0.0f;
    if (g < 0.0f || c_isnanf(g)) g = 0.0f;
    if (b < 0.0f || c_isnanf(b)) b = 0.0f;
    f32 v = f32_max(r, f32_max(g, b));
    if (v < 1e-32f) {
        out[0] = out[1] = out[2] = out[3] = 0;
        return;
    }
    // Extract frexp(v, &e): v = m * 2^e with m in [0.5, 1.0)
    u32 u = f32_to_u32(v);
    i32 e = (i32)((u >> 23) & 0xFFu) - 126;
    if (e + 128 > 255) {
        out[0] = out[1] = out[2] = 255;
        out[3] = 255;
        return;
    }
    f32 sc = c_ldexpf(256.0f, -e);
    out[0] = (u8)i32_clamp((i32)(r * sc), 0, 255);
    out[1] = (u8)i32_clamp((i32)(g * sc), 0, 255);
    out[2] = (u8)i32_clamp((i32)(b * sc), 0, 255);
    out[3] = (u8)(e + 128);
}

static bool img_hdr_write(const char *path, const CImage *img) {
    if (!path || !img || img->width <= 0 || img->height <= 0 || !img->pixels_f32)
        return false;
    i32 w = img->width, h = img->height, nc = img->n_channels;
    ImgBuf ob = {};
    char hdr[128];
    usize hlen = c_snprintf(hdr, sizeof(hdr),
                            "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y %d +X %d\n", h, w);
    if (!ib_push(&ob, hdr, hlen)) return false;

    bool use_rle = (w >= 8 && w <= 32767);
    u8 *planes = use_rle ? (u8 *)sys_alloc((usize)w * 4) : nullptr;
    if (use_rle && !planes) {
        sys_free(ob.data);
        return false;
    }

    for (i32 y = 0; y < h; ++y) {
        const f32 *row = img->pixels_f32 + (usize)y * (usize)w * (usize)nc;
        if (!use_rle) {
            for (i32 x = 0; x < w; ++x) {
                const f32 *p = row + (usize)x * (usize)nc;
                f32 r = p[0], g = nc >= 3 ? p[1] : p[0], b = nc >= 3 ? p[2] : p[0];
                u8 rgbe[4];
                f32_rgb_to_rgbe(r, g, b, rgbe);
                ib_push(&ob, rgbe, 4);
            }
        } else {
            for (i32 x = 0; x < w; ++x) {
                const f32 *p = row + (usize)x * (usize)nc;
                f32 r = p[0], g = nc >= 3 ? p[1] : p[0], b = nc >= 3 ? p[2] : p[0];
                u8 rgbe[4];
                f32_rgb_to_rgbe(r, g, b, rgbe);
                planes[x]         = rgbe[0];
                planes[w + x]     = rgbe[1];
                planes[2 * w + x] = rgbe[2];
                planes[3 * w + x] = rgbe[3];
            }
            u8 rle_hdr[4] = { 2, 2, (u8)((w >> 8) & 0xFF), (u8)(w & 0xFF) };
            ib_push(&ob, rle_hdr, 4);
            for (i32 ch = 0; ch < 4; ++ch) {
                const u8 *src = planes + (usize)ch * (usize)w;
                i32 x = 0;
                while (x < w) {
                    i32 run = 1;
                    while (x + run < w && run < 127 && src[x + run] == src[x]) ++run;
                    if (run >= 4) {
                        ib_u8(&ob, (u8)(128 + run));
                        ib_u8(&ob, src[x]);
                        x += run;
                    } else {
                        i32 lit = 1;
                        while (x + lit < w && lit < 128) {
                            if (x + lit + 3 < w &&
                                src[x + lit] == src[x + lit + 1] &&
                                src[x + lit] == src[x + lit + 2] &&
                                src[x + lit] == src[x + lit + 3])
                                break;
                            ++lit;
                        }
                        ib_u8(&ob, (u8)lit);
                        ib_push(&ob, src + x, (usize)lit);
                        x += lit;
                    }
                }
            }
        }
    }

    sys_free(planes);
    bool ok = !ob.oom && sys_write_entire_file(path, ob.data, ob.len);
    sys_free(ob.data);
    return ok;
}

static bool imgmeta_has_std_names(const ImgMeta *m, i32 nc) {
    if (!m || m->n_ch_names != nc) return true;
    if (nc == 1) return c_streq(m->ch_names[0], "Y");
    if (nc == 2) return c_streq(m->ch_names[0], "Y") && c_streq(m->ch_names[1], "A");
    if (nc == 3) return c_streq(m->ch_names[0], "R") && c_streq(m->ch_names[1], "G") && c_streq(m->ch_names[2], "B");
    if (nc == 4) return c_streq(m->ch_names[0], "R") && c_streq(m->ch_names[1], "G") && c_streq(m->ch_names[2], "B") && c_streq(m->ch_names[3], "A");
    return false;
}

static bool imgdoc_find_rgb(const ImgDoc *doc, i32 out_idx[3]);
static bool img_alloc_f32(CImage *img, i32 w, i32 h, i32 nc, CImgPixelFmt fmt);

static bool imgdoc_write(const char *path, const ImgDoc *doc, bool force_half) {
    if (!path || !doc || doc->img.width <= 0 || doc->img.height <= 0 || !doc->img.pixels_f32)
        return false;

    if (img_ends_with_ci(path, ".exr")) {
        bool write_half = force_half || (doc->img.fmt == CIMG_FMT_HALF);
        bool need_full = (doc->img.n_channels > 4) ||
                         !imgmeta_has_std_names(&doc->meta, doc->img.n_channels) ||
                         (doc->meta.has_colorspace && (doc->meta.custom_colorspace || doc->meta.cs_id == CIMG_CS_SRGB)) ||
                         doc->meta.has_mse || doc->meta.has_cam_from_world || doc->meta.has_ndc_from_world ||
                         doc->meta.n_strings > 0 || doc->meta.n_strvecs > 0;
        if (!need_full) {
            CImage tmp = doc->img;
            if (doc->meta.has_colorspace) tmp.colorspace = doc->meta.cs_id;
            if (doc->meta.has_pixel_bounds) {
                tmp.data_x0 = doc->meta.pb_x0; tmp.data_y0 = doc->meta.pb_y0;
                tmp.data_x1 = doc->meta.pb_x1; tmp.data_y1 = doc->meta.pb_y1;
            }
            if (doc->meta.has_full_res) {
                tmp.full_w = doc->meta.full_w; tmp.full_h = doc->meta.full_h;
            }
            if (doc->meta.has_render_time) tmp.render_time_sec = doc->meta.render_time_sec;
            else tmp.render_time_sec = 0.0f;
            if (doc->meta.has_spp) tmp.spp = doc->meta.spp;
            else tmp.spp = 0;
            return c_exr_write(path, &tmp, write_half);
        }
        return img_exr_write_full(path, &doc->img, &doc->meta, write_half);
    }

    // Non-EXR output: extract R,G,B if >4 channels, and convert actual R,G,B channels to sRGB (matches v4)
    const CImage *out_img = &doc->img;
    CImage converted = {};
    bool owns_converted = false;
    i32 rgb_idx[3];
    bool has_rgb = imgdoc_find_rgb(doc, rgb_idx);
    bool need_cs_conv = has_rgb && doc->meta.has_colorspace &&
                        (doc->meta.custom_colorspace || doc->meta.cs_id != CIMG_CS_SRGB);
    if (doc->img.n_channels > 4) {
        if (!has_rgb) {
            c_eprintf("imgtool: cannot write %d-channel non-RGB image to \"%s\".\n",
                      doc->img.n_channels, path);
            return false;
        }
        usize npix = (usize)doc->img.width * (usize)doc->img.height;
        i32 nc = doc->img.n_channels;
        if (!img_alloc_f32(&converted, doc->img.width, doc->img.height, 3, doc->img.fmt))
            return false;
        owns_converted = true;
        Mat3 m = mat3_identity();
        if (need_cs_conv) {
            RGBColorSpace src_cs;
            imgmeta_resolve_cs(&doc->meta, &src_cs);
            m = img_convert_cs_mat(&src_cs, img_cs_get(CIMG_CS_SRGB));
        }
        for (usize i = 0; i < npix; ++i) {
            const f32 *sp = doc->img.pixels_f32 + i * (usize)nc;
            f32 *dp = converted.pixels_f32 + i * 3;
            Vec3f rgb = vec3(sp[rgb_idx[0]], sp[rgb_idx[1]], sp[rgb_idx[2]]);
            if (need_cs_conv) rgb = mat3_mul_vec(m, rgb);
            dp[0] = (f32)rgb.x; dp[1] = (f32)rgb.y; dp[2] = (f32)rgb.z;
        }
        converted.colorspace = CIMG_CS_SRGB;
        out_img = &converted;
    } else if (need_cs_conv) {
        RGBColorSpace src_cs;
        imgmeta_resolve_cs(&doc->meta, &src_cs);
        Mat3 m = img_convert_cs_mat(&src_cs, img_cs_get(CIMG_CS_SRGB));
        usize npix = (usize)doc->img.width * (usize)doc->img.height;
        i32 nc = doc->img.n_channels;
        converted = doc->img;
        converted.pixels_u8 = nullptr;
        converted.pixels_f32 = (f32 *)sys_alloc(npix * (usize)nc * sizeof(f32));
        if (!converted.pixels_f32) return false;
        owns_converted = true;
        memcpy(converted.pixels_f32, doc->img.pixels_f32, npix * (usize)nc * sizeof(f32));
        for (usize i = 0; i < npix; ++i) {
            f32 *p = converted.pixels_f32 + i * (usize)nc;
            Vec3f rgb = mat3_mul_vec(m, vec3(p[rgb_idx[0]], p[rgb_idx[1]], p[rgb_idx[2]]));
            p[rgb_idx[0]] = (f32)rgb.x; p[rgb_idx[1]] = (f32)rgb.y; p[rgb_idx[2]] = (f32)rgb.z;
        }
        converted.colorspace = CIMG_CS_SRGB;
        out_img = &converted;
    }

    bool ok = false;
    if (img_ends_with_ci(path, ".png"))
        ok = c_png_write(path, out_img);
    else if (img_ends_with_ci(path, ".pfm"))
        ok = c_pfm_write(path, out_img);
    else if (img_ends_with_ci(path, ".qoi"))
        ok = c_qoi_write(path, out_img);
    else if (img_ends_with_ci(path, ".hdr") || img_ends_with_ci(path, ".pic"))
        ok = img_hdr_write(path, out_img);
    else
        c_eprintf("imgtool: unsupported output image format for \"%s\"\n", path);

    if (owns_converted) c_image_free(&converted);
    return ok;
}

// ============================================================================
// 5. Image Manipulation Primitives (Alloc, Clone, Channel Select, Crop, Filter, Bloom)
// ============================================================================

static bool img_alloc_f32(CImage *img, i32 w, i32 h, i32 nc, CImgPixelFmt fmt) {
    memset(img, 0, sizeof(*img));
    if (w <= 0 || h <= 0 || nc <= 0 || nc > IMG_MAX_CH) return false;
    usize npix = 0, n = 0, nbytes = 0;
    if (__builtin_mul_overflow((usize)w, (usize)h, &npix) ||
        __builtin_mul_overflow(npix, (usize)nc, &n) ||
        __builtin_mul_overflow(n, sizeof(f32), &nbytes))
        return false;
    img->pixels_f32 = (f32 *)sys_alloc_zero(nbytes);
    if (!img->pixels_f32) return false;
    img->width = w;
    img->height = h;
    img->n_channels = nc;
    img->fmt = fmt;
    img->colorspace = CIMG_CS_SRGB;
    img->data_x0 = 0; img->data_y0 = 0;
    img->data_x1 = w; img->data_y1 = h;
    img->full_w = w; img->full_h = h;
    return true;
}

static bool img_clone(const CImage *src, CImage *dst) {
    if (!img_alloc_f32(dst, src->width, src->height, src->n_channels, src->fmt))
        return false;
    usize n = (usize)src->width * (usize)src->height * (usize)src->n_channels;
    memcpy(dst->pixels_f32, src->pixels_f32, n * sizeof(f32));
    dst->colorspace = src->colorspace;
    dst->has_alpha = src->has_alpha;
    dst->alpha_linear = src->alpha_linear;
    dst->data_x0 = src->data_x0; dst->data_y0 = src->data_y0;
    dst->data_x1 = src->data_x1; dst->data_y1 = src->data_y1;
    dst->full_w = src->full_w; dst->full_h = src->full_h;
    dst->render_time_sec = src->render_time_sec;
    dst->spp = src->spp;
    return true;
}

static i32 imgdoc_find_channel(const ImgDoc *doc, const char *name) {
    for (i32 i = 0; i < doc->meta.n_ch_names; ++i) {
        if (c_streq(doc->meta.ch_names[i], name)) return i;
    }
    return -1;
}

static bool imgdoc_find_rgb(const ImgDoc *doc, i32 out_idx[3]) {
    out_idx[0] = imgdoc_find_channel(doc, "R");
    out_idx[1] = imgdoc_find_channel(doc, "G");
    out_idx[2] = imgdoc_find_channel(doc, "B");
    return out_idx[0] >= 0 && out_idx[1] >= 0 && out_idx[2] >= 0;
}

static bool imgdoc_select_channels(ImgDoc *doc, const i32 *idx, i32 n_sel) {
    if (n_sel <= 0 || n_sel > IMG_MAX_CH) return false;
    i32 w = doc->img.width, h = doc->img.height, old_nc = doc->img.n_channels;
    CImage dst = {};
    if (!img_alloc_f32(&dst, w, h, n_sel, doc->img.fmt)) return false;
    dst.colorspace = doc->img.colorspace;
    dst.data_x0 = doc->img.data_x0; dst.data_y0 = doc->img.data_y0;
    dst.data_x1 = doc->img.data_x1; dst.data_y1 = doc->img.data_y1;
    dst.full_w = doc->img.full_w; dst.full_h = doc->img.full_h;

    usize npix = (usize)w * (usize)h;
    for (usize i = 0; i < npix; ++i) {
        const f32 *sp = doc->img.pixels_f32 + i * (usize)old_nc;
        f32 *dp = dst.pixels_f32 + i * (usize)n_sel;
        for (i32 c = 0; c < n_sel; ++c)
            dp[c] = sp[idx[c]];
    }

    char new_names[IMG_MAX_CH][64];
    for (i32 c = 0; c < n_sel; ++c)
        c_snprintf(new_names[c], 64, "%s", doc->meta.ch_names[idx[c]]);
    for (i32 c = 0; c < n_sel; ++c)
        c_snprintf(doc->meta.ch_names[c], 64, "%s", new_names[c]);
    doc->meta.n_ch_names = n_sel;

    c_image_free(&doc->img);
    doc->img = dst;
    return true;
}

static bool imgdoc_select_channels_csv(ImgDoc *doc, const char *csv) {
    i32 idxs[IMG_MAX_CH];
    i32 n = 0;
    const char *p = csv;
    while (*p) {
        const char *comma = c_strchr(p, ',');
        char tok[64];
        usize len = comma ? (usize)(comma - p) : strlen(p);
        if (len == 0 || len >= sizeof(tok) || n >= IMG_MAX_CH) return false;
        memcpy(tok, p, len);
        tok[len] = '\0';
        i32 ci = imgdoc_find_channel(doc, tok);
        if (ci < 0) return false;
        idxs[n++] = ci;
        if (!comma) break;
        p = comma + 1;
    }
    if (n == 0) return false;
    return imgdoc_select_channels(doc, idxs, n);
}

static bool img_crop_inplace(CImage *img, i32 x0, i32 y0, i32 x1, i32 y1) {
    if (x0 < 0 || y0 < 0 || x1 <= x0 || y1 <= y0 || x1 > img->width || y1 > img->height)
        return false;
    i32 nw = x1 - x0, nh = y1 - y0, nc = img->n_channels;
    CImage dst = {};
    if (!img_alloc_f32(&dst, nw, nh, nc, img->fmt)) return false;
    dst.colorspace = img->colorspace;
    usize row_bytes = (usize)nw * (usize)nc * sizeof(f32);
    for (i32 y = 0; y < nh; ++y) {
        const f32 *src = img->pixels_f32 + ((usize)(y0 + y) * (usize)img->width + (usize)x0) * (usize)nc;
        f32 *d = dst.pixels_f32 + (usize)y * (usize)nw * (usize)nc;
        memcpy(d, src, row_bytes);
    }
    c_image_free(img);
    *img = dst;
    return true;
}

static void img_flipy_inplace(CImage *img) {
    i32 w = img->width, h = img->height, nc = img->n_channels;
    usize row_bytes = (usize)w * (usize)nc * sizeof(f32);
    f32 *tmp = (f32 *)sys_alloc(row_bytes);
    if (!tmp) return;
    for (i32 y = 0; y < h / 2; ++y) {
        f32 *r0 = img->pixels_f32 + (usize)y * (usize)w * (usize)nc;
        f32 *r1 = img->pixels_f32 + (usize)(h - 1 - y) * (usize)w * (usize)nc;
        memcpy(tmp, r0, row_bytes);
        memcpy(r0, r1, row_bytes);
        memcpy(r1, tmp, row_bytes);
    }
    sys_free(tmp);
}

// Separable Gaussian filter (exact pbrt-v4 Image::GaussianFilter, WrapMode::Clamp, parallelized)
typedef struct {
    const f32 *src;
    f32       *dst;
    const f32 *wts;
    i32        w, h, nc, half_w;
} GaussPassCtx;

static void gauss_pass_x(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const GaussPassCtx *ctx = (const GaussPassCtx *)vctx;
    i32 w = ctx->w, nc = ctx->nc, hw = ctx->half_w;
    for (i64 y = y0; y < y1; ++y) {
        const f32 *srow = ctx->src + (usize)y * (usize)w * (usize)nc;
        f32 *drow = ctx->dst + (usize)y * (usize)w * (usize)nc;
        for (i32 x = 0; x < w; ++x) {
            f32 *dp = drow + (usize)x * (usize)nc;
            for (i32 c = 0; c < nc; ++c) dp[c] = 0.0f;
            for (i32 r = -hw; r <= hw; ++r) {
                i32 sx = i32_clamp(x + r, 0, w - 1);
                f32 wt = ctx->wts[r + hw];
                const f32 *sp = srow + (usize)sx * (usize)nc;
                for (i32 c = 0; c < nc; ++c)
                    dp[c] += wt * sp[c];
            }
        }
    }
}

static void gauss_pass_y(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const GaussPassCtx *ctx = (const GaussPassCtx *)vctx;
    i32 w = ctx->w, h = ctx->h, nc = ctx->nc, hw = ctx->half_w;
    for (i64 y = y0; y < y1; ++y) {
        f32 *drow = ctx->dst + (usize)y * (usize)w * (usize)nc;
        memset(drow, 0, (usize)w * (usize)nc * sizeof(f32));
        for (i32 r = -hw; r <= hw; ++r) {
            i32 sy = i32_clamp((i32)y + r, 0, h - 1);
            f32 wt = ctx->wts[r + hw];
            const f32 *srow = ctx->src + (usize)sy * (usize)w * (usize)nc;
            usize row_n = (usize)w * (usize)nc;
            for (usize i = 0; i < row_n; ++i)
                drow[i] += wt * srow[i];
        }
    }
}

static bool img_gaussian_filter(const CImage *src, i32 half_w, f32 sigma, CImage *dst) {
    if (!img_alloc_f32(dst, src->width, src->height, src->n_channels, CIMG_FMT_FLOAT))
        return false;
    i32 klen = 2 * half_w + 1;
    f32 *wts = (f32 *)sys_alloc((usize)klen * sizeof(f32));
    f32 *tmp = (f32 *)sys_alloc((usize)src->width * (usize)src->height * (usize)src->n_channels * sizeof(f32));
    if (!wts || !tmp) {
        sys_free(wts);
        sys_free(tmp);
        c_image_free(dst);
        return false;
    }
    f32 wsum = 0.0f;
    f32 inv2s2 = (sigma > 0.0f) ? (1.0f / (2.0f * sigma * sigma)) : 0.0f;
    for (i32 d = 0; d < klen; ++d) {
        f32 x = (f32)(d - half_w);
        f32 v = (sigma > 0.0f) ? c_expf(-x * x * inv2s2) : (d == half_w ? 1.0f : 0.0f);
        wts[d] = v;
        wsum += v;
    }
    for (i32 d = 0; d < klen; ++d) wts[d] /= wsum;

    if ((i64)src->width * src->height >= 16384)
        ensure_parallel_pool();

    GaussPassCtx ctx_x = { src->pixels_f32, tmp, wts, src->width, src->height, src->n_channels, half_w };
    sys_parallel_for(0, src->height, 8, gauss_pass_x, &ctx_x);

    GaussPassCtx ctx_y = { tmp, dst->pixels_f32, wts, src->width, src->height, src->n_channels, half_w };
    sys_parallel_for(0, src->height, 8, gauss_pass_y, &ctx_y);

    sys_free(wts);
    sys_free(tmp);
    return true;
}

static bool img_apply_bloom(CImage *image, f32 level, f32 scale, i32 width, i32 iterations, i32 *out_survivors) {
    i32 w = image->width, h = image->height, nc = image->n_channels;
    CImage cur = {};
    if (!img_alloc_f32(&cur, w, h, nc, CIMG_FMT_FLOAT)) return false;

    i32 n_surv = 0;
    usize npix = (usize)w * (usize)h;
    for (usize i = 0; i < npix; ++i) {
        const f32 *sp = image->pixels_f32 + i * (usize)nc;
        bool over = false;
        for (i32 c = 0; c < nc; ++c) {
            if (sp[c] > level) { over = true; break; }
        }
        if (over) {
            ++n_surv;
            memcpy(cur.pixels_f32 + i * (usize)nc, sp, (usize)nc * sizeof(f32));
        }
    }
    if (out_survivors) *out_survivors = n_surv;
    if (n_surv == 0) {
        c_image_free(&cur);
        return false;
    }

    if ((width % 2) == 0) {
        ++width;
        c_eprintf("Warning: Bloom width must be an odd value. Rounding up to %d.\n", width);
    }
    if (width < 1) width = 1;
    if (iterations < 1) iterations = 1;
    i32 radius = width / 2;
    f32 sigma = (f32)radius * 0.5f;

    usize tot = npix * (usize)nc;
    f32 *sum_blur = (f32 *)sys_alloc_zero(tot * sizeof(f32));
    if (!sum_blur) {
        c_image_free(&cur);
        return false;
    }

    for (i32 it = 0; it < iterations; ++it) {
        CImage next = {};
        if (!img_gaussian_filter(&cur, radius, sigma, &next)) {
            sys_free(sum_blur);
            c_image_free(&cur);
            return false;
        }
        for (usize i = 0; i < tot; ++i)
            sum_blur[i] += next.pixels_f32[i];
        c_image_free(&cur);
        cur = next;
    }
    c_image_free(&cur);

    f32 factor = scale / (f32)iterations;
    for (usize i = 0; i < tot; ++i)
        image->pixels_f32[i] += factor * sum_blur[i];
    sys_free(sum_blur);
    return true;
}

// ============================================================================
// 6. Exact Embedded Data Tables (Viridis, Magma, Hosek-Wilkie v1.4a Spectral)
// ============================================================================

static const f32 g_viridis_lut[256][3] = {
    { 0.2670040f, 0.0048740f, 0.3294150f }, { 0.2685100f, 0.0096050f, 0.3354270f },
    { 0.2699440f, 0.0146250f, 0.3413790f }, { 0.2713050f, 0.0199420f, 0.3472690f },
    { 0.2725940f, 0.0255630f, 0.3530930f }, { 0.2738090f, 0.0314970f, 0.3588530f },
    { 0.2749520f, 0.0377520f, 0.3645430f }, { 0.2760220f, 0.0441670f, 0.3701640f },
    { 0.2770180f, 0.0503440f, 0.3757150f }, { 0.2779410f, 0.0563240f, 0.3811910f },
    { 0.2787910f, 0.0621450f, 0.3865920f }, { 0.2795660f, 0.0678360f, 0.3919170f },
    { 0.2802670f, 0.0734170f, 0.3971630f }, { 0.2808940f, 0.0789070f, 0.4023290f },
    { 0.2814460f, 0.0843200f, 0.4074140f }, { 0.2819240f, 0.0896660f, 0.4124150f },
    { 0.2823270f, 0.0949550f, 0.4173310f }, { 0.2826560f, 0.1001960f, 0.4221600f },
    { 0.2829100f, 0.1053930f, 0.4269020f }, { 0.2830910f, 0.1105530f, 0.4315540f },
    { 0.2831970f, 0.1156800f, 0.4361150f }, { 0.2832290f, 0.1207770f, 0.4405840f },
    { 0.2831870f, 0.1258480f, 0.4449600f }, { 0.2830720f, 0.1308950f, 0.4492410f },
    { 0.2828840f, 0.1359200f, 0.4534270f }, { 0.2826230f, 0.1409260f, 0.4575170f },
    { 0.2822900f, 0.1459120f, 0.4615100f }, { 0.2818870f, 0.1508810f, 0.4654050f },
    { 0.2814120f, 0.1558340f, 0.4692010f }, { 0.2808680f, 0.1607710f, 0.4728990f },
    { 0.2802550f, 0.1656930f, 0.4764980f }, { 0.2795740f, 0.1705990f, 0.4799970f },
    { 0.2788260f, 0.1754900f, 0.4833970f }, { 0.2780120f, 0.1803670f, 0.4866970f },
    { 0.2771340f, 0.1852280f, 0.4898980f }, { 0.2761940f, 0.1900740f, 0.4930010f },
    { 0.2751910f, 0.1949050f, 0.4960050f }, { 0.2741280f, 0.1997210f, 0.4989110f },
    { 0.2730060f, 0.2045200f, 0.5017210f }, { 0.2718280f, 0.2093030f, 0.5044340f },
    { 0.2705950f, 0.2140690f, 0.5070520f }, { 0.2693080f, 0.2188180f, 0.5095770f },
    { 0.2679680f, 0.2235490f, 0.5120080f }, { 0.2665800f, 0.2282620f, 0.5143490f },
    { 0.2651450f, 0.2329560f, 0.5165990f }, { 0.2636630f, 0.2376310f, 0.5187620f },
    { 0.2621380f, 0.2422860f, 0.5208370f }, { 0.2605710f, 0.2469220f, 0.5228280f },
    { 0.2589650f, 0.2515370f, 0.5247360f }, { 0.2573220f, 0.2561300f, 0.5265630f },
    { 0.2556450f, 0.2607030f, 0.5283120f }, { 0.2539350f, 0.2652540f, 0.5299830f },
    { 0.2521940f, 0.2697830f, 0.5315790f }, { 0.2504250f, 0.2742900f, 0.5331030f },
    { 0.2486290f, 0.2787750f, 0.5345560f }, { 0.2468110f, 0.2832370f, 0.5359410f },
    { 0.2449720f, 0.2876750f, 0.5372600f }, { 0.2431130f, 0.2920920f, 0.5385160f },
    { 0.2412370f, 0.2964850f, 0.5397090f }, { 0.2393460f, 0.3008550f, 0.5408440f },
    { 0.2374410f, 0.3052020f, 0.5419210f }, { 0.2355260f, 0.3095270f, 0.5429440f },
    { 0.2336030f, 0.3138280f, 0.5439140f }, { 0.2316740f, 0.3181060f, 0.5448340f },
    { 0.2297390f, 0.3223610f, 0.5457060f }, { 0.2278020f, 0.3265940f, 0.5465320f },
    { 0.2258630f, 0.3308050f, 0.5473140f }, { 0.2239250f, 0.3349940f, 0.5480530f },
    { 0.2219890f, 0.3391610f, 0.5487520f }, { 0.2200570f, 0.3433070f, 0.5494130f },
    { 0.2181300f, 0.3474320f, 0.5500380f }, { 0.2162100f, 0.3515350f, 0.5506270f },
    { 0.2142980f, 0.3556190f, 0.5511840f }, { 0.2123950f, 0.3596830f, 0.5517100f },
    { 0.2105030f, 0.3637270f, 0.5522060f }, { 0.2086230f, 0.3677520f, 0.5526750f },
    { 0.2067560f, 0.3717580f, 0.5531170f }, { 0.2049030f, 0.3757460f, 0.5535330f },
    { 0.2030630f, 0.3797160f, 0.5539250f }, { 0.2012390f, 0.3836700f, 0.5542940f },
    { 0.1994300f, 0.3876070f, 0.5546420f }, { 0.1976360f, 0.3915280f, 0.5549690f },
    { 0.1958600f, 0.3954330f, 0.5552760f }, { 0.1941000f, 0.3993230f, 0.5555650f },
    { 0.1923570f, 0.4031990f, 0.5558360f }, { 0.1906310f, 0.4070610f, 0.5560890f },
    { 0.1889230f, 0.4109100f, 0.5563260f }, { 0.1872310f, 0.4147460f, 0.5565470f },
    { 0.1855560f, 0.4185700f, 0.5567530f }, { 0.1838980f, 0.4223830f, 0.5569440f },
    { 0.1822560f, 0.4261840f, 0.5571200f }, { 0.1806290f, 0.4299750f, 0.5572820f },
    { 0.1790190f, 0.4337560f, 0.5574300f }, { 0.1774230f, 0.4375270f, 0.5575650f },
    { 0.1758410f, 0.4412900f, 0.5576850f }, { 0.1742740f, 0.4450440f, 0.5577920f },
    { 0.1727190f, 0.4487910f, 0.5578850f }, { 0.1711760f, 0.4525300f, 0.5579650f },
    { 0.1696460f, 0.4562620f, 0.5580300f }, { 0.1681260f, 0.4599880f, 0.5580820f },
    { 0.1666170f, 0.4637080f, 0.5581190f }, { 0.1651170f, 0.4674230f, 0.5581410f },
    { 0.1636250f, 0.4711330f, 0.5581480f }, { 0.1621420f, 0.4748380f, 0.5581400f },
    { 0.1606650f, 0.4785400f, 0.5581150f }, { 0.1591940f, 0.4822370f, 0.5580730f },
    { 0.1577290f, 0.4859320f, 0.5580130f }, { 0.1562700f, 0.4896240f, 0.5579360f },
    { 0.1548150f, 0.4933130f, 0.5578400f }, { 0.1533640f, 0.4970000f, 0.5577240f },
    { 0.1519180f, 0.5006850f, 0.5575870f }, { 0.1504760f, 0.5043690f, 0.5574300f },
    { 0.1490390f, 0.5080510f, 0.5572500f }, { 0.1476070f, 0.5117330f, 0.5570490f },
    { 0.1461800f, 0.5154130f, 0.5568230f }, { 0.1447590f, 0.5190930f, 0.5565720f },
    { 0.1433430f, 0.5227730f, 0.5562950f }, { 0.1419350f, 0.5264530f, 0.5559910f },
    { 0.1405360f, 0.5301320f, 0.5556590f }, { 0.1391470f, 0.5338120f, 0.5552980f },
    { 0.1377700f, 0.5374920f, 0.5549060f }, { 0.1364080f, 0.5411730f, 0.5544830f },
    { 0.1350660f, 0.5448530f, 0.5540290f }, { 0.1337430f, 0.5485350f, 0.5535410f },
    { 0.1324440f, 0.5522160f, 0.5530180f }, { 0.1311720f, 0.5558990f, 0.5524590f },
    { 0.1299330f, 0.5595820f, 0.5518640f }, { 0.1287290f, 0.5632650f, 0.5512290f },
    { 0.1275680f, 0.5669490f, 0.5505560f }, { 0.1264530f, 0.5706330f, 0.5498410f },
    { 0.1253940f, 0.5743180f, 0.5490860f }, { 0.1243950f, 0.5780020f, 0.5482870f },
    { 0.1234630f, 0.5816870f, 0.5474450f }, { 0.1226060f, 0.5853710f, 0.5465570f },
    { 0.1218310f, 0.5890550f, 0.5456230f }, { 0.1211480f, 0.5927390f, 0.5446410f },
    { 0.1205650f, 0.5964220f, 0.5436110f }, { 0.1200920f, 0.6001040f, 0.5425300f },
    { 0.1197380f, 0.6037850f, 0.5414000f }, { 0.1195120f, 0.6074640f, 0.5402180f },
    { 0.1194230f, 0.6111410f, 0.5389820f }, { 0.1194830f, 0.6148170f, 0.5376920f },
    { 0.1196990f, 0.6184900f, 0.5363470f }, { 0.1200810f, 0.6221610f, 0.5349460f },
    { 0.1206380f, 0.6258280f, 0.5334880f }, { 0.1213800f, 0.6294920f, 0.5319730f },
    { 0.1223120f, 0.6331530f, 0.5303980f }, { 0.1234440f, 0.6368090f, 0.5287630f },
    { 0.1247800f, 0.6404610f, 0.5270680f }, { 0.1263260f, 0.6441070f, 0.5253110f },
    { 0.1280870f, 0.6477490f, 0.5234910f }, { 0.1300670f, 0.6513840f, 0.5216080f },
    { 0.1322680f, 0.6550140f, 0.5196610f }, { 0.1346920f, 0.6586360f, 0.5176490f },
    { 0.1373390f, 0.6622520f, 0.5155710f }, { 0.1402100f, 0.6658590f, 0.5134270f },
    { 0.1433030f, 0.6694590f, 0.5112150f }, { 0.1466160f, 0.6730500f, 0.5089360f },
    { 0.1501480f, 0.6766310f, 0.5065890f }, { 0.1538940f, 0.6802030f, 0.5041720f },
    { 0.1578510f, 0.6837650f, 0.5016860f }, { 0.1620160f, 0.6873160f, 0.4991290f },
    { 0.1663830f, 0.6908560f, 0.4965020f }, { 0.1709480f, 0.6943840f, 0.4938030f },
    { 0.1757070f, 0.6979000f, 0.4910330f }, { 0.1806530f, 0.7014020f, 0.4881890f },
    { 0.1857830f, 0.7048910f, 0.4852730f }, { 0.1910900f, 0.7083660f, 0.4822840f },
    { 0.1965710f, 0.7118270f, 0.4792210f }, { 0.2022190f, 0.7152720f, 0.4760840f },
    { 0.2080300f, 0.7187010f, 0.4728730f }, { 0.2140000f, 0.7221140f, 0.4695880f },
    { 0.2201240f, 0.7255090f, 0.4662260f }, { 0.2263970f, 0.7288880f, 0.4627890f },
    { 0.2328150f, 0.7322470f, 0.4592770f }, { 0.2393740f, 0.7355880f, 0.4556880f },
    { 0.2460700f, 0.7389100f, 0.4520240f }, { 0.2528990f, 0.7422110f, 0.4482840f },
    { 0.2598570f, 0.7454920f, 0.4444670f }, { 0.2669410f, 0.7487510f, 0.4405730f },
    { 0.2741490f, 0.7519880f, 0.4366010f }, { 0.2814770f, 0.7552030f, 0.4325520f },
    { 0.2889210f, 0.7583940f, 0.4284260f }, { 0.2964790f, 0.7615610f, 0.4242230f },
    { 0.3041480f, 0.7647040f, 0.4199430f }, { 0.3119250f, 0.7678220f, 0.4155860f },
    { 0.3198090f, 0.7709140f, 0.4111520f }, { 0.3277960f, 0.7739800f, 0.4066400f },
    { 0.3358850f, 0.7770180f, 0.4020490f }, { 0.3440740f, 0.7800290f, 0.3973810f },
    { 0.3523600f, 0.7830110f, 0.3926360f }, { 0.3607410f, 0.7859640f, 0.3878140f },
    { 0.3692140f, 0.7888880f, 0.3829140f }, { 0.3777790f, 0.7917810f, 0.3779390f },
    { 0.3864330f, 0.7946440f, 0.3728860f }, { 0.3951740f, 0.7974750f, 0.3677570f },
    { 0.4040010f, 0.8002750f, 0.3625520f }, { 0.4129130f, 0.8030410f, 0.3572690f },
    { 0.4219080f, 0.8057740f, 0.3519100f }, { 0.4309830f, 0.8084730f, 0.3464760f },
    { 0.4401370f, 0.8111380f, 0.3409670f }, { 0.4493680f, 0.8137680f, 0.3353840f },
    { 0.4586740f, 0.8163630f, 0.3297270f }, { 0.4680530f, 0.8189210f, 0.3239980f },
    { 0.4775040f, 0.8214440f, 0.3181950f }, { 0.4870260f, 0.8239290f, 0.3123210f },
    { 0.4966150f, 0.8263760f, 0.3063770f }, { 0.5062710f, 0.8287860f, 0.3003620f },
    { 0.5159920f, 0.8311580f, 0.2942790f }, { 0.5257760f, 0.8334910f, 0.2881270f },
    { 0.5356210f, 0.8357850f, 0.2819080f }, { 0.5455240f, 0.8380390f, 0.2756260f },
    { 0.5554840f, 0.8402540f, 0.2692810f }, { 0.5654980f, 0.8424300f, 0.2628770f },
    { 0.5755630f, 0.8445660f, 0.2564150f }, { 0.5856780f, 0.8466610f, 0.2498970f },
    { 0.5958390f, 0.8487170f, 0.2433290f }, { 0.6060450f, 0.8507330f, 0.2367120f },
    { 0.6162930f, 0.8527090f, 0.2300520f }, { 0.6265790f, 0.8546450f, 0.2233530f },
    { 0.6369020f, 0.8565420f, 0.2166200f }, { 0.6472570f, 0.8584000f, 0.2098610f },
    { 0.6576420f, 0.8602190f, 0.2030820f }, { 0.6680540f, 0.8619990f, 0.1962930f },
    { 0.6784890f, 0.8637420f, 0.1895030f }, { 0.6889440f, 0.8654480f, 0.1827250f },
    { 0.6994150f, 0.8671170f, 0.1759710f }, { 0.7098980f, 0.8687510f, 0.1692570f },
    { 0.7203910f, 0.8703500f, 0.1626030f }, { 0.7308890f, 0.8719160f, 0.1560290f },
    { 0.7413880f, 0.8734490f, 0.1495610f }, { 0.7518840f, 0.8749510f, 0.1432280f },
    { 0.7623730f, 0.8764240f, 0.1370640f }, { 0.7728520f, 0.8778680f, 0.1311090f },
    { 0.7833150f, 0.8792850f, 0.1254050f }, { 0.7937600f, 0.8806780f, 0.1200050f },
    { 0.8041820f, 0.8820460f, 0.1149650f }, { 0.8145760f, 0.8833930f, 0.1103470f },
    { 0.8249400f, 0.8847200f, 0.1062170f }, { 0.8352700f, 0.8860290f, 0.1026460f },
    { 0.8455610f, 0.8873220f, 0.0997020f }, { 0.8558100f, 0.8886010f, 0.0974520f },
    { 0.8660130f, 0.8898680f, 0.0959530f }, { 0.8761680f, 0.8911250f, 0.0952500f },
    { 0.8862710f, 0.8923740f, 0.0953740f }, { 0.8963200f, 0.8936160f, 0.0963350f },
    { 0.9063110f, 0.8948550f, 0.0981250f }, { 0.9162420f, 0.8960910f, 0.1007170f },
    { 0.9261060f, 0.8973300f, 0.1040710f }, { 0.9359040f, 0.8985700f, 0.1081310f },
    { 0.9456360f, 0.8998150f, 0.1128380f }, { 0.9553000f, 0.9010650f, 0.1181280f },
    { 0.9648940f, 0.9023230f, 0.1239410f }, { 0.9744170f, 0.9035900f, 0.1302150f },
    { 0.9838680f, 0.9048670f, 0.1368970f }, { 0.9932480f, 0.9061570f, 0.1439360f },
};

static const f32 g_magma_lut[256][3] = {
    { 0.0014620f, 0.0004660f, 0.0138660f }, { 0.0022580f, 0.0012950f, 0.0183310f },
    { 0.0032790f, 0.0023050f, 0.0237080f }, { 0.0045120f, 0.0034900f, 0.0299650f },
    { 0.0059500f, 0.0048430f, 0.0371300f }, { 0.0075880f, 0.0063560f, 0.0449730f },
    { 0.0094260f, 0.0080220f, 0.0528440f }, { 0.0114650f, 0.0098280f, 0.0607500f },
    { 0.0137080f, 0.0117710f, 0.0686670f }, { 0.0161560f, 0.0138400f, 0.0766030f },
    { 0.0188150f, 0.0160260f, 0.0845840f }, { 0.0216920f, 0.0183200f, 0.0926100f },
    { 0.0247920f, 0.0207150f, 0.1006760f }, { 0.0281230f, 0.0232010f, 0.1087870f },
    { 0.0316960f, 0.0257650f, 0.1169650f }, { 0.0355200f, 0.0283970f, 0.1252090f },
    { 0.0396080f, 0.0310900f, 0.1335150f }, { 0.0438300f, 0.0338300f, 0.1418860f },
    { 0.0480620f, 0.0366070f, 0.1503270f }, { 0.0523200f, 0.0394070f, 0.1588410f },
    { 0.0566150f, 0.0421600f, 0.1674460f }, { 0.0609490f, 0.0447940f, 0.1761290f },
    { 0.0653300f, 0.0473180f, 0.1848920f }, { 0.0697640f, 0.0497260f, 0.1937350f },
    { 0.0742570f, 0.0520170f, 0.2026600f }, { 0.0788150f, 0.0541840f, 0.2116670f },
    { 0.0834460f, 0.0562250f, 0.2207550f }, { 0.0881550f, 0.0581330f, 0.2299220f },
    { 0.0929490f, 0.0599040f, 0.2391640f }, { 0.0978330f, 0.0615310f, 0.2484770f },
    { 0.1028150f, 0.0630100f, 0.2578540f }, { 0.1078990f, 0.0643350f, 0.2672890f },
    { 0.1130940f, 0.0654920f, 0.2767840f }, { 0.1184050f, 0.0664790f, 0.2863210f },
    { 0.1238330f, 0.0672950f, 0.2958790f }, { 0.1293800f, 0.0679350f, 0.3054430f },
    { 0.1350530f, 0.0683910f, 0.3150000f }, { 0.1408580f, 0.0686540f, 0.3245380f },
    { 0.1467850f, 0.0687380f, 0.3340110f }, { 0.1528390f, 0.0686370f, 0.3434040f },
    { 0.1590180f, 0.0683540f, 0.3526880f }, { 0.1653080f, 0.0679110f, 0.3618160f },
    { 0.1717130f, 0.0673050f, 0.3707710f }, { 0.1782120f, 0.0665760f, 0.3794970f },
    { 0.1848010f, 0.0657320f, 0.3879730f }, { 0.1914600f, 0.0648180f, 0.3961520f },
    { 0.1981770f, 0.0638620f, 0.4040090f }, { 0.2049350f, 0.0629070f, 0.4115140f },
    { 0.2117180f, 0.0619920f, 0.4186470f }, { 0.2185120f, 0.0611580f, 0.4253920f },
    { 0.2253020f, 0.0604450f, 0.4317420f }, { 0.2320770f, 0.0598890f, 0.4376950f },
    { 0.2388260f, 0.0595170f, 0.4432560f }, { 0.2455430f, 0.0593520f, 0.4484360f },
    { 0.2522200f, 0.0594150f, 0.4532480f }, { 0.2588570f, 0.0597060f, 0.4577100f },
    { 0.2654470f, 0.0602370f, 0.4618400f }, { 0.2719940f, 0.0609940f, 0.4656600f },
    { 0.2784930f, 0.0619780f, 0.4691900f }, { 0.2849510f, 0.0631680f, 0.4724510f },
    { 0.2913660f, 0.0645530f, 0.4754620f }, { 0.2977400f, 0.0661170f, 0.4782430f },
    { 0.3040810f, 0.0678350f, 0.4808120f }, { 0.3103820f, 0.0697020f, 0.4831860f },
    { 0.3166540f, 0.0716900f, 0.4853800f }, { 0.3228990f, 0.0737820f, 0.4874080f },
    { 0.3291140f, 0.0759720f, 0.4892870f }, { 0.3353080f, 0.0782360f, 0.4910240f },
    { 0.3414820f, 0.0805640f, 0.4926310f }, { 0.3476360f, 0.0829460f, 0.4941210f },
    { 0.3537730f, 0.0853730f, 0.4955010f }, { 0.3598980f, 0.0878310f, 0.4967780f },
    { 0.3660120f, 0.0903140f, 0.4979600f }, { 0.3721160f, 0.0928160f, 0.4990530f },
    { 0.3782110f, 0.0953320f, 0.5000670f }, { 0.3842990f, 0.0978550f, 0.5010020f },
    { 0.3903840f, 0.1003790f, 0.5018640f }, { 0.3964670f, 0.1029020f, 0.5026580f },
    { 0.4025480f, 0.1054200f, 0.5033860f }, { 0.4086290f, 0.1079300f, 0.5040520f },
    { 0.4147090f, 0.1104310f, 0.5046620f }, { 0.4207910f, 0.1129200f, 0.5052150f },
    { 0.4268770f, 0.1153950f, 0.5057140f }, { 0.4329670f, 0.1178550f, 0.5061600f },
    { 0.4390620f, 0.1202980f, 0.5065550f }, { 0.4451630f, 0.1227240f, 0.5069010f },
    { 0.4512710f, 0.1251320f, 0.5071980f }, { 0.4573860f, 0.1275220f, 0.5074480f },
    { 0.4635080f, 0.1298930f, 0.5076520f }, { 0.4696400f, 0.1322450f, 0.5078090f },
    { 0.4757800f, 0.1345770f, 0.5079210f }, { 0.4819290f, 0.1368910f, 0.5079890f },
    { 0.4880880f, 0.1391860f, 0.5080110f }, { 0.4942580f, 0.1414620f, 0.5079880f },
    { 0.5004380f, 0.1437190f, 0.5079200f }, { 0.5066290f, 0.1459580f, 0.5078060f },
    { 0.5128310f, 0.1481790f, 0.5076480f }, { 0.5190450f, 0.1503830f, 0.5074430f },
    { 0.5252700f, 0.1525690f, 0.5071920f }, { 0.5315070f, 0.1547390f, 0.5068950f },
    { 0.5377550f, 0.1568940f, 0.5065510f }, { 0.5440150f, 0.1590330f, 0.5061590f },
    { 0.5502870f, 0.1611580f, 0.5057190f }, { 0.5565710f, 0.1632690f, 0.5052300f },
    { 0.5628660f, 0.1653680f, 0.5046920f }, { 0.5691720f, 0.1674540f, 0.5041050f },
    { 0.5754900f, 0.1695300f, 0.5034660f }, { 0.5818190f, 0.1715960f, 0.5027770f },
    { 0.5881580f, 0.1736520f, 0.5020350f }, { 0.5945080f, 0.1757010f, 0.5012410f },
    { 0.6008680f, 0.1777430f, 0.5003940f }, { 0.6072380f, 0.1797790f, 0.4994920f },
    { 0.6136170f, 0.1818110f, 0.4985360f }, { 0.6200050f, 0.1838400f, 0.4975240f },
    { 0.6264010f, 0.1858670f, 0.4964560f }, { 0.6328050f, 0.1878930f, 0.4953320f },
    { 0.6392160f, 0.1899210f, 0.4941500f }, { 0.6456330f, 0.1919520f, 0.4929100f },
    { 0.6520560f, 0.1939860f, 0.4916110f }, { 0.6584830f, 0.1960270f, 0.4902530f },
    { 0.6649150f, 0.1980750f, 0.4888360f }, { 0.6713490f, 0.2001330f, 0.4873580f },
    { 0.6777860f, 0.2022030f, 0.4858190f }, { 0.6842240f, 0.2042860f, 0.4842190f },
    { 0.6906610f, 0.2063840f, 0.4825580f }, { 0.6970980f, 0.2085010f, 0.4808350f },
    { 0.7035320f, 0.2106380f, 0.4790490f }, { 0.7099620f, 0.2127970f, 0.4772010f },
    { 0.7163870f, 0.2149820f, 0.4752900f }, { 0.7228050f, 0.2171940f, 0.4733160f },
    { 0.7292160f, 0.2194370f, 0.4712790f }, { 0.7356160f, 0.2217130f, 0.4691800f },
    { 0.7420040f, 0.2240250f, 0.4670180f }, { 0.7483780f, 0.2263770f, 0.4647940f },
    { 0.7547370f, 0.2287720f, 0.4625090f }, { 0.7610770f, 0.2312140f, 0.4601620f },
    { 0.7673980f, 0.2337050f, 0.4577550f }, { 0.7736950f, 0.2362490f, 0.4552890f },
    { 0.7799680f, 0.2388510f, 0.4527650f }, { 0.7862120f, 0.2415140f, 0.4501840f },
    { 0.7924270f, 0.2442420f, 0.4475430f }, { 0.7986080f, 0.2470400f, 0.4448480f },
    { 0.8047520f, 0.2499110f, 0.4421020f }, { 0.8108550f, 0.2528610f, 0.4393050f },
    { 0.8169140f, 0.2558950f, 0.4364610f }, { 0.8229260f, 0.2590160f, 0.4335730f },
    { 0.8288860f, 0.2622290f, 0.4306440f }, { 0.8347910f, 0.2655400f, 0.4276710f },
    { 0.8406360f, 0.2689530f, 0.4246660f }, { 0.8464160f, 0.2724730f, 0.4216310f },
    { 0.8521260f, 0.2761060f, 0.4185730f }, { 0.8577630f, 0.2798570f, 0.4154960f },
    { 0.8633200f, 0.2837290f, 0.4124030f }, { 0.8687930f, 0.2877280f, 0.4093030f },
    { 0.8741760f, 0.2918590f, 0.4062050f }, { 0.8794640f, 0.2961250f, 0.4031180f },
    { 0.8846510f, 0.3005300f, 0.4000470f }, { 0.8897310f, 0.3050790f, 0.3970020f },
    { 0.8947000f, 0.3097730f, 0.3939950f }, { 0.8995520f, 0.3146160f, 0.3910370f },
    { 0.9042810f, 0.3196100f, 0.3881370f }, { 0.9088840f, 0.3247550f, 0.3853080f },
    { 0.9133540f, 0.3300520f, 0.3825630f }, { 0.9176890f, 0.3355000f, 0.3799150f },
    { 0.9218840f, 0.3410980f, 0.3773760f }, { 0.9259370f, 0.3468440f, 0.3749590f },
    { 0.9298450f, 0.3527340f, 0.3726770f }, { 0.9336060f, 0.3587640f, 0.3705410f },
    { 0.9372210f, 0.3649290f, 0.3685670f }, { 0.9406870f, 0.3712240f, 0.3667620f },
    { 0.9440060f, 0.3776430f, 0.3651360f }, { 0.9471800f, 0.3841780f, 0.3637010f },
    { 0.9502100f, 0.3908200f, 0.3624680f }, { 0.9530990f, 0.3975630f, 0.3614380f },
    { 0.9558490f, 0.4044000f, 0.3606190f }, { 0.9584640f, 0.4113240f, 0.3600140f },
    { 0.9609490f, 0.4183230f, 0.3596300f }, { 0.9633100f, 0.4253900f, 0.3594690f },
    { 0.9655490f, 0.4325190f, 0.3595290f }, { 0.9676710f, 0.4397030f, 0.3598100f },
    { 0.9696800f, 0.4469360f, 0.3603110f }, { 0.9715820f, 0.4542100f, 0.3610300f },
    { 0.9733810f, 0.4615200f, 0.3619650f }, { 0.9750820f, 0.4688610f, 0.3631110f },
    { 0.9766900f, 0.4762260f, 0.3644660f }, { 0.9782100f, 0.4836120f, 0.3660250f },
    { 0.9796450f, 0.4910140f, 0.3677830f }, { 0.9810000f, 0.4984280f, 0.3697340f },
    { 0.9822790f, 0.5058510f, 0.3718740f }, { 0.9834850f, 0.5132800f, 0.3741980f },
    { 0.9846220f, 0.5207130f, 0.3766980f }, { 0.9856930f, 0.5281480f, 0.3793710f },
    { 0.9867000f, 0.5355820f, 0.3822100f }, { 0.9876460f, 0.5430150f, 0.3852100f },
    { 0.9885330f, 0.5504460f, 0.3883650f }, { 0.9893630f, 0.5578730f, 0.3916710f },
    { 0.9901380f, 0.5652960f, 0.3951220f }, { 0.9908710f, 0.5727060f, 0.3987140f },
    { 0.9915580f, 0.5801070f, 0.4024410f }, { 0.9921960f, 0.5875020f, 0.4062990f },
    { 0.9927850f, 0.5948910f, 0.4102830f }, { 0.9933260f, 0.6022750f, 0.4143900f },
    { 0.9938340f, 0.6096440f, 0.4186130f }, { 0.9943090f, 0.6169990f, 0.4229500f },
    { 0.9947380f, 0.6243500f, 0.4273970f }, { 0.9951220f, 0.6316960f, 0.4319510f },
    { 0.9954800f, 0.6390270f, 0.4366070f }, { 0.9958100f, 0.6463440f, 0.4413610f },
    { 0.9960960f, 0.6536590f, 0.4462130f }, { 0.9963410f, 0.6609690f, 0.4511600f },
    { 0.9965800f, 0.6682560f, 0.4561920f }, { 0.9967750f, 0.6755410f, 0.4613140f },
    { 0.9969250f, 0.6828280f, 0.4665260f }, { 0.9970770f, 0.6900880f, 0.4718110f },
    { 0.9971860f, 0.6973490f, 0.4771820f }, { 0.9972540f, 0.7046110f, 0.4826350f },
    { 0.9973250f, 0.7118480f, 0.4881540f }, { 0.9973510f, 0.7190890f, 0.4937550f },
    { 0.9973510f, 0.7263240f, 0.4994280f }, { 0.9973410f, 0.7335450f, 0.5051670f },
    { 0.9972850f, 0.7407720f, 0.5109830f }, { 0.9972280f, 0.7479810f, 0.5168590f },
    { 0.9971380f, 0.7551900f, 0.5228060f }, { 0.9970190f, 0.7623980f, 0.5288210f },
    { 0.9968980f, 0.7695910f, 0.5348920f }, { 0.9967270f, 0.7767950f, 0.5410390f },
    { 0.9965710f, 0.7839770f, 0.5472330f }, { 0.9963690f, 0.7911670f, 0.5534990f },
    { 0.9961620f, 0.7983480f, 0.5598200f }, { 0.9959320f, 0.8055270f, 0.5662020f },
    { 0.9956800f, 0.8127060f, 0.5726450f }, { 0.9954240f, 0.8198750f, 0.5791400f },
    { 0.9951310f, 0.8270520f, 0.5857010f }, { 0.9948510f, 0.8342130f, 0.5923070f },
    { 0.9945240f, 0.8413870f, 0.5989830f }, { 0.9942220f, 0.8485400f, 0.6056960f },
    { 0.9938660f, 0.8557110f, 0.6124820f }, { 0.9935450f, 0.8628590f, 0.6192990f },
    { 0.9931700f, 0.8700240f, 0.6261890f }, { 0.9928310f, 0.8771680f, 0.6331090f },
    { 0.9924400f, 0.8843300f, 0.6400990f }, { 0.9920890f, 0.8914700f, 0.6471160f },
    { 0.9916880f, 0.8986270f, 0.6542020f }, { 0.9913320f, 0.9057630f, 0.6613090f },
    { 0.9909300f, 0.9129150f, 0.6684810f }, { 0.9905700f, 0.9200490f, 0.6756750f },
    { 0.9901750f, 0.9271960f, 0.6829260f }, { 0.9898150f, 0.9343290f, 0.6901980f },
    { 0.9894340f, 0.9414700f, 0.6975190f }, { 0.9890770f, 0.9486040f, 0.7048630f },
    { 0.9887170f, 0.9557420f, 0.7122420f }, { 0.9883670f, 0.9628780f, 0.7196490f },
    { 0.9880330f, 0.9700120f, 0.7270770f }, { 0.9876910f, 0.9771540f, 0.7345360f },
    { 0.9873870f, 0.9842880f, 0.7420020f }, { 0.9870530f, 0.9914380f, 0.7495040f },
};

static const f64 g_hosek_datasets[11][1080] = {
    {
        -0x1.ad22bbecaab8ap+3, -0x1.df0374ff865d8p+1, -0x1.4eb1feeb2d0a2p+2, 0x1.53a8d64d7f0edp+2, -0x1.659b4fd225515p-6, 0x1.32b95b0000d6cp-3,
        -0x1.1f48b360b4b29p-17, 0x1.bbc558644523fp+0, 0x1.c3f01d33ed6d5p-1, -0x1.c895810624dd3p+3, -0x1.c684be40420f7p+1, 0x1.d4877681669cfp-5,
        0x1.442c50c0e2b3cp-2, -0x1.e0ed5b0cc1039p-5, 0x1.112e910d031dcp-3, 0x1.2a85fc351a961p-16, 0x1.81183b60285ecp+0, 0x1.f337e117dd6c5p-1,
        -0x1.1e99c7bcc2939p+1, -0x1.1296073de1e2ep+2, -0x1.7fbce0c67ed4fp-1, 0x1.255ff7b75c224p-2, -0x1.ecfb910576618p-5, 0x1.0f8b65fa2fdc6p-3,
        -0x1.5c7a718ea23f9p-13, 0x1.bb6c3760bf5d8p+0, 0x1.4d7c187f52c67p-1, -0x1.5610cf5b1c865p+0, -0x1.f968364a3ee87p-3, 0x1.959ee1d7f6cc8p-2,
        -0x1.13685ce0aba6ep-4, -0x1.742d2e3674305p-3, 0x1.4d70e1948507cp-7, 0x1.3f9c2ff3790e2p-11, 0x1.fca2ca9ac3654p+0, 0x1.6a50d6b228dcap+0,
        -0x1.8de4b44a1f080p+0, -0x1.cfc03bc4d22c9p+0, 0x1.76426f1059139p-1, 0x1.cf27789d7e334p-10, 0x1.27e3b03e20cd0p-1, 0x1.3cbbf86932c98p-1,
        -0x1.cc26bd36b5516p-10, -0x1.ba8bed08ac76fp-6, 0x1.146e8f29d40eep-2, -0x1.b09f1bb999ea2p-1, -0x1.220ee21b12ab0p-1, 0x1.1aec1135b2697p-1,
        -0x1.7418ab9d7d28fp-9, -0x1.2388db0574b40p+2, 0x1.21463cfb3311ap-2, 0x1.0646a73f85b82p-8, 0x1.1d3cbc48f10aap+0, 0x1.53d174d239f41p-1,
        -0x1.9f777079e59f3p+3, -0x1.e3461b6d43d04p+1, -0x1.4b1b21c475e63p+2, 0x1.5441d4b6a619ep+2, -0x1.a57f4b39ba35fp-6, 0x1.3699920cdd5e1p-3,
        -0x1.1668216320f91p-17, 0x1.ab6e1deacc921p+0, 0x1.ccd349be8ff32p-1, -0x1.c0d82fd75e204p+3, -0x1.e4ceb356da017p+1, 0x1.37c8fc88a72e0p-4,
        0x1.023d98e7c2f26p-2, -0x1.e00c8a7cf1176p-5, 0x1.6728f6994ef10p-3, 0x1.87c191c58eb9cp-15, 0x1.75930be0ded29p+0, 0x1.ccbad47cc476cp-1,
        -0x1.185a4f00ef135p+1, -0x1.c9a9d1f601798p+1, -0x1.f8ef19feaec73p-2, 0x1.8b5f499199700p-5, -0x1.16693b2cfcb85p-4, 0x1.18a6caaf9127bp-5,
        -0x1.70514bcd08061p-12, 0x1.fa79aae6c8f75p+0, 0x1.c5f7362ce2b72p-1, -0x1.353f316e37154p+1, -0x1.740b135979182p+0, 0x1.bc8dacfc4ced2p-3,
        0x1.12b1e91bb7ec7p-3, -0x1.8a832b990afe6p-3, 0x1.b1ceffacf3e97p-4, 0x1.64b5a60379201p-10, 0x1.967525460aa65p+0, 0x1.f6d7d467cbc13p-1,
        -0x1.0d08fcfec3bfep-1, -0x1.a2de580f8b8e4p-1, 0x1.81d3f4087af8cp-1, -0x1.103ffe9daa4a7p-5, 0x1.cd1f59619b259p-2, 0x1.27d9231c64ba9p-1,
        -0x1.0c0553c94d32ep-8, 0x1.55835b69b3220p-2, 0x1.5d8d0104e2bddp-1, -0x1.47b5286b59147p+0, -0x1.0382e44b6e936p+0, 0x1.1d93b701896d0p-1,
        0x1.f4210acdca89ep-11, -0x1.3bd651b0ccbc0p+2, 0x1.0ea19794dc9b7p-2, 0x1.495fafe8e65dfp-7, 0x1.da69453df7b25p-1, 0x1.fff8154ff35d6p-2,
        -0x1.9d84dfce3150ep+3, -0x1.e8ee73e681a9cp+1, -0x1.1ea38fbca105ap+2, 0x1.254ea077036cap+2, -0x1.8360dd90696f3p-6, 0x1.4bbda3641db6dp-3,
        -0x1.99d71c417a9d4p-19, 0x1.a5897a67a52acp+0, 0x1.054ae784def77p-1, -0x1.ca97785729b28p+3, -0x1.e21344806290fp+1, 0x1.f8d8ec95bff04p-2,
        -0x1.f8d45ce406a53p-6, -0x1.0b2636a07b0a3p-4, 0x1.4059062b932bcp-3, 0x1.6a5a1614f8065p-12, 0x1.6db2a27f1b691p+0, 0x1.b993a63a91cc4p-2,
        -0x1.45052934acaffp+1, -0x1.bac2efd438d1ep+1, -0x1.827f72a6e6893p-2, -0x1.738cd3b87958bp-2, -0x1.b3166aa59047ep-3, -0x1.bd085e9e45fbbp-7,
        -0x1.db3748c18fd7dp-10, 0x1.1f61240746456p+1, 0x1.7311805b04329p-1, -0x1.3255e28aa4335p+1, -0x1.f01a1554fbdadp+0, 0x1.9bfd56d853e99p-4,
        0x1.2c6f9b994e1a4p-1, 0x1.0eda3dce97a82p-2, 0x1.218655193708bp-3, 0x1.a209189c47e39p-8, 0x1.2405e5f30e7ffp+0, 0x1.4354e2b063e08p+0,
        -0x1.e59d6352b5af8p-4, -0x1.9199e36b74c32p-3, 0x1.714a9a58057a9p-1, -0x1.69433ff0b0d7ap-3, -0x1.000c73abc9470p+0, 0x1.407f7b0a62599p-1,
        -0x1.243ee4166a7aap-6, 0x1.8ee1876ef4aa6p-1, 0x1.4c422036006d1p-2, -0x1.8ce219652bd3cp+0, -0x1.55652bd3c3611p+0, 0x1.1fa60b97e3b6fp-1,
        0x1.a404f7b68562bp-6, -0x1.407e6b3fe9faep+2, 0x1.0b2e748791596p-4, 0x1.5d36064c4a5b7p-5, 0x1.79715c63ae254p-1, 0x1.0c495c6a6421fp-1,
        -0x1.8afe9b7bf1e8ep+3, -0x1.ed0a3d70a3d71p+1, -0x1.f4a265f0f5a10p+1, 0x1.00b9884c6a3bep+2, -0x1.c00218def416cp-6, 0x1.04917a1067565p-3,
        -0x1.ffeba660603fcp-18, 0x1.a96e8af81626bp+0, 0x1.cc7ce2a9ade3dp-1, -0x1.afe9a2c669058p+3, -0x1.cbdcf893faf42p+1, 0x1.55cf2495e17e3p+0,
        -0x1.e2a2502180835p-1, -0x1.d65028e24c65ep-5, 0x1.8ffc3f0045f60p-4, 0x1.cee446118f7b0p-15, 0x1.6db5b70691ea8p+0, -0x1.b61d8cd8c0f6dp-2,
        -0x1.b326aec0724b7p+1, -0x1.e8cbfb15b573fp+1, -0x1.bd58aabc00ccbp-1, 0x1.16ee30caa326ep-2, -0x1.752ef25bd28ebp-2, 0x1.fb654bb43378dp-4,
        -0x1.100ffb4749f0bp-11, 0x1.23bc01a36e2ebp+1, 0x1.d750c1b97353bp+0, -0x1.ecd6c2efd438dp+0, -0x1.8a11ba3ca7504p+0, 0x1.1a654fe5f1610p-2,
        -0x1.079e2442d567ap-4, 0x1.4b18548a9bcfdp-1, 0x1.f9585b8bc1eaap-6, 0x1.9840fef8c3f69p-9, 0x1.42836eb4e9814p+0, 0x1.063a0eef870c0p-1,
        -0x1.243096a0c0d54p-1, -0x1.56d83fc7962c2p-1, 0x1.5c10d1089baffp-1, 0x1.624ff2869ab95p-1, -0x1.f30da5daf07c0p+1, 0x1.30d88b46f07f6p-1,
        -0x1.881fb425610d9p-7, 0x1.249b87b06309cp-1, 0x1.4e421b2d82f01p-1, -0x1.5f354c122749fp+0, -0x1.246fbd273d5bbp+0, 0x1.0aa3bddfc9ff9p-1,
        -0x1.259eed62e6cc7p-8, -0x1.4092a30553261p+2, 0x1.005136537923ep-3, 0x1.214d376b5131dp-5, 0x1.c15ebc4df9881p-1, 0x1.fff1f9acffa7fp-2,
        -0x1.d31dbca9691a7p+3, -0x1.eab228dc981bfp+1, -0x1.0984944ed6fdbp+2, 0x1.0d02602c9081cp+2, -0x1.970b7f900317ep-6, 0x1.e74d81931296ep-4,
        0x1.b4e0de2be3c15p-12, 0x1.bfb4a2339c0ecp+0, 0x1.fff8afa9a6571p-2, -0x1.875df6555c52ep+3, -0x1.f8950fc71d606p+1, 0x1.2eddce7cd0353p+0,
        -0x1.cdc19dc4a1852p-1, -0x1.7c713a54e58a9p-5, 0x1.fadec36f55f93p-4, -0x1.35544218f6936p-9, 0x1.78944ed6fda83p+0, 0x1.0f4d056c508b3p-1,
        -0x1.05023e9ea1405p+2, -0x1.a16b97fe8ee6cp+1, -0x1.1a9fc1d1c7079p-1, 0x1.bd49e5265fe62p-3, -0x1.6edb148e2c7e1p-2, 0x1.47c71eb7fc055p-6,
        0x1.4414dc1ee9132p-7, 0x1.1981cf7878b7ap+1, 0x1.1a3f4666ec9e2p-2, -0x1.3fe15ca6ca03cp+1, -0x1.344628027d88cp+1, 0x1.15d854147f3e0p-5,
        -0x1.f93ec05a22b64p-5, 0x1.82d674157b924p-1, 0x1.e12076980cd1ap-3, -0x1.9048b7ffb62e2p-6, 0x1.541b328b6d86fp+0, 0x1.5951e75360d02p+0,
        0x1.bf0233e1d9cf4p-5, -0x1.79b565d2eda33p-4, 0x1.7b0e3623a87bbp-1, 0x1.1cf1d092542b0p-1, -0x1.48a35935fc3b5p+2, 0x1.356db4388150dp-2,
        0x1.2a10e02214270p-5, 0x1.1cadfc272d6b7p-1, 0x1.745e9185cee18p-3, -0x1.971bde82d7b63p+0, -0x1.582602c9081c3p+0, 0x1.ec1ce00a9732bp-2,
        0x1.01f8bec31ece2p-1, -0x1.af7143393ab43p+1, 0x1.3755227144100p-2, 0x1.3cfed2c8283c2p-9, 0x1.cbc4453ece71fp-1, 0x1.7edf4d0211523p-1,
        -0x1.b1a4bdba0a527p+2, -0x1.b7e74299d883cp+1, -0x1.592e72da122fbp+1, 0x1.5ecea28fe260bp+1, -0x1.4a552e04cb15fp-5, 0x1.a88b6f346b419p-4,
        0x1.551fc9a157a9cp-14, 0x1.c4649906cca2ep+0, 0x1.148ca08cd2e1cp-1, -0x1.f33cf2cf95d4fp+2, -0x1.6efbc1acde1a0p+1, 0x1.7a99c7bcc2939p+0,
        -0x1.61522a6f3f530p+0, -0x1.53be9bb1a1ce2p-3, 0x1.91f49716319abp-3, -0x1.55754b8848f73p-11, 0x1.a26559f6ec5b0p+0, 0x1.b8645ffbe91a1p-2,
        -0x1.191d2178f68bep+2, -0x1.edd24180d3cffp+1, -0x1.05a31a4bdba0ap+0, 0x1.730b7c3504c49p+0, 0x1.1b9de481f5382p-2, -0x1.552e077a47c4cp-2,
        0x1.cc9498a8d8d1cp-9, 0x1.f12e514c22ee4p+0, 0x1.969a9e7c57697p-2, -0x1.3c1f2990f301fp+1, -0x1.5b79420b3d4aep+0, 0x1.b4c1a8ac5c140p-3,
        -0x1.eb31d2e0e3044p+0, -0x1.0c5b18548a9bdp+2, 0x1.9ecd042a312bfp-1, -0x1.3abeeb96442d3p-7, 0x1.d82d6a9c560c8p+0, 0x1.951244a6223e2p+0,
        -0x1.8d4ac951ee096p-1, -0x1.4c4eb56fb8f58p+0, 0x1.6eb6b5335313ap-1, 0x1.740e27e0ef998p+1, -0x1.a6f884e17bb08p-1, -0x1.282744e8675d0p-2,
        0x1.e8b7cf64aca7fp-7, 0x1.0b7195c477e9ap-4, -0x1.5672f8f0ed129p-5, -0x1.fe12620253975p-1, -0x1.4c3914f483cb0p-1, 0x1.92c640c1912f6p-2,
        -0x1.376f3154fb73cp-8, -0x1.2e31db445ed4ap+2, 0x1.35ec735b416f3p-1, 0x1.c4aa584783911p-9, 0x1.3f66516db0dd8p+0, 0x1.bc13b69629a29p-1,
        -0x1.e35f41aef6f8fp+2, -0x1.9c0bdcad14a0ap+1, -0x1.5d7891e215337p+1, 0x1.60c2480e8c8acp+1, -0x1.418c1c2d88238p-5, 0x1.57d7f06c642c5p-4,
        0x1.3db6de92b6c03p-13, 0x1.d82b40f66a551p+0, 0x1.13ed3e5c5c217p-1, -0x1.0fd4d834091c1p+3, -0x1.91bb4916ca46ep+1, 0x1.6cbbb1f255f35p+0,
        -0x1.44f28c79f6662p+0, -0x1.3fcfc3f811f4fp-3, 0x1.69e4d5d80e497p-3, -0x1.3442b8f362490p-10, 0x1.a8bc48f10a99bp+0, 0x1.7f9a9a4a99814p-2,
        -0x1.2b11f926c7eaep+2, -0x1.032b7baecd078p+2, -0x1.0710cb295e9e2p+0, 0x1.127f1b6912125p+0, 0x1.43eb1ec76b640p-4, -0x1.cb899392189bep-3,
        0x1.95b4f3115a1a8p-8, 0x1.fd23704790b85p+0, 0x1.564275c655ba4p-1, -0x1.20c8711d798d9p+1, -0x1.42239e6ab9b24p+0, 0x1.c23a449f6c417p-3,
        -0x1.4bd651b0ccbc0p+0, -0x1.99b9628cbd124p+1, 0x1.480da50430e73p-1, -0x1.f49df7215f205p-7, 0x1.bc36a832b990bp+0, 0x1.2ba7daa4fca43p+0,
        -0x1.8ed9dc7fc8374p-1, -0x1.44eb24a6a875dp+0, 0x1.435682c3943eep-1, 0x1.2f367a0f9096cp+1, -0x1.32fc58ab92c06p+0, -0x1.34062c69eb562p-3,
        0x1.1bfbd44c48022p-6, 0x1.0481da6033468p-2, 0x1.1a4ae353210f4p-2, -0x1.0c02afdda8bd2p+0, -0x1.65f9dbf9907a3p-1, 0x1.72c07c5c71f0ep-2,
        0x1.2da39c7ccddbfp-4, -0x1.40cca70d1fa33p+2, 0x1.b237fcc68f9bfp-2, 0x1.254ef459d9903p-5, 0x1.33cbd556084a5p+0, 0x1.404c12fe0985cp-1,
        -0x1.2de56abde3fbcp+4, -0x1.1f6ec5b078d93p+2, -0x1.d4894c447c30dp+1, 0x1.da2413db7f173p+1, -0x1.02be15a4d7e63p-5, 0x1.f7c54e534a29fp-4,
        0x1.e41b74afe82b2p-11, 0x1.bed666a98244fp+0, 0x1.009c5b14f98c5p-1, -0x1.3dcfbfc6540ccp+4, -0x1.c3a2a4db163bbp+1, 0x1.66d905c033615p+0,
        -0x1.30fe154434e33p+0, -0x1.322c78031be94p-4, -0x1.67701bf1ce0e1p-6, -0x1.50c9937ec4ce7p-8, 0x1.b5ce6c093d966p+0, 0x1.1840837dce620p-1,
        0x1.1235b4edb2f66p-1, -0x1.5d653c9abb01dp+2, -0x1.c308497a9d551p-1, 0x1.311a2bfb308d6p-1, -0x1.5314c3dc6342cp-2, 0x1.8cfa2d5827df4p-2,
        0x1.5c55d6cc2a0fap-6, 0x1.ee0bd44998d04p+0, 0x1.81b9ec1f786b5p-3, -0x1.916a2f48c2e77p+1, -0x1.248cea5eae0b4p-2, 0x1.ad6ba8c586877p-4,
        -0x1.8ab1cae8c6fe5p-1, 0x1.af70153bd1676p-3, -0x1.30d6bf94d5e58p-3, -0x1.a7c012d519cd6p-5, 0x1.c4f0f9d2bf551p+0, 0x1.86b884406c00ep+0,
        0x1.3288e9482d964p-3, -0x1.d586a24610859p-1, 0x1.202a48a8e63dbp-1, 0x1.bbcd466f5019fp+0, -0x1.322d98bf7f067p+2, 0x1.6d9a0f0a5efe9p-2,
        0x1.2ef6c3405c10ap-4, 0x1.94fdc4bc5d130p-2, 0x1.6e67df03d36bap-10, -0x1.d6f9335d249e4p+0, -0x1.477d955714b9dp+0, 0x1.44f77a1f80cecp-2,
        0x1.18a4e379b77c0p+0, -0x1.0acb252ce032ep+2, 0x1.b28facb0cd92cp-3, 0x1.6067ff6db3e2ap-6, 0x1.26c881e4712e4p+0, 0x1.725c0b9991362p-1,
        -0x1.26930be0ded29p+4, -0x1.3365cf67b1c00p+2, -0x1.38908e581cf78p+2, 0x1.3d95421c04428p+2, -0x1.b941aa9a47ea5p-6, 0x1.be6e14b0912cep-4,
        -0x1.a95644c211310p-18, 0x1.b9d249e44fa05p+0, 0x1.c73467e69926bp-1, -0x1.378870110a138p+4, -0x1.7b0a915379fa9p+1, 0x1.f6874c8ffb8b2p+0,
        -0x1.f142a23bff8a9p+0, -0x1.c6aa691fa93dap-5, 0x1.203696bff578fp-4, -0x1.3a145d61026f1p-11, 0x1.ce9de8b3b3205p+0, -0x1.22b62b7e3ba2dp-7,
        0x1.eaebdb85cd340p-1, -0x1.984eb13dfb0d5p+2, -0x1.0566277c45cbcp+0, 0x1.e9808d591976dp-1, -0x1.bd8adab9f559bp-3, 0x1.60cf45a2f7665p-4,
        0x1.be63528abc5c1p-7, 0x1.f41a79fec99f2p+0, 0x1.7c07f4c1079cbp-1, -0x1.ce0ccff21b3afp+1, -0x1.de04e118e7b61p-10, 0x1.9c4a78f50956fp-6,
        -0x1.c82f405f6ba06p-1, 0x1.c4289118c197ep-3, 0x1.6d2be7e557075p-3, -0x1.5fc2d379ba2b3p-5, 0x1.9b9f666234a88p+0, 0x1.21add9c27e953p+0,
        0x1.37b0cb0e86ab8p-1, -0x1.594ed2cbea4ecp-1, 0x1.b1cc532a497fap-2, 0x1.81844d013a92ap+0, -0x1.0c9db65ecc3e3p+2, 0x1.a322bcc36a4d8p-3,
        0x1.08055d0c1f9e0p-4, 0x1.8f01f4ccc616dp-1, 0x1.4e0cf4db08cfbp-2, -0x1.1301c92ddbdb6p+1, -0x1.990f51ac9afe2p+0, 0x1.444948486e2dep-2,
        0x1.3508bb906466bp+1, -0x1.0ce2bcf91a32bp+2, 0x1.9c047834c503bp-4, 0x1.8007a7942e1fdp-5, 0x1.ddf8a3eb2c336p-1, 0x1.0ed4a50862a51p-1,
        -0x1.1e0aefb2aae29p+4, -0x1.37e72da122fadp+2, -0x1.771e4b44a1f08p+2, 0x1.77720c8cd63ccp+2, -0x1.00476315f9e76p-6, 0x1.1d650034d925ap-4,
        0x1.8d24ef8d3bf44p-11, 0x1.c49fe86833c60p+0, 0x1.2bdb93392d483p-1, -0x1.354779a6b50b1p+4, -0x1.05ededaec4a41p+2, 0x1.56fadf2ecf206p+1,
        -0x1.47203a322af57p+1, -0x1.568ab0f37d65bp-5, 0x1.a349e6d3df0fcp-4, -0x1.86de33b00e58cp-8, 0x1.a02d490e66cb1p+0, 0x1.9d5e7fe817abfp-2,
        0x1.c9d9f4d37c137p+0, -0x1.69c3e74afd545p+2, -0x1.847c200c0f020p+0, 0x1.40649906cca2ep+0, -0x1.c7dde52304e7cp-3, -0x1.bc4cb768b7798p-4,
        0x1.0c170f911794fp-5, 0x1.11cd4ed2cbea5p+1, 0x1.8cf7ec3547e07p-2, -0x1.ae9107faa044bp+1, -0x1.4e7caea747d80p-2, 0x1.0d16d457db893p-3,
        -0x1.60b87bdcf0308p-1, 0x1.be1ba2f3b56eep-2, 0x1.3f84b6b385d3fp-2, -0x1.645b7c528be90p-4, 0x1.c007fed20296bp+0, 0x1.393a4f8726d05p+0,
        0x1.e98df6eecc607p-12, -0x1.ec26d2d2a04b6p-1, 0x1.3ba1cc6e023c2p-2, 0x1.4c873365881a1p+0, -0x1.17c4ef88b9778p+2, 0x1.6a500aaf5b77dp-4,
        0x1.0af3f1d4c4121p-3, 0x1.2b32ce89656efp-1, 0x1.16695cbaebf9cp-2, -0x1.c25918a009f62p+0, -0x1.62d59d55e6bc6p+0, 0x1.e135e819596d6p-3,
        0x1.97996fa82e87dp+0, -0x1.8819220ff5409p+1, 0x1.394a39093609ap-3, 0x1.18eb38c89e69ep-5, 0x1.07c158fb43d8ap+0, 0x1.6226bd032b2dbp-1,
        -0x1.ad22e5de15ca7p+3, -0x1.defb65668c261p+1, -0x1.4eb10ba6266fdp+2, 0x1.53a98676a7265p+2, -0x1.57361cc78bf04p-6, 0x1.3328085cc5d3bp-3,
        -0x1.d75036d2251afp-18, 0x1.bb9f340d4dc66p+0, 0x1.c3ef6eb8447f9p-1, -0x1.c895d4e8fb00cp+3, -0x1.c67c06e19b90fp+1, 0x1.d5815c0b18b7ep-5,
        0x1.4441dd1a21ea3p-2, -0x1.dcdce548c494fp-5, 0x1.11958969a0ad9p-3, 0x1.a418cccb375aep-13, 0x1.80f840181e03fp+0, 0x1.f33743632c1f4p-1,
        -0x1.1e9c3ce2089e3p+1, -0x1.1290bc7b45f18p+2, -0x1.7fa6520ec08d2p-1, 0x1.2573fed55d950p-2, -0x1.eb05ad131e14fp-5, 0x1.0fd99f4326c64p-3,
        -0x1.1b14c4b84a419p-11, 0x1.bb4f2f123c42ap+0, 0x1.4d7b81809e201p-1, -0x1.561b089a02752p+0, -0x1.f88be8002ef9fp-3, 0x1.95e03c155a046p-2,
        -0x1.134ef75ef1a80p-4, -0x1.73f77e513eb6fp-3, 0x1.4eb9e1e38a538p-7, 0x1.a7b3a77b9e4adp-11, 0x1.fc882f0e0a84cp+0, 0x1.6a5093964a59cp+0,
        -0x1.8df9378ee2867p+0, -0x1.cf9a49c2c1b11p+0, 0x1.76732df505d10p-1, 0x1.be82ff70b063bp-10, 0x1.27e83939dd716p-1, 0x1.3ca9478c868bap-1,
        -0x1.6639e2fe26310p-11, -0x1.c0dbf30570ad4p-6, 0x1.146c4750f7696p-2, -0x1.b0f58cdf76f38p-1, -0x1.21a071242f8a3p-1, 0x1.1b3a2c4bb8653p-1,
        -0x1.85fc8c60a996ap-9, -0x1.2388bda9435adp+2, 0x1.20dfbd6a593a3p-2, 0x1.a43d3a06dcca1p-12, 0x1.1d25460aa64c3p+0, 0x1.53cccda38c61ap-1,
        -0x1.94426fe718a87p+3, -0x1.0657d9dba908ap+2, -0x1.485ee568a5050p+2, 0x1.61b0a2ca9ac36p+2, -0x1.5bce67ac8c907p-6, 0x1.ec9122d292df7p-4,
        -0x1.0e78a0c90b68cp-17, 0x1.358dde7a743a6p+0, 0x1.ccb2272f18f24p-1, -0x1.b3a5e353f7ceep+3, -0x1.c4e4ead0c3d25p+1, 0x1.41a7c83085d9dp-3,
        0x1.60cb65c47ff73p-2, -0x1.b2bd36d7ad7b8p-5, 0x1.dbba7e15af94bp-3, 0x1.07d30c44c5768p-16, 0x1.271a9fbe76c8bp+0, 0x1.ce2d68eed6e2dp-1,
        -0x1.7a1d96e9bbf0ep+0, -0x1.d5081c2e33effp+1, -0x1.2758694da1738p-3, -0x1.5fba5a845aee1p-5, -0x1.34b38629d0331p-5, -0x1.1c5ef62f9ca5cp-3,
        -0x1.61fa10bfd040fp-13, 0x1.97b645a1cac08p+0, 0x1.c2cecfdc4bc5dp-1, -0x1.06835dedf1e08p+1, -0x1.78750c1b97354p+0, 0x1.54bec679cc74cp-2,
        0x1.94b6ce5dc684bp-3, -0x1.8b56ee235ea9ep-3, 0x1.21fe21d96e9bcp-2, 0x1.6be67f91b5be7p-11, 0x1.456d8f4f93bc1p+0, 0x1.f542a8f1fc314p-1,
        -0x1.7b5eecf561409p-2, -0x1.2a7ce4572d0d8p-1, 0x1.2b28a6117720dp+0, -0x1.1c41c2422f4f8p-3, 0x1.331e91bb7ec6bp-1, 0x1.87b098b99fc96p-2,
        -0x1.1ede78acf628fp-9, -0x1.d19080ec23aa3p-3, 0x1.7a8c444680eddp-1, -0x1.f9baeb22f9295p-1, -0x1.87860cf4db08dp-1, 0x1.c594b960087e5p-1,
        0x1.af28268fb6c1dp-5, -0x1.365cbbc2b94d9p+2, 0x1.0aa1511dffc54p-3, 0x1.662556844eb75p-8, 0x1.0ddfd76b8c401p-1, 0x1.001011c5fb217p-1,
        -0x1.9e398201cd5fap+3, -0x1.edf1843c3a42fp+1, -0x1.173ae2541d8e8p+2, 0x1.2a0ee49f51698p+2, -0x1.75e02bfa2edabp-6, 0x1.18e581cf7878bp-3,
        0x1.dcd2c00818aa5p-19, 0x1.5ab7ed41b75a7p+0, 0x1.0b5e7e3a98824p-1, -0x1.c834eb9a176dep+3, -0x1.df64e054690dep+1, 0x1.615abce4f83ccp-1,
        -0x1.b5ea3cf528e17p-5, -0x1.ad27ab6aa768cp-5, 0x1.d9ee02a77a2cfp-4, -0x1.4905087bc5356p-16, 0x1.07c8d1958969ap+0, 0x1.9d50f916d7b2ep-2,
        -0x1.1e3b57c4e2f38p+1, -0x1.c7b480a5accd5p+1, -0x1.af553d4936aabp-4, -0x1.336eae338491dp-2, -0x1.5cb923a29c77ap-3, 0x1.0d9417a48c66dp-5,
        -0x1.30396fc190a4fp-14, 0x1.d8d29131ec0b5p+0, 0x1.5d97f62b6ae7dp-1, -0x1.fdb7f1737542ap+0, -0x1.0396638433d6cp+1, 0x1.194c6cc01cbb2p-2,
        0x1.03ea1fc3eaa60p-1, 0x1.a516a55df2fa6p-3, 0x1.3ac929aa1d756p-3, 0x1.08ecf4c6a2219p-10, 0x1.b01da95e32bb4p-1, 0x1.49625a682b628p+0,
        -0x1.17eb9aee2d6fap-2, -0x1.8d05f28848388p-3, 0x1.1bab10ba62670p+0, -0x1.559f6ec5b078ep-3, -0x1.a0941c8216c61p-1, 0x1.95bd1b7ee1877p-2,
        -0x1.37c7cf5966702p-8, 0x1.3ac0e1063fb52p-3, 0x1.d69368fdf05b4p-2, -0x1.f4dc7d43f87d5p-1, -0x1.b0bf6ae47a688p-1, 0x1.d47ad080b673cp-1,
        0x1.c294a5131f6c8p-6, -0x1.3fc2c5e2cdc01p+2, 0x1.f683141c16b70p-4, 0x1.f692ae6de70e4p-7, 0x1.797939a7c17a9p-2, 0x1.003ac5ceabca2p-1,
        -0x1.8b035bd512ec7p+3, -0x1.e8c4b4d056c51p+1, -0x1.e6f6d7625204bp+1, 0x1.0601711947cfap+2, -0x1.9a85721a4eb5cp-6, 0x1.d6c2699c7bcc3p-4,
        -0x1.febc7a0cb84ccp-18, 0x1.5c90c4dec1c1dp+0, 0x1.cbdb3f565724bp-1, -0x1.afe0f3cb3e575p+3, -0x1.c6a31e7d9988dp+1, 0x1.782917507e9d9p+0,
        -0x1.cb52d73d69172p-1, -0x1.ccb22fe87afe2p-5, 0x1.b9c3702cb8c5bp-4, 0x1.86f4aef1a3239p-10, 0x1.1cf0307f23cc9p+0, -0x1.b62cf6d90fd13p-2,
        -0x1.b22b6ae7d566dp+1, -0x1.e54067cf1c326p+1, -0x1.63170bb53fe85p-1, 0x1.33035bd512ec7p-2, -0x1.431a884182815p-2, 0x1.e9e5fd1f7aef9p-4,
        -0x1.348bf03020a69p-8, 0x1.0040a6b93ccd1p+1, 0x1.d7151e75360d0p+0, -0x1.ea44e93e1c9b4p+0, -0x1.7e3a7daa4fca4p+0, 0x1.d3b2214fdbe06p-2,
        -0x1.2c69aae978293p-4, 0x1.5a79357603926p-1, -0x1.2b0538096cf76p-8, 0x1.4d328dc6d28cdp-7, 0x1.00d66f0cfe154p+0, 0x1.05392b9ab87d9p-1,
        -0x1.2283ee36a9e04p-1, -0x1.1d1e504d1f6d8p-1, 0x1.d11ea42ff5911p-1, 0x1.5643ed959a30ap-1, -0x1.f244a6223e187p+1, 0x1.1004cc179b274p-1,
        -0x1.21c948b3cdf84p-6, 0x1.4d0290d3f83a4p-2, 0x1.4ee6934770012p-1, -0x1.580010c6f7a0bp+0, -0x1.edf32957e81e6p-1, 0x1.96d00ea0acb35p-1,
        0x1.0cd3f04eff63fp-11, -0x1.40a1c25d07421p+2, 0x1.f911942713eb2p-5, 0x1.b10459d6e0f7dp-6, 0x1.3e22d5171e29bp-1, 0x1.10c2fb92b2f59p-1,
        -0x1.d02e09fe86834p+3, -0x1.0164cf8d716d3p+2, -0x1.0b9df97aaac11p+2, 0x1.209bf162ae4b0p+2, -0x1.8438d487d7247p-6, 0x1.1ce6904257e95p-4,
        0x1.e24ba3bd40043p-14, 0x1.545f8d2e514c2p+0, 0x1.0d5b1ad8c95a5p-1, -0x1.9f497b7414a4dp+3, -0x1.d3d851654d61bp+1, 0x1.03ebe1650a45dp+1,
        -0x1.899567dbb16c2p+0, -0x1.92ad4bfe05540p-5, 0x1.357661862cd55p-3, -0x1.daaa3f8b039f6p-11, 0x1.282fd75e2046cp+0, 0x1.eec3dab5c39bdp-2,
        -0x1.fde90795f676fp+0, -0x1.f5aecd07852f8p+1, -0x1.b17a3c06408bep-1, 0x1.105bdaf2297dap-1, -0x1.442dd5fc20777p-2, 0x1.b09ba93e524b2p-4,
        0x1.3cef387657e4ep-8, 0x1.d7f47735c182fp+0, 0x1.3bdaa857a27e4p-2, -0x1.06bfb15b573ebp+1, -0x1.9b59ccfaeff5cp+0, 0x1.2ce2160a2d807p-1,
        -0x1.31bb43b8668e5p-4, 0x1.814de13462de2p-1, 0x1.a10ea556b38d6p-10, -0x1.9d3b64b002e79p-7, 0x1.b7ae4a2ac67d2p-1, 0x1.6771865519371p+0,
        -0x1.7eb6ee3e369c7p-2, -0x1.9feec6f298387p-2, 0x1.cc12baeda737ep-1, 0x1.23d97db53784dp-1, -0x1.5b107faa044afp+2, 0x1.bbd519a268753p-2,
        0x1.20516eb290359p-6, 0x1.0b93b1f90bf00p-2, 0x1.a66475cb5e37cp-3, -0x1.00944ed6fda83p+0, -0x1.01a8ef77f27fep+0, 0x1.ed04196a34514p-1,
        0x1.5d52662954b81p-4, -0x1.0e221858bc59cp+2, 0x1.417cb22d39492p-4, 0x1.9b37bede21b3ep-7, 0x1.b65089854f5fcp-3, 0x1.3cd0e70dc0b2ep-1,
        -0x1.cb3a96d4c33b5p+2, -0x1.a81376d549731p+1, -0x1.32ce13f4a98abp+1, 0x1.541e603d57796p+1, -0x1.428403b038c27p-5, 0x1.cc2cff3c8ba19p-4,
        0x1.32d972d7cbc9ep-14, 0x1.6e63b688bda94p+0, 0x1.057c5ef62f9cap-1, -0x1.01dc209246bf0p+3, -0x1.8f4a66559f6ecp+1, 0x1.bad2999567dbbp+0,
        -0x1.6f746887a8d65p+0, -0x1.21bd61f5be5dap-3, 0x1.defbcbbdd9140p-3, -0x1.3382901d01083p-11, 0x1.3f4a2339c0ebfp+0, 0x1.01eeb47e216e1p-1,
        -0x1.18d1782d38477p+2, -0x1.ecf038e29f9cfp+1, -0x1.8e0af37909006p-1, 0x1.67d028a1dfb94p+0, 0x1.64fb549f94856p-3, -0x1.a4c0a9a8db560p-2,
        0x1.90e49cd5c1c69p-9, 0x1.8511cf355cd92p+0, 0x1.0e0242d05f288p-2, -0x1.ceb68cef672b9p+0, -0x1.7f9d1b2e59afap+0, 0x1.4b8af73f671e2p-2,
        -0x1.a071d60631727p+0, -0x1.deee957470eb2p+1, 0x1.b05bffdb17127p-1, -0x1.0fe063bea7815p-7, 0x1.9ff6e3f78bbd4p+0, 0x1.c0fa26a22b389p+0,
        -0x1.3f9d1b2e59afap-1, -0x1.1058793dd97f6p+0, 0x1.2ab9c304ccee6p+0, 0x1.2453c9abb01c9p+1, -0x1.26a4766c6de76p+0, -0x1.4c1538766912fp-2,
        0x1.a336d14d650dap-7, -0x1.16f1d8f5cffb5p-1, -0x1.626e648c9c861p-4, -0x1.a0f13cee9dd7fp-1, -0x1.0ce3806d78a96p-1, 0x1.908596ad560f0p-1,
        -0x1.ed6446fc68c6cp-9, -0x1.40b60f1b25f63p+2, 0x1.98121682f9442p-2, 0x1.deba019070479p-9, 0x1.6d92ea52ef912p-1, 0x1.66a6c1a048e04p-1,
        -0x1.e5195cc857f30p+2, -0x1.bf6f9fcb0c027p+1, -0x1.3fd9a95421c04p+1, 0x1.62bf8769ec2cep+1, -0x1.1abc13970b9fcp-5, 0x1.4f55b8c42c3f5p-4,
        0x1.0ac638a63d2abp-13, 0x1.63f290abb44e5p+0, 0x1.1be8f5217fac9p-1, -0x1.10c59103c8e26p+3, -0x1.8f966be7afa72p+1, 0x1.ae2e5de15ca6dp+0,
        -0x1.545729b280f13p+0, -0x1.1de1fdb679a43p-3, 0x1.877e513eb6f4fp-3, -0x1.0d7b1b5cdb55ep-10, 0x1.425f5275ee99ap+0, 0x1.57c173d336736p-2,
        -0x1.251a1986b9c30p+2, -0x1.058d21bc126a6p+2, -0x1.9b251c193b3a7p-1, 0x1.1a77c45cbbc2cp+0, 0x1.24cd67267fc69p-3, -0x1.c4fc2b5f295b4p-3,
        0x1.7055cf25a8c24p-8, 0x1.b196744b2b778p+0, 0x1.6ab9112e25ad4p-1, -0x1.f25b317efe0cep+0, -0x1.832da122fad6dp+0, 0x1.6c7e5067f7602p-2,
        -0x1.519ec7000431cp+0, -0x1.881dc93ea2d30p+1, 0x1.40009a59b2f9cp-1, -0x1.e876a17200229p-7, 0x1.6a1dfb9389b52p+0, 0x1.51515054ac29cp+0,
        -0x1.6cb7655c7b2b2p-1, -0x1.2243dccea28fep+0, 0x1.1096bb98c7e28p+0, 0x1.1bd872f33ca32p+1, -0x1.3f53d640e9d52p+0, -0x1.af39c446ec4dap-3,
        0x1.72733a0966303p-6, -0x1.759e54ea3d202p-2, 0x1.d5e70ce9f34e4p-4, -0x1.989144608220dp-1, -0x1.1bf4eca686e7ep-1, 0x1.8d9c8c9320d99p-1,
        -0x1.3281d4ce456a4p-8, -0x1.40eb78897e996p+2, 0x1.7a596271e51fbp-2, 0x1.37101529907acp-9, 0x1.5b4c09c3ce209p-1, 0x1.92958892e118bp-1,
        -0x1.2ddb18548a9bdp+4, -0x1.218051c9f72f7p+2, -0x1.c79be4cd74928p+1, 0x1.dfd6f112fd32cp+1, -0x1.553b3b147e115p-6, 0x1.caf5771001d5cp-4,
        0x1.9bc841d382193p-15, 0x1.6e2a4db163bacp+0, 0x1.fff597c731826p-2, -0x1.3db035bd512ecp+4, -0x1.c3d859c8c9321p+1, 0x1.94343b70ef566p+0,
        -0x1.2bbc0a06e9ff1p+0, -0x1.0401a774f97c3p-4, 0x1.0a5be84cf4bf2p-9, -0x1.7e46efe303435p-11, 0x1.663b03e20ccffp+0, 0x1.1a635f4ae9326p-1,
        0x1.2055bbf43774ep-1, -0x1.5ef5d35653c9bp+2, -0x1.5dd0ceba0cd6bp-1, 0x1.3bedf6e900094p-1, -0x1.2137c4926ba7fp-2, 0x1.6b317efe0ce0cp-2,
        0x1.997f178d3a65bp-8, 0x1.a3760bf5d7881p+0, 0x1.d72fd4d9e1884p-3, -0x1.8aa6223e18698p+1, -0x1.3a8324e30e57bp-2, 0x1.2102795703f2dp-2,
        -0x1.930068db8bac7p-1, 0x1.efbf5af4425cap-3, -0x1.5f74da9d6fe7fp-3, -0x1.3d3e9a199c335p-6, 0x1.736e503fb3743p+0, 0x1.971d4f9c1f85dp+0,
        0x1.9a6216758d4adp-3, -0x1.acc11508a5c0fp-1, 0x1.c294284090e9cp-1, 0x1.b3e2c55c96031p+0, -0x1.32434a01abd1bp+2, 0x1.4712d69c59678p-2,
        0x1.f01fad6f6466ep-6, 0x1.105a6322e5075p-4, -0x1.243c867f46c34p-8, -0x1.bd2556d19decep+0, -0x1.250ce4ead0c3dp+0, 0x1.63e2c20197afbp-1,
        0x1.12e924f227d03p+0, -0x1.0b4d983947497p+2, 0x1.9590b89f6e44dp-4, 0x1.bd8a4f23d49b8p-6, 0x1.50e08007f81c0p-1, 0x1.4ef474b182c47p-1,
        -0x1.26db76b3bb83dp+4, -0x1.1dc0d2c386d2fp+2, -0x1.381359791819dp+2, 0x1.3ffe43675ddd3p+2, -0x1.1354257128b73p-6, 0x1.7c49afa16dce6p-4,
        0x1.6a0916aac0764p-14, 0x1.8d3a4f8726d05p+0, 0x1.ba3988b7ca065p-1, -0x1.37652bd3c3611p+4, -0x1.76d8d36b4c7f3p+1, 0x1.eecbb7f9d6f11p+0,
        -0x1.014677b395c42p+1, -0x1.52af7a56884cfp-6, 0x1.1ab099905f5e3p-2, -0x1.58fd8bf631b9dp-10, 0x1.e8f61672324c8p+0, -0x1.51059697dc802p-6,
        0x1.034202d9cf13dp+0, -0x1.996c764adff82p+2, -0x1.b6d1b8c4d80bcp-1, 0x1.e4b51a28a0324p-1, -0x1.f1450191d0778p-3, 0x1.7114953860ef8p-5,
        0x1.7bd1f2fc6164fp-7, 0x1.afb506dd69d30p+0, 0x1.93b6a3959bde1p-1, -0x1.c04241c3efae8p+1, -0x1.91362327a25b6p-4, 0x1.508dbdc3448ddp-2,
        -0x1.a9eaa7a926d55p-1, 0x1.00f6273929ed4p-3, 0x1.893895f39cc55p-4, -0x1.1edd7b45c688cp-5, 0x1.294b8bef8ceb3p+0, 0x1.34914b167ec78p+0,
        0x1.67a82e87d2c7cp-1, -0x1.616f03c3d9df0p-1, 0x1.81012315aebdfp-1, 0x1.807d1bb4916cap+0, -0x1.0e5eaab042529p+2, 0x1.00cabdfed3b01p-3,
        0x1.dd8dca587e465p-5, 0x1.11931296db793p-2, 0x1.3647b3f3b7f32p-2, -0x1.073de1e2de871p+1, -0x1.955e5aff2a173p+0, 0x1.96e353210f444p-1,
        0x1.1caf35e310dbfp+1, -0x1.0823076c050bep+2, 0x1.821957bfda760p-3, 0x1.2219a7664be77p-16, 0x1.55b2555241ec3p-2, 0x1.110063d30e2f7p-1,
        -0x1.241e83e425aeep+4, -0x1.47dcf4623d0c0p+2, -0x1.781c193b3a68bp+2, 0x1.7e22d5171e29bp+2, -0x1.2518b3801fa00p-6, 0x1.b3c990d829f82p-4,
        0x1.f42cb4aa46591p-12, 0x1.9cc67168f8e7ep+0, 0x1.08035afe53579p-1, -0x1.3d17acc4ef88cp+4, -0x1.df87c6327ed85p+1, 0x1.5d69878316a05p+1,
        -0x1.3d18b93469942p+1, -0x1.ca592a12ce0dfp-6, -0x1.b0b3410a8c4b0p-5, -0x1.ea16ce67706b6p-9, 0x1.60d4bad7d7c2dp+0, 0x1.2e49392ef5b6dp-1,
        0x1.58c4ac6cdaf4bp+0, -0x1.9f2856605ee57p+2, -0x1.1526b723ee1bdp+0, 0x1.20225742dcf46p+0, -0x1.c87cdbf3b13d2p-3, 0x1.9719a0baf60abp-2,
        0x1.4d92e5a0584fap-6, 0x1.e2795703f2d3cp+0, 0x1.1cb1c51220f27p-10, -0x1.ff8769ec2ce46p+1, -0x1.dbcc9498a8d8dp-2, 0x1.ecef7746b36dbp-6,
        -0x1.31a0dfdef8488p+0, 0x1.c70fbeb9e492cp-2, -0x1.098a9af9152a3p-2, -0x1.b898bda69428fp-5, 0x1.875dedf1e0829p+0, 0x1.bc23e9ea14057p+0,
        0x1.ea6b8d16d457ep-2, -0x1.ca5834747bd2ep-1, 0x1.b812e33193200p-1, 0x1.2d4f7a919695ep+1, -0x1.38aa5c5f7c676p+2, 0x1.c67c64d56cae8p-2,
        0x1.44dc4590ade2ap-4, -0x1.4d98267cec64cp-4, 0x1.109de7b2006dcp-6, -0x1.c5cad14a0a0f5p+0, -0x1.c8801f75104d5p+0, 0x1.76e9eaeac5056p-1,
        0x1.87a2be0589accp+0, -0x1.6507e175d13d7p+1, -0x1.742a23bff8a8fp-3, 0x1.c08327e8266f8p-6, 0x1.0c4f63eb61e35p-2, 0x1.3eda33bd9cae2p-1,
    },
    {
        -0x1.7cb588e368f08p+1, -0x1.abc05d52c16dfp+0, -0x1.4bb9884c6a3bep+2, 0x1.5826edaa92e62p+2, -0x1.dbcfca0242249p-6, 0x1.fd47bedb72820p-3,
        0x1.51753ada0e866p-14, 0x1.e3a365cb35f3dp+0, 0x1.09a2d07a00772p-1, -0x1.51b7281fd9ba2p+1, -0x1.a6e158750c1b9p+0, -0x1.3add4845132f8p+0,
        0x1.c6bf65dbfceb8p+0, -0x1.05039a9440695p-4, 0x1.81d381f2b3e72p-2, -0x1.538117a8cf52dp-11, 0x1.5fa3875925354p+0, 0x1.bd5d0818d335ap-2,
        -0x1.397d7c2ca148cp+1, -0x1.8ab29e4d5d80ep+0, 0x1.da0bd7a49723ap-2, -0x1.26557de0d66f1p+0, -0x1.2bb63eebce19dp-4, -0x1.f00ed65c98875p-3,
        0x1.e0a7e4cfbcb01p-9, 0x1.92be2f7b17ce5p+1, 0x1.585a880bd29c2p-1, -0x1.b63d343df52e1p-1, -0x1.02d05bcd86303p-1, 0x1.bbd29563a9f38p-2,
        0x1.b3a01eeed8905p-2, -0x1.2b11e85fd04a3p-2, 0x1.dc534bd76ee74p-1, -0x1.8d5903fd3aa8dp-7, 0x1.cca501aca86a1p-2, 0x1.b1bbb47694b1dp-3,
        -0x1.192007dd44135p+0, -0x1.0652ec361ea00p-1, 0x1.8dfcd5a91460ep-1, -0x1.0f6555c52e72ep-3, 0x1.dbfee97f8afaap-2, 0x1.1bfc4a68d9de3p-3,
        0x1.8dc03cc684df2p-6, 0x1.330af5fd47beep+0, 0x1.9904527517da1p-1, -0x1.1ff61aa3f034bp+0, -0x1.23831d56521c3p-1, 0x1.7688ce703afb8p-1,
        0x1.e94c29a43e385p-6, -0x1.225abc0e38a7ep+2, 0x1.547bf11226733p-1, -0x1.e368fd17c0b54p-21, 0x1.01a21ea359360p+0, 0x1.fff7a9f028f26p-2,
        -0x1.5ad0cc35ce182p+1, -0x1.a2c493426783ap+0, -0x1.2606fef7c243ep+2, 0x1.33cc2938de6dep+2, -0x1.2ce2714eccc1cp-5, 0x1.e80fa66630b68p-3,
        0x1.0ff52f035b23cp-15, 0x1.e2b074a771c97p+0, 0x1.52ecab8f65633p-1, -0x1.4b8e432441febp+1, -0x1.8675ddd2ae8e2p+0, -0x1.5e84d91834aa3p-1,
        0x1.375104d551d69p+0, -0x1.489d4d584d740p-4, 0x1.374db742f7cc5p-2, -0x1.0555d8b939fefp-11, 0x1.857c5ef62f9cap+0, 0x1.6596c82e019b1p-3,
        -0x1.7e83fd5022574p+1, -0x1.f04dca8e2e2b9p+0, 0x1.95e28545cf980p-5, -0x1.cc6833c60029fp-1, -0x1.2527bf8c9d5ccp-4, -0x1.65fef7ed36fa9p-5,
        0x1.1c34d47309620p-8, 0x1.6cbc48f10a99bp+1, 0x1.c74f8d060d604p-1, -0x1.2c3ed2a3a662dp-2, -0x1.0f23033a4723bp-3, 0x1.1b704790b8499p-1,
        0x1.7dc30171f0076p-1, -0x1.15da272862f5ap-2, 0x1.65d883ba3443dp-1, -0x1.efd53a848b3f9p-7, 0x1.62a79504df62dp-1, 0x1.24dc7332fd835p-1,
        -0x1.61205bc01a36ep+0, -0x1.60186e8bced5cp-1, 0x1.71e5697bc49c8p-1, -0x1.3c0adda993e2ap-1, 0x1.f2b020c49ba5ep-4, 0x1.3adbe7f2c300ap-2,
        0x1.dbfb8922d3ea8p-6, 0x1.1fa1d323fee2dp+0, 0x1.5e149c6f36ef8p-1, -0x1.0addbdb5d8948p+0, -0x1.0a4d13af096d6p-1, 0x1.6be977fe3e5eep-1,
        0x1.ac4b75495838ap-2, -0x1.3d3300de4c511p+2, 0x1.102656abde3fcp-1, 0x1.987c5edc6a8adp-8, 0x1.0f1b9b66f9336p+0, 0x1.05f6082f796a5p-1,
        -0x1.57e55c0fcb4f2p+1, -0x1.9d799e518f3edp+0, -0x1.e7ee2c98e53ebp+1, 0x1.0130b178b3700p+2, -0x1.43dd2f4592dc4p-5, 0x1.bcc7b6e3567c1p-3,
        -0x1.eeeb980a465e7p-18, 0x1.e030d306a2b17p+0, 0x1.cc9abb01c92dep-1, -0x1.865b9628cbd12p+1, -0x1.c69af5ba2be06p+0, 0x1.a6555f021909ep-6,
        0x1.10f51ac9afe1ep-1, -0x1.82064cf627e4fp-4, 0x1.8a859bb5d38c0p-2, -0x1.6bfed0ddd7fcdp-14, 0x1.58d87724fa8b5p+0, -0x1.b9aec7ff07b28p-4,
        -0x1.3508e581cf788p+1, -0x1.a34afd5454153p+0, -0x1.9454294d0063dp-2, -0x1.f27b692cea43dp-2, -0x1.3c858c9c5b150p-3, -0x1.a2efef10c4736p-3,
        0x1.2e8a8a909acb0p-9, 0x1.a0f2c7325918ap+1, 0x1.07944241c3efbp+0, -0x1.5d456cf19ae27p-1, -0x1.7751697f1f9adp-2, 0x1.7fcc913daa858p-1,
        0x1.140ee06d93815p-1, -0x1.2950331e3a7dbp-2, 0x1.b3201dacb9311p-1, -0x1.c724ed1f52abap-7, 0x1.b3883d50c366fp-3, 0x1.5f1422ccb3a26p-1,
        -0x1.3a2f5989df117p+0, -0x1.3112f9d7c7d29p-1, 0x1.2a6cc525389ebp-1, -0x1.9ec5238b1f835p-2, -0x1.2ca1272c94b38p-2, 0x1.20e438fa1c913p-3,
        0x1.6495157b67547p-5, 0x1.67f498c3b0c46p+0, 0x1.fb65e60de6729p-2, -0x1.149f1f14983d8p+0, -0x1.0fc61e5ce2592p-1, 0x1.65609c220a160p-1,
        0x1.c13bd4c264940p-3, -0x1.4076102795704p+2, 0x1.2ddd8581b4a08p-1, 0x1.6fc8fb310e3fep-7, 0x1.0d6c3fc43b2ddp+0, 0x1.5421b98e2ba75p-1,
        -0x1.7dd5d3dc8b86bp+1, -0x1.befb7e90ff972p+0, -0x1.241bd1ed9dfdbp+2, 0x1.31ac5c13fd0d0p+2, -0x1.06d95da9d44f5p-5, 0x1.9b4fccc6ed8fcp-3,
        -0x1.b972010e6803ep-18, 0x1.d47304039abf3p+0, 0x1.ccdacfc4ced19p-1, -0x1.6dd3b29a1b9fap+1, -0x1.9fe74afd54541p+0, 0x1.dc07fed20296bp+0,
        -0x1.593c579f23465p+0, -0x1.3038b7ac7f248p-4, 0x1.2d5ec303f62ecp-2, -0x1.9b4b64463f6e4p-13, 0x1.8098f605ab3abp+0, -0x1.46016c10ca52ap-2,
        -0x1.6dd6494d50ebbp+1, -0x1.0951a437824d5p+1, -0x1.34a1272c94b38p+0, 0x1.228405b39e27ap-1, -0x1.92db39771a12dp-2, -0x1.3213a375e6612p-5,
        0x1.3948a99aa1342p-8, 0x1.6a67f90d9d777p+1, 0x1.8dcf2495e17e3p+0, -0x1.5282ac174a9f6p-2, -0x1.0f3d77513cab0p-7, 0x1.b65ec22d3699fp-1,
        -0x1.ca9519d8185a7p-3, 0x1.2de92fd9e25f0p-1, 0x1.3ef78938f945dp-1, -0x1.6f6c7f2f3521dp-6, 0x1.7179009cddf1cp-1, 0x1.b7e7e8b205a13p-2,
        -0x1.529e4d5d80e49p+0, -0x1.6b965b20b8067p-1, 0x1.210d85fa80644p-1, 0x1.fabefdd730d3ep-1, -0x1.b0686e7e62dc7p+2, 0x1.fe432441fea81p-3,
        0x1.b2d76dba9897cp-5, 0x1.2a8fe260b2c84p+0, 0x1.18312a4477285p-1, -0x1.1df9591cd1c7ep+0, -0x1.26e98cf6f3e7cp-1, 0x1.4713a34af3436p-1,
        0x1.53d29563a9f38p-3, -0x1.2bf96e158750cp+2, 0x1.d15c63ae2541ep-2, 0x1.b5ca71fea0039p-6, 0x1.1159d55e6bc62p+0, 0x1.48b1ee2435697p-1,
        -0x1.78bf5d78811b2p+1, -0x1.c777186551937p+0, -0x1.dba09cc319c5ap+1, 0x1.f97a7008a697bp+1, -0x1.70a02625ae905p-5, 0x1.c99e5efb381a2p-3,
        -0x1.0f819c41352c5p-17, 0x1.d3416bdb1a6d7p+0, 0x1.ccce58be07373p-1, -0x1.dbd2630ec3116p+1, -0x1.d9aed56b00ffep+0, 0x1.238a548238540p+1,
        -0x1.038e9f6a93f29p+1, -0x1.fc33f85510d39p-4, 0x1.363919fd01480p-2, -0x1.c864ccf804a2cp-13, 0x1.95ffb480a5acdp+0, -0x1.1e1b0f4fff1bdp-2,
        -0x1.3842e9899bf59p+1, -0x1.238bb4d48882fp+1, -0x1.b3cbd556084a5p+0, 0x1.0350331e3a7dbp+1, -0x1.d3e1e48c06332p-4, -0x1.9bfbec7508c0ap-3,
        0x1.6ca299e22da0ep-8, 0x1.3664fdb09a672p+1, 0x1.6648626f60e0fp+0, -0x1.3ffd892d3acbbp-3, 0x1.051d51499eaf8p-1, 0x1.06df71eafee70p+0,
        -0x1.4228ed5f138bdp+1, -0x1.1b42917507e9ep+1, 0x1.d9bc77143393bp-1, -0x1.b9d7c7d29208bp-6, 0x1.71970b49e01dep+0, 0x1.7d7584109b58bp-1,
        -0x1.9467168f8e7dep+0, -0x1.1c57082491afcp+0, 0x1.e5b07f8f2c585p-2, 0x1.0a4080f98fa37p+2, -0x1.2636a400fba88p+2, -0x1.b091cdf33d79ep-3,
        0x1.1630dec51cd52p-4, 0x1.39ea75543ff33p-1, 0x1.d553ac4f7ec35p-3, -0x1.fdee99a62ed35p-1, -0x1.a5d8871532973p-2, 0x1.2439b95f31becp-1,
        -0x1.cb7a44f32cbb8p-9, -0x1.1040b34e7685ap+2, 0x1.7fe5d32e0fddcp-1, 0x1.0e3c63889087dp-7, 0x1.65d9f4d37c137p+0, 0x1.9ab02ad5969ffp-1,
        -0x1.27018611fd588p+1, -0x1.7bcd898b2e9cdp+0, -0x1.87f37b8d3f184p+0, 0x1.b512018a43bb4p+0, -0x1.d730b9056fab9p-4, 0x1.b8f28268fb6c2p-3,
        -0x1.c1d5cc08f5bffp-19, 0x1.02b8ae31d712ap+1, 0x1.2608942338137p-1, -0x1.90b37867f0aa2p+1, -0x1.f782c2bd7f51fp+0, 0x1.3633482be8bc1p-1,
        -0x1.d78cff5763942p-1, -0x1.8bdbae111fe2fp-3, 0x1.4c0bfe3b03e21p-2, 0x1.135ac5f440843p-5, 0x1.87aa044ae85bap+0, 0x1.23f53d2e5eb82p-2,
        -0x1.1c316a055757dp+0, -0x1.4e6b2f23033a4p+0, -0x1.4b596bac2084ep-2, 0x1.7fd6f97679032p+1, -0x1.f74ae52b9356bp-7, -0x1.99cb908caa9ddp-2,
        -0x1.8245e03407c47p-4, 0x1.1b04ddb5525ccp+1, 0x1.b9f7f8ca8198fp-1, -0x1.2caea747d805ep+0, 0x1.35412d1becf08p-4, -0x1.7acbade8dbf71p-3,
        -0x1.9202fb5d03105p+2, -0x1.8bf251c193b3ap+2, 0x1.2c4cdfaca361ap+0, 0x1.2f71723323430p-3, 0x1.5593f6c2699c8p+1, 0x1.3aabd789bf310p-1,
        -0x1.1ac5f394b7b29p+0, -0x1.afa2cb7182fa2p-1, 0x1.bbd2a9859fe79p-1, 0x1.24eb8950763a2p+3, -0x1.7539756c93a71p-1, -0x1.bd15dc0a5771dp-2,
        -0x1.7355a29ed0e61p-4, 0x1.25943d394672bp-2, 0x1.625a93ca4cbfdp-1, -0x1.1b1bcdbbe0158p+0, -0x1.ccd742719497dp-2, 0x1.b6eebdb85cd34p-2,
        0x1.3536933a0407dp+0, -0x1.412bae03b3e9ap+2, 0x1.65ccf0defacccp-1, 0x1.3ecfcedfcc83dp-5, 0x1.9a31e7d9988d3p+0, 0x1.40fb407d9e915p-1,
        -0x1.dacbaf965b20cp+1, -0x1.04e51d25aab47p+1, -0x1.90488c60cbf2bp+1, 0x1.a4bd66277c45dp+1, -0x1.76050f895fe5ap-5, 0x1.f12d9209825fcp-3,
        -0x1.f795650ef2ec0p-18, 0x1.d160a63305101p+0, 0x1.ccd1e6114170ep-1, -0x1.b25a14488c60dp+1, -0x1.b5e321a2e7f6fp+0, 0x1.a9495182a9931p+0,
        -0x1.638eb0318b934p+0, -0x1.9ea29d4e5a002p-4, 0x1.5747afc1fa0afp-3, -0x1.2be27934ded4cp-11, 0x1.b1b70691ea78bp+0, -0x1.418b13c4d8e28p-2,
        -0x1.680a7c5ac471bp+1, -0x1.56d5d80e496eep+1, -0x1.2ba12b5e529bbp+0, 0x1.8f9ce8d972cd8p+0, -0x1.cb97f122ed6adp-2, 0x1.bdedbc309d56cp-4,
        0x1.c81e923c58200p-7, 0x1.127c8d195896ap+1, 0x1.86964e8b7e4dep+0, 0x1.04d983947496bp-2, 0x1.c49dd63f3c55fp-1, 0x1.18057a9344150p-1,
        -0x1.4ec9afe1da7b1p+1, -0x1.0c752da98676ap+0, 0x1.ede488ab34cc9p-2, -0x1.e81f1dd278de4p-5, 0x1.d7acb4289118cp+0, 0x1.107e53c2f5b37p-1,
        -0x1.9cb75ea67e847p+0, -0x1.0e37ef5a964e9p+0, 0x1.e4b4e478bafccp-2, 0x1.455821294573ap+2, -0x1.63bcdfefbf402p+2, 0x1.48e44a6ce0a8fp-4,
        0x1.090c4dec1c1d7p-3, 0x1.8fc48bb5ab481p-1, 0x1.947636be022ebp-2, -0x1.192e946801712p+0, -0x1.1c313b0b6ec91p-1, 0x1.b049e5fd1f7afp-2,
        -0x1.b393374c3eea4p-10, -0x1.3e14ec204f2aep+2, 0x1.64486ad2dcb14p-2, 0x1.70f05817433d9p-5, 0x1.5e8576cce5f74p+0, 0x1.59cdd1af8a9cap-1,
        -0x1.12bcdbbe0157fp+2, -0x1.1d9b3d07c84b6p+1, -0x1.16fdfc19c1722p+2, 0x1.23f9f44d44567p+2, -0x1.33ff25e56cd6cp-5, 0x1.bc938c395ec66p-3,
        -0x1.d216d01818d2ap-18, 0x1.caa843808850ap+0, 0x1.cc9e485503679p-1, -0x1.010fe47991bc5p+2, -0x1.c2dc5d6388659p+0, 0x1.4ee0114d2f5dcp+1,
        -0x1.544edf6124074p+1, -0x1.503fc63e9338bp-4, 0x1.182e953ec105fp-2, -0x1.67e1548806631p-11, 0x1.d1fcb0c026cc2p+0, -0x1.15c7fc8373bd6p-2,
        -0x1.78a89fc6da448p+1, -0x1.acd794a6eb91bp+1, -0x1.a554434e3369cp+0, 0x1.7a8cdea033e79p+1, -0x1.b7d24eeccd1d5p-4, -0x1.8939eadd590c1p-3,
        0x1.10f4c4e374592p-6, 0x1.b91ff7164c72ap+0, 0x1.651c3ac929aa2p+0, 0x1.f56f071ed8326p-1, 0x1.be641b328b6d8p+0, 0x1.144d983947497p-1,
        -0x1.2791c8eabffcep+2, -0x1.17e4c51116a8cp+1, 0x1.035232d2bb235p+0, -0x1.277a07580e090p-4, 0x1.31ad5bee3d5fep+1, 0x1.57ae543bc1773p-1,
        -0x1.0aef8055fbb51p+1, -0x1.721cffeb074a7p+0, 0x1.5a9aa88d52638p-2, 0x1.ecfcefaa4766cp+2, -0x1.f2d6c2efd438dp+1, -0x1.3085a7744dafbp-1,
        0x1.4a96411f85008p-3, 0x1.9229d4e5a0027p-1, 0x1.51007b500276dp-2, -0x1.ee9da8f2d2f0dp-1, -0x1.0caada33bd9cbp-1, 0x1.adfb861dbbd2bp-2,
        -0x1.b12790f9c9157p-9, -0x1.40e7bc3c5bd0ep+2, 0x1.58c2a0f9e02b5p-1, 0x1.803b2e7f4458dp-6, 0x1.39ca07f66e86cp+0, 0x1.738cc64c800b5p-1,
        -0x1.f9b2dd377e1b9p+1, -0x1.18a98244e93e2p+1, -0x1.d0dfb0d51f81ap+2, 0x1.d5f8d2e514c23p+2, -0x1.2d851e626bb00p-6, 0x1.83da221fe5789p-3,
        -0x1.e0fc8e0a845d8p-19, 0x1.e6b3354c12275p+0, 0x1.2e33c452aac7cp-1, -0x1.989ec2ce46499p+2, -0x1.42055757d5a9fp+1, 0x1.eff8b9baa1512p+1,
        -0x1.e3568e820e62ap+1, -0x1.1d77aa5b88bcdp-5, 0x1.530dec51cd523p-2, 0x1.0e488d627ea55p-7, 0x1.9cdab191dde37p+0, 0x1.3fdd807937238p-2,
        -0x1.3dd476e539ab2p-1, -0x1.572d01c0ca601p+1, -0x1.00aac96cc5fc0p+1, 0x1.390614163779fp+1, -0x1.8c6d1e108c3f4p-3, -0x1.9751555d29a6cp-3,
        -0x1.fd22551484717p-7, 0x1.1af9873ffac1dp+1, 0x1.4d29131ec0b56p-1, -0x1.3dd27c3936827p+0, 0x1.2e7f90d9d7775p-1, 0x1.8f56506ead5ccp-2,
        -0x1.2c096feb4a665p+1, -0x1.74cd8f6a6baeap-3, 0x1.93f275d3c1b39p-1, -0x1.e10e225798c33p-7, 0x1.9635c5b4aa971p+0, 0x1.0204c05921038p+0,
        -0x1.c20fb224aada3p-2, -0x1.7af14c08164efp-2, 0x1.f652f2ec1b46bp-3, 0x1.cd0e8858ff759p+1, -0x1.2c586876e1debp+2, -0x1.611b12d5f08cfp-4,
        0x1.2284c4f63eb62p-3, 0x1.8573fb7a5f41bp+0, 0x1.988d0f479ba00p-2, -0x1.cb839cd8127b3p+0, -0x1.30ca3e7d13511p+0, 0x1.925416d889997p-2,
        0x1.f26b8305d95ddp+0, -0x1.dfc6327ed84d3p+0, -0x1.0dbade62cc530p-5, 0x1.e8c90c78df39ep-6, 0x1.58f0698a07556p-1, 0x1.76ec2c0da5043p-1,
        -0x1.1cad8e4324420p+3, -0x1.a3a05143bf727p+1, -0x1.ffe4f3343fa2bp+2, 0x1.00bef8ceb356ep+3, -0x1.bcd7f7a33a2c5p-7, 0x1.8eee957470eb2p-3,
        -0x1.69bb60a742bc9p-18, 0x1.cc64dc22ab25bp+0, 0x1.938705425f202p-1, -0x1.014afb3b75211p+3, -0x1.43a658c4bd33dp+1, 0x1.e31c5c5718eb9p+1,
        -0x1.cb94185058ddep+1, -0x1.22ec6e7db70ffp-5, 0x1.75d6825834748p-2, -0x1.cd84b2cba7855p-12, 0x1.b39873ffac1d3p+0, -0x1.ca4960825cf84p-8,
        -0x1.a8f605ab3aabdp-2, -0x1.c50e90bc7b45fp+1, -0x1.87198288051cap+0, 0x1.6a4d4cb9ecf64p+0, -0x1.771616c2ba245p-3, -0x1.3432af7fb4ec0p-2,
        0x1.8d22277234d0cp-7, 0x1.2ed84d338f798p+1, 0x1.fc536d655e28bp-1, -0x1.0ba35d67ba238p+1, 0x1.56c2d4fc46372p-3, -0x1.bf2e05ccc89b1p-3,
        -0x1.acc758ef855e8p-1, 0x1.c685b5e1f9afbp-6, 0x1.95223eef29182p-1, -0x1.1068b0988eacbp-4, 0x1.2789c5e6ff7e0p+0, 0x1.92a2bedc49419p-1,
        0x1.05e675eb3ea7ep-1, 0x1.eec31ece2160ap-3, 0x1.9be2a729a514fp-2, 0x1.257f62b6ae7d5p+1, -0x1.03ef8ceb356dap+2, 0x1.3148471694ecep-4,
        0x1.859f3915cb436p-3, 0x1.965bd944aa540p+0, 0x1.0aa1511dffc54p-1, -0x1.2add50a88effep+1, -0x1.a47a8d64d7f0fp+0, 0x1.e8564586f2cdfp-3,
        0x1.88c01e68a0d35p+1, -0x1.b31832fcac8e7p+0, -0x1.932419babc291p-2, 0x1.f0373520733d1p-6, 0x1.e2dab33f5d0d2p-2, 0x1.6b1adc2458a4ep-1,
        -0x1.301ed5ae1cde6p+1, -0x1.82366d7a56de3p+0, -0x1.447d5a9eb2075p+2, 0x1.6099a62ed3522p+2, -0x1.ddb8373e85a1cp-6, 0x1.b2ae9b895de23p-3,
        0x1.680a12c605d44p-14, 0x1.846cca2db61bbp+0, 0x1.085bca2b31dcfp-1, -0x1.4d7dae81882aep+1, -0x1.96d330941c821p+0, -0x1.233721d53cdddp+0,
        0x1.d3e60c38f3669p+0, -0x1.94a7b2361d9e5p-5, 0x1.4c2e415beae26p-2, -0x1.52ee8db272bdfp-11, 0x1.0241c3efae792p+0, 0x1.d3cf843731c57p-2,
        -0x1.168fb00bcbe62p+1, -0x1.99fd5885d3133p+0, 0x1.697d1427d5312p-1, -0x1.0f8b26394facep+0, -0x1.a5726019c624cp-5, -0x1.8ce8a3c2e8478p-3,
        0x1.c419dc0560226p-9, 0x1.521fc08fa7a85p+1, 0x1.3203cb669b3f9p-1, -0x1.7920479e2442dp-1, -0x1.7cf553d4936abp-2, 0x1.768b7797e711fp-1,
        0x1.432e671b980c0p-2, -0x1.1883558a76102p-2, 0x1.a68cf61d282efp-1, -0x1.59b4e7a8c6325p-7, 0x1.2c238f51413b3p-4, 0x1.498c84de20b22p-2,
        -0x1.047d4e09784ecp+0, -0x1.da4c257280502p-2, 0x1.17da4052d666bp+0, -0x1.2790a020c74adp-4, 0x1.14e9ba435d4cep-1, -0x1.2ed43e5b2f7bap-6,
        0x1.3e56e84421980p-6, 0x1.6065c04e3948fp-1, 0x1.7425ff6e09c8dp-1, -0x1.06747d805e5f3p+0, -0x1.7c2ae65d978adp-2, 0x1.eea84d91834aap-1,
        0x1.fe9df799a173ap-8, -0x1.208d2e514c22fp+2, 0x1.bf99150f5bbd9p-2, -0x1.4d5e94aa083bfp-20, 0x1.271465e892253p+0, 0x1.006c00da1a933p-1,
        -0x1.4f96e9bbf0dc7p+1, -0x1.9c8e25c810a57p+0, -0x1.1fa9a8049667bp+2, 0x1.39c6822ff0889p+2, -0x1.e0fe5255e3367p-6, 0x1.8b4619bfc4a69p-3,
        0x1.319c38ea0425bp-16, 0x1.85a2f8bdec5f4p+0, 0x1.5006b957a5028p-1, -0x1.3c9613d31b9b6p+1, -0x1.7ebdc26dce39bp+0, -0x1.1b7bb22805d88p-1,
        0x1.4e326e115592ep+0, -0x1.296cbdee629ebp-4, 0x1.2fe578953d138p-2, -0x1.2bbcf9187ae33p-12, 0x1.21f559b3d07c8p+0, 0x1.63c06408be14ap-3,
        -0x1.6bf86e3b46fdfp+1, -0x1.e9eb95e5aff2ap+0, 0x1.9ae3b114e061dp-3, -0x1.b757dc5fe7c72p-1, -0x1.b0069dd3e5f0bp-5, -0x1.3f7f8ca8198f2p-4,
        0x1.3a05121635aa1p-9, 0x1.40a465a57646bp+1, 0x1.ce0681fa40a36p-1, -0x1.71b3a1829c271p-3, -0x1.2ca6ccb2f68cep-5, 0x1.84494ba36c813p-1,
        0x1.84d9c35554c63p-1, -0x1.aca2e8cdb4536p-3, 0x1.4177bb22805d9p-1, -0x1.08fd3ae4e98a6p-7, 0x1.a786cf9279eaap-2, 0x1.349444c602ae3p-1,
        -0x1.4656366d7a56ep+0, -0x1.2a92a66051797p-1, 0x1.f13deda158aacp-1, -0x1.3de8e60807358p-1, 0x1.30df3de898db3p-3, 0x1.b1956e91ae12dp-3,
        0x1.f5d7729822f70p-7, 0x1.dc77b543434bbp-1, 0x1.70bc1d52205e4p-1, -0x1.d84a8056d274bp-1, -0x1.568280786063fp-2, 0x1.fe309f043ca5ap-1,
        0x1.98c0f01fb82c3p-2, -0x1.3ce4606748e47p+2, 0x1.bba1e08ff8302p-2, -0x1.6b568f7fa18d4p-17, 0x1.ea08b5b12754ep-1, 0x1.0b51662421478p-1,
        -0x1.52f4f0d844d01p+1, -0x1.9674d1633482cp+0, -0x1.de8d1958969a1p+1, 0x1.0560807357e67p+2, -0x1.0e6e67e79ad96p-5, 0x1.638fbca1059eap-3,
        -0x1.77b175d9faf67p-18, 0x1.a0d0247021d11p+0, 0x1.cb28481da6033p-1, -0x1.80954a7f8012ep+1, -0x1.b3f6b1a2a4db1p+0, 0x1.b238ccd027cb2p-4,
        0x1.29d0346059dcfp-1, -0x1.4d723bdca5071p-4, 0x1.6f0f02d242579p-2, -0x1.46e615b896e76p-14, 0x1.17192ea52ef91p+0, -0x1.ba24a4243716fp-4,
        -0x1.2b4185058dde8p+1, -0x1.95a34ca0c282cp+0, -0x1.2a3d12b005ecbp-2, -0x1.c9832fcac8e69p-2, -0x1.78a3827b9ad60p-4, -0x1.e2754d89f68e6p-3,
        0x1.eeb2585ff109fp-10, 0x1.86d080b673c4fp+1, 0x1.0b1b152f3c2dbp+0, -0x1.327b9edccf795p-1, -0x1.2382ae9b895dep-2, 0x1.c7ddd1010ef3cp-1,
        0x1.1da30984e3fffp-1, -0x1.01073eb8a2736p-2, 0x1.9b5455c2aa342p-1, -0x1.4512d9a1717f5p-7, 0x1.2ea2eb26fff41p-4, 0x1.6b5f76881c999p-1,
        -0x1.27c579f234656p+0, -0x1.daf668a789466p-2, 0x1.9bbeafd397c23p-1, -0x1.9edbbc53d8c53p-2, -0x1.20b5cbff47736p-2, 0x1.5c64d00e4ac67p-4,
        0x1.c26eba72d80edp-6, 0x1.55b6c3760bf5dp+0, 0x1.0b17481b21c47p-1, -0x1.02ba7b9170d63p+0, -0x1.86d6c7f851b5dp-2, 0x1.edd1de8485356p-1,
        0x1.b7305b119e8dfp-3, -0x1.405cd91eeaa6dp+2, 0x1.18538ef34d6a1p-1, 0x1.3b41ea171fd63p-15, 0x1.088eabffcdab2p+0, 0x1.5f8d858f2099dp-1,
        -0x1.57e529bae46d0p+1, -0x1.b1b17481b21c4p+0, -0x1.1633bd9cae211p+2, 0x1.2fbc6eb0b7c35p+2, -0x1.d7d57ef802b09p-6, 0x1.ca34ffbc0d61fp-3,
        -0x1.b017448e9779dp-18, 0x1.74d38cda6e760p+0, 0x1.ccd141a6937d2p-1, -0x1.57ab324851a87p+1, -0x1.9dec5f394b7b3p+0, 0x1.395171e29b6b3p+1,
        -0x1.a07b677f6b1a3p+0, -0x1.2ce64fd5ab42cp-4, 0x1.0e83283e0cab1p-2, -0x1.a4112d2921f01p-14, 0x1.0ba5f41aef6f9p+0, -0x1.da151f4bf5a1ep-3,
        -0x1.4b382e44b6e93p+1, -0x1.ffef7c243dccfp+0, -0x1.536848beb5b2dp+0, 0x1.8320e04a5812ep-1, -0x1.ac400e0d08fd0p-2, -0x1.5f0751d8e5b4dp-5,
        0x1.647bf7ea7f31bp-9, 0x1.35d627bf61aa4p+1, 0x1.482fe82517e78p+0, -0x1.1261a45fc6393p-2, 0x1.a50c29032e88bp-5, 0x1.46ce67d77fae3p+0,
        -0x1.d45e5bd5e9ac0p-3, 0x1.7a501aca86a17p-1, 0x1.1f0c23fab10bap-1, -0x1.e282ec83f745fp-7, 0x1.05684dc7332fep-1, 0x1.88b96a19794ddp-1,
        -0x1.44649906cca2ep+0, -0x1.7cfaf350c5147p-1, 0x1.d4b8066c2acb8p-1, 0x1.a359aec7ff07bp-1, -0x1.b3897a67a52acp+2, 0x1.9ef375ae02067p-4,
        0x1.532c52436ebfap-5, 0x1.59f0223c6aea6p-2, 0x1.4065300581494p-2, -0x1.ea08b90c25a83p-1, -0x1.643be3051d763p-2, 0x1.f125e71a55ecap-1,
        -0x1.c37a351cb9c18p-9, -0x1.2b630ec311623p+2, 0x1.6bada5c018896p-2, 0x1.990b906828c48p-8, 0x1.0d53cddd6e04cp+0, 0x1.82359a15c05bap-1,
        -0x1.8c029f16b11c7p+1, -0x1.dc06c00da1a93p+0, -0x1.003ccd0fe8ab5p+2, 0x1.19110a137f38cp+2, -0x1.f3f8957d80337p-6, 0x1.be84ad794a6ecp-3,
        -0x1.f0b11bac0405ap-18, 0x1.72c81d3aa36a0p+0, 0x1.ccd3fef03587ap-1, -0x1.8f8066c2acb86p+1, -0x1.aa1522a6f3f53p+0, 0x1.6f23033a4723bp+1,
        -0x1.23e09bb6aa4bap+1, -0x1.5a6477cec39d0p-4, 0x1.c82f86d648769p-3, -0x1.6095878a4f2e2p-13, 0x1.2d24180d3cff6p+0, -0x1.0ad7f950b955fp-2,
        -0x1.15404ea4a8c15p+1, -0x1.1619d2391d580p+1, -0x1.b4b35f3d7d391p+0, 0x1.f5fb2edfe75bcp+0, -0x1.bf7dfa00e27e1p-3, 0x1.35d5194c8239bp-6,
        0x1.21e48e2bf49cfp-8, 0x1.093508f648c72p+1, 0x1.4c3382e44b6e9p+0, -0x1.0d78374942693p-1, 0x1.d64da752bfc07p-3, 0x1.578ef34d6a162p+0,
        -0x1.046d71f36262dp+1, -0x1.0625b749adc90p+0, 0x1.f305b119e8df5p-2, -0x1.44d05415d6d6ep-6, 0x1.f6b4b3d153445p-1, 0x1.0a4020817fc76p+0,
        -0x1.236ba0620ab71p+0, -0x1.a320cc28621eep-1, 0x1.c4e65bea0ba1fp-1, 0x1.a55d56f32bdc2p+1, -0x1.7a9d8c6d612c7p+2, 0x1.cd25827088286p-4,
        0x1.6ed575bdc74b6p-5, 0x1.78a1f28395a14p-4, -0x1.753520c9234a0p-7, -0x1.037ea1c68ec53p+0, -0x1.8649fbcc9498bp-2, 0x1.e2514f7dec94fp-1,
        -0x1.d7c7159785b1fp-9, -0x1.395269595fedap+2, 0x1.2551b4fe79ee0p-2, 0x1.3de47c96d46d5p-6, 0x1.06d2674080f99p+0, 0x1.7bf7347f638d7p-1,
        -0x1.308f4b61fe21ep+1, -0x1.8a543f1c75819p+0, -0x1.51870da5daf08p+0, 0x1.b98622c450269p+0, -0x1.a09f97e05bf5dp-4, 0x1.72ea1d3fabe78p-3,
        -0x1.9916cc85ebf8dp-19, 0x1.994b7b28954a8p+0, 0x1.28c8eef1bac2ep-1, -0x1.99a450acc0bddp+1, -0x1.022c9081c2e34p+1, 0x1.fcae7ba8edca7p-1,
        -0x1.fe82a8bc4c4c1p-1, -0x1.ba45330ff7c4dp-3, 0x1.4605b8a6a51adp-2, 0x1.0235af8f4f3ddp-6, 0x1.2e1d10b1feeb3p+0, 0x1.22c40d0aaa7dfp-2,
        -0x1.1ba30121682f9p+0, -0x1.54ba6266fd652p+0, -0x1.4d40fb72d2857p-3, 0x1.7e22bbecaab8ap+1, -0x1.68395a13c7b30p-6, -0x1.c2ad7441f13c1p-2,
        -0x1.bd139c3f10612p-5, 0x1.b37a7008a697bp+0, 0x1.a86f5bd86deacp-1, -0x1.e279d9e0b1862p-1, 0x1.7a65ac8229907p-5, 0x1.fe951bdb7dbfap-6,
        -0x1.96998d045fe11p+2, -0x1.8c5653c9abb02p+2, 0x1.2d06dd69d3027p+0, 0x1.a1fa25cb6ba3cp-4, 0x1.1717e77d523b3p+1, 0x1.6a4ac87b2e748p-1,
        -0x1.098f4f93bc0a0p+0, -0x1.2468448cf7caap-1, 0x1.486c11a11233ep+0, 0x1.19db65ecc3e32p+3, -0x1.bf95def9f5facp-1, -0x1.383756ae627e8p-1,
        -0x1.eb3e1188938cep-5, 0x1.3a05c2b7a014ep-3, 0x1.2b27c1e5e8fd8p-1, -0x1.0090b417ca212p+0, -0x1.4f00b963637cap-2, 0x1.752e1ef73c0c2p-1,
        0x1.9711947cfa26ap-1, -0x1.41ea63b688bdbp+2, 0x1.cc260cda03163p-2, 0x1.8790a2cff9272p-6, 0x1.9186ec17ebaf1p+0, 0x1.217aeddce7cd0p-1,
        -0x1.cac7c0f451761p+1, -0x1.11fbd6a593a2ep+1, -0x1.54c6759ab6d01p+2, 0x1.703764f11b60bp+2, -0x1.b43cbdcb7d168p-6, 0x1.adee4fd453a9dp-3,
        -0x1.cdad3c8938d91p-18, 0x1.5cbb0a2ca9ac3p+0, 0x1.ccd2ebcabed59p-1, -0x1.ca30a0b1bbcf5p+1, -0x1.cdee78183f91ep+0, 0x1.b9681ecd4aa11p+1,
        -0x1.76ef566490a35p+1, -0x1.ec4cf5263243dp-5, 0x1.20ed875777b62p-2, -0x1.45421d6999e2fp-11, 0x1.4fe1869835159p+0, -0x1.34a078b0ebc5bp-2,
        -0x1.06e3476295209p+1, -0x1.35de69ad42c3dp+1, -0x1.cbc69728a6117p+0, 0x1.d5c2d2780778ap+0, -0x1.6176ddaceee0fp-2, -0x1.aadbc664d3bf3p-4,
        0x1.ef50047a382a7p-7, 0x1.c055757d5a9ebp+0, 0x1.7de050374ff86p+0, -0x1.0a8324e30e57bp-2, 0x1.31526d8b1dd5dp-1, 0x1.0f440af1cb89dp+0,
        -0x1.36cdaf4adbc66p+0, 0x1.48ee9dd7ecbb8p-1, 0x1.60c7417291171p-1, -0x1.0c0e639b04fe9p-4, 0x1.7537d1fe64f55p+0, 0x1.1078ad90c7630p-1,
        -0x1.4441fea8112bap+0, -0x1.b36a9aa88d526p-1, 0x1.bc73944c52befp-1, 0x1.e643dccea28fep+0, -0x1.15c4827b6fe2ep+3, -0x1.70587ff3d6261p-3,
        0x1.2ea033e78e193p-3, 0x1.f1ab9bfa9ce9bp-3, 0x1.b12387c484ffbp-2, -0x1.05754b05b7cfep+0, -0x1.069b7896ea92bp-1, 0x1.cd1e7bec09a8fp-1,
        0x1.88b5675579af2p+0, -0x1.d62328f9f44d4p+1, 0x1.d744b2b777d0fp-3, 0x1.5195df4fdc365p-8, 0x1.7dfe7261466bfp-1, 0x1.156a1cd44c1d1p-1,
        -0x1.06178705425f2p+2, -0x1.23186db50f40ep+1, -0x1.075ec80c73abdp+2, 0x1.20f1843c3a42fp+2, -0x1.00870e7c9a855p-5, 0x1.2e36fa68108a9p-3,
        -0x1.65a1cecc40800p-18, 0x1.696de33269df9p+0, 0x1.c75894ec8baefp-1, -0x1.d884d76ab5808p+1, -0x1.a787f023e9ea1p+0, 0x1.944c1ebc83a97p+1,
        -0x1.7b0e0a84be404p+1, -0x1.40e321cddb14cp-4, 0x1.36cc66757fdeep-2, -0x1.bcb89aa030b5dp-12, 0x1.7c36113404ea5p+0, -0x1.59ff781ac3d0ap-3,
        -0x1.59397dd00f777p+1, -0x1.bc96c3fc43b2ep+1, -0x1.b5116a8b8f14ep+0, 0x1.91c4f3ba775fbp+1, -0x1.54ed7d467cbc1p-4, -0x1.48e72f4ea2248p-3,
        0x1.4fe39815600e9p-7, 0x1.21dd3bafd9770p+0, 0x1.17e3b03e20cd0p+0, 0x1.68f37e117dd6cp-1, 0x1.c51633482be8cp+0, 0x1.bb629f31890f0p-1,
        -0x1.1c817fc7607c4p+2, -0x1.20c8ffb8b2639p+1, 0x1.8dbfc8018bf14p-1, -0x1.84729b5302308p-5, 0x1.1b301eabbcb1dp+1, 0x1.1c0c4156e264ep+0,
        -0x1.c57b30f8c64fep+0, -0x1.5bb7952d234ecp+0, 0x1.8559c7f27278cp-1, 0x1.cc4302b40f66ap+2, -0x1.16ef77f27fe4cp+2, -0x1.59a02e0851076p-2,
        0x1.d1a79280a0a45p-4, 0x1.79c4e7fbfd3c0p-3, -0x1.3cb830f834487p-10, -0x1.ecbb143da4a64p-1, -0x1.1a8bb0a2ca9acp-1, 0x1.ecbb8d09685e9p-1,
        -0x1.7564792ef3911p-8, -0x1.41043e5321e60p+2, 0x1.1ff1f2f703014p-2, 0x1.58176e30b5299p-6, 0x1.c60e156c78cf2p-2, 0x1.71499eaf830ffp-1,
        -0x1.486b59146e4c1p+2, -0x1.47840181e03f7p+1, -0x1.0222d72ffd1ddp+3, 0x1.0ce6f2e8c0486p+3, -0x1.db5cdd7b9baccp-7, 0x1.321294573a798p-3,
        -0x1.85111dc11d9aap-19, 0x1.6d716d2aa5c5fp+0, 0x1.0110f875c8034p-1, -0x1.8c58a32f44913p+2, -0x1.217824d4cb9edp+1, 0x1.43ca03c4b09eap+2,
        -0x1.3917d2849cb25p+2, -0x1.bafa117e8291fp-6, 0x1.5a3dad09b8e66p-2, 0x1.6d91b39c24387p-6, 0x1.7d9e518f3ecccp+0, 0x1.169e3ff187974p-1,
        -0x1.5923df0259769p-1, -0x1.ad992c8c50050p+1, -0x1.1a89c1b54195dp+1, 0x1.a6697aeddce7dp+1, -0x1.70de8f6cefed6p-3, -0x1.062b3537f0315p-2,
        -0x1.fd464c6a91c44p-5, 0x1.2e424a276b7edp+0, 0x1.cb1df0abcf264p-3, -0x1.a998bf7f06706p-1, 0x1.534cd31769a91p+0, 0x1.1098d11cbda5fp-1,
        -0x1.74cac4b4d056cp+1, -0x1.5772db3ed57ddp-4, 0x1.852a264437677p-1, 0x1.3d6b98aa5b5ddp-4, 0x1.10893b7d84902p+1, 0x1.540a9de8b3b32p+0,
        -0x1.7db5bdbc8e912p-1, -0x1.b36f37c63feadp-1, 0x1.cde6439657c5cp-1, 0x1.b69aa1d755bcdp+1, -0x1.26dfd694ccab4p+2, -0x1.5d6a30f642112p-3,
        0x1.889006f3ba218p-5, 0x1.e21d6ea5d008cp-3, 0x1.1657d9dba908ap-2, -0x1.72c8a372606fbp+0, -0x1.f2a312bf1f652p-1, 0x1.c2a4b2d24fc39p-1,
        0x1.b48c0ce91c8ebp+0, -0x1.35cc532a497fap+1, -0x1.610a31065d3c4p-7, 0x1.b902a04356ecdp-6, 0x1.7be0ec3e821bdp-3, 0x1.6b63e806e4f69p-1,
        -0x1.1584449dbec25p+3, -0x1.ab67dbb16c1e3p+1, -0x1.eaa3f4666ec9ep+2, 0x1.faa48301a79ffp+2, -0x1.c9c2d72a9eba1p-7, 0x1.575ae02066a7dp-3,
        -0x1.865544188ed5bp-18, 0x1.72c050bd87b57p+0, 0x1.a2c25f8b80d22p-1, -0x1.f6944241c3efbp+2, -0x1.4d955714b9cb7p+1, 0x1.0ed6777079e5ap+2,
        -0x1.e31fbc5de9c02p+1, -0x1.220e527e27226p-5, 0x1.be27d383a0331p-3, 0x1.03fd24ab487f3p-14, 0x1.4b9496249a134p+0, 0x1.cf202e73b0d1cp-4,
        -0x1.196a924511821p-3, -0x1.c9055b8993922p+1, -0x1.96b97fe8ee6b8p+0, 0x1.89ef30a4e379bp+0, -0x1.89f58f63b5b20p-3, -0x1.25dabacc1948ap-6,
        0x1.ba3af9d111d5fp-9, 0x1.01192ea52ef91p+1, 0x1.355559cea86f2p-1, -0x1.1b09635610addp+1, 0x1.e7b65d1ebf07fp-4, 0x1.126edaa92e621p-4,
        -0x1.cb63a19008206p-1, 0x1.b4d991006de41p-3, 0x1.c9e7b80a9de8bp-2, -0x1.01e57d9dba909p-5, 0x1.f3b29d769dec1p-1, 0x1.2aa22b3892ee8p+0,
        0x1.2fc2b94d94079p-1, 0x1.fc700daf152bep-3, 0x1.d9118208835c4p-1, 0x1.30ff2a172abefp+1, -0x1.27287c200c0f0p+2, 0x1.49850c43db212p-3,
        0x1.1bc4d22c881e4p-3, 0x1.87425a17a38abp-1, 0x1.3afc5550946d1p-2, -0x1.0c982cb20fb22p+1, -0x1.8fcbe61cffeb0p+0, 0x1.853cd720e3a55p-1,
        0x1.c8ac4b4d056c5p+0, -0x1.7c7a17f4128bfp+0, -0x1.9c410d1089bb0p-2, 0x1.e5cc37a68a6ddp-6, -0x1.650e41e2229f6p-4, 0x1.74b6192c20f04p-1,
    },
    {
        -0x1.de9e1b089a027p+0, -0x1.ea47baa9b499dp-1, -0x1.bf9b951c5c572p+2, 0x1.d398e53eb399fp+2, -0x1.09726f8924d75p-5, 0x1.88b2e316bb2d7p-2,
        0x1.6e9485202170ep-15, 0x1.209c66d373b00p+1, 0x1.0154a14204875p-1, -0x1.bf02e6644d877p+0, -0x1.004934267839dp+0, -0x1.c21f9f01b866ep+0,
        0x1.3f185cee17a03p+1, -0x1.fc236c6bb90bap-5, 0x1.c6dd7df4f8650p-2, -0x1.8c5085d46ad0ep-12, 0x1.69600f345069ap+0, 0x1.f4bf104ba79e4p-2,
        -0x1.8954fbdad7519p+0, -0x1.10eba78367283p-1, 0x1.2077ee4e26d48p+0, -0x1.39e7296f6512bp+1, -0x1.123881a6b3b37p-4, -0x1.e8deb0fadf2edp-6,
        0x1.301cdbe170508p-9, 0x1.5f4a38327674dp+2, 0x1.14ad6bde756bcp-1, -0x1.11dd1a21ea359p+0, -0x1.29bb63eebce1ap-1, 0x1.b8fbbca4609d0p-1,
        0x1.4d2513b5bf6a1p+0, -0x1.a2c3801cf0d19p-2, 0x1.44f97edc7ef17p+0, -0x1.27808020aa4d2p-7, -0x1.244c165907d91p+1, 0x1.810ff2bc4a9e9p-2,
        -0x1.0f75536933a04p+0, -0x1.c419850c43db2p-3, 0x1.45c5103fe9242p-1, -0x1.26c541be10716p-1, 0x1.b5c7332fd834ep-2, 0x1.59dac22de2666p-4,
        0x1.55366846e6437p-6, 0x1.90014f8b588e3p+1, 0x1.940cec778cff5p-1, -0x1.13c664d3bf2f5p+0, -0x1.327cbf6e3f78cp-2, 0x1.a22c2374794eap-1,
        0x1.c36021a8c7340p-3, -0x1.fdfab10ba6267p+1, 0x1.1faabcd78c437p+0, 0x1.ae49ffd35f631p-7, 0x1.c0202d9cf13cfp+0, 0x1.fff6e7528a109p-2,
        -0x1.c0a3c64345cffp+0, -0x1.cf8fa1c91303fp-1, -0x1.59e6d9be4cd75p+3, 0x1.635d78811b1d9p+3, -0x1.56c49d53627dap-6, 0x1.56d8ab2760972p-2,
        -0x1.1aef8a273122bp-17, 0x1.29d55e6bc621bp+1, 0x1.ccd35a858793ep-1, -0x1.e378feef5ec81p+0, -0x1.11566cf41f213p+0, 0x1.7de9f2778140ep+0,
        -0x1.9638b5533383cp-1, -0x1.8d9dd817ae9d6p-5, 0x1.11c02cab59b58p-1, 0x1.80a2191d71fbap-14, 0x1.65c8c9320d994p+0, -0x1.744c7b02d59d5p-2,
        -0x1.78944ed6fda83p+0, -0x1.197f122ed6ad2p-1, -0x1.b9632716c53e6p-2, -0x1.c1e892253111fp-1, -0x1.791897fc608e3p-4, -0x1.31541b0a4781ap-3,
        -0x1.56178af55fbdbp-15, 0x1.5c59d55e6bc62p+2, 0x1.c1cb6848beb5bp+0, -0x1.0fd9018e75793p+0, -0x1.15f9e60a8b744p-1, 0x1.6988094e5d5b2p+0,
        0x1.b133b7bd710f3p-1, -0x1.30808e2fd90bap-2, 0x1.5b77f27fe4bcbp+0, -0x1.5e71580f94254p-8, -0x1.38def416bdb1ap+1, -0x1.137f8eab7ef45p-5,
        -0x1.123a29c779a6bp+0, -0x1.cf83459a3e044p-3, 0x1.74ae7f03ec1ddp-2, -0x1.38cb153ca8270p-1, -0x1.fcdc011d3671bp-3, -0x1.22b1b8ca366f8p-4,
        0x1.83f197069748ep-5, 0x1.b90dc768dfbd7p+1, 0x1.b28222848f466p-1, -0x1.14e6afcce1c58p+0, -0x1.405590554d397p-2, 0x1.aff2833fbb00fp-1,
        0x1.8dbc9bfd21287p-2, -0x1.404c61d8622c4p+2, 0x1.23126e978d4fep+0, 0x1.ebcb6aa20a567p-7, 0x1.95ecf63800219p+0, 0x1.2aa128da13dd3p-1,
        -0x1.c6311e85fd04ap+0, -0x1.dd92b4a30a5bap-1, -0x1.2429cdc443915p+3, 0x1.2d3986338b47cp+3, -0x1.91184b7b53887p-6, 0x1.652bb8eb6e788p-2,
        -0x1.972629cb6a2dap-19, 0x1.2541d084e831bp+1, 0x1.481ba7fc32ebep-1, -0x1.d96e7a311e860p+0, -0x1.09ea897635e74p+0, 0x1.6e7735c182ecbp+1,
        -0x1.215193708aac9p+1, -0x1.9ce5bee126cbfp-5, 0x1.d55f8c5791b75p-2, 0x1.4a870ccf1b5bap-7, 0x1.80ab81f969e3dp+0, 0x1.27de5332012f0p-4,
        -0x1.9feaf6837f7bep+0, -0x1.738fbca1059eap-1, -0x1.7e376922d948ep+0, 0x1.21b5fa22706d5p-1, -0x1.a9f3e1e48c063p-3, -0x1.7d06507c19561p-5,
        -0x1.2f3f2d676c4adp-5, 0x1.36f2389720429p+2, 0x1.57c01a36e2eb2p+0, -0x1.bd0cf5b1c8649p-1, -0x1.35d15f02c4d66p-2, 0x1.a15629d8409e5p+0,
        -0x1.7ad3c0dcd481dp-5, 0x1.586b48f943227p-4, 0x1.178c111ada76ep+0, 0x1.0a7f01e8b865bp-4, -0x1.672b66b6177eap+0, 0x1.a92da62b7853dp-3,
        -0x1.2b547e06961c3p+0, -0x1.7c16a98fb0e29p-2, 0x1.6045996744b2bp-2, -0x1.abd9a29e25199p-4, -0x1.a7059641f6449p+1, 0x1.e5bcd86303049p-4,
        0x1.e807e6a941d84p-7, 0x1.5240a6b93ccd1p+1, 0x1.a16059062b933p-1, -0x1.0ef2b66b6177fp+0, -0x1.10283d35eb745p-2, 0x1.65997155adb18p-1,
        0x1.8ed9e7e85c1f6p-4, -0x1.e768cef672b88p+0, 0x1.caec2557a85d8p-1, 0x1.0974be17fe238p-4, 0x1.045ae5ffa3b9bp+1, 0x1.2c90d24abb0f3p-1,
        -0x1.e61b8ed1bf7adp+0, -0x1.0824f6598e10dp+0, -0x1.373bd9cae2110p+3, 0x1.405104d551d69p+3, -0x1.5c34336359c19p-6, 0x1.6d8eb53a09105p-2,
        -0x1.6b47e3911c517p-19, 0x1.12e6106ab14ecp+1, 0x1.324c86c14fc11p-1, -0x1.1168ad6883772p+1, -0x1.34da4ce8101f3p+0, 0x1.e68ccdd93c46ep+1,
        -0x1.a09efd86a8fc1p+1, -0x1.71fda90daae37p-5, 0x1.99b709ece8cc0p-2, 0x1.6090ceefbcbbep-6, 0x1.7b40c4156e265p+0, 0x1.27ea9534b00afp-3,
        -0x1.5af7c243dcceap+0, -0x1.58e6ef8dc1f50p-1, -0x1.06bc408d8ec96p+1, 0x1.4c59641f64495p+0, -0x1.96e9284d26238p-3, 0x1.02ed9b23876eap-4,
        -0x1.1639f0bc961dep-4, 0x1.1ee2cdc011d36p+2, 0x1.52939eadd590cp+0, -0x1.d0113fc3646e4p-1, -0x1.7fc0ed9b796dbp-3, 0x1.8f3e468cac4b5p+0,
        -0x1.0d71e5f6697e5p-2, 0x1.ea97ce6858590p-5, 0x1.e004f45b870f5p-1, 0x1.8c8c4d55c9354p-4, -0x1.4bd25247cb70bp-1, 0x1.e3ee949db1565p-3,
        -0x1.2ba3ec02f2f98p+0, -0x1.9654e38723755p-2, 0x1.d03353ea62dfdp-3, -0x1.9d4f8147933c9p-3, -0x1.e25e99e94ab1dp+1, 0x1.8d9373e5aaea2p-4,
        0x1.ef57a6b00291bp-5, 0x1.5c91d14e3bcd3p+1, 0x1.9801ad7f29abdp-1, -0x1.15f7d73c92578p+0, -0x1.6866b540bf0cfp-2, 0x1.81ec446158e07p-1,
        0x1.338f86f120693p-2, -0x1.cfd25247cb70bp+0, 0x1.96d2963a69886p-1, 0x1.b19e98b1e81a0p-5, 0x1.55d095af294ddp+0, 0x1.46f6512a94ff0p-1,
        -0x1.be44fa05143bfp+0, -0x1.e0db3e7f978fdp-1, -0x1.1cfcefaa4766cp+3, 0x1.24755bccaf70ap+3, -0x1.7e5ecae698a5dp-6, 0x1.3ccdaa425e496p-2,
        -0x1.13610b1eee832p-19, 0x1.29083dbc23316p+1, 0x1.184fe36d22425p-1, -0x1.4fe5a78f25a25p+1, -0x1.8446a5d6bebe1p+0, 0x1.4365e02ea960bp+2,
        -0x1.265942917507fp+2, -0x1.5c0e537fd9d4fp-5, 0x1.ed97f62b6ae7dp-2, 0x1.2bc9c7dfa81bcp-6, 0x1.378cb8e086bdfp+0, 0x1.188e5ed2f42e4p-2,
        -0x1.0a658c4bd33d3p+0, -0x1.3879d17d35b5cp-1, -0x1.98529bae46cfdp+1, 0x1.9bb8b26394fadp+1, -0x1.507bf11226733p-2, -0x1.960384efbe696p-3,
        -0x1.b7aaac1094a2cp-5, 0x1.fe014727dcbdep+1, 0x1.2887229e90796p+0, -0x1.e84e9086cb60cp-1, -0x1.c3ec537ad1577p-8, 0x1.c9ce7cd035372p+0,
        -0x1.546f9335d249ep+1, 0x1.4b728f6994ef1p-1, 0x1.556323bbc6eb1p+0, 0x1.c4fbad3501ea6p-5, 0x1.9c26aa8eb4635p-1, 0x1.f8da7886fa5aap-2,
        -0x1.29ee34fc610f1p+0, -0x1.04e24504160f3p-1, 0x1.f1b2448b4a4b8p-4, 0x1.b6c8a372606fbp+1, -0x1.27c8c2e770bd0p+3, -0x1.030bd372d93b7p-1,
        0x1.21512b6bbe950p-3, 0x1.d452d666a9824p+0, 0x1.1be24febd09e1p-1, -0x1.1e390c9107faap+0, -0x1.7b8bb32709594p-2, 0x1.60856e696a26ep-1,
        -0x1.a295d2cbd089bp-10, -0x1.a3ca5bd944aa5p+1, 0x1.117774aba3876p+0, 0x1.ed49fa9feec85p-6, 0x1.7ad14a0a0f4d8p+0, 0x1.7f2b3461309c8p-1,
        -0x1.cfcba30121683p+0, -0x1.00adab9f559b4p+0, -0x1.2636bf444e0dbp+3, 0x1.2f09f623076c0p+3, -0x1.6c867b84b0a95p-6, 0x1.4b8392c717812p-2,
        -0x1.61640ea80a169p-19, 0x1.159dd3bafd977p+1, 0x1.30ca95bae7c80p-1, -0x1.5f82d38476f2ap+1, -0x1.9790ea9e6eeb7p+0, 0x1.0e6937d1fe64fp+2,
        -0x1.f7075b3e1437cp+1, -0x1.3cba1ff6eb595p-5, 0x1.97cd466f5019fp-2, 0x1.38494cfb056f5p-5, 0x1.63e9a6f826edbp+0, 0x1.89b37ff4ace5ap-3,
        -0x1.e968b5cbff477p-1, -0x1.47c58ab92c062p-1, -0x1.0f1782d38476fp+1, 0x1.259b34a44c7b0p+1, -0x1.c8017e85411d0p-3, 0x1.f7edd2abdeeb9p-5,
        -0x1.f516624214778p-4, 0x1.bcecbfb15b574p+1, 0x1.1fe425aee6320p+0, -0x1.d0255e5e5a287p-1, 0x1.27aeddce7cd03p-3, 0x1.93065229987fcp-1,
        -0x1.a18aeb80ecfa7p+0, 0x1.3ada696d81e3ap-3, 0x1.abad121c62365p-1, 0x1.7ad1c2d5d305dp-3, 0x1.a68eb463497b7p+0, 0x1.ca17aa40b0ca3p-2,
        -0x1.2e19c9d5a187ap+0, -0x1.169d1c0519447p-1, 0x1.95d25e0645946p-2, 0x1.6022036006d0dp+0, -0x1.3881dc0db2703p+2, -0x1.ec668676f105ep-11,
        0x1.086b8c1521a54p-4, 0x1.c650c5eb313bep+0, 0x1.65db1c1ae8b99p-1, -0x1.20f61672324c8p+0, -0x1.8e98640f74115p-2, 0x1.10c9a42360576p-1,
        0x1.d343c7d5ed070p+0, -0x1.2af8d716d2aa6p+1, 0x1.2c31a3103ae0ap-1, 0x1.c57a7dca86209p-5, 0x1.73c9795b35b0cp+0, 0x1.624f00ef1348bp-1,
        -0x1.05625a682b628p+1, -0x1.251afc04c8bcap+0, -0x1.49c49ba5e353fp+2, 0x1.589c38b04ab60p+2, -0x1.205a8e1602cbbp-5, 0x1.35d8b60f1b25fp-2,
        -0x1.91f63a643727dp-19, 0x1.0e847b24638c9p+1, 0x1.33368ad688377p-1, -0x1.59ab53d640e9dp+1, -0x1.7c5100a393ee6p+0, 0x1.145f28848387ep+1,
        -0x1.18244e93e1c9bp+1, -0x1.e1aafaeaed494p-5, 0x1.9197155adb17fp-2, 0x1.9b4ed5d102669p-5, 0x1.deb3461309c80p+0, 0x1.b1d910a7edf03p-3,
        -0x1.2ffa8f7db6e50p+0, -0x1.1a45f5ad96a6ap+0, -0x1.e185271bcdbbep-1, 0x1.36b95e5aff2a1p+1, -0x1.2df7b909a1697p-2, -0x1.19948100f16c9p-5,
        -0x1.4f24e6695604fp-3, 0x1.e519dece57109p+0, 0x1.0056f75d9a0f1p+0, -0x1.20c2bbd1d2c61p-1, 0x1.6f24b76f6d762p-1, -0x1.d59b72b7ad80dp-4,
        -0x1.be66d373affb0p+1, -0x1.8ace9d8764e3bp-1, 0x1.0bc8b0079a283p+0, 0x1.0af11d0e2dc03p-2, 0x1.efcf80dc33722p+1, 0x1.20aa21a719b4ep-1,
        -0x1.5cf4517614595p+0, -0x1.ade434c85ea90p-1, 0x1.266b00291aab8p-1, 0x1.1456473471f79p+2, -0x1.2eaf35e310dbfp+1, -0x1.a777e513eb6f5p-2,
        0x1.b550c4be8b6b8p-6, 0x1.275b813016484p-1, 0x1.546ecb8fb5eb1p-1, -0x1.1a3a190082060p+0, -0x1.795930f3bdd26p-2, 0x1.d9595937a9ba8p-2,
        -0x1.08961e0672ad4p-9, -0x1.f948ecd8dbcedp+1, 0x1.b09a59b2f9bcfp-1, 0x1.69f709e22c049p-4, 0x1.99ef0f16f4385p+0, 0x1.67c80841ede12p-1,
        -0x1.2832e3821af7dp+1, -0x1.5094812be48a6p+0, -0x1.c80a958537e2cp+2, 0x1.d6deb95e5aff3p+2, -0x1.a7a489b7a446ap-6, 0x1.2543a13f80489p-2,
        -0x1.4593eddf3f840p-19, 0x1.050b30b5aa716p+1, 0x1.1e69b753bec3fp-1, -0x1.50b14ec204f2bp+1, -0x1.677d73c925786p+0, 0x1.d6684cf0739b0p+1,
        -0x1.e6f0e0a84be40p+1, -0x1.5c14c3b170250p-5, 0x1.6502404c206a0p-2, 0x1.d0e8553e75dc8p-5, 0x1.f1e74299d883cp+0, 0x1.26fc1c45b0e44p-2,
        -0x1.e275147f13059p+0, -0x1.a835ac8a37260p+0, -0x1.bb5ed8d36b4c8p+0, 0x1.846defc7a3982p+1, -0x1.65c10a20eb321p-3, -0x1.fee9d57136232p-7,
        -0x1.47c6759ab6d01p-3, 0x1.ea4484944ed70p+0, 0x1.e45d272283b88p-1, 0x1.0423707283d61p-4, 0x1.0fd08d4bad7d8p+0, 0x1.87c17fe796d29p-7,
        -0x1.8260f5e41d4b7p+1, -0x1.1faed71880298p-1, 0x1.0215db3397dd0p+0, 0x1.9c6c39e4fe1c0p-3, 0x1.9b2bc2fc69729p+1, 0x1.4e0271ca47b75p-1,
        -0x1.ac2949a5657fbp+0, -0x1.f356b87379746p-1, 0x1.0e7b80a9de8b4p-1, 0x1.e35ed06fef7c2p+1, -0x1.14cee5abc0e39p+2, -0x1.c0f33e509da74p-2,
        0x1.14f8070d3a7b2p-3, 0x1.c500134b365f3p-1, 0x1.24b7eeef36842p-1, -0x1.01f84cad57bc8p+0, -0x1.8941205bc01a3p-2, 0x1.62aab39d50de4p-2,
        0x1.6c9741d084e83p+1, -0x1.0d878b7a1c25dp+1, 0x1.dac5345217241p-2, 0x1.cac601ac7d770p-6, 0x1.4e59af9ebe9c9p+0, 0x1.860dbe2ea4584p-1,
        -0x1.6ec59fb1e18f0p+1, -0x1.a31dd5d3dc8b8p+0, -0x1.db7ec7863beecp+2, 0x1.e5f16f4384ba1p+2, -0x1.67e018d9eb994p-6, 0x1.1ecf3486198a1p-2,
        -0x1.064c08bae4400p-18, 0x1.f666ba493c89fp+0, 0x1.2da498d11cbdap-1, -0x1.992178f68be2fp+1, -0x1.834107314ca92p+0, 0x1.f95421c044285p+1,
        -0x1.01e82d7b634dbp+2, -0x1.2f12a7a270d8bp-5, 0x1.2b4e2cb3bd315p-3, 0x1.e5156dfb5b2aap-5, 0x1.ce5eaab042529p+0, 0x1.dd8e50903b4c0p-3,
        -0x1.2af166e008e9bp+1, -0x1.2d30270f38822p+1, -0x1.c3c115df6555cp+0, 0x1.6bc6327ed84d3p+1, -0x1.2c4a866102a45p-4, 0x1.d097f7022a7cbp-2,
        -0x1.559b3d07c84b6p-3, 0x1.14009f623076cp+1, 0x1.f666376c7dd7ap-1, 0x1.4fc2af3c990d8p-2, 0x1.50af709b738e7p+0, -0x1.268a86005fa15p-3,
        -0x1.6e085b18548aap+1, -0x1.afefc5f618f67p-1, 0x1.0eebb9f7ddf29p-2, 0x1.b939141dc4362p-3, 0x1.21dae81882adcp+1, 0x1.31ee2e4664686p-1,
        -0x1.bcee8d10f51adp+0, -0x1.174f82f512663p+0, 0x1.15cbaebf9b8bep-1, 0x1.299c51dabe271p+2, -0x1.fcd306a2b1705p+1, 0x1.a71fbc5de9c02p-3,
        0x1.a0b2fdeeadc82p-4, 0x1.dd4467381d7dcp-1, 0x1.4db5e2a57c25fp-1, -0x1.01a72a7bd48cbp+0, -0x1.b27ea29d4e5a0p-2, 0x1.8c47361f76bddp-3,
        0x1.65c38b04ab607p+1, -0x1.ae4228997c3d7p+0, -0x1.822fad6cb5350p-4, 0x1.25345cd3eb7a1p-4, 0x1.15170d62bf120p+0, 0x1.726ba493c89f4p-1,
        -0x1.0c865d7cb2d90p+2, -0x1.15e7c06e19b91p+1, -0x1.51cb039ef0f17p+2, 0x1.59284dfce3151p+2, -0x1.8c5bd8eec4187p-6, 0x1.a3daf8df7a4e8p-3,
        -0x1.fdbb3e196a2e2p-19, 0x1.da788db0574b4p+0, 0x1.61f11de4ed550p-1, -0x1.079e90795f677p+2, -0x1.a5e4d5d80e497p+0, 0x1.2a91105e1c151p+1,
        -0x1.163f811f4f50ap+1, -0x1.07e782b09eeecp-4, 0x1.c04bc27631b58p-3, 0x1.22b2cd47460fbp-5, 0x1.cae7b3d8e0008p+0, 0x1.54f52f97724d0p-5,
        -0x1.0113a0c6b484dp+2, -0x1.ccb69db65ecc4p+1, -0x1.3c5e22cb06233p-1, 0x1.4a7ef325262a3p-1, -0x1.9610b889f4b5fp-4, 0x1.1bbfbc4311cd8p-2,
        -0x1.7b83815453696p-4, 0x1.1d1ec0b567558p+1, 0x1.2de1198aeb80fp+0, 0x1.10f440af1cb8ap+0, 0x1.648d6d3b6cbdap+0, -0x1.ee44e93e1c9b4p-1,
        -0x1.1825d72a1de0cp-1, -0x1.b33aa8727a70ep-1, 0x1.df1370f60c613p-2, 0x1.66d2a7ad2da02p-4, 0x1.9076e1deacc92p+0, 0x1.f43fec7f19bb9p-2,
        -0x1.db083558a7610p+0, -0x1.0780346dc5d64p+0, 0x1.b4469f20c2176p-1, 0x1.fccdaf4adbc66p+1, -0x1.e745d851654d6p+1, -0x1.4f010f499f057p-6,
        0x1.67e5067f7601ep-3, 0x1.8edab33f5d0d2p-1, 0x1.623fae6bb8b5cp-1, -0x1.03d47bedb7282p+0, -0x1.33eb4a66559f7p-1, 0x1.3ba841fdfc44bp-6,
        0x1.2dbd273d5bab2p+1, -0x1.501aef6f8f041p+0, -0x1.67c6d0df56116p-4, 0x1.3d012a7777dbbp-4, 0x1.78aaa7ded6ba9p-1, 0x1.6894a614d21f2p-1,
        -0x1.77c69728a6117p+0, -0x1.86fe31c9a6a7ap-1, -0x1.d01233df2a9d6p+2, 0x1.ee7fed20296b3p+2, -0x1.c41726623f654p-6, 0x1.69382ff23612ep-2,
        0x1.c001226cf9ecep-15, 0x1.00fdda8bd230cp+1, 0x1.16e94d3613b84p-1, -0x1.dcfd6d7e889c2p+0, -0x1.0c576cce5f740p+0, -0x1.949e55c0fcb4fp+0,
        0x1.476d86ec17ebbp+1, -0x1.cc90872146f79p-5, 0x1.38b9baa1511e0p-2, -0x1.e86611741f205p-12, 0x1.fdc4651f3e89bp-1, 0x1.5d172b95b0001p-2,
        -0x1.625471715c63bp+0, -0x1.1c57fd171773cp-1, 0x1.31253543aeab8p+0, -0x1.14295a6c5d207p+1, -0x1.2441c399c83dap-5, 0x1.a1cca3b2214fep-4,
        0x1.81607060c3c2cp-9, 0x1.238b3700474dap+2, 0x1.bf4910144a39ep-1, -0x1.f73d11d94657dp-1, -0x1.b024fd0f8ab78p-2, 0x1.2f56a7ac81d3bp+0,
        0x1.d89cd73bbb97fp-1, -0x1.a006b5fca6af3p-2, 0x1.10a2877ee4e27p+0, -0x1.5b5ea074543acp-7, -0x1.c3caea747d806p+0, 0x1.2c51cd522dca4p-2,
        -0x1.0e979e16d6dc2p+0, -0x1.173f1d4c41213p-2, 0x1.00012dfd694cdp+0, -0x1.3e53ddcda610ap-2, 0x1.5ea31cd01a5f2p-1, -0x1.58987d39e7826p-3,
        0x1.790814209e5b2p-6, 0x1.09b480a5accd5p+1, 0x1.878b0b615d123p-1, -0x1.0ee3e6c4c5975p+0, -0x1.f2eb5f5f0b285p-3, 0x1.130ccbc05d52cp+0,
        0x1.5e63bdea86c70p-4, -0x1.ec57d9dba908ap+1, 0x1.84e3476295209p-1, 0x1.46780256694e5p-17, 0x1.ea7b2cc70867bp+0, 0x1.fff5d42d135e8p-2,
        -0x1.9c34b0e1b4bb6p+0, -0x1.aacdde44c4553p-1, -0x1.cddfb9389b520p+3, 0x1.dd9e30014f8b6p+3, -0x1.c4d4c6406baafp-7, 0x1.293daa857a27ep-2,
        -0x1.013801f417492p-17, 0x1.fb446f9b994e2p+0, 0x1.ccd2582708828p-1, -0x1.0085caafbc1adp+1, -0x1.25fcc1871e6cdp+0, 0x1.dfa2cecc814d7p+1,
        -0x1.677ee4e26d480p+1, -0x1.0e3a454b38b88p-5, 0x1.b09d642975445p-2, 0x1.b4e1f7ebda3a4p-12, 0x1.c227f1b691212p-1, -0x1.db80d22277235p-3,
        -0x1.2db5b70691ea8p+0, -0x1.0351db94e6ac7p-1, -0x1.1dfbf83382e45p+0, 0x1.2054ef459d990p-2, -0x1.2185f1c702329p-4, -0x1.f0b20f065833dp-6,
        -0x1.c69115dedbe56p-9, 0x1.22807fed20297p+2, 0x1.62b777d0f1f58p+0, -0x1.17584b1ab0857p+0, -0x1.ae2c922f420cfp-2, 0x1.d396073de1e2ep+0,
        0x1.24205b3f40dd9p-4, -0x1.81b94b0fc8caep-3, 0x1.0fba55d1c3ac9p+0, 0x1.ade33d26a708cp-7, -0x1.f8f9096bb98c8p+0, 0x1.0126cea0e2633p-2,
        -0x1.ff58a5b3834fbp-1, -0x1.a8af4bb285f9bp-3, 0x1.7d19ec3a505dep-1, -0x1.28c2fa3b1a077p-4, -0x1.1e25c15aa8c30p-1, -0x1.1762bd6479fd2p-3,
        0x1.4b941d58d65afp-6, 0x1.6a379b77c02b0p+1, 0x1.722d54cce0eecp-1, -0x1.135275ee99a63p+0, -0x1.05d58354b3b68p-2, 0x1.0d3b8e4b87bddp+0,
        0x1.f7f71d026f461p-6, -0x1.e53ef6b5d462cp+0, 0x1.481b4d636021bp-1, 0x1.599ce9db25801p-6, 0x1.e4284dfce3151p+0, 0x1.2168cd48f38eep-1,
        -0x1.881e364bec67ap+0, -0x1.a739ba35f1539p-1, -0x1.2a64755ffe6d6p+3, 0x1.39f7bbf93ff26p+3, -0x1.45ce406a535afp-6, 0x1.5ca17e6a692a6p-2,
        -0x1.159c9e20d5147p-19, 0x1.de8ae74f2f124p+0, 0x1.2c133a6f6796fp-1, -0x1.0e85553ef6b5dp+1, -0x1.3587f88765ba7p+0, 0x1.c3649d388a8b1p+1,
        -0x1.507a398201cd6p+1, -0x1.7b9f630736552p-5, 0x1.45e997deae76ap-2, 0x1.374d8dec2b25bp-7, 0x1.013f39d1b2e5ap+0, 0x1.b01f171c7c379p-3,
        -0x1.325c3dee78184p+0, -0x1.18d5f2e63c09ap-1, -0x1.aac96cc5fbf83p+0, 0x1.fbea0190f9b7ep-1, -0x1.4c6187da5474dp-3, 0x1.1cb9d21e45656p-4,
        -0x1.1d51398384597p-5, 0x1.0dbc87db2b346p+2, 0x1.1be542e557de1p+0, -0x1.00cae642bf983p+0, -0x1.47c6d38e87edap-2, 0x1.056e3f78bbd38p+1,
        -0x1.c4628d93d1d98p-2, -0x1.1fa970a732089p-3, 0x1.db92af9a8cdeap-1, 0x1.f1d976a954a2ap-5, -0x1.6301322f27350p+0, 0x1.d2a6670776160p-2,
        -0x1.0fa0d77b7c782p+0, -0x1.29d34c42ceb1bp-2, 0x1.47334e0b25cdfp-1, 0x1.201c1a11f9fd8p-3, -0x1.d5af4adbc664dp+0, -0x1.254da4ce8101fp-3,
        0x1.399a55813bd4cp-6, 0x1.246b053198288p+1, 0x1.317371e7a3e8ap-1, -0x1.0dfbc5de9c023p+0, -0x1.d07aff7a9f029p-3, 0x1.074b2fa93af75p+0,
        -0x1.a31ae67a0bce8p-9, -0x1.b49070fbeb9e5p+0, 0x1.5976f884e17bbp-1, 0x1.5397e25f5b2f5p-6, 0x1.11fc32ebe596dp+1, 0x1.70f02d2425793p-1,
        -0x1.9c29068986fcep+0, -0x1.b97a27e44a97dp-1, -0x1.5342070b8cfc0p+3, 0x1.61f66a5508701p+3, -0x1.0e0e8b890aab3p-6, 0x1.0945f32957e82p-2,
        -0x1.ff3dc15984d76p-20, 0x1.ee2fad6cb5350p+0, 0x1.338e7a81a65ddp-1, -0x1.277f737da61e1p+1, -0x1.70b08dd1e53a8p+0, 0x1.77fa97e132b56p+1,
        -0x1.0bfb0d51f81a6p+1, -0x1.1900dd4a9e5edp-5, 0x1.5f0109eb3b4cep-2, 0x1.a8760b1f17f34p-6, 0x1.227ef9db22d0ep-1, 0x1.00161ffcf5898p-3,
        -0x1.e3646788a5559p-1, -0x1.39d6352b5af7ap-2, -0x1.c76d6f6f23a45p-1, 0x1.2048a3ddc03a1p-2, -0x1.4929f546e9737p-4, 0x1.7e5d75fcdc5f1p-3,
        -0x1.3fdde3cb6bf9ap-4, 0x1.31938de6ddf01p+2, 0x1.6453d20f2becfp+0, -0x1.36e2b8c75c4a8p+0, -0x1.15a950c6c1f0dp-1, 0x1.5c6a8fc0d2c38p+0,
        0x1.6d026f4608f8dp-3, -0x1.759fd36f7e3d2p-2, 0x1.6fb5c97b08b4ep-1, 0x1.d11ebbace9d87p-4, -0x1.ef9c842fa5094p+0, 0x1.74cf57c187f53p-3,
        -0x1.e0227c2bca892p-1, -0x1.3a0069b24b414p-3, 0x1.b020ad1eb19bfp-1, -0x1.8eb8ded93ecb1p-2, -0x1.06a224829647dp-2, -0x1.1429d89684915p-4,
        0x1.7199755c787bep-6, 0x1.63eabbcb1cc96p+1, 0x1.982ab408b0a8bp-1, -0x1.19f72f76e6107p+0, -0x1.3a5276c5593b0p-2, 0x1.f001315867a02p-1,
        0x1.ccdbe64543d6fp-2, -0x1.3a657b84db9c7p+2, 0x1.1465bcf33af5ap-1, 0x1.2a09ff324fb37p-5, 0x1.953f6c2699c7cp+0, 0x1.4902363b25700p-1,
        -0x1.b002afdda8bd2p+0, -0x1.e0298cc144029p-1, -0x1.0f38d1d8a5482p+3, 0x1.1dbca7503b81bp+3, -0x1.5d6dd9cd3b5cap-6, 0x1.2ac471b478423p-2,
        -0x1.24395cc68c5a8p-19, 0x1.dd083dbc23316p+0, 0x1.2e7faf0cc8656p-1, -0x1.23a3a8e71476bp+1, -0x1.634fc610f0e91p+0, 0x1.5b37fbefd0071p+2,
        -0x1.2e66cf41f212dp+2, -0x1.3ee8482862caap-5, 0x1.a246aadf3c3b2p-2, 0x1.2de6f8c7fd5a3p-6, 0x1.b140f161d78b7p-1, 0x1.56b492436402ep-3,
        -0x1.4d7de0d66f0d0p+0, -0x1.70a4ed8ab2761p-1, -0x1.8acb5bb384fd3p+1, 0x1.9882a5614df8bp+1, -0x1.4a04809840d40p-2, -0x1.31f0b5e0213d6p-3,
        -0x1.ce2a6feb1f733p-5, 0x1.cfe6601bc98a2p+1, 0x1.418eda22f6a51p+0, -0x1.93d00713f077dp-1, -0x1.44ee8c6528a3cp-5, 0x1.0e16f86a09891p+1,
        -0x1.1dd0d0678c005p+1, 0x1.7435a92f38d2bp-1, 0x1.29d53cddd6e05p+0, 0x1.2432ba3c7c5d2p-4, -0x1.53fe0c09f97e0p-3, 0x1.bb4c56f0a79d7p-2,
        -0x1.2862f5989df11p+0, -0x1.a2433bbef2ef7p-2, 0x1.234803a4d02e8p-1, 0x1.309667b5f1befp+1, -0x1.3601fd9ba1b19p+3, -0x1.1ea47d226a8e1p-1,
        0x1.788001421f5f4p-4, 0x1.ec4ccee5abc0ep+0, 0x1.291c1ff1370f6p-1, -0x1.0c189374bc6a8p+0, -0x1.2633dbcf9f0f2p-2, 0x1.0bfee2c98e53fp+0,
        0x1.60c535ff964dbp-1, -0x1.7954866a11ec9p+1, 0x1.72febb5c6200ap-1, 0x1.70b6e1d3f001bp-7, 0x1.5a45a1cac0831p+0, 0x1.7054ebea9f45bp-1,
        -0x1.a4cdb7ae5796cp+0, -0x1.d13cf8aed2e6cp-1, -0x1.1800a393ee5efp+3, 0x1.254d07852f7f5p+3, -0x1.4be530c6c74f3p-6, 0x1.185b0ae8914e7p-2,
        -0x1.2cc7ba1d12313p-19, 0x1.f18750c1b9735p+0, 0x1.2576d39bf3e6fp-1, -0x1.3c8d8665e02ebp+1, -0x1.815464dc22ab2p+0, 0x1.5cb81b64e0547p+2,
        -0x1.3747496aad1d0p+2, -0x1.2c06e9a9267f7p-5, 0x1.8d0d3c28a53abp-3, 0x1.84696bd46470cp-5, 0x1.b7a1eaa0f32a3p-1, 0x1.d3d8c528939d0p-3,
        -0x1.3b8b9baa1511ep+0, -0x1.9450a2afc2d0dp-1, -0x1.8748dc11e42e1p+1, 0x1.c5ee45c358afcp+1, -0x1.8f1e4b44a1f08p-3, 0x1.56729dac4dd14p-2,
        -0x1.1a00ba3a23118p-3, 0x1.83c5a3e39f773p+1, 0x1.1edddf43c7d5fp+0, -0x1.38142c06ef079p-1, 0x1.1922cbdce2c48p-2, 0x1.cf4ddf86e3b47p+0,
        -0x1.4be878fabda0ep+1, -0x1.182af9d3c107cp-6, 0x1.1b8235cfc5a59p-1, 0x1.8c6441c8f82bfp-3, 0x1.4287a072d1aebp+0, 0x1.fcf044a119c0ap-2,
        -0x1.531c970f7b9e0p+0, -0x1.40427773d4e3fp-1, 0x1.3f884e17bb07bp-1, 0x1.02b6177ea1c69p+1, -0x1.78113404ea4a9p+2, -0x1.34cd240aa143bp-3,
        0x1.0e703afb7e910p-5, 0x1.245b5b70691eap+0, 0x1.32847e7f61dffp-1, -0x1.fa45b5ecb6772p-1, -0x1.08b0582200051p-2, 0x1.0d5a5b9628cbdp+0,
        0x1.73eda30629e5bp-1, -0x1.481e57d9dba91p+1, 0x1.194bb78e7726bp-1, 0x1.2a83817f46872p-6, 0x1.47243137b0707p+0, 0x1.82f7c8f9d9755p-1,
        -0x1.0ce3608d0891ap+1, -0x1.3455970b49e02p+0, -0x1.e4ae03b3e9a70p+2, 0x1.0144aa53fc009p+3, -0x1.78eb0dd580a58p-6, 0x1.22bc4a9e89c36p-2,
        -0x1.3b00dce32089cp-19, 0x1.adc8eabffcdabp+0, 0x1.1b756e41263b0p-1, -0x1.4e2877ee4e26dp+1, -0x1.9679fec99f1aep+0, 0x1.5d7fd82773e25p+2,
        -0x1.4a2845996744bp+2, -0x1.711a543f1c758p-5, 0x1.8cff5e1990cacp-2, 0x1.3b97ebc489b24p-5, 0x1.2c4028e4fb97cp+0, 0x1.3ded06fef7c24p-2,
        -0x1.ab0de240d2582p-1, -0x1.7f62413db7f17p-1, -0x1.93cfa26a22b39p+1, 0x1.266dbd72bcb60p+2, -0x1.7486ad2dcb146p-3, -0x1.7f565724aa037p-3,
        -0x1.f491d8043873ep-4, 0x1.0899e94ab1d50p+1, 0x1.c2ab3d300c374p-1, -0x1.d608220d7101dp-1, 0x1.803997d1427d5p-2, 0x1.789ba5e353f7dp+0,
        -0x1.2c46455eaee20p+2, -0x1.0691933adac76p-1, 0x1.2a2a3cea6c1a0p+0, 0x1.7708e07951fb7p-3, 0x1.7351e75360d02p+1, 0x1.8b2e92ba82477p-1,
        -0x1.207735c182ecbp+0, -0x1.54996b76709fap-1, 0x1.7a2aa19439de5p-1, 0x1.572bba98eda23p+2, -0x1.8c92af9a8cdeap+2, -0x1.74bd9f325fceap-1,
        0x1.02907355373f0p-4, 0x1.265da4f6c4edep-2, 0x1.b0b30b5aa7158p-2, -0x1.1773c0c1fc8f3p+0, -0x1.5f94f77369843p-2, 0x1.0ace032db1e9fp+0,
        0x1.b8a34a1c83c44p-4, -0x1.1c69835158b82p+2, 0x1.7e756861e9292p-1, 0x1.03610325237b0p-5, 0x1.04fd9fd36f7e4p+0, 0x1.8137923d84c5dp-1,
        -0x1.1e08205ff1d82p+1, -0x1.4f6aa4b9884c7p+0, -0x1.10d30f062d40bp+3, 0x1.1dd5ffe6d58c9p+3, -0x1.295c4f8c2f4ddp-6, 0x1.0bcaaab39d50ep-2,
        -0x1.91a0282daea2bp-19, 0x1.ac229a5ebb774p+0, 0x1.2df6159b72b7bp-1, -0x1.487e38eb0318cp+1, -0x1.79008205ff1d8p+0, 0x1.793a4723aafffp+2,
        -0x1.679f3c70c996bp+2, -0x1.06800198059adp-5, 0x1.328382d6df754p-2, 0x1.5eb4101271c7ap-5, 0x1.4db0ee49f5169p+0, 0x1.f674f9a7206aep-3,
        -0x1.93d5885d31338p+0, -0x1.7de1b089a0275p+0, -0x1.886d71f36262dp+1, 0x1.1c95a6c5d206dp+2, -0x1.59eef43f019d9p-3, 0x1.878c63a617ac4p-4,
        -0x1.1b976aeb30652p-3, 0x1.c7519bd4067cfp+0, 0x1.d4f16f4384ba1p-1, -0x1.195f3f2ab83a7p-2, 0x1.c1e5c0b999136p-1, 0x1.125c70435efa6p+0,
        -0x1.0ad4aa10e0221p+2, -0x1.3644bd9f325fdp-2, 0x1.43ec27dbe71c0p-1, 0x1.b7607c4199fe4p-3, 0x1.4e3c64345cfeep+1, 0x1.6aa278656c6b6p-1,
        -0x1.6edc0980b2420p+0, -0x1.c9ba00416e5f6p-1, 0x1.b52674080f990p-1, 0x1.1ed07c84b5dccp+2, -0x1.7ea74c09c3ce2p+2, -0x1.4964db4beb90ep-3,
        0x1.b51a690cdee0ap-5, 0x1.67803b23c27cep-2, 0x1.15926ad12f322p-1, -0x1.fe0a7e08439b6p-1, -0x1.35a74c09c3ce2p-2, 0x1.d4a21f7a18cadp-1,
        0x1.77d4845132f88p+1, -0x1.27d0d0678c005p+1, 0x1.f256290181098p-4, 0x1.d21dda059a73bp-6, 0x1.e606565b5667fp-1, 0x1.62c9d16fc9bc7p-1,
        -0x1.36dbf0563ed0fp+1, -0x1.89e785b5b7069p+0, -0x1.22746cb966be8p+3, 0x1.2ed97f62b6ae8p+3, -0x1.eca1a95d86eecp-7, 0x1.e61290fc3c262p-3,
        -0x1.73cc03ab49f86p-19, 0x1.899a1fd1569f5p+0, 0x1.311d97c07b85bp-1, -0x1.9ed4e4c942d49p+1, -0x1.a564a59c065b6p+0, 0x1.85e0008637bd0p+2,
        -0x1.6f4345cfede98p+2, -0x1.fb968ecd37d6bp-6, 0x1.144721fd80c9cp-2, 0x1.3c8e6634bd4c0p-5, 0x1.4958fb43d89cep+0, 0x1.f80b4c645ca0fp-3,
        -0x1.f8929aa1d755cp+0, -0x1.0fdfb9389b520p+1, -0x1.726e978d4fdf4p+1, 0x1.eddb76b3bb83dp+1, -0x1.28ccf86bb7084p-3, 0x1.85eb1663ef93ap-3,
        -0x1.e911c1c9638bcp-4, 0x1.e1efd86a8fc0dp+0, 0x1.c0bd6cdd78ec8p-1, 0x1.23d18ba361c47p-5, 0x1.17a94bbe4473dp+0, 0x1.4222269b753bfp-1,
        -0x1.ab2fcac8e68e4p+1, -0x1.2079a93949cdbp-2, 0x1.eb809c7291eddp-2, 0x1.56e82949a5658p-3, 0x1.f1887ebf22c02p+0, 0x1.8bb64246cc6d3p-1,
        -0x1.80754f3775b81p+0, -0x1.e1b75a74c09c4p-1, 0x1.003e8576cce5fp+0, 0x1.2657b41bfbdf1p+2, -0x1.52ec204f2ae08p+2, -0x1.c73a6c0c9894bp-4,
        0x1.aa08e8060e370p-4, 0x1.46337725d14aep-2, 0x1.fbd7b2031ceafp-2, -0x1.f8cd59ba86793p-1, -0x1.87ec2125ea755p-2, 0x1.9bb213e3e2930p-1,
        0x1.7d86db50f40e6p+1, -0x1.01fe974a3400cp+1, -0x1.2531300158226p-7, 0x1.15eec9f7b0504p-6, 0x1.4c43300078cbcp-1, 0x1.82d8bbee5837dp-1,
        -0x1.e125785f8d2e5p+1, -0x1.145a9a8049668p+1, -0x1.cd4228997c3d7p+2, 0x1.e110f0e90bc7bp+2, -0x1.0d46445cfc2f6p-6, 0x1.f8fb00bcbe61dp-3,
        -0x1.0f75bd345f40ap-18, 0x1.78c08b75ea67fp+0, 0x1.566c34dc809efp-1, -0x1.28aeb80ecfa6ap+2, -0x1.c41b97353b4b3p+0, 0x1.12173fb7a5f42p+2,
        -0x1.03c5260f5e41dp+2, -0x1.dc9c382f715ccp-6, 0x1.ec9e8ecbe03dcp-4, 0x1.0377333d442e3p-5, 0x1.736ff3ade2260p+0, 0x1.4eb7b0dbd57e5p-4,
        -0x1.baa01abd1aa82p+1, -0x1.d421c044284e0p+1, -0x1.7c181e03f7058p+0, 0x1.21dc37a3db3c0p+1, -0x1.a72a7bd48cb4bp-4, 0x1.b682872e5d0aap-2,
        -0x1.57914e9c7038ap-4, 0x1.aff51efb6dca0p+0, 0x1.216f4384ba0e8p+0, 0x1.ef48da6465046p-1, 0x1.801bda5119ce0p+0, -0x1.71252121b8b77p-2,
        -0x1.0671bcdbbe015p+1, -0x1.82e7fdaabb2a1p-2, 0x1.eedb9ac5e983cp-3, 0x1.59ac9c55b695dp-4, 0x1.7565b20b8066cp+0, 0x1.29c867e33e286p-1,
        -0x1.cede33269df98p+0, -0x1.17089a0275254p+0, 0x1.4ab5e529bae47p+0, 0x1.4941a261bf37cp+2, -0x1.430f840181e04p+2, 0x1.605a58661d964p-5,
        0x1.243ccde6a8402p-3, 0x1.e66376c7dd79cp-4, 0x1.3aa6f7502e15cp-1, -0x1.ae0ab05d2a7d8p-1, -0x1.887cc7d1bb491p-2, 0x1.42e37809fcd90p-1,
        0x1.1702de00d1b71p+1, -0x1.7e25a682b6284p+0, -0x1.58a13ea988faep-3, 0x1.50add28ba8953p-5, 0x1.b04df62d18670p-2, 0x1.6ad439a8983a2p-1,
    },
    {
        -0x1.65b63d3e4ef03p+0, -0x1.10c221781fcc5p-1, -0x1.5d30121682f94p+2, 0x1.71c5692b3cc4bp+2, -0x1.a2bd7f51efb6ep-5, 0x1.e46f303983af5p-2,
        0x1.e35c5b4aa9718p-8, 0x1.8432fcac8e68ep+1, 0x1.095011904b3c4p-1, -0x1.8fc792d1287c2p+0, -0x1.67ad5f493bb33p-1, -0x1.11f6124074645p+1,
        0x1.6bbed30f062d4p+1, -0x1.6a55462d8bd46p-4, 0x1.1b15c63ae2542p-1, 0x1.97974715238eep-8, 0x1.008a04d12018ap+1, 0x1.7b02348da6465p-2,
        -0x1.0c2730c671690p+0, -0x1.d828ebb194622p-4, 0x1.234fce746cb96p+1, -0x1.829abb01c92dep+1, -0x1.64311cd87ddafp-3, 0x1.ccd43eb115b72p-3,
        -0x1.bf92fd7332d29p-6, 0x1.aa38e6d15ad10p+2, 0x1.11475a31a4bdcp+0, -0x1.4c6961c36976cp+0, -0x1.285b36877b89ep-1, 0x1.f66aa59047e14p-2,
        0x1.85c78a6dacabcp+0, -0x1.21487ac314bd2p-1, 0x1.8b71eafee6fb5p+0, 0x1.7bf1f9013330ep-5, -0x1.defa7a85015c2p+1, 0x1.fd0261da0fab7p-3,
        -0x1.e5ad934ba1bf0p-1, -0x1.2e6ec32c3a1abp-4, 0x1.0a0c176577532p+0, -0x1.e5e184eab5ebep-2, -0x1.7537fd9d4f30cp-3, 0x1.d3d9231c64ba9p-3,
        -0x1.88f795a33fe09p-5, 0x1.174ab606b7aa2p+2, 0x1.a4c296e8e5314p-1, -0x1.195d701d9f4d3p+0, -0x1.99f2198d6fbfbp-3, 0x1.79178989811dap-1,
        0x1.b5a73131d1336p-4, -0x1.405907d912557p+2, 0x1.8215ca6ca03c5p+0, 0x1.4f1d36c792505p-4, 0x1.9d09e98dcdb38p+1, 0x1.fff0be439d0dcp-2,
        -0x1.6a8858ff75968p+0, -0x1.1a5e496172e1ap-1, -0x1.c2effe2a3cea7p+2, 0x1.dcaeab7995ee1p+2, -0x1.70f94c87980f5p-5, 0x1.02d69fb465cdcp-1,
        -0x1.7228a75a901b6p-20, 0x1.7a4d013a92a30p+1, 0x1.3ca84f3f02745p-1, -0x1.b2bc1eff9f87fp+0, -0x1.a792bd06862c0p-1, 0x1.ff335ed21d6eap-1,
        -0x1.012684cf0739bp-2, -0x1.7b662fdfc19c1p-4, 0x1.22e500a038f01p-1, 0x1.6065276e7b553p-8, 0x1.a18c5c9a34ca1p+0, 0x1.d1ff8c3cb9c4bp-4,
        -0x1.d8c8ffb8b2639p-1, -0x1.62c7a06814e74p-6, 0x1.098b974d640bfp-4, -0x1.b4ffda4052d66p-1, -0x1.ff7aac6e8873dp-3, 0x1.5b25cdefe27b9p-3,
        -0x1.175d9a0f0a5f0p-5, 0x1.ae85f06f69446p+2, 0x1.54c9539b88872p+0, -0x1.43dc1615ebfa9p+0, -0x1.01c0ac2d1a148p-1, 0x1.3250e779207d5p+0,
        0x1.777220aecc30cp-2, -0x1.95822d6c49d53p-2, 0x1.676d117b5286bp+0, 0x1.ce8fb00bcbe62p-4, -0x1.527cfa26a22b4p+1, 0x1.c3ef43195a442p-4,
        -0x1.021a0cf1800a8p+0, -0x1.2a08114679611p-3, 0x1.783448dce8a3cp-1, 0x1.9371ed024c608p-6, -0x1.446d58c8eef1cp+1, 0x1.3c4588a04d120p-2,
        -0x1.11e7b403d31e5p-4, 0x1.e49be09bb6aa5p+1, 0x1.ea699920cdd5ep-1, -0x1.13abc947064edp+0, -0x1.7b2ff9c2cf1d1p-3, 0x1.77e6ad48a3070p-1,
        -0x1.5c76d6ff89404p-9, -0x1.401cde5d18091p+2, 0x1.467ff583a53b9p+0, 0x1.059d12cadddf4p-3, 0x1.9c9595feda661p+1, 0x1.078f65633127cp-1,
        -0x1.731422ccb3a26p+0, -0x1.25cb3298d9804p-1, -0x1.1f3e878fabda1p+3, 0x1.28cdf69878317p+3, -0x1.02b0cf404493bp-5, 0x1.009ce4a7b4e55p-1,
        -0x1.470d4490cd4fep-20, 0x1.8020f6f08cc57p+1, 0x1.21e774eebf65ep-1, -0x1.bfb3fa6defc7ap+0, -0x1.de276ed9d26edp-1, 0x1.c744622fa000cp-5,
        0x1.e3ec5a30cdfe2p-1, -0x1.1bd5ae9db7b66p-4, 0x1.1777e1b8ed1bfp-1, 0x1.68cd44a80bde7p-8, 0x1.c385af0109eb4p-1, 0x1.b54dda7e66377p-3,
        -0x1.ac8b1b51951e1p-1, 0x1.ce03e9998c2dap-4, 0x1.c4f6d90fd12e6p-1, -0x1.3be468cac4b4dp+1, -0x1.57d195b45cbe7p-4, 0x1.58e59ca76b137p-3,
        -0x1.12a81debce44cp-5, 0x1.fd45cfede97d0p+2, 0x1.4c3b1d0c80410p+0, -0x1.48d5f99c38b05p+0, -0x1.11045fe111277p-1, 0x1.1a2d333ef1ad5p-1,
        0x1.b3e9a6f826edbp+0, -0x1.52c0eb173aaf3p-1, 0x1.59757d5a9eb20p+0, 0x1.03ec1dcaec220p-3, -0x1.9fa9eb2074ea9p+1, 0x1.b152454731edcp-3,
        -0x1.fa597338dcc06p-1, -0x1.9813ba9cf46d0p-4, 0x1.3827a99235215p-1, -0x1.b1ce0404717edp-1, 0x1.88da8ca8f04ebp-1, 0x1.3022721acf8f2p-4,
        0x1.5a4f9741fb780p-6, 0x1.3f6698bb4d489p+2, 0x1.a7a8a3f8982cbp-1, -0x1.180a7c5ac471bp+0, -0x1.c4e25fdc08a9fp-3, 0x1.6455a477432d8p-1,
        0x1.5e8873d768314p-2, -0x1.4045069a4df48p+2, 0x1.58e22a2c23748p+0, 0x1.eac78996ed16fp-4, 0x1.4615097c80842p+1, 0x1.4411e0d3140ebp-1,
        -0x1.64fb762d83c6dp+0, -0x1.0ebb5fbcfef97p-1, -0x1.030bc59b8023ap+3, 0x1.02739d1b2e59bp+3, -0x1.a1ddcb4cc4ffap-7, 0x1.888effe2a3ceap-3,
        0x1.84682f1368e87p-5, 0x1.9293f290abb45p+1, 0x1.03ac929aa1d75p-1, -0x1.1dfa00e27e0f0p+1, -0x1.6fe468cac4b4dp+0, -0x1.259bd0ab7e9e7p-1,
        0x1.3fa9f383f0bafp+0, -0x1.52d96bc19a13cp-5, 0x1.88cb26039fc7bp-1, -0x1.a153f824bf521p-7, 0x1.e6980cd19f9a6p-2, 0x1.a5948dc11e42ep-2,
        -0x1.a024696bd4647p-2, 0x1.f7e36d22424a2p-2, 0x1.8bd44998d0460p-2, 0x1.cd9eef43f019ep-3, -0x1.4b8af0896a777p-3, 0x1.8f8a0902de00dp-3,
        -0x1.612d3ed278b34p-4, 0x1.eb1f8a0902de0p+1, 0x1.1bb24638c9753p+0, -0x1.5deebb341e14cp+0, -0x1.d2b961b5fd7d7p-2, -0x1.58a6076625cecp-1,
        -0x1.345f684563b76p-2, 0x1.ee324fde64a4cp-3, 0x1.67a2595bbbe88p+0, 0x1.8945df0761f41p-3, 0x1.993ff69014b5ap+2, 0x1.b0193e956704fp-2,
        -0x1.d366ef22622a9p-1, 0x1.44903d4f6bce0p-6, 0x1.06233665ed9aap-1, 0x1.48cede49f7c5dp-4, -0x1.d70f733a8a3f9p+1, 0x1.51c9a6a79f15ep-1,
        0x1.3baa603b54140p-5, 0x1.fc0c7c0f45176p+1, 0x1.ab9e92fd9e25fp-1, -0x1.29b0ee49f5169p+0, -0x1.714e859f10d1ep-2, 0x1.6941b75a74c0ap-1,
        -0x1.622cac16b000fp-9, 0x1.e931e55559cebp-2, -0x1.8b62230ac7036p-1, 0x1.60ec2a6025da8p-2, 0x1.2fd45a5fc7e6bp+0, 0x1.0611b6e1a8fcep-1,
        -0x1.9037e6f71a7e3p+0, -0x1.621df1828ebb2p-1, -0x1.4c619b90ea9e7p+5, 0x1.4e8947064eceap+5, -0x1.73cf5a9bacef3p-8, 0x1.bceaf251c193bp-2,
        0x1.e24cd58a7a5bbp-10, 0x1.55aae6c8f7553p+1, 0x1.0116bcdae741cp-1, -0x1.f2bb6672fba02p+0, -0x1.14a6b93ccd0ffp+0, 0x1.5a6aa8eb46349p+3,
        -0x1.4af6be37de93ap+3, -0x1.880b115613b2ep-7, 0x1.8eec75df802dbp-2, 0x1.cc8a575c5d4e1p-5, 0x1.58dd82fd75e20p+0, 0x1.d30ea8396f8d5p-2,
        -0x1.d4bf49568b271p-1, -0x1.2a3e39f77292cp-3, -0x1.16b0f27bb2fecp+1, 0x1.0a367e414e7efp+1, -0x1.60fccfc9d74f0p-6, 0x1.8c7bbebd3f911p-1,
        -0x1.beccdf4143973p-3, 0x1.3973fb7a5f41bp+2, 0x1.09142b302f72bp+0, -0x1.02ca36199780cp+0, -0x1.6a8803c50684dp-5, 0x1.3a26a22b3892fp-2,
        -0x1.613da72a7bd49p-1, -0x1.8375c8d9f9054p-3, 0x1.34ce662a00849p-2, 0x1.b1cf42c8d26c5p-2, 0x1.e6ce13f4a98abp+0, 0x1.9110f1bfcb5c9p-2,
        -0x1.28b48d3ae685ep+0, -0x1.9e8774d3e7734p-2, 0x1.13c0096feb4a6p-1, 0x1.5e94f4ef2ac5ap-2, 0x1.2df3300de4c51p-3, 0x1.680b88ca3e7d1p-2,
        0x1.501a49ad48223p-9, 0x1.d0c5c9a34ca0cp+0, 0x1.86dd6678041dap-1, -0x1.14e8a71de69adp+0, -0x1.05d5b90498ebfp-2, 0x1.4f13b0b6ec90bp-1,
        0x1.a3308d6685701p-2, -0x1.9b8bb4d48882fp+1, 0x1.d2c27a63736cep-1, 0x1.20157eed45e92p-3, 0x1.de917507e9d95p+0, 0x1.64c48783ed5ffp-1,
        -0x1.8fbd6a593a2e0p+0, -0x1.6e3c5012670adp-1, -0x1.03cdb37c99ae9p+4, 0x1.081d3458cd20bp+4, -0x1.c915c8942df4ep-7, 0x1.c977ea1c68ec5p-2,
        0x1.f805bac8f6fbep-11, 0x1.483f359ff4fd7p+1, 0x1.129fb10acf66ep-1, -0x1.276e2eb1c432dp+1, -0x1.509a133c1ce6cp+0, -0x1.7bfe1975f2cb6p+0,
        0x1.edbf9c62a1b5cp+0, -0x1.629230ef8c147p-6, 0x1.20889a6dd4efbp-2, 0x1.25ff55e108182p-4, 0x1.25799e518f3edp+0, 0x1.35d22856605eep-2,
        -0x1.f45ecdebb0bdap-2, 0x1.5323fc3397b21p-4, 0x1.37687b139c94fp+1, -0x1.235c63ae2541ep+1, -0x1.8931e2a627f26p-5, 0x1.df55bccaf709bp-1,
        -0x1.19f9c7d79a863p-2, 0x1.3231d2e0e3044p+2, 0x1.2e3b57c4e2f38p+0, -0x1.4e5d8d79d0a67p+0, -0x1.68605681ecd4bp-3, -0x1.645aa2e3c536dp+0,
        0x1.3f6aa15e89f91p-2, -0x1.d09fcd90412b4p-3, 0x1.557b446eefccdp-4, 0x1.0cd64d7f0ed3ep-1, 0x1.4479a2834d270p+1, 0x1.1ebeb76053fdbp-2,
        -0x1.04406c00da1a9p+0, -0x1.5f390f1546b92p-2, 0x1.21c3ce2089e34p-1, 0x1.cf11e1a9d3a38p-1, 0x1.2e978aa0ad5f2p-4, 0x1.b500cf32d89a6p-2,
        -0x1.553f7230c9f76p-5, 0x1.73e9531550ca2p+0, 0x1.ae91c8eabffcep-1, -0x1.20acd184c2720p+0, -0x1.2445f400177cfp-2, 0x1.f93ce7e7db461p-2,
        -0x1.baee0e4c2f3ecp-9, -0x1.2e908a265f0f6p+0, 0x1.a2016c10ca52ap-1, 0x1.8745b1baf88efp-3, 0x1.fab5e529bae47p+0, 0x1.54ef566490a35p-1,
        -0x1.ace11dbca9692p+0, -0x1.9aa58cece2ecdp-1, -0x1.6b8fc504816f0p+3, 0x1.7327d028a1dfcp+3, -0x1.3291f8907502bp-6, 0x1.a91a75cd0bb6fp-2,
        -0x1.0483fa2ff6ed3p-19, 0x1.3e3fcc9ea9a3dp+1, 0x1.0d2106e0c4d15p-1, -0x1.0920642396074p+1, -0x1.2ce219652bd3cp+0, 0x1.ca17d2849cb25p+0,
        -0x1.748a265f0f5a1p+0, -0x1.d3e9612d168e9p-6, 0x1.4999780baa583p-2, 0x1.3e8b6e32b88f0p-4, 0x1.6e7e52157689dp+0, 0x1.643cef7497819p-2,
        -0x1.17efd00713f07p+0, -0x1.a5f0549151cc8p-2, -0x1.60335948c6985p-4, 0x1.d370a58489672p-2, -0x1.f89e774eebf66p-4, 0x1.993278f91021bp-1,
        -0x1.2a0f6f08cc576p-2, 0x1.f0d50ebaade65p+1, 0x1.108d6d3b6cbdap+0, -0x1.8c16fa1788b2cp-1, 0x1.e88ccc2bbd1d3p-3, -0x1.92d510682d100p-1,
        -0x1.33b2a42c9a92cp-1, -0x1.7264f1f220437p-3, -0x1.203dcb7033f83p-7, 0x1.15204af922963p-1, 0x1.7eeb2d0a24463p+1, 0x1.9a6f105913979p-2,
        -0x1.42534373f316ep+0, -0x1.0f68f08461f9fp-1, 0x1.15673746be2a7p-1, 0x1.26a5b530ced4ep+0, -0x1.82c1714ef7b4dp-1, 0x1.32bd3c3611340p-1,
        -0x1.3353ae41b61cap-9, 0x1.191287c200c0fp+0, 0x1.8d2376fd8d5f0p-1, -0x1.181a1554fbdadp+0, -0x1.45867a02249d7p-2, 0x1.a6999f78d6ab7p-2,
        0x1.6fbab06a9676dp-2, -0x1.6a6e32e3821afp+0, 0x1.903855b1e33c8p-2, 0x1.71e61ead6a30fp-3, 0x1.95bfdf7e8038ap+0, 0x1.5f55b96ff8b66p-1,
        -0x1.d0c39ffd60e95p+0, -0x1.dc81ccf439f92p-1, -0x1.8fd940789613dp+3, 0x1.96cfe9b7bf1e9p+3, -0x1.ea9afe738dec4p-7, 0x1.6e37f2b594a1ep-2,
        -0x1.4ac0274c114a2p-19, 0x1.29c970f7b9e06p+1, 0x1.218ea473116f9p-1, -0x1.1cdf7a4e7ab75p+1, -0x1.36b042528ae75p+0, 0x1.854738a3b57c5p+2,
        -0x1.7a157eed45e92p+2, -0x1.90d3a253fd583p-6, 0x1.b0db4f468f309p-3, 0x1.3bc0a5cd03a95p-4, 0x1.a5c63ae2541d9p+0, 0x1.eed41b75a74c1p-3,
        -0x1.70852b4d8ba41p+0, -0x1.bbb9389b52008p-1, -0x1.5e0e27e0ef998p+1, 0x1.ad7952d234ebap+1, -0x1.0c81b8d244051p-3, 0x1.0c77ccc037931p+0,
        -0x1.27a1a0cf1800ap-2, 0x1.b5c1acde19fc3p+1, 0x1.25755bccaf70ap+0, -0x1.1eb6e0d23d4f1p-1, 0x1.c65f7ab9da81cp-2, 0x1.440f238972043p-3,
        -0x1.00039abf33871p+1, -0x1.24caf053ba923p-2, -0x1.1ec09734648bap-1, 0x1.1399582b3a407p-1, 0x1.fc83dbc23315dp+0, 0x1.61cdec877d376p-2,
        -0x1.51bde82d7b635p+0, -0x1.4b12612b94028p-1, 0x1.230e4da09cc32p-1, 0x1.067136a400fbbp+1, -0x1.65e5109070fbfp+1, 0x1.006cb966be7b0p+0,
        -0x1.7c8d9a31efe73p-7, 0x1.f28be2f7b17cep-1, 0x1.9ec8a6cd5ec30p-1, -0x1.18e7685985ad5p+0, -0x1.559bd7617b452p-2, 0x1.6ce4cff8d1379p-3,
        0x1.bbab10ba62670p+0, -0x1.60f96e158750cp+0, -0x1.7f0e835081f89p-3, 0x1.991a9e10f79f1p-3, 0x1.74c61d8622c45p+0, 0x1.5bbd6db438815p-1,
        -0x1.1ab59146e4c0ep+1, -0x1.3841355475a32p+0, -0x1.e31d6494d50ecp+2, 0x1.eb92b7fe08af0p+2, -0x1.49b93c4c368f6p-6, 0x1.737e5499b5485p-2,
        -0x1.860fa73622ab0p-19, 0x1.12d56b00ffda4p+1, 0x1.449ce4a7b4e55p-1, -0x1.f7a41e57d9dbbp+0, -0x1.e7d62611e2809p-1, 0x1.0afb549f94856p+2,
        -0x1.002e7f6f4be83p+2, -0x1.9fb5119a31442p-5, 0x1.43f7560d52ceep-3, 0x1.e4f99f12d544cp-5, 0x1.fb47c73eee526p+0, 0x1.a32045f0a5193p-4,
        -0x1.933d29563a9f4p+1, -0x1.18cb5bb384fd3p+1, -0x1.0211b1d92b7fep+1, 0x1.2fea465a57647p+1, -0x1.163e6037f915bp-4, 0x1.ecbd372d93b70p-1,
        -0x1.c18a5e93334e1p-3, 0x1.5e523f67f4dbep+1, 0x1.408d9f90539fcp+0, 0x1.e51413b33b2b5p-2, 0x1.11604189374bcp+0, -0x1.9b2e748791596p-4,
        -0x1.9116a8b8f14dbp+0, -0x1.379e9d0e991ffp+0, -0x1.b54f2a09bec5ap-2, 0x1.96542e557de0dp-2, 0x1.3bee807bbb624p+0, 0x1.3e0865294f84ap-2,
        -0x1.b4fc504816f00p+0, -0x1.ebe6a9eda4b3bp-1, 0x1.6d92b1480c085p-1, 0x1.fd9806f262889p+1, -0x1.c2be5109070fcp+1, 0x1.4302f72b45283p-1,
        0x1.a525435b746ffp-5, 0x1.7cad9ad85dfa8p-1, 0x1.9d6787ce95fabp-1, -0x1.03152f3c2dadcp+0, -0x1.5958b827fa1a1p-2, 0x1.a84167a95c854p-6,
        0x1.c4aa53fc00970p+0, -0x1.0f5b813016484p+0, -0x1.0a0d0c57fd171p-3, 0x1.6ea938730e149p-3, 0x1.174c8ffb8b264p+0, 0x1.5ff0faa97ee9fp-1,
        -0x1.74ce24bba12b6p+1, -0x1.ad72367e414e8p+0, -0x1.ebf63c31df762p+1, 0x1.fa2374794ea07p+1, -0x1.17b3a080e9748p-5, 0x1.2da8bd230b9dcp-2,
        -0x1.1ceed69d44f98p-18, 0x1.ef30b5aa71583p+0, 0x1.73a5dc9dfb283p-1, -0x1.914003254e6e2p+0, -0x1.a7eb80163ad4fp-1, 0x1.b0e1719f7f8cbp+0,
        -0x1.69cbee807bbb6p+0, -0x1.f265e389a7b41p-4, 0x1.2c59f5bfb5373p-4, 0x1.8e5b92cdcd7ddp-5, 0x1.0473365881a15p+1, -0x1.9d0132850d708p-5,
        -0x1.83c050bd87b57p+2, -0x1.c12db1e9f2778p+1, -0x1.43380cb6c7a7dp-1, -0x1.756ad0ae58c36p-5, 0x1.f95b055f3a782p-5, 0x1.a1746a3528000p-1,
        -0x1.59774256bca53p-3, 0x1.55c9ff92f2b67p+1, 0x1.5ce7685985ad5p+0, 0x1.58e09784ec637p+0, 0x1.f6e1734cfeb65p-1, -0x1.d932c625e99e9p-1,
        0x1.2b99c6e602fecp-1, -0x1.e5bd61f5be5dap+0, -0x1.bf32fb7fe8988p-6, 0x1.258d731aa9cf7p-2, 0x1.7614529d5bc60p-1, 0x1.1dea2b8264c9bp-2,
        -0x1.cf8f7985271bdp+0, -0x1.070b06c43f5f9p+0, 0x1.37506dd69d302p+0, 0x1.5149731098d47p+2, -0x1.f18e1932d6ecep+1, 0x1.fb59fdf83de9cp-5,
        0x1.c6979405dbe21p-6, 0x1.3013f9b208257p-3, 0x1.9b4d66bb1ffc2p-1, -0x1.f5dc50ce4ead1p-1, -0x1.59afa574992f1p-2, -0x1.33b1224c5b226p-2,
        0x1.62c0c62e4d1a6p+0, -0x1.5dedaec4a4096p-1, 0x1.dd6870acbb5f6p-5, 0x1.d08cb809c7292p-3, 0x1.07589efd86a90p+0, 0x1.5c06804cc179bp-1,
        -0x1.5862f5989df11p+0, -0x1.046108589415dp-1, -0x1.83541d8e86402p+2, 0x1.a6b19a415f45ep+2, -0x1.60514e7c39e25p-5, 0x1.e5e97650bf353p-2,
        0x1.affa4c3f7c4a6p-8, 0x1.4c2d9cf13ceeap+1, 0x1.00b2f3ddb2ce2p-1, -0x1.92d288ce703b0p+0, -0x1.6d3c86990bd52p-1, -0x1.abdd54da4ce81p+0,
        0x1.58baf102363b2p+1, -0x1.40aa87a880674p-4, 0x1.2a914cc3fdf13p-2, 0x1.263c9fee7263fp-6, 0x1.782d8c2a454dep+0, 0x1.f892b8d4c843dp-2,
        -0x1.037f8ca8198f2p+0, -0x1.6298387089d5dp-3, 0x1.058ee28672757p+1, -0x1.75b691212513bp+1, -0x1.a21f5f40d8376p-4, 0x1.17f12cfe65cc1p-1,
        -0x1.4b13ffe72b72dp-5, 0x1.76a7ce0fc2ebap+2, 0x1.0dedff4c7bd99p-1, -0x1.2c563ed0f6274p+0, -0x1.95fbc9399a558p-2, 0x1.18e5e679463d0p+0,
        0x1.828d972cd7cf6p+0, -0x1.2297c2ffc470ep-1, 0x1.f6935180fc13ep-1, 0x1.1d2d34c17db94p-4, -0x1.add9d3458cd21p+1, 0x1.b48b0de59bd0bp-2,
        -0x1.00e5d5b24e9c4p+0, -0x1.ccc327319d310p-4, 0x1.07d82773e24ffp+0, -0x1.12486c805bdafp-1, 0x1.390c0e2b3bedfp-1, 0x1.4d7fcabb7a94fp-3,
        -0x1.d3110ef109980p-5, 0x1.22a1cef240faap+2, 0x1.9df3a8d9a87d6p-1, -0x1.126be7afa7222p+0, -0x1.40f9aa7b692cfp-3, 0x1.fc0f202e73b0dp-1,
        0x1.2a6d2674080fap-3, -0x1.2f8bc9cd3e0bdp+2, 0x1.74c92146a1a50p-1, 0x1.15505ebd24b92p-4, 0x1.f5ab9f559b3d0p+1, 0x1.fff3a72c2953bp-2,
        -0x1.66653868fd19ap+0, -0x1.1b92de94756d7p-1, -0x1.beebe596c82e0p+2, 0x1.e0e4d1a650614p+2, -0x1.131f1bfa0696dp-5, 0x1.7780e99f6b6abp-2,
        0x1.7bba4b14fc3b8p-7, 0x1.3ff583a53b8e5p+1, 0x1.1ea524e816d53p-1, -0x1.9a53a81dc0db2p+0, -0x1.913179f58f63bp-1, 0x1.3344806290eedp+0,
        -0x1.29d6adf71eaffp-3, -0x1.30696721cd2f5p-4, 0x1.13298a3d05441p-1, 0x1.f25cba7c4e6b6p-11, 0x1.189e6687f455ap+0, 0x1.bfa8dd037bb58p-3,
        -0x1.eade94756d6a6p-1, -0x1.f6821d262b8ddp-5, 0x1.c9878316a0557p-3, -0x1.9f821af7d30adp-1, -0x1.e00ff0380be01p-3, 0x1.9d72515633e94p-3,
        -0x1.576f930adf2c2p-5, 0x1.95374794ea077p+2, 0x1.5a84ad794a6ecp+0, -0x1.2ab5807fed203p+0, -0x1.9f85a84b0d449p-2, 0x1.761a0cf1800a8p+0,
        0x1.442316857d82ep-2, -0x1.4c60384efbe69p-2, 0x1.3306d50657321p+0, 0x1.c2ac174a9f608p-4, -0x1.5d1a8ef77f280p+1, 0x1.b49dc17179eadp-5,
        -0x1.05eefe4ffc979p+0, -0x1.14d0643102009p-3, 0x1.fd254965a49f8p-1, 0x1.589c8404b1eb7p-6, -0x1.3aebb341e14bep+1, 0x1.509905dc1e34bp-8,
        -0x1.af8cf093d158ap-5, 0x1.0639192641b33p+2, 0x1.e0b55d447eb51p-1, -0x1.1248f96e15875p+0, -0x1.6195d9f1787dcp-3, 0x1.0c87ebf22c01ep+0,
        -0x1.580b03ea1a658p-9, -0x1.3f8f57f737da6p+2, 0x1.53057ec501fd3p-1, 0x1.3f912d0e80f73p-4, 0x1.9d26e978d4fdfp+1, 0x1.12996312f4cf5p-1,
        -0x1.5cdb6a1e81cb4p+0, -0x1.0d2b7c858c9c6p-1, -0x1.a80aa64c2f838p+3, 0x1.b7e297396d091p+3, -0x1.4312ef70e69d0p-6, 0x1.caca727f795cep-2,
        -0x1.016549014ba23p-20, 0x1.56fa615a8deb1p+1, 0x1.202e4811e7891p-1, -0x1.d310342aa9f7bp+0, -0x1.f9be2b4959e62p-1, 0x1.28636f3b213e4p+2,
        -0x1.d0b4e9813879cp+1, -0x1.638f36694898fp-5, 0x1.90bcbe61cffebp-2, 0x1.17d4981d42b10p-5, 0x1.e612839042d8cp-2, 0x1.9e438235cfc5ap-3,
        -0x1.497c54e534a2ap-1, 0x1.4dc6774835f9bp-3, -0x1.73bca1059ea57p+0, 0x1.9b1293807ae4ap-1, -0x1.89aad14f68730p-4, 0x1.b4f398e970718p-2,
        -0x1.a34168801c1a1p-4, 0x1.a9bc1acde19fcp+2, 0x1.67f359ff4fd6dp+0, -0x1.66788db0574b4p+0, -0x1.07b1290257c91p-1, 0x1.c0842fa509396p+0,
        -0x1.5c1b7c5d48b07p-3, -0x1.5d5a2c9c403d0p-2, 0x1.b17042883acc8p-1, 0x1.b39ffd60e94eep-3, -0x1.1e344c37e6f72p+1, 0x1.83554f67c7399p-5,
        -0x1.cf18de1d5728ep-1, -0x1.46d70c6bc926dp-4, 0x1.a8dd2509a4c47p-1, -0x1.cb23094477535p-5, -0x1.6f0af5fd47beep+0, 0x1.9e6a692a66051p-4,
        -0x1.25e90841c2ee0p-4, 0x1.0f8e8a71de69bp+2, 0x1.eaea2e06a3883p-1, -0x1.1d992428d434ap+0, -0x1.b7e90ff972474p-3, 0x1.1becbb7f9d6f1p+0,
        0x1.1081ff4920db4p-2, -0x1.4084e3ffef391p+2, 0x1.444086d8ccb55p-1, 0x1.7be4778e56f05p-4, 0x1.3f4cb9ecf6380p+1, 0x1.2d9a04f964049p-1,
        -0x1.63bd8be7296f6p+0, -0x1.1db0ae8914e71p-1, -0x1.4e7928e0c9d9dp+3, 0x1.5d8ca8198f1d4p+3, -0x1.760265b5e7581p-6, 0x1.9f233fa028ffdp-2,
        0x1.6c959948aaad8p-9, 0x1.4a0bc382a12f9p+1, 0x1.131521d034606p-1, -0x1.e4d36b4c7f349p+0, -0x1.1dba2be0589adp+0, 0x1.0e475e6362a5ep+1,
        -0x1.c14dd06d6b3d6p-1, -0x1.ce0aafb15e067p-5, 0x1.14797d9a5f923p-1, 0x1.3c1ae35b2ea4ep-6, -0x1.c9919ece61cd5p-5, 0x1.25edddbe8c983p-2,
        -0x1.6733185b40987p-1, 0x1.81f36fcec4f49p-3, -0x1.54061efdf208cp-3, -0x1.c1d6890e311b3p-1, -0x1.c043e282ec83fp-5, 0x1.6e272507f7454p-3,
        -0x1.97ea5218d1882p-4, 0x1.cd42fa5093965p+2, 0x1.47269df97aaacp+0, -0x1.4771758e21965p+0, -0x1.eae8ac266417dp-2, 0x1.ceb63fc28daebp-1,
        0x1.3ebd8cbde9044p-1, -0x1.5186338b47c74p-1, 0x1.e515b72169dd1p-1, 0x1.028a67cd6eb34p-2, -0x1.3e2a0a958537ep+1, 0x1.a3ec105ef2d4ap-3,
        -0x1.f2e755e50ee2fp-1, -0x1.9579339d914afp-4, 0x1.e5197a24894c4p-1, -0x1.03c0782ab408bp-2, 0x1.13fd7866432afp-1, -0x1.5abf1350bfb61p-4,
        -0x1.0145baca40d66p-5, 0x1.20ca3a4b5568fp+2, 0x1.b4c4fcf4b2c4ep-1, -0x1.17e02645e4e6ap+0, -0x1.b1460e014a82ep-3, 0x1.f9b2306954577p-1,
        0x1.347b7fa82bd8ap-4, -0x1.403bc4d22c882p+2, 0x1.580a9de8b3b32p-1, 0x1.c75a16cccb1f5p-4, 0x1.34c7da1ec4e72p+1, 0x1.4bed882e374afp-1,
        -0x1.6913c68661ae7p+0, -0x1.2e597693db13bp-1, -0x1.4bb4cc2507208p+5, 0x1.4f3866e43aa7ap+5, -0x1.6f7ce9cf55d7ep-8, 0x1.c66c241588fe4p-2,
        -0x1.0582347ac9383p-19, 0x1.3f95464dc22abp+1, 0x1.01a28d5e21f44p-1, -0x1.d137d1fe64f55p+0, -0x1.f83e3193f6c27p-1, 0x1.5c8ca8198f1d4p+3,
        -0x1.48f822bbecaacp+3, -0x1.9052482156e7cp-7, 0x1.53a95fe03a67ep-2, 0x1.9e853101d5982p-5, 0x1.32cd29131ec0bp+0, 0x1.c7a0803da8014p-2,
        -0x1.c8bb3926923b0p-1, -0x1.69ea1ec237f36p-4, -0x1.0e48b65237048p+1, 0x1.0ab35f3d7d391p+1, -0x1.ee136e71cda2bp-7, 0x1.661214d57a1a8p-1,
        -0x1.9713fde3c60d9p-3, 0x1.32c957cd466f5p+2, 0x1.1294ff0025bfbp+0, -0x1.0c73365881a15p+0, -0x1.c6fe718a86d72p-4, 0x1.1676427c7c526p-1,
        -0x1.5769dec0eb174p-1, -0x1.75d5b24e9c454p-3, 0x1.d884d40fb72d3p-3, 0x1.9f5b52362db97p-2, 0x1.e30caa326e115p+0, 0x1.6e8c6fe56b294p-2,
        -0x1.181eff9f87f02p+0, -0x1.3be04478d5d4bp-2, 0x1.f2aad1d041cc5p-1, 0x1.96bf444e0daa1p-2, 0x1.3595d6967a2a7p-3, 0x1.1d837641a5bccp-2,
        -0x1.0131f9774fc2bp-4, 0x1.ddcf4623d0bfap+0, 0x1.995ab989f9e96p-1, -0x1.14026cc1ca3a5p+0, -0x1.bdaf65b3b8ff9p-3, 0x1.16b8b69552e30p+0,
        0x1.bb54f6d259d48p-2, -0x1.9ad0917d6b65bp+1, 0x1.ac46e8f29d40fp-1, 0x1.3af93d6e1f985p-4, 0x1.f17460242d05fp+0, 0x1.6e1c8a7a41e58p-1,
        -0x1.74b252ce032dbp+0, -0x1.43b41545e2626p-1, -0x1.02ed1e108c3f4p+4, 0x1.090053e2d6239p+4, -0x1.a3a0c40552fb2p-7, 0x1.a6f2e20a4bb36p-2,
        -0x1.e67e496c5a525p-21, 0x1.3b0edc3bd5992p+1, 0x1.102cc2d6a9c56p-1, -0x1.1c72b884406c0p+1, -0x1.3bbd3804534bdp+0, -0x1.7477dd872f33dp+0,
        0x1.f51a437824d4dp+0, -0x1.1b88bcd283c5fp-6, 0x1.ef4ed7d467cbcp-3, 0x1.288fa650b727ap-4, 0x1.0fdb3bfb58d15p+0, 0x1.42675b58ec2a6p-2,
        -0x1.d081a80b4c646p-2, 0x1.2a743a647fdc6p-3, 0x1.3df18c9fb6135p+1, -0x1.1f4d6a161e4f7p+1, -0x1.785246c9bdf9ap-5, 0x1.cb2466e795a5fp-1,
        -0x1.15cc715d3a6dcp-2, 0x1.2edb6a1e81cb4p+2, 0x1.3057c0b135979p+0, -0x1.46fff36ac6477p+0, -0x1.a306954577029p-3, -0x1.3aceee0f3cb3ep+0,
        0x1.9745613320becp-2, -0x1.c471715c63ae2p-3, 0x1.ee3e1bc481a4bp-5, 0x1.0db4e3a1fb67fp-1, 0x1.44aa3ad18d25fp+1, 0x1.1a956a5ff02aap-2,
        -0x1.07a322af57710p+0, -0x1.3122cbdce2c48p-2, 0x1.bfa2b74f8d061p-1, 0x1.09a75cd0bb6edp+0, 0x1.14885aacf4c03p-3, 0x1.a05e36ecfc174p-2,
        -0x1.19e1b089a0275p-3, 0x1.8031593e5fb72p+0, 0x1.bc3f3aa8727a7p-1, -0x1.188f32378ab0dp+0, -0x1.c4f8b588e368fp-3, 0x1.dd36c58eeae9fp-1,
        0x1.6ece342affddfp-4, -0x1.1d06fef7c243ep+0, 0x1.94fcc913daa85p-1, 0x1.1d75c72c79db9p-3, 0x1.07508f648c719p+1, 0x1.5706d1ab58decp-1,
        -0x1.92638433d6c72p+0, -0x1.7e46fb67140b5p-1, -0x1.885714b9cb685p+3, 0x1.951e4f765fd8bp+3, -0x1.f0227cd797003p-7, 0x1.74b351d183ebbp-2,
        -0x1.501ea56803af0p-19, 0x1.1a2b8c75c4a84p+1, 0x1.1801747446230p-1, -0x1.1e21858bc59b8p+1, -0x1.5f164c729f59dp+0, 0x1.c9ba1b1960fa1p+0,
        -0x1.12ef5ec80c73bp+0, -0x1.9a2da8afb7125p-6, 0x1.b701896cfbabep-3, 0x1.3b888f3034255p-4, 0x1.0a9b9013deda1p-1, 0x1.15f20f7c74c5ap-2,
        -0x1.6391453741b5bp-1, -0x1.28adc9267a124p-4, -0x1.3d1640b425362p-1, 0x1.e9da597d49d7cp-1, -0x1.02c0948532af5p-4, 0x1.c6bbb39fd51d0p-1,
        -0x1.1d0290d3f83a4p-2, 0x1.0e5ebb7739f34p+2, 0x1.315b78cc9a77ep+0, -0x1.2225e99e94ab2p+0, -0x1.91e5ab400a313p-4, 0x1.d9a52fcfd1641p-3,
        -0x1.19bff04577d95p+0, -0x1.76482cbf7bab7p-2, 0x1.295fdbeee4e0dp-9, 0x1.03cea00ba3a23p-1, 0x1.833061c79b34ap+0, 0x1.44281f02fa864p-2,
        -0x1.0e9ae4f3343fap+0, -0x1.5eb2ff9c2cf1dp-2, 0x1.e84908878dfe6p-1, 0x1.08b86b15f88fdp+0, 0x1.485c4d07f08f5p-1, 0x1.dd552ad4bfe05p-4,
        -0x1.5c01b38959db7p-5, 0x1.97c1eff9f87f0p+0, 0x1.933f24023dc7ep-1, -0x1.18c100e6afccep+0, -0x1.191a46d323282p-2, 0x1.13f290abb44e5p+0,
        -0x1.ba3dc11031faap-11, -0x1.dba4723aafff3p+1, 0x1.0a21ea35935fcp-1, 0x1.dfd537d559635p-4, 0x1.3ca643cc07aafp+0, 0x1.62100cbd7da47p-1,
        -0x1.b62cecc814d72p+0, -0x1.ce05d02399624p-1, -0x1.3993836a832bap+3, 0x1.470d844d013a9p+3, -0x1.17e975fad8f9bp-6, 0x1.52efb2aae2974p-2,
        -0x1.b303b9d9eee6bp-19, 0x1.eeaae297396d1p+0, 0x1.2b3929ed3953ep-1, -0x1.2d0c4588a04d1p+1, -0x1.5723dd54da4cfp+0, 0x1.951e53a81dc0ep+2,
        -0x1.8377036c9c0a9p+2, -0x1.d1f07822a6732p-6, 0x1.d6b129d9175dfp-3, 0x1.3b50de94cb53ap-4, 0x1.1c1bda5119ce0p+0, 0x1.7d94a89910ddap-3,
        -0x1.242d27807789ap+0, -0x1.55853e98c2034p-1, -0x1.a19dece571088p+1, 0x1.234c1ebc83a97p+2, -0x1.60de342850ac1p-4, 0x1.9c9250cffc2c3p-1,
        -0x1.1dcdba3296554p-2, 0x1.8ac9b845564b6p+1, 0x1.3c944ed6fda83p+0, -0x1.97118a6bff2cap-1, 0x1.fdec0eb173aafp-3, 0x1.fe46e7451e174p-1,
        -0x1.b2247021d10b2p+1, -0x1.7277fa0ca0f83p-1, -0x1.b977fe3e5ee06p-3, 0x1.067c25148c7f0p-1, 0x1.73cb5fe542e55p+0, 0x1.27332fd834dfep-2,
        -0x1.2eaa7ded6ba8cp+0, -0x1.09db7358bd307p-1, 0x1.ef412c1a3a3dfp-1, 0x1.8bb4916ca46e1p+1, -0x1.0c5ad106ee30dp+2, 0x1.9eded4364d99ep-2,
        -0x1.d39fea968c490p-5, 0x1.e099a7dc527bdp-1, 0x1.a44ac017b2a43p-1, -0x1.14a0d349be8ffp+0, -0x1.2adec36f55f93p-2, 0x1.e65d72a1de0bcp-1,
        0x1.6d94185058ddep+1, -0x1.20c4d65e46067p+1, 0x1.c3760bf5d7881p-7, 0x1.9ee3bb25db5bep-4, 0x1.f17bf6f163851p-1, 0x1.5dd63886594afp-1,
        -0x1.f6fbe33acd5b7p+0, -0x1.29a38fbca105ap+0, -0x1.84c87db2b3461p+2, 0x1.9fdbe7f2c300ap+2, -0x1.a945df0761f41p-6, 0x1.4a07555ed725fp-2,
        -0x1.b04c48edb447bp-19, 0x1.af968d759ee89p+0, 0x1.4ce12117a7bc7p-1, -0x1.2d1550ca1cef2p+1, -0x1.3314fce746cb9p+0, 0x1.0fe56473471f8p+2,
        -0x1.f040639d5e4a4p+1, -0x1.1814d1c935e97p-4, 0x1.695a00fd56019p-3, 0x1.c3c5f2bdf81dbp-5, 0x1.71572580c3090p+0, 0x1.1de225fa658c5p-4,
        -0x1.47b62c77574f7p+1, -0x1.e23305100a394p+0, -0x1.eaae5bc87db2bp+0, 0x1.4cabd5dc40075p+1, -0x1.84b0df058981dp-6, 0x1.b0428ef0c92b5p-1,
        -0x1.a68689f25ca95p-3, 0x1.2e1294573a798p+1, 0x1.49afc04c8bc9dp+0, 0x1.2a3b7d599cff5p-4, 0x1.912c9660fff52p-1, 0x1.1ac6f5f336c3ep-3,
        -0x1.0864ece9a2c67p+1, -0x1.b25785f8d2e51p+0, -0x1.d48329eb8bd4bp-2, 0x1.8937669e9a8a6p-2, 0x1.e12117a7bc721p-1, 0x1.3dd6fb23f82cdp-2,
        -0x1.71c7368ad6883p+0, -0x1.884d58786719fp-1, 0x1.5d35daad60200p+0, 0x1.3b88ebcc6c54cp+2, -0x1.1d27f5e84f095p+2, 0x1.58dafebeb7605p-1,
        -0x1.099daff61ecd1p-8, 0x1.471554251b428p-2, 0x1.918f3b71c6160p-1, -0x1.0a278d0cc35cep+0, -0x1.44c609642cd04p-2, 0x1.758d1526d8b1ep-1,
        0x1.682c1b10fd7e4p+1, -0x1.8facc4ef88b97p+0, -0x1.a6bcfc7531048p-2, 0x1.9b4ca7787f6dap-4, 0x1.54aa3c7f0c4fap-1, 0x1.6563e2fe67799p-1,
        -0x1.7ffd36f7e3d1dp+1, -0x1.b8c3f3e0370cep+0, -0x1.32f9c1f85d745p+2, 0x1.41669ced0b30bp+2, -0x1.626d4801f7510p-6, 0x1.52dc3f3097778p-2,
        -0x1.0fe976722502ap-18, 0x1.a53d20f2beceep+0, 0x1.6dde9c0229a5fp-1, -0x1.ac545846e8f2ap+0, -0x1.0e81a9b8cb8e1p+0, 0x1.9ad99cbee807cp+1,
        -0x1.4793708aac96dp+1, -0x1.3169a4b454dbdp-4, 0x1.fd235168d3532p-5, 0x1.6e22a2c237479p-5, 0x1.3e25529fe004bp+0, -0x1.02f6bfe55dbd5p-6,
        -0x1.71a161e4f7660p+2, -0x1.9eae7d566cf42p+1, -0x1.5b3f20a73f749p+0, 0x1.199652bd3c361p+0, -0x1.85049997c1275p-4, 0x1.6ca3d70a3d70ap-1,
        -0x1.53520733d0e7ep-3, 0x1.46d5ae1cde5d2p+1, 0x1.49462c343b70fp+0, 0x1.3deb2074ea8dap+0, 0x1.55910a7edf033p-1, -0x1.a9933adac7615p-2,
        -0x1.a23292fa4327ap-1, -0x1.09ae4f3343fa3p+0, 0x1.e76de83ae75cap-5, 0x1.3ef6654c8af31p-2, 0x1.48671334902a8p-1, 0x1.789388de60730p-2,
        -0x1.948323358f2e0p+0, -0x1.920a4f0e5b0c9p-1, 0x1.bfe3c105186dbp+0, 0x1.7f3b3a68b19a4p+2, -0x1.44cefaa4766c7p+2, -0x1.80846f65e968ep-5,
        -0x1.a2587f9defea9p-5, -0x1.f380dc33721d5p-1, 0x1.7ceec61bd8a3ap-1, -0x1.f2534a29efbd9p-1, -0x1.8d2b03b9c8e41p-3, 0x1.15706e272507fp-2,
        0x1.5a5d8d79d0a67p+0, -0x1.ceddb3a4dd9a8p-1, 0x1.538e659187daep-8, 0x1.d78a024ce15a2p-3, 0x1.81a9fbe76c8b4p+0, 0x1.5e37af99b61f1p-1,
    },
    {
        -0x1.414c660a20147p+0, -0x1.6685122318330p-2, -0x1.7cfa97e132b56p+2, 0x1.a1e6fb4c3c18bp+2, -0x1.04a07e0f4f7e4p-4, 0x1.498b786ea6a6dp-1,
        0x1.fb98115943be2p-8, 0x1.d4268900c521ep+1, 0x1.10dd2f1a9fbe7p-1, -0x1.58512231832fdp+0, -0x1.bf10ecb74ddf8p-2, -0x1.c03efae7924afp+0,
        0x1.21a81dc0db270p+1, -0x1.ae12b28a2b679p-4, 0x1.80706847e7f62p-2, 0x1.b2120b704b978p-5, 0x1.b3909f1f14984p+1, 0x1.8cb896b4e2cb4p-2,
        -0x1.12ca793576039p+0, -0x1.1dbfceb78897fp-3, 0x1.6b6473471f794p+1, -0x1.69e5753a3ec03p+1, -0x1.8173b85e80bedp-3, 0x1.0de9d0e991ff7p+0,
        -0x1.6faba45e18ba1p-4, 0x1.66b4f1e4b44a2p+2, 0x1.591d3671ac14cp-1, -0x1.2f07af20ea5b5p+0, -0x1.9ad0b66658fa7p-2, 0x1.78c47a17f4129p-1,
        0x1.7abc5154866a1p+0, -0x1.7426f10591398p-1, 0x1.224db163baba8p+0, 0x1.edf42f1165831p-4, -0x1.0ee8fb00bcbe6p+2, 0x1.0f829068986fdp+0,
        -0x1.04c76d117b528p+0, -0x1.5eb125d24c938p-4, 0x1.07bddfc9ff92fp+0, -0x1.c8d8b6e5dabadp-2, 0x1.937c2e4ec7e43p-2, 0x1.386af46aa087dp+0,
        -0x1.1cecf058c30fbp-3, 0x1.7165f0f5a1017p+2, 0x1.201c92ddbdb5ep-1, -0x1.1480303c07ee1p+0, -0x1.65bd00a6eeecbp-3, 0x1.2cc282c6ef3d4p+0,
        0x1.809784ec636b1p-4, -0x1.392a172abef07p+2, 0x1.2999ed7c6fbd2p+0, 0x1.402f80204bcfep-3, 0x1.4dab9f559b3d0p+1, 0x1.ffffbce4217d3p-2,
        -0x1.44b7d41743e96p+0, -0x1.803f91e646f15p-2, -0x1.10215336deb96p+3, 0x1.20ac2bd7f51f0p+3, -0x1.4f4450bcdbe8fp-5, 0x1.4f90214ad362fp-1,
        0x1.1a09fb703d18bp-7, 0x1.b8d983947496bp+1, 0x1.1ebd5dc400757p-1, -0x1.75b4245f5ad97p+0, -0x1.2d3345a7a9fd9p-1, 0x1.ccfc9363f572ep+0,
        -0x1.ef55ca36f0571p-1, -0x1.5454482bbdc90p-4, 0x1.c8058eb53a091p-2, 0x1.4ecb29b484569p-5, 0x1.da9e4d5d80e49p+0, 0x1.20a9bcfd4bf0ap-2,
        -0x1.bc6e4557f8e56p-1, 0x1.d684208b90c26p-4, 0x1.43bd090a6abd1p-2, -0x1.865de15ca6ca0p+0, -0x1.896d599fae869p-3, 0x1.4c9c4a4e01eb9p-1,
        0x1.cfb7792db24d9p-12, 0x1.07b877ab32485p+3, 0x1.f6da3dce97a82p-1, -0x1.47063e07a28bbp+0, -0x1.d1ef0f16f4385p-2, 0x1.16b3cc4ac6cdbp+0,
        0x1.8d681ecd4aa11p+0, -0x1.3ca4b7dacd409p-1, 0x1.62fc9bc771434p+0, 0x1.a7fdc5931ca7dp-4, -0x1.aa6412cf0f9d3p+1, 0x1.0c16e5f592bebp-1,
        -0x1.fe33e2859bb5dp-1, -0x1.92c155cb38a31p-4, 0x1.f2ff1cab31719p-1, -0x1.d33b8ff906e78p-1, -0x1.7dce9e5e24788p-1, 0x1.d280501c7805dp-1,
        -0x1.1fd38d056193cp-4, 0x1.2ade7a743a648p+2, 0x1.7dbe787633630p-1, -0x1.155ce9e5e2479p+0, -0x1.595e75d71cb1ep-3, 0x1.00f440af1cb8ap+0,
        0x1.a25b45a0f400fp-2, -0x1.2e6b6177ea1c7p+2, 0x1.1cd2c386d2ed8p+0, 0x1.7bf401c4fc1dfp-3, 0x1.84e392e1ef73cp+1, 0x1.31a0dfdef8488p-1,
        -0x1.4a69ced0b30b6p+0, -0x1.8f7a842a9c8bcp-2, -0x1.30a9888f861a6p+3, 0x1.3a84ccee5abc1p+3, -0x1.0262ebdd8932ap-5, 0x1.3017c6c6228eap-1,
        0x1.b8363cd2ef25cp-6, 0x1.ce63065f9591dp+1, 0x1.072d509b23069p-1, -0x1.88f5e41d4b6a6p+0, -0x1.555fc8bd73937p-1, 0x1.c03a01d973fa2p-6,
        0x1.e28169f7eb5e9p-1, -0x1.5372027bdb42bp-4, 0x1.5ae1a8fce3ebdp-1, 0x1.2be03ed5b9ec8p-8, 0x1.6e9de8b3b3205p+0, 0x1.8c8909289dae0p-2,
        -0x1.94a39093609a7p-1, 0x1.40312d9f757bbp-3, -0x1.9e38c2bf2cd12p-3, -0x1.06d3d859c8c93p+0, 0x1.29022664b2760p-7, 0x1.93aa07a5e6aefp-2,
        -0x1.96f8d5695380bp-7, 0x1.feb8bef8ceb35p+2, 0x1.10f1e4b44a1f1p+0, -0x1.47691212513b6p+0, -0x1.7a5aee631f8a1p-2, 0x1.9f52e14e64112p-1,
        0x1.ff4934fd37ceap-2, -0x1.18c60cbf2b23ap+0, 0x1.02432441fea81p+0, 0x1.2b1b8745033f5p-2, -0x1.767cccda38c62p-1, 0x1.45931ca7d6734p-2,
        -0x1.01b4edb2f661fp+0, -0x1.371c53f39d1b3p-3, 0x1.c14346a6ad7e5p-1, -0x1.87056aa30c092p-3, 0x1.e0cacd184c272p+1, 0x1.dcc47006f9188p-1,
        -0x1.7e0d293355171p-4, 0x1.bff7b5aea3162p+1, 0x1.b704c6385e156p-1, -0x1.16411c2a02321p+0, -0x1.6b772c8747878p-3, 0x1.cc3cef7497819p-1,
        0x1.c58c2b9ce6d61p-5, -0x1.bcad256798959p+1, 0x1.f286a16f50f0bp-1, 0x1.dc5238b1f8353p-3, 0x1.679b4dcebfec1p+1, 0x1.3fd1e032045f1p-1,
        -0x1.58b8e086bdf4cp+0, -0x1.c7cf87923018dp-2, -0x1.7bb497b7414a5p+4, 0x1.816f156191149p+4, -0x1.917eedf1b58f7p-7, 0x1.24e4a0fee8a8dp-1,
        0x1.0c1a09ec67f2bp-6, 0x1.a4fc8b0079a28p+1, 0x1.0559ba86792b6p-1, -0x1.9b78feef5ec81p+0, -0x1.7bb7b6bb12902p-1, -0x1.0bf1b9ec1f787p-1,
        0x1.2b51ac9afe1dap+0, -0x1.812c2fb3cccbap-6, 0x1.fa27bc06abebbp-2, 0x1.2257e94b07bb3p-5, 0x1.a8db6a1e81cb4p+0, 0x1.957b0559dc147p-2,
        -0x1.a6de0e3db064bp-1, 0x1.7d29ac20dac10p-4, 0x1.375104d551d69p+2, -0x1.6579702e6644ep+2, -0x1.6acafa0ecf50bp-5, 0x1.8212bff624b4fp-1,
        -0x1.b2621d2b89f18p-4, 0x1.a31f3a57eaa2ap+2, 0x1.23548ecd8dbcfp+0, -0x1.34583621fafc9p+0, -0x1.0c58eeae9ee46p-2, -0x1.5191c4b90214bp+1,
        0x1.8756c0d6f544cp+1, -0x1.f68b7797e711fp-4, 0x1.21af8df7a4e7bp-1, 0x1.c74ff1afdb248p-2, 0x1.230f9d2bf5515p+0, 0x1.270dc768dfbd7p-2,
        -0x1.0924d099e0e73p+0, -0x1.b1711947cfa27p-3, 0x1.49e4712e40853p+0, -0x1.889e419f06c0ep-2, -0x1.84a16a4873366p-4, 0x1.7b22c37966f43p-1,
        -0x1.0bd59116933f6p-4, 0x1.2b1ec918e325dp+1, 0x1.b8ef99806f263p-1, -0x1.1683a109d0636p+0, -0x1.7938807a0de31p-3, 0x1.cbf4b6f6a1b27p-2,
        0x1.5a6a36d57f22fp-3, 0x1.a2d8f8543a140p-4, 0x1.d73182590b341p-1, 0x1.2ba24539c5f47p-2, 0x1.6c17c1bda511ap+1, 0x1.4a5fc7e6b3feap-1,
        -0x1.61bc77143393bp+0, -0x1.f7335ed21d6eap-2, -0x1.811eb313be22ep+5, 0x1.8302be8bc169cp+5, -0x1.5b148e2c7e0d5p-8, 0x1.1d44318838484p-1,
        0x1.0e2d7fbffeb32p-6, 0x1.9a088509bf9c6p+1, 0x1.02760ccc971cep-1, -0x1.c6b239a38fbcap+0, -0x1.d866ab2fc412fp-1, 0x1.bcb11c6d1e109p+3,
        -0x1.9d98c7e28240bp+3, -0x1.e4ff5e1990cacp-7, 0x1.03c0dcd481ccfp-1, 0x1.77ac395967fb4p-5, 0x1.7a1f5f40d8376p-1, 0x1.b65ce259260c0p-2,
        -0x1.ad27de6b5ac1fp-1, 0x1.f78705425f202p-4, -0x1.af6d6dc1a47aap+1, 0x1.d3549f94855dap+0, -0x1.3ec67bf236354p-7, 0x1.b6ef18512f9d8p-1,
        -0x1.7bf719a770f2bp-3, 0x1.de310129cbab6p+2, 0x1.2218bd66277c4p+0, -0x1.200cb6c7a7c9ep+0, -0x1.0f0e4034a375cp-2, 0x1.63734eac357d9p-1,
        0x1.639c304ccee5bp+0, -0x1.c5eda80ea762bp-3, 0x1.15cee17a02fb6p-3, 0x1.299d6d63b0a98p-1, -0x1.03c829cfdd228p-1, 0x1.11f85d744f5d3p-2,
        -0x1.185b5b70691eap+0, -0x1.f42a08e8060e3p-3, 0x1.ea42579364cc3p-2, -0x1.5a9dc725c3deep+1, 0x1.39d63f3c55f1ap-1, 0x1.714efe6ad48a3p-1,
        -0x1.ee537a7b713a8p-5, 0x1.663be6601bc99p+1, 0x1.c1e7c57697361p-1, -0x1.0fe07a28bb0a3p+0, -0x1.69890851de192p-3, 0x1.15b41a4e5fdf6p-1,
        0x1.e43c968943e10p+1, -0x1.40734f82f5126p+2, 0x1.79aaa0521a7f0p-1, 0x1.36b0b7c3504c5p-2, 0x1.5de06961c3697p+1, 0x1.4f9e9d0e991ffp-1,
        -0x1.63e846a5d6becp+0, -0x1.097f0b78da067p-1, -0x1.04eb26bf8769fp+4, 0x1.08a84dfce3151p+4, -0x1.eb4218535df60p-7, 0x1.21e22cb062330p-1,
        0x1.dbf838e148040p-7, 0x1.85e931876188bp+1, 0x1.015df6555c52ep-1, -0x1.ef90a7829068ap+0, -0x1.fd9bbfe486fdbp-1, -0x1.7bb7a5f41aef7p+0,
        0x1.e9eb313be22e6p+0, -0x1.9c93491d80438p-6, 0x1.d65bbb11b965ep-2, 0x1.5f13e7129e3d4p-5, 0x1.72ccc46950fc7p+0, 0x1.cdc0db2702a35p-2,
        -0x1.826cfe301c278p-1, 0x1.a881df12ca880p-6, 0x1.3d8140dd3fe19p+1, -0x1.22cb7d41743e9p+1, -0x1.aede39dc9aa03p-5, 0x1.cce333409f2c8p-1,
        -0x1.9eb79603e2e39p-3, 0x1.3d53005814941p+2, 0x1.0974e65bea0bap+0, -0x1.284662bae03b4p+0, -0x1.eb01358a25885p-4, -0x1.70c9752977c89p+0,
        0x1.3a71e51fa9e97p-2, -0x1.723117d0005dfp-3, 0x1.4c885eb3bf8aap-5, 0x1.3df61fac6db1bp-1, 0x1.36856605ee569p+1, 0x1.88054b995b864p-2,
        -0x1.10c8eef1bac2ep+0, -0x1.417f2650cca13p-2, 0x1.249fa8a753968p-1, 0x1.9c5a4194f5c5fp-1, 0x1.1df9b05aa63ecp-3, 0x1.9a99eca5b0285p-2,
        0x1.744feaf14777ep-8, 0x1.5aa098915bdd7p+0, 0x1.92809d495182bp-1, -0x1.18919ef954eb1p+0, -0x1.be34fc610f0e9p-3, 0x1.df63aefc016dcp-2,
        0x1.fa0b2928ee35dp-4, -0x1.15a93293d102cp+0, 0x1.01a708ede54b5p+0, 0x1.1a14346a6ad7ep-2, 0x1.1eabbcb1cc964p+1, 0x1.6416773aca007p-1,
        -0x1.7401a36e2eb1cp+0, -0x1.287a3627037a1p-1, -0x1.8e06b7aa25d8dp+3, 0x1.944bc6a7ef9dbp+3, -0x1.361d1d722bc18p-6, 0x1.fdde233665edap-2,
        0x1.537181a281f59p-7, 0x1.7dc886162f167p+1, 0x1.02e15bd00a6efp-1, -0x1.eceebf65dbfcfp+0, -0x1.02cc2d6a9c561p+0, 0x1.838a2a90cd424p+0,
        -0x1.d80eb829a7993p-1, -0x1.3567dbb16c1e3p-5, 0x1.e0870e7c9a855p-2, 0x1.4e7b32d138975p-5, 0x1.4db1d92b7fe09p+0, 0x1.b2b40f66a5508p-2,
        -0x1.226234a87e38fp+0, -0x1.1a1511dffc548p-2, -0x1.f45eac5dc17c3p-3, 0x1.3b03cc93410ffp-5, -0x1.b82cb20fb224bp-4, 0x1.11106ee30caa3p+0,
        -0x1.dc11bbea2679ep-3, 0x1.3fcd29131ec0bp+2, 0x1.0d616f86a0989p+0, -0x1.9e6ede042cb57p-1, 0x1.c1428abf0b433p-4, -0x1.05fe7c7241660p-1,
        -0x1.8865294f84a29p-3, -0x1.97e612eef00d4p-3, -0x1.304c8f24cb916p-1, 0x1.5bbfeb3cfa5c5p-1, 0x1.54fede97d06bcp+0, 0x1.714925e3bf57ap-2,
        -0x1.3a56eefa1e3ebp+0, -0x1.cf224e08a18f3p-2, 0x1.b54f8d5bf39bcp-5, 0x1.12f965b20b806p+0, 0x1.65bb939471e78p-4, 0x1.01650a45d41fap+0,
        -0x1.1aa7203fe674fp-6, 0x1.537bf1e8e6080p+0, 0x1.9cdd32759e11dp-1, -0x1.10c154c985f07p+0, -0x1.ba653bc3fb6cfp-3, 0x1.5d97cde77effcp-2,
        0x1.fae939141dc43p-2, -0x1.13c3504c48adfp+0, 0x1.7630446b69db6p-2, 0x1.4015783749427p-2, 0x1.ffa00e27e0efap+0, 0x1.5f88f28268fb7p-1,
        -0x1.984955b4677b4p+0, -0x1.792d98bf7f067p-1, -0x1.90ad6cb535009p+3, 0x1.98027525460aap+3, -0x1.1624fab63f16cp-6, 0x1.f4ff1447b5a13p-2,
        0x1.732d0d18303c5p-9, 0x1.456188b11409ap+1, 0x1.176aaeca83467p-1, -0x1.fb1fab96f21f7p+0, -0x1.fb70691ea78afp-1, 0x1.8b6fcdee34fc6p+2,
        -0x1.78de8709741d1p+2, -0x1.fbcb92e5f63e9p-6, 0x1.8b3057b6a03aap-2, 0x1.719a8c88b9f86p-5, 0x1.d6f01754b05b8p+0, 0x1.1dda34945c42fp-2,
        -0x1.c41de26916441p+0, -0x1.cc8d3ae685db7p-1, -0x1.5b3953dea465ap+1, 0x1.a1b09203a322bp+1, -0x1.78f91021b6333p-3, 0x1.4e2f5989df117p+0,
        -0x1.12028ffd38a56p-2, 0x1.d2d8f4f93bc0ap+1, 0x1.2b0f5a1016ce8p+0, -0x1.7f302561b9588p-2, 0x1.df0790edf96d4p-2, 0x1.04f900b25780ap-4,
        -0x1.022b1f687b13ap+1, -0x1.16dc1391ad3c1p-2, -0x1.7266772d5e072p+0, 0x1.81b8745033f50p-1, 0x1.21bb05faebc41p+0, 0x1.03d8028af4bb3p-2,
        -0x1.616073de1e2dfp+0, -0x1.48020161ffcf6p-1, 0x1.675b375e3b1ecp-1, 0x1.04195464dc22bp+1, -0x1.325dc8323358fp+1, 0x1.ee4aada33bd9dp+0,
        -0x1.022c2a2a75f55p-3, 0x1.86e0a69e64da7p-1, 0x1.c630e57b197bdp-1, -0x1.16a5a469d7343p+0, -0x1.303ff69014b5ap-2, 0x1.211b7b86891bap-3,
        0x1.e12d87f88765cp+0, -0x1.4f70153bd1676p+0, -0x1.68bdec5f394b8p-1, 0x1.534528283d35fp-2, 0x1.43a6efc371da3p+0, 0x1.4e90c33142983p-1,
        -0x1.1d6ef8055fbb5p+1, -0x1.275b0bbf50e34p+0, -0x1.e05ebfa8f7db7p+2, 0x1.edff8a8f3a9b0p+2, -0x1.8a624ed4a45c9p-6, 0x1.ab9a9da597d4ap-2,
        0x1.7e73c619d905cp-15, 0x1.1422ff08893b8p+1, 0x1.447e78abe3484p-1, -0x1.fed9ad85dfa87p+0, -0x1.c17866432af80p-1, 0x1.0c39da16616b5p+2,
        -0x1.fbf809917939ap+1, -0x1.a816dfeb628f1p-5, 0x1.917b2a42c9a93p-3, 0x1.33acc59b55309p-5, 0x1.f9b62c77574f7p+0, 0x1.b9293151b1a38p-4,
        -0x1.965f5ad96a6a0p+1, -0x1.0d74e65bea0bap+1, -0x1.07f727136a401p+1, 0x1.32260b2c83ec9p+1, -0x1.5977fb8f2d042p-5, 0x1.f209a092b21edp-1,
        -0x1.3b687102a19afp-3, 0x1.588c0485a0be5p+1, 0x1.3c3558a761028p+0, 0x1.f40082dcbeb25p-2, 0x1.18ece9a2c6690p+0, -0x1.7e335c4ddeb02p-3,
        -0x1.91360d0247022p+0, -0x1.3765ba6efc372p+0, -0x1.c1aac53b0813dp-2, 0x1.d119c09b66227p-2, 0x1.2aea3161a1db8p+0, 0x1.3392ac3f8e8b5p-2,
        -0x1.b588c1db0142fp+0, -0x1.dff9830e3cd9ap-1, 0x1.4fd21ff2e48e9p-1, 0x1.fd2a843808851p+1, -0x1.c34c2b51bd61fp+1, 0x1.3d95b5088ae90p-1,
        0x1.421439c8ce907p-4, 0x1.60627616dd921p-1, 0x1.a1e0fb57fa92ep-1, -0x1.ffffb2d326832p-1, -0x1.1c749d60ce76fp-2, 0x1.3a22f5922cacap-7,
        0x1.c44ddb5525cc4p+0, -0x1.10abc5154866ap+0, -0x1.0f8ea62090994p-3, 0x1.0140d689e4f0bp-2, 0x1.0e174c4cdfacap+0, 0x1.5ffb8e8137a30p-1,
        -0x1.7761240746456p+1, -0x1.9c02afdda8bd2p+0, -0x1.e99f340d4dc66p+1, 0x1.fc20d5629d841p+1, -0x1.2a0a7aad45481p-5, 0x1.6c4728b37d707p-2,
        -0x1.25eb463c7ed13p-18, 0x1.ed84901d19158p+0, 0x1.74a72ead9274ep-1, -0x1.977bbf93ff25ep+0, -0x1.8417367d6a8efp-1, 0x1.b6440f2389720p+0,
        -0x1.5eb78897e9963p+0, -0x1.c5a7c4d587867p-4, 0x1.fb0509543c983p-4, 0x1.fb49cd5385633p-7, 0x1.032af9a8cdea0p+1, -0x1.61840e97f3514p-5,
        -0x1.857d1782d3847p+2, -0x1.b6fecdd0d8cb0p+1, -0x1.5b22e50756359p-1, -0x1.37bd66526f639p-6, 0x1.0cf1db4f1b9c1p-4, 0x1.aa7e44a97d3c7p-1,
        -0x1.9edc7ef177a70p-4, 0x1.4f0d2806af46bp+1, 0x1.57b8c32a8c9b8p+0, 0x1.55cfede97d06cp+0, 0x1.0932c625e99e9p+0, -0x1.024840e1719f8p+0,
        0x1.2ee305f435c76p-1, -0x1.e849774256bcap+0, -0x1.245e0dfd43b81p-5, 0x1.5172763f217e0p-2, 0x1.4f2e05ccc89b1p-1, 0x1.f2c7904ce9bdap-3,
        -0x1.ccd6f544bb1afp+0, -0x1.02bc2fc69728ap+0, 0x1.2908c3f3e0371p+0, 0x1.513a68b19a416p+2, -0x1.f2a1272c94b38p+1, 0x1.b01fa2b29cf5cp-5,
        0x1.4554b36095162p-5, 0x1.6732c9d6ce2d7p-4, 0x1.a68504b71ee5ap-1, -0x1.f7fc689bcacc4p-1, -0x1.34a303a5a6ee1p-2, -0x1.4464e98ea4731p-2,
        0x1.627243137b070p+0, -0x1.605623f9038c8p-1, 0x1.cc2fe97cb0d5ap-5, 0x1.1f424950abea0p-2, 0x1.fc6e4f68f3df6p-1, 0x1.5b56c5df72c1cp-1,
        -0x1.41e00d1b71759p+0, -0x1.606b6d3664402p-2, -0x1.7ce81cb46bacfp+2, 0x1.a1f5a5332acfbp+2, -0x1.d8ed46eacb0f9p-5, 0x1.49a005c4651f4p-1,
        0x1.1503eede2ad45p-7, 0x1.d423d0bfa0946p+1, 0x1.10e1a3f4666edp-1, -0x1.589774256bca5p+0, -0x1.bb98343ecbedbp-2, -0x1.bfe846a5d6becp+0,
        0x1.21c5ac471b478p+1, -0x1.9f415e6f21201p-4, 0x1.808546257e3edp-2, 0x1.b120ea056cd16p-5, 0x1.b393ff25e56cdp+1, 0x1.8cb3d153444abp-2,
        -0x1.12f08cc575c07p+0, -0x1.1907f3ea4807dp-3, 0x1.6b91d57ff9b56p+1, -0x1.69ce8d972cd7dp+1, -0x1.7e4811e78910bp-3, 0x1.0ddf97aaac109p+0,
        -0x1.7030e52533405p-4, 0x1.66b80ecfa69bep+2, 0x1.59140cfd3e84ap-1, -0x1.2f48f53c579f2p+0, -0x1.98d61e8526451p-2, 0x1.79916f28acc77p-1,
        0x1.7ad6a9c560c7cp+0, -0x1.73e96ded4364ep-1, 0x1.2234dad31fcd2p+0, 0x1.eb31dcf1ddfe5p-4, -0x1.0ee496ededaecp+2, 0x1.0f77292c49342p+0,
        -0x1.058915bdd7668p+0, -0x1.58f99908a5152p-4, 0x1.08445aa2e3c53p+0, -0x1.c8b8a0c5ddc54p-2, 0x1.9395373449b3bp-2, 0x1.384dec1c1d6d0p+0,
        -0x1.22ff3e3920b30p-3, 0x1.716c5d206c871p+2, 0x1.1fe7a596271e5p-1, -0x1.16797891e2153p+0, -0x1.6765e2b2e81f4p-3, 0x1.2d91cd1c7de51p+0,
        0x1.807c4199fe436p-4, -0x1.3929ed3953deap+2, 0x1.2983947496aadp+0, 0x1.3a7aad454808bp-3, 0x1.4dc13fd0d0679p+1, 0x1.ffc3dd3a025a5p-2,
        -0x1.4054de7ea5f85p+0, -0x1.75ecd14f128cdp-2, -0x1.3e6e7c49fd7a1p+3, 0x1.52b3bb83cf2d0p+3, -0x1.f6396d340af48p-6, 0x1.322749f0e4da1p-1,
        0x1.29bf36613b036p-6, 0x1.90f47304039acp+1, 0x1.177cc54d7c8a9p-1, -0x1.5fc73eee52589p+0, -0x1.04152454731eep-1, 0x1.2aa350d2806afp+1,
        -0x1.4059103c8e25dp+0, -0x1.3f92bd06862c0p-4, 0x1.45ea5a7c4d588p-2, 0x1.32ebe03864757p-5, 0x1.f6c4c5974e65cp+0, 0x1.17e0ac7da1ec5p-2,
        -0x1.f8f44e1b16060p-1, -0x1.9011d0b7e8e50p-6, 0x1.101d847545268p-2, -0x1.0dd3fe1975f2dp+0, -0x1.5f4f02c785902p-4, 0x1.78a23a520b659p-1,
        -0x1.81f4265803773p-5, 0x1.ab6273929ed39p+2, 0x1.34e5a35d67ba2p+0, -0x1.23f540895d0b7p+0, -0x1.48f56b5187b21p-2, 0x1.8c1df3300de4cp+0,
        0x1.ce66ce6b327e0p-1, -0x1.af2add235c25ap-1, 0x1.2aa5f84cad57cp+0, 0x1.508080c3dfbe4p-3, -0x1.445d41fa76534p+1, 0x1.81d9a44ba4434p-3,
        -0x1.0cab92c061848p+0, -0x1.0155fe395662ep-3, 0x1.34b28522ea0fdp+0, -0x1.75b622665c557p-2, 0x1.9d760da356b1cp-1, 0x1.5e578953d1387p-2,
        -0x1.e0ab3b828d0dap-4, 0x1.224ab1d4f9c20p+2, 0x1.e6465a57646aep-1, -0x1.105fbf83382e4p+0, -0x1.11c4403650f4ep-3, 0x1.2c5b7cfe58601p+0,
        0x1.a078cbc3b8511p-4, -0x1.05fd2630ec311p+2, 0x1.d2f19c8fee1f3p-2, 0x1.37183d0da7887p-3, 0x1.09ce28ed5f139p+2, 0x1.10a1d24d3f4dfp-1,
        -0x1.45917939a7c18p+0, -0x1.89013081a80b5p-2, -0x1.50a5e353f7ceep+3, 0x1.60e78183f91e6p+3, -0x1.8b29899138cd0p-6, 0x1.010606aa3e2c9p-1,
        0x1.fb0cbba532292p-6, 0x1.91ad7d7c2ca15p+1, 0x1.030d986ef72eap-1, -0x1.78d73860999ddp+0, -0x1.407fed20296b3p-1, -0x1.123c2e8477c96p-1,
        0x1.b6a7ef9db22d1p+0, -0x1.f2e3ed7ac23e0p-5, 0x1.e6792b6508985p-2, 0x1.b201e7ae1bff0p-8, 0x1.399513f8db489p+0, 0x1.ade254f44e1b1p-2,
        -0x1.b7acc84a870cdp-1, 0x1.c28093385688ap-4, 0x1.4dac2c4354e96p-2, -0x1.4d39756c93a71p+0, -0x1.6cbecfdefaf7bp-5, 0x1.4ad205f1b188ap-1,
        -0x1.e2eaa6269ac97p-6, 0x1.e6a337a80cf9ep+2, 0x1.176d43d03968dp+0, -0x1.38ccccccccccdp+0, -0x1.76b58a90e81a3p-2, 0x1.fd98e7c2f2587p-1,
        0x1.b23d4504eccedp-1, -0x1.30c122749f0e5p-1, 0x1.04358afc47e4ap+0, 0x1.ced5f138bcdffp-3, -0x1.ece7bc3c5bd0ep+0, 0x1.7633127c0386ap-2,
        -0x1.02132b55ef1fep+0, -0x1.d17fb9f482f44p-4, 0x1.3fba3443d46b2p+0, -0x1.8bcafb3b75211p-2, 0x1.b6f1455219a84p+0, -0x1.f22a398f6dc6bp-4,
        -0x1.8f408fbd21defp-6, 0x1.0e8e9f6a93f29p+2, 0x1.67f61aa3f034bp-1, -0x1.150f1f57b41c0p+0, -0x1.35eb66ebc763dp-3, 0x1.0d68f8e7ddca5p+0,
        0x1.b3572a8940860p-3, -0x1.017038773fd28p-1, 0x1.bd229ce2fa35cp-1, 0x1.c233ec9696afep-4, 0x1.d13636f3b213ep+1, 0x1.70fc031b3d733p-1,
        -0x1.4f78dd616f86ap+0, -0x1.bba3b6530dc41p-2, -0x1.c1fe3d1cc100ep+4, 0x1.c972da122fad7p+4, -0x1.da9ab3d38a33dp-8, 0x1.a636d8da21492p-2,
        0x1.d12f525309117p-6, 0x1.6edd9c27e9531p+1, 0x1.0340951b85978p-1, -0x1.994f26aec0725p+0, -0x1.8eb742210cc00p-1, 0x1.0c1ec0b567558p+2,
        -0x1.8fbbe0157eed4p+1, -0x1.36a8686975e56p-6, 0x1.36e2b8c75c4a8p-1, 0x1.479fd1c1ff137p-6, 0x1.686693b2cfcb8p-1, 0x1.a6725a906f4e7p-2,
        -0x1.912527d7b55e2p-1, 0x1.83393ab430f49p-3, 0x1.1a5492ff4ba52p+0, -0x1.d7b1e18efbb0ep+0, -0x1.467381d7dbf48p-5, 0x1.48df3de898db3p-1,
        -0x1.cf5a2aeec1136p-4, 0x1.ce3d5347a5b10p+2, 0x1.2d628cbd1244ap+0, -0x1.3eb26bf8769ecp+0, -0x1.779ae41c74aadp-2, -0x1.aaa1ff99a8b31p-3,
        0x1.0d145d851654dp+0, -0x1.2fcae3be80d9bp-3, 0x1.a0614163779eap-2, 0x1.d96e9bbf0dc77p-2, -0x1.93ccebd67d4fbp-3, 0x1.be3c968943e10p-3,
        -0x1.029478c868ba0p+0, -0x1.465fbdd5b904ap-3, 0x1.bf5653c9abb02p+0, -0x1.1d284f2988e57p-4, -0x1.33d541e6545d5p-3, 0x1.16850ec819dfap-1,
        -0x1.7fda9e46a7844p-3, 0x1.0991ab8e8ea3ap+1, 0x1.d3a00416e5f59p-1, -0x1.162c2374794eap+0, -0x1.3942ef68d9077p-3, 0x1.d1d0e2dc02cabp-2,
        0x1.2269a9e7c5769p-2, 0x1.aacf596f071eep-2, 0x1.94df91cb6efecp-2, 0x1.f60d603ad33aap-3, 0x1.e647c30d306a3p+1, 0x1.41fb648fcc914p-1,
        -0x1.569f59ccfaeffp+0, -0x1.dfa0eb9d726c3p-2, -0x1.34a617c1bda51p+5, 0x1.37e7e5215768ap+5, -0x1.4f01f95d01408p-8, 0x1.dafadd814ff6cp-2,
        0x1.8770c25fe1671p-6, 0x1.63193708aac97p+1, 0x1.0c6788a5558f8p-1, -0x1.c928e0c9d9d34p+0, -0x1.f468f6639f0bdp-1, 0x1.9e19e731d2e0ep+2,
        -0x1.496e264e48627p+2, -0x1.051817ced3b82p-6, 0x1.ab97fe8ee6b83p-2, 0x1.9943de512e9bdp-6, 0x1.226f663f4f205p-4, 0x1.4d14bb78e7727p-2,
        -0x1.6501083dbc233p-1, 0x1.1d570e03cec1ap-2, 0x1.06e34910144a4p-8, -0x1.afcbf6e3f78bcp+0, -0x1.457c4fcb8919bp-8, 0x1.ac7a4392fcc76p-1,
        -0x1.f6021a8c73407p-4, 0x1.eed1958969a0bp+2, 0x1.447fed20296b3p+0, -0x1.4ea00192a7371p+0, -0x1.e428cd7ea3741p-2, 0x1.b071776693ddcp-6,
        0x1.510b39192641bp+1, -0x1.e2cdb2a5da19cp-3, 0x1.02bc8dba68464p-3, 0x1.e803ab862b27dp-2, -0x1.033415b1422cdp+1, 0x1.5d350748c99d7p-3,
        -0x1.eaabb956ce42fp-1, -0x1.44c3d9b410e93p-4, 0x1.728f29d40ee07p+0, -0x1.6616ce789e775p+1, 0x1.b5f1b4e3a1fb6p-1, 0x1.efead19a91e72p-2,
        -0x1.3c88ac8c657e9p-4, 0x1.e1ebb7739f341p+1, 0x1.d69df2c4ae1a6p-1, -0x1.1d31b9b66f933p+0, -0x1.b4c5bf9251a6cp-3, 0x1.07eb18116ebd5p+0,
        0x1.6f8d8a979e16dp+1, -0x1.40da37ef5a965p+2, 0x1.1479702e6644ep-2, 0x1.74bb43378d350p-3, 0x1.1eac96cc5fbf8p+1, 0x1.4ed48a30700a5p-1,
        -0x1.649d388a8b08ep+0, -0x1.0a3d8b7bc9a50p-1, -0x1.369a75cd0bb6fp+4, 0x1.3dc9906cca2dbp+4, -0x1.8d6a8c3ae1527p-7, 0x1.00fad878d279bp-1,
        0x1.02c6346878a09p-7, 0x1.5925918a009f6p+1, 0x1.0d39ccaa681dfp-1, -0x1.d4daf4adbc665p+0, -0x1.04a29845dc832p+0, 0x1.9a3b3636f3b21p+1,
        -0x1.11d6d7e889c1bp+1, -0x1.90179a7b6bdc2p-6, 0x1.46c2e91e3c2b3p-2, 0x1.c7bf4c30b0212p-5, 0x1.0e7ddca4b124dp-3, 0x1.4e5bc87db2b34p-2,
        -0x1.995234803a4d0p-1, 0x1.11ddd6098c70cp-3, -0x1.904f6dfc5cdd5p+0, 0x1.7a78f91021b63p-1, -0x1.00ee82542da9bp-5, 0x1.0219eb6390c91p+0,
        -0x1.974c67b79f3e2p-3, 0x1.a819dece57109p+2, 0x1.39247cb70ac3bp+0, -0x1.28d7cf5f4e443p+0, -0x1.226cc1ca3a4b5p-2, 0x1.0eb5f5f0b2852p+0,
        -0x1.7581e39a6eabbp-2, -0x1.0157cd466f502p-2, -0x1.98b4ccfbc6b56p-3, 0x1.304b068e8f7a6p-1, -0x1.f2387c484ffafp-2, 0x1.d2ec28b2a6b0ep-3,
        -0x1.0b662fdfc19c1p+0, -0x1.b8d6fbfab7c1ap-3, 0x1.05ed9dfdac68bp+0, 0x1.cab7aed870191p-5, 0x1.43ad2999567dcp-1, 0x1.07f7fdd2ff15fp-1,
        -0x1.c72b37bc2eefdp-4, 0x1.24216c61522a7p+1, 0x1.babed23846987p-1, -0x1.17af42784a948p+0, -0x1.7e1ec18c26ea5p-3, 0x1.0ecfa69be09bbp+0,
        0x1.6585a9f88c6e3p-2, -0x1.50d5d80e496eep+1, 0x1.6f07f597c7318p-2, 0x1.c0d986ef72ea0p-3, 0x1.31e1d2178f68cp+1, 0x1.5a6a9b7f4ce74p-1,
        -0x1.628ea39c51dacp+0, -0x1.0fa6defc7a398p-1, -0x1.d327525460aa6p+3, 0x1.df415f45e0b4ep+3, -0x1.e2564be709391p-7, 0x1.d3de53ddcda61p-2,
        0x1.6323d58bfce7bp-8, 0x1.5e2046c764ae0p+1, 0x1.13f6611acd0aep-1, -0x1.0b17acc4ef88cp+1, -0x1.3c15097c80842p+0, 0x1.06cf206423960p+1,
        -0x1.41cb89d6adf72p+0, -0x1.5cd5a3b5fd279p-6, 0x1.979d833325c74p-3, 0x1.5c9ca38f3bc7bp-4, -0x1.0cd522dca3da6p-3, 0x1.1ebbf6bbb39fdp-2,
        -0x1.76396ddfd76b9p-1, 0x1.2192b4a30a5bap-3, -0x1.6b4d70cc1af62p-3, 0x1.2cef672b88440p-2, -0x1.94291caee2562p-5, 0x1.7f31c219eb639p+0,
        -0x1.490c408022d01p-2, 0x1.939314445aa2ep+2, 0x1.4c4f5d35653cap+0, -0x1.341a79fec99f2p+0, -0x1.495cd5c3ec538p-2, -0x1.2acc0bdcad14ap-3,
        -0x1.1ea8727a70df6p-1, -0x1.2c72d509b2307p-2, -0x1.34c8ffb8b2639p+0, 0x1.8f08fb5144963p-1, -0x1.d84102ff8ec10p-1, 0x1.f78bbd3804535p-4,
        -0x1.00a65492ff4bap+0, -0x1.966be7afa7222p-3, 0x1.3be468cac4b4dp+0, 0x1.c17e59a232c55p-1, 0x1.40e50903b4c06p-2, 0x1.4fad5bee3d5fep+0,
        -0x1.b4be17fe2386fp-3, 0x1.1ca24463065f9p+1, 0x1.e468123810e88p-1, -0x1.1fa26a22b3893p+0, -0x1.dfc8018bf13a7p-3, 0x1.ef91c15e03c15p-1,
        -0x1.0adc3835e2a13p-10, -0x1.f5f83be6601bdp+0, -0x1.d88c1db0142f6p-4, 0x1.2322871385180p-2, 0x1.c7a30121682f9p+0, 0x1.47ba1610e37d1p-1,
        -0x1.89929670196d9p+0, -0x1.62843b63835d1p-1, -0x1.8c8f861a60d45p+3, 0x1.9b631f8a0902ep+3, -0x1.11010436f158dp-6, 0x1.c59e2ca651380p-2,
        0x1.3a573ed62997dp-9, 0x1.1af8ad2567989p+1, 0x1.1a15809ac512cp-1, -0x1.d15e071c53f3ap+0, -0x1.eeb2d7584109bp-1, 0x1.920abb44e50c6p+2,
        -0x1.71d65e4606749p+2, -0x1.008291953e403p-5, 0x1.3ad707b931e55p-2, 0x1.731a89991b6f7p-5, 0x1.68eb24a6a875dp+0, 0x1.03e9bb1a1ce1cp-2,
        -0x1.ca602c9081c2ep+0, -0x1.aaa48de9622edp-1, -0x1.4d9096bb98c7ep+1, 0x1.b125918a009f6p+1, -0x1.5930601a1c0b0p-3, 0x1.4ebcc6c54bcf1p+0,
        -0x1.071cfbb949625p-2, 0x1.a2ed245b291b8p+1, 0x1.3f6c15d2d01c1p+0, -0x1.8601af2ca8d57p-2, 0x1.6908f2edc8c5dp-2, 0x1.8f1b8aa00192ap-2,
        -0x1.0af8b588e368fp+1, -0x1.79fb53c8d4f08p-3, -0x1.78791c4b90215p+0, 0x1.68233b6e6b17ap-1, 0x1.b1ed3953dea46p-1, 0x1.683ce5639c879p-3,
        -0x1.5fd60e94ee393p+0, -0x1.1a83f191a8339p-1, 0x1.46d0f6273929fp+0, 0x1.d23ac0c62e4d2p+0, -0x1.3d8d79d0a6762p+1, 0x1.ddd28d002e233p+0,
        -0x1.51c3fd1a72721p-3, 0x1.444b38e3765c8p-1, 0x1.de2df5dc908f3p-1, -0x1.062fcefaa4767p+0, -0x1.ad811a46d3233p-3, 0x1.af5c0ac2d1a14p-1,
        0x1.c487442c7fbadp+0, -0x1.4fe1437c5692bp+0, -0x1.a3662273c84ecp-1, 0x1.b9bf3e6ed0983p-3, 0x1.3376d5497310ap+0, 0x1.5195c27484366p-1,
        -0x1.186748e475600p+1, -0x1.1b48d3ae685dbp+0, -0x1.dddd5d3dc8b87p+2, 0x1.f0294141e9af6p+2, -0x1.72e0dda5e2fe1p-6, 0x1.a975a2438c46dp-2,
        -0x1.ba0087400891ep-20, 0x1.09ccd0fe8ab50p+1, 0x1.43b7ba1610e38p-1, -0x1.f8ed1bf7ad4b2p+0, -0x1.9f24603198ff4p-1, 0x1.0ef5a1016ce79p+2,
        -0x1.f6b2745bf26f2p+1, -0x1.a61a0aee1aa54p-5, 0x1.9aaeafab53d64p-3, 0x1.e9393f10e1fa8p-6, 0x1.e75275ee99a63p+0, 0x1.c28dc981beb18p-4,
        -0x1.92f4b61fe21d9p+1, -0x1.043dc486ad2ddp+1, -0x1.0283e425aee63p+1, 0x1.3473a365cb35fp+1, -0x1.9b4cb793aa974p-7, 0x1.f0890c839c015p-1,
        -0x1.3affb04ee7c4ap-3, 0x1.4efc2eba27aeap+1, 0x1.3c18e757928e1p+0, 0x1.1e5b05e013d17p-1, 0x1.12b3dd11be6e6p+0, -0x1.c4cf72997a8ffp-6,
        -0x1.90507a6bd6e8bp+0, -0x1.31193708aac97p+0, -0x1.bb937c4926ba8p-2, 0x1.d9546b921f51dp-2, 0x1.2485a0be51090p+0, 0x1.320ffbf68603cp-2,
        -0x1.b4d8665e02ea9p+0, -0x1.b408022d00ea1p-1, 0x1.03d6c72192210p+0, 0x1.fd7ba6698bb4dp+1, -0x1.be65e89225311p+1, 0x1.44329802c0a4ap-1,
        -0x1.29ec629449ce8p-6, 0x1.78709741d084fp-1, 0x1.b0c64c800b532p-1, -0x1.019620685553fp+0, -0x1.8bbc7c1cb110bp-3, 0x1.1141601ca049bp-1,
        0x1.cc31f03d145d8p+0, -0x1.e51b02bac5635p-1, -0x1.1526882a058d0p-3, 0x1.a3d4a0d6a4bcep-3, 0x1.27f62b6ae7d56p+0, 0x1.60fb0acdb95bdp-1,
        -0x1.3ca5e785b5b70p+1, -0x1.7a66dbd72bcb6p+0, -0x1.bf00bcbe61d00p+1, 0x1.e7142b302f72bp+1, -0x1.0a60867d88161p-5, 0x1.72cbb49ed89dcp-2,
        -0x1.b0b3d85a57b8fp-18, 0x1.98ac8e68e3ef3p+0, 0x1.b5dbdb5d89481p-1, -0x1.7e9531550ca1dp+0, -0x1.86f58120fccfdp-1, 0x1.091d798d8a97ap+1,
        -0x1.893e5fb71fbc6p+0, -0x1.18711d798d8a9p-3, 0x1.07a171d52f71ep-3, 0x1.5fe71b579f4e4p-6, 0x1.c0c9d9d3458cdp+0, -0x1.cc007c26c20bbp-3,
        -0x1.93853c148344cp+2, -0x1.a95d2d01c0ca6p+1, -0x1.6b7cfafd61c01p-1, 0x1.5950c6c1f0d0cp-3, 0x1.baba96696370fp-4, 0x1.bef657e091a5bp-1,
        -0x1.08706efde49cdp-3, 0x1.2438fbca1059fp+1, 0x1.79c0229a5ebb7p+0, 0x1.535610adcd2d4p+0, 0x1.2731c8cfe80a4p-1, -0x1.66f9f29fc52ccp-1,
        0x1.8b466a479c76cp-1, -0x1.01bc558644524p+1, -0x1.97ab4d2044432p-3, 0x1.91aed56b00ffep-2, 0x1.445ce4901594fp-7, 0x1.6e75ff609dcf9p-3,
        -0x1.9724d8fd5cb79p+0, -0x1.818493781768dp-1, 0x1.ee2f9ca5bd945p+0, 0x1.4ad3aa369fcf4p+2, -0x1.0e2b777d0f1f5p+2, 0x1.7a0c963b6b3b1p-5,
        -0x1.8639e3509cd08p-4, -0x1.94326c63d6693p-1, 0x1.b10d85fa80644p-1, -0x1.017b2031ceaf2p+0, -0x1.d437edad1724ep-3, 0x1.55049590f65cfp-2,
        0x1.703e63e8dda49p+0, -0x1.8a4f1f220436cp-1, 0x1.c799b2184093ap-6, 0x1.0d622b6e42d3cp-2, 0x1.aa7d962dd44eap-1, 0x1.5977a04a8dc2dp-1,
    },
    {
        -0x1.2bdccea28fe26p+0, -0x1.e75005d1d1189p-3, -0x1.a0fd113836a83p+2, 0x1.c886ec17ebaf1p+2, -0x1.b8f6e72796f2dp-5, 0x1.60c45f400177dp-1,
        0x1.5c3d933378fe4p-5, 0x1.1e2c061847f56p+2, 0x1.047a6520ec08dp-1, -0x1.316a593a2df93p+0, -0x1.f4c3cef749782p-3, -0x1.b9853b3dc3affp-2,
        0x1.04f4623d0bfa1p+0, -0x1.067b01281e2c4p-3, 0x1.9144c886eceebp-1, 0x1.ab8f1a39bd101p-6, 0x1.7dcfaacd9e83ep+2, 0x1.c0ad32d391e2fp-2,
        -0x1.2a5109070fbecp+0, -0x1.0054e88fa0f25p-2, 0x1.ea384ba0e8427p+1, -0x1.1df66e86c6584p+1, -0x1.e0aa143b20678p-2, 0x1.0b8c436fc1590p+0,
        -0x1.ff52154b96ac5p-5, 0x1.0ca07f66e86c6p-2, 0x1.8005377765923p-1, -0x1.13c925785f8d3p+0, -0x1.10510e0f8d3bcp-2, -0x1.35e3e23d2173ap-4,
        0x1.25245b291b824p+0, -0x1.7b8f8da71d0fep-6, 0x1.909ff92f2b66bp+0, 0x1.8003605cb7102p-4, -0x1.7ed19a91e71dbp-1, 0x1.3723506720a09p-1,
        -0x1.1355ef1fddebep+0, -0x1.f8e482cbf7babp-4, 0x1.e0886162f166ep+0, -0x1.e5f5e3468bd59p-4, -0x1.5fd30ad46f588p+1, 0x1.3fd72bcb5fe54p+0,
        -0x1.bcbc48f10a99bp-4, 0x1.eb4e6e221c8a8p+1, 0x1.b86200a6182d2p-1, -0x1.11270b06c43f6p+0, -0x1.4209d2e79900fp-3, 0x1.59a3d2d87f887p+0,
        0x1.9bb0b9e07ac36p-9, -0x1.a37e02645e4e7p+1, 0x1.7d080b673c4f4p+0, 0x1.cda498d11cbdap-4, 0x1.53eef5ec80c74p+1, 0x1.ffe9673746be3p-2,
        -0x1.2cd64d7f0ed3ep+0, -0x1.f6aff525b16a7p-3, -0x1.058b827fa1a0dp+3, 0x1.13ed56b00ffdap+3, -0x1.3f14780722b41p-5, 0x1.590aadd8ebbf0p-1,
        0x1.0f45755516b2dp-4, 0x1.1cdb163baba7cp+2, 0x1.03248bd0833abp-1, -0x1.39feb8d823422p+0, -0x1.312599ed7c6fcp-2, 0x1.8d290257c914bp+1,
        -0x1.54d362e903644p+1, -0x1.9ea44acd83abfp-4, 0x1.074677b395c42p-1, 0x1.94a0201b7e60bp-5, 0x1.4080a17b0f6adp+2, 0x1.ac04a72ead927p-2,
        -0x1.1363e4abe6a33p+0, -0x1.0397064162a0ep-3, 0x1.a0ecdf91cb6f0p-4, 0x1.ef920e8add3e3p-2, -0x1.9c2c145b00d79p-2, 0x1.1ed6dc1a47a9ep+0,
        -0x1.9e71146a45433p-5, 0x1.ccefdc9c4da90p+1, 0x1.1aaef2c732592p+0, -0x1.1aa044ae85b9fp+0, -0x1.a9d9ee1d7f6ccp-3, 0x1.1835dedf1e083p+0,
        0x1.25a597d49d7bap+0, -0x1.36a01fc598252p-3, 0x1.86ae4b0186120p+0, 0x1.89bd32fbd5cedp-3, 0x1.9fce8f44ac018p-2, 0x1.30b87881f1dd2p-2,
        -0x1.1483ba3443d47p+0, -0x1.8dd1f2a67b297p-3, 0x1.68b7e4de3b8a2p+0, -0x1.e672fba01eeeep+1, -0x1.c80b7c3504c49p+2, 0x1.f23d0bfa09460p-1,
        -0x1.2b88313c6307bp-4, 0x1.305c13fd0d068p+1, 0x1.d8396c325841ep-1, -0x1.10f7b9e060fe4p+0, -0x1.23244f6aa15e9p-3, 0x1.45df2239e6abap+0,
        0x1.f914940bbb1f2p+2, -0x1.d040b780346dcp+1, 0x1.4b700474d9c6bp+0, 0x1.10afa2f05a709p-3, 0x1.7e3968d759ee9p+1, 0x1.103a7bfcd0a09p-1,
        -0x1.35c64ba94bbe4p+0, -0x1.218ce2d1f1cfcp-2, -0x1.4b77c88e79aaep+2, 0x1.60ec6bce8533bp+2, -0x1.cde7ffd913ad0p-5, 0x1.54d30d58ae170p-1,
        0x1.bbd4ed57b1c2bp-5, 0x1.0ddbf487fcb92p+2, 0x1.195b177dcb070p-1, -0x1.4fa365cb35f3dp+0, -0x1.91864e633a620p-2, 0x1.6fc200c0f01fcp+0,
        -0x1.6906466b1e5c1p-1, -0x1.2b9056fab8986p-3, 0x1.0ab68cef672b9p-2, 0x1.d8ce987ee766bp-5, 0x1.bf33b96af038ep+1, 0x1.021b8b76c1278p-1,
        -0x1.f0f1546b921f5p-1, -0x1.6195363297011p-5, 0x1.124a38327674dp-1, -0x1.66653868fd19ap+0, -0x1.5cf8a81cea1b9p-2, 0x1.95d26b723ee1cp+0,
        -0x1.071672075965ap-4, 0x1.55a4f440af1ccp+2, 0x1.f7925bb7b6bb1p-1, -0x1.2d7d8cf398e97p+0, -0x1.83cf62a942841p-3, -0x1.aa93e275808abp-5,
        0x1.24a68f4b61fe2p+2, -0x1.1ac9660fff518p-1, 0x1.123400b88ca3ep-2, 0x1.8c924a19ff858p-2, 0x1.fa6644d877250p+0, 0x1.a36d80361b450p-2,
        -0x1.078811b1d92b8p+0, -0x1.af1fa83bf3cc1p-3, 0x1.a83cafb3b7521p+0, -0x1.492b6ae7d566dp+3, -0x1.ee6d698fe6927p+2, 0x1.b505f28848388p+0,
        -0x1.3a9e414920856p-4, 0x1.131ceaf251c19p+0, 0x1.a99d7419ad503p-1, -0x1.150374ff865d8p+0, -0x1.0eb943830c8f6p-3, 0x1.b28bad47cc477p-1,
        0x1.29538ef34d6a1p+4, -0x1.96199780baa58p+1, 0x1.6216c97020fa5p-1, 0x1.8655772ad9c86p-3, 0x1.f363779e9d0eap+1, 0x1.3a947c23670d5p-1,
        -0x1.4285caafbc1adp+0, -0x1.54f440af1cb8ap-2, -0x1.2295208e15012p+1, 0x1.2dc5cdd50a88fp+1, -0x1.716f6919741a6p-4, 0x1.27ece3c389573p-1,
        0x1.3ba3aceddf412p-4, 0x1.fc67620ee8d11p+1, 0x1.ffea4b62d4e17p-2, -0x1.69c8c9320d994p+0, -0x1.1610ed8e0d746p-1, -0x1.5f5c43cdb52a2p-3,
        0x1.26ccb3a2595bcp+0, -0x1.dad39898e899bp-3, 0x1.1dd7f3717c442p-2, 0x1.ac29692fef5bfp-7, 0x1.cb69ca9ef5233p+0, 0x1.3bc617a6e5b27p-1,
        -0x1.fc4113c68661bp-1, 0x1.79700e2fee853p-6, 0x1.7611df2594e50p-1, -0x1.0ffc08fa7a850p+1, -0x1.c70916293730fp-3, 0x1.a2cfb762d83c7p+0,
        -0x1.63b5744099a33p-4, 0x1.e7c8e25c810a5p+2, 0x1.e38699e294b53p-1, -0x1.1d085f4a1272dp+0, -0x1.ed5f56a7ac81dp-3, -0x1.956f4d95b5089p-3,
        0x1.45be3c105186ep+2, -0x1.09320d9945b6cp+1, -0x1.641725b672ee3p-1, 0x1.317bb3d585023p-1, -0x1.58c92146a1a50p+0, 0x1.803686a4ca4f4p-2,
        -0x1.0e3b7952d234fp+0, -0x1.5ce9e5e247885p-3, 0x1.16fb3b7521145p+0, -0x1.4d44a6223e187p+3, -0x1.2c00bcbe61d00p+2, 0x1.132a737110e45p+1,
        -0x1.ca564a8f704afp-4, 0x1.c787160956c0dp+1, 0x1.bf8cd71377ac1p-1, -0x1.121e92923e5b8p+0, -0x1.27f80e99f6b6bp-3, 0x1.46f5e26fcc40bp-1,
        0x1.0f456d5cfaacep+4, -0x1.dcb50b0f27bb3p+1, -0x1.1be4c8162ec08p-5, 0x1.75495838a639cp-2, 0x1.9dbf9c62a1b5cp+1, 0x1.41d51499eaf83p-1,
        -0x1.4c3d68405b39ep+0, -0x1.85a2d07a00772p-2, -0x1.7975e2046c765p+0, 0x1.8ef21f6cacd18p+0, -0x1.08b3700474d9cp-3, 0x1.0a8f33e509da7p-1,
        0x1.25867f6088560p-4, 0x1.d358e219652bdp+1, 0x1.ffe00b6df24bep-2, -0x1.ae3bbc6eb0b7cp+0, -0x1.9b7b4d7e38144p-1, 0x1.a7456b441bb8cp-1,
        -0x1.aff6d330941c8p-3, -0x1.bb07512d193dcp-2, 0x1.899e518f3ecccp-2, 0x1.aa91aebe99d93p-5, 0x1.634091c087443p-1, 0x1.e6a3e623b5e7bp-2,
        -0x1.b18ba0b2928eep-1, 0x1.4bed9c502d3f0p-3, -0x1.1aa3c495c6a64p-1, 0x1.a8a47819ed111p-1, 0x1.bee15f2b08c24p-1, 0x1.d0a5c44a474bfp-1,
        -0x1.634c935689799p-3, 0x1.f433f85510d39p+2, 0x1.2078c868b9fdcp+0, -0x1.2ec2acb85a4f0p+0, -0x1.50f9a3c56c864p-2, 0x1.2781e1ecef820p-3,
        -0x1.b49d8c6d612c7p+0, -0x1.7b935fc3b4f61p+3, -0x1.85be1a8262457p-3, 0x1.90b196e660f29p-1, -0x1.7f56323bbc6ebp+0, 0x1.ca89331a08bfcp-3,
        -0x1.0845dc8323359p+0, -0x1.45b8130164841p-3, 0x1.dba577f42d63ep-1, 0x1.8578183f91e64p+3, 0x1.4652157689ca2p+0, 0x1.6679cc74b838cp+0,
        -0x1.381351ec5bde5p-2, 0x1.672220bc382a1p+1, 0x1.d6fcfd1640b42p-1, -0x1.12b40f66a5508p+0, -0x1.4c73d40d32ee7p-3, 0x1.850034d925a0ap-2,
        0x1.1c942d490e66dp+1, -0x1.2a4aa10e02214p+2, -0x1.e0328a96c7574p-4, 0x1.0fb0c4588a04dp-1, 0x1.8d81adea89763p+1, 0x1.48bf8c7269a9ep-1,
        -0x1.5fc32ebe596c8p+0, -0x1.c8076b2e4c43ap-2, -0x1.14e3cd9a52264p+0, 0x1.1ab4528283d36p+0, -0x1.626de911a6f17p-3, 0x1.03d4936aab6f8p-1,
        0x1.d9df9a59ddecep-5, 0x1.be7bb2fec56d6p+1, 0x1.01e66f3542013p-1, -0x1.b4610f0e90bc8p+0, -0x1.b9d15f02c4d66p-1, -0x1.8fe047d3d4281p-2,
        0x1.138d0cc35ce18p+1, -0x1.57e3e5ee06028p-1, 0x1.20b14d1485c90p-1, -0x1.871059584fbc2p-8, 0x1.f45b36877b89ep-2, 0x1.c11177f788624p-2,
        -0x1.ee2848f465981p-1, 0x1.e5ffd96993419p-4, 0x1.5e59de98a72b5p-2, -0x1.281db877ab325p+2, 0x1.f17fa5d28d003p-1, 0x1.84132d036e499p-1,
        -0x1.5cceb8097142ep-7, 0x1.04f0c77dd872fp+3, 0x1.1a8a82a5614e0p+0, -0x1.11322f2734f83p+0, -0x1.492a58991e499p-2, -0x1.92e8c0485a0bep-2,
        0x1.2825edd052935p+3, -0x1.ccbfca85caafcp+1, -0x1.4c99ff1a26f2bp-3, 0x1.187f166094955p-1, -0x1.640c62e4d1a65p+1, 0x1.298f0fd2dbda8p-2,
        -0x1.102f0e0a84be4p+0, -0x1.214b747298a3dp-3, 0x1.a1796bfca85cbp-1, -0x1.d59873ffac1d3p+3, -0x1.0294ee392e1efp+1, 0x1.183d46b26bf87p+0,
        0x1.3eece7f5473f6p-4, 0x1.dc0c6b484d76bp+1, 0x1.c3efee3a04de9p-1, -0x1.11ef5232d2bb2p+0, -0x1.58eb1df0abcf2p-3, 0x1.c7b5c97b08b4ep-3,
        0x1.7753c36113405p+4, -0x1.15ea5b530ced5p+2, -0x1.7de55e1330b45p-5, 0x1.6b16dcbb57598p-2, 0x1.86a05dd8f92b0p+1, 0x1.5043f95414545p-1,
        -0x1.65b1c864883fdp+0, -0x1.f322ebbd52dc4p-2, -0x1.1bcae21101b00p+1, 0x1.3538476f2a5a4p+1, -0x1.a9b17481b21c4p-4, 0x1.16c3689ffc8a3p-1,
        0x1.784e9086cb60cp-6, 0x1.9f1348b220792p+1, 0x1.1d7cb2d905c03p-1, -0x1.f1701d9f4d37cp+0, -0x1.0ad3b6cbd987cp+0, 0x1.efaa68f4b61fep+0,
        -0x1.8fc152454731fp-1, -0x1.e6bd5a6902222p-2, 0x1.45368929090dcp-1, 0x1.1312ac55081a3p-5, 0x1.49e3864cb5bb4p-2, 0x1.d268d32830a0bp-3,
        -0x1.01e97d06bbdbep+0, 0x1.5ee8c3a3585f4p-5, -0x1.d4a116659d12dp+0, -0x1.4a8968c9edf54p-3, 0x1.0546d09ee964bp-1, 0x1.76f6e4ce4b521p-3,
        -0x1.f4a6db7688c86p-5, 0x1.ecb3bfb58d152p+2, 0x1.52787ce95faa9p+0, -0x1.fa27758fcf158p-1, -0x1.1e5816418ae4dp-2, 0x1.cdb34a44c7b03p-1,
        0x1.e66d556df09e6p-1, -0x1.180e64b231401p+3, 0x1.0a2c0bf785074p-1, 0x1.38ee06d938152p-1, -0x1.952acfb762d84p+1, 0x1.e8eb610c8a520p-4,
        -0x1.1ae4d1a650614p+0, -0x1.77f8d7ed923f3p-3, 0x1.adedd7088ff18p-3, 0x1.d02f0e0a84be4p+1, 0x1.b25c6ce860a71p-2, 0x1.d4e56a5284315p-6,
        -0x1.09e58702e9138p-5, 0x1.c7b4edb2f661fp+1, 0x1.ea8cfcd324d5ap-1, -0x1.0fd102bc72e27p+0, -0x1.90681fa40a35ep-3, 0x1.5cc016052502fp-2,
        0x1.0d264c2f837b5p+4, -0x1.378f217093101p+2, 0x1.6fc972a5390a1p-2, 0x1.684fd2a62aa19p-2, 0x1.14ecaeea63b69p+1, 0x1.48f9c1f85d745p-1,
        -0x1.73c1eff9f87f0p+0, -0x1.21efb026a3d8bp-1, -0x1.7e2d948dc11e4p+0, 0x1.be0c282c6ef3dp+0, -0x1.8416cb1da023fp-3, 0x1.39d4e5a002696p-1,
        0x1.3e1c880369a0fp-19, 0x1.85729b280f12cp+1, 0x1.99092542afa80p-1, -0x1.12ba8c586876ep+1, -0x1.2d1654d61b2a2p+0, 0x1.7b0ccbc05d52cp+0,
        0x1.7a3a3de96f9acp-3, -0x1.ccf6a35febf8ep-1, 0x1.20c43db212366p-2, -0x1.c177078d2be6dp-8, 0x1.16ef3d3a1d324p-1, -0x1.afedcea514212p-3,
        -0x1.7721c475e6363p+0, -0x1.38d5a5b9628ccp-2, -0x1.bf571d1d4738ap+0, -0x1.44e82949a5658p+1, 0x1.3771d6dcf1074p-1, 0x1.4dfc02447dde5p-1,
        0x1.243da4a63d161p-3, 0x1.baf62f9ca5bd9p+2, 0x1.a349adc8fb86fp+0, -0x1.6d55ed725ec23p-1, -0x1.e17e85411d00cp-3, 0x1.1c87a8d64d7f1p+0,
        0x1.212fec56d5cfbp+1, -0x1.f6a4d2b2bfdb5p+2, -0x1.33d2a9859fe79p-2, 0x1.3d7d6154aeae0p-2, -0x1.03080b673c4f4p+2, -0x1.31c02bff8d3e7p-5,
        -0x1.3022bbecaab8ap+0, -0x1.bdf1fb5a7ed19p-3, 0x1.48997eec9a1cap-4, 0x1.17e01bc98a223p+3, -0x1.5d63c17078382p-1, 0x1.3192245a525bfp-1,
        0x1.1fbd3cb6ea8d5p-4, 0x1.951ea78af3e47p+1, 0x1.fb5950d42dea2p-1, -0x1.09bea0ba1f4b2p+0, -0x1.975bf9fbda009p-3, 0x1.4dff3f0fe047dp-3,
        0x1.93d4801f75105p+3, -0x1.006c093d96638p+2, -0x1.49071674b68b4p-2, 0x1.944ea803bfa82p-2, 0x1.0520c8cd63cb8p+1, 0x1.45e1ad2ea1d40p-1,
        -0x1.ca3c21187e7c0p+0, -0x1.b0a5accd53049p-1, -0x1.4bad8e4324420p+1, 0x1.62784230fcf81p+1, -0x1.558fa980c25d3p-4, 0x1.1fc82d2adb75ep-1,
        -0x1.158985b315fcbp-17, 0x1.440b88ca3e7d1p+1, 0x1.ccdbfdc2381e5p-1, -0x1.77d41743e963ep+0, -0x1.7c40b5d2b5442p-1, 0x1.2f49d7ba6698cp+1,
        -0x1.a2ac647778dd6p+0, -0x1.6c94d50ebaadep-2, 0x1.b4529d5bc5f97p-3, -0x1.168357c165991p-9, 0x1.dd0ce4ead0c3dp+0, -0x1.5ede76427c7c5p-2,
        -0x1.f4bb906466b1ep+1, -0x1.df88db0574b40p+0, -0x1.36d256798958ep+1, 0x1.0510b1feeb2d1p+0, 0x1.be2c8b7945664p-3, 0x1.eb849f36918c8p-1,
        0x1.344db5149f496p-5, 0x1.07cc4ac6cdaf5p+2, 0x1.b54ef459d9903p+0, 0x1.3283f191a8339p-1, 0x1.aa14488c60cbfp-2, 0x1.7ffde7210be94p+0,
        -0x1.0f044284dfce3p+2, -0x1.c9cf355cd91efp+2, -0x1.c165866c962b5p-1, 0x1.b5ea17606ed5ap-2, -0x1.2265bea0ba1f5p+1, -0x1.7c0d1ecc73e18p-4,
        -0x1.94c3b0c4588a0p+0, -0x1.1539b52d73d69p-1, 0x1.1a9aa07fbcceap-5, 0x1.4f4cc25072086p+4, -0x1.b792f2b66b617p+0, 0x1.61f71eafee6fbp-1,
        -0x1.f6bc1eff9f87fp-4, 0x1.66bc947064ecfp+0, 0x1.f1d800dd75918p-1, -0x1.fc7bfb23216d4p-1, -0x1.c0ca95bae7c80p-3, 0x1.5158c593f3677p-3,
        0x1.7a2bbecaab8a6p+1, -0x1.71e41d4b6a61ap+1, -0x1.b468f308a0b87p-2, 0x1.aaaf2877178e9p-2, 0x1.5eca36199780cp+0, 0x1.4fec9d4cac810p-1,
        -0x1.2f2ba9d1f6018p+1, -0x1.3edcd2d44dca9p+0, -0x1.bca808c8259e2p+1, 0x1.c186a8fc0d2c4p+1, -0x1.4dee700aa9fd1p-5, 0x1.b101952b75cf9p-2,
        -0x1.110062ee15058p-17, 0x1.226e5471715c6p+1, 0x1.ccdd64ca84f3fp-1, -0x1.7fbd6a593a2e0p+0, -0x1.e58c593f3676bp-1, 0x1.7c36a832b990bp+1,
        -0x1.00730c67168f9p+1, -0x1.33bac1318e178p-2, 0x1.4c0379314445bp-2, 0x1.b8abcba8e8f58p-8, 0x1.b1a5332acfb76p+0, -0x1.0f4066219d08cp-2,
        -0x1.90843c3a42f1fp+2, -0x1.4ef2ae07e5a79p+1, -0x1.97dc37a3db3c0p+1, -0x1.247d0cf0ff312p-5, 0x1.31c585b0ae891p-1, 0x1.20b68b41e801ep-1,
        -0x1.50fb1cec49eabp-4, 0x1.e711409a24031p+1, 0x1.7c986fcdee350p+0, 0x1.6fcb2d905c033p-1, -0x1.10f062d40aaebp-3, 0x1.7ec83ec892ab7p+0,
        0x1.ee0913a4f8727p+1, -0x1.66be3c105186ep+2, 0x1.85fbd6a593a2ep-2, 0x1.ffce3150dae3ep-2, -0x1.3536b4c7f3494p+0, 0x1.bb9013deda159p-4,
        -0x1.6c0e27e0ef998p+0, -0x1.3261e77ba4bc1p-1, 0x1.d6879661d6b4bp-3, 0x1.ba0e410b630a9p+0, -0x1.563e79b852c24p-1, -0x1.0660a2014727ep+0,
        -0x1.92e1e207c774ap-3, -0x1.492c0cce449c1p-2, 0x1.c8d25edd05293p-1, -0x1.04cff21b3aeefp+0, -0x1.9a41f2e99707fp-3, 0x1.b5d854147f3e0p-5,
        0x1.d7e8d10f51acap+3, -0x1.01a2be0589accp+2, 0x1.cd51d68c692f7p-1, 0x1.712bbc466ccbep-2, 0x1.8135b91f70de9p+0, 0x1.581450efdc9c5p-1,
        -0x1.267221858bc5ap+0, -0x1.c9680e0653006p-3, -0x1.ae68a936c58efp+2, 0x1.e681d7dbf4880p+2, -0x1.f9fd822157e97p-5, 0x1.97bf25445d272p-1,
        0x1.95cd314ba7735p-6, 0x1.13f4b61fe21d9p+2, 0x1.039c22e0d5985p-1, -0x1.2f1bbcf4e874dp+0, -0x1.dd323fee2c98ep-3, 0x1.85e9fc887c3aep-3,
        0x1.c5241ec339a61p-2, -0x1.e098915bdd767p-4, 0x1.f7c98d7d2ba4dp-3, 0x1.1686b794ac49fp-4, 0x1.6d7d24180d3d0p+2, 0x1.db0cd92c56a02p-2,
        -0x1.213e2d6238da4p+0, -0x1.d9e830d661a10p-3, 0x1.a665add9c27e9p+1, -0x1.dca0e410b630bp+0, -0x1.7359e477e43d3p-2, 0x1.dbb29a1b9f98bp+0,
        -0x1.9349283d0af85p-4, 0x1.4dfc23d26d1fcp-1, 0x1.417155adb17e9p-1, -0x1.170c34c1a8ac6p+0, -0x1.f4daaadbe13ccp-3, 0x1.d193f00c6cf5dp-2,
        0x1.f842fa5093965p-1, -0x1.9e34bffb2d327p-2, 0x1.69c0a8d21bc12p-2, 0x1.20c366f27d608p-3, -0x1.8b7b9750133ddp-1, 0x1.29229ce2fa35cp-2,
        -0x1.0c564f97edc7fp+0, -0x1.ad8e432441febp-4, 0x1.0a3bd5992428dp+1, -0x1.340357a355044p-4, -0x1.73b07075b3e14p+0, 0x1.5aafab53d640fp+0,
        -0x1.34e3d7ab4d204p-3, 0x1.0a2f449129889p+2, 0x1.bcb178b370047p-1, -0x1.14eae18ac9f30p+0, -0x1.327d7b55e1b3ep-3, 0x1.6ef459d99029bp+0,
        -0x1.60f55f246a22fp-14, -0x1.92dd93c46d82cp+1, 0x1.1d483248d281cp-4, 0x1.1389b52007dd4p-3, 0x1.afaa2e3c536d6p+1, 0x1.12ef8055fbb51p-1,
        -0x1.29cfede97d06cp+0, -0x1.df73e905e8775p-3, -0x1.02b3e35c5b4abp+3, 0x1.188051c9f72f7p+3, -0x1.5a59a83cf57ecp-5, 0x1.4b9742a7447d0p-1,
        0x1.c8c90c78df39ep-5, 0x1.12a979e16d6dcp+2, 0x1.013136d9b0e0ep-1, -0x1.3bf9d6f112fd3p+0, -0x1.371ee59e54ea4p-2, 0x1.a6ed6777079e6p+1,
        -0x1.486138fffbce4p+1, -0x1.ba799369d4affp-4, 0x1.095f1a41caa5bp-1, 0x1.af66f5d85ed14p-6, 0x1.1d620685553efp+2, 0x1.cf7fb4ec05774p-2,
        -0x1.03e670e2c12aep+0, -0x1.9b317efe0ce0cp-4, 0x1.223c71a0564c4p-2, 0x1.b1315f1d9cc90p-2, -0x1.9fd56019454b6p-2, 0x1.1eb2f23033a47p+0,
        -0x1.824d6cf043498p-6, 0x1.9b9ae0c176577p+1, 0x1.16fba01eeed89p+0, -0x1.2be73a365cb36p+0, -0x1.f90272a1074c2p-3, 0x1.3826edaa92e62p+0,
        0x1.2f227d028a1e0p+0, -0x1.08430d1af09c3p-4, 0x1.1669f05ea24ccp+0, 0x1.59ae6a0b3694ep-3, 0x1.a50bbda3641dbp-2, 0x1.fa28fe260b2c8p-3,
        -0x1.02a087ca643ccp+0, -0x1.11e96c3fc43b3p-3, 0x1.f41d9f4d37c13p+0, -0x1.e16e71cda2b5ap+1, -0x1.c5b71758e2196p+2, 0x1.3155a3a08398ap-1,
        -0x1.53db89d3fec54p-4, 0x1.5edcd2d44dca9p+1, 0x1.f4467d92d2d60p-1, -0x1.1a4bcad9ad85ep+0, -0x1.51814c9bba055p-3, 0x1.82b0a6fc58ab9p+0,
        0x1.e4b2c83ec892bp+2, -0x1.b73c4f3ba7760p+1, 0x1.94e39b456b442p-2, 0x1.1644a825a37dap-4, 0x1.5f52e2fbe33adp+1, 0x1.00ec6a21060a0p-1,
        -0x1.2fcd67fd3f5b6p+0, -0x1.0f39b024f6599p-2, -0x1.e29780baa582ep+2, 0x1.04e44b6e935b9p+3, -0x1.656b94a390936p-5, 0x1.5e0baf60ab3b8p-1,
        0x1.07e6b95d03664p-5, 0x1.00d5bee3d5fddp+2, 0x1.336b7ed41b75ap-1, -0x1.4d78e5c4eb570p+0, -0x1.8fcbc7ea0efcfp-2, 0x1.b745d851654d6p+1,
        -0x1.7cde8709741d1p+1, -0x1.3a000bbe7a23bp-4, 0x1.93cb2e3c287a4p-6, 0x1.afef467458977p-4, 0x1.94b4b72c5197ap+1, 0x1.6aecaeea63b69p-2,
        -0x1.ec4f780d57d75p-1, -0x1.8caa27b149e48p-5, -0x1.e7091cdf33d7ap-2, 0x1.e1b1996a9fb11p-1, -0x1.3e482cbf7bab7p-2, 0x1.b574d594f26afp+0,
        -0x1.fc66d373affb0p-4, 0x1.1aa908a265f0fp+2, 0x1.3516228134480p+0, -0x1.2dc15097c8084p+0, -0x1.759e98061ba2fp-3, 0x1.a740d1816773bp-1,
        0x1.0069c66d373b0p+0, 0x1.35b10c7ce604bp-2, 0x1.0dae33af84e86p-5, 0x1.abeca402a927bp-2, 0x1.442595bbbe879p+1, 0x1.9ca6e4dbb74b6p-3,
        -0x1.04d77b7c7820ap+0, -0x1.9d04379d253f5p-3, 0x1.1101b866e43aap+1, -0x1.a976cce5f7404p+1, -0x1.180d8cb07d0afp+3, 0x1.3da3c21187e7cp+0,
        -0x1.70e37d127a560p-3, 0x1.3aa605b8a6a52p-1, 0x1.e43f019d8ef1ap-1, -0x1.1a02a77a2cecdp+0, -0x1.37abee2ff3e39p-3, 0x1.594b6a619da9dp+0,
        0x1.68fd2e9468017p+2, -0x1.5914fce746cb9p+1, -0x1.330fd4df3fec0p-4, 0x1.602ce1099ab37p-3, 0x1.966961c36976cp+1, 0x1.319c13c75d214p-1,
        -0x1.3acd39da16617p+0, -0x1.44504eccecad4p-2, -0x1.c63065f9591cdp+1, 0x1.ec4ece9a2c669p+1, -0x1.9be5439124552p-5, 0x1.032869ab9544ap-1,
        0x1.3321bdbfe98f8p-4, 0x1.d02a6f3f52fc2p+1, 0x1.fff0e68788f5ep-2, -0x1.6fba775fb2ee0p+0, -0x1.1cd2292d1ff3cp-1, 0x1.9a1d96e9bbf0ep-1,
        0x1.50ebbf005b6f9p-2, -0x1.1bce5cefc51f6p-3, 0x1.753fe2eef81aep-5, 0x1.a562c5c7f5cd7p-6, 0x1.9f9628cbd1245p+0, 0x1.0b60ae9680e06p-1,
        -0x1.c67839cd8127bp-1, 0x1.d45c12a574185p-5, 0x1.e2b430f49491fp-2, -0x1.ab419e30014f9p+0, -0x1.479a3c56c863bp-2, 0x1.06797891e2153p+1,
        -0x1.3ed4f2353c21fp-4, 0x1.8786c6583e857p+2, 0x1.1208aefb2aae3p+0, -0x1.3c40bfe3b03e2p+0, -0x1.1c7c957cd466fp-2, 0x1.4319aacbf104cp-3,
        0x1.fdc126a65cf68p+1, -0x1.73680c58d3d6bp-6, -0x1.69378ee286727p+0, 0x1.1d3528d6b8deep-1, 0x1.64707258e2f02p-3, 0x1.1963e9b464204p-2,
        -0x1.f501698c8b942p-1, -0x1.2ac3d0a4c8a1cp-3, 0x1.ff3aabcd78c43p+0, -0x1.e11d3aa369fcfp+2, -0x1.a68f25a250f84p+2, 0x1.31a08398a6549p+1,
        -0x1.98e142a596fdep-3, 0x1.0e6ee30caa327p+1, 0x1.db9c22e0d5985p-1, -0x1.1e26e5471715cp+0, -0x1.5c045d5cd268fp-3, 0x1.36e82949a5658p+0,
        0x1.6d2584f4c6e6ep+3, -0x1.a070e2c12ad82p+1, -0x1.a19a0baf60ab4p-1, 0x1.cc650b1c93b48p-3, 0x1.6e24dd2f1a9fcp+1, 0x1.3af77bccfff87p-1,
        -0x1.4a5fb71fbc5dfp+0, -0x1.86768c4e577bep-2, -0x1.5883acc84a871p-1, 0x1.01e2bcf91a32bp+0, -0x1.a78854cdb7ae5p-3, 0x1.c4dd2864a317cp-2,
        0x1.ecd9fdb7d13d2p-5, 0x1.9be9424e59296p+1, 0x1.0386104fd95c2p-1, -0x1.9d4cb9ecf6380p+0, -0x1.97359c99ff1a2p-1, 0x1.320c176577532p-1,
        0x1.0e6defc7a3982p+0, -0x1.ae33fa028ffd4p-1, 0x1.7c4e2881ff492p-2, 0x1.0340fd2051af2p-5, -0x1.02ba16e7a311fp-2, 0x1.a105a55b6ebbap-2,
        -0x1.ace9c7af569a4p-1, 0x1.d24dfb3595e40p-3, -0x1.4b03120337c2ep-2, -0x1.31f559b3d07c8p+1, 0x1.1043d46b26bf8p+1, 0x1.6f0e46eaa01c7p-1,
        -0x1.4a53bb93ea582p-5, 0x1.2250f6273929fp+3, 0x1.3022036006d0dp+0, -0x1.3a027525460aap+0, -0x1.c53d930885e08p-2, 0x1.462782fbc862ep-1,
        0x1.ec67a52ac753ep+1, -0x1.6930a915379fbp+3, 0x1.2c75af2eac3aep-5, 0x1.00005a98d2ca4p-1, -0x1.0c50ce4ead0c4p+2, 0x1.e69da8f2d2f0dp-3,
        -0x1.f86f36ef80560p-1, -0x1.e2890c2db5c5dp-5, 0x1.87a9f383f0bafp+0, 0x1.1347304039abfp+2, -0x1.d6fb7e90ff972p+0, 0x1.cc77a7d749fe5p-1,
        -0x1.aa56b5ef3ab5ep-4, 0x1.28bcdfefbf402p+2, 0x1.b17edc7ef177ap-1, -0x1.1e3c968943e10p+0, -0x1.a1d5eb597fce1p-3, 0x1.3406af46aa088p+0,
        0x1.d022706d50657p+2, -0x1.2105681ecd4aap+2, -0x1.eb285f9a9a4aap-3, 0x1.e6933a0407cc8p-3, 0x1.ec5436b8f9b13p+0, 0x1.543cdead9fe0ep-1,
        -0x1.54a3e7d135116p+0, -0x1.b5817184a79a1p-2, -0x1.51539b888722ap+0, 0x1.a69de8b3b3205p+0, -0x1.e88f1aba96696p-4, 0x1.f6306caf55c38p-2,
        0x1.4dcf50e09830cp-5, 0x1.82073de1e2de8p+1, 0x1.0deafee6fb4c4p-1, -0x1.b644e93e1c9b4p+0, -0x1.ba9cced83fc79p-1, 0x1.9f735c182ecafp-2,
        0x1.ceb3969ae1983p-1, -0x1.3d72d78df0eefp-2, 0x1.02c5dac02a7d0p-4, 0x1.b47ae147ae148p-4, 0x1.79e8236a6853ap-4, 0x1.358057a934415p-2,
        -0x1.b1742a7447d08p-1, 0x1.5279dd3bafd97p-3, -0x1.035052feaa957p-2, -0x1.361acde19fc2bp+1, 0x1.42081eb272ae7p-2, 0x1.d6df71eafee70p+0,
        -0x1.20946d09ee965p-2, 0x1.f6d3a1d323feep+2, 0x1.635275ee99a63p+0, -0x1.312e62131a8efp+0, -0x1.8840116807505p-2, 0x1.066322e507563p-1,
        0x1.d1ec13b9f127fp+2, -0x1.4e241c3efae79p+1, -0x1.d530489d27c39p+0, 0x1.d20479e2442d5p-1, -0x1.acafd5454152bp+1, -0x1.2b8b30f6171e0p-4,
        -0x1.02d2999567dbbp+0, -0x1.b2acaaee55b39p-4, 0x1.5b9c51dabe271p+0, -0x1.dec84b5dcc63fp+3, -0x1.172a305532618p+1, 0x1.3dfe7e1fc08fap+1,
        -0x1.4bb256ffc115ep-2, 0x1.f3205bc01a36ep+1, 0x1.2de43ed959a31p+0, -0x1.1b31c219eb639p+0, -0x1.8ad65ff3859e4p-3, 0x1.2e00e27e0ef9ap+0,
        0x1.7cc60029f16b1p+4, -0x1.37b1897a67a53p+2, -0x1.4a6c2acb85a4fp+0, 0x1.244af5c797d9ap-2, 0x1.0a1bc98a222d5p+1, 0x1.0695e9e1b089ap-1,
        -0x1.57c2b94d94079p+0, -0x1.d42bd13f2254cp-2, -0x1.cdb38d60a6330p+0, 0x1.1d62cfd8f0c78p+1, -0x1.ea1f3db2e8f60p-4, 0x1.2388e5166fae1p-1,
        0x1.87799bf8439e1p-7, 0x1.799d3458cd20bp+1, 0x1.313d717a969f1p-1, -0x1.eff2b239a38fcp+0, -0x1.142dbe7f2c301p+0, 0x1.16d8ec95bff04p+1,
        -0x1.407c84b5dcc64p+0, -0x1.6e5fd8adab9f5p-2, 0x1.05855970b49e0p-2, 0x1.4b00ea60b170ap-4, -0x1.e3a698859d635p-2, 0x1.e1189953f97c6p-4,
        -0x1.dbc8f32378ab1p-1, 0x1.cd069397f7d8fp-4, -0x1.b564c729f59cdp+0, 0x1.d5350092ccf6cp+0, 0x1.07b4f61672325p-1, 0x1.db82c9737bf8ap-1,
        -0x1.65bd944aa53fcp-3, 0x1.f2cddd6e04c06p+2, 0x1.7fb3743632c1fp+0, -0x1.0f10cb295e9e2p+0, -0x1.65eafb8bfcf8ep-2, 0x1.22a055757d5aap+0,
        -0x1.04709fa54c554p+2, -0x1.3746f587d6f97p+3, -0x1.88bcc872caf8bp-1, 0x1.8295025b24130p-1, -0x1.06b95e5aff2a1p+2, -0x1.a5d5c7c82b277p-5,
        -0x1.145846e8f29d4p+0, -0x1.1eb77b2bf048dp-3, 0x1.0ee2c98e53eb4p+0, 0x1.bda747d805e5fp+3, -0x1.3fc2f5b375e3bp-1, 0x1.312c59fb1e18fp+0,
        -0x1.0813371469439p-2, 0x1.01f75d9a0f0a6p+2, 0x1.066aec0724b77p+0, -0x1.17d944aa53fc0p+0, -0x1.b8689f25ca94ep-3, 0x1.36008e9b38d61p+0,
        0x1.acb417ca2120ep+1, -0x1.01f12c27a6373p+2, -0x1.12958892e118bp-1, 0x1.279cd4b77cd97p-2, 0x1.313f7ced91687p+0, 0x1.45c9c17f91b09p-1,
        -0x1.687df5cf2495ep+0, -0x1.192aafd6f2c08p-1, -0x1.5c374ff865d7dp+0, 0x1.bcf765fd8adacp+0, -0x1.343f7a6952a9fp-3, 0x1.34bc9978e269fp-1,
        -0x1.ccc9f261745c5p-18, 0x1.53fb1e18efbb1p+1, 0x1.cce50903b4c06p-1, -0x1.15fa54c554328p+1, -0x1.3b5a964e8b7e5p+0, 0x1.dc432ca57a787p+0,
        0x1.27fd29e1d0bffp-5, -0x1.75c39515a65a7p-1, 0x1.9459e6fc22fbbp-3, -0x1.5eb2459594041p-8, -0x1.279d833325c74p-3, -0x1.830813cab81f9p-2,
        -0x1.48df47f993d53p+0, -0x1.8c7b45f17bd8cp-3, -0x1.7e82e87d2c7b9p+0, -0x1.090c564f97edcp+1, 0x1.308a265f0f5a1p-2, 0x1.9c13c40222effp-1,
        0x1.c19fc2a8869c6p-4, 0x1.ba1c044284dfdp+2, 0x1.d1c209246bf01p+0, -0x1.a8604fcbf02e0p-1, -0x1.59976c98af8edp-2, 0x1.076d43d03968dp+0,
        0x1.58dac258d5843p+0, -0x1.e9ed959a30985p+2, -0x1.a57edc7ef177ap-1, 0x1.7d3a7b26110bcp-2, -0x1.36404ea4a8c15p+2, -0x1.7def2693e87fbp-3,
        -0x1.256249a133c1dp+0, -0x1.2f1fb5a7ed197p-3, 0x1.0d27f5e84f095p+0, 0x1.0cb31e3a7daa5p+3, -0x1.6831ceaf251c2p+0, 0x1.3d9b4dcebfec1p+0,
        -0x1.42ef286c5ac72p-5, 0x1.a54e7ee9142b3p+1, 0x1.0f6a0dbad3a60p+0, -0x1.11d13d74d594fp+0, -0x1.a355a54e02c25p-3, 0x1.e336ac647778ep-1,
        0x1.7cc2e33eff195p+3, -0x1.01b645a1cac08p+2, -0x1.dfd9e25f05491p-1, 0x1.f88666b6ee3e3p-3, 0x1.c86c43f5f9160p+0, 0x1.3f3bbef2ef764p-1,
        -0x1.cb23571d1d474p+0, -0x1.cc164840e171ap-1, -0x1.2c56abde3fbbdp+1, 0x1.6347ae147ae14p+1, -0x1.20dbd01fe87dbp-4, 0x1.11e13b18dac26p-1,
        -0x1.f4761e57aed6fp-18, 0x1.e6b8305d95dd5p+0, 0x1.ccde997deae77p-1, -0x1.a1207d4e09785p+0, -0x1.a7993d5347a5bp-1, 0x1.22add590c0ad0p+1,
        -0x1.2007789a45910p+0, -0x1.6cd614742b4b0p-2, 0x1.8ef59bf8ef6a8p-3, 0x1.bea995dd6ed2fp-10, 0x1.6d2253111f0c3p+0, -0x1.7eb158d2ffecbp-2,
        -0x1.b8c258d5842b7p+1, -0x1.afb9cf9a06a6ep+0, -0x1.83d96638433d7p+0, -0x1.636c5fa4ab459p-1, 0x1.fda031634f5abp-2, 0x1.24fcd67fd3f5bp+0,
        -0x1.5e652afd03cc4p-5, 0x1.d4bfec13b9f12p+1, 0x1.d1e9af5ba2be0p+0, 0x1.4158b827fa1a1p-2, 0x1.f0fdb3f565725p-3, 0x1.8b294dd72367ep-1,
        0x1.6137f38c5436cp+1, -0x1.cdd434a01abd2p+2, -0x1.639b994e1a3f4p+0, 0x1.110a9300f9244p-1, -0x1.287cf1c3265aep+1, -0x1.0dfcb41b251f7p-2,
        -0x1.7326394face68p+0, -0x1.9b6c29f4c6102p-2, 0x1.22396073de1e3p+0, 0x1.0ea29845dc832p+1, 0x1.fe31e47e9a39dp-5, 0x1.60f1b25f633cep+0,
        -0x1.684eab5ebdfb8p-3, 0x1.e3aa3344d0ea7p-1, 0x1.2a3e8dda48b65p+0, -0x1.0ca6ca03c4b0ap+0, -0x1.0bac99509e7e0p-2, 0x1.e5094375a0961p-1,
        0x1.ea031ceaf251cp+3, -0x1.2dc26138fffbdp+2, -0x1.cc6d506573216p-1, 0x1.f055ab2d3fd43p-3, 0x1.d46104fd95c27p-1, 0x1.21546b921f51dp-1,
        -0x1.30f041461b6d4p+1, -0x1.4a6f3f52fc265p+0, -0x1.a8766c6de7642p+1, 0x1.cb24bfd2e9468p+1, -0x1.3314343f77ba2p-5, 0x1.c992dce6f643cp-2,
        -0x1.e4009e40549f8p-18, 0x1.ca098915bdd76p+0, 0x1.ccdd682583474p-1, -0x1.5555b4677b396p+0, -0x1.df06f33948203p-1, 0x1.a402107b78466p+1,
        -0x1.21ad5bee3d5fep+1, -0x1.ffd42b65df57fp-3, 0x1.45fd1f7aef8a6p-3, 0x1.0a028f73c8462p-7, 0x1.586bdf4c2b51cp+0, -0x1.135be934e25fep-2,
        -0x1.a735c9e6687f4p+2, -0x1.6794d94078961p+1, -0x1.5f3d640e9d51bp+1, 0x1.0158c8eef1bacp+0, 0x1.afc002b9eea3bp-2, 0x1.0e18def416bdbp+0,
        -0x1.7185e45b08e53p-4, 0x1.786d373affb05p+1, 0x1.7eca03c4b09eap+0, 0x1.4048f10a99b6fp+0, 0x1.e4996211421cbp-5, 0x1.24918e325d4a6p+0,
        -0x1.1f798bdd18747p-2, -0x1.55780baa582dcp+2, -0x1.64b6050a2afc3p-1, 0x1.06a224829647dp-1, -0x1.0d8aa1af11d0ep-1, 0x1.d209825fc130bp-4,
        -0x1.848c7192ea52fp+0, -0x1.29575e8ba691dp-1, 0x1.2df23465625a7p+0, 0x1.90b87bdcf0308p+3, -0x1.272a1f8e3ac0cp+1, 0x1.bf73987e10a71p-3,
        -0x1.3cb6f6a1b26cdp-2, -0x1.863d4f15e7c8dp+0, 0x1.beae11f6a2893p-1, -0x1.09b317efe0ce1p+0, -0x1.a7125dd095af3p-3, 0x1.4bc54e534a29fp-1,
        0x1.88237a837ed01p-5, -0x1.2c934267839cep+1, -0x1.f448a738be8d7p-6, 0x1.9fb2a42c9a92cp-2, 0x1.502773e24febdp+0, 0x1.57ba2a32d9712p-1,
    },
    {
        -0x1.1f08787485e3ep+0, -0x1.5e3f0d5c09155p-3, -0x1.ba927913e8145p+3, 0x1.d81c193b3a68bp+3, -0x1.010fa4e3a4aaap-5, 0x1.09212513b5bf7p+0,
        0x1.4c99b69fe4b75p-5, 0x1.4e3e468cac4b5p+2, 0x1.000dc69220289p-1, -0x1.2c2d38476f2a6p+0, -0x1.8133f77e513ebp-3, 0x1.d2266772d5e07p+2,
        -0x1.7193c03bc4d23p+2, -0x1.72be1b033b9ecp-4, 0x1.d256077391c81p-1, -0x1.007a0de31791fp-6, 0x1.8c711d798d8a9p+2, 0x1.e01ccf439f920p-2,
        -0x1.1fc58ab92c062p+0, -0x1.3baeab7995ee1p-2, -0x1.be72e77e28fadp-3, 0x1.5485d31337eb3p+0, -0x1.cd07e32350672p-2, 0x1.785b18548a9bdp+0,
        0x1.b8a719ed8e79bp-12, -0x1.2e5b0ff10ecb7p+2, 0x1.227a41e57d9dcp+0, -0x1.146e5cd4ed2ccp+0, -0x1.79ee283c3438cp-4, 0x1.77221858bc59cp+0,
        0x1.594ea077036cap+0, 0x1.be3cf47d14fe9p-2, 0x1.c583d790752dbp+0, 0x1.0a1f19310fa8ap-7, 0x1.83ac5c13fd0d0p+2, 0x1.f83f191a83390p-3,
        -0x1.162fcefaa4767p+0, -0x1.157e1d3c50e92p-2, 0x1.1fe43675ddd2bp+1, -0x1.96b87bdcf0308p+1, -0x1.c8d71f36262ccp+2, 0x1.1cd045fe11127p+0,
        -0x1.3e74221963061p-7, -0x1.3234e3369b9d8p+1, 0x1.dedc99c96a41cp-1, -0x1.12372606fac60p+0, -0x1.04894c447c30dp-3, 0x1.a4f5b1c864884p+0,
        0x1.14e6fb4c3c18bp+2, -0x1.1f51bd61f5be6p+1, 0x1.9c6dd69d30271p+0, 0x1.00c152e87ca31p-7, 0x1.9b4cd31769a91p+1, 0x1.50eb09ceb5db2p-1,
        -0x1.224628027d88cp+0, -0x1.77d16ac13efa1p-3, -0x1.8a56191148fdap+3, 0x1.a27ea5f84cad5p+3, -0x1.34077ea475c0ap-5, 0x1.0d18f3eccc469p+0,
        0x1.15f3671562e8bp-5, 0x1.5470a808c825ap+2, 0x1.4ce1c8dd54039p-1, -0x1.1db9f98b71b8bp+0, -0x1.2a6abd0d3c28ap-3, 0x1.5bf0dc768dfbdp+2,
        -0x1.47504c48adeecp+2, -0x1.2607205abe678p-4, 0x1.1032477ae8d47p-2, 0x1.487300a89c6bep-3, 0x1.e7a3e7d135116p+2, 0x1.3ebd82acee0a3p-2,
        -0x1.372e6a76965f5p+0, -0x1.5b4cf14a5a972p-2, 0x1.cd0b1c93b47d5p-2, 0x1.481711947cfa2p+0, -0x1.a3685ce0aba6ep-2, 0x1.2fe121ee67514p+1,
        -0x1.973affb04ee7cp-3, -0x1.e799aa60913a5p+1, 0x1.413d96638433dp+0, -0x1.ee717664e12b3p-1, 0x1.3c1798780676ep-5, 0x1.546f303983af5p-2,
        0x1.8aaf78feef5edp+0, 0x1.34b6ce5dc684bp-1, 0x1.e08bab9a4d1dcp-3, 0x1.8f9c98519afd4p-2, 0x1.d0d5cfaacd9e8p+2, 0x1.154c1f93433e4p-3,
        -0x1.26ec39799e519p+0, -0x1.431521d034606p-2, 0x1.14e52deca2553p+1, -0x1.4ec5f394b7b29p+2, -0x1.dc6412cf0f9d3p+2, 0x1.1fb906466b1e6p+1,
        -0x1.4e47205001a01p-3, -0x1.b9ae3e6c4c597p+0, 0x1.08e2b063e07a3p+0, -0x1.0d46d3f9e7b81p+0, -0x1.0c61bd8a39aa4p-3, 0x1.8e10adcd2d44ep+0,
        0x1.5452bd3c36113p+3, -0x1.c78cf398e9707p+1, 0x1.5a547827590a6p-1, 0x1.24a4243716ed8p-3, 0x1.45547e06961c3p+1, 0x1.0005194474a41p-1,
        -0x1.282c3c9eecbfbp+0, -0x1.af076f600a2bdp-3, -0x1.1ee4f765fd8aep+4, 0x1.22cdc8754f377p+4, -0x1.919390c102ea1p-7, 0x1.4dc2996d23efdp-1,
        0x1.bcb4bc34cf14ap-4, 0x1.3c9f90539fba4p+2, 0x1.20849b04d3a45p-1, -0x1.2f0c67168f8e8p+0, -0x1.bff4e2958bedep-3, 0x1.7714f483cafb4p+2,
        -0x1.6936a400fba88p+2, -0x1.6cd3cdf2e793ap-5, 0x1.5851dabe2717ap-1, 0x1.1638dc3f867dbp-6, 0x1.af7f13059641fp+2, 0x1.454d4a35ae37bp-1,
        -0x1.24a24463065f9p+0, -0x1.0ecd0e3b2c260p-2, 0x1.def44fc8952fap-1, 0x1.d9f36fcec4f49p-1, -0x1.b841aac53b081p-4, 0x1.a9c2f405f6ba0p+0,
        0x1.9982e8a81f995p-5, -0x1.065d41fa76534p+1, 0x1.a15281ad13c9ep-1, -0x1.0566f0cfe1544p+0, 0x1.961e248342145p-6, -0x1.5e0b8066c2accp+0,
        -0x1.711e5b09e6deap-4, -0x1.0016aceaaf35ep-1, 0x1.619f7220aecc3p-5, 0x1.94b55d447eb51p-2, 0x1.02b64e054690ep+3, 0x1.137673faa39fbp-1,
        -0x1.19e4a38327675p+0, -0x1.17b422b1dbafcp-2, 0x1.3dedaec4a4096p+1, 0x1.6ec636b096356p-2, 0x1.b3291b823c85cp-2, 0x1.245cf67b1c001p+1,
        -0x1.de243818a034fp-5, -0x1.a6c460ed80a18p+0, 0x1.897e77d523b36p-1, -0x1.12e8af81626b3p+0, -0x1.5d5be0d1668f8p-3, 0x1.2b6fb09203a32p+0,
        -0x1.1e38fb1e43e2ep-9, -0x1.4079e16d6dc1ap+2, 0x1.dac2084dac5b4p-3, 0x1.1871be893d2b0p-2, 0x1.17fa54c554328p+1, 0x1.55db3a4dd9a7ap-1,
        -0x1.35240746455ebp+0, -0x1.0fb0acdb95bd7p-2, -0x1.2024d6e47dc38p+3, 0x1.1f8b04ab606b8p+3, -0x1.27b6aa6df49c9p-7, 0x1.b591976c98af9p-2,
        0x1.1a3ba84cbac3bp-3, 0x1.13b0813cab820p+2, 0x1.0fd7a497239d9p-1, -0x1.47533f42352ebp+0, -0x1.68129604b9a32p-2, 0x1.3ea18372e6a77p+1,
        -0x1.d710129cbab65p+0, -0x1.01c9a956d0f22p-4, 0x1.af751a5e50177p-1, -0x1.29a77baf78d40p-4, 0x1.1bd4e4c942d49p+2, 0x1.6a615732ecbc5p-1,
        -0x1.267c393682731p+0, -0x1.a06232faff0f4p-3, 0x1.a14bc4fa70740p-1, -0x1.95d4ac951ee09p-1, -0x1.4ad9711ffdcc5p-2, 0x1.4aab7995ee137p+0,
        0x1.753685ce0aba7p-3, 0x1.9e7f8012dfd69p+0, 0x1.8126054d46dabp-1, -0x1.0093532e7b3d9p+0, -0x1.fac085c1a073dp-6, -0x1.179f340d4dc66p+0,
        0x1.690bbf50e3476p+1, 0x1.cd4195cc857f3p-2, -0x1.063299b03fce5p-1, 0x1.b11ebbace9d87p-2, 0x1.025f676ea4229p+2, 0x1.2b307c9f8dcf6p-1,
        -0x1.1684ad794a6ecp+0, -0x1.f284b78a4568cp-3, 0x1.d13c03bc4d22dp+0, -0x1.820895d0b73d2p+2, -0x1.37ee06d938152p+2, 0x1.0c1c0ca600b03p+1,
        0x1.e5454ebea9f46p-4, 0x1.d5ad60f6badcep-3, 0x1.74f00ef1348b2p-1, -0x1.12806af46aa08p+0, -0x1.4ab191dde3758p-3, 0x1.aadc824c75fa6p-1,
        0x1.5bcc100e6afcdp+3, -0x1.afbfd71b04684p+1, 0x1.7255320b95e05p-6, 0x1.0c8a6cd5ec304p-2, 0x1.3c420f6f08cc5p+1, 0x1.6a6ca397495d4p-1,
        -0x1.438bac710cb29p+0, -0x1.4fc11c9561fc7p-2, -0x1.558793dd97f63p+2, 0x1.4694ccab3edd9p+2, 0x1.0f525867752f3p-9, 0x1.713095ca01407p-2,
        0x1.4e8690a859500p-3, 0x1.e522af5771002p+1, 0x1.fff2f8b08065fp-2, -0x1.81f394b7b2895p+0, -0x1.4b0b24f7304dap-1, -0x1.7deb9e492bc30p+1,
        0x1.0d91d9b1b79d9p+2, -0x1.e0c58d3d6ac4ap-5, 0x1.8a7ea9534b00bp-2, -0x1.27da9790aadd9p-4, 0x1.0af5771001d5cp+0, 0x1.539085f4a1273p-1,
        -0x1.0a98fe69270b0p+0, 0x1.03231808098edp-4, 0x1.ee23e9ea14057p+1, -0x1.651cc96462802p+2, -0x1.62585cb867bb0p-3, 0x1.26e160d887ebfp+1,
        0x1.f3e874f3f2d67p-5, 0x1.d26ab5807fed2p+2, 0x1.c8808ad4dab84p-1, -0x1.0cc3b0c4588a0p+0, -0x1.2269311c01be4p-2, -0x1.26b9884c6a3bep+1,
        0x1.ae65e4606748ep+2, 0x1.bfdb3f565724bp-2, -0x1.3614f0520d131p+1, 0x1.63f6fecf7e57fp-1, -0x1.5119ce075f6fdp+1, 0x1.a0dd9dd5687ccp-2,
        -0x1.0dda9c99285a9p+0, -0x1.ee3bcd35a8588p-4, 0x1.c3be76c8b4396p+0, -0x1.2ef7878b7a1c2p+3, -0x1.b7ef30a4e379bp+1, 0x1.b285c24c404a7p+1,
        -0x1.4dcf9eb93e24bp-4, 0x1.be328f9f44d44p+1, 0x1.b401315867a02p-1, -0x1.1290795f676eap+0, -0x1.426202539756dp-3, 0x1.c58cc49f00e1ap-3,
        0x1.aa2a454de7ea6p+3, -0x1.f52b3461309c8p+1, -0x1.3adf82b1f687bp+0, 0x1.40e26d4801f75p-1, 0x1.762d72ffd1dcdp+1, 0x1.4da950c6c1f0dp-1,
        -0x1.4b23033a4723bp+0, -0x1.786ffce81d8b3p-2, -0x1.a763f141205bcp+3, 0x1.a08c5436b8f9bp+3, -0x1.6c0df1e572fc7p-12, 0x1.954c3a6b35d90p-2,
        0x1.0dd1e53a81dc1p-3, 0x1.cef42fe82517ep+1, 0x1.ffd8f0c77dd87p-2, -0x1.c1f86e3b46fdfp+0, -0x1.a3f7fa7800c2ap-1, 0x1.47b2702a3486fp+1,
        -0x1.5675bc44bf4cbp+0, -0x1.17a87859adf14p-5, 0x1.20696bd46470cp-1, -0x1.64d2ddb2f9112p-5, 0x1.770885e07f314p-1, 0x1.2546257e3eca4p-1,
        -0x1.c34eb646788a5p-1, 0x1.92981d98973b2p-4, -0x1.14a0506cffddap-2, -0x1.4c74c8ffb8b26p+0, -0x1.134f3a7ad02adp-4, 0x1.94e8a71de69adp+0,
        0x1.4f76e0b206f8cp-5, 0x1.a32163fdd65a1p+2, 0x1.f203fa6083ce5p-1, -0x1.202b734b51373p+0, -0x1.0ce3af6761383p-2, -0x1.1e79321b053f0p-2,
        0x1.6ca37ac3eb7ccp+1, -0x1.138f89a052457p-5, -0x1.ac3a860dcb9aap+0, 0x1.78514a756f17ep-1, -0x1.b568a50507a6cp+0, 0x1.6c51eee01d0bbp-2,
        -0x1.0b7ab324851a8p+0, -0x1.5eccb6fd57af1p-3, 0x1.6b186f628e6a9p-1, -0x1.119b8cb8e086cp+2, -0x1.8355ac03ff690p-1, 0x1.3def8ceb356dap+1,
        -0x1.3eb9108259362p-4, 0x1.5579af1886df8p+1, 0x1.bde8419d5941cp-1, -0x1.113e81450efddp+0, -0x1.3c26f7bb8de02p-3, 0x1.8dcf6e67bca7cp-2,
        0x1.ba9d4d834091cp+2, -0x1.100c069e7fb26p+2, -0x1.4e1e08ff83028p-1, 0x1.460f974cb83f7p-1, 0x1.55ffac1d29dc7p+1, 0x1.503acc84a870dp-1,
        -0x1.5c404a72ead92p+0, -0x1.bc0251e9d79f9p-2, -0x1.cdbfdb4cc2507p+3, 0x1.c9253111f0c35p+3, -0x1.05828b601af2dp-8, 0x1.d70d8b02fde14p-2,
        0x1.a315ff45c5dcfp-4, 0x1.af143bf727137p+1, 0x1.ffe9b7bf1e8e6p-2, -0x1.06ee49f51697fp+1, -0x1.109320d9945b7p+0, -0x1.924db4beb90ddp-1,
        0x1.1b7c6759ab6d0p+1, -0x1.345b2bcab418dp-5, 0x1.b3719a770f2b1p-1, -0x1.59f1d920c3192p-5, 0x1.bf072c442ba90p-4, 0x1.e492c2e5c33ddp-2,
        -0x1.ca713d59fda25p-1, 0x1.ad4bad7d7c2cap-4, 0x1.7b36049ecb31cp+0, -0x1.0e45d41fa7653p+2, -0x1.5520c3c4e64e8p-5, 0x1.332664ee9721fp-1,
        0x1.027532b203f3bp-4, 0x1.ca0a5efe93187p+2, 0x1.111212513b5bfp+0, -0x1.07be878fabda1p+0, -0x1.1c6ff98d1f37dp-2, -0x1.ac166d29cf066p-1,
        0x1.671d25aab4741p+2, 0x1.7d2e946801712p-3, -0x1.2a25cec6a2106p-1, 0x1.57deb52c9d170p-1, -0x1.a286162f166e0p+1, 0x1.2b373cad2f789p-2,
        -0x1.187b45f17bd8cp+0, -0x1.92cf8868efadap-3, 0x1.4296c75742063p-1, -0x1.c84b380cb6c7ap+2, -0x1.786b7dfd5be0dp-1, 0x1.667caea747d80p+0,
        -0x1.ca96d65f8c715p-8, 0x1.7083a96d4c33bp+1, 0x1.c69f3ef508554p-1, -0x1.0d8d25edd0529p+0, -0x1.3dd74babcffd0p-3, 0x1.de1f1f7ff807ep-3,
        0x1.4d1a75cd0bb6fp+3, -0x1.1b49d388a8b09p+2, -0x1.6413efa10d2b6p-2, 0x1.405caafbc1acep-1, 0x1.39bf37b8d3f18p+1, 0x1.506bf6c91f992p-1,
        -0x1.61f5be5d9e40dp+0, -0x1.eea5ae7ad22e3p-2, -0x1.625e74299d884p+3, 0x1.68e9ccb7d4174p+3, -0x1.be3dc88d77f83p-6, 0x1.b212e83a109d0p-1,
        0x1.7d1c9c7f0d628p-9, 0x1.a52aa5c5f7c67p+1, 0x1.7ad38476f2a5ap-1, -0x1.1d8df7a4e7ab7p+1, -0x1.29d798d8a979ep+0, -0x1.40a31a4bdba0ap+3,
        0x1.681bda5119ce0p+3, -0x1.08eb30bb08d51p-5, 0x1.37751db94e6acp-2, 0x1.fb4f050fa324fp-9, 0x1.62b38278eba43p-2, -0x1.69a3a286fe0b9p-4,
        -0x1.7d3e707e175d1p+0, -0x1.5c5e4e69f05eap-2, 0x1.796577531db44p+1, -0x1.032372606fac6p+3, 0x1.73d8dd51545b7p-4, -0x1.459d7774aba38p-2,
        0x1.e46286ddd532dp-2, 0x1.b10157eed45e9p+2, 0x1.70b20fb224aaep+0, -0x1.3dc259ac43c05p-1, -0x1.5c5dc17c36b24p-3, -0x1.2ce822e98efa6p-4,
        0x1.2b337867f0aa2p+3, 0x1.3d3a52e22523ap-3, 0x1.502e44b6e935cp+0, -0x1.2eedb148e2c7ep-3, -0x1.47a0663c74fb5p+2, 0x1.7bc1849a2e141p-3,
        -0x1.39f383f0bae8ap+0, -0x1.b3e029a0e339fp-3, -0x1.508164ef6de18p-3, -0x1.2c3c148344c38p+3, -0x1.f16fe49469aefp-2, -0x1.1996dfaaf5e27p-3,
        0x1.2cea39c51dabep-1, 0x1.ee6013660e51dp+1, 0x1.bd72474538ef3p-1, -0x1.07d5454152b0ap+0, -0x1.8b9b0905623f9p-3, 0x1.79ffea308ae24p-2,
        0x1.553eea209aaa4p+3, -0x1.0fad8e4324420p+2, -0x1.e114bd7c4cd7ap-5, 0x1.ad60a63305101p-2, 0x1.763da2f8bdec6p+0, 0x1.570365e60de67p-1,
        -0x1.9b4dcebfec13cp+0, -0x1.6d9425bc522b4p-1, -0x1.6fdc5d6388659p+3, 0x1.75e58a32f4491p+3, -0x1.6fea53706a764p-6, 0x1.8b35dc5adf49ap-1,
        -0x1.182cf0b2f9342p-17, 0x1.53c4fc1df3301p+1, 0x1.ccdcd7dccb479p-1, -0x1.0cdcfcc5b8dc5p+1, -0x1.037b6bb129025p+0, -0x1.063abc947064fp+4,
        0x1.14ab6ae7d566dp+4, -0x1.0304c231934afp-6, 0x1.9cbae13cf14d1p-5, -0x1.0ada18e5aa136p-6, 0x1.c338b47c73eeep+0, -0x1.3fabf4e5f08a4p-2,
        -0x1.9d38ac18f81e9p+1, -0x1.75a250f840182p+0, 0x1.db2b51bd61f5cp+2, -0x1.7e2ac322291fbp+3, 0x1.93f3b294bd3bep-5, 0x1.4c7205001a013p-1,
        0x1.6fac66fbb79bep-2, 0x1.045f5f0b28523p+2, 0x1.9cf01fb82c2bdp+0, 0x1.05e6aef62230bp-3, 0x1.4892f133df559p-5, -0x1.17c432ca57a78p+1,
        0x1.74a7c5ac471b4p+3, 0x1.bb66b3684cc58p-6, 0x1.4e6a40e67a1d0p-3, -0x1.6535237855265p-7, -0x1.abd9a95421c04p+1, 0x1.3a1478dde248ep-6,
        -0x1.66789e774eebfp+0, -0x1.2158edd7df4f8p-2, 0x1.aad1866ff129ap-2, -0x1.7eb0dd82fd75ep+3, -0x1.6ff9622c1a0f5p-7, 0x1.7d9c0d11607a9p-3,
        0x1.b488da2eb51f3p-2, 0x1.229118c197e56p+1, 0x1.f31edee858439p-1, -0x1.047b99d451fc5p+0, -0x1.275310484c9ffp-2, 0x1.6b01f171c7c38p-2,
        0x1.eb3cddd6e04c0p+3, -0x1.4096787ce95fbp+2, 0x1.357745b1baf89p-3, 0x1.2aa857a27e44bp-2, 0x1.93f3534953303p-1, 0x1.424ca4f440af2p-1,
        -0x1.03fc43b2dd378p+1, -0x1.138c21e1d2179p+0, -0x1.15250d6b228ddp+3, 0x1.199c3265add9cp+3, -0x1.847052228c9cep-6, 0x1.25af40cacb6adp-1,
        -0x1.1b3e53982a2adp-17, 0x1.1fd462c343b71p+1, 0x1.ccdd93c46d82cp-1, -0x1.455e17e34b945p+0, -0x1.90d6395d18dfdp-1, -0x1.7f6f2a5a469d7p+3,
        0x1.9414b9cb6848cp+3, -0x1.eecb0edc91bbdp-7, 0x1.54ac0ee723903p-3, 0x1.ffe6ea2a36d28p-13, 0x1.08c9320d9945bp+1, -0x1.02358ca9c70e4p-2,
        -0x1.a674afd545415p+2, -0x1.584dca8e2e2b9p+1, 0x1.9d0d2806af46bp+2, -0x1.32f7c88e79aaep+3, -0x1.22e96ec402f9bp-5, 0x1.535e95b78cc9ap+0,
        -0x1.365fd8adab9f5p-6, 0x1.c0c9f2fdb8fdep+1, 0x1.783fd50225743p+0, 0x1.979ea71f941a0p-1, -0x1.97606ed5a0b0ep-3, -0x1.57b5e0f7fcfc4p+1,
        0x1.4af41f212d773p+3, 0x1.a94efe6ad48a3p-3, -0x1.89d92b7fe08afp-1, 0x1.3caaa483d8673p-1, -0x1.f82b734b51373p+0, 0x1.3acfea638b95ap-5,
        -0x1.7585cee17a030p+0, -0x1.fc512c427e29dp-2, 0x1.0f647baa9b49ap+0, -0x1.98de2ac322292p+3, -0x1.ed4a035950d43p-1, 0x1.1f46e9c95cd5cp-1,
        -0x1.a09f2c80918adp-3, 0x1.690d9d7774abap-2, 0x1.00c7c0f451761p+0, -0x1.058548a9bcfd5p+0, -0x1.056df09e632cfp-2, 0x1.04d0d23ffe47cp-4,
        0x1.449cac083126fp+4, -0x1.27e2d1f1cfbb9p+2, -0x1.89493f6419043p-6, 0x1.b35880ca95baep-2, 0x1.ed9d2a47d226bp-1, 0x1.374fae93fca1ap-1,
        -0x1.1f08893b7d849p+0, -0x1.5e3e369c743f7p-3, -0x1.ba927913e8145p+3, 0x1.d81c193b3a68bp+3, -0x1.010cafe6b8057p-5, 0x1.09212513b5bf7p+0,
        0x1.4c987f3d4ce79p-5, 0x1.4e3e468cac4b5p+2, 0x1.000dc69220289p-1, -0x1.2c2d38476f2a6p+0, -0x1.81331352c31b7p-3, 0x1.d2266ba493c8ap+2,
        -0x1.7193c03bc4d23p+2, -0x1.72bd9a29e251ap-4, 0x1.d25600bd95216p-1, -0x1.008327e8266f8p-6, 0x1.8c711d798d8a9p+2, 0x1.e01ccf439f920p-2,
        -0x1.1fc59b8023a6dp+0, -0x1.3bae2bf7d58f1p-2, -0x1.be72e77e28fadp-3, 0x1.5485d31337eb3p+0, -0x1.cd07d5b75719cp-2, 0x1.785b18548a9bdp+0,
        0x1.b40fff8bedb2cp-12, -0x1.2e5b0ff10ecb7p+2, 0x1.227a41e57d9dcp+0, -0x1.146e6d9be4cd7p+0, -0x1.79ebbc2636758p-4, 0x1.77221858bc59cp+0,
        0x1.594ea077036cap+0, 0x1.be3cf47d14fe9p-2, 0x1.c583d790752dbp+0, 0x1.09ecbffeaa8cdp-7, 0x1.83ac5c13fd0d0p+2, 0x1.f83f0bae89ebap-3,
        -0x1.162fdfc19c172p+0, -0x1.157d6ec0a7fb6p-2, 0x1.1fe43ed959a31p+1, -0x1.96b87bdcf0308p+1, -0x1.c8d71f36262ccp+2, 0x1.1cd045fe11127p+0,
        -0x1.3ea495f6f7c3ap-7, -0x1.3234e3369b9d8p+1, 0x1.dedc99c96a41cp-1, -0x1.12376922d948ep+0, -0x1.0487e1e13107ep-3, 0x1.a4f5b1c864884p+0,
        0x1.14e6fb4c3c18bp+2, -0x1.1f51bd61f5be6p+1, 0x1.9c6dd69d30271p+0, 0x1.00a2742b177d4p-7, 0x1.9b4cd31769a91p+1, 0x1.50eb09ceb5db2p-1,
        -0x1.201d6cf850df1p+0, -0x1.63003d3ca1710p-3, -0x1.88f8df7a4e7abp+3, 0x1.a3be0ded288cep+3, -0x1.221cbacbc3627p-5, 0x1.01680e0653006p+0,
        0x1.53cac2dc5e0f5p-5, 0x1.5447dc37a3db4p+2, 0x1.35d8d4420c141p-1, -0x1.19ed06fef7c24p+0, -0x1.233f4fa128035p-3, 0x1.5f059210385c6p+2,
        -0x1.45bfdb4cc2507p+2, -0x1.10a076ad86608p-4, 0x1.a954eb13dfb0dp-3, 0x1.4e758694da174p-3, 0x1.e7f861a60d456p+2, 0x1.37cd4d254cc0ap-2,
        -0x1.36a305532617cp+0, -0x1.3be7afa722186p-2, 0x1.1c30a0b1bbcf5p-1, 0x1.4d842b734b513p+0, -0x1.941ed0a59f616p-2, 0x1.247fdc5931ca8p+1,
        -0x1.8a42bc3d32907p-3, -0x1.e520d9945b6c3p+1, 0x1.436188b11409ap+0, -0x1.ec0fc7f41ff7fp-1, 0x1.35ec3c0f0b1c0p-7, 0x1.0f03c3d9df040p-1,
        0x1.8d9f6ec5b078ep+0, 0x1.35f3bcfb9e717p-1, 0x1.e0291aab7cf0fp-4, 0x1.7849cb252ce03p-2, 0x1.d38adab9f559bp+2, 0x1.352794997f986p-3,
        -0x1.1ea6b0d9513f9p+0, -0x1.1b34fb8a4f79cp-2, 0x1.378bb4d48882fp+1, -0x1.4eb5350092ccfp+2, -0x1.dcc925785f8d3p+2, 0x1.0fc86cebbba56p+1,
        -0x1.cb5972621d2b9p-3, -0x1.ab4b1ee243569p+0, 0x1.0a7f8012dfd69p+0, -0x1.18259e1f3a57fp+0, -0x1.228efe3524a50p-3, 0x1.d612c6ac215bap+0,
        0x1.542d6238da3c2p+3, -0x1.c7d5b24e9c454p+1, 0x1.2eed31c72268ep-1, 0x1.7cc99cc197399p-4, 0x1.4ccec41dd1a22p+1, 0x1.ffee11c0f2a3fp-2,
        -0x1.27e3b03e20cd0p+0, -0x1.bafa7f8d7ed92p-3, -0x1.999c62a1b5c7dp+4, 0x1.a5c62a1b5c7cep+4, -0x1.c529c042d0b51p-7, 0x1.9ed24fc38cb23p-1,
        0x1.81c74aaccc7c4p-5, 0x1.13527a20578e6p+2, 0x1.488c5a15f60b9p-1, -0x1.2be4cd7492791p+0, -0x1.7e3f5de3e0e59p-3, 0x1.0fecb5350092dp+3,
        -0x1.0cade8709741dp+3, -0x1.120e7ac2130a7p-5, 0x1.2f1b33622d1bcp-2, 0x1.4713b818b5ae8p-4, 0x1.daea3161a1db8p+2, 0x1.1c452aac7bf47p-1,
        -0x1.1d4855da27286p+0, -0x1.2f7e5eaab0425p-2, 0x1.e7d59720c36f0p-5, 0x1.2907182235b4fp+1, -0x1.39505e1158421p-4, 0x1.239389b52007ep+1,
        -0x1.e6ced133e4b3fp-5, -0x1.029f2778140ddp+2, 0x1.eaef25bd28eaep-1, -0x1.1215ebfa8f7dbp+0, 0x1.579e015d4d381p-5, -0x1.23f07e82bcde4p-1,
        -0x1.0053c148344c3p+0, -0x1.5b18b93469942p-2, -0x1.b63f82ccce7a5p-1, 0x1.039fc7b104197p-1, 0x1.39c725c3dee78p+3, 0x1.6972332342fb2p-2,
        -0x1.0ed352220bc38p+0, -0x1.17efb1d423026p-2, 0x1.8a51b0ccbc05dp+1, 0x1.7ed754e60b623p-1, 0x1.64d9eef43f01ap-2, 0x1.1b84ec636b096p+1,
        -0x1.09ff2e48e8a72p-2, -0x1.6be6256366d7ap+1, 0x1.d5f5e6a18a28ep-1, -0x1.1b0af5fd47beep+0, -0x1.73cc730ab9976p-3, 0x1.a6c061847f562p+0,
        -0x1.4ec00a244ec77p-9, -0x1.408a4c1ebc83bp+2, -0x1.468e71476af8ap-1, 0x1.e57aa0b00e502p-3, 0x1.e4020817fc760p+0, 0x1.342278d0cc35dp-1,
        -0x1.31b877ab32485p+0, -0x1.07400177cf447p-2, -0x1.1d6939eadd591p+3, 0x1.2c2a8869c66d3p+3, -0x1.b240c4ec2dbb2p-6, 0x1.3f29a1b9f98b7p-1,
        0x1.10f4ba26ace80p-4, 0x1.01c18b502abacp+2, 0x1.399e9ebc1849ap-1, -0x1.4ee73e681a9b9p+0, -0x1.834175ec15677p-2, 0x1.2f3ee5eedcc21p+1,
        -0x1.fa20ff540895dp+0, -0x1.4e370a833bb43p-5, 0x1.27b9170d62bf1p-3, 0x1.5025af91fe6fbp-4, 0x1.bba3b14a90471p+1, 0x1.16acbf104ba7ap-1,
        -0x1.0c67cf1c3265bp+0, -0x1.4b4f1e4b44a1fp-3, 0x1.03dff3f0fe048p+0, -0x1.3222050d85fa8p-2, -0x1.1b22871385180p-2, 0x1.36c8605681ecdp+1,
        -0x1.d60fd70d986efp-4, 0x1.85de26916440fp+0, 0x1.0a99d883ba344p+0, -0x1.1b1572580c309p+0, -0x1.8b6cbae94a86ep-5, -0x1.af16c1e364becp-1,
        0x1.a49b068123811p+1, 0x1.985359436834ap-1, -0x1.f4573a797891ep+0, 0x1.7c24f9b48c642p-1, 0x1.26b6b6e0d23d5p+2, 0x1.0a736a5ae7ad2p-2,
        -0x1.08aac96cc5fc0p+0, -0x1.00c183c36e7f4p-2, 0x1.70fa1e3eaf683p+1, -0x1.0807789a45910p+3, -0x1.b83343fa2ad3fp+2, 0x1.7977b7c7820a3p+1,
        -0x1.23def4ed7d468p-2, -0x1.a698d98039764p-1, 0x1.f80f84d841751p-1, -0x1.200e5a35d67bap+0, -0x1.80d1df5b44ca3p-3, 0x1.798efbb0e5e68p+0,
        0x1.d10b8cfbfc654p+3, -0x1.a2cdf266ba494p+1, -0x1.3b48c2e770bd0p+0, 0x1.eb034e69199f1p-3, 0x1.a7a99fa11a976p+0, 0x1.20091f6372962p-1,
        -0x1.3f23cc8de2ac3p+0, -0x1.47e9b10921e7bp-2, -0x1.96b8d82342246p+2, 0x1.974e1e71044f2p+2, 0x1.d958cfb98c095p-11, 0x1.42400fba8826bp-2,
        0x1.3d9648ac413c1p-3, 0x1.b4f5ba2be058ap+1, 0x1.ffe77d523b363p-2, -0x1.7a3b8a19c9d5ap+0, -0x1.29f1b83ea04ecp-1, 0x1.54583621fafc9p+0,
        -0x1.13e398c12c85ap-2, -0x1.76dbaee7df77dp-5, 0x1.047fad5f493bbp-1, -0x1.18de5057dc34fp-4, 0x1.cf623076c050cp+0, 0x1.43845f75b15d0p-1,
        -0x1.0bcf91a32b12dp+0, -0x1.150a5090e7188p-4, 0x1.5852ea889f765p-1, -0x1.096aceaaf35e3p+0, -0x1.46f14f6314a25p-2, 0x1.b9657fb69984ap+0,
        0x1.08f1f6d2daadep-4, 0x1.fa17ebaf10236p+1, 0x1.e22d6c49d5362p-1, -0x1.08ae536501e26p+0, -0x1.0953d1386c581p-3, -0x1.d20d7101cadb6p-2,
        0x1.5460d4562e0a0p+1, 0x1.c706c43f5f916p-1, -0x1.bbafea3df6db9p+0, 0x1.4eda9f1d67191p-1, 0x1.9bfb62e24d679p-1, 0x1.7060cf4db08d0p-2,
        -0x1.18331e3a7daa5p+0, -0x1.d35b2697437e0p-3, 0x1.262d9cf13ceeap+1, -0x1.4bd5171e29b6bp+2, -0x1.87d3e920c069ep+2, 0x1.4b9f4d37c1377p+1,
        -0x1.4b82dd9571ecbp-3, 0x1.1db456b441bb9p+0, 0x1.c60645945ec73p-1, -0x1.18765ba6efc37p+0, -0x1.7218b6b02ad59p-3, 0x1.67fc43b2dd378p+0,
        0x1.03da31a4bdba1p+3, -0x1.877460242d05fp+1, -0x1.1f03afb7e9100p+0, 0x1.2c66b89bbd605p-2, 0x1.7d03c8e25c811p+0, 0x1.466421e888143p-1,
        -0x1.4526c7eae5bc8p+0, -0x1.6bc925785f8d3p-2, -0x1.1f3a83f4eca68p+3, 0x1.2385c67dfe32ap+3, -0x1.bc195c839fc36p-9, 0x1.6c73e82f28e27p-2,
        0x1.ebf82616eafe1p-4, 0x1.8e115592d98bfp+1, 0x1.ffe4a88ba4e45p-2, -0x1.a9d30270f3882p+0, -0x1.91c219eb6390dp-1, 0x1.63e974a3400b9p-1,
        0x1.4171ce797536ep-2, -0x1.9114bacd1afb6p-6, 0x1.6dd31337eb28ep-2, 0x1.dc4e75030c4efp-7, 0x1.42f515c13264dp-1, 0x1.075133cf3a655p-1,
        -0x1.e75c72c79db8ep-1, 0x1.3e0972f0627e2p-4, 0x1.3f418d6909aedp+0, -0x1.1cc80c73abc94p+1, -0x1.e999567dbb16cp-4, 0x1.b5a719b4dcec0p+0,
        -0x1.69efa00b78af1p-4, 0x1.6c1733226c3b9p+2, 0x1.1d16ca46e08f2p+0, -0x1.164fb97bb7308p+0, -0x1.10f64f7d15d55p-2, -0x1.b98fc85f7fc25p-1,
        0x1.224ece9a2c669p+2, 0x1.ac193b3a68b1ap-2, -0x1.a13a71151611cp+0, 0x1.b22749f0e4da1p-1, -0x1.4b2fa93af74cdp+0, 0x1.7ee9c2a6d91d4p-3,
        -0x1.10986fcdee350p+0, -0x1.47a86aedb4a3ep-3, 0x1.2485ec3dab5c4p+1, -0x1.12b764f11b60bp+3, -0x1.898b2e9ccb7d4p+1, 0x1.11d9cae21101bp+1,
        -0x1.097579ffa05ebp-2, 0x1.f0050bd87b56cp+0, 0x1.fdd8e50903b4cp-1, -0x1.1980d3cff64d0p+0, -0x1.7ad6a30f64211p-3, 0x1.31905c0336156p+0,
        0x1.c5461f9f01b86p+3, -0x1.409c17225b74ap+2, -0x1.b7ef863538c6fp-1, 0x1.64ed11e6b2512p-2, 0x1.e25b20b8066c3p+0, 0x1.382e3094f341bp-1,
        -0x1.58477ff151e75p+0, -0x1.bc68f9be9d5f2p-2, -0x1.262df9378ee28p+3, 0x1.2c58ff7596851p+3, -0x1.3f40ae5727148p-7, 0x1.ecc0bdcad14a1p-2,
        0x1.3b024758034c4p-4, 0x1.6c01abd1aa822p+1, 0x1.0bad0ec163e30p-1, -0x1.f9d66adb402d1p+0, -0x1.0ac322291fb40p+0, 0x1.f06ba99c461c4p-1,
        0x1.7cb923a29c77ap-2, -0x1.1120aef723e36p-5, 0x1.112018a43bb41p-3, 0x1.4f107949eddfcp-4, -0x1.526ade9b2b6a1p-3, 0x1.4e8ab4fa48302p-2,
        -0x1.baf9b639e350ap-1, 0x1.07ee25e2e8980p-3, 0x1.5cbf1db7a0ebap-1, -0x1.a4325d4a5df22p+1, -0x1.73b2f80f70b65p-4, 0x1.e4e10cf5b1c86p+0,
        -0x1.7ad3dbb4c71c9p-3, 0x1.a7144cbe1eb42p+2, 0x1.52aeafab53d64p+0, -0x1.1a915379fa97ep+0, -0x1.4fd537d559635p-2, -0x1.ad7200ce5c190p-2,
        0x1.d531ceaf251c2p+2, 0x1.4e518be3ce711p-1, -0x1.1d18116ebd4d0p+1, 0x1.ecd31e1fa5b7bp-1, -0x1.acab14ec204f3p+1, -0x1.dbe77a80ad422p-8,
        -0x1.0e539756c93a7p+0, -0x1.38cbf968364a4p-3, 0x1.c93ec460ed80ap+0, -0x1.b59ffd60e94eep+3, -0x1.b9b17ce52decap+1, 0x1.5222ee41919acp+1,
        -0x1.4aac1e009c073p-2, 0x1.666ab14ec204fp+1, 0x1.2120f2becedd5p+0, -0x1.1c8df37329c34p+0, -0x1.b2e58021f94f1p-3, 0x1.4941b75a74c0ap+0,
        0x1.6f9c2e33eff19p+4, -0x1.25db8fde2ef4ep+2, -0x1.5fea8112ba16ep+0, 0x1.6297833ee4416p-2, 0x1.1235610adcd2dp+0, 0x1.19861f6951d33p-1,
        -0x1.63361565c2d28p+0, -0x1.fc5ee8c3a3586p-2, -0x1.37d538ac18f82p+3, 0x1.44a68b19a415fp+3, -0x1.938d70c15e2ebp-6, 0x1.700fcb4f1e4b4p-1,
        0x1.00e5dd58cfe9ap-8, 0x1.6161a1db877abp+1, 0x1.79506f841c59dp-1, -0x1.1a6fc58ab92c0p+1, -0x1.30fbca1059ea5p+0, -0x1.1f47f993d5348p+1,
        0x1.d0909aed56b01p+1, -0x1.270b3c7424951p-5, 0x1.3c6e27d0d46e5p-4, 0x1.b6e4c38e8a9cdp-5, -0x1.13ad04b068e8fp-2, -0x1.d3f54a9a58058p-4,
        -0x1.5bb8a19c9d5a2p+0, -0x1.d0a350d2806afp-3, 0x1.f60dad67acb78p-1, -0x1.4a71c970f7b9ep+2, -0x1.1971c10d7be98p-7, 0x1.8a1d8622c4502p-1,
        0x1.c24dd2f1a9fbep-3, 0x1.c1e0114d2f5dcp+2, 0x1.91320d9945b6cp+0, -0x1.6efd5b0a11d1cp-1, -0x1.302030f7ef904p-2, 0x1.d73dfcbad121cp-3,
        0x1.fd308bb906467p+2, 0x1.449815351b6acp-1, -0x1.3d34018f4c38cp-1, 0x1.004a8dc2cbc21p-2, -0x1.93af35e310dbfp+2, -0x1.69e4b5a1b7f62p-6,
        -0x1.35e4f765fd8aep+0, -0x1.fe2c70a152cb8p-4, 0x1.f2cfb407d9e91p-1, -0x1.3694f483cafb4p+3, -0x1.a8ad9ad85dfa8p+0, 0x1.5da6f826edaa9p+0,
        0x1.9a5119ce075f7p-3, 0x1.199c7368ad688p+2, 0x1.0ad71f36262ccp+0, -0x1.0fc0096feb4a6p+0, -0x1.dbda5119ce076p-3, 0x1.48ede54b48d3bp+0,
        0x1.9e58f7121ab4bp+3, -0x1.40c0379314446p+2, -0x1.d4060adbfc14cp-1, 0x1.16eae338491cbp-2, 0x1.3ebf3d9811036p-1, 0x1.34c938c395ec6p-1,
        -0x1.8c87b99d451fcp+0, -0x1.5c4c08ed0e8bbp-1, -0x1.97c100e6afccep+3, 0x1.a4253111f0c35p+3, -0x1.2c84f8f8a4c1fp-6, 0x1.690a782906898p-1,
        -0x1.1785fc7badc2ep-17, 0x1.2904039abf338p+1, 0x1.ccdd1af8a9ca7p-1, -0x1.ddfc19c17225bp+0, -0x1.ef1d606317269p-1, -0x1.b63c297bfa4c6p+2,
        0x1.fcfa1a0cf1801p+2, -0x1.45624a4d0038ep-6, 0x1.14fab8ee489d8p-6, -0x1.81a5b200c39f5p-7, 0x1.cc35a92f38d2bp-1, -0x1.4c0222efef10cp-2,
        -0x1.bc3db3bfb58d1p+1, -0x1.8e1c68ec52a41p+0, 0x1.57acf7446f9bap+1, -0x1.7dbe3c105186ep+2, -0x1.6a07fdf2abfbfp-8, 0x1.2fe5109070fbfp+0,
        0x1.056125b4c56f1p-2, 0x1.19388a8b08dd2p+2, 0x1.a809c3ce2089ep+0, 0x1.a369e8d1e6114p-2, 0x1.26e9bbf0dc769p-3, -0x1.1ed5065732160p-1,
        0x1.c7187a4a48f97p+2, 0x1.d9c700daf152cp-3, -0x1.5f8a6dacabc51p+0, 0x1.9444757ad65ffp-3, -0x1.073b5bf6a0dbbp+2, -0x1.e1723074111eep-5,
        -0x1.8a66ec9e236c1p+0, -0x1.4e41ef8e98b49p-2, 0x1.12892253111f1p+0, -0x1.cd27aa68f4b62p+2, -0x1.0669b09dc21d4p-1, 0x1.01449129888f8p+1,
        0x1.39c0229a5ebb7p-3, 0x1.0e852b4d8ba41p+1, 0x1.0ae45c358afc4p+0, -0x1.0369984a0e411p+0, -0x1.10c6e37ebff98p-2, 0x1.2b3f42352eb5fp+0,
        0x1.2a1ada76d97b3p+3, -0x1.14831ad2135dbp+2, -0x1.4dab29e4d5d81p+0, 0x1.215e89f912a5fp-2, 0x1.e45ae5ffa3b9bp-3, 0x1.32dbf55ebc4e0p-1,
        -0x1.071832fcac8e7p+1, -0x1.17dddb1209edcp+0, -0x1.be5bfad299956p+1, 0x1.e07e52157689dp+1, -0x1.7c186f379b4cdp-5, 0x1.28d7cc044ff0ep-1,
        -0x1.0e5908c71daa9p-17, 0x1.ea90257c914b1p+0, 0x1.ccddd02a4f5eep-1, -0x1.a4d44567125ddp+0, -0x1.ef7582631c2f1p-1, -0x1.6f1522a6f3f53p+3,
        0x1.913dd97f62b6bp+3, 0x1.809709716dd67p-6, -0x1.06a12ee4440cdp-6, 0x1.25b46b3d4bf71p-8, 0x1.5fa732df505d1p+0, -0x1.276aaeca83467p-2,
        -0x1.8a0168b5cbff4p+2, -0x1.48cc4ef88b978p+1, 0x1.9ff8594291750p+2, -0x1.246047d3d4281p+3, -0x1.66ba3bd090a6bp-3, 0x1.e0807357e670ep+0,
        -0x1.4600b2d859f3cp-4, 0x1.8997fe8ee6b83p+1, 0x1.94729f59ccfafp+0, 0x1.79c74751ce28fp-1, -0x1.0bbab3c594ca2p-2, -0x1.6e4eb56fb8f58p+1,
        0x1.309b36bd2b6f2p+3, 0x1.01bb20d2de5ecp-1, -0x1.d83fb3743632cp+0, 0x1.5f06771286148p-1, -0x1.7f4ca0c282c6fp+0, -0x1.73fbedcca1aecp-4,
        -0x1.5789613d31b9bp+0, -0x1.89f39812b0dcbp-2, 0x1.05d0e12e83a11p+1, -0x1.794da9003eea2p+3, -0x1.8863cfb3311a5p+0, 0x1.a3d30ad46f588p+0,
        -0x1.11389b52007ddp-2, -0x1.ae2c6d4654782p-1, 0x1.156ece13f4a99p+0, -0x1.160c5a8155d5fp+0, -0x1.1fe337725d14bp-2, 0x1.82c6ebe23bc9ep-1,
        0x1.29f2ef0ae5365p+4, -0x1.15fa05143bf72p+2, -0x1.b8e23e4e19688p-1, 0x1.42352149fca35p-2, 0x1.678c7fd5a3352p-1, 0x1.2cae9325e211ep-1,
    },
    {
        -0x1.1ee9dd7ecbb80p+0, -0x1.67a398201cd60p-3, -0x1.c763c31df761dp+1, 0x1.478d3f1843c3ap+2, -0x1.ab32e9615809bp-4, 0x1.44f50a02b8412p+0,
        0x1.b02a3f43b7bacp-7, 0x1.dbf00abf76a2fp+1, 0x1.1427d1d621096p-1, -0x1.2baa1511dffc5p+0, -0x1.79e0cc5e12041p-3, 0x1.14face67d77fbp+0,
        0x1.5484e831ad213p+0, -0x1.fd46979405dbep-3, 0x1.92aa3e2c8b794p-1, 0x1.e6679757b9bf1p-9, 0x1.244cb1897a67ap+2, 0x1.ffd64444d36eap-2,
        -0x1.095c31593e5fbp+0, -0x1.0ac7f4f6b781ep-2, 0x1.e6e158750c1b9p+1, -0x1.caee631f8a090p+1, -0x1.d064df7da9791p-1, 0x1.30c33b5393251p+1,
        -0x1.b0c2ab0adb255p-7, -0x1.0d7cbb3c81909p+2, 0x1.15ca7d6733ebcp+0, -0x1.3199bb2788db0p+0, -0x1.fa935eecf5614p-4, -0x1.a112698f0fd2ep-3,
        0x1.08d29dc725c3ep+2, 0x1.91008205ff1d8p+0, 0x1.b3bd710f36d4bp-1, 0x1.0edcc76bb9e26p-6, 0x1.5f483cafb3b75p+2, 0x1.de64f54d1e96cp-3,
        -0x1.fd7ae070ee7fap-1, -0x1.aee4d5014eb4ap-3, 0x1.7ef9fcb0c026dp+1, -0x1.033b3e9a6f827p+2, -0x1.96ab5807fed20p+2, 0x1.20155d5f56a7bp+1,
        -0x1.fb6a848331f92p-7, -0x1.e0649906cca2ep+0, 0x1.f25b2ac901663p-1, -0x1.1b588e368f084p+0, -0x1.718b27e6ced69p-3, 0x1.f5d7342edbb5ap+0,
        0x1.d5625a682b628p+1, -0x1.3ae8e1d6494d5p+1, 0x1.e92304e7c64d5p-1, 0x1.95ac8f9589bf8p-7, 0x1.4ec4d65e46067p+0, 0x1.1ce9c4545846fp-1,
        -0x1.1ce2b063e07a3p+0, -0x1.3a5be6b0a3a16p-3, -0x1.3df3f52fc2657p+2, 0x1.850f733a8a3f9p+2, -0x1.6d476646051cfp-4, 0x1.2ae43aa79bbaep+0,
        0x1.e710f61c7c628p-5, 0x1.52e8f29d40ee0p+2, 0x1.4121f8784c41fp-1, -0x1.293165d3996fbp+0, -0x1.50064a9cdc444p-3, 0x1.7bbd929d26161p-1,
        -0x1.2869fc1d1c708p-2, -0x1.6ffb65917f43dp-4, 0x1.358a761027957p-5, 0x1.b4e65bea0ba1fp-3, 0x1.99024b33daf8ep+2, 0x1.6fdc6d53c0717p-2,
        -0x1.0e0c176577532p+0, -0x1.0ea091db5f36cp-2, 0x1.180d23d4f15e8p+2, -0x1.6f50a02b84125p+0, -0x1.8119db7358bd3p-1, 0x1.d5a2ad3e920c0p+1,
        -0x1.327886fa5aa49p-2, -0x1.4a37c1376d549p+2, 0x1.48de5d18090b4p+0, -0x1.25c55000c953ap+0, 0x1.4b6e3d75566e5p-7, -0x1.277de0d66f0d0p+1,
        0x1.9686c6583e857p+0, 0x1.3a19da9c99286p+0, -0x1.542ea960b6fa0p+0, 0x1.3301d9f4d37c1p-1, 0x1.415e74299d884p+3, 0x1.aafef1b813ad3p-5,
        -0x1.0621426fe718bp+0, -0x1.2599be82872e6p-2, 0x1.dde892253111fp+1, -0x1.493c70c996b76p+1, -0x1.effaacd9e83e4p+2, 0x1.f6b29e4d5d80ep+1,
        -0x1.4ad1f885b83b4p-2, -0x1.10aab042528aep+2, 0x1.177da61e0c5a8p+0, -0x1.19cf0307f23cdp+0, -0x1.45ac7ccb2cb9ap-3, 0x1.69cffeb074a77p+0,
        0x1.a2faca3619978p+2, -0x1.342046c764ae0p+1, -0x1.12498d11cbda6p-2, 0x1.e4cb1897a67a5p-3, 0x1.1f0d62bf11f92p+1, 0x1.0dffc1ec9efa3p-1,
        -0x1.23243137b0707p+0, -0x1.788391f057ec5p-3, -0x1.2265c70435efap+1, 0x1.81c9abb01c92ep+1, -0x1.2d4deea05c2b8p-3, 0x1.cf41403c3031fp-1,
        0x1.4b37c43c856c6p-4, 0x1.3563c74fb54a0p+2, 0x1.4f1b3d732815dp-1, -0x1.22ec17ebaf102p+0, -0x1.3ab720931d7e9p-3, -0x1.d2311e85fd04ap+0,
        0x1.c1bde82d7b635p+0, -0x1.7d7c8a9519d82p-4, 0x1.c463f7f71d027p-3, 0x1.9e0f2f47ec27ep-3, 0x1.d289dadfb506ep+2, 0x1.ffc6ab4a9c058p-2,
        -0x1.2c57c0b135979p+0, -0x1.47e89de3ab35ap-2, 0x1.3790eed02cd3ap+2, -0x1.3e23c85c24c40p+1, -0x1.89ee63f6499dep-1, 0x1.8390b84988095p+1,
        -0x1.656cff06dbbc5p-3, -0x1.395e0b4e11dbdp+2, 0x1.03a1b1960fa16p+0, -0x1.0576ee73e681bp+0, 0x1.29780baa582dcp-4, -0x1.7858a32f44913p+1,
        0x1.adc15097c8084p+1, 0x1.26864020817fcp+0, -0x1.b5d0203e63e8ep+0, 0x1.79f097ad304f5p-1, 0x1.3b700abf76a2fp+3, 0x1.36f5ec80c73acp-2,
        -0x1.1504f6dfc5cddp+0, -0x1.16a5e42ab763bp-2, 0x1.89360d0247022p+1, -0x1.c3b7b6bb12902p+2, -0x1.46a05dd8f92b0p+2, 0x1.ed183b60285ecp+1,
        -0x1.d355dafde7f7dp-3, -0x1.4867b5f1bef4ap+1, 0x1.ef152be12f5a6p-1, -0x1.13882278d0cc3p+0, -0x1.530a1887b6424p-3, 0x1.52e2435696e59p+0,
        0x1.df0164840e172p+3, -0x1.e310129cbab65p+1, -0x1.0ad779cef8f6fp-1, 0x1.088007f81c05fp-2, 0x1.cc43914f483cbp+0, 0x1.2d7b6d5ea82c0p-1,
        -0x1.2e30caa326e11p+0, -0x1.dcc3349d967e6p-3, -0x1.6e3736cdf266cp-1, 0x1.13ffac1d29dc7p+0, -0x1.2c9febc332195p-2, 0x1.653ccd0fe8ab5p-1,
        0x1.ca265f0f5a101p-4, 0x1.1151159c49774p+2, 0x1.3f8d88ea1eed3p-1, -0x1.42b356da0168bp+0, -0x1.256bbce77c7b8p-2, -0x1.5e4e7ab756430p+1,
        0x1.5c48b65237048p+1, 0x1.0871b11d43ddap-3, 0x1.a107c4f05f791p-2, 0x1.718919c4a230fp-5, 0x1.5a65cf67b1c00p+2, 0x1.5b39085f4a127p-1,
        -0x1.1ea57214f0521p+0, -0x1.022ab25b317f0p-2, 0x1.3712dfd694ccbp+2, -0x1.f35ab7dc7abfcp+0, -0x1.994b48d3ae686p+0, 0x1.474289118c198p+1,
        0x1.937e16dc3a7e0p-6, -0x1.079a8cdea033ep+1, 0x1.99a6a44417870p-1, -0x1.0e6f5019f3c71p+0, 0x1.4aabe043213cep-6, -0x1.dd4e65bea0ba2p+1,
        0x1.05b37c99ae925p+0, 0x1.b8e2c12ad81aep+0, -0x1.5884d76ab5808p+1, 0x1.aa7d7144e6b9ep-1, 0x1.bee075f6fd220p+2, 0x1.e611efec8c85bp-2,
        -0x1.0b78bbd380453p+0, -0x1.03344658a9e54p-2, 0x1.8d15054ac29bfp+1, -0x1.d4d12018a43bbp+1, -0x1.66ffb8b263950p+2, 0x1.24c2b94d94079p+2,
        -0x1.bd273d5bab218p-3, -0x1.a56777079e59fp+0, 0x1.b7fa2ad3e920cp-1, -0x1.170c026cc1ca4p+0, -0x1.5c0cc0d8a2c3ep-3, 0x1.6c7ccb2cb99c7p-1,
        0x1.9c05e5f30e7ffp+3, -0x1.5fabc0e38a7e7p+1, -0x1.b4cb07d0aed9ap+0, 0x1.cb192b4a30a5cp-2, 0x1.03ca18bd66278p+1, 0x1.45f8495259692p-1,
        -0x1.3b75c8d9f9054p+0, -0x1.298a8d8d1bdcdp-2, -0x1.a9d092542afa8p-2, 0x1.0e9b0326252dbp-1, -0x1.39c919b9e5698p-2, 0x1.1d28431528863p-1,
        0x1.e99722c6d4654p-4, 0x1.e4e02a77a2cedp+1, 0x1.31b2e59af9ebfp-1, -0x1.73822bbecaab9p+0, -0x1.08b3c08c4caa0p-1, -0x1.9d5aac1e009c0p-3,
        0x1.7fe963dc486adp+0, -0x1.93724fa8b4bf9p+0, 0x1.1ac5fda5b2ac9p-2, 0x1.a8bfb765876e5p-5, 0x1.268b11409a240p+1, 0x1.3c4d47b16f793p-1,
        -0x1.0f51266341180p+0, -0x1.39abfb4606f56p-4, 0x1.4a97cd10bf6aep-1, -0x1.19829068986fdp+2, 0x1.57a797891e215p+2, 0x1.0f84a0e410b63p+1,
        0x1.0708cdaef4f59p-5, 0x1.c57a46173b85fp+1, 0x1.d2af830fea58dp-1, -0x1.0a7cbf6e3f78cp+0, -0x1.03f961804d984p-3, -0x1.801baeb22f929p-2,
        0x1.896809d495183p+3, -0x1.3c559b3d07c85p+4, -0x1.3aafbc1acde1ap+1, 0x1.8ad9d5c9cb909p-1, 0x1.9da80b4c645cap-1, 0x1.8bcea6c1a048ep-2,
        -0x1.0fda2f8bdec5fp+0, -0x1.95e50176f884ep-3, 0x1.1700abf76a2f5p+0, -0x1.b50e90bc7b45fp+1, 0x1.010afe60c38f3p+3, 0x1.bae0221426fe7p+1,
        -0x1.00d0e057c40c3p-3, 0x1.302dbe7f2c301p+0, 0x1.ba54bb43378d3p-1, -0x1.12134ce3de615p+0, -0x1.4d383a03310cfp-3, 0x1.67049df4722d4p-1,
        0x1.11c38b04ab607p+1, -0x1.406c0d6f544bbp+2, -0x1.18c1333b96af0p+0, 0x1.54edd7df4f865p-1, 0x1.ffdaa4fca42afp+0, 0x1.4fb9826d2d2a0p-1,
        -0x1.47b3fa6defc7ap+0, -0x1.57c66ee4ba296p-2, -0x1.7e7327ead5a16p-4, -0x1.4ca1a624e4b34p-8, -0x1.8c4d65e460675p+1, 0x1.99c0e537fd9d5p-2,
        0x1.311d5eb597fcep-3, 0x1.c1f6f4be835dfp+1, 0x1.1d42769d154f2p-1, -0x1.a5efc7a398202p+0, -0x1.67a3f2b8efa03p-1, -0x1.df5cd21307c4ap-6,
        0x1.a878d92fb19e7p+0, 0x1.0eb7132724313p+2, 0x1.66acbbb54d544p-2, 0x1.0483b2d27ab6bp-5, 0x1.6e53111f0c34cp+0, 0x1.25dd74babcffdp-1,
        -0x1.eaf76b060857cp-1, 0x1.a35b9a04a37ddp-6, 0x1.c0f5ae6d6634fp-3, -0x1.51af294dd7236p+2, -0x1.09d9dba908a26p+2, 0x1.db06e5cd4ed2dp+0,
        0x1.f417743ae5593p-6, 0x1.14b76709fa54cp+2, 0x1.f7c8414cd169fp-1, -0x1.139b56323bbc7p+0, -0x1.8c83df1d31693p-3, -0x1.aa40746455eafp-2,
        0x1.80d5bab21815ap+3, -0x1.2a795b35b0bbfp+3, -0x1.29cb039ef0f17p+1, 0x1.98be17fe2386fp-1, 0x1.ae40c8472c0e8p-3, 0x1.410a99b6f5cafp-2,
        -0x1.0ca7e73a365cbp+0, -0x1.5b1514643b130p-3, 0x1.0fe670e2c12aep+0, 0x1.64d1b2e59af9fp+2, 0x1.f04d5bd3656d4p-2, 0x1.8b73e24febd0ap+1,
        -0x1.4472705fe46c2p-3, 0x1.5e94bbe4473cdp+0, 0x1.cc90349609c22p-1, -0x1.11ea9a3d2d880p+0, -0x1.76f41007b5002p-3, 0x1.00542ca7feb73p-1,
        -0x1.91953e402c95ep-9, -0x1.625eaab042529p+1, -0x1.420e0eb67c287p+0, 0x1.56038194c0160p-1, 0x1.d71d1d4738a3bp+0, 0x1.4cbb723175c3dp-1,
        -0x1.5437718655193p+0, -0x1.8a921ccd96207p-2, -0x1.dfddd1010ef3cp-3, -0x1.aa56bc607f2cfp-8, -0x1.36feac42e989ap+2, 0x1.804e75aed8c60p-2,
        0x1.5629bd68abbb0p-3, 0x1.bccb85a4f00efp+1, 0x1.ffda9790aadd9p-2, -0x1.02f3b213e3e29p+1, -0x1.061a60d4562e1p+0, 0x1.b930c4c3e9cf4p-2,
        0x1.792018a43bb41p+0, 0x1.872cba732df50p+2, 0x1.2748b220791c5p-1, -0x1.fd1cd67a75920p-6, 0x1.3d63a08e556dcp-4, 0x1.00de88b6f346bp-1,
        -0x1.b71407f4c107ap-1, 0x1.43a09e7098ef5p-3, -0x1.79169496fb59bp-1, -0x1.007f5a5332ad0p+2, -0x1.034e592967019p+2, 0x1.c72198d6fbfabp-1,
        0x1.952dd1ca628f4p-3, 0x1.920e736049ecbp+2, 0x1.105d95dd4c76dp+0, -0x1.12cc2d6a9c561p+0, -0x1.4aa00848a3ddcp-2, 0x1.eacfd8f0c77dep-2,
        0x1.5d2b777d0f1f5p+2, -0x1.f527e0ef99807p+2, -0x1.f57a2e9a473e8p-1, 0x1.12f8c7fd5a335p-1, -0x1.82e978d4fdf3bp+1, 0x1.209fe86833c60p-2,
        -0x1.0e9f6a93f290bp+0, -0x1.0372f41362b35p-3, 0x1.d2783d287f7b1p-2, 0x1.8068b19a415f4p+3, -0x1.dbd7576a4a20bp-1, 0x1.70894c447c30dp+0,
        0x1.0b3cea4126e6dp-5, 0x1.71f77292c4934p+1, 0x1.c3a9b06812381p-1, -0x1.0f61565c2d278p+0, -0x1.740e5a35d67bap-3, 0x1.6a9bfecea7986p-2,
        -0x1.5a5162d1b9fa1p-9, -0x1.4b4df8b157258p+1, -0x1.20c4bd33d2956p-1, 0x1.542c287cf6cbap-1, 0x1.ac4ec636b0963p+0, 0x1.54e81a302cee7p-1,
        -0x1.653986338b47cp+0, -0x1.dd13800f84d84p-2, -0x1.bf8c93f799293p-2, 0x1.578fde2ef4e01p+0, -0x1.1bd20f2beceddp+0, 0x1.49b16715b8cefp-1,
        0x1.bc14d92aff073p-7, 0x1.9ede19fc2a887p+1, 0x1.56d6d8bf49569p-1, -0x1.35867f0aa21a7p+1, -0x1.441c92ddbdb5ep+0, 0x1.50a0bf27c89bep-2,
        -0x1.7c99bf5946c33p+0, -0x1.5aa21a719b4ddp-1, 0x1.f382433bbef2fp-3, 0x1.5cef8f6f742c2p-3, 0x1.10b8aa2b0c483p-6, -0x1.9edb6afdd8661p-8,
        -0x1.38a159817b95ap+0, -0x1.b753388c38880p-4, -0x1.a7e9fadafd114p+0, 0x1.545ba6efc371ep+1, 0x1.b52b55ef1fddfp+2, 0x1.fe7154d6f1e9cp-2,
        0x1.03e84a00d5121p-2, 0x1.a00ad03d9a954p+2, 0x1.7c903ea704bc2p+0, -0x1.6fbc3fb6cf348p-1, -0x1.01f383f0bae8ap-2, 0x1.a429ae4f33440p+0,
        -0x1.600624dd2f1aap+2, -0x1.9101797cc3a00p+3, -0x1.3bf07116c390ep-3, 0x1.6496fb59a8120p-3, -0x1.3a146e4c0df59p+2, 0x1.4667986a9a7dap-4,
        -0x1.35059ea57214fp+0, -0x1.4effd537d5596p-3, -0x1.4d72291248012p-2, 0x1.c2e3fbbd7b203p+3, 0x1.1b9e3864cb5bbp+0, 0x1.71872522cf37ep-1,
        0x1.43779e9d0e992p-2, 0x1.c4ce703afb7e9p+1, 0x1.e0c158248443cp-1, -0x1.0413cab81f96ap+0, -0x1.83415b1422ccbp-3, 0x1.ac120c71fe4a2p-2,
        0x1.30e9c23b7952dp+3, -0x1.04bc126a65cf6p+2, -0x1.be1c2c8670c7fp-1, 0x1.f5b247e6489edp-2, 0x1.471feeb2d0a24p+0, 0x1.4dd08ef92ca72p-1,
        -0x1.8d1e321a2e7f7p+0, -0x1.47b5865f2a320p-1, -0x1.781dc79123a95p-2, 0x1.9f8bdec5f394bp+0, -0x1.7b89d6adf71ebp+0, 0x1.200c5f89d3530p-1,
        -0x1.7b79a1c33afe0p-17, 0x1.65607c4199fe4p+1, 0x1.ccd8e93ac19cfp-1, -0x1.f8ae429e0a41ap+0, -0x1.cd0e453d20f2cp-1, -0x1.debc9e815fe6fp-3,
        -0x1.830c34c1a8ac6p+0, 0x1.103267b13f27bp-4, 0x1.3ad550290d3f8p-1, -0x1.04d74a7f2a2cap-5, 0x1.035ad96a6a012p+1, -0x1.1e9fa043d7c62p-2,
        -0x1.bb64d7f0ed3d8p+1, -0x1.9aca9ac365450p+0, -0x1.83b7521144cbep+0, 0x1.62504816f0069p+1, 0x1.0562f9ca5bd94p+2, -0x1.b7019d8ef19ffp-2,
        0x1.6c23cf12216abp-1, 0x1.72bf338716095p+1, 0x1.80851a8694035p+0, 0x1.a0c408022d00fp-2, 0x1.1c3349d967e5cp-2, 0x1.869845dc83233p+0,
        -0x1.50e64b2314014p+2, -0x1.c6f0c34c1a8acp+2, 0x1.228f190d173fbp+0, -0x1.a628240b78034p-2, -0x1.47717df19d66bp+1, 0x1.9b9e3bbfc9af1p-3,
        -0x1.81145d851654dp+0, -0x1.72874934fd37dp-2, -0x1.d823fe0c09f98p-3, 0x1.cb08aefb2aae3p+3, -0x1.b697d06bbdbe4p+0, -0x1.22571a99087a2p-1,
        0x1.0a9732b70c712p-1, 0x1.b439ef0f16f44p+0, 0x1.b083085d9c935p-1, -0x1.f35c259ac43c0p-1, -0x1.aa296985d5977p-3, 0x1.f5c9f3d47892cp-3,
        -0x1.cf5dd44f2abe2p-9, -0x1.0f8750c1b9735p+1, -0x1.23f847a4da3f8p-3, 0x1.de377333d442ep-2, 0x1.0722d0e560419p+0, 0x1.58dc1bf5290c7p-1,
        -0x1.037b84db9c737p+1, -0x1.00ebedfa43fe6p+0, -0x1.86767ee25e2e9p-2, 0x1.df1ff568cd48fp-1, -0x1.0829ae4f33440p+0, 0x1.1acc2a0f9e02bp-1,
        -0x1.2a1876a9329e7p-17, 0x1.2b70c564f97eep+1, 0x1.cce28b7af2e56p-1, -0x1.81989df1172efp+0, -0x1.8f1dc867e33e3p-1, -0x1.b9aeceb504593p-2,
        0x1.d326ccf363399p-1, -0x1.7f32e60659b65p-1, -0x1.58ca91b41cfd9p-4, -0x1.d3749c3428a69p-7, 0x1.491c5c5718eb9p+1, -0x1.0070ab63c678fp-2,
        -0x1.9ee5d18090b41p+2, -0x1.599c0ebedfa44p+1, -0x1.8e7ec7863beecp+0, -0x1.7d3f63c31df76p+1, 0x1.27e368f084620p+2, 0x1.f430b178b3700p+0,
        0x1.3eca17e6a692ap-2, 0x1.27d8c6d612c6bp+1, 0x1.73761cbccf28cp+0, 0x1.df17a2b3f48ebp-1, -0x1.b4dd8d0e70dc1p-4, 0x1.7a0d23d4f15e8p+0,
        0x1.b8f26f1dc50cep+2, -0x1.4c2be8bc169c2p+3, -0x1.0c243dccea290p+1, 0x1.1065ebed23847p-3, -0x1.72478854cdb7bp+0, 0x1.cb86b15f88fc9p-4,
        -0x1.65f255f3519bdp+0, -0x1.445c069113b92p-2, -0x1.05808d591976dp-3, 0x1.3d4bf0995aaf8p+0, 0x1.d111cf355cd92p+0, 0x1.9636e2eb1c433p+0,
        0x1.49768e7caffeep-4, 0x1.49a52fcfd1641p-2, 0x1.d7125dd095af3p-1, -0x1.121b9f98b71b9p+0, -0x1.7457efab1e266p-2, 0x1.f0f1f57b41bfcp-3,
        0x1.090c692f6e829p+3, -0x1.cb5ad96a6a012p+1, -0x1.d232533962f82p-1, 0x1.810d611192cf8p-2, 0x1.26b9bc4ed047bp-1, 0x1.4d37c4926ba7fp-1,
        -0x1.1ee9ee45c358bp+0, -0x1.67a2c16088001p-3, -0x1.c763c31df761dp+1, 0x1.478d3f1843c3ap+2, -0x1.ab324851a8694p-4, 0x1.44f50a02b8412p+0,
        0x1.b027d07e881b4p-7, 0x1.dbf00abf76a2fp+1, 0x1.1427d1d621096p-1, -0x1.2baa25d8d79d1p+0, -0x1.79e0030a767b8p-3, 0x1.14face67d77fbp+0,
        0x1.5484e831ad213p+0, -0x1.fd468a280c8e8p-3, 0x1.92aa3ad18d25fp-1, 0x1.e632fa5342c82p-9, 0x1.244cb1897a67ap+2, 0x1.ffd64444d36eap-2,
        -0x1.095c422036007p+0, -0x1.0ac77574f722ep-2, 0x1.e6e158750c1b9p+1, -0x1.caee631f8a090p+1, -0x1.d064df7da9791p-1, 0x1.30c33b5393251p+1,
        -0x1.b0dd2d173a594p-7, -0x1.0d7cbb3c81909p+2, 0x1.15ca7d6733ebcp+0, -0x1.3199cbee807bcp+0, -0x1.fa90daae36df9p-4, -0x1.a1125c2316858p-3,
        0x1.08d29dc725c3ep+2, 0x1.91008205ff1d8p+0, 0x1.b3bd63a33d875p-1, 0x1.0ec951423ce66p-6, 0x1.5f483cafb3b75p+2, 0x1.de64f54d1e96cp-3,
        -0x1.fd7b12c5d561cp-1, -0x1.aee37809fcd90p-3, 0x1.7ef9fcb0c026dp+1, -0x1.033b3e9a6f827p+2, -0x1.96ab5807fed20p+2, 0x1.20155d5f56a7bp+1,
        -0x1.fb9333cee47f2p-7, -0x1.e0649906cca2ep+0, 0x1.f25b2ac901663p-1, -0x1.1b58c08b75ea6p+0, -0x1.7189e5c76f95cp-3, 0x1.f5d7342edbb5ap+0,
        0x1.d5625a682b628p+1, -0x1.3ae8e1d6494d5p+1, 0x1.e922fe31c9a6ap-1, 0x1.9593901536730p-7, 0x1.4ec4e7253da73p+0, 0x1.1ce9c4545846fp-1,
        -0x1.1d04e618ce2d2p+0, -0x1.3f86a098915bep-3, -0x1.f27bbf93ff25ep+2, 0x1.1ed6494d50ebbp+3, -0x1.b40cb7737440fp-5, 0x1.1dde15ca6ca04p+0,
        0x1.1fbccea7ee462p-4, 0x1.38bf9830e3cdap+2, 0x1.2fb6b7b791d22p-1, -0x1.225d074213a0cp+0, -0x1.557fb69984a0ep-3, 0x1.0b47d3d4280aep+2,
        -0x1.9f003686a4ca5p+1, -0x1.432492867fe16p-4, 0x1.5218e1a34899fp-4, 0x1.1ec9c75ecec27p-3, 0x1.594c6a3bddfcap+2, 0x1.f1e83e425aee6p-2,
        -0x1.1ae3e6c4c5975p+0, -0x1.e94ea077036cap-3, 0x1.f9270b06c43f6p-1, 0x1.4584c271fff7ap+0, -0x1.369f6738f43d5p-1, 0x1.ccc985f06f694p+1,
        -0x1.585c24c404a73p-3, -0x1.680c069e7fb26p+1, 0x1.0dc53f39d1b2ep+0, -0x1.140b9991361ddp+0, -0x1.720e04a5812e7p-6, 0x1.7b43591b2448bp-1,
        0x1.71d74850d1a9bp-3, 0x1.d069e7fb267c7p-1, -0x1.b887a8d64d7f1p+0, 0x1.b3d56374439ecp-2, 0x1.bee15011904b4p+2, 0x1.571ea28276676p-2,
        -0x1.12256366d7a57p+0, -0x1.19cf71c2bafb1p-2, 0x1.77f644955b467p+1, -0x1.1f88ebcc6c54cp+1, -0x1.3b21b5c7cd899p+3, 0x1.8d6744b2b777dp+1,
        -0x1.07902b5bce5cfp-2, -0x1.687fd3f5b5fa2p+1, 0x1.b21ea35935fc4p-1, -0x1.1743e963dc487p+0, -0x1.29baa1511dffcp-3, 0x1.05efd86a8fc0dp+1,
        0x1.6621815a07b35p+2, -0x1.67933e35c5b4bp+1, -0x1.d910f875c8034p-1, 0x1.6d31c72268e09p-3, 0x1.0692a30553261p+1, 0x1.29bb2e3ed7ac2p-1,
        -0x1.22fae7924af0cp+0, -0x1.75d11530e9acdp-3, -0x1.bb6f6d7625205p+1, 0x1.1a7e8ccdd93c4p+2, -0x1.cc5b3d3d78309p-4, 0x1.02555c52e72dap+0,
        0x1.c6136a6b02d85p-5, 0x1.2cf761cbccf29p+2, 0x1.5c289e84bae54p-1, -0x1.257f950b955f8p+0, -0x1.466ac0683a7c0p-3, -0x1.cfa80cf9e3865p-1,
        0x1.cc62a86bc4744p-1, -0x1.81f58e0c1cc3ep-5, -0x1.8682872e5d0aap-2, 0x1.d514643b12fb8p-3, 0x1.bd8fd199bb279p+2, 0x1.aeb20e04a5813p-2,
        -0x1.22e5abc0e38a8p+0, -0x1.3dc47941347dbp-2, 0x1.0e0f776c4827bp+2, -0x1.0414df8b15726p+1, -0x1.6fde9a54aa7c4p-1, 0x1.e5d7ba6698bb5p+1,
        -0x1.520832d468a28p-3, -0x1.59c215b9a5a8ap+2, 0x1.1e5a038194c01p+0, -0x1.0b8359bc33f85p+0, 0x1.4094624d27253p-4, -0x1.05976ff3ade22p+1,
        0x1.b4927913e8145p+1, 0x1.f99791819d239p+0, -0x1.5e460ed80a17bp+1, 0x1.5d9a44ba44341p-1, 0x1.4fb4f61672325p+3, 0x1.83f0c8549807dp-3,
        -0x1.137ced916872bp+0, -0x1.2c15fb1407f4cp-2, 0x1.dc842fa509396p+1, -0x1.d74cc6822ff09p+2, -0x1.d9903a7546d40p+2, 0x1.023215fcc1872p+2,
        -0x1.655bd3656d422p-2, -0x1.b82fad6cb5350p+1, 0x1.13bfc6540cc79p+0, -0x1.19bdb5d894813p+0, -0x1.3a0ce414112f0p-3, 0x1.c480b673c4f3cp+0,
        0x1.d9497b7414a4dp+3, -0x1.747cc7d1bb491p+1, -0x1.bba0d77b7c782p+0, 0x1.c13fb5f874f14p-3, 0x1.e1878316a0557p+0, 0x1.ffee766ac0684p-2,
        -0x1.2cdf47f993d53p+0, -0x1.d1d938ebd9d85p-3, -0x1.c1f2c4ae1a5a2p-1, 0x1.726a444178705p+0, -0x1.06f9d46cd43ebp-2, 0x1.70b86104fd95cp-1,
        0x1.b01ce36595861p-4, 0x1.098954a7f8013p+2, 0x1.3780fdc1615ecp-1, -0x1.3990f301eabbdp+0, -0x1.02de225fa658cp-2, -0x1.6e3f2d3c792d1p+1,
        0x1.844f3343fa2adp+1, 0x1.1fc108736c086p-3, 0x1.fc441e3d01e91p-3, 0x1.0795d8efc5cb2p-4, 0x1.5a3bea91d9b1bp+2, 0x1.464232aa77377p-1,
        -0x1.250795f676ea4p+0, -0x1.39ba577f42d64p-2, 0x1.163ebbfd71b04p+2, -0x1.3c94ccab3edd9p+1, -0x1.2e1d96e9bbf0ep+0, 0x1.467b139c94f6ap+1,
        0x1.3a141d9943079p-5, -0x1.9d9ff4fd6d7e9p+1, 0x1.bf587a1499144p-1, -0x1.07470eb24a6a8p+0, 0x1.6c17a5e3ffc44p-4, -0x1.3732617c1bda5p+1,
        0x1.67df97aaac109p+1, 0x1.334c76d117b53p+1, -0x1.30b10ba6266fdp+1, 0x1.6c47ff7312465p-1, 0x1.0615592d98bf8p+3, 0x1.aaafc2d0ca885p-2,
        -0x1.13a493c89f40ap+0, -0x1.406fac6045bafp-2, 0x1.ca915379fa97ep+1, -0x1.79c1333b96af0p+2, -0x1.bd65dbfceb789p+2, 0x1.c3967caea747ep+1,
        -0x1.0ba1d9d9fb898p-2, -0x1.7f34efcbd5561p+1, 0x1.c96eafe103bb7p-1, -0x1.1ba311e85fd05p+0, -0x1.62072664ee972p-3, 0x1.adf6555c52e73p+0,
        0x1.8c48fd9fd36f8p+3, -0x1.790a137f38c54p+1, -0x1.919d99029ae4fp+0, 0x1.ef4ae9325e212p-3, 0x1.5c53b0813cab8p+0, 0x1.3c8a04d12018ap-1,
        -0x1.370c77dd872f3p+0, -0x1.1a28b45430030p-2, -0x1.2ea4b62d4e16ep-3, 0x1.c78cc9a77e5ebp-2, -0x1.9c72ce53b589cp-2, 0x1.ea30ac7035f30p-2,
        0x1.ebc5d13008dc4p-4, 0x1.ce97635e7429ap+1, 0x1.33300078cbc3cp-1, -0x1.7189374bc6a7fp+0, -0x1.09f36262cba73p-1, 0x1.4545acb27b11fp-3,
        0x1.6dda6a4441787p+0, -0x1.27c38b04ab607p+1, 0x1.3699dbdeb887ap-2, 0x1.7a3c46ad3887ep-6, 0x1.e4e991ff7164cp+0, 0x1.369bd32fbd5cfp-1,
        -0x1.0d29ed3953deap+0, -0x1.993868514d24ap-4, 0x1.099c5a3e39f77p-1, -0x1.f20791c4b9021p+1, 0x1.f2dab5c39bcbap+2, 0x1.cf85510d38cdap+0,
        0x1.0b8dbff19d10cp-4, 0x1.4840e1719f7f9p+1, 0x1.ddf29c6a2e720p-1, -0x1.08d823422467cp+0, -0x1.15961f10bc65dp-4, -0x1.a7f07471c1e44p-6,
        0x1.540e560418937p+3, -0x1.6a97635e7429ap+4, -0x1.004430b178b37p+1, 0x1.807365526a302p-1, 0x1.02ea28fe260b3p+1, 0x1.68332ba676f7bp-2,
        -0x1.172ffd1dcd706p+0, -0x1.04511ed684dc7p-2, 0x1.1b55ef1fddebep+1, -0x1.c82d8c2a454dep+1, 0x1.25ca6223e186ap+3, 0x1.63db0142f61edp+1,
        -0x1.100a9732b70c7p-2, -0x1.9aa009a03ccbep-5, 0x1.cb33368e31869p-1, -0x1.1ab7132724313p+0, -0x1.90838b3a5b45ap-3, 0x1.c83f5f91600f3p+0,
        0x1.15e8d5410f94dp+0, -0x1.40bcc6c54bcf1p+2, -0x1.133c60029f16bp+0, 0x1.8802f65485935p-2, 0x1.3a07372be637dp-1, 0x1.4a2750a6e180cp-1,
        -0x1.42da87a072d1bp+0, -0x1.4efeb4a66559fp-2, 0x1.d17b5286b5914p-4, -0x1.c6221ef4f3ee9p-9, -0x1.8345b6c3760bfp+1, 0x1.76da661283904p-2,
        0x1.11e2b6431d8c0p-3, 0x1.985e2cdc011d3p+1, 0x1.21916f28acc77p-1, -0x1.9c9bd8383ad9fp+0, -0x1.62093f43e2adep-1, 0x1.2a20bc382a130p-2,
        0x1.ce7525460aa65p+0, 0x1.695feda661284p+1, 0x1.53fe202bef721p-2, 0x1.ab07f64393a89p-6, 0x1.fd459beb83714p-1, 0x1.1dc46f303983bp-1,
        -0x1.e5f26a15478fep-1, 0x1.42b35491e3d3ep-7, 0x1.15b0509543c98p-2, -0x1.546feb4a6655ap+2, 0x1.d13cee9dd7eccp-4, 0x1.ab78feef5ec81p+0,
        0x1.273fc511ed685p-5, 0x1.c0cc25072085bp+1, 0x1.0236e2eb1c433p+0, -0x1.1c0e8c8abd5dcp+0, -0x1.521060a053c80p-3, -0x1.6976866f1a6a1p-2,
        0x1.82f5d78811b1ep+3, -0x1.cb33daf8df7a5p+3, -0x1.0ae358298cc14p+1, 0x1.97523ce3b61d6p-1, 0x1.3d8b502ababebp+0, 0x1.2481ab664ab7bp-2,
        -0x1.092a62aa1943ap+0, -0x1.922acd332419cp-3, 0x1.34367e414e7efp+1, -0x1.908fb86f47b67p+0, 0x1.1ef53825e13b2p+2, 0x1.65cc39ffd60e9p+1,
        -0x1.1eb0be794cf2fp-2, 0x1.18a74b88ea74dp-4, 0x1.dcca529f09452p-1, -0x1.21f7c6759ab6dp+0, -0x1.e826b7faadb0ap-3, 0x1.9712e40852b4ep+0,
        0x1.069670196d8f5p+0, -0x1.3595464dc22abp+2, -0x1.558dcdb37c99bp+0, 0x1.9bdbe3c105187p-2, 0x1.b66700c019602p-2, 0x1.4457844b53bb7p-1,
        -0x1.4f6be37de939fp+0, -0x1.87261b1cbbf87p-2, 0x1.94a8cec0c2d35p-6, -0x1.cda26c9e5b41cp-8, -0x1.40a29c779a6b5p+2, 0x1.6ca4f440af1ccp-2,
        0x1.440796cd367f2p-3, 0x1.7bb3aeee95747p+1, 0x1.ffe36d22424a2p-2, -0x1.fe5f0f5a1016dp+0, -0x1.077c5692b3cc5p+0, 0x1.8e5db918bae1fp-1,
        0x1.14ab713272431p+0, 0x1.cb7e889c1b542p+2, 0x1.fbab7f752b254p-3, 0x1.3d084924b7198p-6, -0x1.5faa8a82a5615p-2, 0x1.ece944d297e7fp-2,
        -0x1.a451838052a0bp-1, 0x1.6211b02bac563p-3, -0x1.68bd159fa4759p-1, -0x1.b13d74d594f27p+1, -0x1.36ba237cdcca7p+2, 0x1.a95c31593e5fbp+0,
        0x1.5c5ef0d138ed3p-5, 0x1.6ce7cd0353719p+2, 0x1.1c5baf533f423p+0, -0x1.21741d084e832p+0, -0x1.4f3816c7c2a1dp-2, 0x1.1c71b11d43ddap-1,
        0x1.7340314877681p+2, -0x1.1a258f7121ab5p+3, -0x1.2c16c61522a6fp+1, 0x1.81aed21002ac8p-1, -0x1.358d1526d8b1ep+1, 0x1.c2ef18512f9d8p-3,
        -0x1.084c7b02d59d5p+0, -0x1.11863a41446dfp-3, 0x1.b5014b599aa61p+0, 0x1.05621fafc8b00p+3, -0x1.51a3bf3ff9f3bp-8, 0x1.648b652370479p+1,
        -0x1.b2ef332922384p-3, 0x1.c52a0ec743201p+0, 0x1.d014bc4fa7074p-1, -0x1.202795703f2d4p+0, -0x1.dce2089e34331p-3, 0x1.8988e368f0846p+0,
        0x1.163a5c1c6088dp+2, -0x1.1795ee136e71dp+2, -0x1.86fe82517e77dp+0, 0x1.6e00d86d13ff9p-2, 0x1.32495abce4f84p-1, 0x1.57574f722e1acp-1,
        -0x1.61b9e8c47a17fp+0, -0x1.d7cff9a7f72a7p-2, -0x1.1a15a583b2a78p-2, 0x1.d3ac598fbe4e8p-1, -0x1.8427f6bf0e9e3p-1, 0x1.3e817408e6589p-1,
        0x1.81a8cc926a505p-6, 0x1.721dda059a73bp+1, 0x1.4903e3ba4f1bcp-1, -0x1.2e61309c7ffdep+1, -0x1.4e6b6177ea1c7p+0, 0x1.61c9e9c37d98bp-1,
        -0x1.70780926196f4p-1, -0x1.ccfc4ced189cbp-2, -0x1.ab9dd30f31206p-5, 0x1.b07901739d869p-3, -0x1.e6613249ff279p-1, 0x1.0e7b382f9c4fdp-5,
        -0x1.38052d666a982p+0, -0x1.17f3bca5b835ep-4, -0x1.3de3fbbd7b203p+0, 0x1.1f75b81301648p+0, 0x1.700c7c0f45176p+2, 0x1.3b269df97aaacp+0,
        0x1.c3325e0fef7b1p-8, 0x1.b3441bb8c32a9p+2, 0x1.8332378ab0c89p+0, -0x1.5b3743632c1f4p-1, -0x1.f50fac456dc86p-3, 0x1.4d5ac03ff6901p+0,
        -0x1.2ad5cfaacd9e8p+1, -0x1.86113404ea4a9p+3, -0x1.4209246bf0132p+0, 0x1.13dd00f776c48p-1, -0x1.63d4bad7d7c2dp+2, -0x1.8c66803ca64e9p-7,
        -0x1.45212513b5bf7p+0, -0x1.7f048d2d7a8c9p-3, 0x1.ee171d52f71dep-1, 0x1.3f4069e7fb268p+3, 0x1.71aae6c8f7553p+0, 0x1.86004b7f5a533p+0,
        -0x1.c32848c9727a4p-6, 0x1.b5389b52007ddp+1, 0x1.048461f9f01b8p+0, -0x1.0bf5515054ac3p+0, -0x1.bd3b1c35c0ac3p-3, 0x1.7956d19dece57p+0,
        0x1.179b30728e92dp+2, -0x1.291ed17c5ef63p+2, -0x1.0cc996b7670a0p+0, 0x1.679af83e6a9eep-2, 0x1.e750133dca65fp-3, 0x1.42f78282fc9f2p-1,
        -0x1.8844f1a1986bap+0, -0x1.4734dd575e8bap-1, -0x1.186579d75c72cp-3, 0x1.7aec7c957cd46p+0, -0x1.503a647fdc593p+0, 0x1.0ac20f03a901fp-1,
        -0x1.61883cf13e437p-17, 0x1.2d1148fd9fd37p+1, 0x1.ccd46a4ffff29p-1, -0x1.057ca2120e1f8p+1, -0x1.03f0563ed0f62p+0, 0x1.666d018b1a7adp-3,
        -0x1.fbff04577d955p-1, -0x1.830a792ab93c2p-4, 0x1.eab1557801996p-2, -0x1.c1b190b13da52p-6, 0x1.de1a0cf1800a8p-1, -0x1.2941d58d65aebp-2,
        -0x1.b4ecb74ddf86ep+1, -0x1.7c41dd1a21ea3p+0, -0x1.4d21ff2e48e8ap+0, 0x1.4425e13b18dacp+0, 0x1.ef50ebaade658p+1, -0x1.cc96c7015bcabp-7,
        0x1.38d4420c140a8p-1, 0x1.f125d4a5df224p+1, 0x1.8a527a20578e6p+0, 0x1.2af0896a776d2p-1, 0x1.e56564dea6e9ep-3, 0x1.6b923a29c779ap+0,
        -0x1.cd917939a7c18p+0, -0x1.ab0ebedfa43fep+2, 0x1.25929d2616144p-2, -0x1.0a29c779a6b51p-2, -0x1.0a60e51d25aabp+2, 0x1.099af690eb753p-3,
        -0x1.a77b5aea3161ap+0, -0x1.5198c2da04c3bp-2, 0x1.3fc7f0c4f999bp-1, 0x1.f993f290abb45p+2, -0x1.147182235b4eep+0, 0x1.4219008205ff2p-2,
        0x1.a2654279f813ap-2, 0x1.212378ab0c88ap+1, 0x1.d073761961d0dp-1, -0x1.f32101d847545p-1, -0x1.04b4e478bafccp-2, 0x1.5fc2a8869c66dp+0,
        -0x1.711cdeef1f6e4p-9, -0x1.4b6cd6c2efd44p+1, -0x1.312f24b0b970dp-1, 0x1.100e13bef9a57p-2, -0x1.2ab474107314dp-3, 0x1.4e527d7b55e1bp-1,
        -0x1.f1aa60913a4f8p+0, -0x1.f48ec021c39f2p-1, -0x1.f0b970cf75f48p-3, 0x1.a32f01754b05bp-1, -0x1.52f3003d3ca17p-1, 0x1.229eeb123231bp-1,
        -0x1.07a7e4603491ep-17, 0x1.f1b402d16b980p+0, 0x1.ccdff9d03b165p-1, -0x1.4b61672324c83p+0, -0x1.7580f8b8e3e1cp-1, -0x1.1996bf749f8f2p-6,
        0x1.42e2328f9f44dp+0, -0x1.2b8bef8ceb357p+0, -0x1.9f946a85afd7dp-3, -0x1.abf5265d36e7dp-7, 0x1.d262dc6e2a800p+0, -0x1.0376922d948dcp-2,
        -0x1.b66577531db44p+2, -0x1.7803a322af577p+1, -0x1.1b92e1ef73c0cp+0, -0x1.f63486f049a99p+1, 0x1.412bb6672fba0p+2, 0x1.052c7325918a0p+1,
        0x1.2356ee235ea9ep-2, 0x1.0a5aff2a172acp+1, 0x1.75d80e496edeep+0, 0x1.71f666234a87ep+0, 0x1.5046fd1493350p-3, 0x1.eb136a400fba9p-1,
        0x1.15a67a52ac754p+3, -0x1.5f9dc725c3deep+3, -0x1.23253543aeab8p+1, 0x1.1270b06c43f60p-3, -0x1.2a97e132b55efp+0, 0x1.9f71eafee6fb5p-4,
        -0x1.98c7e28240b78p+0, -0x1.a6f573b503827p-2, 0x1.d9a5a54096c90p-1, -0x1.681669ced0b31p+0, 0x1.3cc3dab5c39bdp+1, 0x1.bf8f9b13165d4p+0,
        0x1.96baefaa9d4d0p-4, -0x1.574cbb9a7561bp-1, 0x1.d795c77d01b36p-1, -0x1.091e321a2e7f7p+0, -0x1.6a4a713d59fdap-2, 0x1.12c636b096356p+0,
        0x1.85cca70d1fa33p+2, -0x1.daef0ae536502p+1, -0x1.e0caf709b738ep-1, 0x1.c97ad304f5324p-3, -0x1.51021bd12654ap-12, 0x1.4f24e6695604fp-1,
    },
    {
        -0x1.1d043e5321e60p+0, -0x1.5f3f60681fa41p-3, -0x1.541ba7fc32ebep+1, 0x1.287b352a84381p+2, -0x1.bf69014b599aap-4, 0x1.6be878fabda0ep+0,
        0x1.a7687e0786a0ep-9, 0x1.59546d3f9e7b8p+1, 0x1.409db1564ec13p-1, -0x1.317fb69984a0ep+0, -0x1.a8d533a39b7b2p-3, 0x1.6e88effe2a3cfp+0,
        0x1.a62c55c96030cp-1, -0x1.8cb0dafebeb76p-3, 0x1.e0e09e3ae90a2p-1, 0x1.432d9c7063955p-6, 0x1.80279dd3bafd9p+1, 0x1.c42e33eff1950p-2,
        -0x1.de184eab5ebe0p-1, -0x1.a139feff4f002p-3, 0x1.f8ca57a786c22p+1, -0x1.3e6defc7a3982p+1, -0x1.f9aad601ffb48p-1, 0x1.62de5d18090b4p+1,
        -0x1.9300988140b25p-5, -0x1.0b512231832fdp+2, 0x1.06b6d00b45ae6p+0, -0x1.4c31055b89939p+0, -0x1.09937740a93d8p-3, -0x1.41ff3bb4e1f48p-2,
        0x1.3a23315d701dap+1, 0x1.3780a9de8b3b3p+1, 0x1.0f4e1becc590ap-1, 0x1.40199324099f9p-4, 0x1.a4221858bc59cp+2, 0x1.1e15c05ba5424p-1,
        -0x1.dd742dcf4623dp-1, -0x1.992ef5b6d0e20p-3, 0x1.ae811b1d92b80p+1, -0x1.e31f687b139c9p+0, -0x1.1cf77f27fe4bdp+3, 0x1.67801b4352652p+1,
        -0x1.86a46c5b72ed6p-4, -0x1.87a450acc0bddp+1, 0x1.14ab9cd15c7e8p-1, -0x1.202a9930be0dfp+0, -0x1.861a1db877ab3p-3, 0x1.0cccbc05d52c1p+1,
        0x1.407e7c06e19b9p+0, -0x1.e6394face67d7p+0, 0x1.0d1a61ab15c2ep-1, 0x1.93627da399cdap-4, 0x1.ececb097e2e03p-1, 0x1.40103353ea62ep-1,
        -0x1.1ade657b84dbap+0, -0x1.18ffe0f64f7d1p-3, -0x1.7f91600f34507p+1, 0x1.10a42f1ed17c6p+2, -0x1.02b0c1d44b465p-3, 0x1.53e90ff972474p+0,
        0x1.3720a5e7db9bfp-4, 0x1.534755ffe6d59p+2, 0x1.4baddecafc123p-1, -0x1.288e9b38d60a6p+0, -0x1.8999cf497ecf1p-3, 0x1.594a9db303cdfp-2,
        0x1.b57056aa30c09p-1, -0x1.e9a4fa1fec2e9p-4, 0x1.be3b9785c3230p-3, 0x1.425ac61f33a1fp-3, 0x1.87a27ae9ab29ep+1, 0x1.12322e5075636p-1,
        -0x1.031769a91105ep+0, -0x1.2a3ec02f2f987p-3, 0x1.edcd141a6937dp+1, -0x1.233c60029f16bp+0, -0x1.7aec0a7fb5c2cp-1, 0x1.0878ee2867275p+2,
        -0x1.ae618ce2d1f1dp-3, -0x1.5d09e12a51e32p-3, 0x1.183265add9c28p+0, -0x1.3338c5436b8fap+0, -0x1.70fe57b446ef0p-4, -0x1.c3d2630ec3116p+0,
        0x1.d567847397a75p-2, 0x1.9b549c39870a5p-1, -0x1.bb10fd7e45804p+0, 0x1.2db4931a2397bp-1, 0x1.9c0a06e9ff0ccp+2, 0x1.b680edd12952ep-3,
        -0x1.f79dab7711af5p-1, -0x1.9634472f697a1p-3, 0x1.c28df37329c34p+1, -0x1.f49f185e9b96dp-1, -0x1.6e961804d9839p+2, 0x1.196fef7c243ddp+2,
        -0x1.25530489d27c4p-2, -0x1.416e935b91f71p+1, 0x1.f9edaec4a4096p-1, -0x1.1ca1ad6451b93p+0, -0x1.98093385688a3p-3, 0x1.bf2f33ca31e7ep+0,
        0x1.42509bf9c62a2p+2, -0x1.7f334c5da6a44p+1, -0x1.11d2ccc10e52bp-1, 0x1.ddbea7701bf1dp-3, 0x1.cb4817c6c6229p-1, 0x1.2946f22cd8a62p-1,
        -0x1.1ebe0589acbc9p+0, -0x1.430ad46f587d7p-3, -0x1.2a6527a20578ep+0, 0x1.c8323358f2e06p+0, -0x1.6ac13efa10d2bp-3, 0x1.c924a855f4ff2p-1,
        0x1.4a5d6bebe1651p-3, 0x1.3e71c10d7be98p+2, 0x1.40734a7a77956p-1, -0x1.2e9c12f09d8c7p+0, -0x1.a34c787e96dedp-3, -0x1.9dd9f1787dc02p-2,
        0x1.bb8f8a4c1ebc8p+0, -0x1.baa6457986d4ap-2, 0x1.4f56506ead5ccp-1, 0x1.b9c6855ffbbe2p-5, 0x1.35a55d1c3ac93p+2, 0x1.49cd8482b11fdp-1,
        -0x1.124f00ef1348bp+0, -0x1.a5604189374bcp-3, 0x1.6782fd75e2047p+1, -0x1.fd75e2046c765p+0, -0x1.b2c7eae5bc87ep-1, 0x1.18d234eb9a177p+1,
        0x1.edc9dfb2829ebp-3, -0x1.a03400b88ca3ep+1, 0x1.7e839a53d3bcbp-1, -0x1.1d0667f90d9d7p+0, -0x1.b7a2f799dd94dp-8, -0x1.172e946801712p+1,
        0x1.0dc842fa50939p+1, 0x1.1bc5ac471b478p+1, -0x1.3f2869ab9544ap-1, 0x1.6c58eeae9ee46p-2, 0x1.280f5e41d4b6ap+3, 0x1.438fabda0dfdfp-1,
        -0x1.06d5ae1cde5d2p+0, -0x1.cf004e039911bp-3, 0x1.840d66f0cfe15p+1, -0x1.9da2c669057d1p+0, -0x1.52c679cc74b84p+0, 0x1.6ae618ce2d1f2p+1,
        0x1.e604ac372b0f8p-4, -0x1.aee12e83a109dp+1, 0x1.5ebda795db9efp-1, -0x1.1695c853c1483p+0, -0x1.743c3a42f1ed1p-3, 0x1.6f94317acc4f0p+0,
        0x1.d85caafbc1acep+0, -0x1.be887229e9079p+1, 0x1.059d84e0a4f0ep-2, 0x1.b746455eaee20p-3, 0x1.8f13be22e5de1p+0, 0x1.768c627971dbep-1,
        -0x1.2a01bc98a222dp+0, -0x1.9a370b2f082b4p-3, -0x1.3309dc21d4662p-2, 0x1.15e1ba9a9b216p-2, -0x1.768cfcd324d5ap-3, 0x1.28fff87343c48p-1,
        0x1.9320f46c4e06fp-3, 0x1.299bbadc0980bp+2, 0x1.3b32342fb2753p-1, -0x1.35b530ced4e4dp+0, -0x1.17f3351662421p-2, -0x1.df3b6e6b17a61p-1,
        0x1.6271de69ad42cp+1, -0x1.def533f42352fp+0, 0x1.68ecdf91cb6f0p-1, -0x1.5b384266acdd4p-4, 0x1.07bdcf0307f24p+2, 0x1.7d28ab19f49ddp-1,
        -0x1.3b9b56323bbc7p+0, -0x1.0c821d7c11c95p-2, 0x1.6db3d07c84b5ep+1, -0x1.6ee17a02fb5d0p+1, 0x1.9069e7fb267c7p+1, 0x1.e5db445ed4a1bp+0,
        0x1.d51e900dff9d0p-2, -0x1.0e74ea8da7f3dp+1, 0x1.46e7ece3c3895p-1, -0x1.dbb479efb026ap-1, 0x1.50bb99c99534ep-5, -0x1.1e2e126202539p+1,
        0x1.7c20791c4b902p+1, -0x1.3845fe1112770p+3, -0x1.f10acc0bdcad1p+0, 0x1.5ee3bb25db5bep-2, 0x1.ba0ee06d93815p+2, 0x1.63a132144f426p-1,
        -0x1.1a8672756861fp+0, -0x1.d2ef332922384p-3, 0x1.2841355475a32p+1, -0x1.42f7d665d2c2bp-1, 0x1.af517a46173b8p+1, 0x1.e4dad31fcd24ep+1,
        0x1.f718075dc252fp-3, -0x1.c6acb85a4f00fp+0, 0x1.5f73f671e1c4bp-1, -0x1.127913e81450fp+0, -0x1.9676493278f91p-3, 0x1.1799e518f3ecdp+0,
        0x1.b1cdd1af8a9cap-1, -0x1.9035a426bb55bp+1, -0x1.139c842fa5094p+0, 0x1.903a2b74f8d06p-2, 0x1.34a6dacabc515p+0, 0x1.683d46b26bf87p-1,
        -0x1.38f041461b6d4p+0, -0x1.0fccd45989085p-2, -0x1.d7079e59f2baap-4, -0x1.9b6b44b6572e5p-8, -0x1.5e95208e15012p+0, 0x1.c2c87b2e74879p-2,
        0x1.814b599aa6091p-3, 0x1.f2c7c957cd467p+1, 0x1.352490d900b7bp-1, -0x1.68620ab713272p+0, -0x1.d75f40d837642p-2, -0x1.3a84dfce3150ep-2,
        0x1.77fc6540cc78fp+1, -0x1.d53eace3f9394p-1, 0x1.56dee4fd453aap-1, -0x1.0ead54b7675fep-4, 0x1.38ee9dd7ecbb8p+1, 0x1.6191006de4093p-1,
        -0x1.1ed612c6ac216p+0, -0x1.2c4ab961b5fd8p-3, 0x1.90d943d394673p-1, -0x1.c097e56473472p+2, 0x1.575379fa97e13p+2, 0x1.4b55ef1fddebep+0,
        0x1.a4d170a07c0bfp-2, 0x1.86a0a958537e3p+0, 0x1.8abacc1948a66p-1, -0x1.f56550bcb0f5dp-1, -0x1.62578e066879ep-5, -0x1.9fb0559dc1468p-2,
        0x1.e738088509bfap+3, -0x1.2ad0d0678c005p+4, -0x1.2b5ba2be0589bp+0, 0x1.6f920e8add3e3p-2, 0x1.2f39c94f69caap+1, 0x1.1af962570d2d1p-1,
        -0x1.1753825e13b19p+0, -0x1.d45fc63934d4fp-3, 0x1.fab594a1e3143p-1, -0x1.a9fb6dca07f67p+2, 0x1.05609784ec637p+3, 0x1.ec7c6327ed84dp+0,
        0x1.3f292c4934268p-2, 0x1.7b6a2bedc4942p-3, 0x1.813cddd6e04c0p-1, -0x1.0d96b76709fa5p+0, -0x1.475f3a223abd7p-3, 0x1.efd4aae79fb6fp-1,
        0x1.cf723ee1bd1eep+1, -0x1.41025bfad2999p+2, 0x1.4ccda8eac55b4p-4, 0x1.de2831777150ap-2, 0x1.6a4bec679cc75p+0, 0x1.68aaae94d3614p-1,
        -0x1.4465625a682b6p+0, -0x1.3d90a5d5113efp-2, -0x1.5e79ad95fad3ap-4, -0x1.d82432a90e707p-9, -0x1.3f3f24d8fd5cbp+2, 0x1.a3d090a6abd0dp-2,
        0x1.3e83c94dbc4b7p-3, 0x1.caf14db59578ap+1, 0x1.39cbd70387740p-1, -0x1.9cf52b90a7829p+0, -0x1.4fe596c82e01ap-1, 0x1.7ae41c74aacccp-4,
        0x1.0f442c7fbacb4p+1, 0x1.00fe6d58c8eefp+3, 0x1.9b9855ccbb2f1p-2, 0x1.72d2fb9003c3bp-5, 0x1.5caf5fd47bedbp+0, 0x1.332e52f9a217fp-1,
        -0x1.032cf95d4e8fbp+0, -0x1.70e69d0284bf9p-6, 0x1.226f9d46cd43fp-2, -0x1.f9db3bfb58d15p+2, -0x1.316ea209aaa3bp+3, 0x1.c140895d0b73dp+0,
        0x1.06d018b1a7ad6p-3, 0x1.856feb4a6655ap+1, 0x1.d8d1c7de5082dp-1, -0x1.05d883ba3443dp+0, -0x1.16bf444e0daa1p-3, -0x1.aed1b20edb651p-2,
        0x1.37872b020c49cp+4, -0x1.60b80ecfa69bep+2, -0x1.3565cb35f3d7dp+1, 0x1.914be6885fb57p-1, 0x1.a8644bd9f3260p-1, 0x1.6765922b104f0p-2,
        -0x1.1180b242070b9p+0, -0x1.71e5e8fd84fb8p-3, 0x1.0f28d8665e02fp+0, 0x1.6ae18413f6571p-1, -0x1.abff583a53b8ep+0, 0x1.8ca0663c74fb5p+1,
        -0x1.93dbba2580423p-4, 0x1.de01182df42f1p-1, 0x1.c92c1d953c3ccp-1, -0x1.10c271fff79c8p+0, -0x1.8b0e3623a87bbp-3, 0x1.3b595e4027378p-1,
        -0x1.1077e9bdebaadp-8, -0x1.e1287f7b0a626p-1, -0x1.31718eb895076p+0, 0x1.6559b72b7ad81p-1, 0x1.1e6fd651b0cccp+0, 0x1.4b1dc50ce4eadp-1,
        -0x1.587f993d5347ap+0, -0x1.8ff9f1c90597fp-2, -0x1.89740f9c5535cp-3, -0x1.e5a28af3a847ap-8, -0x1.2bb65ecc3e319p+2, 0x1.d636595860ea2p-2,
        0x1.892db39771a13p-3, 0x1.9455000c9539cp+1, 0x1.1055615b64aaap-1, -0x1.0c54046412cf1p+1, -0x1.0e77b395c4220p+0, 0x1.8879702e6644ep-1,
        0x1.9a3c536d655e3p+0, 0x1.929c1f85d744fp+2, 0x1.e095a1bd5489cp-2, -0x1.005cd9f5aa3bbp-4, -0x1.7f8ee28672757p-2, 0x1.2bb550af44fc9p-1,
        -0x1.83c45605c612ap-1, 0x1.cfea663ac77c3p-3, -0x1.488cc575c0768p+0, -0x1.2c9b62c77574fp+2, -0x1.10c460ed80a18p+2, 0x1.32a4b9884c6a4p+0,
        0x1.60b6a974d8effp-2, 0x1.8047e06961c37p+2, 0x1.e1fe93ef35ad6p-1, -0x1.2413ec460ed81p+0, -0x1.655b89939218ap-2, 0x1.186e08f217093p+0,
        0x1.e2058dde7a744p+2, -0x1.04e7ff583a53cp+3, -0x1.b8e28ed5f138cp+0, 0x1.c55fa72f84521p-2, -0x1.8945b6c3760bfp+1, 0x1.8cbd04d8acd4ep-2,
        -0x1.024e054690de1p+0, -0x1.743a8f72fa1d9p-4, 0x1.56849c068656fp-5, 0x1.7149906cca2dbp+3, -0x1.04b7e4de3b8a2p-1, 0x1.15434a01abd1bp+1,
        0x1.4bf5799440944p-3, 0x1.6993e5fb71fbcp+1, 0x1.a86c043518e68p-1, -0x1.14b20fb224aaep+0, -0x1.bbbfd71b04684p-3, 0x1.634f89ab0f0cep-1,
        -0x1.2fa567b6a6227p-9, -0x1.4ef062d40aaebp+1, -0x1.03220791c4b90p+0, 0x1.39f5a02aad52bp-1, 0x1.84165251dc6bap-1, 0x1.5cdd3fe1975f3p-1,
        -0x1.6508f648c7193p+0, -0x1.cda58a68a42e5p-2, -0x1.0bc748ff4d52ap-2, -0x1.e5cd23dfae25fp-8, -0x1.33f20a73f748ap+2, 0x1.b1baa1511dffcp-2,
        0x1.4d37cea366a1fp-3, 0x1.912c9d16fc9bcp+1, 0x1.0b85546837210p-1, -0x1.5b9d2bf551505p+1, -0x1.68d9d7774aba4p+0, 0x1.4c09a24031487p-1,
        0x1.42ec6f2983871p-1, 0x1.03d80c308feacp+3, 0x1.7895365d8a1edp-2, 0x1.076912be1db27p-4, -0x1.7dde812a370b3p-2, 0x1.629fe004b7f5ap-2,
        -0x1.cb7315a151f4cp-1, 0x1.d473caa8046b7p-6, -0x1.9c296b3354c12p+0, -0x1.7baecd07852f8p+0, -0x1.67401c4fc1df3p+2, 0x1.6b2dae8ef4243p-1,
        0x1.2cbe40420f6f1p-2, 0x1.62a32f4491299p+2, 0x1.24da09cc319c6p+0, -0x1.b0af1602a0c43p-1, -0x1.936b8f9b13166p-3, 0x1.664b33daf8df8p+0,
        0x1.228d28720f111p-3, -0x1.220cb6c7a7c9ep+2, -0x1.7c853c148344cp-1, 0x1.5d459890851dep-2, -0x1.b1720c8cd63ccp+1, 0x1.277ca3bf8d493p-2,
        -0x1.2e376922d948ep+0, -0x1.f9d9ab01a0e9fp-3, -0x1.b977bb22805d9p-6, 0x1.05c27a63736cep+4, -0x1.30787485e3da3p+1, 0x1.e5428abf0b433p-1,
        0x1.c4ed047ab903cp-4, 0x1.f459210385c68p+0, 0x1.b643f44b96d74p-1, -0x1.05dd4c76d117bp+0, -0x1.5215d47d9b365p-3, 0x1.8665f4509f54cp-2,
        -0x1.1863acab4cd2fp-9, -0x1.267db2b346131p+1, -0x1.2f0062258f05cp-1, 0x1.5bd41df9e60a9p-1, 0x1.3f8ed1bf7ad4bp+0, 0x1.5979af1886df8p-1,
        -0x1.8ed3f9e7b80aap+0, -0x1.4249a48ec021cp-1, -0x1.e26a9b7f4ce74p-3, -0x1.1e825d4e2004cp-7, -0x1.411858bc59b80p+2, 0x1.9d2094cafdbfbp-2,
        0x1.9be94fba5276cp-4, 0x1.5e1df3300de4cp+1, 0x1.22268e09429eep-1, -0x1.87e4e69f05ea2p+1, -0x1.65ed9dfdac68bp+0, 0x1.4711368929091p-3,
        0x1.10e93e1c9b414p+0, 0x1.069fe43675dddp+3, 0x1.ea1059ea57215p-2, 0x1.7b3f6113ec1b2p-5, 0x1.52f2f9873ffacp+0, 0x1.041dec7a113e1p-2,
        -0x1.2f9008205ff1ep+1, -0x1.19a5daf07bfe8p+0, -0x1.4780cb6c7a7cap+0, -0x1.ab9ff4fd6d7e9p+1, -0x1.a3a11233df2aap+2, 0x1.0e00d1b71758ep-2,
        0x1.b82ff8ec0f883p-2, 0x1.532c0e7bc3c5cp+1, 0x1.0f9a6b50b0f28p+0, -0x1.b376e0063a81bp-5, 0x1.d86fdb5a2e49cp-3, 0x1.174e3369b9d80p+0,
        0x1.530c0ad03d9a9p+2, -0x1.34c6bce8533b1p+1, -0x1.222048caca133p-4, 0x1.293ad1b8190b9p-4, -0x1.54b545c78a6dbp+0, 0x1.aad2fe3f359ffp-2,
        -0x1.60406c00da1a9p+0, -0x1.defbb0e5e6794p-2, 0x1.d13be22e5de16p-3, 0x1.18b0f49491f2ep+3, -0x1.418201cd5f99cp+1, 0x1.308decbd2d1cap-3,
        0x1.5de3905db0b54p-4, 0x1.69158b602389dp-8, 0x1.907545267abe1p-1, -0x1.01a8deb0fadf3p+0, -0x1.25fe395662e32p-3, 0x1.db5a4e8015ba0p-5,
        -0x1.a10ed049d151cp-9, -0x1.0163e4abe6a33p+1, -0x1.65c5062eee2a1p-3, 0x1.7f6035cabd281p-1, 0x1.9f8aa00192a73p+0, 0x1.5ea00ba3a2311p-1,
        -0x1.eb45e0b4e11dcp+0, -0x1.e117fefa4682ap-1, -0x1.3948cea5eae0bp-2, 0x1.8ada98676a726p+0, -0x1.7cff759685122p+0, 0x1.06da122fad6cbp-1,
        -0x1.0c2c58ad7c08cp-17, 0x1.235fcc1871e6dp+1, 0x1.aab8660d7b12cp-1, -0x1.3c2d7b634dad3p+1, -0x1.1bcbb3c81908ep+0, -0x1.1ab2979760da3p-1,
        -0x1.cf35455c2aa34p-1, 0x1.6192e6f7f13dcp-1, 0x1.827d028a1dfb9p-2, -0x1.cb0f7da16b752p-6, 0x1.34ec95bff0457p+1, -0x1.7013d41d4e199p-4,
        -0x1.6213a92a30553p+2, -0x1.2c5a038194c01p+1, -0x1.bc1248d7e0264p+0, 0x1.76314013ec461p+0, 0x1.c4148344c37e7p+0, 0x1.fce89d0ceba0dp-2,
        0x1.3dbe893d2b03cp-1, 0x1.0e5d9e40c8473p+1, 0x1.28d434a01abd2p+0, 0x1.a9e59f2ba9d1fp-2, -0x1.d86f3a4a7ea95p-3, 0x1.8a5e56cd6c2f0p+0,
        -0x1.01c5b4aa9717ep+0, -0x1.519b1b79d909fp+2, -0x1.c6da59fe23310p-6, -0x1.4e6a260e87824p-3, -0x1.77ad7d7c2ca15p+0, 0x1.abd1a3cc2282ep-2,
        -0x1.3f84449dbec25p+0, -0x1.3b71f50fe1f55p-2, -0x1.f77ea1c68ec53p-4, 0x1.1f20d349be8ffp+3, -0x1.886f47b677f6bp+0, -0x1.534de032b02b8p-4,
        0x1.3fcf660440d76p-3, 0x1.7c21c6fa24f4bp-3, 0x1.8a156fd3cd721p-1, -0x1.0df3a57eaa2a1p+0, -0x1.1070ee7fa4fbdp-2, 0x1.0badc0980b242p-3,
        -0x1.1c26152c50daap-9, -0x1.87f3493858362p+0, 0x1.387ecc8eb96bcp-3, 0x1.1245dad5a40bep-1, 0x1.6fb069bfb73a9p-1, 0x1.5e167f9e45d0cp-1,
        -0x1.1d044f1a1986cp+0, -0x1.5f3ef50855391p-3, -0x1.541ba7fc32ebep+1, 0x1.287b352a84381p+2, -0x1.bf68cb9b74653p-4, 0x1.6be878fabda0ep+0,
        0x1.a754ba8ed4103p-9, 0x1.59546d3f9e7b8p+1, 0x1.409db1564ec13p-1, -0x1.317fb69984a0ep+0, -0x1.a8d49293ebdabp-3, 0x1.6e88effe2a3cfp+0,
        0x1.a62c526e61dd7p-1, -0x1.8cb0cd92c56a0p-3, 0x1.e0e09adfeab6cp-1, 0x1.4322b4b5d4b8bp-6, 0x1.80279dd3bafd9p+1, 0x1.c42e33eff1950p-2,
        -0x1.de1858bc59b80p-1, -0x1.a1390d67c78f7p-3, 0x1.f8ca57a786c22p+1, -0x1.3e6defc7a3982p+1, -0x1.f9aad601ffb48p-1, 0x1.62de54b48d3aep+1,
        -0x1.930931acf642cp-5, -0x1.0b512231832fdp+2, 0x1.06b6d00b45ae6p+0, -0x1.4c31162281345p+0, -0x1.099227b550af4p-3, -0x1.41ff3bb4e1f48p-2,
        0x1.3a23315d701dap+1, 0x1.3780a9de8b3b3p+1, 0x1.0f4e11dbca969p-1, 0x1.401500c31e784p-4, 0x1.a4221858bc59cp+2, 0x1.1e15c05ba5424p-1,
        -0x1.dd7460242d05fp-1, -0x1.992d8b5385b91p-3, 0x1.ae8123810e886p+1, -0x1.e31f687b139c9p+0, -0x1.1cf77f27fe4bdp+3, 0x1.678012dfd694dp+1,
        -0x1.86a82d5b2cf76p-4, -0x1.87a450acc0bddp+1, 0x1.14ab99765e2b3p-1, -0x1.202acb85a4f01p+0, -0x1.8618a5e93334ep-3, 0x1.0cccbc05d52c1p+1,
        0x1.407e7c06e19b9p+0, -0x1.e6394face67d7p+0, 0x1.0d1a5af5191c3p-1, 0x1.93601c4a637b8p-4, 0x1.ececb3f2e1339p-1, 0x1.40102942ef68ep-1,
        -0x1.1dab191dde376p+0, -0x1.41d53cddd6e05p-3, -0x1.571bf37b8d3f2p+2, 0x1.b55885d31337fp+2, -0x1.1a4665142bdc0p-4, 0x1.4f4916ca46e09p+0,
        0x1.ef5166cfedbe9p-5, 0x1.fc76b7ed41b76p+1, 0x1.548fee1f2cebfp-1, -0x1.25c12f09d8c6dp+0, -0x1.7c166673d25fbp-3, 0x1.1ea009f623077p+1,
        -0x1.3005a2d72ffd2p-1, -0x1.9bb2fec56d5d0p-4, 0x1.1c0dfc42055e1p-2, 0x1.11d6cf850df16p-3, 0x1.918622c450269p+1, 0x1.09f1cfbb94962p-1,
        -0x1.07cb923a29c78p+0, -0x1.3a162bbb6fad3p-3, 0x1.226d82ba5a038p+1, -0x1.f462a86bc4744p-2, -0x1.44728e92d55a4p-1, 0x1.f49e44fa05144p+1,
        -0x1.4838a639bb0cbp-3, 0x1.36030c23fab11p-3, 0x1.2151b4fe79ee0p+0, -0x1.28c7b02d59d56p+0, -0x1.dca2e36f509adp-5, -0x1.30e23af31b153p-3,
        0x1.5bdc37a3db3c0p+0, 0x1.3579bfdf7e804p+0, -0x1.d3d4280ae1049p+0, 0x1.f268bf063aacap-2, 0x1.8be5753a3ec03p+2, 0x1.8f93f1b9ec1f8p-3,
        -0x1.06096787ce960p+0, -0x1.01cbccf28c79fp-2, 0x1.d14c87980f55ep+1, -0x1.3004ea4a8c155p+1, -0x1.2d1ea78af3e47p+3, 0x1.9ad2aa5c5f7c6p+1,
        -0x1.33dd4e2450416p-2, -0x1.9e33b5393250bp+1, 0x1.fe704bc27631bp-1, -0x1.1a554b8bef8cfp+0, -0x1.50c5ddc54294dp-3, 0x1.149003eea209bp+1,
        0x1.6bddf43c7d5edp+2, -0x1.6f01fb82c2bd8p+1, -0x1.055ac03ff6901p+0, 0x1.a6d40753b1580p-3, 0x1.3152b0a6fc58bp+0, 0x1.01843f9541454p-1,
        -0x1.1ed3a604e1e71p+0, -0x1.3c1813f2fc0b8p-3, -0x1.164156e264e48p+1, 0x1.7b8dde7a743a6p+1, -0x1.b312b1b36bd2bp-4, 0x1.9f60dd90696f3p-1,
        0x1.28b0a8a9d7d54p-3, 0x1.3f9780baa582ep+2, 0x1.4651598ee78efp-1, -0x1.2b2a8c9b84556p+0, -0x1.8f0defaccba58p-3, -0x1.3fe004b7f5a53p-1,
        0x1.1a0913a4f8727p+1, -0x1.1704d6ff55b61p-2, 0x1.ac45ad893aa6cp-1, 0x1.cb7030bf90793p-5, 0x1.10ccc03793144p+2, 0x1.4313b76ce9376p-1,
        -0x1.1489e34330d74p+0, -0x1.d3869d3d93088p-3, 0x1.18d6238da3c21p+1, -0x1.340dd3fe1975fp+0, -0x1.8b6c15d2d01c1p-2, 0x1.1df52fc2656acp+1,
        0x1.3e3b5469e4a03p-3, -0x1.a20d90e23af32p+1, 0x1.a63d12b005ecbp-1, -0x1.1a08e15011905p+0, 0x1.6590e8f0efc1cp-6, -0x1.2dda8bd230b9ep+0,
        0x1.b4eeccd1d54a5p-1, 0x1.c16422bf47a91p-1, -0x1.3915bdd76683cp+0, 0x1.011ecfcedfcc8p-1, 0x1.2bab25b317efep+3, 0x1.ea887de8632b5p-2,
        -0x1.0c11a11233df3p+0, -0x1.040d547c5916fp-2, 0x1.d7a86940357a3p+1, 0x1.928c977d8a9a5p-4, -0x1.d67ae6502b918p-3, 0x1.84e7e62dc6e2bp+1,
        -0x1.0b3508f648c72p-2, -0x1.d7b1c0010c6f8p+1, 0x1.b81e3d01e90e5p-1, -0x1.1a6d15ad106eep+0, -0x1.7d3c28a53ab79p-3, 0x1.0caa7589efd87p+1,
        0x1.a641b328b6d87p-4, -0x1.112c01e68a0d3p+2, -0x1.1ebc408d8ec96p+0, 0x1.26e404f7b6856p-2, 0x1.6ea341b907f3fp-1, 0x1.3e1dbf2da7d8fp-1,
        -0x1.27c0f45176146p+0, -0x1.9ad9ad85dfa87p-3, -0x1.dcfd66c88bf57p-5, 0x1.969bfb73a9451p-2, -0x1.21ad85dfa871ap-2, 0x1.04ca6d76fbdfep-1,
        0x1.4e0d9ca0b516dp-3, 0x1.09c2374794ea0p+2, 0x1.457f6611acd0bp-1, -0x1.3ddb445ed4a1bp+0, -0x1.11c9c17f91b09p-2, -0x1.49f54591da887p-1,
        0x1.20e5d5b24e9c4p+1, -0x1.a17eed45e9186p+0, 0x1.318397cf94fe3p-1, 0x1.4408490af207bp-7, 0x1.13c243dccea29p+2, 0x1.59ab8122aa4efp-1,
        -0x1.23061c79b34a4p+0, -0x1.1fe3a2d2277fap-2, 0x1.1c30014f8b589p+1, -0x1.892ec6bce8534p+0, 0x1.2d6837f7be122p+1, 0x1.054b599aa6091p+1,
        0x1.e90eb752e8046p-3, -0x1.ba14ad362e903p+1, 0x1.88d1a65061416p-1, -0x1.07401c4fc1df3p+0, 0x1.762b04e66eb47p-4, -0x1.26ab68cef672cp+0,
        0x1.4d651b0ccbc06p-1, -0x1.6bb7e0ac7da1fp+2, -0x1.0020f6f08cc57p+1, 0x1.493fb5f874f14p-1, 0x1.10bf6c2699c7cp+3, 0x1.159e6256366d8p-1,
        -0x1.13ab21815a07bp+0, -0x1.3d9047e140216p-2, 0x1.86c1f42bb6673p+1, 0x1.4562b1a5ffd97p-2, 0x1.87023e9ea1405p+1, 0x1.b1804534bd76fp+1,
        -0x1.d99905f5e3469p-3, -0x1.f4539fba450adp+1, 0x1.98814a177b46dp-1, -0x1.1b69ca9ef5233p+0, -0x1.8119a5c37387bp-3, 0x1.003b4f6167232p+1,
        -0x1.b7613beb4ed43p-9, -0x1.86bf444e0daa1p+0, -0x1.7b05532617c1cp+0, 0x1.6505227eb0094p-2, 0x1.71ae3e6c4c597p-1, 0x1.50fd3e84a00d5p-1,
        -0x1.37024f6598e11p+0, -0x1.1672c5f039b96p-2, 0x1.cc56ad8bbee58p-3, 0x1.eeb62ba097baap-7, -0x1.1670a3004aa8ap-1, 0x1.7dc87c05341c6p-2,
        0x1.66601bc98a223p-3, 0x1.90ec95bff0457p+1, 0x1.3345f831d5652p-1, -0x1.6c988094e5d5bp+0, -0x1.e856fab898626p-2, -0x1.477a2cecc814dp-1,
        0x1.07b163baba7b9p+1, -0x1.1d20afa2f05a7p+0, 0x1.660bd0ee9a7cfp-1, -0x1.57c8b40e64f2ap-6, 0x1.409e236c15d2dp+1, 0x1.59f824696bd46p-1,
        -0x1.0c6da4484944fp+0, -0x1.e0cdbb0955ea1p-4, 0x1.e2ca793576039p+0, -0x1.d9a376922d949p+1, 0x1.2ab5781c714fdp+2, 0x1.5844ae85b9e8cp+0,
        0x1.b65350dfec644p-3, 0x1.3867a02249d6ep-3, 0x1.b0a60ac124222p-1, -0x1.0e67c6b8b6955p+0, -0x1.afe97cb0d5a06p-5, -0x1.6446f9b994e1ap+0,
        0x1.36c48adeebb34p+3, -0x1.16d77d955714cp+4, -0x1.ad790752da986p+0, 0x1.619a4ecb3f2e1p-1, 0x1.06e3ef284167bp+2, 0x1.b50b30b5aa716p-2,
        -0x1.1284167a95c85p+0, -0x1.f5e013d16e1c4p-3, 0x1.9005143bf7271p+1, -0x1.3c35b4edb2f66p+1, 0x1.b2e0c17657753p+2, 0x1.56ca4f440af1dp+1,
        -0x1.ac7424950abeap-3, -0x1.a6e02a77a2cedp+0, 0x1.bde33269df97bp-1, -0x1.1b8d823422468p+0, -0x1.abf26f1dc50cep-3, 0x1.cc964628027d9p+0,
        0x1.d9405dbe21386p-2, -0x1.40860999dcb58p+2, -0x1.1f022dd7a99fap+0, 0x1.911f7e4a88ba5p-2, 0x1.14cf0083b37e4p-2, 0x1.4a38286579d76p-1,
        -0x1.3fef06b37867fp+0, -0x1.3ac6b98d54e7cp-2, 0x1.1e7aed0628383p-3, -0x1.794c8be3924ffp-9, -0x1.4090ea9e6eeb7p+2, 0x1.d07229e90795fp-2,
        0x1.2880a251ceffbp-3, 0x1.8bab8e8ea39c5p+1, 0x1.3a45abdbbb7d2p-1, -0x1.93c3f811f4f51p+0, -0x1.3e1d282ef3329p-1, 0x1.287a14991438ap-2,
        0x1.abb517a46173cp+0, 0x1.16ae5ffa3b9aep+3, 0x1.fbf642e7dc1cdp-3, 0x1.2c16b9aadc0c3p-4, 0x1.6548882f0e0a8p+0, 0x1.29b6516044e43p-1,
        -0x1.03f0dc768dfbdp+0, -0x1.7d307238ac99dp-4, 0x1.f2b7c1a2cd1f0p-2, -0x1.a3ba40d90e23bp+2, -0x1.57789613d31bap+3, 0x1.d797bb7308356p+0,
        0x1.5dce31a6c11f7p-6, 0x1.a7bfb58d1526ep+0, 0x1.f339d1b2e59b0p-1, -0x1.07bca1059ea57p+0, -0x1.3017c56e89a08p-5, -0x1.d385bfc8018bfp-2,
        0x1.245c1e7967cafp+4, -0x1.205d701d9f4d3p+2, -0x1.514f3775b8130p+1, 0x1.e3b63eebce19dp-1, 0x1.39b5f1bef49cfp+1, 0x1.1a534018f4c39p-2,
        -0x1.1608398a65493p+0, -0x1.157038773fd28p-2, 0x1.43912dba4d6e4p+1, -0x1.c94fdf3b645a2p+0, -0x1.2a27bf61aa3f0p+1, 0x1.af11be6e65387p+1,
        -0x1.ae40420f6f08dp-2, -0x1.dfe41ef8e98b5p-1, 0x1.ea07ec5d8bcc5p-1, -0x1.1cf7caa7589f0p+0, -0x1.bafac2a95d5c0p-3, 0x1.d0a65492ff4bap+0,
        0x1.a898046e23ca1p-4, -0x1.1b460242d05f3p+0, -0x1.a855b89939219p+0, 0x1.f837139283fbap-2, -0x1.21d49bce273fep-6, 0x1.3e66559f6ec5bp-1,
        -0x1.587d4e09784ecp+0, -0x1.9d81e39a6eabbp-2, 0x1.47e80389f83bep-3, -0x1.c3b5bba7fb201p-8, -0x1.40a8e2e2b8c76p+2, 0x1.8fbf9e1020df7p-2,
        0x1.3c1db0142f61fp-3, 0x1.44e536501e258p+1, 0x1.1c6c5817ef0a1p-1, -0x1.ffb5aea3161a2p+0, -0x1.f517cca55fa08p-1, 0x1.27141205bc01ap-1,
        0x1.01d19157abb88p+0, 0x1.1f7b3fa6defc8p+3, 0x1.80374ff865d7dp-2, 0x1.2e19fc2a8869cp-4, 0x1.6f22f5ce4dd65p-3, 0x1.fcdf7da9790abp-2,
        -0x1.9222bd9a29e25p-1, 0x1.e5db0b53f118ep-4, -0x1.8a3fe7769c3e9p-3, -0x1.c8a2a90cd423ep+1, -0x1.1cd9f4d37c137p+3, 0x1.2e92817763e4bp+0,
        0x1.4bb316ee2e1b7p-5, 0x1.cd42d490e66cbp+1, 0x1.14e075f6fd220p+0, -0x1.1d12231832fcbp+0, -0x1.925e71a55ec9cp-3, -0x1.f9ef54e204977p-5,
        0x1.d6154003254e7p+2, -0x1.52cb5bb384fd3p+2, -0x1.b854ef459d990p+0, 0x1.c5d2391d57ffap-1, -0x1.5c18eab290e16p-3, 0x1.bf6dabd505807p-3,
        -0x1.13cb2d905c033p+0, -0x1.f1a6ae5512811p-3, 0x1.1d02eec7c957dp+1, 0x1.02a2a0a958538p+3, -0x1.21255d879a939p-1, 0x1.17f034b0e1b4cp+1,
        -0x1.6dbd6550bcb0fp-2, -0x1.e58eeae9ee45cp-3, 0x1.e7d7759d3b0edp-1, -0x1.1a09246bf0132p+0, -0x1.9dc3a2819fa7dp-3, 0x1.a33e5753a3ec0p+0,
        0x1.0e2af8d20e553p-1, -0x1.00626b2f23034p+2, -0x1.110635a426bb5p+0, 0x1.d1b77c02afddbp-2, 0x1.9f4f8d060d604p-2, 0x1.4c1172184b506p-1,
        -0x1.6956084a515cfp+0, -0x1.f2c930601a1c1p-2, 0x1.a0ccc971ce797p-4, -0x1.20947b88c8a23p-7, -0x1.40f340d4dc65cp+2, 0x1.b908ec37cc1f2p-2,
        0x1.05bdbc8e9127ep-3, 0x1.2e39e6ab9b23ep+1, 0x1.1836b8f9b1316p-1, -0x1.5e14b599aa609p+1, -0x1.7408637bd05afp+0, 0x1.28196a3451406p-1,
        0x1.227854a573c27p-1, 0x1.3eff13059641fp+3, 0x1.ca039c6cb2b0cp-3, 0x1.7cf3486198a15p-3, -0x1.8345a0f400ee4p-2, 0x1.008538b984f17p-2,
        -0x1.796bc39d79223p-1, 0x1.08503099fbbf3p-3, -0x1.11e5f9c47c9c3p-1, -0x1.e2c753e707e17p+0, -0x1.13f00ef1348b2p+3, 0x1.14200c0f01fb8p+0,
        -0x1.d288b8f6ac195p-5, 0x1.21ae8e1d6494dp+2, 0x1.58fa48301a7a0p+0, -0x1.ef8854cdb7ae5p-1, -0x1.066f0cfe15443p-2, 0x1.2f4eb646788a5p-2,
        0x1.3b06c43f5f916p+1, -0x1.30405b39e279ep+2, -0x1.a84998d045fe1p+0, 0x1.ad8201cd5f99cp-1, -0x1.3871d60631727p+1, 0x1.2991ff7164c73p-6,
        -0x1.261f7d73c9258p+0, -0x1.d12cfe65cc0cbp-3, 0x1.d1613d31b9b67p+0, 0x1.5f26809d49518p+3, -0x1.204c059210386p+0, 0x1.fe6fe718a86d7p+0,
        -0x1.25f9ecc0881afp-2, 0x1.742f14c08164fp-1, 0x1.08647778dd617p+0, -0x1.171d4f9c1f85dp+0, -0x1.da2d2277fa0cap-3, 0x1.7dbf162ae4b02p+0,
        0x1.343d44998d046p+3, -0x1.14bb4d48882f1p+2, -0x1.539e16d6dc1a4p+0, 0x1.712527d7b55e2p-2, 0x1.865907d912557p-3, 0x1.432fce23e4e19p-1,
        -0x1.8d785f8d2e515p+0, -0x1.447340697c9b6p-1, 0x1.794474a416cb2p-5, -0x1.14fcc71075432p-7, -0x1.3ea82e87d2c7cp+2, 0x1.64d4a35ae37b6p-2,
        0x1.681afedeedb6ap-4, 0x1.26112ba16e7a3p+1, 0x1.241b97353b4b3p-1, -0x1.62a2ec28b2a6bp+1, -0x1.4d523b3636f3bp+0, 0x1.5e612eef00d44p-2,
        0x1.38845132f87adp+0, 0x1.e56659d12cadep+2, 0x1.9ecd00cf32d8ap-2, 0x1.6ee7695b385ffp-5, 0x1.e31bbcf4e874dp-1, 0x1.ea4426a07db97p-3,
        -0x1.50de8709741d1p+1, -0x1.3f61240746456p+0, -0x1.af4e4430b178bp-1, -0x1.fa5e2478854cep+1, -0x1.55d495182a993p+2, 0x1.46eb554e102e5p-1,
        0x1.8c97020fa4b8bp-2, 0x1.23d0b73d188f4p+1, 0x1.19ec1c1d6cf85p+0, 0x1.802b338a7107bp-3, 0x1.6cf8f1eec5452p-2, 0x1.983b37e472dbcp-1,
        0x1.ca2fad6cb5350p+2, -0x1.edbd512ec6bcfp+1, -0x1.d87555ed725ecp-1, 0x1.534ddd837e4f4p-4, -0x1.71b37c99ae925p+0, 0x1.7631d05ca445cp-2,
        -0x1.7d5c853c14834p+0, -0x1.faa2f7e72cca6p-2, 0x1.4100c521dda06p+0, 0x1.f9821294573a8p+1, -0x1.5226b2f23033ap+0, 0x1.16b1e5c0b9991p+0,
        0x1.311a7c83085dap-3, -0x1.8ad6df7545fd4p-2, 0x1.a04e1e71044f2p-1, -0x1.0ad7625204af9p+0, -0x1.b52601f248876p-3, 0x1.4a136e71cda2bp+0,
        -0x1.9a26badd69b0ap-9, -0x1.3154b05b7cfe6p+1, -0x1.8748ddbf6357cp-1, 0x1.824865ca5f344p-2, 0x1.7923a95274412p-2, 0x1.5cc1f93433e43p-1,
        -0x1.ecc55432873bdp+0, -0x1.def4674589771p-1, -0x1.80d53a599821dp-3, 0x1.449491f2dc2b1p+0, -0x1.2cb4070329803p+0, 0x1.1d32251639fe3p-1,
        -0x1.63f51e57e062fp-17, 0x1.00514c22ee419p+1, 0x1.ccdf1fb5a7ed2p-1, -0x1.8e5d074213a0cp+0, -0x1.a3dc69f8c21e2p-1, -0x1.b453741b5acf6p-4,
        -0x1.4bf9907a36270p-2, 0x1.3df3ebf587004p-3, 0x1.39de70633f6a8p-4, -0x1.a4d19b9399d05p-6, 0x1.bd0ca1cef2410p+0, -0x1.ae45de30a25f4p-3,
        -0x1.cad5c31593e60p+2, -0x1.7c87442c7fbadp+1, -0x1.52f8bdec5f395p+0, 0x1.dcdd5d8b17ee0p-8, 0x1.51c9eecbfb15bp+1, 0x1.2fa786c22680ap+0,
        0x1.239ecc0881aecp-1, 0x1.038c436fc1590p+1, 0x1.53fcdab191ddep+0, 0x1.e3a67a52ac754p+0, 0x1.0a4052d666a98p-2, 0x1.4f1cc96462802p+0,
        0x1.3017dae81882bp+0, -0x1.b9f7dfa00e27ep+2, -0x1.29bc01a36e2ebp+0, -0x1.506fd4a431a31p-3, -0x1.c6273929ed395p+0, 0x1.06ce5dc684b43p-2,
        -0x1.d10225742dcf4p+0, -0x1.70d760a48585ep-2, 0x1.4609a092b21edp-1, 0x1.b3150dae3e6c5p+2, -0x1.494bc4fa70740p-1, 0x1.cd87d39e7825bp-1,
        0x1.fe180b8f803b2p-3, -0x1.b61dd6212bc12p-8, 0x1.b56546abb5fbdp-1, -0x1.efddbcdf18ffbp-1, -0x1.8bee79c5bebb9p-2, 0x1.44aa53fc00970p+0,
        -0x1.126ac8982c28ap-8, -0x1.d55432873bc90p+0, -0x1.d9b8fa87f0fabp-2, 0x1.cfa3692634473p-3, -0x1.1de61ead6a30fp-1, 0x1.547c5916f28adp-1,
    },
    {
        -0x1.1cd6f544bb1afp+0, -0x1.79abd8607ec5ep-3, -0x1.95d5a187a4a49p+1, 0x1.556b7aa25d8d8p+2, -0x1.120f13c42d161p-4, 0x1.8fa5b0ff10ecbp+0,
        -0x1.76bf69c6315c7p-19, 0x1.66937d1fe64f5p+0, 0x1.53f02dfae50e1p-1, -0x1.2372b4528283dp+0, -0x1.700b0ffe7ac4cp-3, 0x1.456bfca85cab0p+0,
        0x1.288b11409a240p+0, -0x1.59aa96411f850p-3, 0x1.69ff3f0fe047dp+0, 0x1.1716ee952fb8cp-8, 0x1.115dcc63f1412p+1, 0x1.1085edeb2a85ep-1,
        -0x1.06be0589acbc9p+0, -0x1.7d3e41842ece5p-3, 0x1.0f50a02b84125p+1, -0x1.59c38b04ab607p-1, -0x1.94024b33daf8ep-3, 0x1.313c81908e582p+1,
        -0x1.ab9cfc4f9c4a8p-7, -0x1.cdf4e4430b179p+0, 0x1.3532830a0b1bcp+0, -0x1.32c52a411c2a0p+0, -0x1.44aba38759253p-3, 0x1.56d70e6f2e8c0p+0,
        0x1.28cd2e1b9c3dcp-1, -0x1.a5599ba7bbc64p-5, 0x1.1b822bbecaab9p+0, 0x1.a203554a09638p-6, 0x1.ac68b9fdbd2fap+1, -0x1.158329c098b6fp-5,
        -0x1.fcad39898e89ap-1, -0x1.65edb57aa0b01p-3, 0x1.688c36da87a07p+1, -0x1.66016c10ca52ap-2, 0x1.d50c3d25247cbp+0, 0x1.298e64b231401p+1,
        -0x1.173556232243fp-5, -0x1.9e52ce032db1fp+0, 0x1.3083dbc23315dp+0, -0x1.17ba01eeed890p+0, -0x1.78fe189f33369p-3, 0x1.3a5a8155d5f57p+1,
        0x1.2734648b9ad35p-3, -0x1.002674080f990p+2, 0x1.2fb645a1cac08p+0, 0x1.29c25651456cfp-5, 0x1.3a7773d4e3f28p-2, 0x1.1a3d73fed55d9p-1,
        -0x1.1adfa43fe5c92p+0, -0x1.23f3676b49243p-3, -0x1.e39f340d4dc66p+0, 0x1.b44cc6822ff09p+1, -0x1.008ad4dab847ep-3, 0x1.65667b5f1bef5p+0,
        0x1.56607f1bbef85p-4, 0x1.e83ae2541d8e8p+1, 0x1.5ea01fc598252p-1, -0x1.21ae924f227d0p+0, -0x1.3335fa8dd037cp-3, -0x1.0c6d0d49949e9p+0,
        0x1.911b2e59af9ecp+1, -0x1.0f7c1d87d0438p-2, 0x1.31a9eb2074ea9p+0, 0x1.1f465422411d8p-4, 0x1.25ef99806f263p+2, 0x1.5f1de69ad42c4p-1,
        -0x1.07af20ea5b531p+0, -0x1.558e3c6e45580p-3, 0x1.8b7e90ff97247p+2, -0x1.4a71d60631727p+2, -0x1.a23c353a74701p-2, 0x1.4f14013ec460fp+1,
        0x1.01c50d4bff183p-9, -0x1.3578359bc33f8p+1, 0x1.ae32c1f42bb66p-1, -0x1.2ae568a50507ap+0, -0x1.2a8a626f0afabp-5, -0x1.201f03d145d85p+2,
        0x1.1e2fba01eeed9p+2, -0x1.1359f1e3dd8a9p-1, 0x1.9740c973d1deep-5, 0x1.d939939f84952p-2, 0x1.448a32f44912ap+3, 0x1.c3b6f41d73ae5p-2,
        -0x1.04b5fe542e558p+0, -0x1.a795db9ef7a77p-3, 0x1.2d79e9d0e9920p+2, -0x1.6d0507a6bd6e9p+0, 0x1.07be9856a37acp-3, 0x1.cd79d909f1f15p+1,
        -0x1.bb4f53fb29d77p-3, -0x1.15904b3c3e74bp+2, 0x1.cf71a4880a252p-1, -0x1.14385c67dfe33p+0, -0x1.98b02fde141cfp-3, 0x1.adcf893faf428p+0,
        0x1.3acb7182fa1aep-2, -0x1.a49081c2e33f0p+0, -0x1.fa0c6b484d76bp-4, 0x1.1827ecae13a42p-2, 0x1.45a45fc63934dp-1, 0x1.2c93faf42784bp-1,
        -0x1.22047d3d4280bp+0, -0x1.574b25983ffd4p-3, -0x1.2e12c6ac215bap+0, 0x1.e6eeb702602c9p+0, -0x1.46e0947fd44bap-4, 0x1.ca11050b01bbcp-1,
        0x1.8d3e9f77ffebep-3, 0x1.e58e970718223p+1, 0x1.457db1dc867e3p-1, -0x1.236b4c7f34938p+0, -0x1.5847976e462ecp-3, 0x1.8c5eb313be22ep+0,
        -0x1.33409f2c80919p-1, -0x1.a7d29208aba03p-2, 0x1.08e397ea6cf0cp-2, 0x1.b38f945d19b69p-3, 0x1.2f8ad68837718p+2, 0x1.2e9ade3d3798fp-1,
        -0x1.180f345069a4ep+0, -0x1.7a7363a4eb067p-3, 0x1.3bf023e9ea140p+0, -0x1.e2027525460aap-2, 0x1.139aae6c8f755p+0, 0x1.ad893faf42785p+1,
        0x1.b9ecf63800219p-5, -0x1.284ef88b97785p+1, 0x1.c7b7efc5f618fp-1, -0x1.1e28ed5f138bdp+0, -0x1.fa73a41197ad0p-5, -0x1.df58b31f7c9d1p-2,
        0x1.44d084e831ad2p+2, -0x1.f38f1d3ed527ep+3, -0x1.2c031ceaf251cp+1, 0x1.1fae93fca1a6bp-1, 0x1.c05d9a0f0a5f0p+2, 0x1.d94ff6b858a18p-2,
        -0x1.035cd0bb6ed67p+0, -0x1.392824e237982p-3, 0x1.f5f5275ee99a6p+0, -0x1.82e2328f9f44dp+1, 0x1.1e0520d130dfap+3, 0x1.1a54fbdad7519p+2,
        0x1.02979a100c11bp-5, -0x1.72fd75e2046c7p+0, 0x1.a2e9fbb1bca61p-1, -0x1.164b44a1f0803p+0, -0x1.c917d6b65a9a8p-3, 0x1.defdda8bd230cp+0,
        0x1.d4b1ab0856e69p+0, -0x1.196abde3fbbd8p+2, -0x1.16998b56e0b76p-1, 0x1.176ac2ec793a8p-2, -0x1.cb62bf67df625p-5, 0x1.592e43e029a0ep-1,
        -0x1.2d10a137f38c5p+0, -0x1.ade2fcb9fa623p-3, -0x1.a4f62def2693fp-1, 0x1.855fdcdf69878p+0, -0x1.00cad8d6c64adp-2, 0x1.d1f6d4de13463p-1,
        0x1.34ae784def772p-3, 0x1.d4a02b841248dp+1, 0x1.586495abce4f8p-1, -0x1.23e2d6238da3cp+0, -0x1.88e79aae6c8f7p-3, 0x1.23440e4cc9dd3p-2,
        -0x1.8984068a5dbc7p-2, -0x1.1aa9c205c96dap-1, -0x1.7eaa5fba7ababp-3, 0x1.cc6137527ca49p-3, 0x1.58659d12caddep+2, 0x1.36420a668b4f5p-1,
        -0x1.4836b8f9b1316p+0, -0x1.394a035950d43p-2, 0x1.9eb56fb8f57f7p+0, -0x1.5cb3b320535cap+0, 0x1.298e1932d6ecep+1, 0x1.ace30446b69dbp+1,
        0x1.ae81a302cee76p-3, -0x1.01d716d2aa5c6p+2, 0x1.a2693b2cfcb85p-1, -0x1.d18f92af9a8cep-1, 0x1.8cc5cba6b205fp-5, -0x1.13a54c5543287p+0,
        0x1.0493c46d82ba6p+3, -0x1.02f266ba493c9p+4, -0x1.d73458cd20afap+1, 0x1.0b26bf8769ec3p-1, 0x1.d3b0e5e679464p+2, 0x1.0ff986693b2d0p-1,
        -0x1.1c393682730c6p+0, -0x1.a341403c3031fp-3, 0x1.90b46bacf7447p+0, -0x1.24d490e66cb10p+2, 0x1.179b93037d630p+3, 0x1.417fb267c6b8bp+2,
        0x1.f9b2c40d0aaa8p-3, -0x1.b78726d04e619p+0, 0x1.9243e3849f369p-1, -0x1.0e0ded288ce70p+0, -0x1.9d61c00e7868cp-3, 0x1.5a1ee675147f1p+0,
        0x1.53f9f87f023eap+1, -0x1.19d206c8711d8p+2, -0x1.7ae1262025397p+0, 0x1.9362845996745p-2, 0x1.4a7f653aed3bep-1, 0x1.5ae3674305385p-1,
        -0x1.3cce2d1f1cfbcp+0, -0x1.180f6a004eda6p-2, -0x1.d2686112698f1p-2, 0x1.5df93e44df2d2p-2, 0x1.a4b3735f732d2p-3, 0x1.94f00ef1348b2p-2,
        0x1.e4c1de5c41497p-3, 0x1.9eae429e0a41ap+1, 0x1.377cc1f27e374p-1, -0x1.5ac5f394b7b29p+0, -0x1.b351ec5bde4d2p-2, -0x1.4bf261b1cbbf8p-2,
        0x1.09fad2999567ep+1, -0x1.e910a137f38c5p+0, 0x1.c049d53627da4p-1, -0x1.56aa13396db4ep-4, 0x1.38cc0bdcad14ap+1, 0x1.73b7d4ee037e4p-1,
        -0x1.270a3d70a3d71p+0, -0x1.05b5a99a989d2p-3, 0x1.16e0c17657753p+0, -0x1.1fd75e2046c76p+2, 0x1.68bc6eb0b7c35p+2, 0x1.3fd04a2fcefaap+0,
        0x1.2a770f2b162e4p-1, 0x1.d6f591e7f4708p-1, 0x1.687102a19aefep-1, -0x1.f4dabba2d8dd8p-1, -0x1.521451f18f4eep-4, -0x1.227b4e54f7a92p-1,
        0x1.5f5ec80c73abdp+3, -0x1.0e53f7ced9168p+4, -0x1.9e8438088509cp+0, 0x1.b355cd91eeaa7p-3, 0x1.0a4ffc9795b36p+1, 0x1.435afaf859429p-1,
        -0x1.10750c1b97354p+0, -0x1.5e676c1fe3cb1p-3, 0x1.de0ce414112f0p-1, -0x1.619a91105e1c1p+2, 0x1.01b2dd377e1b9p+3, 0x1.5511ada76d97bp+1,
        0x1.ed0ebaade657cp-2, 0x1.f4386d2ed783ep-2, 0x1.6b2990f301eacp-1, -0x1.115b35b0bbf51p+0, -0x1.742d2e3674305p-3, 0x1.18811b1d92b80p+0,
        0x1.c68beb5b2d4d4p+1, -0x1.409bb6aa4b988p+2, -0x1.ebbac7e78abe3p-2, 0x1.f110dd9dd5688p-2, 0x1.9ab484d76ab58p-1, 0x1.6d3a19d7419adp-1,
        -0x1.407c4199fe436p+0, -0x1.2cb2d905c0336p-2, -0x1.fa6b967c02dadp-6, -0x1.67b7f0d8d6d78p-8, -0x1.50c8620401168p-1, 0x1.d4c16c467a37dp-2,
        0x1.6c8b5e6d73a0ep-3, 0x1.aaf3a9b068124p+1, 0x1.4765c124f8dddp-1, -0x1.9d98288051c9fp+0, -0x1.47f3c8ba18952p-1, -0x1.dc5c2ed4ffa13p-2,
        0x1.2a958d9b5e95bp+1, -0x1.83b69629a290cp-3, 0x1.5b417ca2120e2p-2, 0x1.1e6215c9c0d3cp-5, 0x1.0f02a3486f04ap+0, 0x1.43194cd81fe72p-1,
        -0x1.f0d2a8aee052cp-1, 0x1.d731c01685fe6p-7, 0x1.4e75401dfd411p-1, -0x1.9ccd898b2e9cdp+2, 0x1.01b035bd512ecp+2, 0x1.196ca46e08f21p+1,
        0x1.12f0cc8655effp-2, 0x1.6fd8cf398e970p+1, 0x1.b9b16715b8cefp-1, -0x1.0dae0c1765775p+0, -0x1.43059641f6449p-3, -0x1.e234f90610bb4p-3,
        0x1.187cce1c58256p+4, -0x1.20714b9cb6849p+4, -0x1.98c0a4a05dd90p+1, 0x1.40bc7b45f17bep-1, 0x1.7e5512810c042p-2, 0x1.c965da4f6c4eep-2,
        -0x1.0d27c39368273p+0, -0x1.5a43f0f09883fp-3, 0x1.6298824264ff6p-1, -0x1.dcd2c7b890d5ap+2, 0x1.efdba0a526959p+2, 0x1.d74a771c970f8p+1,
        0x1.59bce273fdfeap-3, 0x1.cf97826824ac8p-1, 0x1.a555e36163c82p-1, -0x1.0f7457c0b1359p+0, -0x1.66ba718075dc2p-3, 0x1.bc54152b0a6fcp-1,
        0x1.48c3fc43b2dd3p+2, -0x1.40eea63b688bep+2, -0x1.488f648c7192fp+0, 0x1.4f3fe69fdca9cp-1, 0x1.e254add73e3fdp-1, 0x1.590302e9bf4bep-1,
        -0x1.5bb65668c2614p+0, -0x1.90482b11fc81cp-2, -0x1.36e3e4c160322p-4, -0x1.067adf5576bb3p-7, -0x1.ef220436c665bp-3, 0x1.01a0aa2f13130p-1,
        0x1.818929dfcd5a9p-3, 0x1.674dbdf8f4730p+1, 0x1.2d491f2dc2b0fp-1, -0x1.05919ac79702ep+1, -0x1.fc1a4b04e1105p-1, -0x1.cff41ff7ed0c0p-2,
        0x1.c025aee631f8ap+0, -0x1.beb1663ef93a1p-2, 0x1.32ed0628382d7p-2, 0x1.7d8089524eac6p-6, 0x1.4d1db2986e207p-3, 0x1.294f2353c21efp-1,
        -0x1.74c5395a94a11p-1, 0x1.c84efbe695cbbp-3, 0x1.bc5e2cdc011d3p-3, -0x1.d743201040bfep+1, 0x1.13c343b70ef56p+2, 0x1.4f01d9f4d37c1p+0,
        0x1.6177c88e79aaep-2, 0x1.0265ba6efc372p+2, 0x1.d2a00848a3ddcp-1, -0x1.27c1acde19fc3p+0, -0x1.3b560341d3dfep-2, -0x1.4ffd106177136p-3,
        0x1.ea737542a23c0p+2, -0x1.a8e6c4c5974e6p+3, -0x1.6e604e1e71045p+0, 0x1.a37797e711f27p-2, -0x1.d64c363977f0dp-1, 0x1.d4ca6a1bfd8c9p-2,
        -0x1.01a5332acfb76p+0, -0x1.00048fb1b94b1p-3, 0x1.7ed2b1125c231p-1, 0x1.4e6d15ad106eep+1, 0x1.4411fd5885d31p+1, 0x1.90bc27631b585p+0,
        0x1.618bf13a6a5f2p-2, 0x1.d36b1d854c04cp-1, 0x1.8970c8bff7d23p-1, -0x1.119a30984e400p+0, -0x1.622368bad47ccp-3, 0x1.0d99f4326c63dp-1,
        0x1.c4c9b845564b6p+2, -0x1.10a326e115593p+2, -0x1.eeece13f4a98bp-2, 0x1.356bca5375c8ep-1, 0x1.7d3c68661ae71p+0, 0x1.6af5e925c8e76p-1,
        -0x1.6623bff8a8f3bp+0, -0x1.ccd0cf90cc6b8p-2, -0x1.09b14f98c4878p-1, 0x1.3caff6d330942p-3, 0x1.acc843d110287p-2, 0x1.1fe6347cdf4ebp-2,
        0x1.e75b15d04bdd5p-3, 0x1.66887a8d64d7fp+1, 0x1.0a28240b78034p-1, -0x1.7c37de939eaddp+1, -0x1.87aaac1094a2cp+0, 0x1.c051ffa714ac6p-4,
        0x1.79f8cc2f181b8p-1, -0x1.0651a005c4652p+0, 0x1.a8c61a2b24710p-3, 0x1.1e3ac0c62e4d2p-3, -0x1.5948b3cdf845fp-1, 0x1.661649ee609b5p-2,
        -0x1.93ab6b5335314p-2, 0x1.5eb42d99963eap-2, -0x1.40d594f26aec0p+0, -0x1.da8e1a099681bp-1, 0x1.68b549f94855ep+2, 0x1.a5156699920cep-1,
        0x1.f637bd05af6c7p-3, 0x1.775000c9539b9p+2, 0x1.33ec02f2f9874p+0, -0x1.2e616b54e2b06p+0, -0x1.adca6ca03c4b1p-2, 0x1.6dd9a0f0a5effp+0,
        -0x1.02ae54ab6cc49p-7, -0x1.8c8754f3775b8p+3, -0x1.26935eecf5614p-1, 0x1.6bbe4473cd573p-2, -0x1.1fb72c5197a25p+2, 0x1.b6a85afd7c980p-3,
        -0x1.0f6e935b91f71p+0, -0x1.ba9ce9b032625p-4, -0x1.4f82f51266341p-2, 0x1.b628f5c28f5c3p+3, 0x1.811fa333764f1p+0, 0x1.47bdb0d017043p-1,
        0x1.f333409f2c809p-3, 0x1.9b40e5a35d67cp+1, 0x1.d59cfb4de997ep-1, -0x1.099dcb5781c71p+0, -0x1.9d4dab847da8ap-3, 0x1.4008c16fa1789p-1,
        -0x1.4b113a28df8c0p-9, -0x1.a28f4b61fe21ep+1, -0x1.0f5748bc31741p-2, 0x1.51f33d79de127p-1, 0x1.55c2c50c0e2b4p-2, 0x1.4da03b744a54bp-1,
        -0x1.9c487b99d4520p+0, -0x1.4551dd4265d62p-1, -0x1.319c93491d804p-1, 0x1.69fe542e557dep+0, -0x1.969a36778b51ep-1, 0x1.93e68f15b218fp-1,
        0x1.69ee1013737a5p-6, 0x1.4ebbcb1cc9646p+1, 0x1.5fc1df3300de5p-1, -0x1.89634dad31fcdp+1, -0x1.5dabf33871609p+0, -0x1.0f8f183657aaep-2,
        -0x1.af7079e59f2bbp+0, 0x1.e70062258f05cp-2, -0x1.c6ee15f2b08c2p-4, 0x1.0658453b73739p-2, 0x1.38d7f0ed3d85ap+0, 0x1.137a9ba790d32p-5,
        -0x1.1a98244e93e1dp+1, -0x1.0275ab7dc7ac0p+0, -0x1.5460bb2bba98fp+0, 0x1.b250ce4ead0c4p+1, 0x1.b5a5332acfb76p+1, -0x1.83c21187e7c07p-5,
        0x1.32a57214f0521p-1, 0x1.684628027d88cp+1, 0x1.3ec4b4d056c51p+0, -0x1.44986b1b56f38p-6, 0x1.9d5f061fd4b1ap-3, 0x1.7530164840e17p+0,
        -0x1.943c1ce6c093ep+2, -0x1.a8ff151e75361p+2, 0x1.6e1cf27f0dfd2p-1, -0x1.328f4ebcfc753p-2, -0x1.5a08398a65493p+1, 0x1.4995901f9d544p-2,
        -0x1.6f955f78359bcp+0, -0x1.5b300de4c5111p-2, -0x1.8b2a9a077da2cp-2, 0x1.d263736cdf267p+3, -0x1.1f2096787ce96p+0, -0x1.f2e1c9df06b62p-5,
        0x1.105814940bbb2p-1, 0x1.da368f08461fap+0, 0x1.ad080ec23aa29p-1, -0x1.f6674a91f489bp-1, -0x1.d1aa095365d8ap-3, 0x1.05887b64246ccp-1,
        -0x1.e9a50e869a524p-9, -0x1.462478854cdb8p+1, -0x1.cc09ca841d309p-2, 0x1.038b015062182p-1, 0x1.30f01fb82c2bdp-2, 0x1.53ee4770d7d97p-1,
        -0x1.0738476f2a5a4p+1, -0x1.f0d1df5b44ca3p-1, -0x1.7e26e8a215692p-2, 0x1.06a8a82a5614ep+1, -0x1.71fe111276fb1p+0, 0x1.3882faf1a345fp-1,
        -0x1.3b106d847154ep-17, 0x1.196d6dc1a47aap+1, 0x1.b6a5c5f7c675ap-1, -0x1.0d85f8d2e514cp+1, -0x1.c8ec5cb50cbcap-1, -0x1.5fad736b31a74p-1,
        -0x1.aa745bf26f1dcp+0, 0x1.eb1473548b729p-2, 0x1.0bad7d7c2ca15p-1, -0x1.5e00767278179p-5, 0x1.54a60913a4f87p+1, -0x1.d8b42bec1714fp-4,
        -0x1.8b814d72799a2p+2, -0x1.5366f9335d24ap+1, -0x1.87143393ab431p+0, 0x1.589539b888723p+1, 0x1.258f041461b6dp+1, -0x1.9be5f4bbff1f3p-4,
        0x1.e8b87526f389dp-1, 0x1.5e106ab14ec20p+0, 0x1.2b503b81b64e0p+0, 0x1.3da836eb4e981p+0, 0x1.cd7fafe387fa3p-4, 0x1.9ed3f9e7b80aap+0,
        -0x1.b13ab430f4949p+1, -0x1.62e9ff0cbaf96p+2, 0x1.f8a5e27d383a0p-2, -0x1.332dc2b0ea183p-1, -0x1.68364388ebcc7p+0, 0x1.ad725ec22d36ap-2,
        -0x1.8a05ab3aabcd8p+0, -0x1.aa5efe9318762p-3, -0x1.d226153d7ee69p-2, 0x1.520d1b71758e2p+3, -0x1.0c73797460243p+0, -0x1.1cc42ceb1a95bp-2,
        0x1.22eefd793d02cp-1, 0x1.5b658ed011fbbp-1, 0x1.8bc53d8c52894p-1, -0x1.096e696a26e54p+0, -0x1.be5f2a3202b19p-2, 0x1.e839e8591a4d9p-2,
        -0x1.f1524e67a8411p-9, -0x1.fb018611fd588p+0, 0x1.97b7f52459d18p-4, 0x1.370bbbf5e4f41p-2, 0x1.61560646ebf7bp-6, 0x1.5e796b25e8c7dp-1,
        -0x1.1c692f6e8294ap+0, -0x1.7089275b8e9c1p-3, -0x1.9594af4f0d845p+1, 0x1.558bdec5f394bp+2, -0x1.02ca67c2b1ebdp-4, 0x1.8f2b12d3415b1p+0,
        0x1.a3ffd799b8001p-9, 0x1.66b11c6d1e109p+0, 0x1.53df7b253a4c3p-1, -0x1.21e0828c36da8p+0, -0x1.6def1927ef325p-3, 0x1.45e050374ff86p+0,
        0x1.2903968d759efp+0, -0x1.5944ed6fda837p-3, 0x1.68d844d013a93p+0, 0x1.d3f8c3a940335p-8, 0x1.1177f27fe4bcbp+1, 0x1.106e34910144ap-1,
        -0x1.0409e55c0fcb5p+0, -0x1.75c599d2a47d2p-3, 0x1.0fb97bb730835p+1, -0x1.58588d5fcf737p-1, -0x1.94beb90dd3276p-3, 0x1.303b3636f3b21p+1,
        -0x1.30b803bcf8ef4p-6, -0x1.cd9392189bd84p+0, 0x1.35208e1501190p+0, -0x1.3099ae924f228p+0, -0x1.350cf256ca113p-3, 0x1.58806290eed03p+0,
        0x1.2aa12c3512308p-1, -0x1.a4517e21eee83p-5, 0x1.18d74927913e8p+0, 0x1.b839372e3f838p-6, 0x1.acb7dc7abfb9cp+1, -0x1.1917837f50ee0p-5,
        -0x1.00126a65cf67bp+0, -0x1.5b687102a19afp-3, 0x1.6a2a0a958537ep+1, -0x1.62ec2f68a3579p-2, 0x1.d520d130df9bep+0, 0x1.284606748e475p+1,
        -0x1.bdf8b406575d1p-6, -0x1.9d6ca46e08f21p+0, 0x1.304ff43419e30p+0, -0x1.1ed3415b1422dp+0, -0x1.944f780d57d75p-3, 0x1.3cb1ab0856e69p+1,
        0x1.29ad934ba1bf0p-3, -0x1.002424a276b7fp+2, 0x1.2e2a4db163bacp+0, 0x1.6d3a355b00acap-6, 0x1.3ebb55ac03ff7p-2, 0x1.19e233665ed9bp-1,
        -0x1.1cd7be9856a38p+0, -0x1.4287c200c0f02p-3, -0x1.2474c8ffb8b26p+1, 0x1.1052bd3c36113p+2, -0x1.1bdf670344582p-3, 0x1.75a22f6a50d6bp+0,
        0x1.715f22fb2cb19p-5, 0x1.78e48626f60e1p+1, 0x1.77cea366a1f59p-1, -0x1.1d1361dc93ea3p+0, -0x1.1099fbbf289f6p-3, -0x1.d4296b3354c12p+0,
        0x1.f48e68e3ef284p+1, -0x1.ad298bea846dcp-3, 0x1.28ca2db61bb06p+0, 0x1.7d6749654eb95p-4, 0x1.211b5c7cd898bp+2, 0x1.45e76e38c2bf3p-1,
        -0x1.0fc85c24c404ap+0, -0x1.9b0fa086f3a4ap-3, 0x1.7a14057082492p+2, -0x1.33c2df0d41312p+2, -0x1.b237db38a05a8p-3, 0x1.5d20f2becedd5p+1,
        -0x1.59ebb97704994p-5, -0x1.4cc21e1d2178fp+1, 0x1.da66d87c2d781p-1, -0x1.22fa615a8deb1p+0, -0x1.189df1172ef0bp-8, -0x1.b42a4db163bacp+1,
        0x1.087820a30db6ap+2, -0x1.8be4e196886d2p-2, -0x1.043c3031f6f31p-1, 0x1.ee6c3eed7b990p-2, 0x1.3982645e4e69fp+3, 0x1.547bc5733c37cp-2,
        -0x1.07250b524399bp+0, -0x1.de15295cf09bep-3, 0x1.3e37a80cf9e38p+2, -0x1.7feeb2d0a2446p+0, 0x1.8926ead06dec1p-4, 0x1.5f58b827fa1a1p+1,
        -0x1.6c693cda7be20p-2, -0x1.126f7a0b5ed8dp+2, 0x1.00090b417ca21p+0, -0x1.1a53eb399f5e0p+0, -0x1.8021a8c734069p-3, 0x1.0b3bb83cf2cf9p+1,
        0x1.7a1f4b1ee2435p-2, -0x1.4ddde37585be2p-1, -0x1.eb74f21a642f5p-1, 0x1.3195d33b7bd71p-2, 0x1.9e49da3ea5574p-2, 0x1.04b4f53fb29d7p-1,
        -0x1.1e137f38c5437p+0, -0x1.31c2854b2dfbcp-3, -0x1.51d8adab9f55ap+1, 0x1.d60791c4b9021p+1, -0x1.b17f33bcc5ee9p-4, 0x1.191d25aab4741p+0,
        0x1.3c5f11078f408p-3, 0x1.1fc9c90c4dec2p+2, 0x1.5103ae0a69e65p-1, -0x1.1fb6134ce3de6p+0, -0x1.2c79555673aa2p-3, 0x1.86471b4784231p+1,
        -0x1.4dc6f36ef8056p+1, -0x1.00900c521dda0p-2, -0x1.546577d3f70d9p-4, 0x1.556224b8462d1p-2, 0x1.2869270b06c44p+2, 0x1.062b4cb4e478cp-1,
        -0x1.1e466b1e5c0bap+0, -0x1.f83a53b8e4b88p-3, -0x1.555b797866eefp-4, 0x1.382a3486f049bp+1, 0x1.3a889f76526cbp-1, 0x1.df79bfdf7e804p+1,
        -0x1.a2778140dd3fep-3, -0x1.b9da9435ac8a3p+1, 0x1.0e56366d7a56ep+0, -0x1.186bbdbe3c105p+0, 0x1.494416b045ad9p-6, 0x1.b198684131f97p-1,
        0x1.9340392b19df2p-7, -0x1.146ecbfb15b57p+3, -0x1.7ea7829068987p+1, 0x1.bf45033f4fa13p-1, 0x1.111465e892253p+3, 0x1.04ebea9f45ab0p-2,
        -0x1.08f80dc33721dp+0, -0x1.d63977f0d2659p-3, 0x1.5c749f0e4da0ap+1, 0x1.7ac0328a96c75p-3, 0x1.b871de69ad42cp+1, 0x1.17d035371971cp+2,
        -0x1.e624b4eb2eb7ap-2, -0x1.7df6ba0620ab7p+1, 0x1.027e1fc08fa7bp+0, -0x1.1d0e23af31b15p+0, -0x1.8b8cfbfc6540dp-3, 0x1.24eddce7cd035p+1,
        0x1.97661304699c2p-5, -0x1.152779c18cfdbp-3, -0x1.967839cd8127bp+0, 0x1.a1283fba2a32ep-2, -0x1.0c0f1de6561c0p-7, 0x1.22f2918273e32p-1,
        -0x1.2c180d3cff64dp+0, -0x1.aafa06c1bb20dp-3, -0x1.364766c6de764p+0, 0x1.fddb445ed4a1bp+0, -0x1.1f6f8f041461bp-3, 0x1.8978c791fa68ep-1,
        0x1.442e4811e7891p-3, 0x1.b42c2374794eap+1, 0x1.54f5e77849bdcp-1, -0x1.2af72b4528284p+0, -0x1.b19f06c0e4614p-3, 0x1.3252ef911cf35p+0,
        -0x1.704fe36d22425p+0, -0x1.41533028bcb7bp-2, -0x1.73b75cce0c3d0p-5, 0x1.cede1f04a8057p-3, 0x1.2a336deb95e5bp+2, 0x1.27c00614ecf71p-1,
        -0x1.38e8858ff7597p+0, -0x1.284647e2eda08p-2, 0x1.d0e6e57cc6fb0p-1, 0x1.69dc50ce4ead1p+0, 0x1.b5908e581cf78p+0, 0x1.753e3e29307afp+1,
        0x1.5ab598a8addeap-4, -0x1.eefc58ab92c06p+1, 0x1.d275b58ec2a60p-1, -0x1.e92b1e91bb7ecp-1, 0x1.0ec173fe29912p-4, -0x1.545bb6093be8ep-2,
        0x1.59ecedd484513p+1, -0x1.ae96e58a32f45p+3, -0x1.8f45846e8f29dp+1, 0x1.8c4fed7e1d3c5p-1, 0x1.dcf605ab3aabdp+2, 0x1.9258e2f024c0bp-2,
        -0x1.1ea8c9b845565p+0, -0x1.082fa1ae3b115p-2, 0x1.6a523704790b8p+1, -0x1.555ae1cde5d18p+0, 0x1.b4d976ff3ade2p+2, 0x1.0ec215b9a5a8ap+2,
        -0x1.0fc7d94805525p-2, -0x1.55b0c4588a04dp+1, 0x1.d342b4b07654fp-1, -0x1.159220ff54089p+0, -0x1.ab545c78a6dadp-3, 0x1.1fd2a62aa1944p+1,
        0x1.661610e37d128p-1, -0x1.32253111f0c35p+1, -0x1.bd23c42a66dbdp+0, 0x1.784c8513d0976p-2, -0x1.10a071faef1f0p-1, 0x1.3c95a51852dd2p-1,
        -0x1.39f06f6944674p+0, -0x1.1351cacdef0bcp-2, -0x1.2b6d00b45ae60p-3, 0x1.e662f09020741p-2, -0x1.651dff197b264p-4, 0x1.fb91057661863p-2,
        0x1.66e5a50ae6e3dp-3, 0x1.778a65492ff4cp+1, 0x1.4b462de1ba9aap-1, -0x1.5c17b95a29414p+0, -0x1.9823274c7523ap-2, -0x1.418affa2e2ee7p-3,
        0x1.4724c8366516ep+0, -0x1.5077681669cedp+0, 0x1.ba7517da1158fp-2, 0x1.5d802b5e7d8edp-4, 0x1.631f601797cc4p+1, 0x1.438293c396c32p-1,
        -0x1.16950fc71d606p+0, -0x1.59dbf9907a362p-3, 0x1.662b4959e6256p+0, -0x1.a0a2339c0ebeep+1, 0x1.2ef2990f301ebp+2, 0x1.0a22ab25b317fp+1,
        0x1.86c1a048e043ap-3, -0x1.e8735130743c1p-1, 0x1.be32492867fe1p-1, -0x1.08d6909aed56bp+0, -0x1.584d8975b50dfp-7, -0x1.9c62512deffd5p-1,
        0x1.753b7952d234fp+3, -0x1.2cb83cf2cf95dp+4, -0x1.82be27179bfdfp+1, 0x1.8d11a03b744a5p-1, 0x1.210f8c64fdb0ap+2, 0x1.a31769a91105ep-2,
        -0x1.137e90ff97247p+0, -0x1.054d68689f25dp-2, 0x1.661dfb9389b52p+1, -0x1.5c075f6fd21ffp+2, 0x1.24ff4128bf3bfp+3, 0x1.fe85ec3dab5c4p+1,
        -0x1.dbfd8c88391f0p-3, -0x1.0ff85510d38cep+1, 0x1.c5ccbb2f15974p-1, -0x1.1a7a85015c209p+0, -0x1.a57cef3ee79c6p-3, 0x1.0efe1da7b0b39p+1,
        0x1.336640a6b93cdp+1, -0x1.40fbd273d5babp+2, -0x1.d458cd20afa2fp+0, 0x1.9e595f16e6cc5p-2, -0x1.a9bcacc418c92p-3, 0x1.4a30ec3116228p-1,
        -0x1.4375c8d9f9054p+0, -0x1.40eb09ceb5db2p-2, 0x1.45132f87ad081p-2, -0x1.46f9a866d5bbdp-8, -0x1.28a8198f1d3edp+1, 0x1.95e3391fdc3e6p-2,
        0x1.5780d57d7576ap-3, 0x1.482dcf4623d0cp+1, 0x1.4465e53726ddcp-1, -0x1.93f3061c79b35p+0, -0x1.2dc49e2a22128p-1, -0x1.325530b3fcf23p-2,
        0x1.c8a265f0f5a10p+0, 0x1.d8cf52b90a783p+1, 0x1.2417804f45b87p-1, 0x1.153858e1ee721p-4, 0x1.1b8b04ab606b8p+1, 0x1.3d3e55a624c25p-1,
        -0x1.d698aa8650e78p-1, -0x1.73083ab70b199p-5, 0x1.93c77143393abp+0, -0x1.9d21d96e9bbf1p+2, -0x1.0148ba83f4ecap+2, 0x1.4f5653c9abb02p+0,
        0x1.193f799293152p-3, -0x1.6f8a23dad09b9p-1, 0x1.d94785d08ef93p-1, -0x1.24fe79ee02a78p+0, -0x1.7c7cd08b1d550p-4, -0x1.9b3c2dadb8349p+0,
        0x1.49e3886594af5p+4, -0x1.507d1782d3847p+3, -0x1.09e0828c36da8p+1, 0x1.aa67e4eba7836p-1, 0x1.2eb4f61672325p+2, 0x1.51c3db8c8330ap-2,
        -0x1.04d24e160d888p+0, -0x1.bfddf944fadbdp-3, 0x1.a92fa93af74cdp+1, -0x1.f8c4cdfaca362p+2, 0x1.affa8f7db6e50p+1, 0x1.80ab713272431p+1,
        -0x1.018a2f994abf4p-2, -0x1.540bcbe61cfffp+1, 0x1.dcfae5e4cbc71p-1, -0x1.200f12c27a637p+0, -0x1.f022721acf8f2p-3, 0x1.d9d5a187a4a49p+0,
        0x1.8da38327674d1p+2, -0x1.412580c308febp+2, -0x1.a4fb224aada34p+0, 0x1.8654c8af30da9p-2, -0x1.6afad01556a96p-3, 0x1.426cc1ca3a4b5p-1,
        -0x1.5d99fe43675dep+0, -0x1.9b59791819d24p-2, 0x1.8dd2ff15f534dp-3, -0x1.cf98cd1e89e17p-8, -0x1.2b3d07c84b5ddp-3, 0x1.f58e93ac19ceep-2,
        0x1.4c76153012ed4p-3, 0x1.2a432441fea81p+1, 0x1.32578caecf8bcp-1, -0x1.f5098d477bbf9p+0, -0x1.ed9c56e33ba42p-1, -0x1.c625f70a8df88p-3,
        0x1.510fa58f7121bp+0, -0x1.86922d948dc12p-3, 0x1.73a6d643182dap-7, 0x1.8d7ece672bb33p-4, 0x1.39a2d3d4feca7p-5, 0x1.1b912a5f4f1afp-1,
        -0x1.9107d5b75719cp-1, 0x1.8f572078458c0p-3, 0x1.3f18b5d96b40cp-1, -0x1.794f722e1ac58p+1, 0x1.d9e77d523b363p+1, 0x1.1b2aa5c5f7c67p+1,
        0x1.75e51efe1cfbep-4, 0x1.90d51f81a5871p+1, 0x1.fc1b0da27ff23p-1, -0x1.1f1eafee6fb4cp+0, -0x1.14fb25a5abf69p-2, -0x1.0848103a09e71p-1,
        0x1.03b193f6c269ap+3, -0x1.cdeb463497b74p+3, -0x1.a576683c297c0p+1, 0x1.a57d3fc6bf6c9p-1, -0x1.fb657c05b4f5cp-7, 0x1.479a430cc50a6p-2,
        -0x1.0f2830a0b1bbdp+0, -0x1.4a88fd6a238a5p-3, 0x1.301c6088d6d3bp+1, -0x1.85d85ed146af1p-4, 0x1.20f1348b22079p+2, 0x1.e0bed740c4157p+1,
        -0x1.5b89359e477e4p-3, -0x1.04027a2dc387bp-2, 0x1.cc6b30d08263fp-1, -0x1.1bdf5cf2495e1p+0, -0x1.ec838129604bap-3, 0x1.d486594af4f0ep+0,
        0x1.678bdec5f394bp+1, -0x1.3babd1aa821f3p+2, -0x1.0579a6b50b0f2p+1, 0x1.aae0fddc39516p-2, -0x1.038ac18f81e8ap-2, 0x1.4e801dc79123bp-1,
        -0x1.67c829cfdd228p+0, -0x1.d0e72898a57ddp-2, -0x1.e817408e6588fp-2, 0x1.7f3923373cad3p-3, 0x1.1b6544fe36d22p-1, -0x1.6df76f37c63ffp-5,
        0x1.2377c6e0fa814p-2, 0x1.38c20d5629d84p+1, 0x1.01d4017474462p-1, -0x1.6c06a6e32e382p+1, -0x1.8ff737da61e0cp+0, 0x1.b4a12a879306ep-1,
        0x1.32bf9ee6e0745p-1, -0x1.ff2f703013c40p-1, 0x1.8515ba7c68307p-1, -0x1.4bce5f9ef6fbap-6, -0x1.83da5119ce076p+0, 0x1.c24bf67897c15p-2,
        -0x1.0804676dcd62fp-1, 0x1.8412ad81adea9p-2, -0x1.31c4a83b1d0c8p+0, -0x1.84b011ab232eep-1, 0x1.20fe79ee02a78p+2, 0x1.eb1762f3145f3p-2,
        0x1.43e905e8774d4p-2, 0x1.7f8f7985271bdp+2, 0x1.18a8e2e2b8c76p+0, -0x1.1202a77a2cecdp+0, -0x1.9d6a95a00fd56p-2, 0x1.1be2f7b17ce53p+0,
        0x1.44e79aae6c8f7p+0, -0x1.5fb923a29c77ap+3, -0x1.0cc2e770bd018p+0, 0x1.db9eadd590c0bp-2, -0x1.18c5d206c8712p+2, 0x1.14e3f2833fbb0p-2,
        -0x1.22deb95e5aff3p+0, -0x1.2db52a18d83e2p-3, 0x1.3c5b5b70691eap+0, 0x1.6e6c5d206c871p+2, 0x1.b647fdc5931cap+0, 0x1.a17a99fa11a97p+0,
        0x1.2b8e3e1bc481ap-5, 0x1.0a991ff7164c7p+1, 0x1.ceaf2877178e9p-1, -0x1.15461b6d43d04p+0, -0x1.f9a1fd1569f49p-3, 0x1.e519695d91ab9p+0,
        0x1.a4bc9cd3e0bd4p+2, -0x1.3cbe0589acbc9p+2, -0x1.21ccea28fe261p+0, 0x1.55aa8c30248b0p-2, -0x1.76d78df0eeeb0p-1, 0x1.5241db6ca2c09p-1,
        -0x1.9c230fcf80dc3p+0, -0x1.4f61240746456p-1, -0x1.27986693b2cfdp-1, 0x1.6d188f42fe825p+0, -0x1.0008fdd58354bp-1, 0x1.a6cd8050f337ap-1,
        0x1.2d537548009fcp-6, 0x1.0da6e75ff609ep+1, 0x1.6435986841320p-1, -0x1.860d5e8d54110p+1, -0x1.6bed740c4156ep+0, -0x1.99f85d744f5d3p-2,
        -0x1.4e6c3181824bap-1, 0x1.20f6b0cbe5464p-1, -0x1.13d75ac548741p-2, 0x1.d62116d0fcdd3p-3, 0x1.1b5610adcd2d4p-1, 0x1.c2dbc7bc6cad5p-6,
        -0x1.1495e17e34b94p+1, -0x1.d7ae21e6da951p-1, -0x1.b00c0f01fb82cp-1, 0x1.774d26fa3fccap+0, 0x1.1feb6bf444e0ep+0, -0x1.18804c6b9376fp-4,
        0x1.3eb6eae338492p-1, 0x1.919ee88df3733p+1, 0x1.3961b2a27f1b7p+0, 0x1.d97008d18accap-7, 0x1.227e5f816fd73p-3, 0x1.69399a55813bdp-1,
        -0x1.c99524bfd2e94p+0, -0x1.a028f5c28f5c3p+0, 0x1.87160cb1bf2a5p-1, -0x1.52f01754b05b8p-2, -0x1.b516b11c6d1e1p+1, 0x1.6ea9aa88d5263p-2,
        -0x1.7b02d59d55e6cp+0, -0x1.41b427ba592ccp-2, 0x1.3182dbe7f2c30p+0, 0x1.89c70867ad8e4p+2, -0x1.a84d8fd5cb791p+1, 0x1.13873e4d42a8fp-3,
        0x1.126dbd72bcb60p-1, 0x1.68da5daf07bfep+0, 0x1.9d4dd06d6b3d6p-1, -0x1.041ce6c093d96p+0, -0x1.e089a02752546p-3, 0x1.75246bf01322fp+0,
        -0x1.69f327993ae8dp-9, -0x1.460285ec3dab6p+1, -0x1.3632858e49da4p-1, 0x1.40f1f57b41bfcp-2, -0x1.c92bd06862bffp-3, 0x1.5a1dd6aa9c206p-1,
        -0x1.027b890d5a5b9p+1, -0x1.e9021b6332d54p-1, -0x1.e68ec52a411c3p-4, 0x1.fed0b30b5aa71p+0, -0x1.9aaeafab53d64p+0, 0x1.ff91819d2391dp-2,
        -0x1.43b4469ccc8c5p-17, 0x1.ede8c47a17f41p+0, 0x1.bb5a92f38d2afp-1, -0x1.092096787ce96p+1, -0x1.e5a7886fa5aa5p-1, -0x1.86e052bb8eb6ep-2,
        -0x1.a832441fea811p+0, 0x1.e5d15196cb890p-1, 0x1.29c96030c23fbp-1, -0x1.3becf5e219e60p-5, 0x1.ad816aceaaf36p+0, -0x1.0293228713852p-3,
        -0x1.98dc486ad2dcbp+2, -0x1.5e8effe2a3ceap+1, -0x1.f9786cf9279ebp-1, 0x1.399b8023a6ce3p+1, 0x1.1374aba387592p+0, 0x1.79b8e9152ce2ep-6,
        0x1.b841cfae289cdp-1, 0x1.da845996744b3p+0, 0x1.2e159817b95a3p+0, 0x1.be2b7baecd078p+0, 0x1.2e172763f217ep-2, 0x1.0414727dcbddcp+0,
        -0x1.416ece13f4a99p+1, -0x1.ea288051c9f73p+1, -0x1.cd7ed923f3245p-4, -0x1.d36a619da9c99p-2, -0x1.0c6eb0b7c3505p+1, 0x1.9ae528e424d82p-2,
        -0x1.d85d851654d62p+0, -0x1.4c108decbd2d2p-2, 0x1.69857448a738cp-1, 0x1.efdd11be6e654p+2, -0x1.b8b6523704791p+0, 0x1.3622dbcd1ad06p-1,
        0x1.b4dc30171f007p-2, 0x1.42f0464e98ea4p-2, 0x1.977601e4dc8e1p-1, -0x1.eb8487b99d452p-1, -0x1.7e28cbd1244a6p-2, 0x1.6191ab8e8ea3ap+0,
        -0x1.050809863301dp-8, -0x1.f1029ae4f3344p+0, -0x1.304e831ad2136p-1, 0x1.d0bbccca488e1p-3, -0x1.732fc412e9e79p-1, 0x1.5798f3816c7c3p-1,
    },
    {
        -0x1.1c4d338f79852p+0, -0x1.57304da5a5409p-3, -0x1.e1243cf62a943p-3, 0x1.37866e43aa79cp+1, -0x1.13057b6a03a9ep-3, 0x1.c1697f1f9ad00p+0,
        -0x1.f885c68672096p-20, 0x1.825c0b9991362p+0, 0x1.717c0b1359792p-1, -0x1.2663c74fb54a0p+0, -0x1.ef40d837641a6p-3, 0x1.2bc443914f484p+1,
        0x1.306fd4a431a31p-3, -0x1.bbbd2a9859fe8p-2, 0x1.ce45803cd141ap-1, 0x1.35ae4d2fde94fp-7, -0x1.4100a393ee5efp-2, 0x1.2f45033f4fa13p-1,
        -0x1.f0c3b0c4588a0p-1, -0x1.b91c7124db56bp-5, 0x1.8350a02b84125p+1, -0x1.4a412995fb7f6p-1, 0x1.f215047403072p-1, 0x1.c438433d6c722p+1,
        -0x1.8e173a2e4f1ddp-6, 0x1.57f7164c729f6p+0, 0x1.115bccaf709b7p+0, -0x1.475daad601ffbp+0, -0x1.a8596ad560f00p-3, -0x1.f778cff576394p-3,
        0x1.7fe945a9577ccp-2, -0x1.3293532e7b3d9p+3, 0x1.39f5dfeb8d823p-2, 0x1.4c4e5cda4b907p-5, 0x1.15f71eafee6fbp+2, 0x1.7e189f33368e3p-3,
        -0x1.e6feadf068b34p-1, -0x1.56dd4efb0fd63p-3, 0x1.0c88ace24bba1p+2, -0x1.ede3b8a19c9d6p-4, 0x1.147f3cf70153cp+1, 0x1.863f811f4f50ap+1,
        -0x1.8b6beee67d221p-5, -0x1.e3b96af038e2ap+1, 0x1.065b8561d4307p+0, -0x1.1877bbf93ff26p+0, -0x1.7c14c660a2014p-3, 0x1.f93d640e9d51bp+0,
        0x1.43579b476ea98p-4, 0x1.ea6725a906f4ep-1, 0x1.b6900093a3b65p-1, 0x1.7e1274ccb09d4p-5, 0x1.79a43add4ba01p-1, 0x1.1d8d5ef8b3db6p-1,
        -0x1.196f21f6cacd2p+0, -0x1.1225d221a063cp-3, -0x1.af1267e190a93p-1, 0x1.5aec9e236c15dp+1, -0x1.caf73f671e1c5p-3, 0x1.a53d102bc72e2p+0,
        0x1.382e87d2c7b89p-4, 0x1.c63e29307af21p+1, 0x1.74222848f465ap-1, -0x1.240485a0be511p+0, -0x1.610d7be9856a3p-3, 0x1.69c714fce746dp+0,
        0x1.5f2283b886c4bp-2, -0x1.c5c663264005bp-2, 0x1.f3943830c8f5ap-1, 0x1.ff4e5f08a4137p-4, 0x1.c7b4d48882f0ep+0, 0x1.53d3d0cd0c8dbp-1,
        -0x1.f8e8a3c2e8478p-1, -0x1.490762f5c3911p-4, 0x1.32c679cc74b84p+1, 0x1.74ce87b7efc5fp-1, 0x1.2d912556d19dfp-3, 0x1.a88262456f75ep+1,
        -0x1.a53fa5317d509p-4, 0x1.dd5f3d7d3910cp+1, 0x1.cfd22d5edddbfp-1, -0x1.3bbfe7e1fc090p+0, -0x1.955fd0cb09284p-4, -0x1.adf82b1f687b1p+0,
        0x1.8aeb4e981387ap+0, -0x1.3f4988094e5d6p+3, -0x1.50d9e4e344079p-1, 0x1.46fab53d640eap-1, 0x1.8a189bd8383aep+2, 0x1.9828ffd38a563p-2,
        -0x1.e33af59f53edcp-1, -0x1.4dab0bb1e4ea0p-3, 0x1.0da919695d91bp+2, -0x1.5e2cf6d90fd13p-2, 0x1.0e1871e6cd291p+1, 0x1.c6adeebb341e1p+1,
        -0x1.207901739d869p-2, -0x1.a96f976790321p+1, 0x1.c1cbc2e1917ffp-1, -0x1.1eec5b078d930p+0, -0x1.b27a7e4b5f79ep-3, 0x1.53a7008a697afp+0,
        0x1.daa136460d2a9p-3, 0x1.213147a0a8819p-1, 0x1.a97b2a42c9a93p-2, 0x1.3821bce929faap-2, 0x1.4653f8a598ab6p-2, 0x1.41d377e1b8ed2p-1,
        -0x1.1e003ab862b28p+0, -0x1.35573cfdb7506p-3, -0x1.678a52d4b92a6p-2, 0x1.b4fa69be09bb7p+0, -0x1.8737110e453d2p-2, 0x1.3a64d3bf2f556p+0,
        0x1.5030c23fab10cp-3, 0x1.d4ef0281ba7fcp+1, 0x1.5e85411d00c1cp-1, -0x1.2185f06f69446p+0, -0x1.4c4b82b551860p-3, 0x1.3273929ed3954p+0,
        -0x1.57b02d59d55e7p+0, 0x1.0eb44b20bab5ap-4, -0x1.908d236991941p-3, 0x1.67f71d026f461p-2, 0x1.9e6338b47c73fp+1, 0x1.257f3dcdc0e89p-1,
        -0x1.1a996312f4cf5p+0, -0x1.72c8dfd8424bdp-3, 0x1.4115ad106ee31p+0, 0x1.af0c5eb313be2p+1, -0x1.bf2074ea8da7fp+0, 0x1.1dc18f81e8a2fp+2,
        -0x1.21f8cf8a166edp-2, -0x1.f07c0bea190dfp-3, 0x1.fe041f4971632p-1, -0x1.1b99f5dfeb8d8p+0, -0x1.8a7b38db68c6fp-6, -0x1.80f3b71c615f9p-1,
        0x1.c769c23b7952dp+2, -0x1.008a3d70a3d71p+4, -0x1.04f1a1986b9c3p+2, 0x1.35fdcdf698783p+0, 0x1.9202539756c94p+2, 0x1.ff5a2aeec1136p-3,
        -0x1.031c75818c5cap+0, -0x1.8781ef58e8cf6p-3, 0x1.2dc158fb43d8ap+1, -0x1.3244a6223e187p+1, 0x1.c5283d35eb745p+2, 0x1.802d59d55e6bcp+2,
        -0x1.0626ef58120fdp-1, -0x1.051ac14c660a2p+1, 0x1.0210f0e90bc7bp+0, -0x1.1571b0468448dp+0, -0x1.8304f53246a43p-3, 0x1.ab78dd616f86ap+0,
        0x1.34840e1719f80p+0, -0x1.7c8e9b38d60a6p+1, -0x1.6b97fe8ee6b83p+0, 0x1.2af042f39a96fp-1, 0x1.1223d41a9ee7bp-3, 0x1.2e30b3263299bp-1,
        -0x1.2d27e5215768ap+0, -0x1.a300d0e057c41p-3, -0x1.09015c209246cp+0, 0x1.857c1bda5119dp+0, -0x1.8d3d9866e9991p-4, 0x1.8320fe7d49010p-1,
        0x1.def10c47361f7p-3, 0x1.a1db22d0e5604p+1, 0x1.4dd671913cd3cp-1, -0x1.2204295a6c5d2p+0, -0x1.8987fbe2640dcp-3, 0x1.eea4db163babap-1,
        -0x1.f9e4c86c14fc1p-3, -0x1.2a47e2eda081fp-1, 0x1.02477e43d2bdap-1, 0x1.2274411a7c831p-3, 0x1.1aa28fe260b2dp+2, 0x1.50ecd8dbcec85p-1,
        -0x1.4bcab81f969e4p+0, -0x1.246cf5cca0572p-2, 0x1.24b135979181ap+0, -0x1.a403bc4d22c88p+0, 0x1.ebfceb78897eap+0, 0x1.a005a2d72ffd2p+0,
        0x1.0cbe00812f3f9p-1, -0x1.e0f398e970718p+1, 0x1.75717a969f135p-1, -0x1.ce24edf612407p-1, 0x1.b57e1127f089fp-6, -0x1.b9fcd90412b43p-1,
        0x1.c4ea140570825p+2, -0x1.c26872b020c4ap+3, -0x1.4076e1deacc92p+0, 0x1.71f85d744f5d3p-3, 0x1.a4dcd2d44dca9p+2, 0x1.45ff7ed0c0775p-1,
        -0x1.1a8709741d085p+0, -0x1.7487188d957f6p-3, 0x1.7d731098d477cp+0, -0x1.a354866a11ec9p+1, 0x1.bbe9ee45c358bp+2, 0x1.58372606fac60p+1,
        0x1.241b57745b1bbp-1, -0x1.5aa9c560c7c0fp+0, 0x1.6b46994185059p-1, -0x1.0ca38327674d1p+0, -0x1.7bddac18215efp-3, 0x1.62b0b7c3504c5p+0,
        0x1.b708bb906466bp+0, -0x1.9a441fea8112cp+1, -0x1.dbb7b6bb12902p-4, 0x1.619eb6390c910p-2, 0x1.be010766fc8e6p-2, 0x1.6c49ce802b339p-1,
        -0x1.39acabc515486p+0, -0x1.07adf9a2eeacfp-2, -0x1.e821ebe312897p-2, 0x1.fb04da5a54097p-2, 0x1.ad80dc895858ep-5, 0x1.e17dbbed81784p-2,
        0x1.f1635cc6aa73ep-3, 0x1.8c2b6ae7d566dp+1, 0x1.48eb8cab748d7p-1, -0x1.51a08bfc2224fp+0, -0x1.7c38377ef24e6p-2, -0x1.fec508b32ce89p-2,
        0x1.035bbbe878facp+1, -0x1.7519dece57109p+0, 0x1.8fd96cee3fe42p-1, 0x1.7408b2ce6b54ep-10, 0x1.636fa82e87d2cp+1, 0x1.6964917a10675p-1,
        -0x1.2b0489d27c393p+0, -0x1.4210cc001e32fp-3, 0x1.c96df3f961805p+0, -0x1.26042d8c2a455p+2, 0x1.31f559b3d07c8p+2, 0x1.a3b0c4588a04dp+0,
        0x1.10978efd5e651p-1, -0x1.002f1ed17c5efp+0, 0x1.770b53f118dc7p-1, -0x1.f8fc49921a495p-1, -0x1.327d42f6caa22p-4, -0x1.551b1d92b7fe1p+0,
        0x1.a95cfaacd9e84p+3, -0x1.207ba8826aa8fp+4, -0x1.55c0767d34df0p+1, 0x1.6fc45cbbc2b95p-2, 0x1.ed2e2fbe33acdp+1, 0x1.2493c544424f3p-1,
        -0x1.0c8ce703afb7fp+0, -0x1.1f98b71b8aa00p-3, 0x1.57c7e6b3fe9fbp+0, -0x1.689270b06c43fp+2, 0x1.0cad0a2446306p+3, 0x1.e7a9c99285a92p+1,
        0x1.b9acc342098fdp-2, -0x1.132547b82575ep-1, 0x1.89e59875ad2b4p-1, -0x1.11ac258d5842bp+0, -0x1.ac69f8c21e1d2p-3, 0x1.169984a0e410bp+0,
        0x1.901094a2b9d3dp+1, -0x1.2a887a8d64d7fp+2, -0x1.3105186db50f4p+0, 0x1.0a0069b24b414p-1, 0x1.95ace174fa7dep-2, 0x1.5d0ceefbcbbdep-1,
        -0x1.4494c447c30d3p+0, -0x1.33a208d3e4184p-2, -0x1.07a8fb366ca39p-1, 0x1.b89fb2b84e908p-2, 0x1.3405dbe21385fp-3, 0x1.7af222c7ab24ep-2,
        0x1.e2245a525bed6p-3, 0x1.71a30984e3fffp+1, 0x1.427a3b2f80f71p-1, -0x1.8d4af4f0d844dp+0, -0x1.2efe0ce0b912ep-1, -0x1.2ee180b8f803bp-1,
        0x1.020ce91c8eac0p+1, -0x1.4095d0b73d189p+0, 0x1.baef3d3a1d324p-1, 0x1.fa07a111bb9cdp-8, 0x1.26199780baa58p+0, 0x1.5166f785ddfafp-1,
        -0x1.f4e10cf5b1c86p-1, 0x1.2b35887809262p-5, 0x1.54d056c508b33p+0, -0x1.3376f2a5a469dp+2, 0x1.485f0b28522eap+2, 0x1.0d7646ae3a3a9p+0,
        0x1.c6a4b62d4e16ep-2, 0x1.0cd1f1cfbb949p+1, 0x1.a961b5fd7d6ecp-1, -0x1.13dd76683c298p+0, -0x1.9cb94be6885fbp-3, -0x1.09ae70c1333b9p+0,
        0x1.a241205bc01a3p+3, -0x1.126f0ae536502p+4, -0x1.9b74ddf86e3b4p+0, 0x1.c9f8cf8a166edp-2, 0x1.5c4809840d406p-1, 0x1.f087e53c2f5b3p-2,
        -0x1.06a5e785b5b70p+0, -0x1.df62d1866ff13p-4, 0x1.23b9496249a13p+0, -0x1.aff583a53b8e5p+1, 0x1.951f4b1ee2435p+2, 0x1.197be121ee675p+1,
        0x1.924a998145e5cp-2, 0x1.af8c3603c80bap-1, 0x1.97993d5347a5bp-1, -0x1.0ff84449dbec2p+0, -0x1.8166b7c4fdcb7p-3, 0x1.c5cb1e76e38c3p-1,
        0x1.11143393ab431p+2, -0x1.40bf8fcd67fd4p+2, -0x1.a27dcbddb9842p-2, 0x1.2d863a41446dfp-1, 0x1.1181dce472050p-1, 0x1.5f8afdf563c4dp-1,
        -0x1.5a3800218def4p+0, -0x1.88e76bb48400bp-2, -0x1.30b84988094e6p-1, 0x1.9f0ebfb663d4cp-2, 0x1.f982377d44cf4p-3, 0x1.06ba930e651d9p-2,
        0x1.db6a619da9c99p-3, 0x1.41958969a0ad9p+1, 0x1.37cd96f727ea3p-1, -0x1.f9f7d73c92578p+0, -0x1.d49f475884259p-1, -0x1.c45e76addc46cp-2,
        0x1.ca49d388a8b09p+0, -0x1.15e7b80a9de8bp+0, 0x1.d32c11d6c2191p-2, 0x1.5d866dedc43e3p-6, 0x1.fef614c4b322dp-2, 0x1.405d0fa58f712p-1,
        -0x1.7081eb272ae73p-1, 0x1.bb6f5caf2d7f9p-3, 0x1.3f23fee2c98e5p-1, -0x1.faf7c243dcceap+1, 0x1.2c6bdb1a6d699p+2, 0x1.0809bb6aa4b99p+1,
        0x1.3fadcaa9061e2p-2, 0x1.78a9c560c7c0fp+1, 0x1.c4eab946de0aep-1, -0x1.30a2ca9ac3654p+0, -0x1.42b99e1bdf599p-2, -0x1.010719cfb4deap-1,
        0x1.44d7f0ed3d85ap+3, -0x1.dac764adff823p+3, -0x1.bd057d1782d38p+1, 0x1.35c0c3aa0e5bep-1, -0x1.8d8c528939d00p-3, 0x1.b6603d577963ap-2,
        -0x1.f4ce8b12ee195p-1, -0x1.6701ef6e625e4p-4, 0x1.a87eae5bc87dbp-1, 0x1.bd3804534bd77p-4, 0x1.1decaab8a5ce6p+2, 0x1.f3ebc83a96d4cp+1,
        0x1.94a9cdc443915p-3, 0x1.6492684cf073ap-1, 0x1.aaa879306d861p-1, -0x1.14cc46950fc72p+0, -0x1.a43d394672ab2p-3, 0x1.36178557c3357p-1,
        0x1.4e087ca643cc0p+2, -0x1.1a4766c6de764p+2, -0x1.f6950fc71d606p+0, 0x1.74a0f17caf7e0p-1, 0x1.b3b157fc4057ep-1, 0x1.567d59c7f2728p-1,
        -0x1.7176577531db4p+0, -0x1.e3eae2618987dp-2, -0x1.e54587c98d7d3p-1, 0x1.1183f26867c86p-2, 0x1.3b933c88468b0p-1, -0x1.96050a2afc2d1p-2,
        0x1.a0e255cb0daffp-2, 0x1.3b6b7ed41b75ap+1, 0x1.ffc6da4484945p-2, -0x1.82be27179bfdfp+1, -0x1.8ef72b4528284p+0, 0x1.1c9f9b3b5a492p-3,
        0x1.1f3d6c7219221p+0, -0x1.03cafb3b75211p+0, 0x1.4404102ff8ec1p+0, -0x1.51d6c21914a40p-3, -0x1.5359832914cc4p-1, 0x1.1953ac4f7ec35p-1,
        -0x1.465816418ae4dp-3, 0x1.03e82517e77d5p-1, -0x1.74eff7744043cp-1, -0x1.43dc054ef459ep+0, 0x1.f3bb4916ca46ep+1, -0x1.4fbd3a07b8b11p-4,
        0x1.5130885e07f31p-1, 0x1.3fe6d58c8eef2p+2, 0x1.ddbaeb22f9295p-1, -0x1.60dd1e53a81dcp+0, -0x1.034ddc2be5612p-1, 0x1.723cbecd2fc92p-1,
        0x1.6295208e15012p+0, -0x1.3000f776c4828p+3, -0x1.ec35f65c124f9p-2, 0x1.b54e60b6233d2p-4, -0x1.a60af1cb89d6bp+1, 0x1.c6db2f661f18dp-2,
        -0x1.e321d897dc2a3p-1, -0x1.fb10c26ffc923p-5, 0x1.d4c7a2c160880p-4, 0x1.2467fd3f5b5fap+3, 0x1.2df6c77219f8dp-2, 0x1.3982fd75e2047p+0,
        0x1.7855ccbb2f159p-2, 0x1.0fe22e5de15cap+1, 0x1.9a57e747a2560p-1, -0x1.1433c60029f17p+0, -0x1.a4383e34eef51p-3, 0x1.e6d4bc8556ec7p-2,
        0x1.7dd696357238fp-8, -0x1.3fd32c625e99fp+1, -0x1.a72c07c5c71f1p-1, 0x1.876837f7be122p-1, 0x1.3697a171d52f7p-1, 0x1.5cc5c2ed4ffa1p-1,
        -0x1.9f2873bc903eap+0, -0x1.4900c1c6df4d0p-1, -0x1.7628f7700e85dp-1, 0x1.1c096feb4a665p+0, -0x1.a49660fff5184p-2, 0x1.8ed878d279b4fp-1,
        0x1.3e0bf47fef239p-4, 0x1.2af5d35653c9bp+1, 0x1.3f05d95dd4c77p-1, -0x1.003aeee957471p+2, -0x1.bca32f4491299p+0, -0x1.3665bea0ba1f5p-1,
        -0x1.795b863893c54p-1, 0x1.668acfd23acadp-1, -0x1.a7f822bbecaacp-2, 0x1.920803da8013bp-2, 0x1.a9ccb47918f09p-1, 0x1.368bf063aaca4p-3,
        -0x1.8a1257f1589d5p-1, -0x1.8c862dac0ab56p-2, -0x1.28d0cc35ce182p+0, 0x1.a9270b06c43f6p+0, 0x1.041355475a31ap+1, -0x1.8a1f18c9fb613p-1,
        0x1.18a9874d66bb2p-1, 0x1.64e557de0d66fp+1, 0x1.1cec0f88333fdp+0, -0x1.b38990371a488p-1, -0x1.bce3f12ba6ccep-5, 0x1.16b649d388a8bp+0,
        -0x1.41bb6aa4b9885p+1, -0x1.093f1c75818c6p+2, 0x1.6165a14488c61p+1, -0x1.345ab04fbe843p-2, -0x1.31185cee17a03p+1, 0x1.cc65c70435efap-2,
        -0x1.266a65cf67b1cp+0, -0x1.3424c404a72ebp-2, -0x1.77e26f765a7a5p-4, 0x1.1fdfd694ccab4p+3, -0x1.c0fd199bb2789p+0, -0x1.36d6909aed56bp+1,
        0x1.2724597b9c589p-1, 0x1.37ef177a7008ap+0, 0x1.82ac96cc5fbf8p-1, -0x1.05569f4906035p+0, -0x1.332b488326909p-3, 0x1.60066574cedefp-2,
        -0x1.32a7d9339ea43p-9, -0x1.52c12ad81adebp+1, 0x1.60e28ed5f138cp+0, 0x1.577878b7a1c26p-1, 0x1.d476af89c5e70p-1, 0x1.6471c89a38251p-1,
        -0x1.fb7e2c55c9603p+0, -0x1.dfb97f122ed6bp-1, -0x1.81cd3e0bd449ap-2, 0x1.41ddd2ae8e1d6p+1, -0x1.805cbbc2b94d9p+0, 0x1.407555ed725ecp-1,
        -0x1.61057fcef3bfcp-18, 0x1.0cd173fb7a5f4p+1, 0x1.9097bdf746f3ep-1, -0x1.b7595feda6613p+1, -0x1.43a80cf9e3865p+0, -0x1.cef80f70b64b8p-1,
        -0x1.7718655193709p+1, 0x1.a65a8d1450192p-1, 0x1.72ef911cf355dp-1, 0x1.f492994a3e67ap-6, 0x1.438201cd5f99cp+1, -0x1.142c3a792b42bp-9,
        -0x1.15589acbc8c0dp+2, -0x1.13fcf3dc054efp+1, -0x1.ab17ba30e8d61p-1, 0x1.4318c5c9a34cap+2, 0x1.cdb76b3bb83cfp+0, -0x1.dd1a93fffca50p-1,
        0x1.15dcd7060bb2cp+0, 0x1.bee3f78bbd380p-1, 0x1.0cd0cc35ce182p+0, 0x1.f4a812d920982p-2, 0x1.e7f97e5ba5983p-5, 0x1.b06763bc67facp-1,
        -0x1.deaad601ffb48p+2, -0x1.032799a1fd157p+2, 0x1.3330f8c64fdb1p+0, -0x1.69802c0a4a05ep-1, -0x1.f2cef82037adfp-1, 0x1.f51cba4aea092p-2,
        -0x1.58f648c7192eap+0, -0x1.7fe6fdd07ad73p-3, -0x1.9ec9fa5f821bap-5, 0x1.9ff0ae536501ep+3, -0x1.b517507e9d94dp+0, -0x1.a16433863f49cp-2,
        0x1.394b81de91f13p-1, 0x1.7cb3a2595bbbfp-2, 0x1.884d6c9a5d0e0p-1, -0x1.0c0a9de8b3b32p+0, -0x1.7f4b5b482532cp-2, 0x1.6185f06f69446p-2,
        -0x1.d9e60752d2016p-9, -0x1.15aff2a172abfp+1, -0x1.258e2f024c0aap-4, 0x1.7fb2900aa49ebp-2, 0x1.19340ba04732cp-2, 0x1.5ad1c98bcfac8p-1,
        -0x1.1afb3b7521145p+0, -0x1.54ac372b0f784p-3, -0x1.e340c7706c79ap-3, 0x1.3cfdd22856606p+1, -0x1.103099fbbf28ap-3, 0x1.b73bfb58d1527p+0,
        0x1.13c6391278dc1p-9, 0x1.6c05f6ba0620bp+0, 0x1.410fc06763bc6p-1, -0x1.21ea35935fc3bp+0, -0x1.dd5d660ca4533p-3, 0x1.2310667f90d9dp+1,
        0x1.f02c2521f8785p-3, -0x1.a9f8d64013158p-2, 0x1.dec1adb4d9910p-1, 0x1.d559f99b8ce3dp-7, -0x1.abb143da4a63dp-2, 0x1.dda8bd230b9dcp-2,
        -0x1.0941743e963dcp+0, -0x1.825a682b62846p-4, 0x1.8f0270f388228p+1, -0x1.462258f05c1e1p-1, 0x1.0f75a74c09c3dp+0, 0x1.b178359bc33f8p+1,
        -0x1.793f8c5cf01b0p-5, 0x1.3f7ced916872bp+0, 0x1.f0bdb6af54160p-1, -0x1.29989df1172efp+0, -0x1.1b187cce87b7fp-3, 0x1.3c3c76a8d3c94p-3,
        0x1.7c921b2016f6cp-2, -0x1.30a58d5842b73p+3, -0x1.188919ef954ebp-2, 0x1.5bb62ed0a2f03p-4, 0x1.17c7cd898b2eap+2, 0x1.3b29899138cd0p-4,
        -0x1.0823315d701dap+0, -0x1.bb67dd5eeb47ep-3, 0x1.1c962cfd8f0c7p+2, -0x1.2d339ce57e748p-3, 0x1.125c1c6088d6dp+1, 0x1.ec1040bfe3b04p+0,
        -0x1.88c444680edd1p-4, -0x1.cc1df3300de4cp+1, 0x1.b9d14ae0cee25p-1, -0x1.14c49ba5e353fp+0, -0x1.4c95e834315ffp-3, 0x1.06295a6c5d207p+1,
        0x1.61de8734673adp-4, 0x1.39d0fa58f7122p+0, 0x1.fb994e1a3f466p-4, 0x1.56ac4441228a2p-4, 0x1.aa1e4f765fd8bp-1, 0x1.1ef60758b9d58p-1,
        -0x1.1cd3bf2f55582p+0, -0x1.362af21c11ae8p-3, -0x1.9be39f77292c5p+0, 0x1.cbd1ed9dfdac7p+1, -0x1.4afaf85942917p-3, 0x1.980746455eaeep+0,
        0x1.c19a1e79bdb12p-5, 0x1.6d69878316a05p+1, 0x1.8106218230c75p-1, -0x1.193fd0d0678c0p+0, -0x1.20cd0c8dacfc5p-3, 0x1.13e6ff7dfa00ep+1,
        -0x1.c0ad46f587d70p-2, -0x1.743d2bda795dcp-2, 0x1.505803cd141a7p+0, 0x1.ec0b05ed7fcacp-4, 0x1.3c2795703f2d4p+1, 0x1.4bd4b19d9c5dap-1,
        -0x1.13dbf487fcb92p+0, -0x1.0540895d0b73dp-3, 0x1.6b0f7b9e060fep+0, 0x1.075360d024702p+1, -0x1.3e9b83ff7e7aep-4, 0x1.378811b1d92b8p+1,
        -0x1.2292568446205p-4, 0x1.ac72fba01eeeep+1, 0x1.de73888dd89b3p-1, -0x1.1986db50f40e6p+0, -0x1.6e887e942fa26p-5, -0x1.fec9b9f2d5751p-4,
        -0x1.433e93b985c83p-3, -0x1.fe02602c9081cp+2, 0x1.627da399cd9c0p-3, 0x1.0f8d823422468p-1, 0x1.617bc3c5bd0e1p+2, 0x1.8940357a35504p-2,
        -0x1.0fdba0a526959p+0, -0x1.c2971e95167d2p-3, 0x1.15518f3eccc47p+2, 0x1.2a04356eccbc6p-6, 0x1.e8625e99e94abp+0, 0x1.8f85a4f00ef13p+0,
        -0x1.45db4103d64e5p-2, -0x1.8150ebaade658p+1, 0x1.c4d4ad6bde757p-1, -0x1.1678e1932d6edp+0, -0x1.5e02f80204bd0p-3, 0x1.d5adc8fb86f48p+0,
        0x1.2d1b10d28b27cp-4, 0x1.485cfede97d07p+0, 0x1.a9241b683b52cp-3, 0x1.145fe7c724166p-2, 0x1.597bb07a86aeep-2, 0x1.29630588d5fcfp-1,
        -0x1.1f152f3c2dadcp+0, -0x1.3db09a671ef31p-3, -0x1.86f1886df82b2p+0, 0x1.64e09fe86833cp+1, -0x1.2ea9beaacb1a4p-3, 0x1.26f294dd72368p+0,
        0x1.64cc758ef855ep-3, 0x1.bc98eda22f6a5p+1, 0x1.58efdc9c4da90p-1, -0x1.1e70e2c12ad82p+0, -0x1.328df1c5aa99ap-3, 0x1.5e51dabe2717ap+1,
        -0x1.d4606748e4756p+0, -0x1.5d634bffb2d32p-2, 0x1.e251ceffacf3fp-4, 0x1.2f2c8747877e1p-2, 0x1.a30f16f4384bap+1, 0x1.26159161bcb38p-1,
        -0x1.1f035bd512ec7p+0, -0x1.9590554d396ebp-3, -0x1.14d6a817e19e1p-1, 0x1.7182e44b6e936p+1, 0x1.f37df6a5e42abp-2, 0x1.d8a159817b95ap+1,
        -0x1.c436402ded791p-4, -0x1.e319249433ff1p-3, 0x1.fec94b380cb6cp-1, -0x1.143211cb039efp+0, -0x1.9401905f197c4p-10, 0x1.5ee2eb1c432cap+0,
        0x1.a4faacd9e83e4p+0, -0x1.c82edbb59ddc2p+3, -0x1.89a7b0b391926p+1, 0x1.de88effe2a3cfp-1, 0x1.77cc9a77e5eabp+2, 0x1.0c15fb1407f4cp-2,
        -0x1.0da8155d5f56ap+0, -0x1.cf4aa6167f9e4p-3, 0x1.4418ac9f2fdb9p+1, -0x1.be778b51d839fp-1, 0x1.eabee3d5fdcdfp+2, 0x1.16da6e75ff60ap+2,
        -0x1.12d70b143038bp-1, -0x1.0962d83c6c97ep+1, 0x1.062291fb3fa6ep+0, -0x1.199fb1e18efbbp+0, -0x1.72def2693e880p-3, 0x1.4880c73abc947p+1,
        0x1.e7304039abf34p-2, -0x1.08eb67c286f8bp+1, -0x1.95d041cc532a5p+0, 0x1.e093d96638434p-2, -0x1.580b5675579afp-1, 0x1.1d27ef325262ap-1,
        -0x1.2e789e774eebfp+0, -0x1.b8b5533383bb1p-3, -0x1.139389b52007ep+0, 0x1.04cd5b6805a2dp+1, -0x1.58cafa64b58c4p-3, 0x1.c18aa8650e779p-1,
        0x1.6d1ca628f4151p-3, 0x1.62631f8a0902ep+1, 0x1.5941b0a47819fp-1, -0x1.2462c343b70efp+0, -0x1.75d7b0559dc14p-3, 0x1.522c881e4712ep+0,
        -0x1.e53da72a7bd49p+0, -0x1.ba6ad7e52ec36p-3, -0x1.a9e8df520a8edp-3, 0x1.5eb7168222849p-2, 0x1.1555b035bd513p+2, 0x1.21f79420b3d4bp-1,
        -0x1.39b456b441bb9p+0, -0x1.299f8cf8a166fp-2, 0x1.aa2fd5b0a11d2p-1, 0x1.1690ff9724745p+1, 0x1.f1a0be5109071p+0, 0x1.80784a9478c87p+1,
        0x1.cef3d3a1d3240p-4, -0x1.1ccc6c54bcf0bp+2, 0x1.c602a77a2cecdp-1, -0x1.f6941e2f95efcp-1, 0x1.c8de403cb10b5p-5, -0x1.b2362db976aebp-2,
        0x1.7d0c1b97353b5p+0, -0x1.996540cc78e9fp+3, -0x1.8e31f03d145d8p+1, 0x1.78d65aeb08213p-1, 0x1.fc041cc532a49p+2, 0x1.ca38a48c3be30p-2,
        -0x1.1a7afa7221859p+0, -0x1.fc38d88ea1eedp-3, 0x1.85d933e35c5b5p+1, -0x1.6617aa40b0ca3p-1, 0x1.8536b4c7f3494p+2, 0x1.fe3cb81733227p+1,
        -0x1.4b205a129b0d3p-3, -0x1.afde58e64b231p+1, 0x1.b6e6c59c56e34p-1, -0x1.14e9f6a93f291p+0, -0x1.8e0015cf751dcp-3, 0x1.26d06fef7c244p+1,
        0x1.900786063ede6p-2, -0x1.7fbd48cb4aec9p+0, -0x1.5f449129888f8p+0, 0x1.5a08114679611p-2, -0x1.fb3fad94f920fp-2, 0x1.4de5123df0259p-1,
        -0x1.3c5bd0e12e83ap+0, -0x1.19302a6a36d58p-2, 0x1.6951a83e4d17bp-6, 0x1.cd54ee6ede043p-2, -0x1.415f60b8a77bep-3, 0x1.03547aab97c8ep-1,
        0x1.9cf13cee9dd7fp-3, 0x1.39855970b49e0p+1, 0x1.4e9a0422a46fbp-1, -0x1.44baf965b20b8p+0, -0x1.3b398b3c08c4dp-2, -0x1.a2277fa0ca0f8p-3,
        0x1.308882f0e0a85p+0, -0x1.4fd0f1f57b41cp+0, 0x1.e3ce929faa54dp-2, 0x1.a42726b5766efp-4, 0x1.a67a8d64d7f0fp+1, 0x1.568481da60334p-1,
        -0x1.30bd556084a51p+0, -0x1.09ff99a8b3121p-2, 0x1.60a2ec28b2a6bp+0, -0x1.24fe0ce0b912ep+1, 0x1.0dbebe1650a46p+2, 0x1.e67b3d8e00086p+0,
        0x1.402a0c4304619p-2, -0x1.44c97d8cf398fp+1, 0x1.989e16001c857p-1, -0x1.ed2c7b890d5a6p-1, 0x1.217ad70bbffcbp-4, -0x1.568e53147a0a9p-1,
        0x1.3039d3cbc48f1p+3, -0x1.136d9be4cd749p+4, -0x1.6ce17a02fb5d0p+1, 0x1.62e01655acdacp-1, 0x1.6e3925bb7b6bbp+2, 0x1.f1462f8f39c44p-2,
        -0x1.1ea3f034b0e1bp+0, -0x1.35325ac61f33ap-2, 0x1.54281ba7fc32fp+1, -0x1.4d5197a24894cp+2, 0x1.44dd2f1a9fbe7p+3, 0x1.ee93d96638434p+1,
        -0x1.48712ae586d7fp-3, -0x1.90f01fb82c2bdp+1, 0x1.b568d3fef0358p-1, -0x1.14286f8ad2568p+0, -0x1.7903211cb039fp-3, 0x1.2bb4916ca46e1p+1,
        0x1.49d5454152b0ap+1, -0x1.40b912dba4d6ep+2, -0x1.ac07ee0b0af60p+0, 0x1.950162d68eed7p-2, -0x1.e1599c53883d5p-2, 0x1.4da649ab44bcdp-1,
        -0x1.437164c729f5ap+0, -0x1.34db7ae5796c0p-2, -0x1.583c876fcb69fp-3, 0x1.eaac464487ef5p-2, -0x1.7039890db041dp-4, 0x1.0388948e97dddp-1,
        0x1.83a5c1c6088d7p-3, 0x1.4485fd04a2fcfp+1, 0x1.4d20d48bddef3p-1, -0x1.8b57928e0c9dap+0, -0x1.21993ba5c87c0p-1, -0x1.aadb687102a1ap-3,
        0x1.4ff327aa68f4bp+0, -0x1.b7539d36064c5p-1, 0x1.9d9b72b7ad80dp-2, 0x1.9d1e1df8388b6p-4, 0x1.44cf0739b024fp+0, 0x1.4440e1719f7f9p-1,
        -0x1.e320139bbe370p-1, -0x1.09703673da6d5p-6, 0x1.40fde2ef4e011p+0, -0x1.bfe32a0663c75p+1, 0x1.1cf74cd31769bp+2, 0x1.ded86ec17ebafp+0,
        0x1.3842b734b5137p-3, 0x1.9b34755292741p-1, 0x1.c943a49a7e9bep-1, -0x1.1b51deefe4ffdp+0, -0x1.c39e8591a4d89p-4, -0x1.c2c38377ef24ep-1,
        0x1.a89bf9c62a1b6p+3, -0x1.2c853e2d6238ep+4, -0x1.7f51611ba3ca7p+1, 0x1.e67631b584b1bp-1, 0x1.24775fb2edfe7p+1, 0x1.7712bbc466cccp-2,
        -0x1.0c7d0aed99cbfp+0, -0x1.b99128b1cff14p-3, 0x1.64b380cb6c7a8p+1, -0x1.3734e3369b9d8p+2, 0x1.0e058793dd97fp+3, 0x1.d76d8f4f93bc1p+1,
        -0x1.3caa9061e2732p-2, -0x1.4b3f42352eb5fp+0, 0x1.d26f2e8c0485ap-1, -0x1.1baf102363b25p+0, -0x1.b990a27a12eb9p-3, 0x1.173b85e80bed7p+1,
        0x1.0ff15a4acf313p+1, -0x1.4079ee02a77a3p+2, -0x1.b61f6cacd184cp+0, 0x1.f64240167084dp-2, -0x1.bdf7cd2b975d8p-1, 0x1.468027d88c1dbp-1,
        -0x1.586466b1e5c0cp+0, -0x1.8adfe400c5f8ap-2, -0x1.947fceed387d2p-3, 0x1.34eeb8afdf564p-2, 0x1.1b38f0e255cb1p-2, 0x1.ac7f77af64064p-3,
        0x1.cd1244a6223e2p-3, 0x1.077fd82773e25p+1, 0x1.33ee2ff3e3921p-1, -0x1.e84567125dd09p+0, -0x1.c6c18570eda8ep-1, -0x1.ee5f7403dddb1p-2,
        0x1.7ee3e6c4c5975p+0, -0x1.d9401dfd4108ep-1, 0x1.8bae0a69e64dap-2, 0x1.32da7831141f2p-4, 0x1.167abe0c3fa96p-2, 0x1.358ea473116f9p-1,
        -0x1.8215f2b08c246p-1, 0x1.70ac9879dee93p-3, 0x1.2cb0f27bb2fecp+0, -0x1.86b19a415f45ep+1, 0x1.2ad1e108c3f3ep+2, 0x1.cb3b7521144ccp+0,
        0x1.54ccfbc6b55b9p-3, 0x1.3026e5471715cp+1, 0x1.da2b60d6da6cdp-1, -0x1.2a5cd4ed2cbeap+0, -0x1.000c29d9ee1d8p-2, -0x1.ebb8b91991a18p-1,
        0x1.1d6e73e681a9cp+3, -0x1.f3cec41dd1a22p+3, -0x1.6ce219652bd3cp+1, 0x1.ac7802701cc89p-1, 0x1.5c9c1eaf17b02p-2, 0x1.7a4af0bf1a5cap-2,
        -0x1.08422036006d1p+0, -0x1.4661c948b3ce0p-3, 0x1.4f91dde37585cp+1, -0x1.12e83d6b9b599p-1, 0x1.80bcb1cc96463p+2, 0x1.9dfdef8487b9ap+1,
        -0x1.794f69ca9ef52p-3, -0x1.7ff7b75c223fcp-2, 0x1.c8594ca27001fp-1, -0x1.1eb228dc981bfp+0, -0x1.036947c23670dp-2, 0x1.024d013a92a30p+1,
        0x1.e91cdf33d79dep-2, -0x1.4059af9ebe9c9p+2, -0x1.80dfbd6a593a3p+0, 0x1.e0b6233d1bea4p-2, -0x1.0a0902de00d1bp+0, 0x1.49a86940357a3p-1,
        -0x1.75352220bc383p+0, -0x1.ec31bde82d7b6p-2, -0x1.5c8fa0f2536f1p-1, 0x1.12b0a6fc58ab9p-2, 0x1.1e036006d0d4ap-1, -0x1.1f63a84604c71p-2,
        0x1.7a50dd6825834p-2, 0x1.15abc0e38a7e7p+1, 0x1.ffc83df1d3169p-2, -0x1.740b780346dc6p+1, -0x1.8ef7e3d1cc101p+0, 0x1.9e9aabe850b6dp-2,
        0x1.032778140dd40p+0, -0x1.bdf2c4ae1a5a2p-1, 0x1.ce1cd44c1d0f0p-1, -0x1.77aa00441d913p-4, -0x1.47a14cec41dd2p+0, 0x1.10ca2a5b1d5d1p-1,
        -0x1.0016c10ca529fp-2, 0x1.08fbe18d4e31cp-1, -0x1.bf14983d79075p-2, -0x1.2819e30014f8bp+0, 0x1.d4238da3c2118p+1, 0x1.a31ed4d75d498p-2,
        0x1.d82f86d648769p-2, 0x1.3e25a682b6284p+2, 0x1.f534f326d3a96p-1, -0x1.4840e1719f7f9p+0, -0x1.eac724ed1f52bp-2, 0x1.87a0bca389dd6p-2,
        0x1.07e4de3b8a19dp+1, -0x1.2f31209edbf8cp+3, -0x1.14981beb18117p+0, 0x1.8a747d805e5f3p-2, -0x1.9e0713f077cccp+1, 0x1.7a8ad9e335c4ep-2,
        -0x1.0bcaea747d806p+0, -0x1.c15732ecbc566p-4, 0x1.ac1acde19fc2bp+0, 0x1.332e4d1a65061p+2, 0x1.4951b4fe79ee0p+0, 0x1.b66aec0724b77p+0,
        0x1.c246108589416p-4, 0x1.36e642bf9830ep+0, 0x1.b6ee8808779dcp-1, -0x1.1aa7ded6ba8c6p+0, -0x1.07dbcc4410d11p-2, 0x1.eb458cd20afa3p+0,
        -0x1.53eb3108580aap-10, -0x1.c01ca3a4b5569p+1, -0x1.0c80303c07ee1p+0, 0x1.925edd052934bp-2, -0x1.d890c183c36e8p-1, 0x1.566bc2c6b98d5p-1,
        -0x1.a8aed99cbee80p+0, -0x1.53d3d78309346p-1, -0x1.29b089a027525p+0, 0x1.d45d52c16df40p+0, -0x1.0291105e1c151p-2, 0x1.b9970493e3773p-1,
        0x1.ab3126689f7bbp-5, 0x1.fa500d5e8d541p+0, 0x1.4a7f8d7ed923fp-1, -0x1.c6d117b5286b6p+1, -0x1.a396f21f6cacdp+0, -0x1.c3ac598fbe4e8p-1,
        -0x1.1063462075c15p-2, 0x1.08a3aec651889p-1, -0x1.b770153bd1676p-1, 0x1.a4f1a1986b9c3p-2, 0x1.a793a7e810f5fp-4, 0x1.a9ec629449ce8p-4,
        -0x1.4ca350d2806afp+0, -0x1.f4c8655eff69ep-2, -0x1.1e7aced3374a2p-1, 0x1.210dae3e6c4c6p+0, 0x1.16c93dcc13697p-1, 0x1.127fd09ab7a6dp-1,
        0x1.d4f32d89a6069p-2, 0x1.b15ee136e71cep+1, 0x1.2f2c1f42bb667p+0, -0x1.bf2a67b296c0ap-2, -0x1.796a0ebc8658ap-6, 0x1.1560a63305101p-1,
        -0x1.d245f5ad96a6ap-1, -0x1.c2679e74caad3p-2, 0x1.4573f81f60ee5p-2, -0x1.b4aa6167f9e46p-3, -0x1.d764b662fdfc2p+1, 0x1.80752da98676ap-2,
        -0x1.5585f06f69446p+0, -0x1.f92aec3cd49cap-3, 0x1.4b11947cfa26ap+0, 0x1.2be7210be9425p+2, -0x1.021ab0856e697p+2, 0x1.ddd4123b6be6ep-2,
        0x1.114be6885fb57p-1, 0x1.9a7136a400fbbp+0, 0x1.9d0d0678c0054p-1, -0x1.0d6e04c059210p+0, -0x1.002e1c72fd4dap-2, 0x1.99fb0d51f81a6p+0,
        0x1.b6a832b990afep+0, -0x1.67ae46cfc829dp+1, -0x1.9bc7ed69fb466p-1, 0x1.4954287640cf0p-2, -0x1.3060adbfc14b9p-1, 0x1.5920ca7ae2f53p-1,
        -0x1.f988f42fe8251p+0, -0x1.d287a072d1aebp-1, -0x1.ba31e7d9988d3p-3, 0x1.37fd36f7e3d1dp+1, -0x1.979e279dd3bb0p+0, 0x1.3a0ce76f0f825p-1,
        -0x1.a2f651861dc9bp-18, 0x1.f5dcb5781c715p+0, 0x1.8fb03e20ccff2p-1, -0x1.56abd5dc40075p+1, -0x1.19c79b34a44c8p+0, -0x1.5e943907888a8p-1,
        -0x1.6911c6d1e108cp+1, 0x1.93ed20296b335p+0, 0x1.3faf2afb564d1p-1, 0x1.6b79d65ac0150p-6, 0x1.91976ff3ade22p+0, 0x1.7d5dae86e68e9p-6,
        -0x1.54b994e1a3f46p+2, -0x1.3b03afb7e9100p+1, -0x1.9396ff8b65fa3p-2, 0x1.3a23810e88590p+2, -0x1.5366af6181fb1p-3, -0x1.e67d820bde5a9p-1,
        0x1.1042d8c2a454ep+0, 0x1.74a3a4b5568e8p+0, 0x1.f4d530489d27cp-1, 0x1.5333333333333p+0, 0x1.6a4d8fd5cb791p-2, 0x1.6d46979405dbep-3,
        -0x1.b9d566cf41f21p+2, -0x1.9db123f9da4c1p-1, 0x1.374a01abd1aa8p+0, -0x1.5ed99cbee807cp-1, -0x1.bc5faebc408d9p+0, 0x1.26206f0b50962p-1,
        -0x1.bdbf0563ed0f6p+0, -0x1.6113b2646bba6p-2, 0x1.3e0c6b484d76bp+0, 0x1.5f8e60807357ep+3, -0x1.b1821294573a8p+1, -0x1.40608c31d20a2p-2,
        0x1.2898046e23ca1p-1, 0x1.bf104ba79e3f2p-7, 0x1.6c2c683dd6fb2p-1, -0x1.f3d94805524f6p-1, -0x1.58eb67c286f8bp-2, 0x1.5fee2c98e53ebp+0,
        -0x1.b2281f9d98f17p-9, -0x1.49d87b56b8738p+1, -0x1.6c23315d701dap-3, 0x1.9e92fd9e25f05p-3, -0x1.39c9a6a79f15ep-1, 0x1.6232cc0526b07p-1,
    },
};

static const f64 g_hosek_datasets_rad[11][120] = {
    {
        0x1.e6a51c20f6596p-11, 0x1.4c521844a8223p-12, 0x1.586695d891489p-8, -0x1.e01de26916441p-7, 0x1.2662f5ee842cap-4, 0x1.ba703e567ce45p-5,
        0x1.e047de22fbfc9p-11, 0x1.10a00995edf7fp-12, 0x1.6649019e0733fp-8, -0x1.ecadd337750c4p-7, 0x1.26eb391e84a57p-4, 0x1.b95c87eb465f9p-5,
        0x1.dfa86e34154f5p-11, 0x1.c5fc18d7ccb70p-13, 0x1.6d78f262bc158p-8, -0x1.f7ba364739d06p-7, 0x1.278d24ec1da00p-4, 0x1.b8ca91b41cfd9p-5,
        0x1.dc9d1bd18f20cp-11, 0x1.33d40f58afe6ep-13, 0x1.7a8704c185c6dp-8, -0x1.05e5926b7cfbbp-6, 0x1.291049fa1f157p-4, 0x1.b49f79ad6b07bp-5,
        0x1.d2c3c2f41724cp-11, 0x1.d880215cf8d2bp-14, 0x1.85abdde13e963p-8, -0x1.0e0962d537548p-6, 0x1.27bd766d9a8d3p-4, 0x1.b9a298c6b5dc7p-5,
        0x1.d1da20f4f7763p-11, 0x1.df22e5b322acbp-14, 0x1.85364228bbd85p-8, -0x1.116a8b8f14db6p-6, 0x1.2832c6fca9337p-4, 0x1.b4c25478d3258p-5,
        0x1.c6cebd0430500p-11, 0x1.262811d2ca6c9p-15, 0x1.94c3a48d9c130p-8, -0x1.1bc6daf0510b6p-6, 0x1.27df9800924c2p-4, 0x1.b3ab532a7472cp-5,
        0x1.bef5e36050e76p-11, -0x1.25f10794f6d40p-16, 0x1.9bfc936c8c78dp-8, -0x1.2384a9f358fdap-6, 0x1.24df8307dcc34p-4, 0x1.b4f798fe3e33fp-5,
        0x1.afa0c8e1258c6p-11, -0x1.0efbe1dc55355p-13, 0x1.b3812152b6056p-8, -0x1.3518502deac9ep-6, 0x1.20e3caeb2049fp-4, 0x1.b4c6660064ffbp-5,
        0x1.922102c3a4911p-11, -0x1.8b85437124f89p-13, 0x1.a8fbdded97aecp-8, -0x1.2f700520a63dcp-6, 0x1.0ec6d261e21d4p-4, 0x1.c1413de2e4914p-5,
        0x1.21c6794b9b5efp-10, 0x1.acd2764efab0bp-16, 0x1.05a4a099fa22dp-7, -0x1.60a71f3e33c25p-6, 0x1.5a3a68dc8d5f2p-4, 0x1.8a25326989b17p-4,
        0x1.235a9a77b2608p-10, -0x1.fb2e20dd14cd8p-15, 0x1.074c33a40b267p-7, -0x1.5dc2a8dc82a26p-6, 0x1.5693badd6119ap-4, 0x1.8aee0a8a1ca40p-4,
        0x1.214a1eff6bfddp-10, -0x1.5927eec45ee34p-14, 0x1.0bbcca7ec763ep-7, -0x1.66ccbdb35455cp-6, 0x1.584375cb892aep-4, 0x1.855239de9e059p-4,
        0x1.19d6af936fcdbp-10, -0x1.351d296cc70eep-13, 0x1.12f5992761767p-7, -0x1.7189c59119427p-6, 0x1.58b2e1bf223f4p-4, 0x1.7e86732134d90p-4,
        0x1.0fb41f7939743p-10, -0x1.16b5b6f71bac9p-13, 0x1.118e144cb587bp-7, -0x1.71a549502b10ap-6, 0x1.5428c977d8a9ap-4, 0x1.7b70b6f74d7eep-4,
        0x1.114123946255cp-10, -0x1.a6eb52232c62bp-13, 0x1.15dc3de1958f5p-7, -0x1.784332afaaa81p-6, 0x1.541f1670afc07p-4, 0x1.7404da2f60ebbp-4,
        0x1.09e40d0de3203p-10, -0x1.ee12de22366b1p-13, 0x1.183312261d4b1p-7, -0x1.7e480f3857347p-6, 0x1.52411574058b6p-4, 0x1.6b7650694ef91p-4,
        0x1.fbaf8926212a6p-11, -0x1.bca66092c2030p-13, 0x1.0bc81727dc347p-7, -0x1.6c6030416651cp-6, 0x1.41a11cf0a69bbp-4, 0x1.6b11f47430a97p-4,
        0x1.df2d3ed5e84f4p-11, -0x1.19ed5aef8c55cp-12, 0x1.0865f106cf0d5p-7, -0x1.6c71adc2458a5p-6, 0x1.36e6461a96844p-4, 0x1.5ab8a87d8d1e9p-4,
        0x1.bb6f687ed5af3p-11, -0x1.6acb26b9bb12bp-12, 0x1.f3d709b400449p-8, -0x1.52c20446e190dp-6, 0x1.1838e3f735d70p-4, 0x1.51adaf7b2d47ep-4,
    },
    {
        0x1.46e914f958be5p-9, 0x1.d221869ea65a0p-9, 0x1.36ffe3a8f0f55p-12, 0x1.639bfe1a441b6p-9, 0x1.119398ce987eep-3, 0x1.53b79fe9eabfdp-4,
        0x1.4438fb2f71eecp-9, 0x1.cd1e56574f9d2p-9, 0x1.d0c65a00a2486p-12, 0x1.cbcec267bb728p-10, 0x1.14feca75da77bp-3, 0x1.52136b16cf4f6p-4,
        0x1.45c110922fa92p-9, 0x1.cbc2694f2c969p-9, 0x1.bc19a2f39d61ap-12, 0x1.25cc20073a0eap-10, 0x1.16af7c59edb22p-3, 0x1.5522e2023e1dcp-4,
        0x1.3d63c14e1c205p-9, 0x1.adbb649a8958bp-9, 0x1.6dc7f362fd6a1p-10, -0x1.000406caca692p-9, 0x1.1d482a3b3cecfp-3, 0x1.571e0172c6c70p-4,
        0x1.3b0aff1dbe123p-9, 0x1.9839d950cfe26p-9, 0x1.23989caaac4cbp-9, -0x1.5baed265e8e81p-8, 0x1.260b7d0bc4596p-3, 0x1.54978c4e2c88dp-4,
        0x1.344658a9e5413p-9, 0x1.7e1d810918c74p-9, 0x1.a0b4afb95a6e0p-9, -0x1.0fe6e1e5a77dfp-7, 0x1.2d61a53685ce1p-3, 0x1.4fe34a3cba1aap-4,
        0x1.33bafeaa50b23p-9, 0x1.69f2da4a05542p-9, 0x1.e146f9b0fddbbp-9, -0x1.4b9ffc095060cp-7, 0x1.2f1f652015494p-3, 0x1.580969354dbfap-4,
        0x1.2cf95d4e8fb01p-9, 0x1.3d3faf201c32cp-9, 0x1.4eadefdf42e88p-8, -0x1.f095ffb125a76p-7, 0x1.389c6bdbf12d0p-3, 0x1.5a4d561f1b793p-4,
        0x1.1f7d37a7fbcbdp-9, 0x1.deed9ce234a43p-10, 0x1.f27d177a3c7e8p-8, -0x1.7ae4cd9f8596ep-6, 0x1.45528508121d4p-3, 0x1.5e18e24f15111p-4,
        0x1.0b104332f462dp-9, 0x1.eda5a0be1a0f4p-11, 0x1.69e246dc8856ap-7, -0x1.124cd3ee293dep-5, 0x1.4f70c3b77a553p-3, 0x1.68231482181dbp-4,
        0x1.9137ba1a5c667p-9, 0x1.16c4dfe5d0a14p-9, 0x1.732f62184dff9p-7, -0x1.c8ecc3623fe62p-6, 0x1.8f1348b220792p-3, 0x1.4b76c1277d1c9p-3,
        0x1.8f6664e3da5a8p-9, 0x1.1a43e7d02230ap-9, 0x1.6dff4c7bd9953p-7, -0x1.cc6d8162c1156p-6, 0x1.8f5bd86deabf2p-3, 0x1.4a917bbde6800p-3,
        0x1.8e513c07c317fp-9, 0x1.0ce8b57a648eep-9, 0x1.72959eb83c71fp-7, -0x1.d4c040f842c75p-6, 0x1.8db6d79801e9ep-3, 0x1.4b5921da455b5p-3,
        0x1.845e965ac23acp-9, 0x1.e9fc887c3ae40p-10, 0x1.85a1d57d4a838p-7, -0x1.fa0d4207e24c9p-6, 0x1.91ef812cbb49fp-3, 0x1.4649d388a8b09p-3,
        0x1.7e973d5177ca7p-9, 0x1.c487d13c957f0p-10, 0x1.99dc09aba55fdp-7, -0x1.1172ced48ee30p-5, 0x1.94429fb7c0cc1p-3, 0x1.431fa4e0f578cp-3,
        0x1.76464fbcf911ap-9, 0x1.afcea909bdddbp-10, 0x1.9bb98470928f4p-7, -0x1.15818c5c9a34dp-5, 0x1.92820b079afefp-3, 0x1.41d6ea5d008c1p-3,
        0x1.725622903c927p-9, 0x1.70b84ee66d06fp-10, 0x1.b5ec202437c2cp-7, -0x1.2d1b4682705d3p-5, 0x1.95edb57aa0b01p-3, 0x1.3a871a3b14a90p-3,
        0x1.5f11215452568p-9, 0x1.22bed7fdbe986p-10, 0x1.d50efb1a92fe5p-7, -0x1.48a72e01c5fddp-5, 0x1.955b2b9fc0fb0p-3, 0x1.35493d60b39f0p-3,
        0x1.4efcbd556084ap-9, 0x1.47680142b68e1p-11, 0x1.0000ec3923b81p-6, -0x1.6dec7203a8811p-5, 0x1.9326fbed4bc85p-3, 0x1.2b7fd31ef6655p-3,
        0x1.3099d0cc0adb0p-9, 0x1.10c47db0cb5d9p-13, 0x1.109a011d8c57ep-6, -0x1.8b58fef4bd2bcp-5, 0x1.82e0f07040040p-3, 0x1.2450268900c52p-3,
    },
    {
        0x1.79fd06a66254ep-8, 0x1.8f8a7711da481p-7, -0x1.668ef57bc2991p-6, 0x1.526c3b927d45ap-4, 0x1.6039184f821e5p-3, 0x1.f95c5cf8289b3p-4,
        0x1.73104739bf2d4p-8, 0x1.9c61b57ca4157p-7, -0x1.7cd1d7f97bac7p-6, 0x1.56ef327d55c12p-4, 0x1.628141b3ff767p-3, 0x1.012fee0454f95p-3,
        0x1.71e3209007387p-8, 0x1.99448a1da5ad5p-7, -0x1.76c0fc89fec6fp-6, 0x1.47a7a9a7aeb03p-4, 0x1.73c85c24c404ap-3, 0x1.009c6525f4865p-3,
        0x1.6714eaa65a24fp-8, 0x1.8e4b31d7937a4p-7, -0x1.5bc3b5a1e2e94p-6, 0x1.267ba79631853p-4, 0x1.91ec694a46753p-3, 0x1.fe37a8e3b9786p-4,
        0x1.60f99d98e03edp-8, 0x1.851f23b1b5f01p-7, -0x1.4becddb959279p-6, 0x1.0e7055d3712bcp-4, 0x1.a762aff880afcp-3, 0x1.030db6a1e81cbp-3,
        0x1.5ca6492a6b638p-8, 0x1.7c46e2e86d115p-7, -0x1.37fd4768f5370p-6, 0x1.ee0063a81b11bp-5, 0x1.ba05a7dfad7a2p-3, 0x1.024b698ade14fp-3,
        0x1.536e0cdf1cc1cp-8, 0x1.70ea78da31645p-7, -0x1.17f19909fcae1p-6, 0x1.a2b917e42253ep-5, 0x1.d3f961804d984p-3, 0x1.05c9a34ca0c28p-3,
        0x1.4754e8ba94101p-8, 0x1.4fff87343c47bp-7, -0x1.9b2a52e4d4558p-7, 0x1.18fb2900aa49fp-5, 0x1.fe03f705857b0p-3, 0x1.0aca86a16f50fp-3,
        0x1.37ebcc0dd77b7p-8, 0x1.0cddb84646d01p-7, -0x1.a97fc0aa7f9afp-9, 0x1.003ddfd6e21bep-8, 0x1.20b8c909c9ad6p-2, 0x1.0ed56b00ffda4p-3,
        0x1.212acc4b36790p-8, 0x1.41cba75dd26e2p-8, 0x1.5513d8a4f23d5p-7, -0x1.292253111f0c3p-5, 0x1.42457ce1d2ee5p-2, 0x1.20a1887b64247p-3,
        0x1.cbd7914356387p-8, 0x1.4105e69643f11p-7, -0x1.0186bc120199cp-10, 0x1.7ccd052be3de9p-6, 0x1.36c8f75536934p-2, 0x1.078feef5ec80cp-2,
        0x1.c9baf8d3aaa65p-8, 0x1.3a0ec8df712e0p-7, -0x1.37b971ff8b60dp-11, 0x1.51b9b1112f7d4p-6, 0x1.3c6afe7b9b81dp-2, 0x1.04d99e6c67316p-2,
        0x1.c1e9f413d25eap-8, 0x1.38a2803f77dc8p-7, -0x1.5b41cbfb8c400p-12, 0x1.1ade72e77e290p-6, 0x1.42434fe0e8e38p-2, 0x1.040cd4fa98b7fp-2,
        0x1.b72b543072a85p-8, 0x1.3277587380f88p-7, 0x1.63c5e53681f08p-12, 0x1.7c124a2f79147p-7, 0x1.4a97c65ac2c43p-2, 0x1.031557801995dp-2,
        0x1.aae1664819b06p-8, 0x1.22c2c72938a25p-7, 0x1.32a543c6d43a5p-9, 0x1.715b2e714eef2p-9, 0x1.562505730687ep-2, 0x1.ff3eda30629e6p-3,
        0x1.a3d00b3d175a0p-8, 0x1.156d62e280f1bp-7, 0x1.dff946cab7155p-9, -0x1.8f3e43540a0fcp-9, 0x1.5da08f5720784p-2, 0x1.f8b1b51951e0ap-3,
        0x1.97b15dc1b857ep-8, 0x1.060fa1e72398cp-7, 0x1.866fca82089d2p-8, -0x1.aaec11e17ee08p-7, 0x1.68caa326e1156p-2, 0x1.ef5dfeb8d8234p-3,
        0x1.838056ec39be5p-8, 0x1.bf64ab0b981fep-8, 0x1.4a7acd7b9e5bfp-7, -0x1.c62238ba05cacp-6, 0x1.74c70867ad8e4p-2, 0x1.e8c6858aeedbfp-3,
        0x1.6bc9c5b9e69ecp-8, 0x1.51f8f56388aa5p-8, 0x1.104094f09279cp-6, -0x1.9f8d4e87a2763p-5, 0x1.85d674ec3b272p-2, 0x1.da364f4765f02p-3,
        0x1.48689bed28596p-8, 0x1.599ab7371f8d2p-9, 0x1.9994865f55252p-6, -0x1.36569664b0d9ap-4, 0x1.8801ad7f29abdp-2, 0x1.dccc540109148p-3,
    },
    {
        0x1.343eb44e595cfp-7, 0x1.4034584c47565p-6, -0x1.492bddd45c0d4p-5, 0x1.645cc92eb29afp-3, 0x1.14b05b7cfe586p-3, 0x1.17a106756506fp-3,
        0x1.2da9efb0b0143p-7, 0x1.4e9cd0dba52cdp-6, -0x1.66984fed7e1d4p-5, 0x1.6dfeee880877ap-3, 0x1.1c635d9d6a08bp-3, 0x1.1b782b8ac8458p-3,
        0x1.28945c209addcp-7, 0x1.55d5ca775d03cp-6, -0x1.7d2ab89054cc6p-5, 0x1.6f94bb0d87a80p-3, 0x1.382921617997ap-3, 0x1.19eb8bd4b4f8ap-3,
        0x1.1ba6ab0b4239ap-7, 0x1.6a3181d831dacp-6, -0x1.ab08269515258p-5, 0x1.7813cab81f96ap-3, 0x1.549731098d478p-3, 0x1.22be7e557074ep-3,
        0x1.11caba9b3e56dp-7, 0x1.6fd113836a833p-6, -0x1.b9cd0b0b20f06p-5, 0x1.6e31a162bbb70p-3, 0x1.7ea6dc783b7b0p-3, 0x1.27f33bcc5ee8cp-3,
        0x1.0c4a70e773c22p-7, 0x1.6e40e5ce50858p-6, -0x1.b1743be70be84p-5, 0x1.5ade0787b3be1p-3, 0x1.a8be3ce7111bbp-3, 0x1.23bdb78613aadp-3,
        0x1.032b6bf21f1f6p-7, 0x1.68580dde0f147p-6, -0x1.a7325918a009fp-5, 0x1.431e3a7daa4fdp-3, 0x1.d686975e55f6bp-3, 0x1.2cc0881aec149p-3,
        0x1.f0cccb0e1f974p-8, 0x1.4f9d0102338bfp-6, -0x1.6e55c3abe6ce3p-5, 0x1.0588f0d4e9d1cp-3, 0x1.185510d38cda7p-2, 0x1.32b55ef1fddecp-3,
        0x1.d16ed4ec4d681p-8, 0x1.127288de8b662p-6, -0x1.c4738cea89a13p-6, 0x1.21ef83dbed263p-4, 0x1.5bde2b99e1bdfp-2, 0x1.3ee949db1564fp-3,
        0x1.aba6c89266b0ap-8, 0x1.654e4debc6373p-7, -0x1.058739abd9736p-9, -0x1.0bea129ca9884p-7, 0x1.a65499b5484bdp-2, 0x1.5f35272939b53p-3,
        0x1.6c4852aa1bf2dp-7, 0x1.244a4caa52a46p-6, -0x1.3f6d9e690c331p-6, 0x1.ccc9a77e5eaabp-4, 0x1.32845996744b3p-2, 0x1.255ec303f62ecp-2,
        0x1.6857eda7b8c12p-7, 0x1.287c80af11fbdp-6, -0x1.57ea170a889a1p-6, 0x1.cf9be9d5f20f8p-4, 0x1.39143f522566cp-2, 0x1.2593b04b8cc65p-2,
        0x1.5e9f881b1707bp-7, 0x1.29f47ae6a611dp-6, -0x1.61e08ff83027ep-6, 0x1.bc3570245549ep-4, 0x1.4aab042528ae7p-2, 0x1.22587e4656fc6p-2,
        0x1.523e105bedbc8p-7, 0x1.328e881892c8fp-6, -0x1.94964f8d31008p-6, 0x1.b6296ce0d3eadp-4, 0x1.5a2877ee4e26dp-2, 0x1.2552992a08114p-2,
        0x1.4434263c18a3dp-7, 0x1.2e46effe80232p-6, -0x1.826aa8eb46349p-6, 0x1.82a4ddc56d87fp-4, 0x1.74ffaea1689afp-2, 0x1.21bf0f74e8097p-2,
        0x1.3c396c325841ep-7, 0x1.3389afc1a424bp-6, -0x1.a08a595fc2b34p-6, 0x1.7861b0ca0cd40p-4, 0x1.7cfd8f0c77dd8p-2, 0x1.247b45f17bd8cp-2,
        0x1.317bdf2fb70e0p-7, 0x1.288f359289042p-6, -0x1.7013839576496p-6, 0x1.34f961555a7a7p-4, 0x1.95532ccdbe645p-2, 0x1.2308d66857017p-2,
        0x1.21c1999b7aa2ep-7, 0x1.06d6e98640f74p-6, -0x1.c9e2772e09d39p-7, 0x1.5ac4acc2c1303p-5, 0x1.be496ededaec5p-2, 0x1.1daf3d6fcd177p-2,
        0x1.0baff2b2a0b7dp-7, 0x1.9eb21cc837bcbp-7, 0x1.ab71009fed58ap-12, -0x1.02224a93de2a0p-7, 0x1.ee98cf6f3e7c4p-2, 0x1.1b7e2c55c9603p-2,
        0x1.e3e1b7fc97510p-8, 0x1.e10af697e62a0p-8, 0x1.57206d88c48a3p-6, -0x1.2468dd8f11d64p-4, 0x1.0b1d8c0201620p-1, 0x1.1f1c3265add9cp-2,
    },
    {
        0x1.c0191fb6a99fdp-7, 0x1.476e33645b744p-6, -0x1.c22162a63d6bfp-6, 0x1.9c3e9cf3c12d6p-3, 0x1.b48d8b6e5dabbp-4, 0x1.ffaed71880298p-4,
        0x1.b06a0023e73aep-7, 0x1.6de6a2e1c1d17p-6, -0x1.3a7ac56e08c72p-5, 0x1.c6049ecb31c22p-3, 0x1.a6ed8fbaf3867p-4, 0x1.0be1ddd6098c7p-3,
        0x1.9e8dca2d8b289p-7, 0x1.87e028f516c2ep-6, -0x1.82ccbe5f20ccdp-5, 0x1.e1ba146364536p-3, 0x1.e110bc0fe6271p-4, 0x1.0b0a3a15a583bp-3,
        0x1.8ac3bdda6b9bep-7, 0x1.c1c318eee44edp-6, -0x1.07b121a08eab5p-4, 0x1.0ad956480b319p-2, 0x1.09db5880ca95cp-3, 0x1.1a51f08d9c355p-3,
        0x1.70ddce26e9f9bp-7, 0x1.f09abd052e931p-6, -0x1.41c8dd54038d5p-4, 0x1.1e71c036bc54bp-2, 0x1.210f51ac9afe2p-3, 0x1.3074b4ddc2be5p-3,
        0x1.64560067aee5ep-7, 0x1.00c06489976dfp-5, -0x1.5452c84ee3bddp-4, 0x1.1e03ad33aa517p-2, 0x1.49c164b9bdfc5p-3, 0x1.33ab430f49492p-3,
        0x1.53659835407eap-7, 0x1.0436b64a7f552p-5, -0x1.5b9a0a01e1819p-4, 0x1.11db1564ec12ep-2, 0x1.946272bbdf3ecp-3, 0x1.3a0026966cbe7p-3,
        0x1.3c3151ba3a819p-7, 0x1.f9ed7711596ebp-6, -0x1.4a6f577bbce4dp-4, 0x1.e1f1b4e3a1fb6p-3, 0x1.0576328c44468p-2, 0x1.497c2ffc470dep-3,
        0x1.22a17780e2600p-7, 0x1.ae7d36369dcbep-6, -0x1.e2a1755b20e30p-5, 0x1.41a8c7340697dp-3, 0x1.66e33ba41afcep-2, 0x1.611b02bac5635p-3,
        0x1.0998b00fa7bddp-7, 0x1.1fda05448d78ap-6, -0x1.47fef238ed068p-6, 0x1.21b6a3eb8219ap-5, 0x1.e0803da8013b7p-2, 0x1.8a856cbbeafd4p-3,
        0x1.f5d747a50532ap-7, 0x1.5671e7230f4eap-6, -0x1.10cce19a8f37fp-6, 0x1.4d29563a9f384p-3, 0x1.0a884182814f2p-2, 0x1.18826aa8eb463p-2,
        0x1.eb89bbd60483fp-7, 0x1.72045f0a5192ap-6, -0x1.9c745fa353acap-6, 0x1.6c8e4e0bfc8d8p-3, 0x1.0aba96696370fp-2, 0x1.1f0fa3e1f1f80p-2,
        0x1.d675828e0f4cdp-7, 0x1.9547bad4a7b79p-6, -0x1.2b1c488b09330p-5, 0x1.92c3e4c6be95dp-3, 0x1.0ef0648189d86p-2, 0x1.28593bdb78614p-2,
        0x1.c08682e679c71p-7, 0x1.aa7472c396ee2p-6, -0x1.6d94e3a759cbap-5, 0x1.9b713fde3c60ep-3, 0x1.310beff84affep-2, 0x1.262f52d3e26acp-2,
        0x1.a957115ecd14fp-7, 0x1.bbdc4f20cf836p-6, -0x1.a08729548d201p-5, 0x1.9ba9592a3dc13p-3, 0x1.4d9a019e65b13p-2, 0x1.2abbd888c2b1cp-2,
        0x1.9f5834f5552c3p-7, 0x1.c306f08a1643ep-6, -0x1.b774aba387592p-5, 0x1.91f6cacd184c2p-3, 0x1.6394672ab1847p-2, 0x1.2bdd0b0871be9p-2,
        0x1.8947bcd80d1cdp-7, 0x1.c7ce75c45254ep-6, -0x1.be765297a77c0p-5, 0x1.746ae3a3a8e71p-3, 0x1.84a6a875d56f3p-2, 0x1.3099ab3750cf2p-2,
        0x1.6d9d7cd30f5c1p-7, 0x1.aa8417d22eb67p-6, -0x1.795a69adee904p-5, 0x1.1b57b776fa326p-3, 0x1.c55fc20776eccp-2, 0x1.300deb7b0dbd5p-2,
        0x1.52f1a9fbe76c9p-7, 0x1.59df4473a2642p-6, -0x1.9a0747f2ddd89p-6, 0x1.fd35e0b7904fap-5, 0x1.0cf6a35febf8ep-1, 0x1.3331494e27ab4p-2,
        0x1.2fc48d51fc65ep-7, 0x1.9a91105e1c151p-7, 0x1.63920b2fdeeaep-7, -0x1.99fbb9ca3ba2fp-5, 0x1.3bdd807937238p-1, 0x1.38a17b0f6ad71p-2,
    },
    {
        0x1.de5b14a3a60cfp-7, 0x1.f872827e74fb0p-7, -0x1.e49d67c92bc74p-10, 0x1.4039c6cb2b0c2p-3, 0x1.156f686da7a34p-4, 0x1.7bd1a523bb710p-4,
        0x1.d5c3001a57194p-7, 0x1.0d05f7e6abf11p-6, -0x1.4b31414092167p-7, 0x1.66fb81ebfdea8p-3, 0x1.22e1dca963bc1p-4, 0x1.8200f6a004edap-4,
        0x1.be06cbcc1bccep-7, 0x1.4f0ff31230da1p-6, -0x1.ec0536cb991b2p-6, 0x1.b6bc8a5f69f2ep-3, 0x1.0f5a9e5c21132p-4, 0x1.a23cd64a24108p-4,
        0x1.9df0abcf26436p-7, 0x1.91906b7294c80p-6, -0x1.b06cfa7f3798ap-5, 0x1.0589efd86a8fcp-2, 0x1.30d97ee1dd553p-4, 0x1.bfcad652878c5p-4,
        0x1.7c9e20bce3f69p-7, 0x1.d0ea285259942p-6, -0x1.27ab2a3abc139p-4, 0x1.24efb0fd636d9p-2, 0x1.5e93ff50d88aap-4, 0x1.e4ad28c296e8ep-4,
        0x1.6a8a377bed365p-7, 0x1.f880ba7a8fbe2p-6, -0x1.5721cd2f48421p-4, 0x1.33f7dc450fd49p-2, 0x1.8890476066c81p-4, 0x1.fd20d7e6dc429p-4,
        0x1.53a4017c81dbbp-7, 0x1.0a87a88067438p-5, -0x1.7be4118cf03dfp-4, 0x1.36eab43e608dep-2, 0x1.ffbdf090f733bp-4, 0x1.0bad70103353fp-3,
        0x1.364a3205ea2d6p-7, 0x1.0d4984835cec4p-5, -0x1.7e22e5de15ca7p-4, 0x1.1bf6936fb3ed0p-2, 0x1.7e2aeb661507dp-3, 0x1.17dbd9b00a1e6p-3,
        0x1.19cbf71781af7p-7, 0x1.db71601492b42p-6, -0x1.3488c35d8d4eep-4, 0x1.a03d3ca170fe7p-3, 0x1.2292959959d8cp-2, 0x1.3326e115592dap-3,
        0x1.fc9cc08cefdf7p-8, 0x1.43f558065152ep-6, -0x1.10b0fd387a6fep-5, 0x1.222c37966f42bp-4, 0x1.a97cb63404139p-2, 0x1.5debd9018e758p-3,
        0x1.05cef6f391dd9p-6, 0x1.254e78dee3fb9p-6, -0x1.e2433cd1d3ae0p-10, 0x1.2d22bb15eb23dp-3, 0x1.5bcad9ad85dfbp-3, 0x1.b206ad992adedp-3,
        0x1.fd15547b017e0p-7, 0x1.42a52b9e137bep-6, -0x1.8064ffb3ffcc5p-7, 0x1.57a0c35986841p-3, 0x1.5f0ca02173175p-3, 0x1.bd1782d38476fp-3,
        0x1.e81cc9e53bd97p-7, 0x1.697c7068f3b47p-6, -0x1.a60dfbec1f228p-6, 0x1.8f301eabbcb1dp-3, 0x1.6cef59bf8ef6bp-3, 0x1.ca177b46c83b7p-3,
        0x1.c5b124a5a6c32p-7, 0x1.9e57a42bc3d33p-6, -0x1.6a0b46b012acdp-5, 0x1.ccb0f5d6b1522p-3, 0x1.9335ed21d6ea6p-3, 0x1.d9850c43db212p-3,
        0x1.a9bb24d9a9293p-7, 0x1.c56a629f5c7c3p-6, -0x1.da941017d02b5p-5, 0x1.ed81428abf0b4p-3, 0x1.c5b947b4ca778p-3, 0x1.e86ad2dcb1466p-3,
        0x1.982b6ff052e3dp-7, 0x1.d6e7a311e85fdp-6, -0x1.057d24eeccd1dp-4, 0x1.f176c2d4fc463p-3, 0x1.f1556a95a00fdp-3, 0x1.ef6456c1adb4ep-3,
        0x1.7fa4bb60beb1bp-7, 0x1.ebb34c9e1350fp-6, -0x1.1dc844fdb5f8dp-4, 0x1.e50b6d1b8c4d8p-3, 0x1.1c3e2addfa1bcp-2, 0x1.fc570b7f90031p-3,
        0x1.624a8d6ce5868p-7, 0x1.d3b950184647ep-6, -0x1.04848433abd40p-4, 0x1.8ef5c43cdb52ap-3, 0x1.669127db105c7p-2, 0x1.fe01d0ba9816ep-3,
        0x1.4484ec5ad4037p-7, 0x1.8bd6e3511da9ep-6, -0x1.63bd4418b3ab1p-5, 0x1.d356da0168b5dp-4, 0x1.c99a268753460p-2, 0x1.064e41ac72ba3p-2,
        0x1.2024ec2636ff0p-7, 0x1.f179ead29c44ap-7, -0x1.33f6b8bfb5c93p-8, -0x1.2a70342325d28p-7, 0x1.1c649906cca2ep-1, 0x1.13c13ac852ea9p-2,
    },
    {
        0x1.f1989e9ce3a60p-7, 0x1.817d589b4ca22p-7, 0x1.1c7c01d91e13ep-6, 0x1.bcad9ad85dfa8p-4, 0x1.93b5e4fec7c6bp-5, 0x1.1616baac8ebedp-4,
        0x1.e5a535da0193bp-7, 0x1.b5a8836c5b9dep-7, 0x1.f7aca7f1d4a1bp-8, 0x1.11bda5119ce07p-3, 0x1.8cb59b01f97f6p-5, 0x1.2225c206753a1p-4,
        0x1.ccdc671e9d241p-7, 0x1.06f1e1af32074p-6, -0x1.26ebc3185445ep-7, 0x1.63845c1ab309bp-3, 0x1.72d9209825fc1p-5, 0x1.3d238c771c413p-4,
        0x1.a8ba336d14d65p-7, 0x1.53efe179d8084p-6, -0x1.2cdec06a3de16p-5, 0x1.d9226de911a6fp-3, 0x1.5e069b7a9a4ffp-5, 0x1.68be276d82398p-4,
        0x1.849322312d499p-7, 0x1.a316f0dd4d4d9p-6, -0x1.ff3dad8a923fbp-5, 0x1.1b45938807a0ep-2, 0x1.82397b4bd0b8fp-5, 0x1.91c8cd38d863bp-4,
        0x1.6ae53bae81de1p-7, 0x1.cedd280ebcdc4p-6, -0x1.380ca14e18e7bp-4, 0x1.3102b5bce5cf0p-2, 0x1.bccf38e2ca900p-5, 0x1.abd87b56b8738p-4,
        0x1.51a72720d6396p-7, 0x1.f56257b8f9864p-6, -0x1.6ada49372b905p-4, 0x1.3a9dd491bd2c4p-2, 0x1.5b11cedf769d9p-4, 0x1.b929d2616143ep-4,
        0x1.2d6453def1b4ep-7, 0x1.0bd4bfb562221p-5, -0x1.90d140fac7061p-4, 0x1.32fdd3d5d58a1p-2, 0x1.100ca2a5b1d5dp-3, 0x1.e864bdefba37ap-4,
        0x1.0c67f3c067cadp-7, 0x1.f1e3fdc0e0856p-6, -0x1.613c5da95375fp-4, 0x1.e3e5fb71fbc5ep-3, 0x1.ced4bc8556ec7p-3, 0x1.10a99b6f5caf3p-3,
        0x1.dcd5ae72c498ap-8, 0x1.5ccb87fe3bafbp-6, -0x1.6dc387a9ad0d1p-5, 0x1.a2c9081c2e33fp-4, 0x1.74cc89b0ee49fp-2, 0x1.37a2636cb6e28p-3,
        0x1.0a02b841248d8p-6, 0x1.c65f09fbac5e4p-7, 0x1.25626524f2d3ap-6, 0x1.999384aca28aep-4, 0x1.1136b16cf4f5ep-3, 0x1.3820bde5a93cap-3,
        0x1.02ec83f745f22p-6, 0x1.052e5d60834d8p-6, 0x1.7bcedcb63dae0p-8, 0x1.0ca6bc97cb634p-3, 0x1.015e39713ad5cp-3, 0x1.4d570e03cec1ap-3,
        0x1.ee3cb41068580p-7, 0x1.356d4a304fd40p-6, -0x1.84e00e9dfd817p-7, 0x1.6012d26a9b7f5p-3, 0x1.fa252a5bf41cap-4, 0x1.6453162789b1cp-3,
        0x1.c5fa4ab459388p-7, 0x1.6ec4994c97b34p-6, -0x1.15b6759d6601ep-5, 0x1.b987e10a71731p-3, 0x1.17ddca4b124d1p-3, 0x1.78e58f3b71c61p-3,
        0x1.a686bcf310028p-7, 0x1.a5872ddc3143cp-6, -0x1.baedf2615be58p-5, 0x1.fc3dee78183f9p-3, 0x1.3b52aef97d2f0p-3, 0x1.8dfe68504b71fp-3,
        0x1.92dbcfca02422p-7, 0x1.bcf93a6907808p-6, -0x1.fce8ceb6060bep-5, 0x1.04701b1b0e794p-2, 0x1.6cab9cd15c7e8p-3, 0x1.91aceb85f577ep-3,
        0x1.76544526a5b13p-7, 0x1.dfc6845e490b9p-6, -0x1.28d55e96b93f8p-4, 0x1.077ef24e66956p-2, 0x1.b2e9899bf5947p-3, 0x1.9fe65cc0cb36dp-3,
        0x1.51c9f72f76e61p-7, 0x1.e8279c263bd3fp-6, -0x1.36001c8571c47p-4, 0x1.e3385688a2d15p-3, 0x1.13d57e4c36397p-2, 0x1.ba1e8f3740083p-3,
        0x1.2f506db441185p-7, 0x1.ada6c1cb3bfe1p-6, -0x1.e43a71ebd5a69p-5, 0x1.48438088509c0p-3, 0x1.78cadf8cc2f18p-2, 0x1.d32b12d3415b1p-3,
        0x1.0d5b0dd3e4546p-7, 0x1.16b46caea9f71p-6, -0x1.21b5f2c0a74f9p-6, 0x1.a8ec1237651c1p-6, 0x1.fdab69a5b6079p-2, 0x1.ea657edfd9efdp-3,
    },
    {
        0x1.06fcbeacf972dp-6, 0x1.50e49efb83439p-7, 0x1.e3465625a682bp-6, 0x1.299bf8439e0f7p-4, 0x1.79829d7eab81ap-5, 0x1.9f4a98aa8650ep-5,
        0x1.012482c13af34p-6, 0x1.862ed8b085c45p-7, 0x1.4713d041766cfp-6, 0x1.abbf1b33622d2p-4, 0x1.32e1d49bce274p-5, 0x1.d8319fb53c8d5p-5,
        0x1.ede5763bf172dp-7, 0x1.ba7820f8f3f23p-7, 0x1.ddd9ad8e76ae6p-8, 0x1.257c4e2f37fbfp-3, 0x1.28fa3a1854b59p-5, 0x1.01b1f154409f0p-4,
        0x1.c53dccbf35e06p-7, 0x1.11a40c8f2f886p-6, -0x1.0243b1db84cb8p-6, 0x1.985454ebea9f4p-3, 0x1.3a5dbf22eb118p-5, 0x1.214d376b5131dp-4,
        0x1.9ad1e86a8d11ap-7, 0x1.728706191eb4fp-6, -0x1.8d1b20edb6516p-5, 0x1.0f046b9f8b4b2p-2, 0x1.d3d2baf863ff6p-6, 0x1.5ef692eeda93bp-4,
        0x1.8283fe51d509ep-7, 0x1.a148e57712b10p-6, -0x1.0a5e785b5b707p-4, 0x1.2b6c9c0a8d21cp-2, 0x1.2014fe13ec9bfp-5, 0x1.74c8cf6730e6ap-4,
        0x1.5ee1f82d22cdep-7, 0x1.ec7f8fd824c4bp-6, -0x1.682f4918cdac4p-4, 0x1.4d54a49d02daap-2, 0x1.87a2d6da16e24p-5, 0x1.9fb38f0e255cbp-4,
        0x1.3636b790ea376p-7, 0x1.10de4f004346dp-5, -0x1.a54ac29bf162bp-4, 0x1.504aa89abe5ccp-2, 0x1.8956659256037p-4, 0x1.c3e16bc0427adp-4,
        0x1.0c6489b9ca082p-7, 0x1.0a21a719b4dcfp-5, -0x1.94ce12f2f6d81p-4, 0x1.1e8e9ce655341p-2, 0x1.76bbb39fd51d0p-3, 0x1.02ba74db742f8p-3,
        0x1.d98898a690b43p-8, 0x1.8eb32be6e3a45p-6, -0x1.edf144d1404f0p-5, 0x1.2cd67fd3f5b60p-3, 0x1.50208eebc0adep-2, 0x1.273124653a168p-3,
        0x1.12a117674fc56p-6, 0x1.9ffbb36a2537cp-7, 0x1.b62a08921fd2bp-6, 0x1.2e50fb9b16716p-4, 0x1.b75c57efab1e2p-4, 0x1.f03c3d9df0407p-4,
        0x1.0e38dd971f6bdp-6, 0x1.d9d117344f121p-7, 0x1.105f73adf79f9p-6, 0x1.b0afcb344658bp-4, 0x1.9ac273ad76c63p-4, 0x1.0dca07f66e86cp-3,
        0x1.027c91cbefd81p-6, 0x1.0c34f75891919p-6, 0x1.71c649838a414p-9, 0x1.2c1219ddf7978p-3, 0x1.986f8ad256799p-4, 0x1.23cc730ab9976p-3,
        0x1.e160c30e5d100p-7, 0x1.42b5dd1c254fap-6, -0x1.58edc265c0a42p-6, 0x1.9e895802f6548p-3, 0x1.b34f4d452d30cp-4, 0x1.3ee6aac464488p-3,
        0x1.b6ebb9f7ddf29p-7, 0x1.89a916644579ep-6, -0x1.7eaae093d407dp-5, 0x1.01e1df8388b62p-2, 0x1.d14b81de91f13p-4, 0x1.5e6f7f13dc55dp-3,
        0x1.a1942464b93d2p-7, 0x1.b1ecf78f990fbp-6, -0x1.f11b910017fddp-5, 0x1.168a215691dd1p-2, 0x1.0731b808f0699p-3, 0x1.6bc92c2e5c33ep-3,
        0x1.7de101622ac27p-7, 0x1.e4c01e12ba97cp-6, -0x1.3d4c310607561p-4, 0x1.2a33cb08a76e7p-2, 0x1.3ab07802701cdp-3, 0x1.8462f8f39c447p-3,
        0x1.57a91ec7c14a3p-7, 0x1.fe6d58c8eef1cp-6, -0x1.5e37b64fb2c5cp-4, 0x1.1ba4f1bc705e3p-2, 0x1.bd22424a276b8p-3, 0x1.97c4baaf93d6ep-3,
        0x1.312a7c4ccf080p-7, 0x1.d8244e93e1c9bp-6, -0x1.2e961022370c8p-4, 0x1.a9f25ca94e428p-3, 0x1.49ea8cd1343aap-2, 0x1.b24f8070d3a7bp-3,
        0x1.0b1e322b5c8b5p-7, 0x1.476b8eef469f5p-6, -0x1.0faa42086325fp-5, 0x1.1cff271212a72p-4, 0x1.dc9f36918c84ep-2, 0x1.cf02165ab5584p-3,
    },
    {
        0x1.e4f679c46722ap-7, 0x1.39c8564e1df8cp-7, 0x1.e73c7a2ec53a6p-6, 0x1.8b09ceb5db18cp-5, 0x1.28cb153ca8270p-5, 0x1.304837265ce10p-5,
        0x1.e9a159568877ep-7, 0x1.4e9f5fd72b1f9p-7, 0x1.a5d69e87bffd6p-6, 0x1.283cb5121b0aap-4, 0x1.0d93611b4de44p-5, 0x1.5564e6b47f790p-5,
        0x1.d61a68e1ebc2ep-7, 0x1.78097bffaac59p-7, 0x1.edb53a340367cp-7, 0x1.d3f6f81981b14p-4, 0x1.9ed989f48b01dp-6, 0x1.9936928e3790cp-5,
        0x1.b2996fd321a59p-7, 0x1.d94d4e3c79022p-7, -0x1.f2e25be66beb7p-8, 0x1.6a305532617c2p-3, 0x1.2e97625cc1770p-6, 0x1.f32c7279c512fp-5,
        0x1.8c838687c4042p-7, 0x1.26f93e19ec0f6p-6, -0x1.02e7d6be68301p-5, 0x1.d4221e37f96b9p-3, 0x1.6ce26133a1981p-6, 0x1.1788953a6454fp-4,
        0x1.7291edd3ad91ap-7, 0x1.6055eb99ec7acp-6, -0x1.a3d1c6b1aab27p-5, 0x1.0f284167a95c8p-2, 0x1.5bd7972b2a503p-6, 0x1.36d610177a451p-4,
        0x1.4f425d72a1de1p-7, 0x1.af8ba9160e5f4p-6, -0x1.385c77fb0e53bp-4, 0x1.3781b2f306f34p-2, 0x1.ecc133e763261p-6, 0x1.60293832a167fp-4,
        0x1.2416d80029121p-7, 0x1.f9f34b91a3d6ep-6, -0x1.9558f539a86d4p-4, 0x1.4f522566c1d60p-2, 0x1.f06fea1dc0854p-5, 0x1.97f407cf2c4d9p-4,
        0x1.eeb18e82e5223p-8, 0x1.fa1026e9a3c82p-6, -0x1.92f6c7f2f3522p-4, 0x1.2528863107091p-2, 0x1.290eed02cd39ep-3, 0x1.cb85546837210p-4,
        0x1.aba94cd125325p-8, 0x1.8e17fb7455118p-6, -0x1.10a7249c977aep-4, 0x1.57e66376c7dd8p-3, 0x1.1df802db7c930p-2, 0x1.0cfa340e2485fp-3,
        0x1.f6c2292fcf259p-7, 0x1.88ee6624a220dp-7, 0x1.9829b7b461c6fp-6, 0x1.c1f0d6167790bp-5, 0x1.3a8ef77f27fe5p-4, 0x1.7cf7fda80bf83p-4,
        0x1.f96aa50f6e87fp-7, 0x1.959b1cd171f81p-7, 0x1.6e3d6a99a6daap-6, 0x1.378ba7be75712p-4, 0x1.431d30bd6220bp-4, 0x1.94ee5156dfb5bp-4,
        0x1.ebf673395d99cp-7, 0x1.c3f64efc3c7c0p-7, 0x1.7ceebe0e430edp-7, 0x1.daf152be12f5ap-4, 0x1.3edac964b8666p-4, 0x1.c19637e5499b5p-4,
        0x1.ca583dd9aa55dp-7, 0x1.09dc17179ead3p-6, -0x1.280616ce005c2p-7, 0x1.6478e340ac988p-3, 0x1.496886d216b8bp-4, 0x1.febde0a0bf27dp-4,
        0x1.a221a8714dcb1p-7, 0x1.50b54f2cb8f0ap-6, -0x1.26ad230e4cf4dp-5, 0x1.d92593377fc91p-3, 0x1.4c27a8e668aa4p-4, 0x1.23164fcd9dad2p-3,
        0x1.88c34813bffb6p-7, 0x1.7d343df52e14ep-6, -0x1.ad84ada43d8c8p-5, 0x1.0a317c79ce223p-2, 0x1.6a1e3eaf6837fp-4, 0x1.36dd9f82e7a67p-3,
        0x1.65f074c7a81fcp-7, 0x1.b559b3d07c84bp-6, -0x1.21c323ababbfep-4, 0x1.21d29dc725c3ep-2, 0x1.d4312a4477285p-4, 0x1.49d7e2aa84a37p-3,
        0x1.3dd47b30bca52p-7, 0x1.e3e07a28bb0a3p-6, -0x1.5f8b3857e03bcp-4, 0x1.2599cbee807bcp-2, 0x1.4f7cd2b975d7fp-3, 0x1.687ea44acd83bp-3,
        0x1.14543df866b72p-7, 0x1.c834417b1f860p-6, -0x1.3d0c5d5b7ad00p-4, 0x1.ccd8630304974p-3, 0x1.111c814006805p-2, 0x1.82fc91b676493p-3,
        0x1.e4a4ab81b4b1bp-8, 0x1.4ce4b520de9cep-6, -0x1.54574ff307741p-5, 0x1.8848433abd404p-4, 0x1.a249144608221p-2, 0x1.a28939d005667p-3,
    },
    {
        0x1.b0d5cb4e1c989p-7, 0x1.2cc9508542637p-7, 0x1.a04aa33c5aa44p-6, 0x1.17a634879c162p-5, 0x1.c05c4651f3e8ap-6, 0x1.caa0ad5f1e489p-6,
        0x1.bf17ad70bbffdp-7, 0x1.3bdc6f5725d6bp-7, 0x1.9257051f7997fp-6, 0x1.c002742393581p-5, 0x1.8d045fe111277p-6, 0x1.0971de94a0609p-5,
        0x1.bc8b611ca57d2p-7, 0x1.433949bc7b5fbp-7, 0x1.4a7e130062d16p-6, 0x1.65ef42c374089p-4, 0x1.5e735d9abad6dp-6, 0x1.39a837971b0f2p-5,
        0x1.a1ae90f7898eep-7, 0x1.571133d9f72ccp-7, 0x1.cfc098c81ea37p-8, 0x1.1a3c2e8477c96p-3, 0x1.513d8a4f23d4ap-6, 0x1.796f4ce9e8918p-5,
        0x1.795ca2c338fa4p-7, 0x1.d470db097b7edp-7, -0x1.27ad78c9955fdp-6, 0x1.944ca346c1857p-3, 0x1.ae4d2fde94f64p-7, 0x1.d5abe92776669p-5,
        0x1.64f20799d24e9p-7, 0x1.19a9699b4f266p-6, -0x1.2581a9e3beabdp-5, 0x1.da3e47636be02p-3, 0x1.cbb723175c3d1p-7, 0x1.019df243d4c11p-4,
        0x1.3e0ad07124b90p-7, 0x1.6b790a57f2b03p-6, -0x1.fda15b59eddd1p-5, 0x1.1bc3fb6cf3486p-2, 0x1.0e8e2d7fbffebp-6, 0x1.2ce76701ecbf3p-4,
        0x1.11d2543a02ca0p-7, 0x1.be61dabb77e5cp-6, -0x1.69ecb5cb537b0p-4, 0x1.3d64444d36ea7p-2, 0x1.51092746150d3p-5, 0x1.5cef0688854a3p-4,
        0x1.cc7c003cccf62p-8, 0x1.e25bd53ddf899p-6, -0x1.9266066f2fe3ap-4, 0x1.2d219a847b246p-2, 0x1.ad74c828f91d9p-4, 0x1.9e98c203452eep-4,
        0x1.85039ff2a421ep-8, 0x1.8dfa948634620p-6, -0x1.288c8e6e4252ep-4, 0x1.8447f8bd159fap-3, 0x1.d8640f741149dp-3, 0x1.e234c3562b85cp-4,
        0x1.c12a16d4d8b4ep-7, 0x1.4b920f36a9b54p-7, 0x1.9988470bd8257p-6, 0x1.137cb48684e9ep-5, 0x1.06d4801f75105p-4, 0x1.11562e8ad7dfdp-4,
        0x1.d08162403c054p-7, 0x1.5d3b59f33b768p-7, 0x1.89a46e89cb705p-6, 0x1.b4aee90c1d9aap-5, 0x1.0a77db2de3931p-4, 0x1.2c038eaad327ep-4,
        0x1.ccb8d5c9f683bp-7, 0x1.835cec3f2de84p-7, 0x1.0c32e93664ebep-6, 0x1.773da6d495990p-4, 0x1.ee20da6b1b011p-5, 0x1.61d6af4eb79e1p-4,
        0x1.b0e377b4169d8p-7, 0x1.ad91f408d0df0p-7, 0x1.0ab90df58371bp-10, 0x1.28f7db6e503fbp-3, 0x1.01b46577d3f71p-4, 0x1.9b15b573eab36p-4,
        0x1.878c50dbbaa66p-7, 0x1.1469189d5ac44p-6, -0x1.7e1c0fab18c7fp-6, 0x1.9dfb4301dd4fdp-3, 0x1.f32794ef65d3fp-5, 0x1.e27aced3374a2p-4,
        0x1.7138fd4c9c65dp-7, 0x1.38305d95dd4c7p-6, -0x1.37a181f05a9b8p-5, 0x1.d6c99864e633ap-3, 0x1.204a1d049d9e9p-4, 0x1.fc0de8200f6a0p-4,
        0x1.4ff6e34bbf462p-7, 0x1.7eeddc3c008c4p-6, -0x1.fee0556ac0933p-5, 0x1.1551b4fe79ee0p-2, 0x1.3f8fba9da0397p-4, 0x1.201124eb71d38p-3,
        0x1.27824764e5d53p-7, 0x1.bd746a3528000p-6, -0x1.5081bad5a96a4p-4, 0x1.2586a8fc0d2c4p-2, 0x1.e91b16dcbb576p-4, 0x1.3ede54b48d3aep-3,
        0x1.fbc0cd877f323p-8, 0x1.baa4a15f8babcp-6, -0x1.4ad1475add713p-4, 0x1.ef85ff88e1bb7p-3, 0x1.b399a55813bd5p-3, 0x1.58b220791c4b9p-3,
        0x1.b72b474de9ba4p-8, 0x1.55adb17e92ad1p-6, -0x1.9f304c4e0c527p-5, 0x1.016b97fe8ee6cp-3, 0x1.6469c9c8358e5p-2, 0x1.7b39efe5d6891p-3,
    },
    {
        0x1.72540565c581bp-7, 0x1.1c28b10a5fbb9p-7, 0x1.487712302e461p-6, 0x1.9c339d1071924p-6, 0x1.4afad01556a96p-6, 0x1.5ae838b904181p-6,
        0x1.91336e97625ccp-7, 0x1.21a6eec1bf27ap-7, 0x1.66b9d31ff8180p-6, 0x1.4e8d063853589p-5, 0x1.3a6b60cc1da55p-6, 0x1.9261cca3b2215p-6,
        0x1.9a564281dab62p-7, 0x1.06732bf1a06bcp-7, 0x1.848911363342dp-6, 0x1.060877f3ac8a9p-4, 0x1.4e9fcb36f58a8p-6, 0x1.d4edad97fe390p-6,
        0x1.82c4d65e46067p-7, 0x1.258d2b29d7f35p-7, 0x1.83f415e6f2120p-7, 0x1.d64c57c767324p-4, 0x1.bbdda6b9bda67p-7, 0x1.3b48e678c563ap-5,
        0x1.63c536d655e29p-7, 0x1.73bd5184acf87p-7, -0x1.ef18489897887p-8, 0x1.565823ad84323p-3, 0x1.144621e71f4d4p-7, 0x1.86fd5fbca9133p-5,
        0x1.4c725eed20546p-7, 0x1.cbf9fe89326e4p-7, -0x1.964e7604bf019p-6, 0x1.a052e3d2a2cfap-3, 0x1.500d5a41d116fp-8, 0x1.bb2a5da19bc6ap-5,
        0x1.2b9ac9ab96578p-7, 0x1.2b2a5af269ea5p-6, -0x1.9195089047606p-5, 0x1.fa831e2d11b10p-3, 0x1.05e7b1bbb5897p-7, 0x1.ff1797f72d1dap-5,
        0x1.fe2e5d7a485f6p-8, 0x1.817804f45b871p-6, -0x1.393b0767fe411p-4, 0x1.25c6dbf203be0p-2, 0x1.a6e8b78ef8000p-6, 0x1.2ce39088a3d30p-4,
        0x1.a51b246b10bc9p-8, 0x1.b72c92044eef2p-6, -0x1.7986dca88cfc8p-4, 0x1.25883ba3443d4p-2, 0x1.3beabccccf7c0p-4, 0x1.6ba183f3c000bp-4,
        0x1.5e84407d2ee60p-8, 0x1.809eb663ffaedp-6, -0x1.333231808098fp-4, 0x1.a0d7f4483bd8fp-3, 0x1.7fff0e68788f6p-3, 0x1.ac6cf5cca0572p-4,
        0x1.7edf6e900093ap-7, 0x1.357ebacea61e7p-7, 0x1.3f92bd06862c0p-6, 0x1.a3f9fa8267a3dp-6, 0x1.836ace550d22bp-5, 0x1.a1884055db7ecp-5,
        0x1.9a6d13a9ab09bp-7, 0x1.4beb90dd3275ap-7, 0x1.480ea2044c3ffp-6, 0x1.5e593174972bbp-5, 0x1.876fb09203a32p-5, 0x1.d6f356cf44a14p-5,
        0x1.a54ad2b71c8c5p-7, 0x1.3e0b75cc57537p-7, 0x1.4ac1399bad1a3p-6, 0x1.166e20c4f18c2p-4, 0x1.a87b5409419d3p-5, 0x1.0c3a6de50adc2p-4,
        0x1.8f6e9d6c8cf11p-7, 0x1.5eab9c7b76430p-7, 0x1.146f5657ae1a6p-7, 0x1.e244482e6cfadp-4, 0x1.a3d2478b03ff9p-5, 0x1.4a892dbba5073p-4,
        0x1.7215712b66603p-7, 0x1.b6ed3c83e9da0p-7, -0x1.873f0e88aee5bp-7, 0x1.5e037e39c1c2bp-3, 0x1.99c3702cb8c5bp-5, 0x1.87839779aec2ap-4,
        0x1.5a446f1abff4dp-7, 0x1.01644e5e31e48p-6, -0x1.c40b3cf4fdee5p-6, 0x1.9fe64f54d1e97p-3, 0x1.b327ead5a15cbp-5, 0x1.a91dd0cb5f0e8p-4,
        0x1.3a60f379a39ecp-7, 0x1.422d6c49d5362p-6, -0x1.9ba2428a94182p-5, 0x1.f232aa77376f0p-3, 0x1.f9a3aa9493a06p-5, 0x1.deef799fff0e7p-4,
        0x1.118cfafab28e3p-7, 0x1.8bb83a439db99p-6, -0x1.322dba227b2a1p-4, 0x1.196aa66707761p-2, 0x1.6687d1701fa2bp-4, 0x1.15d7957dab269p-3,
        0x1.d1b5bb7470fc5p-8, 0x1.9bddcc4e77b24p-6, -0x1.44c50659e147ep-4, 0x1.f88f28268fb6cp-3, 0x1.594a1e31436efp-3, 0x1.304bc27631b58p-3,
        0x1.8b499fb135c28p-8, 0x1.4a6390f4039d7p-6, -0x1.be4e69f05ea25p-5, 0x1.263be1579e4c8p-3, 0x1.3050bd87b56b8p-2, 0x1.4fd92677630dfp-3,
    },
};

static const f64 g_hosek_solar_datasets[11][1800] = {
    {
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.d0d1d14e3bcd3p+6, 0x1.2713dfb0d51f8p+2,
        0x0.0p+0, 0x0.0p+0, -0x1.e991b3f20a73fp+1, 0x1.ac6223e186983p+3, 0x1.ca5d668d7dac8p-5, 0x1.47ae147ae147bp-12,
        -0x1.0e30000000000p+11, 0x1.bd489a0275254p+6, 0x1.621de77193c11p-2, 0x1.47ae147ae147bp-9, 0x1.4bc8b43958106p+6, 0x1.56401a36e2eb2p+7,
        0x1.0e3e39f77292cp+1, 0x1.451eb851eb852p-6, -0x1.085f0624dd2f2p+12, 0x1.39c3f141205bcp+9, 0x1.bec2dadb8348fp+2, 0x1.570a3d70a3d71p-4,
        -0x1.0fe71eb851eb8p+14, 0x1.ab289374bc6a8p+10, 0x1.7ad9e83e425afp+4, 0x1.570a3d70a3d71p-2, -0x1.34e20a3d70a3dp+14, 0x1.602147ae147aep+11,
        0x1.0f410b630a915p+6, 0x1.3170a3d70a3d7p+0, -0x1.29b6bd70a3d71p+15, 0x1.2e4970a3d70a4p+12, 0x1.375e83e425aeep+7, 0x1.bbae147ae147bp+1,
        -0x1.6376947ae147bp+15, 0x1.974e9fbe76c8bp+12, 0x1.37eedfa43fe5dp+8, 0x1.17d0a45d41fa7p+3, -0x1.9b34b851eb852p+15, 0x1.f64c8f5c28f5cp+12,
        0x1.10c3e0ded288dp+9, 0x1.34e3d1cc100e7p+4, -0x1.ecef8f5c28f5cp+15, 0x1.1fafa9fbe76c9p+13, 0x1.ad126b50b0f28p+9, 0x1.313dc486ad2ddp+5,
        -0x1.8319ccccccccdp+15, 0x1.11059fbe76c8bp+13, 0x1.33675c28f5c29p+10, 0x1.12d3ae685db77p+6, -0x1.ef9c8f5c28f5cp+15, 0x1.194c666666666p+13,
        0x1.973428f5c28f6p+10, 0x1.c7460aa64c2f8p+6, -0x1.0f841eb851eb8p+15, 0x1.9d76872b020c5p+12, 0x1.f8c178d4fdf3bp+10, 0x1.60bafb7e90ff9p+7,
        -0x1.4844a8f5c28f6p+15, 0x1.7d98b43958106p+12, 0x1.2740f5c28f5c3p+11, 0x1.00c1ff2e48e8ap+8, -0x1.a0d028f5c28f6p+14, 0x1.faf3a5e353f7dp+11,
        0x1.4ad9916872b02p+11, 0x1.63f816f0068dcp+8, -0x1.3e2c666666666p+14, 0x1.5792c8b439581p+11, 0x1.63ca04189374cp+11, 0x1.d85631f8a0903p+8,
        -0x1.3d84f5c28f5c3p+14, 0x1.d5aed916872b0p+10, 0x1.733f5c28f5c29p+11, 0x1.2e13cd35a8588p+9, -0x1.4f83333333333p+13, 0x1.ddc20c49ba5e3p+8,
        0x1.7834a3d70a3d7p+11, 0x1.76906c226809dp+9, -0x1.3a2f1eb851eb8p+13, -0x1.25c53e2d6238ep+5, 0x1.73bb74bc6a7f0p+11, 0x1.c3b0d1b71758ep+9,
        -0x1.422570a3d70a4p+13, -0x1.be6c432ca57a8p+8, 0x1.67fae978d4fdfp+11, 0x1.0a0570a3d70a4p+10, -0x1.0dbd604189375p+11, -0x1.4fabb645a1cacp+10,
        0x1.547af9db22d0ep+11, 0x1.32ed810624dd3p+10, -0x1.c8750624dd2f2p+11, -0x1.2b40d4fdf3b64p+10, 0x1.3cc0624dd2f1bp+11, 0x1.5b727ef9db22dp+10,
        -0x1.c7931eb851eb8p+12, -0x1.e57020c49ba5ep+9, 0x1.236e24dd2f1aap+11, 0x1.833676c8b4396p+10, -0x1.81393404ea4a9p+9, -0x1.9719ba5e353f8p+10,
        0x1.05bb22d0e5604p+11, 0x1.a99f8d4fdf3b6p+10, -0x1.0768ed916872bp+12, -0x1.20415810624ddp+10, 0x1.cd3116872b021p+10, 0x1.cd772b020c49cp+10,
        -0x1.2ad60c49ba5e3p+11, -0x1.41d7df3b645a2p+10, 0x1.8e6c9ba5e353fp+10, 0x1.eea6872b020c5p+10, -0x1.90d08b4395810p+12, -0x1.9071c0ebedfa4p+9,
        0x1.4ecf8d4fdf3b6p+10, 0x1.0631e353f7ceep+11, -0x1.758f645a1cac1p+11, -0x1.1c2a8f5c28f5cp+10, 0x1.0a3b95810624ep+10, 0x1.132f8d4fdf3b6p+11,
        -0x1.7fbe04189374cp+12, -0x1.2b98a0902de01p+9, 0x1.8ba9ce075f6fdp+9, 0x1.1da6b020c49bap+11, -0x1.75d1ae147ae14p+13, 0x1.0cfbcd35a8588p+7,
        0x1.03543fe5c91d1p+9, 0x1.259ca3d70a3d7p+11, -0x1.753aed916872bp+12, -0x1.06364d7f0ed3ep+6, 0x1.92a1a36e2eb1cp+7, 0x1.2ab74bc6a7efap+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.bde395810624ep+7, 0x1.d7f78feef5ec8p+2,
        0x0.0p+0, 0x0.0p+0, -0x1.8a28240b78034p+3, 0x1.9404577d95571p+3, 0x1.460fc9a19f21ap-4, 0x1.eb851eb851eb8p-12,
        -0x1.0855cfaacd9e8p+8, 0x1.c073a68b19a41p+5, 0x1.6649b1fab96f2p-2, 0x1.70a3d70a3d70ap-9, -0x1.32ce76c8b4396p+11, 0x1.d9ebedfa43fe6p+7,
        0x1.9eec0724b76f7p+0, 0x1.f5c28f5c28f5cp-7, -0x1.0e0f2b020c49cp+12, 0x1.299c816f0068ep+9, 0x1.b56c2699c7bccp+2, 0x1.40a3d70a3d70ap-4,
        -0x1.8dc83d70a3d71p+13, 0x1.709f1a9fbe76dp+10, 0x1.670ad03d9a954p+4, 0x1.4666666666666p-2, -0x1.1dcd47ae147aep+14, 0x1.4efc9374bc6a8p+11,
        0x1.f56d916872b02p+5, 0x1.1b851eb851eb8p+0, -0x1.3622000000000p+15, 0x1.2bddbe76c8b44p+12, 0x1.25bced916872bp+7, 0x1.9e70a808c825ap+1,
        -0x1.4ac0bd70a3d71p+15, 0x1.8909851eb851fp+12, 0x1.2b2e353f7ced9p+8, 0x1.0943d68405b3ap+3, -0x1.a436d70a3d70ap+15, 0x1.f504fdf3b645ap+12,
        0x1.07a45d6388659p+9, 0x1.27570a3d70a3dp+4, -0x1.df17bd70a3d71p+15, 0x1.1bb2dd2f1a9fcp+13, 0x1.a23a19652bd3cp+9, 0x1.265dc1e7967cbp+5,
        -0x1.cd2228f5c28f6p+15, 0x1.1a6b49ba5e354p+13, 0x1.2d3e353f7ced9p+10, 0x1.0aa8f5c28f5c3p+6, -0x1.709a3851eb852p+15, 0x1.f71b851eb851fp+12,
        0x1.8edc6a7ef9db2p+10, 0x1.bc126e978d4fep+6, -0x1.3e89333333333p+15, 0x1.b8925a1cac083p+12, 0x1.ee32b020c49bap+10, 0x1.57f7e90ff9724p+7,
        -0x1.489351eb851ecp+15, 0x1.7e070a3d70a3dp+12, 0x1.22ef9db22d0e5p+11, 0x1.f640f9096bb99p+7, -0x1.b42c333333333p+14, 0x1.0138e978d4fdfp+12,
        0x1.4693b645a1cacp+11, 0x1.5cfecbfb15b57p+8, -0x1.f71f0a3d70a3dp+13, 0x1.39dcccccccccdp+11, 0x1.5f536c8b43958p+11, 0x1.cff0ded288ce7p+8,
        -0x1.69968f5c28f5cp+14, 0x1.0e6c5a1cac083p+11, 0x1.6f5926e978d50p+11, 0x1.29079096bb98cp+9, -0x1.9fb48f5c28f5cp+13, 0x1.370d1b71758e2p+9,
        0x1.75483126e978dp+11, 0x1.70f037b4a233ap+9, -0x1.62bf810624dd3p+12, -0x1.809e219652bd4p+8, 0x1.70205a1cac083p+11, 0x1.bd7b439581062p+9,
        -0x1.95faa3d70a3d7p+12, -0x1.13e9ad42c3c9fp+9, 0x1.6485b22d0e560p+11, 0x1.06710624dd2f2p+10, -0x1.7bd2f5c28f5c3p+13, -0x1.b897fcb923a2ap+8,
        0x1.544f4bc6a7efap+11, 0x1.2f0b53f7ced91p+10, 0x1.53f3439581062p+11, -0x1.d5f22d0e56042p+10, 0x1.3c423d70a3d71p+11, 0x1.57d083126e979p+10,
        -0x1.0e395a1cac083p+13, -0x1.7a7f62b6ae7d5p+9, 0x1.21f6353f7ced9p+11, 0x1.7f3b439581062p+10, -0x1.d2ebc6a7ef9dbp+10, -0x1.7e1072b020c4ap+10,
        0x1.058774bc6a7f0p+11, 0x1.a5951eb851eb8p+10, -0x1.f73deb851eb85p+11, -0x1.2ec8000000000p+10, 0x1.cc13b645a1cacp+10, 0x1.c96c189374bc7p+10,
        -0x1.0e6de353f7ceep+10, -0x1.60fd2f1a9fbe7p+10, 0x1.8be9eb851eb85p+10, 0x1.ea751eb851eb8p+10, -0x1.cb66395810625p+12, -0x1.4b21e4f765fd9p+9,
        0x1.4daa7ef9db22dp+10, 0x1.03fb5c28f5c29p+11, -0x1.24fd4fdf3b646p+11, -0x1.2d5116872b021p+10, 0x1.09e8a3d70a3d7p+10, 0x1.10fa2d0e56042p+11,
        -0x1.d068ccccccccdp+12, -0x1.c79adab9f559bp+8, 0x1.8c9339c0ebee0p+9, 0x1.1b6ac083126e9p+11, -0x1.4dd28f5c28f5cp+13, -0x1.525f5ad96a6a0p+4,
        0x1.00c2b367a0f91p+9, 0x1.236c9ba5e353fp+11, -0x1.8498f5c28f5c3p+12, -0x1.0c05532617c1cp+5, 0x1.94f97f62b6ae8p+7, 0x1.286ddb22d0e56p+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.b8b02de00d1b7p+7, 0x1.0b01f75104d55p+2, 0x0.0p+0, 0x0.0p+0, 0x1.1d4bc6a7ef9dbp+7, -0x1.9be57bf03b66ep-2,
        0x1.8d59f0365e60ep-6, 0x1.47ae147ae147bp-13, -0x1.40c21c044284ep+5, 0x1.6820afa2f05a7p+3, 0x1.c0384efbe695dp-5, 0x1.eb851eb851eb8p-12,
        -0x1.3600ebedfa440p+9, 0x1.cca656abde3fcp+5, 0x1.2426c8c1a5516p-2, 0x1.3333333333333p-9, -0x1.5d5d04816f007p+9, 0x1.48c4ea4a8c155p+7,
        0x1.6de59f2ba9d1fp+0, 0x1.bd70a3d70a3d7p-7, -0x1.60077ced91687p+12, 0x1.2a957a786c227p+9, 0x1.693226c3b927dp+2, 0x1.07ae147ae147bp-4,
        -0x1.6315eb851eb85p+13, 0x1.547e353f7ced9p+10, 0x1.452c669057d18p+4, 0x1.2000000000000p-2, -0x1.312551eb851ecp+14, 0x1.45f978d4fdf3bp+11,
        0x1.cee68b19a415fp+5, 0x1.013d74d594f27p+0, -0x1.1402d1eb851ecp+15, 0x1.16da51eb851ecp+12, 0x1.138f837b4a234p+7, 0x1.8066666666666p+1,
        -0x1.43b9bd70a3d71p+15, 0x1.7b08a3d70a3d7p+12, 0x1.19aa8c154c986p+8, 0x1.ef91ea78af3e4p+2, -0x1.8d48e66666666p+15, 0x1.e0e3ba5e353f8p+12,
        0x1.f499374bc6a7fp+8, 0x1.160c2a454de7fp+4, -0x1.d8192e147ae14p+15, 0x1.14eba9fbe76c9p+13, 0x1.8f781a36e2eb2p+9, 0x1.16c8f861a60d4p+5,
        -0x1.a3fee66666666p+15, 0x1.0f71020c49ba6p+13, 0x1.215072b020c4ap+10, 0x1.fbeae297396d1p+5, -0x1.681fe147ae148p+15, 0x1.f65395810624ep+12,
        0x1.814916872b021p+10, 0x1.a8b8a0902de01p+6, -0x1.c695dc28f5c29p+15, 0x1.e7406a7ef9db2p+12, 0x1.e1554fdf3b646p+10, 0x1.4ab1eb851eb85p+7,
        -0x1.81e5d70a3d70ap+13, 0x1.0e6789374bc6ap+12, 0x1.1aabb645a1cacp+11, 0x1.e58b439581062p+7, -0x1.405b8f5c28f5cp+15, 0x1.4b523126e978dp+12,
        0x1.3de4395810625p+11, 0x1.511985f06f694p+8, -0x1.91a0b851eb852p+14, 0x1.7b8d0624dd2f2p+11, 0x1.5a6da9fbe76c9p+11, 0x1.c23f837b4a234p+8,
        -0x1.3655560418937p+13, 0x1.28453f7ced917p+10, 0x1.69116872b020cp+11, 0x1.2165566cf41f2p+9, -0x1.e140e147ae148p+13, 0x1.f9ec6a7ef9db2p+9,
        0x1.6eb3b645a1cacp+11, 0x1.67b30f27bb2ffp+9, -0x1.f8a978d4fdf3bp+12, -0x1.767035bd512ecp+6, 0x1.6c79a1cac0831p+11, 0x1.b3436ae7d566dp+9,
        -0x1.8047eb851eb85p+13, -0x1.7a37e90ff9724p+7, 0x1.6229374bc6a7fp+11, 0x1.010d916872b02p+10, 0x1.1d087fcb923a3p+7, -0x1.6d2f2b020c49cp+10,
        0x1.4fe2147ae147bp+11, 0x1.29674bc6a7efap+10, -0x1.df33a9fbe76c9p+12, -0x1.8e68902de00d2p+9, 0x1.399b333333333p+11, 0x1.516116872b021p+10,
        -0x1.257b0a3d70a3dp+11, -0x1.601645a1cac08p+10, 0x1.2068bc6a7ef9ep+11, 0x1.78e1ba5e353f8p+10, -0x1.1431eb851eb85p+12, -0x1.25f49ba5e353fp+10,
        0x1.03f88b4395810p+11, 0x1.9ec2d0e560419p+10, -0x1.2606c49ba5e35p+12, -0x1.252d70a3d70a4p+10, 0x1.cba7be76c8b44p+10, 0x1.c2984189374bcp+10,
        -0x1.0289c4da9003fp+5, -0x1.8136353f7ced9p+10, 0x1.89f95810624ddp+10, 0x1.e393e76c8b439p+10, -0x1.cd5c0c49ba5e3p+12, -0x1.3b66ae7d566cfp+9,
        0x1.4ba6978d4fdf4p+10, 0x1.006d78d4fdf3bp+11, -0x1.4e3f439581062p+11, -0x1.21fdd2f1a9fbep+10, 0x1.090ef9db22d0ep+10, 0x1.0d5d0e5604189p+11,
        -0x1.9703333333333p+12, -0x1.118d9b3d07c85p+9, 0x1.8afb6ae7d566dp+9, 0x1.17c8000000000p+11, -0x1.290bf9db22d0ep+13, -0x1.bca1b089a0275p+6,
        0x1.02a3e0ded288dp+9, 0x1.1fbeb851eb852p+11, -0x1.7c5f89374bc6ap+12, -0x1.23208d8ec95c0p+6, 0x1.bce0ded288ce7p+7, 0x1.24d374bc6a7f0p+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.dfa60aa64c2f8p+7, 0x1.71ad5bee3d5fep+2,
        0x0.0p+0, 0x0.0p+0, 0x1.eca189374bc6ap+7, -0x1.acf8f1eec5452p-3, 0x1.7054360d2d3a2p-5, 0x1.47ae147ae147bp-12,
        -0x1.f9051eb851eb8p+9, 0x1.cf3913e81450fp+5, 0x1.05cc0cb36ca97p-3, 0x1.1eb851eb851ecp-10, -0x1.62938ef34d6a1p+8, 0x1.02d4c985f06f7p+7,
        0x1.195c63ae2541ep+0, 0x1.3d70a3d70a3d7p-7, -0x1.933b5c28f5c29p+12, 0x1.162b50b0f27bbp+9, 0x1.222157689ca19p+2, 0x1.9851eb851eb85p-5,
        -0x1.72e1f7ced9168p+12, 0x1.0826872b020c5p+10, 0x1.14d73eab367a1p+4, 0x1.e28f5c28f5c29p-3, -0x1.6c45e147ae148p+14, 0x1.3d7e666666666p+11,
        0x1.8911fb3fa6df0p+5, 0x1.ae28f7700e85dp-1, -0x1.7f85c28f5c28fp+14, 0x1.d8552f1a9fbe7p+11, 0x1.e7f6c8b439581p+6, 0x1.4e4ccee5abc0ep+1,
        -0x1.65160f5c28f5cp+15, 0x1.740283126e979p+12, 0x1.f6f13404ea4a9p+7, 0x1.b2fd71b046845p+2, -0x1.527499999999ap+15, 0x1.b7e4083126e98p+12,
        0x1.c9b4ea4a8c155p+8, 0x1.f2c7a398201cdp+3, -0x1.d967f5c28f5c3p+15, 0x1.0c6de147ae148p+13, 0x1.70974f0d844d0p+9, 0x1.f9e8fb00bcbe6p+4,
        -0x1.6293000000000p+15, 0x1.fa5947ae147aep+12, 0x1.0de46a7ef9db2p+10, 0x1.d22bd9018e758p+5, -0x1.9307f5c28f5c3p+15, 0x1.01448f5c28f5cp+13,
        0x1.6ad7ced916873p+10, 0x1.88f30941c8217p+6, -0x1.397a666666666p+15, 0x1.b2d14bc6a7efap+12, 0x1.c984395810625p+10, 0x1.34cb851eb851fp+7,
        -0x1.285be147ae148p+15, 0x1.733f1a9fbe76dp+12, 0x1.10145a1cac083p+11, 0x1.c83dbf487fcb9p+7, -0x1.f5c3ae147ae14p+14, 0x1.18229374bc6a8p+12,
        0x1.346645a1cac08p+11, 0x1.40125aee631f9p+8, -0x1.f07f5c28f5c29p+13, 0x1.3b2f0a3d70a3dp+11, 0x1.4e3872b020c4ap+11, 0x1.ad3e83e425aeep+8,
        -0x1.127e8f5c28f5cp+14, 0x1.e1d8b43958106p+10, 0x1.5e85db22d0e56p+11, 0x1.149f3eab367a1p+9, -0x1.8f2deb851eb85p+13, 0x1.ba2f9096bb98cp+9,
        0x1.6674ccccccccdp+11, 0x1.595484b5dcc64p+9, -0x1.108cb22d0e560p+13, 0x1.25c05e5f30e80p+6, 0x1.6530083126e98p+11, 0x1.a3360aa64c2f8p+9,
        -0x1.7a5999999999ap+13, -0x1.c5e8f5c28f5c3p+6, 0x1.5c6e45a1cac08p+11, 0x1.f0a85bc01a36ep+9, -0x1.6e39ff2e48e8ap+9, -0x1.4adec8b439581p+10,
        0x1.4b7d78d4fdf3bp+11, 0x1.2016560418937p+10, -0x1.e0db16872b021p+12, -0x1.80aca2339c0ecp+9, 0x1.36150624dd2f2p+11, 0x1.4799eb851eb85p+10,
        -0x1.4babdf3b645a2p+11, -0x1.55ab333333333p+10, 0x1.1d4a5e353f7cfp+11, 0x1.6eabf7ced9168p+10, -0x1.c8009374bc6a8p+11, -0x1.339d0e5604189p+10,
        0x1.0106b851eb852p+11, 0x1.94253f7ced917p+10, -0x1.4d0bef9db22d1p+11, -0x1.4127ef9db22d1p+10, 0x1.c6d6872b020c5p+10, 0x1.b78d916872b02p+10,
        -0x1.4668ed916872bp+12, -0x1.eacfdbf487fccp+9, 0x1.89dbb645a1cacp+10, 0x1.d83b645a1cac1p+10, -0x1.663ee147ae148p+11, -0x1.2b1ec8b439581p+10,
        0x1.48c072b020c4ap+10, 0x1.f5ba8f5c28f5cp+10, -0x1.c1f14fdf3b646p+11, -0x1.deee594af4f0ep+9, 0x1.0689a9fbe76c9p+10, 0x1.07835c28f5c29p+11,
        -0x1.a4ef645a1cac1p+12, -0x1.fc8119ce075f7p+8, 0x1.8ced7dbf487fdp+9, 0x1.11efe76c8b439p+11, -0x1.7ab451eb851ecp+13, 0x1.16ac2f837b4a2p+7,
        0x1.0546a7ef9db23p+9, 0x1.19f73b645a1cbp+11, -0x1.734d9db22d0e5p+12, -0x1.200223e186983p+6, 0x1.93554c985f06fp+7, 0x1.1f1ae147ae148p+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.d0d1d14e3bcd3p+5, 0x1.2713dfb0d51f8p+1,
        0x0.0p+0, 0x0.0p+0, -0x1.762ae7d566cf4p+5, 0x1.cb9c5a3e39f77p+2, 0x1.ca5d668d7dac8p-6, 0x1.47ae147ae147bp-13,
        -0x1.de2710cb295eap+7, 0x1.0ff3bb83cf2d0p+5, 0x1.573f671e1c4acp-3, 0x1.47ae147ae147bp-10, -0x1.8916978d4fdf4p+10, 0x1.21a26809d4952p+7,
        0x1.cdb8c4d80bc53p-1, 0x1.0a3d70a3d70a4p-7, -0x1.e31083126e979p+10, 0x1.6389ba5e353f8p+8, 0x1.02e5082cf52b9p+2, 0x1.71eb851eb851fp-5,
        -0x1.f559a9fbe76c9p+12, 0x1.f9cc6a7ef9db2p+9, 0x1.bb5c91d14e3bdp+3, 0x1.86b858a181c56p-3, -0x1.1305d70a3d70ap+14, 0x1.0bc916872b021p+11,
        0x1.510a7c5ac471bp+5, 0x1.6accce7a4bf68p-1, -0x1.b0ff99999999ap+14, 0x1.c1d2872b020c5p+11, 0x1.a7e4c2f837b4ap+6, 0x1.1db3311a543f2p+1,
        -0x1.a39e7ae147ae1p+14, 0x1.33050624dd2f2p+12, 0x1.be45c91d14e3cp+7, 0x1.7ce147ae147aep+2, -0x1.c672a8f5c28f6p+15, 0x1.d409d2f1a9fbep+12,
        0x1.9bfa29c779a6bp+8, 0x1.b74523f67f4dcp+3, -0x1.a3f0b851eb852p+15, 0x1.efe283126e979p+12, 0x1.563fe90ff9724p+9, 0x1.c9ac27a63736dp+4,
        -0x1.5a05a8f5c28f6p+15, 0x1.e54d916872b02p+12, 0x1.f717ced916873p+9, 0x1.ab02e33eff195p+5, -0x1.4ce2000000000p+15, 0x1.dc77916872b02p+12,
        0x1.540fbe76c8b44p+10, 0x1.6b16e04c05921p+6, -0x1.4566ae147ae14p+15, 0x1.ba3af5c28f5c3p+12, 0x1.b01c083126e98p+10, 0x1.1f0a7ef9db22dp+7,
        -0x1.48183851eb852p+15, 0x1.7febbe76c8b44p+12, 0x1.03b2b020c49bap+11, 0x1.ab458793dd97fp+7, -0x1.1ce199999999ap+14, 0x1.d8578d4fdf3b6p+11,
        0x1.27aba5e353f7dp+11, 0x1.2dc7a0f9096bcp+8, -0x1.bef5333333333p+14, 0x1.c28f0a3d70a3dp+11, 0x1.434a2d0e56042p+11, 0x1.967652bd3c361p+8,
        -0x1.f6f8f5c28f5c3p+13, 0x1.c0828f5c28f5cp+10, 0x1.561e0c49ba5e3p+11, 0x1.07c7c1bda511ap+9, -0x1.87e599999999ap+13, 0x1.b84aee631f8a1p+9,
        0x1.5db999999999ap+11, 0x1.4acc6a7ef9db2p+9, -0x1.7ca15810624ddp+12, -0x1.9b7e1da7b0b39p+5, 0x1.5ca34bc6a7efap+11, 0x1.92e5e00d1b717p+9,
        -0x1.98ff333333333p+13, 0x1.6a68beb5b2d4dp+6, 0x1.551ed916872b0p+11, 0x1.de812a3055326p+9, -0x1.b4c7ced916873p+10, -0x1.27ce872b020c5p+10,
        0x1.45e6f1a9fbe77p+11, 0x1.1649374bc6a7fp+10, -0x1.1960f5c28f5c3p+12, -0x1.e195d2f1a9fbep+9, 0x1.3135f3b645a1dp+11, 0x1.3d2f8d4fdf3b6p+10,
        -0x1.33d30e5604189p+12, -0x1.01a810624dd2fp+10, 0x1.1a585a1cac083p+11, 0x1.63a2e147ae148p+10, -0x1.1fd6f5c28f5c3p+12, -0x1.1d93c6a7ef9dbp+10,
        0x1.ffa6666666666p+10, 0x1.88ead0e560419p+10, -0x1.f63e147ae147bp+10, -0x1.56d1cac083127p+10, 0x1.c3d7ced916873p+10, 0x1.ac2cac083126fp+10,
        -0x1.fade7ef9db22dp+11, -0x1.0a116872b020cp+10, 0x1.866e24dd2f1aap+10, 0x1.cc920c49ba5e3p+10, -0x1.05a7d2f1a9fbep+12, -0x1.fb6df3b645a1dp+9,
        0x1.47b0e56041893p+10, 0x1.e9cf3b645a1cbp+10, -0x1.1b85eb851eb85p+12, -0x1.c186147ae147bp+9, 0x1.060dc28f5c28fp+10, 0x1.01922d0e56042p+11,
        -0x1.27cee56041893p+12, -0x1.74936ae7d566dp+9, 0x1.860cdd2f1a9fcp+9, 0x1.0bf2f9db22d0ep+11, -0x1.8200b851eb852p+13, 0x1.b2d1c432ca57ap+7,
        0x1.027f2b020c49cp+9, 0x1.13c353f7ced91p+11, -0x1.80af333333333p+12, -0x1.ae8fa58f7121bp+5, 0x1.995b8bac710cbp+7, 0x1.18e67ef9db22dp+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.a96068db8bac7p+7, 0x1.614d37c1376d5p+2,
        0x0.0p+0, 0x0.0p+0, 0x1.f970f27bb2fecp+6, 0x1.18daa92e62132p+1, 0x1.8417c771ef05bp-5, 0x1.47ae147ae147bp-12,
        -0x1.e298dcdb37c9ap+3, 0x1.54bc0c1fc8f32p+4, 0x1.1ea15b2efabf5p-3, 0x1.47ae147ae147bp-10, -0x1.c2e96bb98c7e3p+9, 0x1.b759e83e425afp+6,
        0x1.531b6fc80ef7fp-1, 0x1.999999999999ap-8, -0x1.b618ac083126fp+11, 0x1.742e353f7ced9p+8, 0x1.9c17c1bda511ap+1, 0x1.1d70a3d70a3d7p-5,
        -0x1.8918189374bc7p+12, 0x1.b41caf4f0d845p+9, 0x1.8bed1394317adp+3, 0x1.528f5c28f5c29p-3, -0x1.ceb07ae147ae1p+13, 0x1.de7b95810624ep+10,
        0x1.2abb98c7e2824p+5, 0x1.3ee147ae147aep-1, -0x1.7ed2a3d70a3d7p+14, 0x1.a2e0ac083126fp+11, 0x1.7dc927913e814p+6, 0x1.fc28f5c28f5c3p+0,
        -0x1.2097000000000p+15, 0x1.3db30624dd2f2p+12, 0x1.9ccc3c9eecbfbp+7, 0x1.590ccbc05d52cp+2, -0x1.548047ae147aep+15, 0x1.96084189374bcp+12,
        0x1.821e219652bd4p+8, 0x1.9743d46b26bf8p+3, -0x1.61f470a3d70a4p+15, 0x1.d042bc6a7ef9ep+12, 0x1.3e57a43fe5c92p+9, 0x1.a8247ecfe9b7cp+4,
        -0x1.71d3570a3d70ap+15, 0x1.f1ca8b4395810p+12, 0x1.db11b71758e22p+9, 0x1.8d97acc4ef88cp+5, -0x1.a38d8f5c28f5cp+15, 0x1.f9a024dd2f1aap+12,
        0x1.46f2e147ae148p+10, 0x1.55d35d249e450p+6, -0x1.037bae147ae14p+15, 0x1.90b610624dd2fp+12, 0x1.a16e666666666p+10, 0x1.1117a786c2268p+7,
        -0x1.1c810a3d70a3dp+15, 0x1.6fcf916872b02p+12, 0x1.f500624dd2f1bp+10, 0x1.981d2f1a9fbe7p+7, -0x1.8ce3eb851eb85p+14, 0x1.0cc72f1a9fbe7p+12,
        0x1.1f275c28f5c29p+11, 0x1.214346dc5d639p+8, -0x1.af5999999999ap+14, 0x1.b248e56041893p+11, 0x1.3b82147ae147bp+11, 0x1.8778e219652bdp+8,
        -0x1.f7077ced91687p+12, 0x1.55a0a3d70a3d7p+10, 0x1.4da12f1a9fbe7p+11, 0x1.fd989a0275254p+8, -0x1.3d1db851eb852p+14, 0x1.9533333333333p+10,
        0x1.5714624dd2f1bp+11, 0x1.4022d77318fc5p+9, -0x1.ef8fc6a7ef9dbp+11, -0x1.b65923a29c77ap+7, 0x1.57d4ac083126fp+11, 0x1.87527525460aap+9,
        -0x1.59a4b851eb852p+13, 0x1.fcd64d7f0ed3ep+4, 0x1.5066b020c49bap+11, 0x1.d1cd1eb851eb8p+9, -0x1.2235ef9db22d1p+12, -0x1.aab147ae147aep+9,
        0x1.42e3f7ced9168p+11, 0x1.0f6f9db22d0e5p+10, -0x1.1b5a24dd2f1aap+12, -0x1.eb75810624dd3p+9, 0x1.2f28e56041893p+11, 0x1.361bd70a3d70ap+10,
        -0x1.800b26e978d50p+12, -0x1.e274e703afb7fp+9, 0x1.17ec10624dd2fp+11, 0x1.5c44ccccccccdp+10, 0x1.93d25e353f7cfp+10, -0x1.a1c872b020c4ap+10,
        0x1.f8b9cac083127p+10, 0x1.8131ba5e353f8p+10, -0x1.28a5000000000p+13, -0x1.00e119ce075f7p+9, 0x1.c25da1cac0831p+10, 0x1.a3d8c49ba5e35p+10,
        -0x1.e65604189374cp+8, -0x1.840851eb851ecp+10, 0x1.84d6a7ef9db23p+10, 0x1.c48be76c8b439p+10, -0x1.0363f7ced9168p+12, -0x1.de790624dd2f2p+9,
        0x1.43d7ced916873p+10, 0x1.e154dd2f1a9fcp+10, -0x1.a107f7ced9168p+11, -0x1.e350ff9724745p+9, 0x1.04db851eb851fp+10, 0x1.fa728f5c28f5cp+10,
        -0x1.170022d0e5604p+13, -0x1.1adb0f27bb2ffp+8, 0x1.8beb439581062p+9, 0x1.0796666666666p+11, -0x1.162aced916873p+13, -0x1.c025d63886595p+7,
        0x1.f9486594af4f1p+8, 0x1.0f9d810624dd3p+11, -0x1.852fa9fbe76c9p+12, -0x1.776646f156191p+4, 0x1.9b65bc01a36e3p+7, 0x1.147c3126e978dp+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.7f1aee631f8a1p+7, 0x1.d7707182235b5p+2, 0x0.0p+0, 0x0.0p+0,
        0x1.ed11cc100e6b0p+5, 0x1.815604189374cp+3, 0x1.79e38bab1973cp-4, 0x1.47ae147ae147bp-11, -0x1.52a6666666666p+9, 0x1.3bdf0ed3d859dp+6,
        0x1.ae3934d4f3e2cp-2, 0x1.eb851eb851eb8p-9, -0x1.942395810624ep+10, 0x1.07eb8bac710cbp+8, 0x1.1ee5de15ca6cap+1, 0x1.8000000000000p-6,
        -0x1.4b2547ae147aep+13, 0x1.cd9e425aee632p+9, 0x1.2c5b5b70691eap+3, 0x1.e666666666666p-4, -0x1.12ba8b4395810p+13, 0x1.7706d916872b0p+10,
        0x1.00e4840e1719fp+5, 0x1.07eb86cc377b9p-1, -0x1.5c0be147ae148p+14, 0x1.76e32b020c49cp+11, 0x1.43ac49ba5e354p+6, 0x1.a9147f1305964p+0,
        -0x1.e63128f5c28f6p+14, 0x1.1c4d020c49ba6p+12, 0x1.6773d07c84b5ep+7, 0x1.26e3d5fdcdf6ap+2, -0x1.71d8800000000p+15, 0x1.8a90c083126e9p+12,
        0x1.57e0f27bb2fecp+8, 0x1.628cd20afa2f0p+3, -0x1.01e96b851eb85p+15, 0x1.986de353f7ceep+12, 0x1.208e52bd3c361p+9, 0x1.78ff583a53b8ep+4,
        -0x1.ad86a3d70a3d7p+15, 0x1.f8d78d4fdf3b6p+12, 0x1.b2cfced916873p+9, 0x1.64de646f15619p+5, -0x1.2060fae147ae1p+15, 0x1.ba36353f7ced9p+12,
        0x1.2f0c28f5c28f6p+10, 0x1.36fc52e72da12p+6, -0x1.625a47ae147aep+15, 0x1.bbe9439581062p+12, 0x1.86b6147ae147bp+10, 0x1.f472b020c49bap+6,
        -0x1.ef3728f5c28f6p+14, 0x1.572cd0e560419p+12, 0x1.dad1eb851eb85p+10, 0x1.7a244d013a92ap+7, -0x1.0e07333333333p+14, 0x1.edae872b020c5p+11,
        0x1.10eb020c49ba6p+11, 0x1.0ddc36113404fp+8, -0x1.222aa3d70a3d7p+15, 0x1.0bdd9db22d0e5p+12, 0x1.2ef589374bc6ap+11, 0x1.6f448e8a71de7p+8,
        -0x1.45f05a1cac083p+12, 0x1.27db53f7ced91p+10, 0x1.42f820c49ba5ep+11, 0x1.e1a5e353f7ceep+8, -0x1.2327eb851eb85p+14, 0x1.967676c8b4396p+10,
        0x1.4cad374bc6a7fp+11, 0x1.300e703afb7e9p+9, -0x1.90631eb851eb8p+12, 0x1.382297396d091p+6, 0x1.4f221cac08312p+11, 0x1.7539d7dbf4880p+9,
        -0x1.632347ae147aep+13, 0x1.361cd0bb6ed67p+6, 0x1.4907be76c8b44p+11, 0x1.be0c8e8a71de7p+9, -0x1.ffd0e56041893p+10, -0x1.f56a5e353f7cfp+9,
        0x1.3bcca3d70a3d7p+11, 0x1.04ba5e353f7cfp+10, -0x1.868bdf3b645a2p+12, -0x1.6b31b3d07c84bp+9, 0x1.297526e978d50p+11, 0x1.2a8999999999ap+10,
        -0x1.571c353f7ced9p+12, -0x1.ead15182a9931p+9, 0x1.13aaf1a9fbe77p+11, 0x1.501ba5e353f7dp+10, -0x1.d31930be0ded3p+6, -0x1.73aba5e353f7dp+10,
        0x1.f1f90624dd2f2p+10, 0x1.747b126e978d5p+10, -0x1.873dcac083127p+12, -0x1.95aba5e353f7dp+9, 0x1.bb72f1a9fbe77p+10, 0x1.96b83126e978dp+10,
        -0x1.57aba5e353f7dp+10, -0x1.4f83851eb851fp+10, 0x1.80c374bc6a7f0p+10, 0x1.b6d0e56041893p+10, -0x1.3c00560418937p+12, -0x1.a1b2027525461p+9,
        0x1.43e7be76c8b44p+10, 0x1.d37f5c28f5c29p+10, -0x1.1b9c20c49ba5ep+12, -0x1.b78c083126e98p+9, 0x1.052fef9db22d1p+10, 0x1.ecb3020c49ba6p+10,
        -0x1.a32f99999999ap+12, -0x1.1373da5119ce0p+9, 0x1.8613f141205bcp+9, 0x1.00b570a3d70a4p+11, -0x1.3f0bae147ae14p+13, -0x1.5dcbdba0a5269p+5,
        0x1.f5a9db22d0e56p+8, 0x1.0888b43958106p+11, -0x1.84d0b43958106p+12, -0x1.3d3d66277c45dp+4, 0x1.8f978d4fdf3b6p+7, 0x1.0d6c189374bc7p+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.2ad9fa97e132bp+6, 0x1.ba1d084e831adp+1, 0x0.0p+0, 0x0.0p+0,
        -0x1.9c2398201cd60p+5, 0x1.5c797cc39ffd6p+3, 0x1.8e4db61651fbfp-5, 0x1.47ae147ae147bp-12, -0x1.15b52bd3c3611p+9, 0x1.d444577d95571p+5,
        0x1.2e86b23648917p-2, 0x1.47ae147ae147bp-9, -0x1.5e68624dd2f1bp+10, 0x1.7be04ea4a8c15p+7, 0x1.9d17720c8cd64p+0, 0x1.11eb851eb851fp-6,
        -0x1.cba051eb851ecp+11, 0x1.0d16f69446738p+9, 0x1.a4e0f7fcfc3f8p+2, 0x1.599999999999ap-4, -0x1.616a666666666p+13, 0x1.51d189374bc6ap+10,
        0x1.62c9129888f86p+4, 0x1.6570a3d70a3d7p-2, -0x1.f744ccccccccdp+13, 0x1.29df3b645a1cbp+11, 0x1.f1a1b5c7cd899p+5, 0x1.38ccccccccccdp+0,
        -0x1.f14ef5c28f5c3p+14, 0x1.fa59db22d0e56p+11, 0x1.1df22d0e56042p+7, 0x1.c46b8305d95ddp+1, -0x1.9fd58f5c28f5cp+14, 0x1.32f6b43958106p+12,
        0x1.1a178d4fdf3b6p+8, 0x1.1aab862b27cbfp+3, -0x1.6df8000000000p+15, 0x1.a56595810624ep+12, 0x1.e48e560418937p+8, 0x1.31c0053e2d624p+4,
        -0x1.19d36b851eb85p+15, 0x1.a369e76c8b439p+12, 0x1.7988a3d70a3d7p+9, 0x1.2adf0c34c1a8bp+5, -0x1.44979eb851eb8p+15, 0x1.bf0cf5c28f5c3p+12,
        0x1.0adb74bc6a7f0p+10, 0x1.08c11dbca9692p+6, -0x1.4876570a3d70ap+15, 0x1.a765374bc6a7fp+12, 0x1.5fe4189374bc7p+10, 0x1.b26353f7ced91p+6,
        -0x1.cbb7b851eb852p+14, 0x1.4eb9020c49ba6p+12, 0x1.b151374bc6a7fp+10, 0x1.4d48a71de69adp+7, -0x1.698c28f5c28f6p+14, 0x1.0b893b645a1cbp+12,
        0x1.f84b851eb851fp+10, 0x1.e1bbe76c8b439p+7, -0x1.74c4ccccccccdp+14, 0x1.b81a3d70a3d71p+11, 0x1.19ca3d70a3d71p+11, 0x1.4b71cac083127p+8,
        -0x1.d8e0b851eb852p+13, 0x1.081e978d4fdf4p+11, 0x1.2f488b4395810p+11, 0x1.b5dd288ce703bp+8, -0x1.1d302f1a9fbe7p+13, 0x1.167b22d0e5604p+10,
        0x1.3b9010624dd2fp+11, 0x1.16e648e8a71dep+9, -0x1.eb14666666666p+13, 0x1.016d4fdf3b646p+10, 0x1.40d75c28f5c29p+11, 0x1.588648e8a71dep+9,
        -0x1.c4670a3d70a3dp+12, -0x1.b95da5119ce07p+7, 0x1.3d51916872b02p+11, 0x1.9ee2d0e560419p+9, -0x1.8b1f53f7ced91p+11, -0x1.84072b020c49cp+9,
        0x1.30f90624dd2f2p+11, 0x1.e779a02752546p+9, -0x1.5e273b645a1cbp+12, -0x1.592474538ef35p+9, 0x1.2089d2f1a9fbep+11, 0x1.185d2f1a9fbe7p+10,
        -0x1.bc250624dd2f2p+11, -0x1.fb3d4fdf3b646p+9, 0x1.0c5dc28f5c28fp+11, 0x1.3cdad0e560419p+10, -0x1.16d153f7ced91p+12, -0x1.ed27212d77319p+9,
        0x1.e9222d0e56042p+10, 0x1.60574bc6a7efap+10, -0x1.22d9e353f7ceep+11, -0x1.2e548b4395810p+10, 0x1.b3925e353f7cfp+10, 0x1.822e45a1cac08p+10,
        -0x1.0273a9fbe76c9p+12, -0x1.e5a25e353f7cfp+9, 0x1.7af74bc6a7efap+10, 0x1.a18810624dd2fp+10, -0x1.ef711eb851eb8p+11, -0x1.e7905bc01a36ep+9,
        0x1.3f9645a1cac08p+10, 0x1.bdfc7ae147ae1p+10, -0x1.c0d170a3d70a4p+11, -0x1.d1de00d1b7176p+9, 0x1.00d6872b020c5p+10, 0x1.d6bcac083126fp+10,
        -0x1.e8899db22d0e5p+12, -0x1.8225a858793dep+8, 0x1.83f65fd8adabap+9, 0x1.eb2189374bc6ap+10, -0x1.13c478d4fdf3bp+13, -0x1.7f3bc01a36e2fp+7,
        0x1.f32a8c154c986p+8, 0x1.fad0d4fdf3b64p+10, -0x1.7734666666666p+12, -0x1.6e27ab7564303p+5, 0x1.a04809d495183p+7, 0x1.0240395810625p+11,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.c20beb5b2d4d4p+5, 0x1.eebd3c3611340p+0, 0x0.0p+0, 0x0.0p+0,
        0x1.00995feda6613p+6, 0x1.79074213a0c6bp+0, 0x1.69ab3f5e64ba4p-6, 0x1.47ae147ae147bp-13, -0x1.24489a0275254p+8, 0x1.bc6555c52e72ep+4,
        0x1.6a20a5670242ap-4, 0x1.999999999999ap-11, -0x1.996fdf3b645a2p+9, 0x1.a7d999999999ap+6, 0x1.64c51116a8b8fp-1, 0x1.b851eb851eb85p-8,
        -0x1.692f9db22d0e5p+11, 0x1.5e0ce075f6fd2p+8, 0x1.b8012599ed7c7p+1, 0x1.50a3d70a3d70ap-5, -0x1.a5c7ae147ae14p+12, 0x1.ac1820c49ba5ep+9,
        0x1.a3acd9e83e426p+3, 0x1.90a3d70a3d70ap-3, -0x1.293c5e353f7cfp+13, 0x1.92c6147ae147bp+10, 0x1.37b381d7dbf48p+5, 0x1.77851eb851eb8p-1,
        -0x1.65d0d70a3d70ap+14, 0x1.7f5178d4fdf3bp+11, 0x1.7e1527e521577p+6, 0x1.1f384fd2a62aap+1, -0x1.b8d370a3d70a4p+14, 0x1.09bbba5e353f8p+12,
        0x1.95c4c2f837b4ap+7, 0x1.7dee136e71cdap+2, -0x1.c73da3d70a3d7p+14, 0x1.453b439581062p+12, 0x1.6f82fec56d5d0p+8, 0x1.b608ede54b48dp+3,
        -0x1.3c476147ae148p+15, 0x1.8e40b43958106p+12, 0x1.28bc04ea4a8c1p+9, 0x1.bc0995aaf78ffp+4, -0x1.152c9eb851eb8p+15, 0x1.876970a3d70a4p+12,
        0x1.b407525460aa6p+9, 0x1.98dae3e6c4c59p+5, -0x1.f6e77ae147ae1p+14, 0x1.721974bc6a7f0p+12, 0x1.253a2d0e56042p+10, 0x1.58acccccccccdp+6,
        -0x1.8319147ae147bp+14, 0x1.40190624dd2f2p+12, 0x1.70eb851eb851fp+10, 0x1.0e139c0ebedfap+7, -0x1.c022e147ae148p+14, 0x1.28ad1eb851eb8p+12,
        0x1.b8a77ced91687p+10, 0x1.8e379a6b50b0fp+7, -0x1.122228f5c28f6p+14, 0x1.9852f1a9fbe77p+11, 0x1.f665d2f1a9fbep+10, 0x1.176779a6b50b1p+8,
        -0x1.2afc3d70a3d71p+14, 0x1.4bfb53f7ced91p+11, 0x1.12a07ae147ae1p+11, 0x1.76de90ff97247p+8, -0x1.384245a1cac08p+13, 0x1.4a2e353f7ced9p+10,
        0x1.21f62d0e56042p+11, 0x1.e495fd8adab9fp+8, -0x1.bb94666666666p+13, 0x1.098e353f7ced9p+10, 0x1.2909a9fbe76c9p+11, 0x1.2ee06c226809dp+9,
        -0x1.50d5a9fbe76c9p+11, -0x1.2e5f7ced91687p+8, 0x1.27a8fdf3b645ap+11, 0x1.703594af4f0d8p+9, -0x1.1f0cb645a1cacp+13, -0x1.03caff6d33094p+3,
        0x1.1fde5e353f7cfp+11, 0x1.b413a29c779a7p+9, -0x1.63ed16872b021p+11, -0x1.a63ad42c3c9efp+9, 0x1.12b10624dd2f2p+11, 0x1.f9ded916872b0p+9,
        -0x1.7b64a3d70a3d7p+11, -0x1.b6c88ce703afbp+9, 0x1.0065604189375p+11, 0x1.1fa5e353f7ceep+10, -0x1.59d96872b020cp+12, -0x1.714690ff97247p+9,
        0x1.d7c0f5c28f5c3p+10, 0x1.41b083126e979p+10, -0x1.bdbfef9db22d1p+11, -0x1.0439fbe76c8b4p+10, 0x1.a6f26e978d4fep+10, 0x1.627d604189375p+10,
        -0x1.22eb1a9fbe76dp+11, -0x1.19b4083126e98p+10, 0x1.6f55b22d0e560p+10, 0x1.80fb126e978d5p+10, -0x1.e845a1cac0831p+11, -0x1.b964d9e83e426p+9,
        0x1.36822d0e56042p+10, 0x1.9c7b333333333p+10, -0x1.84ddced916873p+12, -0x1.3b83c6a7ef9dbp+9, 0x1.f7f89374bc6a8p+9, 0x1.b4a3020c49ba6p+10,
        -0x1.8542560418937p+11, -0x1.c0c514e3bcd36p+9, 0x1.75ba9fbe76c8bp+9, 0x1.c8bae147ae148p+10, -0x1.72a6666666666p+13, 0x1.e18cbfb15b574p+7,
        0x1.f242339c0ebeep+8, 0x1.d797be76c8b44p+10, -0x1.8fa010624dd2fp+12, -0x1.0dd7e670e2c13p+4, 0x1.99431f8a0902ep+7, 0x1.e1948b4395810p+10,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.0f12fec56d5d0p+7, 0x1.1ff7403dddb12p+3,
        0x0.0p+0, 0x0.0p+0, -0x1.5ad374bc6a7f0p+8, 0x1.404a32f44912ap+5, 0x1.61f0a87427f01p-3, 0x1.70a3d70a3d70ap-10,
        -0x1.9ee22d0e56042p+10, 0x1.41486594af4f1p+7, 0x1.2e20685553ef7p+0, 0x1.a3d70a3d70a3dp-7, -0x1.00b00346dc5d6p+9, 0x1.3e3c84b5dcc64p+8,
        0x1.53afe1da7b0b4p+2, 0x1.328f5c28f5c29p-4, -0x1.467ea3d70a3d7p+13, 0x1.1b0d810624dd3p+10, 0x1.13aedbb59ddc2p+4, 0x1.319999999999ap-2,
        -0x1.813199999999ap+13, 0x1.c46178d4fdf3bp+10, 0x1.9d231a4bdba0ap+5, 0x1.19c28f5c28f5cp+0, -0x1.d27fd70a3d70ap+13, 0x1.538b1a9fbe76dp+11,
        0x1.d41ff2e48e8a7p+6, 0x1.99c28f5c28f5cp+1, -0x1.8821a3d70a3d7p+14, 0x1.f85126e978d50p+11, 0x1.c927c84b5dcc6p+7, 0x1.f70a3d70a3d71p+2,
        -0x1.ea9fae147ae14p+14, 0x1.3481cac083127p+12, 0x1.8da16872b020cp+8, 0x1.1187a8d64d7f1p+4, -0x1.375d5c28f5c29p+14, 0x1.29061cac08312p+12,
        0x1.32a9b71758e22p+9, 0x1.0a10a67620ee9p+5, -0x1.17f74cccccccdp+15, 0x1.665a9374bc6a8p+12, 0x1.b0aea4a8c154dp+9, 0x1.d404284dfce31p+5,
        -0x1.235a51eb851ecp+14, 0x1.16f1439581062p+12, 0x1.1d029fbe76c8bp+10, 0x1.7f1d70a3d70a4p+6, -0x1.b692ccccccccdp+14, 0x1.2145645a1cac1p+12,
        0x1.5ee5c28f5c28fp+10, 0x1.24294467381d8p+7, -0x1.7ea4000000000p+13, 0x1.77ef020c49ba6p+11, 0x1.9af6560418937p+10, 0x1.a642b6ae7d567p+7,
        -0x1.1f10d70a3d70ap+14, 0x1.69fee978d4fdfp+11, 0x1.cc0a1cac08312p+10, 0x1.2217ae147ae14p+8, -0x1.981beb851eb85p+13, 0x1.c5773b645a1cbp+10,
        0x1.f1cf2b020c49cp+10, 0x1.7f47f62b6ae7dp+8, -0x1.f3bc9ba5e353fp+12, 0x1.c2fe2b6ae7d56p+9, 0x1.0347439581062p+11, 0x1.e87a29c779a6bp+8,
        -0x1.45223126e978dp+12, 0x1.4943eab367a10p+8, 0x1.06a624dd2f1aap+11, 0x1.2d9631f8a0903p+9, -0x1.35376a7ef9db2p+13, 0x1.5d122d0e56042p+8,
        0x1.04dae978d4fdfp+11, 0x1.6a9beab367a10p+9, -0x1.043a5e353f7cfp+11, -0x1.49358e219652cp+9, 0x1.f85570a3d70a4p+10, 0x1.aa586f6944674p+9,
        -0x1.6790c083126e9p+12, -0x1.bd87e28240b78p+8, 0x1.dc3e978d4fdf4p+10, 0x1.ea665fd8adabap+9, -0x1.3e9374bc6a7f0p+11, -0x1.c360f9096bb99p+9,
        0x1.b869cac083127p+10, 0x1.1503851eb851fp+10, -0x1.1f1bef9db22d1p+12, -0x1.760bc9eecbfb1p+9, 0x1.8d79db22d0e56p+10, 0x1.339ad0e560419p+10,
        -0x1.17abf7ced9168p+11, -0x1.0113126e978d5p+10, 0x1.5c8eb851eb852p+10, 0x1.50751eb851eb8p+10, -0x1.134b5c28f5c29p+12, -0x1.796532617c1bep+9,
        0x1.28252f1a9fbe7p+10, 0x1.6a9d70a3d70a4p+10, -0x1.8713439581062p+11, -0x1.b25dfa43fe5c9p+9, 0x1.e0b8aa64c2f83p+9, 0x1.81b4ccccccccdp+10,
        -0x1.cc4ed916872b0p+12, -0x1.4f9425aee6320p+8, 0x1.6e1dab9f559b4p+9, 0x1.94d6d916872b0p+10, -0x1.250eba5e353f8p+13, -0x1.215d590c0ad04p+6,
        0x1.dcbe83e425aeep+8, 0x1.a3b4bc6a7ef9ep+10, -0x1.7dac872b020c5p+12, -0x1.3e68448cf7caap+1, 0x1.8255dcc63f141p+7, 0x1.acffced916873p+10,
    },
    {
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.1bb34dd2f1aa0p+13, 0x1.1cba6b50b0f28p+6, 0x0.0p+0, 0x0.0p+0,
        0x1.2322395810625p+12, -0x1.2614b9cb6848cp+4, 0x1.362ad7441f13cp-3, 0x1.11110febdd12bp-11, -0x1.8bd747ae147aep+13, 0x1.bcb89374bc6a8p+7,
        0x1.2383997d1427dp-2, 0x1.55554f9b515d5p-10, 0x1.500ac49ba5e35p+12, 0x1.f9977318fc505p+6, 0x1.95c347e8ccdd9p+0, 0x1.0000000000000p-7,
        -0x1.88f61cac08312p+12, 0x1.3b8c49ba5e354p+9, 0x1.04817fc7607c4p+2, 0x1.aeeeeb5aac73ep-6, -0x1.545570a3d70a4p+13, 0x1.87a624dd2f1aap+10,
        0x1.a15696e58a32fp+3, 0x1.8ddddec2ee7cap-4, -0x1.b3d1e66666666p+15, 0x1.0b344dd2f1aa0p+12, 0x1.3d70f7b9e0610p+5, 0x1.66aaa98c55e44p-2,
        -0x1.33960f5c28f5cp+16, 0x1.f69ca3d70a3d7p+12, 0x1.c38a57a786c22p+6, 0x1.37443d46b26c0p+0, -0x1.29a7ccccccccdp+17, 0x1.cfc4a3d70a3d7p+13,
        0x1.144a4a8c154cap+8, 0x1.dadddf43c7d5fp+1, -0x1.f11ed9999999ap+17, 0x1.70fe3d70a3d71p+14, 0x1.2dcf2474538efp+9, 0x1.43ccccccccccdp+3,
        -0x1.1f380cccccccdp+18, 0x1.df13ae147ae14p+14, 0x1.220d604189375p+10, 0x1.8987746887a8dp+4, -0x1.60c86cccccccdp+18, 0x1.21c4d70a3d70ap+15,
        0x1.ec51a9fbe76c9p+10, 0x1.a8e6666666666p+5, -0x1.1378000000000p+18, 0x1.2037c7ae147aep+15, 0x1.7821916872b02p+11, 0x1.9dc72b020c49cp+6,
        -0x1.746e79999999ap+18, 0x1.3aabdc28f5c29p+15, 0x1.0750978d4fdf4p+12, 0x1.6ec594af4f0d8p+7, -0x1.384c466666666p+18, 0x1.0ac6d70a3d70ap+15,
        0x1.56d0624dd2f1bp+12, 0x1.2ded42c3c9eedp+8, -0x1.77b8e66666666p+17, 0x1.801a28f5c28f6p+14, 0x1.9d7824dd2f1aap+12, 0x1.cf3810624dd2fp+8,
        -0x1.95dd59999999ap+17, 0x1.451cf5c28f5c3p+14, 0x1.d7cfae147ae14p+12, 0x1.4de020c49ba5ep+9, -0x1.09be8cccccccdp+17, 0x1.883ab851eb852p+13,
        0x1.018089374bc6ap+13, 0x1.c9f954c985f07p+9, -0x1.06def851eb852p+16, 0x1.682f020c49ba6p+12, 0x1.0d74f9db22d0ep+13, 0x1.2c85c28f5c28fp+10,
        -0x1.82b9b5c28f5c3p+16, 0x1.266d53f7ced91p+12, 0x1.12376a7ef9db2p+13, 0x1.7be916872b021p+10, -0x1.27f051eb851ecp+15, -0x1.31da6e978d4fep+10,
        0x1.0f8899999999ap+13, 0x1.d208b43958106p+10, -0x1.d5db70a3d70a4p+14, -0x1.4e55374bc6a7fp+11, 0x1.060df3b645a1dp+13, 0x1.1605e353f7ceep+11,
        -0x1.c68570a3d70a4p+13, -0x1.03571eb851eb8p+12, 0x1.f1a3cac083127p+12, 0x1.442e5e353f7cfp+11, -0x1.02d8a8f5c28f6p+15, -0x1.971126e978d50p+11,
        0x1.d25f95810624ep+12, 0x1.72a970a3d70a4p+11, -0x1.33b8000000000p+11, -0x1.6236bc6a7ef9ep+12, 0x1.ad1fcac083127p+12, 0x1.a0e55810624ddp+11,
        -0x1.6e3b5810624ddp+12, -0x1.2d23cac083127p+12, 0x1.850c3d70a3d71p+12, 0x1.cd9d70a3d70a4p+11, -0x1.5c2dae147ae14p+13, -0x1.fafdba5e353f8p+11,
        0x1.5e63fbe76c8b4p+12, 0x1.f89a76c8b4396p+11, -0x1.d6729b280f12cp+4, -0x1.1f77c6a7ef9dbp+12, 0x1.374428f5c28f6p+12, 0x1.10bf5810624ddp+12,
        -0x1.000295810624ep+13, -0x1.a09451eb851ecp+11, 0x1.11c54bc6a7efap+12, 0x1.23d01cac08312p+12, -0x1.06ee219652bd4p+7, -0x1.cd54ccccccccdp+11,
        0x1.db8da1cac0831p+11, 0x1.3584f5c28f5c3p+12, -0x1.234b8d4fdf3b6p+13, -0x1.26706a7ef9db2p+11, 0x1.9830ccccccccdp+11, 0x1.4596bc6a7ef9ep+12,
        -0x1.0e3c72b020c4ap+12, -0x1.4d1aa7ef9db23p+11, 0x1.5682353f7ced9p+11, 0x1.541b47ae147aep+12, -0x1.f7ce45a1cac08p+11, -0x1.1b933b645a1cbp+11,
        0x1.1631fbe76c8b4p+11, 0x1.60b2e147ae148p+12, -0x1.e1d87ae147ae1p+12, -0x1.7f11374bc6a7fp+10, 0x1.b66b645a1cac1p+10, 0x1.6b52f1a9fbe77p+12,
        -0x1.35dbf7ced9168p+13, -0x1.0e4e353f7ced9p+10, 0x1.444fae147ae14p+10, 0x1.73fc6e978d4fep+12, -0x1.2bbff5c28f5c3p+14, 0x1.4a0786c22680ap+7,
        0x1.a1d7ef9db22d1p+9, 0x1.7a770624dd2f2p+12, -0x1.1ef4fbe76c8b4p+13, -0x1.10b0f27bb2fecp+7, 0x1.3cd7a786c2268p+8, 0x1.7e8d1eb851eb8p+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.ea1a300000000p+20, 0x1.e0222d0e56042p+10, 0x0.0p+0, 0x0.0p+0, 0x1.b57becccccccdp+18, -0x1.614b2617c1bdap+9,
        0x0.0p+0, 0x1.1111135b790dep-12, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.83d2051eb851fp+15, 0x1.4605d63886595p+7, 0x0.0p+0, 0x0.0p+0, 0x1.4929d70a3d70ap+14, -0x1.703950331e3a8p+6,
        0x0.0p+0, 0x1.1111135b790dep-12, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.97f2f5c28f5c3p+13, 0x1.092ab367a0f91p+7, 0x0.0p+0, 0x0.0p+0, 0x1.d1f010624dd2fp+12, -0x1.ddbd07c84b5ddp+4,
        0x1.894c0ecc4b9d9p-2, 0x1.999999999999ap-10, -0x1.4129000000000p+14, 0x1.c28a36e2eb1c4p+8, 0x1.8afb19e731d2ep-1, 0x1.1111127f920f1p-8,
        0x1.5396000000000p+13, 0x1.17c4dd2f1a9fcp+8, 0x1.0334d26fa3fcdp+2, 0x1.888884f4460d8p-6, -0x1.24bc3d70a3d71p+14, 0x1.89c28f5c28f5cp+10,
        0x1.568adab9f559bp+3, 0x1.4aaaab8fbb497p-4, -0x1.5210e66666666p+15, 0x1.db2010624dd2fp+11, 0x1.1b47304039abfp+5, 0x1.39555673aa1bcp-2,
        -0x1.aed1666666666p+16, 0x1.0190d2f1a9fbep+13, 0x1.9af4395810625p+6, 0x1.15ccc89b0ee4ap+0, -0x1.2aa96e147ae14p+16, 0x1.7cbdd70a3d70ap+13,
        0x1.0080f27bb2fecp+8, 0x1.b6332f01754b0p+1, -0x1.2e4b79999999ap+18, 0x1.7a76eb851eb85p+14, 0x1.15179a6b50b0fp+9, 0x1.27a4441787054p+3,
        -0x1.74ab0cccccccdp+17, 0x1.a20b5c28f5c29p+14, 0x1.1023851eb851fp+10, 0x1.6ddaaf78feef6p+4, -0x1.803e933333333p+18, 0x1.2a8a051eb851fp+15,
        0x1.d01cdd2f1a9fcp+10, 0x1.8bb4cc2507208p+5, -0x1.4b25d33333333p+18, 0x1.2b8d0a3d70a3dp+15, 0x1.6adfced916873p+11, 0x1.870fba8826aa9p+6,
        -0x1.4e02a66666666p+18, 0x1.2821ccccccccdp+15, 0x1.ff2753f7ced91p+11, 0x1.5f00aa64c2f83p+7, -0x1.066599999999ap+18, 0x1.f88470a3d70a4p+14,
        0x1.4c336872b020cp+12, 0x1.224367a0f9097p+8, -0x1.f4e2e66666666p+17, 0x1.ae7ae147ae148p+14, 0x1.9357b645a1cacp+12, 0x1.bec096bb98c7ep+8,
        -0x1.26cb666666666p+17, 0x1.1d4fa3d70a3d7p+14, 0x1.ce7aa7ef9db23p+12, 0x1.43cad42c3c9efp+9, -0x1.3e62000000000p+17, 0x1.c630b851eb852p+13,
        0x1.fa1045a1cac08p+12, 0x1.bd323a29c779ap+9, -0x1.84b5947ae147bp+16, 0x1.bc0ef1a9fbe77p+12, 0x1.0a4be76c8b439p+13, 0x1.253c395810625p+10,
        -0x1.c8b87ae147ae1p+14, 0x1.007851eb851ecp+10, 0x1.0e1e4dd2f1aa0p+13, 0x1.73c3020c49ba6p+10, -0x1.4f609eb851eb8p+16, 0x1.2e5010624dd2fp+11,
        0x1.0c6f1cac08312p+13, 0x1.c83cbc6a7ef9ep+10, -0x1.f866f5c28f5c3p+13, -0x1.c6f23d70a3d71p+11, 0x1.04945e353f7cfp+13, 0x1.10f66e978d4fep+11,
        -0x1.6a93e147ae148p+14, -0x1.b3a39db22d0e5p+11, 0x1.ee8d645a1cac1p+12, 0x1.3ec50624dd2f2p+11, -0x1.55d4147ae147bp+14, -0x1.f08d89374bc6ap+11,
        0x1.cf85c28f5c28fp+12, 0x1.6d065e353f7cfp+11, -0x1.4360ccccccccdp+13, -0x1.3148fdf3b645ap+12, 0x1.ab3d1eb851eb8p+12, 0x1.9aebbe76c8b44p+11,
        -0x1.58e2d916872b0p+11, -0x1.3c2cc083126e9p+12, 0x1.84186e978d4fep+12, 0x1.c790b43958106p+11, -0x1.23823126e978dp+13, -0x1.fd41374bc6a7fp+11,
        0x1.5da6bc6a7ef9ep+12, 0x1.f26ae978d4fdfp+11, -0x1.3486c083126e9p+12, -0x1.01e795810624ep+12, 0x1.37ad126e978d5p+12, 0x1.0da195810624ep+12,
        -0x1.9f33be76c8b44p+11, -0x1.da087ae147ae1p+11, 0x1.12203126e978dp+12, 0x1.20c399999999ap+12, -0x1.3999ae147ae14p+13, -0x1.607fb645a1cacp+11,
        0x1.dd04624dd2f1bp+11, 0x1.32754bc6a7efap+12, 0x1.6b79b22d0e560p+11, -0x1.cca88b4395810p+11, 0x1.95d753f7ced91p+11, 0x1.42a16c8b43958p+12,
        -0x1.f2dcc8b439581p+12, -0x1.f46624dd2f1aap+10, 0x1.559fae147ae14p+11, 0x1.50ea083126e98p+12, -0x1.02bfe56041893p+13, -0x1.d333851eb851fp+10,
        0x1.19c2147ae147bp+11, 0x1.5d9ed4fdf3b64p+12, -0x1.4105e76c8b439p+12, -0x1.e67bc6a7ef9dbp+10, 0x1.b79178d4fdf3bp+10, 0x1.686a1cac08312p+12,
        -0x1.28ad439581062p+13, -0x1.11c4ed916872bp+10, 0x1.425916872b021p+10, 0x1.7102bc6a7ef9ep+12, -0x1.1bd31eb851eb8p+14, 0x1.5f4f2f9873ffbp+6,
        0x1.a224ccccccccdp+9, 0x1.777522d0e5604p+12, -0x1.3da8147ae147bp+13, -0x1.cc92a84380885p+5, 0x1.4b9e00d1b7176p+8, 0x1.7b8fa5e353f7dp+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.4929d70a3d70ap+14, 0x1.703950331e3a8p+6,
        0x0.0p+0, 0x0.0p+0, 0x1.36f9126e978d5p+13, -0x1.beadea897635ep+5, 0x0.0p+0, 0x1.1111135b790dep-12,
        -0x1.ace5e76c8b439p+12, 0x1.3f29eecbfb15bp+6, 0x0.0p+0, 0x0.0p+0, 0x1.82b66e978d4fep+11, 0x1.4d95bff04577ep+3,
        0x1.2f53bec3f58dbp-2, 0x1.111116cb15092p-10, -0x1.e11f333333333p+11, 0x1.78dc28f5c28f6p+7, 0x1.6f453fa5317d5p-1, 0x1.dddddb00dbe1dp-9,
        -0x1.e09db22d0e560p+10, 0x1.9bcdfa43fe5c9p+8, 0x1.60b662fdfc19cp+1, 0x1.088884f4460d8p-6, -0x1.41ca3d70a3d71p+13, 0x1.35b3a5e353f7dp+10,
        0x1.2130014f8b589p+3, 0x1.0777785c88164p-4, -0x1.a022333333333p+15, 0x1.bbfee978d4fdfp+11, 0x1.da6f7e3d1cc10p+4, 0x1.0111134dba9dfp-2,
        -0x1.8feef5c28f5c3p+15, 0x1.8227126e978d5p+12, 0x1.6011148fd9fd3p+6, 0x1.d9bbbb2c91588p-1, -0x1.ae7f99999999ap+16, 0x1.79c170a3d70a4p+13,
        0x1.b3be4f765fd8bp+7, 0x1.70088509bf9c6p+1, -0x1.df97f33333333p+17, 0x1.4d4c5c28f5c29p+14, 0x1.ecc76c8b43958p+8, 0x1.0111105e1c151p+3,
        -0x1.c412400000000p+17, 0x1.a2121eb851eb8p+14, 0x1.ebdf9db22d0e5p+9, 0x1.43777af64063ap+4, -0x1.4a76266666666p+18, 0x1.11bdfae147ae1p+15,
        0x1.ac5ea7ef9db23p+10, 0x1.65de646f15619p+5, -0x1.403c400000000p+18, 0x1.21e8bd70a3d71p+15, 0x1.51629fbe76c8bp+11, 0x1.65a8cbd1244a6p+6,
        -0x1.41d7600000000p+18, 0x1.20b4333333333p+15, 0x1.e0f0189374bc7p+11, 0x1.4480000000000p+7, -0x1.0342c00000000p+18, 0x1.f4178f5c28f5cp+14,
        0x1.3b964189374bcp+12, 0x1.0edc01a36e2ebp+8, -0x1.cfbb000000000p+17, 0x1.a619b851eb852p+14, 0x1.8236f1a9fbe77p+12, 0x1.a44068db8bac7p+8,
        -0x1.495c4cccccccdp+17, 0x1.30f5f5c28f5c3p+14, 0x1.be58b020c49bap+12, 0x1.32a189374bc6ap+9, -0x1.2af78cccccccdp+17, 0x1.c1d15c28f5c29p+13,
        0x1.eb9ce56041893p+12, 0x1.a85e90ff97247p+9, -0x1.458be3d70a3d7p+16, 0x1.b8f9b645a1cacp+12, 0x1.03d4c49ba5e35p+13, 0x1.18eed916872b0p+10,
        -0x1.3d951c28f5c29p+16, 0x1.02dbe353f7ceep+12, 0x1.098a6e978d4fep+13, 0x1.65c21cac08312p+10, -0x1.175b5c28f5c29p+15, -0x1.1cd930be0ded3p+9,
        0x1.08015c28f5c29p+13, 0x1.b936c8b439581p+10, -0x1.fca3ccccccccdp+14, -0x1.c89a9fbe76c8bp+10, 0x1.0097fdf3b645ap+13, 0x1.08830a3d70a3dp+11,
        -0x1.1e00ae147ae14p+15, -0x1.3ed8189374bc7p+11, 0x1.ea8c353f7ced9p+12, 0x1.35df9db22d0e5p+11, -0x1.ca9c6e978d4fep+12, -0x1.3902a7ef9db23p+12,
        0x1.cb51eb851eb85p+12, 0x1.63d3be76c8b44p+11, -0x1.503ad916872b0p+12, -0x1.2b07ef9db22d1p+12, 0x1.a79245a1cac08p+12, 0x1.913245a1cac08p+11,
        -0x1.73097ae147ae1p+14, -0x1.a06a1cac08312p+11, 0x1.83e428f5c28f6p+12, 0x1.bd9428f5c28f6p+11, 0x1.51a970a3d70a4p+13, -0x1.6def439581062p+12,
        0x1.5cb95c28f5c29p+12, 0x1.e89f333333333p+11, -0x1.2a6fae147ae14p+14, -0x1.4d9b3b645a1cbp+11, 0x1.3759851eb851fp+12, 0x1.088c49ba5e354p+12,
        0x1.ddc3b645a1cacp+10, -0x1.155116872b021p+12, 0x1.1264c8b439581p+12, 0x1.1bcd2f1a9fbe7p+12, -0x1.e103d70a3d70ap+11, -0x1.91ae872b020c5p+11,
        0x1.dbc2e978d4fdfp+11, 0x1.2d6e04189374cp+12, -0x1.33dfced916873p+13, -0x1.272bf7ced9168p+11, 0x1.99b4083126e98p+11, 0x1.3d933b645a1cbp+12,
        -0x1.8ab2d0e560419p+10, -0x1.6ff5e353f7ceep+11, 0x1.56bd604189375p+11, 0x1.4c223d70a3d71p+12, -0x1.5e132f1a9fbe7p+12, -0x1.fc94083126e98p+10,
        0x1.1780dd2f1a9fcp+11, 0x1.58b63d70a3d71p+12, -0x1.09db0c49ba5e3p+13, -0x1.7326d916872b0p+10, 0x1.ba7ee978d4fdfp+10, 0x1.637024dd2f1aap+12,
        -0x1.18a9c6a7ef9dbp+13, -0x1.3053020c49ba6p+10, 0x1.45c3645a1cac1p+10, 0x1.6c2de76c8b439p+12, -0x1.1a771eb851eb8p+14, 0x1.09ea2877ee4e2p+6,
        0x1.a443c36113405p+9, 0x1.72aa5a1cac083p+12, -0x1.4189851eb851fp+13, -0x1.981374bc6a7f0p+5, 0x1.4e2e1b089a027p+8, 0x1.76c989374bc6ap+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.7e175c28f5c29p+10, 0x1.312b7564302b4p+4, 0x0.0p+0, 0x0.0p+0, 0x1.7b047ae147ae1p+10, 0x1.a6ffe2a3cea6cp+0,
        0x1.400ffaf4d3512p-4, 0x1.1111135b790dep-12, -0x1.e981c28f5c28fp+13, 0x1.25cfb15b573ebp+8, 0x1.f5e4027377c6ep-3, 0x1.111116cb15092p-10,
        0x1.2358d2f1a9fbep+13, 0x1.3e0bfb15b573fp+6, 0x1.0866b1e5c0b9ap+1, 0x1.7777704ef2816p-7, -0x1.e09b2f1a9fbe7p+12, 0x1.b05d0e5604189p+9,
        0x1.4b7a28bb0a2cbp+2, 0x1.399999999999ap-5, -0x1.41e5000000000p+15, 0x1.5754000000000p+11, 0x1.36f7b9e060fe4p+4, 0x1.42aaace754379p-3,
        -0x1.a5213851eb852p+15, 0x1.4dd3439581062p+12, 0x1.023f52fc2656bp+6, 0x1.48222192f7befp-1, -0x1.8a69b33333333p+16, 0x1.449251eb851ecp+13,
        0x1.58b2617c1bda5p+7, 0x1.15199bb2788dbp+1, -0x1.77084cccccccdp+17, 0x1.19f999999999ap+14, 0x1.94d0f27bb2fecp+8, 0x1.97aeee957470fp+2,
        -0x1.cf5fe66666666p+17, 0x1.858499999999ap+14, 0x1.a002858793dd9p+9, 0x1.08c669057d178p+4, -0x1.10c6c66666666p+18, 0x1.e6ab28f5c28f6p+14,
        0x1.74e6f9db22d0ep+10, 0x1.2e322291fb3fap+5, -0x1.2f33200000000p+18, 0x1.12f5a3d70a3d7p+15, 0x1.2b150e5604189p+11, 0x1.3424894c447c3p+6,
        -0x1.3642e00000000p+18, 0x1.16d3a8f5c28f6p+15, 0x1.b353be76c8b44p+11, 0x1.1cf86c226809dp+7, -0x1.e7270cccccccdp+17, 0x1.e5b1c28f5c28fp+14,
        0x1.22462d0e56042p+12, 0x1.e39eab367a0f9p+7, -0x1.cdbb733333333p+17, 0x1.a83f8f5c28f5cp+14, 0x1.67f35810624ddp+12, 0x1.7c40ff9724745p+8,
        -0x1.125d4cccccccdp+17, 0x1.28b05c28f5c29p+14, 0x1.a4baccccccccdp+12, 0x1.18b2de00d1b71p+9, -0x1.89f2ccccccccdp+17, 0x1.106347ae147aep+14,
        0x1.d507be76c8b44p+12, 0x1.883db22d0e560p+9, -0x1.5188428f5c28fp+15, 0x1.4f703126e978dp+12, 0x1.f38a666666666p+12, 0x1.063a3d70a3d71p+10,
        -0x1.75e6028f5c28fp+16, 0x1.7143ced916873p+12, 0x1.009c439581062p+13, 0x1.500db22d0e560p+10, -0x1.1ffe70a3d70a4p+15, 0x1.04e725c3dee78p+6,
        0x1.01535a1cac083p+13, 0x1.a12cbc6a7ef9ep+10, -0x1.5a9fd1eb851ecp+15, -0x1.946ecbfb15b57p+9, 0x1.f6cbd2f1a9fbep+12, 0x1.f6ffdf3b645a2p+10,
        -0x1.38e7851eb851fp+14, -0x1.a6f5810624dd3p+11, 0x1.e164c49ba5e35p+12, 0x1.280c83126e979p+11, -0x1.10123d70a3d71p+14, -0x1.e1d1e353f7ceep+11,
        0x1.c45a872b020c5p+12, 0x1.551c9374bc6a8p+11, -0x1.ed0b1eb851eb8p+12, -0x1.1c21cac083127p+12, 0x1.a307be76c8b44p+12, 0x1.81f9ba5e353f8p+11,
        -0x1.9bcd99999999ap+12, -0x1.0ff09ba5e353fp+12, 0x1.7f92f5c28f5c3p+12, 0x1.ade63d70a3d71p+11, -0x1.e3b2b851eb852p+13, -0x1.b3f9e353f7ceep+11,
        0x1.5bd8872b020c5p+12, 0x1.d86e6e978d4fep+11, 0x1.9867e76c8b439p+11, -0x1.2b29439581062p+12, 0x1.36030a3d70a3dp+12, 0x1.00937ced91687p+12,
        -0x1.7c975c28f5c29p+12, -0x1.9bf52f1a9fbe7p+11, 0x1.119e28f5c28f6p+12, 0x1.1391374bc6a7fp+12, -0x1.7cb9c28f5c28fp+13, -0x1.42d4083126e98p+11,
        0x1.dfa0bc6a7ef9ep+11, 0x1.25512b020c49cp+12, 0x1.c41c7ae147ae1p+11, -0x1.da449374bc6a8p+11, 0x1.9881d2f1a9fbep+11, 0x1.359c7ae147ae1p+12,
        -0x1.1c7549ba5e354p+13, -0x1.de749ba5e353fp+10, 0x1.57c4083126e98p+11, 0x1.43fa1cac08312p+12, -0x1.a2857ced91687p+12, -0x1.01f8e56041893p+11,
        0x1.1aef22d0e5604p+11, 0x1.50c4c083126e9p+12, -0x1.7d0e560418937p+11, -0x1.05bf2b020c49cp+11, 0x1.ba327ef9db22dp+10, 0x1.5b95d2f1a9fbep+12,
        -0x1.e4f028f5c28f6p+13, -0x1.afcf3b645a1cbp+8, 0x1.4ace872b020c5p+10, 0x1.64424189374bcp+12, -0x1.81ee147ae147bp+13, -0x1.3e6d916872b02p+9,
        0x1.a22af837b4a23p+9, 0x1.6af5439581062p+12, -0x1.22fbeb851eb85p+13, -0x1.29a31f8a0902ep+7, 0x1.64e474538ef35p+8, 0x1.6ef8000000000p+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.750978d4fdf3bp+10, 0x1.88321815a07b3p+4,
        0x0.0p+0, 0x0.0p+0, 0x1.9a403126e978dp+10, 0x1.03af1a9fbe76dp+3, 0x1.126867c86635cp-3, 0x1.11110febdd12bp-11,
        -0x1.7b8deb851eb85p+13, 0x1.82006f6944674p+8, 0x1.e707761606d28p-2, 0x1.3333333333333p-9, -0x1.4ccb851eb851fp+13, 0x1.6a30e219652bdp+9,
        0x1.1576d5497310ap+2, 0x1.999999999999ap-6, -0x1.87ab916872b02p+12, 0x1.76b7be76c8b44p+10, 0x1.e4f972474538fp+3, 0x1.f1111a03b744ap-4,
        -0x1.7112eb851eb85p+15, 0x1.0dbd8d4fdf3b6p+12, 0x1.6c4d79d0a6762p+5, 0x1.d266630b68131p-2, -0x1.49cee3d70a3d7p+16, 0x1.0c3a395810625p+13,
        0x1.05d97f62b6ae8p+7, 0x1.98eef1bac2df1p+0, -0x1.2d058cccccccdp+17, 0x1.dd3d333333333p+13, 0x1.4272de00d1b71p+8, 0x1.3a199bb2788dbp+2,
        -0x1.d14a4cccccccdp+17, 0x1.670951eb851ecp+14, 0x1.59225119ce076p+9, 0x1.a78ab0c88a47fp+3, -0x1.b4a4733333333p+17, 0x1.ab7399999999ap+14,
        0x1.3ff74bc6a7efap+10, 0x1.f55de15ca6ca0p+4, -0x1.1bd28cccccccdp+18, 0x1.036c6b851eb85p+15, 0x1.061170a3d70a4p+11, 0x1.058f765fd8adbp+6,
        -0x1.310fd9999999ap+18, 0x1.0eecae147ae14p+15, 0x1.8705a9fbe76c9p+11, 0x1.eeab367a0f909p+6, -0x1.d3790cccccccdp+17, 0x1.d8bf8f5c28f5cp+14,
        0x1.09ab5810624ddp+12, 0x1.ac063f141205cp+7, -0x1.8c28a66666666p+17, 0x1.97bc1eb851eb8p+14, 0x1.4deddf3b645a2p+12, 0x1.55c2ca57a786cp+8,
        -0x1.a4278cccccccdp+17, 0x1.5f92333333333p+14, 0x1.8c12189374bc7p+12, 0x1.feeebedfa43fep+8, -0x1.7d5fb0a3d70a4p+16, 0x1.8d59851eb851fp+13,
        0x1.bc833b645a1cbp+12, 0x1.6975cc63f1412p+9, -0x1.004a8cccccccdp+17, 0x1.560ee147ae148p+13, 0x1.dd42c8b439581p+12, 0x1.e663a29c779a7p+9,
        -0x1.314cb851eb852p+15, 0x1.6985b22d0e560p+11, 0x1.ee7fba5e353f8p+12, 0x1.3a91ba5e353f8p+10, -0x1.bcac6147ae148p+15, 0x1.17477ced91687p+11,
        0x1.f16e0c49ba5e3p+12, 0x1.88749ba5e353fp+10, -0x1.67d7ae147ae14p+15, -0x1.26ef62b6ae7d5p+8, 0x1.ea5420c49ba5ep+12, 0x1.dbf8b43958106p+10,
        -0x1.2246c083126e9p+13, -0x1.c01bef9db22d1p+11, 0x1.d72cc083126e9p+12, 0x1.198604189374cp+11, -0x1.ffb999999999ap+14, -0x1.274c7ae147ae1p+11,
        0x1.bd95a9fbe76c9p+12, 0x1.45b1b22d0e560p+11, 0x1.c489374bc6a7fp+12, -0x1.53a522d0e5604p+12, 0x1.9e4276c8b4396p+12, 0x1.72186a7ef9db2p+11,
        -0x1.7c7cc28f5c28fp+14, -0x1.518ca3d70a3d7p+11, 0x1.7d34189374bc7p+12, 0x1.9d79a1cac0831p+11, -0x1.a9eaf1a9fbe77p+11, -0x1.1c43f3b645a1dp+12,
        0x1.5a3b4fdf3b646p+12, 0x1.c7fe24dd2f1aap+11, -0x1.155224dd2f1aap+12, -0x1.ef33a5e353f7dp+11, 0x1.34d06e978d4fep+12, 0x1.f05d5810624ddp+11,
        -0x1.8241fbe76c8b4p+11, -0x1.c676e147ae148p+11, 0x1.1101374bc6a7fp+12, 0x1.0b2e5a1cac083p+12, -0x1.8ab4dd2f1a9fcp+12, -0x1.7146978d4fdf4p+11,
        0x1.dde23d70a3d71p+11, 0x1.1cd9604189375p+12, -0x1.59ec395810625p+12, -0x1.59951eb851eb8p+11, 0x1.9ba54fdf3b646p+11, 0x1.2d191eb851eb8p+12,
        -0x1.c128d0e560419p+12, -0x1.22c2d0e560419p+11, 0x1.5a778d4fdf3b6p+11, 0x1.3bb45e353f7cfp+12, -0x1.6c55a9fbe76c9p+11, -0x1.31dc000000000p+11,
        0x1.19ff4bc6a7efap+11, 0x1.4880147ae147bp+12, -0x1.ba10e147ae148p+12, -0x1.8d516872b020cp+10, 0x1.bc7bd70a3d70ap+10, 0x1.533fced916873p+12,
        -0x1.5563851eb851fp+13, -0x1.e5bb8bac710cbp+9, 0x1.4b9fbe76c8b44p+10, 0x1.5c0bd2f1a9fbep+12, -0x1.19c95c28f5c29p+14, 0x1.73af5771001d6p+2,
        0x1.ad840b780346ep+9, 0x1.62b449ba5e354p+12, -0x1.4b03ae147ae14p+13, -0x1.570068db8bac7p+5, 0x1.560e4f765fd8bp+8, 0x1.66e7cac083127p+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.3f51810624dd3p+12, 0x1.1e6708ede54b5p+5, 0x0.0p+0, 0x0.0p+0, 0x1.5e7de353f7ceep+11, -0x1.7ff689ca18bd6p+4,
        0x0.0p+0, 0x1.1111135b790dep-12, -0x1.f05c10624dd2fp+11, 0x1.615d590c0ad04p+6, 0x0.0p+0, 0x0.0p+0,
        -0x1.19d404ea4a8c1p+9, 0x1.dcf5a858793dep+6, 0x1.4d6bf29761b0fp-1, 0x1.7777749a757b7p-9, -0x1.30515e9e1b08ap+9, 0x1.84513404ea4a9p+8,
        0x1.3bfe1975f2cb6p+1, 0x1.0000000000000p-6, -0x1.c42c8f5c28f5cp+14, 0x1.adaa4dd2f1aa0p+10, 0x1.34234ca0c282cp+3, 0x1.2aaaab8fbb497p-4,
        -0x1.4476e147ae148p+14, 0x1.8df410624dd2fp+11, 0x1.25f785729b281p+5, 0x1.6000000000000p-2, -0x1.8aee4cccccccdp+16, 0x1.ffd1a9fbe76c9p+12,
        0x1.a9086594af4f1p+6, 0x1.40999dcb5781cp+0, -0x1.ac15ccccccccdp+16, 0x1.90a07ae147ae1p+13, 0x1.14c27bb2fec57p+8, 0x1.05ccccccccccdp+2,
        -0x1.c0af733333333p+17, 0x1.503299999999ap+14, 0x1.2c3765fd8adacp+9, 0x1.68355475a31a5p+3, -0x1.9b96400000000p+17, 0x1.914870a3d70a4p+14,
        0x1.1e91374bc6a7fp+10, 0x1.b5ade00d1b717p+4, -0x1.11850cccccccdp+18, 0x1.eeca000000000p+14, 0x1.ddfd3f7ced917p+10, 0x1.d1daaa3ad18d2p+5,
        -0x1.1d84333333333p+18, 0x1.021828f5c28f6p+15, 0x1.69736c8b43958p+11, 0x1.bf825aee631f9p+6, -0x1.8d1dd9999999ap+17, 0x1.c092000000000p+14,
        0x1.f03ddb22d0e56p+11, 0x1.87cd4fdf3b646p+7, -0x1.ff378cccccccdp+17, 0x1.bd8528f5c28f6p+14, 0x1.3bf2624dd2f1bp+12, 0x1.3be2339c0ebeep+8,
        -0x1.196a666666666p+17, 0x1.2c46e147ae148p+14, 0x1.79b5fbe76c8b4p+12, 0x1.dd6fec56d5cfbp+8, -0x1.156a0cccccccdp+17, 0x1.e57170a3d70a4p+13,
        0x1.aa400c49ba5e3p+12, 0x1.53a22339c0ebfp+9, -0x1.5fcd4f5c28f5cp+16, 0x1.2223a9fbe76c9p+13, 0x1.cd6ea7ef9db23p+12, 0x1.cc66075f6fd22p+9,
        -0x1.151a1eb851eb8p+16, 0x1.54f0147ae147bp+12, 0x1.e14ed4fdf3b64p+12, 0x1.2b383126e978dp+10, -0x1.35b15c28f5c29p+15, 0x1.89e449ba5e354p+10,
        0x1.e7a15810624ddp+12, 0x1.778ba5e353f7dp+10, -0x1.1c63a8f5c28f6p+16, 0x1.981c083126e98p+10, 0x1.e2c9810624dd3p+12, 0x1.c971cac083127p+10,
        0x1.0833e147ae148p+14, -0x1.484e9ba5e353fp+12, 0x1.d0519db22d0e5p+12, 0x1.0fc3ae147ae14p+11, -0x1.65694cccccccdp+15, -0x1.dff0bac710cb3p+9,
        0x1.b8112b020c49cp+12, 0x1.3b2849ba5e354p+11, 0x1.60034bc6a7efap+11, -0x1.40e6000000000p+12, 0x1.9b520c49ba5e3p+12, 0x1.673c083126e98p+11,
        -0x1.e92028f5c28f6p+13, -0x1.a2f6c8b439581p+11, 0x1.79d64189374bcp+12, 0x1.92509374bc6a8p+11, -0x1.6b4989374bc6ap+11, -0x1.0c994bc6a7efap+12,
        0x1.57a2666666666p+12, 0x1.bc6147ae147aep+11, -0x1.375d16872b021p+13, -0x1.a43795810624ep+11, 0x1.34806a7ef9db2p+12, 0x1.e490c49ba5e35p+11,
        -0x1.d2da6b50b0f28p+7, -0x1.ea4dc28f5c28fp+11, 0x1.112d74bc6a7f0p+12, 0x1.055322d0e5604p+12, -0x1.9fcb1eb851eb8p+13, -0x1.27f6a7ef9db23p+11,
        0x1.de6049ba5e354p+11, 0x1.16fa5e353f7cfp+12, 0x1.f59020c49ba5ep+10, -0x1.c688fdf3b645ap+11, 0x1.98efef9db22d1p+11, 0x1.27454fdf3b646p+12,
        -0x1.7f0b22d0e5604p+12, -0x1.14e049ba5e354p+11, 0x1.57ac083126e98p+11, 0x1.35aa666666666p+12, -0x1.7063f3b645a1dp+12, -0x1.f92676c8b4396p+10,
        0x1.1c069fbe76c8bp+11, 0x1.426db22d0e560p+12, -0x1.0451d70a3d70ap+13, -0x1.7e9f7ced91687p+10, 0x1.c28a6e978d4fep+10, 0x1.4d576c8b43958p+12,
        -0x1.ff97645a1cac1p+12, -0x1.47df1a9fbe76dp+10, 0x1.4cd199999999ap+10, 0x1.563f374bc6a7fp+12, -0x1.466f147ae147bp+14, 0x1.517c5d6388659p+8,
        0x1.b3fe28240b780p+9, 0x1.5ce3126e978d5p+12, -0x1.36551cac08312p+13, -0x1.efb404ea4a8c1p+6, 0x1.51d56d5cfaacep+8, 0x1.6132d4fdf3b64p+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.3f51810624dd3p+12, 0x1.1e6708ede54b5p+5, 0x0.0p+0, 0x0.0p+0, 0x1.5e7de353f7ceep+11, -0x1.7ff689ca18bd6p+4,
        0x0.0p+0, 0x1.1111135b790dep-12, -0x1.293d66cf41f21p+9, 0x1.4c0088509bf9cp+4, 0x0.0p+0, 0x0.0p+0,
        -0x1.015a83126e979p+12, 0x1.080346dc5d639p+7, 0x1.9a95ad7bcead7p-3, 0x1.999999999999ap-11, 0x1.62395810624ddp+11, 0x1.62d381d7dbf48p+7,
        0x1.870b39192641bp+0, 0x1.222222d962a12p-7, -0x1.63a699999999ap+14, 0x1.3a6978d4fdf3bp+10, 0x1.684230fcf80dcp+2, 0x1.5333333333333p-5,
        -0x1.ee19333333333p+13, 0x1.29eed0e560419p+11, 0x1.8e8c5436b8f9bp+4, 0x1.c6eeecb245621p-3, -0x1.431675c28f5c3p+16, 0x1.972249ba5e354p+12,
        0x1.334fd21ff2e49p+6, 0x1.bd333185b4098p-1, -0x1.344fbae147ae1p+16, 0x1.3fe4ccccccccdp+13, 0x1.a630a3d70a3d7p+7, 0x1.819999999999ap+1,
        -0x1.6616a66666666p+17, 0x1.1ed18f5c28f5cp+14, 0x1.dc0013a92a305p+8, 0x1.139333b96af04p+3, -0x1.fab0266666666p+17, 0x1.890b000000000p+14,
        0x1.dcc71a9fbe76dp+9, 0x1.5c633482be8bcp+4, -0x1.3db3733333333p+17, 0x1.8ef2f5c28f5c3p+14, 0x1.9a7f5c28f5c29p+10, 0x1.824a2339c0ebfp+5,
        -0x1.3285200000000p+18, 0x1.02af99999999ap+15, 0x1.3b2d916872b02p+11, 0x1.797c432ca57a8p+6, -0x1.8b458cccccccdp+17, 0x1.b415ccccccccdp+14,
        0x1.bdcf9db22d0e5p+11, 0x1.52965fd8adabap+7, -0x1.cd360cccccccdp+17, 0x1.a83c1eb851eb8p+14, 0x1.203cd0e560419p+12, 0x1.162e76c8b4396p+8,
        -0x1.0eed4cccccccdp+17, 0x1.2e8b3d70a3d71p+14, 0x1.5d0def9db22d1p+12, 0x1.aa8e978d4fdf4p+8, -0x1.ec5b800000000p+16, 0x1.e8afd70a3d70ap+13,
        0x1.8f209374bc6a8p+12, 0x1.3339eecbfb15bp+9, -0x1.02ffd9999999ap+17, 0x1.7af91eb851eb8p+13, 0x1.b6231eb851eb8p+12, 0x1.a50e9ad42c3cap+9,
        -0x1.3081a3d70a3d7p+15, 0x1.eeecf5c28f5c3p+11, 0x1.cc65333333333p+12, 0x1.14979db22d0e5p+10, -0x1.cc1aae147ae14p+15, 0x1.a2d147ae147aep+11,
        0x1.d492b851eb852p+12, 0x1.5d8d70a3d70a4p+10, -0x1.334f147ae147bp+15, 0x1.0ff2eb1c432cap+8, 0x1.d2ae1cac08312p+12, 0x1.acaced916872bp+10,
        -0x1.75893d70a3d71p+14, -0x1.cf578d4fdf3b6p+10, 0x1.c5450624dd2f2p+12, 0x1.ffef1a9fbe76dp+10, -0x1.5464e147ae148p+14, -0x1.4a1f7ced91687p+11,
        0x1.afbfa1cac0831p+12, 0x1.2ab6560418937p+11, -0x1.7ede28f5c28f6p+12, -0x1.f478624dd2f1bp+11, 0x1.940cfdf3b645ap+12, 0x1.55c978d4fdf3bp+11,
        -0x1.5fe15c28f5c29p+13, -0x1.b2b5cac083127p+11, 0x1.7548c49ba5e35p+12, 0x1.8050083126e98p+11, -0x1.61ac147ae147bp+13, -0x1.b263645a1cac1p+11,
        0x1.54f1126e978d5p+12, 0x1.a9e753f7ced91p+11, -0x1.0b03573eab368p+9, -0x1.0285cac083127p+12, 0x1.3229604189375p+12, 0x1.d1e6e147ae148p+11,
        -0x1.12c151eb851ecp+13, -0x1.75c29fbe76c8bp+11, 0x1.100989374bc6ap+12, 0x1.f7989374bc6a8p+11, -0x1.2861439581062p+12, -0x1.8c3a666666666p+11,
        0x1.dceb439581062p+11, 0x1.0d7970a3d70a4p+12, -0x1.09e25e353f7cfp+12, -0x1.6471374bc6a7fp+11, 0x1.99e189374bc6ap+11, 0x1.1da7a1cac0831p+12,
        -0x1.1028b43958106p+12, -0x1.3604dd2f1a9fcp+11, 0x1.59dbf7ced9168p+11, 0x1.2c32a3d70a3d7p+12, -0x1.d088a3d70a3d7p+12, -0x1.d59d70a3d70a4p+10,
        0x1.1d323d70a3d71p+11, 0x1.38ffd2f1a9fbep+12, -0x1.83d6a3d70a3d7p+12, -0x1.bf2d2f1a9fbe7p+10, 0x1.c29bc6a7ef9dbp+10, 0x1.43f795810624ep+12,
        -0x1.661a7ae147ae1p+13, -0x1.da11758e21965p+9, 0x1.4e078d4fdf3b6p+10, 0x1.4cd70624dd2f2p+12, -0x1.f01599999999ap+13, -0x1.d05eecbfb15b5p+7,
        0x1.ad815b573eab3p+9, 0x1.538a24dd2f1aap+12, -0x1.47edeb851eb85p+13, -0x1.04c18e757928ep+6, 0x1.65800d1b71759p+8, 0x1.57b989374bc6ap+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.aa8d6a161e4f7p+9, 0x1.0f59a95421c04p+4, 0x0.0p+0, 0x0.0p+0,
        0x1.30c16bb98c7e3p+9, 0x1.22763a1900820p+3, 0x1.cbd2d1c98bcfbp-4, 0x1.11110febdd12bp-11, -0x1.56de31f8a0903p+9, 0x1.aba92a3055326p+6,
        0x1.839fe93ef35adp-2, 0x1.3333333333333p-9, -0x1.980e978d4fdf4p+12, 0x1.11e810624dd2fp+9, 0x1.1b1e53a81dc0ep+1, 0x1.e666666666666p-7,
        -0x1.b6b0a3d70a3d7p+14, 0x1.e10374bc6a7f0p+10, 0x1.79f9c62a1b5c8p+3, 0x1.8666666666666p-4, -0x1.43110a3d70a3dp+15, 0x1.f0f51eb851eb8p+11,
        0x1.7504c5974e65cp+5, 0x1.f111134dba9dfp-2, -0x1.fce5f0a3d70a4p+15, 0x1.d93edd2f1a9fcp+12, 0x1.0c0161e4f7660p+7, 0x1.d0aaa7ded6ba9p+0,
        -0x1.b99f000000000p+16, 0x1.9fa07ae147ae1p+13, 0x1.44dd35a858794p+8, 0x1.65111276fb092p+2, -0x1.9fb70cccccccdp+17, 0x1.48d9851eb851fp+14,
        0x1.58bcfaacd9e84p+9, 0x1.dbe219652bd3cp+3, -0x1.7a8f8cccccccdp+17, 0x1.761ceb851eb85p+14, 0x1.3d96d916872b0p+10, 0x1.17a2ac3222920p+5,
        -0x1.b796266666666p+17, 0x1.ab0d000000000p+14, 0x1.fd2147ae147aep+10, 0x1.1f8fba8826aa9p+6, -0x1.6ecf0cccccccdp+17, 0x1.9b8b1eb851eb8p+14,
        0x1.71aef9db22d0ep+11, 0x1.0a41d7dbf4880p+7, -0x1.bb77400000000p+17, 0x1.9e1bd70a3d70ap+14, 0x1.edd010624dd2fp+11, 0x1.c28240b780347p+7,
        -0x1.1ba319999999ap+17, 0x1.3477eb851eb85p+14, 0x1.32cc9ba5e353fp+12, 0x1.626c985f06f69p+8, -0x1.7c77e147ae148p+16, 0x1.cea9c28f5c28fp+13,
        0x1.652add2f1a9fcp+12, 0x1.04c02a9930be1p+9, -0x1.0fbd8cccccccdp+17, 0x1.aaa3c28f5c28fp+13, 0x1.8ec045a1cac08p+12, 0x1.6b5db22d0e560p+9,
        -0x1.761f51eb851ecp+15, 0x1.5064189374bc7p+12, 0x1.aa52189374bc7p+12, 0x1.e4e631f8a0903p+9, -0x1.9ce9b851eb852p+15, 0x1.dc37126e978d5p+11,
        0x1.b6e624dd2f1aap+12, 0x1.367d604189375p+10, -0x1.04c1a3d70a3d7p+15, 0x1.c424e075f6fd2p+9, 0x1.b96a76c8b4396p+12, 0x1.80f0e56041893p+10,
        -0x1.3914bd70a3d71p+15, -0x1.afe4ece9a2c67p+4, 0x1.b1d3810624dd3p+12, 0x1.d01b74bc6a7f0p+10, -0x1.7a34872b020c5p+12, -0x1.912c10624dd2fp+11,
        0x1.a0458d4fdf3b6p+12, 0x1.113b3b645a1cbp+11, -0x1.7c9c51eb851ecp+14, -0x1.099e872b020c5p+11, 0x1.88b2624dd2f1bp+12, 0x1.3acbd70a3d70ap+11,
        0x1.3eee3d70a3d71p+11, -0x1.10b122d0e5604p+12, 0x1.6c8ec49ba5e35p+12, 0x1.646926e978d50p+11, -0x1.d176a3d70a3d7p+13, -0x1.4e38ac083126fp+11,
        0x1.4e83eb851eb85p+12, 0x1.8cf420c49ba5ep+11, -0x1.256d24dd2f1aap+13, -0x1.99c03126e978dp+11, 0x1.2f5c0c49ba5e3p+12, 0x1.b46f95810624ep+11,
        0x1.8b3d89374bc6ap+11, -0x1.f7f33b645a1cbp+11, 0x1.0d2cc083126e9p+12, 0x1.d9e9fbe76c8b4p+11, -0x1.7527333333333p+13, -0x1.128ff7ced9168p+11,
        0x1.da88d4fdf3b64p+11, 0x1.fcbe353f7ced9p+11, -0x1.713e9fbe76c8bp+11, -0x1.778204189374cp+11, 0x1.9aea353f7ced9p+11, 0x1.0e9d2b020c49cp+12,
        -0x1.805eb020c49bap+12, -0x1.201b53f7ced91p+11, 0x1.5ad5d2f1a9fbep+11, 0x1.1d2d5810624ddp+12, -0x1.a5b96872b020cp+11, -0x1.1f00395810625p+11,
        0x1.1d532b020c49cp+11, 0x1.2a07c6a7ef9dbp+12, -0x1.4337eb851eb85p+13, -0x1.3c777ced91687p+10, 0x1.c70f6c8b43958p+10, 0x1.34f883126e979p+12,
        -0x1.5afe000000000p+13, -0x1.11225e353f7cfp+10, 0x1.5125c28f5c28fp+10, 0x1.3e04e978d4fdfp+12, -0x1.fd588f5c28f5cp+13, -0x1.a981b089a0275p+7,
        0x1.aae7f62b6ae7dp+9, 0x1.44bb26e978d50p+12, -0x1.5496f5c28f5c3p+13, -0x1.3565fd8adab9fp+1, 0x1.57e9c779a6b51p+8, 0x1.48df0624dd2f2p+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.7c572c5197a25p+6, 0x1.30326e115592ep+2, 0x0.0p+0, 0x0.0p+0, -0x1.791de69ad42c4p+9, 0x1.4f902363b2570p+5,
        0x1.dcd8630304974p-5, 0x1.1111135b790dep-12, -0x1.410cccccccccdp+10, 0x1.3e2ff97247454p+7, 0x1.4bcd431451c6ap-1, 0x1.0000000000000p-8,
        -0x1.dc173f7ced917p+12, 0x1.59728240b7803p+9, 0x1.d39bd4067cf1cp+1, 0x1.ccccccccccccdp-6, -0x1.651d28f5c28f6p+14, 0x1.02c7a5e353f7dp+11,
        0x1.14bf9c62a1b5cp+4, 0x1.5333333333333p-3, -0x1.4d44800000000p+15, 0x1.1d4f851eb851fp+12, 0x1.f0129888f861ap+5, 0x1.831111a03b745p-1,
        -0x1.3dcf451eb851fp+16, 0x1.12e2000000000p+13, 0x1.5d0d1b71758e2p+7, 0x1.5b6eefa1e3eafp+1, -0x1.cfab333333333p+16, 0x1.b074147ae147bp+13,
        0x1.99798c7e28241p+8, 0x1.0380000000000p+3, -0x1.51d9666666666p+17, 0x1.2e325c28f5c29p+14, 0x1.980a786c22681p+9, 0x1.49cffeb074a77p+4,
        -0x1.3e6bc00000000p+17, 0x1.4ffb51eb851ecp+14, 0x1.60ec9ba5e353fp+10, 0x1.6db66516db0dep+5, -0x1.3d5f000000000p+17, 0x1.65cc99999999ap+14,
        0x1.0e0a8f5c28f5cp+11, 0x1.661e670e2c12bp+6, -0x1.47bc4cccccccdp+17, 0x1.66d2a3d70a3d7p+14, 0x1.7a29916872b02p+11, 0x1.3dc226809d495p+7,
        -0x1.3d8b000000000p+17, 0x1.453e1eb851eb8p+14, 0x1.eacf6c8b43958p+11, 0x1.041dcc63f1412p+8, -0x1.90dcccccccccdp+16, 0x1.de10666666666p+13,
        0x1.28cd604189375p+12, 0x1.8d367a0f9096cp+8, -0x1.63ded47ae147bp+16, 0x1.7dff333333333p+13, 0x1.5359b645a1cacp+12, 0x1.1d28f9096bb99p+9,
        -0x1.3238fae147ae1p+16, 0x1.12f79ba5e353fp+13, 0x1.74504dd2f1aa0p+12, 0x1.85a45d6388659p+9, -0x1.8445e147ae148p+15, 0x1.26ec28f5c28f6p+12,
        0x1.88d8b020c49bap+12, 0x1.fe8645a1cac08p+9, -0x1.0937f5c28f5c3p+15, 0x1.004f126e978d5p+11, 0x1.912e28f5c28f6p+12, 0x1.426f3b645a1cbp+10,
        -0x1.c9450a3d70a3dp+14, 0x1.cbdced916872bp+8, 0x1.8fd272b020c4ap+12, 0x1.8aecac083126fp+10, -0x1.2aaec28f5c28fp+14, -0x1.2afcbc6a7ef9ep+10,
        0x1.85e2f9db22d0ep+12, 0x1.d75199999999ap+10, -0x1.46a93d70a3d71p+14, -0x1.b05116872b021p+10, 0x1.74c6bc6a7ef9ep+12, 0x1.12f55810624ddp+11,
        -0x1.690fced916873p+10, -0x1.b3f051eb851ecp+11, 0x1.5d45604189375p+12, 0x1.3a9d47ae147aep+11, -0x1.67d3c28f5c28fp+13, -0x1.3d17b645a1cacp+11,
        0x1.430e978d4fdf4p+12, 0x1.61a75c28f5c29p+11, -0x1.5b4a7ae147ae1p+13, -0x1.5472147ae147bp+11, 0x1.275b74bc6a7f0p+12, 0x1.87e38d4fdf3b6p+11,
        0x1.abb3d70a3d70ap+10, -0x1.cb8eb020c49bap+11, 0x1.0851126e978d5p+12, 0x1.ac8f020c49ba6p+11, -0x1.6bee666666666p+13, -0x1.0604ccccccccdp+11,
        0x1.d45a353f7ced9p+11, 0x1.cede9fbe76c8bp+11, -0x1.a73cbc6a7ef9ep+10, -0x1.767c8b4395810p+11, 0x1.97247ae147ae1p+11, 0x1.eefc4189374bcp+11,
        -0x1.fb61b645a1cacp+12, -0x1.f5b6978d4fdf4p+10, 0x1.59ff8d4fdf3b6p+11, 0x1.05f326e978d50p+12, -0x1.11fd99999999ap+12, -0x1.15ecb43958106p+11,
        0x1.1db199999999ap+11, 0x1.12d370a3d70a4p+12, -0x1.2f09b020c49bap+13, -0x1.592020c49ba5ep+10, 0x1.c56d2f1a9fbe7p+10, 0x1.1dc6ac083126fp+12,
        -0x1.b9c4b020c49bap+12, -0x1.6dfa7ef9db22dp+10, 0x1.4e403126e978dp+10, 0x1.26c283126e979p+12, -0x1.4ba7eb851eb85p+14, 0x1.829ed288ce704p+8,
        0x1.b73d94af4f0d8p+9, 0x1.2d68395810625p+12, -0x1.3f9af5c28f5c3p+13, -0x1.b884b5dcc63f1p+6, 0x1.585810624dd2fp+8, 0x1.31c4ac083126fp+12,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.ecd6425aee632p+9, 0x1.7e7fa1a0cf180p+3, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x1.1111135b790dep-12, -0x1.58182a9930be1p+7, 0x1.e2801f75104d5p+3, 0x0.0p+0, 0x1.1111135b790dep-12,
        -0x1.44dde76c8b439p+12, 0x1.f859c0ebedfa4p+7, 0x1.115a807f16609p-2, 0x1.dddde397e1d5fp-10, -0x1.bf423d70a3d71p+10, 0x1.e9c70a3d70a3dp+8,
        0x1.081986b9c304dp+2, 0x1.177775ad5639fp-5, -0x1.702be147ae148p+14, 0x1.f1a49ba5e353fp+10, 0x1.0db7fe08aefb3p+4, 0x1.799999999999ap-3,
        -0x1.e13f51eb851ecp+14, 0x1.dbcaa7ef9db23p+11, 0x1.f17b549f94856p+5, 0x1.b6eef00d43b56p-1, -0x1.ca64e147ae148p+15, 0x1.c3352f1a9fbe7p+12,
        0x1.4ffdbf487fcb9p+7, 0x1.7d7774aba3876p+1, -0x1.671f5c28f5c29p+16, 0x1.64870a3d70a3dp+13, 0x1.7fe2f1a9fbe77p+8, 0x1.142eee957470fp+3,
        -0x1.ab0b333333333p+16, 0x1.d3a9333333333p+13, 0x1.76c75c28f5c29p+9, 0x1.56beea209aaa4p+4, -0x1.1c13b33333333p+17, 0x1.1ed20a3d70a3dp+14,
        0x1.3f6b645a1cac1p+10, 0x1.73399c38b04abp+5, -0x1.9e36666666666p+16, 0x1.0faeccccccccdp+14, 0x1.e4f46a7ef9db2p+10, 0x1.675487fcb923ap+6,
        -0x1.0145ccccccccdp+17, 0x1.1dd999999999ap+14, 0x1.4e3276c8b4396p+11, 0x1.39e8a71de69adp+7, -0x1.83745c28f5c29p+16, 0x1.d8431eb851eb8p+13,
        0x1.ac93be76c8b44p+11, 0x1.fb4b780346dc6p+7, -0x1.01b4ccccccccdp+16, 0x1.6e4051eb851ecp+13, 0x1.00c8c083126e9p+12, 0x1.7e46666666666p+8,
        -0x1.5cf9deb851eb8p+16, 0x1.5450e147ae148p+13, 0x1.25acf1a9fbe77p+12, 0x1.0fe6113404ea5p+9, -0x1.0214c7ae147aep+15, 0x1.4e1b604189375p+12,
        0x1.414af1a9fbe77p+12, 0x1.7172786c22681p+9, -0x1.6a7fdc28f5c29p+15, 0x1.2264ccccccccdp+12, 0x1.526ed0e560419p+12, 0x1.e0ea786c22681p+9,
        -0x1.be16ccccccccdp+14, 0x1.c88be76c8b439p+10, 0x1.5af3020c49ba6p+12, 0x1.2eae978d4fdf4p+10, -0x1.83f93d70a3d71p+14, 0x1.9625810624dd3p+8,
        0x1.598a8b4395810p+12, 0x1.71b645a1cac08p+10, -0x1.4cd4a3d70a3d7p+13, -0x1.5bdd70a3d70a4p+10, 0x1.4fe2d0e560419p+12, 0x1.b811a9fbe76c9p+10,
        -0x1.df9eed916872bp+12, -0x1.d62322d0e5604p+10, 0x1.406cf1a9fbe77p+12, 0x1.fffd810624dd3p+10, -0x1.cab6a3d70a3d7p+13, -0x1.8e50c49ba5e35p+10,
        0x1.2def6c8b43958p+12, 0x1.2435e353f7ceep+11, -0x1.d66fa5e353f7dp+12, -0x1.387a6e978d4fep+11, 0x1.173f3b645a1cbp+12, 0x1.48332b020c49cp+11,
        -0x1.049970a3d70a4p+12, -0x1.54c12f1a9fbe7p+11, 0x1.f9c578d4fdf3bp+11, 0x1.6b03333333333p+11, -0x1.19bcc8b439581p+12, -0x1.381d89374bc6ap+11,
        0x1.c3649ba5e353fp+11, 0x1.8c12666666666p+11, -0x1.847d810624dd3p+12, -0x1.108e560418937p+11, 0x1.8d0ddb22d0e56p+11, 0x1.ab0851eb851ecp+11,
        -0x1.33216872b020cp+13, -0x1.bcbf2b020c49cp+10, 0x1.5592147ae147bp+11, 0x1.c7848b4395810p+11, -0x1.5c4322d0e5604p+11, -0x1.29c3126e978d5p+11,
        0x1.19b0000000000p+11, 0x1.e0fc624dd2f1bp+11, -0x1.a8cb26e978d50p+12, -0x1.87652f1a9fbe7p+10, 0x1.bf4e353f7ced9p+10, 0x1.f686872b020c5p+11,
        -0x1.c475ae147ae14p+13, -0x1.31979a6b50b0fp+9, 0x1.51252f1a9fbe7p+10, 0x1.04257ced91687p+12, -0x1.aa2accccccccdp+13, -0x1.05ece3bcd35a8p+9,
        0x1.abb126e978d50p+9, 0x1.0af2e978d4fdfp+12, -0x1.33c2e978d4fdfp+13, -0x1.e1456d5cfaacep+6, 0x1.6910ff9724745p+8, 0x1.0f117ced91687p+12,
    },
    {
        0x1.041a13c440000p+40, -0x1.f142fc0000000p+23, -0x1.b2156d5cfaacep+8, 0x1.76ffc674431dep-6, -0x1.a21f759000000p+31, 0x1.35fb366666666p+19,
        0x0.0p+0, 0x1.0ad3831f59b78p-6, 0x1.7e56e80000000p+24, -0x1.80af99999999ap+13, 0x0.0p+0, 0x1.3d4e950e6f847p-6,
        -0x1.066e260000000p+24, 0x1.54763d70a3d71p+14, 0x0.0p+0, 0x1.36186adaea46ep-6, 0x1.5f50c00000000p+20, -0x1.9419ba5e353f8p+10,
        0x1.b397e56473472p+2, 0x1.7e35e5eb00ea6p-6, 0x1.4b6319999999ap+17, 0x1.75dd1eb851eb8p+10, 0x1.05c23315d701ep+3, 0x1.f19848b6a81d4p-6,
        -0x1.d2ef000000000p+20, 0x1.c76b0e5604189p+12, 0x1.c3f8b588e368fp+3, 0x1.856c101e8627fp-5, 0x1.04da600000000p+20, -0x1.dd810e5604189p+11,
        0x1.2879d0a67620fp+4, 0x1.7e35e89a32c6ap-4, -0x1.b58b066666666p+18, 0x1.b9ec083126e98p+12, 0x1.779c58255b036p+4, 0x1.215cc1a1f65f7p-3,
        -0x1.15ce8cccccccdp+18, 0x1.e53ed0e560419p+12, 0x1.cc878e9f6a93fp+5, 0x1.37e5f16100cbdp-2, 0x1.7521c00000000p+18, 0x1.6cbfdb22d0e56p+12,
        0x1.bdeb851eb851fp+6, 0x1.6d88adb90b4efp-1, -0x1.2041166666666p+19, 0x1.7daa666666666p+14, 0x1.aec9a02752546p+7, 0x1.9c68a936c58efp+0,
        -0x1.8af38cccccccdp+17, 0x1.dc471eb851eb8p+14, 0x1.d2c65fd8adabap+8, 0x1.028b545c78a6ep+2, -0x1.7ba1f33333333p+19, 0x1.b210d1eb851ecp+15,
        0x1.cbfe4f765fd8bp+9, 0x1.365cebfec13bap+3, -0x1.6a08900000000p+19, 0x1.26fd851eb851fp+16, 0x1.b818624dd2f1bp+10, 0x1.6a95421c04428p+4,
        -0x1.75d4100000000p+20, 0x1.b8c2e66666666p+16, 0x1.88812f1a9fbe7p+11, 0x1.8e51148fd9fd3p+5, -0x1.7b70400000000p+20, 0x1.fb11666666666p+16,
        0x1.473353f7ced91p+12, 0x1.9d386c226809dp+6, -0x1.9ddb400000000p+20, 0x1.15adc00000000p+17, 0x1.f1ebb645a1cacp+12, 0x1.8ce0ded288ce7p+7,
        -0x1.99b5100000000p+20, 0x1.116759999999ap+17, 0x1.5dd799999999ap+13, 0x1.61958793dd97fp+8, -0x1.652ff00000000p+20, 0x1.dec3800000000p+16,
        0x1.c76b47ae147aep+13, 0x1.252a6809d4952p+9, -0x1.28b0500000000p+20, 0x1.7daee8f5c28f6p+16, 0x1.1483000000000p+14, 0x1.c69fae147ae14p+9,
        -0x1.a5b31cccccccdp+19, 0x1.0710d70a3d70ap+16, 0x1.3bf828f5c28f6p+14, 0x1.4be6c8b439581p+10, -0x1.44ca000000000p+19, 0x1.534c851eb851fp+15,
        0x1.57250a3d70a3dp+14, 0x1.cb723d70a3d71p+10, -0x1.78b5933333333p+18, 0x1.2d7eae147ae14p+14, 0x1.654df5c28f5c3p+14, 0x1.2fd516872b021p+11,
        -0x1.6689666666666p+18, 0x1.13b9624dd2f1bp+13, 0x1.67c6851eb851fp+14, 0x1.82527ef9db22dp+11, -0x1.25934cccccccdp+17, -0x1.e0df2f1a9fbe7p+12,
        0x1.5fbf99999999ap+14, 0x1.db5deb851eb85p+11, -0x1.181a266666666p+17, -0x1.5189ae147ae14p+13, 0x1.4fb17ae147ae1p+14, 0x1.1c19cac083127p+12,
        -0x1.29b98f5c28f5cp+16, -0x1.ec910a3d70a3dp+13, 0x1.3a90e147ae148p+14, 0x1.4b8ce978d4fdfp+12, -0x1.130e1eb851eb8p+16, -0x1.f3f228f5c28f6p+13,
        0x1.21d5c28f5c28fp+14, 0x1.7af8ed916872bp+12, 0x1.85efc28f5c28fp+13, -0x1.2f3728f5c28f6p+14, 0x1.0702147ae147bp+14, 0x1.a99570a3d70a4p+12,
        -0x1.4a86147ae147bp+15, -0x1.acd48f5c28f5cp+13, 0x1.d9cc28f5c28f6p+13, 0x1.d68c3d70a3d71p+12, -0x1.a32e3d70a3d71p+13, -0x1.c2c8a3d70a3d7p+13,
        0x1.a75ab851eb852p+13, 0x1.00edc8b439581p+13, 0x1.97dcb851eb852p+13, -0x1.b6da3d70a3d71p+13, 0x1.75c6e147ae148p+13, 0x1.15690e5604189p+13,
        -0x1.f878851eb851fp+14, -0x1.13f03b645a1cbp+13, 0x1.497b70a3d70a4p+13, 0x1.2895e147ae148p+13, 0x1.8be547ae147aep+12, -0x1.51e147ae147aep+13,
        0x1.1f41560418937p+13, 0x1.3a94f5c28f5c3p+13, -0x1.9c8628f5c28f6p+13, -0x1.d3d1a5e353f7dp+12, 0x1.efd0f5c28f5c3p+12, 0x1.4b07ae147ae14p+13,
        0x1.281622d0e5604p+13, -0x1.ff4dbe76c8b44p+12, 0x1.a852189374bc7p+12, 0x1.5a14666666666p+13, -0x1.b3ac51eb851ecp+13, -0x1.2470e978d4fdfp+12,
        0x1.6a4c000000000p+12, 0x1.6794b851eb852p+13, -0x1.b191916872b02p+11, -0x1.405b645a1cac1p+12, 0x1.31ef3f7ced917p+12, 0x1.73d0666666666p+13,
        -0x1.6d1e28f5c28f6p+13, -0x1.bc1e353f7ced9p+11, 0x1.f9fef9db22d0ep+11, 0x1.7e8cccccccccdp+13, -0x1.c164fdf3b645ap+11, -0x1.de8b74bc6a7f0p+11,
        0x1.95cc083126e98p+11, 0x1.87d7ae147ae14p+13, -0x1.2d2710624dd2fp+13, -0x1.3162e978d4fdfp+11, 0x1.3ae89ba5e353fp+11, 0x1.8f84ccccccccdp+13,
        -0x1.08e151eb851ecp+14, -0x1.42521cac08312p+10, 0x1.cfade353f7ceep+10, 0x1.95b6666666666p+13, -0x1.297f147ae147bp+14, -0x1.466ba5e353f7dp+9,
        0x1.24854fdf3b646p+10, 0x1.9a57d70a3d70ap+13, -0x1.a615851eb851fp+13, -0x1.4a954c985f06fp+7, 0x1.ef500d1b71759p+8, 0x1.9d2b1eb851eb8p+13,
        0x1.09d17a8100000p+37, -0x1.dde3400000000p+20, -0x1.dddb573eab368p+5, 0x1.93d8648590a32p-7, -0x1.2aa8c1b000000p+31, 0x1.bad4933333333p+18,
        0x0.0p+0, 0x1.76ffbbb77bacdp-7, 0x1.7e56e80000000p+24, -0x1.80af99999999ap+13, 0x0.0p+0, 0x1.bf1d36c792505p-7,
        -0x1.d3178c0000000p+23, 0x1.1fc8ae147ae14p+14, 0x0.0p+0, 0x1.b0b0f7da16b75p-7, 0x1.9a34a00000000p+20, -0x1.27b4dd2f1a9fcp+11,
        0x1.3434a44c7b02dp+2, 0x1.1209ad52def52p-6, -0x1.5c3d500000000p+20, 0x1.f0b410624dd2fp+11, 0x1.5a7e0ef99806fp+2, 0x1.5a272862f598ap-6,
        0x1.348b3cccccccdp+19, -0x1.ab9926e978d50p+10, 0x1.d6748a159817cp+2, 0x1.15a4bd0e3ddb5p-5, -0x1.1fcf19999999ap+17, 0x1.241d89374bc6ap+11,
        0x1.1e5102bc72e27p+3, 0x1.8ca234f3a7ad0p-5, 0x1.07af828f5c28fp+16, 0x1.0bce9fbe76c8bp+11, 0x1.2cfbb2fec56d6p+4, 0x1.7364aeab4ea2dp-4,
        -0x1.df85428f5c28fp+15, 0x1.4c06d4fdf3b64p+12, 0x1.2d62b1704ff43p+5, 0x1.8e6fc22fbad8bp-3, -0x1.ce9cf33333333p+17, 0x1.4a1ab851eb852p+13,
        0x1.4d2747d805e5fp+6, 0x1.ebbc4d22c881ep-2, -0x1.11a128f5c28f6p+15, 0x1.c53451eb851ecp+13, 0x1.69658793dd97fp+7, 0x1.415d0b73d188fp+0,
        -0x1.5964b33333333p+18, 0x1.cb890a3d70a3dp+14, 0x1.764573eab367ap+8, 0x1.9477036c9c0a9p+1, -0x1.0dcea00000000p+19, 0x1.7945bd70a3d71p+15,
        0x1.863aa30553261p+9, 0x1.faf284167a95dp+2, -0x1.143a100000000p+20, 0x1.2fafd9999999ap+16, 0x1.81f04189374bcp+10, 0x1.31c39ffd60e95p+4,
        -0x1.d860866666666p+19, 0x1.74c2451eb851fp+16, 0x1.622d99999999ap+11, 0x1.5d2646f156191p+5, -0x1.a56e000000000p+20, 0x1.fd4c800000000p+16,
        0x1.2951f7ced9168p+12, 0x1.6ef7928e0c9dap+6, -0x1.7cdf200000000p+20, 0x1.0886d9999999ap+17, 0x1.cea649ba5e354p+12, 0x1.678d288ce703bp+7,
        -0x1.9507f00000000p+20, 0x1.0d4a4cccccccdp+17, 0x1.48b7c28f5c28fp+13, 0x1.44d3eab367a10p+8, -0x1.4ebdd00000000p+20, 0x1.d44d000000000p+16,
        0x1.b0870a3d70a3dp+13, 0x1.1086f34d6a162p+9, -0x1.3d5a300000000p+20, 0x1.8bbf333333333p+16, 0x1.0916333333333p+14, 0x1.aa9cf41f212d7p+9,
        -0x1.6806e33333333p+19, 0x1.f73c666666666p+15, 0x1.311d8f5c28f5cp+14, 0x1.3a2178d4fdf3bp+10, -0x1.3ad68cccccccdp+19, 0x1.698451eb851ecp+15,
        0x1.4d7c47ae147aep+14, 0x1.b589374bc6a7fp+10, -0x1.1c7279999999ap+19, 0x1.c20a000000000p+14, 0x1.5ea099999999ap+14, 0x1.2324bc6a7ef9ep+11,
        -0x1.75f399999999ap+17, 0x1.b76cac083126fp+10, 0x1.620ed70a3d70ap+14, 0x1.7480f5c28f5c3p+11, -0x1.118d79999999ap+18, 0x1.51be2046c764bp+6,
        0x1.5b1d000000000p+14, 0x1.cbef22d0e5604p+11, -0x1.603035c28f5c3p+16, -0x1.a6f3851eb851fp+13, 0x1.4c59ccccccccdp+14, 0x1.14008b4395810p+12,
        -0x1.c8e119999999ap+15, -0x1.e4ac000000000p+13, 0x1.376a000000000p+14, 0x1.42e67ae147ae1p+12, -0x1.38cecf5c28f5cp+16, -0x1.bdd43d70a3d71p+13,
        0x1.2043851eb851fp+14, 0x1.71eb6c8b43958p+12, 0x1.16e2d916872b0p+12, -0x1.1e6528f5c28f6p+14, 0x1.06e928f5c28f6p+14, 0x1.a069cac083127p+12,
        -0x1.44965eb851eb8p+16, -0x1.6701ae147ae14p+13, 0x1.db1bd70a3d70ap+13, 0x1.cd734bc6a7efap+12, 0x1.864147ae147aep+15, -0x1.27d1c28f5c28fp+14,
        0x1.a6888f5c28f5cp+13, 0x1.f8ecfdf3b645ap+12, -0x1.110c19999999ap+15, -0x1.35f347ae147aep+13, 0x1.7624ccccccccdp+13, 0x1.10cc872b020c5p+13,
        -0x1.19ce0c49ba5e3p+11, -0x1.647eccccccccdp+13, 0x1.4a80ccccccccdp+13, 0x1.24225c28f5c29p+13, -0x1.75395c28f5c29p+13, -0x1.1a683d70a3d71p+13,
        0x1.2068cac083127p+13, 0x1.361a126e978d5p+13, 0x1.f8b5cac083127p+11, -0x1.17da70a3d70a4p+13, 0x1.f2cc395810625p+12, 0x1.46b2b851eb852p+13,
        -0x1.a6608f5c28f5cp+13, -0x1.7ad8d916872b0p+12, 0x1.ad0dfbe76c8b4p+12, 0x1.55cc8f5c28f5cp+13, 0x1.caad4bc6a7efap+12, -0x1.b338c49ba5e35p+12,
        0x1.6cd1ba5e353f8p+12, 0x1.638ae147ae148p+13, -0x1.663c3d70a3d71p+14, -0x1.81dde353f7ceep+11, 0x1.34cb0624dd2f2p+12, 0x1.6fbef5c28f5c3p+13,
        0x1.2285b22d0e560p+12, -0x1.56202d0e56042p+12, 0x1.fbe7ef9db22d1p+11, 0x1.7ab11eb851eb8p+13, -0x1.7fb5ae147ae14p+13, -0x1.4c3c083126e98p+11,
        0x1.98d49ba5e353fp+11, 0x1.83e6666666666p+13, -0x1.0fd576c8b4396p+13, -0x1.529828f5c28f6p+11, 0x1.3f55374bc6a7fp+11, 0x1.8bbcf5c28f5c3p+13,
        -0x1.5721c28f5c28fp+13, -0x1.db06147ae147bp+10, 0x1.d2475c28f5c29p+10, 0x1.91fc28f5c28f6p+13, -0x1.ce59c28f5c28fp+14, 0x1.0108a3d70a3d7p+9,
        0x1.31acccccccccdp+10, 0x1.96a1c28f5c28fp+13, -0x1.b15d0a3d70a3dp+13, -0x1.68204ea4a8c15p+7, 0x1.d933e425aee63p+8, 0x1.99a87ae147ae1p+13,
        -0x1.4f5e918800000p+34, 0x1.1389f33333333p+18, 0x1.b5bb44e50c5ebp+4, 0x1.93d85bee8aaf1p-9, 0x1.838f3c0000000p+26, -0x1.e966b851eb852p+15,
        0x1.105dc1e7967cbp+4, 0x1.cd898b2e9ccb8p-9, -0x1.e97dec0000000p+23, -0x1.c2d78d4fdf3b6p+10, 0x1.95f2778140dd4p+2, 0x1.3d4e90c2ec8a7p-8,
        0x1.36a3980000000p+24, -0x1.3052147ae147bp+14, 0x0.0p+0, 0x1.93d85bee8aaf1p-8, -0x1.9494680000000p+22, 0x1.62a87ae147ae1p+13,
        0x0.0p+0, 0x1.cd898b2e9ccb8p-9, 0x1.126fb9999999ap+19, -0x1.552978d4fdf3bp+10, 0x1.e14a6eb91b3f2p+0, 0x1.1209ab2d1d781p-7,
        -0x1.4dbf533333333p+18, 0x1.01c5810624dd3p+11, 0x1.bf6ae7d566cf4p+0, 0x1.4bbad3fbeb1d7p-7, -0x1.d6ec4189374bcp+12, 0x1.aef4af4f0d845p+9,
        0x1.773bc0a06e9ffp+2, 0x1.4bbadeb8b28e9p-6, 0x1.4feb666666666p+16, 0x1.e608fc504816fp+9, 0x1.562d234eb9a17p+3, 0x1.6c2e8726fb418p-5,
        -0x1.c3e9000000000p+16, 0x1.e39c28f5c28f6p+11, 0x1.5933721d53cdep+4, 0x1.a4122dffed8b9p-4, 0x1.2b1ebae147ae1p+16, 0x1.2e328b4395810p+12,
        0x1.912e9ccb7d417p+5, 0x1.1a99fa11a975bp-2, -0x1.0f992cccccccdp+18, 0x1.c22851eb851ecp+13, 0x1.c335dcc63f141p+6, 0x1.77acd5b6805a3p-1,
        -0x1.014019999999ap+18, 0x1.6b1a000000000p+14, 0x1.0ee32ca57a787p+8, 0x1.0babda0dfdef8p+1, -0x1.0a6d400000000p+19, 0x1.447bb851eb852p+15,
        0x1.297d7dbf487fdp+9, 0x1.6a4b5dcc63f14p+2, -0x1.84c9633333333p+19, 0x1.f67128f5c28f6p+15, 0x1.342cac083126fp+10, 0x1.d0330941c8217p+3,
        -0x1.243fd00000000p+20, 0x1.68b90cccccccdp+16, 0x1.25a4e56041893p+11, 0x1.13fd1244a6224p+5, -0x1.2c84600000000p+20, 0x1.b38bccccccccdp+16,
        0x1.ff3b4bc6a7efap+11, 0x1.2ea4f765fd8aep+6, -0x1.9167000000000p+20, 0x1.04f7d9999999ap+17, 0x1.962010624dd2fp+12, 0x1.2fdf559b3d07dp+7,
        -0x1.7baa500000000p+20, 0x1.0253ccccccccdp+17, 0x1.28ac604189375p+13, 0x1.19deb1c432ca5p+8, -0x1.4b70f00000000p+20, 0x1.d02e19999999ap+16,
        0x1.8d53333333333p+13, 0x1.e2c2a30553261p+8, -0x1.1092100000000p+20, 0x1.7d4dd47ae147bp+16, 0x1.ee2a147ae147bp+13, 0x1.803c49ba5e354p+9,
        -0x1.be40733333333p+19, 0x1.212fbae147ae1p+16, 0x1.20a97ae147ae1p+14, 0x1.1eb6d916872b0p+10, -0x1.5559366666666p+19, 0x1.7f547ae147ae1p+15,
        0x1.3f7c70a3d70a4p+14, 0x1.9498c49ba5e35p+10, -0x1.5297e00000000p+18, 0x1.5837e147ae148p+14, 0x1.512aeb851eb85p+14, 0x1.0fdbced916873p+11,
        -0x1.a47d466666666p+18, 0x1.e3d7c28f5c28fp+13, 0x1.5792666666666p+14, 0x1.5e23be76c8b44p+11, -0x1.f7d0800000000p+16, -0x1.768f0624dd2f2p+12,
        0x1.5323ccccccccdp+14, 0x1.b3b9916872b02p+11, -0x1.d44eccccccccdp+16, -0x1.177bccccccccdp+13, 0x1.4600e147ae148p+14, 0x1.06c12f1a9fbe7p+12,
        -0x1.1f30800000000p+17, -0x1.38eb47ae147aep+13, 0x1.34707ae147ae1p+14, 0x1.35052b020c49cp+12, 0x1.4d8126e978d50p+10, -0x1.261a28f5c28f6p+14,
        0x1.1da7f5c28f5c3p+14, 0x1.63c4b43958106p+12, -0x1.056319999999ap+15, -0x1.ced5333333333p+13, 0x1.050e8f5c28f5cp+14, 0x1.91b2d4fdf3b64p+12,
        -0x1.49d88f5c28f5cp+15, -0x1.a1caf5c28f5c3p+13, 0x1.da18f5c28f5c3p+13, 0x1.bea199999999ap+12, -0x1.478a8f5c28f5cp+13, -0x1.bf20000000000p+13,
        0x1.a8bc28f5c28f6p+13, 0x1.ea058d4fdf3b6p+12, -0x1.685d810624dd3p+11, -0x1.923e3d70a3d71p+13, 0x1.7841d70a3d70ap+13, 0x1.0995d2f1a9fbep+13,
        -0x1.6b4d1eb851eb8p+13, -0x1.46eeccccccccdp+13, 0x1.4b811eb851eb8p+13, 0x1.1cec851eb851fp+13, 0x1.a6ea7bb2fec57p+9, -0x1.3670b22d0e560p+13,
        0x1.21e1f5c28f5c3p+13, 0x1.2efdf3b645a1dp+13, -0x1.6f5eccccccccdp+13, -0x1.d1b0e56041893p+12, 0x1.f7ed99999999ap+12, 0x1.3faa7ae147ae1p+13,
        0x1.4adb439581062p+8, -0x1.cfc11eb851eb8p+12, 0x1.b1dc5a1cac083p+12, 0x1.4eff47ae147aep+13, -0x1.9c20f5c28f5c3p+13, -0x1.3f0ae147ae148p+12,
        0x1.7240147ae147bp+12, 0x1.5cd8a3d70a3d7p+13, 0x1.3115ba5e353f8p+11, -0x1.6abc083126e98p+12, 0x1.36c4147ae147bp+12, 0x1.694eb851eb852p+13,
        -0x1.9a388f5c28f5cp+13, -0x1.9c91a9fbe76c9p+11, 0x1.01d7d2f1a9fbep+12, 0x1.742feb851eb85p+13, -0x1.9f24e147ae148p+12, -0x1.bfc49374bc6a8p+11,
        0x1.a10dfbe76c8b4p+11, 0x1.7db3eb851eb85p+13, -0x1.e9e6c49ba5e35p+12, -0x1.5b2c9374bc6a8p+11, 0x1.432a4dd2f1aa0p+11, 0x1.859d70a3d70a4p+13,
        -0x1.f2355c28f5c29p+13, -0x1.61047ae147ae1p+10, 0x1.dc015810624ddp+10, 0x1.8bf30a3d70a3dp+13, -0x1.9e34f5c28f5c3p+14, 0x1.b4095bff04578p+5,
        0x1.31b83126e978dp+10, 0x1.90b75c28f5c29p+13, -0x1.b7d87ae147ae1p+13, -0x1.1c38fc504816fp+7, 0x1.d7f4a8c154c98p+8, 0x1.93b228f5c28f6p+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.dddacf8000000p+29, 0x1.6243a66666666p+17,
        0x0.0p+0, 0x0.0p+0, 0x1.7e56e80000000p+24, -0x1.80af99999999ap+13, 0x0.0p+0, 0x1.cd898b2e9ccb8p-11,
        -0x1.b036600000000p+21, 0x1.1464d916872b0p+12, 0x0.0p+0, 0x1.cd898e9e38c6cp-12, -0x1.0712f00000000p+20, 0x1.0bf53f7ced917p+10,
        0x1.51f6124074645p+0, 0x1.5a272cae7892ap-10, 0x1.bd7259999999ap+18, -0x1.0c5189374bc6ap+10, 0x0.0p+0, 0x1.5a272cae7892ap-9,
        -0x1.e4d5ccccccccdp+16, 0x1.6d76075f6fd22p+9, 0x0.0p+0, 0x1.cd898b2e9ccb8p-10, -0x1.a9772f1a9fbe7p+12, 0x1.9f8d97f62b6aep+8,
        0x1.6a6d373affb05p+0, 0x1.039d5d375773fp-8, -0x1.cc5df0a3d70a4p+15, 0x1.0a62c083126e9p+10, 0x1.d4f049a9973dap+1, 0x1.76ffbbb77bacdp-7,
        0x1.23800a3d70a3dp+16, 0x1.8e2fb4a2339c1p+9, 0x1.252bc5154866ap+3, 0x1.2ee24605c8c1dp-5, -0x1.1b2a400000000p+17, 0x1.2c865a1cac083p+12,
        0x1.57cca2db61bb0p+4, 0x1.ad15e2c054188p-4, -0x1.244e4f5c28f5cp+16, 0x1.d0e6b020c49bap+12, 0x1.f196a161e4f76p+5, 0x1.6d88adb90b4efp-2,
        -0x1.2f084cccccccdp+17, 0x1.dac4a3d70a3d7p+13, 0x1.32fcac083126fp+7, 0x1.1b63e4abe6a33p+0, -0x1.79e8266666666p+18, 0x1.d9bd47ae147aep+14,
        0x1.70b8a71de69adp+8, 0x1.a1243137b0707p+1, -0x1.6a3f0cccccccdp+19, 0x1.9bc7dc28f5c29p+15, 0x1.a2a2e7d566cf4p+9, 0x1.236b2d0a24463p+3,
        -0x1.b23a4cccccccdp+19, 0x1.231847ae147aep+16, 0x1.ae248b4395810p+10, 0x1.77ebedfa43fe6p+4, -0x1.1e70000000000p+20, 0x1.85d97851eb852p+16,
        0x1.8b1a1cac08312p+11, 0x1.b5766516db0dep+5, -0x1.6269200000000p+20, 0x1.d4aee66666666p+16, 0x1.499c7ae147ae1p+12, 0x1.cedc0ebedfa44p+6,
        -0x1.5767e00000000p+20, 0x1.e03c666666666p+16, 0x1.f2e4dd2f1a9fcp+12, 0x1.bf32a30553261p+7, -0x1.32aee00000000p+20, 0x1.bea2b33333333p+16,
        0x1.5825851eb851fp+13, 0x1.8ba3333333333p+8, -0x1.ff4ca00000000p+19, 0x1.7bf4028f5c28fp+16, 0x1.b7248f5c28f5cp+13, 0x1.4374d013a92a3p+9,
        -0x1.e315ccccccccdp+19, 0x1.37f83d70a3d71p+16, 0x1.0673851eb851fp+14, 0x1.edc9a9fbe76c9p+9, -0x1.2f155cccccccdp+19, 0x1.842d428f5c28fp+15,
        0x1.279c99999999ap+14, 0x1.6353439581062p+10, -0x1.933df9999999ap+18, 0x1.c192eb851eb85p+14, 0x1.3c51ccccccccdp+14, 0x1.e4e6d916872b0p+10,
        -0x1.5cd2c00000000p+18, 0x1.f6063d70a3d71p+13, 0x1.4635f5c28f5c3p+14, 0x1.3c767ef9db22dp+11, -0x1.79078cccccccdp+17, 0x1.9087f2e48e8a7p+9,
        0x1.45a899999999ap+14, 0x1.8e14b43958106p+11, -0x1.bc45666666666p+16, -0x1.b4b353f7ced91p+12, 0x1.3c441eb851eb8p+14, 0x1.e4e4dd2f1a9fcp+11,
        -0x1.80c5547ae147bp+16, -0x1.343c851eb851fp+13, 0x1.2d4d851eb851fp+14, 0x1.1f7a45a1cac08p+12, -0x1.7e5c170a3d70ap+16, -0x1.658eb851eb852p+13,
        0x1.1a2ef5c28f5c3p+14, 0x1.4d4e1cac08312p+12, 0x1.854a8f5c28f5cp+13, -0x1.135a51eb851ecp+14, 0x1.0310e147ae148p+14, 0x1.7b01916872b02p+12,
        -0x1.bef0d1eb851ecp+15, -0x1.6a86666666666p+13, 0x1.d6ece147ae148p+13, 0x1.a77c6e978d4fep+12, 0x1.4dbae147ae148p+13, -0x1.d930b851eb852p+13,
        0x1.a7a0e147ae148p+13, 0x1.d2b90a3d70a3dp+12, -0x1.53e7b851eb852p+14, -0x1.529970a3d70a4p+13, 0x1.79b31eb851eb8p+13, 0x1.fbcca7ef9db23p+12,
        -0x1.549e3d70a3d71p+13, -0x1.4939ae147ae14p+13, 0x1.4e9ee147ae148p+13, 0x1.1169353f7ced9p+13, 0x1.4fe322d0e5604p+10, -0x1.37922f1a9fbe7p+13,
        0x1.24f653f7ced91p+13, 0x1.23a8189374bc7p+13, -0x1.9f45333333333p+13, -0x1.cb21cac083127p+12, 0x1.fe29916872b02p+12, 0x1.3484fdf3b645ap+13,
        -0x1.029ab020c49bap+10, -0x1.cef4c8b439581p+12, 0x1.b7baac083126fp+12, 0x1.440e000000000p+13, -0x1.67a7020c49ba6p+12, -0x1.693a4dd2f1aa0p+12,
        0x1.770374bc6a7f0p+12, 0x1.5218000000000p+13, -0x1.19d0cac083127p+13, -0x1.23e1a1cac0831p+12, 0x1.3cc3e76c8b439p+12, 0x1.5eb4b851eb852p+13,
        -0x1.d1afdbf487fccp+9, -0x1.262c04189374cp+12, 0x1.061472b020c4ap+12, 0x1.69dcccccccccdp+13, -0x1.059a51eb851ecp+14, -0x1.2b571a9fbe76dp+11,
        0x1.aaf04189374bcp+11, 0x1.73768f5c28f5cp+13, -0x1.042676c8b4396p+12, -0x1.ab071a9fbe76dp+11, 0x1.4af9eb851eb85p+11, 0x1.7ba8ccccccccdp+13,
        -0x1.0068b851eb852p+14, -0x1.57ebc6a7ef9dbp+10, 0x1.e50c9ba5e353fp+10, 0x1.82171eb851eb8p+13, -0x1.95e73d70a3d71p+14, -0x1.45c9ba5e353f8p+5,
        0x1.39673b645a1cbp+10, 0x1.86f6000000000p+13, -0x1.e46cccccccccdp+13, -0x1.c4a51c193b3a7p+5, 0x1.f3522d0e56042p+8, 0x1.8a05851eb851fp+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.71b7c33333333p+19, 0x1.2a9178d4fdf3bp+10,
        0x0.0p+0, 0x0.0p+0, 0x1.bd7259999999ap+17, -0x1.0c518c7e28241p+9, 0x0.0p+0, 0x1.cd898e9e38c6cp-12,
        -0x1.2f32147ae147bp+15, 0x1.0ca460aa64c30p+8, 0x0.0p+0, 0x0.0p+0, -0x1.ce80333333333p+16, 0x1.45ac63f141206p+9,
        0x1.3c893822863ccp-1, 0x1.cd898b2e9ccb8p-11, 0x1.de330a3d70a3dp+15, -0x1.00de147ae147bp+8, 0x1.6614cec41dd1ap+0, 0x1.5a272862f598ap-8,
        -0x1.7fd7147ae147bp+14, 0x1.a745119ce075fp+9, 0x1.05f1737542a24p+1, 0x1.4bbad3fbeb1d7p-7, -0x1.b263428f5c28fp+15, 0x1.13e9db22d0e56p+11,
        0x1.0b1d29dc725c4p+3, 0x1.24110c16e49e0p-5, -0x1.f156d1eb851ecp+15, 0x1.1a2d99999999ap+12, 0x1.c1b020c49ba5ep+4, 0x1.2892e118b42bfp-3,
        -0x1.c14cb33333333p+16, 0x1.3312d70a3d70ap+13, 0x1.43d27674d1633p+6, 0x1.0e6e978d4fdf4p-1, -0x1.0543266666666p+18, 0x1.4644e147ae148p+14,
        0x1.b2921ff2e48e9p+7, 0x1.c39f127f5e84fp+0, -0x1.da32666666666p+18, 0x1.2ce56b851eb85p+15, 0x1.0ddae147ae148p+9, 0x1.5c7db6e503fb3p+2,
        -0x1.a9d8a33333333p+19, 0x1.f16fe147ae148p+15, 0x1.2d4de353f7ceep+10, 0x1.e7eb1c432ca58p+3, -0x1.c076bcccccccdp+19, 0x1.4385f851eb852p+16,
        0x1.29f849ba5e354p+11, 0x1.33194af4f0d84p+5, -0x1.3f2e100000000p+20, 0x1.a364b33333333p+16, 0x1.04a1374bc6a7fp+12, 0x1.5747967caea74p+6,
        -0x1.28f0e00000000p+20, 0x1.b57e99999999ap+16, 0x1.9bb75810624ddp+12, 0x1.5b40ded288ce7p+7, -0x1.379c000000000p+20, 0x1.b721b33333333p+16,
        0x1.260b0c49ba5e3p+13, 0x1.3e994467381d8p+8, -0x1.ddf6b66666666p+19, 0x1.6fd028f5c28f6p+16, 0x1.81f23d70a3d71p+13, 0x1.0cb8aa64c2f83p+9,
        -0x1.866929999999ap+19, 0x1.299ab5c28f5c3p+16, 0x1.d682000000000p+13, 0x1.a42af837b4a23p+9, -0x1.6c49866666666p+19, 0x1.d0e5851eb851fp+15,
        0x1.0ec0a3d70a3d7p+14, 0x1.343bf7ced9168p+10, -0x1.a8bbb9999999ap+18, 0x1.00e6666666666p+15, 0x1.2777a3d70a3d7p+14, 0x1.ac8449ba5e354p+10,
        -0x1.1b83600000000p+18, 0x1.067f7ae147ae1p+14, 0x1.342f8f5c28f5cp+14, 0x1.1bdc49ba5e354p+11, -0x1.c95d000000000p+17, 0x1.a3d6978d4fdf4p+12,
        0x1.375e47ae147aep+14, 0x1.69572b020c49cp+11, -0x1.36c5000000000p+17, -0x1.3da4a3d70a3d7p+11, 0x1.320351eb851ecp+14, 0x1.bcf322d0e5604p+11,
        -0x1.6e4a428f5c28fp+16, -0x1.1acca7ef9db23p+13, 0x1.254a333333333p+14, 0x1.0a3f1eb851eb8p+12, -0x1.e6473d70a3d71p+14, -0x1.9de628f5c28f6p+13,
        0x1.1381333333333p+14, 0x1.36ea7ef9db22dp+12, -0x1.064368f5c28f6p+16, -0x1.56dcccccccccdp+13, 0x1.ff16000000000p+13, 0x1.639aed916872bp+12,
        -0x1.6df6e147ae148p+13, -0x1.bb47d70a3d70ap+13, 0x1.d378e147ae148p+13, 0x1.8fd6e147ae148p+12, -0x1.77f651eb851ecp+13, -0x1.898d47ae147aep+13,
        0x1.a647333333333p+13, 0x1.baafcac083127p+12, -0x1.ab7df5c28f5c3p+14, -0x1.43f4000000000p+13, 0x1.7aea7ae147ae1p+13, 0x1.e3da353f7ced9p+12,
        0x1.067222d0e5604p+13, -0x1.6fb91eb851eb8p+13, 0x1.4fde7ae147ae1p+13, 0x1.0584dd2f1a9fcp+13, -0x1.70e6147ae147bp+14, -0x1.e1486a7ef9db2p+12,
        0x1.27d60e5604189p+13, 0x1.17d34bc6a7efap+13, 0x1.e3e8d4fdf3b64p+11, -0x1.1b009ba5e353fp+13, 0x1.01d2c083126e9p+13, 0x1.28f3b645a1cacp+13,
        -0x1.92b67ae147ae1p+12, -0x1.a0ff16872b021p+12, 0x1.bcf32b020c49cp+12, 0x1.389651eb851ecp+13, -0x1.ebf68f5c28f5cp+12, -0x1.6110a7ef9db23p+12,
        0x1.7dc0c083126e9p+12, 0x1.46dc28f5c28f6p+13, -0x1.107474bc6a7f0p+13, -0x1.2dd7333333333p+12, 0x1.4297ae147ae14p+12, 0x1.53b6a3d70a3d7p+13,
        -0x1.431fae147ae14p+10, -0x1.29e4978d4fdf4p+12, 0x1.0ab5d70a3d70ap+12, 0x1.5f11851eb851fp+13, -0x1.342ac28f5c28fp+13, -0x1.7f336c8b43958p+11,
        0x1.b21ddb22d0e56p+11, 0x1.68d67ae147ae1p+13, -0x1.0decf5c28f5c3p+14, -0x1.f44bf7ced9168p+10, 0x1.567ec8b439581p+11, 0x1.712aa3d70a3d7p+13,
        -0x1.23df0a3d70a3dp+13, -0x1.377c395810625p+11, 0x1.ed15e353f7ceep+10, 0x1.77ea51eb851ecp+13, -0x1.838f51eb851ecp+14, -0x1.6666d71f36263p+6,
        0x1.3b93a5e353f7dp+10, 0x1.7cc15c28f5c29p+13, -0x1.e4ae147ae147bp+13, -0x1.a4f58e219652cp+6, 0x1.0a1690ff97247p+9, 0x1.7fdcccccccccdp+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.bd7259999999ap+17, 0x1.0c518c7e28241p+9, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x1.cd898e9e38c6cp-12, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x1.cd898e9e38c6cp-12, -0x1.0ed5851eb851fp+14, 0x1.bc3fa43fe5c92p+7, 0x0.0p+0, 0x1.cd898e9e38c6cp-12,
        -0x1.8eb4a3d70a3d7p+13, 0x1.9436f0068db8cp+8, 0x1.de4b0ef20b4abp-1, 0x1.5a272cae7892ap-9, 0x1.9c27ae147ae14p+10, 0x1.aa5816f0068dcp+9,
        0x1.f00e30446b69ep+1, 0x1.dbf5df95a746bp-7, -0x1.8e54e66666666p+16, 0x1.d178dd2f1a9fcp+11, 0x1.b889f40a2877fp+3, 0x1.0905fb41aa446p-4,
        -0x1.97fd947ae147bp+15, 0x1.8e8726e978d50p+12, 0x1.9340d6f544bb2p+5, 0x1.33d77c5337b58p-2, -0x1.813f59999999ap+17, 0x1.ec5fae147ae14p+13,
        0x1.1e894467381d8p+7, 0x1.18e94ee392e1fp+0, -0x1.b9a0600000000p+18, 0x1.f7d4a3d70a3d7p+14, 0x1.83c95810624ddp+8, 0x1.d7826edaa92e6p+1,
        -0x1.3c04233333333p+19, 0x1.9894b851eb852p+15, 0x1.d05f141205bc0p+9, 0x1.644ee392e1ef7p+3, -0x1.e0c8a33333333p+19, 0x1.2ec928f5c28f6p+16,
        0x1.e233a5e353f7dp+10, 0x1.d836b8f9b1316p+4, -0x1.1179300000000p+20, 0x1.73bee66666666p+16, 0x1.b8c69fbe76c8bp+11, 0x1.15340f66a5508p+6,
        -0x1.02fa600000000p+20, 0x1.9060ccccccccdp+16, 0x1.642126e978d50p+12, 0x1.212e8a71de69bp+7, -0x1.07bd600000000p+20, 0x1.9bdc333333333p+16,
        0x1.044e24dd2f1aap+13, 0x1.0fb3e425aee63p+8, -0x1.1cf5000000000p+20, 0x1.8ba1333333333p+16, 0x1.5ebca3d70a3d7p+13, 0x1.d41a7ef9db22dp+8,
        -0x1.8d2c733333333p+19, 0x1.2878a147ae148p+16, 0x1.b4a1ae147ae14p+13, 0x1.75f7dbf487fccp+9, -0x1.f632266666666p+18, 0x1.9b2eeb851eb85p+15,
        0x1.fa73eb851eb85p+13, 0x1.1690e56041893p+10, -0x1.1d32c00000000p+19, 0x1.4f760f5c28f5cp+15, 0x1.17c3f5c28f5c3p+14, 0x1.875e353f7ced9p+10,
        -0x1.1215e00000000p+18, 0x1.19e6666666666p+14, 0x1.27c1666666666p+14, 0x1.064a0c49ba5e3p+11, -0x1.739dccccccccdp+17, 0x1.b4724189374bcp+12,
        0x1.2c94333333333p+14, 0x1.50de1cac08312p+11, -0x1.96a459999999ap+17, 0x1.0cce1cac08312p+11, 0x1.29d48f5c28f5cp+14, 0x1.a1d204189374cp+11,
        -0x1.a3e6d70a3d70ap+15, -0x1.2d273f7ced917p+13, 0x1.1f65a3d70a3d7p+14, 0x1.f777439581062p+11, -0x1.703e7851eb852p+16, -0x1.0839666666666p+13,
        0x1.0fc38f5c28f5cp+14, 0x1.2792ed916872bp+12, -0x1.8ac9333333333p+13, -0x1.b0435c28f5c29p+13, 0x1.f9bb70a3d70a4p+13, 0x1.53dec8b439581p+12,
        -0x1.a6571eb851eb8p+15, -0x1.489a666666666p+13, 0x1.d06c28f5c28f6p+13, 0x1.7f9224dd2f1aap+12, 0x1.01b52b020c49cp+12, -0x1.ad26147ae147bp+13,
        0x1.a512b851eb852p+13, 0x1.aa5c624dd2f1bp+12, -0x1.3351eb851eb85p+14, -0x1.44830a3d70a3dp+13, 0x1.7a0bae147ae14p+13, 0x1.d35a10624dd2fp+12,
        -0x1.119ff5c28f5c3p+14, -0x1.2da2d70a3d70ap+13, 0x1.5116e147ae148p+13, 0x1.fa8476c8b4396p+12, 0x1.9bfb1a9fbe76dp+11, -0x1.392a28f5c28f6p+13,
        0x1.288b8f5c28f5cp+13, 0x1.0fb34189374bcp+13, -0x1.e4aec8b439581p+10, -0x1.f1bc8f5c28f5cp+12, 0x1.0329560418937p+13, 0x1.20cab43958106p+13,
        -0x1.98aeccccccccdp+14, -0x1.3ddc395810625p+12, 0x1.c3e5c6a7ef9dbp+12, 0x1.309be978d4fdfp+13, 0x1.39de8f5c28f5cp+13, -0x1.e39a28f5c28f6p+12,
        0x1.80d0d4fdf3b64p+12, 0x1.3f27ae147ae14p+13, -0x1.67f599999999ap+13, -0x1.0a80ed916872bp+12, 0x1.446f604189375p+12, 0x1.4bfd70a3d70a4p+13,
        -0x1.5133d2f1a9fbep+12, -0x1.108449ba5e354p+12, 0x1.0ee2a7ef9db23p+12, 0x1.577accccccccdp+13, -0x1.7302f5c28f5c3p+13, -0x1.7f86e147ae148p+11,
        0x1.b8a3d70a3d70ap+11, 0x1.616eccccccccdp+13, -0x1.13e647ae147aep+13, -0x1.70e5e353f7ceep+11, 0x1.57896872b020cp+11, 0x1.69dc7ae147ae1p+13,
        -0x1.bd807ae147ae1p+13, -0x1.bfa4dd2f1a9fcp+10, 0x1.f71db22d0e560p+10, 0x1.7095851eb851fp+13, -0x1.e519f5c28f5c3p+14, 0x1.99a7f62b6ae7dp+8,
        0x1.463083126e979p+10, 0x1.759b70a3d70a4p+13, -0x1.b9ef0a3d70a3dp+13, -0x1.d51fa43fe5c92p+7, 0x1.ecfe76c8b4396p+8, 0x1.78cf99999999ap+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.1d8c189374bc7p+11, 0x1.4004d013a92a3p+5, 0x0.0p+0, 0x0.0p+0,
        -0x1.f30b70a3d70a4p+13, 0x1.d186cf41f212dp+7, 0x1.a083b37e472dcp-3, 0x1.cd898e9e38c6cp-12, 0x1.e392e147ae148p+13, 0x1.852331e3a7daap+6,
        0x1.55244a6223e18p+0, 0x1.3d4e90c2ec8a7p-8, -0x1.571d428f5c28fp+15, 0x1.92f7ef9db22d1p+10, 0x1.fa1e68a0d349cp+1, 0x1.2ee240a765094p-6,
        -0x1.153b147ae147bp+14, 0x1.a15c20c49ba5ep+11, 0x1.3d855da272863p+4, 0x1.b6199780baa58p-4, -0x1.0174d9999999ap+18, 0x1.80eb851eb851fp+13,
        0x1.19691fb3fa6dfp+6, 0x1.e7add814ff6b8p-2, -0x1.2982800000000p+17, 0x1.25fbd70a3d70ap+14, 0x1.d0a3886594af5p+7, 0x1.01c169c23b795p+1,
        -0x1.21e8866666666p+19, 0x1.45e499999999ap+15, 0x1.25c758e219653p+9, 0x1.a485942917508p+2, -0x1.62cdc33333333p+19, 0x1.d90c428f5c28fp+15,
        0x1.5153e76c8b439p+10, 0x1.32d3e2d6238dap+4, -0x1.b0a679999999ap+19, 0x1.38ebc7ae147aep+16, 0x1.47ce147ae147bp+11, 0x1.81462a1b5c7cep+5,
        -0x1.0946900000000p+20, 0x1.788d2b851eb85p+16, 0x1.18d6a3d70a3d7p+12, 0x1.a9226809d4952p+6, -0x1.dbde19999999ap+19, 0x1.7997b851eb852p+16,
        0x1.ae4e45a1cac08p+12, 0x1.a4075f6fd21ffp+7, -0x1.ff9ba00000000p+19, 0x1.72f51eb851eb8p+16, 0x1.2aa25e353f7cfp+13, 0x1.776851eb851ecp+8,
        -0x1.48b7e00000000p+19, 0x1.1b7f1eb851eb8p+16, 0x1.7d3cb851eb852p+13, 0x1.349ed288ce704p+9, -0x1.391e133333333p+19, 0x1.da7deb851eb85p+15,
        0x1.c59bc28f5c28fp+13, 0x1.d69a305532618p+9, -0x1.d1e5066666666p+18, 0x1.45faeb851eb85p+15, 0x1.ffc8b851eb852p+13, 0x1.51da3d70a3d71p+10,
        -0x1.6546466666666p+18, 0x1.921251eb851ecp+14, 0x1.12e428f5c28f6p+14, 0x1.cc874bc6a7efap+10, -0x1.1cf8800000000p+17, 0x1.e754083126e98p+12,
        0x1.1b53d70a3d70ap+14, 0x1.2c44ccccccccdp+11, -0x1.bb750cccccccdp+17, 0x1.8c91645a1cac1p+12, 0x1.1bc9666666666p+14, 0x1.78e7f7ced9168p+11,
        -0x1.93671eb851eb8p+15, -0x1.c50eed916872bp+12, 0x1.14f2e147ae148p+14, 0x1.cb0cbc6a7ef9ep+11, -0x1.7e30000000000p+16, -0x1.7e10f9db22d0ep+12,
        0x1.0862c28f5c28fp+14, 0x1.0ff7a9fbe76c9p+12, -0x1.70d9851eb851fp+15, -0x1.4aeaa3d70a3d7p+13, 0x1.f088e147ae148p+13, 0x1.3b44083126e98p+12,
        -0x1.6b687ae147ae1p+14, -0x1.7326147ae147bp+13, 0x1.c9c7d70a3d70ap+13, 0x1.665a20c49ba5ep+12, -0x1.dbf30e5604189p+12, -0x1.72e30a3d70a3dp+13,
        0x1.a10570a3d70a4p+13, 0x1.9085374bc6a7fp+12, -0x1.68e7e147ae148p+14, -0x1.2e8fb020c49bap+13, 0x1.79135c28f5c29p+13, 0x1.b94d9db22d0e5p+12,
        -0x1.fa06ccccccccdp+13, -0x1.2854189374bc7p+13, 0x1.518eccccccccdp+13, 0x1.e07578d4fdf3bp+12, 0x1.03c5b22d0e560p+11, -0x1.2f92560418937p+13,
        0x1.2a0be353f7ceep+13, 0x1.02b95c28f5c29p+13, -0x1.f9eb99999999ap+13, -0x1.b0fc3126e978dp+12, 0x1.056945a1cac08p+13, 0x1.13ef810624dd3p+13,
        0x1.6ec28c154c986p+9, -0x1.d6d9645a1cac1p+12, 0x1.c57cb020c49bap+12, 0x1.23e9e353f7ceep+13, -0x1.6a94dd2f1a9fcp+10, -0x1.79b8e56041893p+12,
        0x1.8541e353f7ceep+12, 0x1.326d126e978d5p+13, -0x1.1be61eb851eb8p+14, -0x1.d5cbdf3b645a2p+11, 0x1.4ce0d916872b0p+12, 0x1.3f907ae147ae1p+13,
        -0x1.b426560418937p+10, -0x1.38f34bc6a7efap+12, 0x1.14d8a7ef9db23p+12, 0x1.4b608f5c28f5cp+13, -0x1.3cba28f5c28f6p+13, -0x1.983a147ae147bp+11,
        0x1.c06cbc6a7ef9ep+11, 0x1.557fc28f5c28fp+13, -0x1.898c7ae147ae1p+13, -0x1.42c04189374bcp+11, 0x1.5fd189374bc6ap+11, 0x1.5e14b851eb852p+13,
        -0x1.8e60666666666p+13, -0x1.062a04189374cp+11, 0x1.00dc4189374bcp+11, 0x1.64ff333333333p+13, -0x1.b4378f5c28f5cp+14, 0x1.2cf4467381d7ep+6,
        0x1.4c56353f7ced9p+10, 0x1.6a1947ae147aep+13, -0x1.0cb07ae147ae1p+14, -0x1.2db19a415f45ep+2, 0x1.0f01b089a0275p+9, 0x1.6d5e666666666p+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.66d2305532618p+9, 0x1.f22a0663c74fbp+4,
        0x0.0p+0, 0x0.0p+0, -0x1.1962ccccccccdp+14, 0x1.f87fec56d5cfbp+8, 0x1.240dd3fe1975fp-2, 0x1.cd898b2e9ccb8p-11,
        -0x1.89a5b22d0e560p+12, 0x1.125f2b020c49cp+10, 0x1.2a3e20ccff21bp+2, 0x1.52f0fe2f705b0p-6, -0x1.576f7851eb852p+16, 0x1.338afdf3b645ap+12,
        0x1.52b9ffd60e94fp+4, 0x1.039d5e4a38327p-3, -0x1.274599999999ap+17, 0x1.649851eb851ecp+13, 0x1.6a0fcce1c5825p+6, 0x1.615d4e8fb00bdp-1,
        -0x1.2f56d33333333p+18, 0x1.796a7ae147ae1p+14, 0x1.1d18240b78034p+8, 0x1.6a44284dfce31p+1, -0x1.07f369999999ap+19, 0x1.497d47ae147aep+15,
        0x1.72c813a92a305p+9, 0x1.30439ffd60e95p+3, -0x1.16a8a9999999ap+19, 0x1.be0d70a3d70a4p+15, 0x1.91f51eb851eb8p+10, 0x1.ace8d10f51acap+4,
        -0x1.a3c259999999ap+19, 0x1.301b5eb851eb8p+16, 0x1.75639db22d0e5p+11, 0x1.0158d79d0a676p+6, -0x1.ac4f533333333p+19, 0x1.4b7a3851eb852p+16,
        0x1.34748f5c28f5cp+12, 0x1.11b205bc01a37p+7, -0x1.8b9d2cccccccdp+19, 0x1.43832b851eb85p+16, 0x1.c5755810624ddp+12, 0x1.0411c432ca57ap+8,
        -0x1.45e9acccccccdp+19, 0x1.1d0e9eb851eb8p+16, 0x1.2f5aa7ef9db23p+13, 0x1.c096809d49518p+8, -0x1.4801500000000p+19, 0x1.f324a8f5c28f6p+15,
        0x1.78a15c28f5c29p+13, 0x1.64a2bd3c36113p+9, -0x1.5b2679999999ap+18, 0x1.3cda28f5c28f6p+15, 0x1.b6027ae147ae1p+13, 0x1.0925f3b645a1dp+10,
        -0x1.9703466666666p+18, 0x1.0705800000000p+15, 0x1.e338f5c28f5c3p+13, 0x1.736fced916873p+10, -0x1.028fe66666666p+17, 0x1.7902e147ae148p+13,
        0x1.fee35c28f5c29p+13, 0x1.f0720c49ba5e3p+10, -0x1.f508ccccccccdp+17, 0x1.8232a3d70a3d7p+13, 0x1.051accccccccdp+14, 0x1.3e068f5c28f5cp+11,
        -0x1.2ee84f5c28f5cp+16, -0x1.5b5dc28f5c28fp+11, 0x1.0344d70a3d70ap+14, 0x1.8a64ccccccccdp+11, -0x1.d9d8c28f5c28fp+15, -0x1.59c5be76c8b44p+12,
        0x1.f49f851eb851fp+13, 0x1.da686a7ef9db2p+11, -0x1.d600428f5c28fp+15, -0x1.adaa4189374bcp+12, 0x1.dc103d70a3d71p+13, 0x1.165fa9fbe76c9p+12,
        -0x1.2c367ae147ae1p+15, -0x1.1ad93d70a3d71p+13, 0x1.bd4cccccccccdp+13, 0x1.4003851eb851fp+12, -0x1.d690f5c28f5c3p+13, -0x1.44803d70a3d71p+13,
        0x1.99beccccccccdp+13, 0x1.6948c8b439581p+12, -0x1.2df85c28f5c29p+14, -0x1.22fb76c8b4396p+13, 0x1.74b90a3d70a3dp+13, 0x1.918076c8b4396p+12,
        -0x1.40fc189374bc7p+11, -0x1.2e253126e978dp+13, 0x1.4f867ae147ae1p+13, 0x1.b84a1cac08312p+12, -0x1.4df4666666666p+14, -0x1.c3ad2f1a9fbe7p+12,
        0x1.2ba43b645a1cbp+13, 0x1.dd2b89374bc6ap+12, -0x1.fa0db22d0e560p+11, -0x1.f58a7ae147ae1p+12, 0x1.083edd2f1a9fcp+13, 0x1.0004b020c49bap+13,
        -0x1.2408d70a3d70ap+13, -0x1.9686147ae147bp+12, 0x1.cbe3b645a1cacp+12, 0x1.1023fbe76c8b4p+13, 0x1.15b78d4fdf3b6p+10, -0x1.96263126e978dp+12,
        0x1.8b8d89374bc6ap+12, 0x1.1eec5810624ddp+13, -0x1.44aa28f5c28f6p+13, -0x1.14749fbe76c8bp+12, 0x1.51943d70a3d71p+12, 0x1.2c3efdf3b645ap+13,
        -0x1.05f76e978d4fep+13, -0x1.034b99999999ap+12, 0x1.1bbf78d4fdf3bp+12, 0x1.3839f3b645a1dp+13, -0x1.9144e147ae148p+13, -0x1.8f977ced91687p+11,
        0x1.cf5676c8b4396p+11, 0x1.42b147ae147aep+13, -0x1.f10a4dd2f1aa0p+12, -0x1.94c49ba5e353fp+11, 0x1.68e578d4fdf3bp+11, 0x1.4b8e000000000p+13,
        -0x1.3a7ea3d70a3d7p+14, -0x1.52a1fbe76c8b4p+10, 0x1.0922666666666p+11, 0x1.529cb851eb852p+13, -0x1.4d050a3d70a3dp+14, -0x1.903cc63f14120p+9,
        0x1.4f4851eb851ecp+10, 0x1.57ec000000000p+13, -0x1.dc4fae147ae14p+13, -0x1.b0fe00d1b7176p+7, 0x1.1e132617c1bdap+9, 0x1.5b28e147ae148p+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.5f7774bc6a7f0p+11, 0x1.08f04577d9557p+6, 0x0.0p+0, 0x0.0p+0,
        0x1.410ed916872b0p+11, 0x1.514cd4aa10e02p+6, 0x1.05e3a124a855fp-1, 0x1.2075f4d760823p-9, -0x1.393fc28f5c28fp+14, 0x1.17ff9db22d0e5p+10,
        0x1.30755ffe6d58dp+1, 0x1.b0b0f7da16b75p-7, -0x1.ccef333333333p+15, 0x1.e0d0fdf3b645ap+11, 0x1.22701b866e43bp+4, 0x1.e4f97edc7ef17p-4,
        -0x1.afaa19999999ap+16, 0x1.234510624dd2fp+13, 0x1.438ed1394317bp+6, 0x1.63d7eb0e0073cp-1, -0x1.b1e9000000000p+17, 0x1.3648147ae147bp+14,
        0x1.055d013a92a30p+8, 0x1.76c60cbf2b23ap+1, -0x1.8d07866666666p+18, 0x1.1573b33333333p+15, 0x1.5840be0ded289p+9, 0x1.3da8b4bf8fcd6p+3,
        -0x1.f18e99999999ap+18, 0x1.8509147ae147bp+15, 0x1.78e72b020c49cp+10, 0x1.c214467381d7ep+4, -0x1.356879999999ap+19, 0x1.e956d70a3d70ap+15,
        0x1.5cf63d70a3d71p+11, 0x1.0e6594af4f0d8p+6, -0x1.19cd833333333p+19, 0x1.ffa3f5c28f5c3p+15, 0x1.1a82c8b439581p+12, 0x1.1bd50b0f27bb3p+7,
        -0x1.1eaa7cccccccdp+19, 0x1.026799999999ap+16, 0x1.99532f1a9fbe7p+12, 0x1.092fcb923a29cp+8, -0x1.20e349999999ap+19, 0x1.dc82428f5c28fp+15,
        0x1.100ce76c8b439p+13, 0x1.c38fa43fe5c92p+8, -0x1.2f3ca66666666p+18, 0x1.495a99999999ap+15, 0x1.4dd68f5c28f5cp+13, 0x1.635a8f5c28f5cp+9,
        -0x1.685e8cccccccdp+18, 0x1.2558b33333333p+15, 0x1.8158ccccccccdp+13, 0x1.04c0000000000p+10, -0x1.e485800000000p+17, 0x1.6aeb1eb851eb8p+14,
        0x1.a8dc147ae147bp+13, 0x1.6abe147ae147bp+10, -0x1.2467d9999999ap+17, 0x1.72575c28f5c29p+13, 0x1.bf6051eb851ecp+13, 0x1.e1423d70a3d71p+10,
        -0x1.4c9b91eb851ecp+16, 0x1.0a7bdb22d0e56p+12, 0x1.c7c347ae147aep+13, 0x1.32ae8f5c28f5cp+11, -0x1.25fc400000000p+17, 0x1.fc650e5604189p+11,
        0x1.c5f95c28f5c29p+13, 0x1.7a2a24dd2f1aap+11, -0x1.bc831a9fbe76dp+11, -0x1.dcddba5e353f8p+12, 0x1.b7c0000000000p+13, 0x1.c5f3439581062p+11,
        -0x1.b102a3d70a3d7p+15, -0x1.1c3204189374cp+12, 0x1.a19ca3d70a3d7p+13, 0x1.0992c49ba5e35p+12, -0x1.856d5c28f5c29p+14, -0x1.d579db22d0e56p+12,
        0x1.87e970a3d70a4p+13, 0x1.30b6872b020c5p+12, -0x1.f86ef5c28f5c3p+14, -0x1.bb79b22d0e560p+12, 0x1.69aaa3d70a3d7p+13, 0x1.577d5c28f5c29p+12,
        0x1.f4574bc6a7efap+12, -0x1.2d55d2f1a9fbep+13, 0x1.4868ccccccccdp+13, 0x1.7d59c6a7ef9dbp+12, -0x1.8cf0c28f5c28fp+14, -0x1.76edd70a3d70ap+12,
        0x1.27f574bc6a7f0p+13, 0x1.a18a395810625p+12, -0x1.7f9083126e979p+10, -0x1.ddcbf7ced9168p+12, 0x1.07dae978d4fdfp+13, 0x1.c42f645a1cac1p+12,
        -0x1.db71c28f5c28fp+13, -0x1.5d4e4dd2f1aa0p+12, 0x1.d034d0e560419p+12, 0x1.e485e76c8b439p+12, 0x1.0cf6d0e560419p+11, -0x1.972cdd2f1a9fcp+12,
        0x1.9287be76c8b44p+12, 0x1.0144ccccccccdp+13, -0x1.1fb6c28f5c28fp+14, -0x1.d23c49ba5e354p+11, 0x1.59707ae147ae1p+12, 0x1.0edae76c8b439p+13,
        0x1.8aecdd2f1a9fcp+10, -0x1.4cb2ac083126fp+12, 0x1.216947ae147aep+12, 0x1.1b26ac083126fp+13, -0x1.f5b7ae147ae14p+13, -0x1.4d4c189374bc7p+11,
        0x1.db4c3126e978dp+11, 0x1.25c52f1a9fbe7p+13, -0x1.aa0af5c28f5c3p+13, -0x1.5b3d374bc6a7fp+11, 0x1.776e0c49ba5e3p+11, 0x1.2ef1a7ef9db23p+13,
        -0x1.2addfbe76c8b4p+13, -0x1.49d3df3b645a2p+11, 0x1.110428f5c28f6p+11, 0x1.36505e353f7cfp+13, -0x1.15e1c28f5c28fp+15, 0x1.7d3bfb15b573fp+9,
        0x1.68348b4395810p+10, 0x1.3bba000000000p+13, -0x1.08368f5c28f5cp+14, -0x1.60fdb22d0e560p+7, 0x1.1c178a0902de0p+9, 0x1.3f51c28f5c28fp+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.4a76353f7ced9p+11, 0x1.c8295e9e1b08ap+6,
        0x0.0p+0, 0x0.0p+0, -0x1.9a2fa9fbe76c9p+12, 0x1.e1aa7ef9db22dp+8, 0x1.7209aaa3ad18dp+0, 0x1.039d5f5d18f10p-7,
        -0x1.95f50a3d70a3dp+13, 0x1.925147ae147aep+10, 0x1.33044f1a1986cp+3, 0x1.27ac1e8175608p-4, -0x1.1690666666666p+16, 0x1.65e35810624ddp+12,
        0x1.5c9b813016484p+5, 0x1.a90766fc8e5b7p-2, -0x1.b493666666666p+16, 0x1.70f3333333333p+13, 0x1.44dcfaacd9e84p+7, 0x1.f71dc50ce4eadp+0,
        -0x1.c20ca66666666p+17, 0x1.641b70a3d70a4p+14, 0x1.c45a3d70a3d71p+8, 0x1.c3a64c2f837b5p+2, -0x1.43d1c66666666p+18, 0x1.0a8fdc28f5c29p+15,
        0x1.04a96872b020cp+10, 0x1.4edef1fddebd9p+4, -0x1.5fecc00000000p+18, 0x1.477d7ae147ae1p+15, 0x1.f3ff6c8b43958p+10, 0x1.a0e6e43aa79bcp+5,
        -0x1.7e71666666666p+18, 0x1.7159666666666p+15, 0x1.9df13f7ced917p+11, 0x1.bec3fe5c91d15p+6, -0x1.77656cccccccdp+18, 0x1.735dccccccccdp+15,
        0x1.3249c6a7ef9dbp+12, 0x1.a91404ea4a8c1p+7, -0x1.3373e66666666p+18, 0x1.497db851eb852p+15, 0x1.9c7476c8b4396p+12, 0x1.6e8c2f837b4a2p+8,
        -0x1.1fdaacccccccdp+18, 0x1.1ee6c28f5c28fp+15, 0x1.0170020c49ba6p+13, 0x1.230eb851eb852p+9, -0x1.6eada66666666p+17, 0x1.98b8f5c28f5c3p+14,
        0x1.2e0f22d0e5604p+13, 0x1.b0386f6944674p+9, -0x1.7ab7e66666666p+17, 0x1.49a6a3d70a3d7p+14, 0x1.51228f5c28f5cp+13, 0x1.2efd604189375p+10,
        -0x1.ef9d800000000p+16, 0x1.75671eb851eb8p+13, 0x1.690c000000000p+13, 0x1.95954fdf3b646p+10, -0x1.9735851eb851fp+15, 0x1.031a8f5c28f5cp+12,
        0x1.740f47ae147aep+13, 0x1.049d0e5604189p+11, -0x1.96d7000000000p+16, 0x1.170f126e978d5p+12, 0x1.765228f5c28f6p+13, 0x1.439051eb851ecp+11,
        -0x1.3622851eb851fp+14, -0x1.be37020c49ba6p+11, 0x1.6f1a000000000p+13, 0x1.86e5a1cac0831p+11, -0x1.245428f5c28f6p+15, -0x1.8272872b020c5p+11,
        0x1.600f70a3d70a4p+13, 0x1.cc3be76c8b439p+11, -0x1.c35dc28f5c28fp+14, -0x1.22aa1cac08312p+12, 0x1.4ce828f5c28f6p+13, 0x1.096ced916872bp+12,
        -0x1.868dfbe76c8b4p+12, -0x1.985c8f5c28f5cp+12, 0x1.34f2872b020c5p+13, 0x1.2ca28f5c28f5cp+12, -0x1.d25a147ae147bp+13, -0x1.5564e147ae148p+12,
        0x1.1b45d2f1a9fbep+13, 0x1.4f0ba5e353f7dp+12, -0x1.f7f0666666666p+13, -0x1.49d570a3d70a4p+12, 0x1.00f4df3b645a2p+13, 0x1.7068a3d70a3d7p+12,
        -0x1.96f67ae147ae1p+13, -0x1.505fa5e353f7dp+12, 0x1.ca13020c49ba6p+12, 0x1.9039374bc6a7fp+12, 0x1.cd378d4fdf3b6p+10, -0x1.7eb228f5c28f6p+12,
        0x1.902178d4fdf3bp+12, 0x1.adebeb851eb85p+12, -0x1.f393333333333p+13, -0x1.ca92c083126e9p+11, 0x1.5a4bd2f1a9fbep+12, 0x1.c90ab851eb852p+12,
        -0x1.924bdf3b645a2p+11, -0x1.236610624dd2fp+12, 0x1.2587a1cac0831p+12, 0x1.e1ca51eb851ecp+12, -0x1.b706666666666p+13, -0x1.6db2b851eb852p+11,
        0x1.e5264dd2f1aa0p+11, 0x1.f778ed916872bp+12, -0x1.c93d333333333p+13, -0x1.4d470a3d70a3dp+11, 0x1.8132c083126e9p+11, 0x1.05194dd2f1aa0p+13,
        -0x1.8f3ee147ae148p+13, -0x1.2cb56872b020cp+11, 0x1.1a4d47ae147aep+11, 0x1.0cb124dd2f1aap+13, -0x1.2468570a3d70ap+15, 0x1.862e353f7ced9p+9,
        0x1.70a2c083126e9p+10, 0x1.124d9ba5e353fp+13, -0x1.e3f451eb851ecp+13, -0x1.3c0c710cb295fp+8, 0x1.13fef0068db8cp+9, 0x1.15f32b020c49cp+13,
    },
    {
        -0x1.2bd8b593c0000p+39, 0x1.d4e3600000000p+22, 0x1.096147ae147aep+10, 0x1.050a2ca9ac365p+1, -0x1.71ec320000000p+30, -0x1.9180200000000p+20,
        0x1.782ef69446738p+9, 0x1.074080f98fa37p+1, 0x1.765bd0c000000p+30, -0x1.a01ebcccccccdp+19, 0x1.1fb79a6b50b0fp+8, 0x1.0f7564302b40fp+1,
        -0x1.1f415a8000000p+28, 0x1.afbff9999999ap+18, 0x1.d58d288ce703bp+7, 0x1.16e15011904b4p+1, -0x1.3daaee0000000p+24, 0x1.1c18170a3d70ap+16,
        0x1.af25fd8adab9fp+8, 0x1.3710667f90d9dp+1, 0x1.e225d00000000p+22, 0x1.94b8b851eb852p+13, 0x1.018542c3c9eedp+9, 0x1.7849cb252ce03p+1,
        0x1.face080000000p+21, 0x1.c2958f5c28f5cp+14, 0x1.32fe2eb1c432dp+9, 0x1.e7aeee957470fp+1, 0x1.91fad00000000p+21, 0x1.54c65c28f5c29p+15,
        0x1.8ff868db8bac7p+9, 0x1.557fe8ee6b830p+2, -0x1.d34cc00000000p+21, 0x1.70546b851eb85p+16, 0x1.1c7b126e978d5p+10, 0x1.03c5e9185cee1p+3,
        0x1.6c8b500000000p+21, 0x1.06bce66666666p+16, 0x1.a4a9db22d0e56p+10, 0x1.afca18bd66278p+3, -0x1.72aeb00000000p+20, 0x1.11cbf33333333p+17,
        0x1.39525e353f7cfp+11, 0x1.720476f2a5a47p+4, -0x1.388fa00000000p+21, 0x1.710e400000000p+17, 0x1.eebf95810624ep+11, 0x1.4dad38476f2a6p+5,
        -0x1.d33e000000000p+21, 0x1.da71400000000p+17, 0x1.82875c28f5c29p+12, 0x1.334c2a454de7fp+6, -0x1.92b9800000000p+21, 0x1.094a39999999ap+18,
        0x1.248d1eb851eb8p+13, 0x1.195ab9f559b3dp+7, -0x1.24267c0000000p+22, 0x1.3b7bb33333333p+18, 0x1.a9251eb851eb8p+13, 0x1.f4abd3c361134p+7,
        -0x1.3f92b00000000p+22, 0x1.46e50cccccccdp+18, 0x1.27d60a3d70a3dp+14, 0x1.ae600d1b71759p+8, -0x1.0931fc0000000p+22, 0x1.243139999999ap+18,
        0x1.83ef3d70a3d71p+14, 0x1.61ac0b780346ep+9, -0x1.1267a00000000p+22, 0x1.04e3acccccccdp+18, 0x1.df3847ae147aep+14, 0x1.140d604189375p+10,
        -0x1.629c280000000p+21, 0x1.6351333333333p+17, 0x1.174af0a3d70a4p+15, 0x1.99cf5c28f5c29p+10, -0x1.182ec80000000p+21, 0x1.e6ac19999999ap+16,
        0x1.3446d1eb851ecp+15, 0x1.21209ba5e353fp+11, -0x1.ed9be00000000p+20, 0x1.2d47451eb851fp+16, 0x1.45c128f5c28f6p+15, 0x1.85fb4bc6a7efap+11,
        -0x1.1fbac33333333p+19, 0x1.ffe645a1cac08p+11, 0x1.498f666666666p+15, 0x1.f93c49ba5e354p+11, -0x1.1cd3400000000p+20, 0x1.09c7d70a3d70ap+13,
        0x1.4331fae147ae1p+15, 0x1.3b4bc6a7ef9dbp+12, -0x1.814a59999999ap+17, -0x1.3e068f5c28f5cp+15, 0x1.33ed8a3d70a3dp+15, 0x1.7e0d6c8b43958p+12,
        -0x1.98d6e66666666p+17, -0x1.302723d70a3d7p+15, 0x1.1dfd000000000p+15, 0x1.c20d645a1cac1p+12, -0x1.01c5b9999999ap+18, -0x1.1928bd70a3d71p+15,
        0x1.065feb851eb85p+15, 0x1.032c189374bc7p+13, 0x1.01b13b645a1cbp+13, -0x1.662a19999999ap+15, 0x1.d8eeae147ae14p+14, 0x1.24e1d2f1a9fbep+13,
        -0x1.f70270a3d70a4p+15, -0x1.17d2570a3d70ap+15, 0x1.a56870a3d70a4p+14, 0x1.455bc28f5c28fp+13, -0x1.1f3be147ae148p+16, -0x1.e7c35c28f5c29p+14,
        0x1.75033d70a3d71p+14, 0x1.647d99999999ap+13, 0x1.cf973851eb852p+15, -0x1.06fde147ae148p+15, 0x1.45f3147ae147bp+14, 0x1.81f028f5c28f6p+13,
        -0x1.1469147ae147bp+15, -0x1.58251eb851eb8p+14, 0x1.1c3cc28f5c28fp+14, 0x1.9d511eb851eb8p+13, -0x1.7dbcd70a3d70ap+14, -0x1.3592eb851eb85p+14,
        0x1.ee9199999999ap+13, 0x1.b6f347ae147aep+13, 0x1.276775c28f5c3p+15, -0x1.3e223d70a3d71p+14, 0x1.a8fdd70a3d70ap+13, 0x1.ce98b851eb852p+13,
        -0x1.01d551eb851ecp+14, -0x1.888d851eb851fp+13, 0x1.6e0e28f5c28f6p+13, 0x1.e41b333333333p+13, -0x1.35e799999999ap+14, -0x1.4e37c28f5c28fp+13,
        0x1.3b46e147ae148p+13, 0x1.f7edc28f5c28fp+13, 0x1.4a08147ae147bp+13, -0x1.614ca3d70a3d7p+13, 0x1.0b15ae147ae14p+13, 0x1.04f6666666666p+14,
        -0x1.533a1cac08312p+11, -0x1.ee8d439581062p+12, 0x1.c2796872b020cp+12, 0x1.0cf628f5c28f6p+14, -0x1.164e395810625p+12, -0x1.8fbcb020c49bap+12,
        0x1.7be8f1a9fbe77p+12, 0x1.141ec28f5c28fp+14, -0x1.ab34ed916872bp+12, -0x1.406789374bc6ap+12, 0x1.3d59df3b645a2p+12, 0x1.1a78e147ae148p+14,
        -0x1.361774bc6a7f0p+13, -0x1.fad8c49ba5e35p+11, 0x1.04b29fbe76c8bp+12, 0x1.2009000000000p+14, -0x1.233d6c8b43958p+12, -0x1.e617d70a3d70ap+11,
        0x1.9f5f645a1cac1p+11, 0x1.24ccd70a3d70ap+14, -0x1.2a5fa9fbe76c9p+13, -0x1.4524dd2f1a9fcp+11, 0x1.4054a3d70a3d7p+11, 0x1.28b90a3d70a3dp+14,
        -0x1.09c9b851eb852p+14, -0x1.544ea7ef9db23p+10, 0x1.d403645a1cac1p+10, 0x1.2bdc851eb851fp+14, -0x1.249851eb851ecp+14, -0x1.645d8793dd97fp+9,
        0x1.251d3f7ced917p+10, 0x1.2e310a3d70a3dp+14, -0x1.a5fce147ae148p+13, -0x1.497e4f765fd8bp+7, 0x1.eefa36e2eb1c4p+8, 0x1.2f9a7ae147ae1p+14,
        0x1.91db47c700000p+37, 0x1.da6d000000000p+20, -0x1.0350d844d013bp+8, 0x1.e6af2f2d14354p-1, -0x1.0907678c00000p+36, 0x1.a28fa40000000p+23,
        0x0.0p+0, 0x1.e541ced769080p-1, 0x1.3160838000000p+30, -0x1.5d3f5cccccccdp+19, 0x1.94cf0d844d014p+7, 0x1.05c0db2702a35p+0,
        -0x1.424bbd4000000p+28, 0x1.9dcb6cccccccdp+18, 0x1.24219652bd3c3p+7, 0x1.0e9a2c669057dp+0, 0x1.09c8910000000p+25, -0x1.45ce9eb851eb8p+15,
        0x1.12253f7ced917p+8, 0x1.3c217d2849cb2p+0, -0x1.74ccd80000000p+22, 0x1.4167051eb851fp+15, 0x1.2dff1a9fbe76dp+8, 0x1.847db2b346131p+0,
        0x1.9369c80000000p+22, 0x1.c2af333333333p+12, 0x1.81f972474538fp+8, 0x1.08d2674080f99p+1, 0x1.3348b9999999ap+19, 0x1.4ade9eb851eb8p+15,
        0x1.0049eb851eb85p+9, 0x1.824766c6de764p+1, -0x1.8c71100000000p+19, 0x1.f39c51eb851ecp+15, 0x1.83ad6d5cfaacep+9, 0x1.38b4916ca46e1p+2,
        -0x1.e909000000000p+19, 0x1.46f12e147ae14p+16, 0x1.30ecac083126fp+10, 0x1.146f9b994e1a4p+3, 0x1.e23a19999999ap+17, 0x1.8e7fccccccccdp+16,
        0x1.e406a7ef9db23p+10, 0x1.00f8df7a4e7abp+4, -0x1.76edb00000000p+21, 0x1.54b8ccccccccdp+17, 0x1.868bae147ae14p+11, 0x1.e79815a07b353p+4,
        -0x1.24cac80000000p+21, 0x1.935b733333333p+17, 0x1.3d88083126e98p+12, 0x1.d854ee392e1efp+5, -0x1.fa5c600000000p+21, 0x1.09aa666666666p+18,
        0x1.f0d6a3d70a3d7p+12, 0x1.c161e4f765fd9p+6, -0x1.0dd9800000000p+22, 0x1.2950466666666p+18, 0x1.7629d70a3d70ap+13, 0x1.a005604189375p+7,
        -0x1.2a3ce00000000p+22, 0x1.3af4200000000p+18, 0x1.0a0c147ae147bp+14, 0x1.7092f1a9fbe77p+8, -0x1.0407380000000p+22, 0x1.236259999999ap+18,
        0x1.63ed7ae147ae1p+14, 0x1.3650b780346dcp+9, -0x1.11fa2c0000000p+22, 0x1.099479999999ap+18, 0x1.bfa2c28f5c28fp+14, 0x1.ee5c0b780346ep+9,
        -0x1.7285580000000p+21, 0x1.756a99999999ap+17, 0x1.08bb147ae147bp+15, 0x1.753d916872b02p+10, -0x1.1927380000000p+21, 0x1.fc41666666666p+16,
        0x1.2752147ae147bp+15, 0x1.0afd916872b02p+11, -0x1.9e00300000000p+20, 0x1.2646ee147ae14p+16, 0x1.3a6ca8f5c28f6p+15, 0x1.6c06f9db22d0ep+11,
        -0x1.1434b00000000p+20, 0x1.be5accccccccdp+14, 0x1.413b7ae147ae1p+15, 0x1.dba7439581062p+11, -0x1.5807400000000p+19, -0x1.303f8d4fdf3b6p+12,
        0x1.3cbf333333333p+15, 0x1.2b52c49ba5e35p+12, -0x1.618999999999ap+18, -0x1.a4f5eb851eb85p+14, 0x1.2f6ef5c28f5c3p+15, 0x1.6caca3d70a3d7p+12,
        -0x1.8d18f9999999ap+18, -0x1.c90f3d70a3d71p+14, 0x1.1c7cb33333333p+15, 0x1.b01bfbe76c8b4p+12, -0x1.ba7f99999999ap+16, -0x1.505475c28f5c3p+15,
        0x1.051cb33333333p+15, 0x1.f43e20c49ba5ep+12, 0x1.be52d916872b0p+11, -0x1.526e333333333p+15, 0x1.d6f95c28f5c29p+14, 0x1.1b9745a1cac08p+13,
        -0x1.babf19999999ap+16, -0x1.f7e8e147ae148p+14, 0x1.a6070a3d70a3dp+14, 0x1.3c05ae147ae14p+13, 0x1.28828f5c28f5cp+10, -0x1.0e0c23d70a3d7p+15,
        0x1.767b333333333p+14, 0x1.5b48147ae147bp+13, -0x1.84fd75c28f5c3p+15, -0x1.a088f5c28f5c3p+14, 0x1.4933c28f5c28fp+14, 0x1.78d747ae147aep+13,
        0x1.f1aa8f5c28f5cp+13, -0x1.9f28333333333p+14, 0x1.1efac28f5c28fp+14, 0x1.94a51eb851eb8p+13, 0x1.068ef3b645a1dp+13, -0x1.4bc2b851eb852p+14,
        0x1.f18547ae147aep+13, 0x1.ae64666666666p+13, -0x1.980328f5c28f6p+14, -0x1.e4fce147ae148p+13, 0x1.af7eb851eb852p+13, 0x1.c63628f5c28f6p+13,
        0x1.8571c28f5c28fp+13, -0x1.ed9a7ae147ae1p+13, 0x1.7334147ae147bp+13, 0x1.dc33d70a3d70ap+13, -0x1.a02eb43958106p+12, -0x1.6528147ae147bp+13,
        0x1.3dd7851eb851fp+13, 0x1.f0290a3d70a3dp+13, 0x1.e219db22d0e56p+10, -0x1.3d73eb851eb85p+13, 0x1.0f81851eb851fp+13, 0x1.012970a3d70a4p+14,
        -0x1.f6b3d70a3d70ap+13, -0x1.b5ed645a1cac1p+12, 0x1.cdc94fdf3b646p+12, 0x1.0958000000000p+14, 0x1.ab84b851eb852p+12, -0x1.ebc47ae147ae1p+12,
        0x1.831f374bc6a7fp+12, 0x1.10b2333333333p+14, -0x1.12ab28f5c28f6p+14, -0x1.06b620c49ba5ep+12, 0x1.4260666666666p+12, 0x1.17201eb851eb8p+14,
        0x1.b0e995810624ep+12, -0x1.6f42872b020c5p+12, 0x1.06bb333333333p+12, 0x1.1ccb333333333p+14, -0x1.f38c28f5c28f6p+13, -0x1.2ad56872b020cp+11,
        0x1.a7d65e353f7cfp+11, 0x1.218d851eb851fp+14, -0x1.78bc72b020c4ap+12, -0x1.8ce91eb851eb8p+11, 0x1.4a00fdf3b645ap+11, 0x1.25a028f5c28f6p+14,
        -0x1.21531eb851eb8p+14, -0x1.31320c49ba5e3p+10, 0x1.e2bc5a1cac083p+10, 0x1.28d6f5c28f5c3p+14, -0x1.65ebae147ae14p+14, -0x1.871ac710cb296p+8,
        0x1.3089db22d0e56p+10, 0x1.2b417ae147ae1p+14, -0x1.dae0000000000p+13, -0x1.a547d805e5f31p+4, 0x1.e38295e9e1b09p+8, 0x1.2cb970a3d70a4p+14,
        -0x1.af45907680000p+41, 0x1.a025250000000p+25, 0x1.6379eb851eb85p+10, 0x1.2bb7b6bb12902p-2, 0x1.7a49955000000p+31, -0x1.1872e33333333p+19,
        0x0.0p+0, 0x1.41fb7c0cc0d8ap-2, -0x1.9ab5d80000000p+21, 0x1.89b49fbe76c8bp+12, 0x0.0p+0, 0x1.3f20bb616a7e2p-2,
        -0x1.7b90ad4000000p+28, 0x1.beac333333333p+18, 0x1.8592c8c5004fbp+1, 0x1.3fb2e0927c6eep-2, 0x1.5be44b0000000p+25, -0x1.0e31800000000p+16,
        0x1.9323a29c779a7p+6, 0x1.96796114edcddp-2, -0x1.74d35c0000000p+24, 0x1.4d0c3d70a3d71p+16, 0x1.aa49a02752546p+6, 0x1.eaf74cd31769bp-2,
        0x1.5523d40000000p+22, -0x1.0404e978d4fdfp+12, 0x1.83620c49ba5e3p+7, 0x1.863428fc788c0p-1, 0x1.71306147ae148p+16, 0x1.987de147ae148p+14,
        0x1.ffac985f06f69p+7, 0x1.398fc504816f0p+0, 0x1.df4d0a3d70a3dp+14, 0x1.22e099999999ap+15, 0x1.9a90b780346dcp+8, 0x1.18e0d23d4f15ep+1,
        -0x1.5797f9999999ap+19, 0x1.cdcdd70a3d70ap+15, 0x1.5932a64c2f838p+9, 0x1.102c0e7bc3c5cp+2, -0x1.0d3a766666666p+19, 0x1.4433428f5c28fp+16,
        0x1.2b26147ae147bp+10, 0x1.1646045baf534p+3, -0x1.0b84480000000p+21, 0x1.06da666666666p+17, 0x1.053ad916872b0p+11, 0x1.21f7c45cbbc2cp+4,
        -0x1.f990900000000p+20, 0x1.5485c00000000p+17, 0x1.c4fd99999999ap+11, 0x1.3033333333333p+5, -0x1.ed01e80000000p+21, 0x1.df8a19999999ap+17,
        0x1.794ec49ba5e35p+12, 0x1.367ed288ce704p+6, -0x1.cb30500000000p+21, 0x1.0c2b200000000p+18, 0x1.2baebc6a7ef9ep+13, 0x1.31fac710cb296p+7,
        -0x1.34405c0000000p+22, 0x1.33d84cccccccdp+18, 0x1.bca3eb851eb85p+13, 0x1.1cf26809d4952p+8, -0x1.ec61c80000000p+21, 0x1.18f4466666666p+18,
        0x1.342f7ae147ae1p+14, 0x1.f4c858793dd98p+8, -0x1.d464100000000p+21, 0x1.fe09733333333p+17, 0x1.8d4d000000000p+14, 0x1.9c2d5cfaacd9fp+9,
        -0x1.a0edc80000000p+21, 0x1.9e920cccccccdp+17, 0x1.e170a3d70a3d7p+14, 0x1.3f5c395810625p+10, -0x1.1454f00000000p+21, 0x1.0e714cccccccdp+17,
        0x1.1258851eb851fp+15, 0x1.d39f5c28f5c29p+10, -0x1.6ecd200000000p+20, 0x1.3e16f5c28f5c3p+16, 0x1.285ff0a3d70a4p+15, 0x1.44b051eb851ecp+11,
        -0x1.8dee000000000p+20, 0x1.a8c751eb851ecp+15, 0x1.3364e147ae148p+15, 0x1.aea547ae147aep+11, -0x1.524779999999ap+18, -0x1.86083d70a3d71p+13,
        0x1.31de70a3d70a4p+15, 0x1.12ab2b020c49cp+12, -0x1.d45f666666666p+18, -0x1.b59feb851eb85p+13, 0x1.27323d70a3d71p+15, 0x1.51d1126e978d5p+12,
        -0x1.b9fdf9999999ap+18, -0x1.61fbf5c28f5c3p+14, 0x1.17c6800000000p+15, 0x1.93db99999999ap+12, -0x1.f0e98f5c28f5cp+14, -0x1.4e7f147ae147bp+15,
        0x1.028fd70a3d70ap+15, 0x1.d721e353f7ceep+12, -0x1.4b5eb33333333p+17, -0x1.fd651eb851eb8p+14, 0x1.d670a3d70a3d7p+14, 0x1.0ccc3f7ced917p+13,
        0x1.15185a1cac083p+11, -0x1.2a66a8f5c28f6p+15, 0x1.a6f247ae147aep+14, 0x1.2d5f6a7ef9db2p+13, -0x1.c85347ae147aep+15, -0x1.d13470a3d70a4p+14,
        0x1.786b99999999ap+14, 0x1.4ca2ccccccccdp+13, -0x1.ce46851eb851fp+15, -0x1.9cf3e147ae148p+14, 0x1.4c80e147ae148p+14, 0x1.6a7c000000000p+13,
        0x1.21aaa3d70a3d7p+16, -0x1.d2567ae147ae1p+14, 0x1.21b6666666666p+14, 0x1.8692ccccccccdp+13, -0x1.39bbf5c28f5c3p+15, -0x1.0ae33d70a3d71p+14,
        0x1.f9c5eb851eb85p+13, 0x1.a08ca3d70a3d7p+13, -0x1.a9ad333333333p+14, -0x1.f75b5c28f5c29p+13, 0x1.b91347ae147aep+13, 0x1.b8edc28f5c28fp+13,
        0x1.0905570a3d70ap+15, -0x1.12b670a3d70a4p+14, 0x1.7a75d70a3d70ap+13, 0x1.cf61eb851eb85p+13, -0x1.2f6f666666666p+14, -0x1.3e06e147ae148p+13,
        0x1.456570a3d70a4p+13, 0x1.e3b4666666666p+13, -0x1.94de8f5c28f5cp+13, -0x1.276e89374bc6ap+13, 0x1.1758395810625p+13, 0x1.f6635c28f5c29p+13,
        0x1.58bea3d70a3d7p+13, -0x1.30afb43958106p+13, 0x1.d7597ced91687p+12, 0x1.039d28f5c28f6p+14, -0x1.992d5c28f5c29p+13, -0x1.68ede76c8b439p+12,
        0x1.8d32a7ef9db23p+12, 0x1.0b10e147ae148p+14, -0x1.922051eb851ecp+12, -0x1.5f6d0624dd2f2p+12, 0x1.4bb6f1a9fbe77p+12, 0x1.11bb51eb851ecp+14,
        -0x1.384076c8b4396p+12, -0x1.29cb89374bc6ap+12, 0x1.0ebf5810624ddp+12, 0x1.1786f5c28f5c3p+14, -0x1.15f81cac08312p+12, -0x1.e6b6e147ae148p+11,
        0x1.b12e147ae147bp+11, 0x1.1c768f5c28f5cp+14, -0x1.8357eb851eb85p+13, -0x1.28d178d4fdf3bp+11, 0x1.529b0a3d70a3dp+11, 0x1.20937ae147ae1p+14,
        -0x1.17f6a3d70a3d7p+14, -0x1.6ed79db22d0e5p+10, 0x1.f1b72b020c49cp+10, 0x1.23ea333333333p+14, -0x1.4218851eb851fp+14, -0x1.571aca57a786cp+9,
        0x1.37ec083126e98p+10, 0x1.266470a3d70a4p+14, -0x1.cad170a3d70a4p+13, -0x1.18178d4fdf3b6p+7, 0x1.0494083126e98p+9, 0x1.27e547ae147aep+14,
        0x1.308f67c300000p+40, -0x1.1f50620000000p+24, -0x1.0273126e978d5p+9, 0x1.68cd89603b7f0p-5, -0x1.ebc612d000000p+32, 0x1.6c95600000000p+20,
        0x0.0p+0, 0x1.28dcf8beee11fp-5, 0x1.e447500000000p+25, -0x1.e74028f5c28f6p+14, 0x0.0p+0, 0x1.643c5a7948406p-5,
        -0x1.014d1f0000000p+26, 0x1.535c23d70a3d7p+16, 0x0.0p+0, 0x1.5b19fcab61c31p-5, -0x1.02c6400000000p+20, 0x1.b27bb645a1cacp+10,
        0x1.c816d0917d6b6p+4, 0x1.ed3fdee82d507p-5, 0x1.d8cbd80000000p+21, -0x1.92536c8b43958p+12, 0x1.ca5072085b185p+4, 0x1.74388150cd77fp-4,
        -0x1.f1bf700000000p+20, 0x1.b04cb851eb852p+13, 0x1.2852f1a9fbe77p+5, 0x1.144fa05143bf7p-3, 0x1.a787f00000000p+20, 0x1.f322c3c9eecc0p+9,
        0x1.112f861a60d45p+6, 0x1.0b2d468a280c9p-2, -0x1.3d64000000000p+20, 0x1.a205f5c28f5c3p+14, 0x1.d91f212d77319p+6, 0x1.05c0de8200f6ap-1,
        -0x1.ae5d39999999ap+18, 0x1.ec100a3d70a3dp+14, 0x1.07dbb2fec56d6p+8, 0x1.428da7f3cf701p+0, -0x1.987f500000000p+19, 0x1.9b75333333333p+15,
        0x1.089df06f69446p+9, 0x1.9143c7d5ed070p+1, -0x1.82f5a66666666p+19, 0x1.36416b851eb85p+16, 0x1.0621cac083127p+10, 0x1.edad7d7c2ca15p+2,
        -0x1.0218400000000p+21, 0x1.067d400000000p+17, 0x1.fa1116872b021p+10, 0x1.25adc0980b242p+4, -0x1.84e4300000000p+21, 0x1.75d60cccccccdp+17,
        0x1.d8d753f7ced91p+11, 0x1.53187e7c06e1ap+5, -0x1.7231b80000000p+21, 0x1.bd478cccccccdp+17, 0x1.98e88b4395810p+12, 0x1.719ad96a6a012p+6,
        -0x1.16d2d00000000p+22, 0x1.14ade00000000p+18, 0x1.45cdd70a3d70ap+13, 0x1.75451eb851eb8p+7, -0x1.9ae1d00000000p+21, 0x1.0259066666666p+18,
        0x1.dfba147ae147bp+13, 0x1.5f34467381d7ep+8, -0x1.10ed380000000p+22, 0x1.0d5cecccccccdp+18, 0x1.44ff851eb851fp+14, 0x1.313c04ea4a8c1p+9,
        -0x1.0f7c000000000p+21, 0x1.70700cccccccdp+17, 0x1.98f1b851eb852p+14, 0x1.efb5119ce075fp+9, -0x1.64c3c00000000p+21, 0x1.55ede66666666p+17,
        0x1.e0a1e147ae148p+14, 0x1.77621cac08312p+10, -0x1.6b0b700000000p+20, 0x1.6a7791eb851ecp+16, 0x1.0b9e8a3d70a3dp+15, 0x1.0d00e56041893p+11,
        -0x1.117b800000000p+20, 0x1.a6ede66666666p+15, 0x1.1aaae147ae148p+15, 0x1.6da66e978d4fep+11, -0x1.d37e1cccccccdp+19, 0x1.901a70a3d70a4p+14,
        0x1.1fe219999999ap+15, 0x1.dbbc9ba5e353fp+11, -0x1.c9e4933333333p+18, -0x1.17c9d916872b0p+13, 0x1.1af9800000000p+15, 0x1.2a32083126e98p+12,
        -0x1.8831400000000p+17, -0x1.90f8c28f5c28fp+14, 0x1.0e035c28f5c29p+15, 0x1.69b78d4fdf3b6p+12, -0x1.15e4b33333333p+18, -0x1.7857147ae147bp+14,
        0x1.fa0ec28f5c28fp+14, 0x1.aadb53f7ced91p+12, -0x1.7f917d70a3d71p+16, -0x1.081a23d70a3d7p+15, 0x1.d1a847ae147aep+14, 0x1.ec8def9db22d1p+12,
        -0x1.970a851eb851fp+14, -0x1.09dea8f5c28f6p+15, 0x1.a5377ae147ae1p+14, 0x1.168fe56041893p+13, -0x1.ed9c19999999ap+15, -0x1.b721851eb851fp+14,
        0x1.79c0ccccccccdp+14, 0x1.35d6147ae147bp+13, -0x1.501f4cccccccdp+15, -0x1.9a21a3d70a3d7p+14, 0x1.4fa1d70a3d70ap+14, 0x1.53e0b851eb852p+13,
        0x1.e0fa99999999ap+15, -0x1.b74fe147ae148p+14, 0x1.26a0e147ae148p+14, 0x1.704e3d70a3d71p+13, -0x1.24a959999999ap+16, -0x1.d39fc28f5c28fp+13,
        0x1.03097ae147ae1p+14, 0x1.8ad6000000000p+13, 0x1.5ab2666666666p+13, -0x1.2d8070a3d70a4p+14, 0x1.c39547ae147aep+13, 0x1.a3dfc28f5c28fp+13,
        0x1.7ace47ae147aep+14, -0x1.ffaf99999999ap+13, 0x1.84ce7ae147ae1p+13, 0x1.baccb851eb852p+13, -0x1.4acd75c28f5c3p+15, -0x1.11a8c49ba5e35p+13,
        0x1.51110a3d70a3dp+13, 0x1.cfca51eb851ecp+13, 0x1.3914b851eb852p+14, -0x1.8a7e147ae147bp+13, 0x1.20558b4395810p+13, 0x1.e331851eb851fp+13,
        -0x1.dce599999999ap+13, -0x1.c27fced916873p+12, 0x1.e9c8147ae147bp+12, 0x1.f47bc28f5c28fp+13, -0x1.970010624dd2fp+10, -0x1.ce2d604189375p+12,
        0x1.9e1ea7ef9db23p+12, 0x1.0210c28f5c28fp+14, -0x1.cd10189374bc7p+12, -0x1.5b9116872b021p+12, 0x1.5947c28f5c28fp+12, 0x1.08f951eb851ecp+14,
        -0x1.a45e3d70a3d71p+12, -0x1.27458d4fdf3b6p+12, 0x1.1bdda5e353f7dp+12, 0x1.0f0747ae147aep+14, -0x1.1dc378d4fdf3bp+12, -0x1.fd5b3b645a1cbp+11,
        0x1.c801eb851eb85p+11, 0x1.14380a3d70a3dp+14, -0x1.2855e147ae148p+14, -0x1.e7709374bc6a8p+10, 0x1.6541604189375p+11, 0x1.188d666666666p+14,
        -0x1.95c43d70a3d71p+13, -0x1.20ee0c49ba5e3p+11, 0x1.016b6c8b43958p+11, 0x1.1c1428f5c28f6p+14, -0x1.8eab5c28f5c29p+14, -0x1.b0a32ca57a787p+7,
        0x1.41e820c49ba5ep+10, 0x1.1e9aa3d70a3d7p+14, -0x1.f41b0a3d70a3dp+13, -0x1.55adefc7a3982p+5, 0x1.00224a8c154cap+9, 0x1.202ab851eb852p+14,
        -0x1.57ee685f00000p+37, 0x1.3f02b00000000p+21, 0x1.2a02d38476f2ap+6, 0x1.ff849ecf7d451p-9, 0x1.8d830fc000000p+30, -0x1.34a599999999ap+18,
        0x0.0p+0, 0x1.48d5422275870p-8, -0x1.7d1259999999ap+18, 0x1.54cf26e978d50p+12, -0x1.b920a73f748a1p+1, 0x1.b671a7c94366ap-9,
        -0x1.4aa7180000000p+21, 0x1.174a5e353f7cfp+12, 0x0.0p+0, 0x1.6d5eb95a0f7c3p-9, -0x1.19b3d00000000p+20, 0x1.733a76c8b4396p+11,
        0x1.328205ff1d81fp+1, 0x1.ff849ecf7d451p-9, 0x1.51ae266666666p+18, 0x1.d2352a8438088p+3, 0x1.3405c03361566p+2, 0x1.12070b038b9d2p-7,
        0x1.6ad51eb851eb8p+14, 0x1.a490624dd2f1bp+10, 0x1.da4f9c1f85d74p+2, 0x1.1b2966abb09d7p-6, -0x1.695d87ae147aep+16, 0x1.b46570a3d70a4p+11,
        0x1.e389df1172ef1p+3, 0x1.5688cdc46e847p-5, -0x1.646028f5c28f6p+13, 0x1.57b09fbe76c8bp+12, 0x1.08c4fa05143bfp+5, 0x1.cf902b5bce5cfp-4,
        0x1.fc49ccccccccdp+17, 0x1.2d4c353f7ced9p+13, 0x1.27072324c8366p+6, 0x1.40d731aa9cf72p-2, -0x1.439d300000000p+20, 0x1.2398d70a3d70ap+15,
        0x1.69bf972474539p+7, 0x1.ca23c6aea59a6p-1, -0x1.abfee66666666p+18, 0x1.6aacc7ae147aep+15, 0x1.dd5765fd8adacp+8, 0x1.72a697aeddce8p+1,
        -0x1.8f91700000000p+20, 0x1.67bc3851eb852p+16, 0x1.06c90624dd2f2p+10, 0x1.06455000c953ap+3, -0x1.f29ac00000000p+20, 0x1.08bf59999999ap+17,
        0x1.1568e56041893p+11, 0x1.5d928e0c9d9d3p+4, -0x1.5e1d780000000p+21, 0x1.724b0cccccccdp+17, 0x1.086cb020c49bap+12, 0x1.a8e85db76b3bcp+5,
        -0x1.9c68e00000000p+21, 0x1.c3fe8cccccccdp+17, 0x1.ca92a7ef9db23p+12, 0x1.d77c84b5dcc64p+6, -0x1.9d0cc00000000p+21, 0x1.e572d9999999ap+17,
        0x1.6820000000000p+13, 0x1.dca504816f007p+7, -0x1.b8e1680000000p+21, 0x1.e911333333333p+17, 0x1.01fdc28f5c28fp+14, 0x1.b876c226809d5p+8,
        -0x1.4ae9700000000p+21, 0x1.92c48cccccccdp+17, 0x1.5377666666666p+14, 0x1.77418fc504817p+9, -0x1.0bd0000000000p+21, 0x1.406a733333333p+17,
        0x1.9dba0a3d70a3dp+14, 0x1.282e04189374cp+10, -0x1.cd1ea00000000p+20, 0x1.dce4b33333333p+16, 0x1.dac6ccccccccdp+14, 0x1.b611cac083127p+10,
        -0x1.2039d00000000p+20, 0x1.0913c7ae147aep+16, 0x1.01efdc28f5c29p+15, 0x1.3261ba5e353f8p+11, -0x1.bd47d66666666p+19, 0x1.0fce9eb851eb8p+15,
        0x1.0b78851eb851fp+15, 0x1.97e2a7ef9db23p+11, -0x1.b0d9d33333333p+18, 0x1.4d8d1eb851eb8p+9, 0x1.0b0d0a3d70a3dp+15, 0x1.04704189374bcp+12,
        -0x1.45fd933333333p+18, -0x1.76ceb851eb852p+13, 0x1.02df8f5c28f5cp+15, 0x1.40d96c8b43958p+12, -0x1.82a2d9999999ap+17, -0x1.5edf000000000p+14,
        0x1.eb07851eb851fp+14, 0x1.7fcc083126e98p+12, -0x1.19ec333333333p+17, -0x1.9835666666666p+14, 0x1.c8ef0a3d70a3dp+14, 0x1.bfcb4fdf3b646p+12,
        -0x1.9615e66666666p+16, -0x1.af300a3d70a3dp+14, 0x1.a25b1eb851eb8p+14, 0x1.ff976c8b43958p+12, 0x1.ae9974bc6a7f0p+12, -0x1.e0fad70a3d70ap+14,
        0x1.792be147ae148p+14, 0x1.1f02126e978d5p+13, -0x1.25886147ae148p+16, -0x1.5dfaf5c28f5c3p+14, 0x1.5154ae147ae14p+14, 0x1.3d03eb851eb85p+13,
        0x1.4ca1b851eb852p+15, -0x1.9eb81eb851eb8p+14, 0x1.2ab10a3d70a3dp+14, 0x1.59bf99999999ap+13, -0x1.f36aae147ae14p+15, -0x1.ec54b851eb852p+13,
        0x1.0768000000000p+14, 0x1.74b799999999ap+13, 0x1.2b816b851eb85p+15, -0x1.41c599999999ap+14, 0x1.cc80147ae147bp+13, 0x1.8e2f70a3d70a4p+13,
        -0x1.4630a8f5c28f6p+15, -0x1.63bbae147ae14p+13, 0x1.90ea8f5c28f5cp+13, 0x1.a59d99999999ap+13, 0x1.ea3a8f5c28f5cp+13, -0x1.be6bc28f5c28fp+13,
        0x1.5a6feb851eb85p+13, 0x1.bb6e666666666p+13, -0x1.f18a8f5c28f5cp+13, -0x1.1f857ae147ae1p+13, 0x1.290cc083126e9p+13, 0x1.cf2e000000000p+13,
        0x1.267df3b645a1dp+13, -0x1.334e4bc6a7efap+13, 0x1.fa75d70a3d70ap+12, 0x1.e12e51eb851ecp+13, -0x1.45377ae147ae1p+14, -0x1.5846fdf3b645ap+12,
        0x1.ae27c28f5c28fp+12, 0x1.f144147ae147bp+13, 0x1.6f506a7ef9db2p+11, -0x1.b50d4fdf3b646p+12, 0x1.67701cac08312p+12, 0x1.ffbf47ae147aep+13,
        -0x1.3aa428f5c28f6p+13, -0x1.12c1f7ced9168p+12, 0x1.27ab74bc6a7f0p+12, 0x1.0623f5c28f5c3p+14, -0x1.33ae47ae147aep+13, -0x1.db16872b020c5p+11,
        0x1.de13439581062p+11, 0x1.0b93333333333p+14, -0x1.ca22b851eb852p+13, -0x1.540f020c49ba6p+11, 0x1.72e8189374bc7p+11, 0x1.101f7ae147ae1p+14,
        -0x1.61b028f5c28f6p+13, -0x1.3988dd2f1a9fcp+11, 0x1.0ab78d4fdf3b6p+11, 0x1.13c0e147ae148p+14, -0x1.b3bc000000000p+14, -0x1.53da3c21187e8p+3,
        0x1.5636c8b439581p+10, 0x1.1661b851eb852p+14, -0x1.0fa10a3d70a3dp+14, -0x1.66e70e2c12ad8p+5, 0x1.1acd97f62b6aep+9, 0x1.18108f5c28f5cp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.064ec00000000p+22, 0x1.00f8e147ae148p+12, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x1.244bc77b3f969p-11, -0x1.1083866666666p+19, 0x1.bd7083126e979p+10, 0x0.0p+0, 0x1.244bc77b3f969p-11,
        0x1.681299999999ap+17, -0x1.79195e9e1b08ap+8, 0x1.785058dde7a74p+0, 0x1.6d5eb95a0f7c3p-9, -0x1.81f7b33333333p+18, 0x1.6e6bc6a7ef9dbp+11,
        0x1.3c19e30014f8bp+1, 0x1.91e834dd2c6b7p-8, 0x1.000ac66666666p+18, -0x1.687923a29c77ap+6, 0x1.2f8f16f4384bap+3, 0x1.d1d8c57e79d89p-6,
        -0x1.3133b33333333p+17, 0x1.a7f595810624ep+12, 0x1.3d154c985f06fp+4, 0x1.38d91ce7416d3p-4, -0x1.245669999999ap+19, 0x1.2c27eb851eb85p+14,
        0x1.23dad18d25eddp+6, 0x1.3447eb511c524p-2, -0x1.ce4f200000000p+18, 0x1.f946333333333p+14, 0x1.d36872b020c4ap+7, 0x1.3b46455eaee20p+0,
        -0x1.3ba5400000000p+20, 0x1.090cccccccccdp+16, 0x1.30e532617c1bep+9, 0x1.0c63d3e4ef028p+2, -0x1.9ac7f00000000p+20, 0x1.a2a999999999ap+16,
        0x1.6b5999999999ap+10, 0x1.9c013a92a3055p+3, -0x1.2585e80000000p+21, 0x1.3588e66666666p+17, 0x1.7a39810624dd3p+11, 0x1.15950dae3e6c5p+5,
        -0x1.8008c80000000p+21, 0x1.93a5400000000p+17, 0x1.5f3fba5e353f8p+12, 0x1.4d0faacd9e83ep+6, -0x1.4ac9280000000p+21, 0x1.ae0c8cccccccdp+17,
        0x1.2299bc6a7ef9ep+13, 0x1.65fe353f7ced9p+7, -0x1.cd44600000000p+21, 0x1.e6bc19999999ap+17, 0x1.b20599999999ap+13, 0x1.5a0ff2e48e8a7p+8,
        -0x1.1e1be00000000p+21, 0x1.7e6319999999ap+17, 0x1.27ee333333333p+14, 0x1.32cca57a786c2p+9, -0x1.16b9380000000p+21, 0x1.4fab266666666p+17,
        0x1.71cf51eb851ecp+14, 0x1.f29f5f6fd21ffp+9, -0x1.d5c5400000000p+20, 0x1.f75c4cccccccdp+16, 0x1.b209eb851eb85p+14, 0x1.79f73b645a1cbp+10,
        -0x1.c33b766666666p+19, 0x1.079659999999ap+16, 0x1.def428f5c28f6p+14, 0x1.0d99ba5e353f8p+11, -0x1.093e600000000p+20, 0x1.8fb38f5c28f5cp+15,
        0x1.f89bae147ae14p+14, 0x1.6c74083126e98p+11, -0x1.c45becccccccdp+18, 0x1.ebe6a7ef9db23p+12, 0x1.ff8e333333333p+14, 0x1.d81a2d0e56042p+11,
        -0x1.3b7a99999999ap+18, -0x1.b498189374bc7p+12, 0x1.f4dda3d70a3d7p+14, 0x1.2639604189375p+12, -0x1.e369b33333333p+17, -0x1.f2ff99999999ap+13,
        0x1.df7e666666666p+14, 0x1.6365ba5e353f8p+12, -0x1.0d380cccccccdp+17, -0x1.733499999999ap+14, 0x1.c196f5c28f5c3p+14, 0x1.a22efdf3b645ap+12,
        -0x1.5d3a851eb851fp+16, -0x1.948e0a3d70a3dp+14, 0x1.9e1a147ae147bp+14, 0x1.e120ed916872bp+12, -0x1.a34e666666666p+14, -0x1.a87da3d70a3d7p+14,
        0x1.780b666666666p+14, 0x1.0f8d76c8b4396p+13, -0x1.afc1dc28f5c29p+15, -0x1.62b751eb851ecp+14, 0x1.5229000000000p+14, 0x1.2d961eb851eb8p+13,
        -0x1.094b10624dd2fp+13, -0x1.676bae147ae14p+14, 0x1.2cfb7ae147ae1p+14, 0x1.4a6e7ae147ae1p+13, -0x1.b1ca7ae147ae1p+13, -0x1.2e99f5c28f5c3p+14,
        0x1.097a333333333p+14, 0x1.65b2f5c28f5c3p+13, 0x1.bb635810624ddp+12, -0x1.163f7ae147ae1p+14, 0x1.d169c28f5c28fp+13, 0x1.7f4b333333333p+13,
        -0x1.bb2970a3d70a4p+14, -0x1.8b38000000000p+13, 0x1.969947ae147aep+13, 0x1.9717d70a3d70ap+13, 0x1.4707851eb851fp+14, -0x1.c305851eb851fp+13,
        0x1.5fc3d70a3d70ap+13, 0x1.ad30000000000p+13, -0x1.51015c28f5c29p+14, -0x1.09c172b020c4ap+13, 0x1.2fac70a3d70a4p+13, 0x1.c148ccccccccdp+13,
        -0x1.a34bfbe76c8b4p+12, -0x1.12aa353f7ced9p+13, 0x1.0471353f7ced9p+13, 0x1.d3c2e147ae148p+13, -0x1.a70c083126e98p+10, -0x1.e383a1cac0831p+12,
        0x1.b737439581062p+12, 0x1.e45547ae147aep+13, -0x1.1797e76c8b439p+12, -0x1.7c31374bc6a7fp+12, 0x1.6f3595810624ep+12, 0x1.f3015c28f5c29p+13,
        -0x1.79c651eb851ecp+13, -0x1.13786e978d4fep+12, 0x1.2ffdef9db22d1p+12, 0x1.ffe6666666666p+13, -0x1.0d51f5c28f5c3p+13, -0x1.0259d70a3d70ap+12,
        0x1.e98e8f5c28f5cp+11, 0x1.0588d70a3d70ap+14, -0x1.1619851eb851fp+13, -0x1.9f6ef1a9fbe77p+11, 0x1.7aa4083126e98p+11, 0x1.0a2db851eb852p+14,
        -0x1.288528f5c28f6p+14, -0x1.985f0a3d70a3dp+10, 0x1.1629ba5e353f8p+11, 0x1.0de251eb851ecp+14, -0x1.0037800000000p+15, 0x1.cb9c432ca57a8p+7,
        0x1.63d6d916872b0p+10, 0x1.10aae147ae148p+14, -0x1.cfef5c28f5c29p+13, -0x1.203be0ded288dp+8, 0x1.0711b3d07c84bp+9, 0x1.1265eb851eb85p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.8db28f5c28f5cp+15, 0x1.9b10f9096bb99p+8,
        0x0.0p+0, 0x0.0p+0, 0x1.7cd547ae147aep+14, 0x1.59b62b6ae7d56p+7, 0x1.19569f4906035p+0, 0x1.244bcaeadb91cp-9,
        -0x1.9a3c147ae147bp+15, 0x1.cbc25e353f7cfp+10, 0x1.b5270b06c43f6p+1, 0x1.48d5466df8810p-7, -0x1.9439b33333333p+16, 0x1.576cc49ba5e35p+12,
        0x1.128d4fdf3b646p+4, 0x1.f1d1132d8447ap-5, -0x1.74d8533333333p+18, 0x1.0413f5c28f5c3p+14, 0x1.17069595feda6p+6, 0x1.45fa80643e6e0p-2,
        -0x1.00dfccccccccdp+19, 0x1.0b4feb851eb85p+15, 0x1.e7dd97f62b6aep+7, 0x1.73ef6b5d462c3p+0, -0x1.3a9fb00000000p+20, 0x1.1ab15eb851eb8p+16,
        0x1.5b0292a305532p+9, 0x1.588854cdb7ae5p+2, -0x1.cc29500000000p+20, 0x1.c448b33333333p+16, 0x1.acc322d0e5604p+10, 0x1.147f972474539p+4,
        -0x1.f90e400000000p+20, 0x1.2cc9733333333p+17, 0x1.bd9b8d4fdf3b6p+11, 0x1.79abc408d8ec9p+5, -0x1.49bfb00000000p+21, 0x1.7ff1f33333333p+17,
        0x1.92242d0e56042p+12, 0x1.bd5374bc6a7f0p+6, -0x1.6405e00000000p+21, 0x1.a0f0333333333p+17, 0x1.43df5c28f5c29p+13, 0x1.d2c83e425aee6p+7,
        -0x1.345be80000000p+21, 0x1.80c159999999ap+17, 0x1.d29d0a3d70a3dp+13, 0x1.b78c8b4395810p+8, -0x1.dfec700000000p+20, 0x1.3fd359999999ap+17,
        0x1.312de147ae148p+14, 0x1.77ce353f7ced9p+9, -0x1.9e8b900000000p+20, 0x1.00f9400000000p+17, 0x1.722e333333333p+14, 0x1.2809ba5e353f8p+10,
        -0x1.1292800000000p+20, 0x1.52d6a66666666p+16, 0x1.a5f247ae147aep+14, 0x1.b3f70a3d70a3dp+10, -0x1.b83a533333333p+19, 0x1.b8dcf5c28f5c3p+15,
        0x1.c89f000000000p+14, 0x1.2ef71a9fbe76dp+11, -0x1.6e88d9999999ap+19, 0x1.d9221eb851eb8p+14, 0x1.d9d2000000000p+14, 0x1.916db22d0e560p+11,
        -0x1.2560ccccccccdp+17, -0x1.b403db22d0e56p+12, 0x1.d8241eb851eb8p+14, 0x1.fe99a1cac0831p+11, -0x1.a5378cccccccdp+18, -0x1.ac004ea4a8c15p+8,
        0x1.ca96333333333p+14, 0x1.393ae147ae148p+12, -0x1.4671028f5c28fp+16, -0x1.683828f5c28f6p+14, 0x1.b344e147ae148p+14, 0x1.75dd7ced91687p+12,
        -0x1.f7b5666666666p+15, -0x1.6897f5c28f5c3p+14, 0x1.93ef666666666p+14, 0x1.b2f3439581062p+12, -0x1.fd4a6147ae148p+15, -0x1.5444333333333p+14,
        0x1.731aae147ae14p+14, 0x1.efb2ccccccccdp+12, -0x1.f26b4cccccccdp+15, -0x1.4268a3d70a3d7p+14, 0x1.511f99999999ap+14, 0x1.15ad24dd2f1aap+13,
        0x1.73fe9e1b089a0p+8, -0x1.5ef20a3d70a3dp+14, 0x1.2e0b28f5c28f6p+14, 0x1.3288eb851eb85p+13, -0x1.67ce99999999ap+14, -0x1.17578f5c28f5cp+14,
        0x1.0c50c28f5c28fp+14, 0x1.4df9851eb851fp+13, -0x1.03489db22d0e5p+13, -0x1.035eeb851eb85p+14, 0x1.d99b0a3d70a3dp+13, 0x1.67f1c28f5c28fp+13,
        0x1.881aca57a786cp+9, -0x1.cc09c28f5c28fp+13, 0x1.9e9c3d70a3d71p+13, 0x1.8039c28f5c28fp+13, -0x1.229e47ae147aep+14, -0x1.5b103d70a3d71p+13,
        0x1.6974f5c28f5c3p+13, 0x1.96bea3d70a3d7p+13, 0x1.1526c8b439581p+12, -0x1.626c8f5c28f5cp+13, 0x1.381f374bc6a7fp+13, 0x1.ab8b333333333p+13,
        -0x1.438270a3d70a4p+14, -0x1.d321be76c8b44p+12, 0x1.0bb01a9fbe76dp+13, 0x1.be6b70a3d70a4p+13, 0x1.8f1b70a3d70a4p+13, -0x1.20cf000000000p+13,
        0x1.c49395810624ep+12, 0x1.cf8af5c28f5c3p+13, -0x1.d76a7ae147ae1p+13, -0x1.321bd2f1a9fbep+12, 0x1.7d39df3b645a2p+12, 0x1.dea03d70a3d71p+13,
        -0x1.cbbcb851eb852p+13, -0x1.1af7ae147ae14p+12, 0x1.3dacb43958106p+12, 0x1.ec203d70a3d71p+13, -0x1.f00b3b645a1cbp+11, -0x1.31d92b020c49cp+12,
        0x1.fc1947ae147aep+11, 0x1.f7c799999999ap+13, -0x1.51d30a3d70a3dp+13, -0x1.8cd65e353f7cfp+11, 0x1.899d0e5604189p+11, 0x1.00b07ae147ae1p+14,
        -0x1.3cdf0a3d70a3dp+14, -0x1.9cb5b22d0e560p+10, 0x1.22c3439581062p+11, 0x1.048f147ae147bp+14, -0x1.d047a3d70a3d7p+14, -0x1.ad8adab9f559bp+7,
        0x1.73b45a1cac083p+10, 0x1.07787ae147ae1p+14, -0x1.1ff2e147ae148p+14, -0x1.b93caea747d80p+5, 0x1.279020c49ba5ep+9, 0x1.0946d70a3d70ap+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.830a7ef9db22dp+10, 0x1.d29e59f2ba9d2p+5, 0x0.0p+0, 0x0.0p+0, -0x1.4c5f000000000p+15, 0x1.14b8000000000p+10,
        0x1.c63d01e90e4bfp-2, 0x1.244bcaeadb91cp-10, -0x1.e34f570a3d70ap+15, 0x1.b29f851eb851fp+11, 0x1.1d6d3d859c8c9p+3, 0x1.04537c28f0643p-5,
        -0x1.d4d6800000000p+17, 0x1.828a51eb851ecp+13, 0x1.7e88d8ec95bffp+5, 0x1.e2f936b822f1ap-3, -0x1.eca82cccccccdp+18, 0x1.db6dae147ae14p+14,
        0x1.917f7ced91687p+7, 0x1.4dd40ee06d938p+0, -0x1.09fc400000000p+20, 0x1.ef64051eb851fp+15, 0x1.3fffbb2fec56dp+9, 0x1.5eab68cef672cp+2,
        -0x1.2bc8700000000p+20, 0x1.70d96b851eb85p+16, 0x1.982f3b645a1cbp+10, 0x1.28a62cba732dfp+4, -0x1.c22cd00000000p+20, 0x1.0daf800000000p+17,
        0x1.aa5b333333333p+11, 0x1.987d75e2046c7p+5, -0x1.06ad300000000p+21, 0x1.4562800000000p+17, 0x1.83ae72b020c4ap+12, 0x1.e55532617c1bep+6,
        -0x1.f291100000000p+20, 0x1.4df2266666666p+17, 0x1.34294fdf3b646p+13, 0x1.f9b374bc6a7f0p+7, -0x1.eba7000000000p+20, 0x1.3e38f33333333p+17,
        0x1.b557851eb851fp+13, 0x1.d5ae48e8a71dep+8, -0x1.2b6ae00000000p+20, 0x1.dfa5000000000p+16, 0x1.1a4be147ae148p+14, 0x1.8c52786c22681p+9,
        -0x1.5993e00000000p+20, 0x1.ace6000000000p+16, 0x1.528aa3d70a3d7p+14, 0x1.33b23d70a3d71p+10, -0x1.8024e66666666p+19, 0x1.f2cc1eb851eb8p+15,
        0x1.7ea61eb851eb8p+14, 0x1.c00ea7ef9db23p+10, -0x1.3b37b00000000p+19, 0x1.3f0c0f5c28f5cp+15, 0x1.999b851eb851fp+14, 0x1.33e3ced916873p+11,
        -0x1.bce2066666666p+18, 0x1.1801eb851eb85p+14, 0x1.a55ef5c28f5c3p+14, 0x1.93c570a3d70a4p+11, -0x1.6a042b851eb85p+16, -0x1.94c753f7ced91p+12,
        0x1.a22ce147ae148p+14, 0x1.fce10e5604189p+11, -0x1.1de6066666666p+18, -0x1.071c8b4395810p+10, 0x1.9674851eb851fp+14, 0x1.3604189374bc7p+12,
        -0x1.dbb1666666666p+16, -0x1.d9c0e147ae148p+13, 0x1.8328666666666p+14, 0x1.701a3d70a3d71p+12, -0x1.e9aae147ae148p+14, -0x1.3e721eb851eb8p+14,
        0x1.67e547ae147aep+14, 0x1.aac4c49ba5e35p+12, -0x1.452263d70a3d7p+16, -0x1.ffa651eb851ecp+13, 0x1.4a8c5c28f5c29p+14, 0x1.e4d9b22d0e560p+12,
        0x1.8308d70a3d70ap+14, -0x1.53015c28f5c29p+14, 0x1.2b9dccccccccdp+14, 0x1.0ee7fbe76c8b4p+13, -0x1.fbfb47ae147aep+15, -0x1.a119851eb851fp+13,
        0x1.0daf333333333p+14, 0x1.2a40a7ef9db23p+13, 0x1.4e6024dd2f1aap+12, -0x1.0cebf5c28f5c3p+14, 0x1.e081d70a3d70ap+13, 0x1.448ef5c28f5c3p+13,
        -0x1.b0c03d70a3d71p+13, -0x1.9e57851eb851fp+13, 0x1.a73e28f5c28f6p+13, 0x1.5d3aa3d70a3d7p+13, 0x1.1f28c49ba5e35p+12, -0x1.8e5570a3d70a4p+13,
        0x1.72c5d70a3d70ap+13, 0x1.745051eb851ecp+13, -0x1.e373666666666p+14, -0x1.00a3020c49ba6p+13, 0x1.435d851eb851fp+13, 0x1.89a947ae147aep+13,
        0x1.4d3c000000000p+14, -0x1.6610147ae147bp+13, 0x1.1597083126e98p+13, 0x1.9d610a3d70a3dp+13, -0x1.da4347ae147aep+14, -0x1.326fb645a1cacp+12,
        0x1.db7b3f7ced917p+12, 0x1.af05eb851eb85p+13, 0x1.523ea7ef9db23p+12, -0x1.e965ef9db22d1p+12, 0x1.90cee978d4fdfp+12, 0x1.bf2347ae147aep+13,
        -0x1.1ad8c28f5c28fp+14, -0x1.03e9b22d0e560p+12, 0x1.4bbd6872b020cp+12, 0x1.cd2370a3d70a4p+13, -0x1.2cba92a305532p+8, -0x1.4fab810624dd3p+12,
        0x1.0bb224dd2f1aap+12, 0x1.d9610a3d70a3dp+13, -0x1.546e000000000p+14, -0x1.0fbd99999999ap+11, 0x1.a4af333333333p+11, 0x1.e3850a3d70a3dp+13,
        -0x1.d86b333333333p+13, -0x1.4bf4395810625p+11, 0x1.337645a1cac08p+11, 0x1.ebde000000000p+13, -0x1.0622c7ae147aep+15, 0x1.3ddac471b4784p+6,
        0x1.87f50e5604189p+10, 0x1.f1f028f5c28f6p+13, -0x1.28533d70a3d71p+14, -0x1.bbc1d7dbf4880p+6, 0x1.35b5a5119ce07p+9, 0x1.f5c6147ae147bp+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.d43c9374bc6a8p+12, 0x1.1573f141205bcp+8, 0x0.0p+0, 0x0.0p+0,
        -0x1.62f63851eb852p+15, 0x1.d7d4083126e98p+10, 0x1.5f5821294573ap+1, 0x1.5b1a0209c57bap-7, -0x1.d957b851eb852p+15, 0x1.52b5ef9db22d1p+12,
        0x1.85a2291fb3fa7p+4, 0x1.0e9a2c669057dp-3, -0x1.1a0dccccccccdp+18, 0x1.2289147ae147bp+14, 0x1.b990cb295e9e2p+6, 0x1.95e73be3dbdd1p-1,
        -0x1.27c0166666666p+19, 0x1.40d87ae147ae1p+15, 0x1.9c618fc504817p+8, 0x1.e92e946801712p+1, -0x1.a581e9999999ap+19, 0x1.0a62e147ae148p+16,
        0x1.20220c49ba5e3p+10, 0x1.c41782d38476fp+3, -0x1.2aae500000000p+20, 0x1.83f5c28f5c28fp+16, 0x1.3ff676c8b4396p+11, 0x1.4bca42aed1394p+5,
        -0x1.4746800000000p+20, 0x1.d00c4cccccccdp+16, 0x1.2b15851eb851fp+12, 0x1.98561e4f765fep+6, -0x1.452d300000000p+20, 0x1.eb7c000000000p+16,
        0x1.e332083126e98p+12, 0x1.b13013a92a305p+7, -0x1.51f1400000000p+20, 0x1.e1fe333333333p+16, 0x1.5bf5d70a3d70ap+13, 0x1.9730ebedfa440p+8,
        -0x1.50cb633333333p+19, 0x1.5f3f6b851eb85p+16, 0x1.c6470a3d70a3dp+13, 0x1.5aa7aacd9e83ep+9, -0x1.2890f00000000p+20, 0x1.747011eb851ecp+16,
        0x1.13d70a3d70a3dp+14, 0x1.0eb604189374cp+10, -0x1.9030800000000p+18, 0x1.5abc333333333p+15, 0x1.3ad1147ae147bp+14, 0x1.8d2a0c49ba5e3p+10,
        -0x1.7abc533333333p+18, 0x1.0240c28f5c28fp+15, 0x1.52c299999999ap+14, 0x1.11d9fbe76c8b4p+11, -0x1.8b12d9999999ap+18, 0x1.5cf599999999ap+14,
        0x1.614f147ae147bp+14, 0x1.6884d4fdf3b64p+11, -0x1.5e41d9999999ap+17, 0x1.e68bc6a7ef9dbp+10, 0x1.6355000000000p+14, 0x1.c8cf53f7ced91p+11,
        -0x1.d9a5bd70a3d71p+15, -0x1.e795810624dd3p+12, 0x1.5a73b851eb852p+14, 0x1.17a6b020c49bap+12, -0x1.37e5800000000p+17, -0x1.26ee7ef9db22dp+12,
        0x1.4c91b851eb852p+14, 0x1.4ce18d4fdf3b6p+12, -0x1.831a800000000p+15, -0x1.b0ec51eb851ecp+13, 0x1.392a1eb851eb8p+14, 0x1.8380f1a9fbe77p+12,
        -0x1.b8451eb851eb8p+13, -0x1.e0fa147ae147bp+13, 0x1.20f97ae147ae1p+14, 0x1.b9d8d4fdf3b64p+12, -0x1.2f9a0a3d70a3dp+15, -0x1.8af3851eb851fp+13,
        0x1.084e47ae147aep+14, 0x1.ef2228f5c28f6p+12, -0x1.c51728f5c28f6p+14, -0x1.8e6eccccccccdp+13, 0x1.de7b5c28f5c29p+13, 0x1.117d4189374bcp+13,
        0x1.b45224dd2f1aap+11, -0x1.ad9f47ae147aep+13, 0x1.aad6f5c28f5c3p+13, 0x1.2a4a5e353f7cfp+13, -0x1.95711eb851eb8p+13, -0x1.4a10e147ae148p+13,
        0x1.7a1251eb851ecp+13, 0x1.41a35c28f5c29p+13, -0x1.23396c8b43958p+13, -0x1.2d57000000000p+13, 0x1.4cd3d70a3d70ap+13, 0x1.5790ccccccccdp+13,
        -0x1.3367624dd2f1bp+13, -0x1.0624f1a9fbe77p+13, 0x1.21d5f5c28f5c3p+13, 0x1.6be5c28f5c28fp+13, -0x1.749c8f5c28f5cp+13, -0x1.bff995810624ep+12,
        0x1.f2ab5810624ddp+12, 0x1.7e8599999999ap+13, 0x1.457c083126e98p+10, -0x1.c849ef9db22d1p+12, 0x1.a5af74bc6a7f0p+12, 0x1.8f53c28f5c28fp+13,
        -0x1.786e147ae147bp+14, -0x1.db3a6e978d4fep+11, 0x1.612a2d0e56042p+12, 0x1.9e2accccccccdp+13, 0x1.0ae2353f7ced9p+11, -0x1.782ef5c28f5c3p+12,
        0x1.1d685a1cac083p+12, 0x1.ab3f333333333p+13, -0x1.8239666666666p+14, -0x1.07ffb645a1cacp+11, 0x1.c0ef1a9fbe76dp+11, 0x1.b60a000000000p+13,
        -0x1.a18b851eb851fp+13, -0x1.85d8ed916872bp+11, 0x1.485f22d0e5604p+11, 0x1.bef75c28f5c29p+13, -0x1.1aaeeb851eb85p+15, 0x1.796a64c2f837bp+7,
        0x1.a7a2f1a9fbe77p+10, 0x1.c57199999999ap+13, -0x1.5690d70a3d70ap+14, -0x1.4f9ae924f227dp+3, 0x1.59fa8c154c986p+9, 0x1.c99f70a3d70a4p+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.cbbb4a2339c0fp+7, 0x1.2eb0941c8216cp+4, 0x0.0p+0, 0x0.0p+0, -0x1.839628f5c28f6p+13, 0x1.0b4068db8bac7p+9,
        0x1.0b1374510ab49p-2, 0x1.244bcaeadb91cp-10, -0x1.f2d6b851eb852p+13, 0x1.b376872b020c5p+10, 0x1.c213f077ccc03p+2, 0x1.4d666ff688072p-5,
        -0x1.914499999999ap+16, 0x1.cc133b645a1cbp+12, 0x1.3a12e1ef73c0cp+5, 0x1.35fe619a4ecb4p-2, -0x1.9268c00000000p+17, 0x1.12d8a3d70a3d7p+14,
        0x1.5d445a1cac083p+7, 0x1.bb02d59d55e6cp+0, -0x1.94a3f9999999ap+18, 0x1.1271a8f5c28f6p+15, 0x1.11bf559b3d07dp+9, 0x1.c69b7bf1e8e61p+2,
        -0x1.fb3f19999999ap+18, 0x1.990399999999ap+15, 0x1.51222d0e56042p+10, 0x1.6f1e4f765fd8bp+4, -0x1.60dc966666666p+19, 0x1.18cba66666666p+16,
        0x1.533a9fbe76c8bp+11, 0x1.e2c1450efdc9cp+5, -0x1.91964cccccccdp+19, 0x1.41c1d1eb851ecp+16, 0x1.25ed3b645a1cbp+12, 0x1.100f837b4a234p+7,
        -0x1.193cd66666666p+19, 0x1.263c11eb851ecp+16, 0x1.bcdf333333333p+12, 0x1.0cba305532618p+8, -0x1.7d8ed9999999ap+19, 0x1.3694c28f5c28fp+16,
        0x1.302047ae147aep+13, 0x1.da185f06f6944p+8, -0x1.c8c3133333333p+18, 0x1.bdd12e147ae14p+15, 0x1.8004147ae147bp+13, 0x1.80b3da5119ce0p+9,
        -0x1.4c8de66666666p+18, 0x1.5206d70a3d70ap+15, 0x1.c21ce147ae148p+13, 0x1.2103c6a7ef9dbp+10, -0x1.658b8cccccccdp+18, 0x1.138fc28f5c28fp+15,
        0x1.f74bc28f5c28fp+13, 0x1.98af1a9fbe76dp+10, -0x1.9080333333333p+17, 0x1.1954ccccccccdp+14, 0x1.0d4e7ae147ae1p+14, 0x1.134b126e978d5p+11,
        -0x1.53c90cccccccdp+17, 0x1.3258cac083127p+13, 0x1.1510147ae147bp+14, 0x1.6348b43958106p+11, -0x1.4d660f5c28f5cp+15, -0x1.bbd27ef9db22dp+10,
        0x1.1491ccccccccdp+14, 0x1.ba8cf5c28f5c3p+11, -0x1.cad3000000000p+16, 0x1.29fc8b4395810p+8, 0x1.0eb57ae147ae1p+14, 0x1.0b5add2f1a9fcp+12,
        -0x1.d52b70a3d70a4p+15, -0x1.9101d2f1a9fbep+12, 0x1.03f9851eb851fp+14, 0x1.3b75a5e353f7dp+12, -0x1.3b95c28f5c28fp+13, -0x1.430d70a3d70a4p+13,
        0x1.e7a0000000000p+13, 0x1.6c24c8b439581p+12, -0x1.3bde800000000p+15, -0x1.ec689ba5e353fp+12, 0x1.c3f9c28f5c28fp+13, 0x1.9c67604189375p+12,
        -0x1.4a31e147ae148p+14, -0x1.2863f9db22d0ep+13, 0x1.9dc4147ae147bp+13, 0x1.cbe7020c49ba6p+12, 0x1.43a11eb851eb8p+11, -0x1.4602a3d70a3d7p+13,
        0x1.74b0000000000p+13, 0x1.f9ad53f7ced91p+12, -0x1.9e5b147ae147bp+14, -0x1.b451db22d0e56p+12, 0x1.4d78a3d70a3d7p+13, 0x1.1290353f7ced9p+13,
        -0x1.7fa1645a1cac1p+12, -0x1.051ffbe76c8b4p+13, 0x1.2678fbe76c8b4p+13, 0x1.27243b645a1cbp+13, -0x1.76fe3d70a3d71p+13, -0x1.a9352b020c49cp+12,
        0x1.ff8424dd2f1aap+12, 0x1.3a20ccccccccdp+13, -0x1.410b89374bc6ap+12, -0x1.9ce778d4fdf3bp+12, 0x1.b5c4ac083126fp+12, 0x1.4b75c28f5c28fp+13,
        -0x1.11ee72b020c4ap+13, -0x1.49e58d4fdf3b6p+12, 0x1.70ce147ae147bp+12, 0x1.5af4147ae147bp+13, -0x1.6a3828f5c28f6p+14, -0x1.9fad6872b020cp+11,
        0x1.30dd645a1cac1p+12, 0x1.689d70a3d70a4p+13, -0x1.b3dd47ae147aep+12, -0x1.247410624dd2fp+12, 0x1.dca774bc6a7f0p+11, 0x1.745af5c28f5c3p+13,
        -0x1.57918f5c28f5cp+14, -0x1.07a8bc6a7ef9ep+11, 0x1.5fb70a3d70a3dp+11, 0x1.7da7ae147ae14p+13, -0x1.4aaf570a3d70ap+15, 0x1.c734d6a161e4fp+8,
        0x1.cd03f7ced9168p+10, 0x1.84bbc28f5c28fp+13, -0x1.4d4fd70a3d70ap+14, -0x1.c093a92a30553p+7, 0x1.668e8db8bac71p+9, 0x1.8944f5c28f5c3p+13,
    },
    {
        -0x1.72b231aee0000p+44, 0x1.5ab885c000000p+28, 0x1.9458ccccccccdp+13, 0x1.2faedbb59ddc2p+5, 0x1.15d3505c00000p+37, -0x1.d649200000000p+24,
        0x1.599d89374bc6ap+11, 0x1.3149aaa3ad18dp+5, -0x1.4fe52b8a00000p+35, 0x1.a8e9300000000p+24, 0x1.cc88c49ba5e35p+10, 0x1.327694467381dp+5,
        0x1.bf96850000000p+30, -0x1.faa3700000000p+20, 0x1.5c6f3b645a1cbp+12, 0x1.4284039abf338p+5, 0x1.041dcb8000000p+27, 0x1.9e59800000000p+16,
        0x1.462dae147ae14p+12, 0x1.5c1ac471b4784p+5, -0x1.3464b10000000p+25, 0x1.971f4cccccccdp+18, 0x1.70649fbe76c8bp+12, 0x1.8a366a5508701p+5,
        -0x1.2e095e0000000p+24, 0x1.31af933333333p+18, 0x1.af7cf9db22d0ep+12, 0x1.db239d5e4a383p+5, 0x1.db249a0000000p+25, 0x1.0623a3d70a3d7p+15,
        0x1.f35c04189374cp+12, 0x1.2f31eb851eb85p+6, -0x1.8e6aa60000000p+24, 0x1.09149cccccccdp+19, 0x1.3156c8b439581p+13, 0x1.9398793dd97f6p+6,
        0x1.9c155c0000000p+22, 0x1.547c800000000p+18, 0x1.8e02147ae147bp+13, 0x1.1f5ac710cb296p+7, -0x1.b101880000000p+22, 0x1.f7bd4cccccccdp+18,
        0x1.00cef5c28f5c3p+14, 0x1.a6f119ce075f7p+7, -0x1.1e1bea0000000p+23, 0x1.15af466666666p+19, 0x1.51f4e147ae148p+14, 0x1.40b94af4f0d84p+8,
        -0x1.14080c0000000p+23, 0x1.1a92166666666p+19, 0x1.b6feccccccccdp+14, 0x1.ec5ec56d5cfabp+8, -0x1.4376180000000p+23, 0x1.1f556cccccccdp+19,
        0x1.16be8f5c28f5cp+15, 0x1.78471de69ad43p+9, -0x1.3b1cac0000000p+23, 0x1.06dab33333333p+19, 0x1.575b051eb851fp+15, 0x1.1b1a5e353f7cfp+10,
        -0x1.222a5a0000000p+23, 0x1.b721c00000000p+18, 0x1.9636dc28f5c29p+15, 0x1.9f36b851eb852p+10, -0x1.816f780000000p+22, 0x1.29f799999999ap+18,
        0x1.cb1d99999999ap+15, 0x1.26c916872b021p+11, -0x1.737c000000000p+22, 0x1.b019d9999999ap+17, 0x1.f0e6dc28f5c29p+15, 0x1.93995810624ddp+11,
        -0x1.ce77800000000p+21, 0x1.6e738cccccccdp+16, 0x1.01ee9eb851eb8p+16, 0x1.0abb16872b021p+12, -0x1.fb42200000000p+20, 0x1.fea4c49ba5e35p+11,
        0x1.00fe2147ae148p+16, 0x1.54507ef9db22dp+12, -0x1.e7da400000000p+20, -0x1.935e7ae147ae1p+14, 0x1.f0671eb851eb8p+15, 0x1.a44c9374bc6a8p+12,
        -0x1.0a650cccccccdp+19, -0x1.4a4a851eb851fp+16, 0x1.d181947ae147bp+15, 0x1.f8937ced91687p+12, -0x1.07bec66666666p+19, -0x1.3b17f5c28f5c3p+16,
        0x1.aa9bf5c28f5c3p+15, 0x1.27103f7ced917p+13, -0x1.c3d9000000000p+18, -0x1.33c2547ae147bp+16, 0x1.80ed70a3d70a4p+15, 0x1.51b6ccccccccdp+13,
        0x1.5089eb851eb85p+15, -0x1.5a5d68f5c28f6p+16, 0x1.54eb000000000p+15, 0x1.7b58e147ae148p+13, -0x1.8294fae147ae1p+16, -0x1.09ffdeb851eb8p+16,
        0x1.2ae10a3d70a3dp+15, 0x1.a30d70a3d70a4p+13, -0x1.3c26851eb851fp+15, -0x1.d5cc3d70a3d71p+15, 0x1.0478e66666666p+15, 0x1.c8bc000000000p+13,
        0x1.8138f5c28f5c3p+14, -0x1.9b81c28f5c28fp+15, 0x1.c23099999999ap+14, 0x1.ec0947ae147aep+13, -0x1.0214e66666666p+16, -0x1.2fa1947ae147bp+15,
        0x1.8393ccccccccdp+14, 0x1.0663eb851eb85p+14, 0x1.50edae147ae14p+16, -0x1.379e51eb851ecp+15, 0x1.4b177ae147ae1p+14, 0x1.15860a3d70a3dp+14,
        -0x1.8e01f0a3d70a4p+15, -0x1.771a851eb851fp+14, 0x1.1b2e47ae147aep+14, 0x1.234928f5c28f6p+14, 0x1.1323a3d70a3d7p+15, -0x1.8a54eb851eb85p+14,
        0x1.e31eccccccccdp+13, 0x1.2ff3f5c28f5c3p+14, -0x1.c6c7000000000p+14, -0x1.f800b851eb852p+13, 0x1.9adf1eb851eb8p+13, 0x1.3b628f5c28f5cp+14,
        0x1.d2c970a3d70a4p+14, -0x1.0e4151eb851ecp+14, 0x1.5baa3d70a3d71p+13, 0x1.45c7f5c28f5c3p+14, -0x1.75c1a3d70a3d7p+14, -0x1.347ec083126e9p+13,
        0x1.265b7ae147ae1p+13, 0x1.4f0d1eb851eb8p+14, 0x1.9c147ae147ae1p+13, -0x1.5bed0a3d70a3dp+13, 0x1.efc2bc6a7ef9ep+12, 0x1.57707ae147ae1p+14,
        -0x1.ffde2d0e56042p+12, -0x1.bab578d4fdf3bp+12, 0x1.9f8ec49ba5e35p+12, 0x1.5ed5d70a3d70ap+14, 0x1.b6003afb7e910p+9, -0x1.9ea876c8b4396p+12,
        0x1.5b4353f7ced91p+12, 0x1.656d147ae147bp+14, -0x1.c331020c49ba6p+12, -0x1.22a5c6a7ef9dbp+12, 0x1.1fd1916872b02p+12, 0x1.6b325c28f5c29p+14,
        -0x1.d13f374bc6a7fp+12, -0x1.e75f22d0e5604p+11, 0x1.d69bf7ced9168p+11, 0x1.703c1eb851eb8p+14, -0x1.46dbef9db22d1p+12, -0x1.ab3526e978d50p+11,
        0x1.75c828f5c28f6p+11, 0x1.7486147ae147bp+14, -0x1.1e44f7ced9168p+13, -0x1.247b439581062p+11, 0x1.1f31374bc6a7fp+11, 0x1.780d8f5c28f5cp+14,
        -0x1.a1fe000000000p+13, -0x1.68cd0e5604189p+10, 0x1.9fad916872b02p+10, 0x1.7adbf5c28f5c3p+14, -0x1.f7135c28f5c29p+13, -0x1.48b0adab9f55ap+9,
        0x1.04bc9ba5e353fp+10, 0x1.7ceb3d70a3d71p+14, -0x1.68e70a3d70a3dp+13, -0x1.99f3f7ced9168p+7, 0x1.c3ca4a8c154cap+8, 0x1.7e2df5c28f5c3p+14,
        0x1.89afe57d80000p+38, 0x1.5345000000000p+20, 0x1.031624dd2f1aap+10, 0x1.16505d0fa58f7p+4, -0x1.51102f6400000p+35, 0x1.8f9b100000000p+23,
        0x1.6d44ed916872bp+10, 0x1.16a42070b8cfcp+4, -0x1.d6c0062000000p+30, 0x1.fab7200000000p+20, 0x1.4aa147ae147aep+11, 0x1.1b3d9a95421c0p+4,
        -0x1.72847a6000000p+30, 0x1.848a400000000p+20, 0x1.a525ba5e353f8p+11, 0x1.2b8dc33721d54p+4, 0x1.0e80282000000p+29, -0x1.9950b9999999ap+19,
        0x1.b5d70a3d70a3dp+11, 0x1.51d7a786c2268p+4, -0x1.b02e2f0000000p+26, 0x1.00b3200000000p+19, 0x1.c4af645a1cac1p+11, 0x1.887ecfe9b7bf2p+4,
        0x1.997c390000000p+25, 0x1.2ddf8f5c28f5cp+15, 0x1.1527eb851eb85p+12, 0x1.f116db0dd82fdp+4, -0x1.759b600000000p+19, 0x1.2258f33333333p+18,
        0x1.4ff5ced916873p+12, 0x1.4c31f8a0902dep+5, -0x1.5850dc0000000p+22, 0x1.57c1f9999999ap+18, 0x1.bb02872b020c5p+12, 0x1.dd815f45e0b4ep+5,
        -0x1.5d31800000000p+18, 0x1.5f1db9999999ap+18, 0x1.28666e978d4fep+13, 0x1.6b543e963dc48p+6, -0x1.4b8f6c0000000p+22, 0x1.be5cb33333333p+18,
        0x1.90a48f5c28f5cp+13, 0x1.1de63f141205cp+7, -0x1.0331160000000p+23, 0x1.0507800000000p+19, 0x1.118799999999ap+14, 0x1.cbf15b573eab3p+7,
        -0x1.1db27e0000000p+23, 0x1.186499999999ap+19, 0x1.7135ccccccccdp+14, 0x1.7415e353f7ceep+8, -0x1.777b200000000p+23, 0x1.2953400000000p+19,
        0x1.e59b3d70a3d71p+14, 0x1.29da26809d495p+9, -0x1.f510140000000p+22, 0x1.f1eeb9999999ap+18, 0x1.32e08a3d70a3dp+15, 0x1.d2494af4f0d84p+9,
        -0x1.1c46ae0000000p+23, 0x1.cf79f9999999ap+18, 0x1.72c519999999ap+15, 0x1.6065916872b02p+10, -0x1.0748800000000p+23, 0x1.6ca5d33333333p+18,
        0x1.ad36000000000p+15, 0x1.00db3b645a1cbp+11, -0x1.1fc4340000000p+22, 0x1.8cee99999999ap+17, 0x1.d746051eb851fp+15, 0x1.67d116872b021p+11,
        -0x1.c126680000000p+21, 0x1.c74c333333333p+16, 0x1.edd8bd70a3d71p+15, 0x1.e34ce56041893p+11, -0x1.6596300000000p+21, 0x1.5ef86147ae148p+15,
        0x1.f30f800000000p+15, 0x1.38994bc6a7efap+12, -0x1.53fe400000000p+20, -0x1.fe4270a3d70a4p+14, 0x1.e64ea3d70a3d7p+15, 0x1.86d14bc6a7efap+12,
        -0x1.10e6c00000000p+20, -0x1.add74cccccccdp+15, 0x1.cbcb3d70a3d71p+15, 0x1.d9869374bc6a8p+12, -0x1.8e0219999999ap+18, -0x1.41d8deb851eb8p+16,
        0x1.a8438f5c28f5cp+15, 0x1.174672b020c4ap+13, -0x1.e06b800000000p+17, -0x1.3c62d1eb851ecp+16, 0x1.8001666666666p+15, 0x1.41b7ae147ae14p+13,
        -0x1.65ffc66666666p+18, -0x1.0ba0c28f5c28fp+16, 0x1.57277ae147ae1p+15, 0x1.6b58ccccccccdp+13, 0x1.aecc400000000p+17, -0x1.4338e66666666p+16,
        0x1.2da38a3d70a3dp+15, 0x1.938dc28f5c28fp+13, -0x1.28e88cccccccdp+18, -0x1.650aeb851eb85p+15, 0x1.0801333333333p+15, 0x1.b978147ae147bp+13,
        0x1.1f0b59999999ap+17, -0x1.db9b666666666p+15, 0x1.c9568f5c28f5cp+14, 0x1.dd7c000000000p+13, -0x1.098ab5c28f5c3p+16, -0x1.281abd70a3d71p+15,
        0x1.8977d70a3d70ap+14, 0x1.fe9fd70a3d70ap+13, 0x1.348a23d70a3d7p+15, -0x1.23b447ae147aep+15, 0x1.5216ccccccccdp+14, 0x1.0eb7a3d70a3d7p+14,
        -0x1.f279ef9db22d1p+12, -0x1.ab01333333333p+14, 0x1.2152b851eb852p+14, 0x1.1ccef5c28f5c3p+14, -0x1.119c83126e979p+12, -0x1.631999999999ap+14,
        0x1.eebdd70a3d70ap+13, 0x1.29b9ccccccccdp+14, 0x1.089f8f5c28f5cp+14, -0x1.352eae147ae14p+14, 0x1.a4c51eb851eb8p+13, 0x1.3579ccccccccdp+14,
        -0x1.d147ae147ae14p+13, -0x1.b00170a3d70a4p+13, 0x1.65f31eb851eb8p+13, 0x1.4016c28f5c28fp+14, -0x1.4b74b43958106p+12, -0x1.7f2d1eb851eb8p+13,
        0x1.2f19c083126e9p+13, 0x1.49b4147ae147bp+14, 0x1.a6f6e147ae148p+14, -0x1.7b908f5c28f5cp+13, 0x1.fc15f3b645a1dp+12, 0x1.52497ae147ae1p+14,
        -0x1.16527ae147ae1p+15, -0x1.24449ba5e353fp+12, 0x1.aeb12f1a9fbe7p+12, 0x1.59e070a3d70a4p+14, 0x1.47257ae147ae1p+14, -0x1.1a11db22d0e56p+13,
        0x1.66b54bc6a7efap+12, 0x1.60c4333333333p+14, -0x1.39808f5c28f5cp+14, -0x1.a12c72b020c4ap+11, 0x1.296a978d4fdf4p+12, 0x1.66ab0a3d70a3dp+14,
        -0x1.eb1dc28f5c28fp+10, -0x1.2ad1cac083127p+12, 0x1.e6a95810624ddp+11, 0x1.6beb99999999ap+14, -0x1.f2b86a7ef9db2p+12, -0x1.91139db22d0e5p+11,
        0x1.816af1a9fbe77p+11, 0x1.70538f5c28f5cp+14, -0x1.e548fdf3b645ap+11, -0x1.73ef8d4fdf3b6p+11, 0x1.27d76c8b43958p+11, 0x1.73f9eb851eb85p+14,
        -0x1.33d8d70a3d70ap+14, -0x1.71423d70a3d71p+9, 0x1.b413020c49ba6p+10, 0x1.76dbb851eb852p+14, -0x1.403dccccccccdp+14, -0x1.a88a71de69ad4p+8,
        0x1.10a4bc6a7ef9ep+10, 0x1.790d7ae147ae1p+14, -0x1.8d6370a3d70a4p+13, -0x1.6a8c100e6afcdp+6, 0x1.a2aa71de69ad4p+8, 0x1.7a5b47ae147aep+14,
        -0x1.9eb889d020000p+41, 0x1.5af4910000000p+25, 0x1.e3ad810624dd3p+11, 0x1.3ac5eb313be23p+2, 0x1.5d5f115e00000p+35, -0x1.872b880000000p+23,
        0x1.1ab31a9fbe76dp+11, 0x1.3ebd2b6f19935p+2, 0x1.e249d20000000p+30, -0x1.29f6800000000p+20, 0x1.302010624dd2fp+10, 0x1.498854cdb7ae5p+2,
        0x1.08cf040000000p+28, -0x1.9b7dccccccccdp+16, 0x1.0b0199999999ap+10, 0x1.5f339c0ebedfap+2, -0x1.2f51f38000000p+27, 0x1.91a8c66666666p+18,
        0x1.3e20c49ba5e35p+10, 0x1.8caa64c2f837bp+2, 0x1.ef99a70000000p+25, -0x1.198f666666666p+15, 0x1.927f2b020c49cp+10, 0x1.f392af9a8cdeap+2,
        -0x1.3af27c0000000p+24, 0x1.c539ccccccccdp+17, 0x1.ee1c6a7ef9db2p+10, 0x1.4fc9afe1da7b1p+3, 0x1.0d6e600000000p+24, 0x1.91dae66666666p+16,
        0x1.50f645a1cac08p+11, 0x1.f6e7c06e19b91p+3, -0x1.68a5a00000000p+23, 0x1.2a72666666666p+18, 0x1.d4149ba5e353fp+11, 0x1.8e0e410b630a9p+4,
        0x1.865c680000000p+21, 0x1.f0e14cccccccdp+17, 0x1.59ee9374bc6a8p+12, 0x1.5458bd66277c4p+5, -0x1.18cbe20000000p+23, 0x1.a25e733333333p+18,
        0x1.fb91f7ced9168p+12, 0x1.291bb59ddc1e8p+6, -0x1.0f54860000000p+23, 0x1.d354200000000p+18, 0x1.7a7a147ae147bp+13, 0x1.09b41f212d773p+7,
        -0x1.af9d880000000p+22, 0x1.ee1379999999ap+18, 0x1.100f70a3d70a4p+14, 0x1.d6978d4fdf3b6p+7, -0x1.640a680000000p+23, 0x1.219639999999ap+19,
        0x1.7a370a3d70a3dp+14, 0x1.9564d6a161e4fp+8, -0x1.35a6a00000000p+23, 0x1.0b164cccccccdp+19, 0x1.f8590a3d70a3dp+14, 0x1.524a4dd2f1aa0p+9,
        -0x1.09c8460000000p+23, 0x1.ccb619999999ap+18, 0x1.3d008f5c28f5cp+15, 0x1.0dd52f1a9fbe7p+10, -0x1.9233240000000p+22, 0x1.638e800000000p+18,
        0x1.7916570a3d70ap+15, 0x1.99f23d70a3d71p+10, -0x1.6b89b40000000p+22, 0x1.0dfd800000000p+18, 0x1.aa92c7ae147aep+15, 0x1.28ab439581062p+11,
        -0x1.0d2b180000000p+22, 0x1.3fb0e66666666p+17, 0x1.cbf93851eb852p+15, 0x1.9a80d4fdf3b64p+11, -0x1.3a2b580000000p+21, 0x1.c29bd1eb851ecp+15,
        0x1.d8db3851eb852p+15, 0x1.10129ba5e353fp+12, -0x1.a547500000000p+20, -0x1.053147ae147aep+11, 0x1.d33f428f5c28fp+15, 0x1.5aa553f7ced91p+12,
        -0x1.7947e00000000p+19, -0x1.8542bd70a3d71p+15, 0x1.bf6db33333333p+15, 0x1.aaba7ae147ae1p+12, -0x1.c96889999999ap+19, -0x1.8fe0fae147ae1p+15,
        0x1.a276851eb851fp+15, 0x1.fdde49ba5e354p+12, -0x1.a1dee66666666p+17, -0x1.3560fae147ae1p+16, 0x1.7e78051eb851fp+15, 0x1.2923f9db22d0ep+13,
        -0x1.2f38400000000p+17, -0x1.1aa1028f5c28fp+16, 0x1.5707d70a3d70ap+15, 0x1.52a9d70a3d70ap+13, -0x1.fcee51eb851ecp+13, -0x1.0a000a3d70a3dp+16,
        0x1.306d28f5c28f6p+15, 0x1.7aefd70a3d70ap+13, -0x1.835de66666666p+17, -0x1.8b3fe66666666p+15, 0x1.0c3619999999ap+15, 0x1.a176a3d70a3d7p+13,
        0x1.3f35b5c28f5c3p+16, -0x1.b99f000000000p+15, 0x1.d2bc99999999ap+14, 0x1.c60c000000000p+13, -0x1.afebc28f5c28fp+13, -0x1.3f2c99999999ap+15,
        0x1.93813d70a3d71p+14, 0x1.e802000000000p+13, -0x1.297bae147ae14p+14, -0x1.078ed70a3d70ap+15, 0x1.5cbab851eb852p+14, 0x1.03cfe147ae148p+14,
        0x1.fd9fc28f5c28fp+13, -0x1.d1b9ae147ae14p+14, 0x1.2b79000000000p+14, 0x1.1269a3d70a3d7p+14, -0x1.cb8251eb851ecp+13, -0x1.5e40000000000p+14,
        0x1.006de147ae148p+14, 0x1.1fc55c28f5c29p+14, 0x1.71f2666666666p+13, -0x1.3aac851eb851fp+14, 0x1.b55547ae147aep+13, 0x1.2bfa0a3d70a3dp+14,
        -0x1.d01c45a1cac08p+12, -0x1.d3fce147ae148p+13, 0x1.73e2f5c28f5c3p+13, 0x1.370351eb851ecp+14, 0x1.6ee4e147ae148p+14, -0x1.bf150a3d70a3dp+13,
        0x1.3b37c28f5c28fp+13, 0x1.40fe7ae147ae1p+14, -0x1.0a3799999999ap+15, -0x1.c2a9f3b645a1dp+12, 0x1.0c848b4395810p+13, 0x1.49ef333333333p+14,
        0x1.06d5d2f1a9fbep+13, -0x1.3389439581062p+13, 0x1.c3264189374bcp+12, 0x1.520f147ae147bp+14, 0x1.4d519db22d0e5p+12, -0x1.cbc5916872b02p+12,
        0x1.75e11a9fbe76dp+12, 0x1.592499999999ap+14, -0x1.2e3c8f5c28f5cp+14, -0x1.e03d16872b021p+11, 0x1.384b0a3d70a3dp+12, 0x1.5f5d5c28f5c29p+14,
        0x1.8ead0e5604189p+11, -0x1.56b42d0e56042p+12, 0x1.fc55cac083127p+11, 0x1.64dc51eb851ecp+14, -0x1.3f2e28f5c28f6p+13, -0x1.748e3d70a3d71p+11,
        0x1.9582c8b439581p+11, 0x1.6974ccccccccdp+14, -0x1.31f053f7ced91p+13, -0x1.42fec083126e9p+11, 0x1.3abe978d4fdf4p+11, 0x1.6d52d70a3d70ap+14,
        -0x1.c35d99999999ap+13, -0x1.8dca1cac08312p+10, 0x1.c82a8f5c28f5cp+10, 0x1.70663d70a3d71p+14, -0x1.73db7ae147ae1p+14, -0x1.c57d8adab9f56p+6,
        0x1.1f53645a1cac1p+10, 0x1.72a9666666666p+14, -0x1.a05a28f5c28f6p+13, -0x1.d88adab9f559bp+6, 0x1.bb642c3c9eeccp+8, 0x1.740db851eb852p+14,
        -0x1.d8efc922e0000p+41, 0x1.c155920000000p+25, 0x1.c7a27ef9db22dp+10, 0x1.2fdb5a2e49bf6p-1, 0x1.4cca03f800000p+33, -0x1.2e56680000000p+21,
        0x1.cf22b6ae7d567p+7, 0x1.3e3f9393c61b0p-1, -0x1.1306784000000p+28, 0x1.3737d9999999ap+18, 0x1.e66fd21ff2e49p+6, 0x1.4422bf47a90c0p-1,
        -0x1.3e0c3d4000000p+28, 0x1.5668733333333p+18, 0x1.db1d70a3d70a4p+7, 0x1.64d7fafe387fap-1, 0x1.6a7a2b8000000p+26, -0x1.0f18a66666666p+17,
        0x1.15d3c36113405p+8, 0x1.cf24fde64a4c5p-1, -0x1.e39f940000000p+24, 0x1.08c04cccccccdp+17, 0x1.2d1c985f06f69p+8, 0x1.275a5332acfb7p+0,
        0x1.9d43140000000p+23, 0x1.0b2fdd2f1a9fcp+13, 0x1.ec69374bc6a7fp+8, 0x1.d657214f0520dp+0, -0x1.2ab7100000000p+23, 0x1.efab333333333p+16,
        0x1.6a4617c1bda51p+9, 0x1.8c957470eb24ap+1, 0x1.fbef3c0000000p+22, 0x1.d2db19999999ap+15, 0x1.2fa9cac083127p+10, 0x1.82cff64cf8d71p+2,
        -0x1.30993a0000000p+23, 0x1.dfa4666666666p+17, 0x1.f6c28f5c28f5cp+10, 0x1.7b7e7c06e19b9p+3, -0x1.6045580000000p+21, 0x1.d444733333333p+17,
        0x1.c88020c49ba5ep+11, 0x1.998624dd2f1aap+4, -0x1.8254880000000p+22, 0x1.53be39999999ap+18, 0x1.7da15c28f5c29p+12, 0x1.ad9d1f601797dp+5,
        -0x1.e5db540000000p+22, 0x1.a862c66666666p+18, 0x1.37d32b020c49cp+13, 0x1.b7027525460aap+6, -0x1.e1ee000000000p+22, 0x1.da330cccccccdp+18,
        0x1.e2a147ae147aep+13, 0x1.ad3d97f62b6aep+7, -0x1.428fc80000000p+23, 0x1.0a5d633333333p+19, 0x1.5f7d28f5c28f6p+14, 0x1.8ccc154c985f0p+8,
        -0x1.0bb8880000000p+23, 0x1.d85919999999ap+18, 0x1.de4beb851eb85p+14, 0x1.5a358adab9f56p+9, -0x1.75dc140000000p+22, 0x1.75730cccccccdp+18,
        0x1.2d51428f5c28fp+15, 0x1.1aaf2b020c49cp+10, -0x1.7c84180000000p+22, 0x1.3abfa00000000p+18, 0x1.64fe666666666p+15, 0x1.b12989374bc6ap+10,
        -0x1.f8c9380000000p+21, 0x1.84994cccccccdp+17, 0x1.901a3851eb852p+15, 0x1.3a1428f5c28f6p+11, -0x1.5995100000000p+21, 0x1.9fc3e66666666p+16,
        0x1.a8c36147ae148p+15, 0x1.b055cac083127p+11, -0x1.b079d00000000p+20, 0x1.08f170a3d70a4p+15, 0x1.afce19999999ap+15, 0x1.1c3ad4fdf3b64p+12,
        -0x1.4a17a00000000p+20, -0x1.a5bb0624dd2f2p+12, 0x1.a7b4d70a3d70ap+15, 0x1.672ed916872b0p+12, -0x1.ceb0b33333333p+18, -0x1.8b060a3d70a3dp+15,
        0x1.93123851eb852p+15, 0x1.b6d4666666666p+12, -0x1.f9b4066666666p+18, -0x1.8d505c28f5c29p+15, 0x1.76c55c28f5c29p+15, 0x1.04483b645a1cbp+13,
        -0x1.3524533333333p+18, -0x1.cc83333333333p+15, 0x1.562c0f5c28f5cp+15, 0x1.2d6d49ba5e354p+13, -0x1.1372428f5c28fp+15, -0x1.fbb67ae147ae1p+15,
        0x1.326d7ae147ae1p+15, 0x1.55d8ccccccccdp+13, -0x1.a8821cac08312p+10, -0x1.b9188a3d70a3dp+15, 0x1.0f57e147ae148p+15, 0x1.7cbaccccccccdp+13,
        -0x1.42595eb851eb8p+16, -0x1.5933bd70a3d71p+15, 0x1.de7fc28f5c28fp+14, 0x1.a1d2147ae147bp+13, -0x1.5be3851eb851fp+15, -0x1.3982fae147ae1p+15,
        0x1.a2930a3d70a3dp+14, 0x1.c4fc147ae147bp+13, 0x1.127751eb851ecp+14, -0x1.2028051eb851fp+15, 0x1.6a35ccccccccdp+14, 0x1.e5d6000000000p+13,
        0x1.8636f5c28f5c3p+14, -0x1.d9418f5c28f5cp+14, 0x1.3800333333333p+14, 0x1.0213eb851eb85p+14, -0x1.62e7bd70a3d71p+15, -0x1.442a28f5c28f6p+14,
        0x1.0d2c51eb851ecp+14, 0x1.10095c28f5c29p+14, 0x1.659647ae147aep+15, -0x1.6a1e28f5c28f6p+14, 0x1.cc970a3d70a3dp+13, 0x1.1ce6666666666p+14,
        -0x1.cb9c851eb851fp+14, -0x1.a14ae147ae148p+13, 0x1.8a450a3d70a3dp+13, 0x1.288428f5c28f6p+14, 0x1.2a234fdf3b646p+13, -0x1.bc6cccccccccdp+13,
        0x1.508a8f5c28f5cp+13, 0x1.332a51eb851ecp+14, -0x1.a091851eb851fp+13, -0x1.321cef9db22d1p+13, 0x1.1d3747ae147aep+13, 0x1.3cb751eb851ecp+14,
        0x1.ad8c872b020c5p+12, -0x1.30ce666666666p+13, 0x1.e0026a7ef9db2p+12, 0x1.454d8f5c28f5cp+14, -0x1.a8ad70a3d70a4p+12, -0x1.9f27e76c8b439p+12,
        0x1.921f6c8b43958p+12, 0x1.4ce1f5c28f5c3p+14, -0x1.97058d4fdf3b6p+12, -0x1.5db48f5c28f5cp+12, 0x1.4effa9fbe76c9p+12, 0x1.539aa3d70a3d7p+14,
        -0x1.d1d024dd2f1aap+12, -0x1.1d913f7ced917p+12, 0x1.1235810624dd3p+12, 0x1.5976eb851eb85p+14, -0x1.0828e56041893p+13, -0x1.ccb0ccccccccdp+11,
        0x1.b60cfdf3b645ap+11, 0x1.5e7851eb851ecp+14, -0x1.4aac8f5c28f5cp+13, -0x1.5dd083126e979p+11, 0x1.51152f1a9fbe7p+11, 0x1.629eae147ae14p+14,
        -0x1.6f46000000000p+13, -0x1.02cb2b020c49cp+11, 0x1.e694189374bc7p+10, 0x1.65e8b851eb852p+14, -0x1.a9ca1eb851eb8p+14, 0x1.26c3d70a3d70ap+7,
        0x1.38f79db22d0e5p+10, 0x1.68515c28f5c29p+14, -0x1.de15c28f5c28fp+13, -0x1.41d35fc3b4f61p+6, 0x1.f1d3f7ced9168p+8, 0x1.69dae147ae148p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x1.ebed6eaddd9e5p-6, -0x1.4518f1f000000p+33, 0x1.e208000000000p+20,
        0x0.0p+0, 0x1.ebed6eaddd9e5p-6, 0x1.1574f70000000p+25, -0x1.1728e147ae148p+14, 0x0.0p+0, 0x1.44767c89128ddp-5,
        -0x1.0c0d8d8000000p+26, 0x1.735e8cccccccdp+16, 0x0.0p+0, 0x1.3f3ac34a6d0bap-5, 0x1.458e600000000p+20, 0x1.b93c000000000p+11,
        0x1.1c266ba493c8ap+5, 0x1.e6b1bacd9bd4bp-5, 0x1.e93b400000000p+20, 0x1.d95f645a1cac1p+11, 0x1.7aec17ebaf102p+5, 0x1.a2a95d5bfba96p-4,
        -0x1.87a899999999ap+16, 0x1.d2355c28f5c29p+13, 0x1.2827967caea74p+6, 0x1.8c6b98d54e7b9p-3, 0x1.afa4900000000p+19, 0x1.40ebe147ae148p+14,
        0x1.13d58e219652cp+7, 0x1.b452f4999a706p-2, -0x1.b770500000000p+20, 0x1.b4607ae147ae1p+15, 0x1.181780346dc5dp+8, 0x1.06277c45cbbc3p+0,
        -0x1.36b1e00000000p+20, 0x1.46526e147ae14p+16, 0x1.373460aa64c30p+9, 0x1.6129fe004b7f6p+1, -0x1.7fa9080000000p+21, 0x1.24a74cccccccdp+17,
        0x1.49e5810624dd3p+10, 0x1.d7090b417ca21p+2, -0x1.450b280000000p+22, 0x1.cbc34cccccccdp+17, 0x1.545010624dd2fp+11, 0x1.32eef5ec80c74p+4,
        -0x1.0a98040000000p+22, 0x1.2029d9999999ap+18, 0x1.44c24dd2f1aa0p+12, 0x1.790e60807357ep+5, -0x1.fa36800000000p+22, 0x1.9af619999999ap+18,
        0x1.1cb6d916872b0p+13, 0x1.a879a6b50b0f2p+6, -0x1.0035340000000p+23, 0x1.bf32600000000p+18, 0x1.cf95851eb851fp+13, 0x1.bcf999999999ap+7,
        -0x1.8df3940000000p+22, 0x1.a518f33333333p+18, 0x1.54e3000000000p+14, 0x1.ab382a9930be1p+8, -0x1.cffca80000000p+22, 0x1.a32fd33333333p+18,
        0x1.cd27147ae147bp+14, 0x1.783a9930be0dfp+9, -0x1.4725b00000000p+22, 0x1.3bff19999999ap+18, 0x1.21b1ccccccccdp+15, 0x1.3400b43958106p+10,
        -0x1.03d5200000000p+22, 0x1.ce29c00000000p+17, 0x1.52432e147ae14p+15, 0x1.d5d4dd2f1a9fcp+10, -0x1.205dd00000000p+21, 0x1.0201266666666p+17,
        0x1.747251eb851ecp+15, 0x1.510bf7ced9168p+11, -0x1.3bb8980000000p+21, 0x1.6f608a3d70a3dp+16, 0x1.879fe66666666p+15, 0x1.ca64ed916872bp+11,
        -0x1.48d7900000000p+20, 0x1.db8828f5c28f6p+13, 0x1.8aece66666666p+15, 0x1.2a6a76c8b4396p+12, -0x1.3433266666666p+19, -0x1.af821eb851eb8p+14,
        0x1.7e9075c28f5c3p+15, 0x1.7558c083126e9p+12, -0x1.174a200000000p+18, -0x1.624eccccccccdp+15, 0x1.691f70a3d70a4p+15, 0x1.c397a1cac0831p+12,
        -0x1.1cd61cccccccdp+19, -0x1.176099999999ap+15, 0x1.4f69fae147ae1p+15, 0x1.09b0d4fdf3b64p+13, 0x1.65bba9fbe76c9p+12, -0x1.df31b851eb852p+15,
        0x1.30e3d1eb851ecp+15, 0x1.31b86a7ef9db2p+13, -0x1.3d51400000000p+16, -0x1.7d3eae147ae14p+15, 0x1.10cf6147ae148p+15, 0x1.5892f5c28f5c3p+13,
        -0x1.8bf34cccccccdp+15, -0x1.589c851eb851fp+15, 0x1.e535b851eb852p+14, 0x1.7e13333333333p+13, -0x1.f5291eb851eb8p+14, -0x1.2fdef0a3d70a4p+15,
        0x1.aba928f5c28f6p+14, 0x1.a1d3ae147ae14p+13, -0x1.4d31851eb851fp+13, -0x1.0aa28f5c28f5cp+15, 0x1.75f2666666666p+14, 0x1.c389d70a3d70ap+13,
        -0x1.64c6666666666p+13, -0x1.be05c28f5c28fp+14, 0x1.44ee851eb851fp+14, 0x1.e3023d70a3d71p+13, -0x1.32c7a9fbe76c9p+12, -0x1.7a66666666666p+14,
        0x1.18c6a3d70a3d7p+14, 0x1.0015b851eb852p+14, 0x1.40d5d70a3d70ap+14, -0x1.4f48851eb851fp+14, 0x1.e2aab851eb852p+13, 0x1.0d7c8f5c28f5cp+14,
        -0x1.f0d6333333333p+14, -0x1.b79fae147ae14p+13, 0x1.9f2651eb851ecp+13, 0x1.19b8b851eb852p+14, 0x1.e18a147ae147bp+14, -0x1.fe14000000000p+13,
        0x1.6213851eb851fp+13, 0x1.24ee7ae147ae1p+14, -0x1.89e2666666666p+14, -0x1.1143b43958106p+13, 0x1.2e3a2b020c49cp+13, 0x1.2ef9ae147ae14p+14,
        -0x1.06ef7318fc505p+9, -0x1.2e97ccccccccdp+13, 0x1.00913f7ced917p+13, 0x1.3822851eb851fp+14, -0x1.c27420c49ba5ep+11, -0x1.dac0c083126e9p+12,
        0x1.ad45c6a7ef9dbp+12, 0x1.4040ae147ae14p+14, -0x1.91691eb851eb8p+13, -0x1.57d326e978d50p+12, 0x1.64a50a3d70a3dp+12, 0x1.47687ae147ae1p+14,
        0x1.520c0c49ba5e3p+12, -0x1.847def9db22d1p+12, 0x1.21c774bc6a7f0p+12, 0x1.4da5b851eb852p+14, -0x1.0e42ccccccccdp+14, -0x1.54b1eb851eb85p+11,
        0x1.d35fced916873p+11, 0x1.52e7ae147ae14p+14, -0x1.fc5747ae147aep+12, -0x1.a70af1a9fbe77p+11, 0x1.6ae6978d4fdf4p+11, 0x1.5763ae147ae14p+14,
        -0x1.b5ad851eb851fp+13, -0x1.f5f5604189375p+10, 0x1.075872b020c4ap+11, 0x1.5aeba3d70a3d7p+14, -0x1.27ee6b851eb85p+15, 0x1.e4cb7b4a2339cp+9,
        0x1.554178d4fdf3bp+10, 0x1.5d8b147ae147bp+14, -0x1.6d9a147ae147bp+13, -0x1.e0ac3c9eecbfbp+8, 0x1.d28c9eecbfb16p+8, 0x1.5f388f5c28f5cp+14,
        0x1.2fde674300000p+39, -0x1.24e6a00000000p+23, -0x1.f5a0ded288ce7p+7, 0x1.4eedece09c152p-8, -0x1.5ac5476000000p+29, 0x1.01154cccccccdp+17,
        0x0.0p+0, 0x1.4eede895191b2p-10, 0x1.1574f98000000p+26, -0x1.1728e147ae148p+15, 0x0.0p+0, 0x1.f664dcdfa5a8bp-10,
        -0x1.c6726cccccccdp+19, 0x1.0e80b43958106p+11, 0x0.0p+0, 0x1.4eedec04b5166p-11, -0x1.d580480000000p+21, 0x1.02a7be76c8b44p+13,
        0x1.9fe73a365cb36p+0, 0x1.4eede895191b2p-10, 0x1.5803d9999999ap+19, -0x1.db4d32617c1bep+9, 0x1.91812be48a58bp+2, 0x1.f664e12b28a2bp-8,
        0x1.0b26433333333p+19, 0x1.8a0e9ad42c3cap+9, 0x1.0fbf077ccc038p+3, 0x1.25102fcdf8f1cp-6, -0x1.1aa9e00000000p+20, 0x1.a3d370a3d70a4p+13,
        0x1.3cf266ba493c9p+4, 0x1.78cba8e05e7a1p-5, 0x1.13ca39999999ap+19, 0x1.701cf5c28f5c3p+13, 0x1.126c73abc9470p+6, 0x1.834315ff45c5ep-3,
        -0x1.08c3800000000p+21, 0x1.a9c26b851eb85p+15, 0x1.68e1b089a0275p+7, 0x1.47bbcda10822ep-1, -0x1.d8c1f00000000p+20, 0x1.52baab851eb85p+16,
        0x1.11cdcc63f1412p+9, 0x1.39c044284dfcep+1, -0x1.531cf00000000p+21, 0x1.258af33333333p+17, 0x1.5101a9fbe76c9p+10, 0x1.013f7ced91687p+3,
        -0x1.6d89740000000p+22, 0x1.faf34cccccccdp+17, 0x1.78d89ba5e353fp+11, 0x1.76991148fd9fdp+4, -0x1.2e5bd00000000p+22, 0x1.310e466666666p+18,
        0x1.79547ef9db22dp+12, 0x1.ecaf156191149p+5, -0x1.ecae380000000p+22, 0x1.990e2cccccccdp+18, 0x1.4b76b851eb852p+13, 0x1.1c4346dc5d639p+7,
        -0x1.7473c80000000p+22, 0x1.8a3a79999999ap+18, 0x1.07580a3d70a3dp+14, 0x1.28ac01a36e2ebp+8, -0x1.b033140000000p+22, 0x1.95cd000000000p+18,
        0x1.77f2e147ae148p+14, 0x1.16643fe5c91d1p+9, -0x1.41faf80000000p+22, 0x1.447f733333333p+18, 0x1.ecfe99999999ap+14, 0x1.df234d6a161e5p+9,
        -0x1.d598380000000p+21, 0x1.e13dc00000000p+17, 0x1.29b7c7ae147aep+15, 0x1.7c2147ae147aep+10, -0x1.ad0c580000000p+21, 0x1.63f159999999ap+17,
        0x1.519deb851eb85p+15, 0x1.1960fdf3b645ap+11, -0x1.639b500000000p+20, 0x1.22c03d70a3d71p+16, 0x1.69c1947ae147bp+15, 0x1.891828f5c28f6p+11,
        -0x1.c5dfc00000000p+20, 0x1.ad8e851eb851fp+15, 0x1.72e8000000000p+15, 0x1.04b7c6a7ef9dbp+12, -0x1.e158800000000p+18, -0x1.1827666666666p+14,
        0x1.6e8a19999999ap+15, 0x1.4c09ae147ae14p+12, -0x1.ac6aa33333333p+19, -0x1.bb5e000000000p+13, 0x1.5f488f5c28f5cp+15, 0x1.977f374bc6a7fp+12,
        -0x1.adea28f5c28f6p+14, -0x1.addfbd70a3d71p+15, 0x1.482ca3d70a3d7p+15, 0x1.e5c3f7ced9168p+12, -0x1.376bc00000000p+17, -0x1.56a73851eb852p+15,
        0x1.2cdc947ae147bp+15, 0x1.19f3ed916872bp+13, -0x1.1df2f33333333p+18, -0x1.1b23947ae147bp+15, 0x1.11965c28f5c29p+15, 0x1.40afae147ae14p+13,
        0x1.6920bd70a3d71p+16, -0x1.94e3ae147ae14p+15, 0x1.e7ef28f5c28f6p+14, 0x1.668028f5c28f6p+13, -0x1.1d187851eb852p+16, -0x1.0e8f1eb851eb8p+15,
        0x1.af37eb851eb85p+14, 0x1.8a5d5c28f5c29p+13, -0x1.66ed851eb851fp+14, -0x1.021f8f5c28f5cp+15, 0x1.7bb7ccccccccdp+14, 0x1.ac84000000000p+13,
        -0x1.c59851eb851ecp+12, -0x1.c27b8f5c28f5cp+14, 0x1.4b10f5c28f5c3p+14, 0x1.cc8a000000000p+13, 0x1.f9907ae147ae1p+13, -0x1.8b295c28f5c29p+14,
        0x1.1eeec28f5c28fp+14, 0x1.ea48b851eb852p+13, -0x1.47b6f5c28f5c3p+13, -0x1.29e3a3d70a3d7p+14, 0x1.f0bee147ae148p+13, 0x1.02dc333333333p+14,
        -0x1.1d1c000000000p+11, -0x1.02cd0a3d70a3dp+14, 0x1.acb88f5c28f5cp+13, 0x1.0f8328f5c28f6p+14, -0x1.6e92b851eb852p+13, -0x1.9a84b851eb852p+13,
        0x1.6feaf5c28f5c3p+13, 0x1.1b13333333333p+14, 0x1.b90e24dd2f1aap+10, -0x1.770ab851eb852p+13, 0x1.3935eb851eb85p+13, 0x1.25940a3d70a3dp+14,
        -0x1.543eb43958106p+12, -0x1.2004df3b645a2p+13, 0x1.0906978d4fdf4p+13, 0x1.2eff0a3d70a3dp+14, -0x1.fe8fced916873p+10, -0x1.edd71a9fbe76dp+12,
        0x1.bdd410624dd2fp+12, 0x1.376a333333333p+14, -0x1.f65cf9db22d0ep+12, -0x1.750999999999ap+12, 0x1.73f8fdf3b645ap+12, 0x1.3edb000000000p+14,
        -0x1.aef5ae147ae14p+13, -0x1.1cc68b4395810p+12, 0x1.31ecd0e560419p+12, 0x1.45611eb851eb8p+14, -0x1.1092a30553261p+9, -0x1.3c7a083126e98p+12,
        0x1.e643ae147ae14p+11, 0x1.4af951eb851ecp+14, -0x1.3c250a3d70a3dp+14, -0x1.0195604189375p+11, 0x1.7968f5c28f5c3p+11, 0x1.4f8e333333333p+14,
        -0x1.661d0624dd2f2p+11, -0x1.b1a5d2f1a9fbep+11, 0x1.0f5547ae147aep+11, 0x1.534751eb851ecp+14, -0x1.64997ae147ae1p+15, 0x1.de8989374bc6ap+10,
        0x1.69e2e147ae148p+10, 0x1.55eff5c28f5c3p+14, -0x1.91dfd70a3d70ap+13, -0x1.034f7318fc505p+9, 0x1.fed780346dc5dp+8, 0x1.57c4ccccccccdp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.1467d9999999ap+16, 0x1.a57f0068db8bbp+8, 0x0.0p+0, 0x0.0p+0, 0x1.b28b9eb851eb8p+15, 0x1.427ad18d25eddp+6,
        0x1.a7fdbedd20012p-1, 0x1.4eede895191b2p-10, -0x1.30d3ecccccccdp+18, 0x1.2d90e147ae148p+12, 0x1.5b633482be8bcp+1, 0x1.78cba9f33f389p-8,
        -0x1.316df33333333p+17, 0x1.259de147ae148p+13, 0x1.9b564302b40f6p+4, 0x1.12bf2a21e7866p-4, -0x1.6bede66666666p+19, 0x1.e7f70a3d70a3dp+14,
        0x1.9d044d013a92ap+6, 0x1.814cb691f7e4bp-2, -0x1.e59d900000000p+20, 0x1.33d1570a3d70ap+16, 0x1.82d67381d7dbfp+8, 0x1.d7f9c62a1b5c8p+0,
        -0x1.7a32780000000p+21, 0x1.195b400000000p+17, 0x1.287ac083126e9p+10, 0x1.e2cf67b1c0011p+2, -0x1.014c100000000p+22, 0x1.b2b9333333333p+17,
        0x1.6b74fdf3b645ap+11, 0x1.8e8e757928e0dp+4, -0x1.241d900000000p+22, 0x1.1f0199999999ap+18, 0x1.75cb126e978d5p+12, 0x1.12533b1077469p+6,
        -0x1.806f0c0000000p+22, 0x1.64f0f9999999ap+18, 0x1.4d9b333333333p+13, 0x1.447db22d0e560p+7, -0x1.4a58f40000000p+22, 0x1.5c75d33333333p+18,
        0x1.0728333333333p+14, 0x1.534a92a305532p+8, -0x1.2c311c0000000p+22, 0x1.417939999999ap+18, 0x1.71e047ae147aep+14, 0x1.3c117c1bda512p+9,
        -0x1.de23000000000p+21, 0x1.0463f9999999ap+18, 0x1.dafbccccccccdp+14, 0x1.0b8cac083126fp+10, -0x1.8ad1a00000000p+21, 0x1.874619999999ap+17,
        0x1.1a7a051eb851fp+15, 0x1.a18c49ba5e354p+10, -0x1.f220e00000000p+20, 0x1.cd4a800000000p+16, 0x1.3ab7ae147ae14p+15, 0x1.304753f7ced91p+11,
        -0x1.5630400000000p+20, 0x1.e410570a3d70ap+15, 0x1.4c3b19999999ap+15, 0x1.a216e978d4fdfp+11, -0x1.9f88e9999999ap+19, 0x1.122a7ae147ae1p+14,
        0x1.50997ae147ae1p+15, 0x1.119b74bc6a7f0p+12, -0x1.1e8b5cccccccdp+19, -0x1.ed98d4fdf3b64p+12, 0x1.4a1a70a3d70a4p+15, 0x1.57e9c28f5c28fp+12,
        -0x1.d288b33333333p+18, -0x1.5a23147ae147bp+14, 0x1.3b5b7ae147ae1p+15, 0x1.a215f7ced9168p+12, -0x1.8bf9c00000000p+17, -0x1.2be4333333333p+15,
        0x1.25d1dc28f5c29p+15, 0x1.ee2e4dd2f1aa0p+12, 0x1.6e4b6b851eb85p+15, -0x1.6b48ccccccccdp+15, 0x1.0c462e147ae14p+15, 0x1.1d04bc6a7ef9ep+13,
        -0x1.523819999999ap+17, -0x1.dbe0f5c28f5c3p+14, 0x1.e6ab5c28f5c29p+14, 0x1.422599999999ap+13, -0x1.6eedd9999999ap+16, -0x1.04a5f0a3d70a4p+15,
        0x1.b506a3d70a3d7p+14, 0x1.666fd70a3d70ap+13, 0x1.af4d2e147ae14p+15, -0x1.20ec7ae147ae1p+15, 0x1.817528f5c28f6p+14, 0x1.8918ccccccccdp+13,
        -0x1.e8b5666666666p+14, -0x1.8e3d8f5c28f5cp+14, 0x1.52af333333333p+14, 0x1.a99c3d70a3d71p+13, -0x1.c304666666666p+14, -0x1.5d1628f5c28f6p+14,
        0x1.28f8b851eb852p+14, 0x1.c83f333333333p+13, 0x1.774dd70a3d70ap+15, -0x1.7028ccccccccdp+14, 0x1.0194851eb851fp+14, 0x1.e4c4000000000p+13,
        -0x1.0e2af851eb852p+16, -0x1.644c666666666p+13, 0x1.c027851eb851fp+13, 0x1.fef4666666666p+13, 0x1.d3fc7ae147ae1p+14, -0x1.132b99999999ap+14,
        0x1.80f4147ae147bp+13, 0x1.0babd70a3d70ap+14, -0x1.617ef5c28f5c3p+13, -0x1.507e8f5c28f5cp+13, 0x1.47d6ccccccccdp+13, 0x1.1696000000000p+14,
        -0x1.62821cac08312p+12, -0x1.2c2ef9db22d0ep+13, 0x1.1778b020c49bap+13, 0x1.2081851eb851fp+14, -0x1.d495e9e1b089ap+7, -0x1.063d333333333p+13,
        0x1.d72a04189374cp+12, 0x1.2964666666666p+14, -0x1.a7d8f5c28f5c3p+13, -0x1.68363d70a3d71p+12, 0x1.8aa51eb851eb8p+12, 0x1.3143851eb851fp+14,
        -0x1.41a170a3d70a4p+13, -0x1.4c17645a1cac1p+12, 0x1.4479db22d0e56p+12, 0x1.3833c28f5c28fp+14, -0x1.2d47db22d0e56p+12, -0x1.3137db22d0e56p+12,
        0x1.02517ced91687p+12, 0x1.3e1f666666666p+14, -0x1.a0415c28f5c29p+13, -0x1.7c7395810624ep+11, 0x1.9010d4fdf3b64p+11, 0x1.43017ae147ae1p+14,
        -0x1.d73051eb851ecp+13, -0x1.1f579db22d0e5p+11, 0x1.24aae978d4fdfp+11, 0x1.46ef7ae147ae1p+14, -0x1.077d5c28f5c29p+15, 0x1.0ae26809d4952p+8,
        0x1.7b4b851eb851fp+10, 0x1.49d8eb851eb85p+14, -0x1.1dda7ae147ae1p+14, -0x1.e591b71758e22p+6, 0x1.2c3c9eecbfb16p+9, 0x1.4bb699999999ap+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.3de35c28f5c29p+13, 0x1.5e09eecbfb15bp+7, 0x0.0p+0, 0x0.0p+0,
        -0x1.c75b851eb851fp+13, 0x1.6c1086594af4fp+9, 0x1.c3c42dc1da2a8p-1, 0x1.f664dcdfa5a8bp-10, -0x1.3de991eb851ecp+16, 0x1.e974083126e98p+11,
        0x1.aecc9ea9a3d2ep+2, 0x1.4eedef065d923p-6, -0x1.4d9ae00000000p+18, 0x1.f907d70a3d70ap+13, 0x1.5bb98201cd5fap+5, 0x1.5ea118131c3c7p-3,
        -0x1.0f82d00000000p+20, 0x1.829aa3d70a3d7p+15, 0x1.b1535a858793ep+7, 0x1.1db43526527a2p+0, -0x1.c3ef200000000p+20, 0x1.859a19999999ap+16,
        0x1.8f5dd97f62b6bp+9, 0x1.60eb313be22e6p+2, -0x1.6b56d00000000p+21, 0x1.4cc2000000000p+17, 0x1.113c000000000p+11, 0x1.45c80c73abc94p+4,
        -0x1.ca1ca00000000p+21, 0x1.ca3d733333333p+17, 0x1.2e3b9db22d0e5p+12, 0x1.e3b5ad96a6a01p+5, -0x1.de13b00000000p+21, 0x1.0a2539999999ap+18,
        0x1.170478d4fdf3bp+13, 0x1.2b3374bc6a7f0p+7, -0x1.f76cc00000000p+21, 0x1.1943266666666p+18, 0x1.be14666666666p+13, 0x1.3e75604189375p+8,
        -0x1.a5ad680000000p+21, 0x1.f4138cccccccdp+17, 0x1.3d1b51eb851ecp+14, 0x1.2c3c7ae147ae1p+9, -0x1.4d53380000000p+21, 0x1.937e000000000p+17,
        0x1.9801ae147ae14p+14, 0x1.fe6ae147ae148p+9, -0x1.0733200000000p+21, 0x1.2b4499999999ap+17, 0x1.e577d70a3d70ap+14, 0x1.8e64189374bc7p+10,
        -0x1.5b92500000000p+20, 0x1.70ed19999999ap+16, 0x1.0ee5f0a3d70a4p+15, 0x1.21e5d2f1a9fbep+11, -0x1.047c800000000p+20, 0x1.a32699999999ap+15,
        0x1.1f1b666666666p+15, 0x1.8dd810624dd2fp+11, -0x1.20c0f33333333p+19, 0x1.ce7e000000000p+13, 0x1.23e98f5c28f5cp+15, 0x1.042a51eb851ecp+12,
        -0x1.b82accccccccdp+18, -0x1.ae422d0e56042p+11, 0x1.1f35a8f5c28f6p+15, 0x1.46c30e5604189p+12, -0x1.4723733333333p+18, -0x1.08c9eb851eb85p+14,
        0x1.135bb33333333p+15, 0x1.8d0b333333333p+12, -0x1.a3d7f0a3d70a4p+15, -0x1.ff4ed70a3d70ap+14, 0x1.0192a8f5c28f6p+15, 0x1.d52249ba5e354p+12,
        -0x1.9764e66666666p+16, -0x1.b49df5c28f5c3p+14, 0x1.daae70a3d70a4p+14, 0x1.0e8eccccccccdp+13, -0x1.056b266666666p+17, -0x1.8fb81eb851eb8p+14,
        0x1.b10c51eb851ecp+14, 0x1.3228b43958106p+13, 0x1.64e4000000000p+15, -0x1.041d428f5c28fp+15, 0x1.846499999999ap+14, 0x1.54d251eb851ecp+13,
        -0x1.091c947ae147bp+16, -0x1.52678f5c28f5cp+14, 0x1.59e6e147ae148p+14, 0x1.75ce3d70a3d71p+13, 0x1.9823c28f5c28fp+13, -0x1.7c8db851eb852p+14,
        0x1.31f9f5c28f5c3p+14, 0x1.9549333333333p+13, -0x1.0393851eb851fp+15, -0x1.128199999999ap+14, 0x1.0c87e147ae148p+14, 0x1.b2bd851eb851fp+13,
        0x1.ad9799999999ap+14, -0x1.2c0ad70a3d70ap+14, 0x1.d3c8f5c28f5c3p+13, 0x1.ce455c28f5c29p+13, -0x1.e5f8c28f5c28fp+14, -0x1.68a6b851eb852p+13,
        0x1.96cf70a3d70a4p+13, 0x1.e79147ae147aep+13, -0x1.7bb4a7ef9db23p+12, -0x1.7ed48f5c28f5cp+13, 0x1.5f5c666666666p+13, 0x1.ff04147ae147bp+13,
        0x1.3506147ae147bp+9, -0x1.4e5dc28f5c28fp+13, 0x1.2b09ed916872bp+13, 0x1.0a1e666666666p+14, -0x1.a5cc560418937p+12, -0x1.fea7645a1cac1p+12,
        0x1.fa7a1cac08312p+12, 0x1.13a147ae147aep+14, -0x1.ef890a3d70a3dp+13, -0x1.8150c083126e9p+12, 0x1.a982147ae147bp+12, 0x1.1c1f70a3d70a4p+14,
        -0x1.1022f05a708eep+6, -0x1.a304b851eb852p+12, 0x1.5cf683126e979p+12, 0x1.2399851eb851fp+14, -0x1.8d4147ae147aep+13, -0x1.033ac083126e9p+12,
        0x1.19422d0e56042p+12, 0x1.29f4e147ae148p+14, -0x1.1793e147ae148p+14, -0x1.80cf0a3d70a3dp+11, 0x1.b841810624dd3p+11, 0x1.2f55666666666p+14,
        -0x1.96831eb851eb8p+13, -0x1.76706a7ef9db2p+11, 0x1.3e7a4dd2f1aa0p+11, 0x1.33a7f5c28f5c3p+14, -0x1.2425eb851eb85p+15, 0x1.9c7d3c3611340p+8,
        0x1.9bea9fbe76c8bp+10, 0x1.36ccf5c28f5c3p+14, -0x1.3726666666666p+14, -0x1.0cbce075f6fd2p+7, 0x1.4708f9096bb99p+9, 0x1.38d58f5c28f5cp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.df8fe76c8b439p+11, 0x1.e004816f0068ep+6,
        0x0.0p+0, 0x0.0p+0, -0x1.8adb99999999ap+12, 0x1.6cfb6113404eap+9, 0x1.fd4cfd08d4badp-1, 0x1.a2a962ba5f61ep-9,
        -0x1.6f22ccccccccdp+17, 0x1.bc870624dd2f2p+12, 0x1.4322d0e560419p+3, 0x1.59655c2544de0p-5, -0x1.ba3959999999ap+17, 0x1.16baeb851eb85p+14,
        0x1.60f7a24894c44p+6, 0x1.f515f02c4d65ep-2, -0x1.f5aca00000000p+19, 0x1.aefaf5c28f5c3p+15, 0x1.6c41a9fbe76c9p+8, 0x1.5bd955714b9cbp+1,
        -0x1.3fd6700000000p+20, 0x1.6b2f947ae147bp+16, 0x1.2bea9fbe76c8bp+10, 0x1.7c4a8c154c986p+3, -0x1.fe00400000000p+20, 0x1.1f8359999999ap+17,
        0x1.6af5916872b02p+11, 0x1.3520370cdc875p+5, -0x1.2592900000000p+21, 0x1.65ed333333333p+17, 0x1.6af03d70a3d71p+12, 0x1.9b9566cf41f21p+6,
        -0x1.274ff80000000p+21, 0x1.7f8d19999999ap+17, 0x1.3254e76c8b439p+13, 0x1.cea226809d495p+7, -0x1.05bd680000000p+21, 0x1.68a3b33333333p+17,
        0x1.c488e147ae148p+13, 0x1.c4fa6b50b0f28p+8, -0x1.aca1900000000p+20, 0x1.320a333333333p+17, 0x1.2ce099999999ap+14, 0x1.8c74ed916872bp+9,
        -0x1.7bfa100000000p+20, 0x1.ec3099999999ap+16, 0x1.706e28f5c28f6p+14, 0x1.3cdf2b020c49cp+10, -0x1.d834400000000p+19, 0x1.33f9c7ae147aep+16,
        0x1.a4de333333333p+14, 0x1.d68010624dd2fp+10, -0x1.1d0b09999999ap+19, 0x1.5d71f0a3d70a4p+15, 0x1.c64d0a3d70a3dp+14, 0x1.47ff6c8b43958p+11,
        -0x1.11a5700000000p+19, 0x1.bbd1147ae147bp+14, 0x1.d7e699999999ap+14, 0x1.b2ab2b020c49cp+11, -0x1.5de30cccccccdp+18, 0x1.7b3d5810624ddp+12,
        0x1.da23666666666p+14, 0x1.1499374bc6a7fp+12, -0x1.b689f33333333p+17, -0x1.0313d4fdf3b64p+13, 0x1.cd851eb851eb8p+14, 0x1.53f56872b020cp+12,
        -0x1.8cd0800000000p+16, -0x1.199aeb851eb85p+14, 0x1.b639eb851eb85p+14, 0x1.95a70a3d70a3dp+12, -0x1.6fd40a3d70a3dp+15, -0x1.47cfccccccccdp+14,
        0x1.98e9c28f5c28fp+14, 0x1.d81c3126e978dp+12, -0x1.650e7ae147ae1p+16, -0x1.15d0c28f5c28fp+14, 0x1.797a0a3d70a3dp+14, 0x1.0d250c49ba5e3p+13,
        -0x1.0f7a666666666p+15, -0x1.44d3851eb851fp+14, 0x1.57ca147ae147bp+14, 0x1.2dbcd4fdf3b64p+13, 0x1.3986000000000p+14, -0x1.52ef000000000p+14,
        0x1.34c3851eb851fp+14, 0x1.4d315c28f5c29p+13, -0x1.234c5eb851eb8p+16, -0x1.906f851eb851fp+13, 0x1.1474666666666p+14, 0x1.6b2ea3d70a3d7p+13,
        0x1.036f99999999ap+14, -0x1.210a7ae147ae1p+14, 0x1.e84c51eb851ecp+13, 0x1.87cf99999999ap+13, -0x1.36ba7ef9db22dp+10, -0x1.b17deb851eb85p+13,
        0x1.aa703d70a3d71p+13, 0x1.a24e51eb851ecp+13, -0x1.4dda1eb851eb8p+14, -0x1.448f851eb851fp+13, 0x1.74a0f5c28f5c3p+13, 0x1.bae770a3d70a4p+13,
        0x1.a715604189375p+9, -0x1.5552666666666p+13, 0x1.41cfeb851eb85p+13, 0x1.d1a08f5c28f5cp+13, -0x1.0db570a3d70a4p+14, -0x1.de06c8b439581p+12,
        0x1.1327ae147ae14p+13, 0x1.e63028f5c28f6p+13, -0x1.73f04dd2f1aa0p+12, -0x1.e1f61cac08312p+12, 0x1.cfa95810624ddp+12, 0x1.f8ba3d70a3d71p+13,
        -0x1.5f5aa3d70a3d7p+13, -0x1.731e560418937p+12, 0x1.7f36b43958106p+12, 0x1.047fe147ae148p+14, -0x1.b5874bc6a7efap+12, -0x1.50650e5604189p+12,
        0x1.3598b851eb852p+12, 0x1.0b8899999999ap+14, -0x1.0fde47ae147aep+14, -0x1.a70b3b645a1cbp+11, 0x1.e6295810624ddp+11, 0x1.116d5c28f5c29p+14,
        -0x1.b04051eb851ecp+14, -0x1.d75a6e978d4fep+10, 0x1.670a4dd2f1aa0p+11, 0x1.163a70a3d70a4p+14, -0x1.82685c28f5c29p+14, -0x1.79c7be76c8b44p+10,
        0x1.c0fa5e353f7cfp+10, 0x1.19cfae147ae14p+14, -0x1.27e0851eb851fp+14, -0x1.bb53d07c84b5ep+8, 0x1.8ad74bc6a7efap+9, 0x1.1bf8147ae147bp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.c0d5b22d0e560p+10, 0x1.99ec226809d49p+6, 0x0.0p+0, 0x0.0p+0, -0x1.8770e147ae148p+14, 0x1.3611eb851eb85p+10,
        0x1.4e13b18dac259p+0, 0x1.78cba9f33f389p-8, -0x1.6c8ce66666666p+15, 0x1.16db74bc6a7f0p+12, 0x1.2032bfdb4cc25p+4, 0x1.b7983799ca410p-4,
        -0x1.0a13e00000000p+18, 0x1.133bccccccccdp+14, 0x1.8a0b6ae7d566dp+6, 0x1.8ac8f09f39ec9p-1, -0x1.dabde66666666p+18, 0x1.2272dc28f5c29p+15,
        0x1.9a1aee631f8a1p+8, 0x1.0c5e6362a5e78p+2, -0x1.37b46cccccccdp+19, 0x1.e0a13851eb852p+15, 0x1.240072b020c4ap+10, 0x1.ff82e87d2c7b9p+3,
        -0x1.2648f00000000p+20, 0x1.8250d70a3d70ap+16, 0x1.4992147ae147bp+11, 0x1.7b1c52e72da12p+5, -0x1.1834800000000p+20, 0x1.b02019999999ap+16,
        0x1.38cd3f7ced917p+12, 0x1.d97c6a7ef9db2p+6, -0x1.14bb600000000p+20, 0x1.c37499999999ap+16, 0x1.f587374bc6a7fp+12, 0x1.f5bd70a3d70a4p+7,
        -0x1.03b4600000000p+20, 0x1.a9fa19999999ap+16, 0x1.65910a3d70a3dp+13, 0x1.d4431f8a0902ep+8, -0x1.5fe2d00000000p+19, 0x1.51f31eb851eb8p+16,
        0x1.cf8370a3d70a4p+13, 0x1.8ad075f6fd220p+9, -0x1.91e3433333333p+19, 0x1.2e1b23d70a3d7p+16, 0x1.1763333333333p+14, 0x1.321883126e979p+10,
        -0x1.7c4439999999ap+18, 0x1.53c2fae147ae1p+15, 0x1.3cf199999999ap+14, 0x1.bcc1fbe76c8b4p+10, -0x1.9992acccccccdp+18, 0x1.05a6c28f5c28fp+15,
        0x1.558b1eb851eb8p+14, 0x1.30e0f5c28f5c3p+11, -0x1.724a266666666p+17, 0x1.768170a3d70a4p+13, 0x1.62818f5c28f5cp+14, 0x1.8f82e147ae148p+11,
        -0x1.a1978cccccccdp+17, 0x1.a0ee7ef9db22dp+12, 0x1.64628f5c28f5cp+14, 0x1.f75b7ced91687p+11, -0x1.de8b3851eb852p+15, -0x1.a1bb4bc6a7efap+12,
        0x1.5d34eb851eb85p+14, 0x1.3346083126e98p+12, -0x1.eec099999999ap+16, -0x1.3e436c8b43958p+12, 0x1.4f5d8f5c28f5cp+14, 0x1.6cee666666666p+12,
        -0x1.1e91d70a3d70ap+15, -0x1.93ce8f5c28f5cp+13, 0x1.3c2d333333333p+14, 0x1.a7f0f5c28f5c3p+12, -0x1.5fbafae147ae1p+15, -0x1.7d82ccccccccdp+13,
        0x1.24c4f5c28f5c3p+14, 0x1.e2a9a1cac0831p+12, -0x1.a44e10624dd2fp+12, -0x1.be50666666666p+13, 0x1.0ba23d70a3d71p+14, 0x1.0e2f3f7ced917p+13,
        -0x1.ebc1ae147ae14p+14, -0x1.5e17333333333p+13, 0x1.e4a0000000000p+13, 0x1.2a0eef9db22d1p+13, 0x1.2d67e353f7ceep+12, -0x1.95f0b851eb852p+13,
        0x1.b20c28f5c28f6p+13, 0x1.44d07ae147ae1p+13, -0x1.1e103851eb852p+15, -0x1.00f2ced916873p+13, 0x1.81c8b851eb852p+13, 0x1.5e0799999999ap+13,
        0x1.815381d7dbf48p+9, -0x1.5389c28f5c28fp+13, 0x1.51b547ae147aep+13, 0x1.75c3eb851eb85p+13, -0x1.be5dc28f5c28fp+13, -0x1.edfef9db22d0ep+12,
        0x1.23435810624ddp+13, 0x1.8b6dd70a3d70ap+13, -0x1.e718666666666p+13, -0x1.b1e3cac083127p+12, 0x1.f081fbe76c8b4p+12, 0x1.9f2228f5c28f6p+13,
        0x1.be314fdf3b646p+11, -0x1.e0948b4395810p+12, 0x1.9cd020c49ba5ep+12, 0x1.b0ab70a3d70a4p+13, -0x1.58f03d70a3d71p+14, -0x1.dae2f1a9fbe77p+11,
        0x1.539d4bc6a7efap+12, 0x1.bfd199999999ap+13, -0x1.53967ae147ae1p+14, -0x1.cca9db22d0e56p+11, 0x1.0d8bdb22d0e56p+12, 0x1.ccf28f5c28f5cp+13,
        -0x1.1fd83d70a3d71p+14, -0x1.a7cced916872bp+11, 0x1.88606a7ef9db2p+11, 0x1.d78ee147ae148p+13, -0x1.52778a3d70a3dp+15, 0x1.7ce2f837b4a23p+7,
        0x1.f9d77ced91687p+10, 0x1.df53d70a3d70ap+13, -0x1.8ea3666666666p+14, -0x1.03038b04ab607p+6, 0x1.97fdc28f5c28fp+9, 0x1.e44dae147ae14p+13,
    },
    {
        0x1.909d8a3980000p+41, 0x1.9fb94cccccccdp+18, 0x1.1e3d3126e978dp+13, 0x1.af330be0ded29p+7, -0x1.63249c1980000p+38, 0x1.731c790000000p+26,
        0x1.7e8fae147ae14p+13, 0x1.af8cf41f212d7p+7, -0x1.0c06b34800000p+33, 0x1.62c6300000000p+22, 0x1.29dc28f5c28f6p+14, 0x1.b3ff7ced91687p+7,
        0x1.0889ec8000000p+31, -0x1.65b3c00000000p+20, 0x1.3821851eb851fp+14, 0x1.c119a6b50b0f2p+7, -0x1.804f6c4000000p+28, 0x1.6d7ef00000000p+20,
        0x1.453e3d70a3d71p+14, 0x1.da8a9930be0dfp+7, 0x1.0dd0670000000p+26, 0x1.9a4dc66666666p+18, 0x1.618cf5c28f5c3p+14, 0x1.04585f06f6944p+8,
        0x1.b5f2740000000p+26, 0x1.300af33333333p+18, 0x1.7e4e000000000p+14, 0x1.292566cf41f21p+8, -0x1.0a1a580000000p+26, 0x1.df4ed9999999ap+19,
        0x1.ad6547ae147aep+14, 0x1.616837b4a233ap+8, 0x1.5aadf10000000p+25, 0x1.70cdf9999999ap+18, 0x1.eb0270a3d70a4p+14, 0x1.b8124dd2f1aa0p+8,
        -0x1.2657c20000000p+24, 0x1.911df9999999ap+19, 0x1.1a7aae147ae14p+15, 0x1.1aa3fb15b573fp+9, -0x1.79b2c40000000p+22, 0x1.51e5e9999999ap+19,
        0x1.4c9319999999ap+15, 0x1.7713089a02752p+9, -0x1.4d2a320000000p+24, 0x1.83e2033333333p+19, 0x1.858c1eb851eb8p+15, 0x1.fb35810624dd3p+9,
        -0x1.5c24100000000p+23, 0x1.2351b33333333p+19, 0x1.c286051eb851fp+15, 0x1.5a76666666666p+10, -0x1.7c83900000000p+23, 0x1.045ac33333333p+19,
        0x1.fc69f5c28f5c3p+15, 0x1.d741cac083127p+10, -0x1.d47b040000000p+23, 0x1.c2c0a00000000p+18, 0x1.187e970a3d70ap+16, 0x1.3cf322d0e5604p+11,
        -0x1.a681140000000p+22, 0x1.94e119999999ap+17, 0x1.2a6f0a3d70a3dp+16, 0x1.a2efdf3b645a2p+11, -0x1.d3356c0000000p+22, 0x1.129759999999ap+17,
        0x1.32080a3d70a3dp+16, 0x1.0dfc04189374cp+12, -0x1.b878e00000000p+21, -0x1.4299eb851eb85p+13, 0x1.2fb54a3d70a3dp+16, 0x1.535989374bc6ap+12,
        -0x1.9416080000000p+21, -0x1.90335c28f5c29p+15, 0x1.23d19eb851eb8p+16, 0x1.9f4547ae147aep+12, -0x1.b85b200000000p+20, -0x1.a9ab000000000p+16,
        0x1.109387ae147aep+16, 0x1.efc70e5604189p+12, -0x1.b59a733333333p+18, -0x1.1433333333333p+17, 0x1.ef4f70a3d70a4p+15, 0x1.210816872b021p+13,
        -0x1.9dcd266666666p+19, -0x1.bce3000000000p+16, 0x1.ba5170a3d70a4p+15, 0x1.49dd99999999ap+13, 0x1.63208cccccccdp+16, -0x1.f69c333333333p+16,
        0x1.846accccccccdp+15, 0x1.71c547ae147aep+13, -0x1.41f8ecccccccdp+18, -0x1.6782bae147ae1p+16, 0x1.513c75c28f5c3p+15, 0x1.97bf1eb851eb8p+13,
        0x1.df89f5c28f5c3p+15, -0x1.64a9c7ae147aep+16, 0x1.21db6147ae148p+15, 0x1.bbb0a3d70a3d7p+13, 0x1.3947d70a3d70ap+16, -0x1.1e7d7851eb852p+16,
        0x1.ede7b851eb852p+14, 0x1.dcfe000000000p+13, -0x1.9c83e66666666p+16, -0x1.9065b33333333p+15, 0x1.a513e147ae148p+14, 0x1.fbb75c28f5c29p+13,
        0x1.133f6147ae148p+15, -0x1.7af3f0a3d70a4p+15, 0x1.6460b851eb852p+14, 0x1.0c0428f5c28f6p+14, 0x1.0c5e30a3d70a4p+16, -0x1.3533800000000p+15,
        0x1.2b9deb851eb85p+14, 0x1.18d41eb851eb8p+14, -0x1.9e7b0a3d70a3dp+13, -0x1.a334851eb851fp+14, 0x1.faafeb851eb85p+13, 0x1.24673d70a3d71p+14,
        0x1.2156147ae147bp+10, -0x1.62067ae147ae1p+14, 0x1.acb2b851eb852p+13, 0x1.2ef00a3d70a3dp+14, 0x1.5c5feb851eb85p+13, -0x1.2487333333333p+14,
        0x1.68d1c28f5c28fp+13, 0x1.386eccccccccdp+14, 0x1.938810624dd2fp+8, -0x1.bc4e147ae147bp+13, 0x1.2f866c8b43958p+13, 0x1.40f1ae147ae14p+14,
        -0x1.5b68605681ecdp+6, -0x1.64d1c28f5c28fp+13, 0x1.fe313f7ced917p+12, 0x1.48928f5c28f5cp+14, 0x1.59b86a7ef9db2p+11, -0x1.2473ef9db22d1p+13,
        0x1.ab4c7ae147ae1p+12, 0x1.4f5fc28f5c28fp+14, 0x1.dfcd013a92a30p+9, -0x1.c983645a1cac1p+12, 0x1.654126e978d50p+12, 0x1.5567e147ae148p+14,
        -0x1.c0e92f1a9fbe7p+11, -0x1.5a2b374bc6a7fp+12, 0x1.2a61810624dd3p+12, 0x1.5abec28f5c28fp+14, 0x1.e7b765fd8adacp+8, -0x1.2e5eed916872bp+12,
        0x1.eef7126e978d5p+11, 0x1.5f74a3d70a3d7p+14, -0x1.ed0410624dd2fp+11, -0x1.b3fd810624dd3p+11, 0x1.97f89ba5e353fp+11, 0x1.638eeb851eb85p+14,
        -0x1.00117ced91687p+13, -0x1.3cb3851eb851fp+11, 0x1.4c6fd70a3d70ap+11, 0x1.671e99999999ap+14, 0x1.c4b71a9fbe76dp+10, -0x1.79c4bc6a7ef9ep+11,
        0x1.05520c49ba5e3p+11, 0x1.6a25c28f5c28fp+14, -0x1.1537ed916872bp+13, -0x1.38e45a1cac083p+10, 0x1.943bc6a7ef9dbp+10, 0x1.6c988f5c28f5cp+14,
        -0x1.4f1e3d70a3d71p+13, -0x1.ca6c1bda5119dp+9, 0x1.27b73b645a1cbp+10, 0x1.6e97d70a3d70ap+14, -0x1.5e2a3d70a3d71p+13, -0x1.038cf41f212d7p+9,
        0x1.6d6d7a786c227p+9, 0x1.700ed70a3d70ap+14, -0x1.053be56041893p+13, -0x1.a05758e219653p+6, 0x1.3356bb98c7e28p+8, 0x1.70ef0a3d70a3dp+14,
        0x1.d9e92447c0000p+40, 0x1.bab6f60000000p+24, 0x1.2ac189374bc6ap+12, 0x1.885f36262cba7p+6, -0x1.fdd00bfc00000p+38, 0x1.dd5f9e0000000p+26,
        0x1.daacd916872b0p+12, 0x1.88c7160956c0dp+6, 0x1.9fabd1c800000p+33, -0x1.d1a7440000000p+22, 0x1.b1e199999999ap+13, 0x1.8fe27a63736cep+6,
        -0x1.9077880000000p+30, 0x1.0276000000000p+21, 0x1.a1f947ae147aep+13, 0x1.a0c2a9930be0ep+6, 0x1.a203ea0000000p+29, -0x1.cae4b33333333p+19,
        0x1.b65170a3d70a4p+13, 0x1.c495cfaacd9e8p+6, -0x1.9a61210000000p+26, 0x1.d901c00000000p+19, 0x1.d36c7ae147ae1p+13, 0x1.ff80000000000p+6,
        0x1.b528e40000000p+24, 0x1.f44e133333333p+18, 0x1.0cca3d70a3d71p+14, 0x1.329ced916872bp+7, 0x1.1e4b780000000p+23, 0x1.2072933333333p+19,
        0x1.3646666666666p+14, 0x1.8371d14e3bcd3p+7, 0x1.3e0d500000000p+19, 0x1.3ecb833333333p+19, 0x1.6fc951eb851ecp+14, 0x1.00d10cb295e9ep+8,
        -0x1.34df780000000p+22, 0x1.5d06dcccccccdp+19, 0x1.bc885c28f5c29p+14, 0x1.6208a0902de01p+8, -0x1.8f8ef40000000p+24, 0x1.a70e433333333p+19,
        0x1.0fda51eb851ecp+15, 0x1.f605119ce075fp+8, -0x1.7372400000000p+21, 0x1.2de5866666666p+19, 0x1.491d9eb851eb8p+15, 0x1.69f3da5119ce0p+9,
        -0x1.4d94f40000000p+24, 0x1.82dc233333333p+19, 0x1.87e34cccccccdp+15, 0x1.040b53f7ced91p+10, -0x1.916d000000000p+23, 0x1.194ee9999999ap+19,
        0x1.ca7b3d70a3d71p+15, 0x1.737c5a1cac083p+10, -0x1.6c30f80000000p+23, 0x1.c0ec666666666p+18, 0x1.01f9b851eb852p+16, 0x1.03efa5e353f7dp+11,
        -0x1.41eca80000000p+23, 0x1.3e9dc66666666p+18, 0x1.187e59999999ap+16, 0x1.629b74bc6a7f0p+11, -0x1.bf1e9c0000000p+22, 0x1.3f24ccccccccdp+17,
        0x1.2513ee147ae14p+16, 0x1.d5ee4dd2f1aa0p+11, -0x1.b40a900000000p+21, 0x1.11edf5c28f5c3p+14, 0x1.260787ae147aep+16, 0x1.2dc08b4395810p+12,
        -0x1.bd98880000000p+21, -0x1.41bbe147ae148p+14, 0x1.1db1b5c28f5c3p+16, 0x1.77aa6a7ef9db2p+12, -0x1.3eff700000000p+20, -0x1.959de66666666p+16,
        0x1.0d7091eb851ecp+16, 0x1.c6eb810624dd3p+12, -0x1.5e49800000000p+20, -0x1.8ad1666666666p+16, 0x1.ef1f1eb851eb8p+15, 0x1.0c4a1cac08312p+13,
        -0x1.1dffa66666666p+18, -0x1.f86899999999ap+16, 0x1.bce7800000000p+15, 0x1.3562df3b645a2p+13, -0x1.89e4b33333333p+17, -0x1.b9af4cccccccdp+16,
        0x1.88bdc7ae147aep+15, 0x1.5d80ccccccccdp+13, -0x1.e7aed9999999ap+17, -0x1.7097451eb851fp+16, 0x1.573d6b851eb85p+15, 0x1.841a147ae147bp+13,
        0x1.c1adae147ae14p+14, -0x1.5bc168f5c28f6p+16, 0x1.285a6147ae148p+15, 0x1.a8baf5c28f5c3p+13, -0x1.5e8899999999ap+15, -0x1.0e7a4f5c28f5cp+16,
        0x1.fba30a3d70a3dp+14, 0x1.cae08f5c28f5cp+13, 0x1.01acd47ae147bp+16, -0x1.da08bd70a3d71p+15, 0x1.b07c8f5c28f5cp+14, 0x1.ea8570a3d70a4p+13,
        0x1.dfc83126e978dp+10, -0x1.625b051eb851fp+15, 0x1.6fb299999999ap+14, 0x1.03c470a3d70a4p+14, -0x1.fc1747ae147aep+13, -0x1.184a5c28f5c29p+15,
        0x1.386570a3d70a4p+14, 0x1.11110a3d70a3dp+14, 0x1.da73c36113405p+8, -0x1.d465eb851eb85p+14, 0x1.07f3eb851eb85p+14, 0x1.1d2e851eb851fp+14,
        0x1.5e7b051eb851fp+15, -0x1.9913eb851eb85p+14, 0x1.bbab5c28f5c29p+13, 0x1.281d147ae147bp+14, -0x1.7c15eb851eb85p+13, -0x1.0c31666666666p+14,
        0x1.76ae147ae147bp+13, 0x1.31ead70a3d70ap+14, -0x1.5203d70a3d70ap+10, -0x1.ce13851eb851fp+13, 0x1.3ca028f5c28f6p+13, 0x1.3acc99999999ap+14,
        0x1.21c5ae147ae14p+14, -0x1.9914ccccccccdp+13, 0x1.09c39db22d0e5p+13, 0x1.42c11eb851eb8p+14, -0x1.aad799999999ap+13, -0x1.f9153b645a1cbp+12,
        0x1.c0451a9fbe76dp+12, 0x1.49d599999999ap+14, 0x1.e5efae147ae14p+12, -0x1.044472b020c4ap+13, 0x1.7862353f7ced9p+12, 0x1.5034666666666p+14,
        -0x1.6b2570a3d70a4p+13, -0x1.3fd4ed916872bp+12, 0x1.3ab92f1a9fbe7p+12, 0x1.55d17ae147ae1p+14, 0x1.0cca2d0e56042p+9, -0x1.4d48666666666p+12,
        0x1.044eb020c49bap+12, 0x1.5acceb851eb85p+14, 0x1.1e75439581062p+12, -0x1.186389374bc6ap+12, 0x1.a8ba2d0e56042p+11, 0x1.5f18851eb851fp+14,
        -0x1.74635c28f5c29p+13, -0x1.01a4ac083126fp+11, 0x1.5cda353f7ced9p+11, 0x1.62c9333333333p+14, -0x1.c0ddfa43fe5c9p+8, -0x1.7042b020c49bap+11,
        0x1.162dc28f5c28fp+11, 0x1.65ff3d70a3d71p+14, -0x1.514770a3d70a4p+13, -0x1.41bb126e978d5p+10, 0x1.acfb126e978d5p+10, 0x1.689c70a3d70a4p+14,
        -0x1.b60e395810625p+12, -0x1.6d9a3d70a3d71p+10, 0x1.3374083126e98p+10, 0x1.6ab870a3d70a4p+14, -0x1.178cccccccccdp+14, 0x1.251b645a1cac1p+7,
        0x1.829044d013a93p+9, 0x1.6c3a147ae147bp+14, -0x1.fedad0e560419p+12, -0x1.2b2e219652bd4p+7, 0x1.1fcf6fd21ff2ep+8, 0x1.6d2b3d70a3d71p+14,
        0x1.22841cdd40000p+40, -0x1.fbc8c00000000p+21, 0x1.00a51a9fbe76dp+12, 0x1.ab74fb549f948p+4, -0x1.3c76ae4d00000p+37, 0x1.0954150000000p+25,
        0x1.3d3316872b021p+12, 0x1.acac083126e98p+4, 0x1.b75661f800000p+32, -0x1.26e5680000000p+22, 0x1.79eb74bc6a7f0p+12, 0x1.b9cbc6a7ef9dbp+4,
        0x1.35fd3d2000000p+30, -0x1.95f749999999ap+19, 0x1.485d5810624ddp+12, 0x1.d55566cf41f21p+4, -0x1.908f8e0000000p+28, 0x1.1fddc00000000p+20,
        0x1.693fb645a1cacp+12, 0x1.057785729b281p+5, 0x1.7ca4df8000000p+27, -0x1.e8ab0a3d70a3dp+15, 0x1.ad2722d0e5604p+12, 0x1.3c9c8754f3776p+5,
        -0x1.e1405f0000000p+25, 0x1.613bfcccccccdp+19, 0x1.fcf6560418937p+12, 0x1.97b5e2046c765p+5, 0x1.486d260000000p+24, 0x1.8466866666666p+18,
        0x1.451f47ae147aep+13, 0x1.1e62f05a708eep+6, -0x1.049a3c0000000p+23, 0x1.2bd9d00000000p+19, 0x1.9ea970a3d70a4p+13, 0x1.a740346dc5d64p+6,
        -0x1.493ae40000000p+23, 0x1.4b054cccccccdp+19, 0x1.118399999999ap+14, 0x1.472f9db22d0e5p+7, -0x1.8562940000000p+23, 0x1.6878000000000p+19,
        0x1.6971d70a3d70ap+14, 0x1.030f837b4a234p+8, -0x1.1dac580000000p+24, 0x1.8b73433333333p+19, 0x1.d99ac28f5c28fp+14, 0x1.9cb61e4f765fep+8,
        -0x1.1781c00000000p+24, 0x1.770cdcccccccdp+19, 0x1.2eda147ae147bp+15, 0x1.4608c154c985fp+9, -0x1.95030c0000000p+23, 0x1.3601b33333333p+19,
        0x1.73d1a3d70a3d7p+15, 0x1.f6feb851eb852p+9, -0x1.7d81640000000p+23, 0x1.0739f00000000p+19, 0x1.b5b3eb851eb85p+15, 0x1.77045a1cac083p+10,
        -0x1.5243c80000000p+23, 0x1.8ded800000000p+18, 0x1.eea88f5c28f5cp+15, 0x1.0da50e5604189p+11, -0x1.b40c440000000p+22, 0x1.bdd98cccccccdp+17,
        0x1.0ad47ae147ae1p+16, 0x1.7537d70a3d70ap+11, -0x1.5568580000000p+22, 0x1.bce8333333333p+16, 0x1.135747ae147aep+16, 0x1.f0a25e353f7cfp+11,
        -0x1.4efe980000000p+21, -0x1.0b3078d4fdf3bp+13, 0x1.10fca147ae148p+16, 0x1.3e80c083126e9p+12, -0x1.f70d800000000p+20, -0x1.9bde947ae147bp+15,
        0x1.05b9b0a3d70a4p+16, 0x1.8ab5374bc6a7fp+12, -0x1.2244900000000p+20, -0x1.5d5a0cccccccdp+16, 0x1.e8913851eb852p+15, 0x1.dad1126e978d5p+12,
        -0x1.56c5733333333p+19, -0x1.90bd4cccccccdp+16, 0x1.bd068f5c28f5cp+15, 0x1.162f9ba5e353fp+13, -0x1.28e0a66666666p+17, -0x1.ab71800000000p+16,
        0x1.8d4bae147ae14p+15, 0x1.3e9d1eb851eb8p+13, -0x1.a1e3f9999999ap+18, -0x1.4c16428f5c28fp+16, 0x1.5e15800000000p+15, 0x1.65cbae147ae14p+13,
        0x1.e329c00000000p+17, -0x1.79c86e147ae14p+16, 0x1.2ff5b851eb852p+15, 0x1.8b507ae147ae1p+13, -0x1.6972d9999999ap+17, -0x1.da4b0a3d70a3dp+15,
        0x1.06a26b851eb85p+15, 0x1.ae60f5c28f5c3p+13, -0x1.49c0000000000p+13, -0x1.cc1c47ae147aep+15, 0x1.c3a751eb851ecp+14, 0x1.cf58000000000p+13,
        0x1.4e2870a3d70a4p+16, -0x1.92970a3d70a3dp+15, 0x1.8027f5c28f5c3p+14, 0x1.edb55c28f5c29p+13, -0x1.00a0851eb851fp+15, -0x1.12d5d1eb851ecp+15,
        0x1.474e147ae147bp+14, 0x1.04ba47ae147aep+14, 0x1.5f9f28f5c28f6p+14, -0x1.ef3828f5c28f6p+14, 0x1.1667eb851eb85p+14, 0x1.11781eb851eb8p+14,
        0x1.675ebedfa43fep+9, -0x1.78aff5c28f5c3p+14, 0x1.d7ee3d70a3d71p+13, 0x1.1d0751eb851ecp+14, -0x1.9a01ae147ae14p+13, -0x1.25a6eb851eb85p+14,
        0x1.8f987ae147ae1p+13, 0x1.2782ae147ae14p+14, 0x1.d3b0c28f5c28fp+14, -0x1.164dccccccccdp+14, 0x1.50143d70a3d71p+13, 0x1.30f6666666666p+14,
        -0x1.1b66bc6a7ef9ep+12, -0x1.6a9f1eb851eb8p+13, 0x1.1ba43d70a3d71p+13, 0x1.39633d70a3d71p+14, -0x1.30fcd70a3d70ap+13, -0x1.20cba1cac0831p+13,
        0x1.e03bb645a1cacp+12, 0x1.40fe851eb851fp+14, 0x1.744ca3d70a3d7p+13, -0x1.1dadb645a1cacp+13, 0x1.9230d0e560419p+12, 0x1.47cd47ae147aep+14,
        -0x1.1737f3b645a1dp+13, -0x1.5b331a9fbe76dp+12, 0x1.5133b22d0e560p+12, 0x1.4dccccccccccdp+14, -0x1.9d13ced916873p+12, -0x1.3434353f7ced9p+12,
        0x1.1967ba5e353f8p+12, 0x1.5326851eb851fp+14, 0x1.5030fdf3b645ap+12, -0x1.39b59db22d0e5p+12, 0x1.cc0b126e978d5p+11, 0x1.57d1d70a3d70ap+14,
        -0x1.a6f0000000000p+13, -0x1.184276c8b4396p+11, 0x1.77b472b020c4ap+11, 0x1.5bce0a3d70a3dp+14, 0x1.21fc395810625p+11, -0x1.b361d2f1a9fbep+11,
        0x1.296e978d4fdf4p+11, 0x1.5f4151eb851ecp+14, -0x1.759dae147ae14p+13, -0x1.3a8645a1cac08p+10, 0x1.cba79db22d0e5p+10, 0x1.620a147ae147bp+14,
        -0x1.14cf5e353f7cfp+13, -0x1.642072b020c4ap+10, 0x1.4c7e147ae147bp+10, 0x1.644f70a3d70a4p+14, -0x1.63ac147ae147bp+13, -0x1.42c18fc504817p+9,
        0x1.9ffb2617c1bdap+9, 0x1.65f1c28f5c28fp+14, -0x1.05e9bc6a7ef9ep+13, -0x1.023532617c1bep+8, 0x1.7aa44d013a92ap+8, 0x1.66f40a3d70a3dp+14,
        -0x1.77af94caa0000p+42, 0x1.6b47e48000000p+26, 0x1.37f7a5e353f7dp+11, 0x1.9593c46d82ba6p+1, 0x1.74fe252000000p+30, -0x1.3877333333333p+18,
        0x1.9703c4b09e98ep+4, 0x1.9a79702e6644ep+1, -0x1.5133edc800000p+33, 0x1.bd13f00000000p+22, 0x1.08e6c4c5974e6p+4, 0x1.9a9f72f76e610p+1,
        0x1.b407124000000p+28, -0x1.61c079999999ap+18, 0x1.2004ccccccccdp+10, 0x1.cc8f32378ab0dp+1, -0x1.0363e80000000p+27, 0x1.5816f33333333p+18,
        0x1.37fd70a3d70a4p+10, 0x1.1377af640639dp+2, 0x1.4566cb0000000p+26, -0x1.2f2b851eb851fp+16, 0x1.8076c8b439581p+10, 0x1.7643c7d5ed070p+2,
        -0x1.edfa000000000p+21, 0x1.cb02a66666666p+17, 0x1.e103c6a7ef9dbp+10, 0x1.0cc09e55c0fcbp+3, -0x1.1dec840000000p+23, 0x1.2646533333333p+18,
        0x1.69db851eb851fp+11, 0x1.b639abf338716p+3, 0x1.3053666666666p+17, 0x1.3455a00000000p+18, 0x1.13c06e978d4fep+12, 0x1.8741b328b6d87p+4,
        -0x1.24c3a00000000p+23, 0x1.ce9ac00000000p+18, 0x1.a7ca560418937p+12, 0x1.6b10b0f27bb30p+5, -0x1.aafa900000000p+23, 0x1.23c6a00000000p+19,
        0x1.4a931eb851eb8p+13, 0x1.59ac1a8ac5c14p+6, -0x1.bd14000000000p+23, 0x1.47d1e9999999ap+19, 0x1.f4f75c28f5c29p+13, 0x1.47429c779a6b5p+7,
        -0x1.e0f1a40000000p+23, 0x1.5f1ed00000000p+19, 0x1.6a0b70a3d70a4p+14, 0x1.2c1aacd9e83e4p+8, -0x1.c061dc0000000p+23, 0x1.51e3200000000p+19,
        0x1.ef6f51eb851ecp+14, 0x1.070d182a9930cp+9, -0x1.9bbf940000000p+23, 0x1.2ccf7cccccccdp+19, 0x1.3f0d666666666p+15, 0x1.b524710cb295fp+9,
        -0x1.45ad340000000p+23, 0x1.d29fd33333333p+18, 0x1.8257800000000p+15, 0x1.5780e56041893p+10, -0x1.ad64580000000p+22, 0x1.33eee66666666p+18,
        0x1.b87f570a3d70ap+15, 0x1.fe7c5a1cac083p+10, -0x1.7e8a940000000p+22, 0x1.a1d519999999ap+17, 0x1.dd2e70a3d70a4p+15, 0x1.67dcd4fdf3b64p+11,
        -0x1.ac1e700000000p+21, 0x1.2aaa733333333p+16, 0x1.ed4523d70a3d7p+15, 0x1.e4685a1cac083p+11, -0x1.46d7a80000000p+21, 0x1.24ce5e353f7cfp+13,
        0x1.e8a870a3d70a4p+15, 0x1.38585a1cac083p+12, -0x1.0693800000000p+20, -0x1.dc57666666666p+15, 0x1.d342f5c28f5c3p+15, 0x1.842fef9db22d1p+12,
        -0x1.81e5566666666p+19, -0x1.21fcfae147ae1p+16, 0x1.b2a499999999ap+15, 0x1.d2f36872b020cp+12, -0x1.b66c59999999ap+18, -0x1.461059999999ap+16,
        0x1.8c5247ae147aep+15, 0x1.11610624dd2f2p+13, -0x1.1d1dc66666666p+18, -0x1.3ded666666666p+16, 0x1.62f4d1eb851ecp+15, 0x1.38d91eb851eb8p+13,
        -0x1.eb1899999999ap+16, -0x1.2e20c00000000p+16, 0x1.390cbd70a3d71p+15, 0x1.5f1d70a3d70a4p+13, 0x1.157d5c28f5c29p+16, -0x1.1ab4ae147ae14p+16,
        0x1.10b0f0a3d70a4p+15, 0x1.838af5c28f5c3p+13, -0x1.42850cccccccdp+17, -0x1.8496428f5c28fp+15, 0x1.d91651eb851ecp+14, 0x1.a5c0b851eb852p+13,
        0x1.8a85b33333333p+17, -0x1.c48e47ae147aep+15, 0x1.966c1eb851eb8p+14, 0x1.c5d2000000000p+13, -0x1.ae66266666666p+17, -0x1.91a67ae147ae1p+14,
        0x1.5e1accccccccdp+14, 0x1.e338a3d70a3d7p+13, 0x1.36a7f33333333p+17, -0x1.4b92dc28f5c29p+15, 0x1.2a215c28f5c29p+14, 0x1.feb5333333333p+13,
        -0x1.5cf3851eb851fp+15, -0x1.497999999999ap+14, 0x1.fb14666666666p+13, 0x1.0ba7ccccccccdp+14, -0x1.8cc2e978d4fdfp+11, -0x1.4008333333333p+14,
        0x1.b1fb5c28f5c29p+13, 0x1.17035c28f5c29p+14, 0x1.b4097ae147ae1p+14, -0x1.1f5151eb851ecp+14, 0x1.6f81851eb851fp+13, 0x1.214c851eb851fp+14,
        -0x1.9cc2000000000p+14, -0x1.59cfae147ae14p+13, 0x1.38883d70a3d71p+13, 0x1.2a8ceb851eb85p+14, 0x1.38d3c28f5c28fp+13, -0x1.764b5c28f5c29p+13,
        0x1.080c4fdf3b646p+13, 0x1.32f4f5c28f5c3p+14, -0x1.8d8283126e979p+12, -0x1.0307fbe76c8b4p+13, 0x1.bb0c353f7ced9p+12, 0x1.3a6947ae147aep+14,
        0x1.1a58d916872b0p+13, -0x1.ef9fb645a1cacp+12, 0x1.7273851eb851fp+12, 0x1.410d70a3d70a4p+14, -0x1.ae7947ae147aep+13, -0x1.14d4ccccccccdp+12,
        0x1.36325e353f7cfp+12, 0x1.46e43d70a3d71p+14, -0x1.cd0d2f1a9fbe7p+10, -0x1.32b6b020c49bap+12, 0x1.00451a9fbe76dp+12, 0x1.4c151eb851eb8p+14,
        -0x1.feadf3b645a1dp+9, -0x1.ee7820c49ba5ep+11, 0x1.9e6df3b645a1dp+11, 0x1.5087b851eb852p+14, -0x1.6e32147ae147bp+13, -0x1.118a76c8b4396p+11,
        0x1.4c235c28f5c29p+11, 0x1.544ca3d70a3d7p+14, -0x1.a953be76c8b44p+11, -0x1.500ec8b439581p+11, 0x1.fc3883126e979p+10, 0x1.5776a3d70a3d7p+14,
        -0x1.4ac4f5c28f5c3p+13, -0x1.4218624dd2f1bp+10, 0x1.703f7ced91687p+10, 0x1.59ebf5c28f5c3p+14, -0x1.3522f5c28f5c3p+14, 0x1.3e074213a0c6bp+3,
        0x1.dd9b9c0ebedfap+9, 0x1.5bc2d70a3d70ap+14, -0x1.81a10a3d70a3dp+13, -0x1.37ef62f9ca5bep+1, 0x1.84c2ca57a786cp+8, 0x1.5cef000000000p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x1.75f7d3e194043p-3, -0x1.09871edc00000p+34, 0x1.a1fe300000000p+21,
        0x0.0p+0, 0x1.75f7d3e194043p-3, 0x1.430cd48000000p+28, -0x1.6341400000000p+17, 0x1.801f40a2877eep+5, 0x1.9bf55ebc4df99p-3,
        -0x1.fc2d5c0000000p+26, 0x1.82b9b33333333p+17, 0x1.2f08fd9fd36f8p+5, 0x1.ac94482101018p-3, 0x1.d6cbd00000000p+22, 0x1.441c47ae147aep+14,
        0x1.ff85f06f69446p+6, 0x1.1e1d7f6cc7a97p-2, -0x1.6bb8940000000p+23, 0x1.082451eb851ecp+16, 0x1.8a2dd2f1a9fbep+7, 0x1.c87a7942e1fcep-2,
        0x1.647f700000000p+23, 0x1.2becb22d0e560p+13, 0x1.4140be0ded289p+8, 0x1.c02b01358a259p-1, -0x1.c230c40000000p+22, 0x1.f10de66666666p+16,
        0x1.099dcfaacd9e8p+9, 0x1.bf470eb24a6a8p+0, -0x1.c585800000000p+20, 0x1.156dd9999999ap+17, 0x1.0f34ccccccccdp+10, 0x1.0c4ea4a8c154dp+2,
        -0x1.0f5c780000000p+22, 0x1.c8490cccccccdp+17, 0x1.02b04189374bcp+11, 0x1.447ebaf102364p+3, -0x1.1a7d460000000p+23, 0x1.6874266666666p+18,
        0x1.ef2395810624ep+11, 0x1.873f52fc2656bp+4, -0x1.5def700000000p+23, 0x1.da020cccccccdp+18, 0x1.c65126e978d50p+12, 0x1.cace703afb7e9p+5,
        -0x1.4985a80000000p+23, 0x1.108589999999ap+19, 0x1.806b47ae147aep+13, 0x1.f89c779a6b50bp+6, -0x1.c703840000000p+23, 0x1.41632cccccccdp+19,
        0x1.2c2228f5c28f6p+14, 0x1.0060902de00d2p+8, -0x1.6c91740000000p+23, 0x1.22abecccccccdp+19, 0x1.aff0d70a3d70ap+14, 0x1.e38425aee6320p+8,
        -0x1.35a04c0000000p+23, 0x1.f438d9999999ap+18, 0x1.1c048a3d70a3dp+15, 0x1.a3a15810624ddp+9, -0x1.c42b7c0000000p+22, 0x1.7853acccccccdp+18,
        0x1.5ac22e147ae14p+15, 0x1.51aee978d4fdfp+10, -0x1.9108280000000p+22, 0x1.16df6cccccccdp+18, 0x1.8d1e75c28f5c3p+15, 0x1.fbe3c6a7ef9dbp+10,
        -0x1.cac0300000000p+21, 0x1.14fcf33333333p+17, 0x1.ad2847ae147aep+15, 0x1.684b22d0e5604p+11, -0x1.4784500000000p+21, 0x1.dc680a3d70a3dp+15,
        0x1.b8c8051eb851fp+15, 0x1.e4cd78d4fdf3bp+11, -0x1.950cd00000000p+20, -0x1.0ea34fdf3b646p+12, 0x1.b3320f5c28f5cp+15, 0x1.37f48f5c28f5cp+12,
        -0x1.7ca8666666666p+19, -0x1.7d75c7ae147aep+15, 0x1.9f5a23d70a3d7p+15, 0x1.8270dd2f1a9fcp+12, -0x1.1d66d9999999ap+19, -0x1.d03e147ae147bp+15,
        0x1.82aab851eb852p+15, 0x1.cf79a9fbe76c9p+12, -0x1.1b1cf66666666p+19, -0x1.d6cf8a3d70a3dp+15, 0x1.60f675c28f5c3p+15, 0x1.0ea2872b020c5p+13,
        0x1.adf6333333333p+16, -0x1.3d9887ae147aep+16, 0x1.3afaf0a3d70a4p+15, 0x1.3500c28f5c28fp+13, -0x1.df8570a3d70a4p+15, -0x1.d7440f5c28f5cp+15,
        0x1.1606f5c28f5c3p+15, 0x1.59c599999999ap+13, -0x1.228f666666666p+17, -0x1.795023d70a3d7p+15, 0x1.e9675c28f5c29p+14, 0x1.7cf7d70a3d70ap+13,
        0x1.d6e970a3d70a4p+15, -0x1.8d652e147ae14p+15, 0x1.a9637ae147ae1p+14, 0x1.9e4e000000000p+13, -0x1.978cf0a3d70a4p+15, -0x1.1872666666666p+15,
        0x1.6f89ccccccccdp+14, 0x1.bd430a3d70a3dp+13, 0x1.2eed333333333p+15, -0x1.0eadf0a3d70a4p+15, 0x1.3c1928f5c28f6p+14, 0x1.da0a7ae147ae1p+13,
        0x1.6911a1cac0831p+11, -0x1.92651eb851eb8p+14, 0x1.0f0c99999999ap+14, 0x1.f46970a3d70a4p+13, -0x1.567f333333333p+14, -0x1.3550666666666p+14,
        0x1.d149851eb851fp+13, 0x1.0651eb851eb85p+14, 0x1.3de9ccccccccdp+14, -0x1.294f5c28f5c29p+14, 0x1.8c6228f5c28f6p+13, 0x1.1165ccccccccdp+14,
        -0x1.9ae03d70a3d71p+13, -0x1.9684000000000p+13, 0x1.511c7ae147ae1p+13, 0x1.1b638f5c28f5cp+14, 0x1.e656666666666p+12, -0x1.7f1d333333333p+13,
        0x1.1dc5560418937p+13, 0x1.2472666666666p+14, -0x1.78695c28f5c29p+13, -0x1.071fbe76c8b44p+13, 0x1.e2bce56041893p+12, 0x1.2c8b851eb851fp+14,
        0x1.e550000000000p+12, -0x1.0ac72b020c49cp+13, 0x1.948bdf3b645a2p+12, 0x1.33ccb851eb852p+14, -0x1.1e847ae147ae1p+12, -0x1.64ce395810625p+12,
        0x1.51ef333333333p+12, 0x1.3a2ca3d70a3d7p+14, -0x1.ee03604189375p+12, -0x1.18b224dd2f1aap+12, 0x1.197d604189375p+12, 0x1.3fd1b851eb852p+14,
        -0x1.5ae0ed916872bp+12, -0x1.f3a245a1cac08p+11, 0x1.cb7e3d70a3d71p+11, 0x1.44beeb851eb85p+14, -0x1.639974bc6a7f0p+12, -0x1.948dfbe76c8b4p+11,
        0x1.6d4f9db22d0e5p+11, 0x1.48ed99999999ap+14, -0x1.ee2024dd2f1aap+12, -0x1.29549374bc6a8p+11, 0x1.1952e147ae148p+11, 0x1.4c62333333333p+14,
        -0x1.1b7d89374bc6ap+13, -0x1.b456f9db22d0ep+10, 0x1.99ad916872b02p+10, 0x1.4f22333333333p+14, -0x1.b67accccccccdp+14, 0x1.4c751eb851eb8p+9,
        0x1.0cca9fbe76c8bp+10, 0x1.512c000000000p+14, -0x1.58e3ae147ae14p+13, -0x1.fa2fec56d5cfbp+7, 0x1.8f151eb851eb8p+8, 0x1.52811eb851eb8p+14,
        0x1.10ea2e3000000p+40, -0x1.0368200000000p+24, -0x1.cacb0f27bb2ffp+8, 0x1.2fec56d5cfaadp-7, -0x1.2a8ddaf800000p+32, 0x1.c2a3900000000p+19,
        0x0.0p+0, 0x1.2fec56d5cfaadp-9, 0x1.dab49c0000000p+24, -0x1.068e99999999ap+14, 0x1.f7d87b56b8738p+1, 0x1.c7e28240b7803p-8,
        -0x1.b329c20000000p+25, 0x1.c095000000000p+15, 0x1.786a012599ed8p+1, 0x1.ede00f4132f29p-8, 0x1.21f1200000000p+22, -0x1.d9bdae147ae14p+12,
        0x1.a4ecaeea63b69p+2, 0x1.266cf16fef513p-6, -0x1.15b97c0000000p+22, 0x1.2dd4c28f5c28fp+14, 0x1.992f512663411p+2, 0x1.68e8a1bf82e25p-6,
        0x1.78b4400000000p+20, 0x1.2622b020c49bap+12, 0x1.0b42a9930be0ep+5, 0x1.fc1f1fd5de437p-5, -0x1.e793a00000000p+20, 0x1.1d181eb851eb8p+15,
        0x1.30ca843808851p+6, 0x1.6428fc788c02ep-3, -0x1.8508a00000000p+20, 0x1.f09bc7ae147aep+15, 0x1.dbef9096bb98cp+7, 0x1.4ffa4250dd682p-1,
        -0x1.14f8940000000p+22, 0x1.0e78333333333p+17, 0x1.435089a027525p+9, 0x1.2d1a86940357ap+1, -0x1.5c31380000000p+22, 0x1.b915733333333p+17,
        0x1.9ad6a7ef9db23p+10, 0x1.fbad2999567dcp+2, -0x1.03e3740000000p+23, 0x1.5857f33333333p+18, 0x1.c9e96872b020cp+11, 0x1.799f559b3d07dp+4,
        -0x1.457fbc0000000p+23, 0x1.cf17c66666666p+18, 0x1.c7ce6a7ef9db2p+12, 0x1.f3a3bcd35a858p+5, -0x1.78bdb40000000p+23, 0x1.127bd66666666p+19,
        0x1.922828f5c28f6p+13, 0x1.258bac710cb29p+7, -0x1.3ec85c0000000p+23, 0x1.0cfd39999999ap+19, 0x1.3b45333333333p+14, 0x1.33bee631f8a09p+8,
        -0x1.2991740000000p+23, 0x1.f97a2cccccccdp+18, 0x1.bc97666666666p+14, 0x1.217978d4fdf3bp+9, -0x1.0bbf580000000p+23, 0x1.a9e5600000000p+18,
        0x1.1f83147ae147bp+15, 0x1.f0e913404ea4bp+9, -0x1.2a4ee80000000p+22, 0x1.0e5a933333333p+18, 0x1.56b21eb851eb8p+15, 0x1.8986666666666p+10,
        -0x1.1792880000000p+22, 0x1.8efa59999999ap+17, 0x1.7e795c28f5c29p+15, 0x1.21e126e978d50p+11, -0x1.72cb600000000p+21, 0x1.8748666666666p+16,
        0x1.955575c28f5c3p+15, 0x1.930ab851eb852p+11, -0x1.31df100000000p+20, 0x1.267e978d4fdf4p+13, 0x1.9893b33333333p+15, 0x1.0a46bc6a7ef9ep+12,
        -0x1.7150400000000p+20, -0x1.1a20a3d70a3d7p+12, 0x1.8de751eb851ecp+15, 0x1.50ccc8b439581p+12, -0x1.453d59999999ap+18, -0x1.c84570a3d70a4p+15,
        0x1.77f351eb851ecp+15, 0x1.9b743126e978dp+12, -0x1.bce9c00000000p+18, -0x1.9aee8a3d70a3dp+15, 0x1.5ab45c28f5c29p+15, 0x1.e75451eb851ecp+12,
        -0x1.918ae66666666p+17, -0x1.d82299999999ap+15, 0x1.3a8499999999ap+15, 0x1.199a8b4395810p+13, -0x1.fd3ce147ae148p+15, -0x1.cf64eb851eb85p+15,
        0x1.188f051eb851fp+15, 0x1.3ea6000000000p+13, -0x1.7612947ae147bp+15, -0x1.923f1eb851eb8p+15, 0x1.ef52eb851eb85p+14, 0x1.62375c28f5c29p+13,
        -0x1.9499ae147ae14p+13, -0x1.60d4c7ae147aep+15, 0x1.b1ecb851eb852p+14, 0x1.8400a3d70a3d7p+13, -0x1.42da9eb851eb8p+15, -0x1.1d3a851eb851fp+15,
        0x1.79cbae147ae14p+14, 0x1.a3c35c28f5c29p+13, 0x1.541d23d70a3d7p+15, -0x1.0fe4051eb851fp+15, 0x1.4672eb851eb85p+14, 0x1.c165333333333p+13,
        -0x1.3876333333333p+15, -0x1.713a666666666p+14, 0x1.19a247ae147aep+14, 0x1.dcb3ae147ae14p+13, 0x1.61ec147ae147bp+13, -0x1.67c847ae147aep+14,
        0x1.e3888f5c28f5cp+13, 0x1.f5f3eb851eb85p+13, 0x1.3c66a3d70a3d7p+14, -0x1.28eb99999999ap+14, 0x1.9c7a51eb851ecp+13, 0x1.0675a3d70a3d7p+14,
        -0x1.639f47ae147aep+14, -0x1.87ab99999999ap+13, 0x1.6143851eb851fp+13, 0x1.10e428f5c28f6p+14, 0x1.023147ae147aep+11, -0x1.84cc28f5c28f6p+13,
        0x1.2c9c70a3d70a4p+13, 0x1.1a69eb851eb85p+14, 0x1.990b5c28f5c29p+13, -0x1.4f94ccccccccdp+13, 0x1.faf53b645a1cbp+12, 0x1.22efd70a3d70ap+14,
        -0x1.e18b70a3d70a4p+13, -0x1.8d7f2b020c49cp+12, 0x1.ade55c28f5c29p+12, 0x1.2a8a851eb851fp+14, -0x1.96dcd4fdf3b64p+12, -0x1.8b3210624dd2fp+12,
        0x1.6967cac083127p+12, 0x1.31653d70a3d71p+14, 0x1.0b2f74bc6a7f0p+11, -0x1.709eb020c49bap+12, 0x1.2977a1cac0831p+12, 0x1.376799999999ap+14,
        -0x1.54511eb851eb8p+13, -0x1.b920000000000p+11, 0x1.e69dba5e353f8p+11, 0x1.3c943d70a3d71p+14, -0x1.d286b020c49bap+12, -0x1.a586a7ef9db23p+11,
        0x1.84d6872b020c5p+11, 0x1.4109eb851eb85p+14, -0x1.193c72b020c4ap+12, -0x1.72bb22d0e5604p+11, 0x1.292ea7ef9db23p+11, 0x1.44b61eb851eb8p+14,
        -0x1.1aac000000000p+14, -0x1.d5770a3d70a3dp+9, 0x1.b382d0e560419p+10, 0x1.479a51eb851ecp+14, -0x1.f520666666666p+13, -0x1.9fc95182a9931p+9,
        0x1.1143a5e353f7dp+10, 0x1.49c97ae147ae1p+14, -0x1.78a828f5c28f6p+13, -0x1.a35844d013a93p+7, 0x1.d599a02752546p+8, 0x1.4b195c28f5c29p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.f9e82e147ae14p+15, 0x1.5129db22d0e56p+8, 0x0.0p+0, 0x0.0p+0,
        0x1.4f50b851eb852p+13, 0x1.b56985f06f694p+8, 0x1.28d57a1a78515p-1, 0x1.2fec56d5cfaadp-11, -0x1.c291666666666p+16, 0x1.633d70a3d70a4p+11,
        0x1.5318eb8950764p+1, 0x1.09eec9d554387p-8, -0x1.c9bb8cccccccdp+18, 0x1.65c15c28f5c29p+13, 0x1.04546b26bf877p+4, 0x1.0eae7eae05e24p-5,
        -0x1.314bf66666666p+19, 0x1.d9ab0a3d70a3dp+14, 0x1.48f780346dc5dp+6, 0x1.d6218f9cc0958p-3, -0x1.ae73e00000000p+21, 0x1.82fb1eb851eb8p+16,
        0x1.44893dd97f62bp+8, 0x1.3627f1b691212p+0, -0x1.b88d580000000p+21, 0x1.3e5d800000000p+17, 0x1.15a8e56041893p+10, 0x1.6889acbc8c0cfp+2,
        -0x1.6910140000000p+22, 0x1.127a8cccccccdp+18, 0x1.6252872b020c5p+11, 0x1.3b60b4e11dbcbp+4, -0x1.2cf94e0000000p+23, 0x1.9e34066666666p+18,
        0x1.84b395810624ep+12, 0x1.cef9bbadc0981p+5, -0x1.06e7b20000000p+23, 0x1.ba2aa66666666p+18, 0x1.6a1a666666666p+13, 0x1.23e9374bc6a7fp+7,
        -0x1.e18ca00000000p+22, 0x1.bd0e2cccccccdp+18, 0x1.1f2da3d70a3d7p+14, 0x1.3a79374bc6a7fp+8, -0x1.b4dcb00000000p+22, 0x1.9aafecccccccdp+18,
        0x1.970e28f5c28f6p+14, 0x1.2b13573eab368p+9, -0x1.84394c0000000p+22, 0x1.55898cccccccdp+18, 0x1.06cbeb851eb85p+15, 0x1.011d70a3d70a4p+10,
        -0x1.f6b6780000000p+21, 0x1.bfc719999999ap+17, 0x1.37f3d1eb851ecp+15, 0x1.95f45a1cac083p+10, -0x1.5f5a300000000p+21, 0x1.119b59999999ap+17,
        0x1.591e8a3d70a3dp+15, 0x1.2976b851eb852p+11, -0x1.d694700000000p+20, 0x1.0829e3d70a3d7p+16, 0x1.6a12f5c28f5c3p+15, 0x1.9a1b6c8b43958p+11,
        -0x1.1c44200000000p+20, 0x1.92e90a3d70a3dp+13, 0x1.6bb2851eb851fp+15, 0x1.0cc6b851eb852p+12, -0x1.675d866666666p+19, -0x1.2c6647ae147aep+14,
        0x1.60ea0f5c28f5cp+15, 0x1.51ce978d4fdf4p+12, -0x1.bc8279999999ap+18, -0x1.27b81eb851eb8p+15, 0x1.4d38d70a3d70ap+15, 0x1.9a1570a3d70a4p+12,
        -0x1.1727733333333p+18, -0x1.6a0adc28f5c29p+15, 0x1.33a0000000000p+15, 0x1.e3a228f5c28f6p+12, -0x1.e4f7f5c28f5c3p+14, -0x1.a2524cccccccdp+15,
        0x1.16b03851eb852p+15, 0x1.165add2f1a9fcp+13, -0x1.fb6fb33333333p+16, -0x1.4c446b851eb85p+15, 0x1.f374f5c28f5c3p+14, 0x1.39ea666666666p+13,
        -0x1.a3af1eb851eb8p+14, -0x1.4c531eb851eb8p+15, 0x1.bb27000000000p+14, 0x1.5c3fae147ae14p+13, -0x1.ab9f1eb851eb8p+13, -0x1.1eb7851eb851fp+15,
        0x1.853be147ae148p+14, 0x1.7cd4a3d70a3d7p+13, -0x1.6fa1eb851eb85p+14, -0x1.db82a3d70a3d7p+14, 0x1.53ec7ae147ae1p+14, 0x1.9b7a28f5c28f6p+13,
        -0x1.4ec5d2f1a9fbep+10, -0x1.a3781eb851eb8p+14, 0x1.26e2d70a3d70ap+14, 0x1.b8150a3d70a3dp+13, 0x1.46f88f5c28f5cp+13, -0x1.6416e147ae148p+14,
        0x1.fcc2000000000p+13, 0x1.d2828f5c28f5cp+13, 0x1.2443624dd2f1bp+13, -0x1.206847ae147aep+14, 0x1.b63f47ae147aep+13, 0x1.eac970a3d70a4p+13,
        -0x1.516f99999999ap+15, -0x1.751ce147ae148p+13, 0x1.79d83d70a3d71p+13, 0x1.0086ccccccccdp+14, 0x1.3abd5c28f5c29p+15, -0x1.f84e147ae147bp+13,
        0x1.40e4ccccccccdp+13, 0x1.0abb333333333p+14, -0x1.dca48f5c28f5cp+14, -0x1.c7ff8d4fdf3b6p+12, 0x1.111e5c28f5c29p+13, 0x1.13cc8f5c28f5cp+14,
        0x1.1706645a1cac1p+13, -0x1.2e00b645a1cacp+13, 0x1.ce7fef9db22d1p+12, 0x1.1c1551eb851ecp+14, -0x1.e491c6a7ef9dbp+12, -0x1.88484dd2f1aa0p+12,
        0x1.83373b645a1cbp+12, 0x1.2360eb851eb85p+14, -0x1.afd5db22d0e56p+12, -0x1.4ffb47ae147aep+12, 0x1.4277e76c8b439p+12, 0x1.29da7ae147ae1p+14,
        -0x1.d1d27ef9db22dp+11, -0x1.279f3f7ced917p+12, 0x1.0758624dd2f1bp+12, 0x1.2f7db851eb852p+14, -0x1.359a6e978d4fep+13, -0x1.97c78d4fdf3b6p+11,
        0x1.a62d2f1a9fbe7p+11, 0x1.344aae147ae14p+14, -0x1.26365a1cac083p+12, -0x1.8f5bdf3b645a2p+11, 0x1.4642d916872b0p+11, 0x1.384e8f5c28f5cp+14,
        -0x1.8054333333333p+14, -0x1.0f8fc1bda511ap+9, 0x1.e23be76c8b439p+10, 0x1.3b7dc28f5c28fp+14, -0x1.d636b851eb852p+13, -0x1.3d21eb851eb85p+10,
        0x1.27e570a3d70a4p+10, 0x1.3deb5c28f5c29p+14, -0x1.8e6b333333333p+13, -0x1.d78538ef34d6ap+7, 0x1.f706cf41f212dp+8, 0x1.3f51ae147ae14p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.dc91c6a7ef9dbp+12, 0x1.847b2fec56d5dp+7, 0x0.0p+0, 0x0.0p+0,
        -0x1.35d5ae147ae14p+16, 0x1.26eac083126e9p+11, 0x1.221187e7c06e2p+0, 0x1.2fec56d5cfaadp-9, -0x1.b6ae79999999ap+18, 0x1.a38651eb851ecp+13,
        0x1.1fbc01a36e2ebp+4, 0x1.a1e4f765fd8aep-5, -0x1.5ae2f33333333p+19, 0x1.1c7c800000000p+15, 0x1.fd3a92a305532p+6, 0x1.03b3347552927p-1,
        -0x1.2753800000000p+21, 0x1.931919999999ap+16, 0x1.06f1f8a0902dep+9, 0x1.6d955714b9cb7p+1, -0x1.d07ed80000000p+21, 0x1.6dd6333333333p+17,
        0x1.ae03333333333p+10, 0x1.925e353f7ced9p+3, -0x1.4489600000000p+22, 0x1.1140400000000p+18, 0x1.08d6ccccccccdp+12, 0x1.520bc169c23b8p+5,
        -0x1.6524800000000p+22, 0x1.4992e66666666p+18, 0x1.07a974bc6a7f0p+13, 0x1.ca6ee631f8a09p+6, -0x1.5027180000000p+22, 0x1.534e4cccccccdp+18,
        0x1.b913851eb851fp+13, 0x1.045db8bac710dp+8, -0x1.2aca9c0000000p+22, 0x1.38ea000000000p+18, 0x1.423f47ae147aep+14, 0x1.00561b089a027p+9,
        -0x1.d85f580000000p+21, 0x1.fb30000000000p+17, 0x1.a7491eb851eb8p+14, 0x1.c22b0f27bb2ffp+9, -0x1.8cc6d80000000p+21, 0x1.7f2ff33333333p+17,
        0x1.fe193d70a3d71p+14, 0x1.67f5916872b02p+10, -0x1.a3c1e00000000p+20, 0x1.9fd919999999ap+16, 0x1.1ddf570a3d70ap+15, 0x1.0aa33b645a1cbp+11,
        -0x1.703e900000000p+20, 0x1.0579a3d70a3d7p+16, 0x1.2efd4cccccccdp+15, 0x1.7224395810625p+11, -0x1.68c4766666666p+19, 0x1.c4f9d70a3d70ap+13,
        0x1.33c9a3d70a3d7p+15, 0x1.e840f5c28f5c3p+11, -0x1.702cc00000000p+19, -0x1.18bd1eb851eb8p+9, 0x1.2dd86b851eb85p+15, 0x1.34647ae147ae1p+12,
        -0x1.1dff451eb851fp+16, -0x1.1bf875c28f5c3p+15, 0x1.1f2d47ae147aep+15, 0x1.783d1eb851eb8p+12, -0x1.842fa00000000p+18, -0x1.629ba3d70a3d7p+14,
        0x1.0be419999999ap+15, 0x1.bd3c7ae147ae1p+12, 0x1.0ee5fae147ae1p+15, -0x1.5530b851eb852p+15, 0x1.eadb147ae147bp+14, 0x1.0161978d4fdf4p+13,
        -0x1.eea64cccccccdp+16, -0x1.dba9b851eb852p+14, 0x1.bb6e851eb851fp+14, 0x1.2349e56041893p+13, -0x1.653ad1eb851ecp+15, -0x1.f7fe28f5c28f6p+14,
        0x1.8d2470a3d70a4p+14, 0x1.4448b851eb852p+13, 0x1.f6f204189374cp+12, -0x1.df9a70a3d70a4p+14, 0x1.5f040a3d70a3dp+14, 0x1.63c428f5c28f6p+13,
        0x1.0fee9e1b089a0p+8, -0x1.89c4a3d70a3d7p+14, 0x1.349ba3d70a3d7p+14, 0x1.81715c28f5c29p+13, -0x1.0dee51eb851ecp+15, -0x1.2e703d70a3d71p+14,
        0x1.0ebfa3d70a3d7p+14, 0x1.9d50ccccccccdp+13, -0x1.25176c8b43958p+12, -0x1.247fd70a3d70ap+14, 0x1.d6e2ccccccccdp+13, 0x1.b75d70a3d70a4p+13,
        0x1.4ab570a3d70a4p+13, -0x1.01a4333333333p+14, 0x1.95a9333333333p+13, 0x1.cf51851eb851fp+13, -0x1.e711be76c8b44p+12, -0x1.7c47333333333p+13,
        0x1.5d307ae147ae1p+13, 0x1.e5310a3d70a3dp+13, -0x1.9e1d5c28f5c29p+13, -0x1.367e0624dd2f2p+13, 0x1.2b9a9db22d0e5p+13, 0x1.f93051eb851ecp+13,
        0x1.3ddee978d4fdfp+12, -0x1.325d7ae147ae1p+13, 0x1.fbb4d0e560419p+12, 0x1.05a41eb851eb8p+14, -0x1.f22178d4fdf3bp+11, -0x1.bd0778d4fdf3bp+12,
        0x1.abccb020c49bap+12, 0x1.0daf5c28f5c29p+14, -0x1.206aae147ae14p+14, -0x1.2bddd2f1a9fbep+12, 0x1.671de76c8b439p+12, 0x1.14d9ccccccccdp+14,
        0x1.4183a9fbe76c9p+12, -0x1.89fe147ae147bp+12, 0x1.24ce4189374bcp+12, 0x1.1b2999999999ap+14, -0x1.eb6f0a3d70a3dp+13, -0x1.707fae147ae14p+11,
        0x1.d701916872b02p+11, 0x1.207851eb851ecp+14, -0x1.427f851eb851fp+13, -0x1.8cca76c8b4396p+11, 0x1.6e0de353f7ceep+11, 0x1.24fb99999999ap+14,
        -0x1.579ce147ae148p+13, -0x1.298cbc6a7ef9ep+11, 0x1.08abb645a1cacp+11, 0x1.288d0a3d70a3dp+14, -0x1.0c8b19999999ap+15, 0x1.54d7212d77319p+9,
        0x1.5a3449ba5e354p+10, 0x1.2b2d3d70a3d71p+14, -0x1.dec747ae147aep+13, -0x1.db2b923a29c78p+7, 0x1.095aca57a786cp+9, 0x1.2ce48f5c28f5cp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.12dfbe76c8b44p+10, 0x1.fb337c99ae925p+4, 0x0.0p+0, 0x0.0p+0, -0x1.1e628f5c28f5cp+12, 0x1.0fc0c49ba5e35p+8,
        0x1.cb23dd54da4cfp-3, 0x1.2fec56d5cfaadp-11, -0x1.1820ae147ae14p+15, 0x1.0b71374bc6a7fp+11, 0x1.705a8155d5f57p+1, 0x1.42eb1d560d640p-7,
        -0x1.fda7a66666666p+17, 0x1.816aa3d70a3d7p+13, 0x1.b1fa0f9096bbap+4, 0x1.e4609cf8c9aaep-4, -0x1.4b44033333333p+19, 0x1.2848147ae147bp+15,
        0x1.5ec0d1b71758ep+7, 0x1.01795b35b0bbfp+0, -0x1.a03a600000000p+20, 0x1.62f1170a3d70ap+16, 0x1.62ccf41f212d7p+9, 0x1.5d97e132b55efp+2,
        -0x1.0a6f280000000p+21, 0x1.1705666666666p+17, 0x1.0425c28f5c28fp+11, 0x1.5bcb3e5753a3fp+4, -0x1.73b9b00000000p+21, 0x1.89fa8cccccccdp+17,
        0x1.20cc7ae147ae1p+12, 0x1.05eb463497b74p+6, -0x1.7cddd00000000p+21, 0x1.b9110cccccccdp+17, 0x1.09543f7ced917p+13, 0x1.441db22d0e560p+7,
        -0x1.6338c00000000p+21, 0x1.b184266666666p+17, 0x1.9f835c28f5c29p+13, 0x1.54d460aa64c30p+8, -0x1.3ec9f00000000p+21, 0x1.7e84d9999999ap+17,
        0x1.1fcd0a3d70a3dp+14, 0x1.3ad19652bd3c3p+9, -0x1.518aa00000000p+20, 0x1.0590b33333333p+17, 0x1.68d25c28f5c29p+14, 0x1.05f3a5e353f7dp+10,
        -0x1.e7d8a00000000p+20, 0x1.ee75e66666666p+16, 0x1.a52b99999999ap+14, 0x1.8fb6147ae147bp+10, -0x1.166e3cccccccdp+19, 0x1.65113851eb852p+15,
        0x1.ce340a3d70a3dp+14, 0x1.1e0b5c28f5c29p+11, -0x1.98a25cccccccdp+19, 0x1.32d470a3d70a4p+15, 0x1.e1467ae147ae1p+14, 0x1.818051eb851ecp+11,
        -0x1.66dac00000000p+17, -0x1.18331a9fbe76dp+11, 0x1.e45399999999ap+14, 0x1.f10ad916872b0p+11, -0x1.157919999999ap+19, 0x1.97f16872b020cp+12,
        0x1.d9d9d70a3d70ap+14, 0x1.342fd2f1a9fbep+12, 0x1.98d68a3d70a3dp+15, -0x1.d36651eb851ecp+14, 0x1.c29528f5c28f6p+14, 0x1.730a9fbe76c8bp+12,
        -0x1.2cc7ccccccccdp+17, -0x1.0c52ae147ae14p+14, 0x1.a3ddd70a3d70ap+14, 0x1.b2315810624ddp+12, -0x1.41b35eb851eb8p+16, -0x1.582647ae147aep+14,
        0x1.83d570a3d70a4p+14, 0x1.f1a9cac083127p+12, -0x1.254330a3d70a4p+16, -0x1.50a070a3d70a4p+14, 0x1.601b51eb851ecp+14, 0x1.1802c6a7ef9dbp+13,
        0x1.1886b851eb852p+15, -0x1.920328f5c28f6p+14, 0x1.3aad1eb851eb8p+14, 0x1.3620db22d0e56p+13, -0x1.943fba5e353f8p+12, -0x1.2437a3d70a3d7p+14,
        0x1.17e3ccccccccdp+14, 0x1.52abc28f5c28fp+13, -0x1.fa25f5c28f5c3p+15, -0x1.94eeccccccccdp+13, 0x1.f233333333333p+13, 0x1.6dd4a3d70a3d7p+13,
        0x1.433c1eb851eb8p+14, -0x1.1646f5c28f5c3p+14, 0x1.b3d5d70a3d70ap+13, 0x1.8781d70a3d70ap+13, 0x1.680bf7ced9168p+10, -0x1.95931eb851eb8p+13,
        0x1.79c3851eb851fp+13, 0x1.9f0e000000000p+13, -0x1.9fbb666666666p+14, -0x1.183e22d0e5604p+13, 0x1.4858147ae147bp+13, 0x1.b4c83d70a3d71p+13,
        0x1.bc6c147ae147bp+12, -0x1.4c3051eb851ecp+13, 0x1.1937c083126e9p+13, 0x1.c8c2f5c28f5c3p+13, -0x1.5d63be76c8b44p+12, -0x1.d56a353f7ced9p+12,
        0x1.dd36ccccccccdp+12, 0x1.daa2147ae147bp+13, -0x1.6243ae147ae14p+14, -0x1.39bd333333333p+12, 0x1.93647ae147ae1p+12, 0x1.eaad70a3d70a4p+13,
        0x1.c66522d0e5604p+12, -0x1.bfa57ced91687p+12, 0x1.4a4fb22d0e560p+12, 0x1.f8e5eb851eb85p+13, -0x1.dae9eb851eb85p+13, -0x1.ac69916872b02p+11,
        0x1.0af20c49ba5e3p+12, 0x1.02717ae147ae1p+14, -0x1.21dd99999999ap+14, -0x1.5e0d604189375p+11, 0x1.a43374bc6a7f0p+11, 0x1.0792f5c28f5c3p+14,
        -0x1.8574624dd2f1bp+12, -0x1.b4208b4395810p+11, 0x1.2ea7d70a3d70ap+11, 0x1.0bb351eb851ecp+14, -0x1.4dbb0f5c28f5cp+15, 0x1.3b5353f7ced91p+10,
        0x1.9193020c49ba6p+10, 0x1.0eadeb851eb85p+14, -0x1.1b36333333333p+14, -0x1.0f94b5dcc63f1p+8, 0x1.38f535a858794p+9, 0x1.10b2d70a3d70ap+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.b97fcac083127p+12, 0x1.31723a29c779ap+8, 0x0.0p+0, 0x0.0p+0, -0x1.b79ef5c28f5c3p+14, 0x1.d542b020c49bap+10,
        0x1.c6df04ddb5526p+1, 0x1.09eecbfb15b57p-6, -0x1.eb25b33333333p+16, 0x1.07fb51eb851ecp+13, 0x1.f726223e18698p+4, 0x1.8b5667eba1a43p-3,
        -0x1.393b6cccccccdp+18, 0x1.7e7d28f5c28f6p+14, 0x1.552c154c985f0p+7, 0x1.5f694467381d8p+0, -0x1.b70b566666666p+19, 0x1.c4b6ae147ae14p+15,
        0x1.3b371de69ad43p+9, 0x1.aa2170931012ap+2, -0x1.ad21f00000000p+19, 0x1.37e07851eb852p+16, 0x1.afe5e353f7ceep+10, 0x1.884b9cb6848bfp+4,
        -0x1.4763f00000000p+20, 0x1.be73ccccccccdp+16, 0x1.c170ac083126fp+11, 0x1.11b6eac860568p+6, -0x1.6ee6100000000p+20, 0x1.fa2c000000000p+16,
        0x1.8ed5f3b645a1dp+12, 0x1.40ebb98c7e282p+7, -0x1.11b8a00000000p+20, 0x1.c9a3ccccccccdp+16, 0x1.303470a3d70a4p+13, 0x1.44aa161e4f766p+8,
        -0x1.226c900000000p+20, 0x1.b416ccccccccdp+16, 0x1.9db451eb851ecp+13, 0x1.220d460aa64c3p+9, -0x1.63c0400000000p+19, 0x1.3a647d70a3d71p+16,
        0x1.0263666666666p+14, 0x1.d8171a9fbe76dp+9, -0x1.7aad633333333p+19, 0x1.0734d47ae147bp+16, 0x1.2cd4851eb851fp+14, 0x1.62d25e353f7cfp+10,
        -0x1.54c1533333333p+18, 0x1.0aa80f5c28f5cp+15, 0x1.4b50c28f5c28fp+14, 0x1.f5876c8b43958p+10, -0x1.6a75733333333p+18, 0x1.826ff5c28f5c3p+14,
        0x1.5caa333333333p+14, 0x1.4fdb9db22d0e5p+11, -0x1.7ccb400000000p+17, 0x1.acc2e147ae148p+12, 0x1.62fab851eb852p+14, 0x1.af65b22d0e560p+11,
        -0x1.8f2459999999ap+17, 0x1.2d4c395810625p+10, 0x1.5eb5c28f5c28fp+14, 0x1.0b407ef9db22dp+12, -0x1.60261eb851eb8p+14, -0x1.8434000000000p+13,
        0x1.518747ae147aep+14, 0x1.4178bc6a7ef9ep+12, -0x1.c626666666666p+16, -0x1.df7a978d4fdf4p+12, 0x1.3f5b333333333p+14, 0x1.78b6a3d70a3d7p+12,
        -0x1.1c5999999999ap+14, -0x1.d786e147ae148p+13, 0x1.2986c28f5c28fp+14, 0x1.b092ed916872bp+12, -0x1.24d0e66666666p+15, -0x1.90c2147ae147bp+13,
        0x1.10ddccccccccdp+14, 0x1.e78574bc6a7f0p+12, -0x1.80fe3d70a3d71p+14, -0x1.987f5c28f5c29p+13, 0x1.ef591eb851eb8p+13, 0x1.0e8d6872b020cp+13,
        0x1.1942b851eb852p+14, -0x1.c620b851eb852p+13, 0x1.bbd347ae147aep+13, 0x1.28445e353f7cfp+13, -0x1.c14c99999999ap+15, -0x1.c1724189374bcp+12,
        0x1.8ccb851eb851fp+13, 0x1.409b5c28f5c29p+13, 0x1.4efa851eb851fp+14, -0x1.9e163d70a3d71p+13, 0x1.5cb2f5c28f5c3p+13, 0x1.57c2e147ae148p+13,
        -0x1.cb0fa3d70a3d7p+14, -0x1.a90a76c8b4396p+12, 0x1.2f42810624dd3p+13, 0x1.6cea28f5c28f6p+13, 0x1.a585b645a1cacp+12, -0x1.24502d0e56042p+13,
        0x1.04e6353f7ced9p+13, 0x1.8080000000000p+13, -0x1.ff0251eb851ecp+13, -0x1.6058189374bc7p+12, 0x1.bb73916872b02p+12, 0x1.920251eb851ecp+13,
        -0x1.245a28f5c28f6p+13, -0x1.66b8666666666p+12, 0x1.736a666666666p+12, 0x1.a1bd99999999ap+13, -0x1.af291eb851eb8p+13, -0x1.171ac49ba5e35p+12,
        0x1.2e1ab020c49bap+12, 0x1.af6770a3d70a4p+13, -0x1.c208f5c28f5c3p+13, -0x1.d53ee978d4fdfp+11, 0x1.d8469fbe76c8bp+11, 0x1.baf3333333333p+13,
        -0x1.ef1f1eb851eb8p+13, -0x1.65ab7ced91687p+11, 0x1.59d83126e978dp+11, 0x1.c437ae147ae14p+13, -0x1.671c19999999ap+15, 0x1.e8dbb98c7e282p+9,
        0x1.c65c083126e98p+10, 0x1.cb1c28f5c28f6p+13, -0x1.318228f5c28f6p+14, -0x1.64984b5dcc63fp+8, 0x1.581cf765fd8aep+9, 0x1.cf9d47ae147aep+13,
    },
    {
        0x1.12602f4630000p+43, -0x1.c5cdfc0000000p+24, 0x1.dcae0a3d70a3dp+14, 0x1.578597f62b6aep+9, -0x1.09e4ebebc0000p+40, 0x1.d7c9e18000000p+27,
        0x1.27fc333333333p+15, 0x1.57cdf3b645a1dp+9, 0x1.c14ae6de00000p+35, -0x1.e69da20000000p+24, 0x1.74a1bd70a3d71p+15, 0x1.5ae346dc5d639p+9,
        -0x1.2a97d1c000000p+33, 0x1.6b35b80000000p+23, 0x1.690a051eb851fp+15, 0x1.620c25aee6320p+9, 0x1.e10386c000000p+30, -0x1.4dbca80000000p+21,
        0x1.801f947ae147bp+15, 0x1.71e7e28240b78p+9, -0x1.0f1d9d8000000p+27, 0x1.64a3800000000p+20, 0x1.877c9eb851eb8p+15, 0x1.8b6ad42c3c9efp+9,
        -0x1.a749a40000000p+23, 0x1.b5d4133333333p+19, 0x1.a317e66666666p+15, 0x1.b43e24dd2f1aap+9, 0x1.2d41920000000p+23, 0x1.5b598cccccccdp+19,
        0x1.c0350a3d70a3dp+15, 0x1.f1099652bd3c3p+9, 0x1.1e7df40000000p+24, 0x1.356339999999ap+19, 0x1.e28d28f5c28f6p+15, 0x1.23df2b020c49cp+10,
        -0x1.f8c8ce0000000p+24, 0x1.b144f66666666p+19, 0x1.06df000000000p+16, 0x1.601851eb851ecp+10, -0x1.251aa80000000p+23, 0x1.262bb33333333p+19,
        0x1.1ecb851eb851fp+16, 0x1.b2af2b020c49cp+10, -0x1.4d10380000000p+24, 0x1.2ee5066666666p+19, 0x1.35fc733333333p+16, 0x1.0fef439581062p+11,
        -0x1.aa1fbc0000000p+23, 0x1.9712c00000000p+18, 0x1.4b2c0f5c28f5cp+16, 0x1.5693439581062p+11, -0x1.1d422c0000000p+24, 0x1.5ac4533333333p+18,
        0x1.5ace2147ae148p+16, 0x1.aebc083126e98p+11, -0x1.105a140000000p+23, 0x1.8437400000000p+16, 0x1.617c28f5c28f6p+16, 0x1.0cae8b4395810p+12,
        -0x1.72ec780000000p+22, -0x1.1e8a9fbe76c8bp+13, 0x1.5d8e970a3d70ap+16, 0x1.4a3789374bc6ap+12, -0x1.1395220000000p+23, -0x1.a957eb851eb85p+13,
        0x1.51aa7d70a3d71p+16, 0x1.8ee91a9fbe76dp+12, -0x1.25d9366666666p+19, -0x1.a719f33333333p+17, 0x1.3b2dee147ae14p+16, 0x1.d940a7ef9db23p+12,
        -0x1.1404f80000000p+21, -0x1.351d666666666p+17, 0x1.1e9968f5c28f6p+16, 0x1.12cbccccccccdp+13, -0x1.39f6400000000p+20, -0x1.4e504cccccccdp+17,
        0x1.0067c51eb851fp+16, 0x1.397199999999ap+13, -0x1.714a000000000p+18, -0x1.4ee4f33333333p+17, 0x1.c08c428f5c28fp+15, 0x1.5f69d70a3d70ap+13,
        0x1.ed3319999999ap+15, -0x1.29d7000000000p+17, 0x1.821fae147ae14p+15, 0x1.83c2b851eb852p+13, -0x1.21a1066666666p+18, -0x1.b6a1b33333333p+16,
        0x1.4a005c28f5c29p+15, 0x1.a5fd851eb851fp+13, 0x1.eaa4e147ae148p+14, -0x1.8f72e66666666p+16, 0x1.174b70a3d70a4p+15, 0x1.c5fb47ae147aep+13,
        0x1.0c092147ae148p+16, -0x1.3f3535c28f5c3p+16, 0x1.d483ae147ae14p+14, 0x1.e34eb851eb852p+13, 0x1.4fe3dc28f5c29p+16, -0x1.f706851eb851fp+15,
        0x1.8855ccccccccdp+14, 0x1.fe0028f5c28f6p+13, -0x1.a9d0bd70a3d71p+15, -0x1.5e306147ae148p+15, 0x1.493999999999ap+14, 0x1.0b1bae147ae14p+14,
        0x1.30ae8a3d70a3dp+15, -0x1.393d051eb851fp+15, 0x1.12faae147ae14p+14, 0x1.1619d70a3d70ap+14, 0x1.e1801eb851eb8p+14, -0x1.e004ae147ae14p+14,
        0x1.c98a000000000p+13, 0x1.1fef28f5c28f6p+14, 0x1.b20b51eb851ecp+14, -0x1.72a8b851eb852p+14, 0x1.7dfa51eb851ecp+13, 0x1.28bba3d70a3d7p+14,
        -0x1.779a51eb851ecp+14, -0x1.f1aa3d70a3d71p+13, 0x1.4085d70a3d70ap+13, 0x1.309e28f5c28f6p+14, 0x1.96ed5c28f5c29p+14, -0x1.edf8666666666p+13,
        0x1.0b6ba5e353f7dp+13, 0x1.37b5d70a3d70ap+14, -0x1.a7b2e147ae148p+12, -0x1.3f0c000000000p+13, 0x1.be4ddb22d0e56p+12, 0x1.3df9f5c28f5c3p+14,
        0x1.4f3c147ae147bp+13, -0x1.24ba70a3d70a4p+13, 0x1.74cc147ae147bp+12, 0x1.43940a3d70a3dp+14, -0x1.d90276c8b4396p+12, -0x1.7cb8b43958106p+12,
        0x1.379d0624dd2f2p+12, 0x1.4886f5c28f5c3p+14, 0x1.e4306a7ef9db2p+12, -0x1.7caa189374bc7p+12, 0x1.035d6872b020cp+12, 0x1.4cef333333333p+14,
        -0x1.3fb8f5c28f5c3p+12, -0x1.d4b8e56041893p+11, 0x1.afd45a1cac083p+11, 0x1.50ca28f5c28f6p+14, 0x1.00ef9db22d0e5p+11, -0x1.cc5410624dd2fp+11,
        0x1.662224dd2f1aap+11, 0x1.54345c28f5c29p+14, -0x1.03ce147ae147bp+13, -0x1.01c6c8b439581p+11, 0x1.274116872b021p+11, 0x1.572b147ae147bp+14,
        0x1.189de353f7ceep+11, -0x1.539d0e5604189p+11, 0x1.dad3c6a7ef9dbp+10, 0x1.59bfe147ae148p+14, -0x1.0cf2dd2f1a9fcp+13, -0x1.0f479db22d0e5p+10,
        0x1.782cfdf3b645ap+10, 0x1.5be2e147ae148p+14, 0x1.809d77318fc50p+9, -0x1.ce4ba5e353f7dp+10, 0x1.1bb48b4395810p+10, 0x1.5dad333333333p+14,
        -0x1.380d26e978d50p+12, -0x1.72baee631f8a1p+9, 0x1.9bdc985f06f69p+9, 0x1.5f09000000000p+14, -0x1.59bf3d70a3d71p+14, 0x1.1aa53f7ced917p+10,
        0x1.15405bc01a36ep+9, 0x1.601299999999ap+14, -0x1.24d7e76c8b439p+11, -0x1.43f538ef34d6ap+8, 0x1.18209d495182bp+7, 0x1.60c40a3d70a3dp+14,
        -0x1.8ce0fa8084000p+45, 0x1.3f40d86000000p+29, 0x1.270a2147ae148p+16, 0x1.3b2eab367a0f9p+8, 0x1.08404aa580000p+40, -0x1.04b3f74000000p+28,
        0x1.8688051eb851fp+15, 0x1.3c6765fd8adacp+8, 0x1.24e7bbf000000p+31, -0x1.0652ecccccccdp+19, 0x1.066e23d70a3d7p+15, 0x1.40730be0ded29p+8,
        0x1.9683fe4000000p+30, -0x1.7b77600000000p+18, 0x1.09dbb851eb852p+15, 0x1.4b7ad42c3c9efp+8, -0x1.c626224000000p+28, 0x1.c926200000000p+20,
        0x1.163df0a3d70a4p+15, 0x1.6177e28240b78p+8, 0x1.dd3bae0000000p+27, 0x1.2e9ce66666666p+18, 0x1.28aa7ae147ae1p+15, 0x1.886f34d6a161ep+8,
        0x1.d792acccccccdp+19, 0x1.d47d266666666p+19, 0x1.3eb0d70a3d70ap+15, 0x1.c5baa64c2f838p+8, 0x1.6c5b0a0000000p+24, 0x1.8d2ec00000000p+19,
        0x1.5f9e75c28f5c3p+15, 0x1.11d1f8a0902dep+9, -0x1.226eaa0000000p+25, 0x1.011c600000000p+20, 0x1.89650f5c28f5cp+15, 0x1.571fd8adab9f5p+9,
        0x1.6439b00000000p+20, 0x1.662f900000000p+19, 0x1.ba76851eb851fp+15, 0x1.bbac985f06f69p+9, -0x1.8af9c00000000p+24, 0x1.b040633333333p+19,
        0x1.f0c0ccccccccdp+15, 0x1.2404bc6a7ef9ep+10, -0x1.86f80c0000000p+24, 0x1.704b633333333p+19, 0x1.15f64cccccccdp+16, 0x1.84b851eb851ecp+10,
        -0x1.a55d9c0000000p+23, 0x1.e963333333333p+18, 0x1.3039f0a3d70a4p+16, 0x1.029ea7ef9db23p+11, -0x1.097c9c0000000p+24, 0x1.a37599999999ap+18,
        0x1.454d75c28f5c3p+16, 0x1.5481cac083127p+11, -0x1.ac26400000000p+23, 0x1.e246f33333333p+17, 0x1.52d0d9999999ap+16, 0x1.b99c6a7ef9db2p+11,
        -0x1.5adf040000000p+22, 0x1.1ac947ae147aep+14, 0x1.5458f5c28f5c3p+16, 0x1.1877d70a3d70ap+12, -0x1.c2d29c0000000p+22, -0x1.493d4bc6a7efap+12,
        0x1.4bd1428f5c28fp+16, 0x1.5ba4147ae147bp+12, -0x1.375a280000000p+21, -0x1.16fd19999999ap+17, 0x1.3a11e8f5c28f6p+16, 0x1.a50e353f7ced9p+12,
        -0x1.11f2900000000p+21, -0x1.23f319999999ap+17, 0x1.20e3fae147ae1p+16, 0x1.f1c978d4fdf3bp+12, -0x1.dba3b9999999ap+19, -0x1.4d6ee66666666p+17,
        0x1.03f97851eb852p+16, 0x1.1ff46e978d4fep+13, -0x1.7f30d9999999ap+19, -0x1.2cff59999999ap+17, 0x1.caa7051eb851fp+15, 0x1.4690ccccccccdp+13,
        0x1.795019999999ap+15, -0x1.2ad099999999ap+17, 0x1.8d9ea8f5c28f6p+15, 0x1.6beab851eb852p+13, -0x1.f9a1d9999999ap+17, -0x1.c000333333333p+16,
        0x1.551cbd70a3d71p+15, 0x1.8f3b1eb851eb8p+13, 0x1.4aebee147ae14p+16, -0x1.98de4cccccccdp+16, 0x1.2207ae147ae14p+15, 0x1.b05b0a3d70a3dp+13,
        -0x1.f4ac5c28f5c29p+14, -0x1.338d000000000p+16, 0x1.e9df147ae147bp+14, 0x1.cee2a3d70a3d7p+13, 0x1.2f7fd70a3d70ap+15, -0x1.ff85a3d70a3d7p+15,
        0x1.9c0a28f5c28f6p+14, 0x1.eae67ae147ae1p+13, 0x1.02af70a3d70a4p+15, -0x1.9033c28f5c28fp+15, 0x1.59498f5c28f5cp+14, 0x1.022c666666666p+14,
        0x1.9bf2147ae147bp+15, -0x1.40283d70a3d71p+15, 0x1.21317ae147ae1p+14, 0x1.0daeeb851eb85p+14, -0x1.47eaa3d70a3d7p+14, -0x1.c087d70a3d70ap+14,
        0x1.e5c5851eb851fp+13, 0x1.181070a3d70a4p+14, -0x1.dddb2b020c49cp+12, -0x1.75e2000000000p+14, 0x1.96ee51eb851ecp+13, 0x1.217399999999ap+14,
        0x1.61dcccccccccdp+15, -0x1.52d9000000000p+14, 0x1.522b0a3d70a3dp+13, 0x1.29d747ae147aep+14, 0x1.d8bda9fbe76c9p+12, -0x1.c1635c28f5c29p+13,
        0x1.1ac9ba5e353f8p+13, 0x1.314528f5c28f6p+14, -0x1.3d2eb851eb852p+14, -0x1.3581ac083126fp+13, 0x1.dd10d916872b0p+12, 0x1.37f347ae147aep+14,
        0x1.7fb0333333333p+14, -0x1.5931eb851eb85p+13, 0x1.8e1424dd2f1aap+12, 0x1.3df3ae147ae14p+14, -0x1.5a7c0a3d70a3dp+14, -0x1.4c0f5c28f5c29p+12,
        0x1.4d72d0e560419p+12, 0x1.4338b851eb852p+14, 0x1.b239d70a3d70ap+13, -0x1.c362f5c28f5c3p+12, 0x1.14d024dd2f1aap+12, 0x1.47f528f5c28f6p+14,
        0x1.a2c9c28f5c28fp+11, -0x1.1f4d2f1a9fbe7p+12, 0x1.ca1516872b021p+11, 0x1.4c0c851eb851fp+14, -0x1.00d31eb851eb8p+14, -0x1.0eb6560418937p+11,
        0x1.80dddb22d0e56p+11, 0x1.4fab99999999ap+14, 0x1.01a6189374bc7p+13, -0x1.007f70a3d70a4p+12, 0x1.38e3c6a7ef9dbp+11, 0x1.52e428f5c28f6p+14,
        -0x1.0d5da1cac0831p+12, -0x1.dc9d916872b02p+10, 0x1.f8d15810624ddp+10, 0x1.5592147ae147bp+14, -0x1.196e7ef9db22dp+12, -0x1.93c5f3b645a1dp+10,
        0x1.96db020c49ba6p+10, 0x1.57e3147ae147bp+14, -0x1.a117e76c8b439p+12, -0x1.1e4374bc6a7f0p+10, 0x1.3a0d70a3d70a4p+10, 0x1.59d1ccccccccdp+14,
        -0x1.14fedd2f1a9fcp+12, -0x1.194147ae147aep+10, 0x1.beb491d14e3bdp+9, 0x1.5b5a28f5c28f6p+14, -0x1.8f527ae147ae1p+13, 0x1.9720902de00d2p+6,
        0x1.1b9b7e90ff972p+9, 0x1.5c7247ae147aep+14, -0x1.996b0624dd2f2p+12, -0x1.0fce560418937p+6, 0x1.b80c8b4395810p+7, 0x1.5d2451eb851ecp+14,
        0x1.474565b840000p+39, -0x1.57ce8c0000000p+22, 0x1.7ae970a3d70a4p+13, 0x1.5f7a7daa4fca4p+6, 0x1.46e96c3000000p+33, 0x1.a26a480000000p+21,
        0x1.886bd70a3d70ap+13, 0x1.60527e5215769p+6, -0x1.00eaab0400000p+33, 0x1.8136100000000p+22, 0x1.b13e8f5c28f5cp+13, 0x1.66a8f08461f9fp+6,
        0x1.c666996000000p+30, -0x1.7c2149999999ap+19, 0x1.dbbe28f5c28f6p+13, 0x1.7a51b1d92b7fep+6, -0x1.3cbeb4e000000p+29, 0x1.f92a000000000p+20,
        0x1.02b25c28f5c29p+14, 0x1.a1de83e425aeep+6, 0x1.06c61e0000000p+28, 0x1.f06d99999999ap+16, 0x1.2442c28f5c28fp+14, 0x1.ed919ce075f70p+6,
        -0x1.1b967a0000000p+24, 0x1.dea349999999ap+19, 0x1.4a458f5c28f5cp+14, 0x1.34380346dc5d6p+7, 0x1.57f7b40000000p+23, 0x1.a1c359999999ap+19,
        0x1.892870a3d70a4p+14, 0x1.99c5d63886595p+7, -0x1.48e4540000000p+24, 0x1.f9d1600000000p+19, 0x1.db88000000000p+14, 0x1.1dba64c2f837bp+8,
        -0x1.978f8c0000000p+24, 0x1.ff27600000000p+19, 0x1.233e428f5c28fp+15, 0x1.9cefb15b573ebp+8, -0x1.3b0ab40000000p+24, 0x1.d3f4d00000000p+19,
        0x1.61fe19999999ap+15, 0x1.2f9a5119ce076p+9, -0x1.a6d33e0000000p+24, 0x1.cf5049999999ap+19, 0x1.a7ae0a3d70a3dp+15, 0x1.be8d25460aa65p+9,
        -0x1.5b42e80000000p+24, 0x1.76c3dcccccccdp+19, 0x1.eeb98f5c28f5cp+15, 0x1.44f23d70a3d71p+10, -0x1.13bea00000000p+24, 0x1.15500cccccccdp+19,
        0x1.166875c28f5c3p+16, 0x1.ce7810624dd2fp+10, -0x1.8ee6980000000p+23, 0x1.60a8e00000000p+18, 0x1.2d6ab0a3d70a4p+16, 0x1.3fa820c49ba5ep+11,
        -0x1.5267a40000000p+23, 0x1.9956000000000p+17, 0x1.39fb400000000p+16, 0x1.abcec8b439581p+11, -0x1.f92e300000000p+21, -0x1.37af3b645a1cbp+10,
        0x1.3a4230a3d70a4p+16, 0x1.15089ba5e353fp+12, -0x1.5d2fe00000000p+22, -0x1.aded47ae147aep+13, 0x1.3080a147ae148p+16, 0x1.5b1bc28f5c28fp+12,
        -0x1.c2d9100000000p+20, -0x1.05d5333333333p+17, 0x1.1df98a3d70a3dp+16, 0x1.a6a6dd2f1a9fcp+12, -0x1.686c29999999ap+19, -0x1.2b75d9999999ap+17,
        0x1.04a6bd70a3d71p+16, 0x1.f46370a3d70a4p+12, -0x1.2a00400000000p+20, -0x1.ea55333333333p+16, 0x1.d37db33333333p+15, 0x1.212d872b020c5p+13,
        -0x1.b6d9d9999999ap+18, -0x1.07b3b33333333p+17, 0x1.9b57333333333p+15, 0x1.47947ae147ae1p+13, 0x1.b5bb666666666p+17, -0x1.01ec99999999ap+17,
        0x1.62e1a8f5c28f6p+15, 0x1.6c508f5c28f5cp+13, -0x1.35da8cccccccdp+17, -0x1.6b4fc00000000p+16, 0x1.3074570a3d70ap+15, 0x1.8ec7c28f5c28fp+13,
        -0x1.3fbd4f5c28f5cp+16, -0x1.36510a3d70a3dp+16, 0x1.03e9666666666p+15, 0x1.af14000000000p+13, 0x1.18c28cccccccdp+17, -0x1.1a14d1eb851ecp+16,
        0x1.b70df5c28f5c3p+14, 0x1.cce28f5c28f5cp+13, -0x1.4a29b5c28f5c3p+16, -0x1.718a99999999ap+15, 0x1.72c847ae147aep+14, 0x1.e8090a3d70a3dp+13,
        0x1.13fae147ae148p+16, -0x1.61989eb851eb8p+15, 0x1.37de666666666p+14, 0x1.00723d70a3d71p+14, -0x1.800d5c28f5c29p+13, -0x1.ea4570a3d70a4p+14,
        0x1.059d666666666p+14, 0x1.0ba0e147ae148p+14, 0x1.44bf4cccccccdp+16, -0x1.cecaeb851eb85p+14, 0x1.b6d0666666666p+13, 0x1.15bd333333333p+14,
        -0x1.754fab851eb85p+16, -0x1.a607c28f5c28fp+13, 0x1.7348f5c28f5c3p+13, 0x1.1ecb8f5c28f5cp+14, 0x1.1c5efd70a3d71p+16, -0x1.504499999999ap+14,
        0x1.35f049ba5e354p+13, 0x1.27125c28f5c29p+14, -0x1.197d28f5c28f6p+14, -0x1.4761851eb851fp+13, 0x1.02e2f1a9fbe77p+13, 0x1.2e4ae147ae148p+14,
        0x1.bc775c28f5c29p+13, -0x1.51dd47ae147aep+13, 0x1.b428872b020c5p+12, 0x1.34d447ae147aep+14, -0x1.33fbd70a3d70ap+14, -0x1.8583c6a7ef9dbp+12,
        0x1.6eb4147ae147bp+12, 0x1.3aa1d70a3d70ap+14, 0x1.8f4f333333333p+14, -0x1.096d666666666p+13, 0x1.30bec8b439581p+12, 0x1.3fd5ae147ae14p+14,
        -0x1.5b06d70a3d70ap+14, -0x1.5614083126e98p+11, 0x1.ffcdd2f1a9fbep+11, 0x1.4458d70a3d70ap+14, 0x1.7c6bae147ae14p+12, -0x1.36324189374bcp+12,
        0x1.a920e56041893p+11, 0x1.48703d70a3d71p+14, -0x1.1452c8b439581p+12, -0x1.6a815810624ddp+11, 0x1.5af69fbe76c8bp+11, 0x1.4bedf5c28f5c3p+14,
        -0x1.1a883d70a3d71p+12, -0x1.2d6676c8b4396p+11, 0x1.19a4dd2f1a9fcp+11, 0x1.4ef4eb851eb85p+14, -0x1.3993e76c8b439p+11, -0x1.0c406a7ef9db2p+11,
        0x1.bbeee978d4fdfp+10, 0x1.5183e147ae148p+14, -0x1.6f065e353f7cfp+11, -0x1.94a645a1cac08p+10, 0x1.535fef9db22d1p+10, 0x1.539a7ae147ae1p+14,
        -0x1.24bd7ae147ae1p+13, -0x1.378fbb2fec56dp+9, 0x1.f3a5119ce075fp+9, 0x1.55427ae147ae1p+14, -0x1.7915c28f5c28fp+13, -0x1.57e7ef9db22d1p+7,
        0x1.3ed3dd97f62b7p+9, 0x1.56838f5c28f5cp+14, -0x1.fa61a1cac0831p+12, -0x1.75a6937d1fe65p+2, 0x1.0155604189375p+8, 0x1.57495c28f5c29p+14,
        -0x1.004bbc2810000p+42, 0x1.b0a97c0000000p+25, 0x1.1aacac083126fp+12, 0x1.53ffeb074a772p+3, 0x1.77eba82000000p+36, -0x1.392b720000000p+24,
        0x1.3f1a9fbe76c8bp+11, 0x1.564fdf3b645a2p+3, -0x1.94edcde000000p+33, 0x1.0884fc0000000p+23, 0x1.f5e4bc6a7ef9ep+10, 0x1.5c47ae147ae14p+3,
        0x1.d633f2c000000p+29, -0x1.77ca700000000p+19, 0x1.9e1bc6a7ef9dbp+11, 0x1.7fcc4ef88b978p+3, -0x1.1511bc8000000p+26, 0x1.f010133333333p+18,
        0x1.b9d0e56041893p+11, 0x1.c194c447c30d3p+3, 0x1.d10f0a0000000p+25, 0x1.ceebb33333333p+17, 0x1.109def9db22d1p+12, 0x1.23e41b328b6d8p+4,
        0x1.baf3c80000000p+23, 0x1.a2a1666666666p+18, 0x1.5b36dd2f1a9fcp+12, 0x1.9e76555c52e73p+4, -0x1.ab81680000000p+23, 0x1.2dfa4cccccccdp+19,
        0x1.dd90b020c49bap+12, 0x1.422e58a32f449p+5, -0x1.7abed40000000p+23, 0x1.536329999999ap+19, 0x1.543dae147ae14p+13, 0x1.0dbd21ff2e48fp+6,
        -0x1.11e63e0000000p+24, 0x1.9356d66666666p+19, 0x1.e675851eb851fp+13, 0x1.d4f2e48e8a71ep+6, -0x1.61f0480000000p+24, 0x1.cb87f00000000p+19,
        0x1.5974851eb851fp+14, 0x1.9c4e147ae147bp+7, -0x1.cb4aa20000000p+24, 0x1.f00a000000000p+19, 0x1.dddceb851eb85p+14, 0x1.66a1758e21965p+8,
        -0x1.3491d40000000p+24, 0x1.9e4bd66666666p+19, 0x1.3a850f5c28f5cp+15, 0x1.2eed4c985f06fp+9, -0x1.237d0e0000000p+24, 0x1.6dd4133333333p+19,
        0x1.86b8e66666666p+15, 0x1.e80c538ef34d7p+9, -0x1.db33b80000000p+23, 0x1.18895cccccccdp+19, 0x1.cd4c333333333p+15, 0x1.7690f5c28f5c3p+10,
        -0x1.7797900000000p+23, 0x1.7a3c266666666p+18, 0x1.01e1e8f5c28f6p+16, 0x1.118e5e353f7cfp+11, -0x1.a796a40000000p+22, 0x1.5597ccccccccdp+17,
        0x1.11360f5c28f5cp+16, 0x1.7ca4c49ba5e35p+11, -0x1.3bff300000000p+22, 0x1.ed51b33333333p+15, 0x1.1452ccccccccdp+16, 0x1.f9aef1a9fbe77p+11,
        -0x1.20e1a00000000p+21, -0x1.7386000000000p+15, 0x1.0ce9a147ae148p+16, 0x1.4295810624dd3p+12, -0x1.1fdde80000000p+21, -0x1.089b266666666p+16,
        0x1.fb49ae147ae14p+15, 0x1.8d007ae147ae1p+12, -0x1.eccf333333333p+18, -0x1.e69199999999ap+16, 0x1.d116dc28f5c29p+15, 0x1.da10147ae147bp+12,
        -0x1.6707f9999999ap+19, -0x1.9a54000000000p+16, 0x1.a131e66666666p+15, 0x1.1377f7ced9168p+13, -0x1.702270a3d70a4p+15, -0x1.bd9119999999ap+16,
        0x1.701a0f5c28f5cp+15, 0x1.392d47ae147aep+13, -0x1.7b0f99999999ap+17, -0x1.5f98e8f5c28f6p+16, 0x1.40ad6147ae148p+15, 0x1.5d42a3d70a3d7p+13,
        -0x1.a0be000000000p+15, -0x1.3a19cf5c28f5cp+16, 0x1.14cba3d70a3d7p+15, 0x1.7f7651eb851ecp+13, 0x1.1a9823d70a3d7p+15, -0x1.0cda8f5c28f5cp+16,
        0x1.d92b851eb851fp+14, 0x1.9f5d0a3d70a3dp+13, 0x1.e66c666666666p+14, -0x1.ac077ae147ae1p+15, 0x1.92c0d70a3d70ap+14, 0x1.bcccccccccccdp+13,
        -0x1.dedf4cccccccdp+15, -0x1.3954fae147ae1p+15, 0x1.567e7ae147ae1p+14, 0x1.d7d8147ae147bp+13, 0x1.57b7000000000p+16, -0x1.3572428f5c28fp+15,
        0x1.2113e147ae148p+14, 0x1.f09a8f5c28f5cp+13, -0x1.ff8c8f5c28f5cp+14, -0x1.8219c28f5c28fp+14, 0x1.e8b7ae147ae14p+13, 0x1.037499999999ap+14,
        0x1.8b841eb851eb8p+15, -0x1.8145a3d70a3d7p+14, 0x1.9cfd5c28f5c29p+13, 0x1.0d9feb851eb85p+14, -0x1.526947ae147aep+15, -0x1.b3ee3d70a3d71p+13,
        0x1.5dd51eb851eb8p+13, 0x1.16c170a3d70a4p+14, 0x1.502a47ae147aep+14, -0x1.ef430a3d70a3dp+13, 0x1.26659ba5e353fp+13, 0x1.1f11000000000p+14,
        0x1.4172147ae147bp+14, -0x1.7a04f5c28f5c3p+13, 0x1.ec9d0e5604189p+12, 0x1.266c51eb851ecp+14, -0x1.f6d3e147ae148p+14, -0x1.76c39db22d0e5p+12,
        0x1.a1d8c8b439581p+12, 0x1.2cff47ae147aep+14, 0x1.8da5d70a3d70ap+13, -0x1.0f1a45a1cac08p+13, 0x1.5cd8560418937p+12, 0x1.32f4851eb851fp+14,
        0x1.942fc28f5c28fp+13, -0x1.97d0ed916872bp+12, 0x1.204d6872b020cp+12, 0x1.381e51eb851ecp+14, -0x1.889728f5c28f6p+14, -0x1.04b1b22d0e560p+11,
        0x1.e73c72b020c4ap+11, 0x1.3caaa3d70a3d7p+14, 0x1.2cf953f7ced91p+13, -0x1.4047c6a7ef9dbp+12, 0x1.8f7b851eb851fp+11, 0x1.40c5c28f5c28fp+14,
        -0x1.058b22d0e5604p+13, -0x1.152f126e978d5p+11, 0x1.427fced916873p+11, 0x1.443299999999ap+14, -0x1.351628f5c28f6p+12, -0x1.1c0bced916873p+11,
        0x1.01551eb851eb8p+11, 0x1.4728000000000p+14, -0x1.818e2d0e56042p+11, -0x1.ed53d70a3d70ap+10, 0x1.8798b43958106p+10, 0x1.49950a3d70a3dp+14,
        -0x1.c87b020c49ba6p+12, -0x1.0ad6353f7ced9p+10, 0x1.1d5d916872b02p+10, 0x1.4b7bc28f5c28fp+14, -0x1.33ef7ae147ae1p+14, 0x1.d010f27bb2fecp+8,
        0x1.776ed5cfaacdap+9, 0x1.4ce9333333333p+14, -0x1.d60020c49ba5ep+12, -0x1.7bcdc5d638866p+7, 0x1.138013a92a305p+8, 0x1.4dd7000000000p+14,
        0x1.ce57a01640000p+40, -0x1.bc59ca0000000p+24, -0x1.7f176c8b43958p+9, 0x1.563a1c5b80595p-1, -0x1.3c75994000000p+29, 0x1.2406d9999999ap+18,
        0x0.0p+0, 0x1.503df8891339ap-1, -0x1.176cc6a000000p+31, 0x1.8978d00000000p+20, 0x1.596b11c6d1e11p+5, 0x1.51dfd4108deccp-1,
        0x1.57f7000000000p+24, 0x1.549adc28f5c29p+15, 0x1.58916f0068db9p+8, 0x1.877762372cbcfp-1, 0x1.610d7c0000000p+23, 0x1.b0ccdc28f5c29p+15,
        0x1.abb0c49ba5e35p+8, 0x1.0207c4199fe43p+0, 0x1.956b580000000p+23, 0x1.06cfa147ae148p+16, 0x1.2348b43958106p+9, 0x1.88484944ed6fep+0,
        -0x1.5c97400000000p+20, 0x1.24904cccccccdp+17, 0x1.bddaeb1c432cap+9, 0x1.54dde7a743a64p+1, 0x1.bd6a700000000p+19, 0x1.928e0cccccccdp+17,
        0x1.7dc22d0e56042p+10, 0x1.545b530ced4e5p+2, -0x1.b63d9c0000000p+23, 0x1.7c4e266666666p+18, 0x1.57e3f7ced9168p+11, 0x1.713a14cec41ddp+3,
        -0x1.8c101c0000000p+23, 0x1.ddbb4cccccccdp+18, 0x1.3c5c24dd2f1aap+12, 0x1.a86cfe9b7bf1fp+4, -0x1.b780d00000000p+23, 0x1.3044f66666666p+19,
        0x1.12750c49ba5e3p+13, 0x1.dc32cf95d4e90p+5, -0x1.3c27be0000000p+24, 0x1.8185f00000000p+19, 0x1.c4b8666666666p+13, 0x1.fcfd70a3d70a4p+6,
        -0x1.4148480000000p+24, 0x1.9756933333333p+19, 0x1.5db9e147ae148p+14, 0x1.00b972474538fp+8, -0x1.0810dc0000000p+24, 0x1.74f6966666666p+19,
        0x1.effa7ae147ae1p+14, 0x1.e11353f7ced91p+8, -0x1.f75c140000000p+23, 0x1.4b667cccccccdp+19, 0x1.4476570a3d70ap+15, 0x1.a0e4154c985f0p+9,
        -0x1.7243940000000p+23, 0x1.e004400000000p+18, 0x1.8a13333333333p+15, 0x1.5025e353f7ceep+10, -0x1.b7b2ec0000000p+22, 0x1.1d7fd33333333p+18,
        0x1.bd9ab33333333p+15, 0x1.fa08c49ba5e35p+10, -0x1.865de80000000p+22, 0x1.6e7e333333333p+17, 0x1.dc72bd70a3d71p+15, 0x1.6628bc6a7ef9ep+11,
        -0x1.bdd5500000000p+21, 0x1.8d340a3d70a3dp+15, 0x1.e546c28f5c28fp+15, 0x1.e1a147ae147aep+11, -0x1.2f3e400000000p+20, -0x1.631cc7ae147aep+15,
        0x1.d883333333333p+15, 0x1.3545a9fbe76c9p+12, -0x1.fb40400000000p+20, -0x1.25d75c28f5c29p+15, 0x1.bf48333333333p+15, 0x1.7dee49ba5e354p+12,
        -0x1.8a0e200000000p+18, -0x1.81de59999999ap+16, 0x1.9b7fc28f5c28fp+15, 0x1.c9444189374bcp+12, -0x1.0eec79999999ap+18, -0x1.66c3fd70a3d71p+16,
        0x1.7130b33333333p+15, 0x1.0a0cdd2f1a9fcp+13, -0x1.248d451eb851fp+16, -0x1.511e800000000p+16, 0x1.4728000000000p+15, 0x1.2e983d70a3d71p+13,
        -0x1.644fe66666666p+17, -0x1.0ec6451eb851fp+16, 0x1.1f3523d70a3d7p+15, 0x1.51b7d70a3d70ap+13, -0x1.3f3f1eb851eb8p+14, -0x1.fe07e147ae148p+15,
        0x1.f2ec3d70a3d71p+14, 0x1.732028f5c28f6p+13, -0x1.4c1e8f5c28f5cp+14, -0x1.a282051eb851fp+15, 0x1.ad3a70a3d70a4p+14, 0x1.925a3d70a3d71p+13,
        0x1.29148f5c28f5cp+15, -0x1.6923ccccccccdp+15, 0x1.6f1ceb851eb85p+14, 0x1.af4aa3d70a3d7p+13, -0x1.3c3beb851eb85p+13, -0x1.0fdfeb851eb85p+15,
        0x1.3956d70a3d70ap+14, 0x1.c9deccccccccdp+13, 0x1.31d9ccccccccdp+14, -0x1.d1978f5c28f5cp+14, 0x1.0ad1666666666p+14, 0x1.e240e147ae148p+13,
        -0x1.68f0000000000p+14, -0x1.52fcc28f5c28fp+14, 0x1.c58828f5c28f6p+13, 0x1.f870ccccccccdp+13, 0x1.7ddc4cccccccdp+15, -0x1.54191eb851eb8p+14,
        0x1.7f488f5c28f5cp+13, 0x1.064e333333333p+14, -0x1.d666ccccccccdp+14, -0x1.7ae9d70a3d70ap+13, 0x1.458a147ae147bp+13, 0x1.0f58f5c28f5c3p+14,
        0x1.64a4e147ae148p+13, -0x1.9889eb851eb85p+13, 0x1.13b8395810625p+13, 0x1.1798d70a3d70ap+14, 0x1.08775c28f5c29p+11, -0x1.2dd3c083126e9p+13,
        0x1.cfcd3b645a1cbp+12, 0x1.1ef1f5c28f5c3p+14, -0x1.87416872b020cp+11, -0x1.cfb32f1a9fbe7p+12, 0x1.86fcc8b439581p+12, 0x1.2584b851eb852p+14,
        -0x1.3d57ae147ae14p+13, -0x1.5e5c45a1cac08p+12, 0x1.480cccccccccdp+12, 0x1.2b621eb851eb8p+14, 0x1.761fc28f5c28fp+13, -0x1.8f34c49ba5e35p+12,
        0x1.0ebb5810624ddp+12, 0x1.3090f5c28f5c3p+14, -0x1.275e147ae147bp+13, -0x1.7cb7be76c8b44p+11, 0x1.c113ef9db22d1p+11, 0x1.35085c28f5c29p+14,
        -0x1.1dba83126e979p+13, -0x1.5b77439581062p+11, 0x1.71e1916872b02p+11, 0x1.38fd51eb851ecp+14, -0x1.960d97f62b6aep+8, -0x1.885da9fbe76c9p+11,
        0x1.237b8d4fdf3b6p+11, 0x1.3c5cccccccccdp+14, -0x1.05b6126e978d5p+13, -0x1.97ba6e978d4fep+10, 0x1.bfa3f7ced9168p+10, 0x1.3f18ae147ae14p+14,
        -0x1.2cf9d0e560419p+13, -0x1.2f8ea7ef9db23p+10, 0x1.452e666666666p+10, 0x1.414b28f5c28f6p+14, -0x1.12aed70a3d70ap+14, -0x1.fa35ac8a37260p+2,
        0x1.9ae13dd97f62bp+9, 0x1.42e7666666666p+14, -0x1.2481851eb851fp+13, -0x1.936ca57a786c2p+6, 0x1.3b29096bb98c8p+8, 0x1.43e6e147ae148p+14,
        0x1.48a47b0a00000p+39, -0x1.31fa780000000p+23, -0x1.1b77381d7dbf5p+8, 0x1.4acd2308ee911p-6, -0x1.577c01c000000p+32, 0x1.0bc4500000000p+20,
        0x0.0p+0, 0x1.0528a9168f389p-6, 0x1.6d77830000000p+26, -0x1.8fb3a3d70a3d7p+15, 0x1.9f00000000000p+3, 0x1.64ead0c3d2524p-6,
        -0x1.1708ee0000000p+26, 0x1.5cd6733333333p+16, 0x1.492a1b5c7cd8ap+3, 0x1.87bd03003a8d7p-6, 0x1.7220d00000000p+23, -0x1.dba5c28f5c28fp+13,
        0x1.1779192641b33p+5, 0x1.87bd03003a8d7p-5, 0x1.0e70b00000000p+20, 0x1.dc0c3d70a3d71p+13, 0x1.593c74fb549f9p+5, 0x1.4f2767f8e2aa6p-4,
        -0x1.7d1e100000000p+21, 0x1.6e9419999999ap+15, 0x1.8c7e7ea5f84cbp+6, 0x1.87bd05af6c69bp-3, -0x1.dc2699999999ap+16, 0x1.0624ca3d70a3dp+16,
        0x1.03ad97f62b6aep+8, 0x1.3367e414e7ee9p-1, -0x1.da17600000000p+22, 0x1.5c00733333333p+17, 0x1.43c9c0ebedfa4p+9, 0x1.ec64ba94bbe44p+0,
        -0x1.b039fc0000000p+22, 0x1.07fb39999999ap+18, 0x1.9da03126e978dp+10, 0x1.9baa53fc00970p+2, -0x1.a7aa700000000p+23, 0x1.c13559999999ap+18,
        0x1.d08ddb22d0e56p+11, 0x1.3569835158b82p+4, -0x1.ffc8400000000p+23, 0x1.2c6b49999999ap+19, 0x1.db9b645a1cac1p+12, 0x1.a7841dd1a21eap+5,
        -0x1.0ea8980000000p+24, 0x1.5d8689999999ap+19, 0x1.ab54000000000p+13, 0x1.00e90ff972474p+7, -0x1.fe9bb40000000p+23, 0x1.65ef766666666p+19,
        0x1.542b000000000p+14, 0x1.146bb98c7e282p+8, -0x1.e2fb700000000p+23, 0x1.4e31e00000000p+19, 0x1.e6703d70a3d71p+14, 0x1.0a6c5d6388659p+9,
        -0x1.5cf6b00000000p+23, 0x1.005c933333333p+19, 0x1.3ba7fae147ae1p+15, 0x1.d20a5e353f7cfp+9, -0x1.e2ef680000000p+22, 0x1.649cb9999999ap+18,
        0x1.78375c28f5c29p+15, 0x1.7558d4fdf3b64p+10, -0x1.8ed4f40000000p+22, 0x1.e04de66666666p+17, 0x1.a3ca8f5c28f5cp+15, 0x1.15bcf5c28f5c3p+11,
        -0x1.d2d1900000000p+21, 0x1.98b1666666666p+16, 0x1.ba3a2e147ae14p+15, 0x1.849b851eb851fp+11, -0x1.0fb2500000000p+21, 0x1.e8b08f5c28f5cp+13,
        0x1.bb13eb851eb85p+15, 0x1.01a86a7ef9db2p+12, -0x1.6409800000000p+20, -0x1.f764e147ae148p+14, 0x1.abb423d70a3d7p+15, 0x1.46b1c6a7ef9dbp+12,
        -0x1.8f96a00000000p+19, -0x1.eed2eb851eb85p+15, 0x1.909ca3d70a3d7p+15, 0x1.8f2eb851eb852p+12, -0x1.10e7ecccccccdp+18, -0x1.37f9733333333p+16,
        0x1.6dfc8a3d70a3dp+15, 0x1.d8d88f5c28f5cp+12, -0x1.3d6ba66666666p+18, -0x1.12f2b851eb852p+16, 0x1.48d2147ae147bp+15, 0x1.10e32b020c49cp+13,
        -0x1.56bf99999999ap+17, -0x1.0b7dc00000000p+16, 0x1.233123d70a3d7p+15, 0x1.346cb645a1cacp+13, 0x1.c4f8b33333333p+16, -0x1.0e096147ae148p+16,
        0x1.fc0551eb851ecp+14, 0x1.565bd70a3d70ap+13, -0x1.668d28f5c28f6p+16, -0x1.727e9eb851eb8p+15, 0x1.b984147ae147bp+14, 0x1.7639333333333p+13,
        -0x1.0fbdc7ae147aep+15, -0x1.4f4d5c28f5c29p+15, 0x1.7e03c28f5c28fp+14, 0x1.9434000000000p+13, 0x1.4009051eb851fp+15, -0x1.2f5f947ae147bp+15,
        0x1.470feb851eb85p+14, 0x1.aff828f5c28f6p+13, 0x1.3e2beb851eb85p+13, -0x1.cb3feb851eb85p+14, 0x1.177947ae147aep+14, 0x1.c966ccccccccdp+13,
        -0x1.8a8b7ced91687p+12, -0x1.67315c28f5c29p+14, 0x1.de3399999999ap+13, 0x1.e0ba28f5c28f6p+13, 0x1.6220b242070b9p+6, -0x1.2c66333333333p+14,
        0x1.97b51eb851eb8p+13, 0x1.f60c8f5c28f5cp+13, -0x1.0db2666666666p+12, -0x1.e0c8e147ae148p+13, 0x1.5a111eb851eb8p+13, 0x1.04b1d70a3d70ap+14,
        0x1.986b1eb851eb8p+14, -0x1.c04d99999999ap+13, 0x1.24551eb851eb8p+13, 0x1.0d6b28f5c28f6p+14, -0x1.dd9beb851eb85p+14, -0x1.d10a76c8b4396p+12,
        0x1.f118d4fdf3b64p+12, 0x1.153a147ae147bp+14, 0x1.77648f5c28f5cp+13, -0x1.2f6de76c8b439p+13, 0x1.a220b43958106p+12, 0x1.1c5328f5c28f6p+14,
        0x1.2176560418937p+11, -0x1.a56999999999ap+12, 0x1.5c97126e978d5p+12, 0x1.228b99999999ap+14, -0x1.270624dd2f1aap+13, -0x1.1a4b9db22d0e5p+12,
        0x1.2494c083126e9p+12, 0x1.280fb851eb852p+14, 0x1.2b3c395810625p+10, -0x1.2856189374bc7p+12, 0x1.e450dd2f1a9fcp+11, 0x1.2cf370a3d70a4p+14,
        -0x1.e1630e5604189p+12, -0x1.74b73b645a1cbp+11, 0x1.8c16c083126e9p+11, 0x1.312a333333333p+14, -0x1.159016872b021p+13, -0x1.33b147ae147aep+11,
        0x1.3d225e353f7cfp+11, 0x1.34cb147ae147bp+14, -0x1.63b9374bc6a7fp+10, -0x1.534a353f7ced9p+11, 0x1.e1ee76c8b4396p+10, 0x1.37cb666666666p+14,
        -0x1.a0bb0a3d70a3dp+13, -0x1.a477e28240b78p+9, 0x1.6096147ae147bp+10, 0x1.3a200a3d70a3dp+14, -0x1.2a5051eb851ecp+14, -0x1.36727bb2fec57p+5,
        0x1.c413c6a7ef9dbp+9, 0x1.3be6333333333p+14, -0x1.45043d70a3d71p+13, -0x1.96abedfa43fe6p+6, 0x1.5c0f212d77319p+8, 0x1.3cff0a3d70a3dp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.dbf179999999ap+19, 0x1.b20c72b020c4ap+11, 0x0.0p+0, 0x0.0p+0,
        0x1.8d2fe00000000p+18, -0x1.6a872474538efp+8, 0x1.d96805a2d7300p+1, 0x1.39640266953dfp-8, -0x1.adf2400000000p+17, 0x1.bc88a7ef9db23p+12,
        0x1.fd5f3519bd406p+2, 0x1.f8e8492a157d4p-7, -0x1.4fd1200000000p+20, 0x1.e444000000000p+14, 0x1.5e5ba0a526959p+5, 0x1.7f087671207eap-4,
        -0x1.4f79200000000p+21, 0x1.3c2bd47ae147bp+16, 0x1.b3d7a786c2268p+7, 0x1.3ced5f138bce0p-1, -0x1.2f3f340000000p+22, 0x1.57b3333333333p+17,
        0x1.8d1bc01a36e2fp+9, 0x1.8fc37a3db3bfbp+1, -0x1.19804e0000000p+23, 0x1.4352b33333333p+18, 0x1.21a3126e978d5p+11, 0x1.8ebe4cd749279p+3,
        -0x1.65c5740000000p+23, 0x1.d0dfb33333333p+18, 0x1.5b0978d4fdf3bp+12, 0x1.46eee631f8a09p+5, -0x1.a08bf00000000p+23, 0x1.1de789999999ap+19,
        0x1.5636b851eb852p+13, 0x1.bab381d7dbf48p+6, -0x1.6211b80000000p+23, 0x1.1c1f700000000p+19, 0x1.1ec1333333333p+14, 0x1.fd185f06f6944p+7,
        -0x1.6a16100000000p+23, 0x1.1259800000000p+19, 0x1.a432d70a3d70ap+14, 0x1.fc144d013a92ap+8, -0x1.007db60000000p+23, 0x1.9c47e00000000p+18,
        0x1.1441b33333333p+15, 0x1.c529c779a6b51p+9, -0x1.3d0d3c0000000p+22, 0x1.0ff3133333333p+18, 0x1.4a164cccccccdp+15, 0x1.6e252f1a9fbe7p+10,
        -0x1.468bc40000000p+22, 0x1.990459999999ap+17, 0x1.7076ae147ae14p+15, 0x1.10e472b020c4ap+11, -0x1.8730400000000p+20, 0x1.89ec147ae147bp+15,
        0x1.83178f5c28f5cp+15, 0x1.7dc0fdf3b645ap+11, -0x1.0e5d500000000p+21, 0x1.1ce7bd70a3d71p+15, 0x1.840f5c28f5c29p+15, 0x1.f87bc6a7ef9dbp+11,
        -0x1.c8d7933333333p+19, -0x1.e1f7e147ae148p+14, 0x1.77eb3d70a3d71p+15, 0x1.3f60f5c28f5c3p+12, -0x1.bc45b9999999ap+18, -0x1.a4d54cccccccdp+15,
        0x1.5fdc4cccccccdp+15, 0x1.85613b645a1cbp+12, -0x1.28e8a00000000p+18, -0x1.c4d9333333333p+15, 0x1.4283000000000p+15, 0x1.cc4449ba5e354p+12,
        -0x1.cba2b33333333p+16, -0x1.d5c4eb851eb85p+15, 0x1.22d423d70a3d7p+15, 0x1.094828f5c28f6p+13, -0x1.be4a333333333p+17, -0x1.7ec2c7ae147aep+15,
        0x1.03009eb851eb8p+15, 0x1.2b79e978d4fdfp+13, 0x1.c9a9666666666p+16, -0x1.c057a8f5c28f6p+15, 0x1.c66651eb851ecp+14, 0x1.4c50a3d70a3d7p+13,
        -0x1.e5239eb851eb8p+15, -0x1.2b60c7ae147aep+15, 0x1.8c8251eb851ecp+14, 0x1.6b21d70a3d70ap+13, -0x1.46f047ae147aep+14, -0x1.0fad23d70a3d7p+15,
        0x1.5937e147ae148p+14, 0x1.8833851eb851fp+13, 0x1.bee12f1a9fbe7p+12, -0x1.d9d43d70a3d71p+14, 0x1.29d61eb851eb8p+14, 0x1.a33d47ae147aep+13,
        -0x1.24a03d70a3d71p+14, -0x1.6eb4147ae147bp+14, 0x1.ffba000000000p+13, 0x1.bc26666666666p+13, 0x1.2c6bf0a3d70a4p+15, -0x1.6088851eb851fp+14,
        0x1.b517d70a3d70ap+13, 0x1.d301c28f5c28fp+13, -0x1.59a2000000000p+14, -0x1.bac1851eb851fp+13, 0x1.76391eb851eb8p+13, 0x1.e7be28f5c28f6p+13,
        0x1.5d56b851eb852p+13, -0x1.ba7a7ae147ae1p+13, 0x1.3fa9851eb851fp+13, 0x1.fac0666666666p+13, -0x1.326f395810625p+13, -0x1.368374bc6a7f0p+13,
        0x1.0fd46c8b43958p+13, 0x1.05f0eb851eb85p+14, -0x1.88cf4fdf3b646p+12, -0x1.0d59374bc6a7fp+13, 0x1.cc3c8f5c28f5cp+12, 0x1.0daf000000000p+14,
        0x1.0016d4fdf3b64p+13, -0x1.fc5ef9db22d0ep+12, 0x1.81029ba5e353fp+12, 0x1.14955c28f5c29p+14, -0x1.512872b020c4ap+10, -0x1.5d110e5604189p+12,
        0x1.4240560418937p+12, 0x1.1aa75c28f5c29p+14, -0x1.4cb0b851eb852p+14, -0x1.7b3c000000000p+11, 0x1.0e2424dd2f1aap+12, 0x1.200b0a3d70a3dp+14,
        0x1.54ca3d70a3d71p+13, -0x1.6041851eb851fp+12, 0x1.b338b43958106p+11, 0x1.24caae147ae14p+14, -0x1.ec8cf5c28f5c3p+13, -0x1.adf25e353f7cfp+10,
        0x1.5c273b645a1cbp+11, 0x1.28b28f5c28f5cp+14, -0x1.c7d7d70a3d70ap+11, -0x1.617f6c8b43958p+11, 0x1.0d26b851eb852p+11, 0x1.2c0ba3d70a3d7p+14,
        -0x1.aabdeb851eb85p+13, -0x1.1adcfdf3b645ap+10, 0x1.86a9fbe76c8b4p+10, 0x1.2ea6b851eb852p+14, -0x1.2a19f5c28f5c3p+14, -0x1.d7ecccccccccdp+7,
        0x1.f0e6f0068db8cp+9, 0x1.309a99999999ap+14, -0x1.8c3c147ae147bp+13, -0x1.656c2699c7bccp+1, 0x1.8f830be0ded29p+8, 0x1.31cf0a3d70a3dp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.09d7eb851eb85p+12, 0x1.2bfe98dcdb37dp+6,
        0x0.0p+0, 0x0.0p+0, -0x1.1186147ae147bp+14, 0x1.4a915182a9931p+9, 0x1.5090993fd7866p-2, 0x1.1691cc4c9d883p-11,
        -0x1.5a4a0cccccccdp+17, 0x1.67492f1a9fbe7p+12, 0x1.228e92d55a3a1p+2, 0x1.4acd184c27200p-7, -0x1.c25d600000000p+19, 0x1.c1fea3d70a3d7p+14,
        0x1.7520a52695960p+5, 0x1.1c02a271af6fcp-3, -0x1.d745300000000p+20, 0x1.34955eb851eb8p+16, 0x1.1d346dc5d6388p+8, 0x1.2bc9de0503750p+0,
        -0x1.0b26140000000p+22, 0x1.6080800000000p+17, 0x1.11ce560418937p+10, 0x1.8d0b0af5fd47cp+2, -0x1.7a61c80000000p+22, 0x1.1da52cccccccdp+18,
        0x1.8a6676c8b4396p+11, 0x1.88aa3ad18d25fp+4, -0x1.f8837c0000000p+22, 0x1.85862cccccccdp+18, 0x1.b69b4bc6a7efap+12, 0x1.2c672324c8366p+6,
        -0x1.c4c46c0000000p+22, 0x1.96acecccccccdp+18, 0x1.8ec7eb851eb85p+13, 0x1.77f9096bb98c8p+7, -0x1.adb9080000000p+22, 0x1.8a65533333333p+18,
        0x1.336aeb851eb85p+14, 0x1.8cab923a29c78p+8, -0x1.5b0d580000000p+22, 0x1.45d959999999ap+18, 0x1.a3b370a3d70a4p+14, 0x1.6f186594af4f1p+9,
        -0x1.06ba400000000p+22, 0x1.dc3019999999ap+17, 0x1.02ff5c28f5c29p+15, 0x1.3135b22d0e560p+10, -0x1.48b6680000000p+21, 0x1.1dc5733333333p+17,
        0x1.26d1c7ae147aep+15, 0x1.d1109374bc6a8p+10, -0x1.b6cc800000000p+20, 0x1.325a30a3d70a4p+16, 0x1.3b5eae147ae14p+15, 0x1.49d3020c49ba6p+11,
        -0x1.6976800000000p+20, 0x1.16ace147ae148p+15, 0x1.421a570a3d70ap+15, 0x1.b9d4d4fdf3b64p+11, -0x1.ca1b59999999ap+18, -0x1.2fb6851eb851fp+14,
        0x1.3b97b33333333p+15, 0x1.1a88c8b439581p+12, -0x1.d1fa59999999ap+18, -0x1.8ea351eb851ecp+14, 0x1.2c1a1eb851eb8p+15, 0x1.5b489374bc6a8p+12,
        -0x1.245fccccccccdp+18, -0x1.1eaef0a3d70a4p+15, 0x1.179775c28f5c3p+15, 0x1.9ddcc083126e9p+12, -0x1.332e333333333p+16, -0x1.5d60851eb851fp+15,
        0x1.fe0e7ae147ae1p+14, 0x1.e0883126e978dp+12, -0x1.366fa147ae148p+16, -0x1.36075c28f5c29p+15, 0x1.cae347ae147aep+14, 0x1.10e6374bc6a7fp+13,
        -0x1.6975c7ae147aep+15, -0x1.1d96ccccccccdp+15, 0x1.98eeb851eb852p+14, 0x1.307a645a1cac1p+13, -0x1.01b6fae147ae1p+15, -0x1.f871851eb851fp+14,
        0x1.68ef28f5c28f6p+14, 0x1.4ea2000000000p+13, 0x1.d85116872b021p+12, -0x1.cd3ceb851eb85p+14, 0x1.3bd2d70a3d70ap+14, 0x1.6b19c28f5c28fp+13,
        -0x1.61795c28f5c29p+13, -0x1.6e93000000000p+14, 0x1.1305b851eb852p+14, 0x1.85aeccccccccdp+13, -0x1.96ec87fcb923ap+9, -0x1.3d13e147ae148p+14,
        0x1.dd0bae147ae14p+13, 0x1.9e68ccccccccdp+13, -0x1.9529cac083127p+12, -0x1.01a4ccccccccdp+14, 0x1.9bc23d70a3d71p+13, 0x1.b53770a3d70a4p+13,
        -0x1.dfcc467381d7ep+9, -0x1.b8435c28f5c29p+13, 0x1.61a6000000000p+13, 0x1.ca23851eb851fp+13, -0x1.173022d0e5604p+13, -0x1.5ad67ae147ae1p+13,
        0x1.2e3d6c8b43958p+13, 0x1.dd2cf5c28f5c3p+13, 0x1.d7a6000000000p+13, -0x1.5474b851eb852p+13, 0x1.005dbc6a7ef9ep+13, 0x1.ee66a3d70a3d7p+13,
        -0x1.c620ccccccccdp+13, -0x1.8d99e76c8b439p+12, 0x1.b3febc6a7ef9ep+12, 0x1.fdcb5c28f5c29p+13, -0x1.3b98e147ae148p+13, -0x1.7739a9fbe76c9p+12,
        0x1.70456872b020cp+12, 0x1.05dc666666666p+14, 0x1.2c6b1a9fbe76dp+12, -0x1.86eea7ef9db23p+12, 0x1.2fad9db22d0e5p+12, 0x1.0bfff5c28f5c3p+14,
        -0x1.4eb3c28f5c28fp+13, -0x1.b8f8a3d70a3d7p+11, 0x1.f214000000000p+11, 0x1.11477ae147ae1p+14, -0x1.0e05fbe76c8b4p+13, -0x1.9a06f9db22d0ep+11,
        0x1.90c36c8b43958p+11, 0x1.15db28f5c28f6p+14, -0x1.55045a1cac083p+12, -0x1.732ddb22d0e56p+11, 0x1.33e2666666666p+11, 0x1.19a7851eb851fp+14,
        -0x1.db5370a3d70a4p+13, -0x1.4a69cac083127p+10, 0x1.c31083126e979p+10, 0x1.1ca7666666666p+14, -0x1.71f3e147ae148p+14, -0x1.6b831ceaf251cp+6,
        0x1.21cb333333333p+10, 0x1.1ee9d70a3d70ap+14, -0x1.bff6f5c28f5c3p+13, -0x1.8c3ed527e5215p+5, 0x1.cd2b089a02752p+8, 0x1.205351eb851ecp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.f02e5c28f5c29p+14, 0x1.d1f954c985f07p+9,
        0x0.0p+0, 0x0.0p+0, -0x1.c38b333333333p+16, 0x1.4f2e978d4fdf4p+12, 0x1.e223c85c24c40p+2, 0x1.9071923e86788p-6,
        -0x1.d2f0d33333333p+18, 0x1.6678851eb851fp+14, 0x1.02c692f6e8295p+6, 0x1.291177f788624p-2, -0x1.21c5700000000p+20, 0x1.f1295c28f5c29p+15,
        0x1.55e460aa64c30p+8, 0x1.07acde19fc2a9p+1, -0x1.2bef100000000p+21, 0x1.05aea66666666p+17, 0x1.3258e56041893p+10, 0x1.3e49949e8815ep+3,
        -0x1.c261e00000000p+21, 0x1.9817733333333p+17, 0x1.987e5e353f7cfp+11, 0x1.1fb785729b281p+5, -0x1.bbc9600000000p+21, 0x1.dcaca66666666p+17,
        0x1.a5fe666666666p+12, 0x1.97166cf41f213p+6, -0x1.02d7f40000000p+22, 0x1.07e8533333333p+18, 0x1.6637d70a3d70ap+13, 0x1.d639652bd3c36p+7,
        -0x1.56a5400000000p+21, 0x1.ae5399999999ap+17, 0x1.0700f5c28f5c3p+14, 0x1.d3a97f62b6ae8p+8, -0x1.5057c00000000p+21, 0x1.7c780cccccccdp+17,
        0x1.57a87ae147ae1p+14, 0x1.9990068db8bacp+9, -0x1.f70c300000000p+20, 0x1.0d18800000000p+17, 0x1.9d6d147ae147bp+14, 0x1.4686c8b439581p+10,
        -0x1.0bf9f00000000p+20, 0x1.24f019999999ap+16, 0x1.cd61147ae147bp+14, 0x1.e14bd70a3d70ap+10, -0x1.e8bb600000000p+19, 0x1.783cdc28f5c29p+15,
        0x1.e7ff99999999ap+14, 0x1.4c613f7ced917p+11, -0x1.a567200000000p+18, 0x1.047b3f7ced917p+13, 0x1.ef3c8f5c28f5cp+14, 0x1.b47be76c8b439p+11,
        -0x1.caf2ecccccccdp+18, -0x1.8462d77318fc5p+8, 0x1.e62c99999999ap+14, 0x1.129ed4fdf3b64p+12, -0x1.09404cccccccdp+17, -0x1.54d90a3d70a3dp+14,
        0x1.d090a3d70a3d7p+14, 0x1.4e17851eb851fp+12, -0x1.9a93666666666p+17, -0x1.33b77ae147ae1p+14, 0x1.b27051eb851ecp+14, 0x1.8ab8d916872b0p+12,
        -0x1.010c5a1cac083p+11, -0x1.d729c28f5c28fp+14, 0x1.8f16666666666p+14, 0x1.c79595810624ep+12, -0x1.da6b800000000p+16, -0x1.498a666666666p+14,
        0x1.6a1547ae147aep+14, 0x1.0190c083126e9p+13, 0x1.64d6ae147ae14p+14, -0x1.ae05333333333p+14, 0x1.44597ae147ae1p+14, 0x1.1e8accccccccdp+13,
        0x1.84e4710cb295fp+9, -0x1.52a4147ae147bp+14, 0x1.1fcf333333333p+14, 0x1.3a0fc28f5c28fp+13, -0x1.a63f333333333p+15, -0x1.e6327ae147ae1p+13,
        0x1.fe9e51eb851ecp+13, 0x1.5430b851eb852p+13, 0x1.aaedd70a3d70ap+14, -0x1.29af0a3d70a3dp+14, 0x1.bf5feb851eb85p+13, 0x1.6ce28f5c28f5cp+13,
        -0x1.3d91147ae147bp+14, -0x1.81570a3d70a3dp+13, 0x1.85f8f5c28f5c3p+13, 0x1.83af99999999ap+13, -0x1.0bd2a3d70a3d7p+14, -0x1.5befeb851eb85p+13,
        0x1.52d2f5c28f5c3p+13, 0x1.98e5d70a3d70ap+13, 0x1.ec7b851eb851fp+13, -0x1.7276a3d70a3d7p+13, 0x1.21e64fdf3b646p+13, 0x1.ac4fae147ae14p+13,
        -0x1.12bc3d70a3d71p+14, -0x1.b00251eb851ecp+12, 0x1.efc516872b021p+12, 0x1.bdc4b851eb852p+13, -0x1.09985e353f7cfp+12, -0x1.c4783d70a3d71p+12,
        0x1.a496c083126e9p+12, 0x1.cda47ae147ae1p+13, -0x1.23364dd2f1aa0p+11, -0x1.7e270a3d70a3dp+12, 0x1.5e8fc6a7ef9dbp+12, 0x1.dbb051eb851ecp+13,
        -0x1.71606a7ef9db2p+12, -0x1.239c6a7ef9db2p+12, 0x1.2167e353f7ceep+12, 0x1.e7f828f5c28f6p+13, -0x1.1916666666666p+14, -0x1.63cd4fdf3b646p+11,
        0x1.d642d916872b0p+11, 0x1.f29970a3d70a4p+13, -0x1.e8c30a3d70a3dp+11, -0x1.e588bc6a7ef9ep+11, 0x1.695ad916872b0p+11, 0x1.fb96b851eb852p+13,
        -0x1.2d12eb851eb85p+14, -0x1.5bd1374bc6a7fp+10, 0x1.073b5c28f5c29p+11, 0x1.014b000000000p+14, -0x1.ac3c5c28f5c29p+14, -0x1.46deab367a0f9p+7,
        0x1.4f61eb851eb85p+10, 0x1.03ee70a3d70a4p+14, -0x1.efed333333333p+13, -0x1.be2de00d1b717p+6, 0x1.051456d5cfaadp+9, 0x1.058e8f5c28f5cp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.c85eab367a0f9p+9, 0x1.42422bbecaab9p+5, 0x0.0p+0, 0x0.0p+0,
        -0x1.6d46a7ef9db23p+11, 0x1.615e147ae147bp+8, 0x1.b141205bc01a3p-2, 0x1.a1daa824185a9p-10, -0x1.320b7ae147ae1p+16, 0x1.e935db22d0e56p+11,
        0x1.641455219a848p+2, 0x1.b343cf37b624cp-6, -0x1.5e6fe66666666p+17, 0x1.9fa2666666666p+13, 0x1.d3c5cbbc2b94ep+5, 0x1.71f99f93ae9e1p-2,
        -0x1.5c511cccccccdp+19, 0x1.4382a3d70a3d7p+15, 0x1.1c1ff97247454p+8, 0x1.2b84449dbec25p+1, -0x1.91551cccccccdp+19, 0x1.0842fae147ae1p+16,
        0x1.eb6ecf41f212dp+9, 0x1.5cbd273d5bab2p+3, -0x1.88cb100000000p+20, 0x1.bb934cccccccdp+16, 0x1.2be9a1cac0831p+11, 0x1.1ee57fb69984ap+5,
        -0x1.511b600000000p+20, 0x1.e84919999999ap+16, 0x1.2b1d16872b021p+12, 0x1.7fe32f4491299p+6, -0x1.9a91e00000000p+20, 0x1.14b2266666666p+17,
        0x1.ee96dd2f1a9fcp+12, 0x1.a86c2f837b4a2p+7, -0x1.47ad400000000p+20, 0x1.e7d499999999ap+16, 0x1.68743d70a3d71p+13, 0x1.99dd14e3bcd36p+8,
        -0x1.15f6200000000p+20, 0x1.9961e66666666p+16, 0x1.d6aa000000000p+13, 0x1.60e7c84b5dcc6p+9, -0x1.712479999999ap+19, 0x1.235a7ae147ae1p+16,
        0x1.1b20ae147ae14p+14, 0x1.1590624dd2f1bp+10, -0x1.67a5d33333333p+19, 0x1.c0244cccccccdp+15, 0x1.3fdcae147ae14p+14, 0x1.95922d0e56042p+10,
        -0x1.144cf9999999ap+18, 0x1.74ab51eb851ecp+14, 0x1.56e528f5c28f6p+14, 0x1.179472b020c4ap+11, -0x1.6ddf066666666p+18, 0x1.239bd70a3d70ap+14,
        0x1.61407ae147ae1p+14, 0x1.6e8eb020c49bap+11, -0x1.9c0bd9999999ap+17, 0x1.8918f5c28f5c3p+10, 0x1.6100c28f5c28fp+14, 0x1.ce74ccccccccdp+11,
        -0x1.597c8a3d70a3dp+15, -0x1.50eaccccccccdp+13, 0x1.55be0a3d70a3dp+14, 0x1.1a02a7ef9db23p+12, -0x1.211799999999ap+17, -0x1.a0710e5604189p+12,
        0x1.4564b851eb852p+14, 0x1.4e47a9fbe76c9p+12, -0x1.0f1cf0a3d70a4p+15, -0x1.dd5d333333333p+13, 0x1.30670a3d70a3dp+14, 0x1.83895810624ddp+12,
        -0x1.ad8e000000000p+13, -0x1.e23fd70a3d70ap+13, 0x1.179f3d70a3d71p+14, 0x1.b834f5c28f5c3p+12, -0x1.739ab851eb852p+15, -0x1.7bb6147ae147bp+13,
        0x1.fddbc28f5c28fp+13, 0x1.ebb0a3d70a3d7p+12, -0x1.231e147ae147bp+11, -0x1.c3c599999999ap+13, 0x1.cb24e147ae148p+13, 0x1.0ecf000000000p+13,
        -0x1.cbe25c28f5c29p+14, -0x1.536b851eb851fp+13, 0x1.99228f5c28f5cp+13, 0x1.2687b645a1cacp+13, 0x1.5ac63d70a3d71p+14, -0x1.a15947ae147aep+13,
        0x1.6870b851eb852p+13, 0x1.3cf4000000000p+13, -0x1.25478f5c28f5cp+15, -0x1.9c9228f5c28f6p+12, 0x1.3cf1851eb851fp+13, 0x1.51b87ae147ae1p+13,
        0x1.93eedd2f1a9fcp+12, -0x1.354f9db22d0e5p+13, 0x1.131a810624dd3p+13, 0x1.652d47ae147aep+13, -0x1.728f1eb851eb8p+13, -0x1.9bb410624dd2fp+12,
        0x1.d6b6ccccccccdp+12, 0x1.76baa3d70a3d7p+13, -0x1.5d1cb851eb852p+12, -0x1.8a60dd2f1a9fcp+12, 0x1.8f12353f7ced9p+12, 0x1.869d47ae147aep+13,
        -0x1.5659ae147ae14p+13, -0x1.2ef810624dd2fp+12, 0x1.4c740c49ba5e3p+12, 0x1.94ac3d70a3d71p+13, -0x1.c012b851eb852p+13, -0x1.e8508b4395810p+11,
        0x1.0e2f99999999ap+12, 0x1.a0eb5c28f5c29p+13, -0x1.f37e45a1cac08p+11, -0x1.0b81fbe76c8b4p+12, 0x1.a2d6353f7ced9p+11, 0x1.ab3a28f5c28f6p+13,
        -0x1.a3f7f5c28f5c3p+14, -0x1.05970a3d70a3dp+10, 0x1.37a4d4fdf3b64p+11, 0x1.b36770a3d70a4p+13, -0x1.e1c5147ae147bp+14, -0x1.995809d495183p+8,
        0x1.8e84ccccccccdp+10, 0x1.b9b63d70a3d71p+13, -0x1.30cf28f5c28f6p+14, -0x1.187e74299d884p+6, 0x1.3a125119ce076p+9, 0x1.bd8fae147ae14p+13,
    },
    {
        0x1.a76921f7c0000p+43, -0x1.0b9eaa0000000p+24, 0x1.4101d1eb851ecp+15, 0x1.94be353f7ced9p+10, -0x1.424dc18f00000p+40, 0x1.5b91260000000p+28,
        0x1.a199fae147ae1p+15, 0x1.94efef9db22d1p+10, -0x1.a32ff45a00000p+35, 0x1.0efffa0000000p+25, 0x1.3c2c266666666p+16, 0x1.9744bc6a7ef9ep+10,
        0x1.bc87f51000000p+31, -0x1.88cf280000000p+21, 0x1.5055deb851eb8p+16, 0x1.9e5ab020c49bap+10, -0x1.3fbaf3c000000p+30, 0x1.35b9900000000p+21,
        0x1.5213deb851eb8p+16, 0x1.abff6c8b43958p+10, 0x1.eeac798000000p+29, -0x1.c1bea00000000p+20, 0x1.558b851eb851fp+16, 0x1.c30f8d4fdf3b6p+10,
        -0x1.b32dcf8000000p+27, 0x1.9d1d200000000p+20, 0x1.5ce2333333333p+16, 0x1.e5379db22d0e5p+10, 0x1.4e50740000000p+25, 0x1.c640c66666666p+18,
        0x1.6d0287ae147aep+16, 0x1.0bc395810624ep+11, -0x1.6b188f0000000p+25, 0x1.8ea0700000000p+19, 0x1.7bf459999999ap+16, 0x1.2e6b7ced91687p+11,
        -0x1.15dec40000000p+24, 0x1.e4caf9999999ap+18, 0x1.8c02333333333p+16, 0x1.5d0449ba5e354p+11, -0x1.695f7c0000000p+24, 0x1.a36b8cccccccdp+18,
        0x1.997819999999ap+16, 0x1.9956353f7ced9p+11, -0x1.282d2c0000000p+24, 0x1.0de4133333333p+18, 0x1.a39419999999ap+16, 0x1.e54bef9db22d1p+11,
        -0x1.e553480000000p+23, 0x1.0dd80cccccccdp+17, 0x1.a7b399999999ap+16, 0x1.21029374bc6a8p+12, -0x1.021fce0000000p+24, 0x1.a66c2e147ae14p+15,
        0x1.a43f4cccccccdp+16, 0x1.57db2b020c49cp+12, -0x1.27c72a0000000p+23, -0x1.e4f499999999ap+16, 0x1.969ae66666666p+16, 0x1.96abc6a7ef9dbp+12,
        -0x1.2731040000000p+22, -0x1.b6de8cccccccdp+17, 0x1.7e9e30a3d70a4p+16, 0x1.dbbc7ae147ae1p+12, -0x1.6367780000000p+22, -0x1.94ba400000000p+17,
        0x1.600b9c28f5c29p+16, 0x1.12894189374bcp+13, -0x1.e1e6ecccccccdp+18, -0x1.2076d9999999ap+18, 0x1.3bb628f5c28f6p+16, 0x1.38683d70a3d71p+13,
        -0x1.e181100000000p+20, -0x1.aa13f33333333p+17, 0x1.15b3d9999999ap+16, 0x1.5e0a51eb851ecp+13, -0x1.1a56ecccccccdp+18, -0x1.b588666666666p+17,
        0x1.e0930f5c28f5cp+15, 0x1.82e43d70a3d71p+13, -0x1.e4fe19999999ap+18, -0x1.577359999999ap+17, 0x1.991bd70a3d70ap+15, 0x1.a5ec51eb851ecp+13,
        0x1.409a59999999ap+17, -0x1.35b5000000000p+17, 0x1.57e27ae147ae1p+15, 0x1.c6bd0a3d70a3dp+13, 0x1.39dbbae147ae1p+16, -0x1.d640333333333p+16,
        0x1.1ed88f5c28f5cp+15, 0x1.e4dd0a3d70a3dp+13, -0x1.8d3af5c28f5c3p+13, -0x1.62e451eb851ecp+16, 0x1.ddc4ccccccccdp+14, 0x1.002fae147ae14p+14,
        0x1.2ab1ae147ae14p+15, -0x1.1c7a59999999ap+16, 0x1.8c30333333333p+14, 0x1.0cab851eb851fp+14, 0x1.3bc647ae147aep+15, -0x1.b946dc28f5c29p+15,
        0x1.47430a3d70a3dp+14, 0x1.17e4147ae147bp+14, 0x1.72d728f5c28f6p+16, -0x1.642f800000000p+15, 0x1.0e0ae147ae148p+14, 0x1.21ec47ae147aep+14,
        -0x1.9215b851eb852p+15, -0x1.c0c40a3d70a3dp+14, 0x1.c0550a3d70a3dp+13, 0x1.2adcb851eb852p+14, 0x1.1c2b947ae147bp+16, -0x1.c021a3d70a3d7p+14,
        0x1.72bdc28f5c28fp+13, 0x1.32e5333333333p+14, -0x1.6358e147ae148p+13, -0x1.11d73d70a3d71p+14, 0x1.3379b645a1cacp+13, 0x1.39f9d70a3d70ap+14,
        -0x1.3b25c28f5c28fp+13, -0x1.bc8e147ae147bp+13, 0x1.000410624dd2fp+13, 0x1.40530a3d70a3dp+14, 0x1.8917851eb851fp+14, -0x1.9d8cccccccccdp+13,
        0x1.a61a83126e979p+12, 0x1.45f370a3d70a4p+14, 0x1.ef1ee147ae148p+13, -0x1.25ab89374bc6ap+13, 0x1.5da31a9fbe76dp+12, 0x1.4adff5c28f5c3p+14,
        -0x1.35bceb851eb85p+14, -0x1.3e2e3d70a3d71p+12, 0x1.26554bc6a7efap+12, 0x1.4f407ae147ae1p+14, 0x1.1e457ef9db22dp+13, -0x1.8f04560418937p+12,
        0x1.e9c1a9fbe76c9p+11, 0x1.5331ae147ae14p+14, 0x1.9578b020c49bap+12, -0x1.218d810624dd3p+12, 0x1.94867ef9db22dp+11, 0x1.569e333333333p+14,
        -0x1.e724000000000p+13, -0x1.f65fef9db22d1p+10, 0x1.535f439581062p+11, 0x1.59a25c28f5c29p+14, 0x1.7b8d70a3d70a4p+13, -0x1.fbfee147ae148p+11,
        0x1.150224dd2f1aap+11, 0x1.5c540a3d70a3dp+14, -0x1.255ced916872bp+13, -0x1.1fdec8b439581p+10, 0x1.c66b020c49ba6p+10, 0x1.5e9570a3d70a4p+14,
        0x1.8360000000000p+10, -0x1.05c32b020c49cp+11, 0x1.70e9374bc6a7fp+10, 0x1.6096ccccccccdp+14, -0x1.1b33a1cac0831p+12, -0x1.02a77ced91687p+10,
        0x1.23fda1cac0831p+10, 0x1.623fccccccccdp+14, -0x1.6f0b126e978d5p+11, -0x1.0323645a1cac1p+10, 0x1.bf4f525460aa6p+9, 0x1.63a33d70a3d71p+14,
        -0x1.37f84189374bcp+12, -0x1.24632617c1bdap+9, 0x1.400b851eb851fp+9, 0x1.64b8ccccccccdp+14, -0x1.0f72f5c28f5c3p+13, -0x1.073e89a88ace2p+3,
        0x1.902d1b71758e2p+8, 0x1.658347ae147aep+14, -0x1.0ba9ba5e353f8p+12, -0x1.16a6c764adff8p+6, 0x1.2a06e978d4fdfp+7, 0x1.65ff0a3d70a3dp+14,
        -0x1.2c725aebb0000p+46, 0x1.d84bef4000000p+29, 0x1.017a4cccccccdp+17, 0x1.8364ea4a8c155p+9, 0x1.e0406a2440000p+40, -0x1.c87901c000000p+28,
        0x1.68c470a3d70a4p+16, 0x1.8477525460aa6p+9, -0x1.07a9d35c00000p+35, 0x1.5091180000000p+24, 0x1.057e0f5c28f5cp+16, 0x1.885d94af4f0d8p+9,
        0x1.e3d488e000000p+31, -0x1.924c780000000p+21, 0x1.11723ae147ae1p+16, 0x1.93e3a92a30553p+9, -0x1.3055060000000p+24, 0x1.59e1000000000p+20,
        0x1.145f5eb851eb8p+16, 0x1.aa11b71758e22p+9, -0x1.c4e83d0000000p+26, 0x1.3967000000000p+20, 0x1.1fc099999999ap+16, 0x1.d009e1b089a02p+9,
        0x1.e495a98000000p+27, 0x1.8bdc59999999ap+17, 0x1.2c0f7ae147ae1p+16, 0x1.05952f1a9fbe7p+10, -0x1.097ecc0000000p+27, 0x1.8182e00000000p+20,
        0x1.3dcbc28f5c28fp+16, 0x1.308883126e979p+10, 0x1.82246c0000000p+24, 0x1.2118f9999999ap+19, 0x1.53e4000000000p+16, 0x1.6e46353f7ced9p+10,
        -0x1.f02a340000000p+24, 0x1.aa2e733333333p+19, 0x1.6957ae147ae14p+16, 0x1.c20bc6a7ef9dbp+10, -0x1.4bce620000000p+25, 0x1.7aa579999999ap+19,
        0x1.80e18f5c28f5cp+16, 0x1.19015810624ddp+11, -0x1.32fd880000000p+24, 0x1.7fe0a00000000p+18, 0x1.92db333333333p+16, 0x1.616c83126e979p+11,
        -0x1.12a0920000000p+24, 0x1.ed32c00000000p+17, 0x1.9cd4ccccccccdp+16, 0x1.bb23e76c8b439p+11, -0x1.e091b40000000p+23, 0x1.bd20800000000p+16,
        0x1.9efeb33333333p+16, 0x1.136876c8b4396p+12, -0x1.6fc5d80000000p+23, -0x1.d2265c28f5c29p+14, 0x1.96fb800000000p+16, 0x1.51d316872b021p+12,
        -0x1.98cd500000000p+22, -0x1.4722333333333p+17, 0x1.83bd1eb851eb8p+16, 0x1.97768b4395810p+12, -0x1.0b99640000000p+22, -0x1.ace1ccccccccdp+17,
        0x1.675a000000000p+16, 0x1.e22578d4fdf3bp+12, -0x1.c69b800000000p+20, -0x1.f046666666666p+17, 0x1.4500333333333p+16, 0x1.17d0f9db22d0ep+13,
        -0x1.d1f7000000000p+20, -0x1.b164c00000000p+17, 0x1.2013dc28f5c29p+16, 0x1.3ec7c28f5c28fp+13, -0x1.420b8cccccccdp+19, -0x1.abf04cccccccdp+17,
        0x1.f4c18a3d70a3dp+15, 0x1.65135c28f5c29p+13, 0x1.1107d9999999ap+19, -0x1.9371400000000p+17, 0x1.ab70fae147ae1p+15, 0x1.89aa8f5c28f5cp+13,
        -0x1.8b2f29999999ap+19, -0x1.edf8666666666p+16, 0x1.6b7a147ae147bp+15, 0x1.abf5eb851eb85p+13, 0x1.49ca59999999ap+17, -0x1.048e0cccccccdp+17,
        0x1.3164800000000p+15, 0x1.cc1e000000000p+13, 0x1.d89b733333333p+17, -0x1.985e333333333p+16, 0x1.fb0d851eb851fp+14, 0x1.e956f5c28f5c3p+13,
        -0x1.e08cccccccccdp+16, -0x1.09cd2b851eb85p+16, 0x1.a6fe28f5c28f6p+14, 0x1.01e8851eb851fp+14, 0x1.b82899999999ap+16, -0x1.ec35000000000p+15,
        0x1.5f6b70a3d70a4p+14, 0x1.0df53d70a3d71p+14, -0x1.1705e8f5c28f6p+16, -0x1.41c47ae147ae1p+15, 0x1.232e1eb851eb8p+14, 0x1.18baeb851eb85p+14,
        0x1.47444cccccccdp+17, -0x1.4d634cccccccdp+15, 0x1.e0088f5c28f5cp+13, 0x1.226747ae147aep+14, -0x1.faab3d70a3d71p+15, -0x1.49c85c28f5c29p+14,
        0x1.8fbf5c28f5c29p+13, 0x1.2aed7ae147ae1p+14, 0x1.9c1e666666666p+14, -0x1.59a9666666666p+14, 0x1.4d9a666666666p+13, 0x1.32aac28f5c28fp+14,
        0x1.f2dc000000000p+12, -0x1.f695c28f5c28fp+13, 0x1.1461ccccccccdp+13, 0x1.3983000000000p+14, 0x1.247c5c28f5c29p+14, -0x1.9b37d70a3d70ap+13,
        0x1.cb82560418937p+12, 0x1.3f97ae147ae14p+14, -0x1.1f93000000000p+14, -0x1.f783ba5e353f8p+12, 0x1.805795810624ep+12, 0x1.44fc5c28f5c29p+14,
        0x1.31c98f5c28f5cp+14, -0x1.1b9f560418937p+13, 0x1.3f08a7ef9db23p+12, 0x1.49cfe147ae148p+14, -0x1.0ac1dd2f1a9fcp+13, -0x1.376ec49ba5e35p+12,
        0x1.098c9ba5e353fp+12, 0x1.4e05f5c28f5c3p+14, 0x1.b566666666666p+11, -0x1.39c85e353f7cfp+12, 0x1.ba49604189375p+11, 0x1.51c8a3d70a3d7p+14,
        -0x1.f436560418937p+10, -0x1.b7021cac08312p+11, 0x1.6e0e560418937p+11, 0x1.5511a3d70a3d7p+14, 0x1.c6d170a3d70a4p+11, -0x1.980b95810624ep+11,
        0x1.2dffced916873p+11, 0x1.57f3666666666p+14, -0x1.3d448f5c28f5cp+13, -0x1.633e872b020c5p+10, 0x1.f3bac083126e9p+10, 0x1.5a72c28f5c28fp+14,
        0x1.1335645a1cac1p+12, -0x1.43cc4189374bcp+11, 0x1.9085810624dd3p+10, 0x1.5ca4000000000p+14, -0x1.ec3dfbe76c8b4p+12, -0x1.8e913a92a3055p+9,
        0x1.3d83c6a7ef9dbp+10, 0x1.5e6ee147ae148p+14, 0x1.079851eb851ecp+11, -0x1.a58bc6a7ef9dbp+10, 0x1.e266f34d6a162p+9, 0x1.5ff3a3d70a3d7p+14,
        -0x1.1a0074bc6a7f0p+13, -0x1.c08395810624ep+6, 0x1.654f93dd97f63p+9, 0x1.611bd70a3d70ap+14, -0x1.510cccccccccdp+13, 0x1.ad9ed288ce704p+5,
        0x1.c972ca57a786cp+8, 0x1.6205851eb851fp+14, -0x1.030d8d4fdf3b6p+12, -0x1.0e598c7e28241p+7, 0x1.3c31d14e3bcd3p+7, 0x1.6292333333333p+14,
        -0x1.cd5856b180000p+42, 0x1.2f6ce28000000p+26, 0x1.5338a8f5c28f6p+15, 0x1.cd53eab367a10p+7, 0x1.a6cfe39f00000p+37, -0x1.ef92d10000000p+25,
        0x1.31727ae147ae1p+15, 0x1.ceca71de69ad4p+7, 0x1.ec2f2f0400000p+34, -0x1.d9a5700000000p+23, 0x1.047147ae147aep+15, 0x1.d721d7dbf4880p+7,
        -0x1.1d33eeb000000p+32, 0x1.cc51180000000p+22, 0x1.080ec28f5c28fp+15, 0x1.ebf5c28f5c28fp+7, 0x1.589d1e4000000p+28, 0x1.5850533333333p+19,
        0x1.2598ccccccccdp+15, 0x1.0d5d1b71758e2p+8, 0x1.7fc8318000000p+27, 0x1.b9c5f9999999ap+19, 0x1.3a8beb851eb85p+15, 0x1.361460aa64c30p+8,
        -0x1.ef7c6a0000000p+24, 0x1.641c000000000p+20, 0x1.5c53800000000p+15, 0x1.783d35a858794p+8, 0x1.0bbb740000000p+25, 0x1.14ae400000000p+20,
        0x1.8a92a3d70a3d7p+15, 0x1.e07f0d844d014p+8, -0x1.e66a080000000p+25, 0x1.7ba2a00000000p+20, 0x1.c5236b851eb85p+15, 0x1.3f0e83e425aeep+9,
        -0x1.b96d820000000p+24, 0x1.244f800000000p+20, 0x1.058eae147ae14p+16, 0x1.b4bf7318fc505p+9, -0x1.8a0e4d0000000p+25, 0x1.2858600000000p+20,
        0x1.29db0a3d70a3dp+16, 0x1.2e5e04189374cp+10, -0x1.a20a700000000p+24, 0x1.8322600000000p+19, 0x1.4c4230a3d70a4p+16, 0x1.a29d4fdf3b646p+10,
        -0x1.a955500000000p+24, 0x1.310f9cccccccdp+19, 0x1.679ca66666666p+16, 0x1.1d9cb43958106p+11, -0x1.1d7eae0000000p+24, 0x1.4a67333333333p+18,
        0x1.79b8e147ae148p+16, 0x1.7de8a3d70a3d7p+11, -0x1.a50d740000000p+23, 0x1.0b6c400000000p+17, 0x1.7f26c7ae147aep+16, 0x1.f1adba5e353f8p+11,
        -0x1.09a10e0000000p+23, -0x1.170ceb851eb85p+15, 0x1.77a859999999ap+16, 0x1.3b6c4dd2f1aa0p+12, -0x1.fb3c400000000p+21, -0x1.34f8733333333p+17,
        0x1.646f000000000p+16, 0x1.84bc45a1cac08p+12, -0x1.f512180000000p+21, -0x1.4760d9999999ap+17, 0x1.495eca3d70a3dp+16, 0x1.d25d7ced91687p+12,
        -0x1.34e4e00000000p+20, -0x1.b37559999999ap+17, 0x1.288dccccccccdp+16, 0x1.11199ba5e353fp+13, -0x1.bb86e33333333p+19, -0x1.8719e66666666p+17,
        0x1.05122b851eb85p+16, 0x1.38b2666666666p+13, -0x1.00a0f66666666p+19, -0x1.5c678cccccccdp+17, 0x1.c45e28f5c28f6p+15, 0x1.5f23851eb851fp+13,
        0x1.e79bf33333333p+18, -0x1.4fe9f33333333p+17, 0x1.81f6333333333p+15, 0x1.83ab1eb851eb8p+13, -0x1.6d9a500000000p+19, -0x1.8465bae147ae1p+16,
        0x1.486699999999ap+15, 0x1.a5b88f5c28f5cp+13, 0x1.8484f33333333p+18, -0x1.d32dccccccccdp+16, 0x1.13b0800000000p+15, 0x1.c590f5c28f5c3p+13,
        -0x1.3fe03d70a3d71p+14, -0x1.2a23e8f5c28f6p+16, 0x1.cbd751eb851ecp+14, 0x1.e24e147ae147bp+13, 0x1.e0cd28f5c28f6p+15, -0x1.efce570a3d70ap+15,
        0x1.80de8f5c28f5cp+14, 0x1.fc8a000000000p+13, -0x1.bf77eb851eb85p+14, -0x1.67dcf5c28f5c3p+15, 0x1.416f333333333p+14, 0x1.0a20c28f5c28fp+14,
        0x1.2098fd70a3d71p+16, -0x1.3f30f5c28f5c3p+15, 0x1.0b61eb851eb85p+14, 0x1.14d4eb851eb85p+14, -0x1.4286851eb851fp+14, -0x1.a7d63d70a3d71p+14,
        0x1.bd7c51eb851ecp+13, 0x1.1e61d70a3d70ap+14, 0x1.040ee147ae148p+15, -0x1.7c4ee147ae148p+14, 0x1.72da000000000p+13, 0x1.26f7a3d70a3d7p+14,
        0x1.39223d70a3d71p+13, -0x1.1218e147ae148p+14, 0x1.34b4a3d70a3d7p+13, 0x1.2e970a3d70a3dp+14, 0x1.167dd4fdf3b64p+13, -0x1.ad7d851eb851fp+13,
        0x1.0221c6a7ef9dbp+13, 0x1.356628f5c28f6p+14, -0x1.45db851eb851fp+14, -0x1.1eedc28f5c28fp+13, 0x1.b080ed916872bp+12, 0x1.3b79c28f5c28fp+14,
        0x1.c7530a3d70a3dp+14, -0x1.4e9beb851eb85p+13, 0x1.6623a1cac0831p+12, 0x1.40e6a3d70a3d7p+14, -0x1.94130a3d70a3dp+13, -0x1.436f74bc6a7f0p+12,
        0x1.2adcc49ba5e35p+12, 0x1.459f7ae147ae1p+14, 0x1.4653b645a1cacp+12, -0x1.659ee147ae148p+12, 0x1.f3b6b020c49bap+11, 0x1.49de666666666p+14,
        0x1.23243126e978dp+11, -0x1.07135c28f5c29p+12, 0x1.9ecc28f5c28f6p+11, 0x1.4d9528f5c28f6p+14, -0x1.5e30000000000p+13, -0x1.226d3f7ced917p+11,
        0x1.5a70ccccccccdp+11, 0x1.50dad70a3d70ap+14, 0x1.fdb74bc6a7efap+11, -0x1.a29989374bc6ap+11, 0x1.19f89374bc6a8p+11, 0x1.53beae147ae14p+14,
        -0x1.12d7e76c8b439p+12, -0x1.bd55c28f5c28fp+10, 0x1.c58f4bc6a7efap+10, 0x1.562b000000000p+14, -0x1.28721cac08312p+11, -0x1.a3c989374bc6ap+10,
        0x1.6837ae147ae14p+10, 0x1.583ceb851eb85p+14, -0x1.b6ab645a1cac1p+11, -0x1.2ed051eb851ecp+10, 0x1.1433333333333p+10, 0x1.59efb851eb852p+14,
        -0x1.901578d4fdf3bp+12, -0x1.4c2913404ea4bp+9, 0x1.92c189374bc6ap+9, 0x1.5b48f5c28f5c3p+14, -0x1.1d082d0e56042p+13, -0x1.67b381d7dbf48p+7,
        0x1.00ea71de69ad4p+9, 0x1.5c49e147ae148p+14, -0x1.7e2a6e978d4fep+12, -0x1.ca38769ec2ce4p+5, 0x1.b12f0068db8bbp+7, 0x1.5ce9eb851eb85p+14,
        0x1.b8c6602540000p+39, 0x1.4925fe0000000p+24, 0x1.227a4dd2f1aa0p+11, 0x1.f691148fd9fd3p+4, -0x1.29d8252580000p+38, 0x1.1ad8728000000p+26,
        0x1.e8e91eb851eb8p+11, 0x1.f7633eff19503p+4, 0x1.1a6cef1000000p+33, -0x1.1131040000000p+22, 0x1.e9bc51eb851ecp+12, 0x1.039c725c3dee8p+5,
        -0x1.a9c43d8000000p+29, 0x1.cb64200000000p+20, 0x1.f117916872b02p+12, 0x1.16f6e82949a56p+5, 0x1.2e7e480000000p+28, 0x1.0159f9999999ap+18,
        0x1.218083126e979p+13, 0x1.43d104d551d69p+5, -0x1.be405a0000000p+25, 0x1.db3c6cccccccdp+19, 0x1.53b30a3d70a3dp+13, 0x1.9707064ece9a3p+5,
        0x1.3a71c38000000p+26, 0x1.26d269999999ap+19, 0x1.a5a08f5c28f5cp+13, 0x1.1865a9a804966p+6, -0x1.cebf5c0000000p+24, 0x1.1b11d00000000p+20,
        0x1.0ea38f5c28f5cp+14, 0x1.9d94467381d7ep+6, -0x1.0fbcc40000000p+25, 0x1.3185f00000000p+20, 0x1.6c20c28f5c28fp+14, 0x1.45e353f7ced91p+7,
        -0x1.071c3b0000000p+25, 0x1.3a11100000000p+20, 0x1.e70d147ae147bp+14, 0x1.09c2fec56d5d0p+8, -0x1.166f7e0000000p+25, 0x1.3d87000000000p+20,
        0x1.3fc8d1eb851ecp+15, 0x1.b3ef0d844d014p+8, -0x1.4ced650000000p+25, 0x1.37aaf00000000p+20, 0x1.97e36b851eb85p+15, 0x1.6085b8bac710dp+9,
        -0x1.b179240000000p+24, 0x1.cd803cccccccdp+19, 0x1.f07e851eb851fp+15, 0x1.1508d4fdf3b64p+10, -0x1.89f87c0000000p+24, 0x1.676a69999999ap+19,
        0x1.1e2f47ae147aep+16, 0x1.a12bc6a7ef9dbp+10, -0x1.9d55e80000000p+23, 0x1.7b3319999999ap+18, 0x1.3981e147ae148p+16, 0x1.2c693f7ced917p+11,
        -0x1.a45d980000000p+23, 0x1.f9fd266666666p+17, 0x1.47b9c28f5c28fp+16, 0x1.9d189ba5e353fp+11, -0x1.ab24ec0000000p+22, 0x1.739cae147ae14p+14,
        0x1.47f23851eb852p+16, 0x1.1091020c49ba6p+12, -0x1.705b000000000p+21, -0x1.92c6b33333333p+16, 0x1.3a4bfae147ae1p+16, 0x1.59895810624ddp+12,
        -0x1.74cbc00000000p+21, -0x1.c4c1666666666p+16, 0x1.24a94a3d70a3dp+16, 0x1.a6d52b020c49cp+12, -0x1.e7bbe00000000p+19, -0x1.4635800000000p+17,
        0x1.096a2147ae148p+16, 0x1.f66672b020c4ap+12, -0x1.85ddd00000000p+19, -0x1.299ef33333333p+17, 0x1.d671d70a3d70ap+15, 0x1.22b4a5e353f7dp+13,
        -0x1.6cca570a3d70ap+16, -0x1.23e559999999ap+17, 0x1.99d90a3d70a3dp+15, 0x1.491a7ae147ae1p+13, -0x1.947719999999ap+16, -0x1.daec99999999ap+16,
        0x1.60c3f5c28f5c3p+15, 0x1.6d96f5c28f5c3p+13, -0x1.1f68028f5c28fp+16, -0x1.863c970a3d70ap+16, 0x1.2d5c0a3d70a3dp+15, 0x1.8fdfd70a3d70ap+13,
        0x1.c0247ae147ae1p+10, -0x1.44f93d70a3d71p+16, 0x1.febc000000000p+14, 0x1.afb4666666666p+13, 0x1.2eaef0a3d70a4p+15, -0x1.07a8800000000p+16,
        0x1.ae1aa3d70a3d7p+14, 0x1.cce999999999ap+13, 0x1.4ba047ae147aep+15, -0x1.a055947ae147bp+15, 0x1.6938b851eb852p+14, 0x1.e780a3d70a3d7p+13,
        -0x1.efafe76c8b439p+12, -0x1.3742000000000p+15, 0x1.2f5c70a3d70a4p+14, 0x1.ff9bc28f5c28fp+13, 0x1.5524c51eb851fp+16, -0x1.18771eb851eb8p+15,
        0x1.fc311eb851eb8p+13, 0x1.0ab5b851eb852p+14, -0x1.2a78ee147ae14p+16, -0x1.345dd70a3d70ap+14, 0x1.ac628f5c28f5cp+13, 0x1.147eccccccccdp+14,
        0x1.f91f3d70a3d71p+15, -0x1.78fcb851eb852p+14, 0x1.665bc28f5c28fp+13, 0x1.1d66f5c28f5c3p+14, -0x1.891cb851eb852p+13, -0x1.b17ab851eb852p+13,
        0x1.2bd7020c49ba6p+13, 0x1.2543333333333p+14, -0x1.9216872b020c5p+11, -0x1.76e399999999ap+13, 0x1.f87d2b020c49cp+12, 0x1.2c5bccccccccdp+14,
        0x1.7297d70a3d70ap+13, -0x1.49b5eb851eb85p+13, 0x1.a4c5fbe76c8b4p+12, 0x1.32ae3d70a3d71p+14, -0x1.922a1cac08312p+9, -0x1.cbc7020c49ba6p+12,
        0x1.5fb7eb851eb85p+12, 0x1.38445c28f5c29p+14, -0x1.9703b645a1cacp+10, -0x1.70353f7ced917p+12, 0x1.268ae978d4fdfp+12, 0x1.3d3db851eb852p+14,
        -0x1.adf2c083126e9p+11, -0x1.2256d4fdf3b64p+12, 0x1.ea7f851eb851fp+11, 0x1.41a470a3d70a4p+14, 0x1.807d916872b02p+11, -0x1.0af322d0e5604p+12,
        0x1.945bae147ae14p+11, 0x1.458128f5c28f6p+14, -0x1.98c52f1a9fbe7p+10, -0x1.6d7ec083126e9p+11, 0x1.4ccd47ae147aep+11, 0x1.48d88f5c28f5cp+14,
        -0x1.bb22083126e98p+12, -0x1.e344189374bc7p+10, 0x1.1129db22d0e56p+11, 0x1.4bc147ae147aep+14, -0x1.1559020c49ba6p+12, -0x1.e34f8d4fdf3b6p+10,
        0x1.b1b70a3d70a3dp+10, 0x1.4e415c28f5c29p+14, -0x1.6d5fb15b573ebp+8, -0x1.d937ef9db22d1p+10, 0x1.47c54fdf3b646p+10, 0x1.504b851eb851fp+14,
        -0x1.a73d70a3d70a4p+13, -0x1.f4d16872b020cp+6, 0x1.e299758e21965p+9, 0x1.51e1851eb851fp+14, -0x1.97dc6a7ef9db2p+12, -0x1.77f7b15b573ebp+9,
        0x1.25a2bd3c36113p+9, 0x1.5319a3d70a3d7p+14, -0x1.79ef53f7ced91p+12, -0x1.1d173eab367a1p+7, 0x1.f93f487fcb924p+7, 0x1.53ca47ae147aep+14,
        0x1.65e2098780000p+39, -0x1.b5e9400000000p+21, -0x1.18b6bedfa43fep+9, 0x1.169ef5232d2bbp+1, -0x1.d74d186200000p+35, 0x1.d600780000000p+23,
        0x0.0p+0, 0x1.15bfe7e1fc090p+1, 0x1.1fe9c30000000p+29, -0x1.efddb33333333p+16, 0x1.dcd47e28240b8p+9, 0x1.243a190082060p+1,
        -0x1.d5ecaf0000000p+26, 0x1.19a6b33333333p+18, 0x1.0a34189374bc7p+10, 0x1.4d2dd377e1b8fp+1, 0x1.fe77c90000000p+26, -0x1.ea6228f5c28f6p+14,
        0x1.409810624dd2fp+10, 0x1.af08e581cf788p+1, -0x1.0ac9960000000p+23, 0x1.27e4e66666666p+18, 0x1.9f0f7ced91687p+10, 0x1.358d8665e02ebp+2,
        0x1.9b98333333333p+18, 0x1.4f21266666666p+18, 0x1.3e495810624ddp+11, 0x1.04e49b1fab96fp+3, -0x1.0b9f020000000p+23, 0x1.e20479999999ap+18,
        0x1.fadcd4fdf3b64p+11, 0x1.ec0b39192641bp+3, -0x1.43508e0000000p+24, 0x1.57e7e00000000p+19, 0x1.a3373b645a1cbp+12, 0x1.f29426fe718a8p+4,
        -0x1.2a81c60000000p+24, 0x1.a09d766666666p+19, 0x1.5a7970a3d70a4p+13, 0x1.03fcf80dc3372p+6, -0x1.1caa150000000p+25, 0x1.1554900000000p+20,
        0x1.15c847ae147aep+14, 0x1.0ad4bc6a7ef9ep+7, -0x1.d7b0620000000p+24, 0x1.11b0c00000000p+20, 0x1.a7631eb851eb8p+14, 0x1.08e703afb7e91p+8,
        -0x1.f319920000000p+24, 0x1.0e00200000000p+20, 0x1.29a228f5c28f6p+15, 0x1.ecee2eb1c432dp+8, -0x1.4fc17a0000000p+24, 0x1.a076ecccccccdp+19,
        0x1.833a800000000p+15, 0x1.abf6a4a8c154dp+9, -0x1.3712740000000p+24, 0x1.4ebaf33333333p+19, 0x1.d309851eb851fp+15, 0x1.592ab020c49bap+10,
        -0x1.54f1900000000p+23, 0x1.729b400000000p+18, 0x1.078207ae147aep+16, 0x1.04b8d4fdf3b64p+11, -0x1.2e284a0000000p+23, 0x1.ce19b33333333p+17,
        0x1.18222147ae148p+16, 0x1.722b2b020c49cp+11, -0x1.09ce700000000p+22, 0x1.dd31eb851eb85p+14, 0x1.1b26e3d70a3d7p+16, 0x1.f2d2e147ae148p+11,
        -0x1.7f63500000000p+21, -0x1.3452b33333333p+15, 0x1.121fcf5c28f5cp+16, 0x1.4093ef9db22d1p+12, -0x1.e707100000000p+20, -0x1.6191e147ae148p+16,
        0x1.012187ae147aep+16, 0x1.8c5ca7ef9db23p+12, -0x1.1b63933333333p+19, -0x1.f9a8666666666p+16, 0x1.d45bd1eb851ecp+15, 0x1.da2472b020c4ap+12,
        -0x1.9a70600000000p+19, -0x1.a84f99999999ap+16, 0x1.a1f73d70a3d71p+15, 0x1.13b23b645a1cbp+13, 0x1.c1eca66666666p+17, -0x1.f19999999999ap+16,
        0x1.6e1ff5c28f5c3p+15, 0x1.395e7ae147ae1p+13, -0x1.9092466666666p+18, -0x1.43a9a147ae148p+16, 0x1.3db59eb851eb8p+15, 0x1.5d1dae147ae14p+13,
        0x1.8b858cccccccdp+17, -0x1.667387ae147aep+16, 0x1.10e30a3d70a3dp+15, 0x1.7f00f5c28f5c3p+13, -0x1.e51b19999999ap+16, -0x1.d5e9a8f5c28f6p+15,
        0x1.d1e5a3d70a3d7p+14, 0x1.9e510a3d70a3dp+13, 0x1.2309ae147ae14p+16, -0x1.c2806b851eb85p+15, 0x1.8c1928f5c28f6p+14, 0x1.bb615c28f5c29p+13,
        -0x1.114be66666666p+15, -0x1.3ed60f5c28f5cp+15, 0x1.4f41a3d70a3d7p+14, 0x1.d5e31eb851eb8p+13, 0x1.c03e2e147ae14p+15, -0x1.2353e147ae148p+15,
        0x1.1adda3d70a3d7p+14, 0x1.ee18b851eb852p+13, 0x1.e57d1eb851eb8p+13, -0x1.a54fb851eb852p+14, 0x1.dd515c28f5c29p+13, 0x1.01f81eb851eb8p+14,
        -0x1.fe263d70a3d71p+14, -0x1.2b500a3d70a3dp+14, 0x1.946b333333333p+13, 0x1.0be11eb851eb8p+14, 0x1.3eb970a3d70a4p+14, -0x1.2694d70a3d70ap+14,
        0x1.53bbae147ae14p+13, 0x1.14dbb851eb852p+14, 0x1.1a869eb851eb8p+15, -0x1.e382a3d70a3d7p+13, 0x1.1c4d16872b021p+13, 0x1.1cd7b851eb852p+14,
        -0x1.57d31eb851eb8p+15, -0x1.b23dc28f5c28fp+12, 0x1.e32f99999999ap+12, 0x1.23fa851eb851fp+14, 0x1.8a7151eb851ecp+14, -0x1.59f6f5c28f5c3p+13,
        0x1.94fb7ced91687p+12, 0x1.2a7d47ae147aep+14, -0x1.6a5cb851eb852p+13, -0x1.65ae20c49ba5ep+12, 0x1.51bb89374bc6ap+12, 0x1.3028851eb851fp+14,
        0x1.131a7ced91687p+13, -0x1.8daf89374bc6ap+12, 0x1.19df4fdf3b646p+12, 0x1.353b333333333p+14, -0x1.e98a872b020c5p+12, -0x1.c25e7ef9db22dp+11,
        0x1.d5d08b4395810p+11, 0x1.39a8d70a3d70ap+14, -0x1.8ee86e978d4fep+12, -0x1.9689ba5e353f8p+11, 0x1.84c5916872b02p+11, 0x1.3d95eb851eb85p+14,
        0x1.15e03126e978dp+10, -0x1.a04049ba5e354p+11, 0x1.3861374bc6a7fp+11, 0x1.40f7a3d70a3d7p+14, -0x1.9f52c083126e9p+12, -0x1.d06bc6a7ef9dbp+10,
        0x1.efd6666666666p+10, 0x1.43c9d70a3d70ap+14, -0x1.d0bbcd35a8588p+8, -0x1.0968f5c28f5c3p+11, 0x1.7d2f1a9fbe76dp+10, 0x1.46251eb851eb8p+14,
        -0x1.fa14f5c28f5c3p+13, -0x1.1e755c52e72dap+6, 0x1.1bdc6a7ef9db2p+10, 0x1.47ffa3d70a3d7p+14, -0x1.6609c28f5c28fp+13, -0x1.016b18fc50481p+9,
        0x1.5d1119ce075f7p+9, 0x1.497099999999ap+14, -0x1.03efa3d70a3d7p+13, -0x1.fbfca42aed139p+4, 0x1.0c36ae7d566cfp+8, 0x1.4a43333333333p+14,
        0x1.8e90035000000p+32, -0x1.98d219999999ap+15, 0x1.682e7d566cf42p+6, 0x1.50bb33c82e827p-4, -0x1.231fb5c000000p+30, 0x1.7a88800000000p+17,
        0x1.78cef34d6a162p+6, 0x1.572a665afdd28p-4, 0x1.63ce4f0000000p+26, -0x1.0c5c6147ae148p+16, 0x1.5e8d4d4024b34p+6, 0x1.887ee4b77a2a4p-4,
        0x1.c987ad0000000p+25, -0x1.4df18f5c28f5cp+15, 0x1.229be22e5de16p+6, 0x1.ed4cef9cdb6d8p-4, -0x1.5a01080000000p+23, 0x1.e0483851eb852p+15,
        0x1.6d3ef9db22d0ep+6, 0x1.51cdbd8d94a8ap-3, 0x1.4abd99999999ap+18, 0x1.9e806b851eb85p+15, 0x1.6dfa5119ce076p+7, 0x1.43538c6f0eab9p-2,
        0x1.a94cf00000000p+21, 0x1.3bbafae147ae1p+16, 0x1.5ff0ff9724745p+8, 0x1.78244482e6cfbp-1, -0x1.f099a40000000p+22, 0x1.a313800000000p+17,
        0x1.79f6c8b439581p+9, 0x1.edd63886594afp+0, -0x1.b21c6c0000000p+23, 0x1.715eccccccccdp+18, 0x1.c1bb53f7ced91p+10, 0x1.7010b1feeb2d1p+2,
        -0x1.2531da0000000p+24, 0x1.1c0f6cccccccdp+19, 0x1.f7ef22d0e5604p+11, 0x1.1072474538ef3p+4, -0x1.7856bc0000000p+24, 0x1.8b24433333333p+19,
        0x1.0086810624dd3p+13, 0x1.74c725c3dee78p+5, -0x1.c342260000000p+24, 0x1.e7bde33333333p+19, 0x1.d5d5c28f5c28fp+13, 0x1.cccb295e9e1b1p+6,
        -0x1.bfd28a0000000p+24, 0x1.fd85400000000p+19, 0x1.7f9da3d70a3d7p+14, 0x1.fec786c22680ap+7, -0x1.73f3ba0000000p+24, 0x1.c52f59999999ap+19,
        0x1.16aa6147ae148p+15, 0x1.fa92474538ef3p+8, -0x1.13f85c0000000p+24, 0x1.620069999999ap+19, 0x1.6c9c5c28f5c29p+15, 0x1.c47da1cac0831p+9,
        -0x1.af822c0000000p+23, 0x1.0060d66666666p+19, 0x1.b5ad0f5c28f5cp+15, 0x1.70c76c8b43958p+10, -0x1.1a63060000000p+23, 0x1.270d266666666p+18,
        0x1.e8734cccccccdp+15, 0x1.162b333333333p+11, -0x1.0ec2a00000000p+22, 0x1.ab2a4cccccccdp+16, 0x1.ffebb33333333p+15, 0x1.887e0c49ba5e3p+11,
        -0x1.25d2d40000000p+22, 0x1.baea47ae147aep+15, 0x1.0072b851eb852p+16, 0x1.05bc72b020c4ap+12, -0x1.c156900000000p+20, -0x1.ef20b33333333p+15,
        0x1.ed37a8f5c28f6p+15, 0x1.4dd1126e978d5p+12, -0x1.511e49999999ap+19, -0x1.8b6199999999ap+16, 0x1.c90dbd70a3d71p+15, 0x1.9903ef9db22d1p+12,
        -0x1.6e17c66666666p+19, -0x1.6bb9ccccccccdp+16, 0x1.9f07d1eb851ecp+15, 0x1.e51004189374cp+12, -0x1.9b3259999999ap+18, -0x1.77baccccccccdp+16,
        0x1.723351eb851ecp+15, 0x1.183d439581062p+13, 0x1.5f5ed47ae147bp+16, -0x1.848cfae147ae1p+16, 0x1.4414dc28f5c29p+15, 0x1.3cb747ae147aep+13,
        -0x1.9576ccccccccdp+17, -0x1.157891eb851ecp+16, 0x1.19689eb851eb8p+15, 0x1.5f45c28f5c28fp+13, 0x1.45b6e8f5c28f6p+16, -0x1.1484ca3d70a3dp+16,
        0x1.e486666666666p+14, 0x1.7fe27ae147ae1p+13, -0x1.aaa099999999ap+14, -0x1.96a58f5c28f5cp+15, 0x1.9e8c8f5c28f5cp+14, 0x1.9e12666666666p+13,
        0x1.5015d70a3d70ap+14, -0x1.5c609eb851eb8p+15, 0x1.61c870a3d70a4p+14, 0x1.b9ff851eb851fp+13, -0x1.bcfe666666666p+13, -0x1.0b06b851eb852p+15,
        0x1.2cd251eb851ecp+14, 0x1.d394ccccccccdp+13, 0x1.cc91ae147ae14p+13, -0x1.c8143d70a3d71p+14, 0x1.fd8c51eb851ecp+13, 0x1.eaf0000000000p+13,
        0x1.f72fae147ae14p+14, -0x1.77da0a3d70a3dp+14, 0x1.ae3cf5c28f5c3p+13, 0x1.0008666666666p+14, -0x1.a374f5c28f5c3p+14, -0x1.eb0451eb851ecp+13,
        0x1.6ce570a3d70a4p+13, 0x1.0991851eb851fp+14, 0x1.e281ae147ae14p+14, -0x1.021651eb851ecp+14, 0x1.33dfa9fbe76c9p+13, 0x1.123a51eb851ecp+14,
        -0x1.0cf5f5c28f5c3p+14, -0x1.30b5d70a3d70ap+13, 0x1.041e74bc6a7f0p+13, 0x1.19f20a3d70a3dp+14, 0x1.a482f5c28f5c3p+13, -0x1.40ffc28f5c28fp+13,
        0x1.b69fdb22d0e56p+12, 0x1.20eda3d70a3d7p+14, -0x1.53d070a3d70a4p+14, -0x1.5e2f4bc6a7efap+12, 0x1.712595810624ep+12, 0x1.271e7ae147ae1p+14,
        0x1.6fda000000000p+13, -0x1.d0fda9fbe76c9p+12, 0x1.322d604189375p+12, 0x1.2cab000000000p+14, 0x1.9bfe147ae147bp+10, -0x1.2bbb26e978d50p+12,
        0x1.f928a3d70a3d7p+11, 0x1.31733d70a3d71p+14, -0x1.6d3eac083126fp+12, -0x1.92d64dd2f1aa0p+11, 0x1.a53be76c8b439p+11, 0x1.35a7f5c28f5c3p+14,
        -0x1.31ee916872b02p+13, -0x1.31d9ba5e353f8p+11, 0x1.5a98a3d70a3d7p+11, 0x1.395af5c28f5c3p+14, -0x1.5886353f7ced9p+10, -0x1.67f810624dd2fp+11,
        0x1.1155cac083127p+11, 0x1.3c8599999999ap+14, -0x1.892404189374cp+12, -0x1.af1883126e979p+10, 0x1.a1179db22d0e5p+10, 0x1.3f1551eb851ecp+14,
        -0x1.582b70a3d70a4p+13, -0x1.c6e6631f8a090p+9, 0x1.2edf7ced91687p+10, 0x1.411f3d70a3d71p+14, -0x1.5b5428f5c28f6p+13, -0x1.19fe560418937p+9,
        0x1.789beab367a10p+9, 0x1.42a03d70a3d71p+14, -0x1.0406b020c49bap+13, -0x1.1e883126e978dp+7, 0x1.438631f8a0903p+8, 0x1.4387ccccccccdp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.c170cc0000000p+23, 0x1.2f47851eb851fp+13, 0x0.0p+0, 0x0.0p+0,
        -0x1.cb58666666666p+17, 0x1.77e69ad42c3cap+7, 0x1.9e2706d506573p+0, 0x1.128852505827dp-11, 0x1.a8c3f9999999ap+19, -0x1.edc75c28f5c29p+9,
        0x1.920daa0cae643p+0, 0x1.9bcc7129b04a0p-10, -0x1.3131bcccccccdp+19, 0x1.03162d0e56042p+12, 0x1.308997c3d6840p+1, 0x1.9bcc79c0b63e1p-9,
        0x1.a293e66666666p+18, 0x1.13c0e56041893p+12, 0x1.58a7c5ac471b4p+3, 0x1.e06e9534043e8p-7, -0x1.f2e3700000000p+20, 0x1.ed68c28f5c28fp+14,
        0x1.2201e7967caeap+5, 0x1.05a9edcfa6c6dp-4, -0x1.08e8500000000p+20, 0x1.e17a28f5c28f6p+15, 0x1.506c2f837b4a2p+7, 0x1.8c3fc43b2dd37p-2,
        -0x1.98c6280000000p+22, 0x1.760b800000000p+17, 0x1.23dcbfb15b574p+9, 0x1.d25b530ced4e5p+0, -0x1.9b59780000000p+23, 0x1.80b0000000000p+18,
        0x1.e3a23d70a3d71p+10, 0x1.0170f5a1016cep+3, -0x1.0993c60000000p+24, 0x1.2239c33333333p+19, 0x1.3f94872b020c5p+12, 0x1.d6741f212d773p+4,
        -0x1.320a0e0000000p+24, 0x1.718789999999ap+19, 0x1.519947ae147aep+13, 0x1.5a9d82fd75e20p+6, -0x1.2711620000000p+24, 0x1.8a40c00000000p+19,
        0x1.2a8cae147ae14p+14, 0x1.a9b780346dc5dp+7, -0x1.255a980000000p+24, 0x1.7c27033333333p+19, 0x1.c7e0333333333p+14, 0x1.c098e8a71de6ap+8,
        -0x1.6d5c080000000p+23, 0x1.12e199999999ap+19, 0x1.32f2428f5c28fp+15, 0x1.a0a8a71de69adp+9, -0x1.2fb25a0000000p+23, 0x1.9e748cccccccdp+18,
        0x1.74ed428f5c28fp+15, 0x1.5a6624dd2f1aap+10, -0x1.9985ec0000000p+22, 0x1.e983333333333p+17, 0x1.a40e851eb851fp+15, 0x1.0847851eb851fp+11,
        -0x1.b3ece00000000p+21, 0x1.8405c00000000p+16, 0x1.baa123d70a3d7p+15, 0x1.7746e147ae148p+11, -0x1.3a42c80000000p+21, 0x1.9304c28f5c28fp+14,
        0x1.bbe00f5c28f5cp+15, 0x1.f611374bc6a7fp+11, -0x1.63ac200000000p+20, -0x1.136eeb851eb85p+15, 0x1.ac75e147ae148p+15, 0x1.40467ef9db22dp+12,
        -0x1.b47c233333333p+19, -0x1.f33d51eb851ecp+15, 0x1.905a75c28f5c3p+15, 0x1.88ce666666666p+12, -0x1.ae26000000000p+16, -0x1.55a828f5c28f6p+16,
        0x1.6c811eb851eb8p+15, 0x1.d255e76c8b439p+12, -0x1.c92c733333333p+18, -0x1.fe1cbd70a3d71p+15, 0x1.46f3666666666p+15, 0x1.0d68bc6a7ef9ep+13,
        -0x1.f9b8395810625p+11, -0x1.28bca147ae148p+16, 0x1.20dbc28f5c28fp+15, 0x1.30c226e978d50p+13, -0x1.0f0a666666666p+14, -0x1.e6da9eb851eb8p+15,
        0x1.f7d5f5c28f5c3p+14, 0x1.5256666666666p+13, -0x1.8624a66666666p+16, -0x1.7bc6051eb851fp+15, 0x1.b56c28f5c28f6p+14, 0x1.7200ccccccccdp+13,
        0x1.1bcf59999999ap+16, -0x1.790b6b851eb85p+15, 0x1.7812ae147ae14p+14, 0x1.8f9fc28f5c28fp+13, -0x1.62afeb851eb85p+13, -0x1.0ce50a3d70a3dp+15,
        0x1.424b51eb851ecp+14, 0x1.aadf0a3d70a3dp+13, 0x1.7cad4fdf3b646p+12, -0x1.c766851eb851fp+14, 0x1.142c000000000p+14, 0x1.c406666666666p+13,
        -0x1.5cbb39c0ebee0p+9, -0x1.6bfe5c28f5c29p+14, 0x1.d783851eb851fp+13, 0x1.db0ea3d70a3d7p+13, -0x1.cc40000000000p+13, -0x1.1d4a5c28f5c29p+14,
        0x1.91508f5c28f5cp+13, 0x1.f00e000000000p+13, 0x1.f51170a3d70a4p+14, -0x1.1495666666666p+14, 0x1.531e147ae147bp+13, 0x1.018ac28f5c28fp+14,
        -0x1.fc01cac083127p+10, -0x1.6870000000000p+13, 0x1.1fa749ba5e354p+13, 0x1.0a0f8f5c28f5cp+14, -0x1.cfdb28f5c28f6p+14, -0x1.e7525a1cac083p+12,
        0x1.ea58395810625p+12, 0x1.11cb8f5c28f5cp+14, 0x1.fb0e99999999ap+14, -0x1.5d13ae147ae14p+13, 0x1.9941f7ced9168p+12, 0x1.18c570a3d70a4p+14,
        -0x1.0b1a7ae147ae1p+14, -0x1.1ceb020c49ba6p+12, 0x1.58195810624ddp+12, 0x1.1ed6b851eb852p+14, -0x1.322022d0e5604p+13, -0x1.2cb1c6a7ef9dbp+12,
        0x1.219f2b020c49cp+12, 0x1.24571eb851eb8p+14, 0x1.cb4e4dd2f1aa0p+11, -0x1.408cfdf3b645ap+12, 0x1.d8571a9fbe76dp+11, 0x1.292651eb851ecp+14,
        0x1.8981e4f765fd9p+7, -0x1.c205cac083127p+11, 0x1.7e25db22d0e56p+11, 0x1.2d3b0a3d70a3dp+14, -0x1.9b9d0a3d70a3dp+13, -0x1.a3d1cac083127p+10,
        0x1.3600e56041893p+11, 0x1.30b8666666666p+14, -0x1.10e6147ae147bp+11, -0x1.466753f7ced91p+11, 0x1.ddb2d0e560419p+10, 0x1.33b170a3d70a4p+14,
        -0x1.de7c7ae147ae1p+13, -0x1.4cef212d77319p+9, 0x1.5c6bb645a1cacp+10, 0x1.360128f5c28f6p+14, -0x1.ac79c28f5c28fp+13, -0x1.29dc87fcb923ap+9,
        0x1.b23bf7ced9168p+9, 0x1.37c0b851eb852p+14, -0x1.3ff1851eb851fp+13, -0x1.541797cc39ffdp+6, 0x1.65f652bd3c361p+8, 0x1.38ca7ae147ae1p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.2b8cfbe76c8b4p+13, 0x1.aa0cccccccccdp+7,
        0x0.0p+0, 0x0.0p+0, -0x1.79f1f33333333p+17, 0x1.e7864dd2f1aa0p+11, 0x1.fe85d4c0b714dp-1, 0x1.9bcc7129b04a0p-10,
        -0x1.3eb4533333333p+19, 0x1.225099999999ap+14, 0x1.60d73eab367a1p+4, 0x1.97825809815e1p-5, -0x1.6e39500000000p+20, 0x1.d6f4f5c28f5c3p+15,
        0x1.31d3f7ced9168p+7, 0x1.f77d01b35e66cp-2, -0x1.2f9ba40000000p+22, 0x1.58a1400000000p+17, 0x1.5b28f5c28f5c3p+9, 0x1.862656abde3fcp+1,
        -0x1.08d6920000000p+23, 0x1.466b466666666p+18, 0x1.2d4fc6a7ef9dbp+11, 0x1.cf0164840e172p+3, -0x1.414d0c0000000p+23, 0x1.c9d28cccccccdp+18,
        0x1.7e17020c49ba6p+12, 0x1.99bdee78183f9p+5, -0x1.86c1700000000p+23, 0x1.1669500000000p+19, 0x1.7b9170a3d70a4p+13, 0x1.1b6ee631f8a09p+7,
        -0x1.20de6a0000000p+23, 0x1.f487266666666p+18, 0x1.3895ccccccccdp+14, 0x1.44d01a36e2eb2p+8, -0x1.180b260000000p+23, 0x1.c986f9999999ap+18,
        0x1.bb1d000000000p+14, 0x1.3d396872b020cp+9, -0x1.953acc0000000p+22, 0x1.4a69866666666p+18, 0x1.19feb851eb852p+15, 0x1.1348624dd2f1bp+10,
        -0x1.e1a2c00000000p+21, 0x1.89fed9999999ap+17, 0x1.46b13851eb852p+15, 0x1.b0dced916872bp+10, -0x1.91d0680000000p+21, 0x1.ea80666666666p+16,
        0x1.6182a8f5c28f6p+15, 0x1.3a224dd2f1aa0p+11, -0x1.42ebf00000000p+20, 0x1.88355c28f5c29p+14, 0x1.6a41666666666p+15, 0x1.ac52a7ef9db23p+11,
        -0x1.3d86600000000p+20, 0x1.93884189374bcp+10, 0x1.642228f5c28f6p+15, 0x1.150c51eb851ecp+12, -0x1.cae1400000000p+18, -0x1.410b23d70a3d7p+15,
        0x1.534fc7ae147aep+15, 0x1.581cdd2f1a9fcp+12, -0x1.daf50cccccccdp+18, -0x1.513cf0a3d70a4p+15, 0x1.3af2c7ae147aep+15, 0x1.9ce6d0e560419p+12,
        -0x1.7350f33333333p+17, -0x1.a95c99999999ap+15, 0x1.1e6223d70a3d7p+15, 0x1.e1f5916872b02p+12, 0x1.d340333333333p+15, -0x1.c2f670a3d70a4p+15,
        0x1.ff5b147ae147bp+14, 0x1.12b9b645a1cacp+13, -0x1.2417e66666666p+17, -0x1.3788f0a3d70a4p+15, 0x1.c5dc7ae147ae1p+14, 0x1.3326ae147ae14p+13,
        -0x1.dae3c28f5c28fp+15, -0x1.36a823d70a3d7p+15, 0x1.8f5a99999999ap+14, 0x1.52407ae147ae1p+13, 0x1.ac9a3d70a3d71p+15, -0x1.3024947ae147bp+15,
        0x1.5a647ae147ae1p+14, 0x1.6f7a147ae147bp+13, 0x1.65cef5c28f5c3p+13, -0x1.c4a199999999ap+14, 0x1.2bd30a3d70a3dp+14, 0x1.8a8f5c28f5c29p+13,
        -0x1.a3a1000000000p+15, -0x1.41d8eb851eb85p+14, 0x1.042ae147ae148p+14, 0x1.a3bf70a3d70a4p+13, 0x1.9de4051eb851fp+15, -0x1.729ad70a3d70ap+14,
        0x1.bebe000000000p+13, 0x1.bb1accccccccdp+13, -0x1.aa6bd1eb851ecp+15, -0x1.7d81d70a3d70ap+13, 0x1.7fbf99999999ap+13, 0x1.d04d47ae147aep+13,
        0x1.c85c1eb851eb8p+14, -0x1.fe9547ae147aep+13, 0x1.46cc3d70a3d71p+13, 0x1.e3d91eb851eb8p+13, -0x1.0440ed916872bp+11, -0x1.4823851eb851fp+13,
        0x1.14c0e147ae148p+13, 0x1.f54628f5c28f6p+13, -0x1.4d153f7ced917p+11, -0x1.0d6abc6a7ef9ep+13, 0x1.d73b53f7ced91p+12, 0x1.02868f5c28f5cp+14,
        -0x1.b6f2e147ae148p+13, -0x1.8b620c49ba5e3p+12, 0x1.8edefdf3b645ap+12, 0x1.099ec28f5c28fp+14, 0x1.4006000000000p+13, -0x1.c8099db22d0e5p+12,
        0x1.4be2978d4fdf4p+12, 0x1.0ff31eb851eb8p+14, -0x1.d814ccccccccdp+13, -0x1.baa2a7ef9db23p+11, 0x1.13b5851eb851fp+12, 0x1.157147ae147aep+14,
        0x1.db9e76c8b4396p+11, -0x1.2de045a1cac08p+12, 0x1.c24483126e979p+11, 0x1.1a4b70a3d70a4p+14, -0x1.d1e0ccccccccdp+13, -0x1.fc146a7ef9db2p+10,
        0x1.6a1fb645a1cacp+11, 0x1.1e6047ae147aep+14, -0x1.36974bc6a7efap+10, -0x1.8b12978d4fdf4p+11, 0x1.16cc189374bc7p+11, 0x1.21d85c28f5c29p+14,
        -0x1.2817851eb851fp+14, -0x1.35f315b573eabp+9, 0x1.9973126e978d5p+10, 0x1.248b28f5c28f6p+14, -0x1.0f8cf5c28f5c3p+14, -0x1.252779a6b50b1p+9,
        0x1.007b851eb851fp+10, 0x1.269bb851eb852p+14, -0x1.8c527ae147ae1p+13, -0x1.ef64840e1719fp+4, 0x1.9be32617c1bdap+8, 0x1.27d5ae147ae14p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.3b9ef1a9fbe77p+12, 0x1.c280d6f544bb2p+5, 0x0.0p+0, 0x0.0p+0,
        0x1.b379f7ced9168p+12, 0x1.29fea5f84cad5p+4, 0x1.acab240598c63p-3, 0x1.128852505827dp-11, -0x1.1e0a5c28f5c29p+16, 0x1.314224dd2f1aap+11,
        0x1.adcf1a84e6843p-1, 0x1.572a66e46e31cp-9, -0x1.36a6000000000p+18, 0x1.ad6a000000000p+13, 0x1.58e2584f4c6e7p+4, 0x1.2c4517e21eee8p-4,
        -0x1.1876b00000000p+20, 0x1.929f70a3d70a4p+15, 0x1.49df972474539p+7, 0x1.8659d487ac315p-1, -0x1.4da0880000000p+21, 0x1.f207333333333p+16,
        0x1.827c25aee6320p+9, 0x1.36dc1a47a9e2cp+2, -0x1.f45c180000000p+21, 0x1.a7a1800000000p+17, 0x1.320a560418937p+11, 0x1.530902de00d1bp+4,
        -0x1.4575640000000p+22, 0x1.23d3acccccccdp+18, 0x1.64fed4fdf3b64p+12, 0x1.10d3daf8df7a5p+6, -0x1.57fe400000000p+22, 0x1.44b7866666666p+18,
        0x1.4d6799999999ap+13, 0x1.5e3d63886594bp+7, -0x1.178aa00000000p+22, 0x1.26bd59999999ap+18, 0x1.04a470a3d70a4p+14, 0x1.7794b5dcc63f1p+8,
        -0x1.e7cbb80000000p+21, 0x1.f76c733333333p+17, 0x1.642d7ae147ae1p+14, 0x1.5caf4538ef34dp+9, -0x1.51c2180000000p+21, 0x1.62fa59999999ap+17,
        0x1.b811851eb851fp+14, 0x1.21e1fbe76c8b4p+10, -0x1.e609600000000p+20, 0x1.ce15000000000p+16, 0x1.f59ab851eb852p+14, 0x1.b8aef9db22d0ep+10,
        -0x1.3accf00000000p+20, 0x1.e37ad70a3d70ap+15, 0x1.0ceeccccccccdp+15, 0x1.37ffc6a7ef9dbp+11, -0x1.8970266666666p+19, 0x1.4d04333333333p+14,
        0x1.12c6c7ae147aep+15, 0x1.a118a3d70a3d7p+11, -0x1.aebb19999999ap+18, -0x1.960c3d70a3d71p+12, 0x1.0e8c6147ae148p+15, 0x1.0a1da5e353f7dp+12,
        -0x1.a4d6000000000p+18, -0x1.d5ad0a3d70a3dp+13, 0x1.03370a3d70a3dp+15, 0x1.46f6b43958106p+12, -0x1.0024666666666p+17, -0x1.f5af1eb851eb8p+14,
        0x1.e461333333333p+14, 0x1.85a1ba5e353f8p+12, -0x1.58fec7ae147aep+15, -0x1.0812dc28f5c29p+15, 0x1.bbaeb851eb852p+14, 0x1.c436000000000p+12,
        -0x1.24d7733333333p+17, -0x1.962e000000000p+14, 0x1.929651eb851ecp+14, 0x1.00e00624dd2f2p+13, 0x1.b055eb851eb85p+13, -0x1.fa9f99999999ap+14,
        0x1.680fd70a3d70ap+14, 0x1.1ed82f1a9fbe7p+13, -0x1.5a90ccccccccdp+14, -0x1.8d227ae147ae1p+14, 0x1.3ea428f5c28f6p+14, 0x1.3b56f5c28f5c3p+13,
        -0x1.4f92f5c28f5c3p+13, -0x1.5fae47ae147aep+14, 0x1.18c9666666666p+14, 0x1.5659ae147ae14p+13, -0x1.6fe5f3b645a1dp+11, -0x1.31350a3d70a3dp+14,
        0x1.eb908f5c28f5cp+13, 0x1.6fb3eb851eb85p+13, -0x1.5f28e147ae148p+13, -0x1.f1c23d70a3d71p+13, 0x1.ac3051eb851ecp+13, 0x1.874ef5c28f5c3p+13,
        0x1.374ff7ced9168p+11, -0x1.c0875c28f5c29p+13, 0x1.72a9d70a3d70ap+13, 0x1.9d28000000000p+13, -0x1.18765c28f5c29p+14, -0x1.495ca3d70a3d7p+13,
        0x1.3f628f5c28f5cp+13, 0x1.b12c8f5c28f5cp+13, 0x1.c0ba24dd2f1aap+12, -0x1.53290a3d70a3dp+13, 0x1.1075cac083127p+13, 0x1.c3748f5c28f5cp+13,
        0x1.aa3189374bc6ap+9, -0x1.ff61cac083127p+12, 0x1.ce37ced916873p+12, 0x1.d3d599999999ap+13, -0x1.56e8666666666p+13, -0x1.6aa87ef9db22dp+12,
        0x1.8882395810625p+12, 0x1.e28d851eb851fp+13, -0x1.0e3f1eb851eb8p+13, -0x1.48ac7ae147ae1p+12, 0x1.48e083126e979p+12, 0x1.efbc147ae147bp+13,
        -0x1.6a34b851eb852p+12, -0x1.246210624dd2fp+12, 0x1.0cf570a3d70a4p+12, 0x1.fb40a3d70a3d7p+13, -0x1.99a36872b020cp+12, -0x1.d29b333333333p+11,
        0x1.ad65e353f7ceep+11, 0x1.02873d70a3d71p+14, -0x1.d93ed4fdf3b64p+12, -0x1.6ab020c49ba5ep+11, 0x1.4c8ce56041893p+11, 0x1.0699666666666p+14,
        -0x1.40cfeb851eb85p+14, -0x1.05c24dd2f1aa0p+10, 0x1.ead570a3d70a4p+10, 0x1.09dbc28f5c28fp+14, -0x1.5568000000000p+14, -0x1.1d7ebb98c7e28p+9,
        0x1.33903126e978dp+10, 0x1.0c51e147ae148p+14, -0x1.e4eaa3d70a3d7p+13, -0x1.8963736cdf267p+2, 0x1.eac460aa64c30p+8, 0x1.0dcba3d70a3d7p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.684902de00d1bp+9, 0x1.4321a0cf1800ap+4,
        0x0.0p+0, 0x0.0p+0, 0x1.1a6d73eab367ap+9, 0x1.52342c3c9eeccp+6, 0x1.47dbbed81783bp-3, 0x1.128852505827dp-11,
        -0x1.4243e147ae148p+14, 0x1.50fb439581062p+10, 0x1.658cf398e9707p+0, 0x1.797b70529237fp-8, -0x1.6b8aa66666666p+17, 0x1.2392872b020c5p+13,
        0x1.325b37c99ae92p+4, 0x1.820fb224aada3p-4, -0x1.bd1d133333333p+18, 0x1.b99a147ae147bp+14, 0x1.22e872b020c4ap+7, 0x1.e58694da17383p-1,
        -0x1.df6f600000000p+19, 0x1.fbb9b851eb852p+15, 0x1.2b4083126e979p+9, 0x1.52682730c6717p+2, -0x1.a0dae00000000p+20, 0x1.bdf1e66666666p+16,
        0x1.b7bb126e978d5p+10, 0x1.4e134acaff6d3p+4, -0x1.f139500000000p+20, 0x1.2438f33333333p+17, 0x1.eed09374bc6a8p+11, 0x1.fc32617c1bda5p+5,
        -0x1.eb5ca00000000p+20, 0x1.3fd7333333333p+17, 0x1.bfd92b020c49cp+12, 0x1.375e69ad42c3dp+7, -0x1.dc3ba00000000p+20, 0x1.3be6333333333p+17,
        0x1.59fb1eb851eb8p+13, 0x1.42b1bda5119cep+8, -0x1.9706000000000p+20, 0x1.0efa0cccccccdp+17, 0x1.da0f70a3d70a4p+13, 0x1.2616a4a8c154dp+9,
        -0x1.16e6f00000000p+20, 0x1.8a49000000000p+16, 0x1.26593d70a3d71p+14, 0x1.e32d70a3d70a4p+9, -0x1.8448c33333333p+19, 0x1.0f458a3d70a3dp+16,
        0x1.532747ae147aep+14, 0x1.6cb5f3b645a1dp+10, -0x1.793f1cccccccdp+19, 0x1.86fdd1eb851ecp+15, 0x1.726bd70a3d70ap+14, 0x1.0190fdf3b645ap+11,
        -0x1.1668a00000000p+18, 0x1.c5c8ccccccccdp+13, 0x1.818be147ae148p+14, 0x1.5910083126e98p+11, -0x1.2e99933333333p+18, 0x1.d0605a1cac083p+12,
        0x1.82c1147ae147bp+14, 0x1.b98049ba5e354p+11, -0x1.c904b33333333p+17, -0x1.d861fbe76c8b4p+11, 0x1.7a22851eb851fp+14, 0x1.10911a9fbe76dp+12,
        0x1.1f09b020c49bap+13, -0x1.2759ae147ae14p+14, 0x1.6760666666666p+14, 0x1.467d78d4fdf3bp+12, -0x1.53d0800000000p+17, -0x1.1781e147ae148p+13,
        0x1.50ee70a3d70a4p+14, 0x1.7cf11a9fbe76dp+12, -0x1.5d41b851eb852p+14, -0x1.2fba666666666p+14, 0x1.36cc28f5c28f6p+14, 0x1.b3c3e353f7ceep+12,
        0x1.766ae147ae148p+13, -0x1.2a3c5c28f5c29p+14, 0x1.1955a3d70a3d7p+14, 0x1.e9214fdf3b646p+12, -0x1.9cd84cccccccdp+15, -0x1.9010e147ae148p+13,
        0x1.fbe028f5c28f6p+13, 0x1.0e4bed916872bp+13, 0x1.f00153f7ced91p+12, -0x1.f0edc28f5c28fp+13, 0x1.c5c4e147ae148p+13, 0x1.271520c49ba5ep+13,
        -0x1.100470a3d70a4p+15, -0x1.507c8f5c28f5cp+13, 0x1.91b2b851eb852p+13, 0x1.3e6d851eb851fp+13, 0x1.a0fba3d70a3d7p+14, -0x1.b4d90a3d70a3dp+13,
        0x1.5fa4a3d70a3d7p+13, 0x1.546570a3d70a4p+13, -0x1.51636b851eb85p+15, -0x1.86da10624dd2fp+12, 0x1.335778d4fdf3bp+13, 0x1.6894ccccccccdp+13,
        0x1.575ae147ae148p+13, -0x1.45bbd70a3d70ap+13, 0x1.08ab439581062p+13, 0x1.7b68a3d70a3d7p+13, -0x1.e5074538ef34dp+7, -0x1.c9132f1a9fbe7p+12,
        0x1.c158978d4fdf4p+12, 0x1.8c35d70a3d70ap+13, -0x1.3b3770a3d70a4p+14, -0x1.1860f9db22d0ep+12, 0x1.7e9f6c8b43958p+12, 0x1.9b56a3d70a3d7p+13,
        -0x1.76060c49ba5e3p+11, -0x1.64d7e353f7ceep+12, 0x1.3d68d916872b0p+12, 0x1.a8e55c28f5c29p+13, -0x1.2e11fdf3b645ap+13, -0x1.f26d78d4fdf3bp+11,
        0x1.002b4fdf3b646p+12, 0x1.b47dae147ae14p+13, -0x1.1b5328f5c28f6p+14, -0x1.42167ef9db22dp+11, 0x1.91b1d2f1a9fbep+11, 0x1.be46666666666p+13,
        -0x1.624428f5c28f6p+13, -0x1.60f570a3d70a4p+11, 0x1.22604189374bcp+11, 0x1.c62e28f5c28f6p+13, -0x1.244fbd70a3d71p+15, 0x1.60dd6d5cfaacep+9,
        0x1.76ae24dd2f1aap+10, 0x1.cbe71eb851eb8p+13, -0x1.ef151eb851eb8p+13, -0x1.35cd9e83e425bp+8, 0x1.18f5532617c1cp+9, 0x1.cf9a000000000p+13,
    },
    {
        -0x1.430c53b8d0000p+45, 0x1.c2d3d74000000p+28, 0x1.2b36000000000p+17, 0x1.5cb2b851eb852p+11, 0x1.727d4b8200000p+40, -0x1.65e83e4000000p+28,
        0x1.fb7ab33333333p+16, 0x1.5d0472b020c4ap+11, -0x1.c53dbd4800000p+33, 0x1.20d4840000000p+23, 0x1.a932b33333333p+16, 0x1.5ea4ac083126fp+11,
        0x1.2820327000000p+32, -0x1.a95a280000000p+21, 0x1.ae4c333333333p+16, 0x1.6328e56041893p+11, -0x1.c02db42000000p+30, 0x1.f338600000000p+21,
        0x1.b49e4cccccccdp+16, 0x1.6bed0624dd2f2p+11, 0x1.2ee03b0000000p+28, -0x1.8062933333333p+18, 0x1.bddb99999999ap+16, 0x1.7ae8c49ba5e35p+11,
        -0x1.dbf7a80000000p+26, 0x1.74fd99999999ap+19, 0x1.c23119999999ap+16, 0x1.91526e978d4fep+11, -0x1.a2c0280000000p+25, 0x1.4d31a66666666p+18,
        0x1.c83fccccccccdp+16, 0x1.b127645a1cac1p+11, 0x1.1e1eec8000000p+26, -0x1.0048c00000000p+18, 0x1.ca8e333333333p+16, 0x1.dbe0f5c28f5c3p+11,
        -0x1.22ec068000000p+26, 0x1.2e31b9999999ap+19, 0x1.cf2f666666666p+16, 0x1.09664dd2f1aa0p+12, -0x1.0f9aff0000000p+25, 0x1.dbd6b33333333p+16,
        0x1.d244e66666666p+16, 0x1.2c60b851eb852p+12, -0x1.be49051eb851fp+15, -0x1.dd9ff33333333p+17, 0x1.ca1e000000000p+16, 0x1.56c75c28f5c29p+12,
        -0x1.bd229c0000000p+24, 0x1.6445333333333p+14, 0x1.bd03000000000p+16, 0x1.883922d0e5604p+12, -0x1.5208740000000p+22, -0x1.3f3479999999ap+18,
        0x1.a81b99999999ap+16, 0x1.c0ea9374bc6a8p+12, -0x1.56682c0000000p+23, -0x1.d50f8cccccccdp+17, 0x1.8a424cccccccdp+16, 0x1.fecb020c49ba6p+12,
        -0x1.fb0c400000000p+20, -0x1.69f6800000000p+18, 0x1.664b7d70a3d71p+16, 0x1.205d49ba5e354p+13, -0x1.91c3e80000000p+21, -0x1.220b99999999ap+18,
        0x1.3e8bd9999999ap+16, 0x1.4213333333333p+13, -0x1.5e4a000000000p+20, -0x1.19dc4cccccccdp+18, 0x1.1637d47ae147bp+16, 0x1.63d6147ae147bp+13,
        -0x1.f63a400000000p+19, -0x1.df4ef33333333p+17, 0x1.dc8e2e147ae14p+15, 0x1.84a770a3d70a4p+13, 0x1.0c16966666666p+19, -0x1.c1788cccccccdp+17,
        0x1.911e1eb851eb8p+15, 0x1.a3d1851eb851fp+13, -0x1.4eff666666666p+18, -0x1.3074800000000p+17, 0x1.4f5f70a3d70a4p+15, 0x1.c0b970a3d70a4p+13,
        0x1.88daf1a9fbe77p+10, -0x1.0277333333333p+17, 0x1.16a17ae147ae1p+15, 0x1.db78e147ae148p+13, 0x1.7eb1b33333333p+16, -0x1.98f4000000000p+16,
        0x1.ca6e000000000p+14, 0x1.f3c1851eb851fp+13, 0x1.08a70a3d70a3dp+15, -0x1.309fe66666666p+16, 0x1.77e9ccccccccdp+14, 0x1.04c9a3d70a3d7p+14,
        0x1.4f6dbd70a3d71p+16, -0x1.e0121eb851eb8p+15, 0x1.3399c28f5c28fp+14, 0x1.0e8b0a3d70a3dp+14, 0x1.7bcd7ae147ae1p+14, -0x1.5b5570a3d70a4p+15,
        0x1.f7ba8f5c28f5cp+13, 0x1.1735147ae147bp+14, 0x1.4e2d400000000p+16, -0x1.1c9c6147ae148p+15, 0x1.9cdb47ae147aep+13, 0x1.1ee8147ae147bp+14,
        -0x1.46ef99999999ap+15, -0x1.5bb6e147ae148p+14, 0x1.54bd70a3d70a4p+13, 0x1.25b799999999ap+14, 0x1.c568e147ae148p+13, -0x1.3fe970a3d70a4p+14,
        0x1.185689374bc6ap+13, 0x1.2bcf47ae147aep+14, 0x1.c1e9147ae147bp+15, -0x1.1361851eb851fp+14, 0x1.c9f6f1a9fbe77p+12, 0x1.31267ae147ae1p+14,
        -0x1.9dbb5c28f5c29p+14, -0x1.11c14dd2f1aa0p+13, 0x1.7caeed916872bp+12, 0x1.35d3d70a3d70ap+14, 0x1.2c9d26e978d50p+13, -0x1.2585b43958106p+13,
        0x1.3c82666666666p+12, 0x1.3a0b1eb851eb8p+14, 0x1.9ff1d70a3d70ap+13, -0x1.ce514fdf3b646p+12, 0x1.05022d0e56042p+12, 0x1.3dbce147ae148p+14,
        -0x1.07723d70a3d71p+14, -0x1.de2ba5e353f7dp+11, 0x1.b3e4624dd2f1bp+11, 0x1.40fdc28f5c28fp+14, 0x1.08a61eb851eb8p+14, -0x1.5a531eb851eb8p+12,
        0x1.67166e978d4fep+11, 0x1.43e699999999ap+14, -0x1.02434fdf3b646p+13, -0x1.1d016872b020cp+11, 0x1.29e189374bc6ap+11, 0x1.4665c28f5c28fp+14,
        0x1.20e6f1a9fbe77p+12, -0x1.7277c6a7ef9dbp+11, 0x1.ef21374bc6a7fp+10, 0x1.48a31eb851eb8p+14, -0x1.5b92189374bc7p+12, -0x1.6f70c49ba5e35p+10,
        0x1.997c9ba5e353fp+10, 0x1.4a92b851eb852p+14, -0x1.10ab4d6a161e5p+9, -0x1.ad7624dd2f1aap+10, 0x1.4dfb439581062p+10, 0x1.4c478f5c28f5cp+14,
        -0x1.910395810624ep+8, -0x1.50c2b020c49bap+10, 0x1.09bc6a7ef9db2p+10, 0x1.4db7d70a3d70ap+14, 0x1.af44189374bc7p+6, -0x1.0e2f0a3d70a3dp+10,
        0x1.a2dcc63f14120p+9, 0x1.4eeb000000000p+14, -0x1.2573b645a1cacp+12, -0x1.8356f69446738p+8, 0x1.4859ad42c3c9fp+9, 0x1.4fe8666666666p+14,
        -0x1.860d2f1a9fbe7p+11, -0x1.03c8ded288ce7p+9, 0x1.dbf56d5cfaacep+8, 0x1.50b8ccccccccdp+14, -0x1.929a7ae147ae1p+12, 0x1.0f09c7ffde721p+0,
        0x1.293504816f007p+8, 0x1.514e51eb851ecp+14, -0x1.9a04bc6a7ef9ep+11, -0x1.653cce1c58256p+5, 0x1.c16703afb7e91p+6, 0x1.51aa8f5c28f5cp+14,
        -0x1.b37847dfb0000p+44, 0x1.2708200000000p+28, 0x1.f5feb33333333p+16, 0x1.56a645a1cac08p+10, 0x1.58af039f40000p+40, -0x1.28ff20c000000p+28,
        0x1.b774000000000p+16, 0x1.573020c49ba5ep+10, -0x1.c5e935c400000p+36, 0x1.fa01850000000p+25, 0x1.8e784cccccccdp+16, 0x1.5a1926e978d50p+10,
        0x1.f04d9aa800000p+33, -0x1.19f9280000000p+24, 0x1.9f01e66666666p+16, 0x1.6328c49ba5e35p+10, -0x1.b28c7ea000000p+29, 0x1.6f48800000000p+21,
        0x1.9250800000000p+16, 0x1.734cdd2f1a9fcp+10, 0x1.1c55bf0000000p+27, 0x1.2f57d33333333p+19, 0x1.9f39333333333p+16, 0x1.8ef10624dd2f2p+10,
        -0x1.a5aba80000000p+26, 0x1.1709d00000000p+20, 0x1.ab22b33333333p+16, 0x1.b9272b020c49cp+10, -0x1.3f25a80000000p+22, 0x1.1893500000000p+19,
        0x1.b87999999999ap+16, 0x1.f613f7ced9168p+10, -0x1.5b5ad00000000p+25, 0x1.3a94833333333p+19, 0x1.c508666666666p+16, 0x1.24b1c28f5c28fp+11,
        -0x1.1d8b650000000p+25, 0x1.af8c79999999ap+18, 0x1.d065333333333p+16, 0x1.5bc049ba5e354p+11, -0x1.d94d8c0000000p+24, 0x1.f876666666666p+17,
        0x1.d6f399999999ap+16, 0x1.a1e67ef9db22dp+11, -0x1.b4a5d60000000p+24, 0x1.b500000000000p+16, 0x1.d6a199999999ap+16, 0x1.f83810624dd2fp+11,
        -0x1.8809540000000p+23, -0x1.0e4f0cccccccdp+17, 0x1.cce84cccccccdp+16, 0x1.2f65374bc6a7fp+12, -0x1.16ea8a0000000p+24, -0x1.e7ef666666666p+16,
        0x1.ba5399999999ap+16, 0x1.6a067ae147ae1p+12, -0x1.caf6480000000p+21, -0x1.581e200000000p+18, 0x1.9e1499999999ap+16, 0x1.ab1af1a9fbe77p+12,
        -0x1.fc6e700000000p+22, -0x1.f759b33333333p+17, 0x1.7aec75c28f5c3p+16, 0x1.f042ccccccccdp+12, -0x1.60d4500000000p+20, -0x1.5bb2d9999999ap+18,
        0x1.52d2400000000p+16, 0x1.1c0fed916872bp+13, -0x1.edb4500000000p+20, -0x1.1820a66666666p+18, 0x1.2849cf5c28f5cp+16, 0x1.3fe7333333333p+13,
        -0x1.935b400000000p+17, -0x1.0b916cccccccdp+18, 0x1.fdae0f5c28f5cp+15, 0x1.62f399999999ap+13, -0x1.9dd3000000000p+17, -0x1.a8bcccccccccdp+17,
        0x1.b05fb33333333p+15, 0x1.84530a3d70a3dp+13, -0x1.7dc4000000000p+18, -0x1.48e9f33333333p+17, 0x1.6b9f28f5c28f6p+15, 0x1.a3a947ae147aep+13,
        0x1.26f28cccccccdp+17, -0x1.1f7b333333333p+17, 0x1.2e18947ae147bp+15, 0x1.c0aa51eb851ecp+13, 0x1.afc7e66666666p+16, -0x1.b37f99999999ap+16,
        0x1.f243d70a3d70ap+14, 0x1.dafdd70a3d70ap+13, 0x1.848b3d70a3d71p+14, -0x1.43c96147ae148p+16, 0x1.9a97851eb851fp+14, 0x1.f2c228f5c28f6p+13,
        0x1.4df019999999ap+16, -0x1.016e000000000p+16, 0x1.518e5c28f5c29p+14, 0x1.040f333333333p+14, 0x1.3ee23d70a3d71p+13, -0x1.74261eb851eb8p+15,
        0x1.157b851eb851fp+14, 0x1.0d961eb851eb8p+14, 0x1.64c0f5c28f5c3p+16, -0x1.37b3800000000p+15, 0x1.c7ebc28f5c28fp+13, 0x1.161528f5c28f6p+14,
        -0x1.cc6f051eb851fp+15, -0x1.7735333333333p+14, 0x1.78a5c28f5c28fp+13, 0x1.1d9bae147ae14p+14, 0x1.573be147ae148p+16, -0x1.94b63d70a3d71p+14,
        0x1.357e666666666p+13, 0x1.245847ae147aep+14, -0x1.55da7ae147ae1p+15, -0x1.9218147ae147bp+13, 0x1.00067ef9db22dp+13, 0x1.2a3bae147ae14p+14,
        0x1.2958428f5c28fp+15, -0x1.d2f70a3d70a3dp+13, 0x1.a70a83126e979p+12, 0x1.2f8670a3d70a4p+14, -0x1.3c0b28f5c28f6p+14, -0x1.f3c15c28f5c29p+12,
        0x1.5db1e353f7ceep+12, 0x1.3423a3d70a3d7p+14, 0x1.584b851eb851fp+15, -0x1.41687ae147ae1p+13, 0x1.206a6a7ef9db2p+12, 0x1.3840f5c28f5c3p+14,
        -0x1.15f5a3d70a3d7p+15, -0x1.3643be76c8b44p+11, 0x1.e5afd70a3d70ap+11, 0x1.3bd347ae147aep+14, 0x1.d2e028f5c28f6p+13, -0x1.7a1628f5c28f6p+12,
        0x1.94ba353f7ced9p+11, 0x1.3f1c0a3d70a3dp+14, -0x1.0675439581062p+12, -0x1.852c72b020c4ap+11, 0x1.4cdca3d70a3d7p+11, 0x1.41eb851eb851fp+14,
        0x1.7b4f126e978d5p+11, -0x1.83ff0a3d70a3dp+11, 0x1.13715810624ddp+11, 0x1.4468333333333p+14, 0x1.98729fbe76c8bp+10, -0x1.1b8872b020c4ap+11,
        0x1.c6c21cac08312p+10, 0x1.4690851eb851fp+14, -0x1.3c5b333333333p+13, -0x1.af2c5a1cac083p+9, 0x1.7ac1fbe76c8b4p+10, 0x1.48743d70a3d71p+14,
        0x1.57cef1a9fbe77p+11, -0x1.f4c26e978d4fep+10, 0x1.2d170a3d70a3dp+10, 0x1.4a1e3d70a3d71p+14, -0x1.95ab5ea43666dp-8, -0x1.28871a9fbe76dp+10,
        0x1.d36a9fbe76c8bp+9, 0x1.4b7499999999ap+14, -0x1.6addef9db22d1p+12, -0x1.7e4e00d1b7176p+8, 0x1.6ecd460aa64c3p+9, 0x1.4c8fa3d70a3d7p+14,
        -0x1.bad54fdf3b646p+11, -0x1.29685f06f6944p+9, 0x1.07a9c779a6b51p+9, 0x1.4d787ae147ae1p+14, -0x1.72e947ae147aep+12, -0x1.eb71a9fbe76c9p+6,
        0x1.4376ae7d566cfp+8, 0x1.4e1d333333333p+14, -0x1.fe9353f7ced91p+11, -0x1.fbe308787485ep+0, 0x1.01d7e90ff9724p+7, 0x1.4e80d70a3d70ap+14,
        -0x1.b1f282d660000p+41, 0x1.0ece8ce000000p+29, -0x1.fc051eb851eb8p+13, 0x1.a910b780346dcp+8, -0x1.013dab94d0000p+42, 0x1.f2d2da4000000p+29,
        0x0.0p+0, 0x1.a8ef487fcb924p+8, 0x1.efbdfb1400000p+34, -0x1.34ca5a0000000p+24, 0x1.d036800000000p+15, 0x1.b066dc5d63886p+8,
        0x1.9dc7bc0000000p+31, -0x1.25be800000000p+20, 0x1.bc4ac28f5c28fp+15, 0x1.c2dc56d5cfaadp+8, -0x1.2fe013e000000p+29, 0x1.81da180000000p+21,
        0x1.d165147ae147bp+15, 0x1.e78b089a02752p+8, 0x1.06d2404000000p+28, 0x1.019c800000000p+20, 0x1.f4d03d70a3d71p+15, 0x1.1477cb923a29cp+9,
        -0x1.e69ee70000000p+26, 0x1.e108700000000p+20, 0x1.0f48deb851eb8p+16, 0x1.489381d7dbf48p+9, 0x1.8336720000000p+25, 0x1.131ed00000000p+20,
        0x1.29d1970a3d70ap+16, 0x1.98a5b8bac710dp+9, -0x1.43971a0000000p+26, 0x1.9507700000000p+20, 0x1.48837851eb852p+16, 0x1.068e04189374cp+10,
        -0x1.e18ac90000000p+25, 0x1.33c4b00000000p+20, 0x1.6b160cccccccdp+16, 0x1.59e4dd2f1a9fcp+10, -0x1.5b4c5c0000000p+25, 0x1.b138a66666666p+19,
        0x1.88f3ccccccccdp+16, 0x1.cbb73b645a1cbp+10, -0x1.27a7760000000p+25, 0x1.274c166666666p+19, 0x1.9f2299999999ap+16, 0x1.30286a7ef9db2p+11,
        -0x1.1994b00000000p+24, 0x1.a69f19999999ap+17, 0x1.aa33666666666p+16, 0x1.8d0e4dd2f1aa0p+11, -0x1.6f64f80000000p+24, 0x1.2cac59999999ap+17,
        0x1.a9bbccccccccdp+16, 0x1.fbdd810624dd3p+11, -0x1.2c676e0000000p+23, -0x1.27fcd9999999ap+17, 0x1.9bfcccccccccdp+16, 0x1.3dc1439581062p+12,
        -0x1.753d640000000p+22, -0x1.c73b4cccccccdp+17, 0x1.8176451eb851fp+16, 0x1.838ac49ba5e35p+12, -0x1.ed4bd80000000p+21, -0x1.008419999999ap+18,
        0x1.5fc2e3d70a3d7p+16, 0x1.cd3599999999ap+12, -0x1.0dd6180000000p+21, -0x1.0959b9999999ap+18, 0x1.3977c7ae147aep+16, 0x1.0c416c8b43958p+13,
        -0x1.5fdda33333333p+19, -0x1.fe7c400000000p+17, 0x1.1156ab851eb85p+16, 0x1.31939ba5e353fp+13, -0x1.43a9c00000000p+18, -0x1.b0df0cccccccdp+17,
        0x1.d516000000000p+15, 0x1.559a8f5c28f5cp+13, -0x1.5fdbacccccccdp+18, -0x1.5abfe66666666p+17, 0x1.8df851eb851ecp+15, 0x1.77c0147ae147bp+13,
        0x1.f5a9851eb851fp+13, -0x1.27e559999999ap+17, 0x1.4dae947ae147bp+15, 0x1.979d99999999ap+13, 0x1.872b99999999ap+17, -0x1.dfea666666666p+16,
        0x1.154d000000000p+15, 0x1.b4d4000000000p+13, -0x1.51d48a3d70a3dp+16, -0x1.4ec8d9999999ap+16, 0x1.cc821eb851eb8p+14, 0x1.cf5a147ae147bp+13,
        0x1.09318cccccccdp+17, -0x1.2405a8f5c28f6p+16, 0x1.7cb37ae147ae1p+14, 0x1.e7691eb851eb8p+13, -0x1.f2be1cac08312p+11, -0x1.95cb99999999ap+15,
        0x1.3a4ed70a3d70ap+14, 0x1.fcec8f5c28f5cp+13, 0x1.447a59999999ap+16, -0x1.56b60f5c28f5cp+15, 0x1.0381e147ae148p+14, 0x1.081cb851eb852p+14,
        -0x1.479270a3d70a4p+14, -0x1.c7257ae147ae1p+14, 0x1.adb5851eb851fp+13, 0x1.10b20a3d70a3dp+14, 0x1.9e2523d70a3d7p+15, -0x1.9c5b5c28f5c29p+14,
        0x1.637e8f5c28f5cp+13, 0x1.1862147ae147bp+14, -0x1.ed6fccccccccdp+14, -0x1.f64f851eb851fp+13, 0x1.26f97ef9db22dp+13, 0x1.1f2f0a3d70a3dp+14,
        0x1.a4bae147ae148p+15, -0x1.10147ae147ae1p+14, 0x1.e785c6a7ef9dbp+12, 0x1.2544a3d70a3d7p+14, -0x1.3ae6333333333p+14, -0x1.1528c083126e9p+13,
        0x1.962cccccccccdp+12, 0x1.2a98851eb851fp+14, -0x1.12d4ac083126fp+11, -0x1.0b6ee978d4fdfp+13, 0x1.5354f5c28f5c3p+12, 0x1.2f66333333333p+14,
        0x1.552c0a3d70a3dp+14, -0x1.00922b020c49cp+13, 0x1.17aa6e978d4fep+12, 0x1.33a0f5c28f5c3p+14, -0x1.f9648f5c28f5cp+13, -0x1.c6c147ae147aep+11,
        0x1.d3c8a3d70a3d7p+11, 0x1.37523d70a3d71p+14, 0x1.83f70a3d70a3dp+13, -0x1.470c666666666p+12, 0x1.84d13f7ced917p+11, 0x1.3aa570a3d70a4p+14,
        -0x1.778a666666666p+13, -0x1.084449ba5e354p+11, 0x1.4354bc6a7ef9ep+11, 0x1.3d853d70a3d71p+14, 0x1.289fa5e353f7dp+12, -0x1.97be8f5c28f5cp+11,
        0x1.0985b22d0e560p+11, 0x1.40163d70a3d71p+14, 0x1.19fe147ae147bp+10, -0x1.0978395810625p+11, 0x1.af4189374bc6ap+10, 0x1.42427ae147ae1p+14,
        -0x1.dadc8f5c28f5cp+12, -0x1.d6dc7e28240b8p+9, 0x1.62d3c6a7ef9dbp+10, 0x1.4423851eb851fp+14, 0x1.d6ef9db22d0e5p+10, -0x1.b67cac083126fp+10,
        0x1.17bb645a1cac1p+10, 0x1.45c51eb851eb8p+14, -0x1.8b2ad916872b0p+12, -0x1.02d94467381d8p+9, 0x1.af0367a0f9097p+9, 0x1.4712e147ae148p+14,
        -0x1.9175810624dd3p+10, -0x1.d045182a9930cp+9, 0x1.35aa6b50b0f28p+9, 0x1.4823b851eb852p+14, -0x1.571cccccccccdp+13, 0x1.3d309d495182bp+8,
        0x1.93d26e978d4fep+8, 0x1.48e57ae147ae1p+14, -0x1.02df916872b02p+12, -0x1.8970a915379fbp+6, 0x1.2ceed916872b0p+7, 0x1.49668f5c28f5cp+14,
        -0x1.531efc13f0000p+44, 0x1.130abe0000000p+28, 0x1.df611eb851eb8p+14, 0x1.eb0d4fdf3b646p+5, 0x1.c6abe71300000p+38, -0x1.b60cd20000000p+26,
        0x1.36247ae147ae1p+14, 0x1.ef03760bf5d79p+5, 0x1.c8ffb30000000p+30, 0x1.db14ccccccccdp+19, 0x1.a4aa000000000p+13, 0x1.fba9057d1782dp+5,
        -0x1.3e4f4e0000000p+29, 0x1.edb1200000000p+20, 0x1.cbdb5c28f5c29p+13, 0x1.1026f69446738p+6, 0x1.2d482c8000000p+28, 0x1.22d86cccccccdp+19,
        0x1.0180f5c28f5c3p+14, 0x1.384aae297396dp+6, 0x1.1a05f30000000p+27, 0x1.b8f4d33333333p+19, 0x1.2573333333333p+14, 0x1.81b62b6ae7d56p+6,
        -0x1.0c6b280000000p+25, 0x1.607da00000000p+20, 0x1.62c60a3d70a3dp+14, 0x1.015cb923a29c7p+7, 0x1.5598fc0000000p+23, 0x1.4067a00000000p+20,
        0x1.bda4e147ae148p+14, 0x1.71e083126e979p+7, -0x1.25c83b8000000p+26, 0x1.b7c8800000000p+20, 0x1.1cc9428f5c28fp+15, 0x1.1770d844d013bp+8,
        -0x1.4780f50000000p+25, 0x1.74d4000000000p+20, 0x1.6cd06147ae148p+15, 0x1.b4f83e425aee6p+8, -0x1.c0769f0000000p+25, 0x1.79ce900000000p+20,
        0x1.c652f5c28f5c3p+15, 0x1.560762b6ae7d5p+9, -0x1.6265be0000000p+25, 0x1.2bebb00000000p+20, 0x1.11b7c28f5c28fp+16, 0x1.07d4dd2f1a9fcp+10,
        -0x1.fa5cde0000000p+24, 0x1.a3f0800000000p+19, 0x1.39e763d70a3d7p+16, 0x1.8a6010624dd2fp+10, -0x1.90939e0000000p+24, 0x1.10af5cccccccdp+19,
        0x1.56ce7d70a3d71p+16, 0x1.1b3b126e978d5p+11, -0x1.c6c1580000000p+23, 0x1.aea7733333333p+17, 0x1.6497f0a3d70a4p+16, 0x1.861f1a9fbe76dp+11,
        -0x1.1a727a0000000p+23, 0x1.6003147ae147bp+14, 0x1.62aba147ae148p+16, 0x1.018d3b645a1cbp+12, -0x1.e6e9700000000p+22, -0x1.0862147ae147bp+16,
        0x1.541abd70a3d71p+16, 0x1.472fd70a3d70ap+12, -0x1.2559e00000000p+20, -0x1.b8d999999999ap+17, 0x1.3a1d947ae147bp+16, 0x1.9197810624dd3p+12,
        -0x1.3837980000000p+21, -0x1.5398d9999999ap+17, 0x1.1aa599999999ap+16, 0x1.dd5ec8b439581p+12, -0x1.3b01f33333333p+19, -0x1.8a19c00000000p+17,
        0x1.f26928f5c28f6p+15, 0x1.1491a3d70a3d7p+13, -0x1.2a4e79999999ap+18, -0x1.5753800000000p+17, 0x1.ae8d0f5c28f5cp+15, 0x1.3930147ae147bp+13,
        0x1.0babd2f1a9fbep+12, -0x1.267c400000000p+17, 0x1.6f772e147ae14p+15, 0x1.5bee000000000p+13, -0x1.0c8f30a3d70a4p+16, -0x1.ccb2666666666p+16,
        0x1.37324cccccccdp+15, 0x1.7c61851eb851fp+13, -0x1.fee1eb851eb85p+15, -0x1.7055a8f5c28f6p+16, 0x1.05d6f5c28f5c3p+15, 0x1.9a68b851eb852p+13,
        0x1.0fa8000000000p+17, -0x1.3df5f0a3d70a4p+16, 0x1.b503333333333p+14, 0x1.b5df99999999ap+13, 0x1.c01947ae147aep+13, -0x1.c63af0a3d70a4p+15,
        0x1.6c53a3d70a3d7p+14, 0x1.ceafae147ae14p+13, 0x1.770ffae147ae1p+15, -0x1.6f2efae147ae1p+15, 0x1.2ffb70a3d70a4p+14, 0x1.e52747ae147aep+13,
        0x1.06227ae147ae1p+15, -0x1.18853d70a3d71p+15, 0x1.fb3651eb851ecp+13, 0x1.f95e7ae147ae1p+13, -0x1.735e51eb851ecp+15, -0x1.800c851eb851fp+14,
        0x1.a83fd70a3d70ap+13, 0x1.05c6e147ae148p+14, 0x1.46e37ae147ae1p+15, -0x1.7c293d70a3d71p+14, 0x1.5fda000000000p+13, 0x1.0df4851eb851fp+14,
        0x1.06ce51eb851ecp+14, -0x1.0c98c28f5c28fp+14, 0x1.235b53f7ced91p+13, 0x1.1529a3d70a3d7p+14, 0x1.a8c370a3d70a4p+13, -0x1.9c048f5c28f5cp+13,
        0x1.e6a24dd2f1aa0p+12, 0x1.1b94333333333p+14, -0x1.7e5eb851eb852p+13, -0x1.14d63d70a3d71p+13, 0x1.98c5810624dd3p+12, 0x1.214eeb851eb85p+14,
        0x1.a139cac083127p+12, -0x1.09d689374bc6ap+13, 0x1.556f47ae147aep+12, 0x1.267251eb851ecp+14, 0x1.2ede16872b021p+13, -0x1.a8a85e353f7cfp+12,
        0x1.1bef333333333p+12, 0x1.2af9333333333p+14, -0x1.99c851eb851ecp+13, -0x1.cf2e353f7ced9p+11, 0x1.dd143126e978dp+11, 0x1.2ef9d70a3d70ap+14,
        0x1.8d21810624dd3p+11, -0x1.17e6bc6a7ef9ep+12, 0x1.8bd0395810625p+11, 0x1.328f5c28f5c29p+14, 0x1.5ce9d495182aap+7, -0x1.921051eb851ecp+11,
        0x1.445428f5c28f6p+11, 0x1.35a728f5c28f6p+14, -0x1.d7df5c28f5c29p+11, -0x1.178ae147ae148p+11, 0x1.0a3189374bc6ap+11, 0x1.385628f5c28f6p+14,
        0x1.5e1a161e4f766p+9, -0x1.167189374bc6ap+11, 0x1.ae08f5c28f5c3p+10, 0x1.3aa7ccccccccdp+14, -0x1.699a147ae147bp+12, -0x1.1e390624dd2f2p+10,
        0x1.5795604189375p+10, 0x1.3c9a70a3d70a4p+14, -0x1.15c6c8b439581p+10, -0x1.65f3333333333p+10, 0x1.07cd0e5604189p+10, 0x1.3e3dae147ae14p+14,
        -0x1.25e8a5e353f7dp+13, -0x1.0afc504816f00p+8, 0x1.82da5460aa64cp+9, 0x1.3f850a3d70a3dp+14, -0x1.f118083126e98p+12, -0x1.391a2339c0ebfp+8,
        0x1.dda0902de00d2p+8, 0x1.407e28f5c28f6p+14, -0x1.7433be76c8b44p+12, -0x1.2ab46bacf7447p+1, 0x1.77b2fec56d5d0p+7, 0x1.410f51eb851ecp+14,
        0x1.5777d17c00000p+42, -0x1.d7d38a0000000p+25, -0x1.86ffc6a7ef9dbp+11, 0x1.2a62413db7f17p+2, -0x1.e1d8319f00000p+37, 0x1.af7d900000000p+25,
        0x0.0p+0, 0x1.27b0f27bb2fecp+2, 0x1.8dd9cae000000p+32, -0x1.dd1d700000000p+21, 0x1.25a7126e978d5p+11, 0x1.3f4e3ffef3908p+2,
        0x1.5bcc090000000p+27, 0x1.d87659999999ap+17, 0x1.e43f1a9fbe76dp+10, 0x1.64b93ccd0fe8bp+2, -0x1.6390600000000p+26, 0x1.11ad066666666p+19,
        0x1.34829fbe76c8bp+11, 0x1.bd1d7dbf487fdp+2, 0x1.2125810000000p+26, 0x1.e998d9999999ap+17, 0x1.a133ef9db22d1p+11, 0x1.41f7a4e7ab756p+3,
        -0x1.ebbc240000000p+23, 0x1.351ae9999999ap+19, 0x1.24b974bc6a7f0p+12, 0x1.034d6a161e4f7p+4, -0x1.a407a80000000p+23, 0x1.74eb866666666p+19,
        0x1.c37a83126e979p+12, 0x1.d531a4bdba0a5p+4, -0x1.8a39860000000p+24, 0x1.ed4ca00000000p+19, 0x1.61d8a3d70a3d7p+13, 0x1.c414317acc4f0p+5,
        -0x1.54b3970000000p+25, 0x1.3e2dd00000000p+20, 0x1.1612b851eb852p+14, 0x1.be985f06f6944p+6, -0x1.68466e0000000p+25, 0x1.56bab00000000p+20,
        0x1.a6a5851eb851fp+14, 0x1.b5589374bc6a8p+7, -0x1.46fd4c0000000p+25, 0x1.45f5600000000p+20, 0x1.2c72051eb851fp+15, 0x1.99f06f6944674p+8,
        -0x1.04c5760000000p+25, 0x1.11dba00000000p+20, 0x1.8c2a1eb851eb8p+15, 0x1.68f425aee6320p+9, -0x1.babe4e0000000p+24, 0x1.ad46433333333p+19,
        0x1.e5809eb851eb8p+15, 0x1.28c7be76c8b44p+10, -0x1.1879900000000p+24, 0x1.039e566666666p+19, 0x1.154868f5c28f6p+16, 0x1.c8bb333333333p+10,
        -0x1.7387040000000p+23, 0x1.0e45933333333p+18, 0x1.28fafae147ae1p+16, 0x1.49c8e56041893p+11, -0x1.dc51340000000p+22, 0x1.512f733333333p+16,
        0x1.2dd0d1eb851ecp+16, 0x1.c251c28f5c28fp+11, -0x1.11a46c0000000p+22, -0x1.6a740f5c28f5cp+15, 0x1.252ca147ae148p+16, 0x1.24e0560418937p+12,
        -0x1.2acfe00000000p+21, -0x1.cbbd99999999ap+16, 0x1.123f5eb851eb8p+16, 0x1.6d58147ae147bp+12, -0x1.023a200000000p+20, -0x1.24ea666666666p+17,
        0x1.f1f575c28f5c3p+15, 0x1.b7def5c28f5c3p+12, -0x1.1f00f9999999ap+19, -0x1.1b58f33333333p+17, 0x1.ba4799999999ap+15, 0x1.010c0e5604189p+13,
        -0x1.70ad4cccccccdp+18, -0x1.fb89ccccccccdp+16, 0x1.827f70a3d70a4p+15, 0x1.252be978d4fdfp+13, -0x1.71f670a3d70a4p+15, -0x1.ccb5800000000p+16,
        0x1.4ce6b851eb852p+15, 0x1.47a6f5c28f5c3p+13, -0x1.2af6a8f5c28f6p+15, -0x1.75292147ae148p+16, 0x1.1be3147ae147bp+15, 0x1.67f7333333333p+13,
        0x1.2a3a8cccccccdp+16, -0x1.3a3f99999999ap+16, 0x1.e10aa3d70a3d7p+14, 0x1.85efeb851eb85p+13, -0x1.6c708f5c28f5cp+13, -0x1.d6df0a3d70a3dp+15,
        0x1.96717ae147ae1p+14, 0x1.a17428f5c28f6p+13, -0x1.10870a3d70a3dp+15, -0x1.72f73d70a3d71p+15, 0x1.567b47ae147aep+14, 0x1.baa5c28f5c28fp+13,
        0x1.1b7b99999999ap+17, -0x1.621e666666666p+15, 0x1.1e6e333333333p+14, 0x1.d184147ae147bp+13, -0x1.8defccccccccdp+16, -0x1.6c3ceb851eb85p+14,
        0x1.e2df851eb851fp+13, 0x1.e606ccccccccdp+13, 0x1.dc00d1eb851ecp+15, -0x1.b43070a3d70a4p+14, 0x1.94d08f5c28f5cp+13, 0x1.f8ca28f5c28f6p+13,
        0x1.35d1000000000p+13, -0x1.2172eb851eb85p+14, 0x1.51db99999999ap+13, 0x1.04b53d70a3d71p+14, -0x1.3e41ae147ae14p+13, -0x1.aa74ccccccccdp+13,
        0x1.1c4e851eb851fp+13, 0x1.0c2eb851eb852p+14, 0x1.a26147ae147aep+14, -0x1.9cad5c28f5c29p+13, 0x1.dc0c083126e98p+12, 0x1.12e4f5c28f5c3p+14,
        -0x1.f28c47ae147aep+14, -0x1.9892fdf3b645ap+12, 0x1.90db26e978d50p+12, 0x1.18d91eb851eb8p+14, 0x1.f7d0ccccccccdp+14, -0x1.3932b851eb852p+13,
        0x1.4d46a7ef9db23p+12, 0x1.1e39147ae147bp+14, -0x1.17cb000000000p+14, -0x1.dd65a9fbe76c9p+11, 0x1.17113b645a1cbp+12, 0x1.22e03d70a3d71p+14,
        0x1.66db4bc6a7efap+12, -0x1.495cfdf3b645ap+12, 0x1.d3612f1a9fbe7p+11, 0x1.27178f5c28f5cp+14, -0x1.c2f2560418937p+12, -0x1.7ff3df3b645a2p+11,
        0x1.82d4395810625p+11, 0x1.2ac17ae147ae1p+14, -0x1.b5e5916872b02p+10, -0x1.80be0c49ba5e3p+11, 0x1.3cabdf3b645a2p+11, 0x1.2df9a3d70a3d7p+14,
        0x1.a50c8b4395810p+10, -0x1.532395810624ep+11, 0x1.fba6a7ef9db23p+10, 0x1.30b6eb851eb85p+14, -0x1.65f7439581062p+12, -0x1.60ec5a1cac083p+10,
        0x1.966a1cac08312p+10, 0x1.3303333333333p+14, -0x1.2c1578d4fdf3bp+12, -0x1.4915b22d0e560p+10, 0x1.3ba1374bc6a7fp+10, 0x1.34f4333333333p+14,
        -0x1.a5569ba5e353fp+12, -0x1.a6667381d7dbfp+9, 0x1.c8e1ce075f6fdp+9, 0x1.367eae147ae14p+14, -0x1.d1d2666666666p+13, 0x1.ee3c432ca57a8p+7,
        0x1.21bb5dcc63f14p+9, 0x1.37a0a3d70a3d7p+14, -0x1.40586a7ef9db2p+12, -0x1.76269ad42c3cap+7, 0x1.8f2a7ef9db22dp+7, 0x1.38550a3d70a3dp+14,
        -0x1.4e0c185c80000p+41, 0x1.402af80000000p+25, 0x1.15c84189374bcp+10, 0x1.88310c11863a4p-3, 0x1.aa90b6d000000p+32, -0x1.3c3d800000000p+20,
        0x0.0p+0, 0x1.aadae239459bfp-3, -0x1.4eaa60a000000p+30, 0x1.e66df66666666p+19, 0x0.0p+0, 0x1.9dfae50e0c324p-3,
        -0x1.396e098000000p+26, 0x1.d5ed333333333p+16, 0x1.91ad5cfaacd9fp+7, 0x1.09eaf830fea59p-2, 0x1.f41d290000000p+25, -0x1.bc052e147ae14p+15,
        0x1.fc0cccccccccdp+7, 0x1.a95e97650bf35p-2, -0x1.71ca900000000p+23, 0x1.2050c00000000p+17, 0x1.5fef0068db8bbp+8, 0x1.644a4e01eb929p-1,
        0x1.3e79bcccccccdp+19, 0x1.54bf800000000p+17, 0x1.6acd1b71758e2p+9, 0x1.907c73eee5259p+0, -0x1.413c900000000p+23, 0x1.5770acccccccdp+18,
        0x1.76b6666666666p+10, 0x1.ff78897e99631p+1, -0x1.88e2020000000p+24, 0x1.32bc600000000p+19, 0x1.99fc72b020c4ap+11, 0x1.62c61522a6f3fp+3,
        -0x1.d6ffe60000000p+24, 0x1.ae37266666666p+19, 0x1.af2be353f7ceep+12, 0x1.ecc30d306a2b1p+4, -0x1.2858f10000000p+25, 0x1.16f5800000000p+20,
        0x1.99ae51eb851ecp+13, 0x1.3c6beb5b2d4d4p+6, -0x1.2ce6780000000p+25, 0x1.313a700000000p+20, 0x1.5d4c3d70a3d71p+14, 0x1.6fc74538ef34dp+7,
        -0x1.17a5010000000p+25, 0x1.2464f00000000p+20, 0x1.090ac7ae147aep+15, 0x1.7ec8d4fdf3b64p+8, -0x1.9b37fe0000000p+24, 0x1.d0df866666666p+19,
        0x1.682e7ae147ae1p+15, 0x1.65fb98c7e2824p+9, -0x1.36bee60000000p+24, 0x1.54271cccccccdp+19, 0x1.bc4a8a3d70a3dp+15, 0x1.2f2eb851eb852p+10,
        -0x1.b8de300000000p+23, 0x1.a789c66666666p+18, 0x1.fa3770a3d70a4p+15, 0x1.d7e0d4fdf3b64p+10, -0x1.d5f3600000000p+22, 0x1.5da5ccccccccdp+17,
        0x1.0d11ccccccccdp+16, 0x1.5582a7ef9db23p+11, -0x1.40dfd40000000p+22, 0x1.7d73428f5c28fp+15, 0x1.0edebae147ae1p+16, 0x1.d08547ae147aep+11,
        -0x1.8cc4800000000p+21, -0x1.66b299999999ap+15, 0x1.0573b5c28f5c3p+16, 0x1.2c603d70a3d71p+12, -0x1.492ec00000000p+20, -0x1.b0adb33333333p+16,
        0x1.e6542e147ae14p+15, 0x1.7468000000000p+12, -0x1.41dcb9999999ap+19, -0x1.e03bccccccccdp+16, 0x1.b8104cccccccdp+15, 0x1.bd9bfbe76c8b4p+12,
        -0x1.0332a33333333p+19, -0x1.b89299999999ap+16, 0x1.8702428f5c28fp+15, 0x1.030a4fdf3b646p+13, -0x1.b9d7400000000p+17, -0x1.a14c000000000p+16,
        0x1.55c3333333333p+15, 0x1.26316e978d4fep+13, 0x1.238f23d70a3d7p+15, -0x1.7ae99c28f5c29p+16, 0x1.266bbd70a3d71p+15, 0x1.47928f5c28f5cp+13,
        -0x1.0f5a147ae147bp+14, -0x1.296319999999ap+16, 0x1.f7af8f5c28f5cp+14, 0x1.66c3d70a3d70ap+13, -0x1.7945e147ae148p+14, -0x1.df8b0a3d70a3dp+15,
        0x1.ad0a8f5c28f5cp+14, 0x1.83baccccccccdp+13, 0x1.093b333333333p+16, -0x1.9dff2e147ae14p+15, 0x1.6b4047ae147aep+14, 0x1.9e63c28f5c28fp+13,
        -0x1.0f417ae147ae1p+14, -0x1.299f47ae147aep+15, 0x1.334dd70a3d70ap+14, 0x1.b6b1851eb851fp+13, 0x1.9da88f5c28f5cp+14, -0x1.000f75c28f5c3p+15,
        0x1.037f000000000p+14, 0x1.cce0f5c28f5c3p+13, 0x1.0ab58d4fdf3b6p+13, -0x1.868eccccccccdp+14, 0x1.b55170a3d70a4p+13, 0x1.e0ef47ae147aep+13,
        -0x1.bfdc72b020c4ap+12, -0x1.2bacc28f5c28fp+14, 0x1.70a051eb851ecp+13, 0x1.f30f333333333p+13, 0x1.1c83666666666p+14, -0x1.07693d70a3d71p+14,
        0x1.3566a7ef9db23p+13, 0x1.01b0eb851eb85p+14, 0x1.4fe74fdf3b646p+12, -0x1.83b347ae147aep+13, 0x1.03d39ba5e353fp+13, 0x1.08f9851eb851fp+14,
        -0x1.848d3b645a1cbp+12, -0x1.1fc689374bc6ap+13, 0x1.b5f1f7ced9168p+12, 0x1.0f81ae147ae14p+14, 0x1.822b333333333p+12, -0x1.04ee666666666p+13,
        0x1.6f3578d4fdf3bp+12, 0x1.155b851eb851fp+14, -0x1.5e0283126e979p+12, -0x1.684a28f5c28f6p+12, 0x1.3359ced916873p+12, 0x1.1a895c28f5c29p+14,
        0x1.81425a1cac083p+12, -0x1.5e2a49ba5e354p+12, 0x1.ffd9fbe76c8b4p+11, 0x1.1f2347ae147aep+14, -0x1.33a728f5c28f6p+13, -0x1.869624dd2f1aap+11,
        0x1.aa51e353f7ceep+11, 0x1.23297ae147ae1p+14, 0x1.d3a3e76c8b439p+10, -0x1.cdd9916872b02p+11, 0x1.5dfb439581062p+11, 0x1.26b85c28f5c29p+14,
        -0x1.9d6395810624ep+10, -0x1.3d56147ae147bp+11, 0x1.1b4bb645a1cacp+11, 0x1.29bf666666666p+14, -0x1.ea9999999999ap+12, -0x1.78225e353f7cfp+10,
        0x1.c817ced916873p+10, 0x1.2c5547ae147aep+14, -0x1.a60deb851eb85p+12, -0x1.6757ced916873p+10, 0x1.5deaf1a9fbe77p+10, 0x1.2e81d70a3d70ap+14,
        -0x1.9cb6d0e560419p+11, -0x1.624604189374cp+10, 0x1.eb749ba5e353fp+9, 0x1.3033ccccccccdp+14, -0x1.b77f333333333p+13, 0x1.2948c154c985fp+7,
        0x1.3bde0aa64c2f8p+9, 0x1.3166d70a3d70ap+14, -0x1.f66174bc6a7f0p+12, -0x1.2ed4b48d3ae68p+4, 0x1.00c82a9930be1p+8, 0x1.322f1eb851eb8p+14,
        0x1.2d7780b600000p+36, -0x1.1bce300000000p+20, -0x1.007dc9c4da900p+5, 0x1.fb1377a529cffp-11, -0x1.0680708000000p+29, 0x1.8538000000000p+16,
        0x0.0p+0, 0x1.fb1377a529cffp-12, 0x1.a4105e0000000p+24, -0x1.a6a451eb851ecp+13, 0x0.0p+0, 0x1.fb1377a529cffp-11,
        -0x1.17bdf20000000p+24, 0x1.4b4cccccccccdp+14, 0x0.0p+0, 0x1.fb1377a529cffp-12, 0x1.39d8580000000p+21, -0x1.c826147ae147bp+11,
        0x1.2b1cde5d18091p+2, 0x1.1d3af504b5829p-8, -0x1.24a01c28f5c29p+16, 0x1.2f0045a1cac08p+12, 0x1.61c126a65cf68p+2, 0x1.0d6257fdb1b5ep-7,
        -0x1.6a38400000000p+19, 0x1.086de147ae148p+14, 0x1.42f1bef49cf57p+4, 0x1.d375f3cd16c9ap-6, -0x1.1d2da00000000p+21, 0x1.988aa8f5c28f6p+15,
        0x1.4e76c3760bf5dp+6, 0x1.2b187cce87b7fp-3, -0x1.0070ac0000000p+22, 0x1.fe16000000000p+16, 0x1.48d154c985f07p+8, 0x1.8d24bfd2e9468p-1,
        -0x1.896c540000000p+23, 0x1.4141000000000p+18, 0x1.1a575c28f5c29p+10, 0x1.ce726d04e618dp+1, -0x1.0cdd7e0000000p+24, 0x1.0fc749999999ap+19,
        0x1.a3db74bc6a7f0p+11, 0x1.d81a60d4562e1p+3, -0x1.a338dc0000000p+24, 0x1.9e92033333333p+19, 0x1.f359645a1cac1p+12, 0x1.861f36262cba7p+5,
        -0x1.8fc73e0000000p+24, 0x1.cd6a800000000p+19, 0x1.ec31c28f5c28fp+13, 0x1.0ccc083126e98p+7, -0x1.7ae7100000000p+24, 0x1.cb547cccccccdp+19,
        0x1.9491ae147ae14p+14, 0x1.35a6bb98c7e28p+8, -0x1.3fe2640000000p+24, 0x1.85aec9999999ap+19, 0x1.2122800000000p+15, 0x1.344e666666666p+9,
        -0x1.80c8380000000p+23, 0x1.02def9999999ap+19, 0x1.6ea39eb851eb8p+15, 0x1.0fa6d916872b0p+10, -0x1.34d25c0000000p+23, 0x1.63e4d9999999ap+18,
        0x1.a7f2b851eb852p+15, 0x1.afe3d70a3d70ap+10, -0x1.7821600000000p+22, 0x1.53dee66666666p+17, 0x1.c919fae147ae1p+15, 0x1.3cf9f3b645a1dp+11,
        -0x1.9ba2500000000p+21, 0x1.3a19e147ae148p+15, 0x1.cfed800000000p+15, 0x1.b33b5c28f5c29p+11, -0x1.1333b80000000p+21, -0x1.9631e147ae148p+14,
        0x1.c247851eb851fp+15, 0x1.1af0353f7ced9p+12, -0x1.e14e4cccccccdp+19, -0x1.2e8d91eb851ecp+16, 0x1.a5d98f5c28f5cp+15, 0x1.601676c8b4396p+12,
        -0x1.1e48f33333333p+19, -0x1.574cc00000000p+16, 0x1.80a0b33333333p+15, 0x1.a6867ef9db22dp+12, -0x1.3c88333333333p+17, -0x1.694b63d70a3d7p+16,
        0x1.57f0e147ae148p+15, 0x1.ec73e76c8b439p+12, -0x1.07a9933333333p+18, -0x1.28ed428f5c28fp+16, 0x1.2f7eeb851eb85p+15, 0x1.182d5810624ddp+13,
        -0x1.0967ccccccccdp+17, -0x1.13aa5eb851eb8p+16, 0x1.08689eb851eb8p+15, 0x1.38b7ae147ae14p+13, 0x1.4735b33333333p+17, -0x1.0fddbd70a3d71p+16,
        0x1.c6368f5c28f5cp+14, 0x1.574cb851eb852p+13, -0x1.6b5c947ae147bp+16, -0x1.5b0c666666666p+15, 0x1.85f33d70a3d71p+14, 0x1.73970a3d70a3dp+13,
        0x1.c532b020c49bap+12, -0x1.45c575c28f5c3p+15, 0x1.4dc7666666666p+14, 0x1.8df2147ae147bp+13, 0x1.ac4551eb851ecp+15, -0x1.15bd8f5c28f5cp+15,
        0x1.1b54f5c28f5c3p+14, 0x1.a6135c28f5c29p+13, -0x1.0fd91eb851eb8p+15, -0x1.7216b851eb852p+14, 0x1.e264a3d70a3d7p+13, 0x1.bc0c000000000p+13,
        0x1.e4b7851eb851fp+13, -0x1.5d7c28f5c28f6p+14, 0x1.99283d70a3d71p+13, 0x1.d028f5c28f5c3p+13, 0x1.1d68eb851eb85p+14, -0x1.169351eb851ecp+14,
        0x1.5944666666666p+13, 0x1.e247eb851eb85p+13, 0x1.398d47ae147aep+13, -0x1.a7863d70a3d71p+13, 0x1.24981a9fbe76dp+13, 0x1.f29bd70a3d70ap+13,
        -0x1.31356147ae148p+15, -0x1.f0032b020c49cp+12, 0x1.f242666666666p+12, 0x1.00b099999999ap+14, 0x1.2211a3d70a3d7p+15, -0x1.7aab333333333p+13,
        0x1.a001e76c8b439p+12, 0x1.0761eb851eb85p+14, -0x1.70af70a3d70a4p+14, -0x1.24a0666666666p+12, 0x1.5d260c49ba5e3p+12, 0x1.0d33ccccccccdp+14,
        0x1.9a80666666666p+13, -0x1.b812c083126e9p+12, 0x1.2435ced916873p+12, 0x1.127a7ae147ae1p+14, -0x1.0c9b3d70a3d71p+13, -0x1.c547d70a3d70ap+11,
        0x1.e685810624dd3p+11, 0x1.170e7ae147ae1p+14, -0x1.fe67333333333p+11, -0x1.baa1810624dd3p+11, 0x1.938ad916872b0p+11, 0x1.1b20ccccccccdp+14,
        -0x1.03e374bc6a7f0p+11, -0x1.7ed72b020c49cp+11, 0x1.46aef9db22d0ep+11, 0x1.1ea41eb851eb8p+14, -0x1.1e9c353f7ced9p+12, -0x1.13e4000000000p+11,
        0x1.03d2f9db22d0ep+11, 0x1.219b851eb851fp+14, -0x1.05daf7ced9168p+13, -0x1.697af1a9fbe77p+10, 0x1.9149a9fbe76c9p+10, 0x1.2412147ae147bp+14,
        -0x1.9b0810624dd2fp+11, -0x1.9ad020c49ba5ep+10, 0x1.1f0a2d0e56042p+10, 0x1.26085c28f5c29p+14, -0x1.25c55c28f5c29p+14, 0x1.b78aacd9e83e4p+8,
        0x1.798aa9930be0ep+9, 0x1.277151eb851ecp+14, -0x1.1a82604189375p+13, -0x1.42b2f44912989p+6, 0x1.2cf63f141205cp+8, 0x1.28633d70a3d71p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.2f6b189374bc7p+13, 0x1.e8a1e4f765fd9p+6, 0x0.0p+0, 0x0.0p+0, -0x1.8a9deb851eb85p+15, 0x1.0348e56041893p+10,
        0x1.94be835dedf1ep-2, 0x1.fb1377a529cffp-12, -0x1.0f98d9999999ap+17, 0x1.5e5c978d4fdf4p+12, 0x1.49baa582dbe7fp+2, 0x1.2d138fe5f7d24p-7,
        -0x1.2153e00000000p+20, 0x1.0656e66666666p+15, 0x1.4a060fe47991cp+5, 0x1.9809ac512c428p-4, -0x1.95d6b00000000p+21, 0x1.ae6e666666666p+16,
        0x1.1565e353f7ceep+8, 0x1.cf0106903cf98p-1, -0x1.df5a800000000p+22, 0x1.06982cccccccdp+18, 0x1.2e8810624dd2fp+10, 0x1.5d3bd9cae2110p+2,
        -0x1.768d3c0000000p+23, 0x1.c170066666666p+18, 0x1.d9616872b020cp+11, 0x1.7d06cca2db61cp+4, -0x1.ca7c300000000p+23, 0x1.28698cccccccdp+19,
        0x1.13af374bc6a7fp+13, 0x1.381a272862f5ap+6, -0x1.97c8300000000p+23, 0x1.3075033333333p+19, 0x1.fc35333333333p+13, 0x1.952b923a29c78p+7,
        -0x1.9827080000000p+23, 0x1.242239999999ap+19, 0x1.87f128f5c28f6p+14, 0x1.b40cac083126fp+8, -0x1.04f9ee0000000p+23, 0x1.a022666666666p+18,
        0x1.07bc8a3d70a3dp+15, 0x1.9746425aee632p+9, -0x1.8bc8940000000p+22, 0x1.24c0c00000000p+18, 0x1.3dc08a3d70a3dp+15, 0x1.51a6c8b439581p+10,
        -0x1.db32000000000p+21, 0x1.3e02333333333p+17, 0x1.61d075c28f5c3p+15, 0x1.ff17ae147ae14p+10, -0x1.8378400000000p+21, 0x1.50a170a3d70a4p+16,
        0x1.724223d70a3d7p+15, 0x1.6771916872b02p+11, -0x1.7fb6033333333p+19, -0x1.188aeb851eb85p+14, 0x1.6ff699999999ap+15, 0x1.dd1c20c49ba5ep+11,
        -0x1.6fd7500000000p+20, -0x1.48ad333333333p+13, 0x1.6129a8f5c28f6p+15, 0x1.2d81df3b645a2p+12, -0x1.4336333333333p+17, -0x1.043c8f5c28f5cp+16,
        0x1.490c333333333p+15, 0x1.6f64ed916872bp+12, -0x1.44cac00000000p+18, -0x1.ac513d70a3d71p+15, 0x1.2b21ccccccccdp+15, 0x1.b147df3b645a2p+12,
        -0x1.46288cccccccdp+17, -0x1.bca7fae147ae1p+15, 0x1.0c4deb851eb85p+15, 0x1.f25a9374bc6a8p+12, 0x1.f0605c28f5c29p+14, -0x1.bda52e147ae14p+15,
        0x1.d9d8a3d70a3d7p+14, 0x1.189ff7ced9168p+13, -0x1.f4c5666666666p+16, -0x1.40e0e66666666p+15, 0x1.9f94a3d70a3d7p+14, 0x1.3684b020c49bap+13,
        0x1.9a482e147ae14p+15, -0x1.52ed0a3d70a3dp+15, 0x1.69093d70a3d71p+14, 0x1.52d228f5c28f6p+13, -0x1.02a1147ae147bp+15, -0x1.e482000000000p+14,
        0x1.37c6e147ae148p+14, 0x1.6d16666666666p+13, 0x1.ad3e666666666p+13, -0x1.b9a75c28f5c29p+14, 0x1.0c54e147ae148p+14, 0x1.857eccccccccdp+13,
        0x1.d09799999999ap+13, -0x1.6544eb851eb85p+14, 0x1.cbc28f5c28f5cp+13, 0x1.9be63d70a3d71p+13, -0x1.a5d7000000000p+14, -0x1.fb56000000000p+13,
        0x1.8a3b5c28f5c29p+13, 0x1.b06aa3d70a3d7p+13, 0x1.00480f5c28f5cp+15, -0x1.0ca8000000000p+14, 0x1.4f7f333333333p+13, 0x1.c3327ae147ae1p+13,
        -0x1.a129eb851eb85p+14, -0x1.2e737ced91687p+13, 0x1.1df883126e979p+13, 0x1.d4168f5c28f5cp+13, 0x1.1f32333333333p+14, -0x1.6529eb851eb85p+13,
        0x1.e4dc9374bc6a8p+12, 0x1.e380f5c28f5c3p+13, -0x1.dd52b851eb852p+13, -0x1.97a645a1cac08p+12, 0x1.99fa4dd2f1aa0p+12, 0x1.f1351eb851eb8p+13,
        0x1.7f611a9fbe76dp+12, -0x1.c4980c49ba5e3p+12, 0x1.58ac83126e979p+12, 0x1.fd91eb851eb85p+13, -0x1.8b371eb851eb8p+12, -0x1.26710a3d70a3dp+12,
        0x1.1fc445a1cac08p+12, 0x1.043751eb851ecp+14, -0x1.fd22560418937p+11, -0x1.03d5604189375p+12, 0x1.dd562d0e56042p+11, 0x1.090551eb851ecp+14,
        -0x1.cd21374bc6a7fp+11, -0x1.ad74189374bc7p+11, 0x1.84b083126e979p+11, 0x1.0d2f333333333p+14, -0x1.76585e353f7cfp+12, -0x1.41fec083126e9p+11,
        0x1.366083126e979p+11, 0x1.10b999999999ap+14, -0x1.b74af9db22d0ep+12, -0x1.f5c49ba5e353fp+10, 0x1.df2c8b4395810p+10, 0x1.13ab51eb851ecp+14,
        -0x1.82d87ae147ae1p+13, -0x1.0a99374bc6a7fp+10, 0x1.5bf8d4fdf3b64p+10, 0x1.1602a3d70a3d7p+14, -0x1.de4d70a3d70a4p+13, -0x1.8919b3d07c84bp+8,
        0x1.b24e1e4f765fep+9, 0x1.17bd1eb851eb8p+14, -0x1.502cb851eb852p+13, -0x1.0359c38b04ab6p+5, 0x1.5ff41205bc01ap+8, 0x1.18c8b851eb852p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.dd571eb851eb8p+14, 0x1.7284189374bc7p+9, 0x0.0p+0, 0x0.0p+0, -0x1.7bc5ccccccccdp+16, 0x1.0e66189374bc7p+12,
        0x1.3b189374bc6a8p+2, 0x1.abd875f854bafp-7, -0x1.8271acccccccdp+18, 0x1.498247ae147aep+14, 0x1.66630fcf80dc3p+5, 0x1.4fbd6a593a2e0p-3,
        -0x1.0ea4100000000p+21, 0x1.5000a8f5c28f6p+16, 0x1.15d631f8a0903p+8, 0x1.54d0cc35ce182p+0, -0x1.b6e7b00000000p+21, 0x1.5203000000000p+17,
        0x1.347af1a9fbe77p+10, 0x1.00e56473471f8p+3, -0x1.6d67140000000p+22, 0x1.1b436cccccccdp+18, 0x1.ba5199999999ap+11, 0x1.0047ecfe9b7bfp+5,
        -0x1.9d2e7c0000000p+22, 0x1.5ac7f9999999ap+18, 0x1.e2bb374bc6a7fp+12, 0x1.848c9d9d3458dp+6, -0x1.59ec240000000p+22, 0x1.519f400000000p+18,
        0x1.a32bc28f5c28fp+13, 0x1.d5f930be0ded3p+7, -0x1.4d23f00000000p+22, 0x1.3aaf733333333p+18, 0x1.350c333333333p+14, 0x1.dca1e4f765fd9p+8,
        -0x1.cdb8600000000p+21, 0x1.cf898cccccccdp+17, 0x1.945d1eb851eb8p+14, 0x1.a890d4fdf3b64p+9, -0x1.5bf5000000000p+21, 0x1.43c4000000000p+17,
        0x1.e0183d70a3d71p+14, 0x1.542b126e978d5p+10, -0x1.fae2300000000p+20, 0x1.81882b851eb85p+16, 0x1.09258a3d70a3dp+15, 0x1.f5dc5a1cac083p+10,
        -0x1.9d15966666666p+19, 0x1.b91128f5c28f6p+14, 0x1.13ad051eb851fp+15, 0x1.5a4f3b645a1cbp+11, -0x1.807f500000000p+19, 0x1.22bbdd2f1a9fcp+13,
        0x1.12e30a3d70a3dp+15, 0x1.c456b851eb852p+11, -0x1.e47ac66666666p+18, -0x1.c63228f5c28f6p+13, 0x1.0a0a23d70a3d7p+15, 0x1.1b4420c49ba5ep+12,
        -0x1.8ac1e66666666p+17, -0x1.ea088f5c28f5cp+14, 0x1.f4221eb851eb8p+14, 0x1.5698000000000p+12, -0x1.1405f33333333p+17, -0x1.043af5c28f5c3p+15,
        0x1.cc935c28f5c29p+14, 0x1.926f0a3d70a3dp+12, -0x1.937d99999999ap+16, -0x1.013851eb851ecp+15, 0x1.a2135c28f5c29p+14, 0x1.cdb399999999ap+12,
        -0x1.ac9fe147ae148p+14, -0x1.030b51eb851ecp+15, 0x1.7651ccccccccdp+14, 0x1.03b53d70a3d71p+13, -0x1.492c99999999ap+15, -0x1.b522ae147ae14p+14,
        0x1.4bd328f5c28f6p+14, 0x1.1f5a4dd2f1aa0p+13, 0x1.07c6147ae147bp+14, -0x1.a727f5c28f5c3p+14, 0x1.239cccccccccdp+14, 0x1.39975c28f5c29p+13,
        -0x1.344319999999ap+15, -0x1.30bb3d70a3d71p+14, 0x1.fe3fd70a3d70ap+13, 0x1.522cb851eb852p+13, 0x1.26fdf5c28f5c3p+15, -0x1.4af0c28f5c28fp+14,
        0x1.bb0b333333333p+13, 0x1.692ce147ae148p+13, -0x1.34b2a3d70a3d7p+15, -0x1.8136000000000p+13, 0x1.806f333333333p+13, 0x1.7e53d70a3d70ap+13,
        0x1.fce547ae147aep+13, -0x1.c7488f5c28f5cp+13, 0x1.4b4b70a3d70a4p+13, 0x1.91fa147ae147bp+13, 0x1.356199999999ap+11, -0x1.4c1e147ae147bp+13,
        0x1.1b96a7ef9db23p+13, 0x1.a3c55c28f5c29p+13, -0x1.ce3c28f5c28f6p+14, -0x1.9cc6fdf3b645ap+12, 0x1.e728e978d4fdfp+12, 0x1.b3fcb851eb852p+13,
        0x1.7452eb851eb85p+14, -0x1.37a9a1cac0831p+13, 0x1.99ca6e978d4fep+12, 0x1.c2baf5c28f5c3p+13, -0x1.289c000000000p+14, -0x1.02ded4fdf3b64p+12,
        0x1.591b5810624ddp+12, 0x1.cf9c8f5c28f5cp+13, -0x1.4c77141205bc0p+9, -0x1.5271645a1cac1p+12, 0x1.20a0b43958106p+12, 0x1.db3f70a3d70a4p+13,
        -0x1.38e204189374cp+12, -0x1.ed228f5c28f5cp+11, 0x1.d803c6a7ef9dbp+11, 0x1.e54e7ae147ae1p+13, -0x1.162b26e978d50p+13, -0x1.6bc126e978d50p+11,
        0x1.7c35a1cac0831p+11, 0x1.edf1851eb851fp+13, -0x1.7738e147ae148p+13, -0x1.0f38000000000p+11, 0x1.267a3d70a3d71p+11, 0x1.f52eb851eb852p+13,
        -0x1.368ad0e560419p+12, -0x1.2b75604189375p+11, 0x1.a4e3333333333p+10, 0x1.faefc28f5c28fp+13, -0x1.b17551eb851ecp+14, 0x1.486e0aa64c2f8p+9,
        0x1.147ab020c49bap+10, 0x1.ff123d70a3d71p+13, -0x1.96e7eb851eb85p+13, -0x1.0f8339c0ebee0p+7, 0x1.b57d5cfaacd9fp+8, 0x1.00eb333333333p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.e5dd566cf41f2p+9, 0x1.1a0639d5e4a38p+5,
        0x0.0p+0, 0x0.0p+0, -0x1.4b876872b020cp+12, 0x1.41d0000000000p+8, 0x1.3ac2a95d5bfbbp-2, 0x1.fb1377a529cffp-11,
        -0x1.2e3e666666666p+14, 0x1.04a4ac083126fp+11, 0x1.fbbd512ec6bcfp+1, 0x1.0d6253b22ebbdp-6, -0x1.369799999999ap+18, 0x1.d7f28f5c28f5cp+13,
        0x1.0f1c193b3a68bp+5, 0x1.658735e9c6d89p-3, -0x1.3c7259999999ap+19, 0x1.3bdd851eb851fp+15, 0x1.d3b89374bc6a8p+7, 0x1.91f8c21e1d218p+0,
        -0x1.7223a00000000p+20, 0x1.61007851eb852p+16, 0x1.b9af8a0902de0p+9, 0x1.0206940357a35p+3, -0x1.f0c9000000000p+20, 0x1.0ad0266666666p+17,
        0x1.2f6322d0e5604p+11, 0x1.e1732df505d10p+4, -0x1.203b380000000p+21, 0x1.4d50666666666p+17, 0x1.3c82083126e98p+12, 0x1.56bb813016484p+6,
        -0x1.237f300000000p+21, 0x1.607219999999ap+17, 0x1.0fab4189374bcp+13, 0x1.8eb1a9fbe76c9p+7, -0x1.0727c80000000p+21, 0x1.41c18cccccccdp+17,
        0x1.912b47ae147aep+13, 0x1.8c8dd97f62b6bp+8, -0x1.3e53600000000p+20, 0x1.d76a99999999ap+16, 0x1.06bf70a3d70a4p+14, 0x1.5c2f7318fc505p+9,
        -0x1.51a1200000000p+20, 0x1.91ea666666666p+16, 0x1.3bd8ccccccccdp+14, 0x1.1461a9fbe76c9p+10, -0x1.6786733333333p+19, 0x1.bbedfae147ae1p+15,
        0x1.63aa666666666p+14, 0x1.972f4bc6a7efap+10, -0x1.641e5cccccccdp+19, 0x1.2f03eb851eb85p+15, 0x1.7a7f70a3d70a4p+14, 0x1.1950083126e98p+11,
        -0x1.7e734cccccccdp+17, 0x1.a5e2872b020c5p+11, 0x1.8139eb851eb85p+14, 0x1.71a1cac083127p+11, -0x1.ed92ccccccccdp+17, 0x1.652c01a36e2ebp+8,
        0x1.7ba770a3d70a4p+14, 0x1.d0fb645a1cac1p+11, -0x1.6449a66666666p+17, -0x1.08332f1a9fbe7p+13, 0x1.6ea199999999ap+14, 0x1.1afced916872bp+12,
        -0x1.d7a9000000000p+16, -0x1.c694666666666p+13, 0x1.59c170a3d70a4p+14, 0x1.4f0251eb851ecp+12, -0x1.24c91eb851eb8p+14, -0x1.3abdeb851eb85p+14,
        0x1.3f513d70a3d71p+14, 0x1.8342a3d70a3d7p+12, -0x1.ff831eb851eb8p+15, -0x1.f1b3333333333p+13, 0x1.2352d70a3d70ap+14, 0x1.b69ba5e353f7dp+12,
        0x1.e0a2000000000p+13, -0x1.2f38ccccccccdp+14, 0x1.06b4c28f5c28fp+14, 0x1.e8aa7ef9db22dp+12, -0x1.e17b147ae147bp+14, -0x1.af7cb851eb852p+13,
        0x1.d665851eb851fp+13, 0x1.0c42c49ba5e35p+13, -0x1.202547ae147aep+15, -0x1.82a028f5c28f6p+13, 0x1.a280f5c28f5c3p+13, 0x1.23223b645a1cbp+13,
        0x1.211f23d70a3d7p+15, -0x1.ed7770a3d70a4p+13, 0x1.6df2000000000p+13, 0x1.38a747ae147aep+13, -0x1.e3d247ae147aep+14, -0x1.eb6c9ba5e353fp+12,
        0x1.4059eb851eb85p+13, 0x1.4c74f5c28f5c3p+13, -0x1.c517be76c8b44p+11, -0x1.26bb624dd2f1bp+13, 0x1.1719f1a9fbe77p+13, 0x1.5f050a3d70a3dp+13,
        -0x1.8493fe5c91d15p+9, -0x1.fa6116872b021p+12, 0x1.de7a45a1cac08p+12, 0x1.6fed5c28f5c29p+13, -0x1.346de147ae148p+13, -0x1.7863ae147ae14p+12,
        0x1.9801db22d0e56p+12, 0x1.7f335c28f5c29p+13, -0x1.30483126e978dp+12, -0x1.5ffa9fbe76c8bp+12, 0x1.5778f1a9fbe77p+12, 0x1.8cec51eb851ecp+13,
        -0x1.368e1a9fbe76dp+13, -0x1.0a707ae147ae1p+12, 0x1.1c25374bc6a7fp+12, 0x1.98fc28f5c28f6p+13, -0x1.f4ad916872b02p+11, -0x1.041c45a1cac08p+12,
        0x1.ca07ced916873p+11, 0x1.a36b1eb851eb8p+13, -0x1.f81ca3d70a3d7p+13, -0x1.1315d2f1a9fbep+11, 0x1.66f6e978d4fdfp+11, 0x1.ac1e8f5c28f5cp+13,
        -0x1.b5890a3d70a3dp+13, -0x1.08c9fbe76c8b4p+11, 0x1.05f8dd2f1a9fcp+11, 0x1.b336000000000p+13, -0x1.a2efa3d70a3d7p+14, -0x1.fc1b089a02752p+6,
        0x1.4d60f5c28f5c3p+10, 0x1.b864f5c28f5c3p+13, -0x1.0a23eb851eb85p+14, -0x1.7f6191148fda0p+3, 0x1.0d2f2b020c49cp+9, 0x1.bba628f5c28f6p+13,
    },
    {
        -0x1.40915c7459900p+48, 0x1.101bd9e000000p+32, 0x1.552fd9999999ap+18, 0x1.fdf2e147ae148p+11, 0x1.4ad529e3e0000p+42, -0x1.3cb7394000000p+30,
        0x1.781a733333333p+17, 0x1.fea53f7ced917p+11, -0x1.213d753500000p+36, 0x1.7aa8270000000p+25, 0x1.d5b4800000000p+16, 0x1.0030b43958106p+12,
        0x1.4b9cb34000000p+32, -0x1.07f1200000000p+22, 0x1.f31919999999ap+16, 0x1.02d05a1cac083p+12, -0x1.c15bf32000000p+31, 0x1.6e86840000000p+22,
        0x1.f812666666666p+16, 0x1.07e32b020c49cp+12, 0x1.d5c8100000000p+29, -0x1.6a45d00000000p+21, 0x1.f88fe66666666p+16, 0x1.10824dd2f1aa0p+12,
        -0x1.27a5b90000000p+25, 0x1.66b2333333333p+17, 0x1.f09a000000000p+16, 0x1.1cf43126e978dp+12, -0x1.c7104a0000000p+26, 0x1.5ea9d33333333p+18,
        0x1.f190e66666666p+16, 0x1.2e60c8b439581p+12, 0x1.3f8ca80000000p+22, -0x1.2453b33333333p+18, 0x1.eddfe66666666p+16, 0x1.459389374bc6ap+12,
        -0x1.0dc85b0000000p+25, -0x1.b1ba75c28f5c3p+15, 0x1.e5fc333333333p+16, 0x1.62e3ced916873p+12, -0x1.18ef2e0000000p+25, -0x1.cb02ccccccccdp+16,
        0x1.daea800000000p+16, 0x1.86e9b645a1cacp+12, -0x1.00e17c0000000p+24, -0x1.48a7266666666p+18, 0x1.c7a14cccccccdp+16, 0x1.b19a24dd2f1aap+12,
        -0x1.9a76bc0000000p+22, -0x1.98b0533333333p+18, 0x1.ac65ccccccccdp+16, 0x1.e22b3b645a1cbp+12, -0x1.9b3d1c0000000p+23, -0x1.2fb80cccccccdp+18,
        0x1.8cd0800000000p+16, 0x1.0bd36872b020cp+13, -0x1.61ca340000000p+22, -0x1.82fd2cccccccdp+18, 0x1.67dd3851eb852p+16, 0x1.288a9db22d0e5p+13,
        -0x1.670df00000000p+20, -0x1.8696133333333p+18, 0x1.3e2735c28f5c3p+16, 0x1.462851eb851ecp+13, -0x1.db0b600000000p+21, -0x1.1d9a533333333p+18,
        0x1.14a7e66666666p+16, 0x1.63c599999999ap+13, 0x1.35b9d00000000p+20, -0x1.44414cccccccdp+18, 0x1.d6dda8f5c28f6p+15, 0x1.80ca000000000p+13,
        -0x1.7b5a600000000p+20, -0x1.88a2666666666p+17, 0x1.8c23f0a3d70a4p+15, 0x1.9c2e147ae147bp+13, 0x1.388da66666666p+19, -0x1.97024cccccccdp+17,
        0x1.491e9eb851eb8p+15, 0x1.b5fe51eb851ecp+13, -0x1.8f54ecccccccdp+18, -0x1.02f959999999ap+17, 0x1.0ee1b851eb852p+15, 0x1.cd84f5c28f5c3p+13,
        0x1.c9f28cccccccdp+18, -0x1.ea55800000000p+16, 0x1.baa35c28f5c29p+14, 0x1.e2fb99999999ap+13, -0x1.d77d4cccccccdp+17, -0x1.1eebe8f5c28f6p+16,
        0x1.696ab851eb852p+14, 0x1.f61b5c28f5c29p+13, 0x1.98de4cccccccdp+17, -0x1.1691a8f5c28f6p+16, 0x1.258e5c28f5c29p+14, 0x1.03a9851eb851fp+14,
        0x1.5504f851eb852p+16, -0x1.7b028a3d70a3dp+15, 0x1.dbd0a3d70a3d7p+13, 0x1.0b36d70a3d70ap+14, -0x1.b98099999999ap+14, -0x1.fd728f5c28f5cp+14,
        0x1.859251eb851ecp+13, 0x1.11e90a3d70a3dp+14, 0x1.20f1439581062p+13, -0x1.a551c28f5c28fp+14, 0x1.3e0ae147ae148p+13, 0x1.17de47ae147aep+14,
        0x1.c8a7147ae147bp+15, -0x1.6088f5c28f5c3p+14, 0x1.01fa000000000p+13, 0x1.1d1851eb851ecp+14, -0x1.95cd2f1a9fbe7p+10, -0x1.b89b851eb851fp+13,
        0x1.a66922d0e5604p+12, 0x1.21a7ccccccccdp+14, 0x1.b4a7eb851eb85p+13, -0x1.70a7333333333p+13, 0x1.5bd620c49ba5ep+12, 0x1.25b370a3d70a4p+14,
        0x1.32905a1cac083p+13, -0x1.134ce76c8b439p+13, 0x1.1ec63d70a3d71p+12, 0x1.2942eb851eb85p+14, -0x1.4a49eb851eb85p+13, -0x1.663d333333333p+12,
        0x1.dc1ac083126e9p+11, 0x1.2c68b851eb852p+14, 0x1.23ca666666666p+14, -0x1.8d3fced916873p+12, 0x1.8821cac083127p+11, 0x1.2f3470a3d70a4p+14,
        -0x1.58fcf5c28f5c3p+14, -0x1.15f3d70a3d70ap+11, 0x1.463a560418937p+11, 0x1.31a23d70a3d71p+14, 0x1.6a2dc28f5c28fp+14, -0x1.3cd2560418937p+12,
        0x1.0a1276c8b4396p+11, 0x1.33d0e147ae148p+14, -0x1.9afee147ae148p+13, -0x1.ee06b851eb852p+9, 0x1.b9ff9db22d0e5p+10, 0x1.35a5ccccccccdp+14,
        0x1.14009fbe76c8bp+12, -0x1.2c351eb851eb8p+11, 0x1.6fe604189374cp+10, 0x1.37535c28f5c29p+14, 0x1.edcdfa43fe5c9p+7, -0x1.6ab1ba5e353f8p+10,
        0x1.2ce27ef9db22dp+10, 0x1.38c11eb851eb8p+14, -0x1.bd6cb020c49bap+12, -0x1.241a617c1bda5p+9, 0x1.f237e5c91d14ep+9, 0x1.3a00eb851eb85p+14,
        0x1.630c2d0e56042p+12, -0x1.a2c26e978d4fep+10, 0x1.869dfa43fe5c9p+9, 0x1.3b17e147ae148p+14, -0x1.9ce3be76c8b44p+11, -0x1.4bc8a71de69adp+8,
        0x1.36f03126e978dp+9, 0x1.3bf45c28f5c29p+14, -0x1.c588fdf3b645ap+11, -0x1.50bac710cb296p+8, 0x1.ee488ce703afbp+8, 0x1.3cb5b851eb852p+14,
        -0x1.e3173b645a1cbp+10, -0x1.c34e69ad42c3dp+8, 0x1.5bf318fc50481p+8, 0x1.3d50e147ae148p+14, -0x1.6b236c8b43958p+11, -0x1.5c42b6ae7d567p+7,
        0x1.aa1a1cac08312p+7, 0x1.3dbcd70a3d70ap+14, -0x1.1159fbe76c8b4p+11, -0x1.e38e9f6a93f29p+5, 0x1.7e09613d31b9bp+6, 0x1.3dfeae147ae14p+14,
        0x1.2ac7646660000p+41, -0x1.499c960000000p+24, 0x1.e9a4e66666666p+16, 0x1.05d7d70a3d70ap+11, 0x1.8fa90aac00000p+36, 0x1.9bdad00000000p+21,
        0x1.efac19999999ap+16, 0x1.061d2f1a9fbe7p+11, -0x1.d3c23a2e00000p+35, 0x1.1497d00000000p+25, 0x1.0294333333333p+17, 0x1.080ec083126e9p+11,
        0x1.3f2f6d0000000p+32, -0x1.88e8840000000p+22, 0x1.0980333333333p+17, 0x1.0db028f5c28f6p+11, 0x1.2dc3a2c000000p+29, -0x1.7637d9999999ap+18,
        0x1.063a000000000p+17, 0x1.185f3b645a1cbp+11, -0x1.502c154000000p+28, 0x1.3ac3700000000p+20, 0x1.08c0a66666666p+17, 0x1.2a0ed916872b0p+11,
        0x1.b9bef00000000p+22, 0x1.00db800000000p+17, 0x1.0b91f33333333p+17, 0x1.44dd1eb851eb8p+11, -0x1.43e49f0000000p+26, 0x1.75ee933333333p+18,
        0x1.0ce5e66666666p+17, 0x1.6a70e56041893p+11, -0x1.095ab40000000p+25, 0x1.190599999999ap+15, 0x1.0d08800000000p+17, 0x1.9cb820c49ba5ep+11,
        -0x1.8b25620000000p+25, 0x1.8f0de66666666p+15, 0x1.0ab519999999ap+17, 0x1.dcf5fbe76c8b4p+11, -0x1.868dd60000000p+24, -0x1.affdccccccccdp+17,
        0x1.050459999999ap+17, 0x1.1616d916872b0p+12, -0x1.8b6b9e0000000p+24, -0x1.f5b2f33333333p+17, 0x1.f668e66666666p+16, 0x1.44ffd2f1a9fbep+12,
        -0x1.a327e80000000p+23, -0x1.868d000000000p+18, 0x1.da744cccccccdp+16, 0x1.7abd53f7ced91p+12, -0x1.8098680000000p+23, -0x1.81fb200000000p+18,
        0x1.b6acccccccccdp+16, 0x1.b6063126e978dp+12, -0x1.6915280000000p+21, -0x1.d60ca00000000p+18, 0x1.8c6dccccccccdp+16, 0x1.f559333333333p+12,
        -0x1.4082940000000p+22, -0x1.6dd5b33333333p+18, 0x1.5f6d028f5c28fp+16, 0x1.1b45851eb851fp+13, -0x1.99f6f33333333p+18, -0x1.802519999999ap+18,
        0x1.318bcf5c28f5cp+16, 0x1.3c16f5c28f5c3p+13, -0x1.e76a800000000p+20, -0x1.18b7333333333p+18, 0x1.054a4a3d70a3dp+16, 0x1.5c0a28f5c28f6p+13,
        0x1.a09bf33333333p+18, -0x1.1023f9999999ap+18, 0x1.b7afa3d70a3d7p+15, 0x1.7aa6b851eb852p+13, -0x1.7ec899999999ap+18, -0x1.7fe0f33333333p+17,
        0x1.6dbc47ae147aep+15, 0x1.9721ae147ae14p+13, 0x1.aa7d99999999ap+16, -0x1.4235800000000p+17, 0x1.2dc78a3d70a3dp+15, 0x1.b16f99999999ap+13,
        0x1.6e37ecccccccdp+18, -0x1.017719999999ap+17, 0x1.edea7ae147ae1p+14, 0x1.c94628f5c28f6p+13, -0x1.d60cc00000000p+17, -0x1.408c428f5c28fp+16,
        0x1.957928f5c28f6p+14, 0x1.deb28f5c28f5cp+13, 0x1.a7e0d9999999ap+17, -0x1.3222a66666666p+16, 0x1.4a9799999999ap+14, 0x1.f209c28f5c28fp+13,
        -0x1.16ada66666666p+16, -0x1.7da9666666666p+15, 0x1.0cf047ae147aep+14, 0x1.018ab851eb852p+14, 0x1.0d2c8cccccccdp+17, -0x1.627a8a3d70a3dp+15,
        0x1.b4a4000000000p+13, 0x1.091f3d70a3d71p+14, 0x1.fd15ccccccccdp+14, -0x1.cb34333333333p+14, 0x1.63e1d70a3d70ap+13, 0x1.0fbe8f5c28f5cp+14,
        0x1.1e88c49ba5e35p+10, -0x1.4c541eb851eb8p+14, 0x1.2532c49ba5e35p+13, 0x1.15a03d70a3d71p+14, 0x1.263cd70a3d70ap+14, -0x1.0f9db851eb852p+14,
        0x1.e2bd4bc6a7efap+12, 0x1.1ada3d70a3d71p+14, -0x1.7c94666666666p+13, -0x1.7447333333333p+13, 0x1.8db0560418937p+12, 0x1.1f76f5c28f5c3p+14,
        0x1.03d8666666666p+14, -0x1.55ec28f5c28f6p+13, 0x1.460a8b4395810p+12, 0x1.238b8f5c28f5cp+14, 0x1.2e10f5c28f5c3p+14, -0x1.05a7b020c49bap+13,
        0x1.0b753b645a1cbp+12, 0x1.27198f5c28f5cp+14, -0x1.8851b645a1cacp+12, -0x1.2da6d0e560419p+12, 0x1.be96a7ef9db23p+11, 0x1.2a3a3d70a3d71p+14,
        -0x1.7b58a3d70a3d7p+13, -0x1.cdc451eb851ecp+11, 0x1.75a6c083126e9p+11, 0x1.2d09333333333p+14, 0x1.201128f5c28f6p+14, -0x1.3d2e5a1cac083p+12,
        0x1.30b71a9fbe76dp+11, 0x1.2f83e147ae148p+14, -0x1.d1173b645a1cbp+11, -0x1.0197439581062p+11, 0x1.f9a0d4fdf3b64p+10, 0x1.31a0666666666p+14,
        -0x1.d933ae147ae14p+12, -0x1.7e4072b020c4ap+10, 0x1.aa9e872b020c5p+10, 0x1.3388851eb851fp+14, 0x1.a79d810624dd3p+11, -0x1.1569eb851eb85p+11,
        0x1.5afd1eb851eb8p+10, 0x1.3537e147ae148p+14, -0x1.96d59b3d07c85p+9, -0x1.4430f5c28f5c3p+10, 0x1.17bb22d0e5604p+10, 0x1.36a1eb851eb85p+14,
        -0x1.0e88e79aae6c9p+1, -0x1.14522d0e56042p+10, 0x1.c4e26e978d4fep+9, 0x1.37d9147ae147bp+14, -0x1.5e59ced916873p+12, -0x1.7dcb98c7e2824p+8,
        0x1.6bada1cac0831p+9, 0x1.38e0a3d70a3d7p+14, 0x1.3f7516872b021p+11, -0x1.1be5d2f1a9fbep+10, 0x1.0ec98fc504817p+9, 0x1.39bec28f5c28fp+14,
        -0x1.c9bbe353f7ceep+12, 0x1.666ac083126e9p+7, 0x1.901bb2fec56d6p+8, 0x1.3a62e147ae148p+14, -0x1.2190c49ba5e35p+10, -0x1.e54aa64c2f838p+8,
        0x1.e3bef9db22d0ep+7, 0x1.3ae6c28f5c28fp+14, -0x1.e0c6b851eb852p+10, -0x1.bff6e2eb1c433p+6, 0x1.c67765fd8adacp+6, 0x1.3b2e851eb851fp+14,
        -0x1.4411784aa0000p+45, 0x1.d37bbb8000000p+28, 0x1.de26b33333333p+16, 0x1.5c96f69446738p+9, 0x1.4c874b47c0000p+40, -0x1.44770fc000000p+28,
        0x1.8512947ae147bp+16, 0x1.5d9a7bb2fec57p+9, 0x1.53da49f000000p+31, 0x1.456cb00000000p+20, 0x1.3807947ae147bp+16, 0x1.6263f487fcb92p+9,
        0x1.b381902000000p+31, -0x1.c4e54cccccccdp+17, 0x1.3f0623d70a3d7p+16, 0x1.6f97d21ff2e49p+9, -0x1.97b9cec000000p+30, 0x1.3dbe340000000p+22,
        0x1.4f48b0a3d70a4p+16, 0x1.8a107c84b5dccp+9, 0x1.4dd5be4000000p+28, 0x1.65c4666666666p+19, 0x1.63e447ae147aep+16, 0x1.b9133d07c84b6p+9,
        -0x1.17cd330000000p+25, 0x1.9162d00000000p+20, 0x1.76f70a3d70a3dp+16, 0x1.010e24dd2f1aap+10, -0x1.ea68fb0000000p+25, 0x1.6e32b00000000p+20,
        0x1.9106333333333p+16, 0x1.3776f9db22d0ep+10, -0x1.5398888000000p+26, 0x1.493eb00000000p+20, 0x1.acc4e66666666p+16, 0x1.8504bc6a7ef9ep+10,
        -0x1.a073e50000000p+25, 0x1.a994300000000p+19, 0x1.c59519999999ap+16, 0x1.ef37ced916873p+10, -0x1.0e02a30000000p+26, 0x1.644becccccccdp+19,
        0x1.d76eb33333333p+16, 0x1.3d18624dd2f1bp+11, -0x1.6f4b800000000p+24, 0x1.7788c7ae147aep+16, 0x1.dcf499999999ap+16, 0x1.947f2b020c49cp+11,
        -0x1.b96b0c0000000p+24, 0x1.df50c28f5c28fp+14, 0x1.d4e2800000000p+16, 0x1.fc8b1a9fbe76dp+11, -0x1.b2a0c40000000p+23, -0x1.ce57666666666p+17,
        0x1.c0aa333333333p+16, 0x1.3a17d70a3d70ap+12, -0x1.0270580000000p+23, -0x1.4101e66666666p+18, 0x1.a063800000000p+16, 0x1.7bb83126e978dp+12,
        -0x1.0da8d40000000p+22, -0x1.642b666666666p+18, 0x1.78b6e3d70a3d7p+16, 0x1.c112b851eb852p+12, -0x1.d513b00000000p+21, -0x1.40bfd9999999ap+18,
        0x1.4d4dc7ae147aep+16, 0x1.03f783126e979p+13, -0x1.01bff00000000p+19, -0x1.48cdf33333333p+18, 0x1.203c11eb851ecp+16, 0x1.2725d70a3d70ap+13,
        -0x1.8087733333333p+18, -0x1.085b200000000p+18, 0x1.ea062e147ae14p+15, 0x1.48f8666666666p+13, -0x1.c511a00000000p+18, -0x1.a01459999999ap+17,
        0x1.9c40a3d70a3d7p+15, 0x1.68f370a3d70a4p+13, 0x1.1329800000000p+18, -0x1.68ea99999999ap+17, 0x1.5693c7ae147aep+15, 0x1.86b2e147ae148p+13,
        0x1.c5995c28f5c29p+14, -0x1.069fb33333333p+17, 0x1.1aef99999999ap+15, 0x1.a1d8ccccccccdp+13, 0x1.21b189374bc6ap+12, -0x1.92a199999999ap+16,
        0x1.d22f70a3d70a4p+14, 0x1.ba84147ae147bp+13, 0x1.8fd6666666666p+17, -0x1.4ca63d70a3d71p+16, 0x1.7dfe51eb851ecp+14, 0x1.d0b947ae147aep+13,
        -0x1.f3b7666666666p+16, -0x1.a0f49eb851eb8p+15, 0x1.39cf7ae147ae1p+14, 0x1.e486000000000p+13, 0x1.147499999999ap+17, -0x1.94d33851eb852p+15,
        0x1.0040b851eb852p+14, 0x1.f647eb851eb85p+13, 0x1.b5b8dc28f5c29p+15, -0x1.123d6b851eb85p+15, 0x1.a298e147ae148p+13, 0x1.02ed47ae147aep+14,
        -0x1.6067d70a3d70ap+13, -0x1.77b847ae147aep+14, 0x1.59d7c28f5c28fp+13, 0x1.09d8d70a3d70ap+14, 0x1.87c4ccccccccdp+13, -0x1.39a1b851eb852p+14,
        0x1.1d71b020c49bap+13, 0x1.100670a3d70a4p+14, 0x1.162b28f5c28f6p+14, -0x1.ec2e28f5c28f6p+13, 0x1.d5a276c8b4396p+12, 0x1.157b51eb851ecp+14,
        0x1.6089e353f7ceep+12, -0x1.66ad0a3d70a3dp+13, 0x1.83c9d2f1a9fbep+12, 0x1.1a4b000000000p+14, 0x1.6f1178d4fdf3bp+11, -0x1.13e926e978d50p+13,
        0x1.41363126e978dp+12, 0x1.1e8d47ae147aep+14, 0x1.4b3b9db22d0e5p+12, -0x1.b95ef9db22d0ep+12, 0x1.0a06ac083126fp+12, 0x1.2250ccccccccdp+14,
        0x1.636a6e978d4fep+12, -0x1.5837c6a7ef9dbp+12, 0x1.b98a45a1cac08p+11, 0x1.25a20a3d70a3dp+14, -0x1.cecf22d0e5604p+12, -0x1.af8d3f7ced917p+11,
        0x1.70cf7ced91687p+11, 0x1.289051eb851ecp+14, 0x1.d75872b020c4ap+11, -0x1.cc5e978d4fdf4p+11, 0x1.3128b43958106p+11, 0x1.2b2b8f5c28f5cp+14,
        0x1.da57f7ced9168p+11, -0x1.5ea74bc6a7efap+11, 0x1.f64f9db22d0e5p+10, 0x1.2d6d99999999ap+14, -0x1.1c09374bc6a7fp+13, -0x1.2988624dd2f1bp+10,
        0x1.a32ea7ef9db23p+10, 0x1.2f670a3d70a3dp+14, 0x1.787a666666666p+11, -0x1.0b5fae147ae14p+11, 0x1.53d999999999ap+10, 0x1.3127ae147ae14p+14,
        0x1.1dc00d1b71759p+7, -0x1.49e54fdf3b646p+10, 0x1.0f23c6a7ef9dbp+10, 0x1.329ba3d70a3d7p+14, -0x1.331d126e978d5p+12, -0x1.28b597f62b6aep+9,
        0x1.b5328f5c28f5cp+9, 0x1.33d7a3d70a3d7p+14, -0x1.fb2404ea4a8c1p+8, -0x1.e333404ea4a8cp+9, 0x1.4dd271de69ad4p+9, 0x1.34e33d70a3d71p+14,
        -0x1.22ad604189375p+12, -0x1.2cb78d4fdf3b6p+8, 0x1.e36c985f06f69p+8, 0x1.35b1000000000p+14, -0x1.500522d0e5604p+12, -0x1.0995b573eab36p+7,
        0x1.317f41f212d77p+8, 0x1.364bf5c28f5c3p+14, -0x1.d3c6d916872b0p+11, -0x1.17ecf41f212d7p+4, 0x1.f432e48e8a71ep+6, 0x1.36aa51eb851ecp+14,
        -0x1.cb726599d0000p+42, 0x1.3c30268000000p+26, 0x1.d66deb851eb85p+14, 0x1.c67765fd8adacp+6, 0x1.210b84c880000p+38, -0x1.0f8ef20000000p+26,
        0x1.95233d70a3d71p+14, 0x1.c87aacd9e83e4p+6, 0x1.f65d58c000000p+32, -0x1.8805ecccccccdp+19, 0x1.5c86b851eb852p+14, 0x1.d3075f6fd21ffp+6,
        -0x1.addd325000000p+31, 0x1.61e9e40000000p+22, 0x1.7eb028f5c28f6p+14, 0x1.f1173eab367a1p+6, 0x1.a2d60bc000000p+29, -0x1.7711c28f5c28fp+13,
        0x1.ad8028f5c28f6p+14, 0x1.1aa24dd2f1aa0p+7, 0x1.8e74e20000000p+26, 0x1.6493400000000p+20, 0x1.daa151eb851ecp+14, 0x1.567525460aa65p+7,
        -0x1.bfc4500000000p+19, 0x1.a35cc00000000p+20, 0x1.1723000000000p+15, 0x1.bdc027525460bp+7, -0x1.5774150000000p+25, 0x1.c69e500000000p+20,
        0x1.51ca47ae147aep+15, 0x1.35513404ea4a9p+8, -0x1.1a2b6e0000000p+26, 0x1.d869b00000000p+20, 0x1.9d98ccccccccdp+15, 0x1.c1f72474538efp+8,
        -0x1.d6b04a0000000p+25, 0x1.a364600000000p+20, 0x1.f66f3851eb852p+15, 0x1.4f995810624ddp+9, -0x1.1904f50000000p+26, 0x1.83a6500000000p+20,
        0x1.2a222e147ae14p+16, 0x1.f56978d4fdf3bp+9, -0x1.63c6bb0000000p+25, 0x1.0194f00000000p+20, 0x1.54ce9eb851eb8p+16, 0x1.7113851eb851fp+10,
        -0x1.34e56c0000000p+25, 0x1.61e4166666666p+19, 0x1.739f47ae147aep+16, 0x1.077ab851eb852p+11, -0x1.2b35d00000000p+24, 0x1.e630400000000p+17,
        0x1.8263570a3d70ap+16, 0x1.6addfbe76c8b4p+11, -0x1.2110a00000000p+24, 0x1.81a9428f5c28fp+16, 0x1.804b7d70a3d71p+16, 0x1.e029f3b645a1dp+11,
        -0x1.0f24480000000p+22, -0x1.9d68a66666666p+17, 0x1.6e6b6147ae148p+16, 0x1.322b16872b021p+12, -0x1.6418c80000000p+22, -0x1.7048a66666666p+17,
        0x1.51d36e147ae14p+16, 0x1.7874d4fdf3b64p+12, -0x1.a3dec00000000p+20, -0x1.fe77800000000p+17, 0x1.2f84ca3d70a3dp+16, 0x1.c1393f7ced917p+12,
        -0x1.9cf9500000000p+20, -0x1.b7c4ccccccccdp+17, 0x1.0a1d59999999ap+16, 0x1.04d06c8b43958p+13, -0x1.fe87133333333p+18, -0x1.a576800000000p+17,
        0x1.c985851eb851fp+15, 0x1.280120c49ba5ep+13, 0x1.d6212cccccccdp+18, -0x1.7efd266666666p+17, 0x1.8277428f5c28fp+15, 0x1.494428f5c28f6p+13,
        -0x1.bf33ecccccccdp+18, -0x1.f2b299999999ap+16, 0x1.453275c28f5c3p+15, 0x1.6820b851eb852p+13, 0x1.60988cccccccdp+17, -0x1.d94119999999ap+16,
        0x1.0f5e6147ae148p+15, 0x1.84c07ae147ae1p+13, 0x1.0973ccccccccdp+17, -0x1.6478fae147ae1p+16, 0x1.c167a3d70a3d7p+14, 0x1.9eae000000000p+13,
        -0x1.4ee0fd70a3d71p+16, -0x1.ec50b851eb852p+15, 0x1.752599999999ap+14, 0x1.b61feb851eb85p+13, 0x1.1317a66666666p+17, -0x1.c48dae147ae14p+15,
        0x1.3423333333333p+14, 0x1.cb50ccccccccdp+13, -0x1.24ac800000000p+15, -0x1.206c51eb851ecp+15, 0x1.fd7370a3d70a4p+13, 0x1.de295c28f5c29p+13,
        0x1.0152b33333333p+16, -0x1.06733d70a3d71p+15, 0x1.a503851eb851fp+13, 0x1.ef163d70a3d71p+13, 0x1.3c5accccccccdp+13, -0x1.6727e147ae148p+14,
        0x1.5c571eb851eb8p+13, 0x1.fe1228f5c28f6p+13, 0x1.9ef1a1cac0831p+12, -0x1.1741f5c28f5c3p+14, 0x1.21aa3126e978dp+13, 0x1.05bae147ae148p+14,
        -0x1.43e3cd35a8588p+9, -0x1.abd55c28f5c29p+13, 0x1.e14cfdf3b645ap+12, 0x1.0bb147ae147aep+14, 0x1.4eb7a3d70a3d7p+14, -0x1.76abeb851eb85p+13,
        0x1.8eafa1cac0831p+12, 0x1.10fc333333333p+14, -0x1.13e5be76c8b44p+12, -0x1.ddc522d0e5604p+12, 0x1.4c5afdf3b645ap+12, 0x1.15a6e147ae148p+14,
        0x1.7f7b22d0e5604p+10, -0x1.9b6ddb22d0e56p+12, 0x1.15b004189374cp+12, 0x1.19d2ae147ae14p+14, 0x1.ef6851eb851ecp+10, -0x1.4783db22d0e56p+12,
        0x1.cdcbbe76c8b44p+11, 0x1.1d82ae147ae14p+14, -0x1.070978d4fdf3bp+10, -0x1.eb836c8b43958p+11, 0x1.7ff820c49ba5ep+11, 0x1.20c2c28f5c28fp+14,
        0x1.6d4e90ff97247p+9, -0x1.9b48083126e98p+11, 0x1.3e3926e978d50p+11, 0x1.239f99999999ap+14, 0x1.a6f8ce703afb8p+8, -0x1.41712f1a9fbe7p+11,
        0x1.06d9810624dd3p+11, 0x1.261fae147ae14p+14, -0x1.f08649ba5e354p+12, -0x1.5b8c083126e98p+10, 0x1.b1de353f7ced9p+10, 0x1.284da3d70a3d7p+14,
        0x1.076c28f5c28f6p+12, -0x1.1e691eb851eb8p+11, 0x1.59926e978d4fep+10, 0x1.2a32ccccccccdp+14, -0x1.676a45a1cac08p+12, -0x1.80b37b4a2339cp+9,
        0x1.11b624dd2f1aap+10, 0x1.2bbe1eb851eb8p+14, 0x1.b81bda5119ce0p+6, -0x1.3a0c6a7ef9db2p+10, 0x1.a4163f141205cp+9, 0x1.2d0d70a3d70a4p+14,
        -0x1.3ba3d70a3d70ap+13, 0x1.ee85f5ad96a6ap+5, 0x1.35827ef9db22dp+9, 0x1.2e11333333333p+14, -0x1.dd8bef9db22d1p+11, -0x1.0d775c28f5c29p+9,
        0x1.6e2a5119ce076p+8, 0x1.2ed9b851eb852p+14, -0x1.e9b89ba5e353fp+11, -0x1.0158476f2a5a4p+6, 0x1.2ddc36113404fp+7, 0x1.2f46147ae147bp+14,
        -0x1.d5c5cda310000p+42, 0x1.9a839a0000000p+26, 0x1.9e7083126e979p+12, 0x1.45f51ac9afe1ep+3, 0x1.fe2410c600000p+36, -0x1.ad9fd40000000p+24,
        0x1.89567ef9db22dp+11, 0x1.4950c5eb313bep+3, -0x1.105e41e000000p+34, 0x1.7138500000000p+23, 0x1.23ac7ae147ae1p+11, 0x1.500bcbe61cfffp+3,
        0x1.c607464000000p+29, -0x1.00a149999999ap+19, 0x1.1185d70a3d70ap+12, 0x1.7d7b5f1bef49dp+3, 0x1.6625f00000000p+23, 0x1.2520a33333333p+19,
        0x1.303ed916872b0p+12, 0x1.d7dd82fd75e20p+3, 0x1.9fd1ce0000000p+26, 0x1.b5ae733333333p+18, 0x1.81958d4fdf3b6p+12, 0x1.48ab6ae7d566dp+4,
        -0x1.0a6b220000000p+23, 0x1.caa7e00000000p+19, 0x1.05e0c28f5c28fp+13, 0x1.fbe2f5989df11p+4, -0x1.2ccbe80000000p+25, 0x1.2d45500000000p+20,
        0x1.827aa3d70a3d7p+13, 0x1.b3fdb4cc25072p+5, -0x1.81ef420000000p+25, 0x1.6366200000000p+20, 0x1.21e551eb851ecp+14, 0x1.9019ce075f6fdp+6,
        -0x1.a4f19f0000000p+25, 0x1.85c3500000000p+20, 0x1.aae1d70a3d70ap+14, 0x1.764b367a0f909p+7, -0x1.bd80110000000p+25, 0x1.8de0b00000000p+20,
        0x1.2dc0051eb851fp+15, 0x1.57fcb923a29c7p+8, -0x1.8639030000000p+25, 0x1.608a300000000p+20, 0x1.927cb851eb852p+15, 0x1.2f4978d4fdf3bp+9,
        -0x1.2edc0d0000000p+25, 0x1.109a100000000p+20, 0x1.f4c04cccccccdp+15, 0x1.f92f3b645a1cbp+9, -0x1.eba3a60000000p+24, 0x1.7e4f500000000p+19,
        0x1.227e851eb851fp+16, 0x1.8b23d70a3d70ap+10, -0x1.c784440000000p+23, 0x1.4110f9999999ap+18, 0x1.3a9a147ae147bp+16, 0x1.228bd70a3d70ap+11,
        -0x1.a16a0c0000000p+23, 0x1.5349400000000p+17, 0x1.41d86147ae148p+16, 0x1.928276c8b4396p+11, -0x1.4a24900000000p+22, -0x1.0e2a47ae147aep+16,
        0x1.39f4147ae147bp+16, 0x1.094a9ba5e353fp+12, -0x1.c9aa800000000p+21, -0x1.f993666666666p+16, 0x1.25c587ae147aep+16, 0x1.4e3bd70a3d70ap+12,
        -0x1.5f1c600000000p+20, -0x1.6129800000000p+17, 0x1.0aba3851eb852p+16, 0x1.95bba1cac0831p+12, -0x1.f786600000000p+19, -0x1.4b28400000000p+17,
        0x1.d8dfc7ae147aep+15, 0x1.dd3e51eb851ecp+12, -0x1.1ff4300000000p+19, -0x1.3207ccccccccdp+17, 0x1.9b6afae147ae1p+15, 0x1.118789374bc6ap+13,
        0x1.a2834cccccccdp+17, -0x1.2579e66666666p+17, 0x1.5fab851eb851fp+15, 0x1.32cc645a1cac1p+13, -0x1.2cdf800000000p+18, -0x1.95784cccccccdp+16,
        0x1.2a684cccccccdp+15, 0x1.51d67ae147ae1p+13, 0x1.e652c00000000p+17, -0x1.8cb2e66666666p+16, 0x1.f5fa51eb851ecp+14, 0x1.6eb2000000000p+13,
        -0x1.92174cccccccdp+16, -0x1.032f75c28f5c3p+16, 0x1.a4da47ae147aep+14, 0x1.88f6a3d70a3d7p+13, 0x1.e8d4e66666666p+16, -0x1.e0a2428f5c28fp+15,
        0x1.5fd48f5c28f5cp+14, 0x1.a100000000000p+13, -0x1.1e4beb851eb85p+15, -0x1.402199999999ap+15, 0x1.25ceeb851eb85p+14, 0x1.b6a399999999ap+13,
        0x1.a6b33d70a3d71p+15, -0x1.1de6b33333333p+15, 0x1.ea111eb851eb8p+13, 0x1.ca3cb851eb852p+13, -0x1.0621978d4fdf4p+13, -0x1.8d9c1eb851eb8p+14,
        0x1.985e28f5c28f6p+13, 0x1.dbc1ae147ae14p+13, 0x1.0825333333333p+15, -0x1.5bdbb851eb852p+14, 0x1.542b0a3d70a3dp+13, 0x1.eb7d1eb851eb8p+13,
        0x1.fbbbb645a1cacp+12, -0x1.edf5333333333p+13, 0x1.1bf6a7ef9db23p+13, 0x1.f97c666666666p+13, -0x1.1674f41f212d7p+9, -0x1.7882000000000p+13,
        0x1.dc64d916872b0p+12, 0x1.0304333333333p+14, -0x1.b9148b4395810p+11, -0x1.292d333333333p+13, 0x1.8ed5810624dd3p+12, 0x1.08a199999999ap+14,
        0x1.68607ae147ae1p+13, -0x1.0b3d645a1cac1p+13, 0x1.4becb43958106p+12, 0x1.0da028f5c28f6p+14, -0x1.c50ca3d70a3d7p+12, -0x1.502bdb22d0e56p+12,
        0x1.152a9374bc6a8p+12, 0x1.1206e147ae148p+14, 0x1.cc232b020c49cp+11, -0x1.467d9db22d0e5p+12, 0x1.cd423d70a3d71p+11, 0x1.15f2851eb851fp+14,
        0x1.d7778d4fdf3b6p+10, -0x1.eac33b645a1cbp+11, 0x1.7e0147ae147aep+11, 0x1.195fd70a3d70ap+14, -0x1.33351a9fbe76dp+12, -0x1.43866e978d4fep+11,
        0x1.3dbc49ba5e354p+11, 0x1.1c62000000000p+14, 0x1.ad6d1b71758e2p+8, -0x1.47a570a3d70a4p+11, 0x1.04edc28f5c28fp+11, 0x1.1f071eb851eb8p+14,
        -0x1.3bdcd916872b0p+12, -0x1.8e9872b020c4ap+10, 0x1.a748f5c28f5c3p+10, 0x1.214a5c28f5c29p+14, -0x1.92d460aa64c30p+6, -0x1.c07199999999ap+10,
        0x1.4e47df3b645a2p+10, 0x1.2338ae147ae14p+14, -0x1.d52ad916872b0p+12, -0x1.539e631f8a090p+9, 0x1.01a820c49ba5ep+10, 0x1.24ca851eb851fp+14,
        0x1.9f75b8bac710dp+9, -0x1.59fe560418937p+10, 0x1.6d7d25460aa65p+9, 0x1.260eeb851eb85p+14, -0x1.1b67ccccccccdp+14, 0x1.e1cc154c985f0p+9,
        0x1.ee2b8bac710cbp+8, 0x1.26f27ae147ae1p+14, -0x1.c4b276c8b4396p+11, -0x1.d209fbe76c8b4p+7, 0x1.435916872b021p+7, 0x1.2794ccccccccdp+14,
        0x1.3054fe2600000p+39, -0x1.69e5e80000000p+22, -0x1.7a2c3c9eecbfbp+8, 0x1.097045e3391fep-1, -0x1.ec5986dc00000p+34, 0x1.d6d1b00000000p+22,
        0x0.0p+0, 0x1.06e9ab29e4d5ep-1, 0x1.3224440000000p+27, -0x1.3f4b666666666p+17, 0x1.a25c779a6b50bp+8, 0x1.22b2512084040p-1,
        0x1.352e898000000p+28, -0x1.d4c28cccccccdp+17, 0x1.6aedab9f559b4p+8, 0x1.62c291e067b44p-1, -0x1.9bf8f10000000p+26, 0x1.720b59999999ap+18,
        0x1.c46bc01a36e2fp+8, 0x1.d25abc0e38a7ep-1, 0x1.bf7a100000000p+23, 0x1.42e08cccccccdp+17, 0x1.bd8aa9930be0ep+9, 0x1.ae132b55ef1fep+0,
        0x1.39b74c0000000p+22, 0x1.27fac66666666p+18, 0x1.7b7d4fdf3b646p+10, 0x1.c544241c3efaep+1, -0x1.4638d00000000p+24, 0x1.2be2666666666p+19,
        0x1.6cdc20c49ba5ep+11, 0x1.0bdd28d002e23p+3, -0x1.4e5f420000000p+25, 0x1.e48c49999999ap+19, 0x1.740e978d4fdf4p+12, 0x1.58ec17ebaf102p+4,
        -0x1.5e4b2d0000000p+25, 0x1.316df00000000p+20, 0x1.6889d70a3d70ap+13, 0x1.bb54e3bcd35a8p+5, -0x1.ab3c7b0000000p+25, 0x1.6f46a00000000p+20,
        0x1.3beed70a3d70ap+14, 0x1.07dd495182a99p+7, -0x1.7641b50000000p+25, 0x1.64bd500000000p+20, 0x1.f2b5f5c28f5c3p+14, 0x1.1ddf8a0902de0p+8,
        -0x1.3d238a0000000p+25, 0x1.3724900000000p+20, 0x1.5fc17ae147ae1p+15, 0x1.1680ff9724745p+9, -0x1.fd57f40000000p+24, 0x1.daf589999999ap+19,
        0x1.c1114cccccccdp+15, 0x1.eb2c189374bc7p+9, -0x1.1dc3780000000p+24, 0x1.0c92ccccccccdp+19, 0x1.0568fd70a3d71p+16, 0x1.8bb54fdf3b646p+10,
        -0x1.96e0a00000000p+23, 0x1.271bd33333333p+18, 0x1.1a2f828f5c28fp+16, 0x1.25f6c8b439581p+11, -0x1.a67ba40000000p+22, 0x1.14da547ae147bp+16,
        0x1.1f64c00000000p+16, 0x1.98d3df3b645a2p+11, -0x1.4941f00000000p+22, -0x1.742647ae147aep+14, 0x1.171a59999999ap+16, 0x1.0cd7db22d0e56p+12,
        -0x1.fe12e00000000p+20, -0x1.f4f9ccccccccdp+16, 0x1.044a5c28f5c29p+16, 0x1.51df3b645a1cbp+12, -0x1.4e57566666666p+19, -0x1.2e15b33333333p+17,
        0x1.d5c2428f5c28fp+15, 0x1.985cf5c28f5c3p+12, -0x1.66d6b00000000p+19, -0x1.04c6c00000000p+17, 0x1.a004c28f5c28fp+15, 0x1.de368b4395810p+12,
        -0x1.193b866666666p+18, -0x1.f123666666666p+16, 0x1.6a8851eb851ecp+15, 0x1.11122f1a9fbe7p+13, -0x1.0875f7ced9168p+13, -0x1.b994333333333p+16,
        0x1.3721570a3d70ap+15, 0x1.315874bc6a7f0p+13, -0x1.9f85e66666666p+16, -0x1.57445eb851eb8p+16, 0x1.08be9eb851eb8p+15, 0x1.4f8170a3d70a4p+13,
        0x1.066a000000000p+17, -0x1.33f75eb851eb8p+16, 0x1.befba3d70a3d7p+14, 0x1.6b6f70a3d70a4p+13, 0x1.b22ef5c28f5c3p+13, -0x1.bc9fe147ae148p+15,
        0x1.7890d70a3d70ap+14, 0x1.84f0a3d70a3d7p+13, -0x1.947cc7ae147aep+15, -0x1.4f1b8f5c28f5cp+15, 0x1.3d7d5c28f5c29p+14, 0x1.9c46000000000p+13,
        0x1.3df3b851eb852p+16, -0x1.398719999999ap+15, 0x1.099a8f5c28f5cp+14, 0x1.b17d851eb851fp+13, 0x1.81c3f5c28f5c3p+14, -0x1.b7b347ae147aep+14,
        0x1.bcc71eb851eb8p+13, 0x1.c48028f5c28f6p+13, -0x1.00b7e66666666p+16, -0x1.1a23eb851eb85p+14, 0x1.76fa51eb851ecp+13, 0x1.d5b0ccccccccdp+13,
        0x1.54e50f5c28f5cp+16, -0x1.6793eb851eb85p+14, 0x1.37b3e353f7ceep+13, 0x1.e53cb851eb852p+13, -0x1.3195147ae147bp+15, -0x1.373d51eb851ecp+13,
        0x1.057110624dd2fp+13, 0x1.f2df5c28f5c29p+13, 0x1.ae725c28f5c29p+14, -0x1.8a57c28f5c28fp+13, 0x1.b7aeac083126fp+12, 0x1.ff4dd70a3d70ap+13,
        -0x1.4ef0a3d70a3d7p+14, -0x1.9b2f0a3d70a3dp+12, 0x1.70edfbe76c8b4p+12, 0x1.052370a3d70a4p+14, 0x1.c3d4666666666p+13, -0x1.f7c3ba5e353f8p+12,
        0x1.33a90624dd2f2p+12, 0x1.0a1470a3d70a4p+14, -0x1.0b095810624ddp+10, -0x1.38fd645a1cac1p+12, 0x1.ffd3645a1cac1p+11, 0x1.0e63ccccccccdp+14,
        -0x1.698f4bc6a7efap+10, -0x1.f9436c8b43958p+11, 0x1.ac86b851eb852p+11, 0x1.12390a3d70a3dp+14, -0x1.ddebdf3b645a2p+12, -0x1.623947ae147aep+11,
        0x1.6453ae147ae14p+11, 0x1.159b333333333p+14, 0x1.794947ae147aep+12, -0x1.b6deb851eb852p+11, 0x1.21a322d0e5604p+11, 0x1.1890b851eb852p+14,
        -0x1.394beb851eb85p+12, -0x1.9e3b22d0e5604p+10, 0x1.d74f4bc6a7efap+10, 0x1.1b0f8f5c28f5cp+14, -0x1.2cae24dd2f1aap+12, -0x1.71b178d4fdf3bp+10,
        0x1.7bfb95810624ep+10, 0x1.1d3a5c28f5c29p+14, -0x1.85a44189374bcp+12, -0x1.149c189374bc7p+10, 0x1.234cac083126fp+10, 0x1.1f07c28f5c28fp+14,
        -0x1.60e472b020c4ap+11, -0x1.277c395810625p+10, 0x1.99dd916872b02p+9, 0x1.207228f5c28f6p+14, -0x1.8957c28f5c28fp+13, 0x1.98c09d495182bp+7,
        0x1.0681de69ad42cp+9, 0x1.2172000000000p+14, -0x1.75a0e978d4fdfp+12, -0x1.2b043fe5c91d1p+6, 0x1.96cd42c3c9eedp+7, 0x1.221828f5c28f6p+14,
        -0x1.399af21500000p+36, 0x1.19e6500000000p+20, 0x1.c926fe718a86dp+5, 0x1.08852384ae3eep-8, -0x1.9a01e00000000p+24, -0x1.4fa0b0a3d70a4p+16,
        0x1.5e8ac5c13fd0dp+4, 0x1.434d65412af63p-8, 0x1.8590520000000p+26, -0x1.87f4570a3d70ap+15, 0x0.0p+0, 0x1.9b79c7dbe6092p-8,
        -0x1.7f0da40000000p+23, 0x1.295947ae147aep+14, 0x0.0p+0, 0x1.25e94462ec9a8p-8, 0x1.7c70a00000000p+20, 0x1.2e213f7ced917p+11,
        0x1.1ea135daad602p+3, 0x1.25e94462ec9a8p-7, -0x1.7e52ecccccccdp+18, 0x1.ac33851eb851fp+13, 0x1.335859c8c9321p+4, 0x1.76bc9fd8f8d51p-6,
        -0x1.4929266666666p+19, 0x1.0df4666666666p+15, 0x1.da75bd512ec6cp+5, 0x1.5d0500f0c0c7ep-4, -0x1.294c140000000p+22, 0x1.a778666666666p+16,
        0x1.91d096bb98c7ep+7, 0x1.7e8b347c088f2p-2, -0x1.19b5100000000p+23, 0x1.e96559999999ap+17, 0x1.6242de00d1b71p+9, 0x1.c22a90cd423d9p+0,
        -0x1.4172d20000000p+24, 0x1.05913cccccccdp+19, 0x1.127395810624ep+11, 0x1.dba012599ed7cp+2, -0x1.c2316a0000000p+24, 0x1.9d29d33333333p+19,
        0x1.6bd5810624dd3p+12, 0x1.b3b17acc4ef89p+4, -0x1.2096750000000p+25, 0x1.116d400000000p+20, 0x1.899dc28f5c28fp+13, 0x1.4a0c95bff0457p+6,
        -0x1.f4d3860000000p+24, 0x1.1341700000000p+20, 0x1.6147d70a3d70ap+14, 0x1.a21318fc50481p+7, -0x1.dde2fc0000000p+24, 0x1.00b5000000000p+20,
        0x1.0cc8000000000p+15, 0x1.c02cb923a29c7p+8, -0x1.39502a0000000p+24, 0x1.6ae0833333333p+19, 0x1.666ed1eb851ecp+15, 0x1.a3e6a4a8c154dp+9,
        -0x1.a1d7580000000p+23, 0x1.d35b8cccccccdp+18, 0x1.abcd19999999ap+15, 0x1.5e15916872b02p+10, -0x1.14b0600000000p+23, 0x1.009099999999ap+18,
        0x1.d72b4cccccccdp+15, 0x1.0a1147ae147aep+11, -0x1.88f09c0000000p+22, 0x1.a904000000000p+16, 0x1.e6d5c7ae147aep+15, 0x1.7795d2f1a9fbep+11,
        -0x1.f557400000000p+20, -0x1.753ef0a3d70a4p+15, 0x1.dbe6800000000p+15, 0x1.f331d2f1a9fbep+11, -0x1.dc08100000000p+20, -0x1.02041c28f5c29p+16,
        0x1.bf99eb851eb85p+15, 0x1.3b596872b020cp+12, -0x1.cbac133333333p+19, -0x1.867ad47ae147bp+16, 0x1.999fb851eb852p+15, 0x1.7f40f1a9fbe77p+12,
        -0x1.715459999999ap+17, -0x1.b624b33333333p+16, 0x1.6d3f570a3d70ap+15, 0x1.c2edd2f1a9fbep+12, -0x1.2975133333333p+18, -0x1.669a1c28f5c29p+16,
        0x1.40cfdc28f5c29p+15, 0x1.024f89374bc6ap+13, -0x1.a06a051eb851fp+15, -0x1.50420cccccccdp+16, 0x1.165bc28f5c28fp+15, 0x1.21c616872b021p+13,
        -0x1.d922000000000p+14, -0x1.1617400000000p+16, 0x1.ddd78f5c28f5cp+14, 0x1.3f57eb851eb85p+13, 0x1.08cba3d70a3d7p+15, -0x1.d4fb7ae147ae1p+15,
        0x1.97681eb851eb8p+14, 0x1.5ad71eb851eb8p+13, 0x1.87617ae147ae1p+14, -0x1.7311ae147ae14p+15, 0x1.5a1d47ae147aep+14, 0x1.742970a3d70a4p+13,
        0x1.ed19eb851eb85p+14, -0x1.29ce8f5c28f5cp+15, 0x1.25c10a3d70a3dp+14, 0x1.8b62147ae147bp+13, -0x1.194e000000000p+16, -0x1.9410b851eb852p+14,
        0x1.f2d9ae147ae14p+13, 0x1.a09947ae147aep+13, 0x1.15beb5c28f5c3p+16, -0x1.be158f5c28f5cp+14, 0x1.a30a147ae147bp+13, 0x1.b3f63d70a3d71p+13,
        0x1.266d1eb851eb8p+12, -0x1.1c583d70a3d71p+14, 0x1.603bae147ae14p+13, 0x1.c53799999999ap+13, -0x1.0c45e147ae148p+14, -0x1.a65beb851eb85p+13,
        0x1.2a8904189374cp+13, 0x1.d4dd0a3d70a3dp+13, 0x1.0a711eb851eb8p+14, -0x1.9b94f5c28f5c3p+13, 0x1.f5e55c28f5c29p+12, 0x1.e2ffae147ae14p+13,
        -0x1.c8040c49ba5e3p+12, -0x1.1124083126e98p+13, 0x1.a580e56041893p+12, 0x1.ef90e147ae148p+13, 0x1.5f6f333333333p+13, -0x1.05f589374bc6ap+13,
        0x1.617ba5e353f7dp+12, 0x1.fad547ae147aep+13, -0x1.904fa9fbe76c9p+12, -0x1.49cb5c28f5c29p+12, 0x1.28f8d4fdf3b64p+12, 0x1.0266a3d70a3d7p+14,
        -0x1.fdd9a1cac0831p+11, -0x1.20ae6a7ef9db2p+12, 0x1.f1c3126e978d5p+11, 0x1.06dca3d70a3d7p+14, 0x1.69889374bc6a8p+12, -0x1.1a7f26e978d50p+12,
        0x1.9af0e56041893p+11, 0x1.0ac9147ae147bp+14, -0x1.805147ae147aep+13, -0x1.f94c6a7ef9db2p+10, 0x1.543c000000000p+11, 0x1.0e2eb851eb852p+14,
        0x1.cc86e978d4fdfp+10, -0x1.84a7df3b645a2p+11, 0x1.12665e353f7cfp+11, 0x1.112ba3d70a3d7p+14, 0x1.ff0ae147ae148p+9, -0x1.17ac72b020c4ap+11,
        0x1.b05a1cac08312p+10, 0x1.13a30a3d70a3dp+14, -0x1.a7abc28f5c28fp+13, -0x1.7d7e5c91d14e4p+8, 0x1.56f8e56041893p+10, 0x1.15aff5c28f5c3p+14,
        -0x1.027eac083126fp+12, -0x1.5f70000000000p+10, 0x1.eaa30be0ded29p+9, 0x1.176651eb851ecp+14, -0x1.6f807ae147ae1p+13, -0x1.c13020c49ba5ep+6,
        0x1.313096bb98c7ep+9, 0x1.1896666666666p+14, -0x1.df0f0a3d70a3dp+12, -0x1.68de54b48d3aep+4, 0x1.f5166cf41f213p+7, 0x1.1954f5c28f5c3p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        -0x1.aebfd70a3d70ap+14, 0x1.551460aa64c30p+8, 0x0.0p+0, 0x0.0p+0, -0x1.017de66666666p+17, 0x1.586cb43958106p+11,
        0x1.18d62bf11f927p+0, 0x1.60b18a6aec4bep-10, -0x1.11de166666666p+19, 0x1.e8308f5c28f5cp+13, 0x1.b96c4c5974e66p+3, 0x1.9420be9175b3bp-6,
        -0x1.32eaa80000000p+21, 0x1.0e44d1eb851ecp+16, 0x1.ac7dbf487fcb9p+6, 0x1.0fde2ef4e0115p-2, -0x1.7236d40000000p+22, 0x1.7bd00cccccccdp+17,
        0x1.2678f5c28f5c3p+9, 0x1.027e1fc08fa7bp+1, -0x1.87b1e80000000p+23, 0x1.9952600000000p+18, 0x1.14f51eb851eb8p+11, 0x1.52afcce1c5825p+3,
        -0x1.19ccd20000000p+24, 0x1.3937f66666666p+19, 0x1.805251eb851ecp+12, 0x1.4a19e83e425afp+5, -0x1.09e5ba0000000p+24, 0x1.5e83833333333p+19,
        0x1.931f99999999ap+13, 0x1.ec92f1a9fbe77p+6, -0x1.17aa560000000p+24, 0x1.69272cccccccdp+19, 0x1.5475ccccccccdp+14, 0x1.25fe0ded288cep+8,
        -0x1.7f2eb00000000p+23, 0x1.150ee33333333p+19, 0x1.ea39e147ae148p+14, 0x1.2975a5119ce07p+9, -0x1.2d03d00000000p+23, 0x1.99d7666666666p+18,
        0x1.35d851eb851ecp+15, 0x1.06196872b020cp+10, -0x1.72ef000000000p+22, 0x1.d550333333333p+17, 0x1.6458000000000p+15, 0x1.9fa851eb851ecp+10,
        -0x1.e4ce980000000p+21, 0x1.c577800000000p+16, 0x1.7c1347ae147aep+15, 0x1.2eaac083126e9p+11, -0x1.b943000000000p+20, 0x1.98f199999999ap+13,
        0x1.7f03947ae147bp+15, 0x1.9c1e0c49ba5e3p+11, -0x1.9538200000000p+20, -0x1.e95c000000000p+13, 0x1.72a6051eb851fp+15, 0x1.09c8189374bc7p+12,
        -0x1.48c8066666666p+19, -0x1.d259b33333333p+15, 0x1.5af30f5c28f5cp+15, 0x1.48b52f1a9fbe7p+12, -0x1.e31b8cccccccdp+17, -0x1.16ef947ae147bp+16,
        0x1.3ba0e147ae148p+15, 0x1.885c7ae147ae1p+12, -0x1.8eeed9999999ap+17, -0x1.fbbfc28f5c28fp+15, 0x1.1a70570a3d70ap+15, 0x1.c723c6a7ef9dbp+12,
        -0x1.c96899999999ap+16, -0x1.d4f9fae147ae1p+15, 0x1.f30e0a3d70a3dp+14, 0x1.02088f5c28f5cp+13, -0x1.6f888f5c28f5cp+14, -0x1.aa89ae147ae14p+15,
        0x1.b386ccccccccdp+14, 0x1.1f1a4189374bcp+13, 0x1.81c24cccccccdp+15, -0x1.75dc6b851eb85p+15, 0x1.78e65c28f5c29p+14, 0x1.3a707ae147ae1p+13,
        -0x1.c3d8666666666p+16, -0x1.f2b3d70a3d70ap+14, 0x1.45a370a3d70a4p+14, 0x1.53eb1eb851eb8p+13, 0x1.fb054cccccccdp+16, -0x1.2cc13d70a3d71p+15,
        0x1.16551eb851eb8p+14, 0x1.6ba651eb851ecp+13, -0x1.7dd4e147ae148p+16, -0x1.202bccccccccdp+14, 0x1.dd10a3d70a3d7p+13, 0x1.81363d70a3d71p+13,
        0x1.9649ccccccccdp+15, -0x1.7d11c28f5c28fp+14, 0x1.969f0a3d70a3dp+13, 0x1.953ce147ae148p+13, -0x1.fc7d95810624ep+12, -0x1.e27a51eb851ecp+13,
        0x1.58927ae147ae1p+13, 0x1.a737ae147ae14p+13, 0x1.418bc28f5c28fp+13, -0x1.aef8147ae147bp+13, 0x1.250b810624dd3p+13, 0x1.b79851eb851ecp+13,
        -0x1.fdce20c49ba5ep+12, -0x1.3497851eb851fp+13, 0x1.f1ad6872b020cp+12, 0x1.c65e8f5c28f5cp+13, -0x1.6975d78811b1ep+6, -0x1.1173d4fdf3b64p+13,
        0x1.a4e20c49ba5e3p+12, 0x1.d3b8f5c28f5c3p+13, 0x1.888374bc6a7f0p+10, -0x1.c069eb851eb85p+12, 0x1.617ce978d4fdfp+12, 0x1.dfa3c28f5c28fp+13,
        -0x1.3f92c083126e9p+10, -0x1.5a3c28f5c28f6p+12, 0x1.2849645a1cac1p+12, 0x1.ea38666666666p+13, -0x1.40c9916872b02p+11, -0x1.1351a9fbe76c9p+12,
        0x1.eee04189374bcp+11, 0x1.f397ae147ae14p+13, -0x1.dda45a1cac083p+10, -0x1.c8c2c8b439581p+11, 0x1.99b1b22d0e560p+11, 0x1.fbd4ccccccccdp+13,
        -0x1.17bf3d70a3d71p+13, -0x1.2a27c6a7ef9dbp+11, 0x1.4f74dd2f1a9fcp+11, 0x1.017e0a3d70a3dp+14, -0x1.65ff22d0e5604p+11, -0x1.479ea7ef9db23p+11,
        0x1.097bb645a1cacp+11, 0x1.048f47ae147aep+14, -0x1.4f67916872b02p+12, -0x1.be6c28f5c28f6p+10, 0x1.945883126e979p+10, 0x1.070d851eb851fp+14,
        -0x1.38689ba5e353fp+12, -0x1.5ece24dd2f1aap+10, 0x1.24e47ae147ae1p+10, 0x1.0905e147ae148p+14, -0x1.2da6eb851eb85p+14, 0x1.b9abf487fcb92p+8,
        0x1.8548aa64c2f83p+9, 0x1.0a7a5c28f5c29p+14, -0x1.23a14dd2f1aa0p+13, -0x1.47243d46b26c0p+6, 0x1.365f559b3d07dp+8, 0x1.0b73ae147ae14p+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.bd73851eb851fp+9, 0x1.1b1306a2b1705p+5, 0x0.0p+0, 0x0.0p+0,
        -0x1.f5bb5c28f5c29p+15, 0x1.9710e56041893p+10, 0x1.d18d6909aed57p-3, 0x1.d6420704adc40p-12, -0x1.4900400000000p+17, 0x1.1149666666666p+13,
        0x1.678a0902de00dp+3, 0x1.f3a62a76a11c2p-6, -0x1.54d6c00000000p+20, 0x1.830ba8f5c28f6p+15, 0x1.7a50e02214270p+6, 0x1.645e0b4e11dbdp-2,
        -0x1.80f7200000000p+21, 0x1.00d7e66666666p+17, 0x1.2040a3d70a3d7p+9, 0x1.6f1a1986b9c30p+1, -0x1.5f26540000000p+22, 0x1.f52d733333333p+17,
        0x1.048dfbe76c8b4p+11, 0x1.cea32f4491299p+3, -0x1.e932d40000000p+22, 0x1.6d6ff33333333p+18, 0x1.50cfa9fbe76c9p+12, 0x1.a0d24f227d029p+5,
        -0x1.ecd3040000000p+22, 0x1.93cf0cccccccdp+18, 0x1.4de6147ae147bp+13, 0x1.215ad42c3c9efp+7, -0x1.9694280000000p+22, 0x1.722c333333333p+18,
        0x1.0d15a3d70a3d7p+14, 0x1.45d7e90ff9724p+8, -0x1.72f7a00000000p+22, 0x1.3e6b99999999ap+18, 0x1.75fa000000000p+14, 0x1.3879e83e425afp+9,
        -0x1.c526480000000p+21, 0x1.9b92266666666p+17, 0x1.cfe547ae147aep+14, 0x1.0971a9fbe76c9p+10, -0x1.2d26380000000p+21, 0x1.f90b800000000p+16,
        0x1.06f81eb851eb8p+15, 0x1.98346a7ef9db2p+10, -0x1.cb94b00000000p+20, 0x1.1a122b851eb85p+16, 0x1.1855d1eb851ecp+15, 0x1.22c3439581062p+11,
        -0x1.0923200000000p+20, 0x1.0a2cccccccccdp+14, 0x1.1c03ae147ae14p+15, 0x1.861bd70a3d70ap+11, -0x1.c1bb600000000p+18, -0x1.2d3fae147ae14p+14,
        0x1.13d4147ae147bp+15, 0x1.f21e353f7ced9p+11, -0x1.a7ff933333333p+18, -0x1.94b85c28f5c29p+14, 0x1.048a4cccccccdp+15, 0x1.317eb851eb852p+12,
        -0x1.0359ccccccccdp+17, -0x1.35e4d1eb851ecp+15, 0x1.e15b333333333p+14, 0x1.6b1395810624ep+12, -0x1.182ef33333333p+17, -0x1.1aa12e147ae14p+15,
        0x1.b4dfc28f5c28fp+14, 0x1.a436d4fdf3b64p+12, -0x1.0327e66666666p+15, -0x1.24fdbd70a3d71p+15, 0x1.873f851eb851fp+14, 0x1.dc15f7ced9168p+12,
        -0x1.21ae028f5c28fp+16, -0x1.dee48f5c28f5cp+14, 0x1.5aa1851eb851fp+14, 0x1.08de1a9fbe76dp+13, 0x1.bd90c28f5c28fp+15, -0x1.fe4f333333333p+14,
        0x1.2fda0a3d70a3dp+14, 0x1.22610624dd2f2p+13, -0x1.e3d90a3d70a3dp+15, -0x1.417828f5c28f6p+14, 0x1.09b1d70a3d70ap+14, 0x1.3a3d1eb851eb8p+13,
        0x1.7beaccccccccdp+13, -0x1.59bb28f5c28f6p+14, 0x1.cdc0ccccccccdp+13, 0x1.50ad333333333p+13, 0x1.a32370a3d70a4p+13, -0x1.19215c28f5c29p+14,
        0x1.8ddb99999999ap+13, 0x1.655570a3d70a4p+13, -0x1.e9671eb851eb8p+14, -0x1.7912e147ae148p+13, 0x1.57763d70a3d71p+13, 0x1.785399999999ap+13,
        0x1.2ca9eb851eb85p+15, -0x1.cf115c28f5c29p+13, 0x1.2580c49ba5e35p+13, 0x1.89cdd70a3d70ap+13, -0x1.09f247ae147aep+15, -0x1.99b20c49ba5e3p+12,
        0x1.f7ceed916872bp+12, 0x1.998399999999ap+13, 0x1.2b6ca7ef9db23p+12, -0x1.1860ef9db22d1p+13, 0x1.ad2f374bc6a7fp+12, 0x1.a7fef5c28f5c3p+13,
        0x1.2ee624dd2f1aap+11, -0x1.b0a8d916872b0p+12, 0x1.67e778d4fdf3bp+12, 0x1.b4d5333333333p+13, 0x1.5dc21cac08312p+10, -0x1.545747ae147aep+12,
        0x1.2e70e147ae148p+12, 0x1.c03aa3d70a3d7p+13, -0x1.27ee70a3d70a4p+14, -0x1.5e977ced91687p+11, 0x1.fca6560418937p+11, 0x1.ca58000000000p+13,
        0x1.d544395810625p+10, -0x1.1994624dd2f1bp+12, 0x1.9d2a147ae147bp+11, 0x1.d34f5c28f5c29p+13, -0x1.0860ccccccccdp+11, -0x1.7c50ed916872bp+11,
        0x1.46dd4fdf3b646p+11, 0x1.dac228f5c28f6p+13, -0x1.590eb851eb852p+13, -0x1.8b82b020c49bap+10, 0x1.00a28f5c28f5cp+11, 0x1.e0f747ae147aep+13,
        -0x1.73790a3d70a3dp+13, -0x1.46a73b645a1cbp+10, 0x1.791e560418937p+10, 0x1.e60b5c28f5c29p+13, -0x1.5a300a3d70a3dp+14, 0x1.317a36e2eb1c4p+7,
        0x1.dc990624dd2f2p+9, 0x1.e9c9eb851eb85p+13, -0x1.2bf28f5c28f5cp+13, -0x1.b3346dc5d6388p+7, 0x1.5a9089a027525p+8, 0x1.ec19c28f5c28fp+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.9b3d1eb851eb8p+10, 0x1.01f46b26bf877p+6,
        0x0.0p+0, 0x0.0p+0, -0x1.41be8f5c28f5cp+13, 0x1.5b844d013a92ap+9, 0x1.26878fabda0e0p-1, 0x1.d6420de3e5ba8p-10,
        -0x1.f19ae66666666p+16, 0x1.7eab126e978d5p+12, 0x1.148765ba6efc3p+3, 0x1.1e903e511e80ap-5, -0x1.9640c66666666p+18, 0x1.73fcccccccccdp+14,
        0x1.4aa5bea0ba1f5p+6, 0x1.c036f20494ba3p-2, -0x1.3278f00000000p+20, 0x1.09a2000000000p+16, 0x1.a4aa2339c0ebfp+8, 0x1.7e15a8deb0faep+1,
        -0x1.fc1e600000000p+20, 0x1.e6434cccccccdp+16, 0x1.6b9c189374bc7p+10, 0x1.bfb2aae297397p+3, -0x1.6214480000000p+21, 0x1.5d73333333333p+17,
        0x1.c0084189374bcp+11, 0x1.7a66612839043p+5, -0x1.508ad80000000p+21, 0x1.7c4b8cccccccdp+17, 0x1.af1dcac083127p+12, 0x1.f4a6666666666p+6,
        -0x1.462ff00000000p+21, 0x1.78c6a66666666p+17, 0x1.577a666666666p+13, 0x1.1056bb98c7e28p+8, -0x1.fd57d00000000p+20, 0x1.38ffccccccccdp+17,
        0x1.de695c28f5c29p+13, 0x1.0046d5cfaacdap+9, -0x1.8028600000000p+20, 0x1.daf5000000000p+16, 0x1.2bdfae147ae14p+14, 0x1.ade3d70a3d70ap+9,
        -0x1.4aeaf00000000p+20, 0x1.5891851eb851fp+16, 0x1.5b9dc28f5c28fp+14, 0x1.498f7ced91687p+10, -0x1.0a2fdcccccccdp+19, 0x1.2409e66666666p+15,
        0x1.7933e147ae148p+14, 0x1.d683439581062p+10, -0x1.26c1bcccccccdp+19, 0x1.9222ae147ae14p+14, 0x1.8645147ae147bp+14, 0x1.3c40395810625p+11,
        -0x1.29bc99999999ap+18, 0x1.529d810624dd3p+10, 0x1.86280a3d70a3dp+14, 0x1.964ba5e353f7dp+11, -0x1.d5bf59999999ap+17, -0x1.ea52b43958106p+12,
        0x1.79b247ae147aep+14, 0x1.f637f7ced9168p+11, -0x1.37c60f5c28f5cp+16, -0x1.1f6ea3d70a3d7p+14, 0x1.64b3333333333p+14, 0x1.2ccac8b439581p+12,
        -0x1.a2bc5c28f5c29p+15, -0x1.2b2899999999ap+14, 0x1.4ae2b851eb852p+14, 0x1.5edba1cac0831p+12, -0x1.74a1b851eb852p+16, -0x1.fdcef5c28f5c3p+13,
        0x1.2fa3eb851eb85p+14, 0x1.9098189374bc7p+12, -0x1.281922d0e5604p+12, -0x1.41771eb851eb8p+14, 0x1.12553d70a3d71p+14, 0x1.c15fef9db22d1p+12,
        -0x1.f6c8f5c28f5c3p+13, -0x1.0ba7b851eb852p+14, 0x1.e9e4666666666p+13, 0x1.f021b22d0e560p+12, -0x1.0503333333333p+11, -0x1.eb33c28f5c28fp+13,
        0x1.b2e47ae147ae1p+13, 0x1.0e57000000000p+13, -0x1.1e1770a3d70a4p+15, -0x1.6672e147ae148p+13, 0x1.7ff67ae147ae1p+13, 0x1.235ad70a3d70ap+13,
        0x1.030f147ae147bp+14, -0x1.ae871eb851eb8p+13, 0x1.4e8e7ae147ae1p+13, 0x1.3712c28f5c28fp+13, -0x1.b0f3126e978d5p+11, -0x1.2f12ae147ae14p+13,
        0x1.21d13126e978dp+13, 0x1.492451eb851ecp+13, -0x1.7032395810625p+12, -0x1.f6b553f7ced91p+12, 0x1.f68ca3d70a3d7p+12, 0x1.59cef5c28f5c3p+13,
        -0x1.746ab851eb852p+13, -0x1.932fae147ae14p+12, 0x1.b053f3b645a1dp+12, 0x1.69111eb851eb8p+13, 0x1.5d2a3d70a3d71p+8, -0x1.9ae2560418937p+12,
        0x1.6e29645a1cac1p+12, 0x1.76e1ae147ae14p+13, -0x1.d9a3db22d0e56p+12, -0x1.2518b43958106p+12, 0x1.32be666666666p+12, 0x1.831d333333333p+13,
        -0x1.5563d70a3d70ap+13, -0x1.d3b5c28f5c28fp+11, 0x1.faeac8b439581p+11, 0x1.8de7333333333p+13, 0x1.00ab6c8b43958p+12, -0x1.1a6d1a9fbe76dp+12,
        0x1.94c3c6a7ef9dbp+11, 0x1.973028f5c28f6p+13, -0x1.487ec28f5c28fp+14, -0x1.0caa7ef9db22dp+10, 0x1.40043126e978dp+11, 0x1.9ed5851eb851fp+13,
        -0x1.4a00000000000p+13, -0x1.1392b851eb852p+11, 0x1.d316353f7ced9p+10, 0x1.a53ab851eb852p+13, -0x1.738851eb851ecp+14, -0x1.9ce631f8a0903p+6,
        0x1.2703020c49ba6p+10, 0x1.a9d028f5c28f6p+13, -0x1.d778666666666p+13, -0x1.3d154a7f8012ep+3, 0x1.dcb7f62b6ae7dp+8, 0x1.acb1d70a3d70ap+13,
    },
    {
        0x1.cb7639063c000p+47, -0x1.3086ec6000000p+31, -0x1.0bc499999999ap+17, 0x1.4ade5e353f7cfp+12, -0x1.1dacdb90f0000p+43, 0x1.19918b0000000p+31,
        0x0.0p+0, 0x1.4ac11eb851eb8p+12, -0x1.420e711000000p+34, 0x1.c15c680000000p+21, 0x1.13e719999999ap+17, 0x1.4bd370a3d70a4p+12,
        0x1.3ff5be8800000p+32, -0x1.2938fa0000000p+23, 0x1.0b07266666666p+17, 0x1.4eb1db22d0e56p+12, 0x1.b28a3fa000000p+30, -0x1.dea0180000000p+21,
        0x1.ff1dccccccccdp+16, 0x1.53fbef9db22d1p+12, 0x1.106ee90000000p+26, -0x1.5dfba66666666p+17, 0x1.f68599999999ap+16, 0x1.5c71d70a3d70ap+12,
        -0x1.0db2684000000p+28, 0x1.3fd7500000000p+19, 0x1.f66299999999ap+16, 0x1.690bfbe76c8b4p+12, -0x1.466e090000000p+25, -0x1.530c133333333p+18,
        0x1.f1b499999999ap+16, 0x1.7aa79db22d0e5p+12, -0x1.64efe10000000p+25, -0x1.34028cccccccdp+18, 0x1.e58c666666666p+16, 0x1.919a624dd2f1bp+12,
        -0x1.a063600000000p+20, -0x1.08a21cccccccdp+19, 0x1.d4a9000000000p+16, 0x1.ae3bef9db22d1p+12, -0x1.582ce80000000p+25, -0x1.97f4b33333333p+17,
        0x1.c071ccccccccdp+16, 0x1.d083645a1cac1p+12, -0x1.2e18860000000p+23, -0x1.01052cccccccdp+19, 0x1.a5ec666666666p+16, 0x1.f880f1a9fbe77p+12,
        -0x1.5acc640000000p+23, -0x1.b70b000000000p+18, 0x1.8459266666666p+16, 0x1.127b439581062p+13, -0x1.0e8f5c0000000p+22, -0x1.caeac00000000p+18,
        0x1.5f3fa147ae148p+16, 0x1.2a7e16872b021p+13, -0x1.97a71c0000000p+22, -0x1.6a732cccccccdp+18, 0x1.3803400000000p+16, 0x1.4390f5c28f5c3p+13,
        -0x1.000db00000000p+20, -0x1.7f2c19999999ap+18, 0x1.0f36a66666666p+16, 0x1.5d1370a3d70a4p+13, -0x1.6b3b000000000p+20, -0x1.2a47933333333p+18,
        0x1.ce6f1eb851eb8p+15, 0x1.7615c28f5c28fp+13, -0x1.f5d8ecccccccdp+18, -0x1.fa6fb33333333p+17, 0x1.844e47ae147aep+15, 0x1.8e1cccccccccdp+13,
        0x1.c505f9999999ap+18, -0x1.aae7c00000000p+17, 0x1.4119eb851eb85p+15, 0x1.a49ee147ae148p+13, -0x1.3205d9999999ap+18, -0x1.22c0e66666666p+17,
        0x1.080c428f5c28fp+15, 0x1.b94c666666666p+13, 0x1.810cd6a161e4fp+9, -0x1.dd7a19999999ap+16, 0x1.aeea47ae147aep+14, 0x1.cc32a3d70a3d7p+13,
        0x1.19e64cccccccdp+17, -0x1.76095eb851eb8p+16, 0x1.5be6b851eb852p+14, 0x1.dd207ae147ae1p+13, 0x1.35dce66666666p+17, -0x1.178c47ae147aep+16,
        0x1.1839f5c28f5c3p+14, 0x1.ec1d1eb851eb8p+13, 0x1.12735c28f5c29p+14, -0x1.7e91947ae147bp+15, 0x1.c588ccccccccdp+13, 0x1.f95828f5c28f6p+13,
        0x1.58e0828f5c28fp+16, -0x1.3422428f5c28fp+15, 0x1.6f75851eb851fp+13, 0x1.0288147ae147bp+14, -0x1.ee046147ae148p+15, -0x1.79f428f5c28f6p+14,
        0x1.2ae85e353f7cfp+13, 0x1.07aeccccccccdp+14, 0x1.6644266666666p+16, -0x1.858e0a3d70a3dp+14, 0x1.e2b7b645a1cacp+12, 0x1.0c3e7ae147ae1p+14,
        -0x1.be46ccccccccdp+13, -0x1.ae1d0a3d70a3dp+13, 0x1.88369fbe76c8bp+12, 0x1.102e8f5c28f5cp+14, 0x1.7cd7333333333p+14, -0x1.88a08f5c28f5cp+13,
        0x1.40d3604189375p+12, 0x1.13acb851eb852p+14, 0x1.ab76b851eb852p+10, -0x1.054416872b021p+13, 0x1.06ea6e978d4fep+12, 0x1.16b9ccccccccdp+14,
        -0x1.9095b22d0e560p+10, -0x1.8ec5374bc6a7fp+12, 0x1.b10ed916872b0p+11, 0x1.196c0a3d70a3dp+14, 0x1.53a75c28f5c29p+13, -0x1.62844189374bcp+12,
        0x1.62ed374bc6a7fp+11, 0x1.1bcaf5c28f5c3p+14, 0x1.e6f5604189375p+10, -0x1.d3f1d2f1a9fbep+11, 0x1.24e3a5e353f7dp+11, 0x1.1ddbeb851eb85p+14,
        -0x1.332204189374cp+12, -0x1.3da9f3b645a1dp+11, 0x1.e7e3851eb851fp+10, 0x1.1fb07ae147ae1p+14, 0x1.d4ce4189374bcp+12, -0x1.6a87020c49ba6p+11,
        0x1.91b999999999ap+10, 0x1.214f7ae147ae1p+14, -0x1.a1bdbe76c8b44p+12, -0x1.24dea7ef9db23p+10, 0x1.4dc73b645a1cbp+10, 0x1.22b628f5c28f6p+14,
        0x1.3b96560418937p+11, -0x1.b6c6c8b439581p+10, 0x1.124eb851eb852p+10, 0x1.23f6eb851eb85p+14, 0x1.1aa91d14e3bcdp+7, -0x1.18d4bc6a7ef9ep+10,
        0x1.bdaaa30553261p+9, 0x1.250751eb851ecp+14, -0x1.2a9fced916873p+9, -0x1.9ce6a4a8c154dp+9, 0x1.6d17b15b573ebp+9, 0x1.25f30a3d70a3dp+14,
        -0x1.57b3e76c8b439p+10, -0x1.2e3ca57a786c2p+9, 0x1.288669ad42c3dp+9, 0x1.26be7ae147ae1p+14, -0x1.ecd6fd21ff2e5p+7, -0x1.2c11e1b089a02p+9,
        0x1.d4a5604189375p+8, 0x1.276b3d70a3d71p+14, -0x1.a75ad916872b0p+11, -0x1.5df41f212d773p+7, 0x1.698295e9e1b09p+8, 0x1.27f8666666666p+14,
        0x1.16f2e147ae148p+10, -0x1.25d5b8bac710dp+9, 0x1.f378fc504816fp+7, 0x1.286a0a3d70a3dp+14, -0x1.715e978d4fdf4p+12, 0x1.3fd2b020c49bap+8,
        0x1.524f0068db8bbp+7, 0x1.28b67ae147ae1p+14, -0x1.8b08b43958106p+10, -0x1.de4fa58f7121bp+5, 0x1.efb2df505d0fap+5, 0x1.28eeccccccccdp+14,
        0x1.b3083959b0000p+44, -0x1.ebe0050000000p+26, 0x1.ad9ee66666666p+16, 0x1.6245a9fbe76c9p+11, -0x1.67c40dd4a0000p+41, 0x1.46f360a000000p+29,
        0x1.022d733333333p+17, 0x1.6285fbe76c8b4p+11, 0x1.68b7f82700000p+36, -0x1.c273b90000000p+25, 0x1.3db799999999ap+17, 0x1.651624dd2f1aap+11,
        -0x1.4403a99000000p+32, 0x1.81a9140000000p+22, 0x1.2f0a800000000p+17, 0x1.6b61374bc6a7fp+11, 0x1.3a52522000000p+29, -0x1.1400300000000p+20,
        0x1.31d38cccccccdp+17, 0x1.77e50624dd2f2p+11, -0x1.54673cc000000p+29, 0x1.4152700000000p+20, 0x1.317419999999ap+17, 0x1.8c6a4dd2f1aa0p+11,
        0x1.ee04ca0000000p+24, -0x1.845ef33333333p+19, 0x1.2f39c00000000p+17, 0x1.ab24189374bc7p+11, -0x1.6329d10000000p+25, -0x1.80a9d9999999ap+18,
        0x1.2955400000000p+17, 0x1.d5310e5604189p+11, -0x1.5fc9d00000000p+24, -0x1.c2d9a66666666p+18, 0x1.2289266666666p+17, 0x1.06086e978d4fep+12,
        -0x1.3e8aef0000000p+26, -0x1.0e9d266666666p+17, 0x1.19e659999999ap+17, 0x1.2854ac083126fp+12, -0x1.5ae1360000000p+24, -0x1.3164166666666p+19,
        0x1.0cb1b33333333p+17, 0x1.51bffbe76c8b4p+12, -0x1.5b0c100000000p+24, -0x1.15f0666666666p+19, 0x1.f4d6000000000p+16, 0x1.8145ba5e353f8p+12,
        -0x1.79c32c0000000p+22, -0x1.437709999999ap+19, 0x1.c9ebb33333333p+16, 0x1.b5fd4fdf3b646p+12, -0x1.3da8280000000p+23, -0x1.f8136cccccccdp+18,
        0x1.9b56ccccccccdp+16, 0x1.ee4feb851eb85p+12, -0x1.4986d00000000p+21, -0x1.0512b00000000p+19, 0x1.6a786147ae148p+16, 0x1.147a4bc6a7efap+13,
        -0x1.10e3180000000p+21, -0x1.ac1ba00000000p+18, 0x1.394accccccccdp+16, 0x1.31eee76c8b439p+13, -0x1.4f85000000000p+20, -0x1.640579999999ap+18,
        0x1.0aae07ae147aep+16, 0x1.4ed5333333333p+13, -0x1.7dbd0a3d70a3dp+13, -0x1.2e92133333333p+18, 0x1.bebf70a3d70a4p+15, 0x1.6a7fc28f5c28fp+13,
        -0x1.4f2b99999999ap+18, -0x1.c48cb33333333p+17, 0x1.71fc23d70a3d7p+15, 0x1.8460666666666p+13, 0x1.5eec19999999ap+17, -0x1.70f5000000000p+17,
        0x1.2f5f000000000p+15, 0x1.9c3f5c28f5c29p+13, 0x1.d0172e147ae14p+15, -0x1.109bb33333333p+17, 0x1.ede451eb851ecp+14, 0x1.b1dfae147ae14p+13,
        0x1.72da99999999ap+17, -0x1.a7fdb33333333p+16, 0x1.9065a3d70a3d7p+14, 0x1.c54dae147ae14p+13, 0x1.e90823d70a3d7p+15, -0x1.2f10c28f5c28fp+16,
        0x1.446347ae147aep+14, 0x1.d69770a3d70a4p+13, 0x1.28ad70a3d70a4p+13, -0x1.bdd0f5c28f5c3p+15, 0x1.06ea47ae147aep+14, 0x1.e5f3c28f5c28fp+13,
        0x1.c2e8800000000p+16, -0x1.6c9af5c28f5c3p+15, 0x1.a8af851eb851fp+13, 0x1.f386000000000p+13, -0x1.9c8083126e979p+12, -0x1.da090a3d70a3dp+14,
        0x1.588fae147ae14p+13, 0x1.ff690a3d70a3dp+13, 0x1.925b99999999ap+15, -0x1.8f8147ae147aep+14, 0x1.1817a9fbe76c9p+13, 0x1.04f5851eb851fp+14,
        -0x1.3b3374bc6a7f0p+12, -0x1.0713b851eb852p+14, 0x1.c8d7cac083127p+12, 0x1.098e99999999ap+14, 0x1.69b8333333333p+15, -0x1.deb55c28f5c29p+13,
        0x1.75144dd2f1aa0p+12, 0x1.0d9df5c28f5c3p+14, -0x1.f048e147ae148p+14, -0x1.e080ccccccccdp+12, 0x1.33f5be76c8b44p+12, 0x1.112a99999999ap+14,
        0x1.36ff7ae147ae1p+14, -0x1.1caf6e978d4fep+13, 0x1.f949374bc6a7fp+11, 0x1.1457ccccccccdp+14, 0x1.633ae147ae148p+13, -0x1.87e88b4395810p+12,
        0x1.9cfdb22d0e560p+11, 0x1.1716333333333p+14, -0x1.e042f1a9fbe77p+10, -0x1.f40d374bc6a7fp+11, 0x1.57c53f7ced917p+11, 0x1.1980851eb851fp+14,
        -0x1.033cfdf3b645ap+13, -0x1.682df3b645a1dp+11, 0x1.1efd0e5604189p+11, 0x1.1ba870a3d70a4p+14, 0x1.6a27333333333p+13, -0x1.cdcc189374bc7p+11,
        0x1.d56645a1cac08p+10, 0x1.1d901eb851eb8p+14, -0x1.f31dd70a3d70ap+12, -0x1.4bd5a1cac0831p+10, 0x1.84a0b43958106p+10, 0x1.1f3147ae147aep+14,
        0x1.88fec8b439581p+12, -0x1.1b9189374bc6ap+11, 0x1.3fee04189374cp+10, 0x1.20a71eb851eb8p+14, -0x1.6d11ced916873p+12, -0x1.667d288ce703bp+9,
        0x1.082a8f5c28f5cp+10, 0x1.21e4f5c28f5c3p+14, 0x1.2370ac083126fp+11, -0x1.570ab020c49bap+10, 0x1.add8f9096bb99p+9, 0x1.2300333333333p+14,
        -0x1.4fcc28f5c28f6p+9, -0x1.7469c0ebedfa4p+9, 0x1.593676c8b4396p+9, 0x1.23ebc28f5c28fp+14, -0x1.1cb2d916872b0p+11, -0x1.d3647ae147ae1p+8,
        0x1.168db22d0e560p+9, 0x1.24b5ccccccccdp+14, -0x1.0bf7d70a3d70ap+11, -0x1.a98374bc6a7f0p+8, 0x1.aca538ef34d6ap+8, 0x1.255fccccccccdp+14,
        -0x1.24ce76c8b4396p+11, -0x1.358eab367a0f9p+8, 0x1.2dd3a92a30553p+8, 0x1.25e4f5c28f5c3p+14, -0x1.0bb4d4fdf3b64p+11, -0x1.8f4793dd97f63p+7,
        0x1.6d59b3d07c84bp+7, 0x1.264347ae147aep+14, -0x1.c22f1a9fbe76dp+10, -0x1.c7e08aefb2aaep+5, 0x1.484bf0995aaf8p+6, 0x1.267b1eb851eb8p+14,
        0x1.a53fc72f50000p+43, -0x1.570eeb8000000p+26, 0x1.30d58a3d70a3dp+16, 0x1.fa8ed916872b0p+9, -0x1.9664828ec0000p+39, 0x1.b53a6b8000000p+27,
        0x1.571fa3d70a3d7p+16, 0x1.fb410624dd2f2p+9, -0x1.8901bdc000000p+34, 0x1.1a25880000000p+24, 0x1.9a50000000000p+16, 0x1.00ba5e353f7cfp+10,
        0x1.2a2568b000000p+31, -0x1.8e1b09999999ap+19, 0x1.a878ccccccccdp+16, 0x1.0997be76c8b44p+10, 0x1.2ece818000000p+29, 0x1.07ede00000000p+20,
        0x1.b054e66666666p+16, 0x1.1affae147ae14p+10, -0x1.e346a0c000000p+28, 0x1.4dd1c00000000p+21, 0x1.c170ccccccccdp+16, 0x1.389395810624ep+10,
        0x1.43261d0000000p+26, 0x1.734b89999999ap+19, 0x1.d457666666666p+16, 0x1.66e3f7ced9168p+10, -0x1.8a69420000000p+25, 0x1.12e2200000000p+20,
        0x1.e61ab33333333p+16, 0x1.a9a47ae147ae1p+10, -0x1.0ee0d30000000p+27, 0x1.32eb100000000p+20, 0x1.fa9699999999ap+16, 0x1.032bef9db22d1p+11,
        -0x1.cb009c0000000p+25, 0x1.b839c00000000p+18, 0x1.04050cccccccdp+17, 0x1.4114624dd2f1bp+11, -0x1.d79a5f0000000p+25, 0x1.f42a333333333p+17,
        0x1.048d8cccccccdp+17, 0x1.8f48083126e98p+11, -0x1.c151d20000000p+24, -0x1.615b800000000p+17, 0x1.fcf04cccccccdp+16, 0x1.ee088b4395810p+11,
        -0x1.2d4faa0000000p+24, -0x1.4288d33333333p+18, 0x1.e31ae66666666p+16, 0x1.2d9f95810624ep+12, -0x1.176bae0000000p+24, -0x1.629099999999ap+18,
        0x1.bf1eccccccccdp+16, 0x1.6a1ce978d4fdfp+12, -0x1.9f5b666666666p+16, -0x1.14ed89999999ap+19, 0x1.914b99999999ap+16, 0x1.aa9747ae147aep+12,
        -0x1.c5609c0000000p+22, -0x1.64100cccccccdp+18, 0x1.60f40a3d70a3dp+16, 0x1.ec3a3126e978dp+12, -0x1.9c8c733333333p+18, -0x1.9cb3c00000000p+18,
        0x1.301aca3d70a3dp+16, 0x1.17005a1cac083p+13, -0x1.fe46000000000p+18, -0x1.4193466666666p+18, 0x1.00a007ae147aep+16, 0x1.369b851eb851fp+13,
        0x1.07e2333333333p+17, -0x1.06ee733333333p+18, 0x1.acab3851eb852p+15, 0x1.547b99999999ap+13, -0x1.5524966666666p+19, -0x1.7337c00000000p+17,
        0x1.632f7ae147ae1p+15, 0x1.7039851eb851fp+13, 0x1.8e06833333333p+19, -0x1.64b1c00000000p+17, 0x1.2270e66666666p+15, 0x1.89b4666666666p+13,
        -0x1.9999d9999999ap+17, -0x1.a8e64cccccccdp+16, 0x1.dae1a3d70a3d7p+14, 0x1.a085d70a3d70ap+13, 0x1.5aa0828f5c28fp+16, -0x1.6b83fd70a3d71p+16,
        0x1.83fdb851eb852p+14, 0x1.b532a3d70a3d7p+13, 0x1.47e735c28f5c3p+16, -0x1.11a0eb851eb85p+16, 0x1.3ab21eb851eb8p+14, 0x1.c7927ae147ae1p+13,
        0x1.9163c28f5c28fp+14, -0x1.8de299999999ap+15, 0x1.fec2e147ae148p+13, 0x1.d7d3333333333p+13, 0x1.f420333333333p+16, -0x1.49b4666666666p+15,
        0x1.9e4347ae147aep+13, 0x1.e62beb851eb85p+13, -0x1.0694051eb851fp+15, -0x1.88b1eb851eb85p+14, 0x1.5321eb851eb85p+13, 0x1.f2c3ae147ae14p+13,
        0x1.d18ab851eb852p+14, -0x1.60241eb851eb8p+14, 0x1.15ecc8b439581p+13, 0x1.fdfeccccccccdp+13, 0x1.22ec51eb851ecp+15, -0x1.0f2c0a3d70a3dp+14,
        0x1.c635f3b645a1dp+12, 0x1.03ec0a3d70a3dp+14, -0x1.0db37ae147ae1p+14, -0x1.492a147ae147bp+13, 0x1.7766624dd2f1bp+12, 0x1.0841b851eb852p+14,
        0x1.ed34f5c28f5c3p+13, -0x1.3f5beb851eb85p+13, 0x1.359578d4fdf3bp+12, 0x1.0c1f70a3d70a4p+14, 0x1.b3d2f1a9fbe77p+10, -0x1.b500ac083126fp+12,
        0x1.fdf3333333333p+11, 0x1.0f81147ae147bp+14, 0x1.24a3a5e353f7dp+10, -0x1.55bd4bc6a7efap+12, 0x1.a5f810624dd2fp+11, 0x1.127dc28f5c28fp+14,
        0x1.c95fc28f5c28fp+12, -0x1.2327d70a3d70ap+12, 0x1.5c9b439581062p+11, 0x1.151ee147ae148p+14, -0x1.70104189374bcp+11, -0x1.6952147ae147bp+11,
        0x1.2241a1cac0831p+11, 0x1.176d51eb851ecp+14, -0x1.5a2820c49ba5ep+10, -0x1.386dba5e353f8p+11, 0x1.e32dc28f5c28fp+10, 0x1.197a7ae147ae1p+14,
        0x1.e3c3020c49ba6p+11, -0x1.2986560418937p+11, 0x1.8d50d4fdf3b64p+10, 0x1.1b465c28f5c29p+14, -0x1.da56b43958106p+12, -0x1.d5605532617c2p+9,
        0x1.4918f5c28f5c3p+10, 0x1.1cd43d70a3d71p+14, 0x1.a6d010624dd2fp+12, -0x1.00fb9db22d0e5p+11, 0x1.08daf1a9fbe77p+10, 0x1.1e33a3d70a3d7p+14,
        -0x1.ee47cac083127p+12, -0x1.84ddcc63f1412p+7, 0x1.afbe8a71de69bp+9, 0x1.1f545c28f5c29p+14, 0x1.2c5ff7ced9168p+11, -0x1.39c3020c49ba6p+10,
        0x1.52d178d4fdf3bp+9, 0x1.20555c28f5c29p+14, -0x1.79c3d70a3d70ap+11, -0x1.735d013a92a30p+8, 0x1.024aee631f8a1p+9, 0x1.211d0a3d70a3dp+14,
        -0x1.36014fdf3b646p+11, -0x1.7ff21ff2e48e9p+8, 0x1.7a821ff2e48e9p+8, 0x1.21c0c28f5c28fp+14, -0x1.d7647ef9db22dp+12, 0x1.e6464c2f837b5p+7,
        0x1.e3b70a3d70a3dp+7, 0x1.2238ae147ae14p+14, -0x1.85550e5604189p+10, -0x1.d00b0f27bb2ffp+6, 0x1.230a5a469d734p+6, 0x1.2284666666666p+14,
        -0x1.2cacc488b0000p+45, 0x1.db3ae94000000p+28, 0x1.f270666666666p+15, 0x1.725972474538fp+7, 0x1.ff8171b100000p+39, -0x1.d2efca8000000p+27,
        0x1.58dc6147ae148p+15, 0x1.746bfb15b573fp+7, -0x1.0e05e19600000p+35, 0x1.71902a0000000p+24, 0x1.02257ae147ae1p+15, 0x1.7bce3bcd35a86p+7,
        0x1.c6a119f000000p+31, -0x1.0343080000000p+21, 0x1.22f96b851eb85p+15, 0x1.9419652bd3c36p+7, -0x1.7468dd8000000p+26, 0x1.1545180000000p+21,
        0x1.322b3851eb852p+15, 0x1.c3dc0ebedfa44p+7, 0x1.35b1018000000p+28, 0x1.3365e00000000p+20, 0x1.54f51eb851eb8p+15, 0x1.0d892a3055326p+8,
        -0x1.26bded0000000p+26, 0x1.1ac1380000000p+21, 0x1.868bc7ae147aep+15, 0x1.5658d4fdf3b64p+8, -0x1.84b9610000000p+26, 0x1.1005880000000p+21,
        0x1.cd199eb851eb8p+15, 0x1.ce135a858793ep+8, -0x1.85b32f0000000p+25, 0x1.b8c2900000000p+20, 0x1.0f21e66666666p+16, 0x1.4534154c985f0p+9,
        -0x1.7958d70000000p+26, 0x1.cbdb300000000p+20, 0x1.3b8407ae147aep+16, 0x1.d250902de00d2p+9, -0x1.f727d50000000p+25, 0x1.3fcf900000000p+20,
        0x1.66f60f5c28f5cp+16, 0x1.4f3e353f7ced9p+10, -0x1.9d9d050000000p+25, 0x1.b70c79999999ap+19, 0x1.8831666666666p+16, 0x1.d9ec189374bc7p+10,
        -0x1.1f5ba70000000p+25, 0x1.b5a4c66666666p+18, 0x1.9a83666666666p+16, 0x1.45f06a7ef9db2p+11, -0x1.361f720000000p+24, 0x1.873b000000000p+15,
        0x1.99f84cccccccdp+16, 0x1.b1508b4395810p+11, -0x1.864dbc0000000p+23, -0x1.1c4c733333333p+17, 0x1.887bccccccccdp+16, 0x1.15b89374bc6a8p+12,
        -0x1.90c8b80000000p+22, -0x1.0800933333333p+18, 0x1.6a61cf5c28f5cp+16, 0x1.57ebcac083127p+12, -0x1.30cf800000000p+21, -0x1.3595600000000p+18,
        0x1.443f23d70a3d7p+16, 0x1.9c95be76c8b44p+12, -0x1.0dd3b80000000p+21, -0x1.0d09c66666666p+18, 0x1.1b902e147ae14p+16, 0x1.e1485a1cac083p+12,
        -0x1.ad77866666666p+19, -0x1.f4f519999999ap+17, 0x1.e5eefae147ae1p+15, 0x1.1224916872b02p+13, 0x1.dc21d9999999ap+18, -0x1.c7c919999999ap+17,
        0x1.98863851eb852p+15, 0x1.31e3810624dd3p+13, -0x1.7f4c19999999ap+18, -0x1.367f400000000p+17, 0x1.553a7ae147ae1p+15, 0x1.4f52ccccccccdp+13,
        0x1.1925a66666666p+18, -0x1.17108cccccccdp+17, 0x1.1ae351eb851ecp+15, 0x1.6a84f5c28f5c3p+13, -0x1.50a359999999ap+16, -0x1.7f8830a3d70a4p+16,
        0x1.d2bc7ae147ae1p+14, 0x1.8324e147ae148p+13, 0x1.316a800000000p+17, -0x1.472ac7ae147aep+16, 0x1.7fa070a3d70a4p+14, 0x1.996f333333333p+13,
        0x1.ed5f7ae147ae1p+14, -0x1.ceb8570a3d70ap+15, 0x1.3ad9000000000p+14, 0x1.ad53eb851eb85p+13, 0x1.31a3ccccccccdp+14, -0x1.6181d70a3d70ap+15,
        0x1.02d028f5c28f6p+14, 0x1.bf1f5c28f5c29p+13, 0x1.798d147ae147bp+15, -0x1.18e96147ae148p+15, 0x1.a8970a3d70a3dp+13, 0x1.cef4666666666p+13,
        0x1.39a1bd70a3d71p+15, -0x1.a61ba3d70a3d7p+14, 0x1.5cf1d70a3d70ap+13, 0x1.dcf747ae147aep+13, -0x1.17e85810624ddp+13, -0x1.2164851eb851fp+14,
        0x1.20a9c49ba5e35p+13, 0x1.e965d70a3d70ap+13, 0x1.1b68333333333p+14, -0x1.f31cb851eb852p+13, 0x1.dd1b53f7ced91p+12, 0x1.f47b5c28f5c29p+13,
        0x1.c61c51eb851ecp+12, -0x1.6e088f5c28f5cp+13, 0x1.8a23ced916873p+12, 0x1.fe42666666666p+13, 0x1.6d51f3b645a1dp+12, -0x1.1b0328f5c28f6p+13,
        0x1.46da45a1cac08p+12, 0x1.03758f5c28f5cp+14, 0x1.aa5dc28f5c28fp+10, -0x1.aba84dd2f1aa0p+12, 0x1.0fa53b645a1cbp+12, 0x1.074accccccccdp+14,
        -0x1.837570a3d70a4p+11, -0x1.40cc3126e978dp+12, 0x1.c3c0dd2f1a9fcp+11, 0x1.0aaff5c28f5c3p+14, 0x1.1c1e978d4fdf4p+13, -0x1.32861cac08312p+12,
        0x1.755c9ba5e353fp+11, 0x1.0daf666666666p+14, -0x1.8326a7ef9db23p+11, -0x1.65bf851eb851fp+11, 0x1.36ce872b020c5p+11, 0x1.104d000000000p+14,
        -0x1.3fb4e147ae148p+12, -0x1.19cdc28f5c28fp+11, 0x1.033d5810624ddp+11, 0x1.12a128f5c28f6p+14, 0x1.9d271a9fbe76dp+11, -0x1.3d02e147ae148p+11,
        0x1.a69a3d70a3d71p+10, 0x1.14ab3d70a3d71p+14, 0x1.aeaafb7e90ff9p+9, -0x1.a7529fbe76c8bp+10, 0x1.577e560418937p+10, 0x1.1666666666666p+14,
        -0x1.4967b22d0e560p+12, -0x1.98e628240b780p+9, 0x1.1a6374bc6a7f0p+10, 0x1.17e57ae147ae1p+14, 0x1.201e08aefb2abp+6, -0x1.370449ba5e354p+10,
        0x1.bf50b0f27bb30p+9, 0x1.1931ae147ae14p+14, -0x1.eb8ba5e353f7dp+11, -0x1.18dbd70a3d70ap+9, 0x1.568fced916873p+9, 0x1.1a3d99999999ap+14,
        -0x1.3f6ae978d4fdfp+11, -0x1.2b13b98c7e282p+9, 0x1.eb7972474538fp+8, 0x1.1b14b851eb852p+14, -0x1.c9061cac08312p+12, 0x1.4a75a5b9628ccp+6,
        0x1.38d5532617c1cp+8, 0x1.1baf28f5c28f6p+14, -0x1.ae8cf5c28f5c3p+11, -0x1.9c1c8216c6152p+5, 0x1.dbb1c432ca57ap+6, 0x1.1c115c28f5c29p+14,
        0x1.8fb250f080000p+39, -0x1.65f2a00000000p+22, 0x1.6a9e395810625p+12, 0x1.33beea209aaa4p+4, -0x1.eb908caa00000p+35, 0x1.c302700000000p+23,
        0x1.8dcda1cac0831p+12, 0x1.356368f084620p+4, 0x1.61b4c46000000p+31, -0x1.734c500000000p+20, 0x1.b898666666666p+12, 0x1.4343c9eecbfb1p+4,
        0x1.9b41018000000p+30, -0x1.8faaf33333333p+19, 0x1.b602624dd2f1bp+12, 0x1.674395810624ep+4, -0x1.422e5e8000000p+28, 0x1.92f0d00000000p+20,
        0x1.f8514fdf3b646p+12, 0x1.b09d1f601797dp+4, 0x1.28070e8000000p+27, 0x1.41916cccccccdp+19, 0x1.459b333333333p+13, 0x1.27a41b328b6d8p+5,
        -0x1.03a4c50000000p+25, 0x1.487f200000000p+20, 0x1.a9f9d70a3d70ap+13, 0x1.bc26f3f52fc26p+5, -0x1.03f6aa0000000p+24, 0x1.5f7b100000000p+20,
        0x1.2964ae147ae14p+14, 0x1.6dcee631f8a09p+6, -0x1.5778ae8000000p+26, 0x1.dee0200000000p+20, 0x1.a5adc28f5c28fp+14, 0x1.3d6467381d7dcp+7,
        -0x1.de29240000000p+25, 0x1.b7cc400000000p+20, 0x1.27f4428f5c28fp+15, 0x1.1a60cb295e9e2p+8, -0x1.1cfce78000000p+26, 0x1.ba57500000000p+20,
        0x1.8b62f5c28f5c3p+15, 0x1.ec43c36113405p+8, -0x1.b90f3b0000000p+25, 0x1.5c75700000000p+20, 0x1.f3e94cccccccdp+15, 0x1.9d115810624ddp+9,
        -0x1.31b2250000000p+25, 0x1.d97d6cccccccdp+19, 0x1.26897851eb852p+16, 0x1.4816872b020c5p+10, -0x1.d7e3340000000p+24, 0x1.25ece9999999ap+19,
        0x1.451835c28f5c3p+16, 0x1.eb0947ae147aep+10, -0x1.ed7ed80000000p+23, 0x1.78fc4cccccccdp+17, 0x1.51377ae147ae1p+16, 0x1.5b0ef1a9fbe77p+11,
        -0x1.b4999c0000000p+22, -0x1.8ada3d70a3d71p+15, 0x1.4b32d70a3d70ap+16, 0x1.d0af74bc6a7f0p+11, -0x1.fb88280000000p+22, -0x1.33ded70a3d70ap+16,
        0x1.3957b851eb852p+16, 0x1.28db6c8b43958p+12, -0x1.5e32900000000p+20, -0x1.cae78cccccccdp+17, 0x1.1d57f851eb852p+16, 0x1.6d08e56041893p+12,
        -0x1.5cef700000000p+20, -0x1.8c90e66666666p+17, 0x1.f8179eb851eb8p+15, 0x1.b15153f7ced91p+12, -0x1.3f99966666666p+19, -0x1.73dbccccccccdp+17,
        0x1.b56e0f5c28f5cp+15, 0x1.f43cccccccccdp+12, -0x1.2855ccccccccdp+15, -0x1.4cbf800000000p+17, 0x1.74fc0f5c28f5cp+15, 0x1.1a135a1cac083p+13,
        -0x1.6b28fae147ae1p+16, -0x1.04ea266666666p+17, 0x1.3ab38a3d70a3dp+15, 0x1.37fa5e353f7cfp+13, 0x1.bbe08a3d70a3dp+15, -0x1.ad2de66666666p+16,
        0x1.078ce66666666p+15, 0x1.53a6000000000p+13, 0x1.35eee66666666p+16, -0x1.509f947ae147bp+16, 0x1.b7065c28f5c29p+14, 0x1.6cee147ae147bp+13,
        -0x1.b512000000000p+16, -0x1.daa975c28f5c3p+15, 0x1.6d23a3d70a3d7p+14, 0x1.83deccccccccdp+13, 0x1.9f9dccccccccdp+17, -0x1.d295dc28f5c29p+15,
        0x1.2d23d70a3d70ap+14, 0x1.989b851eb851fp+13, -0x1.69a8000000000p+13, -0x1.1711428f5c28fp+15, 0x1.f34f5c28f5c29p+13, 0x1.ab01333333333p+13,
        -0x1.3a935c28f5c29p+13, -0x1.be5af5c28f5c3p+14, 0x1.a0caf5c28f5c3p+13, 0x1.bba6666666666p+13, 0x1.bd8deb851eb85p+14, -0x1.7c16d70a3d70ap+14,
        0x1.59843d70a3d71p+13, 0x1.ca91333333333p+13, 0x1.ab2c147ae147bp+13, -0x1.198e0a3d70a3dp+14, 0x1.1e5dc6a7ef9dbp+13, 0x1.d7ce7ae147ae1p+13,
        0x1.3e7e8f5c28f5cp+11, -0x1.a5e28f5c28f5cp+13, 0x1.dc8c04189374cp+12, 0x1.e397eb851eb85p+13, 0x1.77675c28f5c29p+13, -0x1.5d0628f5c28f6p+13,
        0x1.8c76c8b439581p+12, 0x1.ee16e147ae148p+13, -0x1.f3985a1cac083p+12, -0x1.d7452b020c49cp+12, 0x1.4ac08b4395810p+12, 0x1.f764ccccccccdp+13,
        0x1.b21ea3d70a3d7p+13, -0x1.d35add2f1a9fcp+12, 0x1.12cab43958106p+12, 0x1.ffaf0a3d70a3dp+13, -0x1.1203ced916873p+12, -0x1.17fa1cac08312p+12,
        0x1.caa1b22d0e560p+11, 0x1.037a5c28f5c29p+14, -0x1.8844000000000p+11, -0x1.dc5472b020c4ap+11, 0x1.7f76e978d4fdfp+11, 0x1.06b9c28f5c28fp+14,
        0x1.13b526e978d50p+11, -0x1.b3d75c28f5c29p+11, 0x1.3c5fef9db22d1p+11, 0x1.099551eb851ecp+14, 0x1.bab50624dd2f2p+11, -0x1.5caf333333333p+11,
        0x1.043e24dd2f1aap+11, 0x1.0c0f851eb851fp+14, -0x1.913c000000000p+12, -0x1.514604189374cp+10, 0x1.b119ba5e353f8p+10, 0x1.0e37a3d70a3d7p+14,
        -0x1.aa85e353f7ceep+11, -0x1.7c2f4bc6a7efap+10, 0x1.61195810624ddp+10, 0x1.101f8f5c28f5cp+14, -0x1.9060b43958106p+10, -0x1.5d72b020c49bap+10,
        0x1.13150e5604189p+10, 0x1.11b8a3d70a3d7p+14, 0x1.20c1db22d0e56p+10, -0x1.46304189374bcp+10, 0x1.9e4ec8b439581p+9, 0x1.1301d70a3d70ap+14,
        -0x1.58c8a3d70a3d7p+13, 0x1.bbb758e219653p+7, 0x1.37d72b020c49cp+9, 0x1.1402eb851eb85p+14, -0x1.4bd2978d4fdf4p+11, -0x1.4e6aeb1c432cap+9,
        0x1.78504816f0069p+8, 0x1.14cfb851eb852p+14, -0x1.a489eb851eb85p+11, -0x1.157e83e425aeep+7, 0x1.524ae7d566cf4p+7, 0x1.153f70a3d70a4p+14,
        -0x1.87e5ac7f60000p+41, 0x1.5b40a90000000p+25, 0x1.3b265e353f7cfp+11, 0x1.2d151611ba3cap+0, 0x1.3e1e28f200000p+35, -0x1.1e21f00000000p+23,
        0x1.105f1a9fbe76dp+10, 0x1.37419e30014f9p+0, -0x1.3f406c9000000p+31, 0x1.8e84a00000000p+20, 0x1.59e4d013a92a3p+9, 0x1.492a94ff0025cp+0,
        0x1.0d3e1f8000000p+29, -0x1.a4a3600000000p+18, 0x1.c19a36e2eb1c4p+9, 0x1.97e86833c6003p+0, -0x1.df3cab0000000p+25, 0x1.8a10c66666666p+18,
        0x1.03b52f1a9fbe7p+10, 0x1.11afea3df6db9p+1, 0x1.1c416f0000000p+25, 0x1.0596533333333p+18, 0x1.a3c5c28f5c28fp+10, 0x1.cd4477ff151e7p+1,
        -0x1.1d20260000000p+24, 0x1.28d2900000000p+19, 0x1.5d4fd70a3d70ap+11, 0x1.c2971c10d7beap+2, -0x1.8a80b20000000p+24, 0x1.b236e9999999ap+19,
        0x1.4436e56041893p+12, 0x1.fc04577d95571p+3, -0x1.0625b50000000p+26, 0x1.5a91300000000p+20, 0x1.2f735810624ddp+13, 0x1.2f29835158b82p+5,
        -0x1.bb7dcf0000000p+25, 0x1.8192a00000000p+20, 0x1.1096a3d70a3d7p+14, 0x1.69ef5ec80c73bp+6, -0x1.1783190000000p+26, 0x1.bc04d00000000p+20,
        0x1.bbad851eb851fp+14, 0x1.9109930be0dedp+7, -0x1.cb0bff0000000p+25, 0x1.89b7500000000p+20, 0x1.4812570a3d70ap+15, 0x1.9821f212d7732p+8,
        -0x1.5d89b30000000p+25, 0x1.31d7300000000p+20, 0x1.b277e66666666p+15, 0x1.77e00d1b71759p+9, -0x1.e125340000000p+24, 0x1.9394dcccccccdp+19,
        0x1.0544051eb851fp+16, 0x1.3ac10624dd2f2p+10, -0x1.1ac1e60000000p+24, 0x1.9ff5f9999999ap+18, 0x1.214c8f5c28f5cp+16, 0x1.e42e45a1cac08p+10,
        -0x1.8706800000000p+23, 0x1.601559999999ap+17, 0x1.2bcd6e147ae14p+16, 0x1.5a1a978d4fdf4p+11, -0x1.6cc3740000000p+22, -0x1.23baa8f5c28f6p+15,
        0x1.261cb5c28f5c3p+16, 0x1.d1be978d4fdf4p+11, -0x1.da48c00000000p+21, -0x1.bd0b800000000p+16, 0x1.141cf0a3d70a4p+16, 0x1.29a39db22d0e5p+12,
        -0x1.55fe900000000p+20, -0x1.4fa3666666666p+17, 0x1.f52c333333333p+15, 0x1.6cdf26e978d50p+12, -0x1.b6541cccccccdp+19, -0x1.3efe0cccccccdp+17,
        0x1.bb5919999999ap+15, 0x1.afffb645a1cacp+12, -0x1.d099e66666666p+17, -0x1.2e70d9999999ap+17, 0x1.81043851eb852p+15, 0x1.f161f3b645a1dp+12,
        -0x1.8d3ab9999999ap+18, -0x1.de534cccccccdp+16, 0x1.49ca0a3d70a3dp+15, 0x1.17ce0624dd2f2p+13, 0x1.642859999999ap+18, -0x1.da86ccccccccdp+16,
        0x1.1698428f5c28fp+15, 0x1.34fbb22d0e560p+13, -0x1.26de400000000p+18, -0x1.1dd9400000000p+16, 0x1.d58270a3d70a4p+14, 0x1.4fc399999999ap+13,
        0x1.1713e00000000p+18, -0x1.3726f5c28f5c3p+16, 0x1.88a5000000000p+14, 0x1.6880000000000p+13, -0x1.1d154cccccccdp+17, -0x1.5c789eb851eb8p+15,
        0x1.4846e147ae148p+14, 0x1.7ebf5c28f5c29p+13, 0x1.a16699999999ap+16, -0x1.6ba90a3d70a3dp+15, 0x1.11a91eb851eb8p+14, 0x1.9314000000000p+13,
        0x1.02dd99999999ap+14, -0x1.ec6f5c28f5c29p+14, 0x1.c6dee147ae148p+13, 0x1.a532a3d70a3d7p+13, 0x1.ffe6eb851eb85p+14, -0x1.8dbe70a3d70a4p+14,
        0x1.7c347ae147ae1p+13, 0x1.b58370a3d70a4p+13, -0x1.816deb851eb85p+14, -0x1.0b8df5c28f5c3p+14, 0x1.3eca666666666p+13, 0x1.c42851eb851ecp+13,
        0x1.6072a3d70a3d7p+13, -0x1.f00b333333333p+13, 0x1.09f0083126e98p+13, 0x1.d159eb851eb85p+13, 0x1.336d000000000p+14, -0x1.8f4ef5c28f5c3p+13,
        0x1.b94f53f7ced91p+12, 0x1.dd0970a3d70a4p+13, -0x1.5be52f1a9fbe7p+12, -0x1.05ba24dd2f1aap+13, 0x1.710f47ae147aep+12, 0x1.e7643d70a3d71p+13,
        0x1.ab02b851eb852p+12, -0x1.d9e08f5c28f5cp+12, 0x1.34c1916872b02p+12, 0x1.f0a999999999ap+13, -0x1.7848c49ba5e35p+10, -0x1.5044c49ba5e35p+12,
        0x1.0210624dd2f1bp+12, 0x1.f8ddc28f5c28fp+13, -0x1.2f3ff3b645a1dp+12, -0x1.0325c28f5c28fp+12, 0x1.af310e5604189p+11, 0x1.001499999999ap+14,
        0x1.84cd2b020c49cp+12, -0x1.068ad916872b0p+12, 0x1.63e6c8b439581p+11, 0x1.034c147ae147bp+14, -0x1.1a3147ae147aep+11, -0x1.3c324dd2f1aa0p+11,
        0x1.269e8f5c28f5cp+11, 0x1.06151eb851eb8p+14, -0x1.96aa9374bc6a8p+12, -0x1.bb374bc6a7efap+10, 0x1.e84cdd2f1a9fcp+10, 0x1.0889ccccccccdp+14,
        0x1.eb972b020c49cp+10, -0x1.1aa25e353f7cfp+11, 0x1.87ac6a7ef9db2p+10, 0x1.0aab47ae147aep+14, -0x1.0e076c8b43958p+11, -0x1.48ad604189375p+10,
        0x1.360d604189375p+10, 0x1.0c6e333333333p+14, -0x1.96d326e978d50p+12, -0x1.51d5a5119ce07p+9, 0x1.e543c9eecbfb1p+9, 0x1.0de7eb851eb85p+14,
        -0x1.a0f55810624ddp+11, -0x1.bf48ebedfa440p+9, 0x1.5ba0a3d70a3d7p+9, 0x1.0f19d70a3d70ap+14, -0x1.40148f5c28f5cp+13, 0x1.b689ba5e353f8p+6,
        0x1.b8cf487fcb924p+8, 0x1.0ff3851eb851fp+14, -0x1.3145645a1cac1p+12, -0x1.17d36a400fba9p+6, 0x1.50031f8a0902ep+7, 0x1.107de147ae148p+14,
        0x1.785ac76400000p+35, -0x1.5422333333333p+18, -0x1.082ba9d1f6018p+5, 0x1.6e4227edafc65p-7, -0x1.7d720e1000000p+32, 0x1.1db5300000000p+20,
        0x0.0p+0, 0x1.60b1861f6951dp-7, 0x1.6ae2520000000p+24, -0x1.8dfd1eb851eb8p+13, 0x1.7129802c0a4a0p+1, 0x1.0f4d7add15f03p-6,
        -0x1.3fe8810000000p+25, 0x1.ec1e6b851eb85p+15, 0x1.18f33ca31e7dap+1, 0x1.1615cbc4392a7p-6, 0x1.0adaa80000000p+21, 0x1.2674f5c28f5c3p+13,
        0x1.f60164840e172p+4, 0x1.0f4d7add15f03p-5, 0x1.e2de180000000p+21, 0x1.0b4147ae147aep+14, 0x1.d38a18bd66278p+5, 0x1.43de162052dbcp-4,
        -0x1.341fb00000000p+22, 0x1.580f266666666p+16, 0x1.1a9b8bac710cbp+7, 0x1.d3263299b03fdp-3, -0x1.6418600000000p+22, 0x1.612c8cccccccdp+17,
        0x1.c65dd2f1a9fbep+8, 0x1.d02e8e88c45f4p-1, -0x1.0620920000000p+24, 0x1.a00579999999ap+18, 0x1.53d872b020c4ap+10, 0x1.cf70a3d70a3d7p+1,
        -0x1.e99fb60000000p+24, 0x1.8579b66666666p+19, 0x1.de2a3d70a3d71p+11, 0x1.b88c7e28240b8p+3, -0x1.5795300000000p+25, 0x1.1e4a500000000p+20,
        0x1.1ec76e978d4fep+13, 0x1.6e2ddaceee0f4p+5, -0x1.58b9fb0000000p+25, 0x1.4404300000000p+20, 0x1.1bc0ccccccccdp+14, 0x1.ffc68db8bac71p+6,
        -0x1.4096dc0000000p+25, 0x1.3afd700000000p+20, 0x1.d463000000000p+14, 0x1.2be525460aa65p+8, -0x1.e1ecd00000000p+24, 0x1.f290a00000000p+19,
        0x1.4ccd8a3d70a3dp+15, 0x1.2e2ef0068db8cp+9, -0x1.5767cc0000000p+24, 0x1.56b6e9999999ap+19, 0x1.a16c28f5c28f6p+15, 0x1.0b95916872b02p+10,
        -0x1.798a500000000p+23, 0x1.63d3800000000p+18, 0x1.da4deb851eb85p+15, 0x1.aa64fdf3b645ap+10, -0x1.1a6f160000000p+23, 0x1.6715666666666p+17,
        0x1.f4464cccccccdp+15, 0x1.3794ed916872bp+11, -0x1.ea59480000000p+21, -0x1.3964ccccccccdp+12, 0x1.f1b5a8f5c28f6p+15, 0x1.a9a3020c49ba6p+11,
        -0x1.8491480000000p+21, -0x1.c826b33333333p+15, 0x1.d8d7800000000p+15, 0x1.12d14fdf3b646p+12, -0x1.34e4e9999999ap+19, -0x1.000a666666666p+17,
        0x1.b14f3d70a3d71p+15, 0x1.53896c8b43958p+12, -0x1.b67fd33333333p+19, -0x1.ae01666666666p+16, 0x1.83496147ae148p+15, 0x1.943f0e5604189p+12,
        -0x1.6871333333333p+17, -0x1.c98d800000000p+16, 0x1.53f428f5c28f6p+15, 0x1.d3c42d0e56042p+12, -0x1.1e56666666666p+16, -0x1.86cb99999999ap+16,
        0x1.25b919999999ap+15, 0x1.0839395810625p+13, -0x1.4d730f5c28f5cp+16, -0x1.3d600cccccccdp+16, 0x1.f73a8f5c28f5cp+14, 0x1.24cd76c8b4396p+13,
        0x1.e9f5333333333p+15, -0x1.14c1bae147ae1p+16, 0x1.ab7147ae147aep+14, 0x1.3f6aa3d70a3d7p+13, -0x1.ffad3d70a3d71p+15, -0x1.9250d1eb851ecp+15,
        0x1.698a3d70a3d71p+14, 0x1.57e199999999ap+13, 0x1.972dccccccccdp+16, -0x1.78898f5c28f5cp+15, 0x1.2ff247ae147aep+14, 0x1.6e4d1eb851eb8p+13,
        -0x1.9ba0a3d70a3d7p+12, -0x1.faddc28f5c28fp+14, 0x1.ff608f5c28f5cp+13, 0x1.828ca3d70a3d7p+13, 0x1.2ecb851eb851fp+14, -0x1.a99b99999999ap+14,
        0x1.af22147ae147bp+13, 0x1.94fcccccccccdp+13, -0x1.4737ae147ae14p+14, -0x1.331d70a3d70a4p+14, 0x1.6ad28f5c28f5cp+13, 0x1.a5a43d70a3d71p+13,
        0x1.c1e5333333333p+14, -0x1.2182d70a3d70ap+14, 0x1.2f8e0e5604189p+13, 0x1.b4aae147ae148p+13, 0x1.bf93333333333p+13, -0x1.a3dbd70a3d70ap+13,
        0x1.fc2d5c28f5c29p+12, 0x1.c208147ae147bp+13, -0x1.1c8a851eb851fp+14, -0x1.10aa0624dd2f2p+13, 0x1.ad10ccccccccdp+12, 0x1.ce068f5c28f5cp+13,
        0x1.bb9f0a3d70a3dp+13, -0x1.2475be76c8b44p+13, 0x1.674c3126e978dp+12, 0x1.d8d6a3d70a3d7p+13, 0x1.07d178d4fdf3bp+10, -0x1.8a17a5e353f7dp+12,
        0x1.2c5de353f7ceep+12, 0x1.e25dd70a3d70ap+13, -0x1.61ed1eb851eb8p+12, -0x1.212c76c8b4396p+12, 0x1.f932978d4fdf4p+11, 0x1.eadf5c28f5c29p+13,
        0x1.6a1886594af4fp+8, -0x1.0caa978d4fdf4p+12, 0x1.a4c9b22d0e560p+11, 0x1.f270e147ae148p+13, 0x1.3ffb333333333p+10, -0x1.b21e2d0e56042p+11,
        0x1.5b6374bc6a7f0p+11, 0x1.f90e147ae147bp+13, -0x1.fb76978d4fdf4p+12, -0x1.f3f2c083126e9p+10, 0x1.1ec89374bc6a8p+11, 0x1.fed0000000000p+13,
        0x1.51f9db22d0e56p+11, -0x1.4f669fbe76c8bp+11, 0x1.cd227ef9db22dp+10, 0x1.01e9d70a3d70ap+14, -0x1.5e8e1cac08312p+12, -0x1.3bcbf7ced9168p+10,
        0x1.6e15604189375p+10, 0x1.03fd000000000p+14, -0x1.3d7ac8b439581p+11, -0x1.58c189374bc6ap+10, 0x1.1a3cccccccccdp+10, 0x1.05bbccccccccdp+14,
        -0x1.8d83333333333p+12, -0x1.50bfbe76c8b44p+9, 0x1.9b6cd6a161e4fp+9, 0x1.071b147ae147bp+14, -0x1.817ae147ae148p+13, 0x1.e14395810624ep+6,
        0x1.094425aee6320p+9, 0x1.082247ae147aep+14, -0x1.662fdf3b645a2p+12, -0x1.7a769984a0e41p+6, 0x1.8f640b780346ep+7, 0x1.08c851eb851ecp+14,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.646819999999ap+17, 0x1.1b25495182a99p+9,
        0x0.0p+0, 0x0.0p+0, -0x1.9814000000000p+17, 0x1.8dcd532617c1cp+9, 0x1.2bd7dda207266p-1, 0x1.b2159161bcb38p-12,
        0x1.ae8f400000000p+17, -0x1.41f7525460aa6p+8, 0x1.8a10e02214270p+0, 0x1.45902d094d86ap-9, -0x1.9593f33333333p+17, 0x1.65434fdf3b646p+12,
        0x1.a64b018611fd6p+1, 0x1.b2159161bcb38p-8, -0x1.8e27100000000p+20, 0x1.1d47666666666p+15, 0x1.f512a30553261p+4, 0x1.e858438df449fp-5,
        -0x1.21f4240000000p+22, 0x1.f06e000000000p+16, 0x1.d815a858793dep+7, 0x1.346511d2905b3p-1, -0x1.436d440000000p+23, 0x1.3612f9999999ap+18,
        0x1.16189374bc6a8p+10, 0x1.ff3c68661ae71p+1, -0x1.233b6e0000000p+24, 0x1.2285a33333333p+19, 0x1.ce94395810625p+11, 0x1.2b58d79d0a676p+4,
        -0x1.6909820000000p+24, 0x1.88acb9999999ap+19, 0x1.1e54be76c8b44p+13, 0x1.0720a2877ee4ep+6, -0x1.541fd60000000p+24, 0x1.9bd989999999ap+19,
        0x1.11d93d70a3d71p+14, 0x1.67d566cf41f21p+7, -0x1.2a2bea0000000p+24, 0x1.7314d66666666p+19, 0x1.ad7ce147ae148p+14, 0x1.917a71de69ad4p+8,
        -0x1.98e5580000000p+23, 0x1.0c85466666666p+19, 0x1.21b8333333333p+15, 0x1.7e9cc985f06f7p+9, -0x1.3a469c0000000p+23, 0x1.6bf7133333333p+18,
        0x1.5c0170a3d70a4p+15, 0x1.4156353f7ced9p+10, -0x1.0aa21c0000000p+22, 0x1.23fe000000000p+17, 0x1.7e259eb851eb8p+15, 0x1.e975b22d0e560p+10,
        -0x1.0db8b00000000p+22, 0x1.5a1dcf5c28f5cp+16, 0x1.89750f5c28f5cp+15, 0x1.581c083126e98p+11, -0x1.699b900000000p+20, -0x1.e690851eb851fp+14,
        0x1.8181a8f5c28f6p+15, 0x1.c7f69fbe76c8bp+11, -0x1.145b100000000p+20, -0x1.9e6ad1eb851ecp+15, 0x1.6a81f0a3d70a4p+15, 0x1.1f2ec49ba5e35p+12,
        -0x1.8f2c000000000p+18, -0x1.2ca8d9999999ap+16, 0x1.4bf4bd70a3d71p+15, 0x1.5bed89374bc6ap+12, -0x1.a1ba666666666p+18, -0x1.103a0a3d70a3dp+16,
        0x1.29b9d70a3d70ap+15, 0x1.9852872b020c5p+12, -0x1.3713ccccccccdp+15, -0x1.23d7d70a3d70ap+16, 0x1.0657147ae147bp+15, 0x1.d338d4fdf3b64p+12,
        -0x1.b03a428f5c28fp+15, -0x1.e02cb851eb852p+15, 0x1.c87851eb851ecp+14, 0x1.05a670a3d70a4p+13, 0x1.6705ae147ae14p+14, -0x1.a3c3333333333p+15,
        0x1.8a57851eb851fp+14, 0x1.2016f9db22d0ep+13, -0x1.619f23d70a3d7p+15, -0x1.3ff03851eb852p+15, 0x1.5317851eb851fp+14, 0x1.38be000000000p+13,
        0x1.bea40a3d70a3dp+14, -0x1.209b70a3d70a4p+15, 0x1.21cff5c28f5c3p+14, 0x1.4f9e28f5c28f6p+13, -0x1.0299eb851eb85p+15, -0x1.a2b05c28f5c29p+14,
        0x1.ed6b333333333p+13, 0x1.649370a3d70a4p+13, 0x1.3a7b68f5c28f6p+16, -0x1.ac1a7ae147ae1p+14, 0x1.a196a3d70a3d7p+13, 0x1.77bfd70a3d70ap+13,
        -0x1.ee600f5c28f5cp+15, -0x1.a7a4147ae147bp+13, 0x1.63ce28f5c28f6p+13, 0x1.890a000000000p+13, 0x1.15dba3d70a3d7p+15, -0x1.11eb333333333p+14,
        0x1.2d4f74bc6a7f0p+13, 0x1.98f4ccccccccdp+13, -0x1.b32570a3d70a4p+10, -0x1.5e7570a3d70a4p+13, 0x1.fbba83126e979p+12, 0x1.a72051eb851ecp+13,
        0x1.32c44dd2f1aa0p+12, -0x1.2a45020c49ba6p+13, 0x1.ae2d5810624ddp+12, 0x1.b3f07ae147ae1p+13, -0x1.ada747ae147aep+13, -0x1.93f076c8b4396p+12,
        0x1.6c0804189374cp+12, 0x1.bf72b851eb852p+13, 0x1.f92ab851eb852p+13, -0x1.d80599999999ap+12, 0x1.30887ef9db22dp+12, 0x1.c9c970a3d70a4p+13,
        -0x1.14fd47ae147aep+14, -0x1.958978d4fdf3bp+11, 0x1.ffc24dd2f1aa0p+11, 0x1.d2d9333333333p+13, 0x1.2eceba5e353f8p+13, -0x1.421fc28f5c28fp+12,
        0x1.a85189374bc6ap+11, 0x1.db003d70a3d71p+13, -0x1.2fb0a5e353f7dp+13, -0x1.1ca49374bc6a8p+11, 0x1.5dd472b020c4ap+11, 0x1.e1faf5c28f5c3p+13,
        -0x1.4bad59b3d07c8p+9, -0x1.63b3c6a7ef9dbp+11, 0x1.1cc6978d4fdf4p+11, 0x1.e8211eb851eb8p+13, -0x1.0b6a49ba5e354p+12, -0x1.d9310624dd2f2p+10,
        0x1.c3816872b020cp+10, 0x1.ed48ccccccccdp+13, -0x1.539a395810625p+12, -0x1.667f7ced91687p+10, 0x1.5c22b020c49bap+10, 0x1.f1908f5c28f5cp+13,
        -0x1.de09df3b645a2p+12, -0x1.c983780346dc6p+9, 0x1.f7e3f7ced9168p+9, 0x1.f4f70a3d70a3dp+13, -0x1.0d21f5c28f5c3p+13, -0x1.f33fcb923a29cp+8,
        0x1.3e4e594af4f0ep+9, 0x1.f776666666666p+13, -0x1.8c7bfbe76c8b4p+12, -0x1.9b3f06f694467p+7, 0x1.237a1cac08312p+8, 0x1.f902000000000p+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, -0x1.62d48f5c28f5cp+13, 0x1.1729ba5e353f8p+8, 0x0.0p+0, 0x0.0p+0,
        -0x1.36c0bd70a3d71p+16, 0x1.753da9fbe76c9p+11, 0x1.9ca276b7ed41bp+0, 0x1.b2159161bcb38p-9, -0x1.3d0c700000000p+19, 0x1.556e000000000p+14,
        0x1.84d0bb6ed6777p+4, 0x1.1615d1229ce30p-4, -0x1.fb6af00000000p+20, 0x1.3c343ae147ae1p+16, 0x1.a47c01a36e2ebp+7, 0x1.9839c6cb2b0c2p-1,
        -0x1.6e42900000000p+22, 0x1.a6b04cccccccdp+17, 0x1.008a3d70a3d71p+10, 0x1.571a3b14a9047p+2, -0x1.ca5ac40000000p+22, 0x1.46c6533333333p+18,
        0x1.a29916872b021p+11, 0x1.8a18fc504816fp+4, -0x1.284f820000000p+23, 0x1.b51c133333333p+18, 0x1.de80ccccccccdp+12, 0x1.3ea57fb69984ap+6,
        -0x1.2a62440000000p+23, 0x1.c9b2a66666666p+18, 0x1.b3d8000000000p+13, 0x1.96cbb98c7e282p+7, -0x1.bbe5a00000000p+22, 0x1.7a76400000000p+18,
        0x1.49288f5c28f5cp+14, 0x1.ae5ced916872bp+8, -0x1.7250900000000p+22, 0x1.29730cccccccdp+18, 0x1.b01a0a3d70a3dp+14, 0x1.87cc0ebedfa44p+9,
        -0x1.c8fe080000000p+21, 0x1.669c400000000p+17, 0x1.ff840a3d70a3dp+14, 0x1.3e8020c49ba5ep+10, -0x1.0d18300000000p+21, 0x1.6d62d1eb851ecp+16,
        0x1.170c28f5c28f6p+15, 0x1.d894dd2f1a9fcp+10, -0x1.94c0300000000p+20, 0x1.4bc86b851eb85p+15, 0x1.1fce8f5c28f5cp+15, 0x1.468820c49ba5ep+11,
        -0x1.94d06cccccccdp+19, -0x1.b5437ced91687p+12, 0x1.1bdf1eb851eb8p+15, 0x1.ab02147ae147bp+11, -0x1.9ec5866666666p+18, -0x1.d5f53d70a3d71p+14,
        0x1.0e26851eb851fp+15, 0x1.0ad79db22d0e5p+12, -0x1.c541ccccccccdp+18, -0x1.f6dc3d70a3d71p+14, 0x1.f60a3d70a3d71p+14, 0x1.41aa978d4fdf4p+12,
        0x1.069e666666666p+15, -0x1.8ca1a8f5c28f6p+15, 0x1.c79051eb851ecp+14, 0x1.78b5645a1cac1p+12, -0x1.5a05d9999999ap+17, -0x1.14251eb851eb8p+15,
        0x1.97d4000000000p+14, 0x1.ae4922d0e5604p+12, -0x1.4726570a3d70ap+15, -0x1.2804333333333p+15, 0x1.6949851eb851fp+14, 0x1.e23a7ef9db22dp+12,
        0x1.3eaa7d70a3d71p+16, -0x1.21d3bd70a3d71p+15, 0x1.3bb147ae147aep+14, 0x1.09bbcac083127p+13, -0x1.a4d8666666666p+16, -0x1.4b9047ae147aep+14,
        0x1.1432eb851eb85p+14, 0x1.20cec6a7ef9dbp+13, 0x1.286f19999999ap+15, -0x1.9d7a1eb851eb8p+14, 0x1.dedc147ae147bp+13, 0x1.3697e353f7ceep+13,
        -0x1.0a4d78d4fdf3bp+11, -0x1.2787147ae147bp+14, 0x1.9ba0666666666p+13, 0x1.4a9428f5c28f6p+13, 0x1.33468f5c28f5cp+11, -0x1.ef9a147ae147bp+13,
        0x1.624ab851eb852p+13, 0x1.5d01c28f5c28fp+13, -0x1.404a8f5c28f5cp+13, -0x1.7f95c28f5c28fp+13, 0x1.3008810624dd3p+13, 0x1.6de4b851eb852p+13,
        0x1.96f970a3d70a4p+13, -0x1.6cd27ae147ae1p+13, 0x1.03420c49ba5e3p+13, 0x1.7d4e000000000p+13, -0x1.4aba666666666p+11, -0x1.004147ae147aep+13,
        0x1.ba0b7ced91687p+12, 0x1.8b33eb851eb85p+13, -0x1.302d3d70a3d71p+14, -0x1.6502353f7ced9p+12, 0x1.791199999999ap+12, 0x1.97d15c28f5c29p+13,
        0x1.2a451eb851eb8p+14, -0x1.eb0676c8b4396p+12, 0x1.3b06bc6a7ef9ep+12, 0x1.a32dd70a3d70ap+13, -0x1.2c49ae147ae14p+14, -0x1.6b0578d4fdf3bp+11,
        0x1.085ac8b439581p+12, 0x1.ad0fae147ae14p+13, 0x1.e87f99999999ap+12, -0x1.3b15b22d0e560p+12, 0x1.b5c9e353f7ceep+11, 0x1.b5f67ae147ae1p+13,
        -0x1.7de8666666666p+13, -0x1.05450e5604189p+11, 0x1.666604189374cp+11, 0x1.bd89851eb851fp+13, -0x1.68f3b645a1cacp+10, -0x1.6ddbae147ae14p+11,
        0x1.1e655810624ddp+11, 0x1.c424147ae147bp+13, -0x1.09483f7ced917p+13, -0x1.8df76c8b43958p+10, 0x1.b8dc5a1cac083p+10, 0x1.c9875c28f5c29p+13,
        -0x1.a31f4bc6a7efap+12, -0x1.6ed851eb851ecp+10, 0x1.3f75f3b645a1dp+10, 0x1.cddae147ae148p+13, -0x1.452aeb851eb85p+14, 0x1.97151eb851eb8p+8,
        0x1.9e14432ca57a8p+9, 0x1.d103ae147ae14p+13, -0x1.103e020c49ba6p+13, -0x1.5e1cfaacd9e84p+7, 0x1.35f4bc6a7ef9ep+8, 0x1.d30f333333333p+13,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0,
        0x0.0p+0, 0x0.0p+0, 0x0.0p+0, 0x0.0p+0, -0x1.406b8d4fdf3b6p+11, 0x1.d16b020c49ba6p+6,
        0x0.0p+0, 0x0.0p+0, -0x1.39c23851eb852p+15, 0x1.d0b23d70a3d71p+10, 0x1.13d1cc100e6b0p+0, 0x1.b2159161bcb38p-9,
        -0x1.efe019999999ap+17, 0x1.7857ae147ae14p+13, 0x1.4e0327674d163p+4, 0x1.5b9b4413ab2d9p-4, -0x1.a25c900000000p+19, 0x1.4f4223d70a3d7p+15,
        0x1.4ba25aee631f9p+7, 0x1.d02e8e88c45f4p-1, -0x1.c33d800000000p+20, 0x1.83513d70a3d71p+16, 0x1.75465c91d14e4p+9, 0x1.644bf4cb1897ap+2,
        -0x1.6700c80000000p+21, 0x1.44468cccccccdp+17, 0x1.18f0ed916872bp+11, 0x1.70a2f05a708eep+4, -0x1.9b67d00000000p+21, 0x1.9829d9999999ap+17,
        0x1.393aa7ef9db23p+12, 0x1.1be47991bc558p+6, -0x1.8df1500000000p+21, 0x1.aaf8000000000p+17, 0x1.15e4851eb851fp+13, 0x1.5b2d77318fc50p+7,
        -0x1.7a0eb80000000p+21, 0x1.8cfd333333333p+17, 0x1.a1a399999999ap+13, 0x1.645c985f06f69p+8, -0x1.bcb6600000000p+20, 0x1.18aad9999999ap+17,
        0x1.13c4eb851eb85p+14, 0x1.3fbcbfb15b574p+9, -0x1.b7f3300000000p+20, 0x1.c9be4cccccccdp+16, 0x1.4b10147ae147bp+14, 0x1.0115916872b02p+10,
        -0x1.e8a3800000000p+19, 0x1.ede4a3d70a3d7p+15, 0x1.72c01eb851eb8p+14, 0x1.7d7083126e979p+10, -0x1.77871cccccccdp+19, 0x1.11c7851eb851fp+15,
        0x1.872b51eb851ecp+14, 0x1.0870ed916872bp+11, -0x1.7e5059999999ap+18, 0x1.89aba5e353f7dp+12, 0x1.8b208f5c28f5cp+14, 0x1.5ba88b4395810p+11,
        -0x1.2877133333333p+18, -0x1.46458d4fdf3b6p+12, 0x1.81c71eb851eb8p+14, 0x1.b572e147ae148p+11, -0x1.bb94000000000p+16, -0x1.1348147ae147bp+14,
        0x1.6eff70a3d70a4p+14, 0x1.09bfa1cac0831p+12, -0x1.5ff399999999ap+17, -0x1.eaadae147ae14p+13, 0x1.56761eb851eb8p+14, 0x1.399a666666666p+12,
        0x1.0a9cb851eb852p+14, -0x1.8dbc99999999ap+14, 0x1.397f47ae147aep+14, 0x1.698599999999ap+12, -0x1.0984570a3d70ap+16, -0x1.188770a3d70a4p+14,
        0x1.1b9b99999999ap+14, 0x1.9832d916872b0p+12, -0x1.183f1eb851eb8p+14, -0x1.2db3d70a3d70ap+14, 0x1.fcd4e147ae148p+13, 0x1.c58f2f1a9fbe7p+12,
        -0x1.6b87b851eb852p+14, -0x1.02c670a3d70a4p+14, 0x1.c31c000000000p+13, 0x1.f0d0bc6a7ef9ep+12, 0x1.bb11147ae147bp+14, -0x1.0ca8851eb851fp+14,
        0x1.8c42e147ae148p+13, 0x1.0cd4fdf3b645ap+13, -0x1.f418a3d70a3d7p+14, -0x1.4342000000000p+13, 0x1.5c1d70a3d70a4p+13, 0x1.1fdf26e978d50p+13,
        -0x1.238f666666666p+14, -0x1.452799999999ap+13, 0x1.2fd8126e978d5p+13, 0x1.31c2a7ef9db23p+13, 0x1.1c885c28f5c29p+15, -0x1.86fe28f5c28f6p+13,
        0x1.0435126e978d5p+13, 0x1.422f99999999ap+13, -0x1.16a770a3d70a4p+15, -0x1.16e95810624ddp+12, 0x1.c2048f5c28f5cp+12, 0x1.50fcccccccccdp+13,
        0x1.3aa3851eb851fp+13, -0x1.f6c9ef9db22d1p+12, 0x1.81408b4395810p+12, 0x1.5ec0666666666p+13, -0x1.7c33eb851eb85p+13, -0x1.1d6249ba5e354p+12,
        0x1.44ee1cac08312p+12, 0x1.6aeee147ae148p+13, 0x1.49660c49ba5e3p+11, -0x1.4786978d4fdf4p+12, 0x1.0f5ac8b439581p+12, 0x1.75d8f5c28f5c3p+13,
        -0x1.2c52f7ced9168p+13, -0x1.8272e978d4fdfp+11, 0x1.c016872b020c5p+11, 0x1.7f52a3d70a3d7p+13, -0x1.6e092b020c49cp+12, -0x1.7f1f3b645a1cbp+11,
        0x1.6a42147ae147bp+11, 0x1.8793333333333p+13, -0x1.51843d70a3d71p+13, -0x1.fe3a1cac08312p+10, 0x1.1974dd2f1a9fcp+11, 0x1.8e74e147ae148p+13,
        -0x1.5d37d70a3d70ap+13, -0x1.977ef9db22d0ep+10, 0x1.97c322d0e5604p+10, 0x1.93fab851eb852p+13, -0x1.326d51eb851ecp+14, -0x1.cc314e3bcd35bp+7,
        0x1.0280000000000p+10, 0x1.9802e147ae148p+13, -0x1.92a9333333333p+13, -0x1.829cc100e6afdp+5, 0x1.a98c226809d49p+8, 0x1.9a87c28f5c28fp+13,
    },
};

static const f64 g_hosek_limb_darkening[11][6] = {
    {
        0x1.670b06c43f5f9p-4, 0x1.88cb07d0aed9ap-1, 0x1.50f57f737da62p-1, -0x1.078f47304039bp+0, 0x1.68168b5cbff47p-1, -0x1.7e6eeb702602dp-3,
    },
    {
        0x1.f79d909f1f14ap-4, 0x1.03458cd20afa3p+0, 0x1.e8d4bad7d7c2dp-3, -0x1.1f40a2877ee4ep+0, 0x1.2bbe22e5de15dp+0, -0x1.b3254e6e221c9p-2,
    },
    {
        0x1.f9e6ab9b23dd5p-4, 0x1.159ddc1e7967dp+0, -0x1.9f5515054ac2ap-2, 0x1.7b862b27cbf6ep-2, -0x1.ecae642bf9831p-3, 0x1.14639a034be4ep-4,
    },
    {
        0x1.4495e17e34b94p-3, 0x1.3bc408d8ec95cp+0, -0x1.c062d40aaeafbp-1, 0x1.b733226c3b928p-1, -0x1.f08e9b38d60a6p-2, 0x1.c639d5e4a3832p-4,
    },
    {
        0x1.96b4c7f349386p-3, 0x1.4e191148fd9fdp+0, -0x1.428e0c9d9d346p+0, 0x1.7f4d1633482bfp+0, -0x1.0a5c3dee78184p+0, 0x1.32b4528283d36p-2,
    },
    {
        0x1.e5460aa64c2f8p-3, 0x1.4c9cf56eac860p+0, -0x1.47c45cbbc2b95p+0, 0x1.60aa64c2f837bp+0, -0x1.b379fa97e132bp-1, 0x1.bc89f40a2877fp-3,
    },
    {
        0x1.135fc3b4f6167p-2, 0x1.57db4cc250721p+0, -0x1.9592b7fe08af0p+0, 0x1.e9a75cd0bb6edp+0, -0x1.504189374bc6ap+0, 0x1.7de69ad42c3cap-2,
    },
    {
        0x1.32ffd1dcd7061p-2, 0x1.5dff822bbecabp+0, -0x1.cf102363b2570p+0, 0x1.257f0ed3d859dp+1, -0x1.9b1f8a0902de0p+0, 0x1.d1ca7d6733ebcp-2,
    },
    {
        0x1.578feef5ec80cp-2, 0x1.4ed330941c821p+0, -0x1.cb37c99ae924fp+0, 0x1.392599ed7c6fcp+1, -0x1.e40cc78e9f6a9p+0, 0x1.30858ff759685p-1,
    },
    {
        0x1.74be40420f6f1p-2, 0x1.45edd052934adp+0, -0x1.bcfd4bf0995abp+0, 0x1.2486594af4f0ep+1, -0x1.b3b83cf2cf95dp+0, 0x1.0917939a7c17bp-1,
    },
    {
        0x1.8f0e90bc7b45fp-2, 0x1.3eab367a0f909p+0, -0x1.b273d5bab2181p+0, 0x1.11ff822bbecabp+1, -0x1.849d9d3458cd2p+0, 0x1.c29068986fcdfp-2,
    },
};


// Perceptually uniform Inferno & Plasma colormaps (6th-degree Chebyshev/polynomial fits)
static Vec3f img_colormap_eval(i32 cmap_id, f32 t) {
    if (!(t >= 0.0f)) t = 0.0f;
    else if (t > 1.0f) t = 1.0f;
    if (cmap_id == 0) { // Viridis (exact 256-entry v4 table)
        i32 idx = (i32)(t * 256.0f);
        if (idx >= 256) idx = 255;
        if (idx < 0) idx = 0;
        return vec3(g_viridis_lut[idx][0], g_viridis_lut[idx][1], g_viridis_lut[idx][2]);
    }
    if (cmap_id == 3) { // Magma (exact 256-entry FLIP table)
        i32 idx = (i32)(t * 256.0f);
        if (idx >= 256) idx = 255;
        if (idx < 0) idx = 0;
        return vec3(g_magma_lut[idx][0], g_magma_lut[idx][1], g_magma_lut[idx][2]);
    }
    if (cmap_id == 1) { // Inferno
        static const f32 c[7][3] = {
            {  0.0002189403691192265f,  0.001651004631001012f, -0.01948089843709184f },
            {  0.1065134194856116f,     0.5639564367884091f,    3.932712388889277f   },
            { 11.60249308247187f,      -3.972853965665698f,   -15.9423941062914f     },
            {-41.70399613139459f,      17.43639888205313f,     44.35414519872813f    },
            { 77.162935699427f,       -33.40235894210092f,    -81.80730925738993f    },
            {-71.31942824499214f,      32.62606426397723f,     73.20951985803202f    },
            { 25.13112622477341f,     -12.24266895238567f,    -23.07032500287172f    },
        };
        f32 out[3];
        for (i32 k = 0; k < 3; ++k) {
            f32 v = c[6][k];
            for (i32 d = 5; d >= 0; --d) v = c_fmaf(v, t, c[d][k]);
            out[k] = f32_clamp(v, 0.0f, 1.0f);
        }
        return vec3(out[0], out[1], out[2]);
    }
    // Plasma (cmap_id == 2)
    static const f32 c[7][3] = {
        {  0.05873234392399702f,   0.02333670892565664f,   0.5433401826748754f  },
        {  2.176514634195958f,     0.2383834171260182f,    0.7539604599784036f  },
        { -2.689460476458034f,    -7.455851135738909f,     3.110799939717086f   },
        {  6.130348345893603f,    42.3461881477227f,     -28.51885465332158f    },
        {-11.10743619062271f,    -82.66631109428045f,     60.13984767418263f    },
        { 10.02306557647065f,     71.41361770095349f,    -54.07218655560067f    },
        { -3.658713842777788f,   -22.93153465461149f,     18.19190778539828f    },
    };
    f32 out[3];
    for (i32 k = 0; k < 3; ++k) {
        f32 v = c[6][k];
        for (i32 d = 5; d >= 0; --d) v = c_fmaf(v, t, c[d][k]);
        out[k] = f32_clamp(v, 0.0f, 1.0f);
    }
    return vec3(out[0], out[1], out[2]);
}

// ============================================================================
// 7. Exact Separable Multi-Threaded FLIP Metric (Andersson et al. 2020, v4 Parity)
// ============================================================================

typedef struct {
    f32 ppd;
    f32 monitor_distance;
    f32 monitor_width;
    f32 monitor_res_x;
} FlipOptions;

PBRT_INLINE FlipOptions flip_default_options(void) {
    return (FlipOptions){ 0.0f, 0.7f, 0.7f, 3840.0f };
}

PBRT_INLINE Vec3f flip_srgb_to_ycxcz(Vec3f c) {
    // Exact flip.cpp sRGB2LinearRGB().LinearRGB2XYZ().XYZ2YCxCz()
    f32 r = (c.x <= 0.04045f) ? (c.x / 12.92f) : c_powf((c.x + 0.055f) / 1.055f, 2.4f);
    f32 g = (c.y <= 0.04045f) ? (c.y / 12.92f) : c_powf((c.y + 0.055f) / 1.055f, 2.4f);
    f32 b = (c.z <= 0.04045f) ? (c.z / 12.92f) : c_powf((c.z + 0.055f) / 1.055f, 2.4f);

    const f32 a11 = 10135552.0f / 24577794.0f;
    const f32 a12 = 8788810.0f  / 24577794.0f;
    const f32 a13 = 4435075.0f  / 24577794.0f;
    const f32 a21 = 2613072.0f  / 12288897.0f;
    const f32 a22 = 8788810.0f  / 12288897.0f;
    const f32 a23 = 887015.0f   / 12288897.0f;
    const f32 a31 = 1425312.0f  / 73733382.0f;
    const f32 a32 = 8788810.0f  / 73733382.0f;
    const f32 a33 = 70074185.0f / 73733382.0f;

    f32 X = (a11 * r + a12 * g + a13 * b) / 0.950428545377181f;
    f32 Y = (a21 * r + a22 * g + a23 * b);
    f32 Z = (a31 * r + a32 * g + a33 * b) / 1.088900370798128f;

    return vec3(116.0f * Y - 16.0f, 500.0f * (X - Y), 200.0f * (Y - Z));
}

PBRT_INLINE Vec3f flip_ycxcz_to_lab_hunt(f32 Y, f32 Cx, f32 Cz) {
    // YCxCz -> XYZ -> LinearRGB -> clamp[0,1] -> LinearRGB2XYZ -> XYZ2CIELab -> Hunt
    const f32 rx = 0.950428545377181f;
    const f32 rz = 1.088900370798128f;
    f32 Yy = (Y + 16.0f) / 116.0f;
    f32 X = (Yy + Cx / 500.0f) * rx;
    f32 Yv = Yy;
    f32 Z = (Yy - Cz / 200.0f) * rz;

    f32 lr = f32_clamp( 3.241003232976358f * X - 1.537398969488785f * Yv - 0.498615881996363f * Z, 0.0f, 1.0f);
    f32 lg = f32_clamp(-0.969224252202516f * X + 1.875929983695176f * Yv + 0.041554226340085f * Z, 0.0f, 1.0f);
    f32 lb = f32_clamp( 0.055639419851975f * X - 0.204011206123910f * Yv + 1.057148977187533f * Z, 0.0f, 1.0f);

    const f32 a11 = 10135552.0f / 24577794.0f;
    const f32 a12 = 8788810.0f  / 24577794.0f;
    const f32 a13 = 4435075.0f  / 24577794.0f;
    const f32 a21 = 2613072.0f  / 12288897.0f;
    const f32 a22 = 8788810.0f  / 12288897.0f;
    const f32 a23 = 887015.0f   / 12288897.0f;
    const f32 a31 = 1425312.0f  / 73733382.0f;
    const f32 a32 = 8788810.0f  / 73733382.0f;
    const f32 a33 = 70074185.0f / 73733382.0f;

    f32 x2 = c_fabsf(a11 * lr + a12 * lg + a13 * lb) / rx;
    f32 y2 = c_fabsf(a21 * lr + a22 * lg + a23 * lb);
    f32 z2 = c_fabsf(a31 * lr + a32 * lg + a33 * lb) / rz;

    x2 = (x2 > 0.008856f) ? c_powf(x2, 1.0f / 3.0f) : (7.787f * x2 + 16.0f / 116.0f);
    y2 = (y2 > 0.008856f) ? c_powf(y2, 1.0f / 3.0f) : (7.787f * y2 + 16.0f / 116.0f);
    z2 = (z2 > 0.008856f) ? c_powf(z2, 1.0f / 3.0f) : (7.787f * z2 + 16.0f / 116.0f);

    f32 L = 116.0f * y2 - 16.0f;
    f32 a = 500.0f * (x2 - y2);
    f32 b = 200.0f * (y2 - z2);
    return vec3(L, 0.01f * L * a, 0.01f * L * b);
}

PBRT_INLINE f32 flip_hyab(Vec3f a, Vec3f b) {
    f32 dL = c_fabsf(a.x - b.x);
    f32 da = a.y - b.y, db = a.z - b.z;
    return dL + c_sqrtf(da * da + db * db);
}

static f32 flip_compute_cmax(void) {
    // Exact flip.cpp computeMaxDistance(): green vs blue in Lab+Hunt
    const f32 a11 = 10135552.0f / 24577794.0f, a12 = 8788810.0f / 24577794.0f, a13 = 4435075.0f / 24577794.0f;
    const f32 a21 = 2613072.0f  / 12288897.0f, a22 = 8788810.0f / 12288897.0f, a23 = 887015.0f  / 12288897.0f;
    const f32 a31 = 1425312.0f  / 73733382.0f, a32 = 8788810.0f / 73733382.0f, a33 = 70074185.0f / 73733382.0f;
    const f32 rx = 0.950428545377181f, rz = 1.088900370798128f;
    (void)a11; (void)a21; (void)a31;

    f32 gx = a12 / rx, gy = a22, gz = a32 / rz;
    gx = gx > 0.008856f ? c_powf(gx, 1.0f / 3.0f) : 7.787f * gx + 16.0f / 116.0f;
    gy = gy > 0.008856f ? c_powf(gy, 1.0f / 3.0f) : 7.787f * gy + 16.0f / 116.0f;
    gz = gz > 0.008856f ? c_powf(gz, 1.0f / 3.0f) : 7.787f * gz + 16.0f / 116.0f;
    f32 gL = 116.0f * gy - 16.0f;
    Vec3f gH = vec3(gL, 0.01f * gL * 500.0f * (gx - gy), 0.01f * gL * 200.0f * (gy - gz));

    f32 bx = a13 / rx, by = a23, bz = a33 / rz;
    bx = bx > 0.008856f ? c_powf(bx, 1.0f / 3.0f) : 7.787f * bx + 16.0f / 116.0f;
    by = by > 0.008856f ? c_powf(by, 1.0f / 3.0f) : 7.787f * by + 16.0f / 116.0f;
    bz = bz > 0.008856f ? c_powf(bz, 1.0f / 3.0f) : 7.787f * bz + 16.0f / 116.0f;
    f32 bL = 116.0f * by - 16.0f;
    Vec3f bH = vec3(bL, 0.01f * bL * 500.0f * (bx - by), 0.01f * bL * 200.0f * (by - bz));

    return c_powf(flip_hyab(gH, bH), 0.7f);
}

typedef struct {
    const f32 *src;
    f32       *dst;
    const f32 *k;
    i32        w, h, rad;
} FlipConv1DCtx;

static void flip_conv1d_x(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const FlipConv1DCtx *c = (const FlipConv1DCtx *)vctx;
    i32 w = c->w, rad = c->rad;
    const f32 *k = c->k;
    for (i64 y = y0; y < y1; ++y) {
        const f32 *sr = c->src + (usize)y * (usize)w;
        f32 *dr = c->dst + (usize)y * (usize)w;
        for (i32 x = 0; x < w; ++x) {
            f32 acc = 0.0f;
            if (x >= rad && x + rad < w) {
                const f32 *sp = sr + (x - rad);
                for (i32 i = 0; i <= 2 * rad; ++i)
                    acc += k[i] * sp[i];
            } else {
                for (i32 i = -rad; i <= rad; ++i) {
                    i32 xx = i32_clamp(x + i, 0, w - 1);
                    acc += k[i + rad] * sr[xx];
                }
            }
            dr[x] = acc;
        }
    }
}

static void flip_conv1d_y(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const FlipConv1DCtx *c = (const FlipConv1DCtx *)vctx;
    i32 w = c->w, h = c->h, rad = c->rad;
    const f32 *k = c->k;
    for (i64 y = y0; y < y1; ++y) {
        f32 *dr = c->dst + (usize)y * (usize)w;
        memset(dr, 0, (usize)w * sizeof(f32));
        for (i32 i = -rad; i <= rad; ++i) {
            i32 yy = i32_clamp((i32)y + i, 0, h - 1);
            f32 wt = k[i + rad];
            const f32 *sr = c->src + (usize)yy * (usize)w;
            for (i32 x = 0; x < w; ++x)
                dr[x] += wt * sr[x];
        }
    }
}

static void flip_convolve_sep(const f32 *src, f32 *tmp, f32 *dst, i32 w, i32 h,
                              const f32 *kx, const f32 *ky, i32 rad) {
    FlipConv1DCtx cx = { src, tmp, kx, w, h, rad };
    sys_parallel_for(0, h, 8, flip_conv1d_x, &cx);
    FlipConv1DCtx cy = { tmp, dst, ky, w, h, rad };
    sys_parallel_for(0, h, 8, flip_conv1d_y, &cy);
}

typedef struct {
    const f32 *test_rgb, *ref_rgb;
    f32 *tY, *tCx, *tCz, *rY, *rCx, *rCz;
    f32 *tGray, *rGray;
    i32 w, h;
} FlipInitCtx;

static void flip_init_rows(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const FlipInitCtx *c = (const FlipInitCtx *)vctx;
    i32 w = c->w;
    for (i64 y = y0; y < y1; ++y) {
        usize base = (usize)y * (usize)w;
        for (i32 x = 0; x < w; ++x) {
            usize i = base + (usize)x;
            Vec3f t = flip_srgb_to_ycxcz(vec3(c->test_rgb[3 * i + 0], c->test_rgb[3 * i + 1], c->test_rgb[3 * i + 2]));
            Vec3f r = flip_srgb_to_ycxcz(vec3(c->ref_rgb[3 * i + 0],  c->ref_rgb[3 * i + 1],  c->ref_rgb[3 * i + 2]));
            c->tY[i] = t.x; c->tCx[i] = t.y; c->tCz[i] = t.z;
            c->rY[i] = r.x; c->rCx[i] = r.y; c->rCz[i] = r.z;
            c->tGray[i] = (t.x + 16.0f) / 116.0f;
            c->rGray[i] = (r.x + 16.0f) / 116.0f;
        }
    }
}

typedef struct {
    const f32 *tY, *tCx, *tCz, *rY, *rCx, *rCz;
    f32 *cdiff;
    f32 cmax, pccmax;
    i32 w;
} FlipColorDiffCtx;

static void flip_colordiff_rows(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const FlipColorDiffCtx *c = (const FlipColorDiffCtx *)vctx;
    const f32 gqc = 0.7f, gpt = 0.95f;
    i32 w = c->w;
    for (i64 y = y0; y < y1; ++y) {
        usize base = (usize)y * (usize)w;
        for (i32 x = 0; x < w; ++x) {
            usize i = base + (usize)x;
            Vec3f tLab = flip_ycxcz_to_lab_hunt(c->tY[i], c->tCx[i], c->tCz[i]);
            Vec3f rLab = flip_ycxcz_to_lab_hunt(c->rY[i], c->rCx[i], c->rCz[i]);
            f32 err = c_powf(flip_hyab(tLab, rLab), gqc);
            if (err < c->pccmax)
                err *= gpt / c->pccmax;
            else
                err = gpt + ((err - c->pccmax) / (c->cmax - c->pccmax)) * (1.0f - gpt);
            c->cdiff[i] = err;
        }
    }
}

typedef struct {
    const f32 *cdiff;
    const f32 *teX, *teY, *reX, *reY;
    const f32 *tpX, *tpY, *rpX, *rpY;
    f32       *out;
    i32        w;
} FlipCombineCtx;

static void flip_combine_rows(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const FlipCombineCtx *c = (const FlipCombineCtx *)vctx;
    const f32 inv_sqrt2 = 1.0f / PBRT_SQRT2;
    i32 w = c->w;
    for (i64 y = y0; y < y1; ++y) {
        usize base = (usize)y * (usize)w;
        for (i32 x = 0; x < w; ++x) {
            usize i = base + (usize)x;
            f32 e_t = c_sqrtf(c->teX[i] * c->teX[i] + c->teY[i] * c->teY[i]);
            f32 e_r = c_sqrtf(c->reX[i] * c->reX[i] + c->reY[i] * c->reY[i]);
            f32 p_t = c_sqrtf(c->tpX[i] * c->tpX[i] + c->tpY[i] * c->tpY[i]);
            f32 p_r = c_sqrtf(c->rpX[i] * c->rpX[i] + c->rpY[i] * c->rpY[i]);
            f32 ed = c_fabsf(e_t - e_r);
            f32 pd = c_fabsf(p_t - p_r);
            f32 fdiff = c_powf(inv_sqrt2 * f32_max(ed, pd), 0.5f);
            c->out[i] = c_powf(c->cdiff[i], 1.0f - fdiff);
        }
    }
}

static bool img_compute_flip(const f32 *test_rgb, const f32 *ref_rgb, f32 *out_err,
                             i32 w, i32 h, FlipOptions opt) {
    if (w <= 0 || h <= 0 || !test_rgb || !ref_rgb || !out_err)
        return false;

    if ((i64)w * h >= 4096)
        ensure_parallel_pool();

    f32 ppd = opt.ppd > 0.0f
                  ? opt.ppd
                  : opt.monitor_distance * (opt.monitor_res_x / opt.monitor_width) * (PBRT_PI / 180.0f);
    if (!(ppd > 0.0f) || !c_isfinitef(ppd) || ppd > 1e5f)
        return false;
    usize npix = (usize)w * (usize)h;
    usize pbytes = npix * sizeof(f32);

    // Allocate reusable planar buffers
    f32 *planes[10] = {};
    for (i32 i = 0; i < 10; ++i) {
        planes[i] = (f32 *)sys_alloc(pbytes);
        if (!planes[i]) {
            for (i32 j = 0; j < i; ++j) sys_free(planes[j]);
            return false;
        }
    }
    f32 *tY = planes[0], *tCx = planes[1], *tCz = planes[2];
    f32 *rY = planes[3], *rCx = planes[4], *rCz = planes[5];
    f32 *tGray = planes[6], *rGray = planes[7];
    f32 *tmp0 = planes[8], *tmp1 = planes[9];

    // 1. Convert both images to YCxCz + normalized achromatic gray
    FlipInitCtx ic = { test_rgb, ref_rgb, tY, tCx, tCz, rY, rCx, rCz, tGray, rGray, w, h };
    sys_parallel_for(0, h, 8, flip_init_rows, &ic);

    // 2. Separable CSF spatial filters (exact algebraic decomposition of flip.cpp!)
    const f32 deltaX = 1.0f / ppd;
    const f32 pi_sq = PBRT_PI * PBRT_PI;
    const i32 csf_rad = (i32)c_ceilf(3.0f * c_sqrtf(0.04f / (2.0f * pi_sq)) * ppd);
    const i32 csf_w = 2 * csf_rad + 1;

    f32 *k_y   = (f32 *)sys_alloc((usize)csf_w * sizeof(f32));
    f32 *k_cx  = (f32 *)sys_alloc((usize)csf_w * sizeof(f32));
    f32 *k_cz1 = (f32 *)sys_alloc((usize)csf_w * sizeof(f32));
    f32 *k_cz2 = (f32 *)sys_alloc((usize)csf_w * sizeof(f32));
    if (!k_y || !k_cx || !k_cz1 || !k_cz2) {
        sys_free(k_y); sys_free(k_cx); sys_free(k_cz1); sys_free(k_cz2);
        for (i32 i = 0; i < 10; ++i) sys_free(planes[i]);
        return false;
    }

    f32 sy = 0.0f, scx = 0.0f, scz1 = 0.0f, scz2 = 0.0f;
    for (i32 i = 0; i < csf_w; ++i) {
        f32 d = (f32)(i - csf_rad) * deltaX;
        f32 d2 = d * d;
        k_y[i]   = c_expf(-pi_sq * d2 / 0.0047f); sy   += k_y[i];
        k_cx[i]  = c_expf(-pi_sq * d2 / 0.0053f); scx  += k_cx[i];
        k_cz1[i] = c_expf(-pi_sq * d2 / 0.04f);   scz1 += k_cz1[i];
        k_cz2[i] = c_expf(-pi_sq * d2 / 0.025f);  scz2 += k_cz2[i];
    }
    for (i32 i = 0; i < csf_w; ++i) {
        k_y[i]  /= sy;
        k_cx[i] /= scx;
    }
    // Cz = (w1 * G1 + w2 * G2) normalized by exact 2D sum
    f32 c1_cz = 34.1f * c_sqrtf(PBRT_PI / 0.04f);
    f32 c2_cz = 13.5f * c_sqrtf(PBRT_PI / 0.025f);
    f32 s2d_cz = c1_cz * scz1 * scz1 + c2_cz * scz2 * scz2;
    f32 scale_cz1 = c1_cz / s2d_cz;
    f32 scale_cz2 = c2_cz / s2d_cz;

    // Filter test Y, Cx, Cz (overwrite tY, tCx, tCz in-place using tmp0/tmp1)
    flip_convolve_sep(tY,  tmp0, tY,  w, h, k_y,  k_y,  csf_rad);
    flip_convolve_sep(tCx, tmp0, tCx, w, h, k_cx, k_cx, csf_rad);
    flip_convolve_sep(tCz, tmp0, tmp1, w, h, k_cz1, k_cz1, csf_rad);
    flip_convolve_sep(tCz, tmp0, tCz,  w, h, k_cz2, k_cz2, csf_rad);
    for (usize i = 0; i < npix; ++i) tCz[i] = scale_cz1 * tmp1[i] + scale_cz2 * tCz[i];

    // Filter ref Y, Cx, Cz
    flip_convolve_sep(rY,  tmp0, rY,  w, h, k_y,  k_y,  csf_rad);
    flip_convolve_sep(rCx, tmp0, rCx, w, h, k_cx, k_cx, csf_rad);
    flip_convolve_sep(rCz, tmp0, tmp1, w, h, k_cz1, k_cz1, csf_rad);
    flip_convolve_sep(rCz, tmp0, rCz,  w, h, k_cz2, k_cz2, csf_rad);
    for (usize i = 0; i < npix; ++i) rCz[i] = scale_cz1 * tmp1[i] + scale_cz2 * rCz[i];

    sys_free(k_y); sys_free(k_cx); sys_free(k_cz1); sys_free(k_cz2);

    // 3. Color difference into tmp0 (cdiff), freeing tY..rCz to be reused for feature maps!
    f32 cmax = flip_compute_cmax();
    FlipColorDiffCtx cdc = { tY, tCx, tCz, rY, rCx, rCz, tmp0, cmax, 0.4f * cmax, w };
    sys_parallel_for(0, h, 8, flip_colordiff_rows, &cdc);

    // 4. Feature pipeline (exact separable edge & point filters)
    const f32 std_dev = 0.5f * 0.082f * ppd;
    const i32 det_rad = (i32)c_ceilf(3.0f * std_dev);
    const i32 det_w = 2 * det_rad + 1;
    f32 *kg = (f32 *)sys_alloc((usize)det_w * sizeof(f32));
    f32 *ke = (f32 *)sys_alloc((usize)det_w * sizeof(f32));
    f32 *kp = (f32 *)sys_alloc((usize)det_w * sizeof(f32));
    f32 *rpX = (f32 *)sys_alloc(pbytes);
    f32 *rpY = (f32 *)sys_alloc(pbytes);
    f32 *hblur = (f32 *)sys_alloc(pbytes);
    if (!kg || !ke || !kp || !rpX || !rpY || !hblur) {
        sys_free(kg); sys_free(ke); sys_free(kp); sys_free(rpX); sys_free(rpY); sys_free(hblur);
        for (i32 i = 0; i < 10; ++i) sys_free(planes[i]);
        return false;
    }

    f32 sum_g = 0.0f, pos_e = 0.0f, neg_e = 0.0f, pos_p = 0.0f, neg_p = 0.0f;
    f32 inv2sd2 = 1.0f / (2.0f * std_dev * std_dev);
    f32 inv_sd2 = 1.0f / (std_dev * std_dev);
    for (i32 i = 0; i < det_w; ++i) {
        f32 d = (f32)(i - det_rad);
        f32 g = c_expf(-d * d * inv2sd2);
        f32 we = -d * g;
        f32 wp = (d * d * inv_sd2 - 1.0f) * g;
        kg[i] = g;
        ke[i] = we;
        kp[i] = wp;
        sum_g += g;
        if (we > 0.0f) pos_e += we; else neg_e += -we;
        if (wp > 0.0f) pos_p += wp; else neg_p += -wp;
    }
    for (i32 i = 0; i < det_w; ++i) {
        kg[i] /= sum_g;
        ke[i] /= (ke[i] > 0.0f) ? pos_e : (neg_e > 0.0f ? neg_e : 1.0f);
        kp[i] /= (kp[i] > 0.0f) ? pos_p : (neg_p > 0.0f ? neg_p : 1.0f);
    }

    // Reuse planes[0..5] as: teX=tY, teY=tCx, tpX=tCz, tpY=rY, reX=rCx, reY=rCz; vblur=tmp1
    f32 *teX = tY, *teY = tCx, *tpX = tCz, *tpY = rY, *reX = rCx, *reY = rCz, *vblur = tmp1;

    // Test image features
    {
        FlipConv1DCtx c1 = { tGray, vblur, kg, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_y, &c1);
        FlipConv1DCtx c2 = { tGray, hblur, kg, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_x, &c2);

        FlipConv1DCtx c3 = { vblur, teX, ke, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_x, &c3);
        FlipConv1DCtx c4 = { hblur, teY, ke, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_y, &c4);

        FlipConv1DCtx c5 = { vblur, tpX, kp, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_x, &c5);
        FlipConv1DCtx c6 = { hblur, tpY, kp, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_y, &c6);
    }

    // Reference image features
    {
        FlipConv1DCtx c1 = { rGray, vblur, kg, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_y, &c1);
        FlipConv1DCtx c2 = { rGray, hblur, kg, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_x, &c2);

        FlipConv1DCtx c3 = { vblur, reX, ke, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_x, &c3);
        FlipConv1DCtx c4 = { hblur, reY, ke, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_y, &c4);

        FlipConv1DCtx c5 = { vblur, rpX, kp, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_x, &c5);
        FlipConv1DCtx c6 = { hblur, rpY, kp, w, h, det_rad };
        sys_parallel_for(0, h, 8, flip_conv1d_y, &c6);
    }

    // 5. Final FLIP combine
    FlipCombineCtx comb = { tmp0, teX, teY, reX, reY, tpX, tpY, rpX, rpY, out_err, w };
    sys_parallel_for(0, h, 8, flip_combine_rows, &comb);

    sys_free(kg); sys_free(ke); sys_free(kp);
    sys_free(rpX); sys_free(rpY); sys_free(hblur);
    for (i32 i = 0; i < 10; ++i) sys_free(planes[i]);
    return true;
}

// ============================================================================
// 8. Hosek-Wilkie v1.4a Spectral Sky Model (Exact ArHosekSkyModel Parity)
// ============================================================================

typedef struct {
    f64 configs[11][9];
    f64 radiances[11];
    f64 turbidity;
    f64 solar_radius;
    f64 emission_correction_factor_sky[11];
    f64 emission_correction_factor_sun[11];
    f64 albedo;
    f64 elevation;
} HosekSkyState;

static void hosek_cook_config(const f64 *dataset, f64 config[9], f64 turbidity, f64 albedo, f64 solar_elev) {
    i32 it = (i32)turbidity;
    f64 tr = turbidity - (f64)it;
    f64 se = c_pow(solar_elev / (PBRT_PI_D * 0.5), 1.0 / 3.0);
    f64 om = 1.0 - se;
    f64 b0 = om * om * om * om * om;
    f64 b1 = 5.0 * om * om * om * om * se;
    f64 b2 = 10.0 * om * om * om * se * se;
    f64 b3 = 10.0 * om * om * se * se * se;
    f64 b4 = 5.0 * om * se * se * se * se;
    f64 b5 = se * se * se * se * se;

    const f64 *m0 = dataset + (9 * 6 * (it - 1));
    const f64 *m1 = dataset + (9 * 6 * 10 + 9 * 6 * (it - 1));
    for (i32 i = 0; i < 9; ++i) {
        f64 v0 = b0 * m0[i] + b1 * m0[i + 9] + b2 * m0[i + 18] + b3 * m0[i + 27] + b4 * m0[i + 36] + b5 * m0[i + 45];
        f64 v1 = b0 * m1[i] + b1 * m1[i + 9] + b2 * m1[i + 18] + b3 * m1[i + 27] + b4 * m1[i + 36] + b5 * m1[i + 45];
        config[i] = (1.0 - albedo) * (1.0 - tr) * v0 + albedo * (1.0 - tr) * v1;
    }
    if (it == 10) return;

    const f64 *m2 = dataset + (9 * 6 * it);
    const f64 *m3 = dataset + (9 * 6 * 10 + 9 * 6 * it);
    for (i32 i = 0; i < 9; ++i) {
        f64 v2 = b0 * m2[i] + b1 * m2[i + 9] + b2 * m2[i + 18] + b3 * m2[i + 27] + b4 * m2[i + 36] + b5 * m2[i + 45];
        f64 v3 = b0 * m3[i] + b1 * m3[i + 9] + b2 * m3[i + 18] + b3 * m3[i + 27] + b4 * m3[i + 36] + b5 * m3[i + 45];
        config[i] += (1.0 - albedo) * tr * v2 + albedo * tr * v3;
    }
}

static f64 hosek_cook_radiance(const f64 *dataset, f64 turbidity, f64 albedo, f64 solar_elev) {
    i32 it = (i32)turbidity;
    f64 tr = turbidity - (f64)it;
    f64 se = c_pow(solar_elev / (PBRT_PI_D * 0.5), 1.0 / 3.0);
    f64 om = 1.0 - se;
    f64 b0 = om * om * om * om * om;
    f64 b1 = 5.0 * om * om * om * om * se;
    f64 b2 = 10.0 * om * om * om * se * se;
    f64 b3 = 10.0 * om * om * se * se * se;
    f64 b4 = 5.0 * om * se * se * se * se;
    f64 b5 = se * se * se * se * se;

    const f64 *m0 = dataset + (6 * (it - 1));
    const f64 *m1 = dataset + (6 * 10 + 6 * (it - 1));
    f64 v0 = b0 * m0[0] + b1 * m0[1] + b2 * m0[2] + b3 * m0[3] + b4 * m0[4] + b5 * m0[5];
    f64 v1 = b0 * m1[0] + b1 * m1[1] + b2 * m1[2] + b3 * m1[3] + b4 * m1[4] + b5 * m1[5];
    f64 res = (1.0 - albedo) * (1.0 - tr) * v0 + albedo * (1.0 - tr) * v1;
    if (it == 10) return res;

    const f64 *m2 = dataset + (6 * it);
    const f64 *m3 = dataset + (6 * 10 + 6 * it);
    f64 v2 = b0 * m2[0] + b1 * m2[1] + b2 * m2[2] + b3 * m2[3] + b4 * m2[4] + b5 * m2[5];
    f64 v3 = b0 * m3[0] + b1 * m3[1] + b2 * m3[2] + b3 * m3[3] + b4 * m3[4] + b5 * m3[5];
    res += (1.0 - albedo) * tr * v2 + albedo * tr * v3;
    return res;
}

static void hosek_state_init(HosekSkyState *s, f64 elevation, f64 turbidity, f64 albedo) {
    s->solar_radius = (0.51 * (PBRT_PI_D / 180.0)) * 0.5;
    s->turbidity = turbidity;
    s->albedo = albedo;
    s->elevation = elevation;
    for (i32 wl = 0; wl < 11; ++wl) {
        hosek_cook_config(g_hosek_datasets[wl], s->configs[wl], turbidity, albedo, elevation);
        s->radiances[wl] = hosek_cook_radiance(g_hosek_datasets_rad[wl], turbidity, albedo, elevation);
        s->emission_correction_factor_sun[wl] = 1.0;
        s->emission_correction_factor_sky[wl] = 1.0;
    }
}

static f64 hosek_get_radiance_internal(const f64 cfg[9], f64 theta, f64 gamma) {
    f64 ct = c_cos(theta);
    f64 cg = c_cos(gamma);
    f64 expM = c_exp(cfg[4] * gamma);
    f64 rayM = cg * cg;
    f64 denom = 1.0 + cfg[8] * cfg[8] - 2.0 * cfg[8] * cg;
    f64 mieM = (1.0 + rayM) / c_pow(denom, 1.5);
    f64 zenith = c_sqrt(ct > 0.0 ? ct : 0.0);
    return (1.0 + cfg[0] * c_exp(cfg[1] / (ct + 0.01))) *
           (cfg[2] + cfg[3] * expM + cfg[5] * rayM + cfg[6] * mieM + cfg[7] * zenith);
}

static f64 hosek_radiance(const HosekSkyState *s, f64 theta, f64 gamma, f64 wavelength) {
    i32 low_wl = (i32)((wavelength - 320.0) / 40.0);
    if (low_wl < 0 || low_wl >= 11) return 0.0;
    f64 interp = c_fmod((wavelength - 320.0) / 40.0, 1.0);
    f64 val_low = hosek_get_radiance_internal(s->configs[low_wl], theta, gamma) *
                  s->radiances[low_wl] * s->emission_correction_factor_sky[low_wl];
    if (interp < 1e-6) return val_low;
    f64 result = (1.0 - interp) * val_low;
    if (low_wl + 1 < 11) {
        result += interp *
                  hosek_get_radiance_internal(s->configs[low_wl + 1], theta, gamma) *
                  s->radiances[low_wl + 1] * s->emission_correction_factor_sky[low_wl + 1];
    }
    return result;
}

static f64 hosek_sr_internal(const HosekSkyState *s, i32 turbidity, i32 wl, f64 elevation) {
    constexpr i32 pieces = 45;
    constexpr i32 order = 4;
    i32 pos = 0;
    if (elevation > 0.0) {
        f64 p = c_pow(2.0 * elevation / PBRT_PI_D, 1.0 / 3.0) * (f64)pieces;
        pos = c_isnan(p) ? 0 : (i32)p;
    }
    if (pos < 0) pos = 0;
    if (pos > 44) pos = 44;
    f64 frac = (f64)pos / (f64)pieces;
    f64 break_x = frac * frac * frac * (PBRT_PI_D * 0.5);
    const f64 *coefs = g_hosek_solar_datasets[wl] + (order * pieces * turbidity + order * (pos + 1) - 1);
    f64 res = 0.0;
    f64 x = elevation - break_x;
    f64 x_exp = 1.0;
    for (i32 i = 0; i < order; ++i) {
        res += x_exp * (*coefs--);
        x_exp *= x;
    }
    return res * s->emission_correction_factor_sun[wl];
}

static f64 hosek_solar_radiance_direct(const HosekSkyState *s, f64 wavelength, f64 elevation, f64 gamma) {
    f64 sol_rad_sin = c_sin(s->solar_radius);
    f64 ar2 = 1.0 / (sol_rad_sin * sol_rad_sin);
    f64 sg = c_sin(gamma);
    f64 sc2 = 1.0 - ar2 * sg * sg;
    if (sc2 <= 0.0) return 0.0;
    f64 sample_cos = c_sqrt(sc2);
    if (sample_cos == 0.0) return 0.0;

    i32 turb_low = (i32)s->turbidity - 1;
    f64 turb_frac = s->turbidity - (f64)(turb_low + 1);
    if (turb_low >= 9) { turb_low = 8; turb_frac = 1.0; }
    if (turb_low < 0)  { turb_low = 0; turb_frac = 0.0; }

    i32 wl_low = (i32)((wavelength - 320.0) / 40.0);
    f64 wl_frac = c_fmod(wavelength, 40.0) / 40.0;
    if (wl_low >= 10) { wl_low = 9; wl_frac = 1.0; }
    if (wl_low < 0)   { wl_low = 0; wl_frac = 0.0; }

    f64 direct =
        (1.0 - turb_frac) * ((1.0 - wl_frac) * hosek_sr_internal(s, turb_low,     wl_low,     elevation) +
                                    wl_frac  * hosek_sr_internal(s, turb_low,     wl_low + 1, elevation)) +
              turb_frac   * ((1.0 - wl_frac) * hosek_sr_internal(s, turb_low + 1, wl_low,     elevation) +
                                    wl_frac  * hosek_sr_internal(s, turb_low + 1, wl_low + 1, elevation));

    f64 ld[6];
    for (i32 i = 0; i < 6; ++i)
        ld[i] = (1.0 - wl_frac) * g_hosek_limb_darkening[wl_low][i] +
                       wl_frac  * g_hosek_limb_darkening[wl_low + 1][i];

    f64 c2 = sample_cos * sample_cos;
    f64 c3 = c2 * sample_cos;
    f64 c4 = c2 * c2;
    f64 c5 = c4 * sample_cos;
    f64 darkening = ld[0] + ld[1] * sample_cos + ld[2] * c2 + ld[3] * c3 + ld[4] * c4 + ld[5] * c5;
    return direct * darkening;
}

static f64 hosek_solar_radiance(const HosekSkyState *s, f64 theta, f64 gamma, f64 wavelength) {
    f64 direct = hosek_solar_radiance_direct(s, wavelength, (PBRT_PI_D * 0.5) - theta, gamma);
    f64 inscatter = hosek_radiance(s, theta, gamma, wavelength);
    return direct + inscatter;
}

// ============================================================================
// 9. Usage & Help Text
// ============================================================================

static void print_help_all(void) {
    c_eprintf(
        "usage: imgtool <command> [options]\n\n"
        "where <command> is:\n"
        "  assemble         Assemble cropped EXR tile images into a single composite image.\n"
        "  average / avg    Average multiple images matching a prefix or explicit file list.\n"
        "  bloom            Apply Gaussian glare/bloom to pixels brighter than --level.\n"
        "  cat              Print pixel values to stdout (--csv, --list, --sort).\n"
        "  convert          Convert format & process (EXR/PNG/PFM/QOI/HDR, --aces-filmic,\n"
        "                   --bloomlevel, --bloomscale, --bloomwidth, --bw, --channels, --clamp,\n"
        "                   --colorspace, --crop, --despike, --flipy, --fp16, --gamma,\n"
        "                   --maxluminance, --preservecolors, --repeatpix, --scale, --tonemap).\n"
        "  acesfilmic       Alias for convert --aces-filmic.\n"
        "  diff             Compare image vs --reference (MAE, MSE, MRSE, RMSE, FLIP).\n"
        "  error            Compute mean error & variance over a set of images vs --reference.\n"
        "  falsecolor       Viridis/Inferno/Plasma/Magma heatmap (--colormap, --maxValue, --log, --plusminus, --ramp).\n"
        "  info             Print resolution, format, colorspace, channel stats, luminance & DR.\n"
        "  makeemitters     Emit pbrt bilinear area lights for image pixels.\n"
        "  makeequiarea     Convert lat-long environment map to equal-area parameterization.\n"
        "  makesky          Generate Hosek-Wilkie spectral sky environment map (ACES2065-1 EXR).\n"
        "  noisybit         Generate noisy pixel neighborhood CSVs (m.csv, b.csv).\n"
        "  pad              Pad image border or canvas (--pad, --left/right/top/bottom, --width/height/size, --value, --wrap, --center).\n"
        "  scalenormalmap   Scale x/y of a normal map (alias: scalen).\n"
        "  splitn           Create diagonal split-screen composite (and optional --crop sheet).\n"
        "  whitebalance     Bradford chromatic adaptation (--illuminant, --temperature, --primaries).\n"
        "  help             Show this help message (or help <command>).\n");
}

static int cmd_help(i32 argc, char **argv) {
    if (argc >= 1) {
        const char *c = argv[0];
        if (img_streq_ci(c, "info")) {
            c_eprintf("usage: imgtool info <image1> [image2 ...]\n");
            return 0;
        }
        if (img_streq_ci(c, "diff")) {
            c_eprintf("usage: imgtool diff --reference <ref> [--metric MAE|MSE|MRSE|RMSE|FLIP] [--outfile <out>] [--crop x0,x1,y0,y1] [--channels R,G,B] [--difftol <f>] [--print avg|max|diff|delta|%%|all] [--ppd <f>] <image>\n");
            return 0;
        }
        if (img_streq_ci(c, "convert") || img_streq_ci(c, "acesfilmic") || img_streq_ci(c, "aces-filmic")) {
            c_eprintf("usage: imgtool convert --outfile <out> [--aces-filmic] [--bloomlevel <f>] [--bloomscale <f>] [--bloomwidth <n>] [--bloomiterations <n>] [--bw] [--channels <csv>] [--clamp <f>] [--colorspace <cs>] [--crop x0,x1,y0,y1] [--despike <f>] [--flipy] [--fp16] [--gamma <f>] [--maxluminance <f>] [--preservecolors] [--repeatpix <n>] [--scale <f>] [--tonemap] <image>\n");
            return 0;
        }
        if (img_streq_ci(c, "makesky")) {
            c_eprintf("usage: imgtool makesky --outfile <out.exr> [--albedo <0..1>] [--elevation <0..90>] [--turbidity <1.7..10>] [--resolution <n>]\n");
            return 0;
        }
        if (img_streq_ci(c, "average") || img_streq_ci(c, "avg")) {
            c_eprintf("usage: imgtool average --outfile <out> <prefix | file1 file2 ...>\n");
            return 0;
        }
        if (img_streq_ci(c, "assemble")) {
            c_eprintf("usage: imgtool assemble --outfile <out.exr> <tile1.exr> [tile2.exr ...]\n");
            return 0;
        }
        if (img_streq_ci(c, "bloom")) {
            c_eprintf("usage: imgtool bloom --outfile <out> [--level <f>] [--scale <f>] [--width <odd>] [--iterations <n>] <image>\n");
            return 0;
        }
        if (img_streq_ci(c, "falsecolor")) {
            c_eprintf("usage: imgtool falsecolor --outfile <out> [--colormap viridis|inferno|plasma|magma] [--maxValue <f>] [--log] [--plusminus] [--ramp] [image]\n");
            return 0;
        }
        if (img_streq_ci(c, "whitebalance")) {
            c_eprintf("usage: imgtool whitebalance --outfile <out> (--temperature <K> | --illuminant <name> | --primaries x,y) <image>\n");
            return 0;
        }
        if (img_streq_ci(c, "pad")) {
            c_eprintf("usage: imgtool pad --outfile <out> [--pad <n>] [--left <n>] [--right <n>] [--top <n>] [--bottom <n>] [--width <w>] [--height <h>] [--size w,h] [--value <f>] [--wrap black|clamp|repeat] [--center] <image>\n");
            return 0;
        }
    }
    print_help_all();
    return 0;
}

// ============================================================================
// 10. Subcommand: info
// ============================================================================

static const char *fmt_to_str(CImgPixelFmt fmt) {
    switch (fmt) {
        case CIMG_FMT_U8:    return "U256";
        case CIMG_FMT_HALF:  return "Half";
        case CIMG_FMT_FLOAT: return "Float";
    }
    return "Float";
}

static void print_image_stats(const char *name, const ImgDoc *doc) {
    const CImage *img = &doc->img;
    const ImgMeta *m = &doc->meta;
    c_printf("%s:\n\tresolution (%d, %d)\n", name, img->width, img->height);
    c_printf("\tpixel format: %s\n", fmt_to_str(img->fmt));

    c_printf("\tcolor space : ");
    if (m->has_colorspace) {
        if (!m->custom_colorspace) {
            c_printf("%s\n", img_cs_get(m->cs_id)->name);
        } else {
            c_printf(" r: %f %f g: %f %f b: %f %f w: %f %f\n",
                     (f64)m->chroma[0], (f64)m->chroma[1],
                     (f64)m->chroma[2], (f64)m->chroma[3],
                     (f64)m->chroma[4], (f64)m->chroma[5],
                     (f64)m->chroma[6], (f64)m->chroma[7]);
        }
    } else {
        c_printf(" (unspecified)\n");
    }

    if (m->has_full_res)
        c_printf("\tfull resolution (%d, %d)\n", m->full_w, m->full_h);
    if (m->has_pixel_bounds)
        c_printf("\tpixel bounds (%d, %d) - (%d, %d)\n", m->pb_x0, m->pb_y0, m->pb_x1, m->pb_y1);
    if (m->has_render_time) {
        f32 s = m->render_time_sec;
        if (c_isfinitef(s) && s >= 0.0f && s < 2.14e9f) {
            i32 hr = (i32)s / 3600;
            s -= (f32)(hr * 3600);
            i32 mn = (i32)s / 60;
            s -= (f32)(mn * 60);
            c_printf("\trender time: %dh %dm %.02fs (total %.02fs)\n", hr, mn, (f64)s, (f64)m->render_time_sec);
        } else {
            c_printf("\trender time: %.02fs\n", (f64)s);
        }
    }
    if (m->has_cam_from_world) {
        c_printf("\tcamera from world: [ ");
        for (i32 r = 0; r < 4; ++r)
            c_printf("[ %g, %g, %g, %g ]%s", (f64)m->cam_from_world[r * 4 + 0], (f64)m->cam_from_world[r * 4 + 1],
                     (f64)m->cam_from_world[r * 4 + 2], (f64)m->cam_from_world[r * 4 + 3], r < 3 ? " " : " ]\n");
    }
    if (m->has_ndc_from_world) {
        c_printf("\tNDC from world: [ ");
        for (i32 r = 0; r < 4; ++r)
            c_printf("[ %g, %g, %g, %g ]%s", (f64)m->ndc_from_world[r * 4 + 0], (f64)m->ndc_from_world[r * 4 + 1],
                     (f64)m->ndc_from_world[r * 4 + 2], (f64)m->ndc_from_world[r * 4 + 3], r < 3 ? " " : " ]\n");
    }
    if (m->has_spp)
        c_printf("\tsamples per pixel: %d\n", m->spp);
    if (m->has_mse)
        c_printf("\tMSE vs. reference image: %g\n", (f64)m->mse);
    for (i32 i = 0; i < m->n_strings; ++i)
        c_printf("\t\"%s\": \"%s\"\n", m->strings[i].key, m->strings[i].val);
    for (i32 i = 0; i < m->n_strvecs; ++i) {
        c_printf("\t\"%s\": [ ", m->strvecs[i].key);
        for (i32 j = 0; j < m->strvecs[i].count; ++j)
            c_printf("\"%s\" ", m->strvecs[i].vals[j]);
        c_printf("]\n");
    }

    c_printf("\tChannels:\n");
    usize npix = (usize)img->width * (usize)img->height;
    i32 nc = img->n_channels;
    i64 total_neg = 0;
    for (i32 c = 0; c < nc; ++c) {
        f32 vmin = PBRT_INF, vmax = -PBRT_INF;
        f64 sum = 0.0;
        i64 n_nan = 0, n_inf = 0, n_valid = 0, n_neg = 0;
        for (usize i = 0; i < npix; ++i) {
            f32 v = img->pixels_f32[i * (usize)nc + (usize)c];
            if (c_isnanf(v)) {
                ++n_nan;
            } else if (c_isinff(v)) {
                ++n_inf;
            } else {
                if (v < vmin) vmin = v;
                if (v > vmax) vmax = v;
                if (v < 0.0f) ++n_neg;
                sum += (f64)v;
                ++n_valid;
            }
        }
        total_neg += n_neg;
        f64 avg = n_valid > 0 ? (sum / (f64)n_valid) : 0.0;
        c_printf("\t    %20s: min %12g max %12g avg %12g (%lld infinite, %lld not-a-number)\n",
                 m->ch_names[c], (f64)vmin, (f64)vmax, avg, (long long)n_inf, (long long)n_nan);
    }

    // Luminance, dynamic range & negative summary
    RGBColorSpace cs;
    imgmeta_resolve_cs(m, &cs);
    i32 rgb_idx[3];
    bool has_rgb = imgdoc_find_rgb(doc, rgb_idx);
    f32 lum_min = PBRT_INF, lum_max = -PBRT_INF, lum_min_pos = PBRT_INF;
    f64 lum_sum = 0.0;
    i64 lum_valid = 0;
    for (usize i = 0; i < npix; ++i) {
        const f32 *p = img->pixels_f32 + i * (usize)nc;
        f32 Y;
        if (has_rgb) {
            Y = cs.xyz_from_rgb.m[1][0] * p[rgb_idx[0]] +
                cs.xyz_from_rgb.m[1][1] * p[rgb_idx[1]] +
                cs.xyz_from_rgb.m[1][2] * p[rgb_idx[2]];
        } else {
            Y = p[0];
        }
        if (!c_isfinitef(Y)) continue;
        if (Y < lum_min) lum_min = Y;
        if (Y > lum_max) lum_max = Y;
        if (Y > 0.0f && Y < lum_min_pos) lum_min_pos = Y;
        lum_sum += (f64)Y;
        ++lum_valid;
    }
    f64 lum_avg = lum_valid > 0 ? (lum_sum / (f64)lum_valid) : 0.0;
    f64 dr_stops = (lum_max > 0.0f && lum_min_pos < PBRT_INF && lum_max >= lum_min_pos)
                       ? c_log2((f64)lum_max / (f64)lum_min_pos)
                       : 0.0;
    c_printf("\tchannel count: %d, negative values: %lld\n", nc, (long long)total_neg);
    c_printf("\tluminance: min %g max %g avg %g, dynamic range: %.2f stops\n",
             (f64)lum_min, (f64)lum_max, lum_avg, dr_stops);
}

static int cmd_info(i32 argc, char **argv) {
    if (argc < 1) {
        c_eprintf("imgtool info: missing image filename(s).\n");
        return 1;
    }
    int err = 0;
    for (i32 i = 0; i < argc; ++i) {
        ImgDoc doc;
        if (!imgdoc_read(argv[i], &doc)) {
            c_eprintf("imgtool info: failed to read \"%s\".\n", argv[i]);
            err = 1;
            continue;
        }
        print_image_stats(argv[i], &doc);
        imgdoc_free(&doc);
    }
    return err;
}

// ============================================================================
// 11. Subcommand: diff (MAE, MSE, MRSE, RMSE, FLIP)
// ============================================================================

static bool check_image_compat(const char *fn1, const ImgDoc *d1, const char *fn2, const ImgDoc *d2) {
    if (d1->img.width != d2->img.width || d1->img.height != d2->img.height) {
        c_eprintf("imgtool: %s (%d,%d) and %s (%d,%d) have different resolutions.\n",
                  fn1, d1->img.width, d1->img.height, fn2, d2->img.width, d2->img.height);
        return false;
    }
    if (d1->img.n_channels != d2->img.n_channels) {
        c_eprintf("imgtool: %s (%d ch) and %s (%d ch) have different channel counts.\n",
                  fn1, d1->img.n_channels, fn2, d2->img.n_channels);
        return false;
    }
    if (d1->meta.n_ch_names == d1->img.n_channels && d2->meta.n_ch_names == d2->img.n_channels) {
        for (i32 c = 0; c < d1->img.n_channels; ++c) {
            if (!c_streq(d1->meta.ch_names[c], d2->meta.ch_names[c])) {
                c_eprintf("imgtool: %s and %s have different channel names (\"%s\" vs \"%s\").\n",
                          fn1, fn2, d1->meta.ch_names[c], d2->meta.ch_names[c]);
                return false;
            }
        }
    }
    RGBColorSpace cs1, cs2;
    imgmeta_resolve_cs(&d1->meta, &cs1);
    imgmeta_resolve_cs(&d2->meta, &cs2);
    f32 c1[8], c2[8];
    img_cs_to_chroma8(&cs1, c1);
    img_cs_to_chroma8(&cs2, c2);
    if (!img_chroma8_match(c1, c2)) {
        c_eprintf("imgtool: %s and %s have different color spaces (%s vs %s).\n",
                  fn1, fn2, cs1.name, cs2.name);
        return false;
    }
    return true;
}

static f64 img_compute_pixel_metric(const CImage *img, const CImage *ref, i32 metric_id,
                                    CImage *err_img, f64 *out_max_err) {
    // metric_id: 0=MAE, 1=MSE, 2=MRSE, 3=RMSE
    i32 w = img->width, h = img->height, nc = img->n_channels;
    usize npix = (usize)w * (usize)h;
    if (err_img) {
        (void)img_alloc_f32(err_img, w, h, nc, CIMG_FMT_FLOAT);
    }
    f64 sum_ch[IMG_MAX_CH] = {};
    f64 max_e = 0.0;
    for (usize i = 0; i < npix; ++i) {
        const f32 *vp = img->pixels_f32 + i * (usize)nc;
        const f32 *rp = ref->pixels_f32 + i * (usize)nc;
        f32 *ep = err_img && err_img->pixels_f32 ? (err_img->pixels_f32 + i * (usize)nc) : nullptr;
        for (i32 c = 0; c < nc; ++c) {
            f64 d = (f64)vp[c] - (f64)rp[c];
            f64 e;
            if (metric_id == 0) {
                e = c_fabs(d);
            } else if (metric_id == 2) {
                f64 denom = (f64)rp[c] + 0.01;
                e = (d * d) / (denom * denom);
            } else {
                e = d * d;
            }
            if (c_isinf(e)) continue;
            sum_ch[c] += e;
            if (e > max_e) max_e = e;
            if (ep) ep[c] = (f32)e;
        }
    }
    f64 avg = 0.0;
    for (i32 c = 0; c < nc; ++c)
        avg += (npix > 0) ? (sum_ch[c] / (f64)npix) : 0.0;
    avg /= (f64)nc;
    if (metric_id == 3) {
        avg = c_safe_sqrt(avg);
        max_e = c_safe_sqrt(max_e);
    }
    if (out_max_err) *out_max_err = max_e;
    return avg;
}

static f64 img_mean_all_channels(const CImage *img) {
    usize npix = (usize)img->width * (usize)img->height;
    i32 nc = img->n_channels;
    if (npix == 0 || nc == 0) return 0.0;
    f64 sum = 0.0;
    usize tot = npix * (usize)nc;
    for (usize i = 0; i < tot; ++i)
        sum += (f64)img->pixels_f32[i];
    return sum / (f64)tot;
}

static int cmd_diff(i32 argc, char **argv) {
    const char *out_file = nullptr, *img_file = nullptr, *ref_file = nullptr;
    const char *metric = "MSE";
    const char *channels = nullptr;
    const char *crop_str = nullptr;
    const char *print_mode = nullptr;
    f32 difftol = 0.0f;
    FlipOptions fopt = flip_default_options();
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &out_file, &err) ||
            parse_str_flag(&i, argc, argv, "reference", &ref_file, &err) ||
            parse_str_flag(&i, argc, argv, "metric", &metric, &err) ||
            parse_str_flag(&i, argc, argv, "channels", &channels, &err) ||
            parse_str_flag(&i, argc, argv, "crop", &crop_str, &err) ||
            parse_str_flag(&i, argc, argv, "print", &print_mode, &err) ||
            parse_f32_flag(&i, argc, argv, "difftol", &difftol, &err) ||
            parse_f32_flag(&i, argc, argv, "ppd", &fopt.ppd, &err) ||
            parse_f32_flag(&i, argc, argv, "monitor-distance", &fopt.monitor_distance, &err) ||
            parse_f32_flag(&i, argc, argv, "monitor-width", &fopt.monitor_width, &err) ||
            parse_f32_flag(&i, argc, argv, "monitor-resolution-x", &fopt.monitor_res_x, &err)) {
            if (err) return 1;
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool diff: unknown flag \"%s\"\n", argv[i]);
            return 1;
        } else if (!img_file) {
            img_file = argv[i];
        } else if (!ref_file) {
            ref_file = argv[i];
        } else {
            c_eprintf("imgtool diff: excess argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!img_file) { c_eprintf("imgtool diff: must specify image filename.\n"); return 1; }
    if (!ref_file) { c_eprintf("imgtool diff: must specify --reference image.\n"); return 1; }

    i32 metric_id = -1;
    const char *metric_canon = metric;
    if (img_streq_ci(metric, "MAE"))       { metric_id = 0; metric_canon = "MAE";  }
    else if (img_streq_ci(metric, "MSE"))  { metric_id = 1; metric_canon = "MSE";  }
    else if (img_streq_ci(metric, "MRSE")) { metric_id = 2; metric_canon = "MRSE"; }
    else if (img_streq_ci(metric, "RMSE")) { metric_id = 3; metric_canon = "RMSE"; }
    else if (img_streq_ci(metric, "FLIP")) { metric_id = 4; metric_canon = "FLIP"; }
    else {
        c_eprintf("imgtool diff: --metric \"%s\" must be MAE, MSE, MRSE, RMSE, or FLIP.\n", metric);
        return 1;
    }

    i32 cw[4] = { -1, 0, -1, 0 };
    if (crop_str) {
        if (!img_parse_csv_i32(crop_str, cw, 4)) {
            c_eprintf("imgtool diff: invalid --crop \"%s\" (expected x0,x1,y0,y1).\n", crop_str);
            return 1;
        }
        if (cw[1] < 0) cw[1] = cw[0] - cw[1];
        if (cw[3] < 0) cw[3] = cw[2] - cw[3];
    }

    ImgDoc ref_doc, img_doc;
    if (!imgdoc_read(ref_file, &ref_doc)) {
        c_eprintf("imgtool diff: failed to read \"%s\".\n", ref_file);
        return 1;
    }
    if (!imgdoc_read(img_file, &img_doc)) {
        c_eprintf("imgtool diff: failed to read \"%s\".\n", img_file);
        imgdoc_free(&ref_doc);
        return 1;
    }

    // Channel selection: explicit --channels, or default R,G,B if available
    const char *sel_ch = channels;
    if (!sel_ch) {
        i32 dummy[3];
        if (imgdoc_find_rgb(&ref_doc, dummy) && imgdoc_find_rgb(&img_doc, dummy))
            sel_ch = "R,G,B";
    }
    if (sel_ch) {
        if (!imgdoc_select_channels_csv(&ref_doc, sel_ch)) {
            c_eprintf("imgtool diff: %s does not have \"%s\" channels.\n", ref_file, sel_ch);
            imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
            return 1;
        }
        if (!imgdoc_select_channels_csv(&img_doc, sel_ch)) {
            c_eprintf("imgtool diff: %s does not have \"%s\" channels.\n", img_file, sel_ch);
            imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
            return 1;
        }
    }

    if (cw[0] >= 0 && cw[2] >= 0) {
        if (!img_crop_inplace(&ref_doc.img, cw[0], cw[2], cw[1], cw[3]) ||
            !img_crop_inplace(&img_doc.img, cw[0], cw[2], cw[1], cw[3])) {
            c_eprintf("imgtool diff: crop window (%d,%d)-(%d,%d) out of bounds.\n", cw[0], cw[2], cw[1], cw[3]);
            imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
            return 1;
        }
    }

    if (!check_image_compat(img_file, &img_doc, ref_file, &ref_doc)) {
        imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
        return 1;
    }

    // Clamp Infs to 0 (matching v4)
    usize tot = (usize)img_doc.img.width * (usize)img_doc.img.height * (usize)img_doc.img.n_channels;
    i32 n_clamped = 0, n_ref_clamped = 0;
    for (usize i = 0; i < tot; ++i) {
        if (c_isinff(img_doc.img.pixels_f32[i])) { img_doc.img.pixels_f32[i] = 0.0f; ++n_clamped; }
        if (c_isinff(ref_doc.img.pixels_f32[i])) { ref_doc.img.pixels_f32[i] = 0.0f; ++n_ref_clamped; }
    }
    if (n_clamped > 0) c_eprintf("Warning: %s: clamped %d infinite pixel values.\n", img_file, n_clamped);
    if (n_ref_clamped > 0) c_eprintf("Warning: %s: clamped %d infinite pixel values.\n", ref_file, n_ref_clamped);

    f64 ref_avg = img_mean_all_channels(&ref_doc.img);
    f64 img_avg = img_mean_all_channels(&img_doc.img);

    ImgDoc err_doc;
    memset(&err_doc, 0, sizeof(err_doc));
    err_doc.meta = img_doc.meta;
    f64 err_val = 0.0;
    f64 max_err = 0.0;

    if (metric_id == 4) {
        if (ref_doc.img.n_channels != 3) {
            c_eprintf("imgtool diff: FLIP requires 3-channel RGB images.\n");
            imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
            return 1;
        }
        // Clamp to [0, 1] before ComputeFLIPError (exact v4 behavior)
        for (usize i = 0; i < tot; ++i) {
            img_doc.img.pixels_f32[i] = f32_clamp(img_doc.img.pixels_f32[i], 0.0f, 1.0f);
            ref_doc.img.pixels_f32[i] = f32_clamp(ref_doc.img.pixels_f32[i], 0.0f, 1.0f);
        }
        if (!img_alloc_f32(&err_doc.img, img_doc.img.width, img_doc.img.height, 1, CIMG_FMT_FLOAT)) {
            imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
            return 1;
        }
        c_snprintf(err_doc.meta.ch_names[0], 64, "Error");
        err_doc.meta.n_ch_names = 1;
        if (!img_compute_flip(img_doc.img.pixels_f32, ref_doc.img.pixels_f32,
                              err_doc.img.pixels_f32, img_doc.img.width, img_doc.img.height, fopt)) {
            imgdoc_free(&err_doc); imgdoc_free(&ref_doc); imgdoc_free(&img_doc);
            return 1;
        }
        usize npix = (usize)img_doc.img.width * (usize)img_doc.img.height;
        f64 sum = 0.0;
        for (usize i = 0; i < npix; ++i) {
            f64 v = (f64)err_doc.img.pixels_f32[i];
            sum += v;
            if (v > max_err) max_err = v;
        }
        err_val = npix > 0 ? (sum / (f64)npix) : 0.0;
    } else {
        err_val = img_compute_pixel_metric(&img_doc.img, &ref_doc.img, metric_id,
                                           out_file ? &err_doc.img : nullptr, &max_err);
    }

    f64 delta = (ref_avg != 0.0) ? (100.0 * (img_avg - ref_avg) / ref_avg) : 0.0;
    bool same = (err_val <= (f64)difftol && !c_isnan(err_val) && !c_isnan(max_err));

    if (print_mode) {
        if (img_streq_ci(print_mode, "avg")) {
            c_printf("%.8g / %.8g\n", img_avg, ref_avg);
        } else if (img_streq_ci(print_mode, "max")) {
            c_printf("%.8g\n", max_err);
        } else if (img_streq_ci(print_mode, "diff")) {
            c_printf("%.8g\n", err_val);
        } else if (img_streq_ci(print_mode, "%") || img_streq_ci(print_mode, "delta")) {
            c_printf("%.8g%%\n", delta);
        } else {
            c_printf("avg = %.8g / %.8g (%.8g%% delta), %s = %.8g, max = %.8g\n",
                     img_avg, ref_avg, delta, metric_canon, err_val, max_err);
        }
    } else if (!same) {
        c_printf("Images differ:\n\t%s %s\n\tavg = %.8g / %.8g (%.8g%% delta), %s = %.8g\n",
                 img_file, ref_file, img_avg, ref_avg, delta, metric_canon, err_val);
    }

    int rc = same ? 0 : 1;
    if (out_file && (!same || print_mode)) {
        if (!imgdoc_write(out_file, &err_doc, false))
            rc = 1;
    }

    imgdoc_free(&err_doc);
    imgdoc_free(&ref_doc);
    imgdoc_free(&img_doc);
    return rc;
}

// ============================================================================
// 12. Subcommand: convert (and acesfilmic / aces-filmic alias)
// ============================================================================

PBRT_INLINE f32 aces_filmic_curve(f32 x) {
    if (!(x > 0.0f)) return 0.0f;
    if (!c_isfinitef(x) || x >= 1e9f) return 1.0f;
    f32 num = x * (2.51f * x + 0.03f);
    f32 den = x * (2.43f * x + 0.59f) + 0.14f;
    return f32_clamp(num / den, 0.0f, 1.0f);
}

static int cmd_convert(i32 argc, char **argv, bool force_aces) {
    bool aces_filmic = force_aces;
    f32 scale = 1.0f, gamma = 1.0f;
    i32 repeat = 1;
    bool flipy = false, tonemap = false, preserve_colors = false, bw = false, fp16 = false;
    f32 max_y = 1.0f;
    f32 despike_limit = PBRT_INF;
    f32 clamp_val = PBRT_INF;
    f32 bloom_level = PBRT_INF, bloom_scale = 0.3f;
    i32 bloom_width = 15, bloom_iters = 5;
    const char *in_file = nullptr, *out_file = nullptr;
    const char *cs_name = nullptr, *ch_names = nullptr, *crop_str = nullptr;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_bool_flag(&i, argc, argv, "acesfilmic", &aces_filmic, &err) ||
            parse_bool_flag(&i, argc, argv, "aces-filmic", &aces_filmic, &err) ||
            parse_f32_flag(&i, argc, argv, "bloomlevel", &bloom_level, &err) ||
            parse_f32_flag(&i, argc, argv, "bloomscale", &bloom_scale, &err) ||
            parse_i32_flag(&i, argc, argv, "bloomwidth", &bloom_width, &err) ||
            parse_i32_flag(&i, argc, argv, "bloomiterations", &bloom_iters, &err) ||
            parse_bool_flag(&i, argc, argv, "bw", &bw, &err) ||
            parse_str_flag(&i, argc, argv, "channels", &ch_names, &err) ||
            parse_f32_flag(&i, argc, argv, "clamp", &clamp_val, &err) ||
            parse_str_flag(&i, argc, argv, "colorspace", &cs_name, &err) ||
            parse_str_flag(&i, argc, argv, "crop", &crop_str, &err) ||
            parse_f32_flag(&i, argc, argv, "despike", &despike_limit, &err) ||
            parse_bool_flag(&i, argc, argv, "fp16", &fp16, &err) ||
            parse_bool_flag(&i, argc, argv, "flipy", &flipy, &err) ||
            parse_f32_flag(&i, argc, argv, "gamma", &gamma, &err) ||
            parse_f32_flag(&i, argc, argv, "maxluminance", &max_y, &err) ||
            parse_str_flag(&i, argc, argv, "outfile", &out_file, &err) ||
            parse_bool_flag(&i, argc, argv, "preservecolors", &preserve_colors, &err) ||
            parse_i32_flag(&i, argc, argv, "repeatpix", &repeat, &err) ||
            parse_f32_flag(&i, argc, argv, "scale", &scale, &err) ||
            parse_bool_flag(&i, argc, argv, "tonemap", &tonemap, &err)) {
            if (err) return 1;
        } else if (argv[i][0] != '-' && !in_file) {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool convert: unknown argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (max_y <= 0.0f) { c_eprintf("imgtool convert: --maxluminance must be > 0\n"); return 1; }
    if (repeat <= 0)   { c_eprintf("imgtool convert: --repeatpix must be > 0\n"); return 1; }
    if (scale == 0.0f) { c_eprintf("imgtool convert: --scale must be non-zero\n"); return 1; }
    if (!out_file)     { c_eprintf("imgtool convert: --outfile must be specified\n"); return 1; }
    if (!in_file)      { c_eprintf("imgtool convert: input filename not specified\n"); return 1; }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool convert: failed to read \"%s\".\n", in_file);
        return 1;
    }

    // Drop AOV channels automatically when converting to non-EXR format (matches v4)
    if (!ch_names && !img_ends_with_ci(out_file, ".exr")) {
        bool has_aovs = false;
        for (i32 c = 0; c < doc.meta.n_ch_names; ++c) {
            const char *cn = doc.meta.ch_names[c];
            if (!c_streq(cn, "R") && !c_streq(cn, "G") && !c_streq(cn, "B") && !c_streq(cn, "A") && !c_streq(cn, "Y")) {
                has_aovs = true;
                break;
            }
        }
        if (has_aovs) {
            c_eprintf("Warning: %s has non-RGBA channels; converting RGB only.\n", in_file);
            ch_names = "R,G,B";
        }
    }
    if (ch_names) {
        if (!imgdoc_select_channels_csv(&doc, ch_names)) {
            c_eprintf("imgtool convert: %s doesn't have channels \"%s\".\n", in_file, ch_names);
            imgdoc_free(&doc);
            return 1;
        }
    }

    // Crop
    if (crop_str) {
        i32 cw[4];
        if (!img_parse_csv_i32(crop_str, cw, 4)) {
            c_eprintf("imgtool convert: invalid --crop \"%s\".\n", crop_str);
            imgdoc_free(&doc);
            return 1;
        }
        if (cw[1] < 0) cw[1] = cw[0] - cw[1];
        if (cw[3] < 0) cw[3] = cw[2] - cw[3];
        if (cw[0] >= 0 && cw[2] >= 0) {
            i32 fw = doc.meta.has_full_res ? doc.meta.full_w : doc.img.width;
            i32 fh = doc.meta.has_full_res ? doc.meta.full_h : doc.img.height;
            i32 ox = doc.meta.has_pixel_bounds ? doc.meta.pb_x0 : 0;
            i32 oy = doc.meta.has_pixel_bounds ? doc.meta.pb_y0 : 0;
            if (!img_crop_inplace(&doc.img, cw[0] - ox, cw[2] - oy, cw[1] - ox, cw[3] - oy)) {
                c_eprintf("imgtool convert: crop bounds (%d,%d)-(%d,%d) out of range.\n",
                          cw[0], cw[2], cw[1], cw[3]);
                imgdoc_free(&doc);
                return 1;
            }
            doc.meta.has_full_res = true;
            doc.meta.full_w = fw; doc.meta.full_h = fh;
            doc.meta.has_pixel_bounds = true;
            doc.meta.pb_x0 = cw[0]; doc.meta.pb_y0 = cw[2];
            doc.meta.pb_x1 = cw[1]; doc.meta.pb_y1 = cw[3];
        }
    }

    i32 n_mod = (cs_name != nullptr) + (scale != 1.0f) + (gamma != 1.0f) +
                (i32)tonemap + (i32)preserve_colors + (i32)aces_filmic + (bloom_level < PBRT_INF);
    if (n_mod > 1 && doc.img.fmt != CIMG_FMT_FLOAT)
        doc.img.fmt = CIMG_FMT_FLOAT;

    i32 w = doc.img.width, h = doc.img.height, nc = doc.img.n_channels;
    usize npix = (usize)w * (usize)h;

    if (clamp_val < PBRT_INF) {
        for (usize i = 0; i < npix; ++i) {
            f32 *p = doc.img.pixels_f32 + i * (usize)nc;
            f32 mx = 0.0f;
            for (i32 c = 0; c < nc; ++c)
                if (c_isfinitef(p[c]) && p[c] > mx) mx = p[c];
            if (mx > clamp_val) {
                f32 s = clamp_val / mx;
                for (i32 c = 0; c < nc; ++c) p[c] *= s;
            }
        }
    }

    if (cs_name) {
        CImgColorSpace dst_id = CIMG_CS_SRGB;
        const RGBColorSpace *dst_cs = img_cs_find_strict(cs_name, &dst_id);
        if (!dst_cs) {
            c_eprintf("imgtool convert: unknown color space \"%s\".\n", cs_name);
            imgdoc_free(&doc);
            return 1;
        }
        i32 rgb_idx[3];
        if (!imgdoc_find_rgb(&doc, rgb_idx)) {
            c_eprintf("imgtool convert: %s doesn't have R, G, B channels.\n", in_file);
            imgdoc_free(&doc);
            return 1;
        }
        RGBColorSpace src_cs;
        imgmeta_resolve_cs(&doc.meta, &src_cs);
        Mat3 m = img_convert_cs_mat(&src_cs, dst_cs);
        for (usize i = 0; i < npix; ++i) {
            f32 *p = doc.img.pixels_f32 + i * (usize)nc;
            Vec3f rgb = mat3_mul_vec(m, vec3(p[rgb_idx[0]], p[rgb_idx[1]], p[rgb_idx[2]]));
            p[rgb_idx[0]] = rgb.x; p[rgb_idx[1]] = rgb.y; p[rgb_idx[2]] = rgb.z;
        }
        imgmeta_set_std_cs(&doc.meta, dst_id);
        doc.img.colorspace = dst_id;
    }

    if (bw) {
        for (usize i = 0; i < npix; ++i) {
            f32 *p = doc.img.pixels_f32 + i * (usize)nc;
            f32 sum = 0.0f;
            for (i32 c = 0; c < nc; ++c) sum += p[c];
            sum /= (f32)nc;
            for (i32 c = 0; c < nc; ++c) p[c] = sum;
        }
    }

    if (despike_limit < PBRT_INF) {
        CImage filtered;
        if (!img_clone(&doc.img, &filtered)) { imgdoc_free(&doc); return 1; }
        i32 despiked = 0;
        f32 nb_vals[9][IMG_MAX_CH];
        f32 nb_avg[9];
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                const f32 *cp = doc.img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                f32 avg = 0.0f;
                for (i32 c = 0; c < nc; ++c) avg += cp[c];
                avg /= (f32)nc;
                if (avg < despike_limit) continue;

                ++despiked;
                i32 nv = 0;
                for (i32 dy = -1; dy <= 1; ++dy) {
                    if (y + dy < 0 || y + dy >= h) continue;
                    for (i32 dx = -1; dx <= 1; ++dx) {
                        if (x + dx < 0 || x + dx >= w) continue;
                        const f32 *np = doc.img.pixels_f32 + ((usize)(y + dy) * (usize)w + (usize)(x + dx)) * (usize)nc;
                        f32 s = 0.0f;
                        for (i32 c = 0; c < nc; ++c) {
                            nb_vals[nv][c] = np[c];
                            s += np[c];
                        }
                        nb_avg[nv] = s / (f32)nc;
                        ++nv;
                    }
                }
                // Insertion sort by average value to find exact median
                i32 ord[9];
                for (i32 k = 0; k < nv; ++k) ord[k] = k;
                for (i32 a = 1; a < nv; ++a) {
                    i32 key = ord[a], b = a - 1;
                    while (b >= 0 && nb_avg[ord[b]] > nb_avg[key]) { ord[b + 1] = ord[b]; --b; }
                    ord[b + 1] = key;
                }
                i32 mid = ord[nv / 2];
                f32 *dp = filtered.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                for (i32 c = 0; c < nc; ++c) dp[c] = nb_vals[mid][c];
            }
        }
        c_image_free(&doc.img);
        doc.img = filtered;
        c_eprintf("%s: despiked %d pixels\n", in_file, despiked);
    }

    if (bloom_level < PBRT_INF) {
        i32 surv = 0;
        if (!img_apply_bloom(&doc.img, bloom_level, bloom_scale, bloom_width, bloom_iters, &surv)) {
            if (surv == 0)
                c_eprintf("Warning: No pixels were above bloom threshold %f\n", (f64)bloom_level);
        }
    }

    if (scale != 1.0f) {
        usize tot = npix * (usize)nc;
        for (usize i = 0; i < tot; ++i) doc.img.pixels_f32[i] *= scale;
    }

    if (gamma != 1.0f) {
        usize tot = npix * (usize)nc;
        for (usize i = 0; i < tot; ++i)
            doc.img.pixels_f32[i] = c_powf(f32_max(0.0f, doc.img.pixels_f32[i]), gamma);
    }

    if (tonemap) {
        f32 inv_my2 = 1.0f / (max_y * max_y);
        for (usize i = 0; i < npix; ++i) {
            f32 *p = doc.img.pixels_f32 + i * (usize)nc;
            f32 lum = 0.0f;
            for (i32 c = 0; c < nc; ++c) lum += p[c];
            lum /= (f32)nc;
            f32 s = (1.0f + lum * inv_my2) / (1.0f + lum);
            for (i32 c = 0; c < nc; ++c) p[c] *= s;
        }
    }

    if (preserve_colors) {
        for (usize i = 0; i < npix; ++i) {
            f32 *p = doc.img.pixels_f32 + i * (usize)nc;
            f32 mx = 0.0f;
            for (i32 c = 0; c < nc; ++c)
                if (c_isfinitef(p[c]) && p[c] > mx) mx = p[c];
            if (mx > 1.0f) {
                f32 inv = 1.0f / mx;
                for (i32 c = 0; c < nc; ++c) p[c] *= inv;
            }
        }
    }

    if (aces_filmic) {
        usize tot = npix * (usize)nc;
        for (usize i = 0; i < tot; ++i)
            doc.img.pixels_f32[i] = aces_filmic_curve(doc.img.pixels_f32[i]);
    }

    if (repeat > 1) {
        i64 nw64 = (i64)w * (i64)repeat, nh64 = (i64)h * (i64)repeat;
        if (nw64 > INT32_MAX || nh64 > INT32_MAX) {
            c_eprintf("imgtool convert: --repeatpix %d overflows image dimensions.\n", repeat);
            imgdoc_free(&doc);
            return 1;
        }
        i32 nw = (i32)nw64, nh = (i32)nh64;
        CImage scaled;
        if (!img_alloc_f32(&scaled, nw, nh, nc, doc.img.fmt)) { imgdoc_free(&doc); return 1; }
        scaled.colorspace = doc.img.colorspace;
        for (i32 y = 0; y < nh; ++y) {
            i32 yy = y / repeat;
            for (i32 x = 0; x < nw; ++x) {
                i32 xx = x / repeat;
                const f32 *sp = doc.img.pixels_f32 + ((usize)yy * (usize)w + (usize)xx) * (usize)nc;
                f32 *dp = scaled.pixels_f32 + ((usize)y * (usize)nw + (usize)x) * (usize)nc;
                memcpy(dp, sp, (usize)nc * sizeof(f32));
            }
        }
        c_image_free(&doc.img);
        doc.img = scaled;
        if (doc.meta.has_full_res) {
            i64 fw64 = (i64)doc.meta.full_w * (i64)repeat, fh64 = (i64)doc.meta.full_h * (i64)repeat;
            if (fw64 <= INT32_MAX && fh64 <= INT32_MAX) { doc.meta.full_w = (i32)fw64; doc.meta.full_h = (i32)fh64; }
            else doc.meta.has_full_res = false;
        }
        if (doc.meta.has_pixel_bounds) {
            i64 bx0 = (i64)doc.meta.pb_x0 * (i64)repeat, by0 = (i64)doc.meta.pb_y0 * (i64)repeat;
            i64 bx1 = (i64)doc.meta.pb_x1 * (i64)repeat, by1 = (i64)doc.meta.pb_y1 * (i64)repeat;
            if (bx0 >= INT32_MIN && bx1 <= INT32_MAX && by0 >= INT32_MIN && by1 <= INT32_MAX) {
                doc.meta.pb_x0 = (i32)bx0; doc.meta.pb_y0 = (i32)by0;
                doc.meta.pb_x1 = (i32)bx1; doc.meta.pb_y1 = (i32)by1;
            } else doc.meta.has_pixel_bounds = false;
        }
    }

    if (flipy) {
        img_flipy_inplace(&doc.img);
        if (doc.meta.has_pixel_bounds && doc.meta.has_full_res) {
            i32 by0 = doc.meta.full_h - doc.meta.pb_y1;
            i32 by1 = doc.meta.full_h - doc.meta.pb_y0;
            doc.meta.pb_y0 = by0;
            doc.meta.pb_y1 = by1;
        }
    }

    if (fp16) doc.img.fmt = CIMG_FMT_HALF;

    // Strip renderTime / spp / MSE metadata on convert (matching v4 outMetadata)
    doc.meta.has_render_time = false;
    doc.meta.has_spp = false;
    doc.meta.has_mse = false;

    bool ok = imgdoc_write(out_file, &doc, fp16);
    imgdoc_free(&doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 13. Subcommand: makesky (Hosek-Wilkie Spectral Sky -> Equal-Area ACES EXR)
// ============================================================================

typedef struct {
    const HosekSkyState *state;
    const RGBColorSpace *cs;
    Vec3f                sun_dir;
    i32                  res;
    f32                  lambda[13];
    f32                 *pixels;
} MakeSkyCtx;

static void makesky_rows(i64 y0, i64 y1, i32 tid, void *vctx) {
    (void)tid;
    const MakeSkyCtx *ctx = (const MakeSkyCtx *)vctx;
    i32 res = ctx->res;
    f32 inv_res = 1.0f / (f32)res;
    f32 skyv[13];

    for (i64 iy = y0; iy < y1; ++iy) {
        f32 y = ((f32)iy + 0.5f) * inv_res;
        f32 *row = ctx->pixels + (usize)iy * (usize)res * 3;
        for (i32 ix = 0; ix < res; ++ix) {
            f32 x = ((f32)ix + 0.5f) * inv_res;
            Vec3f v = pbrt_equal_area_square_to_sphere(vec2(x, y));
            if (v.z <= PBRT_F(0.0)) continue;

            Float theta = pbrt_spherical_theta(v);
            Float gamma = cf_safe_acos(v3_dot(v, ctx->sun_dir));
            for (i32 k = 0; k < 13; ++k)
                skyv[k] = (f32)hosek_solar_radiance(ctx->state, (f64)theta, (f64)gamma, (f64)ctx->lambda[k]);

            Vec3f xyz = img_pwl_to_xyz_zero_outside(ctx->lambda, skyv, 13);
            Vec3f rgb = mat3_mul_vec(ctx->cs->rgb_from_xyz, xyz);
            row[ix * 3 + 0] = rgb.x;
            row[ix * 3 + 1] = rgb.y;
            row[ix * 3 + 2] = rgb.z;
        }
    }
}

static int cmd_makesky(i32 argc, char **argv) {
    const char *outfile = nullptr;
    f32 albedo = 0.5f, turbidity = 3.0f, elevation_deg = 10.0f;
    i32 resolution = 2048;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &outfile, &err) ||
            parse_f32_flag(&i, argc, argv, "albedo", &albedo, &err) ||
            parse_f32_flag(&i, argc, argv, "turbidity", &turbidity, &err) ||
            parse_f32_flag(&i, argc, argv, "elevation", &elevation_deg, &err) ||
            parse_i32_flag(&i, argc, argv, "resolution", &resolution, &err)) {
            if (err) return 1;
        } else {
            c_eprintf("imgtool makesky: invalid argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!outfile) { c_eprintf("imgtool makesky: --outfile must be specified.\n"); return 1; }
    if (!(albedo >= 0.0f && albedo <= 1.0f)) { c_eprintf("imgtool makesky: --albedo must be in [0, 1].\n"); return 1; }
    if (!(turbidity >= 1.7f && turbidity <= 10.0f)) { c_eprintf("imgtool makesky: --turbidity must be in [1.7, 10].\n"); return 1; }
    if (!(elevation_deg >= 0.0f && elevation_deg <= 90.0f)) { c_eprintf("imgtool makesky: --elevation must be in [0, 90].\n"); return 1; }
    if (resolution < 1) { c_eprintf("imgtool makesky: --resolution must be >= 1.\n"); return 1; }

    Float elevation = pbrt_radians((Float)elevation_deg);
    Vec3f sun_dir = vec3(PBRT_F(0.0), cf_cos(elevation), cf_sin(elevation));

    ImgDoc doc;
    memset(&doc, 0, sizeof(doc));
    if (!img_alloc_f32(&doc.img, resolution, resolution, 3, CIMG_FMT_FLOAT))
        return 1;
    imgmeta_set_default_channels(&doc.meta, 3);
    imgmeta_set_std_cs(&doc.meta, CIMG_CS_ACES2065_1);
    doc.img.colorspace = CIMG_CS_ACES2065_1;

    HosekSkyState state;
    hosek_state_init(&state, (f64)elevation, (f64)turbidity, (f64)albedo);

    MakeSkyCtx ctx;
    ctx.state = &state;
    ctx.cs = img_cs_get(CIMG_CS_ACES2065_1);
    ctx.sun_dir = sun_dir;
    ctx.res = resolution;
    ctx.pixels = doc.img.pixels_f32;
    for (i32 i = 0; i < 13; ++i)
        ctx.lambda[i] = f32_lerp((f32)i / 12.0f, 320.0f, 720.0f);

    if (resolution >= 64)
        ensure_parallel_pool();
    sys_parallel_for(0, resolution, 4, makesky_rows, &ctx);

    char buf[64];
    c_snprintf(buf, sizeof(buf), "%f", (f64)albedo);
    imgmeta_add_strvec1(&doc.meta, "makesky.albedo", buf);
    c_snprintf(buf, sizeof(buf), "%f", (f64)elevation);
    imgmeta_add_strvec1(&doc.meta, "makesky.elevation", buf);
    c_snprintf(buf, sizeof(buf), "%f", (f64)turbidity);
    imgmeta_add_strvec1(&doc.meta, "makesky.turbidity", buf);

    bool ok = imgdoc_write(outfile, &doc, false);
    imgdoc_free(&doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 14. Subcommand: average / avg
// ============================================================================

static int cmd_average(i32 argc, char **argv) {
    const char *outfile = nullptr;
    StrList pos_args = {};
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &outfile, &err)) {
            if (err) { strlist_free(&pos_args); return 1; }
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool average: unknown argument \"%s\"\n", argv[i]);
            strlist_free(&pos_args);
            return 1;
        } else {
            strlist_push(&pos_args, c_strdup(argv[i]));
        }
    }

    if (pos_args.count == 0) {
        c_eprintf("imgtool average: must provide base filename prefix or image files.\n");
        strlist_free(&pos_args);
        return 1;
    }
    if (!outfile) {
        c_eprintf("imgtool average: must provide --outfile.\n");
        strlist_free(&pos_args);
        return 1;
    }

    StrList files = {};
    if (pos_args.count == 1) {
        (void)img_matching_filenames(pos_args.items[0], &files);
        if (files.count == 0 && sys_file_exists(pos_args.items[0]))
            strlist_push(&files, c_strdup(pos_args.items[0]));
        if (files.count == 0) {
            c_eprintf("imgtool average: %s: no matching filenames!\n", pos_args.items[0]);
            strlist_free(&pos_args);
            return 1;
        }
    } else {
        files = pos_args;
        pos_args = (StrList){};
    }
    strlist_free(&pos_args);

    ImgDoc avg_doc;
    memset(&avg_doc, 0, sizeof(avg_doc));
    f64 *acc = nullptr;
    usize tot = 0;

    for (usize fi = 0; fi < files.count; ++fi) {
        ImgDoc cur;
        if (!imgdoc_read(files.items[fi], &cur)) {
            c_eprintf("imgtool average: failed to read \"%s\".\n", files.items[fi]);
            sys_free(acc); imgdoc_free(&avg_doc); strlist_free(&files);
            return 1;
        }
        if (fi == 0) {
            if (!img_alloc_f32(&avg_doc.img, cur.img.width, cur.img.height, cur.img.n_channels, CIMG_FMT_FLOAT)) {
                imgdoc_free(&cur); strlist_free(&files);
                return 1;
            }
            avg_doc.meta = cur.meta;
            avg_doc.meta.has_render_time = false;
            avg_doc.meta.has_spp = false;
            avg_doc.meta.has_mse = false;
            tot = (usize)cur.img.width * (usize)cur.img.height * (usize)cur.img.n_channels;
            acc = (f64 *)sys_alloc_zero(tot * sizeof(f64));
            if (!acc) {
                imgdoc_free(&cur); imgdoc_free(&avg_doc); strlist_free(&files);
                return 1;
            }
        } else if (!check_image_compat(files.items[fi], &cur, files.items[0], &avg_doc)) {
            imgdoc_free(&cur); sys_free(acc); imgdoc_free(&avg_doc); strlist_free(&files);
            return 1;
        }

        for (usize i = 0; i < tot; ++i) {
            f32 v = cur.img.pixels_f32[i];
            if (c_isnanf(v)) {
                c_eprintf("imgtool average: NaN pixel in \"%s\".\n", files.items[fi]);
                imgdoc_free(&cur); sys_free(acc); imgdoc_free(&avg_doc); strlist_free(&files);
                return 1;
            }
            if (!c_isinff(v))
                acc[i] += (f64)v;
        }
        imgdoc_free(&cur);
    }

    f64 inv_n = 1.0 / (f64)files.count;
    for (usize i = 0; i < tot; ++i)
        avg_doc.img.pixels_f32[i] = (f32)(acc[i] * inv_n);

    sys_free(acc);
    strlist_free(&files);
    bool ok = imgdoc_write(outfile, &avg_doc, false);
    imgdoc_free(&avg_doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 15. Subcommand: assemble
// ============================================================================

static int cmd_assemble(i32 argc, char **argv) {
    const char *outfile = nullptr;
    StrList infiles = {};
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &outfile, &err)) {
            if (err) { strlist_free(&infiles); return 1; }
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool assemble: unknown flag \"%s\"\n", argv[i]);
            strlist_free(&infiles);
            return 1;
        } else {
            strlist_push(&infiles, c_strdup(argv[i]));
        }
    }

    if (infiles.count == 0) { c_eprintf("imgtool assemble: no input filenames provided.\n"); return 1; }
    if (!outfile) { c_eprintf("imgtool assemble: --outfile not provided.\n"); strlist_free(&infiles); return 1; }

    ImgDoc full_doc;
    memset(&full_doc, 0, sizeof(full_doc));
    u8 *seen = nullptr;
    i64 seen_mult = 0;

    for (usize fi = 0; fi < infiles.count; ++fi) {
        const char *fn = infiles.items[fi];
        if (!img_ends_with_ci(fn, ".exr")) {
            c_eprintf("imgtool assemble: only EXR images include bounding boxes needed for assemble (%s).\n", fn);
            sys_free(seen); imgdoc_free(&full_doc); strlist_free(&infiles);
            return 1;
        }
        ImgDoc tile;
        if (!imgdoc_read(fn, &tile)) {
            c_eprintf("imgtool assemble: failed to read \"%s\".\n", fn);
            continue;
        }
        if (!tile.meta.has_full_res || !tile.meta.has_pixel_bounds) {
            c_eprintf("imgtool assemble: %s missing full resolution or pixel bounds; skipping.\n", fn);
            imgdoc_free(&tile);
            continue;
        }
        if (full_doc.img.width == 0) {
            if (tile.meta.pb_x0 < 0 || tile.meta.pb_y0 < 0 ||
                tile.meta.pb_x1 > tile.meta.full_w || tile.meta.pb_y1 > tile.meta.full_h ||
                tile.meta.pb_x0 + tile.img.width > tile.meta.full_w ||
                tile.meta.pb_y0 + tile.img.height > tile.meta.full_h) {
                c_eprintf("Warning: %s pixel bounds (%d,%d)-(%d,%d) outside full image (%d,%d); ignoring.\n",
                          fn, tile.meta.pb_x0, tile.meta.pb_y0, tile.meta.pb_x1, tile.meta.pb_y1,
                          tile.meta.full_w, tile.meta.full_h);
                imgdoc_free(&tile);
                continue;
            }
            if (!img_alloc_f32(&full_doc.img, tile.meta.full_w, tile.meta.full_h,
                               tile.img.n_channels, tile.img.fmt)) {
                imgdoc_free(&tile); strlist_free(&infiles);
                return 1;
            }
            full_doc.meta = tile.meta;
            full_doc.meta.has_pixel_bounds = false;
            full_doc.meta.has_full_res = false;
            full_doc.meta.has_render_time = false;
            full_doc.meta.has_spp = false;
            full_doc.meta.has_mse = false;
            seen = (u8 *)sys_alloc_zero((usize)full_doc.img.width * (usize)full_doc.img.height);
            if (!seen) {
                imgdoc_free(&tile); imgdoc_free(&full_doc); strlist_free(&infiles);
                return 1;
            }
        } else {
            if (tile.meta.full_w != full_doc.img.width || tile.meta.full_h != full_doc.img.height) {
                c_eprintf("Warning: %s full resolution (%d,%d) != (%d,%d); ignoring.\n",
                          fn, tile.meta.full_w, tile.meta.full_h, full_doc.img.width, full_doc.img.height);
                imgdoc_free(&tile);
                continue;
            }
            if (tile.meta.pb_x0 < 0 || tile.meta.pb_y0 < 0 ||
                tile.meta.pb_x1 > full_doc.img.width || tile.meta.pb_y1 > full_doc.img.height ||
                tile.meta.pb_x0 + tile.img.width > full_doc.img.width ||
                tile.meta.pb_y0 + tile.img.height > full_doc.img.height) {
                c_eprintf("Warning: %s pixel bounds (%d,%d)-(%d,%d) outside full image; ignoring.\n",
                          fn, tile.meta.pb_x0, tile.meta.pb_y0, tile.meta.pb_x1, tile.meta.pb_y1);
                imgdoc_free(&tile);
                continue;
            }
            if (tile.img.n_channels != full_doc.img.n_channels) {
                c_eprintf("Warning: %s has %d channels, expected %d; ignoring.\n",
                          fn, tile.img.n_channels, full_doc.img.n_channels);
                imgdoc_free(&tile);
                continue;
            }
            RGBColorSpace cs0, cs1;
            imgmeta_resolve_cs(&full_doc.meta, &cs0);
            imgmeta_resolve_cs(&tile.meta, &cs1);
            f32 c0[8], c1[8];
            img_cs_to_chroma8(&cs0, c0);
            img_cs_to_chroma8(&cs1, c1);
            if (!img_chroma8_match(c0, c1)) {
                c_eprintf("Warning: %s color space (%s) doesn't match first tile (%s); ignoring.\n",
                          fn, cs1.name, cs0.name);
                imgdoc_free(&tile);
                continue;
            }
        }

        i32 nc = full_doc.img.n_channels;
        for (i32 y = 0; y < tile.img.height; ++y) {
            i32 fy = y + tile.meta.pb_y0;
            for (i32 x = 0; x < tile.img.width; ++x) {
                i32 fx = x + tile.meta.pb_x0;
                usize foff = (usize)fy * (usize)full_doc.img.width + (usize)fx;
                if (seen[foff]) ++seen_mult;
                seen[foff] = 1;
                const f32 *sp = tile.img.pixels_f32 + ((usize)y * (usize)tile.img.width + (usize)x) * (usize)nc;
                f32 *dp = full_doc.img.pixels_f32 + foff * (usize)nc;
                memcpy(dp, sp, (usize)nc * sizeof(f32));
            }
        }
        imgdoc_free(&tile);
    }

    if (full_doc.img.width == 0) {
        c_eprintf("imgtool assemble: no valid EXR tiles read.\n");
        sys_free(seen); strlist_free(&infiles);
        return 1;
    }

    i64 unseen = 0;
    usize npix = (usize)full_doc.img.width * (usize)full_doc.img.height;
    for (usize i = 0; i < npix; ++i)
        if (!seen[i]) ++unseen;

    if (seen_mult > 0) c_eprintf("Warning: %s: %lld pixels present in multiple images.\n", outfile, (long long)seen_mult);
    if (unseen > 0)    c_eprintf("Warning: %s: %lld pixels not present in any images.\n", outfile, (long long)unseen);

    sys_free(seen);
    strlist_free(&infiles);
    bool ok = imgdoc_write(outfile, &full_doc, false);
    imgdoc_free(&full_doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 16. Subcommand: bloom
// ============================================================================

static int cmd_bloom(i32 argc, char **argv) {
    const char *in_file = nullptr, *out_file = nullptr;
    f32 level = PBRT_INF, scale = 0.3f;
    i32 width = 15, iterations = 5;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &out_file, &err) ||
            parse_f32_flag(&i, argc, argv, "level", &level, &err) ||
            parse_f32_flag(&i, argc, argv, "scale", &scale, &err) ||
            parse_i32_flag(&i, argc, argv, "width", &width, &err) ||
            parse_i32_flag(&i, argc, argv, "iterations", &iterations, &err)) {
            if (err) return 1;
        } else if (!in_file && argv[i][0] != '-') {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool bloom: invalid argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!out_file) { c_eprintf("imgtool bloom: --outfile must be specified.\n"); return 1; }
    if (!in_file)  { c_eprintf("imgtool bloom: input filename must be specified.\n"); return 1; }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool bloom: failed to read \"%s\".\n", in_file);
        return 1;
    }

    i32 surv = 0;
    if (!img_apply_bloom(&doc.img, level, scale, width, iterations, &surv)) {
        if (surv == 0)
            c_eprintf("Warning: No pixels were above bloom threshold %f\n", (f64)level);
        imgdoc_free(&doc);
        return 1;
    }

    bool ok = imgdoc_write(out_file, &doc, false);
    imgdoc_free(&doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 17. Subcommand: falsecolor (Viridis, Inferno, Plasma, Magma, --log, --plusminus, --ramp)
// ============================================================================

static int cmd_falsecolor(i32 argc, char **argv) {
    const char *in_file = nullptr, *out_file = nullptr, *cmap_name = "viridis";
    f32 max_val = -PBRT_INF;
    bool plus_minus = false, ramp = false, log_scale = false;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &out_file, &err) ||
            parse_str_flag(&i, argc, argv, "colormap", &cmap_name, &err) ||
            parse_f32_flag(&i, argc, argv, "maxvalue", &max_val, &err) ||
            parse_bool_flag(&i, argc, argv, "plusminus", &plus_minus, &err) ||
            parse_bool_flag(&i, argc, argv, "log", &log_scale, &err) ||
            parse_bool_flag(&i, argc, argv, "ramp", &ramp, &err)) {
            if (err) return 1;
        } else if (!in_file && argv[i][0] != '-') {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool falsecolor: unknown argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!ramp && !in_file) { c_eprintf("imgtool falsecolor: expecting input image filename.\n"); return 1; }
    if (!out_file) { c_eprintf("imgtool falsecolor: expecting --outfile filename.\n"); return 1; }

    i32 cmap_id = 0;
    if (img_streq_ci(cmap_name, "viridis"))      cmap_id = 0;
    else if (img_streq_ci(cmap_name, "inferno")) cmap_id = 1;
    else if (img_streq_ci(cmap_name, "plasma"))  cmap_id = 2;
    else if (img_streq_ci(cmap_name, "magma"))   cmap_id = 3;
    else {
        c_eprintf("imgtool falsecolor: unknown --colormap \"%s\" (use viridis, inferno, plasma, magma).\n", cmap_name);
        return 1;
    }

    ImgDoc in_doc;
    memset(&in_doc, 0, sizeof(in_doc));
    if (ramp) {
        if (!img_alloc_f32(&in_doc.img, 10, 300, 1, CIMG_FMT_FLOAT)) return 1;
        imgmeta_set_default_channels(&in_doc.meta, 1);
        for (i32 y = 0; y < 300; ++y)
            for (i32 x = 0; x < 10; ++x)
                in_doc.img.pixels_f32[y * 10 + x] = (f32)(299 - y) / 299.0f;
    } else {
        if (!imgdoc_read(in_file, &in_doc)) {
            c_eprintf("imgtool falsecolor: failed to read \"%s\".\n", in_file);
            return 1;
        }
    }

    i32 w = in_doc.img.width, h = in_doc.img.height, nc = in_doc.img.n_channels;
    usize npix = (usize)w * (usize)h;
    if (max_val == -PBRT_INF) {
        for (usize i = 0; i < npix; ++i) {
            const f32 *p = in_doc.img.pixels_f32 + i * (usize)nc;
            f32 avg = 0.0f;
            for (i32 c = 0; c < nc; ++c) avg += p[c];
            avg /= (f32)nc;
            f32 a = c_fabsf(avg);
            if (c_isfinitef(a) && a > max_val) max_val = a;
        }
    }
    if (!(max_val > 0.0f) || !c_isfinitef(max_val)) max_val = 1.0f;

    ImgDoc out_doc;
    memset(&out_doc, 0, sizeof(out_doc));
    if (!img_alloc_f32(&out_doc.img, w, h, 3, CIMG_FMT_HALF)) {
        imgdoc_free(&in_doc);
        return 1;
    }
    imgmeta_set_default_channels(&out_doc.meta, 3);

    f32 log_denom = log_scale ? c_logf(1.0f + max_val) : 1.0f;
    if (log_denom <= 0.0f) log_denom = 1.0f;

    for (usize i = 0; i < npix; ++i) {
        const f32 *p = in_doc.img.pixels_f32 + i * (usize)nc;
        f32 avg = 0.0f;
        for (i32 c = 0; c < nc; ++c) avg += p[c];
        avg /= (f32)nc;

        f32 rel;
        if (log_scale) {
            f32 mag = c_logf(1.0f + c_fabsf(avg)) / log_denom;
            rel = (avg < 0.0f) ? -mag : mag;
        } else {
            rel = avg / max_val;
        }

        Vec3f rgb;
        if (plus_minus) {
            if (!c_isfinitef(rel)) rgb = vec3(0.0f, 0.0f, 0.0f);
            else if (rel > 0.0f) rgb = vec3(0.0f, rel, 0.0f);
            else                 rgb = vec3(c_fabsf(rel), 0.0f, 0.0f);
        } else {
            rgb = img_colormap_eval(cmap_id, rel);
        }

        f32 *dp = out_doc.img.pixels_f32 + i * 3;
        dp[0] = pbrt_srgb_to_linear(rgb.x);
        dp[1] = pbrt_srgb_to_linear(rgb.y);
        dp[2] = pbrt_srgb_to_linear(rgb.z);
    }

    bool ok = imgdoc_write(out_file, &out_doc, true);
    imgdoc_free(&out_doc);
    imgdoc_free(&in_doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 18. Subcommand: whitebalance (Bradford Chromatic Adaptation)
// ============================================================================

static int cmd_whitebalance(i32 argc, char **argv) {
    const char *in_file = nullptr, *out_file = nullptr, *illum = nullptr;
    f32 temperature = 0.0f;
    f32 xy[2] = { 0.0f, 0.0f };
    bool has_prim = false;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        const char *cur_prim = nullptr;
        if (parse_str_flag(&i, argc, argv, "outfile", &out_file, &err) ||
            parse_str_flag(&i, argc, argv, "primaries", &cur_prim, &err) ||
            parse_str_flag(&i, argc, argv, "illuminant", &illum, &err) ||
            parse_f32_flag(&i, argc, argv, "temperature", &temperature, &err)) {
            if (err) return 1;
            if (cur_prim) {
                if (!img_parse_csv_f32(cur_prim, xy, 2)) {
                    c_eprintf("imgtool whitebalance: invalid --primaries \"%s\" (expected x,y).\n", cur_prim);
                    return 1;
                }
                has_prim = true;
            }
        } else if (!in_file && argv[i][0] != '-') {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool whitebalance: invalid argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!out_file) { c_eprintf("imgtool whitebalance: --outfile must be specified.\n"); return 1; }
    if (!in_file)  { c_eprintf("imgtool whitebalance: input filename must be specified.\n"); return 1; }
    if (temperature < 0.0f || !c_isfinitef(temperature)) {
        c_eprintf("imgtool whitebalance: --temperature must be positive.\n");
        return 1;
    }

    i32 n_spec = (illum != nullptr) + (temperature > 0.0f) + (has_prim ? 1 : 0);
    if (n_spec > 1) {
        c_eprintf("imgtool whitebalance: provide only one of --illuminant, --primaries, --temperature.\n");
        return 1;
    }
    if (n_spec == 0) {
        c_eprintf("imgtool whitebalance: must provide --illuminant, --primaries, or --temperature.\n");
        return 1;
    }
    if (has_prim && (!(xy[1] > 0.0f) || !c_isfinitef(xy[0]) || !c_isfinitef(xy[1]))) {
        c_eprintf("imgtool whitebalance: --primaries y must be positive and finite.\n");
        return 1;
    }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool whitebalance: failed to read \"%s\".\n", in_file);
        return 1;
    }
    i32 rgb_idx[3];
    if (!imgdoc_find_rgb(&doc, rgb_idx)) {
        c_eprintf("imgtool whitebalance: %s doesn't have R, G, B channels.\n", in_file);
        imgdoc_free(&doc);
        return 1;
    }

    RGBColorSpace cs;
    imgmeta_resolve_cs(&doc.meta, &cs);
    Vec2f src_white;
    if (illum) {
        char sname[128];
        c_snprintf(sname, sizeof(sname), "stdillum-%s", illum);
        i32 sid = img_find_named_spectrum_ci(sname);
        if (sid < 0) sid = img_find_named_spectrum_ci(illum);
        if (sid < 0) {
            c_eprintf("imgtool whitebalance: illuminant \"%s\" unknown.\n", sname);
            imgdoc_free(&doc);
            return 1;
        }
        src_white = pbrt_xyz_to_xy(img_named_spectrum_to_xyz(sid));
    } else if (temperature > 0.0f) {
        src_white = pbrt_xyz_to_xy(img_daylight_d_to_xyz(temperature));
    } else {
        src_white = vec2(xy[0], xy[1]);
    }

    Mat3 wb = pbrt_white_balance_mat(src_white, cs.w);
    Mat3 cc = mat3_mul(cs.rgb_from_xyz, mat3_mul(wb, cs.xyz_from_rgb));

    usize npix = (usize)doc.img.width * (usize)doc.img.height;
    i32 nc = doc.img.n_channels;
    for (usize i = 0; i < npix; ++i) {
        f32 *p = doc.img.pixels_f32 + i * (usize)nc;
        Vec3f rgb = mat3_mul_vec(cc, vec3(p[rgb_idx[0]], p[rgb_idx[1]], p[rgb_idx[2]]));
        p[rgb_idx[0]] = rgb.x; p[rgb_idx[1]] = rgb.y; p[rgb_idx[2]] = rgb.z;
    }

    bool ok = imgdoc_write(out_file, &doc, false);
    imgdoc_free(&doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 19. Subcommand: cat
// ============================================================================

typedef struct {
    i32 x, y;
    usize idx;
    f32 avg;
} CatSortItem;

static void cat_shellsort(CatSortItem *arr, usize n) {
    for (usize gap = n / 2; gap > 0; gap /= 2) {
        for (usize i = gap; i < n; ++i) {
            CatSortItem tmp = arr[i];
            usize j = i;
            while (j >= gap && arr[j - gap].avg > tmp.avg) {
                arr[j] = arr[j - gap];
                j -= gap;
            }
            arr[j] = tmp;
        }
    }
}

static int cmd_cat(i32 argc, char **argv) {
    if (argc < 1) { c_eprintf("imgtool cat: no filenames provided.\n"); return 1; }
    bool sort = false, csv = false, list = false;

    for (i32 i = 0; i < argc; ++i) {
        if (img_streq_ci(argv[i], "--sort") || img_streq_ci(argv[i], "-sort")) { sort = !sort; continue; }
        if (img_streq_ci(argv[i], "--csv")  || img_streq_ci(argv[i], "-csv"))  { csv  = !csv;  continue; }
        if (img_streq_ci(argv[i], "--list") || img_streq_ci(argv[i], "-list")) { list = !list; continue; }

        if (sort && csv)  { c_eprintf("imgtool cat: --sort and --csv cannot be used together.\n"); return 1; }
        if (sort && list) { c_eprintf("imgtool cat: --sort and --list cannot be used together.\n"); return 1; }

        ImgDoc doc;
        if (!imgdoc_read(argv[i], &doc)) {
            c_eprintf("imgtool cat: failed to read \"%s\".\n", argv[i]);
            return 1;
        }
        i32 w = doc.img.width, h = doc.img.height, nc = doc.img.n_channels;
        i32 x0 = doc.meta.has_pixel_bounds ? doc.meta.pb_x0 : 0;
        i32 y0 = doc.meta.has_pixel_bounds ? doc.meta.pb_y0 : 0;
        usize npix = (usize)w * (usize)h;

        if (sort) {
            CatSortItem *items = (CatSortItem *)sys_alloc(npix * sizeof(CatSortItem));
            if (!items) { imgdoc_free(&doc); return 1; }
            for (i32 y = 0; y < h; ++y) {
                for (i32 x = 0; x < w; ++x) {
                    usize k = (usize)y * (usize)w + (usize)x;
                    const f32 *p = doc.img.pixels_f32 + k * (usize)nc;
                    f32 s = 0.0f;
                    for (i32 c = 0; c < nc; ++c) s += p[c];
                    items[k] = (CatSortItem){ x0 + x, y0 + y, k, s / (f32)nc };
                }
            }
            cat_shellsort(items, npix);
            for (usize k = 0; k < npix; ++k) {
                const f32 *p = doc.img.pixels_f32 + items[k].idx * (usize)nc;
                c_printf("(%d, %d): ", items[k].x, items[k].y);
                for (i32 c = 0; c < nc; ++c)
                    c_printf("%f%c", (f64)p[c], (c + 1 == nc) ? '\n' : ',');
            }
            sys_free(items);
        } else if (list) {
            if (nc != 1) {
                c_eprintf("imgtool cat: --list requires a 1-channel image (got %d).\n", nc);
                imgdoc_free(&doc);
                return 1;
            }
            for (i32 y = 0; y < h; ++y) {
                for (i32 x = 0; x < w; ++x)
                    c_printf("%f ", (f64)doc.img.pixels_f32[(usize)y * (usize)w + (usize)x]);
                c_printf("\n");
            }
        } else {
            for (i32 y = 0; y < h; ++y) {
                for (i32 x = 0; x < w; ++x) {
                    const f32 *p = doc.img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                    if (!csv) c_printf("(%d, %d): ", x0 + x, y0 + y);
                    for (i32 c = 0; c < nc; ++c)
                        c_printf("%f%c", (f64)p[c], (c + 1 == nc) ? '\n' : ',');
                }
            }
        }
        imgdoc_free(&doc);
    }
    return 0;
}

// ============================================================================
// 20. Subcommand: error (Multi-image Mean Error & Welford Variance Map)
// ============================================================================

typedef struct {
    f64 mean;
    f64 S;
    i64 n;
} VarEst;

PBRT_INLINE void varest_add(VarEst *v, f64 x) {
    ++v->n;
    f64 delta = x - v->mean;
    v->mean += delta / (f64)v->n;
    f64 delta2 = x - v->mean;
    v->S += delta * delta2;
}

PBRT_INLINE f64 varest_var(const VarEst *v) {
    return (v->n > 1) ? (v->S / (f64)(v->n - 1)) : 0.0;
}

static int cmd_error(i32 argc, char **argv) {
    const char *ref_file = nullptr, *err_file = nullptr, *metric = "MSE", *crop_str = nullptr;
    StrList pos_args = {};
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "reference", &ref_file, &err) ||
            parse_str_flag(&i, argc, argv, "errorfile", &err_file, &err) ||
            parse_str_flag(&i, argc, argv, "metric", &metric, &err) ||
            parse_str_flag(&i, argc, argv, "crop", &crop_str, &err)) {
            if (err) { strlist_free(&pos_args); return 1; }
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool error: unknown flag \"%s\"\n", argv[i]);
            strlist_free(&pos_args);
            return 1;
        } else {
            strlist_push(&pos_args, c_strdup(argv[i]));
        }
    }

    if (pos_args.count == 0) { c_eprintf("imgtool error: must provide base filename.\n"); return 1; }
    if (!ref_file) { c_eprintf("imgtool error: must provide --reference.\n"); strlist_free(&pos_args); return 1; }

    i32 metric_id = -1;
    const char *metric_canon = metric;
    if (img_streq_ci(metric, "MAE"))       { metric_id = 0; metric_canon = "MAE";  }
    else if (img_streq_ci(metric, "MSE"))  { metric_id = 1; metric_canon = "MSE";  }
    else if (img_streq_ci(metric, "MRSE")) { metric_id = 2; metric_canon = "MRSE"; }
    else {
        c_eprintf("imgtool error: --metric \"%s\" must be MAE, MSE, or MRSE.\n", metric);
        strlist_free(&pos_args);
        return 1;
    }

    StrList files = {};
    if (pos_args.count == 1) {
        (void)img_matching_filenames(pos_args.items[0], &files);
        if (files.count == 0 && sys_file_exists(pos_args.items[0]))
            strlist_push(&files, c_strdup(pos_args.items[0]));
        if (files.count == 0) {
            c_eprintf("imgtool error: %s: no matching filenames!\n", pos_args.items[0]);
            strlist_free(&pos_args);
            return 1;
        }
    } else {
        files = pos_args;
        pos_args = (StrList){};
    }
    strlist_free(&pos_args);

    i32 cw[4] = { -1, 0, -1, 0 };
    if (crop_str) {
        if (!img_parse_csv_i32(crop_str, cw, 4)) {
            c_eprintf("imgtool error: invalid --crop \"%s\".\n", crop_str);
            strlist_free(&files);
            return 1;
        }
        if (cw[1] < 0) cw[1] = cw[0] - cw[1];
        if (cw[3] < 0) cw[3] = cw[2] - cw[3];
    }

    ImgDoc ref_doc;
    if (!imgdoc_read(ref_file, &ref_doc)) {
        c_eprintf("imgtool error: failed to read \"%s\".\n", ref_file);
        strlist_free(&files);
        return 1;
    }
    if (cw[0] >= 0 && cw[2] >= 0) {
        if (!img_crop_inplace(&ref_doc.img, cw[0], cw[2], cw[1], cw[3])) {
            c_eprintf("imgtool error: crop window out of bounds.\n");
            imgdoc_free(&ref_doc); strlist_free(&files);
            return 1;
        }
    }

    i32 w = ref_doc.img.width, h = ref_doc.img.height, nc = ref_doc.img.n_channels;
    usize npix = (usize)w * (usize)h;
    VarEst *pvars = (VarEst *)sys_alloc_zero(npix * (usize)nc * sizeof(VarEst));
    if (!pvars) { imgdoc_free(&ref_doc); strlist_free(&files); return 1; }

    f64 sum_err = 0.0;
    bool have_spp0 = false;
    i32 spp0 = 0;

    for (usize fi = 0; fi < files.count; ++fi) {
        ImgDoc cur;
        if (!imgdoc_read(files.items[fi], &cur)) {
            c_eprintf("imgtool error: failed to read \"%s\".\n", files.items[fi]);
            sys_free(pvars); imgdoc_free(&ref_doc); strlist_free(&files);
            return 1;
        }
        if (cw[0] >= 0 && cw[2] >= 0) {
            if (!img_crop_inplace(&cur.img, cw[0], cw[2], cw[1], cw[3])) {
                c_eprintf("imgtool error: crop failed on \"%s\".\n", files.items[fi]);
                imgdoc_free(&cur); sys_free(pvars); imgdoc_free(&ref_doc); strlist_free(&files);
                return 1;
            }
        }
        if (!check_image_compat(ref_file, &ref_doc, files.items[fi], &cur)) {
            imgdoc_free(&cur); sys_free(pvars); imgdoc_free(&ref_doc); strlist_free(&files);
            return 1;
        }
        if (cur.meta.has_spp) {
            if (!have_spp0) { have_spp0 = true; spp0 = cur.meta.spp; }
            else if (cur.meta.spp != spp0) {
                c_eprintf("imgtool error: %s: spp %d mismatch (%s has %d).\n",
                          files.items[fi], cur.meta.spp, files.items[0], spp0);
                imgdoc_free(&cur); sys_free(pvars); imgdoc_free(&ref_doc); strlist_free(&files);
                return 1;
            }
        }

        sum_err += img_compute_pixel_metric(&cur.img, &ref_doc.img, metric_id, nullptr, nullptr);
        for (usize i = 0; i < npix; ++i) {
            const f32 *vp = cur.img.pixels_f32 + i * (usize)nc;
            const f32 *rp = ref_doc.img.pixels_f32 + i * (usize)nc;
            for (i32 c = 0; c < nc; ++c) {
                f64 val = (metric_id == 2) ? ((f64)vp[c] / (0.01 + (f64)rp[c])) : (f64)vp[c];
                varest_add(&pvars[i * (usize)nc + (usize)c], val);
            }
        }
        imgdoc_free(&cur);
    }

    f64 denom = (f64)files.count;
    c_printf("%s estimate = %.9g\n", metric_canon, sum_err / denom);

    int rc = 0;
    if (err_file) {
        ImgDoc err_doc;
        memset(&err_doc, 0, sizeof(err_doc));
        if (!img_alloc_f32(&err_doc.img, w, h, 1, CIMG_FMT_FLOAT)) {
            rc = 1;
        } else {
            c_snprintf(err_doc.meta.ch_names[0], 64, "%s", metric_canon);
            err_doc.meta.n_ch_names = 1;
            for (usize i = 0; i < npix; ++i) {
                f64 vs = 0.0;
                for (i32 c = 0; c < nc; ++c)
                    vs += varest_var(&pvars[i * (usize)nc + (usize)c]);
                err_doc.img.pixels_f32[i] = (f32)(vs / (f64)nc);
            }
            if (!imgdoc_write(err_file, &err_doc, false)) rc = 1;
            imgdoc_free(&err_doc);
        }
    }

    sys_free(pvars);
    imgdoc_free(&ref_doc);
    strlist_free(&files);
    return rc;
}

// ============================================================================
// 21. Subcommand: splitn
// ============================================================================

static void splitn_draw_box(CImage *img, i32 x0, i32 y0, i32 x1, i32 y1, i32 bw, Vec3f rgb, const i32 rgb_idx[3]) {
    i32 w = img->width, h = img->height, nc = img->n_channels;
    for (i32 y = y0 - bw; y < y1 + bw; ++y) {
        if (y < 0 || y >= h) continue;
        for (i32 x = x0 - bw; x < x1 + bw; ++x) {
            if (x < 0 || x >= w) continue;
            if (x >= x0 && x < x1 && y >= y0 && y < y1) continue;
            f32 *p = img->pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
            p[rgb_idx[0]] = rgb.x;
            p[rgb_idx[1]] = rgb.y;
            p[rgb_idx[2]] = rgb.z;
        }
    }
}

static int cmd_splitn(i32 argc, char **argv) {
    const char *outfile = nullptr;
    i32 crop_size = 96;
    StrList infiles = {};
    i32 crop_pts[16][2];
    i32 n_crops = 0;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        const char *crop_str = nullptr;
        if (parse_str_flag(&i, argc, argv, "outfile", &outfile, &err) ||
            parse_i32_flag(&i, argc, argv, "cropsize", &crop_size, &err)) {
            if (err) { strlist_free(&infiles); return 1; }
        } else if (parse_str_flag(&i, argc, argv, "crop", &crop_str, &err)) {
            if (err) { strlist_free(&infiles); return 1; }
            if (n_crops >= 16 || !img_parse_csv_i32(crop_str, crop_pts[n_crops], 2)) {
                c_eprintf("imgtool splitn: invalid --crop \"%s\" (expected x,y).\n", crop_str);
                strlist_free(&infiles);
                return 1;
            }
            ++n_crops;
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool splitn: unknown flag \"%s\"\n", argv[i]);
            strlist_free(&infiles);
            return 1;
        } else {
            strlist_push(&infiles, c_strdup(argv[i]));
        }
    }

    if (infiles.count == 0) { c_eprintf("imgtool splitn: no input filenames provided.\n"); return 1; }
    if (!outfile) { c_eprintf("imgtool splitn: --outfile not provided.\n"); strlist_free(&infiles); return 1; }
    if (crop_size <= 0) { c_eprintf("imgtool splitn: --cropsize must be positive.\n"); strlist_free(&infiles); return 1; }

    ImgDoc *docs = (ImgDoc *)sys_alloc_zero(infiles.count * sizeof(ImgDoc));
    if (!docs) { strlist_free(&infiles); return 1; }

    for (usize i = 0; i < infiles.count; ++i) {
        if (!imgdoc_read(infiles.items[i], &docs[i])) {
            c_eprintf("imgtool splitn: failed to read \"%s\".\n", infiles.items[i]);
            for (usize j = 0; j < i; ++j) imgdoc_free(&docs[j]);
            sys_free(docs); strlist_free(&infiles);
            return 1;
        }
        if (i > 0 && !check_image_compat(infiles.items[0], &docs[0], infiles.items[i], &docs[i])) {
            for (usize j = 0; j <= i; ++j) imgdoc_free(&docs[j]);
            sys_free(docs); strlist_free(&infiles);
            return 1;
        }
    }

    i32 w = docs[0].img.width, h = docs[0].img.height, nc = docs[0].img.n_channels;
    ImgDoc res;
    memset(&res, 0, sizeof(res));
    if (!img_alloc_f32(&res.img, w, h, nc, docs[0].img.fmt)) {
        for (usize j = 0; j < infiles.count; ++j) imgdoc_free(&docs[j]);
        sys_free(docs); strlist_free(&infiles);
        return 1;
    }
    res.meta = docs[0].meta;

    const f32 slope = 15.0f;
    const i32 pad = 6;
    for (i32 y = 0; y < h; ++y) {
        i32 x = 0;
        for (usize im = 0; im < infiles.count; ++im) {
            if (im + 1 == infiles.count) {
                for (; x < w; ++x) {
                    const f32 *sp = docs[im].img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                    f32 *dp = res.img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                    memcpy(dp, sp, (usize)nc * sizeof(f32));
                }
            } else {
                i32 x1 = (i32)((f32)(im + 1) / (f32)infiles.count * (f32)w +
                               (2.0f * ((f32)y / (f32)h) - 1.0f) * (f32)w / -slope);
                i32 stop0 = i32_clamp(x1 - pad / 2, 0, w);
                i32 stop1 = i32_clamp(x1 + pad / 2, 0, w);
                for (; x < stop0; ++x) {
                    const f32 *sp = docs[im].img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                    f32 *dp = res.img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                    memcpy(dp, sp, (usize)nc * sizeof(f32));
                }
                for (; x < stop1; ++x) {
                    f32 *dp = res.img.pixels_f32 + ((usize)y * (usize)w + (usize)x) * (usize)nc;
                    for (i32 c = 0; c < nc; ++c) dp[c] = 0.0f;
                }
            }
        }
    }

    int rc = 0;
    if (n_crops > 0) {
        static const Vec3f edges[3] = {
            { 0.8f, 0.15f, 0.15f }, { 0.15f, 0.8f, 0.15f }, { 0.15f, 0.15f, 0.8f }
        };
        const i32 bw = 5;
        i64 xc_res64 = ((i64)crop_size + 2ll * bw) * (i64)infiles.count + (i64)pad * ((i64)infiles.count - 1ll);
        i64 yc_res64 = ((i64)crop_size + 2ll * bw) * (i64)n_crops + (i64)pad * ((i64)n_crops - 1ll);
        if (xc_res64 <= 0 || xc_res64 > INT32_MAX || yc_res64 <= 0 || yc_res64 > INT32_MAX) {
            c_eprintf("imgtool splitn: crop output dimensions overflow 32-bit integer.\n");
            rc = 1;
            goto splitn_done;
        }
        i32 xc_res = (i32)xc_res64;
        i32 yc_res = (i32)yc_res64;

        ImgDoc cdoc;
        memset(&cdoc, 0, sizeof(cdoc));
        if (img_alloc_f32(&cdoc.img, xc_res, yc_res, 3, CIMG_FMT_FLOAT)) {
            imgmeta_set_default_channels(&cdoc.meta, 3);
            if (res.meta.has_colorspace) {
                cdoc.meta.has_colorspace = true;
                cdoc.meta.custom_colorspace = res.meta.custom_colorspace;
                cdoc.meta.cs_id = res.meta.cs_id;
                memcpy(cdoc.meta.chroma, res.meta.chroma, sizeof(cdoc.meta.chroma));
            }
            usize ctot = (usize)xc_res * (usize)yc_res * 3;
            for (usize k = 0; k < ctot; ++k) cdoc.img.pixels_f32[k] = 1.0f;

            i32 rgb_res[3];
            bool has_rgb = imgdoc_find_rgb(&res, rgb_res);
            i32 rgb_crop[3] = { 0, 1, 2 };
            for (i32 ci = 0; ci < n_crops; ++ci) {
                Vec3f col = edges[ci % 3];
                i32 cx0 = crop_pts[ci][0], cy0 = crop_pts[ci][1];
                if (has_rgb)
                    splitn_draw_box(&res.img, cx0, cy0, cx0 + crop_size, cy0 + crop_size, bw, col, rgb_res);
                for (usize im = 0; im < infiles.count; ++im) {
                    i32 oy = ci * (crop_size + 2 * bw + pad);
                    i32 ox = (i32)im * (crop_size + 2 * bw + pad);
                    splitn_draw_box(&cdoc.img, ox + bw, oy + bw, ox + bw + crop_size, oy + bw + crop_size,
                                    bw, col, rgb_crop);
                    i32 im_rgb[3];
                    if (imgdoc_find_rgb(&docs[im], im_rgb)) {
                        for (i32 dy = 0; dy < crop_size; ++dy) {
                            i32 sy = cy0 + dy;
                            if (sy < 0 || sy >= h) continue;
                            for (i32 dx = 0; dx < crop_size; ++dx) {
                                i32 sx = cx0 + dx;
                                if (sx < 0 || sx >= w) continue;
                                const f32 *sp = docs[im].img.pixels_f32 + ((usize)sy * (usize)w + (usize)sx) * (usize)nc;
                                f32 *dp = cdoc.img.pixels_f32 + ((usize)(oy + bw + dy) * (usize)xc_res + (usize)(ox + bw + dx)) * 3;
                                dp[0] = sp[im_rgb[0]]; dp[1] = sp[im_rgb[1]]; dp[2] = sp[im_rgb[2]];
                            }
                        }
                    }
                }
            }
            usize olen = strlen(outfile);
            char *cout = (char *)sys_alloc(olen + 16);
            if (cout) {
                const char *slash = c_strrchr(outfile, '/');
                const char *bslash = c_strrchr(outfile, '\\');
                if (bslash && (!slash || bslash > slash)) slash = bslash;
                if (slash) {
                    usize dl = (usize)(slash - outfile) + 1;
                    memcpy(cout, outfile, dl);
                    c_snprintf(cout + dl, olen + 16 - dl, "crops-%s", slash + 1);
                } else {
                    c_snprintf(cout, olen + 16, "crops-%s", outfile);
                }
                if (!imgdoc_write(cout, &cdoc, false)) rc = 1;
                sys_free(cout);
            }
            imgdoc_free(&cdoc);
        }
    }

    if (!imgdoc_write(outfile, &res, false)) rc = 1;

splitn_done:
    imgdoc_free(&res);
    for (usize j = 0; j < infiles.count; ++j) imgdoc_free(&docs[j]);
    sys_free(docs);
    strlist_free(&infiles);
    return rc;
}

// ============================================================================
// 22. Subcommand: scalenormalmap / scalen
// ============================================================================

static int cmd_scalenormalmap(i32 argc, char **argv) {
    const char *in_file = nullptr, *out_file = nullptr;
    f32 scale = 1.0f;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_f32_flag(&i, argc, argv, "scale", &scale, &err) ||
            parse_str_flag(&i, argc, argv, "outfile", &out_file, &err)) {
            if (err) return 1;
        } else if (!in_file && argv[i][0] != '-') {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool scalenormalmap: unknown argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!in_file)  { c_eprintf("imgtool scalenormalmap: must provide input filename.\n"); return 1; }
    if (!out_file) { c_eprintf("imgtool scalenormalmap: must provide --outfile.\n"); return 1; }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool scalenormalmap: failed to read \"%s\".\n", in_file);
        return 1;
    }
    i32 rgb_idx[3];
    if (!imgdoc_find_rgb(&doc, rgb_idx)) {
        c_eprintf("imgtool scalenormalmap: %s doesn't have R, G, B channels.\n", in_file);
        imgdoc_free(&doc);
        return 1;
    }

    usize npix = (usize)doc.img.width * (usize)doc.img.height;
    i32 nc = doc.img.n_channels;
    for (usize i = 0; i < npix; ++i) {
        f32 *p = doc.img.pixels_f32 + i * (usize)nc;
        f32 nx = (2.0f * p[rgb_idx[0]] - 1.0f) * scale;
        f32 ny = (2.0f * p[rgb_idx[1]] - 1.0f) * scale;
        f32 nz = c_safe_sqrtf(1.0f - nx * nx - ny * ny);
        p[rgb_idx[0]] = 0.5f * (nx + 1.0f);
        p[rgb_idx[1]] = 0.5f * (ny + 1.0f);
        p[rgb_idx[2]] = 0.5f * (nz + 1.0f);
    }

    bool ok = imgdoc_write(out_file, &doc, false);
    imgdoc_free(&doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 23. Subcommand: pad
// ============================================================================

static int cmd_pad(i32 argc, char **argv) {
    const char *in_file = nullptr, *out_file = nullptr, *size_str = nullptr, *wrap_str = "black";
    i32 pad_all = 0, pad_l = -1, pad_r = -1, pad_t = -1, pad_b = -1;
    i32 target_w = 0, target_h = 0;
    f32 fill_val = 0.0f;
    bool center = false;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "outfile", &out_file, &err) ||
            parse_i32_flag(&i, argc, argv, "pad", &pad_all, &err) ||
            parse_i32_flag(&i, argc, argv, "left", &pad_l, &err) ||
            parse_i32_flag(&i, argc, argv, "right", &pad_r, &err) ||
            parse_i32_flag(&i, argc, argv, "top", &pad_t, &err) ||
            parse_i32_flag(&i, argc, argv, "bottom", &pad_b, &err) ||
            parse_i32_flag(&i, argc, argv, "width", &target_w, &err) ||
            parse_i32_flag(&i, argc, argv, "height", &target_h, &err) ||
            parse_str_flag(&i, argc, argv, "size", &size_str, &err) ||
            parse_f32_flag(&i, argc, argv, "value", &fill_val, &err) ||
            parse_str_flag(&i, argc, argv, "wrap", &wrap_str, &err) ||
            parse_bool_flag(&i, argc, argv, "center", &center, &err)) {
            if (err) return 1;
        } else if (!in_file && argv[i][0] != '-') {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool pad: unknown argument \"%s\"\n", argv[i]);
            return 1;
        }
    }

    if (!in_file)  { c_eprintf("imgtool pad: input filename must be specified.\n"); return 1; }
    if (!out_file) { c_eprintf("imgtool pad: --outfile must be specified.\n"); return 1; }
    if (pad_all < 0) { c_eprintf("imgtool pad: --pad must be non-negative.\n"); return 1; }
    if (size_str) {
        i32 sz[2];
        if (!img_parse_csv_i32(size_str, sz, 2) || sz[0] <= 0 || sz[1] <= 0) {
            c_eprintf("imgtool pad: invalid --size \"%s\" (expected w,h).\n", size_str);
            return 1;
        }
        target_w = sz[0];
        target_h = sz[1];
    }

    i32 wrap_mode = 0; // 0=black/value, 1=clamp, 2=repeat
    if (img_streq_ci(wrap_str, "black") || img_streq_ci(wrap_str, "constant")) wrap_mode = 0;
    else if (img_streq_ci(wrap_str, "clamp"))  wrap_mode = 1;
    else if (img_streq_ci(wrap_str, "repeat")) wrap_mode = 2;
    else {
        c_eprintf("imgtool pad: invalid --wrap \"%s\" (use black, clamp, repeat).\n", wrap_str);
        return 1;
    }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool pad: failed to read \"%s\".\n", in_file);
        return 1;
    }
    i32 sw = doc.img.width, sh = doc.img.height, nc = doc.img.n_channels;

    i32 pl = (pad_l >= 0) ? pad_l : pad_all;
    i32 pr = (pad_r >= 0) ? pad_r : pad_all;
    i32 pt = (pad_t >= 0) ? pad_t : pad_all;
    i32 pb = (pad_b >= 0) ? pad_b : pad_all;

    i64 dw64 = (target_w > 0) ? (i64)target_w : ((i64)sw + (i64)pl + (i64)pr);
    i64 dh64 = (target_h > 0) ? (i64)target_h : ((i64)sh + (i64)pt + (i64)pb);
    if (dw64 <= 0 || dh64 <= 0 || dw64 > INT32_MAX || dh64 > INT32_MAX) {
        c_eprintf("imgtool pad: resulting dimensions (%lld, %lld) invalid.\n", (long long)dw64, (long long)dh64);
        imgdoc_free(&doc);
        return 1;
    }
    i32 dw = (i32)dw64, dh = (i32)dh64;
    if (center && target_w > 0) pl = (dw - sw) / 2;
    if (center && target_h > 0) pt = (dh - sh) / 2;

    ImgDoc out_doc;
    memset(&out_doc, 0, sizeof(out_doc));
    if (!img_alloc_f32(&out_doc.img, dw, dh, nc, doc.img.fmt)) {
        imgdoc_free(&doc);
        return 1;
    }
    out_doc.meta = doc.meta;
    out_doc.meta.has_pixel_bounds = false;
    out_doc.meta.has_full_res = false;

    for (i32 y = 0; y < dh; ++y) {
        i32 sy = y - pt;
        for (i32 x = 0; x < dw; ++x) {
            i32 sx = x - pl;
            f32 *dp = out_doc.img.pixels_f32 + ((usize)y * (usize)dw + (usize)x) * (usize)nc;
            if (sx >= 0 && sx < sw && sy >= 0 && sy < sh) {
                const f32 *sp = doc.img.pixels_f32 + ((usize)sy * (usize)sw + (usize)sx) * (usize)nc;
                memcpy(dp, sp, (usize)nc * sizeof(f32));
            } else if (wrap_mode == 0) {
                for (i32 c = 0; c < nc; ++c) dp[c] = fill_val;
            } else {
                i32 rx = (wrap_mode == 1) ? i32_clamp(sx, 0, sw - 1) : pbrt_mod(sx, sw);
                i32 ry = (wrap_mode == 1) ? i32_clamp(sy, 0, sh - 1) : pbrt_mod(sy, sh);
                const f32 *sp = doc.img.pixels_f32 + ((usize)ry * (usize)sw + (usize)rx) * (usize)nc;
                memcpy(dp, sp, (usize)nc * sizeof(f32));
            }
        }
    }

    bool ok = imgdoc_write(out_file, &out_doc, false);
    imgdoc_free(&out_doc);
    imgdoc_free(&doc);
    return ok ? 0 : 1;
}

// ============================================================================
// 24. Subcommand: makeequiarea (Lat-Long -> Octahedral Equal-Area)
// ============================================================================

typedef struct {
    const CImage *src;
    CImage       *dst;
    f32           cdf_y[33];
    f32           cdf_x[32][33];
    f32           f_vals[32][32];
    f32           f_int;
    f32           rad;
} EquiAreaCtx;

static void equia_bilerp_latlong(const CImage *img, Vec2f p, f32 *out) {
    i32 w = img->width, h = img->height, nc = img->n_channels;
    f32 x = p.x * (f32)w - 0.5f;
    f32 y = p.y * (f32)h - 0.5f;
    i32 x0 = (i32)c_floorf(x), y0 = (i32)c_floorf(y);
    f32 dx = x - (f32)x0, dy = y - (f32)y0;
    i32 ix0 = pbrt_mod(x0, w), ix1 = pbrt_mod(x0 + 1, w);
    i32 iy0 = i32_clamp(y0, 0, h - 1), iy1 = i32_clamp(y0 + 1, 0, h - 1);

    const f32 *p00 = img->pixels_f32 + ((usize)iy0 * (usize)w + (usize)ix0) * (usize)nc;
    const f32 *p10 = img->pixels_f32 + ((usize)iy0 * (usize)w + (usize)ix1) * (usize)nc;
    const f32 *p01 = img->pixels_f32 + ((usize)iy1 * (usize)w + (usize)ix0) * (usize)nc;
    const f32 *p11 = img->pixels_f32 + ((usize)iy1 * (usize)w + (usize)ix1) * (usize)nc;

    for (i32 c = 0; c < nc; ++c) {
        f32 v0 = f32_lerp(dx, p00[c], p10[c]);
        f32 v1 = f32_lerp(dx, p01[c], p11[c]);
        out[c] = f32_lerp(dy, v0, v1);
    }
}

static void equia_rows(i64 v0, i64 v1, i32 tid, void *vctx) {
    (void)tid;
    const EquiAreaCtx *ctx = (const EquiAreaCtx *)vctx;
    i32 res = ctx->dst->width, nc = ctx->src->n_channels;
    f32 inv_res = 1.0f / (f32)res;
    PbrtRNG rng = pbrt_rng_make((u64)v0, 0xda3e39cb94b95bdbULL);
    constexpr i32 SQRT_S = 6;
    f32 sum_s[IMG_MAX_CH], cur_v[IMG_MAX_CH];

    for (i64 v = v0; v < v1; ++v) {
        for (i32 u = 0; u < res; ++u) {
            f32 sum_w = 0.0f;
            for (i32 c = 0; c < nc; ++c) sum_s[c] = 0.0f;

            for (i32 dv = 0; dv < SQRT_S; ++dv) {
                for (i32 du = 0; du < SQRT_S; ++du) {
                    f32 s0 = ((f32)du + pbrt_rng_f32(&rng)) / (f32)SQRT_S;
                    f32 s1 = ((f32)dv + pbrt_rng_f32(&rng)) / (f32)SQRT_S;
                    // Sample 2D piecewise-constant GaussianFilter(radius=1.5, sigma=2.0)
                    usize iy = pbrt_find_interval_f32(33, ctx->cdf_y, s1);
                    f32 dy_d = ctx->cdf_y[iy + 1] - ctx->cdf_y[iy];
                    f32 ty = dy_d > 0.0f ? (s1 - ctx->cdf_y[iy]) / dy_d : 0.0f;
                    usize ix = pbrt_find_interval_f32(33, ctx->cdf_x[iy], s0);
                    f32 dx_d = ctx->cdf_x[iy][ix + 1] - ctx->cdf_x[iy][ix];
                    f32 tx = dx_d > 0.0f ? (s0 - ctx->cdf_x[iy][ix]) / dx_d : 0.0f;
                    f32 fx = f32_lerp(((f32)ix + tx) / 32.0f, -ctx->rad, ctx->rad);
                    f32 fy = f32_lerp(((f32)iy + ty) / 32.0f, -ctx->rad, ctx->rad);
                    f32 fw = ctx->f_int; // f / pdf = f_int for piecewise-constant exact table

                    Vec2f p_sq = pbrt_wrap_equal_area_square(vec2(((f32)u + 0.5f + fx) * inv_res,
                                                                  ((f32)v + 0.5f + fy) * inv_res));
                    Vec3f dir = pbrt_equal_area_square_to_sphere(p_sq);
                    f32 theta = pbrt_spherical_theta(dir);
                    f32 phi = pbrt_spherical_phi(dir);
                    equia_bilerp_latlong(ctx->src, vec2(phi * PBRT_INV_2PI, theta * PBRT_INV_PI), cur_v);
                    for (i32 c = 0; c < nc; ++c) sum_s[c] += fw * cur_v[c];
                    sum_w += fw;
                }
            }
            f32 *dp = ctx->dst->pixels_f32 + ((usize)v * (usize)res + (usize)u) * (usize)nc;
            for (i32 c = 0; c < nc; ++c)
                dp[c] = f32_max(0.0f, sum_s[c] / sum_w);
        }
    }
}

static int cmd_makeequiarea(i32 argc, char **argv) {
    const char *in_file = nullptr, *out_file = nullptr;
    i32 resolution = 0;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_i32_flag(&i, argc, argv, "resolution", &resolution, &err) ||
            parse_str_flag(&i, argc, argv, "outfile", &out_file, &err)) {
            if (err) return 1;
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool makeequiarea: unknown flag \"%s\"\n", argv[i]);
            return 1;
        } else if (!in_file) {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool makeequiarea: multiple input filenames provided.\n");
            return 1;
        }
    }
    if (!in_file)  { c_eprintf("imgtool makeequiarea: input filename must be provided.\n"); return 1; }
    if (!out_file) { c_eprintf("imgtool makeequiarea: --outfile must be provided.\n"); return 1; }

    ImgDoc latlong;
    if (!imgdoc_read(in_file, &latlong)) {
        c_eprintf("imgtool makeequiarea: failed to read \"%s\".\n", in_file);
        return 1;
    }
    if (2 * latlong.img.height != latlong.img.width) {
        c_eprintf("Warning: %s resolution (%d, %d) does not have 2:1 aspect ratio.\n",
                  in_file, latlong.img.width, latlong.img.height);
    }
    if (resolution <= 0) resolution = latlong.img.width;

    ImgDoc eq;
    memset(&eq, 0, sizeof(eq));
    if (!img_alloc_f32(&eq.img, resolution, resolution, latlong.img.n_channels, latlong.img.fmt)) {
        imgdoc_free(&latlong);
        return 1;
    }
    eq.meta = latlong.meta;
    eq.meta.has_pixel_bounds = false;
    eq.meta.has_full_res = false;

    // Build 32x32 GaussianFilter(radius=1.5, sigma=2.0) CDF table
    EquiAreaCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.src = &latlong.img;
    ctx.dst = &eq.img;
    ctx.rad = 1.5f;
    f32 sigma = 2.0f;
    f32 exp_r = c_expf(-(ctx.rad * ctx.rad) / (2.0f * sigma * sigma));
    f32 row_sums[32];
    f32 total = 0.0f;
    for (i32 iy = 0; iy < 32; ++iy) {
        f32 py = f32_lerp(((f32)iy + 0.5f) / 32.0f, -ctx.rad, ctx.rad);
        f32 gy = f32_max(0.0f, c_expf(-(py * py) / (2.0f * sigma * sigma)) - exp_r);
        f32 rs = 0.0f;
        ctx.cdf_x[iy][0] = 0.0f;
        for (i32 ix = 0; ix < 32; ++ix) {
            f32 px = f32_lerp(((f32)ix + 0.5f) / 32.0f, -ctx.rad, ctx.rad);
            f32 gx = f32_max(0.0f, c_expf(-(px * px) / (2.0f * sigma * sigma)) - exp_r);
            f32 fv = gx * gy;
            ctx.f_vals[iy][ix] = fv;
            rs += fv;
            ctx.cdf_x[iy][ix + 1] = rs;
        }
        if (rs > 0.0f) {
            for (i32 ix = 0; ix <= 32; ++ix) ctx.cdf_x[iy][ix] /= rs;
            ctx.cdf_x[iy][32] = 1.0f;
        }
        row_sums[iy] = rs;
        total += rs;
    }
    ctx.cdf_y[0] = 0.0f;
    f32 acc_y = 0.0f;
    for (i32 iy = 0; iy < 32; ++iy) {
        acc_y += row_sums[iy];
        ctx.cdf_y[iy + 1] = total > 0.0f ? (acc_y / total) : ((f32)(iy + 1) / 32.0f);
    }
    ctx.cdf_y[32] = 1.0f;
    ctx.f_int = 1.0f;

    if (resolution >= 32) ensure_parallel_pool();
    sys_parallel_for(0, resolution, 4, equia_rows, &ctx);

    bool ok = imgdoc_write(out_file, &eq, false);
    imgdoc_free(&eq);
    imgdoc_free(&latlong);
    return ok ? 0 : 1;
}

// ============================================================================
// 25. Subcommands: makeemitters & noisybit
// ============================================================================

static int cmd_makeemitters(i32 argc, char **argv) {
    const char *in_file = nullptr;
    i32 ds = 1;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_i32_flag(&i, argc, argv, "downsample", &ds, &err)) {
            if (err) return 1;
        } else if (argv[i][0] == '-') {
            c_eprintf("imgtool makeemitters: unknown flag \"%s\"\n", argv[i]);
            return 1;
        } else if (!in_file) {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool makeemitters: multiple input filenames provided.\n");
            return 1;
        }
    }
    if (!in_file) { c_eprintf("imgtool makeemitters: missing image filename.\n"); return 1; }
    if (ds <= 0) { c_eprintf("imgtool makeemitters: --downsample must be positive.\n"); return 1; }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool makeemitters: failed to read \"%s\".\n", in_file);
        return 1;
    }
    i32 rgb_idx[3];
    if (!imgdoc_find_rgb(&doc, rgb_idx)) {
        c_eprintf("imgtool makeemitters: %s doesn't have R, G, B channels.\n", in_file);
        imgdoc_free(&doc);
        return 1;
    }

    i32 w = doc.img.width, h = doc.img.height, nc = doc.img.n_channels;
    f32 aspect = (f32)w / (f32)h;
    c_printf("AttributeBegin\n");
    c_printf("Material \"matte\" \"rgb Kd\" [0 0 0]\n");
    for (i32 y = 0; y < h; y += ds) {
        i32 y_end = i32_min(y + ds, h);
        for (i32 x = 0; x < w; x += ds) {
            i32 x_end = i32_min(x + ds, w);
            f32 sum[3] = { 0.0f, 0.0f, 0.0f };
            for (i32 py = y; py < y_end; ++py) {
                for (i32 px = x; px < x_end; ++px) {
                    const f32 *p = doc.img.pixels_f32 + ((usize)py * (usize)w + (usize)px) * (usize)nc;
                    sum[0] += p[rgb_idx[0]];
                    sum[1] += p[rgb_idx[1]];
                    sum[2] += p[rgb_idx[2]];
                }
            }
            f32 n_px = (f32)((i64)(x_end - x) * (i64)(y_end - y));
            c_printf("AreaLightSource \"diffuse\" \"rgb L\" [ %f %f %f ]\n",
                     (f64)(sum[0] / n_px), (f64)(sum[1] / n_px), (f64)(sum[2] / n_px));
            f32 x0 = aspect * (1.0f - (f32)x / (f32)w) - aspect * 0.5f;
            f32 x1 = aspect * (1.0f - (f32)x_end / (f32)w) - aspect * 0.5f;
            f32 y0 = 1.0f - (f32)y / (f32)h;
            f32 y1 = 1.0f - (f32)y_end / (f32)h;
            c_printf("Shape \"bilinear\" \"point3 P\" [ %f %f 0 %f %f 0 %f %f 0 %f %f 0 ]\n",
                     (f64)x0, (f64)y0, (f64)x1, (f64)y0, (f64)x0, (f64)y1, (f64)x1, (f64)y1);
        }
    }
    c_printf("AttributeEnd\n");
    imgdoc_free(&doc);
    return 0;
}

static int cmd_noisybit(i32 argc, char **argv) {
    const char *in_file = nullptr, *pixel_str = nullptr;
    i32 pixel[2] = { 0, 0 };
    i32 width = 10, n_inst = 100;
    f32 sigma = 0.1f;
    bool err = false;

    for (i32 i = 0; i < argc; ++i) {
        if (parse_str_flag(&i, argc, argv, "pixel", &pixel_str, &err) ||
            parse_i32_flag(&i, argc, argv, "width", &width, &err) ||
            parse_f32_flag(&i, argc, argv, "sigma", &sigma, &err) ||
            parse_i32_flag(&i, argc, argv, "n", &n_inst, &err)) {
            if (err) return 1;
        } else if (!in_file && argv[i][0] != '-') {
            in_file = argv[i];
        } else {
            c_eprintf("imgtool noisybit: unexpected argument \"%s\"\n", argv[i]);
            return 1;
        }
    }
    if (!in_file) { c_eprintf("imgtool noisybit: missing input filename.\n"); return 1; }
    if (pixel_str && !img_parse_csv_i32(pixel_str, pixel, 2)) {
        c_eprintf("imgtool noisybit: invalid --pixel \"%s\".\n", pixel_str);
        return 1;
    }

    ImgDoc doc;
    if (!imgdoc_read(in_file, &doc)) {
        c_eprintf("imgtool noisybit: failed to read \"%s\".\n", in_file);
        return 1;
    }
    i32 rgb_idx[3];
    if (!imgdoc_find_rgb(&doc, rgb_idx)) {
        c_eprintf("imgtool noisybit: %s doesn't have R, G, B channels.\n", in_file);
        imgdoc_free(&doc);
        return 1;
    }
    i32 w = doc.img.width, h = doc.img.height, nc = doc.img.n_channels;
    if (width < 0 || (i64)pixel[0] - width < 0 || (i64)pixel[0] + width >= w ||
        (i64)pixel[1] - width < 0 || (i64)pixel[1] + width >= h) {
        c_eprintf("imgtool noisybit: pixel (%d,%d) with width %d out of bounds (%d,%d).\n",
                  pixel[0], pixel[1], width, w, h);
        imgdoc_free(&doc);
        return 1;
    }

    PbrtRNG rng = pbrt_rng_default();
    ImgBuf mbuf = {}, bbuf = {};
    char tmp[64];
    for (i32 inst = 0; inst < n_inst; ++inst) {
        for (i32 c = 0; c < 3; ++c) {
            bool first = true;
            for (i32 dx = -width; dx <= width; ++dx) {
                for (i32 dy = -width; dy <= width; ++dy) {
                    f32 u = f32_clamp(pbrt_rng_f32(&rng), 1e-7f, 1.0f - 1e-7f);
                    f32 noise = PBRT_SQRT2 * sigma * c_erfinvf(2.0f * u - 1.0f);
                    const f32 *p = doc.img.pixels_f32 +
                                   ((usize)(pixel[1] + dy) * (usize)w + (usize)(pixel[0] + dx)) * (usize)nc;
                    usize n = c_snprintf(tmp, sizeof(tmp), "%c%f ", first ? ' ' : ',', (f64)(p[rgb_idx[c]] + noise));
                    ib_push(&mbuf, tmp, n);
                    first = false;
                }
            }
            ib_u8(&mbuf, '\n');

            const f32 *cp = doc.img.pixels_f32 + ((usize)pixel[1] * (usize)w + (usize)pixel[0]) * (usize)nc;
            usize bn = c_snprintf(tmp, sizeof(tmp), "%f\n", (f64)cp[rgb_idx[c]]);
            ib_push(&bbuf, tmp, bn);
        }
    }

    bool ok1 = !mbuf.oom && sys_write_entire_file("m.csv", mbuf.data, mbuf.len);
    bool ok2 = !bbuf.oom && sys_write_entire_file("b.csv", bbuf.data, bbuf.len);
    sys_free(mbuf.data);
    sys_free(bbuf.data);
    imgdoc_free(&doc);
    return (ok1 && ok2) ? 0 : 1;
}

// ============================================================================
// 26. Top-Level Dispatcher & Entrypoint
// ============================================================================

static int imgtool_run(int argc, char **argv) {
    if (argc < 2) {
        print_help_all();
        return 0;
    }

    const char *cmd = argv[1];
    i32 sub_argc = (i32)(argc - 2);
    char **sub_argv = argv + 2;

    if (img_streq_ci(cmd, "info"))
        return cmd_info(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "diff"))
        return cmd_diff(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "convert"))
        return cmd_convert(sub_argc, sub_argv, false);
    if (img_streq_ci(cmd, "acesfilmic") || img_streq_ci(cmd, "aces-filmic"))
        return cmd_convert(sub_argc, sub_argv, true);
    if (img_streq_ci(cmd, "makesky"))
        return cmd_makesky(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "average") || img_streq_ci(cmd, "avg"))
        return cmd_average(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "assemble"))
        return cmd_assemble(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "bloom"))
        return cmd_bloom(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "falsecolor"))
        return cmd_falsecolor(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "whitebalance"))
        return cmd_whitebalance(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "cat"))
        return cmd_cat(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "error"))
        return cmd_error(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "splitn"))
        return cmd_splitn(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "scalenormalmap") || img_streq_ci(cmd, "scalen"))
        return cmd_scalenormalmap(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "pad"))
        return cmd_pad(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "makeequiarea"))
        return cmd_makeequiarea(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "makeemitters"))
        return cmd_makeemitters(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "noisybit"))
        return cmd_noisybit(sub_argc, sub_argv);
    if (img_streq_ci(cmd, "help") || img_streq_ci(cmd, "-help") ||
        img_streq_ci(cmd, "--help") || img_streq_ci(cmd, "-h"))
        return cmd_help(sub_argc, sub_argv);

    c_eprintf("imgtool: unknown command \"%s\".\n", cmd);
    print_help_all();
    return 1;
}

#ifndef IMGTOOL_AS_LIBRARY
int c_main(int argc, char **argv) {
    int rc = imgtool_run(argc, argv);
    shutdown_parallel_pool();
    return rc;
}
#endif
