#pragma once
#include "core/vecmath.h"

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
