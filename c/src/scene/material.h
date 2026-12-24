/*
 * scene/material.h — C23 PbrtBSDF & Complete 13-Material PBRT-v4 System
 *
 * Implements:
 *   - PbrtBSDF (shading Frame + PbrtBxDF world<->local dispatch, Regularize, rho)
 *   - All PBRT-v4 materials in PbrtMaterialStore:
 *       interface (NONE / deprecated "none"), diffuse, diffusetransmission,
 *       conductor, dielectric, thindielectric, coateddiffuse, coatedconductor,
 *       hair, measured, subsurface (preset / diffuse+mfp / sigma_a+sigma_s), mix
 *   - All 19-scene parity fixes from pbrt-ll & pbrt-v4:
 *       * DiffuseTransmission default reflectance=0.25, transmittance=0.25, clamped scale
 *       * Conductor & CoatedConductor reflectance->(eta=1, k=2*sqrt(R)/sqrt(max(1-R,1e-6)))
 *         plus CoatedConductor relative IOR division (ce/=ieta, ck/=ieta)
 *       * Dispersive spectral eta (named e.g. glass-BK7 or PWL) -> hero lambda[0] + TerminateSecondary
 *       * Textured roughness on CoatedDiffuse/CoatedConductor/Conductor/Dielectric/Subsurface
 *         with v4 anisotropic 1e-4 floor when !EffectivelySmooth
 *       * Hair h = -1 + 2*uv.y, sigma_a / color / eumelanin+pheomelanin / default brown (1.3, 0)
 *       * Subsurface cached 100x64 BSSRDFTable, preset (g=0), SubsurfaceFromDiffuse, explicit sigma
 *       * Nested MixMaterial stochastic resolution (v4 MurmurHash64A or remapped u_mix)
 *       * NormalMap (level-0 Bilerp) priority over BumpMap / Displacement
 *       * GBufferFilm AOV albedo evaluation (without mutating caller swl or si)
 *
 * Zero-CRT freestanding C23. Does NOT depend on scene/parser.h.
 */
#ifndef PBRT_SCENE_MATERIAL_H
#define PBRT_SCENE_MATERIAL_H

#include "sys/types.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "core/vecmath.h"
#include "core/transform.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "core/bxdf.h"
#include "core/bssrdf.h"
#include "core/texture.h"

/* ============================================================================
 * 1. PbrtBSDF — Shading Frame + Unified PbrtBxDF (matches v4/src/pbrt/bsdf.h)
 * ============================================================================ */

typedef struct PbrtBSDF {
    Frame    shading_frame;
    PbrtBxDF bxdf;
} PbrtBSDF;

PBRT_INLINE Frame pbrt_bsdf_shading_frame(const SurfaceInteraction *si) {
    return si ? si_shading_frame(si) : frame_identity();
}

PBRT_INLINE PbrtBSDF pbrt_bsdf_init(Frame f, PbrtBxDF bxdf) {
    return (PbrtBSDF){ .shading_frame = f, .bxdf = bxdf };
}

PBRT_INLINE PbrtBSDF pbrt_bsdf_from_si(const SurfaceInteraction *si, PbrtBxDF bxdf) {
    return pbrt_bsdf_init(pbrt_bsdf_shading_frame(si), bxdf);
}

PBRT_INLINE bool pbrt_bsdf_valid(const PbrtBSDF *bsdf) {
    return bsdf && bsdf->bxdf.kind != PBRT_BXDF_KIND_NONE;
}

PBRT_INLINE Vec3f pbrt_bsdf_to_local(const PbrtBSDF *bsdf, Vec3f v) {
    /* Local direction bits seed layered walks. The reference CPU rounds
     * X first on both tangents, Y first on the normal and tangent length. */
    Frame f = bsdf->shading_frame;
    return vec3(cf_fma(v.z, f.x.z, cf_fma(v.y, f.x.y, v.x * f.x.x)),
                cf_fma(v.z, f.y.z, cf_fma(v.y, f.y.y, v.x * f.y.x)),
                cf_fma(v.z, f.z.z, cf_fma(v.x, f.z.x, v.y * f.z.y)));
}

PBRT_INLINE Vec3f pbrt_bsdf_to_local_f_wi(const PbrtBSDF *bsdf, Vec3f v) {
    Frame f = bsdf->shading_frame;
    return vec3(cf_fma(v.z, f.x.z, cf_fma(v.y, f.x.y, v.x * f.x.x)),
                cf_fma(v.z, f.y.z, cf_fma(v.y, f.y.y, v.x * f.y.x)),
                cf_fma(v.z, f.z.z, cf_fma(v.y, f.z.y, v.x * f.z.x)));
}

PBRT_INLINE Vec3f pbrt_bsdf_to_local_pdf_wo(const PbrtBSDF *bsdf, Vec3f v) {
    Frame f = bsdf->shading_frame;
    return vec3(cf_fma(v.z, f.x.z, cf_fma(v.x, f.x.x, v.y * f.x.y)),
                cf_fma(v.z, f.y.z, cf_fma(v.x, f.y.x, v.y * f.y.y)),
                cf_fma(v.z, f.z.z, cf_fma(v.x, f.z.x, v.y * f.z.y)));
}

PBRT_INLINE Vec3f pbrt_bsdf_to_local_pdf_wi(const PbrtBSDF *bsdf, Vec3f v) {
    Frame f = bsdf->shading_frame;
    return vec3(cf_fma(v.z, f.x.z, cf_fma(v.x, f.x.x, v.y * f.x.y)),
                cf_fma(v.z, f.y.z, cf_fma(v.x, f.y.x, v.y * f.y.y)),
                cf_fma(v.z, f.z.z, cf_fma(v.y, f.z.y, v.x * f.z.x)));
}

PBRT_INLINE Vec3f pbrt_bsdf_from_local(const PbrtBSDF *bsdf, Vec3f v) {
    /* Match the CPU FromLocal reduction without changing non-BSDF frames. */
    Frame f = bsdf->shading_frame;
    return vec3(cf_fma(v.z, f.z.x, cf_fma(v.y, f.y.x, v.x * f.x.x)),
                cf_fma(v.z, f.z.y, cf_fma(v.y, f.y.y, v.x * f.x.y)),
                cf_fma(v.z, f.z.z, cf_fma(v.y, f.y.z, v.x * f.x.z)));
}

PBRT_INLINE u32 pbrt_bsdf_flags(const PbrtBSDF *bsdf) {
    if (!bsdf) return PBRT_BXDF_UNSET;
    return pbrt_bxdf_flags(&bsdf->bxdf);
}

PBRT_INLINE bool pbrt_bsdf_is_pure_delta(const PbrtBSDF *bsdf) {
    if (!bsdf) return false;
    return pbrt_bxdf_is_pure_delta(&bsdf->bxdf);
}

PBRT_INLINE void pbrt_bsdf_regularize(PbrtBSDF *bsdf) {
    if (!bsdf) return;
    pbrt_bxdf_regularize(&bsdf->bxdf);
}

PBRT_INLINE SampledSpectrum pbrt_bsdf_f(const PbrtBSDF *bsdf, Vec3f wo_world, Vec3f wi_world,
                                        PbrtTransportMode mode) {
    if (!bsdf || bsdf->bxdf.kind == PBRT_BXDF_KIND_NONE) return spec_zero();
    /* World-space fast path for DiffuseBxDF (1 dot each with shading normal, skips 3-axis to_local) */
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_DIFFUSE) {
        Float cos_o = v3_dot_y_first(wo_world, bsdf->shading_frame.z);
        if (cos_o == PBRT_F(0.0)) return spec_zero();
        Float cos_i = v3_dot_y_first(wi_world, bsdf->shading_frame.z);
        return (cos_o * cos_i > PBRT_F(0.0)) ? (bsdf->bxdf.diffuse.R * PBRT_INV_PI) : spec_zero();
    }
    Vec3f wo = pbrt_bsdf_to_local(bsdf, wo_world);
    if (wo.z == PBRT_F(0.0)) return spec_zero();
    Vec3f wi = pbrt_bsdf_to_local_f_wi(bsdf, wi_world);
    return pbrt_bxdf_f(&bsdf->bxdf, wo, wi, mode);
}

PBRT_INLINE Float pbrt_bsdf_pdf(const PbrtBSDF *bsdf, Vec3f wo_world, Vec3f wi_world,
                              PbrtTransportMode mode, u32 flags) {
    if (!bsdf || bsdf->bxdf.kind == PBRT_BXDF_KIND_NONE) return PBRT_F(0.0);
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_DIFFUSE) {
        if (!(flags & PBRT_RT_REFLECTION)) return PBRT_F(0.0);
        Float cos_o = v3_dot_y_first(wo_world, bsdf->shading_frame.z);
        if (cos_o == PBRT_F(0.0)) return PBRT_F(0.0);
        Float cos_i = v3_dot_y_first(wi_world, bsdf->shading_frame.z);
        return (cos_o * cos_i > PBRT_F(0.0)) ? (cf_fabs(cos_i) * PBRT_INV_PI) : PBRT_F(0.0);
    }
    Vec3f wo = pbrt_bsdf_to_local_pdf_wo(bsdf, wo_world);
    if (wo.z == PBRT_F(0.0)) return PBRT_F(0.0);
    Vec3f wi = pbrt_bsdf_to_local_pdf_wi(bsdf, wi_world);
    return pbrt_bxdf_pdf(&bsdf->bxdf, wo, wi, mode, flags);
}

PBRT_INLINE SampledSpectrum pbrt_bsdf_f_and_pdf(const PbrtBSDF *bsdf, Vec3f wo_world, Vec3f wi_world,
                                                PbrtTransportMode mode, u32 flags, Float *out_pdf) {
    if (!bsdf || bsdf->bxdf.kind == PBRT_BXDF_KIND_NONE) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_DIFFUSE) {
        Float cos_o = v3_dot_y_first(wo_world, bsdf->shading_frame.z);
        if (cos_o == PBRT_F(0.0)) {
            if (out_pdf) *out_pdf = PBRT_F(0.0);
            return spec_zero();
        }
        Float cos_i = v3_dot_y_first(wi_world, bsdf->shading_frame.z);
        if (cos_o * cos_i > PBRT_F(0.0)) {
            if (out_pdf)
                *out_pdf = (flags & PBRT_RT_REFLECTION) ? (cf_fabs(cos_i) * PBRT_INV_PI) : PBRT_F(0.0);
            return bsdf->bxdf.diffuse.R * PBRT_INV_PI;
        }
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_COATED_DIFFUSE ||
        bsdf->bxdf.kind == PBRT_BXDF_KIND_COATED_CONDUCTOR) {
        Vec3f wo = pbrt_bsdf_to_local(bsdf, wo_world);
        Vec3f wi_f = pbrt_bsdf_to_local_f_wi(bsdf, wi_world);
        if (out_pdf) {
            Vec3f wo_p = pbrt_bsdf_to_local_pdf_wo(bsdf, wo_world);
            Vec3f wi_p = pbrt_bsdf_to_local_pdf_wi(bsdf, wi_world);
            *out_pdf = (wo_p.z == PBRT_F(0.0)) ? PBRT_F(0.0) : pbrt_bxdf_pdf(&bsdf->bxdf, wo_p, wi_p, mode, flags);
        }
        if (wo.z == PBRT_F(0.0)) return spec_zero();
        return pbrt_bxdf_f(&bsdf->bxdf, wo, wi_f, mode);
    }
    Vec3f wo = pbrt_bsdf_to_local(bsdf, wo_world);
    if (wo.z == PBRT_F(0.0)) {
        if (out_pdf) *out_pdf = PBRT_F(0.0);
        return spec_zero();
    }
    Vec3f wi = pbrt_bsdf_to_local_f_wi(bsdf, wi_world);
    return pbrt_bxdf_f_and_pdf(&bsdf->bxdf, wo, wi, mode, flags, out_pdf);
}

PBRT_INLINE BSDFSample pbrt_bsdf_sample_f(const PbrtBSDF *bsdf, Vec3f wo_world,
                                          Float uc, Vec2f u,
                                          PbrtTransportMode mode, u32 flags,
                                          SampledWavelengths *swl) {
    BSDFSample invalid = { .eta = PBRT_F(1.0), .valid = false };
    if (!bsdf || bsdf->bxdf.kind == PBRT_BXDF_KIND_NONE) return invalid;
    Vec3f wo = pbrt_bsdf_to_local(bsdf, wo_world);
    if (wo.z == PBRT_F(0.0) || (pbrt_bxdf_flags(&bsdf->bxdf) & flags) == 0u)
        return invalid;
    BSDFSample bs = pbrt_bxdf_sample_f_swl(&bsdf->bxdf, wo, uc, u, mode, flags, swl);
    if (!bs.valid || !spec_any_nonzero(bs.f) || bs.pdf <= PBRT_F(0.0) || bs.wi.z == PBRT_F(0.0))
        return invalid;
    bs.wi = pbrt_bsdf_from_local(bsdf, bs.wi);
    return bs;
}

/* Hemispherical-directional reflectance estimate (exact pbrt-v4 BSDF::rho) */
PBRT_INLINE SampledSpectrum pbrt_bsdf_rho(const PbrtBSDF *bsdf, Vec3f wo_world,
                                          const Float *uc, const Vec2f *u, i32 n_samples) {
    if (!bsdf || bsdf->bxdf.kind == PBRT_BXDF_KIND_NONE || n_samples <= 0)
        return spec_zero();
    Vec3f wo = pbrt_bsdf_to_local(bsdf, wo_world);
    if (wo.z == PBRT_F(0.0)) return spec_zero();
    SampledSpectrum r = spec_zero();
    for (i32 i = 0; i < n_samples; ++i) {
        BSDFSample bs = pbrt_bxdf_sample_f(&bsdf->bxdf, wo, uc[i], u[i],
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
        if (bs.valid && bs.pdf > PBRT_F(0.0)) {
            r = r + bs.f * (pbrt_abs_cos_theta(bs.wi) / bs.pdf);
        }
    }
    return r * (PBRT_F(1.0) / (Float)n_samples);
}

/* ============================================================================
 * 2. Unified Tagged PbrtMaterial & PbrtMaterialStore
 * ============================================================================ */

typedef enum PbrtMaterialKind : u8 {
    PBRT_MAT_NONE = 0,                 /* "interface" (and deprecated "none" / "") */
    PBRT_MAT_DIFFUSE = 1,              /* "diffuse" */
    PBRT_MAT_DIFFUSE_TRANSMISSION = 2, /* "diffusetransmission" */
    PBRT_MAT_CONDUCTOR = 3,            /* "conductor" */
    PBRT_MAT_DIELECTRIC = 4,           /* "dielectric" */
    PBRT_MAT_THIN_DIELECTRIC = 5,      /* "thindielectric" */
    PBRT_MAT_COATED_DIFFUSE = 6,       /* "coateddiffuse" */
    PBRT_MAT_COATED_CONDUCTOR = 7,     /* "coatedconductor" */
    PBRT_MAT_HAIR = 8,                 /* "hair" */
    PBRT_MAT_MEASURED = 9,             /* "measured" */
    PBRT_MAT_SUBSURFACE = 10,          /* "subsurface" */
    PBRT_MAT_MIX = 11                  /* "mix" */
} PbrtMaterialKind;

typedef enum PbrtSubsurfaceMode : u8 {
    PBRT_SSS_SIGMA = 0,   /* explicit sigma_a_tex + sigma_s_tex (or v4 Wholemilk default) */
    PBRT_SSS_DIFFUSE = 1, /* reflectance_tex + mfp_tex -> pbrt_subsurface_from_diffuse */
    PBRT_SSS_PRESET = 2   /* named measured preset (e.g. "Skin1", "Marble", "Wholemilk") */
} PbrtSubsurfaceMode;

typedef struct PbrtMaterial {
    PbrtMaterialKind kind;
    bool             has_subsurface;
    i32              normal_map_id;       /* MIPMap id in PbrtTextureStore, or -1 */
    i32              bump_tex_id;         /* Float tex id in PbrtTextureStore, or -1 */
    i32              displacement_tex_id; /* Float tex id in PbrtTextureStore, or -1 */

    union {
        struct {
            i32 reflectance_tex; /* spectrum tex id, -1 -> constant 0.5 */
        } diffuse;

        struct {
            i32 reflectance_tex;   /* spectrum tex id, -1 -> constant 0.25 */
            i32 transmittance_tex; /* spectrum tex id, -1 -> constant 0.25 */
            Float scale;             /* default 1.0 */
        } diffuse_trans;

        struct {
            i32             eta_tex;         /* spectrum tex id, -1 -> metal-Cu-eta (if reflectance_tex < 0) */
            i32             k_tex;           /* spectrum tex id, -1 -> metal-Cu-k   (if reflectance_tex < 0) */
            i32             reflectance_tex; /* spectrum tex id, -1 if eta/k used */
            i32             uroughness_tex;  /* float tex id, -1 -> 0.0 */
            i32             vroughness_tex;  /* float tex id, -1 -> 0.0 */
            bool            remap_roughness; /* default true */
            bool            baked_tr_valid;
            TrowbridgeReitz baked_tr;
        } conductor;

        struct {
            PbrtSpectrum    eta_spec;        /* constant f32 or dispersive named/pwl spectrum */
            i32             uroughness_tex;  /* float tex id, -1 -> 0.0 */
            i32             vroughness_tex;  /* float tex id, -1 -> 0.0 */
            bool            remap_roughness; /* default true */
            bool            baked_tr_valid;
            TrowbridgeReitz baked_tr;
        } dielectric;

        struct {
            PbrtSpectrum eta_spec; /* constant f32 or dispersive named/pwl spectrum */
        } thin_dielectric;

        struct {
            i32             reflectance_tex; /* spectrum tex id, -1 -> constant 0.5 */
            i32             uroughness_tex;  /* float tex id, -1 -> 0.0 */
            i32             vroughness_tex;  /* float tex id, -1 -> 0.0 */
            bool            remap_roughness; /* default true */
            bool            baked_tr_valid;
            TrowbridgeReitz baked_tr;
            PbrtSpectrum    eta_spec;        /* default constant 1.5 */
            i32             thickness_tex;   /* float tex id, -1 -> 0.01 */
            i32             albedo_tex;      /* spectrum tex id, -1 -> 0.0 */
            i32             g_tex;           /* float tex id, -1 -> 0.0 */
            i32             max_depth;       /* default 10 */
            i32             n_samples;       /* default 1 */
            bool            two_sided;       /* default true */
        } coated_diffuse;

        struct {
            i32             interface_uroughness_tex; /* float tex id, -1 -> 0.0 */
            i32             interface_vroughness_tex; /* float tex id, -1 -> 0.0 */
            PbrtSpectrum    interface_eta_spec;       /* default constant 1.5 */
            i32             conductor_uroughness_tex; /* float tex id, -1 -> 0.0 */
            i32             conductor_vroughness_tex; /* float tex id, -1 -> 0.0 */
            i32             conductor_eta_tex;        /* spectrum tex id, -1 -> Cu */
            i32             conductor_k_tex;          /* spectrum tex id, -1 -> Cu */
            i32             reflectance_tex;          /* spectrum tex id, -1 if eta/k used */
            bool            remap_roughness;          /* default true */
            bool            baked_if_tr_valid;
            bool            baked_cond_tr_valid;
            TrowbridgeReitz baked_if_tr;
            TrowbridgeReitz baked_cond_tr;
            i32             thickness_tex;            /* float tex id, -1 -> 0.01 */
            i32             albedo_tex;               /* spectrum tex id, -1 -> 0.0 */
            i32             g_tex;                    /* float tex id, -1 -> 0.0 */
            i32             max_depth;                /* default 10 */
            i32             n_samples;                /* default 1 */
            bool            two_sided;                /* default true */
        } coated_conductor;

        struct {
            i32            sigma_a_tex;     /* spectrum tex id, -1 if unset */
            i32            color_tex;       /* spectrum tex id, -1 if unset ("color" or "reflectance") */
            i32            eumelanin_tex;   /* float tex id, -1 if unset */
            i32            pheomelanin_tex; /* float tex id, -1 if unset */
            i32            eta_tex;         /* float tex id, -1 -> 1.55 */
            i32            beta_m_tex;      /* float tex id, -1 -> 0.3 */
            i32            beta_n_tex;      /* float tex id, -1 -> 0.3 */
            i32            alpha_tex;       /* float tex id, -1 -> 2.0 (degrees) */
            bool           baked_params_valid;
            bool           baked_sigma_a_valid;
            Float            baked_eta;
            Float            baked_bm;
            Float            baked_bn;
            Float            baked_alpha;
            RGBSigmoidPoly baked_sigma_a_poly;
            Float            baked_sigma_a_scale;
        } hair;

        struct {
            MeasuredBxDFData *data;
            bool              owns_data;
        } measured;

        struct {
            PbrtSubsurfaceMode mode;
            Float                eta;             /* default 1.33 */
            Float                g;               /* default 0.0 (enforced 0.0 for preset) */
            Float                scale;           /* default 1.0 */
            i32                uroughness_tex;  /* float tex id, -1 -> 0.0 */
            i32                vroughness_tex;  /* float tex id, -1 -> 0.0 */
            bool               remap_roughness; /* default true */
            bool               baked_tr_valid;
            TrowbridgeReitz    baked_tr;
            const BSSRDFTable *table;           /* cached via pbrt_bssrdf_table_get(g, eta) */
            char               preset_name[64]; /* PBRT_SSS_PRESET */
            i32                reflectance_tex; /* PBRT_SSS_DIFFUSE: spectrum tex id */
            i32                mfp_tex;         /* PBRT_SSS_DIFFUSE: spectrum tex id (-1 -> 1.0) */
            i32                sigma_a_tex;     /* PBRT_SSS_SIGMA: spectrum tex id (-1 -> default) */
            i32                sigma_s_tex;     /* PBRT_SSS_SIGMA: spectrum tex id (-1 -> default) */
        } subsurface;

        struct {
            i32 mat_id[2];
            i32 amount_tex; /* float tex id, -1 -> constant 0.5 */
        } mix;
    };
} PbrtMaterial;

typedef struct PbrtMaterialStore {
    PbrtMaterial *materials;
    i32           n_materials;
    i32           cap_materials;
    u32           render_seed;  /* Independent of the camera sampler seed. */
} PbrtMaterialStore;

/* Store lifecycle */
void pbrt_mat_store_init(PbrtMaterialStore *store);
void pbrt_mat_store_destroy(PbrtMaterialStore *store);
/* Pre-bake constant TrowbridgeReitz roughnesses & Hair melanin RGBSigmoidPoly once before render */
void pbrt_mat_store_bake(PbrtMaterialStore *store, const PbrtTextureStore *tex_store);

const PbrtMaterial *pbrt_mat_store_get(const PbrtMaterialStore *store, i32 mat_id);
PbrtMaterial       *pbrt_mat_store_get_mut(PbrtMaterialStore *store, i32 mat_id);
i32                 pbrt_mat_store_add(PbrtMaterialStore *store, PbrtMaterial mat);

/* Helpers */
PbrtMaterial pbrt_mat_default(PbrtMaterialKind kind);
void         pbrt_mat_set_maps(PbrtMaterialStore *store, i32 mat_id,
                               i32 normal_map_id, i32 bump_tex_id, i32 displacement_tex_id);
bool         pbrt_material_kind_from_name(const char *name, PbrtMaterialKind *out_kind);

/* Material registration constructors (return mat_id >= 0) */
i32 pbrt_mat_add_interface(PbrtMaterialStore *s);
i32 pbrt_mat_add_diffuse(PbrtMaterialStore *s, i32 reflectance_tex);
i32 pbrt_mat_add_diffuse_transmission(PbrtMaterialStore *s, i32 reflectance_tex,
                                      i32 transmittance_tex, Float scale);
i32 pbrt_mat_add_conductor(PbrtMaterialStore *s, i32 eta_tex, i32 k_tex, i32 reflectance_tex,
                           i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness);
i32 pbrt_mat_add_dielectric(PbrtMaterialStore *s, PbrtSpectrum eta_spec,
                            i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness);
i32 pbrt_mat_add_thin_dielectric(PbrtMaterialStore *s, PbrtSpectrum eta_spec);
i32 pbrt_mat_add_coated_diffuse(PbrtMaterialStore *s, i32 reflectance_tex,
                                i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness,
                                PbrtSpectrum eta_spec, i32 thickness_tex, i32 albedo_tex,
                                i32 g_tex, i32 max_depth, i32 n_samples, bool two_sided);
i32 pbrt_mat_add_coated_conductor(PbrtMaterialStore *s,
                                  i32 interface_uroughness_tex, i32 interface_vroughness_tex,
                                  PbrtSpectrum interface_eta_spec,
                                  i32 conductor_uroughness_tex, i32 conductor_vroughness_tex,
                                  i32 conductor_eta_tex, i32 conductor_k_tex, i32 reflectance_tex,
                                  bool remap_roughness, i32 thickness_tex, i32 albedo_tex,
                                  i32 g_tex, i32 max_depth, i32 n_samples, bool two_sided);
i32 pbrt_mat_add_hair(PbrtMaterialStore *s, i32 sigma_a_tex, i32 color_tex,
                      i32 eumelanin_tex, i32 pheomelanin_tex,
                      i32 eta_tex, i32 beta_m_tex, i32 beta_n_tex, i32 alpha_tex);
i32 pbrt_mat_add_measured(PbrtMaterialStore *s, MeasuredBxDFData *data, bool owns_data);
i32 pbrt_mat_add_subsurface_preset(PbrtMaterialStore *s, const char *preset_name,
                                   Float scale, Float eta,
                                   i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness);
i32 pbrt_mat_add_subsurface_diffuse(PbrtMaterialStore *s, i32 reflectance_tex, i32 mfp_tex,
                                    Float scale, Float g, Float eta,
                                    i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness);
i32 pbrt_mat_add_subsurface_sigma(PbrtMaterialStore *s, i32 sigma_a_tex, i32 sigma_s_tex,
                                  Float scale, Float g, Float eta,
                                  i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness);
i32 pbrt_mat_add_mix(PbrtMaterialStore *s, i32 mat0, i32 mat1, i32 amount_tex);

/* ============================================================================
 * 3. Material Evaluation, Mix Resolution, Bump/Normal & AOV Albedo
 * ============================================================================ */

/* v4 HashFloat(p, wo, mat0, mat1) with stable 64-bit material identities. */
Float pbrt_material_mix_hash(Vec3f p, Vec3f wo, i32 mat0, i32 mat1);

/*
 * Recursively resolves nested MixMaterials to a concrete material id.
 * - If u_mix >= 0.0f (in [0, 1)), uses conditional-probability remapping across nested mixes
 *   so a single uniform sample yields exact independent weights at every depth.
 * - If u_mix < 0.0f (e.g. -1.0f), uses exact pbrt-v4 HashFloat(p, wo, m0, m1) at each node.
 */
i32 pbrt_material_resolve_mix(const PbrtMaterialStore *store,
                              const PbrtTextureStore *tex_store,
                              i32 mat_id,
                              const SurfaceInteraction *si,
                              Float u_mix);

/* Applies normal_map_id (level-0 Bilerp) if >= 0, else bump_tex_id (or displacement_tex_id) if >= 0 */
void pbrt_material_apply_bump_or_normal(const PbrtMaterialStore *store,
                                        const PbrtTextureStore *tex_store,
                                        i32 mat_id,
                                        SurfaceInteraction *si);

/* Evaluates TabulatedBSSRDF for a resolved PBRT_MAT_SUBSURFACE material (returns false otherwise) */
bool pbrt_material_get_bssrdf(const PbrtMaterialStore *store,
                              const PbrtTextureStore *tex_store,
                              i32 mat_id,
                              const SurfaceInteraction *si,
                              const SampledWavelengths *swl,
                              TabulatedBSSRDF *out_bssrdf);

/*
 * Full surface material evaluation:
 *   1. Resolves nested MixMaterial -> updates si->material_id
 *   2. Returns false immediately for PBRT_MAT_NONE ("interface")
 *   3. Applies NormalMap or BumpMap/Displacement to si->shading
 *   4. Evaluates exact PbrtBSDF (and optional TabulatedBSSRDF if Subsurface)
 *   5. Terminates secondary wavelengths on dispersive dielectric/thin/coated materials
 */
bool pbrt_material_eval_bsdf(const PbrtMaterialStore *store,
                             const PbrtTextureStore *tex_store,
                             i32 mat_id,
                             SurfaceInteraction *si,
                             SampledWavelengths *swl,
                             bool allow_multiple_lobes,
                             Float u_mix,
                             PbrtBSDF *out_bsdf,
                             TabulatedBSSRDF *out_bssrdf,
                             bool *out_has_bssrdf);

bool pbrt_material_is_transparent(const PbrtMaterialStore *store, i32 mat_id);
bool pbrt_material_has_subsurface(const PbrtMaterialStore *store, i32 mat_id);

/* Evaluates surface albedo for GBufferFilm AOV (does NOT mutate si or swl) */
SampledSpectrum pbrt_material_eval_albedo(const PbrtMaterialStore *store,
                                          const PbrtTextureStore *tex_store,
                                          i32 mat_id,
                                          const SurfaceInteraction *si,
                                          const SampledWavelengths *swl);

#endif /* PBRT_SCENE_MATERIAL_H */
