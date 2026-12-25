/*
 * integrators/wavefront.c — Zero-CRT C23 CPU Tiled Wavefront Path Integrator
 *
 * Architecture & Parity:
 *   - v4o-class L2-cache-hot per-tile SoA wavefront queues (ZERO cross-thread queue
 *     contention, ZERO atomic queue counters, ZERO heap allocations inside render loop).
 *   - Per-worker reusable single-slab 64B-aligned PbrtTileWavefrontState.
 *   - All 7 SoA queues:
 *       1. Double-buffered RayQueue (cur_rays / next_rays)
 *       2. EscapedRayQueue (#557-safe local r_l_light MIS, allow_incomplete_pdf = true)
 *       3. HitAreaLightQueue (exact depth==0 || specular_bounce vs MIS)
 *       4. MediumSampleQueue + MediumScatterQueue (#574/#572 preserved depth & last-depth
 *          emission routing, #535 zero-PDF / zero-T_maj[0] NaN guards, HG phase NEE & scatter)
 *       5. MaterialEvalQueue (counting-sorted/bucketed by PbrtMaterialKind for coherent
 *          instruction cache & branch prediction; interface pass-through without incrementing
 *          depth; BSDF::Regularize(); NEE; BSDF bounce + RR)
 *       6. SubsurfaceScatterQueue (exact 100x64 TabulatedBSSRDF probe sampling + hero-wavelength
 *          4-channel r_u MIS + exit NEE + Sw NormalizedFresnel continuation)
 *       7. ShadowRayQueue (fast opaque pbrt_scene_intersect_p when !has_media && !has_interface,
 *          else volumetric ratio-tracking transmittance with hero-wavelength tr_r_u / tr_r_l MIS)
 *   - Full RGBFilm / GBufferFilm (PbrtVisibleSurface) / SpectralFilm support.
 */
#include "integrators/integrator.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Configuration Constants, Flags & Sampler Helpers
 * ============================================================================ */

constexpr i32 WF_MAT_KIND_COUNT = 12; /* PBRT_MAT_NONE (0) .. PBRT_MAT_MIX (11) */
constexpr Float WF_SHADOW_EPS     = PBRT_F(1e-4);
constexpr i32 WF_MAX_BATCH_CAP  = 4096;

enum : u8 {
    WF_FLAG_SPECULAR     = 1u << 0,
    WF_FLAG_ANY_NON_SPEC = 1u << 1,
    WF_FLAG_HAS_DIFFS    = 1u << 2,
};

typedef struct WfRaySamples {
    Float   direct_uc;
    Vec2f direct_u;
    Float   indirect_uc;
    Vec2f indirect_u;
    Float   indirect_rr;
} WfRaySamples;

typedef struct WfSssSamples {
    Float   probe_uc;
    Vec2f probe_u;
    Float   direct_uc;
    Vec2f direct_u;
    Vec2f indirect_u;
    Float   indirect_rr;
} WfSssSamples;

PBRT_INLINE i32 wf_sample_dim_base(i32 depth, bool has_subsurface) {
    return 6 + (has_subsurface ? 14 : 7) * depth;
}

PBRT_INLINE WfRaySamples wf_gen_ray_samples(PbrtSampler *sampler, Point2i p_pixel,
                                            i32 sample_idx, i32 depth, bool has_subsurface) {
    pbrt_sampler_start_pixel(sampler, p_pixel, sample_idx, wf_sample_dim_base(depth, has_subsurface));
    WfRaySamples rs;
    rs.direct_uc   = pbrt_sampler_get_1d(sampler);
    rs.direct_u    = pbrt_sampler_get_2d(sampler);
    rs.indirect_uc = pbrt_sampler_get_1d(sampler);
    rs.indirect_u  = pbrt_sampler_get_2d(sampler);
    rs.indirect_rr = pbrt_sampler_get_1d(sampler);
    return rs;
}

PBRT_INLINE WfSssSamples wf_gen_sss_samples(PbrtSampler *sampler, Point2i p_pixel,
                                            i32 sample_idx, i32 depth) {
    /* Subsurface dimensions immediately follow the 7 primary bounce dimensions */
    pbrt_sampler_start_pixel(sampler, p_pixel, sample_idx, wf_sample_dim_base(depth, true) + 7);
    WfSssSamples ss;
    ss.probe_uc    = pbrt_sampler_get_1d(sampler);
    ss.probe_u     = pbrt_sampler_get_2d(sampler);
    ss.direct_uc   = pbrt_sampler_get_1d(sampler);
    ss.direct_u    = pbrt_sampler_get_2d(sampler);
    ss.indirect_u  = pbrt_sampler_get_2d(sampler);
    ss.indirect_rr = pbrt_sampler_get_1d(sampler);
    return ss;
}

PBRT_INLINE u64 wf_sampler_capture_state(const PbrtSampler *s) {
    if (s->kind == PBRT_SAMPLER_HALTON) return (u64)s->halton_index;
    if (s->kind == PBRT_SAMPLER_SOBOL)  return (u64)s->sobol_index;
    if (s->kind == PBRT_SAMPLER_ZSOBOL) return s->zsobol_morton;
    return 0ULL;
}

PBRT_INLINE void wf_sampler_seek_cached(PbrtSampler *s, Point2i p_pixel,
                                        i32 sample_idx, u64 saved, i32 dim) {
    s->pixel = p_pixel;
    s->sample_index = sample_idx;
    if (s->kind == PBRT_SAMPLER_HALTON) {
        s->halton_index = (i64)saved;
        s->dimension = i32_max(2, dim);
    } else if (s->kind == PBRT_SAMPLER_SOBOL) {
        if (s->sobol_index != (i64)saved) {
            s->sobol_index = (i64)saved;
            s->sobol_block = -1;
            u64 ua = saved & ((1ULL << PBRT_SOBOL_MATRIX_SIZE) - 1ULL);
            i32 nb = 0;
            while (ua != 0ULL) {
                s->sobol_bits[nb++] = (u8)__builtin_ctzll(ua);
                ua &= ua - 1ULL;
            }
            s->sobol_n_bits = nb;
        }
        s->dimension = i32_max(2, dim);
    } else if (s->kind == PBRT_SAMPLER_ZSOBOL) {
        s->zsobol_morton = saved;
        s->dimension = dim;
    } else if (s->kind == PBRT_SAMPLER_PMJ02BN) {
        s->dimension = i32_max(2, dim);
    } else {
        s->dimension = dim;
    }
}

void pbrt_wf_sampler_seek_cached(PbrtSampler *s, Point2i p_pixel,
                                 i32 sample_idx, u64 saved, i32 dim) {
    wf_sampler_seek_cached(s, p_pixel, sample_idx, saved, dim);
}

PBRT_INLINE bool spec_is_finite_and_nonzero(SampledSpectrum s) {
    return spec_any_nonzero(s) &&
           cf_isfinite(s[0]) && cf_isfinite(s[1]) &&
           cf_isfinite(s[2]) && cf_isfinite(s[3]);
}

PBRT_INLINE u64 wf_hash_ray_seed(Vec3f o, Float t, i32 sample_idx, i32 depth) {
    struct {
        Float ox, oy, oz, t;
        i32 s, d;
    } key = {
        o.x + PBRT_F(0.0), o.y + PBRT_F(0.0), o.z + PBRT_F(0.0), t + PBRT_F(0.0),
        sample_idx, depth
    };
    return pbrt_murmur_hash64a(&key, sizeof(key), 0x9E3779B97F4A7C15ULL);
}

PBRT_INLINE u64 wf_hash_dir_seed(Vec3f d, Point2i p_pixel) {
    struct {
        Float dx, dy, dz;
        i32 px, py;
    } key = {
        d.x + PBRT_F(0.0), d.y + PBRT_F(0.0), d.z + PBRT_F(0.0),
        p_pixel.x, p_pixel.y
    };
    return pbrt_murmur_hash64a(&key, sizeof(key), 0xBF58476D1CE4E5B9ULL);
}

/* ============================================================================
 * 2. Per-Tile SoA Queues & Single-Slab Worker Scratch State
 * ============================================================================ */

typedef struct WfPixelState {
    Point2i            *p_pixel;
    i32                *sample_idx;
    u64                *sampler_state; /* cached halton_index / sobol_index / zsobol_morton */
    Float                *filter_weight;
    Float                *cam_weight;
    SampledSpectrum    *L;
    SampledWavelengths *swl;
    PbrtVisibleSurface *vis_surf; /* nullptr unless PBRT_FILM_GBUFFER */
} WfPixelState;

typedef struct WfRayQueue {
    i32                 count;
    Ray                *ray;
    i32                *depth;
    u32                *pixel_idx;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    SampledSpectrum    *r_l;
    SampledWavelengths *swl;
    Float                *eta_scale;
    u8                 *flags;
    PbrtLightSampleCtx *prev_intr_ctx;
    Vec3f              *rx_o; /* nullptr unless use_ray_diffs */
    Vec3f              *rx_d;
    Vec3f              *ry_o;
    Vec3f              *ry_d;
} WfRayQueue;

typedef struct WfEscapedRayQueue {
    i32                 count;
    Vec3f              *ray_o;
    Vec3f              *ray_d;
    Float                *ray_time;
    i32                *depth;
    u32                *pixel_idx;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    SampledSpectrum    *r_l;
    SampledWavelengths *swl;
    u8                 *specular_bounce;
    PbrtLightSampleCtx *prev_intr_ctx;
} WfEscapedRayQueue;

typedef struct WfHitAreaLightQueue {
    i32                 count;
    i32                *area_light_id;
    Vec3f              *p;
    Vec3f              *n;
    Vec3f              *wo;
    Vec2f              *uv;
    i32                *depth;
    u32                *pixel_idx;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    SampledSpectrum    *r_l;
    SampledWavelengths *swl;
    u8                 *specular_bounce;
    PbrtLightSampleCtx *prev_intr_ctx;
} WfHitAreaLightQueue;

typedef struct WfMediumSampleQueue {
    i32                 count;
    Ray                *ray;
    i32                *depth; /* #572/#574: always preserved */
    Float                *t_hit;
    u8                 *has_hit;
    u8                 *flags;
    u32                *pixel_idx;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    SampledSpectrum    *r_l;
    SampledWavelengths *swl;
    Float                *eta_scale;
    PbrtLightSampleCtx *prev_intr_ctx;
    SurfaceInteraction *si;
    Vec3f              *rx_o;
    Vec3f              *rx_d;
    Vec3f              *ry_o;
    Vec3f              *ry_d;
} WfMediumSampleQueue;

typedef struct WfMediumScatterQueue {
    i32                 count;
    Vec3f              *p;
    Vec3f              *wo;
    Float                *time;
    Float                *g;
    Float                *eta_scale;
    i32                *depth;
    i32                *medium_id;
    u32                *pixel_idx;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    SampledWavelengths *swl;
} WfMediumScatterQueue;

typedef struct WfMaterialEvalQueue {
    i32                 count;
    u32                 kind_counts[WF_MAT_KIND_COUNT];
    u16                *order; /* counting-sorted indices grouped by PbrtMaterialKind */
    u8                 *mat_kind;
    u8                 *flags;
    SurfaceInteraction *si;
    i32                *depth;
    u32                *pixel_idx;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    SampledWavelengths *swl;
    Float                *eta_scale;
    Vec3f              *rx_o;
    Vec3f              *rx_d;
    Vec3f              *ry_o;
    Vec3f              *ry_d;
} WfMaterialEvalQueue;

typedef struct WfSubsurfaceScatterQueue {
    i32                 count;
    i32                *material_id;
    TabulatedBSSRDF    *bssrdf;
    SampledWavelengths *swl;
    SampledSpectrum    *beta;
    SampledSpectrum    *r_u;
    i32                *medium_inside;
    i32                *medium_outside;
    Float                *time;
    i32                *depth;
    Float                *eta_scale;
    u32                *pixel_idx;
} WfSubsurfaceScatterQueue;

typedef struct WfShadowRayQueue {
    i32                 count;
    Ray                *ray;
    Float                *t_max;
    u32                *pixel_idx;
    SampledSpectrum    *Ld;
    SampledSpectrum    *r_u;
    SampledSpectrum    *r_l;
    SampledWavelengths *swl;
} WfShadowRayQueue;

typedef struct PbrtTileWavefrontState {
    alignas(64) void        *slab;
    i32                      cap;
    PbrtSampler              sampler;

    WfPixelState             pixels;
    WfRayQueue               ray_q[2];
    WfEscapedRayQueue        escaped_q;
    WfHitAreaLightQueue      area_q;
    WfMediumSampleQueue      med_sample_q;
    WfMediumScatterQueue     med_scatter_q;
    WfMaterialEvalQueue      mat_q;
    WfSubsurfaceScatterQueue sss_q;
    WfShadowRayQueue         shadow_q;

    i64                      total_rays;
    i64                      samples_completed;

    CNanoVdbAccessor         nvdb_acc_d;
    CNanoVdbAccessor         nvdb_acc_t;
    PbrtBlackbodyCache       bb_cache;
} PbrtTileWavefrontState;

typedef struct WfRenderCtx {
    PbrtScene              *scene;
    PbrtTileWavefrontState *workers;
    u8                     *mat_needs_diffs;
    i32                     n_workers;
    i32                     spp;
    i32                     max_depth;
    i32                     tile_w;
    i32                     tile_h;
    i32                     samples_per_batch;
    i32                     n_tiles_x;
    i32                     n_tiles_y;
    Bounds2i                pixel_bounds;
    Float                     spp_diff_scale;
    bool                    regularize;
    bool                    disable_pixel_jitter;
    bool                    disable_wl_jitter;
    bool                    disable_tex_filter;
    bool                    has_media;
    bool                    has_interface;
    bool                    has_subsurface;
    bool                    has_infinite_lights;
    bool                    has_area_lights;
    bool                    init_vis_surf;
    bool                    use_ray_diffs;
    bool                    sampler_dim_indexed;
} WfRenderCtx;

/* ============================================================================
 * 3. Single-Slab 64B-Aligned Allocator for PbrtTileWavefrontState
 * ============================================================================ */

static void *wf_slab_carve(u8 **base_opt, usize *offset, usize bytes, usize align) {
    usize a = align < 16u ? 16u : align;
    usize off = (*offset + a - 1u) & ~(a - 1u);
    *offset = off + bytes;
    if (!base_opt || !*base_opt) return nullptr;
    return *base_opt + off;
}

#define WF_CARVE(base_opt, off_ptr, dst, count, T) \
    ((dst) = (T *)wf_slab_carve((base_opt), (off_ptr), (usize)(count) * sizeof(T), \
                                alignof(T) > 64u ? alignof(T) : 64u))

static void wf_bind_state_arrays(PbrtTileWavefrontState *st, const WfRenderCtx *ctx,
                                 u8 **base_opt, usize *off) {
    const i32 cap = st->cap;

    /* 1. Per-tile pixel accumulator */
    WF_CARVE(base_opt, off, st->pixels.p_pixel,       cap, Point2i);
    WF_CARVE(base_opt, off, st->pixels.sample_idx,    cap, i32);
    if (ctx->sampler_dim_indexed)
        WF_CARVE(base_opt, off, st->pixels.sampler_state, cap, u64);
    WF_CARVE(base_opt, off, st->pixels.filter_weight, cap, Float);
    WF_CARVE(base_opt, off, st->pixels.cam_weight,    cap, Float);
    WF_CARVE(base_opt, off, st->pixels.L,             cap, SampledSpectrum);
    WF_CARVE(base_opt, off, st->pixels.swl,           cap, SampledWavelengths);
    if (ctx->init_vis_surf)
        WF_CARVE(base_opt, off, st->pixels.vis_surf,  cap, PbrtVisibleSurface);

    /* 2. Double-buffered RayQueue */
    for (i32 b = 0; b < 2; ++b) {
        WfRayQueue *rq = &st->ray_q[b];
        WF_CARVE(base_opt, off, rq->ray,           cap, Ray);
        WF_CARVE(base_opt, off, rq->depth,         cap, i32);
        WF_CARVE(base_opt, off, rq->pixel_idx,     cap, u32);
        WF_CARVE(base_opt, off, rq->beta,          cap, SampledSpectrum);
        WF_CARVE(base_opt, off, rq->r_u,           cap, SampledSpectrum);
        WF_CARVE(base_opt, off, rq->r_l,           cap, SampledSpectrum);
        WF_CARVE(base_opt, off, rq->swl,           cap, SampledWavelengths);
        WF_CARVE(base_opt, off, rq->eta_scale,     cap, Float);
        WF_CARVE(base_opt, off, rq->flags,         cap, u8);
        WF_CARVE(base_opt, off, rq->prev_intr_ctx, cap, PbrtLightSampleCtx);
        if (ctx->use_ray_diffs) {
            WF_CARVE(base_opt, off, rq->rx_o, cap, Vec3f);
            WF_CARVE(base_opt, off, rq->rx_d, cap, Vec3f);
            WF_CARVE(base_opt, off, rq->ry_o, cap, Vec3f);
            WF_CARVE(base_opt, off, rq->ry_d, cap, Vec3f);
        }
    }

    /* 3. EscapedRayQueue */
    if (ctx->has_infinite_lights) {
        WfEscapedRayQueue *eq = &st->escaped_q;
        WF_CARVE(base_opt, off, eq->ray_o,           cap, Vec3f);
        WF_CARVE(base_opt, off, eq->ray_d,           cap, Vec3f);
        WF_CARVE(base_opt, off, eq->ray_time,        cap, Float);
        WF_CARVE(base_opt, off, eq->depth,           cap, i32);
        WF_CARVE(base_opt, off, eq->pixel_idx,       cap, u32);
        WF_CARVE(base_opt, off, eq->beta,            cap, SampledSpectrum);
        WF_CARVE(base_opt, off, eq->r_u,             cap, SampledSpectrum);
        WF_CARVE(base_opt, off, eq->r_l,             cap, SampledSpectrum);
        WF_CARVE(base_opt, off, eq->swl,             cap, SampledWavelengths);
        WF_CARVE(base_opt, off, eq->specular_bounce, cap, u8);
        WF_CARVE(base_opt, off, eq->prev_intr_ctx,   cap, PbrtLightSampleCtx);
    }

    /* 4. HitAreaLightQueue */
    if (ctx->has_area_lights) {
        WfHitAreaLightQueue *aq = &st->area_q;
        WF_CARVE(base_opt, off, aq->area_light_id,   cap, i32);
        WF_CARVE(base_opt, off, aq->p,               cap, Vec3f);
        WF_CARVE(base_opt, off, aq->n,               cap, Vec3f);
        WF_CARVE(base_opt, off, aq->wo,              cap, Vec3f);
        WF_CARVE(base_opt, off, aq->uv,              cap, Vec2f);
        WF_CARVE(base_opt, off, aq->depth,           cap, i32);
        WF_CARVE(base_opt, off, aq->pixel_idx,       cap, u32);
        WF_CARVE(base_opt, off, aq->beta,            cap, SampledSpectrum);
        WF_CARVE(base_opt, off, aq->r_u,             cap, SampledSpectrum);
        WF_CARVE(base_opt, off, aq->r_l,             cap, SampledSpectrum);
        WF_CARVE(base_opt, off, aq->swl,             cap, SampledWavelengths);
        WF_CARVE(base_opt, off, aq->specular_bounce, cap, u8);
        WF_CARVE(base_opt, off, aq->prev_intr_ctx,   cap, PbrtLightSampleCtx);
    }

    /* 5. MediumSampleQueue + MediumScatterQueue */
    if (ctx->has_media) {
        WfMediumSampleQueue *mq = &st->med_sample_q;
        WF_CARVE(base_opt, off, mq->ray,           cap, Ray);
        WF_CARVE(base_opt, off, mq->depth,         cap, i32);
        WF_CARVE(base_opt, off, mq->t_hit,         cap, Float);
        WF_CARVE(base_opt, off, mq->has_hit,       cap, u8);
        WF_CARVE(base_opt, off, mq->flags,         cap, u8);
        WF_CARVE(base_opt, off, mq->pixel_idx,     cap, u32);
        WF_CARVE(base_opt, off, mq->beta,          cap, SampledSpectrum);
        WF_CARVE(base_opt, off, mq->r_u,           cap, SampledSpectrum);
        WF_CARVE(base_opt, off, mq->r_l,           cap, SampledSpectrum);
        WF_CARVE(base_opt, off, mq->swl,           cap, SampledWavelengths);
        WF_CARVE(base_opt, off, mq->eta_scale,     cap, Float);
        WF_CARVE(base_opt, off, mq->prev_intr_ctx, cap, PbrtLightSampleCtx);
        WF_CARVE(base_opt, off, mq->si,            cap, SurfaceInteraction);
        if (ctx->use_ray_diffs) {
            WF_CARVE(base_opt, off, mq->rx_o, cap, Vec3f);
            WF_CARVE(base_opt, off, mq->rx_d, cap, Vec3f);
            WF_CARVE(base_opt, off, mq->ry_o, cap, Vec3f);
            WF_CARVE(base_opt, off, mq->ry_d, cap, Vec3f);
        }

        WfMediumScatterQueue *sq = &st->med_scatter_q;
        WF_CARVE(base_opt, off, sq->p,         cap, Vec3f);
        WF_CARVE(base_opt, off, sq->wo,        cap, Vec3f);
        WF_CARVE(base_opt, off, sq->time,      cap, Float);
        WF_CARVE(base_opt, off, sq->g,         cap, Float);
        WF_CARVE(base_opt, off, sq->eta_scale, cap, Float);
        WF_CARVE(base_opt, off, sq->depth,     cap, i32);
        WF_CARVE(base_opt, off, sq->medium_id, cap, i32);
        WF_CARVE(base_opt, off, sq->pixel_idx, cap, u32);
        WF_CARVE(base_opt, off, sq->beta,      cap, SampledSpectrum);
        WF_CARVE(base_opt, off, sq->r_u,       cap, SampledSpectrum);
        WF_CARVE(base_opt, off, sq->swl,       cap, SampledWavelengths);
    }

    /* 6. MaterialEvalQueue (bucketed by PbrtMaterialKind) */
    {
        WfMaterialEvalQueue *me = &st->mat_q;
        WF_CARVE(base_opt, off, me->order,     cap, u16);
        WF_CARVE(base_opt, off, me->mat_kind,  cap, u8);
        WF_CARVE(base_opt, off, me->flags,     cap, u8);
        WF_CARVE(base_opt, off, me->si,        cap, SurfaceInteraction);
        WF_CARVE(base_opt, off, me->depth,     cap, i32);
        WF_CARVE(base_opt, off, me->pixel_idx, cap, u32);
        WF_CARVE(base_opt, off, me->beta,      cap, SampledSpectrum);
        WF_CARVE(base_opt, off, me->r_u,       cap, SampledSpectrum);
        WF_CARVE(base_opt, off, me->swl,       cap, SampledWavelengths);
        WF_CARVE(base_opt, off, me->eta_scale, cap, Float);
        if (ctx->use_ray_diffs) {
            WF_CARVE(base_opt, off, me->rx_o, cap, Vec3f);
            WF_CARVE(base_opt, off, me->rx_d, cap, Vec3f);
            WF_CARVE(base_opt, off, me->ry_o, cap, Vec3f);
            WF_CARVE(base_opt, off, me->ry_d, cap, Vec3f);
        }
    }

    /* 7. SubsurfaceScatterQueue */
    if (ctx->has_subsurface) {
        WfSubsurfaceScatterQueue *ss = &st->sss_q;
        WF_CARVE(base_opt, off, ss->material_id,    cap, i32);
        WF_CARVE(base_opt, off, ss->bssrdf,         cap, TabulatedBSSRDF);
        WF_CARVE(base_opt, off, ss->swl,            cap, SampledWavelengths);
        WF_CARVE(base_opt, off, ss->beta,           cap, SampledSpectrum);
        WF_CARVE(base_opt, off, ss->r_u,            cap, SampledSpectrum);
        WF_CARVE(base_opt, off, ss->medium_inside,  cap, i32);
        WF_CARVE(base_opt, off, ss->medium_outside, cap, i32);
        WF_CARVE(base_opt, off, ss->time,           cap, Float);
        WF_CARVE(base_opt, off, ss->depth,          cap, i32);
        WF_CARVE(base_opt, off, ss->eta_scale,      cap, Float);
        WF_CARVE(base_opt, off, ss->pixel_idx,      cap, u32);
    }

    /* 8. ShadowRayQueue */
    if (ctx->scene->n_lights > 0) {
        WfShadowRayQueue *sq = &st->shadow_q;
        WF_CARVE(base_opt, off, sq->ray,       cap, Ray);
        WF_CARVE(base_opt, off, sq->t_max,     cap, Float);
        WF_CARVE(base_opt, off, sq->pixel_idx, cap, u32);
        WF_CARVE(base_opt, off, sq->Ld,        cap, SampledSpectrum);
        WF_CARVE(base_opt, off, sq->r_u,       cap, SampledSpectrum);
        WF_CARVE(base_opt, off, sq->r_l,       cap, SampledSpectrum);
        WF_CARVE(base_opt, off, sq->swl,       cap, SampledWavelengths);
    }
}

#undef WF_CARVE

static bool wf_state_init(PbrtTileWavefrontState *st, const WfRenderCtx *ctx, i32 cap) {
    memset(st, 0, sizeof(*st));
    st->cap = cap;
    pbrt_sampler_clone(&st->sampler, &ctx->scene->sampler);

    usize total_bytes = 0;
    wf_bind_state_arrays(st, ctx, nullptr, &total_bytes);

    u8 *slab = (u8 *)sys_alloc_aligned(total_bytes, 64u);
    if (!slab) return false;
    st->slab = slab;

    usize off = 0;
    u8 *base = slab;
    wf_bind_state_arrays(st, ctx, &base, &off);
    return true;
}

static void wf_state_destroy(PbrtTileWavefrontState *st) {
    if (!st) return;
    pbrt_sampler_destroy(&st->sampler);
    sys_free(st->slab);
    memset(st, 0, sizeof(*st));
}

/* ============================================================================
 * 4. Scene Pre-Analysis (Differential Needs & Fast-Path Flags)
 * ============================================================================ */

static bool wf_float_tex_needs_diffs(const PbrtTextureStore *ts, i32 id, i32 depth) {
    if (!ts || id < 0 || id >= ts->n_float || depth > 16) return false;
    const PbrtFloatTex *t = &ts->float_texs[id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return false;
    case PBRT_TEX_SCALE:
        return wf_float_tex_needs_diffs(ts, t->scale.tex_a, depth + 1) ||
               wf_float_tex_needs_diffs(ts, t->scale.tex_b, depth + 1);
    case PBRT_TEX_MIX:
        return wf_float_tex_needs_diffs(ts, t->mix.tex1, depth + 1) ||
               wf_float_tex_needs_diffs(ts, t->mix.tex2, depth + 1) ||
               wf_float_tex_needs_diffs(ts, t->mix.amount, depth + 1);
    case PBRT_TEX_DIRECTION_MIX:
        return wf_float_tex_needs_diffs(ts, t->dir_mix.tex1, depth + 1) ||
               wf_float_tex_needs_diffs(ts, t->dir_mix.tex2, depth + 1);
    default:
        return true;
    }
}

static bool wf_spec_tex_needs_diffs(const PbrtTextureStore *ts, i32 id, i32 depth) {
    if (!ts || id < 0 || id >= ts->n_spec || depth > 16) return false;
    const PbrtSpecTex *t = &ts->spec_texs[id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return false;
    case PBRT_TEX_SCALE:
        return wf_float_tex_needs_diffs(ts, t->scale.scale_float_id, depth + 1) ||
               wf_spec_tex_needs_diffs(ts, t->scale.spec_tex_id, depth + 1);
    case PBRT_TEX_MIX:
        return wf_spec_tex_needs_diffs(ts, t->mix.tex1, depth + 1) ||
               wf_spec_tex_needs_diffs(ts, t->mix.tex2, depth + 1) ||
               wf_float_tex_needs_diffs(ts, t->mix.amount, depth + 1);
    case PBRT_TEX_DIRECTION_MIX:
        return wf_spec_tex_needs_diffs(ts, t->dir_mix.tex1, depth + 1) ||
               wf_spec_tex_needs_diffs(ts, t->dir_mix.tex2, depth + 1);
    default:
        return true;
    }
}

static bool wf_material_needs_diffs(const PbrtTextureStore *ts, const PbrtMaterial *m) {
    if (!m || m->kind == PBRT_MAT_NONE || m->kind == PBRT_MAT_MIX) return false;
    if (m->normal_map_id >= 0 || m->bump_tex_id >= 0 || m->displacement_tex_id >= 0)
        return true;
    switch (m->kind) {
    case PBRT_MAT_DIFFUSE:
        return wf_spec_tex_needs_diffs(ts, m->diffuse.reflectance_tex, 0);
    case PBRT_MAT_DIFFUSE_TRANSMISSION:
        return wf_spec_tex_needs_diffs(ts, m->diffuse_trans.reflectance_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->diffuse_trans.transmittance_tex, 0);
    case PBRT_MAT_CONDUCTOR:
        return wf_spec_tex_needs_diffs(ts, m->conductor.eta_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->conductor.k_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->conductor.reflectance_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->conductor.uroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->conductor.vroughness_tex, 0);
    case PBRT_MAT_DIELECTRIC:
        return wf_float_tex_needs_diffs(ts, m->dielectric.uroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->dielectric.vroughness_tex, 0);
    case PBRT_MAT_COATED_DIFFUSE:
        return wf_spec_tex_needs_diffs(ts, m->coated_diffuse.reflectance_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_diffuse.uroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_diffuse.vroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_diffuse.thickness_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->coated_diffuse.albedo_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_diffuse.g_tex, 0);
    case PBRT_MAT_COATED_CONDUCTOR:
        return wf_float_tex_needs_diffs(ts, m->coated_conductor.interface_uroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_conductor.interface_vroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_conductor.conductor_uroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_conductor.conductor_vroughness_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->coated_conductor.conductor_eta_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->coated_conductor.conductor_k_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->coated_conductor.reflectance_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_conductor.thickness_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->coated_conductor.albedo_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->coated_conductor.g_tex, 0);
    case PBRT_MAT_HAIR:
        return wf_spec_tex_needs_diffs(ts, m->hair.sigma_a_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->hair.color_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->hair.eumelanin_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->hair.pheomelanin_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->hair.eta_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->hair.beta_m_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->hair.beta_n_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->hair.alpha_tex, 0);
    case PBRT_MAT_SUBSURFACE:
        return wf_float_tex_needs_diffs(ts, m->subsurface.uroughness_tex, 0) ||
               wf_float_tex_needs_diffs(ts, m->subsurface.vroughness_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->subsurface.reflectance_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->subsurface.mfp_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->subsurface.sigma_a_tex, 0) ||
               wf_spec_tex_needs_diffs(ts, m->subsurface.sigma_s_tex, 0);
    default:
        return false;
    }
}

/* ============================================================================
 * 5. Inline SoA Queue Push Helpers
 * ============================================================================ */

PBRT_INLINE void wf_ray_q_push(WfRayQueue *q, i32 cap, Ray ray, i32 depth, u32 pixel_idx,
                               SampledSpectrum beta, SampledSpectrum r_u, SampledSpectrum r_l,
                               SampledWavelengths swl, Float eta_scale, u8 flags,
                               PbrtLightSampleCtx prev_ctx,
                               Vec3f rx_o, Vec3f rx_d, Vec3f ry_o, Vec3f ry_d) {
    if (PBRT_UNLIKELY(q->count >= cap)) return;
    i32 i = q->count++;
    q->ray[i]           = ray;
    q->depth[i]         = depth;
    q->pixel_idx[i]     = pixel_idx;
    q->beta[i]          = beta;
    q->r_u[i]           = r_u;
    q->r_l[i]           = r_l;
    q->swl[i]           = swl;
    q->eta_scale[i]     = eta_scale;
    q->flags[i]         = flags;
    q->prev_intr_ctx[i] = prev_ctx;
    if (q->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
        q->rx_o[i] = rx_o;
        q->rx_d[i] = rx_d;
        q->ry_o[i] = ry_o;
        q->ry_d[i] = ry_d;
    }
}

PBRT_INLINE void wf_escaped_q_push(WfEscapedRayQueue *q, i32 cap, Vec3f ro, Vec3f rd, Float time,
                                   i32 depth, u32 pixel_idx, SampledSpectrum beta,
                                   SampledSpectrum r_u, SampledSpectrum r_l,
                                   SampledWavelengths swl, u8 spec_bounce,
                                   PbrtLightSampleCtx prev_ctx) {
    if (PBRT_UNLIKELY(q->count >= cap)) return;
    i32 i = q->count++;
    q->ray_o[i]           = ro;
    q->ray_d[i]           = rd;
    q->ray_time[i]        = time;
    q->depth[i]           = depth;
    q->pixel_idx[i]       = pixel_idx;
    q->beta[i]            = beta;
    q->r_u[i]             = r_u;
    q->r_l[i]             = r_l;
    q->swl[i]             = swl;
    q->specular_bounce[i] = spec_bounce;
    q->prev_intr_ctx[i]   = prev_ctx;
}

PBRT_INLINE void wf_area_q_push(WfHitAreaLightQueue *q, i32 cap, i32 area_light_id,
                                Vec3f p, Vec3f n, Vec3f wo, Vec2f uv, i32 depth, u32 pixel_idx,
                                SampledSpectrum beta, SampledSpectrum r_u, SampledSpectrum r_l,
                                SampledWavelengths swl, u8 spec_bounce,
                                PbrtLightSampleCtx prev_ctx) {
    if (PBRT_UNLIKELY(q->count >= cap)) return;
    i32 i = q->count++;
    q->area_light_id[i]   = area_light_id;
    q->p[i]               = p;
    q->n[i]               = n;
    q->wo[i]              = wo;
    q->uv[i]              = uv;
    q->depth[i]           = depth;
    q->pixel_idx[i]       = pixel_idx;
    q->beta[i]            = beta;
    q->r_u[i]             = r_u;
    q->r_l[i]             = r_l;
    q->swl[i]             = swl;
    q->specular_bounce[i] = spec_bounce;
    q->prev_intr_ctx[i]   = prev_ctx;
}

PBRT_INLINE void wf_mat_q_push(WfMaterialEvalQueue *q, i32 cap, PbrtMaterialKind kind,
                               const SurfaceInteraction *si, i32 depth, u32 pixel_idx,
                               SampledSpectrum beta, SampledSpectrum r_u,
                               SampledWavelengths swl, Float eta_scale, u8 flags,
                               Vec3f rx_o, Vec3f rx_d, Vec3f ry_o, Vec3f ry_d) {
    if (PBRT_UNLIKELY(q->count >= cap)) return;
    i32 i = q->count++;
    u8 k = (u8)kind;
    q->mat_kind[i]  = k;
    q->flags[i]     = flags;
    q->si[i]        = *si;
    q->depth[i]     = depth;
    q->pixel_idx[i] = pixel_idx;
    q->beta[i]      = beta;
    q->r_u[i]       = r_u;
    q->swl[i]       = swl;
    q->eta_scale[i] = eta_scale;
    ++q->kind_counts[k];
    if (q->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
        q->rx_o[i] = rx_o;
        q->rx_d[i] = rx_d;
        q->ry_o[i] = ry_o;
        q->ry_d[i] = ry_d;
    }
}

PBRT_INLINE void wf_shadow_q_push(WfShadowRayQueue *q, i32 cap, Ray ray, Float t_max, u32 pixel_idx,
                                  SampledSpectrum Ld, SampledSpectrum r_u, SampledSpectrum r_l,
                                  SampledWavelengths swl) {
    if (PBRT_UNLIKELY(q->count >= cap)) return;
    i32 i = q->count++;
    q->ray[i]       = ray;
    q->t_max[i]     = t_max;
    q->pixel_idx[i] = pixel_idx;
    q->Ld[i]        = Ld;
    q->r_u[i]       = r_u;
    q->r_l[i]       = r_l;
    q->swl[i]       = swl;
}

PBRT_INLINE PbrtMaterialKind wf_resolve_material(const PbrtScene *scene, SurfaceInteraction *si) {
    if (PBRT_UNLIKELY(scene->force_diffuse)) {
        i32 mid = pbrt_material_resolve_mix(&scene->materials, &scene->textures,
                                            si->material_id, si, -PBRT_F(1.0));
        si->material_id = mid;
        return pbrt_material_is_transparent(&scene->materials, mid)
               ? PBRT_MAT_NONE
               : PBRT_MAT_DIFFUSE;
    }
    const PbrtMaterial *m = pbrt_mat_store_get(&scene->materials, si->material_id);
    if (PBRT_UNLIKELY(m && m->kind == PBRT_MAT_MIX)) {
        i32 mid = pbrt_material_resolve_mix(&scene->materials, &scene->textures,
                                            si->material_id, si, -PBRT_F(1.0));
        si->material_id = mid;
        m = pbrt_mat_store_get(&scene->materials, mid);
    }
    if (PBRT_UNLIKELY(!m || m->kind == PBRT_MAT_NONE || m->kind == PBRT_MAT_MIX))
        return PBRT_MAT_NONE;
    return m->kind;
}

/* Shared routing for a surface hit (used by both Stage 2 Intersect & Stage 3 Unscattered Medium) */
static void wf_route_surface_hit(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                 WfRayQueue *next_rays, Ray ray, SurfaceInteraction *si,
                                 i32 depth, u32 pixel_idx, SampledSpectrum beta,
                                 SampledSpectrum r_u, SampledSpectrum r_l,
                                 SampledWavelengths swl, Float eta_scale, u8 flags,
                                 PbrtLightSampleCtx prev_ctx,
                                 Vec3f rx_o, Vec3f rx_d, Vec3f ry_o, Vec3f ry_d) {
    const PbrtScene *scene = ctx->scene;
    /* Exact v4 EnqueueWorkAfterIntersection: non-transition surfaces inherit ray.medium_id */
    if (ctx->has_media && si->medium_inside == si->medium_outside) {
        si->medium_inside  = ray.medium_id;
        si->medium_outside = ray.medium_id;
    }
    PbrtMaterialKind mk = wf_resolve_material(scene, si);

    /* Transparent "interface" boundary: skip without incrementing depth! */
    if (mk == PBRT_MAT_NONE) {
        i32 next_med = (v3_dot_normal(ray.d, si->n) > PBRT_F(0.0)) ? si->medium_outside : si->medium_inside;
        Ray cont = pbrt_spawn_ray(si->p, si->p_err, si->n, ray.time, ray.d, next_med);
        wf_ray_q_push(next_rays, st->cap, cont, depth, pixel_idx,
                      beta, r_u, r_l, swl, eta_scale, flags, prev_ctx,
                      rx_o, rx_d, ry_o, ry_d);
        return;
    }

    /* Emitting area light: ALWAYS enqueue even when depth == max_depth (#574)! */
    if (ctx->has_area_lights && si->area_light_id >= 0) {
        wf_area_q_push(&st->area_q, st->cap, si->area_light_id,
                       si->p, si->n, si->wo, si->uv, depth, pixel_idx,
                       beta, r_u, r_l, swl, (u8)(flags & WF_FLAG_SPECULAR), prev_ctx);
    }

    /* Stop bouncing at max_depth (unless GBuffer depth-0 visible surface still needs init) */
    if (depth >= ctx->max_depth && !(depth == 0 && ctx->init_vis_surf))
        return;

    wf_mat_q_push(&st->mat_q, st->cap, mk, si, depth, pixel_idx,
                  beta, r_u, swl, eta_scale, flags,
                  rx_o, rx_d, ry_o, ry_d);
}

/* ============================================================================
 * 6. Stage 1: Generate Camera Rays (Per-Tile Sample Batch)
 * ============================================================================ */

static i32 wf_stage_gen_camera_rays(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                    i32 x0, i32 y0, i32 x1, i32 y1, i32 s0, i32 s1) {
    const PbrtScene *scene = ctx->scene;
    WfRayQueue *cam_q = &st->ray_q[0];
    cam_q->count = 0;

    const SampledSpectrum one = spec_splat(PBRT_F(1.0));
    const PbrtLightSampleCtx empty_ctx = {};
    const Vec3f z3 = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    const PbrtCamera *cam = &scene->camera;
    const bool need_lens = (cam->kind == PBRT_CAM_REALISTIC) ||
                           ((cam->kind == PBRT_CAM_PERSPECTIVE || cam->kind == PBRT_CAM_ORTHOGRAPHIC) &&
                            cam->lens_radius > PBRT_F(0.0));
    const bool need_time = (cam->shutter_open != cam->shutter_close);

    i32 batch_count = 0;
    for (i32 y = y0; y < y1; ++y) {
        for (i32 x = x0; x < x1; ++x) {
            Point2i p_pixel = pt2i(x, y);
            for (i32 s = s0; s < s1; ++s) {
                i32 idx = batch_count++;
                pbrt_sampler_start_pixel(&st->sampler, p_pixel, s, 0);
                if (ctx->sampler_dim_indexed)
                    st->pixels.sampler_state[idx] = wf_sampler_capture_state(&st->sampler);

                Float lu = pbrt_sampler_get_1d(&st->sampler);
                if (ctx->disable_wl_jitter) lu = PBRT_F(0.5);
                SampledWavelengths swl = pbrt_film_sample_wavelengths(&scene->film, lu);

                PbrtCameraSample cs = {};
                if (ctx->disable_pixel_jitter) {
                    cs.p_film = vec2((Float)x + PBRT_F(0.5), (Float)y + PBRT_F(0.5));
                    cs.p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5));
                    cs.time   = PBRT_F(0.5);
                    cs.filter_weight = PBRT_F(1.0);
                } else {
                    Vec2f u_pix = pbrt_sampler_get_pixel_2d(&st->sampler);
                    PbrtFilterSample fs = pbrt_filter_sample(&scene->film.filter, u_pix);
                    cs.p_film = vec2((Float)x + PBRT_F(0.5) + fs.p.x, (Float)y + PBRT_F(0.5) + fs.p.y);
                    cs.filter_weight = fs.weight;
                    if (need_lens || !ctx->sampler_dim_indexed) {
                        cs.p_lens = pbrt_sampler_get_2d(&st->sampler);
                    } else {
                        cs.p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5));
                        st->sampler.dimension += 2;
                    }
                    if (need_time || !ctx->sampler_dim_indexed) {
                        cs.time = pbrt_sampler_get_1d(&st->sampler);
                    } else {
                        cs.time = PBRT_F(0.5);
                        ++st->sampler.dimension;
                    }
                }

                st->pixels.p_pixel[idx]       = p_pixel;
                st->pixels.sample_idx[idx]    = s;
                st->pixels.filter_weight[idx] = cs.filter_weight;
                st->pixels.L[idx]             = spec_zero();
                st->pixels.swl[idx]           = swl;
                if (ctx->init_vis_surf) {
                    memset(&st->pixels.vis_surf[idx], 0, sizeof(PbrtVisibleSurface));
                }

                if (ctx->use_ray_diffs) {
                    RayDiff rd = {};
                    Float w_cam = pbrt_camera_generate_ray_diff(&scene->camera, cs, &swl, &rd);
                    st->pixels.swl[idx] = swl;
                    if (w_cam > PBRT_F(0.0) && cf_isfinite(w_cam)) {
                        st->pixels.cam_weight[idx] = w_cam;
                        if (rd.has_diffs) ray_diff_scale(&rd, ctx->spp_diff_scale);
                        u8 flags = rd.has_diffs ? WF_FLAG_HAS_DIFFS : 0u;
                        wf_ray_q_push(cam_q, st->cap, rd.ray, 0, (u32)idx,
                                      one, one, one, swl, PBRT_F(1.0), flags, empty_ctx,
                                      rd.rx_o, rd.rx_d, rd.ry_o, rd.ry_d);
                    } else {
                        st->pixels.cam_weight[idx] = PBRT_F(0.0);
                    }
                } else {
                    Ray ray = {};
                    Float w_cam = pbrt_camera_generate_ray(&scene->camera, cs, &swl, &ray);
                    st->pixels.swl[idx] = swl;
                    if (w_cam > PBRT_F(0.0) && cf_isfinite(w_cam)) {
                        st->pixels.cam_weight[idx] = w_cam;
                        wf_ray_q_push(cam_q, st->cap, ray, 0, (u32)idx,
                                      one, one, one, swl, PBRT_F(1.0), 0u, empty_ctx,
                                      z3, z3, z3, z3);
                    } else {
                        st->pixels.cam_weight[idx] = PBRT_F(0.0);
                    }
                }
            }
        }
    }

    st->total_rays += cam_q->count;
    st->samples_completed += batch_count;
    return batch_count;
}

/* ============================================================================
 * 7. Stage 2: Closest-Hit Ray Intersection & Direct Queue Routing
 * ============================================================================ */

static void wf_stage_intersect(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                               const WfRayQueue *cur_rays, WfRayQueue *next_rays) {
    const PbrtScene *scene = ctx->scene;
    const i32 n = cur_rays->count;
    const Vec3f z3 = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));

    /* Fast zero-copy path when scene has no participating media */
    if (!ctx->has_media) {
        WfMaterialEvalQueue *mq = &st->mat_q;
        SurfaceInteraction si_fallback;
        for (i32 i = 0; i < n; ++i) {
            Ray ray = cur_rays->ray[i];
            i32 slot = mq->count;
            SurfaceInteraction *si = (slot < st->cap) ? &mq->si[slot] : &si_fallback;
            Float t_hit = PBRT_INF;
            bool hit = pbrt_scene_intersect(scene, ray, PBRT_INF, PBRT_ALPHA_U_HASH, si, &t_hit);

            if (!hit) {
                if (ctx->has_infinite_lights) {
                    u8 flags = cur_rays->flags[i];
                    wf_escaped_q_push(&st->escaped_q, st->cap, ray.o, ray.d, ray.time,
                                      cur_rays->depth[i], cur_rays->pixel_idx[i],
                                      cur_rays->beta[i], cur_rays->r_u[i], cur_rays->r_l[i],
                                      cur_rays->swl[i], (u8)(flags & WF_FLAG_SPECULAR),
                                      cur_rays->prev_intr_ctx[i]);
                }
                continue;
            }

            PbrtMaterialKind mk = wf_resolve_material(scene, si);
            i32 depth = cur_rays->depth[i];
            u32 pidx = cur_rays->pixel_idx[i];
            u8 flags = cur_rays->flags[i];

            if (PBRT_UNLIKELY(mk == PBRT_MAT_NONE)) {
                i32 next_med = (v3_dot_normal(ray.d, si->n) > PBRT_F(0.0)) ? si->medium_outside : si->medium_inside;
                Ray cont = pbrt_spawn_ray(si->p, si->p_err, si->n, ray.time, ray.d, next_med);
                Vec3f rx_o = z3, rx_d = z3, ry_o = z3, ry_d = z3;
                if (cur_rays->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
                    rx_o = cur_rays->rx_o[i]; rx_d = cur_rays->rx_d[i];
                    ry_o = cur_rays->ry_o[i]; ry_d = cur_rays->ry_d[i];
                }
                wf_ray_q_push(next_rays, st->cap, cont, depth, pidx,
                              cur_rays->beta[i], cur_rays->r_u[i], cur_rays->r_l[i],
                              cur_rays->swl[i], cur_rays->eta_scale[i], flags,
                              cur_rays->prev_intr_ctx[i], rx_o, rx_d, ry_o, ry_d);
                continue;
            }

            if (ctx->has_area_lights && si->area_light_id >= 0) {
                wf_area_q_push(&st->area_q, st->cap, si->area_light_id,
                               si->p, si->n, si->wo, si->uv, depth, pidx,
                               cur_rays->beta[i], cur_rays->r_u[i], cur_rays->r_l[i],
                               cur_rays->swl[i], (u8)(flags & WF_FLAG_SPECULAR),
                               cur_rays->prev_intr_ctx[i]);
            }

            if (depth >= ctx->max_depth && !(depth == 0 && ctx->init_vis_surf))
                continue;

            if (PBRT_LIKELY(slot < st->cap)) {
                u8 k = (u8)mk;
                mq->mat_kind[slot]  = k;
                mq->flags[slot]     = flags;
                mq->depth[slot]     = depth;
                mq->pixel_idx[slot] = pidx;
                mq->beta[slot]      = cur_rays->beta[i];
                mq->r_u[slot]       = cur_rays->r_u[i];
                mq->swl[slot]       = cur_rays->swl[i];
                mq->eta_scale[slot] = cur_rays->eta_scale[i];
                if (mq->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
                    mq->rx_o[slot] = cur_rays->rx_o[i];
                    mq->rx_d[slot] = cur_rays->rx_d[i];
                    mq->ry_o[slot] = cur_rays->ry_o[i];
                    mq->ry_d[slot] = cur_rays->ry_d[i];
                }
                ++mq->kind_counts[k];
                mq->count = slot + 1;
            }
        }
        return;
    }

    for (i32 i = 0; i < n; ++i) {
        Ray ray = cur_rays->ray[i];
        SurfaceInteraction si;
        Float t_hit = PBRT_INF;
        bool hit = pbrt_scene_intersect(scene, ray, PBRT_INF, PBRT_ALPHA_U_HASH, &si, &t_hit);

        i32 depth = cur_rays->depth[i];
        u32 pidx = cur_rays->pixel_idx[i];
        SampledSpectrum beta = cur_rays->beta[i];
        SampledSpectrum r_u  = cur_rays->r_u[i];
        SampledSpectrum r_l  = cur_rays->r_l[i];
        SampledWavelengths swl = cur_rays->swl[i];
        Float eta_scale = cur_rays->eta_scale[i];
        u8 flags = cur_rays->flags[i];
        PbrtLightSampleCtx prev_ctx = cur_rays->prev_intr_ctx[i];

        Vec3f rx_o = z3, rx_d = z3, ry_o = z3, ry_d = z3;
        if (cur_rays->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
            rx_o = cur_rays->rx_o[i];
            rx_d = cur_rays->rx_d[i];
            ry_o = cur_rays->ry_o[i];
            ry_d = cur_rays->ry_d[i];
        }

        if (ray.medium_id >= 0) {
            /* #572/#574: preserve depth, prev_intr_ctx, flags, eta_scale, has_hit, si, t_hit */
            WfMediumSampleQueue *mq = &st->med_sample_q;
            if (PBRT_LIKELY(mq->count < st->cap)) {
                i32 mi = mq->count++;
                mq->ray[mi]           = ray;
                mq->depth[mi]         = depth;
                mq->t_hit[mi]         = hit ? t_hit : PBRT_INF;
                mq->has_hit[mi]       = hit ? 1u : 0u;
                mq->flags[mi]         = flags;
                mq->pixel_idx[mi]     = pidx;
                mq->beta[mi]          = beta;
                mq->r_u[mi]           = r_u;
                mq->r_l[mi]           = r_l;
                mq->swl[mi]           = swl;
                mq->eta_scale[mi]     = eta_scale;
                mq->prev_intr_ctx[mi] = prev_ctx;
                if (hit) mq->si[mi] = si;
                if (mq->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
                    mq->rx_o[mi] = rx_o;
                    mq->rx_d[mi] = rx_d;
                    mq->ry_o[mi] = ry_o;
                    mq->ry_d[mi] = ry_d;
                }
            }
            continue;
        }

        if (!hit) {
            if (ctx->has_infinite_lights) {
                wf_escaped_q_push(&st->escaped_q, st->cap, ray.o, ray.d, ray.time,
                                  depth, pidx, beta, r_u, r_l, swl,
                                  (u8)(flags & WF_FLAG_SPECULAR), prev_ctx);
            }
            continue;
        }

        wf_route_surface_hit(ctx, st, next_rays, ray, &si, depth, pidx,
                             beta, r_u, r_l, swl, eta_scale, flags, prev_ctx,
                             rx_o, rx_d, ry_o, ry_d);
    }
}

/* ============================================================================
 * 8. Stage 3: Medium Delta/Ratio Tracking & HG Phase Scattering (#574/#572/#535)
 * ============================================================================ */

typedef struct WfMediumSampleCbCtx {
    SampledSpectrum beta;
    SampledSpectrum r_u;
    SampledSpectrum r_l;
    SampledSpectrum L;
    PbrtRNG        *rng;
    Float             u_mode;
    i32             depth;
    i32             max_depth;
    Vec3f           scatter_p;
    Float             scatter_g;
    bool            scattered;
} WfMediumSampleCbCtx;

PBRT_INLINE i32 wf_sample_medium_mode(Float p_absorb, Float p_scatter, Float p_null, Float u) {
    Float p_as = p_absorb + p_scatter;
    Float up = u * (p_as + p_null);
    if (up < p_absorb) return 0;
    if (up < p_as)     return 1;
    if (p_null > PBRT_F(0.0)) return 2;
    return (p_scatter > PBRT_F(0.0)) ? 1 : 0;
}

static bool wf_medium_sample_cb(Vec3f p, PbrtMediumProps mp,
                                SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                                void *raw) {
    WfMediumSampleCbCtx *cb = (WfMediumSampleCbCtx *)raw;
    if (!spec_any_nonzero(cb->beta) || !spec_any_nonzero(cb->r_u)) {
        cb->beta = spec_zero();
        return false;
    }

    /* #535 guard on hero majorant */
    if (!(sigma_maj[0] > PBRT_F(0.0)) || !(T_maj[0] > PBRT_F(0.0))) {
        cb->beta = spec_zero();
        return false;
    }

    /* Emissive media contribution (exact v4 VolPathIntegrator & Wavefront depth < max_depth) */
    if (cb->depth < cb->max_depth && spec_any_nonzero(mp.Le)) {
        Float pr = sigma_maj[0] * T_maj[0];
        if (pr > PBRT_F(0.0) && cf_isfinite(pr)) {
            SampledSpectrum vpr = spec_splat(pr);
            SampledSpectrum r_e = (cb->r_u * sigma_maj * T_maj) / vpr;
            Float re_avg = spec_avg(r_e);
            if (re_avg > PBRT_F(0.0) && cf_isfinite(re_avg)) {
                SampledSpectrum em = (cb->beta * mp.sigma_a * T_maj * mp.Le) /
                                     spec_splat(pr * re_avg);
                if (spec_is_finite_and_nonzero(em))
                    cb->L = cb->L + em;
            }
        }
    }

    Float inv_maj0  = PBRT_F(1.0) / sigma_maj[0];
    Float p_absorb  = cf_max(PBRT_F(0.0), mp.sigma_a[0] * inv_maj0);
    Float p_scatter = cf_max(PBRT_F(0.0), mp.sigma_s[0] * inv_maj0);
    Float p_null    = cf_max(PBRT_F(0.0), PBRT_F(1.0) - p_absorb - p_scatter);

    i32 mode = wf_sample_medium_mode(p_absorb, p_scatter, p_null, cb->u_mode);
    if (mode == 0) {
        /* Absorption */
        cb->beta = spec_zero();
        return false;
    } else if (mode == 1) {
        /* Real scattering */
        Float pr = T_maj[0] * mp.sigma_s[0];
        if (!(pr > PBRT_F(0.0)) || cf_isinf(pr)) {
            cb->beta = spec_zero();
            return false;
        }
        SampledSpectrum vpr = spec_splat(pr);
        cb->beta      = (cb->beta * T_maj * mp.sigma_s) / vpr;
        cb->r_u       = (cb->r_u  * T_maj * mp.sigma_s) / vpr;
        cb->scattered = true;
        cb->scatter_p = p;
        cb->scatter_g = mp.g;
        return false;
    } else {
        /* Null scattering */
        SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
        Float pr = T_maj[0] * sigma_n[0];
        if (!(pr > PBRT_F(0.0)) || cf_isinf(pr)) {
            cb->beta = spec_zero();
            return false;
        }
        SampledSpectrum vpr = spec_splat(pr);
        cb->beta = (cb->beta * T_maj * sigma_n)   / vpr;
        cb->r_u  = (cb->r_u  * T_maj * sigma_n)   / vpr;
        cb->r_l  = (cb->r_l  * T_maj * sigma_maj) / vpr;
        cb->u_mode = pbrt_rng_float(cb->rng);
        return spec_is_finite_and_nonzero(cb->beta) && spec_is_finite_and_nonzero(cb->r_u);
    }
}

static void wf_stage_sample_medium(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                   WfRayQueue *next_rays) {
    const PbrtScene *scene = ctx->scene;
    WfMediumSampleQueue *mq = &st->med_sample_q;
    WfMediumScatterQueue *scq = &st->med_scatter_q;
    const i32 n = mq->count;
    const Vec3f z3 = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));

    for (i32 i = 0; i < n; ++i) {
        Ray ray = mq->ray[i];
        i32 depth = mq->depth[i];
        Float t_hit = mq->t_hit[i];
        bool has_hit = mq->has_hit[i] != 0u;
        u8 flags = mq->flags[i];
        u32 pidx = mq->pixel_idx[i];
        SampledWavelengths swl = mq->swl[i];
        Float eta_scale = mq->eta_scale[i];
        PbrtLightSampleCtx prev_ctx = mq->prev_intr_ctx[i];

        const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, ray.medium_id);
        SampledSpectrum beta = mq->beta[i];
        SampledSpectrum r_u  = mq->r_u[i];
        SampledSpectrum r_l  = mq->r_l[i];

        if (med) {
            i32 s_idx = st->pixels.sample_idx[pidx];
            PbrtRNG rng = pbrt_rng_make(wf_hash_ray_seed(ray.o, t_hit, s_idx, depth),
                                        wf_hash_dir_seed(ray.d, st->pixels.p_pixel[pidx]));
            Float u_dist = pbrt_rng_float(&rng);

            bool handled_achrom = false;
            if (med->kind == PBRT_MEDIUM_NANOVDB && med->tracking.density != nullptr) {
                Float ru_avg = spec_avg(r_u);
                Float inv_ru_avg = (ru_avg > PBRT_F(0.0) && cf_isfinite(ru_avg))
                                   ? (PBRT_F(1.0) / ru_avg) : PBRT_F(0.0);
                SampledSpectrum L_em = spec_zero();
                Float dt_t = PBRT_F(0.0), dt_rl_scale = PBRT_F(1.0), dt_g = PBRT_F(0.0);
                i32 rc = pbrt_medium_nvdb_delta_track_achrom_acc(
                    med, ray, t_hit, u_dist, &rng,
                    &st->nvdb_acc_d, &st->nvdb_acc_t, &st->bb_cache,
                    &swl, depth < ctx->max_depth, beta, inv_ru_avg, &L_em,
                    &dt_t, &dt_rl_scale, &dt_g);
                if (rc >= 0) {
                    handled_achrom = true;
                    if (spec_is_finite_and_nonzero(L_em))
                        st->pixels.L[pidx] = st->pixels.L[pidx] + L_em;
                    if (rc == 2)
                        continue;
                    if (rc == 1) {
                        if (depth < ctx->max_depth &&
                            spec_is_finite_and_nonzero(beta) &&
                            spec_is_finite_and_nonzero(r_u) &&
                            PBRT_LIKELY(scq->count < st->cap)) {
                            i32 si_idx = scq->count++;
                            scq->p[si_idx]         = ray_at(ray, dt_t);
                            scq->wo[si_idx]        = v3_neg(v3_norm(ray.d));
                            scq->time[si_idx]      = ray.time;
                            scq->g[si_idx]         = dt_g;
                            scq->eta_scale[si_idx] = eta_scale;
                            scq->depth[si_idx]     = depth;
                            scq->medium_id[si_idx] = ray.medium_id;
                            scq->pixel_idx[si_idx] = pidx;
                            scq->beta[si_idx]      = beta;
                            scq->r_u[si_idx]       = r_u;
                            scq->swl[si_idx]       = swl;
                        }
                        continue;
                    }
                    r_l = r_l * spec_splat(dt_rl_scale);
                    if (!spec_is_finite_and_nonzero(beta) || !spec_is_finite_and_nonzero(r_u) ||
                        !cf_isfinite(r_l[0]) || !cf_isfinite(r_l[1]) ||
                        !cf_isfinite(r_l[2]) || !cf_isfinite(r_l[3]))
                        continue;
                }
            }

            if (!handled_achrom) {
                Float u_mode = pbrt_rng_float(&rng);

                WfMediumSampleCbCtx cb = {
                    .beta      = beta,
                    .r_u       = r_u,
                    .r_l       = r_l,
                    .L         = spec_zero(),
                    .rng       = &rng,
                    .u_mode    = u_mode,
                    .depth     = depth,
                    .max_depth = ctx->max_depth,
                    .scatter_p = z3,
                    .scatter_g = PBRT_F(0.0),
                    .scattered = false,
                };

                SampledSpectrum T_rem = pbrt_sample_t_maj(med, ray, t_hit, u_dist, &rng, &swl,
                                                          wf_medium_sample_cb, &cb);

                if (spec_is_finite_and_nonzero(cb.L))
                    st->pixels.L[pidx] = st->pixels.L[pidx] + cb.L;

                if (cb.scattered) {
                    /* Enqueue HG medium scatter if path still below max_depth */
                    if (depth < ctx->max_depth &&
                        spec_is_finite_and_nonzero(cb.beta) &&
                        spec_is_finite_and_nonzero(cb.r_u) &&
                        PBRT_LIKELY(scq->count < st->cap)) {
                        i32 si_idx = scq->count++;
                        scq->p[si_idx]         = cb.scatter_p;
                        scq->wo[si_idx]        = v3_neg(v3_norm(ray.d));
                        scq->time[si_idx]      = ray.time;
                        scq->g[si_idx]         = cb.scatter_g;
                        scq->eta_scale[si_idx] = eta_scale;
                        scq->depth[si_idx]     = depth;
                        scq->medium_id[si_idx] = ray.medium_id;
                        scq->pixel_idx[si_idx] = pidx;
                        scq->beta[si_idx]      = cb.beta;
                        scq->r_u[si_idx]       = cb.r_u;
                        scq->swl[si_idx]       = swl;
                    }
                    continue;
                }

                if (!spec_is_finite_and_nonzero(cb.beta) || !spec_is_finite_and_nonzero(cb.r_u))
                    continue;

                /* #535 guard on post-SampleT_maj T_maj[0] */
                if (!(T_rem[0] > PBRT_F(0.0)) || !cf_isfinite(T_rem[0]))
                    continue;
                SampledSpectrum vt0 = spec_splat(T_rem[0]);
                beta = (cb.beta * T_rem) / vt0;
                r_u  = (cb.r_u  * T_rem) / vt0;
                r_l  = (cb.r_l  * T_rem) / vt0;
                if (!spec_is_finite_and_nonzero(beta) || !spec_is_finite_and_nonzero(r_u))
                    continue;
            }
        }

        /* Unscattered ray survived to infinity or surface hit (#574: emit even at depth==max_depth!) */
        if (!has_hit) {
            if (ctx->has_infinite_lights) {
                wf_escaped_q_push(&st->escaped_q, st->cap, ray.o, ray.d, ray.time,
                                  depth, pidx, beta, r_u, r_l, swl,
                                  (u8)(flags & WF_FLAG_SPECULAR), prev_ctx);
            }
            continue;
        }

        Vec3f rx_o = z3, rx_d = z3, ry_o = z3, ry_d = z3;
        if (mq->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
            rx_o = mq->rx_o[i];
            rx_d = mq->rx_d[i];
            ry_o = mq->ry_o[i];
            ry_d = mq->ry_d[i];
        }
        SurfaceInteraction si = mq->si[i];
        wf_route_surface_hit(ctx, st, next_rays, ray, &si, depth, pidx,
                             beta, r_u, r_l, swl, eta_scale, flags, prev_ctx,
                             rx_o, rx_d, ry_o, ry_d);
    }
    mq->count = 0;

    /* Process MediumScatterQueue: HG phase NEE -> ShadowRayQueue + HG bounce -> next_rays */
    const i32 n_scat = scq->count;
    for (i32 i = 0; i < n_scat; ++i) {
        Vec3f p = scq->p[i];
        Vec3f wo = scq->wo[i];
        Float time = scq->time[i];
        Float g = scq->g[i];
        Float eta_scale = scq->eta_scale[i];
        i32 depth = scq->depth[i];
        i32 med_id = scq->medium_id[i];
        u32 pidx = scq->pixel_idx[i];
        SampledSpectrum beta = scq->beta[i];
        SampledSpectrum r_u  = scq->r_u[i];
        SampledWavelengths swl = scq->swl[i];

        const i32 dim_base = wf_sample_dim_base(depth, ctx->has_subsurface);
        if (ctx->sampler_dim_indexed && dim_base + 7 < 999) {
            wf_sampler_seek_cached(&st->sampler, st->pixels.p_pixel[pidx],
                                   st->pixels.sample_idx[pidx],
                                   st->pixels.sampler_state[pidx], dim_base);
        } else {
            pbrt_sampler_start_pixel(&st->sampler, st->pixels.p_pixel[pidx],
                                     st->pixels.sample_idx[pidx], dim_base);
        }
        WfRaySamples rs;
        rs.direct_uc   = pbrt_sampler_get_1d(&st->sampler);
        rs.direct_u    = pbrt_sampler_get_2d(&st->sampler);
        rs.indirect_uc = pbrt_sampler_get_1d(&st->sampler);
        rs.indirect_u  = pbrt_sampler_get_2d(&st->sampler);
        rs.indirect_rr = pbrt_sampler_get_1d(&st->sampler);

        PbrtLightSampleCtx lctx = pbrt_light_ctx_point(p, time);

        /* Direct lighting (NEE) via Henyey-Greenstein phase function */
        if (scene->n_lights > 0) {
            i32 lid = -1;
            Float light_pmf = PBRT_F(0.0);
            if (pbrt_light_sampler_sample(&scene->light_sampler, lctx, rs.direct_uc, &lid, &light_pmf) &&
                lid >= 0 && light_pmf > PBRT_F(0.0)) {
                const PbrtLight *light = &scene->lights[lid];
                PbrtLightLiSample ls = pbrt_light_sample_li(
                    light, lctx, rs.direct_u, &swl, true,
                    pbrt_tex_eval_alpha, (void *)&scene->textures);
                if (ls.valid && ls.pdf > PBRT_F(0.0) && spec_any_nonzero(ls.L)) {
                    Float ph = pbrt_hg_p(v3_dot(wo, ls.wi), g);
                    if (ph > PBRT_F(0.0) && cf_isfinite(ph)) {
                        Float light_pdf = ls.pdf * light_pmf;
                        Float phase_pdf = ls.is_delta ? PBRT_F(0.0) : ph;
                        SampledSpectrum sh_r_u = r_u * spec_splat(phase_pdf);
                        SampledSpectrum sh_r_l = r_u * spec_splat(light_pdf);
                        SampledSpectrum Ld     = beta * spec_splat(ph) * ls.L;
                        Vec3f pt = (v3_len_sq(ls.n_light) > PBRT_F(0.0))
                                   ? pbrt_offset_ray_origin(ls.p_light, ls.p_light_err,
                                                            ls.n_light, v3_sub(p, ls.p_light))
                                   : ls.p_light;
                        Ray sh_ray = ray_make(p, v3_sub(pt, p), time, med_id);
                        wf_shadow_q_push(&st->shadow_q, st->cap, sh_ray,
                                         PBRT_F(1.0) - WF_SHADOW_EPS, pidx, Ld, sh_r_u, sh_r_l, swl);
                    }
                }
            }
        }

        /* Indirect volume scattering via HG phase function + Russian roulette */
        Float phase_pdf = PBRT_F(0.0);
        Vec3f wi = pbrt_sample_hg(wo, g, rs.indirect_u, &phase_pdf);
        if (!(phase_pdf > PBRT_F(0.0)) || !cf_isfinite(phase_pdf))
            continue;

        SampledSpectrum next_beta = beta; /* exact HG sampling => p / pdf == 1 */
        SampledSpectrum next_r_u  = r_u;
        SampledSpectrum next_r_l  = r_u / spec_splat(phase_pdf);

        Float ru_avg = spec_avg(next_r_u);
        if (!(ru_avg > PBRT_F(0.0)) || !cf_isfinite(ru_avg))
            continue;
        SampledSpectrum rr_beta = (next_beta * spec_splat(eta_scale)) / spec_splat(ru_avg);
        Float max_c = spec_max_comp(rr_beta);
        if (max_c < PBRT_F(1.0) && depth >= 1) {
            Float q_rr = cf_max(PBRT_F(0.0), PBRT_F(1.0) - max_c);
            if (rs.indirect_rr < q_rr)
                continue;
            next_beta = next_beta / spec_splat(PBRT_F(1.0) - q_rr);
        }

        Ray scat_ray = ray_make(p, wi, time, med_id);
        wf_ray_q_push(next_rays, st->cap, scat_ray, depth + 1, pidx,
                      next_beta, next_r_u, next_r_l, swl, eta_scale,
                      WF_FLAG_ANY_NON_SPEC, lctx, z3, z3, z3, z3);
    }
    scq->count = 0;
}

/* ============================================================================
 * 9. Stage 4: Escaped Rays (Infinite Lights with #557-Safe MIS)
 * ============================================================================ */

static void wf_stage_escaped_rays(const WfRenderCtx *ctx, PbrtTileWavefrontState *st) {
    const PbrtScene *scene = ctx->scene;
    WfEscapedRayQueue *eq = &st->escaped_q;
    const i32 n = eq->count;
    const i32 n_inf = scene->n_infinite_lights;

    for (i32 i = 0; i < n; ++i) {
        Vec3f ro = eq->ray_o[i];
        Vec3f rd = eq->ray_d[i];
        Ray r = ray_make(ro, rd, eq->ray_time[i], -1);
        i32 depth = eq->depth[i];
        u32 pidx = eq->pixel_idx[i];
        SampledSpectrum beta = eq->beta[i];
        SampledSpectrum r_u  = eq->r_u[i];
        SampledSpectrum r_l  = eq->r_l[i];
        SampledWavelengths swl = eq->swl[i];
        bool no_mis = (depth == 0 || eq->specular_bounce[i] != 0u);
        PbrtLightSampleCtx prev_ctx = eq->prev_intr_ctx[i];

        SampledSpectrum L_acc = spec_zero();
        for (i32 k = 0; k < n_inf; ++k) {
            i32 lid = scene->infinite_lights[k];
            const PbrtLight *light = &scene->lights[lid];
            SampledSpectrum Le = pbrt_light_le(light, r, &swl);
            if (!spec_any_nonzero(Le)) continue;

            if (no_mis) {
                Float ru_avg = spec_avg(r_u);
                if (ru_avg > PBRT_F(0.0) && cf_isfinite(ru_avg))
                    L_acc = L_acc + (beta * Le) / spec_splat(ru_avg);
            } else {
                /* #557-safe local r_l_light: NEVER mutate r_l across multiple infinite lights! */
                Float pmf    = pbrt_light_sampler_pmf(&scene->light_sampler, prev_ctx, lid);
                Float pdf_li = pbrt_light_pdf_li(light, prev_ctx, rd, true);
                SampledSpectrum r_l_light = r_l * spec_splat(pmf * pdf_li);
                Float denom = spec_avg(r_u + r_l_light);
                if (denom > PBRT_F(0.0) && cf_isfinite(denom))
                    L_acc = L_acc + (beta * Le) / spec_splat(denom);
            }
        }

        if (spec_is_finite_and_nonzero(L_acc))
            st->pixels.L[pidx] = st->pixels.L[pidx] + L_acc;
    }
    eq->count = 0;
}

/* ============================================================================
 * 10. Stage 5: Hit Area Lights (Direct & MIS Emission)
 * ============================================================================ */

static void wf_stage_hit_area_lights(const WfRenderCtx *ctx, PbrtTileWavefrontState *st) {
    const PbrtScene *scene = ctx->scene;
    WfHitAreaLightQueue *aq = &st->area_q;
    const i32 n = aq->count;

    for (i32 i = 0; i < n; ++i) {
        i32 lid = aq->area_light_id[i];
        if (lid < 0 || lid >= scene->n_lights) continue;
        const PbrtLight *light = &scene->lights[lid];
        SampledWavelengths swl = aq->swl[i];
        Vec3f wo = aq->wo[i];

        SampledSpectrum Le = pbrt_light_l_area(
            light, aq->p[i], aq->n[i], aq->uv[i], wo, &swl,
            pbrt_tex_eval_alpha, (void *)&scene->textures);
        if (!spec_any_nonzero(Le)) continue;

        i32 depth = aq->depth[i];
        u32 pidx = aq->pixel_idx[i];
        SampledSpectrum beta = aq->beta[i];
        SampledSpectrum r_u  = aq->r_u[i];
        SampledSpectrum L = spec_zero();

        if (depth == 0 || aq->specular_bounce[i] != 0u) {
            Float ru_avg = spec_avg(r_u);
            if (ru_avg > PBRT_F(0.0) && cf_isfinite(ru_avg))
                L = (beta * Le) / spec_splat(ru_avg);
        } else {
            Vec3f wi = v3_neg(wo);
            PbrtLightSampleCtx prev_ctx = aq->prev_intr_ctx[i];
            Float pmf    = pbrt_light_sampler_pmf(&scene->light_sampler, prev_ctx, lid);
            Float pdf_li = pbrt_light_pdf_li(light, prev_ctx, wi, true);
            SampledSpectrum r_l_light = aq->r_l[i] * spec_splat(pmf * pdf_li);
            Float denom = spec_avg(r_u + r_l_light);
            if (denom > PBRT_F(0.0) && cf_isfinite(denom))
                L = (beta * Le) / spec_splat(denom);
        }

        if (spec_is_finite_and_nonzero(L))
            st->pixels.L[pidx] = st->pixels.L[pidx] + L;
    }
    aq->count = 0;
}

/* ============================================================================
 * 11. Stage 6: Material Evaluation Bucketed by PbrtMaterialKind
 * ============================================================================ */

static SampledSpectrum wf_bsdf_albedo_for_gbuffer(const PbrtBSDF *bsdf, Vec3f wo) {
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_DIFFUSE)
        return bsdf->bxdf.diffuse.R;
    if (bsdf->bxdf.kind == PBRT_BXDF_KIND_DIFFUSE_TRANS)
        return bsdf->bxdf.diffuse_trans.R + bsdf->bxdf.diffuse_trans.T;

    static const Float uc_rho[16] = {
        PBRT_F(0.75741637), PBRT_F(0.37870818), PBRT_F(0.7083487),  PBRT_F(0.18935409),
        PBRT_F(0.9149363),  PBRT_F(0.35417435), PBRT_F(0.5990858),  PBRT_F(0.09467703),
        PBRT_F(0.8578725),  PBRT_F(0.45746812), PBRT_F(0.686759),   PBRT_F(0.17708716),
        PBRT_F(0.9674518),  PBRT_F(0.2995429),  PBRT_F(0.5083201),  PBRT_F(0.047338516)
    };
    static const Vec2f u_rho[16] = {
        { PBRT_F(0.855985), PBRT_F(0.570367) }, { PBRT_F(0.381823), PBRT_F(0.851844) },
        { PBRT_F(0.285328), PBRT_F(0.764262) }, { PBRT_F(0.733380), PBRT_F(0.114073) },
        { PBRT_F(0.542663), PBRT_F(0.344465) }, { PBRT_F(0.127274), PBRT_F(0.414848) },
        { PBRT_F(0.964700), PBRT_F(0.947162) }, { PBRT_F(0.594089), PBRT_F(0.643463) },
        { PBRT_F(0.095109), PBRT_F(0.170369) }, { PBRT_F(0.825444), PBRT_F(0.263359) },
        { PBRT_F(0.429467), PBRT_F(0.454469) }, { PBRT_F(0.244460), PBRT_F(0.816459) },
        { PBRT_F(0.756135), PBRT_F(0.731258) }, { PBRT_F(0.516165), PBRT_F(0.152852) },
        { PBRT_F(0.180888), PBRT_F(0.214174) }, { PBRT_F(0.898579), PBRT_F(0.503897) }
    };
    return pbrt_bsdf_rho(bsdf, wo, uc_rho, u_rho, 16);
}

static void wf_eval_material_bucket(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                    WfRayQueue *next_rays, u32 beg, u32 end) {
    const PbrtScene *scene = ctx->scene;
    WfMaterialEvalQueue *mq = &st->mat_q;
    const Vec3f z3 = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));

    for (u32 ord = beg; ord < end; ++ord) {
        i32 i = (i32)mq->order[ord];
        SurfaceInteraction *si = &mq->si[i];
        i32 depth = mq->depth[i];
        u32 pidx = mq->pixel_idx[i];
        SampledSpectrum beta = mq->beta[i];
        SampledSpectrum r_u  = mq->r_u[i];
        SampledWavelengths swl = mq->swl[i];
        Float eta_scale = mq->eta_scale[i];
        u8 flags = mq->flags[i];
        bool any_non_spec = (flags & WF_FLAG_ANY_NON_SPEC) != 0u;

        /* 1. Texture & GBuffer differentials (only when needed) */
        bool need_diffs = !ctx->disable_tex_filter &&
                          ((ctx->init_vis_surf && depth == 0) ||
                           (si->material_id >= 0 &&
                            si->material_id < scene->materials.n_materials &&
                            ctx->mat_needs_diffs[si->material_id] != 0u));
        if (need_diffs) {
            if (mq->rx_o && (flags & WF_FLAG_HAS_DIFFS)) {
                RayDiff rd = {
                    .ray       = ray_make(si->p, v3_neg(si->wo), si->time, -1),
                    .has_diffs = true,
                    .rx_o      = mq->rx_o[i],
                    .rx_d      = mq->rx_d[i],
                    .ry_o      = mq->ry_o[i],
                    .ry_d      = mq->ry_d[i],
                };
                pbrt_si_compute_differentials(si, &rd, &scene->camera, ctx->spp);
            } else {
                pbrt_si_compute_differentials(si, nullptr, &scene->camera, ctx->spp);
            }
        }

        /* 2. Evaluate concrete BSDF (defers TabulatedBSSRDF eval until transmission occurs) */
        PbrtBSDF bsdf;
        bool has_bssrdf = false;
        if (!pbrt_scene_eval_bsdf(scene, si, &swl, true, -PBRT_F(1.0), &bsdf, nullptr, &has_bssrdf))
            continue;
        if (swl.secondary_terminated)
            st->pixels.swl[pidx] = swl;

        /* 3. GBuffer VisibleSurface at depth 0 (or first non-specular bounce if unset) */
        if (ctx->init_vis_surf && depth == 0 && !st->pixels.vis_surf[pidx].set) {
            SampledSpectrum albedo = wf_bsdf_albedo_for_gbuffer(&bsdf, si->wo);
            st->pixels.vis_surf[pidx] = pbrt_visible_surface_from_si(si, albedo);
        }

        if (depth >= ctx->max_depth)
            continue;

        /* 4. BSDF Regularization */
        if (ctx->regularize && any_non_spec)
            pbrt_bsdf_regularize(&bsdf);

        const i32 dim_base = wf_sample_dim_base(depth, ctx->has_subsurface);
        const bool fast_sampler = ctx->sampler_dim_indexed && (dim_base + 7 < 999);
        const Point2i p_pix = st->pixels.p_pixel[pidx];
        const i32 s_idx = st->pixels.sample_idx[pidx];

        WfRaySamples rs = {};
        Float indir_uc = PBRT_F(0.5);
        Vec2f indir_u;
        if (fast_sampler) {
            u64 s_state = st->pixels.sampler_state[pidx];
            bool needs_uc = (bsdf.bxdf.kind != PBRT_BXDF_KIND_DIFFUSE &&
                             bsdf.bxdf.kind != PBRT_BXDF_KIND_CONDUCTOR &&
                             bsdf.bxdf.kind != PBRT_BXDF_KIND_MEASURED &&
                             bsdf.bxdf.kind != PBRT_BXDF_KIND_NORMALIZED_FRESNEL);
            if (needs_uc) {
                wf_sampler_seek_cached(&st->sampler, p_pix, s_idx, s_state, dim_base + 3);
                indir_uc = pbrt_sampler_get_1d(&st->sampler);
            } else {
                wf_sampler_seek_cached(&st->sampler, p_pix, s_idx, s_state, dim_base + 4);
            }
            indir_u = pbrt_sampler_get_2d(&st->sampler);
        } else {
            rs = wf_gen_ray_samples(&st->sampler, p_pix, s_idx, depth, ctx->has_subsurface);
            indir_uc = rs.indirect_uc;
            indir_u  = rs.indirect_u;
        }

        Vec3f wo = si->wo;
        Vec3f ns = si->shading.n;

        /* 5. Sample BSDF bounce -> next_rays or SubsurfaceScatterQueue */
        BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo, indir_uc, indir_u,
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
        if (swl.secondary_terminated)
            st->pixels.swl[pidx] = swl;

        if (bs.valid && bs.pdf > PBRT_F(0.0) && cf_isfinite(bs.pdf) && spec_any_nonzero(bs.f)) {
            Float abs_cos = v3_abs_dot_normal(bs.wi, ns);
            SampledSpectrum next_beta = (beta * bs.f * spec_splat(abs_cos)) / spec_splat(bs.pdf);
            SampledSpectrum next_r_u  = r_u;
            Float pdf_mis = bs.pdf_is_proportional
                          ? pbrt_bsdf_pdf(&bsdf, wo, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL)
                          : bs.pdf;
            SampledSpectrum next_r_l = (pdf_mis > PBRT_F(0.0) && cf_isfinite(pdf_mis))
                                       ? (next_r_u / spec_splat(pdf_mis))
                                       : spec_zero();

            Float next_eta = eta_scale;
            if (bxdf_is_transmissive(bs.flags))
                next_eta *= bs.eta * bs.eta;

            /* Russian roulette (depth >= 1 matches v4 VolPath & Wavefront) */
            Float ru_avg = spec_avg(next_r_u);
            if (ru_avg > PBRT_F(0.0) && cf_isfinite(ru_avg) && spec_is_finite_and_nonzero(next_beta)) {
                SampledSpectrum rr_beta = (next_beta * spec_splat(next_eta)) / spec_splat(ru_avg);
                Float max_c = spec_max_comp(rr_beta);
                if (max_c < PBRT_F(1.0) && depth >= 1) {
                    Float q_rr = cf_max(PBRT_F(0.0), PBRT_F(1.0) - max_c);
                    Float rr_u = fast_sampler ? pbrt_sampler_get_1d(&st->sampler) : rs.indirect_rr;
                    if (rr_u < q_rr)
                        next_beta = spec_zero();
                    else
                        next_beta = next_beta / spec_splat(PBRT_F(1.0) - q_rr);
                }
            } else {
                next_beta = spec_zero();
            }

            if (spec_is_finite_and_nonzero(next_beta)) {
                if (ctx->has_subsurface && has_bssrdf && bxdf_is_transmissive(bs.flags)) {
                    TabulatedBSSRDF bssrdf;
                    if (pbrt_material_get_bssrdf(&scene->materials, &scene->textures,
                                                 si->material_id, si, &swl, &bssrdf)) {
                        WfSubsurfaceScatterQueue *ssq = &st->sss_q;
                        if (PBRT_LIKELY(ssq->count < st->cap)) {
                            i32 ssi = ssq->count++;
                            ssq->material_id[ssi]    = si->material_id;
                            ssq->bssrdf[ssi]         = bssrdf;
                            ssq->swl[ssi]            = swl;
                            ssq->beta[ssi]           = next_beta;
                            ssq->r_u[ssi]            = next_r_u;
                            ssq->medium_inside[ssi]  = si->medium_inside;
                            ssq->medium_outside[ssi] = si->medium_outside;
                            ssq->time[ssi]           = si->time;
                            ssq->depth[ssi]          = depth;
                            ssq->eta_scale[ssi]      = next_eta;
                            ssq->pixel_idx[ssi]      = pidx;
                        }
                    }
                } else {
                    i32 next_med = ctx->has_media
                                   ? ((v3_dot_normal(bs.wi, si->n) > PBRT_F(0.0)) ? si->medium_outside : si->medium_inside)
                                   : -1;
                    Ray next_ray = pbrt_spawn_ray(si->p, si->p_err, si->n, si->time, bs.wi, next_med);
                    u8 next_flags = (bxdf_is_specular(bs.flags) ? WF_FLAG_SPECULAR : 0u) |
                                    ((!bxdf_is_specular(bs.flags) || any_non_spec) ? WF_FLAG_ANY_NON_SPEC : 0u);
                    PbrtLightSampleCtx next_ctx = pbrt_light_ctx_from_si(si);
                    wf_ray_q_push(next_rays, st->cap, next_ray, depth + 1, pidx,
                                  next_beta, next_r_u, next_r_l, swl, next_eta,
                                  next_flags, next_ctx, z3, z3, z3, z3);
                }
            }
        }

        /* 6. Next Event Estimation (NEE, allow_incomplete_pdf = true) -> ShadowRayQueue */
        u32 bsdf_flags = pbrt_bsdf_flags(&bsdf);
        if (scene->n_lights > 0 && bxdf_is_non_specular(bsdf_flags)) {
            Float direct_uc;
            Vec2f direct_u;
            if (fast_sampler) {
                st->sampler.dimension = dim_base;
                direct_uc = pbrt_sampler_get_1d(&st->sampler);
                direct_u  = pbrt_sampler_get_2d(&st->sampler);
            } else {
                direct_uc = rs.direct_uc;
                direct_u  = rs.direct_u;
            }

            PbrtLightSampleCtx lctx = pbrt_light_ctx_from_si(si);
            if (bxdf_is_reflective(bsdf_flags) && !bxdf_is_transmissive(bsdf_flags))
                lctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, wo);
            else if (bxdf_is_transmissive(bsdf_flags) && !bxdf_is_reflective(bsdf_flags))
                lctx.p = pbrt_offset_ray_origin(si->p, si->p_err, si->n, v3_neg(wo));

            i32 lid = -1;
            Float light_pmf = PBRT_F(0.0);
            if (!pbrt_light_sampler_sample(&scene->light_sampler, lctx, direct_uc, &lid, &light_pmf) ||
                lid < 0 || !(light_pmf > PBRT_F(0.0)))
                continue;

            const PbrtLight *light = &scene->lights[lid];
            PbrtLightLiSample ls = pbrt_light_sample_li(
                light, lctx, direct_u, &swl, true,
                pbrt_tex_eval_alpha, (void *)&scene->textures);
            if (!ls.valid || !(ls.pdf > PBRT_F(0.0)) || !spec_any_nonzero(ls.L))
                continue;

            Vec3f wi = ls.wi;
            Float bsdf_pdf = PBRT_F(0.0);
            SampledSpectrum f = ls.is_delta
                                ? pbrt_bsdf_f(&bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE)
                                : pbrt_bsdf_f_and_pdf(&bsdf, wo, wi, PBRT_TRANSPORT_RADIANCE,
                                                      PBRT_RT_ALL, &bsdf_pdf);
            if (!spec_any_nonzero(f))
                continue;

            Float abs_cos = v3_abs_dot_normal(wi, ns);
            SampledSpectrum ld_beta = beta * f * spec_splat(abs_cos);
            Float light_pdf = ls.pdf * light_pmf;
            SampledSpectrum sh_r_u = r_u * spec_splat(bsdf_pdf);
            SampledSpectrum sh_r_l = r_u * spec_splat(light_pdf);
            SampledSpectrum Ld     = ld_beta * ls.L;

            i32 sh_med = ctx->has_media
                         ? ((v3_dot_normal(wi, si->n) > PBRT_F(0.0)) ? si->medium_outside : si->medium_inside)
                         : -1;
            Ray sh_ray = pbrt_spawn_ray_to(si->p, si->p_err, si->n, si->time,
                                           ls.p_light, ls.p_light_err, ls.n_light, sh_med);
            wf_shadow_q_push(&st->shadow_q, st->cap, sh_ray, PBRT_F(1.0) - WF_SHADOW_EPS,
                             pidx, Ld, sh_r_u, sh_r_l, swl);
        }
    }
}

static void wf_stage_eval_materials(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                    WfRayQueue *next_rays) {
    WfMaterialEvalQueue *mq = &st->mat_q;
    const i32 n = mq->count;
    if (n == 0) return;

    /* Counting-sort MaterialEvalQueue by PbrtMaterialKind for coherent icache & branch prediction */
    u32 offsets[WF_MAT_KIND_COUNT + 1];
    u32 cursor[WF_MAT_KIND_COUNT];
    u32 running = 0;
    for (i32 k = 0; k < WF_MAT_KIND_COUNT; ++k) {
        offsets[k] = running;
        cursor[k]  = running;
        running   += mq->kind_counts[k];
        mq->kind_counts[k] = 0;
    }
    offsets[WF_MAT_KIND_COUNT] = running;

    for (i32 i = 0; i < n; ++i) {
        u8 k = mq->mat_kind[i];
        mq->order[cursor[k]++] = (u16)i;
    }

    for (i32 k = 1; k < WF_MAT_KIND_COUNT; ++k) {
        u32 beg = offsets[k];
        u32 end = offsets[k + 1];
        if (beg < end)
            wf_eval_material_bucket(ctx, st, next_rays, beg, end);
    }

    mq->count = 0;
}

/* ============================================================================
 * 12. Stage 7: Shadow Rays (Fast Opaque BVH or Volumetric Ratio-Tracking MIS)
 * ============================================================================ */

typedef struct WfShadowTrCbCtx {
    SampledSpectrum T_ray;
    SampledSpectrum tr_r_u;
    SampledSpectrum tr_r_l;
    PbrtRNG        *rng;
} WfShadowTrCbCtx;

static bool wf_shadow_tr_cb(Vec3f p, PbrtMediumProps mp,
                            SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                            void *raw) {
    (void)p;
    WfShadowTrCbCtx *cb = (WfShadowTrCbCtx *)raw;
    /* #535 guard */
    Float pr = T_maj[0] * sigma_maj[0];
    if (!(pr > PBRT_F(0.0)) || cf_isinf(pr)) {
        cb->T_ray = spec_zero();
        return false;
    }

    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    SampledSpectrum vpr = spec_splat(pr);
    cb->T_ray  = (cb->T_ray  * T_maj * sigma_n)   / vpr;
    cb->tr_r_l = (cb->tr_r_l * T_maj * sigma_maj) / vpr;
    cb->tr_r_u = (cb->tr_r_u * T_maj * sigma_n)   / vpr;

    Float denom = spec_avg(cb->tr_r_l + cb->tr_r_u);
    if (!(denom > PBRT_F(0.0)) || !spec_is_finite_and_nonzero(cb->T_ray)) {
        cb->T_ray = spec_zero();
        return false;
    }

    SampledSpectrum tr_est = cb->T_ray / spec_splat(denom);
    if (spec_max_comp(tr_est) < PBRT_F(0.05)) {
        constexpr Float q_rr = PBRT_F(0.75);
        if (pbrt_rng_float(cb->rng) < q_rr) {
            cb->T_ray = spec_zero();
            return false;
        }
        cb->T_ray = cb->T_ray / spec_splat(PBRT_F(1.0) - q_rr);
    }
    return spec_any_nonzero(cb->T_ray);
}

static void wf_stage_trace_shadows(const WfRenderCtx *ctx, PbrtTileWavefrontState *st) {
    const PbrtScene *scene = ctx->scene;
    WfShadowRayQueue *sq = &st->shadow_q;
    const i32 n = sq->count;
    if (n == 0) return;

    st->total_rays += n;

    /* Fast path: no participating media and no transparent "interface" surfaces in scene */
    if (!ctx->has_media && !ctx->has_interface) {
        for (i32 i = 0; i < n; ++i) {
            Ray ray = sq->ray[i];
            bool occluded = (v3_len_sq(ray.d) > PBRT_F(0.0)) &&
                            pbrt_scene_intersect_p(scene, ray, sq->t_max[i], PBRT_ALPHA_U_HASH);
            if (!occluded) {
                Float denom = spec_avg(sq->r_u[i] + sq->r_l[i]);
                if (denom > PBRT_F(0.0) && cf_isfinite(denom)) {
                    SampledSpectrum contrib = sq->Ld[i] / spec_splat(denom);
                    if (spec_is_finite_and_nonzero(contrib)) {
                        u32 pidx = sq->pixel_idx[i];
                        st->pixels.L[pidx] = st->pixels.L[pidx] + contrib;
                    }
                }
            }
        }
        sq->count = 0;
        return;
    }

    /* Full volumetric transmittance + transparent interface skipping path */
    for (i32 i = 0; i < n; ++i) {
        Ray ray = sq->ray[i];
        Float t_max = sq->t_max[i];
        u32 pidx = sq->pixel_idx[i];

        /* Per-ray fast path when ray is in vacuum and scene has no transparent interfaces */
        if (ray.medium_id < 0 && !ctx->has_interface) {
            bool occluded = (v3_len_sq(ray.d) > PBRT_F(0.0)) &&
                            pbrt_scene_intersect_p(scene, ray, t_max, PBRT_ALPHA_U_HASH);
            if (!occluded) {
                Float denom = spec_avg(sq->r_u[i] + sq->r_l[i]);
                if (denom > PBRT_F(0.0) && cf_isfinite(denom)) {
                    SampledSpectrum contrib = sq->Ld[i] / spec_splat(denom);
                    if (spec_is_finite_and_nonzero(contrib))
                        st->pixels.L[pidx] = st->pixels.L[pidx] + contrib;
                }
            }
            continue;
        }

        SampledWavelengths swl = sq->swl[i];
        Vec3f p_target = ray_at(ray, PBRT_F(1.0));
        Vec3f orig_dir = ray.d;

        i32 s_idx = st->pixels.sample_idx[pidx];
        PbrtRNG rng = pbrt_rng_make(wf_hash_ray_seed(ray.o, t_max, s_idx, 991),
                                    wf_hash_dir_seed(ray.d, st->pixels.p_pixel[pidx]));

        SampledSpectrum T_ray  = spec_splat(PBRT_F(1.0));
        SampledSpectrum tr_r_u = spec_splat(PBRT_F(1.0));
        SampledSpectrum tr_r_l = spec_splat(PBRT_F(1.0));

        for (;;) {
            Float d2 = v3_len_sq(ray.d);
            if (!(d2 > PBRT_F(0.0)) || !cf_isfinite(d2)) break;

            SurfaceInteraction si;
            Float t_hit = t_max;
            bool hit = pbrt_scene_intersect(scene, ray, t_max, PBRT_ALPHA_U_HASH, &si, &t_hit);

            if (hit) {
                PbrtMaterialKind mk = wf_resolve_material(scene, &si);
                if (mk != PBRT_MAT_NONE) {
                    T_ray = spec_zero();
                    break;
                }
            }

            if (ray.medium_id >= 0) {
                const PbrtMedium *med = pbrt_medium_store_get_const(&scene->media, ray.medium_id);
                if (med) {
                    Float t_end = hit ? t_hit : t_max;
                    bool handled_achrom = false;
                    if (med->kind == PBRT_MEDIUM_NANOVDB && med->tracking.density != nullptr) {
                        handled_achrom = pbrt_medium_nvdb_ratio_track_achrom_acc(
                            med, ray, t_end, &rng, &st->nvdb_acc_d,
                            &T_ray, &tr_r_l, &tr_r_u);
                        if (handled_achrom && !spec_is_finite_and_nonzero(T_ray)) {
                            T_ray = spec_zero();
                            break;
                        }
                    }
                    if (!handled_achrom) {
                        WfShadowTrCbCtx cb = { T_ray, tr_r_u, tr_r_l, &rng };
                        Float u0 = pbrt_rng_float(&rng);
                        SampledSpectrum T_rem = pbrt_sample_t_maj(med, ray, t_end, u0, &rng, &swl,
                                                                  wf_shadow_tr_cb, &cb);
                        if (!(T_rem[0] > PBRT_F(0.0)) || !cf_isfinite(T_rem[0]) ||
                            !spec_is_finite_and_nonzero(cb.T_ray)) {
                            T_ray = spec_zero();
                            break;
                        }
                        SampledSpectrum vt0 = spec_splat(T_rem[0]);
                        T_ray  = (cb.T_ray  * T_rem) / vt0;
                        tr_r_l = (cb.tr_r_l * T_rem) / vt0;
                        tr_r_u = (cb.tr_r_u * T_rem) / vt0;
                    }
                }
            }

            if (!hit || !spec_any_nonzero(T_ray))
                break;

            /* Cross transparent interface toward p_target (preserve ray.medium_id if non-transition) */
            i32 next_med = (si.medium_inside != si.medium_outside)
                           ? ((v3_dot_normal(ray.d, si.n) > PBRT_F(0.0)) ? si.medium_outside : si.medium_inside)
                           : ray.medium_id;
            Vec3f next_o = pbrt_offset_ray_origin(si.p, si.p_err, si.n, ray.d);
            Vec3f next_d = v3_sub(p_target, next_o);
            if (v3_dot(next_d, orig_dir) <= PBRT_F(0.0))
                break;
            ray = ray_make(next_o, next_d, ray.time, next_med);
            t_max = PBRT_F(1.0) - WF_SHADOW_EPS;
        }

        if (spec_is_finite_and_nonzero(T_ray)) {
            Float mis_denom = spec_avg(sq->r_u[i] * tr_r_u + sq->r_l[i] * tr_r_l);
            if (mis_denom > PBRT_F(0.0) && cf_isfinite(mis_denom)) {
                SampledSpectrum contrib = (sq->Ld[i] * T_ray) / spec_splat(mis_denom);
                if (spec_is_finite_and_nonzero(contrib))
                    st->pixels.L[pidx] = st->pixels.L[pidx] + contrib;
            }
        }
    }

    sq->count = 0;
}

/* ============================================================================
 * 13. Stage 8: Subsurface Scattering (100x64 TabulatedBSSRDF + Hero r_u MIS)
 * ============================================================================ */

static void wf_stage_subsurface(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                WfRayQueue *next_rays) {
    const PbrtScene *scene = ctx->scene;
    WfSubsurfaceScatterQueue *ssq = &st->sss_q;
    const i32 n = ssq->count;
    if (n == 0) return;

    const Vec3f z3 = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    st->total_rays += n;

    for (i32 i = 0; i < n; ++i) {
        i32 mat_id = ssq->material_id[i];
        TabulatedBSSRDF bssrdf = ssq->bssrdf[i];
        SampledWavelengths swl = ssq->swl[i];
        SampledSpectrum beta = ssq->beta[i];
        SampledSpectrum r_u  = ssq->r_u[i];
        i32 med_in  = ssq->medium_inside[i];
        i32 med_out = ssq->medium_outside[i];
        Float time = ssq->time[i];
        i32 depth = ssq->depth[i];
        Float eta_scale = ssq->eta_scale[i];
        u32 pidx = ssq->pixel_idx[i];

        WfSssSamples ss = wf_gen_sss_samples(&st->sampler, st->pixels.p_pixel[pidx],
                                             st->pixels.sample_idx[pidx], depth);

        BSSRDFSample bsp = {};
        if (!pbrt_scene_sample_bssrdf_sp(scene, mat_id, &bssrdf, time, ss.probe_uc, ss.probe_u, nullptr, &bsp))
            continue;
        if (!bsp.valid || !(bsp.pdf[0] > PBRT_F(0.0)) || !cf_isfinite(bsp.pdf[0]) ||
            !spec_any_nonzero(bsp.Sp))
            continue;

        /* The reservoir PDF is part of the path weight, not the spectral ratio. */
        SampledSpectrum vpdf0 = spec_splat(bsp.pdf[0]);
        SampledSpectrum betap = (beta * bsp.Sp) / spec_splat(bsp.reservoir_pdf * bsp.pdf[0]);
        SampledSpectrum r_u_e = (r_u  * bsp.pdf) / vpdf0;
        if (!spec_is_finite_and_nonzero(betap) || !spec_is_finite_and_nonzero(r_u_e))
            continue;

        /* Build exit NormalizedFresnel BSDF Sw at probe hit */
        Vec3f ns = bsp.hit.ns;
        if (!(v3_len_sq(ns) > PBRT_F(0.0)) || !cf_isfinite(v3_len_sq(ns)))
            ns = bsp.hit.n;
        Frame exit_frame = frame_from_shading(bsp.hit.dpdus, ns);
        PbrtBSDF sw_bsdf = pbrt_bsdf_init(exit_frame, bsp.Sw);
        Vec3f exit_wo = ns;

        PbrtLightSampleCtx exit_ctx = pbrt_light_ctx_surface(
            bsp.hit.p, bsp.hit.p_err, bsp.hit.n, ns, time);

        /* 1. Exit Direct Lighting (NEE) -> ShadowRayQueue */
        if (scene->n_lights > 0 && bxdf_is_non_specular(pbrt_bsdf_flags(&sw_bsdf))) {
            i32 lid = -1;
            Float light_pmf = PBRT_F(0.0);
            if (pbrt_light_sampler_sample(&scene->light_sampler, exit_ctx, ss.direct_uc,
                                          &lid, &light_pmf) &&
                lid >= 0 && light_pmf > PBRT_F(0.0)) {
                const PbrtLight *light = &scene->lights[lid];
                PbrtLightLiSample ls = pbrt_light_sample_li(
                    light, exit_ctx, ss.direct_u, &swl, true,
                    pbrt_tex_eval_alpha, (void *)&scene->textures);
                if (ls.valid && ls.pdf > PBRT_F(0.0) && spec_any_nonzero(ls.L)) {
                    Vec3f wi = ls.wi;
                    Float bsdf_pdf = PBRT_F(0.0);
                    SampledSpectrum f = ls.is_delta
                                        ? pbrt_bsdf_f(&sw_bsdf, exit_wo, wi, PBRT_TRANSPORT_RADIANCE)
                                        : pbrt_bsdf_f_and_pdf(&sw_bsdf, exit_wo, wi,
                                                              PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL,
                                                              &bsdf_pdf);
                    if (spec_any_nonzero(f)) {
                        Float abs_cos = v3_abs_dot_normal(wi, ns);
                        Float light_pdf = ls.pdf * light_pmf;
                        SampledSpectrum sh_r_u = r_u_e * spec_splat(bsdf_pdf);
                        SampledSpectrum sh_r_l = r_u_e * spec_splat(light_pdf);
                        SampledSpectrum Ld     = betap * f * spec_splat(abs_cos) * ls.L;
                        i32 sh_med = ctx->has_media
                                     ? ((v3_dot(wi, bsp.hit.n) > PBRT_F(0.0)) ? med_out : med_in)
                                     : -1;
                        Ray sh_ray = pbrt_spawn_ray_to(bsp.hit.p, bsp.hit.p_err, bsp.hit.n, time,
                                                       ls.p_light, ls.p_light_err, ls.n_light, sh_med);
                        wf_shadow_q_push(&st->shadow_q, st->cap, sh_ray, PBRT_F(1.0) - WF_SHADOW_EPS,
                                         pidx, Ld, sh_r_u, sh_r_l, swl);
                    }
                }
            }
        }

        /* 2. Exit Sw Continuation Ray -> next_rays */
        BSDFSample bs = pbrt_bsdf_sample_f(&sw_bsdf, exit_wo, PBRT_F(0.5), ss.indirect_u,
                                           PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
        if (bs.valid && bs.pdf > PBRT_F(0.0) && cf_isfinite(bs.pdf) && spec_any_nonzero(bs.f)) {
            Float abs_cos = v3_abs_dot_normal(bs.wi, ns);
            SampledSpectrum next_beta = (betap * bs.f * spec_splat(abs_cos)) / spec_splat(bs.pdf);
            SampledSpectrum next_r_u  = r_u_e;
            SampledSpectrum next_r_l  = r_u_e / spec_splat(bs.pdf);

            Float ru_avg = spec_avg(next_r_u);
            if (ru_avg > PBRT_F(0.0) && cf_isfinite(ru_avg) && spec_is_finite_and_nonzero(next_beta)) {
                SampledSpectrum rr_beta = (next_beta * spec_splat(eta_scale)) / spec_splat(ru_avg);
                Float max_c = spec_max_comp(rr_beta);
                if (max_c < PBRT_F(1.0) && depth > 1) {
                    Float q_rr = cf_max(PBRT_F(0.0), PBRT_F(1.0) - max_c);
                    if (ss.indirect_rr < q_rr)
                        next_beta = spec_zero();
                    else
                        next_beta = next_beta / spec_splat(PBRT_F(1.0) - q_rr);
                }
            } else {
                next_beta = spec_zero();
            }

            if (spec_is_finite_and_nonzero(next_beta)) {
                i32 next_med = ctx->has_media
                               ? ((v3_dot(bs.wi, bsp.hit.n) > PBRT_F(0.0)) ? med_out : med_in)
                               : -1;
                Ray cont = pbrt_spawn_ray(bsp.hit.p, bsp.hit.p_err, bsp.hit.n, time,
                                          bs.wi, next_med);
                wf_ray_q_push(next_rays, st->cap, cont, depth + 1, pidx,
                              next_beta, next_r_u, next_r_l, swl, eta_scale,
                              WF_FLAG_ANY_NON_SPEC, exit_ctx, z3, z3, z3, z3);
            }
        }
    }

    ssq->count = 0;

    /* Trace subsurface exit NEE shadow rays immediately before next bounce */
    if (st->shadow_q.count > 0)
        wf_stage_trace_shadows(ctx, st);
}

/* ============================================================================
 * 14. Stage 9: Flush Tile Batch to Film + Tile Driver Loop
 * ============================================================================ */

static void wf_process_tile_batch(const WfRenderCtx *ctx, PbrtTileWavefrontState *st,
                                  i32 x0, i32 y0, i32 x1, i32 y1, i32 s0, i32 s1) {
    /* 1. Generate camera rays for (x0..x1) x (y0..y1) x (s0..s1) */
    i32 batch_count = wf_stage_gen_camera_rays(ctx, st, x0, y0, x1, y1, s0, s1);

    /* 2. L2-cache-hot lockstep tiled wavefront bounce loop */
    i32 cur_buf = 0;
    // Surface and medium stages enforce the scattering depth. A null
    // interface advances the ray without spending a scattering vertex.
    for (bool primary = true;; primary = false) {
        WfRayQueue *cur_rays = &st->ray_q[cur_buf];
        if (cur_rays->count == 0)
            break;

        WfRayQueue *next_rays = &st->ray_q[cur_buf ^ 1];
        next_rays->count = 0;
        if (!primary)
            st->total_rays += cur_rays->count;

        /* Stage 2: Closest-hit BVH intersection */
        wf_stage_intersect(ctx, st, cur_rays, next_rays);

        /* Stage 3: Participating media delta/ratio tracking & HG phase scattering */
        if (ctx->has_media && st->med_sample_q.count > 0)
            wf_stage_sample_medium(ctx, st, next_rays);

        /* Stage 4: Escaped rays -> Infinite lights */
        if (ctx->has_infinite_lights && st->escaped_q.count > 0)
            wf_stage_escaped_rays(ctx, st);

        /* Stage 5: Hit area lights */
        if (ctx->has_area_lights && st->area_q.count > 0)
            wf_stage_hit_area_lights(ctx, st);

        /* Stage 6: Material-bucketed BSDF evaluation, NEE, and bounce sampling */
        if (st->mat_q.count > 0)
            wf_stage_eval_materials(ctx, st, next_rays);

        /* Stage 7: Shadow rays (opaque or volumetric transmittance) */
        if (st->shadow_q.count > 0)
            wf_stage_trace_shadows(ctx, st);

        /* Stage 8: Subsurface scattering (TabulatedBSSRDF probe + exit NEE/Sw) */
        if (ctx->has_subsurface && st->sss_q.count > 0)
            wf_stage_subsurface(ctx, st, next_rays);

        cur_buf ^= 1;
    }

    /* 3. Flush tile batch to scene->film (disjoint tiles => zero cross-thread pixel contention) */
    PbrtFilm *film = &ctx->scene->film;
    if (film->kind == PBRT_FILM_RGB) {
        const i32 fx0 = film->pixel_bounds.pmin.x;
        const i32 fy0 = film->pixel_bounds.pmin.y;
        const i32 fw  = film->width;
        const Float max_c = film->max_component_value;
        PbrtRGBPixel *pixels = film->rgb_pixels;

        for (i32 i = 0; i < batch_count; ) {
            Point2i p = st->pixels.p_pixel[i];
            f64 sum_r = 0.0, sum_g = 0.0, sum_b = 0.0, sum_w = 0.0;
            do {
                SampledSpectrum Lw = st->pixels.L[i] * spec_splat(st->pixels.cam_weight[i]);
                Vec3f rgb = pbrt_pixel_sensor_to_sensor_rgb(&film->sensor, Lw, &st->pixels.swl[i]);
                if (cf_isfinite(rgb.x) && cf_isfinite(rgb.y) && cf_isfinite(rgb.z)) {
                    Float m = cf_max(rgb.x, cf_max(rgb.y, rgb.z));
                    if (m > max_c && m > PBRT_F(0.0))
                        rgb = v3_scale(rgb, max_c / m);
                    Float wt = st->pixels.filter_weight[i];
                    sum_r += wt * rgb.x;
                    sum_g += wt * rgb.y;
                    sum_b += wt * rgb.z;
                    sum_w += wt;
                }
                ++i;
            } while (i < batch_count &&
                     st->pixels.p_pixel[i].x == p.x && st->pixels.p_pixel[i].y == p.y);

            if (sum_w != 0.0) {
                usize idx = (usize)(p.y - fy0) * (usize)fw + (usize)(p.x - fx0);
                PbrtRGBPixel *dst = &pixels[idx];
                u64 ur = atomic_load_explicit(&dst->rgb_sum[0], memory_order_relaxed);
                u64 ug = atomic_load_explicit(&dst->rgb_sum[1], memory_order_relaxed);
                u64 ub = atomic_load_explicit(&dst->rgb_sum[2], memory_order_relaxed);
                u64 uw = atomic_load_explicit(&dst->weight_sum, memory_order_relaxed);
                f64 r, g, b, wt;
                memcpy(&r, &ur, 8); memcpy(&g, &ug, 8);
                memcpy(&b, &ub, 8); memcpy(&wt, &uw, 8);
                r += sum_r; g += sum_g; b += sum_b; wt += sum_w;
                memcpy(&ur, &r, 8); memcpy(&ug, &g, 8);
                memcpy(&ub, &b, 8); memcpy(&uw, &wt, 8);
                atomic_store_explicit(&dst->rgb_sum[0], ur, memory_order_relaxed);
                atomic_store_explicit(&dst->rgb_sum[1], ug, memory_order_relaxed);
                atomic_store_explicit(&dst->rgb_sum[2], ub, memory_order_relaxed);
                atomic_store_explicit(&dst->weight_sum, uw, memory_order_relaxed);
            }
        }
    } else if (ctx->init_vis_surf) {
        for (i32 i = 0; i < batch_count; ++i) {
            SampledSpectrum Lw = st->pixels.L[i] * spec_splat(st->pixels.cam_weight[i]);
            pbrt_film_add_sample(film, st->pixels.p_pixel[i], Lw, &st->pixels.swl[i],
                                 &st->pixels.vis_surf[i], st->pixels.filter_weight[i]);
        }
    } else {
        for (i32 i = 0; i < batch_count; ++i) {
            SampledSpectrum Lw = st->pixels.L[i] * spec_splat(st->pixels.cam_weight[i]);
            pbrt_film_add_sample(film, st->pixels.p_pixel[i], Lw, &st->pixels.swl[i],
                                 nullptr, st->pixels.filter_weight[i]);
        }
    }
}

static void wf_tile_worker(i64 start_tile, i64 end_tile, i32 tid, void *raw) {
    const WfRenderCtx *ctx = (const WfRenderCtx *)raw;
    i32 wid = (tid >= 0 && tid < ctx->n_workers) ? tid : 0;
    PbrtTileWavefrontState *st = &ctx->workers[wid];

    for (i64 tile_idx = start_tile; tile_idx < end_tile; ++tile_idx) {
        i32 tx = (i32)(tile_idx % (i64)ctx->n_tiles_x);
        i32 ty = (i32)(tile_idx / (i64)ctx->n_tiles_x);
        i32 x0 = ctx->pixel_bounds.pmin.x + tx * ctx->tile_w;
        i32 y0 = ctx->pixel_bounds.pmin.y + ty * ctx->tile_h;
        i32 x1 = i32_min(x0 + ctx->tile_w, ctx->pixel_bounds.pmax.x);
        i32 y1 = i32_min(y0 + ctx->tile_h, ctx->pixel_bounds.pmax.y);

        for (i32 s0 = 0; s0 < ctx->spp; s0 += ctx->samples_per_batch) {
            i32 s1 = i32_min(s0 + ctx->samples_per_batch, ctx->spp);
            wf_process_tile_batch(ctx, st, x0, y0, x1, y1, s0, s1);
        }
    }
}

/* ============================================================================
 * 15. Public Entry Point: pbrt_integrate_wavefront
 * ============================================================================ */

void pbrt_integrate_wavefront(PbrtScene *scene, const PbrtSceneOptions *opts,
                              PbrtRenderStats *out_stats) {
    if (out_stats) memset(out_stats, 0, sizeof(*out_stats));
    if (!scene) return;

    f64 t0 = sys_time_sec();

    Bounds2i pb = scene->film.pixel_bounds;
    i32 res_x = pb.pmax.x - pb.pmin.x;
    i32 res_y = pb.pmax.y - pb.pmin.y;
    if (res_x <= 0 || res_y <= 0) {
        if (out_stats) {
            out_stats->render_time_sec = sys_time_sec() - t0;
            out_stats->splat_scale = PBRT_F(1.0);
        }
        return;
    }

    i32 spp = (opts && opts->spp_override > 0) ? opts->spp_override : scene->sampler.spp;
    if (spp < 1) spp = 1;

    i32 max_depth = scene->integrator.max_depth;
    if (max_depth < 0) max_depth = 0;

    i32 n_threads = sys_parallel_nthreads();
    if (n_threads < 1) n_threads = 1;

    /* Analyze scene features & per-material differential requirements once */
    bool has_media = (scene->media.count > 0);
    bool has_interface = false;
    bool has_subsurface = false;
    bool any_mat_needs_diffs = false;

    i32 n_mats = scene->materials.n_materials;
    u8 *mat_needs_diffs = (n_mats > 0) ? (u8 *)sys_alloc_zero((usize)n_mats) : nullptr;
    for (i32 i = 0; i < n_mats; ++i) {
        const PbrtMaterial *m = &scene->materials.materials[i];
        if (m->kind == PBRT_MAT_NONE)
            has_interface = true;
        if (m->has_subsurface || m->kind == PBRT_MAT_SUBSURFACE)
            has_subsurface = true;
        if (!scene->force_diffuse && mat_needs_diffs &&
            wf_material_needs_diffs(&scene->textures, m)) {
            mat_needs_diffs[i] = 1u;
            any_mat_needs_diffs = true;
        }
    }

    bool has_area_lights = false;
    for (i32 i = 0; i < scene->n_lights; ++i) {
        if (scene->lights[i].kind == PBRT_LIGHT_DIFFUSE_AREA) {
            has_area_lights = true;
            break;
        }
    }

    bool disable_pixel_jitter = scene->disable_pixel_jitter ||
                                (opts && opts->disable_pixel_jitter);
    bool disable_wl_jitter    = scene->disable_wavelength_jitter ||
                                (opts && opts->disable_wavelength_jitter);
    bool disable_tex_filter   = scene->disable_texture_filtering ||
                                (opts && opts->disable_texture_filtering);
    bool init_vis_surf        = (scene->film.kind == PBRT_FILM_GBUFFER);
    bool use_ray_diffs        = !disable_tex_filter && (any_mat_needs_diffs || init_vis_surf);

    /*
     * Choose L2-cache-hot tile dimensions & sample batch size (v4o-class 8x8 x 4 = 256 paths):
     *   - 8x8 tiles (64 px) x up to 4 samples/batch = 256 active paths (~320 KB SoA slab):
     *     fits cleanly inside per-core L2 cache (even on hybrid E-cores!), keeps pixel samples
     *     adjacent in L1 for BVH traversal coherence, and gives fine-grained load balancing!
     */
    i32 tile_dim = 8;
    i32 tile_w = i32_min(tile_dim, res_x);
    i32 tile_h = i32_min(tile_dim, res_y);
    i32 tile_px = tile_w * tile_h;

    i32 target_batch = 256;
    if (target_batch > WF_MAX_BATCH_CAP) target_batch = WF_MAX_BATCH_CAP;
    i32 samples_per_batch = target_batch / i32_max(1, tile_px);
    if (samples_per_batch < 1) samples_per_batch = 1;
    if (samples_per_batch > spp) samples_per_batch = spp;
    i32 batch_cap = tile_px * samples_per_batch;
    if (batch_cap > WF_MAX_BATCH_CAP) {
        samples_per_batch = i32_max(1, WF_MAX_BATCH_CAP / i32_max(1, tile_px));
        batch_cap = tile_px * samples_per_batch;
    }

    i32 n_tiles_x = (res_x + tile_w - 1) / tile_w;
    i32 n_tiles_y = (res_y + tile_h - 1) / tile_h;
    i64 n_tiles   = (i64)n_tiles_x * (i64)n_tiles_y;

    bool sampler_dim_indexed = (scene->sampler.kind != PBRT_SAMPLER_INDEPENDENT &&
                                scene->sampler.kind != PBRT_SAMPLER_STRATIFIED);

    WfRenderCtx ctx = {
        .scene                = scene,
        .workers              = nullptr,
        .mat_needs_diffs      = mat_needs_diffs,
        .n_workers            = n_threads,
        .spp                  = spp,
        .max_depth            = max_depth,
        .tile_w               = tile_w,
        .tile_h               = tile_h,
        .samples_per_batch    = samples_per_batch,
        .n_tiles_x            = n_tiles_x,
        .n_tiles_y            = n_tiles_y,
        .pixel_bounds         = pb,
        .spp_diff_scale       = disable_pixel_jitter
                                ? PBRT_F(1.0)
                                : cf_max(PBRT_F(0.125), PBRT_F(1.0) / cf_sqrt((Float)spp)),
        .regularize           = scene->integrator.regularize,
        .disable_pixel_jitter = disable_pixel_jitter,
        .disable_wl_jitter    = disable_wl_jitter,
        .disable_tex_filter   = disable_tex_filter,
        .has_media            = has_media,
        .has_interface        = has_interface,
        .has_subsurface       = has_subsurface,
        .has_infinite_lights  = (scene->n_infinite_lights > 0),
        .has_area_lights      = has_area_lights,
        .init_vis_surf        = init_vis_surf,
        .use_ray_diffs        = use_ray_diffs,
        .sampler_dim_indexed  = sampler_dim_indexed,
    };

    /* Allocate one reusable scratch state per worker thread before parallel dispatch */
    PbrtTileWavefrontState *workers = (PbrtTileWavefrontState *)sys_alloc_aligned(
        (usize)n_threads * sizeof(PbrtTileWavefrontState), 64u);
    if (!workers) {
        sys_free(mat_needs_diffs);
        return;
    }
    ctx.workers = workers;

    bool init_ok = true;
    for (i32 w = 0; w < n_threads; ++w) {
        if (!wf_state_init(&workers[w], &ctx, batch_cap)) {
            init_ok = false;
            for (i32 k = 0; k < w; ++k) wf_state_destroy(&workers[k]);
            break;
        }
    }

    if (init_ok) {
        sys_parallel_for(0, n_tiles, 1, wf_tile_worker, &ctx);

        i64 total_rays = 0;
        i64 samples_completed = 0;
        for (i32 w = 0; w < n_threads; ++w) {
            total_rays        += workers[w].total_rays;
            samples_completed += workers[w].samples_completed;
            wf_state_destroy(&workers[w]);
        }

        if (out_stats) {
            out_stats->render_time_sec   = sys_time_sec() - t0;
            out_stats->total_rays        = total_rays;
            out_stats->samples_completed = samples_completed;
            out_stats->splat_scale       = PBRT_F(1.0) / (Float)spp;
        }
    }

    sys_free(workers);
    sys_free(mat_needs_diffs);
}
