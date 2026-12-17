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
    f32 splat_scale; /* passed to pbrt_film_write_image (1.0/spp for Path/BDPT/LightPath, etc.) */
} PbrtRenderStats;

/* P5-A: Path, VolPath, SimplePath, SimpleVolPath, AO, RandomWalk (src/integrators/path.c) */
/* Bit 0: evaluate ray differentials; bit 1: propagate through specular hits. */
u8 pbrt_path_material_diff_flags(const PbrtMaterialStore *ms, const PbrtTextureStore *ts,
                                 i32 mat_id);
void pbrt_integrate_path(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_volpath(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_simple_path(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_simple_volpath(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_ao(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_random_walk(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

/* P5-B: BDPT, LightPath, MLT (src/integrators/bdpt.c) */
void pbrt_integrate_bdpt(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_lightpath(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);
void pbrt_integrate_mlt(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

/* P5-C: SPPM (src/integrators/sppm.c) */
void pbrt_integrate_sppm(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

/* P5-D: CPU Tiled Wavefront (src/integrators/wavefront.c) */
void pbrt_integrate_wavefront(PbrtScene *scene, const PbrtSceneOptions *opts, PbrtRenderStats *out_stats);

#endif /* PBRT_INTEGRATORS_INTEGRATOR_H */
