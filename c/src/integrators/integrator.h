/*
 * integrators/integrator.h — Shared Phase 5 Integrator Dispatch Contract
 * Zero-CRT freestanding C23 matching pbrt-v4 / v4o / pbrt-ll parity.
 */
#ifndef PBRT_INTEGRATORS_INTEGRATOR_H
#define PBRT_INTEGRATORS_INTEGRATOR_H

#include "scene/scene.h"

/* Optional stats returned by each integrator render call */
typedef struct PbrtRenderStats {
    f64 render_time_sec;
    i64 total_rays;
    i64 samples_completed;
    Float splat_scale; /* passed to pbrt_film_write_image (1.0/spp for Path/BDPT/LightPath, etc.) */
} PbrtRenderStats;

/* SurfaceInteraction::SpawnRay, shared by surface, bidirectional and
 * photon-mapping camera walks. eta is the sampled relative index, including
 * on exit. The incident direction derivative is multiplied by eta, not 1/eta. */
static inline RayDiff pbrt_si_spawn_ray_diff(const SurfaceInteraction *si, const RayDiff *rayi,
                                             Vec3f wi, u32 flags, Float eta) {
    i32 medium = rayi->ray.medium_id;
    if (si->medium_inside != si->medium_outside)
        medium = v3_dot_normal(wi, si->n) > PBRT_F(0.0) ? si->medium_outside : si->medium_inside;
    RayDiff rd = { .ray = pbrt_spawn_ray(si->p, si->p_err, si->n, si->time, wi, medium) };
    if (!rayi->has_diffs ||
        (flags != PBRT_BXDF_SPECULAR_REFL && flags != PBRT_BXDF_SPECULAR_TRANS))
        return rd;

    Vec3f n = si->shading.n;
    Vec3f dndx = v3_add(v3_scale(si->shading.dndu, si->dudx),
                        v3_scale(si->shading.dndv, si->dvdx));
    Vec3f dndy = v3_add(v3_scale(si->shading.dndu, si->dudy),
                        v3_scale(si->shading.dndv, si->dvdy));
    Vec3f dwodx = v3_sub(v3_neg(rayi->rx_d), si->wo);
    Vec3f dwody = v3_sub(v3_neg(rayi->ry_d), si->wo);
    if (flags == PBRT_BXDF_SPECULAR_TRANS && v3_dot_normal(si->wo, n) < PBRT_F(0.0)) {
        n = v3_neg(n);
        dndx = v3_neg(dndx);
        dndy = v3_neg(dndy);
    }
    Float wo_n = v3_dot_normal(si->wo, n);
    Float dx = v3_dot_normal(dwodx, n) + v3_dot_normal(si->wo, dndx);
    Float dy = v3_dot_normal(dwody, n) + v3_dot_normal(si->wo, dndy);
    rd.rx_o = v3_add(si->p, si->dpdx);
    rd.ry_o = v3_add(si->p, si->dpdy);
    if (flags == PBRT_BXDF_SPECULAR_REFL) {
        rd.rx_d = v3_add(v3_sub(wi, dwodx),
                         v3_scale(v3_add(v3_scale(dndx, wo_n), v3_scale(n, dx)), PBRT_F(2.0)));
        rd.ry_d = v3_add(v3_sub(wi, dwody),
                         v3_scale(v3_add(v3_scale(dndy, wo_n), v3_scale(n, dy)), PBRT_F(2.0)));
    } else {
        Float wi_n = v3_dot_normal(wi, n);
        if (wi_n == PBRT_F(0.0) || eta == PBRT_F(0.0)) return rd;
        Float mu = wo_n / eta - cf_fabs(wi_n);
        Float dmu = PBRT_F(1.0) / eta + (PBRT_F(1.0) / (eta * eta)) * wo_n / wi_n;
        rd.rx_d = v3_add(v3_sub(wi, v3_scale(dwodx, eta)),
                         v3_add(v3_scale(dndx, mu), v3_scale(n, dx * dmu)));
        rd.ry_d = v3_add(v3_sub(wi, v3_scale(dwody, eta)),
                         v3_add(v3_scale(dndy, mu), v3_scale(n, dy * dmu)));
    }
    rd.has_diffs = v3_len_sq(rd.rx_d) <= (Float)1e16f && v3_len_sq(rd.ry_d) <= (Float)1e16f &&
                   v3_len_sq(rd.rx_o) <= (Float)1e16f && v3_len_sq(rd.ry_o) <= (Float)1e16f;
    return rd;
}

/* Per-bounce surface weight, before multiplying beta or an adjoint factor. */
static inline SampledSpectrum pbrt_surface_weight(SampledSpectrum f, Float abs_cos, Float pdf) {
    /* Rounding abs_cos / pdf first can flip the roulette test at one. */
    return (f * spec_splat(abs_cos)) / spec_splat(pdf);
}

/* LiRandomWalk returns from the last bounce first. Dividing the weighted
 * incident radiance by the PDF preserves v4's rounding at each vertex. */
typedef struct { SampledSpectrum emitted, fcos; } PbrtRandomWalkStep;

static inline SampledSpectrum pbrt_random_walk_unwind(const PbrtRandomWalkStep *steps,
                                                       i32 depth, SampledSpectrum L) {
    const SampledSpectrum pdf = spec_splat(pbrt_uniform_sphere_pdf());
    while (depth > 0) {
        const PbrtRandomWalkStep *step = &steps[--depth];
        L = step->emitted + (step->fcos * L) / pdf;
    }
    return L;
}

/* VolPath first multiplies the path density by a scalar proposal PDF.
 * Each resulting spectrum is then weighted by its shadow estimate. */
static inline Float pbrt_volpath_mis_density(SampledSpectrum r_l, SampledSpectrum r_u,
                                             SampledSpectrum r_p, Float p_l,
                                             Float scatter_pdf, bool delta) {
    r_l *= r_p * spec_splat(p_l);
    if (delta) return spec_avg(r_l);
    r_u *= r_p * spec_splat(scatter_pdf);
    return spec_avg(r_l + r_u);
}

/* Path and SPPM apply the MIS weight first. Each product is rounded
 * separately, and SampleLd divides the resulting spectrum by the PDF. */
static inline SampledSpectrum pbrt_mis_direct(Float weight, SampledSpectrum L,
                                               SampledSpectrum f_cos, Float pdf) {
    return (spec_splat(weight) * L * f_cos) / spec_splat(pdf);
}

static inline SampledSpectrum pbrt_mis_emission(SampledSpectrum beta, Float weight,
                                                 SampledSpectrum Le) {
    return beta * spec_splat(weight) * Le;
}

/* Intersect the segment as a whole, as in v4 Integrator::Unoccluded.
 * VolPath and BDPT instead use their own medium-aware transmittance. */
static inline bool pbrt_surface_unoccluded(const PbrtScene *scene,
                                           Vec3f p0, Vec3f err0, Vec3f n0,
                                           Vec3f p1, Vec3f err1, Vec3f n1,
                                           Float time, i64 *ray_count) {
    Ray ray = pbrt_spawn_ray_to(p0, err0, n0, time, p1, err1, n1, -1);
    /* Squaring a valid shadow segment can overflow or underflow. */
    if (!cf_isfinite(ray.d.x) || !cf_isfinite(ray.d.y) || !cf_isfinite(ray.d.z) ||
        (ray.d.x == 0 && ray.d.y == 0 && ray.d.z == 0))
        return true;
    ++(*ray_count);
    return !pbrt_scene_intersect_p(scene, ray, PBRT_F(1.0) - PBRT_SHADOW_EPS, PBRT_ALPHA_U_HASH);
}

/* P5-A: Path, VolPath, SimplePath, SimpleVolPath, AO, RandomWalk (src/integrators/path.c) */
/* Bit 0: evaluate ray differentials; bit 1: propagate through specular hits. */
u8 pbrt_path_material_diff_flags(const PbrtMaterialStore *ms, const PbrtTextureStore *ts,
                                 i32 mat_id);
void pbrt_integrate_path(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_volpath(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_simple_path(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
/* A false result means the film is incomplete and must not be written. */
bool pbrt_integrate_simple_volpath(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_ao(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_random_walk(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

/* P5-B: BDPT, LightPath, MLT (src/integrators/bdpt.c) */
/* Requested strategy images are required outputs. */
bool pbrt_integrate_bdpt(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_lightpath(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
PBRT_INLINE Vec2f pbrt_mlt_raster(Bounds2f sample_bounds, Vec2f u) {
    return bounds2f_lerp(sample_bounds, u);
}

/* Decide whether bootstrap found a path using the full double sum, before
 * multiplying by the per-trial ratio and rounding back to Float. */
PBRT_INLINE f64 pbrt_mlt_bootstrap_sum(const Float *weights, i32 count) {
    f64 sum = 0.0;
    for (i32 i = 0; i < count; ++i) sum += (f64)weights[i];
    return sum;
}

/* MLT draws over continuous filter bounds. Round the entire budget once,
 * then normalize using the number of mutations actually performed. */
PBRT_INLINE i64 pbrt_mlt_mutation_budget(Float area, i32 mutations_per_pixel, Float *density) {
    f64 budget = c_ceil((f64)area * mutations_per_pixel);
    if (!(budget > 0 && budget < 0x1p63)) return 0;
    *density = (Float)(budget / area);
    return (i64)budget;
}

PBRT_INLINE i64 pbrt_mlt_chain_mutations(i64 total, i64 chains, i64 i) {
    /* chains fits in i32, but the product of the chain index and total may overflow. */
    i64 remainder = total % chains;
    return total / chains + (i + 1) * remainder / chains - i * remainder / chains;
}

void pbrt_integrate_mlt(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

/* P5-C: SPPM (src/integrators/sppm.c) */
/* The SPPM camera path uses v4's .05f floor in both Float modes. */
static inline Float pbrt_sppm_roulette_probability(Float max_rr) {
    return cf_max((Float)0.05f, PBRT_F(1.0) - max_rr);
}

void pbrt_integrate_sppm(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

/* P5-D: CPU Tiled Wavefront (src/integrators/wavefront.c) */
void pbrt_wf_sampler_seek_cached(PbrtSampler *s, Point2i p_pixel, i32 sample_idx, u64 saved, i32 dim);
void pbrt_integrate_wavefront(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

#endif /* PBRT_INTEGRATORS_INTEGRATOR_H */
