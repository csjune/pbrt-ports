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
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Shared Utilities: Adjoint Shading-Normal Correction (#385), Medium & Ray Helpers
 * ============================================================================ */

/*
 * Adjoint shading-normal non-symmetry correction for TransportMode::Importance
 * (Eric Veach, "Non-symmetric Scattering in Light Transport Algorithms"; mmp/pbrt-v4#385).
 */
PBRT_INLINE f32 correct_shading_normal(Vec3f ng, Vec3f ns, Vec3f wo, Vec3f wi,
                                       PbrtTransportMode mode) {
    if (mode == PBRT_TRANSPORT_IMPORTANCE) {
        f32 num   = v3_abs_dot(wo, ns) * v3_abs_dot(wi, ng);
        f32 denom = v3_abs_dot(wo, ng) * v3_abs_dot(wi, ns);
        if (denom == 0.0f) return 0.0f;
        f32 factor = num / denom;
        if (!c_isfinitef(factor)) return 0.0f;
        return factor;
    }
    return 1.0f;
}

PBRT_INLINE f32 remap0(f32 f) {
    return (f != 0.0f) ? f : 1.0f;
}

PBRT_INLINE bool spec_valid_nonzero(SampledSpectrum s) {
    return spec_any_nonzero(s) && !spec_has_nan(s) &&
           c_isfinitef(s[0]) && c_isfinitef(s[1]) &&
           c_isfinitef(s[2]) && c_isfinitef(s[3]);
}

static f32 bdpt_scene_radius(const PbrtScene *scene) {
    if (scene->n_lights > 0 && scene->lights[0].scene_radius > 0.0f &&
        c_isfinitef(scene->lights[0].scene_radius)) {
        return scene->lights[0].scene_radius;
    }
    Vec3f c = v3_scale(v3_add(scene->bounds.pmin, scene->bounds.pmax), 0.5f);
    f32 r = bounds3f_inside(c, scene->bounds) ? v3_dist(c, scene->bounds.pmax) : 0.0f;
    return (r > 0.0f && c_isfinitef(r)) ? r : 1.0f;
}

static f32 bdpt_crop_splat_scale(const PbrtFilm *film) {
    f32 full_area = (f32)film->full_resolution.x * (f32)film->full_resolution.y;
    f32 crop_area = (f32)bounds2i_area(film->pixel_bounds);
    return (crop_area > 0.0f && full_area > 0.0f) ? (full_area / crop_area) : 1.0f;
}

PBRT_INLINE i32 si_get_medium(const SurfaceInteraction *si, i32 ray_med, Vec3f w) {
    if (si->medium_inside != si->medium_outside)
        return (v3_dot(w, si->n) > 0.0f) ? si->medium_outside : si->medium_inside;
    return ray_med;
}

static void si_skip_intersection(const SurfaceInteraction *si, RayDiff *rd, f32 t_hit) {
    i32 next_med = si_get_medium(si, rd->ray.medium_id, rd->ray.d);
    Vec3f next_o = pbrt_offset_ray_origin(si->p, si->p_err, si->n, rd->ray.d);
    rd->ray = ray_make(next_o, rd->ray.d, rd->ray.time, next_med);
    if (rd->has_diffs) {
        rd->rx_o = v3_add(rd->rx_o, v3_scale(rd->rx_d, t_hit));
        rd->ry_o = v3_add(rd->ry_o, v3_scale(rd->ry_d, t_hit));
    }
}

static RayDiff si_spawn_ray_diff(const SurfaceInteraction *si, const RayDiff *rayi,
                                 Vec3f wi, u32 flags, f32 eta) {
    i32 next_med = si_get_medium(si, rayi->ray.medium_id, wi);
    RayDiff rd = {};
    rd.ray = pbrt_spawn_ray(si->p, si->p_err, si->n, si->time, wi, next_med);
    rd.has_diffs = false;

    if (!rayi->has_diffs)
        return rd;

    if (flags == PBRT_BXDF_SPECULAR_REFL || flags == PBRT_BXDF_SPECULAR_TRANS) {
        Vec3f n    = si->shading.n;
        Vec3f dndx = v3_add(v3_scale(si->shading.dndu, si->dudx),
                            v3_scale(si->shading.dndv, si->dvdx));
        Vec3f dndy = v3_add(v3_scale(si->shading.dndu, si->dudy),
                            v3_scale(si->shading.dndv, si->dvdy));
        Vec3f dwodx = v3_sub(v3_neg(rayi->rx_d), si->wo);
        Vec3f dwody = v3_sub(v3_neg(rayi->ry_d), si->wo);

        rd.rx_o = v3_add(si->p, si->dpdx);
        rd.ry_o = v3_add(si->p, si->dpdy);

        if (flags == PBRT_BXDF_SPECULAR_REFL) {
            f32 dwo_n_dx = v3_dot(dwodx, n) + v3_dot(si->wo, dndx);
            f32 dwo_n_dy = v3_dot(dwody, n) + v3_dot(si->wo, dndy);
            f32 wo_n     = v3_dot(si->wo, n);
            rd.rx_d = v3_add(v3_sub(wi, dwodx),
                             v3_scale(v3_add(v3_scale(dndx, wo_n), v3_scale(n, dwo_n_dx)), 2.0f));
            rd.ry_d = v3_add(v3_sub(wi, dwody),
                             v3_scale(v3_add(v3_scale(dndy, wo_n), v3_scale(n, dwo_n_dy)), 2.0f));
            rd.has_diffs = true;
        } else if (eta > 0.0f) {
            if (v3_dot(si->wo, n) < 0.0f) {
                n    = v3_neg(n);
                dndx = v3_neg(dndx);
                dndy = v3_neg(dndy);
            }
            f32 dwo_n_dx = v3_dot(dwodx, n) + v3_dot(si->wo, dndx);
            f32 dwo_n_dy = v3_dot(dwody, n) + v3_dot(si->wo, dndy);
            f32 inv_eta  = 1.0f / eta;
            f32 wo_n     = v3_dot(si->wo, n);
            f32 wi_n     = v3_dot(wi, n);
            if (c_fabsf(wi_n) > 1e-6f) {
                f32 mu    = wo_n * inv_eta - c_fabsf(wi_n);
                f32 dmudx = (inv_eta - (inv_eta * inv_eta * wo_n) / wi_n) * dwo_n_dx;
                f32 dmudy = (inv_eta - (inv_eta * inv_eta * wo_n) / wi_n) * dwo_n_dy;
                rd.rx_d = v3_sub(v3_sub(wi, v3_scale(dwodx, inv_eta)),
                                 v3_add(v3_scale(dndx, mu), v3_scale(n, dmudx)));
                rd.ry_d = v3_sub(v3_sub(wi, v3_scale(dwody, inv_eta)),
                                 v3_add(v3_scale(dndy, mu), v3_scale(n, dmudy)));
                rd.has_diffs = true;
            }
        }

        if (rd.has_diffs) {
            f32 ok = v3_len_sq(rd.rx_o) + v3_len_sq(rd.ry_o) +
                     v3_len_sq(rd.rx_d) + v3_len_sq(rd.ry_d);
            if (!c_isfinitef(ok) || ok > 1e16f)
                rd.has_diffs = false;
        }
    }
    return rd;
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
        i32 s = (i32)c_sqrtf((f32)spp);
        if (s < 1) s = 1;
        i32 sy = (spp + s - 1) / s;
        pbrt_sampler_init_stratified(dst, s, sy, scene->sampler.strat_jitter, seed);
    } else {
        pbrt_sampler_init(dst, scene->sampler.kind, spp, scene->film.full_resolution,
                          scene->sampler.randomize, seed);
    }
}

static SampledSpectrum trace_tr_visibility(const PbrtScene *scene,
                                           Vec3f p0, Vec3f err0, Vec3f n0, i32 med0,
                                           Vec3f p1, Vec3f err1, Vec3f n1,
                                           f32 time, const SampledWavelengths *swl,
                                           i64 *ray_count) {
    if (ray_count) ++(*ray_count);
    f32 buf0[3] = { p0.x, p0.y, p0.z };
    f32 buf1[3] = { p1.x, p1.y, p1.z };
    u64 h0 = pbrt_murmur_hash64a(buf0, sizeof(buf0), 0);
    u64 h1 = pbrt_murmur_hash64a(buf1, sizeof(buf1), 0);
    PbrtRNG rng = pbrt_rng_make(h0, h1);
    return pbrt_scene_tr_visibility(scene, p0, err0, n0, med0, p1, err1, n1,
                                    time, swl, &rng, PBRT_ALPHA_U_HASH);
}

/* ============================================================================
 * 2. Generic Sampler Interface (Shared Between PbrtSampler & MLTSampler)
 * ============================================================================ */

typedef struct BDPTGenericSampler {
    void *ctx;
    f32   (*get_1d)(void *ctx);
    Vec2f (*get_2d)(void *ctx);
    i32   spp;
} BDPTGenericSampler;

static f32 pbrt_samp_get_1d(void *ctx) {
    return pbrt_sampler_get_1d((PbrtSampler *)ctx);
}

static Vec2f pbrt_samp_get_2d(void *ctx) {
    return pbrt_sampler_get_2d((PbrtSampler *)ctx);
}

/* ============================================================================
 * 3. Shared BDPT Vertex Representation & Methods
 * ============================================================================ */

typedef enum PbrtBDPTVertexKind : u8 {
    BDPT_VERTEX_CAMERA  = 0,
    BDPT_VERTEX_LIGHT   = 1,
    BDPT_VERTEX_SURFACE = 2,
    BDPT_VERTEX_MEDIUM  = 3
} PbrtBDPTVertexKind;

typedef struct PbrtBDPTVertex {
    PbrtBDPTVertexKind kind;
    bool               delta;
    bool               is_infinite_light;
    SampledSpectrum    beta;
    f32                pdf_fwd;
    f32                pdf_rev;
    Vec3f              p;
    Vec3f              p_err;
    Vec3f              ng;
    Vec3f              ns;
    Vec3f              wo;
    Vec2f              uv;
    f32                time;
    i32                medium_id;
    i32                medium_inside;
    i32                medium_outside;
    PbrtBSDF           bsdf;
    f32                phase_g;
    i32                light_idx;      /* >= 0 for concrete PbrtLight; -1 if none / escaped env */
    i32                area_light_id;  /* >= 0 for emissive surface; -1 otherwise */
    i32                material_id;
    i32                face_index;
} PbrtBDPTVertex;

PBRT_INLINE bool vertex_is_on_surface(const PbrtBDPTVertex *v) {
    return v->ng.x != 0.0f || v->ng.y != 0.0f || v->ng.z != 0.0f;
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

PBRT_INLINE i32 vertex_get_medium(const PbrtBDPTVertex *v, Vec3f w) {
    if (v->kind == BDPT_VERTEX_SURFACE && v->medium_inside != v->medium_outside)
        return (v3_dot(w, v->ng) > 0.0f) ? v->medium_outside : v->medium_inside;
    return v->medium_id;
}

static f32 vertex_convert_density(const PbrtBDPTVertex *v, f32 pdf, const PbrtBDPTVertex *next) {
    if (next->is_infinite_light)
        return pdf;
    Vec3f w = v3_sub(next->p, v->p);
    f32 l2 = v3_len_sq(w);
    if (!(l2 > 0.0f)) return 0.0f;
    f32 inv_dist2 = 1.0f / l2;
    if (vertex_is_on_surface(next))
        pdf *= v3_abs_dot(next->ng, v3_scale(w, c_sqrtf(inv_dist2)));
    return pdf * inv_dist2;
}

static PbrtBDPTVertex vertex_create_camera_ray(Ray ray, SampledSpectrum beta) {
    PbrtBDPTVertex v = {};
    v.kind           = BDPT_VERTEX_CAMERA;
    v.beta           = beta;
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

static PbrtBDPTVertex vertex_create_camera_lens(Vec3f p_lens, Vec3f n_lens, f32 time,
                                                i32 medium_id, SampledSpectrum beta) {
    PbrtBDPTVertex v = {};
    v.kind           = BDPT_VERTEX_CAMERA;
    v.beta           = beta;
    v.p              = p_lens;
    v.ng             = n_lens;
    v.ns             = n_lens;
    v.time           = time;
    v.medium_id      = medium_id;
    v.medium_inside  = medium_id;
    v.medium_outside = medium_id;
    v.light_idx      = -1;
    v.area_light_id  = -1;
    v.material_id    = -1;
    return v;
}

static PbrtBDPTVertex vertex_create_light_le(const PbrtLight *light, i32 light_idx,
                                             const PbrtLightLeSample *les, f32 pdf_fwd) {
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
                                             const PbrtLightLiSample *ls, f32 time,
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

static PbrtBDPTVertex vertex_create_escaped_light(Ray ray, SampledSpectrum beta, f32 pdf_fwd) {
    PbrtBDPTVertex v = {};
    v.kind              = BDPT_VERTEX_LIGHT;
    v.is_infinite_light = true;
    v.beta              = beta;
    v.pdf_fwd           = pdf_fwd;
    v.p                 = ray_at(ray, 1.0f);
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
                                            i32 ray_medium_id, SampledSpectrum beta, f32 pdf,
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
    v.medium_inside  = si->medium_inside;
    v.medium_outside = si->medium_outside;
    v.bsdf           = *bsdf;
    v.light_idx      = -1;
    v.area_light_id  = si->area_light_id;
    v.material_id    = si->material_id;
    v.face_index     = si->face_index;
    v.pdf_fwd        = vertex_convert_density(prev, pdf, &v);
    return v;
}

static PbrtBDPTVertex vertex_create_medium(Vec3f p, Vec3f wo, f32 time, i32 medium_id,
                                           f32 phase_g, SampledSpectrum beta, f32 pdf,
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
    f32 l2 = v3_len_sq(wi);
    if (!(l2 > 0.0f)) return spec_zero();
    wi = v3_scale(wi, 1.0f / c_sqrtf(l2));

    if (v->kind == BDPT_VERTEX_SURFACE)
        return pbrt_bsdf_f(&v->bsdf, v->wo, wi, mode);
    if (v->kind == BDPT_VERTEX_MEDIUM)
        return spec_splat(pbrt_hg_p(v3_dot(v->wo, wi), v->phase_g));
    return spec_zero();
}

static SampledSpectrum vertex_le(const PbrtScene *scene, const PbrtBDPTVertex *v,
                                 const PbrtBDPTVertex *prev_v, const SampledWavelengths *swl) {
    if (!vertex_is_light(v)) return spec_zero();
    Vec3f w = v3_sub(prev_v->p, v->p);
    f32 l2 = v3_len_sq(w);
    if (!(l2 > 0.0f)) return spec_zero();
    w = v3_scale(w, 1.0f / c_sqrtf(l2));

    if (v->is_infinite_light) {
        SampledSpectrum Le = spec_zero();
        Ray r = ray_make(prev_v->p, v3_neg(w), v->time, -1);
        for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
            i32 lid = scene->infinite_lights[i];
            Le += pbrt_light_le(&scene->lights[lid], r, swl);
        }
        return Le;
    }
    if (v->kind == BDPT_VERTEX_SURFACE && v->area_light_id >= 0 &&
        v->area_light_id < scene->n_lights) {
        return pbrt_light_l_area(&scene->lights[v->area_light_id],
                                 v->p, v->ng, v->uv, w, swl, nullptr, nullptr);
    }
    return spec_zero();
}

/* Sum of uncompensated directional densities over all infinite lights (allow_incomplete_pdf=false). */
static f32 infinite_light_density(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                  Vec3f w) {
    f32 pdf = 0.0f;
    PbrtLightSampleCtx empty_ctx = pbrt_light_ctx_point(vec3(0.0f, 0.0f, 0.0f), 0.0f);
    Vec3f wi = v3_neg(w);
    for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
        i32 lid = scene->infinite_lights[i];
        pdf += pbrt_light_pdf_li(&scene->lights[lid], empty_ctx, wi, false) *
               pbrt_light_sampler_pmf_no_ctx(power_ls, lid);
    }
    return pdf;
}

static f32 vertex_pdf_light(const PbrtScene *scene, const PbrtBDPTVertex *v,
                            const PbrtBDPTVertex *next) {
    Vec3f w = v3_sub(next->p, v->p);
    f32 l2 = v3_len_sq(w);
    if (!(l2 > 0.0f)) return 0.0f;
    f32 inv_dist2 = 1.0f / l2;
    w = v3_scale(w, c_sqrtf(inv_dist2));

    f32 pdf = 0.0f;
    if (v->is_infinite_light) {
        f32 r = bdpt_scene_radius(scene);
        pdf = 1.0f / (PBRT_PI * r * r);
    } else if (vertex_is_on_surface(v)) {
        i32 lid = (v->kind == BDPT_VERTEX_LIGHT) ? v->light_idx : v->area_light_id;
        if (lid < 0 || lid >= scene->n_lights) return 0.0f;
        f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
        pbrt_light_pdf_le_pos(&scene->lights[lid], v->p, v->ng, v->uv, w, &pdf_pos, &pdf_dir);
        pdf = pdf_dir * inv_dist2;
    } else {
        if (v->light_idx < 0 || v->light_idx >= scene->n_lights) return 0.0f;
        f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
        pbrt_light_pdf_le_inf(&scene->lights[v->light_idx],
                              ray_make(v->p, w, v->time, v->medium_id),
                              &pdf_pos, &pdf_dir);
        pdf = pdf_dir * inv_dist2;
    }

    if (vertex_is_on_surface(next))
        pdf *= v3_abs_dot(next->ng, w);
    return pdf;
}

static f32 vertex_pdf_light_origin(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                   const PbrtBDPTVertex *v, const PbrtBDPTVertex *next) {
    Vec3f w = v3_sub(next->p, v->p);
    f32 l2 = v3_len_sq(w);
    if (!(l2 > 0.0f)) return 0.0f;
    w = v3_scale(w, 1.0f / c_sqrtf(l2));

    if (v->is_infinite_light)
        return infinite_light_density(scene, power_ls, w);

    i32 lid = (v->kind == BDPT_VERTEX_LIGHT) ? v->light_idx : v->area_light_id;
    if (lid < 0 || lid >= scene->n_lights) return 0.0f;

    f32 pdf_choice = pbrt_light_sampler_pmf_no_ctx(power_ls, lid);
    f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
    if (vertex_is_on_surface(v)) {
        pbrt_light_pdf_le_pos(&scene->lights[lid], v->p, v->ng, v->uv, w, &pdf_pos, &pdf_dir);
    } else {
        pbrt_light_pdf_le_inf(&scene->lights[lid],
                              ray_make(v->p, w, v->time, v->medium_id),
                              &pdf_pos, &pdf_dir);
    }
    return pdf_pos * pdf_choice;
}

static f32 vertex_pdf(const PbrtScene *scene, const PbrtBDPTVertex *v,
                      const PbrtBDPTVertex *prev, const PbrtBDPTVertex *next) {
    if (v->kind == BDPT_VERTEX_LIGHT)
        return vertex_pdf_light(scene, v, next);

    Vec3f wn = v3_sub(next->p, v->p);
    f32 l2n = v3_len_sq(wn);
    if (!(l2n > 0.0f)) return 0.0f;
    wn = v3_scale(wn, 1.0f / c_sqrtf(l2n));

    Vec3f wp = vec3(0.0f, 0.0f, 0.0f);
    if (prev) {
        wp = v3_sub(prev->p, v->p);
        f32 l2p = v3_len_sq(wp);
        if (!(l2p > 0.0f)) return 0.0f;
        wp = v3_scale(wp, 1.0f / c_sqrtf(l2p));
    }

    f32 pdf = 0.0f;
    if (v->kind == BDPT_VERTEX_CAMERA) {
        f32 unused = 0.0f;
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
    BDPTGenericSampler *samp;
    PbrtBDPTVertex     *vertex;
    PbrtBDPTVertex     *prev;
    RayDiff            *rd;
    SampledSpectrum     beta;
    f32                 pdf_fwd;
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
    if (!(sigma_maj[0] > 0.0f)) {
        c->beta = spec_zero();
        c->terminated = true;
        return false;
    }

    f32 p_absorb  = f32_max(0.0f, mp.sigma_a[0] / sigma_maj[0]);
    f32 p_scatter = f32_max(0.0f, mp.sigma_s[0] / sigma_maj[0]);
    f32 p_null    = f32_max(0.0f, 1.0f - p_absorb - p_scatter);
    f32 probs[3]  = { p_absorb, p_scatter, p_null };

    f32 um = c->samp->get_1d(c->samp->ctx);
    i32 ev = pbrt_sample_discrete(probs, 3, um, nullptr, nullptr);

    if (ev == 0) {
        c->terminated = true;
        return false;
    } else if (ev == 1) {
        f32 pdf = T_maj[0] * mp.sigma_s[0];
        if (!(pdf > 0.0f) || !c_isfinitef(pdf)) {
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

        f32 ps_pdf = 0.0f;
        Vec3f wi = pbrt_sample_hg(wo, mp.g, c->samp->get_2d(c->samp->ctx), &ps_pdf);
        if (!(ps_pdf > 0.0f) || !c_isfinitef(ps_pdf)) {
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
        f32 pdf = T_maj[0] * sigma_n[0];
        if (!(pdf > 0.0f) || !c_isfinitef(pdf)) {
            c->beta = spec_zero();
            return false;
        }
        c->beta *= (T_maj * sigma_n) / spec_splat(pdf);
        return spec_valid_nonzero(c->beta);
    }
}

static i32 bdpt_random_walk(const PbrtScene *scene, SampledWavelengths *swl,
                            RayDiff rd, BDPTGenericSampler *samp,
                            SampledSpectrum beta, f32 pdf_init,
                            i32 max_depth, PbrtTransportMode mode,
                            PbrtBDPTVertex *path, bool regularize, i64 *ray_count) {
    if (max_depth <= 0) return 0;

    i32 bounces = 0;
    bool any_non_specular = false;
    f32 pdf_fwd = pdf_init;
    i32 skip_guard = 0;

    for (;;) {
        if (!spec_valid_nonzero(beta))
            break;

        PbrtBDPTVertex *vertex = &path[bounces];
        PbrtBDPTVertex *prev   = &path[bounces - 1];

        SurfaceInteraction si = {};
        f32 t_hit = PBRT_INF;
        if (ray_count) ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        bool scattered = false, terminated = false;
        if (rd.ray.medium_id >= 0) {
            const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, rd.ray.medium_id);
            if (med) {
                f32 t_max = hit ? t_hit : PBRT_INF;
                f32 hbuf0[4] = { rd.ray.o.x, rd.ray.o.y, rd.ray.o.z, t_max };
                f32 hbuf1[3] = { rd.ray.d.x, rd.ray.d.y, rd.ray.d.z };
                PbrtRNG med_rng = pbrt_rng_make(pbrt_murmur_hash64a(hbuf0, sizeof(hbuf0), 0),
                                                pbrt_murmur_hash64a(hbuf1, sizeof(hbuf1), 0));
                f32 u_maj = samp->get_1d(samp->ctx);

                RandomWalkMedCtx mctx = {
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
                    if (!(T_maj[0] > 0.0f) || !c_isfinitef(T_maj[0]))
                        beta = spec_zero();
                    else
                        beta *= T_maj / spec_splat(T_maj[0]);
                }
            }
        }

        if (terminated || !spec_valid_nonzero(beta))
            return bounces;
        if (scattered) {
            skip_guard = 0;
            continue;
        }

        if (!hit) {
            if (mode == PBRT_TRANSPORT_RADIANCE) {
                *vertex = vertex_create_escaped_light(rd.ray, beta, pdf_fwd);
                ++bounces;
            }
            break;
        }

        pbrt_si_compute_differentials(&si, &rd, &scene->camera, samp->spp);

        PbrtBSDF bsdf = {};
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
            if (++skip_guard > 1024) break;
            continue;
        }
        skip_guard = 0;

        if (regularize && any_non_specular)
            pbrt_bsdf_regularize(&bsdf);

        *vertex = vertex_create_surface(&si, &bsdf, rd.ray.medium_id, beta, pdf_fwd, prev);
        if (++bounces >= max_depth)
            break;

        Vec3f wo = si.wo;
        f32 uc   = samp->get_1d(samp->ctx);
        Vec2f u  = samp->get_2d(samp->ctx);
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u, mode, PBRT_RT_ALL, swl);
        if (!bs.valid)
            break;

        pdf_fwd = bs.pdf_is_proportional
                      ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, mode, PBRT_RT_ALL)
                      : bs.pdf;
        any_non_specular |= !bxdf_is_specular(bs.flags);

        /* #385 Site 1: Veach CorrectShadingNormal on RandomWalk surface bounce */
        f32 csn = correct_shading_normal(si.n, si.shading.n, wo, bs.wi, mode);
        beta *= bs.f * (v3_abs_dot(bs.wi, si.shading.n) * csn / bs.pdf);
        rd = si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);

        PbrtTransportMode rev_mode = (mode == PBRT_TRANSPORT_RADIANCE)
                                         ? PBRT_TRANSPORT_IMPORTANCE
                                         : PBRT_TRANSPORT_RADIANCE;
        f32 pdf_rev = pbrt_bsdf_pdf(&bsdf, bs.wi, wo, rev_mode, PBRT_RT_ALL);
        if (bxdf_is_specular(bs.flags)) {
            vertex->delta = true;
            pdf_rev = pdf_fwd = 0.0f;
        }
        prev->pdf_rev = vertex_convert_density(vertex, pdf_rev, prev);
    }
    return bounces;
}

static i32 bdpt_gen_camera_subpath(const PbrtScene *scene, RayDiff rd,
                                   SampledWavelengths *swl, BDPTGenericSampler *samp,
                                   i32 max_depth, SampledSpectrum cam_weight,
                                   PbrtBDPTVertex *path, bool regularize, i64 *ray_count) {
    if (max_depth <= 0) return 0;
    path[0] = vertex_create_camera_ray(rd.ray, cam_weight);
    f32 pdf_pos = 0.0f, pdf_dir = 0.0f;
    pbrt_camera_pdf_we(&scene->camera, rd.ray, &pdf_pos, &pdf_dir);
    return bdpt_random_walk(scene, swl, rd, samp, cam_weight, pdf_dir,
                            max_depth - 1, PBRT_TRANSPORT_RADIANCE,
                            path + 1, regularize, ray_count) + 1;
}

static i32 bdpt_gen_light_subpath(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                  SampledWavelengths *swl, BDPTGenericSampler *samp,
                                  i32 max_depth, f32 time,
                                  PbrtBDPTVertex *path, bool regularize, i64 *ray_count) {
    if (max_depth <= 0 || scene->n_lights <= 0) return 0;

    i32 lid = -1;
    f32 light_pmf = 0.0f;
    if (!pbrt_light_sampler_sample_no_ctx(power_ls, samp->get_1d(samp->ctx), &lid, &light_pmf) ||
        lid < 0 || lid >= scene->n_lights || !(light_pmf > 0.0f))
        return 0;

    const PbrtLight *light = &scene->lights[lid];
    Vec2f ul0 = samp->get_2d(samp->ctx);
    Vec2f ul1 = samp->get_2d(samp->ctx);
    PbrtLightLeSample les = pbrt_light_sample_le(light, ul0, ul1, swl, time,
                                                 pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!les.valid || !(les.pdf_pos > 0.0f) || !(les.pdf_dir > 0.0f) ||
        !spec_valid_nonzero(les.L))
        return 0;

    f32 p_l = light_pmf * les.pdf_pos;
    path[0] = vertex_create_light_le(light, lid, &les, p_l);

    f32 abs_cos = les.has_surface_normal ? v3_abs_dot(les.ray.d, les.n_light) : 1.0f;
    SampledSpectrum beta = les.L * (abs_cos / (p_l * les.pdf_dir));

    RayDiff rd = {};
    rd.ray = les.ray;
    rd.has_diffs = false;

    i32 n_verts = bdpt_random_walk(scene, swl, rd, samp, beta, les.pdf_dir,
                                   max_depth - 1, PBRT_TRANSPORT_IMPORTANCE,
                                   path + 1, regularize, ray_count);

    /* Correct subpath sampling densities for infinite / distant lights */
    if (path[0].is_infinite_light) {
        if (n_verts > 0) {
            path[1].pdf_fwd = les.pdf_pos;
            if (vertex_is_on_surface(&path[1]))
                path[1].pdf_fwd *= v3_abs_dot(les.ray.d, path[1].ng);
        }
        path[0].pdf_fwd = infinite_light_density(scene, power_ls, les.ray.d);
    }
    return n_verts + 1;
}

/* ============================================================================
 * 5. Geometry Term G, MISWeight (#552 / #347), & ConnectBDPT (#385)
 * ============================================================================ */

static SampledSpectrum bdpt_g(const PbrtScene *scene,
                              const PbrtBDPTVertex *v0, const PbrtBDPTVertex *v1,
                              const SampledWavelengths *swl, i64 *ray_count) {
    Vec3f d = v3_sub(v0->p, v1->p);
    f32 l2 = v3_len_sq(d);
    if (!(l2 > 0.0f)) return spec_zero();
    f32 g = 1.0f / l2;
    d = v3_scale(d, c_sqrtf(g));
    if (vertex_is_on_surface(v0)) g *= v3_abs_dot(v0->ns, d);
    if (vertex_is_on_surface(v1)) g *= v3_abs_dot(v1->ns, d);
    if (!(g > 0.0f)) return spec_zero();

    i32 med0 = vertex_get_medium(v0, v3_neg(d));
    SampledSpectrum tr = trace_tr_visibility(scene,
                                             v0->p, v0->p_err, v0->ng, med0,
                                             v1->p, v1->p_err, v1->ng,
                                             v0->time, swl, ray_count);
    return tr * spec_splat(g);
}

static f32 bdpt_mis_weight(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                           PbrtBDPTVertex *light_verts, PbrtBDPTVertex *cam_verts,
                           PbrtBDPTVertex *sampled, i32 s, i32 t, f32 crop_splat_scale) {
    if (s + t == 2)
        return 1.0f;

    PbrtBDPTVertex *qs       = (s == 1) ? sampled : (s > 0 ? &light_verts[s - 1] : nullptr);
    PbrtBDPTVertex *pt       = (t == 1) ? sampled : (t > 0 ? &cam_verts[t - 1]   : nullptr);
    PbrtBDPTVertex *qs_minus = (s > 1) ? &light_verts[s - 2] : nullptr;
    PbrtBDPTVertex *pt_minus = (t > 1) ? &cam_verts[t - 2]   : nullptr;

    /* Save mutated scalar fields to avoid copying full PbrtBDPTVertex structs */
    bool saved_pt_delta = false, saved_qs_delta = false;
    f32  saved_pt_rev = 0.0f, saved_ptm_rev = 0.0f;
    f32  saved_qs_rev = 0.0f, saved_qsm_rev = 0.0f;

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
        qs->pdf_rev = vertex_pdf(scene, pt, pt_minus, qs);
    }
    if (qs_minus) {
        saved_qsm_rev = qs_minus->pdf_rev;
        qs_minus->pdf_rev = vertex_pdf(scene, qs, pt, qs_minus);
    }

    f32 sum_ri = 0.0f;

    /* Hypothetical strategies along the camera subpath (t >= 2 only) */
    f32 ri = 1.0f;
    for (i32 i = t - 1; i > 0; --i) {
        ri *= remap0(cam_verts[i].pdf_rev) / remap0(cam_verts[i].pdf_fwd);
        /* mmp/pbrt-v4#347: crop-window scaling for hypothetical t' == 1 strategy */
        if (i == 1) ri /= crop_splat_scale;
        if (!cam_verts[i].delta && !cam_verts[i - 1].delta)
            sum_ri += ri;
    }

    /* Hypothetical strategies along the light subpath */
    ri = 1.0f;
    for (i32 i = s - 1; i >= 0; --i) {
        const PbrtBDPTVertex *lv = (s == 1 && i == 0) ? sampled : &light_verts[i];
        ri *= remap0(lv->pdf_rev) / remap0(lv->pdf_fwd);
        bool delta_light_v = (i > 0) ? light_verts[i - 1].delta
                                     : vertex_is_delta_light(scene, lv);
        if (!lv->delta && !delta_light_v)
            sum_ri += ri;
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

    f32 w = 1.0f / (1.0f + sum_ri);
    return (c_isfinitef(w) && w >= 0.0f) ? w : 0.0f;
}

static SampledSpectrum bdpt_connect(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                    const SampledWavelengths *swl,
                                    PbrtBDPTVertex *light_verts, PbrtBDPTVertex *cam_verts,
                                    i32 s, i32 t, BDPTGenericSampler *samp,
                                    f32 crop_splat_scale,
                                    Vec2f *out_p_raster, bool *out_has_p_raster,
                                    f32 *out_mis_weight, i64 *ray_count) {
    if (out_has_p_raster) *out_has_p_raster = false;
    if (out_mis_weight)   *out_mis_weight   = 0.0f;

    if (s < 0 || t < 1 || (s == 0 && t < 2) || (s == 1 && t == 1))
        return spec_zero();
    /* Ignore invalid connections when camera endpoint is an escaped/infinite light vertex */
    if (t > 1 && s != 0 && cam_verts[t - 1].kind == BDPT_VERTEX_LIGHT)
        return spec_zero();

    SampledSpectrum L = spec_zero();
    PbrtBDPTVertex sampled = {};

    if (s == 0) {
        /* Interpret camera subpath directly as complete path hitting light */
        const PbrtBDPTVertex *pt = &cam_verts[t - 1];
        if (vertex_is_light(pt))
            L = vertex_le(scene, pt, &cam_verts[t - 2], swl) * pt->beta;

    } else if (t == 1) {
        /* Connect light subpath vertex qs directly to camera lens */
        const PbrtBDPTVertex *qs = &light_verts[s - 1];
        if (vertex_is_connectible(scene, qs)) {
            Vec2f u_cam = samp->get_2d(samp->ctx);
            PbrtCameraWiSample cs = {};
            if (pbrt_camera_sample_wi(&scene->camera, qs->p, qs->ng, qs->time, u_cam, &cs) &&
                cs.pdf > 0.0f) {
                if (out_p_raster)     *out_p_raster     = cs.p_raster;
                if (out_has_p_raster) *out_has_p_raster = true;

                sampled = vertex_create_camera_lens(cs.p_lens, cs.n_lens, cs.time, cs.medium_id,
                                                    cs.Wi / spec_splat(cs.pdf));
                L = qs->beta * vertex_f(qs, &sampled, PBRT_TRANSPORT_IMPORTANCE) * sampled.beta;
                if (vertex_is_on_surface(qs)) {
                    L *= v3_abs_dot(cs.wi, qs->ns);
                    /* #385 Site 2: Veach CorrectShadingNormal for t == 1 light vertex */
                    if (qs->kind == BDPT_VERTEX_SURFACE)
                        L *= correct_shading_normal(qs->ng, qs->ns, qs->wo, cs.wi,
                                                    PBRT_TRANSPORT_IMPORTANCE);
                }
                if (spec_valid_nonzero(L)) {
                    i32 med0 = vertex_get_medium(qs, cs.wi);
                    SampledSpectrum tr = trace_tr_visibility(scene,
                                                             qs->p, qs->p_err, qs->ng, med0,
                                                             cs.p_lens, vec3(0.0f, 0.0f, 0.0f),
                                                             cs.n_lens, qs->time, swl, ray_count);
                    /* mmp/pbrt-v4#347: crop-window splat scaling */
                    L *= tr * spec_splat(crop_splat_scale);
                }
            }
        }

    } else if (s == 1) {
        /* Sample point on a light source and connect to camera subpath vertex pt */
        const PbrtBDPTVertex *pt = &cam_verts[t - 1];
        if (vertex_is_connectible(scene, pt) && scene->n_lights > 0) {
            i32 lid = -1;
            f32 p_l = 0.0f;
            if (pbrt_light_sampler_sample_no_ctx(power_ls, samp->get_1d(samp->ctx), &lid, &p_l) &&
                lid >= 0 && lid < scene->n_lights && p_l > 0.0f) {
                PbrtLightSampleCtx ctx;
                if (vertex_is_on_surface(pt)) {
                    ctx = pbrt_light_ctx_surface(pt->p, pt->p_err, pt->ng, pt->ns, pt->time);
                    if (pt->kind == BDPT_VERTEX_SURFACE) {
                        u32 flags = pbrt_bsdf_flags(&pt->bsdf);
                        if (bxdf_is_reflective(flags) && !bxdf_is_transmissive(flags))
                            ctx.p = pbrt_offset_ray_origin(pt->p, pt->p_err, pt->ng, pt->wo);
                        else if (bxdf_is_transmissive(flags) && !bxdf_is_reflective(flags))
                            ctx.p = pbrt_offset_ray_origin(pt->p, pt->p_err, pt->ng, v3_neg(pt->wo));
                    }
                } else {
                    ctx = pbrt_light_ctx_point(pt->p, pt->time);
                }

                /* allow_incomplete_pdf = false for bidirectional consistency */
                PbrtLightLiSample ls = pbrt_light_sample_li(&scene->lights[lid], ctx,
                                                            samp->get_2d(samp->ctx), swl, false,
                                                            pbrt_tex_eval_alpha,
                                                            (void *)&scene->textures);
                if (ls.valid && spec_valid_nonzero(ls.L) && ls.pdf > 0.0f) {
                    sampled = vertex_create_light_li(&scene->lights[lid], lid, &ls, pt->time,
                                                     ls.L / spec_splat(ls.pdf * p_l));
                    sampled.pdf_fwd = vertex_pdf_light_origin(scene, power_ls, &sampled, pt);
                    L = pt->beta * vertex_f(pt, &sampled, PBRT_TRANSPORT_RADIANCE) * sampled.beta;
                    if (vertex_is_on_surface(pt))
                        L *= v3_abs_dot(ls.wi, pt->ns);
                    if (spec_valid_nonzero(L)) {
                        i32 med0 = vertex_get_medium(pt, ls.wi);
                        L *= trace_tr_visibility(scene,
                                                 pt->p, pt->p_err, pt->ng, med0,
                                                 sampled.p, sampled.p_err, sampled.ng,
                                                 pt->time, swl, ray_count);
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
                    L *= bdpt_g(scene, qs, pt, swl, ray_count);
            }
        }
    }

    if (!spec_valid_nonzero(L))
        return spec_zero();

    f32 mis_w = bdpt_mis_weight(scene, power_ls, light_verts, cam_verts,
                                &sampled, s, t, crop_splat_scale);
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
    i32                     n_weight_films;
    i32                     spp;
    i32                     max_depth;
    i32                     seed;
    f32                     crop_splat_scale;
    bool                    regularize;
    bool                    disable_pixel_jitter;
    bool                    disable_wavelength_jitter;
    bool                    visualize_strategies;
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

    f32 rd_scale = f32_max(0.125f, 1.0f / c_sqrtf((f32)ctx->spp));
    i64 local_rays = 0;
    i64 local_samples = 0;

    for (i32 py = y0; py < y1; ++py) {
        for (i32 px = x0; px < x1; ++px) {
            Point2i p_pixel = pt2i(px, py);
            for (i32 s_idx = 0; s_idx < ctx->spp; ++s_idx) {
                pbrt_sampler_start_pixel(&samp, p_pixel, s_idx, 0);

                f32 lu = ctx->disable_wavelength_jitter ? 0.5f : pbrt_sampler_get_1d(&samp);
                SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene->film, lu);

                Vec2f u_pix = ctx->disable_pixel_jitter ? vec2(0.5f, 0.5f)
                                                        : pbrt_sampler_get_pixel_2d(&samp);
                PbrtFilterSample fs = pbrt_filter_sample(&scene->film.filter, u_pix);
                PbrtCameraSample cs = {
                    .p_film        = vec2((f32)px + 0.5f + fs.p.x, (f32)py + 0.5f + fs.p.y),
                    .time          = ctx->disable_pixel_jitter ? 0.5f : pbrt_sampler_get_1d(&samp),
                    .p_lens        = ctx->disable_pixel_jitter ? vec2(0.5f, 0.5f)
                                                               : pbrt_sampler_get_2d(&samp),
                    .filter_weight = fs.weight,
                };

                RayDiff rd = {};
                f32 cam_w = pbrt_camera_generate_ray_diff(&scene->camera, cs, &swl, &rd);
                SampledSpectrum L = spec_zero();

                if (cam_w > 0.0f) {
                    if (!ctx->disable_pixel_jitter && rd.has_diffs)
                        ray_diff_scale(&rd, rd_scale);

                    i32 n_cam = bdpt_gen_camera_subpath(scene, rd, &swl, &gsamp,
                                                        max_cam, spec_splat(cam_w),
                                                        cam_verts, ctx->regularize, &local_rays);
                    i32 n_light = bdpt_gen_light_subpath(scene, ctx->power_ls, &swl, &gsamp,
                                                         max_light, cam_verts[0].time,
                                                         light_verts, ctx->regularize, &local_rays);

                    for (i32 t = 1; t <= n_cam; ++t) {
                        for (i32 s = 0; s <= n_light; ++s) {
                            i32 depth = t + s - 2;
                            if ((s == 1 && t == 1) || depth < 0 || depth > max_depth)
                                continue;

                            Vec2f p_film_new = vec2(0.0f, 0.0f);
                            bool has_p_new = false;
                            f32 mis_w = 0.0f;
                            SampledSpectrum Lpath = bdpt_connect(scene, ctx->power_ls, &swl,
                                                                 light_verts, cam_verts, s, t,
                                                                 &gsamp, ctx->crop_splat_scale,
                                                                 &p_film_new, &has_p_new,
                                                                 &mis_w, &local_rays);

                            if (spec_valid_nonzero(Lpath) && ctx->weight_films) {
                                SampledSpectrum val = ctx->visualize_weights
                                                          ? Lpath
                                                          : (mis_w > 0.0f ? (Lpath / spec_splat(mis_w))
                                                                          : spec_zero());
                                i32 bidx = bdpt_buffer_index(s, t);
                                if (bidx >= 0 && bidx < ctx->n_weight_films &&
                                    ctx->weight_films[bidx].rgb_pixels) {
                                    Vec2f p_vis = has_p_new ? p_film_new : cs.p_film;
                                    pbrt_film_add_splat(&ctx->weight_films[bidx], p_vis, val, &swl);
                                }
                            }

                            if (t != 1) {
                                L += Lpath;
                            } else if (spec_valid_nonzero(Lpath) && has_p_new) {
                                pbrt_film_add_splat(&scene->film, p_film_new, Lpath, &swl);
                            }
                        }
                    }

                    if (spec_has_nan(L) || !c_isfinitef(pbrt_swl_to_y(L, &swl)))
                        L = spec_zero();
                }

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

void pbrt_integrate_bdpt(PbrtScene *scene, const PbrtSceneOptions *opts,
                         PbrtRenderStats *out_stats) {
    f64 t0 = sys_time_sec();
    if (out_stats) memset(out_stats, 0, sizeof(*out_stats));
    if (!scene) return;

    ensure_worker_pool(opts);

    i32 spp = (opts && opts->spp_override > 0) ? opts->spp_override : scene->sampler.spp;
    if (spp < 1) spp = 1;
    i32 max_depth = scene->integrator.max_depth >= 0 ? scene->integrator.max_depth : 5;
    bool vis_strat = scene->integrator.visualize_strategies;
    bool vis_wt    = scene->integrator.visualize_weights;
    if ((vis_strat || vis_wt) && max_depth > 5)
        max_depth = 5;

    i32 seed = (opts && opts->seed != 0) ? opts->seed : scene->sampler.seed;

    /* BDPT uses PowerLightSampler (context-less light sampling matching pbrt-v4) */
    PbrtLightSampler power_ls = {};
    pbrt_light_sampler_init(&power_ls, PBRT_LSAMPLER_POWER, scene->lights, scene->n_lights);

    PbrtFilm *weight_films = nullptr;
    i32 n_weight_films = 0;
    if (vis_strat || vis_wt) {
        n_weight_films = (1 + max_depth) * (6 + max_depth) / 2;
        weight_films = (PbrtFilm *)sys_alloc_zero((usize)n_weight_films * sizeof(PbrtFilm));
        if (weight_films) {
            PbrtFilter box = {};
            pbrt_filter_init_box(&box, vec2(0.5f, 0.5f));
            PbrtFilmConfig fcfg = pbrt_film_config_default(scene->film.full_resolution.x,
                                                           scene->film.full_resolution.y);
            fcfg.diagonal_mm = scene->film.diagonal_m * 1000.0f;
            for (i32 depth = 0; depth <= max_depth; ++depth) {
                for (i32 s = 0; s <= depth + 2; ++s) {
                    i32 t = depth + 2 - s;
                    if (t == 0 || (s == 1 && t == 1)) continue;
                    i32 bi = bdpt_buffer_index(s, t);
                    if (bi >= 0 && bi < n_weight_films)
                        pbrt_film_init(&weight_films[bi], &fcfg, &box);
                }
            }
            pbrt_filter_destroy(&box);
        }
    }

    BDPTTileCtx ctx = {
        .scene                     = scene,
        .power_ls                  = &power_ls,
        .weight_films              = weight_films,
        .n_weight_films            = n_weight_films,
        .spp                       = spp,
        .max_depth                 = max_depth,
        .seed                      = seed,
        .crop_splat_scale          = bdpt_crop_splat_scale(&scene->film),
        .regularize                = scene->integrator.regularize,
        .disable_pixel_jitter      = (opts && opts->disable_pixel_jitter) ||
                                     scene->disable_pixel_jitter,
        .disable_wavelength_jitter = (opts && opts->disable_wavelength_jitter) ||
                                     scene->disable_wavelength_jitter,
        .visualize_strategies      = vis_strat,
        .visualize_weights         = vis_wt,
        .total_rays                = 0,
        .samples_completed         = 0,
    };

    Bounds2i pb = scene->film.pixel_bounds;
    sys_parallel_for_2d(pb.pmin.x, pb.pmin.y, pb.pmax.x, pb.pmax.y, 16, 16,
                        bdpt_tile_worker, &ctx);

    f32 inv_spp = 1.0f / (f32)spp;

    if (weight_films) {
        for (i32 depth = 0; depth <= max_depth; ++depth) {
            for (i32 s = 0; s <= depth + 2; ++s) {
                i32 t = depth + 2 - s;
                if (t == 0 || (s == 1 && t == 1)) continue;
                i32 bi = bdpt_buffer_index(s, t);
                if (bi >= 0 && bi < n_weight_films && weight_films[bi].rgb_pixels) {
                    char fname[64];
                    c_snprintf(fname, sizeof(fname), "bdpt_d%02d_s%02d_t%02d.exr", depth, s, t);
                    pbrt_film_write_image(&weight_films[bi], fname, inv_spp);
                    pbrt_film_destroy(&weight_films[bi]);
                }
            }
        }
        sys_free(weight_films);
    }

    pbrt_light_sampler_destroy(&power_ls);

    if (out_stats) {
        out_stats->render_time_sec   = sys_time_sec() - t0;
        out_stats->total_rays        = atomic_load_explicit(&ctx.total_rays, memory_order_relaxed);
        out_stats->samples_completed = atomic_load_explicit(&ctx.samples_completed, memory_order_relaxed);
        out_stats->splat_scale       = inv_spp;
    }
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
    f32                     crop_splat_scale;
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

                f32 lu = ctx->disable_wavelength_jitter ? 0.5f : pbrt_sampler_get_1d(&samp);
                SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene->film, lu);

                i32 lid = -1;
                f32 p_l = 0.0f;
                if (!pbrt_light_sampler_sample_no_ctx(ctx->power_ls, pbrt_sampler_get_1d(&samp),
                                                      &lid, &p_l) ||
                    lid < 0 || lid >= scene->n_lights || !(p_l > 0.0f))
                    continue;

                const PbrtLight *light = &scene->lights[lid];
                f32 time  = pbrt_camera_sample_time(&scene->camera, pbrt_sampler_get_1d(&samp));
                Vec2f ul0 = pbrt_sampler_get_2d(&samp);
                Vec2f ul1 = pbrt_sampler_get_2d(&samp);
                PbrtLightLeSample les = pbrt_light_sample_le(light, ul0, ul1, &swl, time,
                                                             pbrt_tex_eval_alpha,
                                                             (void *)&scene->textures);
                if (!les.valid || !(les.pdf_pos > 0.0f) || !(les.pdf_dir > 0.0f) ||
                    !spec_valid_nonzero(les.L))
                    continue;

                /* Directly visible emissive light source (t == 1, s == 1) */
                if (les.has_surface_normal) {
                    Vec2f u_cam = pbrt_sampler_get_2d(&samp);
                    PbrtCameraWiSample cs = {};
                    if (pbrt_camera_sample_wi(&scene->camera, les.p_light, les.n_light,
                                              time, u_cam, &cs) && cs.pdf > 0.0f) {
                        SampledSpectrum Le = pbrt_light_l_area(light, les.p_light, les.n_light,
                                                               les.uv_light, cs.wi, &swl,
                                                               nullptr, nullptr);
                        f32 abs_cos_l = v3_abs_dot(les.n_light, cs.wi);
                        if (spec_valid_nonzero(Le) && abs_cos_l > 0.0f) {
                            SampledSpectrum tr = trace_tr_visibility(
                                scene,
                                les.p_light, les.p_light_err, les.n_light, light->medium_id,
                                cs.p_lens, vec3(0.0f, 0.0f, 0.0f), cs.n_lens,
                                time, &swl, &local_rays);
                            if (spec_valid_nonzero(tr)) {
                                /* Unbiased area-density estimator matching les.pdf_pos */
                                SampledSpectrum L = Le * tr * cs.Wi *
                                                    (abs_cos_l * ctx->crop_splat_scale /
                                                     (p_l * les.pdf_pos * cs.pdf));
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

                f32 abs_cos = les.has_surface_normal ? v3_abs_dot(les.ray.d, les.n_light) : 1.0f;
                SampledSpectrum beta = les.L * (abs_cos / (p_l * les.pdf_pos * les.pdf_dir));
                i32 skip_guard = 0;

                while (spec_valid_nonzero(beta)) {
                    SurfaceInteraction si = {};
                    f32 t_hit = PBRT_INF;
                    ++local_rays;
                    if (!pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH,
                                              &si, &t_hit))
                        break;

                    pbrt_si_compute_differentials(&si, &rd, &scene->camera, ctx->spp);

                    PbrtBSDF bsdf = {};
                    if (!pbrt_scene_eval_bsdf(scene, &si, &swl, true, -1.0f, &bsdf,
                                              nullptr, nullptr)) {
                        si_skip_intersection(&si, &rd, t_hit);
                        if (++skip_guard > 1024) break;
                        continue;
                    }
                    skip_guard = 0;

                    if (depth++ == ctx->max_depth)
                        break;

                    /* Connect surface vertex directly to camera (t == 1) */
                    Vec2f u_cam = pbrt_sampler_get_2d(&samp);
                    PbrtCameraWiSample cs = {};
                    if (pbrt_camera_sample_wi(&scene->camera, si.p, si.n, si.time, u_cam, &cs) &&
                        cs.pdf > 0.0f) {
                        /* #385 Site 4: Veach CorrectShadingNormal on LightPath camera connection */
                        f32 csn = correct_shading_normal(si.n, si.shading.n, si.wo, cs.wi,
                                                         PBRT_TRANSPORT_IMPORTANCE);
                        SampledSpectrum f_val = pbrt_bsdf_f(&bsdf, si.wo, cs.wi,
                                                            PBRT_TRANSPORT_IMPORTANCE);
                        SampledSpectrum L = beta * f_val * cs.Wi *
                                            (v3_abs_dot(cs.wi, si.shading.n) * csn *
                                             ctx->crop_splat_scale / cs.pdf);
                        if (spec_valid_nonzero(L)) {
                            i32 med0 = si_get_medium(&si, rd.ray.medium_id, cs.wi);
                            SampledSpectrum tr = trace_tr_visibility(
                                scene,
                                si.p, si.p_err, si.n, med0,
                                cs.p_lens, vec3(0.0f, 0.0f, 0.0f), cs.n_lens,
                                si.time, &swl, &local_rays);
                            L *= tr;
                            if (spec_valid_nonzero(L))
                                pbrt_film_add_splat(&scene->film, cs.p_raster, L, &swl);
                        }
                    }

                    /* Sample BSDF for next bounce */
                    f32 uc  = pbrt_sampler_get_1d(&samp);
                    Vec2f u = pbrt_sampler_get_2d(&samp);
                    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, si.wo, uc, u,
                                                       PBRT_TRANSPORT_IMPORTANCE,
                                                       PBRT_RT_ALL, &swl);
                    if (!bs.valid)
                        break;

                    /* #385 Site 5: Veach CorrectShadingNormal on LightPath surface bounce */
                    f32 csn = correct_shading_normal(si.n, si.shading.n, si.wo, bs.wi,
                                                     PBRT_TRANSPORT_IMPORTANCE);
                    beta *= bs.f * (v3_abs_dot(bs.wi, si.shading.n) * csn / bs.pdf);
                    rd = si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);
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

    i32 spp = (opts && opts->spp_override > 0) ? opts->spp_override : scene->sampler.spp;
    if (spp < 1) spp = 1;
    i32 max_depth = scene->integrator.max_depth >= 0 ? scene->integrator.max_depth : 5;
    i32 seed = (opts && opts->seed != 0) ? opts->seed : scene->sampler.seed;

    if (scene->n_lights <= 0) {
        if (out_stats) {
            out_stats->render_time_sec = sys_time_sec() - t0;
            out_stats->splat_scale     = 1.0f / (f32)spp;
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
        out_stats->splat_scale       = 1.0f / (f32)spp;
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
    f32 value;
    i64 last_mod_iter;
    f32 value_backup;
    i64 mod_backup;
} MLTPrimarySample;

typedef struct MLTSampler {
    PbrtRNG           rng;
    f32               sigma;
    f32               large_step_prob;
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
                             i32 seed, f32 sigma, f32 large_step_prob, i32 stream_count) {
    memset(ms, 0, sizeof(*ms));
    u64 seq = pbrt_mix_bits(rng_seq_idx) ^ pbrt_mix_bits((u64)(u32)seed);
    pbrt_rng_set_sequence(&ms->rng, seq, 1ULL);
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
    ms->large_step = (pbrt_rng_f32(&ms->rng) < ms->large_step_prob);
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

PBRT_INLINE f32 mlt_small_step_mutate(PbrtRNG *rng, f32 v_in, f32 eff_sigma) {
    f32 u = pbrt_rng_f32(rng);
    f32 z = f32_clamp(2.0f * u - 1.0f, -0.999999f, 0.999999f);
    f32 delta = PBRT_SQRT2 * eff_sigma * c_erfinvf(z);
    f32 v = v_in + delta;
    v -= c_floorf(v);
    if (!c_isfinitef(v)) v = v_in;
    return f32_clamp(v, 0.0f, PBRT_ONE_MINUS_EPS);
}

static void mlt_sampler_ensure_ready(MLTSampler *ms, i32 index) {
    if (index < 0 || index > 1048576) return;
    if (index >= ms->X_cap) {
        i32 ncap = ms->X_cap ? ms->X_cap * 2 : 64;
        while (ncap <= index) ncap *= 2;
        MLTPrimarySample *nx = (MLTPrimarySample *)sys_realloc(
            ms->X, (usize)ncap * sizeof(MLTPrimarySample));
        if (!nx) return;
        for (i32 i = ms->X_cap; i < ncap; ++i) {
            nx[i].value         = 0.0f;
            nx[i].last_mod_iter = 0;
            nx[i].value_backup  = 0.0f;
            nx[i].mod_backup    = 0;
        }
        ms->X     = nx;
        ms->X_cap = ncap;
    }
    if (index >= ms->X_len)
        ms->X_len = index + 1;

    MLTPrimarySample *xi = &ms->X[index];
    if (xi->last_mod_iter < ms->last_large_step_iter) {
        xi->value         = pbrt_rng_f32(&ms->rng);
        xi->last_mod_iter = ms->last_large_step_iter;
    }

    if (ms->large_step) {
        xi->value_backup  = xi->value;
        xi->mod_backup    = xi->last_mod_iter;
        xi->value         = pbrt_rng_f32(&ms->rng);
        xi->last_mod_iter = ms->current_iter;
    } else {
        i64 n_small = ms->current_iter - xi->last_mod_iter;
        /* Advance (n_small - 1) skipped steps BEFORE backup for exact detailed balance */
        if (n_small > 1) {
            f32 eff_sigma = ms->sigma * c_sqrtf((f32)(n_small - 1));
            xi->value         = mlt_small_step_mutate(&ms->rng, xi->value, eff_sigma);
            xi->last_mod_iter = ms->current_iter - 1;
        }
        xi->value_backup  = xi->value;
        xi->mod_backup    = xi->last_mod_iter;
        xi->value         = mlt_small_step_mutate(&ms->rng, xi->value, ms->sigma);
        xi->last_mod_iter = ms->current_iter;
    }
}

static f32 mlt_sampler_get_1d(MLTSampler *ms) {
    i32 idx = ms->stream_idx + ms->stream_count * ms->sample_idx++;
    mlt_sampler_ensure_ready(ms, idx);
    if (!ms->X || idx < 0 || idx >= ms->X_cap) return 0.0f;
    return ms->X[idx].value;
}

static Vec2f mlt_sampler_get_2d(MLTSampler *ms) {
    f32 u0 = mlt_sampler_get_1d(ms);
    f32 u1 = mlt_sampler_get_1d(ms);
    return vec2(u0, u1);
}

static f32 mlt_samp_get_1d_cb(void *ctx) {
    return mlt_sampler_get_1d((MLTSampler *)ctx);
}

static Vec2f mlt_samp_get_2d_cb(void *ctx) {
    return mlt_sampler_get_2d((MLTSampler *)ctx);
}

PBRT_INLINE f32 mlt_scalar_c(SampledSpectrum L, const SampledWavelengths *swl) {
    if (!spec_valid_nonzero(L)) return 0.0f;
    f32 y = pbrt_swl_to_y(L, swl);
    return (c_isfinitef(y) && y > 0.0f) ? y : 0.0f;
}

static SampledSpectrum mlt_eval_L(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                  MLTSampler *ms, i32 depth, f32 crop_splat_scale,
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
        s = i32_clamp((i32)(mlt_sampler_get_1d(ms) * (f32)n_strategies), 0, n_strategies - 1);
        t = n_strategies - s;
    }

    f32 u_lam = disable_wavelength_jitter ? 0.5f : mlt_sampler_get_1d(ms);
    *out_swl = pbrt_film_sample_wavelengths(&scene->film, u_lam);

    Bounds2f sample_bounds = pbrt_film_sample_bounds(&scene->film);
    *out_p_raster = bounds2f_lerp(sample_bounds, mlt_sampler_get_2d(ms));

    PbrtCameraSample cs = {
        .p_film        = *out_p_raster,
        .time          = mlt_sampler_get_1d(ms),
        .p_lens        = mlt_sampler_get_2d(ms),
        .filter_weight = 1.0f,
    };

    RayDiff rd = {};
    f32 cam_w = pbrt_camera_generate_ray_diff(&scene->camera, cs, out_swl, &rd);
    if (!(cam_w > 0.0f)) return spec_zero();
    if (rd.has_diffs) {
        f32 diff_scale = f32_max(0.125f, 1.0f / c_sqrtf((f32)ms->mutations_per_pixel));
        ray_diff_scale(&rd, diff_scale);
    }

    BDPTGenericSampler gsamp = {
        .ctx    = ms,
        .get_1d = mlt_samp_get_1d_cb,
        .get_2d = mlt_samp_get_2d_cb,
        .spp    = ms->mutations_per_pixel,
    };

    if (bdpt_gen_camera_subpath(scene, rd, out_swl, &gsamp, t, spec_splat(cam_w),
                                cam_verts, regularize, ray_count) != t)
        return spec_zero();

    mlt_sampler_start_stream(ms, MLT_STREAM_LIGHT);
    if (bdpt_gen_light_subpath(scene, power_ls, out_swl, &gsamp, s, cam_verts[0].time,
                               light_verts, regularize, ray_count) != s)
        return spec_zero();

    mlt_sampler_start_stream(ms, MLT_STREAM_CONNECTION);
    Vec2f p_raster_new = vec2(0.0f, 0.0f);
    bool has_p_new = false;
    SampledSpectrum L = bdpt_connect(scene, power_ls, out_swl, light_verts, cam_verts,
                                     s, t, &gsamp, crop_splat_scale,
                                     &p_raster_new, &has_p_new, nullptr, ray_count) *
                        spec_splat((f32)n_strategies);
    if (has_p_new)
        *out_p_raster = p_raster_new;
    return spec_valid_nonzero(L) ? L : spec_zero();
}

PBRT_INLINE void mlt_splat_weighted(PbrtFilm *film, SampledSpectrum L, f32 w, f32 c,
                                    Vec2f p, const SampledWavelengths *swl) {
    if (w > 0.0f && c > 0.0f && spec_valid_nonzero(L)) {
        SampledSpectrum Lw = L * spec_splat(w / c);
        if (spec_valid_nonzero(Lw))
            pbrt_film_add_splat(film, p, Lw, swl);
    }
}

typedef struct MLTBootCtx {
    const PbrtScene        *scene;
    const PbrtLightSampler *power_ls;
    f32                    *weights;
    i32                     max_depth;
    i32                     mutations_per_pixel;
    i32                     seed;
    f32                     sigma;
    f32                     large_step_prob;
    f32                     crop_splat_scale;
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
    if (!cam_verts || !light_verts) {
        if (cam_verts && cam_verts != stack_cam) sys_free(cam_verts);
        if (light_verts && light_verts != stack_light) sys_free(light_verts);
        return;
    }

    i64 local_rays = 0;
    for (i64 i = start; i < end; ++i) {
        for (i32 depth = 0; depth <= max_depth; ++depth) {
            i64 ridx = i * (i64)n_depths + (i64)depth;
            MLTSampler ms;
            mlt_sampler_init(&ms, ctx->mutations_per_pixel, (u64)ridx, ctx->seed,
                             ctx->sigma, ctx->large_step_prob, MLT_NUM_STREAMS);
            Vec2f p_raster = vec2(0.0f, 0.0f);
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
    f32                     sigma;
    f32                     large_step_prob;
    f32                     crop_splat_scale;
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
    if (!cam_verts || !light_verts) {
        if (cam_verts && cam_verts != stack_cam) sys_free(cam_verts);
        if (light_verts && light_verts != stack_light) sys_free(light_verts);
        return;
    }

    i64 local_rays = 0;
    i64 local_muts = 0;

    for (i64 ci = start; ci < end; ++ci) {
        i64 m_end = (ci + 1) * ctx->n_total_mutations / ctx->n_chains;
        if (m_end > ctx->n_total_mutations) m_end = ctx->n_total_mutations;
        i64 m_start = ci * ctx->n_total_mutations / ctx->n_chains;
        i64 n_chain_mut = m_end - m_start;
        if (n_chain_mut <= 0) continue;

        PbrtRNG chain_rng = pbrt_rng_make((u64)ci ^ pbrt_mix_bits((u64)(u32)ctx->seed), 7ULL);
        i32 boot_idx = pbrt_alias_sample(ctx->boot_table, pbrt_rng_f32(&chain_rng),
                                         nullptr, nullptr);
        i32 depth = boot_idx % n_depths;

        MLTSampler ms;
        mlt_sampler_init(&ms, ctx->mutations_per_pixel, (u64)boot_idx, ctx->seed,
                         ctx->sigma, ctx->large_step_prob, MLT_NUM_STREAMS);

        Vec2f p_cur = vec2(0.0f, 0.0f);
        SampledWavelengths swl_cur = {};
        SampledSpectrum L_cur = mlt_eval_L(ctx->scene, ctx->power_ls, &ms, depth,
                                           ctx->crop_splat_scale, ctx->regularize,
                                           ctx->disable_wavelength_jitter,
                                           cam_verts, light_verts, &p_cur, &swl_cur,
                                           &local_rays);
        f32 c_cur = mlt_scalar_c(L_cur, &swl_cur);

        /* Reseed ms.rng uniquely per chain after reproducing bootstrap state so
         * chains starting from the same bootstrap index diverge independently. */
        u64 div_seq = pbrt_mix_bits(pbrt_mix_bits((u64)ci) ^
                                    pbrt_mix_bits((u64)(u32)ctx->seed) ^
                                    0x9E3779B97F4A7C15ULL);
        pbrt_rng_set_sequence(&ms.rng, div_seq, 13ULL);

        /* Deferred current-state weight accumulation: flushes once per state transition */
        f32 w_cur_acc = 0.0f;

        for (i64 j = 0; j < n_chain_mut; ++j) {
            mlt_sampler_start_iteration(&ms);

            Vec2f p_prop = vec2(0.0f, 0.0f);
            SampledWavelengths swl_prop = {};
            SampledSpectrum L_prop = mlt_eval_L(ctx->scene, ctx->power_ls, &ms, depth,
                                                ctx->crop_splat_scale, ctx->regularize,
                                                ctx->disable_wavelength_jitter,
                                                cam_verts, light_verts, &p_prop, &swl_prop,
                                                &local_rays);
            f32 c_prop = mlt_scalar_c(L_prop, &swl_prop);

            f32 accept;
            if (c_cur > 0.0f)
                accept = f32_min(1.0f, c_prop / c_cur);
            else
                accept = (c_prop > 0.0f) ? 1.0f : 0.0f;

            w_cur_acc += (1.0f - accept);

            if (pbrt_rng_f32(&chain_rng) < accept) {
                mlt_splat_weighted(&ctx->scene->film, L_cur, w_cur_acc, c_cur, p_cur, &swl_cur);
                p_cur     = p_prop;
                L_cur     = L_prop;
                swl_cur   = swl_prop;
                c_cur     = c_prop;
                w_cur_acc = accept;
                mlt_sampler_accept(&ms);
            } else {
                mlt_splat_weighted(&ctx->scene->film, L_prop, accept, c_prop, p_prop, &swl_prop);
                mlt_sampler_reject(&ms);
            }
            ++local_muts;
        }

        mlt_splat_weighted(&ctx->scene->film, L_cur, w_cur_acc, c_cur, p_cur, &swl_cur);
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

    if (scene->n_lights <= 0) {
        if (out_stats) out_stats->render_time_sec = sys_time_sec() - t0;
        return;
    }

    i32 max_depth = scene->integrator.max_depth >= 0 ? scene->integrator.max_depth : 5;
    i32 n_depths  = max_depth + 1;
    i32 mut_pp    = (opts && opts->spp_override > 0)
                        ? opts->spp_override
                        : (scene->integrator.mutations_per_pixel > 0
                               ? scene->integrator.mutations_per_pixel
                               : 100);
    if (mut_pp < 1) mut_pp = 1;

    i32 n_bootstrap = scene->integrator.bootstrap_samples > 0
                          ? scene->integrator.bootstrap_samples
                          : 100000;
    i32 max_boot = 16000000 / n_depths;
    if (n_bootstrap > max_boot) n_bootstrap = max_boot;
    if (n_bootstrap < 1) n_bootstrap = 1;

    i32 n_chains = scene->integrator.chains > 0 ? scene->integrator.chains : 1000;
    f32 sigma    = scene->integrator.sigma > 0.0f ? scene->integrator.sigma : 0.01f;
    f32 large_p  = (scene->integrator.large_step_prob > 0.0f &&
                    scene->integrator.large_step_prob <= 1.0f)
                       ? scene->integrator.large_step_prob
                       : 0.3f;
    i32 seed = (opts && opts->seed != 0) ? opts->seed : scene->integrator.seed;
    bool regularize = scene->integrator.regularize;
    bool disable_wl = (opts && opts->disable_wavelength_jitter) ||
                      scene->disable_wavelength_jitter;

    f32 crop_splat_scale = bdpt_crop_splat_scale(&scene->film);

    PbrtLightSampler power_ls = {};
    pbrt_light_sampler_init(&power_ls, PBRT_LSAMPLER_POWER, scene->lights, scene->n_lights);

    i32 n_boot_total = n_bootstrap * n_depths;
    f32 *boot_weights = (f32 *)sys_alloc_zero((usize)n_boot_total * sizeof(f32));
    if (!boot_weights) {
        pbrt_light_sampler_destroy(&power_ls);
        if (out_stats) out_stats->render_time_sec = sys_time_sec() - t0;
        return;
    }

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

    f64 w_sum = 0.0;
    for (i32 i = 0; i < n_boot_total; ++i)
        w_sum += (f64)boot_weights[i];

    // v4 forms this ratio in Float before multiplying the double sum.
    f32 b = (f32)(((f32)n_depths / (f32)n_boot_total) * w_sum);
    i64 total_rays = atomic_load_explicit(&bctx.total_rays, memory_order_relaxed);
    i64 total_muts = 0;

    if (w_sum > 0.0 && c_isfinitef(b) && b > 0.0f) {
        AliasTable boot_table = {};
        pbrt_alias_init(&boot_table, boot_weights, n_boot_total);

        Bounds2f sample_bounds = pbrt_film_sample_bounds(&scene->film);
        i64 n_total_mutations = (i64)bounds2f_area(sample_bounds) * (i64)mut_pp;
        if (n_total_mutations < 1) n_total_mutations = 1;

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
        out_stats->splat_scale       = (w_sum > 0.0) ? (b / (f32)mut_pp) : 0.0f;
    }
}
