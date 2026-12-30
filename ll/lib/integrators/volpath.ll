; lib/integrators/volpath.ll -- Unbiased Spectral Volumetric Path Integrator
; Exact port of pbrt-v4 VolPathIntegrator: hero-wavelength null-scattering
; delta/ratio tracking (r_u, r_l, T_maj), volumetric emission, HG phase NEE,
; medium-boundary interface pass-through, and 16x16 tile ParallelFor2D.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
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
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
; 192-byte (3 cache lines, zero false sharing) per-worker persistent NanoVDB accessor state across tiles!
%struct.VolpathWorkerAcc = type { %struct.PbrtNanoVDBAccessor, %struct.PbrtNanoVDBAccessor, i32, [44 x i8] }
%struct.VolpathRenderCtx = type { ptr, i32, float, %struct.PbrtCamMinDiff, ptr, i32 }
; Outlined BSSRDF step result: 0:L_out, 1:beta_sw, 2:ru_sss, 3:rl_sw, 4:sw_wi, 5:ok
%struct.VolpathSssOut = type { <4 x float>, <4 x float>, <4 x float>, <4 x float>, %struct.Vec3f, i32 }

declare i1 @pbrt_force_diffuse_enabled(ptr) nounwind memory(argmem: read)
declare void @pbrt_prepare_diffuse(ptr, ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, ptr) nounwind

declare float @llvm.sqrt.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare float @pbrt_clampf(float, float, float) memory(none)
declare <4 x float> @pbrt_fast_exp4(<4 x float>) nounwind memory(none)
declare i64 @lml_time_monotonic_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_default_render_time_sec(float)

declare void @pbrt_seed_medium_rng(ptr captures(none), float, float) nounwind memory(argmem: write)
declare float @pbrt_rng_uniform_f32(ptr captures(none)) nounwind memory(argmem: readwrite)

declare %struct.Vec3f @pbrt_ray_at(%struct.Vec3f, %struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @llvm.fma.f32(float, float, float)

declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)

declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
declare void @pbrt_si_position_diffs(ptr, ptr, float, ptr, ptr, float)
declare void @pbrt_visible_capture(ptr, ptr, ptr, ptr, ptr, i1, ptr, i32, ptr, %struct.TextureDiffs, <4 x float>, float)
declare void @pbrt_gbuffer_add(ptr, ptr, i32, i32, ptr, <4 x float>, %struct.SampledWavelengths, float, float, float)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_swl_terminate_secondary_ptr(ptr captures(none))
declare i32 @pbrt_spec_is_black(<4 x float>)
declare float @pbrt_spec_avg(<4 x float>)
declare <4 x float> @pbrt_spec_clamp_zero(<4 x float>)

declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)

declare void @pbrt_si_inherit_medium(ptr, i32) nounwind
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare %struct.Vec3f @pbrt_shadow_direction(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)
declare i32 @pbrt_scene_has_interface(ptr)

declare %struct.MediumProps @pbrt_medium_sample_point(ptr, %struct.Vec3f, <4 x float>)
declare void @pbrt_medium_nvdb_accs_init(ptr, ptr, ptr)
declare %struct.MediumProps @pbrt_medium_sample_point_cached(ptr, %struct.Vec3f, <4 x float>, ptr, ptr)
declare <4 x float> @pbrt_medium_sample_sigma_t_cached(ptr, %struct.Vec3f, <4 x float>, ptr)
declare void @pbrt_medium_iter_init(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr)
declare void @pbrt_medium_iter_init_cached(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, i32)
declare %struct.MediumProps @pbrt_medium_sample_point_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)
declare i32 @pbrt_medium_nvdb_ratio_track(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, <4 x float>, <4 x float>, <4 x float>, ptr, ptr)
declare i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr, %struct.Vec3f, %struct.Vec3f, float, float, float, ptr, ptr, ptr, <4 x float>, i32, <4 x float>, <4 x float>, ptr, ptr, ptr, ptr)
declare float @pbrt_medium_direction_size(%struct.Vec3f) nounwind memory(none)
declare { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f, float) nounwind memory(none)
declare i32 @pbrt_medium_event_mode(float, float, float, float) nounwind memory(none)

declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare i32 @pbrt_dielectric_is_smooth_reg(ptr, i32)
declare <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, float, i32, ptr)
declare %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, i32, float, i32)
declare i32 @pbrt_bssrdf_probe_sample_at(ptr, ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, float, %struct.Vec2f, ptr, ptr, ptr, ptr, float)
declare <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f, %struct.Vec3f, float, ptr)
declare %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, float, float)
declare i32 @pbrt_resolve_mix_material_diff(ptr, i32, i32, ptr, ptr, %struct.TextureDiffs)
declare i32 @pbrt_light_is_delta(ptr)
declare void @pbrt_err(ptr)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare %struct.Vec3f @pbrt_direct_light_origin(ptr captures(none), ptr captures(none), i32) nounwind memory(argmem: read)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare float @pbrt_bsdf_prepared_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float) memory(read)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_volpath_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr captures(none), ptr captures(none))
declare float @pbrt_path_area_pdf(ptr captures(none), ptr captures(none), i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f) nounwind memory(read)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
declare %struct.Vec3f @pbrt_light_context_normal(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: read)
declare { i32, float } @pbrt_light_sampler_sample_remapped(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)

%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare %struct.CameraSample @pbrt_scene_camera_sample(ptr, ptr, ptr)
declare i1 @pbrt_scene_jitter_disabled(ptr captures(none), i32) memory(argmem: read)
declare ptr @pbrt_film_sensor_lut(ptr)
declare <4 x double> @pbrt_film_accum_sample(<4 x double>, ptr captures(none), <4 x float>, %struct.SampledWavelengths, float, float, float) nounwind memory(read)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare %struct.Ray @pbrt_camera_generate_ray_weighted(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr)
declare void @pbrt_scene_init_sampler(ptr, ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> undef, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

; Round each path density times its proposal PDF before weighting by the shadow estimate.
define float @pbrt_volpath_mis_density(<4 x float> %r_l, <4 x float> %r_u, <4 x float> %r_p, float %p_l, float %scatter_pdf, i1 %delta) nounwind alwaysinline {
entry:
  %vpl = call <4 x float> @splat4(float %p_l)
  %pl = fmul <4 x float> %r_p, %vpl
  %light = fmul <4 x float> %r_l, %pl
  br i1 %delta, label %done, label %scatter
scatter:
  %vsp = call <4 x float> @splat4(float %scatter_pdf)
  %ps = fmul <4 x float> %r_p, %vsp
  %phase = fmul <4 x float> %r_u, %ps
  %both = fadd <4 x float> %light, %phase
  br label %done
done:
  %mis = phi <4 x float> [ %light, %entry ], [ %both, %scatter ]
  %avg = call float @pbrt_spec_avg(<4 x float> %mis)
  ret float %avg
}

define internal i1 @spec4_is_achrom(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %v0 = shufflevector <4 x float> %v, <4 x float> poison, <4 x i32> zeroinitializer
  %eq = fcmp oeq <4 x float> %v, %v0
  %bits = bitcast <4 x i1> %eq to i4
  %all = icmp eq i4 %bits, -1
  ret i1 %all
}

define internal float @spec4_max(<4 x float> %s) nounwind memory(none) alwaysinline {
entry:
  %s0 = extractelement <4 x float> %s, i32 0
  %s1 = extractelement <4 x float> %s, i32 1
  %s2 = extractelement <4 x float> %s, i32 2
  %s3 = extractelement <4 x float> %s, i32 3
  %c01 = fcmp ogt float %s0, %s1
  %m01 = select i1 %c01, float %s0, float %s1
  %c23 = fcmp ogt float %s2, %s3
  %m23 = select i1 %c23, float %s2, float %s3
  %c = fcmp ogt float %m01, %m23
  %m = select i1 %c, float %m01, float %m23
  ret float %m
}

; VolPath and Wavefront both use (beta * etaScale) / Average(r_u).
; Precomputing etaScale / Average(r_u) rounds differently at depth two.
define dso_local <4 x float> @pbrt_volume_survive_roulette(<4 x float> %beta, <4 x float> %ru, float %eta, i1 %enabled, float %u) nounwind memory(none) {
entry:
  br i1 %enabled, label %check_ru, label %keep
check_ru:
  %avg = call float @pbrt_spec_avg(<4 x float> %ru)
  %positive = fcmp ogt float %avg, 0.0
  br i1 %positive, label %check_rr, label %kill
check_rr:
  %ves = call <4 x float> @splat4(float %eta)
  %vavg = call <4 x float> @splat4(float %avg)
  %weighted = fmul <4 x float> %beta, %ves
  %scaled = fdiv <4 x float> %weighted, %vavg
  %peak = call float @spec4_max(<4 x float> %scaled)
  %full = fcmp oge float %peak, 1.0
  br i1 %full, label %keep, label %sample
sample:
  %q = fsub float 1.0, %peak
  %valid = fcmp olt float %q, 1.0
  %survives = fcmp oge float %u, %q
  %ok = and i1 %valid, %survives
  br i1 %ok, label %scale, label %kill
scale:
  %prob = fsub float 1.0, %q
  %vp = call <4 x float> @splat4(float %prob)
  %survived = fdiv <4 x float> %beta, %vp
  ret <4 x float> %survived
keep:
  ret <4 x float> %beta
kill:
  ret <4 x float> zeroinitializer
}

; Safe exp(-dt * sigma_maj) avoiding 0 * +inf = NaN
define internal <4 x float> @safe_exp_neg_dt(<4 x float> %sig, float %dt_in) nounwind memory(none) alwaysinline {
entry:
  %dt_lt = fcmp olt float %dt_in, f0x7F7FFFFF
  %dt = select i1 %dt_lt, float %dt_in, float f0x7F7FFFFF ; clamp to FLT_MAX
  %ndt = fneg float %dt
  %vndt = call <4 x float> @splat4(float %ndt)
  %is_z = fcmp ole <4 x float> %sig, zeroinitializer
  %prod = fmul <4 x float> %sig, %vndt
  %arg = select <4 x i1> %is_z, <4 x float> zeroinitializer, <4 x float> %prod
  %res = call <4 x float> @pbrt_fast_exp4(<4 x float> %arg)
  ret <4 x float> %res
}

declare float @pbrt_sample_exponential(float, float) nounwind memory(none)

; Tag Material "interface" (kind == 6) / null-material spheres with bit 1 of swaps_handedness
; so shapes.ll can skip atan2f, acosf, dpdu/dpdv, and normalize(p_s) during traversal.
define internal void @volpath_tag_shape_arr(ptr %shapes, i32 %n_shapes, ptr %mats, i32 %n_mats) nounwind {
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

define internal void @volpath_tag_interface_shapes(ptr %sc) nounwind {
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
  call void @volpath_tag_shape_arr(ptr %shs, i32 %n_shs, ptr %mats, i32 %n_mats)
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
  call void @volpath_tag_shape_arr(ptr %psh, i32 %pnsh, ptr %mats, i32 %n_mats)
  br label %pr_next
pr_next:
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, %n_prs
  br i1 %pmore, label %pr_loop, label %done
done:
  ret void
}

; ============================================================================
; Volumetric NEE with Ratio-Tracking Transmittance: @pbrt_volpath_sample_ld
; si_ptr != null -> surface interaction; si_ptr == null -> medium at (p_med, wo_med, med_id, g_med)
; ============================================================================

define internal <4 x float> @volpath_sample_ld_ex(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %si_ptr, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %p_med, %struct.Vec3f %wo_med, i32 %med_id, float %g_med, <4 x float> %lams, ptr noalias captures(none) %samp, <4 x float> %beta, <4 x float> %r_p, i32 %has_iface, i32 %bsdf_mode, i32 %do_reg, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med, ptr readonly captures(none) %prep_bsdf, float %ray_time) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %sp_a = alloca float, align 4
  %ltmax_a = alloca float, align 4
  %light_n = alloca %struct.Vec3f, align 4
  %light_err = alloca %struct.Vec3f, align 4
  %rt_tr_a = alloca <4 x float>, align 16
  %rt_ru_a = alloca <4 x float>, align 16
  %s_si = alloca %struct.SurfaceInteraction, align 16
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8

  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %media_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nmedia_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24

  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %media = load ptr, ptr %media_p, align 8
  %n_media = load i32, ptr %nmedia_p, align 4

  %no_l0 = icmp sle i32 %n_lights, 0
  %no_l1 = icmp eq ptr %lights, null
  %no_l = or i1 %no_l0, %no_l1
  br i1 %no_l, label %ret0, label %prep_ctx

prep_ctx:
  %is_surf = icmp ne ptr %si_ptr, null
  br i1 %is_surf, label %ctx_surf, label %ctx_med
ctx_surf:
  %sp_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 0
  %sw_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 2
  %sn_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 4
  %sdu_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 17
  %suv_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 7
  %sm_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 9
  %stri_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 12
  %ref_p_s = load %struct.Vec3f, ptr %sp_p, align 4
  %wo_s = load %struct.Vec3f, ptr %sw_p, align 4
  %ns_s = load %struct.Vec3f, ptr %sn_p, align 4
  %gn_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 3
  %ng_s = load %struct.Vec3f, ptr %gn_p, align 4
  %ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %lsamp, %struct.Vec3f %ng_s, %struct.Vec3f %ns_s)
  %dpdu_s = load %struct.Vec3f, ptr %sdu_p, align 4
  %uv_s = load %struct.Vec2f, ptr %suv_p, align 4
  %mat_s = load i32, ptr %sm_p, align 4
  %tri_s = load i32, ptr %stri_p, align 4
  ; Use the resolved material except at the BSSRDF exit (Sw).
  %valid_mats = icmp ne ptr %mats, null
  %valid_index = icmp ult i32 %mat_s, %n_mats
  %valid_mat = and i1 %valid_mats, %valid_index
  br i1 %valid_mat, label %ctx_material, label %ret0
ctx_material:
  %mi = zext i32 %mat_s to i64
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %mi
  %material_kind = load i32, ptr %mat, align 4
  %sw = icmp eq i32 %bsdf_mode, 2
  ; The prepared BSDF carries the sampled diffuse albedo. Keep scene
  ; materials intact for interface checks on the subsequent shadow ray.
  %forced = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %is_diffuse = or i1 %sw, %forced
  %ctx_kind = select i1 %is_diffuse, i32 0, i32 %material_kind
  %ctx_surface = call %struct.Vec3f @pbrt_direct_light_origin(ptr %si_ptr, ptr %prep_bsdf, i32 %ctx_kind)
  br label %pick_light
ctx_med:
  br label %pick_light

pick_light:
  %ctx_p = phi %struct.Vec3f [ %ctx_surface, %ctx_material ], [ %p_med, %ctx_med ]
  %ref_p = phi %struct.Vec3f [ %ref_p_s, %ctx_material ], [ %p_med, %ctx_med ]
  %ref_wo = phi %struct.Vec3f [ %wo_s, %ctx_material ], [ %wo_med, %ctx_med ]
  %ls_norm = phi %struct.Vec3f [ %ls_n, %ctx_material ], [ zeroinitializer, %ctx_med ]
  %ref_ns = phi %struct.Vec3f [ %ns_s, %ctx_material ], [ zeroinitializer, %ctx_med ]
  %ref_dpdu = phi %struct.Vec3f [ %dpdu_s, %ctx_material ], [ zeroinitializer, %ctx_med ]
  %ref_uv = phi %struct.Vec2f [ %uv_s, %ctx_material ], [ zeroinitializer, %ctx_med ]
  %ref_mat = phi i32 [ %mat_s, %ctx_material ], [ -1, %ctx_med ]
  %ref_tri = phi i32 [ %tri_s, %ctx_material ], [ -1, %ctx_med ]

  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %pick_lid = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %lsamp, %struct.Vec3f %ctx_p, %struct.Vec3f %ls_norm, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick_lid, 0
  %p_l = load float, ptr %p_l_a, align 4
  %lid_ok0 = icmp sge i32 %lid, 0
  %lid_ok1 = icmp slt i32 %lid, %n_lights
  %pl_ok = fcmp ogt float %p_l, 0.0
  %lid_ok = and i1 %lid_ok0, %lid_ok1
  %ok_ls = and i1 %lid_ok, %pl_ok
  br i1 %ok_ls, label %sample_li, label %ret0

sample_li:
  %lid64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %lid64
  %u_lt = extractvalue { i32, float } %pick_lid, 1
  %ls = call %struct.LightLiSample @pbrt_volpath_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %ctx_p, %struct.Vec3f %ref_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, ptr %light_n, ptr %light_err)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_delta = extractvalue %struct.LightLiSample %ls, 4
  %ls_valid = extractvalue %struct.LightLiSample %ls, 5

  %v_ok = icmp ne i32 %ls_valid, 0
  %lp_ok = fcmp ogt float %ls_pdf, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %not_lb = icmp eq i32 %lblk, 0
  %ok0 = and i1 %v_ok, %lp_ok
  %ok1 = and i1 %ok0, %not_lb
  br i1 %ok1, label %eval_scatter, label %ret0

eval_scatter:
  %p_light = fmul float %p_l, %ls_pdf
  br i1 %is_surf, label %eval_bsdf, label %eval_phase

eval_bsdf:
  switch i32 %bsdf_mode, label %eval_bsdf_std [
    i32 1, label %eval_bsdf_diel
    i32 2, label %eval_bsdf_sw
  ]
eval_bsdf_std:
  %has_prep_ld = icmp ne ptr %prep_bsdf, null
  br i1 %has_prep_ld, label %eval_bsdf_prep, label %eval_bsdf_unprep
eval_bsdf_prep:
  %f_b_prep = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep_bsdf, %struct.Vec3f %ref_ns, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, ptr %sp_a)
  br label %eval_bsdf_join
eval_bsdf_unprep:
  %f_b_std = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %ref_mat, ptr %textures, %struct.Vec3f %ref_p, i32 %ref_tri, %struct.Vec3f %ref_ns, %struct.Vec3f %ref_dpdu, %struct.Vec2f %ref_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %ref_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, i32 %do_reg, ptr %sp_a)
  br label %eval_bsdf_join
eval_bsdf_diel:
  %rm64_d = sext i32 %ref_mat to i64
  %rmp_d = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %rm64_d
  %lam0_ld = extractelement <4 x float> %lams, i32 0
  %f_b_diel = call <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr %rmp_d, %struct.Vec3f %ref_ns, %struct.Vec3f %ref_dpdu, %struct.Vec3f %ref_wo, %struct.Vec3f %ls_wi, i32 0, float %lam0_ld, i32 %do_reg, ptr %sp_a)
  br label %eval_bsdf_join
eval_bsdf_sw:
  %rm64_w = sext i32 %ref_mat to i64
  %rmp_w = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %rm64_w
  %reta_p = getelementptr %struct.PbrtMaterial, ptr %rmp_w, i64 0, i32 9
  %reta_w = load float, ptr %reta_p, align 4
  %f_b_sw = call <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f %ref_ns, %struct.Vec3f %ls_wi, float %reta_w, ptr %sp_a)
  br label %eval_bsdf_join
eval_bsdf_join:
  %f_b = phi <4 x float> [ %f_b_prep, %eval_bsdf_prep ], [ %f_b_std, %eval_bsdf_unprep ], [ %f_b_diel, %eval_bsdf_diel ], [ %f_b_sw, %eval_bsdf_sw ]
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %ls_wi, %struct.Vec3f %ref_ns)
  %vcos_b = call <4 x float> @splat4(float %cos_b)
  %fh_s = fmul <4 x float> %f_b, %vcos_b
  %sp_s = load float, ptr %sp_a, align 4
  br label %chk_fhat

eval_phase:
  %dw_p = call float @pbrt_vec3_dot(%struct.Vec3f %ref_wo, %struct.Vec3f %ls_wi)
  %ph_v = call float @pbrt_hg_p(float %dw_p, float %g_med)
  %fh_m = call <4 x float> @splat4(float %ph_v)
  br label %chk_fhat

chk_fhat:
  %f_hat = phi <4 x float> [ %fh_s, %eval_bsdf_join ], [ %fh_m, %eval_phase ]
  %scat_pdf = phi float [ %sp_s, %eval_bsdf_join ], [ %ph_v, %eval_phase ]
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %f_hat)
  %f_ok = icmp eq i32 %fblk, 0
  br i1 %f_ok, label %init_shadow, label %ret0

init_shadow:
  %endpoint_n = load %struct.Vec3f, ptr %light_n, align 4
  %ls_err = load %struct.Vec3f, ptr %light_err, align 4
  br i1 %is_surf, label %sh_surf, label %sh_med
sh_surf:
  %sr_s = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si_ptr, %struct.Vec3f %ls_pl, %struct.Vec3f %ls_err, %struct.Vec3f %endpoint_n, ptr %ltmax_a)
  %sro_s = extractvalue %struct.Ray %sr_s, 0
  %srd_s = extractvalue %struct.Ray %sr_s, 1
  %smed_s = extractvalue %struct.Ray %sr_s, 3
  %stm_s = load float, ptr %ltmax_a, align 4
  br label %sh_start
sh_med:
  %srd_m = call %struct.Vec3f @pbrt_shadow_direction(%struct.Vec3f %p_med, %struct.Vec3f %ls_pl, %struct.Vec3f %ls_err, %struct.Vec3f %endpoint_n)
  br label %sh_start

sh_start:
  %lro0 = phi %struct.Vec3f [ %sro_s, %sh_surf ], [ %p_med, %sh_med ]
  %lrd0 = phi %struct.Vec3f [ %srd_s, %sh_surf ], [ %srd_m, %sh_med ]
  %lmed0 = phi i32 [ %smed_s, %sh_surf ], [ %med_id, %sh_med ]
  %ltm0 = phi float [ %stm_s, %sh_surf ], [ f0x3F7FF972, %sh_med ]
  %one4 = call <4 x float> @splat4(float 1.0)
  ; Any-hit shadow fast path when scene has no media, no interface materials, and ray starts in vacuum
  %hm0 = icmp sgt i32 %n_media, 0
  %hm1 = icmp ne ptr %media, null
  %has_media = and i1 %hm0, %hm1
  %no_med = xor i1 %has_media, true
  %in_vac0 = icmp slt i32 %lmed0, 0
  %vac_and_nomed = and i1 %no_med, %in_vac0
  %no_if0 = icmp eq i32 %has_iface, 0
  %can_fast = and i1 %vac_and_nomed, %no_if0
  br i1 %can_fast, label %fast_sh_chk, label %tr_loop

fast_sh_chk:
  %d2_f = call float @pbrt_vec3_len_sq(%struct.Vec3f %lrd0)
  %d_ok_f = fcmp ogt float %d2_f, 0.0
  br i1 %d_ok_f, label %fast_sh, label %tr_done

fast_sh:
  %occ_f = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0, float %ray_time)
  %vis_f = icmp eq i32 %occ_f, 0
  br i1 %vis_f, label %tr_done, label %ret0

tr_loop:
  %lro = phi %struct.Vec3f [ %lro0, %sh_start ], [ %lro_n, %tr_adv_spawn ]
  %lrd = phi %struct.Vec3f [ %lrd0, %sh_start ], [ %lrd_n, %tr_adv_spawn ]
  %lmed = phi i32 [ %lmed0, %sh_start ], [ %lmed_n, %tr_adv_spawn ]
  %ltm = phi float [ %ltm0, %sh_start ], [ %ltm_n, %tr_adv_spawn ]
  %T_ray = phi <4 x float> [ %one4, %sh_start ], [ %T_after_med, %tr_adv_spawn ]
  %rl_t = phi <4 x float> [ %one4, %sh_start ], [ %rl_after_med, %tr_adv_spawn ]
  %ru_t = phi <4 x float> [ %one4, %sh_start ], [ %ru_after_med, %tr_adv_spawn ]
  %rng_ready = phi i1 [ false, %sh_start ], [ %rng_after_med, %tr_adv_spawn ]

  %dsize = call float @pbrt_medium_direction_size(%struct.Vec3f %lrd)
  %d_ok = fcmp ogt float %dsize, 0.0
  br i1 %d_ok, label %tr_isect, label %tr_done

tr_isect:
  %shit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %lro, %struct.Vec3f %lrd, float %ltm, ptr %s_si, float %ray_time)
  %is_shit = icmp ne i32 %shit, 0
  br i1 %is_shit, label %chk_opaque, label %chk_sh_med

chk_opaque:
  %sm_ip = getelementptr %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 9
  %sm_id = load i32, ptr %sm_ip, align 4
  %sm_ok0 = icmp ne ptr %mats, null
  %sm_ok1 = icmp sge i32 %sm_id, 0
  %sm_ok2 = icmp slt i32 %sm_id, %n_mats
  %sm_ok01 = and i1 %sm_ok0, %sm_ok1
  %sm_ok = and i1 %sm_ok01, %sm_ok2
  br i1 %sm_ok, label %chk_opaque_mat, label %chk_sh_med
chk_opaque_mat:
  %sm64 = sext i32 %sm_id to i64
  %smp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %sm64
  %smk = load i32, ptr %smp, align 4
  %is_if = icmp eq i32 %smk, 6
  br i1 %is_if, label %chk_sh_med, label %ret0

chk_sh_med:
  %has_med0 = icmp sge i32 %lmed, 0
  %has_med1 = icmp slt i32 %lmed, %n_media
  %has_med2 = icmp ne ptr %media, null
  %has_med01 = and i1 %has_med0, %has_med1
  %has_med = and i1 %has_med01, %has_med2
  br i1 %has_med, label %rt_med, label %tr_after_med

rt_med:
  %st_fp = getelementptr inbounds %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 8
  %st_hit = load float, ptr %st_fp, align 4
  %seg_tmax_raw = select i1 %is_shit, float %st_hit, float %ltm
  br i1 %rng_ready, label %rt_rng_ok, label %rt_seed_rng
rt_seed_rng:
  ; Consume two ordered dimensions only on the first unblocked medium
  ; segment. Keep this stream across any subsequent interface crossings.
  %u_sh0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_sh1 = call float @pbrt_sampler_get_1d(ptr %samp)
  call void @pbrt_seed_medium_rng(ptr %rng, float %u_sh0, float %u_sh1)
  br label %rt_rng_ok
rt_rng_ok:
  %sh_mr = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %lrd, float %seg_tmax_raw)
  %lrd_unit = extractvalue { %struct.Vec3f, float } %sh_mr, 0
  %seg_tmax_n = extractvalue { %struct.Vec3f, float } %sh_mr, 1
  %lm64 = sext i32 %lmed to i64
  %med_ptr = getelementptr %struct.PbrtMedium, ptr %media, i64 %lm64
  %sh_cached_med = load i32, ptr %tile_acc_med, align 4
  %sh_acc_warm = icmp eq i32 %lmed, %sh_cached_med
  br i1 %sh_acc_warm, label %rt_accs_ready, label %rt_init_acc
rt_init_acc:
  call void @pbrt_medium_nvdb_accs_init(ptr %med_ptr, ptr %tile_acc_d, ptr %tile_acc_t)
  store i32 %lmed, ptr %tile_acc_med, align 4
  br label %rt_accs_ready
rt_accs_ready:
  %rt_tmax0 = call float @spec4_max(<4 x float> %T_ray)
  %rt_tmax_pos = fcmp ogt float %rt_tmax0, 0.0
  br i1 %rt_tmax_pos, label %rt_try_achrom, label %rt_gen_init

rt_try_achrom:
  %rt_ach = call i32 @pbrt_medium_nvdb_ratio_track(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_unit, float %seg_tmax_n, ptr %tile_acc_d, ptr %rng, <4 x float> %T_ray, <4 x float> %rl_t, <4 x float> %ru_t, ptr %rt_tr_a, ptr %rt_ru_a)
  %rt_ach_ok = icmp ne i32 %rt_ach, 0
  br i1 %rt_ach_ok, label %rt_achrom_done, label %rt_gen_init

rt_achrom_done:
  %Tr_ach = load <4 x float>, ptr %rt_tr_a, align 16
  %rt_black = call i32 @pbrt_spec_is_black(<4 x float> %Tr_ach)
  %rt_tr_pos = icmp eq i32 %rt_black, 0
  br i1 %rt_tr_pos, label %rt_achrom_scale, label %ret0

rt_achrom_scale:
  %ru_ach = load <4 x float>, ptr %rt_ru_a, align 16
  br label %tr_after_med

rt_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_unit, float %seg_tmax_n, <4 x float> %lams, ptr %iter, ptr %mcache, i32 0)
  %u_rt0 = call float @pbrt_rng_uniform_f32(ptr %rng)
  br label %rt_seg_loop

rt_seg_loop:
  %T_maj_s = phi <4 x float> [ %one4, %rt_gen_init ], [ %T_maj_zc, %rt_zero_maj_chr ], [ %T_maj_end_c, %rt_seg_end_chr ]
  %Tr_s = phi <4 x float> [ %T_ray, %rt_gen_init ], [ %Tr_s, %rt_zero_maj_chr ], [ %Tr_in, %rt_seg_end_chr ]
  %rl_s = phi <4 x float> [ %rl_t, %rt_gen_init ], [ %rl_s, %rt_zero_maj_chr ], [ %rl_in, %rt_seg_end_chr ]
  %ru_s = phi <4 x float> [ %ru_t, %rt_gen_init ], [ %ru_s, %rt_zero_maj_chr ], [ %ru_in, %rt_seg_end_chr ]
  %u_rt_s = phi float [ %u_rt0, %rt_gen_init ], [ %u_rt_s, %rt_zero_maj_chr ], [ %u_rt_n, %rt_seg_end_chr ]

  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %seg_t0 = extractvalue %struct.MajorantSeg %seg, 0
  %seg_t1 = extractvalue %struct.MajorantSeg %seg, 1
  %seg_maj = extractvalue %struct.MajorantSeg %seg, 2
  %seg_v = extractvalue %struct.MajorantSeg %seg, 3
  %seg_ok = icmp ne i32 %seg_v, 0
  br i1 %seg_ok, label %rt_chk_maj, label %rt_fin_chr

rt_chk_maj:
  %maj0 = extractelement <4 x float> %seg_maj, i32 0
  %maj_z = fcmp ole float %maj0, 0.0
  br i1 %maj_z, label %rt_zero_maj_chr, label %rt_seg_prep

rt_zero_maj_chr:
  %dt_z = fsub float %seg_t1, %seg_t0
  %ez = call <4 x float> @safe_exp_neg_dt(<4 x float> %seg_maj, float %dt_z)
  %T_maj_zc = fmul <4 x float> %T_maj_s, %ez
  br label %rt_seg_loop

rt_seg_prep:
  br label %rt_in_loop

rt_in_loop:
  %t_cur = phi float [ %seg_t0, %rt_seg_prep ], [ %t_next, %rt_step_cont ]
  %T_maj_in = phi <4 x float> [ %T_maj_s, %rt_seg_prep ], [ %one4, %rt_step_cont ]
  %Tr_in = phi <4 x float> [ %Tr_s, %rt_seg_prep ], [ %Tr_rr, %rt_step_cont ]
  %rl_in = phi <4 x float> [ %rl_s, %rt_seg_prep ], [ %rl_up_g, %rt_step_cont ]
  %ru_in = phi <4 x float> [ %ru_s, %rt_seg_prep ], [ %ru_up_g, %rt_step_cont ]
  %u_in = phi float [ %u_rt_s, %rt_seg_prep ], [ %u_rt_n, %rt_step_cont ]

  %dt_step = call float @pbrt_sample_exponential(float %u_in, float %maj0)
  %t_next = fadd float %t_cur, %dt_step
  %u_rt_n = call float @pbrt_rng_uniform_f32(ptr %rng)
  %in_seg = fcmp olt float %t_next, %seg_t1
  br i1 %in_seg, label %rt_sample, label %rt_seg_end_chr

rt_sample:
  %rt_mp = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_unit, float %t_next, <4 x float> %lams, ptr %tile_acc_d, ptr %tile_acc_t, ptr %mcache)
  %rt_sa = extractvalue %struct.MediumProps %rt_mp, 0
  %rt_ss = extractvalue %struct.MediumProps %rt_mp, 1
  %rt_rest = fsub <4 x float> %seg_maj, %rt_sa
  %sn_r0 = fsub <4 x float> %rt_rest, %rt_ss
  %sn_r = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn_r0)
  %dt_a = fsub float %t_next, %t_cur
  %ea = call <4 x float> @safe_exp_neg_dt(<4 x float> %seg_maj, float %dt_a)
  %Tm_hit = fmul <4 x float> %T_maj_in, %ea
  %tm0 = extractelement <4 x float> %Tm_hit, i32 0
  %pdf_rt = fmul float %tm0, %maj0
  %pdf_z = fcmp ule float %pdf_rt, 0.0
  br i1 %pdf_z, label %ret0, label %rt_gen_upd
rt_gen_upd:
  %vpdf_rt = call <4 x float> @splat4(float %pdf_rt)
  %tm_sn = fmul <4 x float> %Tm_hit, %sn_r
  %tm_mj = fmul <4 x float> %Tm_hit, %seg_maj
  %r_sn_g = fdiv <4 x float> %tm_sn, %vpdf_rt
  %r_mj_g = fdiv <4 x float> %tm_mj, %vpdf_rt
  %Tr_up = fmul <4 x float> %Tr_in, %r_sn_g
  %rl_up_g = fmul <4 x float> %rl_in, %r_mj_g
  %ru_up_g = fmul <4 x float> %ru_in, %r_sn_g

  ; Ratio-tracking Russian Roulette matching v4: (T_ray / avg).Max() < 0.05
  %rlru = fadd <4 x float> %rl_up_g, %ru_up_g
  %avg_rr = call float @pbrt_spec_avg(<4 x float> %rlru)
  %avg_pos = fcmp ogt float %avg_rr, 0.0
  br i1 %avg_pos, label %rt_rr_chk, label %ret0
rt_rr_chk:
  %tr_max = call float @spec4_max(<4 x float> %Tr_up)
  %tr_est = fdiv float %tr_max, %avg_rr
  %do_rr = fcmp olt float %tr_est, f0x3D4CCCCD
  br i1 %do_rr, label %rt_rr, label %rt_chk_alive
rt_rr:
  %u_rr = call float @pbrt_rng_uniform_f32(ptr %rng)
  %kill_rr = fcmp olt float %u_rr, 0.75
  br i1 %kill_rr, label %ret0, label %rt_rr_surv
rt_rr_surv:
  %v4_sc = call <4 x float> @splat4(float 4.0)
  %Tr_sc = fmul <4 x float> %Tr_up, %v4_sc
  br label %rt_chk_alive
rt_chk_alive:
  %Tr_rr = phi <4 x float> [ %Tr_up, %rt_rr_chk ], [ %Tr_sc, %rt_rr_surv ]
  %tb_r = call i32 @pbrt_spec_is_black(<4 x float> %Tr_rr)
  %is_tb = icmp ne i32 %tb_r, 0
  br i1 %is_tb, label %ret0, label %rt_step_cont
rt_step_cont:
  br label %rt_in_loop

rt_seg_end_chr:
  %dt_e = fsub float %seg_t1, %t_cur
  %ee = call <4 x float> @safe_exp_neg_dt(<4 x float> %seg_maj, float %dt_e)
  %T_maj_end_c = fmul <4 x float> %T_maj_in, %ee
  br label %rt_seg_loop

rt_fin_chr:
  %tm_f0 = extractelement <4 x float> %T_maj_s, i32 0
  %tm_fz = fcmp ule float %tm_f0, 0.0
  br i1 %tm_fz, label %ret0, label %rt_fin_div
rt_fin_div:
  %vtm0 = call <4 x float> @splat4(float %tm_f0)
  %tr_rat = fdiv <4 x float> %T_maj_s, %vtm0
  %Tr_fm = fmul <4 x float> %Tr_s, %tr_rat
  %rl_fm = fmul <4 x float> %rl_s, %tr_rat
  %ru_fm = fmul <4 x float> %ru_s, %tr_rat
  br label %tr_after_med

tr_after_med:
  %T_after_med = phi <4 x float> [ %T_ray, %chk_sh_med ], [ %Tr_fm, %rt_fin_div ], [ %Tr_ach, %rt_achrom_scale ]
  %rl_after_med = phi <4 x float> [ %rl_t, %chk_sh_med ], [ %rl_fm, %rt_fin_div ], [ %rl_t, %rt_achrom_scale ]
  %ru_after_med = phi <4 x float> [ %ru_t, %chk_sh_med ], [ %ru_fm, %rt_fin_div ], [ %ru_ach, %rt_achrom_scale ]
  %rng_after_med = phi i1 [ %rng_ready, %chk_sh_med ], [ true, %rt_fin_div ], [ true, %rt_achrom_scale ]
  %tb_m = call i32 @pbrt_spec_is_black(<4 x float> %T_after_med)
  %is_tbm = icmp ne i32 %tb_m, 0
  br i1 %is_tbm, label %ret0, label %chk_tr_end
chk_tr_end:
  br i1 %is_shit, label %tr_adv, label %tr_done
tr_adv:
  call void @pbrt_si_inherit_medium(ptr %s_si, i32 %lmed)
  br label %tr_adv_spawn
tr_adv_spawn:
  %nr_sh = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %s_si, %struct.Vec3f %ls_pl, %struct.Vec3f %ls_err, %struct.Vec3f %endpoint_n, ptr %ltmax_a)
  %lro_n = extractvalue %struct.Ray %nr_sh, 0
  %lrd_n = extractvalue %struct.Ray %nr_sh, 1
  %lmed_n = extractvalue %struct.Ray %nr_sh, 3
  %ltm_n = load float, ptr %ltmax_a, align 4
  br label %tr_loop

tr_done:
  %T_fin = phi <4 x float> [ %T_ray, %tr_loop ], [ %T_after_med, %chk_tr_end ], [ %one4, %fast_sh_chk ], [ %one4, %fast_sh ]
  %rl_fin0 = phi <4 x float> [ %rl_t, %tr_loop ], [ %rl_after_med, %chk_tr_end ], [ %one4, %fast_sh_chk ], [ %one4, %fast_sh ]
  %ru_fin0 = phi <4 x float> [ %ru_t, %tr_loop ], [ %ru_after_med, %chk_tr_end ], [ %one4, %fast_sh_chk ], [ %one4, %fast_sh ]

  %is_dl = icmp ne i32 %ls_delta, 0
  %not_dl = xor i1 %is_dl, true
  %def_sp0 = fcmp olt float %scat_pdf, 0.0
  %def_sp1 = and i1 %def_sp0, %is_surf
  %def_sp = and i1 %def_sp1, %not_dl
  br i1 %def_sp, label %tr_eval_pdf, label %tr_mis_go
tr_eval_pdf:
  %has_prep_pdf = icmp ne ptr %prep_bsdf, null
  br i1 %has_prep_pdf, label %tr_eval_pdf_prep, label %tr_eval_pdf_unprep
tr_eval_pdf_prep:
  %sp_fb_p = call float @pbrt_bsdf_prepared_pdf(ptr %prep_bsdf, %struct.Vec3f %ref_ns, %struct.Vec3f %ls_wi, <4 x float> %lams)
  br label %tr_mis_go
tr_eval_pdf_unprep:
  %sp_fb = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %ref_mat, ptr %textures, %struct.Vec3f %ref_p, i32 %ref_tri, %struct.Vec3f %ref_ns, %struct.Vec3f %ref_dpdu, %struct.Vec2f %ref_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %ref_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 %do_reg)
  br label %tr_mis_go
tr_mis_go:
  %scat_pdf_fin = phi float [ %scat_pdf, %tr_done ], [ %sp_fb_p, %tr_eval_pdf_prep ], [ %sp_fb, %tr_eval_pdf_unprep ]
  %denom = call float @pbrt_volpath_mis_density(<4 x float> %rl_fin0, <4 x float> %ru_fin0, <4 x float> %r_p, float %p_light, float %scat_pdf_fin, i1 %is_dl)
  %dz = fcmp ule float %denom, 0.0
  br i1 %dz, label %ret0, label %emit_ld

emit_ld:
  %vden = call <4 x float> @splat4(float %denom)
  %c0 = fmul <4 x float> %beta, %f_hat
  %c1 = fmul <4 x float> %c0, %T_fin
  %c2 = fmul <4 x float> %c1, %ls_L
  %res = fdiv <4 x float> %c2, %vden
  ret <4 x float> %res

ret0:
  ret <4 x float> zeroinitializer
}

define dso_local <4 x float> @pbrt_volpath_sample_ld(ptr %sc, ptr %si_ptr, %struct.Vec3f %p_med, %struct.Vec3f %wo_med, i32 %med_id, float %g_med, <4 x float> %lams, ptr %samp, <4 x float> %beta, <4 x float> %r_p) nounwind {
entry:
  %acc_d = alloca %struct.PbrtNanoVDBAccessor, align 8
  %acc_t = alloca %struct.PbrtNanoVDBAccessor, align 8
  %acc_med = alloca i32, align 4
  store i32 -1, ptr %acc_med, align 4
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %r = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr %si_ptr, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %p_med, %struct.Vec3f %wo_med, i32 %med_id, float %g_med, <4 x float> %lams, ptr %samp, <4 x float> %beta, <4 x float> %r_p, i32 %hi, i32 0, i32 0, ptr %acc_d, ptr %acc_t, ptr %acc_med, ptr null, float 0.0)
  ret <4 x float> %r
}

; ============================================================================
; Outlined Cold Subsurface BSSRDF Probe Step (keeps 112B pi_si off hot stack)
; ============================================================================

define internal void @volpath_sss_step(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %mp_chk, i32 %mat_id, ptr noalias captures(none) %si, %struct.TextureDiffs %uv_diffs, i32 %med_id, <4 x float> %lams, ptr noalias captures(none) %samp, i32 %has_iface, <4 x float> %L_after_nee, <4 x float> %beta_up, <4 x float> %ru_post, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med, ptr noalias writeonly captures(none) %out, float %ray_time) nounwind noinline cold {
entry:
  %pi_si = alloca %struct.SurfaceInteraction, align 16
  %sss_wt = alloca <4 x float>, align 16
  %sss_ru_sc = alloca <4 x float>, align 16

  %texs_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %textures = load ptr, ptr %texs_p, align 8
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4

  %u_p1 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_p2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %p_ok = call i32 @pbrt_bssrdf_probe_sample_at(ptr %bvh, ptr %mp_chk, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs, <4 x float> %lams, float %u_p1, %struct.Vec2f %u_p2, ptr %samp, ptr %pi_si, ptr %sss_wt, ptr %sss_ru_sc, float %ray_time)
  %got_pi = icmp ne i32 %p_ok, 0
  br i1 %got_pi, label %sss_eval_exit, label %ret_fail_entry

sss_eval_exit:
  call void @pbrt_si_inherit_medium(ptr %pi_si, i32 %med_id)
  br label %sss_after_prop
sss_after_prop:
  %wt_v = load <4 x float>, ptr %sss_wt, align 16
  %ru_sc_v = load <4 x float>, ptr %sss_ru_sc, align 16
  %beta_sss = fmul <4 x float> %beta_up, %wt_v
  %ru_sss = fmul <4 x float> %ru_post, %ru_sc_v
  %pi_ns_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 4
  %pi_ns = load %struct.Vec3f, ptr %pi_ns_ptr, align 4
  %sss_etap = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 9
  %sss_eta = load float, ptr %sss_etap, align 4
  %hl0 = icmp sgt i32 %n_lights, 0
  %hl1 = icmp ne ptr %lights, null
  %has_lights = and i1 %hl0, %hl1
  br i1 %has_lights, label %sss_call_nee, label %sss_after_nee
sss_call_nee:
  %Ld_sw = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr %pi_si, %struct.TextureDiffs zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 -1, float 0.0, <4 x float> %lams, ptr %samp, <4 x float> %beta_sss, <4 x float> %ru_sss, i32 %has_iface, i32 2, i32 0, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr null, float %ray_time)
  %L_sss_nee = fadd <4 x float> %L_after_nee, %Ld_sw
  br label %sss_after_nee
sss_after_nee:
  %L_after_sss_nee = phi <4 x float> [ %L_after_nee, %sss_after_prop ], [ %L_sss_nee, %sss_call_nee ]
  %u_sw1 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_sw = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %pi_dpdu_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 17
  %pi_dpdu = load %struct.Vec3f, ptr %pi_dpdu_ptr, align 4
  %sw_s = call %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %pi_ns, %struct.Vec3f %pi_dpdu, %struct.Vec2f %u_sw, float %sss_eta)
  %sw_f = extractvalue %struct.BSDFSample %sw_s, 0
  %sw_wi = extractvalue %struct.BSDFSample %sw_s, 1
  %sw_pdf = extractvalue %struct.BSDFSample %sw_s, 2
  %sw_fl = extractvalue %struct.BSDFSample %sw_s, 3
  %sw_fl_ok = icmp ne i32 %sw_fl, 0
  %sw_p_ok = fcmp ogt float %sw_pdf, 0.0
  %sw_blk = call i32 @pbrt_spec_is_black(<4 x float> %sw_f)
  %sw_nblk = icmp eq i32 %sw_blk, 0
  %sw_ok0 = and i1 %sw_fl_ok, %sw_p_ok
  %sw_ok = and i1 %sw_ok0, %sw_nblk
  br i1 %sw_ok, label %sss_sw_ok, label %ret_fail_sss

sss_sw_ok:
  %cos_swi = call float @pbrt_abs_dot_normal(%struct.Vec3f %sw_wi, %struct.Vec3f %pi_ns)
  ; beta *= (Sw.f * AbsDot(wi, ns)) / Sw.pdf
  %vcos_sw = call <4 x float> @splat4(float %cos_swi)
  %vsw_p = call <4 x float> @splat4(float %sw_pdf)
  %weighted_sw = fmul <4 x float> %sw_f, %vcos_sw
  %factor_sw = fdiv <4 x float> %weighted_sw, %vsw_p
  %beta_sw = fmul <4 x float> %beta_sss, %factor_sw
  %rl_sw = fdiv <4 x float> %ru_sss, %vsw_p
  %si_sz_p = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %si_sz = ptrtoint ptr %si_sz_p to i64
  call void @llvm.memcpy.p0.p0.i64(ptr align 16 %si, ptr align 16 %pi_si, i64 %si_sz, i1 false)
  %o0 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 0
  %o1 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 1
  %o2 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 2
  %o3 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 3
  %o4 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 4
  %o5 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 5
  store <4 x float> %L_after_sss_nee, ptr %o0, align 16
  store <4 x float> %beta_sw, ptr %o1, align 16
  store <4 x float> %ru_sss, ptr %o2, align 16
  store <4 x float> %rl_sw, ptr %o3, align 16
  store %struct.Vec3f %sw_wi, ptr %o4, align 4
  store i32 1, ptr %o5, align 4
  ret void

ret_fail_entry:
  %oe0 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 0
  %oe5 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 5
  store <4 x float> %L_after_nee, ptr %oe0, align 16
  store i32 0, ptr %oe5, align 4
  ret void

ret_fail_sss:
  %os0 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 0
  %os5 = getelementptr inbounds %struct.VolpathSssOut, ptr %out, i64 0, i32 5
  store <4 x float> %L_after_sss_nee, ptr %os0, align 16
  store i32 0, ptr %os5, align 4
  ret void
}

; ============================================================================
; Volumetric Path Radiance Estimator: @pbrt_volpath_li
; ============================================================================

@simplevol_light_error = private unnamed_addr constant [77 x i8] c"pbrt: SimpleVolPathIntegrator only supports area and infinite light sources\0A\00", align 1
@simplevol_surface_error = private unnamed_addr constant [67 x i8] c"pbrt: SimpleVolPathIntegrator doesn't support surface scattering.\0A\00", align 1

define dso_local i1 @pbrt_simplevol_supported_lights(ptr %sc) nounwind {
entry:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lp, align 8
  %count = load i32, ptr %np, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %test ]
  %more = icmp slt i32 %i, %count
  br i1 %more, label %test, label %ok
test:
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %i
  %delta = call i32 @pbrt_light_is_delta(ptr %light)
  %bad = icmp ne i32 %delta, 0
  %next = add nuw nsw i32 %i, 1
  br i1 %bad, label %unsupported, label %loop
unsupported:
  ret i1 false
ok:
  ret i1 true
}

; A null material passes through (0). A BSDF with no valid sample, including
; black diffuse on an emitter, terminates normally (1). Scattering fails (-1).
define dso_local i32 @pbrt_simplevol_surface(ptr %sc, ptr %si, ptr %samp, <4 x float> %lams, %struct.TextureDiffs %uv_diffs) nounwind {
entry:
  %replacement = alloca %struct.PbrtMaterial, align 32
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %mat = load i32, ptr %mat_p, align 4
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %has_mat = icmp ult i32 %mat, %n_mats
  %allocated = icmp ne ptr %mats, null
  %available = and i1 %has_mat, %allocated
  br i1 %available, label %resolve, label %boundary
resolve:
  %textures = load ptr, ptr %texs_p, align 8
  %mat_id = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs)
  %valid = icmp ult i32 %mat_id, %n_mats
  br i1 %valid, label %check, label %boundary
check:
  store i32 %mat_id, ptr %mat_p, align 4
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %mat_id
  %kind = load i32, ptr %mp, align 4
  %interface = icmp eq i32 %kind, 6
  br i1 %interface, label %boundary, label %check_bump
boundary:
  ret i32 0
check_bump:
  %flags_p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %flags = load i32, ptr %flags_p, align 4
  %bump = and i32 %flags, -16
  %has_bump = icmp ne i32 %bump, 0
  br i1 %has_bump, label %do_bump, label %after_bump
do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs)
  br label %after_bump
after_bump:
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  br i1 %force, label %replace_bsdf, label %sample
replace_bsdf:
  call void @pbrt_prepare_diffuse(ptr %replacement, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs, <4 x float> %lams, ptr %samp)
  br label %sample
sample:
  %active_mats = phi ptr [ %mats, %after_bump ], [ %replacement, %replace_bsdf ]
  %active_id = phi i32 [ %mat_id, %after_bump ], [ 0, %replace_bsdf ]
  %active_kind = phi i32 [ %kind, %after_bump ], [ 0, %replace_bsdf ]
  %wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %du_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %ns = load %struct.Vec3f, ptr %ns_p, align 4
  %du = load %struct.Vec3f, ptr %du_p, align 4
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %subsurface = icmp eq i32 %active_kind, 10
  br i1 %subsurface, label %dielectric, label %ordinary
dielectric:
  %lam0 = extractelement <4 x float> %lams, i32 0
  %glass = call %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr %mp, %struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, i32 0, float %lam0, i32 0)
  br label %finish
ordinary:
  %uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %face_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %position = load %struct.Vec3f, ptr %si, align 4
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %face = load i32, ptr %face_p, align 4
  %ordinary_bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %active_mats, i32 %active_id, ptr %textures, %struct.Vec3f %position, i32 %face, %struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f %uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 0, i32 0)
  br label %finish
finish:
  %bs = phi %struct.BSDFSample [ %glass, %dielectric ], [ %ordinary_bs, %ordinary ]
  %f = extractvalue %struct.BSDFSample %bs, 0
  %pdf = extractvalue %struct.BSDFSample %bs, 2
  %event = extractvalue %struct.BSDFSample %bs, 3
  %event_ok = icmp ne i32 %event, 0
  %pdf_ok = fcmp ogt float %pdf, 0.0
  %black = call i32 @pbrt_spec_is_black(<4 x float> %f)
  %nonzero = icmp eq i32 %black, 0
  %sampled = and i1 %event_ok, %pdf_ok
  %scattering = and i1 %sampled, %nonzero
  %action = select i1 %scattering, i32 -1, i32 1
  ret i32 %action
}

; SimpleVolPath samples a single wavelength with analog delta tracking.
; An event is a pass (0), a new ray (1), or termination with emission (2).
%struct.SimpleVolEvent = type { i32, %struct.Vec3f, %struct.Vec3f, <4 x float> }

define dso_local %struct.SimpleVolEvent @pbrt_simplevol_track(ptr %sc, i32 %id, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t_max, <4 x float> %lams, ptr %samp, i1 %can_scatter, ptr %acc_d, ptr %acc_t, ptr %acc_id) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %iter = alloca %struct.MajorantIter, align 32
  %cache = alloca %struct.MedRayCache, align 32
  %wi_p = alloca %struct.Vec3f, align 8
  %list_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %list = load ptr, ptr %list_p, align 8
  %index = zext i32 %id to i64
  %med = getelementptr %struct.PbrtMedium, ptr %list, i64 %index
  %previous = load i32, ptr %acc_id, align 4
  %ready = icmp eq i32 %previous, %id
  br i1 %ready, label %init, label %reset
reset:
  call void @pbrt_medium_nvdb_accs_init(ptr %med, ptr %acc_d, ptr %acc_t)
  store i32 %id, ptr %acc_id, align 4
  br label %init
init:
  %seed0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %seed1 = call float @pbrt_sampler_get_1d(ptr %samp)
  call void @pbrt_seed_medium_rng(ptr %rng, float %seed0, float %seed1)
  %u0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %um0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %ray = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %rd, float %t_max)
  %unit = extractvalue { %struct.Vec3f, float } %ray, 0
  %limit = extractvalue { %struct.Vec3f, float } %ray, 1
  call void @pbrt_medium_iter_init_cached(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %unit, float %limit, <4 x float> %lams, ptr %iter, ptr %cache, i32 1)
  br label %advance
advance:
  %u_seg = phi float [ %u0, %init ], [ %u_seg, %check ], [ %u_next, %sample ]
  %mode_seg = phi float [ %um0, %init ], [ %mode_seg, %check ], [ %um, %sample ]
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %valid = extractvalue %struct.MajorantSeg %seg, 3
  %more = icmp ne i32 %valid, 0
  br i1 %more, label %check, label %pass
check:
  %start = extractvalue %struct.MajorantSeg %seg, 0
  %end = extractvalue %struct.MajorantSeg %seg, 1
  %sigma_maj = extractvalue %struct.MajorantSeg %seg, 2
  %maj = extractelement <4 x float> %sigma_maj, i32 0
  %positive = fcmp ogt float %maj, 0.0
  br i1 %positive, label %sample, label %advance
sample:
  %t0 = phi float [ %start, %check ], [ %t, %null_event ]
  %u = phi float [ %u_seg, %check ], [ %u_next, %null_event ]
  %um = phi float [ %mode_seg, %check ], [ %um_next, %null_event ]
  %dt = call float @pbrt_sample_exponential(float %u, float %maj)
  %t = fadd float %t0, %dt
  ; SampleT_maj advances its RNG before checking the segment endpoint.
  %u_next = call float @pbrt_rng_uniform_f32(ptr %rng)
  %inside = fcmp olt float %t, %end
  br i1 %inside, label %event, label %advance
event:
  %mp = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %unit, float %t, <4 x float> %lams, ptr %acc_d, ptr %acc_t, ptr %cache)
  %sigma_a = extractvalue %struct.MediumProps %mp, 0
  %sigma_s = extractvalue %struct.MediumProps %mp, 1
  %sa = extractelement <4 x float> %sigma_a, i32 0
  %ss = extractelement <4 x float> %sigma_s, i32 0
  %mode = call i32 @pbrt_medium_event_mode(float %sa, float %ss, float %maj, float %um)
  switch i32 %mode, label %null_event [
    i32 0, label %absorb
    i32 1, label %scatter
  ]
null_event:
  %um_next = call float @pbrt_rng_uniform_f32(ptr %rng)
  br label %sample
absorb:
  %le = extractvalue %struct.MediumProps %mp, 2
  %absorbed = insertvalue %struct.SimpleVolEvent { i32 2, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, <4 x float> zeroinitializer }, <4 x float> %le, 3
  ret %struct.SimpleVolEvent %absorbed
scatter:
  br i1 %can_scatter, label %phase, label %stop
phase:
  ; HG samples its own density. The phase/PDF ratio is one.
  %ux = call float @pbrt_rng_uniform_f32(ptr %rng)
  %uy = call float @pbrt_rng_uniform_f32(ptr %rng)
  %uv0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %uy, 1
  %wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %g = extractvalue %struct.MediumProps %mp, 3
  %pdf = call float @pbrt_hg_sample(%struct.Vec3f %wo, float %g, %struct.Vec2f %uv, ptr %wi_p)
  %ok = fcmp ogt float %pdf, 0.0
  br i1 %ok, label %resume, label %stop
resume:
  %p = call %struct.Vec3f @pbrt_ray_at(%struct.Vec3f %ro, %struct.Vec3f %unit, float %t)
  %wi = load %struct.Vec3f, ptr %wi_p, align 4
  %ev0 = insertvalue %struct.SimpleVolEvent zeroinitializer, i32 1, 0
  %ev1 = insertvalue %struct.SimpleVolEvent %ev0, %struct.Vec3f %p, 1
  %ev = insertvalue %struct.SimpleVolEvent %ev1, %struct.Vec3f %wi, 2
  ret %struct.SimpleVolEvent %ev
stop:
  %terminal = insertvalue %struct.SimpleVolEvent zeroinitializer, i32 2, 0
  ret %struct.SimpleVolEvent %terminal
pass:
  ret %struct.SimpleVolEvent zeroinitializer
}

define internal <4 x float> @simplevol_li(ptr %sc, %struct.Ray %ray0, ptr %swl, ptr %samp, ptr %acc_d, ptr %acc_t, ptr %acc_id, ptr %ray_diff, ptr %cam_md, float %scale, ptr %failed) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  call void @pbrt_swl_terminate_secondary_ptr(ptr %swl)
  %lams = load <4 x float>, ptr %swl, align 16
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %time = extractvalue %struct.Ray %ray0, 2
  %med0 = extractvalue %struct.Ray %ray0, 3
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %has_diffs = icmp ne ptr %ray_diff, null
  %camera = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %nmedia_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %max_depth = load i32, ptr %md_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %n_media = load i32, ptr %nmedia_p, align 4
  br label %bounce
bounce:
  %ro = phi %struct.Vec3f [ %ro0, %entry ], [ %pt, %scatter ], [ %next_o, %boundary ]
  %rd = phi %struct.Vec3f [ %rd0, %entry ], [ %wi, %scatter ], [ %rd, %boundary ]
  %med = phi i32 [ %med0, %entry ], [ %med, %scatter ], [ %next_med, %boundary ]
  %depth = phi i32 [ 0, %entry ], [ %next_depth, %scatter ], [ %depth, %boundary ]
  %L = phi <4 x float> [ zeroinitializer, %entry ], [ %L, %scatter ], [ %surface_L, %boundary ]
  %len = call float @pbrt_medium_direction_size(%struct.Vec3f %rd)
  %valid = fcmp ogt float %len, 0.0
  br i1 %valid, label %trace, label %done
done:
  ret <4 x float> %L
trace:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %time)
  %surface = icmp ne i32 %hit, 0
  %in_medium = icmp ult i32 %med, %n_media
  br i1 %in_medium, label %track, label %pass
track:
  %t_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %t_p, align 4
  %limit = select i1 %surface, float %t, float f0x7F800000
  %below_limit = icmp slt i32 %depth, %max_depth
  %ev = call %struct.SimpleVolEvent @pbrt_simplevol_track(ptr %sc, i32 %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, <4 x float> %lams, ptr %samp, i1 %below_limit, ptr %acc_d, ptr %acc_t, ptr %acc_id)
  %status = extractvalue %struct.SimpleVolEvent %ev, 0
  switch i32 %status, label %pass [
    i32 1, label %scatter
    i32 2, label %terminal
  ]
scatter:
  %pt = extractvalue %struct.SimpleVolEvent %ev, 1
  %wi = extractvalue %struct.SimpleVolEvent %ev, 2
  %next_depth = add i32 %depth, 1
  br label %bounce
terminal:
  %le = extractvalue %struct.SimpleVolEvent %ev, 3
  %result = fadd <4 x float> %L, %le
  ret <4 x float> %result
pass:
  br i1 %surface, label %on_hit, label %escape
escape:
  %ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %ids = load ptr, ptr %ids_p, align 8
  %count = load i32, ptr %count_p, align 4
  br label %inf_loop
inf_loop:
  %i = phi i32 [ 0, %escape ], [ %i1, %inf_next ]
  %total = phi <4 x float> [ %L, %escape ], [ %new_total, %inf_next ]
  %more = icmp slt i32 %i, %count
  br i1 %more, label %inf_body, label %inf_done
inf_body:
  %i64 = zext i32 %i to i64
  %id_p = getelementptr i32, ptr %ids, i64 %i64
  %id = load i32, ptr %id_p, align 4
  %valid_id = icmp ult i32 %id, %n_lights
  br i1 %valid_id, label %inf_eval, label %inf_next
inf_eval:
  %id64 = zext i32 %id to i64
  %light = getelementptr %struct.PbrtLight, ptr %lights, i64 %id64
  %inf_le = call <4 x float> @pbrt_light_le_ray(ptr %light, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %sum = fadd <4 x float> %total, %inf_le
  br label %inf_next
inf_next:
  %new_total = phi <4 x float> [ %total, %inf_body ], [ %sum, %inf_eval ]
  %i1 = add i32 %i, 1
  br label %inf_loop
inf_done:
  ret <4 x float> %total
on_hit:
  %al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %al = load i32, ptr %al_p, align 4
  %emitter = icmp ult i32 %al, %n_lights
  br i1 %emitter, label %area, label %material
area:
  %al64 = zext i32 %al to i64
  %area_light = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %n = load %struct.Vec3f, ptr %n_p, align 4
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %area_le = call <4 x float> @pbrt_light_area_l(ptr %area_light, %struct.Vec3f %n, %struct.Vec2f %uv, %struct.Vec3f %wo, <4 x float> %lams)
  %lit = fadd <4 x float> %L, %area_le
  br label %material
material:
  %surface_L = phi <4 x float> [ %L, %on_hit ], [ %lit, %area ]
  ; Boundary crossings preserve camera differentials. Phase scattering does not.
  %direct = icmp eq i32 %depth, 0
  %live = and i1 %has_diffs, %direct
  br i1 %has_diffs, label %footprint, label %sample
footprint:
  br i1 %direct, label %project, label %approximate
project:
  %pair = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %ray_diff)
  %uv0 = extractvalue { %struct.TextureDiffs, i1 } %pair, 0
  %ok = extractvalue { %struct.TextureDiffs, i1 } %pair, 1
  br i1 %ok, label %sample, label %approximate
approximate:
  %uv1 = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %camera, ptr %cam_md, float %scale, ptr %si, float %time)
  br label %sample
sample:
  %diffs = phi %struct.TextureDiffs [ zeroinitializer, %material ], [ %uv0, %project ], [ %uv1, %approximate ]
  %action = call i32 @pbrt_simplevol_surface(ptr %sc, ptr %si, ptr %samp, <4 x float> %lams, %struct.TextureDiffs %diffs)
  switch i32 %action, label %finish [
    i32 -1, label %fail
    i32 0, label %skip
  ]
fail:
  store atomic i32 1, ptr %failed monotonic, align 4
  br label %finish
finish:
  ret <4 x float> %surface_L
skip:
  br i1 %live, label %skip_diffs, label %boundary
skip_diffs:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %boundary
boundary:
  call void @pbrt_si_inherit_medium(ptr %si, i32 %med)
  %ray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %next_o = extractvalue %struct.Ray %ray, 0
  %next_med = extractvalue %struct.Ray %ray, 3
  br label %bounce
}

define internal <4 x float> @volpath_li_ex(ptr noalias readonly captures(none) %sc, %struct.Ray %ray0, ptr noalias captures(none) %swl_p, ptr noalias captures(none) %samp, i32 %has_iface, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, ptr readonly captures(none) %cam_md, ptr noalias captures(none) %visible, ptr captures(none) %failed) nounwind {
entry:
  %diff_time = extractvalue %struct.Ray %ray0, 2
  %replacement = alloca %struct.PbrtMaterial, align 32
  %force_diffuse = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %ray_diff = alloca %struct.PbrtRayDiff, align 4
  %si = alloca %struct.SurfaceInteraction, align 16
  %prep_bsdf = alloca %struct.PbrtPreparedBSDF, align 16
  %sss_out = alloca %struct.VolpathSssOut, align 16
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %wi_ph_a = alloca %struct.Vec3f, align 4
  %dt_t_a = alloca float, align 4
  %dt_rl_a = alloca <4 x float>, align 16
  %dt_g_a = alloca float, align 4
  %dt_L_a = alloca <4 x float>, align 16

  %lams_p = getelementptr inbounds %struct.SampledWavelengths, ptr %swl_p, i64 0, i32 0
  %lams = load <4 x float>, ptr %lams_p, align 16
  %lam0 = extractelement <4 x float> %lams, i32 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %med0 = extractvalue %struct.Ray %ray0, 3
  %cam_li = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %has_diffs_cfg = fcmp ogt float %diff_scale, 0.0

  %ik_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %ei_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ik_v = load i32, ptr %ik_p, align 4
  %ei_v = load i32, ptr %ei_p, align 4
  %ik_le1 = icmp ule i32 %ik_v, 1
  %ei_nz = icmp ne i32 %ei_v, 0
  %reg_b = and i1 %ik_le1, %ei_nz
  %use_reg_cfg = zext i1 %reg_b to i32
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %media_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nmedia_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %max_depth = load i32, ptr %md_p, align 4
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %media = load ptr, ptr %media_p, align 8
  %n_media = load i32, ptr %nmedia_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4

  %one4 = call <4 x float> @splat4(float 1.0)
  %scene_tex = icmp ne ptr %textures, null
  ; Depth derivatives are required even without any texture lookups.
  %vis_active = icmp ne ptr %visible, null
  %need_dp = or i1 %scene_tex, %vis_active
  %enable_diffs = and i1 %has_diffs_cfg, %need_dp
  %simple = icmp eq i32 %ik_v, 3
  br i1 %simple, label %simplevol, label %bounce_loop
simplevol:
  %have_md = icmp ne ptr %cam_md, null
  %diff_ready = and i1 %have_md, %enable_diffs
  %want_diffs = and i1 %diff_ready, %scene_tex
  br i1 %want_diffs, label %simple_diffs, label %simple_start
simple_diffs:
  call void @pbrt_camera_ray_diffs(ptr %cam_li, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr %ray_diff)
  br label %simple_start
simple_start:
  %simple_rd = phi ptr [ null, %simplevol ], [ %ray_diff, %simple_diffs ]
  %simple_L = call <4 x float> @simplevol_li(ptr %sc, %struct.Ray %ray0, ptr %swl_p, ptr %samp, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr %simple_rd, ptr %cam_md, float %diff_scale, ptr %failed)
  ret <4 x float> %simple_L

bounce_loop:
  %live_diff = phi i1 [ %enable_diffs, %entry ], [ %live_diff, %iface_pass ], [ %keep_diff, %diff_next ], [ false, %med_scatter_next ]
  %depth = phi i32 [ 0, %entry ], [ %depth_med_f, %med_scatter_next ], [ %depth, %iface_pass ], [ %depth_surf, %diff_next ]
  %through_interface = phi i32 [ 0, %entry ], [ 0, %med_scatter_next ], [ 1, %iface_pass ], [ 0, %diff_next ]
  %L = phi <4 x float> [ zeroinitializer, %entry ], [ %L_med_sc, %med_scatter_next ], [ %L_after_al, %iface_pass ], [ %L_cur_surf, %diff_next ]
  %beta = phi <4 x float> [ %one4, %entry ], [ %beta_med_sc_f, %med_scatter_next ], [ %beta_post, %iface_pass ], [ %beta_surf, %diff_next ]
  %r_u = phi <4 x float> [ %one4, %entry ], [ %ru_med_sc_f, %med_scatter_next ], [ %ru_post, %iface_pass ], [ %ru_cur_surf, %diff_next ]
  %r_l = phi <4 x float> [ %one4, %entry ], [ %rl_med_sc, %med_scatter_next ], [ %rl_post, %iface_pass ], [ %rl_cur_surf, %diff_next ]
  %eta_sc = phi float [ 1.0, %entry ], [ %eta_sc, %med_scatter_next ], [ %eta_sc, %iface_pass ], [ %eta_sc_surf, %diff_next ]
  %spec_b = phi i32 [ 0, %entry ], [ 0, %med_scatter_next ], [ %spec_b, %iface_pass ], [ %spec_b_cur, %diff_next ]
  %any_ns = phi i32 [ 0, %entry ], [ 1, %med_scatter_next ], [ %any_ns, %iface_pass ], [ %any_ns_cur, %diff_next ]
  %prev_p = phi %struct.Vec3f [ %ro0, %entry ], [ %mpt, %med_scatter_next ], [ %prev_p, %iface_pass ], [ %cur_p_surf, %diff_next ]
  ; The spherical triangle warp always uses the shading normal, even when
  ; the distribution over lights uses the geometric normal.
  %prev_n = phi %struct.Vec3f [ zeroinitializer, %entry ], [ zeroinitializer, %med_scatter_next ], [ %prev_n, %iface_pass ], [ %prev_ls_n, %diff_next ]
  %prev_ns = phi %struct.Vec3f [ zeroinitializer, %entry ], [ zeroinitializer, %med_scatter_next ], [ %prev_ns, %iface_pass ], [ %cur_ns_surf, %diff_next ]
  %ro = phi %struct.Vec3f [ %ro0, %entry ], [ %mpt, %med_scatter_next ], [ %iro, %iface_pass ], [ %nro_surf, %diff_next ]
  %rd = phi %struct.Vec3f [ %rd0, %entry ], [ %wi_med_sc, %med_scatter_next ], [ %rd, %iface_pass ], [ %nrd_surf, %diff_next ]
  %med_id = phi i32 [ %med0, %entry ], [ %med_id, %med_scatter_next ], [ %imed_next, %iface_pass ], [ %nmed_surf, %diff_next ]

  %rd_size = call float @pbrt_medium_direction_size(%struct.Vec3f %rd)
  %rd_bad = fcmp ule float %rd_size, 0.0
  br i1 %rd_bad, label %ret_cur_L, label %trace_ray
ret_cur_L:
  ret <4 x float> %L

trace_ray:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %diff_time)
  %is_hit = icmp ne i32 %hit, 0
  %in_med0 = icmp sge i32 %med_id, 0
  %in_med1 = icmp slt i32 %med_id, %n_media
  %in_med2 = icmp ne ptr %media, null
  %in_med01 = and i1 %in_med0, %in_med1
  %in_med = and i1 %in_med01, %in_med2
  br i1 %in_med, label %sample_med, label %post_med

; --- Participating Medium Null/Delta Tracking ---
sample_med:
  %si_t_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %si_t = load float, ptr %si_t_p, align 4
  %tmax_m0 = select i1 %is_hit, float %si_t, float f0x7F800000
  %mr = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %rd, float %tmax_m0)
  %rd_n = extractvalue { %struct.Vec3f, float } %mr, 0
  %tmax_m = extractvalue { %struct.Vec3f, float } %mr, 1

  %u_h0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_h1 = call float @pbrt_sampler_get_1d(ptr %samp)
  call void @pbrt_seed_medium_rng(ptr %rng, float %u_h0, float %u_h1)
  %u_maj0 = call float @pbrt_sampler_get_1d(ptr %samp)

  %m64 = sext i32 %med_id to i64
  %med_p = getelementptr %struct.PbrtMedium, ptr %media, i64 %m64
  %cached_med_id = load i32, ptr %tile_acc_med, align 4
  %acc_warm = icmp eq i32 %med_id, %cached_med_id
  br i1 %acc_warm, label %m_accs_ready, label %m_init_accs
m_init_accs:
  call void @pbrt_medium_nvdb_accs_init(ptr %med_p, ptr %tile_acc_d, ptr %tile_acc_t)
  store i32 %med_id, ptr %tile_acc_med, align 4
  br label %m_accs_ready
m_accs_ready:
  store <4 x float> %L, ptr %dt_L_a, align 16
  %dt_allow_b = icmp slt i32 %depth, %max_depth
  %dt_allow = zext i1 %dt_allow_b to i32
  store <4 x float> %r_l, ptr %dt_rl_a, align 16
  %dt_rc = call i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr %med_p, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, float %u_maj0, float -1.0, ptr %tile_acc_d, ptr %tile_acc_t, ptr %rng, <4 x float> %lams, i32 %dt_allow, <4 x float> %beta, <4 x float> %r_u, ptr %dt_L_a, ptr %dt_t_a, ptr %dt_rl_a, ptr %dt_g_a)
  %dt_ok = icmp sge i32 %dt_rc, 0
  br i1 %dt_ok, label %m_dt_handled, label %m_gen_init

m_dt_handled:
  %L_dt = load <4 x float>, ptr %dt_L_a, align 16
  %dt_is_abs = icmp eq i32 %dt_rc, 2
  br i1 %dt_is_abs, label %ret_L_dt, label %m_dt_chk_sca

ret_L_dt:
  ret <4 x float> %L_dt

m_dt_chk_sca:
  %dt_is_sca = icmp eq i32 %dt_rc, 1
  br i1 %dt_is_sca, label %m_dt_sca, label %m_dt_unsc

m_dt_sca:
  %dt_hit_md = icmp sge i32 %depth, %max_depth
  %dt_b_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %dt_ru_blk = call i32 @pbrt_spec_is_black(<4 x float> %r_u)
  %dt_dead0 = or i32 %dt_b_blk, %dt_ru_blk
  %dt_dead1 = icmp ne i32 %dt_dead0, 0
  %dt_stop_sca = or i1 %dt_hit_md, %dt_dead1
  br i1 %dt_stop_sca, label %ret_L_dt, label %m_dt_sca_go

m_dt_sca_go:
  %dt_t_v = load float, ptr %dt_t_a, align 4
  %dt_g_v = load float, ptr %dt_g_a, align 4
  %depth_dt = add i32 %depth, 1
  br label %m_sca_nee

m_dt_unsc:
  %rl_dt = load <4 x float>, ptr %dt_rl_a, align 16
  %dt_ub_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %dt_uru_blk = call i32 @pbrt_spec_is_black(<4 x float> %r_u)
  %dt_udead0 = or i32 %dt_ub_blk, %dt_uru_blk
  %dt_udead = icmp ne i32 %dt_udead0, 0
  br i1 %dt_udead, label %ret_L_dt, label %post_med

m_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_p, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, <4 x float> %lams, ptr %iter, ptr %mcache, i32 1)
  br label %m_seg_loop

m_seg_loop:
  %Tm_s = phi <4 x float> [ %one4, %m_gen_init ], [ %Tm_zc, %m_zero_maj_chr ], [ %Tm_end_c, %m_seg_end_chr ]
  %L_ms = phi <4 x float> [ %L, %m_gen_init ], [ %L_ms, %m_zero_maj_chr ], [ %L_in, %m_seg_end_chr ]
  %b_ms = phi <4 x float> [ %beta, %m_gen_init ], [ %b_ms, %m_zero_maj_chr ], [ %b_in, %m_seg_end_chr ]
  %ru_ms = phi <4 x float> [ %r_u, %m_gen_init ], [ %ru_ms, %m_zero_maj_chr ], [ %ru_in, %m_seg_end_chr ]
  %rl_ms = phi <4 x float> [ %r_l, %m_gen_init ], [ %rl_ms, %m_zero_maj_chr ], [ %rl_in, %m_seg_end_chr ]
  %um_s = phi float [ %u_maj0, %m_gen_init ], [ %um_s, %m_zero_maj_chr ], [ %u_maj_n, %m_seg_end_chr ]

  %mseg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %ms_t0 = extractvalue %struct.MajorantSeg %mseg, 0
  %ms_t1 = extractvalue %struct.MajorantSeg %mseg, 1
  %ms_maj = extractvalue %struct.MajorantSeg %mseg, 2
  %ms_v = extractvalue %struct.MajorantSeg %mseg, 3
  %ms_ok = icmp ne i32 %ms_v, 0
  br i1 %ms_ok, label %m_chk_maj, label %m_unsc_chr

m_chk_maj:
  %mm0 = extractelement <4 x float> %ms_maj, i32 0
  %mm_z = fcmp ole float %mm0, 0.0
  br i1 %mm_z, label %m_zero_maj_chr, label %m_seg_prep

m_zero_maj_chr:
  %mdt_z = fsub float %ms_t1, %ms_t0
  %mez = call <4 x float> @safe_exp_neg_dt(<4 x float> %ms_maj, float %mdt_z)
  %Tm_zc = fmul <4 x float> %Tm_s, %mez
  br label %m_seg_loop

m_seg_prep:
  br label %m_in_loop

m_in_loop:
  %mt_cur = phi float [ %ms_t0, %m_seg_prep ], [ %mt_next, %m_null_cont ]
  %Tm_in = phi <4 x float> [ %Tm_s, %m_seg_prep ], [ %one4, %m_null_cont ]
  %L_in = phi <4 x float> [ %L_ms, %m_seg_prep ], [ %L_em, %m_null_cont ]
  %b_in = phi <4 x float> [ %b_ms, %m_seg_prep ], [ %b_null_g, %m_null_cont ]
  %ru_in = phi <4 x float> [ %ru_ms, %m_seg_prep ], [ %ru_null_g, %m_null_cont ]
  %rl_in = phi <4 x float> [ %rl_ms, %m_seg_prep ], [ %rl_null_g, %m_null_cont ]
  %u_in_m = phi float [ %um_s, %m_seg_prep ], [ %u_maj_n, %m_null_cont ]

  %mdt_st = call float @pbrt_sample_exponential(float %u_in_m, float %mm0)
  %mt_next = fadd float %mt_cur, %mdt_st
  %u_maj_n = call float @pbrt_rng_uniform_f32(ptr %rng)
  %m_in = fcmp olt float %mt_next, %ms_t1
  br i1 %m_in, label %m_event, label %m_seg_end_chr

m_event:
  %b_blk = call i32 @pbrt_spec_is_black(<4 x float> %b_in)
  %is_bblk = icmp ne i32 %b_blk, 0
  br i1 %is_bblk, label %ret_L_in, label %m_event_exp

ret_L_in:
  ret <4 x float> %L_in

m_event_exp:
  %mdt_a = fsub float %mt_next, %mt_cur
  %mea = call <4 x float> @safe_exp_neg_dt(<4 x float> %ms_maj, float %mdt_a)
  %Tm_ev = fmul <4 x float> %Tm_in, %mea
  %mp = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med_p, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %mt_next, <4 x float> %lams, ptr %tile_acc_d, ptr %tile_acc_t, ptr %mcache)
  %sa_m = extractvalue %struct.MediumProps %mp, 0
  %ss_m = extractvalue %struct.MediumProps %mp, 1
  %le_m = extractvalue %struct.MediumProps %mp, 2
  %g_m = extractvalue %struct.MediumProps %mp, 3

  ; Volumetric emission contribution
  %d_lt_md = icmp slt i32 %depth, %max_depth
  %le_blk = call i32 @pbrt_spec_is_black(<4 x float> %le_m)
  %has_le = icmp eq i32 %le_blk, 0
  %do_em = and i1 %d_lt_md, %has_le
  br i1 %do_em, label %m_em_gen, label %m_pick_ev

m_em_gen:
  %tm_ev0 = extractelement <4 x float> %Tm_ev, i32 0
  %pdf_em = fmul float %mm0, %tm_ev0
  %pe_ok = fcmp ogt float %pdf_em, 0.0
  br i1 %pe_ok, label %m_em_calc, label %m_pick_ev
m_em_calc:
  %vpe = call <4 x float> @splat4(float %pdf_em)
  %bp0 = fmul <4 x float> %b_in, %Tm_ev
  %bp = fdiv <4 x float> %bp0, %vpe
  %re0 = fmul <4 x float> %ru_in, %ms_maj
  %re1 = fmul <4 x float> %re0, %Tm_ev
  %re = fdiv <4 x float> %re1, %vpe
  %re_avg = call float @pbrt_spec_avg(<4 x float> %re)
  %re_ok = fcmp ogt float %re_avg, 0.0
  br i1 %re_ok, label %m_em_store, label %m_pick_ev
m_em_store:
  %vre = call <4 x float> @splat4(float %re_avg)
  %em0 = fmul <4 x float> %bp, %sa_m
  %em1 = fmul <4 x float> %em0, %le_m
  %em2 = fdiv <4 x float> %em1, %vre
  %L_em_v = fadd <4 x float> %L_in, %em2
  br label %m_pick_ev

m_pick_ev:
  %L_em = phi <4 x float> [ %L_in, %m_event_exp ], [ %L_in, %m_em_gen ], [ %L_in, %m_em_calc ], [ %L_em_v, %m_em_store ]
  %sa0 = extractelement <4 x float> %sa_m, i32 0
  %ss0 = extractelement <4 x float> %ss_m, i32 0
  %um_ev = call float @pbrt_rng_uniform_f32(ptr %rng)
  %event = call i32 @pbrt_medium_event_mode(float %sa0, float %ss0, float %mm0, float %um_ev)
  %is_abs = icmp eq i32 %event, 0
  br i1 %is_abs, label %ret_L_em, label %m_chk_sca

ret_L_em:
  ret <4 x float> %L_em

m_chk_sca:
  %is_sca = icmp eq i32 %event, 1
  br i1 %is_sca, label %m_do_sca, label %m_do_null

m_do_sca:
  %hit_md_m = icmp sge i32 %depth, %max_depth
  br i1 %hit_md_m, label %ret_L_em, label %m_sca_gen
m_sca_gen:
  %depth_med = add i32 %depth, 1
  %tm_s0 = extractelement <4 x float> %Tm_ev, i32 0
  %pdf_sc = fmul float %tm_s0, %ss0
  %ps_ok = fcmp ogt float %pdf_sc, 0.0
  br i1 %ps_ok, label %m_sca_gen_ok, label %ret_L_em
m_sca_gen_ok:
  %vpsc = call <4 x float> @splat4(float %pdf_sc)
  %tm_ss = fmul <4 x float> %Tm_ev, %ss_m
  %sc_rat = fdiv <4 x float> %tm_ss, %vpsc
  %beta_med_sc = fmul <4 x float> %b_in, %sc_rat
  %ru_med_sc = fmul <4 x float> %ru_in, %sc_rat
  %bs_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta_med_sc)
  %rs_blk = call i32 @pbrt_spec_is_black(<4 x float> %ru_med_sc)
  %ms_dead0 = or i32 %bs_blk, %rs_blk
  %ms_dead = icmp ne i32 %ms_dead0, 0
  br i1 %ms_dead, label %ret_L_em, label %m_sca_nee

m_sca_nee:
  %mt_sca = phi float [ %mt_next, %m_sca_gen_ok ], [ %dt_t_v, %m_dt_sca_go ]
  %g_sca = phi float [ %g_m, %m_sca_gen_ok ], [ %dt_g_v, %m_dt_sca_go ]
  %L_sca_in = phi <4 x float> [ %L_em, %m_sca_gen_ok ], [ %L_dt, %m_dt_sca_go ]
  %beta_med_sc_f = phi <4 x float> [ %beta_med_sc, %m_sca_gen_ok ], [ %beta, %m_dt_sca_go ]
  %ru_med_sc_f = phi <4 x float> [ %ru_med_sc, %m_sca_gen_ok ], [ %r_u, %m_dt_sca_go ]
  %depth_med_f = phi i32 [ %depth_med, %m_sca_gen_ok ], [ %depth_dt, %m_dt_sca_go ]
  %mpt = call %struct.Vec3f @pbrt_ray_at(%struct.Vec3f %ro, %struct.Vec3f %rd_n, float %mt_sca)
  ; SampleT_maj normalizes a copy for distance, but its callback sees -ray.d.
  %wo_m = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %Ld_med = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr null, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %mpt, %struct.Vec3f %wo_m, i32 %med_id, float %g_sca, <4 x float> %lams, ptr %samp, <4 x float> %beta_med_sc_f, <4 x float> %ru_med_sc_f, i32 %has_iface, i32 0, i32 0, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr null, float %diff_time)
  %L_med_sc = fadd <4 x float> %L_sca_in, %Ld_med
  %u_ph = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %pdf_ph = call float @pbrt_hg_sample(%struct.Vec3f %wo_m, float %g_sca, %struct.Vec2f %u_ph, ptr %wi_ph_a)
  %ph_ok = fcmp ogt float %pdf_ph, 0.0
  br i1 %ph_ok, label %med_scatter_next, label %ret_L_med_sc
ret_L_med_sc:
  ret <4 x float> %L_med_sc
med_scatter_next:
  %wi_med_sc = load %struct.Vec3f, ptr %wi_ph_a, align 4
  %phase_density = call <4 x float> @splat4(float %pdf_ph)
  %rl_med_sc = fdiv <4 x float> %ru_med_sc_f, %phase_density
  br label %bounce_loop

m_do_null:
  %st_n = fsub <4 x float> %ms_maj, %sa_m
  %sn_m0 = fsub <4 x float> %st_n, %ss_m
  %sn_m = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn_m0)
  %tm_n0 = extractelement <4 x float> %Tm_ev, i32 0
  %sn0 = extractelement <4 x float> %sn_m, i32 0
  %pdf_nl = fmul float %tm_n0, %sn0
  %pn_ok = fcmp ogt float %pdf_nl, 0.0
  br i1 %pn_ok, label %m_null_gen_upd, label %ret_L_em
m_null_gen_upd:
  %vpnl = call <4 x float> @splat4(float %pdf_nl)
  %tm_sn_m = fmul <4 x float> %Tm_ev, %sn_m
  %tm_mj_m = fmul <4 x float> %Tm_ev, %ms_maj
  %r_sn_m = fdiv <4 x float> %tm_sn_m, %vpnl
  %r_mj_m = fdiv <4 x float> %tm_mj_m, %vpnl
  %b_null_g = fmul <4 x float> %b_in, %r_sn_m
  %ru_null_g = fmul <4 x float> %ru_in, %r_sn_m
  %rl_null_g = fmul <4 x float> %rl_in, %r_mj_m
  %bn_blk = call i32 @pbrt_spec_is_black(<4 x float> %b_null_g)
  %rn_blk = call i32 @pbrt_spec_is_black(<4 x float> %ru_null_g)
  %nl_dead0 = or i32 %bn_blk, %rn_blk
  %nl_dead = icmp ne i32 %nl_dead0, 0
  br i1 %nl_dead, label %ret_L_em, label %m_null_cont
m_null_cont:
  br label %m_in_loop

m_seg_end_chr:
  %mdt_e = fsub float %ms_t1, %mt_cur
  %mee = call <4 x float> @safe_exp_neg_dt(<4 x float> %ms_maj, float %mdt_e)
  %Tm_end_c = fmul <4 x float> %Tm_in, %mee
  br label %m_seg_loop

m_unsc_chr:
  %tm_u0 = extractelement <4 x float> %Tm_s, i32 0
  %tm_uz = fcmp ule float %tm_u0, 0.0
  br i1 %tm_uz, label %ret_L_ms, label %m_unsc_div
ret_L_ms:
  ret <4 x float> %L_ms
m_unsc_div:
  %vtmu0 = call <4 x float> @splat4(float %tm_u0)
  %unsc_rat = fdiv <4 x float> %Tm_s, %vtmu0
  %b_unsc = fmul <4 x float> %b_ms, %unsc_rat
  %ru_unsc = fmul <4 x float> %ru_ms, %unsc_rat
  %rl_unsc = fmul <4 x float> %rl_ms, %unsc_rat
  %bu_blk = call i32 @pbrt_spec_is_black(<4 x float> %b_unsc)
  %ruu_blk = call i32 @pbrt_spec_is_black(<4 x float> %ru_unsc)
  %unsc_dead0 = or i32 %bu_blk, %ruu_blk
  %unsc_dead = icmp ne i32 %unsc_dead0, 0
  br i1 %unsc_dead, label %ret_L_ms, label %post_med

; --- Unscattered Ray: Miss (Infinite Lights) or Surface Hit ---
post_med:
  %L_post = phi <4 x float> [ %L, %trace_ray ], [ %L_ms, %m_unsc_div ], [ %L_dt, %m_dt_unsc ]
  %beta_post = phi <4 x float> [ %beta, %trace_ray ], [ %b_unsc, %m_unsc_div ], [ %beta, %m_dt_unsc ]
  %ru_post = phi <4 x float> [ %r_u, %trace_ray ], [ %ru_unsc, %m_unsc_div ], [ %r_u, %m_dt_unsc ]
  %rl_post = phi <4 x float> [ %r_l, %trace_ray ], [ %rl_unsc, %m_unsc_div ], [ %rl_dt, %m_dt_unsc ]
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %has_inf0 = icmp sgt i32 %n_inf, 0
  %has_inf1 = icmp ne ptr %inf_ids, null
  %has_inf2 = icmp ne ptr %lights, null
  %has_inf01 = and i1 %has_inf0, %has_inf1
  %has_inf = and i1 %has_inf01, %has_inf2
  br i1 %has_inf, label %inf_loop, label %ret_miss_none
ret_miss_none:
  ret <4 x float> %L_post

inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ %L_post, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %ret_miss, label %inf_step
inf_step:
  %ii64 = sext i32 %ii to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ge0 = icmp sge i32 %ilid, 0
  %il_lt = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ge0, %il_lt
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %ilid64 = sext i32 %ilid to i64
  %ilt = getelementptr %struct.PbrtLight, ptr %lights, i64 %ilid64
  %Le_inf = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %iblk = call i32 @pbrt_spec_is_black(<4 x float> %Le_inf)
  %is_iblk = icmp ne i32 %iblk, 0
  br i1 %is_iblk, label %inf_next, label %inf_w
inf_w:
  %d0_i = icmp eq i32 %depth, 0
  %sp_i = icmp ne i32 %spec_b, 0
  %no_mis_i = or i1 %d0_i, %sp_i
  br i1 %no_mis_i, label %inf_nomis, label %inf_mis
inf_nomis:
  %den_inm = call float @pbrt_spec_avg(<4 x float> %ru_post)
  br label %inf_add
inf_mis:
  %pl_i = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %ilid)
  %lpdf_i = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1, %struct.Vec2f zeroinitializer)
  %pdfl_i = fmul float %pl_i, %lpdf_i
  %vpli = call <4 x float> @splat4(float %pdfl_i)
  %rli = fmul <4 x float> %rl_post, %vpli
  %rsum_i = fadd <4 x float> %ru_post, %rli
  %den_im = call float @pbrt_spec_avg(<4 x float> %rsum_i)
  br label %inf_add
inf_add:
  %den_i = phi float [ %den_inm, %inf_nomis ], [ %den_im, %inf_mis ]
  %ok_di = fcmp ogt float %den_i, 0.0
  br i1 %ok_di, label %inf_acc, label %inf_next
inf_acc:
  %vdi = call <4 x float> @splat4(float %den_i)
  %ci0 = fmul <4 x float> %beta_post, %Le_inf
  %ci = fdiv <4 x float> %ci0, %vdi
  %L_ia = fadd <4 x float> %L_inf, %ci
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf, %inf_eval ], [ %L_inf, %inf_add ], [ %L_ia, %inf_acc ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop
ret_miss:
  ret <4 x float> %L_inf

; --- Surface Hit ---
on_hit:
  call void @pbrt_si_inherit_medium(ptr %si, i32 %med_id)
  br label %on_hit_go
on_hit_go:
  %si_p_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %si_wo_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  %si_p = load %struct.Vec3f, ptr %si_p_ptr, align 4
  %si_wo = load %struct.Vec3f, ptr %si_wo_ptr, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_ptr, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_ptr, align 4
  %mat_id0 = load i32, ptr %si_mat_ptr, align 4
  %al_id = load i32, ptr %si_al_ptr, align 4
  %si_tri = load i32, ptr %si_tri_ptr, align 4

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
  %is_ablk = icmp ne i32 %ablk, 0
  br i1 %is_ablk, label %after_al, label %al_w
al_w:
  %d0_a = icmp eq i32 %depth, 0
  %sp_a = icmp ne i32 %spec_b, 0
  %no_mis_a = or i1 %d0_a, %sp_a
  br i1 %no_mis_a, label %al_nomis, label %al_mis
al_nomis:
  %den_anm = call float @pbrt_spec_avg(<4 x float> %ru_post)
  br label %al_add
al_mis:
  %pl_a = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %al_id)
  %light_meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %light_meshes = load ptr, ptr %light_meshes_p, align 8
  %lpdf_a = call float @pbrt_path_area_pdf(ptr %alt, ptr %light_meshes, i32 %si_tri, %struct.Vec3f %prev_p, %struct.Vec3f %prev_ns, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, %struct.Vec2f %si_uv)
  %pdfl_a = fmul float %pl_a, %lpdf_a
  %vpla = call <4 x float> @splat4(float %pdfl_a)
  %rla = fmul <4 x float> %rl_post, %vpla
  %rsum_a = fadd <4 x float> %ru_post, %rla
  %den_am = call float @pbrt_spec_avg(<4 x float> %rsum_a)
  br label %al_add
al_add:
  %den_a = phi float [ %den_anm, %al_nomis ], [ %den_am, %al_mis ]
  %ok_da = fcmp ogt float %den_a, 0.0
  br i1 %ok_da, label %al_acc, label %after_al
al_acc:
  %vda = call <4 x float> @splat4(float %den_a)
  %ca0 = fmul <4 x float> %beta_post, %Le_al
  %ca = fdiv <4 x float> %ca0, %vda
  %L_al = fadd <4 x float> %L_post, %ca
  br label %after_al

after_al:
  %L_after_al = phi <4 x float> [ %L_post, %on_hit_go ], [ %L_post, %eval_al ], [ %L_post, %al_add ], [ %L_al, %al_acc ]

  ; Generate on the first surface hit (including a null interface), not
  ; at every bounce or only at the first *textured* material.
  %first_step = or i32 %depth, %through_interface
  %camera_hit = icmp eq i32 %first_step, 0
  %init_diff = and i1 %live_diff, %camera_hit
  br i1 %init_diff, label %camera_diffs, label %check_material
camera_diffs:
  call void @pbrt_camera_ray_diffs(ptr %cam_li, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr %ray_diff)
  br label %check_material
check_material:
  ; Interface material (kind == 6 or out-of-range mat_id): medium boundary pass-through!
  %mat_ok0 = icmp ne ptr %mats, null
  %mat_ok1 = icmp sge i32 %mat_id0, 0
  %mat_ok2 = icmp slt i32 %mat_id0, %n_mats
  %mat_ok01 = and i1 %mat_ok0, %mat_ok1
  %mat_ok = and i1 %mat_ok01, %mat_ok2
  br i1 %mat_ok, label %chk_mat_iface, label %iface_diffs
chk_mat_iface:
  %m64_chk0 = sext i32 %mat_id0 to i64
  %mp_chk0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_chk0
  %mk_chk0 = load i32, ptr %mp_chk0, align 4
  %is_mix = icmp eq i32 %mk_chk0, 9
  %is_mix_e = call i1 @llvm.expect.i1(i1 %is_mix, i1 false)
  br i1 %is_mix_e, label %resolve_mix, label %after_mix
resolve_mix:
  %diff_in = select i1 %live_diff, ptr %ray_diff, ptr null
  %mix_uv = call { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si, ptr %diff_in, ptr %cam_li, ptr %cam_md, float %diff_scale, float %diff_time)
  %mat_id_rm = load i32, ptr %si_mat_ptr, align 4
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %iface_diffs
resolve_mix_ok:
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mixed = phi { %struct.TextureDiffs, i1 } [ zeroinitializer, %chk_mat_iface ], [ %mix_uv, %resolve_mix_ok ]
  %mat_id = phi i32 [ %mat_id0, %chk_mat_iface ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp_chk = phi ptr [ %mp_chk0, %chk_mat_iface ], [ %mp_rm, %resolve_mix_ok ]
  %mk_chk = phi i32 [ %mk_chk0, %chk_mat_iface ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk_chk, 6
  br i1 %is_iface, label %iface_diffs, label %chk_depth
iface_diffs:
  br i1 %live_diff, label %skip_diffs, label %iface_pass
skip_diffs:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %imed_next = extractvalue %struct.Ray %iray, 3
  br label %bounce_loop

chk_depth:
  %hit_max = icmp sge i32 %depth, %max_depth
  %vis_first = icmp eq i32 %depth, 0
  %capture = and i1 %vis_active, %vis_first
  %skip = xor i1 %capture, true
  %stop = and i1 %hit_max, %skip
  br i1 %stop, label %ret_al_done, label %do_nee
ret_al_done:
  ret <4 x float> %L_after_al

do_nee:
  ; Dispersive dielectric eta -> TerminateSecondary() on swl_p (zero overhead when non-dispersive)
  %f12_mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 12
  %f12_mv = load i32, ptr %f12_mp, align 4
  %has_sp_e0 = and i32 %f12_mv, 65280
  %has_sp_e = icmp ne i32 %has_sp_e0, 0
  %has_sp_ex = call i1 @llvm.expect.i1(i1 %has_sp_e, i1 false)
  br i1 %has_sp_ex, label %term_sec, label %after_term_sec
term_sec:
  call void @pbrt_swl_terminate_secondary_ptr(ptr %swl_p)
  br label %after_term_sec
after_term_sec:
  %do_reg = and i32 %use_reg_cfg, %any_ns
  ; Only textured materials need the approximate footprint after the chain ends.
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %bm_bits = and i32 %f17, -16
  %has_bm = icmp ne i32 %bm_bits, 0
  br i1 %is_mix_e, label %reuse_mix, label %regular_material
reuse_mix:
  %mixed_uv = extractvalue { %struct.TextureDiffs, i1 } %mixed, 0
  %mixed_carry = extractvalue { %struct.TextureDiffs, i1 } %mixed, 1
  br label %after_uvd
regular_material:
  %t0_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 1
  %t1_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 2
  %t2_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 3
  %t0_v = load i32, ptr %t0_p, align 4
  %t1_v = load i32, ptr %t1_p, align 4
  %t2_v = load i32, ptr %t2_p, align 4
  %ht0 = icmp sge i32 %t0_v, 0
  %ht1 = icmp sge i32 %t1_v, 0
  %is_cd_t = icmp eq i32 %mk_chk, 4
  %ht2_v = icmp sge i32 %t2_v, 0
  %ht2 = and i1 %is_cd_t, %ht2_v
  %ht01 = or i1 %ht0, %ht1
  %ht012 = or i1 %ht01, %ht2
  %layer_flags_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 25
  %layer_flags = load i32, ptr %layer_flags_p, align 4
  %ht_layer = icmp ne i32 %layer_flags, 0
  %ht_all = or i1 %ht012, %ht_layer
  %has_tex = or i1 %ht_all, %has_bm
  br i1 %live_diff, label %project_diffs, label %uvd_approx
project_diffs:
  %projected = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %ray_diff)
  %uvd_p = extractvalue { %struct.TextureDiffs, i1 } %projected, 0
  %proj_ok = extractvalue { %struct.TextureDiffs, i1 } %projected, 1
  br i1 %proj_ok, label %after_uvd, label %uvd_approx
uvd_approx:
  %has_md = icmp ne ptr %cam_md, null
  %want_uvd = and i1 %has_tex, %has_diffs_cfg
  %approx = and i1 %want_uvd, %has_md
  %no_filter = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f %si_n, 3
  br i1 %approx, label %uvd_approx_go, label %after_uvd
uvd_approx_go:
  %uvd_a = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam_li, ptr %cam_md, float %diff_scale, ptr %si, float %diff_time)
  br label %after_uvd
after_uvd:
  %uv_diffs = phi %struct.TextureDiffs [ %mixed_uv, %reuse_mix ], [ %uvd_p, %project_diffs ], [ %no_filter, %uvd_approx ], [ %uvd_a, %uvd_approx_go ]
  %can_carry = phi i1 [ %mixed_carry, %reuse_mix ], [ true, %project_diffs ], [ false, %uvd_approx ], [ false, %uvd_approx_go ]
  %has_bm_e = call i1 @llvm.expect.i1(i1 %has_bm, i1 false)
  br i1 %has_bm_e, label %do_bump, label %after_bump
do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs)
  br label %after_bump
after_bump:
  br i1 %force_diffuse, label %replace_bsdf, label %use_bsdf
replace_bsdf:
  call void @pbrt_prepare_diffuse(ptr %replacement, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uv_diffs, <4 x float> %lams, ptr %samp)
  br label %use_bsdf
use_bsdf:
  %active_mats = phi ptr [ %mats, %after_bump ], [ %replacement, %replace_bsdf ]
  %active_mat_id = phi i32 [ %mat_id, %after_bump ], [ 0, %replace_bsdf ]
  %active_mp_chk = phi ptr [ %mp_chk, %after_bump ], [ %replacement, %replace_bsdf ]
  %active_mk_chk = phi i32 [ %mk_chk, %after_bump ], [ 0, %replace_bsdf ]
  %si_ns_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dpdu_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %si_ns_ptr, align 4
  %si_dpdu = load %struct.Vec3f, ptr %si_dpdu_ptr, align 4
  br i1 %capture, label %record_visible, label %shade_surface
record_visible:
  %approx_vis = icmp ne ptr %cam_md, null
  %no_projection = xor i1 %can_carry, true
  %fallback = and i1 %no_projection, %approx_vis
  br i1 %fallback, label %approx_position, label %save_visible
approx_position:
  call void @pbrt_si_position_diffs(ptr %cam_li, ptr %cam_md, float %diff_scale, ptr %si, ptr %ray_diff, float %diff_time)
  br label %save_visible
save_visible:
  %have_dp = or i1 %can_carry, %fallback
  %vis_film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_visible_capture(ptr %visible, ptr %vis_film, ptr %cam_li, ptr %si, ptr %ray_diff, i1 %have_dp, ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.TextureDiffs %uv_diffs, <4 x float> %lams, float %diff_time)
  br i1 %hit_max, label %ret_al_done, label %shade_surface
shade_surface:
  %depth_surf = add nuw nsw i32 %depth, 1
  %has_lights0 = icmp sgt i32 %n_lights, 0
  %has_lights1 = icmp ne ptr %lights, null
  %has_lights = and i1 %has_lights0, %has_lights1
  %is_sss = icmp eq i32 %active_mk_chk, 10
  %is_sss_e = call i1 @llvm.expect.i1(i1 %is_sss, i1 false)
  br i1 %is_sss_e, label %chk_delta_sss, label %chk_delta_std
chk_delta_sss:
  %id_sss = call i32 @pbrt_dielectric_is_smooth_reg(ptr %active_mp_chk, i32 %do_reg)
  br label %after_delta_chk
chk_delta_std:
  %id_std = call i32 @pbrt_mat_is_pure_delta_at(ptr %active_mats, i32 %n_mats, i32 %active_mat_id, i32 %do_reg, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, <4 x float> %lams)
  br label %after_delta_chk
after_delta_chk:
  %is_delta_i = phi i32 [ %id_sss, %chk_delta_sss ], [ %id_std, %chk_delta_std ]
  %not_delta = icmp eq i32 %is_delta_i, 0
  %run_nee = and i1 %has_lights, %not_delta
  ; LL3: Prepare BSDF shading state once per surface hit when reused across NEE/sample/MIS PDF
  %is_cd_p = icmp eq i32 %active_mk_chk, 4
  %is_cc_p = icmp eq i32 %active_mk_chk, 5
  %is_coat_p = or i1 %is_cd_p, %is_cc_p
  %want_prep0 = or i1 %run_nee, %is_coat_p
  %not_sss_p = xor i1 %is_sss, true
  %try_prep = and i1 %want_prep0, %not_sss_p
  br i1 %try_prep, label %do_prep_bsdf, label %after_prep_bsdf
do_prep_bsdf:
  %prep_ok_i = call i32 @pbrt_bsdf_prepare(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, <4 x float> %lams, i32 %do_reg, ptr %prep_bsdf)
  %prep_ok = icmp ne i32 %prep_ok_i, 0
  br label %after_prep_bsdf
after_prep_bsdf:
  %is_prep = phi i1 [ false, %after_delta_chk ], [ %prep_ok, %do_prep_bsdf ]
  %prep_arg = select i1 %is_prep, ptr %prep_bsdf, ptr null
  br i1 %run_nee, label %call_nee, label %after_nee
call_nee:
  %nee_mode = zext i1 %is_sss to i32
  %Ld_s = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr %si, %struct.TextureDiffs %uv_diffs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 -1, float 0.0, <4 x float> %lams, ptr %samp, <4 x float> %beta_post, <4 x float> %ru_post, i32 %has_iface, i32 %nee_mode, i32 %do_reg, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr %prep_arg, float %diff_time)
  %L_nee = fadd <4 x float> %L_after_al, %Ld_s
  br label %after_nee
after_nee:
  %L_after_nee = phi <4 x float> [ %L_after_al, %after_prep_bsdf ], [ %L_nee, %call_nee ]

  ; Sample BSDF
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br i1 %is_sss, label %bs_samp_sss, label %bs_samp_std
bs_samp_sss:
  %bs_s = call %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr %active_mp_chk, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, i32 0, float %lam0, i32 %do_reg)
  br label %bs_samp_done
bs_samp_std:
  br i1 %is_prep, label %bs_samp_prep, label %bs_samp_unprep
bs_samp_prep:
  %bs_p = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  br label %bs_samp_done
bs_samp_unprep:
  %bs_d = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0, i32 %do_reg)
  br label %bs_samp_done
bs_samp_done:
  %bs = phi %struct.BSDFSample [ %bs_s, %bs_samp_sss ], [ %bs_p, %bs_samp_prep ], [ %bs_d, %bs_samp_unprep ]
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %bs_eta = extractvalue %struct.BSDFSample %bs, 4

  %fl_ok = icmp ne i32 %bs_fl, 0
  %pdf_ok = fcmp ogt float %bs_pdf, 0.0
  %bblk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %not_bblk = icmp eq i32 %bblk, 0
  %bs_ok0 = and i1 %fl_ok, %pdf_ok
  %bs_ok = and i1 %bs_ok0, %not_bblk
  br i1 %bs_ok, label %upd_surf, label %ret_done_entry

upd_surf:
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  ; v4: beta *= (f * AbsDot(wi, ns)) / pdf, before roulette.
  %cos4_b = call <4 x float> @splat4(float %cos_b)
  %pdf4_b = call <4 x float> @splat4(float %bs_pdf)
  %fc_b = fmul <4 x float> %bs_f, %cos4_b
  %throughput_b = fdiv <4 x float> %fc_b, %pdf4_b
  %beta_up = fmul <4 x float> %beta_post, %throughput_b

  %sp_bit = and i32 %bs_fl, 4
  %is_sp = icmp ne i32 %sp_bit, 0
  %spec_b_surf = zext i1 %is_sp to i32
  %not_sp_s = xor i1 %is_sp, true
  %not_sp_si = zext i1 %not_sp_s to i32
  %any_ns_surf = or i32 %any_ns, %not_sp_si
  br i1 %is_sp, label %after_rl, label %chk_prop

chk_prop:
  %prop_bit = and i32 %bs_fl, 8
  %is_prop = icmp ne i32 %prop_bit, 0
  %is_prop_e = call i1 @llvm.expect.i1(i1 %is_prop, i1 false)
  br i1 %is_prop_e, label %recomp_pdf, label %calc_rl
recomp_pdf:
  br i1 %is_prep, label %recomp_pdf_prep, label %recomp_pdf_unprep
recomp_pdf_prep:
  %pdf_mis_pp = call float @pbrt_bsdf_prepared_pdf(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %bs_wi, <4 x float> %lams)
  br label %calc_rl
recomp_pdf_unprep:
  %pdf_mis_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %do_reg)
  br label %calc_rl
calc_rl:
  %mis_pdf0 = phi float [ %bs_pdf, %chk_prop ], [ %pdf_mis_pp, %recomp_pdf_prep ], [ %pdf_mis_p, %recomp_pdf_unprep ]
  %mp_pos = fcmp ogt float %mis_pdf0, 0.0
  %mis_pdf = select i1 %mp_pos, float %mis_pdf0, float %bs_pdf
  %vmis = call <4 x float> @splat4(float %mis_pdf)
  %rl_nonspec = fdiv <4 x float> %ru_post, %vmis
  br label %after_rl

after_rl:
  %rl_surf = phi <4 x float> [ %ru_post, %upd_surf ], [ %rl_nonspec, %calc_rl ]

  %tr_bit = and i32 %bs_fl, 2
  %is_tr = icmp ne i32 %tr_bit, 0
  %eta2 = fmul float %bs_eta, %bs_eta
  %es_tr = fmul float %eta_sc, %eta2
  %eta_sc_surf = select i1 %is_tr, float %es_tr, float %eta_sc

  %do_sss = and i1 %is_sss, %is_tr
  %do_sss_e = call i1 @llvm.expect.i1(i1 %do_sss, i1 false)
  br i1 %do_sss_e, label %sss_call, label %pre_rr

; --- Cold Outlined Subsurface BSSRDF Probe Call ---
sss_call:
  call void @volpath_sss_step(ptr %sc, ptr %active_mp_chk, i32 %active_mat_id, ptr %si, %struct.TextureDiffs %uv_diffs, i32 %med_id, <4 x float> %lams, ptr %samp, i32 %has_iface, <4 x float> %L_after_nee, <4 x float> %beta_up, <4 x float> %ru_post, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr %sss_out, float %diff_time)
  %so0 = getelementptr inbounds %struct.VolpathSssOut, ptr %sss_out, i64 0, i32 0
  %so5 = getelementptr inbounds %struct.VolpathSssOut, ptr %sss_out, i64 0, i32 5
  %L_after_sss_nee = load <4 x float>, ptr %so0, align 16
  %sss_ok_i = load i32, ptr %so5, align 4
  %sss_ok = icmp ne i32 %sss_ok_i, 0
  br i1 %sss_ok, label %sss_cont, label %ret_done_sss

sss_cont:
  %so1 = getelementptr inbounds %struct.VolpathSssOut, ptr %sss_out, i64 0, i32 1
  %so2 = getelementptr inbounds %struct.VolpathSssOut, ptr %sss_out, i64 0, i32 2
  %so3 = getelementptr inbounds %struct.VolpathSssOut, ptr %sss_out, i64 0, i32 3
  %so4 = getelementptr inbounds %struct.VolpathSssOut, ptr %sss_out, i64 0, i32 4
  %beta_sw = load <4 x float>, ptr %so1, align 16
  %ru_sss = load <4 x float>, ptr %so2, align 16
  %rl_sw = load <4 x float>, ptr %so3, align 16
  %sw_wi = load %struct.Vec3f, ptr %so4, align 4
  %pi_p = load %struct.Vec3f, ptr %si_p_ptr, align 4
  %pi_ns = load %struct.Vec3f, ptr %si_ns_ptr, align 4
  %pi_ng = load %struct.Vec3f, ptr %si_n_ptr, align 4
  br label %pre_rr

pre_rr:
  %cur_p_surf = phi %struct.Vec3f [ %si_p, %after_rl ], [ %pi_p, %sss_cont ]
  %cur_ng_surf = phi %struct.Vec3f [ %si_n, %after_rl ], [ %pi_ng, %sss_cont ]
  %cur_ns_surf = phi %struct.Vec3f [ %si_ns, %after_rl ], [ %pi_ns, %sss_cont ]
  %cur_wi_surf = phi %struct.Vec3f [ %bs_wi, %after_rl ], [ %sw_wi, %sss_cont ]
  %L_cur_surf = phi <4 x float> [ %L_after_nee, %after_rl ], [ %L_after_sss_nee, %sss_cont ]
  %beta_cur_surf = phi <4 x float> [ %beta_up, %after_rl ], [ %beta_sw, %sss_cont ]
  %ru_cur_surf = phi <4 x float> [ %ru_post, %after_rl ], [ %ru_sss, %sss_cont ]
  %rl_cur_surf = phi <4 x float> [ %rl_surf, %after_rl ], [ %rl_sw, %sss_cont ]
  %spec_b_cur = phi i32 [ %spec_b_surf, %after_rl ], [ 0, %sss_cont ]
  %any_ns_cur = phi i32 [ %any_ns_surf, %after_rl ], [ 1, %sss_cont ]

  %prev_ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %lsamp, %struct.Vec3f %cur_ng_surf, %struct.Vec3f %cur_ns_surf)
  ; Russian roulette: rrBeta = beta * etaScale / r_u.Average()
  ; Unlike Path, CPU VolPath reserves one dimension after every surviving
  ; surface sample, even at depth one or when roulette is inactive.
  %u_rr_s = call float @pbrt_sampler_get_1d(ptr %samp)
  %gt_d1 = icmp sgt i32 %depth_surf, 1
  %beta_surf = call <4 x float> @pbrt_volume_survive_roulette(<4 x float> %beta_cur_surf, <4 x float> %ru_cur_surf, float %eta_sc_surf, i1 %gt_d1, float %u_rr_s)
  %black = call i32 @pbrt_spec_is_black(<4 x float> %beta_surf)
  %dead = icmp ne i32 %black, 0
  br i1 %dead, label %ret_done_rr, label %spawn_surf
spawn_surf:
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %cur_wi_surf)
  %nro_surf = extractvalue %struct.Ray %nray, 0
  %nrd_surf = extractvalue %struct.Ray %nray, 1
  %nmed_surf = extractvalue %struct.Ray %nray, 3
  ; Only a specular surface sample can continue the camera differential.
  ; spec_b_cur also excludes paths resampled by the BSSRDF.
  %delta_bounce = icmp ne i32 %spec_b_cur, 0
  %propagate = and i1 %can_carry, %delta_bounce
  br i1 %propagate, label %spawn_diffs, label %diff_next
spawn_diffs:
  %uv_for_spec = extractvalue %struct.TextureDiffs %uv_diffs, 0
  %spawned = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %ray_diff, <4 x float> %uv_for_spec, %struct.Vec3f %bs_wi, i32 %bs_fl, float %bs_eta)
  br label %diff_next
diff_next:
  %keep_diff = phi i1 [ false, %spawn_surf ], [ %spawned, %spawn_diffs ]
  br label %bounce_loop

ret_done_entry:
  ret <4 x float> %L_after_nee
ret_done_sss:
  ret <4 x float> %L_after_sss_nee
ret_done_rr:
  ret <4 x float> %L_cur_surf
}

define dso_local <4 x float> @pbrt_volpath_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %swl_a = alloca %struct.SampledWavelengths, align 16
  %acc_d = alloca %struct.PbrtNanoVDBAccessor, align 8
  %acc_t = alloca %struct.PbrtNanoVDBAccessor, align 8
  %acc_med = alloca i32, align 4
  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  store i32 -1, ptr %acc_med, align 4
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %failed = alloca i32, align 4
  store i32 0, ptr %failed, align 4
  %r = call <4 x float> @volpath_li_ex(ptr %sc, %struct.Ray %ray0, ptr %swl_a, ptr %samp, i32 %hi, ptr %acc_d, ptr %acc_t, ptr %acc_med, %struct.Vec2f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.0, float 0.0, ptr null, ptr null, ptr %failed)
  ret <4 x float> %r
}

; ============================================================================
; Parallel Tile Render Loop: @pbrt_render_volpath
; ============================================================================

define internal void @volpath_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %vis_storage = alloca %struct.Visible, align 16
  %swl_a = alloca %struct.SampledWavelengths, align 16
  %w_cam_a = alloca float, align 4
  %stk_acc_d = alloca %struct.PbrtNanoVDBAccessor, align 8
  %stk_acc_t = alloca %struct.PbrtNanoVDBAccessor, align 8
  %stk_acc_med = alloca i32, align 4

  %sc_p = getelementptr inbounds %struct.VolpathRenderCtx, ptr %vctx, i64 0, i32 0
  %hi_p = getelementptr inbounds %struct.VolpathRenderCtx, ptr %vctx, i64 0, i32 1
  %ds_p = getelementptr inbounds %struct.VolpathRenderCtx, ptr %vctx, i64 0, i32 2
  %cam_md = getelementptr inbounds %struct.VolpathRenderCtx, ptr %vctx, i64 0, i32 3
  %wa_p = getelementptr inbounds %struct.VolpathRenderCtx, ptr %vctx, i64 0, i32 4
  %sc = load ptr, ptr %sc_p, align 8
  %has_iface = load i32, ptr %hi_p, align 4
  %diff_scale = load float, ptr %ds_p, align 4
  %wa_base = load ptr, ptr %wa_p, align 8
  %failed = getelementptr inbounds %struct.VolpathRenderCtx, ptr %vctx, i64 0, i32 5
  %integrator_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %integrator = load i32, ptr %integrator_p, align 4
  %simple = icmp eq i32 %integrator, 3

  %has_wa = icmp ne ptr %wa_base, null
  %tid_ok = icmp ult i32 %tid, 128
  %use_wa = and i1 %has_wa, %tid_ok
  br i1 %use_wa, label %use_worker_acc, label %use_stk_acc

use_worker_acc:
  %tid64 = zext i32 %tid to i64
  %wa = getelementptr inbounds %struct.VolpathWorkerAcc, ptr %wa_base, i64 %tid64
  %wa_d = getelementptr inbounds %struct.VolpathWorkerAcc, ptr %wa, i64 0, i32 0
  %wa_t = getelementptr inbounds %struct.VolpathWorkerAcc, ptr %wa, i64 0, i32 1
  %wa_m = getelementptr inbounds %struct.VolpathWorkerAcc, ptr %wa, i64 0, i32 2
  br label %acc_ready

use_stk_acc:
  store i32 -1, ptr %stk_acc_med, align 4
  br label %acc_ready

acc_ready:
  %tile_acc_d = phi ptr [ %wa_d, %use_worker_acc ], [ %stk_acc_d, %use_stk_acc ]
  %tile_acc_t = phi ptr [ %wa_t, %use_worker_acc ], [ %stk_acc_t, %use_stk_acc ]
  %tile_acc_med = phi ptr [ %wa_m, %use_worker_acc ], [ %stk_acc_med, %use_stk_acc ]

  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %vis_flag_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %vis_flags = load i32, ptr %vis_flag_p, align 4
  %vis_kind = and i32 %vis_flags, 7
  %gbuffer = icmp eq i32 %vis_kind, 1
  %visible = select i1 %gbuffer, ptr %vis_storage, ptr null
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4

  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %ir_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %mc_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fpix_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %fw_sr = load i32, ptr %fw_p, align 4
  %fh_sr = load i32, ptr %fh_p, align 4
  %ir_raw = load float, ptr %ir_p, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %mc = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8
  %sensor_lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %has_pix = icmp ne ptr %film_pix, null
  %fw64 = zext i32 %fw_sr to i64

  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %fw_sr, i32 %fh_sr)
  br label %y_loop

y_loop:
  %py = phi i32 [ %y0, %acc_ready ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  %y_ge0 = icmp sge i32 %py, 0
  %y_lt = icmp slt i32 %py, %fh_sr
  %y_in = and i1 %y_ge0, %y_lt
  %y_ok = and i1 %y_in, %has_pix
  %py64 = zext i32 %py to i64
  %row_off = mul i64 %py64, %fw64
  br label %x_loop

x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_prep

x_prep:
  %pxf = sitofp i32 %px to float
  %x_ge0 = icmp sge i32 %px, 0
  %x_lt = icmp slt i32 %px, %fw_sr
  %x_in = and i1 %x_ge0, %x_lt
  %pix_ok = and i1 %y_ok, %x_in
  %pix_ok_e = call i1 @llvm.expect.i1(i1 %pix_ok, i1 true)
  br i1 %pix_ok_e, label %x_load_pix, label %s_loop

x_load_pix:
  %px64 = zext nneg i32 %px to i64
  %pidx = add nuw nsw i64 %row_off, %px64
  %pix_cell = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %pidx
  %acc_init = load <4 x double>, ptr %pix_cell, align 8
  br label %s_loop

s_loop:
  %si_idx = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %si1, %s_join ]
  %acc = phi <4 x double> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %si_idx, %spp
  br i1 %sdone, label %x_flush, label %check_simple
check_simple:
  br i1 %simple, label %check_cancelled, label %s_step
check_cancelled:
  %status = load atomic i32, ptr %failed monotonic, align 4
  %cancelled = icmp ne i32 %status, 0
  br i1 %cancelled, label %done, label %s_step

s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %si_idx, i32 0)
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lu = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lu)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %f_off = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %f_off, 0
  %oy = extractvalue %struct.Vec2f %f_off, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pfilm0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pfilm = insertvalue %struct.Vec2f %pfilm0, float %fy, 1
  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pfilm, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  store i32 0, ptr %vis_storage, align 16
  br i1 %w_cam_ok, label %s_trace, label %s_eval_done

s_trace:
  %L0 = call <4 x float> @volpath_li_ex(ptr %sc, %struct.Ray %ray, ptr %swl_a, ptr %samp, i32 %has_iface, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, %struct.Vec2f %pfilm, %struct.Vec2f %u_lens, float %u_time, float %diff_scale, ptr %cam_md, ptr %visible, ptr %failed)
  %vw_cam = call <4 x float> @splat4(float %w_cam)
  %L_scaled = fmul <4 x float> %L0, %vw_cam
  br label %s_eval_done

s_eval_done:
  %L = phi <4 x float> [ zeroinitializer, %s_step ], [ %L_scaled, %s_trace ]
  br i1 %pix_ok_e, label %s_acc, label %s_join

s_acc:
  %swl_out = load %struct.SampledWavelengths, ptr %swl_a, align 16
  br i1 %gbuffer, label %acc_geometry, label %acc_rgb
acc_geometry:
  call void @pbrt_gbuffer_add(ptr %film, ptr %visible, i32 %px, i32 %py, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw, float %ir, float %mc)
  br label %acc_rgb
acc_rgb:
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw)
  %acc_new = call <4 x double> @pbrt_film_accum_sample(<4 x double> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw, float %ir, float %mc)
  br label %s_join

s_join:
  %acc_next = phi <4 x double> [ %acc, %s_eval_done ], [ %acc_new, %acc_rgb ]
  %si1 = add nuw nsw i32 %si_idx, 1
  br label %s_loop

x_flush:
  br i1 %pix_ok_e, label %x_store, label %x_next

x_store:
  store <4 x double> %acc, ptr %cell_p, align 8
  br label %x_next

x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop

y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop

done:
  ret void
}

define internal i1 @volpath_render_checked(ptr %sc) nounwind {
start:
  %ctx = alloca %struct.VolpathRenderCtx, align 8
  %worker_accs = alloca [128 x %struct.VolpathWorkerAcc], align 64
  %ip = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %ik = load i32, ptr %ip, align 4
  %simple = icmp eq i32 %ik, 3
  br i1 %simple, label %check_lights, label %entry
check_lights:
  %supported = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  br i1 %supported, label %entry, label %bad_light
bad_light:
  call void @pbrt_err(ptr @simplevol_light_error)
  ret i1 false
entry:
  %failed = getelementptr %struct.VolpathRenderCtx, ptr %ctx, i64 0, i32 5
  store i32 0, ptr %failed, align 4
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  call void @volpath_tag_interface_shapes(ptr %sc)
  %cam_r = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %spp_rp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %nmed_rp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %spp_r = load i32, ptr %spp_rp, align 4
  %nmed_r = load i32, ptr %nmed_rp, align 4
  %ds_sampled = call float @pbrt_camera_diff_scale(i32 %spp_r)
  %fixed_pixel = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %ds_r = select i1 %fixed_pixel, float 1.0, float %ds_sampled
  %c0 = getelementptr %struct.VolpathRenderCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.VolpathRenderCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.VolpathRenderCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.VolpathRenderCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.VolpathRenderCtx, ptr %ctx, i64 0, i32 4
  store ptr %sc, ptr %c0, align 8
  store i32 %hi, ptr %c1, align 4
  store float %ds_r, ptr %c2, align 4
  call void @pbrt_camera_find_min_diffs(ptr %cam_r, ptr %c3)
  %has_med = icmp sgt i32 %nmed_r, 0
  br i1 %has_med, label %init_wa, label %no_wa

init_wa:
  %wi = phi i64 [ 0, %entry ], [ %wi1, %init_wa ]
  %wmp = getelementptr [128 x %struct.VolpathWorkerAcc], ptr %worker_accs, i64 0, i64 %wi, i32 2
  store i32 -1, ptr %wmp, align 4
  %wi1 = add nuw nsw i64 %wi, 1
  %wmore = icmp slt i64 %wi1, 128
  br i1 %wmore, label %init_wa, label %set_wa

set_wa:
  store ptr %worker_accs, ptr %c4, align 8
  br label %run_tiles

no_wa:
  store ptr null, ptr %c4, align 8
  br label %run_tiles

run_tiles:
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @volpath_tile_worker, ptr %ctx)
  %status = load atomic i32, ptr %failed monotonic, align 4
  %ok = icmp eq i32 %status, 0
  br i1 %ok, label %done, label %bad_surface
bad_surface:
  call void @pbrt_err(ptr @simplevol_surface_error)
  ret i1 false
done:
  ret i1 true
}

define dso_local void @pbrt_render_volpath_film(ptr %sc) nounwind {
entry:
  %ok = call i1 @volpath_render_checked(ptr %sc)
  ret void
}

define dso_local i32 @pbrt_render_volpath(ptr %sc, ptr %out_override) nounwind {
entry:
  %t0 = call i64 @lml_time_monotonic_ns()
  %ok = call i1 @volpath_render_checked(ptr %sc)
  br i1 %ok, label %write, label %fail
fail:
  ret i32 0
write:
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt_ns = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt_ns to double
  %dt_s = fmul double %dt_d, 1.0e-9
  %dt_f = fptrunc double %dt_s to float
  call void @pbrt_exr_set_default_render_time_sec(float %dt_f)
  %wok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %wok
}
