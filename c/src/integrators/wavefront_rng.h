#pragma once
#include "core/sampling.h"

typedef struct WfRaySamples {
    Float   direct_uc;
    Vec2f direct_u;
    Float   indirect_uc;
    Vec2f indirect_u;
    Float   indirect_rr;
} WfRaySamples;

typedef struct WfSssSamples {
    WfRaySamples bounce;
    Float probe_uc;
    Vec2f probe_u;
} WfSssSamples;

PBRT_INLINE i32 wf_sample_dim_base(i32 depth, bool has_subsurface) {
    return 6 + (has_subsurface ? 10 : 7) * depth;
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
    // v4 reuses this bounce's lighting, scattering and roulette samples
    // at the exit. Only the probe segment needs three extra dimensions.
    WfSssSamples ss;
    ss.bounce = wf_gen_ray_samples(sampler, p_pixel, sample_idx, depth, true);
    ss.probe_uc = pbrt_sampler_get_1d(sampler);
    ss.probe_u = pbrt_sampler_get_2d(sampler);
    return ss;
}

// Ray geometry selects the segment within a pixel sample.
// Hash only the raw Float components, preserving the sign of zero.
PBRT_INLINE u64 wf_hash_ray_seed(Vec3f o, Float t) {
    Float key[] = {o.x, o.y, o.z, t};
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

// Match v4 Hash(pixel, sampleIndex, depth, seed). A fixed camera ray
// must still sample free flight separately for each pixel sample.
PBRT_INLINE u64 wf_medium_path_seed(Point2i pixel, i32 sample, i32 depth, i32 seed) {
    i32 key[] = {pixel.x, pixel.y, sample, depth, seed};
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

// v4 wavefront/intersect.h: shadow tracking hashes both vectors separately.
PBRT_INLINE u64 wf_hash_vec_seed(Vec3f v) {
    Float key[] = {v.x, v.y, v.z};
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}
