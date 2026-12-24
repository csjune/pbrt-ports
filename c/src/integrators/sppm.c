/*
 * integrators/sppm.c — Stochastic Progressive Photon Mapping (SPPM) Integrator
 *
 * Exact Zero-CRT freestanding C23 port of pbrt-v4 SPPMIntegrator & pbrt-ll sppm.ll:
 *   - Iterative parallel camera pass (16x16 tiles) with specular ray differentials,
 *     transparent "interface" skipping, MIS direct lighting (SampleLd + 1-bounce BSDF MIS),
 *     and visible-point generation (diffuse or glossy at max_depth).
 *   - Parallel visible-point AABB / max-radius reduction and lock-free 3D spatial hash grid
 *     (v4 prime bucket count and Point3i hash, per-thread arenas, CAS head swap).
 *   - Parallel deterministic scrambled-Halton photon shooting pass (PowerLightSampler,
 *     pbrt_light_sample_le, TransportMode::Importance BSDF sampling,
 *     Russian roulette, dispersive secondary-wavelength handling).
 *   - Parallel progressive radius shrinkage (gamma = 2/3) & flux (tau) accumulation.
 *   - Parallel final radiance reconstruction directly into scene->film (exact sensor RGB
 *     conversion matching pbrt-v4, splat_scale = 1.0f).
 */
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. SPPM Pixel, Accumulator, Spatial Hash Grid & Iteration Context Types
 * ============================================================================ */

typedef struct SPPMVisiblePoint {
    Vec3f           p;
    Vec3f           wo;
    PbrtBSDF        bsdf;
    SampledSpectrum beta;
    bool            secondary_terminated;
    bool            valid;
} SPPMVisiblePoint;

typedef struct SPPMPixel {
    Float              radius;
    Vec3f            ld;   /* accumulated direct lighting (sensor RGB) */
    Vec3f            tau;  /* accumulated total indirect flux (sensor RGB) */
    Float              n;    /* effective photon count N */
    SPPMVisiblePoint vp;
} SPPMPixel;

/* Updated in photon order, then consumed in parallel across pixels. */
typedef struct SPPMPhotonAcc {
    Vec3f phi;
    u32   m;
} SPPMPhotonAcc;

/* A record is one accepted grid hit, including hits with zero flux. Do not
 * pre-sum per task: regrouping additions changes the single-thread FP32 sum. */
enum { PHOTONS_PER_BLOCK = 64, BLOCKS_PER_BATCH = 128, DEPOSITS_PER_BLOCK = 4096 };

PBRT_INLINE i64 sppm_block_end(i64 lo, i64 n) {
    return n - lo < PHOTONS_PER_BLOCK ? n : lo + PHOTONS_PER_BLOCK;
}

PBRT_INLINE i64 sppm_block_count(i64 photons) {
    i64 blocks = (photons - 1) / PHOTONS_PER_BLOCK + 1;
    return blocks < BLOCKS_PER_BATCH ? blocks : BLOCKS_PER_BATCH;
}

typedef struct SPPMDeposit {
    u32   pixel;
    Vec3f phi;
} SPPMDeposit;

typedef struct SPPMBlock {
    u32 count;
    SPPMDeposit hits[DEPOSITS_PER_BLOCK];
} SPPMBlock;

/* v4 visits every bucket entry, even when cells for one visible point collide. */
typedef struct SPPMPixelListNode {
    struct SPPMPixelListNode *next;
    u32                       pixel_idx;
} SPPMPixelListNode;

typedef struct SPPMBoundsRed {
    alignas(64) Bounds3f bounds;
    Float                  max_radius;
    bool                 any_vp;
} SPPMBoundsRed;

typedef struct SPPMThreadStats {
    alignas(64) i64 rays;
} SPPMThreadStats;

typedef struct SPPMCtx {
    PbrtScene                     *scene;
    SPPMPixel                     *pixels;
    SPPMPhotonAcc                 *accs;
    PbrtLightSampler               shoot_ls;
    const PbrtDigitPermTable      *digit_perms;
    _Atomic(SPPMPixelListNode *)  *grid;
    u32                            hash_size;
    SysArena                      *arenas;
    i32                            n_arenas;
    SPPMBoundsRed                 *b_red;
    i64                            b_chunks;
    SPPMThreadStats               *tstats;

    i32                            x0, y0, x1, y1;
    i32                            cw, ch;
    i64                            n_pixels;
    i32                            n_iterations;
    i32                            iter;
    i32                            max_depth;
    i64                            photons_per_iter;
    Float                            inv_sqrt_spp;
    bool                           disable_pixel_jitter;
    bool                           disable_wavelength_jitter;

    SampledWavelengths             pass_swl;
    Float                            time_sample;
    Float                            photon_time;
    Float4                          sensor_mat[3];  /* 3x4 spectrum -> sensor RGB rows */
    Vec3f                          hero_rgb_scale; /* lane-0 -> sensor RGB when terminated */

    Bounds3f                       grid_bounds;
    i32                            grid_res[3];
} SPPMCtx;

/* Optional per-iteration radius history from last SPPM render (for unit tests / diagnostics) */
#define SPPM_RADIUS_HIST_CAP 256
static i32 g_sppm_last_hist_count = 0;
static Float g_sppm_last_mean_radius[SPPM_RADIUS_HIST_CAP];
static Float g_sppm_last_max_radius[SPPM_RADIUS_HIST_CAP];

void pbrt_sppm_get_last_radius_history(Float *out_mean, Float *out_max, i32 max_n, i32 *out_n) {
    i32 cnt = g_sppm_last_hist_count;
    if (out_n) *out_n = cnt;
    if (max_n <= 0) return;
    i32 copy_n = i32_min(cnt, max_n);
    for (i32 i = 0; i < copy_n; ++i) {
        if (out_mean) out_mean[i] = g_sppm_last_mean_radius[i];
        if (out_max)  out_max[i]  = g_sppm_last_max_radius[i];
    }
}

/* ============================================================================
 * 2. Small Math, Color, Halton, Grid & Ray Helpers
 * ============================================================================ */

PBRT_INLINE Float sppm_dot4(Float4 a, Float4 b) {
    Float4 p = a * b;
    return (p[0] + p[1]) + (p[2] + p[3]);
}

PBRT_INLINE Vec3f sppm_spec_to_sensor_rgb(const SPPMCtx *ctx, SampledSpectrum L,
                                          bool secondary_terminated) {
    if (secondary_terminated)
        return v3_scale(ctx->hero_rgb_scale, L[0]);
    return vec3(sppm_dot4(L, ctx->sensor_mat[0]),
                sppm_dot4(L, ctx->sensor_mat[1]),
                sppm_dot4(L, ctx->sensor_mat[2]));
}

PBRT_INLINE void sppm_add_ld(Vec3f *dst, const SPPMCtx *ctx, SampledSpectrum L,
                             bool secondary_terminated) {
    if (secondary_terminated) {
        if (L[0] == PBRT_F(0.0)) return;
    } else if (spec_is_zero(L)) {
        return;
    }
    Vec3f rgb = sppm_spec_to_sensor_rgb(ctx, L, secondary_terminated);
    if (cf_isfinite(rgb.x) && cf_isfinite(rgb.y) && cf_isfinite(rgb.z)) {
        dst->x += rgb.x;
        dst->y += rgb.y;
        dst->z += rgb.z;
    }
}

/* Exact pbrt-v4 ScrambledRadicalInverse using PbrtDigitPermTable */
static Float sppm_scrambled_radical_inverse(i32 dim, u64 a, const PbrtDigitPermTable *tbl) {
    i32 base_index = dim % PBRT_PRIME_TABLE_SIZE;
    if (!tbl || !tbl->perms)
        return pbrt_radical_inverse(base_index, a);
    u32 base = (u32)g_primes[base_index];
    u64 limit = (~0ULL) / (u64)base - (u64)base;
    Float inv_base = PBRT_F(1.0) / (Float)base;
    Float inv_base_m = PBRT_F(1.0);
    u64 rev = 0;
    i32 digit_idx = 0;
    const u16 *perms = tbl->perms + tbl->offsets[base_index];
    i32 max_digits = tbl->n_digits[base_index];
    while (PBRT_F(1.0) - (Float)(base - 1u) * inv_base_m < PBRT_F(1.0) && rev < limit && digit_idx < max_digits) {
        u64 next = a / base;
        u32 dv = (u32)(a - next * base);
        rev = rev * base + (u64)perms[digit_idx * (i32)base + (i32)dv];
        inv_base_m *= inv_base;
        ++digit_idx;
        a = next;
    }
    return cf_min(inv_base_m * (Float)rev, PBRT_ONE_MINUS_EPS);
}

PBRT_INLINE Float sppm_halton_1d(i32 *dim, u64 halton_index, const PbrtDigitPermTable *tbl) {
    Float u = sppm_scrambled_radical_inverse(*dim, halton_index, tbl);
    (*dim) += 1;
    return u;
}

PBRT_INLINE Vec2f sppm_halton_2d(i32 *dim, u64 halton_index, const PbrtDigitPermTable *tbl) {
    Float u0 = sppm_scrambled_radical_inverse(*dim, halton_index, tbl);
    Float u1 = sppm_scrambled_radical_inverse(*dim + 1, halton_index, tbl);
    (*dim) += 2;
    return vec2(u0, u1);
}

PBRT_INLINE i32 sppm_safe_clamp_i32(Float v, i32 lo, i32 hi) {
    if (!cf_isfinite(v) || v <= (Float)lo) return lo;
    if (v >= (Float)hi) return hi;
    return i32_clamp((i32)v, lo, hi);
}

PBRT_INLINE bool sppm_to_grid(Vec3f p, Bounds3f bounds, const i32 grid_res[3], i32 out[3]) {
    bool in_bounds = true;
    Vec3f diag = bounds3f_diagonal(bounds);
    Vec3f rel  = v3_sub(p, bounds.pmin);
    const Float r[3] = { rel.x, rel.y, rel.z };
    const Float d[3] = { diag.x, diag.y, diag.z };
    for (i32 i = 0; i < 3; ++i) {
        if (!(d[i] > PBRT_F(0.0)) || !cf_isfinite(r[i]) || !cf_isfinite(d[i])) {
            out[i] = 0;
            in_bounds = false;
            continue;
        }
        /* v4 casts toward zero, so coordinates in (-1,0) are in cell zero. */
        Float fl = (r[i] / d[i]) * (Float)grid_res[i];
        if (!cf_isfinite(fl) || fl <= -PBRT_F(1.0)) {
            out[i] = 0;
            in_bounds = false;
        } else if (fl >= (Float)grid_res[i]) {
            out[i] = grid_res[i] - 1;
            in_bounds = false;
        } else {
            out[i] = i32_clamp((i32)fl, 0, grid_res[i] - 1);
        }
    }
    return in_bounds;
}

PBRT_INLINE u32 sppm_grid_hash(i32 ix, i32 iy, i32 iz, u32 hash_size) {
    return (u32)(pbrt_hash_i32_3(ix, iy, iz) % hash_size);
}

/* Same result as NextPrime(nPixels), including 1 -> 1 and 2 -> 3. */
static u32 sppm_hash_table_size(i64 n_pixels) {
    u32 n = (u32)n_pixels | 1u;
    for (;;) {
        u32 d = 3;
        while ((u64)d * d <= n && n % d != 0) d += 2;
        if ((u64)d * d > n) return n;
        n += 2;
    }
}

/* ============================================================================
 * 3. Pass 1: Direct Lighting (SampleLd) & Camera Visible-Point Worker
 * ============================================================================ */

static SampledSpectrum sppm_sample_ld(const SPPMCtx *ctx, const SurfaceInteraction *si,
                                      const PbrtBSDF *bsdf, const SampledWavelengths *swl,
                                      PbrtSampler *sampler, i64 *ray_cnt) {
    const PbrtScene *scene = ctx->scene;
    u32 flags = pbrt_bsdf_flags(bsdf);

    /* Consume sampler dimensions unconditionally to match pbrt-v4 alignment */
    Float u_ls = pbrt_sampler_get_1d(sampler);
    Vec2f u_light = pbrt_sampler_get_2d(sampler);

    if (scene->n_lights <= 0 || !bxdf_is_non_specular(flags))
        return spec_zero();

    PbrtLightSampleCtx lctx = pbrt_light_ctx_from_si(si);
    if (bxdf_is_reflective(flags) && !bxdf_is_transmissive(flags)) {
        lctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, si->wo);
        lctx.p_err = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    } else if (bxdf_is_transmissive(flags) && !bxdf_is_reflective(flags)) {
        lctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, v3_neg(si->wo));
        lctx.p_err = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    }

    i32 light_idx = -1;
    Float pmf = PBRT_F(0.0);
    if (!pbrt_light_sampler_sample(&scene->light_sampler, lctx, u_ls, &light_idx, &pmf) ||
        light_idx < 0 || light_idx >= scene->n_lights || !(pmf > PBRT_F(0.0)))
        return spec_zero();

    const PbrtLight *light = &scene->lights[light_idx];
    PbrtLightLiSample ls = pbrt_light_sample_li(light, lctx, u_light, swl, true,
                                                pbrt_tex_eval_alpha, (void *)&scene->textures);
    if (!ls.valid || !(ls.pdf > PBRT_F(0.0)) || !spec_any_nonzero(ls.L))
        return spec_zero();

    Float p_b = PBRT_F(0.0);
    SampledSpectrum f = (ls.is_delta
                         ? pbrt_bsdf_f(bsdf, si->wo, ls.wi, PBRT_TRANSPORT_RADIANCE)
                         : pbrt_bsdf_f_and_pdf(bsdf, si->wo, ls.wi, PBRT_TRANSPORT_RADIANCE,
                                               PBRT_RT_ALL, &p_b)) *
                        v3_abs_dot_normal(ls.wi, si->shading.n);
    if (!spec_any_nonzero(f))
        return spec_zero();

    if (!pbrt_surface_unoccluded(scene, si->p, si->p_err, si->n,
                                 ls.p_light, ls.p_light_err, ls.n_light, si->time, ray_cnt))
        return spec_zero();

    Float p_l = pmf * ls.pdf;
    if (ls.is_delta)
        return (ls.L * f) * (PBRT_F(1.0) / p_l);

    Float w_l = pbrt_power_heuristic(1, p_l, 1, p_b);
    return (ls.L * f) * (w_l / p_l);
}

static void sppm_camera_worker(i32 tx0, i32 ty0, i32 tx1, i32 ty1, i32 tid, void *raw) {
    const SPPMCtx *ctx = (const SPPMCtx *)raw;
    const PbrtScene *scene = ctx->scene;
    SPPMPixel *pixels = ctx->pixels;

    PbrtSampler sampler;
    pbrt_sampler_clone(&sampler, &scene->sampler);

    i64 local_rays = 0;
    const i32 iter = ctx->iter;
    const i32 max_depth = ctx->max_depth;
    const i32 bx0 = ctx->x0;
    const i32 by0 = ctx->y0;
    const i64 cw = (i64)ctx->cw;

    for (i32 py = ty0; py < ty1; ++py) {
        i64 row = (i64)(py - by0) * cw;
        for (i32 px = tx0; px < tx1; ++px) {
            pbrt_sampler_start_pixel(&sampler, pt2i(px, py), iter, 0);

            PbrtCameraSample cs;
            // GetCameraSample consumes all dimensions even when jitter is off.
            Vec2f u_pix = pbrt_sampler_get_pixel_2d(&sampler);
            PbrtFilterSample fs = pbrt_filter_sample(&scene->film.filter, u_pix);
            cs.p_film = vec2((Float)px + fs.p.x + PBRT_F(0.5), (Float)py + fs.p.y + PBRT_F(0.5));
            (void)pbrt_sampler_get_1d(&sampler);
            cs.time = ctx->time_sample;
            cs.p_lens = pbrt_sampler_get_2d(&sampler);
            cs.filter_weight = fs.weight;
            if (ctx->disable_pixel_jitter) {
                cs.p_film = vec2((Float)px + PBRT_F(0.5), (Float)py + PBRT_F(0.5));
                cs.p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5));
                cs.filter_weight = PBRT_F(1.0);
            }

            SampledWavelengths swl = ctx->pass_swl;
            RayDiff rd = {};
            Float cam_w = pbrt_camera_generate_ray_diff(&scene->camera, cs, &swl, &rd);
            if (!(cam_w > PBRT_F(0.0)) || !(v3_len_sq(rd.ray.d) > PBRT_F(0.0)))
                continue;
            if (!ctx->disable_pixel_jitter && rd.has_diffs)
                ray_diff_scale(&rd, ctx->inv_sqrt_spp);

            SPPMPixel *pixel = &pixels[row + (i64)(px - bx0)];
            SampledSpectrum beta = spec_splat(cam_w);
            Float eta_scale = PBRT_F(1.0);
            Float p_b = PBRT_F(0.0);
            bool specular_bounce = true;
            bool have_vp = false;
            PbrtLightSampleCtx prev_ctx = {};
            i32 depth = 0;
            i32 null_cnt = 0;

            for (;;) {
                SurfaceInteraction si;
                Float t_hit = PBRT_INF;
                ++local_rays;
                bool hit = pbrt_scene_intersect(scene, rd.ray, PBRT_INF, PBRT_ALPHA_U_HASH,
                                                &si, &t_hit);
                if (!hit) {
                    if (scene->n_infinite_lights > 0 && scene->infinite_lights) {
                        SampledSpectrum L = spec_zero();
                        for (i32 i = 0; i < scene->n_infinite_lights; ++i) {
                            i32 ilid = scene->infinite_lights[i];
                            if (ilid < 0 || ilid >= scene->n_lights) continue;
                            const PbrtLight *lt = &scene->lights[ilid];
                            SampledSpectrum Le = pbrt_light_le(lt, rd.ray, &swl);
                            if (!spec_any_nonzero(Le)) continue;
                            if (depth == 0 || specular_bounce) {
                                L = L + beta * Le;
                            } else {
                                Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_ctx, ilid) *
                                          pbrt_light_pdf_li(lt, prev_ctx, rd.ray.d, true);
                                Float w_b = pbrt_power_heuristic(1, p_b, 1, p_l);
                                L = L + beta * (w_b * Le);
                            }
                        }
                        sppm_add_ld(&pixel->ld, ctx, L, swl.secondary_terminated);
                    }
                    break;
                }

                pbrt_si_compute_differentials(&si, &rd, &scene->camera, ctx->n_iterations);

                PbrtBSDF bsdf;
                if (!pbrt_scene_eval_bsdf(scene, &si, &swl, true, -PBRT_F(1.0), &bsdf, nullptr, nullptr)) {
                    if (++null_cnt >= 64)
                        break;
                    i32 next_med = (v3_dot(rd.ray.d, si.n) > PBRT_F(0.0))
                                       ? si.medium_outside : si.medium_inside;
                    rd.ray = ray_make(pbrt_offset_ray_origin(si.p, si.p_err, si.n, rd.ray.d),
                                      rd.ray.d, rd.ray.time, next_med);
                    if (rd.has_diffs && cf_isfinite(t_hit)) {
                        rd.rx_o = v3_add(rd.rx_o, v3_scale(rd.rx_d, t_hit));
                        rd.ry_o = v3_add(rd.ry_o, v3_scale(rd.ry_d, t_hit));
                    }
                    continue;
                }
                null_cnt = 0;

                Vec3f wo = v3_neg(rd.ray.d);
                if (si.area_light_id >= 0 && si.area_light_id < scene->n_lights) {
                    const PbrtLight *alt = &scene->lights[si.area_light_id];
                    SampledSpectrum Le = pbrt_light_l_area(
                        alt, si.p, si.n, si.uv, wo, &swl,
                        pbrt_tex_eval_alpha, (void *)&scene->textures);
                    if (spec_any_nonzero(Le)) {
                        SampledSpectrum L_emit;
                        if (depth == 0 || specular_bounce) {
                            L_emit = beta * Le;
                        } else {
                            Float p_l = pbrt_light_sampler_pmf(&scene->light_sampler, prev_ctx,
                                                             si.area_light_id) *
                                      pbrt_light_pdf_li(alt, prev_ctx, rd.ray.d, true);
                            Float w_l = pbrt_power_heuristic(1, p_b, 1, p_l);
                            L_emit = beta * (w_l * Le);
                        }
                        sppm_add_ld(&pixel->ld, ctx, L_emit, swl.secondary_terminated);
                    }
                }

                if (depth++ == max_depth || have_vp)
                    break;

                SampledSpectrum Ld = sppm_sample_ld(ctx, &si, &bsdf, &swl, &sampler, &local_rays);
                if (spec_any_nonzero(Ld))
                    sppm_add_ld(&pixel->ld, ctx, beta * Ld, swl.secondary_terminated);

                u32 flags = pbrt_bsdf_flags(&bsdf);
                if (bxdf_is_diffuse(flags) || (bxdf_is_glossy(flags) && depth == max_depth)) {
                    pixel->vp = (SPPMVisiblePoint){
                        .p                    = si.p,
                        .wo                   = wo,
                        .bsdf                 = bsdf,
                        .beta                 = beta,
                        .secondary_terminated = swl.secondary_terminated,
                        .valid                = true,
                    };
                    have_vp = true;
                }

                Float uc = pbrt_sampler_get_1d(&sampler);
                Vec2f u2 = pbrt_sampler_get_2d(&sampler);
                BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, uc, u2,
                                                   PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
                if (!bs.valid || !(bs.pdf > PBRT_F(0.0)) || !spec_any_nonzero(bs.f))
                    break;

                specular_bounce = bxdf_is_specular(bs.flags);
                if (bxdf_is_transmissive(bs.flags))
                    eta_scale *= bs.eta * bs.eta;

                beta *= pbrt_surface_weight(bs.f, v3_abs_dot_normal(bs.wi, si.shading.n), bs.pdf);
                if (spec_has_nan(beta) || !spec_any_nonzero(beta))
                    break;

                p_b = bs.pdf_is_proportional
                          ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
                          : bs.pdf;

                SampledSpectrum rr_beta = beta * eta_scale;
                Float max_rr = spec_max_comp(rr_beta);
                if (!cf_isfinite(max_rr))
                    break;
                if (max_rr < PBRT_F(1.0)) {
                    Float q = cf_max(PBRT_F(0.05), PBRT_F(1.0) - max_rr);
                    if (pbrt_sampler_get_1d(&sampler) < q)
                        break;
                    Float survive = PBRT_F(1.0) - q;
                    if (!(survive > PBRT_F(0.0)))
                        break;
                    beta /= spec_splat(survive);
                }

                rd = pbrt_si_spawn_ray_diff(&si, &rd, bs.wi, bs.flags, bs.eta);
                prev_ctx = pbrt_light_ctx_from_si(&si);
            }
        }
    }

    i32 tslot = (tid >= 0 && tid < ctx->n_arenas) ? tid : 0;
    ctx->tstats[tslot].rays += local_rays;
}

/* ============================================================================
 * 4. Pass 2: Parallel Bounds Reduction & Lock-Free Spatial Hash Grid Insert
 * ============================================================================ */

static void sppm_bounds_worker(i64 start, i64 end, i32 tid, void *raw) {
    (void)tid;
    const SPPMCtx *ctx = (const SPPMCtx *)raw;
    const SPPMPixel *pixels = ctx->pixels;
    const i64 n_pixels = ctx->n_pixels;
    const i64 n_chunks = ctx->b_chunks;

    for (i64 ci = start; ci < end; ++ci) {
        i64 lo = (ci * n_pixels) / n_chunks;
        i64 hi = ((ci + 1) * n_pixels) / n_chunks;
        Bounds3f gbox = bounds3f_empty();
        Float max_r = PBRT_F(0.0);
        bool any = false;

        for (i64 i = lo; i < hi; ++i) {
            const SPPMPixel *p = &pixels[i];
            if (!p->vp.valid || !spec_any_nonzero(p->vp.beta))
                continue;
            Float r = p->radius;
            Vec3f rv = vec3_splat(r);
            gbox = bounds3f_union_pt(gbox, v3_sub(p->vp.p, rv));
            gbox = bounds3f_union_pt(gbox, v3_add(p->vp.p, rv));
            if (r > max_r) max_r = r;
            any = true;
        }

        ctx->b_red[ci].bounds     = gbox;
        ctx->b_red[ci].max_radius = max_r;
        ctx->b_red[ci].any_vp     = any;
    }
}

static void sppm_grid_insert_worker(i32 tx0, i32 ty0, i32 tx1, i32 ty1, i32 tid, void *raw) {
    const SPPMCtx *ctx = (const SPPMCtx *)raw;
    const SPPMPixel *pixels = ctx->pixels;
    _Atomic(SPPMPixelListNode *) *grid = ctx->grid;
    i32 tslot = (tid >= 0 && tid < ctx->n_arenas) ? tid : 0;
    SysArena *arena = &ctx->arenas[tslot];

    const Bounds3f gbounds = ctx->grid_bounds;
    const u32 hash_size = ctx->hash_size;
    const i32 bx0 = ctx->x0;
    const i32 by0 = ctx->y0;
    const i64 cw = (i64)ctx->cw;

    for (i32 py = ty0; py < ty1; ++py) {
        i64 row = (i64)(py - by0) * cw;
        for (i32 px = tx0; px < tx1; ++px) {
            i64 pidx = row + (i64)(px - bx0);
            const SPPMPixel *p = &pixels[pidx];
            if (!p->vp.valid || !spec_any_nonzero(p->vp.beta))
                continue;

            Vec3f rv = vec3_splat(p->radius);
            i32 pmin[3], pmax[3];
            (void)sppm_to_grid(v3_sub(p->vp.p, rv), gbounds, ctx->grid_res, pmin);
            (void)sppm_to_grid(v3_add(p->vp.p, rv), gbounds, ctx->grid_res, pmax);

            for (i32 gz = pmin[2]; gz <= pmax[2]; ++gz) {
                for (i32 gy = pmin[1]; gy <= pmax[1]; ++gy) {
                    for (i32 gx = pmin[0]; gx <= pmax[0]; ++gx) {
                        SPPMPixelListNode *node = (SPPMPixelListNode *)sys_arena_alloc(
                            arena, sizeof(SPPMPixelListNode), alignof(SPPMPixelListNode));
                        if (!node) continue;
                        node->pixel_idx = (u32)pidx;
                        u32 h = sppm_grid_hash(gx, gy, gz, hash_size);
                        SPPMPixelListNode *old_head =
                            atomic_load_explicit(&grid[h], memory_order_relaxed);
                        do {
                            node->next = old_head;
                        } while (!atomic_compare_exchange_weak_explicit(
                            &grid[h], &old_head, node,
                            memory_order_release, memory_order_relaxed));
                    }
                }
            }
        }
    }
}

/* ============================================================================
 * 5. Pass 3: Parallel Deterministic Halton Photon Shooting Worker
 * ============================================================================ */

PBRT_INLINE void sppm_deposit(SPPMPhotonAcc *acc, Vec3f phi) {
    acc->phi = v3_add(acc->phi, phi);
    ++acc->m;
}

/* A null log is the serial path. Overflow returns before publishing either
 * hits or ray statistics, so we can retry from the same Halton indices. */
static void sppm_trace_block(const SPPMCtx *ctx, i64 start, i64 end, i32 tid, SPPMBlock *log) {
    const PbrtScene *scene = ctx->scene;
    const SPPMPixel *pixels = ctx->pixels;
    SPPMPhotonAcc *accs = ctx->accs;
    const _Atomic(SPPMPixelListNode *) *grid = ctx->grid;
    const PbrtDigitPermTable *digit_perms = ctx->digit_perms;
    const Bounds3f gbounds = ctx->grid_bounds;
    const u32 hash_size = ctx->hash_size;
    const i32 max_depth = ctx->max_depth;
    const u64 hbase = (u64)ctx->iter * (u64)ctx->photons_per_iter;

    i64 local_rays = 0;

    for (i64 photon_idx = start; photon_idx < end; ++photon_idx) {
        u64 halton_index = hbase + (u64)photon_idx;
        i32 halton_dim = 0;

        Float u_l = sppm_halton_1d(&halton_dim, halton_index, digit_perms);
        i32 light_idx = -1;
        Float p_l = PBRT_F(0.0);
        if (!pbrt_light_sampler_sample_no_ctx(&ctx->shoot_ls, u_l, &light_idx, &p_l) ||
            light_idx < 0 || light_idx >= scene->n_lights || !(p_l > PBRT_F(0.0)))
            continue;

        Vec2f u_light0 = sppm_halton_2d(&halton_dim, halton_index, digit_perms);
        Vec2f u_light1 = sppm_halton_2d(&halton_dim, halton_index, digit_perms);

        SampledWavelengths swl = ctx->pass_swl;
        PbrtLightLeSample les = pbrt_light_sample_le(
            &scene->lights[light_idx], u_light0, u_light1, &swl, ctx->photon_time,
            pbrt_tex_eval_alpha, (void *)&scene->textures);
        if (!les.valid || !(les.pdf_pos > PBRT_F(0.0)) || !(les.pdf_dir > PBRT_F(0.0)) ||
            !spec_any_nonzero(les.L))
            continue;

        Ray photon_ray = les.ray;
        Float abs_cos = les.has_surface_normal ? v3_abs_dot_normal(les.n_light, photon_ray.d) : PBRT_F(1.0);
        Float denom = p_l * les.pdf_pos * les.pdf_dir;
        if (!(denom > PBRT_F(0.0)))
            continue;
        SampledSpectrum beta = les.L * (abs_cos / denom);
        if (!spec_any_nonzero(beta) || spec_has_nan(beta))
            continue;

        i32 depth = 0;
        i32 null_cnt = 0;
        while (depth < max_depth) {
            SurfaceInteraction si;
            Float t_hit = PBRT_INF;
            ++local_rays;
            if (!pbrt_scene_intersect(scene, photon_ray, PBRT_INF, PBRT_ALPHA_U_HASH,
                                      &si, &t_hit))
                break;

            /* Skip transparent "interface" surfaces before photon deposit without mutating swl */
            i32 resolved_mat = si.material_id;
            if (resolved_mat >= 0 && resolved_mat < scene->materials.n_materials &&
                scene->materials.materials[resolved_mat].kind == PBRT_MAT_MIX) {
                resolved_mat = pbrt_material_resolve_mix(&scene->materials, &scene->textures,
                                                         resolved_mat, &si, -PBRT_F(1.0));
                si.material_id = resolved_mat;
            }
            if (pbrt_material_is_transparent(&scene->materials, resolved_mat)) {
                if (++null_cnt >= 64)
                    break;
                i32 next_med = (v3_dot(photon_ray.d, si.n) > PBRT_F(0.0))
                                   ? si.medium_outside : si.medium_inside;
                photon_ray = ray_make(
                    pbrt_offset_ray_origin(si.p, si.p_err, si.n, photon_ray.d),
                    photon_ray.d, photon_ray.time, next_med);
                continue;
            }
            null_cnt = 0;

            /* Deposit indirect photons (depth > 0; direct lighting handled in camera pass) */
            if (depth > 0) {
                i32 pg[3];
                if (sppm_to_grid(si.p, gbounds, ctx->grid_res, pg)) {
                    u32 h = sppm_grid_hash(pg[0], pg[1], pg[2], hash_size);
                    Vec3f wi = v3_neg(photon_ray.d);
                    for (SPPMPixelListNode *node =
                             atomic_load_explicit(&grid[h], memory_order_relaxed);
                         node != nullptr; node = node->next) {
                        if (node->next)
                            __builtin_prefetch(node->next, 0, 3);
                        u32 pidx = node->pixel_idx;
                        const SPPMPixel *pixel = &pixels[pidx];
                        Float r = pixel->radius;
                        if (v3_dist_sq(pixel->vp.p, si.p) > r * r)
                            continue;

                        SampledSpectrum f_vp = pbrt_bsdf_f(&pixel->vp.bsdf, pixel->vp.wo, wi,
                                                           PBRT_TRANSPORT_RADIANCE);
                        SampledSpectrum phi = beta * f_vp;
                        bool term = swl.secondary_terminated || pixel->vp.secondary_terminated;
                        Vec3f deposit = vec3(0, 0, 0);
                        if (term ? (phi[0] != PBRT_F(0.0)) : spec_any_nonzero(phi)) {
                            SampledSpectrum contrib = pixel->vp.beta * phi;
                            Vec3f phi_rgb = sppm_spec_to_sensor_rgb(ctx, contrib, term);
                            if (cf_isfinite(phi_rgb.x) && cf_isfinite(phi_rgb.y) &&
                                cf_isfinite(phi_rgb.z)) {
                                deposit = phi_rgb;
                            }
                        }
                        if (!log) {
                            sppm_deposit(&accs[pidx], deposit);
                        } else if (log->count < DEPOSITS_PER_BLOCK) {
                            log->hits[log->count++] = (SPPMDeposit){pidx, deposit};
                        } else {
                            ++log->count;  /* mark the whole block for replay */
                            return;
                        }
                    }
                }
            }

            if (depth + 1 >= max_depth)
                break;

            pbrt_si_compute_differentials(&si, nullptr, &scene->camera, ctx->n_iterations);

            PbrtBSDF photon_bsdf;
            if (!pbrt_scene_eval_bsdf(scene, &si, &swl, true, -PBRT_F(1.0),
                                      &photon_bsdf, nullptr, nullptr)) {
                if (++null_cnt >= 64)
                    break;
                i32 next_med = (v3_dot(photon_ray.d, si.n) > PBRT_F(0.0))
                                   ? si.medium_outside : si.medium_inside;
                photon_ray = ray_make(
                    pbrt_offset_ray_origin(si.p, si.p_err, si.n, photon_ray.d),
                    photon_ray.d, photon_ray.time, next_med);
                continue;
            }

            /* Sequence Sample1D before Sample2D explicitly (left-to-right). */
            Float uc = sppm_halton_1d(&halton_dim, halton_index, digit_perms);
            Vec2f u2 = sppm_halton_2d(&halton_dim, halton_index, digit_perms);
            Vec3f wo = v3_neg(photon_ray.d);
            BSDFSample bs = pbrt_bsdf_sample_f(&photon_bsdf, wo, uc, u2,
                                               PBRT_TRANSPORT_IMPORTANCE, PBRT_RT_ALL, &swl);
            if (!bs.valid || !(bs.pdf > PBRT_F(0.0)) || !spec_any_nonzero(bs.f))
                break;

            /* v4 SPPM has no BDPT adjoint correction and multiplies beta
             * before the cosine and division on this photon path. */
            SampledSpectrum bnew = beta * bs.f * spec_splat(v3_abs_dot_normal(bs.wi, si.shading.n)) /
                                   spec_splat(bs.pdf);
            Float mb_old = spec_max_comp(beta);
            Float mb_new = spec_max_comp(bnew);
            if (!(mb_old > PBRT_F(0.0)) || !(mb_new > PBRT_F(0.0)) || !cf_isfinite(mb_new))
                break;

            Float beta_ratio = mb_new / mb_old;
            Float q = cf_max(PBRT_F(0.0), PBRT_F(1.0) - beta_ratio);
            if (q > PBRT_F(0.0)) {
                Float u_rr = sppm_halton_1d(&halton_dim, halton_index, digit_perms);
                if (u_rr < q)
                    break;
                Float survive = PBRT_F(1.0) - q;
                if (!(survive > PBRT_F(0.0)))
                    break;
                beta = bnew / spec_splat(survive);
            } else {
                ++halton_dim;
                beta = bnew;
            }

            i32 next_med = (v3_dot_normal(bs.wi, si.n) > PBRT_F(0.0)) ? si.medium_outside : si.medium_inside;
            photon_ray = pbrt_spawn_ray(si.p, si.p_err, si.n, photon_ray.time, bs.wi, next_med);
            ++depth;
        }
    }

    i32 tslot = (tid >= 0 && tid < ctx->n_arenas) ? tid : 0;
    ctx->tstats[tslot].rays += local_rays;
}

typedef struct SPPMBatch {
    const SPPMCtx *ctx;
    SPPMBlock     *logs;
    i64            first;
} SPPMBatch;

static void sppm_photon_worker(i64 start, i64 end, i32 tid, void *raw) {
    const SPPMBatch *batch = raw;
    for (i64 i = start; i < end; ++i) {
        i64 lo = batch->first + i * PHOTONS_PER_BLOCK;
        i64 hi = sppm_block_end(lo, batch->ctx->photons_per_iter);
        batch->logs[i].count = 0;
        sppm_trace_block(batch->ctx, lo, hi, tid, &batch->logs[i]);
    }
}

static void sppm_shoot_photons(const SPPMCtx *ctx, SPPMBlock *logs) {
    const i64 n = ctx->photons_per_iter;
    if (!logs) {
        sppm_trace_block(ctx, 0, n, 0, nullptr);
        return;
    }
    for (i64 first = 0; first < n; first += BLOCKS_PER_BATCH * PHOTONS_PER_BLOCK) {
        SPPMBatch batch = {ctx, logs, first};
        i64 count = sppm_block_count(n - first);
        sys_parallel_for(0, count, 1, sppm_photon_worker, &batch);
        /* Join before replay. Colliding entries for the same visible point
         * add identical values at this bounce. Preserve each FP32 addition. */
        for (i64 i = 0; i < count; ++i) {
            const SPPMBlock *log = &logs[i];
            if (log->count > DEPOSITS_PER_BLOCK) {
                i64 lo = first + i * PHOTONS_PER_BLOCK;
                sppm_trace_block(ctx, lo, sppm_block_end(lo, n), 0, nullptr);
                continue;
            }
            for (u32 j = 0; j < log->count; ++j) {
                const SPPMDeposit *hit = &log->hits[j];
                sppm_deposit(&ctx->accs[hit->pixel], hit->phi);
            }
        }
    }
}

/* ============================================================================
 * 6. Pass 4: Parallel Progressive Radius & Flux Update + Final Film Write
 * ============================================================================ */

static void sppm_update_pixels_worker(i64 start, i64 end, i32 tid, void *raw) {
    (void)tid;
    const SPPMCtx *ctx = (const SPPMCtx *)raw;
    SPPMPixel *pixels = ctx->pixels;
    SPPMPhotonAcc *accs = ctx->accs;
    constexpr Float GAMMA = PBRT_F(2.0) / PBRT_F(3.0);

    for (i64 i = start; i < end; ++i) {
        SPPMPixel *p = &pixels[i];
        SPPMPhotonAcc *acc = &accs[i];

        u32 m = acc->m;
        if (m > 0) {
            Float mf = (Float)m;
            Float n_new = p->n + GAMMA * mf;
            Float ratio = n_new / (p->n + mf);
            Float r_new = p->radius * cf_sqrt(ratio);

            // v4 rounds each squared radius before multiplying and dividing.
            Vec3f flux = v3_scale(v3_add(p->tau, acc->phi), r_new * r_new);
            Float old_r2 = p->radius * p->radius;
            p->tau = vec3(flux.x / old_r2, flux.y / old_r2, flux.z / old_r2);
            p->n = n_new;
            p->radius = r_new;

            *acc = (SPPMPhotonAcc){};
        }

        p->vp.valid = false;
        p->vp.beta = spec_zero();
    }
}

static void sppm_write_film_worker(i64 start, i64 end, i32 tid, void *raw) {
    (void)tid;
    const SPPMCtx *ctx = (const SPPMCtx *)raw;
    PbrtFilm *film = &ctx->scene->film;
    const SPPMPixel *pixels = ctx->pixels;

    // RGB output is reconstructed in Float. Keep the photon count integral
    // until the multiply by Pi, and widen only the completed pixel for Film.
    const Float n = (Float)ctx->n_iterations;
    const u64 total_photons = (u64)ctx->n_iterations * (u64)ctx->photons_per_iter;
    const Float max_comp = film->max_component_value;
    const bool has_clamp = cf_isfinite(max_comp) && max_comp > PBRT_F(0.0);

    for (i64 i = start; i < end; ++i) {
        const SPPMPixel *p = &pixels[i];
        Float denom = (Float)total_photons * PBRT_PI * (p->radius * p->radius);
        Float lr = p->ld.x / n + (denom > PBRT_F(0.0) ? p->tau.x / denom : PBRT_F(0.0));
        Float lg = p->ld.y / n + (denom > PBRT_F(0.0) ? p->tau.y / denom : PBRT_F(0.0));
        Float lb = p->ld.z / n + (denom > PBRT_F(0.0) ? p->tau.z / denom : PBRT_F(0.0));

        if (!cf_isfinite(lr)) lr = PBRT_F(0.0);
        if (!cf_isfinite(lg)) lg = PBRT_F(0.0);
        if (!cf_isfinite(lb)) lb = PBRT_F(0.0);

        if (has_clamp) {
            Float m = cf_max(lr, cf_max(lg, lb));
            if (m > max_comp && m > PBRT_F(0.0)) {
                Float s = max_comp / m;
                lr *= s;
                lg *= s;
                lb *= s;
            }
        }

        usize idx = (usize)i;
        if (film->kind == PBRT_FILM_RGB && film->rgb_pixels) {
            PbrtRGBPixel *px = &film->rgb_pixels[idx];
            atomic_store_explicit(&px->rgb_sum[0], f64_to_u64(lr), memory_order_relaxed);
            atomic_store_explicit(&px->rgb_sum[1], f64_to_u64(lg), memory_order_relaxed);
            atomic_store_explicit(&px->rgb_sum[2], f64_to_u64(lb), memory_order_relaxed);
            atomic_store_explicit(&px->weight_sum, f64_to_u64(1.0), memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[0], 0u, memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[1], 0u, memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[2], 0u, memory_order_relaxed);
        } else if (film->kind == PBRT_FILM_GBUFFER && film->gbuf_pixels) {
            PbrtGBufferPixel *px = &film->gbuf_pixels[idx];
            px->rgb_sum[0] = lr;
            px->rgb_sum[1] = lg;
            px->rgb_sum[2] = lb;
            px->weight_sum = 1.0;
            atomic_store_explicit(&px->splat_rgb[0], 0u, memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[1], 0u, memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[2], 0u, memory_order_relaxed);
        } else if (film->kind == PBRT_FILM_SPECTRAL && film->spec_pixels) {
            PbrtSpectralPixel *px = &film->spec_pixels[idx];
            atomic_store_explicit(&px->rgb_sum[0], f64_to_u64(lr), memory_order_relaxed);
            atomic_store_explicit(&px->rgb_sum[1], f64_to_u64(lg), memory_order_relaxed);
            atomic_store_explicit(&px->rgb_sum[2], f64_to_u64(lb), memory_order_relaxed);
            atomic_store_explicit(&px->rgb_weight_sum, f64_to_u64(1.0), memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[0], 0u, memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[1], 0u, memory_order_relaxed);
            atomic_store_explicit(&px->splat_rgb[2], 0u, memory_order_relaxed);
        }
    }
}

/* ============================================================================
 * 7. Public Entrypoint: pbrt_integrate_sppm
 * ============================================================================ */

void pbrt_integrate_sppm(PbrtScene *scene, const PbrtSceneOptions *opts,
                         PbrtRenderStats *out_stats) {
    f64 t0 = sys_time_sec();
    g_sppm_last_hist_count = 0;

    if (out_stats) {
        *out_stats = (PbrtRenderStats){
            .render_time_sec   = 0.0,
            .total_rays        = 0,
            .samples_completed = 0,
            .splat_scale       = PBRT_F(1.0),
        };
    }
    if (!scene)
        return;

    if (opts && opts->n_threads > 0) {
        if (sys_parallel_nthreads() != opts->n_threads)
            sys_parallel_init(opts->n_threads);
    } else if (sys_parallel_nthreads() <= 1 && sys_num_cpus() > 1) {
        sys_parallel_init(0);
    }

    Bounds2i pb = scene->film.pixel_bounds;
    i32 x0 = pb.pmin.x, y0 = pb.pmin.y;
    i32 x1 = pb.pmax.x, y1 = pb.pmax.y;
    i32 cw = x1 - x0, ch = y1 - y0;
    if (cw <= 0 || ch <= 0 || (i64)cw * ch > 2147483647) {
        if (out_stats) out_stats->render_time_sec = sys_time_sec() - t0;
        return;
    }

    i64 n_pixels = (i64)cw * (i64)ch;
    const PbrtIntegratorConfig *cfg = &scene->integrator;

    i32 n_iterations = (opts && opts->spp_override > 0) ? opts->spp_override : scene->sampler.spp;
    if (n_iterations < 1) n_iterations = 1;

    i32 max_depth = cfg->max_depth < 0 ? 0 : cfg->max_depth;
    i64 photons_per_iter = (cfg->photons_per_iter > 0) ? (i64)cfg->photons_per_iter : n_pixels;
    if (photons_per_iter < 1) photons_per_iter = 1;

    Float initial_radius = (cfg->radius > PBRT_F(0.0) && cf_isfinite(cfg->radius)) ? cfg->radius : PBRT_F(1.0);
    /* Parsing already applied the global seed as the default. Do not
     * override an explicit SPPM seed or reuse the camera sampler's seed. */
    i32 seed = cfg->seed;

    i32 n_threads = sys_parallel_nthreads();
    if (n_threads < 1) n_threads = 1;

    SPPMPixel *pixels = (SPPMPixel *)sys_alloc_zero((usize)n_pixels * sizeof(SPPMPixel));
    SPPMPhotonAcc *accs = (SPPMPhotonAcc *)sys_alloc_zero((usize)n_pixels * sizeof(SPPMPhotonAcc));
    u32 hash_size = sppm_hash_table_size(n_pixels);
    _Atomic(SPPMPixelListNode *) *grid = (_Atomic(SPPMPixelListNode *) *)sys_alloc_zero(
        (usize)hash_size * sizeof(_Atomic(SPPMPixelListNode *)));
    SysArena *arenas = (SysArena *)sys_alloc_zero((usize)n_threads * sizeof(SysArena));
    SPPMBoundsRed *b_red = (SPPMBoundsRed *)sys_alloc_aligned(
        (usize)n_threads * sizeof(SPPMBoundsRed), 64);
    SPPMThreadStats *tstats = (SPPMThreadStats *)sys_alloc_aligned(
        (usize)n_threads * sizeof(SPPMThreadStats), 64);
    if (b_red) memset(b_red, 0, (usize)n_threads * sizeof(SPPMBoundsRed));
    if (tstats) memset(tstats, 0, (usize)n_threads * sizeof(SPPMThreadStats));

    if (!pixels || !accs || !grid || !arenas || !b_red || !tstats) {
        sys_free(tstats);
        sys_free(b_red);
        sys_free(arenas);
        sys_free(grid);
        sys_free(accs);
        sys_free(pixels);
        if (out_stats) out_stats->render_time_sec = sys_time_sec() - t0;
        return;
    }

    for (i64 i = 0; i < n_pixels; ++i)
        pixels[i].radius = initial_radius;
    for (i32 t = 0; t < n_threads; ++t)
        sys_arena_init(&arenas[t], 256u * 1024u);

    /* Bounded, reusable staging. A failed optional allocation must not drop photons. */
    i64 nblocks = sppm_block_count(photons_per_iter);
    SPPMBlock *logs = (n_threads > 1 && nblocks > 1)
        ? sys_alloc((usize)nblocks * sizeof(SPPMBlock)) : nullptr;

    /* Build deterministic scrambled-Halton digit permutation table matching pbrt-v4 */
    PbrtSampler perm_holder;
    pbrt_sampler_init(&perm_holder, PBRT_SAMPLER_HALTON, 1, pt2i(1, 1),
                      PBRT_RAND_PERMUTE_DIGITS, seed);

    /* Power light sampler for photon shooting (matches pbrt-v4 PowerLightSampler) */
    PbrtLightSampler shoot_ls;
    pbrt_light_sampler_init(&shoot_ls, PBRT_LSAMPLER_POWER, scene->lights, scene->n_lights);

    i64 b_chunks = n_pixels / 4096;
    if (b_chunks < 1) b_chunks = 1;
    if (b_chunks > (i64)n_threads) b_chunks = (i64)n_threads;

    SPPMCtx ctx = {
        .scene                     = scene,
        .pixels                    = pixels,
        .accs                      = accs,
        .shoot_ls                  = shoot_ls,
        .digit_perms               = perm_holder.digit_perms,
        .grid                      = grid,
        .hash_size                 = hash_size,
        .arenas                    = arenas,
        .n_arenas                  = n_threads,
        .b_red                     = b_red,
        .b_chunks                  = b_chunks,
        .tstats                    = tstats,
        .x0                        = x0,
        .y0                        = y0,
        .x1                        = x1,
        .y1                        = y1,
        .cw                        = cw,
        .ch                        = ch,
        .n_pixels                  = n_pixels,
        .n_iterations              = n_iterations,
        .iter                      = 0,
        .max_depth                 = max_depth,
        .photons_per_iter          = photons_per_iter,
        .inv_sqrt_spp              = PBRT_F(1.0) / cf_sqrt((Float)n_iterations),
        .disable_pixel_jitter      = scene->disable_pixel_jitter ||
                                     (opts && opts->disable_pixel_jitter),
        .disable_wavelength_jitter = scene->disable_wavelength_jitter ||
                                     (opts && opts->disable_wavelength_jitter),
    };

    for (i32 iter = 0; iter < n_iterations; ++iter) {
        ctx.iter = iter;

        /* v4 shares the base-3 wavelength and base-5 shutter sample across
         * all the camera and photon paths of one iteration. */
        Float u_lambda = ctx.disable_wavelength_jitter ? PBRT_F(0.5) : pbrt_radical_inverse(1, (u64)iter);
        ctx.pass_swl = pbrt_film_sample_wavelengths(&scene->film, u_lambda);
        ctx.time_sample = pbrt_radical_inverse(2, (u64)iter);
        ctx.photon_time = pbrt_camera_sample_time(&scene->camera, ctx.time_sample);

        /* Precompute exact 3x4 spectrum -> sensor RGB matrix for this iteration */
        Vec3f e0 = pbrt_pixel_sensor_to_sensor_rgb(
            &scene->film.sensor, spec_make(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), &ctx.pass_swl);
        Vec3f e1 = pbrt_pixel_sensor_to_sensor_rgb(
            &scene->film.sensor, spec_make(PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0)), &ctx.pass_swl);
        Vec3f e2 = pbrt_pixel_sensor_to_sensor_rgb(
            &scene->film.sensor, spec_make(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0)), &ctx.pass_swl);
        Vec3f e3 = pbrt_pixel_sensor_to_sensor_rgb(
            &scene->film.sensor, spec_make(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), &ctx.pass_swl);
        ctx.sensor_mat[0] = (Float4){ e0.x, e1.x, e2.x, e3.x };
        ctx.sensor_mat[1] = (Float4){ e0.y, e1.y, e2.y, e3.y };
        ctx.sensor_mat[2] = (Float4){ e0.z, e1.z, e2.z, e3.z };

        SampledWavelengths term_swl = ctx.pass_swl;
        pbrt_swl_terminate_secondary(&term_swl);
        ctx.hero_rgb_scale = pbrt_pixel_sensor_to_sensor_rgb(
            &scene->film.sensor, spec_make(PBRT_F(1.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), &term_swl);

        /* Pass 1: Parallel Camera Pass (16x16 tiles) */
        sys_parallel_for_2d(x0, y0, x1, y1, 16, 16, sppm_camera_worker, &ctx);

        /* Pass 2a: Parallel visible-point bounds & max-radius reduction */
        sys_parallel_for(0, b_chunks, 1, sppm_bounds_worker, &ctx);

        Bounds3f gbox = bounds3f_empty();
        Float max_r = PBRT_F(0.0);
        bool any_vp = false;
        for (i64 ci = 0; ci < b_chunks; ++ci) {
            if (!b_red[ci].any_vp) continue;
            gbox = bounds3f_union(gbox, b_red[ci].bounds);
            if (b_red[ci].max_radius > max_r) max_r = b_red[ci].max_radius;
            any_vp = true;
        }

        if (any_vp && max_r > PBRT_F(0.0) && scene->n_lights > 0 && max_depth > 1) {
            memset(grid, 0, (usize)hash_size * sizeof(_Atomic(SPPMPixelListNode *)));
            ctx.grid_bounds = gbox;

            Vec3f diag = bounds3f_diagonal(gbox);
            Float max_diag = v3_max_comp(diag);
            if (max_diag > PBRT_F(0.0) && cf_isfinite(max_diag)) {
                i32 base_res = sppm_safe_clamp_i32(max_diag / max_r, 1, 2147483647);
                ctx.grid_res[0] = sppm_safe_clamp_i32((Float)base_res * diag.x / max_diag, 1, 2147483647);
                ctx.grid_res[1] = sppm_safe_clamp_i32((Float)base_res * diag.y / max_diag, 1, 2147483647);
                ctx.grid_res[2] = sppm_safe_clamp_i32((Float)base_res * diag.z / max_diag, 1, 2147483647);
            } else {
                ctx.grid_res[0] = ctx.grid_res[1] = ctx.grid_res[2] = 1;
            }

            /* Pass 2b: Parallel lock-free hash-grid insertion */
            sys_parallel_for_2d(x0, y0, x1, y1, 16, 16, sppm_grid_insert_worker, &ctx);

            /* Pass 3: Parallel deterministic Halton photon shooting */
            sppm_shoot_photons(&ctx, logs);

            for (i32 t = 0; t < n_threads; ++t)
                sys_arena_reset(&arenas[t]);
        }

        /* Pass 4: Parallel progressive radius & flux update */
        sys_parallel_for(0, n_pixels, 4096, sppm_update_pixels_worker, &ctx);

        /* Record diagnostic mean/max radius for this iteration */
        if (iter < SPPM_RADIUS_HIST_CAP) {
            f64 r_sum = 0.0;
            Float r_max = PBRT_F(0.0);
            for (i64 i = 0; i < n_pixels; ++i) {
                Float r = pixels[i].radius;
                r_sum += (f64)r;
                if (r > r_max) r_max = r;
            }
            g_sppm_last_mean_radius[iter] = (Float)(r_sum / (f64)n_pixels);
            g_sppm_last_max_radius[iter]  = r_max;
            g_sppm_last_hist_count = iter + 1;
        }
    }

    /* Final Film Reconstruction: write sensor RGB directly into scene->film */
    pbrt_film_reset(&scene->film);
    sys_parallel_for(0, n_pixels, 4096, sppm_write_film_worker, &ctx);

    i64 total_rays = 0;
    for (i32 t = 0; t < n_threads; ++t)
        total_rays += tstats[t].rays;

    /* Cleanup */
    pbrt_light_sampler_destroy(&ctx.shoot_ls);
    pbrt_sampler_destroy(&perm_holder);
    for (i32 t = 0; t < n_threads; ++t)
        sys_arena_destroy(&arenas[t]);
    sys_free(logs);
    sys_free(tstats);
    sys_free(b_red);
    sys_free(arenas);
    sys_free(grid);
    sys_free(accs);
    sys_free(pixels);

    if (out_stats) {
        out_stats->render_time_sec   = sys_time_sec() - t0;
        out_stats->total_rays        = total_rays;
        out_stats->samples_completed = n_pixels * (i64)n_iterations;
        out_stats->splat_scale       = PBRT_F(1.0);
    }
}
