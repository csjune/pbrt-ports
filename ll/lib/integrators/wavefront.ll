; lib/integrators/wavefront.ll -- Multi-Stage CPU Wavefront Integrator (`--wavefront`).
;
; Batches each 16x16 pixel tile (N <= 256 paths) across lockstep wavefront queues:
;   1. wf_stage_gen_rays      -> RayQueue
;   2. wf_stage_intersect     -> MediumSampleQueue / MissQueue / HitQueue
;   3. wf_stage_sample_medium -> Emission, NEE -> ShadowQueue, HG -> NextRayQueue,
;                                Unscattered -> MissQueue / HitQueue
;   4. wf_stage_eval_miss     -> Infinite lights with volumetric MIS
;   5. wf_stage_eval_materials-> Area lights, Interface pass-through, NEE -> ShadowQueue,
;                                BSDF sample + RR -> NextRayQueue
;   6. wf_stage_trace_shadows -> Fast BVH shadow (n_media == 0) or Ratio-Tracking (n_media > 0)
;   7. Swap RayQueue <-> NextRayQueue until empty
;   8. wf_stage_update_film   -> Film splat

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x { i32, i32, float }], i32, ptr
}
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}
%struct.MediumProps = type { <4 x float>, <4 x float>, <4 x float>, float }
%struct.MajorantSeg = type { float, float, <4 x float>, i32 }
%struct.PbrtNanoVDBAccessor = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, i64, i64, i64 }
%struct.MajorantIter = type {
  i32, i32, float, float, <4 x float>, ptr,
  [3 x float], [3 x float], [3 x i32], [3 x i32], [3 x i32]
}
%struct.MedRayCache = type {
  i32, i32, float, float,
  <4 x float>, <4 x float>, <4 x float>, <4 x float>,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float
}
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtProto = type {
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32, ptr, i32, i32
}
%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr, [3 x ptr] }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.Visible = type { i32, [13 x float], <4 x float> }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.TrowbridgeReitz = type { float, float }
%struct.PbrtPreparedBSDF = type {
  i32, i32, float, float,
  %struct.Frame, %struct.Vec3f,
  %struct.TrowbridgeReitz, %struct.TrowbridgeReitz,
  <4 x float>, <4 x float>, <4 x float>,
  ptr, float, %struct.Vec3f
}
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtScene = type {
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, float,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, float,
  i32, i32, i32, i32, i32, i32
}
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }

; Wavefront SoA / Queue item types
%struct.WfPathState = type {
  i32, i32, float,
  %struct.SampledWavelengths,
  <4 x float>, <4 x float>,
  <4 x float>, <4 x float>,
  float, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f,
  %struct.PbrtSampler, %struct.Visible, %struct.Vec3f, float,
  float, ; 19: shutter time of the primary ray
  %struct.Vec3f ; 20: previous scattering ray origin, unchanged at null boundaries
}
%struct.WfRayItem = type { i32, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.WfHitItem = type { i32, %struct.Vec3f, %struct.Vec3f, i32, i32, %struct.SurfaceInteraction }
; Field 11 snapshots the direct-light depth before continuation paths
; advance it. Null interfaces leave that depth unchanged.
%struct.WfShadowItem = type {
  i32, %struct.Vec3f, %struct.Vec3f, float, i32,
  %struct.Vec3f, <4 x float>, <4 x float>, float, float, i32, i32
}
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.WfPoolCtx = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, ptr, float, %struct.PbrtCamMinDiff }

declare float @llvm.sqrt.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare <4 x float> @pbrt_fast_exp4(<4 x float>) nounwind memory(none)
declare ptr @pbrt_os_mmap(i64)
declare void @pbrt_os_munmap(ptr, i64)
declare i64 @lml_time_monotonic_ns()
declare void @pbrt_seed_wavefront_medium_rng(ptr captures(none), %struct.Vec3f, %struct.Vec3f, float, i32, i32, i32, i32, i32) nounwind memory(argmem: write)
declare void @pbrt_seed_shadow_rng(ptr captures(none), %struct.Vec3f, %struct.Vec3f, i32, i32, i32, i32, i32) nounwind memory(argmem: write)
declare float @pbrt_rng_uniform_f32(ptr captures(none)) nounwind memory(argmem: readwrite)
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)

declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)

declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
declare void @pbrt_si_position_diffs(ptr, ptr, float, ptr, ptr, float)
declare void @pbrt_visible_capture(ptr, ptr, ptr, ptr, ptr, i1, ptr, i32, ptr, %struct.TextureDiffs, <4 x float>, float)
declare void @pbrt_gbuffer_add(ptr, ptr, i32, i32, ptr, <4 x float>, %struct.SampledWavelengths, float, float, float)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_swl_terminate_secondary_ptr(ptr captures(none))
declare i32 @pbrt_spec_is_black(<4 x float>)
declare float @pbrt_spec_avg(<4 x float>)
declare <4 x float> @pbrt_volume_survive_roulette(<4 x float>, <4 x float>, float, i1, float) nounwind memory(none)
declare <4 x float> @pbrt_spec_clamp_zero(<4 x float>)
declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)

declare void @pbrt_scene_init_sampler(ptr, ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)
%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare %struct.CameraSample @pbrt_scene_camera_sample(ptr, ptr, ptr)
declare i1 @pbrt_scene_jitter_disabled(ptr captures(none), i32) memory(argmem: read)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare %struct.Ray @pbrt_camera_generate_ray_weighted(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr)
declare ptr @pbrt_film_sensor_lut(ptr)
declare <4 x double> @pbrt_film_accum_sample(<4 x double>, ptr captures(none), <4 x float>, %struct.SampledWavelengths, float, float, float) nounwind memory(read)
declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare void @pbrt_exr_set_default_render_time_sec(float)

declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)
declare i32 @pbrt_scene_has_interface(ptr)
declare i32 @pbrt_shadow_occluded_ex(ptr, %struct.Vec3f, %struct.Vec3f, float, i32, float)
declare void @pbrt_si_inherit_medium(ptr, i32) nounwind
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare i32 @pbrt_bssrdf_probe_wavefront(ptr, ptr, i32, ptr, ptr, <4 x float>, float, %struct.Vec2f, <4 x float>, <4 x float>, ptr, ptr, ptr, float)
declare %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float)
declare <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f, %struct.Vec3f, float, ptr)
declare %struct.LightLiSample @pbrt_volpath_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr captures(none), ptr captures(none))
declare %struct.Ray @pbrt_spawn_ray_to_point(ptr, %struct.Vec3f)

declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, float, float)
declare %struct.Vec3f @pbrt_direct_light_origin(ptr captures(none), ptr captures(none), i32) nounwind memory(argmem: read)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float) memory(read)

declare %struct.Vec3f @pbrt_light_context_normal(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: read)
declare { i32, float } @pbrt_light_sampler_sample_remapped(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)
declare %struct.LightLiSample @pbrt_path_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>)
declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_path_area_pdf(ptr captures(none), ptr captures(none), i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f) nounwind memory(read)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)

declare void @pbrt_medium_nvdb_accs_init(ptr, ptr, ptr)
declare void @pbrt_medium_iter_init_cached(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, i32)
declare %struct.MediumProps @pbrt_medium_sample_point_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)
declare i32 @pbrt_medium_nvdb_ratio_track(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, <4 x float>, <4 x float>, <4 x float>, ptr, ptr)
declare i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr, %struct.Vec3f, %struct.Vec3f, float, float, float, ptr, ptr, ptr, <4 x float>, i32, <4 x float>, <4 x float>, ptr, ptr, ptr, ptr)
declare float @pbrt_medium_direction_size(%struct.Vec3f) nounwind memory(none)
declare { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f, float) nounwind memory(none)
declare float @pbrt_shadow_boundary_parameter(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_ray_at(%struct.Vec3f, %struct.Vec3f, float) nounwind memory(none)
declare i32 @pbrt_medium_event_mode(float, float, float, float) nounwind memory(none)

; ============================================================================
; Helpers
; ============================================================================

define internal <4 x float> @wf_splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %v0 = insertelement <4 x float> undef, float %v, i32 0
  %v1 = shufflevector <4 x float> %v0, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %v1
}

define internal i1 @wf_spec4_is_achrom(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %v0 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> zeroinitializer
  %eq = fcmp oeq <4 x float> %v, %v0
  %bits = bitcast <4 x i1> %eq to i4
  %all = icmp eq i4 %bits, -1
  ret i1 %all
}

define internal float @wf_spec4_max(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %a = extractelement <4 x float> %v, i32 0
  %b = extractelement <4 x float> %v, i32 1
  %c = extractelement <4 x float> %v, i32 2
  %d = extractelement <4 x float> %v, i32 3
  %c01 = fcmp ogt float %a, %b
  %m0 = select i1 %c01, float %a, float %b
  %c23 = fcmp ogt float %c, %d
  %m1 = select i1 %c23, float %c, float %d
  %cm = fcmp ogt float %m0, %m1
  %m = select i1 %cm, float %m0, float %m1
  ret float %m
}

define internal <4 x float> @wf_exp_neg_dt(<4 x float> %s, float %dt_in) nounwind memory(none) alwaysinline {
entry:
  %z_d = fcmp ole float %dt_in, 0.0
  br i1 %z_d, label %ret1, label %comp
ret1:
  %o = call <4 x float> @wf_splat4(float 1.0)
  ret <4 x float> %o
comp:
  %dt_lt = fcmp olt float %dt_in, f0x7F7FFFFF
  %dt = select i1 %dt_lt, float %dt_in, float f0x7F7FFFFF
  %ndt = fneg float %dt
  %vndt = call <4 x float> @wf_splat4(float %ndt)
  %is_z = fcmp ole <4 x float> %s, zeroinitializer
  %prod = fmul <4 x float> %s, %vndt
  %arg = select <4 x i1> %is_z, <4 x float> zeroinitializer, <4 x float> %prod
  %res = call <4 x float> @pbrt_fast_exp4(<4 x float> %arg)
  ret <4 x float> %res
}

declare float @pbrt_sample_exponential(float, float) nounwind memory(none)

; ============================================================================
; Stage 1: GenerateCameraRays -> RayQueue
; ============================================================================

declare void @pbrt_mat4_identity(ptr)
declare void @pbrt_mat4_apply_ray_tmax(ptr noalias readonly captures(none), %struct.Vec3f, %struct.Vec3f, float, ptr noalias captures(none), ptr noalias captures(none), ptr noalias captures(none)) nounwind memory(argmem: readwrite)

; Even the identity camera motion advances a lens ray by its error bound.
; The medium RNG hashes this adjusted origin.
; RaySamples assigns dimensions by actual bounce, unaffected by null
; boundaries. Reserve three further slots if any material is subsurface.
define dso_local i32 @pbrt_wavefront_dimensions_per_bounce(ptr %sc) nounwind memory(read) {
entry:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %n_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %n = load i32, ptr %n_p, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %check ]
  %more = icmp slt i32 %i, %n
  br i1 %more, label %check, label %normal
check:
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %i
  %kind = load i32, ptr %mp, align 4
  %sss = icmp eq i32 %kind, 10
  %next = add i32 %i, 1
  br i1 %sss, label %subsurface, label %loop
subsurface:
  ret i32 10
normal:
  ret i32 7
}

define internal void @wf_start_bounce(ptr %st, i32 %index, i32 %stride, i32 %depth) nounwind alwaysinline {
entry:
  %xp = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 0
  %yp = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 1
  %samp = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 15
  %x = load i32, ptr %xp, align 4
  %y = load i32, ptr %yp, align 4
  %prior = mul i32 %stride, %depth
  %dim = add i32 %prior, 6
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %x, i32 %y, i32 %index, i32 %dim)
  ret void
}

; Shading after medium traversal uses -ray.d, even if intersection
; transformed or normalized wo. Vacuum hits keep their surface direction.
define dso_local void @pbrt_wavefront_prepare_surface(ptr %si, %struct.Vec3f %rd, i32 %medium) nounwind alwaysinline {
entry:
  call void @pbrt_si_inherit_medium(ptr %si, i32 %medium)
  %tracked = icmp sge i32 %medium, 0
  br i1 %tracked, label %restore, label %done
restore:
  %wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  store %struct.Vec3f %wo, ptr %wo_p, align 4
  br label %done
done:
  ret void
}

; Texture filtering can be disabled independently of pixel jitter.
define dso_local float @pbrt_wavefront_diff_scale(ptr captures(none) %sc) nounwind memory(argmem: read) {
entry:
  %spp_wfp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_wfr = load i32, ptr %spp_wfp, align 4
  %ds_sampled = call float @pbrt_camera_diff_scale(i32 %spp_wfr)
  %fixed_pixel = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %ds_wfr = select i1 %fixed_pixel, float 1.0, float %ds_sampled
  %disabled = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 4)
  %scale = select i1 %disabled, float 0.0, float %ds_wfr
  ret float %scale
}

; Resolve nested amounts with the geometric frame and the original hit wo.
; Wavefront carries no auxiliary rays: use Path's camera fallback and reuse
; that footprint for the child. Only then restore the medium's ray direction.
define dso_local { %struct.TextureDiffs, i1 } @pbrt_wavefront_prepare_hit(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, ptr %cam, ptr %md, float %scale, float %time, %struct.Vec3f %rd, i32 %medium) nounwind alwaysinline {
entry:
  %idp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %id = load i32, ptr %idp, align 4
  %exists = icmp ne ptr %mats, null
  %in_range = icmp ult i32 %id, %n_mats
  %valid = and i1 %exists, %in_range
  br i1 %valid, label %inspect, label %done
inspect:
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %id
  %kind = load i32, ptr %mat, align 4
  %mixed = icmp eq i32 %kind, 9
  %unlikely = call i1 @llvm.expect.i1(i1 %mixed, i1 false)
  br i1 %unlikely, label %resolve, label %done
resolve:
  %result = call { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n_mats, i32 %id, ptr %textures, ptr %si, ptr null, ptr %cam, ptr %md, float %scale, float %time)
  %projected = insertvalue { %struct.TextureDiffs, i1 } %result, i1 true, 1
  br label %done
done:
  %hit = phi { %struct.TextureDiffs, i1 } [ zeroinitializer, %entry ], [ zeroinitializer, %inspect ], [ %projected, %resolve ]
  call void @pbrt_wavefront_prepare_surface(ptr %si, %struct.Vec3f %rd, i32 %medium)
  ret { %struct.TextureDiffs, i1 } %hit
}

; Preserve the direction to the clipped point even when the origin moves past it.
define dso_local %struct.Ray @pbrt_wavefront_shadow_continue(ptr %si, %struct.Vec3f %target, i32 %medium) nounwind alwaysinline {
entry:
  call void @pbrt_si_inherit_medium(ptr %si, i32 %medium)
  %ray = call %struct.Ray @pbrt_spawn_ray_to_point(ptr %si, %struct.Vec3f %target)
  ret %struct.Ray %ray
}

; CPU tiled vacuum shadows divide radiance directly. Tracking paths
; normalize transmittance first, then multiply it by the direct term.
define dso_local <4 x float> @pbrt_wavefront_shadow_weight(<4 x float> %num, <4 x float> %tr, float %den, i1 %opaque_vacuum) nounwind memory(none) {
entry:
  %vd = call <4 x float> @wf_splat4(float %den)
  br i1 %opaque_vacuum, label %simple, label %tracked
simple:
  %direct = fdiv <4 x float> %num, %vd
  ret <4 x float> %direct
tracked:
  %normalized = fdiv <4 x float> %tr, %vd
  %weighted = fmul <4 x float> %num, %normalized
  ret <4 x float> %weighted
}

define dso_local %struct.Ray @pbrt_wavefront_transform_camera_ray(ptr %motion, %struct.Ray %camera) nounwind {
entry:
  %o = alloca %struct.Vec3f, align 16
  %d = alloca %struct.Vec3f, align 16
  %limit = alloca float, align 4
  %ro = extractvalue %struct.Ray %camera, 0
  %rd = extractvalue %struct.Ray %camera, 1
  call void @pbrt_mat4_apply_ray_tmax(ptr %motion, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.0, ptr %o, ptr %d, ptr %limit)
  %origin = load %struct.Vec3f, ptr %o, align 16
  %direction = load %struct.Vec3f, ptr %d, align 16
  %r = insertvalue %struct.Ray %camera, %struct.Vec3f %origin, 0
  %ray = insertvalue %struct.Ray %r, %struct.Vec3f %direction, 1
  ret %struct.Ray %ray
}

define internal i32 @wf_stage_gen_rays(ptr noalias readonly captures(none) %sc, i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %s_idx, ptr noalias captures(none) %states, ptr noalias writeonly captures(none) %ray_q, ptr noalias writeonly captures(none) %out_n_rays) nounwind {
entry:
  %motion = alloca %struct.SquareMatrix4, align 32
  call void @pbrt_mat4_identity(ptr %motion)
  %w_cam_a = alloca float, align 4
  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %one4 = call <4 x float> @wf_splat4(float 1.0)
  br label %y_loop

y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %idx_y = phi i32 [ 0, %entry ], [ %idx_x, %y_next ]
  %rq_y = phi i32 [ 0, %entry ], [ %rq_x, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  br label %x_loop

x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_next ]
  %idx_x = phi i32 [ %idx_y, %y_prep ], [ %idx1, %x_next ]
  %rq_x = phi i32 [ %rq_y, %y_prep ], [ %rq_next, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_step

x_step:
  %i64 = sext i32 %idx_x to i64
  %st = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %i64
  %samp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 15
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s_idx, i32 0)

  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lu = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lu)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %f_off = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1

  %pxf = sitofp i32 %px to float
  %ox = extractvalue %struct.Vec2f %f_off, 0
  %oy = extractvalue %struct.Vec2f %f_off, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %camera_ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %ray = call %struct.Ray @pbrt_wavefront_transform_camera_ray(ptr %motion, %struct.Ray %camera_ray)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %diff_time = extractvalue %struct.Ray %ray, 2
  %time_slot = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 19
  store float %diff_time, ptr %time_slot, align 4
  %rmed = extractvalue %struct.Ray %ray, 3

  %s0 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 0
  %s1 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 1
  %s2 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 2
  %s3 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 3
  %s4 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 4
  %s5 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 5
  %s6 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 6
  %s7 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 7
  %s8 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 8
  %s9 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 9
  %s10 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 10
  %s11 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 11
  %s12 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 12
  %s13 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 13
  %s14 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 14
  %vp = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 16
  %s18 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 18
  store i32 0, ptr %vp, align 4
  store i32 %px, ptr %s0, align 4
  store i32 %py, ptr %s1, align 4
  store float %fw, ptr %s2, align 4
  store %struct.SampledWavelengths %swl, ptr %s3, align 16
  store <4 x float> zeroinitializer, ptr %s4, align 16
  store <4 x float> %one4, ptr %s5, align 16
  store <4 x float> %one4, ptr %s6, align 16
  store <4 x float> %one4, ptr %s7, align 16
  store float 1.0, ptr %s8, align 4
  store i32 0, ptr %s9, align 4
  store i32 0, ptr %s10, align 4
  store i32 0, ptr %s11, align 4
  store %struct.Vec3f %ro, ptr %s12, align 4
  store %struct.Vec3f zeroinitializer, ptr %s13, align 4
  store %struct.Vec3f %rd, ptr %s14, align 4
  store float %w_cam, ptr %s18, align 4
  br i1 %w_cam_ok, label %push_ray, label %x_next

push_ray:
  %rq64 = sext i32 %rq_x to i64
  %rq = getelementptr inbounds %struct.WfRayItem, ptr %ray_q, i64 %rq64
  %r0 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 0
  %r1 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 1
  %r2 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 2
  %r3 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 3
  store i32 %idx_x, ptr %r0, align 4
  store %struct.Vec3f %ro, ptr %r1, align 4
  store %struct.Vec3f %rd, ptr %r2, align 4
  store i32 %rmed, ptr %r3, align 4
  %rq1 = add nuw nsw i32 %rq_x, 1
  br label %x_next

x_next:
  %rq_next = phi i32 [ %rq_x, %x_step ], [ %rq1, %push_ray ]
  %idx1 = add nuw nsw i32 %idx_x, 1
  %px1 = add nsw i32 %px, 1
  br label %x_loop

y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop

done:
  store i32 %rq_y, ptr %out_n_rays, align 4
  ret i32 %idx_y
}

; ============================================================================
; Stage 2: IntersectClosest -> MediumQueue / MissQueue / HitQueue
; ============================================================================

define internal void @wf_stage_intersect(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %states, ptr noalias readonly captures(none) %ray_q, i32 %n_rays, ptr noalias writeonly captures(none) %med_q, ptr noalias captures(none) %n_med_p, ptr noalias writeonly captures(none) %miss_q, ptr noalias captures(none) %n_miss_p, ptr noalias writeonly captures(none) %hit_q, ptr noalias captures(none) %n_hit_p) nounwind {
entry:
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %med_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %media_ptr = load ptr, ptr %med_p, align 8
  %n_media = load i32, ptr %nm_p, align 4
  %hm0 = icmp sgt i32 %n_media, 0
  %hm1 = icmp ne ptr %media_ptr, null
  %has_media = and i1 %hm0, %hm1
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i32 %i, %n_rays
  br i1 %done, label %ret, label %step

step:
  %i64 = sext i32 %i to i64
  %rq = getelementptr %struct.WfRayItem, ptr %ray_q, i64 %i64
  %p0 = getelementptr %struct.WfRayItem, ptr %rq, i64 0, i32 0
  %p1 = getelementptr %struct.WfRayItem, ptr %rq, i64 0, i32 1
  %p2 = getelementptr %struct.WfRayItem, ptr %rq, i64 0, i32 2
  %p3 = getelementptr %struct.WfRayItem, ptr %rq, i64 0, i32 3
  %pid = load i32, ptr %p0, align 4
  %ro = load %struct.Vec3f, ptr %p1, align 4
  %rd = load %struct.Vec3f, ptr %p2, align 4
  %med_id = load i32, ptr %p3, align 4

  ; Save cur_rd into path state for miss evaluation
  %pid64 = sext i32 %pid to i64
  %st = getelementptr %struct.WfPathState, ptr %states, i64 %pid64
  %path_time_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 19
  %ray_time = load float, ptr %path_time_p, align 4
  %crd_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 14
  store %struct.Vec3f %rd, ptr %crd_p, align 4

  %in_med0 = icmp sge i32 %med_id, 0
  %in_med1 = icmp slt i32 %med_id, %n_media
  %in_med01 = and i1 %in_med0, %in_med1
  %in_med = and i1 %has_media, %in_med01
  br i1 %in_med, label %push_med, label %route_nomed

push_med:
  %nm = load i32, ptr %n_med_p, align 4
  %nm1 = add i32 %nm, 1
  store i32 %nm1, ptr %n_med_p, align 4
  %nm64 = sext i32 %nm to i64
  %mq = getelementptr %struct.WfHitItem, ptr %med_q, i64 %nm64
  %m0 = getelementptr %struct.WfHitItem, ptr %mq, i64 0, i32 0
  %m1 = getelementptr %struct.WfHitItem, ptr %mq, i64 0, i32 1
  %m2 = getelementptr %struct.WfHitItem, ptr %mq, i64 0, i32 2
  %m3 = getelementptr %struct.WfHitItem, ptr %mq, i64 0, i32 3
  %m4 = getelementptr %struct.WfHitItem, ptr %mq, i64 0, i32 4
  %m5 = getelementptr %struct.WfHitItem, ptr %mq, i64 0, i32 5
  %hit_m = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %m5, float %ray_time)
  store i32 %pid, ptr %m0, align 4
  store %struct.Vec3f %ro, ptr %m1, align 4
  store %struct.Vec3f %rd, ptr %m2, align 4
  store i32 %med_id, ptr %m3, align 4
  store i32 %hit_m, ptr %m4, align 4
  br label %next

route_nomed:
  %nh = load i32, ptr %n_hit_p, align 4
  %nh64 = sext i32 %nh to i64
  %hq = getelementptr %struct.WfHitItem, ptr %hit_q, i64 %nh64
  %h5 = getelementptr %struct.WfHitItem, ptr %hq, i64 0, i32 5
  %hit_n = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %h5, float %ray_time)
  %is_hit = icmp ne i32 %hit_n, 0
  br i1 %is_hit, label %push_hit, label %push_miss

push_hit:
  %nh1 = add i32 %nh, 1
  store i32 %nh1, ptr %n_hit_p, align 4
  %h0 = getelementptr %struct.WfHitItem, ptr %hq, i64 0, i32 0
  %h1 = getelementptr %struct.WfHitItem, ptr %hq, i64 0, i32 1
  %h2 = getelementptr %struct.WfHitItem, ptr %hq, i64 0, i32 2
  %h3 = getelementptr %struct.WfHitItem, ptr %hq, i64 0, i32 3
  %h4 = getelementptr %struct.WfHitItem, ptr %hq, i64 0, i32 4
  store i32 %pid, ptr %h0, align 4
  store %struct.Vec3f %ro, ptr %h1, align 4
  store %struct.Vec3f %rd, ptr %h2, align 4
  store i32 %med_id, ptr %h3, align 4
  store i32 1, ptr %h4, align 4
  br label %next

push_miss:
  ; Portal emission is evaluated at the escaped ray's actual origin.
  ; This terminal path no longer needs the launch point for area MIS.
  %miss_o = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 20
  store %struct.Vec3f %ro, ptr %miss_o, align 4
  %nms = load i32, ptr %n_miss_p, align 4
  %nms1 = add i32 %nms, 1
  store i32 %nms1, ptr %n_miss_p, align 4
  %nms64 = sext i32 %nms to i64
  %msp = getelementptr i32, ptr %miss_q, i64 %nms64
  store i32 %pid, ptr %msp, align 4
  br label %next

next:
  %i1 = add i32 %i, 1
  br label %loop

ret:
  ret void
}

; ============================================================================
; Stage 3: SampleMedium (Delta/Null Tracking over MediumSampleQueue)
; ============================================================================

define internal void @wf_stage_sample_medium(ptr noalias readonly captures(none) %sc, i32 %stride, ptr noalias captures(none) %states, ptr noalias readonly captures(none) %med_q, i32 %n_med, i32 %sample_idx, i32 %seed, ptr noalias writeonly captures(none) %miss_q, ptr noalias captures(none) %n_miss_p, ptr noalias writeonly captures(none) %hit_q, ptr noalias captures(none) %n_hit_p, ptr noalias writeonly captures(none) %sh_q, ptr noalias captures(none) %n_sh_p, ptr noalias writeonly captures(none) %next_q, ptr noalias captures(none) %n_next_p, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med) nounwind {
entry:
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %wi_ph_a = alloca %struct.Vec3f, align 4
  %p_l_a = alloca float, align 4
  %dt_t_a = alloca float, align 4
  %dt_rl_a = alloca <4 x float>, align 16
  %dt_g_a = alloca float, align 4
  %dt_L_a = alloca <4 x float>, align 16

  %ik_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %md_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %ei_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ik_v = load i32, ptr %ik_p, align 4
  %ei_v = load i32, ptr %ei_p, align 4
  %ik_le1 = icmp ule i32 %ik_v, 1
  %ei_nz = icmp ne i32 %ei_v, 0
  %reg_b = and i1 %ik_le1, %ei_nz
  %use_reg_cfg = zext i1 %reg_b to i32
  %meshes_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lsamp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %media_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nmedia_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 24

  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4
  %media = load ptr, ptr %media_p, align 8
  %n_media = load i32, ptr %nmedia_p, align 4
  %one4 = call <4 x float> @wf_splat4(float 1.0)
  br label %item_loop

item_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %item_next ]
  %done = icmp sge i32 %i, %n_med
  br i1 %done, label %ret, label %item_start

item_start:
  %i64 = sext i32 %i to i64
  %mq = getelementptr inbounds %struct.WfHitItem, ptr %med_q, i64 %i64
  %m0 = getelementptr inbounds %struct.WfHitItem, ptr %mq, i64 0, i32 0
  %m1 = getelementptr inbounds %struct.WfHitItem, ptr %mq, i64 0, i32 1
  %m2 = getelementptr inbounds %struct.WfHitItem, ptr %mq, i64 0, i32 2
  %m3 = getelementptr inbounds %struct.WfHitItem, ptr %mq, i64 0, i32 3
  %m4 = getelementptr inbounds %struct.WfHitItem, ptr %mq, i64 0, i32 4
  %m5 = getelementptr inbounds %struct.WfHitItem, ptr %mq, i64 0, i32 5
  %pid = load i32, ptr %m0, align 4
  %ro = load %struct.Vec3f, ptr %m1, align 4
  %rd = load %struct.Vec3f, ptr %m2, align 4
  %med_id = load i32, ptr %m3, align 4
  %hit_fl = load i32, ptr %m4, align 4
  %is_hit = icmp ne i32 %hit_fl, 0

  %pid64 = sext i32 %pid to i64
  %st = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %pid64
  %swl_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 3
  %L_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 4
  %b_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 5
  %ru_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 6
  %rl_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 7
  %sp_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 9
  %dp_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 10
  %nc_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 11
  %pp_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 12
  %pn_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 13
  %samp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 15

  %swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %L0 = load <4 x float>, ptr %L_p, align 16
  %b0 = load <4 x float>, ptr %b_p, align 16
  %ru0 = load <4 x float>, ptr %ru_p, align 16
  %rl0 = load <4 x float>, ptr %rl_p, align 16
  %depth = load i32, ptr %dp_p, align 4

  %si_tp = getelementptr inbounds %struct.SurfaceInteraction, ptr %m5, i64 0, i32 8
  %si_t = load float, ptr %si_tp, align 4
  %tmax0 = select i1 %is_hit, float %si_t, float f0x7F800000
  %rd_size = call float @pbrt_medium_direction_size(%struct.Vec3f %rd)
  %rd_bad = fcmp ule float %rd_size, 0.0
  %mid_ok0 = icmp sge i32 %med_id, 0
  %mid_ok1 = icmp slt i32 %med_id, %n_media
  %mid_ok2 = icmp ne ptr %media, null
  %mid_ok01 = and i1 %mid_ok0, %mid_ok1
  %mid_ok = and i1 %mid_ok01, %mid_ok2
  %mid_bad = xor i1 %mid_ok, true
  %skip_item = or i1 %rd_bad, %mid_bad
  br i1 %skip_item, label %item_next, label %item_go
item_go:
  %mr = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %rd, float %tmax0)
  %rd_n = extractvalue { %struct.Vec3f, float } %mr, 0
  %tmax_m = extractvalue { %struct.Vec3f, float } %mr, 1

  ; The hit queue still carries the unscaled ray and its intersection t.
  ; Sampling this medium must not consume any surface sampler dimensions.
  %mxp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 0
  %myp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 1
  %mx = load i32, ptr %mxp, align 4
  %my = load i32, ptr %myp, align 4
  call void @pbrt_seed_wavefront_medium_rng(ptr %rng, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax0, i32 %mx, i32 %my, i32 %sample_idx, i32 %depth, i32 %seed)
  %um0 = call float @pbrt_rng_uniform_f32(ptr %rng)
  %mode0 = call float @pbrt_rng_uniform_f32(ptr %rng)

  %mid64 = sext i32 %med_id to i64
  %med_ptr = getelementptr inbounds %struct.PbrtMedium, ptr %media, i64 %mid64
  %cached_med_id = load i32, ptr %tile_acc_med, align 4
  %acc_warm = icmp eq i32 %med_id, %cached_med_id
  br i1 %acc_warm, label %m_accs_ready, label %m_init_accs
m_init_accs:
  call void @pbrt_medium_nvdb_accs_init(ptr %med_ptr, ptr %tile_acc_d, ptr %tile_acc_t)
  store i32 %med_id, ptr %tile_acc_med, align 4
  br label %m_accs_ready
m_accs_ready:
  store <4 x float> %L0, ptr %dt_L_a, align 16
  %dt_allow_b = icmp slt i32 %depth, %max_depth
  %dt_allow = zext i1 %dt_allow_b to i32
  store <4 x float> %rl0, ptr %dt_rl_a, align 16
  %dt_rc = call i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr %med_ptr, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, float %um0, float %mode0, ptr %tile_acc_d, ptr %tile_acc_t, ptr %rng, <4 x float> %lams, i32 %dt_allow, <4 x float> %b0, <4 x float> %ru0, ptr %dt_L_a, ptr %dt_t_a, ptr %dt_rl_a, ptr %dt_g_a)
  %dt_ok = icmp sge i32 %dt_rc, 0
  br i1 %dt_ok, label %m_dt_handled, label %m_gen_init

m_dt_handled:
  %L_dt = load <4 x float>, ptr %dt_L_a, align 16
  store <4 x float> %L_dt, ptr %L_p, align 16
  %dt_is_abs = icmp eq i32 %dt_rc, 2
  br i1 %dt_is_abs, label %item_next, label %m_dt_chk_sca

m_dt_chk_sca:
  %dt_is_sca = icmp eq i32 %dt_rc, 1
  br i1 %dt_is_sca, label %m_dt_sca, label %m_dt_unsc

m_dt_sca:
  %dt_hmd = icmp sge i32 %depth, %max_depth
  %dt_bsb = call i32 @pbrt_spec_is_black(<4 x float> %b0)
  %dt_rsb = call i32 @pbrt_spec_is_black(<4 x float> %ru0)
  %dt_d0 = or i32 %dt_bsb, %dt_rsb
  %dt_d1 = icmp ne i32 %dt_d0, 0
  %dt_stop_sca = or i1 %dt_hmd, %dt_d1
  br i1 %dt_stop_sca, label %item_next, label %m_dt_sca_go

m_dt_sca_go:
  %dt_t_v = load float, ptr %dt_t_a, align 4
  %dt_g_v = load float, ptr %dt_g_a, align 4
  %d1_dt = add nsw i32 %depth, 1
  br label %sca_nee

m_dt_unsc:
  %rl_dt = load <4 x float>, ptr %dt_rl_a, align 16
  store <4 x float> %b0, ptr %b_p, align 16
  store <4 x float> %ru0, ptr %ru_p, align 16
  store <4 x float> %rl_dt, ptr %rl_p, align 16
  %dt_ub = call i32 @pbrt_spec_is_black(<4 x float> %b0)
  %dt_uru = call i32 @pbrt_spec_is_black(<4 x float> %ru0)
  %dt_ud0 = or i32 %dt_ub, %dt_uru
  %dt_ud = icmp ne i32 %dt_ud0, 0
  br i1 %dt_ud, label %item_next, label %unsc_route

m_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_ptr, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, <4 x float> %lams, ptr %iter, ptr %mcache, i32 1)
  br label %seg_loop

seg_loop:
  %Tm_s = phi <4 x float> [ %one4, %m_gen_init ], [ %Tm_zc, %zero_maj_chr ], [ %Tm_end_c, %seg_end_chr ]
  %L_s = phi <4 x float> [ %L0, %m_gen_init ], [ %L_s, %zero_maj_chr ], [ %L_in, %seg_end_chr ]
  %b_s = phi <4 x float> [ %b0, %m_gen_init ], [ %b_s, %zero_maj_chr ], [ %b_in, %seg_end_chr ]
  %ru_s = phi <4 x float> [ %ru0, %m_gen_init ], [ %ru_s, %zero_maj_chr ], [ %ru_in, %seg_end_chr ]
  %rl_s = phi <4 x float> [ %rl0, %m_gen_init ], [ %rl_s, %zero_maj_chr ], [ %rl_in, %seg_end_chr ]
  %mode_s = phi float [ %mode0, %m_gen_init ], [ %mode_s, %zero_maj_chr ], [ %uev, %seg_end_chr ]
  %um_s = phi float [ %um0, %m_gen_init ], [ %um_s, %zero_maj_chr ], [ %um_n, %seg_end_chr ]

  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %st0 = extractvalue %struct.MajorantSeg %seg, 0
  %st1 = extractvalue %struct.MajorantSeg %seg, 1
  %smaj = extractvalue %struct.MajorantSeg %seg, 2
  %sv = extractvalue %struct.MajorantSeg %seg, 3
  %sok = icmp ne i32 %sv, 0
  br i1 %sok, label %chk_maj, label %unscattered

chk_maj:
  %mj0 = extractelement <4 x float> %smaj, i32 0
  %mjz = fcmp ole float %mj0, 0.0
  br i1 %mjz, label %zero_maj_chr, label %seg_prep

zero_maj_chr:
  %dtz = fsub float %st1, %st0
  %ez = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dtz)
  %Tm_zc = fmul <4 x float> %Tm_s, %ez
  br label %seg_loop

seg_prep:
  br label %in_loop

in_loop:
  %tc = phi float [ %st0, %seg_prep ], [ %tn, %null_cont ]
  %Tm_in = phi <4 x float> [ %Tm_s, %seg_prep ], [ %one4, %null_cont ]
  %L_in = phi <4 x float> [ %L_s, %seg_prep ], [ %L_em, %null_cont ]
  %b_in = phi <4 x float> [ %b_s, %seg_prep ], [ %b_nl_g, %null_cont ]
  %ru_in = phi <4 x float> [ %ru_s, %seg_prep ], [ %ru_nl_g, %null_cont ]
  %rl_in = phi <4 x float> [ %rl_s, %seg_prep ], [ %rl_nl_g, %null_cont ]
  %uev = phi float [ %mode_s, %seg_prep ], [ %mode_n, %null_cont ]
  %uin = phi float [ %um_s, %seg_prep ], [ %um_n, %null_cont ]

  %dt = call float @pbrt_sample_exponential(float %uin, float %mj0)
  %tn = fadd float %tc, %dt
  %um_n = call float @pbrt_rng_uniform_f32(ptr %rng)
  %in_s = fcmp olt float %tn, %st1
  br i1 %in_s, label %ev, label %seg_end_chr

ev:
  %bblk = call i32 @pbrt_spec_is_black(<4 x float> %b_in)
  %is_bb = icmp ne i32 %bblk, 0
  br i1 %is_bb, label %term_Lin, label %ev_exp

term_Lin:
  store <4 x float> %L_in, ptr %L_p, align 16
  br label %item_next

ev_exp:
  %dta = fsub float %tn, %tc
  %ea = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dta)
  %Tm_ev = fmul <4 x float> %Tm_in, %ea
  %mp = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med_ptr, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tn, <4 x float> %lams, ptr %tile_acc_d, ptr %tile_acc_t, ptr %mcache)
  %sa = extractvalue %struct.MediumProps %mp, 0
  %ss = extractvalue %struct.MediumProps %mp, 1
  %le = extractvalue %struct.MediumProps %mp, 2
  %gm = extractvalue %struct.MediumProps %mp, 3

  ; Emission
  %dlt = icmp slt i32 %depth, %max_depth
  %leb = call i32 @pbrt_spec_is_black(<4 x float> %le)
  %hle = icmp eq i32 %leb, 0
  %do_em = and i1 %dlt, %hle
  br i1 %do_em, label %em_gen, label %pick_ev

em_gen:
  %tme0 = extractelement <4 x float> %Tm_ev, i32 0
  %pem = fmul float %mj0, %tme0
  %peok = fcmp ogt float %pem, 0.0
  br i1 %peok, label %em_calc, label %pick_ev
em_calc:
  %vpem = call <4 x float> @wf_splat4(float %pem)
  %re0 = fmul <4 x float> %ru_in, %smaj
  %re1 = fmul <4 x float> %re0, %Tm_ev
  %re = fdiv <4 x float> %re1, %vpem
  %re_avg = call float @pbrt_spec_avg(<4 x float> %re)
  %reok = fcmp ogt float %re_avg, 0.0
  br i1 %reok, label %em_acc, label %pick_ev
em_acc:
  %eden = fmul float %pem, %re_avg
  %vre = call <4 x float> @wf_splat4(float %eden)
  %bsa = fmul <4 x float> %b_in, %sa
  %em0 = fmul <4 x float> %bsa, %Tm_ev
  %em1 = fmul <4 x float> %em0, %le
  %em2 = fdiv <4 x float> %em1, %vre
  %L_em_v = fadd <4 x float> %L_in, %em2
  br label %pick_ev

pick_ev:
  %L_em = phi <4 x float> [ %L_in, %ev_exp ], [ %L_in, %em_gen ], [ %L_in, %em_calc ], [ %L_em_v, %em_acc ]
  %sa0 = extractelement <4 x float> %sa, i32 0
  %ss0 = extractelement <4 x float> %ss, i32 0
  %event = call i32 @pbrt_medium_event_mode(float %sa0, float %ss0, float %mj0, float %uev)
  %is_abs = icmp eq i32 %event, 0
  br i1 %is_abs, label %term_Lem, label %chk_sca

term_Lem:
  store <4 x float> %L_em, ptr %L_p, align 16
  br label %item_next

chk_sca:
  %is_sca = icmp eq i32 %event, 1
  br i1 %is_sca, label %do_sca, label %do_null

do_sca:
  store <4 x float> %L_em, ptr %L_p, align 16
  %hmd = icmp sge i32 %depth, %max_depth
  br i1 %hmd, label %item_next, label %sca_gen
sca_gen:
  %d1 = add nsw i32 %depth, 1
  %tms0 = extractelement <4 x float> %Tm_ev, i32 0
  %psc = fmul float %tms0, %ss0
  %psok = fcmp ogt float %psc, 0.0
  br i1 %psok, label %sca_gen_ok, label %item_next
sca_gen_ok:
  %vpsc = call <4 x float> @wf_splat4(float %psc)
  %tmss = fmul <4 x float> %Tm_ev, %ss
  %srat = fdiv <4 x float> %tmss, %vpsc
  %b_sc = fmul <4 x float> %b_in, %srat
  %ru_sc = fmul <4 x float> %ru_in, %srat
  %bsb = call i32 @pbrt_spec_is_black(<4 x float> %b_sc)
  %rsb = call i32 @pbrt_spec_is_black(<4 x float> %ru_sc)
  %dead0 = or i32 %bsb, %rsb
  %dead = icmp ne i32 %dead0, 0
  br i1 %dead, label %item_next, label %sca_nee

sca_nee:
  %mt_sca = phi float [ %tn, %sca_gen_ok ], [ %dt_t_v, %m_dt_sca_go ]
  %gm_sca = phi float [ %gm, %sca_gen_ok ], [ %dt_g_v, %m_dt_sca_go ]
  %b_sc_f = phi <4 x float> [ %b_sc, %sca_gen_ok ], [ %b0, %m_dt_sca_go ]
  %ru_sc_f = phi <4 x float> [ %ru_sc, %sca_gen_ok ], [ %ru0, %m_dt_sca_go ]
  %d1_f = phi i32 [ %d1, %sca_gen_ok ], [ %d1_dt, %m_dt_sca_go ]
  %mdp_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd_n, float %mt_sca)
  %mpt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %mdp_s)
  ; SampleT_maj normalizes a copy for distance, but its callback sees -ray.d.
  %wo_m = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  call void @wf_start_bounce(ptr %st, i32 %sample_idx, i32 %stride, i32 %depth)
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %has_l0 = icmp sgt i32 %n_lights, 0
  %has_l1 = icmp ne ptr %lights, null
  %has_l = and i1 %has_l0, %has_l1
  br i1 %has_l, label %med_nee_q, label %med_phase

med_nee_q:
  %pick_lid = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %lsamp, %struct.Vec3f %mpt, %struct.Vec3f zeroinitializer, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick_lid, 0
  %p_l = load float, ptr %p_l_a, align 4
  %lok0 = icmp sge i32 %lid, 0
  %lok0b = icmp slt i32 %lid, %n_lights
  %lok1 = fcmp ogt float %p_l, 0.0
  %lok0a = and i1 %lok0, %lok0b
  %lok = and i1 %lok0a, %lok1
  br i1 %lok, label %med_nee_li, label %med_phase
med_nee_li:
  %lid64 = sext i32 %lid to i64
  %lt = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %lid64
  %u_lt = extractvalue { i32, float } %pick_lid, 1
  %ls = call %struct.LightLiSample @pbrt_path_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %mpt, %struct.Vec3f zeroinitializer, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_dl = extractvalue %struct.LightLiSample %ls, 4
  %ls_v = extractvalue %struct.LightLiSample %ls, 5
  %vok = icmp ne i32 %ls_v, 0
  %lpok = fcmp ogt float %ls_pdf, 0.0
  %lb = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %nlb = icmp eq i32 %lb, 0
  %ok0 = and i1 %vok, %lpok
  %ok1 = and i1 %ok0, %nlb
  br i1 %ok1, label %med_nee_push, label %med_phase
med_nee_push:
  %dw = call float @pbrt_vec3_dot(%struct.Vec3f %wo_m, %struct.Vec3f %ls_wi)
  %phv = call float @pbrt_hg_p(float %dw, float %gm_sca)
  %phok = fcmp ogt float %phv, 0.0
  br i1 %phok, label %med_nee_emit, label %med_phase
med_nee_emit:
  %vphv = call <4 x float> @wf_splat4(float %phv)
  %num0 = fmul <4 x float> %b_sc_f, %vphv
  %num = fmul <4 x float> %num0, %ls_L
  %pl_tot = fmul float %p_l, %ls_pdf
  %srd = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ls_pl, %struct.Vec3f %mpt)
  call void @wf_enqueue_shadow(ptr %sh_q, ptr %n_sh_p, i32 %pid, i32 %depth, %struct.Vec3f %mpt, %struct.Vec3f %srd, float f0x3F7FF972, i32 %med_id, <4 x float> %num, <4 x float> %ru_sc_f, float %pl_tot, float %phv, i32 %ls_dl)
  br label %med_phase

med_phase:
  ; HG ignores indirect.uc, but the dimension is reserved.
  %uc_ph = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_ph = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %u_rr = call float @pbrt_sampler_get_1d(ptr %samp)
  %pdf_ph = call float @pbrt_hg_sample(%struct.Vec3f %wo_m, float %gm_sca, %struct.Vec2f %u_ph, ptr %wi_ph_a)
  %ok_ph = fcmp ogt float %pdf_ph, 0.0
  br i1 %ok_ph, label %med_push_next, label %item_next

med_push_next:
  %wi_sc = load %struct.Vec3f, ptr %wi_ph_a, align 4
  %vph = call <4 x float> @wf_splat4(float %pdf_ph)
  %rl_sc = fdiv <4 x float> %ru_sc_f, %vph
  %phase_product = fmul <4 x float> %b_sc_f, %vph
  %phase_beta = fdiv <4 x float> %phase_product, %vph
  %eta_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 8
  %eta = load float, ptr %eta_p, align 4
  %roulette = icmp sge i32 %depth, 1
  %survivor = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %phase_beta, <4 x float> %ru_sc_f, float %eta, i1 %roulette, float %u_rr)
  %black = call i32 @pbrt_spec_is_black(<4 x float> %survivor)
  %continue = icmp eq i32 %black, 0
  br i1 %continue, label %med_enqueue, label %item_next
med_enqueue:
  store <4 x float> %survivor, ptr %b_p, align 16
  store <4 x float> %ru_sc_f, ptr %ru_p, align 16
  store <4 x float> %rl_sc, ptr %rl_p, align 16
  store i32 2, ptr %sp_p, align 4 ; spec_b=0, any_non_spec=1 (bit 1)
  store i32 %d1_f, ptr %dp_p, align 4
  store i32 0, ptr %nc_p, align 4
  store %struct.Vec3f %mpt, ptr %pp_p, align 4
  %prev_o_slot = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 20
  store %struct.Vec3f %mpt, ptr %prev_o_slot, align 4
  %pns_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 17
  store %struct.Vec3f zeroinitializer, ptr %pns_p, align 4
  store %struct.Vec3f zeroinitializer, ptr %pn_p, align 4

  %nn = load i32, ptr %n_next_p, align 4
  %nn1 = add nuw nsw i32 %nn, 1
  store i32 %nn1, ptr %n_next_p, align 4
  %nn64 = sext i32 %nn to i64
  %nq = getelementptr inbounds %struct.WfRayItem, ptr %next_q, i64 %nn64
  %nq0 = getelementptr inbounds %struct.WfRayItem, ptr %nq, i64 0, i32 0
  %nq1 = getelementptr inbounds %struct.WfRayItem, ptr %nq, i64 0, i32 1
  %nq2 = getelementptr inbounds %struct.WfRayItem, ptr %nq, i64 0, i32 2
  %nq3 = getelementptr inbounds %struct.WfRayItem, ptr %nq, i64 0, i32 3
  store i32 %pid, ptr %nq0, align 4
  store %struct.Vec3f %mpt, ptr %nq1, align 4
  store %struct.Vec3f %wi_sc, ptr %nq2, align 4
  store i32 %med_id, ptr %nq3, align 4
  br label %item_next

do_null:
  %stn = fsub <4 x float> %smaj, %sa
  %sn0 = fsub <4 x float> %stn, %ss
  %sn = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn0)
  %tmn0 = extractelement <4 x float> %Tm_ev, i32 0
  %sn_c0 = extractelement <4 x float> %sn, i32 0
  %pnl = fmul float %tmn0, %sn_c0
  %pnlok = fcmp ogt float %pnl, 0.0
  br i1 %pnlok, label %null_upd, label %term_Lem
null_upd:
  %vpnl = call <4 x float> @wf_splat4(float %pnl)
  %tmsn = fmul <4 x float> %Tm_ev, %sn
  %tmmj = fmul <4 x float> %Tm_ev, %smaj
  %rsn = fdiv <4 x float> %tmsn, %vpnl
  %rmj = fdiv <4 x float> %tmmj, %vpnl
  %b_nl_g = fmul <4 x float> %b_in, %rsn
  %ru_nl_g = fmul <4 x float> %ru_in, %rsn
  %rl_nl_g = fmul <4 x float> %rl_in, %rmj
  %bnb = call i32 @pbrt_spec_is_black(<4 x float> %b_nl_g)
  %rnb = call i32 @pbrt_spec_is_black(<4 x float> %ru_nl_g)
  %nd0 = or i32 %bnb, %rnb
  %nd = icmp ne i32 %nd0, 0
  br i1 %nd, label %term_Lem, label %null_cont
null_cont:
  %mode_n = call float @pbrt_rng_uniform_f32(ptr %rng)
  br label %in_loop

seg_end_chr:
  %dte = fsub float %st1, %tc
  %ee = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dte)
  %Tm_end_c = fmul <4 x float> %Tm_in, %ee
  br label %seg_loop

unscattered:
  store <4 x float> %L_s, ptr %L_p, align 16
  %tmu0 = extractelement <4 x float> %Tm_s, i32 0
  %tmuz = fcmp ule float %tmu0, 0.0
  br i1 %tmuz, label %item_next, label %unsc_upd

unsc_upd:
  %vtmu = call <4 x float> @wf_splat4(float %tmu0)
  %urat = fdiv <4 x float> %Tm_s, %vtmu
  %bu = fmul <4 x float> %b_s, %urat
  %ruu = fmul <4 x float> %ru_s, %urat
  %rlu = fmul <4 x float> %rl_s, %urat
  store <4 x float> %bu, ptr %b_p, align 16
  store <4 x float> %ruu, ptr %ru_p, align 16
  store <4 x float> %rlu, ptr %rl_p, align 16
  %bu_blk = call i32 @pbrt_spec_is_black(<4 x float> %bu)
  %ruu_blk = call i32 @pbrt_spec_is_black(<4 x float> %ruu)
  %unsc_dead0 = or i32 %bu_blk, %ruu_blk
  %unsc_dead = icmp ne i32 %unsc_dead0, 0
  br i1 %unsc_dead, label %item_next, label %unsc_route
unsc_route:
  br i1 %is_hit, label %unsc_hit, label %unsc_miss

unsc_hit:
  %nh = load i32, ptr %n_hit_p, align 4
  %nh1 = add nuw nsw i32 %nh, 1
  store i32 %nh1, ptr %n_hit_p, align 4
  %nh64 = sext i32 %nh to i64
  %hq = getelementptr inbounds %struct.WfHitItem, ptr %hit_q, i64 %nh64
  call void @llvm.memcpy.p0.p0.i64(ptr align 4 %hq, ptr align 4 %mq, i64 ptrtoint (ptr getelementptr (%struct.WfHitItem, ptr null, i64 1) to i64), i1 false)
  br label %item_next

unsc_miss:
  ; Portal emission is evaluated at the escaped ray's actual origin.
  ; This terminal path no longer needs the launch point for area MIS.
  %miss_o = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 20
  store %struct.Vec3f %ro, ptr %miss_o, align 4
  %nms = load i32, ptr %n_miss_p, align 4
  %nms1 = add nuw nsw i32 %nms, 1
  store i32 %nms1, ptr %n_miss_p, align 4
  %nms64 = sext i32 %nms to i64
  %msp = getelementptr inbounds i32, ptr %miss_q, i64 %nms64
  store i32 %pid, ptr %msp, align 4
  br label %item_next

item_next:
  %i1 = add nuw nsw i32 %i, 1
  br label %item_loop

ret:
  ret void
}

; ============================================================================
; Stage 4: EvaluateMiss (Infinite Lights)
; ============================================================================

; Escaped rays weight the path by the light choice before the directional
; PDF. Area hits combine the two scalar densities first.
define dso_local float @pbrt_wavefront_escaped_density(<4 x float> %ru, <4 x float> %rl, float %pmf, float %pdf_li) nounwind memory(none) {
entry:
  %choice = call <4 x float> @wf_splat4(float %pmf)
  %direction = call <4 x float> @wf_splat4(float %pdf_li)
  %chosen = fmul <4 x float> %rl, %choice
  %weighted = fmul <4 x float> %chosen, %direction
  %sum = fadd <4 x float> %ru, %weighted
  %den = call float @pbrt_spec_avg(<4 x float> %sum)
  ret float %den
}

define internal void @wf_stage_eval_miss(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %states, ptr noalias readonly captures(none) %miss_q, i32 %n_miss) nounwind {
entry:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lsamp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4
  %no_inf0 = icmp sle i32 %n_inf, 0
  %no_inf1 = icmp eq ptr %inf_ids, null
  %no_inf2 = icmp eq ptr %lights, null
  %no_inf01 = or i1 %no_inf0, %no_inf1
  %no_inf = or i1 %no_inf01, %no_inf2
  br i1 %no_inf, label %ret, label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i32 %i, %n_miss
  br i1 %done, label %ret, label %step

step:
  %i64 = sext i32 %i to i64
  %pp = getelementptr i32, ptr %miss_q, i64 %i64
  %pid = load i32, ptr %pp, align 4
  %pid64 = sext i32 %pid to i64
  %st = getelementptr %struct.WfPathState, ptr %states, i64 %pid64
  %swl_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 3
  %L_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 4
  %b_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 5
  %ru_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 6
  %rl_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 7
  %sp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 9
  %dp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 10
  %pp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 12
  %pn_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 13
  %rd_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 14

  %swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %L0 = load <4 x float>, ptr %L_p, align 16
  %beta = load <4 x float>, ptr %b_p, align 16
  %ru = load <4 x float>, ptr %ru_p, align 16
  %rl = load <4 x float>, ptr %rl_p, align 16
  %sp_raw_m = load i32, ptr %sp_p, align 4
  %spec_b = and i32 %sp_raw_m, 1
  %depth = load i32, ptr %dp_p, align 4
  %prev_p = load %struct.Vec3f, ptr %pp_p, align 4
  %prev_n = load %struct.Vec3f, ptr %pn_p, align 4
  %ro_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 20
  %ro = load %struct.Vec3f, ptr %ro_p, align 4
  %rd = load %struct.Vec3f, ptr %rd_p, align 4
  br label %inf_loop

inf_loop:
  %ii = phi i32 [ 0, %step ], [ %ii1, %inf_next ]
  %Lc = phi <4 x float> [ zeroinitializer, %step ], [ %Lc1, %inf_next ]
  %id = icmp sge i32 %ii, %n_inf
  br i1 %id, label %store_L, label %inf_step

inf_step:
  %ii64 = sext i32 %ii to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ge0 = icmp sge i32 %ilid, 0
  %il_lt = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ge0, %il_lt
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %il64 = sext i32 %ilid to i64
  %ilt = getelementptr %struct.PbrtLight, ptr %lights, i64 %il64
  %Le = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %ib = call i32 @pbrt_spec_is_black(<4 x float> %Le)
  %is_ib = icmp ne i32 %ib, 0
  br i1 %is_ib, label %inf_next, label %inf_w

inf_w:
  %d0 = icmp eq i32 %depth, 0
  %sb = icmp ne i32 %spec_b, 0
  %nmis = or i1 %d0, %sb
  br i1 %nmis, label %nomis, label %mis
nomis:
  %den0 = call float @pbrt_spec_avg(<4 x float> %ru)
  br label %inf_add
mis:
  %pl = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %ilid)
  %lpdf = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1, %struct.Vec2f zeroinitializer)
  %den1 = call float @pbrt_wavefront_escaped_density(<4 x float> %ru, <4 x float> %rl, float %pl, float %lpdf)
  br label %inf_add
inf_add:
  %den = phi float [ %den0, %nomis ], [ %den1, %mis ]
  %dok = fcmp ogt float %den, 0.0
  br i1 %dok, label %inf_acc, label %inf_next
inf_acc:
  %vden = call <4 x float> @wf_splat4(float %den)
  %c0 = fmul <4 x float> %beta, %Le
  %c = fdiv <4 x float> %c0, %vden
  %La = fadd <4 x float> %Lc, %c
  br label %inf_next
inf_next:
  %Lc1 = phi <4 x float> [ %Lc, %inf_step ], [ %Lc, %inf_eval ], [ %Lc, %inf_add ], [ %La, %inf_acc ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop

store_L:
  ; Sum the environment lights before adding the earlier bounces.
  %total = fadd <4 x float> %L0, %Lc
  store <4 x float> %total, ptr %L_p, align 16
  br label %next

next:
  %i1 = add i32 %i, 1
  br label %loop

ret:
  ret void
}

; ============================================================================
; Stage 5: EvaluateMaterials (Area Lights, Interface, NEE -> ShadowQueue, BSDF -> NextRayQueue)
; ============================================================================

define internal void @wf_enqueue_shadow(ptr %sh_q, ptr %n_sh_p, i32 %pid, i32 %depth, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm, i32 %smed, <4 x float> %num, <4 x float> %ru, float %pl_tot, float %spdf, i32 %ls_dl) nounwind {
entry:
  %nsh = load i32, ptr %n_sh_p, align 4
  %nsh1 = add i32 %nsh, 1
  store i32 %nsh1, ptr %n_sh_p, align 4
  %nsh64 = sext i32 %nsh to i64
  %sh = getelementptr %struct.WfShadowItem, ptr %sh_q, i64 %nsh64
  %sf0 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 0
  %sf1 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 1
  %sf2 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 2
  %sf3 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 3
  %sf4 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 4
  %sf6 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 6
  %sf7 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 7
  %sf8 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 8
  %sf9 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 9
  %sf10 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 10
  store i32 %pid, ptr %sf0, align 4
  store %struct.Vec3f %sro, ptr %sf1, align 4
  store %struct.Vec3f %srd, ptr %sf2, align 4
  store float %stm, ptr %sf3, align 4
  store i32 %smed, ptr %sf4, align 4
  store <4 x float> %num, ptr %sf6, align 16
  store <4 x float> %ru, ptr %sf7, align 16
  store float %pl_tot, ptr %sf8, align 4
  store float %spdf, ptr %sf9, align 4
  store i32 %ls_dl, ptr %sf10, align 4
  %sf11 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 11
  store i32 %depth, ptr %sf11, align 4
  ret void
}

; Disk::PDF and Cylinder::PDF intersect the light with -si.wo. In vacuum
; normalization can change that direction, and a null surface can shift
; the traced ray. Keep the launch origin across transparent boundaries.
define dso_local float @pbrt_wavefront_area_pdf(ptr %light, ptr %meshes, ptr %si, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec3f %origin, %struct.Vec3f %wi) nounwind {
entry:
  %hit = alloca %struct.SurfaceInteraction, align 32
  %sh_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %shape = load ptr, ptr %sh_p, align 8
  %mesh = icmp eq ptr %shape, null
  br i1 %mesh, label %eval, label %kind
kind:
  %tag = load i32, ptr %shape, align 4
  %disk = icmp eq i32 %tag, 1
  %cylinder = icmp eq i32 %tag, 2
  %query = or i1 %disk, %cylinder
  br i1 %query, label %intersect, label %eval
intersect:
  %ok = call i32 @pbrt_shape_intersect(ptr %shape, i32 -1, %struct.Vec3f %origin, %struct.Vec3f %wi, float f0x7F800000, ptr %hit)
  %miss = icmp eq i32 %ok, 0
  br i1 %miss, label %zero, label %eval
zero:
  ret float 0.0
eval:
  %sample = phi ptr [ %si, %entry ], [ %si, %kind ], [ %hit, %intersect ]
  %np = getelementptr %struct.SurfaceInteraction, ptr %sample, i64 0, i32 3
  %uvp = getelementptr %struct.SurfaceInteraction, ptr %sample, i64 0, i32 7
  %fp = getelementptr %struct.SurfaceInteraction, ptr %sample, i64 0, i32 12
  %hp = load %struct.Vec3f, ptr %sample, align 4
  %hn = load %struct.Vec3f, ptr %np, align 4
  %uv = load %struct.Vec2f, ptr %uvp, align 4
  %face = load i32, ptr %fp, align 4
  %pdf = call float @pbrt_path_area_pdf(ptr %light, ptr %meshes, i32 %face, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec3f %hp, %struct.Vec3f %hn, %struct.Vec3f %wi, %struct.Vec2f %uv)
  ret float %pdf
}

define internal void @wf_enqueue_surface(ptr %st, i32 %pid, i32 %depth, ptr %si, %struct.Vec3f %ls_n, %struct.Vec3f %bs_wi, <4 x float> %beta_fin, <4 x float> %ru, <4 x float> %rl_new, float %es_new, i32 %sp_new, ptr %next_q, ptr %n_next_p) nounwind {
entry:
  %b_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 5
  %ru_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 6
  %rl_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 7
  %es_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 8
  %sp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 9
  %dp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 10
  %nc_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 11
  %pp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 12
  %pn_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 13
  %depth1 = add i32 %depth, 1
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_ns = load %struct.Vec3f, ptr %ns_p, align 4
  store <4 x float> %ru, ptr %ru_p, align 16
  store <4 x float> %beta_fin, ptr %b_p, align 16
  store <4 x float> %rl_new, ptr %rl_p, align 16
  store float %es_new, ptr %es_p, align 4
  store i32 %sp_new, ptr %sp_p, align 4
  store i32 %depth1, ptr %dp_p, align 4
  store i32 0, ptr %nc_p, align 4
  store %struct.Vec3f %si_p, ptr %pp_p, align 4
  %pns_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 17
  store %struct.Vec3f %si_ns, ptr %pns_p, align 4
  store %struct.Vec3f %ls_n, ptr %pn_p, align 4

  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %prev_o_slot = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 20
  store %struct.Vec3f %nro, ptr %prev_o_slot, align 4
  %nrd = extractvalue %struct.Ray %nray, 1
  %nmed = extractvalue %struct.Ray %nray, 3

  %nn = load i32, ptr %n_next_p, align 4
  %nn1 = add i32 %nn, 1
  store i32 %nn1, ptr %n_next_p, align 4
  %nn64 = sext i32 %nn to i64
  %nq = getelementptr %struct.WfRayItem, ptr %next_q, i64 %nn64
  %nq0 = getelementptr %struct.WfRayItem, ptr %nq, i64 0, i32 0
  %nq1 = getelementptr %struct.WfRayItem, ptr %nq, i64 0, i32 1
  %nq2 = getelementptr %struct.WfRayItem, ptr %nq, i64 0, i32 2
  %nq3 = getelementptr %struct.WfRayItem, ptr %nq, i64 0, i32 3
  store i32 %pid, ptr %nq0, align 4
  store %struct.Vec3f %nro, ptr %nq1, align 4
  store %struct.Vec3f %nrd, ptr %nq2, align 4
  store i32 %nmed, ptr %nq3, align 4
  ret void
}

; A subsurface transmission reuses this bounce's direct, indirect and
; roulette samples. Three new dimensions choose the probe segment.
define internal void @wf_scatter_subsurface(ptr %sc, ptr %st, i32 %pid, i32 %depth, ptr %si, ptr %mp, i32 %mat_id, <4 x float> %lams, <4 x float> %beta_fin, <4 x float> %ru, float %es_new, float %u_ls, %struct.Vec2f %u_l2, %struct.Vec2f %u_bs, float %u_rr, ptr %sh_q, ptr %n_sh_p, ptr %next_q, ptr %n_next_p) nounwind {
entry:
  %path_time_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 19
  %ray_time = load float, ptr %path_time_p, align 4
  %exit = alloca %struct.SurfaceInteraction, align 32
  %out_beta = alloca <4 x float>, align 32
  %out_ru = alloca <4 x float>, align 32
  %pmf_a = alloca float, align 8
  %pdf_a = alloca float, align 8
  %tm_a = alloca float, align 8
  %normal = alloca %struct.Vec3f, align 8
  %error = alloca %struct.Vec3f, align 8
  %sampler = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 15
  %uc = call float @pbrt_sampler_get_1d(ptr %sampler)
  %u = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %sampler)
  %texs = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %texs, align 8
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %found = call i32 @pbrt_bssrdf_probe_wavefront(ptr %bvh, ptr %mp, i32 %mat_id, ptr %textures, ptr %si, <4 x float> %lams, float %uc, %struct.Vec2f %u, <4 x float> %beta_fin, <4 x float> %ru, ptr %exit, ptr %out_beta, ptr %out_ru, float %ray_time)
  %valid = icmp ne i32 %found, 0
  br i1 %valid, label %scatter, label %done

scatter:
  ; Preserve the medium interface through the probe.
  %in0 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %out0 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %in1 = getelementptr %struct.SurfaceInteraction, ptr %exit, i64 0, i32 13
  %out1 = getelementptr %struct.SurfaceInteraction, ptr %exit, i64 0, i32 14
  %inside = load i32, ptr %in0, align 4
  %outside = load i32, ptr %out0, align 4
  store i32 %inside, ptr %in1, align 4
  store i32 %outside, ptr %out1, align 4
  %weight = load <4 x float>, ptr %out_beta, align 32
  %r_u = load <4 x float>, ptr %out_ru, align 32
  %p = load %struct.Vec3f, ptr %exit, align 4
  %np = getelementptr %struct.SurfaceInteraction, ptr %exit, i64 0, i32 3
  %nsp = getelementptr %struct.SurfaceInteraction, ptr %exit, i64 0, i32 4
  %dup = getelementptr %struct.SurfaceInteraction, ptr %exit, i64 0, i32 17
  %etap = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %n = load %struct.Vec3f, ptr %np, align 4
  %ns = load %struct.Vec3f, ptr %nsp, align 4
  %dpdu = load %struct.Vec3f, ptr %dup, align 4
  %eta = load float, ptr %etap, align 4
  %selector = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %selector, %struct.Vec3f %n, %struct.Vec3f %ns)
  %bs = call %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %u_bs, float %eta)
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %flags = extractvalue %struct.BSDFSample %bs, 3
  %pdf_ok = fcmp ogt float %bs_pdf, 0.0
  %flags_ok = icmp ne i32 %flags, 0
  %bounce = and i1 %pdf_ok, %flags_ok
  br i1 %bounce, label %indirect, label %direct

indirect:
  %f = extractvalue %struct.BSDFSample %bs, 0
  %cos = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %ns)
  %vc = call <4 x float> @wf_splat4(float %cos)
  %vp = call <4 x float> @wf_splat4(float %bs_pdf)
  %product = fmul <4 x float> %weight, %f
  %projected = fmul <4 x float> %product, %vc
  %exit_beta = fdiv <4 x float> %projected, %vp
  %roulette = icmp sgt i32 %depth, 1
  %next_beta = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %exit_beta, <4 x float> %r_u, float %es_new, i1 %roulette, float %u_rr)
  %black = call i32 @pbrt_spec_is_black(<4 x float> %next_beta)
  %survive = icmp eq i32 %black, 0
  br i1 %survive, label %queue, label %direct

queue:
  %r_l = fdiv <4 x float> %r_u, %vp
  call void @wf_enqueue_surface(ptr %st, i32 %pid, i32 %depth, ptr %exit, %struct.Vec3f %ls_n, %struct.Vec3f %bs_wi, <4 x float> %next_beta, <4 x float> %r_u, <4 x float> %r_l, float %es_new, i32 2, ptr %next_q, ptr %n_next_p)
  br label %direct

direct:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lights_p, align 8
  %count = load i32, ptr %count_p, align 4
  %nonnull = icmp ne ptr %lights, null
  %positive = icmp sgt i32 %count, 0
  %any = and i1 %nonnull, %positive
  br i1 %any, label %pick, label %done

pick:
  %light = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %selector, %struct.Vec3f %p, %struct.Vec3f %ls_n, float %u_ls, ptr %pmf_a)
  %id = extractvalue { i32, float } %light, 0
  %remap = extractvalue { i32, float } %light, 1
  %pmf = load float, ptr %pmf_a, align 8
  %in_range = icmp ult i32 %id, %count
  %pmf_ok = fcmp ogt float %pmf, 0.0
  %picked = and i1 %in_range, %pmf_ok
  br i1 %picked, label %sample, label %done

sample:
  %id64 = zext i32 %id to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %id64
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %meshes = load ptr, ptr %meshes_p, align 8
  %ls = call %struct.LightLiSample @pbrt_volpath_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f %u_l2, float %remap, <4 x float> %lams, ptr %normal, ptr %error)
  %radiance = extractvalue %struct.LightLiSample %ls, 0
  %wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %point = extractvalue %struct.LightLiSample %ls, 3
  %ls_dl = extractvalue %struct.LightLiSample %ls, 4
  %status = extractvalue %struct.LightLiSample %ls, 5
  %is_valid = icmp ne i32 %status, 0
  %ok_pdf = fcmp ogt float %ls_pdf, 0.0
  %enabled = and i1 %is_valid, %ok_pdf
  %dark = call i32 @pbrt_spec_is_black(<4 x float> %radiance)
  %lit = icmp eq i32 %dark, 0
  %good = and i1 %enabled, %lit
  br i1 %good, label %evaluate, label %done

evaluate:
  %direct_f = call <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f %ns, %struct.Vec3f %wi, float %eta, ptr %pdf_a)
  %zero = call i32 @pbrt_spec_is_black(<4 x float> %direct_f)
  %nonzero = icmp eq i32 %zero, 0
  br i1 %nonzero, label %shadow, label %done

shadow:
  %cosine = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %ns)
  %cos4 = call <4 x float> @wf_splat4(float %cosine)
  %product_d = fmul <4 x float> %weight, %direct_f
  %projected_d = fmul <4 x float> %product_d, %cos4
  %num = fmul <4 x float> %projected_d, %radiance
  %pl_tot = fmul float %ls_pdf, %pmf
  %spdf = load float, ptr %pdf_a, align 8
  %err = load %struct.Vec3f, ptr %error, align 4
  %nl = load %struct.Vec3f, ptr %normal, align 4
  %ray = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %exit, %struct.Vec3f %point, %struct.Vec3f %err, %struct.Vec3f %nl, ptr %tm_a)
  %sro = extractvalue %struct.Ray %ray, 0
  %srd = extractvalue %struct.Ray %ray, 1
  %smed = extractvalue %struct.Ray %ray, 3
  %stm = load float, ptr %tm_a, align 8
  call void @wf_enqueue_shadow(ptr %sh_q, ptr %n_sh_p, i32 %pid, i32 %depth, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm, i32 %smed, <4 x float> %num, <4 x float> %r_u, float %pl_tot, float %spdf, i32 %ls_dl)
  br label %done

done:
  ret void
}

define internal void @wf_stage_eval_materials(ptr noalias readonly captures(none) %sc, i32 %sample_idx, i32 %stride, ptr noalias captures(none) %states, ptr noalias captures(none) %hit_q, i32 %n_hit, ptr noalias writeonly captures(none) %sh_q, ptr noalias captures(none) %n_sh_p, ptr noalias writeonly captures(none) %next_q, ptr noalias captures(none) %n_next_p, float %diff_scale, ptr readonly captures(none) %cam_md) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %light_n = alloca %struct.Vec3f, align 8
  %light_err = alloca %struct.Vec3f, align 8
  %stmax_a = alloca float, align 4
  %spdf_a = alloca float, align 4
  %b_counts = alloca [12 x i32], align 16
  %h_kinds = alloca [64 x i8], align 16
  %h_order = alloca [64 x i32], align 16
  %vis_origins = alloca [2 x %struct.Vec3f], align 4
  %nee_prep = alloca %struct.PbrtPreparedBSDF, align 16
  %film_g = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %vis_flag_p = getelementptr %struct.PbrtFilm, ptr %film_g, i64 0, i32 8
  %vis_flags = load i32, ptr %vis_flag_p, align 4
  %vis_kind = and i32 %vis_flags, 7
  %gbuffer = icmp eq i32 %vis_kind, 1
  %cam_wf = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %has_wf_diffs = fcmp ogt float %diff_scale, 0.0

  %ik_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %md_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %ei_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ik_v = load i32, ptr %ik_p, align 4
  %ei_v = load i32, ptr %ei_p, align 4
  %ik_le1 = icmp ule i32 %ik_v, 1
  %ei_nz = icmp ne i32 %ei_v, 0
  %reg_b = and i1 %ik_le1, %ei_nz
  %use_reg_cfg = zext i1 %reg_b to i32
  %meshes_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lsamp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 22

  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4

  ; Lightweight 12-bucket counting sort by mat.kind for I-cache/D-cache coherence (n_hit <= 64)
  %ds0 = icmp sgt i32 %n_hit, 1
  %ds1 = icmp sle i32 %n_hit, 64
  %ds2 = icmp ne ptr %mats, null
  %ds01 = and i1 %ds0, %ds1
  %do_sort = and i1 %ds01, %ds2
  br i1 %do_sort, label %sort_init, label %loop

sort_init:
  call void @llvm.memset.p0.i64(ptr align 16 %b_counts, i8 0, i64 48, i1 false)
  br label %sort_cnt

sort_cnt:
  %sk = phi i32 [ 0, %sort_init ], [ %sk1, %sort_cnt_next ]
  %sk_done = icmp sge i32 %sk, %n_hit
  br i1 %sk_done, label %sort_pfx, label %sort_cnt_body
sort_cnt_body:
  %sk64 = zext i32 %sk to i64
  %shq = getelementptr inbounds %struct.WfHitItem, ptr %hit_q, i64 %sk64
  %smi_p = getelementptr inbounds %struct.WfHitItem, ptr %shq, i64 0, i32 5, i32 9
  %smi = load i32, ptr %smi_p, align 4
  %smi_ok0 = icmp sge i32 %smi, 0
  %smi_ok1 = icmp slt i32 %smi, %n_mats
  %smi_ok = and i1 %smi_ok0, %smi_ok1
  br i1 %smi_ok, label %sort_load_mk, label %sort_cnt_next
sort_load_mk:
  %smi64 = sext i32 %smi to i64
  %smp_s = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %smi64
  %smk_raw = load i32, ptr %smp_s, align 4
  %smk_ok = icmp ult i32 %smk_raw, 12
  %smk_cl = select i1 %smk_ok, i32 %smk_raw, i32 6
  br label %sort_cnt_next
sort_cnt_next:
  %sb = phi i32 [ 6, %sort_cnt_body ], [ %smk_cl, %sort_load_mk ]
  %sb8 = trunc i32 %sb to i8
  %hk_p = getelementptr inbounds [64 x i8], ptr %h_kinds, i64 0, i64 %sk64
  store i8 %sb8, ptr %hk_p, align 1
  %sb64 = zext i32 %sb to i64
  %bc_p = getelementptr inbounds [12 x i32], ptr %b_counts, i64 0, i64 %sb64
  %bc_v = load i32, ptr %bc_p, align 4
  %bc_v1 = add nuw nsw i32 %bc_v, 1
  store i32 %bc_v1, ptr %bc_p, align 4
  %sk1 = add nuw nsw i32 %sk, 1
  br label %sort_cnt

sort_pfx:
  %pb = phi i32 [ 0, %sort_cnt ], [ %pb1, %sort_pfx_step ]
  %poff = phi i32 [ 0, %sort_cnt ], [ %poff1, %sort_pfx_step ]
  %pb_done = icmp sge i32 %pb, 12
  br i1 %pb_done, label %sort_scat, label %sort_pfx_step
sort_pfx_step:
  %pb64 = zext i32 %pb to i64
  %pbc_p = getelementptr inbounds [12 x i32], ptr %b_counts, i64 0, i64 %pb64
  %pbc_v = load i32, ptr %pbc_p, align 4
  store i32 %poff, ptr %pbc_p, align 4
  %poff1 = add nuw nsw i32 %poff, %pbc_v
  %pb1 = add nuw nsw i32 %pb, 1
  br label %sort_pfx

sort_scat:
  %sc_i = phi i32 [ 0, %sort_pfx ], [ %sc_i1, %sort_scat_step ]
  %sc_done = icmp sge i32 %sc_i, %n_hit
  br i1 %sc_done, label %loop, label %sort_scat_step
sort_scat_step:
  %sc64 = zext i32 %sc_i to i64
  %shk_p = getelementptr inbounds [64 x i8], ptr %h_kinds, i64 0, i64 %sc64
  %shk8 = load i8, ptr %shk_p, align 1
  %shk64 = zext i8 %shk8 to i64
  %sbc_p = getelementptr inbounds [12 x i32], ptr %b_counts, i64 0, i64 %shk64
  %spos = load i32, ptr %sbc_p, align 4
  %spos1 = add nuw nsw i32 %spos, 1
  store i32 %spos1, ptr %sbc_p, align 4
  %spos64 = zext i32 %spos to i64
  %sho_p = getelementptr inbounds [64 x i32], ptr %h_order, i64 0, i64 %spos64
  store i32 %sc_i, ptr %sho_p, align 4
  %sc_i1 = add nuw nsw i32 %sc_i, 1
  br label %sort_scat

loop:
  %i = phi i32 [ 0, %entry ], [ 0, %sort_scat ], [ %i1, %next ]
  %done = icmp sge i32 %i, %n_hit
  br i1 %done, label %ret, label %step

step:
  %i64 = sext i32 %i to i64
  br i1 %do_sort, label %step_ord, label %step_go
step_ord:
  %ord_p = getelementptr inbounds [64 x i32], ptr %h_order, i64 0, i64 %i64
  %hi_s = load i32, ptr %ord_p, align 4
  br label %step_go
step_go:
  %hi = phi i32 [ %i, %step ], [ %hi_s, %step_ord ]
  %hi64 = sext i32 %hi to i64
  %hq = getelementptr inbounds %struct.WfHitItem, ptr %hit_q, i64 %hi64
  %h0 = getelementptr inbounds %struct.WfHitItem, ptr %hq, i64 0, i32 0
  %h2 = getelementptr inbounds %struct.WfHitItem, ptr %hq, i64 0, i32 2
  %h3 = getelementptr inbounds %struct.WfHitItem, ptr %hq, i64 0, i32 3
  %si = getelementptr inbounds %struct.WfHitItem, ptr %hq, i64 0, i32 5
  %pid = load i32, ptr %h0, align 4
  %rd = load %struct.Vec3f, ptr %h2, align 4
  %hit_med = load i32, ptr %h3, align 4

  %pid64 = sext i32 %pid to i64
  %st = getelementptr %struct.WfPathState, ptr %states, i64 %pid64
  %time_slot = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 19
  %diff_time = load float, ptr %time_slot, align 4
  %mix = call { %struct.TextureDiffs, i1 } @pbrt_wavefront_prepare_hit(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, ptr %cam_wf, ptr %cam_md, float %diff_scale, float %diff_time, %struct.Vec3f %rd, i32 %hit_med)
  %swl_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 3
  %L_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 4
  %b_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 5
  %ru_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 6
  %rl_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 7
  %es_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 8
  %sp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 9
  %dp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 10
  %nc_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 11
  %pp_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 12
  %pn_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 13
  %samp = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 15

  %swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %L0 = load <4 x float>, ptr %L_p, align 16
  %beta = load <4 x float>, ptr %b_p, align 16
  %ru = load <4 x float>, ptr %ru_p, align 16
  %rl = load <4 x float>, ptr %rl_p, align 16
  %eta_sc = load float, ptr %es_p, align 4
  %sp_flags = load i32, ptr %sp_p, align 4
  %spec_b = and i32 %sp_flags, 1
  %any_ns_sh = lshr i32 %sp_flags, 1
  %any_ns = and i32 %any_ns_sh, 1
  %depth = load i32, ptr %dp_p, align 4
  %prev_p = load %struct.Vec3f, ptr %pp_p, align 4

  %sip_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %siwo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %sin_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %siuv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %simat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %sial_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %sitri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  %si_p = load %struct.Vec3f, ptr %sip_p, align 4
  %si_wo = load %struct.Vec3f, ptr %siwo_p, align 4
  %si_n = load %struct.Vec3f, ptr %sin_p, align 4
  %si_uv = load %struct.Vec2f, ptr %siuv_p, align 4
  %mat_id = load i32, ptr %simat_p, align 4
  %al_id = load i32, ptr %sial_p, align 4
  %si_tri = load i32, ptr %sitri_p, align 4

  ; Area light emission
  %has_al0 = icmp sge i32 %al_id, 0
  %has_al1 = icmp slt i32 %al_id, %n_lights
  %has_al2 = icmp ne ptr %lights, null
  %has_al01 = and i1 %has_al0, %has_al1
  %has_al = and i1 %has_al01, %has_al2
  br i1 %has_al, label %eval_al, label %after_al
eval_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_al = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ablk = call i32 @pbrt_spec_is_black(<4 x float> %Le_al)
  %is_ab = icmp ne i32 %ablk, 0
  br i1 %is_ab, label %after_al, label %al_w
al_w:
  %d0a = icmp eq i32 %depth, 0
  %sba = icmp ne i32 %spec_b, 0
  %nma = or i1 %d0a, %sba
  br i1 %nma, label %al_nomis, label %al_mis
al_nomis:
  %den_a0 = call float @pbrt_spec_avg(<4 x float> %ru)
  br label %al_add
al_mis:
  %prev_ns_slot = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 17
  %prev_ns = load %struct.Vec3f, ptr %prev_ns_slot, align 4
  %prev_n_al = load %struct.Vec3f, ptr %pn_p, align 4
  %pla = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n_al, i32 %al_id)
  %area_wi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %si_wo)
  %prev_o_slot = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 20
  %prev_o = load %struct.Vec3f, ptr %prev_o_slot, align 4
  %lpdfa = call float @pbrt_wavefront_area_pdf(ptr %alt, ptr %meshes, ptr %si, %struct.Vec3f %prev_p, %struct.Vec3f %prev_ns, %struct.Vec3f %prev_o, %struct.Vec3f %area_wi)
  %pdfla = fmul float %pla, %lpdfa
  %vpla = call <4 x float> @wf_splat4(float %pdfla)
  %rla = fmul <4 x float> %rl, %vpla
  %rsa = fadd <4 x float> %ru, %rla
  %den_a1 = call float @pbrt_spec_avg(<4 x float> %rsa)
  br label %al_add
al_add:
  %den_a = phi float [ %den_a0, %al_nomis ], [ %den_a1, %al_mis ]
  %daok = fcmp ogt float %den_a, 0.0
  br i1 %daok, label %al_acc, label %after_al
al_acc:
  %vda = call <4 x float> @wf_splat4(float %den_a)
  %ca0 = fmul <4 x float> %beta, %Le_al
  %ca = fdiv <4 x float> %ca0, %vda
  %L_al = fadd <4 x float> %L0, %ca
  store <4 x float> %L_al, ptr %L_p, align 16
  br label %after_al

after_al:
  ; Interface material pass-through (kind == 6 or out-of-range mat_id)
  %mok0 = icmp ne ptr %mats, null
  %mok1 = icmp sge i32 %mat_id, 0
  %mok2 = icmp slt i32 %mat_id, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %iface_push
chk_mk:
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %mat_id
  %mk = load i32, ptr %mp, align 4
  %is_if = icmp eq i32 %mk, 6
  br i1 %is_if, label %iface_push, label %chk_depth
iface_push:
  store i32 1, ptr %nc_p, align 4
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %imed = extractvalue %struct.Ray %iray, 3
  %nni = load i32, ptr %n_next_p, align 4
  %nni1 = add i32 %nni, 1
  store i32 %nni1, ptr %n_next_p, align 4
  %nni64 = sext i32 %nni to i64
  %nqi = getelementptr %struct.WfRayItem, ptr %next_q, i64 %nni64
  %ni0 = getelementptr %struct.WfRayItem, ptr %nqi, i64 0, i32 0
  %ni1 = getelementptr %struct.WfRayItem, ptr %nqi, i64 0, i32 1
  %ni2 = getelementptr %struct.WfRayItem, ptr %nqi, i64 0, i32 2
  %ni3 = getelementptr %struct.WfRayItem, ptr %nqi, i64 0, i32 3
  store i32 %pid, ptr %ni0, align 4
  store %struct.Vec3f %iro, ptr %ni1, align 4
  store %struct.Vec3f %rd, ptr %ni2, align 4
  store i32 %imed, ptr %ni3, align 4
  br label %next

chk_depth:
  %hmd = icmp sge i32 %depth, %max_depth
  br i1 %hmd, label %next, label %do_nee

do_nee:
  ; Dispersive dielectric eta -> TerminateSecondary() on WfPathState.swl in-place
  %f12_mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %f12_mv = load i32, ptr %f12_mp, align 4
  %has_sp_e0 = and i32 %f12_mv, 65280
  %has_sp_e = icmp ne i32 %has_sp_e0, 0
  %has_sp_ex = call i1 @llvm.expect.i1(i1 %has_sp_e, i1 false)
  br i1 %has_sp_ex, label %wf_term_sec, label %wf_after_term_sec
wf_term_sec:
  call void @pbrt_swl_terminate_secondary_ptr(ptr %swl_p)
  br label %wf_after_term_sec
wf_after_term_sec:
  %do_reg = and i32 %use_reg_cfg, %any_ns
  ; Inline bump-map & texture guard: compute UV differentials only when material has textures/bump
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %has_bmp_m = and i32 %f17, -16
  %has_bmp0 = icmp ne i32 %has_bmp_m, 0
  %t0_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %t1_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %t2_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %t0_v = load i32, ptr %t0_p, align 4
  %t1_v = load i32, ptr %t1_p, align 4
  %t2_v = load i32, ptr %t2_p, align 4
  %ht0 = icmp sge i32 %t0_v, 0
  %ht1 = icmp sge i32 %t1_v, 0
  %is_cd_t = icmp eq i32 %mk, 4
  %ht2_v = icmp sge i32 %t2_v, 0
  %ht2 = and i1 %is_cd_t, %ht2_v
  %ht01 = or i1 %ht0, %ht1
  %ht012 = or i1 %ht01, %ht2
  %layer_flags_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 25
  %layer_flags = load i32, ptr %layer_flags_p, align 4
  %ht_layer = icmp ne i32 %layer_flags, 0
  %ht_all = or i1 %ht012, %ht_layer
  %has_tex = or i1 %ht_all, %has_bmp0
  %mixed = extractvalue { %struct.TextureDiffs, i1 } %mix, 1
  %mixed_uv = extractvalue { %struct.TextureDiffs, i1 } %mix, 0
  br i1 %mixed, label %wf_after_uvd, label %wf_need_uvd
wf_need_uvd:
  %want_uvd = and i1 %has_tex, %has_wf_diffs
  %no_filter = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f %si_n, 3
  br i1 %want_uvd, label %wf_calc_uvd, label %wf_after_uvd
wf_calc_uvd:
  %uvd_w = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam_wf, ptr %cam_md, float %diff_scale, ptr %si, float %diff_time)
  br label %wf_after_uvd
wf_after_uvd:
  %uv_diffs = phi %struct.TextureDiffs [ %mixed_uv, %wf_after_term_sec ], [ %no_filter, %wf_need_uvd ], [ %uvd_w, %wf_calc_uvd ]
  %has_bmp = call i1 @llvm.expect.i1(i1 %has_bmp0, i1 false)
  br i1 %has_bmp, label %do_bump, label %after_bump
do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs)
  br label %after_bump
after_bump:
  %sins_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %sidu_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %sins_p, align 4
  %ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %lsamp, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %si_dpdu = load %struct.Vec3f, ptr %sidu_p, align 4
  %first = icmp eq i32 %depth, 0
  %capture = and i1 %first, %gbuffer
  br i1 %capture, label %record_visible, label %shade_surface
record_visible:
  %vis = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 16
  call void @pbrt_si_position_diffs(ptr %cam_wf, ptr %cam_md, float %diff_scale, ptr %si, ptr %vis_origins, float %diff_time)
  call void @pbrt_visible_capture(ptr %vis, ptr %film_g, ptr %cam_wf, ptr %si, ptr %vis_origins, i1 true, ptr %mats, i32 %mat_id, ptr %textures, %struct.TextureDiffs %uv_diffs, <4 x float> %lams, float %diff_time)
  br label %shade_surface
shade_surface:
  call void @wf_start_bounce(ptr %st, i32 %sample_idx, i32 %stride, i32 %depth)
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %depth1 = add nsw i32 %depth, 1
  %hl0 = icmp sgt i32 %n_lights, 0
  %hl1 = icmp ne ptr %lights, null
  %hl = and i1 %hl0, %hl1
  %isd_i = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %do_reg, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, <4 x float> %lams)
  %notd = icmp eq i32 %isd_i, 0
  %rnee = and i1 %hl, %notd
  br i1 %rnee, label %nee_sample, label %do_bsdf

nee_sample:
  %mk_is_diel = icmp eq i32 %mk, 2
  %mk_is_dt = icmp eq i32 %mk, 3
  %want_nee_prep = or i1 %mk_is_diel, %mk_is_dt
  br i1 %want_nee_prep, label %nee_do_prep, label %nee_ctx

nee_do_prep:
  %prep_ok_i = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, <4 x float> %lams, i32 %do_reg, ptr %nee_prep)
  %prep_ok = icmp ne i32 %prep_ok_i, 0
  %prep_ptr_d = select i1 %prep_ok, ptr %nee_prep, ptr null
  br label %nee_ctx

nee_ctx:
  %prep_arg = phi ptr [ null, %nee_sample ], [ %prep_ptr_d, %nee_do_prep ]
  %ctx_p = call %struct.Vec3f @pbrt_direct_light_origin(ptr %si, ptr %prep_arg, i32 %mk)
  %pick_lid = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %lsamp, %struct.Vec3f %ctx_p, %struct.Vec3f %ls_n, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick_lid, 0
  %p_l = load float, ptr %p_l_a, align 4
  %lok0 = icmp sge i32 %lid, 0
  %lok0b = icmp slt i32 %lid, %n_lights
  %lok1 = fcmp ogt float %p_l, 0.0
  %lok0a = and i1 %lok0, %lok0b
  %lok = and i1 %lok0a, %lok1
  br i1 %lok, label %nee_li, label %do_bsdf
nee_li:
  %lid64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %lid64
  %u_lt = extractvalue { i32, float } %pick_lid, 1
  %ls = call %struct.LightLiSample @pbrt_volpath_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %ctx_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, ptr %light_n, ptr %light_err)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_dl = extractvalue %struct.LightLiSample %ls, 4
  %ls_v = extractvalue %struct.LightLiSample %ls, 5
  %vok = icmp ne i32 %ls_v, 0
  %lpok = fcmp ogt float %ls_pdf, 0.0
  %lb = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %nlb = icmp eq i32 %lb, 0
  %ok0 = and i1 %vok, %lpok
  %ok1 = and i1 %ok0, %nlb
  br i1 %ok1, label %nee_eval, label %do_bsdf
nee_eval:
  %fb = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, i32 %do_reg, ptr %spdf_a)
  %cosb = call float @pbrt_abs_dot_normal(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcb = call <4 x float> @wf_splat4(float %cosb)
  %beta_f = fmul <4 x float> %beta, %fb
  %fhat = fmul <4 x float> %beta_f, %vcb
  %fhb = call i32 @pbrt_spec_is_black(<4 x float> %fhat)
  %fhok = icmp eq i32 %fhb, 0
  br i1 %fhok, label %nee_pdf_chk, label %do_bsdf
nee_pdf_chk:
  %is_dl_nee = icmp ne i32 %ls_dl, 0
  br i1 %is_dl_nee, label %nee_push, label %nee_pdf_load
nee_pdf_load:
  %spdf0 = load float, ptr %spdf_a, align 4
  %need_fb_pdf = fcmp olt float %spdf0, 0.0
  br i1 %need_fb_pdf, label %nee_pdf_fb, label %nee_push
nee_pdf_fb:
  %spdf1 = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 %do_reg)
  br label %nee_push
nee_push:
  %spdf = phi float [ 0.0, %nee_pdf_chk ], [ %spdf0, %nee_pdf_load ], [ %spdf1, %nee_pdf_fb ]
  %ls_err = load %struct.Vec3f, ptr %light_err, align 4
  %ls_normal = load %struct.Vec3f, ptr %light_n, align 4
  %sray = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f %ls_pl, %struct.Vec3f %ls_err, %struct.Vec3f %ls_normal, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %smed = extractvalue %struct.Ray %sray, 3
  %stm = load float, ptr %stmax_a, align 4
  %num = fmul <4 x float> %fhat, %ls_L
  %pl_tot = fmul float %p_l, %ls_pdf

  call void @wf_enqueue_shadow(ptr %sh_q, ptr %n_sh_p, i32 %pid, i32 %depth, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm, i32 %smed, <4 x float> %num, <4 x float> %ru, float %pl_tot, float %spdf, i32 %ls_dl)
  br label %do_bsdf

do_bsdf:
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0, i32 %do_reg)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %bs_eta = extractvalue %struct.BSDFSample %bs, 4

  %flok = icmp ne i32 %bs_fl, 0
  %pok = fcmp ogt float %bs_pdf, 0.0
  %fbk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nfb = icmp eq i32 %fbk, 0
  %bok0 = and i1 %flok, %pok
  %bok = and i1 %bok0, %nfb
  br i1 %bok, label %upd_b, label %next

upd_b:
  %cosw = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %vcosw = call <4 x float> @wf_splat4(float %cosw)
  %vpdf = call <4 x float> @wf_splat4(float %bs_pdf)
  %bu0 = fmul <4 x float> %beta, %bs_f
  %bu1 = fmul <4 x float> %bu0, %vcosw
  %beta_up = fdiv <4 x float> %bu1, %vpdf

  %spbit = and i32 %bs_fl, 4
  %issp = icmp ne i32 %spbit, 0
  %sp_b0 = zext i1 %issp to i32
  %ans_old = and i32 %sp_flags, 2
  %ans_add = select i1 %issp, i32 0, i32 2
  %ans_new = or i32 %ans_old, %ans_add
  %sp_new = or i32 %sp_b0, %ans_new
  br i1 %issp, label %aft_rl, label %chk_prop
chk_prop:
  %pbit = and i32 %bs_fl, 8
  %isp = icmp ne i32 %pbit, 0
  br i1 %isp, label %rc_pdf, label %calc_rl
rc_pdf:
  %mpdf_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %do_reg)
  br label %calc_rl
calc_rl:
  %mpdf0 = phi float [ %bs_pdf, %chk_prop ], [ %mpdf_p, %rc_pdf ]
  %mp_ok = fcmp ogt float %mpdf0, 0.0
  %mpdf = select i1 %mp_ok, float %mpdf0, float %bs_pdf
  %vmp = call <4 x float> @wf_splat4(float %mpdf)
  %rl_ns = fdiv <4 x float> %ru, %vmp
  br label %aft_rl
aft_rl:
  %rl_new = phi <4 x float> [ %ru, %upd_b ], [ %rl_ns, %calc_rl ]

  %trbit = and i32 %bs_fl, 2
  %istr = icmp ne i32 %trbit, 0
  %eta2 = fmul float %bs_eta, %bs_eta
  %es_tr = fmul float %eta_sc, %eta2
  %es_new = select i1 %istr, float %es_tr, float %eta_sc

  ; Russian Roulette (keep u_rr sampler draw unconditional for stream parity)
  %u_rr = call float @pbrt_sampler_get_1d(ptr %samp)
  %roulette = icmp sge i32 %depth, 1
  %beta_fin = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %beta_up, <4 x float> %ru, float %es_new, i1 %roulette, float %u_rr)
  %black = call i32 @pbrt_spec_is_black(<4 x float> %beta_fin)
  %continue = icmp eq i32 %black, 0
  br i1 %continue, label %select_route, label %next

select_route:
  %is_sss = icmp eq i32 %mk, 10
  %probe = and i1 %is_sss, %istr
  br i1 %probe, label %sss_route, label %push_surf

sss_route:
  call void @wf_scatter_subsurface(ptr %sc, ptr %st, i32 %pid, i32 %depth, ptr %si, ptr %mp, i32 %mat_id, <4 x float> %lams, <4 x float> %beta_fin, <4 x float> %ru, float %es_new, float %u_ls, %struct.Vec2f %u_l2, %struct.Vec2f %u_bs, float %u_rr, ptr %sh_q, ptr %n_sh_p, ptr %next_q, ptr %n_next_p)
  br label %next

push_surf:
  call void @wf_enqueue_surface(ptr %st, i32 %pid, i32 %depth, ptr %si, %struct.Vec3f %ls_n, %struct.Vec3f %bs_wi, <4 x float> %beta_fin, <4 x float> %ru, <4 x float> %rl_new, float %es_new, i32 %sp_new, ptr %next_q, ptr %n_next_p)
  br label %next

next:
  %i1 = add i32 %i, 1
  br label %loop

ret:
  ret void
}

; ============================================================================
; Stage 6: TraceShadowRays (Fast BVH or Volumetric Ratio Tracking)
; ============================================================================

define internal void @wf_stage_trace_shadows(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %states, ptr noalias readonly captures(none) %sh_q, i32 %n_sh, i32 %has_iface, i32 %sample_idx, i32 %seed, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med) nounwind {
entry:
  %s_si = alloca %struct.SurfaceInteraction, align 16
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %rt_tr_a = alloca <4 x float>, align 16
  %rt_ru_a = alloca <4 x float>, align 16

  %mats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %media_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nm_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 24

  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %media = load ptr, ptr %media_p, align 8
  %n_media = load i32, ptr %nm_p, align 4
  %hm0 = icmp sgt i32 %n_media, 0
  %hm1 = icmp ne ptr %media, null
  %has_media = and i1 %hm0, %hm1
  %no_iface = icmp eq i32 %has_iface, 0
  %one4 = call <4 x float> @wf_splat4(float 1.0)
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i32 %i, %n_sh
  br i1 %done, label %ret, label %step

step:
  %i64 = sext i32 %i to i64
  %sh = getelementptr inbounds %struct.WfShadowItem, ptr %sh_q, i64 %i64
  %f0 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 4
  %f6 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 6
  %f7 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 7
  %f8 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 8
  %f9 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 9
  %f10 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 10

  %pid = load i32, ptr %f0, align 4
  %lro0 = load %struct.Vec3f, ptr %f1, align 4
  %lrd0 = load %struct.Vec3f, ptr %f2, align 4
  %ltm0 = load float, ptr %f3, align 4
  %lmed0 = load i32, ptr %f4, align 4
  %ls_pl = call %struct.Vec3f @pbrt_ray_at(%struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0)
  %Ld_num = load <4 x float>, ptr %f6, align 16
  %r_p = load <4 x float>, ptr %f7, align 16
  %p_light = load float, ptr %f8, align 4
  %scat_pdf = load float, ptr %f9, align 4
  %is_dl_i = load i32, ptr %f10, align 4

  %pid64 = sext i32 %pid to i64
  %st = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %pid64
  %path_time_p = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 19
  %ray_time = load float, ptr %path_time_p, align 4
  %swl_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 3
  %L_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 4
  %swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  br i1 %has_media, label %vol_sh, label %fast_sh

; --- Fast Surface-Only Shadow Path (direct BVH when has_iface == 0) ---
fast_sh:
  br i1 %no_iface, label %fast_sh_bvh, label %fast_sh_if
fast_sh_bvh:
  %occ_b = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0, float %ray_time)
  br label %fast_sh_join
fast_sh_if:
  %occ_i = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0, i32 %has_iface, float %ray_time)
  br label %fast_sh_join
fast_sh_join:
  %occ = phi i32 [ %occ_b, %fast_sh_bvh ], [ %occ_i, %fast_sh_if ]
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %tr_done, label %next

; --- Volumetric Ratio-Tracking + Interface Pass-Through Shadow Path ---
vol_sh:
  %in_vac0 = icmp slt i32 %lmed0, 0
  %can_fast = and i1 %in_vac0, %no_iface
  br i1 %can_fast, label %fast_sh, label %tr_loop

tr_loop:
  %lro = phi %struct.Vec3f [ %lro0, %vol_sh ], [ %lro_n, %tr_adv_spawn ]
  %lrd = phi %struct.Vec3f [ %lrd0, %vol_sh ], [ %lrd_n, %tr_adv_spawn ]
  %lmed = phi i32 [ %lmed0, %vol_sh ], [ %lmed_n, %tr_adv_spawn ]
  %T_ray = phi <4 x float> [ %one4, %vol_sh ], [ %T_after_med, %tr_adv_spawn ]
  %rl_t = phi <4 x float> [ %one4, %vol_sh ], [ %rl_after_med, %tr_adv_spawn ]
  %ru_t = phi <4 x float> [ %one4, %vol_sh ], [ %ru_after_med, %tr_adv_spawn ]
  %rng_ok = phi i1 [ false, %vol_sh ], [ %rng_after_med, %tr_adv_spawn ]

  %dsize = call float @pbrt_medium_direction_size(%struct.Vec3f %lrd)
  %dok = fcmp ogt float %dsize, 0.0
  br i1 %dok, label %tr_isect, label %tr_done

tr_isect:
  %shit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %lro, %struct.Vec3f %lrd, float %ltm0, ptr %s_si, float %ray_time)
  %is_shit = icmp ne i32 %shit, 0
  br i1 %is_shit, label %chk_opq, label %chk_sh_med

chk_opq:
  %sm_ip = getelementptr inbounds %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 9
  %sm_id = load i32, ptr %sm_ip, align 4
  %smok0 = icmp ne ptr %mats, null
  %smok1 = icmp sge i32 %sm_id, 0
  %smok2 = icmp slt i32 %sm_id, %n_mats
  %smok01 = and i1 %smok0, %smok1
  %smok = and i1 %smok01, %smok2
  br i1 %smok, label %chk_opq_m, label %chk_sh_med
chk_opq_m:
  %sm64 = sext i32 %sm_id to i64
  %smp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %sm64
  %smk = load i32, ptr %smp, align 4
  %is_if = icmp eq i32 %smk, 6
  br i1 %is_if, label %chk_sh_med, label %next

chk_sh_med:
  %hmed0 = icmp sge i32 %lmed, 0
  %hmed1 = icmp slt i32 %lmed, %n_media
  %hmed01 = and i1 %hmed0, %hmed1
  %hmed = and i1 %has_media, %hmed01
  br i1 %hmed, label %rt_med, label %tr_after_med

rt_med:
  br i1 %is_shit, label %rt_boundary, label %rt_med_ok
rt_boundary:
  %boundary_p = load %struct.Vec3f, ptr %s_si, align 4
  %boundary_t = call float @pbrt_shadow_boundary_parameter(%struct.Vec3f %lro, %struct.Vec3f %lrd, %struct.Vec3f %boundary_p)
  br label %rt_med_ok
rt_med_ok:
  %seg_tmax_r = phi float [ %ltm0, %rt_med ], [ %boundary_t, %rt_boundary ]
  br i1 %rng_ok, label %rt_med_go, label %rt_seed_rng
rt_seed_rng:
  %xp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 0
  %yp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 1
  %dp = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 11
  %x = load i32, ptr %xp, align 4
  %y = load i32, ptr %yp, align 4
  %depth = load i32, ptr %dp, align 4
  call void @pbrt_seed_shadow_rng(ptr %rng, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, i32 %x, i32 %y, i32 %sample_idx, i32 %depth, i32 %seed)
  br label %rt_med_go
rt_med_go:
  %sh_mr = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %lrd, float %seg_tmax_r)
  %lrd_u = extractvalue { %struct.Vec3f, float } %sh_mr, 0
  %seg_tmax = extractvalue { %struct.Vec3f, float } %sh_mr, 1
  %lm64 = sext i32 %lmed to i64
  %med_ptr = getelementptr inbounds %struct.PbrtMedium, ptr %media, i64 %lm64
  %sh_cached_med = load i32, ptr %tile_acc_med, align 4
  %sh_acc_warm = icmp eq i32 %lmed, %sh_cached_med
  br i1 %sh_acc_warm, label %rt_accs_ready, label %rt_init_acc
rt_init_acc:
  call void @pbrt_medium_nvdb_accs_init(ptr %med_ptr, ptr %tile_acc_d, ptr %tile_acc_t)
  store i32 %lmed, ptr %tile_acc_med, align 4
  br label %rt_accs_ready
rt_accs_ready:
  %rt_tmax0 = call float @wf_spec4_max(<4 x float> %T_ray)
  %rt_tmax_pos = fcmp ogt float %rt_tmax0, 0.0
  br i1 %rt_tmax_pos, label %rt_try_achrom, label %rt_gen_init

rt_try_achrom:
  %rt_ach = call i32 @pbrt_medium_nvdb_ratio_track(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_u, float %seg_tmax, ptr %tile_acc_d, ptr %rng, <4 x float> %T_ray, <4 x float> %rl_t, <4 x float> %ru_t, ptr %rt_tr_a, ptr %rt_ru_a)
  %rt_ach_ok = icmp ne i32 %rt_ach, 0
  br i1 %rt_ach_ok, label %rt_achrom_done, label %rt_gen_init

rt_achrom_done:
  %Tr_ach = load <4 x float>, ptr %rt_tr_a, align 16
  %rt_black = call i32 @pbrt_spec_is_black(<4 x float> %Tr_ach)
  %rt_tr_pos = icmp eq i32 %rt_black, 0
  br i1 %rt_tr_pos, label %rt_achrom_scale, label %next

rt_achrom_scale:
  %ru_ach = load <4 x float>, ptr %rt_ru_a, align 16
  br label %tr_after_med

rt_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_u, float %seg_tmax, <4 x float> %lams, ptr %iter, ptr %mcache, i32 0)
  %u_rt0 = call float @pbrt_rng_uniform_f32(ptr %rng)
  br label %rt_seg

rt_seg:
  %Tm_s = phi <4 x float> [ %one4, %rt_gen_init ], [ %Tm_zc, %rt_zmaj_chr ], [ %Tm_end_c, %rt_send_chr ]
  %Tr_s = phi <4 x float> [ %T_ray, %rt_gen_init ], [ %Tr_s, %rt_zmaj_chr ], [ %Tr_in, %rt_send_chr ]
  %rl_s = phi <4 x float> [ %rl_t, %rt_gen_init ], [ %rl_s, %rt_zmaj_chr ], [ %rl_in, %rt_send_chr ]
  %ru_s = phi <4 x float> [ %ru_t, %rt_gen_init ], [ %ru_s, %rt_zmaj_chr ], [ %ru_in, %rt_send_chr ]
  %urt_s = phi float [ %u_rt0, %rt_gen_init ], [ %urt_s, %rt_zmaj_chr ], [ %urt_n, %rt_send_chr ]

  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %st0 = extractvalue %struct.MajorantSeg %seg, 0
  %st1 = extractvalue %struct.MajorantSeg %seg, 1
  %smaj = extractvalue %struct.MajorantSeg %seg, 2
  %sv = extractvalue %struct.MajorantSeg %seg, 3
  %sok = icmp ne i32 %sv, 0
  br i1 %sok, label %rt_cmaj, label %rt_fin_chr

rt_cmaj:
  %mj0 = extractelement <4 x float> %smaj, i32 0
  %mjz = fcmp ole float %mj0, 0.0
  br i1 %mjz, label %rt_zmaj_chr, label %rt_seg_prep

rt_zmaj_chr:
  %dtz = fsub float %st1, %st0
  %ez = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dtz)
  %Tm_zc = fmul <4 x float> %Tm_s, %ez
  br label %rt_seg

rt_seg_prep:
  br label %rt_in

rt_in:
  %tc = phi float [ %st0, %rt_seg_prep ], [ %tn, %rt_cont ]
  %Tm_in = phi <4 x float> [ %Tm_s, %rt_seg_prep ], [ %one4, %rt_cont ]
  %Tr_in = phi <4 x float> [ %Tr_s, %rt_seg_prep ], [ %Tr_rr, %rt_cont ]
  %rl_in = phi <4 x float> [ %rl_s, %rt_seg_prep ], [ %rl_up_g, %rt_cont ]
  %ru_in = phi <4 x float> [ %ru_s, %rt_seg_prep ], [ %ru_up_g, %rt_cont ]
  %uin = phi float [ %urt_s, %rt_seg_prep ], [ %urt_n, %rt_cont ]

  %dt = call float @pbrt_sample_exponential(float %uin, float %mj0)
  %tn = fadd float %tc, %dt
  %urt_n = call float @pbrt_rng_uniform_f32(ptr %rng)
  %ins = fcmp olt float %tn, %st1
  br i1 %ins, label %rt_samp, label %rt_send_chr

rt_samp:
  %rt_mp = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_u, float %tn, <4 x float> %lams, ptr %tile_acc_d, ptr %tile_acc_t, ptr %mcache)
  %rt_sa = extractvalue %struct.MediumProps %rt_mp, 0
  %rt_ss = extractvalue %struct.MediumProps %rt_mp, 1
  %rt_rest = fsub <4 x float> %smaj, %rt_sa
  %sn0 = fsub <4 x float> %rt_rest, %rt_ss
  %sn = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn0)
  %dta = fsub float %tn, %tc
  %ea = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dta)
  %Tm_h = fmul <4 x float> %Tm_in, %ea
  %tm0 = extractelement <4 x float> %Tm_h, i32 0
  %prt = fmul float %tm0, %mj0
  %pz = fcmp ule float %prt, 0.0
  br i1 %pz, label %next, label %rt_upd

rt_upd:
  %vprt = call <4 x float> @wf_splat4(float %prt)
  %tmsn = fmul <4 x float> %Tm_h, %sn
  %tmmj = fmul <4 x float> %Tm_h, %smaj
  %rsn = fdiv <4 x float> %tmsn, %vprt
  %rmj = fdiv <4 x float> %tmmj, %vprt
  %Tr_up = fmul <4 x float> %Tr_in, %rsn
  %rl_up_g = fmul <4 x float> %rl_in, %rmj
  %ru_up_g = fmul <4 x float> %ru_in, %rsn

  ; Ratio-tracking Russian Roulette matching v4: (T_ray / avg).Max() < 0.05
  %rlru = fadd <4 x float> %rl_up_g, %ru_up_g
  %avgr = call float @pbrt_spec_avg(<4 x float> %rlru)
  %avgr_ok = fcmp ogt float %avgr, 0.0
  br i1 %avgr_ok, label %rt_rr_chk, label %next
rt_rr_chk:
  %trm = call float @wf_spec4_max(<4 x float> %Tr_up)
  %tr_est = fdiv float %trm, %avgr
  %drr = fcmp olt float %tr_est, f0x3D4CCCCD
  br i1 %drr, label %rt_rr, label %rt_alive
rt_rr:
  %urr = call float @pbrt_rng_uniform_f32(ptr %rng)
  %krr = fcmp olt float %urr, 0.75
  br i1 %krr, label %next, label %rt_rrs
rt_rrs:
  %v4s = call <4 x float> @wf_splat4(float 4.0)
  %Tr_sc = fmul <4 x float> %Tr_up, %v4s
  br label %rt_alive
rt_alive:
  %Tr_rr = phi <4 x float> [ %Tr_up, %rt_rr_chk ], [ %Tr_sc, %rt_rrs ]
  %tbr = call i32 @pbrt_spec_is_black(<4 x float> %Tr_rr)
  %istb = icmp ne i32 %tbr, 0
  br i1 %istb, label %next, label %rt_cont
rt_cont:
  br label %rt_in

rt_send_chr:
  %dte = fsub float %st1, %tc
  %ee = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dte)
  %Tm_end_c = fmul <4 x float> %Tm_in, %ee
  br label %rt_seg

rt_fin_chr:
  %tmf0 = extractelement <4 x float> %Tm_s, i32 0
  %tmfz = fcmp ule float %tmf0, 0.0
  br i1 %tmfz, label %next, label %rt_fdiv
rt_fdiv:
  %vtmf = call <4 x float> @wf_splat4(float %tmf0)
  %trat = fdiv <4 x float> %Tm_s, %vtmf
  %Tr_fm = fmul <4 x float> %Tr_s, %trat
  %rl_fm = fmul <4 x float> %rl_s, %trat
  %ru_fm = fmul <4 x float> %ru_s, %trat
  br label %tr_after_med

tr_after_med:
  %T_after_med = phi <4 x float> [ %T_ray, %chk_sh_med ], [ %Tr_fm, %rt_fdiv ], [ %Tr_ach, %rt_achrom_scale ]
  %rl_after_med = phi <4 x float> [ %rl_t, %chk_sh_med ], [ %rl_fm, %rt_fdiv ], [ %rl_t, %rt_achrom_scale ]
  %ru_after_med = phi <4 x float> [ %ru_t, %chk_sh_med ], [ %ru_fm, %rt_fdiv ], [ %ru_ach, %rt_achrom_scale ]
  %rng_after_med = phi i1 [ %rng_ok, %chk_sh_med ], [ true, %rt_fdiv ], [ true, %rt_achrom_scale ]
  %tbm = call i32 @pbrt_spec_is_black(<4 x float> %T_after_med)
  %istbm = icmp ne i32 %tbm, 0
  br i1 %istbm, label %next, label %chk_tr_end
chk_tr_end:
  br i1 %is_shit, label %tr_adv_spawn, label %tr_done
tr_adv_spawn:
  %nr_sh = call %struct.Ray @pbrt_wavefront_shadow_continue(ptr %s_si, %struct.Vec3f %ls_pl, i32 %lmed)
  %lro_n = extractvalue %struct.Ray %nr_sh, 0
  %lrd_n = extractvalue %struct.Ray %nr_sh, 1
  %lmed_n = extractvalue %struct.Ray %nr_sh, 3
  br label %tr_loop

tr_done:
  %T_fin = phi <4 x float> [ %one4, %fast_sh_join ], [ %T_ray, %tr_loop ], [ %T_after_med, %chk_tr_end ]
  %rl_f0 = phi <4 x float> [ %one4, %fast_sh_join ], [ %rl_t, %tr_loop ], [ %rl_after_med, %chk_tr_end ]
  %ru_f0 = phi <4 x float> [ %one4, %fast_sh_join ], [ %ru_t, %tr_loop ], [ %ru_after_med, %chk_tr_end ]

  %vpl = call <4 x float> @wf_splat4(float %p_light)
  %vsp = call <4 x float> @wf_splat4(float %scat_pdf)
  %rlp0 = fmul <4 x float> %r_p, %vpl
  %rl_f = fmul <4 x float> %rlp0, %rl_f0
  %rup0 = fmul <4 x float> %r_p, %vsp
  %ru_f = fmul <4 x float> %rup0, %ru_f0

  %is_dl = icmp ne i32 %is_dl_i, 0
  %rsum = fadd <4 x float> %rl_f, %ru_f
  %mvec = select i1 %is_dl, <4 x float> %rl_f, <4 x float> %rsum
  %den = call float @pbrt_spec_avg(<4 x float> %mvec)
  %dok_f = fcmp ogt float %den, 0.0
  br i1 %dok_f, label %acc_ld, label %next

acc_ld:
  %vacuum = xor i1 %has_media, true
  %opaque_vacuum = and i1 %no_iface, %vacuum
  %ld_c = call <4 x float> @pbrt_wavefront_shadow_weight(<4 x float> %Ld_num, <4 x float> %T_fin, float %den, i1 %opaque_vacuum)
  %L_old = load <4 x float>, ptr %L_p, align 16
  %L_new = fadd <4 x float> %L_old, %ld_c
  store <4 x float> %L_new, ptr %L_p, align 16
  br label %next

next:
  %i1 = add nuw nsw i32 %i, 1
  br label %loop

ret:
  ret void
}

; Tag Material "interface" (kind == 6) / null-material spheres with bit 1 of swaps_handedness
; so shapes.ll skips atan2f, acosf, dpdu/dpdv, and normalize(p_s) during traversal.
define internal void @wf_tag_shape_arr(ptr %shapes, i32 %n_shapes, ptr %mats, i32 %n_mats) nounwind {
entry:
  %s_null = icmp eq ptr %shapes, null
  %s_empty = icmp sle i32 %n_shapes, 0
  %skip = or i1 %s_null, %s_empty
  br i1 %skip, label %done, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %i64 = sext i32 %i to i64
  %sh = getelementptr %struct.PbrtShape, ptr %shapes, i64 %i64
  %kp = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  %is_sph = icmp eq i32 %kind, 0
  br i1 %is_sph, label %chk_al, label %next
chk_al:
  %alp = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 10
  %al_id = load i32, ptr %alp, align 4
  %no_al = icmp slt i32 %al_id, 0
  br i1 %no_al, label %chk_mat, label %next
chk_mat:
  %mp = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 9
  %mat_id = load i32, ptr %mp, align 4
  %no_mat = icmp slt i32 %mat_id, 0
  br i1 %no_mat, label %set_tag, label %chk_mat_kind
chk_mat_kind:
  %m_ok0 = icmp ne ptr %mats, null
  %m_ok1 = icmp slt i32 %mat_id, %n_mats
  %m_ok = and i1 %m_ok0, %m_ok1
  br i1 %m_ok, label %ld_mk, label %next
ld_mk:
  %m64 = sext i32 %mat_id to i64
  %matp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64
  %mk = load i32, ptr %matp, align 4
  %is_if = icmp eq i32 %mk, 6
  br i1 %is_if, label %set_tag, label %next
set_tag:
  %swp = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 12
  %sw = load i32, ptr %swp, align 4
  %sw_tagged = or i32 %sw, 2
  store i32 %sw_tagged, ptr %swp, align 4
  br label %next
next:
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, %n_shapes
  br i1 %more, label %loop, label %done
done:
  ret void
}

define internal void @wf_tag_interface_shapes(ptr %sc) nounwind {
entry:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %shs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %nshs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %aux_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %shs = load ptr, ptr %shs_p, align 8
  %n_shs = load i32, ptr %nshs_p, align 4
  call void @wf_tag_shape_arr(ptr %shs, i32 %n_shs, ptr %mats, i32 %n_mats)
  %aux = load ptr, ptr %aux_p, align 8
  %has_aux = icmp ne ptr %aux, null
  br i1 %has_aux, label %chk_protos, label %done
chk_protos:
  %prs_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 3
  %nprs_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 4
  %prs = load ptr, ptr %prs_p, align 8
  %n_prs = load i32, ptr %nprs_p, align 4
  %pr_ok0 = icmp ne ptr %prs, null
  %pr_ok1 = icmp sgt i32 %n_prs, 0
  %pr_ok = and i1 %pr_ok0, %pr_ok1
  br i1 %pr_ok, label %pr_loop, label %done
pr_loop:
  %pi = phi i32 [ 0, %chk_protos ], [ %pi1, %pr_next ]
  %pi64 = sext i32 %pi to i64
  %slot = getelementptr ptr, ptr %prs, i64 %pi64
  %pr = load ptr, ptr %slot, align 8
  %has_pr = icmp ne ptr %pr, null
  br i1 %has_pr, label %pr_tag, label %pr_next
pr_tag:
  %psh_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 4
  %pnsh_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 5
  %psh = load ptr, ptr %psh_p, align 8
  %pnsh = load i32, ptr %pnsh_p, align 4
  call void @wf_tag_shape_arr(ptr %psh, i32 %pnsh, ptr %mats, i32 %n_mats)
  br label %pr_next
pr_next:
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, %n_prs
  br i1 %pmore, label %pr_loop, label %done
done:
  ret void
}

; ============================================================================
; Stage 7: UpdateFilm (Splat completed batch directly to Film pixels)
; ============================================================================

define internal void @wf_stage_update_film(ptr noalias readonly captures(none) %sc, ptr noalias readonly captures(none) %states, i32 %n_paths) nounwind {
entry:
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %ir_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %mc_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fpix_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %fw_i = load i32, ptr %fw_p, align 4
  %fh_i = load i32, ptr %fh_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8
  %no_pix = icmp eq ptr %film_pix, null
  br i1 %no_pix, label %ret, label %prep

prep:
  %ir_raw = load float, ptr %ir_p, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %mc = load float, ptr %mc_p, align 4
  %sensor_lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %fw64 = zext i32 %fw_i to i64
  br label %loop

loop:
  %i = phi i32 [ 0, %prep ], [ %i1, %next ]
  %done = icmp sge i32 %i, %n_paths
  br i1 %done, label %ret, label %step

step:
  %i64 = sext i32 %i to i64
  %st = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %i64
  %p0 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 0
  %p1 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 1
  %px = load i32, ptr %p0, align 4
  %py = load i32, ptr %p1, align 4
  %x_ok = icmp ult i32 %px, %fw_i
  %y_ok = icmp ult i32 %py, %fh_i
  %in_b = and i1 %x_ok, %y_ok
  %in_b_e = call i1 @llvm.expect.i1(i1 %in_b, i1 true)
  br i1 %in_b_e, label %accum, label %next

accum:
  %p2 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 2
  %p3 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 3
  %p4 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 4
  %p18 = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 18
  %fw = load float, ptr %p2, align 4
  %swl = load %struct.SampledWavelengths, ptr %p3, align 16
  %L0 = load <4 x float>, ptr %p4, align 16
  %w_cam = load float, ptr %p18, align 4
  %vw_cam = call <4 x float> @wf_splat4(float %w_cam)
  %L = fmul <4 x float> %L0, %vw_cam
  %px64 = zext nneg i32 %px to i64
  %py64 = zext nneg i32 %py to i64
  %row = mul nuw nsw i64 %py64, %fw64
  %pidx = add nuw nsw i64 %row, %px64
  %cell = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %pidx
  %old_v = load <4 x double>, ptr %cell, align 8
  %vis = getelementptr %struct.WfPathState, ptr %st, i64 0, i32 16
  call void @pbrt_gbuffer_add(ptr %film, ptr %vis, i32 %px, i32 %py, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw)
  %new_v = call <4 x double> @pbrt_film_accum_sample(<4 x double> %old_v, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
  store <4 x double> %new_v, ptr %cell, align 8
  br label %next

next:
  %i1 = add nuw nsw i32 %i, 1
  br label %loop

ret:
  ret void
}

; ============================================================================
; Persistent-Worker L1D-Resident Tiled Wavefront Pool & Public Entry Points
; ============================================================================

define internal i64 @wf_align64(i64 %v) nounwind memory(none) alwaysinline {
entry:
  %a = add i64 %v, 63
  %b = and i64 %a, -64
  ret i64 %b
}

define internal void @wf_pool_worker(i64 %wstart, i64 %wend, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %n_med_a = alloca i32, align 4
  %n_miss_a = alloca i32, align 4
  %n_hit_a = alloca i32, align 4
  %n_sh_a = alloca i32, align 4
  %n_next_a = alloca i32, align 4
  %n_rays0_a = alloca i32, align 4
  %tile_acc_d = alloca %struct.PbrtNanoVDBAccessor, align 8
  %tile_acc_t = alloca %struct.PbrtNanoVDBAccessor, align 8
  %tile_acc_med = alloca i32, align 4
  store i32 -1, ptr %tile_acc_med, align 4

  %sc_p = getelementptr inbounds %struct.WfPoolCtx, ptr %vctx, i64 0, i32 0
  %hi_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 1
  %x0_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 2
  %y0_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 3
  %x1_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 4
  %y1_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 5
  %ts_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 6
  %ntx_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 7
  %tt_p = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 8
  %nxt_pp = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 9

  %sc = load ptr, ptr %sc_p, align 8
  %has_iface = load i32, ptr %hi_p, align 4
  %fx0 = load i32, ptr %x0_p, align 4
  %fy0 = load i32, ptr %y0_p, align 4
  %fx1 = load i32, ptr %x1_p, align 4
  %fy1 = load i32, ptr %y1_p, align 4
  %tile_sz = load i32, ptr %ts_p, align 4
  %ntx = load i32, ptr %ntx_p, align 4
  %total_tiles = load i32, ptr %tt_p, align 4
  %next_tile_p = load ptr, ptr %nxt_pp, align 8
  %ds_pp = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 10
  %cam_md = getelementptr %struct.WfPoolCtx, ptr %vctx, i64 0, i32 11
  %diff_scale = load float, ptr %ds_pp, align 4

  %stride = call i32 @pbrt_wavefront_dimensions_per_bounce(ptr %sc)

  ; Skip slab allocation if all tiles were already claimed
  %peek = load atomic i32, ptr %next_tile_p monotonic, align 4
  %already_done = icmp sge i32 %peek, %total_tiles
  br i1 %already_done, label %done, label %alloc_slab

alloc_slab:
  %ts64 = zext i32 %tile_sz to i64
  %cap64 = mul i64 %ts64, %ts64
  %raw_st = mul i64 %cap64, ptrtoint (ptr getelementptr (%struct.WfPathState, ptr null, i64 1) to i64)
  %raw_rq = mul i64 %cap64, ptrtoint (ptr getelementptr (%struct.WfRayItem, ptr null, i64 1) to i64)
  %raw_hq = mul i64 %cap64, ptrtoint (ptr getelementptr (%struct.WfHitItem, ptr null, i64 1) to i64)
  %raw_mq = mul i64 %cap64, 4
  ; A transmitted subsurface path may sample direct light twice, at entry
  ; and at the probe exit. Both shadow rays are traced in the same stage.
  %has_sss = icmp eq i32 %stride, 10
  %shadow_mult = select i1 %has_sss, i64 2, i64 1
  %shadow_cap = mul i64 %cap64, %shadow_mult
  %raw_sq = mul i64 %shadow_cap, ptrtoint (ptr getelementptr (%struct.WfShadowItem, ptr null, i64 1) to i64)

  %sz_st = call i64 @wf_align64(i64 %raw_st)
  %sz_rq = call i64 @wf_align64(i64 %raw_rq)
  %sz_hq = call i64 @wf_align64(i64 %raw_hq)
  %sz_mq = call i64 @wf_align64(i64 %raw_mq)
  %sz_sq = call i64 @wf_align64(i64 %raw_sq)

  %off_rq0 = add i64 0, %sz_st
  %off_rq1 = add i64 %off_rq0, %sz_rq
  %off_med = add i64 %off_rq1, %sz_rq
  %off_hit = add i64 %off_med, %sz_hq
  %off_mis = add i64 %off_hit, %sz_hq
  %off_sh = add i64 %off_mis, %sz_mq
  %slab_sz = add i64 %off_sh, %sz_sq

  %slab = call ptr @pbrt_os_mmap(i64 %slab_sz)
  %slab_bad = icmp eq ptr %slab, null
  br i1 %slab_bad, label %done, label %slab_ok

slab_ok:
  %states = getelementptr i8, ptr %slab, i64 0
  %ray_q0 = getelementptr i8, ptr %slab, i64 %off_rq0
  %ray_q1 = getelementptr i8, ptr %slab, i64 %off_rq1
  %med_q = getelementptr i8, ptr %slab, i64 %off_med
  %hit_q = getelementptr i8, ptr %slab, i64 %off_hit
  %miss_q = getelementptr i8, ptr %slab, i64 %off_mis
  %sh_q = getelementptr i8, ptr %slab, i64 %off_sh

  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %film_w = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film_w, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film_w, i64 0, i32 1
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %global_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 50
  %global_seed = load i32, ptr %global_p, align 4
  %fw_sr = load i32, ptr %fw_p, align 4
  %fh_sr = load i32, ptr %fh_p, align 4
  br label %init_samp_loop

; Initialize per-lane samplers ONCE per worker (pbrt_sampler_start_pixel only updates fields 4..9)
init_samp_loop:
  %si_idx = phi i64 [ 0, %slab_ok ], [ %si_next, %init_samp_step ]
  %si_done = icmp sge i64 %si_idx, %cap64
  br i1 %si_done, label %claim_tile, label %init_samp_step
init_samp_step:
  %st_init = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %si_idx
  %samp_init = getelementptr inbounds %struct.WfPathState, ptr %st_init, i64 0, i32 15
  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp_init, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp_init, i32 %fw_sr, i32 %fh_sr)
  %si_next = add nuw nsw i64 %si_idx, 1
  br label %init_samp_loop

claim_tile:
  %tidx = atomicrmw add ptr %next_tile_p, i32 1 monotonic, align 4
  %t_done = icmp sge i32 %tidx, %total_tiles
  br i1 %t_done, label %free_slab, label %tile_setup

tile_setup:
  %ty = sdiv i32 %tidx, %ntx
  %tx = srem i32 %tidx, %ntx
  %dx0 = mul i32 %tx, %tile_sz
  %dy0 = mul i32 %ty, %tile_sz
  %bx0 = add i32 %fx0, %dx0
  %by0 = add i32 %fy0, %dy0
  %bx1_r = add i32 %bx0, %tile_sz
  %by1_r = add i32 %by0, %tile_sz
  %bx1_gt = icmp sgt i32 %bx1_r, %fx1
  %by1_gt = icmp sgt i32 %by1_r, %fy1
  %bx1 = select i1 %bx1_gt, i32 %fx1, i32 %bx1_r
  %by1 = select i1 %by1_gt, i32 %fy1, i32 %by1_r
  br label %s_loop

s_loop:
  %s_idx = phi i32 [ 0, %tile_setup ], [ %s1, %s_finish ]
  %sdone = icmp sge i32 %s_idx, %spp
  br i1 %sdone, label %claim_tile, label %s_start

s_start:
  %n_states = call i32 @wf_stage_gen_rays(ptr %sc, i32 %bx0, i32 %by0, i32 %bx1, i32 %by1, i32 %s_idx, ptr %states, ptr %ray_q0, ptr %n_rays0_a)
  %n_rays0 = load i32, ptr %n_rays0_a, align 4
  br label %wf_loop

wf_loop:
  %cur_q = phi ptr [ %ray_q0, %s_start ], [ %nxt_q, %wf_swap ]
  %nxt_q = phi ptr [ %ray_q1, %s_start ], [ %cur_q, %wf_swap ]
  %n_cur = phi i32 [ %n_rays0, %s_start ], [ %n_nxt, %wf_swap ]

  %has_r = icmp sgt i32 %n_cur, 0
  ; Scattering stages enforce maxdepth. Null boundaries only advance the ray.
  br i1 %has_r, label %wf_step, label %s_finish

wf_step:
  store i32 0, ptr %n_med_a, align 4
  store i32 0, ptr %n_miss_a, align 4
  store i32 0, ptr %n_hit_a, align 4
  store i32 0, ptr %n_sh_a, align 4
  store i32 0, ptr %n_next_a, align 4

  call void @wf_stage_intersect(ptr %sc, ptr %states, ptr %cur_q, i32 %n_cur, ptr %med_q, ptr %n_med_a, ptr %miss_q, ptr %n_miss_a, ptr %hit_q, ptr %n_hit_a)

  %n_med = load i32, ptr %n_med_a, align 4
  %do_med = icmp sgt i32 %n_med, 0
  br i1 %do_med, label %run_med, label %aft_med
run_med:
  call void @wf_stage_sample_medium(ptr %sc, i32 %stride, ptr %states, ptr %med_q, i32 %n_med, i32 %s_idx, i32 %global_seed, ptr %miss_q, ptr %n_miss_a, ptr %hit_q, ptr %n_hit_a, ptr %sh_q, ptr %n_sh_a, ptr %nxt_q, ptr %n_next_a, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med)
  br label %aft_med

aft_med:
  %n_miss = load i32, ptr %n_miss_a, align 4
  %do_miss = icmp sgt i32 %n_miss, 0
  br i1 %do_miss, label %run_miss, label %aft_miss
run_miss:
  call void @wf_stage_eval_miss(ptr %sc, ptr %states, ptr %miss_q, i32 %n_miss)
  br label %aft_miss

aft_miss:
  %n_hit = load i32, ptr %n_hit_a, align 4
  %do_hit = icmp sgt i32 %n_hit, 0
  br i1 %do_hit, label %run_hit, label %aft_hit
run_hit:
  call void @wf_stage_eval_materials(ptr %sc, i32 %s_idx, i32 %stride, ptr %states, ptr %hit_q, i32 %n_hit, ptr %sh_q, ptr %n_sh_a, ptr %nxt_q, ptr %n_next_a, float %diff_scale, ptr %cam_md)
  br label %aft_hit

aft_hit:
  %n_sh = load i32, ptr %n_sh_a, align 4
  %do_sh = icmp sgt i32 %n_sh, 0
  br i1 %do_sh, label %run_sh, label %wf_swap
run_sh:
  call void @wf_stage_trace_shadows(ptr %sc, ptr %states, ptr %sh_q, i32 %n_sh, i32 %has_iface, i32 %s_idx, i32 %global_seed, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med)
  br label %wf_swap

wf_swap:
  %n_nxt = load i32, ptr %n_next_a, align 4
  br label %wf_loop

s_finish:
  call void @wf_stage_update_film(ptr %sc, ptr %states, i32 %n_states)
  %s1 = add i32 %s_idx, 1
  br label %s_loop

free_slab:
  call void @pbrt_os_munmap(ptr %slab, i64 %slab_sz)
  br label %done

done:
  ret void
}

define dso_local void @pbrt_render_wavefront_film(ptr %sc) nounwind {
entry:
  %ctx = alloca %struct.WfPoolCtx, align 8
  %next_tile = alloca i32, align 64
  store i32 0, ptr %next_tile, align 64

  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4

  %fw = sub i32 %x1, %x0
  %fh = sub i32 %y1, %y0
  %w_ok = icmp sgt i32 %fw, 0
  %h_ok = icmp sgt i32 %fh, 0
  %wh_ok = and i1 %w_ok, %h_ok
  br i1 %wh_ok, label %launch, label %ret

launch:
  ; 8x8 tile -> 64 paths -> ~44 KiB single contiguous slab per worker (L1D-hot, 0 per-tile mmap!)
  %tile_sz = add i32 0, 8
  %fw_p = add i32 %fw, 7
  %fh_p = add i32 %fh, 7
  %ntx = sdiv i32 %fw_p, 8
  %nty = sdiv i32 %fh_p, 8
  %total_tiles = mul i32 %ntx, %nty
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  call void @wf_tag_interface_shapes(ptr %sc)

  %c0 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 9
  store ptr %sc, ptr %c0, align 8
  store i32 %hi, ptr %c1, align 4
  store i32 %x0, ptr %c2, align 4
  store i32 %y0, ptr %c3, align 4
  store i32 %x1, ptr %c4, align 4
  store i32 %y1, ptr %c5, align 4
  store i32 %tile_sz, ptr %c6, align 4
  store i32 %ntx, ptr %c7, align 4
  store i32 %total_tiles, ptr %c8, align 4
  store ptr %next_tile, ptr %c9, align 8
  %cam_wfr = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %ds_wfr = call float @pbrt_wavefront_diff_scale(ptr %sc)
  %c10 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 10
  %c11 = getelementptr %struct.WfPoolCtx, ptr %ctx, i64 0, i32 11
  store float %ds_wfr, ptr %c10, align 4
  call void @pbrt_camera_find_min_diffs(ptr %cam_wfr, ptr %c11)

  %nt_pool = call i32 @lml_parallel_num_threads()
  %lt_tt = icmp slt i32 %nt_pool, %total_tiles
  %nw_i = select i1 %lt_tt, i32 %nt_pool, i32 %total_tiles
  %nw_pos = icmp sgt i32 %nw_i, 0
  %nw_safe = select i1 %nw_pos, i32 %nw_i, i32 1
  %nw64 = sext i32 %nw_safe to i64
  call void @lml_parallel_for(i64 0, i64 %nw64, i64 1, ptr @wf_pool_worker, ptr %ctx)
  br label %ret

ret:
  ret void
}

define dso_local i32 @pbrt_render_wavefront(ptr %sc, ptr %out_override) nounwind {
entry:
  %t0 = call i64 @lml_time_monotonic_ns()
  call void @pbrt_render_wavefront_film(ptr %sc)
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt_ns = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt_ns to double
  %dt_s = fmul double %dt_d, 1.0e-9
  %dt_f = fptrunc double %dt_s to float
  call void @pbrt_exr_set_default_render_time_sec(float %dt_f)
  %wok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %wok
}
