#pragma once
#include "core/vecmath.h"

// v4 wavefront/media.cpp uses Hash(ray.o, tMax), Hash(ray.d).
// Hash only the raw Float components, preserving the sign of zero.
PBRT_INLINE u64 wf_hash_ray_seed(Vec3f o, Float t) {
    Float key[] = {o.x, o.y, o.z, t};
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}

// v4 wavefront/intersect.h: shadow tracking hashes both vectors separately.
PBRT_INLINE u64 wf_hash_vec_seed(Vec3f v) {
    Float key[] = {v.x, v.y, v.z};
    return pbrt_murmur_hash64a(key, sizeof(key), 0);
}
