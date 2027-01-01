/*
 * scene/scene.h — Zero-CRT C23 Runtime PbrtScene Contract, Builder & Integrator Queries
 *
 * Clean runtime contract shared by ALL Phase 5 CPU integrators (VolPath, Path, BDPT,
 * LightPath, MLT, SPPM, AO, SimplePath, SimpleVolPath, RandomWalk) and Wavefront.
 */
#ifndef PBRT_SCENE_SCENE_H
#define PBRT_SCENE_SCENE_H

#include "codec/codec.h"
#include "core/bssrdf.h"
#include "core/bxdf.h"
#include "core/film_camera.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "core/texture.h"
#include "core/transform.h"
#include "core/vecmath.h"
#include "geo/bvh.h"
#include "geo/lights.h"
#include "geo/media.h"
#include "geo/shapes.h"
#include "scene/material.h"
/*
 * Both core/texture.h and scene/parser.h define PbrtSpectrumKind / PBRT_SPEC_BLACKBODY /
 * PBRT_SPEC_NAMED (different enums, both underlying u8). Namespace parser.h's enum here so
 * scene.h includes cleanly alongside core/texture.h without modifying either upstream header.
 */
#define PbrtSpectrumKind    PbrtParsedSpecKind
#define PBRT_SPEC_BLACKBODY PBRT_PSPEC_BLACKBODY
#define PBRT_SPEC_NAMED     PBRT_PSPEC_NAMED
#include "scene/parser.h"
#undef PBRT_SPEC_NAMED
#undef PBRT_SPEC_BLACKBODY
#undef PbrtSpectrumKind
#include "sys/types.h"

/* ============================================================================
 * 1. Integrator Configuration & Scene Build Options
 * ============================================================================ */

typedef enum PbrtIntegratorKind : u8 {
    PBRT_INTEGRATOR_VOLPATH        = 0, /* DEFAULT (matches pbrt-v4) */
    PBRT_INTEGRATOR_PATH           = 1,
    PBRT_INTEGRATOR_BDPT           = 2,
    PBRT_INTEGRATOR_LIGHTPATH      = 3,
    PBRT_INTEGRATOR_MLT            = 4,
    PBRT_INTEGRATOR_SPPM           = 5,
    PBRT_INTEGRATOR_AO             = 6,
    PBRT_INTEGRATOR_SIMPLE_PATH    = 7,
    PBRT_INTEGRATOR_SIMPLE_VOLPATH = 8,
    PBRT_INTEGRATOR_RANDOM_WALK    = 9,
    PBRT_INTEGRATOR_FUNCTION       = 10,
} PbrtIntegratorKind;

typedef enum PbrtFunctionKind : u8 {
    PBRT_FUNCTION_STEP,
    PBRT_FUNCTION_DIAGONAL,
    PBRT_FUNCTION_DISK,
    PBRT_FUNCTION_CHECKERBOARD,
    PBRT_FUNCTION_ROTATED_CHECKERBOARD,
    PBRT_FUNCTION_GAUSSIAN,
} PbrtFunctionKind;

typedef struct PbrtIntegratorConfig {
    PbrtIntegratorKind   kind;                 /* default PBRT_INTEGRATOR_VOLPATH */
    i32                  max_depth;            /* default 5 */
    bool                 regularize;           /* default false */
    PbrtLightSamplerKind light_sampler_kind;   /* default PBRT_LSAMPLER_BVH */
    bool                 cos_sample;           /* AO: default true */
    Float                  max_distance;         /* AO: default PBRT_INF */
    bool                 visualize_strategies; /* BDPT: default false */
    bool                 visualize_weights;    /* BDPT: default false */
    i32                  chains;               /* MLT: default 1000 */
    i32                  mutations_per_pixel;  /* MLT: default 100 */
    Float                  sigma;                /* MLT: default 0.01f */
    Float                  large_step_prob;      /* MLT: default 0.3f */
    i32                  bootstrap_samples;    /* MLT: default 100000 */
    i32                  photons_per_iter;     /* SPPM: default -1 (auto = n_pixels) */
    Float                  radius;               /* SPPM: default 1.0f */
    i32                  seed;                 /* default 0 */
    bool                 sample_lights;        /* SimplePath: default true */
    bool                 sample_bsdf;          /* SimplePath: default true */
    PbrtFunctionKind     function_kind;
    bool                 function_skip_bad;
    char                *function_output;      /* independent of Film filename */
    char                *function_image;
} PbrtIntegratorConfig;

typedef enum PbrtRenderCoordSys : u8 {
    PBRT_RENDER_CS_CAMERA_WORLD = 0,
    PBRT_RENDER_CS_WORLD        = 1,
    PBRT_RENDER_CS_CAMERA       = 2,
} PbrtRenderCoordSys;

typedef struct PbrtSceneOptions {
    i32                spp_override;              /* <= 0 means use scene */
    bool               has_crop_window;
    Bounds2f           crop_window;
    bool               has_pixel_bounds;
    Bounds2i           pixel_bounds;
    const char        *outfile_override;
    i32                seed;
    PbrtRenderCoordSys render_coord_sys;
    bool               disable_pixel_jitter;
    bool               disable_wavelength_jitter;
    bool               disable_texture_filtering;
    bool               disable_image_textures;
    bool               force_diffuse;
    bool               use_wavefront;
    i32                n_threads;                 /* <= 0 means auto */
    bool               quick_render;
    bool               quiet;
    Float                displacement_edge_scale;   /* <= 0 means 1.0f */
    bool               compact_meshes;            /* render-only: eligible tri_meshes[i]->p may be null */
} PbrtSceneOptions;

PbrtSceneOptions pbrt_scene_options_default(void);

/* ============================================================================
 * 2. Runtime PbrtScene Container
 * ============================================================================ */

typedef struct PbrtScene {
    PbrtFilm                film;
    PbrtCamera              camera;
    PbrtSampler             sampler;
    PbrtTextureStore        textures;
    PbrtMaterialStore       materials;
    PbrtMediumStore         media;

    PbrtBVH                *bvh;
    PbrtBVH               **blas_list;
    i32                     n_blas;
    PbrtTriangleMesh      **tri_meshes;
    i32                     n_tri_meshes;
    PbrtBilinearPatchMesh **blp_meshes;
    i32                     n_blp_meshes;

    PbrtLight              *lights;
    i32                     n_lights;
    i32                    *infinite_lights;
    i32                     n_infinite_lights;
    PbrtLightSampler        light_sampler;

    Bounds3f                bounds;
    const RGBColorSpace    *color_space;
    PbrtIntegratorConfig    integrator;
    Transform               render_from_world;
    Transform               world_from_render;

    /* Output path & resolved runtime flags */
    char                   *out_filename;
    bool                    disable_pixel_jitter;
    bool                    disable_wavelength_jitter;
    bool                    disable_texture_filtering;
    bool                    force_diffuse;
    bool                    use_wavefront;
    bool                    has_option_seed;
    bool                    has_sampler_seed;

    /* Shared asset storage owned by scene & freed in pbrt_scene_destroy */
    CImage                 *owned_light_images;
    i32                     n_owned_light_images;
    CNanoVdbGrid          **owned_nvdb_grids;
    i32                     n_owned_nvdb_grids;

    /* Timing & count stats */
    f64                     parse_time_sec;
    f64                     build_time_sec;
    f64                     bvh_time_sec;
    i64                     n_shapes;
    i64                     n_instances;
} PbrtScene;

/* Runtime overrides may vary between renders of a parsed scene. Explicit
 * scene seeds, including zero, take precedence over the CLI default. */
PBRT_INLINE i32 pbrt_scene_render_seed(const PbrtScene *scene, const PbrtSceneOptions *opts) {
    if (!scene->has_option_seed && opts && opts->seed != 0) return opts->seed;
    return (i32)scene->materials.render_seed;
}

PBRT_INLINE i32 pbrt_scene_sampler_seed(const PbrtScene *scene, const PbrtSceneOptions *opts) {
    if (!scene->has_sampler_seed && !scene->has_option_seed && opts && opts->seed != 0)
        return opts->seed;
    return scene->sampler.seed;
}

PBRT_INLINE i32 pbrt_scene_render_spp(const PbrtScene *scene, const PbrtSceneOptions *opts) {
    i32 requested = opts && opts->spp_override > 0 ? opts->spp_override : scene->sampler.spp;
    return pbrt_sampler_sample_count(scene->sampler.kind, requested, opts && opts->quick_render);
}

/* The parsed MLT count already includes quick mode unless replaced at render time. */
PBRT_INLINE i32 pbrt_scene_mlt_mutations(const PbrtScene *scene, const PbrtSceneOptions *opts) {
    if (opts && opts->spp_override > 0)
        return opts->quick_render ? i32_max(1, opts->spp_override / 16) : opts->spp_override;
    return scene->integrator.mutations_per_pixel > 0 ? scene->integrator.mutations_per_pixel : 100;
}

/* ============================================================================
 * 3. Scene Lifecycle & Integrator Query Helpers
 * ============================================================================ */

bool pbrt_scene_build_file(const char *path, const PbrtSceneOptions *opts,
                           PbrtScene *out_scene, PbrtParseError *out_err);

bool pbrt_scene_build_string(const char *src, usize len, const char *filename,
                             const PbrtSceneOptions *opts,
                             PbrtScene *out_scene, PbrtParseError *out_err);

void pbrt_scene_destroy(PbrtScene *scene);

/* Closest-hit ray intersection with stochastic alpha mask support. */
bool pbrt_scene_intersect(const PbrtScene *s, Ray ray, Float t_max, Float alpha_u,
                          SurfaceInteraction *out_si, Float *out_t_hit);

/* Any-hit shadow ray intersection with stochastic alpha mask support. */
bool pbrt_scene_intersect_p(const PbrtScene *s, Ray ray, Float t_max, Float alpha_u);

/*
 * Ray intersection through transparent "interface" boundaries and participating media:
 * skips PBRT_MAT_NONE ("interface") surfaces, tracks inside/outside medium transitions,
 * and accumulates ratio-tracking transmittance in *out_tr.
 */
bool pbrt_scene_intersect_tr(const PbrtScene *s, Ray ray, Float t_max,
                             const SampledWavelengths *swl, PbrtRNG *rng, Float alpha_u,
                             SurfaceInteraction *out_si, Float *out_t_hit,
                             SampledSpectrum *out_tr);

/*
 * Shadow-ray visibility & transmittance between (p0, err0, n0, med0) and (p1, err1, n1):
 * returns 0 if an opaque surface occludes the segment, otherwise ratio-tracking
 * transmittance across all transparent interfaces and participating media along the segment.
 */
SampledSpectrum pbrt_scene_tr_visibility(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 med0,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         PbrtRNG *rng, Float alpha_u);

// BDPT and MLT draw a seed lazily on the first non-occluded medium segment.
SampledSpectrum pbrt_scene_tr_visibility_sampled(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 med0,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         Float (*get_1d)(void *), void *ctx, Float alpha_u);

// A surface connection can cross to either side of its initial interface.
SampledSpectrum pbrt_scene_tr_visibility_boundary(const PbrtScene *s,
                                         Vec3f p0, Vec3f err0, Vec3f n0, i32 inside, i32 outside,
                                         Vec3f p1, Vec3f err1, Vec3f n1,
                                         Float time, const SampledWavelengths *swl,
                                         Float (*get_1d)(void *), void *ctx, Float alpha_u);

/*
 * Evaluates surface BSDF (and optional TabulatedBSSRDF for SubsurfaceMaterial),
 * resolving MixMaterial and applying NormalMap/BumpMap/Displacement. The
 * integrator applies --force-diffuse with its own sampler after evaluation.
 */
bool pbrt_scene_eval_bsdf(const PbrtScene *s, SurfaceInteraction *si,
                          SampledWavelengths *swl, bool allow_multi, Float u_mix,
                          PbrtBSDF *out_bsdf, TabulatedBSSRDF *out_bssrdf,
                          bool *out_has_bssrdf);

/* Skip null interfaces without advancing the sampler. */
PBRT_INLINE bool pbrt_scene_sampled_bsdf(const PbrtScene *scene, SurfaceInteraction *si,
                                        SampledWavelengths *swl, PbrtSampler *sampler,
                                        PbrtBSDF *bsdf, bool *has_bssrdf) {
    if (!pbrt_scene_eval_bsdf(scene, si, swl, true, -PBRT_F(1.0), bsdf, nullptr, has_bssrdf))
        return false;
    if (scene->force_diffuse) {
        Float uc = pbrt_sampler_get_1d(sampler);
        Vec2f u = pbrt_sampler_get_2d(sampler);
        pbrt_bsdf_force_diffuse(bsdf, si->wo, uc, u);
        if (has_bssrdf) *has_bssrdf = false;
    }
    return true;
}

/* Subsurface BSSRDF probe-ray sampling via scene BVH. */
bool pbrt_scene_sample_bssrdf_sp(const PbrtScene *s, i32 material_id,
                                 const TabulatedBSSRDF *bssrdf, Float time,
                                 Float u1, Vec2f u2, PbrtSampler *sampler, BSSRDFSample *out_sample);

#endif /* PBRT_SCENE_SCENE_H */
