/*
 * integrators/path.c — P5-A Ray Integrators:
 *   - pbrt_integrate_volpath         (PRIMARY default — 19-scene pbrt-v4/ll parity)
 *   - pbrt_integrate_path            (surface-only fast path + Regularize + TabulatedBSSRDF)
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

#define PBRT_SHADOW_EPS      1e-4f
#define PBRT_TILE_SIZE       16
#define PBRT_MAX_SKIP_STEPS  1024

/* Exact pbrt-v4 16-sample sequences for BSDF::rho() albedo estimation (VisibleSurface) */
static const f32 g_uc_rho[16] = {
    0.75741637f, 0.37870818f, 0.7083487f,  0.18935409f,
    0.9149363f,  0.35417435f, 0.5990858f,  0.09467703f,
    0.8578725f,  0.45746812f, 0.686759f,   0.17708716f,
    0.9674518f,  0.2995429f,  0.5083201f,  0.047338516f
};

static const Vec2f g_u_rho[16] = {
    { 0.855985f, 0.570367f }, { 0.381823f, 0.851844f },
    { 0.285328f, 0.764262f }, { 0.733380f, 0.114073f },
    { 0.542663f, 0.344465f }, { 0.127274f, 0.414848f },
    { 0.964700f, 0.947162f }, { 0.594089f, 0.643463f },
    { 0.095109f, 0.170369f }, { 0.825444f, 0.263359f },
    { 0.429467f, 0.454469f }, { 0.244460f, 0.816459f },
    { 0.756135f, 0.731258f }, { 0.516165f, 0.152852f },
    { 0.180888f, 0.214174f }, { 0.898579f, 0.503897f }
};

PBRT_INLINE u64 hash_f32(f32 v) {
    return pbrt_murmur_hash64a(&v, sizeof(v), 0);
}

PBRT_INLINE u64 hash_vec3(Vec3f v) {
    return pbrt_murmur_hash64a(&v, sizeof(v), 0);
}

PBRT_INLINE bool spec_all_finite(SampledSpectrum s) {
    return c_isfinitef(s[0]) && c_isfinitef(s[1]) &&
           c_isfinitef(s[2]) && c_isfinitef(s[3]);
}

PBRT_INLINE bool spec_is_valid_radiance(SampledSpectrum s) {
    return spec_all_finite(s) && !spec_has_nan(s);
}

/* Exact pbrt-v4 SurfaceInteraction::GetMedium(w) with IsMediumTransition() semantics */
PBRT_INLINE i32 si_get_medium(const SurfaceInteraction *si, Vec3f w, i32 ray_medium_id) {
    if (si->medium_inside != si->medium_outside)
        return (v3_dot(w, si->n) > 0.0f) ? si->medium_outside : si->medium_inside;
    return ray_medium_id;
}

PBRT_INLINE RayDiff ray_diff_from_ray(Ray r) {
    RayDiff rd;
    rd.ray = r;
    rd.has_diffs = false;
    rd.rx_o = vec3_splat(0.0f);
    rd.rx_d = vec3_splat(0.0f);
    rd.ry_o = vec3_splat(0.0f);
    rd.ry_d = vec3_splat(0.0f);
    return rd;
}

/* Exact pbrt-v4 SurfaceInteraction::ComputeDifferentials respecting disableTextureFiltering */
PBRT_INLINE void compute_si_diffs(const PbrtScene *scene, SurfaceInteraction *si,
                                  const RayDiff *rd, i32 spp, bool disable_tex_filt) {
    if (disable_tex_filt) {
        si->dpdx = vec3_splat(0.0f);
        si->dpdy = vec3_splat(0.0f);
        si->dudx = 0.0f;
        si->dvdx = 0.0f;
        si->dudy = 0.0f;
        si->dvdy = 0.0f;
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
PBRT_INLINE void si_skip_intersection(const SurfaceInteraction *si, RayDiff *rd, f32 t_hit) {
    i32 next_med = si_get_medium(si, rd->ray.d, rd->ray.medium_id);
    rd->ray = pbrt_spawn_ray(si->p, si->p_err, si->n, rd->ray.time, rd->ray.d, next_med);
    if (rd->has_diffs) {
        rd->rx_o = v3_add(rd->rx_o, v3_scale(rd->rx_d, t_hit));
        rd->ry_o = v3_add(rd->ry_o, v3_scale(rd->ry_d, t_hit));
    }
}

/* Exact pbrt-v4 SurfaceInteraction::SpawnRay(rayi, bsdf, wi, flags, eta) */
static RayDiff si_spawn_ray_diff(const SurfaceInteraction *si, const RayDiff *rayi,
                                 Vec3f wi, u32 flags, f32 eta) {
    i32 next_med = si_get_medium(si, wi, rayi->ray.medium_id);
    RayDiff rd = ray_diff_from_ray(
        pbrt_spawn_ray(si->p, si->p_err, si->n, rayi->ray.time, wi, next_med));

    if (rayi->has_diffs) {
        Vec3f n = si->shading.n;
        Vec3f dndx = v3_add(v3_scale(si->shading.dndu, si->dudx),
                            v3_scale(si->shading.dndv, si->dvdx));
        Vec3f dndy = v3_add(v3_scale(si->shading.dndu, si->dudy),
                            v3_scale(si->shading.dndv, si->dvdy));
        Vec3f dwodx = v3_sub(v3_neg(rayi->rx_d), si->wo);
        Vec3f dwody = v3_sub(v3_neg(rayi->ry_d), si->wo);

        if (flags == PBRT_BXDF_SPECULAR_REFL) {
            rd.has_diffs = true;
            rd.rx_o = v3_add(si->p, si->dpdx);
            rd.ry_o = v3_add(si->p, si->dpdy);

            f32 wo_dot_n = v3_dot(si->wo, n);
            f32 dwo_dot_n_dx = v3_dot(dwodx, n) + v3_dot(si->wo, dndx);
            f32 dwo_dot_n_dy = v3_dot(dwody, n) + v3_dot(si->wo, dndy);
            rd.rx_d = v3_add(v3_sub(wi, dwodx),
                             v3_scale(v3_add(v3_scale(dndx, wo_dot_n),
                                             v3_scale(n, dwo_dot_n_dx)),
                                      2.0f));
            rd.ry_d = v3_add(v3_sub(wi, dwody),
                             v3_scale(v3_add(v3_scale(dndy, wo_dot_n),
                                             v3_scale(n, dwo_dot_n_dy)),
                                      2.0f));
        } else if (flags == PBRT_BXDF_SPECULAR_TRANS) {
            if (v3_dot(si->wo, n) < 0.0f) {
                n = v3_neg(n);
                dndx = v3_neg(dndx);
                dndy = v3_neg(dndy);
            }
            f32 wi_dot_n = v3_dot(wi, n);
            if (c_fabsf(wi_dot_n) > 1e-8f && c_fabsf(eta) > 1e-8f) {
                rd.has_diffs = true;
                rd.rx_o = v3_add(si->p, si->dpdx);
                rd.ry_o = v3_add(si->p, si->dpdy);

                f32 wo_dot_n = v3_dot(si->wo, n);
                f32 dwo_dot_n_dx = v3_dot(dwodx, n) + v3_dot(si->wo, dndx);
                f32 dwo_dot_n_dy = v3_dot(dwody, n) + v3_dot(si->wo, dndy);
                f32 inv_eta = 1.0f / eta;
                f32 mu = wo_dot_n * inv_eta - c_fabsf(wi_dot_n);
                f32 dmu_scale = inv_eta + (inv_eta * inv_eta) * (wo_dot_n / wi_dot_n);
                f32 dmudx = dwo_dot_n_dx * dmu_scale;
                f32 dmudy = dwo_dot_n_dy * dmu_scale;

                rd.rx_d = v3_add(v3_sub(wi, v3_scale(dwodx, eta)),
                                 v3_add(v3_scale(dndx, mu), v3_scale(n, dmudx)));
                rd.ry_d = v3_add(v3_sub(wi, v3_scale(dwody, eta)),
                                 v3_add(v3_scale(dndy, mu), v3_scale(n, dmudy)));
            }
        }
    }

    if (rd.has_diffs) {
        f32 lrx_d = v3_len_sq(rd.rx_d);
        f32 lry_d = v3_len_sq(rd.ry_d);
        f32 lrx_o = v3_len_sq(rd.rx_o);
        f32 lry_o = v3_len_sq(rd.ry_o);
        if (!c_isfinitef(lrx_d) || !c_isfinitef(lry_d) ||
            !c_isfinitef(lrx_o) || !c_isfinitef(lry_o) ||
            lrx_d > 1e16f || lry_d > 1e16f || lrx_o > 1e16f || lry_o > 1e16f) {
            rd.has_diffs = false;
        }
    }
    return rd;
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

/* Surface-only visibility check skipping PBRT_MAT_NONE interfaces when present */
static bool path_unoccluded(const PbrtScene *scene, bool has_transparent,
                            Vec3f p0, Vec3f err0, Vec3f n0,
                            Vec3f p1, Vec3f err1, Vec3f n1,
                            f32 time, i64 *ray_count) {
    Vec3f cur_o = pbrt_offset_ray_origin(p0, err0, n0, v3_sub(p1, p0));
    Vec3f target = pbrt_offset_ray_origin(p1, err1, n1, v3_sub(cur_o, p1));

    if (!has_transparent) {
        Vec3f seg = v3_sub(target, cur_o);
        f32 dist2 = v3_len_sq(seg);
        if (!(dist2 > 0.0f) || !c_isfinitef(dist2)) return true;
        f32 dist = c_sqrtf(dist2);
        Vec3f dir = v3_scale(seg, 1.0f / dist);
        f32 t_max = dist * (1.0f - PBRT_SHADOW_EPS);
        if (!(t_max > 0.0f)) return true;
        ++(*ray_count);
        return !pbrt_scene_intersect_p(scene, ray_make(cur_o, dir, time, -1),
                                       t_max, PBRT_ALPHA_U_HASH);
    }

    for (i32 step = 0; step < PBRT_MAX_SKIP_STEPS; ++step) {
        Vec3f seg = v3_sub(target, cur_o);
        f32 dist2 = v3_len_sq(seg);
        if (!(dist2 > 0.0f) || !c_isfinitef(dist2)) return true;
        f32 dist = c_sqrtf(dist2);
        Vec3f dir = v3_scale(seg, 1.0f / dist);
        f32 t_max = dist * (1.0f - PBRT_SHADOW_EPS);
        if (!(t_max > 0.0f)) return true;

        SurfaceInteraction si;
        f32 t_hit = t_max;
        ++(*ray_count);
        if (!pbrt_scene_intersect(scene, ray_make(cur_o, dir, time, -1),
                                  t_max, PBRT_ALPHA_U_HASH, &si, &t_hit)) {
            return true;
        }
        if (!pbrt_material_is_transparent(&scene->materials, si.material_id))
            return false;
        cur_o = pbrt_offset_ray_origin(si.p, si.p_err, si.n, dir);
        if (v3_dot(v3_sub(target, cur_o), dir) <= 0.0f)
            return true;
    }
    return false;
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

    Vec3f exit_ns = (v3_len_sq(bss->hit.ns) > 1e-12f)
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
    f32                 ray_diff_scale;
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
    i32                 ao_illum_id;
    f32                 ao_illum_scale;
    bool                ao_cos_sample;
    f32                 ao_max_dist;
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
        si->dpdx = vec3_splat(0.0f);
        si->dpdy = vec3_splat(0.0f);
        si->dudx = 0.0f;
        si->dvdx = 0.0f;
        si->dudy = 0.0f;
        si->dvdy = 0.0f;
        return;
    }
    u8 mdf = (si->material_id >= 0 && si->material_id < rctx->n_mats && rctx->mat_needs_diffs)
             ? rctx->mat_needs_diffs[si->material_id]
             : 1u;
    bool need = (depth == 0 && visible_surf != nullptr) ||
                ((mdf & 1u) != 0u) ||
                (rd->has_diffs && ((mdf & 2u) != 0u) && rctx->any_mat_needs_diffs);
    if (!need) {
        si->dpdx = vec3_splat(0.0f);
        si->dpdy = vec3_splat(0.0f);
        si->dudx = 0.0f;
        si->dvdx = 0.0f;
        si->dudy = 0.0f;
        si->dvdy = 0.0f;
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
    const f32  rd_scale   = ctx->ray_diff_scale;
    const PbrtLiFn li_fn  = ctx->li_fn;

    const bool fast_rgb = (film->kind == PBRT_FILM_RGB);
    const i32 fx0 = film->pixel_bounds.pmin.x;
    const i32 fy0 = film->pixel_bounds.pmin.y;
    const i32 fw  = film->width;
    const f32 max_c = film->max_component_value;
    PbrtRGBPixel *rgb_pixels = film->rgb_pixels;

    i64 local_rays = 0;

    for (i32 py = y0; py < y1; ++py) {
        for (i32 px = x0; px < x1; ++px) {
            Point2i p_pix = pt2i(px, py);
            f64 sum_r = 0.0, sum_g = 0.0, sum_b = 0.0, sum_w = 0.0;

            for (i32 s = 0; s < spp; ++s) {
                pbrt_sampler_start_pixel(sampler, p_pix, s, 0);

                f32 lu = pbrt_sampler_get_1d(sampler);
                if (no_wl_jit) lu = 0.5f;
                SampledWavelengths swl = pbrt_film_sample_wavelengths(film_ro, lu);

                Vec2f u_pix = pbrt_sampler_get_pixel_2d(sampler);
                PbrtFilterSample fs = pbrt_filter_sample(filter, u_pix);
                PbrtCameraSample cs;
                cs.p_film = vec2((f32)px + fs.p.x + 0.5f, (f32)py + fs.p.y + 0.5f);
                cs.time = pbrt_sampler_get_1d(sampler);
                cs.p_lens = pbrt_sampler_get_2d(sampler);
                cs.filter_weight = fs.weight;
                if (no_pix_jit) {
                    cs.p_film = vec2((f32)px + 0.5f, (f32)py + 0.5f);
                    cs.time = 0.5f;
                    cs.p_lens = vec2(0.5f, 0.5f);
                    cs.filter_weight = 1.0f;
                }

                RayDiff rd;
                f32 cam_w;
                if (use_diffs) {
                    cam_w = pbrt_camera_generate_ray_diff(cam, cs, &swl, &rd);
                } else {
                    Ray r;
                    cam_w = pbrt_camera_generate_ray(cam, cs, &swl, &r);
                    rd = ray_diff_from_ray(r);
                }

                SampledSpectrum L = spec_zero();
                PbrtVisibleSurface vs = {};
                if (cam_w > 0.0f) {
                    if (rd.has_diffs) {
                        if (no_tex_flt)
                            ray_diff_scale(&rd, 0.0f);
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
                    if (c_isfinitef(rgb.x) && c_isfinitef(rgb.y) && c_isfinitef(rgb.z)) {
                        f32 m = f32_max(rgb.x, f32_max(rgb.y, rgb.z));
                        if (m > max_c && m > 0.0f)
                            rgb = v3_scale(rgb, max_c / m);
                        f64 wt = (f64)cs.filter_weight;
                        sum_r += wt * (f64)rgb.x;
                        sum_g += wt * (f64)rgb.y;
                        sum_b += wt * (f64)rgb.z;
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
            i32 d = (i32)c_sqrtf((f32)spp);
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
    WorkerNvdbCache *thread_nvdb = (scene->media.count > 0)
        ? (WorkerNvdbCache *)sys_alloc_zero((usize)nthreads * sizeof(WorkerNvdbCache))
        : nullptr;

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
    ctx.ray_diff_scale            = f32_max(0.125f, 1.0f / c_sqrtf((f32)spp));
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
        ctx.ao_illum_id = cs->illuminant_id;
        PbrtSpecParam ill_sp = pbrt_spec_param_named(ctx.ao_illum_id);
        f32 phot = pbrt_spec_param_to_photometric(&ill_sp);
        pbrt_spec_param_destroy(&ill_sp);
        ctx.ao_illum_scale = (phot > 0.0f && c_isfinitef(phot)) ? (1.0f / phot) : 1.0f;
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
        out_stats->splat_scale       = 1.0f / (f32)spp;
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
    f32 pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > 0.0f) || !c_isfinitef(pdf)) {
        st->T_ray = spec_zero();
        return false;
    }

    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    SampledSpectrum vpdf = spec_splat(pdf);
    st->T_ray = (st->T_ray * T_maj * sigma_n) / vpdf;
    st->r_l   = (st->r_l * T_maj * sigma_maj) / vpdf;
    st->r_u   = (st->r_u * T_maj * sigma_n) / vpdf;

    f32 avg_r = spec_avg(st->r_l + st->r_u);
    if (!(avg_r > 0.0f) || !c_isfinitef(avg_r) ||
        !spec_all_finite(st->T_ray) || !spec_all_finite(st->r_l) || !spec_all_finite(st->r_u)) {
        st->T_ray = spec_zero();
        return false;
    }

    SampledSpectrum Tr = st->T_ray / spec_splat(avg_r);
    if (spec_max_comp(Tr) < 0.05f) {
        constexpr f32 q = 0.75f;
        if (pbrt_rng_f32(st->rng) < q) {
            st->T_ray = spec_zero();
        } else {
            st->T_ray = st->T_ray / spec_splat(1.0f - q);
        }
    }

    return spec_any_nonzero(st->T_ray);
}

static SampledSpectrum volpath_sample_ld(const PbrtScene *scene,
                                         const RayTileCtx *rctx,
                                         const SurfaceInteraction *si,
                                         const PbrtBSDF *bsdf,
                                         Vec3f med_p, Vec3f med_wo, f32 med_time,
                                         f32 med_g, i32 ray_medium_id,
                                         const SampledWavelengths *swl,
                                         PbrtSampler *sampler,
                                         SampledSpectrum beta,
                                         SampledSpectrum r_p,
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

    f32 u_light_sel = pbrt_sampler_get_1d(sampler);
    i32 light_idx = -1;
    f32 light_pmf = 0.0f;
    bool got_light = pbrt_light_sampler_sample(&scene->light_sampler, ctx, u_light_sel,
                                               &light_idx, &light_pmf);
    Vec2f u_light = pbrt_sampler_get_2d(sampler);
    if (!got_light || light_idx < 0 || light_idx >= scene->n_lights || !(light_pmf > 0.0f))
        return spec_zero();

    const PbrtLight *light = &scene->lights[light_idx];
    PbrtLightLiSample ls = pbrt_light_sample_li(light, ctx, u_light, swl, true,
                                                pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!ls.valid || !spec_any_nonzero(ls.L) || !(ls.pdf > 0.0f) || !c_isfinitef(ls.pdf))
        return spec_zero();

    f32 p_l = light_pmf * ls.pdf;
    if (!(p_l > 0.0f) || !c_isfinitef(p_l))
        return spec_zero();

    Vec3f wo = bsdf ? si->wo : med_wo;
    Vec3f wi = ls.wi;
    SampledSpectrum f_hat;
    f32 scatter_pdf = 0.0f;
    if (bsdf) {
        f32 abs_cos = v3_abs_dot(wi, si->shading.n);
        if (ls.is_delta) {
            f_hat = pbrt_bsdf_f(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) * spec_splat(abs_cos);
        } else {
            f_hat = pbrt_bsdf_f_and_pdf(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL,
                                        &scatter_pdf) * spec_splat(abs_cos);
        }
    } else {
        f32 p_hg = pbrt_hg_p(v3_dot(wo, wi), med_g);
        f_hat = spec_splat(p_hg);
        scatter_pdf = p_hg;
    }
    if (!spec_any_nonzero(f_hat) || !spec_all_finite(f_hat))
        return spec_zero();

    /* Initial shadow ray origin, target & medium */
    Vec3f cur_o;
    f32 time;
    i32 cur_med;
    if (bsdf) {
        cur_o   = pbrt_offset_ray_origin(si->p, si->p_err, si->n, v3_sub(ls.p_light, si->p));
        time    = si->time;
        cur_med = si_get_medium(si, wi, ray_medium_id);
    } else {
        cur_o   = med_p;
        time    = med_time;
        cur_med = ray_medium_id;
    }
    Vec3f target = pbrt_offset_ray_origin(ls.p_light, ls.p_light_err, ls.n_light,
                                          v3_sub(cur_o, ls.p_light));

    SampledSpectrum T_ray = spec_splat(1.0f);
    SampledSpectrum r_l   = spec_splat(1.0f);
    SampledSpectrum r_u   = spec_splat(1.0f);

    /* Fast path: shadow ray in vacuum with no transparent interfaces in scene */
    if (cur_med < 0 && !rctx->has_transparent) {
        Vec3f seg = v3_sub(target, cur_o);
        f32 dist2 = v3_len_sq(seg);
        if (dist2 > 0.0f && c_isfinitef(dist2)) {
            f32 dist = c_sqrtf(dist2);
            Vec3f dir = v3_scale(seg, 1.0f / dist);
            f32 t_max = dist * (1.0f - PBRT_SHADOW_EPS);
            if (t_max > 0.0f) {
                ++(*ray_count);
                if (pbrt_scene_intersect_p(scene, ray_make(cur_o, dir, time, -1),
                                           t_max, PBRT_ALPHA_U_HASH)) {
                    return spec_zero();
                }
            }
        }
    } else {
        /* Full volumetric + transparent-interface ratio-tracking shadow ray */
        PbrtRNG rng = pbrt_rng_make(hash_vec3(cur_o), hash_vec3(v3_sub(target, cur_o)));

        for (i32 step = 0; step < PBRT_MAX_SKIP_STEPS; ++step) {
            Vec3f seg = v3_sub(target, cur_o);
            f32 dist2 = v3_len_sq(seg);
            if (!(dist2 > 0.0f) || !c_isfinitef(dist2)) break;

            f32 dist = c_sqrtf(dist2);
            Vec3f dir = v3_scale(seg, 1.0f / dist);
            f32 t_max = dist * (1.0f - PBRT_SHADOW_EPS);
            if (!(t_max > 0.0f)) break;

            Ray shadow_ray = ray_make(cur_o, dir, time, cur_med);
            SurfaceInteraction hit_si;
            f32 t_hit = t_max;
            ++(*ray_count);
            bool hit = pbrt_scene_intersect(scene, shadow_ray, t_max,
                                            PBRT_ALPHA_U_HASH, &hit_si, &t_hit);

            if (hit && !pbrt_material_is_transparent(&scene->materials, hit_si.material_id))
                return spec_zero();

            if (cur_med >= 0) {
                const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, cur_med);
                if (med) {
                    f32 seg_t = hit ? t_hit : t_max;
                    CNanoVdbAccessor *acc_d = rctx->thread_nvdb
                        ? &rctx->thread_nvdb[sampler - rctx->thread_samplers].acc_d
                        : nullptr;
                    if (med->tracking.density && acc_d) {
                        if (PBRT_UNLIKELY(acc_d->grid != med->tracking.density))
                            c_nanovdb_accessor_init(acc_d, med->tracking.density);
                        PbrtTrackingRay seg = pbrt_tracking_ray(shadow_ray, seg_t);
                        pbrt_nvdb_ratio(&med->tracking, &seg, &rng, acc_d, &T_ray, &r_l, &r_u);
                    } else if (!pbrt_medium_nvdb_ratio_track_achrom_acc(med, shadow_ray, seg_t, &rng,
                                                                 acc_d, &T_ray, &r_l, &r_u)) {
                        VolShadowTMajCtx sctx = { T_ray, r_l, r_u, &rng };
                        f32 u_maj = pbrt_rng_f32(&rng);
                        SampledSpectrum T_maj = pbrt_sample_t_maj(med, shadow_ray, seg_t, u_maj,
                                                                  &rng, swl,
                                                                  volpath_shadow_tmaj_cb, &sctx);
                        T_ray = sctx.T_ray;
                        r_l   = sctx.r_l;
                        r_u   = sctx.r_u;
                        if (!(T_maj[0] > 0.0f) || !c_isfinitef(T_maj[0])) {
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

            cur_med = si_get_medium(&hit_si, dir, cur_med);
            cur_o   = pbrt_offset_ray_origin(hit_si.p, hit_si.p_err, hit_si.n, dir);
            if (v3_dot(v3_sub(target, cur_o), dir) <= 0.0f)
                break;
        }
    }

    r_l = r_l * r_p * spec_splat(p_l);
    r_u = r_u * r_p * spec_splat(scatter_pdf);
    f32 denom = ls.is_delta ? spec_avg(r_l) : spec_avg(r_l + r_u);
    if (!(denom > 0.0f) || !c_isfinitef(denom))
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
        !(sigma_maj[0] > 0.0f) || !c_isfinitef(sigma_maj[0]) ||
        !(T_maj[0] > 0.0f) || !c_isfinitef(T_maj[0])) {
        st->terminated = true;
        return false;
    }

    /* Emissive participating medium (e.g. explosion!) */
    if (*st->depth < st->max_depth && spec_any_nonzero(mp.Le)) {
        f32 pdf_e = sigma_maj[0] * T_maj[0];
        if (pdf_e > 0.0f && c_isfinitef(pdf_e)) {
            SampledSpectrum vpdf = spec_splat(pdf_e);
            SampledSpectrum betap = (*st->beta * T_maj) / vpdf;
            SampledSpectrum r_e   = (*st->r_u * sigma_maj * T_maj) / vpdf;
            f32 r_e_avg = spec_avg(r_e);
            if (r_e_avg > 0.0f && c_isfinitef(r_e_avg)) {
                SampledSpectrum em = (betap * mp.sigma_a * mp.Le) / spec_splat(r_e_avg);
                if (spec_is_valid_radiance(em))
                    *st->L = *st->L + em;
            }
        }
    }

    /* Compute medium event probabilities from hero channel [0] */
    f32 p_absorb  = f32_max(0.0f, mp.sigma_a[0] / sigma_maj[0]);
    f32 p_scatter = f32_max(0.0f, mp.sigma_s[0] / sigma_maj[0]);
    f32 p_null    = f32_max(0.0f, 1.0f - p_absorb - p_scatter);
    f32 p_sum     = p_absorb + p_scatter + p_null;
    if (!(p_sum > 0.0f) || !c_isfinitef(p_sum)) {
        st->terminated = true;
        return false;
    }

    f32 um = pbrt_rng_f32(st->rng) * p_sum;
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
        f32 pdf = T_maj[0] * mp.sigma_s[0];
        if (!(pdf > 0.0f) || !c_isfinitef(pdf)) {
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
                                                st->ray_count);

            Vec2f u_ph = pbrt_sampler_get_2d(st->sampler);
            f32 ph_pdf = 0.0f;
            Vec3f wi = pbrt_sample_hg(wo, mp.g, u_ph, &ph_pdf);
            if (!(ph_pdf > 0.0f) || !c_isfinitef(ph_pdf)) {
                st->terminated = true;
            } else {
                f32 ph_p = pbrt_hg_p(v3_dot(wo, wi), mp.g);
                *st->beta = *st->beta * spec_splat(ph_p / ph_pdf);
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
        f32 pdf = T_maj[0] * sigma_n[0];
        if (!(pdf > 0.0f) || !c_isfinitef(pdf)) {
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
    PbrtBlackbodyCache bb_cache = {};
    SampledSpectrum L    = spec_zero();
    SampledSpectrum beta = spec_splat(1.0f);
    SampledSpectrum r_u  = spec_splat(1.0f);
    SampledSpectrum r_l  = spec_splat(1.0f);
    bool specular_bounce = false;
    bool any_non_specular_bounces = false;
    i32 depth = 0;
    f32 eta_scale = 1.0f;
    PbrtLightSampleCtx prev_intr_ctx = {};

    for (;;) {
        SurfaceInteraction si;
        f32 t_hit = PBRT_INF;
        ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        if (rd.ray.medium_id >= 0) {
            const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, rd.ray.medium_id);
            if (med) {
                f32 t_max = hit ? t_hit : PBRT_INF;
                u64 h0 = hash_f32(pbrt_sampler_get_1d(sampler));
                u64 h1 = hash_f32(pbrt_sampler_get_1d(sampler));
                PbrtRNG rng = pbrt_rng_make(h0, h1);
                f32 u_maj = pbrt_sampler_get_1d(sampler);

                /* Fused scalar achromatic NanoVDB delta-tracking fast path (non-emissive & emissive) */
                f32 ru_avg_pre = spec_avg(r_u);
                if (!spec_any_nonzero(beta) || !(ru_avg_pre > 0.0f) || !c_isfinitef(ru_avg_pre))
                    return L;
                f32 t_scat = 0.0f, rl_scale = 1.0f, g_scat = 0.0f;
                WorkerNvdbCache *nv_cache = rctx->thread_nvdb
                    ? &rctx->thread_nvdb[sampler - rctx->thread_samplers]
                    : nullptr;
                i32 nv_rc;
                if (med->tracking.density && !med->is_emissive && nv_cache) {
                    CNanoVdbAccessor *acc = &nv_cache->acc_d;
                    if (PBRT_UNLIKELY(acc->grid != med->tracking.density))
                        c_nanovdb_accessor_init(acc, med->tracking.density);
                    PbrtTrackingRay seg = pbrt_tracking_ray(rd.ray, t_max);
                    PbrtTrackingHit scatter;
                    nv_rc = pbrt_nvdb_delta(&med->tracking, &seg, u_maj, &rng, acc, &scatter);
                    if (nv_rc == 1) t_scat = scatter.t;
                    rl_scale = scatter.rl_scale;
                    g_scat = med->tracking.g;
                } else {
                    nv_rc = pbrt_medium_nvdb_delta_track_achrom_acc(
                        med, rd.ray, t_max, u_maj, &rng,
                        nv_cache ? &nv_cache->acc_d : nullptr,
                        nv_cache ? &nv_cache->acc_t : nullptr,
                        &bb_cache, swl, depth < rctx->max_depth, beta, 1.0f / ru_avg_pre, &L,
                        &t_scat, &rl_scale, &g_scat);
                }
                if (nv_rc == 2) {
                    return L;
                } else if (nv_rc == 1) {
                    if (depth++ >= rctx->max_depth)
                        return L;
                    Vec3f p  = ray_at(rd.ray, t_scat);
                    Vec3f wo = v3_neg(rd.ray.d);
                    L = L + volpath_sample_ld(scene, rctx, nullptr, nullptr,
                                              p, wo, rd.ray.time, g_scat, rd.ray.medium_id,
                                              swl, sampler, beta, r_u, ray_count);
                    Vec2f u_ph = pbrt_sampler_get_2d(sampler);
                    f32 ph_pdf = 0.0f;
                    Vec3f wi = pbrt_sample_hg(wo, g_scat, u_ph, &ph_pdf);
                    if (!(ph_pdf > 0.0f) || !c_isfinitef(ph_pdf))
                        return L;
                    f32 ph_p = pbrt_hg_p(v3_dot(wo, wi), g_scat);
                    beta = beta * spec_splat(ph_p / ph_pdf);
                    r_l  = r_u / spec_splat(ph_pdf);
                    prev_intr_ctx = pbrt_light_ctx_point(p, rd.ray.time);
                    rd = ray_diff_from_ray(ray_make(p, wi, rd.ray.time, rd.ray.medium_id));
                    specular_bounce = false;
                    any_non_specular_bounces = true;
                    continue;
                } else if (nv_rc == 0) {
                    r_l = r_l * spec_splat(rl_scale);
                    if (!spec_all_finite(r_l))
                        return L;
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
                    SampledSpectrum T_maj = pbrt_sample_t_maj(med, rd.ray, t_max, u_maj,
                                                              &rng, swl, volpath_tmaj_cb, &mctx);
                    if (mctx.terminated || !spec_any_nonzero(beta) || !spec_any_nonzero(r_u))
                        return L;
                    if (mctx.scattered)
                        continue;

                    if (!(T_maj[0] > 0.0f) || !c_isfinitef(T_maj[0]))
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
                        f32 avg = spec_avg(r_u);
                        if (avg > 0.0f && c_isfinitef(avg))
                            L = L + (beta * Le) / spec_splat(avg);
                    } else {
                        f32 p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx, lid) *
                                  pbrt_light_pdf_li(light, prev_intr_ctx, rd.ray.d, true);
                        SampledSpectrum r_l_light = r_l * spec_splat(p_l);
                        f32 avg = spec_avg(r_u + r_l_light);
                        if (avg > 0.0f && c_isfinitef(avg))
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
                    f32 avg = spec_avg(r_u);
                    if (avg > 0.0f && c_isfinitef(avg))
                        L = L + (beta * Le) / spec_splat(avg);
                } else {
                    f32 p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx,
                                                     si.area_light_id) *
                              pbrt_light_pdf_li(area_l, prev_intr_ctx, rd.ray.d, true);
                    SampledSpectrum r_l_local = r_l * spec_splat(p_l);
                    f32 avg = spec_avg(r_u + r_l_local);
                    if (avg > 0.0f && c_isfinitef(avg))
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
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, &has_bssrdf)) {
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
                                      vec3_splat(0.0f), vec3_splat(0.0f), 0.0f, 0.0f,
                                      rd.ray.medium_id, swl, sampler, beta, r_u, ray_count);
        }
        prev_intr_ctx = pbrt_light_ctx_from_si(&si);

        /* BSDF bounce */
        i32 in_med = rd.ray.medium_id;
        Vec3f wo = si.wo;
        f32 uc = pbrt_sampler_get_1d(sampler);
        Vec2f u_bsdf = pbrt_sampler_get_2d(sampler);
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u_bsdf,
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
        if (!bs.valid || !(bs.pdf > 0.0f) || !c_isfinitef(bs.pdf))
            break;

        beta = beta * (bs.f * spec_splat(v3_abs_dot(bs.wi, si.shading.n) / bs.pdf));
        f32 p_b = bs.pdf_is_proportional
                  ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
                  : bs.pdf;
        if (p_b > 0.0f && c_isfinitef(p_b))
            r_l = r_u / spec_splat(p_b);
        else
            r_l = spec_zero();

        specular_bounce = bxdf_is_specular(bs.flags);
        any_non_specular_bounces = any_non_specular_bounces || !specular_bounce;
        if (bxdf_is_transmissive(bs.flags))
            eta_scale *= bs.eta * bs.eta;

        rd = si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);

        /* Subsurface scattering (TabulatedBSSRDF) */
        if (has_bssrdf && bxdf_is_transmissive(bs.flags)) {
            TabulatedBSSRDF bssrdf;
            if (!pbrt_material_get_bssrdf(&scene->materials, &scene->textures, si.material_id,
                                          &si, swl, &bssrdf))
                break;
            f32 u_bss1 = pbrt_sampler_get_1d(sampler);
            Vec2f u_bss2 = pbrt_sampler_get_2d(sampler);
            BSSRDFSample bss;
            if (!pbrt_scene_sample_bssrdf_sp(scene, orig_mat_id, &bssrdf, rd.ray.time,
                                             u_bss1, u_bss2, &bss)) {
                break;
            }
            if (!bss.valid || !spec_any_nonzero(bss.Sp) ||
                !(bss.pdf[0] > 0.0f) || !c_isfinitef(bss.pdf[0]) ||
                !spec_any_nonzero(bss.pdf)) {
                break;
            }

            beta = beta * (bss.Sp / spec_splat(bss.pdf[0]));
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
                                      vec3_splat(0.0f), vec3_splat(0.0f), 0.0f, 0.0f,
                                      in_med, swl, sampler, beta, r_u, ray_count);

            /* Sample continuation ray from Sw */
            f32 uc_sw = pbrt_sampler_get_1d(sampler);
            Vec2f u_sw = pbrt_sampler_get_2d(sampler);
            BSDFSample bs_sw = pbrt_bsdf_sample_f(&sw_bsdf, pi.wo, uc_sw, u_sw,
                                                  PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
            if (!bs_sw.valid || !(bs_sw.pdf > 0.0f) || !c_isfinitef(bs_sw.pdf))
                break;

            beta = beta * (bs_sw.f * spec_splat(v3_abs_dot(bs_sw.wi, pi.shading.n) / bs_sw.pdf));
            r_l  = r_u / spec_splat(bs_sw.pdf);
            specular_bounce = bxdf_is_specular(bs_sw.flags);
            rd = ray_diff_from_ray(pbrt_spawn_ray(pi.p, pi.p_err, pi.n, pi.time, bs_sw.wi,
                                                  si_get_medium(&pi, bs_sw.wi, in_med)));
        }

        /* Russian roulette */
        if (!spec_any_nonzero(beta) || !spec_all_finite(beta))
            break;
        f32 r_u_avg = spec_avg(r_u);
        if (!(r_u_avg > 0.0f) || !c_isfinitef(r_u_avg))
            break;
        SampledSpectrum rr_beta = beta * spec_splat(eta_scale / r_u_avg);
        f32 u_rr = pbrt_sampler_get_1d(sampler);
        f32 max_rr = spec_max_comp(rr_beta);
        if (max_rr < 1.0f && depth > 1) {
            f32 q = f32_max(0.0f, 1.0f - max_rr);
            if (u_rr < q)
                break;
            beta = beta / spec_splat(1.0f - q);
        }
    }

    return L;
}

static SampledSpectrum path_li(const PbrtScene *scene,
                               const RayTileCtx *rctx,
                               RayDiff rd,
                               SampledWavelengths *swl,
                               PbrtSampler *sampler,
                               PbrtVisibleSurface *visible_surf,
                               i64 *ray_count);

void pbrt_integrate_volpath(PbrtScene *scene, const PbrtSceneOptions *opts,
                            PbrtRenderStats *out_stats) {
    if (scene && scene->media.count == 0) {
        run_ray_integrator(scene, opts, path_li, false, out_stats);
        return;
    }
    run_ray_integrator(scene, opts, volpath_li, false, out_stats);
}

/* ============================================================================
 * 4. PathIntegrator (Surface-Only Fast Path + Regularize + TabulatedBSSRDF)
 * ============================================================================ */

static SampledSpectrum path_sample_ld(const PbrtScene *scene,
                                      const RayTileCtx *rctx,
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

    f32 u_sel = pbrt_sampler_get_1d(sampler);
    i32 light_idx = -1;
    f32 light_pmf = 0.0f;
    bool got_light = pbrt_light_sampler_sample(&scene->light_sampler, ctx, u_sel,
                                               &light_idx, &light_pmf);
    Vec2f u_light = pbrt_sampler_get_2d(sampler);
    if (!got_light || light_idx < 0 || light_idx >= scene->n_lights || !(light_pmf > 0.0f))
        return spec_zero();

    const PbrtLight *light = &scene->lights[light_idx];
    PbrtLightLiSample ls = pbrt_light_sample_li(light, ctx, u_light, swl, true,
                                                pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!ls.valid || !spec_any_nonzero(ls.L) || !(ls.pdf > 0.0f) || !c_isfinitef(ls.pdf))
        return spec_zero();

    Vec3f wo = si->wo;
    Vec3f wi = ls.wi;
    f32 p_b = 0.0f;
    f32 abs_cos = v3_abs_dot(wi, si->shading.n);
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

    if (!path_unoccluded(scene, rctx->has_transparent,
                         si->p, si->p_err, si->n,
                         ls.p_light, ls.p_light_err, ls.n_light,
                         si->time, ray_count)) {
        return spec_zero();
    }

    f32 p_l = light_pmf * ls.pdf;
    if (!(p_l > 0.0f) || !c_isfinitef(p_l))
        return spec_zero();

    if (ls.is_delta) {
        return (ls.L * f) / spec_splat(p_l);
    }
    if (defer_pdf)
        p_b = pbrt_bsdf_pdf(bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    f32 w_l = pbrt_power_heuristic(1, p_l, 1, p_b);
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
    SampledSpectrum beta = spec_splat(1.0f);
    SampledSpectrum r_u  = spec_splat(1.0f); /* Tracks multi-bounce hero BSSRDF wavelength PDF ratio */
    bool has_r_u = false;
    i32 depth = 0;
    f32 p_b = 0.0f;
    f32 eta_scale = 1.0f;
    bool specular_bounce = false;
    bool any_non_specular_bounces = false;
    PbrtLightSampleCtx prev_intr_ctx = {};

    for (;;) {
        SurfaceInteraction si;
        f32 t_hit = PBRT_INF;
        ++(*ray_count);
        bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        f32 inv_ru = 1.0f;
        if (has_r_u) {
            f32 avg = spec_avg(r_u);
            if (!(avg > 0.0f) || !c_isfinitef(avg))
                break;
            inv_ru = 1.0f / avg;
        }

        if (!hit) {
            for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                i32 lid = scene->infinite_lights[i];
                const PbrtLight *light = &scene->lights[lid];
                SampledSpectrum Le = pbrt_light_le(light, rd.ray, swl);
                if (!spec_any_nonzero(Le)) continue;
                if (depth == 0 || specular_bounce) {
                    L = L + beta * Le * spec_splat(inv_ru);
                } else {
                    f32 p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx, lid) *
                              pbrt_light_pdf_li(light, prev_intr_ctx, rd.ray.d, true);
                    f32 w_b = pbrt_power_heuristic(1, p_b, 1, p_l);
                    L = L + beta * Le * spec_splat(w_b * inv_ru);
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
                    L = L + beta * Le * spec_splat(inv_ru);
                } else {
                    f32 p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_intr_ctx,
                                                     si.area_light_id) *
                              pbrt_light_pdf_li(area_l, prev_intr_ctx, rd.ray.d, true);
                    f32 w_b = pbrt_power_heuristic(1, p_b, 1, p_l);
                    L = L + beta * Le * spec_splat(w_b * inv_ru);
                }
            }
        }

        i32 orig_mat_id = si.material_id;
        if (orig_mat_id < 0 || orig_mat_id >= scene->materials.n_materials ||
            scene->materials.materials[orig_mat_id].kind == PBRT_MAT_NONE) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }
        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        PbrtBSDF bsdf;
        bool has_bssrdf = false;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, &has_bssrdf)) {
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
            SampledSpectrum Ld = path_sample_ld(scene, rctx, &si, &bsdf, swl, sampler, ray_count);
            if (spec_any_nonzero(Ld))
                L = L + beta * Ld * spec_splat(inv_ru);
        }

        Vec3f wo = v3_neg(rd.ray.d);
        f32 uc = pbrt_sampler_get_1d(sampler);
        Vec2f u_bsdf = pbrt_sampler_get_2d(sampler);
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u_bsdf,
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
        if (!bs.valid || !(bs.pdf > 0.0f) || !c_isfinitef(bs.pdf))
            break;

        beta = beta * (bs.f * spec_splat(v3_abs_dot(bs.wi, si.shading.n) / bs.pdf));
        p_b = bs.pdf_is_proportional
              ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
              : bs.pdf;
        specular_bounce = bxdf_is_specular(bs.flags);
        any_non_specular_bounces = any_non_specular_bounces || !specular_bounce;
        if (bxdf_is_transmissive(bs.flags))
            eta_scale *= bs.eta * bs.eta;
        prev_intr_ctx = pbrt_light_ctx_from_si(&si);

        rd = si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);

        /* Subsurface scattering (TabulatedBSSRDF — hero-wavelength unbiased across multi-SSS) */
        if (has_bssrdf && bxdf_is_transmissive(bs.flags)) {
            TabulatedBSSRDF bssrdf;
            if (!pbrt_material_get_bssrdf(&scene->materials, &scene->textures, si.material_id,
                                          &si, swl, &bssrdf))
                break;
            f32 u_bss1 = pbrt_sampler_get_1d(sampler);
            Vec2f u_bss2 = pbrt_sampler_get_2d(sampler);
            BSSRDFSample bss;
            if (!pbrt_scene_sample_bssrdf_sp(scene, orig_mat_id, &bssrdf, rd.ray.time,
                                             u_bss1, u_bss2, &bss)) {
                break;
            }
            if (!bss.valid || !spec_any_nonzero(bss.Sp) ||
                !(bss.pdf[0] > 0.0f) || !c_isfinitef(bss.pdf[0]) ||
                !spec_any_nonzero(bss.pdf)) {
                break;
            }

            beta = beta * (bss.Sp / spec_splat(bss.pdf[0]));
            r_u  = r_u * (bss.pdf / spec_splat(bss.pdf[0]));
            has_r_u = true;
            if (!spec_all_finite(beta) || !spec_all_finite(r_u))
                break;
            f32 ru_avg_now = spec_avg(r_u);
            if (!(ru_avg_now > 0.0f) || !c_isfinitef(ru_avg_now))
                break;
            inv_ru = 1.0f / ru_avg_now;

            SurfaceInteraction pi;
            PbrtBSDF sw_bsdf;
            bssrdf_init_exit_si(&si, &bss, &pi, &sw_bsdf);
            prev_intr_ctx = pbrt_light_ctx_from_si(&pi);
            any_non_specular_bounces = true;
            if (rctx->regularize)
                pbrt_bsdf_regularize(&sw_bsdf);

            SampledSpectrum Ld = path_sample_ld(scene, rctx, &pi, &sw_bsdf, swl, sampler, ray_count);
            if (spec_any_nonzero(Ld))
                L = L + beta * Ld * spec_splat(inv_ru);

            f32 uc_sw = pbrt_sampler_get_1d(sampler);
            Vec2f u_sw = pbrt_sampler_get_2d(sampler);
            BSDFSample bs_sw = pbrt_bsdf_sample_f(&sw_bsdf, pi.wo, uc_sw, u_sw,
                                                  PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
            if (!bs_sw.valid || !(bs_sw.pdf > 0.0f) || !c_isfinitef(bs_sw.pdf))
                break;

            beta = beta * (bs_sw.f * spec_splat(v3_abs_dot(bs_sw.wi, pi.shading.n) / bs_sw.pdf));
            p_b = bs_sw.pdf;
            specular_bounce = bxdf_is_specular(bs_sw.flags);
            rd = ray_diff_from_ray(pbrt_spawn_ray(pi.p, pi.p_err, pi.n, pi.time, bs_sw.wi, -1));
        }

        if (!spec_any_nonzero(beta) || !spec_all_finite(beta))
            break;

        SampledSpectrum rr_beta = beta * spec_splat(eta_scale * inv_ru);
        f32 max_rr = spec_max_comp(rr_beta);
        if (max_rr < 1.0f && depth > 1) {
            f32 q = f32_max(0.0f, 1.0f - max_rr);
            if (pbrt_sampler_get_1d(sampler) < q)
                break;
            beta = beta / spec_splat(1.0f - q);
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
    SampledSpectrum beta = spec_splat(1.0f);
    bool specular_bounce = true;
    i32 depth = 0;
    const bool sample_lights = rctx->sp_sample_lights;
    const bool sample_bsdf   = rctx->sp_sample_bsdf;

    while (spec_any_nonzero(beta)) {
        SurfaceInteraction si;
        f32 t_hit = PBRT_INF;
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

        maybe_compute_si_diffs(scene, rctx, &si, &rd, depth, visible_surf);
        PbrtBSDF bsdf;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, nullptr)) {
            specular_bounce = true;
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        if (depth++ == rctx->max_depth)
            break;

        Vec3f wo = v3_neg(rd.ray.d);
        if (sample_lights && scene->n_lights > 0) {
            f32 u_sel = pbrt_sampler_get_1d(sampler);
            i32 lid = i32_min((i32)(u_sel * (f32)scene->n_lights), scene->n_lights - 1);
            f32 pmf = 1.0f / (f32)scene->n_lights;
            Vec2f u_light = pbrt_sampler_get_2d(sampler);
            PbrtLightSampleCtx ctx = pbrt_light_ctx_from_si(&si);
            PbrtLightLiSample ls = pbrt_light_sample_li(&scene->lights[lid], ctx, u_light,
                                                        swl, false,
                                                        pbrt_tex_eval_alpha,
                                                        (void *)&scene->textures);
            if (ls.valid && spec_any_nonzero(ls.L) && ls.pdf > 0.0f && c_isfinitef(ls.pdf)) {
                Vec3f wi = ls.wi;
                SampledSpectrum f = pbrt_bsdf_f(&bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) *
                                    spec_splat(v3_abs_dot(wi, si.shading.n));
                if (spec_any_nonzero(f) &&
                    path_unoccluded(scene, rctx->has_transparent,
                                    si.p, si.p_err, si.n,
                                    ls.p_light, ls.p_light_err, ls.n_light,
                                    si.time, ray_count)) {
                    L = L + (beta * f * ls.L) / spec_splat(pmf * ls.pdf);
                }
            }
        }

        if (sample_bsdf) {
            f32 uc = pbrt_sampler_get_1d(sampler);
            Vec2f u_bsdf = pbrt_sampler_get_2d(sampler);
            BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u_bsdf,
                                               PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, swl);
            if (!bs.valid || !(bs.pdf > 0.0f) || !c_isfinitef(bs.pdf))
                break;
            beta = beta * (bs.f * spec_splat(v3_abs_dot(bs.wi, si.shading.n) / bs.pdf));
            specular_bounce = bxdf_is_specular(bs.flags);
            rd = ray_diff_from_ray(pbrt_spawn_ray(si.p, si.p_err, si.n, si.time, bs.wi,
                                                  si_get_medium(&si, bs.wi, rd.ray.medium_id)));
        } else {
            f32 pdf;
            Vec3f wi;
            u32 flags = pbrt_bsdf_flags(&bsdf);
            if (bxdf_is_reflective(flags) && bxdf_is_transmissive(flags)) {
                wi = pbrt_sample_uniform_sphere(pbrt_sampler_get_2d(sampler));
                pdf = pbrt_uniform_sphere_pdf();
            } else {
                Frame nf = frame_from_z(v3_norm(si.n));
                wi = frame_from_local(nf, pbrt_sample_uniform_hemisphere(pbrt_sampler_get_2d(sampler)));
                pdf = pbrt_uniform_hemisphere_pdf();
                if (bxdf_is_reflective(flags) && v3_dot(wo, si.n) * v3_dot(wi, si.n) < 0.0f)
                    wi = v3_neg(wi);
                else if (bxdf_is_transmissive(flags) && v3_dot(wo, si.n) * v3_dot(wi, si.n) > 0.0f)
                    wi = v3_neg(wi);
            }
            beta = beta * (pbrt_bsdf_f(&bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE) *
                           spec_splat(v3_abs_dot(wi, si.shading.n) / pdf));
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
    f32             *beta;
    f32              u_mode;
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
    if (!(sigma_maj[0] > 0.0f) || !c_isfinitef(sigma_maj[0])) {
        st->terminated = true;
        return false;
    }

    f32 p_absorb  = f32_max(0.0f, mp.sigma_a[0] / sigma_maj[0]);
    f32 p_scatter = f32_max(0.0f, mp.sigma_s[0] / sigma_maj[0]);
    f32 p_null    = f32_max(0.0f, 1.0f - p_absorb - p_scatter);
    f32 p_sum     = p_absorb + p_scatter + p_null;
    if (!(p_sum > 0.0f) || !c_isfinitef(p_sum)) {
        st->terminated = true;
        return false;
    }

    f32 um = st->u_mode * p_sum;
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
        Vec2f u_ph = vec2(pbrt_rng_f32(st->rng), pbrt_rng_f32(st->rng));
        Vec3f wo = v3_neg(st->rd->ray.d);
        f32 ph_pdf = 0.0f;
        Vec3f wi = pbrt_sample_hg(wo, mp.g, u_ph, &ph_pdf);
        if (!(ph_pdf > 0.0f) || !c_isfinitef(ph_pdf)) {
            st->terminated = true;
            return false;
        }
        f32 ph_p = pbrt_hg_p(v3_dot(wo, wi), mp.g);
        *st->beta *= ph_p / ph_pdf;
        *st->rd = ray_diff_from_ray(ray_make(p, wi, st->rd->ray.time, st->rd->ray.medium_id));
        st->scattered = true;
        return false;
    } else {
        st->u_mode = pbrt_rng_f32(st->rng);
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
    f32 beta = 1.0f;
    i32 depth = 0;

    pbrt_swl_terminate_secondary(swl);

    for (;;) {
        SurfaceInteraction si;
        f32 t_hit = PBRT_INF;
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
                f32 t_max = hit ? t_hit : PBRT_INF;
                f32 u = pbrt_sampler_get_1d(sampler);
                f32 u_mode = pbrt_sampler_get_1d(sampler);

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
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, nullptr)) {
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

static bool ao_occluded(const PbrtScene *scene, bool has_transparent,
                        Ray ray, f32 max_dist, i64 *ray_count) {
    if (!(max_dist > 0.0f)) return false;
    if (!has_transparent) {
        ++(*ray_count);
        return pbrt_scene_intersect_p(scene, ray, max_dist, PBRT_ALPHA_U_HASH);
    }

    f32 rem = max_dist;
    for (i32 step = 0; step < PBRT_MAX_SKIP_STEPS; ++step) {
        SurfaceInteraction si;
        f32 t_hit = rem;
        ++(*ray_count);
        if (!pbrt_scene_intersect(scene, ray, rem, PBRT_ALPHA_U_HASH, &si, &t_hit))
            return false;
        if (!pbrt_material_is_transparent(&scene->materials, si.material_id))
            return true;
        if (c_isfinitef(rem)) {
            rem -= t_hit;
            if (!(rem > 0.0f)) return false;
        }
        ray = pbrt_spawn_ray(si.p, si.p_err, si.n, ray.time, ray.d, -1);
    }
    return false;
}

static SampledSpectrum ao_li(const PbrtScene *scene,
                             const RayTileCtx *rctx,
                             RayDiff rd,
                             SampledWavelengths *swl,
                             PbrtSampler *sampler,
                             PbrtVisibleSurface *visible_surf,
                             i64 *ray_count) {
    (void)visible_surf;

    for (i32 step = 0; step < PBRT_MAX_SKIP_STEPS; ++step) {
        SurfaceInteraction si;
        f32 t_hit = PBRT_INF;
        ++(*ray_count);
        if (!pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit))
            return spec_zero();

        maybe_compute_si_diffs(scene, rctx, &si, &rd, 0, visible_surf);
        PbrtBSDF bsdf;
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        /* True geometric normal (not shading normal), matching pbrt-v4 AOIntegrator */
        Vec3f n = v3_face_forward(v3_norm(si.n), v3_neg(rd.ray.d));
        Vec2f u = pbrt_sampler_get_2d(sampler);
        Vec3f wi_local;
        f32 pdf;
        if (rctx->ao_cos_sample) {
            wi_local = pbrt_sample_cosine_hemisphere(u);
            pdf = pbrt_cosine_hemisphere_pdf(c_fabsf(wi_local.z));
        } else {
            wi_local = pbrt_sample_uniform_hemisphere(u);
            pdf = pbrt_uniform_hemisphere_pdf();
        }
        if (!(pdf > 0.0f) || !c_isfinitef(pdf))
            return spec_zero();

        Frame f = frame_from_z(n);
        Vec3f wi = frame_from_local(f, wi_local);

        Ray ao_ray = pbrt_spawn_ray(si.p, si.p_err, si.n, si.time, wi, -1);
        if (!ao_occluded(scene, rctx->has_transparent, ao_ray, rctx->ao_max_dist, ray_count)) {
            f32 cos_w = v3_dot(wi, n);
            if (cos_w <= 0.0f) return spec_zero();
            SampledSpectrum ill = pbrt_named_spectrum_sample(rctx->ao_illum_id, swl);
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
    SampledSpectrum beta = spec_splat(1.0f);
    i32 depth = 0;

    for (i32 step = 0; step < PBRT_MAX_SKIP_STEPS; ++step) {
        SurfaceInteraction si;
        f32 t_hit = PBRT_INF;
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
        if (!pbrt_scene_eval_bsdf(scene, &si, swl, true, -1.0f, &bsdf, nullptr, nullptr)) {
            si_skip_intersection(&si, &rd, t_hit);
            continue;
        }

        if (depth == rctx->max_depth)
            break;
        ++depth;

        Vec3f wp = pbrt_sample_uniform_sphere(pbrt_sampler_get_2d(sampler));
        SampledSpectrum fcos = pbrt_bsdf_f(&bsdf, wo, wp, PBRT_TRANSPORT_RADIANCE) *
                               spec_splat(v3_abs_dot(wp, si.shading.n));
        if (!spec_any_nonzero(fcos) || !spec_all_finite(fcos))
            break;

        beta = beta * fcos * spec_splat(4.0f * PBRT_PI);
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
