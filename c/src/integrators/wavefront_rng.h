#pragma once
#include "core/vecmath.h"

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
