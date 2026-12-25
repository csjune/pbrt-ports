/*
 * integrators/path.c — P5-A Ray Integrators:
 *   - pbrt_integrate_volpath         (PRIMARY default — 19-scene pbrt-v4/ll parity)
 *   - pbrt_integrate_path            (surface BSDF + Regularize; BSSRDF is VolPath only)
 *   - pbrt_integrate_simple_path     (UniformLightSampler, allow_incomplete_pdf=false)
 *   - pbrt_integrate_simple_volpath  (TerminateSecondary + delta tracking)
 *   - pbrt_integrate_ao              (Ambient occlusion with photometric-normalized illuminant)
 *   - pbrt_integrate_random_walk     (Uniform-sphere random walk)
 *
 * Zero-CRT freestanding C23 matching pbrt-v4 / v4o / pbrt-ll parity (including #535 & #557 fixes).
 */
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Shared Constants, Guards & Geometry/Differential Helpers
 * ============================================================================ */

#define PBRT_TILE_SIZE       16

/* Exact pbrt-v4 16-sample sequences for BSDF::rho() albedo estimation (VisibleSurface) */
static const Float g_uc_rho[16] = {
    PBRT_F(0.75741637), PBRT_F(0.37870818), PBRT_F(0.7083487),  PBRT_F(0.18935409),
    PBRT_F(0.9149363),  PBRT_F(0.35417435), PBRT_F(0.5990858),  PBRT_F(0.09467703),
    PBRT_F(0.8578725),  PBRT_F(0.45746812), PBRT_F(0.686759),   PBRT_F(0.17708716),
    PBRT_F(0.9674518),  PBRT_F(0.2995429),  PBRT_F(0.5083201),  PBRT_F(0.047338516)
};

static const Vec2f g_u_rho[16] = {
    { PBRT_F(0.855985), PBRT_F(0.570367) }, { PBRT_F(0.381823), PBRT_F(0.851844) },
    { PBRT_F(0.285328), PBRT_F(0.764262) }, { PBRT_F(0.733380), PBRT_F(0.114073) },
    { PBRT_F(0.542663), PBRT_F(0.344465) }, { PBRT_F(0.127274), PBRT_F(0.414848) },
    { PBRT_F(0.964700), PBRT_F(0.947162) }, { PBRT_F(0.594089), PBRT_F(0.643463) },
    { PBRT_F(0.095109), PBRT_F(0.170369) }, { PBRT_F(0.825444), PBRT_F(0.263359) },
    { PBRT_F(0.429467), PBRT_F(0.454469) }, { PBRT_F(0.244460), PBRT_F(0.816459) },
    { PBRT_F(0.756135), PBRT_F(0.731258) }, { PBRT_F(0.516165), PBRT_F(0.152852) },
    { PBRT_F(0.180888), PBRT_F(0.214174) }, { PBRT_F(0.898579), PBRT_F(0.503897) }
};

PBRT_INLINE u64 hash_f32(Float v) {
    return pbrt_murmur_hash64a(&v, sizeof(v), 0);
}

PBRT_INLINE u64 hash_vec3(Vec3f v) {
    return pbrt_murmur_hash64a(&v, sizeof(v), 0);
}

PBRT_INLINE bool spec_all_finite(SampledSpectrum s) {
    return cf_isfinite(s[0]) && cf_isfinite(s[1]) &&
           cf_isfinite(s[2]) && cf_isfinite(s[3]);
}

PBRT_INLINE bool spec_is_valid_radiance(SampledSpectrum s) {
    return spec_all_finite(s) && !spec_has_nan(s);
}

/* Exact pbrt-v4 SurfaceInteraction::GetMedium(w) with IsMediumTransition() semantics */
PBRT_INLINE i32 si_get_medium(const SurfaceInteraction *si, Vec3f w, i32 ray_medium_id) {
    if (si->medium_inside != si->medium_outside)
        return (v3_dot_normal(w, si->n) > PBRT_F(0.0)) ? si->medium_outside : si->medium_inside;
    return ray_medium_id;
}

PBRT_INLINE RayDiff ray_diff_from_ray(Ray r) {
    RayDiff rd;
    rd.ray = r;
    rd.has_diffs = false;
    rd.rx_o = vec3_splat(PBRT_F(0.0));
    rd.rx_d = vec3_splat(PBRT_F(0.0));
    rd.ry_o = vec3_splat(PBRT_F(0.0));
    rd.ry_d = vec3_splat(PBRT_F(0.0));
    return rd;
}

/* Exact pbrt-v4 SurfaceInteraction::ComputeDifferentials respecting disableTextureFiltering */
PBRT_INLINE void compute_si_diffs(const PbrtScene *scene, SurfaceInteraction *si,
                                  const RayDiff *rd, i32 spp, bool disable_tex_filt) {
    if (disable_tex_filt) {
        si->dpdx = vec3_splat(PBRT_F(0.0));
        si->dpdy = vec3_splat(PBRT_F(0.0));
        si->dudx = PBRT_F(0.0);
        si->dvdx = PBRT_F(0.0);
        si->dudy = PBRT_F(0.0);
        si->dvdy = PBRT_F(0.0);
        return;
    }
    pbrt_si_compute_differentials(si, rd, &scene->camera, spp);
}

/* Pre-analysis helpers: determine which materials need ray differentials (bit 0) or can
 * propagate specular ray differentials to subsequent hits (bit 1). The depth
 * limit bounds analysis cost only; unknown subtrees need conservative flags. */
static bool path_float_tex_needs_diffs(const PbrtTextureStore *ts, i32 id, i32 depth) {
    if (!ts || id < 0 || id >= ts->n_float) return false;
    if (depth > 16) return true;
    const PbrtFloatTex *t = &ts->float_texs[id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return false;
    case PBRT_TEX_SCALE:
        return path_float_tex_needs_diffs(ts, t->scale.tex_a, depth + 1) ||
               path_float_tex_needs_diffs(ts, t->scale.tex_b, depth + 1);
    case PBRT_TEX_MIX:
        return path_float_tex_needs_diffs(ts, t->mix.tex1, depth + 1) ||
               path_float_tex_needs_diffs(ts, t->mix.tex2, depth + 1) ||
               path_float_tex_needs_diffs(ts, t->mix.amount, depth + 1);
    case PBRT_TEX_DIRECTION_MIX:
        return path_float_tex_needs_diffs(ts, t->dir_mix.tex1, depth + 1) ||
               path_float_tex_needs_diffs(ts, t->dir_mix.tex2, depth + 1);
    default:
        return true;
    }
}

static bool path_spec_tex_needs_diffs(const PbrtTextureStore *ts, i32 id, i32 depth) {
    if (!ts || id < 0 || id >= ts->n_spec) return false;
    if (depth > 16) return true;
    const PbrtSpecTex *t = &ts->spec_texs[id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return false;
    case PBRT_TEX_SCALE:
        return path_float_tex_needs_diffs(ts, t->scale.scale_float_id, depth + 1) ||
               path_spec_tex_needs_diffs(ts, t->scale.spec_tex_id, depth + 1);
    case PBRT_TEX_MIX:
        return path_spec_tex_needs_diffs(ts, t->mix.tex1, depth + 1) ||
               path_spec_tex_needs_diffs(ts, t->mix.tex2, depth + 1) ||
               path_float_tex_needs_diffs(ts, t->mix.amount, depth + 1);
    case PBRT_TEX_DIRECTION_MIX:
        return path_spec_tex_needs_diffs(ts, t->dir_mix.tex1, depth + 1) ||
               path_spec_tex_needs_diffs(ts, t->dir_mix.tex2, depth + 1);
    default:
        return true;
    }
}

static u8 path_material_diff_flags(const PbrtMaterialStore *ms, const PbrtTextureStore *ts,
                                   i32 mat_id, i32 depth) {
    if (!ms || mat_id < 0 || mat_id >= ms->n_materials) return 0u;
    if (depth > 16) return 3u;
    const PbrtMaterial *m = &ms->materials[mat_id];
    if (m->kind == PBRT_MAT_NONE) return 0u;
    if (m->kind == PBRT_MAT_MIX) {
        u8 f = path_float_tex_needs_diffs(ts, m->mix.amount_tex, 0) ? 1u : 0u;
        f |= path_material_diff_flags(ms, ts, m->mix.mat_id[0], depth + 1);
        f |= path_material_diff_flags(ms, ts, m->mix.mat_id[1], depth + 1);
        return f;
    }

    u8 flags = 0u;
    if (m->normal_map_id >= 0 || m->bump_tex_id >= 0 || m->displacement_tex_id >= 0)
        flags |= 1u;

    switch (m->kind) {
    case PBRT_MAT_DIFFUSE:
        if (path_spec_tex_needs_diffs(ts, m->diffuse.reflectance_tex, 0)) flags |= 1u;
        break;
    case PBRT_MAT_DIFFUSE_TRANSMISSION:
        if (path_spec_tex_needs_diffs(ts, m->diffuse_trans.reflectance_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->diffuse_trans.transmittance_tex, 0))
            flags |= 1u;
        break;
    case PBRT_MAT_CONDUCTOR:
        if (path_spec_tex_needs_diffs(ts, m->conductor.eta_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->conductor.k_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->conductor.reflectance_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->conductor.uroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->conductor.vroughness_tex, 0))
            flags |= 1u;
        if (!m->conductor.baked_tr_valid || tr_is_smooth(m->conductor.baked_tr))
            flags |= 2u;
        break;
    case PBRT_MAT_DIELECTRIC:
        if (path_float_tex_needs_diffs(ts, m->dielectric.uroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->dielectric.vroughness_tex, 0))
            flags |= 1u;
        if (!m->dielectric.baked_tr_valid || tr_is_smooth(m->dielectric.baked_tr))
            flags |= 2u;
        break;
    case PBRT_MAT_THIN_DIELECTRIC:
        flags |= 2u;
        break;
    case PBRT_MAT_COATED_DIFFUSE:
        if (path_spec_tex_needs_diffs(ts, m->coated_diffuse.reflectance_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_diffuse.uroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_diffuse.vroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_diffuse.thickness_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->coated_diffuse.albedo_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_diffuse.g_tex, 0))
            flags |= 1u;
        if (!m->coated_diffuse.baked_tr_valid || tr_is_smooth(m->coated_diffuse.baked_tr))
            flags |= 2u;
        break;
    case PBRT_MAT_COATED_CONDUCTOR:
        if (path_float_tex_needs_diffs(ts, m->coated_conductor.interface_uroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_conductor.interface_vroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_conductor.conductor_uroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_conductor.conductor_vroughness_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->coated_conductor.conductor_eta_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->coated_conductor.conductor_k_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->coated_conductor.reflectance_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_conductor.thickness_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->coated_conductor.albedo_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->coated_conductor.g_tex, 0))
            flags |= 1u;
        if (!m->coated_conductor.baked_if_tr_valid || tr_is_smooth(m->coated_conductor.baked_if_tr))
            flags |= 2u;
        break;
    case PBRT_MAT_HAIR:
        if (path_spec_tex_needs_diffs(ts, m->hair.sigma_a_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->hair.color_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->hair.eumelanin_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->hair.pheomelanin_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->hair.eta_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->hair.beta_m_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->hair.beta_n_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->hair.alpha_tex, 0))
            flags |= 1u;
        break;
    case PBRT_MAT_SUBSURFACE:
        if (path_float_tex_needs_diffs(ts, m->subsurface.uroughness_tex, 0) ||
            path_float_tex_needs_diffs(ts, m->subsurface.vroughness_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->subsurface.reflectance_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->subsurface.mfp_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->subsurface.sigma_a_tex, 0) ||
            path_spec_tex_needs_diffs(ts, m->subsurface.sigma_s_tex, 0))
            flags |= 1u;
        if (!m->subsurface.baked_tr_valid || tr_is_smooth(m->subsurface.baked_tr))
            flags |= 2u;
        break;
    default:
        break;
    }
    return flags;
}

u8 pbrt_path_material_diff_flags(const PbrtMaterialStore *ms, const PbrtTextureStore *ts,
                                 i32 mat_id) {
    return path_material_diff_flags(ms, ts, mat_id, 0);
}

/* Exact pbrt-v4 SurfaceInteraction::SkipIntersection */
PBRT_INLINE void si_skip_intersection(const SurfaceInteraction *si, RayDiff *rd, Float t_hit) {
    i32 next_med = si_get_medium(si, rd->ray.d, rd->ray.medium_id);
    rd->ray = pbrt_spawn_ray(si->p, si->p_err, si->n, rd->ray.time, rd->ray.d, next_med);
    if (rd->has_diffs) {
        rd->rx_o = v3_add(rd->rx_o, v3_scale(rd->rx_d, t_hit));
        rd->ry_o = v3_add(rd->ry_o, v3_scale(rd->ry_d, t_hit));
    }
}

static PbrtVisibleSurface eval_visible_surface(const SurfaceInteraction *si, const PbrtBSDF *bsdf) {
    SampledSpectrum albedo;
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_DIFFUSE) {
        albedo = bsdf->bxdf.diffuse.R;
    } else {
        albedo = pbrt_bsdf_rho(bsdf, si->wo, g_uc_rho, g_u_rho, 16);
    }
    return pbrt_visible_surface_from_si(si, albedo);
}

static bool scene_has_transparent(const PbrtScene *scene) {
    if (!scene || scene->materials.n_materials <= 0) return true;
    for (i32 i = 0; i < scene->materials.n_materials; ++i) {
        if (scene->materials.materials[i].kind == PBRT_MAT_NONE)
            return true;
    }
    return false;
}

static void ensure_thread_pool(const PbrtSceneOptions *opts) {
    if (opts && opts->n_threads > 0) {
        if (sys_parallel_nthreads() != opts->n_threads)
            sys_parallel_init(opts->n_threads);
    } else if (sys_parallel_nthreads() <= 1 && sys_num_cpus() > 1) {
        sys_parallel_init(0);
    }
}

/* Build exit SurfaceInteraction & Sw BSDF from a BSSRDFSample */
static void bssrdf_init_exit_si(const SurfaceInteraction *entry_si,
                                const BSSRDFSample *bss,
                                SurfaceInteraction *out_pi,
                                PbrtBSDF *out_sw) {
    memset(out_pi, 0, sizeof(*out_pi));
    out_pi->p = bss->hit.p;
    out_pi->p_err = bss->hit.p_err;
    out_pi->n = bss->hit.n;
    out_pi->dpdu = bss->hit.dpdu;
    out_pi->dpdv = bss->hit.dpdv;
    out_pi->shading.n = bss->hit.ns;
    out_pi->shading.dpdu = bss->hit.dpdus;
    out_pi->shading.dpdv = bss->hit.dpdvs;
    out_pi->time = entry_si->time;
    out_pi->material_id = entry_si->material_id;
    out_pi->area_light_id = -1;
    out_pi->medium_inside = entry_si->medium_inside;
    out_pi->medium_outside = entry_si->medium_outside;

    Vec3f exit_ns = (v3_len_sq(bss->hit.ns) > PBRT_F(1e-12))
                    ? v3_norm(bss->hit.ns)
                    : v3_norm(bss->hit.n);
    out_pi->wo = exit_ns;
    *out_sw = pbrt_bsdf_from_si(out_pi, bss->Sw);
}

/* ============================================================================
 * 2. Shared 16x16 Parallel Tile Driver (Zero Hot-Loop Heap Allocations)
 * ============================================================================ */

typedef struct RayTileCtx RayTileCtx;

typedef SampledSpectrum (*PbrtLiFn)(const PbrtScene *scene,
                                    const RayTileCtx *rctx,
                                    RayDiff rd,
                                    SampledWavelengths *swl,
                                    PbrtSampler *sampler,
                                    PbrtVisibleSurface *visible_surf,
                                    i64 *ray_count);

typedef struct WorkerNvdbCache {
    alignas(64) CNanoVdbAccessor acc_d;
    CNanoVdbAccessor acc_t;
    PbrtBlackbodyCache bb_cache;
} WorkerNvdbCache;

struct RayTileCtx {
    PbrtScene          *scene;
    PbrtSampler        *thread_samplers;
    WorkerNvdbCache    *thread_nvdb;
    PbrtLiFn            li_fn;
    const u8           *mat_needs_diffs;
    i32                 n_mats;
    i32                 spp;
    i32                 max_depth;
    Float                 ray_diff_scale;
    bool                disable_pixel_jitter;
    bool                disable_wavelength_jitter;
    bool                disable_texture_filtering;
    bool                any_mat_needs_diffs;
    bool                use_ray_diffs;
    bool                uses_visible_surface;
    bool                has_transparent;
    bool                has_media;
    bool                regularize;
    /* AO precomputed constants */
    const RGBColorSpace *ao_space;
    Float                 ao_illum_scale;
    bool                ao_cos_sample;
    Float                 ao_max_dist;
    /* SimplePath options */
    bool                sp_sample_lights;
    bool                sp_sample_bsdf;
    /* Aggregated ray counter (updated once per tile) */
    alignas(64) _Atomic i64 total_rays;
};

PBRT_INLINE void maybe_compute_si_diffs(const PbrtScene *scene, const RayTileCtx *rctx,
                                        SurfaceInteraction *si, const RayDiff *rd,
                                        i32 depth, const PbrtVisibleSurface *visible_surf) {
    if (!rctx->use_ray_diffs) {
        si->dpdx = vec3_splat(PBRT_F(0.0));
        si->dpdy = vec3_splat(PBRT_F(0.0));
        si->dudx = PBRT_F(0.0);
        si->dvdx = PBRT_F(0.0);
        si->dudy = PBRT_F(0.0);
        si->dvdy = PBRT_F(0.0);
        return;
    }
    u8 mdf = (si->material_id >= 0 && si->material_id < rctx->n_mats && rctx->mat_needs_diffs)
             ? rctx->mat_needs_diffs[si->material_id]
             : 1u;
    bool need = (depth == 0 && visible_surf != nullptr) ||
                ((mdf & 1u) != 0u) ||
                (rd->has_diffs && ((mdf & 2u) != 0u) && rctx->any_mat_needs_diffs);
    if (!need) {
        si->dpdx = vec3_splat(PBRT_F(0.0));
        si->dpdy = vec3_splat(PBRT_F(0.0));
        si->dudx = PBRT_F(0.0);
        si->dvdx = PBRT_F(0.0);
        si->dudy = PBRT_F(0.0);
        si->dvdy = PBRT_F(0.0);
        return;
    }
    compute_si_diffs(scene, si, rd, rctx->spp, rctx->disable_texture_filtering);
}

static void ray_tile_worker(i32 x0, i32 y0, i32 x1, i32 y1, i32 tid, void *raw) {
    RayTileCtx *ctx = (RayTileCtx *)raw;
    PbrtScene *scene = ctx->scene;
    PbrtSampler *sampler = &ctx->thread_samplers[tid];
    const PbrtFilm *film_ro = &scene->film;
    PbrtFilm *film = &scene->film;
    const PbrtCamera *cam = &scene->camera;
    const PbrtFilter *filter = &film_ro->filter;
    const i32 spp = ctx->spp;
    const bool no_pix_jit = ctx->disable_pixel_jitter;
    const bool no_wl_jit  = ctx->disable_wavelength_jitter;
    const bool no_tex_flt = ctx->disable_texture_filtering;
    const bool use_diffs  = ctx->use_ray_diffs;
    const bool uses_vs    = ctx->uses_visible_surface;
    const Float  rd_scale   = ctx->ray_diff_scale;
    const PbrtLiFn li_fn  = ctx->li_fn;

    const bool fast_rgb = (film->kind == PBRT_FILM_RGB);
    const i32 fx0 = film->pixel_bounds.pmin.x;
    const i32 fy0 = film->pixel_bounds.pmin.y;
    const i32 fw  = film->width;
    const Float max_c = film->max_component_value;
    PbrtRGBPixel *rgb_pixels = film->rgb_pixels;

    i64 local_rays = 0;

    for (i32 py = y0; py < y1; ++py) {
        for (i32 px = x0; px < x1; ++px) {
            Point2i p_pix = pt2i(px, py);
            f64 sum_r = 0.0, sum_g = 0.0, sum_b = 0.0, sum_w = 0.0;

            for (i32 s = 0; s < spp; ++s) {
                pbrt_sampler_start_pixel(sampler, p_pix, s, 0);

                Float lu = pbrt_sampler_get_1d(sampler);
                if (no_wl_jit) lu = PBRT_F(0.5);
                SampledWavelengths swl = pbrt_film_sample_wavelengths(film_ro, lu);

                Vec2f u_pix = pbrt_sampler_get_pixel_2d(sampler);
                PbrtFilterSample fs = pbrt_filter_sample(filter, u_pix);
                PbrtCameraSample cs;
                cs.p_film = vec2((Float)px + fs.p.x + PBRT_F(0.5), (Float)py + fs.p.y + PBRT_F(0.5));
                cs.time = pbrt_sampler_get_1d(sampler);
                cs.p_lens = pbrt_sampler_get_2d(sampler);
                cs.filter_weight = fs.weight;
                if (no_pix_jit) {
                    cs.p_film = vec2((Float)px + PBRT_F(0.5), (Float)py + PBRT_F(0.5));
                    cs.time = PBRT_F(0.5);
                    cs.p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5));
                    cs.filter_weight = PBRT_F(1.0);
                }

                RayDiff rd;
                Float cam_w;
                if (use_diffs) {
                    cam_w = pbrt_camera_generate_ray_diff(cam, cs, &swl, &rd);
                } else {
                    Ray r;
                    cam_w = pbrt_camera_generate_ray(cam, cs, &swl, &r);
                    rd = ray_diff_from_ray(r);
                }

                SampledSpectrum L = spec_zero();
                PbrtVisibleSurface vs = {};
                if (cam_w > PBRT_F(0.0)) {
                    if (rd.has_diffs) {
                        if (no_tex_flt)
                            ray_diff_scale(&rd, PBRT_F(0.0));
                        else if (!no_pix_jit)
                            ray_diff_scale(&rd, rd_scale);
                    }
                    L = li_fn(scene, ctx, rd, &swl, sampler,
                              uses_vs ? &vs : nullptr, &local_rays) * spec_splat(cam_w);
                    if (!spec_is_valid_radiance(L))
                        L = spec_zero();
                }

                if (fast_rgb) {
                    Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film->sensor, L, &swl);
                    if (cf_isfinite(rgb.x) && cf_isfinite(rgb.y) && cf_isfinite(rgb.z)) {
                        Float m = cf_max(rgb.x, cf_max(rgb.y, rgb.z));
                        if (m > max_c && m > PBRT_F(0.0))
                            rgb = v3_scale(rgb, max_c / m);
                        Float wt = cs.filter_weight;
                        sum_r += wt * rgb.x;
                        sum_g += wt * rgb.y;
                        sum_b += wt * rgb.z;
                        sum_w += wt;
                    }
                } else {
                    pbrt_film_add_sample(film, p_pix, L, &swl,
                                         uses_vs ? &vs : nullptr, cs.filter_weight);
                }
            }

            /* Disjoint 16x16 tiles => exclusive pixel ownership: flush ONCE without CAS! */
            if (fast_rgb && sum_w != 0.0) {
                usize idx = (usize)(py - fy0) * (usize)fw + (usize)(px - fx0);
                PbrtRGBPixel *dst = &rgb_pixels[idx];
                f64 r  = u64_to_f64(atomic_load_explicit(&dst->rgb_sum[0], memory_order_relaxed)) + sum_r;
                f64 g  = u64_to_f64(atomic_load_explicit(&dst->rgb_sum[1], memory_order_relaxed)) + sum_g;
                f64 b  = u64_to_f64(atomic_load_explicit(&dst->rgb_sum[2], memory_order_relaxed)) + sum_b;
                f64 wt = u64_to_f64(atomic_load_explicit(&dst->weight_sum, memory_order_relaxed)) + sum_w;
                atomic_store_explicit(&dst->rgb_sum[0], f64_to_u64(r), memory_order_relaxed);
                atomic_store_explicit(&dst->rgb_sum[1], f64_to_u64(g), memory_order_relaxed);
                atomic_store_explicit(&dst->rgb_sum[2], f64_to_u64(b), memory_order_relaxed);
                atomic_store_explicit(&dst->weight_sum, f64_to_u64(wt), memory_order_relaxed);
            }
        }
    }

    atomic_fetch_add_explicit(&ctx->total_rays, local_rays, memory_order_relaxed);
}

static void run_ray_integrator(PbrtScene *scene, const PbrtSceneOptions *opts,
                               PbrtLiFn li_fn, bool init_ao,
                               PbrtRenderStats *out_stats) {
    f64 t0 = sys_time_sec();
    if (!scene) {
        if (out_stats) memset(out_stats, 0, sizeof(*out_stats));
        return;
    }

    ensure_thread_pool(opts);

    i32 spp = scene->sampler.spp;
    if (opts && opts->spp_override > 0) spp = opts->spp_override;
    if (opts && opts->quick_render)     spp = 1;
    if (spp < 1) spp = 1;

    i32 nthreads = sys_parallel_nthreads();
    if (nthreads < 1) nthreads = 1;

    /* If runtime spp differs from scene->sampler.spp, construct a temporary prototype sampler */
    PbrtSampler temp_proto = {};
    const PbrtSampler *proto = &scene->sampler;
    bool owns_temp_proto = false;
    if (spp != scene->sampler.spp) {
        i32 seed = (opts && opts->seed != 0) ? opts->seed : scene->sampler.seed;
        if (scene->sampler.kind == PBRT_SAMPLER_STRATIFIED) {
            i32 d = (i32)cf_sqrt((Float)spp);
            while (d > 1 && (spp % d) != 0) --d;
            pbrt_sampler_init_stratified(&temp_proto, spp / d, d,
                                         scene->sampler.strat_jitter, seed);
        } else {
            pbrt_sampler_init(&temp_proto, scene->sampler.kind, spp,
                              scene->film.full_resolution,
                              scene->sampler.randomize, seed);
        }
        proto = &temp_proto;
        owns_temp_proto = true;
    }

    PbrtSampler *thread_samplers = (PbrtSampler *)sys_alloc((usize)nthreads * sizeof(PbrtSampler));
    for (i32 t = 0; t < nthreads; ++t)
        pbrt_sampler_clone(&thread_samplers[t], proto);
    WorkerNvdbCache *thread_nvdb = nullptr;
    if (scene->media.count > 0) {
        usize sz = (usize)nthreads * sizeof(WorkerNvdbCache);
        thread_nvdb = (WorkerNvdbCache *)sys_alloc_aligned(sz, alignof(WorkerNvdbCache));
        if (thread_nvdb) memset(thread_nvdb, 0, sz);
    }

    i32 n_mats = scene->materials.n_materials;
    u8 *mat_needs_diffs = (n_mats > 0) ? (u8 *)sys_alloc_zero((usize)n_mats) : nullptr;
    bool any_mat_needs_diffs = false;
    for (i32 i = 0; i < n_mats; ++i) {
        u8 fl = scene->force_diffuse
                ? 0u
                : pbrt_path_material_diff_flags(&scene->materials, &scene->textures, i);
        if (mat_needs_diffs) mat_needs_diffs[i] = fl;
        if (fl & 1u) any_mat_needs_diffs = true;
    }

    RayTileCtx ctx = {};
    ctx.scene                     = scene;
    ctx.thread_samplers           = thread_samplers;
    ctx.thread_nvdb               = thread_nvdb;
    ctx.li_fn                     = li_fn;
    ctx.mat_needs_diffs           = mat_needs_diffs;
    ctx.n_mats                    = n_mats;
    ctx.spp                       = spp;
    ctx.max_depth                 = scene->integrator.max_depth;
    ctx.ray_diff_scale            = cf_max(PBRT_F(0.125), PBRT_F(1.0) / cf_sqrt((Float)spp));
    ctx.disable_pixel_jitter      = scene->disable_pixel_jitter ||
                                    (opts && opts->disable_pixel_jitter);
    ctx.disable_wavelength_jitter = scene->disable_wavelength_jitter ||
                                    (opts && opts->disable_wavelength_jitter);
    ctx.disable_texture_filtering = scene->disable_texture_filtering ||
                                    (opts && opts->disable_texture_filtering);
    ctx.any_mat_needs_diffs       = any_mat_needs_diffs;
    ctx.uses_visible_surface      = (scene->film.kind == PBRT_FILM_GBUFFER);
    ctx.use_ray_diffs             = !ctx.disable_texture_filtering &&
                                    (any_mat_needs_diffs || ctx.uses_visible_surface);
    ctx.has_transparent           = scene_has_transparent(scene);
    ctx.has_media                 = (scene->media.count > 0);
    ctx.regularize                = scene->integrator.regularize;
    ctx.sp_sample_lights          = scene->integrator.sample_lights;
    ctx.sp_sample_bsdf            = scene->integrator.sample_bsdf;
    atomic_init(&ctx.total_rays, 0);

    if (init_ao) {
        const RGBColorSpace *cs = scene->color_space
                                  ? scene->color_space
                                  : pbrt_colorspace_get(PBRT_CS_SRGB);
        ctx.ao_space = cs;
        PbrtSpecParam ill_sp = pbrt_spec_param_named(cs->illuminant_id);
        Float phot = pbrt_spec_param_to_photometric(&ill_sp);
        pbrt_spec_param_destroy(&ill_sp);
        ctx.ao_illum_scale = (phot > PBRT_F(0.0) && cf_isfinite(phot)) ? (PBRT_F(1.0) / phot) : PBRT_F(1.0);
        ctx.ao_cos_sample  = scene->integrator.cos_sample;
        ctx.ao_max_dist    = scene->integrator.max_distance;
    }

    Bounds2i pb = scene->film.pixel_bounds;
    if (pb.pmax.x > pb.pmin.x && pb.pmax.y > pb.pmin.y) {
        sys_parallel_for_2d(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y,
                            PBRT_TILE_SIZE, PBRT_TILE_SIZE,
                            ray_tile_worker, &ctx);
    }

    for (i32 t = 0; t < nthreads; ++t)
        pbrt_sampler_destroy(&thread_samplers[t]);
    sys_free(thread_samplers);
    sys_free(thread_nvdb);
    sys_free(mat_needs_diffs);
    if (owns_temp_proto)
        pbrt_sampler_destroy(&temp_proto);

    if (out_stats) {
        out_stats->render_time_sec   = sys_time_sec() - t0;
        out_stats->total_rays        = atomic_load_explicit(&ctx.total_rays, memory_order_relaxed);
        out_stats->samples_completed = bounds2i_area(pb) * (i64)spp;
        out_stats->splat_scale       = PBRT_F(1.0) / (Float)spp;
    }
}

/* ============================================================================
 * 3. VolPathIntegrator (PRIMARY DEFAULT — Exact pbrt-v4/ll 19-Scene Parity)
 * ============================================================================ */

typedef struct VolShadowTMajCtx {
    SampledSpectrum T_ray;
    SampledSpectrum r_l;
    SampledSpectrum r_u;
    PbrtRNG        *rng;
} VolShadowTMajCtx;

static bool volpath_shadow_tmaj_cb(Vec3f p, PbrtMediumProps mp,
                                   SampledSpectrum sigma_maj,
                                   SampledSpectrum T_maj, void *raw) {
    (void)p;
    VolShadowTMajCtx *st = (VolShadowTMajCtx *)raw;
    Float pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
        st->T_ray = spec_zero();
        return false;
    }

    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    SampledSpectrum vpdf = spec_splat(pdf);
    st->T_ray = (st->T_ray * T_maj * sigma_n) / vpdf;
    st->r_l   = (st->r_l * T_maj * sigma_maj) / vpdf;
    st->r_u   = (st->r_u * T_maj * sigma_n) / vpdf;

    Float avg_r = spec_avg(st->r_l + st->r_u);
    if (!(avg_r > PBRT_F(0.0)) || !cf_isfinite(avg_r) ||
        !spec_all_finite(st->T_ray) || !spec_all_finite(st->r_l) || !spec_all_finite(st->r_u)) {
        st->T_ray = spec_zero();
        return false;
    }

    SampledSpectrum Tr = st->T_ray / spec_splat(avg_r);
    if (spec_max_comp(Tr) < PBRT_F(0.05)) {
        constexpr Float q = PBRT_F(0.75);
        if (pbrt_rng_float(st->rng) < q) {
            st->T_ray = spec_zero();
        } else {
            st->T_ray = st->T_ray / spec_splat(PBRT_F(1.0) - q);
        }
    }

    return spec_any_nonzero(st->T_ray);
}

static SampledSpectrum volpath_sample_ld(const PbrtScene *scene,
                                         const RayTileCtx *rctx,
                                         const SurfaceInteraction *si,
                                         const PbrtBSDF *bsdf,
                                         Vec3f med_p, Vec3f med_wo, Float med_time,
                                         Float med_g, i32 ray_medium_id,
                                         const SampledWavelengths *swl,
                                         PbrtSampler *sampler,
                                         SampledSpectrum beta,
                                         SampledSpectrum r_p,
                                         WorkerNvdbCache *nvdb,
                                         i64 *ray_count) {
    if (scene->n_lights <= 0) return spec_zero();

    PbrtLightSampleCtx ctx;
    if (bsdf) {
        ctx = pbrt_light_ctx_from_si(si);
        u32 flags = pbrt_bsdf_flags(bsdf);
        if (bxdf_is_reflective(flags) && !bxdf_is_transmissive(flags))
            ctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, si->wo);
        else if (bxdf_is_transmissive(flags) && !bxdf_is_reflective(flags))
            ctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, v3_neg(si->wo));
    } else {
        ctx = pbrt_light_ctx_point(med_p, med_time);
    }

    Float u_light_sel = pbrt_sampler_get_1d(sampler);
    i32 light_idx = -1;
    Float light_pmf = PBRT_F(0.0);
    bool got_light = pbrt_light_sampler_sample(&scene->light_sampler, ctx, u_light_sel,
                                               &light_idx, &light_pmf);
    Vec2f u_light = pbrt_sampler_get_2d(sampler);
    if (!got_light || light_idx < 0 || light_idx >= scene->n_lights || !(light_pmf > PBRT_F(0.0)))
        return spec_zero();

    const PbrtLight *light = &scene->lights[light_idx];
    PbrtLightLiSample ls = pbrt_light_sample_li(light, ctx, u_light, swl, true,
                                                pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!ls.valid || !spec_any_nonzero(ls.L) || !(ls.pdf > PBRT_F(0.0)) || !cf_isfinite(ls.pdf))
        return spec_zero();

    Float p_l = light_pmf * ls.pdf;
    if (!(p_l > PBRT_F(0.0)) || !cf_isfinite(p_l))
        return spec_zero();

    Vec3f wo = bsdf ? si->wo : med_wo;
    Vec3f wi = ls.wi;
    SampledSpectrum f_hat;
    Float scatter_pdf = PBRT_F(0.0);
    if (bsdf) {
        Float abs_cos = v3_abs_dot_normal(wi, si->shading.n);
        if (ls.is_delta) {
            f_hat = pbrt_bsdf_f(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) * spec_splat(abs_cos);
        } else {
            f_hat = pbrt_bsdf_f_and_pdf(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL,
                                        &scatter_pdf) * spec_splat(abs_cos);
        }
    } else {
        Float p_hg = pbrt_hg_p(v3_dot(wo, wi), med_g);
        f_hat = spec_splat(p_hg);
        scatter_pdf = p_hg;
    }
    if (!spec_any_nonzero(f_hat) || !spec_all_finite(f_hat))
        return spec_zero();

    /* Initial shadow ray matching v4 Interaction::SpawnRayTo(ls->pLight). */
    Vec3f pf, pt, d0;
    Float time;
    i32 cur_med;
    if (bsdf) {
        pf      = pbrt_offset_ray_origin(si->p, si->p_err, si->n, v3_sub(ls.p_light, si->p));
        pt      = pbrt_offset_ray_origin(ls.p_light, ls.p_light_err, ls.n_light,
                                         v3_sub(pf, ls.p_light));
        d0      = v3_sub(pt, pf);
        time    = si->time;
        cur_med = si_get_medium(si, d0, ray_medium_id);
    } else {
        pf      = med_p;
        pt      = pbrt_offset_ray_origin(ls.p_light, ls.p_light_err, ls.n_light,
                                         v3_sub(pf, ls.p_light));
        d0      = v3_sub(pt, pf);
        time    = med_time;
        cur_med = ray_medium_id;
    }
    Ray light_ray = ray_make(pf, d0, time, cur_med);

    SampledSpectrum T_ray = spec_splat(PBRT_F(1.0));
    SampledSpectrum r_l   = spec_splat(PBRT_F(1.0));
    SampledSpectrum r_u   = spec_splat(PBRT_F(1.0));

    /* Fast path: shadow ray in vacuum with no transparent interfaces in scene */
    if (light_ray.medium_id < 0 && !rctx->has_transparent) {
        if (light_ray.d.x != PBRT_F(0.0) || light_ray.d.y != PBRT_F(0.0) || light_ray.d.z != PBRT_F(0.0)) {
            ++(*ray_count);
            if (pbrt_scene_intersect_p(scene, light_ray, PBRT_F(1.0) - PBRT_SHADOW_EPS,
                                       PBRT_ALPHA_U_HASH)) {
                return spec_zero();
            }
        }
    } else {
        /* Full volumetric + transparent-interface ratio-tracking shadow ray */
        PbrtRNG rng = pbrt_rng_make(hash_vec3(light_ray.o), hash_vec3(light_ray.d));

        while (light_ray.d.x != PBRT_F(0.0) || light_ray.d.y != PBRT_F(0.0) || light_ray.d.z != PBRT_F(0.0)) {
            SurfaceInteraction hit_si;
            Float t_hit = PBRT_F(1.0) - PBRT_SHADOW_EPS;
            ++(*ray_count);
            bool hit = pbrt_scene_intersect(scene, light_ray, PBRT_F(1.0) - PBRT_SHADOW_EPS,
                                            PBRT_ALPHA_U_HASH, &hit_si, &t_hit);

            if (hit && !pbrt_material_is_transparent(&scene->materials, hit_si.material_id))
                return spec_zero();

            if (light_ray.medium_id >= 0) {
                const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media,
                                                                    light_ray.medium_id);
                if (med) {
                    Float seg_t = hit ? t_hit : (PBRT_F(1.0) - PBRT_SHADOW_EPS);
                    bool handled_achrom = false;
                    if (med->kind == PBRT_MEDIUM_NANOVDB && med->tracking.density != nullptr) {
                        handled_achrom = pbrt_medium_nvdb_ratio_track_achrom_acc(
                            med, light_ray, seg_t, &rng,
                            nvdb ? &nvdb->acc_d : nullptr,
                            &T_ray, &r_l, &r_u);
                    }
                    if (!handled_achrom) {
                        Float u_maj = pbrt_rng_float(&rng);
                        SampledSpectrum T_maj;
                        if (med->kind == PBRT_MEDIUM_NANOVDB && med->nvdb_density != nullptr) {
                            T_maj = pbrt_nvdb_sample_t_maj_shadow(med, light_ray, seg_t, u_maj,
                                                                   &rng, swl, nvdb ? &nvdb->acc_d : nullptr,
                                                                   &T_ray, &r_l, &r_u);
                        } else {
                            VolShadowTMajCtx sctx = { T_ray, r_l, r_u, &rng };
                            T_maj = pbrt_sample_t_maj(med, light_ray, seg_t, u_maj,
                                                      &rng, swl,
                                                      volpath_shadow_tmaj_cb, &sctx);
                            T_ray = sctx.T_ray;
                            r_l   = sctx.r_l;
                            r_u   = sctx.r_u;
                        }
                        if (!(T_maj[0] > PBRT_F(0.0)) || !cf_isfinite(T_maj[0])) {
                            T_ray = spec_zero();
                        } else {
                            SampledSpectrum tr_rem = T_maj / spec_splat(T_maj[0]);
                            T_ray = T_ray * tr_rem;
                            r_l   = r_l * tr_rem;
                            r_u   = r_u * tr_rem;
                        }
                    }
                }
            }

            if (!spec_any_nonzero(T_ray) || !spec_all_finite(T_ray))
                return spec_zero();
            if (!hit)
                break;

            Vec3f npf = pbrt_offset_ray_origin(hit_si.p, hit_si.p_err, hit_si.n,
                                               v3_sub(ls.p_light, hit_si.p));
            Vec3f npt = pbrt_offset_ray_origin(ls.p_light, ls.p_light_err, ls.n_light,
                                               v3_sub(npf, ls.p_light));
            Vec3f nd  = v3_sub(npt, npf);
            i32 nmed  = si_get_medium(&hit_si, nd, light_ray.medium_id);
            light_ray = ray_make(npf, nd, hit_si.time, nmed);
        }
    }

    r_l = r_l * r_p * spec_splat(p_l);
    r_u = r_u * r_p * spec_splat(scatter_pdf);
    Float denom = ls.is_delta ? spec_avg(r_l) : spec_avg(r_l + r_u);
    if (!(denom > PBRT_F(0.0)) || !cf_isfinite(denom))
        return spec_zero();
    SampledSpectrum contrib = (beta * f_hat * T_ray * ls.L) / spec_splat(denom);
    return spec_is_valid_radiance(contrib) ? contrib : spec_zero();
}

typedef struct VolPathTMajCtx {
    const PbrtScene          *scene;
    const RayTileCtx         *rctx;
    const SampledWavelengths *swl;
    PbrtSampler              *sampler;
    PbrtRNG                  *rng;
    RayDiff                  *rd;
    SampledSpectrum          *L;
    SampledSpectrum          *beta;
    SampledSpectrum          *r_u;
    SampledSpectrum          *r_l;
    PbrtLightSampleCtx       *prev_intr_ctx;
    i32                      *depth;
    i32                       max_depth;
    bool                     *specular_bounce;
    bool                     *any_non_specular_bounces;
    bool                      scattered;
    bool                      terminated;
    i64                      *ray_count;
} VolPathTMajCtx;

static bool volpath_tmaj_cb(Vec3f p, PbrtMediumProps mp,
                            SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                            void *raw) {
    VolPathTMajCtx *st = (VolPathTMajCtx *)raw;
    if (!spec_any_nonzero(*st->beta) ||
        !(sigma_maj[0] > PBRT_F(0.0)) || !cf_isfinite(sigma_maj[0]) ||
        !(T_maj[0] > PBRT_F(0.0)) || !cf_isfinite(T_maj[0])) {
        st->terminated = true;
        return false;
    }

    /* Emissive participating medium (e.g. explosion!) */
    if (*st->depth < st->max_depth && spec_any_nonzero(mp.Le)) {
        Float pdf_e = sigma_maj[0] * T_maj[0];
        if (pdf_e > PBRT_F(0.0) && cf_isfinite(pdf_e)) {
            SampledSpectrum vpdf = spec_splat(pdf_e);
            SampledSpectrum betap = (*st->beta * T_maj) / vpdf;
            SampledSpectrum r_e   = (*st->r_u * sigma_maj * T_maj) / vpdf;
            Float r_e_avg = spec_avg(r_e);
            if (r_e_avg > PBRT_F(0.0) && cf_isfinite(r_e_avg)) {
                SampledSpectrum em = (betap * mp.sigma_a * mp.Le) / spec_splat(r_e_avg);
                if (spec_is_valid_radiance(em))
                    *st->L = *st->L + em;
            }
        }
    }

    /* Compute medium event probabilities from hero channel [0] */
    Float p_absorb  = cf_max(PBRT_F(0.0), mp.sigma_a[0] / sigma_maj[0]);
    Float p_scatter = cf_max(PBRT_F(0.0), mp.sigma_s[0] / sigma_maj[0]);
    Float p_null    = cf_max(PBRT_F(0.0), PBRT_F(1.0) - p_absorb - p_scatter);
    Float p_sum     = p_absorb + p_scatter + p_null;
    if (!(p_sum > PBRT_F(0.0)) || !cf_isfinite(p_sum)) {
        st->terminated = true;
        return false;
    }

    Float um = pbrt_rng_float(st->rng) * p_sum;
    i32 mode;
    if (um < p_absorb)
        mode = 0;
    else if (um < p_absorb + p_scatter)
        mode = 1;
    else
        mode = 2;

    if (mode == 0) {
        /* Absorption */
        st->terminated = true;
        return false;
    } else if (mode == 1) {
        /* Real scattering */
        if ((*st->depth)++ >= st->max_depth) {
            st->terminated = true;
            return false;
        }
        Float pdf = T_maj[0] * mp.sigma_s[0];
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
            st->terminated = true;
            return false;
        }
        SampledSpectrum weight = (T_maj * mp.sigma_s) / spec_splat(pdf);
        *st->beta = *st->beta * weight;
        *st->r_u  = *st->r_u * weight;

        if (!spec_all_finite(*st->beta) || !spec_all_finite(*st->r_u)) {
            *st->beta = spec_zero();
            st->terminated = true;
            return false;
        }

        if (spec_any_nonzero(*st->beta) && spec_any_nonzero(*st->r_u)) {
            Vec3f wo = v3_neg(st->rd->ray.d);
            *st->L = *st->L + volpath_sample_ld(st->scene, st->rctx,
                                                nullptr, nullptr,
                                                p, wo, st->rd->ray.time,
                                                mp.g, st->rd->ray.medium_id,
                                                st->swl, st->sampler,
                                                *st->beta, *st->r_u,
                                                nullptr,
                                                st->ray_count);

            Vec2f u_ph = pbrt_sampler_get_2d(st->sampler);
            Float ph_pdf = PBRT_F(0.0);
            Vec3f wi = pbrt_sample_hg(wo, mp.g, u_ph, &ph_pdf);
            if (!(ph_pdf > PBRT_F(0.0)) || !cf_isfinite(ph_pdf)) {
                st->terminated = true;
            } else {
                /* HG returns p == pdf; a second dot product would perturb throughput. */
                *st->r_l  = *st->r_u / spec_splat(ph_pdf);
                *st->prev_intr_ctx = pbrt_light_ctx_point(p, st->rd->ray.time);
                st->scattered = true;
                *st->rd = ray_diff_from_ray(ray_make(p, wi, st->rd->ray.time, st->rd->ray.medium_id));
                *st->specular_bounce = false;
                *st->any_non_specular_bounces = true;
            }
        }
        return false;
    } else {
        /* Null scattering */
        SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
        Float pdf = T_maj[0] * sigma_n[0];
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
            *st->beta = spec_zero();
            return false;
        }
        SampledSpectrum vpdf = spec_splat(pdf);
        *st->beta = (*st->beta * T_maj * sigma_n) / vpdf;
        *st->r_u  = (*st->r_u * T_maj * sigma_n) / vpdf;
        *st->r_l  = (*st->r_l * T_maj * sigma_maj) / vpdf;
        if (!spec_all_finite(*st->beta) || !spec_all_finite(*st->r_u) || !spec_all_finite(*st->r_l)) {
            *st->beta = spec_zero();
            return false;
        }
        return spec_any_nonzero(*st->beta) && spec_any_nonzero(*st->r_u);
    }
}

static SampledSpectrum volpath_li(const PbrtScene *scene,
                                  const RayTileCtx *rctx,
                                  RayDiff rd,
                                  SampledWavelengths *swl,
                                  PbrtSampler *sampler,
                                  PbrtVisibleSurface *visible_surf,
                                  i64 *ray_count) {
    WorkerNvdbCache *nvdb = (rctx->thread_nvdb && sampler >= rctx->thread_samplers)
                          ? &rctx->thread_nvdb[sampler - rctx->thread_samplers]
                          : nullptr;
    SampledSpectrum L    = spec_zero();
    SampledSpectrum beta = spec_splat(PBRT_F(1.0));
    SampledSpectrum r_u  = spec_splat(PBRT_F(1.0));
    SampledSpectrum r_l  = spec_splat(PBRT_F(1.0));
    bool specular_bounce = false;
    bool any_non_specular_bounces = false;
    i32 depth = 0;
    Float eta_scale = PBRT_F(1.0);
    PbrtLightSampleCtx prev_intr_ctx = {};

    for (;;) {
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        if (rd.ray.medium_id >= 0) {
            const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, rd.ray.medium_id);
            if (med) {
                Float t_max = hit ? t_hit : PBRT_INF;
                u64 h0 = hash_f32(pbrt_sampler_get_1d(sampler));
                u64 h1 = hash_f32(pbrt_sampler_get_1d(sampler));
                PbrtRNG rng = pbrt_rng_make(h0, h1);
                Float u_maj = pbrt_sampler_get_1d(sampler);

                bool handled_achrom = false;
                if (med->kind == PBRT_MEDIUM_NANOVDB && med->tracking.density != nullptr) {
                    Float ru_avg = spec_avg(r_u);
                    Float inv_ru_avg = (ru_avg > PBRT_F(0.0) && cf_isfinite(ru_avg))
                                       ? (PBRT_F(1.0) / ru_avg) : PBRT_F(0.0);
                    Float dt_t = PBRT_F(0.0), dt_rl_scale = PBRT_F(1.0), dt_g = PBRT_F(0.0);
                    i32 rc = pbrt_medium_nvdb_delta_track_achrom_acc(
                        med, rd.ray, t_max, u_maj, &rng,
                        nvdb ? &nvdb->acc_d : nullptr,
                        nvdb ? &nvdb->acc_t : nullptr,
                        nvdb ? &nvdb->bb_cache : nullptr,
                        swl, depth < rctx->max_depth, beta, inv_ru_avg, &L,
                        &dt_t, &dt_rl_scale, &dt_g);
                    if (rc >= 0) {
                        handled_achrom = true;
                        if (rc == 2 || !spec_any_nonzero(beta) || !spec_any_nonzero(r_u))
                            return L;
                        if (rc == 1) {
                            if (depth++ >= rctx->max_depth)
                                return L;
                            Vec3f p_scat = ray_at(rd.ray, dt_t);
                            Vec3f wo = v3_neg(rd.ray.d);
                            L = L + volpath_sample_ld(scene, rctx,
                                                      nullptr, nullptr,
                                                      p_scat, wo, rd.ray.time,
                                                      dt_g, rd.ray.medium_id,
                                                      swl, sampler,
                                                      beta, r_u,
                                                      nvdb,
                                                      ray_count);
                            Vec2f u_ph = pbrt_sampler_get_2d(sampler);
                            Float ph_pdf = PBRT_F(0.0);
                            Vec3f wi = pbrt_sample_hg(wo, dt_g, u_ph, &ph_pdf);
                            if (!(ph_pdf > PBRT_F(0.0)) || !cf_isfinite(ph_pdf))
                                return L;
                            r_l = r_u / spec_splat(ph_pdf);
                            prev_intr_ctx = pbrt_light_ctx_point(p_scat, rd.ray.time);
                            rd = ray_diff_from_ray(ray_make(p_scat, wi, rd.ray.time, rd.ray.medium_id));
                            specular_bounce = false;
                            any_non_specular_bounces = true;
                            continue;
                        }
                        r_l = r_l * spec_splat(dt_rl_scale);
                        if (!spec_all_finite(r_l))
                            return L;
                    }
                }

                if (!handled_achrom) {
                    SampledSpectrum T_maj;
                    if (med->kind == PBRT_MEDIUM_NANOVDB && med->nvdb_density != nullptr) {
                        Vec3f p_scat = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
                        SampledSpectrum sigma_s_scat = spec_zero();
                        Float g_scat = PBRT_F(0.0);
                        PbrtNvdbStepStatus st = pbrt_nvdb_sample_t_maj_volpath(
                            med, rd.ray, t_max, u_maj, &rng, swl,
                            nvdb ? &nvdb->acc_d : nullptr,
                            nvdb ? &nvdb->acc_t : nullptr,
                            depth, rctx->max_depth,
                            &L, &beta, &r_u, &r_l,
                            &T_maj, &p_scat, &sigma_s_scat, &g_scat);
                        if (st == PBRT_NVDB_STEP_TERMINATED || !spec_any_nonzero(beta) || !spec_any_nonzero(r_u))
                            return L;
                        if (st == PBRT_NVDB_STEP_SCATTERED) {
                            if (depth++ >= rctx->max_depth)
                                return L;
                            Float pdf = T_maj[0] * sigma_s_scat[0];
                            if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf))
                                return L;
                            SampledSpectrum weight = (T_maj * sigma_s_scat) / spec_splat(pdf);
                            beta = beta * weight;
                            r_u  = r_u * weight;
                            if (!spec_all_finite(beta) || !spec_all_finite(r_u))
                                return L;
                            if (spec_any_nonzero(beta) && spec_any_nonzero(r_u)) {
                                Vec3f wo = v3_neg(rd.ray.d);
                                L = L + volpath_sample_ld(scene, rctx,
                                                          nullptr, nullptr,
                                                          p_scat, wo, rd.ray.time,
                                                          g_scat, rd.ray.medium_id,
                                                          swl, sampler,
                                                          beta, r_u,
                                                          nvdb,
                                                          ray_count);
                                Vec2f u_ph = pbrt_sampler_get_2d(sampler);
                                Float ph_pdf = PBRT_F(0.0);
                                Vec3f wi = pbrt_sample_hg(wo, g_scat, u_ph, &ph_pdf);
                                if (!(ph_pdf > PBRT_F(0.0)) || !cf_isfinite(ph_pdf))
                                    return L;
                                r_l = r_u / spec_splat(ph_pdf);
                                prev_intr_ctx = pbrt_light_ctx_point(p_scat, rd.ray.time);
                                rd = ray_diff_from_ray(ray_make(p_scat, wi, rd.ray.time, rd.ray.medium_id));
                                specular_bounce = false;
                                any_non_specular_bounces = true;
                                continue;
                            }
                            return L;
                        }
                    } else {
                        VolPathTMajCtx mctx = {
                            .scene = scene,
                            .rctx = rctx,
                            .swl = swl,
                            .sampler = sampler,
                            .rng = &rng,
                            .rd = &rd,
                            .L = &L,
                            .beta = &beta,
                            .r_u = &r_u,
                            .r_l = &r_l,
                            .prev_intr_ctx = &prev_intr_ctx,
                            .depth = &depth,
                            .max_depth = rctx->max_depth,
                            .specular_bounce = &specular_bounce,
                            .any_non_specular_bounces = &any_non_specular_bounces,
                            .scattered = false,
                            .terminated = false,
                            .ray_count = ray_count,
                        };
                        T_maj = pbrt_sample_t_maj(med, rd.ray, t_max, u_maj,
                                                  &rng, swl, volpath_tmaj_cb, &mctx);
                        if (mctx.terminated || !spec_any_nonzero(beta) || !spec_any_nonzero(r_u))
                            return L;
                        if (mctx.scattered)
                            continue;
                    }

                    if (!(T_maj[0] > PBRT_F(0.0)) || !cf_isfinite(T_maj[0]))
                        return L;
                    SampledSpectrum tr_ratio = T_maj / spec_splat(T_maj[0]);
                    beta = beta * tr_ratio;
                    r_u  = r_u * tr_ratio;
                    r_l  = r_l * tr_ratio;
                    if (!spec_all_finite(beta) || !spec_all_finite(r_u) || !spec_all_finite(r_l))
                        return L;
                }
            }
        }

        /* Ray escaped scene -> infinite lights (#557 FIX: local r_l_light per light!) */
        if (!hit) {
            for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                i32 lid = scene->infinite_lights[i];
                const PbrtLight *light = &scene->lights[lid];
                SampledSpectrum Le = pbrt_light_le(light, rd.ray, swl);
                if (spec_any_nonzero(Le)) {
                    if (depth == 0 || specular_bounce) {
                        Float avg = spec_avg(r_u);
                        if (avg > PBRT_F(0.0) && cf_isfinite(avg))
                            L = L + (beta * Le) / spec_splat(avg);
                    } else {
                        Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx, lid) *
                                  pbrt_light_pdf_li(light, prev_intr_ctx, rd.ray.d, true);
                        SampledSpectrum r_l_light = r_l * spec_splat(p_l);
                        Float avg = spec_avg(r_u + r_l_light);
                        if (avg > PBRT_F(0.0) && cf_isfinite(avg))
                            L = L + (beta * Le) / spec_splat(avg);
                    }
                }
            }
            break;
        }

        /* Area light emission on hit */
        if (si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
            const PbrtLight *area_l = &scene->lights[si.area_light_id];
            SampledSpectrum Le = pbrt_light_l_area(area_l, si.p, si.n, si.uv,
                                                   v3_neg(rd.ray.d), swl,
                                                   pbrt_tex_eval_alpha, (void *)&scene->textures);
            if (spec_any_nonzero(Le)) {
                if (depth == 0 || specular_bounce) {
                    Float avg = spec_avg(r_u);
                    if (avg > PBRT_F(0.0) && cf_isfinite(avg))
                        L = L + (beta * Le) / spec_splat(avg);
                } else {
                    Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx,
                                                     si.area_light_id) *
                              pbrt_light_pdf_li(area_l, prev_intr_ctx, rd.ray.d, true);
                    SampledSpectrum r_l_local = r_l * spec_splat(p_l);
                    Float avg = spec_avg(r_u + r_l_local);
                    if (avg > PBRT_F(0.0) && cf_isfinite(avg))
                        L = L + (beta * Le) / spec_splat(avg);
                }
            }
        }

        /* Compute ray differentials, resolve MixMaterial, Normal/Bump and BSDF */
        i32 orig_mat_id = si.material_id;
        if (orig_mat_id < 0 || orig_mat_id >= scene->materials.n_materials ||
            scene->materials.materials[orig_mat_id].kind == PBRT_MAT_NONE) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }
        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        PbrtBSDF bsdf;
        bool has_bssrdf = false;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, &has_bssrdf)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        if (depth == 0 && visible_surf)
            *visible_surf = eval_visible_surface(&si, &bsdf);

        if (depth++ >= rctx->max_depth)
            return L;

        if (rctx->regularize && any_non_specular_bounces)
            pbrt_bsdf_regularize(&bsdf);

        /* Direct lighting */
        if (bxdf_is_non_specular(pbrt_bsdf_flags(&bsdf))) {
            L = L + volpath_sample_ld(scene, rctx, &si, &bsdf,
                                      vec3_splat(PBRT_F(0.0)), vec3_splat(PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(0.0),
                                      rd.ray.medium_id, swl, sampler, beta, r_u, nvdb, ray_count);
        }
        prev_intr_ctx = pbrt_light_ctx_from_si(&si);

        /* BSDF bounce */
        i32 in_med = rd.ray.medium_id;
        Vec3f wo = si.wo;
        Float uc = pbrt_sampler_get_1d(sampler);
        Vec2f u_bsdf = pbrt_sampler_get_2d(sampler);
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u_bsdf,
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
        if (!bs.valid || !(bs.pdf > PBRT_F(0.0)) || !cf_isfinite(bs.pdf))
            break;

        beta *= pbrt_surface_weight(bs.f, v3_abs_dot_normal(bs.wi, si.shading.n), bs.pdf);
        Float p_b = bs.pdf_is_proportional
                  ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
                  : bs.pdf;
        if (p_b > PBRT_F(0.0) && cf_isfinite(p_b))
            r_l = r_u / spec_splat(p_b);
        else
            r_l = spec_zero();

        specular_bounce = bxdf_is_specular(bs.flags);
        any_non_specular_bounces = any_non_specular_bounces || !specular_bounce;
        if (bxdf_is_transmissive(bs.flags))
            eta_scale *= bs.eta * bs.eta;

        rd = pbrt_si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);

        /* Subsurface scattering (TabulatedBSSRDF) */
        if (has_bssrdf && bxdf_is_transmissive(bs.flags)) {
            TabulatedBSSRDF bssrdf;
            if (!pbrt_material_get_bssrdf(&scene->materials, &scene->textures, si.material_id,
                                          &si, swl, &bssrdf))
                break;
            Float u_bss1 = pbrt_sampler_get_1d(sampler);
            Vec2f u_bss2 = pbrt_sampler_get_2d(sampler);
            BSSRDFSample bss;
            if (!pbrt_scene_sample_bssrdf_sp(scene, orig_mat_id, &bssrdf, rd.ray.time,
                                             u_bss1, u_bss2, sampler, &bss)) {
                break;
            }
            if (!bss.valid || !spec_any_nonzero(bss.Sp) ||
                !(bss.pdf[0] > PBRT_F(0.0)) || !cf_isfinite(bss.pdf[0]) ||
                !spec_any_nonzero(bss.pdf)) {
                break;
            }

            beta = beta * (bss.Sp / spec_splat(bss.reservoir_pdf * bss.pdf[0]));
            r_u  = r_u * (bss.pdf / spec_splat(bss.pdf[0]));
            if (!spec_all_finite(beta) || !spec_all_finite(r_u))
                break;

            SurfaceInteraction pi;
            PbrtBSDF sw_bsdf;
            bssrdf_init_exit_si(&si, &bss, &pi, &sw_bsdf);
            prev_intr_ctx = pbrt_light_ctx_from_si(&pi);
            any_non_specular_bounces = true;
            if (rctx->regularize)
                pbrt_bsdf_regularize(&sw_bsdf);

            /* Direct lighting at subsurface exit point */
            L = L + volpath_sample_ld(scene, rctx, &pi, &sw_bsdf,
                                      vec3_splat(PBRT_F(0.0)), vec3_splat(PBRT_F(0.0)), PBRT_F(0.0), PBRT_F(0.0),
                                      in_med, swl, sampler, beta, r_u, nvdb, ray_count);

            /* Sample continuation ray from Sw */
            Float uc_sw = pbrt_sampler_get_1d(sampler);
            Vec2f u_sw = pbrt_sampler_get_2d(sampler);
            BSDFSample bs_sw = pbrt_bsdf_sample_f(&sw_bsdf, pi.wo, uc_sw, u_sw,
                                                  PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
            if (!bs_sw.valid || !(bs_sw.pdf > PBRT_F(0.0)) || !cf_isfinite(bs_sw.pdf))
                break;

            beta *= pbrt_surface_weight(bs_sw.f, v3_abs_dot_normal(bs_sw.wi, pi.shading.n), bs_sw.pdf);
            r_l  = r_u / spec_splat(bs_sw.pdf);
            specular_bounce = bxdf_is_specular(bs_sw.flags);
            rd = ray_diff_from_ray(pbrt_spawn_ray(pi.p, pi.p_err, pi.n, pi.time, bs_sw.wi,
                                                  si_get_medium(&pi, bs_sw.wi, in_med)));
        }

        /* Russian roulette */
        if (!spec_any_nonzero(beta) || !spec_all_finite(beta))
            break;
        Float r_u_avg = spec_avg(r_u);
        if (!(r_u_avg > PBRT_F(0.0)) || !cf_isfinite(r_u_avg))
            break;
        SampledSpectrum rr_beta = (beta * spec_splat(eta_scale)) / spec_splat(r_u_avg);
        Float u_rr = pbrt_sampler_get_1d(sampler);
        Float max_rr = spec_max_comp(rr_beta);
        if (max_rr < PBRT_F(1.0) && depth > 1) {
            Float q = cf_max(PBRT_F(0.0), PBRT_F(1.0) - max_rr);
            if (u_rr < q)
                break;
            beta = beta / spec_splat(PBRT_F(1.0) - q);
        }
    }

    return L;
}

void pbrt_integrate_volpath(PbrtScene *scene, const PbrtSceneOptions *opts,
                            PbrtRenderStats *out_stats) {
    /* Even in vacuum VolPath uses balance MIS and reserves uRR after the
     * first surface bounce. Path uses power MIS and conditional roulette. */
    run_ray_integrator(scene, opts, volpath_li, false, out_stats);
}

/* ============================================================================
 * 4. PathIntegrator (surface BSDF + Regularize)
 * ============================================================================ */

static SampledSpectrum path_sample_ld(const PbrtScene *scene,
                                      const SurfaceInteraction *si,
                                      const PbrtBSDF *bsdf,
                                      const SampledWavelengths *swl,
                                      PbrtSampler *sampler,
                                      i64 *ray_count) {
    if (scene->n_lights <= 0) return spec_zero();

    PbrtLightSampleCtx ctx = pbrt_light_ctx_from_si(si);
    u32 flags = pbrt_bsdf_flags(bsdf);
    if (bxdf_is_reflective(flags) && !bxdf_is_transmissive(flags))
        ctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, si->wo);
    else if (bxdf_is_transmissive(flags) && !bxdf_is_reflective(flags))
        ctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, v3_neg(si->wo));

    Float u_sel = pbrt_sampler_get_1d(sampler);
    i32 light_idx = -1;
    Float light_pmf = PBRT_F(0.0);
    bool got_light = pbrt_light_sampler_sample(&scene->light_sampler, ctx, u_sel,
                                               &light_idx, &light_pmf);
    Vec2f u_light = pbrt_sampler_get_2d(sampler);
    if (!got_light || light_idx < 0 || light_idx >= scene->n_lights || !(light_pmf > PBRT_F(0.0)))
        return spec_zero();

    const PbrtLight *light = &scene->lights[light_idx];
    PbrtLightLiSample ls = pbrt_light_sample_li(light, ctx, u_light, swl, true,
                                                pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!ls.valid || !spec_any_nonzero(ls.L) || !(ls.pdf > PBRT_F(0.0)) || !cf_isfinite(ls.pdf))
        return spec_zero();

    Vec3f wo = si->wo;
    Vec3f wi = ls.wi;
    Float p_b = PBRT_F(0.0);
    Float abs_cos = v3_abs_dot_normal(wi, si->shading.n);
    SampledSpectrum f;
    bool defer_pdf = (ls.is_delta ||
                      bsdf->bxdf.kind == PBRT_BXDF_KIND_COATED_DIFFUSE ||
                      bsdf->bxdf.kind == PBRT_BXDF_KIND_COATED_CONDUCTOR);
    if (defer_pdf) {
        f = pbrt_bsdf_f(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) * spec_splat(abs_cos);
    } else {
        f = pbrt_bsdf_f_and_pdf(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &p_b) *
            spec_splat(abs_cos);
    }
    if (!spec_any_nonzero(f) || !spec_all_finite(f))
        return spec_zero();

    if (!pbrt_surface_unoccluded(scene,
                         si->p, si->p_err, si->n,
                         ls.p_light, ls.p_light_err, ls.n_light,
                         si->time, ray_count)) {
        return spec_zero();
    }

    Float p_l = light_pmf * ls.pdf;
    if (!(p_l > PBRT_F(0.0)) || !cf_isfinite(p_l))
        return spec_zero();

    if (ls.is_delta) {
        return (ls.L * f) / spec_splat(p_l);
    }
    if (defer_pdf)
        p_b = pbrt_bsdf_pdf(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    Float w_l = pbrt_power_heuristic(1, p_l, 1, p_b);
    return (ls.L * f) * spec_splat(w_l / p_l);
}

static SampledSpectrum path_li(const PbrtScene *scene,
                               const RayTileCtx *rctx,
                               RayDiff rd,
                               SampledWavelengths *swl,
                               PbrtSampler *sampler,
                               PbrtVisibleSurface *visible_surf,
                               i64 *ray_count) {
    SampledSpectrum L    = spec_zero();
    SampledSpectrum beta = spec_splat(PBRT_F(1.0));
    i32 depth = 0;
    Float p_b = PBRT_F(0.0);
    Float eta_scale = PBRT_F(1.0);
    bool specular_bounce = false;
    bool any_non_specular_bounces = false;
    PbrtLightSampleCtx prev_intr_ctx = {};

    for (;;) {
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        if (!hit) {
            for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                i32 lid = scene->infinite_lights[i];
                const PbrtLight *light = &scene->lights[lid];
                SampledSpectrum Le = pbrt_light_le(light, rd.ray, swl);
                if (!spec_any_nonzero(Le)) continue;
                if (depth == 0 || specular_bounce) {
                    L = L + beta * Le;
                } else {
                    Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx, lid) *
                              pbrt_light_pdf_li(light, prev_intr_ctx, rd.ray.d, true);
                    Float w_b = pbrt_power_heuristic(1, p_b, 1, p_l);
                    L = L + beta * Le * spec_splat(w_b);
                }
            }
            break;
        }

        if (si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
            const PbrtLight *area_l = &scene->lights[si.area_light_id];
            SampledSpectrum Le = pbrt_light_l_area(area_l, si.p, si.n, si.uv,
                                                   v3_neg(rd.ray.d), swl,
                                                   pbrt_tex_eval_alpha, (void *)&scene->textures);
            if (spec_any_nonzero(Le)) {
                if (depth == 0 || specular_bounce) {
                    L = L + beta * Le;
                } else {
                    Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx,
                                                     si.area_light_id) *
                              pbrt_light_pdf_li(area_l, prev_intr_ctx, rd.ray.d, true);
                    Float w_b = pbrt_power_heuristic(1, p_b, 1, p_l);
                    L = L + beta * Le * spec_splat(w_b);
                }
            }
        }

        i32 orig_mat_id = si.material_id;
        if (orig_mat_id < 0 || orig_mat_id >= scene->materials.n_materials ||
            scene->materials.materials[orig_mat_id].kind == PBRT_MAT_NONE) {
            specular_bounce = true;
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }
        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        PbrtBSDF bsdf;
        /* v4 Path uses only the surface BSDF, even for subsurface materials. */
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
            specular_bounce = true;
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        if (depth == 0 && visible_surf)
            *visible_surf = eval_visible_surface(&si, &bsdf);

        if (rctx->regularize && any_non_specular_bounces)
            pbrt_bsdf_regularize(&bsdf);

        if (depth++ == rctx->max_depth)
            break;

        if (bxdf_is_non_specular(pbrt_bsdf_flags(&bsdf))) {
            SampledSpectrum Ld = path_sample_ld(scene, &si, &bsdf, swl, sampler, ray_count);
            if (spec_any_nonzero(Ld))
                L = L + beta * Ld;
        }

        Vec3f wo = v3_neg(rd.ray.d);
        Float uc = pbrt_sampler_get_1d(sampler);
        Vec2f u_bsdf = pbrt_sampler_get_2d(sampler);
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u_bsdf,
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
        if (!bs.valid || !(bs.pdf > PBRT_F(0.0)) || !cf_isfinite(bs.pdf))
            break;

        beta *= pbrt_surface_weight(bs.f, v3_abs_dot_normal(bs.wi, si.shading.n), bs.pdf);
        p_b = bs.pdf_is_proportional
              ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
              : bs.pdf;
        specular_bounce = bxdf_is_specular(bs.flags);
        any_non_specular_bounces = any_non_specular_bounces || !specular_bounce;
        if (bxdf_is_transmissive(bs.flags))
            eta_scale *= bs.eta * bs.eta;
        prev_intr_ctx = pbrt_light_ctx_from_si(&si);

        rd = pbrt_si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);

        if (!spec_any_nonzero(beta) || !spec_all_finite(beta))
            break;

        SampledSpectrum rr_beta = beta * spec_splat(eta_scale);
        Float max_rr = spec_max_comp(rr_beta);
        if (max_rr < PBRT_F(1.0) && depth > 1) {
            Float q = cf_max(PBRT_F(0.0), PBRT_F(1.0) - max_rr);
            if (pbrt_sampler_get_1d(sampler) < q)
                break;
            beta = beta / spec_splat(PBRT_F(1.0) - q);
        }
    }

    return L;
}

void pbrt_integrate_path(PbrtScene *scene, const PbrtSceneOptions *opts,
                         PbrtRenderStats *out_stats) {
    run_ray_integrator(scene, opts, path_li, false, out_stats);
}

/* ============================================================================
 * 5. SimplePathIntegrator (Uniform Light Selection, allow_incomplete_pdf=false)
 * ============================================================================ */

static SampledSpectrum simple_path_li(const PbrtScene *scene,
                                      const RayTileCtx *rctx,
                                      RayDiff rd,
                                      SampledWavelengths *swl,
                                      PbrtSampler *sampler,
                                      PbrtVisibleSurface *visible_surf,
                                      i64 *ray_count) {
    (void)visible_surf;
    SampledSpectrum L    = spec_zero();
    SampledSpectrum beta = spec_splat(PBRT_F(1.0));
    bool specular_bounce = true;
    i32 depth = 0;
    const bool sample_lights = rctx->sp_sample_lights;
    const bool sample_bsdf   = rctx->sp_sample_bsdf;

    while (spec_any_nonzero(beta)) {
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        if (!hit) {
            if (!sample_lights || specular_bounce) {
                for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                    const PbrtLight *l = &scene->lights[scene->infinite_lights[i]];
                    L = L + beta * pbrt_light_le(l, rd.ray, swl);
                }
            }
            break;
        }

        if ((!sample_lights || specular_bounce) &&
            si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
            const PbrtLight *area_l = &scene->lights[si.area_light_id];
            SampledSpectrum Le = pbrt_light_l_area(area_l, si.p, si.n, si.uv,
                                                   v3_neg(rd.ray.d), swl,
                                                   pbrt_tex_eval_alpha, (void *)&scene->textures);
            L = L + beta * Le;
        }

        /* Unlike Path, SimplePath counts an interface before skipping it. */
        if (depth == rctx->max_depth)
            break;
        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        ++depth;
        PbrtBSDF bsdf;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
            specular_bounce = true;
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        Vec3f wo = v3_neg(rd.ray.d);
        if (sample_lights && scene->n_lights > 0) {
            Float u_sel = pbrt_sampler_get_1d(sampler);
            i32 lid = i32_min((i32)(u_sel * (Float)scene->n_lights), scene->n_lights - 1);
            Float pmf = PBRT_F(1.0) / (Float)scene->n_lights;
            Vec2f u_light = pbrt_sampler_get_2d(sampler);
            PbrtLightSampleCtx ctx = pbrt_light_ctx_from_si(&si);
            PbrtLightLiSample ls = pbrt_light_sample_li(&scene->lights[lid], ctx, u_light,
                                                        swl, false,
                                                        pbrt_tex_eval_alpha,
                                                        (void *)&scene->textures);
            if (ls.valid && spec_any_nonzero(ls.L) && ls.pdf > PBRT_F(0.0) && cf_isfinite(ls.pdf)) {
                Vec3f wi = ls.wi;
                SampledSpectrum f = pbrt_bsdf_f(&bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) *
                                    spec_splat(v3_abs_dot_normal(wi, si.shading.n));
                if (spec_any_nonzero(f) &&
                    pbrt_surface_unoccluded(scene,
                                    si.p, si.p_err, si.n,
                                    ls.p_light, ls.p_light_err, ls.n_light,
                                    si.time, ray_count)) {
                    L = L + (beta * f * ls.L) / spec_splat(pmf * ls.pdf);
                }
            }
        }

        if (sample_bsdf) {
            Float uc = pbrt_sampler_get_1d(sampler);
            Vec2f u_bsdf = pbrt_sampler_get_2d(sampler);
            BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u_bsdf,
                                               PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
            if (!bs.valid || !(bs.pdf > PBRT_F(0.0)) || !cf_isfinite(bs.pdf))
                break;
            beta *= pbrt_surface_weight(bs.f, v3_abs_dot_normal(bs.wi, si.shading.n), bs.pdf);
            specular_bounce = bxdf_is_specular(bs.flags);
            rd = ray_diff_from_ray(pbrt_spawn_ray(si.p, si.p_err, si.n, si.time, bs.wi,
                                                  si_get_medium(&si, bs.wi, rd.ray.medium_id)));
        } else {
            Float pdf;
            Vec3f wi;
            u32 flags = pbrt_bsdf_flags(&bsdf);
            if (bxdf_is_reflective(flags) && bxdf_is_transmissive(flags)) {
                wi = pbrt_sample_uniform_sphere(pbrt_sampler_get_2d(sampler));
                pdf = pbrt_uniform_sphere_pdf();
            } else {
                /* Sample in world coordinates, then fold to the required side. */
                wi = pbrt_sample_uniform_hemisphere(pbrt_sampler_get_2d(sampler));
                pdf = pbrt_uniform_hemisphere_pdf();
                if (bxdf_is_reflective(flags) && v3_dot(wo, si.n) * v3_dot(wi, si.n) < PBRT_F(0.0))
                    wi = v3_neg(wi);
                else if (bxdf_is_transmissive(flags) && v3_dot(wo, si.n) * v3_dot(wi, si.n) > PBRT_F(0.0))
                    wi = v3_neg(wi);
            }
            beta = beta * (pbrt_bsdf_f(&bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) *
                           spec_splat(v3_abs_dot_normal(wi, si.shading.n)) / spec_splat(pdf));
            specular_bounce = false;
            rd = ray_diff_from_ray(pbrt_spawn_ray(si.p, si.p_err, si.n, si.time, wi,
                                                  si_get_medium(&si, wi, rd.ray.medium_id)));
        }

        if (!spec_all_finite(beta))
            break;
    }

    return L;
}

void pbrt_integrate_simple_path(PbrtScene *scene, const PbrtSceneOptions *opts,
                                PbrtRenderStats *out_stats) {
    run_ray_integrator(scene, opts, simple_path_li, false, out_stats);
}

/* ============================================================================
 * 6. SimpleVolPathIntegrator (TerminateSecondary + Delta Tracking)
 * ============================================================================ */

typedef struct SimpleVolTMajCtx {
    PbrtRNG         *rng;
    RayDiff         *rd;
    SampledSpectrum *L;
    Float             *beta;
    Float              u_mode;
    i32             *depth;
    i32              max_depth;
    bool             scattered;
    bool             terminated;
} SimpleVolTMajCtx;

static bool simple_volpath_tmaj_cb(Vec3f p, PbrtMediumProps mp,
                                   SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                                   void *raw) {
    (void)T_maj;
    SimpleVolTMajCtx *st = (SimpleVolTMajCtx *)raw;
    if (!(sigma_maj[0] > PBRT_F(0.0)) || !cf_isfinite(sigma_maj[0])) {
        st->terminated = true;
        return false;
    }

    Float p_absorb  = cf_max(PBRT_F(0.0), mp.sigma_a[0] / sigma_maj[0]);
    Float p_scatter = cf_max(PBRT_F(0.0), mp.sigma_s[0] / sigma_maj[0]);
    Float p_null    = cf_max(PBRT_F(0.0), PBRT_F(1.0) - p_absorb - p_scatter);
    Float p_sum     = p_absorb + p_scatter + p_null;
    if (!(p_sum > PBRT_F(0.0)) || !cf_isfinite(p_sum)) {
        st->terminated = true;
        return false;
    }

    Float um = st->u_mode * p_sum;
    i32 mode;
    if (um < p_absorb)
        mode = 0;
    else if (um < p_absorb + p_scatter)
        mode = 1;
    else
        mode = 2;

    if (mode == 0) {
        *st->L = *st->L + spec_splat(*st->beta) * mp.Le;
        st->terminated = true;
        return false;
    } else if (mode == 1) {
        if ((*st->depth)++ >= st->max_depth) {
            st->terminated = true;
            return false;
        }
        Vec2f u_ph = vec2(pbrt_rng_float(st->rng), pbrt_rng_float(st->rng));
        Vec3f wo = v3_neg(st->rd->ray.d);
        Float ph_pdf = PBRT_F(0.0);
        Vec3f wi = pbrt_sample_hg(wo, mp.g, u_ph, &ph_pdf);
        if (!(ph_pdf > PBRT_F(0.0)) || !cf_isfinite(ph_pdf)) {
            st->terminated = true;
            return false;
        }
        /* HG returns p == pdf; a second dot product would perturb throughput. */
        *st->rd = ray_diff_from_ray(ray_make(p, wi, st->rd->ray.time, st->rd->ray.medium_id));
        st->scattered = true;
        return false;
    } else {
        st->u_mode = pbrt_rng_float(st->rng);
        return true;
    }
}

static SampledSpectrum simple_volpath_li(const PbrtScene *scene,
                                         const RayTileCtx *rctx,
                                         RayDiff rd,
                                         SampledWavelengths *swl,
                                         PbrtSampler *sampler,
                                         PbrtVisibleSurface *visible_surf,
                                         i64 *ray_count) {
    (void)visible_surf;
    SampledSpectrum L = spec_zero();
    Float beta = PBRT_F(1.0);
    i32 depth = 0;

    pbrt_swl_terminate_secondary(swl);

    for (;;) {
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        bool scattered = false;
        bool terminated = false;
        if (rd.ray.medium_id >= 0) {
            const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, rd.ray.medium_id);
            if (med) {
                u64 h0 = hash_f32(pbrt_sampler_get_1d(sampler));
                u64 h1 = hash_f32(pbrt_sampler_get_1d(sampler));
                PbrtRNG rng = pbrt_rng_make(h0, h1);
                Float t_max = hit ? t_hit : PBRT_INF;
                Float u = pbrt_sampler_get_1d(sampler);
                Float u_mode = pbrt_sampler_get_1d(sampler);

                SimpleVolTMajCtx mctx = {
                    .rng = &rng,
                    .rd = &rd,
                    .L = &L,
                    .beta = &beta,
                    .u_mode = u_mode,
                    .depth = &depth,
                    .max_depth = rctx->max_depth,
                    .scattered = false,
                    .terminated = false,
                };
                (void)pbrt_sample_t_maj(med, rd.ray, t_max, u, &rng, swl,
                                        simple_volpath_tmaj_cb, &mctx);
                scattered  = mctx.scattered;
                terminated = mctx.terminated;
            }
        }

        if (terminated)
            return L;
        if (scattered)
            continue;

        if (hit) {
            if (si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
                SampledSpectrum Le = pbrt_light_l_area(&scene->lights[si.area_light_id],
                                                       si.p, si.n, si.uv,
                                                       v3_neg(rd.ray.d), swl,
                                                       pbrt_tex_eval_alpha,
                                                       (void *)&scene->textures);
                L = L + spec_splat(beta) * Le;
            }
        } else {
            for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                const PbrtLight *l = &scene->lights[scene->infinite_lights[i]];
                L = L + spec_splat(beta) * pbrt_light_le(l, rd.ray, swl);
            }
            return L;
        }

        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        PbrtBSDF bsdf;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
        } else {
            /* SimpleVolPath only integrates media & directly visible emission (no surface bounce) */
            break;
        }
    }

    return L;
}

void pbrt_integrate_simple_volpath(PbrtScene *scene, const PbrtSceneOptions *opts,
                                   PbrtRenderStats *out_stats) {
    run_ray_integrator(scene, opts, simple_volpath_li, false, out_stats);
}

/* ============================================================================
 * 7. AOIntegrator (Ambient Occlusion with Color-Space Illuminant)
 * ============================================================================ */

static SampledSpectrum ao_li(const PbrtScene *scene,
                             const RayTileCtx *rctx,
                             RayDiff rd,
                             SampledWavelengths *swl,
                             PbrtSampler *sampler,
                             PbrtVisibleSurface *visible_surf,
                             i64 *ray_count) {
    (void)visible_surf;

    for (;;) {
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        ++(*ray_count);
        if (!pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit))
            return spec_zero();

        maybe_compute_si_diffs(scene, rctx, &si, &rd, 0, visible_surf);
        PbrtBSDF bsdf;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        /* True geometric normal (not shading normal), matching pbrt-v4 AOIntegrator */
        Vec3f n = v3_face_forward(v3_norm(si.n), v3_neg(rd.ray.d));
        Vec2f u = pbrt_sampler_get_2d(sampler);
        Vec3f wi_local;
        Float pdf;
        if (rctx->ao_cos_sample) {
            wi_local = pbrt_sample_cosine_hemisphere(u);
            pdf = pbrt_cosine_hemisphere_pdf(cf_fabs(wi_local.z));
        } else {
            wi_local = pbrt_sample_uniform_hemisphere(u);
            pdf = pbrt_uniform_hemisphere_pdf();
        }
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf))
            return spec_zero();

        Frame f = frame_from_z(n);
        Vec3f wi = frame_from_local(f, wi_local);

        Ray ao_ray = pbrt_spawn_ray(si.p, si.p_err, si.n, si.time, wi, -1);
        ++(*ray_count);
        if (!pbrt_scene_intersect_p(scene, ao_ray, rctx->ao_max_dist, PBRT_ALPHA_U_HASH)) {
            Float cos_w = v3_dot(wi, n);
            if (cos_w <= PBRT_F(0.0)) return spec_zero();
            SampledSpectrum ill = pbrt_illuminant_sample(rctx->ao_space, swl);
            return ill * spec_splat(rctx->ao_illum_scale * cos_w / (PBRT_PI * pdf));
        }
        return spec_zero();
    }

    return spec_zero();
}

void pbrt_integrate_ao(PbrtScene *scene, const PbrtSceneOptions *opts,
                       PbrtRenderStats *out_stats) {
    run_ray_integrator(scene, opts, ao_li, true, out_stats);
}

/* ============================================================================
 * 8. RandomWalkIntegrator (Exact Iterative pbrt-v4 Uniform-Sphere Random Walk)
 * ============================================================================ */

static SampledSpectrum random_walk_li(const PbrtScene *scene,
                                      const RayTileCtx *rctx,
                                      RayDiff rd,
                                      SampledWavelengths *swl,
                                      PbrtSampler *sampler,
                                      PbrtVisibleSurface *visible_surf,
                                      i64 *ray_count) {
    (void)visible_surf;
    SampledSpectrum L    = spec_zero();
    SampledSpectrum beta = spec_splat(PBRT_F(1.0));
    i32 depth = 0;

    for (;;) {
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        ++(*ray_count);
        if (!pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit)) {
            for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                const PbrtLight *l = &scene->lights[scene->infinite_lights[i]];
                L = L + beta * pbrt_light_le(l, rd.ray, swl);
            }
            break;
        }

        Vec3f wo = v3_neg(rd.ray.d);
        if (si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
            SampledSpectrum Le = pbrt_light_l_area(&scene->lights[si.area_light_id],
                                                   si.p, si.n, si.uv, wo, swl,
                                                   pbrt_tex_eval_alpha, (void *)&scene->textures);
            L = L + beta * Le;
        }

        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        PbrtBSDF bsdf;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        if (depth == rctx->max_depth)
            break;
        ++depth;

        Vec3f wp = pbrt_sample_uniform_sphere(pbrt_sampler_get_2d(sampler));
        SampledSpectrum fcos = pbrt_bsdf_f(&bsdf, wo, wp, PBRT_TRANSPORT_RADIANCE) *
                               spec_splat(v3_abs_dot_normal(wp, si.shading.n));
        if (!spec_any_nonzero(fcos) || !spec_all_finite(fcos))
            break;

        beta = beta * fcos * spec_splat(PBRT_F(4.0) * PBRT_PI);
        if (!spec_all_finite(beta))
            break;
        rd = ray_diff_from_ray(pbrt_spawn_ray(si.p, si.p_err, si.n, si.time, wp,
                                              si_get_medium(&si, wp, rd.ray.medium_id)));
    }

    return L;
}

void pbrt_integrate_random_walk(PbrtScene *scene, const PbrtSceneOptions *opts,
                                PbrtRenderStats *out_stats) {
    run_ray_integrator(scene, opts, random_walk_li, false, out_stats);
}
