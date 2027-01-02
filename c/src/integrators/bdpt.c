/*
 * integrators/bdpt.c — Zero-CRT C23 BDPT, LightPath & MLT Integrators
 *
 * Implements exact pbrt-v4 / pbrt-ll parity for:
 *   - pbrt_integrate_bdpt      (Bidirectional Path Tracing with surface + medium vertices)
 *   - pbrt_integrate_lightpath (Light-tracing from SampleLe with camera connections)
 *   - pbrt_integrate_mlt       (Primary Sample Space Multiplexed Metropolis Light Transport)
 *
 * Parity fixes baked in from day 1:
 *   - mmp/pbrt-v4#385: Veach CorrectShadingNormal in all 5 TransportMode::Importance sites
 *     (RandomWalk, ConnectBDPT t==1, ConnectBDPT s>1&&t>1, LightPath t==1, LightPath bounce)
 *   - mmp/pbrt-v4#347 + #552: Crop-window splatScale in ConnectBDPT (t==1) and MISWeight
 *     (ri /= splatScale at i==1, sumRi *= splatScale at t==1)
 *   - allow_incomplete_pdf = false everywhere for bidirectional PDF consistency
 *   - Filter-convolved thread-safe pbrt_film_add_splat
 *   - Transparent "interface" boundary traversal, participating media delta/ratio tracking,
 *     BSDF regularization, and dispersive dielectric TerminateSecondary
 */
#include "integrators/bdpt_internal.h"
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"
#include "sys/syscall.h"

/* ============================================================================
 * 1. Shared Utilities: Adjoint Shading-Normal Correction (#385), Medium & Ray Helpers
 * ============================================================================ */

/*
 * Adjoint shading-normal non-symmetry correction for TransportMode::Importance
 * (Eric Veach, "Non-symmetric Scattering in Light Transport Algorithms"; mmp/pbrt-v4#385).
 */
PBRT_INLINE Float correct_shading_normal(Vec3f ng, Vec3f ns, Vec3f wo, Vec3f wi,
                                       PbrtTransportMode mode) {
    if (mode == PBRT_TRANSPORT_IMPORTANCE) {
        Float num   = v3_abs_dot_normal(wo, ns) * v3_abs_dot_normal(wi, ng);
        Float denom = v3_abs_dot_normal(wo, ng) * v3_abs_dot_normal(wi, ns);
        if (denom == PBRT_F(0.0)) return PBRT_F(0.0);
        Float factor = num / denom;
        if (!cf_isfinite(factor)) return PBRT_F(0.0);
        return factor;
    }
    return PBRT_F(1.0);
}

PBRT_INLINE Float remap0(Float f) {
    return (f != PBRT_F(0.0)) ? f : PBRT_F(1.0);
}

PBRT_INLINE bool spec_valid_nonzero(SampledSpectrum s) {
    return spec_any_nonzero(s) && !spec_has_nan(s) &&
           cf_isfinite(s[0]) && cf_isfinite(s[1]) &&
           cf_isfinite(s[2]) && cf_isfinite(s[3]);
}

static Float bdpt_scene_radius(const PbrtScene *scene) {
    if (scene->n_lights > 0 && scene->lights[0].scene_radius > PBRT_F(0.0) &&
        cf_isfinite(scene->lights[0].scene_radius)) {
        return scene->lights[0].scene_radius;
    }
    Vec3f c = v3_scale(v3_add(scene->bounds.pmin, scene->bounds.pmax), PBRT_F(0.5));
    Float r = bounds3f_inside(c, scene->bounds) ? v3_dist(c, scene->bounds.pmax) : PBRT_F(0.0);
    return (r > PBRT_F(0.0) && cf_isfinite(r)) ? r : PBRT_F(1.0);
}

static Float camera_splat_scale(const PbrtFilm *film, Float sample_area) {
    Float full_area = (Float)film->full_resolution.x * (Float)film->full_resolution.y;
    return full_area / sample_area;
}

static Float bdpt_crop_splat_scale(const PbrtFilm *film) {
    return camera_splat_scale(film, (Float)bounds2i_area(film->pixel_bounds));
}

static void si_skip_intersection(const SurfaceInteraction *si, RayDiff *rd, Float t_hit) {
    i32 next_med = si_get_medium(si, rd->ray.d, rd->ray.medium_id);
    Vec3f next_o = pbrt_offset_ray_origin(si->p, si->p_err, si->n, rd->ray.d);
    rd->ray = ray_make(next_o, rd->ray.d, rd->ray.time, next_med);
    if (rd->has_diffs) {
        rd->rx_o = v3_add(rd->rx_o, v3_scale(rd->rx_d, t_hit));
        rd->ry_o = v3_add(rd->ry_o, v3_scale(rd->ry_d, t_hit));
    }
}

static void ensure_worker_pool(const PbrtSceneOptions *opts) {
    if (opts && opts->n_threads > 0) {
        if (sys_parallel_nthreads() != opts->n_threads)
            sys_parallel_init(opts->n_threads);
    } else if (sys_parallel_nthreads() <= 1 && sys_num_cpus() > 1) {
        sys_parallel_init(0);
    }
}

static void init_worker_sampler(PbrtSampler *dst, const PbrtScene *scene,
                                i32 spp, i32 seed) {
    if (spp == scene->sampler.spp && seed == scene->sampler.seed) {
        pbrt_sampler_clone(dst, &scene->sampler);
        return;
    }
    if (scene->sampler.kind == PBRT_SAMPLER_STRATIFIED) {
        i32 s = (i32)cf_sqrt((Float)spp);
        if (s < 1) s = 1;
        i32 sy = (spp + s - 1) / s;
        pbrt_sampler_init_stratified(dst, s, sy, scene->sampler.strat_jitter, seed);
    } else {
        pbrt_sampler_init(dst, scene->sampler.kind, spp, scene->film.full_resolution,
                          scene->sampler.randomize, seed);
    }
}

/* ============================================================================
 * 2. Generic Sampler Interface (Shared Between PbrtSampler & MLTSampler)
 * ============================================================================ */

static Float pbrt_samp_get_1d(void *ctx) {
    return pbrt_sampler_get_1d((PbrtSampler *)ctx);
}

static Vec2f pbrt_samp_get_2d(void *ctx) {
    return pbrt_sampler_get_2d((PbrtSampler *)ctx);
}

/* ============================================================================
 * 3. Shared BDPT Vertex Representation & Methods
 * ============================================================================ */

PBRT_INLINE bool vertex_is_on_surface(const PbrtBDPTVertex *v) {
    return v->ng.x != PBRT_F(0.0) || v->ng.y != PBRT_F(0.0) || v->ng.z != PBRT_F(0.0);
}

PBRT_INLINE bool vertex_is_light(const PbrtBDPTVertex *v) {
    return v->kind == BDPT_VERTEX_LIGHT ||
           (v->kind == BDPT_VERTEX_SURFACE && v->area_light_id >= 0);
}

PBRT_INLINE bool vertex_is_delta_light(const PbrtScene *scene, const PbrtBDPTVertex *v) {
    return v->kind == BDPT_VERTEX_LIGHT &&
           v->light_idx >= 0 && v->light_idx < scene->n_lights &&
           pbrt_light_type_is_delta(scene->lights[v->light_idx].type);
}

PBRT_INLINE bool vertex_is_connectible(const PbrtScene *scene, const PbrtBDPTVertex *v) {
    switch (v->kind) {
    case BDPT_VERTEX_MEDIUM:
        return true;
    case BDPT_VERTEX_CAMERA:
        return true;
    case BDPT_VERTEX_LIGHT:
        return v->light_idx >= 0 && v->light_idx < scene->n_lights &&
               scene->lights[v->light_idx].type != PBRT_LTYPE_DELTA_DIRECTION;
    case BDPT_VERTEX_SURFACE:
        return bxdf_is_non_specular(pbrt_bsdf_flags(&v->bsdf));
    }
    return false;
}

static SampledSpectrum trace_tr_visibility(const PbrtScene *scene, BDPTGenericSampler *samp,
                                          const PbrtBDPTVertex *from, const PbrtBDPTVertex *to,
                                          const SampledWavelengths *swl, i64 *ray_count) {
    if (ray_count) ++(*ray_count);
    return pbrt_scene_tr_visibility_boundary(scene, from->p, from->p_err, from->ng,
                                             from->medium_inside, from->medium_outside,
                                             to->p, to->p_err, to->ng, from->time, swl,
                                             samp->get_1d, samp->ctx, PBRT_ALPHA_U_HASH);
}

static Float vertex_convert_density(const PbrtBDPTVertex *v, Float pdf, const PbrtBDPTVertex *next) {
    if (next->is_infinite_light)
        return pdf;
    Vec3f w = v3_sub(next->p, v->p);
    Float l2 = v3_len_sq(w);
    if (!(l2 > PBRT_F(0.0))) return PBRT_F(0.0);
    Float inv_dist2 = PBRT_F(1.0) / l2;
    if (vertex_is_on_surface(next))
        pdf *= v3_abs_dot_normal(next->ng, v3_scale(w, cf_sqrt(inv_dist2)));
    // Parallel projection has no inverse-square falloff.
    return v->ortho_area > 0 ? pdf / v->ortho_area : pdf * inv_dist2;
}

static PbrtBDPTVertex vertex_create_camera_ray(const PbrtCamera *cam, Ray ray) {
    PbrtBDPTVertex v = {};
    v.kind           = BDPT_VERTEX_CAMERA;
    v.beta           = spec_splat(1);
    if (cam->kind == PBRT_CAM_ORTHOGRAPHIC && cam->lens_radius <= 0)
        v.ortho_area = cam->image_area;
    v.p              = ray.o;
    v.time           = ray.time;
    v.medium_id      = ray.medium_id;
    v.medium_inside  = ray.medium_id;
    v.medium_outside = ray.medium_id;
    v.light_idx      = -1;
    v.area_light_id  = -1;
    v.material_id    = -1;
    return v;
}

static PbrtBDPTVertex vertex_create_camera_lens(const PbrtCamera *cam, const PbrtCameraWiSample *cs) {
    Ray ray = ray_make(cs->p_lens, v3_neg(cs->wi), cs->time, cs->medium_id);
    PbrtBDPTVertex v = vertex_create_camera_ray(cam, ray);
    v.beta = cs->Wi / spec_splat(cs->pdf);
    v.ng = v.ns = cs->n_lens;
    return v;
}

static PbrtBDPTVertex camera_endpoint(const PbrtCamera *cam, Float u_time) {
    Ray r = { .time = pbrt_camera_sample_time(cam, u_time), .medium_id = -1 };
    return vertex_create_camera_ray(cam, r);
}

static PbrtBDPTVertex vertex_create_light_le(const PbrtLight *light, i32 light_idx,
                                             const PbrtLightLeSample *les, Float pdf_fwd) {
    PbrtBDPTVertex v = {};
    v.kind = BDPT_VERTEX_LIGHT;
    v.is_infinite_light = (light->type == PBRT_LTYPE_INFINITE ||
                           light->type == PBRT_LTYPE_DELTA_DIRECTION);
    v.beta           = les->L;
    v.pdf_fwd        = pdf_fwd;
    v.p              = les->p_light;
    v.p_err          = les->p_light_err;
    if (les->has_surface_normal) {
        v.ng = les->n_light;
        v.ns = les->n_light;
    }
    v.uv             = les->uv_light;
    v.time           = les->ray.time;
    v.medium_id      = les->ray.medium_id;
    v.medium_inside  = les->ray.medium_id;
    v.medium_outside = les->ray.medium_id;
    v.light_idx      = light_idx;
    v.area_light_id  = -1;
    v.material_id    = -1;
    return v;
}

static PbrtBDPTVertex vertex_create_light_li(const PbrtLight *light, i32 light_idx,
                                             const PbrtLightLiSample *ls, Float time,
                                             SampledSpectrum beta) {
    PbrtBDPTVertex v = {};
    v.kind = BDPT_VERTEX_LIGHT;
    v.is_infinite_light = (light->type == PBRT_LTYPE_INFINITE ||
                           light->type == PBRT_LTYPE_DELTA_DIRECTION);
    v.beta           = beta;
    v.p              = ls->p_light;
    v.p_err          = ls->p_light_err;
    if (light->kind == PBRT_LIGHT_DIFFUSE_AREA) {
        v.ng = ls->n_light;
        v.ns = ls->n_light;
    }
    v.uv             = ls->uv_light;
    v.time           = time;
    v.medium_id      = ls->medium_id;
    v.medium_inside  = ls->medium_id;
    v.medium_outside = ls->medium_id;
    v.light_idx      = light_idx;
    v.area_light_id  = -1;
    v.material_id    = -1;
    return v;
}

static PbrtBDPTVertex vertex_create_escaped_light(Ray ray, SampledSpectrum beta, Float pdf_fwd) {
    PbrtBDPTVertex v = {};
    v.kind              = BDPT_VERTEX_LIGHT;
    v.is_infinite_light = true;
    v.beta              = beta;
    v.pdf_fwd           = pdf_fwd;
    v.p                 = ray_at(ray, PBRT_F(1.0));
    v.ng                = v3_neg(ray.d);
    v.ns                = v3_neg(ray.d);
    v.time              = ray.time;
    v.medium_id         = ray.medium_id;
    v.medium_inside     = ray.medium_id;
    v.medium_outside    = ray.medium_id;
    v.light_idx         = -1;
    v.area_light_id     = -1;
    v.material_id       = -1;
    return v;
}

static PbrtBDPTVertex vertex_create_surface(const SurfaceInteraction *si, const PbrtBSDF *bsdf,
                                            i32 ray_medium_id, SampledSpectrum beta, Float pdf,
                                            const PbrtBDPTVertex *prev) {
    PbrtBDPTVertex v = {};
    v.kind           = BDPT_VERTEX_SURFACE;
    v.beta           = beta;
    v.p              = si->p;
    v.p_err          = si->p_err;
    v.ng             = si->n;
    v.ns             = si->shading.n;
    v.wo             = si->wo;
    v.uv             = si->uv;
    v.time           = si->time;
    v.medium_id      = ray_medium_id;
    bool transition = si->medium_inside != si->medium_outside;
    v.medium_inside  = transition ? si->medium_inside : ray_medium_id;
    v.medium_outside = transition ? si->medium_outside : ray_medium_id;
    v.bsdf           = *bsdf;
    v.light_idx      = -1;
    v.area_light_id  = si->area_light_id;
    v.material_id    = si->material_id;
    v.face_index     = si->face_index;
    v.pdf_fwd        = vertex_convert_density(prev, pdf, &v);
    return v;
}

static PbrtBDPTVertex vertex_create_medium(Vec3f p, Vec3f wo, Float time, i32 medium_id,
                                           Float phase_g, SampledSpectrum beta, Float pdf,
                                           const PbrtBDPTVertex *prev) {
    PbrtBDPTVertex v = {};
    v.kind           = BDPT_VERTEX_MEDIUM;
    v.beta           = beta;
    v.p              = p;
    v.wo             = wo;
    v.time           = time;
    v.medium_id      = medium_id;
    v.medium_inside  = medium_id;
    v.medium_outside = medium_id;
    v.phase_g        = phase_g;
    v.light_idx      = -1;
    v.area_light_id  = -1;
    v.material_id    = -1;
    v.pdf_fwd        = vertex_convert_density(prev, pdf, &v);
    return v;
}

static SampledSpectrum vertex_f(const PbrtBDPTVertex *v, const PbrtBDPTVertex *next,
                                PbrtTransportMode mode) {
    Vec3f wi = v3_sub(next->p, v->p);
    Float l2 = v3_len_sq(wi);
    if (!(l2 > PBRT_F(0.0))) return spec_zero();
    wi = v3_div(wi, cf_sqrt(l2));

    if (v->kind == BDPT_VERTEX_SURFACE)
        return pbrt_bsdf_f(&v->bsdf, v->wo, wi, mode);
    if (v->kind == BDPT_VERTEX_MEDIUM)
        return spec_splat(pbrt_hg_p(v3_dot(v->wo, wi), v->phase_g));
    return spec_zero();
}

SampledSpectrum pbrt_bdpt_vertex_le(const PbrtScene *scene, const PbrtBDPTVertex *v,
                                     const PbrtBDPTVertex *prev_v, const SampledWavelengths *swl) {
    if (!vertex_is_light(v)) return spec_zero();
    Vec3f w = v3_sub(prev_v->p, v->p);
    Float l2 = v3_len_sq(w);
    if (!(l2 > PBRT_F(0.0))) return spec_zero();
    w = v3_div(w, cf_sqrt(l2));

    if (v->is_infinite_light) {
        SampledSpectrum Le = spec_zero();
        /* v4 Vertex::Le starts at the escaped endpoint ray(1); a portal's
         * window depends on the ray origin, not just the direction. */
        Ray r = ray_make(v->p, v3_neg(w), v->time, -1);
        for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
            i32 lid = scene->infinite_lights[i];
            Le += pbrt_light_le(&scene->lights[lid], r, swl);
        }
        return Le;
    }
    if (v->kind == BDPT_VERTEX_SURFACE && v->area_light_id >= 0 &&
        v->area_light_id < scene->n_lights) {
        /* Vertex::Le tests the position hash independently of the ray hit. */
        return pbrt_light_l_area(&scene->lights[v->area_light_id], v->p, v->ng, v->uv,
                                 w, swl, pbrt_tex_eval_alpha, (void *)&scene->textures);
    }
    return spec_zero();
}

/* Directional density of the emitted light subpath, including light selection. */
static Float infinite_light_density(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                  Vec3f w) {
    Float pdf = PBRT_F(0.0);
    Vec3f origin = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    Vec3f wi = v3_neg(w);
    for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
        i32 lid = scene->infinite_lights[i];
        pdf += pbrt_light_infinite_origin_pdf(&scene->lights[lid], origin, wi) *
               pbrt_light_sampler_pmf_no_ctx(power_ls, lid);
    }
    return pdf;
}

static Float vertex_pdf_light(const PbrtScene *scene, const PbrtBDPTVertex *v,
                            const PbrtBDPTVertex *next) {
    Vec3f w = v3_sub(next->p, v->p);
    Float l2 = v3_len_sq(w);
    if (!(l2 > PBRT_F(0.0))) return PBRT_F(0.0);
    Float inv_dist2 = PBRT_F(1.0) / l2;
    w = v3_scale(w, cf_sqrt(inv_dist2));

    Float pdf = PBRT_F(0.0);
    if (v->is_infinite_light) {
        Float r = bdpt_scene_radius(scene);
        pdf = PBRT_F(1.0) / (PBRT_PI * (r * r));
    } else if (vertex_is_on_surface(v)) {
        i32 lid = (v->kind == BDPT_VERTEX_LIGHT) ? v->light_idx : v->area_light_id;
        if (lid < 0 || lid >= scene->n_lights) return PBRT_F(0.0);
        Float pdf_pos = PBRT_F(0.0), pdf_dir = PBRT_F(0.0);
        pbrt_light_pdf_le_pos(&scene->lights[lid], v->p, v->ng, v->uv, w, &pdf_pos, &pdf_dir);
        pdf = pdf_dir * inv_dist2;
    } else {
        if (v->light_idx < 0 || v->light_idx >= scene->n_lights) return PBRT_F(0.0);
        Float pdf_pos = PBRT_F(0.0), pdf_dir = PBRT_F(0.0);
        pbrt_light_pdf_le_inf(&scene->lights[v->light_idx],
                              ray_make(v->p, w, v->time, v->medium_id),
                              &pdf_pos, &pdf_dir);
        pdf = pdf_dir * inv_dist2;
    }

    if (vertex_is_on_surface(next))
        pdf *= v3_abs_dot_normal(next->ng, w);
    return pdf;
}

static Float vertex_pdf_light_origin(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                   const PbrtBDPTVertex *v, const PbrtBDPTVertex *next) {
    Vec3f w = v3_sub(next->p, v->p);
    Float l2 = v3_len_sq(w);
    if (!(l2 > PBRT_F(0.0))) return PBRT_F(0.0);
    w = v3_div(w, cf_sqrt(l2));

    if (v->is_infinite_light)
        return infinite_light_density(scene, power_ls, w);

    i32 lid = (v->kind == BDPT_VERTEX_LIGHT) ? v->light_idx : v->area_light_id;
    if (lid < 0 || lid >= scene->n_lights) return PBRT_F(0.0);

    Float pdf_choice = pbrt_light_sampler_pmf_no_ctx(power_ls, lid);
    Float pdf_pos = PBRT_F(0.0), pdf_dir = PBRT_F(0.0);
    if (vertex_is_on_surface(v)) {
        pbrt_light_pdf_le_pos(&scene->lights[lid], v->p, v->ng, v->uv, w, &pdf_pos, &pdf_dir);
    } else {
        pbrt_light_pdf_le_inf(&scene->lights[lid],
                              ray_make(v->p, w, v->time, v->medium_id),
                              &pdf_pos, &pdf_dir);
    }
    return pdf_pos * pdf_choice;
}

static Float vertex_pdf(const PbrtScene *scene, const PbrtBDPTVertex *v,
                      const PbrtBDPTVertex *prev, const PbrtBDPTVertex *next) {
    if (v->kind == BDPT_VERTEX_LIGHT)
        return vertex_pdf_light(scene, v, next);

    Vec3f wn = v3_sub(next->p, v->p);
    Float l2n = v3_len_sq(wn);
    if (!(l2n > PBRT_F(0.0))) return PBRT_F(0.0);
    wn = v3_div(wn, cf_sqrt(l2n));

    Vec3f wp = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    if (prev) {
        wp = v3_sub(prev->p, v->p);
        Float l2p = v3_len_sq(wp);
        if (!(l2p > PBRT_F(0.0))) return PBRT_F(0.0);
        wp = v3_div(wp, cf_sqrt(l2p));
    }

    Float pdf = PBRT_F(0.0);
    if (v->kind == BDPT_VERTEX_CAMERA) {
        Float unused = PBRT_F(0.0);
        pbrt_camera_pdf_we(&scene->camera, ray_make(v->p, wn, v->time, v->medium_id),
                           &unused, &pdf);
    } else if (v->kind == BDPT_VERTEX_SURFACE) {
        pdf = pbrt_bsdf_pdf(&v->bsdf, wp, wn, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    } else if (v->kind == BDPT_VERTEX_MEDIUM) {
        pdf = pbrt_hg_p(v3_dot(wp, wn), v->phase_g);
    }
    return vertex_convert_density(v, pdf, next);
}

/* ============================================================================
 * 4. RandomWalk, GenerateCameraSubpath & GenerateLightSubpath
 * ============================================================================ */

typedef struct RandomWalkMedCtx {
    const PbrtLight    *emitter;
    BDPTGenericSampler *samp;
    PbrtBDPTVertex     *vertex;
    PbrtBDPTVertex     *prev;
    RayDiff            *rd;
    SampledSpectrum     beta;
    Float                 pdf_fwd;
    i32                 bounces;
    i32                 max_depth;
    bool                any_non_specular;
    bool                scattered;
    bool                terminated;
} RandomWalkMedCtx;

static bool random_walk_med_cb(Vec3f p, PbrtMediumProps mp,
                               SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                               void *raw) {
    RandomWalkMedCtx *c = (RandomWalkMedCtx *)raw;
    if (!(sigma_maj[0] > PBRT_F(0.0))) {
        c->beta = spec_zero();
        c->terminated = true;
        return false;
    }

    Float p_absorb  = cf_max(PBRT_F(0.0), mp.sigma_a[0] / sigma_maj[0]);
    Float p_scatter = cf_max(PBRT_F(0.0), mp.sigma_s[0] / sigma_maj[0]);
    Float p_null    = cf_max(PBRT_F(0.0), PBRT_F(1.0) - p_absorb - p_scatter);
    Float probs[3]  = { p_absorb, p_scatter, p_null };

    Float um = c->samp->get_1d(c->samp->ctx);
    i32 ev = pbrt_sample_discrete(probs, 3, um, nullptr, nullptr);

    if (ev == 0) {
        c->terminated = true;
        return false;
    } else if (ev == 1) {
        if (c->emitter && !pbrt_light_accepts_first_scatter(c->emitter, p)) {
            c->terminated = true;
            return false;
        }
        Float pdf = T_maj[0] * mp.sigma_s[0];
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
            c->terminated = true;
            return false;
        }
        c->beta *= (T_maj * mp.sigma_s) / spec_splat(pdf);
        Vec3f wo = v3_neg(c->rd->ray.d);
        *c->vertex = vertex_create_medium(p, wo, c->rd->ray.time, c->rd->ray.medium_id,
                                          mp.g, c->beta, c->pdf_fwd, c->prev);
        if (++c->bounces >= c->max_depth) {
            c->terminated = true;
            return false;
        }

        Float ps_pdf = PBRT_F(0.0);
        Vec3f wi = pbrt_sample_hg(wo, mp.g, c->samp->get_2d(c->samp->ctx), &ps_pdf);
        if (!(ps_pdf > PBRT_F(0.0)) || !cf_isfinite(ps_pdf)) {
            c->terminated = true;
            return false;
        }
        /* For exact HG sampling, p / pdf == 1.0f */
        c->pdf_fwd = ps_pdf;
        c->rd->ray = ray_make(p, wi, c->rd->ray.time, c->rd->ray.medium_id);
        c->rd->has_diffs = false;
        c->any_non_specular = true;
        c->prev->pdf_rev = vertex_convert_density(c->vertex, ps_pdf, c->prev);
        c->scattered = true;
        return false;
    } else {
        SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
        Float pdf = T_maj[0] * sigma_n[0];
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
            c->beta = spec_zero();
            return false;
        }
        c->beta *= (T_maj * sigma_n) / spec_splat(pdf);
        return spec_valid_nonzero(c->beta);
    }
}

static i32 bdpt_random_walk(const PbrtScene *scene, SampledWavelengths *swl,
                            RayDiff rd, BDPTGenericSampler *samp,
                            SampledSpectrum beta, Float pdf_init,
                            i32 max_depth, PbrtTransportMode mode, const PbrtLight *emitter,
                            PbrtBDPTVertex *path, bool regularize, i64 *ray_count) {
    if (max_depth <= 0) return 0;

    i32 bounces = 0;
    bool any_non_specular = false;
    Float pdf_fwd = pdf_init;

    for (;;) {
        if (!spec_valid_nonzero(beta))
            break;

        PbrtBDPTVertex *vertex = &path[bounces];
        PbrtBDPTVertex *prev   = &path[bounces - 1];

        SurfaceInteraction si = {};
        Float t_hit = PBRT_INF;
        if (ray_count) ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        bool scattered = false, terminated = false;
        if (rd.ray.medium_id >= 0) {
            const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, rd.ray.medium_id);
            if (med) {
                Float t_max = hit ? t_hit : PBRT_INF;
                Float seq = samp->get_1d(samp->ctx);
                Float offset = samp->get_1d(samp->ctx);
                PbrtRNG med_rng = pbrt_rng_from_samples(seq, offset);
                Float u_maj = samp->get_1d(samp->ctx);

                RandomWalkMedCtx mctx = {
                    .emitter          = bounces == 0 ? emitter : nullptr,
                    .samp             = samp,
                    .vertex           = vertex,
                    .prev             = prev,
                    .rd               = &rd,
                    .beta             = beta,
                    .pdf_fwd          = pdf_fwd,
                    .bounces          = bounces,
                    .max_depth        = max_depth,
                    .any_non_specular = any_non_specular,
                    .scattered        = false,
                    .terminated       = false,
                };

                SampledSpectrum T_maj = pbrt_sample_t_maj(med, rd.ray, t_max, u_maj, &med_rng,
                                                          swl, random_walk_med_cb, &mctx);
                beta             = mctx.beta;
                pdf_fwd          = mctx.pdf_fwd;
                bounces          = mctx.bounces;
                any_non_specular = mctx.any_non_specular;
                scattered        = mctx.scattered;
                terminated       = mctx.terminated;

                if (!scattered) {
                    if (!(T_maj[0] > PBRT_F(0.0)) || !cf_isfinite(T_maj[0]))
                        beta = spec_zero();
                    else
                        beta *= T_maj / spec_splat(T_maj[0]);
                }
            }
        }

        if (terminated || !spec_valid_nonzero(beta))
            return bounces;
        if (scattered) {
            continue;
        }

        if (!hit) {
            if (mode == PBRT_TRANSPORT_RADIANCE) {
                *vertex = vertex_create_escaped_light(rd.ray, beta, pdf_fwd);
                ++bounces;
            }
            break;
        }

        if (pbrt_material_is_transparent(&scene->materials, si.material_id)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }
        pbrt_si_compute_differentials(&si, &rd, &scene->camera, samp->spp,
                                       scene->disable_texture_filtering);

        PbrtBSDF bsdf = {};
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        if (scene->force_diffuse) {
            Float uc = samp->get_1d(samp->ctx);
            Vec2f u = samp->get_2d(samp->ctx);
            pbrt_bsdf_force_diffuse(&bsdf, si.wo, uc, u);
        }
        /* GetBSDF consumes the override samples even on a blocked portal path. */
        if (bounces == 0 && emitter && !pbrt_light_accepts_first_scatter(emitter, si.p))
            break;

        if (regularize && any_non_specular)
            pbrt_bsdf_regularize(&bsdf);

        *vertex = vertex_create_surface(&si, &bsdf, rd.ray.medium_id, beta, pdf_fwd, prev);
        if (++bounces >= max_depth)
            break;

        Vec3f wo = si.wo;
        Float uc   = samp->get_1d(samp->ctx);
        Vec2f u  = samp->get_2d(samp->ctx);
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u, mode, PBRT_RT_ALL, swl);
        if (!bs.valid)
            break;

        pdf_fwd = bs.pdf_is_proportional
                      ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, mode, PBRT_RT_ALL)
                      : bs.pdf;
        any_non_specular |= !bxdf_is_specular(bs.flags);

        /* #385 Site 1: Veach CorrectShadingNormal on RandomWalk surface bounce */
        Float csn = correct_shading_normal(si.n, si.shading.n, wo, bs.wi, mode);
        beta *= pbrt_surface_weight(bs.f, v3_abs_dot_normal(bs.wi, si.shading.n), bs.pdf) * csn;
        rd = pbrt_si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);

        PbrtTransportMode rev_mode = (mode == PBRT_TRANSPORT_RADIANCE)
                                         ? PBRT_TRANSPORT_IMPORTANCE
                                         : PBRT_TRANSPORT_RADIANCE;
        Float pdf_rev = pbrt_bsdf_pdf(&bsdf, bs.wi, wo, rev_mode, PBRT_RT_ALL);
        if (bxdf_is_specular(bs.flags)) {
            vertex->delta = true;
            pdf_rev = pdf_fwd = PBRT_F(0.0);
        }
        prev->pdf_rev = vertex_convert_density(vertex, pdf_rev, prev);
    }
    return bounces;
}

static i32 bdpt_gen_camera_subpath(const PbrtScene *scene, RayDiff rd,
                                   SampledWavelengths *swl, BDPTGenericSampler *samp,
                                   i32 max_depth, Float pdf_dir,
                                   PbrtBDPTVertex *path, bool regularize, i64 *ray_count) {
    if (max_depth <= 0) return 0;
    path[0] = vertex_create_camera_ray(&scene->camera, rd.ray);
    if (pdf_dir == 0) pbrt_camera_pdf_we(&scene->camera, rd.ray, nullptr, &pdf_dir);
    return bdpt_random_walk(scene, swl, rd, samp, spec_splat(1), pdf_dir,
                            max_depth - 1, PBRT_TRANSPORT_RADIANCE, nullptr,
                            path + 1, regularize, ray_count) + 1;
}

i32 pbrt_bdpt_gen_light_subpath(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                SampledWavelengths *swl, BDPTGenericSampler *samp,
                                i32 max_depth, Float time,
                                PbrtBDPTVertex *path, bool regularize, i64 *ray_count) {
    if (max_depth <= 0 || scene->n_lights <= 0) return 0;

    i32 lid = -1;
    Float light_pmf = PBRT_F(0.0);
    if (!pbrt_light_sampler_sample_no_ctx(power_ls, samp->get_1d(samp->ctx), &lid, &light_pmf) ||
        lid < 0 || lid >= scene->n_lights || !(light_pmf > PBRT_F(0.0)))
        return 0;

    const PbrtLight *light = &scene->lights[lid];
    Vec2f ul0 = samp->get_2d(samp->ctx);
    Vec2f ul1 = samp->get_2d(samp->ctx);
    PbrtLightLeSample les = pbrt_light_sample_le(light, ul0, ul1, swl, time,
                                                 pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!les.valid || !(les.pdf_pos > PBRT_F(0.0)) || !(les.pdf_dir > PBRT_F(0.0)) ||
        !spec_valid_nonzero(les.L))
        return 0;

    Float p_l = light_pmf * les.pdf_pos;
    path[0] = vertex_create_light_le(light, lid, &les, p_l);

    Float abs_cos = les.has_surface_normal ? v3_abs_dot_normal(les.ray.d, les.n_light) : PBRT_F(1.0);
    SampledSpectrum beta = les.L * abs_cos / (p_l * les.pdf_dir);

    RayDiff rd = {};
    rd.ray = les.ray;
    rd.has_diffs = false;

    i32 n_verts = bdpt_random_walk(scene, swl, rd, samp, beta, les.pdf_dir,
                                   max_depth - 1, PBRT_TRANSPORT_IMPORTANCE, light,
                                   path + 1, regularize, ray_count);

    /* Correct subpath sampling densities for infinite / distant lights */
    if (path[0].is_infinite_light) {
        if (n_verts > 0) {
            path[1].pdf_fwd = les.pdf_pos;
            if (vertex_is_on_surface(&path[1]))
                path[1].pdf_fwd *= v3_abs_dot_normal(les.ray.d, path[1].ng);
        }
        path[0].pdf_fwd = infinite_light_density(scene, power_ls, les.ray.d);
    }
    return n_verts + 1;
}

/* ============================================================================
 * 5. Geometry Term G, MISWeight (#552 / #347), & ConnectBDPT (#385)
 * ============================================================================ */

static SampledSpectrum bdpt_g(const PbrtScene *scene, BDPTGenericSampler *samp,
                              const PbrtBDPTVertex *v0, const PbrtBDPTVertex *v1,
                              const SampledWavelengths *swl, i64 *ray_count) {
    Vec3f d = v3_sub(v0->p, v1->p);
    Float l2 = v3_len_sq(d);
    if (!(l2 > PBRT_F(0.0))) return spec_zero();
    Float g = PBRT_F(1.0) / l2;
    d = v3_scale(d, cf_sqrt(g));
    if (vertex_is_on_surface(v0)) g *= v3_abs_dot_normal(v0->ns, d);
    if (vertex_is_on_surface(v1)) g *= v3_abs_dot_normal(v1->ns, d);
    if (!(g > PBRT_F(0.0))) return spec_zero();

    SampledSpectrum tr = trace_tr_visibility(scene, samp, v0, v1, swl, ray_count);
    return tr * spec_splat(g);
}

static PbrtLightSampleCtx bdpt_light_context(const PbrtBDPTVertex *v, Vec3f wo_camera) {
    if (!vertex_is_on_surface(v)) return pbrt_light_ctx_point(v->p, v->time);
    PbrtLightSampleCtx ctx = pbrt_light_ctx_surface(v->p, v->p_err, v->ng, v->ns, v->time);
    if (v->kind == BDPT_VERTEX_SURFACE) {
        u32 flags = pbrt_bsdf_flags(&v->bsdf);
        if (bxdf_is_reflective(flags) && !bxdf_is_transmissive(flags))
            pbrt_light_ctx_offset(&ctx, wo_camera);
        else if (bxdf_is_transmissive(flags) && !bxdf_is_reflective(flags))
            pbrt_light_ctx_offset(&ctx, v3_neg(wo_camera));
    }
    return ctx;
}

static bool bdpt_has_portal(const PbrtScene *scene) {
    for (i32 i = 0; i < scene->n_infinite_lights; ++i)
        if (scene->lights[scene->infinite_lights[i]].kind == PBRT_LIGHT_PORTAL_IMAGE_INFINITE)
            return true;
    return false;
}

static Float bdpt_direct_density(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                 PbrtLightSampleCtx ctx, Vec3f wi, i32 selected, Float sampled_pdf) {
    Float d = 0;
    for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
        i32 id = scene->infinite_lights[i];
        Float pdf = id == selected ? sampled_pdf : pbrt_light_pdf_li(&scene->lights[id], ctx, wi, false);
        d += pdf * pbrt_light_sampler_pmf_no_ctx(power_ls, id);
    }
    return d;
}

Float pbrt_bdpt_mis_weight(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                           PbrtBDPTVertex *light_verts, PbrtBDPTVertex *cam_verts,
                           PbrtBDPTVertex *sampled, const PbrtBDPTDirectSample *direct,
                           Float camera_pdf_dir, i32 s, i32 t, Float crop_splat_scale) {
    if (s + t == 2)
        return PBRT_F(1.0);

    PbrtBDPTVertex *qs       = (s == 1) ? sampled : (s > 0 ? &light_verts[s - 1] : nullptr);
    PbrtBDPTVertex *pt       = (t == 1) ? sampled : (t > 0 ? &cam_verts[t - 1]   : nullptr);
    PbrtBDPTVertex *qs_minus = (s > 1) ? &light_verts[s - 2] : nullptr;
    PbrtBDPTVertex *pt_minus = (t > 1) ? &cam_verts[t - 2]   : nullptr;

    /* Save mutated scalar fields to avoid copying full PbrtBDPTVertex structs */
    bool saved_pt_delta = false, saved_qs_delta = false;
    Float  saved_pt_rev = PBRT_F(0.0), saved_ptm_rev = PBRT_F(0.0);
    Float  saved_qs_rev = PBRT_F(0.0), saved_qsm_rev = PBRT_F(0.0);

    if (pt) {
        saved_pt_delta = pt->delta;
        pt->delta = false;
    }
    if (qs) {
        saved_qs_delta = qs->delta;
        qs->delta = false;
    }

    if (pt) {
        saved_pt_rev = pt->pdf_rev;
        pt->pdf_rev = (s > 0)
                          ? vertex_pdf(scene, qs, qs_minus, pt)
                          : vertex_pdf_light_origin(scene, power_ls, pt, pt_minus);
    }
    if (pt_minus) {
        saved_ptm_rev = pt_minus->pdf_rev;
        pt_minus->pdf_rev = (s > 0)
                                ? vertex_pdf(scene, pt, qs, pt_minus)
                                : vertex_pdf_light(scene, pt, pt_minus);
    }
    if (qs) {
        saved_qs_rev = qs->pdf_rev;
        qs->pdf_rev = t == 1 ? vertex_convert_density(pt, camera_pdf_dir, qs)
                            : vertex_pdf(scene, pt, pt_minus, qs);
    }
    if (qs_minus) {
        saved_qsm_rev = qs_minus->pdf_rev;
        qs_minus->pdf_rev = vertex_pdf(scene, qs, pt, qs_minus);
    }

    /* The ratios telescope through the emission density E. Only the s'=1
       strategy samples the receiver's visible portal window with density D. */
    const PbrtBDPTVertex *origin = s == 0 ? pt : (s == 1 ? sampled : &light_verts[0]);
    bool direct_possible = true;
    Float direct_factor = 1;
    if (origin->is_infinite_light && !vertex_is_delta_light(scene, origin) && bdpt_has_portal(scene)) {
        Float e = remap0(s == 0 ? origin->pdf_rev : origin->pdf_fwd);
        Float d;
        if (s == 1) {
            d = bdpt_direct_density(scene, power_ls, direct->ctx, direct->wi, origin->light_idx, direct->pdf);
        } else {
            const PbrtBDPTVertex *receiver = s == 0 ? pt_minus : &light_verts[1];
            Vec3f wi = s == 0 ? v3_neg(origin->ng) : receiver->wo;
            Vec3f wo = s == 0 ? receiver->wo : v3_sub(s == 2 ? pt->p : light_verts[2].p, receiver->p);
            d = bdpt_direct_density(scene, power_ls, bdpt_light_context(receiver, wo), wi, -1, 0);
        }
        direct_possible = d > 0;
        if (direct_possible) direct_factor = s == 1 ? e / d : d / e;
    }

    Float sum_ri = PBRT_F(0.0);

    /* Hypothetical strategies along the camera subpath (t >= 2 only) */
    Float ri = PBRT_F(1.0);
    for (i32 i = t - 1; i > 0; --i) {
        ri *= remap0(cam_verts[i].pdf_rev) / remap0(cam_verts[i].pdf_fwd);
        /* mmp/pbrt-v4#347: crop-window scaling for hypothetical t' == 1 strategy */
        if (i == 1) ri /= crop_splat_scale;
        if (!cam_verts[i].delta && !cam_verts[i - 1].delta) {
            if (s == 0 && i == t - 1) {
                if (direct_possible) sum_ri += ri * direct_factor;
            } else
                sum_ri += ri;
        }
    }

    /* Hypothetical strategies along the light subpath */
    ri = PBRT_F(1.0);
    for (i32 i = s - 1; i >= 0; --i) {
        const PbrtBDPTVertex *lv = (s == 1 && i == 0) ? sampled : &light_verts[i];
        ri *= remap0(lv->pdf_rev) / remap0(lv->pdf_fwd);
        bool delta_light_v = (i > 0) ? light_verts[i - 1].delta
                                     : vertex_is_delta_light(scene, lv);
        if (!lv->delta && !delta_light_v) {
            if (i == 1) {
                if (direct_possible) sum_ri += ri * direct_factor;
            } else
                sum_ri += ri;
        }
    }

    /* CRITICAL mmp/pbrt-v4#552 fix: multiply sumRi by crop_splat_scale when t == 1 */
    if (t == 1)
        sum_ri *= crop_splat_scale;

    /* Restore all temporarily modified fields */
    if (qs_minus) qs_minus->pdf_rev = saved_qsm_rev;
    if (qs)       qs->pdf_rev       = saved_qs_rev;
    if (pt_minus) pt_minus->pdf_rev = saved_ptm_rev;
    if (pt)       pt->pdf_rev       = saved_pt_rev;
    if (qs)       qs->delta         = saved_qs_delta;
    if (pt)       pt->delta         = saved_pt_delta;

    if (s == 1) {
        if (!direct_possible) return 0;
        sum_ri *= direct_factor;
    }
    Float w = PBRT_F(1.0) / (PBRT_F(1.0) + sum_ri);
    return (cf_isfinite(w) && w >= PBRT_F(0.0)) ? w : PBRT_F(0.0);
}

static SampledSpectrum bdpt_connect(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                    const SampledWavelengths *swl,
                                    PbrtBDPTVertex *light_verts, PbrtBDPTVertex *cam_verts,
                                    i32 s, i32 t, BDPTGenericSampler *samp,
                                    Float crop_splat_scale,
                                    Vec2f *out_p_raster, bool *out_has_p_raster,
                                    Float *out_mis_weight, i64 *ray_count) {
    if (out_has_p_raster) *out_has_p_raster = false;
    if (out_mis_weight)   *out_mis_weight   = PBRT_F(0.0);

    if (s < 0 || t < 1 || (s == 0 && t < 2) || (s == 1 && t == 1))
        return spec_zero();
    /* Ignore invalid connections when camera endpoint is an escaped/infinite light vertex */
    if (t > 1 && s != 0 && cam_verts[t - 1].kind == BDPT_VERTEX_LIGHT)
        return spec_zero();

    SampledSpectrum L = spec_zero();
    PbrtBDPTDirectSample direct = {};
    PbrtBDPTVertex sampled = {};
    Float camera_pdf_dir = 0;

    if (s == 0) {
        /* Interpret camera subpath directly as complete path hitting light */
        const PbrtBDPTVertex *pt = &cam_verts[t - 1];
        if (vertex_is_light(pt))
            L = pbrt_bdpt_vertex_le(scene, pt, &cam_verts[t - 2], swl) * pt->beta;

    } else if (t == 1) {
        /* Connect light subpath vertex qs directly to camera lens */
        const PbrtBDPTVertex *qs = &light_verts[s - 1];
        if (vertex_is_connectible(scene, qs)) {
            Vec2f u_cam = samp->get_2d(samp->ctx);
            PbrtCameraWiSample cs = {};
            if (pbrt_camera_sample_wi(&scene->camera, qs->p, qs->ng, qs->time, u_cam, &cs) &&
                cs.pdf > PBRT_F(0.0)) {
                if (out_p_raster)     *out_p_raster     = cs.p_raster;
                if (out_has_p_raster) *out_has_p_raster = true;

                sampled = vertex_create_camera_lens(&scene->camera, &cs);
                camera_pdf_dir = cs.pdf_dir;
                L = qs->beta * vertex_f(qs, &sampled, PBRT_TRANSPORT_IMPORTANCE) * sampled.beta;
                if (vertex_is_on_surface(qs)) {
                    L *= v3_abs_dot_normal(cs.wi, qs->ns);
                    /* #385 Site 2: Veach CorrectShadingNormal for t == 1 light vertex */
                    if (qs->kind == BDPT_VERTEX_SURFACE)
                        L *= correct_shading_normal(qs->ng, qs->ns, qs->wo, cs.wi,
                                                    PBRT_TRANSPORT_IMPORTANCE);
                }
                if (spec_valid_nonzero(L)) {
                    SampledSpectrum tr = trace_tr_visibility(scene, samp, qs, &sampled, swl, ray_count);
                    /* mmp/pbrt-v4#347: crop-window splat scaling */
                    L *= tr;
                    L *= crop_splat_scale;
                }
            }
        }

    } else if (s == 1) {
        /* Sample point on a light source and connect to camera subpath vertex pt */
        const PbrtBDPTVertex *pt = &cam_verts[t - 1];
        if (vertex_is_connectible(scene, pt) && scene->n_lights > 0) {
            i32 lid = -1;
            Float p_l = PBRT_F(0.0);
            if (pbrt_light_sampler_sample_no_ctx(power_ls, samp->get_1d(samp->ctx), &lid, &p_l) &&
                lid >= 0 && lid < scene->n_lights && p_l > PBRT_F(0.0)) {
                PbrtLightSampleCtx ctx = bdpt_light_context(pt, pt->wo);

                /* allow_incomplete_pdf = false for bidirectional consistency */
                PbrtLightLiSample ls = pbrt_light_sample_li(&scene->lights[lid], ctx,
                                                            samp->get_2d(samp->ctx), swl, false,
                                                            pbrt_tex_eval_alpha,
                                                            (void *)&scene->textures);
                if (ls.valid && spec_valid_nonzero(ls.L) && ls.pdf > PBRT_F(0.0)) {
                    if (pbrt_bdpt_area_backface(&scene->lights[lid], pt->p, &ls))
                        return spec_zero();
                    direct = (PbrtBDPTDirectSample){ctx, ls.wi, ls.pdf};
                    sampled = vertex_create_light_li(&scene->lights[lid], lid, &ls, pt->time,
                                                     ls.L / spec_splat(ls.pdf * p_l));
                    sampled.pdf_fwd = vertex_pdf_light_origin(scene, power_ls, &sampled, pt);
                    L = pt->beta * vertex_f(pt, &sampled, PBRT_TRANSPORT_RADIANCE) * sampled.beta;
                    if (vertex_is_on_surface(pt))
                        L *= v3_abs_dot_normal(ls.wi, pt->ns);
                    if (spec_valid_nonzero(L)) {
                        L *= trace_tr_visibility(scene, samp, pt, &sampled, swl, ray_count);
                    }
                }
            }
        }

    } else {
        /* General bidirectional connection: s > 1 && t > 1 */
        const PbrtBDPTVertex *qs = &light_verts[s - 1];
        const PbrtBDPTVertex *pt = &cam_verts[t - 1];
        if (vertex_is_connectible(scene, qs) && vertex_is_connectible(scene, pt)) {
            L = qs->beta * vertex_f(qs, pt, PBRT_TRANSPORT_IMPORTANCE) *
                vertex_f(pt, qs, PBRT_TRANSPORT_RADIANCE) * pt->beta;
            if (spec_valid_nonzero(L)) {
                /* #385 Site 3: Veach CorrectShadingNormal for general light-subpath surface vertex */
                if (qs->kind == BDPT_VERTEX_SURFACE) {
                    Vec3f wi = v3_norm(v3_sub(pt->p, qs->p));
                    L *= correct_shading_normal(qs->ng, qs->ns, qs->wo, wi,
                                                PBRT_TRANSPORT_IMPORTANCE);
                }
                if (spec_valid_nonzero(L))
                    L *= bdpt_g(scene, samp, qs, pt, swl, ray_count);
            }
        }
    }

    if (!spec_valid_nonzero(L))
        return spec_zero();

    Float mis_w = pbrt_bdpt_mis_weight(scene, power_ls, light_verts, cam_verts,
                                      &sampled, &direct, camera_pdf_dir, s, t, crop_splat_scale);
    if (out_mis_weight) *out_mis_weight = mis_w;
    L *= spec_splat(mis_w);
    return spec_valid_nonzero(L) ? L : spec_zero();
}

/* ============================================================================
 * 6. pbrt_integrate_bdpt — Bidirectional Path Tracing Integrator
 * ============================================================================ */

PBRT_INLINE i32 bdpt_buffer_index(i32 s, i32 t) {
    i32 above = s + t - 2;
    return s + above * (5 + above) / 2;
}

typedef struct BDPTTileCtx {
    PbrtScene              *scene;
    const PbrtLightSampler *power_ls;
    PbrtFilm               *weight_films;
    i32                     spp;
    i32                     max_depth;
    i32                     seed;
    Float                     crop_splat_scale;
    bool                    regularize;
    bool                    disable_pixel_jitter;
    bool                    disable_wavelength_jitter;
    bool                    visualize_weights;
    _Atomic i64             total_rays;
    _Atomic i64             samples_completed;
} BDPTTileCtx;

static void bdpt_tile_worker(i32 x0, i32 y0, i32 x1, i32 y1, i32 tid, void *raw) {
    (void)tid;
    BDPTTileCtx *ctx   = (BDPTTileCtx *)raw;
    PbrtScene   *scene = ctx->scene;
    i32 max_depth      = ctx->max_depth;
    i32 max_cam        = max_depth + 2;
    i32 max_light      = max_depth + 1;

    PbrtBDPTVertex stack_cam[64];
    PbrtBDPTVertex stack_light[64];
    PbrtBDPTVertex *cam_verts   = (max_cam <= 64)   ? stack_cam
                                                    : (PbrtBDPTVertex *)sys_alloc((usize)max_cam * sizeof(PbrtBDPTVertex));
    PbrtBDPTVertex *light_verts = (max_light <= 64) ? stack_light
                                                    : (PbrtBDPTVertex *)sys_alloc((usize)max_light * sizeof(PbrtBDPTVertex));
    if (!cam_verts || !light_verts) {
        if (cam_verts && cam_verts != stack_cam) sys_free(cam_verts);
        if (light_verts && light_verts != stack_light) sys_free(light_verts);
        return;
    }

    PbrtSampler samp = {};
    init_worker_sampler(&samp, scene, ctx->spp, ctx->seed);
    BDPTGenericSampler gsamp = {
        .ctx    = &samp,
        .get_1d = pbrt_samp_get_1d,
        .get_2d = pbrt_samp_get_2d,
        .spp    = ctx->spp,
    };

    Float rd_scale = cf_max(PBRT_F(0.125), PBRT_F(1.0) / cf_sqrt((Float)ctx->spp));
    i64 local_rays = 0;
    i64 local_samples = 0;

    for (i32 py = y0; py < y1; ++py) {
        for (i32 px = x0; px < x1; ++px) {
            Point2i p_pixel = pt2i(px, py);
            for (i32 s_idx = 0; s_idx < ctx->spp; ++s_idx) {
                pbrt_sampler_start_pixel(&samp, p_pixel, s_idx, 0);

                Float lu = pbrt_sampler_get_1d(&samp);
                if (ctx->disable_wavelength_jitter) lu = PBRT_F(0.5);
                SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene->film, lu);

                PbrtCameraSample cs = pbrt_get_camera_sample(&scene->film.filter, &samp, p_pixel, ctx->disable_pixel_jitter);
                RayDiff rd = {};
                Float pdf_dir;
                Float cam_w = pbrt_camera_generate_ray_diff_pdf(&scene->camera, cs, &swl, &rd, &pdf_dir);
                i32 n_cam = 1;
                if (cam_w > 0) {
                    if (!ctx->disable_pixel_jitter && rd.has_diffs)
                        ray_diff_scale(&rd, rd_scale);
                    n_cam = bdpt_gen_camera_subpath(scene, rd, &swl, &gsamp, max_cam, pdf_dir,
                                                     cam_verts, ctx->regularize, &local_rays);
                } else {
                    // A rejected camera ray still allows an independently sampled t=1 connection.
                    cam_verts[0] = camera_endpoint(&scene->camera, cs.time);
                }
                i32 n_light = pbrt_bdpt_gen_light_subpath(
                    scene, ctx->power_ls, &swl, &gsamp, max_light, cam_verts[0].time,
                    light_verts, ctx->regularize, &local_rays);
                // Direct lighting (s=1) is independent of the emitted light path.
                i32 light_limit = i32_max(n_light, 1);
                i32 last_camera = ctx->weight_films ? max_cam : n_cam;
                SampledSpectrum L = spec_zero();
                for (i32 t = 1; t <= last_camera; ++t) {
                    i32 last_light = ctx->weight_films && t > 1 ? max_cam - t : light_limit;
                    for (i32 s = 0; s <= last_light; ++s) {
                        i32 depth = t + s - 2;
                        if ((s == 1 && t == 1) || depth < 0 || depth > max_depth) continue;

                        Vec2f p_new = {};
                        bool has_p_new = false;
                        Float mis_w = 0;
                        SampledSpectrum path = spec_zero();
                        if (t <= n_cam && s <= light_limit)
                            path = bdpt_connect(scene, ctx->power_ls, &swl, light_verts, cam_verts,
                                                s, t, &gsamp, ctx->crop_splat_scale, &p_new, &has_p_new,
                                                &mis_w, &local_rays);

                        if (ctx->weight_films) {
                            PbrtFilm *wf = &ctx->weight_films[bdpt_buffer_index(s, t)];
                            if (wf->rgb_pixels) {
                                SampledSpectrum value = path;
                                if (!ctx->visualize_weights && mis_w != 0) value /= mis_w;
                                if (t == 1) {
                                    if (has_p_new && spec_valid_nonzero(value))
                                        pbrt_film_add_splat(wf, p_new, value, &swl);
                                } else {
                                    // Include zero samples in each strategy's filter denominator.
                                    pbrt_film_add_sample(wf, p_pixel, value * cam_w, &swl, nullptr, cs.filter_weight);
                                }
                            }
                        }
                        if (t != 1) L += path;
                        else if (has_p_new && spec_valid_nonzero(path))
                            pbrt_film_add_splat(&scene->film, p_new, path, &swl);
                    }
                }
                L *= cam_w;
                if (spec_has_nan(L) || !cf_isfinite(pbrt_swl_to_y(L, &swl)))
                    L = spec_zero();
                pbrt_film_add_sample(&scene->film, p_pixel, L, &swl, nullptr, cs.filter_weight);
                ++local_samples;
            }
        }
    }

    pbrt_sampler_destroy(&samp);
    if (cam_verts != stack_cam) sys_free(cam_verts);
    if (light_verts != stack_light) sys_free(light_verts);

    atomic_fetch_add_explicit(&ctx->total_rays, local_rays, memory_order_relaxed);
    atomic_fetch_add_explicit(&ctx->samples_completed, local_samples, memory_order_relaxed);
}

bool pbrt_integrate_bdpt(PbrtScene *scene, const PbrtSceneOptions *opts,
                         PbrtRenderStats *out_stats) {
    f64 t0 = sys_time_sec();
    if (out_stats) memset(out_stats, 0, sizeof(*out_stats));
    if (!scene) return false;

    ensure_worker_pool(opts);

    i32 spp = pbrt_scene_render_spp(scene, opts);
    i32 max_depth = scene->integrator.max_depth >= 0 ? scene->integrator.max_depth : 5;
    bool vis_strat = scene->integrator.visualize_strategies;
    bool vis_wt    = scene->integrator.visualize_weights;
    if ((vis_strat || vis_wt) && max_depth > 5)
        max_depth = 5;

    i32 seed = pbrt_scene_sampler_seed(scene, opts);

    /* BDPT uses PowerLightSampler (context-less light sampling matching pbrt-v4) */
    PbrtLightSampler power_ls = {};
    pbrt_light_sampler_init(&power_ls, PBRT_LSAMPLER_POWER, scene->lights, scene->n_lights);

    const char *image_error = nullptr;
    char image_name[64];
    PbrtFilm *weight_films = nullptr;
    i32 n_weight_films = 0;
    if (vis_strat || vis_wt) {
        n_weight_films = (1 + max_depth) * (6 + max_depth) / 2;
        weight_films = (PbrtFilm *)sys_alloc_zero((usize)n_weight_films * sizeof(PbrtFilm));
        for (i32 depth = 0; depth <= max_depth; ++depth) {
            for (i32 s = 0; s <= depth + 2; ++s) {
                i32 t = depth + 2 - s;
                if (t == 0 || (s == 1 && t == 1)) continue;
                i32 bi = bdpt_buffer_index(s, t);
                if (!weight_films || !pbrt_film_init_matching_rgb(&weight_films[bi], &scene->film)) {
                    c_snprintf(image_name, sizeof(image_name), "bdpt_d%02d_s%02d_t%02d.exr", depth, s, t);
                    image_error = "could not allocate strategy film";
                    goto done;
                }
            }
        }
    }

    BDPTTileCtx ctx = {
        .scene                     = scene,
        .power_ls                  = &power_ls,
        .weight_films              = weight_films,
        .spp                       = spp,
        .max_depth                 = max_depth,
        .seed                      = seed,
        .crop_splat_scale          = bdpt_crop_splat_scale(&scene->film),
        .regularize                = scene->integrator.regularize,
        .disable_pixel_jitter      = (opts && opts->disable_pixel_jitter) ||
                                     scene->disable_pixel_jitter,
        .disable_wavelength_jitter = (opts && opts->disable_wavelength_jitter) ||
                                     scene->disable_wavelength_jitter,
        .visualize_weights         = vis_wt,
        .total_rays                = 0,
        .samples_completed         = 0,
    };

    Bounds2i pb = scene->film.pixel_bounds;
    sys_parallel_for_2d(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y, 16, 16,
                        bdpt_tile_worker, &ctx);

    Float inv_spp = PBRT_F(1.0) / (Float)spp;

    if (weight_films) {
        for (i32 depth = 0; depth <= max_depth; ++depth) {
            for (i32 s = 0; s <= depth + 2; ++s) {
                i32 t = depth + 2 - s;
                if (t == 0 || (s == 1 && t == 1)) continue;
                i32 bi = bdpt_buffer_index(s, t);
                c_snprintf(image_name, sizeof(image_name), "bdpt_d%02d_s%02d_t%02d.exr", depth, s, t);
                image_error = pbrt_film_write_error(&weight_films[bi], image_name, inv_spp, false);
                if (image_error) goto done;
            }
        }
    }

    if (out_stats) {
        out_stats->render_time_sec   = sys_time_sec() - t0;
        out_stats->total_rays        = atomic_load_explicit(&ctx.total_rays, memory_order_relaxed);
        out_stats->samples_completed = atomic_load_explicit(&ctx.samples_completed, memory_order_relaxed);
        out_stats->splat_scale       = inv_spp;
    }

done:
    if (weight_films) {
        for (i32 i = 0; i < n_weight_films; ++i) pbrt_film_destroy(&weight_films[i]);
        sys_free(weight_films);
    }
    pbrt_light_sampler_destroy(&power_ls);
    if (image_error) c_eprintf("pbrt: failed to write image \"%s\": %s\n", image_name, image_error);
    return image_error == nullptr;
}

/* ============================================================================
 * 7. pbrt_integrate_lightpath — LightPath Integrator (Exact pbrt-v4 + #385)
 * ============================================================================ */

typedef struct LightPathTileCtx {
    PbrtScene              *scene;
    const PbrtLightSampler *power_ls;
    i32                     spp;
    i32                     max_depth;
    i32                     seed;
    Float                     crop_splat_scale;
    bool                    disable_pixel_jitter;
    bool                    disable_wavelength_jitter;
    _Atomic i64             total_rays;
    _Atomic i64             samples_completed;
} LightPathTileCtx;

static void lightpath_tile_worker(i32 x0, i32 y0, i32 x1, i32 y1, i32 tid, void *raw) {
    (void)tid;
    LightPathTileCtx *ctx = (LightPathTileCtx *)raw;
    PbrtScene *scene      = ctx->scene;

    PbrtSampler samp = {};
    init_worker_sampler(&samp, scene, ctx->spp, ctx->seed);

    i64 local_rays = 0;
    i64 local_samples = 0;

    for (i32 py = y0; py < y1; ++py) {
        for (i32 px = x0; px < x1; ++px) {
            Point2i p_pixel = pt2i(px, py);
            for (i32 s_idx = 0; s_idx < ctx->spp; ++s_idx) {
                pbrt_sampler_start_pixel(&samp, p_pixel, s_idx, 0);
                ++local_samples;

                // Sample a directly visible environment with the camera, then
                // restart the same sample to preserve the light path dimensions.
                if (scene->n_infinite_lights) {
                    Float u = pbrt_sampler_get_1d(&samp);
                    if (ctx->disable_wavelength_jitter) u = PBRT_F(0.5);
                    SampledWavelengths lambda = pbrt_film_sample_wavelengths(&scene->film, u);
                    PbrtCameraSample cs = pbrt_get_camera_sample(&scene->film.filter, &samp, p_pixel, ctx->disable_pixel_jitter);
                    SampledSpectrum sky = spec_zero();
                    RayDiff ray = {};
                    Float weight = pbrt_camera_generate_ray(&scene->camera, cs, &lambda, &ray.ray);
                    while (weight > 0) {
                        SurfaceInteraction si = {};
                        Float t_hit;
                        ++local_rays;
                        if (!pbrt_scene_intersect(scene, ray.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit)) {
                            for (i32 i = 0; i < scene->n_infinite_lights; ++i)
                                sky += weight * pbrt_light_le(&scene->lights[scene->infinite_lights[i]], ray.ray, &lambda);
                            break;
                        }
                        if (!pbrt_material_is_transparent(&scene->materials, si.material_id)) break;
                        si_skip_intersection(&si, &ray, t_hit);
                    }
                    pbrt_film_add_sample(&scene->film, p_pixel, sky, &lambda, nullptr, cs.filter_weight);
                    pbrt_sampler_start_pixel(&samp, p_pixel, s_idx, 0);
                }

                Float lu = pbrt_sampler_get_1d(&samp);
                if (ctx->disable_wavelength_jitter) lu = PBRT_F(0.5);
                SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene->film, lu);

                i32 lid = -1;
                Float p_l = PBRT_F(0.0);
                if (!pbrt_light_sampler_sample_no_ctx(ctx->power_ls, pbrt_sampler_get_1d(&samp),
                                                      &lid, &p_l) ||
                    lid < 0 || lid >= scene->n_lights || !(p_l > PBRT_F(0.0)))
                    continue;

                const PbrtLight *light = &scene->lights[lid];
                Float time  = pbrt_camera_sample_time(&scene->camera, pbrt_sampler_get_1d(&samp));
                Vec2f ul0 = pbrt_sampler_get_2d(&samp);
                Vec2f ul1 = pbrt_sampler_get_2d(&samp);
                PbrtLightLeSample les = pbrt_light_sample_le(light, ul0, ul1, &swl, time,
                                                             pbrt_tex_eval_alpha,
                                                             (void *)&scene->textures);
                if (!les.valid || !(les.pdf_pos > PBRT_F(0.0)) || !(les.pdf_dir > PBRT_F(0.0)) ||
                    !spec_valid_nonzero(les.L))
                    continue;

                /* Directly visible emissive light source (t == 1, s == 1) */
                if (les.has_surface_normal && light->type == PBRT_LTYPE_AREA) {
                    Vec2f u_cam = pbrt_sampler_get_2d(&samp);
                    PbrtCameraWiSample cs = {};
                    if (pbrt_camera_sample_wi(&scene->camera, les.p_light, les.n_light,
                                              time, u_cam, &cs) && cs.pdf > PBRT_F(0.0)) {
                        SampledSpectrum Le = pbrt_light_l_area(light, les.p_light, les.n_light,
                                                               les.uv_light, cs.wi, &swl,
                                                               nullptr, nullptr);
                        Float abs_cos_l = v3_abs_dot_normal(les.n_light, cs.wi);
                        if (spec_valid_nonzero(Le) && abs_cos_l > PBRT_F(0.0)) {
                            if (pbrt_surface_unoccluded(scene, les.p_light, les.p_light_err,
                                                        les.n_light, cs.p_lens, vec3(0, 0, 0),
                                                        cs.n_lens, time, &local_rays)) {
                                /* Unbiased area-density estimator matching les.pdf_pos */
                                SampledSpectrum L = Le * abs_cos_l * cs.Wi / (p_l * les.pdf_pos * cs.pdf);
                                L *= ctx->crop_splat_scale;
                                if (spec_valid_nonzero(L))
                                    pbrt_film_add_splat(&scene->film, cs.p_raster, L, &swl);
                            }
                        }
                    }
                }

                /* Trace light path bounces */
                i32 depth = 0;
                RayDiff rd = {};
                rd.ray = les.ray;
                rd.has_diffs = false;

                Float abs_cos = les.has_surface_normal ? v3_abs_dot_normal(les.ray.d, les.n_light) : PBRT_F(1.0);
                SampledSpectrum beta = les.L * abs_cos / (p_l * les.pdf_pos * les.pdf_dir);

                while (spec_valid_nonzero(beta)) {
                    SurfaceInteraction si = {};
                    Float t_hit = PBRT_INF;
                    ++local_rays;
                    if (!pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH,
                                              &si, &t_hit))
                        break;

                    if (pbrt_material_is_transparent(&scene->materials, si.material_id)) {
                        si_skip_intersection(&si, &rd, t_hit);
                        continue;
                    }
                    pbrt_si_compute_differentials(&si, &rd, &scene->camera, ctx->spp,
                                                   scene->disable_texture_filtering);

                    PbrtBSDF bsdf = {};
                    if (!pbrt_scene_sampled_bsdf(scene, &si, &swl, &samp, &bsdf, nullptr)) {
                        si_skip_intersection(&si, &rd, t_hit);
                        continue;
                    }

                    if (depth == 0 && !pbrt_light_accepts_first_scatter(light, si.p))
                        break;
                    if (depth++ == ctx->max_depth)
                        break;

                    /* Connect surface vertex directly to camera (t == 1) */
                    Vec2f u_cam = pbrt_sampler_get_2d(&samp);
                    PbrtCameraWiSample cs = {};
                    if (pbrt_camera_sample_wi(&scene->camera, si.p, si.n, si.time, u_cam, &cs) &&
                        cs.pdf > PBRT_F(0.0)) {
                        /* #385 Site 4: Veach CorrectShadingNormal on LightPath camera connection */
                        Float csn = correct_shading_normal(si.n, si.shading.n, si.wo, cs.wi,
                                                         PBRT_TRANSPORT_IMPORTANCE);
                        SampledSpectrum f_val = pbrt_bsdf_f(&bsdf, si.wo, cs.wi,
                                                            PBRT_TRANSPORT_IMPORTANCE);
                        SampledSpectrum L = beta * f_val * v3_abs_dot_normal(cs.wi, si.shading.n) * csn *
                                            cs.Wi / cs.pdf;
                        L *= ctx->crop_splat_scale;
                        if (spec_valid_nonzero(L) &&
                            pbrt_surface_unoccluded(scene, si.p, si.p_err, si.n,
                                                    cs.p_lens, vec3(0, 0, 0), cs.n_lens,
                                                    si.time, &local_rays))
                            pbrt_film_add_splat(&scene->film, cs.p_raster, L, &swl);
                    }

                    /* Sample BSDF for next bounce */
                    Float uc  = pbrt_sampler_get_1d(&samp);
                    Vec2f u = pbrt_sampler_get_2d(&samp);
                    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, si.wo, uc, u,
                                                       PBRT_TRANSPORT_IMPORTANCE,
                                                       PBRT_RT_ALL, &swl);
                    if (!bs.valid)
                        break;

                    /* #385 Site 5: Veach CorrectShadingNormal on LightPath surface bounce */
                    Float csn = correct_shading_normal(si.n, si.shading.n, si.wo, bs.wi,
                                                     PBRT_TRANSPORT_IMPORTANCE);
                    beta *= pbrt_surface_weight(bs.f, v3_abs_dot_normal(bs.wi, si.shading.n), bs.pdf) * csn;
                    rd = pbrt_si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);
                }
            }
        }
    }

    pbrt_sampler_destroy(&samp);
    atomic_fetch_add_explicit(&ctx->total_rays, local_rays, memory_order_relaxed);
    atomic_fetch_add_explicit(&ctx->samples_completed, local_samples, memory_order_relaxed);
}

void pbrt_integrate_lightpath(PbrtScene *scene, const PbrtSceneOptions *opts,
                              PbrtRenderStats *out_stats) {
    f64 t0 = sys_time_sec();
    if (out_stats) memset(out_stats, 0, sizeof(*out_stats));
    if (!scene) return;

    ensure_worker_pool(opts);

    i32 spp = pbrt_scene_render_spp(scene, opts);
    i32 max_depth = scene->integrator.max_depth >= 0 ? scene->integrator.max_depth : 5;
    i32 seed = pbrt_scene_sampler_seed(scene, opts);

    if (scene->n_lights <= 0) {
        if (out_stats) {
            out_stats->render_time_sec = sys_time_sec() - t0;
            out_stats->splat_scale     = PBRT_F(1.0) / (Float)spp;
        }
        return;
    }

    PbrtLightSampler power_ls = {};
    pbrt_light_sampler_init(&power_ls, PBRT_LSAMPLER_POWER, scene->lights, scene->n_lights);

    LightPathTileCtx ctx = {
        .scene                     = scene,
        .power_ls                  = &power_ls,
        .spp                       = spp,
        .max_depth                 = max_depth,
        .seed                      = seed,
        .crop_splat_scale          = bdpt_crop_splat_scale(&scene->film),
        .disable_pixel_jitter      = (opts && opts->disable_pixel_jitter) || scene->disable_pixel_jitter,
        .disable_wavelength_jitter = (opts && opts->disable_wavelength_jitter) ||
                                     scene->disable_wavelength_jitter,
        .total_rays                = 0,
        .samples_completed         = 0,
    };

    Bounds2i pb = scene->film.pixel_bounds;
    sys_parallel_for_2d(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y, 16, 16,
                        lightpath_tile_worker, &ctx);

    pbrt_light_sampler_destroy(&power_ls);

    if (out_stats) {
        out_stats->render_time_sec   = sys_time_sec() - t0;
        out_stats->total_rays        = atomic_load_explicit(&ctx.total_rays, memory_order_relaxed);
        out_stats->samples_completed = atomic_load_explicit(&ctx.samples_completed, memory_order_relaxed);
        out_stats->splat_scale       = PBRT_F(1.0) / (Float)spp;
    }
}

/* ============================================================================
 * 8. pbrt_integrate_mlt — Primary Sample Space Multiplexed MLT (Exact pbrt-v4)
 * ============================================================================ */

enum {
    MLT_STREAM_CAMERA     = 0,
    MLT_STREAM_LIGHT      = 1,
    MLT_STREAM_CONNECTION = 2,
    MLT_NUM_STREAMS       = 3
};

typedef struct MLTPrimarySample {
    Float value;
    i64 last_mod_iter;
    Float value_backup;
    i64 mod_backup;
} MLTPrimarySample;

typedef struct MLTSampler {
    PbrtRNG           rng;
    Float               sigma;
    Float               large_step_prob;
    i32               stream_count;
    MLTPrimarySample *X;
    i32               X_len;
    i32               X_cap;
    i64               current_iter;
    bool              large_step;
    i64               last_large_step_iter;
    i32               stream_idx;
    i32               sample_idx;
    i32               mutations_per_pixel;
} MLTSampler;

static void mlt_sampler_init(MLTSampler *ms, i32 mutations_per_pixel, u64 rng_seq_idx,
                             i32 seed, Float sigma, Float large_step_prob, i32 stream_count) {
    memset(ms, 0, sizeof(*ms));
    u64 seq = pbrt_mix_bits(rng_seq_idx) ^ pbrt_mix_bits((u64)(i64)seed);
    pbrt_rng_set_sequence(&ms->rng, seq, pbrt_mix_bits(seq));
    ms->sigma                = sigma;
    ms->large_step_prob      = large_step_prob;
    ms->stream_count         = stream_count;
    ms->current_iter         = 0;
    ms->large_step           = true;
    ms->last_large_step_iter = 0;
    ms->mutations_per_pixel  = mutations_per_pixel;
}

static void mlt_sampler_destroy(MLTSampler *ms) {
    sys_free(ms->X);
    ms->X     = nullptr;
    ms->X_len = 0;
    ms->X_cap = 0;
}

static void mlt_sampler_start_iteration(MLTSampler *ms) {
    ++ms->current_iter;
    ms->large_step = (pbrt_rng_float(&ms->rng) < ms->large_step_prob);
}

static void mlt_sampler_accept(MLTSampler *ms) {
    if (ms->large_step)
        ms->last_large_step_iter = ms->current_iter;
}

static void mlt_sampler_reject(MLTSampler *ms) {
    for (i32 i = 0; i < ms->X_len; ++i) {
        if (ms->X[i].last_mod_iter == ms->current_iter) {
            ms->X[i].value         = ms->X[i].value_backup;
            ms->X[i].last_mod_iter = ms->X[i].mod_backup;
        }
    }
    --ms->current_iter;
}

static void mlt_sampler_start_stream(MLTSampler *ms, i32 stream_idx) {
    ms->stream_idx = stream_idx;
    ms->sample_idx = 0;
}

/* v4 util/math.h ErfInv (https://stackoverflow.com/a/49743348). Bound
 * the argument of log, not the sampled quantile: u=0 is a valid draw. */
PBRT_INLINE Float mlt_erf_inv(Float a) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    return c_erfinv(a);
#else
    Float t = cf_log(cf_max(cf_fma(a, -a, PBRT_F(1.0)), PBRT_FLOAT_MIN));
    Float p;
    if (t < -PBRT_F(6.125)) {
        p = PBRT_F(3.03697567e-10);
        p = cf_fma(p, t, PBRT_F(2.93243101e-8));
        p = cf_fma(p, t, PBRT_F(1.22150334e-6));
        p = cf_fma(p, t, PBRT_F(2.84108955e-5));
        p = cf_fma(p, t, PBRT_F(3.93552968e-4));
        p = cf_fma(p, t, PBRT_F(3.02698812e-3));
        p = cf_fma(p, t, PBRT_F(4.83185798e-3));
        p = cf_fma(p, t, -PBRT_F(2.64646143e-1));
        p = cf_fma(p, t, PBRT_F(8.40016484e-1));
    } else {
        p = PBRT_F(5.43877832e-9);
        p = cf_fma(p, t, PBRT_F(1.43286059e-7));
        p = cf_fma(p, t, PBRT_F(1.22775396e-6));
        p = cf_fma(p, t, PBRT_F(1.12962631e-7));
        p = cf_fma(p, t, -PBRT_F(5.61531961e-5));
        p = cf_fma(p, t, -PBRT_F(1.47697705e-4));
        p = cf_fma(p, t, PBRT_F(2.31468701e-3));
        p = cf_fma(p, t, PBRT_F(1.15392562e-2));
        p = cf_fma(p, t, -PBRT_F(2.32015476e-1));
        p = cf_fma(p, t, PBRT_F(8.86226892e-1));
    }
    return a * p;
#endif
}

PBRT_INLINE Float mlt_small_step_mutate(PbrtRNG *rng, Float v_in, Float eff_sigma) {
    Float u = pbrt_rng_float(rng);
    Float z = PBRT_F(2.0) * u - PBRT_F(1.0);
    Float delta = PBRT_SQRT2 * eff_sigma * mlt_erf_inv(z);
    Float v = v_in + delta;
    v -= cf_floor(v);
    if (!cf_isfinite(v)) v = v_in;
    return cf_clamp(v, PBRT_F(0.0), PBRT_ONE_MINUS_EPS);
}

PBRT_NORETURN static void mlt_no_paths_error(void) {
    c_eprintf("No light carrying paths found during bootstrap sampling! "
              "Are you trying to render a black image?\n");
    sys_exit_group(1);
}

PBRT_NORETURN static void mlt_size_error(void) {
    c_eprintf("MLT table or sample index exceeds the available size\n");
    sys_exit_group(1);
}

static void mlt_sampler_ensure_ready(MLTSampler *ms, i32 index) {
    if (index >= ms->X_cap) {
        i64 capacity = ms->X_cap ? 2 * (i64)ms->X_cap : 64;
        while (capacity <= index) capacity *= 2;
        i32 ncap = capacity > __INT_MAX__ ? __INT_MAX__ : (i32)capacity;
        MLTPrimarySample *nx = (MLTPrimarySample *)sys_realloc(
            ms->X, (usize)ncap * sizeof(MLTPrimarySample));
        if (!nx) mlt_size_error();
        for (i32 i = ms->X_cap; i < ncap; ++i) {
            nx[i].value         = PBRT_F(0.0);
            nx[i].last_mod_iter = 0;
            nx[i].value_backup  = PBRT_F(0.0);
            nx[i].mod_backup    = 0;
        }
        ms->X     = nx;
        ms->X_cap = ncap;
    }
    if (index >= ms->X_len)
        ms->X_len = index + 1;

    MLTPrimarySample *xi = &ms->X[index];
    if (xi->last_mod_iter < ms->last_large_step_iter) {
        xi->value         = pbrt_rng_float(&ms->rng);
        xi->last_mod_iter = ms->last_large_step_iter;
    }

    /* Back up before the entire proposal. A lazily revisited dimension uses
     * one Gaussian for all skipped steps, and rejection restores its timestamp. */
    xi->value_backup = xi->value;
    xi->mod_backup = xi->last_mod_iter;
    if (ms->large_step) {
        xi->value = pbrt_rng_float(&ms->rng);
    } else {
        i64 n_small = ms->current_iter - xi->last_mod_iter;
        Float sigma = ms->sigma * cf_sqrt((Float)n_small);
        xi->value = mlt_small_step_mutate(&ms->rng, xi->value, sigma);
    }
    xi->last_mod_iter = ms->current_iter;
}

static Float mlt_sampler_get_1d(MLTSampler *ms) {
    i64 index = ms->stream_idx + (i64)ms->stream_count * ms->sample_idx;
    if (index < 0 || index >= __INT_MAX__) mlt_size_error();
    ++ms->sample_idx;
    i32 idx = (i32)index;
    mlt_sampler_ensure_ready(ms, idx);
    return ms->X[idx].value;
}

static Vec2f mlt_sampler_get_2d(MLTSampler *ms) {
    Float u0 = mlt_sampler_get_1d(ms);
    Float u1 = mlt_sampler_get_1d(ms);
    return vec2(u0, u1);
}

static Float mlt_samp_get_1d_cb(void *ctx) {
    return mlt_sampler_get_1d((MLTSampler *)ctx);
}

static Vec2f mlt_samp_get_2d_cb(void *ctx) {
    return mlt_sampler_get_2d((MLTSampler *)ctx);
}

PBRT_INLINE Float mlt_scalar_c(SampledSpectrum L, const SampledWavelengths *swl) {
    if (!spec_valid_nonzero(L)) return PBRT_F(0.0);
    Float y = pbrt_swl_to_y(L, swl);
    return (cf_isfinite(y) && y > PBRT_F(0.0)) ? y : PBRT_F(0.0);
}

static SampledSpectrum mlt_eval_L(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                  MLTSampler *ms, i32 depth, Float crop_splat_scale,
                                  bool regularize, bool disable_wavelength_jitter,
                                  PbrtBDPTVertex *cam_verts, PbrtBDPTVertex *light_verts,
                                  Vec2f *out_p_raster, SampledWavelengths *out_swl,
                                  i64 *ray_count) {
    if (scene->n_lights <= 0) return spec_zero();

    mlt_sampler_start_stream(ms, MLT_STREAM_CAMERA);

    i32 s, t, n_strategies;
    if (depth == 0) {
        n_strategies = 1;
        s = 0;
        t = 2;
    } else {
        n_strategies = depth + 2;
        s = i32_clamp((i32)(mlt_sampler_get_1d(ms) * (Float)n_strategies), 0, n_strategies - 1);
        t = n_strategies - s;
    }

    Float u_lam = disable_wavelength_jitter ? PBRT_F(0.5) : mlt_sampler_get_1d(ms);
    *out_swl = pbrt_film_sample_wavelengths(&scene->film, u_lam);

    Bounds2f sample_bounds = pbrt_film_sample_bounds(&scene->film);
    Vec2f u = mlt_sampler_get_2d(ms);
    *out_p_raster = pbrt_mlt_raster(sample_bounds, u);

    PbrtCameraSample cs = { .p_film = *out_p_raster, .filter_weight = 1 };
    cs.time = mlt_sampler_get_1d(ms);
    cs.p_lens = mlt_sampler_get_2d(ms);

    BDPTGenericSampler gsamp = {
        .ctx    = ms,
        .get_1d = mlt_samp_get_1d_cb,
        .get_2d = mlt_samp_get_2d_cb,
        .spp    = ms->mutations_per_pixel,
    };

    Float cam_w = 1;
    if (t == 1) {
        cam_verts[0] = camera_endpoint(&scene->camera, cs.time);
    } else {
        RayDiff rd = {};
        Float pdf_dir;
        cam_w = pbrt_camera_generate_ray_diff_pdf(&scene->camera, cs, out_swl, &rd, &pdf_dir);
        if (!(cam_w > 0)) return spec_zero();
        if (rd.has_diffs) {
            Float scale = cf_max(PBRT_F(0.125), 1 / cf_sqrt((Float)ms->mutations_per_pixel));
            ray_diff_scale(&rd, scale);
        }
        if (bdpt_gen_camera_subpath(scene, rd, out_swl, &gsamp, t, pdf_dir,
                                    cam_verts, regularize, ray_count) != t)
            return spec_zero();
    }

    mlt_sampler_start_stream(ms, MLT_STREAM_LIGHT);
    i32 n_light = pbrt_bdpt_gen_light_subpath(scene, power_ls, out_swl, &gsamp, s,
                                             cam_verts[0].time, light_verts, regularize, ray_count);
    if (s > 1 && n_light != s) return spec_zero();

    mlt_sampler_start_stream(ms, MLT_STREAM_CONNECTION);
    Vec2f p_raster_new = vec2(PBRT_F(0.0), PBRT_F(0.0));
    bool has_p_new = false;
    SampledSpectrum L = bdpt_connect(scene, power_ls, out_swl, light_verts, cam_verts,
                                     s, t, &gsamp, crop_splat_scale,
                                     &p_raster_new, &has_p_new, nullptr, ray_count) *
                        (Float)n_strategies * cam_w;
    if (has_p_new)
        *out_p_raster = p_raster_new;
    return spec_valid_nonzero(L) ? L : spec_zero();
}

PBRT_INLINE void mlt_splat_weighted(PbrtFilm *film, SampledSpectrum L, Float w, Float c,
                                    Vec2f p, const SampledWavelengths *swl) {
    if (w > PBRT_F(0.0) && c > PBRT_F(0.0) && spec_valid_nonzero(L)) {
        SampledSpectrum Lw = L * spec_splat(w) / spec_splat(c);
        if (spec_valid_nonzero(Lw))
            pbrt_film_add_splat(film, p, Lw, swl);
    }
}

typedef struct MLTBootCtx {
    const PbrtScene        *scene;
    const PbrtLightSampler *power_ls;
    Float                    *weights;
    i32                     max_depth;
    i32                     mutations_per_pixel;
    i32                     seed;
    Float                     sigma;
    Float                     large_step_prob;
    Float                     crop_splat_scale;
    bool                    regularize;
    bool                    disable_wavelength_jitter;
    _Atomic i64             total_rays;
} MLTBootCtx;

static void mlt_boot_worker(i64 start, i64 end, i32 tid, void *raw) {
    (void)tid;
    MLTBootCtx *ctx = (MLTBootCtx *)raw;
    i32 max_depth = ctx->max_depth;
    i32 n_depths  = max_depth + 1;
    i32 max_v     = max_depth + 2;

    PbrtBDPTVertex stack_cam[64];
    PbrtBDPTVertex stack_light[64];
    PbrtBDPTVertex *cam_verts   = (max_v <= 64) ? stack_cam
                                                : (PbrtBDPTVertex *)sys_alloc((usize)max_v * sizeof(PbrtBDPTVertex));
    PbrtBDPTVertex *light_verts = (max_v <= 64) ? stack_light
                                                : (PbrtBDPTVertex *)sys_alloc((usize)max_v * sizeof(PbrtBDPTVertex));
    if (!cam_verts || !light_verts) mlt_size_error();

    i64 local_rays = 0;
    for (i64 i = start; i < end; ++i) {
        for (i32 depth = 0; depth <= max_depth; ++depth) {
            i64 ridx = i * (i64)n_depths + (i64)depth;
            MLTSampler ms;
            mlt_sampler_init(&ms, ctx->mutations_per_pixel, (u64)ridx, ctx->seed,
                             ctx->sigma, ctx->large_step_prob, MLT_NUM_STREAMS);
            Vec2f p_raster = vec2(PBRT_F(0.0), PBRT_F(0.0));
            SampledWavelengths swl = {};
            SampledSpectrum L = mlt_eval_L(ctx->scene, ctx->power_ls, &ms, depth,
                                           ctx->crop_splat_scale, ctx->regularize,
                                           ctx->disable_wavelength_jitter,
                                           cam_verts, light_verts, &p_raster, &swl,
                                           &local_rays);
            ctx->weights[ridx] = mlt_scalar_c(L, &swl);
            mlt_sampler_destroy(&ms);
        }
    }

    if (cam_verts != stack_cam) sys_free(cam_verts);
    if (light_verts != stack_light) sys_free(light_verts);
    atomic_fetch_add_explicit(&ctx->total_rays, local_rays, memory_order_relaxed);
}

typedef struct MLTChainCtx {
    PbrtScene              *scene;
    const PbrtLightSampler *power_ls;
    const AliasTable       *boot_table;
    i32                     max_depth;
    i32                     mutations_per_pixel;
    i32                     seed;
    i64                     n_chains;
    i64                     n_total_mutations;
    Float                     sigma;
    Float                     large_step_prob;
    Float                     crop_splat_scale;
    bool                    regularize;
    bool                    disable_wavelength_jitter;
    _Atomic i64             total_rays;
    _Atomic i64             samples_completed;
} MLTChainCtx;

static void mlt_chain_worker(i64 start, i64 end, i32 tid, void *raw) {
    (void)tid;
    MLTChainCtx *ctx = (MLTChainCtx *)raw;
    i32 max_depth = ctx->max_depth;
    i32 n_depths  = max_depth + 1;
    i32 max_v     = max_depth + 2;

    PbrtBDPTVertex stack_cam[64];
    PbrtBDPTVertex stack_light[64];
    PbrtBDPTVertex *cam_verts   = (max_v <= 64) ? stack_cam
                                                : (PbrtBDPTVertex *)sys_alloc((usize)max_v * sizeof(PbrtBDPTVertex));
    PbrtBDPTVertex *light_verts = (max_v <= 64) ? stack_light
                                                : (PbrtBDPTVertex *)sys_alloc((usize)max_v * sizeof(PbrtBDPTVertex));
    if (!cam_verts || !light_verts) mlt_size_error();

    i64 local_rays = 0;
    i64 local_muts = 0;

    for (i64 ci = start; ci < end; ++ci) {
        i64 n_chain_mut = pbrt_mlt_chain_mutations(ctx->n_total_mutations, ctx->n_chains, ci);
        if (n_chain_mut <= 0) continue;

        /* Only the primary sampler depends on the scene seed. */
        PbrtRNG chain_rng = pbrt_rng_make((u64)ci, pbrt_mix_bits((u64)ci));
        i32 boot_idx = pbrt_alias_sample(ctx->boot_table, pbrt_rng_float(&chain_rng),
                                         nullptr, nullptr);
        i32 depth = boot_idx % n_depths;

        MLTSampler ms;
        mlt_sampler_init(&ms, ctx->mutations_per_pixel, (u64)boot_idx, ctx->seed,
                         ctx->sigma, ctx->large_step_prob, MLT_NUM_STREAMS);

        Vec2f p_cur = vec2(PBRT_F(0.0), PBRT_F(0.0));
        SampledWavelengths swl_cur = {};
        SampledSpectrum L_cur = mlt_eval_L(ctx->scene, ctx->power_ls, &ms, depth,
                                           ctx->crop_splat_scale, ctx->regularize,
                                           ctx->disable_wavelength_jitter,
                                           cam_verts, light_verts, &p_cur, &swl_cur,
                                           &local_rays);
        Float c_cur = mlt_scalar_c(L_cur, &swl_cur);

        /* Keep the primary stream at the end of the bootstrap evaluation. */
        for (i64 j = 0; j < n_chain_mut; ++j) {
            mlt_sampler_start_iteration(&ms);

            Vec2f p_prop = vec2(PBRT_F(0.0), PBRT_F(0.0));
            SampledWavelengths swl_prop = {};
            SampledSpectrum L_prop = mlt_eval_L(ctx->scene, ctx->power_ls, &ms, depth,
                                                ctx->crop_splat_scale, ctx->regularize,
                                                ctx->disable_wavelength_jitter,
                                                cam_verts, light_verts, &p_prop, &swl_prop,
                                                &local_rays);
            Float c_prop = mlt_scalar_c(L_prop, &swl_prop);

            Float accept;
            if (c_cur > PBRT_F(0.0))
                accept = cf_min(PBRT_F(1.0), c_prop / c_cur);
            else
                accept = (c_prop > PBRT_F(0.0)) ? PBRT_F(1.0) : PBRT_F(0.0);

            /* v4 applies the sensor and its per-splat clamp to each state
             * separately. Combining repeated states before this is nonlinear. */
            mlt_splat_weighted(&ctx->scene->film, L_prop, accept, c_prop, p_prop, &swl_prop);
            mlt_splat_weighted(&ctx->scene->film, L_cur, PBRT_F(1.0) - accept, c_cur, p_cur, &swl_cur);

            if (pbrt_rng_float(&chain_rng) < accept) {
                p_cur     = p_prop;
                L_cur     = L_prop;
                swl_cur   = swl_prop;
                c_cur     = c_prop;
                mlt_sampler_accept(&ms);
            } else {
                mlt_sampler_reject(&ms);
            }
            ++local_muts;
        }

        mlt_sampler_destroy(&ms);
    }

    if (cam_verts != stack_cam) sys_free(cam_verts);
    if (light_verts != stack_light) sys_free(light_verts);

    atomic_fetch_add_explicit(&ctx->total_rays, local_rays, memory_order_relaxed);
    atomic_fetch_add_explicit(&ctx->samples_completed, local_muts, memory_order_relaxed);
}

void pbrt_integrate_mlt(PbrtScene *scene, const PbrtSceneOptions *opts,
                        PbrtRenderStats *out_stats) {
    f64 t0 = sys_time_sec();
    if (out_stats) memset(out_stats, 0, sizeof(*out_stats));
    if (!scene) return;

    ensure_worker_pool(opts);

    if (scene->n_lights <= 0) mlt_no_paths_error();

    i32 max_depth = scene->integrator.max_depth >= 0 ? scene->integrator.max_depth : 5;
    if (max_depth > __INT_MAX__ - 3) mlt_size_error();
    i32 n_depths  = max_depth + 1;
    i32 mut_pp = pbrt_scene_mlt_mutations(scene, opts);

    i32 n_bootstrap = scene->integrator.bootstrap_samples > 0
                          ? scene->integrator.bootstrap_samples
                          : 100000;
    // A bootstrap trial evaluates every depth. Never truncate the trial count.
    if ((i64)n_bootstrap * n_depths > __INT_MAX__) mlt_size_error();

    i32 n_chains = scene->integrator.chains > 0 ? scene->integrator.chains : 1000;
    Float sigma    = scene->integrator.sigma > PBRT_F(0.0) ? scene->integrator.sigma : 0.01f;
    Float large_p  = (scene->integrator.large_step_prob >= PBRT_F(0.0) &&
                    scene->integrator.large_step_prob <= PBRT_F(1.0))
                       ? scene->integrator.large_step_prob
                       : 0.3f;
    i32 seed = pbrt_scene_render_seed(scene, opts);
    bool regularize = scene->integrator.regularize;
    bool disable_wl = (opts && opts->disable_wavelength_jitter) ||
                      scene->disable_wavelength_jitter;

    Float sample_area = bounds2f_area(pbrt_film_sample_bounds(&scene->film));
    Float mutations_per_area;
    i64 n_total_mutations = pbrt_mlt_mutation_budget(sample_area, mut_pp, &mutations_per_area);
    if (!n_total_mutations) {
        c_eprintf("MLT mutation count is outside the supported range.\n");
        sys_exit_group(1);
    }
    Float crop_splat_scale = camera_splat_scale(&scene->film, sample_area);

    PbrtLightSampler power_ls = {};
    pbrt_light_sampler_init(&power_ls, PBRT_LSAMPLER_POWER, scene->lights, scene->n_lights);

    i32 n_boot_total = n_bootstrap * n_depths;
    Float *boot_weights = (Float *)sys_alloc_zero((usize)n_boot_total * sizeof(Float));
    if (!boot_weights) mlt_size_error();

    MLTBootCtx bctx = {
        .scene                     = scene,
        .power_ls                  = &power_ls,
        .weights                   = boot_weights,
        .max_depth                 = max_depth,
        .mutations_per_pixel       = mut_pp,
        .seed                      = seed,
        .sigma                     = sigma,
        .large_step_prob           = large_p,
        .crop_splat_scale          = crop_splat_scale,
        .regularize                = regularize,
        .disable_wavelength_jitter = disable_wl,
        .total_rays                = 0,
    };

    sys_parallel_for(0, (i64)n_bootstrap, 64, mlt_boot_worker, &bctx);

    f64 w_sum = pbrt_mlt_bootstrap_sum(boot_weights, n_boot_total);
    if (w_sum == 0.0) mlt_no_paths_error();

    // v4 forms this ratio in Float before multiplying the double sum.
    Float b = (Float)(((Float)n_depths / (Float)n_boot_total) * w_sum);
    i64 total_rays = atomic_load_explicit(&bctx.total_rays, memory_order_relaxed);
    i64 total_muts = 0;

    if (w_sum > 0.0 && cf_isfinite(b) && b > PBRT_F(0.0)) {
        AliasTable boot_table = {};
        pbrt_alias_init(&boot_table, boot_weights, n_boot_total);

        MLTChainCtx cctx = {
            .scene                     = scene,
            .power_ls                  = &power_ls,
            .boot_table                = &boot_table,
            .max_depth                 = max_depth,
            .mutations_per_pixel       = mut_pp,
            .seed                      = seed,
            .n_chains                  = (i64)n_chains,
            .n_total_mutations         = n_total_mutations,
            .sigma                     = sigma,
            .large_step_prob           = large_p,
            .crop_splat_scale          = crop_splat_scale,
            .regularize                = regularize,
            .disable_wavelength_jitter = disable_wl,
            .total_rays                = 0,
            .samples_completed         = 0,
        };

        sys_parallel_for(0, (i64)n_chains, 1, mlt_chain_worker, &cctx);

        total_rays += atomic_load_explicit(&cctx.total_rays, memory_order_relaxed);
        total_muts = atomic_load_explicit(&cctx.samples_completed, memory_order_relaxed);
        pbrt_alias_destroy(&boot_table);
    }

    sys_free(boot_weights);
    pbrt_light_sampler_destroy(&power_ls);

    if (out_stats) {
        out_stats->render_time_sec   = sys_time_sec() - t0;
        out_stats->total_rays        = total_rays;
        out_stats->samples_completed = total_muts;
        out_stats->splat_scale       = (w_sum > 0.0) ? (b / mutations_per_area) : PBRT_F(0.0);
    }
}
