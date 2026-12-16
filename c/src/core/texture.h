/*
 * core/texture.h — C23 PbrtSpectrum, Perlin/FBm Noise, MIPMap (EWA/Trilinear/Bilinear/Point),
 * Texture Coordinate Mappings, Unified PbrtTextureStore (13 Float + 13 Spectrum Textures),
 * BumpMap (ray-diff du/dv) & Level-0 NormalMap.
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_CORE_TEXTURE_H
#define PBRT_CORE_TEXTURE_H

#include "codec/codec.h"
#include "core/spectrum.h"
#include "core/transform.h"
#include "core/vecmath.h"

/* ============================================================================
 * 1. Reusable PbrtSpectrum Descriptor (for Textures, Lights, Media, Scene)
 * ============================================================================ */

typedef enum PbrtSpectrumKind : u8 {
    PBRT_SPEC_CONSTANT = 0,
    PBRT_SPEC_RGB_ALBEDO = 1,
    PBRT_SPEC_RGB_UNBOUNDED = 2,
    PBRT_SPEC_RGB_ILLUMINANT = 3,
    PBRT_SPEC_BLACKBODY = 4,
    PBRT_SPEC_NAMED = 5,
    PBRT_SPEC_PIECEWISE_LINEAR = 6
} PbrtSpectrumKind;

typedef struct PbrtSpectrum {
    PbrtSpectrumKind kind;
    bool             baked_valid;
    f32              scale;
    union {
        f32 constant;
        struct {
            Vec3f            rgb;
            PbrtColorSpaceId cs_id;
            RGBSigmoidPoly   poly;
            f32              rgb_scale;
        } rgb;
        struct {
            f32  temperature;
            bool normalize;
        } blackbody;
        struct {
            i32 id;
        } named;
        struct {
            f32 *pairs;    /* interleaved (lambda_0, val_0, lambda_1, val_1, ...) */
            i32  n_floats; /* 2 * n_pairs */
            bool owns_data;
        } pwl;
    };
} PbrtSpectrum;

PbrtSpectrum    pbrt_spec_constant(f32 c);
PbrtSpectrum    pbrt_spec_rgb_albedo(Vec3f rgb, PbrtColorSpaceId cs_id);
PbrtSpectrum    pbrt_spec_rgb_unbounded(Vec3f rgb, PbrtColorSpaceId cs_id);
PbrtSpectrum    pbrt_spec_rgb_illuminant(Vec3f rgb, PbrtColorSpaceId cs_id);
PbrtSpectrum    pbrt_spec_blackbody(f32 temperature, bool normalize);
PbrtSpectrum    pbrt_spec_named(i32 named_id);
PbrtSpectrum    pbrt_spec_named_by_name(const char *name);
PbrtSpectrum    pbrt_spec_pwl(const f32 *pairs, i32 n_floats, f32 scale, bool copy);
void            pbrt_spectrum_destroy(PbrtSpectrum *spec);

SampledSpectrum pbrt_spectrum_eval(const PbrtSpectrum *spec, const SampledWavelengths *swl);
f32             pbrt_spectrum_eval_lambda(const PbrtSpectrum *spec, f32 lambda_nm);
f32             pbrt_spectrum_max_value(const PbrtSpectrum *spec);

/* ============================================================================
 * 2. Perlin Noise, FBm & Turbulence (Exact pbrt-v4 Permutation Table)
 * ============================================================================ */

f32   pbrt_noise3(Vec3f p);
Vec3f pbrt_dnoise3(Vec3f p);
f32   pbrt_fbm(Vec3f p, Vec3f dpdx, Vec3f dpdy, f32 omega, i32 max_octaves);
f32   pbrt_turbulence(Vec3f p, Vec3f dpdx, Vec3f dpdy, f32 omega, i32 max_octaves);

/* ============================================================================
 * 3. MIPMap (Power-of-2 Lanczos Resampling, EWA / Trilinear / Bilinear / Point)
 * ============================================================================ */

typedef enum PbrtWrapMode : u8 {
    PBRT_WRAP_REPEAT = 0,
    PBRT_WRAP_BLACK = 1,
    PBRT_WRAP_CLAMP = 2,
    PBRT_WRAP_OCTAHEDRAL = 3
} PbrtWrapMode;

typedef enum PbrtFilterMode : u8 {
    PBRT_FILTER_EWA = 0,
    PBRT_FILTER_TRILINEAR = 1,
    PBRT_FILTER_BILINEAR = 2,
    PBRT_FILTER_POINT = 3
} PbrtFilterMode;

typedef struct PbrtMIPMapOptions {
    PbrtFilterMode filter_mode;
    PbrtWrapMode   wrap_x;
    PbrtWrapMode   wrap_y;
    f32            max_anisotropy;
    f32            scale;
    bool           invert;
    CImgEncoding   encoding;
    f32            gamma;
} PbrtMIPMapOptions;

typedef enum PbrtMIPStorage : u8 {
    PBRT_MIP_F32 = 0,
    PBRT_MIP_U8  = 1,
    PBRT_MIP_F16 = 2
} PbrtMIPStorage;

typedef struct PbrtMIPLevel {
    i32  width;
    i32  height;
    u32  mask_x;    /* width - 1 when is_pow2 */
    u32  mask_y;    /* height - 1 when is_pow2 */
    bool is_pow2;
    union {
        f32 *data;      /* PBRT_MIP_F32 interleaved */
        u8  *data_u8;   /* PBRT_MIP_U8 interleaved (4x smaller) */
        u16 *data_f16;  /* PBRT_MIP_F16 interleaved (2x smaller) */
    };
} PbrtMIPLevel;

typedef struct PbrtMIPMap {
    PbrtMIPLevel    *levels;
    i32              n_levels;
    i32              n_channels; /* 1, 2, 3, or 4 */
    i32              orig_width;
    i32              orig_height;
    PbrtMIPStorage   storage;
    PbrtFilterMode   filter_mode;
    PbrtWrapMode     wrap_x;
    PbrtWrapMode     wrap_y;
    PbrtColorSpaceId colorspace;
    f32              max_anisotropy;
    f32              scale;
    bool             invert;
    bool             has_alpha;
    bool             alpha_linear;
    i8               alpha_ch;    /* channel index of linear alpha, or -1 */
    f32              u8_lut[256]; /* 8-bit color decode LUT (sRGB/gamma/linear) */
} PbrtMIPMap;

PbrtMIPMapOptions pbrt_mipmap_options_default(void);
bool pbrt_mipmap_init_from_image(PbrtMIPMap *mm, const CImage *img, PbrtMIPMapOptions opt);
/* Ownership-transfer variant: moves compatible pow2 u8/f32 level-0 buffer out of *img (zero copy). */
bool pbrt_mipmap_init_from_image_consume(PbrtMIPMap *mm, CImage *img, PbrtMIPMapOptions opt);
bool pbrt_mipmap_init_from_file(PbrtMIPMap *mm, const char *path, PbrtMIPMapOptions opt);
void pbrt_mipmap_destroy(PbrtMIPMap *mm);

/* Raw multi-channel lookup (applies scale & invert to RGB/gray, preserves linear alpha in [3]). */
void  pbrt_mipmap_lookup_rgba(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, f32 out[4]);
Vec3f pbrt_mipmap_lookup_rgb(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1);
f32   pbrt_mipmap_lookup_float(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1);
f32   pbrt_mipmap_lookup_channel(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, i32 ch);

/* Alpha mask lookup (channel 3 for RGBA, channel 1 for YA, channel 0 for Y, avg for RGB). */
f32   pbrt_mipmap_lookup_alpha(const PbrtMIPMap *mm, Vec2f st);

/* CRITICAL parity fix: direct level-0 Bilerp lookup (NEVER MIP-blurred) for normal maps! */
Vec3f pbrt_mipmap_lookup_normal(const PbrtMIPMap *mm, Vec2f st);

/* ============================================================================
 * 4. Texture Coordinate Mappings (2D & 3D) and Evaluation Context
 * ============================================================================ */

typedef struct PbrtTexEvalCtx {
    Vec3f p;
    Vec3f dpdx, dpdy;
    Vec3f n;
    Vec2f uv;
    f32   dudx, dvdx, dudy, dvdy;
    i32   face_index;
} PbrtTexEvalCtx;

PBRT_INLINE PbrtTexEvalCtx pbrt_tex_ctx_from_si(const SurfaceInteraction *si) {
    return (PbrtTexEvalCtx){
        .p = si->p,
        .dpdx = si->dpdx,
        .dpdy = si->dpdy,
        .n = si->shading.n,
        .uv = si->uv,
        .dudx = si->dudx,
        .dvdx = si->dvdx,
        .dudy = si->dudy,
        .dvdy = si->dvdy,
        .face_index = si->face_index
    };
}

typedef enum PbrtMapping2DKind : u8 {
    PBRT_MAP2D_UV = 0,
    PBRT_MAP2D_SPHERICAL = 1,
    PBRT_MAP2D_CYLINDRICAL = 2,
    PBRT_MAP2D_PLANAR = 3
} PbrtMapping2DKind;

typedef struct PbrtTexMapping2D {
    PbrtMapping2DKind kind;
    f32               su, sv, du, dv; /* UV mapping */
    Transform         texture_from_render; /* Spherical / Cylindrical */
    Vec3f             vs, vt;         /* Planar */
    f32               ds, dt;         /* Planar */
} PbrtTexMapping2D;

typedef struct PbrtTexMapping3D {
    bool      is_identity;
    Transform texture_from_render;
} PbrtTexMapping3D;

PbrtTexMapping2D pbrt_map2d_uv(f32 su, f32 sv, f32 du, f32 dv);
PbrtTexMapping2D pbrt_map2d_spherical(Transform texture_from_render);
PbrtTexMapping2D pbrt_map2d_cylindrical(Transform texture_from_render);
PbrtTexMapping2D pbrt_map2d_planar(Vec3f vs, Vec3f vt, f32 ds, f32 dt);
PbrtTexMapping3D pbrt_map3d_identity(void);
PbrtTexMapping3D pbrt_map3d_transform(Transform texture_from_render);

void pbrt_map2d_eval(const PbrtTexMapping2D *m, const PbrtTexEvalCtx *ctx,
                     Vec2f *st, Vec2f *dstdx, Vec2f *dstdy);
void pbrt_map3d_eval(const PbrtTexMapping3D *m, const PbrtTexEvalCtx *ctx,
                     Vec3f *p, Vec3f *dpdx, Vec3f *dpdy);

/* ============================================================================
 * 5. Unified PbrtTextureStore (Float & Spectrum Tagged Texture Nodes)
 * ============================================================================ */

typedef enum PbrtTexKind : u8 {
    PBRT_TEX_CONSTANT = 0,
    PBRT_TEX_SCALE = 1,
    PBRT_TEX_MIX = 2,
    PBRT_TEX_DIRECTION_MIX = 3,
    PBRT_TEX_BILERP = 4,
    PBRT_TEX_CHECKERBOARD = 5,
    PBRT_TEX_DOTS = 6,
    PBRT_TEX_FBM = 7,
    PBRT_TEX_WRINKLED = 8,
    PBRT_TEX_WINDY = 9,
    PBRT_TEX_MARBLE = 10,
    PBRT_TEX_IMAGEMAP = 11,
    PBRT_TEX_PTEX = 12
} PbrtTexKind;

typedef enum PbrtRGBSpecType : u8 {
    PBRT_RGB_SPEC_ALBEDO = 0,
    PBRT_RGB_SPEC_UNBOUNDED = 1,
    PBRT_RGB_SPEC_ILLUMINANT = 2
} PbrtRGBSpecType;

typedef enum PbrtTexChannel : i8 {
    PBRT_TEX_CH_AUTO = -1, /* avg RGB or single channel */
    PBRT_TEX_CH_R = 0,
    PBRT_TEX_CH_G = 1,
    PBRT_TEX_CH_B = 2,
    PBRT_TEX_CH_A = 3,
    PBRT_TEX_CH_Y = 4 /* CIE luminance of RGB (or ch 0 if 1-ch) */
} PbrtTexChannel;

typedef enum PbrtCheckerAA : u8 {
    PBRT_CHECKER_AA_NONE = 0,
    PBRT_CHECKER_AA_CLOSED_FORM = 1
} PbrtCheckerAA;

typedef struct PbrtFloatTex {
    PbrtTexKind kind;
    union {
        f32 constant;
        struct {
            i32 tex_a; /* float tex id */
            i32 tex_b; /* float tex id */
        } scale;
        struct {
            i32 tex1;   /* float tex id */
            i32 tex2;   /* float tex id */
            i32 amount; /* float tex id */
        } mix;
        struct {
            i32   tex1; /* float tex id */
            i32   tex2; /* float tex id */
            Vec3f dir;  /* unit direction in render space */
        } dir_mix;
        struct {
            PbrtTexMapping2D map2d;
            f32              v00, v01, v10, v11;
        } bilerp;
        struct {
            bool             is_3d;
            PbrtCheckerAA    aa;
            PbrtTexMapping2D map2d;
            PbrtTexMapping3D map3d;
            i32              tex1; /* float tex id */
            i32              tex2; /* float tex id */
        } checker;
        struct {
            PbrtTexMapping2D map2d;
            i32              inside;  /* float tex id */
            i32              outside; /* float tex id */
        } dots;
        struct {
            PbrtTexMapping3D map3d;
            i32              octaves;
            f32              omega;
        } noise; /* fbm & wrinkled */
        struct {
            PbrtTexMapping3D map3d;
        } windy;
        struct {
            PbrtTexMapping3D map3d;
            i32              octaves;
            f32              omega;
            f32              scale;
            f32              variation;
        } marble;
        struct {
            PbrtTexMapping2D map2d;
            i32              mipmap_id;
            PbrtTexChannel   channel;
            f32              scale;
            bool             invert;
        } imagemap;
        struct {
            i32 ptex_id;
            f32 scale;
        } ptex;
    };
} PbrtFloatTex;

typedef struct PbrtSpecTex {
    PbrtTexKind kind;
    union {
        PbrtSpectrum constant;
        struct {
            i32 scale_float_id; /* float tex id */
            i32 spec_tex_id;    /* spectrum tex id */
        } scale;
        struct {
            i32 tex1;   /* spectrum tex id */
            i32 tex2;   /* spectrum tex id */
            i32 amount; /* float tex id */
        } mix;
        struct {
            i32   tex1; /* spectrum tex id */
            i32   tex2; /* spectrum tex id */
            Vec3f dir;  /* unit direction in render space */
        } dir_mix;
        struct {
            PbrtTexMapping2D map2d;
            i32              t00, t01, t10, t11; /* spectrum tex ids */
        } bilerp;
        struct {
            bool             is_3d;
            PbrtCheckerAA    aa;
            PbrtTexMapping2D map2d;
            PbrtTexMapping3D map3d;
            i32              tex1; /* spectrum tex id */
            i32              tex2; /* spectrum tex id */
        } checker;
        struct {
            PbrtTexMapping2D map2d;
            i32              inside;  /* spectrum tex id */
            i32              outside; /* spectrum tex id */
        } dots;
        struct {
            PbrtTexMapping3D map3d;
            i32              octaves;
            f32              omega;
        } noise; /* fbm & wrinkled */
        struct {
            PbrtTexMapping3D map3d;
        } windy;
        struct {
            PbrtTexMapping3D map3d;
            i32              octaves;
            f32              omega;
            f32              scale;
            f32              variation;
        } marble;
        struct {
            PbrtTexMapping2D map2d;
            i32              mipmap_id;
            PbrtRGBSpecType  spec_type;
            f32              scale;
            bool             invert;
        } imagemap;
        struct {
            i32              ptex_id;
            PbrtRGBSpecType  spec_type;
            PbrtColorSpaceId cs_id;
            f32              scale;
        } ptex;
    };
} PbrtSpecTex;

typedef struct PbrtTextureStore {
    PbrtFloatTex  *float_texs;
    i32            n_float;
    i32            cap_float;

    PbrtSpecTex   *spec_texs;
    i32            n_spec;
    i32            cap_spec;

    PbrtMIPMap    *mipmaps;
    i32            n_mipmaps;
    i32            cap_mipmaps;

    CPtexTexture **ptexs;
    i32            n_ptexs;
    i32            cap_ptexs;
} PbrtTextureStore;

void pbrt_tex_store_init(PbrtTextureStore *store);
void pbrt_tex_store_destroy(PbrtTextureStore *store);

/* Resource registration (store takes ownership and frees on destroy) */
i32 pbrt_tex_store_add_mipmap(PbrtTextureStore *store, PbrtMIPMap mm);
i32 pbrt_tex_store_load_mipmap(PbrtTextureStore *store, const char *path, PbrtMIPMapOptions opt);
i32 pbrt_tex_store_load_ptex(PbrtTextureStore *store, const char *path);
const PbrtMIPMap *pbrt_tex_store_get_mipmap(const PbrtTextureStore *store, i32 mipmap_id);

/* Float texture constructors (return tex_id >= 0) */
i32 pbrt_tex_add_float_constant(PbrtTextureStore *s, f32 val);
i32 pbrt_tex_add_float_scale(PbrtTextureStore *s, i32 tex_a, i32 tex_b);
i32 pbrt_tex_add_float_mix(PbrtTextureStore *s, i32 tex1, i32 tex2, i32 amount_id);
i32 pbrt_tex_add_float_directionmix(PbrtTextureStore *s, i32 tex1, i32 tex2, Vec3f dir);
i32 pbrt_tex_add_float_bilerp(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                              f32 v00, f32 v01, f32 v10, f32 v11);
i32 pbrt_tex_add_float_checkerboard2d(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                                      i32 tex1, i32 tex2, PbrtCheckerAA aa);
i32 pbrt_tex_add_float_checkerboard3d(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                                      i32 tex1, i32 tex2);
i32 pbrt_tex_add_float_dots(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                            i32 inside_id, i32 outside_id);
i32 pbrt_tex_add_float_fbm(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega);
i32 pbrt_tex_add_float_wrinkled(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega);
i32 pbrt_tex_add_float_windy(PbrtTextureStore *s, PbrtTexMapping3D map3d);
i32 pbrt_tex_add_float_marble(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                              i32 octaves, f32 omega, f32 scale, f32 variation);
i32 pbrt_tex_add_float_imagemap(PbrtTextureStore *s, PbrtTexMapping2D map2d, i32 mipmap_id,
                                PbrtTexChannel channel, f32 scale, bool invert);
i32 pbrt_tex_add_float_ptex(PbrtTextureStore *s, i32 ptex_id, f32 scale);

/* Spectrum texture constructors (return tex_id >= 0) */
i32 pbrt_tex_add_spec_constant(PbrtTextureStore *s, PbrtSpectrum spec);
i32 pbrt_tex_add_spec_scale(PbrtTextureStore *s, i32 scale_float_id, i32 spec_tex_id);
i32 pbrt_tex_add_spec_mix(PbrtTextureStore *s, i32 tex1, i32 tex2, i32 amount_float_id);
i32 pbrt_tex_add_spec_directionmix(PbrtTextureStore *s, i32 tex1, i32 tex2, Vec3f dir);
i32 pbrt_tex_add_spec_bilerp(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                             i32 t00, i32 t01, i32 t10, i32 t11);
i32 pbrt_tex_add_spec_checkerboard2d(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                                     i32 tex1, i32 tex2, PbrtCheckerAA aa);
i32 pbrt_tex_add_spec_checkerboard3d(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                                     i32 tex1, i32 tex2);
i32 pbrt_tex_add_spec_dots(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                           i32 inside_id, i32 outside_id);
i32 pbrt_tex_add_spec_fbm(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega);
i32 pbrt_tex_add_spec_wrinkled(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega);
i32 pbrt_tex_add_spec_windy(PbrtTextureStore *s, PbrtTexMapping3D map3d);
i32 pbrt_tex_add_spec_marble(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                             i32 octaves, f32 omega, f32 scale, f32 variation);
i32 pbrt_tex_add_spec_imagemap(PbrtTextureStore *s, PbrtTexMapping2D map2d, i32 mipmap_id,
                               PbrtRGBSpecType spec_type, f32 scale, bool invert);
i32 pbrt_tex_add_spec_ptex(PbrtTextureStore *s, i32 ptex_id, PbrtRGBSpecType spec_type,
                           PbrtColorSpaceId cs_id, f32 scale);

/* Texture evaluation */
f32             pbrt_tex_eval_float(const PbrtTextureStore *store, i32 tex_id,
                                    const PbrtTexEvalCtx *ctx);
SampledSpectrum pbrt_tex_eval_spectrum(const PbrtTextureStore *store, i32 tex_id,
                                       const PbrtTexEvalCtx *ctx,
                                       const SampledWavelengths *swl);

/* Direct Phase 3 BVH alpha-mask callback contract */
typedef f32 (*PbrtAlphaEvalFn)(void *store_ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index);
f32 pbrt_tex_eval_alpha(void *store_ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index);

/* ============================================================================
 * 6. BumpMap (Ray-Differential Finite Difference) & NormalMap (Level-0 Bilerp)
 * ============================================================================ */

void pbrt_bump_map(const PbrtTextureStore *store, i32 bump_tex_id, SurfaceInteraction *si);
void pbrt_normal_map(const PbrtMIPMap *normal_map, SurfaceInteraction *si);

#endif /* PBRT_CORE_TEXTURE_H */
