; lib/integrators/path.ll -- Unbiased Spectral Path Tracing Integrator
; Matches pbrt-v4 PathIntegrator: 4-wavelength hero spectral transport,
; NEE with PowerHeuristic MIS, LightBVH/Power/Uniform light sampling,
; exact etaScale Russian Roulette, and 16x16 tile ParallelFor2D.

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
%struct.PathRenderCtx = type { ptr, float, %struct.PbrtCamMinDiff }

declare i1 @pbrt_force_diffuse_enabled(ptr) nounwind memory(argmem: read)
declare void @pbrt_prepare_diffuse(ptr, ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, ptr) nounwind

declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare i64 @lml_time_monotonic_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_default_render_time_sec(float)

declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
declare void @pbrt_si_position_diffs(ptr, ptr, float, ptr, ptr, float)
declare void @pbrt_visible_capture(ptr, ptr, ptr, ptr, ptr, i1, ptr, i32, ptr, %struct.TextureDiffs, <4 x float>, float)
declare void @pbrt_gbuffer_add(ptr, ptr, i32, i32, ptr, <4 x float>, %struct.SampledWavelengths, float, float, float)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_swl_terminate_secondary_ptr(ptr captures(none))
declare i32 @pbrt_spec_is_black(<4 x float>) memory(none)
declare float @pbrt_spec_avg(<4 x float>) memory(none)

declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f) memory(read)
declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)

declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare i32 @pbrt_dielectric_is_smooth_reg(ptr, i32) memory(read)
declare <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, float, i32, ptr)
declare %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, i32, float, i32)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare i32 @pbrt_resolve_mix_material_diff(ptr, i32, i32, ptr, ptr, %struct.TextureDiffs)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare void @pbrt_bsdf_prepared_set_wo(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: readwrite)
declare %struct.Vec3f @pbrt_direct_light_origin(ptr captures(none), ptr captures(none), i32) nounwind memory(argmem: read)
declare i1 @pbrt_bsdf_should_sample_direct(i1, ptr)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare float @pbrt_bsdf_prepared_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(read, argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float) memory(read)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_hit(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)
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

; Path and VolPath evaluate GetBSDF before checking the bounce limit. Even
; a final hit on dispersive glass changes the wavelengths returned to film.
; Only first-hit capture needs the remaining surface work at the limit.
define dso_local i1 @pbrt_path_prepare_surface(ptr readonly captures(none) %mat, ptr captures(none) %swl, i1 %at_limit, i1 %capture) nounwind alwaysinline {
entry:
  %flags_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %flags = load i32, ptr %flags_p, align 4
  %eta = and i32 %flags, 65280
  %dispersive = icmp ne i32 %eta, 0
  %glass = call i1 @llvm.expect.i1(i1 %dispersive, i1 false)
  br i1 %glass, label %terminate, label %check
terminate:
  call void @pbrt_swl_terminate_secondary_ptr(ptr %swl)
  br label %check
check:
  %continuing = xor i1 %at_limit, true
  %evaluate = or i1 %continuing, %capture
  ret i1 %evaluate
}

; GetBSDF computes the texture footprint before resolving the mix.
; Project a copy since a selected interface still needs the incoming ray
; differentials to advance by tHit. A scattering child reuses the projection.
define dso_local { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n_mats, i32 %mat_id, ptr %textures, ptr %si, ptr %ray_diff, ptr %cam, ptr %md, float %scale, float %time) nounwind {
entry:
  %tmp = alloca %struct.PbrtRayDiff, align 4
  %live = icmp ne ptr %ray_diff, null
  br i1 %live, label %project, label %fallback
project:
  %input = load %struct.PbrtRayDiff, ptr %ray_diff, align 4
  store %struct.PbrtRayDiff %input, ptr %tmp, align 4
  %projected = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %tmp)
  %ok = extractvalue { %struct.TextureDiffs, i1 } %projected, 1
  br i1 %ok, label %choose, label %fallback
fallback:
  %can_approx = icmp ne ptr %md, null
  %enabled = fcmp ogt float %scale, 0.0
  %approx = and i1 %can_approx, %enabled
  br i1 %approx, label %estimate, label %unfiltered
estimate:
  %d = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float %scale, ptr %si, float %time)
  %estimated = insertvalue { %struct.TextureDiffs, i1 } zeroinitializer, %struct.TextureDiffs %d, 0
  br label %choose
unfiltered:
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %ng = load %struct.Vec3f, ptr %np, align 4
  %unscaled = insertvalue { %struct.TextureDiffs, i1 } zeroinitializer, %struct.Vec3f %ng, 0, 3
  br label %choose
choose:
  %result = phi { %struct.TextureDiffs, i1 } [ %projected, %project ], [ %estimated, %estimate ], [ %unscaled, %unfiltered ]
  %uv = extractvalue { %struct.TextureDiffs, i1 } %result, 0
  %carry = extractvalue { %struct.TextureDiffs, i1 } %result, 1
  %id = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uv)
  %valid = icmp ult i32 %id, %n_mats
  %check = and i1 %carry, %valid
  br i1 %check, label %inspect, label %done
inspect:
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %id
  %kind = load i32, ptr %mat, align 4
  %interface = icmp eq i32 %kind, 6
  br i1 %interface, label %done, label %commit
commit:
  %ray = load %struct.PbrtRayDiff, ptr %tmp, align 4
  store %struct.PbrtRayDiff %ray, ptr %ray_diff, align 4
  br label %done
done:
  ret { %struct.TextureDiffs, i1 } %result
}

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

; Path and SPPM round each product before dividing by the light PDF.
define dso_local <4 x float> @pbrt_mis_direct(float %weight, <4 x float> %L, <4 x float> %fcos, float %pdf) nounwind memory(none) alwaysinline {
entry:
  %w = call <4 x float> @splat4(float %weight)
  %p = call <4 x float> @splat4(float %pdf)
  %weighted = fmul <4 x float> %w, %L
  %product = fmul <4 x float> %weighted, %fcos
  %result = fdiv <4 x float> %product, %p
  ret <4 x float> %result
}

define dso_local <4 x float> @pbrt_mis_emission(<4 x float> %beta, float %weight, <4 x float> %Le) nounwind memory(none) alwaysinline {
entry:
  %w = call <4 x float> @splat4(float %weight)
  %weighted = fmul <4 x float> %beta, %w
  %result = fmul <4 x float> %weighted, %Le
  ret <4 x float> %result
}

declare float @pbrt_power_heuristic(i32, float, i32, float) nounwind memory(none)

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

; ============================================================================
; Path Radiance Estimator: @pbrt_path_li and @path_li_ex
; ============================================================================

define internal <4 x float> @path_li_ex(ptr noalias readonly captures(none) %sc, %struct.Ray %ray0, ptr noalias captures(none) %swl_p, ptr noalias captures(none) %samp, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, ptr readonly captures(none) %cam_md, ptr noalias captures(none) %visible) nounwind {
entry:
  %diff_time = extractvalue %struct.Ray %ray0, 2
  %replacement = alloca %struct.PbrtMaterial, align 32
  %force_diffuse = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %ray_diff = alloca %struct.PbrtRayDiff, align 4
  %si = alloca %struct.SurfaceInteraction, align 16
  %prep_bsdf = alloca %struct.PbrtPreparedBSDF, align 16
  %p_l_a = alloca float, align 4
  %stmax_a = alloca float, align 4
  %light_n = alloca %struct.Vec3f, align 4
  %light_err = alloca %struct.Vec3f, align 4
  %nee_bpdf_a = alloca float, align 4

  %lams_p = getelementptr inbounds %struct.SampledWavelengths, ptr %swl_p, i64 0, i32 0
  %lams = load <4 x float>, ptr %lams_p, align 16
  %lam0 = extractelement <4 x float> %lams, i32 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %cam_li = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %has_diffs_cfg = fcmp ogt float %diff_scale, 0.0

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
  %nlights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %inf_ids_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4

  %has_lights0 = icmp sgt i32 %n_lights, 0
  %has_lights1 = icmp ne ptr %lights, null
  %has_lights = and i1 %has_lights0, %has_lights1
  %one4 = call <4 x float> @splat4(float 1.0)
  %scene_tex = icmp ne ptr %textures, null
  ; Depth derivatives are required even without any texture lookups.
  %vis_active = icmp ne ptr %visible, null
  %need_dp = or i1 %scene_tex, %vis_active
  %enable_diffs = and i1 %has_diffs_cfg, %need_dp
  br label %bounce_loop

bounce_loop:
  %live_diff = phi i1 [ %enable_diffs, %entry ], [ %live_diff, %iface_pass ], [ %keep_diff, %diff_next ]
  %depth = phi i32 [ 0, %entry ], [ %depth_next, %diff_next ], [ %depth, %iface_pass ]
  %through_interface = phi i32 [ 0, %entry ], [ 0, %diff_next ], [ 1, %iface_pass ]
  %L = phi <4 x float> [ zeroinitializer, %entry ], [ %L_after_nee, %diff_next ], [ %L_after_emit, %iface_pass ]
  %beta = phi <4 x float> [ %one4, %entry ], [ %beta_next, %diff_next ], [ %beta, %iface_pass ]
  %eta_sc = phi float [ 1.0, %entry ], [ %eta_sc_next, %diff_next ], [ %eta_sc, %iface_pass ]
  %spec_b = phi i32 [ 0, %entry ], [ %spec_b_next, %diff_next ], [ 1, %iface_pass ]
  %any_ns = phi i32 [ 0, %entry ], [ %any_ns_next, %diff_next ], [ %any_ns, %iface_pass ]
  %prev_pdf = phi float [ 0.0, %entry ], [ %mis_pdf_b, %diff_next ], [ %prev_pdf, %iface_pass ]
  %prev_p = phi %struct.Vec3f [ %ro0, %entry ], [ %si_p, %diff_next ], [ %prev_p, %iface_pass ]
  ; The spherical triangle warp always uses the shading normal, even when
  ; the distribution over lights uses the geometric normal.
  %prev_n = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %ls_n, %diff_next ], [ %prev_n, %iface_pass ]
  %prev_ns = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %si_ns, %diff_next ], [ %prev_ns, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %entry ], [ %nro, %diff_next ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %entry ], [ %nrd, %diff_next ], [ %rd, %iface_pass ]

  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %diff_time)
  %is_hit = icmp ne i32 %hit, 0
  %is_hit_e = call i1 @llvm.expect.i1(i1 %is_hit, i1 true)
  br i1 %is_hit_e, label %on_hit, label %on_miss

; --- Ray escaped: evaluate infinite lights with MIS ---
on_miss:
  %has_inf0 = icmp sgt i32 %n_inf, 0
  %has_inf1 = icmp ne ptr %inf_ids, null
  %has_inf01 = and i1 %has_inf0, %has_inf1
  %has_inf = and i1 %has_inf01, %has_lights1
  br i1 %has_inf, label %inf_loop, label %ret_miss_none
ret_miss_none:
  ret <4 x float> %L

inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ %L, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %ret_miss, label %inf_step
inf_step:
  %ii64 = zext nneg i32 %ii to i64
  %idp = getelementptr inbounds i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ge0 = icmp sge i32 %ilid, 0
  %il_lt = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ge0, %il_lt
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %ilid64 = zext nneg i32 %ilid to i64
  %ilt = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %ilid64
  %Le_inf = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %iblk = call i32 @pbrt_spec_is_black(<4 x float> %Le_inf)
  %is_iblk = icmp ne i32 %iblk, 0
  br i1 %is_iblk, label %inf_next, label %inf_w
inf_w:
  %d0_i = icmp eq i32 %depth, 0
  %sp_i = icmp ne i32 %spec_b, 0
  %no_mis_i = or i1 %d0_i, %sp_i
  br i1 %no_mis_i, label %inf_add, label %inf_mis
inf_mis:
  %pl_i = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %ilid)
  %lpdf_i = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1, %struct.Vec2f zeroinitializer)
  %pdfl_i = fmul float %pl_i, %lpdf_i
  %w_i = call float @pbrt_power_heuristic(i32 1, float %prev_pdf, i32 1, float %pdfl_i)
  br label %inf_add
inf_add:
  %wi_f = phi float [ 1.0, %inf_w ], [ %w_i, %inf_mis ]
  %c_i = call <4 x float> @pbrt_mis_emission(<4 x float> %beta, float %wi_f, <4 x float> %Le_inf)
  %L_ia = fadd <4 x float> %L_inf, %c_i
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf, %inf_eval ], [ %L_ia, %inf_add ]
  %ii1 = add nuw nsw i32 %ii, 1
  br label %inf_loop
ret_miss:
  ret <4 x float> %L_inf

; --- Surface Hit ---
on_hit:
  %si_p_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %si_wo_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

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
  %has_al01 = and i1 %has_al0, %has_al1
  %has_al = and i1 %has_al01, %has_lights1
  %has_al_e = call i1 @llvm.expect.i1(i1 %has_al, i1 false)
  br i1 %has_al_e, label %eval_al, label %after_emit

eval_al:
  %al64 = zext nneg i32 %al_id to i64
  %alt = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_al = call <4 x float> @pbrt_light_area_hit(ptr %alt, ptr %meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ablk = call i32 @pbrt_spec_is_black(<4 x float> %Le_al)
  %is_ablk = icmp ne i32 %ablk, 0
  br i1 %is_ablk, label %after_emit, label %al_w
al_w:
  %d0_a = icmp eq i32 %depth, 0
  %sp_a = icmp ne i32 %spec_b, 0
  %no_mis_a = or i1 %d0_a, %sp_a
  br i1 %no_mis_a, label %al_add, label %al_mis
al_mis:
  %pl_a = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %al_id)
  %lpdf_a = call float @pbrt_path_area_pdf(ptr %alt, ptr %meshes, i32 %si_tri, %struct.Vec3f %prev_p, %struct.Vec3f %prev_ns, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, %struct.Vec2f %si_uv)
  %pdfl_a = fmul float %pl_a, %lpdf_a
  %w_a = call float @pbrt_power_heuristic(i32 1, float %prev_pdf, i32 1, float %pdfl_a)
  br label %al_add
al_add:
  %wa_f = phi float [ 1.0, %al_w ], [ %w_a, %al_mis ]
  %c_a = call <4 x float> @pbrt_mis_emission(<4 x float> %beta, float %wa_f, <4 x float> %Le_al)
  %L_al = fadd <4 x float> %L, %c_a
  br label %after_emit

after_emit:
  %L_after_emit = phi <4 x float> [ %L, %on_hit ], [ %L, %eval_al ], [ %L_al, %al_add ]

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
  ; Guard mat_id bounds & check Interface material (kind == 6): pass straight through without counting depth
  %mat_ok0 = icmp ne ptr %mats, null
  %mat_ok1 = icmp sge i32 %mat_id0, 0
  %mat_ok2 = icmp slt i32 %mat_id0, %n_mats
  %mat_ok01 = and i1 %mat_ok0, %mat_ok1
  %mat_ok = and i1 %mat_ok01, %mat_ok2
  %mat_ok_e = call i1 @llvm.expect.i1(i1 %mat_ok, i1 true)
  br i1 %mat_ok_e, label %chk_mat_kind, label %iface_diffs

chk_mat_kind:
  %m64_chk0 = zext nneg i32 %mat_id0 to i64
  %mp_chk0 = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64_chk0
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
  %m64_rm = zext nneg i32 %mat_id_rm to i64
  %mp_rm = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix

after_mix:
  %mixed = phi { %struct.TextureDiffs, i1 } [ zeroinitializer, %chk_mat_kind ], [ %mix_uv, %resolve_mix_ok ]
  %mat_id = phi i32 [ %mat_id0, %chk_mat_kind ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp_chk = phi ptr [ %mp_chk0, %chk_mat_kind ], [ %mp_rm, %resolve_mix_ok ]
  %mk_chk = phi i32 [ %mk_chk0, %chk_mat_kind ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk_chk, 6
  %is_iface_e = call i1 @llvm.expect.i1(i1 %is_iface, i1 false)
  br i1 %is_iface_e, label %iface_diffs, label %chk_depth

iface_diffs:
  br i1 %live_diff, label %skip_diffs, label %iface_pass
skip_diffs:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  br label %bounce_loop

chk_depth:
  %hit_max = icmp sge i32 %depth, %max_depth
  %vis_first = icmp eq i32 %depth, 0
  %capture = and i1 %vis_active, %vis_first
  %evaluate = call i1 @pbrt_path_prepare_surface(ptr %mp_chk, ptr %swl_p, i1 %hit_max, i1 %capture)
  br i1 %evaluate, label %surface_diffs, label %ret_hit_done
ret_hit_done:
  ret <4 x float> %L_after_emit

surface_diffs:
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
  %ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %lsamp, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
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
  br i1 %hit_max, label %ret_hit_done, label %shade_surface
shade_surface:
  %depth_next = add nuw nsw i32 %depth, 1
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
  %do_nee = and i1 %has_lights, %not_delta
  ; LL3: Prepare BSDF shading state once per surface hit when reused across NEE/sample/MIS PDF
  %is_cd_p = icmp eq i32 %active_mk_chk, 4
  %is_cc_p = icmp eq i32 %active_mk_chk, 5
  %is_coat_p = or i1 %is_cd_p, %is_cc_p
  %want_prep0 = or i1 %do_nee, %is_coat_p
  %not_sss_p = xor i1 %is_sss, true
  %try_prep = and i1 %want_prep0, %not_sss_p
  br i1 %try_prep, label %do_prep_bsdf, label %after_prep_bsdf
do_prep_bsdf:
  %prep_ok_i = call i32 @pbrt_bsdf_prepare(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, <4 x float> %lams, i32 %do_reg, ptr %prep_bsdf)
  %prep_ok = icmp ne i32 %prep_ok_i, 0
  br label %after_prep_bsdf
after_prep_bsdf:
  %is_prep = phi i1 [ false, %after_delta_chk ], [ %prep_ok, %do_prep_bsdf ]
  %nee_prep = select i1 %is_prep, ptr %prep_bsdf, ptr null
  %sample_direct = call i1 @pbrt_bsdf_should_sample_direct(i1 %do_nee, ptr %nee_prep)
  br i1 %sample_direct, label %nee_sample, label %after_nee

nee_sample:
  %ctx_p = call %struct.Vec3f @pbrt_direct_light_origin(ptr %si, ptr %nee_prep, i32 %active_mk_chk)
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %pick_lid = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %lsamp, %struct.Vec3f %ctx_p, %struct.Vec3f %ls_n, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick_lid, 0
  %p_l = load float, ptr %p_l_a, align 4
  %lid_ok0 = icmp sge i32 %lid, 0
  %lid_ok1 = icmp slt i32 %lid, %n_lights
  %pl_ok = fcmp ogt float %p_l, 0.0
  %lid_ok = and i1 %lid_ok0, %lid_ok1
  %ok_ls = and i1 %lid_ok, %pl_ok
  br i1 %ok_ls, label %nee_li, label %after_nee

nee_li:
  %lid64 = zext nneg i32 %lid to i64
  %lt_n = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %lid64
  %u_lt = extractvalue { i32, float } %pick_lid, 1
  %ls = call %struct.LightLiSample @pbrt_volpath_sample_li(ptr %lt_n, ptr %meshes, %struct.Vec3f %ctx_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, ptr %light_n, ptr %light_err)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_delta = extractvalue %struct.LightLiSample %ls, 4
  %ls_valid = extractvalue %struct.LightLiSample %ls, 5

  %v_ok = icmp ne i32 %ls_valid, 0
  %lp_ok = fcmp ogt float %ls_pdf, 0.0
  %ls_ok = and i1 %v_ok, %lp_ok
  br i1 %ls_ok, label %nee_bsdf, label %after_nee

nee_bsdf:
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %not_lblk = icmp eq i32 %lblk, 0
  br i1 %not_lblk, label %nee_eval_f, label %after_nee

nee_eval_f:
  br i1 %is_sss_e, label %nee_f_sss, label %nee_f_std
nee_f_sss:
  %f_nee_s = call <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr %active_mp_chk, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, i32 0, float %lam0, i32 %do_reg, ptr %nee_bpdf_a)
  br label %nee_f_done
nee_f_std:
  br i1 %is_prep, label %nee_f_prep, label %nee_f_unprep
nee_f_prep:
  %f_nee_p = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, ptr %nee_bpdf_a)
  br label %nee_f_done
nee_f_unprep:
  %f_nee_d = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, i32 %do_reg, ptr %nee_bpdf_a)
  br label %nee_f_done
nee_f_done:
  %f_nee = phi <4 x float> [ %f_nee_s, %nee_f_sss ], [ %f_nee_p, %nee_f_prep ], [ %f_nee_d, %nee_f_unprep ]
  %cos_n = call float @pbrt_abs_dot_normal(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcos_n = call <4 x float> @splat4(float %cos_n)
  %fcos = fmul <4 x float> %f_nee, %vcos_n
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %not_fblk = icmp eq i32 %fblk, 0
  br i1 %not_fblk, label %nee_vis, label %after_nee

nee_vis:
  ; A point-only target changes the direction bits used by the alpha hash.
  %ls_normal = load %struct.Vec3f, ptr %light_n, align 4
  %ls_err = load %struct.Vec3f, ptr %light_err, align 4
  %sray = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f %ls_pl, %struct.Vec3f %ls_err, %struct.Vec3f %ls_normal, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  ; v4 Unoccluded stops even at a null interface. Continuation across it
  ; disables MIS at the next emitter; VolPath uses a different estimator.
  %occl = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, float %diff_time)
  %vis = icmp eq i32 %occl, 0
  br i1 %vis, label %nee_accum, label %after_nee

nee_accum:
  %p_light = fmul float %p_l, %ls_pdf
  %is_dl = icmp ne i32 %ls_delta, 0
  br i1 %is_dl, label %nee_add, label %nee_mis
nee_mis:
  %bpdf_0 = load float, ptr %nee_bpdf_a, align 4
  %need_def_p = fcmp olt float %bpdf_0, 0.0
  %need_def_e = call i1 @llvm.expect.i1(i1 %need_def_p, i1 false)
  br i1 %need_def_e, label %nee_mis_def, label %nee_mis_calc
nee_mis_def:
  br i1 %is_prep, label %nee_mis_def_prep, label %nee_mis_def_unprep
nee_mis_def_prep:
  %bpdf_fb_p = call float @pbrt_bsdf_prepared_pdf(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %ls_wi, <4 x float> %lams)
  br label %nee_mis_calc
nee_mis_def_unprep:
  %bpdf_fb = call float @pbrt_bsdf_pdf_diff_reg(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 %do_reg)
  br label %nee_mis_calc
nee_mis_calc:
  %bpdf_n = phi float [ %bpdf_0, %nee_mis ], [ %bpdf_fb_p, %nee_mis_def_prep ], [ %bpdf_fb, %nee_mis_def_unprep ]
  %wn_m = call float @pbrt_power_heuristic(i32 1, float %p_light, i32 1, float %bpdf_n)
  br label %nee_add
nee_add:
  %wn = phi float [ 1.0, %nee_accum ], [ %wn_m, %nee_mis_calc ]
  %Ld = call <4 x float> @pbrt_mis_direct(float %wn, <4 x float> %ls_L, <4 x float> %fcos, float %p_light)
  %t2_n = fmul <4 x float> %beta, %Ld
  %L_nee = fadd <4 x float> %L_after_emit, %t2_n
  br label %after_nee

after_nee:
  %L_after_nee = phi <4 x float> [ %L_after_emit, %after_prep_bsdf ], [ %L_after_emit, %nee_sample ], [ %L_after_emit, %nee_li ], [ %L_after_emit, %nee_bsdf ], [ %L_after_emit, %nee_f_done ], [ %L_after_emit, %nee_vis ], [ %L_nee, %nee_add ]

  ; PathIntegrator::Li samples -ray.d, not the renormalized wo that
  ; SampleLd just used. VolPath intentionally samples isect.wo instead.
  %sample_wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br i1 %is_sss_e, label %bs_samp_sss, label %bs_samp_std
bs_samp_sss:
  %bs_s = call %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr %active_mp_chk, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec3f %sample_wo, float %uc, %struct.Vec2f %u_bs, i32 0, float %lam0, i32 %do_reg)
  br label %bs_samp_done
bs_samp_std:
  br i1 %is_prep, label %bs_samp_prep, label %bs_samp_unprep
bs_samp_prep:
  call void @pbrt_bsdf_prepared_set_wo(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %sample_wo)
  %bs_p = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  br label %bs_samp_done
bs_samp_unprep:
  %bs_d = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %sample_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0, i32 %do_reg)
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
  %bs_ok_e = call i1 @llvm.expect.i1(i1 %bs_ok, i1 true)
  br i1 %bs_ok_e, label %update_path, label %ret_done_entry

update_path:
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  ; v4: beta *= (f * AbsDot(wi, ns)) / pdf, before roulette.
  %cos4_b = call <4 x float> @splat4(float %cos_b)
  %pdf4_b = call <4 x float> @splat4(float %bs_pdf)
  %fc_b = fmul <4 x float> %bs_f, %cos4_b
  %throughput_b = fdiv <4 x float> %fc_b, %pdf4_b
  %beta_up = fmul <4 x float> %beta, %throughput_b

  %sp_bit = and i32 %bs_fl, 4
  %is_sp = icmp ne i32 %sp_bit, 0
  %spec_b_next = zext i1 %is_sp to i32
  %not_sp_b = xor i1 %is_sp, true
  %not_sp_i = zext i1 %not_sp_b to i32
  %any_ns_next = or i32 %any_ns, %not_sp_i

  %tr_bit = and i32 %bs_fl, 2
  %is_tr = icmp ne i32 %tr_bit, 0
  %eta2 = fmul float %bs_eta, %bs_eta
  %es_tr = fmul float %eta_sc, %eta2
  %eta_sc_next = select i1 %is_tr, float %es_tr, float %eta_sc

  ; Handle pdfIsProportional (bit 3 = 8, e.g. LayeredBxDF): MIS uses bsdf.PDF(wo, wi)
  %prop_bit = and i32 %bs_fl, 8
  %is_prop = icmp ne i32 %prop_bit, 0
  %is_prop_e = call i1 @llvm.expect.i1(i1 %is_prop, i1 false)
  br i1 %is_prop_e, label %recomp_pdf, label %after_mis_pdf
recomp_pdf:
  br i1 %is_prep, label %recomp_pdf_prep, label %recomp_pdf_unprep
recomp_pdf_prep:
  %pdf_mis_pp = call float @pbrt_bsdf_prepared_pdf(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %bs_wi, <4 x float> %lams)
  br label %after_mis_pdf
recomp_pdf_unprep:
  %pdf_mis_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, %struct.TextureDiffs %uv_diffs, %struct.Vec3f %sample_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %do_reg)
  br label %after_mis_pdf
after_mis_pdf:
  %mis_pdf_b = phi float [ %bs_pdf, %update_path ], [ %pdf_mis_pp, %recomp_pdf_prep ], [ %pdf_mis_p, %recomp_pdf_unprep ]
  ; As in v4 Path, a subsurface material contributes its dielectric
  ; surface BSDF only. VolPath owns the BSSRDF probe and exit sample.
  ; Russian Roulette (exact pbrt-v4 rule; skip rr_beta + spec4_max for depth_next <= 1)
  %gt1 = icmp sgt i32 %depth_next, 1
  br i1 %gt1, label %rr_chk, label %next_bounce

rr_chk:
  %ves = call <4 x float> @splat4(float %eta_sc_next)
  %rr_beta = fmul <4 x float> %beta_up, %ves
  %max_rr = call float @spec4_max(<4 x float> %rr_beta)
  %do_rr = fcmp olt float %max_rr, 1.0
  br i1 %do_rr, label %rr_step, label %next_bounce

rr_step:
  %q0 = fsub float 1.0, %max_rr
  %q_ge0 = fcmp oge float %q0, 0.0
  %q1 = select i1 %q_ge0, float %q0, float 0.0
  %q_le1 = fcmp ole float %q1, 1.0
  %q = select i1 %q_le1, float %q1, float 1.0
  %u_rr = call float @pbrt_sampler_get_1d(ptr %samp)
  %kill = fcmp ult float %u_rr, %q
  br i1 %kill, label %ret_done_rr, label %rr_survive

rr_survive:
  %omq = fsub float 1.0, %q
  %omq_bad = fcmp ule float %omq, 0.0
  br i1 %omq_bad, label %ret_done_rr, label %rr_survive_ok
rr_survive_ok:
  %survival = call <4 x float> @splat4(float %omq)
  %beta_rr = fdiv <4 x float> %beta_up, %survival
  br label %next_bounce

next_bounce:
  %beta_next = phi <4 x float> [ %beta_up, %after_mis_pdf ], [ %beta_up, %rr_chk ], [ %beta_rr, %rr_survive_ok ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  ; Only a specular surface sample can continue the camera differential.
  %delta_bounce = icmp ne i32 %spec_b_next, 0
  %propagate = and i1 %can_carry, %delta_bounce
  br i1 %propagate, label %spawn_diffs, label %diff_next
spawn_diffs:
  %uv_for_spec = extractvalue %struct.TextureDiffs %uv_diffs, 0
  %spawned = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %ray_diff, <4 x float> %uv_for_spec, %struct.Vec3f %bs_wi, i32 %bs_fl, float %bs_eta)
  br label %diff_next
diff_next:
  %keep_diff = phi i1 [ false, %next_bounce ], [ %spawned, %spawn_diffs ]
  br label %bounce_loop

ret_done_entry:
  ret <4 x float> %L_after_nee
ret_done_rr:
  ret <4 x float> %L_after_nee
}

define dso_local <4 x float> @pbrt_path_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %swl_a = alloca %struct.SampledWavelengths, align 16
  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  %r = call <4 x float> @path_li_ex(ptr %sc, %struct.Ray %ray0, ptr %swl_a, ptr %samp, %struct.Vec2f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.0, float 0.0, ptr null, ptr null)
  ret <4 x float> %r
}

; ============================================================================
; Parallel Tile Worker & Render Entrypoints
; ============================================================================

define internal void @path_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %vis_storage = alloca %struct.Visible, align 16
  %swl_a = alloca %struct.SampledWavelengths, align 16
  %w_cam_a = alloca float, align 4

  %sc_p = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 0
  %ds_p = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 1
  %cam_md = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 2
  %sc = load ptr, ptr %sc_p, align 8
  %diff_scale = load float, ptr %ds_p, align 4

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
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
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
  %s = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %s1, %s_join ]
  %acc = phi <4 x double> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_flush, label %s_step

s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %p_film0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %p_film = insertvalue %struct.Vec2f %p_film0, float %fy, 1

  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  store i32 0, ptr %vis_storage, align 16
  br i1 %w_cam_ok, label %s_trace, label %s_eval_done

s_trace:
  %L0 = call <4 x float> @path_li_ex(ptr %sc, %struct.Ray %ray, ptr %swl_a, ptr %samp, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, float %diff_scale, ptr %cam_md, ptr %visible)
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
  %s1 = add nuw nsw i32 %s, 1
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

define dso_local float @pbrt_render_path_film(ptr %sc) nounwind {
entry:
  %ctx = alloca %struct.PathRenderCtx, align 8
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4

  %cam_r = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %spp_rp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_r = load i32, ptr %spp_rp, align 4
  %ds_sampled = call float @pbrt_camera_diff_scale(i32 %spp_r)
  %fixed_pixel = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %ds_r = select i1 %fixed_pixel, float 1.0, float %ds_sampled
  %c0 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 0
  %c2 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 1
  %c3 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 2
  store ptr %sc, ptr %c0, align 8
  store float %ds_r, ptr %c2, align 4
  call void @pbrt_camera_find_min_diffs(ptr %cam_r, ptr %c3)

  %t0 = call i64 @lml_time_monotonic_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @path_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_path(ptr %sc, ptr %out_path_override) nounwind {
entry:
  %sec = call float @pbrt_render_path_film(ptr %sc)
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_raw = load i32, ptr %spp_p, align 4
  %spp_ok = icmp sgt i32 %spp_raw, 0
  %spp = select i1 %spp_ok, i32 %spp_raw, i32 1
  %sppf = sitofp i32 %spp to float
  %splat_sc = fdiv float 1.0, %sppf
  %wok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_path_override, float %splat_sc)
  ret i32 %wok
}
