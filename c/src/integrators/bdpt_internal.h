/* Shared by the BDPT/MLT integrator and its light-path tests. */
#ifndef PBRT_INTEGRATORS_BDPT_INTERNAL_H
#define PBRT_INTEGRATORS_BDPT_INTERNAL_H

#include "scene/scene.h"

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
    Float              ortho_area; /* Nonzero for a parallel camera endpoint. */
    SampledSpectrum    beta;
    Float              pdf_fwd;
    Float              pdf_rev;
    Vec3f              p;
    Vec3f              p_err;
    Vec3f              ng;
    Vec3f              ns;
    Vec3f              wo;
    Vec2f              uv;
    Float              time;
    i32                medium_id;
    i32                medium_inside;
    i32                medium_outside;
    PbrtBSDF           bsdf;
    Float              phase_g;
    i32                light_idx;      /* >= 0 for concrete PbrtLight; -1 if none / escaped env */
    i32                area_light_id;  /* >= 0 for emissive surface; -1 otherwise */
    i32                material_id;
    i32                face_index;
} PbrtBDPTVertex;

typedef struct BDPTGenericSampler {
    void *ctx;
    Float (*get_1d)(void *ctx);
    Vec2f (*get_2d)(void *ctx);
    i32   spp;
} BDPTGenericSampler;

i32 pbrt_bdpt_gen_light_subpath(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                                SampledWavelengths *swl, BDPTGenericSampler *samp,
                                i32 max_depth, Float time,
                                PbrtBDPTVertex *path, bool regularize, i64 *ray_count);

/* Emission from a camera subpath endpoint (s == 0). */
SampledSpectrum pbrt_bdpt_vertex_le(const PbrtScene *scene, const PbrtBDPTVertex *v,
                                     const PbrtBDPTVertex *prev_v, const SampledWavelengths *swl);

/* SampleLi sees an offset receiver. Check emission toward the actual endpoint. */
PBRT_INLINE bool pbrt_bdpt_area_backface(const PbrtLight *light, Vec3f receiver,
                                         const PbrtLightLiSample *ls) {
    return light->kind == PBRT_LIGHT_DIFFUSE_AREA && !light->two_sided &&
           v3_dot_normal(v3_sub(receiver, ls->p_light), ls->n_light) < 0;
}

/* Preserve the direction and PDF returned by SampleLi for s == 1. */
typedef struct PbrtBDPTDirectSample {
    PbrtLightSampleCtx ctx;
    Vec3f wi;
    Float pdf;
} PbrtBDPTDirectSample;

Float pbrt_bdpt_mis_weight(const PbrtScene *scene, const PbrtLightSampler *power_ls,
                           PbrtBDPTVertex *light_verts, PbrtBDPTVertex *cam_verts,
                           PbrtBDPTVertex *sampled, const PbrtBDPTDirectSample *direct,
                           Float camera_pdf_dir, i32 s, i32 t, Float crop_splat_scale);

#endif
